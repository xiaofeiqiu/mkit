extends GutTest


func test_zero_time_and_dynamic_order() -> void:
	var clock := SimulationClock.new()
	var log: Array[String] = []
	clock.at(0, func() -> void:
		log.append("first")
		clock.at(0, func() -> void: log.append("priority"), null, -1)
		clock.at(0, func() -> void: log.append("new"))
	)
	clock.at(0, func() -> void: log.append("existing"))
	assert_eq(clock.advance(0), 0)
	assert_eq(log, ["first", "priority", "existing", "new"] as Array[String])
	assert_eq(clock.now_ms, 0)
	assert_eq(clock.next_due_ms(), -1)
	clock._close()


func test_integer_clock_is_partition_independent() -> void:
	var a := SimulationClock.new()
	var b := SimulationClock.new()
	var c := SimulationClock.new()
	var logs_a: Array[int] = []
	var logs_b: Array[int] = []
	var logs_c: Array[int] = []
	a.every(17, func() -> void: logs_a.append(a.now_ms), 0)
	b.every(17, func() -> void: logs_b.append(b.now_ms), 0)
	c.every(17, func() -> void: logs_c.append(c.now_ms), 0)
	for _step in range(10):
		c.advance(100)
	assert_eq(a.advance(1000), 1000)
	var remaining: int = 1000
	var rng := RandomNumberGenerator.new()
	rng.seed = 701
	while remaining > 0:
		var size := mini(remaining, rng.randi_range(1, 59))
		b.advance(size)
		remaining -= size
	assert_eq(a.now_ms, b.now_ms)
	assert_eq(logs_a, logs_b)
	assert_eq(logs_a, logs_c)
	assert_eq(a.now_ms, c.now_ms)
	assert_eq(a.next_due_ms(), c.next_due_ms())
	assert_eq(logs_a[0], 0)
	assert_eq(logs_a[1], 17)
	assert_eq(a.next_due_ms(), b.next_due_ms())
	a._close()
	b._close()
	c._close()


func test_scope_cancellation_and_running_handle() -> void:
	var clock := SimulationClock.new()
	var parent := clock.root_scope.child()
	var child := parent.child()
	var sibling := clock.root_scope.child()
	var handles: Array[TaskHandle] = []
	var log: Array[String] = []
	handles.append(clock.every(7, func() -> void:
		assert_false(handles[0].is_pending())
		assert_eq(child.pending_count(), 1)
		handles[0].cancel()
		log.append("periodic")
	, 0, child))
	var other := clock.after(3, func() -> void: log.append("cancelled"), child)
	var live := clock.after(4, func() -> void: log.append("sibling"), sibling)
	assert_eq(clock.root_scope.pending_count(), 3)
	clock.advance(0)
	assert_false(handles[0].is_pending())
	assert_eq(parent.pending_count(), 1)
	parent.cancel()
	parent.cancel()
	assert_true(child.is_closed)
	assert_eq(parent.pending_count(), 0)
	assert_false(other.is_pending())
	assert_true(live.is_pending())
	clock.advance(20)
	assert_eq(log, ["periodic", "sibling"] as Array[String])
	assert_eq(clock.root_scope.pending_count(), 0)
	assert_null(parent.child())
	assert_push_error("TaskScope: owning clock no longer exists")
	assert_false(clock.after(0, func() -> void: pass, child).is_pending())
	assert_push_error("SimulationClock: invalid or closed task scope")
	clock._close()


func test_pause_reasons_and_same_callback_resume_interrupt_advance() -> void:
	var clock := SimulationClock.new()
	var log: Array[int] = []
	clock.at(10, func() -> void:
		clock.pause(&"choice")
		clock.pause(&"ui")
		clock.pause(&"ui")
		clock.resume(&"choice")
		clock.resume(&"ui")
	)
	clock.at(10, func() -> void: log.append(clock.now_ms))
	assert_eq(clock.advance(100), 10)
	assert_eq(clock.pause_revision, 2)
	assert_false(clock.is_paused())
	assert_true(log.is_empty())
	clock.pause(&"ui")
	assert_eq(clock.advance(0), 0)
	assert_true(log.is_empty())
	clock.resume(&"unknown")
	assert_true(clock.is_paused())
	clock.resume(&"ui")
	assert_eq(clock.advance(0), 0)
	assert_eq(log, [10] as Array[int])
	clock._close()


func test_same_time_limit_is_sticky_across_advances() -> void:
	var clock := SimulationClock.new(2)
	var log: Array[int] = []
	clock.at(0, func() -> void:
		log.append(1)
		clock.pause(&"ui")
	)
	clock.at(0, func() -> void:
		log.append(2)
		clock.pause(&"ui")
	)
	clock.at(0, func() -> void: log.append(3))
	clock.advance(0)
	clock.resume(&"ui")
	clock.advance(0)
	clock.resume(&"ui")
	clock.advance(0)
	assert_push_error("SimulationClock: same-time task limit")
	assert_true(clock.is_faulted())
	assert_eq(clock.next_due_ms(), 0)
	assert_eq(log, [1, 2] as Array[int])
	clock.resume(&"fault")
	assert_push_error("SimulationClock: invalid pause reason or closed clock")
	assert_eq(clock.advance(100), 0)
	assert_eq(log, [1, 2] as Array[int])
	clock._close()


