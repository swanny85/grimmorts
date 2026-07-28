class_name RealmWorld
extends Node3D

signal move_requested(position: Vector3)
signal stop_requested
signal target_requested(entity_id: int, attack: bool)
signal ability_requested(
	ability_id: String,
	target_id: int,
	ground_position: Vector3,
	option: String
)
signal target_changed(target: Dictionary)
signal entities_changed(entities: Array)

const CAMERA_SCRIPT := preload("res://src/camera/isometric_camera.gd")
const CON_COLORS := {
	"green": Color("#63b874"),
	"light-blue": Color("#79c7df"),
	"blue": Color("#5b7fe3"),
	"yellow": Color("#e6c45b"),
	"red": Color("#d75b50"),
	"purple": Color("#b57ae2"),
	"orange": Color("#ef8a38"),
}

var _camera_rig: IsometricCamera
var _entity_nodes: Dictionary = {}
var _materials: Dictionary = {}
var _local_network_id := 0
var _selected_entity_id := 0
var _class_definition: Dictionary = {}
var _character: Dictionary = {}
var _last_authoritative_local_position := Vector3.ZERO
var _has_authoritative_local_position := false
var _input_captured := false


func _ready() -> void:
	_build_environment()
	_camera_rig = CAMERA_SCRIPT.new()
	_camera_rig.name = "IsometricCamera"
	add_child(_camera_rig)


func _process(delta: float) -> void:
	for entity_id in _entity_nodes:
		var node := _entity_nodes[entity_id] as Area3D
		var target_position: Vector3 = node.get_meta("target_position", node.position)
		node.position = node.position.lerp(target_position, minf(delta * 12.0, 1.0))

	var local_node: Area3D = _entity_nodes.get(_local_network_id)
	if is_instance_valid(local_node):
		_camera_rig.set_follow_position(local_node.position)


func _unhandled_input(event: InputEvent) -> void:
	if not visible or _input_captured:
		return
	if event.is_action_pressed("recenter_camera"):
		recenter_camera()
	elif event.is_action_pressed("stop_movement"):
		stop_requested.emit()
	elif event is InputEventMouseButton:
		var mouse_event := event as InputEventMouseButton
		if not mouse_event.pressed:
			return
		if mouse_event.button_index == MOUSE_BUTTON_RIGHT:
			_context_click(mouse_event.position)
		elif mouse_event.button_index == MOUSE_BUTTON_LEFT:
			_select_click(mouse_event.position)


func configure(character: Dictionary, classes: Array) -> void:
	_character = character.duplicate(true)
	_class_definition = {}
	var class_key := String(character.get("class_key", "vanguard"))
	for definition in classes:
		if definition is Dictionary and String(definition.get("id", "")) == class_key:
			_class_definition = (definition as Dictionary).duplicate(true)
			break


func set_local_network_id(network_id: int) -> void:
	if network_id != _local_network_id:
		_has_authoritative_local_position = false
	_local_network_id = network_id


func apply_full_snapshot(frame: Dictionary) -> void:
	var snapshot := frame.duplicate(true)
	snapshot["full_snapshot"] = true
	apply_frame(snapshot)


func apply_frame(frame: Dictionary) -> void:
	if bool(frame.get("full_snapshot", false)):
		_clear_entities()

	var raw_entities: Variant = frame.get("entities", [])
	if raw_entities is Array:
		for raw_entity in raw_entities as Array:
			if raw_entity is Dictionary:
				_upsert_entity(raw_entity as Dictionary)

	var removed: Variant = frame.get("removed_entity_ids", [])
	if removed is Array:
		for entity_id in removed as Array:
			_remove_entity(int(entity_id))

	_emit_entity_summary()


func handle_game_event(event: Dictionary) -> void:
	if String(event.get("type", "")) != "command_result":
		return
	if String(event.get("result", "")) != "rejected":
		return
	if String(event.get("command", "")) != "move_to":
		return
	var actor_id := int(event.get("actor_id", _local_network_id))
	if actor_id != _local_network_id or not _has_authoritative_local_position:
		return
	var local_node: Area3D = _entity_nodes.get(_local_network_id)
	if is_instance_valid(local_node):
		local_node.set_meta("target_position", _last_authoritative_local_position)


