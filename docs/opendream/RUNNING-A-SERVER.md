# Running an OpenDream server

What `scripts\run-opendream.bat` is to OpenDream, DreamDaemon is to BYOND: it
starts the game server on the compiled game. Start here: [README.md](README.md).

## Before anything: never share the live database

The OpenDream server reads the same settings files as the BYOND server:
`config\config.txt` and `config\dbconfig.txt`. Started in the folder your live
BYOND server uses, it would load and save the same persistence database, and
the two servers would overwrite each other's world. `run-opendream` prints a
warning and waits 10 seconds whenever `SQL_ENABLED` is on, so you can stop it
with Ctrl+C.

Until OpenDream replaces BYOND, run it from a second checkout of this
repository with the database off or pointed at a test schema:

```
git clone --recurse-submodules -b opendream https://github.com/2cwldys/Frontier-Station-13.git FS13-OpenDream-test
```

Then, in that checkout's `config\config.txt`, put `#` in front of `SQL_ENABLED`
for a run without a database, or set up a test schema (below). The clone needs
the `opendream` branch and the engine fork's `fs13` branch on GitHub.

## 1. Build

```
scripts\build-opendream.bat -BuildEngine
```

The first time this downloads the .NET SDK if none is installed, fetches the
engine, builds the engine's compiler and server into `engine\bin\`, and
compiles the game into `aurorastation.json`. It takes several minutes and ends
with `RESULT: CLEAN` and a short list of warnings; the warnings listed under
"Accepted warnings" in `docs/OPENDREAM.md` are expected.

Later:

| After | Run |
| --- | --- |
| changing DM code, maps or other game files | `scripts\build-opendream.bat` (about 30 seconds) |
| the `engine\` submodule moved to a new commit | `scripts\build-opendream.bat -BuildEngine` |
| a change that must also build on BYOND | `scripts\dual-compile.bat`: both compiles must say CLEAN. It also rebuilds the BYOND `.dmb` in that folder, as your usual BYOND build does. |

## 2. Start the server

```
scripts\run-opendream.bat                                   anyone on this PC joins without an account
scripts\run-opendream.bat -AuthServer own                   players sign in with your auth service
scripts\run-opendream.bat -AuthServer own -NoLocalBypass    the same, and this PC signs in too (to test accounts)
```

Keep the window open; close it to stop the server. The server is ready when
the window shows `Initializations complete`: that takes 10 to 16 minutes, most
of it the persistence station wipe.

| Option | Does |
| --- | --- |
| `-AuthServer own` | players sign in with your auth service, at the `PUBLIC_URL` in `config\authconfig.txt`. Start the service first (ACCOUNTS.md). Without this option the server accepts Space Station 14 accounts only. |
| `-AuthServer <url>` | another auth server |
| `-NoLocalBypass` | connections from this PC must sign in as well; without it they join as `localhost@<name>` with no account |
| `-Port <n>` | another port than 1212, for a second server |
| `--cvar <name>=<value>` | any other engine setting, passed through |

## 3. Join

On this PC, for a quick look with the server started without options: open
`dist\fs13-client-win-x64\client\Robust.Client.exe` (build the client package
first, CLIENT.md), type any username, address `127.0.0.1:1212`, Connect.

With accounts: run `dist\fs13-client-win-x64\FS13.Login.exe --server 127.0.0.1:1212`
and sign in (ACCOUNTS.md has creating the first account).

Players elsewhere: give them the client package and your address (CLIENT.md),
or they use the Space Station 14 launcher, Direct Connect, your address.

## Letting players in from the internet

* Port **1212**, both UDP (the game) and TCP (the server's status page and the
  client download for launcher users), forwarded to this PC on your router.
* Windows asks once whether `dotnet.exe` may accept connections: allow it.
* The auth service must be reachable too, at its public address (ACCOUNTS.md,
  "Going public").

## A test database

To test persistence without touching the live data, give the test checkout a
schema of its own in the same Docker MariaDB:

```
scripts\db_update.ps1 -Database aurora_persist_od -Create
```

Then, in the test checkout: in `config\dbconfig.txt` set `DATABASE aurora_persist_od`
and `PORT` to the port the `aurora-db` container publishes (`DB_PORT` in the
`.env` of the checkout that created it), and remove the `#` before
`SQL_ENABLED` in `config\config.txt`.

## Running it on another machine

```
scripts\export-opendream.bat
```

builds `dist\fs13-server-win-x64\`: the engine's server, the game
(`aurorastation.json` and every file it loads), `start-server.bat` and
`start-server.sh`, and a README. Copy the folder to the host, fill in
`game\config\dbconfig.txt` (the package carries only the example), review
`game\config\config.txt`, and put the auth service's address on the
`AUTH_SERVER` line of `start-server.bat`. The host needs the .NET runtime
named in the README. This export has not been run end to end yet; try it on a
test host first.

## When something goes wrong

| You see | Cause and fix |
| --- | --- |
| `No .NET 10.0.x SDK found: downloading it into .dotnet\` | normal on the first run |
| `ERROR: OpenDreamServer.dll not found` | the engine is not built: `scripts\build-opendream.bat -BuildEngine` |
| `ERROR: aurorastation.json not found` | the game is not compiled: `scripts\build-opendream.bat` |
| the database WARNING with a 10-second countdown | `SQL_ENABLED` is on; stop with Ctrl+C unless that database is meant for this server |
| a long wait before players can join | normal: 10 to 16 minutes until `Initializations complete` |
| players elsewhere cannot connect | port 1212 UDP and TCP not forwarded, or the Windows firewall question was denied |
| everyone is refused at sign-in | the server is not started with `-AuthServer own`, or the auth service is not running or not reachable from the server |
| you join as `localhost@<name>` | normal on the server's own PC without `-NoLocalBypass` |
