class_name NativeApi
extends Node

signal busy_changed(busy: bool)
signal request_failed(message: String)
signal session_ready(payload: Dictionary)
signal roster_ready(payload: Dictionary)
signal character_entered(payload: Dictionary)

const API_PREFIX := "/api/native/v1"
const DEFAULT_SERVER_URL := "http://127.0.0.1:4400"

var _request: HTTPRequest
var _operation := ""
var _account_token := ""
var _server_url := ""


func _ready() -> void:
	_server_url = normalize_server_url(OS.get_environment("GRIMMORTS_SERVER_URL"))
	_request = HTTPRequest.new()
	_request.name = "NativeApiRequest"
	_request.timeout = 12.0
	add_child(_request)
	_request.request_completed.connect(_on_request_completed)


func server_url() -> String:
	return _server_url


func login(email: String, password: String) -> void:
	if is_busy():
		return
	if not is_safe_auth_url(_server_url):
		request_failed.emit(
			"Native login requires HTTPS unless the realm is on localhost."
		)
		return
	_request_json(
		"login",
		HTTPClient.METHOD_POST,
		"/session",
		{"email": email.strip_edges(), "password": password},
		false
	)


func refresh_session() -> void:
	if is_busy() or _account_token.is_empty():
		return
	_request_json("session", HTTPClient.METHOD_GET, "/session", {}, true)


func create_character(character_name: String, class_key: String) -> void:
	if is_busy() or _account_token.is_empty():
		return
	_request_json(
		"create_character",
		HTTPClient.METHOD_POST,
		"/characters",
		{"character": {"name": character_name.strip_edges(), "class_key": class_key}},
		true
	)


func enter_character(character_id: String) -> void:
	if is_busy() or _account_token.is_empty() or character_id.is_empty():
		return
	_request_json(
		"enter_character",
		HTTPClient.METHOD_POST,
		"/characters/%s/enter" % character_id.uri_encode(),
		{},
		true
	)


func logout() -> void:
	if is_busy() or _account_token.is_empty():
		_account_token = ""
		return
	_request_json("logout", HTTPClient.METHOD_DELETE, "/session", {}, true)


func is_busy() -> bool:
	return not _operation.is_empty()


static func normalize_server_url(value: String) -> String:
	var result := value.strip_edges()
	if result.is_empty():
		result = DEFAULT_SERVER_URL
	if result.begins_with("ws://"):
		result = "http://" + result.trim_prefix("ws://")
	elif result.begins_with("wss://"):
		result = "https://" + result.trim_prefix("wss://")
	elif not result.begins_with("http://") and not result.begins_with("https://"):
		result = "http://" + result
	while result.ends_with("/"):
		result = result.trim_suffix("/")
	return result


static func is_safe_auth_url(value: String) -> bool:
	var normalized := normalize_server_url(value)
	if normalized.begins_with("https://"):
		return true
	if not normalized.begins_with("http://"):
		return false
	var authority_parts := normalized.trim_prefix("http://").split("/", false, 1)
	if authority_parts.is_empty():
		return false
	var authority := authority_parts[0]
	var host := ""
	if authority.begins_with("[") and authority.contains("]"):
		host = authority.get_slice("]", 0) + "]"
	else:
		host = authority.get_slice(":", 0)
	return host.to_lower() in ["127.0.0.1", "localhost", "[::1]"]


static func decode_response(result: int, response_code: int, body: PackedByteArray) -> Dictionary:
	if result != HTTPRequest.RESULT_SUCCESS:
		return {
			"ok": false,
			"status": response_code,
			"payload": {},
			"message": "Could not reach the Grimmorts realm.",
		}

	var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
	if not parsed is Dictionary:
		return {
			"ok": false,
			"status": response_code,
			"payload": {},
			"message": "The realm returned an unreadable response.",
		}

	var payload := parsed as Dictionary
	if response_code < 200 or response_code >= 300:
		var error: Dictionary = payload.get("error", {})
		return {
			"ok": false,
			"status": response_code,
			"payload": payload,
			"message": String(error.get("message", "The realm rejected that request.")),
		}

	return {
		"ok": true,
		"status": response_code,
		"payload": payload,
		"message": "",
	}


func _request_json(
	operation: String,
	method: HTTPClient.Method,
	path: String,
	payload: Dictionary,
	authenticated: bool
) -> void:
	if is_busy():
		return

	_operation = operation
	busy_changed.emit(true)
	var headers := PackedStringArray([
		"Accept: application/json",
		"Content-Type: application/json",
	])
	if authenticated:
		headers.append("Authorization: Bearer %s" % _account_token)
	var body := "" if method == HTTPClient.METHOD_GET else JSON.stringify(payload)
	var error := _request.request(_server_url + API_PREFIX + path, headers, method, body)
	if error != OK:
		_finish_with_error("The native request could not be started.")


func _on_request_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray
) -> void:
	var operation := _operation
	_operation = ""
	busy_changed.emit(false)
	var response := decode_response(result, response_code, body)
	if not bool(response.get("ok", false)):
		if response_code == 401:
			_account_token = ""
		request_failed.emit(String(response.get("message", "Authentication expired.")))
		return

	var payload: Dictionary = response.get("payload", {})
	match operation:
		"login":
			var session: Dictionary = payload.get("session", {})
			_account_token = String(session.get("token", ""))
			if _account_token.is_empty():
				request_failed.emit("The realm did not return an account session.")
			else:
				session_ready.emit(payload)
		"session":
			session_ready.emit(payload)
		"create_character":
			roster_ready.emit(payload)
		"enter_character":
			character_entered.emit(payload)
		"logout":
			_account_token = ""


func _finish_with_error(message: String) -> void:
	_operation = ""
	busy_changed.emit(false)
	request_failed.emit(message)
