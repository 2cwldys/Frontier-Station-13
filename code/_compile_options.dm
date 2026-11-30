/*
	This file must be one of the first files included right after the linters to lint it
	This is because the compile options must be defined in every other file, including /world that are included
*/


#define BACKGROUND_ENABLED 0    // The default value for all uses of set background. Set background can cause gradual lag and is recommended you only turn this on if necessary.
								// 1 will enable set background. 0 will disable set background.

// If defined, the sunlight system is enabled. Caution: this uses a LOT of memory.
//#define ENABLE_SUNLIGHT

// ============================================================
// FRONTIER STATION -- fork-specific compile options below.
// Everything from here down to "END FRONTIER STATION" is unique to this
// fork and does not exist in the upstream Aurora.3 codebase (Aurorastation/
// Aurora.3) -- kept together in one block, separate from the
// upstream-matching entries above and the upstream build-tooling cascade
// below, so future merges from upstream only ever touch those two
// untouched regions.
// ============================================================

// If defined, the Missions Board's "kill" mission type is offered/active again.
// Disabled by default -- missions currently only offer "fetch" and "visit".
//#define ENABLE_KILL_MISSIONS

// If defined, faction-affiliated hostile NPCs (commander's beacon/faction
// barracks soldiers) show an extra examine line marking them as cloned
// combat drones. Off by default.
#define FACTION_AI_CLONE_SOLDIERS

// If defined, admins (R_ADMIN) examining a hostile NPC see a live "[NPC AI]"
// state dump (stance, order, scheduling, move loop, commanding beacon).
// Defined by default -- comment out to strip it entirely from the build.
//#define NPC_AI_DEBUG_EXAMINE

// If defined, the airlock cycler controller's console shows a "Diagnostics"
// section (live cycle state/target, chamber/external/internal pressure,
// pump status, and every linked tag or "not linked"). Meant for build-time
// troubleshooting -- comment out to strip it from live/production builds so
// players don't see internal tag/ref debug info in a normal console.
//#define AIRLOCK_CYCLER_DIAGNOSTICS

// If defined, a shuttle console that finds no valid landing sites also
// reports WHY each nearby destination was refused -- in chat when Choose
// Destination comes up empty, and as a section on the console itself. The
// text names raw turf types and coordinates, so comment this out for a
// live/production build; defined by default while docking geometry is still
// being actively tested.
//#define DOCKING_REFUSAL_DIAGNOSTICS

// If defined, ship engines log their own ship-registration attempt (whether
// the SSshuttle.ships scan ran, which area the engine is actually in, and
// whether check_ownership() matched) plus every backup fuel draw, and the
// commission capture logs what it captured. For chasing the "no engines
// detected" / fuel port not reaching the engine terminal problem -- comment
// out to strip it entirely.
//#define DRYDOCK_ENGINE_DIAGNOSTICS

// If defined, restoring a saved /turf/simulated/wall logs whether the row
// carried a saved material, what material the turf actually ended up with,
// and its icon var before/after the restore path's own guarantee step runs.
// For chasing a restored wall showing icon=null despite ChangeTurf()'s own
// Initialize() supposedly assigning a default material -- comment out to
// strip it entirely. Defined by default while this is still being actively
// chased.
#define WALL_RESTORE_DIAGNOSTICS

// If defined, /datum/hud/instantiate() (hud.dm) logs whether
// apply_gameui_border() actually landed the decorative window border in
// mymob.screens/client.screen, and its resolved transform/view size, right
// after calling it -- for chasing a report that the border never shows for
// the new_player/lobby mob despite being designed to (allstate = 1,
// fullscreen.dm). Comment out once resolved.
#define GAMEUI_BORDER_DIAGNOSTICS

// If defined, wall-mounted machine save/restore logs each machine's
// type/position/dir/pixel offset at save time and at worldstate restore
// time -- so a mismatch can be diagnosed by comparing what was saved
// against what came back. Offsets are now persisted verbatim rather than
// re-derived from dir, so a healthy boot should show the saved and restored
// values matching exactly. Defined by default while wall-mount positioning
// is still being actively chased.
#define WALL_MACHINE_DIAGNOSTICS

