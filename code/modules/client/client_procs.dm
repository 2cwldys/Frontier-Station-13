GLOBAL_LIST_INIT(localhost_addresses, list(
	"127.0.0.1" = TRUE,
	"::1" = TRUE
))

/// Gates the "Connected:"/"Disconnected:" admin log lines below (InitClient()/
/// Destroy()) -- runtime-only, not config-file-backed, flipped via the
/// "Toggle Connection Logging" admin verb (admin_verbs.dm). Starts TRUE.
GLOBAL_VAR_INIT(log_player_connections, TRUE)

	////////////
	//SECURITY//
	////////////
#define UPLOAD_LIMIT		10485760	//Restricts client uploads to the server to 10MB //Boosted this thing. What's the worst that can happen?
#define MIN_CLIENT_VERSION	0		//Just an ambiguously low version for now, I don't want to suddenly stop people playing.
									//I would just like the code ready should it ever need to be used.
	/*
	When somebody clicks a link in game, this Topic is called first.
	It does the stuff in this proc and  then is redirected to the Topic() proc for the src=[0xWhatever]
	(if specified in the link). ie locate(hsrc).Topic()

	Such links can be spoofed.

	Because of this certain things MUST be considered whenever adding a Topic() for something:
		- Can it be fed harmful values which could cause runtimes?
		- Is the Topic call an admin-only thing?
		- If so, does it have checks to see if the person who called it (usr.client) is an admin?
		- Are the processes being called by Topic() particularly laggy?
		- If so, is there any protection against somebody spam-clicking a link?
	If you have any  questions about this stuff feel free to ask. ~Carn
	*/

//the undocumented 4th argument is for ?[0x\ref] style topic links. hsrc is set to the reference and anything after the ] gets put into hsrc_command
/client/Topic(href, href_list, hsrc, hsrc_command)
	if(!usr || usr != mob)	//stops us calling Topic for somebody else's client. Also helps prevent usr=null
		return

	// Route goonchat Topic callbacks to chatOutput datum
	if(GLOB.config.goonchat && chatOutput && href_list["_src_"] == "\ref[chatOutput]")
		return chatOutput.Topic(href, href_list)

	// asset_cache
	var/asset_cache_job
	if(href_list["asset_cache_confirm_arrival"])
		//to_chat(src, "ASSET JOB [href_list["asset_cache_confirm_arrival"]] ARRIVED.")
		//because we skip the limiter, we have to make sure this is a valid arrival and not somebody tricking us
		//	into letting append to a list without limit.
		asset_cache_job = asset_cache_confirm_arrival(href_list["asset_cache_confirm_arrival"])
		if(!asset_cache_job)
			return

	//byond bug ID:2256651
	if (asset_cache_job && (asset_cache_job in completed_asset_jobs))
		to_chat(src, SPAN_DANGER("An error has been detected in how your client is receiving resources. Attempting to correct.... (If you keep seeing these messages you might want to close byond and reconnect)"))
		src << browse("...", "window=asset_cache_browser")
		return

	if (href_list["asset_cache_preload_data"])
		asset_cache_preload_data(href_list["asset_cache_preload_data"])
		return

	if(!authed)
		if(href_list["authaction"] in list("guest", "forums")) // Protection
			..()
		return

	// Tgui Topic middleware
	if(tgui_Topic(href_list))
		return

	if(href_list["reload_tguipanel"])
		nuke_chat()
	if(href_list["reload_statbrowser"])
		stat_panel.reinitialize()
	if(href_list["hide_stat_cover"])
		hide_stat_cover()
		mob?.playsound_local(null, 'sound/machines/terminal/terminal_button01.ogg', 35)
	if(href_list["statcover_jitter"])
		// The cover's JS keeps jittering (and pinging) while the window is
		// hidden -- only voice the jitter when the art is actually on screen.
		if(statcover_visible)
			mob?.playsound_local(null, 'sound/effects/jitter.ogg', 50)

	if (href_list["EMERG"] && href_list["EMERG"] == "action")
		if (!info_sent)
			handle_connection_info(src, href_list["data"])
			info_sent = 1

		return

	//search the href for script injection
	if( findtext(href,"<script",1,0) )
		log_world("ERROR: Attempted use of scripts within a topic call, by [src]")
		message_admins("Attempted use of scripts within a topic call, by [src]")
		//del(usr)
		return

	//Admin PM
	if(href_list["priv_msg"])
		var/client/C = locate(href_list["priv_msg"])
		var/datum/ticket/ticket = locate(href_list["ticket"])

		if (!isnull(ticket) && !istype(ticket))
			return

		if(ismob(C)) 		//Old stuff can feed-in mobs instead of clients
			var/mob/M = C
			C = M.client

		cmd_admin_pm(C, null, ticket)
		return

	if(href_list["close_ticket"])
		var/datum/ticket/ticket = locate(href_list["close_ticket"])

		if(!istype(ticket))
			return

		ticket.close(src)

	if(href_list["discord_msg"])
		if(!holder && received_discord_pm < world.time - 6000) //Worse they can do is spam IRC for 10 minutes
			to_chat(usr, SPAN_WARNING("You are no longer able to use this, it's been more then 10 minutes since an admin on Discord has responded to you"))
			return
		if(mute_discord)
			to_chat(usr, "<span class='warning'You cannot use this as your client has been muted from sending messages to the admins on Discord</span>")
			return
		cmd_admin_discord_pm(href_list["discord_msg"])
		return

	//Logs all hrefs
	if(GLOB.config && GLOB.config.logsettings["log_hrefs"] && GLOB.href_logfile)
		WRITE_LOG(GLOB.config.logfiles["world_href_log"], "<small>[time2text(world.timeofday,"hh:mm")] [src] (usr:[usr])</small> || [hsrc ? "[hsrc] " : ""][href]<br>")

	switch(href_list["_src_"])
		if("holder")	hsrc = holder
		if("usr")		hsrc = mob
		if("prefs")		return prefs.process_link(usr,href_list)
		if("vars")		return view_var_Topic(href,href_list,hsrc)

	switch(href_list["action"])
		if("openLink")
			send_link(src, href_list["link"])

	if(href_list["warnacknowledge"])
		var/queryid = text2num(href_list["warnacknowledge"])
		warnings_acknowledge(queryid)

	if(href_list["notifacknowledge"])
		var/queryid = text2num(href_list["notifacknowledge"])
		notifications_acknowledge(queryid)

	if(href_list["warnview"])
		warnings_check()

	if(href_list["linkingrequest"])
		if (!GLOB.config.webint_url)
			return

		if (!href_list["linkingaction"])
			return

		var/request_id = text2num(href_list["linkingrequest"])

		if (!SSdbcore.Connect())
			to_chat(src, SPAN_WARNING("Action failed! Database link could not be established!"))
			return


		var/datum/db_query/check_query = SSdbcore.NewQuery("SELECT player_ckey, status FROM ss13_player_linking WHERE id = :id",list("id" = request_id))
		check_query.Execute()

		if (!check_query.NextRow())
			to_chat(src, SPAN_WARNING("No request found!"))
			return

		if (ckey(check_query.item[1]) != ckey || check_query.item[2] != "new")
			to_chat(src, SPAN_WARNING("Request authentication failed!"))
			return

		qdel(check_query)

		var/query_contents = ""
		var/list/query_details = list("new_status", "id")
		var/feedback_message = ""
		switch (href_list["linkingaction"])
			if ("accept")
				query_contents = "UPDATE ss13_player_linking SET status = :new_status, updated_at = NOW() WHERE id = :id"
				query_details["new_status"] = "confirmed"
				query_details["id"] = request_id

				feedback_message = SPAN_DANGER("<b>Account successfully linked!</b>")
			if ("deny")
				query_contents = "UPDATE ss13_player_linking SET status = :new_status, deleted_at = NOW() WHERE id = :id"
				query_details["new_status"] = "rejected"
				query_details["id"] = request_id

				feedback_message = SPAN_WARNING("<b>Link request rejected!</b>")
			else
				to_chat(src, SPAN_WARNING("Invalid command sent."))
				return

		var/datum/db_query/update_query = SSdbcore.NewQuery(query_contents,query_details)
		update_query.Execute()
		qdel(update_query)

		if (href_list["linkingaction"] == "accept" && alert("To complete the process, you have to visit the website. Do you want to do so now?",,"Yes","No") == "Yes")
			process_webint_link("interface/user/link")

		to_chat(src, feedback_message)
		check_linking_requests()
		return

	if (href_list["routeWebInt"])
		process_webint_link(href_list["routeWebInt"], href_list["routeAttributes"])

		return

	// JSlink switch.
	if (href_list["JSlink"])
		switch (href_list["JSlink"])
			// Warnings panel for each user.
			if ("warnings")
				src.warnings_check()

			// Linking request handling.
			if ("linking")
				src.check_linking_requests()

			// Notification dismissal from the server greeting.
			if ("dismiss")
				if (href_list["notification"])
					var/datum/client_notification/a = locate(href_list["notification"])
					if (!QDELETED(a))
						a.dismiss()

			// Forum link from various panels.
			if ("github")
				if (!GLOB.config.githuburl)
					to_chat(src, SPAN_DANGER("GitHub URL not set in the config. Unable to open the site."))
				else if (alert("This will open the GitHub page in your browser. Are you sure?",, "Yes", "No") == "Yes")
					if (href_list["pr"])
						var/pr_link = "[GLOB.config.githuburl]pull/[href_list["pr"]]"
						send_link(src, pr_link)
					else
						send_link(src, GLOB.config.githuburl)

			// Forum link from various panels.
			if ("forums")
				src.forum()

			// Wiki link from various panels.
			if ("wiki")
				src.wiki(sub_page = (href_list["wiki_page"] || null))

			// Web interface href link from various panels.
			if ("webint")
				src.open_webint()

		return

	if (href_list["view_jobban"])
		var/reason = jobban_isbanned(ckey, href_list["view_jobban"])
		if (!reason)
			to_chat(src, SPAN_NOTICE("You do not appear jobbanned from this job. If you are still stopped from entering the role however, please adminhelp."))
			return

		var/data = "<center>Jobbanned from: <b>[href_list["view_jobban"]]</b><br>"
		data += "Reason:<br>"
		data += reason
		data += "</center>"

		show_browser(src, data, "window=jobban_reason;size=400x300")
		return

	if (hsrc)
		var/datum/real_src = hsrc
		if(QDELETED(real_src))
			return

	//fun fact: Topic() acts like a verb and is executed at the end of the tick like other verbs. So we have to queue it if the server is
	//overloaded
	if(hsrc && hsrc != holder && DEFAULT_TRY_QUEUE_VERB(VERB_CALLBACK(src, PROC_REF(_Topic), hsrc, href, href_list)))
		return
	..()	//redirect to hsrc.Topic()

