class_name WarMenu
extends CanvasLayer
## Map-led lobby with a shared theme and explicit online/practice states.
signal deploy_requested
signal quick_match_ready(reservation: Dictionary, map: String)
signal play_intro_requested

enum FeatureTab { HOME, SETTINGS, MULTIPLAYER }
var current_tab := FeatureTab.HOME
var root: Control
var main_layout: VBoxContainer
var name_edit: LineEdit
var status_pill: Label
var rooms_box: VBoxContainer
var refresh_btn: Button
var selected_server_label: Label
var join_btn: Button
var drawer_content: VBoxContainer
var tab_buttons: Dictionary = {}
var create_modal: PanelContainer
var create_name_edit: LineEdit
var create_map_id := "industrial"
var create_mode_id := "FFA"
var create_map_btns: Dictionary = {}
var create_mode_btns: Dictionary = {}
var toast_panel: PanelContainer
var toast_label: Label
var toast_tween: Tween
var _server_list: Array = []
var _selected_room_id := "industrial-public"
var _probe_t := 0.0
var _server_online := false
var _refreshing := false
var _lobby_adapter: Node
var _match_queue: Node
var _queue_button: Button
var _queue_status: Label
var _live_room_cache: Dictionary = {}
var _room_count: Label
var _workspace: HBoxContainer
var _pages: Control
var _home_page: VBoxContainer
var _multiplayer_page: VBoxContainer
var _service_status_label: Label
var _server_endpoint_label: Label
var _operator_page: Control
var _settings_page: PanelContainer
var _status_badge_panel: PanelContainer
var _mission_thumb: TextureRect
var _mission_map_label: Label
var _mission_mode_label: Label
var _tab_tween: Tween
var _modal_scrim: ColorRect
var _modal_tween: Tween
var _pending_invite_auto_join := false
var create_time_id := "noon"
const PLAYABLE_MAPS := ["football", "industrial", "canyon", "military_base", "cosmodrome", "dam", "skyline"]
const MAP_NAMES := {"football":"Football Stadium", "industrial":"Industrial Zone", "canyon":"Devil’s Canyon", "military_base":"Military Base", "cosmodrome":"Titan Cosmodrome", "dam":"Black Rock Dam", "skyline":"Neo Skyline"}

func _ready() -> void:
	_selected_room_id = GameState.room_id
	layer = 20
	if OS.has_feature("web"):
		var web_cfg := GameState.current_web_backend()
		if not web_cfg.is_empty():
			GameState.server_host = String(web_cfg.get("host", GameState.server_host))
		JavaScriptBridge.eval("{ const u = new URL(window.location.href); if (u.searchParams.has('release')) { u.searchParams.delete('release'); window.history.replaceState(null, '', u.pathname + u.search + u.hash); } }")
	if not CrazySDK.invite_received.is_connected(_on_crazy_invite):
		CrazySDK.invite_received.connect(_on_crazy_invite)
	if not CrazySDK.invite_link_ready.is_connected(_on_invite_link_ready):
		CrazySDK.invite_link_ready.connect(_on_invite_link_ready)
	if CrazySDK.has_pending_invite():
		var invite := CrazySDK.consume_invite_params()
		_apply_invite_selection(String(invite.get("room_id", "")), String(invite.get("map", "")))
	build_lobby()
	_match_queue = preload("res://scripts/net/MatchQueue.gd").new()
	_match_queue.status_changed.connect(_on_queue_status)
	_match_queue.seat_ready.connect(func(seat: Dictionary, map: String) -> void: quick_match_ready.emit(seat, map))
	add_child(_match_queue)
	get_viewport().size_changed.connect(_on_window_resized)
	_check_local_server()
	_probe_server()
	if true:
		_lobby_adapter = preload("res://scripts/net/LobbyAdapter.gd").new()
		_lobby_adapter.listing_changed.connect(_on_lobby_listing)
		_lobby_adapter.availability_changed.connect(_on_lobby_availability)
		add_child(_lobby_adapter)
		_lobby_adapter.start()
	refresh_rooms()
	CrazySDK.notify_loading_stop()

func _process(delta: float) -> void:
	if not visible: return
	_probe_t += delta
	if _probe_t >= 8.0:
		_probe_t = 0.0
		_probe_server()
		if _lobby_adapter == null or not _lobby_adapter.available:
			refresh_rooms()

func _exit_tree() -> void:
	if is_instance_valid(get_viewport()) and get_viewport().size_changed.is_connected(_on_window_resized):
		get_viewport().size_changed.disconnect(_on_window_resized)
	if _lobby_adapter != null:
		_lobby_adapter.stop()

func _unhandled_input(event: InputEvent) -> void:
	if is_instance_valid(create_modal) and create_modal.visible and event.is_action_pressed("pause"):
		_close_create_server_modal()
		get_viewport().set_input_as_handled()

func _mk_label(text: String, font_size: int = 14, color: Color = WarUI.TEXT) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if font_size >= 20: WarUI.heading(label)
	label.add_theme_font_size_override("font_size", maxi(font_size, 12))
	label.add_theme_color_override("font_color", color)
	return label

func _style_panel(background: Color, border: Color = WarUI.LINE, radius: int = 8, border_width: int = 1) -> StyleBoxFlat:
	var style := WarUI.panel(background, border, 0, radius)
	style.set_border_width_all(border_width)
	return style

func _make_interactive(control: Control) -> void:
	control.mouse_filter = Control.MOUSE_FILTER_STOP
	for child in control.find_children("*", "Control", true, false):
		child.mouse_filter = Control.MOUSE_FILTER_IGNORE

func _margin(parent: Node, padding: int) -> MarginContainer:
	var margin := MarginContainer.new()
	for edge in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + edge, padding)
	parent.add_child(margin)
	return margin

