class_name GameHud
extends CanvasLayer

signal ability_requested(ability_id: String)
signal recenter_requested
signal input_capture_changed(captured: bool)

const MINIMAP_SCRIPT := preload("res://src/ui/realm_minimap.gd")
const HOTBAR_MODEL_SCRIPT := preload("res://src/ui/hotbar_model.gd")
const HOTBAR_SLOT_SCRIPT := preload("res://src/ui/hotbar_slot.gd")
const ABILITY_BOOK_SCRIPT := preload("res://src/ui/ability_book.gd")
const CHAT_PANEL_SCRIPT := preload("res://src/ui/game_chat_panel.gd")
const HOTBAR_ACTIONS := [
	"ability_slot_1",
	"ability_slot_2",
	"ability_slot_3",
	"ability_slot_4",
	"ability_slot_5",
	"ability_slot_6",
	"ability_slot_7",
	"ability_slot_8",
	"ability_slot_9",
	"ability_slot_10",
]

var _connection_status: Label
var _player_name: Label
var _player_detail: Label
var _target_panel: PanelContainer
var _target_label: Label
var _ability_panel: PanelContainer
var _ability_bar: HBoxContainer
var _ability_book: AbilityBook
var _chat_panel: GameChatPanel
var _event_toast: Label
var _minimap: RealmMinimap
var _hotbar_model: HotbarModel = HOTBAR_MODEL_SCRIPT.new()
var _hotbar_slots: Array[HotbarSlot] = []
var _toast_generation := 0
var _input_captured := false
var _character_name := "Hero"


func _ready() -> void:
	var root := Control.new()
	root.name = "HudRoot"
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	_build_top_bar(root)
	_build_target_panel(root)
	_build_player_panel(root)
	_build_minimap(root)
	_build_chat(root)
	_build_ability_book(root)
	_build_hotbar(root)
	_build_recenter_button(root)
	_build_event_toast(root)


func _process(_delta: float) -> void:
	_refresh_input_capture()


func _unhandled_key_input(event: InputEvent) -> void:
	if not visible:
		return
	var key_event := event as InputEventKey
	if key_event == null or not key_event.pressed or key_event.echo:
		return
	if is_instance_valid(_chat_panel) and _chat_panel.has_input_focus():
		return

	if event.is_action_pressed("toggle_ability_book"):
		_ability_book.toggle()
		_refresh_input_capture()
		get_viewport().set_input_as_handled()
		return
	if _ability_book.visible:
		return

	for index in HOTBAR_ACTIONS.size():
		if event.is_action_pressed(HOTBAR_ACTIONS[index]):
			_activate_hotbar_slot(index)
			get_viewport().set_input_as_handled()
			return


func configure(character: Dictionary, classes: Array) -> void:
	_character_name = String(character.get("name", "Hero"))
	_player_name.text = _character_name
	var class_key := String(character.get("class_key", "vanguard"))
	_player_detail.text = "Level %d · %s" % [
		int(character.get("level", 1)),
		class_key.replace("_", " ").capitalize(),
	]

	var definition: Dictionary = {}
	for class_value in classes:
		if class_value is Dictionary and String(class_value.get("id", "")) == class_key:
			definition = class_value
			break
	var abilities: Array = definition.get("abilities", [])
	_hotbar_model.configure_default(abilities)
	_refresh_hotbar()
	_ability_book.configure(abilities)
	_ability_book.set_open(false)
	_refresh_input_capture()


func set_connection_status(label: String, online: bool) -> void:
	_connection_status.text = label
	_connection_status.modulate = Color("#63c88b") if online else Color("#d6a347")


func set_target(target: Dictionary) -> void:
	_target_panel.visible = not target.is_empty()
	if target.is_empty():
		return
	_target_label.text = "%s  ·  Lv %d  ·  %d / %d" % [
		String(target.get("name", "Unknown")),
		int(target.get("level", 1)),
		int(target.get("hp", 0)),
		maxi(int(target.get("max_hp", 1)), 1),
	]


func set_minimap_entities(entities: Array) -> void:
	_minimap.set_entities(entities)


func show_realm_event(event: Dictionary) -> void:
	var message := String(event.get("message", ""))
	if message.is_empty():
		match String(event.get("type", "")):
			"zone_transfer":
				message = "Zone handoff in progress…"
			"loot_offer":
				message = "Personal loot is waiting."
			"session_replaced":
				message = "Character session replaced."
			_:
				return
	_toast_generation += 1
	var generation := _toast_generation
	_event_toast.text = message
	_event_toast.visible = true
	get_tree().create_timer(4.0).timeout.connect(func() -> void:
		if generation == _toast_generation:
			_event_toast.visible = false
	)