// Dynamic view resize — makes client.view match the full map window size (Serenity port)
// This allows Serenity's coordinate system (-2/-1/0 for left panel, EAST+1 for right) to work
/client/verb/OnResize()
	set hidden = 1
	refit_dynamic_view()

/// Set by Sector View's look()/_start_viewing() right before overriding
/// client.view -- restored directly on the way out instead of trusting
/// refit_dynamic_view()'s live winget() recompute, which is only reliable
/// when genuinely triggered by a window resize event (this proc's other
/// caller, OnResize() above), not the Sector View close transition.
/client/var/saved_dynamic_view = null

/// Recomputes the dynamic letterbox view string from the current map window
/// size and re-fits the fullscreen overlays (gameui border included) to it.
/// Split out of OnResize() so code that temporarily overrides client.view
/// (e.g. the overmap Sector Map View's look()/unlook(), ship.dm) can restore
/// the real dynamic view instead of hard-setting a stale flat value.
/client/proc/refit_dynamic_view()
	if(saved_dynamic_view)
		// Sector View has view/eye overridden right now (see saved_dynamic_view
		// above) -- a resize event firing mid-session (e.g. the "Fit Viewport"
		// verb) must not fight that cache-and-restore contract by recomputing
		// and overwriting view out from under it.
		return
	var/divisor = text2num(winget(src, "mapwindow.map", "icon-size")) || world.icon_size
	var/winsize_string = winget(src, "mapwindow.map", "size")
	if(!winsize_string || !length(winsize_string))
		// winget() can come back empty right after a fullscreen/border
		// toggle, before the skin has finished re-laying-out -- never leave
		// view stuck at whatever it was before (e.g. an expanded sector
		// view). Same guaranteed-safe fallback vanilla unlook() used before
		// this proc existed.
		view = world.view
		return
	var/map_px_x = text2num(winsize_string)
	var/map_px_y = text2num(copytext(winsize_string, findtext(winsize_string, "x") + 1, 0))
	// Leave 3 tiles of letterbox on each side for the HUD panels (left gear, right status/doll)
	// Left/right: subtract 6 tiles total; top/bottom: subtract 2 tiles total
	var/new_x = round((map_px_x - 6 * divisor) / divisor)
	var/new_y = round((map_px_y - 2 * divisor) / divisor)
	if(new_x > 5 && new_y > 5)
		view = "[new_x]x[new_y]"
	else
		// Same guaranteed-safe fallback -- don't leave view stuck if the
		// computed size doesn't clear the sanity floor.
		view = world.view
	// Reset eye perspective
	var/last_eye = eye
	eye = mob
	if(eye != last_eye)
		eye = last_eye
	if(mob)
		mob.reload_fullscreen()
		mob.apply_gameui_border()

// Hovertext — show blue glowing label on HUD element mouseover (Serenity port)
/client/MouseEntered(atom/a)
	if(mob && ishuman(mob) && a.mouse_opacity)
		var/mob/living/carbon/human/H = mob
		if(H.hovertext)
			H.hovertext.maptext = "<center><span style=\"color:#535AB2;font-weight:bold;text-shadow:0 0 15px #535AB2;font-family:'Bahnschrift',Constantia,sans-serif;\">[uppertext(a.name)]</span></center>"
	return ..()

/client/MouseExited(atom/a)
	if(mob && ishuman(mob))
		var/mob/living/carbon/human/H = mob
		if(H.hovertext)
			H.hovertext.maptext = ""
	return ..()

///dumb workaround because byond doesnt seem to recognize the Topic() typepath for /datum/proc/Topic() from the client Topic,
///so we cant queue it without this
/client/proc/_Topic(datum/hsrc, href, list/href_list)
	return hsrc.Topic(href, href_list)

/proc/client_by_ckey(ckey)
	return GLOB.directory[ckey]

