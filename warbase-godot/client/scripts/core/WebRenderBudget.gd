extends RefCounted
## Resolution policy affects the 3D render target only, never UI or simulation.

static func scale_for_size(size: Vector2i, quality: String) -> float:
	if quality == "ultra" or size.x <= 0 or size.y <= 0: return 1.0
	var budget := 1920.0 * 1080.0
	if quality == "medium": budget = 1600.0 * 900.0
	elif quality == "low": budget = 1280.0 * 720.0
	return clampf(sqrt(budget / (float(size.x) * float(size.y))), 0.25, 1.0)

static func apply(viewport: Viewport, size: Vector2i, quality: String) -> void:
	viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	var scale := scale_for_size(size, quality)
	if not is_equal_approx(viewport.scaling_3d_scale, scale):
		viewport.scaling_3d_scale = scale
	viewport.msaa_3d = Viewport.MSAA_DISABLED if quality == "low" else Viewport.MSAA_2X
	viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if quality == "low" else Viewport.SCREEN_SPACE_AA_DISABLED
