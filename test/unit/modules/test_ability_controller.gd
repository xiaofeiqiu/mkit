extends GutTest


class StubContent:
	extends ContentService
	var _defs: Dictionary = {}

	func get_resource(id: String) -> Resource:
		return _defs.get(id, null)


class TestEntity extends EntityRoot:
	var cast_feedback_finishes: int = 0

	func on_cast_action_finished(_action: CastAction) -> void:
		cast_feedback_finishes += 1


class TestPool extends ResourcePoolComponent:
	var reject_spend: bool = false
	var spend_attempts: int = 0

	func spend(resource_id: String, amount: float) -> bool:
		spend_attempts += 1
		return false if reject_spend else super.spend(resource_id, amount)


class CompletionEffect extends GameEffect:
	var calls: int = 0

	func _apply_impl(_ctx: GameplayContext) -> EffectResult:
		calls += 1
		return EffectResult.ok(effect_id)


class _NeverCondition:
	extends Condition
	var calls: int = 0

	func evaluate(_ctx: GameplayContext) -> bool:
		calls += 1
		return false


class _AlwaysCondition:
	extends Condition

	func evaluate(_ctx: GameplayContext) -> bool:
		return true


func _make_ability(id: String, cooldown: float = 0.0) -> AbilityDefinition:
	var def := AbilityDefinition.new()
	def.ability_id = id
	def.cooldown = cooldown
	def.cast_time = 0.0
	def.cost_type = "none"
	def.cost_amount = 0.0
	def.conditions = []
	def.effects = []
	return def


var ctrl: AbilityController
var content: StubContent
var actions: ActionService
var time: TimeService
var entity: TestEntity
var pool: TestPool
var ctx: GameplayContext


func before_each() -> void:
	entity = _make_entity_root()
	content = StubContent.new()
	add_child_autofree(content)
	ServiceRegistry.register_service("content", content)
	actions = ActionService.new()
	add_child_autofree(actions)
	ServiceRegistry.register_service("actions", actions)
	time = TimeService.new()
	ServiceRegistry.register_service("time", time)
	ctrl = AbilityController.new()
	ctrl.name = "AbilityController"
	entity.get_node("Controllers").add_child(ctrl)
	add_child_autofree(entity)
	ctx = GameplayContext.new()
	ctx.source = entity


func _make_entity_root() -> TestEntity:
	var entity_root := TestEntity.new()
	entity_root.name = "AbilityEntity"
	var identity := EntityIdentity.new()
	identity.name = "EntityIdentity"
	identity.entity_id = "ability.entity"
	entity_root.add_child(identity)
	var receiver := CommandReceiver.new()
	receiver.name = "CommandReceiver"
	entity_root.add_child(receiver)
	var components := Node.new()
	components.name = "Components"
	entity_root.add_child(components)
	var stats := StatsComponent.new()
	stats.name = "StatsComponent"
	stats.base_stats = {"max_mana": 20.0}
	components.add_child(stats)
	stats.owner = entity_root
	pool = TestPool.new()
	pool.name = "ResourcePoolComponent"
	pool.starting_values = {"mana": 20.0}
	components.add_child(pool)
	pool.owner = entity_root
	var controllers := Node.new()
	controllers.name = "Controllers"
	entity_root.add_child(controllers)
	return entity_root


func after_each() -> void:
	ServiceRegistry.clear()


# --- register_ability ---


func test_tc_ab_01_register_returns_true_and_emits() -> void:
	content._defs["slam"] = _make_ability("slam")
	watch_signals(ctrl)
	var result := ctrl.register_ability("slam")
	assert_true(result)
	assert_true(ctrl.has_ability("slam"))
	assert_signal_emitted_with_parameters(ctrl, "ability_registered", ["slam"])


func test_tc_ab_02_register_same_twice_is_idempotent() -> void:
	content._defs["slam"] = _make_ability("slam")
	ctrl.register_ability("slam")
	var result := ctrl.register_ability("slam")
	assert_true(result)
	assert_eq(ctrl.abilities.size(), 1)