// If defined, logs the shoes slot specifically at mob inventory save and
// restore time -- what's actually equipped there, whether it's identified as
// a rig/voidsuit's own component (_persistence_item_is_suit_component(),
// persistence_mobs.dm), and what the rig's own boots-deploy attempt
// (toggle_piece(), rig.dm) does when it runs. For chasing a report of boots
// worn under a sealed rig being lost across a cryo save/restore cycle --
// comment out to strip it entirely. Defined by default while this is still
// being actively chased.
#define RIG_BOOT_RESTORE_DIAGNOSTICS

// If defined, fastening a pipe fitting logs its pipe_type/dir/pipe_dir
// before construction (construction.dm), and explicitly logs when no case
// in the build switch matched -- so a fitting that vanishes without
// building anything leaves a trace of exactly which pipe_type value was
// responsible. Defined by default while this is actively being chased.
#define PIPE_CONSTRUCTION_DIAGNOSTICS

// If defined, the floor-item persistence path logs every decision it makes
// for a faction-tagged clothing item: which branch dropped it (if any),
// whether its extra state blob was built, and which restore branch ran on
// the next boot. Purely diagnostic -- comment out to strip it entirely.
//#define PERSISTENCE_FLOOR_ITEM_DEBUG

// If defined, every lobby music track switch (_advance_lobby_track(),
// sound.dm) logs the track name, the real elapsed time since the previous
// switch, and that track's own known length from lobby_track_durations
// (_lobby_track_durations.dm) -- so a report of a track cutting off early can
// be checked against a real timestamped record instead of going on ear alone.
// Defined by default while this is actively being chased.
#define LOBBY_MUSIC_DIAGNOSTICS

// If defined, real (non-Hub) factions are limited to ONE cargo order
// category, chosen at founding and changeable later (command rank, 1-month
// real-world cooldown, or admin override anytime). Off -- every
// faction console orders from every category, same as today.
#define FACTION_CARGO_SPECIALIZATION

// Sentinel value for allowed_cargo_category meaning "no restriction" --
// admin-only ("Manage Faction Account" -> "Set Cargo Category"), for
// granting a real faction the same unrestricted ordering Hub already gets
// hardcoded by uid, without actually making it Hub.
#define FACTION_CARGO_CATEGORY_ALL "*all*"

// If defined, world.visibility is toggled off then back on ~10 seconds after
// the persistence world-ready gate finishes (persistence_world_ready.dm) --
// works around BYOND's hub-announce apparently needing an explicit runtime
// change to world.visibility rather than firing off its already-TRUE default
// at boot. Defined by default -- comment out to disable the workaround.
#define REPUBLISH_HUB_VISIBILITY_ON_BOOT

// If defined, show_revision_info() (getrev.dm) actually displays anything --
// server revision/branch/date, GitHub commit link, current map, and any
// test-merged PRs. Covers both the "Show Server Revision" OOC verb and the
// automatic display that fires once per client session right after a
// character wakes from cryo (new_player.dm). Defined by default -- comment
// out to strip revision/build info from what players can see entirely.
#define SHOW_GIT_LOG

// If defined, a connecting player who has certifiably spawned a character
// at least once before hears WELCOME_BACK instead of
// WELCOME_TO_FRONTIER_STATION when they reach the lobby (ss13_characters'
// first_spawned_at column, via a new SQL COUNT query -- requires
// GLOB.config.sql_saves). Off -- every connecting player always hears
// WELCOME_TO_FRONTIER_STATION regardless of history, no DB query at all.
//#define WELCOME_BACK_VOICE_LINES

// If defined, the server automatically triggers a deployment sync
// (scripts/deploy.sh / deploy.ps1, same as the "Sync Deployment Branch"
// admin verb) the moment SSgithub detects a pull request merge into the
// configured deployment branch (GLOB.config.github_branch) -- no admin
// action needed. Requires GITHUB_ENABLED, GITHUBURL, and GITHUB_BRANCH all
// configured in config.txt (see docs/deployment.md). Off by default --
// leave undefined to require the admin verb to be run manually instead.
//#define FORCE_COMPILE_ON_MERGE

