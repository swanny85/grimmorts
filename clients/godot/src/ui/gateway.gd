class_name Gateway
extends CanvasLayer

signal login_requested(email: String, password: String)
signal create_character_requested(character_name: String, class_key: String)
signal enter_character_requested(character_id: String)

var _content: VBoxContainer
var _status: Label
var _action_buttons: Array[BaseButton] = []
var _busy := false
var _realm_url := ""


func _ready() -> void:
	var backdrop := ColorRect.new()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.color = Color("#07100f")
	add_child(backdrop)

	var glow := ColorRect.new()
	glow.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	glow.color = Color(0.08, 0.14, 0.16, 0.72)
	backdrop.add_child(glow)

	var card := PanelContainer.new()
	card.set_anchors_preset(Control.PRESET_CENTER)
	card.offset_left = -430.0
	card.offset_top = -340.0
	card.offset_right = 430.0
	card.offset_bottom = 340.0
	var card_style := StyleBoxFlat.new()
	card_style.bg_color = Color("#101c21")
	card_style.border_color = Color("#8a6d32")
	card_style.set_border_width_all(1)
	card_style.corner_radius_top_left = 22
	card_style.corner_radius_top_right = 22
	card_style.corner_radius_bottom_left = 22
	card_style.corner_radius_bottom_right = 22
	card_style.content_margin_left = 42.0
	card_style.content_margin_right = 42.0
	card_style.content_margin_top = 34.0
	card_style.content_margin_bottom = 34.0
	card.add_theme_stylebox_override("panel", card_style)
	backdrop.add_child(card)

	_content = VBoxContainer.new()
	_content.add_theme_constant_override("separation", 14)
	card.add_child(_content)


func show_login(realm_url: String) -> void:
	_realm_url = realm_url
	_clear_content()
	_add_brand_header("Enter Grimmorts", "Your account and characters remain on the Phoenix realm.")

	var email := LineEdit.new()
	email.name = "Email"
	email.placeholder_text = "Email address"
	email.custom_minimum_size.y = 48.0
	_content.add_child(email)

	var password := LineEdit.new()
	password.name = "Password"
	password.placeholder_text = "Password"
	password.secret = true
	password.custom_minimum_size.y = 48.0
	_content.add_child(password)

	var login := _primary_button("Log in")
	login.pressed.connect(func() -> void:
		_status.text = "Authenticating…"
		login_requested.emit(email.text, password.text)
	)
	password.text_submitted.connect(func(_text: String) -> void: login.pressed.emit())
	_content.add_child(login)

	_status = _status_label()
	_status.text = "Local realm · %s" % _realm_url
	_content.add_child(_status)

	var account_hint := Label.new()
	account_hint.text = (
		"Account creation and passwordless email login remain available on the web "
		+ "during the native-client transition."
	)
	account_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	account_hint.modulate = Color("#8fa4ad")
	account_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_content.add_child(account_hint)
	email.grab_focus()


func show_roster(payload: Dictionary) -> void:
	_clear_content()
	var account: Dictionary = payload.get("account", {})
	var characters: Array = payload.get("characters", [])
	var classes: Array = payload.get("classes", [])
	var selected_value: Variant = payload.get("selected_character_id", null)
	var selected_id := "" if selected_value == null else String(selected_value)
	_add_brand_header(
		"Choose your hero",
		"%s · %d / 8 character slots" % [
			String(account.get("email", "Realm account")),
			characters.size(),
		]
	)

	var roster_scroll := ScrollContainer.new()
	roster_scroll.custom_minimum_size.y = 270.0
	var roster := VBoxContainer.new()
	roster.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	roster.add_theme_constant_override("separation", 8)
	roster_scroll.add_child(roster)
	_content.add_child(roster_scroll)

	if characters.is_empty():
		var empty := Label.new()
		empty.text = "No heroes yet. Create your first character below."
		empty.modulate = Color("#a9bbc0")
		roster.add_child(empty)

	for character_value in characters:
		if not character_value is Dictionary:
			continue
		var character := character_value as Dictionary
		var row := PanelContainer.new()
		row.add_theme_stylebox_override("panel", _row_style(
			String(character.get("id", "")) == selected_id
		))
		var horizontal := HBoxContainer.new()
		horizontal.add_theme_constant_override("separation", 14)
		row.add_child(horizontal)

		var portrait := Label.new()
		portrait.text = String(character.get("name", "?")).left(1).to_upper()
		portrait.custom_minimum_size = Vector2(44, 44)
		portrait.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		portrait.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		portrait.add_theme_font_size_override("font_size", 22)
		portrait.modulate = Color("#f5c85b")
		horizontal.add_child(portrait)

		var identity := VBoxContainer.new()
		identity.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var name_label := Label.new()
		name_label.text = String(character.get("name", "Unknown"))
		name_label.add_theme_font_size_override("font_size", 19)
		identity.add_child(name_label)
		var detail := Label.new()
		detail.text = "Level %d %s · Slot %d" % [
			int(character.get("level", 1)),
			_title_case(String(character.get("class_key", "unknown"))),
			int(character.get("slot", 0)),
		]
		detail.modulate = Color("#8fa4ad")
		identity.add_child(detail)
		horizontal.add_child(identity)

		var enter := _primary_button(
			"Enter realm" if String(character.get("id", "")) == selected_id else "Select & enter"
		)
		enter.custom_minimum_size.x = 150.0
		enter.pressed.connect(_emit_enter.bind(String(character.get("id", ""))))
		horizontal.add_child(enter)
		roster.add_child(row)

	if characters.size() < 8:
		_add_creation_form(classes)

	_status = _status_label()
	_status.text = "Select a hero to request a fresh one-hour gameplay session."
	_content.add_child(_status)


