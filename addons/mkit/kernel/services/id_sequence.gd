class_name IdSequence
extends RefCounted
## Independent persistable ID counters; local IDs are unique only within this owner.
## Explicitly close the owner when its lifetime ends; no state can be restored after close.

var _counters: Dictionary = {}
var _closed: bool = false

## True once this sequence has been permanently closed.
var is_closed: bool:
	get:
		return _closed
	set(_value):
		push_error("IdSequence.is_closed is read-only")


## Irreversibly close this sequence and clear all counters.
func close() -> void:
	if _closed:
		return
	_closed = true
	_counters.clear()


func _require_open() -> bool:
	if _closed:
		push_error("IdSequence: container is closed")
		return false
	return true


# Read-only availability for framework operations that must stop before allocation.
func _can_allocate(prefix: String) -> bool:
	return not _closed and not prefix.strip_edges().is_empty() and _counters.get(prefix, 0) < SaveData.MAX_SAFE_INT


## Allocate one identifier and advance only the requested prefix.
func next_id(prefix: String) -> String:
	if not _require_open() or not _can_allocate(prefix):
		return ""
	var current: int = _counters.get(prefix, 0)
	_counters[prefix] = current + 1
	return "%s_%d" % [prefix, current + 1]


## Copy all last-issued counters into a profile save.
func to_save_data() -> Dictionary:
	if not _require_open():
		return {}
	return _counters.duplicate()


## Check each counter before restoring any of them.
func validate_save_data(data: Dictionary) -> Array[String]:
	if not _require_open():
		return ["IdSequence: container is closed"]
	for prefix in data:
		if typeof(prefix) != TYPE_STRING or prefix.strip_edges().is_empty() or SaveData.read_int(data[prefix], 0) == null:
			return ["Invalid ID counter: %s" % prefix]
	return []


## Restore a validated snapshot, replacing any in-memory counters.
func from_save_data(data: Dictionary) -> void:
	if not _require_open():
		return
	_counters.clear()
	for prefix in data:
		_counters[prefix] = int(data[prefix])
