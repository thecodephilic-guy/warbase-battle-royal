extends Control
## Static canvas details; redraw only on resize, never on a frame timer.
var accent := Color("c6ff5a")
var backdrop := false
var bleed := Vector4.ZERO

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)

func _draw() -> void:
	if backdrop:
		var grid := Color(0.36, 0.58, 0.62, 0.032)
		for x in range(0, int(size.x), 72): draw_line(Vector2(x, 0), Vector2(x, size.y), grid)
		for y in range(0, int(size.y), 72): draw_line(Vector2(0, y), Vector2(size.x, y), grid)
		draw_circle(Vector2(size.x * 0.85, size.y * 0.15), maxf(size.x, size.y) * 0.35, Color(0.18, 0.42, 0.48, 0.035))
		draw_circle(Vector2(size.x * 0.15, size.y * 0.88), maxf(size.x, size.y) * 0.28, Color(0.28, 0.48, 0.24, 0.025))
		return
	var c := Color(accent, 0.55)
	var corner_inset := 10.0
	var length := 12.0
	var start := Vector2(corner_inset, corner_inset)
	var end := size - Vector2(corner_inset, corner_inset)
	if end.x <= start.x or end.y <= start.y:
		return
	for p in [start, Vector2(end.x, start.y), Vector2(start.x, end.y), end]:
		var sx := 1.0 if p.x < size.x * 0.5 else -1.0
		var sy := 1.0 if p.y < size.y * 0.5 else -1.0
		draw_line(p, p + Vector2(length * sx, 0), c, 1.5)
		draw_line(p, p + Vector2(0, length * sy), c, 1.5)
