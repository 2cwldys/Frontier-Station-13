/*
 * Persistence - Z-Level Security Zones
 * EVE-style per-z security levels, DB-backed (ss13_zone_security):
 *   ZONE_NULLSEC (default) -- lawless; no announcements to admins, piracy unchecked
 *   ZONE_MEDSEC            -- factions enforce their own laws; normal attack logs only
 *   ZONE_HIGHSEC           -- Hub law; combat outlawed, harmful actions escalate to
 *                             admins (unconditional, with JMP) and feed the First
 *                             Responder program's offense list
 * Players get a large colored announcement when crossing INTO a different zone
 * level (same-zone deck changes stay silent). Zones show on the overmap as a
 * colored outline glow on each sector marker (placeholder visuals), plus a
 * territory border ring tinted around any faction beacon's claimed radius
 * (see zone_security_update_overmap_borders()).
 * Managed by the "Set Z-Level Security Zone" admin verb.
 */

// ZONE_NULLSEC/ZONE_MEDSEC/ZONE_HIGHSEC are defined in
// code\__DEFINES\zone_security.dm (early compile for HUD/admin files)

/// Security zone per z-level, keyed "[z]" -> ZONE_* level. Absent = nullsec.
GLOBAL_LIST_EMPTY(zone_security_by_z)

/// Overmap turfs currently carrying a zone-security decal, so
/// zone_security_update_overmap_borders() can clear the ones that lose theirs.
GLOBAL_LIST_EMPTY(zone_security_bordered_turfs)

/// Recent highsec offenses for the First Responder program: list of
/// list("name", "ref" (weakref), "x", "y", "z", "time"), newest last, capped.
GLOBAL_LIST_EMPTY(highsec_offense_log)

#define HIGHSEC_OFFENSE_LOG_MAX 20
#define OFFENSE_TRACK_COOLDOWN (10 MINUTES)

/// ckey -> world.time of their last TRACKED offense (log entry + PDA
/// alert). Does NOT gate the admin chat escalation, which fires every time.
GLOBAL_LIST_EMPTY(highsec_offense_last_tracked)

/// The security zone level of a z-level (ZONE_NULLSEC when unset).
/proc/zone_security_get(z)
	if(!z)
		return ZONE_NULLSEC
	var/level = GLOB.zone_security_by_z["[z]"]
	return isnull(level) ? ZONE_NULLSEC : level

/proc/zone_security_name(level)
	switch(level)
		if(ZONE_HIGHSEC) return "highsec"
		if(ZONE_MEDSEC)  return "medsec"
	return "nullsec"

/// The colour a tier is drawn in, so anything reporting a zone to a player
/// reads as the same system. These are the values the zone security HUD
/// indicator uses (screen_objects.dm), which still writes them out inline in
/// three of its own procs -- worth pointing those at this once someone is
/// touching that file for another reason.
/proc/zone_security_color(level)
	switch(level)
		if(ZONE_HIGHSEC) return "#54c556"
		if(ZONE_MEDSEC)  return "#e8bb4a"
	return "#e04545"

/// TRUE when damage/destruction at this turf is blocked by highsec zone
/// protection (station anti-grief -- the CentCom-indestructibility idea
/// generalized to any HIGHSEC z). Admins bypass when a user context is
/// supplied; so do Hub-faction members carrying engineering access (real
/// engineering work shouldn't need an admin). Contextless damage
/// (explosions, fire, subsystem-driven) is always blocked in highsec.
/proc/zone_damage_protected(turf/T, mob/user)
	if(!T || zone_security_get(T.z) != ZONE_HIGHSEC)
		return FALSE
	if(user && (check_rights(R_ADMIN, 0, user) || zone_engineering_exempt(user)))
		return FALSE
	return TRUE

/// TRUE if overmap object O (a site occupying overmap grid space, e.g. a
/// station/away-site/planet -- never a ship) is currently protected from
/// ship-to-site bombardment/lock-on, checked per real Z-level the site
/// spans (O.map_z):
///
/// - zone_security_get() reports HIGHSEC for that z -- covers both a
///   direct admin/CentCom designation with no beacon at all ("highsec is
///   forever powered on") AND a HIGHSEC-tier beacon's own security_radius
///   grant to a neighboring z (_apply_security_radius_grant(), faction_
///   beacon.dm, already persists that grant into this same table) -- no
///   exemption, blocks everyone. This radius-extension is HIGHSEC-specific:
///   a MEDSEC beacon's radius grant only raises neighbors to MEDSEC, which
///   this check doesn't treat as bombardment-protected at all.
/// - OR an active, POWERED faction beacon directly covers that z
///   (get_owning_faction_beacon(), faction_beacon.dm) at any tier -- a
///   member of that SAME faction is exempt (mirrors
///   get_cargo_tax_beneficiary()'s and _drydock_raid_blocked()'s own
///   identical same-faction carve-out).
/// - OR a piracy beacon on that z is currently claimed by a faction
///   (piracy_beacon_claimed_faction_on_z(), piracy_beacon.dm -- tethered AND
///   faction-tagged) -- same same-faction exemption as the faction-beacon
///   case above. An unclaimed (or untethered) piracy beacon provides no
///   bombardment protection at all.
/proc/site_bombardment_protected(obj/effect/overmap/visitable/O, mob/user)
	if(!istype(O))
		return FALSE
	for(var/target_z in O.map_z)
		if(zone_security_get(target_z) == ZONE_HIGHSEC)
			return TRUE
		var/obj/structure/machinery/faction_beacon/B = get_owning_faction_beacon(target_z)
		if(B)
			if(_user_exempt_from_bombardment(user, B.faction_uid))
				continue
			return TRUE
		var/pirate_claim = piracy_beacon_claimed_faction_on_z(target_z)
		if(pirate_claim)
			if(_user_exempt_from_bombardment(user, pirate_claim))
				continue
			return TRUE
	return FALSE

/// TRUE if user (a human) is employed by (or, under FACTION_ALLIANCES,
/// allied with) faction_uid -- the same-faction exemption shared by both
/// branches of site_bombardment_protected() above, factored out so the
/// faction-beacon and piracy-beacon-claim cases can never drift apart.
/proc/_user_exempt_from_bombardment(mob/user, faction_uid)
	if(!faction_uid || !ishuman(user))
		return FALSE
	var/mob/living/carbon/human/H = user
	var/obj/item/card/id/ID = H.GetIdCard()
	var/own_faction = (ID && ID.employer_faction) ? normalize_faction_uid(ID.employer_faction) : null
	if(!own_faction)
		return FALSE