func _button(text: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 44
	WarUI.neumorphic_button(button, false, 14)
	button.mouse_entered.connect(func() -> void: Audio.ui_btn_hover())
	button.pressed.connect(func() -> void:
		Audio.ui_btn_click()
		callback.call()
	)
	return button

func build_lobby() -> void:
	root = Control.new()
	root.name = "LobbyRoot"
	root.theme = WarUI.theme()
	add_child(root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var background := ColorRect.new()
	background.color = WarUI.BACKGROUND
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(background)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_operator_page = preload("res://scripts/ui/OperatorMenu.gd").new()
	root.add_child(_operator_page)
	var outer := _margin(root, 24)
	outer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	outer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main_layout = VBoxContainer.new()
	main_layout.name = "MainLayout"
	main_layout.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main_layout.add_theme_constant_override("separation", 14)
	outer.add_child(main_layout)
	_build_header(main_layout)
	var shell := HBoxContainer.new()
	shell.add_theme_constant_override("separation", 20)
	shell.size_flags_vertical = Control.SIZE_EXPAND_FILL
	shell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main_layout.add_child(shell)
	_build_navigation(shell)
	_pages = Control.new()
	_pages.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pages.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_pages.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shell.add_child(_pages)
	_home_page = VBoxContainer.new()
	_home_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_home_page.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_home_page.alignment = BoxContainer.ALIGNMENT_END
	_pages.add_child(_home_page)
	var home_actions := HBoxContainer.new()
	home_actions.add_theme_constant_override("separation", 12)
	home_actions.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_home_page.add_child(home_actions)
	var deploy_btn := _button("DEPLOY ONLINE  ›", func() -> void:
		GameState.practice_mode = false
		deploy_requested.emit()
	)
	deploy_btn.custom_minimum_size = Vector2(200, 52)
	deploy_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	WarUI.primary(deploy_btn)
	home_actions.add_child(deploy_btn)
	var ghost_normal := StyleBoxFlat.new()
	ghost_normal.bg_color = Color(1.0, 1.0, 1.0, 0.04)
	ghost_normal.set_border_width_all(0)
	ghost_normal.border_width_bottom = 1
	ghost_normal.border_color = Color(1.0, 1.0, 1.0, 0.16)
	ghost_normal.set_corner_radius_all(6)
	ghost_normal.set_content_margin_all(12)
	var ghost_hover := ghost_normal.duplicate() as StyleBoxFlat
	ghost_hover.bg_color = Color(1.0, 1.0, 1.0, 0.09)
	ghost_hover.border_color = WarUI.CYAN
	var briefing_btn := _button("BRIEFING", func() -> void:
		play_intro_requested.emit()
	)
	briefing_btn.custom_minimum_size = Vector2(120, 48)
	briefing_btn.add_theme_font_override("font", WarUI.DISPLAY_FONT)
	briefing_btn.add_theme_font_size_override("font_size", 16)
	briefing_btn.add_theme_stylebox_override("normal", ghost_normal)
	briefing_btn.add_theme_stylebox_override("hover", ghost_hover)
	briefing_btn.add_theme_stylebox_override("pressed", ghost_hover)
	briefing_btn.add_theme_stylebox_override("focus", ghost_hover)
	briefing_btn.add_theme_color_override("font_color", WarUI.MUTED)
	briefing_btn.add_theme_color_override("font_hover_color", Color.WHITE)
	home_actions.add_child(briefing_btn)
	var dock_spacer := Control.new()
	dock_spacer.custom_minimum_size.x = 356
	dock_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	home_actions.add_child(dock_spacer)
	_multiplayer_page = VBoxContainer.new()
	_multiplayer_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_multiplayer_page.add_theme_constant_override("separation", 16)
	_pages.add_child(_multiplayer_page)
	_workspace = HBoxContainer.new()
	_workspace.add_theme_constant_override("separation", 20)
	_workspace.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_multiplayer_page.add_child(_workspace)
	_build_center_servers(_workspace)
	_build_bottom_bar(_multiplayer_page)
	_settings_page = PanelContainer.new()
	_settings_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var glass_page := StyleBoxFlat.new()
	glass_page.bg_color = Color(0.035, 0.051, 0.071, 0.72)
	glass_page.set_border_width_all(0)
	glass_page.set_corner_radius_all(8)
	_settings_page.add_theme_stylebox_override("panel", glass_page)
	_pages.add_child(_settings_page)
	_build_create_server_modal()
	_build_toast_banner()
	_switch_tab(FeatureTab.HOME)
	_update_footer_selection()
	_on_window_resized()

func _build_header(parent: VBoxContainer) -> void:
	var header := HBoxContainer.new()
	header.custom_minimum_size.y = 64
	header.add_theme_constant_override("separation", 20)
	parent.add_child(header)

	var brand_row := HBoxContainer.new()
	brand_row.add_theme_constant_override("separation", 12)
	brand_row.alignment = BoxContainer.ALIGNMENT_CENTER
	header.add_child(brand_row)
	var accent_bar := ColorRect.new()
	accent_bar.color = WarUI.CYAN
	accent_bar.custom_minimum_size = Vector2(4, 42)
	accent_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	accent_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	brand_row.add_child(accent_bar)
	var brand := VBoxContainer.new()
	brand.add_theme_constant_override("separation", 0)
	brand.alignment = BoxContainer.ALIGNMENT_CENTER
	brand.add_child(_mk_label("WARBASE", 32, WarUI.TEXT))
	brand.add_child(_mk_label("TACTICAL DRONE OPERATIONS", 11, WarUI.CYAN))
	brand_row.add_child(brand)

	header.add_spacer(false)

	var identity := HBoxContainer.new()
	identity.add_theme_constant_override("separation", 14)
	identity.alignment = BoxContainer.ALIGNMENT_CENTER
	header.add_child(identity)

	_status_badge_panel = PanelContainer.new()
	var badge_flat := StyleBoxFlat.new()
	badge_flat.bg_color = Color(0, 0, 0, 0)
	badge_flat.set_border_width_all(0)
	badge_flat.set_content_margin_all(4)
	_status_badge_panel.add_theme_stylebox_override("panel", badge_flat)
	_status_badge_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	identity.add_child(_status_badge_panel)
	status_pill = _mk_label("CONNECTING", 12, WarUI.MUTED)
	_status_badge_panel.add_child(status_pill)

	var callsign_label := _mk_label("CALLSIGN", 11, WarUI.MUTED)
	identity.add_child(callsign_label)
	name_edit = LineEdit.new()
	name_edit.text = GameState.username
	name_edit.max_length = 16
	name_edit.custom_minimum_size = Vector2(172, 38)
	name_edit.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	name_edit.tooltip_text = "Your callsign: 3–16 letters, numbers, underscores or hyphens."
	name_edit.text_changed.connect(func(text: String) -> void: GameState.username = text.to_upper())
	identity.add_child(name_edit)

func _build_navigation(parent: HBoxContainer) -> void:
	var rail := VBoxContainer.new()
	rail.custom_minimum_size.x = 208
	rail.add_theme_constant_override("separation", 10)
	parent.add_child(rail)
	rail.add_child(_mk_label("COMMAND", 11, WarUI.CYAN))
	for item in [[FeatureTab.HOME,"HANGAR"], [FeatureTab.MULTIPLAYER,"MULTIPLAYER"], [FeatureTab.SETTINGS,"SETTINGS"]]:
		var tab: int = item[0]
		var button := _button(item[1], func() -> void: _switch_tab(tab))
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.custom_minimum_size = Vector2(208, 50)
		rail.add_child(button)
		tab_buttons[tab] = button
	rail.add_spacer(false)

	var rail_sep := HSeparator.new()
	rail.add_child(rail_sep)
	# Integrated Deployment Target Section in rail footer (borderless blend)
	var mission_btn := Button.new()
	mission_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	mission_btn.custom_minimum_size = Vector2(208, 168)
	mission_btn.tooltip_text = "Click to browse servers and change map"
	var mission_normal := StyleBoxFlat.new()
	mission_normal.bg_color = Color(0, 0, 0, 0)
	mission_normal.set_border_width_all(0)
	mission_normal.set_corner_radius_all(6)
	var mission_hover := mission_normal.duplicate() as StyleBoxFlat
	mission_hover.bg_color = Color(1.0, 1.0, 1.0, 0.05)
	for st in ["normal", "focus"]:
		mission_btn.add_theme_stylebox_override(st, mission_normal)
	mission_btn.add_theme_stylebox_override("hover", mission_hover)
	mission_btn.add_theme_stylebox_override("pressed", mission_normal)
	mission_btn.pressed.connect(func() -> void:
		Audio.ui_btn_click()
		_switch_tab(FeatureTab.MULTIPLAYER)
	)
	rail.add_child(mission_btn)

	var m_pad := _margin(mission_btn, 12)
	m_pad.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var m_col := VBoxContainer.new()
	m_col.add_theme_constant_override("separation", 6)
	m_pad.add_child(m_col)

	var m_top := HBoxContainer.new()
	m_col.add_child(m_top)
	m_top.add_child(_mk_label("ACTIVE OPERATION", 11, WarUI.CYAN))
	m_top.add_spacer(false)
	m_top.add_child(_mk_label("EDIT ›", 11, WarUI.MUTED))

	var thumb_clip := PanelContainer.new()
	thumb_clip.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	thumb_clip.add_theme_stylebox_override("panel", WarUI.panel(WarUI.INSET, Color(1.0, 1.0, 1.0, 0.08), 0, 6))
	thumb_clip.custom_minimum_size = Vector2(0, 76)
	m_col.add_child(thumb_clip)
	_mission_thumb = TextureRect.new()
	_mission_thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_mission_thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_mission_thumb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mission_thumb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	thumb_clip.add_child(_mission_thumb)

	_mission_map_label = _mk_label("Industrial Zone", 14, WarUI.TEXT)
	_mission_map_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	m_col.add_child(_mission_map_label)
	_mission_mode_label = _mk_label("CONQUEST", 11, WarUI.ACCENT)
	m_col.add_child(_mission_mode_label)
	_make_interactive(mission_btn)

func _build_center_servers(parent: HBoxContainer) -> void:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var srv_style := StyleBoxFlat.new()
	srv_style.bg_color = Color(0.035, 0.051, 0.071, 0.72)
	srv_style.set_border_width_all(0)
	srv_style.set_corner_radius_all(8)
	panel.add_theme_stylebox_override("panel", srv_style)
	parent.add_child(panel)

	var pad := _margin(panel, 22)
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_theme_constant_override("separation", 14)
	pad.add_child(column)

	var room_header := HBoxContainer.new()
	room_header.add_theme_constant_override("separation", 12)
	room_header.add_child(_mk_label("OPERATIONS DIRECTORY", 16, WarUI.TEXT))
	_room_count = _mk_label("", 12, WarUI.CYAN)
	room_header.add_child(_room_count)
	room_header.add_spacer(false)
	refresh_btn = _button("REFRESH", refresh_rooms)
	refresh_btn.custom_minimum_size = Vector2(108, 36)
	WarUI.neumorphic_button(refresh_btn, false, 12)
	room_header.add_child(refresh_btn)
	column.add_child(room_header)

	var qm_panel := PanelContainer.new()
	qm_panel.add_theme_stylebox_override("panel", WarUI.neumorphic_panel(WarUI.INSET, 14, true))
	column.add_child(qm_panel)
	var qm_pad := _margin(qm_panel, 10)
	var quick_match := HBoxContainer.new()
	quick_match.add_theme_constant_override("separation", 14)
	qm_pad.add_child(quick_match)
	_queue_button = _button("QUICK MATCH", _toggle_quick_match)
	_queue_button.custom_minimum_size = Vector2(172, 40)
	WarUI.neumorphic_button(_queue_button, true, 12)
	quick_match.add_child(_queue_button)
	_queue_status = _mk_label("Join the next available Conquest battle automatically.", 13, WarUI.MUTED)
	_queue_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_queue_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_queue_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	quick_match.add_child(_queue_status)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(scroll)
	rooms_box = VBoxContainer.new()
	rooms_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rooms_box.add_theme_constant_override("separation", 10)
	scroll.add_child(rooms_box)

func _toggle_quick_match() -> void:
	if _match_queue == null or _lobby_adapter == null: return
	if _match_queue.active:
		_match_queue.stop()
		return
	_match_queue.start(_lobby_adapter._endpoint(), GameState.selected_map, GameState.username)

func _on_queue_status(message: String, active: bool) -> void:
	_queue_button.text = "CANCEL QUEUE" if active else "QUICK MATCH"
	_queue_status.text = message if not message.is_empty() else "Join the next available Conquest battle automatically."

func stop_quick_match() -> void:
	if is_instance_valid(_match_queue): _match_queue.stop()

func confirm_quick_match() -> void:
	if is_instance_valid(_match_queue) and _match_queue.active: _match_queue.confirm()

func _switch_tab(tab: int) -> void:
	current_tab = tab
	_home_page.visible = tab == FeatureTab.HOME
	_operator_page.visible = tab == FeatureTab.HOME
	_multiplayer_page.visible = tab == FeatureTab.MULTIPLAYER
	_settings_page.visible = tab == FeatureTab.SETTINGS
	for key in tab_buttons:
		var button: Button = tab_buttons[key]
		WarUI.neumorphic_tab(button, key == tab, 14)
	if tab == FeatureTab.HOME: _operator_page.refresh()
	if tab == FeatureTab.SETTINGS and drawer_content == null:
		var pad := _margin(_settings_page, 26)
		var scroll := ScrollContainer.new()
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		pad.add_child(scroll)
		var settings := VBoxContainer.new()
		settings.add_theme_constant_override("separation", 18)
		settings.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		scroll.add_child(settings)
		drawer_content = settings
		_build_settings_content()
	elif tab == FeatureTab.SETTINGS:
		_update_service_status()
	var active_page: Control = _home_page if tab == FeatureTab.HOME else (_multiplayer_page if tab == FeatureTab.MULTIPLAYER else _settings_page)
	if is_instance_valid(active_page):
		if _tab_tween and _tab_tween.is_valid():
			_tab_tween.kill()
		active_page.modulate.a = 0.0
		_tab_tween = create_tween()
		_tab_tween.tween_property(active_page, "modulate:a", 1.0, 0.16).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)

func _mode_label(mode: String) -> String:
	match mode:
		"CONQUEST": return "CONQUEST · A–D"
		"TDM": return "TEAM DEATHMATCH"
		_: return "FREE FOR ALL"

func _settings_card(title: String) -> VBoxContainer:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", WarUI.neumorphic_panel(WarUI.INSET.lightened(0.02), 14, true))
	drawer_content.add_child(card)
	var pad := _margin(card, 16)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	pad.add_child(col)
	col.add_child(_mk_label(title, 12, WarUI.CYAN))
	return col

func _build_settings_content() -> void:
	var top_hdr := HBoxContainer.new()
	drawer_content.add_child(top_hdr)
	top_hdr.add_child(_mk_label("SYSTEM & CONTROLS", 22, WarUI.TEXT))
	top_hdr.add_spacer(false)
	top_hdr.add_child(_mk_label("CHANGES SAVE AUTOMATICALLY", 12, WarUI.MUTED))

	var ctrl_card := _settings_card("FLIGHT & AIM SENSITIVITY")
	var sens_row := HBoxContainer.new()
	sens_row.add_theme_constant_override("separation", 14)
	ctrl_card.add_child(sens_row)
	var sensitivity := HSlider.new()
	sensitivity.min_value = 0.0005
	sensitivity.max_value = 0.006
	sensitivity.step = 0.0001
	sensitivity.value = GameState.BASE_SENSITIVITY
	sensitivity.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sensitivity.custom_minimum_size.y = 28
	var sens_val := _mk_label("%.4f" % GameState.BASE_SENSITIVITY, 14, WarUI.ACCENT)
	sens_val.custom_minimum_size.x = 64
	sens_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	sensitivity.value_changed.connect(func(value: float) -> void:
		GameState.BASE_SENSITIVITY = value
		sens_val.text = "%.4f" % value
		GameState.save_settings()
	)
	sens_row.add_child(sensitivity)
	sens_row.add_child(sens_val)

	var gfx_card := _settings_card("RENDER RESOLUTION & QUALITY")
	var quality_desc := _mk_label("", 14, WarUI.TEXT)
	gfx_card.add_child(quality_desc)

	var quality_row := HBoxContainer.new()
	quality_row.add_theme_constant_override("separation", 12)
	var q_btn_high := Button.new()
	var q_btn_ultra := Button.new()
	q_btn_high.custom_minimum_size = Vector2(180, 40)
	q_btn_ultra.custom_minimum_size = Vector2(180, 40)
	var update_quality_ui := func() -> void:
		if is_instance_valid(quality_desc):
			if OS.has_feature("web"):
				quality_desc.text = "NATIVE 3D · 2X MSAA" if GameState.graphics_quality == "ultra" else "1080P 3D PIXEL BUDGET · 2X MSAA · NATIVE UI"
			elif GameState.graphics_quality == "ultra":
				quality_desc.text = "100% NATIVE RESOLUTION · 4X MSAA · 4096 ULTRA SHADOWS"
			elif GameState.graphics_quality in ["low", "medium"]:
				quality_desc.text = "CUSTOM (%s) · 2X MSAA · BALANCED SHADOWS" % GameState.graphics_quality.to_upper()
			else:
				quality_desc.text = "100% NATIVE RESOLUTION · 2X MSAA · BALANCED SHADOWS"
		if is_instance_valid(q_btn_high) and is_instance_valid(q_btn_ultra):
			var is_ultra := GameState.graphics_quality == "ultra"
			q_btn_high.text = "BALANCED [HIGH]%s" % ("  ✓" if not is_ultra else "")
			q_btn_ultra.text = "ULTRA [MAX]%s" % ("  ✓" if is_ultra else "")
			WarUI.neumorphic_chassis_button(q_btn_high, not is_ultra, 12)
			WarUI.neumorphic_chassis_button(q_btn_ultra, is_ultra, 12)

	q_btn_high.pressed.connect(func() -> void:
		Audio.ui_btn_click()
		GameState.set_graphics_quality("high")
		update_quality_ui.call()
	)
	q_btn_ultra.pressed.connect(func() -> void:
		Audio.ui_btn_click()
		GameState.set_graphics_quality("ultra")
		update_quality_ui.call()
	)
	update_quality_ui.call()
	quality_row.add_child(q_btn_high)
	quality_row.add_child(q_btn_ultra)
	gfx_card.add_child(quality_row)

	var perf_card := _settings_card("THERMAL & PERFORMANCE PROFILE")
	if OS.has_feature("web"):
		perf_card.add_child(_mk_label("BROWSER VSYNC (MANAGED BY DISPLAY REFRESH)", 14, WarUI.TEXT))
	else:
		var fps_row := HBoxContainer.new()
		fps_row.add_theme_constant_override("separation", 12)
		var fps_btn_60 := Button.new()
		var fps_btn_120 := Button.new()
		fps_btn_60.custom_minimum_size = Vector2(180, 40)
		fps_btn_120.custom_minimum_size = Vector2(180, 40)
		var update_fps_buttons := func() -> void:
			if is_instance_valid(fps_btn_60) and is_instance_valid(fps_btn_120):
				fps_btn_60.text = "60 FPS  [COOL]%s" % ("  ✓" if GameState.target_fps == 60 else "")
				fps_btn_120.text = "120 FPS  [MAX]%s" % ("  ✓" if GameState.target_fps == 120 else "")
				WarUI.neumorphic_chassis_button(fps_btn_60, GameState.target_fps == 60, 12)
				WarUI.neumorphic_chassis_button(fps_btn_120, GameState.target_fps == 120, 12)
		fps_btn_60.pressed.connect(func() -> void:
			Audio.ui_btn_click()
			GameState.set_target_fps(60)
			update_fps_buttons.call()
		)
		fps_btn_120.pressed.connect(func() -> void:
			Audio.ui_btn_click()
			GameState.set_target_fps(120)
			update_fps_buttons.call()
		)
		update_fps_buttons.call()
		fps_row.add_child(fps_btn_60)
		fps_row.add_child(fps_btn_120)
		perf_card.add_child(fps_row)

	var net_card := _settings_card("ONLINE SERVICE & CONTROLS")
	_service_status_label = _mk_label(status_pill.text, 15, WarUI.TEXT)
	net_card.add_child(_service_status_label)
	_server_endpoint_label = _mk_label("", 13, WarUI.CYAN)
	net_card.add_child(_server_endpoint_label)
	_update_service_status()
	net_card.add_child(HSeparator.new())
	var key_grid := GridContainer.new()
	key_grid.columns = 2
	key_grid.add_theme_constant_override("h_separation", 24)
	key_grid.add_theme_constant_override("v_separation", 6)
	net_card.add_child(key_grid)
	for text in [
		"WASD · Flight / Drive", "SPACE / CTRL · Ascend / Descend",
		"SHIFT · Boost / Sprint", "RMB / V · Aim / Optics",
		"R · Reload", "G · Grenade   C/X · Smoke",
		"M · Tactical Map (Conquest)", "TAB · Scoreboard   ESC · Pause"
	]:
		key_grid.add_child(_mk_label(text, 13, WarUI.MUTED))

func _build_bottom_bar(parent: VBoxContainer) -> void:
	var footer := HBoxContainer.new()
	footer.custom_minimum_size.y = 62
	footer.add_theme_constant_override("separation", 12)
	parent.add_child(footer)
	footer.add_child(_button("+ CREATE MATCH", _open_create_server_modal))
	footer.add_child(_button("INVITE", func() -> void:
		CrazySDK.request_invite_link(GameState.room_id, GameState.selected_map)
	))
	var selection := VBoxContainer.new()
	selection.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	selection.alignment = BoxContainer.ALIGNMENT_CENTER
	selected_server_label = _mk_label("", 14)
	selection.add_child(selected_server_label)
	selection.add_child(_mk_label("Online servers include AI and human players", 12, WarUI.MUTED))
	footer.add_child(selection)
	join_btn = _button("DEPLOY DRONE  ›", func() -> void:
		GameState.practice_mode = false
		deploy_requested.emit()
	)
	join_btn.custom_minimum_size = Vector2(206, 56)
	WarUI.primary(join_btn)
	footer.add_child(join_btn)

func _on_window_resized() -> void:
	if not is_instance_valid(root): return
	if is_instance_valid(create_modal) and create_modal.visible:
		create_modal.position = (root.size - create_modal.size) * 0.5

func _render_servers() -> void:
	for child in rooms_box.get_children():
		rooms_box.remove_child(child)
		child.queue_free()
	_room_count.text = "%d ACTIVE" % _server_list.size()
	for room in _server_list:
		var id := String(room.get("id", ""))
		var map_id := String(room.get("map", "industrial"))
		var selected := id == GameState.room_id
		var card := _button("", func() -> void: _select_server(room))
		card.custom_minimum_size.y = 78
		if selected:
			var sel_style := WarUI.neumorphic_style("pressed", 14)
			sel_style.bg_color = Color("0e1a22")
			sel_style.border_color = WarUI.CYAN
			sel_style.border_width_left = 4
			card.add_theme_stylebox_override("normal", sel_style)
			card.add_theme_stylebox_override("hover", sel_style)
		else:
			card.add_theme_stylebox_override("normal", WarUI.neumorphic_style("normal", 14))
		var content := _margin(card, 12)
		content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 14)
		content.add_child(row)
		var thumb_frame := PanelContainer.new()
		thumb_frame.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
		thumb_frame.add_theme_stylebox_override("panel", WarUI.panel(WarUI.INSET, WarUI.LINE, 0, 8))
		thumb_frame.custom_minimum_size = Vector2(96, 54)
		row.add_child(thumb_frame)
		var picture := TextureRect.new()
		picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		picture.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		picture.size_flags_vertical = Control.SIZE_EXPAND_FILL
		picture.texture = _map_texture(map_id)
		thumb_frame.add_child(picture)
		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.alignment = BoxContainer.ALIGNMENT_CENTER
		info.add_theme_constant_override("separation", 2)
		row.add_child(info)
		var title := _mk_label(String(room.get("name", "Public Conquest")), 16, WarUI.CYAN if selected else WarUI.TEXT)
		title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		info.add_child(title)
		var subtitle := "%s  ·  %s" % [String(MAP_NAMES.get(map_id, map_id)), _mode_label(String(room.get("mode", "CONQUEST")))]
		info.add_child(_mk_label(subtitle, 12, WarUI.MUTED))
		var count := int(room.get("playerCount", 0))
		var occupancy := _mk_label("%d / %d" % [count, int(room.get("capacity", 64))], 14, WarUI.ACCENT if selected else WarUI.MUTED)
		occupancy.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		row.add_child(occupancy)
		_make_interactive(card)
		rooms_box.add_child(card)

