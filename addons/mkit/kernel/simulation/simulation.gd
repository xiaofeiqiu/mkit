class_name Simulation
extends RefCounted
## A single isolated simulation owner. Fixed components are created together.
## The caller owns the lifetime and must explicitly dispose before discarding it.
## A disposed instance cannot be restored or rebound.

var _clock: SimulationClock
var _random: RandomStreams
var _events: EventBus
var _ids: IdSequence
var _disposed: bool = false

## Instance-local logical time; null after disposal.
var clock: SimulationClock:
	get:
		return _clock
	set(_value):
		push_error("Simulation.clock is read-only")

## Instance-local deterministic RNG container; null after disposal.
var random: RandomStreams:
	get:
		return _random
	set(_value):
		push_error("Simulation.random is read-only")

## Instance-local event bus; null after disposal.
var events: EventBus:
	get:
		return _events
	set(_value):
		push_error("Simulation.events is read-only")

## Instance-local ID sequence; null after disposal.
var ids: IdSequence:
	get:
		return _ids
	set(_value):
		push_error("Simulation.ids is read-only")

## True after disposal; the instance cannot be reused.
var is_disposed: bool:
	get:
		return _disposed
	set(_value):
		push_error("Simulation.is_disposed is read-only")


func _init(seed: int, max_tasks_per_time_ms: int = 10000) -> void:
	_clock = SimulationClock.new(max_tasks_per_time_ms)
	if _clock.is_closed:
		_disposed = true
		_clock = null
		return
	_random = RandomStreams.new(seed)
	_ids = IdSequence.new()
	_events = EventBus.new(_clock, _ids)


## Revoke time authority, retire tasks, close all containers and release owned references.
## The currently executing user callback returns naturally. Idempotent.
func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	_clock._close()
	_events.close()
	_random.close()
	_ids.close()
	_clock = null
	_events = null
	_random = null
	_ids = null
