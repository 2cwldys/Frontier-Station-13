"""
Frontier-Station-13 -- Discord server-status bot.

Mirrors the live server status onto a Discord bot's presence, the same way the
Rich Presence helper mirrors it onto a player's profile. The activity line and
the status dot both follow the server's state:

    green  (online)  Watching 14 players
    yellow (idle)    Watching save in progress
    yellow (idle)    Watching server initializing
    red    (dnd)     Watching server offline

Data comes from the game server's own `get_serverstatus` Topic command
(code/modules/world_api/commands/server_query.dm), which is `no_auth` and
`no_fail2topic` precisely so external tools can poll it without a key and
without tripping abuse detection. It reads the same globals as
/world/proc/update_status() (world.dm), so this bot and the BYOND hub listing
can never disagree.

Both engines answer it over BYOND's topic wire format: BYOND (DreamDaemon) on
the game port, OpenDream on a topic port of its own (cvar opendream.topic_port,
default 25567), which it opens on 127.0.0.1 only -- so a bot for an OpenDream
server runs on the same machine as the server. game_engine in the config names
one engine, or is "auto" (the default): ask both, report whichever answers.
Join links in the bot's posts follow the engine that answered.

Run it alongside the server, by hand or as a service. Nothing in the round
depends on it; if the bot dies the game does not care. If the game goes
down (or is still coming up), the bot goes red/yellow and just keeps
polling -- forever, no matter how long that takes -- and picks the session
back up automatically the instant the server answers again. It never gives
up and never needs a manual restart.

Config: config/discord_status_bot.json -- see config/example/ for a documented
template. config/ is gitignored in full, so the token stays out of the repo.

Requires: pip install discord.py

Usage:

  python scripts/discord_status_bot.py            # run the bot
  python scripts/discord_status_bot.py --once     # one poll, print, exit (no Discord)
  python scripts/discord_status_bot.py --once --engine opendream   # ask OpenDream only

On BYOND the game starts and stops it (DISCORD_STATUS_BOT_AUTOSTART,
persistence_discord_bot.dm); on OpenDream the server's start script does
(scripts/opendream/discord-bot.ps1, called by run-opendream.ps1).
"""

import argparse
import asyncio
import json
import os
import pathlib
import socket
import struct
import sys
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
CONFIG_PATH = REPO / "config" / "discord_status_bot.json"
EXAMPLE_PATH = REPO / "config" / "example" / "discord_status_bot.json"

# Two files, two different questions -- one cannot answer both, because a
# hand-started bot has to be invisible to reaping but still visible to
# duplicate detection.
#
#   .lock  written by EVERY instance   -> "a bot is already running, here's its PID"
#   .pid   written ONLY when --managed -> "the game started this one, it may be reaped"
#
# So the game may only ever kill something it started itself, while still
# refusing to start a second bot alongside one you launched by hand.
#
# Both are written from in here rather than from the launcher: the launcher's
# own PID is the shell, not Python, and on Windows `start /B` makes it useless
# for this anyway. data/ is gitignored and is already where world.shelleo()
# puts its own scratch files.
PID_PATH = REPO / "data" / "discord_status_bot.pid"
LOCK_PATH = REPO / "data" / "discord_status_bot.lock"

MILESTONE_STATE_PATH = REPO / "data" / "discord_status_bot_milestones.json"

# Last "Advertise to Players" advert this bot has posted. Persisted for the
# same reason the milestone state is: the bot restarts on every server boot,
# and an advert still inside its validity window would otherwise be posted
# again by the fresh process.
ADVERT_STATE_PATH = REPO / "data" / "discord_status_bot_advert.json"

# Same reasoning as ADVERT_STATE_PATH, for shard-creation announcements
# (ALLOW_CENTRAL_SHARD_SPAWNING, shards.dm) -- a separate file since the two
# are independent event streams with their own dedup ids.
SHARD_ADVERT_STATE_PATH = REPO / "data" / "discord_status_bot_shard_advert.json"

# Same reasoning again, for shard start/stop (a separate event stream from
# shard creation above -- shard_advert_id only ever fires once per shard).
SHARD_LIFECYCLE_STATE_PATH = REPO / "data" / "discord_status_bot_shard_lifecycle.json"

# Tens up to 50, then fifties. Must stay sorted ascending.
MILESTONES = (10, 20, 30, 40, 50, 100, 150, 200)

PLACEHOLDER_TOKEN = "REPLACE_WITH_BOT_TOKEN"

# Re-push the current presence this often even when it hasn't changed. Covers a
# gateway re-IDENTIFY dropping presence back to Discord's default green.
PRESENCE_REASSERT_SECONDS = 300

# BYOND's topic wire format. A request is:
#
#   \x00\x83  <len:2, big-endian>  \x00\x00\x00\x00\x00  <payload>  \x00
#
# where len counts the payload, the five pad bytes and the trailing NUL.
# The payload is "?" + the query string; BYOND strips the "?" and hands the
# rest to /world/Topic() as T, which json_decode()s it (world.dm).
TOPIC_MAGIC = b"\x00\x83"
TOPIC_TYPE_FLOAT = 0x2A
TOPIC_TYPE_STRING = 0x06

# OpenDream speaks the same wire format (OpenDreamRuntime/DreamManager.Connections.cs
# in the engine), on its own port -- cvar opendream.topic_port -- bound to
# 127.0.0.1 only. That port is not the one players join (1212 by default).
OPENDREAM_TOPIC_HOST = "127.0.0.1"
OPENDREAM_TOPIC_PORT = 25567

