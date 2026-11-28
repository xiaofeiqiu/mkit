extends GutTest


const SAVE_PATH := "/tmp/mkit_gameplay_pipeline_integration_save.json"


class PassingCondition:
	extends Condition

	func _evaluate_impl(_context: GameplayContext) -> bool:
		return true


class FailingCondition:
	extends Condition
	var reason: String = "blocked_by_condition"

	func _evaluate_impl(_context: GameplayContext) -> bool:
		return false

	func get_failure_reason(_context: GameplayContext) -> String:
		return reason


class ProbeEffect:
	extends GameEffect
	var calls: Array[String] = []
	var payload_key: String = "marker"

	func _apply_impl(context: GameplayContext) -> EffectResult:
		calls.append(effect_id)
		return EffectResult.ok(
			effect_id, {"value": str(context.get_payload_value(payload_key, ""))}
		)


class FailingEffect:
	extends GameEffect
	var calls: Array[String] = []
	var reason: String = "probe_failure"

	func _apply_impl(_context: GameplayContext) -> EffectResult:
		calls.append(effect_id)
		return EffectResult.fail(effect_id, reason)


class TraceEventEffect:
	extends GameEffect
	var event_type: String = "int_trace"

	func _apply_impl(context: GameplayContext) -> EffectResult:
		var payload := {
			"trace_id": str(context.get_payload_value("trace_id", "")),
			"marker": str(context.get_payload_value("marker", "")),
			"ability_id": str(context.get_payload_value("ability_id", "")),
			"position": context.position,
			"direction": context.direction
		}
		var events: EventService = null
		if ServiceRegistry.has_service("events"):
			events = ServiceRegistry.get_port("events") as EventService
		if events != null:
			events.emit_domain_event(
				DomainEvent.create(event_type, _get_entity_id(context.source), "", payload)
			)
		return EffectResult.ok(effect_id, payload)

	func _get_entity_id(entity: Node) -> String:
		if entity == null:
			return ""
		var identity := entity.get_node_or_null("EntityIdentity") as EntityIdentity
		return identity.entity_id if identity != null else str(entity.name)


class PipelineIdleState:
	extends State
	var transition_trace: Array[String] = []

	func enter(_context: Dictionary = {}) -> void:
		transition_trace.append("enter:idle")

	func exit(_context: Dictionary = {}) -> void:
		transition_trace.append("exit:idle")

	func handle_command(command: GameCommand) -> bool:
		if command.command_type != BuiltinCommands.CAST_ABILITY:
			return false
		var gameplay_context := GameplayContext.from_command(command, (owner as Node))
		var action_context := ActionContext.from_command(command, (owner as Node))
		blackboard.set_value("last_command_type", command.command_type)
		blackboard.set_value("payload_marker", str(command.payload.get("marker", "")))
		blackboard.set_value(
			"gameplay_context_marker", str(gameplay_context.get_payload_value("marker", ""))
		)
		blackboard.set_value(
			"action_context_marker", str(action_context.get_payload_value("marker", ""))
		)
		blackboard.set_value("gameplay_context_position", gameplay_context.position)
		blackboard.set_value("action_context_direction", action_context.direction)
		return request_transition("root/cast", {"command": command, "reason": command.command_type})


