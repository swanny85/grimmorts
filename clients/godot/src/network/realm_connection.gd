class_name RealmConnection
extends Node

signal status_changed(label: String, online: bool)
signal joined(payload: Dictionary)
signal state_received(frame: Dictionary)
signal game_event_received(event: Dictionary)
signal session_replaced

const PROTOCOL_VERSION := 1
const CENTIMETRES_PER_WORLD_UNIT := 100.0
const SERVER_ORIGIN_X := 4300
const SERVER_ORIGIN_Z := 36600
const HEARTBEAT_SECONDS := 25.0

var _peer: WebSocketPeer
var _server_url := ""
var _game_session: Dictionary = {}
var _join_ref := ""
var _ref := 0
var _client_sequence := 0
var _last_server_tick := 0
var _local_network_id := 0
var _heartbeat_elapsed := 0.0
var _session_seconds_remaining := 0.0
var _session_expiry_notified := false
var _opened := false
var _connecting := false
var _intentional_close := false
var _reconnect_pending := false
var _pending_commands: Dictionary = {}
var _command_types_by_sequence: Dictionary = {}


func connect_to_realm(server_url: String, game_session: Dictionary) -> void:
	_server_url = server_url
	_game_session = game_session.duplicate(true)
	_last_server_tick = 0
	_local_network_id = 0
	_client_sequence = 0
	_session_seconds_remaining = maxf(float(game_session.get("expires_in", 0)) - 5.0, 0.0)
	_session_expiry_notified = false
	_pending_commands.clear()
	_command_types_by_sequence.clear()
	_intentional_close = false
	_open_socket()


func disconnect_from_realm() -> void:
	_intentional_close = true
	_reconnect_pending = false
	_connecting = false
	if is_instance_valid(_peer):
		_peer.close(1000, "client leaving")


func send_move(world_position: Vector3) -> void:
	var destination := world_to_server(world_position)
	_send_command("move_to", {
		"x": destination.x,
		"z": destination.y,
	})


func send_stop() -> void:
	_send_command("stop", {})


func send_select_target(entity_id: int) -> void:
	_send_command("select_target", {"target_id": entity_id})


func send_basic_attack(entity_id: int) -> void:
	_send_command("basic_attack", {"target_id": entity_id})


func send_cast_ability(
	ability_id: String,
	target_id: int,
	ground_position: Vector3,
	option: String
) -> void:
	var destination := world_to_server(ground_position)
	var payload := {
		"ability_id": ability_id,
		"target_id": target_id,
		"x": destination.x,
		"z": destination.y,
	}
	if not option.is_empty():
		payload["option"] = option
	_send_command("cast_ability", payload)


static func world_to_server(position: Vector3) -> Vector2i:
	return Vector2i(
		roundi(position.x * CENTIMETRES_PER_WORLD_UNIT + SERVER_ORIGIN_X),
		roundi(position.z * CENTIMETRES_PER_WORLD_UNIT + SERVER_ORIGIN_Z)
	)


static func server_to_world(x: int, z: int) -> Vector3:
	return Vector3(
		(float(x) - SERVER_ORIGIN_X) / CENTIMETRES_PER_WORLD_UNIT,
		0.0,
		(float(z) - SERVER_ORIGIN_Z) / CENTIMETRES_PER_WORLD_UNIT
	)


static func socket_url(server_url: String, game_session: Dictionary) -> String:
	var base := server_url.trim_suffix("/")
	if base.begins_with("https://"):
		base = "wss://" + base.trim_prefix("https://")
	elif base.begins_with("http://"):
		base = "ws://" + base.trim_prefix("http://")
	var socket_path := String(game_session.get("socket_path", "/game_socket"))
	var token := String(game_session.get("token", "")).uri_encode()
	var protocol_version := int(game_session.get("protocol_version", PROTOCOL_VERSION))
	return (
		"%s%s/websocket?token=%s&protocol_version=%d&vsn=2.0.0"
		% [base, socket_path, token, protocol_version]
	)


static func phoenix_message(
	join_ref: Variant,
	reference: Variant,
	topic: String,
	event_name: String,
	payload: Variant
) -> Array:
	return [join_ref, reference, topic, event_name, payload]


