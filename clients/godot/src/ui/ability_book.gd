class_name AbilityBook
extends Control

signal ability_activated(ability: Dictionary)
signal book_opened
signal book_closed
signal page_changed(left_page: int, right_page: int)

const ABILITY_ICON_SCRIPT := preload("res://src/ui/ability_icon.gd")
const ABILITIES_PER_PAGE := 12
const ABILITIES_PER_SPREAD := ABILITIES_PER_PAGE * 2

@export var handles_book_shortcut := true

var _abilities: Array = []
var _spread_index := 0
var _book_panel: PanelContainer
var _left_grid: GridContainer
var _right_grid: GridContainer
var _left_page_number: Label
var _right_page_number: Label
var _spread_label: Label
var _previous_button: Button
var _next_button: Button
var _empty_label: Label


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build_book()
	_refresh_pages()
	hide()


func configure(abilities: Array) -> void:
	_abilities.clear()
	for ability_value in abilities:
		if ability_value is Dictionary:
			_abilities.append((ability_value as Dictionary).duplicate(true))
	_spread_index = 0
	if is_instance_valid(_left_grid):
		_refresh_pages()


func toggle() -> void:
	set_open(not visible)


func set_open(open: bool) -> void:
	if open == visible:
		return
	if open:
		show()
		move_to_front()
		book_opened.emit()
	else:
		hide()
		book_closed.emit()


func next_spread() -> void:
	var last_index := maxi(_spread_count() - 1, 0)
	var next_index := mini(_spread_index + 1, last_index)
	if next_index != _spread_index:
		_spread_index = next_index
		_refresh_pages()


func previous_spread() -> void:
	var next_index := maxi(_spread_index - 1, 0)
	if next_index != _spread_index:
		_spread_index = next_index
		_refresh_pages()


func get_current_spread() -> int:
	return _spread_index


func get_abilities() -> Array:
	return _abilities.duplicate(true)


func _unhandled_key_input(event: InputEvent) -> void:
	var key_event := event as InputEventKey
	if key_event == null or not key_event.pressed or key_event.echo:
		return
	if handles_book_shortcut and key_event.keycode == KEY_B and not (
		key_event.alt_pressed or key_event.ctrl_pressed or key_event.meta_pressed
	):
		toggle()
		get_viewport().set_input_as_handled()
	elif visible and key_event.keycode == KEY_ESCAPE:
		set_open(false)
		get_viewport().set_input_as_handled()


func _gui_input(event: InputEvent) -> void:
	var mouse_event := event as InputEventMouseButton
	if (
		mouse_event != null
		and mouse_event.pressed
		and mouse_event.button_index == MOUSE_BUTTON_LEFT
		and is_instance_valid(_book_panel)
		and not _book_panel.get_global_rect().has_point(mouse_event.global_position)
	):
		set_open(false)
		accept_event()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.01, 0.015, 0.014, 0.72), true)


func _build_book() -> void:
	if is_instance_valid(_book_panel):
		return

	_book_panel = PanelContainer.new()
	_book_panel.set_anchors_preset(Control.PRESET_CENTER)
	_book_panel.offset_left = -490.0
	_book_panel.offset_top = -330.0
	_book_panel.offset_right = 490.0
	_book_panel.offset_bottom = 330.0
	_book_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_book_panel.add_theme_stylebox_override("panel", _leather_style())
	add_child(_book_panel)

	var book_layout := VBoxContainer.new()
	book_layout.add_theme_constant_override("separation", 10)
	_book_panel.add_child(book_layout)

	var header := HBoxContainer.new()
	book_layout.add_child(header)
	var title_stack := VBoxContainer.new()
	title_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_stack)
	var title := Label.new()
	title.text = "THE ABILITY GRIMOIRE"
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color("#f1d59a"))
	title_stack.add_child(title)
	var subtitle := Label.new()
	subtitle.text = "Drag a sigil to keys 1–0 · Hover to study · Double-click to invoke"
	subtitle.add_theme_font_size_override("font_size", 13)
	subtitle.add_theme_color_override("font_color", Color("#c4a970"))
	title_stack.add_child(subtitle)
	var close_button := Button.new()
	close_button.text = "×"
	close_button.tooltip_text = "Close ability book (B)"
	close_button.custom_minimum_size = Vector2(42.0, 42.0)
	close_button.add_theme_font_size_override("font_size", 22)
	close_button.pressed.connect(set_open.bind(false))
	header.add_child(close_button)

	var spread := HBoxContainer.new()
	spread.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spread.add_theme_constant_override("separation", 0)
	book_layout.add_child(spread)

	var left_page := _create_page(true)
	left_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spread.add_child(left_page)

	var spine := ColorRect.new()
	spine.custom_minimum_size.x = 20.0
	spine.color = Color("#5f351e")
	spine.mouse_filter = Control.MOUSE_FILTER_IGNORE
	spread.add_child(spine)

	var right_page := _create_page(false)
	right_page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spread.add_child(right_page)

	var navigation := HBoxContainer.new()
	navigation.alignment = BoxContainer.ALIGNMENT_CENTER
	navigation.add_theme_constant_override("separation", 18)
	book_layout.add_child(navigation)
	_previous_button = Button.new()
	_previous_button.text = "‹ Previous"
	_previous_button.custom_minimum_size = Vector2(130.0, 38.0)
	_previous_button.pressed.connect(previous_spread)
	navigation.add_child(_previous_button)
	_spread_label = Label.new()
	_spread_label.custom_minimum_size.x = 160.0
	_spread_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_spread_label.add_theme_color_override("font_color", Color("#efd394"))
	navigation.add_child(_spread_label)
	_next_button = Button.new()
	_next_button.text = "Next ›"
	_next_button.custom_minimum_size = Vector2(130.0, 38.0)
	_next_button.pressed.connect(next_spread)
	navigation.add_child(_next_button)

	_empty_label = Label.new()
	_empty_label.text = "This grimoire has no inscribed abilities."
	_empty_label.set_anchors_preset(Control.PRESET_CENTER)
	_empty_label.offset_left = -220.0
	_empty_label.offset_top = -18.0
	_empty_label.offset_right = 220.0
	_empty_label.offset_bottom = 18.0
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.add_theme_font_size_override("font_size", 18)
	_empty_label.add_theme_color_override("font_color", Color("#765f3f"))
	_empty_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_book_panel.add_child(_empty_label)


