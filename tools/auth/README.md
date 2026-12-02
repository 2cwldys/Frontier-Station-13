# FS13 account service

> How to run it, step by step: [`docs/opendream/ACCOUNTS.md`](../../docs/opendream/ACCOUNTS.md).
> This README is the developer reference.

Your own login server for Frontier Station 13 on OpenDream. It is the server
side of the authentication protocol built into the engine (Robust Toolbox), the
same one the Space Station 14 launcher and `auth.spacestation14.com` speak, so
the engine's normal `auth.mode Required` verifies every player against **this**
database. No BYOND account, no third party, and Space Station 14 accounts can
keep working beside it or be switched off with one line.

Two programs, both in this folder, both plain .NET 10 console applications:

| Program | Runs on | Does |
| --- | --- | --- |
| `FS13.Auth` | the host, next to the game server | accounts, passwords, login tokens, the join check the game server asks for, the hand-off to Space Station 14's auth for SS14 accounts; an admin command line |
| `FS13.Login` | the player's machine, next to `OpenDreamClient` | signs the player in (FS13 or SS14 account), fetches the server's key, starts the client with the login the way the launcher would |

## Run it

```
scripts\opendream\auth-server.ps1                      # builds both tools the first time, then serves on config\authconfig.txt
scripts\opendream\run-opendream.ps1 -AuthServer own -NoLocalBypass
scripts\opendream\auth-admin.ps1 import-players        # one account per existing ckey, passwords printed once
scripts\opendream\auth-admin.ps1 add <name>            # or REGISTRATION open and players register themselves
tools\auth\bin\FS13.Login\FS13.Login.exe --auth http://127.0.0.1:5580/ --server 127.0.0.1:1212
                                             # sign in and play, on the host itself
```

(`.sh` and `.bat` twins of every script exist.) `config\example\authconfig.txt`
documents every setting; the three that matter:

| Line | Choice |
| --- | --- |
| `STORE sqlite data/auth/accounts.db` | a file, nothing to set up |
| `STORE mariadb` | **the game's own database**: the service reads `config\dbconfig.txt` and keeps `auth_accounts`, `auth_sessions` and `auth_ss14_claims` beside the persistence tables, one database, one backup. `DB_*` lines point it at a separate schema instead (`scripts\opendream\auth-db-setup.ps1` creates one). |
| `UPSTREAM_SS14 on` | **both kinds of account at once.** A join this service does not know is checked against Space Station 14's auth server, the question the game server would otherwise have asked it directly. SS14 players keep using the SS14 launcher, FS13 players use `FS13.Login` or the launcher with `SS14_LAUNCHER_OVERRIDE_AUTH_URL`. `off` = FS13 accounts only. |