func _map_texture(map_id: String) -> Texture2D:
	var path := "res://assets/ui/maps/" + map_id + ".png"
	if not ResourceLoader.exists(path): path = "res://assets/ui/maps/industrial.png"
	return load(path) as Texture2D if ResourceLoader.exists(path) else null

func _select_server(room: Dictionary) -> void:
	GameState.practice_mode = false
	GameState.room_id = String(room.get("id", "industrial-public"))
	GameState.selected_map = String(room.get("map", "industrial"))
	GameState.selected_time = String(room.get("timeOfDay", "noon"))
	GameState.selected_mode = String(room.get("mode", "FFA"))
	_selected_room_id = GameState.room_id
	_update_footer_selection()
	_render_servers()

func _update_footer_selection() -> void:
	var map_id := GameState.selected_map
	var map_name := String(MAP_NAMES.get(map_id, map_id))
	var mode_text := _mode_label(GameState.selected_mode)
	if is_instance_valid(_mission_map_label):
		_mission_map_label.text = map_name
	if is_instance_valid(_mission_mode_label):
		_mission_mode_label.text = mode_text
	if is_instance_valid(_mission_thumb):
		_mission_thumb.texture = _map_texture(map_id)
	if not is_instance_valid(join_btn): return
	selected_server_label.text = map_name + "  /  " + mode_text
	join_btn.disabled = not _server_online and not (_lobby_adapter != null and _lobby_adapter.available)
	join_btn.text = "DEPLOY DRONE  ›"
	join_btn.tooltip_text = "Waiting for the online service." if not _server_online else "Join the selected match"

