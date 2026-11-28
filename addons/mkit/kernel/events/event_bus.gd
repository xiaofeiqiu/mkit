class_name EventBus
extends RefCounted
## Synchronous application/simulation subscription, cache and dispatch mechanism.
## Simulation construction binds one clock and one local ID sequence permanently.
## Application EventService owns its internal bus and uses the same dispatch path.

## Wildcard subscription key; it cannot be published as a simulation event type.
const ANY_EVENT: String = "*"
## Reserved top-level key injected only by simulation publication.
const _SIM_TIME_KEY: String = "sim_time_ms"

class Registration:
	extends RefCounted
	var event_type: String
	var callback: Callable
	var active: bool = true

	func _init(type: String, listener: Callable) -> void:
		event_type = type
		callback = listener

var _subscribers: Dictionary = {}
var _recent_events: Array[DomainEvent] = []
var _notification: Callable
var _clock: SimulationClock
var _ids: IdSequence
var _simulation_mode: bool = false
var _closed: bool = false
var _publication_depth: int = 0
var _max_recent_events: int = 100

## True after irreversible close.
var is_closed: bool:
	get:
		return _closed
	set(_value):
		push_error("EventBus.is_closed is read-only")

## Maximum cached event count. Reducing it trims immediately; zero disables caching.
var max_recent_events: int:
	get:
		return _max_recent_events
	set(value):
		if not _require_open():
			return
		if value < 0:
			push_error("EventBus: negative cache limit")
			return
		_max_recent_events = value
		_trim_cache()

## Simulation history is returned as independent event and value-payload snapshots.
var recent_events: Array[DomainEvent]:
	get:
		var snapshots: Array[DomainEvent] = []
		if _simulation_mode:
			for event in _recent_events:
				snapshots.append(_copy_event(event))
		else:
			snapshots.assign(_recent_events)
		return snapshots
	set(_value):
		push_error("EventBus.recent_events is read-only")


func _init(clock: SimulationClock = null, ids: IdSequence = null, application_notification: Callable = Callable()) -> void:
	_simulation_mode = clock != null or ids != null
	if _simulation_mode:
		if clock == null or ids == null or clock.is_closed or ids.is_closed or not application_notification.is_null():
			push_error("EventBus: invalid simulation ownership")
			close()
			return
		_clock = clock
		_ids = ids
	else:
		_notification = application_notification


## Publish a simulation event using only the bound clock and local IDs.
## True means the event was accepted; closing during dispatch can stop later listeners.
## Invalid input consumes no ID and changes neither cache nor subscriptions.
func emit_event(event_type: String, source_id: String = "", target_id: String = "", payload: Dictionary = {}) -> bool:
	if not _require_open():
		return false
	if not _simulation_mode or _clock == null or _clock.is_closed or _ids == null or _ids.is_closed:
		push_error("EventBus: no live simulation metadata owner")
		return false
	if event_type.is_empty() or event_type == ANY_EVENT:
		push_error("EventBus: invalid simulation event type")
		return false
	for key: Variant in payload:
		if (typeof(key) == TYPE_STRING or typeof(key) == TYPE_STRING_NAME) and String(key) == _SIM_TIME_KEY:
			push_error("EventBus: sim_time_ms is reserved")
			return false
	var copied: Variant = _copy_payload(payload)
	if copied == null:
		push_error("EventBus: simulation payload must be finite acyclic value data")
		return false
	var now: int = _clock.now_ms
	var id: String = _ids.next_id("event")
	if id.is_empty():
		push_error("EventBus: local event ID allocation failed")
		return false
	copied[_SIM_TIME_KEY] = now
	var event := DomainEvent.create_at(event_type, source_id, target_id, copied, id, float(now) / 1000.0)
	_dispatch_event(event)
	return true


## Subscribe a valid Callable with exactly one effective unbound event argument.
## Bound Callables are supported; the argument must accept DomainEvent.
## Duplicate registration of the same Callable for a type is a no-op.
func subscribe(event_type: String, callable: Callable) -> void:
	if not _require_open():
		return
	if event_type.is_empty() or not callable.is_valid():
		push_warning("EventBus.subscribe: invalid event_type or callable")
		return
	if not _valid_listener(callable):
		push_error("EventBus.subscribe: listener must accept exactly one unbound event argument")
		return
	if _find_registration(event_type, callable) != null:
		return
	var group: Array = _subscribers.get(event_type, [])
	group.append(Registration.new(event_type, callable))
	_subscribers[event_type] = group


## Retire the current registration immediately. Re-subscription creates a new identity.
func unsubscribe(event_type: String, callable: Callable) -> void:
	if not _require_open():
		return
	var registration := _find_registration(event_type, callable)
	if registration != null:
		_remove_registration(registration)


