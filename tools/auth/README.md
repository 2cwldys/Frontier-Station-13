# FS13 account service

Your own login server for Frontier Station 13 on OpenDream. It is the server
side of the authentication protocol built into the engine (Robust Toolbox), the
same one the Space Station 14 launcher and `auth.spacestation14.com` speak, so
the engine's normal `auth.mode Required` verifies every player against **this**
database. No BYOND account, no Space Station 14 account, no third party.

Two programs, both in this folder, both plain .NET 10 console applications:

| Program | Runs on | Does |
| --- | --- | --- |
| `FS13.Auth` | the host, next to the game server | accounts, passwords, login tokens, the join check the game server asks for; an admin command line |
| `FS13.Login` | the player's machine, next to `OpenDreamClient` | signs the player in, fetches the server's key, starts the client with the login the way the launcher would |

## Run it

```
scripts\auth-server.ps1            # builds both tools the first time, then serves on config\authconfig.txt
scripts\run-opendream.ps1 -AuthServer http://127.0.0.1:5580/ -NoLocalBypass
scripts\auth-admin.ps1 add ccw2007 # or let players register themselves (REGISTRATION open)
```

(`.sh` and `.bat` twins of every script exist.) The service keeps its accounts
in SQLite (`data\auth\accounts.db`) until you point it at the game's MariaDB:
`scripts\auth-db-setup.ps1` creates the schema and user in the `aurora-db`
container and prints the `config\authconfig.txt` lines to switch over.
`config\example\authconfig.txt` documents every setting.

For a public server put the service behind HTTPS (Caddy, nginx, Cloudflare) and
hand out that address: the game server gets it as `auth.server`, players give it
to `FS13.Login` (or it ships pre-filled in `fs13-login.txt` beside the client,
which `scripts\export-opendream.ps1 -Client` writes).

## How a player gets in

1. `FS13.Login` posts the username and password to `api/auth/authenticate` and
   receives a token (kept in the player's profile, refreshed before it expires,
   so the password is typed about once a month).
2. It reads `http://<server>/info` for the game server's public key, like the
   launcher does.
3. It starts `OpenDreamClient --launcher --connect-address <server>` with
   `ROBUST_AUTH_TOKEN`, `ROBUST_AUTH_USERID`, `ROBUST_AUTH_PUBKEY` and
   `ROBUST_AUTH_SERVER` set, exactly what the launcher hands the client.
4. During the connection handshake the client posts a one-time hash to
   `api/session/join`; the game server asks `api/session/hasJoined` about it and
   lets the player in as that account. The ckey is the account name.

The Space Station 14 launcher also works against this service: it honours the
environment variable `SS14_LAUNCHER_OVERRIDE_AUTH_URL`, so a player who sets it
to your service's address can register and log in from the normal launcher.

## Accounts and ckeys

Usernames follow the engine's rule (A-Z, 0-9, underscore; 3 to 32 characters)
and are the player's ckey. With `REGISTRATION closed`, `auth-admin add <name>`
is the only way an account appears, which lets you create every existing
player's account under their BYOND key before opening: their characters,
money and ships carry over untouched.

Passwords are stored as PBKDF2-SHA256 (600k rounds, random salt). Tokens are
32 random bytes; only their SHA-256 is stored. Failed sign-ins are limited per
address (`RATE_LIMIT` per 10 minutes). Locking an account (`auth-admin lock`)
drops its tokens and refuses its joins at once.

## Endpoints (for the curious)

`POST api/auth/authenticate | register | refresh | logout`, `GET api/auth/ping`,
`POST api/session/join`, `GET api/session/hasJoined`, `GET api/query/name`,
`GET api/query/userid`. Request and response shapes match the launcher's
`AuthApi.cs` and the engine's `NetManager.ServerAuth.cs` / `ClientConnect.cs`;
the JSON is camelCase. Nothing else is served.
