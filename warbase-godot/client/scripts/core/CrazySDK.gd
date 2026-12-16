extends Node
## Lightweight CrazyGames SDK v3 bridge and ad-overlay safety layer.
## Safe no-op in native builds, headless tests, and self-hosted browsers without the SDK.

signal ad_started
signal ad_closed(completed: bool, error: String)
signal settings_changed(mute_audio: bool, disable_chat: bool)
signal invite_received(room_id: String, map_name: String)
signal invite_link_ready(url: String, error: String)

const MIDGAME_AD_COOLDOWN_MS := 120000

var loading_stopped := false
var gameplay_active := false
var ad_active := false
var platform_mute_audio := false
var platform_disable_chat := false
var pending_invite_room_id := ""
var pending_invite_map_id := ""
var happytime_count := 0

var _last_midgame_ad_ms := -MIDGAME_AD_COOLDOWN_MS
var _pre_ad_paused := false
var _pre_ad_master_muted := false
var _pending_ad_callback: Callable = Callable()

var _ad_layer: CanvasLayer = null
var _ad_blocker: ColorRect = null
var _js_bridge: Variant = null
var _cb_started: Variant = null
var _cb_finished: Variant = null
var _cb_error: Variant = null
var _cb_settings: Variant = null
var _cb_invite: Variant = null
var _cb_invite_link_ok: Variant = null
var _cb_invite_link_err: Variant = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_ad_blocker()
	if OS.has_feature("web") and Engine.has_singleton("JavaScriptBridge"):
		_js_bridge = JavaScriptBridge.get_interface("_warbaseCrazy")
		_cb_started = JavaScriptBridge.create_callback(_on_js_ad_started)
		_cb_finished = JavaScriptBridge.create_callback(_on_js_ad_finished)
		_cb_error = JavaScriptBridge.create_callback(_on_js_ad_error)
		_cb_settings = JavaScriptBridge.create_callback(_on_js_settings_changed)
		_cb_invite = JavaScriptBridge.create_callback(_on_js_invite_received)
		_cb_invite_link_ok = JavaScriptBridge.create_callback(_on_js_invite_link_ok)
		_cb_invite_link_err = JavaScriptBridge.create_callback(_on_js_invite_link_err)
		if _js_bridge != null:
			var initial_settings: Variant = _js_bridge.getSettings()
			if initial_settings != null:
				apply_platform_settings(bool(initial_settings.muteAudio), bool(initial_settings.disableChat))
			_js_bridge.setSettingsCallback(_cb_settings)
			var init_room := String(_js_bridge.getInviteRoomId())
			var init_map := String(_js_bridge.getInviteMap())
			if not init_room.is_empty():
				simulate_invite(init_room, init_map)
			_js_bridge.loadInviteParams(_cb_invite)


func is_sdk_available() -> bool:
	if not OS.has_feature("web") or _js_bridge == null:
		return false
	return bool(_js_bridge.isAvailable())


func is_audio_force_muted() -> bool:
	return ad_active or platform_mute_audio


func is_chat_disabled() -> bool:
	return platform_disable_chat


func apply_platform_settings(mute_audio: bool, disable_chat: bool) -> void:
	var changed := (platform_mute_audio != mute_audio) or (platform_disable_chat != disable_chat)
	platform_mute_audio = mute_audio
	platform_disable_chat = disable_chat
	var audio_node := get_node_or_null("/root/Audio")
	if audio_node != null and audio_node.has_method("set_platform_mute"):
		audio_node.set_platform_mute(platform_mute_audio)
	else:
		var master_idx := AudioServer.get_bus_index("Master")
		if master_idx >= 0 and platform_mute_audio:
			AudioServer.set_bus_mute(master_idx, true)
	if changed:
		settings_changed.emit(platform_mute_audio, platform_disable_chat)


func simulate_invite(room_id: String, map_name: String = "") -> void:
	var clean_room := room_id.strip_edges()
	var clean_map := map_name.strip_edges()
	if clean_room.is_empty() and clean_map.is_empty():
		return
	pending_invite_room_id = clean_room
	pending_invite_map_id = clean_map
	invite_received.emit(clean_room, clean_map)


func has_pending_invite() -> bool:
	return not pending_invite_room_id.is_empty()


func consume_invite_params() -> Dictionary:
	var out := {"room_id": pending_invite_room_id, "map": pending_invite_map_id}
	pending_invite_room_id = ""
	pending_invite_map_id = ""
	return out


func notify_loading_stop() -> void:
	if loading_stopped:
		return
	loading_stopped = true
	if _js_bridge != null:
		_js_bridge.loadingStop()


func set_gameplay_active(active: bool) -> void:
	if gameplay_active == active:
		return
	gameplay_active = active
	if _js_bridge == null:
		return
	if active:
		_js_bridge.gameplayStart()
	else:
		_js_bridge.gameplayStop()


