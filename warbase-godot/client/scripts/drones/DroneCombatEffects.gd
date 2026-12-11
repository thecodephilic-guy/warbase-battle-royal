extends Node3D
## Match-local presentation. Wrecks and debris never enter combat collision or replication.

const MAX_WRECKS := 10
const SMOKE_LIMIT := 88
const DEBRIS_LIMIT := 48
const WRECK_LIFETIME := 4.8

class Particle:
	var index := 0
	var active := false
	var position := Vector3.ZERO
	var rotation := Vector3.ZERO
	var velocity := Vector3.ZERO
	var age := 0.0
	var life := 0.0
	var width := 0.0
	var tint := Color.WHITE

class Wreck:
	var model: Node3D
	var velocity := Vector3.ZERO
	var angular := Vector3.ZERO
	var age := 0.0
	var next_plume := 0.0
	var next_ember := 0.0
	var next_cookoff := 0.0
	var is_ground_vehicle := false
	var rest_height := 0.0
	var grounded := false

var _smoke: Array[Particle] = []
var _debris: Array[Particle] = []
var _wrecks: Array[Wreck] = []
var _smoke_cursor := 0
var _debris_cursor := 0
var _smoke_mm: MultiMesh
var _debris_mm: MultiMesh
var _ray := PhysicsRayQueryParameters3D.new()
static var _smoke_texture: ImageTexture
static var _smoke_quad: QuadMesh
static var _debris_box: BoxMesh
static var _smoke_material: StandardMaterial3D
static var _debris_material: StandardMaterial3D

func _ready() -> void:
	name = "DroneCombatEffects"
	add_to_group("drone_combat_effects")
	_ray.collision_mask = 1
	set_physics_process(false)
	_ensure_shared_resources()
	_smoke_mm = _create_batch("SmokeBatch", SMOKE_LIMIT, _smoke_quad, _smoke_material)
	_debris_mm = _create_batch("DebrisBatch", DEBRIS_LIMIT, _debris_box, _debris_material)
	for index in SMOKE_LIMIT:
		_smoke.append(_make_particle(index))
	for index in DEBRIS_LIMIT:
		_debris.append(_make_particle(index))

static func _ensure_shared_resources() -> void:
	if _smoke_quad == null:
		_smoke_quad = QuadMesh.new()
	if _debris_box == null:
		_debris_box = BoxMesh.new()
		_debris_box.size = Vector3(0.036, 0.023, 0.075)
	if _smoke_material == null:
		_smoke_material = StandardMaterial3D.new()
		_smoke_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_smoke_material.vertex_color_use_as_albedo = true
		_smoke_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_smoke_material.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
		_smoke_material.billboard_keep_scale = true
		_smoke_material.albedo_texture = _get_smoke_texture()
	if _debris_material == null:
		_debris_material = StandardMaterial3D.new()
		_debris_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_debris_material.vertex_color_use_as_albedo = true

func _create_batch(batch_name: String, count: int, mesh: Mesh, material: Material) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = count
	mm.visible_instance_count = 0
	var zero_xf := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
	for idx in count:
		mm.set_instance_transform(idx, zero_xf)
		mm.set_instance_color(idx, Color(0, 0, 0, 0))
	var node := MultiMeshInstance3D.new()
	node.name = batch_name
	node.multimesh = mm
	node.material_override = material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.custom_aabb = AABB(Vector3(-300.0, -50.0, -300.0), Vector3(600.0, 260.0, 600.0))
	node.ignore_occlusion_culling = true
	add_child(node)
	return mm

func _make_particle(idx: int) -> Particle:
	var particle := Particle.new()
	particle.index = idx
	return particle