/client/proc/automute_by_time(mute_type)
	if (!last_message_time)
		return FALSE

	if (GLOB.config.macro_trigger && (REALTIMEOFDAY - last_message_time) < GLOB.config.macro_trigger)
		spam_alert = min(spam_alert + 1, 4)
		LOG_DEBUG("SPAM_PROTECT: [src] tripped macro-trigger. Now at alert [spam_alert].")

		if (spam_alert > 3 && !(prefs.muted & mute_type))
			cmd_admin_mute(src.mob, mute_type, 1)
			to_chat(src, SPAN_DANGER("You have tripped the macro-trigger. An auto-mute was applied."))
			LOG_DEBUG("SPAM_PROTECT: [src] tripped macro-trigger, now muted.")
			return TRUE

	else
		spam_alert = max(0, spam_alert - 1)

	return FALSE

/client/proc/automute_by_duplicate(message, mute_type)
	if (!last_message)
		return FALSE

	if (last_message == message)
		last_message_count++
		LOG_DEBUG("SPAM_PROTECT: [src] tripped duplicate message filter. Last message count: [last_message_count]. Message: [message]")

		if(last_message_count >= SPAM_TRIGGER_AUTOMUTE)
			to_chat(src, SPAN_DANGER("You have exceeded the spam filter limit for identical messages. An auto-mute was applied."))
			cmd_admin_mute(mob, mute_type, 1)
			LOG_DEBUG("SPAM_PROTECT: [src] tripped duplicate message filter, now muted.")
			last_message_count = 0
			return TRUE
		else if(last_message_count >= SPAM_TRIGGER_WARNING)
			to_chat(src, SPAN_DANGER("You are nearing the spam filter limit for identical messages."))
			LOG_DEBUG("SPAM_PROTECT: [src] tripped duplicate message filter, now warned.")
			return FALSE
	else
		last_message_count = 0

	return FALSE

/client/proc/handle_spam_prevention(message, mute_type)
	. = FALSE

	if (prefs.muted & mute_type)
		to_chat(src, SPAN_WARNING("You are muted and cannot send messages."))
		. = TRUE
	else if (GLOB.config.automute_on && !holder && length(message))
		. = . || automute_by_time(mute_type)

		. = . || automute_by_duplicate(message, mute_type)

	last_message_time = REALTIMEOFDAY
	last_message = message

//This stops files larger than UPLOAD_LIMIT being sent from client to server via input(), client.Import() etc.
/client/AllowUpload(filename, filelength)
	if(filelength > UPLOAD_LIMIT)
		to_chat(src, SPAN_WARNING("Error: AllowUpload(): File Upload too large. Upload Limit: [UPLOAD_LIMIT/1024]KiB."))
		return 0
/*	//Don't need this at the moment. But it's here if it's needed later.
	//Helps prevent multiple files being uploaded at once. Or right after eachother.
	var/time_to_wait = fileaccess_timer - world.time
	if(time_to_wait > 0)
		to_chat(src, SPAN_WARNING("Error: AllowUpload(): Spam prevention. Please wait [round(time_to_wait/10)] seconds."))
		return 0
	fileaccess_timer = world.time + FTPDELAY	*/
	return 1


	///////////
	//CONNECT//
	///////////
/client/New(TopicData)
	TopicData = null							//Prevent calls to client.Topic from connect

	// Create chatOutput immediately so all subsequent messages can be queued (mirrors Serenity)
	if(GLOB.config.goonchat)
		chatOutput = new /datum/chatOutput(src)

	if(!(connection in list("seeker", "web")))					//Invalid connection type.
		return null
	if(byond_version < MIN_CLIENT_VERSION)		//Out of date client.
		return null

#ifdef OPENDREAM
	// BYOND calls world/IsBanned() before a client exists and refuses a banned one itself; OpenDream
	// never calls it, so the check runs here: the same ckey, IP, computer ID, central and guest checks,
	// connection log and admin notices. Sticky bans live in BYOND's own ban store (the ..() in
	// IsBanned) and do not exist on OpenDream. client.computer_id on OpenDream is derived from the key.
	var/list/ban = world.IsBanned(key, address, computer_id)
	if(islist(ban))
		alert(src, "You are banned from this server.[ban["desc"]]", "Banned", "OK")
		del(src)
		return
#endif

	if(!(GLOB.config.guests_allowed || GLOB.config.external_auth) && IsGuestKey(key))
		alert(src,"This server doesn't allow guest accounts to play. Please go to http://www.byond.com/ and register for a key.","Guest","OK")
		del(src)
		return

	dir = NORTH

	GLOB.clients += src
	GLOB.directory[ckey] = src
	connection_time = world.time
	connection_realtime = world.realtime
	connection_timeofday = world.timeofday

	if (LAZYLEN(GLOB.config.client_blacklist_version))
		var/client_version = "[byond_version].[byond_build]"
		if (client_version in GLOB.config.client_blacklist_version)
			to_chat_immediate(src, SPAN_DANGER("<b>Your version of BYOND is explicitly blacklisted from joining this server!</b>"))
			to_chat_immediate(src, "Your current version: [client_version].")
			to_chat_immediate(src, "Visit http://www.byond.com/download/ to download a different version. Try looking for a newer one, or go one lower.")
			log_access("Failed Login: [key] [computer_id] [address] - Blacklisted BYOND version: [client_version].")
			del(src)
			return 0
	// Instantiate stat panel
	stat_panel = new(src, "statbrowser")
	stat_panel.subscribe(src, PROC_REF(on_stat_panel_message))
	// Instantiate tgui panel
	tgui_panel = new(src, "browseroutput")
	tgui_say = new(src, "tgui_say")

	// Forcibly enable hardware-accelerated graphics, as we need them for the lighting overlays.
	winset(src, null, "command=\".configure graphics-hwmode on\"")

	winset(src, "map", "style=\"[MAP_STYLESHEET]\"")

	winset(src, null, list("browser-options" = "+find,refresh"))

	if(IsGuestKey(key) && GLOB.config.external_auth)
		src.authed = FALSE
		var/mob/abstract/unauthed/m = new()
		m.client = src
		src.InitPrefs() //Init some default prefs
		m.LateLogin()
		return m
		//Do auth shit
	else
		. = ..()
		src.InitClient()
		src.InitPrefs()
		// Hidden client verb (preferences_toggles.dm) -- only granted when the
		// server has the feature on at all, same as masturbate() being added
		// to a human mob's verb list only when its own preference is set
		// (human/login.dm). Not conditioned on the preference itself: this
		// verb IS what sets that preference, so it should stay visible
		// whenever the server allows the feature, same as today -- just now
		// also hidden entirely when the server doesn't.
		if(GLOB.config.intimate_interactions_allowed)
			verbs += /client/verb/toggle_intimate_interactions
		src.InitUI()
		mob.LateLogin()

	send_resources()

	if(!winexists(src, "asset_cache_browser")) // The client is using a custom skin, tell them.
		to_chat_immediate(src, SPAN_WARNING("Unable to access asset cache browser, if you are using a custom skin file, please allow DS to download the updated version, if you are not, then make a bug report. This is not a critical issue but can cause issues with resource downloading, as it is impossible to know when extra resources arrived to you."))

	Master.UpdateTickRate()
	fully_created = TRUE

/client/proc/InitPrefs()
	SHOULD_NOT_SLEEP(TRUE)

	//preferences datum - also holds some persistant data for the client (because we may as well keep these datums to a minimum)
	prefs = GLOB.preferences_datums[ckey]
	if(!prefs)
		prefs = new /datum/preferences(src)
		GLOB.preferences_datums[ckey] = prefs

		prefs.gather_notifications(src)
	prefs.client = src					// Safety reasons here.
	prefs.last_ip = address				//these are gonna be used for banning
	prefs.last_id = computer_id			//these are gonna be used for banning
	if (byond_version >= 511 && prefs.clientfps)
		fps = prefs.clientfps

	if(prefs.toggles_secondary & FULLSCREEN_MODE)
		spawn(10) toggle_fullscreen()

	if(prefs.toggles_secondary & CLIENT_PREFERENCE_HIDE_MENU)
		addtimer(CALLBACK(src, VERB_REF(toggle_menu), 1 SECONDS))

