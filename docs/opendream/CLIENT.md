# The OpenDream client

On OpenDream, players do not use Dream Seeker. They run OpenDream's game
client, which comes to them one of two ways:

| Route | Player needs | Sign-in |
| --- | --- | --- |
| **The client package** you build with `scripts\opendream\make-client-package.bat` | the zip you send them; nothing to install | FS13.Login: a Frontier Station 13 account, or a Space Station 14 account |
| **The Space Station 14 launcher** | the launcher from spacestation14.com | a Space Station 14 account; the launcher downloads the client from your server |

Start here: [README.md](README.md). Accounts: [ACCOUNTS.md](ACCOUNTS.md).

## For players

The package's `README.txt` says the same:

1. Unzip `fs13-client-win-x64.zip` anywhere.
2. Run `FS13.Login.exe`. Nothing needs installing: the .NET runtime is inside.
3. The first time it asks: 1) a Frontier Station 13 account, 2) a Space
   Station 14 account, or 3) create a Frontier Station 13 account. Then the
   username and password, typed hidden.
4. It starts the game and connects. The sign-in is remembered for about a
   month; until then FS13.Login goes straight to the game.

| To | Do |
| --- | --- |
| connect to another server | `FS13.Login.exe --server host:port`, or edit `SERVER` in `fs13-login.txt` |
| sign in as someone else | `FS13.Login.exe --forget`, then run it again |
| use a Space Station 14 account | `FS13.Login.exe --ss14`, or choose 2 at the first question |

Where things are kept: the sign-in token in `%LOCALAPPDATA%\FS13\login.json`
(never the password), the game's own settings in `client\user_data\` inside
the unzipped folder.

On Linux (the `linux-x64` package): `chmod +x FS13.Login client/Robust.Client
client/Robust.Client.WebView` after unzipping.

## For you: building the package

```
scripts\opendream\make-client-package.bat
```

| Lands in | What it is |
| --- | --- |
| `dist\fs13-client-win-x64.zip` | **send this to players**: about 230 MB |
| `dist\fs13-client-win-x64\` | the same package, unzipped, for testing |
| `dist\fs13-client-update-win-x64.zip` | `client\` alone, for automatic updates (below) |

Options, all optional:

| Option | Does |
| --- | --- |
| `-GameServer play.example.org:1212` | players are not asked for the server |
| `-AuthUrl https://auth.example.org/` | the auth service players sign in with. Default: `PUBLIC_URL` from `config\authconfig.txt`. It must be an address players can reach; the script warns when it is `127.0.0.1` |
| `-ClientUrl <address>` | turns on automatic client updates from that address |
| `-Platform linux-x64` | a Linux package instead |

For a public server, for example:

```
scripts\opendream\make-client-package.bat -GameServer play.example.org:1212 -AuthUrl https://auth.example.org/
```

Build a new package when:

* the engine changes (the `engine\` submodule moved): the client has to match
  the server's engine;
* the game server's or the auth service's address changes;
* the icon or the loading picture changes.

Game updates need no new package: the server sends the game's files at every
connect. The first build takes several minutes; later ones are quicker.

## Automatic client updates

1. Host `dist\fs13-client-update-win-x64.zip` at a fixed address. A GitHub
   release works: `https://github.com/<you>/<repo>/releases/latest/download/fs13-client-update-win-x64.zip`
   always points at the newest release's file.
2. Build the package once with `-ClientUrl <that address>` and give players that
   package.
3. Whenever FS13.Login starts, it compares the server's client build
   (`fs13-<engine commit>`, which `run-opendream` and the exported
   `start-server` scripts announce) with `client\client-version.txt`. When they
   differ it downloads the update zip and replaces `client\` before starting.

After an engine update: build the package, upload the new update zip to the
same address, restart the server. Players get the new client on their next
sign-in. Without `-ClientUrl`, they download the new package from you instead.

## Icon and title

The window and taskbar icon is the game's own `icons\ss13_64.png`, the same
file the BYOND client's window uses (`interface\skin.dmf`); `FS13.Login.exe`
carries it too. The loading picture is `tools\branding\logo.png`. After
changing either, run `python tools\branding\make_icons.py`, commit, and build a
new package.

Until the client connects, its window title reads "OpenDream": the engine's
client code sets that. Connected, the game sets its own title.

## What is inside the package

```
fs13-client-win-x64\
  FS13.Login.exe          sign-in, update check, starts the client
  fs13-login.txt          AUTH (auth service), SERVER, CLIENT_URL
  README.txt              the player instructions above
  client\                 the game client: engine, its resources, the built-in browser
    Robust.Client.exe     the client program; FS13.Login starts it
    client-version.txt    fs13-<engine commit>
    Resources\            engine resources, FS13 branding, the client's code
```

## When something goes wrong

| The player sees | Cause and fix |
| --- | --- |
| `Cannot reach the account server at ...` | the auth service is not running, or the address in `fs13-login.txt` is not reachable from their PC (`127.0.0.1` only works on your own PC) |
| `Sign-in refused (InvalidCredentials)` | wrong username or password; you can set a new password (ACCOUNTS.md) |
| `Sign-in refused (AccountLocked)` | the account is locked by an admin |
| `Registration refused: ...` | the reason is in the message: the name is taken, belongs to a Space Station 14 account, or registration is closed |
| a window titled OpenDream with a Username and Address form | `client\Robust.Client.exe` was started directly; start `FS13.Login.exe` instead |
| Windows SmartScreen warns about `FS13.Login.exe` | the program is not code-signed; More info, Run anyway |
