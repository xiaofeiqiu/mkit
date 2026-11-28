extends GutTest
## M0.3 纯对象契约测试；不依赖场景树、帧或真实时间。

class Probe extends State:
	var log: Array[String]
	var deny_enter: String = ""
	var deny_exit: String = ""
	var on_enter: Callable
	var on_exit: Callable
	var on_update: Callable
	var on_command: Callable
	var on_guard: Callable
	var on_restore: Callable
	var consumes: bool = false

	func _init(local_id: String, events: Array[String], default_child: String = "") -> void:
		super(local_id, default_child)
		log = events

	func can_enter(_ctx: Dictionary) -> String:
		log.append("guard+:" + id)
		if on_guard.is_valid():
			on_guard.call()
		return deny_enter

	func can_exit(_ctx: Dictionary) -> String:
		log.append("guard-:" + id)
		return deny_exit

	func enter(ctx: Dictionary) -> void:
		log.append("enter:" + id)
		if on_enter.is_valid():
			on_enter.call(ctx)

	func exit(ctx: Dictionary) -> void:
		log.append("exit:" + id)
		if on_exit.is_valid():
			on_exit.call(ctx)

	func update(_delta: float) -> void:
		log.append("update:" + id)
		if on_update.is_valid():
			on_update.call()

	func handle_command(_cmd: GameCommand) -> bool:
		log.append("command:" + id)
		if on_command.is_valid():
			on_command.call()
		return consumes

	func restore(_ctx: Dictionary) -> void:
		log.append("restore:" + id)
		if on_restore.is_valid():
			on_restore.call()


class RuntimeOwner extends RefCounted:
	var sm: StateMachine


var events: Array[String]
var sm: StateMachine


func before_each() -> void:
	events = []
	sm = StateMachine.new()


func after_each() -> void:
	if sm != null:
		sm.stop()
	sm = null


func _add(local_id: String, parent: String = "", default_child: String = "") -> Probe:
	var state := Probe.new(local_id, events, default_child)
	assert_true(sm.add_state(state, parent))
	return state


func _command() -> GameCommand:
	var cmd := GameCommand.new()
	cmd.command_id = "fixed-command"
	cmd.command_type = "test"
	return cmd


func _observe() -> void:
	sm.state_changed.connect(_on_changed)
	sm.transition_failed.connect(_on_failed)


func _on_changed(from_path: String, to_path: String, reason: String) -> void:
	events.append("changed:%s>%s:%s" % [from_path, to_path, reason])
	assert_eq(sm.get_current_path(), to_path)


func _on_failed(from_path: String, to_path: String, reason: String) -> void:
	events.append("failed:%s>%s:%s" % [from_path, to_path, reason])
	assert_eq(sm.get_current_path(), from_path)


func test_sm01_explicit_start_stop_restart_and_noop() -> void:
	_add("A")
	_add("B")
	_observe()
	assert_eq(sm.get_current_path(), "")
	assert_false(sm.can_accept_command())
	assert_false(sm.transition_to("A"))
	assert_false(sm.handle_command(_command()))
	assert_true(sm.start("A"))
	assert_eq(events, ["guard+:A", "enter:A", "changed:>A:"])
	events.clear()
	assert_false(sm.start("B"))
	assert_true(sm.transition_to("A"))
	assert_eq(events, [])
	sm.blackboard.set_value("temporary", 9)
	assert_true(sm.stop())
	assert_eq(events, ["exit:A", "changed:A>:stop"])
	assert_eq(sm.blackboard.get_value("temporary"), 9)
	events.clear()
	assert_true(sm.stop())
	assert_eq(events, [])
	assert_true(sm.start("B"))
	assert_eq(sm.get_current_path(), "B")


func test_sm02_registration_and_frozen_topology() -> void:
	for invalid in ["", ".", "..", "A/B", " A", "A ", "A\tB", "A\nB"]:
		assert_false(sm.add_state(State.new(invalid)))
	assert_false(sm.add_state(State.new("X"), "unknown"))
	var root := _add("A", "", "B")
	assert_false(sm.add_state(State.new("A")))
	assert_false(sm.add_state(root))
	var other := StateMachine.new()
	assert_false(other.add_state(root))
	root.id = "new"
	root.initial_child_id = ""
	assert_eq(root.id, "A")
	assert_eq(root.initial_child_id, "B")
	assert_false(sm.start("A"))
	assert_eq(sm.get_current_path(), "")
	_add("B", "A")
	_add("AB")
	assert_true(sm.start("A"))
	assert_true(sm.is_in("A"))
	assert_false(sm.is_in("AB"))
	assert_false(sm.add_state(State.new("C")))
	assert_true(sm.stop())
	assert_false(sm.add_state(State.new("C")))