class PipelineCastState:
	extends State
	var transition_trace: Array[String] = []

	func enter(context: Dictionary = {}) -> void:
		transition_trace.append("enter:cast")
		var command := context.get("command", null) as GameCommand
		if command == null:
			blackboard.set_value("last_cast_result", false)
			blackboard.set_value("last_cast_failure", "missing_command")
			return
		var gameplay_context := GameplayContext.from_command(command, (owner as Node))
		var action_context := ActionContext.from_command(command, (owner as Node))
		var ability_id := str(gameplay_context.get_payload_value("ability_id", ""))
		blackboard.set_value("cast_context_ability_id", ability_id)
		blackboard.set_value(
			"cast_action_context_trace_id", str(action_context.get_payload_value("trace_id", ""))
		)
		var abilities := (
			(owner as Node).get_node_or_null("Controllers/AbilityController") as AbilityController
		)
		if abilities == null:
			blackboard.set_value("last_cast_result", false)
			blackboard.set_value("last_cast_failure", "missing_ability_controller")
			return
		if not abilities.ability_cast_finished.is_connected(_on_ability_cast_finished):
			abilities.ability_cast_finished.connect(_on_ability_cast_finished)
		if not abilities.ability_failed.is_connected(_on_ability_failed):
			abilities.ability_failed.connect(_on_ability_failed)
		var result := abilities.cast(ability_id, gameplay_context)
		blackboard.set_value("last_cast_result", result)

	func exit(_context: Dictionary = {}) -> void:
		transition_trace.append("exit:cast")
		var root := owner as EntityRoot
		if root != null:
			var abilities := root.get_controller("AbilityController") as AbilityController
			if is_instance_valid(abilities):
				if abilities.ability_cast_finished.is_connected(_on_ability_cast_finished):
					abilities.ability_cast_finished.disconnect(_on_ability_cast_finished)
				if abilities.ability_failed.is_connected(_on_ability_failed):
					abilities.ability_failed.disconnect(_on_ability_failed)

	func _on_ability_cast_finished(ability_id: String) -> void:
		blackboard.set_value("last_finished_ability_id", ability_id)
		request_transition("root/idle", {"reason": "cast_finished"})

	func _on_ability_failed(ability_id: String, reason: String) -> void:
		blackboard.set_value("last_failed_ability_id", ability_id)
		blackboard.set_value("last_cast_failure", reason)


class PipelineEntity extends EntityRoot:
	var cast_feedback_finishes: int = 0

	func on_cast_action_finished(_action: CastAction) -> void:
		cast_feedback_finishes += 1

	func _requires_state_machine() -> bool:
		return true

	func _configure_state_machine() -> bool:
		var trace: Array[String] = []
		var sm := StateMachine.new(self)
		var idle := PipelineIdleState.new("idle")
		idle.transition_trace = trace
		var cast := PipelineCastState.new("cast")
		cast.transition_trace = trace
		return sm.add_state(State.new("root", "idle")) and sm.add_state(idle, "root") and sm.add_state(cast, "root") and start_state_machine(sm, "root/idle")

	func _on_runtime_stopping() -> void:
		var abilities := get_controller("AbilityController") as AbilityController
		if is_instance_valid(abilities):
			abilities.close_casts()


func after_each() -> void:
	IntTestHelpers.remove_file(SAVE_PATH)
	IntTestHelpers.cleanup_service_registry()


