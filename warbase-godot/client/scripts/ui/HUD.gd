class_name WarHUD
extends CanvasLayer
## AAA In-game Tactical HUD.
## Ported from Babylon GUI overlays + SwiftUI HUDView with best Godot 4.3+ practices:
## Custom-drawn military sniper reticle, directional damage indicators, pulsing low-health vignette,
## dynamic crosshairs, animated hitmarkers, killfeed, responsive scoreboard, and pause settings.

signal redeploy_pressed
signal deploy_pressed
signal resume_pressed
signal quit_pressed
signal scoreboard_closed
signal chat_submitted(text: String, channel: String)
signal chat_closed

var _connection_status: Label
var _preflight_layer: Control
var _preflight_header: Label
var _preflight_title: Label
var _preflight_sub: Label
var _preflight_stage_label: Label
var _preflight_bar_fill: ColorRect
var _preflight_active := false

func set_connection_status(message: String) -> void:
	if not is_instance_valid(_connection_status): return
	_connection_status.text = message
	_connection_status.visible = not message.is_empty()

func _build_preflight_ui() -> void:
	_preflight_layer = Control.new()
	_preflight_layer.name = "PreflightDeployment"
	_preflight_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_preflight_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	_preflight_layer.z_index = 25
	_preflight_layer.visible = false
	add_child(_preflight_layer)
	
	var bg := ColorRect.new()
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.02, 0.035, 0.05, 0.94)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_preflight_layer.add_child(bg)
	
	var center_box := CenterContainer.new()
	center_box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_preflight_layer.add_child(center_box)
	
	var card := VBoxContainer.new()
	card.custom_minimum_size = Vector2(520, 260)
	card.add_theme_constant_override("separation", 14)
	card.alignment = BoxContainer.ALIGNMENT_CENTER
	center_box.add_child(card)
	
	_preflight_header = _mk_label("WARBOTS // TACTICAL DEPLOYMENT", 13, WarUI.ACCENT)
	_preflight_header.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	card.add_child(_preflight_header)
	
	_preflight_title = _mk_label("OPERATION: THEATER", 26, WarUI.TEXT)
	_preflight_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	card.add_child(_preflight_title)
	
	_preflight_sub = _mk_label("MODE: CONQUEST  ·  CHASSIS: TRACKED", 14, WarUI.MUTED)
	_preflight_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	card.add_child(_preflight_sub)
	
	var track := ColorRect.new()
	track.custom_minimum_size = Vector2(480, 4)
	track.color = Color(0.12, 0.16, 0.22, 0.8)
	card.add_child(track)
	
	_preflight_bar_fill = ColorRect.new()
	_preflight_bar_fill.size = Vector2(160, 4)
	_preflight_bar_fill.color = WarUI.ACCENT
	track.add_child(_preflight_bar_fill)
	
	_preflight_stage_label = _mk_label("[1/3] SATCOM LINKED — ESTABLISHING TELEMETRY...", 13, WarUI.ACCENT)
	_preflight_stage_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	card.add_child(_preflight_stage_label)

func show_preflight_deployment(map_name: String, mode: String, chassis: String) -> void:
	if not is_instance_valid(_preflight_layer): return
	_preflight_active = true
	_preflight_layer.modulate.a = 1.0
	_preflight_layer.visible = true
	var map_display := map_name.replace("_", " ").to_upper()
	if is_instance_valid(_preflight_title):
		_preflight_title.text = "OPERATION: %s" % map_display
	if is_instance_valid(_preflight_sub):
		_preflight_sub.text = "MODE: %s  ·  CHASSIS: %s" % [mode.to_upper(), chassis.to_upper()]
	set_preflight_stage(1, "SATCOM LINKED — ESTABLISHING TELEMETRY...")

func set_preflight_stage(stage: int, status_text: String) -> void:
	if not is_instance_valid(_preflight_stage_label) or not _preflight_active: return
	_preflight_stage_label.text = "[%d/3] %s" % [stage, status_text]
	if is_instance_valid(_preflight_bar_fill):
		var target_w := (480.0 / 3.0) * float(stage)
		var tw := create_tween()
		tw.tween_property(_preflight_bar_fill, "size:x", target_w, 0.25).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)

