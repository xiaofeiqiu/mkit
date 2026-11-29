extends GutTest


func _driver() -> RealtimeDriver:
	var driver := RealtimeDriver.new()
	add_child_autofree(driver)
	return driver


func test_all_supported_frame_rates_and_speeds_match_manual_clock() -> void:
	for fps: int in [30, 60, 120]:
		for multiplier: int in [1, 2, 4]:
			var sim := Simulation.new(81)
			var manual := Simulation.new(81)
			var driver := _driver()
			var actual: Array[int] = []
			var expected: Array[int] = []
			sim.clock.every(17, func() -> void: actual.append(sim.clock.now_ms), 0)
			manual.clock.every(17, func() -> void: expected.append(manual.clock.now_ms), 0)
			assert_true(driver.set_speed(float(multiplier)))
			assert_true(driver.bind(sim))
			driver._process(1.0 / float(fps))
			assert_true(actual.is_empty(), "first frame establishes boundary")
			for _frame in range(fps):
				driver._process(1.0 / float(fps))
			manual.clock.advance(1000 * multiplier)
			assert_eq(sim.clock.now_ms, manual.clock.now_ms, "%d FPS x%d" % [fps, multiplier])
			assert_eq(actual, expected)
			driver.unbind()
			sim.dispose()
			manual.dispose()


func test_fractional_budget_pause_revision_and_interruption() -> void:
	var sim := Simulation.new(3)
	var clock := sim.clock
	var driver := _driver()
	var log: Array[int] = []
	assert_true(driver.bind(sim))
	driver._process(0.5)
	driver._process(0.01025)
	assert_eq(clock.now_ms, 10)
	assert_almost_eq(driver._remainder_ms, 0.25, 0.000000001)
	clock.pause(&"ui")
	clock.pause(&"choice")
	driver._process(0.02)
	driver._process(0.02)
	assert_eq(clock.now_ms, 10)
	assert_eq(driver._remainder_ms, 0.0)
	clock.resume(&"ui")
	driver._process(0.02)
	assert_eq(clock.now_ms, 10)
	clock.resume(&"choice")
	driver._process(0.02)
	assert_eq(clock.now_ms, 10, "mixed resume frame discarded")
	driver._process(0.0055)
	assert_eq(clock.now_ms, 15)
	assert_almost_eq(driver._remainder_ms, 0.5, 0.000000001)
	clock.at(16, func() -> void:
		clock.pause(&"choice")
		clock.resume(&"choice")
	)
	clock.at(16, func() -> void: log.append(clock.now_ms))
	driver._process(0.03)
	assert_eq(clock.now_ms, 16)
	assert_eq(driver._remainder_ms, 0.0)
	assert_true(log.is_empty())
	driver._process(0.0002)
	assert_eq(log, [16] as Array[int], "valid zero-budget frame drains due work")
	assert_eq(clock.now_ms, 16)
	assert_almost_eq(driver._remainder_ms, 0.2, 0.000000001)
	clock.pause(&"ui")
	clock.resume(&"ui")
	driver._process(0.05)
	assert_eq(clock.now_ms, 16, "pause and resume between frames discards mixed interval")
	assert_eq(driver._remainder_ms, 0.0)
	driver._process(0.001)
	assert_eq(clock.now_ms, 17)
	driver.unbind()
	sim.dispose()


func test_speed_changes_preserve_fraction_and_no_frame_clamp() -> void:
	var sim := Simulation.new(1)
	var driver := _driver()
	assert_true(driver.bind(sim))
	driver._process(0.0)
	driver._process(0.00075)
	assert_eq(sim.clock.now_ms, 0)
	assert_true(driver.set_speed(2.0))
	driver._process(0.000125)
	assert_eq(sim.clock.now_ms, 1)
	driver._process(2.5)
	assert_eq(sim.clock.now_ms, 5001)
	driver.unbind()
	sim.dispose()


func test_revoke_in_callback_and_deny_handoff_until_outer_exit() -> void:
	var a := Simulation.new(1)
	var b := Simulation.new(2)
	var clock := a.clock
	var d1 := _driver()
	var d2 := _driver()
	var calls: Array[String] = []
	var revoke_once: Array[bool] = [true]
	assert_true(d1.bind(a))
	clock.every(5, func() -> void:
		calls.append("periodic")
		if revoke_once[0]:
			revoke_once[0] = false
			d1.unbind()
			assert_false(d1.bind(b))
			assert_push_error("RealtimeDriver: cannot bind simulation")
			assert_false(d2.bind(a))
			assert_push_error("SimulationClock: cannot acquire driver authority")
			assert_eq(clock.advance(1), 0)
			assert_push_error("SimulationClock: invalid or reentrant advance")
	)
	clock.at(5, func() -> void: calls.append("same"))
	d1._process(0.0)
	d1._process(0.1005)
	assert_eq(clock.now_ms, 5)
	assert_eq(calls, ["periodic"] as Array[String])
	assert_eq(d1._remainder_ms, 0.0)
	assert_null(d1.simulation)
	assert_eq(clock.root_scope.pending_count(), 2)
	assert_true(d2.bind(a))
	assert_true(d1.bind(b))
	d2._process(0.05)
	d1._process(0.05)
	assert_eq(clock.now_ms, 5)
	assert_eq(b.clock.now_ms, 0)
	d2._process(0.005)
	d1._process(0.002)
	assert_eq(clock.now_ms, 10)
	assert_eq(calls, ["periodic", "same", "periodic"] as Array[String])
	assert_eq(b.clock.now_ms, 2)
	d1.unbind()
	d2.unbind()
	a.dispose()
	b.dispose()