func test_tc_ab_03_register_empty_id_returns_false() -> void:
	var result := ctrl.register_ability("")
	assert_false(result)


func test_tc_ab_04_register_missing_definition_returns_false() -> void:
	var result := ctrl.register_ability("undefined_ability")
	assert_false(result)


# --- can_cast / get_cast_failure_reason ---


func test_tc_ab_05_can_cast_false_for_unregistered() -> void:
	var result := ctrl.can_cast("not_registered", ctx)
	assert_false(result)
	var reason := ctrl.get_cast_failure_reason("not_registered", ctx)
	assert_true(reason.begins_with("not_registered"))


func test_tc_ab_06_can_cast_true_for_valid_ready_ability() -> void:
	content._defs["dash"] = _make_ability("dash")
	ctrl.register_ability("dash")
	assert_true(ctrl.can_cast("dash", ctx))


func test_tc_ab_07_can_cast_false_when_on_cooldown() -> void:
	var def := _make_ability("dash", 2.0)
	content._defs["dash"] = def
	ctrl.register_ability("dash")
	ctrl.cast("dash", ctx)
	var result := ctrl.can_cast("dash", ctx)
	assert_false(result)
	assert_true(ctrl.get_cast_failure_reason("dash", ctx).begins_with("on_cooldown"))


func test_tc_ab_08_can_cast_false_when_null_context() -> void:
	content._defs["dash"] = _make_ability("dash")
	ctrl.register_ability("dash")
	assert_false(ctrl.can_cast("dash", null))
	assert_eq(ctrl.get_cast_failure_reason("dash", null), "missing_context")


func test_tc_ab_09_can_cast_false_when_disabled() -> void:
	var def := _make_ability("slam")
	content._defs["slam"] = def
	ctrl.register_ability("slam")
	(ctrl.abilities["slam"] as AbilityInstance).enabled = false
	var result := ctrl.can_cast("slam", ctx)
	assert_false(result)
	assert_true(ctrl.get_cast_failure_reason("slam", ctx).begins_with("disabled"))


# --- cast — instant ability ---


func test_tc_ab_10_cast_instant_emits_started_and_finished() -> void:
	content._defs["slash"] = _make_ability("slash")
	ctrl.register_ability("slash")
	watch_signals(ctrl)
	ctrl.cast("slash", ctx)
	assert_signal_emitted(ctrl, "ability_cast_started")
	assert_signal_emitted(ctrl, "ability_cast_finished")


func test_tc_ab_11_cast_starts_cooldown_and_emits() -> void:
	var def := _make_ability("slash", 1.5)
	content._defs["slash"] = def
	ctrl.register_ability("slash")
	watch_signals(ctrl)
	ctrl.cast("slash", ctx)
	assert_signal_emitted(ctrl, "cooldown_started")
	assert_false(ctrl.is_cooldown_ready("slash"))
	assert_true(ctrl.get_cooldown_remaining("slash") > 0.0)


func test_tc_ab_12_cast_false_for_unregistered_emits_failed() -> void:
	watch_signals(ctrl)
	var result := ctrl.cast("unknown", ctx)
	assert_false(result)
	assert_signal_emitted(ctrl, "ability_failed")


func test_tc_ab_13_cast_false_with_null_context_emits_failed() -> void:
	content._defs["slash"] = _make_ability("slash")
	ctrl.register_ability("slash")
	watch_signals(ctrl)
	var result := ctrl.cast("slash", null)
	assert_false(result)
	assert_signal_emitted_with_parameters(ctrl, "ability_failed", ["slash", "missing_context"])


# --- cooldown tick ---


func test_tc_ab_14_cooldown_remaining_decreases_after_process() -> void:
	var def := _make_ability("dash", 2.0)
	content._defs["dash"] = def
	ctrl.register_ability("dash")
	ctrl.cast("dash", ctx)
	var remaining_before := ctrl.get_cooldown_remaining("dash")
	ctrl._process(0.5)
	assert_true(ctrl.get_cooldown_remaining("dash") < remaining_before)