func hide_preflight_deployment(instant := false) -> void:
	if not is_instance_valid(_preflight_layer) or not _preflight_layer.visible: return
	_preflight_active = false
	if instant or DisplayServer.get_name() == "headless" or OS.has_feature("test"):
		_preflight_layer.visible = false
		return
	if is_instance_valid(_preflight_stage_label):
		_preflight_stage_label.text = "[✓] BATTLESPACE SYNCHRONIZED — LINK ESTABLISHED"
		_preflight_stage_label.add_theme_color_override("font_color", Color("2fe080"))
	if is_instance_valid(_preflight_bar_fill):
		_preflight_bar_fill.size.x = 480.0
		_preflight_bar_fill.color = Color("2fe080")
	var tw := create_tween()
	tw.tween_property(_preflight_layer, "modulate:a", 0.0, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.finished.connect(func() -> void:
		if is_instance_valid(_preflight_layer):
			_preflight_layer.visible = false
	)

var _menu_scrim: ColorRect
var _controls_hint: Label
var cross_dot: ColorRect
var cross_lines: Array[ColorRect] = []
var hitmarker: Label
var hitmarker_scale: float = 1.0
var health_bar: ProgressBar
var health_label: Label
var _hull_critical_label: Label
var chassis_armor_label: Label
var equipment_label: Label
var killfeed_box: VBoxContainer
var score_label: Label
var objective_strip: HBoxContainer
var objective_labels: Array[Label] = []
var _sensor_reticle: DroneSensorReticle
var _missile_guidance_hud: DroneMissileGuidanceHUD
var _thermal_feed: ColorRect
var _cinematic_lens: ColorRect
var _payload_cards: Array[Dictionary] = []
var _fire_mode_label: Label
var _thumbnail_material := CanvasItemMaterial.new()
var death_panel: PanelContainer
var death_label: Label
var killer_card: HBoxContainer
var killer_detail: Label
var killer_viewport: SubViewport
var killer_drone: Node3D
var respawn_label: Label
var _redeploy_actions: HBoxContainer
var _redeploy_button: Button
var _editor_deploy_button: Button
var _drone_editor: PanelContainer
var _editor_preview: Control
var _redeploy_seconds := 3
var _redeploy_pending := false
var pause_panel: PanelContainer
var board_panel: PanelContainer
var board_list: VBoxContainer
var audit_box: VBoxContainer
var _audit_lbl_status: Label
var _audit_lbl_frame: Label
var _audit_lbl_render: Label
var _audit_lbl_memory: Label
var _audit_lbl_physics: Label
var _audit_lbl_verdict: Label
var _current_ping := 0
var _audit_timer := 0.0
var ping_label: Label
var fps_label: Label
var optic_label: Label
var player_header_label: Label
var match_info_label: Label
var drone_telemetry_label: Label
var low_hp_vignette: ColorRect
var damage_overlay: Control
var _tactical_radar: TacticalRadar
var _compass_ribbon: CompassRibbon
var _missile_alert_box: PanelContainer
var _missile_alert_label: Label
var _missile_lock_timer := 0.0
var _active_missile_threats := {} # missile_id: int -> Dictionary { "dist": int, "dir": Vector3, "timer": float }
var _low_hull_alarm_timer := 0.0
var _radio_chatter: RadioChatter
var _ability_name_label: Label
var _ability_status_label: Label
var _ability_bar: ProgressBar

var _hit_t := 0.0
var _feed: Array = []
var _radar_contacts: Array[Dictionary] = []
var _damage_arcs: Array = []
var _hurt_flash_t := 0.0
var _low_hp_pulse := 0.0
var _fps_timer := 0.0
var _hud_canvas_t := 0.0
var _cached_hp := -999
var _cached_max_hp := -999
var _cached_alt := -999
var _cached_spd := -999
var _cached_crosshair_key := ""
var _scoreboard_timer := 0.0
var _scoreboard_built := false
var _sb_a_score_lbl: Label
var _sb_b_score_lbl: Label
var _sb_a_stats_lbl: Label
var _sb_b_stats_lbl: Label
var _sb_a_list: VBoxContainer
var _sb_b_list: VBoxContainer
var _sb_a_empty_lbl: Label
var _sb_b_empty_lbl: Label
var _sb_rows: Dictionary = {}
var _sb_team_a_order: Array[String] = []
var _sb_team_b_order: Array[String] = []
var _sb_a_kills_cached := -1
var _sb_b_kills_cached := -1
var _sb_a_count_cached := -1
var _sb_b_count_cached := -1

const MAX_CHAT_ENTRIES := 16
const MAX_CHAT_VISIBLE_IDLE := 5
const MAX_CHAT_VISIBLE_OPEN := 8
const CHAT_IDLE_FADE_MS := 8500
var _chat_root: VBoxContainer
var _chat_history_panel: PanelContainer
var _chat_list: VBoxContainer
var _chat_input_bar: PanelContainer
var _chat_channel_btn: Button
var _chat_input: LineEdit
var _chat_open := false
var _chat_channel := "ALL"
var _chat_entries: Array[Dictionary] = []
var _chat_idle_bg := StyleBoxEmpty.new()
var _chat_open_bg: StyleBoxFlat
var _chat_refresh_timer := 0.0

class TacticalRadar extends Control:
	var player_pos := Vector3.ZERO
	var player_yaw := 0.0
	var radar_range := 100.0
	var contacts: Array[Dictionary] = []
	var objectives: Array[Dictionary] = []
	var sweep_angle := 0.0
	var missile_threat := false
	var missile_threat_dir := Vector3.ZERO
	var missile_threat_dist := 0

	func _ready() -> void:
		custom_minimum_size = Vector2(104, 104)
		size = Vector2(104, 104)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func update_sweep(delta: float) -> void:
		sweep_angle = fmod(sweep_angle + delta * 2.6, TAU)

	func _draw() -> void:
		var center := size * 0.5
		var radius := 48.0
		var bg_col := Color(0.015, 0.035, 0.045, 0.88)
		draw_circle(center, radius, bg_col)
		
		# Radar range grid rings (33m, 66m, 100m)
		draw_arc(center, radius, 0, TAU, 32, WarUI.LINE, 1.2, true)
		draw_arc(center, radius * 0.66, 0, TAU, 24, Color(0.12, 0.24, 0.28, 0.35), 1.0, true)
		draw_arc(center, radius * 0.33, 0, TAU, 20, Color(0.12, 0.24, 0.28, 0.35), 1.0, true)
		draw_line(center - Vector2(radius, 0), center + Vector2(radius, 0), Color(0.12, 0.24, 0.28, 0.25), 1.0)
		draw_line(center - Vector2(0, radius), center + Vector2(0, radius), Color(0.12, 0.24, 0.28, 0.25), 1.0)

		# Rotating radar sweep line with phosphor fade
		var sweep_dir := Vector2(cos(sweep_angle), sin(sweep_angle))
		draw_line(center, center + sweep_dir * radius, Color(0.25, 0.95, 0.85, 0.55), 1.4, true)
		draw_arc(center, radius * 0.85, sweep_angle - 0.45, sweep_angle, 6, Color(0.25, 0.95, 0.85, 0.12), 8.0)

		# Cardinal perimeter labels (N, E, S, W) relative to player yaw
		var font := get_theme_default_font()
		var cardinals := [
			{"label": "N", "angle": -player_yaw - PI * 0.5, "col": WarUI.CYAN},
			{"label": "E", "angle": -player_yaw, "col": Color(0.55, 0.65, 0.70, 0.7)},
			{"label": "S", "angle": -player_yaw + PI * 0.5, "col": Color(0.55, 0.65, 0.70, 0.7)},
			{"label": "W", "angle": -player_yaw + PI, "col": Color(0.55, 0.65, 0.70, 0.7)}
		]
		for card in cardinals:
			var cpt := center + Vector2(cos(card["angle"]), sin(card["angle"])) * (radius - 5.0)
			draw_string(font, cpt + Vector2(-3, 3), card["label"], HORIZONTAL_ALIGNMENT_CENTER, -1, 9, card["col"])

		# Player heading arrow
		var p_top := center + Vector2(0, -5.5)
		var p_left := center + Vector2(-3.5, 3.5)
		var p_right := center + Vector2(3.5, 3.5)
		var p_indent := center + Vector2(0, 1.0)
		draw_colored_polygon(PackedVector2Array([p_top, p_right, p_indent, p_left]), WarUI.CYAN)

		# Inbound missile alert strobe on radar
		if missile_threat:
			var pulse := sin(Time.get_ticks_msec() * 0.015) * 0.4 + 0.6
			draw_arc(center, radius + 2.0, 0, TAU, 32, Color(1.0, 0.2, 0.1, pulse), 2.2, true)
			var rx := missile_threat_dir.x * cos(player_yaw) - missile_threat_dir.z * sin(player_yaw)
			var rz := missile_threat_dir.x * sin(player_yaw) + missile_threat_dir.z * cos(player_yaw)
			var ang := atan2(-rz, rx) - PI * 0.5
			var edge_pt := center + Vector2(cos(ang), sin(ang)) * radius
			var in_pt := center + Vector2(cos(ang), sin(ang)) * (radius - 12.0)
			draw_line(edge_pt, in_pt, Color(1.0, 0.2, 0.1, 0.95), 2.5)
			draw_circle(in_pt, 3.5, Color(1.0, 0.2, 0.1, pulse))

		# Objectives
		for obj in objectives:
			var opos: Vector3 = obj.get("pos", Vector3.ZERO)
			var rel := opos - player_pos
			var rx := rel.x * cos(player_yaw) - rel.z * sin(player_yaw)
			var rz := rel.x * sin(player_yaw) + rel.z * cos(player_yaw)
			var dist_m := Vector2(rx, rz).length()
			var screen_dist := minf(radius - 8.0, (dist_m / radar_range) * radius)
			var angle := atan2(-rz, rx) - PI * 0.5
			var pt := center + Vector2(cos(angle), sin(angle)) * screen_dist
			var col: Color = obj.get("color", Color.WHITE)
			draw_circle(pt, 5.0, Color(0.02, 0.04, 0.05, 0.9))
			draw_arc(pt, 5.0, 0, TAU, 12, col, 1.2, true)
			var lbl: String = obj.get("label", "")
			if not lbl.is_empty():
				draw_string(font, pt + Vector2(-3, 4), lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, 10, col)

		# Contacts (drones, tanks, bots)
		for c in contacts:
			var cpos: Vector3 = c.get("pos", Vector3.ZERO)
			var rel := cpos - player_pos
			var rx := rel.x * cos(player_yaw) - rel.z * sin(player_yaw)
			var rz := rel.x * sin(player_yaw) + rel.z * cos(player_yaw)
			var dist_m := Vector2(rx, rz).length()
			if dist_m > radar_range: continue
			var screen_dist := (dist_m / radar_range) * (radius - 4.0)
			var angle := atan2(-rz, rx) - PI * 0.5
			var pt := center + Vector2(cos(angle), sin(angle)) * screen_dist
			var is_friend: bool = c.get("friendly", false)
			if is_friend:
				draw_circle(pt, 3.0, WarUI.CYAN)
			else:
				var d_poly := PackedVector2Array([
					pt + Vector2(0, -3.8),
					pt + Vector2(3.8, 0),
					pt + Vector2(0, 3.8),
					pt + Vector2(-3.8, 0)
				])
				draw_colored_polygon(d_poly, WarUI.DANGER)

class CompassRibbon extends Control:
	var player_yaw := 0.0
	var player_pos := Vector3.ZERO
	var objectives: Array[Dictionary] = []
	var missile_warning := false
	var missile_dist := 0

	func _ready() -> void:
		custom_minimum_size = Vector2(360, 24)
		size = Vector2(360, 24)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var w := size.x
		var h := size.y
		var center_x := w * 0.5
		var font := get_theme_default_font()
		
		draw_rect(Rect2(0, 0, w, h), Color(0.015, 0.035, 0.045, 0.75))
		draw_line(Vector2(0, h), Vector2(w, h), Color(0.12, 0.28, 0.32, 0.6), 1.0)
		draw_line(Vector2(0, 0), Vector2(w, 0), Color(0.12, 0.28, 0.32, 0.6), 1.0)
		
		var cur_pts := PackedVector2Array([
			Vector2(center_x, 6),
			Vector2(center_x - 4, 0),
			Vector2(center_x + 4, 0)
		])
		draw_colored_polygon(cur_pts, WarUI.CYAN)
		
		var yaw_deg := fposmod(-rad_to_deg(player_yaw), 360.0)
		var px_per_deg := 2.2
		var visible_deg := (w * 0.5) / px_per_deg
		
		var start_deg := int(floor((yaw_deg - visible_deg) / 5.0)) * 5
		var end_deg := int(ceil((yaw_deg + visible_deg) / 5.0)) * 5
		
		var d := start_deg
		while d <= end_deg:
			var normalized_deg := fposmod(float(d), 360.0)
			var diff := float(d) - yaw_deg
			var x := center_x + diff * px_per_deg
			if x >= 0 and x <= w:
				if int(normalized_deg) % 45 == 0:
					var card_label := ""
					var col := WarUI.TEXT
					match int(normalized_deg):
						0, 360: card_label = "N"; col = WarUI.CYAN
						45: card_label = "NE"
						90: card_label = "E"
						135: card_label = "SE"
						180: card_label = "S"
						225: card_label = "SW"
						270: card_label = "W"
						315: card_label = "NW"
					draw_line(Vector2(x, h - 8), Vector2(x, h), col, 1.4)
					draw_string(font, Vector2(x - 6, h - 10), card_label, HORIZONTAL_ALIGNMENT_CENTER, -1, 9, col)
				elif int(normalized_deg) % 15 == 0:
					draw_line(Vector2(x, h - 5), Vector2(x, h), Color(0.35, 0.55, 0.60, 0.5), 1.0)
				else:
					draw_line(Vector2(x, h - 3), Vector2(x, h), Color(0.20, 0.35, 0.40, 0.35), 1.0)
			d += 5

		for obj in objectives:
			var opos: Vector3 = obj.get("pos", Vector3.ZERO)
			var rel := opos - player_pos
			var angle_rad := atan2(rel.x, -rel.z)
			var target_deg := fposmod(rad_to_deg(angle_rad), 360.0)
			var deg_diff := fposmod(target_deg - yaw_deg + 180.0, 360.0) - 180.0
			var obj_x := center_x + deg_diff * px_per_deg
			if obj_x >= 12 and obj_x <= w - 12:
				var col: Color = obj.get("color", Color.WHITE)
				var lbl: String = obj.get("label", "")
				draw_circle(Vector2(obj_x, 12), 5.0, Color(0.02, 0.04, 0.05, 0.9))
				draw_arc(Vector2(obj_x, 12), 5.0, 0, TAU, 12, col, 1.2, true)
				draw_string(font, Vector2(obj_x - 3, 16), lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, 9, col)

		if missile_warning:
			var pulse := sin(Time.get_ticks_msec() * 0.02) * 0.5 + 0.5
			var alert_text := "⚠️ MISSILE [%dM] ⚠️" % missile_dist
			draw_string(font, Vector2(center_x - 55, 16), alert_text, HORIZONTAL_ALIGNMENT_CENTER, -1, 10, Color(1.0, 0.2, 0.1, pulse))

class RadioChatter extends VBoxContainer:
	var _lines: Array[Label] = []

	func _ready() -> void:
		custom_minimum_size = Vector2(320, 80)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_theme_constant_override("separation", 2)

	func post_message(callsign: String, message: String, color: Color) -> void:
		var time_str := Time.get_time_string_from_system()
		var short_time := time_str.substr(0, 5) if time_str.length() >= 5 else "00:00"
		var text := "[%s] %s: %s" % [short_time, callsign.to_upper(), message]
		var lbl := Label.new()
		lbl.text = text
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lbl.add_theme_font_size_override("font_size", 11)
		lbl.add_theme_color_override("font_color", color)
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		add_child(lbl)
		_lines.append(lbl)
		if _lines.size() > 4:
			var old: Label = _lines.pop_front()
			if is_instance_valid(old):
				old.queue_free()
		var tw := lbl.create_tween()
		tw.tween_interval(5.2)
		tw.tween_property(lbl, "modulate:a", 0.0, 0.8)
		tw.tween_callback(func() -> void:
			if is_instance_valid(lbl):
				_lines.erase(lbl)
				lbl.queue_free()
		)

	func clear_messages() -> void:
		for lbl in _lines:
			if is_instance_valid(lbl):
				lbl.queue_free()
		_lines.clear()

class DroneSensorReticle extends Control:
	var readout := ""
	var sensor_mode := ""
	var thermal := false
	var on_target := false

	func _ready() -> void:
		resized.connect(queue_redraw)

	func _draw() -> void:
		var center := size * 0.5
		var extent := Vector2(minf(236.0, size.x * 0.28), minf(144.0, size.y * 0.25))
		var ink := Color("d8f3ed") if thermal else Color("b9f5e7")
		var edge := Color(0.025, 0.07, 0.07, 0.85)
		for side in [-1.0, 1.0]:
			for vertical in [-1.0, 1.0]:
				var corner := center + extent * Vector2(side, vertical)
				var horizontal_end := corner - Vector2(side * 22.0, 0.0)
				var vertical_end := corner - Vector2(0.0, vertical * 22.0)
				draw_line(corner, horizontal_end, edge, 4.0, true)
				draw_line(corner, vertical_end, edge, 4.0, true)
				draw_line(corner, horizontal_end, ink, 1.3, true)
				draw_line(corner, vertical_end, ink, 1.3, true)
			var axis := Vector2(side, 0)
			draw_line(center + axis * 8.0, center + axis * 33.0, edge, 4.0, true)
			draw_line(center + axis * 8.0, center + axis * 33.0, ink, 1.3, true)
			for step in [14.0, 21.0, 28.0]:
				var tick := center + axis * float(step)
				draw_line(tick, tick + Vector2(0, 4), ink, 1.2, true)
		draw_line(center + Vector2(0, 9), center + Vector2(0, 24), edge, 4.0, true)
		draw_line(center + Vector2(0, 9), center + Vector2(0, 24), ink, 1.3, true)
		draw_circle(center, 3.5, edge, true, -1.0, true)
		draw_circle(center, 1.9, Color("ff9e67") if on_target else ink, true, -1.0, true)
		var font := get_theme_default_font()
		var title_pos := center + Vector2(-extent.x + 8.0, -extent.y + 22.0)
		var info_pos := center + Vector2(-extent.x + 8.0, extent.y - 12.0)
		for line in [[title_pos, sensor_mode], [info_pos, readout]]:
			draw_string_outline(font, line[0], line[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 4, edge)
			draw_string(font, line[0], line[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, ink)

class DroneMissileGuidanceHUD extends Control:
	var weapons_ref: Node
	var _was_missile_active := false
	
	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		resized.connect(queue_redraw)
		
	func _process(_delta: float) -> void:
		var missile_active := false
		if visible and is_instance_valid(weapons_ref):
			var cfg := weapons_ref.call("current_config") as Dictionary
			missile_active = cfg.has("missile_speed")
		if missile_active or _was_missile_active:
			_was_missile_active = missile_active
			queue_redraw()
			
	func _draw() -> void:
		if weapons_ref == null or not is_instance_valid(weapons_ref): return
		var config: Dictionary = weapons_ref.call("current_config")
		if not config.has("missile_speed"): return
		
		var center := size * 0.5
		var font := get_theme_default_font()
		var locked_target = weapons_ref.get("locked_target")
		var lock_progress: float = float(weapons_ref.get("lock_progress"))
		var is_locked: bool = bool(weapons_ref.get("is_locked"))
		
		# 1. Seeker acquisition cone reticle at screen center
		var seeker_radius := 68.0
		var seeker_color := Color("00e5ff") if not is_locked else Color("ff3344")
		var pulse := 0.75 + 0.25 * sin(Time.get_ticks_msec() * 0.015)
		
		# Dashed seeker ring
		draw_arc(center, seeker_radius, 0, TAU, 48, Color(seeker_color, 0.35), 1.5, true)
		# 4 seeker tick marks
		for i in 4:
			var ang := i * (PI * 0.5) + (Time.get_ticks_msec() * 0.001)
			var tick_start := center + Vector2(cos(ang), sin(ang)) * (seeker_radius - 8.0)
			var tick_end := center + Vector2(cos(ang), sin(ang)) * (seeker_radius + 8.0)
			draw_line(tick_start, tick_end, Color(seeker_color, 0.65), 1.5, true)
			
		# Mode label below seeker
		var mode_str := "SEEKER ACQUIRING..." if (locked_target != null and not is_locked) else ("RADAR / IR LOCK ACQUIRED" if is_locked else "SEEKER ACTIVE · ALIGN WITH TARGET")
		var mode_color := Color("ffaa00") if (locked_target != null and not is_locked) else (Color("ff3344") if is_locked else Color(1, 1, 1, 0.75))
		var str_size := font.get_string_size(mode_str, HORIZONTAL_ALIGNMENT_CENTER, -1, 11)
		draw_string_outline(font, center + Vector2(-str_size.x * 0.5, seeker_radius + 24.0), mode_str, HORIZONTAL_ALIGNMENT_CENTER, -1, 11, 3, Color(0,0,0,0.85))
		draw_string(font, center + Vector2(-str_size.x * 0.5, seeker_radius + 24.0), mode_str, HORIZONTAL_ALIGNMENT_CENTER, -1, 11, mode_color)
		
		# 2. Tracked target reticle in 3D screen space
		if locked_target != null and is_instance_valid(locked_target):
			var camera := get_viewport().get_camera_3d()
			if camera != null:
				var target_pos3d: Vector3 = locked_target.global_position + Vector3.UP * 0.35
				var cam_to_tgt := camera.global_transform.affine_inverse() * target_pos3d
				if cam_to_tgt.z < -0.2:
					var screen_pos := camera.unproject_position(target_pos3d)
					var dist_m := roundi(camera.global_position.distance_to(target_pos3d))
					
					var box_size := 36.0 if is_locked else (56.0 - lock_progress * 20.0)
					var box_color := Color(Color("ff3344"), pulse) if is_locked else Color(Color("ffaa00"), 0.85)
					
					# Draw target locking box corners
					var b_half := box_size * 0.5
					var c_len := 10.0
					# Top-left
					draw_polyline(PackedVector2Array([screen_pos + Vector2(-b_half, -b_half + c_len), screen_pos + Vector2(-b_half, -b_half), screen_pos + Vector2(-b_half + c_len, -b_half)]), box_color, 2.0, true)
					# Top-right
					draw_polyline(PackedVector2Array([screen_pos + Vector2(b_half - c_len, -b_half), screen_pos + Vector2(b_half, -b_half), screen_pos + Vector2(b_half, -b_half + c_len)]), box_color, 2.0, true)
					# Bottom-left
					draw_polyline(PackedVector2Array([screen_pos + Vector2(-b_half, b_half - c_len), screen_pos + Vector2(-b_half, b_half), screen_pos + Vector2(-b_half + c_len, b_half)]), box_color, 2.0, true)
					# Bottom-right
					draw_polyline(PackedVector2Array([screen_pos + Vector2(b_half - c_len, b_half), screen_pos + Vector2(b_half, b_half), screen_pos + Vector2(b_half, b_half - c_len)]), box_color, 2.0, true)
					
					# Progress circle around target while acquiring
					if not is_locked and lock_progress > 0.05:
						draw_arc(screen_pos, b_half + 12.0, -PI * 0.5, -PI * 0.5 + TAU * lock_progress, 24, Color("00e5ff"), 2.0, true)
					
					# Target info banner
					var lock_banner := "LOCKED · %dM" % dist_m if is_locked else "LOCKING %d%%" % roundi(lock_progress * 100.0)
					var banner_size := font.get_string_size(lock_banner, HORIZONTAL_ALIGNMENT_CENTER, -1, 12)
					var banner_pos := screen_pos + Vector2(-banner_size.x * 0.5, b_half + 18.0)
					draw_string_outline(font, banner_pos, lock_banner, HORIZONTAL_ALIGNMENT_CENTER, -1, 12, 3, Color(0,0,0,0.9))
					draw_string(font, banner_pos, lock_banner, HORIZONTAL_ALIGNMENT_CENTER, -1, 12, box_color)

class DamageIndicator extends Control:
	var hud_ref: WarHUD
	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		if get_viewport():
			get_viewport().size_changed.connect(queue_redraw)
		
	func _draw() -> void:
		if hud_ref == null:
			return
		var vp: Vector2 = get_viewport_rect().size
		if vp.x <= 0.0 or vp.y <= 0.0:
			vp = size if (size.x > 0.0 and size.y > 0.0) else Vector2(1280.0, 720.0)
		var flash := clampf(hud_ref._hurt_flash_t / 0.28, 0.0, 1.0)
		if flash > 0:
			draw_rect(Rect2(Vector2.ZERO, vp), Color(0.015, 0.22, 0.28, flash * 0.08))
		var center := vp * 0.5
		var radius := minf(vp.x, vp.y) * 0.38
		for arc in hud_ref._damage_arcs:
			var ang: float = float(arc["angle"])
			var alpha: float = float(arc["life"]) / 1.5
			var col := Color(0.35, 0.88, 1.0, clampf(alpha, 0.0, 0.8))
			draw_arc(center, radius, ang - 0.35, ang + 0.35, 16, col, 8.0)

func _ready() -> void:
	layer = 10
	build()
	WarUI.apply(self)

func _mk_label(text: String, size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if size >= 19: WarUI.heading(l)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l

func build() -> void:
	_thermal_feed = ColorRect.new()
	_thermal_feed.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_thermal_feed.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_thermal_feed.z_index = -10
	_thermal_feed.visible = false
	var filter := ShaderMaterial.new()
	filter.shader = preload("res://scripts/ui/DroneThermal.gdshader")
	_thermal_feed.material = filter
	add_child(_thermal_feed)

	_cinematic_lens = ColorRect.new()
	_cinematic_lens.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_cinematic_lens.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cinematic_lens.z_index = -9
	_cinematic_lens.visible = GameState.graphics_quality == "ultra"
	var lens_filter := ShaderMaterial.new()
	lens_filter.shader = preload("res://scripts/ui/CinematicLens.gdshader")
	_cinematic_lens.material = lens_filter
	add_child(_cinematic_lens)
	_connection_status = _mk_label("", 20, WarUI.ACCENT)
	_connection_status.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_connection_status.position = Vector2(-320,100)
	_connection_status.size = Vector2(640,50)
	_connection_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_connection_status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_connection_status.visible = false
	add_child(_connection_status)
	_build_preflight_ui()
	# Low Health Vignette
	low_hp_vignette = ColorRect.new()
	low_hp_vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	low_hp_vignette.color = Color(0.0, 0.28, 0.38, 0.0)
	low_hp_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(low_hp_vignette)
	
	# Directional Damage Overlay
	var dmg_ctrl := DamageIndicator.new()
	dmg_ctrl.hud_ref = self
	add_child(dmg_ctrl)
	damage_overlay = dmg_ctrl
	
	# Dynamic Crosshair Center
	var center := Control.new()
	center.set_anchors_preset(Control.PRESET_CENTER)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	
	for data in [[0, -14, 2, 10], [0, 6, 2, 10], [-16, -2, 10, 2], [8, -2, 10, 2]]:
		var r := ColorRect.new()
		r.color = Color.WHITE
		r.position = Vector2(data[0], data[1])
		r.size = Vector2(data[2], data[3])
		r.mouse_filter = Control.MOUSE_FILTER_IGNORE
		center.add_child(r)
		cross_lines.append(r)
		
	var dot := ColorRect.new()
	dot.color = Color.WHITE
	dot.position = Vector2(-1, -1)
	dot.size = Vector2(2, 2)
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(dot)
	cross_dot = dot
	
	# Hitmarker Label
	hitmarker = _mk_label("✕", 28, Color.WHITE)
	hitmarker.set_anchors_preset(Control.PRESET_CENTER)
	hitmarker.position = Vector2(-75, -28)
	hitmarker.custom_minimum_size = Vector2(150, 32)
	hitmarker.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hitmarker.modulate.a = 0.0
	hitmarker.z_index = 3
	hitmarker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(hitmarker)
	
	# Minimalist Sleek Drone Health Bar (Bottom-Left)
	var health_container := PanelContainer.new()
	health_container.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	health_container.position = Vector2(28, -52)
	health_container.custom_minimum_size = Vector2(190, 28)
	health_container.z_index = 2
	var hp_bg := StyleBoxFlat.new()
	hp_bg.bg_color = Color(0.02, 0.04, 0.05, 0.65)
	hp_bg.border_width_left = 1
	hp_bg.border_width_top = 1
	hp_bg.border_width_right = 1
	hp_bg.border_width_bottom = 1
	hp_bg.border_color = Color(0.15, 0.28, 0.32, 0.5)
	hp_bg.corner_radius_top_left = 4
	hp_bg.corner_radius_top_right = 4
	hp_bg.corner_radius_bottom_right = 4
	hp_bg.corner_radius_bottom_left = 4
	hp_bg.content_margin_left = 8
	hp_bg.content_margin_right = 8
	hp_bg.content_margin_top = 4
	hp_bg.content_margin_bottom = 4
	health_container.add_theme_stylebox_override("panel", hp_bg)
	add_child(health_container)

	var hb := VBoxContainer.new()
	hb.z_index = 2
	hb.add_theme_constant_override("separation", 3)
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	health_container.add_child(hb)

	var chassis_name := GameState.selected_drone_chassis
	var init_max := GameState.max_health_for_chassis(chassis_name)

	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 6)
	hb.add_child(top_row)

	var hp_tag := _mk_label("HULL", 11, WarUI.CYAN)
	top_row.add_child(hp_tag)

	health_label = _mk_label(str(init_max), 13, Color.WHITE)
	health_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	health_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	top_row.add_child(health_label)

	_hull_critical_label = _mk_label("⚠ CRIT", 10, Color("ff3333"))
	_hull_critical_label.visible = false
	top_row.add_child(_hull_critical_label)

	health_bar = ProgressBar.new()
	health_bar.min_value = 0
	health_bar.max_value = init_max
	health_bar.value = init_max
	health_bar.custom_minimum_size = Vector2(174, 5)
	health_bar.show_percentage = false

	var bar_bg := StyleBoxFlat.new()
	bar_bg.bg_color = Color(0.08, 0.12, 0.15, 0.8)
	bar_bg.corner_radius_top_left = 2
	bar_bg.corner_radius_top_right = 2
	bar_bg.corner_radius_bottom_right = 2
	bar_bg.corner_radius_bottom_left = 2
	var bar_fill := StyleBoxFlat.new()
	bar_fill.bg_color = Color(0.12, 0.85, 0.82, 0.95)
	bar_fill.corner_radius_top_left = 2
	bar_fill.corner_radius_top_right = 2
	bar_fill.corner_radius_bottom_right = 2
	bar_fill.corner_radius_bottom_left = 2
	health_bar.add_theme_stylebox_override("background", bar_bg)
	health_bar.add_theme_stylebox_override("fill", bar_fill)
	hb.add_child(health_bar)

	chassis_armor_label = _mk_label("", 1, Color(0, 0, 0, 0))
	chassis_armor_label.visible = false
	hb.add_child(chassis_armor_label)

	# Minimalist Combat Readout (Bottom-Right)
	var ammo_card := PanelContainer.new()
	ammo_card.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	ammo_card.offset_left = -270
	ammo_card.offset_right = -24
	ammo_card.offset_top = -120
	ammo_card.offset_bottom = -24
	ammo_card.grow_vertical = Control.GROW_DIRECTION_BEGIN
	ammo_card.z_index = 2
	var ammo_bg := StyleBoxFlat.new()
	ammo_bg.bg_color = Color(0.02, 0.04, 0.05, 0.65)
	ammo_bg.border_width_left = 1
	ammo_bg.border_width_top = 1
	ammo_bg.border_width_right = 1
	ammo_bg.border_width_bottom = 1
	ammo_bg.border_color = Color(0.15, 0.28, 0.32, 0.5)
	ammo_bg.corner_radius_top_left = 4
	ammo_bg.corner_radius_top_right = 4
	ammo_bg.corner_radius_bottom_right = 4
	ammo_bg.corner_radius_bottom_left = 4
	ammo_bg.content_margin_left = 8
	ammo_bg.content_margin_right = 8
	ammo_bg.content_margin_top = 5
	ammo_bg.content_margin_bottom = 5
	ammo_card.add_theme_stylebox_override("panel", ammo_bg)
	add_child(ammo_card)

	var ab := VBoxContainer.new()
	ab.z_index = 2
	ab.add_theme_constant_override("separation", 3)
	ab.alignment = BoxContainer.ALIGNMENT_END
	ab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ammo_card.add_child(ab)
	
	equipment_label = _mk_label("", 10, WarUI.ACCENT)
	ab.add_child(equipment_label)
	_payload_cards.append(_build_payload_card(ab, "1", "PRIMARY"))
	_payload_cards.append(_build_payload_card(ab, "2", "SECONDARY"))
	_payload_cards.append(_build_payload_card(ab, "3", "TERTIARY"))
	_fire_mode_label = _mk_label("3  DUAL FIRE", 10, WarUI.MUTED)
	_fire_mode_label.visible = false
	ab.add_child(_fire_mode_label)
	ping_label = _mk_label("", 10, Color(0.65, 0.65, 0.65))
	ab.add_child(ping_label)
	
	fps_label = _mk_label("", 10, WarUI.MUTED)
	fps_label.visible = false
	ab.add_child(fps_label)
	
	optic_label = _mk_label("RMB OPTIC · V ZOOM · T THERMAL · R RELOAD", 9, Color(0.6, 0.72, 0.72, 0.65))
	ab.add_child(optic_label)
	
	var identity := PanelContainer.new()
	identity.position = Vector2(28, 24)
	identity.add_theme_stylebox_override("panel", WarUI.panel(Color(0.035, 0.055, 0.06, 0.9), WarUI.LINE, 12))
	add_child(identity)
	WarUI.decorate(identity, WarUI.CYAN)
	var identity_column := VBoxContainer.new()
	identity_column.add_theme_constant_override("separation", 4)
	identity.add_child(identity_column)
	player_header_label = _mk_label(GameState.username, 14, WarUI.TEXT)
	identity_column.add_child(player_header_label)
	match_info_label = _mk_label("ONLINE MATCH", 11, WarUI.ACCENT)
	identity_column.add_child(match_info_label)
	_tactical_radar = TacticalRadar.new()
	_tactical_radar.position = Vector2(28, 88)
	add_child(_tactical_radar)
	_radio_chatter = RadioChatter.new()
	_radio_chatter.position = Vector2(28, 204)
	add_child(_radio_chatter)

	_compass_ribbon = CompassRibbon.new()
	_compass_ribbon.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_compass_ribbon.position = Vector2(-180, 2)
	_compass_ribbon.custom_minimum_size = Vector2(360, 24)
	add_child(_compass_ribbon)

	_missile_alert_box = PanelContainer.new()
	_missile_alert_box.set_anchors_preset(Control.PRESET_CENTER)
	_missile_alert_box.position = Vector2(-220, 75)
	_missile_alert_box.custom_minimum_size = Vector2(440, 48)
	_missile_alert_box.add_theme_stylebox_override("panel", WarUI.panel(Color(0.25, 0.04, 0.04, 0.92), Color(1.0, 0.2, 0.1, 0.9), 10))
	_missile_alert_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_missile_alert_box.visible = false
	_missile_alert_label = _mk_label("⚠️ MISSILE LOCK-ON DETECTED · EVADE MANEUVERS ⚠️", 12, Color(1.0, 0.85, 0.8))
	_missile_alert_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_missile_alert_box.add_child(_missile_alert_label)
	add_child(_missile_alert_box)
	var score_position := CenterContainer.new()
	score_position.set_anchors_preset(Control.PRESET_TOP_WIDE)
	score_position.offset_top = 20
	add_child(score_position)
	score_label = _mk_label("", 24, WarUI.TEXT)
	score_label.add_theme_stylebox_override("normal", WarUI.panel(Color(0.035, 0.055, 0.06, 0.9), WarUI.LINE, 6))
	score_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	score_position.add_child(score_label)
	objective_strip = HBoxContainer.new()
	objective_strip.set_anchors_preset(Control.PRESET_TOP_WIDE)
	objective_strip.offset_top = 66
	objective_strip.alignment = BoxContainer.ALIGNMENT_CENTER
	objective_strip.add_theme_constant_override("separation", 8)
	objective_strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for code in ["A", "B", "C", "D"]:
		var item := _mk_label(code + "  ·  NEUTRAL", 12, WarUI.MUTED)
		item.add_theme_stylebox_override("normal", WarUI.panel(Color(0.035, 0.055, 0.06, 0.9), WarUI.LINE, 8))
		item.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		item.custom_minimum_size.x = 94
		objective_labels.append(item)
		objective_strip.add_child(item)
	objective_strip.visible = false
	add_child(objective_strip)
	drone_telemetry_label = _mk_label("ALT  0.0 m    /    SPD  0 m/s", 14, WarUI.CYAN)
	drone_telemetry_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	drone_telemetry_label.position = Vector2(-330, 256)
	drone_telemetry_label.custom_minimum_size = Vector2(300, 24)
	drone_telemetry_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_child(drone_telemetry_label)
	killfeed_box = VBoxContainer.new()
	killfeed_box.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	killfeed_box.position = Vector2(-328, 134)
	killfeed_box.custom_minimum_size = Vector2(300, 110)
	killfeed_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	killfeed_box.add_theme_constant_override("separation", 6)
	add_child(killfeed_box)
	_controls_hint = _mk_label("WASD FLIGHT   SPACE ASCEND   CTRL DESCEND   SHIFT BOOST   M MAP   TAB BOARD   ENTER CHAT   ESC MENU", 10, Color(0.8, 0.85, 0.83, 0.5))
	_controls_hint.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_controls_hint.position = Vector2(-390, -22)
	_controls_hint.custom_minimum_size.x = 780
	_controls_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_controls_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_controls_hint)
	_build_chat_ui()
	_sensor_reticle = DroneSensorReticle.new()
	_sensor_reticle.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sensor_reticle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sensor_reticle.visible = false
	add_child(_sensor_reticle)

	_missile_guidance_hud = DroneMissileGuidanceHUD.new()
	_missile_guidance_hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_missile_guidance_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_missile_guidance_hud.visible = false
	add_child(_missile_guidance_hud)

	# Death Screen
	death_panel = PanelContainer.new()
	death_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	death_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	death_panel.visible = false
	death_panel.add_theme_stylebox_override("panel", WarUI.panel(Color(0.03, 0.035, 0.04, 0.17), Color.TRANSPARENT))
	add_child(death_panel)
	
	var dv := VBoxContainer.new()
	dv.alignment = BoxContainer.ALIGNMENT_CENTER
	death_panel.add_child(dv)
	dv.size_flags_vertical = Control.SIZE_SHRINK_END
	dv.add_theme_constant_override("separation", 5)

	death_label = _mk_label("DRONE LOST", 40, WarUI.DANGER)
	death_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	dv.add_child(death_label)
	
	killer_card = HBoxContainer.new()
	killer_card.alignment = BoxContainer.ALIGNMENT_CENTER
	killer_card.add_theme_constant_override("separation", 14)
	dv.add_child(killer_card)
	var picture := TextureRect.new()
	picture.custom_minimum_size = Vector2(132, 82)
	picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	killer_viewport = SubViewport.new()
	killer_viewport.name = "KillerViewport"
	killer_viewport.size = Vector2i(264, 164)
	killer_viewport.own_world_3d = true
	killer_viewport.transparent_bg = true
	killer_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	picture.add_child(killer_viewport)
	killer_card.add_child(picture)
	picture.texture = killer_viewport.get_texture()
	var camera := Camera3D.new()
	killer_viewport.add_child(camera)
	camera.transform = Transform3D().looking_at(Vector3(-0.75, -0.43, -1.15), Vector3.UP)
	camera.position = Vector3(0.75, 0.43, 1.15)
	killer_drone = load("res://scripts/drones/DroneVisual.gd").new()
	killer_viewport.add_child(killer_drone)
	killer_drone.configure(false, "ak47", "quad")
	killer_detail = _mk_label("", 17, WarUI.TEXT)
	killer_detail.custom_minimum_size.x = 300
	killer_card.add_child(killer_detail)
	killer_card.visible = false
	respawn_label = _mk_label("Re-deploying in 3s...", 18, Color(0.8, 0.8, 0.8))
	respawn_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	dv.add_child(respawn_label)
	_redeploy_actions = HBoxContainer.new()
	_redeploy_actions.alignment = BoxContainer.ALIGNMENT_CENTER
	_redeploy_actions.add_theme_constant_override("separation", 12)
	dv.add_child(_redeploy_actions)
	var edit := Button.new()
	edit.text = "EDIT DRONE"
	edit.pressed.connect(_open_drone_editor)
	_redeploy_actions.add_child(edit)
	_redeploy_button = Button.new()
	_redeploy_button.text = "REDEPLOY"
	WarUI.primary(_redeploy_button)
	_redeploy_button.pressed.connect(func() -> void: redeploy_pressed.emit())
	_redeploy_actions.add_child(_redeploy_button)
	for label in [death_label, respawn_label]:
		label.add_theme_color_override("font_outline_color", Color("151d21"))
		label.add_theme_constant_override("outline_size", 5)
	var bottom_margin := Control.new()
	bottom_margin.custom_minimum_size.y = 54
	dv.add_child(bottom_margin)

	_menu_scrim = ColorRect.new()
	_menu_scrim.color = Color(0.015, 0.025, 0.03, 0.8)
	_menu_scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_menu_scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_menu_scrim.z_index = 9
	_menu_scrim.visible = false
	add_child(_menu_scrim)
	# Pause Menu with Live Settings
	var pause_overlay := CenterContainer.new()
	pause_overlay.z_index = 10
	pause_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	pause_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(pause_overlay)
	
	pause_panel = PanelContainer.new()
	pause_panel.custom_minimum_size = Vector2(440, 340)
	pause_panel.add_theme_stylebox_override("panel", WarUI.panel(WarUI.PANEL, WarUI.LINE, 28))
	pause_panel.visible = false
	pause_overlay.add_child(pause_panel)
	WarUI.decorate(pause_panel, WarUI.CYAN)
	
	var pv := VBoxContainer.new()
	pv.alignment = BoxContainer.ALIGNMENT_CENTER
	pv.add_theme_constant_override("separation", 10)
	pause_panel.add_child(pv)
	
	var pt := _mk_label("TACTICAL PAUSE", 34, Color.WHITE)
	pt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pv.add_child(pt)
	
	# Sensitivity Slider
	var sens_box := HBoxContainer.new()
	sens_box.add_child(_mk_label("SENSITIVITY", 12, Color.LIGHT_GRAY))
	var sens_slider := HSlider.new()
	sens_slider.min_value = 0.0005
	sens_slider.max_value = 0.006
	sens_slider.step = 0.0001
	sens_slider.value = GameState.BASE_SENSITIVITY
	sens_slider.custom_minimum_size = Vector2(180, 20)
	sens_slider.value_changed.connect(func(v: float) -> void:
		GameState.BASE_SENSITIVITY = v
		GameState.save_settings())
	sens_box.add_child(sens_slider)
	pv.add_child(sens_box)
	
	# FPS Governor Toggle
	var fps_btn := Button.new()
	fps_btn.custom_minimum_size = Vector2(0, 32)
	WarUI.decorate(fps_btn, WarUI.CYAN)
	var update_hud_fps := func() -> void:
		if is_instance_valid(fps_btn):
			fps_btn.text = "PROFILE: %d FPS  [%s]" % [GameState.target_fps, "COOL & SILENT" if GameState.target_fps == 60 else "MAX 120Hz"]
	fps_btn.pressed.connect(func() -> void:
		GameState.set_target_fps(120 if GameState.target_fps == 60 else 60)
		update_hud_fps.call()
	)
	update_hud_fps.call()
	pv.add_child(fps_btn)
	
	pv.add_child(_mk_label("AUDIO DISABLED", 12, Color.LIGHT_GRAY))
	
	var resume_btn := Button.new()
	resume_btn.text = "RESUME GAME   [ESC]"
	WarUI.primary(resume_btn)
	resume_btn.custom_minimum_size = Vector2(0, 36)
	resume_btn.pressed.connect(func() -> void: resume_pressed.emit())
	pv.add_child(resume_btn)
	
	var quit_btn := Button.new()
	quit_btn.text = "Return to lobby"
	quit_btn.custom_minimum_size = Vector2(0, 36)
	quit_btn.pressed.connect(func() -> void: quit_pressed.emit())
	pv.add_child(quit_btn)
	
	# Scoreboard & Live Performance Audit Diagnostic Hub (TAB)
	var board_overlay := CenterContainer.new()
	board_overlay.z_index = 10
	board_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	board_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(board_overlay)
	
	board_panel = PanelContainer.new()
	board_panel.custom_minimum_size = Vector2(880, 520)
	board_panel.visible = false
	board_overlay.add_child(board_panel)

	var b_style := StyleBoxFlat.new()
	b_style.bg_color = WarUI.PANEL
	b_style.border_color = WarUI.LINE
	b_style.set_border_width_all(2)
	b_style.set_corner_radius_all(8)
	b_style.content_margin_left = 20
	b_style.content_margin_right = 20
	b_style.content_margin_top = 18
	b_style.content_margin_bottom = 18
	board_panel.add_theme_stylebox_override("panel", b_style)

	var main_vbox := VBoxContainer.new()
	main_vbox.add_theme_constant_override("separation", 14)
	board_panel.add_child(main_vbox)

	# Global Header Row
	var top_hdr := HBoxContainer.new()
	main_vbox.add_child(top_hdr)

	var tab_title := _mk_label("MATCH SCOREBOARD", 20, WarUI.TEXT)
	top_hdr.add_child(tab_title)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_hdr.add_child(spacer)

	_audit_lbl_status = _mk_label("", 1, Color(0, 0, 0, 0))
	_audit_lbl_status.visible = false
	top_hdr.add_child(_audit_lbl_status)

	var resume_board_btn := Button.new()
	resume_board_btn.text = "RESUME GAME [TAB / ESC]"
	resume_board_btn.custom_minimum_size = Vector2(190, 32)
	resume_board_btn.mouse_filter = Control.MOUSE_FILTER_STOP
	resume_board_btn.pressed.connect(func() -> void:
		Audio.ui_btn_click()
		hide_board()
	)
	top_hdr.add_child(resume_board_btn)

	# Full Width Board Area for Team Columns
	board_list = VBoxContainer.new()
	board_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	board_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	board_list.add_theme_constant_override("separation", 10)
	main_vbox.add_child(board_list)

	audit_box = VBoxContainer.new()
	audit_box.visible = false
	audit_box.custom_minimum_size = Vector2.ZERO
	audit_box.visible = false
	audit_box.add_theme_constant_override("separation", 8)
	main_vbox.add_child(audit_box)

	var aud_hdr := _mk_label("LIVE HARDWARE & ENGINE AUDIT METRICS", 13, Color(0.4, 0.9, 1.0))
	audit_box.add_child(aud_hdr)

	_audit_lbl_frame = _mk_label("", 11, Color(0.9, 0.92, 0.95))
	audit_box.add_child(_audit_lbl_frame)

	_audit_lbl_render = _mk_label("", 11, Color(0.9, 0.92, 0.95))
	audit_box.add_child(_audit_lbl_render)

	_audit_lbl_memory = _mk_label("", 11, Color(0.9, 0.92, 0.95))
	audit_box.add_child(_audit_lbl_memory)

	_audit_lbl_physics = _mk_label("", 11, Color(0.9, 0.92, 0.95))
	audit_box.add_child(_audit_lbl_physics)

	_audit_lbl_verdict = _mk_label(" VERDICT: 120HZ COMPLIANT", 12, Color(0.3, 0.95, 0.4))
	audit_box.add_child(_audit_lbl_verdict)

	# ==========================================================
	# TACTICAL COMBAT JEEP / VEHICLE HUD OVERLAY
	# ==========================================================
func flash_hull_damage() -> void:
	_hurt_flash_t = 0.28
	damage_overlay.queue_redraw()

func add_damage_indicator(rel_dir: Vector3) -> void:
	# Calculate 2D screen angle for incoming fire
	var angle := atan2(rel_dir.x, -rel_dir.z) - PI / 2.0
	_damage_arcs.append({"angle": angle, "life": 1.5})
	if is_instance_valid(damage_overlay):
		damage_overlay.queue_redraw()

func set_crosshair(spread_px: float, ads: float, on_enemy: bool = false) -> void:
	var q_gap := roundi((6.0 + spread_px * 2.5) * (1.0 - ads * 0.7) * 2.0)
	var q_alpha := roundi(clampf(1.0 - ads * 1.5, 0.0, 1.0) * 50.0)
	var key := "%d:%d:%d" % [q_gap, q_alpha, 1 if on_enemy else 0]
	if key == _cached_crosshair_key:
		return
	_cached_crosshair_key = key
	var gap: float = float(q_gap) * 0.5
	cross_lines[0].position = Vector2(-1, -gap - 10)
	cross_lines[1].position = Vector2(-1, gap)
	cross_lines[2].position = Vector2(-gap - 10, -1)
	cross_lines[3].position = Vector2(gap, -1)
	# Smoothly fade out hipfire crosshair as weapon raises to sight (zero pop)
	var alpha := float(q_alpha) * 0.02
	var vis := alpha > 0.01
	var tint := WarUI.DANGER if on_enemy else Color.WHITE
	tint.a = alpha
	for l in cross_lines:
		l.visible = vis
		l.modulate = tint
	if cross_dot:
		cross_dot.visible = vis
		cross_dot.modulate = tint

func flash_hitmarker(hit_type_or_kill: Variant = false, is_headshot: bool = false) -> void:
	if not is_instance_valid(hitmarker):
		return
	var type_str := "normal"
	if hit_type_or_kill is bool:
		type_str = "kill" if hit_type_or_kill else ("crit" if is_headshot else "normal")
	elif hit_type_or_kill is String:
		type_str = hit_type_or_kill

	match type_str:
		"kill":
			hitmarker.text = "☠ ELIMINATED"
			hitmarker.modulate = Color(1.0, 0.25, 0.25)
			hitmarker_scale = 1.35
			_hit_t = 0.42
		"crit":
			hitmarker.text = ">> CRITICAL <<"
			hitmarker.modulate = Color(1.0, 0.55, 0.15)
			hitmarker_scale = 1.2
			_hit_t = 0.28
		"deflect":
			hitmarker.text = "🛡 DEFLECT"
			hitmarker.modulate = Color(0.35, 0.85, 1.0)
			hitmarker_scale = 1.1
			_hit_t = 0.22
		_: # "normal"
			hitmarker.text = "✕"
			hitmarker.modulate = Color(0.95, 0.98, 1.0)
			hitmarker_scale = 1.0
			_hit_t = 0.18
	hitmarker.modulate.a = 1.0

func get_active_missile_threat_count() -> int:
	return _active_missile_threats.size()

func get_active_missile_threat(id: int) -> Dictionary:
	return _active_missile_threats.get(id, {})

func _update_missile_threat_display() -> void:
	if _active_missile_threats.is_empty():
		_missile_lock_timer = 0.0
		if is_instance_valid(_missile_alert_box):
			_missile_alert_box.visible = false
		if is_instance_valid(_tactical_radar):
			_tactical_radar.missile_threat = false
			_tactical_radar.queue_redraw()
		if is_instance_valid(_compass_ribbon):
			_compass_ribbon.missile_warning = false
			_compass_ribbon.queue_redraw()
		return

	# Recompute displayed threat from nearest active missile
	var nearest_dist := 999999
	var nearest_dir := Vector3.ZERO
	var max_timer := 0.0
	for m_id in _active_missile_threats:
		var threat: Dictionary = _active_missile_threats[m_id]
		var d: int = int(threat.get("dist", 999999))
		if d < nearest_dist:
			nearest_dist = d
			nearest_dir = threat.get("dir", Vector3.ZERO)
		var t: float = float(threat.get("timer", 0.0))
		if t > max_timer:
			max_timer = t

	_missile_lock_timer = max_timer
	if is_instance_valid(_missile_alert_box):
		_missile_alert_box.visible = true
		if is_instance_valid(_missile_alert_label):
			var count: int = _active_missile_threats.size()
			if count > 1:
				_missile_alert_label.text = "⚠️ %d INBOUND MISSILES [NEAREST %dM] · EVADE MANEUVERS ⚠️" % [count, nearest_dist]
			else:
				_missile_alert_label.text = "⚠️ INBOUND MISSILE [%dM] · EVADE MANEUVERS ⚠️" % nearest_dist
	if is_instance_valid(_tactical_radar):
		_tactical_radar.missile_threat = true
		_tactical_radar.missile_threat_dir = nearest_dir
		_tactical_radar.missile_threat_dist = nearest_dist
		_tactical_radar.queue_redraw()
	if is_instance_valid(_compass_ribbon):
		_compass_ribbon.missile_warning = true
		_compass_ribbon.missile_dist = nearest_dist
		_compass_ribbon.queue_redraw()

func show_missile_lock(id: int, dist: int, dir: Vector3) -> void:
	_active_missile_threats[id] = {
		"dist": dist,
		"dir": dir,
		"timer": 2.4
	}
	_update_missile_threat_display()

func clear_missile_lock(id: int = 0) -> void:
	if id <= 0:
		_active_missile_threats.clear()
	else:
		_active_missile_threats.erase(id)
	_update_missile_threat_display()

func _armor_label_text(chassis: String, max_hp: int) -> String:
	match chassis:
		"tracked": return "TANK ARMOR  •  %d HP (MAX)" % max_hp
		"wheels": return "MONSTER 4x4  •  %d HP (HEAVY)" % max_hp
		"heli": return "GUNSHIP HELI  •  %d HP (AERO)" % max_hp
		"wing": return "INTERCEPTOR JET  •  %d HP (LIGHT)" % max_hp
		_: return "VANGUARD  •  %d HP" % max_hp

func set_health(h: int, max_h: int = -1) -> void:
	var effective_max := max_h if max_h > 0 else int(health_bar.max_value)
	if h == _cached_hp and effective_max == _cached_max_hp:
		return
	_cached_hp = h
	_cached_max_hp = effective_max
	if max_h > 0:
		health_bar.max_value = max_h
		if is_instance_valid(chassis_armor_label):
			var armor_txt := _armor_label_text(GameState.selected_drone_chassis, max_h)
			if chassis_armor_label.text != armor_txt:
				chassis_armor_label.text = armor_txt
	var max_val := maxf(1.0, float(health_bar.max_value))
	health_label.text = str(h)
	health_bar.value = h
	var ratio := float(h) / max_val
	health_label.add_theme_color_override("font_color", Color.WHITE if ratio > 0.3 else Color(1.0, 0.3, 0.3))
	health_bar.modulate = Color(1.0, 0.25, 0.25) if ratio <= 0.25 else (Color(1.0, 0.7, 0.2) if ratio <= 0.45 else Color.WHITE)

func set_drone_mobility(chassis: String) -> void:
	var max_hp := GameState.max_health_for_chassis(chassis)
	health_bar.max_value = max_hp
	if is_instance_valid(chassis_armor_label):
		chassis_armor_label.text = _armor_label_text(chassis, max_hp)
	var movement_hint := "WASD DRIVE" if chassis in ["wheels", "tracked"] else "WASD FLIGHT   SPACE ASCEND   CTRL DESCEND   SHIFT BOOST"
	_controls_hint.text = movement_hint + "   M MAP   TAB BOARD   ESC MENU"

func set_drone_telemetry(speed_mps: float, altitude: float) -> void:
	if not is_instance_valid(drone_telemetry_label): return
	var q_alt := roundi(maxf(0.0, altitude) * 10.0)
	var q_spd := roundi(maxf(0.0, speed_mps))
	if q_alt == _cached_alt and q_spd == _cached_spd:
		return
	_cached_alt = q_alt
	_cached_spd = q_spd
	drone_telemetry_label.text = "ALT  %4.1f m    /    SPD  %2d m/s" % [float(q_alt) * 0.1, q_spd]

func _build_payload_card(parent: VBoxContainer, key: String, _slot_name: String) -> Dictionary:
	var panel := PanelContainer.new()
	parent.add_child(panel)
	
	var lit_style := StyleBoxFlat.new()
	lit_style.bg_color = Color(0.08, 0.16, 0.16, 0.8)
	lit_style.border_width_left = 2
	lit_style.border_color = WarUI.CYAN
	lit_style.corner_radius_top_left = 2
	lit_style.corner_radius_bottom_left = 2
	lit_style.content_margin_left = 6
	lit_style.content_margin_right = 6
	lit_style.content_margin_top = 2
	lit_style.content_margin_bottom = 2
	
	var dim_style := StyleBoxFlat.new()
	dim_style.bg_color = Color(0.03, 0.05, 0.06, 0.3)
	dim_style.border_width_left = 2
	dim_style.border_color = Color(0.1, 0.15, 0.16, 0.3)
	dim_style.corner_radius_top_left = 2
	dim_style.corner_radius_bottom_left = 2
	dim_style.content_margin_left = 6
	dim_style.content_margin_right = 6
	dim_style.content_margin_top = 2
	dim_style.content_margin_bottom = 2
	
	panel.add_theme_stylebox_override("panel", dim_style)
	
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	panel.add_child(row)
	
	var slot := _mk_label("[%s]" % key, 10, WarUI.MUTED)
	slot.custom_minimum_size.x = 18
	row.add_child(slot)
	
	var title := _mk_label("", 11, WarUI.TEXT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.add_child(title)
	
	var thumbnail := TextureRect.new()
	thumbnail.visible = false
	thumbnail.custom_minimum_size = Vector2(0, 0)
	panel.add_child(thumbnail)
	
	var loaded := _mk_label("", 13, WarUI.TEXT)
	loaded.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	loaded.custom_minimum_size.x = 22
	row.add_child(loaded)
	
	var reserve := _mk_label("", 10, WarUI.MUTED)
	reserve.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	reserve.custom_minimum_size.x = 42
	row.add_child(reserve)
	
	return {"panel": panel, "slot": slot, "title": title, "thumbnail": thumbnail, "loaded": loaded,
		"reserve": reserve, "id": "", "selected": null, "status": Vector3i(-1, -1, -1),
		"lit_style": lit_style, "dim_style": dim_style}

func update_payload_cards(system: WarWeaponSystem) -> void:
	var equipped := GameState.equipped_indices()
	var both := system.dual_fire and system.can_dual_fire()
	var is_tank := GameState.selected_drone_chassis == "tracked"
	for slot in _payload_cards.size():
		var card := _payload_cards[slot]
		if slot >= equipped.size():
			card.panel.visible = false
			continue
		card.panel.visible = true
		var index := equipped[slot]
		var config: Dictionary = GameState.WEAPONS[index]
		var id := String(config["id"])
		if card.id != id:
			card.id = id
			card.title.text = String(config["name"])
			var icon_path := "res://assets/ui/payloads/%s.png" % id
			if ResourceLoader.exists(icon_path):
				card.thumbnail.texture = load(icon_path)
			card.status = Vector3i(-1, -1, -1)
		var selected := both or system.active_index == index
		if card.selected != selected:
			card.selected = selected
			card.panel.add_theme_stylebox_override("panel", card.lit_style if selected else card.dim_style)
			card.slot.add_theme_color_override("font_color", WarUI.CYAN if selected else WarUI.MUTED)
			card.title.add_theme_color_override("font_color", WarUI.TEXT if selected else WarUI.MUTED)
		var status := system.payload_status(index)
		if card.status == status: continue
		card.status = status
		card.loaded.text = "%02d" % status.x
		card.loaded.add_theme_color_override("font_color", WarUI.DANGER if status.x == 0 else (WarUI.CYAN if selected else WarUI.TEXT))
		card.reserve.text = "/ %02d" % status.y if status.z == 0 else "RELOAD"
		card.reserve.add_theme_color_override("font_color", WarUI.MUTED if status.z == 0 else WarUI.ACCENT)
	_fire_mode_label.visible = system.can_dual_fire()
	var fire_key := "4" if is_tank else "3"
	var fire_mode := "%s  DUAL ACTIVE" % fire_key if both else "%s  DUAL" % fire_key
	if _fire_mode_label.text != fire_mode:
		_fire_mode_label.text = fire_mode
		_fire_mode_label.add_theme_color_override("font_color", WarUI.ACCENT if both else WarUI.MUTED)

func set_drone_sensor(on: bool, thermal: bool = false, zoom: int = 2, meters: float = 300.0, on_target: bool = false) -> void:
	if not is_instance_valid(_sensor_reticle): return
	_sensor_reticle.visible = on
	_thermal_feed.visible = on and thermal
	if is_instance_valid(_cinematic_lens):
		_cinematic_lens.visible = GameState.graphics_quality == "ultra" and not (on and thermal)
	if not on: return
	for line in cross_lines: line.visible = false
	if is_instance_valid(cross_dot): cross_dot.visible = false
	var mode := "%s  /  %d×" % ["THERMAL" if thermal else "OPTICAL", zoom]
	var readout := ("RNG  %03d m" % roundi(meters) if meters < 299.0 else "RNG  —") + "     V ZOOM   T THERMAL"
	if _sensor_reticle.on_target != on_target or _sensor_reticle.sensor_mode != mode or _sensor_reticle.readout != readout:
		_sensor_reticle.on_target = on_target
		_sensor_reticle.thermal = thermal
		_sensor_reticle.sensor_mode = mode
		_sensor_reticle.readout = readout
		_sensor_reticle.queue_redraw()


func update_player_header(p_name: String = "", team: String = "", mode: String = "") -> void:
	if is_instance_valid(player_header_label):
		var nm := (p_name if not p_name.is_empty() else GameState.username).to_upper()
		if player_header_label.text != nm:
			player_header_label.text = nm
	if is_instance_valid(match_info_label):
		var tm := team if not team.is_empty() else GameState.local_team
		var md := mode if not mode.is_empty() else GameState.selected_mode
		var info := ("%s / %s" % [md, tm]) + "  •  " + GameState.time_label(GameState.selected_time)
		if match_info_label.text != info:
			match_info_label.text = info

func show_elimination(killer: String, victim: String, weapon: String) -> void:
	var weapon_tag := weapon.to_upper()
	if weapon_tag.is_empty(): weapon_tag = "KINETIC"
	var is_me_killer := killer == GameState.username
	var is_me_victim := victim == GameState.username
	var col := Color("ff5252") if is_me_victim else (Color("50fa7b") if is_me_killer else Color("d1d5db"))
	feed("%s  [%s]  ➔  %s" % [killer.to_upper(), weapon_tag, victim.to_upper()], col)

func show_killer_card(killer: String, weapon: String, chassis: String) -> void:
	if not is_instance_valid(killer_card): return
	var valid_chassis := chassis if chassis in ["quad", "wheels", "tracked", "heli", "wing"] else "quad"
	killer_detail.text = "ELIMINATED BY  " + killer.to_upper() + "\n" + weapon.to_upper() + "  •  " + chassis.to_upper() + " (" + str(GameState.max_health_for_chassis(valid_chassis)) + " HP CLASS)"
	killer_drone.configure(false, weapon, valid_chassis)
	killer_card.visible = true
	killer_viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE

func feed(text: String, color: Color = Color.WHITE) -> void:
	var l := _mk_label(text, 14, color)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_color_override("font_color", color.lerp(WarUI.TEXT, 0.5))
	killfeed_box.add_child(l)
	_feed.append(l)
	if _feed.size() > 5:
		var old: Label = _feed.pop_front()
		if is_instance_valid(old):
			old.queue_free()
	var tw := l.create_tween()
	tw.tween_interval(3.8)
	tw.tween_property(l, "modulate:a", 0.0, 0.4)
	tw.tween_callback(func() -> void:
		if is_instance_valid(l):
			l.queue_free()
			_feed.erase(l)
	)

func clear_feed() -> void:
	for l in _feed:
		if is_instance_valid(l):
			l.queue_free()
	_feed.clear()
	if is_instance_valid(_radio_chatter):
		_radio_chatter.clear_messages()
	clear_chat()

func post_radio_chatter(callsign: String, message: String, color_key: Variant = "cyan") -> void:
	if not is_instance_valid(_radio_chatter):
		return
	var col := WarUI.CYAN
	if color_key is Color:
		col = color_key
	elif color_key is String:
		match color_key.to_lower():
			"amber", "orange": col = Color("ffaa33")
			"danger", "red": col = WarUI.DANGER
			"success", "green": col = WarUI.SUCCESS
			"muted": col = WarUI.MUTED
			"accent": col = WarUI.ACCENT
			_: col = WarUI.CYAN
	_radio_chatter.post_message(callsign, message, col)

func set_score(mode: String, a: int, b: int, team: String, winner: String) -> void:
	if mode == "CONQUEST":
		objective_strip.visible = true
		score_label.text = "A  %03d     /     CONQUEST     /     %03d  B%s" % [a, b, ("    WINNER: " + winner) if not winner.is_empty() else ""]
	elif mode == "TDM":
		objective_strip.visible = false
		score_label.text = "A  %03d     /     TEAM DEATHMATCH     /     %03d  B%s" % [a, b, ("    WINNER: " + winner) if not winner.is_empty() else ""]
	else:
		objective_strip.visible = false
		score_label.text = "" if winner.is_empty() else (" WINNER: " + winner)

func set_conquest_objectives(points: Array) -> void:
	if is_instance_valid(_tactical_radar):
		var radar_objs: Array[Dictionary] = []
		for p in points:
			if p is Dictionary and p.has("position"):
				var owner := String(p.get("owner", ""))
				var contested := bool(p.get("contested", false))
				var col := Color("ffad61") if contested else (Color("54b5ff") if owner == "A" else (Color("ff6659") if owner == "B" else Color("c4cdd1")))
				radar_objs.append({
					"pos": p["position"],
					"label": String(p.get("id", "")).to_upper(),
					"color": col
				})
		_tactical_radar.objectives = radar_objs
		if is_instance_valid(_compass_ribbon):
			_compass_ribbon.objectives = radar_objs
	if not is_instance_valid(objective_strip): return
	for index in objective_labels.size():
		var label := objective_labels[index]
		if index >= points.size() or not points[index] is Dictionary:
			label.text = "%s  ·  --" % char(65 + index)
			label.add_theme_color_override("font_color", Color("929da3"))
			continue
		var point: Dictionary = points[index]
		var code := String(point.get("id", char(65 + index))).to_upper()
		var owner := String(point.get("owner", ""))
		var progress := float(point.get("progress", 0.0))
		var contested := bool(point.get("contested", false))
		var team_color := Color("54b5ff") if owner == "A" else Color("ff6659") if owner == "B" else Color("c4cdd1")
		label.text = "%s  ·  %s%s" % [code, "CONTESTED" if contested else ("TEAM " + owner if not owner.is_empty() else "NEUTRAL"), "  %d%%" % roundi(progress * 100.0) if progress > 0.01 else ""]
		label.add_theme_color_override("font_color", Color("ffad61") if contested else team_color)

func configure_redeploy(available: bool) -> void:
	close_drone_editor()
	_redeploy_actions.visible = available
	_redeploy_seconds = -1
	update_redeploy(3, false)

func is_editing_drone() -> bool:
	return is_instance_valid(_drone_editor) and _drone_editor.visible

func close_drone_editor() -> void:
	if is_instance_valid(_drone_editor): _drone_editor.hide()

func _open_drone_editor() -> void:
	if not death_panel.visible or _redeploy_pending: return
	if not is_instance_valid(_drone_editor):
		_drone_editor = PanelContainer.new()
		_drone_editor.z_index = 12
		_drone_editor.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_drone_editor.add_theme_stylebox_override("panel", WarUI.panel(WarUI.BACKGROUND, WarUI.LINE, 28))
		add_child(_drone_editor)
		var content := VBoxContainer.new()
		content.add_theme_constant_override("separation", 16)
		_drone_editor.add_child(content)
		var title := _mk_label("REDEPLOYMENT", 27, WarUI.TEXT)
		content.add_child(title)
		_editor_preview = preload("res://scripts/ui/OperatorMenu.gd").new()
		_editor_preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
		content.add_child(_editor_preview)
		var actions := HBoxContainer.new()
		actions.add_theme_constant_override("separation", 12)
		actions.alignment = BoxContainer.ALIGNMENT_END
		content.add_child(actions)
		var back := Button.new()
		back.text = "BACK"
		back.pressed.connect(close_drone_editor)
		actions.add_child(back)
		_editor_deploy_button = Button.new()
		WarUI.primary(_editor_deploy_button)
		_editor_deploy_button.pressed.connect(func() -> void: redeploy_pressed.emit())
		actions.add_child(_editor_deploy_button)
		_drone_editor.theme = WarUI.theme()
	_drone_editor.show()
	_editor_preview.refresh()
	_update_redeploy_buttons()

func update_redeploy(seconds: int, pending: bool) -> void:
	if seconds == _redeploy_seconds and pending == _redeploy_pending: return
	_redeploy_seconds = seconds
	_redeploy_pending = pending
	respawn_label.text = "Deploying…" if pending else (
		("Ready to redeploy" if seconds == 0 else "Redeploy available in %ds" % seconds)
		if _redeploy_actions.visible else "Re-deploying in %ds…" % seconds)
	_update_redeploy_buttons()

func _update_redeploy_buttons() -> void:
	var text := "REDEPLOY  ·  %ds" % _redeploy_seconds if _redeploy_seconds > 0 else "REDEPLOY"
	for button in [_redeploy_button, _editor_deploy_button]:
		if not is_instance_valid(button): continue
		button.text = text
		button.disabled = _redeploy_seconds > 0 or _redeploy_pending

func set_dead(dead: bool, _secs: int) -> void:
	if not dead:
		if is_instance_valid(killer_viewport):
			killer_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		if is_instance_valid(killer_card): killer_card.hide()
		close_drone_editor()
		_hurt_flash_t = 0.0
		if is_instance_valid(damage_overlay): damage_overlay.queue_redraw()
	death_panel.visible = dead
	if dead:
		clear_missile_lock(0)
		for line in cross_lines: line.hide()
		if is_instance_valid(cross_dot): cross_dot.hide()

func _format_num(n: int) -> String:
	if n >= 1000000:
		return "%.2fM" % (float(n) / 1000000.0)
	elif n >= 1000:
		return "%.1fK" % (float(n) / 1000.0)
	return str(n)

func _ensure_scoreboard_layout() -> void:
	if _scoreboard_built:
		return
	_scoreboard_built = true

	var score_banner := HBoxContainer.new()
	score_banner.alignment = BoxContainer.ALIGNMENT_CENTER
	score_banner.add_theme_constant_override("separation", 20)

	_sb_a_score_lbl = _mk_label("TEAM A  0", 15, WarUI.CYAN)
	score_banner.add_child(_sb_a_score_lbl)
	var vs_lbl := _mk_label("—  VS  —", 12, WarUI.MUTED)
	score_banner.add_child(vs_lbl)
	_sb_b_score_lbl = _mk_label("0  TEAM B", 15, Color(1.0, 0.4, 0.4))
	score_banner.add_child(_sb_b_score_lbl)
	board_list.add_child(score_banner)

	var teams_hbox := HBoxContainer.new()
	teams_hbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	teams_hbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	teams_hbox.add_theme_constant_override("separation", 16)
	board_list.add_child(teams_hbox)

	var col_a := _build_team_column_shell("TEAM A · VANGUARD", WarUI.CYAN, Color(0.04, 0.08, 0.12, 0.9))
	_sb_a_stats_lbl = col_a["stats_lbl"]
	_sb_a_list = col_a["list_vbox"]
	_sb_a_empty_lbl = col_a["empty_lbl"]
	teams_hbox.add_child(col_a["panel"])

	var col_b := _build_team_column_shell("TEAM B · RAIDER", Color(1.0, 0.4, 0.4), Color(0.12, 0.05, 0.05, 0.9))
	_sb_b_stats_lbl = col_b["stats_lbl"]
	_sb_b_list = col_b["list_vbox"]
	_sb_b_empty_lbl = col_b["empty_lbl"]
	teams_hbox.add_child(col_b["panel"])

func _build_team_column_shell(title: String, accent_color: Color, bg_color: Color) -> Dictionary:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var style := StyleBoxFlat.new()
	style.bg_color = bg_color
	style.border_width_left = 1
	style.border_width_top = 3
	style.border_width_right = 1
	style.border_width_bottom = 1
	style.border_color = accent_color
	style.corner_radius_top_left = 6
	style.corner_radius_top_right = 6
	style.corner_radius_bottom_right = 6
	style.corner_radius_bottom_left = 6
	style.content_margin_left = 14
	style.content_margin_right = 14
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	panel.add_theme_stylebox_override("panel", style)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	panel.add_child(vbox)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	vbox.add_child(hdr)

	var t_lbl := _mk_label(title, 13, accent_color)
	hdr.add_child(t_lbl)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(spacer)

	var stats_lbl := _mk_label("0 ELIMS  ·  0 PILOTS", 11, WarUI.MUTED)
	hdr.add_child(stats_lbl)

	var col_hdr := HBoxContainer.new()
	vbox.add_child(col_hdr)

	var h_pilot := _mk_label("PILOT", 10, WarUI.MUTED)
	h_pilot.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col_hdr.add_child(h_pilot)

	var h_k := _mk_label("ELIMS", 10, WarUI.MUTED)
	h_k.custom_minimum_size.x = 56
	h_k.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col_hdr.add_child(h_k)

	var h_d := _mk_label("LOSSES", 10, WarUI.MUTED)
	h_d.custom_minimum_size.x = 56
	h_d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col_hdr.add_child(h_d)

	var h_hp := _mk_label("HULL", 10, WarUI.MUTED)
	h_hp.custom_minimum_size.x = 56
	h_hp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	col_hdr.add_child(h_hp)

	var div := ColorRect.new()
	div.color = Color(1.0, 1.0, 1.0, 0.12)
	div.custom_minimum_size = Vector2(0, 1)
	vbox.add_child(div)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)

	var list_vbox := VBoxContainer.new()
	list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_vbox.add_theme_constant_override("separation", 3)
	scroll.add_child(list_vbox)

	var empty_lbl := _mk_label("No pilots active", 11, WarUI.MUTED)
	empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	list_vbox.add_child(empty_lbl)

	return {
		"panel": panel,
		"stats_lbl": stats_lbl,
		"list_vbox": list_vbox,
		"empty_lbl": empty_lbl,
	}

func _create_scoreboard_row() -> Dictionary:
	var row := HBoxContainer.new()
	row.custom_minimum_size.y = 26

	var l_name := _mk_label("", 12, WarUI.TEXT)
	l_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l_name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.add_child(l_name)

	var l_k := _mk_label("0", 12, WarUI.TEXT)
	l_k.custom_minimum_size.x = 56
	l_k.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(l_k)

	var l_d := _mk_label("0", 12, WarUI.MUTED)
	l_d.custom_minimum_size.x = 56
	l_d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(l_d)

	var l_hp := _mk_label("100%", 11, WarUI.SUCCESS)
	l_hp.custom_minimum_size.x = 56
	l_hp.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(l_hp)

	return {
		"row": row,
		"team": "",
		"name_lbl": l_name,
		"k_lbl": l_k,
		"d_lbl": l_d,
		"hp_lbl": l_hp,
		"display_name": "",
		"is_me": false,
		"kills": -1,
		"deaths": -1,
		"health": -999,
	}

func _sync_team_rows(ids: Array[String], players: Dictionary, me: String, team: String, list_vbox: VBoxContainer, empty_lbl: Label, prev_order: Array[String]) -> bool:
	var order_changed := ids.size() != prev_order.size()
	if not order_changed:
		for i in ids.size():
			if ids[i] != prev_order[i]:
				order_changed = true
				break

	for idx in ids.size():
		var pid := ids[idx]
		var p_val = players[pid]
		var p: Dictionary = p_val if p_val is Dictionary else {}
		var nm := String(p.get("name", pid))
		if nm.is_empty() or nm == "?":
			nm = pid
		var is_me := (nm == me or pid == me)
		var display_name := ("[YOU] " + nm) if is_me else nm
		var kills := int(p.get("kills", 0))
		var deaths := int(p.get("deaths", 0))
		var health_val := int(p.get("health", 0))

		var entry: Dictionary
		var newly_attached := false
		if _sb_rows.has(pid):
			entry = _sb_rows[pid]
			if entry["team"] != team:
				var old_parent: Node = entry["row"].get_parent()
				if old_parent != null:
					old_parent.remove_child(entry["row"])
				list_vbox.add_child(entry["row"])
				entry["team"] = team
				newly_attached = true
		else:
			entry = _create_scoreboard_row()
			entry["team"] = team
			_sb_rows[pid] = entry
			list_vbox.add_child(entry["row"])
			newly_attached = true

		if entry["display_name"] != display_name or entry["is_me"] != is_me:
			entry["display_name"] = display_name
			entry["is_me"] = is_me
			var l_name: Label = entry["name_lbl"]
			l_name.text = display_name
			l_name.add_theme_color_override("font_color", WarUI.ACCENT if is_me else WarUI.TEXT)

		if entry["kills"] != kills:
			entry["kills"] = kills
			(entry["k_lbl"] as Label).text = str(kills)

		if entry["deaths"] != deaths:
			entry["deaths"] = deaths
			(entry["d_lbl"] as Label).text = str(deaths)

		if entry["health"] != health_val:
			entry["health"] = health_val
			var l_hp: Label = entry["hp_lbl"]
			l_hp.text = "DOWN" if health_val <= 0 else (str(health_val) + "%")
			l_hp.add_theme_color_override("font_color", Color("ff4444") if health_val <= 0 else (WarUI.SUCCESS if health_val > 50 else WarUI.ACCENT))

		if order_changed or newly_attached:
			list_vbox.move_child(entry["row"], idx)

	empty_lbl.visible = ids.is_empty()
	return order_changed

func _refresh_scoreboard(players: Dictionary, me: String) -> void:
	_ensure_scoreboard_layout()

	var team_a_ids: Array[String] = []
	var team_b_ids: Array[String] = []
	var team_a_kills := 0
	var team_b_kills := 0
	var seen_ids := {}

	for raw_pid in players.keys():
		var pid := str(raw_pid)
		seen_ids[pid] = true
		var p_val = players[raw_pid]
		var p: Dictionary = p_val if p_val is Dictionary else {}
		var k := int(p.get("kills", 0))
		var tm := String(p.get("team", "A"))
		if tm == "B":
			team_b_ids.append(pid)
			team_b_kills += k
		else:
			team_a_ids.append(pid)
			team_a_kills += k

	var sort_by_kills := func(a: String, b: String) -> bool:
		var pa = players[a] if players.has(a) else {}
		var pb = players[b] if players.has(b) else {}
		var ka := int(pa.get("kills", 0)) if pa is Dictionary else 0
		var kb := int(pb.get("kills", 0)) if pb is Dictionary else 0
		if ka != kb:
			return ka > kb
		return a < b

	team_a_ids.sort_custom(sort_by_kills)
	team_b_ids.sort_custom(sort_by_kills)

	var departed: Array[String] = []
	for pid in _sb_rows.keys():
		if not seen_ids.has(pid):
			departed.append(pid)
	for pid in departed:
		var entry: Dictionary = _sb_rows[pid]
		var row: Control = entry["row"]
		if is_instance_valid(row):
			if row.get_parent() != null:
				row.get_parent().remove_child(row)
			row.queue_free()
		_sb_rows.erase(pid)

	if _sb_a_kills_cached != team_a_kills or _sb_a_count_cached != team_a_ids.size():
		_sb_a_kills_cached = team_a_kills
		_sb_a_count_cached = team_a_ids.size()
		_sb_a_score_lbl.text = "TEAM A  %d" % team_a_kills
		_sb_a_stats_lbl.text = "%d ELIMS  ·  %d PILOTS" % [team_a_kills, team_a_ids.size()]

	if _sb_b_kills_cached != team_b_kills or _sb_b_count_cached != team_b_ids.size():
		_sb_b_kills_cached = team_b_kills
		_sb_b_count_cached = team_b_ids.size()
		_sb_b_score_lbl.text = "%d  TEAM B" % team_b_kills
		_sb_b_stats_lbl.text = "%d ELIMS  ·  %d PILOTS" % [team_b_kills, team_b_ids.size()]

	if _sync_team_rows(team_a_ids, players, me, "A", _sb_a_list, _sb_a_empty_lbl, _sb_team_a_order):
		_sb_team_a_order = team_a_ids
	if _sync_team_rows(team_b_ids, players, me, "B", _sb_b_list, _sb_b_empty_lbl, _sb_team_b_order):
		_sb_team_b_order = team_b_ids

func _update_audit_telemetry() -> void:
	if not is_instance_valid(_audit_lbl_frame):
		return
	var fps := Engine.get_frames_per_second()
	var frame_ms := 1000.0 / maxf(float(fps), 1.0)
	var proc_ms := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var phys_ms := Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	
	var draw_calls := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	var prims := int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
	var objs := int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))
	var vram_mb := Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / (1024.0 * 1024.0)
	
	var ram_mb := Performance.get_monitor(Performance.MEMORY_STATIC) / (1024.0 * 1024.0)
	var peak_ram_mb := Performance.get_monitor(Performance.MEMORY_STATIC_MAX) / (1024.0 * 1024.0)
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	
	var phys_objs := int(Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS))
	var col_pairs := int(Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS))
	
	# Status header with OS focus awareness
	var is_focused := DisplayServer.window_is_focused(0)
	if not is_focused:
		_audit_lbl_status.text = " AUDIT: WINDOW INACTIVE (macOS throttles background apps to ~20 FPS)"
		_audit_lbl_status.modulate = Color(1.0, 0.75, 0.2)
	elif fps >= 55:
		_audit_lbl_status.text = " AUDIT: 60Hz+ FLUID (%.1fms)" % frame_ms
		_audit_lbl_status.modulate = Color(0.25, 0.95, 0.45)
	else:
		_audit_lbl_status.text = " AUDIT: FRAME DROP DETECTED (%.1fms)" % frame_ms
		_audit_lbl_status.modulate = Color(1.0, 0.3, 0.3)
		
	_audit_lbl_frame.text = " FRAME DISPATCH & TIMINGS\n  Current FPS: %d FPS  |  Frame Delta: %.2f ms (Budget: 16.6ms)\n  Render CPU: %.2f ms  |  Physics Step: %.2f ms" % [fps, frame_ms, proc_ms, phys_ms]
	
	_audit_lbl_render.text = " GPU PIPELINE & GEOMETRY\n  Draw Calls: %d  (Budget <1500)  |  3D Meshes: %d\n  Triangles: %s  |  VRAM: %.1f MB" % [draw_calls, objs, _format_num(prims), vram_mb]
	
	_audit_lbl_memory.text = " MEMORY & SCENE GRAPH\n  Static RAM: %.1f MB  |  Peak: %.1f MB\n  Scene Nodes: %d" % [ram_mb, peak_ram_mb, nodes]
	
	_audit_lbl_physics.text = " SIMULATION & NETWORK\n  Active Bodies: %d  |  Collision Pairs: %d\n  Physics Target: 60 Hz  |  Net Ping: %d ms" % [phys_objs, col_pairs, _current_ping]
	
	# Bottleneck Reason Analysis
	var reasons: Array[String] = []
	if not is_focused:
		reasons.append("WINDOW UNFOCUSED (Click inside game window to unlock full 60Hz)")
	if draw_calls > 1500:
		reasons.append("HIGH DRAW CALLS (%d)" % draw_calls)
	if proc_ms > 12.0:
		reasons.append("SCRIPT CPU LOAD (%.1fms)" % proc_ms)
	if phys_ms > 10.0:
		reasons.append("PHYSICS BROADPHASE (%.1fms)" % phys_ms)
	if _current_ping > 90:
		reasons.append("HIGH NETWORK PING (%dms)" % _current_ping)
	if frame_ms > 16.6 and reasons.is_empty():
		reasons.append("GPU FILLRATE / SHADER BOUND")
		
	if reasons.is_empty():
		_audit_lbl_verdict.text = " AUDIT VERDICT: 60Hz+ FLUID (NO BOTTLENECK)"
		_audit_lbl_verdict.modulate = Color(0.3, 0.95, 0.4)
	else:
		_audit_lbl_verdict.text = " BOTTLENECK: " + " • ".join(reasons)
		_audit_lbl_verdict.modulate = Color(1.0, 0.45, 0.2)

