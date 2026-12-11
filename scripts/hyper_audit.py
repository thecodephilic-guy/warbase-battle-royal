#!/usr/bin/env python3
"""Zero-boot cross-platform static performance auditor for WarBase.

Inspects project settings, export presets, runtime GDScript hot loops, shaders,
assets, Web bundle budgets, and Colyseus runtime modules without launching Godot.
"""

from __future__ import annotations

import argparse
import dataclasses
import gzip
import json
import pathlib
import re
import subprocess
import sys
import time
from typing import Iterable


ROOT = pathlib.Path(__file__).resolve().parents[1]
KB_PATH = pathlib.Path(__file__).resolve().with_name("perf_kb.json")
CLIENT = ROOT / "warbase-godot/client"
SERVER_SRC = ROOT / "warbase-colyseus/src"

RUNTIME_SCRIPT_DIRS = (
    "scripts/core",
    "scripts/drones",
    "scripts/maps",
    "scripts/net",
    "scripts/qa",
    "scripts/ui",
    "scripts/vehicles",
    "scripts/weapons",
)
HOT_LOOP_FUNCS = ("_process", "_physics_process")
ALLOWED_SCREEN_SHADERS = {"CinematicLens.gdshader", "DroneThermal.gdshader"}
RETIRED_MAP_TOKENS = ("dust2", "village", "loft_17", "loft-public")
DEFAULT_WEB_MAX_BR_BYTES = 45 * 1024 * 1024
DEFAULT_WEB_MAX_PCK_BYTES = 20 * 1024 * 1024
MAX_WAV_BYTES = 200 * 1024
MAX_RAW_TEXTURE_BYTES = 20 * 1024 * 1024
MAX_AUDIO_POOL_SIZE = 32
IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".webp", ".tga"}


@dataclasses.dataclass(frozen=True)
class Finding:
    rule_id: str
    severity: str  # "error" | "warn"
    platforms: tuple[str, ...]
    location: str
    message: str


def load_kb(kb_path: pathlib.Path = KB_PATH) -> dict:
    return json.loads(kb_path.read_text(encoding="utf-8"))


def _rule_index(kb: dict) -> dict[str, dict]:
    return {rule["id"]: rule for rule in kb.get("rules", [])}


def _strip_gd_comment(line: str) -> str:
    in_quote = False
    quote_char = ""
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if ch == "\\" and in_quote:
            escaped = True
            continue
        if ch in ('"', "'"):
            if not in_quote:
                in_quote = True
                quote_char = ch
            elif quote_char == ch:
                in_quote = False
        elif ch == "#" and not in_quote:
            return line[:idx]
    return line


def _iter_hot_loop_lines(source: str) -> Iterable[tuple[str, int, str, int]]:
    """Yield (func_name, lineno, clean_line, indent) inside hot-loop methods."""
    active_func = ""
    base_indent = 0
    for lineno, raw_line in enumerate(source.splitlines(), start=1):
        if "perf-ignore:" in raw_line:
            continue
        stripped = raw_line.lstrip("\t ")
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw_line) - len(stripped)
        func_match = re.match(r"^(?:static\s+)?func\s+([A-Za-z0-9_]+)\s*\(", stripped)
        if func_match:
            name = func_match.group(1)
            if name in HOT_LOOP_FUNCS:
                active_func = name
                base_indent = indent
            else:
                active_func = ""
            continue
        if active_func:
            if indent <= base_indent and not re.match(r"^(class\s+|@|#)", stripped):
                # Left the function body if back at same/outer scope
                active_func = ""
                continue
            if indent > base_indent:
                yield active_func, lineno, _strip_gd_comment(raw_line), indent


def _relative(root: pathlib.Path, path: pathlib.Path) -> str:
    try:
        return path.relative_to(root).as_posix()
    except ValueError:
        return path.as_posix()


