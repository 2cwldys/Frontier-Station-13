# The OpenDream client

On OpenDream, players do not use Dream Seeker. They run OpenDream's game
client, which comes to them one of two ways:

| Route | Player needs | Sign-in |
| --- | --- | --- |
| **The client package** you build with `scripts\opendream\make-client-package.bat` | the archive you send them: a zip for Windows, a tar.gz for Linux. Nothing to install; on Linux, FS13.Login offers to install the few system libraries a bare system lacks | FS13.Login: a Frontier Station 13 account, or a Space Station 14 account |
| **The Space Station 14 launcher** | the launcher from spacestation14.com | a Space Station 14 account; the launcher downloads the client from your server |

Start here: [README.md](README.md). Accounts: [ACCOUNTS.md](ACCOUNTS.md).

## For players

The package's `README.txt` says the same.

**Windows**

1. Unzip `fs13-client-win-x64.zip` anywhere.
2. Run `FS13.Login.exe`. Nothing needs installing: the .NET runtime is inside.
   If Windows lacks Microsoft's Visual C++ runtime, FS13.Login offers to
   install it from Microsoft first.
3. The first time it asks: 1) a Frontier Station 13 account, 2) a Space
   Station 14 account, or 3) create a Frontier Station 13 account. Then the
   username and password, typed hidden.
4. It starts the game and connects.

**Linux** (64-bit, a desktop with X11 or Wayland)

1. Unpack it anywhere: `tar xzf fs13-client-linux-x64.tar.gz`
2. In a terminal: `cd fs13-client-linux-x64`, then `./FS13.Login`
3. The first time it checks the system libraries the game needs. If some are
   missing it offers to run `./install-dependencies.sh`, which installs them
   with the system's package manager (apt, dnf, zypper or pacman) and asks for
   the password through sudo. Then the same questions as on Windows.
4. It starts the game and connects. Keep the terminal open while playing:
   closing it closes the game.

**macOS**: not yet. The engine has no macOS build of the browser built into the
client, and FS13's chat, status panel, tgui windows and character setup all run
in it. The Space Station 14 launcher cannot help there either, for the same
reason.

FS13.Login keeps the sign-in on the player's computer, never the password, and
renews it by itself each time the player plays once it has less than 15 days
left. So a player who plays every couple of weeks is not asked for the password
again; one who stays away longer than a sign-in lasts (`TOKEN_DAYS`, 30 days by
default, ACCOUNTS.md) is asked once more.

| To | Do |
| --- | --- |
| connect to another server | `FS13.Login --server host:port`, or edit `SERVER` in `config.ini` |
| sign out, or sign in as someone else | answer F when FS13.Login shows the saved login (it asks at every start; Enter keeps it), or `FS13.Login --forget` |
| read a message after the window closed | `fs13-login.log` beside FS13.Login holds everything it printed (never a password) |
| use a Space Station 14 account | `FS13.Login --ss14`, or choose 2 at the first question |

(`FS13.Login.exe` on Windows, `./FS13.Login` on Linux.)

### `config.ini`

`config.ini` beside FS13.Login holds its settings, one `KEY = value` per line.
Open it with Notepad, change it, save; FS13.Login reads it at every start. A
line starting with `;` is switched off. `make-client-package` writes it, with
every line explained; players can change it too.

| Line | Does | Switched off |
| --- | --- | --- |
| `SERVER = play.example.org:1212` | the game server to join. OpenDream uses port 1212; BYOND ports such as 27016 do not work | FS13.Login asks |
| `ACCOUNTS = fs13, ss14` | the sign-in menu's order: the first is choice 1 and what Enter picks; leave one out to offer only the other. It only orders the menu; who keeps a name both have is the server's `NAME_CLASH` | `fs13, ss14` |
| `AUTH = https://auth.example.org/` | Frontier Station 13 accounts: the server owner's account service, its `PUBLIC_URL` | FS13.Login asks |
| `SS14_AUTH = https://auth.spacestation14.com/` | Space Station 14 accounts: Space Station 14's account service | the same address |
| `CLIENT_URL = ...` | where client updates come from (below) | no automatic updates |
| `REMEMBER = no` | keep no sign-in on this computer: every start asks for the password (a shared PC) | the sign-in is kept; every start shows it, Enter keeps it, F forgets it |
| `CLIENT = ...` | another client program to start (developers) | `client\Robust.Client` |

Command-line options win over the file: `--server`, `--auth`, `--username`,
`--ss14`, `--register`, `--forget`, `--no-update`, `--update`.

Where things are kept: the sign-in token in `%LOCALAPPDATA%\FS13\login.json`
on Windows and `~/.local/share/FS13/login.json` on Linux (readable by its owner
only there), never the password; the game's own settings in `client\user_data\`
inside the unpacked folder.

## What the client needs from the system

Everything else is inside the package: the engine, its .NET runtime and the
built-in browser.

| System | Needs | Who installs it |
| --- | --- | --- |
| Windows 10 or 11, 64-bit | Microsoft's Visual C++ runtime (2015-2022, x64), at least the version `client\requirements.txt` names. The engine's native libraries (SDL3, OpenAL, FreeType, ...) are linked against it; many PCs have it from other games | FS13.Login checks it before every start and offers to download it from Microsoft (`aka.ms/vs/17/release/vc_redist.x64.exe`) and install it; Windows asks for permission first |
| Linux, 64-bit (x86-64) | the distribution's graphics, sound, font and toolkit libraries: NSS, ALSA, GTK 3, Mesa (GBM, GL, EGL), X11 libraries, FreeType, ICU, OpenSSL, a font. Desktops have them; minimal installs (servers, WSL, containers) lack some | `install-dependencies.sh` in the package (in this repository: `scripts\opendream\install-client-dependencies.sh`). FS13.Login runs its `--check` before every start and offers to run it |