/client/proc/InitUI()
	INVOKE_ASYNC(src, PROC_REF(acquire_dpi))

	// Always init tgui_panel — dark mode CSS, then goonchat swaps in its own pane via winset
	tgui_panel.initialize()

	if(GLOB.config.goonchat && chatOutput)
		chatOutput.start()
	tgui_say.initialize()

	// Initialize stat panel
	stat_panel.initialize(
		inline_html = file("html/statbrowser.html"),
		inline_js = file("html/statbrowser.js"),
		inline_css = file("html/statbrowser.css"),
	)
	addtimer(CALLBACK(src, PROC_REF(check_panel_loaded)), 30 SECONDS)
	show_stat_cover()

	// Window title: "Frontier Station 13 - Mapname"
	var/map_title = (SSatlas?.current_map?.full_name) ? SSatlas.current_map.full_name : "Unknown Sector"
	winset(src, "mainwindow", "title=\"Frontier Station 13 - [map_title]\"")

	// output_input_child's splitter is saved-params, so returning clients keep
	// whatever value was saved before the goonchat input bar was resized --
	// force it here so the larger bar applies to everyone, not just fresh installs.
	winset(src, "output_input_child", "splitter=94")


/client/proc/InitClient()
	SHOULD_NOT_SLEEP(TRUE)

	to_chat_immediate(src, SPAN_ALERT("If the title screen is black, resources are still downloading. Please be patient until the title screen appears."))

	// central_sql_enabled excluded deliberately -- once a server's admin
	// roster is centrally authoritative (load_admins_from_central_database(),
	// auth.dm), an instant local R_ALL grant for anyone on localhost would
	// bypass that entirely; a server's own host always has localhost access
	// to their own machine.
	var/local_connection = (GLOB.config.auto_local_admin && !GLOB.config.use_authentik_api && !GLOB.config.central_sql_enabled && (isnull(address) || GLOB.localhost_addresses[address]))
	// Automatic admin rights for people connecting locally.
	// Concept stolen from /tg/ with deepest gratitude.
	// And ported from Nebula with love.
	if(local_connection && !admin_datums[ckey])
		new /datum/admins("Local Host", R_ALL, ckey)

	//Admin Authorisation
	holder = admin_datums[ckey]
	if(holder)
		GLOB.staff += src
		holder.owner = src
#ifdef AUTO_SUSPEND_RAIDING_WHEN_UNSTAFFED
		// A staff member arriving is what un-suspends faction raiding --
		// raidingUpdateForStaffPresence(), persistence_factions.dm.
		//
		// addtimer, not INVOKE_ASYNC, and never inline. Two separate reasons:
		//
		//  * Inline would sleep inside /client/New() (that proc reaches
		//    to_chat()) and stall the login itself -- the same class of bug
		//    that froze the character-select menu until show_persistent_menu()
		//    was dispatched asynchronously.
		//  * INVOKE_ASYNC runs it on the very next tick, which is still too
		//    early: this client's chat output does not exist yet, so the
		//    announcement it triggers was silently dropped for the one admin
		//    who caused it -- they connect, raiding is restored, and they see
		//    nothing. A few seconds' delay is what actually gets it delivered.
		//
		// The disconnect path below stays on INVOKE_ASYNC: there is no client
		// left to deliver to, and delaying a suspension serves nothing.
		if(SSpersistence)
			addtimer(CALLBACK(SSpersistence, TYPE_PROC_REF(/datum/controller/subsystem/persistence, raidingUpdateForStaffPresence)), 5 SECONDS)
#endif

	log_client_to_db()

	if (byond_version < GLOB.config.client_error_version)
		to_chat_immediate(src, SPAN_DANGER("<b>Your version of BYOND is too old!</b>"))
		to_chat_immediate(src, GLOB.config.client_error_message)
		to_chat_immediate(src, "Your version: [byond_version].")
		to_chat_immediate(src, "Required version: [GLOB.config.client_error_version] or later.")
		to_chat_immediate(src, "Visit http://www.byond.com/download/ to get the latest version of BYOND.")
		if (holder)
			to_chat_immediate(src, "Admins get a free pass. However, <b>please</b> update your BYOND as soon as possible. Certain things may cause crashes if you play with your present version.")
		else
			log_access("Failed Login: [key] [computer_id] [address] - Outdated BYOND major version: [byond_version].")
			del(src)
			return 0

	// Build-level version gate, the security-relevant one. The check above
	// only ever sees byond_version -- the MAJOR (516) -- so it cannot express
	// "516.1687 or later", which is exactly what refusing a client build with
	// a known problem requires. byond_build is the separate build number.
	//
	// Resolution order: the admin-set database override wins when non-zero,
	// otherwise config.txt's MIN_CLIENT_BUILD, otherwise the gate is off. The
	// override exists because config is read once at startup and there is no
	// reload, so without it every change here would need a restart --
	// see persistence_client_build.dm.
	var/required_build = GLOB.min_client_build_override || GLOB.config.min_client_build
	// byond_build is unreported by some webclient sessions (connection ==
	// "web"). A missing build must read as "unknown", never as "ancient" --
	// otherwise enabling this gate silently locks out every webclient player.
	if (required_build && byond_build && byond_version >= 516 && byond_build < required_build)
		to_chat_immediate(src, SPAN_DANGER("<b>Your BYOND build is too old!</b>"))
		if (GLOB.config.min_client_build_message)
			to_chat_immediate(src, GLOB.config.min_client_build_message)
		to_chat_immediate(src, "Your build: [byond_version].[byond_build].")
		to_chat_immediate(src, "Required build: [byond_version].[required_build] or later.")
		to_chat_immediate(src, "Visit http://www.byond.com/download/ to get the latest version of BYOND.")
		if (holder)
			to_chat_immediate(src, "Admins get a free pass. However, <b>please</b> update your BYOND as soon as possible -- this minimum exists for a reason.")
		else
			log_access("Failed Login: [key] [computer_id] [address] - Outdated BYOND build: [byond_version].[byond_build] (minimum [required_build]).")
			del(src)
			return 0

	// New player, and we don't want any.
	if (!holder)
		if (GLOB.config.access_deny_new_players && player_age == -1)
			log_access("Failed Login: [key] [computer_id] [address] - New player attempting connection during panic bunker.")
			message_admins("Failed Login: [key] [computer_id] [address] - New player attempting connection during panic bunker.")
			to_chat_immediate(src, SPAN_DANGER("Apologies, but the server is currently not accepting connections from never before seen players."))
			del(src)
			return 0

		// Check if the account is too young.
		if (GLOB.config.access_deny_new_accounts != -1 && account_age != -1 && account_age <= GLOB.config.access_deny_new_accounts)
			log_access("Failed Login: [key] [computer_id] [address] - Account too young to play. [account_age] days.")
			message_admins("Failed Login: [key] [computer_id] [address] - Account too young to play. [account_age] days.")
			to_chat_immediate(src, SPAN_DANGER("Apologies, but the server is currently not accepting connections from BYOND accounts this young."))
			del(src)
			return 0

	if(!tooltips)
		tooltips = new /datum/tooltip(src)

	if(holder)
		add_admin_verbs()

	check_ip_intel()

	fetch_unacked_warning_count()

	is_initialized = TRUE
	// Every rejection path above this point (banned, outdated BYOND, panic-
	// bunker/young-account denial) already returns or del(src)s before
	// reaching here, so this only ever fires for a connection that was
	// genuinely let through -- once per real connect. log_admin() already
	// mirrors to Discord on its own (EXPORT_ADMIN_LOG_TO_DISCORD, admin.dm),
	// but never pushes anything live -- message_admins() is the one that
	// actually to_chat()s the blue "ADMIN LOG:" line to online admins/mods,
	// so both are needed to get the persisted copy AND the live one.
	if(GLOB.log_player_connections)
		var/conn_msg = "Connected: [key_name_admin(src)]"
		log_admin(conn_msg)
		message_admins(conn_msg)

