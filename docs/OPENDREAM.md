# Running Frontier Station 13 on OpenDream

FS13 is moving from BYOND to [OpenDream](https://github.com/OpenDreamProject/OpenDream),
an MIT-licensed reimplementation of the DM engine built on Space Station 14's
Robust Toolbox. Players join with the client package this repository builds
(FS13.Login) or the Space Station 14 launcher; no BYOND account is involved.
BYOND's client cannot connect to an OpenDream server and vice versa, so during
the transition the two engines run as two servers that share the same central
database (characters, money, factions and ship schematics carry across).

**Using it?** The guides in [`docs/opendream/`](opendream/README.md) cover
running a server, the client package and the auth service step by step; start
with `docs/opendream/README.md`. This document is the engineering reference for
the `opendream` branch: how the port works, build and export details, the rules
for DM code that compiles on both engines, and the known gaps. The licensing
picture is in `THIRD_PARTY_LICENSES.md`.

## Layout

| What | Where |
| --- | --- |
| Game (this repo, AGPL-3.0) | the repo root, branch `opendream` |
| Engine: OpenDream fork, MIT | `engine/` submodule (`2cwldys/OpenDream`, branch `fs13`) |
| Map editor | `tools/StrongDMM/` submodule (GPL-3.0, pinned release) |
| 64-bit rust_g for OpenDream | `rust_g64.dll` / `librust_g64.so` beside the 32-bit BYOND ones; `rust_g64.dll.patch` records how it was built |
| Compiler output | `aurorastation.json` beside the `.dme` (gitignored) |

## Repositories

Three repositories, three licenses, no code crossing between them:

| Repository | License | Holds | Depends on |
| --- | --- | --- | --- |
| `Frontier-Station-13` (this one) | AGPL-3.0 | the game: DM code, maps, icons, sounds, tgui, configs, scripts, CI | `engine/` submodule, `tools/StrongDMM/` submodule, 64-bit rust_g binaries built from the Aurora rust-g fork |
| `2cwldys/OpenDream`, a GitHub fork of `OpenDreamProject/OpenDream` | MIT | the engine fork: upstream OpenDream on `master`, plus the `fs13` branch with FS13's engine fixes (each also offered upstream) | `RobustToolbox/` submodule (upstream's, MIT), `tools/StrongDMM/` submodule |
| `SpaiR/StrongDMM` (upstream, not forked) | GPL-3.0 | the map editor | -- |

Rules that keep this compliant: engine code never lands in the game repo and
game code never lands in the engine repo (AGPL and MIT stay separate programs;
the game only *runs on* the engine, as it did on BYOND); StrongDMM is only ever
a pinned submodule, never compiled or linked into either (GPL-3.0 is compatible
with AGPL-3.0, and inside the MIT repo it is a mere aggregate); every binary
that is not built from this repo's own sources carries its provenance
(`rust_g64.dll.patch`, `THIRD_PARTY_LICENSES.md`).

Working-copy layout used for the port (any parent folder works; the scripts
find the engine clone beside the game as `..\Frontier-Station-13-OpenDream` or,
the name a plain clone of the fork gets, `..\OpenDream`):

```
D:\FS13\
  Frontier-Station-13\             game clone, branch opendream
    engine\                        -> 2cwldys/OpenDream @ fs13 (submodule)
    tools\StrongDMM\               -> SpaiR/StrongDMM @ release tag (submodule)
    rust_g64.dll (+ .patch)        64-bit rust_g for OpenDream
    aurorastation.json             DMCompiler output (gitignored)
  Frontier-Station-13-OpenDream\   engine fork clone, branch fs13, origin = 2cwldys/OpenDream, upstream = OpenDreamProject
    bin\DMCompiler\                built compiler
    bin\Content.Server\            built server (OpenDreamServer.dll)
    RobustToolbox\                 engine's own submodule
    tools\StrongDMM\
  rust-g\                          Aurora rust-g at v3.1.0+a1 + allow_non_32bit (source of rust_g64.dll)
  dotnet\                          .NET 10 SDK (self-contained)
  rustup\, cargo\                  Rust toolchain for rust_g
  logs\                            every compile/build/boot log of the port
```

## Walkthrough: from this checkout to a server people can join

Every step is a script in this repository; nothing is typed into another tool.
Windows paths are shown, every script has a `.sh` twin.