func cast_ability(ability_id: String) -> void:
	if ability_id.is_empty():
		return
	var abilities: Array = _class_definition.get("abilities", [])
	var ability: Dictionary = {}
	for ability_value in abilities:
		if (
			ability_value is Dictionary
			and String((ability_value as Dictionary).get("id", "")) == ability_id
		):
			ability = ability_value as Dictionary
			break
	if ability.is_empty():
		return
	var targeting := String(ability.get("targeting", "target"))
	var target_id := _selected_entity_id
	var ground_position := _local_position()

	match targeting:
		"self":
			target_id = _local_network_id
		"ground":
			var pointer_ground: Variant = _ground_under_pointer()
			if pointer_ground != null:
				ground_position = pointer_ground as Vector3
		"target":
			if target_id == 0:
				return

	ability_requested.emit(
		String(ability.get("id", "")),
		target_id,
		ground_position,
		""
	)


func recenter_camera() -> void:
	_camera_rig.recenter()


func set_input_captured(captured: bool) -> void:
	_input_captured = captured
	if is_instance_valid(_camera_rig):
		_camera_rig.set_input_captured(captured)


func _context_click(screen_position: Vector2) -> void:
	var hit := _raycast(screen_position)
	if hit.is_empty():
		return
	var collider: Object = hit.get("collider")
	if collider is Area3D and collider.has_meta("entity_id"):
		_select_entity(int(collider.get_meta("entity_id")))
		target_requested.emit(_selected_entity_id, true)
		return

	var destination: Vector3 = hit.get("position", Vector3.ZERO)
	var local_node: Area3D = _entity_nodes.get(_local_network_id)
	if is_instance_valid(local_node):
		local_node.set_meta("target_position", destination)
	move_requested.emit(destination)


func _select_click(screen_position: Vector2) -> void:
	var hit := _raycast(screen_position)
	if hit.is_empty():
		return
	var collider: Object = hit.get("collider")
	if collider is Area3D and collider.has_meta("entity_id"):
		_select_entity(int(collider.get_meta("entity_id")))
		target_requested.emit(_selected_entity_id, false)


func _select_entity(entity_id: int) -> void:
	if _selected_entity_id != 0:
		var previous: Area3D = _entity_nodes.get(_selected_entity_id)
		if is_instance_valid(previous):
			var previous_ring: MeshInstance3D = previous.get_node_or_null("SelectionRing")
			if is_instance_valid(previous_ring):
				previous_ring.visible = false

	_selected_entity_id = entity_id
	var selected: Area3D = _entity_nodes.get(entity_id)
	if not is_instance_valid(selected):
		target_changed.emit({})
		return
	var ring: MeshInstance3D = selected.get_node_or_null("SelectionRing")
	if is_instance_valid(ring):
		ring.visible = true
	var entity: Dictionary = selected.get_meta("entity", {})
	target_changed.emit(entity)


func _upsert_entity(entity: Dictionary) -> void:
	var entity_id := int(entity.get("id", 0))
	if entity_id <= 0:
		return
	var node: Area3D = _entity_nodes.get(entity_id)
	if not is_instance_valid(node):
		node = _create_entity_visual(entity)
		_entity_nodes[entity_id] = node
		add_child(node)

	var target := RealmConnection.server_to_world(
		int(entity.get("x", 0)),
		int(entity.get("z", 0))
	)
	if not node.has_meta("target_position"):
		node.position = target
	node.set_meta("target_position", target)
	node.set_meta("entity", entity.duplicate(true))
	if entity_id == _local_network_id:
		_last_authoritative_local_position = target
		_has_authoritative_local_position = true

	var label: Label3D = node.get_node_or_null("Name")
	if is_instance_valid(label):
		label.text = "%s  ·  Lv %d\n%d / %d" % [
			String(entity.get("name", "Unknown")),
			int(entity.get("level", 1)),
			int(entity.get("hp", 0)),
			maxi(int(entity.get("max_hp", 1)), 1),
		]

	node.visible = not bool(entity.get("spirit", false)) or entity_id == _local_network_id
	node.scale = Vector3.ONE * (0.75 if bool(entity.get("dead", false)) else 1.0)


