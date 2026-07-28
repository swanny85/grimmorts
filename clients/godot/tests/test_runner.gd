extends SceneTree

const NativeApiScript := preload("res://src/network/native_api.gd")
const RealmConnectionScript := preload("res://src/network/realm_connection.gd")
const HotbarModelScript := preload("res://src/ui/hotbar_model.gd")
const AbilityIconScript := preload("res://src/ui/ability_icon.gd")

var _failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_server_url_normalization()
	_test_secure_auth_transport()
	_test_coordinate_contract()
	_test_socket_url()
	_test_phoenix_envelope()
	_test_native_api_response()
	_test_hotbar_model()
	_test_hotbar_input_map()
	await _test_ability_tooltip()
	await _test_main_scene_composition()

	if _failures.is_empty():
		print("Godot native checks: 10 passed")
		quit(0)
	else:
		for failure in _failures:
			push_error(failure)
		print("Godot native checks: %d failed" % _failures.size())
		quit(1)


func _test_server_url_normalization() -> void:
	_expect_equal(
		NativeApiScript.normalize_server_url(""),
		"http://127.0.0.1:4400",
		"default native server URL"
	)
	_expect_equal(
		NativeApiScript.normalize_server_url("wss://realm.example.test/"),
		"https://realm.example.test",
		"WebSocket server URL normalization"
	)


func _test_secure_auth_transport() -> void:
	_expect_true(
		NativeApiScript.is_safe_auth_url("http://127.0.0.1:4400"),
		"loopback HTTP login"
	)
	_expect_true(
		NativeApiScript.is_safe_auth_url("https://realm.example.test"),
		"HTTPS login"
	)
	_expect_true(
		not NativeApiScript.is_safe_auth_url("http://realm.example.test"),
		"remote HTTP login rejection"
	)
	_expect_true(
		not NativeApiScript.is_safe_auth_url("http://127.0.0.1.attacker.test"),
		"lookalike loopback rejection"
	)


func _test_coordinate_contract() -> void:
	var spawn_world := RealmConnectionScript.server_to_world(0, 29200)
	_expect_equal(spawn_world, Vector3(-43.0, 0.0, -74.0), "starter-zone spawn transform")
	_expect_equal(
		RealmConnectionScript.world_to_server(spawn_world),
		Vector2i(0, 29200),
		"starter-zone coordinate round trip"
	)


func _test_socket_url() -> void:
	var url := RealmConnectionScript.socket_url(
		"https://realm.example.test",
		{
			"socket_path": "/game_socket",
			"token": "abc+/=",
			"protocol_version": 1,
		}
	)
	_expect_true(url.begins_with("wss://realm.example.test/game_socket/websocket?"), "secure socket URL")
	_expect_true(url.contains("protocol_version=1"), "socket protocol version")
	_expect_true(url.ends_with("vsn=2.0.0"), "Phoenix transport version")


func _test_phoenix_envelope() -> void:
	var message := RealmConnectionScript.phoenix_message(
		"7",
		"8",
		"zone:public",
		"command",
		{"type": "stop"}
	)
	_expect_equal(message.size(), 5, "Phoenix envelope field count")
	_expect_equal(message[2], "zone:public", "Phoenix envelope topic")
	_expect_equal(message[3], "command", "Phoenix envelope event")


func _test_native_api_response() -> void:
	var success := NativeApiScript.decode_response(
		HTTPRequest.RESULT_SUCCESS,
		200,
		'{"api_version":1}'.to_utf8_buffer()
	)
	_expect_true(bool(success.get("ok", false)), "native JSON success response")
	var failure := NativeApiScript.decode_response(
		HTTPRequest.RESULT_SUCCESS,
		401,
		'{"error":{"message":"Invalid email or password"}}'.to_utf8_buffer()
	)
	_expect_equal(
		String(failure.get("message", "")),
		"Invalid email or password",
		"native JSON error response"
	)


func _test_hotbar_model() -> void:
	var hotbar: HotbarModel = HotbarModelScript.new()
	var abilities := [
		{"id": "first", "name": "First"},
		{"id": "second", "name": "Second"},
		{"id": "third", "name": "Third"},
		{"id": "fourth", "name": "Fourth"},
	]
	hotbar.configure_default(abilities)
	_expect_equal(hotbar.snapshot().size(), 10, "hotbar has ten slots")
	_expect_equal(hotbar.key_label(0), "1", "first hotbar key")
	_expect_equal(hotbar.key_label(9), "0", "tenth hotbar key")
	_expect_equal(hotbar.ability_at(0).get("id"), "first", "first ability defaults to slot one")
	_expect_true(hotbar.ability_at(4).is_empty(), "unused hotbar slots default empty")
	hotbar.assign(5, hotbar.ability_at(0), 0)
	_expect_equal(hotbar.ability_at(5).get("id"), "first", "drag moves ability to target")
	_expect_true(hotbar.ability_at(0).is_empty(), "drag swaps the empty source slot")


func _test_hotbar_input_map() -> void:
	var book_events := InputMap.action_get_events("toggle_ability_book")
	_expect_equal(book_events.size(), 1, "ability book has one default shortcut")
	if not book_events.is_empty():
		var book_key := book_events[0] as InputEventKey
		_expect_equal(book_key.physical_keycode, KEY_B, "ability book defaults to B")

	var tenth_slot_events := InputMap.action_get_events("ability_slot_10")
	_expect_equal(tenth_slot_events.size(), 1, "tenth hotbar slot has one default shortcut")
	if not tenth_slot_events.is_empty():
		var tenth_slot_key := tenth_slot_events[0] as InputEventKey
		_expect_equal(tenth_slot_key.physical_keycode, KEY_0, "hotbar slot ten defaults to 0")