1. **Publish the two repositories** (once). `D:\FS13\WHICH-REPO-IS-WHICH.txt` is the
   legend. The engine fork goes first, because the game branch points at a
   commit in it. The fork is `https://github.com/2cwldys/OpenDream`, a GitHub fork
   of OpenDreamProject/OpenDream whose `master` already matches upstream: add the
   engine clone (`D:\FS13\Frontier-Station-13-OpenDream`, `origin` = that fork) to
   GitHub Desktop and publish its `fs13` branch. GitHub keeps Actions off in a
   fork until you enable them in its Actions tab; do that for its CI to build
   `fs13`. Then push the game's
   `opendream` branch from a checkout that already has it checked out (the
   port's own clone, `D:\FS13\Frontier-Station-13`), never by switching the live
   server's checkout to it: checking `opendream` out there swaps the files the
   running BYOND server uses. Afterwards, in that clone, `git submodule sync` so
   `engine\` points at GitHub instead of the local folder. A fresh machine gets
   everything with `git clone --recurse-submodules -b opendream <game repo>`.
2. **Toolchain**: nothing to install for building. Every OpenDream script uses
   an installed .NET SDK of the version pinned in `dependencies.sh`
   (`DOTNET_SDK_VERSION`), or downloads that SDK once into `.dotnet\` in this
   repository (gitignored), and completes the `engine\` submodule itself.
   Docker Desktop for the database (as today), BYOND only while the dual-compile
   gate is kept. The player download carries its own .NET runtime; only the
   development builds on this PC (`tools\auth\bin`, `engine\bin`) want the .NET 10
   runtime installed or `DOTNET_ROOT` set.
3. **Build**: `scripts\opendream\build-opendream.ps1 -BuildEngine` (engine + game, first
   time), later `scripts\opendream\build-opendream.ps1`. Before merging anything:
   `scripts\opendream\dual-compile.ps1` must say `BYOND: CLEAN` and `OpenDream: CLEAN`.
4. **Database**: `scripts\db_setup.ps1` as today for the game's MariaDB. For a test
   server next to the live one, `scripts\db_update.ps1 -Database aurora_persist_od -Create`,
   then in the test checkout's `config\dbconfig.txt` set `DATABASE aurora_persist_od`
   and `PORT` to the port the `aurora-db` container publishes (`DB_PORT` in the
   `.env` of the checkout that created it), and check that `SQL_ENABLED` is not
   commented out in its `config\config.txt`. Never point a test server at the
   live schema.
5. **Accounts** (`tools\auth\README.md`): edit `config\authconfig.txt`:
   `STORE mariadb` to keep accounts in the game's database (it reads
   `config\dbconfig.txt`), `UPSTREAM_SS14 on` to also admit Space Station 14
   accounts, `REGISTRATION closed` while you seed. Then
   `scripts\opendream\auth-server.ps1` (leave it running),
   `scripts\opendream\auth-admin.ps1 import-players` (every existing ckey becomes an
   account; hand out the printed passwords), set `REGISTRATION open`.
   For players outside your machine, publish the service behind HTTPS and put
   that address in `PUBLIC_URL`.
6. **Run the server**: `scripts\opendream\run-opendream.ps1 -AuthServer own`
   (`-NoLocalBypass` when you test accounts from the same machine; `-Port N` for
   a second server). Without `-AuthServer` it checks Space Station 14 accounts
   only, like a plain OpenDream server.
7. **Join**: SS14 launcher players direct-connect to `host:1212`. Everyone else
   runs `FS13.Login` from the player download (next section), which signs in,
   fetches the server key and starts the client. On the host itself, for a
   test: `tools\auth\bin\FS13.Login\FS13.Login.exe --auth http://127.0.0.1:5580/ --server 127.0.0.1:1212`
   (built by `auth-server.ps1`; needs the runtime from step 2), after the server
   has printed "Initializations complete". The server log line
   `Approved ... with username <name>` is the proof.
8. **Give players the client**: `scripts\opendream\make-client-package.bat` builds
   `dist\fs13-client-win-x64.zip` and `dist\fs13-client-linux-x64.tar.gz` in one
   run; send players the one for their system. See "Players" below for its
   options. **Package the server for another machine**:
   `scripts\opendream\export-opendream.bat` builds `dist\fs13-server-win-x64\`, described
   under "Exporting"; its `start-server.bat` has an `AUTH_SERVER` line to fill in.

Which provider is in use is decided in two places only: `-AuthServer`
(`own` / a URL / nothing = SS14) on the server command line, and
`UPSTREAM_SS14 on|off` in `config\authconfig.txt` for whether our service also
admits SS14 accounts. Everything else follows from those two.

## What gets built and where

Every row is made by a script in `scripts\`, and none of it is tracked by git.

| What | Made by | Lands in | For |
| --- | --- | --- | --- |
| .NET SDK | any OpenDream script, once, when no suitable SDK is installed | `.dotnet\` | building only, never shipped |
| Engine source | any engine-building script, once | `engine\` (submodule) with its `RobustToolbox\` | building only, never shipped |
| Engine: compiler, server, development client | `scripts\opendream\build-opendream.bat -BuildEngine` | `engine\bin\` | running a server from this checkout |
| Compiled game, OpenDream's `aurorastation.dmb` | `scripts\opendream\build-opendream.bat` | `aurorastation.json` beside `aurorastation.dme` | what the server loads |
| **Player downloads** | `scripts\opendream\make-client-package.bat` (Windows and Linux in one run) | **`dist\fs13-client-win-x64.zip`** and **`dist\fs13-client-linux-x64.tar.gz`**, their unpacked folders, `dist\fs13-client-update-win-x64.zip` and `dist\fs13-client-update-linux-x64.tar.gz` | **the zip and the tar.gz are what you give players** |
| Server package for another machine | `scripts\opendream\export-opendream.bat` | `dist\fs13-server-win-x64\` | copying to a host |
| Account service and FS13.Login, development builds | `scripts\opendream\auth-server.bat` | `tools\auth\bin\` | running the account service here |
| BYOND build, unchanged | your usual BYOND build | `aurorastation.dmb`, `aurorastation.rsc` | the live BYOND server |

## The account service: starting it, and where its address goes

Start it with `scripts\opendream\auth-server.bat` and leave that window open: the service
runs until the window is closed. Its settings are in `config\authconfig.txt`
(`config\example\authconfig.txt` explains every line). Accounts are managed with
`scripts\opendream\auth-admin.bat add|passwd|lock|unlock|show|list|import-players`.

There is one address to set: `PUBLIC_URL` in `config\authconfig.txt`, the
address at which players and the game server reach the service. Everything else
reads it from there:

| Who needs the address | Where it comes from | What you do |
| --- | --- | --- |
| The account service | `LISTEN` (where it listens) and `PUBLIC_URL` (where it is reached), `config\authconfig.txt` | set both once |
| The game server | `scripts\opendream\run-opendream.bat -AuthServer own` reads `PUBLIC_URL`; an exported server reads the `AUTH_SERVER` line of its `start-server.bat` | add `-AuthServer own`, or fill in `AUTH_SERVER` |
| Players, through FS13.Login | `AUTH` in `fs13-login.txt` inside their download, which `make-client-package` fills in from `PUBLIC_URL` (or `-AuthUrl`) | nothing; build a new package if the address changes |
| Players with the SS14 launcher | their Space Station 14 account, which the service checks with Space Station 14 when `UPSTREAM_SS14 on` | nothing |

```
 player's PC                                  your PC or host
 FS13.Login  --- 1. sign in, password ------> account service  (auth-server, PUBLIC_URL)
 game client --- 2. connect ----------------> game server      (run-opendream -AuthServer own)
                                              game server  --- 3. "is this join real?" ---> account service
```

So FS13.Login needs no configuration of its own: the package you build already
names the service. A player can still point it elsewhere by editing
`fs13-login.txt` or with `FS13.Login --auth <address>`, and `FS13.Login --forget`
drops the saved login.

On one PC, for a test, the defaults work as they are: `PUBLIC_URL` is
`http://127.0.0.1:5580/`, and the server is started with `-AuthServer own
-NoLocalBypass`. For players elsewhere the service must be reachable from the
internet: put it behind an HTTPS reverse proxy (Caddy, nginx, Cloudflare), or
at least forward TCP port 5580 to this PC, since passwords travel to it. Set
`PUBLIC_URL` to that public address and build a new client package. The game
server's own port, 1212 by default, needs forwarding too: UDP for the game, TCP
for its status page and the launcher's client download.

## Status and known gaps

As of 2026-11-30, with the engine fork's `fs13` branch:

**Verified.** Both engines compile clean (the dual-compile gate). The server boots
to "Initializations complete" with no engine exceptions. FS13 accounts and Space
Station 14 accounts sign in and join through the account service. The standalone
client package boots, connects and shows the lobby with Frontier Station 13's
title, icon and art.

**Not verified yet.** An end-to-end run of `export-opendream.ps1`: every step was
exercised on its own, the whole script with its engine packaging step was not.
Play past the lobby: character creation, spawn, tgui consoles, chat, Sector View,
drydock. The persistence round trip against a database. The Linux packages.

**Known gaps**, largest first:

* **Shell-outs do not run.** OpenDream has no `shell()`, so `world.shelleo()`
  cannot start anything. Affected: in-game database backups
  (`persistence_backups.dm`), the admin deploy verb and the shard admin verbs.
  The host-side equivalent still works: `scripts\db_schedule_backups.ps1`
  registers the daily `db_backup.ps1` task. The fix belongs in the engine fork:
  an implementation of `shell()`. The Discord status bot does not wait for it:
  `run-opendream` (and `start-server` in a package) starts the bot beside the
  server and stops it when the server exits, and the bot finds the server on
  either engine ([opendream/RUNNING-A-SERVER.md](opendream/RUNNING-A-SERVER.md),
  "Discord status bot"). A running server answered the bot's status query on
  its topic port; the engine choice and the start and stop scripts were checked
  against stand-ins. Not yet run end to end with a server.
* **Boot time.** 10 to 16 minutes to "Initializations complete". The persistence
  station wipe (`persistence_disable_station`, about 195,000 `ChangeTurf` calls
  over three 255x255 z-levels) is 7 to 13 minutes of it.
* **Line of sight on verbs.** The 120 verbs declared `set src in view()` accept
  targets in `range()` instead; see "Accepted warnings".
* **`icon.Crop()` does nothing** yet: flat-icon generation and the spell HUD
  charge overlay get the uncropped icon.
* **Turf reference counts.** A placed turf's reference count still reaches zero
  through normal releases, which means a reference is missing somewhere in the
  engine. The fork keeps the turf alive and logs the first ten cases with their
  stacks; the cause itself is open.
* **Nothing is upstream yet.** The fork's changes, listed under "One codebase,
  two engines" and in the fork's README, have not been offered to
  OpenDreamProject. `2cwldys/OpenDream` is a GitHub fork of
  OpenDreamProject/OpenDream, so each change can go upstream as a pull request
  from a branch there.

## Requirements

* .NET SDK pinned in `dependencies.sh` (`DOTNET_SDK_VERSION`, currently 10.0.x).
  The engine's `global.json` pins 10.0.100 with feature roll-forward.
* The submodules: `git submodule update --init --recursive`
  (the engine pulls Robust Toolbox and its own submodules).
* Everything the BYOND build already needed (bun for tgui, the MySQL database).

## Build and run

Through the normal Juke build (`tools/build/build.bat` / `.sh`):

| Target | Does |
| --- | --- |
| `engine` | `dotnet build` of DMCompiler and OpenDreamServer in `engine/` (Release). |
| `opendream` | Compiles `aurorastation.dme` with DMCompiler into `aurorastation.json`, pinned to the same DM_VERSION/DM_BUILD as the BYOND build. |
| `opendream-build` | `tgui` + `opendream`. |
| `opendream-server` | `opendream-build`, then runs the server on the json (`-p <port>` for the port). |

Directly:

```
scripts\opendream\build-opendream.ps1              # OpenDream only: engine lookup, tgui if missing, DMCompiler, summary (also .sh / .bat)
scripts\opendream\build-opendream.ps1 -BuildEngine # ... building the engine submodule first
scripts\opendream\dual-compile.ps1                 # BYOND AND OpenDream -- the merge gate, see below
cd engine && dotnet bin/Content.Server/OpenDreamServer.dll --cvar opendream.json_path=<abs path>/aurorastation.json
```

`build-opendream` is the OpenDream counterpart of `debug-compile.ps1` and never
runs the BYOND compiler; `debug-compile.ps1` never runs OpenDream's. Only
`dual-compile` runs both.

The server has to be started from the engine directory: Robust mounts its own
`Resources/` and `bin/Content.Server/` relative to it. OpenDream then switches
the working directory to the json's folder, so `config/`, `data/` and the native
libraries resolve exactly as under BYOND.

If the engine binaries live somewhere other than `engine/bin` (for example a
separate engine checkout), point the scripts and the Juke targets at them with
`OPENDREAM_BIN_DIR`; `DOTNET_ROOT` or `DOTNET_EXE` select a dotnet that is not
on PATH.

## Running it here

`scripts\opendream\run-opendream.ps1 [-Port N] [-AuthServer <url>] [-NoLocalBypass]`
starts the server on this checkout's `aurorastation.json` (compile first with
`build-opendream`). It uses this repo's `config\` and `data\` exactly like
DreamDaemon does. Join from the SS14 launcher with the machine's address and
the port, or with `FS13.Login` against your own account service (see
"Accounts" below). Without `-NoLocalBypass` a client on the same machine joins
as `localhost@name` with no account at all.

What three headless boots of this checkout measured (SQL off, 20-minute cap):
initialisation completes in 10 to 16 minutes, of which the persistence station
wipe (`persistence_disable_station`, 195k `ChangeTurf` calls on three z-levels)
is 400 to 760 seconds, atoms 60 s, mapping 40 to 55 s. No engine exceptions
remain after the fork's fixes. Runtimes still logged at boot, all of them FS13's
own and present on BYOND too: `UnregisterSignal` on a null target from
`body_scanconsole/unlink_scanner` during the wipe (signals.dm:73), a qdel loop
on `gravity_generator/part` (garbage.dm:386 CRASH), shuttle `Intrepid` area and
docking-target lookups (shuttle.dm:56, shuttle_autodock.dm:25/46), the `Spark`
landable "not yet registered, retrying" trace, the elevator cargo helper
(unsorted.dm:1140), `shuttle_supply.dm:50`, and the asset cache rejecting
`tgfont.eot`. SSgarbage reports some 8,000 atmospherics objects of the wiped
station as "unable to be GC'd" before hard-deleting them; the engine's
`refcount()` counts references BYOND's does not, so expect that list to be
longer here than on BYOND.

## Exporting: what a host gets, what players get

`scripts\opendream\export-opendream.ps1 [-Platform win-x64|linux-x64] [-Output <dir>]`
builds one deployable folder (default `dist\fs13-server-<platform>`, gitignored;
each run replaces it). With `-Client` it also builds the player download into the
same folder.

* `engine\OpenDreamServer_<platform>\` -- the published engine server with the
  matching client bundled as `Content.Client.zip` ("hybrid ACZ"). That bundle is
  what the SS14 launcher downloads from the server when a player connects, so
  **players need nothing but the launcher and the server's address:port**.
  Players who do not use the launcher get `scripts\opendream\make-client-package.bat`'s
  download; see "Players".
* `game\` -- `aurorastation.json` plus every resource the server loads at
  runtime (icons, sounds, maps, html, tgui bundles, interface, config, rust_g64).
  Development-only material (sources' build tools, SQL migrations, BYOND
  binaries, `.git`) is left out. `config\dbconfig.txt`, `central_dbconfig*.txt`
  and `api_token.txt` are replaced by their `config\example\` versions: no
  credentials ever leave the machine that built the package; the host fills in
  its own. `data\` ships empty.
* `start-server.bat` / `start-server.sh` and a `README.txt` with the above.

The BYOND deliverable (`aurorastation.dmb`/`.rsc` for DreamDaemon) is unchanged
and is not part of this package.

## Players: what they download, how they get updates

The game content never ships to players. Icons, sounds, maps, the interface
and every tgui bundle are streamed by the server when a client connects (the
engine's resource protocol), exactly as DreamSeeker fetched the `.rsc`. What a
player keeps on disk is the **engine client**, which only changes when the
engine fork changes. Two ways to get it:

| Route | Player installs | Game updates | Client (engine) updates | Depends on |
| --- | --- | --- | --- | --- |
| **SS14 launcher** | the launcher, from spacestation14.com | automatic (streamed) | automatic: the launcher downloads the engine build the server names and our `Content.Client.zip` from the server itself (hybrid ACZ) | Space Wizards' launcher, auth and engine CDN |
| **FS13.Login** (player download) | one zip from us; the .NET runtime is inside it | automatic (streamed) | `FS13.Login` compares the server's `build.fork_id` (`fs13-<engine commit>`) with `client\client-version.txt`; when they differ and `fs13-login.txt` names `CLIENT_URL`, it downloads the update zip and swaps `client\` before starting | nothing outside this repository and your host |

**Giving players the game:**

1. Run `scripts\opendream\make-client-package.bat`. Options, all optional:
   `-GameServer your.address:1212` (players are not asked for it),
   `-AuthUrl https://<account service>/` (default: `PUBLIC_URL` of
   `config\authconfig.txt`; it must be an address players can reach),
   `-ClientUrl <folder the update archives are hosted in, ending in />` (turns on
   automatic client updates), `-Platform win-x64` or `-Platform linux-x64` (one
   package only; the default builds both from the same engine build).