static func _get_smoke_texture() -> ImageTexture:
	if _smoke_texture != null: return _smoke_texture
	var texture_size := 64
	var image := Image.create(texture_size, texture_size, false, Image.FORMAT_RGBA8)
	var noise := FastNoiseLite.new()
	noise.seed = 4919
	noise.frequency = 0.115
	for y in texture_size:
		for x in texture_size:
			var uv := Vector2(x, y) / float(texture_size - 1) * 2.0 - Vector2.ONE
			var turbulence := noise.get_noise_2d(x, y)
			var rim := uv.length() + turbulence * 0.28
			var density := (1.0 - smoothstep(0.22, 0.91, rim)) * (0.69 + turbulence * 0.30)
			var shading := 0.78 - uv.y * 0.17 + turbulence * 0.16
			image.set_pixel(x, y, Color(shading, shading, shading, density))
	image.generate_mipmaps()
	_smoke_texture = ImageTexture.create_from_image(image)
	return _smoke_texture

func ground_dust(position: Vector3, velocity: Vector3) -> void:
	if not position.is_finite(): return
	var drift := velocity * 0.25 + Vector3(randf_range(-0.15, 0.15), randf_range(0.1, 0.28), randf_range(-0.15, 0.15))
	_emit_smoke(position, drift, randf_range(0.35, 0.65), randf_range(0.2, 0.38), Color(0.68, 0.62, 0.54, 0.42))
	set_physics_process(true)

func missile_trail(position: Vector3) -> void:
	_emit_smoke(position, Vector3.UP * 0.18, 0.75, 0.16, Color(0.62, 0.61, 0.58, 0.38))
	set_physics_process(true)

func missile_explosion(position: Vector3) -> void:
	if not position.is_finite(): return
	Audio.explosion()
	var weapons = get_tree().get_first_node_in_group("weapon_system")
	if weapons and weapons.has_method("spawn_blast_crater"):
		weapons.spawn_blast_crater(position, 1.4)
	_burst(position, Vector3.ZERO, true)
	# Brief ignition followed by slower, irregular soot; no expanding solid sphere.
	_emit_smoke(position, Vector3.UP * 0.6, 0.10, 1.2, Color(1.0, 0.88, 0.62, 0.95))
	for index in 7:
		var direction := Vector3(randf_range(-1.0, 1.0), randf_range(0.2, 1.0), randf_range(-1.0, 1.0))
		_emit_smoke(position + direction * 0.3, direction * 2.0, randf_range(1.6, 2.7), randf_range(0.9, 1.6), Color(0.27, 0.26, 0.24, 0.75))
	set_physics_process(true)

func deploy_smoke_screen(center: Vector3, count: int = 14) -> void:
	if not center.is_finite(): return
	for i in count:
		var offset := Vector3(randf_range(-3.8, 3.8), randf_range(0.2, 0.7), randf_range(-3.8, 3.8))
		var drift := Vector3(randf_range(-0.5, 0.5), randf_range(0.25, 0.55), randf_range(-0.5, 0.5))
		_emit_smoke(center + offset, drift, randf_range(5.0, 7.5), randf_range(2.2, 3.5), Color(0.74, 0.73, 0.70, 0.88))
	set_physics_process(true)

func deflect_sparks(position: Vector3, normal: Vector3) -> void:
	if not position.is_finite(): return
	var dir := normal.normalized() if normal.is_finite() else Vector3.UP
	for index in 8:
		var spread := (dir + Vector3(randf_range(-0.6, 0.6), randf_range(0.1, 0.8), randf_range(-0.6, 0.6))).normalized()
		var debris := _debris[_debris_cursor]
		_debris_cursor = (_debris_cursor + 1) % _debris.size()
		var spark := Color(1.0, randf_range(0.85, 1.0), 0.35)
		_start(_debris_mm, debris, position + dir * 0.08, spread * randf_range(4.5, 9.5), randf_range(0.18, 0.38), randf_range(0.28, 0.52), spark, spread * TAU)
	set_physics_process(true)

func emit_critical_hull_smoke(position: Vector3, velocity: Vector3) -> void:
	if not position.is_finite(): return
	var drift := velocity * 0.15 + Vector3(randf_range(-0.2, 0.2), randf_range(0.6, 1.1), randf_range(-0.2, 0.2))
	_emit_smoke(position, drift, randf_range(1.2, 1.8), randf_range(0.4, 0.7), Color(0.16, 0.15, 0.14, 0.92))
	if randf() < 0.45:
		var ember := _debris[_debris_cursor]
		_debris_cursor = (_debris_cursor + 1) % _debris.size()
		var ember_dir := Vector3(randf_range(-0.3, 0.3), randf_range(0.8, 1.5), randf_range(-0.3, 0.3))
		_start(_debris_mm, ember, position, ember_dir + velocity * 0.1, randf_range(0.2, 0.4), randf_range(0.25, 0.45), Color(1.0, 0.55, 0.15), Vector3.ZERO)
	set_physics_process(true)