func show_board(players: Dictionary, me: String) -> void:
	board_panel.visible = true
	_menu_scrim.visible = true
	_refresh_scoreboard(players, me)
	_update_audit_telemetry()

func hide_board() -> void:
	board_panel.visible = false
	_menu_scrim.visible = pause_panel.visible
	scoreboard_closed.emit()

func is_board_visible() -> bool:
	return is_instance_valid(board_panel) and board_panel.visible

func set_paused(paused: bool) -> void:
	if paused and _chat_open:
		close_chat()
	pause_panel.visible = paused
	_menu_scrim.visible = paused or board_panel.visible

func _build_chat_ui() -> void:
	_chat_open_bg = StyleBoxFlat.new()
	_chat_open_bg.bg_color = Color(0.025, 0.04, 0.05, 0.78)
	_chat_open_bg.border_width_left = 1
	_chat_open_bg.border_width_right = 1
	_chat_open_bg.border_width_top = 1
	_chat_open_bg.border_color = Color(0.15, 0.28, 0.32, 0.45)
	_chat_open_bg.corner_radius_top_left = 4
	_chat_open_bg.corner_radius_top_right = 4
	_chat_open_bg.content_margin_left = 8
	_chat_open_bg.content_margin_right = 8
	_chat_open_bg.content_margin_top = 6
	_chat_open_bg.content_margin_bottom = 4

	_chat_root = VBoxContainer.new()
	_chat_root.name = "BattleChat"
	_chat_root.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_chat_root.offset_left = 28
	_chat_root.offset_right = 388
	_chat_root.offset_top = -320
	_chat_root.offset_bottom = -82
	_chat_root.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_chat_root.alignment = BoxContainer.ALIGNMENT_END
	_chat_root.add_theme_constant_override("separation", 0)
	_chat_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chat_root.z_index = 6
	add_child(_chat_root)

	_chat_history_panel = PanelContainer.new()
	_chat_history_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chat_history_panel.add_theme_stylebox_override("panel", _chat_idle_bg)
	_chat_history_panel.visible = false
	_chat_root.add_child(_chat_history_panel)

	_chat_list = VBoxContainer.new()
	_chat_list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chat_list.add_theme_constant_override("separation", 2)
	_chat_history_panel.add_child(_chat_list)

	_chat_input_bar = PanelContainer.new()
	_chat_input_bar.visible = false
	var input_bg := StyleBoxFlat.new()
	input_bg.bg_color = Color(0.03, 0.055, 0.068, 0.92)
	input_bg.border_width_left = 1
	input_bg.border_width_right = 1
	input_bg.border_width_bottom = 1
	input_bg.border_width_top = 1
	input_bg.border_color = Color(0.18, 0.65, 0.72, 0.65)
	input_bg.corner_radius_bottom_left = 4
	input_bg.corner_radius_bottom_right = 4
	input_bg.content_margin_left = 6
	input_bg.content_margin_right = 6
	input_bg.content_margin_top = 4
	input_bg.content_margin_bottom = 4
	_chat_input_bar.add_theme_stylebox_override("panel", input_bg)
	_chat_root.add_child(_chat_input_bar)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	_chat_input_bar.add_child(row)

	_chat_channel_btn = Button.new()
	_chat_channel_btn.text = "ALL"
	_chat_channel_btn.focus_mode = Control.FOCUS_NONE
	_chat_channel_btn.custom_minimum_size = Vector2(54, 24)
	_chat_channel_btn.add_theme_font_size_override("font_size", 11)
	_chat_channel_btn.pressed.connect(_toggle_chat_channel)
	row.add_child(_chat_channel_btn)

	_chat_input = LineEdit.new()
	_chat_input.max_length = 140
	_chat_input.placeholder_text = "Type message... (Enter send · Tab channel · Esc)"
	_chat_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chat_input.add_theme_font_size_override("font_size", 12)
	_chat_input.text_submitted.connect(_on_chat_line_submitted)
	_chat_input.gui_input.connect(_on_chat_input_gui_input)
	row.add_child(_chat_input)

