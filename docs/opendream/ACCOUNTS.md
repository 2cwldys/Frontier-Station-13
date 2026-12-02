# Accounts: the auth service

The auth service (`tools\auth\FS13.Auth`, sometimes called the ticketer) is
your own login server. It keeps the accounts, checks passwords, hands players
a sign-in token, and answers the game server when it asks whether a joining
player is who they say. It speaks the sign-in protocol the OpenDream engine
itself uses, so with it the game server runs in the engine's normal
"accounts required" mode, checked against your accounts.

Start here: [README.md](README.md).

## Start and stop

```
scripts\opendream\auth-server.bat
```

Keep the window open; close it to stop. The first start builds the service and
FS13.Login into `tools\auth\bin\`; after a repository update it rebuilds them
by itself. The window logs sign-ins, registrations and refusals with the
player's address, never a password.

## Its one address: `PUBLIC_URL`

The service's address is set in one place: `PUBLIC_URL` in
`config\authconfig.txt`, the address at which players and the game server
reach it. Everything else reads it from there:

| Who needs it | Where it comes from | What you do |
| --- | --- | --- |
| the service | `LISTEN` (where it listens) and `PUBLIC_URL` (where it is reached), `config\authconfig.txt` | set both once |
| the game server | `scripts\opendream\run-opendream.bat -AuthServer own` reads `PUBLIC_URL`; an exported server reads the `AUTH_SERVER` line of its `start-server.bat` | add `-AuthServer own`, or fill in `AUTH_SERVER` |
| players, through FS13.Login | `AUTH` in `config.ini` in their download, which `make-client-package` fills in from `PUBLIC_URL` | nothing; build a new package if the address changes |
| players with the SS14 launcher | their Space Station 14 account, which the service checks with Space Station 14 | nothing |

```
 player's PC                                   your PC or host
 FS13.Login  --- 1. sign in, password -------> auth service  (auth-server, PUBLIC_URL)
 game client --- 2. connect -----------------> game server   (run-opendream -AuthServer own)
                                               game server  --- 3. "is this join real?" ---> auth service
