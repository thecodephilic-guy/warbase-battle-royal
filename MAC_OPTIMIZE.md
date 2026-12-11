# macOS & Apple Silicon Optimization Log (`MAC_OPTIMIZE.md`)

**Target Hardware:** Apple Silicon (`Apple M4` / TBDR GPU, `Metal 4.0`, Retina `SCREEN_SCALE = 2.0`)  
**Engine:** Godot 4.7.2  
**Primary Goal:** Eliminate macOS thermal throttling and unnecessary GPU/CPU work while holding locked 60 FPS gameplay across all maps without regressing visuals or automated test contracts.

---

## 1. Quick Inventory — Every Mac / Native Optimization Applied

| Area | Optimization | Files & Symbols | Why It Matters on macOS |
|---|---|---|---|
| **Renderer Pipeline** | Use Apple TBDR **`mobile`** renderer on macOS instead of desktop `forward_plus` | [project.godot](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/project.godot) (`renderer/rendering_method.macos="mobile"`) | Single-pass tile-based deferred pipeline stays in Apple Silicon on-chip tile memory, cutting VRAM by **~39%–51%** and eliminating heavy desktop compute passes. |
| **Hardware Upscaling** | Use Apple **`MetalFX Spatial`** (`SCALING_3D_MODE_METALFX_SPATIAL = 3`) on macOS and **AMD `FSR 1`** (`SCALING_3D_MODE_FSR = 1`) on Windows/Linux with pixel budgets | [Main.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/core/Main.gd) (`native_render_policy()`, `_apply_native_render_scaling()`, `_configure_ui_scale()`) | Prevents rendering 3D at native 4K/5K pixel counts. Budgets 3D to `720p` (`low`), `900p` (`medium`), `1080p` (`high`), `1440p` (`ultra`) clamped `[0.50, 1.00]`; upscales cleanly via MetalFX (macOS) or FSR 1 (`fsr_sharpness = 0.2`, Windows/Linux) while keeping HUD/UI native crisp. Native `1080p` displays on `high` stay at `1.0` (`BILINEAR`) with zero upscaler cost. |
| **Post-Processing / Effects** | Guard `Forward+`-only effects (`SSAO`, `SSIL`, `SSR`, `SDFGI`, `Volumetric Fog`), reserve `SSAO` for `high`/`ultra` (Windows `Forward+` integrated laptops stay fast on `medium`), and move 32-step `SSR` to `ultra` only | [MapBuilder.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/maps/MapBuilder.gd) (`_build_sky()`, `apply_quality()`) | Eliminates driver warnings under macOS `Forward Mobile`, protects integrated Windows/Linux laptops on `medium`, and prevents 32-step screen-space raymarching on matte outdoor maps while keeping headless `NativePowerTest` assertions intact. |
| **Full-Screen Shader Copy** | Gate `CinematicLens.gdshader` (`hint_screen_texture`) to `ultra` only | [HUD.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/ui/HUD.gd) (`build()`, `set_drone_sensor()`), [Main.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/core/Main.gd) (`apply_graphics_settings()`) | `hint_screen_texture` forces a full-Retina offscreen framebuffer copy + 3-sample chromatic aberration + film grain every frame. Gating it to `ultra` restores clean TBDR tile flow; `WorldEnvironment` ACES tonemapping remains active for all presets. |
| **Directional Shadows** | Default `2048px` atlas (`1024px` low/med, `4096px` ultra), **`SHADOW_PARALLEL_2_SPLITS`**, `62 m` range, `soft_shadow_filter_quality` = `1` on `.macos`, `.windows`, and `.web` | [project.godot](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/project.godot), [Main.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/core/Main.gd), [MapBuilder.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/maps/MapBuilder.gd) | Halves directional shadow cascade geometry passes on `low`/`medium`/`high` while increasing near texel density; `4_SPLITS` and `80 m` remain for `ultra`. |
| **Prop & Wheel Shadow Culling** | Skip `cast_shadow` on tiny `< 1.3 m` props, dense street furniture (`lamp`, `chair`, `bench`, `grass`, `leaf`, `Object_15/16/18`), and `4,224`-tri Jeep wheels | [MapBuilder.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/maps/MapBuilder.gd) (`_optimize_static_mesh_instance()`), [CombatJeep.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/vehicles/CombatJeep.gd) (`_build_vehicle_mesh_and_wheels()`) | Stops `102K`-tri merged lamps (`Lamp_5`), `35K`-tri chairs (`ChairCenter_6`), and wheel hubs from multiplying shadow-map triangles every frame. |
| **Backface & Distance Culling** | Preserve GLB `cull_mode` (`CULL_BACK` on solid geometry instead of forcing `CULL_DISABLED`); cull `< 1.2 m` static props past `75 m` | [MapBuilder.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/maps/MapBuilder.gd) (`_sanitize_glb_materials()`, `_optimize_static_mesh_instance()`) | Re-enables hardware backface culling and TBDR hidden-surface removal on solid buildings and terrain. |
| **Hardware Occlusion Culling** | Enable occlusion culling globally and attach `BoxOccluder3D` blockers to cargo containers/crates | [project.godot](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/project.godot) (`occlusion_culling/use_occlusion_culling=true`), [Main.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/core/Main.gd), [MapBuilder.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/maps/MapBuilder.gd) | Prevents meshes hidden behind opaque cargo containers from entering Metal vertex/fragment shading. |
| **Dynamic Lights & Vehicle Idle** | Gate parked `CombatJeep` headlights (`SpotLight3D`, `110 m`) & brakelights (`OmniLight3D`) to `visible = is_driven`; early-exit stationary wheel transform updates | [CombatJeep.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/vehicles/CombatJeep.gd) (`_setup_lighting()`, `_set_vehicle_lights_active()`, `_update_wheel_visuals()`) | Drops active match dynamic lights from `12` to `4` when vehicles are parked. |
| **Idle & Unfocused Power Saving** | Cap native FPS (`60` default, `30` unfocused) and enable `OS.low_processor_usage_mode` during `Phase.MENU`, `Phase.PAUSED`, and unfocused windows | [project.godot](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/project.godot) (`run/max_fps=60`), [GameState.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/core/GameState.gd) (`apply_frame_limit()`, `set_low_power_idle()`, `_set_window_active()`), [Main.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/core/Main.gd) | Lets the Metal swapchain and CPU sleep (`33333 µs` idle / `50000 µs` unfocused) instead of rendering static UI at 60 Hz (`MENU_IDLE` dropped to `0.4` drawn FPS). |
| **SubViewport & Hangar Preview Budgets** | Render `OperatorMenu` hangar preview on demand (`UPDATE_ONCE`, `UPDATE_DISABLED` when hidden, `ssao_enabled = false`); apply `stretch_shrink = 2` on HiDPI `StarWarsIntro` | [OperatorMenu.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/ui/OperatorMenu.gd), [StarWarsIntro.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/ui/StarWarsIntro.gd) | Stops background 3D SubViewports from rendering continuously on menus and halves intro 3D crawl fill rate on Retina. |
| **UI & HUD Redraw Throttling** | Static canvas corner frames draw on `resized` only (`WarUIFrame`); dirty-check `set_health()`, `set_drone_telemetry()`, `set_crosshair()`, `update_player_header()`, `equipment_label`; throttle radar/compass `queue_redraw()` to `30 Hz` | [WarUIFrame.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/ui/WarUIFrame.gd), [HUD.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/ui/HUD.gd) (`_process()`, setters) | Avoids per-frame font shaping, style override invalidation, and redundant 2D canvas redraws while preserving per-frame radar contact storage updates. |
| **Teardown Leak & Memory Fixes** | Bind HUD feed/chatter tweens to child labels (`l.create_tween()`, `lbl.create_tween()`); clear `_sanitized_mat_cache` in `_exit_tree()` | [HUD.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/ui/HUD.gd) (`feed()`, `RadioChatter`), [MapBuilder.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/maps/MapBuilder.gd) (`_exit_tree()`) | Eliminates `Lambda capture at index 0 was freed` errors on `_quit_to_menu()` and releases duplicated map materials when exiting a match. |