Backups: `scripts\db_backup` saves every account with each database backup, as
`backups\accounts_<time>.json` (the same file for either store; `backups\` is ignored by
git). `scripts\opendream\auth-admin.bat backup` and `restore <file> -Yes` do it by hand;
`docs\opendream\ACCOUNTS.md` has the details.

The player download carries its own .NET runtime. The development builds in
`tools\auth\bin\` do not: on a PC without the .NET 10 runtime installed, set
`DOTNET_ROOT` to an SDK folder (for example this repository's `.dotnet\`, which
the scripts create when needed) and `DOTNET_EXE` to its `dotnet.exe` in the
console before running `tools\auth\bin\FS13.Login\FS13.Login.exe`.

For a public server put the service behind HTTPS (Caddy, nginx, Cloudflare) and
hand out that address: the game server gets it as `auth.server`
(`-AuthServer own` reads `PUBLIC_URL`), players give it to `FS13.Login`, or it
ships pre-filled in `config.ini` in the player download that
`scripts\opendream\make-client-package.bat` builds.

## The player download and its updates

`scripts\opendream\make-client-package.bat [-GameServer host:1212] [-AuthUrl <url>] [-ClientUrl <url>]`
builds `dist\fs13-client-win-x64.zip` (about 230 MB), the file you give players:
`FS13.Login.exe`, `config.ini` (AUTH, SERVER, CLIENT_URL), a README, and
`client\`, the game client with its own .NET runtime and the embedded Chromium
that `browse()` and tgui need. The game content itself is streamed by the
server at connect, so it is not in there. It also builds
`dist\fs13-client-update-win-x64.zip` (about 200 MB), the `client\` folder alone: host
that file at `CLIENT_URL`. A server started by this repository's scripts
advertises `build.fork_id = fs13-<engine commit>`; when a player's
`client\client-version.txt` differs, `FS13.Login` downloads the update zip and
swaps `client\` before starting. `--no-update` skips the check, `--update`
forces it.

## One address: PUBLIC_URL

`PUBLIC_URL` in `config\authconfig.txt` is the only place the service's address
is set. `run-opendream -AuthServer own` hands it to the game server, and
`make-client-package` writes it into the player download's `config.ini`, so
FS13.Login needs no configuration of its own. Change it once, then restart the
game server and build a new client package. `docs\OPENDREAM.md`, section "The
account service: starting it, and where its address goes", has the diagram and
the ports to open.

## How a player gets in

The login prompt is `FS13.Login`'s own console window, shown before the game
window opens. The first run asks one question, "sign in with 1) a Frontier
Station 13 account, 2) a Space Station 14 account, 3) a new Frontier Station 13
account", then username and password (typed hidden). The answer and the login
token are saved in the player's profile, so later runs go straight to the game
until the token expires (`TOKEN_DAYS`, 30 days; renewed while the player keeps
playing), the password changes, or the player runs `FS13.Login --forget`.
SS14-launcher players never see it: the launcher has its own sign-in.

1. `FS13.Login` posts the username and password to `api/auth/authenticate` on
   the chosen account server (ours, or SS14's with `--ss14`, two-factor code
   included) and receives a token, kept in the player's profile (readable by its
   owner only on Linux) and renewed through `api/auth/refresh` whenever it has
   less than 15 days left, so a player who plays every couple of weeks never
   types the password again.
2. It reads `http://<server>/info` for the game server's public key, like the
   launcher does.
3. It checks what the client needs from the system: on Windows the Visual C++
   runtime version in `client\requirements.txt` (offering Microsoft's installer),
   on Linux the libraries `install-dependencies.sh --check` names (offering to
   run it).
4. It starts the client (`Robust.Client` in a package, `OpenDreamClient` in a
   development build) with `--launcher --connect-address <server>` and
   `ROBUST_AUTH_TOKEN`, `ROBUST_AUTH_USERID`, `ROBUST_AUTH_PUBKEY` and
   `ROBUST_AUTH_SERVER` set, exactly what the launcher hands the client.
5. During the connection handshake the client posts a one-time hash to its
   account server's `api/session/join`; the game server asks **this** service's
   `api/session/hasJoined` about it. Our accounts are answered from the
   database; anyone else is looked up on Space Station 14's auth (when
   `UPSTREAM_SS14` is on) and its answer passed through. The player enters as
   that account; the ckey is the account name.

## Accounts and ckeys

Usernames follow the engine's rule (A-Z, 0-9, underscore; 3 to 32 characters)
and are the player's ckey, so a name must belong to exactly one person:

* `auth-admin import-players` creates an account for every ckey in the game's
  `ss13_player` table, so existing BYOND players keep their characters, money
  and ships. The generated passwords are written to
  `data\auth\import-players-<timestamp>.txt` (a folder git ignores), one line
  per player: hand them out, then delete the file. Run it with
  `REGISTRATION closed`, then open.

Nothing secret is ever in a tracked file: `config\authconfig.txt` holds no
password (a separate MariaDB schema gets its credentials through `DB_CONFIG`,
pointing at the gitignored `config\auth_dbconfig.txt` that `auth-db-setup`
writes), the SQLite store lives under the gitignored `data\auth\`, and
`export-opendream` replaces or drops every one of those files in packages.
* With `UPSTREAM_SS14 on`, registering a name that already exists on Space
  Station 14 is refused; `auth-admin add` and `import-players` skip that check,
  on purpose. A name that is still both (an added or imported account, or an
  SS14 account made later) is settled by `NAME_CLASH`: `ss14` (the default)
  lets the SS14 player in and refuses the FS13 account at sign-in and at the
  door; `fs13` does the reverse. Names count by ckey (lowercase, underscores
  dropped), so `Bob_1` and `bob1` clash, and every clash is logged.

Passwords are stored as PBKDF2-SHA256 (600k rounds, random salt). Tokens are 32
random bytes; only their SHA-256 is stored. Failed sign-ins are limited per
address (`RATE_LIMIT` per 10 minutes). Locking an account (`auth-admin lock`)
drops its tokens and refuses its joins at once. The service never sees SS14
passwords: those players sign in with Space Station 14 directly.

## Endpoints (for the curious)

`POST api/auth/authenticate | register | refresh | logout`, `GET api/auth/ping`,
`POST api/session/join`, `GET api/session/hasJoined`, `GET api/query/name`,
`GET api/query/userid`. Request and response shapes match the launcher's
`AuthApi.cs` and the engine's `NetManager.ServerAuth.cs` / `ClientConnect.cs`;
the JSON is camelCase. Nothing else is served.
