class_name AbilityIcon
extends Control

signal activated(ability: Dictionary)
signal drag_started(ability: Dictionary, source_slot: int)

const DEFAULT_SIZE := Vector2(54.0, 54.0)
const DRAG_PAYLOAD_TYPE := "grimmorts_ability"

var _ability: Dictionary = {}
var _allow_drag := true
var _activate_on_single_click := false
var _source_slot := -1
var _hovered := false
var _pressed := false


func _ready() -> void:
	custom_minimum_size = DEFAULT_SIZE if custom_minimum_size == Vector2.ZERO else custom_minimum_size
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	mouse_entered.connect(_set_hovered.bind(true))
	mouse_exited.connect(_set_hovered.bind(false))
	resized.connect(queue_redraw)
	queue_redraw()


func configure(
	definition: Dictionary,
	allow_drag: bool = true,
	activate_on_single_click: bool = false
) -> void:
	_ability = definition.duplicate(true)
	_allow_drag = allow_drag
	_activate_on_single_click = activate_on_single_click
	tooltip_text = _build_tooltip(_ability)
	mouse_filter = Control.MOUSE_FILTER_STOP if not _ability.is_empty() else Control.MOUSE_FILTER_IGNORE
	queue_redraw()


func set_drag_source_slot(slot_index: int) -> void:
	_source_slot = slot_index


func get_ability() -> Dictionary:
	return _ability.duplicate(true)


func is_configured() -> bool:
	return not _ability.is_empty()


func activate() -> void:
	if not _ability.is_empty():
		activated.emit(get_ability())


func _make_custom_tooltip(_for_text: String) -> Object:
	if _ability.is_empty():
		return null

	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(330.0, 0.0)
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#091314")
	style.border_color = Color("#b68a43")
	style.set_border_width_all(2)
	style.corner_radius_top_left = 9
	style.corner_radius_top_right = 9
	style.corner_radius_bottom_left = 9
	style.corner_radius_bottom_right = 9
	style.content_margin_left = 14.0
	style.content_margin_right = 14.0
	style.content_margin_top = 12.0
	style.content_margin_bottom = 12.0
	style.shadow_color = Color(0.0, 0.0, 0.0, 0.65)
	style.shadow_size = 12
	style.shadow_offset = Vector2(0.0, 5.0)
	card.add_theme_stylebox_override("panel", style)

	var stack := VBoxContainer.new()
	stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stack.add_theme_constant_override("separation", 6)
	card.add_child(stack)

	var name := Label.new()
	name.text = String(_ability.get("name", "Unknown ability"))
	name.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name.add_theme_font_size_override("font_size", 18)
	name.add_theme_color_override("font_color", Color("#f4d38b"))
	stack.add_child(name)

	var description := String(_ability.get("description", "")).strip_edges()
	if not description.is_empty():
		var description_label := Label.new()
		description_label.text = description
		description_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		description_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		description_label.add_theme_font_size_override("font_size", 13)
		description_label.add_theme_color_override("font_color", Color("#cbd6d2"))
		stack.add_child(description_label)

	var effect := String(_ability.get("effect", "unknown")).replace("_", " ").capitalize()
	var targeting := String(_ability.get("targeting", "unknown")).capitalize()
	var classification := Label.new()
	classification.text = "%s  ·  %s" % [effect, targeting]
	classification.mouse_filter = Control.MOUSE_FILTER_IGNORE
	classification.add_theme_font_size_override("font_size", 12)
	classification.add_theme_color_override("font_color", Color("#82c9bd"))
	stack.add_child(classification)

	var rule := HSeparator.new()
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rule.add_theme_color_override("separator", Color("#725b32"))
	stack.add_child(rule)

	var metrics := Label.new()
	metrics.mouse_filter = Control.MOUSE_FILTER_IGNORE
	metrics.text = (
		"Power  %d     Range  %s\nResource  %d     Cooldown  %.1f sec"
		% [
			int(_ability.get("power", 0)),
			_number_text(_ability.get("range", 0)),
			int(_ability.get("resource_cost", 0)),
			float(_ability.get("cooldown_ticks", 0)) / 20.0,
		]
	)
	if _ability.has("radius"):
		metrics.text += "\nRadius  %s" % _number_text(_ability.get("radius", 0))
	metrics.add_theme_font_size_override("font_size", 13)
	metrics.add_theme_color_override("font_color", Color("#aebdb9"))
	stack.add_child(metrics)
	return card