def audit_project_config(root: pathlib.Path, client: pathlib.Path, kb_rules: dict[str, dict]) -> list[Finding]:
    findings: list[Finding] = []
    godot_cfg = client / "project.godot"
    presets_cfg = client / "export_presets.cfg"

    if godot_cfg.is_file():
        cfg_text = godot_cfg.read_text(encoding="utf-8", errors="replace")
        loc = _relative(root, godot_cfg)
        if 'rendering_method.macos="mobile"' not in cfg_text:
            findings.append(Finding(
                "PERF-CFG-001", "error", ("macos",), loc,
                'project.godot should set renderer/rendering_method.macos="mobile" for Apple Silicon TBDR.',
            ))
        if 'rendering_method="gl_compatibility"' not in cfg_text and 'rendering_method.web="gl_compatibility"' not in cfg_text:
            findings.append(Finding(
                "PERF-CFG-002", "error", ("web",), loc,
                'Web rendering method must use "gl_compatibility".',
            ))
        if "occlusion_culling/use_occlusion_culling=true" not in cfg_text:
            findings.append(Finding(
                "PERF-CFG-003", "error", ("macos", "windows", "web"), loc,
                "Enable rendering/occlusion_culling/use_occlusion_culling=true in project.godot.",
            ))
        fps_match = re.search(r"run/max_fps=(\d+)", cfg_text)
        if not fps_match or int(fps_match.group(1)) <= 0:
            findings.append(Finding(
                "PERF-CFG-004", "warn", ("macos", "windows"), loc,
                "Native run/max_fps should be capped (> 0, e.g. 60 or 120) to avoid thermal throttling.",
            ))
    else:
        findings.append(Finding("PERF-CFG-001", "error", ("macos", "windows", "web"), _relative(root, godot_cfg), "Missing project.godot"))

    if presets_cfg.is_file():
        preset_text = presets_cfg.read_text(encoding="utf-8", errors="replace")
        web_block = re.search(r"\[preset\.0\.options\](.*?)(?=\n\[preset\.|\Z)", preset_text, re.S)
        if web_block and "variant/thread_support=false" not in web_block.group(1):
            findings.append(Finding(
                "PERF-CFG-002", "error", ("web",), _relative(root, presets_cfg),
                "Web export preset must keep variant/thread_support=false to avoid SharedArrayBuffer COOP/COEP lockouts.",
            ))
    return findings


def audit_gdscript_hot_loops(
    root: pathlib.Path,
    client: pathlib.Path,
    script_paths: Iterable[pathlib.Path],
) -> list[Finding]:
    findings: list[Finding] = []
    for path in script_paths:
        text = path.read_text(encoding="utf-8", errors="replace")
        rel = _relative(root, path)
        for func_name, lineno, clean, _indent in _iter_hot_loop_lines(text):
            if re.search(r"\b(find_child|find_children)\s*\(", clean):
                findings.append(Finding(
                    "PERF-CPU-001", "error", ("macos", "windows", "web"), f"{rel}:{lineno}",
                    f"Recursive scene-tree search inside {func_name}(); cache child nodes outside frame loop.",
                ))
            if re.search(r"(?<![A-Za-z0-9_])(ResourceLoader\.load|(?<!\.)\bload)\s*\(", clean):
                findings.append(Finding(
                    "PERF-CPU-002", "error", ("macos", "windows", "web"), f"{rel}:{lineno}",
                    f"Synchronous load() inside {func_name}(); use preload() or threaded loading.",
                ))
            if ".duplicate(true)" in clean:
                findings.append(Finding(
                    "PERF-CPU-003", "warn", ("macos", "windows", "web"), f"{rel}:{lineno}",
                    f"Deep .duplicate(true) inside {func_name}() allocates every tick; reuse buffers in-place.",
                ))
            if "queue_redraw()" in clean and not _has_throttle_or_guard(text, lineno):
                findings.append(Finding(
                    "PERF-CPU-004", "warn", ("macos", "windows", "web"), f"{rel}:{lineno}",
                    f"Unthrottled queue_redraw() in {func_name}(); gate behind dirty state or sub-rate timer.",
                ))
            if re.search(r"\b(get_node|get_node_or_null|get_first_node_in_group|RegEx\.new)\s*\(", clean) and not _is_cached_lookup(text, lineno):
                findings.append(Finding(
                    "PERF-CPU-005", "error", ("macos", "windows", "web"), f"{rel}:{lineno}",
                    f"Uncached node/group/RegEx lookup inside {func_name}(); cache reference in _ready() or guard with is_instance_valid().",
                ))
        if "ConcavePolygonShape3D" in text and path.name != "MapBuilder.gd":
            findings.append(Finding(
                "PERF-PHY-001", "error", ("macos", "windows", "web"), rel,
                "ConcavePolygonShape3D (trimesh) is restricted to static MapBuilder geometry; use primitive shapes on dynamic actors.",
            ))
    return findings


