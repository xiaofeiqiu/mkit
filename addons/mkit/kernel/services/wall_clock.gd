class_name WallClock
extends RefCounted
## Application wall time in integer Unix seconds, independent of gameplay time.
## Tests may inject an integer or a zero-argument Callable.
## Consumers must reject -1 before using time for persistence or rewards.

## Core module registry key.
const SERVICE_ID: String = "wall_clock"
var _override: Variant = null


## Return real wall time or evaluate the injected source at each query.
## An invalid or freed callback reports an error and returns -1, without a system-time fallback.
func now_unix() -> int:
	if _override == null:
		return int(Time.get_unix_time_from_system())
	var value: Variant = _override
	if value is Callable:
		var source: Callable = value
		if not source.is_valid() or source.get_argument_count() != 0:
			push_error("WallClock: invalid override callback")
			return -1
		value = source.call()
	if typeof(value) != TYPE_INT or value < 0:
		push_error("WallClock: override must return nonnegative integer Unix seconds")
		return -1
	return int(value)


## Set a nonnegative integer, a valid zero-argument Callable, or null to restore system time.
## Reject invalid input atomically, preserving the previous source.
func set_override(value_or_callable: Variant) -> bool:
	if value_or_callable == null:
		_override = null
		return true
	if typeof(value_or_callable) == TYPE_INT and value_or_callable >= 0:
		_override = value_or_callable
		return true
	if value_or_callable is Callable:
		var source: Callable = value_or_callable
		if source.is_valid() and source.get_argument_count() == 0:
			_override = source
			return true
	push_error("WallClock: invalid override")
	return false


func _on_services_shutdown() -> void:
	_override = null