// ##### Local game-server shards (containerized, admin/auto-spawned) #####
// DO NOT ENABLE THIS UNLESS YOU KNOW WHAT YOU'RE DOING.
//
// If defined, this server can create and manage OTHER local DreamDaemon
// instances ("shards") on the same machine -- each a fresh-local-data
// Docker container sharing this server's own central database (see
// docs/cross_server_persistence.md), triggered by an admin TGUI panel
// (default) or, optionally, automatically once population crosses a
// configured threshold. This works by letting the game process shell out
// to Docker (world.shelleo(), same Trusted-security-level gate every other
// shelleo() call site in this codebase already requires) -- that's real
// blast radius beyond anything else compile-gated in this file, which is
// why this is a compile-time barrier rather than just a config.txt toggle
// like everything else in the cross-server system. Off by default; a
// normal build never compiles any of this in, not even as dead code behind
// a runtime check.
//#define ALLOW_CENTRAL_SHARD_SPAWNING

// If defined (default), the periodic persistence autosave (SSpersistence)
// reschedules itself to the next real-world wall-clock boundary (e.g. every
// :00/:30, via _next_aligned_fire(), persistence.dm) instead of a flat
// "wait minutes from whenever this save finished" -- see
// docs/cross_server_persistence.md. This is what lets every central-linked
// server land its autosave within seconds of each other instead of
// drifting apart by boot time. Undefine to fall back to the old flat
// schedule (no alignment query against the local DB) -- useful to compare
// behavior against, or as a quick rollback without reverting code.
//#define CENTRAL_AUTOSAVE_ALIGNMENT

// If defined, every log_admin() entry is also mirrored to Discord via a new
// "admin_log" webhook tag (WEBHOOK_ADMIN_LOG, __DEFINES/webhook.dm) -- add a
// webhook to config/webhooks.json (or ss13_webhooks) with "admin_log" in its
// tags list to actually receive them. log_admin_private()/log_admin_circuit()/
// log_adminsay() are deliberately NOT included -- see admin.dm's own
// ADMINPRIVATE-is-stripped-from-public-logs convention. Off by default --
// leave undefined to keep admin logs server-local only.
#define EXPORT_ADMIN_LOG_TO_DISCORD

// If defined, security events are mirrored to a separate law-enforcement
// Discord channel via the "law_enforcement" webhook tag
// (WEBHOOK_LAW_ENFORCEMENT, __DEFINES/webhook.dm) -- highsec offenses and
// distress calls as they reach responders' PDAs, plus First Responder
// enforcement actions (repossession, force-stash, scuttling, schematic
// withdrawal, stolen-flag clearing). Separate from EXPORT_ADMIN_LOG_TO_DISCORD
// so a security channel can get these WITHOUT being handed the whole admin
// log; admin logging is unaffected either way. Add a webhook carrying that
// tag to config/webhooks.json (its optional "mention" field is what pings a
// role). On by default -- harmless when no such webhook is configured, since
// post_webhook_event() only delivers to webhooks that carry the tag.
#define EXPORT_LAW_ENFORCEMENT_TO_DISCORD

// If defined, the last active player character going to cryo immediately
// triggers a full persistence autosave (runLobbyEmptyAutosave(),
// persistence.dm) instead of waiting for the next periodic save. Comment
// out to disable -- lobby-empty saves then only happen on the regular
// periodic timer.
#define LOBBY_EMPTY_AUTOSAVE

// If defined, objectsFinalize() (persistence_objects.dm) permanently deletes
// duplicate ss13_persistent_objects rows at the start of every periodic
// autosave, before writing this cycle's fresh data -- same (type, x, y, z,
// map_path) with more than one row, keep only the highest id (the most
// recently created), delete the rest, and ONLY if the row being deleted is
// already expired (expires_at <= NOW()). Never touches an active row or the
// one row being kept, so it can't remove anything a player would actually
// see in the world -- see objectsCleanupDuplicateEntries()
// (persistence_objects_sql.dm) for the exact query.
//
// This exists because reviving every expired row after the periodic save
// stalls (scripts/db_fix_expired_objects.ps1) can put more than one active
// row at the same spot if one of them had actually been superseded on
// purpose -- multiple copies of the same structure then spawn stacked on
// top of each other. Running this every cycle keeps that from accumulating
// again between now and whenever the underlying stall is fixed.
//
// Off by default -- new and not yet battle-tested against live data; the
// standalone scripts/db_fix_expired_objects.ps1 -Apply already does the
// same cleanup by hand, on demand, without needing this compiled in.
#define AUTO_DB_CLEANUP

