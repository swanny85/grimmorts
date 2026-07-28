class_name HotbarModel
extends RefCounted

const SLOT_COUNT := 10
const KEY_LABELS := ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

var _slots: Array[Dictionary] = []


func _init() -> void:
	clear_all()


func configure_default(abilities: Array) -> void:
	clear_all()
	for index in mini(abilities.size(), SLOT_COUNT):
		var ability_value: Variant = abilities[index]
		if ability_value is Dictionary:
			_slots[index] = (ability_value as Dictionary).duplicate(true)


func ability_at(index: int) -> Dictionary:
	if index < 0 or index >= SLOT_COUNT:
		return {}
	return _slots[index].duplicate(true)


func assign(index: int, ability: Dictionary, source_index := -1) -> void:
	if index < 0 or index >= SLOT_COUNT or ability.is_empty():
		return
	var incoming := ability.duplicate(true)
	if source_index >= 0 and source_index < SLOT_COUNT and source_index != index:
		var displaced := _slots[index]
		_slots[index] = incoming
		_slots[source_index] = displaced
	else:
		_slots[index] = incoming


func clear(index: int) -> void:
	if index >= 0 and index < SLOT_COUNT:
		_slots[index] = {}


func clear_all() -> void:
	_slots.clear()
	for _index in SLOT_COUNT:
		_slots.append({})


func key_label(index: int) -> String:
	return KEY_LABELS[index] if index >= 0 and index < SLOT_COUNT else ""


func snapshot() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for ability in _slots:
		result.append(ability.duplicate(true))
	return result