func _api_request(path: String, callback: Callable, method: int = HTTPClient.METHOD_GET, payload: String = "", auth_token: String = "") -> void:
	var request := HTTPRequest.new()
	request.timeout = 4.0
	add_child(request)
	request.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
		request.queue_free()
		var data: Variant = null
		if result == HTTPRequest.RESULT_SUCCESS and not body.is_empty():
			var json := JSON.new()
			if json.parse(body.get_string_from_utf8()) == OK: data = json.data
		callback.call(code if result == HTTPRequest.RESULT_SUCCESS else 0, data)
	)
	var url := GameState.colyseus_http_url(path, "" if OS.has_feature("web") else GameState.server_host)
	var headers := PackedStringArray(["Content-Type: application/json"])
	if not auth_token.is_empty():
		headers.append("Authorization: Bearer " + auth_token)
	var error := request.request(url, headers, method, payload)
	if error != OK:
		request.queue_free()
		callback.call(0, null)

func _check_local_server() -> void:
	if OS.has_feature("web"): return
	# Check if local development server is running on 127.0.0.1:8081
	var req := HTTPRequest.new()
	req.timeout = 1.5
	add_child(req)
	req.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
		req.queue_free()
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			GameState.server_host = "127.0.0.1:8081"
			if _lobby_adapter != null:
				_lobby_adapter.stop()
				_lobby_adapter.start()
			_probe_server()
			refresh_rooms()
	)
	req.request("http://127.0.0.1:8081/healthcheck")

