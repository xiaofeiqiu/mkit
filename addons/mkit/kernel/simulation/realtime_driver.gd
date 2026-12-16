class_name RealtimeDriver
extends Node
## Translates accepted real-time frames into integer logical milliseconds.
## The owner keeps the Simulation alive. This driver holds it weakly and
## obtains exclusive advancement authority from the simulation's clock.
## Choose automatic frames with bind() or synchronous frames with bind_owner().
## Both exclude other drivers and manual advance/run_until until revoked.
## The first frame and mixed pause/resume frames are intentionally discarded.
## An interrupted advance discards fractional time even at its exact target.

## Upper exclusive bound for converting a floating-point budget to a signed int64.
const _INT64_LIMIT: float = 9223372036854775808.0
## Largest safe integer for the bounded conversion between float and int.
const _MAX_FRAME_MS: int = 9007199254740991
## Numerical tolerance in milliseconds, only used near the next integer boundary.
const _INTEGER_EPSILON_MS: float = 0.000000001

var _simulation_ref: WeakRef
var _token: int = 0
var _owner_binding: RefCounted
var _max_frame_ms: int = 0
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

## Positive finite speed multiplier, retained across bindings. Changes apply
## to the next accepted frame and preserve any accumulated fractional time.
var speed: float:
	get:
		return _speed
	set(_value):
		push_error("RealtimeDriver.speed is read-only; use set_speed")


## Acquire automatic, uncapped engine frames. Duplicate, competing or in-frame
## binding is rejected. Failure leaves both clocks and existing state unchanged.
func bind(value: Simulation) -> bool:
	return _bind(value, 0)


## Acquire exclusive, owner-submitted frames on the main thread. The fixed
## logical limit is 1 through 9007199254740991 ms. Paused clocks are allowed.
## Reject invalid limits, missing or disposed simulations, active bindings or
## frames, closed, advancing, owned, faulted or token-exhausted clocks and
## local event dispatch. Failure reports an error and returns null atomically.
## Success returns a fresh opaque capability. Sharing it grants the same authority.
## Keep the Simulation alive and unbind explicitly. Losing this reference never
## enables automatic processing. Unbind, tree exit and disposal invalidate it.
func bind_owner(value: Simulation, max_frame_ms: int) -> RefCounted:
	if max_frame_ms < 1 or max_frame_ms > _MAX_FRAME_MS:
		push_error("RealtimeDriver: invalid owner frame limit")
		return null
	if not _bind(value, max_frame_ms):
		return null
	return _owner_binding


func _bind(value: Simulation, max_frame_ms: int) -> bool:
	if _processing_frame or simulation != null or value == null or value.is_disposed or value.clock == null:
		push_error("RealtimeDriver: cannot bind simulation")
		return false
	if max_frame_ms > 0 and (value.clock.is_faulted() or value.events.is_publishing()):
		push_error("RealtimeDriver: cannot bind faulted or publishing simulation")
		return false
	var token: int = value.clock._bind_driver(self)
	if token == 0:
		return false
	_simulation_ref = weakref(value)
	_token = token
	_owner_binding = RefCounted.new() if max_frame_ms > 0 else null
	_max_frame_ms = max_frame_ms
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


## True throughout automatic or owner frame processing, including exit writes.
## Unlike Node.is_processing(), this reports active execution, not process enablement.
func is_processing_frame() -> bool:
	return _processing_frame


## Submit finite nonnegative seconds synchronously on the main thread, once per
## actual frame. Keep this Node alive through return. The owner serializes input
## and result handling, including checks of application and other external gates.
## Returns a fresh dictionary with status (String), budget_ms (int), advanced_ms
## (int) and remainder_ms (float). These measure the requested whole milliseconds,
## actual clock movement and retained fractional milliseconds, respectively.
## Without conversion or advancement the corresponding amounts are zero.
## Reentry is busy, a missing or stale capability is unauthorized, and an active
## clock or local publication is busy. These errors return three zeros.
## A sticky clock fault returns faulted before delta validation. invalid_delta
## reports an error, preserving alignment, pause revision and carry.
## aligned (first valid frame, even when paused),
## paused and mixed (pause transition) clear fractional time without advancing.
## Speed scales the input before capping it. Excess is discarded. Only the
## fraction combines with previous carry, rounding up within 1e-9 ms of a tick.
## target_overflow reports an error and the budget, preserving time and carry.
## Otherwise even a zero budget runs due tasks and the synchronous completion
## handoff. In priority order, faulted, revoked and interrupted discard carry.
## Loss of authority counts as revoked even in the completion callback.
## Interruption includes a pause request during advance (even at the target),
## a pause transition or final pause, or advancing less than budgeted.
## Only complete retains the new fraction. Inspect the original clock for fault
## details and collect any task results after all relevant synchronous stacks exit.
func advance_frame(binding: RefCounted, delta_seconds: float) -> Dictionary:
	if _processing_frame:
		push_error("RealtimeDriver: frame already in progress")
		return _receipt("busy")
	var current := simulation
	if binding == null or binding != _owner_binding or current == null:
		push_error("RealtimeDriver: unauthorized owner frame")
		return _receipt("unauthorized")
	_processing_frame = true
	var result := _process_frame(current, delta_seconds)
	_processing_frame = false
	return result