---

## 2. Measured Before vs. After Performance (Apple M4, `2560×1440` Logical / `5120×2880` 5K Retina Stress Window)

| Stage | Before (`Forward+`, `scale=1.0`, `BILINEAR`) | After (`Forward Mobile`, `MetalFX 0.5×`) | Improvement |
|---|---|---|---|
| `INTRO` | 36.8 FPS (`55.86 ms` proc), 198.0 MB VRAM | **59.9 FPS** (`9.57 ms` proc), 173.7 MB VRAM | **+62.8% FPS**, **-82.9% CPU proc** |
| `MENU_IDLE` | 38.3 FPS continuous (`96.3 ms` proc), 286.8 MB | **0.4 drawn FPS** (`2/90` drawn, `6.16 ms` proc), 235.5 MB | **-98% idle GPU draws**, **-93.6% CPU proc** |
| `INDUSTRIAL` | 33.4 FPS (`28.14 ms` avg / `37.25 ms` p95), 429 draws, 683K prims, 12 lights, 688.4 MB | **60.0 FPS** (`16.47 ms` avg / `17.20 ms` p95), **360 draws**, **437K prims**, **4 lights**, **338.9 MB** | **+79.6% FPS**, **-53.8% p95**, **-50.8% VRAM** |
| `VILLAGE` | 26.7 FPS (`36.51 ms` avg / `51.70 ms` p95), 369 draws, 1,519K prims, 12 lights, 715.7 MB | **60.0 FPS** (`16.48 ms` avg / `17.16 ms` p95), **253 draws**, **628K prims**, **4 lights**, **366.4 MB** | **+124.7% FPS**, **-66.8% p95**, **-58.7% prims**, **-48.8% VRAM** |
| `FOOTBALL` | 36.7 FPS (`23.65 ms` avg / `34.58 ms` p95), 134 draws, 889.0 MB | **60.0 FPS** (`16.49 ms` avg / `17.54 ms` p95), **129 draws**, **539.6 MB** | **+63.5% FPS**, **-49.3% p95**, **-39.3% VRAM** |