func test_tc_int_game_01_command_to_ability_to_inventory_event() -> void:
	_boot_gameplay()
	var player := _make_player(["ability.int.grant"])
	var router := ServiceRegistry.get_port("commands") as CommandService
	var actions := ServiceRegistry.get_port("actions") as ActionService
	var events := ServiceRegistry.get_port("events") as EventService
	var receiver := player.get_node("CommandReceiver") as CommandReceiver
	var state_machine := player.get_state_machine()
	var abilities := player.get_node("Controllers/AbilityController") as AbilityController
	var inventory := player.get_node("Controllers/InventoryController") as InventoryController
	var resources := player.get_node("Components/ResourcePoolComponent") as ResourcePoolComponent

	watch_signals(router)
	watch_signals(actions)
	watch_signals(events)
	watch_signals(abilities)
	watch_signals(inventory)
	watch_signals(resources)

	var command := GameCommand.create(
		BuiltinCommands.CAST_ABILITY,
		"input",
		"player.int",
		{
			"ability_id": "ability.int.grant",
			"marker": "grant-main",
			"position": Vector2(12.0, 8.0),
			"direction": Vector2.RIGHT
		}
	)
	assert_true(router.dispatch(command))
	assert_true(command.consumed)
	assert_eq(receiver.command_history.size(), 1)
	assert_eq(receiver.command_history[0], command)
	assert_eq(state_machine.get_current_path(), "root/cast")
	assert_signal_emitted(router, "command_dispatched")
	assert_signal_not_emitted(router, "command_failed")
	assert_signal_emitted(actions, "action_started")
	assert_signal_emitted_with_parameters(abilities, "ability_cast_started", ["ability.int.grant"])
	assert_signal_emitted_with_parameters(resources, "resource_spent", ["mana", 12.0])
	assert_eq(resources.get_current("mana"), 18.0)
	assert_null(inventory.find_item_by_definition("item.int.reward"))
	assert_eq(actions.active_actions.size(), 1)
	assert_eq(actions.active_actions[0].context.get_payload_value("marker", ""), "grant-main")

	actions._process(0.3)

	var item := inventory.find_item_by_definition("item.int.reward")
	assert_not_null(item)
	assert_eq(item.quantity, 3)
	assert_eq(actions.active_actions.size(), 0)
	assert_eq(state_machine.get_current_path(), "root/idle")
	assert_true(abilities.get_cooldown_remaining("ability.int.grant") > 0.0)
	assert_signal_emitted(actions, "action_completed")
	assert_signal_emitted_with_parameters(
		abilities, "ability_cast_finished", ["ability.int.grant"]
	)
	assert_signal_emitted(inventory, "item_added")
	assert_signal_emitted(inventory, "inventory_changed")
	var evt_inventory_changed_1 := DomainEventAsserts.last_event(events, "inventory_changed")
	assert_not_null(evt_inventory_changed_1)
	assert_eq(evt_inventory_changed_1.source_id, "player.int")
	assert_eq(_latest_event(events).event_type, "inventory_changed")
	assert_eq(_latest_event(events).payload.get("item_id", ""), "item.int.reward")

	resources.restore("mana", 99.0)
	assert_signal_emitted(resources, "resource_restored")
	assert_eq(resources.get_current("mana"), 40.0)


func test_tc_int_game_02_failed_condition_blocks_effects_and_emits_failure() -> void:
	_boot_gameplay()
	var player := _make_player(["ability.int.blocked"])
	var router := ServiceRegistry.get_port("commands") as CommandService
	var actions := ServiceRegistry.get_port("actions") as ActionService
	var effects := ServiceRegistry.get_port("effects") as EffectService
	var abilities := player.get_node("Controllers/AbilityController") as AbilityController
	var inventory := player.get_node("Controllers/InventoryController") as InventoryController
	var resources := player.get_node("Components/ResourcePoolComponent") as ResourcePoolComponent
	var state_machine := player.get_state_machine()

	watch_signals(router)
	watch_signals(actions)
	watch_signals(abilities)
	watch_signals(inventory)
	watch_signals(resources)

	var command := GameCommand.create(
		BuiltinCommands.CAST_ABILITY,
		"input",
		"player.int",
		{"ability_id": "ability.int.blocked", "marker": "blocked"}
	)
	assert_true(router.dispatch(command))
	assert_true(command.consumed)
	assert_eq(state_machine.get_current_path(), "root/cast")
	assert_signal_not_emitted(router, "command_failed")
	assert_signal_emitted_with_parameters(
		abilities, "ability_failed", ["ability.int.blocked", "blocked_by_condition"]
	)
	assert_signal_not_emitted(actions, "action_started")
	assert_signal_not_emitted(inventory, "item_added")
	assert_signal_not_emitted(resources, "resource_spent")
	assert_null(inventory.find_item_by_definition("item.int.reward"))
	assert_eq(resources.get_current("mana"), 30.0)
	assert_eq(actions.active_actions.size(), 0)
	assert_eq(effects.recent_results.size(), 0)
	assert_eq(state_machine.blackboard.get_value("last_cast_failure", ""), "blocked_by_condition")