2. Send players `dist\fs13-client-win-x64.zip` (Windows, about 230 MB) or
   `dist\fs13-client-linux-x64.tar.gz` (Linux, about 220 MB): Discord, a GitHub
   release, a website. Windows players unzip it and run `FS13.Login.exe`; Linux
   players unpack it with `tar xzf` and run `./FS13.Login` in a terminal. Nothing
   to install: the game client and the .NET runtime are inside. FS13.Login checks
   what the client needs from the system first (the Visual C++ runtime on
   Windows, the distribution's libraries on Linux through
   `install-dependencies.sh`) and offers to install it (CLIENT.md).
3. Build a new package only when the engine fork changes or one of the
   addresses changes. Game updates need no new package: the server sends the
   game content at every connect.

Inside a package: `FS13.Login.exe` (Linux: `FS13.Login` and
`install-dependencies.sh`), `fs13-login.txt` (the addresses), `README.txt` for
players, and `client\`, the game client with the embedded Chromium that
`browse()` and tgui windows need, and `client\requirements.txt`, what FS13.Login
checks first. The Linux archives are tar.gz because a tar.gz keeps the programs'
execute permission. `dist\fs13-client-update-win-x64.zip` and
`dist\fs13-client-update-linux-x64.tar.gz` (about 200 MB each) are `client\` alone:
host them in the `-ClientUrl` folder (a GitHub release asset
works, `releases/latest/download/<name>` is a stable address) and FS13.Login
swaps the client by itself whenever the server's `build.fork_id`
(`fs13-<engine commit>`) differs from the player's `client\client-version.txt`.
Players get the new client on their next sign-in. A delta tool (DeltaPatcher)
could shrink that download later; with engine updates this rare, a full zip is
the simpler first version. The SS14-launcher route needs none of this.

Both client routes carry Frontier Station 13's own window title, taskbar icon
and loading picture from `tools\branding\generated\` (committed, laid out like the
client's resources): `make-client-package` copies it into the player download and
`export-opendream` into the `Content.Client.zip` the launcher downloads. The
window and taskbar icon is the game's own `icons\ss13_64.png`, the same file the
BYOND client's window uses (`interface\skin.dmf`), and `FS13.Login.exe` carries
it too (`tools\branding\fs13.ico`). The loading picture is
`tools\branding\logo.png`, the lobby title art. After changing either, run
`python tools\branding\make_icons.py`, commit, and rebuild the packages.

## Accounts, logins and ckeys

A player's `ckey` on OpenDream is their Robust session username
(`DreamObjectClient.cs`: `ckey = Ckey(Connection.Key)`), and who may hold a
username is decided by the engine's auth settings, not by BYOND or by us:

| `auth.mode` (server cvar) | Who can join | Username = ckey |
| --- | --- | --- |
| `Required` (engine default) | players logged into an account on the auth server named by `auth.server` -- Space Station 14's by default, which is free and has nothing to do with BYOND | their account name: unique and verified |
| `Optional` | the above, plus unauthenticated guests | guests get a `guest@` prefix, so they can never collide with a real account -- but one guest can type another guest's name |
| `Disabled` | anyone, any name | whatever they typed |

Plus `auth.allowlocal` (default on): connections from the same machine may skip
auth even under `Required`, with a `localhost@` prefix -- that is what makes a
local test need no account at all.

What that means for FS13, whose persistence is keyed entirely by ckey:

* **Fully independent of SS14 and BYOND, in this repository.** `tools\auth` is
  FS13's own account service (`FS13.Auth`): the server side of the engine's
  authentication protocol, so `auth.server` pointed at it makes `Required`
  verify players against *your* database. Beside it is `FS13.Login`, the
  player's sign-in tool that starts the standalone client the way the SS14
  launcher would. `tools\auth\README.md` has the details; the short form:

  ```
  scripts\opendream\auth-server.ps1                                   # the account service (port 5580)
  scripts\opendream\run-opendream.ps1 -AuthServer own -NoLocalBypass  # the game server verifies against it
  scripts\opendream\auth-admin.ps1 import-players                     # existing ckeys become accounts
  scripts\opendream\make-client-package.bat                          # the player downloads: dist\fs13-client-win-x64.zip, dist\fs13-client-linux-x64.tar.gz
  ```

  Three lines in `config\authconfig.txt` decide the rest: `STORE mariadb` puts
  the accounts in the game's own database (read from `config\dbconfig.txt`,
  tables `auth_accounts`/`auth_sessions`/`auth_ss14_claims` beside the persistence tables, one
  backup); `UPSTREAM_SS14 on` lets Space Station 14 accounts join the same
  server through the SS14 launcher, because a join our service does not know is
  checked against SS14's auth server and its answer passed through (both kinds
  of account at once, one `auth.server` setting; `off` = FS13 accounts only);
  `REGISTRATION open|closed`. The SS14 launcher also works directly against our
  service (`SS14_LAUNCHER_OVERRIDE_AUTH_URL`), and SS14's public auth remains
  the zero-setup default when `-AuthServer` is not given: none of this is
  required to start, all of it is required to be independent.
* **Never run a persistence server with `Disabled`, and treat `Optional` as
  testing-only**: a guest can claim any guest name, i.e. any other guest's
  characters, bank account and ships. `Required` -- against your own service
  or SS14's -- is the only mode where a ckey is proof of identity, which is
  what the presence lock and the central database assume.
* **Ckey continuity.** A BYOND player's ckey (`ccw2007`) carries over when
  their account name is the same. With your own service that is a decision,
  not luck: run it with `REGISTRATION closed`, create every existing player's
  account under their BYOND key with `auth-admin add`, hand out the passwords,
  then open registration for newcomers. Players who end up under another name
  need their rows re-keyed once (an admin "move ckey" tool is a cutover item).
  Local tests under `localhost@` likewise create characters under a different
  ckey than the live one; `-NoLocalBypass` makes a local test use real accounts.

## Two servers, one universe (the transition)

BYOND's client cannot join an OpenDream server, so until cutover the game runs
as two servers. FS13 already has the machinery for exactly that: the central
database (`SScentraldb`, `docs/cross_server_persistence.md`, `docs/central for
dummies.txt`). Each server keeps its **own local schema** (world state, turfs,
machinery, local tables) and shares the **central** one (characters today via
`CENTRAL_SYNC_CHARACTERS`, with the presence lock guaranteeing a character is
live on one server at a time; money/factions/ship schematics are on the central
roadmap and still local). The OpenDream server is therefore just another
server in the central group -- it is not the Docker "shard" tooling
(`scripts\central\db_central_add_shard.ps1` builds BYOND runtime containers),
but it uses the same central login/registration path:

1. Local schema: `scripts\db_update.ps1 -Database aurora_persist_od -Create`
   (same `aurora-db` container, separate schema; the live `aurora_persist` is
   never touched). Point the OpenDream server's `config\dbconfig.txt` at it
   (same ADDRESS/PORT as the live one -- on this machine the container is
   published on 27015 -- different DATABASE).
2. Central: give it its own central login with
   `scripts\central\db_central_add_server.ps1` (DML-only grant, as every
   server gets), set `CENTRAL_SQL_ENABLED`, a distinct `CENTRAL_SERVER_ID`, and
   `central_dbconfig.txt` -- the steps in `docs/central for dummies.txt`.
3. Run it on a different port than the BYOND server. Players pick an engine by
   which server they join; their character follows them through the central
   database and the presence lock stops the same character being on both.

Testing (phase 3 of the test flow) uses step 1 alone, with central off, so a
test server can never reach the live data.

## One codebase, two engines

Every OpenDream-specific line of DM is behind `#ifdef OPENDREAM` -- a macro only
OpenDream's compiler defines -- so BYOND compiles the tree exactly as before,
and `main` and `opendream` stay mergeable both ways. The rules:

