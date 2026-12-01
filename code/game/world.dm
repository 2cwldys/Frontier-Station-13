/*
	The initialization of the game happens roughly like this:

	1. All global variables are initialized (including the global_init instance).
	2. The map is initialized, and map objects are created.
	3. world/New() runs, creating & starting the master controller.
	4. The master controller initializes the rest of the game.

*/
GLOBAL_DATUM_INIT(init, /datum/global_init, new)
GLOBAL_DATUM(config, /datum/configuration)
GLOBAL_VAR(motd)
GLOBAL_PROTECT(config)

/**
 * THIS !!!SINGLE!!! PROC IS WHERE ANY FORM OF INIITIALIZATION THAT CAN'T BE PERFORMED IN SUBSYSTEMS OR WORLD/NEW IS DONE
 * NOWHERE THE FUCK ELSE
 * I DON'T CARE HOW MANY LAYERS OF DEBUG/PROFILE/TRACE WE HAVE, YOU JUST HAVE TO DEAL WITH THIS PROC EXISTING
 * I'M NOT EVEN GOING TO TELL YOU WHERE IT'S CALLED FROM BECAUSE I'M DECLARING THAT FORBIDDEN KNOWLEDGE
 * SO HELP ME GOD IF I FIND ABSTRACTION LAYERS OVER THIS!
 */
/world/proc/Genesis(tracy_initialized = FALSE)
	RETURN_TYPE(/datum/controller/master)

#ifdef USE_BYOND_TRACY
#warn USE_BYOND_TRACY is enabled
	if(!tracy_initialized)
		init_byond_tracy()
		Genesis(tracy_initialized = TRUE)
		return
#endif

	// Init the debugger first so we can debug Master
	init_debugger()

	// THAT'S IT, WE'RE DONE, THE. FUCKING. END.
	Master = new

/*
	Pre-map initialization stuff should go here.
*/
/datum/global_init/New()
	generate_gameid()

	load_configuration()

	qdel(src) //we're done
	GLOB.init = null

/datum/global_init/Destroy()
	..()
	return 3	// QDEL_HINT_HARDDEL ain't defined here, so magic number it is.

/proc/generate_gameid()
	if(GLOB.round_id != null)
		return
	GLOB.round_id = ""

	var/list/c = list("a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z", "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0")
	var/l = c.len

	var/t = world.timeofday
	for(var/_ = 1 to 4)
		GLOB.round_id = "[c[(t % l) + 1]][GLOB.round_id]"
		t = round(t / l)
	GLOB.round_id = "-[GLOB.round_id]"
	t = round(world.realtime / (10 * 60 * 60 * 24))
	for(var/_ = 1 to 3)
		GLOB.round_id = "[c[(t % l) + 1]][GLOB.round_id]"
		t = round(t / l)

/// Major-version floor for the SERVER's own BYOND install. Non-fatal -- this
/// only log_world()s a warning below. The client-side counterpart is the
/// build-level gate in client_procs.dm (MIN_CLIENT_BUILD), which is the one
/// that actually refuses connections.
#define RECOMMENDED_VERSION 516
/world/New()
	//logs
	GLOB.diary_date_string = time2text(world.realtime, "YYYY/MM/DD")
	GLOB.href_logfile = file("data/logs/[GLOB.diary_date_string] hrefs.htm")
	GLOB.diary = "data/logs/[GLOB.diary_date_string]_[GLOB.round_id].log"

	var/latest_changelog = file("html/changelogs/archive/" + time2text(world.timeofday, "YYYY-MM") + ".yml")
	GLOB.changelog_hash = fexists(latest_changelog) ? md5(latest_changelog) : 0 //for telling if the changelog has changed recently

	log_startup()
	load_motd()

	if(GLOB.config.logsettings["log_runtime"])
		GLOB.diary_runtime = file("data/logs/_runtime/[GLOB.diary_date_string]-runtime.log")

	if(byond_version < RECOMMENDED_VERSION)
		log_world("ERROR: Your server's byond version does not meet the recommended requirements for this server. Please update BYOND to [RECOMMENDED_VERSION].")

	TgsNew(new /datum/tgs_event_handler/impl, TGS_SECURITY_TRUSTED)

	GLOB.config.post_load()

	if(GLOB.config && GLOB.config.server_name != null && GLOB.config.server_suffix && world.port > 0)
		// dumb and hardcoded but I don't care~
		GLOB.config.server_name += " #[(world.port % 1000) / 100]"

	callHook("startup")

	. = ..()