func _chat_team_channel_available() -> bool:
	return not GameState.practice_mode and GameState.selected_mode in ["TDM", "CONQUEST"]

func _apply_chat_channel(channel: String) -> void:
	if channel.to_upper() == "TEAM" and _chat_team_channel_available():
		_chat_channel = "TEAM"
		if is_instance_valid(_chat_channel_btn):
			_chat_channel_btn.text = "TEAM"
			_chat_channel_btn.add_theme_color_override("font_color", Color("54b5ff"))
	else:
		_chat_channel = "ALL"
		if is_instance_valid(_chat_channel_btn):
			_chat_channel_btn.text = "ALL"
			_chat_channel_btn.add_theme_color_override("font_color", WarUI.CYAN)

func _toggle_chat_channel() -> void:
	if not _chat_team_channel_available():
		_apply_chat_channel("ALL")
		return
	_apply_chat_channel("TEAM" if _chat_channel == "ALL" else "ALL")

func is_chat_open() -> bool:
	return _chat_open

func open_chat(channel: String = "ALL") -> void:
	if CrazySDK.is_chat_disabled():
		close_chat()
		return
	if not is_instance_valid(_chat_input_bar): return
	_apply_chat_channel(channel)
	_chat_open = true
	_chat_input.text = ""
	_chat_input_bar.visible = true
	_chat_history_panel.add_theme_stylebox_override("panel", _chat_open_bg)
	_refresh_chat_display()
	_chat_input.call_deferred("grab_focus")