func open_ability_book() -> void:
	_ability_book.set_open(true)
	_refresh_input_capture()


func close_ability_book() -> void:
	_ability_book.set_open(false)
	_refresh_input_capture()


func ability_book_open() -> bool:
	return is_instance_valid(_ability_book) and _ability_book.visible


func hotbar_ability(slot_index: int) -> Dictionary:
	return _hotbar_model.ability_at(slot_index)


func _build_top_bar(root: Control) -> void:
	var top_bar := HBoxContainer.new()
	top_bar.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top_bar.offset_left = 22.0
	top_bar.offset_top = 18.0
	top_bar.offset_right = -22.0
	top_bar.offset_bottom = 62.0
	root.add_child(top_bar)
	var title := Label.new()
	title.text = "GRIMMORTS  ·  Gloamreach"
	title.add_theme_font_size_override("font_size", 18)
	title.modulate = Color("#f0cb69")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(title)
	_connection_status = Label.new()
	_connection_status.text = "Joining realm…"
	_connection_status.modulate = Color("#d6a347")
	top_bar.add_child(_connection_status)


func _build_target_panel(root: Control) -> void:
	_target_panel = PanelContainer.new()
	_target_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_target_panel.offset_left = -170.0
	_target_panel.offset_top = 18.0
	_target_panel.offset_right = 170.0
	_target_panel.offset_bottom = 72.0
	_target_panel.visible = false
	_target_panel.add_theme_stylebox_override(
		"panel",
		_panel_style(Color(0.05, 0.08, 0.09, 0.92))
	)
	root.add_child(_target_panel)
	_target_label = Label.new()
	_target_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_target_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_target_panel.add_child(_target_label)


func _build_player_panel(root: Control) -> void:
	var player_panel := PanelContainer.new()
	player_panel.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	player_panel.offset_left = 22.0
	player_panel.offset_top = -126.0
	player_panel.offset_right = 300.0
	player_panel.offset_bottom = -22.0
	player_panel.add_theme_stylebox_override(
		"panel",
		_panel_style(Color(0.05, 0.08, 0.09, 0.94))
	)
	root.add_child(player_panel)
	var player_box := VBoxContainer.new()
	player_box.add_theme_constant_override("separation", 4)
	player_panel.add_child(player_box)
	_player_name = Label.new()
	_player_name.add_theme_font_size_override("font_size", 22)
	player_box.add_child(_player_name)
	_player_detail = Label.new()
	_player_detail.modulate = Color("#9db0b6")
	player_box.add_child(_player_detail)
	var controls := Label.new()
	controls.text = "RMB move/attack · 1–0 cast · B book"
	controls.modulate = Color("#71878e")
	controls.add_theme_font_size_override("font_size", 12)
	player_box.add_child(controls)


func _build_minimap(root: Control) -> void:
	var minimap_frame := PanelContainer.new()
	minimap_frame.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	minimap_frame.offset_left = -244.0
	minimap_frame.offset_top = 78.0
	minimap_frame.offset_right = -22.0
	minimap_frame.offset_bottom = 300.0
	minimap_frame.add_theme_stylebox_override(
		"panel",
		_panel_style(Color(0.02, 0.04, 0.05, 0.88))
	)
	root.add_child(minimap_frame)
	_minimap = MINIMAP_SCRIPT.new()
	minimap_frame.add_child(_minimap)


func _build_chat(root: Control) -> void:
	_chat_panel = CHAT_PANEL_SCRIPT.new()
	_chat_panel.name = "GameChatPanel"
	_chat_panel.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_chat_panel.offset_left = 22.0
	_chat_panel.offset_top = -384.0
	_chat_panel.offset_right = 492.0
	_chat_panel.offset_bottom = -146.0
	_chat_panel.local_command.connect(_on_local_command)
	_chat_panel.message_submitted.connect(_on_chat_message_submitted)
	root.add_child(_chat_panel)


func _build_ability_book(root: Control) -> void:
	_ability_book = ABILITY_BOOK_SCRIPT.new()
	_ability_book.name = "AbilityBook"
	_ability_book.handles_book_shortcut = false
	_ability_book.ability_activated.connect(_on_book_ability_activated)
	_ability_book.book_opened.connect(_on_book_opened)
	_ability_book.book_closed.connect(_refresh_input_capture)
	root.add_child(_ability_book)


