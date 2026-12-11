extends Node

const DroneVisualScript := preload("res://scripts/drones/DroneVisual.gd")

class InstrumentedDroneVisual extends DroneVisual:
	var motion_calls := 0
	var aim_calls := 0
	var last_velocity := Vector3.ZERO

	func apply_motion(velocity: Vector3, yaw: float, pitch: float, is_dead: bool = false, ground_roll: float = 0.0, suspension_offsets: Array = []) -> void:
		motion_calls += 1
		last_velocity = velocity
		super.apply_motion(velocity, yaw, pitch, is_dead, ground_roll, suspension_offsets)

	func aim_payload_at(world_point: Vector3, both := false) -> void:
		aim_calls += 1
		super.aim_payload_at(world_point, both)

var failures := 0

func _check(condition: bool, message: String) -> void:
	if condition:
		print("PASS: ", message)
	else:
		push_error("FAIL: %s" % message)
		print("FAIL: ", message)
		failures += 1

func _ready() -> void:
	call_deferred("_run")

func _run() -> void:
	_test_single_motion_and_aim_invocation()
	_test_presentation_velocity_and_teleport()
	_test_terrain_sampling_position()
	_test_hitbox_layer_write_isolation()
	_test_cosmetic_ground_budget_and_invalidation()
	_test_stagger_offset_sampling_frequency_and_phase()
	print("REMOTE_VISUAL_OPTIMIZATION_TEST failures=", failures)
	get_tree().quit(failures)

func _test_single_motion_and_aim_invocation() -> void:
	var remote: WarRemote = load("res://scenes/RemotePlayer.tscn").instantiate()
	remote.player_id = "test_peer_1"
	add_child(remote)

	var instrument := InstrumentedDroneVisual.new()
	instrument.name = "InstrumentDrone"
	remote.add_child(instrument)
	remote.drone = instrument

	var pose1 := {
		"x": 0.0, "y": 2.0, "z": 0.0,
		"rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0,
		"pitch": 0.1, "yaw": 0.2, "anim": "run",
		"pose_time_ms": 1000, "is_dead": false
	}
	remote.apply_sdk_pose(pose1, 0.016)

	_check(instrument.motion_calls == 1, "first apply_sdk_pose invokes apply_motion exactly once")
	_check(instrument.aim_calls == 0, "weapon aim not called when no aim target is active")

	# Activate weapon aim
	remote.react_to_shot(Vector3(10.0, 2.0, 0.0))
	instrument.motion_calls = 0
	instrument.aim_calls = 0

	var pose2 := {
		"x": 0.5, "y": 2.0, "z": 0.0,
		"rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0,
		"pitch": 0.1, "yaw": 0.2, "anim": "run",
		"pose_time_ms": 1016, "is_dead": false
	}
	remote.apply_sdk_pose(pose2, 0.016)

	_check(instrument.motion_calls == 1, "subsequent apply_sdk_pose invokes apply_motion exactly once")
	_check(instrument.aim_calls == 1, "subsequent apply_sdk_pose invokes aim_payload_at exactly once")

	remote.free()

