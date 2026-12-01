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
| 13 | Film grain, CRT lines, blur/flash/noise overlays not shown | anchored `A to B` screen ranges drew one tile; a transform's translation was scaled | engine `DreamViewOverlay.cs` | fixed (strength: see 24) |
| 14 | Blue tint in a cryopod missing | `client.color` and `animate(client)` did not exist | engine `DreamObjectClient.cs`, `AtomManager.cs`, `MsgClientColor`, `DreamInterfaceManager.cs`, `DreamViewOverlay.cs` | fixed |
| 15 | Field-of-view cone weaker, slower over time | override images left overlays (clothes, hair, held items) visible; deleted images never left `client.images` | engine `DreamViewOverlay.cs`, `DreamObjectImage.cs` | fixed (darkness strength: see 24) |
| 16 | Inventory icons piled up or missing after a restore | `screen_loc = null` still drew; `client.screen` allowed duplicates; `CENTER` whole tiles on even views | engine `DreamObjectMovable.cs`, `DreamList.cs`, `ScreenLocation.cs` | fixed; needs a test of the exact restore case |
| 17 | Maptext stylesheet, outlines, fonts | map `style` ignored, no outline, one font | engine `MapTextRenderer.cs`, `Tags/TagHtmlStyle.cs`, `MaptextFonts.cs`, `MsgFontResources` | fixed: stylesheet by class, outlines, the game's fonts by family name (map font as default); open: `text-shadow` |
| 18 | Flavour-text examine and timer display | maptext or browser output | to trace | open |
| 19 | Tick lag ("Cannot keep up"), slow boot | profile of a boot: list searches were two thirds of DM time (`DreamList.Remove`) | engine `DreamList.cs`, `DreamValue.cs` | first fix built; profile again after the next boot |
| 20 | Zoom differs from BYOND | preferences (7), letterbox (3) | engine | recheck after 3 and 7 |
| 21 | BYOND `.sav` files (pAI, player notes) | OpenDream reads its own format only | engine `DreamObjectSavefile.cs` | OpenDream keeps its own savefile beside a BYOND one and never overwrites it; reading the BYOND data itself (a converter) open |
| 22 | `TOP`/`LEFT`/`RIGHT`/`BOTTOM` anchors on a cropped map | anchors use the full view, not the visible part | engine `ScreenLocation.cs` | open |
| 23 | `winget` of `default.*` (client log error) | tgui asks for a `default` macro set; this skin has none, so BYOND finds nothing either | none | not a difference |
| 24 | Translucent overlays weaker or darker than BYOND (grain, cone, CRT, glass, HUD) | blending in linear light (sRGB targets) where BYOND blends in gamma space; alpha applied again at each relay | engine render targets and blend shaders | open: measure with a BYOND screenshot first |
| 25 | Plane-master alpha ignored (lighting_alpha, roof fading), colour applied twice | plane pass never applied alpha, re-applied the colour matrix | engine `DreamPlane.cs` | fixed |
| 26 | HUD one frame late; light masks a frame behind | planes rendered strictly by number, relays read last frame | engine `DreamViewOverlay.cs` (render-source order) | fixed |
| 27 | Filters rays, ripple, bloom; `animate()` on filters | not implemented | engine shaders, `DMOpcodeHandlers.cs`, `DreamFilterInterpolation.cs` | fixed (tune against BYOND); wave, layer, motion/radial/angular blur open (unused by FS13) |
| 28 | Alpha mask uses colour x alpha, ignores x/y; drop shadow offset and negative size | shader differences | engine `alpha.swsl`, `drop_shadow.swsl` | open: confirm against BYOND |
| 29 | `PIXEL_SCALE`, `KEEP_TOGETHER` buffer (256 px), `BLEND_INSET_OVERLAY`, `BLEND_ADD` on transparent targets | partial | engine | open |
| 30 | Bans in the database, SQL preferences, whitelists, loadouts, polls, notes, the world API all failing | the legacy `GLOB.dbcon` / `DBQuery` layer (213 uses, 37 files) ran on BYOND's built-in MySQL client, which OpenDream lacks; it was stubbed to fail | game `code/defines/procs/dbcore.dm` (`#ifdef OPENDREAM`: the client's procs on rust_g) | fixed; checked by the persistence comparison |
