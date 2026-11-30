# Frontier Station 13 on OpenDream: start here

OpenDream is an open-source engine that runs BYOND games. It compiles the same
DM code BYOND compiles and runs it as a server; players connect with
OpenDream's game client instead of BYOND's Dream Seeker. Frontier Station 13
builds for both engines from this one repository: the BYOND build and your
BYOND server work exactly as before, and OpenDream runs the same game beside
them.

These guides cover using it. `docs/OPENDREAM.md` is the engineering reference
(how the port works, the rules for DM code that must compile on both engines,
known gaps).

| Guide | Read it to |
| --- | --- |
| [QUICKSTART.md](QUICKSTART.md) | **start here**: set up, test and hand out the game in seven steps |
| [RUNNING-A-SERVER.md](RUNNING-A-SERVER.md) | start a server step by step: what replaces DreamDaemon, which folder, build, start, join, stop |
| [CLIENT.md](CLIENT.md) | build the client package, give it to players, keep it updated |
| [ACCOUNTS.md](ACCOUNTS.md) | run the auth service: accounts, sign-in, where its address goes |

## The pieces

| Piece | What it is | Where |
| --- | --- | --- |
| The game | this repository, branch `opendream` | here |
| The engine | OpenDream, our fork of it with the fixes FS13 needs | `engine\`, a git submodule of https://github.com/2cwldys/OpenDream, branch `fs13` |
| The game server | OpenDream's server running the compiled game | built into `engine\bin\`, started by `scripts\opendream\run-opendream.bat` |
| The game client | what players run instead of Dream Seeker | built into `dist\` by `scripts\opendream\make-client-package.bat` |
| FS13.Login | the small program players start: it signs them in and opens the client | inside the client package |
| The auth service (FS13.Auth) | your own login server: accounts, passwords, the sign-in check | `tools\auth\`, started by `scripts\opendream\auth-server.bat` |

How they talk to each other:

```
 player's PC                                    your PC or host
 FS13.Login  --- 1. sign in, password --------> auth service  (scripts\opendream\auth-server)
 game client --- 2. connect ------------------> game server   (scripts\opendream\run-opendream -AuthServer own)
                                                game server  --- 3. "is this player who they say?" ---> auth service
 game client <-- 4. icons, sounds, maps, interface, sent at every connect --- game server
```

Step 4 is why players never download the game itself: like Dream Seeker
fetching the `.rsc`, the client receives the game's files from the server each
time it connects. The client package only holds the engine's client.

## I want to...

| ...do this | Run | Read |
| --- | --- | --- |
| start a server (what DreamDaemon did on BYOND) | in a second folder, never the live one: `scripts\opendream\build-opendream.bat -BuildEngine`, then `scripts\opendream\run-opendream.bat` | RUNNING-A-SERVER.md |
| give players the game | `scripts\opendream\make-client-package.bat`, send `dist\fs13-client-win-x64.zip` (Windows) or `dist\fs13-client-linux-x64.tar.gz` (Linux) | CLIENT.md |
| create, reset or lock accounts | `scripts\opendream\auth-admin.bat` | ACCOUNTS.md |
| move my BYOND players over with their characters | `scripts\opendream\auth-admin.bat import-players` | ACCOUNTS.md |
| let players in from the internet | public addresses and open ports | ACCOUNTS.md, RUNNING-A-SERVER.md |
| change DM code safely for both engines | `scripts\opendream\dual-compile.bat` | `docs/OPENDREAM.md`, "One codebase, two engines" |

The commands are typed into a Command Prompt opened in the repository folder:
in File Explorer, click the address bar, type `cmd`, press Enter
(RUNNING-A-SERVER.md, "Typing the commands").

## What you need installed

Everything the OpenDream scripts need comes from this repository or is
downloaded by them:

| Needed | Where it comes from |
| --- | --- |
| the .NET SDK of the version pinned in `dependencies.sh` | an installed one of that version or newer, or the scripts download it once into `.dotnet\` here (Windows: `scripts\opendream\opendream-env.ps1`; Linux and macOS: `opendream-env.sh`, into `.dotnet/<system>/`) |
| the engine | the `engine\` submodule; the scripts fetch it and its own submodules themselves |
| Git, on the command line | install it once: Git for Windows (`winget install --id Git.Git -e`), or your Linux package manager. GitHub Desktop's own git is not usable by other programs; the scripts say so when git is missing |
| the tgui bundles | built by the repository's own JavaScript bootstrap, as for BYOND |
| the database | the Docker MariaDB you already use |

Players need nothing but the package: it carries the engine, its .NET runtime
and its browser. On Windows, FS13.Login offers to install Microsoft's Visual C++
runtime if the PC lacks it; on Linux it offers to install the few system
libraries a bare system lacks (CLIENT.md, "What the client needs from the
system").

## What gets built where

Every row is made by a script, and none of it is tracked by git.

| What | Made by | Lands in | For |
| --- | --- | --- | --- |
| .NET SDK | any OpenDream script, once, if no suitable SDK is installed | `.dotnet\` | building only |
| Engine source | any engine-building script, once | `engine\` (submodule) and its `RobustToolbox\` | building only |
| Engine: compiler and server | `scripts\opendream\build-opendream.bat -BuildEngine` | `engine\bin\` | running a server from this checkout |
| Compiled game, OpenDream's counterpart of `aurorastation.dmb` | `scripts\opendream\build-opendream.bat` | `aurorastation.json` beside `aurorastation.dme` | what the server loads |
| **Player downloads** | `scripts\opendream\make-client-package.bat` (Windows and Linux in one run) | **`dist\fs13-client-win-x64.zip`** and **`dist\fs13-client-linux-x64.tar.gz`**, their unpacked folders, `dist\fs13-client-update-win-x64.zip` and `dist\fs13-client-update-linux-x64.tar.gz` | **the zip and the tar.gz are what players get** |
| Server package for another machine | `scripts\opendream\export-opendream.bat` | `dist\fs13-server-win-x64\` | copying to a host |
| Auth service and FS13.Login, development builds | `scripts\opendream\auth-server.bat` | `tools\auth\bin\` | running the auth service |
| Accounts (default store) | the auth service | `data\auth\accounts.db` | the accounts themselves |
| BYOND build, unchanged | your usual BYOND build | `aurorastation.dmb`, `aurorastation.rsc` | the BYOND server |

## Words used in these guides

* **ckey**: the key the game files a player's characters, money and ships
  under. On OpenDream it comes from the account username (lowercase, letters
  and digits).
* **auth service**: `tools\auth\FS13.Auth`, the login server, sometimes called
  the ticketer: it hands out sign-in tokens and checks them for the game server.
* **`PUBLIC_URL`**: the address of the auth service, set in
  `config\authconfig.txt`. See ACCOUNTS.md.
* **`dist\`**: where everything you hand out is built.