//////////////
//DISCONNECT//
//////////////
/client/Del()
	if(!gc_destroyed)
		gc_destroyed = world.time
		if (!QDELING(src))
			stack_trace("Client does not purport to be QDELING, this is going to cause bugs in other places!")

		Destroy()
	return ..()

/client/Destroy(force)
	// Fires exactly once, when the client itself is actually destroyed (a
	// real disconnect) -- unlike mob/Logout(), which can also fire on a
	// body swap (aghost reattach, ckey moved to a new mob) without the
	// client ever disconnecting. Logged first, before any cleanup below
	// touches key/ckey/address. log_admin() already mirrors to Discord on
	// its own (EXPORT_ADMIN_LOG_TO_DISCORD, admin.dm), but never pushes
	// anything live -- message_admins() is the one that actually
	// to_chat()s the blue "ADMIN LOG:" line to online admins/mods, so both
	// are needed to get the persisted copy AND the live one.
	if(GLOB.log_player_connections)
		var/disc_msg = "Disconnected: [key_name_admin(src)]"
		log_admin(disc_msg)
		message_admins(disc_msg)
	GLOB.ticket_panels -= src
	GLOB.staff -= src
	GLOB.directory -= ckey
	GLOB.clients -= src
	if(holder)
		holder.owner = null
		GLOB.staff -= src
#ifdef AUTO_SUSPEND_RAIDING_WHEN_UNSTAFFED
	// Once, after BOTH GLOB.staff removals above -- this proc drops src from
	// the list twice (unconditionally, then again under if(holder)), and the
	// check only means anything after the last of them.
	//
	// INVOKE_ASYNC is NOT optional here. This is /client/Del(), BYOND's raw
	// deletion hook, and raidingUpdateForStaffPresence() reaches
	// message_admins() -> to_chat(), which can sleep. Yielding part-way
	// through destroying a client can wedge the teardown and leave
	// half-deleted clients behind -- which is what broke the server when this
	// was called inline. runLobbyEmptyAutosave() carries the same
	// "dispatch async, never inline" warning for the same reason.
	//
	// Running a tick later is also slightly more correct: GLOB.staff has
	// fully settled by then.
	if(SSpersistence)
		INVOKE_ASYNC(SSpersistence, TYPE_PROC_REF(/datum/controller/subsystem/persistence, raidingUpdateForStaffPresence))
#endif

	if(mob)
		mob.clear_important_client_contents()

	SSping.currentrun -= src

	QDEL_NULL(tooltips)

	Master.UpdateTickRate()
	..() //Even though we're going to be hard deleted there are still some things that want to know the destroy is happening
	return QDEL_HINT_HARDDEL_NOW


/**
 * Ensures whitelist_status is populated from the database.
 *
 * Idempotent: returns immediately if already loaded.
 * Called by log_client_to_db() as part of the full player record fetch,
 * and by the loadout sanitization to block until the status is available.
 */
/client/proc/load_whitelist_status()
	if (whitelist_status_loaded)
		return

	if (IsGuestKey(key) || !GLOB.config.sql_whitelists)
		whitelist_status_loaded = TRUE
		return

	var/datum/db_query/query = SSdbcore.NewQuery(
		"SELECT whitelist_status FROM ss13_player WHERE ckey = :ckey",
		list("ckey" = ckey(key))
	)
	if (!query.Execute())
		qdel(query)
		whitelist_status_loaded = TRUE
		return

	if (query.NextRow())
		whitelist_status = text2num(query.item[1])
	qdel(query)
	whitelist_status_loaded = TRUE

/client/proc/log_client_to_db()
	set waitfor = FALSE

	if (IsGuestKey(src.key))
		return

	// --- Main player record lookup ---
	var/datum/db_query/query = SSdbcore.NewQuery(
		"SELECT datediff(Now(),firstseen), whitelist_status, account_join_date, DATEDIFF(NOW(), account_join_date), ckey_is_external FROM ss13_player WHERE ckey = :ckey",
		list("ckey" = ckey(key))
	)
	if (!query.Execute())
		qdel(query)
		return

	var/found = 0
	player_age = 0 // New players won't have an entry; zero signals we have a connection but no record yet.

	if (query.NextRow())
		found = 1
		player_age = text2num(query.item[1])
		whitelist_status = text2num(query.item[2])
		account_join_date = query.item[3]
		account_age = text2num(query.item[4])
		ckey_is_external = !!text2num(query.item[5])
		if (!account_age)
			account_join_date = findJoinDate()
			if (!account_join_date)
				account_age = -1
			else
				var/datum/db_query/query_datediff = SSdbcore.NewQuery(
					"SELECT DATEDIFF(NOW(), :join_date)",
					list("join_date" = account_join_date)
				)
				if (!query_datediff.Execute())
					qdel(query)
					qdel(query_datediff)
					return
				if (query_datediff.NextRow())
					account_age = text2num(query_datediff.item[1])
				qdel(query_datediff)
	qdel(query)
	whitelist_status_loaded = TRUE

	// --- Related account lookups ---
	var/datum/db_query/query_ip = SSdbcore.NewQuery(
		"SELECT ckey FROM ss13_player WHERE ip = :ip",
		list("ip" = address)
	)
	query_ip.Execute()
	related_accounts_ip = ""
	if (query_ip.NextRow())
		related_accounts_ip = "[query_ip.item[1]], "
	qdel(query_ip)

	var/datum/db_query/query_cid = SSdbcore.NewQuery(
		"SELECT ckey FROM ss13_player WHERE computerid = :computerid",
		list("computerid" = computer_id)
	)
	query_cid.Execute()
	related_accounts_cid = ""
	if (query_cid.NextRow())
		related_accounts_cid = "[query_cid.item[1]], "
	qdel(query_cid)

	// --- Write ---
	var/admin_rank = "Player"
	if (src.holder)
		admin_rank = src.holder.rank

	if (found)
		var/datum/db_query/query_update = SSdbcore.NewQuery(
			"UPDATE ss13_player SET lastseen = Now(), ip = :ip, computerid = :computerid, lastadminrank = :lastadminrank, account_join_date = :account_join_date, byond_version = :byond_version, byond_build = :byond_build WHERE ckey = :ckey",
			list(
				"ckey" = ckey(key),
				"ip" = src.address,
				"computerid" = src.computer_id,
				"lastadminrank" = admin_rank,
				"account_join_date" = account_join_date,
				"byond_version" = byond_version,
				"byond_build" = byond_build,
			)
		)
		query_update.SetSuccessCallback(CALLBACK(GLOBAL_PROC, /proc/qdel))
		query_update.SetFailCallback(CALLBACK(GLOBAL_PROC, /proc/qdel))
		query_update.Execute()
	else if (!GLOB.config.access_deny_new_players)
		var/datum/db_query/query_insert = SSdbcore.NewQuery(
			"INSERT INTO ss13_player (ckey, ckey_is_external, firstseen, lastseen, ip, computerid, lastadminrank, account_join_date, byond_version, byond_build) VALUES (:ckey, :ckey_is_external, Now(), Now(), :ip, :computerid, :lastadminrank, :account_join_date, :byond_version, :byond_build)",
			list(
				"ckey" = ckey(key),
				"ckey_is_external" = src.ckey_is_external,
				"ip" = src.address,
				"computerid" = src.computer_id,
				"lastadminrank" = admin_rank,
				"account_join_date" = account_join_date,
				"byond_version" = byond_version,
				"byond_build" = byond_build,
			)
		)
		query_insert.SetSuccessCallback(CALLBACK(GLOBAL_PROC, /proc/qdel))
		query_insert.SetFailCallback(CALLBACK(GLOBAL_PROC, /proc/qdel))
		query_insert.Execute()
	else
		// Flag as -1 to signal this player must be kicked (new players denied).
		player_age = -1

	if (!account_join_date)
		account_join_date = "Error"