func test_tc_int_game_03_time_pause_blocks_action_progress() -> void:
	_boot_gameplay()
	var player := _make_player(["ability.int.grant"])
	var router := ServiceRegistry.get_port("commands") as CommandService
	var actions := ServiceRegistry.get_port("actions") as ActionService
	var time := ServiceRegistry.get_port("time") as TimeService
	var abilities := player.get_node("Controllers/AbilityController") as AbilityController
	var inventory := player.get_node("Controllers/InventoryController") as InventoryController

	watch_signals(actions)
	watch_signals(abilities)
	watch_signals(inventory)

	var command := GameCommand.create(
		BuiltinCommands.CAST_ABILITY,
		"input",
		"player.int",
		{"ability_id": "ability.int.grant", "marker": "pause"}
	)
	assert_true(router.dispatch(command))
	var action := actions.active_actions[0] as GameAction

	time.set_paused(true)
	actions._process(1.0)
	assert_eq(action.elapsed, 0.0)
	assert_eq(actions.active_actions.size(), 1)
	assert_null(inventory.find_item_by_definition("item.int.reward"))
	assert_signal_not_emitted(abilities, "ability_cast_finished")

	time.set_paused(false)
	time.set_gameplay_time_scale(0.5)
	actions._process(0.2)
	assert_true(absf(action.elapsed - 0.1) < 0.001)
	assert_eq(actions.active_actions.size(), 1)

	time.set_gameplay_time_scale(1.0)
	actions._process(0.2)
	assert_eq(actions.active_actions.size(), 0)
	assert_not_null(inventory.find_item_by_definition("item.int.reward"))
	assert_signal_emitted_with_parameters(
		abilities, "ability_cast_finished", ["ability.int.grant"]
	)
	assert_signal_emitted(actions, "action_completed")


func test_tc_int_game_04_effect_chain_stop_on_failure_preserves_previous_results() -> void:
	_boot_gameplay()
	var effects := ServiceRegistry.get_port("effects") as EffectService
	var first := ProbeEffect.new()
	first.effect_id = "fx.int.first"
	var failing := FailingEffect.new()
	failing.effect_id = "fx.int.fail"
	failing.reason = "expected_stop"
	var skipped := ProbeEffect.new()
	skipped.effect_id = "fx.int.skipped"
	var context := GameplayContext.new().with_payload_value("marker", "chain")
	var chain: Array[GameEffect] = [first, failing, skipped]

	var results := effects.execute_many(chain, context, true)

	assert_eq(results.size(), 2)
	assert_true(results[0].success)
	assert_eq(results[0].effect_id, "fx.int.first")
	assert_eq(results[0].payload.get("value", ""), "chain")
	assert_false(results[1].success)
	assert_eq(results[1].failure_reason, "expected_stop")
	assert_eq(first.calls, ["fx.int.first"])
	assert_eq(failing.calls, ["fx.int.fail"])
	assert_eq(skipped.calls, [])
	assert_eq(effects.recent_results.size(), 2)
	assert_eq(effects.recent_results[0], results[0])
	assert_eq(effects.recent_results[1], results[1])


func test_tc_int_game_05_command_payload_context_blackboard_effect_event_trace() -> void:
	_boot_gameplay()
	var player := _make_player(["ability.int.trace"])
	var router := ServiceRegistry.get_port("commands") as CommandService
	var actions := ServiceRegistry.get_port("actions") as ActionService
	var effects := ServiceRegistry.get_port("effects") as EffectService
	var events := ServiceRegistry.get_port("events") as EventService
	var state_machine := player.get_state_machine()

	var command := GameCommand.create(
		BuiltinCommands.CAST_ABILITY,
		"script",
		"player.int",
		{
			"ability_id": "ability.int.trace",
			"trace_id": "trace-77",
			"marker": "context",
			"position": Vector2(4.0, 5.0),
			"direction": Vector2.DOWN
		}
	)
	assert_true(router.dispatch(command))
	assert_eq(state_machine.blackboard.get_value("last_command_type", ""), BuiltinCommands.CAST_ABILITY)
	assert_eq(state_machine.blackboard.get_value("payload_marker", ""), "context")
	assert_eq(state_machine.blackboard.get_value("gameplay_context_marker", ""), "context")
	assert_eq(state_machine.blackboard.get_value("action_context_marker", ""), "context")
	assert_eq(state_machine.blackboard.get_value("gameplay_context_position", Vector2.ZERO), Vector2(4.0, 5.0))
	assert_eq(state_machine.blackboard.get_value("action_context_direction", Vector2.ZERO), Vector2.DOWN)
	assert_eq(state_machine.blackboard.get_value("cast_context_ability_id", ""), "ability.int.trace")
	assert_eq(state_machine.blackboard.get_value("cast_action_context_trace_id", ""), "trace-77")
	assert_eq(actions.active_actions.size(), 1)
	assert_eq(actions.active_actions[0].context.get_payload_value("trace_id", ""), "trace-77")

	actions._process(0.2)

	var event := _find_event(events, "int_trace")
	var result := effects.recent_results[-1] as EffectResult
	assert_not_null(event)
	assert_eq(event.source_id, "player.int")
	assert_eq(event.payload.get("trace_id", ""), "trace-77")
	assert_eq(event.payload.get("marker", ""), "context")
	assert_eq(event.payload.get("ability_id", ""), "ability.int.trace")
	assert_eq(event.payload.get("position", Vector2.ZERO), Vector2(4.0, 5.0))
	assert_eq(event.payload.get("direction", Vector2.ZERO), Vector2.DOWN)
	assert_eq(result.effect_id, "fx.int.trace")
	assert_eq(result.payload.get("trace_id", ""), "trace-77")
	assert_eq(state_machine.blackboard.get_value("last_finished_ability_id", ""), "ability.int.trace")