func _test_presentation_velocity_and_teleport() -> void:
	var remote: WarRemote = load("res://scenes/RemotePlayer.tscn").instantiate()
	remote.player_id = "test_peer_2"
	add_child(remote)

	var instrument := InstrumentedDroneVisual.new()
	remote.add_child(instrument)
	remote.drone = instrument

	# Initial pose at (0, 0, 0)
	remote.apply_sdk_pose({"x": 0.0, "y": 0.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1000}, 0.016)
	_check(remote.get_visual_velocity().is_equal_approx(Vector3.ZERO), "initial pose visual velocity is zero")

	# Move forward by 0.32m over delta = 0.016 (speed = 20 m/s)
	remote.apply_sdk_pose({"x": 0.32, "y": 0.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1016}, 0.016)
	_check(is_equal_approx(remote.get_visual_velocity().x, 20.0), "visual velocity is computed accurately from consecutive positions (20 m/s)")
	_check(is_equal_approx(instrument.last_velocity.x, 20.0), "applied motion velocity matches computed velocity (20 m/s)")

	# Send stationary pose at (0.32, 0, 0)
	remote.apply_sdk_pose({"x": 0.32, "y": 0.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1032}, 0.016)
	_check(remote.get_visual_velocity().is_equal_approx(Vector3.ZERO), "stationary pose resets velocity to zero")

	# Teleport > 8m in 1 frame (from 0.32 to 50.0)
	remote.apply_sdk_pose({"x": 50.0, "y": 0.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1048}, 0.016)
	_check(remote.get_visual_velocity().is_equal_approx(Vector3.ZERO), "teleport jump (>8m) resets visual velocity instead of spiking")
	_check(not remote.is_ground_cache_valid(), "teleport jump invalidates ground cache")

	remote.free()

func _test_terrain_sampling_position() -> void:
	var remote: WarRemote = load("res://scenes/RemotePlayer.tscn").instantiate()
	remote.player_id = "test_peer_3"
	remote.set_meta("init_state", {"mobility_mode": "tracked"})
	add_child(remote)

	# Start at position (10, 5, 10)
	remote.global_position = Vector3(10.0, 5.0, 10.0)
	remote._invalidate_ground_cache()

	# Move to (25, 2, 30) via apply_sdk_pose
	remote.apply_sdk_pose({"x": 25.0, "y": 2.0, "z": 30.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1000}, 0.016)

	# Verify sampled position was the new position, not the old position (10, 5, 10)
	_check(remote._last_ground_sample_pos.is_equal_approx(Vector3(25.0, 2.0, 30.0)), "ground surface sampling samples at new position, avoiding 1-frame terrain lag")

	remote.free()

func _test_hitbox_layer_write_isolation() -> void:
	var remote: WarRemote = load("res://scenes/RemotePlayer.tscn").instantiate()
	remote.player_id = "test_peer_4"
	add_child(remote)

	var area: Area3D = remote._hitbox_areas[0]
	_check(area.monitorable == true and area.collision_layer == 4, "initial hitbox is monitorable on layer 4")

	# Apply 10 poses while living
	for i in range(10):
		remote.apply_sdk_pose({"x": float(i), "y": 1.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1000 + i * 16, "is_dead": false}, 0.016)
	_check(area.monitorable == true and area.collision_layer == 4, "living actor hitboxes remain monitorable on layer 4")
	_check(remote._hitbox_state_dead == false, "hitbox state tracks alive correctly")

	# Transition to dead
	remote.apply_sdk_pose({"x": 10.0, "y": 1.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1200, "is_dead": true}, 0.016)
	_check(remote.dead == true, "actor transitioned to dead")
	_check(area.monitorable == false and area.collision_layer == 0, "death transition disables monitorable and clears collision layer to 0")
	_check(remote._hitbox_state_dead == true, "hitbox state tracks dead correctly")

	# Apply poses while dead
	remote.apply_sdk_pose({"x": 10.0, "y": 1.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1216, "is_dead": true}, 0.016)
	_check(area.monitorable == false and area.collision_layer == 0, "subsequent dead poses leave collision layers cleared")

	remote.free()