func test_dispose_from_event_during_driver_advance_revokes_binding() -> void:
	var sim := Simulation.new(3)
	var clock := sim.clock
	var driver := _driver()
	var log: Array[String] = []
	assert_true(driver.bind(sim))
	sim.events.subscribe("end", func(_event: DomainEvent) -> void:
		log.append("end")
		sim.dispose()
	)
	clock.at(5, func() -> void: sim.events.emit_event("end"))
	clock.at(5, func() -> void: log.append("unexpected"))
	driver._process(0.0)
	driver._process(0.03)
	assert_eq(clock.now_ms, 5)
	assert_true(sim.is_disposed)
	assert_null(driver.simulation)
	assert_eq(driver._remainder_ms, 0.0)
	assert_eq(log, ["end"] as Array[String])
	var next := Simulation.new(4)
	assert_true(driver.bind(next))
	driver._process(0.1)
	assert_eq(next.clock.now_ms, 0)
	driver._process(0.002)
	assert_eq(next.clock.now_ms, 2)
	driver.unbind()
	next.dispose()


func test_invalid_binding_speed_and_frame_inputs_are_atomic() -> void:
	var sim := Simulation.new(6)
	var d1 := _driver()
	var d2 := _driver()
	assert_true(d1.bind(sim))
	assert_false(d1.bind(sim))
	assert_push_error("RealtimeDriver: cannot bind simulation")
	assert_false(d2.bind(sim))
	assert_push_error("SimulationClock: cannot acquire driver authority")
	assert_eq(sim.clock.advance(1), 0)
	assert_push_error("SimulationClock: advance without current driver authority")
	for bad: float in [0.0, -1.0, NAN, INF]:
		assert_false(d1.set_speed(bad))
		assert_push_error("RealtimeDriver: speed must be finite and positive")
		assert_eq(d1.speed, 1.0)
	d1._process(0.0)
	d1._process(0.0005)
	for bad: float in [-1.0, NAN, INF]:
		d1._process(bad)
		assert_push_error("RealtimeDriver: invalid frame delta")
		assert_almost_eq(d1._remainder_ms, 0.5, 0.000000001)
	d1._process(1e30)
	assert_push_error("RealtimeDriver: frame budget overflow")
	assert_eq(sim.clock.now_ms, 0)
	assert_almost_eq(d1._remainder_ms, 0.5, 0.000000001)
	d1.unbind()
	assert_eq(sim.clock.advance(1), 1)
	sim.dispose()


func test_leaving_tree_unbinds_without_disposing_simulation() -> void:
	var sim := Simulation.new(7)
	var driver := _driver()
	assert_true(driver.bind(sim))
	driver._process(0.0)
	driver._process(0.005)
	remove_child(driver)
	assert_null(driver.simulation)
	assert_false(sim.is_disposed)
	assert_eq(sim.clock.advance(2), 2)
	assert_eq(sim.clock.now_ms, 7)
	add_child(driver)
	assert_true(driver.bind(sim))
	driver._process(1.0)
	assert_eq(sim.clock.now_ms, 7)
	driver.unbind()
	sim.dispose()



func test_binding_paused_clock_and_resume_boundary() -> void:
	var sim := Simulation.new(9)
	var clock := sim.clock
	var driver := _driver()
	var calls: Array[int] = []
	clock.at(0, func() -> void: calls.append(clock.now_ms))
	clock.pause(&"choice")
	assert_true(driver.bind(sim))
	driver._process(0.02)
	driver._process(0.02)
	assert_true(calls.is_empty())
	clock.resume(&"choice")
	driver._process(0.02)
	assert_true(calls.is_empty(), "mixed resume frame must not even drain due-now tasks")
	driver._process(0.0)
	assert_eq(calls, [0] as Array[int])
	driver._process(0.002)
	assert_eq(clock.now_ms, 2)
	driver.unbind()
	sim.dispose()