func test_tc_ab_15_ability_ready_once_cooldown_expires() -> void:
	var def := _make_ability("dash", 0.1)
	content._defs["dash"] = def
	ctrl.register_ability("dash")
	ctrl.cast("dash", ctx)
	ctrl._process(0.2)
	assert_true(ctrl.is_cooldown_ready("dash"))


# --- cost checking ---


func test_tc_ab_16_cast_fails_when_no_resource_for_cost() -> void:
	var def := _make_ability("fireball")
	def.cost_type = "mana"
	def.cost_amount = 30.0
	content._defs["fireball"] = def
	ctrl.register_ability("fireball")
	watch_signals(ctrl)
	var result := ctrl.cast("fireball", ctx)
	assert_false(result)
	assert_signal_emitted(ctrl, "ability_failed")


# --- condition evaluation ---


func test_tc_ab_17_cast_fails_when_condition_false() -> void:
	var condition := _NeverCondition.new()
	var def := _make_ability("slam")
	def.conditions = [condition]
	content._defs["slam"] = def
	ctrl.register_ability("slam")
	watch_signals(ctrl)
	var result := ctrl.cast("slam", ctx)
	assert_false(result)
	assert_signal_emitted(ctrl, "ability_failed")
	assert_eq(condition.calls, 1)


func test_tc_ab_18_cast_succeeds_when_all_conditions_pass() -> void:
	var def := _make_ability("slam")
	def.conditions = [_AlwaysCondition.new()]
	content._defs["slam"] = def
	ctrl.register_ability("slam")
	watch_signals(ctrl)
	var result := ctrl.cast("slam", ctx)
	assert_true(result)
	assert_signal_emitted(ctrl, "ability_cast_finished")


# --- channeled cast ---


func test_tc_ab_19_cast_with_cast_time_emits_started_not_finished() -> void:
	var def := _make_ability("charge")
	def.cast_time = 1.0
	content._defs["charge"] = def
	ctrl.register_ability("charge")
	watch_signals(ctrl)
	ctrl.cast("charge", ctx)
	assert_signal_emitted(ctrl, "ability_cast_started")
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	assert_eq(actions.active_actions.size(), 1)
	assert_eq(ctrl.active_cast_actions.size(), 1)


func test_tc_ab_20_cast_finished_fires_after_cast_time_elapses() -> void:
	var def := _make_ability("charge")
	def.cast_time = 0.5
	content._defs["charge"] = def
	ctrl.register_ability("charge")
	ctrl.cast("charge", ctx)
	watch_signals(ctrl)
	actions._process(0.6)
	assert_signal_emitted(ctrl, "ability_cast_finished")


func test_tc_ab_21_cast_with_cast_time_respects_pause() -> void:
	var def := _make_ability("charge")
	def.cast_time = 0.5
	content._defs["charge"] = def
	ctrl.register_ability("charge")
	ctrl.cast("charge", ctx)
	watch_signals(ctrl)
	time.set_paused(true)
	actions._process(0.6)
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	time.set_paused(false)
	actions._process(0.6)
	assert_signal_emitted(ctrl, "ability_cast_finished")


func test_tc_ab_22_cast_with_cast_time_fails_without_action_runner() -> void:
	var def := _make_ability("charge")
	def.cast_time = 0.5
	content._defs["charge"] = def
	ctrl.register_ability("charge")
	ServiceRegistry.unregister_service("actions")
	watch_signals(ctrl)
	var result := ctrl.cast("charge", ctx)
	assert_false(result)
	assert_signal_emitted_with_parameters(
		ctrl, "ability_failed", ["charge", "missing_action_runner"]
	)
	assert_eq(actions.active_actions.size(), 0)
	assert_eq(ctrl.active_cast_actions.size(), 0)
	assert_push_error("Mkit.actions(): module 'core' is not composed")


# --- unregister_ability ---


func test_tc_ab_23_unregister_removes_ability() -> void:
	content._defs["slash"] = _make_ability("slash")
	ctrl.register_ability("slash")
	ctrl.unregister_ability("slash")
	assert_false(ctrl.has_ability("slash"))