func _gui_input(event: InputEvent) -> void:
	var mouse_event := event as InputEventMouseButton
	if mouse_event == null or mouse_event.button_index != MOUSE_BUTTON_LEFT:
		return

	_pressed = mouse_event.pressed
	queue_redraw()
	if mouse_event.pressed and mouse_event.double_click and not _activate_on_single_click:
		activate()
		accept_event()
	elif not mouse_event.pressed and _activate_on_single_click:
		activate()
		accept_event()


func _get_drag_data(_at_position: Vector2) -> Variant:
	if not _allow_drag or _ability.is_empty():
		return null

	var preview := AbilityIcon.new()
	preview.custom_minimum_size = Vector2(48.0, 48.0)
	preview.size = Vector2(48.0, 48.0)
	preview.configure(_ability, false)
	preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_drag_preview(preview)
	drag_started.emit(get_ability(), _source_slot)
	return {
		"type": DRAG_PAYLOAD_TYPE,
		"ability": get_ability(),
		"source_slot": _source_slot,
	}


func _draw() -> void:
	var bounds := Rect2(Vector2.ZERO, size)
	if bounds.size.x <= 0.0 or bounds.size.y <= 0.0:
		return

	var effect := String(_ability.get("effect", "unbound"))
	var colors := _effect_colors(effect)
	var frame := StyleBoxFlat.new()
	frame.bg_color = colors[0]
	frame.border_color = colors[2] if _hovered else colors[1]
	frame.set_border_width_all(2 if _hovered else 1)
	frame.corner_radius_top_left = 9
	frame.corner_radius_top_right = 9
	frame.corner_radius_bottom_left = 9
	frame.corner_radius_bottom_right = 9
	draw_style_box(frame, bounds.grow(-1.0))

	if _ability.is_empty():
		_draw_empty(bounds)
		return

	var center := bounds.get_center()
	var radius := minf(bounds.size.x, bounds.size.y) * 0.31
	draw_circle(center, radius * 1.18, Color(colors[1], 0.13))
	_draw_pictogram(center, radius, effect, colors[2])

	var rune_index := _stable_rune_index(String(_ability.get("id", effect)))
	var rune_angle := TAU * float(rune_index) / 8.0
	var rune_center := center + Vector2.from_angle(rune_angle) * radius * 1.22
	draw_circle(rune_center, maxf(2.0, radius * 0.11), colors[2])

	if _pressed:
		draw_rect(bounds.grow(-3.0), Color(0.02, 0.02, 0.02, 0.28), true)


func _draw_pictogram(center: Vector2, radius: float, effect: String, color: Color) -> void:
	if effect.contains("heal") or effect == "resurrect":
		var arm := radius * 0.28
		draw_rect(
			Rect2(center - Vector2(arm, radius * 0.72), Vector2(arm * 2.0, radius * 1.44)),
			color,
			true
		)
		draw_rect(
			Rect2(center - Vector2(radius * 0.72, arm), Vector2(radius * 1.44, arm * 2.0)),
			color,
			true
		)
		if effect == "resurrect":
			draw_arc(center, radius * 0.94, PI * 1.08, PI * 1.92, 20, color, 2.0, true)
	elif effect in ["guard", "fortify", "taunt"]:
		var shield := PackedVector2Array([
			center + Vector2(-radius * 0.72, -radius * 0.56),
			center + Vector2(radius * 0.72, -radius * 0.56),
			center + Vector2(radius * 0.58, radius * 0.30),
			center + Vector2(0.0, radius * 0.88),
			center + Vector2(-radius * 0.58, radius * 0.30),
		])
		draw_colored_polygon(shield, Color(color, 0.82))
		draw_polyline(shield, color.lightened(0.25), 2.0, true)
		if effect == "taunt":
			draw_arc(center, radius * 1.02, 0.0, TAU, 24, color, 2.0, true)
	elif effect in ["mez", "lull", "evade", "reveal"]:
		draw_arc(center, radius * 0.72, -PI * 0.55, PI * 1.18, 24, color, 3.0, true)
		draw_arc(
			center + Vector2(radius * 0.18, -radius * 0.08),
			radius * 0.38,
			PI * 0.34,
			PI * 1.58,
			18,
			color.lightened(0.22),
			2.0,
			true
		)
		draw_circle(center + Vector2(radius * 0.42, -radius * 0.48), radius * 0.12, color)
	elif effect == "group_port":
		draw_arc(center, radius * 0.78, 0.0, TAU, 28, color, 3.0, true)
		draw_arc(center, radius * 0.42, 0.0, TAU, 24, color.lightened(0.25), 2.0, true)
		draw_line(
			center + Vector2(-radius * 0.96, radius * 0.18),
			center + Vector2(radius * 0.96, -radius * 0.18),
			color,
			2.0,
			true
		)
	elif effect == "restore_resource" or effect == "cleanse":
		var points := PackedVector2Array()
		for point_index in 8:
			var point_radius := radius * (0.88 if point_index % 2 == 0 else 0.36)
			points.append(
				center + Vector2.from_angle(-PI * 0.5 + point_index * TAU / 8.0) * point_radius
			)
		draw_colored_polygon(points, Color(color, 0.86))
		draw_polyline(points, color.lightened(0.25), 2.0, true)
	elif effect.contains("root"):
		draw_line(
			center + Vector2(0.0, -radius * 0.82),
			center + Vector2(0.0, radius * 0.78),
			color,
			3.0,
			true
		)
		for direction in [-1.0, 1.0]:
			draw_arc(
				center + Vector2(direction * radius * 0.30, radius * 0.12),
				radius * 0.42,
				PI * (0.08 if direction < 0.0 else 0.58),
				PI * (1.16 if direction < 0.0 else 1.66),
				16,
				color,
				2.0,
				true
			)
			draw_line(
				center + Vector2(0.0, radius * 0.72),
				center + Vector2(direction * radius * 0.55, radius * 0.92),
				color,
				2.0,
				true
			)
	else:
		var bolt := PackedVector2Array([
			center + Vector2(radius * 0.10, -radius * 0.94),
			center + Vector2(-radius * 0.58, radius * 0.05),
			center + Vector2(-radius * 0.08, -radius * 0.02),
			center + Vector2(-radius * 0.28, radius * 0.92),
			center + Vector2(radius * 0.64, -radius * 0.20),
			center + Vector2(radius * 0.12, -radius * 0.10),
		])
		draw_colored_polygon(bolt, color)