func _process(delta: float) -> void:
	_advance_session_expiry(delta)
	if not is_instance_valid(_peer):
		return

	_peer.poll()
	var state := _peer.get_ready_state()
	if state == WebSocketPeer.STATE_OPEN:
		if not _opened:
			_opened = true
			_on_socket_opened()
		_drain_packets()
		_heartbeat_elapsed += delta
		if _heartbeat_elapsed >= HEARTBEAT_SECONDS:
			_heartbeat_elapsed = 0.0
			_send_text(phoenix_message(null, str(_next_ref()), "phoenix", "heartbeat", {}))
	elif state == WebSocketPeer.STATE_CLOSED and (_opened or _connecting):
		var was_open := _opened
		_opened = false
		_connecting = false
		if _intentional_close:
			status_changed.emit("Realm offline", false)
		else:
			_reject_pending_commands("connection_lost")
			status_changed.emit(
				"Connection lost · retrying" if was_open else "Connection failed · retrying",
				false
			)
			_schedule_reconnect()


func _open_socket() -> void:
	_peer = WebSocketPeer.new()
	_peer.max_queued_packets = 256
	_opened = false
	_connecting = true
	_heartbeat_elapsed = 0.0
	_reconnect_pending = false
	status_changed.emit("Connecting to realm…", false)
	var error := _peer.connect_to_url(socket_url(_server_url, _game_session))
	if error != OK:
		_connecting = false
		status_changed.emit("Could not open realm connection", false)
		_schedule_reconnect()


func _on_socket_opened() -> void:
	_connecting = false
	_ref = 0
	_join_ref = str(_next_ref())
	var payload := {
		"protocol_version": PROTOCOL_VERSION,
		"binary_frames": false,
		"last_server_tick": _last_server_tick,
		"client": "godot-native",
	}
	_send_text(phoenix_message(_join_ref, _join_ref, "zone:public", "phx_join", payload))


func _drain_packets() -> void:
	while _peer.get_available_packet_count() > 0:
		var packet := _peer.get_packet()
		if not _peer.was_string_packet():
			game_event_received.emit({
				"type": "protocol_warning",
				"message": "Unexpected binary frame while JSON mode is active.",
			})
			continue
		var decoded: Variant = JSON.parse_string(packet.get_string_from_utf8())
		if decoded is Array:
			_handle_phoenix_message(decoded as Array)


func _handle_phoenix_message(message: Array) -> void:
	if message.size() < 5:
		return
	var reference := String(message[1]) if message[1] != null else ""
	var topic := String(message[2])
	var event_name := String(message[3])
	var payload: Variant = message[4]

	if topic == "phoenix":
		return
	if topic != "zone:public":
		return

	if event_name == "phx_reply" and payload is Dictionary:
		var envelope := payload as Dictionary
		if reference == _join_ref:
			if String(envelope.get("status", "")) == "ok":
				var response: Dictionary = envelope.get("response", {})
				_capture_server_tick(response)
				_local_network_id = int(response.get("network_id", 0))
				status_changed.emit("Realm online", true)
				joined.emit(response)
			else:
				status_changed.emit("Realm join rejected", false)
				var rejection: Dictionary = envelope.get("response", {})
				rejection["type"] = "join_rejected"
				game_event_received.emit(rejection)
			return
		_handle_command_reply(reference, envelope)
		return

	if event_name in ["phx_error", "phx_close"]:
		game_event_received.emit({
			"type": "channel_interrupted",
			"message": "The realm channel closed.",
		})
		if not _intentional_close:
			_peer.close(1012, "realm channel interrupted")
		return

	if event_name in ["state_delta", "full_snapshot"] and payload is Dictionary:
		var frame := payload as Dictionary
		_capture_server_tick(frame)
		state_received.emit(frame)
		_emit_frame_events(frame)
	elif event_name == "session_replaced":
		_intentional_close = true
		session_replaced.emit()
	elif event_name in [
		"combat_event",
		"loot_offer",
		"group_update",
		"zone_transfer",
		"command_result",
	]:
		var event_payload: Dictionary = payload if payload is Dictionary else {}
		event_payload["type"] = event_name
		if event_name == "zone_transfer":
			var next_network_id := int(event_payload.get("network_id", 0))
			if next_network_id > 0:
				_local_network_id = next_network_id
		game_event_received.emit(event_payload)