func _test_ability_tooltip() -> void:
	var icon: AbilityIcon = AbilityIconScript.new()
	root.add_child(icon)
	icon.configure({
		"id": "shield_bash",
		"name": "Shield Bash",
		"effect": "damage_stun",
		"targeting": "target",
		"power": 12,
		"range": 3,
		"resource_cost": 8,
		"cooldown_ticks": 100,
	})
	_expect_true(icon.tooltip_text.contains("Shield Bash"), "ability tooltip name")
	_expect_true(icon.tooltip_text.contains("Power: 12"), "ability tooltip power")
	_expect_true(icon.tooltip_text.contains("Cooldown: 5.0 sec"), "ability tooltip cooldown")
	var custom_tooltip := icon._make_custom_tooltip(icon.tooltip_text)
	_expect_true(custom_tooltip is PanelContainer, "ability custom tooltip card")
	if custom_tooltip != null:
		custom_tooltip.free()
	icon.queue_free()
	await process_frame


func _test_main_scene_composition() -> void:
	var packed: PackedScene = load("res://main.tscn")
	_expect_true(packed != null, "main scene loads")
	if packed == null:
		return
	var scene := packed.instantiate()
	root.add_child(scene)
	await process_frame
	for node_path in ["NativeApi", "RealmConnection", "RealmWorld", "GameHud", "Gateway"]:
		_expect_true(scene.has_node(node_path), "main scene contains %s" % node_path)
	var gateway := scene.get_node("Gateway") as Gateway
	gateway.show_roster({
		"account": {"email": "roster@example.test"},
		"characters": [],
		"classes": [],
		"roster_capacity": 8,
		"selected_character_id": null,
	})
	await process_frame
	var hud := scene.get_node("GameHud") as GameHud
	var abilities := [
		{
			"id": "shield_bash",
			"name": "Shield Bash",
			"effect": "damage_stun",
			"targeting": "target",
			"power": 12,
			"range": 3,
			"resource_cost": 8,
			"cooldown_ticks": 100,
		},
		{
			"id": "challenge",
			"name": "Challenge",
			"effect": "taunt",
			"targeting": "target",
			"power": 5,
			"range": 8,
			"resource_cost": 4,
			"cooldown_ticks": 60,
		},
	]
	hud.configure(
		{"name": "Hero", "level": 1, "class_key": "vanguard"},
		[{"id": "vanguard", "abilities": abilities}]
	)
	_expect_equal(
		String(hud.hotbar_ability(0).get("id", "")),
		"shield_bash",
		"first known ability defaults to hotbar one"
	)
	_expect_true(hud.hotbar_ability(2).is_empty(), "remaining hotbar slots stay empty")
	hud.open_ability_book()
	_expect_true(hud.ability_book_open(), "ability book opens")
	hud._on_local_command("/book")
	_expect_true(not hud.ability_book_open(), "ability book closes")
	hud._on_local_command("/book")
	_expect_true(hud.ability_book_open(), "/book opens the ability book")
	hud.close_ability_book()
	var world := scene.get_node("RealmWorld") as RealmWorld
	world.configure(
		{"name": "Hero", "level": 1, "class_key": "vanguard"},
		[{"id": "vanguard", "abilities": abilities}]
	)
	world.set_local_network_id(1)
	world.apply_full_snapshot({
		"entities": [
			{"id": 1, "x": 4300, "z": 36600, "kind": "player", "name": "Hero"},
			{"id": 2, "x": 4400, "z": 36600, "kind": "npc", "name": "Old NPC"},
		],
	})
	world._select_entity(2)
	var cast_ability_ids: Array[String] = []
	world.ability_requested.connect(
		func(
			ability_id: String,
			_target_id: int,
			_ground_position: Vector3,
			_option: String
		) -> void:
			cast_ability_ids.append(ability_id)
	)
	hud._on_hotbar_ability_assigned(5, hud.hotbar_ability(1), 1)
	hud._activate_hotbar_slot(5)
	_expect_equal(
		cast_ability_ids,
		["challenge"],
		"reordered hotbar path casts by stable ability id"
	)
	var local_entity := world.get_node_or_null("Entity1") as Area3D
	_expect_true(is_instance_valid(local_entity), "authoritative local entity creation")
	if is_instance_valid(local_entity):
		local_entity.set_meta("target_position", Vector3(20.0, 0.0, 20.0))
		world.handle_game_event({
			"type": "command_result",
			"command": "move_to",
			"result": "rejected",
			"actor_id": 1,
		})
		_expect_equal(
			local_entity.get_meta("target_position"),
			Vector3.ZERO,
			"rejected prediction reconciliation"
		)
	world.apply_full_snapshot({
		"entities": [
			{"id": 1, "x": 4300, "z": 36600, "kind": "player", "name": "Hero"},
		],
	})
	await process_frame
	_expect_true(not world.has_node("Entity2"), "full snapshot removes stale entities")
	scene.queue_free()
	await process_frame


func _expect_true(condition: bool, label: String) -> void:
	if not condition:
		_failures.append(label)


func _expect_equal(actual: Variant, expected: Variant, label: String) -> void:
	if actual != expected:
		_failures.append("%s: expected %s, got %s" % [label, expected, actual])