func test_tc_int_game_06_equip_applies_and_unequip_reverts_stat_modifier() -> void:
	_boot_gameplay()
	var player := _make_player([])
	var stats := player.get_node("Components/StatsComponent") as StatsComponent
	var equipment := player.get_node("Controllers/EquipmentController") as EquipmentController
	var item := ItemInstance.create("item.int.training_blade", 1)

	watch_signals(stats)
	watch_signals(equipment)

	assert_eq(stats.get_stat_value("attack_power"), 10.0)
	assert_true(equipment.equip(item, "weapon"))
	assert_eq(equipment.get_equipped("weapon"), item)
	assert_eq(stats.get_stat_value("attack_power"), 14.0)
	assert_signal_emitted_with_parameters(equipment, "equipment_changed", ["weapon", item])
	assert_signal_emitted(stats, "stat_changed")

	var removed := equipment.unequip("weapon")
	assert_eq(removed, item)
	assert_null(equipment.get_equipped("weapon"))
	assert_eq(stats.get_stat_value("attack_power"), 10.0)
	assert_signal_emit_count(equipment, "equipment_changed", 2)


func _boot_gameplay() -> void:
	var bootstrap := IntTestHelpers.make_bootstrap(["commands", "effects"])
	bootstrap.resource_databases = [_make_database()]
	bootstrap.save_path = SAVE_PATH
	add_child_autofree(bootstrap)
	(ServiceRegistry.get_port("effects") as EffectService).trace_enabled = true