#ifdef FACTION_ALLIANCES
	return own_faction == normalize_faction_uid(faction_uid) || factions_are_allied(own_faction, faction_uid)
#else
	return own_faction == normalize_faction_uid(faction_uid)
#endif //FACTION_ALLIANCES

/// TRUE if z belongs to an asteroid exoplanet body (any variant) -- covers
/// romanovich/ice/dumas/ytizi/chanterel/burzsia/etc, all subtypes of one
/// base type. Asteroids can still passively fall within a nearby beacon's
/// claimed security radius (that's zone_security_get()/_apply_security_
/// radius_grant(), unaffected) -- this only blocks a beacon being planted
/// directly on the asteroid itself.
/proc/is_asteroid_zone(z)
	var/obj/effect/overmap/visitable/sector = GLOB.map_sectors["[z]"]
	return istype(sector, /obj/effect/overmap/visitable/sector/exoplanet/barren/asteroid)

/**
 * Load zone rows from the database into the in-memory map, then paint the
 * overmap markers. Called from SSpersistence.Initialize().
 */
/datum/controller/subsystem/persistence/proc/zoneSecurityInitialize()
	// Highsec death emergencies (see _on_mob_death_check_emergency() below) --
	// same registration pattern SSstatistics uses for this exact signal.
	RegisterSignal(SSdcs, COMSIG_GLOB_MOB_DEATH, PROC_REF(_on_mob_death_check_emergency))

	// MERGE into the existing map, never reassign -- pinned-site zones were
	// already registered during SSmapping init (build_pinned_away_sites),
	// before this proc runs
	if(!databaseCheckConnection("zoneSecurityInitialize"))
		return
	log_subsystem_persistence_info("Zone security: pinned_site_z=[GLOB.persistence_pinned_site_z ? english_list(GLOB.persistence_pinned_site_z) : "(empty)"] before ss13_zone_security load.")
	var/datum/db_query/zq = SSdbcore.NewQuery(
		"SELECT z, sec_level FROM ss13_zone_security WHERE map_path = :mp",
		list("mp" = "[SSatlas.current_map.path]"))
	zq.Execute()
	var/loaded = 0
	var/list/stale_zs = list()
	if(databaseCheckQueryResult(zq, "zoneSecurityInitialize"))
		while(zq.NextRow())
			var/row_z = text2num(zq.item[1])
			var/row_level = text2num(zq.item[2])
			// Away-site Z numbers are NOT stable identities across a restart --
			// they're just world.maxz+1 at creation time, freely reused pool
			// addresses (away sites are rebuilt fresh, in a new order, every
			// boot). A row saved for "whatever used to be at this z" has no
			// relationship to whatever fresh site landed on that same number
			// THIS boot. Only the station's own levels and a currently-pinned
			// site's z are stable enough for a saved tier to still mean
			// anything -- everything else is guaranteed-stale garbage from a
			// long-gone site, kept here only long enough to be dropped so it
			// can never leak onto this boot's unrelated occupant.
			if(!is_station_level(row_z) && !(row_z in GLOB.persistence_pinned_site_z))
				stale_zs += row_z
				continue
			GLOB.zone_security_by_z["[row_z]"] = row_level
			log_subsystem_persistence_info("Zone security: loaded z=[row_z] -> [zone_security_name(row_level)] from ss13_zone_security.")
			loaded++
	qdel(zq)

	if(length(stale_zs))
		var/datum/db_query/prune = SSdbcore.NewQuery(
			"DELETE FROM ss13_zone_security WHERE map_path = :mp AND z IN ([jointext(stale_zs, ",")])",
			list("mp" = "[SSatlas.current_map.path]")
		)
		prune.Execute()
		databaseCheckQueryResult(prune, "zoneSecurityInitialize prune stale")
		qdel(prune)
		log_subsystem_persistence_info("Zone security: dropped [length(stale_zs)] stale z-level row(s) with no stable identity across a restart: [english_list(stale_zs)].")

	// Still paint the overmap even if the query above failed -- pinned-site
	// zones registered before this proc ran should still show correctly.
	zone_security_update_overmap()
	if(loaded)
		log_subsystem_persistence_info("Zone security: loaded [loaded] z-level zone(s). Final map: [json_encode(GLOB.zone_security_by_z)]")
	else
		log_subsystem_persistence_info("Zone security: no saved z-level zones found in ss13_zone_security.")

/**
 * Paint every overmap sector marker with its zone's outline color
 * (placeholder visuals -- real sprite work later). Distress beacons keep
 * their own red outline (distress wins).
 */
/proc/zone_security_update_overmap()
	// Callers come in bursts (every active beacon's periodic sweep, claim and
	// release events, several steps of a boot): each asks for one repaint, made
	// once a tick later instead of once per call.
	addtimer(CALLBACK(GLOBAL_PROC, GLOBAL_PROC_REF(_zone_security_repaint_overmap)), 1, TIMER_UNIQUE)

/// The repaint zone_security_update_overmap() asks for.
/proc/_zone_security_repaint_overmap()
	for(var/key in GLOB.map_sectors)
		var/obj/effect/overmap/visitable/marker = GLOB.map_sectors[key]
		if(!istype(marker) || marker.has_called_distress_beacon)
			continue
		// Zone security describes a PLACE, so it has no business tinting a mobile
		// vessel: a ship carries its outline around with it and reads as a claim on
		// wherever it happens to be sitting. Cleared rather than skipped, so a ship
		// that was painted before this ran doesn't keep a stale outline forever.
		// The /stationary subtypes (sensor relays, waypoints, People's Station) are
		// fixed installations despite the type path, so they still get painted.
		if(istype(marker, /obj/effect/overmap/visitable/ship) && !istype(marker, /obj/effect/overmap/visitable/ship/stationary))
			marker.filters = null
			continue
		var/marker_z = length(marker.map_z) ? marker.map_z[1] : 0
		marker.filters = _zone_security_outline_filter(zone_security_get(marker_z))

	// Supply beacons sit directly on the overmap with no z of their own, so they
	// are absent from GLOB.map_sectors entirely and the loop above can never reach
	// them. They are stationary fixtures like any site, so they read the tier of
	// the tile they occupy -- zone_security_overmap_tier() answers for a position
	// rather than a z, which is the only thing that works for something with no z.
	for(var/pos_key in GLOB.supply_beacon_positions)
		var/obj/effect/overmap/beacon = GLOB.supply_beacon_positions[pos_key]
		if(!istype(beacon))
			continue
		beacon.filters = _zone_security_outline_filter(zone_security_overmap_tier(get_turf(beacon)))

	zone_security_update_overmap_borders()

