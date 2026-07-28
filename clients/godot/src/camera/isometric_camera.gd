class_name IsometricCamera
extends Node3D

const MIN_ZOOM := 24.0
const MAX_ZOOM := 68.0
const EDGE_MARGIN := 14.0
const EDGE_SPEED := 20.0

var camera: Camera3D
var follow_position := Vector3.ZERO
var pan_offset := Vector3.ZERO
var _middle_dragging := false
var _input_captured := false


func _ready() -> void:
	camera = Camera3D.new()
	camera.name = "TacticalCamera"
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 42.0
	camera.near = 0.2
	camera.far = 500.0
	camera.position = Vector3(22.0, 28.0, 22.0)
	add_child(camera)
	camera.look_at(Vector3.ZERO, Vector3.UP)


func _process(delta: float) -> void:
	_apply_edge_pan(delta)
	global_position = follow_position + pan_offset


func _unhandled_input(event: InputEvent) -> void:
	if _input_captured:
		return
	if event is InputEventMouseButton:
		var mouse_event := event as InputEventMouseButton
		if mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP and mouse_event.pressed:
			camera.size = clampf(camera.size - 3.0, MIN_ZOOM, MAX_ZOOM)
		elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_DOWN and mouse_event.pressed:
			camera.size = clampf(camera.size + 3.0, MIN_ZOOM, MAX_ZOOM)
		elif mouse_event.button_index == MOUSE_BUTTON_MIDDLE:
			_middle_dragging = mouse_event.pressed
	elif event is InputEventMouseMotion and _middle_dragging:
		var motion := event as InputEventMouseMotion
		_pan_screen_delta(motion.relative)
	elif event is InputEventPanGesture:
		var pan := event as InputEventPanGesture
		_pan_screen_delta(pan.delta * 12.0)
	elif event is InputEventMagnifyGesture:
		var magnify := event as InputEventMagnifyGesture
		camera.size = clampf(camera.size / magnify.factor, MIN_ZOOM, MAX_ZOOM)


func set_follow_position(value: Vector3) -> void:
	follow_position = value


func recenter() -> void:
	pan_offset = Vector3.ZERO


func set_input_captured(captured: bool) -> void:
	_input_captured = captured
	if captured:
		_middle_dragging = false


func _pan_screen_delta(delta: Vector2) -> void:
	var scale := camera.size * 0.0018
	var right := Vector3(camera.global_basis.x.x, 0.0, camera.global_basis.x.z).normalized()
	var forward := Vector3(camera.global_basis.y.x, 0.0, camera.global_basis.y.z).normalized()
	pan_offset += (-right * delta.x + forward * delta.y) * scale
	pan_offset.x = clampf(pan_offset.x, -80.0, 80.0)
	pan_offset.z = clampf(pan_offset.z, -80.0, 80.0)


func _apply_edge_pan(delta: float) -> void:
	if _input_captured or _middle_dragging or not get_viewport().has_focus():
		return
	var viewport_size := get_viewport().get_visible_rect().size
	var pointer := get_viewport().get_mouse_position()
	var direction := Vector2.ZERO
	if pointer.x <= EDGE_MARGIN:
		direction.x -= 1.0
	elif pointer.x >= viewport_size.x - EDGE_MARGIN:
		direction.x += 1.0
	if pointer.y <= EDGE_MARGIN:
		direction.y -= 1.0
	elif pointer.y >= viewport_size.y - EDGE_MARGIN:
		direction.y += 1.0
	if direction != Vector2.ZERO:
		_pan_screen_delta(direction.normalized() * -EDGE_SPEED * delta * 10.0)