def _is_cached_lookup(source: str, target_lineno: int) -> bool:
    """Allow lazy one-time node caching guarded by `is_instance_valid(_ref)`."""
    lines = source.splitlines()
    start = max(0, target_lineno - 3)
    prev = "\n".join(lines[start : max(start, target_lineno - 1)])
    return "is_instance_valid(_" in prev


def _has_throttle_or_guard(source: str, target_lineno: int) -> bool:
    """Detect common dirty checks, rate timers, or weapon/state guards before queue_redraw()."""
    lines = source.splitlines()
    window_start = max(0, target_lineno - 15)
    snippet = "\n".join(lines[window_start : max(window_start, target_lineno - 1)])
    return any(
        token in snippet
        for token in (
            "_elapsed", "_redraw_t", "_redraw_timer", "_dirty", "_timer", "< 0.", ">= 0.", "!= _prev",
            "!= prev", "changed", "missile_speed", "hurt_flash", "lock_flash",
            "damage_flash", "shake", "if visible and", "was_missile_active", "do_canvas_redraw",
        )
    )


def audit_gpu_and_shaders(root: pathlib.Path, client: pathlib.Path) -> list[Finding]:
    findings: list[Finding] = []
    for shader in sorted(client.rglob("*.gdshader")):
        rel = _relative(root, shader)
        if any(part in rel for part in ("/.godot/", "/candidate-", "/tests/")):
            continue
        content = shader.read_text(encoding="utf-8", errors="replace")
        if ("hint_screen_texture" in content or "SCREEN_TEXTURE" in content) and shader.name not in ALLOWED_SCREEN_SHADERS:
            findings.append(Finding(
                "PERF-GPU-001", "error", ("macos", "windows", "web"), rel,
                f"Ungated screen-reading shader {shader.name}; hint_screen_texture breaks TBDR tile residency.",
            ))

    map_builder = client / "scripts/maps/MapBuilder.gd"
    if map_builder.is_file():
        mb_text = map_builder.read_text(encoding="utf-8", errors="replace")
        mb_rel = _relative(root, map_builder)
        if re.search(r"cull_mode\s*=\s*BaseMaterial3D\.CULL_DISABLED", mb_text):
            findings.append(Finding(
                "PERF-GPU-002", "error", ("macos", "windows", "web"), mb_rel,
                "MapBuilder must preserve authored cull_mode instead of forcing global CULL_DISABLED.",
            ))
        for prop in ("ssil_enabled", "ssr_enabled", "sdfgi_enabled", "volumetric_fog_enabled"):
            if f"{prop} = true" in mb_text and f'{prop} = is_desktop' not in mb_text:
                findings.append(Finding(
                    "PERF-GPU-003", "error", ("macos", "windows", "web"), mb_rel,
                    f"{prop} appears enabled unconditionally without desktop/ultra guard.",
                ))

    main_gd = client / "scripts/core/Main.gd"
    if main_gd.is_file():
        main_text = main_gd.read_text(encoding="utf-8", errors="replace")
        if "SCALING_3D_MODE_METALFX_SPATIAL" not in main_text or "SCALING_3D_MODE_FSR" not in main_text:
            findings.append(Finding(
                "PERF-GPU-004", "error", ("macos", "windows"), _relative(root, main_gd),
                "Main.gd missing MetalFX Spatial (macOS) / FSR (Windows) native render scaling policy.",
            ))

    effects_gd = client / "scripts/drones/DroneCombatEffects.gd"
    if effects_gd.is_file():
        eff_text = effects_gd.read_text(encoding="utf-8", errors="replace")
        if "MultiMeshInstance3D" not in eff_text or "vertex_color_use_as_albedo = true" not in eff_text:
            findings.append(Finding(
                "PERF-GPU-005", "error", ("macos", "windows", "web"), _relative(root, effects_gd),
                "DroneCombatEffects should batch particles via MultiMeshInstance3D + vertex colors.",
            ))
        if "SHADOW_CASTING_SETTING_OFF" not in eff_text:
            findings.append(Finding(
                "PERF-GPU-006", "error", ("macos", "windows", "web"), _relative(root, effects_gd),
                "DroneCombatEffects particles must keep SHADOW_CASTING_SETTING_OFF.",
            ))
    if map_builder.is_file():
        if "visibility_range_end" not in mb_text:
            findings.append(Finding(
                "PERF-GPU-005", "warn", ("macos", "windows", "web"), mb_rel,
                "MapBuilder missing visibility_range_end distance culling on small props.",
            ))
        if "SHADOW_PARALLEL_2_SPLITS" not in mb_text:
            findings.append(Finding(
                "PERF-GPU-006", "error", ("macos", "windows", "web"), mb_rel,
                "MapBuilder should keep 2-split CSM defaults (SHADOW_PARALLEL_2_SPLITS).",
            ))

    weapon_gd = client / "scripts/weapons/WeaponSystem.gd"
    if weapon_gd.is_file():
        w_text = weapon_gd.read_text(encoding="utf-8", errors="replace")
        if "static var _flash_shader" not in w_text or "prewarm_web_shaders" not in w_text:
            findings.append(Finding(
                "PERF-WEB-002", "error", ("web", "macos", "windows"), _relative(root, weapon_gd),
                "WeaponSystem must cache static flash shader and pre-warm WebGL shaders before first shot.",
            ))
        if "SHADOW_CASTING_SETTING_OFF" not in w_text:
            findings.append(Finding(
                "PERF-GPU-006", "error", ("macos", "windows", "web"), _relative(root, weapon_gd),
                "WeaponSystem tracers, sparks, and casings must disable shadow casting.",
            ))
        if "static var _blast_crater_mat" not in w_text or "visibility_range_end" not in w_text:
            findings.append(Finding(
                "PERF-GPU-005", "error", ("macos", "windows", "web"), _relative(root, weapon_gd),
                "WeaponSystem craters/decals should reuse static _blast_crater_mat and set visibility_range_end.",
            ))

    grenade_gd = client / "scripts/weapons/Grenade.gd"
    if grenade_gd.is_file():
        g_text = grenade_gd.read_text(encoding="utf-8", errors="replace")
        if "drone_combat_effects" not in g_text or "static var _burst_mesh" not in g_text:
            findings.append(Finding(
                "PERF-GPU-005", "error", ("macos", "windows", "web"), _relative(root, grenade_gd),
                "Grenade explosions should pool smoke/sparks through drone_combat_effects and reuse static burst/ring meshes.",
            ))

    audio_gd = client / "scripts/core/AudioManager.gd"
    if audio_gd.is_file():
        a_text = audio_gd.read_text(encoding="utf-8", errors="replace")
        pool_match = re.search(r"POOL_SIZE\s*:=\s*(\d+)", a_text)
        if not pool_match or int(pool_match.group(1)) > MAX_AUDIO_POOL_SIZE:
            findings.append(Finding(
                "PERF-AUD-001", "error", ("macos", "windows", "web"), _relative(root, audio_gd),
                f"AudioManager POOL_SIZE should be explicitly bounded (<= {MAX_AUDIO_POOL_SIZE}).",
            ))

    remote_gd = client / "scripts/net/RemotePlayer.gd"
    if remote_gd.is_file():
        r_text = remote_gd.read_text(encoding="utf-8", errors="replace")
        if "max_distance" not in r_text:
            findings.append(Finding(
                "PERF-AUD-001", "error", ("macos", "windows", "web"), _relative(root, remote_gd),
                "RemotePlayer 3D audio must set max_distance attenuation bounds.",
            ))
        if "_remote_flash_light.shadow_enabled = false" not in r_text or "distance_squared_to" not in r_text:
            findings.append(Finding(
                "PERF-GPU-006", "error", ("macos", "windows", "web"), _relative(root, remote_gd),
                "RemotePlayer muzzle flash lights should disable shadows and gate activation by camera distance.",
            ))
        if "is_position_in_frustum" not in r_text:
            findings.append(Finding(
                "PERF-GPU-007", "error", ("macos", "windows", "web"), _relative(root, remote_gd),
                "RemotePlayer should frustum-cull off-screen cosmetic drone animations.",
            ))
    return findings