func test_leaving_tree_from_synchronous_event_revokes_current_frame_without_disposing() -> void:
	var sim := Simulation.new(1)
	var clock := sim.clock
	var driver := _driver()
	var log: Array[String] = []
	assert_true(driver.bind(sim))
	sim.events.subscribe("leave", func(_event: DomainEvent) -> void:
		log.append("leave")
		remove_child(driver)
		assert_false(driver.bind(sim))
		assert_push_error("RealtimeDriver: cannot bind simulation")
		assert_eq(clock.run_until(func() -> bool: return true, 0, 0), SimulationClock.StopReason.INVALID_CALL)
		assert_push_error("SimulationClock: invalid or reentrant run_until")
	)
	clock.at(5, func() -> void: sim.events.emit_event("leave"))
	clock.at(5, func() -> void: log.append("same_time"))
	driver._process(0.0)
	driver._process(0.05)
	assert_false(sim.is_disposed)
	assert_null(driver.simulation)
	assert_eq(clock.now_ms, 5)
	assert_eq(log, ["leave"] as Array[String])
	assert_eq(clock.next_due_ms(), 5)
	add_child(driver)
	assert_true(driver.bind(sim))
	driver._process(0.1)
	assert_eq(clock.now_ms, 5)
	driver._process(0.0)
	assert_eq(log, ["leave", "same_time"] as Array[String])
	driver.unbind()
	sim.dispose()



func test_d5_realtime_safe_tail_sees_busy_and_fault_retires_owner_before_frame_returns() -> void:
	var sim := Simulation.new(1, 1)
	var other := Simulation.new(2)
	var clock := sim.clock
	var bus := sim.events
	var driver := _driver()
	var next_driver := _driver()
	var log: Array[String] = []
	assert_true(driver.bind(sim))
	assert_true(driver.is_processing(), "Godot process enablement is not execution busy")
	assert_false(driver.is_processing_frame())
	bus.subscribe("hit", func(_event: DomainEvent) -> void:
		assert_true(clock.is_advancing())
		assert_true(bus.is_publishing())
		assert_true(driver.is_processing_frame())
		log.append("event")
	)
	clock.at(5, func() -> void: bus.emit_event("hit"))
	clock.at(5, func() -> void: log.append("unexpected"))
	assert_true(clock.connect_advance_completed(func() -> void:
		assert_true(clock.is_advancing())
		assert_true(driver.is_processing_frame())
		assert_false(bus.is_publishing())
		assert_true(clock.is_faulted())
		assert_eq(clock.get_fault_diagnostic()["task_id"], 2)
		driver._process(0.0)
		assert_push_error("RealtimeDriver: reentrant frame")
		assert_false(driver.set_speed(2.0))
		assert_push_error("RealtimeDriver: cannot change speed during process")
		assert_eq(driver.speed, 1.0)
		driver.unbind()
		assert_false(driver.bind(other))
		assert_push_error("RealtimeDriver: cannot bind simulation")
		assert_false(next_driver.bind(sim))
		assert_push_error("SimulationClock: cannot acquire driver authority")
		log.append("tail")
		sim.dispose()
		assert_true(driver.is_processing_frame())
	))
	driver._process(0.0)
	assert_true(log.is_empty(), "binding alignment is not a clock operation")
	driver._process(0.0505)
	assert_push_error("SimulationClock: same-time task limit")
	assert_eq(log, ["event", "tail"] as Array[String])
	assert_eq(clock.now_ms, 5)
	assert_true(sim.is_disposed)
	assert_false(clock.is_advancing())
	assert_false(driver.is_processing_frame())
	assert_null(driver.simulation)
	assert_eq(driver._remainder_ms, 0.0)
	assert_true(driver.bind(other))
	driver._process(0.1)
	assert_eq(other.clock.now_ms, 0)
	driver._process(0.002)
	assert_eq(other.clock.now_ms, 2)
	driver.unbind()
	other.dispose()


func test_pause_revision_exhaustion_discards_interrupted_frame_and_fraction() -> void:
	# Test both an exact integral horizon (advanced == budget) and a dropped
	# frame with unused whole milliseconds. Neither may carry the fraction.
	for frame_delta: float in [0.01025, 0.05025]:
		var sim := Simulation.new(3)
		var clock := sim.clock
		var driver := _driver()
		var calls: Array[int] = []
		clock._pause_revision = 9223372036854775807
		clock.at(10, func() -> void: clock.pause(&"choice"))
		clock.at(10, func() -> void: calls.append(clock.now_ms))
		clock.at(20, func() -> void: calls.append(clock.now_ms))
		assert_true(driver.bind(sim))
		driver._process(0.0)
		driver._process(0.00025)
		assert_almost_eq(driver._remainder_ms, 0.25, 0.000000001)
		driver._process(frame_delta)
		assert_push_error("SimulationClock: pause revision exhausted")
		assert_eq(clock.now_ms, 10)
		assert_true(calls.is_empty())
		assert_eq(driver._remainder_ms, 0.0)
		assert_false(clock.is_paused())
		assert_false(clock.is_faulted())
		assert_false(clock.is_advancing())
		assert_false(driver.is_processing_frame())
		assert_same(driver.simulation, sim)
		# A new accepted frame drains same-time work, not the old budget.
		driver._process(0.0005)
		assert_eq(clock.now_ms, 10)
		assert_eq(calls, [10] as Array[int])
		assert_almost_eq(driver._remainder_ms, 0.5, 0.000000001)
		driver._process(0.0005)
		assert_eq(clock.now_ms, 11)
		assert_eq(driver._remainder_ms, 0.0)
		driver.unbind()
		sim.dispose()