// If defined, a faction beacon powering off for ANY reason (_power_down(),
// faction_beacon.dm -- manual TGUI toggle, ran out of fuel credits, or
// faction bankruptcy) also immediately purges its station's saved
// persistence rows (SSpersistence.purgeZRows(), persistence_zlevel_reset.dm)
// -- the same cleanup an admin can already do by hand via "Unpin Site"/
// "Remove Away Site" -> Purge. Without this, the Z just stops saving/loading
// (setZLevelPersistence()'s own doc comment: "doesn't wipe anything") and
// its old rows sit in the DB as dead duplicates forever. Purging only
// touches on-disk DB rows, never the live round, so powering the same (or a
// different) beacon back on afterward works normally -- the next save just
// writes fresh rows, same as any newly-claimed site's first save. Off by
// default.
#define FACTION_BEACON_AUTO_PRUNE_ON_POWER_DOWN

// If defined, growing a clone through the resleeving pipeline
// (order_clone_from_lace(), resleever_cloning.dm) charges CLONE_ORDER_COST --
// to the faction when the cloning pod and resleever are both tagged to the
// same faction, otherwise to the ordering character's own account. Comment
// out to make cloning free: the charge, the refund-on-failure path, and the
// affordability checks are all skipped, and the resleever's UI stops showing
// a price. On by default.
#define CLONING_COSTS_CREDITS
/// Credits charged per clone while CLONING_COSTS_CREDITS is enabled. Lives
/// here rather than beside the pipeline so the machine, its UI data and the
/// billing path all read one number.
#define CLONE_ORDER_COST 10000
/// How long a resleeving-pipeline clone takes to grow after being ordered
/// (order_clone_from_lace()/_finish_clone_growth(), resleever_cloning.dm) --
/// previously instant, which read as the fee buying an already-finished body.
#define CLONE_GROWTH_TIME 90 SECONDS

/// Credits charged to print a blank IPC chassis from the prosthetics
/// fabricator (bioprinter.dm's "IPC Body" product) -- billed the same
/// faction-if-tagged-and-member/personal-otherwise way CLONE_ORDER_COST is,
/// but always charged regardless of CLONING_COSTS_CREDITS: this is a
/// deliberately steep, separate cost for the one legitimate way to get a
/// synthetic body to resleeve into, not the ordinary (optionally free)
/// organic clone path.
#define IPC_BODY_CREDIT_COST 5000
/// Stored-matter cost of the same print -- a large fraction of the
/// fabricator's default max_stored_matter (500), so affording one takes a
/// heavily-fed printer on top of the credit charge.
#define IPC_BODY_MATTER_COST 400

/// Fraction of a full training bar (GLOB.config.skill_train_progress_needed)
/// a teacher's OWN progress in a skill costs them per successful Teach
/// Skills lesson (skill_verbs.dm) -- a FIXED amount subtracted each time,
/// not a percentage of their current value (that would approach but never
/// reach zero). Keeps teaching from being an infinite, free action -- a
/// teacher has to keep practicing (or being taught themselves) to keep
/// teaching indefinitely, the same as anyone else avoiding decay.
#define SKILL_TEACH_COST_FRACTION 0.5

// If defined, the server launches the Discord status bot
// (scripts/discord_status_bot.py) on startup and kills it when the server
// actually closes -- see discordStatusBotStart()/Stop() (persistence.dm).
// Requires config/discord_status_bot.json (a bot token), Python with
// discord.py installed, AND a TGS security level of Trusted, since this is a
// raw OS shell-out that BYOND refuses under Safe/Ultrasafe. All three are
// checked at runtime; a missing one skips the launch with a logged reason
// rather than failing the round.
//
// Off by default -- it spawns an OS process that outlives the call, so opting
// in should be deliberate. Leave undefined to keep starting the bot by hand.
#define DISCORD_STATUS_BOT_AUTOSTART