func set_busy(busy: bool) -> void:
	_busy = busy
	for button in _action_buttons:
		if is_instance_valid(button):
			button.disabled = busy


func show_error(message: String) -> void:
	if is_instance_valid(_status):
		_status.text = message
		_status.modulate = Color("#f08c7f")


func _add_creation_form(classes: Array) -> void:
	var separator := HSeparator.new()
	_content.add_child(separator)
	var heading := Label.new()
	heading.text = "Create a new hero"
	heading.add_theme_font_size_override("font_size", 18)
	_content.add_child(heading)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	_content.add_child(row)
	var character_name := LineEdit.new()
	character_name.placeholder_text = "Character name"
	character_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	character_name.custom_minimum_size.y = 44.0
	row.add_child(character_name)

	var class_select := OptionButton.new()
	class_select.custom_minimum_size = Vector2(180, 44)
	for class_value in classes:
		if not class_value is Dictionary:
			continue
		var definition := class_value as Dictionary
		class_select.add_item(String(definition.get("name", definition.get("id", "Class"))))
		class_select.set_item_metadata(
			class_select.item_count - 1,
			String(definition.get("id", "vanguard"))
		)
	row.add_child(class_select)

	var create := _secondary_button("Create")
	create.custom_minimum_size = Vector2(110, 44)
	create.pressed.connect(func() -> void:
		if character_name.text.strip_edges().is_empty() or class_select.item_count == 0:
			show_error("Enter a character name and choose a class.")
			return
		_status.text = "Creating hero…"
		create_character_requested.emit(
			character_name.text,
			String(class_select.get_item_metadata(class_select.selected))
		)
	)
	row.add_child(create)


func _add_brand_header(title: String, subtitle: String) -> void:
	var kicker := Label.new()
	kicker.text = "G R I M M O R T S"
	kicker.modulate = Color("#f5c85b")
	kicker.add_theme_font_size_override("font_size", 14)
	kicker.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_content.add_child(kicker)
	var heading := Label.new()
	heading.text = title
	heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	heading.add_theme_font_size_override("font_size", 34)
	_content.add_child(heading)
	var description := Label.new()
	description.text = subtitle
	description.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	description.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	description.modulate = Color("#a9bbc0")
	_content.add_child(description)


func _emit_enter(character_id: String) -> void:
	if _busy:
		return
	_status.text = "Preparing character session…"
	enter_character_requested.emit(character_id)


func _clear_content() -> void:
	_action_buttons.clear()
	for child in _content.get_children():
		_content.remove_child(child)
		child.queue_free()
	_status = null


func _primary_button(label: String) -> Button:
	var button := Button.new()
	button.text = label
	button.custom_minimum_size.y = 46.0
	button.add_theme_font_size_override("font_size", 16)
	button.add_theme_stylebox_override("normal", _button_style(Color("#d99a24")))
	button.add_theme_stylebox_override("hover", _button_style(Color("#f2b43c")))
	button.add_theme_stylebox_override("pressed", _button_style(Color("#bd7f16")))
	button.add_theme_color_override("font_color", Color("#111923"))
	button.add_theme_color_override("font_hover_color", Color("#111923"))
	_action_buttons.append(button)
	return button


func _secondary_button(label: String) -> Button:
	var button := Button.new()
	button.text = label
	button.add_theme_stylebox_override("normal", _button_style(Color("#263842")))
	button.add_theme_stylebox_override("hover", _button_style(Color("#34505b")))
	_action_buttons.append(button)
	return button


func _status_label() -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.modulate = Color("#8fa4ad")
	return label


func _button_style(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.corner_radius_top_left = 10
	style.corner_radius_top_right = 10
	style.corner_radius_bottom_left = 10
	style.corner_radius_bottom_right = 10
	style.content_margin_left = 16.0
	style.content_margin_right = 16.0
	style.content_margin_top = 10.0
	style.content_margin_bottom = 10.0
	return style


func _row_style(selected: bool) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#18272d") if selected else Color("#142228")
	style.border_color = Color("#d99a24") if selected else Color("#294048")
	style.set_border_width_all(1)
	style.corner_radius_top_left = 12
	style.corner_radius_top_right = 12
	style.corner_radius_bottom_left = 12
	style.corner_radius_bottom_right = 12
	style.content_margin_left = 14.0
	style.content_margin_right = 14.0
	style.content_margin_top = 10.0
	style.content_margin_bottom = 10.0
	return style


func _title_case(value: String) -> String:
	var words := value.replace("_", " ").split(" ")
	for index in words.size():
		words[index] = String(words[index]).capitalize()
	return " ".join(words)