/// The tier outline every overmap fixture is painted with, in one place so the
/// sector markers and the supply beacons can't drift apart on colour or size.
/proc/_zone_security_outline_filter(tier)
	switch(tier)
		if(ZONE_HIGHSEC)
			return filter(type = "outline", size = 2, color = "#3dff5c")
		if(ZONE_MEDSEC)
			return filter(type = "outline", size = 2, color = "#ffcc33")
	return filter(type = "outline", size = 2, color = "#ff3333")

/**
 * Repaints the overmap's zone-security turf decals. Every active, powered
 * faction beacon tints its whole claimed area (out to exactly security_radius
 * from its sector -- the same range() region _apply_network() uses for the
 * real security grant, never a visual claim beyond what's actually granted)
 * in its tier color, with a shield decal on its sector's tile and on any
 * supply beacon inside the radius; every remaining non-edge overmap turf is
 * painted nullsec red, so the map reads as red/lawless by default with
 * green/gold claimed pockets. The decal each turf should carry is worked out
 * first, then only turfs whose decal changed get new images: the periodic
 * beacon sweeps cost next to nothing while the territory stays the same.
 */
/proc/zone_security_update_overmap_borders()
	// Wanted decals, keyed by turf
	var/list/fill_color = list()
	var/list/fill_alpha = list()
	var/list/fill_tier = list()
	var/list/shield_color = list()

	if(SSatlas.current_map.use_overmap)
		for(var/obj/structure/machinery/faction_beacon/B in world)
			if(!B.active || !B.powered || B.security_radius <= 0)
				continue
			var/beacon_z = GET_Z(B)
			var/obj/effect/overmap/visitable/sector = GLOB.map_sectors["[beacon_z]"]
			if(!istype(sector))
				continue
			var/tier_color = (B.guaranteed_security_tier == ZONE_HIGHSEC) ? "#3dff5c" : "#ffcc33"
			var/decal_color = (B.guaranteed_security_tier == ZONE_HIGHSEC) ? "#54c556" : "#e8bb4a"
			for(var/turf/unsimulated/map/T in range(B.security_radius, sector))
				// Fill the whole claimed area out to security_radius, so the
				// territory reads as a solid tinted area rather than a hollow
				// outline. A turf another beacon already claimed at an equal or
				// higher tier keeps that tint. Beacon-claimed medsec/highsec
				// territory (a beacon's tier is never nullsec) uses the same
				// bright alpha as the no-beacon admin-set case below.
				if(!isnull(fill_tier[T]) && fill_tier[T] >= B.guaranteed_security_tier)
					continue
				fill_color[T] = tier_color
				fill_alpha[T] = 225
				fill_tier[T] = B.guaranteed_security_tier

			// Security shield decal on the beacon's own tile -- same 32x32 art
			// and per-tier recolor as the HUD zone indicator, semi-transparent
			// so the tile underneath stays visible, stacked above the territory
			// tint (turf overlays always render below the sector marker object
			// itself, keeping the marker art on top). The first beacon to claim
			// a tile keeps its shield.
			var/turf/unsimulated/map/center = get_turf(sector)
			if(istype(center) && isnull(shield_color[center]))
				shield_color[center] = decal_color

			// Same shield decal on any Supply Beacon caught inside this beacon's
			// claimed radius, so a supply beacon in claimed territory does not
			// read as unclaimed at a glance.
			for(var/obj/effect/overmap/supply_beacon/SB in range(B.security_radius, sector))
				var/turf/unsimulated/map/beacon_turf = get_turf(SB)
				if(istype(beacon_turf) && isnull(shield_color[beacon_turf]))
					shield_color[beacon_turf] = decal_color

		// Every turf no beacon tinted: tiles holding a sector marker whose Z is
		// highsec/medsec WITHOUT a beacon (admin-set via the zone verb) still
		// get their tier's color, and everything else gets the nullsec red
		// decal. Edge turfs (the coordinate rim) are skipped so the grid numbers
		// stay readable, and the nullsec alpha is deliberately lower than the
		// claimed-area fill -- it covers the whole map, full strength would
		// drown the starfield underneath.
		if(GLOB.map_overmap)
			for(var/turf/unsimulated/map/T in GLOB.map_overmap)
				if(istype(T, /turf/unsimulated/map/edge))
					continue
				if(!isnull(fill_tier[T]))
					continue // already carrying a beacon tier tint
				var/tile_color = "#ff3333"
				var/tile_alpha = 190
				var/tile_tier = ZONE_NULLSEC
				var/obj/effect/overmap/visitable/tile_marker = locate() in T
				if(istype(tile_marker) && length(tile_marker.map_z))
					switch(zone_security_get(tile_marker.map_z[1]))
						if(ZONE_HIGHSEC)
							tile_color = "#3dff5c"
							tile_alpha = 225
							tile_tier = ZONE_HIGHSEC
						if(ZONE_MEDSEC)
							tile_color = "#ffcc33"
							tile_alpha = 225
							tile_tier = ZONE_MEDSEC
				fill_color[T] = tile_color
				fill_alpha[T] = tile_alpha
				fill_tier[T] = tile_tier

	// Only turfs whose decal changed lose their old image and get a new one
	var/list/touched = GLOB.zone_security_bordered_turfs | fill_color | shield_color
	var/list/bordered = list()
	for(var/turf/unsimulated/map/T in touched)
		var/wanted_fill = fill_color[T] ? "[fill_color[T]]|[fill_alpha[T]]" : null
		var/wanted_shield = shield_color[T]
		var/fill_changed = (wanted_fill != T.zone_border_key)
		if(fill_changed)
			if(T.zone_border_overlay)
				T.overlays -= T.zone_border_overlay
				T.zone_border_overlay = null
			T.zone_border_key = wanted_fill
			if(wanted_fill)
				var/image/I = image(icon = T.icon, icon_state = T.icon_state, loc = T)
				I.color = fill_color[T]
				I.alpha = fill_alpha[T]
				T.overlays += I
				T.zone_border_overlay = I
		T.zone_border_tier = fill_tier[T]

		// The shield stays above the fill: a new fill under an unchanged shield
		// puts the shield back on top
		if(wanted_shield != T.zone_shield_color || (fill_changed && wanted_fill && T.zone_shield_overlay))
			if(T.zone_shield_overlay)
				T.overlays -= T.zone_shield_overlay
				T.zone_shield_overlay = null
			T.zone_shield_color = wanted_shield
			if(wanted_shield)
				var/image/shield = image('icons/hud/security_shield.png', loc = T)
				shield.color = wanted_shield
				shield.alpha = 200
				T.overlays += shield
				T.zone_shield_overlay = shield

		if(T.zone_border_overlay || T.zone_shield_overlay)
			bordered += T
	GLOB.zone_security_bordered_turfs = bordered