// If defined, faction raiding is SUSPENDED whenever no staff are online and
// restored when one returns -- raidingUpdateForStaffPresence()
// (persistence_factions.dm), driven off the GLOB.staff transitions in
// client_procs.dm and holder2.dm. Two config.txt settings tune it:
// RAIDING_STAFF_RIGHTS (who counts -- any/mod/admin) and
// RAIDING_STAFF_MINIMUM (how many of those are needed).
//
// Suspension is deliberately LIVE-ONLY: it never writes
// ss13_faction_raiding_toggle, so staff's own setting survives an unattended
// stretch and is what gets restored. Raiding turned off on purpose therefore
// stays off when an admin logs back in, rather than being silently re-enabled.
//
// Off by default -- it changes live gameplay behaviour with no admin action,
// so opting in should be deliberate.
#define AUTO_SUSPEND_RAIDING_WHEN_UNSTAFFED

// If defined (default), frontier.dm spawns extra guaranteed "lone asteroid"
// away sites (bonus_away_site_counts, map.dm) on top of the normal weighted
// budget draw -- "lone asteroid" is actually two independent templates
// sharing that display name (cursed, abandoned_bunker), each with its own
// tunable count below. Doesn't come out of away_site_budget, so no other
// away-site type is affected. Independent of FRONTIER_BONUS_PHORON_DEPOSITS
// below -- either can be toggled without the other. Comment out to rely
// purely on the normal budget lottery for these two templates, same as any
// other map.
#define FRONTIER_BONUS_LONE_ASTEROIDS
/// Extra "cursed" template instances spawned while
/// FRONTIER_BONUS_LONE_ASTEROIDS is defined.
#define FRONTIER_BONUS_CURSED_COUNT 1
/// Extra "abandoned_bunker" template instances (the OTHER template sharing
/// the "lone asteroid" display name) spawned while
/// FRONTIER_BONUS_LONE_ASTEROIDS is defined.
#define FRONTIER_BONUS_ABANDONED_BUNKER_COUNT 1

// If defined (default), frontier.dm spawns extra guaranteed "phoron
// deposit" away sites the same way -- independent of
// FRONTIER_BONUS_LONE_ASTEROIDS above. Comment out to rely purely on the
// normal budget lottery for this site type.
#define FRONTIER_BONUS_PHORON_DEPOSITS
/// Extra "deposit" template instances spawned while
/// FRONTIER_BONUS_PHORON_DEPOSITS is defined.
#define FRONTIER_BONUS_DEPOSIT_COUNT 2

// If defined, faction-tagged equipment can only be WORN by people employed by
// that faction (can_use_faction_equipment(), persistence_factions.dm) -- gated
// in mob_can_equip() (items.dm) so every equip route is covered at once.
// Untagged and "public" gear is never affected, and carrying/storing/
// confiscating tagged gear stays unrestricted either way: only wearing is.
// Comment out to let anyone wear anything, as before this existed.
//#define FACTION_EQUIPMENT_WEAR_LOCK

// If defined, two factions can become allied via a Faction Management
// propose/accept handshake -- either side can break it anytime. Allied
// factions can access each other's station under the faction raiding gate,
// their hostile NPCs treat each other as friendly, and their tagged turrets
// don't fire on each other. Off -- no faction is ever allied
// with another.
#define FACTION_ALLIANCES

// If defined, every airlock plays a fixed custom open/close sound pair
// (sound/machines/airlock/cargobayopen.ogg and cargobayclose.ogg) instead of
// its own subtype's normal open_sound_powered/close_sound_powered -- the
// forced/unpowered open sound is unaffected. Off by default -- leave
// undefined to keep each airlock subtype's own sound flavor.
#define CUSTOM_AIRLOCK_SOUNDS

// If defined, clicking a button on a PDA/modular computer/laptop's TGUI
// plays a random one of 6 short click sounds, audible to anyone standing
// nearby (playsound()), throttled to once per 4.5 seconds per device so
// rapid clicking doesn't spam it. Off -- no click sound.
#define PADD_BUTTON_PRESS_SOUNDS

