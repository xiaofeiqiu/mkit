extends GutTest
## Explicit owner frames use the real driver, clock and local event bus.

const MAX_LIMIT := 9007199254740991
const MAX_TIME := 9223372036854775807

var driver: RealtimeDriver
var sim: Simulation
var clock: SimulationClock
var binding: RefCounted


func before_each() -> void:
	driver = RealtimeDriver.new()
	add_child_autofree(driver)
	_new_simulation()


func after_each() -> void:
	driver.unbind()
	sim.dispose()
	sim = null
	binding = null


func _new_simulation(cap: int = 10000) -> void:
	if sim != null:
		driver.unbind()
		sim.dispose()
	sim = Simulation.new(42, cap)
	clock = sim.clock


func _align(limit: int = 100, start: int = 0) -> void:
	binding = driver.bind_owner(sim, limit)
	assert_not_null(binding)
	_frame(25, "aligned", 0, 0, 0.0, start)


func _check(receipt: Dictionary, status: String, budget: int, advanced: int, carry: float) -> void:
	assert_eq(receipt.size(), 4)
	assert_eq(receipt.status, status)
	assert_eq(receipt.budget_ms, budget)
	assert_eq(receipt.advanced_ms, advanced)
	assert_typeof(receipt.remainder_ms, TYPE_FLOAT)
	if carry == 0.0:
		assert_true(receipt.remainder_ms == 0.0, "exact zero carry")
	else:
		assert_almost_eq(receipt.remainder_ms, carry, 1e-9)


# Literal expectations are independent of both the receipt and the clock.
func _frame(ms: float, status: String, budget: int, advanced: int, carry: float, now: int) -> Dictionary:
	var receipt := driver.advance_frame(binding, ms / 1000.0)
	_check(receipt, status, budget, advanced, carry)
	assert_eq(clock.now_ms, now)
	assert_false(clock.is_advancing())
	assert_false(driver.is_processing_frame())
	return receipt


func _reject(key: RefCounted) -> void:
	_check(driver.advance_frame(key, NAN), "unauthorized", 0, 0, 0.0)
	assert_push_error("RealtimeDriver: unauthorized owner frame")