## Accept only finite positive speed multipliers outside an active frame.
## Pause through the clock's reason set. Trusted unbind remains immediately available.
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
	_owner_binding = null
	_max_frame_ms = 0
	_remainder_ms = 0.0
	_revision = 0
	_aligned = false


func _exit_tree() -> void:
	unbind()


func _process(delta: float) -> void:
	if _owner_binding != null:
		return
	if _processing_frame:
		push_error("RealtimeDriver: reentrant frame")
		return
	_processing_frame = true
	var current := simulation
	if current == null:
		_clear_binding()
	else:
		_process_frame(current, delta)
	_processing_frame = false


func _receipt(status: String, budget: int = 0, advanced: int = 0, remainder: float = 0.0) -> Dictionary:
	return {"status": status, "budget_ms": budget, "advanced_ms": advanced, "remainder_ms": remainder}


func _process_frame(current: Simulation, delta: float) -> Dictionary:
	# Keep the original components alive across synchronous disposal.
	var clock := current.clock
	var events := current.events
	if _owner_binding != null:
		if clock.is_advancing() or events.is_publishing():
			push_error("RealtimeDriver: clock or local events busy")
			return _receipt("busy")
		if clock.is_faulted():
			_remainder_ms = 0.0
			return _receipt("faulted")
	if not is_finite(delta) or delta < 0.0:
		push_error("RealtimeDriver: invalid frame delta")
		return _receipt("invalid_delta", 0, 0, _remainder_ms)
	var revision: int = clock.pause_revision
	var paused := clock.is_paused()
	if not _aligned or paused or revision != _revision:
		var status := "paused" if paused else "mixed"
		if not _aligned:
			status = "aligned"
		_aligned = true
		_remainder_ms = 0.0
		_revision = revision
		return _receipt(status)
	if _owner_binding != null:
		var accepted := _bounded_ms(delta)
		var budget := floori(accepted)
		# Adding the carry to a large whole number would erase sub-ms time.
		var fraction := (accepted - float(budget)) + _remainder_ms
		if fraction >= 1.0 - _INTEGER_EPSILON_MS:
			budget += 1
			fraction = maxf(0.0, fraction - 1.0)
		return _advance_budget(current, clock, budget, fraction)
	# Automatic frames retain the original order of floating-point operations.
	var total: float = delta * _speed * 1000.0 + _remainder_ms
	if not is_finite(total) or total < 0.0 or total >= _INT64_LIMIT:
		push_error("RealtimeDriver: frame budget overflow")
		return {}
	var whole: float = floorf(total)
	var fraction: float = total - whole
	if fraction >= 1.0 - _INTEGER_EPSILON_MS:
		whole += 1.0
		fraction = 0.0
	if whole >= _INT64_LIMIT:
		push_error("RealtimeDriver: frame budget overflow")
		return {}
	return _advance_budget(current, clock, int(whole), fraction)


func _bounded_ms(delta: float) -> float:
	var limit := float(_max_frame_ms)
	# Clip before either multiplication can overflow, even for huge finite inputs.
	if delta > 1.0 and _speed > limit / delta:
		return limit
	var scaled := delta * _speed
	if scaled > limit:
		return limit
	return minf(limit, scaled * 1000.0)


func _advance_budget(current: Simulation, clock: SimulationClock, budget: int, fraction: float) -> Dictionary:
	if not clock._can_add(clock.now_ms, budget):
		push_error("RealtimeDriver: logical target overflow")
		return _receipt("target_overflow", budget, 0, _remainder_ms)
	var token: int = _token
	var advanced: int = clock._advance(budget, self, token)
	# Completion can revoke authority or dispose the original simulation.
	var revoked := _token != token or not clock._driver_matches(self, token) or simulation != current
	var revision_changed := clock.pause_revision != _revision
	if revoked:
		if _token == token:
			_clear_binding()
	else:
		_revision = clock.pause_revision
		_remainder_ms = 0.0
	if clock.is_faulted():
		return _receipt("faulted", budget, advanced)
	if revoked:
		return _receipt("revoked", budget, advanced)
	# Revision exhaustion can interrupt a frame even at the exact target
	# without changing either the revision or the set of pause reasons.
	if clock._interrupted or advanced != budget or revision_changed or clock.is_paused():
		return _receipt("interrupted", budget, advanced)
	_remainder_ms = fraction
	return _receipt("complete", budget, advanced, fraction)
