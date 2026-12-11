import json
import pathlib
import tempfile
import unittest

from feedback_loop import analyze_feedback, record_feedback
from hyper_audit import (
    ROOT,
    audit_gdscript_hot_loops,
    audit_gpu_and_shaders,
    audit_project_config,
    audit_server_hot_paths,
    audit_web_bundle_and_assets,
    load_kb,
    run_audit,
)


class HyperAuditTests(unittest.TestCase):
    def test_live_warbase_repo_passes_hyper_audit_zero_errors(self):
        findings, summary = run_audit(ROOT, platform="all")
        errors = [f for f in findings if f.severity == "error"]
        self.assertEqual(errors, [], f"Unexpected audit errors: {errors}")
        self.assertGreaterEqual(summary["rules_loaded"], 24)
        self.assertGreater(summary["scripts_scanned"], 10)

    def test_catches_hot_loop_anti_patterns_and_ignores_ready(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            client = root / "warbase-godot/client"
            script = client / "scripts/core/Sample.gd"
            script.parent.mkdir(parents=True)
            script.write_text(
                "extends Node\n"
                "func _ready() -> void:\n"
                "\tvar ok = find_children('*', 'Node', true, false)\n"
                "\tvar asset = load('res://icon.svg')\n"
                "func _process(delta: float) -> void:\n"
                "\tvar slow = find_child('Target', true, false)\n"
                "\tvar syn = load('res://heavy.tscn')\n"
                "\tvar copy = state.duplicate(true)\n"
                "\tqueue_redraw()\n"
                "\tvar uncached = get_node_or_null('../Foo')\n",
                encoding="utf-8",
            )
            findings = audit_gdscript_hot_loops(root, client, [script])
            ids = [f.rule_id for f in findings]
            self.assertEqual(ids, ["PERF-CPU-001", "PERF-CPU-002", "PERF-CPU-003", "PERF-CPU-004", "PERF-CPU-005"])

    def test_catches_ungated_screen_shader_and_bad_project_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            client = root / "warbase-godot/client"
            (client / "scripts/ui").mkdir(parents=True)
            (client / "project.godot").write_text('[rendering]\nrenderer/rendering_method="forward_plus"\n', encoding="utf-8")
            (client / "scripts/ui/Unlisted.gdshader").write_text(
                "shader_type canvas_item;\nuniform sampler2D tex : hint_screen_texture;\n",
                encoding="utf-8",
            )
            kb_rules = {r["id"]: r for r in load_kb()["rules"]}
            cfg_findings = audit_project_config(root, client, kb_rules)
            gpu_findings = audit_gpu_and_shaders(root, client)
            self.assertIn("PERF-CFG-001", {f.rule_id for f in cfg_findings})
            self.assertIn("PERF-CFG-003", {f.rule_id for f in cfg_findings})
            self.assertIn("PERF-GPU-001", {f.rule_id for f in gpu_findings})

    def test_catches_large_wav_and_oversized_web_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            client = root / "warbase-godot/client"
            (client / "assets/audio").mkdir(parents=True)
            (client / "assets/audio/boom.wav").write_bytes(b"\0" * (250 * 1024))
            static_dir = client / "candidate-static"
            static_dir.mkdir(parents=True)
            (static_dir / "game-abc.pck").write_bytes(b"\0" * (25 * 1024 * 1024))
            (static_dir / "candidate-manifest.json").write_text(json.dumps({"pack": "game-abc.pck", "files": {"game-abc.pck": {}}}), encoding="utf-8")
            findings = audit_web_bundle_and_assets(root, client)
            ids = {f.rule_id for f in findings}
            self.assertIn("PERF-AST-001", ids)
            self.assertIn("PERF-WEB-001", ids)

    def test_catches_sync_disk_io_and_missing_spatial_filter_in_server_room(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            src = root / "warbase-colyseus/src"
            src.mkdir(parents=True)
            (src / "battle-room.ts").write_text("const data = readFileSync('/tmp/x');\n", encoding="utf-8")
            findings = audit_server_hot_paths(root, src)
            self.assertEqual([f.rule_id for f in findings], ["PERF-SRV-001", "PERF-SRV-002"])

    def test_catches_uncapped_audio_pool_and_oversized_texture(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            client = root / "warbase-godot/client"
            (client / "scripts/core").mkdir(parents=True)
            (client / "assets/maps").mkdir(parents=True)
            (client / "scripts/core/AudioManager.gd").write_text("const POOL_SIZE := 128\n", encoding="utf-8")
            (client / "assets/maps/huge.png").write_bytes(b"\0" * (21 * 1024 * 1024))
            gpu_findings = audit_gpu_and_shaders(root, client)
            ast_findings = audit_web_bundle_and_assets(root, client)
            self.assertIn("PERF-AUD-001", {f.rule_id for f in gpu_findings})
            self.assertIn("PERF-AST-002", {f.rule_id for f in ast_findings})

    def test_catches_unpooled_grenade_and_ungated_remote_flash(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            client = root / "warbase-godot/client"
            (client / "scripts/weapons").mkdir(parents=True)
            (client / "scripts/net").mkdir(parents=True)
            (client / "scripts/weapons/Grenade.gd").write_text("func _detonate(): pass\n", encoding="utf-8")
            (client / "scripts/net/RemotePlayer.gd").write_text("var max_distance := 45.0\n", encoding="utf-8")
            ids = {f.rule_id for f in audit_gpu_and_shaders(root, client)}
            self.assertIn("PERF-GPU-005", ids)
            self.assertIn("PERF-GPU-006", ids)


class FeedbackLoopTests(unittest.TestCase):
    def test_maps_known_tips_and_detects_unautomated_gaps(self):
        kb = load_kb()
        sample = (
            "Across r/gamedev, forum.godotengine.org, and GameDev.net: avoid find_children in _process, "
            "use MetalFX render scale on Mac, batch props with MultiMeshInstance3D, prewarm WebGL shaders, "
            "cap audio polyphony, disable cast shadows on particles, bake lighting with LightmapGI, "
            "cut transparent overdraw, and cull distant meshes via VisibleOnScreenNotifier3D."
        )
        analysis = analyze_feedback(sample, kb)
        self.assertIn("PERF-CPU-001", analysis["covered_by_existing_rules"])
        self.assertIn("PERF-GPU-004", analysis["covered_by_existing_rules"])
        self.assertIn("PERF-GPU-005", analysis["covered_by_existing_rules"])
        self.assertIn("PERF-GPU-006", analysis["covered_by_existing_rules"])
        self.assertIn("PERF-AUD-001", analysis["covered_by_existing_rules"])
        self.assertIn("PERF-GPU-007", analysis["covered_by_existing_rules"])
        self.assertIn("PERF-WEB-002", analysis["covered_by_existing_rules"])
        gap_topics = {g["topic"] for g in analysis["unautomated_gaps"]}
        self.assertIn("lightmap-bake", gap_topics)
        self.assertIn("alpha-overdraw", gap_topics)

    def test_record_feedback_appends_cleanly_to_temp_kb(self):
        with tempfile.TemporaryDirectory() as tmp:
            kb_copy = pathlib.Path(tmp) / "perf_kb.json"
            kb_copy.write_text(json.dumps(load_kb()), encoding="utf-8")
            entry = record_feedback(
                kb_copy,
                source="reddit-test",
                summary="Use MultiMesh for grass chunks",
                mapped_rules=["PERF-CPU-001"],
                gaps=[{"topic": "multimesh", "matched_keywords": "multimesh", "suggested_rule": "Batch"}],
            )
            reloaded = json.loads(kb_copy.read_text(encoding="utf-8"))
            self.assertEqual(reloaded["feedback_history"][-1]["source"], "reddit-test")
            self.assertEqual(entry["open_gaps"], ["multimesh"])


if __name__ == "__main__":
    unittest.main()