func _probe_server() -> void:
	_api_request("/healthcheck", func(code: int, _data: Variant) -> void:
		_server_online = code == 200
		var is_local := GameState.server_host.begins_with("127.") or GameState.server_host.begins_with("localhost")
		var host_tag := " [LOCAL]" if is_local else " [CLOUD]"
		status_pill.text = ("LIVE LOBBY" if _lobby_adapter != null and _lobby_adapter.available else ("SERVICE ONLINE" if _server_online else "SERVICE UNAVAILABLE")) + host_tag
		status_pill.tooltip_text = GameState.server_host
		status_pill.add_theme_color_override("font_color", WarUI.SUCCESS if _server_online or (_lobby_adapter != null and _lobby_adapter.available) else WarUI.MUTED)
		_update_service_status()
		_update_footer_selection()
		_render_servers()
		if _server_online and _lobby_adapter != null:
			_lobby_adapter.ensure_admission(func(_token: String, _err: Variant) -> void: pass)
		_try_auto_join_invite()
	)

func _on_crazy_invite(room_id: String, map_id: String) -> void:
	_apply_invite_selection(room_id, map_id)
	CrazySDK.consume_invite_params()
	_try_auto_join_invite()

func _apply_invite_selection(room_id: String, map_id: String) -> void:
	var clean_room := room_id.strip_edges()
	var clean_map := map_id.strip_edges().to_lower()
	if not clean_map.is_empty() and clean_map in PLAYABLE_MAPS:
		GameState.selected_map = clean_map
	if not clean_room.is_empty():
		GameState.practice_mode = false
		GameState.room_id = clean_room
		_selected_room_id = clean_room
		_pending_invite_auto_join = true
		if is_instance_valid(_mission_map_label):
			_update_footer_selection()
		_show_toast("Invite room loaded: %s" % clean_room)