func test_invalid_inputs_and_reentry_do_not_change_schedule() -> void:
	var clock := SimulationClock.new()
	var foreign := SimulationClock.new()
	var callback := func() -> void: pass
	assert_false(clock.at(-1, callback).is_pending())
	assert_push_error("SimulationClock: cannot schedule in the past")
	assert_false(clock.after(-1, callback).is_pending())
	assert_push_error("SimulationClock: invalid delay")
	assert_false(clock.every(0, callback).is_pending())
	assert_push_error("SimulationClock: period must be positive")
	assert_false(clock.at(0, Callable()).is_pending())
	assert_push_error("SimulationClock: task must be a valid zero-argument Callable")
	assert_false(clock.at(0, callback, foreign.root_scope).is_pending())
	assert_push_error("SimulationClock: invalid or closed task scope")
	assert_eq(clock.next_due_ms(), -1)
	assert_eq(clock.advance(-1), 0)
	assert_push_error("SimulationClock: invalid or reentrant advance")
	clock.at(3, func() -> void:
		assert_eq(clock.advance(1), 0)
		assert_push_error("SimulationClock: invalid or reentrant advance")
	)
	assert_eq(clock.advance(10), 10)
	assert_false(clock.after(9223372036854775807, callback).is_pending())
	assert_push_error("SimulationClock: invalid delay")
	assert_eq(clock.root_scope.pending_count(), 0)
	clock._close()
	foreign._close()


func test_close_from_task_retires_current_and_future_work() -> void:
	var clock := SimulationClock.new()
	var log: Array[int] = []
	var handle := clock.every(1, func() -> void:
		log.append(clock.now_ms)
		clock._close()
	)
	clock.at(2, func() -> void: log.append(2))
	assert_eq(clock.advance(100), 1)
	assert_eq(log, [1] as Array[int])
	assert_false(handle.is_pending())
	assert_true(clock.is_closed)
	assert_eq(clock.next_due_ms(), -1)
	assert_eq(clock.root_scope.pending_count(), 0)
	assert_false(clock.after(0, func() -> void: pass).is_pending())
	assert_push_error("SimulationClock: clock is closed")
	assert_eq(clock.advance(1), 0)
	assert_push_error("SimulationClock: invalid or reentrant advance")
	clock._close()


func test_indexed_heap_matches_reference_order_after_cancellations() -> void:
	var clock := SimulationClock.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 2026
	var log: Array[int] = []
	var reference: Array[Dictionary] = []
	var handles: Array[TaskHandle] = []
	for i in range(250):
		var due := rng.randi_range(0, 100)
		var order := rng.randi_range(-3, 3)
		reference.append({"due": due, "order": order, "seq": i})
		handles.append(clock.at(due, func() -> void: log.append(i), null, order))
	for i in range(250):
		if i % 3 == 0:
			handles[i].cancel()
			assert_false(handles[i].is_pending())
	reference = reference.filter(func(row: Dictionary) -> bool: return int(row["seq"]) % 3 != 0)
	reference.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["due"] != b["due"]:
			return a["due"] < b["due"]
		if a["order"] != b["order"]:
			return a["order"] < b["order"]
		return a["seq"] < b["seq"]
	)
	var expected: Array[int] = []
	for row in reference:
		expected.append(int(row["seq"]))
	clock.advance(100)
	assert_eq(log, expected)
	assert_eq(clock.next_due_ms(), -1)
	assert_eq(clock.root_scope.pending_count(), 0)
	clock._close()


func test_periodic_overflow_retires_task_without_wrapping_due_time() -> void:
	var clock := SimulationClock.new()
	var log: Array[int] = []
	var handle := clock.every(9223372036854775807, func() -> void: log.append(clock.now_ms), 1)
	assert_eq(clock.advance(1), 1)
	assert_push_error("SimulationClock: periodic due time or queue sequence overflow")
	assert_eq(log, [1] as Array[int])
	assert_false(handle.is_pending())
	assert_eq(clock.next_due_ms(), -1)
	clock._close()


func test_scope_cancellation_removes_callback_owner_and_weak_child_links() -> void:
	var clock := SimulationClock.new()
	var parent := clock.root_scope.child()
	var child := parent.child()
	var child_ref := weakref(child) as WeakRef
	var owner_ref := _install_scope_callback(clock, child)
	child = null
	assert_true(_ref_alive(owner_ref))
	assert_true(_ref_alive(child_ref))
	parent.cancel()
	assert_null(owner_ref.get_ref())
	assert_null(child_ref.get_ref())
	assert_eq(clock.root_scope.pending_count(), 0)
	clock._close()


func _install_scope_callback(clock: SimulationClock, scope: TaskScope) -> WeakRef:
	var owner := RefCounted.new()
	clock.after(100, _hold.bind(owner), scope)
	return weakref(owner) as WeakRef


func _ref_alive(value: WeakRef) -> bool:
	return value.get_ref() != null


func _hold(_owner: RefCounted) -> void:
	pass