#undef UPLOAD_LIMIT
#undef MIN_CLIENT_VERSION

//checks if a client is afk
//3000 frames = 5 minutes
/client/proc/is_afk(duration=3000)
	if(inactivity > duration)	return inactivity
	return 0

/// Send resources to the client.
/// Sends both game resources and browser assets.
/client/proc/send_resources()
#if (PRELOAD_RSC == 0)
	var/static/next_external_rsc = 0
	var/list/external_rsc_urls = GLOB.config.external_rsc_urls
	if(length(external_rsc_urls))
		next_external_rsc = WRAP(next_external_rsc+1, 1, external_rsc_urls.len+1)
		preload_rsc = external_rsc_urls[next_external_rsc]
#endif

	spawn (10) //removing this spawn causes all clients to not get verbs. (this can't be addtimer because these assets may be needed before the mc inits)
		//load info on what assets the client has
		src << browse('code/modules/asset_cache/validate_assets.html', "window=asset_cache_browser")

		//Precache the client with all other assets slowly, so as to not block other browse() calls
		if (GLOB.config.asset_simple_preload)
			addtimer(CALLBACK(SSassets.transport, TYPE_PROC_REF(/datum/asset_transport, send_assets_slow), src, SSassets.transport.preload), 5 SECONDS)


/mob/proc/MayRespawn()
	return 0

/client/proc/MayRespawn()
	if(mob)
		return mob.MayRespawn()

	// Something went wrong, client is usually kicked or transferred to a new mob at this point
	return 0

/client/verb/character_setup()
	set name = "Character Setup"
	set category = "Preferences.Character"
	to_chat(usr, SPAN_WARNING("Character setup is not available after a character has been created."))


/client/verb/toggle_fullscreen_preference()
	set name = "Toggle Fullscreen Preference"
	set category = "Preferences.Menu"
	set desc = "Toggles whether the game window will be borderless fullscreen or normal. Applies on login."

	prefs.toggles_secondary ^= FULLSCREEN_MODE
	prefs.save_preferences()
	if(prefs.toggles_secondary & FULLSCREEN_MODE)
		toggle_fullscreen()
		to_chat(usr, SPAN_NOTICE("Fullscreen preference: <b>ON</b> (borderless fullscreen active, will apply on login)."))
	else
		to_chat(usr, SPAN_NOTICE("Fullscreen preference: <b>OFF</b> (windowed mode, will apply on login)."))

/client/verb/toggle_hide_menu_preference()
	set name = "Toggle Hide Menu Preference"
	set category = "Preferences.Menu"
	set desc = "Toggles whether the game window will have the top menu bar hidden or not."

	prefs.toggles_secondary ^= CLIENT_PREFERENCE_HIDE_MENU
	prefs.save_preferences()
	if(prefs.toggles_secondary & CLIENT_PREFERENCE_HIDE_MENU)
		toggle_menu()

/client/verb/toggle_accent_tag_text()
	set name = "Toggle Accent Tag Text"
	set category = "Preferences.Game"
	set desc = "Toggles whether accents will be shown as text or images.."

	to_chat(usr, SPAN_NOTICE("You toggle the accent tag text [(prefs?.toggles_secondary & ACCENT_TAG_TEXT) ? "off" : "on"]."))

	prefs.toggles_secondary ^= ACCENT_TAG_TEXT
	prefs.save_preferences()

/client/verb/toggle_fullscreen()
	set name = "Toggle Fullscreen"
	set category = "Preferences.Menu"

	fullscreen = !fullscreen

	// Borderless windowed fullscreen: remove all chrome and maximize the window.
	// Avoids exclusive fullscreen so alt-tab stays instant.
	if(fullscreen)
		winset(src, "mainwindow", "menu=;titlebar=false;button_maximize=false;button_minimize=false;button_close=false;is-maximized=true")
	else
		winset(src, "mainwindow", "menu=menu;titlebar=true;button_maximize=true;button_minimize=true;button_close=true;is-maximized=false")
	attempt_auto_fit_viewport()

/client/verb/toggle_film_grain()
	set name = "Toggle Film Grain"
	set category = "Preferences.Menu"
	set desc = "Toggles the film grain visual overlay. On by default."

	prefs.toggles_secondary ^= FILM_GRAIN
	prefs.save_preferences()

	var/mob/living/carbon/human/H = mob
	if(!istype(H)) return

	if(prefs.toggles_secondary & FILM_GRAIN)
		if(!H.film_grain)
			H.film_grain = new /atom/movable/screen/film_grain()
			H.film_grain.icon_state = "[rand(1,9)]"
		src.screen |= H.film_grain
		to_chat(usr, SPAN_NOTICE("Film grain: <b>ON</b>"))
	else
		src.screen -= H.film_grain
		to_chat(usr, SPAN_NOTICE("Film grain: <b>OFF</b>"))

/client/verb/toggle_vignette()
	set name = "Toggle Vignette"
	set category = "Preferences.Menu"
	set desc = "Toggles the screen-edge vignette overlay. On by default."

	prefs.toggles_secondary ^= VIGNETTE
	prefs.save_preferences()

	var/mob/living/carbon/human/H = mob
	if(!istype(H)) return

	if(prefs.toggles_secondary & VIGNETTE)
		H.apply_vignette()
		to_chat(usr, SPAN_NOTICE("Vignette: <b>ON</b>"))
	else
		H.clear_fullscreen("vignette")
		to_chat(usr, SPAN_NOTICE("Vignette: <b>OFF</b>"))

/client/verb/toggle_crt_scanlines()
	set name = "Toggle CRT Scanlines"
	set category = "Preferences.Menu"
	set desc = "Toggles the occasional CRT scanline roll overlay. On by default."

	prefs.toggles_secondary ^= CRT_SCANLINES
	prefs.save_preferences()

	var/mob/living/carbon/human/H = mob
	if(!istype(H)) return

	if(prefs.toggles_secondary & CRT_SCANLINES)
		H.apply_crt_scanlines()
		to_chat(usr, SPAN_NOTICE("CRT scanlines: <b>ON</b>"))
	else
		H.clear_fullscreen("crt_scanlines")
		to_chat(usr, SPAN_NOTICE("CRT scanlines: <b>OFF</b>"))