/// Last zone level announced to this mob; -1 = never announced.
/// Tracking the LEVEL (not the z) makes announcements robust against
/// movement that never calls Moved() -- shuttles and lifts relocate mobs by
/// translating turfs underneath them, so a plain old-z/new-z comparison
/// misses those transitions permanently. With level tracking, the first
/// step after ANY missed transition self-corrects and announces.
/mob/var/zone_announce_level = -1

/// Whether the last announced zone was a Z a live mission is currently
/// using (is_active_mission_sector(), persistence_missions.dm -- covers
/// both auto-generated sectors and a dynamic/admin-placed site a mission is
/// reusing) -- tracked alongside zone_announce_level so moving directly
/// between two nullsec Zs (plain nullsec <-> a mission sector, no
/// highsec/medsec Z in between) still re-announces, since the tier alone
/// wouldn't change.
/mob/var/zone_announce_mission = FALSE

/// Last faction_uid announced as controlling this mob's zone (null = none/
/// nullsec). Tracked separately from zone_announce_level so a same-tier
/// handoff between two different factions' beacon radii still re-prints the
/// "sector is under X control" line, without re-printing the whole
/// zone-entry banner (that stays gated on tier/mission only).
/mob/var/zone_announce_faction = null

/// Announce when this mob's current zone level (or mission-sector status, or
/// controlling faction) differs from the last one announced. quiet_baseline
/// suppresses the message and just records the state (used at login so every
/// fresh join doesn't print a banner). force_faction_check makes the
/// (potentially expensive, see get_owning_faction_beacon()) owner lookup run
/// even when the tier didn't change -- set by zone_security_recheck_mobs_on_z()
/// for beacon-driven state changes; left FALSE for ordinary movement-driven
/// calls so walking around does not pay that cost on every step.
/mob/proc/check_zone_announce(quiet_baseline = FALSE, force_faction_check = FALSE)
	if(!client)
		return
	// Pregame lobby mobs sit on a real station z but aren't "in" the world --
	// never announce (nor set the baseline; the spawned body announces fresh)
	if(istype(src, /mob/abstract/new_player))
		return
	// Admins flying around in aghost aren't "really" in whatever zone they're
	// passing through -- never announce (nor track state; their own body's
	// tracking is a separate mob instance, unaffected either way).
	if(isobserver(src))
		var/mob/abstract/ghost/observer/O = src
		if(O.admin_ghosted)
			return
	// A body mid-Store-Character/forced-cryo is being forceMove()'d to the
	// player storage telepad (persistStoreCharacter(), persistence_cryo.dm)
	// BEFORE its client gets handed off to a fresh new_player mob -- without
	// this, that transitional move fires a real zone-entry announcement at a
	// player who's already left the game (the new_player exemption above
	// never gets a chance to help since it fires on the OLD body, first).
	if(ishuman(src) && src:persistence_in_cryo)
		return
	var/nz = GET_Z(src)
	if(!nz)
		return
	var/new_level = zone_security_get(nz)
	var/new_mission = is_active_mission_sector(nz)
	var/tier_changed = (new_level != zone_announce_level) || (new_mission != zone_announce_mission)

	// Owner lookup is skipped on ordinary movement-driven calls where the
	// tier didn't change -- get_owning_faction_beacon() falls back to an
	// O(active beacons) world scan for any non-station (radius-covered) Z,
	// and crew walking around inside a stationary ship fire Moved() every
	// step even when the ship itself never moves on the overmap. Only worth
	// paying that cost when the tier changed (already free -- same call was
	// always made below in that case) or when force_faction_check requests
	// it (beacon-sweep-driven notification, bounded by sweep cadence).
	var/obj/structure/machinery/faction_beacon/owner
	var/new_faction = zone_announce_faction
	var/faction_changed = FALSE
	if(tier_changed || force_faction_check)
		owner = (new_level != ZONE_NULLSEC) ? get_owning_faction_beacon(nz) : null
		new_faction = (owner && owner.faction_uid) ? owner.faction_uid : null
		faction_changed = (new_faction != zone_announce_faction)

	if(!tier_changed && !faction_changed)
		return
	zone_announce_level = new_level
	zone_announce_mission = new_mission
	zone_announce_faction = new_faction
	if(quiet_baseline && new_level == ZONE_NULLSEC)
		return

	if(tier_changed)
		var/play_vox = !isdeaf(src) && (client?.prefs.sfx_toggles & ASFX_ANNOUNCER)
		switch(new_level)
			if(ZONE_HIGHSEC)
				to_chat(src, FONT_LARGE(SPAN_COLOR("#54c556", "You are entering a highsec area! Piracy and combat is outlawed, Hub law is enforced.")))
				if(play_vox)
					play_announcer_sound(src, 'sound/AI/announcements/zone_highsec.ogg')
			if(ZONE_MEDSEC)
				to_chat(src, FONT_LARGE(SPAN_COLOR("#e8bb4a", "You are entering a medsec area! Piracy is outlawed, factions enforce their own laws.")))
				if(play_vox)
					play_announcer_sound(src, 'sound/AI/announcements/zone_medsec.ogg')
			else
				to_chat(src, FONT_LARGE(SPAN_COLOR("#e04545", "You are entering a nullsec area! Hub and faction laws are not enforced here.")))
				if(play_vox)
					play_announcer_sound(src, 'sound/AI/announcements/zone_nullsec.ogg')
				if(new_mission)
					to_chat(src, FONT_LARGE(SPAN_COLOR("#e04545", "This area cannot be captured by any faction, and piracy beacons may not be installed.")))

	if(owner && owner.faction_uid)
		to_chat(src, SPAN_NOTICE("This sector is under [get_faction_name(owner.faction_uid)] control."))

/// Re-evaluates check_zone_announce() for every client-attached mob
/// currently on z. Needed whenever z's cached tier changes programmatically
/// (faction beacon grant/revoke) rather than by a mob's own movement -- a
/// traveling ship's marker moves on the overmap grid while every mob aboard
/// never actually changes turf, so their own Moved() never fires from ship
/// travel alone.
/proc/zone_security_recheck_mobs_on_z(z)
	if(!z)
		return
	for(var/mob/M in GLOB.player_list)
		if(GET_Z(M) == z)
			M.check_zone_announce(force_faction_check = TRUE)

