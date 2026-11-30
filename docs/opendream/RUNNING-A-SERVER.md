# Starting and running a server

On BYOND you opened DreamDaemon, chose `aurorastation.dmb`, set a port and
pressed GO. OpenDream has no DreamDaemon. You start the server by running a
script: a black window opens and shows the server's log. **That window is the
server.** While it is open the server runs; close it and the server stops.

Start here: [README.md](README.md).

## BYOND and OpenDream side by side

| On BYOND | On OpenDream |
| --- | --- |
| DreamMaker compiles `aurorastation.dme` into `aurorastation.dmb` | `scripts\opendream\build-opendream.bat` compiles it into `aurorastation.json` |
| DreamDaemon: choose the `.dmb`, set the port, press GO | `scripts\opendream\run-opendream.bat` starts at once, on `aurorastation.json` in the same folder, port 1212 |
| DreamDaemon's Stop button | close the server's window, or press Ctrl+C in it |
| players' BYOND accounts | your auth service, `scripts\opendream\auth-server.bat` ([ACCOUNTS.md](ACCOUNTS.md)), or Space Station 14 accounts |
| Dream Seeker | the client package you send players ([CLIENT.md](CLIENT.md)), or the Space Station 14 launcher |
| copying the `.dmb` and `.rsc` to a host | a server package from `scripts\opendream\export-opendream.bat`, only for another computer |

Everything else is where BYOND has it: `config\`, `data\`, the maps and the
logs. On your own PC there is no server package to install: the repository
folder is the server, as it was for DreamDaemon.

## Typing the commands

Each command in this guide is typed into a Command Prompt opened in the
repository folder:

1. Open the repository folder in File Explorer.
2. Click the address bar at the top, type `cmd` and press Enter.
3. A black window opens in that folder. Type the command and press Enter.

Double-clicking a file in `scripts\` runs it too, but only without options,
and its window closes the moment the script ends, so you cannot read what it
printed.

## Use a second folder, not the live one

Never start the OpenDream server in the folder your live BYOND server runs
from. Both servers would read the same `config\dbconfig.txt`, load and save the
same database, and overwrite each other's world. They would also write into the
same `data\` folder.

Until OpenDream replaces BYOND, run it from a second copy of the repository,
with the database switched off. Make that copy once:

1. In GitHub Desktop: File, Clone repository, URL tab,
   `https://github.com/2cwldys/Frontier-Station-13`, a new local path such as
   `D:\FS13\Frontier-Station-13`, Clone. Then set Current branch to
   `opendream`.

   Or, in a command window:
   ```
   git clone --recurse-submodules -b opendream https://github.com/2cwldys/Frontier-Station-13.git D:\FS13\Frontier-Station-13
   ```
2. In the copy, open `config\config.txt`, find the line `SQL_ENABLED` and put a
   `#` in front of it: `#SQL_ENABLED`. Save. GitHub Desktop now lists
   `config\config.txt` as changed in that copy; never commit it.