func deploy_flares(origin: Vector3, rear_dir: Vector3, count: int = 4) -> void:
	if not origin.is_finite(): return
	for i in count:
		var spread := (rear_dir + Vector3(randf_range(-0.6, 0.6), randf_range(-0.4, 0.2), randf_range(-0.6, 0.6))).normalized()
		var vel := spread * randf_range(4.0, 7.5) + Vector3.DOWN * 1.5
		_emit_smoke(origin, vel, randf_range(2.0, 3.2), randf_range(0.4, 0.7), Color(1.0, 0.94, 0.55, 0.95))
	set_physics_process(true)

func deploy_nitro_burst(origin: Vector3, rear_dir: Vector3) -> void:
	if not origin.is_finite(): return
	for i in 6:
		var vel := rear_dir * randf_range(3.0, 6.0) + Vector3(randf_range(-0.3, 0.3), randf_range(0.1, 0.4), randf_range(-0.3, 0.3))
		var is_flame := i < 3
		var col := Color(0.25, 0.65, 1.0, 0.9) if is_flame else Color(0.85, 0.85, 0.85, 0.6)
		_emit_smoke(origin, vel, randf_range(0.4, 0.8), randf_range(0.3, 0.6), col)
	set_physics_process(true)

func hit(position: Vector3, direction: Vector3, intensity: float) -> void:
	if not position.is_finite(): return
	var strength := clampf(intensity, 0.65, 2.0)
	var drift := -direction.normalized() if direction.is_finite() else Vector3.ZERO
	for index in (2 if strength < 1.25 else 3):
		var offset := Vector3(randf_range(-0.11, 0.11), randf_range(0.09, 0.24), randf_range(-0.11, 0.11))
		_emit_smoke(position + offset, drift * 0.42 + Vector3.UP * randf_range(0.32, 0.68),
			randf_range(0.68, 1.02), randf_range(0.32, 0.55) * sqrt(strength), Color(0.46, 0.43, 0.39, 0.85))
	set_physics_process(true)

func crash(source: Node3D, velocity: Vector3) -> Node3D:
	if not source.global_position.is_finite(): return null
	if _wrecks.size() >= MAX_WRECKS:
		_wrecks.pop_front().model.queue_free()
	var wreck := Wreck.new()
	wreck.model = source.call("make_wreck_visual", self) as Node3D
	wreck.model.global_transform = source.global_transform
	var forward := -source.global_basis.z.normalized()
	wreck.velocity = velocity.limit_length(16.0) + forward * 1.3 + Vector3.UP * 0.9
	var side := -1.0 if randf() < 0.5 else 1.0
	wreck.angular = Vector3(randf_range(-1.9, -0.9), side * 0.7, side * randf_range(2.1, 3.5))
	wreck.is_ground_vehicle = String(source.get("chassis_id")) in ["tracked", "wheels"] if "chassis_id" in source else (GameState.selected_drone_chassis in ["tracked", "wheels"])
	_wrecks.append(wreck)
	_burst(wreck.model.global_position, wreck.velocity * 0.2, false)
	set_physics_process(true)
	return wreck.model

