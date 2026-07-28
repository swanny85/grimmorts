extends Node

@onready var native_api: NativeApi = $NativeApi
@onready var realm_connection: RealmConnection = $RealmConnection
@onready var realm_world: RealmWorld = $RealmWorld
@onready var game_hud: GameHud = $GameHud
@onready var gateway: Gateway = $Gateway

var _classes: Array = []
var _active_character: Dictionary = {}
var _gateway_notice := ""
var _returning_to_roster := false


func _ready() -> void:
	gateway.login_requested.connect(native_api.login)
	gateway.create_character_requested.connect(native_api.create_character)
	gateway.enter_character_requested.connect(native_api.enter_character)

	native_api.busy_changed.connect(gateway.set_busy)
	native_api.request_failed.connect(gateway.show_error)
	native_api.session_ready.connect(_on_session_ready)
	native_api.roster_ready.connect(_on_roster_ready)
	native_api.character_entered.connect(_on_character_entered)

	realm_connection.status_changed.connect(game_hud.set_connection_status)
	realm_connection.joined.connect(_on_realm_joined)
	realm_connection.state_received.connect(realm_world.apply_frame)
	realm_connection.game_event_received.connect(_on_game_event_received)
	realm_connection.session_replaced.connect(_on_session_replaced)

	realm_world.move_requested.connect(realm_connection.send_move)
	realm_world.stop_requested.connect(realm_connection.send_stop)
	realm_world.target_requested.connect(_on_target_requested)
	realm_world.ability_requested.connect(_on_ability_requested)
	realm_world.target_changed.connect(game_hud.set_target)
	realm_world.entities_changed.connect(game_hud.set_minimap_entities)
	game_hud.ability_requested.connect(realm_world.cast_ability)
	game_hud.recenter_requested.connect(realm_world.recenter_camera)
	game_hud.input_capture_changed.connect(realm_world.set_input_captured)

	gateway.show_login(native_api.server_url())


func _on_session_ready(payload: Dictionary) -> void:
	_classes = payload.get("classes", [])
	gateway.show_roster(payload)
	_returning_to_roster = false
	if not _gateway_notice.is_empty():
		gateway.show_error(_gateway_notice)
		_gateway_notice = ""


func _on_roster_ready(payload: Dictionary) -> void:
	_classes = payload.get("classes", _classes)
	gateway.show_roster(payload)


func _on_character_entered(payload: Dictionary) -> void:
	var bootstrap: Dictionary = payload.get("bootstrap", {})
	var game_session: Dictionary = payload.get("game_session", {})
	_active_character = bootstrap.get("character", {})
	if _active_character.is_empty() or game_session.is_empty():
		gateway.show_error("The realm did not return a playable character session.")
		return

	_returning_to_roster = false
	_gateway_notice = ""
	gateway.visible = false
	realm_world.visible = true
	game_hud.visible = true
	realm_world.configure(_active_character, _classes)
	game_hud.configure(_active_character, _classes)
	game_hud.set_connection_status("Joining realm…", false)
	realm_connection.connect_to_realm(native_api.server_url(), game_session)


func _on_realm_joined(join_payload: Dictionary) -> void:
	var network_id := int(join_payload.get("network_id", 0))
	var snapshot: Dictionary = join_payload.get("snapshot", {})
	realm_world.set_local_network_id(network_id)
	realm_world.apply_full_snapshot(snapshot)
	game_hud.set_connection_status("Realm online", true)


func _on_target_requested(entity_id: int, attack: bool) -> void:
	realm_connection.send_select_target(entity_id)
	if attack:
		realm_connection.send_basic_attack(entity_id)


func _on_ability_requested(
	ability_id: String,
	target_id: int,
	ground_position: Vector3,
	option: String
) -> void:
	realm_connection.send_cast_ability(ability_id, target_id, ground_position, option)


func _on_game_event_received(event: Dictionary) -> void:
	realm_world.handle_game_event(event)
	var event_type := String(event.get("type", ""))
	if event_type == "zone_transfer":
		var next_network_id := int(event.get("network_id", 0))
		if next_network_id > 0:
			realm_world.set_local_network_id(next_network_id)

	var reason := String(event.get("reason", ""))
	if event_type == "session_expired" or (
		event_type == "command_result" and reason == "inactive_game_session"
	):
		_return_to_roster(
			"The gameplay session expired. Enter the character again to continue."
		)
		return
	if event_type == "join_rejected":
		_return_to_roster(
			"The realm rejected this character session%s."
			% (": %s" % reason if not reason.is_empty() else "")
		)
		return

	game_hud.show_realm_event(event)


func _on_session_replaced() -> void:
	_return_to_roster("This character entered the realm from another client.")


func _return_to_roster(message: String) -> void:
	if _returning_to_roster:
		return
	_returning_to_roster = true
	_gateway_notice = message
	realm_connection.disconnect_from_realm()
	realm_world.visible = false
	game_hud.visible = false
	gateway.visible = true
	native_api.refresh_session()
