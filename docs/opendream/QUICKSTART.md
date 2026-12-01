# Quick start

From nothing to playing on OpenDream, with your own accounts. Each step says
what to run and how you know it worked. The other guides in this folder have
the details.

**Where to type the commands:** open the repository folder in File Explorer,
click the address bar, type `cmd`, press Enter. Type each command in that
window.

**Database:** the OpenDream server runs on a **copy** of the live database
(`aurora_persist_od`), so testing on OpenDream never changes your real
characters, money or ships. Make the copy, and refresh it whenever you want
current data, with:

```
scripts\opendream\opendream-db-copy.bat
```

It asks before replacing the copy, and refuses while an OpenDream server runs.
Your BYOND server keeps using the live database as always. Only when OpenDream
is proven to save exactly like BYOND should it use the live one
(`opendream-start-all.bat -LiveDatabase`); back it up first
(`scripts\db_backup.bat`), and never run a BYOND and an OpenDream server on
the same database at the same time.

## 1. Build

```
scripts\opendream\build-opendream.bat -BuildEngine
```

Worked when it ends with `RESULT: CLEAN`. Do it again after pulling new code
(without `-BuildEngine` unless the engine changed).

## 2. Set your address

Players need two addresses: the **game server** and the **account service**.

| Who plays | Address to use |
| --- | --- |
| only you, on this PC | `127.0.0.1` |
| people on your home network | this PC's local address (`ipconfig`, "IPv4 Address") |
| people on the internet | your public address or domain |

In `config\authconfig.txt`, set the account service's address:

```
PUBLIC_URL http://<your address>:5580/
```

For the internet, put the account service behind HTTPS
(ACCOUNTS.md, "Going public") and use that `https://` address. Then open port
**1212** (UDP and TCP) on your router to this PC, and allow `dotnet.exe` when
Windows asks.

## 3. Start

Start Docker Desktop first if the game uses the database. Then:

```
scripts\opendream\opendream-start-all.bat
```

It starts the database, the account service and the game server, each in its
own window, and waits until players can join. Worked when it prints `READY`
(about 9 minutes). Anything already running is left alone.

On the database copy the Discord status bot is **not** started, so a test
server never shows up on your community's Discord. `-DiscordBot` starts it
anyway; on the live database it always starts.

Stop everything with:

```
scripts\opendream\opendream-stop-all.bat
```

It stops the game server right after a save, so nothing is lost: at once if
the last save is under 2 minutes old, otherwise at the next save (every 30
minutes; an admin's "Force Persistence Save" in game ends the wait). `-Now`
stops without waiting and loses what changed since the last save.

## 4. Make your account an admin

```
scripts\opendream\auth-admin.bat add <name> -Password <password>
```

Then add `<name> - Head Admin/Dev` to `config\admins.txt` and restart the game
server (step 3). The name is your ckey in the game.

## 5. Build the player downloads

```
scripts\opendream\make-client-package.bat -GameServer <your address>:1212
```

At the end it prints what players will get. **Check these two lines:**

```
Account server:   http://<your address>:5580/
Game server:      <your address>:1212
```

A yellow `NOTE` means an address only works on this PC (`127.0.0.1`). Fix
step 2 or `-GameServer` and run it again.

You get `dist\fs13-client-win-x64.zip` (Windows) and
`dist\fs13-client-linux-x64.tar.gz` (Linux).

## 6. Test it yourself

On this PC, the quickest way:

```
scripts\opendream\opendream-connect.bat
```

It asks for your account and joins the local server with this checkout's own
client. `-Forget` drops a saved login first, `-NoSignIn` joins without an
account (as `localhost@<name>`, no admin rights) to test the game alone.

As a player would:

1. Unzip `dist\fs13-client-win-x64.zip` anywhere.
2. Run `FS13.Login.exe`, choose `1` (FS13 account), type your name and password.
3. It starts the game and joins. Worked when you are in the lobby.

Wrong address? Open `config.ini` beside `FS13.Login.exe` with Notepad and fix
`SERVER` or `AUTH`. Players can do the same in their copy.

## 7. Send it to players

Send the zip (Windows) or the tar.gz (Linux). Players unpack it and run
FS13.Login: `1` for an existing FS13 account, `2` for a Space Station 14
account, `3` to create an FS13 account.

Your BYOND players keep their characters if their account name is their old
ckey: ACCOUNTS.md, "Bringing your BYOND players over".

## What to change where

| To change | Edit | Then |
| --- | --- | --- |
| the account service's address | `config\authconfig.txt`, `PUBLIC_URL` | restart window 1, rebuild the downloads (step 5) |
| who may create accounts | `config\authconfig.txt`, `REGISTRATION open` or `closed` | restart window 1 |
| who gets a name both FS13 and Space Station 14 have | `config\authconfig.txt`, `NAME_CLASH ss14` or `fs13` | restart window 1 |
| admins | `config\admins.txt` | restart window 2 |
| bans | in game, or `scripts\opendream\auth-admin.bat bans list` / `unban` / `add-ip` (ACCOUNTS.md, "Bans") | ban file: restart window 2 |
| the game's database | `config\dbconfig.txt`; `SQL_ENABLED` in `config\config.txt` turns it on or off | restart window 2 |
| the game server's port | `scripts\opendream\run-opendream.bat -AuthServer own -Port <n>` | rebuild the downloads with that port |
| the Discord status bot | `config\discord_status_bot.json` (from `config\example\`) | restart window 2 |
| a player's server, account service, remembered sign-in | `config.ini` beside FS13.Login (`SERVER`, `AUTH`, `REMEMBER = no`) | start FS13.Login again |

## When something goes wrong

FS13.Login keeps everything it printed in `fs13-login.log` beside it.

| You see | Do |
| --- | --- |
| `Cannot reach the account server` | window 1 is not running, or `AUTH` in `config.ini` is wrong |
| `Cannot reach the game server` | window 2 is not ready yet, or `SERVER` in `config.ini` is wrong (port 1212) |
| `Sign-in refused (InvalidCredentials)` | wrong name or password: `scripts\opendream\auth-admin.bat passwd <name>` |
| it signs in as the wrong account | at the "Saved login" question, type `F` |
| players elsewhere cannot connect | port 1212 not forwarded, or a `127.0.0.1` address in their `config.ini` |