func test_tc_ab_24_unregister_nonexistent_is_safe() -> void:
	content._defs["slash"] = _make_ability("slash")
	ctrl.register_ability("slash")
	ctrl.unregister_ability("ghost_ability")
	assert_true(ctrl.has_ability("slash"))
	assert_eq(ctrl.abilities.size(), 1)

func _register_costed_ability(cast_time: float) -> void:
	var definition := _make_ability("costed", 5.0)
	definition.cost_type = "mana"
	definition.cost_amount = 5.0
	definition.cast_time = cast_time
	content._defs["costed"] = definition
	assert_true(ctrl.register_ability("costed"))


func test_canonical_source_mismatch_rejects_without_payment() -> void:
	_register_costed_ability(0.0)
	var other := Node.new()
	add_child_autofree(other)
	ctx.source = other
	watch_signals(ctrl)
	assert_false(ctrl.cast("costed", ctx))
	assert_eq(pool.get_current("mana"), 20.0)
	assert_signal_not_emitted(ctrl, "ability_cast_started")
	assert_signal_emitted_with_parameters(ctrl, "ability_failed", ["costed", "source_mismatch"])


func test_delayed_runner_rejection_does_not_charge() -> void:
	_register_costed_ability(1.0)
	actions._on_services_shutdown()
	watch_signals(ctrl)
	assert_false(ctrl.cast("costed", ctx))
	assert_eq(pool.get_current("mana"), 20.0)
	assert_signal_not_emitted(ctrl, "ability_cast_started")
	assert_eq(ctrl.active_cast_actions.size(), 0)


func test_instant_commit_rejects_nested_cast_and_detach() -> void:
	_register_costed_ability(0.0)
	var nested: Array[bool] = []
	ctrl.ability_cast_started.connect(func(_id: String) -> void:
		nested.append(ctrl.cast("costed", ctx))
		nested.append(entity.prepare_for_detach())
	)
	watch_signals(ctrl)
	assert_true(ctrl.cast("costed", ctx))
	assert_eq(nested, [false, false])
	assert_eq(pool.get_current("mana"), 15.0)
	assert_true(entity.is_runtime_ready())
	assert_signal_emit_count(ctrl, "ability_cast_finished", 1)


func test_resource_notification_closing_is_accepted_then_cancelled() -> void:
	_register_costed_ability(0.0)
	pool.resource_changed.connect(func(_id: String, _current: float, _max: float) -> void:
		entity.begin_runtime_closing()
	)
	watch_signals(ctrl)
	assert_true(ctrl.cast("costed", ctx))
	assert_eq(pool.get_current("mana"), 15.0)
	assert_signal_emit_count(ctrl, "ability_cast_started", 1)
	assert_signal_emit_count(ctrl, "ability_failed", 1)
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	assert_signal_not_emitted(ctrl, "cooldown_started")
	assert_eq(ctrl.active_cast_actions.size(), 0)


func test_delayed_started_notification_closing_cancels_before_start() -> void:
	_register_costed_ability(1.0)
	ctrl.ability_cast_started.connect(func(_id: String) -> void:
		entity.begin_runtime_closing()
	)
	watch_signals(ctrl)
	watch_signals(actions)
	assert_true(ctrl.cast("costed", ctx))
	assert_eq(pool.get_current("mana"), 15.0)
	assert_signal_emit_count(ctrl, "ability_cast_started", 1)
	assert_signal_not_emitted(actions, "action_started")
	assert_signal_emit_count(actions, "action_cancelled", 1)
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	assert_eq(ctrl.active_cast_actions.size(), 0)
	assert_eq(actions.active_actions.size(), 0)


func test_queued_delayed_source_cannot_complete_or_cooldown() -> void:
	_register_costed_ability(0.5)
	assert_true(ctrl.cast("costed", ctx))
	watch_signals(ctrl)
	entity.queue_free()
	actions._process(1.0)
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	assert_signal_not_emitted(ctrl, "cooldown_started")
	assert_eq(ctrl.active_cast_actions.size(), 0)
	assert_eq(actions.active_actions.size(), 0)


