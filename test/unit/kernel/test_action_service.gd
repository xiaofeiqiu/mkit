extends GutTest


class InstantAction:
	extends GameAction

	func _on_start() -> void:
		complete()


class NeverEndingAction:
	extends GameAction

	func _on_start() -> void:
		pass


class RecordingAction:
	extends GameAction
	var last_delta: float = -1.0

	func _on_update(delta: float) -> void:
		last_delta = delta


var runner: ActionService


func before_each() -> void:
	ServiceRegistry.clear()
	runner = ActionService.new()
	add_child_autofree(runner)


func after_each() -> void:
	ServiceRegistry.clear()


# --- start_action ---


func test_tc_ar_01_start_action_returns_action_and_emits_started() -> void:
	var action := InstantAction.new()
	var ctx := ActionContext.new()
	watch_signals(runner)
	var result := runner.start_action(action, ctx)
	assert_eq(result, action)
	assert_signal_emitted(runner, "action_started")


func test_tc_ar_02_start_action_null_action_returns_null() -> void:
	var result := runner.start_action(null, ActionContext.new())
	assert_null(result)


func test_tc_ar_03_start_action_null_context_returns_null() -> void:
	var result := runner.start_action(InstantAction.new(), null)
	assert_null(result)


func test_tc_ar_04_started_action_appears_in_active_actions() -> void:
	var action := NeverEndingAction.new()
	runner.start_action(action, ActionContext.new())
	assert_true(runner.active_actions.has(action))


# --- action lifecycle — completion ---


func test_tc_ar_05_finished_action_removed_after_process() -> void:
	var action := InstantAction.new()
	runner.start_action(action, ActionContext.new())
	runner._process(0.016)
	assert_false(runner.active_actions.has(action))


func test_tc_ar_06_action_completed_signal_fires_when_finished() -> void:
	var action := InstantAction.new()
	runner.start_action(action, ActionContext.new())
	watch_signals(runner)
	runner._process(0.016)
	assert_signal_emitted(runner, "action_completed")


# --- action lifecycle — cancellation ---


func test_tc_ar_07_cancel_actions_for_source_cancels_matching() -> void:
	var source := Node.new()
	add_child_autofree(source)
	var action := NeverEndingAction.new()
	var ctx := ActionContext.new()
	ctx.source = source
	runner.start_action(action, ctx)
	watch_signals(runner)
	runner.cancel_actions_for_source(source, "test")
	runner._process(0.016)
	assert_signal_emitted(runner, "action_cancelled")
	assert_false(runner.active_actions.has(action))


func test_tc_ar_08_cancel_ignores_actions_from_other_sources() -> void:
	var src_a := Node.new()
	var src_b := Node.new()
	add_child_autofree(src_a)
	add_child_autofree(src_b)
	var action := NeverEndingAction.new()
	var ctx := ActionContext.new()
	ctx.source = src_a
	runner.start_action(action, ctx)
	runner.cancel_actions_for_source(src_b, "irrelevant")
	assert_true(runner.active_actions.has(action))


func test_tc_ar_09_cancel_with_null_source_is_safe() -> void:
	watch_signals(runner)
	runner.cancel_actions_for_source(null)
	assert_eq(runner.active_actions.size(), 0)
	assert_signal_not_emitted(runner, "action_cancelled")


# --- multiple concurrent actions ---


func test_tc_ar_10_multiple_actions_run_in_parallel() -> void:
	var a1 := NeverEndingAction.new()
	var a2 := NeverEndingAction.new()
	runner.start_action(a1, ActionContext.new())
	runner.start_action(a2, ActionContext.new())
	assert_eq(runner.active_actions.size(), 2)


func test_tc_ar_11_same_action_twice_rejects_second_execution() -> void:
	var action := NeverEndingAction.new()
	assert_eq(runner.start_action(action, ActionContext.new()), action)
	assert_null(runner.start_action(action, ActionContext.new()))
	assert_eq(runner.active_actions.size(), 1)
	assert_eq(action.cancelled.get_connections().size(), 1)


func test_tc_ar_12_services_ready_caches_time_for_scaled_delta() -> void:
	var time := TimeService.new()
	time.set_gameplay_time_scale(2.5)
	ServiceRegistry.register_service(TimeService.SERVICE_ID, time)
	ServiceRegistry.register_service(EffectService.SERVICE_ID, EffectService.new())
	runner._on_services_ready()
	var action := RecordingAction.new()
	runner.start_action(action, ActionContext.new())
	runner._process(0.2)
	assert_eq(action.last_delta, 0.5)


func test_tc_ar_13_action_uses_current_effect_service() -> void:
	ServiceRegistry.register_service(EffectService.SERVICE_ID, EffectService.new())
	var action := NeverEndingAction.new()
	action.on_complete_effects = [GameEffect.new()]
	runner.start_action(action, ActionContext.new())
	var current := EffectService.new()
	current.trace_enabled = true
	ServiceRegistry.replace_service(EffectService.SERVICE_ID, current)
	action.complete()
	assert_eq(current.recent_results.size(), 1)