func _burst(position: Vector3, drift: Vector3, ground_impact: bool) -> void:
	var tint := Color(0.32, 0.30, 0.28, 0.9) if ground_impact else Color(0.24, 0.22, 0.21, 0.96)
	_emit_smoke(position + Vector3.UP * 0.14, drift * 0.12, 0.24, 0.97, Color(1.0, 0.54, 0.17, 1.0))
	for index in 5:
		var velocity := Vector3(randf_range(-1.5, 1.5), randf_range(0.22, 1.28), randf_range(-1.5, 1.5))
		_emit_smoke(position + velocity * 0.12, velocity + drift * 0.18,
			randf_range(1.3, 2.0), randf_range(0.63, 1.02), tint)
	for index in (9 if ground_impact else 13):
		var direction := Vector3(randf_range(-1.0, 1.0), randf_range(0.12, 1.0), randf_range(-1.0, 1.0)).normalized()
		var debris := _debris[_debris_cursor]
		_debris_cursor = (_debris_cursor + 1) % _debris.size()
		var ember := Color(1.0, randf_range(0.45, 0.82), 0.16)
		_start(_debris_mm, debris, position + direction * 0.17, direction * randf_range(1.8, 5.5) + drift,
			randf_range(0.36, 0.88), randf_range(0.54, 1.3), ember, direction * TAU)

func _emit_smoke(position: Vector3, velocity: Vector3, life: float, width: float, tint: Color) -> void:
	var smoke := _smoke[_smoke_cursor]
	_smoke_cursor = (_smoke_cursor + 1) % _smoke.size()
	_start(_smoke_mm, smoke, position, velocity, life, width, tint, Vector3.ZERO)

func _start(mm: MultiMesh, particle: Particle, position: Vector3, velocity: Vector3, life: float, width: float, tint: Color, initial_rot: Vector3) -> void:
	particle.active = true
	particle.age = 0.0
	particle.life = life
	particle.width = width
	particle.position = position
	particle.rotation = initial_rot
	particle.velocity = velocity
	particle.tint = tint
	if mm != null:
		var scale := width * (0.68 if mm == _smoke_mm else 1.0)
		var basis := (Basis.IDENTITY if mm == _smoke_mm else Basis.from_euler(initial_rot)).scaled(Vector3.ONE * scale)
		mm.set_instance_transform(particle.index, Transform3D(basis, position))
		mm.set_instance_color(particle.index, tint)
		if particle.index + 1 > mm.visible_instance_count:
			mm.visible_instance_count = particle.index + 1

func _physics_process(delta: float) -> void:
	for index in range(_wrecks.size() - 1, -1, -1):
		var wreck := _wrecks[index]
		wreck.age += delta
		if wreck.age >= WRECK_LIFETIME:
			wreck.model.queue_free()
			_wrecks.remove_at(index)
			continue
		_advance_wreck(wreck, delta)
	var active := _advance_particles(_smoke_mm, _smoke, delta, true)
	active = _advance_particles(_debris_mm, _debris, delta, false) or active
	if _wrecks.is_empty() and not active: set_physics_process(false)