```

FS13.Login needs no setup of its own: the package you build already names
the service.

## Settings: `config\authconfig.txt`

Restart the service after changing them. `config\example\authconfig.txt`
explains every line.

| Line | Default | Meaning |
| --- | --- | --- |
| `LISTEN` | `http://0.0.0.0:5580` | where the service listens |
| `PUBLIC_URL` | `http://127.0.0.1:5580/` | where players and the game server reach it; `127.0.0.1` works only on this PC |
| `STORE` | `sqlite data/auth/accounts.db` | where accounts are kept; `mariadb` keeps them in the game's database (below) |
| `REGISTRATION` | `open` | `open`: anyone can create an account from FS13.Login. `closed`: only `auth-admin` creates accounts |
| `UPSTREAM_SS14` | `on` | also accept Space Station 14 accounts; `off`: FS13 accounts only |
| `NAME_CLASH` | `ss14` | who keeps a name that is both one of your accounts and a Space Station 14 account: `ss14` the SS14 account, `fs13` yours ([below](#space-station-14-accounts)) |
| `TOKEN_DAYS` | `30` | how long a sign-in lasts; FS13.Login renews it whenever less than 15 days are left, so only a player away longer than that is asked for the password again |
| `RATE_LIMIT` | `20` | failed sign-ins and registrations allowed per address per 10 minutes |

## Managing accounts

```
scripts\opendream\auth-admin.bat add <name> [-Password <pw>] [-Email <address>]
scripts\opendream\auth-admin.bat passwd <name> [-Password <pw>]
scripts\opendream\auth-admin.bat lock <name>
scripts\opendream\auth-admin.bat unlock <name>
scripts\opendream\auth-admin.bat show <name>
scripts\opendream\auth-admin.bat list
scripts\opendream\auth-admin.bat import-players [-DryRun]
scripts\opendream\auth-admin.bat backup [file]
scripts\opendream\auth-admin.bat restore <file> -Yes
```

These work while the service runs; they change the same store. Without
`-Password`, `add` and `passwd` generate one and print it. A new password or a
lock drops every saved sign-in of that account at once, so the next start of
FS13.Login asks again; a player already in the game stays connected until they
leave.

Usernames are 3 to 32 characters of A-Z, 0-9 and underscore, and the username
is the player's ckey in the game. Case and underscores do not count in a ckey,
so `Bob_1` and `bob1` are one player: the second is refused as taken.
Passwords need 8 characters or more.

## Making someone an admin in the game

An account is not an admin by itself. The game decides, the same way it did on
BYOND: `config\admins.txt` (the server uses it while `ADMIN_LEGACY_SYSTEM` is on
in `config\config.txt`), one line per admin:

```
somename - Head Admin/Dev
```

The name is the player's ckey, and on OpenDream the ckey is the account name,
lowercase, underscores dropped. The rank names are in `config\admin_ranks.json`.
Restart the game server after a change.

Notes:

* A Space Station 14 account and an FS13 account with the same name are one
  ckey. Under `NAME_CLASH ss14` the SS14 one gets in and the FS13 one is
  refused.
* `Robust.Client` started on its own, without FS13.Login, joins as
  `localhost@<name>`: another ckey, so no admin rights.

## Bans

Bans work on OpenDream as on BYOND: by account name (ckey), by IP address and by
computer ID, so a banned player who makes a new account from the same address
is refused too (and the new account is linked to the ban). On OpenDream the
computer ID comes from the account name, so it adds nothing to a name ban; the
IP is what catches new accounts. Sticky bans are BYOND's own and do not exist on
OpenDream.

Where bans are kept depends on `BAN_LEGACY_SYSTEM` in `config\config.txt`:

| `BAN_LEGACY_SYSTEM` | Bans are in | A change takes effect |
| --- | --- | --- |
| on | a file: `data\banlist_opendream.sav` on OpenDream (BYOND keeps its own `data\banlist.bdb`) | when the server is restarted |
| off | the game database, table `ss13_ban`, shared by every server on that database | at the next connection |

Ban and unban in game as before (Ban verb, Unban Panel). Without the game, from
this PC or the server host:

```
scripts\opendream\auth-admin.bat bans list
scripts\opendream\auth-admin.bat bans unban 12
scripts\opendream\auth-admin.bat bans unban 203.0.113.7
scripts\opendream\auth-admin.bat bans add-ip 203.0.113.7 -Reason "griefing" -Minutes 1440
```

`unban` takes the number `bans list` shows (`#12`), an account name or an IP
address. `add-ip` without `-Minutes` is permanent. With the ban file, a server
that is running keeps its own copy: stop it first, or restart it after the
change. `-File` or `-Database` picks a store regardless of `config.txt`.
On Linux and in a server package: `./auth-admin.sh bans list`, with
`--reason` and `--minutes`.

## Bringing your BYOND players over

Their characters, money and ships are filed under their BYOND ckey. An account
with the same name keeps all of it:

1. Set `REGISTRATION closed` and restart the service, so nobody registers a
   name first.
2. `scripts\opendream\auth-admin.bat import-players -DryRun` lists one account per ckey in
   the game's `ss13_player` table, read from the database in
   `config\dbconfig.txt`. Without `-DryRun` it creates them.
3. The generated passwords are written to
   `data\auth\import-players-<time>.txt`, never to the screen and never to git.
   Give each player their line privately, then delete the file.
4. Set `REGISTRATION open` and restart.

## Space Station 14 accounts

With `UPSTREAM_SS14 on`, players with a Space Station 14 account join your
server through the SS14 launcher, or with `FS13.Login --ss14`. When the game
server asks about a player the service does not know, the service asks Space
Station 14 and passes the answer on.

A name belongs to one person only, because the name is the ckey that owns the
characters, money and ships. Registering a name that exists on Space Station 14
is refused. A name can still be both: an account made with `auth-admin add` or
`import-players`, or a Space Station 14 account made later. `NAME_CLASH`
decides who keeps it:

- `ss14` (the default): the Space Station 14 player gets in and owns that
  ckey. Your account of that name is refused at sign-in, with the reason, and
  at the door; give its player an account under another name.
- `fs13`: your account keeps the name and the Space Station 14 player is
  refused.

Names count by ckey here too (`Bob_1` and `bob1` clash), and the service logs
every clash. A BYOND player brought over with `import-players` whose name is
also a Space Station 14 name loses it to that SS14 player under `ss14`; set
`fs13` if the imported players come first.

## Where the accounts are kept

| `STORE` | Where | Backups |
| --- | --- | --- |
| `sqlite data/auth/accounts.db` (default) | that file | `backups\accounts_<time>.json`, written with every database backup |
| `mariadb` | the game's own database from `config\dbconfig.txt`, tables `auth_accounts`, `auth_sessions` and `auth_ss14_claims` | the database dump holds them, and `backups\accounts_<time>.json` too |
| `mariadb` with `DB_CONFIG config/auth_dbconfig.txt` | a separate schema: `scripts\opendream\auth-db-setup.bat` creates it and that file | `backups\accounts_<time>.json`, written with every database backup |

### Backups

`scripts\db_backup.bat` (the daily task of `scripts\db_schedule_backups.bat`, and
the in-game backup) saves the accounts beside the database dump, with the same
time stamp: `backups\backup_<time>.sql` and `backups\accounts_<time>.json`. The
last 14 of each are kept. `backups\` is ignored by git, like `data\`, so
neither the accounts nor their backups are ever committed.

The accounts file is the same for every store, so it also moves accounts from
SQLite to MariaDB or back. By hand:

```
scripts\opendream\auth-admin.bat backup              to backups\accounts_<time>.json
scripts\opendream\auth-admin.bat backup D:\safe\accounts.json
scripts\opendream\auth-admin.bat restore <file>      says what the file holds
scripts\opendream\auth-admin.bat restore <file> -Yes replaces the store with it
```

A restore first saves the store as it was to
`backups\accounts_before-restore_<time>.json`, and needs no restart of the
service. Restoring the game database does not touch the accounts: an older
database with today's accounts is fine, an older accounts file would drop the
accounts made since.

What is stored: username, account id, a PBKDF2-SHA256 password hash (600,000
rounds, random salt), creation time, the locked flag, for each sign-in only
the SHA-256 of its token with its expiry, and the accounts a Space Station 14
player has taken over by ckey under `NAME_CLASH ss14`. Never a password or a
token itself.
`config\authconfig.txt` holds no password; credentials, the account store and
the import sheets live only in gitignored files.

## Going public

1. Put the service behind HTTPS, because passwords travel to it: a reverse
   proxy such as Caddy, nginx or a Cloudflare tunnel, sending
   `https://auth.your-domain/` to `http://127.0.0.1:5580/`.
2. `PUBLIC_URL https://auth.your-domain/` in `config\authconfig.txt`; restart the
   service.
3. Start the game server with `scripts\opendream\run-opendream.bat -AuthServer own`.
4. Build the client package:
   `scripts\opendream\make-client-package.bat -GameServer your-address:1212`; it takes the
   new `PUBLIC_URL` by itself. Send players the new zip.
5. Open port 1212, UDP and TCP, to the game server (RUNNING-A-SERVER.md).

## When something goes wrong

| You see | Cause and fix |
| --- | --- |
| `FS13.Auth cannot start: ...` | a settings or database problem; the message says which |
| `FAILED: cannot reach the game database ...` | `import-players` reads `config\dbconfig.txt`; that database is not running or the file points elsewhere |
| players get `Cannot reach the account server` | the service is not running, or `PUBLIC_URL` is not reachable from their PC |
| `Sign-in refused (InvalidCredentials)` | wrong name or password: `scripts\opendream\auth-admin.bat passwd <name>` |
| `429 Too Many Requests` | too many failed attempts from one address: wait 10 minutes |
| the game server refuses everyone | it was started without `-AuthServer own`, or cannot reach `PUBLIC_URL` |
