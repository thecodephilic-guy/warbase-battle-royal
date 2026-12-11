extends Node

var failures := 0

func _ready() -> void:
	call_deferred("_run")

func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
	print("PASS: " if ok else "FAIL: ", message)

func _run() -> void:
	var hud_script = load("res://scripts/ui/HUD.gd")
	var hud = hud_script.new()
	add_child(hud)
	await get_tree().process_frame

	# 1. Initially no threats
	check(hud.get_active_missile_threat_count() == 0, "initially 0 active missile threats")
	check(not hud._missile_alert_box.visible, "missile alert box initially hidden")
	check(not hud._tactical_radar.missile_threat, "tactical radar initially clear")
	check(not hud._compass_ribbon.missile_warning, "compass ribbon initially clear")

	# 2. Show missile A (id: 101, dist: 60, dir: Vector3(0, 0, -1))
	hud.show_missile_lock(101, 60, Vector3(0, 0, -1))
	check(hud.get_active_missile_threat_count() == 1, "threat count is 1 after missile A")
	check(hud._missile_alert_box.visible, "missile alert box visible for missile A")
	check(hud._tactical_radar.missile_threat and hud._tactical_radar.missile_threat_dist == 60, "tactical radar tracks missile A dist")
	check(hud._compass_ribbon.missile_warning and hud._compass_ribbon.missile_dist == 60, "compass ribbon tracks missile A dist")

	# 3. Show missile B (id: 202, dist: 30, dir: Vector3(1, 0, 0)) - closer threat
	hud.show_missile_lock(202, 30, Vector3(1, 0, 0))
	check(hud.get_active_missile_threat_count() == 2, "threat count is 2 after missile B")
	check(hud._missile_alert_box.visible, "missile alert box visible for dual threat")
	check(hud._tactical_radar.missile_threat and hud._tactical_radar.missile_threat_dist == 30, "tactical radar switches to nearest threat (B, 30m)")
	check(hud._tactical_radar.missile_threat_dir == Vector3(1, 0, 0), "tactical radar tracks nearest threat direction")
	check(hud._compass_ribbon.missile_dist == 30, "compass ribbon tracks nearest threat dist")

	# 4. Clear missile A (id: 101). Missile B must remain visible on alert/radar/compass!
	hud.clear_missile_lock(101)
	check(hud.get_active_missile_threat_count() == 1, "threat count is 1 after clearing missile A")
	check(hud._missile_alert_box.visible, "missile alert box remains visible for remaining missile B")
	check(hud._tactical_radar.missile_threat and hud._tactical_radar.missile_threat_dist == 30, "tactical radar retains missile B warning")
	check(hud._compass_ribbon.missile_warning and hud._compass_ribbon.missile_dist == 30, "compass retains missile B warning")

	# 5. Repeated and unknown break IDs must be safe no-ops and preserve active threat B
	hud.clear_missile_lock(101) # repeated
	hud.clear_missile_lock(9999) # unknown
	check(hud.get_active_missile_threat_count() == 1, "repeated and unknown break IDs preserve active threat B")
	check(hud._missile_alert_box.visible and hud._tactical_radar.missile_threat, "indicators remain active after unknown break IDs")

	# 6. Clear missile B (id: 202). All indicators must disappear!
	hud.clear_missile_lock(202)
	check(hud.get_active_missile_threat_count() == 0, "threat count is 0 after clearing missile B")
	check(not hud._missile_alert_box.visible, "missile alert box hidden after clearing all missiles")
	check(not hud._tactical_radar.missile_threat, "tactical radar cleared after clearing all missiles")
	check(not hud._compass_ribbon.missile_warning, "compass ribbon cleared after clearing all missiles")

	# 7. Individual expiry test: Show C and D, advance time so C expires while D remains active
	hud.show_missile_lock(303, 70, Vector3(0, 0, -1))
	hud.show_missile_lock(404, 50, Vector3(-1, 0, 0))
	check(hud.get_active_missile_threat_count() == 2, "dual threats C and D established")
	hud._active_missile_threats[303]["timer"] = 0.05
	hud._active_missile_threats[404]["timer"] = 2.0
	hud._process(0.1) # C should expire, D should remain
	check(hud.get_active_missile_threat_count() == 1, "threat C expired individually")
	check(hud.get_active_missile_threat(404) != {}, "threat D remains active after C expiry")
	check(hud._missile_alert_box.visible and hud._tactical_radar.missile_threat_dist == 50, "display recomputed to threat D")

	# 8. Teardown / death clears all threats
	hud.set_dead(true, 3)
	check(hud.get_active_missile_threat_count() == 0, "set_dead clears all missile threats")
	check(not hud._missile_alert_box.visible, "missile alert box cleared on death")

	remove_child(hud)
	hud.free()
	await get_tree().process_frame
	print("HUD_MISSILE_THREAT_TEST failures=%d" % failures)
	get_tree().quit(failures)