#ifdef UNIT_TEST
	#if defined(MANUAL_UNIT_TEST)

	world.log << TEST_OUTPUT_GREEN("*** NOTICE *** Unit Tests Enabled.  This will destroy the world when testing is complete.")

	#else

	world.log << "::notice::Unit Tests Enabled.  This will destroy the world when testing is complete."

	#endif

	load_unit_test_changes()
#endif

	Master.Initialize(10, FALSE, TRUE)

#undef RECOMMENDED_VERSION

	return

GLOBAL_LIST_INIT(world_api_rate_limit, list())

/// Checks addr against SSfail2topic and returns a ready-to-return
/// json_encode()'d 429 response if it's currently rate limited, or null if
/// not -- callers should "return ." immediately when this returns non-null.
/// Factored out so /world/Topic() below can apply this at every point where
/// a request could still turn out to be garbage/unresolvable (which must
/// stay protected), while also skipping it entirely once a request resolves
/// to a specific command explicitly marked no_fail2topic (see api_command.dm)
/// -- e.g. get_serverstatus, meant for frequent, low-cost, unauthenticated
/// polling (Discord Rich Presence tools and similar), which would otherwise
/// trip fail2topic's abuse detection just from normal, legitimate use.
/proc/_topic_fail2topic_response(addr)
	if (SSfail2topic.IsRateLimited(addr))
		var/list/response = list("statuscode" = 429, "response" = "Rate limited.")
		return json_encode(response)
	return null

/world/Topic(T, addr, master, key)
	var/list/response[] = list()
	var/list/queryparams[]
	var/limited

	if (!SSfail2topic)
		response["statuscode"] = 500
		response["response"] = "Server not initialized."
		return json_encode(response)

	if (length(T) > 2000)
		response["statuscode"] = 413
		response["response"] = "Payload too large."
		return json_encode(response)

	try
		queryparams = json_decode(T)
	catch()
		queryparams = list()

	log_debug("API: Request Received - from:[addr], master:[master], key:[key]")
	log_topic(T, addr, master, key, queryparams)

	// TGS topic hook. Returns if successful, expects old-style serialization.
	var/tgs_topic_return = TgsTopic(T)

	if (tgs_topic_return)
		log_debug("API - TGS3 Request.")
		return tgs_topic_return
	else if (!queryparams.len)
		log_debug("API - Bad Request - Invalid/no JSON data sent.")
		limited = _topic_fail2topic_response(addr)
		if (limited)
			return limited
		response["statuscode"] = 400
		response["response"] = "Bad Request - Invalid/no JSON data sent."
		return json_encode(response)

	queryparams["addr"] = addr //Add the IP to the queryparams that are passed to the api functions
	var/query = queryparams["query"]
	var/auth = queryparams["auth"]

	if (isnull(query))
		log_debug("API - Bad Request - No query specified")
		limited = _topic_fail2topic_response(addr)
		if (limited)
			return limited
		response["statuscode"] = 400
		response["response"] = "Bad Request - No query specified"
		return json_encode(response)

	var/datum/topic_command/command = GLOB.topic_commands[query]

	//Check if that command exists
	if (isnull(command))
		log_debug("API: Unknown command called: [query]")
		limited = _topic_fail2topic_response(addr)
		if (limited)
			return limited
		response["statuscode"] = 501
		response["response"] = "Not Implemented"
		return json_encode(response)

	// Only known, explicitly-flagged-safe commands skip fail2topic -- every
	// other resolvable command still gets the same protection as before.
	if (!command.no_fail2topic)
		limited = _topic_fail2topic_response(addr)
		if (limited)
			return limited

	var/unauthed = command.check_auth(addr, auth)
	if (unauthed)
		if (unauthed == 3)
			log_debug("API: Request denied - Auth Service Unavailable")
			response["statuscode"] = 503
			response["response"] = "Auth Service Unavailable"
			return json_encode(response)
		else if (unauthed == 2)
			log_debug("API: Request denied - Throttled")
			response["statuscode"] = 429
			response["response"] = "Throttled"
			return json_encode(response)
		else
			log_debug("API: Request denied - Bad Auth")
			response["statuscode"] = 401
			response["response"] = "Bad Auth"
			return json_encode(response)

	log_debug("API: Auth valid")

	if(command.check_params_missing(queryparams))
		log_debug("API: Mising Params - Status: [command.statuscode] - Response: [command.response]")
		response["statuscode"] = command.statuscode
		response["response"] = command.response
		response["data"] = command.data
		return json_encode(response)
	else
		command.run_command(queryparams)
		log_debug("API: Command called: [query] - Status: [command.statuscode] - Response: [command.response]")
		response["statuscode"] = command.statuscode
		response["response"] = command.response
		response["data"] = command.data
		return json_encode(response)

