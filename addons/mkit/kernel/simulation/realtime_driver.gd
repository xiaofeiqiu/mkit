class_name RealtimeDriver
extends Node
## Translates accepted real-time frames into integer logical milliseconds.
## The owner keeps the Simulation alive. This driver holds only weak references
## and obtains exclusive advancement authority from the simulation's clock.
## The first frame and mixed pause/resume frames are intentionally discarded.
## An interrupted advance discards fractional time even at its exact target.

## Upper exclusive bound for converting a floating-point budget to a signed int64.
const _INT64_LIMIT: float = 9223372036854775808.0
## Numerical tolerance in milliseconds, only used near the next integer boundary.
const _INTEGER_EPSILON_MS: float = 0.000000001

var _simulation_ref: WeakRef
var _token: int = 0
var _speed: float = 1.0
var _remainder_ms: float = 0.0
var _revision: int = 0
var _aligned: bool = false
var _processing_frame: bool = false

## Current live binding, or null once authority was revoked or the owner was released.
var simulation: Simulation:
	get:
		var current := _referenced_simulation()
		if current == null or current.is_disposed or current.clock == null:
			return null
		return current if current.clock._driver_matches(self, _token) else null
	set(_value):
		push_error("RealtimeDriver.simulation is read-only; use bind/unbind")

## Positive finite speed multiplier; changes apply to the next accepted frame.
var speed: float:
	get:
		return _speed
	set(_value):
		push_error("RealtimeDriver.speed is read-only; use set_speed")


## Acquire a new clock binding; duplicate, competing or in-frame binding is rejected.
## Failed calls leave both clocks and this driver's existing state unchanged.
func bind(value: Simulation) -> bool:
	if _processing_frame or simulation != null or value == null or value.is_disposed or value.clock == null:
		push_error("RealtimeDriver: cannot bind simulation")
		return false
	var token: int = value.clock._bind_driver(self)
	if token == 0:
		return false
	_simulation_ref = weakref(value)
	_token = token
	_remainder_ms = 0.0
	_revision = value.clock.pause_revision
	_aligned = false
	return true


## Immediately revoke authority and clear the local frame budget. Does not dispose the owner.
func unbind() -> void:
	var current := _referenced_simulation()
	var token: int = _token
	_clear_binding()
	if current != null and current.clock != null:
		current.clock._unbind_driver(self, token)


## True for the entire admitted _process call, including old-binding exit writes.
## Unlike Node.is_processing(), this reports active execution, not process enablement.
func is_processing_frame() -> bool:
	return _processing_frame


## Accept only finite positive speed multipliers outside an active process.
## Pause through the clock's reason set; trusted unbind remains immediately available.
func set_speed(multiplier: float) -> bool:
	if _processing_frame:
		push_error("RealtimeDriver: cannot change speed during process")
		return false
	if not is_finite(multiplier) or multiplier <= 0.0:
		push_error("RealtimeDriver: speed must be finite and positive")
		return false
	_speed = multiplier
	return true


func _referenced_simulation() -> Simulation:
	return _simulation_ref.get_ref() as Simulation if _simulation_ref != null else null


func _clear_binding() -> void:
	_simulation_ref = null
	_token = 0
	_remainder_ms = 0.0
	_revision = 0
	_aligned = false


func _exit_tree() -> void:
	unbind()


func _process(delta: float) -> void:
	if _processing_frame:
		push_error("RealtimeDriver: reentrant frame")
		return
	_processing_frame = true
	_process_frame(delta)
	_processing_frame = false


func _process_frame(delta: float) -> void:
	var current := simulation
	if current == null:
		_clear_binding()
		return
	if not is_finite(delta) or delta < 0.0:
		push_error("RealtimeDriver: invalid frame delta")
		return
	var clock := current.clock
	var token: int = _token
	var revision: int = clock.pause_revision
	if not _aligned or clock.is_paused() or revision != _revision:
		_aligned = true
		_remainder_ms = 0.0
		_revision = revision
		return
	var total: float = delta * _speed * 1000.0 + _remainder_ms
	if not is_finite(total) or total < 0.0 or total >= _INT64_LIMIT:
		push_error("RealtimeDriver: frame budget overflow")
		return
	var whole: float = floorf(total)
	var fraction: float = total - whole
	if fraction >= 1.0 - _INTEGER_EPSILON_MS:
		whole += 1.0
		fraction = 0.0
	if whole >= _INT64_LIMIT:
		push_error("RealtimeDriver: frame budget overflow")
		return
	var budget: int = int(whole)
	if not clock._can_add(clock.now_ms, budget):
		push_error("RealtimeDriver: logical target overflow")
		return
	var advanced: int = clock._advance(budget, self, token)
	# Do not write an old frame into a revoked/disposed binding, even if the
	# returned integer happened to equal the requested budget.
	if _token != token or not clock._driver_matches(self, token) or simulation != current:
		if _token == token:
			_clear_binding()
		return
	var final_revision: int = clock.pause_revision
	# The revision can be unchanged when a valid pause request interrupted
	# the operation but could not allocate its next revision.
	if clock._interrupted or advanced != budget or final_revision != revision \
			or clock.is_paused() or clock.is_faulted():
		_remainder_ms = 0.0
	else:
		_remainder_ms = fraction
	_revision = final_revision