func _create_page(left_page: bool) -> PanelContainer:
	var page := PanelContainer.new()
	page.add_theme_stylebox_override("panel", _page_style(left_page))
	var page_layout := VBoxContainer.new()
	page_layout.add_theme_constant_override("separation", 10)
	page.add_child(page_layout)

	var heading := Label.new()
	heading.text = "KNOWN SIGILS"
	heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	heading.add_theme_font_size_override("font_size", 16)
	heading.add_theme_color_override("font_color", Color("#5c4029"))
	page_layout.add_child(heading)

	var ornament := HSeparator.new()
	ornament.add_theme_color_override("separator", Color("#a27b45"))
	page_layout.add_child(ornament)

	var grid := GridContainer.new()
	grid.columns = 4
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 18)
	grid.add_theme_constant_override("v_separation", 16)
	page_layout.add_child(grid)
	if left_page:
		_left_grid = grid
	else:
		_right_grid = grid

	var page_number := Label.new()
	page_number.horizontal_alignment = (
		HORIZONTAL_ALIGNMENT_LEFT if left_page else HORIZONTAL_ALIGNMENT_RIGHT
	)
	page_number.add_theme_font_size_override("font_size", 13)
	page_number.add_theme_color_override("font_color", Color("#7f6545"))
	page_layout.add_child(page_number)
	if left_page:
		_left_page_number = page_number
	else:
		_right_page_number = page_number
	return page


func _refresh_pages() -> void:
	if not is_instance_valid(_left_grid):
		return
	_clear_grid(_left_grid)
	_clear_grid(_right_grid)

	var start := _spread_index * ABILITIES_PER_SPREAD
	for page_offset in 2:
		var grid := _left_grid if page_offset == 0 else _right_grid
		var page_start := start + page_offset * ABILITIES_PER_PAGE
		for slot_offset in ABILITIES_PER_PAGE:
			var ability_index := page_start + slot_offset
			if ability_index >= _abilities.size():
				break
			var icon := ABILITY_ICON_SCRIPT.new()
			icon.custom_minimum_size = Vector2(74.0, 74.0)
			icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
			icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			icon.configure(_abilities[ability_index] as Dictionary, true, false)
			icon.activated.connect(_emit_ability)
			grid.add_child(icon)

	var spread_count := _spread_count()
	_previous_button.disabled = _spread_index <= 0
	_next_button.disabled = _spread_index >= spread_count - 1
	_left_page_number.text = str(_spread_index * 2 + 1)
	_right_page_number.text = str(_spread_index * 2 + 2)
	_spread_label.text = "Pages %d–%d of %d" % [
		_spread_index * 2 + 1,
		_spread_index * 2 + 2,
		maxi(spread_count * 2, 2),
	]
	_empty_label.visible = _abilities.is_empty()
	page_changed.emit(_spread_index * 2 + 1, _spread_index * 2 + 2)


func _clear_grid(grid: GridContainer) -> void:
	for child in grid.get_children():
		grid.remove_child(child)
		child.queue_free()


func _spread_count() -> int:
	return maxi(ceili(float(_abilities.size()) / float(ABILITIES_PER_SPREAD)), 1)


func _emit_ability(ability: Dictionary) -> void:
	ability_activated.emit(ability.duplicate(true))


func _leather_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#4e2c1c")
	style.border_color = Color("#9b7440")
	style.set_border_width_all(5)
	style.corner_radius_top_left = 18
	style.corner_radius_top_right = 18
	style.corner_radius_bottom_left = 18
	style.corner_radius_bottom_right = 18
	style.shadow_color = Color(0.0, 0.0, 0.0, 0.65)
	style.shadow_size = 18
	style.content_margin_left = 24.0
	style.content_margin_right = 24.0
	style.content_margin_top = 18.0
	style.content_margin_bottom = 18.0
	return style


func _page_style(left_page: bool) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#e8d5a6")
	style.border_color = Color("#b48d54")
	style.set_border_width_all(2)
	style.corner_radius_top_left = 12 if left_page else 2
	style.corner_radius_top_right = 2 if left_page else 12
	style.corner_radius_bottom_left = 12 if left_page else 2
	style.corner_radius_bottom_right = 2 if left_page else 12
	style.content_margin_left = 24.0
	style.content_margin_right = 24.0
	style.content_margin_top = 18.0
	style.content_margin_bottom = 12.0
	return style
