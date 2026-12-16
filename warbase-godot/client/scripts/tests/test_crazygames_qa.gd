extends Node

var failures := 0

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
	print("PASS: " if ok else "FAIL: ", message)


func _ready() -> void:
	var master_idx := AudioServer.get_bus_index("Master")
	var orig_user_muted := Audio.muted
	var orig_paused := get_tree().paused

	# 1. Platform muteAudio enforcement takes priority over in-game audio toggles
	CrazySDK.apply_platform_settings(false, false)
	Audio.set_user_muted(false)
	check(not Audio.is_effectively_muted() and (master_idx < 0 or not AudioServer.is_bus_mute(master_idx)),
		"audio plays when both user and platform unmuted")

	CrazySDK.apply_platform_settings(true, false)
	check(CrazySDK.is_audio_force_muted() and Audio.is_effectively_muted(),
		"CrazySDK muteAudio locks audio effectively muted")
	check(master_idx < 0 or AudioServer.is_bus_mute(master_idx),
		"CrazySDK muteAudio mutes Master bus immediately")
	Audio.set_user_muted(false)
	check(Audio.is_effectively_muted() and (master_idx < 0 or AudioServer.is_bus_mute(master_idx)),
		"in-game unmute cannot override CrazySDK muteAudio")

	# 2. Ad presentation preserves muteAudio even after ad ends
	CrazySDK.begin_ad_presentation()
	check(CrazySDK.ad_active and get_tree().paused and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE,
		"ad presentation freezes tree and frees pointer")
	CrazySDK.end_ad_presentation(true)
	check(not CrazySDK.ad_active and get_tree().paused == orig_paused,
		"ad close restores pre-ad pause state")
	check(master_idx < 0 or AudioServer.is_bus_mute(master_idx),
		"ad close keeps Master bus muted when platform muteAudio is active")

	CrazySDK.apply_platform_settings(false, false)
	Audio.set_user_muted(false)
	check(master_idx < 0 or not AudioServer.is_bus_mute(master_idx),
		"clearing muteAudio allows audio restoration")

	# 3. Platform disableChat blocks chat open, submission display, and clears open chat
	var hud = preload("res://scripts/ui/HUD.gd").new()
	add_child(hud)
	await get_tree().process_frame
	hud.open_chat("ALL")
	check(hud.is_chat_open(), "HUD chat opens when platform allows chat")
	CrazySDK.apply_platform_settings(false, true)
	check(CrazySDK.is_chat_disabled(), "CrazySDK disableChat flips active")
	hud.clear_chat()
	hud.open_chat("ALL")
	check(not hud.is_chat_open(), "HUD open_chat refused when CrazySDK disableChat active")
	hud.add_chat_message("PILOT_A", "A", "ALL", "blocked message", false)
	check(not hud._chat_history_panel.visible and hud._chat_entries.is_empty(),
		"HUD add_chat_message ignored when CrazySDK disableChat active")
	CrazySDK.apply_platform_settings(false, false)
	hud.queue_free()
	await get_tree().process_frame

	# 4. Invite flow & happytime celebration
	var seen_invite := {}
	CrazySDK.invite_received.connect(func(r: String, m: String) -> void:
		seen_invite["room"] = r
		seen_invite["map"] = m
	)
	CrazySDK.simulate_invite("squad-alpha-9", "canyon")
	check(CrazySDK.has_pending_invite(), "pending invite flagged on startup/event")
	check(seen_invite.get("room", "") == "squad-alpha-9" and seen_invite.get("map", "") == "canyon",
		"invite_received delivers roomId and map")
	var consumed := CrazySDK.consume_invite_params()
	check(consumed.get("room_id", "") == "squad-alpha-9" and not CrazySDK.has_pending_invite(),
		"consume_invite_params returns params and clears pending invite")

	var link_state := {}
	CrazySDK.invite_link_ready.connect(func(url: String, err: String) -> void:
		link_state["url"] = url
		link_state["err"] = err
	)
	CrazySDK.request_invite_link("squad-alpha-9", "canyon")
	check("roomId=squad-alpha-9" in String(link_state.get("url", "")) and String(link_state.get("err", "")) == "",
		"request_invite_link encodes roomId parameter cleanly")

	var prev_happy := CrazySDK.happytime_count
	CrazySDK.notify_happytime()
	check(CrazySDK.happytime_count == prev_happy + 1, "happytime counter advances cleanly")

	# 5. Web backend routing works when embedded on games.crazygames.com AND when self-hosted
	var cg_cfg := WarGameState.resolve_web_backend("games.crazygames.com", "games.crazygames.com", "https:", "/game/warbase")
	check(cg_cfg["host"] == "war.vaidik.blog" and cg_cfg["http_scheme"] == "https" and cg_cfg["ws_scheme"] == "wss" and cg_cfg["colyseus_path"] == "/colyseus",
		"CrazyGames embed routes API and WebSocket to https://war.vaidik.blog/colyseus")

	var cdn_cfg := WarGameState.resolve_web_backend("12345.cache.crazygames.com", "12345.cache.crazygames.com", "https:", "/index.html")
	check(cdn_cfg["host"] == "war.vaidik.blog" and cdn_cfg["colyseus_path"] == "/colyseus",
		"CrazyGames cache subdomain routes to production backend")

	var self_cfg := WarGameState.resolve_web_backend("war.vaidik.blog", "war.vaidik.blog", "https:", "/")
	check(self_cfg["host"] == "war.vaidik.blog" and self_cfg["colyseus_path"] == "/colyseus",
		"Self-hosted war.vaidik.blog keeps same-origin endpoint")

	var local_cfg := WarGameState.resolve_web_backend("127.0.0.1", "127.0.0.1:8081", "http:", "/")
	check(local_cfg["host"] == "127.0.0.1:8081" and local_cfg["http_scheme"] == "http" and local_cfg["ws_scheme"] == "ws" and local_cfg["colyseus_path"] == "",
		"Local 127.0.0.1:8081 keeps local http/ws endpoint")

	var override_cfg := WarGameState.resolve_web_backend("games.crazygames.com", "games.crazygames.com", "https:", "/", "staging.war.example")
	check(override_cfg["host"] == "staging.war.example" and override_cfg["ws_scheme"] == "wss",
		"Explicit ?host= query parameter overrides CrazyGames default")

	# 6. Verify Settings exposes active server endpoint and Offline Practice UI button is removed
	var menu := preload("res://scripts/ui/MainMenu.gd").new()
	add_child(menu)
	await get_tree().process_frame
	menu._switch_tab(menu.FeatureTab.SETTINGS)
	check(is_instance_valid(menu._server_endpoint_label) and GameState.server_host in menu._server_endpoint_label.text,
		"Settings panel displays connected/target server endpoint")
	var offline_btns := menu.find_children("*", "Button", true, false).filter(func(b: Node) -> bool:
		return "OFFLINE" in String((b as Button).text).to_upper()
	)
	check(offline_btns.is_empty(), "Offline Practice button removed from MainMenu UI")
	menu.queue_free()
	await get_tree().process_frame

	# Restore baseline audio state
	Audio.set_user_muted(orig_user_muted)
	CrazySDK.apply_platform_settings(false, false)

	print("CRAZYGAMES_QA_TEST failures=", failures)
	get_tree().quit(failures)