* Something OpenDream lacks (`shell()`, `world.Profile()`, `client.MeasureText()`,
  `set instant`, byondapi): keep the BYOND code, add an `#ifdef OPENDREAM` branch
  that degrades gracefully. Existing examples: `code/__HELPERS/shell.dm`,
  `code/controllers/subsystems/profiler.dm`, `code/modules/balloon_alert/balloon_alert.dm`,
  `code/modules/mapping/reader.dm`, `code/defines/procs/dbcore.dm`.
* Something that only differs by name: a macro in `code/__DEFINES/byond_compat.dm`
  (`Find_char` -> `Find`, `Replace_char` -> `Replace`).
* Something the engine genuinely should do: fix it in the engine fork, and send
  the same change upstream. The fork's `fs13` branch so far: `walk_away()`,
  `Find()` on savefile directory lists, turfs that can no longer be destroyed
  inside their map cell (`del(turf)` resets to `world.turf` as on BYOND; the
  source of every boot-time NullReferenceException), null-safe appearance
  reads in `range()`/`orange()`, `jointext()` bounds clamped like BYOND,
  `turf.contents` assignment, `call_ext()(arglist(...))`, and the client
  honouring `sight = BLIND` (the lobby mob is blind; without it the map tile
  under the lobby mob showed through the lobby art).