func _try_auto_join_invite() -> void:
	if not _pending_invite_auto_join or not visible:
		return
	var service_ready: bool = _server_online or (_lobby_adapter != null and bool(_lobby_adapter.available))
	if not service_ready:
		return
	_pending_invite_auto_join = false
	GameState.practice_mode = false
	deploy_requested.emit()

func _on_invite_link_ready(url: String, error: String) -> void:
	if not error.is_empty() or url.is_empty():
		_show_toast("Invite links are active on CrazyGames multiplayer.", false)
		return
	DisplayServer.clipboard_set(url)
	_show_toast("Invite link copied to clipboard.")

func refresh_rooms() -> void:
	if _lobby_adapter != null and _lobby_adapter.available:
		_lobby_adapter.request_refresh()
		return
	if _refreshing: return
	_refreshing = true
	_api_request("/api/rooms", func(code: int, data: Variant) -> void:
		_refreshing = false
		if _lobby_adapter != null and _lobby_adapter.available:
			return
		_server_list = data.get("rooms", []) if code == 200 and data is Dictionary else []
		_server_list = _server_list.filter(func(room: Dictionary) -> bool: return room.get("map", "") in PLAYABLE_MAPS)
		if _server_list.is_empty():
			for id in PLAYABLE_MAPS:
				_server_list.append({"id":id + "-public", "name":"Public Conquest", "map":id, "mode":"CONQUEST", "timeOfDay":"dusk", "playerCount":0, "botCount":0, "capacity":64})
		for room in _server_list:
			if String(room.get("id", "")) == GameState.room_id:
				GameState.selected_mode = String(room.get("mode", "FFA"))
				GameState.selected_time = String(room.get("timeOfDay", "noon"))
		_update_footer_selection()
		_render_servers()
	)

func _update_service_status() -> void:
	var ws_endpoint := GameState.colyseus_ws_endpoint()
	var http_endpoint := GameState.colyseus_http_url("")
	var active_host := GameState.server_host
	if OS.has_feature("web"):
		var web_cfg := GameState.current_web_backend()
		if not web_cfg.is_empty():
			active_host = String(web_cfg.get("host", active_host))
	if is_instance_valid(_service_status_label):
		_service_status_label.text = status_pill.text
		_service_status_label.add_theme_color_override("font_color", WarUI.SUCCESS if _server_online or (_lobby_adapter != null and _lobby_adapter.available) else WarUI.MUTED)
	if is_instance_valid(_server_endpoint_label):
		var conn_verb := "CONNECTED TO" if (_server_online or (_lobby_adapter != null and _lobby_adapter.available)) else "TARGET SERVER"
		_server_endpoint_label.text = "%s: %s   ·   %s   (%s)" % [conn_verb, active_host, http_endpoint, ws_endpoint]
	if is_instance_valid(status_pill):
		status_pill.tooltip_text = "%s (%s)" % [active_host, ws_endpoint]

func _on_lobby_availability(is_available: bool) -> void:
	if is_available:
		status_pill.text = "LIVE LOBBY"
		status_pill.add_theme_color_override("font_color", WarUI.SUCCESS)
		_probe_t = 0.0
		_try_auto_join_invite()
	else:
		_live_room_cache.clear()
		_server_list.clear()
		status_pill.text = "SERVICE ONLINE" if _server_online else "SERVICE UNAVAILABLE"
		refresh_rooms()
		_render_http_fallback()
	_update_service_status()
	_update_footer_selection()

func _on_lobby_listing(payload: Variant) -> void:
	if not payload is Array:
		return
	if payload.size() == 3 and payload[0] == "+":
		var item: Dictionary = payload[2] if payload[2] is Dictionary else {}
		var metadata: Dictionary = item.get("metadata", {}) if item.get("metadata", {}) is Dictionary else {}
		_live_room_cache[String(metadata.get("room", item.get("roomId", payload[1])))] = item
	elif payload.size() == 2 and payload[0] == "-":
		for key in _live_room_cache.keys():
			var cached: Dictionary = _live_room_cache[key]
			if String(cached.get("roomId", "")) == String(payload[1]):
				_live_room_cache.erase(key)
	else:
		_live_room_cache.clear()
		for item in payload:
			if not item is Dictionary:
				continue
			var metadata: Dictionary = item.get("metadata", {}) if item.get("metadata", {}) is Dictionary else {}
			var logical_id: String = String(metadata.get("room", item.get("roomId", "")))
			if not logical_id.is_empty():
				_live_room_cache[logical_id] = item
	_server_list = _compose_live_rooms()
	_sync_selected_room()
	_update_footer_selection()
	_render_servers()