func _build_hotbar(root: Control) -> void:
	_ability_panel = PanelContainer.new()
	_ability_panel.name = "AbilityHotbar"
	_ability_panel.z_index = 10
	_ability_panel.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_ability_panel.offset_left = -382.0
	_ability_panel.offset_top = -110.0
	_ability_panel.offset_right = 382.0
	_ability_panel.offset_bottom = -22.0
	_ability_panel.add_theme_stylebox_override(
		"panel",
		_panel_style(Color(0.035, 0.052, 0.052, 0.96))
	)
	root.add_child(_ability_panel)

	_ability_bar = HBoxContainer.new()
	_ability_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	_ability_bar.add_theme_constant_override("separation", 7)
	_ability_panel.add_child(_ability_bar)

	for index in HotbarModel.SLOT_COUNT:
		var slot: HotbarSlot = HOTBAR_SLOT_SCRIPT.new()
		slot.name = "HotbarSlot%d" % (index + 1)
		slot.configure(index, {})
		slot.ability_assigned.connect(_on_hotbar_ability_assigned)
		slot.ability_activated.connect(_on_hotbar_ability_activated)
		slot.ability_clear_requested.connect(_on_hotbar_clear_requested)
		_hotbar_slots.append(slot)
		_ability_bar.add_child(slot)


func _build_recenter_button(root: Control) -> void:
	var recenter := Button.new()
	recenter.text = "◎"
	recenter.tooltip_text = "Recenter camera (Space)"
	recenter.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	recenter.offset_left = -86.0
	recenter.offset_top = -86.0
	recenter.offset_right = -24.0
	recenter.offset_bottom = -24.0
	recenter.pressed.connect(func() -> void: recenter_requested.emit())
	root.add_child(recenter)


func _build_event_toast(root: Control) -> void:
	_event_toast = Label.new()
	_event_toast.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_event_toast.offset_left = -280.0
	_event_toast.offset_top = 88.0
	_event_toast.offset_right = 280.0
	_event_toast.offset_bottom = 128.0
	_event_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_event_toast.modulate = Color("#efd088")
	_event_toast.visible = false
	root.add_child(_event_toast)


func _refresh_hotbar() -> void:
	for index in _hotbar_slots.size():
		_hotbar_slots[index].assign_ability(_hotbar_model.ability_at(index))


func _activate_hotbar_slot(index: int) -> void:
	if _ability_book.visible or _chat_panel.has_input_focus():
		return
	if index >= 0 and index < _hotbar_slots.size():
		_hotbar_slots[index].activate()


func _on_hotbar_ability_assigned(
	slot_index: int,
	ability: Dictionary,
	source_slot: int
) -> void:
	_hotbar_model.assign(slot_index, ability, source_slot)
	_refresh_hotbar()


func _on_hotbar_ability_activated(_slot_index: int, ability: Dictionary) -> void:
	if _ability_book.visible or _chat_panel.has_input_focus():
		return
	var ability_id := String(ability.get("id", ""))
	if not ability_id.is_empty():
		ability_requested.emit(ability_id)


func _on_hotbar_clear_requested(slot_index: int) -> void:
	_hotbar_model.clear(slot_index)
	_refresh_hotbar()


func _on_book_ability_activated(ability: Dictionary) -> void:
	var ability_id := String(ability.get("id", ""))
	if ability_id.is_empty():
		return
	_ability_book.set_open(false)
	_refresh_input_capture()
	ability_requested.emit(ability_id)


func _on_book_opened() -> void:
	# The hotbar remains above the modal shade so a sigil can actually be
	# dragged from either page into a numbered slot.
	_refresh_input_capture()


func _on_local_command(command: String) -> void:
	var normalized := command.strip_edges()
	var command_name := normalized.split(" ", false, 1)[0].to_lower()
	match command_name:
		"/book":
			_ability_book.toggle()
			_refresh_input_capture()
		"/help":
			_chat_panel.append_system(
				"/book opens your ability grimoire. Drag icons to keys 1–0; "
				+ "right-click a hotbar slot to clear it."
			)
		_:
			_chat_panel.append_system("Unknown local command: %s" % command_name)


func _on_chat_message_submitted(message: String) -> void:
	_chat_panel.append_message(_character_name, message)
	_chat_panel.append_system("Realm chat transport is not connected in this native preview.")


func _refresh_input_capture() -> void:
	var captured := (
		visible
		and (
			(is_instance_valid(_ability_book) and _ability_book.visible)
			or (is_instance_valid(_chat_panel) and _chat_panel.has_input_focus())
		)
	)
	if captured == _input_captured:
		return
	_input_captured = captured
	input_capture_changed.emit(captured)


func _panel_style(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.border_color = Color("#785f32")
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