/proc/reboot_world()
	world.Reboot()

/world/Reboot(reason, hard_reset = FALSE)
	// Captured before either branch below can override hard_reset, which
	// they do for a NARROWER reason than what GLOB.world_shutdown_is_hard
	// (read a few lines down) actually needs to know.
	//
	// The override two lines down forces hard_reset FALSE whenever TGS
	// isn't available, because an OS-level restart is unsafe with nothing
	// present to relaunch the process -- that's a real, correct safety
	// call, and it MUST keep controlling whether TgsEndProcess() actually
	// runs below. But it has nothing to do with whether THIS shutdown is
	// the caller's genuine, intentional one, which is the only thing
	// world_shutdown_is_hard needs to answer. Feeding it the post-override
	// value made it FALSE on every single shutdown on any non-TGS server --
	// soft reboot or a deliberately requested one -- which silently skipped
	// SSpersistence.Shutdown()'s Discord bot stop every time, forever, on
	// exactly this kind of deployment.
	var/requested_hard_shutdown = hard_reset
	if (!hard_reset && world.TgsAvailable())
		switch (GLOB.config.rounds_until_hard_restart)
			if (-1)
				hard_reset = FALSE
			if (0)
				hard_reset = TRUE
			else
				if (SSpersistent_configuration.rounds_since_hard_restart >= GLOB.config.rounds_until_hard_restart)
					hard_reset = TRUE
					SSpersistent_configuration.rounds_since_hard_restart = 0
				else
					hard_reset = FALSE
					SSpersistent_configuration.rounds_since_hard_restart++
	else if (!world.TgsAvailable() && hard_reset)
		hard_reset = FALSE

	SSpersistent_configuration.save_to_file("data/persistent_config.json")
	// Master.Shutdown() runs on EVERY reboot, soft or hard, so a subsystem's
	// Shutdown() cannot tell "the round is restarting" from "this process is
	// going away" on its own. Reboot() already knows, so hand it over -- see
	// SSpersistence.Shutdown()'s Discord bot stop, which must not fire on a
	// soft reboot that the world is about to come straight back from.
	GLOB.world_shutdown_is_hard = requested_hard_shutdown
	Master.Shutdown()

	for(var/thing in GLOB.clients)
		if(!thing)
			continue
		var/client/C = thing
		C?.tgui_panel?.send_roundrestart()
		if(GLOB.config.server) //if you set a server location in config.txt, it sends you there instead of trying to reconnect to the same world address. -- NeoFite
			C << link("byond://[GLOB.config.server]")

	world.TgsReboot()

	if (hard_reset)
		log_misc("World hard rebooted at [time_stamp()].")
		shutdown_logging()
		world.TgsEndProcess()

	log_misc("World soft rebooted at [time_stamp()].")
	shutdown_logging()
	..(reason)