* Something where the engine's semantics differ in a way the game must not rely
  on: an `#ifdef OPENDREAM` branch with the reason written next to it. Existing
  example: `/turf/Destroy()` returns `QDEL_HINT_IWILLGC` on OpenDream because
  its `refcount()` counts the map cell's hold on a turf, so a queued turf would
  never read as collected and SSgarbage would `del()` it.
* BYOND 515 pointers (`&var` / `*ptr`) do not exist in OpenDream. Signal
  out-parameters use `OUT_PARAM` / `OUT_VAL` / `OUT_SET` (`code/__DEFINES/dcs/signals.dm`)
  on both engines instead.
* Modified types in code (`/obj/foo{bar = 1}`) are ignored by OpenDream. Use the
  consumer's own mechanism instead: `component_types` takes `/obj/item/stack/x = amount`,
  `spawn_cartridges` takes `type = temperature`, `/obj/random` subtypes set
  values in `post_spawn()`.
* The 64-bit runtime loads `rust_g64.dll` / `librust_g64.so` (`code/__DEFINES/rust_g.dm`);
  rebuild them from the Aurora rust-g fork as described in `rust_g64.dll.patch`
  whenever the 32-bit ones are updated.

### The merge gate

Before anything is merged into `opendream` (and before `opendream` is ever
merged anywhere), `scripts\opendream\dual-compile.ps1` must report both `BYOND: CLEAN`
and `OpenDream: CLEAN`. The BYOND half is the usual `debug-compile.ps1 -ReportOnly`;
the OpenDream half is `build-opendream.ps1 -CompileOnly`, which runs without
`--suppress-unimplemented` on purpose so every remaining engine gap stays
visible in its warning summary. CI's `lint-opendream` job is the same compile
plus `--define=CIBUILDING`: that define turns on the extra code-coverage
defines in `code/__linters.dm` (unit tests, debug paths) and the strict
`EmptyBlock` pragma in `code/___linters/odlint.dm`, which only make sense for
linting. A plain OpenDream compile is a real, runnable build and must never
have them, or the server boots into the unit-test harness and deletes the world.