func _compose_live_rooms() -> Array:
	var rooms: Array = []
	var listed := {}
	for map_id in PLAYABLE_MAPS:
		var logical_id: String = String(map_id) + "-public"
		var live_entry: Dictionary = _live_room_cache.get(logical_id, {})
		var metadata: Dictionary = live_entry.get("metadata", {}) if live_entry.get("metadata", {}) is Dictionary else {}
		var preset := {"id": logical_id, "name": "Public Conquest", "map": map_id, "mode": "CONQUEST", "timeOfDay": "dusk", "playerCount": 0, "botCount": 0, "capacity": 64}
		if not live_entry.is_empty():
			preset.merge(_listing_entry(live_entry, metadata, logical_id), true)
		rooms.append(preset)
		listed[logical_id] = true
	for logical_id in _live_room_cache:
		if listed.has(logical_id):
			continue
		var live_entry: Dictionary = _live_room_cache[logical_id]
		var metadata: Dictionary = live_entry.get("metadata", {}) if live_entry.get("metadata", {}) is Dictionary else {}
		var entry := _listing_entry(live_entry, metadata, String(logical_id))
		if String(entry.get("map", "")) in PLAYABLE_MAPS:
			rooms.append(entry)
	return rooms

func _listing_entry(listing: Dictionary, metadata: Dictionary, logical_id: String) -> Dictionary:
	return {"id": logical_id, "name": String(metadata.get("name", listing.get("name", logical_id))),
		"map": String(metadata.get("map", "industrial")), "mode": String(metadata.get("mode", "FFA")),
		"timeOfDay": String(metadata.get("timeOfDay", "dusk")), "playerCount": int(metadata.get("playerCount", listing.get("clients", 0))),
		"botCount": int(metadata.get("botCount", 0)), "capacity": int(metadata.get("capacity", listing.get("maxClients", 64)))}

func _sync_selected_room() -> void:
	for room in _server_list:
		if String(room.get("id", "")) == GameState.room_id:
			GameState.selected_mode = String(room.get("mode", "FFA"))
			GameState.selected_time = String(room.get("timeOfDay", "dusk"))
			return

func _render_http_fallback() -> void:
	if _lobby_adapter != null and _lobby_adapter.available:
		return
	if _server_list.is_empty():
		for id in PLAYABLE_MAPS:
			_server_list.append({"id":id + "-public", "name":"Public Conquest", "map":id, "mode":"CONQUEST", "timeOfDay":"dusk"})
	_update_footer_selection()
	_render_servers()

func _execute_create_server() -> void:
	var match_name := create_name_edit.text.strip_edges()
	if match_name.is_empty(): match_name = GameState.username + "'s Match"
	create_modal.visible = false
	if true:
		if _lobby_adapter == null:
			_show_toast("Could not verify your session. Check the service and try again.", false)
			return
		_lobby_adapter.ensure_admission(func(token: String, error: Variant) -> void:
			if error != null or token.is_empty():
				if _is_local_editor_fixture() and error is Dictionary and int(error.get("code", 0)) == 404:
					_post_create_server(match_name)
					return
				_show_toast("Could not verify your session. Check the service and try again.", false)
				return
			_post_create_server(match_name, token)
		)
	else:
		_post_create_server(match_name)

func _is_local_editor_fixture() -> bool:
	if not Engine.is_editor_hint():
		return false
	var host := GameState.server_host.trim_prefix("https://").trim_prefix("http://").trim_prefix("wss://").trim_prefix("ws://")
	return host.begins_with("localhost") or host.begins_with("127.") or host.begins_with("[::1]") or host.begins_with("::1")

func _post_create_server(match_name: String, auth_token: String = "") -> void:
	_api_request("/api/rooms", func(code: int, data: Variant) -> void:
		if code != 201 or not data is Dictionary or not data.has("room_id"):
			_show_toast("Match could not be created. Check the service and try again.", false)
			return
		GameState.room_id = String(data["room_id"])
		GameState.selected_map = create_map_id
		GameState.selected_time = create_time_id
		GameState.selected_mode = create_mode_id
		_selected_room_id = GameState.room_id
		_update_footer_selection()
		refresh_rooms()
		_show_toast("Match created. Ready to deploy.")
	, HTTPClient.METHOD_POST, JSON.stringify({"name":match_name, "map":create_map_id, "mode":create_mode_id, "timeOfDay":create_time_id}), auth_token)

func _build_create_server_modal() -> void:
	_build_create_server_modal_impl()

func _close_create_server_modal() -> void:
	if is_instance_valid(create_modal):
		create_modal.visible = false
	if is_instance_valid(_modal_scrim):
		_modal_scrim.visible = false