func _create_entity_visual(entity: Dictionary) -> Area3D:
	var root := Area3D.new()
	var entity_id := int(entity.get("id", 0))
	root.name = "Entity%d" % entity_id
	root.collision_layer = 2
	root.collision_mask = 0
	root.monitoring = false
	root.set_meta("entity_id", entity_id)

	var shape := CollisionShape3D.new()
	var capsule_shape := CapsuleShape3D.new()
	capsule_shape.radius = 0.65
	capsule_shape.height = 2.2
	shape.shape = capsule_shape
	shape.position.y = 1.1
	root.add_child(shape)

	var body := MeshInstance3D.new()
	body.name = "Body"
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.62
	capsule.height = 2.0
	body.mesh = capsule
	body.position.y = 1.0
	body.material_override = _entity_material(entity)
	root.add_child(body)

	var selection_ring := MeshInstance3D.new()
	selection_ring.name = "SelectionRing"
	var selection_torus := TorusMesh.new()
	selection_torus.inner_radius = 0.82
	selection_torus.outer_radius = 1.0
	selection_torus.rings = 20
	selection_torus.ring_segments = 8
	selection_ring.mesh = selection_torus
	selection_ring.position.y = 0.06
	selection_ring.material_override = _material("selection", Color("#ffd166"), true)
	selection_ring.visible = false
	root.add_child(selection_ring)

	if String(entity.get("kind", "")) == "npc":
		var con_ring := MeshInstance3D.new()
		con_ring.name = "ConRing"
		var con_torus := TorusMesh.new()
		con_torus.inner_radius = 0.7
		con_torus.outer_radius = 0.78
		con_torus.rings = 20
		con_torus.ring_segments = 8
		con_ring.mesh = con_torus
		con_ring.position.y = 0.04
		var con_key := "orange" if bool(entity.get("ultra_rare", false)) else String(
			entity.get("con_color", "yellow")
		)
		con_ring.material_override = _material(
			"con-%s" % con_key,
			CON_COLORS.get(con_key, CON_COLORS.yellow),
			true
		)
		root.add_child(con_ring)

	var label := Label3D.new()
	label.name = "Name"
	label.position.y = 2.55
	label.font_size = 24
	label.outline_size = 6
	label.modulate = Color.WHITE
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	root.add_child(label)
	return root


func _remove_entity(entity_id: int) -> void:
	var node: Area3D = _entity_nodes.get(entity_id)
	if is_instance_valid(node):
		if node.get_parent() == self:
			remove_child(node)
		node.queue_free()
	_entity_nodes.erase(entity_id)
	if _selected_entity_id == entity_id:
		_selected_entity_id = 0
		target_changed.emit({})


func _clear_entities() -> void:
	for node in _entity_nodes.values():
		if is_instance_valid(node):
			if node.get_parent() == self:
				remove_child(node)
			node.queue_free()
	_entity_nodes.clear()
	_selected_entity_id = 0
	_has_authoritative_local_position = false
	target_changed.emit({})


func _emit_entity_summary() -> void:
	var summary: Array = []
	for entity_id in _entity_nodes:
		var node := _entity_nodes[entity_id] as Area3D
		var entity: Dictionary = node.get_meta("entity", {}).duplicate(true)
		entity["world_position"] = node.position
		entity["is_local"] = int(entity_id) == _local_network_id
		summary.append(entity)
	entities_changed.emit(summary)


func _raycast(screen_position: Vector2) -> Dictionary:
	var origin := _camera_rig.camera.project_ray_origin(screen_position)
	var direction := _camera_rig.camera.project_ray_normal(screen_position)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + direction * 500.0)
	query.collision_mask = 3
	query.collide_with_areas = true
	query.collide_with_bodies = true
	return get_world_3d().direct_space_state.intersect_ray(query)


func _ground_under_pointer() -> Variant:
	var hit := _raycast(get_viewport().get_mouse_position())
	if hit.is_empty():
		return null
	if hit.get("collider") is StaticBody3D:
		return hit.get("position", Vector3.ZERO)
	return null


func _local_position() -> Vector3:
	var node: Area3D = _entity_nodes.get(_local_network_id)
	return node.position if is_instance_valid(node) else Vector3.ZERO


func _entity_material(entity: Dictionary) -> StandardMaterial3D:
	var kind := String(entity.get("kind", "npc"))
	if int(entity.get("id", 0)) == _local_network_id:
		return _material("local-player", Color("#5da9e9"))
	match kind:
		"player":
			return _material("player", Color("#66d9d0"))
		"hireling":
			return _material("hireling", Color("#86b6d9"))
		"corpse":
			return _material("corpse", Color("#8a8479"))
		"anchor":
			return _material("anchor", Color("#74d7c9"), true)
		_:
			return _material("npc", Color("#697f57"))


func _material(key: String, color: Color, emissive := false) -> StandardMaterial3D:
	if _materials.has(key):
		return _materials[key]
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.72
	if emissive:
		material.emission_enabled = true
		material.emission = color * 0.55
	_materials[key] = material
	return material