func close_chat() -> void:
	_chat_open = false
	if is_instance_valid(_chat_input):
		if _chat_input.is_inside_tree():
			_chat_input.release_focus()
		_chat_input.text = ""
	if is_instance_valid(_chat_input_bar):
		_chat_input_bar.visible = false
	if is_instance_valid(_chat_history_panel):
		_chat_history_panel.add_theme_stylebox_override("panel", _chat_idle_bg)
	_refresh_chat_display()

func _on_chat_input_gui_input(event: InputEvent) -> void:
	if not _chat_open: return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_TAB or event.physical_keycode == KEY_TAB:
			_toggle_chat_channel()
			get_viewport().set_input_as_handled()
		elif event.keycode == KEY_ESCAPE or event.physical_keycode == KEY_ESCAPE:
			close_chat()
			chat_closed.emit()
			get_viewport().set_input_as_handled()

func _on_chat_line_submitted(raw_text: String) -> void:
	var clean := raw_text.replace("\r", " ").replace("\n", " ").strip_edges()
	var selected_channel := _chat_channel
	close_chat()
	if not clean.is_empty():
		chat_submitted.emit(clean, selected_channel)
	else:
		chat_closed.emit()

func add_chat_message(sender: String, team: String, channel: String, text: String, historical: bool = false) -> void:
	if CrazySDK.is_chat_disabled():
		return
	if not is_instance_valid(_chat_list): return
	var clean := text.strip_edges()
	if clean.is_empty(): return
	var tag := "[TEAM]" if channel.to_upper() == "TEAM" else "[ALL]"
	var lbl := Label.new()
	lbl.text = "%s %s: %s" % [tag, sender, clean]
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.add_theme_font_size_override("font_size", 12)
	var col := WarUI.TEXT
	if sender == GameState.username:
		col = WarUI.ACCENT
	elif channel.to_upper() == "TEAM":
		col = Color("54b5ff")
	elif team == "A":
		col = Color("7bc7ff")
	elif team == "B":
		col = Color("ff8c82")
	lbl.add_theme_color_override("font_color", col)
	_chat_list.add_child(lbl)
	var now_ms := Time.get_ticks_msec()
	_chat_entries.append({
		"label": lbl,
		"posted_ms": now_ms - CHAT_IDLE_FADE_MS if historical else now_ms,
	})
	while _chat_entries.size() > MAX_CHAT_ENTRIES:
		var dropped: Dictionary = _chat_entries.pop_front()
		var old_lbl: Label = dropped.get("label")
		if is_instance_valid(old_lbl):
			old_lbl.queue_free()
	_refresh_chat_display()
	if not historical and sender != GameState.username:
		Audio.ui_btn_click()