func test_delayed_cast_raw_detach_cancels_and_reentry_is_clean() -> void:
	_register_costed_ability(0.5)
	assert_true(ctrl.cast("costed", ctx))
	var action := ctrl.active_cast_actions[0]
	watch_signals(ctrl)
	watch_signals(actions)
	remove_child(entity)
	assert_false(entity.is_runtime_ready())
	assert_true(action.cancelled_flag)
	assert_eq(ctrl.active_cast_actions.size(), 0)
	actions._process(1.0)
	assert_eq(actions.active_actions.size(), 0)
	assert_signal_not_emitted(ctrl, "cooldown_started")
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	assert_signal_emit_count(actions, "action_cancelled", 1)
	add_child(entity)
	assert_true(entity.is_runtime_ready())
	assert_true(ctrl.has_ability("costed"))
	assert_true(ctrl.cast("costed", ctx))
	actions._process(1.0)
	assert_signal_emit_count(ctrl, "ability_cast_finished", 1)
	assert_signal_emit_count(ctrl, "cooldown_started", 1)


func _attach_completion_probe() -> CompletionEffect:
	var effects := EffectService.new()
	ServiceRegistry.register_service("effects", effects)
	var definition := content._defs["costed"] as AbilityDefinition
	var probe := CompletionEffect.new()
	probe.effect_id = "probe.cast.complete"
	definition.effects = [probe]
	return probe


func _assert_no_cast_completion(probe: CompletionEffect) -> void:
	assert_eq(probe.calls, 0)
	assert_signal_not_emitted(ctrl, "ability_cast_finished")
	assert_signal_not_emitted(ctrl, "cooldown_started")
	assert_eq(ctrl.get_cooldown_remaining("costed"), 0.0)
	assert_eq(ctrl.active_cast_actions.size(), 0)
	assert_eq(ctrl._cast_entries.size(), 0)


func test_final_spend_failure_rejects_instant_without_mutation() -> void:
	_assert_final_spend_failure(0.0)


func test_final_spend_failure_rejects_delayed_without_mutation() -> void:
	_assert_final_spend_failure(0.5)


func _assert_final_spend_failure(duration: float) -> void:
	_register_costed_ability(duration)
	var probe := _attach_completion_probe()
	pool.reject_spend = true
	assert_true(ctrl.can_cast("costed", ctx), "Preflight approves; actual spend must still be checked")
	watch_signals(pool)
	watch_signals(ctrl)
	watch_signals(actions)
	assert_false(ctrl.cast("costed", ctx))
	assert_eq(pool.spend_attempts, 1)
	assert_eq(pool.get_current("mana"), 20.0)
	assert_signal_not_emitted(pool, "resource_spent")
	assert_signal_not_emitted(pool, "resource_changed")
	assert_signal_not_emitted(ctrl, "ability_cast_started")
	assert_signal_emit_count(ctrl, "ability_failed", 1)
	assert_signal_emitted_with_parameters(ctrl, "ability_failed", ["costed", "cost_spend_failed"])
	assert_signal_not_emitted(actions, "action_started")
	assert_signal_not_emitted(actions, "action_cancelled")
	assert_eq(actions.active_actions.size(), 0)
	actions._process(1.0)
	_assert_no_cast_completion(probe)


func test_resource_spent_closure_cancels_accepted_instant_before_start() -> void:
	_assert_resource_spent_closure(0.0)


func test_resource_spent_closure_cancels_accepted_delayed_before_start() -> void:
	_assert_resource_spent_closure(0.5)