/mob/Moved(atom/old_loc, movement_dir, forced, list/old_locs)
	. = ..()
	check_zone_announce()
// Login-time baseline call lives in /mob/Login() (code\modules\mob\login.dm)

/**
 * TRUE for Hub-faction members carrying security access -- they ARE the law
 * in highsec: their harmful actions bypass the combat restriction (no
 * HIGHSEC OFFENSE escalation, no responder alerts).
 */
/proc/zone_security_exempt(mob/M)
	if(!M || !ishuman(M) || !M.ckey)
		return FALSE
	var/mob/living/carbon/human/H = M
	var/obj/item/card/id/I = H.GetIdCard()
	if(!I || !(ACCESS_SECURITY in I.access))
		return FALSE
	if(!get_faction_member(H.ckey, "hub"))
		return FALSE
	return TRUE

/**
 * TRUE for Hub personnel who may perform real engineering work (repairs,
 * construction, demolition) on highsec structures without admin rights.
 *
 * Two independent ways to qualify:
 *  - Hub faction membership PLUS engineering access on the ID (the original
 *    rule -- an actual Hub engineer).
 *  - Any Hub member holding a real job -- FACTION_RANK_CREW (0) or above
 *    (__DEFINES/persistence.dm: CIVILIAN -1, CREW 0, OFFICER 1, COMMAND 2),
 *    regardless of what access their ID happens to carry. Only
 *    FACTION_RANK_CIVILIAN is excluded. Same get_effective_faction_rank()
 *    threshold airlock.dm and RFD.dm already use for exactly this "trusted
 *    Hub personnel" concept, so the rule stays consistent codebase-wide.
 *
 * Deliberately still Hub-scoped: highsec is Hub-law jurisdiction, so a
 * non-Hub faction's engineer is not exempt inside it even with full access.
 */
/proc/zone_engineering_exempt(mob/M)
	if(!M || !ishuman(M) || !M.ckey)
		return FALSE
	var/mob/living/carbon/human/H = M
	if(get_effective_faction_rank(H, "hub") > FACTION_RANK_CIVILIAN)
		return TRUE
	var/obj/item/card/id/I = H.GetIdCard()
	if(!I || !(ACCESS_ENGINE in I.access))
		return FALSE
	if(!get_faction_member(H.ckey, "hub"))
		return FALSE
	return TRUE

/**
 * Live security tier for a position on the OVERMAP grid: the highest
 * guaranteed_security_tier among active, powered faction beacons whose own
 * sector is within security_radius of the tile, else ZONE_NULLSEC.
 * Needed because zone_security_get(z) is stale for a MOVING ship -- its Z
 * tier is set once at creation and only ever raised by the beacon sweep
 * (_apply_security_radius_grant(), faction_beacon.dm), never lowered when
 * it flies back out of coverage. Beacon walk mirrors
 * _overmap_tile_hazard_excluded() (overmap/events/event.dm).
 */
/proc/zone_security_overmap_tier(turf/overmap_tile)
	. = ZONE_NULLSEC
	if(!overmap_tile)
		return
	for(var/obj/structure/machinery/faction_beacon/B in world)
		if(QDELETED(B) || !B.active || !B.powered || B.security_radius <= 0)
			continue
		if(B.guaranteed_security_tier <= .)
			continue
		var/obj/effect/overmap/visitable/beacon_sector = GLOB.map_sectors["[GET_Z(B)]"]
		if(istype(beacon_sector) && get_dist(overmap_tile, beacon_sector) <= B.security_radius)
			. = B.guaranteed_security_tier

/**
 * Record a highsec offense (called from admin_attack_log()): escalates to
 * every admin unconditionally (bypasses the CHAT_ATTACKLOGS preference) with
 * a JMP link every time, and feeds the First Responder offense list --
 * subject to a per-attacker cooldown so a single fight doesn't spam the
 * offense log/PDA alerts with one entry per hit.
 */
/proc/zone_security_record_offense(mob/attacker, mob/victim, admin_message)
	var/mob/anchor = victim || attacker
	if(!anchor)
		return
	message_admins("<span class='danger'>HIGHSEC OFFENSE:</span> [key_name(attacker)] against [key_name(victim)] -- [admin_message] (<a href='byond://?_src_=holder;adminplayerobservecoodjump=1;X=[anchor.x];Y=[anchor.y];Z=[anchor.z]'>JMP</a>)")
	if(attacker)
		var/ck = attacker.ckey
		var/last_tracked = ck ? GLOB.highsec_offense_last_tracked[ck] : null
		if(ck && last_tracked && (world.time - last_tracked) < OFFENSE_TRACK_COOLDOWN)
			return // still on cooldown -- admin chat above already fired
		if(ck)
			GLOB.highsec_offense_last_tracked[ck] = world.time
		GLOB.highsec_offense_log += list(list(
			"name" = attacker.name,
			"ref"  = WEAKREF(attacker),
			"x"    = anchor.x,
			"y"    = anchor.y,
			"z"    = anchor.z,
			"time" = world.time,
			"type" = "offense"
		))
		if(length(GLOB.highsec_offense_log) > HIGHSEC_OFFENSE_LOG_MAX)
			GLOB.highsec_offense_log.Cut(1, 2)
		zone_security_alert_responders(attacker, anchor)
		// Mirrored to the law-enforcement channel on the SAME path as the PDA
		// alert -- i.e. only for offenses that actually got tracked, past the
		// per-attacker cooldown above. Posting alongside the message_admins()
		// at the top instead would re-fire on every blow of a sustained
		// beating and flood the channel with one incident.
		// Character names, not key_name() -- this is an in-character security
		// feed, and key_name() leads with the ckey ("ckey/(Character Name)")
		// which is accountability information for the admin log, not something
		// a responding officer reads. The admin-facing message_admins() above
		// still carries the full key_name for exactly that reason.
		var/area/offense_area = get_area(anchor)
		var/attacker_name = attacker ? (attacker.real_name || attacker.name) : "Unknown"
		var/victim_name = victim ? (victim.real_name || victim.name) : "Unknown"
		log_law_enforcement("[attacker_name] against [victim_name] in [offense_area ? offense_area.name : "unknown location"]: [admin_message]", "Highsec offense")

/// ckey -> world.time of their last distress call. Separate from the offense
/// tracking map so a distress can't be swallowed by an unrelated offense cooldown.
GLOBAL_LIST_EMPTY(hub_distress_last_called)
#define DISTRESS_CALL_COOLDOWN (30 MINUTES)