func test_running_parent_cancellation_retires_same_time_and_periodic_descendants() -> void:
	var clock := SimulationClock.new()
	var group := clock.root_scope.child()
	var child := group.child()
	var log: Array[String] = []
	var periodic := clock.every(5, func() -> void:
		log.append("current")
		group.cancel()
		, 0, child)
	var next := clock.at(0, func() -> void: log.append("unexpected"), child)
	clock.at(0, func() -> void: log.append("sibling"))
	assert_eq(clock.advance(20), 20)
	assert_eq(log, ["current", "sibling"] as Array[String])
	assert_false(periodic.is_pending())
	assert_false(next.is_pending())
	assert_eq(group.pending_count(), 0)
	assert_eq(clock.next_due_ms(), -1)
	clock.root_scope.cancel()
	assert_false(clock.after(0, func() -> void: pass).is_pending())
	assert_push_error("SimulationClock: invalid or closed task scope")
	assert_eq(clock.advance(1), 1, "root cancellation does not close logical time")
	clock._close()


func test_freed_callable_is_retired_without_invocation() -> void:
	var clock := SimulationClock.new()
	var target := Node.new()
	var handle := clock.at(5, Callable(target, "get_instance_id"))
	assert_true(handle.is_pending())
	target.free()
	assert_eq(clock.advance(10), 10)
	assert_push_error("SimulationClock: task callback is no longer valid")
	assert_false(handle.is_pending())
	assert_eq(clock.root_scope.pending_count(), 0)
	clock._close()



func _never_stop() -> bool:
	return false


func _always_stop() -> bool:
	return true