func _assert_resource_spent_closure(duration: float) -> void:
	_register_costed_ability(duration)
	var probe := _attach_completion_probe()
	var trace: Array[String] = []
	var accepted_actions: Array[GameAction] = []
	var start_effect := CompletionEffect.new()
	start_effect.effect_id = "probe.cast.start"
	var cancel_effect := CompletionEffect.new()
	cancel_effect.effect_id = "probe.cast.cancel"
	pool.resource_changed.connect(func(_id, _value, _max): trace.append("changed"))
	pool.resource_spent.connect(func(_id, _amount):
		trace.append("spent")
		ctrl.close_casts()
	)
	ctrl.ability_cast_started.connect(func(_id):
		trace.append("accepted")
		var action := ctrl.active_cast_actions[0]
		accepted_actions.append(action)
		action.on_start_effects = [start_effect]
		action.on_cancel_effects = [cancel_effect]
	)
	ctrl.ability_failed.connect(func(_id, _reason): trace.append("cancelled"))
	watch_signals(pool)
	watch_signals(ctrl)
	watch_signals(actions)
	assert_true(ctrl.cast("costed", ctx))
	assert_eq(trace, ["changed", "spent", "accepted", "cancelled"])
	assert_true(entity.is_runtime_ready(), "Only the controller was closed")
	assert_eq(pool.spend_attempts, 1)
	assert_eq(pool.get_current("mana"), 15.0)
	assert_signal_emit_count(pool, "resource_spent", 1)
	assert_signal_emit_count(ctrl, "ability_cast_started", 1)
	assert_signal_emit_count(ctrl, "ability_failed", 1)
	assert_signal_not_emitted(actions, "action_started")
	assert_signal_emit_count(actions, "action_cancelled", 1 if duration > 0.0 else 0)
	assert_eq(accepted_actions.size(), 1)
	if accepted_actions.size() == 1:
		var action := accepted_actions[0]
		assert_true(action.cancelled_flag)
		assert_false(action._started)
		assert_eq(action.elapsed, 0.0)
		assert_eq(action.completed.get_connections().size(), 0)
		assert_eq(action.cancelled.get_connections().size(), 0)
	actions._process(1.0)
	_assert_no_cast_completion(probe)
	assert_eq(start_effect.calls, 0)
	assert_eq(cancel_effect.calls, 0)
	assert_eq(entity.cast_feedback_finishes, 0)
	assert_eq(actions.active_actions.size(), 0)


func test_runner_action_started_controller_close_cancels_actual_start() -> void:
	_register_costed_ability(0.5)
	var probe := _attach_completion_probe()
	var started: Array[GameAction] = []
	var trace: Array[String] = []
	var cancel_effect := CompletionEffect.new()
	cancel_effect.effect_id = "probe.cast.cancel_started"
	pool.resource_spent.connect(func(_id, _amount): trace.append("spent"))
	ctrl.ability_cast_started.connect(func(_id): trace.append("accepted"))
	actions.action_started.connect(func(action: GameAction):
		trace.append("runner_started")
		started.append(action)
		action.on_cancel_effects = [cancel_effect]
		ctrl.close_casts()
	)
	ctrl.ability_failed.connect(func(_id, _reason): trace.append("cast_cancelled"))
	actions.action_cancelled.connect(func(_action, _reason): trace.append("runner_cancelled"))
	watch_signals(ctrl)
	watch_signals(actions)
	assert_true(ctrl.cast("costed", ctx))
	assert_true(entity.is_runtime_ready())
	assert_eq(trace, ["spent", "accepted", "runner_started", "cast_cancelled", "runner_cancelled"])
	assert_eq(pool.spend_attempts, 1)
	assert_eq(pool.get_current("mana"), 15.0)
	assert_signal_emit_count(ctrl, "ability_cast_started", 1)
	assert_signal_emit_count(ctrl, "ability_failed", 1)
	assert_signal_emit_count(actions, "action_started", 1)
	assert_signal_emit_count(actions, "action_cancelled", 1)
	assert_eq(started.size(), 1)
	if started.size() == 1:
		var action := started[0]
		assert_true(action._started)
		assert_true(action.cancelled_flag)
		assert_eq(action.completed.get_connections().size(), 0)
		actions._process(1.0)
		assert_eq(action.cancelled.get_connections().size(), 0)
		assert_eq(action.elapsed, 0.0)
	_assert_no_cast_completion(probe)
	assert_eq(entity.cast_feedback_finishes, 1)
	assert_eq(cancel_effect.calls, 1)
	assert_eq(actions.active_actions.size(), 0)
	assert_signal_not_emitted(actions, "action_completed")
