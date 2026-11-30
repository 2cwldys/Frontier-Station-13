# Third-party licenses

Frontier Station 13 itself is licensed under the GNU Affero General Public
License v3.0 (see `LICENSE`). It runs on, and ships alongside, the following
separately licensed works. Nothing below is relicensed by being referenced
here; each keeps its own terms, and none of them is combined into this
repository's own code.

| Component | Where | License | Relationship |
| --- | --- | --- | --- |
| [OpenDream](https://github.com/OpenDreamProject/OpenDream) (via the [2cwldys/OpenDream](https://github.com/2cwldys/OpenDream) fork) | `engine/` submodule | MIT | The engine the game runs on. The DM code here is compiled by its DMCompiler and executed by its runtime, exactly as BYOND used to; the engine is a separate program, so the game stays AGPL-3.0 and the engine stays MIT. |
| [Robust Toolbox](https://github.com/space-wizards/RobustToolbox) | `engine/RobustToolbox/` (nested submodule) | MIT for code contributed after 13 March 2019, GPL-3.0 for earlier code, CC-BY-SA 3.0 US for its assets -- see its `legal.md` | The game engine OpenDream is built on (the same split Space Station 14 uses). GPL-3.0 and MIT are both compatible with AGPL-3.0. |
| [StrongDMM](https://github.com/SpaiR/StrongDMM) | `tools/StrongDMM/` submodule | GPL-3.0 | Standalone map editor for the `.dmm` files. Referenced for pinning only -- never linked into or compiled with anything here. GPL-3.0 is explicitly compatible with AGPL-3.0 (AGPL section 13). |
| [rust_g](https://github.com/Aurorastation/rust-g) (Aurora fork of tgstation/rust-g) | `rust_g.dll`, `librust_g.so` (32-bit, BYOND) and `rust_g64.dll`, `librust_g64.so` (64-bit, OpenDream) | MIT | Native helper library the game calls through `call_ext()`. The 64-bit builds carry `rust_g64.dll.patch` describing the exact source and the one build-guard change applied. |
| [tgui](https://github.com/tgstation/tgstation/tree/master/tgui) | `tgui/` | AGPL-3.0 (/tg/station's license) | The web-based UI framework, rendered by the client's embedded Chromium. |
| [Chromium Embedded Framework](https://bitbucket.org/chromiumembedded/cef) | pulled by the engine's client build (Robust.Client.WebView) | BSD-3-Clause | Renders `browse()` / tgui / chat panes in the OpenDream client. |
| [.NET](https://github.com/dotnet/runtime) | SDK pinned in `dependencies.sh` (`DOTNET_SDK_VERSION`) | MIT | Builds and runs the engine. |
| [BYOND](https://www.byond.com/) | external install, pinned in `dependencies.sh` (`BYOND_MAJOR`/`BYOND_MINOR`) | Proprietary (free to use) | Still compiled against while the `main` branch targets BYOND; nothing from it is distributed here. |

How the two engines coexist in one AGPL-3.0 codebase: every OpenDream-specific
line of DM is behind `#ifdef OPENDREAM` (a macro only OpenDream's compiler
defines), so the same tree compiles for both; `scripts/opendream/dual-compile.ps1`
checks that. Engine changes never live in this repository -- they go to the
MIT fork (and upstream), and the game only consumes them through the
submodule.