func _draw_empty(bounds: Rect2) -> void:
	var center := bounds.get_center()
	var arm := minf(bounds.size.x, bounds.size.y) * 0.14
	var color := Color(0.66, 0.58, 0.43, 0.42)
	draw_line(center - Vector2(arm, 0.0), center + Vector2(arm, 0.0), color, 2.0, true)
	draw_line(center - Vector2(0.0, arm), center + Vector2(0.0, arm), color, 2.0, true)


func _effect_colors(effect: String) -> Array[Color]:
	if effect.contains("heal") or effect in ["resurrect", "cleanse"]:
		return [Color("#132b25"), Color("#3f9872"), Color("#91e6b4")]
	if effect in ["guard", "fortify", "taunt"]:
		return [Color("#18283a"), Color("#4f83a5"), Color("#9ed3e3")]
	if effect in ["mez", "lull", "restore_resource", "evade"]:
		return [Color("#271c38"), Color("#8162aa"), Color("#d2aff5")]
	if effect == "group_port":
		return [Color("#102f35"), Color("#3c9ca9"), Color("#8de6dc")]
	if effect.contains("root") or effect == "reveal":
		return [Color("#1c2c1a"), Color("#638e49"), Color("#b6d86d")]
	if effect == "unbound":
		return [Color("#171816"), Color("#49453c"), Color("#766d5d")]
	return [Color("#351b16"), Color("#a35435"), Color("#ffc069")]


func _build_tooltip(definition: Dictionary) -> String:
	if definition.is_empty():
		return "Unbound hotbar slot"

	var name := String(definition.get("name", "Unknown ability"))
	var effect := String(definition.get("effect", "unknown")).replace("_", " ").capitalize()
	var targeting := String(definition.get("targeting", "unknown")).capitalize()
	var details: Array[String] = [
		name,
		"%s · %s" % [effect, targeting],
		"Power: %d" % int(definition.get("power", 0)),
		"Range: %s" % _number_text(definition.get("range", 0)),
		"Resource cost: %d" % int(definition.get("resource_cost", 0)),
		"Cooldown: %.1f sec" % (float(definition.get("cooldown_ticks", 0)) / 20.0),
	]
	if definition.has("radius"):
		details.append("Radius: %s" % _number_text(definition.get("radius", 0)))
	var description := String(definition.get("description", "")).strip_edges()
	if not description.is_empty():
		details.insert(1, description)
	return "\n".join(details)


func _number_text(value: Variant) -> String:
	var number := float(value)
	return str(int(number)) if is_equal_approx(number, float(int(number))) else "%.1f" % number


func _stable_rune_index(identifier: String) -> int:
	var value := 0
	for character_index in identifier.length():
		value = (value * 31 + identifier.unicode_at(character_index)) % 997
	return value % 8


func _set_hovered(hovered: bool) -> void:
	_hovered = hovered
	queue_redraw()