def audit_web_bundle_and_assets(
    root: pathlib.Path,
    client: pathlib.Path,
    max_br_bytes: int = DEFAULT_WEB_MAX_BR_BYTES,
    max_pck_bytes: int = DEFAULT_WEB_MAX_PCK_BYTES,
) -> list[Finding]:
    findings: list[Finding] = []
    assets_dir = client / "assets"
    if assets_dir.is_dir():
        for wav in assets_dir.rglob("*.wav"):
            if wav.stat().st_size > MAX_WAV_BYTES:
                findings.append(Finding(
                    "PERF-AST-001", "warn", ("macos", "windows", "web"), _relative(root, wav),
                    f"Large uncompressed WAV ({wav.stat().st_size // 1024} KB); prefer Ogg Vorbis or procedural audio.",
                ))
        for path in assets_dir.rglob("*"):
            if not path.is_file():
                continue
            low = path.name.lower()
            if path.suffix.lower() in IMAGE_SUFFIXES and path.stat().st_size > MAX_RAW_TEXTURE_BYTES:
                findings.append(Finding(
                    "PERF-AST-002", "warn", ("macos", "windows", "web"), _relative(root, path),
                    f"Oversized raw texture {path.name} ({path.stat().st_size / (1024 * 1024):.1f} MB > 20 MB); compress or downscale.",
                ))
            if any(tok in low for tok in RETIRED_MAP_TOKENS):
                findings.append(Finding(
                    "PERF-AST-001", "warn", ("macos", "windows", "web"), _relative(root, path),
                    f"Orphaned retired map asset {path.name} remains under assets/.",
                ))

    static_dir = client / "candidate-static"
    manifest_path = static_dir / "candidate-manifest.json"
    if manifest_path.is_file():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        pack_name = str(manifest.get("pack", ""))
        pack_path = static_dir / pack_name
        if pack_path.is_file() and pack_path.stat().st_size > max_pck_bytes:
            findings.append(Finding(
                "PERF-WEB-001", "error", ("web",), _relative(root, pack_path),
                f"Initial Web pack {pack_name} is {pack_path.stat().st_size / (1024 * 1024):.1f} MB (> {max_pck_bytes / (1024 * 1024):.0f} MB).",
            ))
        initial_br = 0
        for name in manifest.get("files", {}):
            if str(name).startswith("map-"):
                continue
            br_path = static_dir / f"{name}.br"
            if br_path.is_file():
                initial_br += br_path.stat().st_size
        if initial_br > max_br_bytes:
            findings.append(Finding(
                "PERF-WEB-001", "error", ("web",), _relative(root, static_dir),
                f"Initial Web Brotli payload is {initial_br / (1024 * 1024):.2f} MB (> {max_br_bytes / (1024 * 1024):.0f} MB budget).",
            ))
    return findings