/proc/load_configuration()
	GLOB.config = new()
	GLOB.config.load("config/config.txt")
	GLOB.config.load("config/game_options.txt","game_options")

	if (GLOB.config.age_restrictions_from_file)
		GLOB.config.load("config/age_restrictions.txt", "age_restrictions")

/world/proc/update_status()
	SHOULD_NOT_SLEEP(TRUE)

	var/server_display_name = (GLOB.config && GLOB.config.server_name) ? GLOB.config.server_name : station_name()

	var/list/s = list()
	s += "<b>[server_display_name]</b>"
	if (GLOB.config && GLOB.config.hub_tagline)
		s += "<br>[GLOB.config.hub_tagline]"

	var/saving = SSpersistence && SSpersistence.save_in_progress

	var/whitelist_status = GLOB.persistence_join_whitelist_enabled ? "WHITELIST ENABLED" : "WHITELIST DISABLED"
	var/raiding_status = GLOB.faction_raiding_enabled ? "RAIDING ENABLED" : "RAIDING DISABLED"
	var/gate_status = (GLOB.config && GLOB.config.enter_allowed) ? "GATE ENABLED" : "GATE DISABLED"

	s += "<br><b>[whitelist_status] | [raiding_status] | [gate_status]</b>"

	if (saving)
		s += "<br><b>SAVE IN PROGRESS</b>"
	else
		s += "<br>Factions: <b>[length(GLOB.persistence_faction_cache)]</b>"

	// Commented out, not deleted -- BYOND's hub already shows a live player
	// count natively per listing, and duplicating it here was pushing the
	// total status length past BYOND's truncation limit (it was cutting off
	// mid-tag, e.g. the closing </a> anchor wrapper showing up as a literal
	// "</" artifact). Re-enable only if there's headroom to spare.
	// var/n = 0
	// for (var/mob/M in GLOB.player_list)
	// 	if (M.client)
	// 		n++
	// s += "<br>Players: <b>[n]</b>"

	var/body = jointext(s, "")
	if (GLOB.config && GLOB.config.discord_invite_url)
		body = "<a href=\"[GLOB.config.discord_invite_url]\">[body]</a>"

	if (src.status != body)
		src.status = body

#define FAILED_DB_CONNECTION_CUTOFF 5

/hook/startup/proc/load_databases()
	if(!GLOB.config.sql_enabled)
		log_world("ERROR: Database Connection disabled. - Skipping Connection Establishment")
		return 1
	//Construct the database object from an init file.
	GLOB.dbcon = initialize_database_object("config/dbconfig.txt")

	if(!setup_database_connection(GLOB.dbcon))
		log_world("ERROR: Your server failed to establish a connection with the configured database.")
	else
		log_world("Database connection established.")
	return 1

/proc/initialize_database_object(var/filename)
	if (!filename)
		// The code is written in a manner that is spasses out whenever dbcon = null, so we just make a dummy DB object.
		return new/DBConnection()

	var/list/data = list("address", "port", "database", "login", "password")

	var/list/Lines = file2list(filename)

	if (!Lines)
		// Return dummy object for safety.
		return new/DBConnection()

	for (var/t in Lines)
		if (!t)
			continue

		t = trim(t)
		if (length(t) == 0)
			continue
		else if (copytext(t, 1, 2) == "#")
			continue

		var/pos = findtext(t, " ")
		var/name = null
		var/value = null

		name = lowertext(copytext(t, 1, pos))
		value = copytext(t, pos + 1)

		if (!name)
			continue

		if (name in data)
			data[name] = value
		else
			log_misc("Unknown setting while setting up database connection. Filename: '[filename]', value: '[value]'.")

