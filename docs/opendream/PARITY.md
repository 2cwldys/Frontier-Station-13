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
| 22 | `TOP`/`LEFT`/`RIGHT`/`BOTTOM` anchors on a cropped map | anchors use the full view, not the visible part | engine `ScreenLocation.cs`, `ScalingViewport.cs`, `DreamViewOverlay.cs` | fixed: they follow the visible edge, `NORTH`/`SOUTH`/`EAST`/`WEST` stay on the full view |
| 23 | `winget` of `default.*` (client log error) | tgui asks for a `default` macro set; this skin has none, so BYOND finds nothing either | none | not a difference |
| 24 | Translucent overlays weaker or darker than BYOND (grain, cone, CRT, glass, HUD) | blending in linear light (sRGB targets) where BYOND blends in gamma space; alpha applied again at each relay | engine render targets and blend shaders | open: measure with a BYOND screenshot first |
| 25 | Plane-master alpha ignored (lighting_alpha, roof fading), colour applied twice | plane pass never applied alpha, re-applied the colour matrix | engine `DreamPlane.cs` | fixed |
| 26 | HUD one frame late; light masks a frame behind | planes rendered strictly by number, relays read last frame | engine `DreamViewOverlay.cs` (render-source order) | fixed |
| 27 | Filters rays, ripple, bloom; `animate()` on filters | not implemented | engine shaders, `DMOpcodeHandlers.cs`, `DreamFilterInterpolation.cs` | fixed (tune against BYOND); wave, layer, motion/radial/angular blur open (unused by FS13) |
| 28 | Alpha mask uses colour x alpha, ignores x/y; drop shadow offset and negative size | shader differences | engine `alpha.swsl`, `drop_shadow.swsl`, `DreamFilter.cs` | fixed: mask from alpha only with x/y and edges, shadow `offset` grows it, shadow room sized right; open: negative (inset) shadow, unused by FS13 |
| 29 | `PIXEL_SCALE`, `KEEP_TOGETHER` buffer (256 px), `BLEND_INSET_OVERLAY`, `BLEND_ADD` on transparent targets | partial | engine `DreamViewOverlay.cs` | `KEEP_TOGETHER` sized to its contents: fixed; `PIXEL_SCALE`, inset overlay (needs a RobustToolbox blend mode), add onto transparent: open |
| 30 | Bans in the database, SQL preferences, whitelists, loadouts, polls, notes, the world API all failing | the legacy `GLOB.dbcon` / `DBQuery` layer (213 uses, 37 files) ran on BYOND's built-in MySQL client, which OpenDream lacks; it was stubbed to fail | game `code/defines/procs/dbcore.dm` (`#ifdef OPENDREAM`: the client's procs on rust_g) | fixed; checked by the persistence comparison |
| 31 | Intrepid, Canary, Quark, Spark and the escape pods had no shuttle on OpenDream, so their positions were not saved | BYOND's `locate(/area/x)` creates the area when none exists; OpenDream returned null. Those ships name Horizon areas the Frontier map does not use (`sccv_horizon_shuttles.dm` overrides `frontier_shuttles.dm`), so on BYOND they bind to empty created areas | engine `DMOpcodeHandlers.cs` (`Locate`) | fixed; the Horizon override itself is a game bug on both engines, left for the owner |
| 32 | Container contents saved in another order (a refilled crate came back reversed) | an object's contents came from the physics engine's child hash set, which reuses freed slots last-first; BYOND keeps entry order. `contents.Cut()` did nothing | engine `DreamObjectMovable.cs`, `DreamList.cs` (`MovableContentsList`) | fixed |
| 33 | Numbers in saved JSON differ (`9.09858E-05`, `21.836601`) | `json_encode` wrote .NET's shortest round trip with a capital E; text conversion also wrote a capital E. BYOND writes six significant digits, small e | engine `DreamValue.cs` (`FormatFloat`), `DreamProcNativeRoot.cs` | fixed |
| 34 | Parts inside other objects saved as if they stood on the map (59 canisters, 9 sleepers, 5 cameras, 3 fabricators inside mech parts at CentCom) | BYOND gives `x`/`y`/`z` = 0 to anything not directly on a turf; OpenDream gave the container's position | engine `DreamObjectMovable.cs` | fixed |
| 35 | `for(... in world)` and `locate(type)` walked objects in nullspace | BYOND leaves out objects whose own loc is null (nested ones count) | engine `AtomManager.cs` | fixed |
| 36 | Restored floor papers kept on OpenDream, lost on BYOND | `paper.dm` sets `x`/`y`/`z` to null on restore; BYOND moves the paper to nullspace, OpenDream threw and the fallback kept it | engine `DreamObjectMovable.cs` | fixed (OpenDream now matches BYOND); the paper loss itself is a game bug on both, left for the owner |
| 37 | 3 `add_reagent` on null when CentCom water turfs are restored | both engines hit it; BYOND passes the error from the new turf's `New()` to the turf restore's `try/catch`, OpenDream ran `New()` on a separate thread so the restore carried on | engine `DMOpcodeHandlers.cs`, `DreamMapManager.cs` | fixed: same outcome as BYOND ("Failed to restore turf" on those 3 tiles) |
| 38 | Air leaked through double-width airlocks (a z10 room merged with the vacuum beside it) | BYOND puts an object whose bounding box covers several tiles in every covered turf; OpenDream ignored `bound_*` and `locs` | engine `DreamObjectMovable.cs`, `DreamList.cs`, `DreamProcNativeRoot.cs`, DMStandard `Movable.dm` | fixed: zones restore as on BYOND (161 applied, 6 unmatched) |
| 39 | Tick lag, slow boot and saves | profiled: DM execution is about 90% of the game thread; real GC pauses about 6% (the profiler itself inflated them); list loop copies and appearance finalizers made most garbage | engine `DreamEnumerators.cs`, `ImmutableAppearance.cs` | improved (save: GC pauses 47 s -> 29 s); boot 6.5 to 8 min against BYOND 14; interpreter speed next |
| 40 | T did not open the say box | the open command arrives wrapped in quotes; BYOND strips them, OpenDream ran nothing | engine `DreamInterfaceManager.cs` (`RunCommand`) | fixed |
| 41 | Stat panel cover: white strip, art not over the buttons | panes ignored their own `background-color` and `image`/`image-mode` (the cover paints its art on the button strip) | engine `ControlWindow.cs` | fixed |
| 42 | Restored inventory items invisible until clicked | the client resolved a screen object when its add event arrived; an object created the same tick arrived later and was never shown | engine `ClientScreenOverlaySystem.cs` | fixed |
| 43 | Doors played the wrong animation | a finished flick drew the flicked state's first frame until cleared, flashing the opposite state; the overlay-flick change made it worse and was undone | engine `DreamIcon.cs` | fixed (2nd try) |
| 44 | Autosave timer and examine text missing; floating chat at another height | BYOND puts maptext at the bottom of its box unless `valign`/`vertical-align` says otherwise (FS13 status displays use `valign="top"`); OpenDream started it at the top | engine `MapTextRenderer.cs` | fixed; `text-shadow` drawn as a 1px halo; `'Small Fonts'` (Windows font) uses the shipped Grand9K Pixel |
| 45 | Client closed on join | content sandbox rejected `System.IO.Path`; rays/bloom shader colour defaults were `0` | engine `MaptextFonts.cs`, `dreamshaders.yml` | fixed |
| 46 | Cryo blue tint (client.color) not visible | owner confirmed it works | - | not a difference |
| 47 | Runtime errors in play: `instability_display` null, `title_suffix` on null | also in BYOND logs | game code | not a difference |
| 48 | T opened nothing; Tab broke hotkeys; could not type in the input bar | global winsets split only on ; and & (the skin uses spaces); a quoted command with inner quotes was refused; macros fired while typing | engine `ParamsHelpers.cs`, `DreamInterfaceManager.cs`, `InterfaceMacro.cs` | fixed |
| 49 | Say box not over the input bar; tgui windows could not be dragged | RobustToolbox could not move windows; titlebar=false windows had a title bar | RobustToolbox fork (Position), engine `ControlWindow.cs`, `modal.dm` (OPENDREAM branch) | fixed |
| 50 | Hover text and L freelook dead; highlights stuck or on the wrong atom; stutter when moving the mouse | mouse events went to the atom only when its own type overrode the proc (BYOND also when /client does); no control argument; each mouse event downloaded the whole mouse map from the GPU | engine `AtomManager.cs`, `MouseInputSystem.cs`, `ControlMap.cs`, `DreamViewOverlay.cs`, RobustToolbox readback region | fixed |
| 51 | Custom cursor missing | client.mouse_pointer_icon from the type default was never sent | engine `DreamObjectClient.cs` | fixed |
| 52 | Cover art did not cover the button strip | resources could not be looked up by ref (image='[0x...]') | engine `DreamManager.Connections.cs` | fixed |
| 53 | Toggle Fullscreen not borderless | titlebar=false;is-maximized=true not mapped | engine `ControlWindow.cs` | fixed |
| 54 | Splitter drag bar missing | bar width 0 | engine `Splitter.cs` | fixed |
| 55 | Health doll green, behind-you ping invisible | overlay plain colours applied after the parent matrix; matrix multiply dropped the constant row | engine `DreamViewOverlay.cs`, `ColorMatrix.cs` | fixed |
| 56 | Right-click menu repeated Move To Top, white | one entry per carried item; owner asked for navy | engine `VerbMenuPopup`, `DreamStylesheet.cs` | fixed |
| 57 | NEXT SAVE not blue; overhead chat ugly and garbled | no text-shadow glow; system fonts not used; pixel stand-in drawn between sizes; &zwsp; shown as text | engine maptext (`TagHtmlStyle`, `MaptextFonts`, `HtmlParser`, `MapTextRenderer`) | fixed |
| 58 | Choppy movement and input lag | glide assumed 20 ticks/s (FS13 runs 30) | engine `AtomGlideSystem.cs`, `DreamObjectWorld.cs` | fixed; more measuring to do |
| 59 | Equipped items invisible until clicked | not found yet | to trace with logging | open |