func test_of_01_authority_is_exclusive_and_fresh_per_binding() -> void:
	for limit: int in [0, -1, MAX_LIMIT + 1]:
		assert_null(driver.bind_owner(sim, limit))
		assert_push_error("RealtimeDriver: invalid owner frame limit")
	var other := Simulation.new(13)
	other.dispose()
	assert_null(driver.bind_owner(other, 1))
	assert_push_error("RealtimeDriver: cannot bind simulation")
	assert_null(driver.bind_owner(null, 1))
	assert_push_error("RealtimeDriver: cannot bind simulation")
	assert_eq(clock._last_binding_token, 0)
	binding = driver.bind_owner(sim, 100)
	assert_not_null(binding)
	assert_null(driver.bind_owner(sim, 5))
	assert_push_error("RealtimeDriver: cannot bind simulation")
	var competitor := RealtimeDriver.new()
	add_child_autofree(competitor)
	assert_null(competitor.bind_owner(sim, 2))
	assert_push_error("SimulationClock: cannot acquire driver authority")
	assert_false(competitor.bind(sim))
	assert_push_error("SimulationClock: cannot acquire driver authority")
	assert_eq(clock.advance(1), 0)
	assert_push_error("SimulationClock: advance without current driver authority")
	assert_eq(clock.run_until(func() -> bool: return true, 1, 1), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: run_until without current driver authority")
	other = Simulation.new(15)
	var foreign := competitor.bind_owner(other, 100)
	assert_not_null(foreign)
	_reject(null)
	_reject(RefCounted.new())
	_reject(foreign)
	_check(competitor.advance_frame(binding, 1.0), "unauthorized", 0, 0, 0.0)
	assert_push_error("RealtimeDriver: unauthorized owner frame")
	_check(competitor.advance_frame(foreign, 1.0), "aligned", 0, 0, 0.0)
	assert_eq(other.clock.now_ms, 0)
	assert_eq(clock._last_binding_token, 1)
	_frame(25, "aligned", 0, 0, 0.0, 0)
	_frame(0.75, "complete", 0, 0, 0.75, 0)
	_reject(foreign)
	assert_false(driver.bind(other))
	assert_push_error("RealtimeDriver: cannot bind simulation")
	_frame(99.25, "complete", 100, 100, 0.0, 100)
	var previous := binding
	driver.unbind()
	assert_eq(clock.advance(1), 1)
	assert_true(driver.set_speed(2.0))
	binding = driver.bind_owner(sim, 10)
	assert_not_same(previous, binding)
	_reject(previous)
	_frame(5, "aligned", 0, 0, 0.0, 101)
	_frame(3, "complete", 6, 6, 0.0, 107)
	competitor.unbind()
	other.dispose()


func test_of_01_failed_acquisition_does_not_consume_the_last_token() -> void:
	clock._last_binding_token = MAX_TIME - 1
	clock.at(0, func() -> void:
		assert_null(driver.bind_owner(sim, 100))
		assert_push_error("SimulationClock: cannot acquire driver authority")
	)
	assert_eq(clock.advance(1), 1)
	assert_eq(clock._last_binding_token, MAX_TIME - 1)
	_align(100, 1)
	driver.unbind()
	assert_null(driver.bind_owner(sim, 100))
	assert_push_error("SimulationClock: cannot acquire driver authority")
	assert_null(driver.simulation)
	assert_eq(clock.advance(1), 1)
	clock._close()
	assert_null(driver.bind_owner(sim, 100))
	assert_push_error("SimulationClock: cannot acquire driver authority")


func test_of_01_released_or_disposed_owner_loses_authority() -> void:
	var released := Simulation.new(12)
	var weak: WeakRef = weakref(released)
	var old := driver.bind_owner(released, 1)
	assert_not_null(old)
	released = null
	assert_null(weak.get_ref())
	assert_null(driver.simulation)
	_reject(old)
	_align()
	sim.dispose()
	assert_null(driver.simulation)
	_reject(binding)
	_new_simulation()
	assert_true(driver.bind(sim))
	_reject(binding)
	driver._process(0.2)
	driver._process(0.2)
	assert_eq(clock.now_ms, 200, "automatic binding is again uncapped")


func test_of_02_automatic_binding_rejects_owner_input_even_during_advance() -> void:
	assert_true(driver.bind(sim))
	_reject(null)
	_reject(RefCounted.new())
	clock.at(1, func() -> void:
		_check(driver.advance_frame(null, NAN), "busy", 0, 0, 0.0)
		assert_push_error("RealtimeDriver: frame already in progress")
		assert_true(driver.is_processing_frame())
	)
	driver._process(0.02)
	assert_eq(clock.now_ms, 0)
	driver._process(0.02)
	assert_eq(clock.now_ms, 20)


func test_of_02_losing_capability_never_enables_automatic_processing() -> void:
	var lost := driver.bind_owner(sim, 10)
	assert_not_null(lost)
	lost = null
	driver._process(0.5)
	driver._process(0.5)
	assert_eq(clock.now_ms, 0)
	assert_same(driver.simulation, sim)
	assert_eq(clock.advance(1), 0)
	assert_push_error("SimulationClock: advance without current driver authority")
	driver.unbind()
	driver.set_process(false)
	_align()
	_frame(3.5, "complete", 3, 3, 0.5, 3)


func test_of_03_cap_discards_excess_and_receipts_are_independent() -> void:
	_align()
	var first := _frame(10.75, "complete", 10, 10, 0.75, 10)
	var second := _frame(250.75, "complete", 100, 100, 0.75, 110)
	second.remainder_ms = 20.0
	second.status = "tampered"
	_frame(0.25, "complete", 1, 1, 0.0, 111)
	_frame(0, "complete", 0, 0, 0.0, 111)
	_check(first, "complete", 10, 10, 0.75)
	_new_simulation()
	_align()
	_frame(99.75, "complete", 99, 99, 0.75, 99)
	_frame(100, "complete", 100, 100, 0.75, 199)
	_frame(100.25, "complete", 100, 100, 0.75, 299)
	_frame(0.25, "complete", 1, 1, 0.0, 300)


func test_of_04_scale_before_cap_without_overflow_or_losing_fraction() -> void:
	_align()
	_frame(0.75, "complete", 0, 0, 0.75, 0)
	assert_true(driver.set_speed(0.25))
	_frame(250, "complete", 63, 63, 0.25, 63)
	assert_true(driver.set_speed(2.0))
	_frame(75, "complete", 100, 100, 0.25, 163)
	_new_simulation()
	assert_true(driver.set_speed(1.0))
	_align(1)
	_check(driver.advance_frame(binding, 1e308), "complete", 1, 1, 0.0)
	assert_eq(clock.now_ms, 1)
	assert_true(driver.set_speed(1e308))
	_check(driver.advance_frame(binding, 1e308), "complete", 1, 1, 0.0)
	assert_eq(clock.now_ms, 2)
	_check(driver.advance_frame(binding, 0.5), "complete", 1, 1, 0.0)
	assert_eq(clock.now_ms, 3)
	_new_simulation()
	assert_true(driver.set_speed(1.0))
	_align(MAX_LIMIT)
	_frame(0.75, "complete", 0, 0, 0.75, 0)
	_check(driver.advance_frame(binding, 1e308), "complete", MAX_LIMIT, MAX_LIMIT, 0.75)
	assert_eq(clock.now_ms, MAX_LIMIT)
	# A huge input alone must not saturate before applying a tiny multiplier.
	assert_true(driver.set_speed(1e-300))
	_check(driver.advance_frame(binding, 1e298), "complete", 10, 10, 0.75)
	assert_eq(clock.now_ms, MAX_LIMIT + 10)


func test_of_05_paused_and_mixed_frames_drop_time_without_draining() -> void:
	for between_frames: bool in [false, true]:
		_new_simulation()
		_align()
		_frame(10.75, "complete", 10, 10, 0.75, 10)
		var calls: Array[String] = []
		clock.at(10, func() -> void: calls.append("task"))
		assert_true(clock.connect_advance_completed(func() -> void: calls.append("done")))
		clock.pause(&"menu")
		if not between_frames:
			clock.pause(&"focus")
			_frame(90, "paused", 0, 0, 0.0, 10)
			clock.resume(&"focus")
			_frame(20, "paused", 0, 0, 0.0, 10)
		clock.resume(&"menu")
		_frame(70 if between_frames else 80, "mixed", 0, 0, 0.0, 10)
		assert_true(calls.is_empty())
		_frame(16.5, "complete", 16, 16, 0.5, 26)
		_frame(16.5, "complete", 17, 17, 0.0, 43)
		assert_eq(calls, ["task", "done", "done"] as Array[String])


func test_of_05_alignment_precedes_pause() -> void:
	clock.pause(&"menu")
	_align()
	_frame(0, "paused", 0, 0, 0.0, 0)
	clock.resume(&"menu")
	_frame(1, "mixed", 0, 0, 0.0, 0)
	_frame(1, "complete", 1, 1, 0.0, 1)


func test_of_06_interrupt_at_or_before_target_then_drain_zero_frame() -> void:
	for exhausted: bool in [false, true]:
		for budget: int in [10, 50]:
			_new_simulation()
			if exhausted:
				clock._pause_revision = MAX_TIME
			_align()
			var calls: Array[String] = []
			clock.at(10, func() -> void:
				calls.append("first")
				clock.pause(&"choice")
				if not exhausted:
					clock.resume(&"choice")
			)
			clock.at(10, func() -> void: calls.append("second"))
			assert_true(clock.connect_advance_completed(func() -> void: calls.append("done")))
			_frame(budget + 0.25, "interrupted", budget, 10, 0.0, 10)
			if exhausted:
				assert_push_error("SimulationClock: pause revision exhausted")
			assert_false(clock.is_paused())
			assert_false(clock.is_faulted())
			assert_eq(calls, ["first", "done"] as Array[String])
			assert_eq(clock.next_due_ms(), 10)
			_frame(0, "complete", 0, 0, 0.0, 10)
			assert_eq(calls, ["first", "done", "second", "done"] as Array[String])
			assert_eq(clock.next_due_ms(), -1)


func test_of_07_invalid_deltas_preserve_alignment_revision_and_carry() -> void:
	binding = driver.bind_owner(sim, 100)
	var calls: Array[String] = []
	clock.at(0, func() -> void: calls.append("task"))
	assert_true(clock.connect_advance_completed(func() -> void: calls.append("done")))
	for invalid: float in [-1.0, NAN, INF, -INF]:
		_frame(invalid, "invalid_delta", 0, 0, 0.0, 0)
		assert_push_error("RealtimeDriver: invalid frame delta")
	_frame(25, "aligned", 0, 0, 0.0, 0)
	assert_true(calls.is_empty())
	_frame(0.75, "complete", 0, 0, 0.75, 0)
	clock.pause(&"menu")
	clock.resume(&"menu")
	for invalid: float in [-1.0, NAN, INF, -INF]:
		_frame(invalid, "invalid_delta", 0, 0, 0.75, 0)
		assert_push_error("RealtimeDriver: invalid frame delta")
	_frame(1, "mixed", 0, 0, 0.0, 0)
	assert_eq(calls, ["task", "done"] as Array[String])


func test_of_07_target_overflow_rejects_the_entire_frame_without_faulting_clock() -> void:
	assert_eq(clock.advance(MAX_TIME - 1), MAX_TIME - 1)
	_align(100, MAX_TIME - 1)
	var calls: Array[String] = []
	assert_true(clock.connect_advance_completed(func() -> void: calls.append("done")))
	_frame(0.75, "complete", 0, 0, 0.75, MAX_TIME - 1)
	clock.at(MAX_TIME - 1, func() -> void: calls.append("first"))
	_frame(2, "target_overflow", 2, 0, 0.75, MAX_TIME - 1)
	assert_push_error("RealtimeDriver: logical target overflow")
	assert_eq(calls, ["done"] as Array[String])
	assert_eq(clock.next_due_ms(), MAX_TIME - 1)
	_frame(0.25, "complete", 1, 1, 0.0, MAX_TIME)
	clock.at(MAX_TIME, func() -> void: calls.append("last"))
	_frame(1, "target_overflow", 1, 0, 0.0, MAX_TIME)
	assert_push_error("RealtimeDriver: logical target overflow")
	assert_eq(calls, ["done", "first", "done"] as Array[String])
	assert_eq(clock.next_due_ms(), MAX_TIME)
	assert_false(clock.is_faulted())


func test_of_08_revocation_in_task_event_or_completion_rejects_reentry_and_rebind() -> void:
	for source: String in ["task_unbind", "task_exit", "event_unbind", "event_exit", "completion"]:
		_new_simulation()
		_align()
		var next := Simulation.new(43)
		var bus := sim.events
		var calls: Array[String] = []
		var revoke := func() -> void:
			assert_true(driver.is_processing_frame())
			assert_true(clock.is_advancing())
			assert_eq(bus.is_publishing(), source.begins_with("event"))
			assert_eq(clock.is_completing(), source == "completion")
			_check(driver.advance_frame(binding, 0.2), "busy", 0, 0, 0.0)
			assert_push_error("RealtimeDriver: frame already in progress")
			if source == "completion":
				sim.dispose()
			elif source.ends_with("exit"):
				remove_child(driver)
			else:
				driver.unbind()
			assert_null(driver.simulation)
			_check(driver.advance_frame(null, NAN), "busy", 0, 0, 0.0)
			assert_push_error("RealtimeDriver: frame already in progress")
			assert_false(driver.set_speed(2.0))
			assert_push_error("RealtimeDriver: cannot change speed during process")
			assert_null(driver.bind_owner(next, 10))
			assert_push_error("RealtimeDriver: cannot bind simulation")
			assert_true(driver.is_processing_frame())
			calls.append("revoked")
		bus.subscribe("exit", func(_event: DomainEvent) -> void: revoke.call())
		clock.at(5, func() -> void:
			calls.append("first")
			if source.begins_with("task"):
				revoke.call()
			elif source.begins_with("event"):
				assert_true(bus.emit_event("exit"))
		)
		clock.at(5, func() -> void: calls.append("second"))
		assert_true(clock.connect_advance_completed(func() -> void:
			calls.append("done")
			if source == "completion":
				revoke.call()
		))
		var stop := 20 if source == "completion" else 5
		var previous := _frame(20.5, "revoked", 20, stop, 0.0, stop)
		assert_false(bus.is_publishing())
		assert_null(driver.simulation)
		assert_eq(driver.speed, 1.0)
		if source == "completion":
			assert_eq(calls, ["first", "second", "done", "revoked"] as Array[String])
			assert_true(sim.is_disposed)
		else:
			assert_eq(calls, ["first", "revoked", "done"] as Array[String])
			assert_eq(clock.next_due_ms(), 5)
			assert_false(sim.is_disposed)
		if not driver.is_inside_tree():
			add_child(driver)
		var key := driver.bind_owner(next, 10)
		assert_not_null(key)
		_reject(binding)
		_check(driver.advance_frame(key, 0.1), "aligned", 0, 0, 0.0)
		previous.remainder_ms = 0.5
		_check(driver.advance_frame(key, 0.0025), "complete", 2, 2, 0.5)
		assert_eq(next.clock.now_ms, 2)
		driver.unbind()
		next.dispose()


func test_of_09_result_survives_fault_and_teardown_until_synchronous_return() -> void:
	for mode: String in ["fault", "fault_and_dispose", "normal"]:
		_new_simulation(1)
		_align()
		var bus := sim.events
		var pending: Array[String] = []
		var order: Array[String] = []
		bus.subscribe("result", func(event: DomainEvent) -> void:
			assert_true(driver.is_processing_frame())
			assert_true(clock.is_advancing())
			assert_true(bus.is_publishing())
			assert_eq(event.payload.sim_time_ms, 5)
			pending.append(event.event_id)
			order.append("event")
		)
		clock.at(5, func() -> void: assert_true(bus.emit_event("result")))
		if mode != "normal":
			clock.at(5, func() -> void: order.append("unexpected"))
		assert_true(clock.connect_advance_completed(func() -> void:
			assert_true(driver.is_processing_frame())
			assert_true(clock.is_advancing())
			assert_true(clock.is_completing())
			assert_false(bus.is_publishing())
			assert_eq(pending, ["event_1"] as Array[String])
			if mode == "fault_and_dispose":
				driver.unbind()
				sim.dispose()
			order.append("completion")
		))
		var receipt := driver.advance_frame(binding, 0.0205)
		# This is the first point at which all three original stacks have exited.
		assert_false(driver.is_processing_frame())
		assert_false(clock.is_advancing())
		assert_false(bus.is_publishing())
		assert_eq(pending.size(), 1)
		order.append(pending.pop_front())
		assert_true(pending.is_empty())
		if mode == "normal":
			_check(receipt, "complete", 20, 20, 0.5)
			assert_eq(clock.now_ms, 20)
			assert_false(clock.is_faulted())
			assert_same(driver.simulation, sim)
		else:
			assert_push_error("SimulationClock: same-time task limit")
			_check(receipt, "faulted", 20, 5, 0.0)
			assert_eq(clock.now_ms, 5)
			assert_eq(clock.get_fault_diagnostic().task_id, 2)
			if mode == "fault_and_dispose":
				assert_null(driver.simulation)
				assert_true(sim.is_disposed)
				_reject(binding)
			else:
				assert_same(driver.simulation, sim)
				_frame(1, "faulted", 0, 0, 0.0, 5)
				_frame(NAN, "faulted", 0, 0, 0.0, 5)
				driver.unbind()
				assert_null(driver.bind_owner(sim, 10))
				assert_push_error("RealtimeDriver: cannot bind faulted or publishing simulation")
				assert_eq(clock._last_binding_token, 1)
		order.append("next")
		assert_eq(order, ["event", "completion", "event_1", "next"] as Array[String])
		assert_true(pending.is_empty())


func test_of_10_local_publication_rejects_binding_and_frames_without_consuming_alignment_or_carry() -> void:
	var calls: Array[String] = []
	sim.events.subscribe("start", func(_event: DomainEvent) -> void:
		assert_null(driver.bind_owner(sim, 100))
		assert_push_error("RealtimeDriver: cannot bind faulted or publishing simulation")
		calls.append("no bind")
	)
	assert_true(sim.events.emit_event("start"))
	assert_eq(clock._last_binding_token, 0)
	binding = driver.bind_owner(sim, 100)
	assert_true(clock.connect_advance_completed(func() -> void: calls.append("done")))
	sim.events.subscribe("during", func(_event: DomainEvent) -> void:
		assert_false(driver.is_processing_frame())
		_check(driver.advance_frame(binding, NAN), "busy", 0, 0, 0.0)
		assert_push_error("RealtimeDriver: clock or local events busy")
		_check(driver.advance_frame(binding, 0.002), "busy", 0, 0, 0.0)
		assert_push_error("RealtimeDriver: clock or local events busy")
		assert_false(driver.is_processing_frame())
		calls.append("busy")
	)
	assert_true(sim.events.emit_event("during"))
	_frame(25, "aligned", 0, 0, 0.0, 0)
	_frame(0.75, "complete", 0, 0, 0.75, 0)
	assert_true(sim.events.emit_event("during"))
	_frame(0.25, "complete", 1, 1, 0.0, 1)
	assert_eq(calls, ["no bind", "busy", "done", "busy", "done"] as Array[String])


func test_of_11_carry_at_one_ms_limit_and_epsilon_boundary() -> void:
	_align(1)
	_frame(0.999999998, "complete", 0, 0, 0.999999998, 0)
	_frame(2, "complete", 1, 1, 0.999999998, 1)
	_frame(0.0000000015, "complete", 1, 1, 0.0, 2)
	_new_simulation()
	_align(1)
	_frame(0.9999999995, "complete", 1, 1, 0.0, 1)