Without the database, the server neither loads nor saves anything from your
live world. To test persistence, give the copy a test database instead ("A
test database", below).

To bring the copy up to date later: in GitHub Desktop, Fetch origin, then Pull,
then build again ("After an update", below).

## First start, step by step

Open a command window in the second folder ("Typing the commands", above).

1. **Build** (the DreamMaker step):
   ```
   scripts\opendream\build-opendream.bat -BuildEngine
   ```
   The first time, it downloads the .NET SDK if none is installed, fetches the
   engine, builds it into `engine\bin\` and compiles the game into
   `aurorastation.json`. It takes several minutes and ends with
   `RESULT: CLEAN` and a short list of warnings; the warnings listed under
   "Accepted warnings" in `docs/OPENDREAM.md` are expected.
2. **Start** (the DreamDaemon step):
   ```
   scripts\opendream\run-opendream.bat
   ```
   The window fills with log lines. Leave it open. The server is ready when the
   window shows `Initializations complete within ... seconds!`, 10 to 16
   minutes after the start.
3. **Join** from the same PC. The first time, build the client package in a
   second command window: `scripts\opendream\make-client-package.bat` (several minutes,
   [CLIENT.md](CLIENT.md)). Then open
   `dist\fs13-client-win-x64\client\Robust.Client.exe`, type any username and
   the address `127.0.0.1:1212`, and press Connect. You join as
   `localhost@<name>`: the server's own PC needs no account.
4. **Stop**: close the server's window.

Started this way, the server lets in players on this PC without an account,
and players elsewhere only with a Space Station 14 account. For your own
accounts, read on.

## With accounts

Players sign in with accounts from your auth service, which runs in its own
window beside the server:

1. Window 1, the auth service. Leave it open:
   ```
   scripts\opendream\auth-server.bat
   ```
2. Window 2, the server:
   ```
   scripts\opendream\run-opendream.bat -AuthServer own
   ```
3. An account for yourself, in a third window:
   ```
   scripts\opendream\auth-admin.bat add <name>
   ```
   It prints the password. Players can also create their own from FS13.Login
   ([ACCOUNTS.md](ACCOUNTS.md)).
4. Join with that account:
   ```
   dist\fs13-client-win-x64\FS13.Login.exe --server 127.0.0.1:1212
   ```

To stop, close both windows.

| Option of `run-opendream` | Does |
| --- | --- |
| `-AuthServer own` | players sign in with your auth service, at the `PUBLIC_URL` in `config\authconfig.txt`. Start the service first. Without this option the server accepts Space Station 14 accounts only. |
| `-AuthServer <url>` | another auth server |
| `-NoLocalBypass` | a client on this PC must sign in too; without it, a client started without a sign-in (`Robust.Client.exe` on its own) joins as `localhost@<name>` |
| `-Port <n>` | another port than 1212, for a second server |
| `--cvar <name>=<value>` | any other engine setting, passed through |

## After an update

Close the server's window, run the build below, then start the server again.

| After | Run |
| --- | --- |
| pulling new DM code, maps or other game files | `scripts\opendream\build-opendream.bat` (about 30 seconds) |
| the `engine\` submodule moved to a new commit | `scripts\opendream\build-opendream.bat -BuildEngine` |
| a change that must also build on BYOND | `scripts\opendream\dual-compile.bat`: both compiles must say CLEAN. It also rebuilds the BYOND `.dmb` in that folder, as your usual BYOND build does. |

## Letting players in from the internet

* Port **1212**, both UDP (the game) and TCP (the server's status page and the
  client download for launcher users), forwarded to this PC on your router.
* Windows asks once whether `dotnet.exe` may accept connections: allow it.
* The auth service must be reachable too, at its public address (ACCOUNTS.md,
  "Going public").

## A test database

To test persistence without touching the live data, give the second folder a
schema of its own in the same Docker MariaDB:

```
scripts\db_update.ps1 -Database aurora_persist_od -Create
```

Then, in the second folder: in `config\dbconfig.txt` set `DATABASE aurora_persist_od`
and `PORT` to the port the `aurora-db` container publishes (`DB_PORT` in the
`.env` of the checkout that created it), and remove the `#` before
`SQL_ENABLED` in `config\config.txt`. `run-opendream` then prints a warning
naming that database and waits 10 seconds before it starts; check the name
and let it go on.

## Running it on another machine

On your own PC the repository folder is the server. A server package is only
for running it on a different computer, such as a rented host:

```
scripts\opendream\export-opendream.bat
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
| a window that opens and closes at once | the script stopped with an error before you could read it: run it from a command window instead ("Typing the commands") |
| `No .NET 10.0.x SDK found: downloading it into .dotnet\` | normal on the first run |
| `ERROR: OpenDreamServer.dll not found` | the engine is not built: `scripts\opendream\build-opendream.bat -BuildEngine` |
| `ERROR: aurorastation.json not found` | the game is not compiled: `scripts\opendream\build-opendream.bat` |
| the database WARNING with a 10-second countdown | `SQL_ENABLED` is on. Press Ctrl+C unless that database is meant for this server: never the live one while BYOND uses it |
| a long wait before players can join | normal: 10 to 16 minutes until `Initializations complete` |
| players elsewhere cannot connect | port 1212 UDP and TCP not forwarded, or the Windows firewall question was denied |
| everyone is refused at sign-in | the server is not started with `-AuthServer own`, or the auth service is not running or not reachable from the server |
| you join as `localhost@<name>` | normal on the server's own PC for a client started without a sign-in |