func test_sm02_first_guard_rejection_does_not_freeze_but_locks_during_hook() -> void:
	var a := _add("A")
	a.deny_enter = "not_ready"
	a.on_guard = func():
		assert_true(sm.is_busy())
		assert_false(sm.add_state(State.new("illegal")))
		assert_false(sm.start("A"))
		assert_false(sm.request_transition("A"))
	assert_false(sm.start("A"))
	assert_true(sm.add_state(State.new("B")))
	a.deny_enter = ""
	a.on_enter = func(_ctx):
		assert_false(sm.add_state(State.new("illegal")))
		assert_eq(sm.get_current_path(), "A")
	assert_true(sm.start("A"))
	assert_false(sm.transition_to("illegal"))


func test_sm03_canonical_lca_and_complete_guard_order() -> void:
	_add("Root", "", "A")
	_add("A", "Root", "X")
	_add("X", "Root/A")
	_add("B", "Root", "Y")
	_add("Y", "Root/B")
	_add("Outside")
	_observe()
	assert_true(sm.start("Root"))
	assert_eq(sm.get_current_path(), "Root/A/X")
	events.clear()
	assert_true(sm.transition_to("Root/B"))
	assert_eq(events, [
		"guard-:X", "guard-:A", "guard+:B", "guard+:Y",
		"exit:X", "exit:A", "enter:B", "enter:Y",
		"changed:Root/A/X>Root/B/Y:"
	])
	events.clear()
	assert_true(sm.transition_to("Root/B"))
	assert_eq(events, [])
	assert_true(sm.transition_to("Root"))
	assert_eq(sm.get_current_path(), "Root/A/X")
	events.clear()
	assert_true(sm.transition_to("Outside"))
	assert_eq(events, [
		"guard-:X", "guard-:A", "guard-:Root", "guard+:Outside",
		"exit:X", "exit:A", "exit:Root", "enter:Outside",
		"changed:Root/A/X>Outside:"
	])


func test_sm03_parent_without_default_can_be_active_endpoint() -> void:
	_add("Root")
	_add("Child", "Root")
	assert_true(sm.start("Root"))
	assert_eq(sm.get_current_path(), "Root")
	assert_true(sm.transition_to("Root/Child"))
	events.clear()
	assert_true(sm.transition_to("Root"))
	assert_eq(events, ["guard-:Child", "exit:Child"])


func test_sm04_default_child_guard_denial_is_preflight_only() -> void:
	var a := _add("A")
	_add("B", "", "C")
	var c := _add("C", "B")
	c.deny_enter = "missing_target"
	_observe()
	assert_true(sm.start("A"))
	events.clear()
	assert_false(sm.transition_to("B"))
	assert_eq(events, [
		"guard-:A", "guard+:B", "guard+:C",
		"failed:A>B:can_enter B/C: missing_target"
	])
	assert_eq(sm.get_current_path(), "A")
	assert_eq(sm.last_failed_transition_reason, "can_enter B/C: missing_target")
	a.deny_exit = "locked"
	events.clear()
	assert_false(sm.transition_to("B"))
	assert_eq(events, ["guard-:A", "failed:A>B:can_exit A: locked"])
	events.clear()
	assert_true(sm.stop())
	assert_eq(events, ["exit:A", "changed:A>:stop"])


