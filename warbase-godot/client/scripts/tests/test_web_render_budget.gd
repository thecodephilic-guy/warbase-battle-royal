extends Node

const Budget = preload("res://scripts/core/WebRenderBudget.gd")
var failures := 0

func check(ok: bool, message: String) -> void:
	if not ok: failures += 1
	print("PASS: " if ok else "FAIL: ", message)

func _ready() -> void:
	check(is_equal_approx(Budget.scale_for_size(Vector2i(3840, 2160), "high"), 0.5), "4K balanced uses one quarter of the 3D pixels")
	check(Budget.scale_for_size(Vector2i(1280, 720), "high") == 1.0, "small canvas is never upscaled")
	check(Budget.scale_for_size(Vector2i.ZERO, "high") == 1.0, "zero-size canvas is safe")
	check(Budget.scale_for_size(Vector2i(3840, 2160), "ultra") == 1.0, "ultra preserves full resolution")
	var viewport := SubViewport.new()
	add_child(viewport)
	viewport.size = Vector2i(3840, 2160)
	Budget.apply(viewport, viewport.size, "high")
	check(viewport.size == Vector2i(3840, 2160), "canvas/UI dimensions unchanged")
	check(viewport.msaa_3d == Viewport.MSAA_2X and viewport.screen_space_aa == Viewport.SCREEN_SPACE_AA_DISABLED, "balanced avoids stacked AA")
	Budget.apply(viewport, viewport.size, "ultra")
	check(viewport.scaling_3d_scale == 1.0, "live switch restores native scale")
	Budget.apply(viewport, Vector2i(1280, 720), "high")
	check(viewport.scaling_3d_scale == 1.0, "resize restores scale")
	Budget.apply(viewport, viewport.size, "low")
	check(viewport.msaa_3d == Viewport.MSAA_DISABLED and viewport.screen_space_aa == Viewport.SCREEN_SPACE_AA_FXAA, "low uses only FXAA")
	check(load("res://scripts/core/Main.gd").can_instantiate(), "Main parses")
	viewport.free()

	var orig_quality: String = GameState.graphics_quality
	GameState.set_graphics_quality("high")
	var operator_menu = load("res://scripts/ui/OperatorMenu.gd").new()
	add_child(operator_menu)
	await get_tree().process_frame
	check(operator_menu._preview_viewport.render_target_update_mode == SubViewport.UPDATE_ONCE, "operator preview renders on demand via UPDATE_ONCE")
	check(not operator_menu.is_processing(), "operator preview does not continuously animate idle frames")
	check(operator_menu._preview_viewport.msaa_3d == Viewport.MSAA_2X, "operator preview respects balanced 2x MSAA policy")
	GameState.set_graphics_quality("ultra")
	check(operator_menu._preview_viewport.msaa_3d == Viewport.MSAA_4X, "operator preview updates MSAA live on ultra")
	GameState.set_graphics_quality("high")
	check(operator_menu._preview_viewport.msaa_3d == Viewport.MSAA_2X, "operator preview restores 2x MSAA live on high")
	operator_menu.visible = false
	check(operator_menu._preview_viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED, "hidden operator preview disables rendering")
	GameState.set_graphics_quality(orig_quality)
	operator_menu.queue_free()
	await get_tree().process_frame

	var master_idx := AudioServer.get_bus_index("Master")
	var orig_muted := AudioServer.is_bus_mute(master_idx) if master_idx >= 0 else false
	var orig_paused := get_tree().paused
	CrazySDK.notify_loading_stop()
	check(CrazySDK.loading_stopped, "CrazySDK marks loading stopped once UI initializes")
	CrazySDK.set_gameplay_active(true)
	check(CrazySDK.gameplay_active, "CrazySDK tracks active gameplay transitions")
	CrazySDK.begin_ad_presentation()
	check(CrazySDK.ad_active and not CrazySDK.gameplay_active, "ad presentation pauses gameplay tracking")
	check((master_idx < 0 or AudioServer.is_bus_mute(master_idx)) and get_tree().paused and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "ad presentation mutes Master bus, pauses tree, and frees mouse cursor")
	check(CrazySDK._ad_layer != null and CrazySDK._ad_layer.visible, "ad presentation raises input blocker overlay")
	CrazySDK.end_ad_presentation(true)
	check(not CrazySDK.ad_active and get_tree().paused == orig_paused and (master_idx < 0 or AudioServer.is_bus_mute(master_idx) == orig_muted), "ad close restores pre-ad audio mute and pause state")
	check(not CrazySDK._ad_layer.visible, "ad close hides input blocker overlay")
	var cb_state := {"ran": false}
	CrazySDK.maybe_show_midgame_ad(func() -> void: cb_state["ran"] = true)
	check(cb_state["ran"], "midgame ad requests continue cleanly when SDK is absent")

	print("WEB_RENDER_BUDGET_TEST failures=", failures)
	get_tree().quit(failures)