func _send_command(command_type: String, command_payload: Dictionary) -> void:
	if not _opened or _peer.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	_client_sequence += 1
	var payload := {
		"protocol_version": PROTOCOL_VERSION,
		"client_seq": _client_sequence,
		"server_tick": _last_server_tick,
		"type": command_type,
		"payload": command_payload,
	}
	var reference := str(_next_ref())
	_pending_commands[reference] = {
		"client_seq": _client_sequence,
		"command": command_type,
	}
	_command_types_by_sequence[_client_sequence] = command_type
	_trim_command_history()
	_send_text(
		phoenix_message(
			_join_ref,
			reference,
			"zone:public",
			"command",
			payload
		)
	)


func _handle_command_reply(reference: String, envelope: Dictionary) -> void:
	var pending: Dictionary = _pending_commands.get(reference, {})
	if pending.is_empty():
		return
	_pending_commands.erase(reference)

	var response_value: Variant = envelope.get("response", {})
	var event: Dictionary = (
		(response_value as Dictionary).duplicate(true)
		if response_value is Dictionary
		else {}
	)
	var accepted := (
		String(envelope.get("status", "")) == "ok"
		and bool(event.get("accepted", true))
	)
	var client_sequence := int(pending.get("client_seq", 0))
	event["type"] = "command_result"
	event["command"] = String(pending.get("command", ""))
	event["client_seq"] = client_sequence
	event["result"] = "queued" if accepted else "rejected"
	if not accepted:
		_command_types_by_sequence.erase(client_sequence)
	game_event_received.emit(event)


func _emit_frame_events(frame: Dictionary) -> void:
	var events: Variant = frame.get("events", [])
	if not events is Array:
		return
	for event_value in events as Array:
		if not event_value is Dictionary:
			continue
		var event := (event_value as Dictionary).duplicate(true)
		if String(event.get("type", "")) == "command_result":
			var client_sequence := int(event.get("client_seq", 0))
			var actor_id := int(event.get("actor_id", 0))
			if actor_id == 0 or actor_id == _local_network_id:
				if not event.has("command") and _command_types_by_sequence.has(client_sequence):
					event["command"] = String(_command_types_by_sequence[client_sequence])
				if String(event.get("result", "")) in ["accepted", "rejected"]:
					_command_types_by_sequence.erase(client_sequence)
		game_event_received.emit(event)


func _reject_pending_commands(reason: String) -> void:
	for pending_value in _pending_commands.values():
		if not pending_value is Dictionary:
			continue
		var pending := pending_value as Dictionary
		game_event_received.emit({
			"type": "command_result",
			"command": String(pending.get("command", "")),
			"client_seq": int(pending.get("client_seq", 0)),
			"result": "rejected",
			"reason": reason,
		})
	_pending_commands.clear()
	_command_types_by_sequence.clear()


func _trim_command_history() -> void:
	while _command_types_by_sequence.size() > 256:
		var sequences: Array = _command_types_by_sequence.keys()
		sequences.sort()
		_command_types_by_sequence.erase(sequences.front())


func _advance_session_expiry(delta: float) -> void:
	if _session_expiry_notified or _session_seconds_remaining <= 0.0:
		return
	_session_seconds_remaining -= delta
	if _session_seconds_remaining > 0.0:
		return
	_session_expiry_notified = true
	disconnect_from_realm()
	game_event_received.emit({
		"type": "session_expired",
		"message": "The gameplay session expired. Enter the character again to continue.",
	})


func _send_text(message: Array) -> void:
	if is_instance_valid(_peer) and _peer.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_peer.send_text(JSON.stringify(message))


func _capture_server_tick(payload: Dictionary) -> void:
	var snapshot: Dictionary = payload.get("snapshot", payload)
	var tick := int(snapshot.get("server_tick", 0))
	_last_server_tick = maxi(_last_server_tick, tick)


func _next_ref() -> int:
	_ref += 1
	return _ref


func _schedule_reconnect() -> void:
	if _reconnect_pending or _intentional_close:
		return
	_reconnect_pending = true
	get_tree().create_timer(2.0).timeout.connect(_open_socket)