// Font choices selectable for GOONCHAT_CUSTOM_FONT below -- each one's font
// file lives under browserassets/fonts/, and browserOutput.css already
// declares an @font-face for every option here plus lists them all in the
// chat body's font stack, so switching which one is picked below is the
// only step needed: the others simply never get shipped and are skipped by
// the browser's own font-fallback. Add a new option by dropping its file in
// browserassets/fonts/, giving it a new constant here, and adding a
// matching #if branch in asset_cache.dm/browserOutput.dm (ship the file)
// and an @font-face + font-stack entry in browserOutput.css.
#define GOONCHAT_FONT_NONE 0
#define GOONCHAT_FONT_INDUSTRIA_SOLID 1
#define GOONCHAT_FONT_DEX_GOTHIC 2
#define GOONCHAT_FONT_HANDEL_GOTHIC 3

// Which of the GOONCHAT_FONT_* choices above the goonchat browser output
// window (browserOutput.dm, asset_cache.dm) actually ships to the client
// and uses for its body font-family (browserOutput.css). Set to 0
// (GOONCHAT_FONT_NONE) to ship no custom font at all -- falls back to Roboto
// Condensed.
//
// Deliberately the literal number rather than the GOONCHAT_FONT_* constant it
// corresponds to. The #if comparisons that read this (asset_cache.dm:8 and
// :37, browserOutput.dm:53) cannot resolve a macro whose body is itself
// another macro name -- DM's preprocessor stops after one expansion there and
// fails with "unexpected token". Keep this a bare number matching one of the
// constants above.
#define GOONCHAT_CUSTOM_FONT 1 // GOONCHAT_FONT_INDUSTRIA_SOLID

/// Base chat text size, in px, for the goonchat browser output window.
/// browserOutput.css itself has no font-size on body -- assert_chat_html()
/// (browserOutput.dm) injects a "body{font-size:...}" <style> tag into the
/// chat HTML right before </head> at browse() time, using this value, so
/// changing it needs no CSS edit. Bumped above the original 13px default
/// since GOONCHAT_CUSTOM_FONT's display faces read smaller/tighter than
/// Roboto Condensed at the same pixel size.
#define GOONCHAT_FONT_SIZE 21

// ============================================================
// ENGINE TARGET: BYOND or OpenDream
// ============================================================
// Which engine a build runs on is decided by the compiler, not by a define
// set here: OpenDream's DMCompiler predefines OPENDREAM, BYOND's DreamMaker
// never does. Every engine-specific line in the codebase hangs off that one
// macro -- `#ifdef OPENDREAM` for the OpenDream branch, `#ifndef OPENDREAM`
// for the BYOND one -- so the same tree compiles for both engines
// (scripts/opendream/dual-compile.ps1 checks exactly that; docs/OPENDREAM.md has the
// rules, the accepted warnings and the test flow).
//
// Do NOT uncomment this for a BYOND build: DreamMaker would compile the
// OpenDream branches (the 64-bit rust_g64.dll lookup, the regex Find/Replace
// aliases, the stubbed BYOND-native MySQL client, ...) against an engine that
// has none of that. It is listed here, like the other build toggles, so the
// switch is discoverable and so the OpenDream paths can be deliberately
// lint-compiled with DreamMaker when someone needs to.
// #define OPENDREAM

// A plain OpenDream compile is a real, runnable server build. The extra
// coverage defines code/__linters.dm adds for the CI lint compile (TESTING,
// UNIT_TEST, DEBUG, ...) only switch on when CIBUILDING is passed as well,
// which the lint job and the unit-test runs do. UNIT_TEST on its own would
// boot the server into the unit-test harness instead of the game.
#if defined(OPENDREAM) && defined(UNIT_TEST) && !defined(CIBUILDING)
	#error OpenDream build has UNIT_TEST defined without CIBUILDING: it would start the unit-test harness, not the game. Pass --define=CIBUILDING for a lint/test compile, or drop UNIT_TEST.
#endif