class LifecycleProbe:
	extends GameAction
	var starts: int = 0
	var updates: int = 0
	var cancels: int = 0
	var completes: int = 0
	var on_tick: Callable
	var on_finish: Callable

	func _on_start() -> void:
		starts += 1

	func _on_update(_delta: float) -> void:
		updates += 1
		if on_tick.is_valid():
			on_tick.call()
		complete()

	func _on_cancel(_reason: String) -> void:
		cancels += 1

	func _on_complete() -> void:
		completes += 1
		if on_finish.is_valid():
			on_finish.call()


func _context(source: Node) -> ActionContext:
	var ctx := ActionContext.new()
	ctx.source = source
	return ctx


func test_queued_ancestor_rejects_before_commit_and_cancels_before_update() -> void:
	var parent := Node.new()
	add_child_autofree(parent)
	var source := Node.new()
	parent.add_child(source)
	var action := LifecycleProbe.new()
	assert_eq(runner.start_action(action, _context(source)), action)
	parent.queue_free()
	var rejected := LifecycleProbe.new()
	var commit := func() -> int:
		fail_test("invalid source must not reach the commit")
		return ActionService.CommitOutcome.ACCEPTED
	assert_null(runner.start_action(rejected, _context(source), commit))
	runner._process(0.0)
	assert_eq(action.updates, 0)
	assert_eq(action.completes, 0)
	assert_eq(action.cancels, 1)
	assert_eq(runner.active_actions.size(), 0)


func test_prior_action_can_invalidate_next_action_in_same_pass() -> void:
	var source := Node.new()
	add_child_autofree(source)
	var a := LifecycleProbe.new()
	var b := LifecycleProbe.new()
	var c := LifecycleProbe.new()
	a.on_tick = source.queue_free
	runner.start_action(a, ActionContext.new())
	runner.start_action(b, _context(source))
	runner.start_action(c, ActionContext.new())
	runner._process(0.1)
	assert_eq(a.completes, 1)
	assert_eq(b.updates, 0)
	assert_eq(b.cancels, 1)
	assert_eq(b.completes, 0)
	assert_eq(c.completes, 1)


func test_source_closing_inside_update_prevents_completion() -> void:
	var source := Node.new()
	add_child_autofree(source)
	var action := LifecycleProbe.new()
	action.on_tick = source.queue_free
	runner.start_action(action, _context(source))
	runner._process(0.1)
	assert_eq(action.updates, 1)
	assert_eq(action.completes, 0)
	assert_eq(action.cancels, 1)


func test_commit_rejection_has_no_observable_action_lifecycle() -> void:
	var action := LifecycleProbe.new()
	watch_signals(runner)
	assert_null(runner.start_action(action, ActionContext.new(), func() -> int:
		action.cancel("premature")
		return ActionService.CommitOutcome.REJECTED
	))
	assert_true(action.is_available_to_start())
	assert_eq(action.starts, 0)
	assert_eq(action.cancels, 0)
	assert_signal_not_emitted(runner, "action_started")
	assert_signal_not_emitted(runner, "action_cancelled")


func test_accepted_but_closed_commit_retires_without_hooks() -> void:
	var action := LifecycleProbe.new()
	watch_signals(runner)
	var result := runner.start_action(action, ActionContext.new(), func() -> int:
		return ActionService.CommitOutcome.ACCEPTED_CANCELLED
	)
	assert_eq(result, action)
	assert_true(action.cancelled_flag)
	assert_eq(action.starts, 0)
	assert_eq(action.cancels, 0)
	assert_eq(action.completes, 0)
	assert_eq(runner.active_actions.size(), 0)
	assert_signal_emit_count(runner, "action_cancelled", 1)
	assert_signal_not_emitted(runner, "action_started")


func test_valid_completion_is_not_rolled_back_when_finish_hook_closes_source() -> void:
	var source := Node.new()
	add_child_autofree(source)
	var action := LifecycleProbe.new()
	action.on_finish = source.queue_free
	watch_signals(runner)
	assert_eq(runner.start_action(action, _context(source)), action)
	runner._process(0.1)
	assert_eq(action.updates, 1)
	assert_eq(action.completes, 1)
	assert_eq(action.cancels, 0)
	assert_true(action.finished)
	assert_signal_emit_count(runner, "action_completed", 1)
	assert_signal_not_emitted(runner, "action_cancelled")
	runner._process(0.1)
	assert_signal_emit_count(runner, "action_completed", 1)


func test_freed_source_is_not_treated_as_sourceless() -> void:
	var source := Node.new()
	add_child(source)
	var action := LifecycleProbe.new()
	assert_eq(runner.start_action(action, _context(source)), action)
	source.free()
	assert_eq(action.source_failure_reason(), "source_freed")
	watch_signals(runner)
	runner._process(0.0)
	assert_true(action.cancelled_flag)
	assert_eq(action.updates, 0)
	assert_eq(action.completes, 0)
	assert_eq(action.cancels, 0)
	assert_eq(runner.active_actions.size(), 0)
	assert_signal_emit_count(runner, "action_cancelled", 1)
	assert_push_error("GameAction: source or context invalid during cancellation: source_freed")