// TEMPORARY diagnostic (remove once the right-column bottom band is
// confirmed fixed): dumps live geometry for every pane in the chain.
/client/verb/debug_ui_geometry()
	set name = "Debug UI Geometry"
	set category = "OOC.Debug"
	set desc = "TEMPORARY: dumps right-column pane geometry for gap diagnosis."

	to_chat(src, "DEBUG uigeo: is-maximized=[winget(src, "mainwindow", "is-maximized")] screen-size=[winget(src, null, "screen-size")] split=[winget(src, "mainwindow.split", "splitter")]")
	for(var/t in list(
		"mainwindow", "mainwindow.split",
		"info_and_buttons", "info_and_buttons.info_button_child",
		"infobuttons",
		"infowindow", "infowindow.info",
		"statwindow",
		"outputwindow", "outputwindow.output_input_child",
		"input_and_buttons", "input_and_buttons.input_buttons_child",
		"inputwindow", "inputwindow.input",
		"inputbuttons",
	))
		to_chat(src, "DEBUG uigeo: [t] pos=[winget(src, t, "pos")] size=[winget(src, t, "size")]")

/client/verb/toggle_status_bar()
	set name = "Toggle Status Bar"
	set category = "Preferences.Menu"

	show_status_bar = !show_status_bar

	if (show_status_bar)
		winset(src, "mapwindow.status_bar", "is-visible=true")
	else
		winset(src, "mapwindow.status_bar", "is-visible=false")

/client/verb/toggle_menu()
	set name = "Toggle Menu"
	set category = "Preferences.Menu"

	var/has_menu = winget(src, "mainwindow", "menu")

	winset(src, "mainwindow", "menu=[has_menu ? "" : "menu"]")
	attempt_auto_fit_viewport()

/client/proc/apply_fps(var/client_fps)
	if(world.byond_version >= 511 && byond_version >= 511 && client_fps >= 0 && client_fps <= 1000)
		vars["fps"] = prefs.clientfps

//I honestly can't find a good place for this atm.
//If the webint interaction gets more features, I'll move it. - Skull132
/client/verb/view_linking_requests()
	set name = "View Linking Requests"
	set category = "OOC"

	check_linking_requests()

/client/proc/check_linking_requests()
	if (!GLOB.config.webint_url || !GLOB.config.sql_enabled)
		return

	if (!SSdbcore.Connect())
		return

	var/list/requests = list()
	var/list/query_details = list("ckey" = ckey)

	var/datum/db_query/select_query = SSdbcore.NewQuery("SELECT id, forum_id, forum_username, datediff(Now(), created_at) as request_age FROM ss13_player_linking WHERE status = 'new' AND player_ckey = :ckey AND deleted_at IS NULL",query_details)
	select_query.Execute()

	while (select_query.NextRow())
		requests.Add(list(list("id" = text2num(select_query.item[1]), "forum_id" = text2num(select_query.item[2]), "forum_username" = select_query.item[3], "request_age" = select_query.item[4])))

	qdel(select_query)

	if (!requests.len)
		return

	var/dat = "<center><b>You have active requests to check!</b></center>"
	var/i = 0
	for (var/list/request in requests)
		i++

		var/linked_forum_name = null
		if (GLOB.config.forumurl)
			var/route_attributes = list2params(list("mode" = "viewprofile", "u" = request["forum_id"]))
			linked_forum_name = "<a href='byond://?src=[REF(src)];routeWebInt=forums/members;routeAttributes=[route_attributes]'>[request["forum_username"]]</a>"

		dat += "<hr>"
		dat += "#[i] - Request to link your current key ([key]) to a forum account with the username of: <b>[linked_forum_name ? linked_forum_name : request["forum_username"]]</b>.<br>"
		dat += "The request is [request["request_age"]] days old.<br>"
		dat += "OPTIONS: <a href='byond://?src=[REF(src)];linkingrequest=[request["id"]];linkingaction=accept'>Accept Request</a> | <a href='byond://?src=[REF(src)];linkingrequest=[request["id"]];linkingaction=deny'>Deny Request</a>"

	src << browse(HTML_SKELETON(dat), "window=LinkingRequests")
	return

/client/proc/gather_linking_requests()
	if (!GLOB.config.webint_url || !GLOB.config.sql_enabled)
		return

	if (!SSdbcore.Connect())
		return

	var/datum/db_query/select_query = SSdbcore.NewQuery("SELECT COUNT(*) AS request_count FROM ss13_player_linking WHERE status = 'new' AND player_ckey = :ckey AND deleted_at IS NULL", list("ckey" = ckey))
	select_query.SetSuccessCallback(CALLBACK(src, PROC_REF(_gather_linking_requests_cb)))
	select_query.SetFailCallback(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(qdel)))
	select_query.ExecuteNoSleep(TRUE)

/client/proc/_gather_linking_requests_cb(datum/db_query/query)
	if (query.NextRow() && text2num(query.item[1]) > 0)
		prefs?.new_notification("info", "You have [query.item[1]] account linking requests pending review. Click <a href='byond://?JSlink=linking;notification=:src_ref'>here</a> to see them!", callback_src = src, callback_proc = "check_linking_requests")
	qdel(query)

/client/proc/process_webint_link(var/route, var/attributes)
	if (!route)
		return

	var/linkURL = ""

	switch (route)
		if ("forums/members")
			if (!webint_validate_attributes(list("mode", "u"), attributes_text = attributes))
				return

			if (!GLOB.config.forumurl)
				return

			linkURL = "[GLOB.config.forumurl]memberlist.php?"

			linkURL += attributes

		if ("interface/user/link")
			if (!GLOB.config.webint_url)
				return

			linkURL = "[GLOB.config.webint_url]user/link"

		if ("interface/login/sso_server")
			//This also validates the attributes as it runs
			var/new_attributes = webint_start_singlesignon(src, attributes)
			if (!new_attributes)
				return

			if (!GLOB.config.webint_url)
				return

			linkURL = "[GLOB.config.webint_url]login/sso_server?"
			linkURL += new_attributes

		else
			LOG_DEBUG("Unrecognized process_webint_link() call used. Route sent: '[route]'.")
			return

	send_link(src, linkURL)
	return


/client/proc/check_ip_intel()
	set waitfor = 0
	if (GLOB.config.ipintel_email)
		SSipintel.get_ip_intel(address, on_complete = CALLBACK(src, /client/proc/on_ip_intel_result))

/client/proc/on_ip_intel_result(datum/ipintel/res)
	if (GLOB.config.ipintel_rating_kick && res.intel >= GLOB.config.ipintel_rating_kick)
		if (!holder)
			message_admins("Proxy Detection: [key_name_admin(src)] IP intel rated [res.intel*100]% likely to be a proxy/VPN. They are being kicked because of this.")
			log_admin("Proxy Detection: [key_name_admin(src)] IP intel rated [res.intel*100]% likely to be a proxy/VPN. They are being kicked because of this.")
			to_chat(src, SPAN_DANGER("Usage of proxies is not permitted by the rules. You are being kicked because of this."))
			del(src)
		else
			message_admins("Proxy Detection: [key_name_admin(src)] IP intel rated [res.intel*100]% likely to be a Proxy/VPN.")
	else if (res.intel >= GLOB.config.ipintel_rating_bad)
		message_admins("Proxy Detection: [key_name_admin(src)] IP intel rated [res.intel*100]% likely to be a Proxy/VPN.")
	ip_intel = res.intel