/**
 * Civilian distress call: reports the caller's location to Hub security as a
 * First Responder offense-log entry (so responders can jump straight to
 * them, and their PDAs beep exactly like a normal offense), gated to highsec
 * zones only -- Hub law doesn't reach medsec/nullsec. Per-ckey cooldown,
 * separate from the offense-tracking cooldown above. Admin chat gets the
 * same unconditional JMP-linked escalation a normal offense does.
 */
// "caller" is a reserved built-in name under OpenDream's compiler (hard
// error OD2000), so the parameter can't carry that name.
/proc/zone_security_record_distress(mob/distressed)
	if(!distressed || !distressed.ckey)
		return FALSE
	// Hub law only applies in highsec -- no distress line to Hub police from
	// medsec (factions enforce their own laws) or nullsec (no laws at all).
	if(zone_security_get(distressed.z) != ZONE_HIGHSEC)
		return FALSE
	var/last = GLOB.hub_distress_last_called[distressed.ckey]
	if(last && (world.time - last) < DISTRESS_CALL_COOLDOWN)
		return FALSE
	GLOB.hub_distress_last_called[distressed.ckey] = world.time
	var/area/A = get_area(distressed)
	message_admins("<span class='danger'>DISTRESS CALL:</span> [key_name(distressed)] requests Hub security in [A ? A.name : "unknown location"] (<a href='byond://?_src_=holder;adminplayerobservecoodjump=1;X=[distressed.x];Y=[distressed.y];Z=[distressed.z]'>JMP</a>)")
	log_game("[key_name(distressed)] sent a First Responder distress call at ([distressed.x],[distressed.y],[distressed.z]).")
	GLOB.highsec_offense_log += list(list(
		"name" = "[distressed.name] (distress call)",
		"ref"  = WEAKREF(distressed),
		"x"    = distressed.x,
		"y"    = distressed.y,
		"z"    = distressed.z,
		"time" = world.time,
		"type" = "distress"
	))
	if(length(GLOB.highsec_offense_log) > HIGHSEC_OFFENSE_LOG_MAX)
		GLOB.highsec_offense_log.Cut(1, 2)
	// Same PDA-beep alert path a normal offense uses (zone_security_alert_responders below).
	zone_security_alert_responders(distressed, distressed, "DISTRESS CALL: [distressed.name] requests Hub security in [A ? A.name : "unknown location"]! Open First Responder to respond.")
	log_law_enforcement("[distressed.real_name || distressed.name] requests Hub security in [A ? A.name : "unknown location"].", "Distress call")
	return TRUE

/// ckey -> world.time of their last recorded death emergency. Separate from
/// the offense/distress cooldown maps so one doesn't swallow another.
GLOBAL_LIST_EMPTY(hub_emergency_last_tracked)
#define EMERGENCY_TRACK_COOLDOWN (10 MINUTES)

/**
 * Death emergency: reports a dead player's recoverable remains (an intact
 * body, or a neural lace that preserved their consciousness) to Hub security
 * as a First Responder entry -- same log/PDA-ping/JMP pipeline as an offense
 * or distress call, just tagged "emergency" instead. Fires regardless of
 * zone tier -- only the portal-jump response itself is highsec-gated (see
 * first_responder.dm's "respond" handler), everywhere else a responder just
 * gets told the sector/coordinates. anchor is whatever a responder should
 * actually jump to or be pointed at (the victim's own corpse, or the
 * disembodied lace_mob when gibbed) -- see _on_mob_death_check_emergency()
 * below for how each case is detected.
 */
/proc/zone_security_record_emergency(mob/victim, atom/anchor, reason)
	if(!victim || !victim.ckey || !anchor)
		return FALSE
	var/last = GLOB.hub_emergency_last_tracked[victim.ckey]
	if(last && (world.time - last) < EMERGENCY_TRACK_COOLDOWN)
		return FALSE
	GLOB.hub_emergency_last_tracked[victim.ckey] = world.time
	var/area/A = get_area(anchor)
	message_admins("<span class='danger'>EMERGENCY:</span> [key_name(victim)] found dead in [A ? A.name : "unknown location"] -- [reason] (<a href='byond://?_src_=holder;adminplayerobservecoodjump=1;X=[anchor.x];Y=[anchor.y];Z=[anchor.z]'>JMP</a>)")
	log_game("Emergency: [key_name(victim)] died at ([anchor.x],[anchor.y],[anchor.z]) -- [reason].")
	GLOB.highsec_offense_log += list(list(
		"name" = "[victim.name] ([reason])",
		"ref"  = WEAKREF(anchor),
		"x"    = anchor.x,
		"y"    = anchor.y,
		"z"    = anchor.z,
		"time" = world.time,
		"type" = "emergency"
	))
	if(length(GLOB.highsec_offense_log) > HIGHSEC_OFFENSE_LOG_MAX)
		GLOB.highsec_offense_log.Cut(1, 2)
	zone_security_alert_responders(victim, anchor, "EMERGENCY: [victim.name] found dead in [A ? A.name : "unknown location"]! Open First Responder to respond.")
	return TRUE

/// For a Z that isn't highsec (no portal access): the overmap sector marker
/// covering it, if any -- name + the marker's own (x,y) on the star-chart,
/// for First Responder to report as "go here yourself" instead of a jump.
/proc/zone_security_overmap_location(z)
	var/obj/effect/overmap/visitable/marker = GLOB.map_sectors["[z]"]
	if(!istype(marker))
		return null
	return list("name" = marker.name, "x" = marker.x, "y" = marker.y)

/**
 * Listens for every mob death (COMSIG_GLOB_MOB_DEATH, sent from death() --
 * see death.dm) and pages First Responder when a player dies anywhere with
 * something still recoverable -- highsec or not; only the portal-jump
 * response itself is highsec-gated (first_responder.dm's "respond" handler),
 * elsewhere a responder is just told the sector/coordinates. NPCs/wildlife
 * (no ckey/mind -- the same hostile mobs the mission system spawns) never
 * trigger this. The explicit deliberately_clientless check additionally
 * covers an admin briefly possessing one of those NPCs (which DOES give it a
 * real ckey/mind for the duration) -- still shouldn't page First Responder
 * just because a temporarily-possessed hostile NPC died. A non-gibbed death
 * leaves an intact body to page immediately; a gibbed death only pages if a
 * neural lace nearby actually preserved the victim's consciousness (see
 * _check_gibbed_lace_emergency() below) -- otherwise there's nothing left to
 * rescue and no ping fires.
 */
