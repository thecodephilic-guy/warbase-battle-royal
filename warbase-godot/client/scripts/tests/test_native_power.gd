extends Node

var failures := 0

func check(ok: bool, message: String) -> void:
	if not ok: failures += 1
	print("PASS: " if ok else "FAIL: ", message)

func _ready() -> void:
	call_deferred("_run")

func _run() -> void:
	var MainScript = load("res://scripts/core/Main.gd")
	check(MainScript.can_instantiate(), "Main script parses")
	var mac_policy: Dictionary = MainScript.native_render_policy(Vector2(2880, 1620), "high", "macOS")
	check(int(mac_policy["mode"]) == Viewport.SCALING_3D_MODE_METALFX_SPATIAL and float(mac_policy["scale"]) < 0.75, "macOS Retina uses MetalFX Spatial upscaling")
	var win_4k: Dictionary = MainScript.native_render_policy(Vector2(3840, 2160), "high", "Windows")
	check(int(win_4k["mode"]) == Viewport.SCALING_3D_MODE_FSR and is_equal_approx(float(win_4k["scale"]), 0.5), "Windows 4K uses AMD FSR 1 at 1080p budget")
	var win_1080: Dictionary = MainScript.native_render_policy(Vector2(1920, 1080), "high", "Windows")
	check(int(win_1080["mode"]) == Viewport.SCALING_3D_MODE_BILINEAR and is_equal_approx(float(win_1080["scale"]), 1.0), "Windows 1080p high stays native 1.0 without upscaling overhead")
	var win_1440_med: Dictionary = MainScript.native_render_policy(Vector2(2560, 1440), "medium", "Windows")
	check(int(win_1440_med["mode"]) == Viewport.SCALING_3D_MODE_FSR and absf(float(win_1440_med["scale"]) - 0.625) < 0.01, "Windows 1440p medium uses FSR 900p budget")
	var original_fps := GameState.target_fps
	GameState.target_fps = 120
	GameState._set_window_active(false)
	check(Engine.max_fps == 30, "background rendering capped at 30 FPS")
	GameState._set_window_active(true)
	check(Engine.max_fps == 120, "foreground restores selected FPS")
	GameState.target_fps = original_fps
	GameState.apply_frame_limit()

	var original_quality := GameState.graphics_quality
	GameState.set_graphics_quality("ultra")
	check(GameState.graphics_quality == "ultra", "graphics quality sets to ultra")
	GameState.set_graphics_quality("invalid_preset")
	check(GameState.graphics_quality == "high", "invalid graphics quality falls back to high")
	GameState.set_graphics_quality(original_quality)
	var baseline_nodes := -1
	var baseline_orphans := -1
	for cycle in range(6):
		var hud = load("res://scripts/ui/HUD.gd").new()
		add_child(hud)
		await get_tree().process_frame
		hud.set_dead(true, 3)
		hud.show_killer_card("test", "ak47", "heli")
		check(hud.killer_viewport.render_target_update_mode == SubViewport.UPDATE_WHEN_VISIBLE, "killer preview renders only when visible")
		hud.set_dead(false, 0)
		check(hud.killer_viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED, "respawn disables killer preview")
		hud.queue_free()
		for frame in range(3): await get_tree().process_frame
		var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
		var orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		if cycle == 0:
			baseline_nodes = nodes
			baseline_orphans = orphans
		else:
			check(nodes == baseline_nodes and orphans == baseline_orphans, "HUD teardown node/orphan counts remain stable")

	# Full match deploy/teardown lifecycle stability
	var main_scene = load("res://scenes/Main.tscn")
	var main = main_scene.instantiate()
	add_child(main)
	if is_instance_valid(main.menu):
		main.menu.set_process(false)
		if is_instance_valid(main.menu._lobby_adapter):
			main.menu._lobby_adapter.stop()
		for req in main.menu.find_children("*", "HTTPRequest", true, false):
			req.cancel_request()
			req.queue_free()
	for frame in range(3): await get_tree().process_frame

	var orig_practice := GameState.practice_mode
	var orig_map := GameState.selected_map
	GameState.practice_mode = true
	GameState.selected_map = "industrial"

	# Live High -> Ultra -> High graphics quality switching on a single Main instance
	GameState.set_graphics_quality("high")
	main._start_match({})
	for frame in range(2): await get_tree().process_frame
	check(main.get_viewport().msaa_3d == Viewport.MSAA_2X, "high quality applies 2x MSAA live")
	if is_instance_valid(main.map_builder) and is_instance_valid(main.map_builder._env):
		check(not main.map_builder._env.sdfgi_enabled, "high quality disables SDFGI live")
	GameState.set_graphics_quality("ultra")
	check(main.get_viewport().msaa_3d == Viewport.MSAA_4X, "switching to ultra applies 4x MSAA live")
	if is_instance_valid(main.map_builder) and is_instance_valid(main.map_builder._env):
		check(main.map_builder._env.sdfgi_enabled and main.map_builder._env.volumetric_fog_enabled and is_equal_approx(main.map_builder._env.volumetric_fog_density, 0.0065), "switching to ultra enables SDFGI and volumetric fog with authored density live")
	GameState.set_graphics_quality("high")
	check(main.get_viewport().msaa_3d == Viewport.MSAA_2X, "switching back to high restores 2x MSAA live")
	if is_instance_valid(main.map_builder) and is_instance_valid(main.map_builder._env):
		check(not main.map_builder._env.sdfgi_enabled and not main.map_builder._env.volumetric_fog_enabled, "switching back to high disables SDFGI and volumetric fog live")

	# Scoreboard row identity reuse & departed cleanup
	var roster := {
		"p1": {"name": "Alpha", "kills": 3, "deaths": 1, "health": 100, "team": "A"},
		"p2": {"name": "Bravo", "kills": 1, "deaths": 2, "health": 80, "team": "A"},
	}
	main.hud.show_board(roster, "p1")
	var row_p1_id: int = main.hud._sb_rows["p1"]["row"].get_instance_id()
	var row_p2_id: int = main.hud._sb_rows["p2"]["row"].get_instance_id()
	roster["p2"]["kills"] = 5
	roster["p2"]["health"] = 0
	main.hud._refresh_scoreboard(roster, "p1")
	check(main.hud._sb_rows["p1"]["row"].get_instance_id() == row_p1_id and main.hud._sb_rows["p2"]["row"].get_instance_id() == row_p2_id,
		"scoreboard refresh reuses existing row nodes on score/rank update")
	check(main.hud._sb_rows["p2"]["row"].get_index() == 0 and main.hud._sb_rows["p1"]["row"].get_index() == 1,
		"scoreboard reorders row nodes when kill ranking changes")
	check(main.hud._sb_rows["p2"]["hp_lbl"].text == "DOWN", "scoreboard updates changed health label in-place")
	roster.erase("p2")
	main.hud._refresh_scoreboard(roster, "p1")
	check(not main.hud._sb_rows.has("p2"), "scoreboard removes departed player row")
	main.hud.hide_board()

	# Radar contact storage reuse across frames
	var mock_remote := Node3D.new()
	mock_remote.add_to_group("remote_players")
	main.world.add_child(mock_remote)
	mock_remote.global_position = Vector3(10.0, 2.0, 10.0)
	main.hud._process(0.016)
	var first_contacts_size: int = main.hud._radar_contacts.size()
	var first_entry: Dictionary = main.hud._radar_contacts[0] if first_contacts_size > 0 else {}
	mock_remote.global_position = Vector3(15.0, 2.0, 12.0)
	main.hud._process(0.016)
	check(first_contacts_size == 1 and main.hud._radar_contacts.size() == 1 and is_same(main.hud._radar_contacts[0], first_entry),
		"HUD radar contacts reuse dictionary entries across frames")
	check(main.hud._radar_contacts[0]["pos"].is_equal_approx(Vector3(15.0, 2.0, 12.0)),
		"HUD radar contacts update position in-place")
	mock_remote.queue_free()

	main._quit_to_menu()
	for frame in range(5): await get_tree().process_frame

	# Homescreen UI tab, mission card, settings & modal verification
	check(is_instance_valid(main.menu._mission_map_label) and not main.menu._mission_map_label.text.is_empty(), "homescreen displays active deployment map")
	main.menu._switch_tab(main.menu.FeatureTab.SETTINGS)
	var first_settings_drawer = main.menu.drawer_content
	main.menu._switch_tab(main.menu.FeatureTab.MULTIPLAYER)
	check(is_instance_valid(main.menu.join_btn) and main.menu.join_btn.is_visible_in_tree(), "multiplayer join button visible")
	main.menu._switch_tab(main.menu.FeatureTab.SETTINGS)
	check(main.menu.drawer_content == first_settings_drawer, "settings drawer is reused across tab switches without rebuilding")
	main.menu._open_create_server_modal()
	check(main.menu.create_modal.visible and main.menu._modal_scrim.visible, "create match modal opens with backdrop scrim")
	main.menu._close_create_server_modal()
	check(not main.menu.create_modal.visible and not main.menu._modal_scrim.visible, "create match modal closes cleanly with scrim")
	main.menu._switch_tab(main.menu.FeatureTab.HOME)

	var match_baseline_nodes := -1
	var match_baseline_orphans := -1
	for cycle in range(4):
		main._start_match({})
		for frame in range(3): await get_tree().process_frame
		check(main.phase == 1, "match cycle %d started in PLAYING phase" % cycle)
		main._quit_to_menu()
		for frame in range(5): await get_tree().process_frame
		check(main.phase == 0, "match cycle %d returned to MENU phase" % cycle)
		var m_nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
		var m_orphans := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		if cycle == 0:
			match_baseline_nodes = m_nodes
			match_baseline_orphans = m_orphans
		else:
			check(m_nodes == match_baseline_nodes and m_orphans == match_baseline_orphans,
				"match teardown cycle %d node/orphan counts stable (nodes=%d, orphans=%d)" % [cycle, m_nodes, m_orphans])

	GameState.practice_mode = orig_practice
	GameState.selected_map = orig_map
	main.queue_free()
	for frame in range(3): await get_tree().process_frame

	print("NATIVE_POWER_TEST failures=", failures)
	get_tree().quit(failures)