func clear_chat() -> void:
	close_chat()
	for entry in _chat_entries:
		var lbl: Label = entry.get("label")
		if is_instance_valid(lbl):
			lbl.queue_free()
	_chat_entries.clear()
	if is_instance_valid(_chat_history_panel):
		_chat_history_panel.visible = false

func _refresh_chat_display() -> void:
	if not is_instance_valid(_chat_history_panel): return
	var now_ms := Time.get_ticks_msec()
	var total := _chat_entries.size()
	var max_show := MAX_CHAT_VISIBLE_OPEN if _chat_open else MAX_CHAT_VISIBLE_IDLE
	var min_idx := maxi(0, total - max_show)
	var any_visible := false
	for i in total:
		var entry := _chat_entries[i]
		var lbl: Label = entry.get("label")
		if not is_instance_valid(lbl): continue
		if i < min_idx:
			lbl.visible = false
			continue
		if _chat_open:
			lbl.visible = true
			lbl.modulate.a = 1.0
			any_visible = true
		else:
			var age_ms := now_ms - int(entry.get("posted_ms", 0))
			if age_ms >= CHAT_IDLE_FADE_MS:
				lbl.visible = false
			else:
				lbl.visible = true
				var remaining := float(CHAT_IDLE_FADE_MS - age_ms) / 1500.0
				lbl.modulate.a = clampf(remaining, 0.0, 1.0)
				any_visible = true
	_chat_history_panel.visible = any_visible