/datum/controller/subsystem/persistence/proc/_on_mob_death_check_emergency(datum/source, mob/victim, gibbed)
	SIGNAL_HANDLER
	if(!victim || !victim.ckey || !victim.mind || victim.deliberately_clientless)
		return
	var/turf/death_turf = get_turf(victim)
	if(!death_turf)
		return
	if(!gibbed)
		zone_security_record_emergency(victim, victim, "body recovered")
		return
	// gib()'s organ-ejection loop runs synchronously within the same call
	// stack this signal fires from -- give it a moment to actually land the
	// lace on a turf (and the mob to be fully qdel'd) before checking.
	addtimer(CALLBACK(src, PROC_REF(_check_gibbed_lace_emergency), death_turf), 1 SECOND)

/// Scans near a gib site for a neural lace that actually preserved a
/// consciousness (lace_occupied + a live lace_mob) -- throw_at() can scatter
/// ejected organs a couple tiles, hence the range() instead of the exact turf.
/datum/controller/subsystem/persistence/proc/_check_gibbed_lace_emergency(turf/death_turf)
	if(!death_turf)
		return
	for(var/obj/item/organ/internal/neural_lace/lace in range(2, death_turf))
		if(lace.lace_occupied && lace.lace_mob)
			zone_security_record_emergency(lace.lace_mob, lace.lace_mob, "consciousness preserved in neural lace")
			return

/**
 * Beep every Hub-network computer/PDA carrying the First Responder program --
 * PDA-message-style alert: chat line with the device icon plus an audible
 * twobeep (get_notification handles the silent toggle). alert_text defaults
 * to the standard HIGHSEC OFFENSE wording; distress calls pass their own.
 *
 * Deliberately reaches a powered-off/dead-battery PDA too -- get_notification()
 * only plays a world sound and posts a chat line (output_message() ->
 * audible_message()/to_chat()), neither of which reads or depends on
 * enabled/screen_on/computer_use_power() in any way, so there's no actual
 * technical reason to gate on them. A highsec offense is exactly the kind of
 * time-critical alert zone_security_roll_call() below already bypasses the
 * PDA channel entirely for -- this brings the ordinary offense/distress/
 * emergency alert in line with that same "reaches Hub security regardless of
 * PDA power state" intent, without needing roll call's separate straight-to-
 * mob delivery.
 *
 * Deliberately does NOT alert every Hub-network PDA that merely has the
 * program downloaded -- First Responder is intentionally open to download/run
 * for anyone (required_access_run/download = null, so a civilian can still
 * send a distress call), so a hub-shackled PDA in a miner's or bartender's
 * pocket would otherwise get pinged on every highsec offense same as
 * security's own. Gated on zone_security_exempt() of whoever is actually
 * carrying the PDA right now -- the same "genuine, currently-equipped Hub
 * security" test zone_security_roll_call() already uses below, deliberately
 * narrower than any-Hub-job-holder (see that proc's own doc comment). A PDA
 * with no mob currently holding/wearing it (dropped, boxed, etc.) has no one
 * to check and is simply skipped.
 */
/proc/zone_security_alert_responders(mob/attacker, mob/anchor, alert_text)
	var/area/offense_area = get_area(anchor)
	if(!alert_text)
		alert_text = "HIGHSEC OFFENSE: [attacker ? attacker.name : "unknown"] in [offense_area ? offense_area.name : "unknown location"]! Open First Responder to respond."
	for(var/obj/item/modular_computer/MC in world)
		// get_turf pierces nested containers -- a PDA in a pocket/backpack
		// must still receive the alert
		if(!get_turf(MC))
			continue
		if(normalize_faction_uid(MC.persistent_network) != "hub")
			continue
		if(!MC.hard_drive || !MC.hard_drive.find_file_by_name("firstresponder"))
			continue
		// Climbs .loc past any bag/pocket nesting to whoever physically has
		// this PDA on them right now (mob.dm's own recursive_loc_turf_check()
		// call uses the same recursion_limit for the equivalent "who's really
		// holding this" question).
		var/atom/holder = recursive_loc_turf_check(MC, 5)
		if(!ismob(holder) || !zone_security_exempt(holder))
			continue
		MC.get_notification(alert_text, 1, "First Responder")
		CHECK_TICK

/**
 * Roll call -- unlike zone_security_alert_responders() above, this bypasses
 * the PDA/modular_computer channel entirely and delivers straight to the
 * mob (chat line + sound), so it reaches active Hub security regardless of
 * whether their PDA is off, silenced, or not even on them. "Active Hub
 * security" is anyone zone_security_exempt() (above) already recognizes as
 * genuine, currently-equipped Hub security -- Hub faction membership AND
 * ACCESS_SECURITY actually present on their worn ID -- not just any Hub
 * job holder (can_access_hub_depot()'s bar, persistence_factions.dm, is
 * deliberately broader than that -- any Hub job at all, e.g. a miner --
 * and is the wrong one for this). Returns the number of people reached,
 * for the caller's own confirmation message.
 */
/proc/zone_security_roll_call(mob/user)
	var/reached = 0
	for(var/mob/living/carbon/human/H in GLOB.player_list)
		if(!H.client)
			continue
		if(!zone_security_exempt(H))
			continue
		to_chat(H, SPAN_ALERT(FONT_LARGE("ROLL CALL: [user ? user.real_name : "Hub Command"] is calling all active Hub security to report in.")))
		playsound(get_turf(H), 'sound/machines/twobeep.ogg', 40, 1)
		reached++
	return reached

/**
 * Find every security telepad for the given faction network.
 * Priority: faction telepads -> public telepads -> empty list. Returns
 * every match within whichever tier wins (never mixes tiers) so a caller
 * with more than one candidate can offer a choice instead of always
 * landing on the first one iteration happens to find.
 */
/proc/persistence_find_security_telepads(network = null)
	network = normalize_faction_uid(network)
	var/list/faction_pads = list()
	if(network)
		for(var/obj/structure/machinery/telepad_security/pad in world)
			if(!pad.z) continue
			if(!pad.persistent_spawn) continue
			if(normalize_faction_uid(pad.persistent_network) == network)
				faction_pads += pad
	if(length(faction_pads))
		return faction_pads
	var/list/public_pads = list()
	for(var/obj/structure/machinery/telepad_security/pad in world)
		if(!pad.z) continue
		if(lowertext(pad.persistent_network) == "public" && pad.persistent_spawn)
			public_pads += pad
	return public_pads