func _build_create_server_modal_impl() -> void:
	_modal_scrim = ColorRect.new()
	_modal_scrim.color = Color(0.02, 0.03, 0.05, 0.72)
	_modal_scrim.visible = false
	_modal_scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_modal_scrim.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			_close_create_server_modal()
	)
	root.add_child(_modal_scrim)

	create_modal = PanelContainer.new()
	create_modal.set_anchors_preset(Control.PRESET_CENTER)
	create_modal.grow_horizontal = Control.GROW_DIRECTION_BOTH
	create_modal.grow_vertical = Control.GROW_DIRECTION_BOTH
	create_modal.custom_minimum_size = Vector2(520, 480)
	create_modal.visible = false
	create_modal.add_theme_stylebox_override("panel", WarUI.neumorphic_panel(WarUI.PANEL, 20))
	root.add_child(create_modal)
	WarUI.decorate(create_modal, WarUI.CYAN)
	
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", 24)
	m.add_theme_constant_override("margin_right", 24)
	m.add_theme_constant_override("margin_top", 20)
	m.add_theme_constant_override("margin_bottom", 20)
	create_modal.add_child(m)
	
	var mv := VBoxContainer.new()
	mv.add_theme_constant_override("separation", 12)
	m.add_child(mv)
	
	var title_row := HBoxContainer.new()
	title_row.add_child(_mk_label("CREATE A MATCH", 18, WarUI.CYAN))
	title_row.add_spacer(false)
	var x_btn := _button("CLOSE", _close_create_server_modal)
	x_btn.custom_minimum_size = Vector2(78, 32)
	WarUI.neumorphic_button(x_btn, false, 10)
	title_row.add_child(x_btn)
	mv.add_child(title_row)
	
	mv.add_child(_mk_label("MATCH NAME", 12, WarUI.MUTED))
	create_name_edit = LineEdit.new()
	create_name_edit.text = "%s's Match" % GameState.username
	create_name_edit.custom_minimum_size = Vector2(0, 38)
	mv.add_child(create_name_edit)
	
	mv.add_child(_mk_label("CHOOSE BATTLEFIELD", 12, WarUI.MUTED))
	var maps := []
	for id in PLAYABLE_MAPS: maps.append({"id":id,"name":String(MAP_NAMES[id]).to_upper()})
	var map_grid := GridContainer.new()
	map_grid.columns = 3
	map_grid.add_theme_constant_override("h_separation", 8)
	map_grid.add_theme_constant_override("v_separation", 8)
	for mp in maps:
		var mid: String = mp["id"]
		var btn := Button.new()
		btn.text = mp["name"]
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0, 36)
		btn.mouse_entered.connect(func() -> void: Audio.ui_btn_hover())
		btn.pressed.connect(func() -> void:
			Audio.ui_btn_click()
			create_map_id = mid
			_update_create_modal_highlights()
		)
		_make_interactive(btn)
		map_grid.add_child(btn)
		create_map_btns[mid] = btn
	mv.add_child(map_grid)
	
	mv.add_child(_mk_label("OPERATION MODE", 12, WarUI.MUTED))
	var mode_row := HBoxContainer.new()
	mode_row.add_theme_constant_override("separation", 8)
	for md in [{"id": "FFA", "name": "FREE FOR ALL"}, {"id": "TDM", "name": "TEAM DEATHMATCH"}, {"id": "CONQUEST", "name": "CONQUEST · A–D"}]:
		var mid: String = md["id"]
		var btn := Button.new()
		btn.text = md["name"]
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(0, 36)
		btn.mouse_entered.connect(func() -> void: Audio.ui_btn_hover())
		btn.pressed.connect(func() -> void:
			Audio.ui_btn_click()
			create_mode_id = mid
			_update_create_modal_highlights()
		)
		_make_interactive(btn)
		mode_row.add_child(btn)
		create_mode_btns[mid] = btn
	mv.add_child(mode_row)
	mv.add_child(_mk_label("TIME OF DAY", 12, WarUI.MUTED))
	var time_select := OptionButton.new()
	WarUI.style_option_button(time_select)
	for id in GameState.TIMES:
		time_select.add_item(GameState.time_label(id))
		time_select.set_item_metadata(time_select.item_count - 1, id)
	time_select.select(1)
	time_select.item_selected.connect(func(index: int) -> void: create_time_id = time_select.get_item_metadata(index))
	mv.add_child(time_select)
	
	mv.add_spacer(false)
	
	var act_row := HBoxContainer.new()
	act_row.add_theme_constant_override("separation", 12)
	
	var cancel_btn := _button("CANCEL", _close_create_server_modal)
	cancel_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cancel_btn.custom_minimum_size = Vector2(0, 44)
	WarUI.neumorphic_button(cancel_btn, false, 14)
	act_row.add_child(cancel_btn)
	
	var launch_btn := _button("CREATE MATCH  ›", func() -> void:
		_close_create_server_modal()
		_execute_create_server()
	)
	launch_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	launch_btn.custom_minimum_size = Vector2(0, 44)
	WarUI.primary(launch_btn)
	act_row.add_child(launch_btn)
	mv.add_child(act_row)
	
	_update_create_modal_highlights()

func _open_create_server_modal() -> void:
	if is_instance_valid(create_name_edit):
		create_name_edit.text = "%s's Match" % GameState.username
	if is_instance_valid(_modal_scrim):
		_modal_scrim.visible = true
	create_modal.visible = true
	create_modal.position = (root.size - create_modal.size) * 0.5
	create_modal.pivot_offset = create_modal.size * 0.5
	create_modal.scale = Vector2(0.96, 0.96)
	create_modal.modulate.a = 0.0
	if _modal_tween and _modal_tween.is_valid():
		_modal_tween.kill()
	_modal_tween = create_tween().set_parallel(true)
	_modal_tween.tween_property(create_modal, "scale", Vector2.ONE, 0.14).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_modal_tween.tween_property(create_modal, "modulate:a", 1.0, 0.14).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_update_create_modal_highlights()

func _update_create_modal_highlights() -> void:
	for mid in create_map_btns:
		var btn: Button = create_map_btns[mid]
		WarUI.neumorphic_chassis_button(btn, mid == create_map_id, 10)
		btn.add_theme_font_size_override("font_size", 13)
	for mid in create_mode_btns:
		var btn: Button = create_mode_btns[mid]
		WarUI.neumorphic_chassis_button(btn, mid == create_mode_id, 10)
		btn.add_theme_font_size_override("font_size", 13)


func _build_toast_banner() -> void:
	toast_panel = PanelContainer.new()
	toast_panel.set_anchors_preset(Control.PRESET_TOP_WIDE)
	toast_panel.offset_left = 60
	toast_panel.offset_right = -60
	toast_panel.offset_top = -60
	toast_panel.custom_minimum_size = Vector2(0, 44)
	toast_panel.visible = false
	toast_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	toast_panel.add_theme_stylebox_override("panel", _style_panel(Color(0.12, 0.22, 0.16, 0.98), Color(0.25, 0.95, 0.45), 6, 2))
	root.add_child(toast_panel)
	
	toast_label = _mk_label("MAP CREATED", 12, Color(0.3, 1.0, 0.5))
	toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	toast_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	toast_panel.add_child(toast_label)

func _show_toast(msg: String, is_success: bool = true) -> void:
	if not is_instance_valid(toast_panel):
		return
	toast_label.text = msg
	var bg_col := Color(0.10, 0.22, 0.15, 0.98) if is_success else Color(0.25, 0.10, 0.10, 0.98)
	var border_col := Color(0.25, 0.95, 0.45) if is_success else Color(0.95, 0.3, 0.25)
	toast_panel.add_theme_stylebox_override("panel", _style_panel(bg_col, border_col, 6, 2))
	
	if toast_tween and toast_tween.is_valid():
		toast_tween.kill()
		
	toast_panel.visible = true
	toast_panel.offset_top = -60
	toast_tween = create_tween()
	toast_tween.tween_property(toast_panel, "offset_top", 10.0, 0.3).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	toast_tween.tween_interval(2.8)
	toast_tween.tween_property(toast_panel, "offset_top", -60.0, 0.4).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN)
	toast_tween.tween_callback(func() -> void:
		if is_instance_valid(toast_panel):
			toast_panel.visible = false
	)

# ==============================================================================
# SERVER PROBING & REFRESH
# ==============================================================================