# game_engine values: one engine, or "auto" for whichever of the two answers.
ENGINE_CHOICES = ("auto", "byond", "opendream")
ENGINE_NAMES = {"byond": "BYOND", "opendream": "OpenDream"}


class TopicError(Exception):
    """Server unreachable or spoke something we could not parse."""


def topic_query(host, port, query, timeout=5.0):
    """
    Sends one BYOND topic query and returns the decoded response.

    Returns a dict (the server answers JSON), a float, or a string, depending
    on what the far end sent. Raises TopicError for anything that means "no
    usable answer" -- which for this bot is a normal, expected state, not a
    crash.
    """
    payload = f"?{query}".encode("utf-8")
    packet = (
        TOPIC_MAGIC
        + struct.pack(">H", len(payload) + 6)
        + b"\x00\x00\x00\x00\x00"
        + payload
        + b"\x00"
    )

    try:
        with socket.create_connection((host, port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(packet)

            header = _recv_exactly(sock, 5)
            if header[:2] != TOPIC_MAGIC:
                raise TopicError(f"not a BYOND response (got {header[:2]!r})")

            # Bytes 2-3 are the length of what follows the length field; one of
            # those bytes is the type tag we already consumed as header[4].
            body_len = struct.unpack(">H", header[2:4])[0]
            kind = header[4]
            body = _recv_exactly(sock, max(0, body_len - 1))
    except TopicError:
        raise
    except (OSError, socket.timeout) as e:
        raise TopicError(f"{host}:{port} unreachable ({e})") from e

    if kind == TOPIC_TYPE_FLOAT:
        return struct.unpack("<f", body[:4])[0]
    if kind == TOPIC_TYPE_STRING:
        text = body.rstrip(b"\x00").decode("utf-8", errors="replace")
        try:
            return json.loads(text)
        except json.JSONDecodeError:
            # Older/other commands can answer plain text -- hand it back as-is
            # rather than pretending it was an error.
            return text
    raise TopicError(f"unknown response type tag 0x{kind:02x}")


def _recv_exactly(sock, count):
    """recv() until `count` bytes have arrived, or the peer hangs up."""
    chunks = []
    remaining = count
    while remaining > 0:
        chunk = sock.recv(remaining)
        if not chunk:
            raise TopicError("connection closed mid-response")
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def fetch_status(host, port, timeout=10.0):
    """
    Asks for get_serverstatus and returns its `data` dict.

    /world/Topic() wraps every reply as
    {"statuscode": 200, "response": "...", "data": {...}}, so unwrap it here
    and treat a non-200 as unreachable -- from this bot's point of view a
    server that answers "429 Rate limited" is just as unusable as silence.
    """
    result = topic_query(host, port, '{"query":"get_serverstatus"}', timeout)
    if not isinstance(result, dict):
        raise TopicError(f"expected a JSON object, got {type(result).__name__}")
    code = result.get("statuscode")
    if code != 200:
        raise TopicError(f"server returned {code}: {result.get('response')}")
    data = result.get("data")
    if not isinstance(data, dict):
        raise TopicError("response carried no data object")
    return data


def engine_setting(value):
    """game_engine as given in the config: auto, byond or opendream. Anything else is auto."""
    engine = str(value or "auto").strip().lower()
    if engine not in ENGINE_CHOICES:
        print(f"[warn] game_engine '{value}' is not one of {', '.join(ENGINE_CHOICES)} "
              "-- using auto.", flush=True)
        return "auto"
    return engine


def status_endpoints(engine, byond_host, byond_port, opendream_host, opendream_port):
    """
    The (engine, host, port) endpoints to ask for get_serverstatus, in the order
    they are first tried: BYOND's game port, then OpenDream's topic port -- or
    only the one `engine` names.
    """
    endpoints = []
    if engine in ("auto", "byond"):
        endpoints.append(("byond", byond_host, int(byond_port)))
    if engine in ("auto", "opendream"):
        endpoints.append(("opendream", opendream_host, int(opendream_port)))
    return endpoints


def describe_endpoints(endpoints):
    """'BYOND 127.0.0.1:6666 or OpenDream 127.0.0.1:25567', for log lines."""
    return " or ".join(f"{ENGINE_NAMES[engine]} {host}:{port}" for engine, host, port in endpoints)


class StatusSource:
    """
    Asks each endpoint in turn for get_serverstatus and remembers which answered.

    The endpoint that answered last is asked first next time, so a running
    server costs one query per poll whichever engine hosts it, and the others
    are only tried when it does not answer. That is also how the bot follows a
    server from one engine to the other: the old endpoint stops answering, the
    new one answers, and from then on the new one is asked first.
    """

    def __init__(self, endpoints):
        self.endpoints = list(endpoints)
        self.current = None

    def fetch(self, timeout):
        """
        Returns ((engine, host, port), data) from the first endpoint that answers.

        Raises TopicError when none does: with one endpoint, that endpoint's own
        error; with several, one message naming each engine's error.
        """
        order = list(self.endpoints)
        if self.current in order:
            order.remove(self.current)
            order.insert(0, self.current)
        errors = []
        for endpoint in order:
            engine, host, port = endpoint
            try:
                data = fetch_status(host, port, timeout)
            except TopicError as e:
                errors.append((engine, e))
                continue
            self.current = endpoint
            return endpoint, data
        if len(errors) == 1:
            raise errors[0][1]
        raise TopicError("; ".join(f"{ENGINE_NAMES[engine]}: {e}" for engine, e in errors))


def join_text(engine, host, port):
    """
    Markdown telling players how to join the server at host:port, or "" when
    either is missing.

    BYOND: a byond:// link, which opens Dream Seeker. OpenDream: an ss14://
    link, which opens the Space Station 14 launcher, and the plain address,
    which is what FS13.Login takes (--server host:port). Dream Seeker cannot
    join an OpenDream server, nor the SS14 launcher a BYOND one.
    """
    if not host or not port:
        return ""
    if engine == "opendream":
        return (f"[Click to join](ss14://{host}:{port}) with the Space Station 14 launcher, "
                f"or `{host}:{port}` in FS13.Login")
    return f"[Click to join](byond://{host}:{port})"


def _flag(value):
    """BYOND sends 1/0 for booleans; treat anything falsy or absent as off."""
    return bool(value) and value != "0"


def format_presence(data, save_window=0):
    """
    Builds the activity line: the player count, and nothing else.

    The whitelist/raiding/gate toggles are deliberately NOT in the line -- they
    are still fetched (get_serverstatus returns them) and still shown on the
    BYOND hub, but Discord gives a bot one short activity string and a count
    reads far better on its own than buried in a run of flags.

    Server health is carried by the status dot instead of the text, via the
    returned state: "up" / "saving" / "down".

    save_window is how many seconds after a save finishes it still counts as
    "saving". Polling alone misses saves almost every time -- a full save runs
    roughly 18 seconds against a 30 second poll interval, so the window it is
    live in usually falls entirely between two samples -- and a poll that DOES
    land inside one can time out, because the same thread that answers is the
    one doing the saving. So the server also reports `saved_ago`, and a save
    that finished within the window still shows yellow. The caller passes
    poll + timeout, so raising the poll interval cannot silently reopen the
    blind spot.
    """
    # Still-initializing takes priority over everything else below. The world
    # can answer Topic queries (a 200, not a connection failure) well before
    # SSpersistence_world_ready finishes -- it's deliberately the LAST
    # subsystem to Initialize(), after away sites/Z-levels/faction sweeps,
    # which can take several minutes on its own. Without this check the bot
    # would show a live player count/green during that whole window, which is
    # misleading -- the world isn't actually open for play yet. Checked for
    # PRESENCE, not just truthiness: an older game server that predates this
    # field simply won't send it, and must not be permanently treated as
    # "still initializing" forever just because the key is missing.
    if "persistence_ready" in data and not _flag(data.get("persistence_ready")):
        return "server initializing", "saving"

    players = data.get("players", 0)
    try:
        players = int(float(players))
    except (TypeError, ValueError):
        players = 0

    saving = _flag(data.get("saving"))
    if not saving and save_window > 0:
        try:
            # -1 means no save yet this round; anything >= 0 is seconds since.
            saved_ago = float(data.get("saved_ago", -1))
        except (TypeError, ValueError):
            saved_ago = -1
        saving = 0 <= saved_ago < save_window

    # The text follows the state rather than always showing the count: a
    # yellow dot alone is easy to miss and says nothing about why, whereas
    # "save in progress" is unambiguous at a glance.
    if saving:
        return "save in progress", "saving"

    # Network-wide total across every server sharing this one's central
    # database -- same optional fields tools/discord_rpc/main.py already
    # shows on the player's own Rich Presence card. Present only when the
    # polled server has CENTRAL_SQL_ENABLED on (get_serverstatus omits both
    # keys entirely otherwise, not zero -- see server_query.dm), so this
    # falls back to the plain count unchanged for a non-central server.
    central_players = data.get("central_players")
    central_servers = data.get("central_server_count")
    if central_players is not None:
        try:
            central_players = int(float(central_players))
            central_servers = int(float(central_servers))
        except (TypeError, ValueError):
            central_players = None
    if central_players is not None:
        return (
            f"{players} here ({central_players} across {central_servers} servers)",
            "up",
        )
    return f"{players} player{'' if players == 1 else 's'}", "up"


def _pid_alive(pid):
    """
    TRUE if a process with this PID currently exists.

    No new dependency for this -- os.kill(pid, 0) on POSIX, and a short
    OpenProcess call on Windows where os.kill cannot do a no-op signal.
    """
    if pid <= 0:
        return False
    if os.name == "nt":
        import ctypes
        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        handle = ctypes.windll.kernel32.OpenProcess(
            PROCESS_QUERY_LIMITED_INFORMATION, False, pid
        )
        if not handle:
            return False
        # Still open == still running. A process that has exited but whose
        # handle lingers reports STILL_ACTIVE (259) as its exit code.
        exit_code = ctypes.c_ulong()
        ok = ctypes.windll.kernel32.GetExitCodeProcess(handle, ctypes.byref(exit_code))
        ctypes.windll.kernel32.CloseHandle(handle)
        return bool(ok) and exit_code.value == 259
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        # Exists, just not ours to signal.
        return True
    return True


def _read_pid(path):
    try:
        return int(path.read_text(encoding="utf-8").strip())
    except (OSError, ValueError):
        return 0


def claim_lock():
    """
    Refuses to start a second bot alongside a live one.

    Returns True if we now hold the lock. Returns False if another instance is
    already running -- which is an ordinary outcome, not an error: the caller
    exits 0. Deliberately checks liveness rather than mere file existence, so a
    lock left behind by a crash names a dead PID and is simply reclaimed.

    Note this applies to hand-started bots too. That is the point: the game
    must not launch a duplicate next to one you started yourself. The NEWCOMER
    backs off -- nothing here ever kills the incumbent.
    """
    existing = _read_pid(LOCK_PATH)
    if existing and existing != os.getpid() and _pid_alive(existing):
        return False
    try:
        LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
        LOCK_PATH.write_text(str(os.getpid()), encoding="utf-8")
    except OSError as e:
        # Not fatal -- run without the guard rather than refusing to start.
        print(f"[warn] could not write {LOCK_PATH}: {e}", flush=True)
    return True


def write_pid_file():
    """
    Marks this bot as game-owned so discord_bot_stop may reap it.

    Only called for --managed runs. A bot started by hand deliberately leaves
    no PID file, which is exactly what keeps the server's stop/orphan-sweep
    from ever touching it.
    """
    try:
        PID_PATH.parent.mkdir(parents=True, exist_ok=True)
        PID_PATH.write_text(str(os.getpid()), encoding="utf-8")
    except OSError as e:
        # Not fatal: the bot still works, it just cannot be stopped by script.
        print(f"[warn] could not write {PID_PATH}: {e}", flush=True)


def release_files():
    """
    Clears our lock and PID file on the way out.

    Only removes a file that names OUR pid -- if another instance has since
    claimed the lock, deleting it would let a third start alongside them.
    """
    for path in (PID_PATH, LOCK_PATH):
        try:
            if _read_pid(path) == os.getpid():
                path.unlink()
        except (OSError, FileNotFoundError):
            pass


class MilestoneTracker:
    """
    Decides when a player-count milestone is worth announcing.

    Fires only when the count is EXACTLY a milestone -- 10, 20, 30 and so on.
    In-between figures say nothing, and climbing past an announced milestone
    says nothing either.

    That exactness is what keeps the message honest: the embed reads
    "20 players are online right now", so it may only be posted when there
    genuinely are 20. Announcing "30 players" at a count of 35 -- which
    a nearest-milestone rule would do -- would simply be false.

    Each milestone announces at most once per window, so a count bobbing
    across 20 posts once rather than every time it re-touches it. The window
    resets after `window_hours`, at which point a milestone reached again
    announces again -- the point being to mark "we're busy" roughly once per
    session, not once ever.

    State is persisted because the bot restarts on every server boot now, and
    an 8-hour window kept only in memory would re-announce after each one.
    """

    def __init__(self, window_hours=8, path=MILESTONE_STATE_PATH):
        self.window_seconds = max(0, float(window_hours)) * 3600
        self.path = path
        self.window_start = 0.0
        self.highest = 0
        self.announced = set()
        self._load()

    def _load(self):
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
            self.window_start = float(raw.get("window_start", 0))
            self.highest = int(raw.get("highest", 0))
            self.announced = {int(m) for m in raw.get("announced", [])}
        except (OSError, ValueError, TypeError, AttributeError):
            # Missing or corrupt state is a fresh window, not a fatal error --
            # the worst case is one duplicate announcement.
            self.window_start = 0.0
            self.highest = 0
            self.announced = set()

    def _save(self):
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            self.path.write_text(json.dumps({
                "window_start": self.window_start,
                "highest": self.highest,
                "announced": sorted(self.announced),
            }), encoding="utf-8")
        except OSError as e:
            print(f"[warn] could not write {self.path}: {e}", flush=True)

    def check(self, players, now=None):
        """
        Returns the milestone to announce for this player count, or None.

        `now` is injectable so the window logic can be tested without waiting
        eight hours.
        """
        if now is None:
            now = time.time()
        try:
            players = int(players)
        except (TypeError, ValueError):
            return None

        # Window expiry. window_start of 0 means we have never run, which is
        # treated as an expired window so the first observation starts a clean
        # one rather than inheriting an epoch-old timestamp.
        if self.window_seconds and (now - self.window_start) >= self.window_seconds:
            self.window_start = now
            self.highest = 0
            self.announced = set()

        # Exact match only. A count of 35 is not a milestone and announces
        # nothing -- neither 30 (which would be a false statement) nor 40.
        if players not in MILESTONES:
            if players > self.highest:
                self.highest = players
                self._save()
            return None

        # Already said this window -- covers sitting on the number across many
        # polls, and dipping off it and back on.
        if players in self.announced:
            return None

        self.announced.add(players)
        self.highest = max(self.highest, players)
        self._save()
        return players


def load_config():
    if not CONFIG_PATH.exists():
        sys.exit(
            f"ERROR: {CONFIG_PATH.relative_to(REPO).as_posix()} not found.\n"
            f"       Copy {EXAMPLE_PATH.relative_to(REPO).as_posix()} to it and fill it in."
        )
    try:
        cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8-sig"))
    except json.JSONDecodeError as e:
        sys.exit(f"ERROR: {CONFIG_PATH.relative_to(REPO).as_posix()} is not valid JSON: {e}")

    token = cfg.get("token", "")
    # Refuse loudly rather than connecting and sitting there silent, which is
    # indistinguishable from the bot being broken.
    if not token or token == PLACEHOLDER_TOKEN:
        sys.exit(
            f"ERROR: no bot token set in {CONFIG_PATH.relative_to(REPO).as_posix()}.\n"
            "       Get one from the Discord Developer Portal (Applications ->\n"
            "       your app -> Bot -> Reset Token) and put it in 'token'."
        )
    return {
        "token": token,
        "host": cfg.get("game_host", "127.0.0.1"),
        "port": int(cfg.get("game_port", 6666)),
        # Which engine to ask, and where OpenDream answers -- see
        # status_endpoints(). An existing config without these keys gets
        # "auto", which still asks game_host:game_port first.
        "engine": engine_setting(cfg.get("game_engine", "auto")),
        "opendream_host": cfg.get("opendream_topic_host", OPENDREAM_TOPIC_HOST),
        "opendream_port": int(cfg.get("opendream_topic_port", OPENDREAM_TOPIC_PORT)),
        # 10s, not 30s: a full persistence save runs ~18 seconds, so anything
        # slower than that can step straight over one and never observe it
        # live. Polling closer together than the save is long guarantees at
        # least one sample lands inside it, which is what makes the yellow dot
        # line up with the save actually happening rather than trailing it.
        # The endpoint is cheap and fail2topic-exempt, and presence is only
        # pushed on change, so the extra polls cost effectively nothing.
        "poll": max(5, int(cfg.get("poll_seconds", 10))),
        "timeout": max(1.0, float(cfg.get("timeout_seconds", 10))),
        # See the grace-window comment in the poll loop for why this is not 1.
        "offline_after": max(1, int(cfg.get("offline_after_failures", 3))),
        # Milestone announcements are opt-in twice over: the explicit switch
        # must be on AND a channel must be set. Either left alone means the bot
        # behaves exactly as it did before, so an existing config that predates
        # this feature needs no edits at all.
        "milestone_enabled": bool(cfg.get("milestone_announcements", False)),
        "milestone_channel": int(cfg.get("milestone_channel_id", 0) or 0),
        "milestone_window": float(cfg.get("milestone_window_hours", 8) or 0),
    }


def run_once(source, save_window=40):
    """--once: prove the Topic path works without involving Discord at all."""
    try:
        (engine, host, port), data = source.fetch(10.0)
    except TopicError as e:
        print(f"UNREACHABLE: {e}")
        return 1
    text, state = format_presence(data, save_window)
    print(f"engine:   {ENGINE_NAMES[engine]} ({host}:{port})")
    print(f"presence: Watching {text}")
    print(f"state:    {state}")
    print(f"raw:      {json.dumps(data, indent=2, sort_keys=True)}")
    return 0


def main():
    ap = argparse.ArgumentParser(description="Discord bot mirroring FS13 server status.")
    ap.add_argument("--once", action="store_true",
                    help="Poll once, print the result, and exit. Does not touch Discord -- "
                         "use this to check host/port and the Topic wire format first.")
    ap.add_argument("--host", help="Override game_host (BYOND) from the config.")
    ap.add_argument("--port", type=int, help="Override game_port (BYOND) from the config.")
    ap.add_argument("--engine", choices=ENGINE_CHOICES,
                    help="Override game_engine from the config: byond, opendream, or auto "
                         "(ask both, report whichever answers).")
    ap.add_argument("--opendream-port", type=int,
                    help="Override opendream_topic_port from the config.")
    ap.add_argument("--managed", action="store_true",
                    help="Marks this as a SERVER-started bot: writes the PID file so the "
                         "server may stop it. Passed by scripts/discord_bot_start (BYOND) and "
                         "scripts/opendream/discord-bot.ps1 (OpenDream). Run "
                         "WITHOUT it and the server will never stop or otherwise touch "
                         "this bot.")
    args = ap.parse_args()

    # --once needs no token, so don't demand one just to test connectivity.
    if args.once:
        host = args.host or "127.0.0.1"
        port = args.port or 6666
        engine = args.engine or "auto"
        od_host = OPENDREAM_TOPIC_HOST
        od_port = args.opendream_port or OPENDREAM_TOPIC_PORT
        if CONFIG_PATH.exists():
            try:
                cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8-sig"))
                host = args.host or cfg.get("game_host", host)
                port = args.port or int(cfg.get("game_port", port))
                engine = args.engine or engine_setting(cfg.get("game_engine", engine))
                od_host = cfg.get("opendream_topic_host", od_host)
                od_port = args.opendream_port or int(cfg.get("opendream_topic_port", od_port))
            except (json.JSONDecodeError, ValueError):
                pass
        return run_once(StatusSource(status_endpoints(engine, host, port, od_host, od_port)))

    cfg = load_config()
    source = StatusSource(status_endpoints(
        args.engine or cfg["engine"],
        args.host or cfg["host"],
        args.port or cfg["port"],
        cfg["opendream_host"],
        args.opendream_port or cfg["opendream_port"],
    ))

    # Refuse to become a second bot. Two instances sharing one token both push
    # presence and fight over it. Checked here rather than in the wrappers so
    # it holds however the bot was launched -- including catching a bot YOU
    # started by hand, which the server otherwise knows nothing about.
    #
    # The newcomer is the one that backs off. Nothing here ever kills the bot
    # that is already running.
    if not claim_lock():
        print(f"Another Discord status bot is already running (PID "
              f"{_read_pid(LOCK_PATH)}). Not starting a second one.", flush=True)
        return 0

    try:
        import discord
        from discord.ext import tasks
    except ImportError:
        release_files()
        sys.exit("ERROR: discord.py is not installed.  pip install discord.py")

    # No privileged intents: this bot only ever sets its own presence. Asking
    # for members/message_content would make it fail to start until they were
    # enabled in the developer portal, for no benefit.
    client = discord.Client(intents=discord.Intents.none())

    status_for = {
        "up": discord.Status.online,
        "saving": discord.Status.idle,
        "down": discord.Status.dnd,
    }

    # Last applied presence. Discord rate-limits presence updates, and a quiet
    # server produces an identical line every interval, so only push on change
    # (or once per PRESENCE_REASSERT_SECONDS, see apply()).
    last = {"text": None, "state": None, "at": 0.0}
    # Consecutive failed polls, for the grace window below.
    misses = {"count": 0}
    # Has this bot EVER reached the server? Until it has, "unreachable" means
    # "not up yet", not "went down" -- see the cold-start handling in poll().
    contacted = {"ever": False}
    # The (engine, host, port) that answered the last good poll, so a change of
    # engine is logged once rather than on every poll.
    answering = {"endpoint": None}

    milestones = (MilestoneTracker(cfg["milestone_window"])
                  if (cfg["milestone_enabled"] and cfg["milestone_channel"]) else None)
    if cfg["milestone_enabled"] and not cfg["milestone_channel"]:
        print("[milestone] milestone_announcements is on but milestone_channel_id "
              "is unset -- no announcements will be posted.", flush=True)
    # Resolved once on ready rather than per poll -- see announce_channel().
    channel = {"obj": None}

    def _load_last_advert():
        try:
            return str(json.loads(ADVERT_STATE_PATH.read_text(encoding="utf-8"))
                       .get("last_advert_id", ""))
        except (OSError, ValueError, TypeError, AttributeError):
            return ""

    advert = {"last_id": _load_last_advert()}

    def _load_last_shard_advert():
        try:
            return str(json.loads(SHARD_ADVERT_STATE_PATH.read_text(encoding="utf-8"))
                       .get("last_shard_advert_id", ""))
        except (OSError, ValueError, TypeError, AttributeError):
            return ""

    shard_advert = {"last_id": _load_last_shard_advert()}

    def _load_last_shard_lifecycle():
        try:
            return str(json.loads(SHARD_LIFECYCLE_STATE_PATH.read_text(encoding="utf-8"))
                       .get("last_shard_lifecycle_id", ""))
        except (OSError, ValueError, TypeError, AttributeError):
            return ""

    shard_lifecycle = {"last_id": _load_last_shard_lifecycle()}

    async def post_shard_advert(data, engine):
        """
        Posts a new shard's join link, if there's one this bot hasn't
        already posted -- same delivery reasoning as post_advert() (the
        game has no bot token, only webhook URLs). Unlike post_advert(),
        there's no expiry check on the DM side (see GLOB.shard_advert_id's
        own doc comment, shards.dm) -- dedup here is purely "is this a
        newer id than the last one I posted", so a shard created while this
        bot was offline still gets announced once it reconnects.

        The join link follows `engine`, the engine that answered this poll
        (join_text()).

        Never raises: a failed post must not take down the presence loop.
        """
        if not channel["obj"]:
            return
        shard_advert_id = str(data.get("shard_advert_id") or "")
        if not shard_advert_id or shard_advert_id == shard_advert["last_id"]:
            return

        # Recorded BEFORE the send, same reasoning as post_advert().
        shard_advert["last_id"] = shard_advert_id
        try:
            SHARD_ADVERT_STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
            SHARD_ADVERT_STATE_PATH.write_text(
                json.dumps({"last_shard_advert_id": shard_advert_id}), encoding="utf-8"
            )
        except OSError as e:
            print(f"[shard_advert] could not persist {SHARD_ADVERT_STATE_PATH}: {e}", flush=True)

        shard_id = str(data.get("shard_advert_shard_id") or "a new shard")
        host = str(data.get("shard_advert_host") or "")
        port = str(data.get("shard_advert_port") or "")
        join = join_text(engine, host, port)

        try:
            # Join link as a markdown hyperlink inside the description, not
            # a native Discord Button -- Discord's button URL validation
            # commonly rejects non-http(s) schemes like byond:// and ss14://
            # (the same reason tools/discord_rpc's own Rich Presence button
            # needs an https-redirector workaround), while a plain markdown
            # link in an embed/message renders and works fine with any scheme.
            description = f"**{shard_id}** is now available."
            if join:
                description += f"\n{join}"
            embed = discord.Embed(
                description=description,
                colour=0x3B83BD,
            )
            await channel["obj"].send(embed=embed)
            print(f"[shard_advert] posted shard advert {shard_advert_id} ({shard_id})", flush=True)
        except Exception as e:
            print(f"[shard_advert] could not post {shard_advert_id}: {e}", flush=True)

    async def post_shard_lifecycle(data):
        """
        Posts a shard start/stop, if there's one this bot hasn't already
        posted -- same delivery/dedup reasoning as post_shard_advert(), just
        a separate event stream (start/stop happen repeatedly for the same
        shard, unlike creation).

        Never raises: a failed post must not take down the presence loop.
        """
        if not channel["obj"]:
            return
        shard_lifecycle_id = str(data.get("shard_lifecycle_id") or "")
        if not shard_lifecycle_id or shard_lifecycle_id == shard_lifecycle["last_id"]:
            return

        # Recorded BEFORE the send, same reasoning as post_shard_advert().
        shard_lifecycle["last_id"] = shard_lifecycle_id
        try:
            SHARD_LIFECYCLE_STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
            SHARD_LIFECYCLE_STATE_PATH.write_text(
                json.dumps({"last_shard_lifecycle_id": shard_lifecycle_id}), encoding="utf-8"
            )
        except OSError as e:
            print(f"[shard_lifecycle] could not persist {SHARD_LIFECYCLE_STATE_PATH}: {e}", flush=True)

        shard_id = str(data.get("shard_lifecycle_shard_id") or "a shard")
        event = str(data.get("shard_lifecycle_event") or "changed")

        try:
            # Green for started, grey for stopped -- distinct from the blue
            # creation advert so the three shard-related posts read
            # differently from each other at a glance.
            colour = 0x57F287 if event == "started" else 0x99AAB5
            embed = discord.Embed(
                description=f"**{shard_id}** {event}.",
                colour=colour,
            )
            await channel["obj"].send(embed=embed)
            print(f"[shard_lifecycle] posted shard lifecycle {shard_lifecycle_id} ({shard_id} {event})", flush=True)
        except Exception as e:
            print(f"[shard_lifecycle] could not post {shard_lifecycle_id}: {e}", flush=True)

    async def post_advert(data):
        """
        Posts a pending "Advertise to Players" request, if there is a new one.

        The game cannot post this itself -- it has no Discord token, only
        webhook URLs -- so it records the advert and this bot delivers it to
        the same channel milestones use. See persistence_advertise.dm.

        Never raises: a failed advert must not take down the presence loop.
        """
        if not channel["obj"]:
            return
        advert_id = str(data.get("advert_id") or "")
        if not advert_id or advert_id == advert["last_id"]:
            return

        # Recorded BEFORE the send, not after. If the send fails we still do
        # not want to retry it every 10 seconds forever -- an advert is a
        # ping, and spamming one because Discord hiccuped is far worse than
        # dropping it.
        advert["last_id"] = advert_id
        try:
            ADVERT_STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
            ADVERT_STATE_PATH.write_text(json.dumps({"last_advert_id": advert_id}),
                                         encoding="utf-8")
        except OSError as e:
            print(f"[advert] could not persist {ADVERT_STATE_PATH}: {e}", flush=True)

        who = str(data.get("advert_by") or "An admin")
        try:
            players = int(float(data.get("advert_players", 0)))
        except (TypeError, ValueError):
            players = 0

        # Names which specific server is asking, only when it's part of a
        # central group (central_server_id, get_serverstatus) -- otherwise
        # this is exactly the same single-line message as before this
        # existed. Without it, two different central-linked servers/shards
        # advertising to the same channel would be indistinguishable.
        server_id = data.get("central_server_id")
        on_server = f" on **{server_id}**" if server_id else ""

        try:
            embed = discord.Embed(
                # No title/author -- description only, same shape as milestones.
                description=f"**{who}** is looking for more players{on_server} -- "
                            f"{players} online right now.",
                colour=0x3B83BD,
            )
            # The ping MUST be in content. Mentions inside an embed render as
            # inert text and notify nobody, which would make this verb look
            # like it worked while doing nothing.
            #
            # allowed_mentions is stated explicitly rather than relying on the
            # library default: it is the difference between a real ping and a
            # grey "@here" nobody is notified by, and it should not depend on
            # what a future default happens to be. everyone=True is what covers
            # @here as well as @everyone.
            #
            # The BOT ALSO NEEDS the "Mention @everyone, @here, and All Roles"
            # permission in this channel -- without it Discord accepts the
            # message and silently declines to notify anyone.
            await channel["obj"].send(
                content="@here",
                embed=embed,
                allowed_mentions=discord.AllowedMentions(everyone=True),
            )
            print(f"[advert] posted advert {advert_id} from {who} ({players} online)",
                  flush=True)
        except Exception as e:
            print(f"[advert] could not post {advert_id}: {e}", flush=True)

    async def announce(players):
        """Posts a milestone embed, if one is due. Never raises."""
        if not milestones or not channel["obj"]:
            return
        milestone = milestones.check(players)
        if not milestone:
            return
        try:
            embed = discord.Embed(
                # No title/author of any kind -- description only.
                description=f"**{milestone} players** are online right now.",
                colour=0x3B83BD,
            )
            await channel["obj"].send(embed=embed)
            print(f"[milestone] announced {milestone} (count {players})", flush=True)
        except Exception as e:
            # Bad channel, missing Send Messages, rate limit -- log and carry
            # on. The presence line is this bot's actual job and must not go
            # down because an announcement channel is misconfigured.
            print(f"[milestone] could not post {milestone}: {e}", flush=True)

    async def apply(text, state):
        now = time.monotonic()
        if (last["text"] == text and last["state"] == state
                and now - last["at"] < PRESENCE_REASSERT_SECONDS):
            return
        status = status_for[state]
        activity = discord.Activity(type=discord.ActivityType.watching, name=text)
        # change_presence() only sends a live update for this session. The
        # client.status/client.activity setters are what discord.py replays on
        # a re-IDENTIFY, so without them a reconnect comes back as green.
        client.status = status
        client.activity = activity
        await client.change_presence(status=status, activity=activity)
        changed = (last["text"], last["state"]) != (text, state)
        last["text"], last["state"], last["at"] = text, state, now
        if changed:
            print(f"[presence] {state}: {text}", flush=True)

    @tasks.loop(seconds=cfg["poll"])
    async def poll():
        # Every line below runs inside this one try, right down to the final
        # apply() -- discord.py's @tasks.loop silently CANCELS the whole loop
        # on any exception it doesn't catch itself, with no further callback.
        # This bot is meant to poll forever, for however long the server stays
        # down, with no self-termination and no manual restart ever required --
        # so nothing this loop does may be allowed to quietly stop it running.
        # Catching Exception broadly here is deliberate: this loop's job is to
        # keep running forever, cycle after cycle, and NOTHING it does
        # justifies letting that stop.
        try:
            # Off the event loop: fetch_status() is a blocking socket call, and
            # during a save the server can take the full timeout to answer.
            # Calling it inline would stall discord.py's gateway heartbeat for
            # that whole time, which at a short poll interval is enough to get
            # the bot disconnected.
            endpoint, data = await asyncio.to_thread(source.fetch, cfg["timeout"])
        except Exception as e:
            if not isinstance(e, TopicError):
                print(f"[poll] unexpected error (treating as a miss so "
                      f"polling keeps running): {e!r}", flush=True)
            # A failed poll is expected, not exceptional -- the server is down,
            # restarting, or busy. Crucially it does NOT immediately mean
            # "offline": BYOND is single-threaded and serves world.Topic() on
            # the same thread that runs the persistence save, so a save long
            # enough to block past the socket timeout looks exactly like a dead
            # server. Flipping straight to red would show "offline" precisely
            # during a save -- the opposite of the truth, at the one moment
            # someone is most likely to be looking.
            #
            # So hold the last known presence for a few consecutive misses
            # before declaring offline. A genuinely dead server still goes red,
            # just a poll or two later; a save-induced blip never shows at all.
            misses["count"] += 1

            # COLD START: the bot has never once reached the server. That is
            # not an outage, it is a server still coming up -- BYOND is
            # single-threaded and does not answer world.Topic() at all while
            # it initialises, which for a full persistence boot is a long time.
            #
            # Reporting "server offline" here would simply be false -- the
            # server is booting perfectly normally, at exactly the moment
            # someone is most likely to be watching for it to come back. So
            # hold a neutral "waiting" state indefinitely until it answers
            # once. There is no timeout on this, deliberately: the bot never
            # gives up and never kills itself over an outage of any length,
            # managed or hand-started -- it just keeps polling and picks the
            # session back up the instant the server answers again, whether
            # that's ten seconds or ten hours later.
            if not contacted["ever"]:
                await apply("waiting for server", "saving")
                print(f"[poll] no contact yet (server still starting?): {e}", flush=True)
                return

            # Nothing to hold on to if we have never had a good poll (bot
            # started while the server was down), and nothing worth holding if
            # we are already showing offline -- otherwise a long outage would
            # log "holding 'server offline'" at itself forever.
            have_good_state = last["text"] is not None and last["state"] != "down"
            within_grace = misses["count"] < cfg["offline_after"]
            if within_grace and have_good_state:
                # Nothing applied -- the previous line stays up. Logged once so
                # a real outage is still visible in the console as it develops.
                print(f"[poll] miss {misses['count']}/{cfg['offline_after']} "
                      f"(holding '{last['text']}'): {e}", flush=True)
                return
            if last["state"] != "down":
                print(f"[poll] unreachable: {e}", flush=True)
            await apply("server offline", "down")
            return

        misses["count"] = 0
        if not contacted["ever"]:
            contacted["ever"] = True
            print("[poll] first contact with the server -- normal reporting from here.",
                  flush=True)
        if endpoint != answering["endpoint"]:
            answering["endpoint"] = endpoint
            engine, answer_host, answer_port = endpoint
            print(f"[poll] status from {ENGINE_NAMES[engine]} at {answer_host}:{answer_port}",
                  flush=True)
        # A separate try from here down: the GAME poll already succeeded, so
        # nothing past this point is a connectivity miss -- an error in
        # announce()/apply() is a Discord-side problem (rate limit, bad
        # permissions, a gateway hiccup), and must not be folded into misses
        # or it would make an unrelated Discord issue look like the game
        # server going down. It still can't be allowed to escape uncaught, for
        # the same reason as the fetch above -- any escaping exception cancels
        # this whole loop.
        try:
            # Only on a successful poll -- an unreachable server has no count.
            await announce(data.get("players", 0))
            await post_advert(data)
            await post_shard_advert(data, endpoint[0])
            await post_shard_lifecycle(data)
            # Window = one full poll cycle plus the timeout, so a save is still
            # reported as current on the next poll even when the poll that would
            # have caught it live timed out against the busy world thread.
            text, state = format_presence(data, cfg["poll"] + cfg["timeout"])
            await apply(text, state)
        except Exception as e:
            print(f"[poll] error applying presence (game poll succeeded -- "
                  f"this is Discord-side, not connectivity): {e!r}", flush=True)

    @poll.before_loop
    async def before_poll():
        await client.wait_until_ready()

    @client.event
    async def on_ready():
        print(f"Connected as {client.user}. Polling {describe_endpoints(source.endpoints)} "
              f"every {cfg['poll']}s.", flush=True)

        # Resolved once, not per poll -- a REST round-trip every 10s would be
        # needless traffic. fetch_channel() rather than get_channel(): the
        # client runs on Intents.none(), so there is no guild cache for
        # get_channel() to read and it would silently return None forever.
        # fetch_channel() is a REST call and needs no intents at all.
        if milestones and not channel["obj"]:
            try:
                channel["obj"] = await client.fetch_channel(cfg["milestone_channel"])
                print(f"Milestone announcements -> #{channel['obj']} "
                      f"(every {cfg['milestone_window']}h, {MILESTONES})", flush=True)
            except Exception as e:
                print(f"[milestone] channel {cfg['milestone_channel']} unusable, "
                      f"announcements disabled: {e}", flush=True)

        if not poll.is_running():
            poll.start()

    # Only a server-started bot gets a PID file, and the PID file is the sole
    # thing the server's stop/orphan-sweep will act on. A hand-started bot
    # writes none and is therefore untouchable by the game.
    if args.managed:
        write_pid_file()

    try:
        client.run(cfg["token"], log_handler=None)
    except discord.LoginFailure:
        sys.exit("ERROR: Discord rejected the token. Check 'token' in "
                 f"{CONFIG_PATH.relative_to(REPO).as_posix()}.")
    finally:
        # Covers Ctrl-C, SIGTERM and a normal return alike -- a stale lock
        # would make the next start think a bot is still running.
        release_files()
    return 0


if __name__ == "__main__":
    sys.exit(main())
