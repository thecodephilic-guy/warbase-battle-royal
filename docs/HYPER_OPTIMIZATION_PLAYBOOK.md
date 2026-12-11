# WarBase Cross-Platform Hyper-Optimization Playbook & Self-Loop

This document explains how WarBase audits **macOS (Metal / Apple Silicon)**, **Windows (Vulkan / D3D / Integrated GPUs)**, **Web / CrazyGames (WebGL Compatibility + WASM)**, and the **Colyseus Node Server** **without launching the game every single time**, and how the **online feedback self-loop** turns cross-forum engineering consensus (r/godot, r/gamedev, GameDev.net, Godot Forums, WebGameDev, CrazyGames QA, Hacker News, GitHub, and player reports) into automated regression checks.

---

## 1. Architecture: How Zero-Boot Auditing + Self-Loop Works

```
  [Online Sources / Player Feedback]
     Reddit (r/godot), Godot Docs, CrazyGames QA, Player FPS/Bug Reports
                 │
                 ▼  (scripts/feedback_loop.py)
  [Optimization Knowledge Base]
     scripts/perf_kb.json  +  docs/HYPER_OPTIMIZATION_PLAYBOOK.md
                 │
                 ▼  (< 0.2s static + asset + bundle inspection, ZERO Godot boot)
  [Zero-Boot Hyper Auditor]
     scripts/hyper_audit.py  ──► PASS / WARN / FAIL per platform
                 │
                 ▼  (only when structural/shader changes touch runtime metrics)
  [Targeted Runtime Gates]
     scripts/check_godot.py  +  NativePowerTest / WebRenderBudgetTest
```

### Why We Don’t Need to Launch the Game on Every Edit
Launching Godot 3D maps takes tens of seconds per run and only tests one platform (the host Mac). Instead:
1. **`scripts/hyper_audit.py` inspects the static code, configs, shaders, assets, and packaged Web bundle directly in ~0.15–0.25s:**
   - Parses `project.godot` and `export_presets.cfg` across `.macos`, `.windows`, `.web`.
   - Scans every GDScript file (`_process`, `_physics_process`, `_draw`) with an indentation-aware function block analyzer to catch hot-loop anti-patterns (`find_children`, synchronous `load()`, `.duplicate(true)`, unthrottled `queue_redraw()`, per-frame `new()` allocations).
   - Audits shaders (`hint_screen_texture`) and rendering files (`CULL_DISABLED`, `SSIL/SSR/SDFGI/VolumetricFog` quality gating, `MetalFX` / `FSR` scaling policies).
   - Audits asset bloat (large `.wav` files, retired map remnants) and packaged `candidate-static/` sizes (Brotli initial download vs CrazyGames' 50 MB limit).
   - Audits `warbase-colyseus/src/*.ts` hot paths for blocking sync I/O (`readFileSync`/`existsSync` inside room loop).
2. **`scripts/feedback_loop.py` keeps the system learning from multiple forums & communities:**
   - Supports **any online source**: Godot Forums / Discourse (`/t/.../.json`), Reddit (`reddit.com`), Hacker News (`item?id=...`), GitHub Issues, or generic game-dev blogs/articles (strips HTML boilerplate cleanly), plus pasted player feedback (`--text` / `--file`).
   - Maps tips against `scripts/perf_kb.json`, surfaces **unautomated gaps** (such as `LightmapGI` baking, `Alpha Scissor` vs stacked transparency, or `VisibleOnScreenNotifier3D`), and appends entries to `perf_kb.json` (`feedback_history`).

---

## 2. Quick Usage

### Run the Cross-Platform Audit (All Platforms, < 0.25s, No Game Boot)
```bash
python3 scripts/hyper_audit.py
python3 scripts/hyper_audit.py --platform web --strict
python3 scripts/hyper_audit.py --changed-only
python3 scripts/hyper_audit.py --json
```

### Ingest Online Feedback Into the Knowledge Base Loop
```bash
# From a Reddit post URL or forum link (fetches .json automatically for reddit.com)
python3 scripts/feedback_loop.py --url "https://www.reddit.com/r/godot/comments/1hljtmw/what_are_no_brainer_tips_to_optimize_a_game/"

# From pasted player feedback or a local file
python3 scripts/feedback_loop.py --source "Player Discord / CrazyGames QA" --text "Framerate drops when 20 smokes spawn or when viewport resizes on integrated Intel laptop" --record
```

---

## 3. Platform Best Practices Summary (Tracked in `scripts/perf_kb.json`)

| Platform | Priority Bottlenecks | Enforced Rules |
|---|---|---|
| **macOS (Metal / Retina)** | 5K fill-rate, TBDR offscreen copies, shadow passes, idle swapchain power | `PERF-CFG-001`, `PERF-CFG-004`, `PERF-GPU-001..006`, `PERF-AUD-001` |
| **Windows (Vulkan / iGPU)** | Integrated GPU bandwidth, raymarched GI/SSR, shadow casters, uncapped FPS | `PERF-CFG-003`, `PERF-CFG-004`, `PERF-GPU-001..006`, `PERF-AUD-001` |
| **Web (WebGL / CrazyGames)** | Initial download `< 50 MB`, WebGL shader stutter, `MultiMesh` draw calls, audio voice caps | `PERF-CFG-002`, `PERF-CPU-001..004`, `PERF-GPU-003`, `PERF-GPU-005..006`, `PERF-AUD-001`, `PERF-WEB-001..002`, `PERF-AST-001..002` |
| **Colyseus Server (60 Hz)** | Event-loop stalls during 60 Hz tick, spatial interest filtering (`StateView`) | `PERF-SRV-001`, `PERF-SRV-002` |