func notify_happytime() -> void:
	happytime_count += 1
	if _js_bridge != null:
		_js_bridge.happytime()


func update_room(room_id: String, is_joinable: bool, map_name: String = "") -> void:
	if _js_bridge != null:
		_js_bridge.updateRoom(room_id, is_joinable, map_name)


func show_invite_button(room_id: String, map_name: String = "") -> void:
	if _js_bridge != null and not room_id.is_empty():
		_js_bridge.showInviteButton(room_id, map_name)


func hide_invite_button() -> void:
	if _js_bridge != null:
		_js_bridge.hideInviteButton()


func request_invite_link(room_id: String, map_name: String = "") -> void:
	if _js_bridge != null and is_sdk_available():
		_js_bridge.inviteLink(room_id, map_name, _cb_invite_link_ok, _cb_invite_link_err)
		return
	var q := "?roomId=%s" % room_id.uri_encode()
	if not map_name.is_empty():
		q += "&map=%s" % map_name.uri_encode()
	invite_link_ready.emit(q, "")


func maybe_show_midgame_ad(on_done: Callable = Callable()) -> bool:
	var now := Time.get_ticks_msec()
	if ad_active or not is_sdk_available():
		if on_done.is_valid():
			on_done.call()
		return false
	if now - _last_midgame_ad_ms < MIDGAME_AD_COOLDOWN_MS:
		if on_done.is_valid():
			on_done.call()
		return false
	_last_midgame_ad_ms = now
	_pending_ad_callback = on_done
	set_gameplay_active(false)
	_js_bridge.requestAd("midgame", _cb_started, _cb_finished, _cb_error)
	return true


func _ensure_ad_blocker() -> void:
	if _ad_layer != null:
		return
	_ad_layer = CanvasLayer.new()
	_ad_layer.name = "CrazyAdBlocker"
	_ad_layer.layer = 128
	_ad_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	_ad_layer.visible = false
	add_child(_ad_layer)

	_ad_blocker = ColorRect.new()
	_ad_blocker.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_ad_blocker.color = Color(0.02, 0.03, 0.05, 0.72)
	_ad_blocker.mouse_filter = Control.MOUSE_FILTER_STOP
	_ad_layer.add_child(_ad_blocker)


func _on_js_ad_started(_args: Array) -> void:
	begin_ad_presentation()


func _on_js_ad_finished(_args: Array) -> void:
	end_ad_presentation(true, "")


func _on_js_ad_error(args: Array) -> void:
	var reason := String(args[0]) if args.size() > 0 else "ad_error"
	end_ad_presentation(false, reason)


func _on_js_settings_changed(args: Array) -> void:
	if args.size() >= 2:
		apply_platform_settings(bool(args[0]), bool(args[1]))


func _on_js_invite_received(args: Array) -> void:
	var room_id := String(args[0]) if args.size() > 0 else ""
	var map_name := String(args[1]) if args.size() > 1 else ""
	simulate_invite(room_id, map_name)


func _on_js_invite_link_ok(args: Array) -> void:
	var url := String(args[0]) if args.size() > 0 else ""
	invite_link_ready.emit(url, "")


func _on_js_invite_link_err(args: Array) -> void:
	var reason := String(args[0]) if args.size() > 0 else "invite_error"
	invite_link_ready.emit("", reason)


func begin_ad_presentation() -> void:
	if ad_active:
		return
	ad_active = true
	set_gameplay_active(false)
	var tree := get_tree()
	_pre_ad_paused = tree.paused if tree != null else false
	var master_idx := AudioServer.get_bus_index("Master")
	_pre_ad_master_muted = AudioServer.is_bus_mute(master_idx) if master_idx >= 0 else false
	if master_idx >= 0:
		AudioServer.set_bus_mute(master_idx, true)
	if tree != null:
		tree.paused = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_ensure_ad_blocker()
	_ad_layer.visible = true
	ad_started.emit()


func end_ad_presentation(completed: bool, error: String = "") -> void:
	if ad_active:
		ad_active = false
		var master_idx := AudioServer.get_bus_index("Master")
		if master_idx >= 0:
			var audio_node := get_node_or_null("/root/Audio")
			var user_muted := bool(audio_node.muted) if audio_node != null else false
			AudioServer.set_bus_mute(master_idx, _pre_ad_master_muted or platform_mute_audio or user_muted)
		var tree := get_tree()
		if tree != null:
			tree.paused = _pre_ad_paused
		if _ad_layer != null:
			_ad_layer.visible = false
	var done := _pending_ad_callback
	_pending_ad_callback = Callable()
	ad_closed.emit(completed, error)
	if done.is_valid():
		done.call()