func _test_cosmetic_ground_budget_and_invalidation() -> void:
	var remote: WarRemote = load("res://scenes/RemotePlayer.tscn").instantiate()
	remote.player_id = "test_peer_5"
	remote.set_meta("init_state", {"mobility_mode": "wheels"})
	add_child(remote)

	# Initial pose samples ground and sets cache valid
	remote.apply_sdk_pose({"x": 0.0, "y": 1.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1000}, 0.016)
	_check(remote.is_ground_cache_valid(), "ground cache is valid after first sample")
	var initial_sample_pos = remote._last_ground_sample_pos

	# Next frame: stationary actor (delta position < 0.03m), timer < refresh interval (0.033s)
	remote.apply_sdk_pose({"x": 0.005, "y": 1.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1016}, 0.016)
	_check(remote._last_ground_sample_pos == initial_sample_pos, "stationary actor reuses cached ground surface without re-querying geometry")

	# Chassis switch invalidates ground cache
	remote.push_state({"mobility_mode": "tracked"})
	_check(not remote.is_ground_cache_valid(), "chassis switch invalidates ground cache")

	# Re-sample on next pose
	remote.apply_sdk_pose({"x": 0.01, "y": 1.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1032}, 0.016)
	_check(remote.is_ground_cache_valid(), "ground cache is refreshed for new chassis")

	# Airborne chassis (quad) resets ground pitch/roll
	remote.push_state({"mobility_mode": "quad"})
	remote.apply_sdk_pose({"x": 0.0, "y": 5.0, "z": 0.0, "rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0, "pose_time_ms": 1048}, 0.016)
	_check(remote._remote_pitch == 0.0 and remote._remote_roll == 0.0, "airborne chassis keeps level ground roll/pitch")

	remote.free()

func _test_stagger_offset_sampling_frequency_and_phase() -> void:
	var test_configs := [
		{"fps": 60, "frames": 60, "dt": 1.0 / 60.0, "min_samples": 28, "max_samples": 32},
		{"fps": 120, "frames": 120, "dt": 1.0 / 120.0, "min_samples": 28, "max_samples": 33},
		{"fps": 144, "frames": 144, "dt": 1.0 / 144.0, "min_samples": 28, "max_samples": 33},
	]
	var test_offsets := [0.0, 0.010, 0.020, 0.030]

	for cfg in test_configs:
		var fps: int = cfg["fps"]
		var frame_count: int = cfg["frames"]
		var dt: float = cfg["dt"]
		var min_expected: int = cfg["min_samples"]
		var max_expected: int = cfg["max_samples"]

		var frame_sample_counts := {}
		for f in range(frame_count):
			frame_sample_counts[f] = 0

		for offset_idx in range(test_offsets.size()):
			var offset: float = test_offsets[offset_idx]
			var remote: WarRemote = load("res://scenes/RemotePlayer.tscn").instantiate()
			remote.player_id = "test_stagger_%d_%d" % [fps, offset_idx]
			remote.set_meta("init_state", {"mobility_mode": "wheels"})
			add_child(remote)
			remote._stagger_offset = offset
			remote._ground_sample_timer = offset
			remote._shadow_sample_timer = offset

			var sample_count := 0
			var prev_sample_pos := Vector3(INF, INF, INF)

			# Simulate steady movement at 10 m/s
			for f in range(frame_count):
				var pos_x := float(f) * dt * 10.0
				var pose := {
					"x": pos_x, "y": 1.0, "z": 0.0,
					"rx": 0.0, "ry": 0.0, "rz": 0.0, "rw": 1.0,
					"pose_time_ms": int(f * dt * 1000)
				}
				remote.apply_sdk_pose(pose, dt)
				if remote._last_ground_sample_pos != prev_sample_pos:
					sample_count += 1
					prev_sample_pos = remote._last_ground_sample_pos
					frame_sample_counts[f] = frame_sample_counts[f] + 1

			_check(
				sample_count >= min_expected and sample_count <= max_expected,
				"FPS %d offset %.3f: steady moving actor samples ~30 Hz (actual: %d, expected: [%d, %d])" % [
					fps, offset, sample_count, min_expected, max_expected
				]
			)
			remote.free()

		var active_frames := 0
		for f in range(frame_count):
			if frame_sample_counts[f] > 0:
				active_frames += 1
		_check(
			active_frames > test_offsets.size(),
			"FPS %d: staggered offsets distribute ground sampling across frames (%d active frames)" % [fps, active_frames]
		)