---

## 3. Guardrails for Future Changes (Do Not Break)

1. **Keep `NativePowerTest.tscn` Contracts Intact:**
   - [test_native_power.gd](file:///Users/vaidik/Developer/WarBase%20/warbase-godot/client/scripts/tests/test_native_power.gd) asserts `Engine.max_fps == 30` when backgrounded, `msaa_3d == MSAA_2X` on `high` and `MSAA_4X` on `ultra`, `_env.sdfgi_enabled` & `_env.volumetric_fog_enabled` toggling live on `ultra`, `SubViewport` disablement when hidden, `HUD` radar dictionary entry reuse per `_process()` call, and `0` orphan leaks across match cycles.
2. **Never Force `CULL_DISABLED` Globally:**
   - Leave `MapBuilder._sanitize_glb_materials()` preserving the authored `cull_mode` (`CULL_BACK` for solid geometry; only `doubleSided` foliage/planes stay double-sided).
3. **Avoid Unconditional Per-Frame `SubViewport` or `hint_screen_texture` Passes on `high`/Default:**
   - Any persistent preview viewport should use `SubViewport.UPDATE_ONCE` or `UPDATE_DISABLED` when hidden, and full-screen `hint_screen_texture` passes should stay gated to `ultra` only.
4. **Always Verify After Edits:**
   ```bash
   python3 scripts/check_godot.py
   python3 scripts/test_colyseus_web_packaging.py
   python3 scripts/test_client_provenance.py
   ```
   Latest verified run: `32/32` Godot suites (`exit 0`), `3/3` packaging tests, and `5/5` provenance tests passing.
