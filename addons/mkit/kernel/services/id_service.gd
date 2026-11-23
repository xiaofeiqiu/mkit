class_name IdService
extends RefCounted
## Generates independent, persistable sequences for instance prefixes.

## Registry key for projects opting into persistent instance IDs.
const SERVICE_ID: String = "ids"
var _counters: Dictionary = {}


## Allocate one identifier and advance only the requested prefix.
func next_id(prefix: String) -> String:
	var current: int = _counters.get(prefix, 0)
	if prefix.strip_edges().is_empty() or current >= SaveData.MAX_SAFE_INT:
		return ""
	_counters[prefix] = current + 1
	return "%s_%d" % [prefix, current + 1]


## Copy all last-issued counters into a profile save.
func to_save_data() -> Dictionary:
	return _counters.duplicate()


## Check each counter before restoring any of them.
func validate_save_data(data: Dictionary) -> Array[String]:
	for prefix in data:
		if typeof(prefix) != TYPE_STRING or prefix.strip_edges().is_empty() or SaveData.read_int(data[prefix], 0) == null:
			return ["Invalid ID counter: %s" % prefix]
	return []


## Restore a validated snapshot, replacing any in-memory counters.
func from_save_data(data: Dictionary) -> void:
	_counters.clear()
	for prefix in data:
		_counters[prefix] = int(data[prefix])
