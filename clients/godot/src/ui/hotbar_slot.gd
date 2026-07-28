class_name HotbarSlot
extends PanelContainer

signal ability_assigned(slot_index: int, ability: Dictionary, source_slot: int)
signal ability_activated(slot_index: int, ability: Dictionary)
signal ability_clear_requested(slot_index: int)

const ABILITY_ICON_SCRIPT := preload("res://src/ui/ability_icon.gd")

var slot_index := -1
var _ability: Dictionary = {}
var _icon: AbilityIcon
var _key_label: Label
var _drop_highlighted := false


func _ready() -> void:
	_ensure_ui()
	_refresh()


func configure(index: int, definition: Dictionary = {}) -> void:
	slot_index = index
	_ability = definition.duplicate(true)
	_ensure_ui()
	_refresh()


func assign_ability(definition: Dictionary) -> void:
	_ability = definition.duplicate(true)
	_ensure_ui()
	_refresh()


func clear_ability() -> void:
	_ability.clear()
	_ensure_ui()
	_refresh()


func get_ability() -> Dictionary:
	return _ability.duplicate(true)


func has_ability() -> bool:
	return not _ability.is_empty()


func activate() -> void:
	if not _ability.is_empty():
		ability_activated.emit(slot_index, get_ability())


func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	if not data is Dictionary:
		if _drop_highlighted:
			_drop_highlighted = false
			_refresh_style()
		return false
	var payload := data as Dictionary
	var valid := (
		not payload.is_empty()
		and String(payload.get("type", "")) == AbilityIcon.DRAG_PAYLOAD_TYPE
		and payload.get("ability", {}) is Dictionary
		and not (payload.get("ability", {}) as Dictionary).is_empty()
	)
	if _drop_highlighted != valid:
		_drop_highlighted = valid
		_refresh_style()
	return valid


func _drop_data(_at_position: Vector2, data: Variant) -> void:
	_drop_highlighted = false
	var payload := data as Dictionary
	var dropped_ability := (payload.get("ability", {}) as Dictionary).duplicate(true)
	var source_slot := int(payload.get("source_slot", -1))
	assign_ability(dropped_ability)
	ability_assigned.emit(slot_index, get_ability(), source_slot)


func _notification(what: int) -> void:
	if what == NOTIFICATION_DRAG_END and _drop_highlighted:
		_drop_highlighted = false
		_refresh_style()


func _gui_input(event: InputEvent) -> void:
	var mouse_event := event as InputEventMouseButton
	if mouse_event == null or not mouse_event.pressed:
		return
	if mouse_event.button_index == MOUSE_BUTTON_RIGHT and not _ability.is_empty():
		ability_clear_requested.emit(slot_index)
		accept_event()


func _ensure_ui() -> void:
	if is_instance_valid(_icon):
		return

	custom_minimum_size = Vector2(66.0, 66.0)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var stack := Control.new()
	stack.custom_minimum_size = Vector2(62.0, 62.0)
	stack.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(stack)

	_icon = ABILITY_ICON_SCRIPT.new()
	_icon.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_icon.offset_left = 4.0
	_icon.offset_top = 4.0
	_icon.offset_right = -4.0
	_icon.offset_bottom = -4.0
	_icon.activated.connect(func(_definition: Dictionary) -> void: activate())
	stack.add_child(_icon)

	_key_label = Label.new()
	_key_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_key_label.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_key_label.offset_left = 6.0
	_key_label.offset_top = 4.0
	_key_label.offset_right = 24.0
	_key_label.offset_bottom = 22.0
	_key_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_key_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_key_label.add_theme_font_size_override("font_size", 12)
	_key_label.add_theme_color_override("font_color", Color("#fff0c5"))
	_key_label.add_theme_color_override("font_shadow_color", Color(0.0, 0.0, 0.0, 0.9))
	_key_label.add_theme_constant_override("shadow_offset_x", 1)
	_key_label.add_theme_constant_override("shadow_offset_y", 1)
	stack.add_child(_key_label)


func _refresh() -> void:
	if not is_instance_valid(_icon):
		return
	_key_label.text = _key_for_slot(slot_index)
	_icon.configure(_ability, true, true)
	_icon.set_drag_source_slot(slot_index)
	tooltip_text = _icon.tooltip_text
	_refresh_style()


func _refresh_style() -> void:
	if not is_inside_tree() and not is_instance_valid(_icon):
		return
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#0e1110")
	style.border_color = Color("#f2cf78") if _drop_highlighted else Color("#755c32")
	style.set_border_width_all(3 if _drop_highlighted else 1)
	style.corner_radius_top_left = 10
	style.corner_radius_top_right = 10
	style.corner_radius_bottom_left = 10
	style.corner_radius_bottom_right = 10
	style.content_margin_left = 2.0
	style.content_margin_right = 2.0
	style.content_margin_top = 2.0
	style.content_margin_bottom = 2.0
	add_theme_stylebox_override("panel", style)


func _key_for_slot(index: int) -> String:
	if index < 0 or index > 9:
		return ""
	return "0" if index == 9 else str(index + 1)
