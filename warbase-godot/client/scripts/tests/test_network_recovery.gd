extends SceneTree
var failures := 0
func _initialize() -> void: call_deferred("run")
func check(ok: bool, label: String) -> void:
	if not ok: failures += 1
	print("PASS: " if ok else "FAIL: ",label)
func run() -> void:
	var qa_probe = load("res://scripts/qa/OfficialProbe.gd")
	check(qa_probe.can_instantiate(),"native and Web release QA probe compiles")
	var audio = root.get_node("Audio")
	check(audio.AUDIO_ENABLED and audio._streams.size() >= 10, "procedural audio engine online with synthesized sound bank")
	var state = root.get_node("GameState")
	state.practice_mode = true
	state.selected_map = "industrial"
	state.username = "QA_RECOVERY"
	change_scene_to_file("res://scenes/Main.tscn")
	while current_scene == null: await process_frame
	var main = current_scene
	main._on_deploy()
	await physics_frame
	await physics_frame
	state.practice_mode = false
	var baseline := Vector3(-20,1,-10)
	var current := baseline + Vector3(0,0,-5)
	main.player.global_position = current
	var me := {"x":baseline.x,"y":baseline.y,"z":baseline.z,"health":100,"ammo":30,"weapon":"ak47","team":"A"}
	var snapshot := {"protocol_version":state.GAME_PROTOCOL_VERSION,"map_name":"industrial","players":{state.username:me},"vehicles":{},"time_of_day":"noon"}
	main.player.is_dead = true
	main.player.health = 0
	main.phase = main.Phase.DEAD
	main.player.set_meta("respawn_requested", true)
	me["is_dead"] = true
	me["health"] = 0
	main._on_state(snapshot)
	check(main.player.is_dead,"authoritative death cannot be bypassed by a pending respawn")
	me["is_dead"] = false
	me["health"] = 100
	main._on_state(snapshot)
	check(not main.player.is_dead and main.phase == main.Phase.PLAYING and main.player.health == 100,"authoritative living snapshot recovers a latched respawn screen")
	check(not main.player.get_meta("respawn_requested",true),"respawn recovery clears the outstanding request")
	var remote_script = load("res://scripts/net/RemotePlayer.gd")
	var first_remote: Node = remote_script.create("payload_a", {"team":"B", "weapon":"ak47", "x":-20.0, "y":1.0, "z":-10.0})
	var second_remote: Node = remote_script.create("payload_b", {"team":"B", "weapon":"ak47", "x":-18.0, "y":1.0, "z":-10.0})
	main.world.add_child(first_remote)
	main.world.add_child(second_remote)
	await process_frame
	first_remote.push_state({"team":"B", "weapon":"m4", "x":-20.0, "y":1.0, "z":-10.0})
	var first_visual: Node = first_remote.get("drone")
	var second_visual: Node = second_remote.get("drone")
	check(first_visual.get("weapon_id") == "m4" and second_visual.get("weapon_id") == "ak47" and first_visual.call("get_payload") != second_visual.call("get_payload"),
		"remote payload changes update one drone without mutating another actor")
	first_remote.free()
	second_remote.free()
	main.mp.set_process(false)
	main.mp.clear()
	var peers := {}
	for i in 20: peers["peer_%d"%i]={"x":float(i*2),"y":1.0,"z":-10.0,"health":100,"weapon":"ak47"}
	main.mp._on_state({"players":peers})
	check(main.mp.remotes.size()==20 and main.mp._pending_build_jobs.size()==20,"join bursts queue visual builds with immediate hit representation")
	main.mp._process(1.0/60)
	check(main.mp._pending_build_jobs.size() < 20,"frame budget drains queued visual builds")
	var removed_id: String = main.mp.remotes.keys()[0]
	main.mp._on_state({"players":{},"removed_players":[removed_id,"peer_19"]})
	check(not main.mp.remotes.has(removed_id) and not main.mp._pending_build_jobs.has("peer_19") and not state.players.has(removed_id),"departed actors and queued bots disappear without a three-second ghost")
	var expired := MeshInstance3D.new()
	var weak: WeakRef = weakref(expired)
	expired.free()
	main.weapons._decals.clear()
	for index in main.weapons.MAX_DECALS: main.weapons._decals.append(weak)
	main.weapons._spawn_impact(Vector3(-20,1,-10),Vector3.UP)
	check(main.weapons._decals.size()==1 and main.weapons._decals[0].get_ref()!=null,"expired impact decals cannot break later metallic hit effects")
	var world_geom = load("res://scripts/net/ColyseusWorldGeometry.gd")
	world_geom.set_map_override("industrial")
	var spawn_pos: Vector3 = world_geom.get_authored_spawns()[0] + Vector3.UP * 0.9
	var net_probe = load("res://scripts/net/ColyseusNetwork.gd").new()
	net_probe._reconciled_instance = {"is_dead": false, "health": 45.0}
	var damaged_state := {"x": spawn_pos.x, "y": spawn_pos.y, "z": spawn_pos.z, "vx": 0.0, "vy": 0.0, "vz": 0.0}
	var forward_cmd := {"move_x": 0.0, "move_y": 0.0, "move_z": 1.0, "yaw": 0.0, "sprint": 0.0, "crouch": 0.0, "jump": 0.0, "mobility_mode": "wheels"}
	for _step in 15:
		net_probe._predict_server_step({"dt": 1.0 / 60.0}, damaged_state, forward_cmd)
	var moved_dist := Vector2(float(damaged_state["x"]) - spawn_pos.x, float(damaged_state["z"]) - spawn_pos.z).length()
	check(moved_dist > 0.05, "non-lethal damage preserves predicted ground-drone movement (moved=%.3fm)" % moved_dist)
	net_probe._reconciled_instance = {"is_dead": false, "health": 0.0}
	var zero_hp_state := {"x": spawn_pos.x, "y": spawn_pos.y, "z": spawn_pos.z, "vx": 0.0, "vy": 0.0, "vz": 0.0}
	net_probe._predict_server_step({"dt": 1.0 / 60.0}, zero_hp_state, forward_cmd)
	check(is_zero_approx(float(zero_hp_state["z"]) - spawn_pos.z), "zero health halts predicted client movement")
	var confirmed_hits := []
	var fake_room := Node.new()
	net_probe.room = fake_room
	net_probe._want_connection = true
	net_probe.connected = true
	var fake_input := {"sent": 0}
	net_probe._has_initial_state = false
	net_probe.local_reconciler = null
	net_probe.input_handle = fake_input
	net_probe._process(1.0 / 60.0)
	check(net_probe._last_steps_due == 0, "pre-initial-state frames do not flood input ticks before reconciler setup")
	var wing_flight: GDScript = load("res://scripts/drones/DroneFlight.gd")
	var wing_cruise: Dictionary = wing_flight.step(Vector3(0, 40, 0), Vector3(0, 0, -14), {"move_x": 0.0, "move_y": 0.0, "move_z": 1.0, "yaw": 0.0, "sprint": 1.0, "mobility_mode": "wing"}, 1.0 / 60.0)
	var wing_brake: Dictionary = wing_flight.step(Vector3(0, 40, 0), Vector3(0, 0, -14), {"move_x": 0.0, "move_y": 0.0, "move_z": -1.0, "yaw": 0.0, "sprint": 0.0, "mobility_mode": "wing"}, 1.0 / 60.0)
	check((wing_brake["velocity"] as Vector3).length() < (wing_cruise["velocity"] as Vector3).length(), "fixed-wing airbrake input (move_z=-1) decelerates consistently with server prediction")
	main.player.airbrake_active = true
	main.player.nitro_active = true
	main.player.kill()
	check(not main.player.airbrake_active and not main.player.nitro_active, "death resets active drone ability flags")
	main.player.airbrake_active = true
	main.player.respawn_at(spawn_pos)
	check(not main.player.airbrake_active and not main.player.nitro_active, "respawn clears residual airbrake/nitro flags")
	net_probe._reconciled_instance = {"is_dead": false, "health": 75.0}
	var exit_state := {"x": 0.0, "y": 40.0, "z": 0.0, "vx": 0.0, "vy": 0.0, "vz": -4.0}
	net_probe._predict_infantry_step({"dt": 1.0 / 60.0}, exit_state, {"vehicle_index": 0, "yaw": 0.0, "mobility_index": 4})
	check(float(exit_state["vx"]) == 0.0 and float(exit_state["vy"]) < -0.1 and float(exit_state["vz"]) < -3.9, "vehicle exit replay preserves wing mobility mode instead of falling back to quad")
	net_probe.hit_confirmed.connect(func(kind: String, amount: int) -> void: confirmed_hits.append([kind, amount]))
	net_probe._on_message("hit_confirmed", {"type": "headshot", "damage": 42}, fake_room, net_probe._connection_generation)
	check(confirmed_hits.size() == 1 and confirmed_hits[0] == ["headshot", 42], "hit confirmation events propagate to HUD and audio")
	net_probe.input_handle = null
	net_probe.room = null
	fake_room.free()
	net_probe.free()
	var target_remote: Node = remote_script.create("hit_target_a", {"team": "B", "weapon": "ak47", "x": -19.0, "y": 1.0, "z": -10.0, "health": 45.0, "is_dead": false})
	main.world.add_child(target_remote)
	await process_frame
	var hitbox_area: Area3D = target_remote.get("_torso_area")
	check(hitbox_area != null and hitbox_area.monitorable and hitbox_area.collision_layer == 4, "damaged living opponent retains monitorable server-authoritative hitbox")
	target_remote.push_state({"team": "B", "weapon": "ak47", "x": -19.0, "y": 1.0, "z": -10.0, "health": 0.0, "is_dead": true})
	check(not hitbox_area.monitorable and hitbox_area.collision_layer == 0, "dead opponent disables server-authoritative hitbox")
	target_remote.free()
	main._on_conn(false)
	check(not state.online_ready and main.hud._connection_status.visible,"connection interruption has a persistent synchronization banner")
	main._return_after_connection_error("Test room expired")
	check(main.phase==main.Phase.MENU and main.menu.visible,"terminal connection error returns to the room picker")
	print("NETWORK RECOVERY TEST: %d failures"%failures)
	quit(failures)