func _make_database() -> ResourceDatabase:
	var reward_item := ItemDefinition.new()
	reward_item.item_id = "item.int.reward"
	reward_item.stackable = true
	reward_item.max_stack = 99

	var blade_modifier := StatModifierDefinition.new()
	blade_modifier.modifier_id = "mod.int.training_blade.attack"
	blade_modifier.stat_id = "attack_power"
	blade_modifier.operation = StatModifierDefinition.Operation.FLAT_ADD
	blade_modifier.value = 4.0

	var blade := ItemDefinition.new()
	blade.item_id = "item.int.training_blade"
	blade.stackable = false
	blade.max_stack = 1
	blade.equipment_slot = "weapon"
	blade.stat_modifiers = [blade_modifier]

	var grant_effect := GrantItemEffect.new()
	grant_effect.effect_id = "fx.int.grant_reward"
	grant_effect.item_id = "item.int.reward"
	grant_effect.quantity = 3
	grant_effect.give_to_source = true

	var grant_ability := AbilityDefinition.new()
	grant_ability.ability_id = "ability.int.grant"
	grant_ability.cooldown = 2.0
	grant_ability.charges = 1
	grant_ability.cost_type = "mana"
	grant_ability.cost_amount = 12.0
	grant_ability.cast_time = 0.25
	grant_ability.conditions = [PassingCondition.new()]
	grant_ability.effects = [grant_effect]

	var blocked_effect := GrantItemEffect.new()
	blocked_effect.effect_id = "fx.int.blocked_reward"
	blocked_effect.item_id = "item.int.reward"
	blocked_effect.quantity = 1
	blocked_effect.give_to_source = true

	var blocked_ability := AbilityDefinition.new()
	blocked_ability.ability_id = "ability.int.blocked"
	blocked_ability.cooldown = 1.0
	blocked_ability.cost_type = "mana"
	blocked_ability.cost_amount = 5.0
	blocked_ability.cast_time = 0.25
	blocked_ability.conditions = [FailingCondition.new()]
	blocked_ability.effects = [blocked_effect]

	var trace_effect := TraceEventEffect.new()
	trace_effect.effect_id = "fx.int.trace"

	var trace_ability := AbilityDefinition.new()
	trace_ability.ability_id = "ability.int.trace"
	trace_ability.cooldown = 0.0
	trace_ability.cast_time = 0.1
	trace_ability.conditions = [PassingCondition.new()]
	trace_ability.effects = [trace_effect]

	var resources: Array[Resource] = [reward_item, blade, grant_ability, blocked_ability, trace_ability]
	return IntTestHelpers.make_resource_database("gameplay_int", resources)


func _make_player(ability_ids: Array[String]) -> EntityRoot:
	var player := IntTestHelpers.make_entity("Player", "player.int", [], "neutral", PipelineEntity.new())
	player.name = "Player"
	IntTestHelpers.assign_owner(player, player)
	var stats := player.get_node("Components/StatsComponent") as StatsComponent
	stats.base_stats = {
		"max_hp": 100.0,
		"attack_power": 10.0,
		"defense": 0.0,
		"move_speed": 160.0,
		"max_mana": 40.0,
		"max_stamina": 100.0,
		"attack_speed": 1.0,
		"crit_chance": 0.0,
		"crit_damage": 1.5,
		"cooldown_reduction": 0.0,
		"luck": 0.0,
		"damage_multiplier": 1.0,
		"healing_multiplier": 1.0
	}
	stats.mark_save_baseline()

	var receiver := player.get_node("CommandReceiver") as CommandReceiver
	receiver.receiver_id = "player.int"
	receiver.auto_register = false

	var resources := player.get_node("Components") as Node
	if resources != null:
		var resource_pool := resources.get_node_or_null("ResourcePoolComponent") as ResourcePoolComponent
		if resource_pool == null:
			resource_pool = ResourcePoolComponent.new()
			resource_pool.name = "ResourcePoolComponent"
			resources.add_child(resource_pool)
		resource_pool.starting_values = {"mana": 30.0}

	var abilities := IntTestHelpers.add_ability_controller(player, ability_ids)
	abilities.starting_ability_ids = ability_ids
	IntTestHelpers.add_inventory_controller(player, 8).capacity = 8
	IntTestHelpers.add_equipment_controller(player)
	IntTestHelpers.add_animation_player(player)
	IntTestHelpers.assign_owner(player, player)
	add_child_autofree(player)
	assert_true((ServiceRegistry.get_port("commands") as CommandService).register_receiver("player.int", receiver))
	return player


func _latest_event(events: EventService) -> DomainEvent:
	if events.recent_events.is_empty():
		return null
	return events.recent_events[-1]


func _find_event(events: EventService, event_type: String) -> DomainEvent:
	for event in events.recent_events:
		if event.event_type == event_type:
			return event
	return null


class CompleteOnUpdate extends GameAction:
	func _on_update(_delta: float) -> void:
		complete()


class DestroyTargetEffect extends GameEffect:
	func _apply_impl(context: GameplayContext) -> EffectResult:
		var health := EntityContract.get_component(context.target, "HealthComponent") as HealthComponent
		health.die(context.source)
		return EffectResult.ok(effect_id)


