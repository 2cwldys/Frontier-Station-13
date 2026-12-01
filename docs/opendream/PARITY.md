# OpenDream parity with the BYOND client

The goal: the game on OpenDream looks and behaves exactly as it does on BYOND.
Every difference found goes here with where it is fixed. Engine fixes go to the
fork (`engine\`, branch `fs13`, 2cwldys/OpenDream); game-side bridges are
`#ifdef OPENDREAM` blocks. A fix is "done" when it has been seen working in
game; "fixed" means built but not yet confirmed in game.

| # | Difference | Cause | Where | Status |
| --- | --- | --- | --- | --- |
| 1 | Stat panel empty, no verbs, cover opens to nothing | `byond://winset?id=...` quoted the id; the winset matched no element | engine `ControlBrowser.cs` | fixed |
| 2 | tgui windows do not close, move or resize | same as 1 (every `Byond.winset(Byond.windowId, ...)`) | engine | fixed |
| 3 | Black band under the map, black line beside the lobby art | map ignored `letterbox = false` | engine `ScalingViewport.cs`, `ControlMap.cs` | fixed |
| 4 | Window and taskbar icon, title, loading logo | the fork had OpenDream's branding | engine `Resources/manifest.yml`, `Resources/FS13` | fixed |
| 5 | White panes instead of the skin's blue | browser controls always painted white | engine `ControlBrowser.cs` | fixed (pages themselves: check) |
| 6 | `world.realtime` 0 to 9 | `TimeSpan.Milliseconds` instead of the total | engine `DreamObjectWorld.cs` | fixed |
| 7 | UI preferences (zoom, UI style, ...) not applied | `null[A] >> B` threw and aborted the SQL preferences load | engine `DMOpcodeHandlers.cs` | fixed |
| 8 | Maptext: not centred, wrong height, no colours, no bold | maptext renderer had no alignment, started at the box bottom, dropped `style`/`align` and HTML tags | engine `MapTextRenderer.cs`, `HtmlParser.cs`, `Tags/TagHtmlStyle.cs` | fixed (alignment, top start, b/i/span/div/p/center, colour, weight, italic, size) |
| 9 | Bans not enforced | OpenDream never calls `world/IsBanned` | game `client_procs.dm` (`#ifdef OPENDREAM`) | fixed |
| 10 | Legacy ban file unreadable | OpenDream cannot read BYOND savefiles | game `NewBan.dm`: `data/banlist_opendream.sav` | fixed |
| 11 | Drydock crew lists not loaded at boot | lookup by number, not text (BYOND too) | game `persistence_shuttles.dm` | fixed |
| 12 | Server pinned to four cores after the boot | `opendream-start-all` affinity carried into play | `scripts/opendream/opendream-start-all` | fixed |
| 13 | Film grain, CRT lines not shown | render pipeline (planes, filters, blend modes) | engine rendering | under audit |
| 14 | Blue tint in a cryopod missing | render pipeline / client colour | engine rendering | under audit |
| 15 | Field-of-view cone weaker | render pipeline | engine rendering | under audit |
| 16 | Inventory icons missing after a persistence restore, overlapping in slots | appearance / screen object rendering | engine rendering | under audit |
| 17 | Maptext stylesheet, outlines, fonts | map `style` ignored, no outline, one font | engine `MapTextRenderer.cs`, `Tags/TagHtmlStyle.cs`, `ControlMap.cs` | fixed: map stylesheet by class, `-dm-text-outline`; open: custom font files (`font-family`), `text-shadow` |
| 18 | Flavour-text examine and timer display | maptext or browser output | to trace | open |
| 19 | Tick lag ("Cannot keep up"), slow boot | profile of a boot: list searches were two thirds of DM time (`DreamList.Remove`) | engine `DreamList.cs`, `DreamValue.cs` | first fix built; profile again after the next boot |
| 20 | Zoom differs from BYOND | preferences (7), letterbox (3) | engine | recheck after 3 and 7 |
| 21 | BYOND `.sav` files (pai.sav, banlist.bdb) | OpenDream reads its own format only | converter or SQL | open |
| 22 | `TOP`/`LEFT`/`RIGHT`/`BOTTOM` anchors on a cropped map | anchors use the full view, not the visible part | engine `ScreenLocation.cs` | open |
| 23 | `winget` of `default.*` (client log error) | tgui asks for a `default` macro set; this skin has none, so BYOND finds nothing either | none | not a difference |
