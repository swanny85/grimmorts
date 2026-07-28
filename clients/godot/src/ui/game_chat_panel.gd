class_name GameChatPanel
extends PanelContainer

signal local_command(command: String)
signal message_submitted(text: String)

const MAX_VISIBLE_LINES := 300

var _history: RichTextLabel
var _entry: LineEdit
var _input_hint: Label
var _line_count := 0


func _ready() -> void:
	custom_minimum_size = Vector2(470.0, 238.0)
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", _panel_style())

	var content := VBoxContainer.new()
	content.add_theme_constant_override("separation", 7)
	add_child(content)

	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 8)
	content.add_child(header)

	var channel_marker := Label.new()
	channel_marker.text = "◆"
	channel_marker.modulate = Color("#d5aa53")
	channel_marker.add_theme_font_size_override("font_size", 11)
	header.add_child(channel_marker)

	var title := Label.new()
	title.text = "REALM CHAT"
	title.modulate = Color("#e8d7aa")
	title.add_theme_font_size_override("font_size", 12)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)

	_input_hint = Label.new()
	_input_hint.text = "ENTER TO CHAT"
	_input_hint.modulate = Color("#83999b")
	_input_hint.add_theme_font_size_override("font_size", 10)
	header.add_child(_input_hint)

	var rule := HSeparator.new()
	rule.modulate = Color(0.58, 0.43, 0.22, 0.42)
	content.add_child(rule)

	_history = RichTextLabel.new()
	_history.bbcode_enabled = false
	_history.fit_content = false
	_history.scroll_active = true
	_history.scroll_following = true
	_history.selection_enabled = true
	_history.context_menu_enabled = true
	_history.focus_mode = Control.FOCUS_CLICK
	_history.mouse_filter = Control.MOUSE_FILTER_STOP
	_history.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_history.custom_minimum_size.y = 142.0
	_history.add_theme_font_size_override("normal_font_size", 13)
	_history.add_theme_color_override("default_color", Color("#c5d1ce"))
	_history.add_theme_constant_override("line_separation", 3)
	content.add_child(_history)

	_entry = LineEdit.new()
	_entry.placeholder_text = "Say something, or enter a /command…"
	_entry.clear_button_enabled = true
	_entry.focus_mode = Control.FOCUS_ALL
	_entry.add_theme_font_size_override("font_size", 14)
	_entry.add_theme_color_override("font_color", Color("#edf4ef"))
	_entry.add_theme_color_override("font_placeholder_color", Color("#718283"))
	_entry.add_theme_color_override("caret_color", Color("#e7bf62"))
	_entry.add_theme_stylebox_override("normal", _entry_style(Color("#334548")))
	_entry.add_theme_stylebox_override("focus", _entry_style(Color("#b78a3d")))
	_entry.text_submitted.connect(_on_text_submitted)
	_entry.gui_input.connect(_on_entry_gui_input)
	_entry.focus_entered.connect(_on_entry_focus_entered)
	_entry.focus_exited.connect(_on_entry_focus_exited)
	content.add_child(_entry)

	append_system("Press Enter to chat. Use /book for your abilities or /help for commands.")


func focus_input(prefix: String = "") -> void:
	if not is_instance_valid(_entry):
		return
	_entry.text = prefix
	_entry.caret_column = _entry.text.length()
	_entry.grab_focus()
	get_viewport().set_input_as_handled()


func append_system(text: String) -> void:
	if not is_instance_valid(_history):
		return
	_prepare_history_line()
	_push_timestamp()
	_history.push_color(Color("#ddb96a"))
	_history.add_text("System")
	_history.pop()
	_history.push_color(Color("#94a7a4"))
	_history.add_text("  %s" % text)
	_history.pop()
	_finish_history_line()


func append_message(author: String, text: String) -> void:
	if not is_instance_valid(_history):
		return
	_prepare_history_line()
	_push_timestamp()
	_history.push_color(Color("#76c8bd"))
	_history.add_text(author)
	_history.pop()
	_history.push_color(Color("#d3ddda"))
	_history.add_text("  %s" % text)
	_history.pop()
	_finish_history_line()


func has_input_focus() -> bool:
	return is_instance_valid(_entry) and _entry.has_focus()


func _unhandled_key_input(event: InputEvent) -> void:
	var key_event := event as InputEventKey
	if key_event == null or not key_event.pressed or key_event.echo:
		return

	if has_input_focus():
		get_viewport().set_input_as_handled()
		return

	if key_event.keycode == KEY_ENTER or key_event.keycode == KEY_KP_ENTER:
		focus_input()
	elif key_event.unicode == 47:
		focus_input("/")


func _on_text_submitted(raw_text: String) -> void:
	var text := raw_text.strip_edges()
	_entry.clear()
	_entry.release_focus()
	get_viewport().set_input_as_handled()

	if text.is_empty():
		return
	if text.begins_with("/"):
		local_command.emit(text)
	else:
		message_submitted.emit(text)


func _on_entry_gui_input(event: InputEvent) -> void:
	var key_event := event as InputEventKey
	if key_event == null:
		return

	# A focused LineEdit owns every keyboard event. Marking the viewport handled
	# prevents gameplay's unhandled hotkeys from seeing letters typed into chat.
	get_viewport().set_input_as_handled()
	if key_event.pressed and not key_event.echo and key_event.keycode == KEY_ESCAPE:
		_entry.clear()
		_entry.release_focus()
		_entry.accept_event()


func _on_entry_focus_entered() -> void:
	_input_hint.text = "ESC TO CANCEL"
	_input_hint.modulate = Color("#d8b661")


func _on_entry_focus_exited() -> void:
	_input_hint.text = "ENTER TO CHAT"
	_input_hint.modulate = Color("#83999b")


func _prepare_history_line() -> void:
	if _line_count >= MAX_VISIBLE_LINES:
		_history.clear()
		_line_count = 0


func _push_timestamp() -> void:
	var timestamp := Time.get_time_string_from_system().substr(0, 5)
	_history.push_color(Color("#667c7c"))
	_history.add_text("%s  " % timestamp)
	_history.pop()


func _finish_history_line() -> void:
	_history.newline()
	_line_count += 1


func _panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.025, 0.047, 0.051, 0.88)
	style.border_color = Color(0.49, 0.38, 0.21, 0.78)
	style.set_border_width_all(1)
	style.corner_radius_top_left = 10
	style.corner_radius_top_right = 10
	style.corner_radius_bottom_left = 10
	style.corner_radius_bottom_right = 10
	style.content_margin_left = 14.0
	style.content_margin_right = 14.0
	style.content_margin_top = 11.0
	style.content_margin_bottom = 12.0
	style.shadow_color = Color(0.0, 0.0, 0.0, 0.42)
	style.shadow_size = 10
	style.shadow_offset = Vector2(0.0, 4.0)
	return style


func _entry_style(border_color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.018, 0.032, 0.034, 0.96)
	style.border_color = border_color
	style.set_border_width_all(1)
	style.corner_radius_top_left = 6
	style.corner_radius_top_right = 6
	style.corner_radius_bottom_left = 6
	style.corner_radius_bottom_right = 6
	style.content_margin_left = 11.0
	style.content_margin_right = 11.0
	style.content_margin_top = 8.0
	style.content_margin_bottom = 8.0
	return style