`make-client-package` works both out from the client it builds: it reads which
Visual C++ toolset the Windows libraries were built with and writes the minimum
into `requirements.txt`, and it warns when a Linux library the client's
binaries link against is missing from the install script's list.

## For you: building the packages

```
scripts\opendream\make-client-package.bat
```

builds the Windows and the Linux package in one run, from the same engine
build, with the same FS13.Login and the same settings:

| Lands in | What it is |
| --- | --- |
| `dist\fs13-client-win-x64.zip` | **send this to Windows players**: about 230 MB |
| `dist\fs13-client-linux-x64.tar.gz` | **send this to Linux players**: about 140 MB |
| `dist\fs13-client-win-x64\`, `dist\fs13-client-linux-x64\` | the same packages, unpacked, for testing |
| `dist\fs13-client-update-win-x64.zip`, `dist\fs13-client-update-linux-x64.tar.gz` | `client\` alone, for automatic updates (below) |

The Linux package is a tar.gz because a tar.gz keeps the programs' execute
permission; a zip made on Windows cannot.

Options, all optional:

| Option | Does |
| --- | --- |
| `-GameServer play.example.org:1212` | players are not asked for the server |
| `-AuthUrl https://auth.example.org/` | the auth service players sign in with. Default: `PUBLIC_URL` from `config\authconfig.txt`. It must be an address players can reach; the script warns when it is `127.0.0.1` |
| `-ClientUrl <address>` | turns on automatic client updates: the folder the update archives are hosted in, ending in `/` (below) |
| `-Platform win-x64` or `-Platform linux-x64` | only that package (default: both) |

For a public server, for example:

```
scripts\opendream\make-client-package.bat -GameServer play.example.org:1212 -AuthUrl https://auth.example.org/
```

Build new packages when:

* the engine changes (the `engine\` submodule moved): the client has to match
  the server's engine;
* the game server's or the auth service's address changes;
* the icon or the loading picture changes.

Game updates need no new package: the server sends the game's files at every
connect. The first build takes several minutes per platform; later ones are
quicker.

## Automatic client updates

1. Host the update archives in one folder at a fixed address:
   `fs13-client-update-win-x64.zip` and `fs13-client-update-linux-x64.tar.gz`.
   A GitHub release works: `https://github.com/<you>/<repo>/releases/latest/download/`
   always points at the newest release's files.
2. Build the packages once with `-ClientUrl <that folder address>`; each
   package's `config.ini` then names its own update file. Give players those
   packages. (Building one platform, `-ClientUrl` may also be the full address
   of its file.)
3. Whenever FS13.Login starts, it compares the server's client build
   (`fs13-<engine commit>`, which `run-opendream` and the exported
   `start-server` scripts announce) with `client\client-version.txt`. When they
   differ it downloads its update archive and replaces `client\` before
   starting.

After an engine update: build the packages, upload the new update archives to
the same folder, restart the server. Players get the new client on their next
sign-in. Without `-ClientUrl`, they download the new package from you instead.

## Icon and title

The window and taskbar icon is the game's own `icons\ss13_64.png`, the same
file the BYOND client's window uses (`interface\skin.dmf`); `FS13.Login.exe`
carries it too. The loading picture is `tools\branding\logo.png`. After
changing either, run `python tools\branding\make_icons.py`, commit, and build
new packages.

Until the client connects, its window title reads "OpenDream": the engine's
client code sets that. Connected, the game sets its own title.

## What is inside a package

```
fs13-client-win-x64\                fs13-client-linux-x64\
  FS13.Login.exe                      FS13.Login                sign-in, checks, update, starts the client
                                      install-dependencies.sh   installs the system libraries (Linux)
  config.ini                          config.ini                the settings below (Notepad)
  README.txt                          README.txt                the player instructions above
  client\                             client/                   the engine's client, its resources, the built-in browser
    Robust.Client.exe                   Robust.Client           the client program; FS13.Login starts it
    client-version.txt                  client-version.txt      fs13-<engine commit>
    requirements.txt                    requirements.txt        what FS13.Login checks before starting it
    Resources\                          Resources/              engine resources, FS13 branding, the client's code
```

## When something goes wrong

| The player sees | Cause and fix |
| --- | --- |
| `Cannot reach the account server at ...` | the auth service is not running, or the address in `config.ini` is not reachable from their PC (`127.0.0.1` only works on your own PC) |
| `Sign-in refused (InvalidCredentials)` | wrong username or password; you can set a new password (ACCOUNTS.md) |
| `Sign-in refused (AccountLocked)` | the account is locked by an admin, or, when the message says a Space Station 14 account has the name, `NAME_CLASH ss14` gives that name to the SS14 player (ACCOUNTS.md) |
| `Registration refused: ...` | the reason is in the message: the name is taken, belongs to a Space Station 14 account, or registration is closed |
| a window titled OpenDream with a Username and Address form | `Robust.Client` was started directly; start FS13.Login instead |
| Windows SmartScreen warns about `FS13.Login.exe` | the program is not code-signed; More info, Run anyway |
| Windows: `VCRUNTIME140.dll was not found` or `MSVCP140.dll was not found` | the Visual C++ runtime is missing: let FS13.Login install it, or install `aka.ms/vs/17/release/vc_redist.x64.exe` |
| Linux: `error while loading shared libraries: lib....so` | a system library is missing: run `./install-dependencies.sh` |
| Linux: `Permission denied` starting `./FS13.Login` | the package was unpacked by a tool that dropped permissions: unpack it with `tar xzf`, or run `chmod +x FS13.Login` |
| Linux: the game closes at once and FS13.Login says so | read the lines above its message; a missing library is the usual cause: `./install-dependencies.sh` |