/client/proc/findJoinDate()
	var/datum/http_request/req = new()
	req.prepare(RUSTG_HTTP_METHOD_GET, "https://byond.com/members/[ckey]?format=text")
	req.begin_async()

	// Poll RUSTG directly rather than routing through SShttp — this proc can be called
	// before SShttp is firing (e.g. during MC init), so we cannot rely on SShttp's fire
	// loop to dispatch the callback.
	while (!req.is_complete())
		sleep(world.tick_lag)

	var/datum/http_response/http = req.into_response()
	if (http.errored || http.status_code != 200)
		LOG_DEBUG("ACCESS CONTROL: Failed to connect to byond age check for [ckey]")
		return

	var/regex/R = regex("joined = \"(\\d{4}-\\d{2}-\\d{2})\"")
	if (R.Find(http.body))
		return R.group[1]
	else
		CRASH("Age check regex failed for [src.ckey]")

/client/Click(atom/object, atom/location, control, params)
	SEND_SIGNAL(src, COMSIG_CLIENT_CLICK, object, location, control, params, usr)
	..()

/client/MouseDrag(src_object, over_object, src_location, over_location, src_control, over_control, params)
	var/list/modifiers = params2list(params)

	if(!drag_start) // If we're just starting to drag
		drag_start = world.time
		drag_details = modifiers.Copy()

	. = ..()

	if(over_object)
		if(autofire_aiming_at[1])
			autofire_aiming_at[1] = over_object
			autofire_aiming_at[2] = params
		var/mob/living/M = mob

		if(istype(M) && !M.incapacitated())
			var/obj/item/I = M.get_active_hand()
			if(istype(I, /obj/item/rfd/mining) && isturf(over_object))
				var/proximity = M.Adjacent(over_object)
				var/obj/item/rfd/mining/RFDM = I
				RFDM.afterattack(over_object, M, proximity, params, FALSE)

	CHECK_TICK

/client/MouseDrop(atom/src_object, atom/over_object, atom/src_location, atom/over_location, src_control, over_control, params)
	SHOULD_NOT_OVERRIDE(TRUE)

	..()
	drag_start = 0
	drag_details = null

/client/MouseDown(datum/object, location, control, params)
	if(QDELETED(object)) //Yep, you can click on qdeleted things before they have time to nullspace. Fun.
		return
	SEND_SIGNAL(src, COMSIG_CLIENT_MOUSEDOWN, object, location, control, params)

	var/obj/item/I = mob.get_active_hand()
	var/obj/O = object
	if(istype(I, /obj/item/gun) && !mob.in_throw_mode)
		var/obj/item/gun/G = I

		// check if our gun can even autofire
		var/can_autofire = G.can_autofire(O, location, params)
		if(!can_autofire)
			return

		// check if the object we're clicking is auto clickable
		var/can_autoclick_object = O.is_auto_clickable()
		if(!can_autoclick_object)
			return

		// check if safety should block the shot
		var/not_on_safety = mob.a_intent == I_HURT || (!G.safety())
		if(!not_on_safety)
			return

		// check that we're not shooting anything on our person
		var/object_not_on_us = O.loc != mob
		if(!object_not_on_us)
			return

		// check whether we're putting it in a storage item / table / locker
		var/object_not_storage_item = TRUE

		var/is_adjacent_to_object = get_last_atom_before_turf(G) == mob
		if(!is_adjacent_to_object)
			var/distance_to_object = get_dist(mob, location)
			is_adjacent_to_object = distance_to_object <= 1

		if(is_adjacent_to_object) // if we're not next to it, blast it
			var/list/storage_types = list(
				/obj/item/storage,
				/obj/structure/table,
				/obj/structure/closet
			)
			var/is_storage_item = is_type_in_list(O, storage_types)
			if(!is_storage_item)
				is_storage_item = locate(/obj/item/storage) in O // some items will have storage within themselves
			object_not_storage_item = !is_storage_item

		if(!object_not_storage_item)
			return

		autofire_aiming_at[1] = O
		autofire_aiming_at[2] = params

		var/accuracy_dec = 0
		while(autofire_aiming_at[1])
			// stop shooting if we drop our gun
			if(G.loc != mob)
				break
			G.Fire(autofire_aiming_at[1], mob, autofire_aiming_at[2], (get_dist(mob, location) <= 1), FALSE, accuracy_dec)
			mob.set_dir(get_dir(mob, autofire_aiming_at[1]))
			accuracy_dec = min(accuracy_dec + 0.25, 2)
			sleep(G.fire_delay)

/client/MouseUp(object, location, control, params)
	if(SEND_SIGNAL(src, COMSIG_CLIENT_MOUSEUP, object, location, control, params) & COMPONENT_CLIENT_MOUSEUP_INTERCEPT)
		src = src //This doesn't do shit, when you implement click interception change this
	autofire_aiming_at[1] = null

/atom/proc/is_auto_clickable()
	return TRUE

/atom/movable/screen/is_auto_clickable()
	return FALSE

/atom/movable/screen/click_catcher/is_auto_clickable()
	return TRUE

/**
 * Handles incoming messages from the stat-panel TGUI.
 */
/client/proc/on_stat_panel_message(type, payload)
	switch(type)
		if("Update-Verbs")
			init_verbs()
		if("Remove-Tabs")
			panel_tabs -= payload["tab"]
		if("Send-Tabs")
			panel_tabs |= payload["tab"]
		if("Reset-Tabs")
			panel_tabs = list()
		if("Set-Tab")
			stat_tab = payload["tab"]
			SSstatpanels.immediate_send_stat_data(src)
		if("Show-Cover")
			show_stat_cover()
			mob?.playsound_local(null, 'sound/machines/terminal/terminal_button03.ogg', 35)

/// compiles a full list of verbs and sends it to the browser
/client/proc/init_verbs()
	var/list/verblist = list()
	var/list/verbstoprocess = verbs.Copy()
	if(mob)
		verbstoprocess += mob.verbs
		for(var/atom/movable/thing as anything in mob.contents)
			verbstoprocess += thing.verbs
	panel_tabs.Cut() // panel_tabs get reset in init_verbs on JS side anyway
	for(var/procpath/verb_to_init as anything in verbstoprocess)
		if(!verb_to_init)
			continue
		if(verb_to_init.hidden)
			continue
		if(!istext(verb_to_init.category))
			continue
		panel_tabs |= verb_to_init.category
		verblist[++verblist.len] = list(verb_to_init.category, verb_to_init.name)
	src.stat_panel.send_message("init_verbs", list(panel_tabs = panel_tabs, verblist = verblist))

/client/proc/check_panel_loaded()
	if(stat_panel.is_ready())
		return
	to_chat(src, SPAN_DANGER("Statpanel failed to load, click <a href='byond://?src=[REF(src)];reload_statbrowser=1'>here</a> to reload the panel "))

/// This grabs the DPI of the user per their skin
/client/proc/acquire_dpi()
	window_scaling = text2num(winget(src, null, "dpi"))

/client/verb/set_icon_size()
	set name = "Set View Zoom"
	set desc = "Lets you zoom in."
	set category = "OOC"

	var/list/zoom_options = list("Default" = 0, "Low" = 3, "Medium" = 6, "High" = 10, "Extreme" = 15)
	var/selected_zoom = tgui_input_list(usr, "Please select a zoom level for your view.", "Set View Zoom", zoom_options, zoom_options[1])
	winset(src, "mapwindow.map", "zoom=[zoom_options[selected_zoom]]")