### Accepted warnings

These remain in the OpenDream compile and are expected:

* `set src in view()` falls back to `range()` (120 verbs): no line of sight
  requirement for those verbs' targets on OpenDream.
* `set src = usr.loc` / `set src = world.contents` (5 verbs): same class.
* `/world.OpenPort()` (TGS DMAPI, 6 sites): the DMAPI is vendored and updated by
  `update_tgs_dmapi.yml`; it already carries OpenDream support of its own.
* `/icon.Crop()` (2 sites: flat-icon generation, spell HUD charge overlay): the
  engine has the proc as a stub; the result is an un-cropped icon until it is
  implemented in the fork.
* `Empty block` (2 sites, `code/game/dna/genes/disabilities.dm`): `testing()`
  compiles to nothing outside test builds and leaves an empty `else`. A warning
  in runtime builds; the CI lint defines `TESTING`, so it never sees one.

## Test flow

Phase gates, in order. Each one is a hard stop until it passes.

1. **Compile.** `scripts\opendream\build-opendream.ps1` for the OpenDream build on its own
   (`-BuildEngine` the first time), then `scripts\opendream\dual-compile.ps1` as the gate:
   `BYOND: CLEAN`, `OpenDream: CLEAN`, and the OpenDream warning summary contains
   only the accepted categories above.
