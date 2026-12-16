#!/usr/bin/env python3
"""Run bounded Godot tests; fail even when a script error incorrectly exits with code 0."""
import os
import pathlib
import selectors
import subprocess
import sys
import tempfile
import time
from map_integrity_gate import ensure_map_integrity
from netcode_parity_gate import verify_all as verify_netcode_parity

root = pathlib.Path(__file__).resolve().parents[1]
godot = os.environ.get("GODOT", "/Applications/Godot.app/Contents/MacOS/Godot")
parity_errors = verify_netcode_parity(root)
if parity_errors:
    for err in parity_errors:
        print(f"NETCODE_PARITY_FAIL: {err}", file=sys.stderr)
    sys.exit(1)
ensure_map_integrity(root, pathlib.Path(godot))
commands = [
    (["--script", "res://scripts/tests/test_drone_hangar.gd"], "DRONE_HANGAR_TEST failures=0"),
    (["--script", "res://scripts/tests/test_weapon_clearance.gd"], "WEAPON CLEARANCE TEST: 0 failures"),
    (["res://scenes/tests/DroneVisuals.tscn"], "DRONE_VISUAL_TEST failures=0"),
    (["--script", "res://scripts/tests/test_drone_smoke.gd", "--fixed-fps", "60"], "DRONE_SMOKE_TEST failures=0"),
    (["--script", "res://scripts/tests/test_render_pose_ownership.gd"], "RENDER_POSE_OWNERSHIP failures=0"),
    (["--script", "res://scripts/tests/test_vehicle_impact_response.gd"], "VEHICLE_IMPACT_RESPONSE failures=0"),
    (["res://scenes/tests/VehiclePredictionParity.tscn"], "VEHICLE_PREDICTION_PARITY"),
    (["--script", "res://scripts/tests/test_colyseus_world_geometry.gd"], "GEOMETRY_PARITY_OK"),
    (["--script", "res://scripts/tests/test_capsule_contact.gd"], "CAPSULE CONTACT TEST: 0 failures"),
    (["--script", "res://scripts/tests/test_nameplates.gd"], "NAMEPLATE_TEST failures=0"),
    (["--script", "res://scripts/tests/test_input_focus.gd"], "INPUT_FOCUS_TEST failures=0"),
    (["--script", "res://scripts/tests/test_desert_canyon_collision.gd", "--fixed-fps", "60"], "DESERT CANYON COLLISION TEST: 0 failures"),
    (["res://scenes/tests/SDKRoomOwnership.tscn"], "SDK_ROOM_OWNERSHIP_OK failures=0"),
    (["res://scenes/tests/SchemaSnapshot.tscn"], "SCHEMA_SNAPSHOT parity=64"),
    (["res://scenes/tests/WorldGeometryPrecomputed.tscn"], "WORLD_GEOMETRY_PRECOMPUTED"),
    (["res://scenes/tests/RoomSignalCleanup.tscn"], "ROOM_SIGNAL_CLEANUP_OK"),
    (["res://scenes/tests/ObjectiveMarkers.tscn"], "OBJECTIVE_MARKERS_OK"),
    (["res://scenes/tests/ColyseusReconnectLifecycle.tscn"], "COLYSEUS_RECONNECT_LIFECYCLE_TEST_OK"),
    (["--script", "res://scripts/tests/test_vehicle_wheels.gd", "--fixed-fps", "60"], "VEHICLE WHEEL TEST: 0 failures"),
    (["--script", "res://scripts/tests/test_network_recovery.gd", "--fixed-fps", "60"], "NETWORK RECOVERY TEST: 0 failures"),
    (["--script", "res://scripts/tests/test_football_map.gd", "--fixed-fps", "60"], "FOOTBALL MAP TEST: 0 failures"),
    (["--script", "res://scripts/tests/test_grenade_ballistics.gd", "--fixed-fps", "60"], "GRENADE BALLISTICS TEST: 0 failures"),
    (["--script", "res://scripts/tests/test_industrial_collision.gd", "--fixed-fps", "60"], "INDUSTRIAL COLLISION TEST: 0 failures"),
    (["--script", "res://scripts/tests/test_weapon_handling.gd", "--fixed-fps", "60"], "WEAPON TEST: 0 failures"),
    (["res://scenes/tests/RemotePoseTimingTest.tscn"], "REMOTE_POSE_TIMING_TESTS_OK"),
    (["res://scenes/tests/DroneVisualResourcesTest.tscn"], "DRONE_VISUAL_RESOURCES_TEST_OK"),
    (["res://scenes/tests/RemoteBuildQueueTest.tscn"], "REMOTE_BUILD_QUEUE_TEST_OK"),
    (["res://scenes/tests/VisualLODTest.tscn"], "VISUAL_LOD_TEST_OK"),
    (["res://scenes/tests/RemoteVisualOptimizationTest.tscn"], "REMOTE_VISUAL_OPTIMIZATION_TEST failures=0"),
    (["res://scenes/tests/HUDMissileThreatTest.tscn"], "HUD_MISSILE_THREAT_TEST failures=0"),
    (["res://scenes/tests/NativePowerTest.tscn"], "NATIVE_POWER_TEST failures=0"),
    (["res://scenes/tests/WebRenderBudgetTest.tscn"], "WEB_RENDER_BUDGET_TEST failures=0"),
    (["res://scenes/tests/CrazyGamesQATest.tscn"], "CRAZYGAMES_QA_TEST failures=0"),
    (["res://scenes/tests/HUDChatTest.tscn"], "HUD_CHAT_TEST failures=0"),
]
for arguments, marker in commands:
    with tempfile.TemporaryDirectory(prefix="warbase-test-") as directory:
        command = [godot, "--headless", "--path", str(root / "warbase-godot/client"), "--log-file", str(pathlib.Path(directory) / "engine.log")] + arguments
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        output_bytes = bytearray()
        deadline = time.monotonic() + 40
        exceeded = False
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            while True:
                if time.monotonic() >= deadline or len(output_bytes) > 2_000_000:
                    exceeded = True
                    process.kill()
                    break
                for key, _ in selector.select(0.1):
                    chunk = key.fileobj.read1(65536)
                    if chunk:
                        output_bytes.extend(chunk)
                if process.poll() is not None:
                    output_bytes.extend(process.stdout.read(2_000_001 - min(len(output_bytes), 2_000_001)))
                    break
        process.wait()
        output = output_bytes.decode(errors="replace")
        print(output)
        if exceeded:
            sys.exit("Godot exceeded the time or output limit")
        bad = any(token in output for token in ["SCRIPT ERROR", "CHECK FAIL", "!v.is_finite()", "cannot be normalized", "Parse Error"])
        if process.returncode or marker not in output or bad:
            sys.exit(1)