func _advance_wreck(wreck: Wreck, delta: float) -> void:
	var model := wreck.model
	if not wreck.grounded:
		wreck.velocity.y -= 11.0 * delta
		wreck.velocity *= exp(-0.58 * delta)
		var end := model.global_position + wreck.velocity * delta
		var travel := end - model.global_position
		_ray.from = model.global_position
		_ray.to = end + travel.normalized() * 0.25
		var contact := get_world_3d().direct_space_state.intersect_ray(_ray)
		if contact.is_empty():
			model.global_position = end
			model.rotation += wreck.angular * delta
		else:
			var normal: Vector3 = contact.normal
			model.global_position = Vector3(contact.position) + normal * 0.39
			_burst(Vector3(contact.position) + normal * 0.12, wreck.velocity * 0.28, true)
			wreck.grounded = normal.y > 0.55
			wreck.velocity = wreck.velocity.slide(normal) * 0.27 + normal * 0.8
			wreck.angular *= 0.28
			if wreck.grounded:
				wreck.rest_height = float(contact.position.y) + _ground_clearance(wreck)
	if wreck.is_ground_vehicle and wreck.age < 1.8 and wreck.age >= wreck.next_cookoff:
		wreck.next_cookoff = wreck.age + randf_range(0.18, 0.32)
		var pop_pos := model.global_position + Vector3(randf_range(-0.25, 0.25), randf_range(0.08, 0.28), randf_range(-0.25, 0.25))
		var pop_dir := Vector3(randf_range(-0.6, 0.6), randf_range(0.7, 1.8), randf_range(-0.6, 0.6)).normalized()
		_emit_smoke(pop_pos, pop_dir * 1.5, randf_range(0.5, 0.9), randf_range(0.35, 0.65), Color(1.0, 0.5, 0.15, 0.95))
		var ember := _debris[_debris_cursor]
		_debris_cursor = (_debris_cursor + 1) % _debris.size()
		_start(_debris_mm, ember, pop_pos, pop_dir * randf_range(3.0, 6.5), randf_range(0.2, 0.4), randf_range(0.25, 0.5), Color(1.0, 0.85, 0.25), Vector3.ZERO)
		Audio.cookoff_pop(-4.0)
	if wreck.grounded:
		model.rotation.x = lerp_angle(model.rotation.x, -0.24, delta * 5.0)
		model.rotation.z = lerp_angle(model.rotation.z, signf(wreck.angular.z) * 0.32, delta * 5.0)
		model.global_position.y = lerpf(model.global_position.y, wreck.rest_height, delta * 7.0)
		if wreck.age < 3.0 and wreck.age >= wreck.next_ember:
			wreck.next_ember = wreck.age + randf_range(0.17, 0.31)
			var outlet := model.to_global(Vector3(0.065, 0.07, 0.09))
			_emit_smoke(outlet, Vector3.UP * 0.72, 0.27, 0.28, Color(1.0, 0.46, 0.09, 0.94))
	if wreck.age < 3.35 and wreck.age >= wreck.next_plume:
		wreck.next_plume = wreck.age + (0.18 if wreck.grounded else 0.105)
		var drift := Vector3(randf_range(-0.23, 0.23), randf_range(0.55, 1.03), randf_range(-0.23, 0.23))
		_emit_smoke(model.global_position + Vector3.UP * 0.18, drift + wreck.velocity * (0.0 if wreck.grounded else 0.11),
			1.65, 0.60 if wreck.grounded else 0.48, Color(0.23, 0.22, 0.22, 0.82))

func _ground_clearance(wreck: Wreck) -> float:
	var model := wreck.model
	var rest_angles := Vector3(-0.24, model.rotation.y, signf(wreck.angular.z) * 0.32)
	var rest_basis := Basis.from_euler(rest_angles).scaled(model.scale)
	var rest := Transform3D(rest_basis, Vector3.ZERO) * model.global_transform.affine_inverse()
	var lowest := 0.0
	for mesh in model.find_children("*", "MeshInstance3D", true, false):
		if not mesh.is_visible_in_tree(): continue
		var bounds: AABB = (rest * mesh.global_transform) * mesh.get_aabb()
		lowest = minf(lowest, bounds.position.y)
	return clampf(-lowest + 0.015, 0.10, 0.56)

func _advance_particles(mm: MultiMesh, pool: Array[Particle], delta: float, is_smoke: bool) -> bool:
	var max_visible := 0
	var zero_xf := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
	for particle in pool:
		if not particle.active: continue
		particle.age += delta
		if particle.age >= particle.life:
			particle.active = false
			mm.set_instance_transform(particle.index, zero_xf)
			mm.set_instance_color(particle.index, Color(0, 0, 0, 0))
			continue
		if particle.index + 1 > max_visible:
			max_visible = particle.index + 1
		var progress := particle.age / particle.life
		particle.position += particle.velocity * delta
		if is_smoke:
			var s := particle.width * (0.68 + 1.52 * progress)
			var tint := particle.tint
			tint.a *= (1.0 - smoothstep(0.1, 1.0, progress))
			mm.set_instance_transform(particle.index, Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * s), particle.position))
			mm.set_instance_color(particle.index, tint)
		else:
			particle.velocity.y -= 8.0 * delta
			particle.rotation += Vector3(5.0, 7.0, 4.0) * delta
			var s := particle.width * (1.0 - 0.7 * progress)
			var basis := Basis.from_euler(particle.rotation).scaled(Vector3.ONE * s)
			mm.set_instance_transform(particle.index, Transform3D(basis, particle.position))
			mm.set_instance_color(particle.index, particle.tint.lerp(Color("343031"), progress))
	mm.visible_instance_count = max_visible
	return max_visible > 0