func set_ping(ms: int) -> void:
	_current_ping = ms
	ping_label.text = ("PING %dms" % ms) if ms > 0 else ""

func _process(delta: float) -> void:
	if not visible: return
	if not _chat_open and not _chat_entries.is_empty():
		_chat_refresh_timer += delta
		if _chat_refresh_timer >= 0.1:
			_chat_refresh_timer = 0.0
			_refresh_chat_display()
	update_player_header()
	_update_ability_card()
	if not death_panel.visible:
		_hud_canvas_t += delta
		var do_canvas_redraw := _hud_canvas_t >= 0.033
		if do_canvas_redraw:
			_hud_canvas_t = 0.0
		var players := get_tree().get_nodes_in_group("local_player")
		if not players.is_empty() and is_instance_valid(players[0]):
			var lp = players[0]
			var lp_pos: Vector3 = lp.global_position
			var lp_yaw: float = lp.body_yaw if "body_yaw" in lp else lp.global_rotation.y
			if is_instance_valid(_tactical_radar):
				_tactical_radar.player_pos = lp_pos
				_tactical_radar.player_yaw = lp_yaw
				_tactical_radar.update_sweep(delta)
				var contact_idx := 0
				for rem in get_tree().get_nodes_in_group("remote_players"):
					if is_instance_valid(rem) and not rem.get("dead"):
						var entry: Dictionary
						if contact_idx < _radar_contacts.size():
							entry = _radar_contacts[contact_idx]
						else:
							entry = {}
							_radar_contacts.append(entry)
						entry["pos"] = rem.global_position
						entry["friendly"] = rem._is_friendly() if rem.has_method("_is_friendly") else false
						contact_idx += 1
				_radar_contacts.resize(contact_idx)
				_tactical_radar.contacts = _radar_contacts
				if do_canvas_redraw:
					_tactical_radar.queue_redraw()
			if is_instance_valid(_compass_ribbon):
				_compass_ribbon.player_pos = lp_pos
				_compass_ribbon.player_yaw = lp_yaw
				if is_instance_valid(_tactical_radar):
					_compass_ribbon.objectives = _tactical_radar.objectives
				if do_canvas_redraw:
					_compass_ribbon.queue_redraw()
	var eq_txt := "[G] %s ×%d" % [GameState.THROWABLES[GameState.selected_throwable]["name"], GameState.throwables_remaining]
	if equipment_label.text != eq_txt:
		equipment_label.text = eq_txt
	_controls_hint.visible = not death_panel.visible and (not is_instance_valid(_sensor_reticle) or not _sensor_reticle.visible)
	
	if is_instance_valid(_missile_guidance_hud):
		var main_scene = get_tree().current_scene
		if main_scene and "weapons" in main_scene and is_instance_valid(main_scene.weapons):
			_missile_guidance_hud.weapons_ref = main_scene.weapons
			var cur_cfg: Dictionary = main_scene.weapons.current_config()
			_missile_guidance_hud.visible = cur_cfg.has("missile_speed") and not death_panel.visible
		else:
			_missile_guidance_hud.visible = false
	
	if not _active_missile_threats.is_empty():
		var expired_ids: Array[int] = []
		for m_id in _active_missile_threats:
			var threat: Dictionary = _active_missile_threats[m_id]
			var t: float = float(threat.get("timer", 0.0)) - delta
			threat["timer"] = t
			if t <= 0.0:
				expired_ids.append(int(m_id))
		if not expired_ids.is_empty():
			for m_id in expired_ids:
				_active_missile_threats.erase(m_id)
			_update_missile_threat_display()
		elif is_instance_valid(_missile_alert_box) and _missile_alert_box.visible:
			var pulse := sin(Time.get_ticks_msec() * 0.018) * 0.35 + 0.65
			_missile_alert_box.modulate.a = pulse
	elif _missile_lock_timer > 0.0:
		_missile_lock_timer = 0.0
	
	# Real-time hardware and engine audit telemetry + live combat roster refresh while TAB is held
	if is_instance_valid(board_panel) and board_panel.visible:
		_audit_timer -= delta
		if _audit_timer <= 0.0:
			_audit_timer = 0.25
			_update_audit_telemetry()
		_scoreboard_timer -= delta
		if _scoreboard_timer <= 0.0:
			_scoreboard_timer = 0.25
			var scene = get_tree().current_scene
			if scene and scene.has_method("get_full_scoreboard_roster"):
				_refresh_scoreboard(scene.get_full_scoreboard_roster(), GameState.username)

	_fps_timer -= delta
	if _fps_timer <= 0.0:
		_fps_timer = 0.2
		var fps := Engine.get_frames_per_second()
		var ms := 1000.0 / maxf(float(fps), 1.0)
		if is_instance_valid(fps_label):
			fps_label.text = "%d FPS (%.1fms)" % [fps, ms]
			if fps >= 55:
				fps_label.modulate = Color(0.4, 0.95, 0.4)
			elif fps >= 30:
				fps_label.modulate = Color(1.0, 0.85, 0.3)
			else:
				fps_label.modulate = Color(1.0, 0.35, 0.3)

	if _hit_t > 0.0:
		_hit_t -= delta
		if _hit_t <= 0.0:
			hitmarker.modulate.a = 0.0
		else:
			hitmarker.scale = Vector2.ONE * hitmarker_scale
			
	var had_damage_feedback := _hurt_flash_t > 0.0 or not _damage_arcs.is_empty()
	_hurt_flash_t = maxf(0.0, _hurt_flash_t - delta)
	if had_damage_feedback and is_instance_valid(damage_overlay): damage_overlay.queue_redraw()

	# Update damage arc indicators
	var kept_arcs: Array = []
	for arc in _damage_arcs:
		arc["life"] = float(arc["life"]) - delta
		if float(arc["life"]) > 0.0:
			kept_arcs.append(arc)
	if kept_arcs.size() != _damage_arcs.size():
		_damage_arcs = kept_arcs
		if is_instance_valid(damage_overlay):
			damage_overlay.queue_redraw()
			
	# Low health vignette pulsing
	var hp := float(health_bar.value)
	var max_val := maxf(1.0, float(health_bar.max_value))
	var is_critical := (hp / max_val) <= 0.25 and hp > 0.0
	if is_critical:
		_low_hull_alarm_timer -= delta
		if _low_hull_alarm_timer <= 0.0:
			Audio.low_hull_alarm()
			_low_hull_alarm_timer = 2.4
	else:
		_low_hull_alarm_timer = 0.0
	if is_instance_valid(_hull_critical_label):
		_hull_critical_label.visible = is_critical
		if is_critical:
			_hull_critical_label.modulate.a = sin(Time.get_ticks_msec() * 0.008) * 0.4 + 0.6
	if hp < 35.0 and hp > 0.0:
		_low_hp_pulse += delta * 4.0
		low_hp_vignette.color.a = (sin(_low_hp_pulse) * 0.5 + 0.5) * 0.25 * (1.0 - hp / 35.0)
	else:
		low_hp_vignette.color.a = 0.0

func _update_ability_card() -> void:
	pass

func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F3:
		fps_label.visible = not fps_label.visible

func _exit_tree() -> void:
	clear_missile_lock(0)
	clear_feed()
	_chat_entries.clear()
	_radar_contacts.clear()
	_sb_rows.clear()
	_sb_team_a_order.clear()
	_sb_team_b_order.clear()
	if is_instance_valid(killer_viewport) and not killer_viewport.is_inside_tree():
		killer_viewport.free()