#ifdef OPENDREAM
	// The same database copy as SSdbcore uses (FS13_DB_DATABASE, see GetDBConfig()), for the local database only.
	if(filename == "config/dbconfig.txt")
		var/od_database = world.GetConfig("env", "FS13_DB_DATABASE")
		if(od_database)
			data["database"] = od_database
#endif

	return new/DBConnection(data["address"], data["port"], data["database"], data["login"], data["password"])

/proc/setup_database_connection(var/DBConnection/con)
	if (!con)
		log_world("ERROR: No DBConnection object passed to setup_database_connection().")
		return 0

	if (con.failed_connections > FAILED_DB_CONNECTION_CUTOFF)	//If it failed to establish a connection more than 5 times in a row, don't bother attempting to conenct anymore.
		return 0

	con.Connect()
	. = con.IsConnected()
	if ( . )
		con.failed_connections = 0	//If this connection succeeded, reset the failed connections counter.
	else
		con.failed_connections++		//If it failed, increase the failed connections counter.
		con.last_fail = world.timeofday

#ifdef UNIT_TEST
		// UTs are presumed public. Change this to hide your shit.
		log_world("ERROR: Database connection failed with message:")
		log_world("ERROR: [con.ErrorMsg()]")
#else
		log_world("ERROR: [time2text(con.last_fail, "hh:mm:ss")]: Database connection failed (try #[con.failed_connections]/[FAILED_DB_CONNECTION_CUTOFF])")
		log_world("ERROR: [con.ErrorMsg()]")
#endif

	return .

//This proc ensures that the connection to the feedback database (global variable dbcon) is established
/proc/establish_db_connection(var/DBConnection/con)
	if (!GLOB.config.sql_enabled)
		return FALSE

	if (!con)
		log_sql("ERROR: No DBConnection object passed to establish_db_connection() proc.")
		return FALSE

	if (con.failed_connections > FAILED_DB_CONNECTION_CUTOFF)
		if(world.timeofday < con.last_fail + 100) // 10 seconds
			log_sql("ERROR: DB connection cutoff exceeded for a database object in establish_db_connection().")
			return FALSE

		con.failed_connections = 0

	if (!con.IsConnected())
		return setup_database_connection(con)
	else
		return TRUE

/world/proc/incrementMaxZ()
	maxz++

/world/proc/change_fps(new_value = 20)
	if(new_value <= 0)
		CRASH("change_fps() called with [new_value] new_value.")
	if(fps == new_value)
		return //No change required.

	fps = new_value
	on_tickrate_change()

/world/proc/change_tick_lag(new_value = 0.5)
	if(new_value <= 0)
		CRASH("change_tick_lag() called with [new_value] new_value.")
	if(tick_lag == new_value)
		return //No change required.

	tick_lag = new_value
	on_tickrate_change()

/world/proc/on_tickrate_change()
	SStimer?.reset_buckets()


/world/proc/init_byond_tracy()
	var/library

	switch (system_type)
		if (MS_WINDOWS)
			library = "prof.dll"
		if (UNIX)
			library = "libprof.so"
		else
			CRASH("Unsupported platform: [system_type]")

	var/init_result = call_ext(library, "init")("block")
	if (init_result != "0")
		CRASH("Error initializing byond-tracy: [init_result]")

/world/proc/init_debugger()
	var/dll = GetConfig("env", "AUXTOOLS_DEBUG_DLL")
	if (dll)
		call_ext(dll, "auxtools_init")()
		enable_debugging()

/world/proc/load_motd()
	GLOB.motd = file2text("config/motd.txt")

#undef FAILED_DB_CONNECTION_CUTOFF