2. **Headless boot.** Start the server as above with SQL disabled in a local
   copy of `config/config.txt` (comment out `SQL_ENABLED`; never point a test
   server at the live database). It must reach "Initializations complete" with
   no runtime errors in the console that BYOND does not also produce. Passed
   on 2026-11-30 (see "Running it here" for the numbers and the list of
   remaining FS13 runtimes).
3. **Database.** Walkthrough step 4: a separate schema, `dbconfig.txt` pointed
   at it, `SQL_ENABLED` on. Boot again: persistence must load and save a full
   round trip (characters, inventory, factions, drydock ships) across a server
   restart, and `SSdbcore`/`SScentraldb` must report connected.
4. **Client.** From the SS14 launcher (direct connect to the server's address)
   or `FS13.Login` + `OpenDreamClient` against `scripts\opendream\auth-server.ps1` with
   the server started `-AuthServer own -NoLocalBypass`: the server log must say
   "Approved ... with username <account> user ID <id>".
   Then: log in, character creation, cryopod choice, spawn, open a tgui
   console, chat (tgui-panel / goonchat pane), hear lobby music, open and
   leave Sector View, drydock retrieve and stash a ship. Compare each against
   BYOND for visual/behavioural parity.
5. **Unit and map tests.** The former DreamDaemon CI jobs run headless on the
   OpenDream server with the same defines; all green.
6. **Closed playtest.** Regular players on an OpenDream server alongside the
   live BYOND one, sharing the central database. Record `world.cpu` /
   `world.map_cpu` on both for the same map and player count.
7. **Cutover.** `opendream` becomes `main`; BYOND download/compile leave CI,
   `BUILD.bat` and the scripts; bapi/auxtools/tracy and the `#ifndef OPENDREAM`
   branches are removed; README/CONTRIBUTING describe the launcher.