func _build_environment() -> void:
	var environment_node := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color("#0b1717")
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#8eb3a4")
	environment.ambient_light_energy = 0.68
	environment.fog_enabled = true
	environment.fog_light_color = Color("#172c28")
	environment.fog_density = 0.006
	environment_node.environment = environment
	add_child(environment_node)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-58.0, -38.0, 0.0)
	sun.light_color = Color("#f1d9ab")
	sun.light_energy = 1.6
	sun.shadow_enabled = true
	add_child(sun)

	var ground_body := StaticBody3D.new()
	ground_body.name = "WalkableGround"
	ground_body.collision_layer = 1
	var ground_mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(360.0, 360.0)
	ground_mesh.mesh = plane
	ground_mesh.material_override = _material("ground", Color("#263729"))
	ground_body.add_child(ground_mesh)
	var ground_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(360.0, 0.2, 360.0)
	ground_shape.shape = box
	ground_shape.position.y = -0.1
	ground_body.add_child(ground_shape)
	add_child(ground_body)

	var road_points := [
		Vector3(-72, 0, -94),
		Vector3(-45, 0, -73),
		Vector3(-18, 0, -49),
		Vector3(5, 0, -20),
		Vector3(22, 0, 10),
		Vector3(34, 0, 38),
		Vector3(43, 0, 51),
	]
	for index in road_points.size() - 1:
		_create_road_segment(road_points[index], road_points[index + 1])
	_create_landmarks()
	_create_forest()


func _create_road_segment(from: Vector3, to: Vector3) -> void:
	var direction := to - from
	var road := MeshInstance3D.new()
	var road_mesh := BoxMesh.new()
	road_mesh.size = Vector3(7.5, 0.12, direction.length())
	road.mesh = road_mesh
	road.position = (from + to) * 0.5 + Vector3.UP * 0.06
	road.rotation.y = atan2(direction.x, direction.z)
	road.material_override = _material("road", Color("#665c49"))
	add_child(road)


func _create_landmarks() -> void:
	for position in [
		Vector3(-63, 1.8, -83),
		Vector3(-48, 1.8, -95),
		Vector3(-30, 1.8, -90),
		Vector3(-19, 1.8, -72),
	]:
		var house := MeshInstance3D.new()
		var house_mesh := BoxMesh.new()
		house_mesh.size = Vector3(7.0, 3.6, 5.6)
		house.mesh = house_mesh
		house.position = position
		house.material_override = _material("town", Color("#716a52"))
		add_child(house)

	for position in [
		Vector3(34, 2.2, 44),
		Vector3(50, 2.2, 45),
		Vector3(48, 2.2, 59),
	]:
		var tent := MeshInstance3D.new()
		var tent_mesh := PrismMesh.new()
		tent_mesh.size = Vector3(5.2, 4.2, 5.8)
		tent.mesh = tent_mesh
		tent.position = position
		tent.material_override = _material("tent", Color("#465641"))
		add_child(tent)

	for index in 7:
		var pillar := MeshInstance3D.new()
		var pillar_mesh := CylinderMesh.new()
		pillar_mesh.top_radius = 0.75
		pillar_mesh.bottom_radius = 0.9
		pillar_mesh.height = 4.0 + float(index % 3)
		pillar.mesh = pillar_mesh
		var angle := TAU * float(index) / 7.0
		pillar.position = Vector3(79 + cos(angle) * 10.0, pillar_mesh.height * 0.5, 82 + sin(angle) * 8.0)
		pillar.material_override = _material("ruin", Color("#4e554b"))
		add_child(pillar)


func _create_forest() -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 0x4752494D
	for index in 80:
		var position := Vector3(
			random.randf_range(-165.0, 150.0),
			0.0,
			random.randf_range(-175.0, 145.0)
		)
		if position.distance_to(Vector3(-35, 0, -65)) < 24.0:
			continue
		var tree := Node3D.new()
		tree.name = "Tree%d" % index
		tree.position = position
		var trunk := MeshInstance3D.new()
		var trunk_mesh := CylinderMesh.new()
		trunk_mesh.top_radius = 0.28
		trunk_mesh.bottom_radius = 0.42
		trunk_mesh.height = random.randf_range(4.0, 7.0)
		trunk.mesh = trunk_mesh
		trunk.position.y = trunk_mesh.height * 0.5
		trunk.material_override = _material("trunk", Color("#3a2a20"))
		tree.add_child(trunk)
		var crown := MeshInstance3D.new()
		var crown_mesh := SphereMesh.new()
		crown_mesh.radius = random.randf_range(1.4, 2.4)
		crown_mesh.height = crown_mesh.radius * 2.0
		crown.mesh = crown_mesh
		crown.position.y = trunk_mesh.height + crown_mesh.radius * 0.4
		crown.scale.y = 1.35
		crown.material_override = _material("pine", Color("#1a3a2b"))
		tree.add_child(crown)
		add_child(tree)