func test_same_runner_pass_health_death_cancels_cast_before_update() -> void:
	_boot_gameplay()
	var victim := _make_player(["ability.int.grant"]) as PipelineEntity
	var health := victim.get_component("HealthComponent") as HealthComponent
	health.destroy_on_death = true
	var abilities := victim.get_controller("AbilityController") as AbilityController
	var inventory := victim.get_controller("InventoryController") as InventoryController
	var resources := victim.get_component("ResourcePoolComponent") as ResourcePoolComponent
	var actions := ServiceRegistry.get_port("actions") as ActionService
	var effect_service := ServiceRegistry.get_port("effects") as EffectService
	var killer := IntTestHelpers.make_entity("Killer", "killer.int")
	add_child_autofree(killer)
	var survivor := IntTestHelpers.make_entity("Survivor", "survivor.int")
	add_child_autofree(survivor)

	var a := CompleteOnUpdate.new()
	var lethal := DestroyTargetEffect.new()
	lethal.effect_id = "probe.lethal"
	a.on_complete_effects = [lethal]
	var a_ctx := ActionContext.new()
	a_ctx.source = killer
	a_ctx.target = victim
	assert_eq(actions.start_action(a, a_ctx), a)
	watch_signals(abilities)
	watch_signals(resources)
	watch_signals(actions)
	watch_signals(health)
	assert_true(abilities.cast("ability.int.grant", GameplayContext.new().with_source(victim)))
	assert_eq(abilities.active_cast_actions.size(), 1)
	var b := abilities.active_cast_actions[0]
	var cancel_effect := ProbeEffect.new()
	cancel_effect.effect_id = "probe.cast_cancel"
	b.on_cancel_effects = [cancel_effect]
	var c := CompleteOnUpdate.new()
	var survive_effect := ProbeEffect.new()
	survive_effect.effect_id = "probe.survivor"
	c.on_complete_effects = [survive_effect]
	var c_ctx := ActionContext.new()
	c_ctx.source = survivor
	assert_eq(actions.start_action(c, c_ctx), c)
	var before := inventory.to_save_data()
	# No await or frame boundary: B is still a valid in-tree object when A kills it.
	actions._process(0.5)
	assert_true(health.dead)
	assert_true(victim.is_inside_tree())
	assert_true(victim.is_queued_for_deletion())
	assert_signal_emit_count(health, "died", 1)
	assert_true(a.finished)
	assert_true(c.finished)
	assert_eq(survive_effect.calls, ["probe.survivor"])
	assert_true(b.cancelled_flag)
	assert_false(b.finished)
	assert_eq(b.elapsed, 0.0, "B must not enter update at all")
	assert_eq(resources.get_current("mana"), 18.0)
	assert_signal_emit_count(resources, "resource_spent", 1)
	assert_signal_emit_count(abilities, "ability_cast_started", 1)
	assert_signal_emit_count(abilities, "ability_failed", 1)
	assert_signal_not_emitted(abilities, "ability_cast_finished")
	assert_signal_not_emitted(abilities, "cooldown_started")
	assert_eq(inventory.to_save_data(), before)
	var effects_seen: Array[String] = []
	for result in effect_service.recent_results:
		effects_seen.append(result.effect_id)
	assert_eq(effects_seen, ["probe.lethal", "probe.cast_cancel", "probe.survivor"])
	assert_eq(victim.cast_feedback_finishes, 1)
	assert_eq(cancel_effect.calls, ["probe.cast_cancel"])
	assert_signal_emit_count(actions, "action_cancelled", 1)
	assert_signal_emit_count(actions, "action_completed", 2)
	assert_eq(abilities.active_cast_actions.size(), 0)
	assert_eq(abilities._cast_entries.size(), 0)
	assert_eq(b.completed.get_connections().size(), 0)
	assert_eq(b.cancelled.get_connections().size(), 0)
	assert_eq(actions.active_actions.size(), 0)
	await get_tree().process_frame
	actions._process(0.5)
	assert_eq(cancel_effect.calls, ["probe.cast_cancel"])
	assert_signal_emit_count(actions, "action_cancelled", 1)
	assert_signal_emit_count(actions, "action_completed", 2)