func test_sm05_fifo_and_queued_context_copy() -> void:
	var a := _add("A")
	var b := _add("B")
	var c := _add("C")
	_add("D")
	_add("E")
	a.on_exit = func(_ctx):
		if sm.get_current_path() == "A":
			assert_true(sm.request_transition("C"))
	b.on_enter = func(_ctx):
		var payload := {"reason": "original", "nested": [1]}
		assert_true(sm.request_transition("D", payload))
		payload["reason"] = "mutated"
		payload["nested"][0] = 2
	c.on_enter = func(_ctx):
		assert_true(sm.request_transition("E"))
	_observe()
	assert_true(sm.start("A"))
	events.clear()
	assert_true(sm.transition_to("B"))
	var changes: Array[String] = []
	for event in events:
		if event.begins_with("changed:"):
			changes.append(event)
	assert_eq(changes, [
		"changed:A>B:", "changed:B>C:", "changed:C>D:original", "changed:D>E:"
	])
	assert_eq(sm.get_current_path(), "E")


func test_sm05_update_chain_finishes_before_transition_and_failure_does_not_stop_fifo() -> void:
	var root := _add("Root", "", "A")
	_add("A", "Root")
	_add("B")
	root.on_update = func():
		assert_true(sm.request_transition("unknown"))
		assert_true(sm.request_transition("B"))
	_observe()
	assert_true(sm.start("Root"))
	events.clear()
	sm.update(0.1)
	assert_eq(events, [
		"update:Root", "update:A", "failed:Root/A>unknown:unknown or invalid state path: unknown",
		"guard-:A", "guard-:Root", "guard+:B", "exit:A", "exit:Root", "enter:B",
		"changed:Root/A>B:"
	])


func test_sm06_notification_and_stop_reentry_rejected() -> void:
	var a := _add("A")
	_add("B")
	sm.state_changed.connect(func(_from, _to, _reason):
		assert_true(sm.is_busy())
		assert_false(sm.can_accept_command())
		assert_false(sm.request_transition("B"))
		assert_false(sm.transition_to("B"))
		assert_false(sm.stop())
		assert_false(sm.handle_command(_command()))
		assert_eq(sm.snapshot(), {})
	)
	a.on_exit = func(_ctx):
		assert_false(sm.request_transition("B"))
	assert_true(sm.start("A"))
	assert_true(sm.stop())
	assert_eq(sm.get_current_path(), "")


func test_sm06_exact_limit_counts_noops_and_guard_failures() -> void:
	var a := _add("A")
	a.on_update = func():
		for i in range(64):
			assert_true(sm.request_transition("A" if i % 2 == 0 else "unknown"))
	assert_true(sm.start("A"))
	sm.update(0.0)
	assert_false(sm.is_faulted())
	assert_eq(sm.get_current_path(), "A")
	assert_eq(sm.last_failed_transition_reason, "unknown or invalid state path: unknown")


func test_sm06_start_chain_limit_is_sticky_and_stop_recovers() -> void:
	var a := _add("A")
	var b := _add("B")
	a.on_enter = func(_ctx):
		assert_true(sm.request_transition("B"))
	b.on_enter = func(_ctx):
		assert_true(sm.request_transition("A"))
	_observe()
	assert_true(sm.start("A"))
	assert_true(sm.is_faulted())
	assert_eq(sm.get_current_path(), "B")
	assert_eq(sm.last_failed_transition_reason, "chain_limit_exceeded")
	assert_eq(events.count("failed:B>A:chain_limit_exceeded"), 1)
	assert_false(sm.can_accept_command())
	assert_false(sm.request_transition("A"))
	assert_false(sm.transition_to("A"))
	assert_false(sm.handle_command(_command()))
	assert_eq(sm.snapshot(), {})
	assert_false(sm.restore({"active_path": "A"}).is_empty())
	assert_eq(sm.last_failed_transition_reason, "chain_limit_exceeded")
	assert_true(sm.stop())
	assert_false(sm.is_faulted())
	assert_eq(sm.last_failed_transition_reason, "")
	a.on_enter = Callable()
	b.on_enter = Callable()
	assert_true(sm.start("A"))


func test_sm07_unhandled_request_is_discarded_and_command_bubbles() -> void:
	var root := _add("Root", "", "A")
	var leaf := _add("A", "Root")
	_add("B")
	_add("C")
	leaf.on_command = func():
		assert_true(sm.request_transition("B"))
	root.on_command = func():
		assert_true(sm.request_transition("C"))
	root.consumes = true
	assert_true(sm.start("Root"))
	events.clear()
	var cmd := _command()
	assert_true(sm.handle_command(cmd))
	assert_false(cmd.consumed)
	assert_eq(sm.get_current_path(), "C")
	assert_eq(events, ["command:A", "command:Root", "guard-:A", "guard-:Root",
		"guard+:C", "exit:A", "exit:Root", "enter:C"])
	cmd.mark_consumed()
	assert_false(sm.handle_command(cmd))
	assert_false(sm.handle_command(null))