// ============================================================
// END FRONTIER STATION -- everything below this line is unmodified
// upstream Aurora.3 build tooling (PRELOAD_RSC, TESTING/UNIT_TEST/
// CIBUILDING/CBT setup). Add new fork-specific defines above this point,
// inside the FRONTIER STATION block -- not below it.
// ============================================================

// We want to use external resources. Kthx.
#define PRELOAD_RSC 0

#ifndef PRELOAD_RSC				//set to:
	#define PRELOAD_RSC 2		//  0 to allow using external resources or on-demand behaviour;
#endif							//  1 to use the default behaviour;
								//  2 for preloading absolutely everything;


//Since we do not currently use some of the flags that TG uses, we have to perform a bit of an adaptation
#if defined(UNIT_TEST) && !defined(OPENDREAM) && !defined(SPACEMAN_DMM)
	#define CIBUILDING
	#define TESTING
#endif //UNIT_TEST


/*
	Manual runs area, uncomment the appropriate defines depending on what you want to do
*/

// !!! For manual use only, remember to recomment before PRing !!!
// #define TESTING // Creates debug feedback messages and enables many optional testing procs/checks
// #define UNIT_TEST
// #define MANUAL_UNIT_TEST

#if defined(MANUAL_UNIT_TEST) && !defined(SPACEMAN_DMM) && !defined(OPENDREAM)
	#warn Manual unit test is defined, remember to recomment it before PRing!
#endif // MANUAL_UNIT_TEST

#ifdef TESTING
	///Used to find the sources of harddels, quite laggy, don't be surpised if it freezes your client for a good while
	// #define REFERENCE_TRACKING
	#ifdef REFERENCE_TRACKING

		//Run a lookup on things hard deleting by default.
		#define GC_FAILURE_HARD_LOOKUP

		#ifdef GC_FAILURE_HARD_LOOKUP
			///Don't stop when searching, go till you're totally done
			#define FIND_REF_NO_CHECK_TICK
		#endif //GC_FAILURE_HARD_LOOKUP

	#endif //REFERENCE_TRACKING

#endif //TESTING



//Additional code for the above flags.
//A warning on compile is treated as an error in the CI, therefore unlike TG we must avoid the warn if it's running in the CI
#if defined(TESTING) && !defined(CIBUILDING) && !defined(OPENDREAM) && !defined(SPACEMAN_DMM)
	#warn compiling in TESTING mode. testing() debug messages will be visible.
#endif //TESTING

//CIBUILDING requires UNIT_TEST to be defined, if it isn't, define it here
#if defined(CIBUILDING) && !defined(UNIT_TEST)
	#define UNIT_TEST
#endif //CIBUILDING


//Enable various trackings and debugs if we're running the unit tests
#if defined(UNIT_TEST) && !defined(OPENDREAM) && !defined(SPACEMAN_DMM)

	//Hard del testing defines, if you leave a reference, it will search for it
	#define REFERENCE_TRACKING
	#define REFERENCE_TRACKING_DEBUG
	#define FIND_REF_NO_CHECK_TICK
	#define GC_FAILURE_HARD_LOOKUP

	//Ensures all early assets can actually load early
	#define DO_NOT_DEFER_ASSETS

	//Test at full capacity, the extra cost doesn't matter
	#define TIMER_DEBUG

	//If you really are lost with atmos issues
	// #define ZASDBG

	#define SQL_PREF_DEBUG
#endif //UNIT_TEST

#ifdef TGS
	// TGS performs its own build of dm.exe, but includes a prepended TGS define.
	#define CBT
#endif //TGS


//Poor man's code to try to catch people that are running the codebase without compiling tgui, aka in an unsupported way
//Basically, this tells you to use a supported compilation as defined in the repo's README
#if !defined(CBT) && !defined(SPACEMAN_DMM) && !defined(OPENDREAM) && !defined(CIBUILDING)
	#warn Building with Dream Maker is no longer supported and will result in errors.
	#warn In order to build, run BUILD.bat in the root directory.
	#warn Consider switching to VSCode editor instead, where you can press Ctrl+Shift+B to build.
	#error Not compiling in a supported environment! Use Visual Studio Code or BUILD.bat!
#endif