/// Admin verb: jump your aghost onto the overmap chart to inspect sector
/// markers (zone outlines, pinned-site names/icons) in action.
/datum/admins/proc/view_overmap()
	set name = "View Overmap"
	set category = "Persistence.Zones & Z-Levels"

	if(!check_rights(R_ADMIN))
		return
	if(!SSatlas.current_map.overmap_z)
		to_chat(usr, SPAN_WARNING("This map has no overmap."))
		return
	if(!isobserver(usr))
		to_chat(usr, SPAN_WARNING("Aghost first -- View Overmap moves your ghost onto the overmap chart."))
		return
	var/center = max(1, round(SSatlas.current_map.overmap_size / 2))
	var/turf/dest = locate(center, center, SSatlas.current_map.overmap_z)
	if(!dest)
		to_chat(usr, SPAN_WARNING("Could not locate the overmap chart."))
		return
	usr.forceMove(dest)
	to_chat(usr, SPAN_GOOD("Now viewing the overmap (z=[SSatlas.current_map.overmap_z]). Fly around to inspect sector markers, zone outlines, and pinned-site appearance."))

/// Admin verb: set a z-level's security zone, stored to DB immediately.
/datum/admins/proc/set_zone_security()
	set name = "Set Z-Level Security Zone"
	set category = "Persistence.Zones & Z-Levels"

	if(!check_rights(R_ADMIN))
		return

	if(!SSpersistence.databaseCheckConnection("set_zone_security"))
		to_chat(usr, SPAN_WARNING("DB connection failed."))
		return

	// Status display with z identity labels
	var/msg = "Z-Level Security Zones (default: nullsec):\n"
	for(var/z = 1 to world.maxz)
		var/identity = ""
		var/obj/effect/overmap/visitable/z_sector = GLOB.map_sectors["[z]"]
		if(is_centcom_level(z))
			identity = " -- CentCom/admin"
		else if(SSmapping.level_trait(z, ZTRAIT_OVERMAP))
			identity = " -- Overmap chart"
		else if(is_station_level(z))
			identity = " -- station deck[z_sector ? " ([z_sector.name])" : ""]"
		else if(z_sector)
			identity = " -- [z_sector.name]"
		var/here = (z == usr.z) ? " <- you are here" : ""
		msg += "  Z=[z]: [uppertext(zone_security_name(zone_security_get(z)))][identity][here]\n"
	to_chat(usr, SPAN_NOTICE(msg))

	// "This Z-level" one-click path, or choose by number
	var/z_pick
	if(usr.z >= 1 && usr.z <= world.maxz)
		var/where_pick = tgui_input_list(usr, "Apply to which z-level?", "Set Z-Level Security Zone", list("This Z-level (Z=[usr.z])", "Choose Z-level"))
		if(!where_pick)
			return
		if(where_pick == "This Z-level (Z=[usr.z])")
			z_pick = usr.z
	if(isnull(z_pick))
		z_pick = tgui_input_number(usr, "Which z-level to change?", "Set Z-Level Security Zone", usr.z, world.maxz, 1)
	if(isnull(z_pick) || z_pick < 1 || z_pick > world.maxz)
		return

	var/list/level_choices = list("highsec" = ZONE_HIGHSEC, "medsec" = ZONE_MEDSEC, "nullsec" = ZONE_NULLSEC)
	var/level_pick = tgui_input_list(usr, "Security zone for Z=[z_pick] (currently [zone_security_name(zone_security_get(z_pick))]):", "Set Z-Level Security Zone", level_choices)
	if(!level_pick)
		return
	var/new_level = level_choices[level_pick]

	var/where_stored = persistence_set_zone_security(z_pick, new_level)

	switch(where_stored)
		if("pinned")
			to_chat(usr, SPAN_GOOD("Z=[z_pick] is now [uppertext(level_pick)]. Stored on the pinned site -- the zone follows it across reboots."))
			log_and_message_admins("set pinned-site z-level [z_pick] security zone to [level_pick]", usr)
		if("dynamic")
			to_chat(usr, SPAN_GOOD("Z=[z_pick] is now [uppertext(level_pick)] for THIS SESSION ONLY -- dynamic sites reshuffle each boot. Pin the site (Persistent Overmap Sites) to make its zone permanent."))
			log_and_message_admins("set dynamic-site z-level [z_pick] security zone to [level_pick] (session only)", usr)
		else
			to_chat(usr, SPAN_GOOD("Z=[z_pick] is now [uppertext(level_pick)]. Stored to DB; overmap updated."))
			log_and_message_admins("set z-level [z_pick] security zone to [level_pick]", usr)

/**
 * Sets a z-level's security zone in whatever storage is correct for that z
 * (pinned site row, session-only for dynamic/away sites, or the plain
 * ss13_zone_security table), updates the in-memory map, and repaints the
 * overmap. Returns "pinned", "dynamic", or "normal" so callers can message
 * appropriately. Shared by the admin verb above and the faction beacon's
 * claim/destruction hooks.
 */
/proc/persistence_set_zone_security(z, new_level)
	// Where the zone is stored depends on what the z IS. Away-site z-numbers
	// reshuffle each boot, so a z-keyed row would leak onto whatever spawns
	// at that number next session.
	if(z in GLOB.persistence_pinned_site_z)
		// Pinned site: zone lives on the pin row and follows the site across boots
		var/datum/db_query/pin_q = SSdbcore.NewQuery(
			"UPDATE ss13_persistent_away_sites SET sec_zone = :lvl WHERE last_z = :z AND map_path = :mp",
			list("lvl" = new_level, "z" = z, "mp" = "[SSatlas.current_map.path]")
		)
		pin_q.Execute()
		SSpersistence.databaseCheckQueryResult(pin_q, "set_zone_security pinned")
		qdel(pin_q)
		GLOB.zone_security_by_z["[z]"] = new_level
		zone_security_update_overmap()
		return "pinned"
	if(is_away_level(z) || (z in GLOB.persistence_template_loaded_z))
		// Dynamic site: session-only, no DB row (would misapply next boot)
		GLOB.zone_security_by_z["[z]"] = new_level
		zone_security_update_overmap()
		return "dynamic"
	var/datum/db_query/q = SSdbcore.NewQuery(
		{"INSERT INTO ss13_zone_security (map_path, z, sec_level)
		VALUES (:mp, :z, :lvl)
		ON DUPLICATE KEY UPDATE sec_level = VALUES(sec_level)"},
		list("mp" = "[SSatlas.current_map.path]", "z" = z, "lvl" = new_level)
	)
	q.Execute()
	SSpersistence.databaseCheckQueryResult(q, "set_zone_security")
	qdel(q)
	GLOB.zone_security_by_z["[z]"] = new_level
	zone_security_update_overmap()
	return "normal"