func test_sm07_consumed_command_remains_consumed_intent_on_guard_failure() -> void:
	var a := _add("A")
	var b := _add("B")
	a.consumes = true
	a.on_command = func():
		assert_true(sm.request_transition("B"))
	b.deny_enter = "denied"
	assert_true(sm.start("A"))
	assert_true(sm.handle_command(_command()))
	assert_eq(sm.get_current_path(), "A")
	assert_eq(sm.last_failed_transition_reason, "can_enter B: denied")


func test_sm08_restore_strict_schema_and_rebuilds_blackboard() -> void:
	var root := _add("Root", "", "A")
	var a := _add("A", "Root")
	_observe()
	assert_true(sm.start("Root"))
	var saved := sm.snapshot()
	assert_eq(saved, {"active_path": "Root/A"})
	assert_false(sm.restore(saved).is_empty())
	assert_true(sm.stop())
	sm.blackboard.set_value("old", 42)
	events.clear()
	for bad in [{}, {"active_path": 3}, {"active_path": "Root"},
			{"active_path": "missing"}, {"active_path": "Root/A", "extra": true}]:
		assert_false(sm.restore(bad).is_empty())
		assert_eq(sm.get_current_path(), "")
		assert_eq(sm.blackboard.get_value("old"), 42)
		assert_eq(events, [])
	root.on_restore = func():
		assert_eq(sm.get_current_path(), "Root/A")
		assert_false(sm.blackboard.has_value("old"))
		assert_false(sm.request_transition("Root"))
		assert_false(sm.add_state(State.new("illegal")))
		sm.blackboard.set_value("rebuilt", 1)
	a.on_restore = func():
		assert_eq(sm.blackboard.get_value("rebuilt"), 1)
	assert_eq(sm.restore(saved), [])
	assert_eq(events, ["restore:Root", "restore:A"])
	assert_eq(sm.snapshot(), saved)
	saved["active_path"] = "mutated"
	assert_eq(sm.snapshot(), {"active_path": "Root/A"})


func test_sm09_independent_machines_same_inputs_same_log() -> void:
	var left_events: Array[String] = []
	var right_events: Array[String] = []
	var left := StateMachine.new()
	var right := StateMachine.new()
	for pair in [[left, left_events], [right, right_events]]:
		var machine: StateMachine = pair[0]
		var log: Array[String] = pair[1]
		assert_true(machine.add_state(Probe.new("A", log)))
		assert_true(machine.add_state(Probe.new("B", log)))
		assert_true(machine.start("A"))
	assert_true(left.transition_to("B"))
	assert_eq(right.get_current_path(), "A")
	left.blackboard.set_value("local", true)
	assert_false(right.blackboard.has_value("local"))
	assert_true(right.transition_to("B"))
	assert_eq(left_events, right_events)
	assert_true(left.stop())
	assert_true(right.stop())
	assert_eq(left_events, right_events)


func test_sm10_weak_owner_and_state_back_references() -> void:
	var runtime := RuntimeOwner.new()
	runtime.sm = StateMachine.new(runtime)
	var state := State.new("A")
	assert_true(runtime.sm.add_state(state))
	assert_true(runtime.sm.start("A"))
	var owner_ref: WeakRef = weakref(runtime)
	var machine_ref: WeakRef = weakref(runtime.sm)
	assert_true(runtime.sm.stop())
	runtime = null
	assert_null(owner_ref.get_ref())
	assert_null(machine_ref.get_ref())
	assert_null(state.machine)
	assert_null(state.owner)
	var other := StateMachine.new()
	assert_false(other.add_state(state))


func test_sm10_invalidated_owner_rejects_new_drives() -> void:
	var runtime := RuntimeOwner.new()
	var machine := StateMachine.new(runtime)
	assert_true(machine.add_state(State.new("A")))
	assert_true(machine.start("A"))
	runtime = null
	assert_false(machine.can_accept_command())
	assert_false(machine.transition_to("A"))
	assert_false(machine.request_transition("A"))
	assert_eq(machine.snapshot(), {})
	assert_false(machine.stop())