## True only while the listener is registered for this event type.
func is_subscribed(event_type: String, callable: Callable) -> bool:
	return not _closed and _find_registration(event_type, callable) != null


## True throughout synchronous dispatch, including native notification, nested
## publication, and any remaining active callback after logical close.
func is_publishing() -> bool:
	return _publication_depth > 0


## Number of registrations, including separate precise and wildcard registrations.
func get_subscription_count() -> int:
	var count: int = 0
	for group: Array in _subscribers.values():
		count += group.size()
	return count


## Permanently close the bus, stopping subsequent controlled delivery and releasing references.
func close() -> void:
	if _closed:
		return
	_closed = true
	for group: Array in _subscribers.values():
		for registration: Registration in group:
			registration.active = false
			registration.callback = Callable()
	_subscribers.clear()
	_recent_events.clear()
	_notification = Callable()
	_clock = null
	_ids = null


func _require_open() -> bool:
	if _closed:
		push_error("EventBus: bus is closed")
		return false
	return true


func _valid_listener(callback: Callable) -> bool:
	return callback.is_valid() and callback.get_argument_count() == 1


func _find_registration(event_type: String, callable: Callable) -> Registration:
	var group: Array = _subscribers.get(event_type, [])
	for registration: Registration in group:
		if registration.callback == callable:
			return registration
	return null


func _remove_registration(registration: Registration) -> void:
	var group: Array = _subscribers.get(registration.event_type, [])
	group.erase(registration)
	registration.active = false
	registration.callback = Callable()
	if group.is_empty():
		_subscribers.erase(registration.event_type)


func _trim_cache() -> void:
	while _recent_events.size() > _max_recent_events:
		_recent_events.pop_front()


func _dispatch_event(event: DomainEvent) -> void:
	if not _require_open():
		return
	_publication_depth += 1
	# Freeze both groups before notification. Retired registration identities cannot
	# rejoin a snapshot, even if their original Callable was immediately re-subscribed.
	var snapshot: Array = []
	snapshot.append_array(_subscribers.get(event.event_type, []))
	if event.event_type != ANY_EVENT:
		snapshot.append_array(_subscribers.get(ANY_EVENT, []))
	_recent_events.append(event)
	_trim_cache()
	if _notification.is_valid():
		_notification.call(event)
	var delivered: Array[Callable] = []
	for registration: Registration in snapshot:
		if _closed:
			break
		if not registration.active:
			continue
		var callback: Callable = registration.callback
		if not _valid_listener(callback):
			_remove_registration(registration)
			continue
		if delivered.has(callback):
			continue
		delivered.append(callback)
		callback.call(_copy_event(event) if _simulation_mode else event)
	_publication_depth -= 1


func _copy_event(event: DomainEvent) -> DomainEvent:
	return DomainEvent.create_at(event.event_type, event.source_id, event.target_id, _copy_payload(event.payload), event.event_id, event.timestamp)


func _frame(source: Variant, dest: Variant) -> Dictionary:
	return {
		"source": source,
		"dest": dest,
		"keys": source.keys() if source is Dictionary else [],
		"index": 0,
	}


# Walk containers iteratively, checking reference identity only along the active path.
# Repeated acyclic references are allowed and copied independently; a cycle is rejected.
# This avoids recursive GDScript calls and Dictionary/Array.duplicate(true) on cyclic data.
func _copy_payload(payload: Dictionary) -> Variant:
	var result: Dictionary = {}
	var stack: Array[Dictionary] = [_frame(payload, result)]
	while not stack.is_empty():
		var frame: Dictionary = stack.back()
		var source: Variant = frame["source"]
		var dest: Variant = frame["dest"]
		var index: int = frame["index"]
		var dictionary: bool = source is Dictionary
		if index >= source.size():
			stack.pop_back()
			continue
		var key: Variant = frame["keys"][index] if dictionary else index
		if dictionary and typeof(key) != TYPE_STRING and typeof(key) != TYPE_STRING_NAME:
			return null
		var value: Variant = source[key]
		frame["index"] = index + 1
		var copied: Variant = value
		var nested: bool = false
		match typeof(value):
			TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_STRING_NAME:
				pass
			TYPE_FLOAT:
				if not is_finite(float(value)):
					return null
			TYPE_ARRAY, TYPE_DICTIONARY:
				for ancestor: Dictionary in stack:
					if is_same(value, ancestor["source"]):
						return null
				copied = {} if value is Dictionary else []
				nested = true
			_:
				return null
		if dictionary:
			dest[key] = copied
		else:
			dest.append(copied)
		if nested:
			stack.append(_frame(value, copied))
	return result