func test_run_until_condition_pause_idle_and_budget_precedence() -> void:
	var clock := SimulationClock.new()
	var outcomes: Array[int] = []
	clock.pause(&"ui")
	assert_eq(clock.run_until(_always_stop, 0, 0), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(clock.run_until(_never_stop, 0, 0), SimulationClock.StopReason.PAUSED)
	clock.resume(&"ui")
	assert_eq(clock.run_until(_never_stop, 50, 0), SimulationClock.StopReason.IDLE)
	assert_eq(clock.now_ms, 0)
	clock.at(7, func() -> void: outcomes.append(clock.now_ms))
	assert_eq(clock.run_until(_never_stop, 5, 0), SimulationClock.StopReason.TIME_LIMIT)
	assert_eq(clock.now_ms, 5, "time limit takes precedence when next due exceeds horizon")
	assert_eq(clock.run_until(_never_stop, 2, 0), SimulationClock.StopReason.TASK_LIMIT)
	assert_eq(clock.now_ms, 5, "task limit does not jump into the future")
	assert_eq(clock.run_until(func() -> bool: return outcomes.size() == 1, 2, 1), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(outcomes, [7] as Array[int])
	assert_eq(clock.now_ms, 7)
	assert_eq(clock.run_until(_never_stop, 100, 0), SimulationClock.StopReason.IDLE)
	assert_eq(clock.now_ms, 7)
	clock._close()


func test_run_until_inclusive_horizon_dynamic_order_and_zero_budget() -> void:
	var clock := SimulationClock.new()
	var log: Array[String] = []
	clock.at(10, func() -> void:
		log.append("first")
		clock.at(10, func() -> void: log.append("priority"), null, -1)
		clock.at(10, func() -> void: log.append("new"))
	)
	clock.at(10, func() -> void: log.append("existing"))
	clock.at(11, func() -> void: log.append("future"))
	assert_eq(clock.run_until(_never_stop, 10, 1), SimulationClock.StopReason.TASK_LIMIT)
	assert_eq(clock.now_ms, 10)
	assert_eq(log, ["first"] as Array[String])
	assert_eq(clock.run_until(_never_stop, 0, 0), SimulationClock.StopReason.TASK_LIMIT)
	assert_eq(clock.run_until(_never_stop, 0, 3), SimulationClock.StopReason.TIME_LIMIT)
	assert_eq(log, ["first", "priority", "existing", "new"] as Array[String])
	assert_eq(clock.now_ms, 10)
	assert_eq(clock.run_until(_never_stop, 1, 1), SimulationClock.StopReason.IDLE)
	assert_eq(log, ["first", "priority", "existing", "new", "future"] as Array[String])
	assert_eq(clock.now_ms, 11)
	clock._close()


func test_run_until_pause_interrupt_and_condition_precedence() -> void:
	var clock := SimulationClock.new()
	var done: Array[bool] = [false]
	var log: Array[int] = []
	clock.at(8, func() -> void:
		clock.pause(&"choice")
		clock.resume(&"choice")
	)
	clock.at(8, func() -> void:
		log.append(clock.now_ms)
		clock.pause(&"choice")
		done[0] = true
	)
	assert_eq(clock.run_until(_never_stop, 100, 5), SimulationClock.StopReason.PAUSED)
	assert_eq(clock.now_ms, 8)
	assert_false(clock.is_paused())
	assert_true(log.is_empty())
	assert_eq(clock.run_until(func() -> bool: return done[0], 0, 1), SimulationClock.StopReason.CONDITION_MET)
	assert_true(clock.is_paused())
	assert_eq(log, [8] as Array[int])
	clock.resume(&"choice")
	assert_eq(clock.run_until(_never_stop, 100, 5), SimulationClock.StopReason.IDLE)
	assert_eq(clock.now_ms, 8)
	clock._close()


func test_run_until_same_time_cap_shared_across_budgets_advance_and_pause() -> void:
	var clock := SimulationClock.new(3)
	var calls: Array[int] = []
	for i in range(4):
		clock.at(0, func() -> void: calls.append(i))
	assert_eq(clock.run_until(_never_stop, 0, 1), SimulationClock.StopReason.TASK_LIMIT)
	clock.pause(&"ui")
	assert_eq(clock.run_until(_never_stop, 0, 1), SimulationClock.StopReason.PAUSED)
	clock.resume(&"ui")
	assert_eq(clock.run_until(_never_stop, 0, 1), SimulationClock.StopReason.TASK_LIMIT)
	assert_eq(clock.advance(0), 0)
	assert_push_error("SimulationClock: same-time task limit")
	assert_eq(calls, [0, 1, 2] as Array[int])
	assert_eq(clock.run_until(_always_stop, 100, 10), SimulationClock.StopReason.SAME_TIME_LIMIT)
	assert_eq(clock.next_due_ms(), 0)
	assert_eq(clock.now_ms, 0)
	var other := SimulationClock.new(3)
	assert_eq(other.run_until(_never_stop, 0, 1), SimulationClock.StopReason.IDLE)
	clock._close()
	other._close()


func test_run_until_reentry_and_invalid_predicates_are_rejected() -> void:
	var clock := SimulationClock.new()
	var calls: Array[int] = []
	clock.at(3, func() -> void:
		assert_eq(clock.run_until(_never_stop, 10, 1), SimulationClock.StopReason.INVALID_CALL)
		assert_push_error("SimulationClock: invalid or reentrant run_until")
		assert_eq(clock.advance(1), 0)
		assert_push_error("SimulationClock: invalid or reentrant advance")
		calls.append(3)
	)
	for budgets: Array in [[-1, 1], [1, -1]]:
		assert_eq(clock.run_until(_never_stop, budgets[0], budgets[1]), SimulationClock.StopReason.INVALID_CALL)
		assert_push_error("SimulationClock: invalid or reentrant run_until")
	assert_eq(clock.run_until(Callable(), 1, 1), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: invalid or reentrant run_until")
	assert_eq(clock.run_until(func(_arg: int) -> bool: return false, 1, 1), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: invalid or reentrant run_until")
	assert_eq(clock.run_until(func() -> int: return 1, 10, 1), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: run_until predicate must return bool")
	assert_eq(clock.now_ms, 0)
	assert_eq(clock.next_due_ms(), 3)
	var checks: Array[int] = []
	var stop := func() -> bool:
		checks.append(clock.now_ms)
		assert_eq(clock.run_until(_never_stop, 1, 1), SimulationClock.StopReason.INVALID_CALL)
		assert_push_error("SimulationClock: invalid or reentrant run_until")
		assert_eq(clock.advance(1), 0)
		assert_push_error("SimulationClock: invalid or reentrant advance")
		return not calls.is_empty()
	assert_eq(clock.run_until(stop, 3, 1), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(checks, [0, 3] as Array[int])
	assert_eq(calls, [3] as Array[int])
	assert_eq(clock.run_until(_never_stop, 9223372036854775807, 1), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: invalid or reentrant run_until")
	assert_eq(clock.now_ms, 3)
	clock._close()


func test_run_until_disposal_does_not_invoke_owner_predicate_again() -> void:
	var sim := Simulation.new(4)
	var clock := sim.clock
	var checks: Array[int] = []
	var log: Array[int] = []
	clock.at(2, func() -> void:
		log.append(2)
		sim.dispose()
	)
	clock.at(2, func() -> void: log.append(99))
	var stop := func() -> bool:
		checks.append(clock.now_ms)
		return false
	assert_eq(clock.run_until(stop, 50, 10), SimulationClock.StopReason.DISPOSED)
	assert_eq(checks, [0] as Array[int])
	assert_eq(log, [2] as Array[int])
	assert_eq(clock.now_ms, 2)
	assert_eq(clock.run_until(stop, 1, 1), SimulationClock.StopReason.DISPOSED)
	assert_push_error("SimulationClock: run_until on disposed clock")
	assert_eq(checks, [0] as Array[int])


func test_run_until_rejects_manual_execution_during_real_time_binding() -> void:
	var sim := Simulation.new(2)
	var driver := RealtimeDriver.new()
	add_child_autofree(driver)
	assert_true(driver.bind(sim))
	var checks: Array[int] = []
	var stop := func() -> bool:
		checks.append(1)
		return true
	assert_eq(sim.clock.run_until(stop, 1, 1), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: run_until without current driver authority")
	assert_true(checks.is_empty())
	driver.unbind()
	assert_eq(sim.clock.run_until(stop, 0, 0), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(checks, [1] as Array[int])
	sim.dispose()



class StopOwner:
	extends Node

	func should_stop() -> bool:
		return false


func test_run_until_direct_same_time_fault_and_predicate_priority() -> void:
	var clock := SimulationClock.new(2)
	var calls: Array[int] = []
	var checks: Array[int] = []
	for i in range(3):
		clock.at(11, func() -> void: calls.append(i))
	var stop := func() -> bool:
		checks.append(clock.now_ms)
		return false
	assert_eq(clock.run_until(stop, 100, 20), SimulationClock.StopReason.SAME_TIME_LIMIT)
	assert_push_error("SimulationClock: same-time task limit")
	assert_eq(calls, [0, 1] as Array[int])
	assert_eq(checks, [0, 11, 11] as Array[int])
	assert_eq(clock.now_ms, 11)
	assert_eq(clock.next_due_ms(), 11)
	assert_eq(clock.root_scope.pending_count(), 1)
	assert_eq(clock.run_until(_always_stop, 0, 1), SimulationClock.StopReason.SAME_TIME_LIMIT)
	clock._close()


func test_run_until_invalidated_predicate_is_reported_without_running_later_tasks() -> void:
	var clock := SimulationClock.new()
	var owner := StopOwner.new()
	var stop := Callable(owner, "should_stop")
	var log: Array[int] = []
	clock.at(5, func() -> void:
		log.append(5)
		owner.free()
	)
	clock.at(6, func() -> void: log.append(6))
	assert_eq(clock.run_until(stop, 20, 10), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: run_until predicate is no longer valid")
	assert_eq(clock.now_ms, 5)
	assert_eq(log, [5] as Array[int])
	assert_eq(clock.next_due_ms(), 6)
	assert_eq(clock.run_until(_never_stop, 1, 1), SimulationClock.StopReason.IDLE)
	assert_eq(log, [5, 6] as Array[int])
	clock._close()



func test_retired_invalid_tasks_do_not_consume_same_time_or_run_budget() -> void:
	for use_run_until: bool in [false, true]:
		var clock := SimulationClock.new(1)
		var target := Node.new()
		var invalid := clock.at(0, Callable(target, "get_instance_id"))
		var called: Array[int] = []
		var valid := clock.at(0, func() -> void: called.append(clock.now_ms))
		target.free()
		if use_run_until:
			assert_eq(clock.run_until(_never_stop, 0, 1), SimulationClock.StopReason.IDLE)
		else:
			assert_eq(clock.advance(0), 0)
		assert_push_error("SimulationClock: task callback is no longer valid")
		assert_eq(called, [0] as Array[int])
		assert_false(invalid.is_pending())
		assert_false(valid.is_pending())
		assert_false(clock.is_faulted())
		assert_true(clock.get_fault_diagnostic().is_empty())
		clock._close()


func test_invalid_retirement_after_budget_exhausted_does_not_jump_or_recheck_predicate() -> void:
	var clock := SimulationClock.new(1)
	var checks: Array[int] = []
	var called: Array[int] = []
	clock.at(3, func() -> void: called.append(3))
	var dead := Node.new()
	var invalid := clock.at(5, Callable(dead, "get_instance_id"))
	clock.at(7, func() -> void: called.append(7))
	dead.free()
	var stop := func() -> bool:
		checks.append(clock.now_ms)
		return false
	assert_eq(clock.run_until(stop, 10, 1), SimulationClock.StopReason.TASK_LIMIT)
	assert_push_error("SimulationClock: task callback is no longer valid")
	assert_eq(clock.now_ms, 3)
	assert_eq(clock.next_due_ms(), 7)
	assert_eq(checks, [0, 3] as Array[int])
	assert_eq(called, [3] as Array[int])
	assert_false(invalid.is_pending())
	assert_eq(clock.run_until(_never_stop, 4, 1), SimulationClock.StopReason.IDLE)
	assert_eq(called, [3, 7] as Array[int])
	clock._close()


func test_invalid_head_does_not_advance_time_with_zero_execution_budget() -> void:
	var clock := SimulationClock.new()
	var target := Node.new()
	var invalid := clock.at(5, Callable(target, "get_instance_id"))
	target.free()
	assert_eq(clock.run_until(_never_stop, 4, 0), SimulationClock.StopReason.TIME_LIMIT)
	assert_eq(clock.now_ms, 4)
	assert_true(invalid.is_pending())
	assert_eq(clock.run_until(_never_stop, 1, 0), SimulationClock.StopReason.IDLE)
	assert_push_error("SimulationClock: task callback is no longer valid")
	assert_eq(clock.now_ms, 4)
	assert_false(invalid.is_pending())
	clock._close()


func test_d5_completion_busy_gate_and_result_capture_for_manual_modes() -> void:
	var clock := SimulationClock.new()
	var log: Array[String] = []
	assert_true(clock.connect_advance_completed(func() -> void:
		assert_true(clock.is_advancing())
		log.append("tail:%d" % clock.now_ms)
		assert_eq(clock.advance(0), 0)
		assert_push_error("SimulationClock: invalid or reentrant advance")
		assert_eq(clock.run_until(_never_stop, 0, 0), SimulationClock.StopReason.INVALID_CALL)
		assert_push_error("SimulationClock: invalid or reentrant run_until")
		assert_false(clock.after(0, func() -> void: pass).is_pending())
		assert_push_error("SimulationClock: cannot schedule during exit handoff or sticky fault")
		var revision := clock.pause_revision
		var paused := clock.is_paused()
		clock.pause(&"late")
		assert_push_error("SimulationClock: invalid pause reason or closed clock")
		clock.resume(&"ui")
		assert_push_error("SimulationClock: invalid pause reason or closed clock")
		assert_eq(clock.pause_revision, revision)
		assert_eq(clock.is_paused(), paused)
		assert_null(clock.root_scope.child())
		assert_push_error("SimulationClock: invalid or closed parent scope")
	))
	assert_false(clock.is_advancing())
	clock.at(3, func() -> void:
		assert_true(clock.is_advancing())
		log.append("task")
	)
	assert_eq(clock.advance(4), 4)
	assert_false(clock.is_advancing())
	assert_eq(log, ["task", "tail:4"] as Array[String])
	clock.pause(&"ui")
	assert_eq(clock.advance(10), 0)
	assert_false(clock.is_advancing())
	assert_eq(clock.run_until(_never_stop, 5, 0), SimulationClock.StopReason.PAUSED)
	clock.resume(&"ui")
	assert_eq(clock.run_until(func() -> bool:
		assert_true(clock.is_advancing())
		log.append("stop")
		return true
	, 0, 0), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(log, ["task", "tail:4", "tail:4", "tail:4", "stop", "tail:4"] as Array[String])
	assert_false(clock.is_advancing())
	assert_eq(clock.advance(-1), 0)
	assert_push_error("SimulationClock: invalid or reentrant advance")
	assert_eq(log.size(), 6)
	clock._close()
	assert_true(clock._advance_completed.get_connections().is_empty())


func test_d5_sticky_fault_diagnostic_and_safe_dispose_preserve_run_result() -> void:
	var sim := Simulation.new(7, 1)
	var clock := sim.clock
	var bus := sim.events
	var calls: Array[int] = []
	var diagnostics: Array[Dictionary] = []
	clock.at(5, func() -> void: calls.append(1))
	clock.at(5, func() -> void: calls.append(2), null, 3)
	assert_true(clock.connect_advance_completed(func() -> void:
		assert_true(clock.is_advancing())
		assert_false(bus.is_publishing())
		assert_true(clock.is_faulted())
		var snapshot := clock.get_fault_diagnostic()
		assert_eq(snapshot, {"reason": "same_time_limit", "now_ms": 5, "due_ms": 5, "task_id": 2, "order": 3})
		diagnostics.append(snapshot.duplicate())
		snapshot["now_ms"] = -1
		assert_eq(clock.get_fault_diagnostic()["now_ms"], 5)
		sim.dispose()
		assert_true(clock.is_advancing())
		assert_true(clock.is_closed)
	))
	assert_eq(clock.run_until(_never_stop, 100, 10), SimulationClock.StopReason.SAME_TIME_LIMIT)
	assert_push_error("SimulationClock: same-time task limit")
	assert_eq(calls, [1] as Array[int])
	assert_eq(diagnostics.size(), 1)
	assert_true(sim.is_disposed)
	assert_false(clock.is_advancing())
	assert_true(clock.is_faulted())
	assert_eq(clock.get_fault_diagnostic(), diagnostics[0])
	assert_true(clock._advance_completed.get_connections().is_empty())
	assert_eq(clock.run_until(_never_stop, 1, 1), SimulationClock.StopReason.DISPOSED)
	assert_push_error("SimulationClock: run_until on disposed clock")
	assert_eq(diagnostics.size(), 1)


func test_d5_dispose_from_task_keeps_final_handoff_and_does_not_call_predicate_again() -> void:
	var sim := Simulation.new(4)
	var clock := sim.clock
	var log: Array[String] = []
	assert_true(clock.connect_advance_completed(func() -> void:
		assert_true(clock.is_advancing())
		assert_true(clock.is_closed)
		log.append("tail")
	))
	clock.at(7, func() -> void:
		log.append("task")
		sim.dispose()
		assert_true(clock.is_advancing())
	)
	assert_eq(clock.advance(100), 7)
	assert_eq(log, ["task", "tail"] as Array[String])
	assert_false(clock.is_advancing())
	assert_true(clock._advance_completed.get_connections().is_empty())



func test_d5_empty_faulted_and_invalid_entry_notification_cardinality() -> void:
	var clock := SimulationClock.new(1)
	var tails: Array[int] = []
	assert_true(clock.connect_advance_completed(func() -> void:
		assert_true(clock.is_advancing())
		tails.append(clock.now_ms)
	))
	assert_eq(clock.run_until(_never_stop, 0, 0), SimulationClock.StopReason.IDLE)
	assert_eq(clock.advance(0), 0)
	assert_eq(clock.run_until(Callable(), 0, 0), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: invalid or reentrant run_until")
	assert_eq(clock.run_until(func() -> int: return 1, 0, 0), SimulationClock.StopReason.INVALID_CALL)
	assert_push_error("SimulationClock: run_until predicate must return bool")
	assert_eq(tails, [0, 0, 0] as Array[int], "structurally admitted predicate failure still exits normally")
	clock.at(0, func() -> void: pass)
	clock.at(0, func() -> void: pass)
	assert_eq(clock.advance(0), 0)
	assert_push_error("SimulationClock: same-time task limit")
	var fault := clock.get_fault_diagnostic()
	assert_false(fault.is_empty())
	assert_eq(clock.advance(0), 0)
	assert_eq(clock.run_until(_always_stop, 0, 0), SimulationClock.StopReason.SAME_TIME_LIMIT)
	assert_eq(tails, [0, 0, 0, 0, 0, 0] as Array[int])
	assert_eq(clock.get_fault_diagnostic(), fault)
	assert_false(clock.after(0, func() -> void: pass).is_pending())
	assert_push_error("SimulationClock: cannot schedule during exit handoff or sticky fault")
	assert_false(clock.is_advancing())
	clock._close()


func test_d5_normal_result_capture_and_teardown_for_both_manual_modes() -> void:
	for bounded: bool in [false, true]:
		var sim := Simulation.new(8)
		var clock := sim.clock
		var group := clock.root_scope.child()
		var log: Array[String] = []
		var later := clock.at(100, func() -> void: log.append("unexpected"), group)
		clock.at(3, func() -> void: log.append("task"), group)
		assert_true(clock.connect_advance_completed(func() -> void:
			assert_true(clock.is_advancing())
			assert_eq(clock.now_ms, 3)
			assert_true(later.is_pending())
			group.cancel()
			assert_false(later.is_pending())
			log.append("tail")
			sim.dispose()
			assert_true(clock.is_advancing())
		))
		if bounded:
			assert_eq(clock.run_until(func() -> bool: return log.size() == 1, 3, 1), SimulationClock.StopReason.CONDITION_MET)
		else:
			assert_eq(clock.advance(3), 3)
		assert_eq(log, ["task", "tail"] as Array[String])
		assert_true(sim.is_disposed)
		assert_false(clock.is_advancing())
		assert_true(clock._advance_completed.get_connections().is_empty())


func test_d5_completion_registration_and_removal_contract() -> void:
	var clock := SimulationClock.new()
	var calls: Array[int] = []
	var callback := func() -> void: calls.append(1)
	var wrong := func(_value: int) -> void: pass
	assert_false(clock.connect_advance_completed(Callable()))
	assert_push_error("SimulationClock: completion callback must be a valid zero-argument Callable")
	assert_false(clock.connect_advance_completed(wrong))
	assert_push_error("SimulationClock: completion callback must be a valid zero-argument Callable")
	assert_true(clock.connect_advance_completed(callback))
	assert_false(clock.connect_advance_completed(callback))
	assert_push_error("SimulationClock: completion callback already connected")
	assert_false(clock.disconnect_advance_completed(wrong))
	assert_eq(clock._advance_completed.get_connections().size(), 1)
	assert_eq(clock.advance(0), 0)
	assert_eq(calls, [1] as Array[int])
	assert_true(clock.disconnect_advance_completed(callback))
	assert_false(clock.disconnect_advance_completed(callback))
	assert_eq(clock.advance(0), 0)
	assert_eq(calls, [1] as Array[int])
	clock._close()
	assert_false(clock.connect_advance_completed(callback))
	assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
	assert_false(clock.disconnect_advance_completed(callback))


func test_d5_completion_rejects_busy_registration_and_can_disconnect_during_handoff() -> void:
	var clock := SimulationClock.new()
	var calls: Array[String] = []
	var late := func() -> void: calls.append("unexpected")
	var own: Array[Callable] = []
	own.append(func() -> void:
		calls.append("tail")
		assert_false(clock.connect_advance_completed(late))
		assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
		assert_true(clock.disconnect_advance_completed(own[0]))
		assert_false(clock.disconnect_advance_completed(own[0]))
	)
	assert_true(clock.connect_advance_completed(own[0]))
	clock.at(0, func() -> void:
		calls.append("task")
		assert_false(clock.connect_advance_completed(late))
		assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
	)
	assert_eq(clock.run_until(func() -> bool:
		assert_false(clock.connect_advance_completed(late))
		assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
		return calls.size() == 1
	, 0, 1), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(calls, ["task", "tail"] as Array[String])
	assert_eq(clock.advance(0), 0)
	assert_eq(calls, ["task", "tail"] as Array[String])
	assert_true(clock._advance_completed.get_connections().is_empty())
	own.clear()
	clock._close()


func test_d5_close_releases_completion_callback_owner() -> void:
	for close_mode: int in [0, 1, 2]:
		var sim := Simulation.new(9)
		var clock := sim.clock
		var owner_ref := _install_completion_owner(clock)
		var late := func() -> void: pass
		assert_true(_ref_alive(owner_ref))
		if close_mode == 0:
			sim.dispose()
		elif close_mode == 1:
			clock.at(0, func() -> void:
				sim.dispose()
				assert_true(_ref_alive(owner_ref), "in-flight close retains the final handoff")
				assert_false(clock.connect_advance_completed(late))
				assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
				var registered: Callable = clock._advance_completed.get_connections()[0]["callable"]
				assert_false(clock.disconnect_advance_completed(registered))
			)
			assert_eq(clock.advance(0), 0)
		else:
			assert_true(clock.connect_advance_completed(func() -> void:
				sim.dispose()
				assert_true(_ref_alive(owner_ref), "close during handoff retains remaining connections")
				assert_false(clock.connect_advance_completed(late))
				assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
			))
			assert_eq(clock.advance(0), 0)
		assert_true(sim.is_disposed)
		assert_true(clock._advance_completed.get_connections().is_empty())
		assert_null(owner_ref.get_ref())
		assert_false(clock.connect_advance_completed(late))
		assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
		assert_false(clock.disconnect_advance_completed(late))
		assert_null(_try_install_closed_completion_owner(clock).get_ref())


func _try_install_closed_completion_owner(clock: SimulationClock) -> WeakRef:
	var owner := RefCounted.new()
	assert_false(clock.connect_advance_completed(_hold.bind(owner)))
	assert_push_error("SimulationClock: cannot connect completion while advancing or closed")
	return weakref(owner) as WeakRef


func _install_completion_owner(clock: SimulationClock) -> WeakRef:
	var owner := RefCounted.new()
	var callback := _hold.bind(owner)
	assert_true(clock.connect_advance_completed(callback))
	assert_false(clock.connect_advance_completed(callback))
	assert_push_error("SimulationClock: completion callback already connected")
	assert_eq(clock._advance_completed.get_connections().size(), 1)
	return weakref(owner) as WeakRef


func test_pause_revision_exhaustion_interrupts_manual_operations_without_committing_pause() -> void:
	const EXHAUSTED: int = 9223372036854775807
	for mode: String in ["advance", "run_until"]:
		var clock := SimulationClock.new()
		# Boundary input only; exercise the real pause/advance implementation.
		clock._pause_revision = EXHAUSTED
		var calls: Array[String] = []
		var completions: Array[int] = []
		assert_true(clock.connect_advance_completed(func() -> void:
			assert_true(clock.is_advancing())
			completions.append(clock.now_ms)
		))
		clock.at(10, func() -> void:
			calls.append("request")
			clock.pause(&"choice")
			assert_false(clock.is_paused(), "failed revision must not commit a pause")
			assert_eq(clock.pause_revision, EXHAUSTED)
		)
		clock.at(10, func() -> void: calls.append("same"))
		clock.at(20, func() -> void: calls.append("future"))
		if mode == "advance":
			assert_eq(clock.advance(100), 10)
		else:
			assert_eq(clock.run_until(func() -> bool: return false, 100, 100),
				SimulationClock.StopReason.PAUSED)
		assert_push_error("SimulationClock: pause revision exhausted")
		assert_eq(clock.now_ms, 10)
		assert_eq(calls, ["request"] as Array[String])
		assert_eq(completions, [10] as Array[int])
		assert_eq(clock.root_scope.pending_count(), 2)
		assert_eq(clock.next_due_ms(), 10)
		assert_false(clock.is_advancing())
		assert_false(clock.is_paused())
		assert_false(clock.is_faulted())
		# No committed pause, no permanent lock and no remaining time debt.
		assert_eq(clock.advance(20), 20)
		assert_eq(clock.now_ms, 30)
		assert_eq(calls, ["request", "same", "future"] as Array[String])
		assert_eq(completions, [10, 30] as Array[int])
		assert_eq(clock.pause_revision, EXHAUSTED)
		clock._close()


func test_exhausted_pause_revision_does_not_admit_invalid_reasons_or_change_idle_state() -> void:
	var clock := SimulationClock.new()
	clock._pause_revision = 9223372036854775807
	clock.pause(&"ui")
	assert_push_error("SimulationClock: pause revision exhausted")
	assert_false(clock.is_paused())
	var calls: Array[int] = []
	clock.at(3, func() -> void:
		clock.pause(&"")
		clock.pause(&"fault")
		calls.append(clock.now_ms)
	)
	clock.at(5, func() -> void: calls.append(clock.now_ms))
	assert_eq(clock.advance(10), 10, "invalid reasons do not interrupt an admitted operation")
	assert_push_error("SimulationClock: invalid pause reason or closed clock")
	assert_push_error("SimulationClock: invalid pause reason or closed clock")
	assert_eq(calls, [3, 5] as Array[int])
	assert_false(clock.is_paused())
	assert_false(clock.is_faulted())
	assert_eq(clock.pause_revision, 9223372036854775807)
	clock._close()


func test_owns_active_scope_checks_exact_registered_ancestry() -> void:
	var clock := SimulationClock.new()
	var parent := clock.root_scope.child()
	var child := parent.child()
	var leaf := child.child()
	var sibling := clock.root_scope.child()
	var other := SimulationClock.new()
	assert_true(clock.owns_active_scope(leaf, leaf))
	assert_true(clock.owns_active_scope(leaf, parent))
	assert_true(clock.owns_active_scope(leaf, clock.root_scope))
	assert_false(clock.owns_active_scope(parent, leaf))
	assert_false(clock.owns_active_scope(leaf, sibling))
	assert_false(clock.owns_active_scope(leaf, other.root_scope))
	assert_false(clock.owns_active_scope(TaskScope.new(clock, parent), parent))
	parent.cancel()
	assert_false(clock.owns_active_scope(leaf, parent))
	assert_true(clock.owns_active_scope(sibling))
	clock._close()
	other._close()