def audit_server_hot_paths(root: pathlib.Path, server_src: pathlib.Path) -> list[Finding]:
    findings: list[Finding] = []
    battle_room = server_src / "battle-room.ts"
    if not battle_room.is_file():
        return findings
    text = battle_room.read_text(encoding="utf-8", errors="replace")
    rel = _relative(root, battle_room)
    for lineno, line in enumerate(text.splitlines(), start=1):
        if "perf-ignore:" in line:
            continue
        if re.search(r"\b(readFileSync|writeFileSync|existsSync|readdirSync)\s*\(", line):
            findings.append(Finding(
                "PERF-SRV-001", "error", ("server",), f"{rel}:{lineno}",
                "Synchronous filesystem call inside battle-room.ts risks blocking the 60 Hz simulation loop.",
            ))
    if "StateView" not in text or "broadcastSpatial" not in text:
        findings.append(Finding(
            "PERF-SRV-002", "error", ("server",), rel,
            "battle-room.ts must keep StateView and broadcastSpatial spatial interest management active.",
        ))
    return findings


def _collect_gdscripts(client: pathlib.Path, changed_only: bool, root: pathlib.Path) -> list[pathlib.Path]:
    candidates: list[pathlib.Path] = []
    for rel_dir in RUNTIME_SCRIPT_DIRS:
        base = client / rel_dir
        if base.is_dir():
            candidates.extend(sorted(base.rglob("*.gd")))
    if not changed_only:
        return candidates
    proc = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=all"],
        cwd=root,
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    if proc.returncode != 0:
        return candidates
    changed_paths = set()
    for row in proc.stdout.splitlines():
        if len(row) > 3:
            changed_paths.add((root / row[3:].strip().split(" -> ")[-1]).resolve())
    return [p for p in candidates if p.resolve() in changed_paths]