func test_sm10_repeated_create_stop_release() -> void:
	for i in range(100):
		var machine := StateMachine.new()
		var state := State.new("A")
		assert_true(machine.add_state(state))
		assert_true(machine.start("A"))
		assert_true(machine.stop())
		var machine_ref: WeakRef = weakref(machine)
		var state_ref: WeakRef = weakref(state)
		state = null
		machine = null
		assert_null(machine_ref.get_ref())
		assert_null(state_ref.get_ref())


func test_sm07_flat_unhandled_and_leaf_command_identity() -> void:
	var a := _add("A")
	var b := _add("B")
	assert_true(sm.start("A"))
	assert_false(sm.handle_command(_command()))
	assert_eq(sm.get_current_path(), "A")
	assert_true(sm.transition_to("B"))
	events.clear()
	sm.update(0.25)
	assert_eq(events, ["update:B"])
	assert_eq(sm.get_current_path(), "B")


func test_sm06_chain_limit_applies_to_transition_command_and_update() -> void:
	var a := _add("A")
	var b := _add("B")
	var c := _add("C")
	b.on_enter = func(_ctx):
		assert_true(sm.request_transition("C"))
	c.on_enter = func(_ctx):
		assert_true(sm.request_transition("B"))
	a.on_command = func():
		assert_true(sm.request_transition("B"))
	a.consumes = true
	a.on_update = func():
		assert_true(sm.request_transition("B"))
	_observe()
	for drive in ["transition", "command", "update"]:
		assert_true(sm.start("A"))
		events.clear()
		match drive:
			"transition":
				assert_true(sm.transition_to("B"))
			"command":
				assert_true(sm.handle_command(_command()))
			"update":
				sm.update(0.1)
		assert_true(sm.is_faulted(), drive)
		assert_eq(sm.get_current_path(), "C", drive)
		assert_eq(events.count("failed:C>B:chain_limit_exceeded"), 1, drive)
		assert_eq(sm.snapshot(), {})
		assert_true(sm.stop())


func test_sm08_stable_snapshot_boundary_before_next_operation() -> void:
	var initial := _add("Explore")
	var boundary := _add("Boundary")
	var next := _add("Encounter")
	initial.consumes = true
	initial.on_command = func():
		assert_true(sm.request_transition("Boundary"))
	boundary.on_enter = func(_ctx):
		assert_eq(sm.snapshot(), {}, "No capture from an in-flight hook")
	assert_true(sm.start("Explore"))
	assert_true(sm.handle_command(_command()))
	var checkpoint := sm.snapshot()
	assert_eq(checkpoint, {"active_path": "Boundary"})
	assert_true(sm.transition_to("Encounter"))
	assert_eq(sm.snapshot(), {"active_path": "Encounter"})
	assert_eq(checkpoint, {"active_path": "Boundary"})


func test_sm08_fresh_and_reused_restore_rebuild_identical_transient_data() -> void:
	var old_log: Array[String] = []
	var fresh_log: Array[String] = []
	var old := StateMachine.new()
	var fresh := StateMachine.new()
	var old_state := Probe.new("A", old_log)
	var fresh_state := Probe.new("A", fresh_log)
	assert_true(old.add_state(old_state))
	assert_true(fresh.add_state(fresh_state))
	old_state.on_restore = func():
		old_state.blackboard.set_value("rebuilt", 7)
	fresh_state.on_restore = func():
		fresh_state.blackboard.set_value("rebuilt", 7)
	assert_true(old.start("A"))
	var saved := old.snapshot()
	assert_true(old.stop())
	old.blackboard.set_value("stale", 99)
	old_log.clear()
	assert_true(old.restore(saved).is_empty())
	assert_true(fresh.restore(saved).is_empty())
	assert_eq(old_log, fresh_log)
	assert_eq(old.blackboard.to_debug_dict(), fresh.blackboard.to_debug_dict())
	assert_false(old.blackboard.has_value("stale"))
	assert_true(old.stop())
	assert_true(fresh.stop())
	# Remove the fixture's own self-capturing callables before releasing its states.
	old_state.on_restore = Callable()
	fresh_state.on_restore = Callable()
