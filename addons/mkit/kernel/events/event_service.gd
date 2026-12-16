class_name EventService
extends Node
## Application event adapter. The internal EventBus owns the cache and registrations.
## Application notification and event identity are retained. Registry shutdown must not
## physically free this Node during an active synchronous publication.

## Native application notification, before controlled precise/wildcard listeners.
signal domain_event_emitted(event: DomainEvent)
## Core module registry key.
const SERVICE_ID: String = "events"
## Wildcard subscription key.
const ANY_EVENT: String = EventBus.ANY_EVENT

var _bus: EventBus

## Original application cache array and DomainEvent identities, for existing callers.
var recent_events: Array[DomainEvent]:
	get:
		return _bus._recent_events if _bus != null else []
	set(value):
		if _bus == null:
			push_error("EventService: service is closed")
			return
		_bus._recent_events = value
		_bus._trim_cache()

## Application cache limit, delegated to its bus.
var max_recent_events: int:
	get:
		return _bus.max_recent_events if _bus != null else 0
	set(value):
		if _bus == null:
			push_error("EventService: service is closed")
			return
		_bus.max_recent_events = value


func _init() -> void:
	_bus = EventBus.new(null, null, _notify_application)


## Publish the original application event synchronously, including nested publications.
func emit_domain_event(event: DomainEvent) -> void:
	if _bus == null:
		push_error("EventService: service is closed")
		return
	if event == null:
		push_warning("EventService.emit_domain_event: event is null")
		return
	_bus._dispatch_event(event)


## Construct and publish using the legacy application metadata factory.
func emit_event(event_type: String, source_id: String = "", target_id: String = "", payload: Dictionary = {}) -> void:
	if _bus == null:
		push_error("EventService: service is closed")
		return
	emit_domain_event(DomainEvent.create(event_type, source_id, target_id, payload))


## True throughout synchronous publication by this service, including native
## notification, precise and wildcard listeners and nested dispatch. False after
## shutdown. Other buses, external signal emission and deferred work do not count.
func is_publishing() -> bool:
	return _bus != null and _bus.is_publishing()


## Register a controlled callback for an event type.
func subscribe(event_type: String, callable: Callable) -> void:
	if _bus == null:
		push_error("EventService: service is closed")
		return
	_bus.subscribe(event_type, callable)


## Retire a controlled callback registration.
func unsubscribe(event_type: String, callable: Callable) -> void:
	if _bus == null:
		push_error("EventService: service is closed")
		return
	_bus.unsubscribe(event_type, callable)


## Query registration without changing state.
func is_subscribed(event_type: String, callable: Callable) -> bool:
	return _bus != null and _bus.is_subscribed(event_type, callable)


## Return the current number of controlled registrations; zero after shutdown.
func get_subscription_count() -> int:
	return _bus.get_subscription_count() if _bus != null else 0


func _notify_application(event: DomainEvent) -> void:
	domain_event_emitted.emit(event)


func _services_shutdown_blocker() -> String:
	return "event publication is in progress" if is_publishing() else ""


func _on_services_shutdown() -> void:
	if is_publishing():
		push_error("EventService: cannot shut down during publication")
		return
	if _bus != null:
		_bus.close()
		_bus = null
