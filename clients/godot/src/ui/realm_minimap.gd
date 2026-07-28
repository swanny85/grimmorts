class_name RealmMinimap
extends Control

const MIN_X := -173.0
const MAX_X := 157.0
const MIN_Z := -186.0
const MAX_Z := 154.0
const CON_COLORS := {
	"green": Color("#63b874"),
	"light-blue": Color("#79c7df"),
	"blue": Color("#5b7fe3"),
	"yellow": Color("#e6c45b"),
	"red": Color("#d75b50"),
	"purple": Color("#b57ae2"),
	"orange": Color("#ef8a38"),
}

var _entities: Array = []


func _ready() -> void:
	custom_minimum_size = Vector2(210.0, 210.0)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func set_entities(entities: Array) -> void:
	_entities = entities.duplicate(true)
	queue_redraw()


func _draw() -> void:
	var bounds := Rect2(Vector2.ZERO, size)
	draw_style_box(_panel_style(), bounds)
	draw_string(
		ThemeDB.fallback_font,
		Vector2(size.x * 0.5 - 5.0, 19.0),
		"N",
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		14,
		Color("#e7d8b4")
	)
	for entity_value in _entities:
		if not entity_value is Dictionary:
			continue
		var entity := entity_value as Dictionary
		var position: Vector3 = entity.get("world_position", Vector3.ZERO)
		var point := Vector2(
			remap(position.x, MIN_X, MAX_X, 8.0, size.x - 8.0),
			remap(position.z, MAX_Z, MIN_Z, 8.0, size.y - 8.0)
		)
		var color := _entity_color(entity)
		var radius := 4.5 if bool(entity.get("is_local", false)) else 3.2
		draw_circle(point, radius, color)
		if bool(entity.get("ultra_rare", false)):
			draw_arc(point, radius + 2.5, 0.0, TAU, 18, Color("#ef8a38"), 1.5)


func _entity_color(entity: Dictionary) -> Color:
	if bool(entity.get("is_local", false)):
		return Color.WHITE
	match String(entity.get("kind", "")):
		"player", "hireling":
			return Color("#51d6df")
		"corpse":
			return Color("#d8d3c8")
		"anchor":
			return Color("#78f0d9")
		_:
			var con := "orange" if bool(entity.get("ultra_rare", false)) else String(
				entity.get("con_color", "yellow")
			)
			return CON_COLORS.get(con, CON_COLORS.yellow)


func _panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.025, 0.055, 0.06, 0.9)
	style.border_color = Color("#8a6d32")
	style.set_border_width_all(1)
	style.corner_radius_top_left = 105
	style.corner_radius_top_right = 105
	style.corner_radius_bottom_left = 105
	style.corner_radius_bottom_right = 105
	return style