def run_audit(
    root: pathlib.Path = ROOT,
    *,
    platform: str = "all",
    changed_only: bool = False,
    kb_path: pathlib.Path = KB_PATH,
) -> tuple[list[Finding], dict]:
    started = time.perf_counter()
    kb = load_kb(kb_path)
    rules = _rule_index(kb)
    client = root / "warbase-godot/client"
    server_src = root / "warbase-colyseus/src"

    scripts = _collect_gdscripts(client, changed_only, root)
    all_findings: list[Finding] = []
    all_findings.extend(audit_project_config(root, client, rules))
    all_findings.extend(audit_gdscript_hot_loops(root, client, scripts))
    all_findings.extend(audit_gpu_and_shaders(root, client))
    all_findings.extend(audit_web_bundle_and_assets(root, client))
    all_findings.extend(audit_server_hot_paths(root, server_src))

    if platform != "all":
        all_findings = [f for f in all_findings if platform in f.platforms]

    elapsed_ms = round((time.perf_counter() - started) * 1000.0, 1)
    summary = {
        "platform": platform,
        "changed_only": changed_only,
        "scripts_scanned": len(scripts),
        "rules_loaded": len(rules),
        "errors": sum(1 for f in all_findings if f.severity == "error"),
        "warnings": sum(1 for f in all_findings if f.severity == "warn"),
        "elapsed_ms": elapsed_ms,
    }
    return all_findings, summary


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Zero-boot cross-platform performance audit.")
    parser.add_argument("--platform", choices=("all", "macos", "windows", "web", "server"), default="all")
    parser.add_argument("--changed-only", action="store_true", help="Scan only git-modified/untracked GDScripts")
    parser.add_argument("--strict", action="store_true", help="Treat warnings as failures")
    parser.add_argument("--json", action="store_true", help="Emit structured JSON output")
    parser.add_argument("--explain", help="Print full rationale & remediation for a rule ID (e.g. PERF-GPU-001)")
    args = parser.parse_args(argv)

    if args.explain:
        kb = load_kb()
        rule = _rule_index(kb).get(args.explain)
        if not rule:
            print(f"Unknown rule: {args.explain}", file=sys.stderr)
            return 2
        print(json.dumps(rule, indent=2))
        return 0

    findings, summary = run_audit(platform=args.platform, changed_only=args.changed_only)
    if args.json:
        print(json.dumps({
            "summary": summary,
            "findings": [dataclasses.asdict(f) for f in findings],
        }, indent=2))
    else:
        status = "PASS" if summary["errors"] == 0 and (not args.strict or summary["warnings"] == 0) else "FAIL"
        print(
            f"HYPER_AUDIT {status} platform={summary['platform']} "
            f"scripts={summary['scripts_scanned']} rules={summary['rules_loaded']} "
            f"errors={summary['errors']} warnings={summary['warnings']} elapsed_ms={summary['elapsed_ms']}"
        )
        for item in findings:
            plats = ",".join(item.platforms)
            print(f"  [{item.severity.upper()}] {item.rule_id} ({plats}) {item.location} - {item.message}")

    failed = summary["errors"] > 0 or (args.strict and summary["warnings"] > 0)
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
