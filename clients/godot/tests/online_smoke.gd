extends SceneTree

const NativeApiScript := preload("res://src/network/native_api.gd")
const RealmConnectionScript := preload("res://src/network/realm_connection.gd")

var _api: NativeApi
var _connection: RealmConnection
var _local_network_id := 0
var _starting_x := 0
var _stage := "starting"
var _deadline_ms := 0


func _init() -> void:
	call_deferred("_start")


func _process(_delta: float) -> bool:
	if _deadline_ms > 0 and Time.get_ticks_msec() > _deadline_ms:
		_fail("Timed out during native online smoke at stage: %s" % _stage)
	return false


func _start() -> void:
	var email := OS.get_environment("GRIMMORTS_SMOKE_EMAIL")
	var password := OS.get_environment("GRIMMORTS_SMOKE_PASSWORD")
	if email.is_empty() or password.is_empty():
		_fail("GRIMMORTS_SMOKE_EMAIL and GRIMMORTS_SMOKE_PASSWORD are required.")
		return

	_deadline_ms = Time.get_ticks_msec() + 40_000
	_api = NativeApiScript.new()
	root.add_child(_api)
	_api.request_failed.connect(_fail)
	_api.session_ready.connect(_on_session_ready)
	_api.roster_ready.connect(_on_roster_ready)
	_api.character_entered.connect(_on_character_entered)
	_stage = "login"
	_api.login(email, password)


func _on_session_ready(payload: Dictionary) -> void:
	var characters: Array = payload.get("characters", [])
	if characters.is_empty():
		_stage = "create_character"
		_api.create_character("GodotSmoke7a9c81", "ranger")
	else:
		_enter_first_character(characters)


func _on_roster_ready(payload: Dictionary) -> void:
	_enter_first_character(payload.get("characters", []))


func _enter_first_character(characters: Array) -> void:
	if characters.is_empty() or not characters[0] is Dictionary:
		_fail("Native roster did not contain a character.")
		return
	_stage = "enter_character"
	_api.enter_character(String((characters[0] as Dictionary).get("id", "")))


func _on_character_entered(payload: Dictionary) -> void:
	var game_session: Dictionary = payload.get("game_session", {})
	if String(game_session.get("token", "")).is_empty():
		_fail("Native character entry did not return a gameplay token.")
		return
	_connection = RealmConnectionScript.new()
	root.add_child(_connection)
	_connection.joined.connect(_on_joined)
	_connection.state_received.connect(_on_state_received)
	_connection.session_replaced.connect(
		func() -> void: _fail("Native smoke gameplay session was replaced.")
	)
	_stage = "socket_join"
	_connection.connect_to_realm(_api.server_url(), game_session)


func _on_joined(payload: Dictionary) -> void:
	_local_network_id = int(payload.get("network_id", 0))
	var snapshot: Dictionary = payload.get("snapshot", {})
	var player := _find_entity(snapshot.get("entities", []), _local_network_id)
	if _local_network_id <= 0 or player.is_empty():
		_fail("Zone join did not include the local authoritative entity.")
		return
	_starting_x = int(player.get("x", 0))
	var world_position := RealmConnectionScript.server_to_world(
		_starting_x,
		int(player.get("z", 0))
	)
	_stage = "authoritative_move"
	_connection.send_move(world_position + Vector3(2.0, 0.0, 0.0))


func _on_state_received(frame: Dictionary) -> void:
	if _stage != "authoritative_move":
		return
	var player := _find_entity(frame.get("entities", []), _local_network_id)
	if not player.is_empty() and abs(int(player.get("x", 0)) - _starting_x) >= 3:
		_connection.disconnect_from_realm()
		print("Godot online smoke: login, roster, enter, join, and authoritative MoveTo passed")
		quit(0)


func _find_entity(entities: Variant, entity_id: int) -> Dictionary:
	if not entities is Array:
		return {}
	for entity_value in entities as Array:
		if entity_value is Dictionary and int(entity_value.get("id", 0)) == entity_id:
			return entity_value as Dictionary
	return {}


func _fail(message: String) -> void:
	push_error(message)
	quit(1)
