extends GutTest


const SAVE_PATH := "/tmp/mkit_combat_status_feedback_integration_save.json"


class ProbeTickEffect:
	extends GameEffect
	var tick_count: int = 0
	var status_ids: Array[String] = []

	func _apply_impl(context: GameplayContext) -> EffectResult:
		tick_count += 1
		var status_id := str(context.get_payload_value("status_id", ""))
		status_ids.append(status_id)
		return EffectResult.ok(effect_id, {"status_id": status_id})


class ProbeDamageNumberSystem:
	extends DamageNumberSystem
	var calls: Array[Dictionary] = []

	func show_number(position: Vector2, amount: float, critical: bool = false) -> Node:
		calls.append({"position": position, "amount": amount, "critical": critical})
		return null


class ProbeVFXSpawner:
	extends VFXSpawner
	var calls: Array[Dictionary] = []

	func spawn(vfx_id: String, position: Vector2, direction: Vector2 = Vector2.ZERO) -> Node:
		calls.append({"vfx_id": vfx_id, "position": position, "direction": direction})
		return null


class ProbeAudioManager:
	extends AudioService
	var played: Array[String] = []

	func _ready() -> void:
		pass

	func play_sfx(audio_id: String, _volume_db: float = 0.0) -> void:
		played.append(audio_id)


const STATUS_ID := "status.int.defense_down"


func after_each() -> void:
	IntTestHelpers.remove_file(SAVE_PATH)
	IntTestHelpers.cleanup_service_registry()


func test_tc_int_cmb_01_hitbox_damage_status_and_feedback_event() -> void:
	var tick_probe := ProbeTickEffect.new()
	tick_probe.effect_id = "fx.int.status_tick"
	_boot_with_database(_make_database(tick_probe))
	var events := ServiceRegistry.get_port("events") as EventService
	var feedback := _make_feedback_system()
	var damage_numbers := feedback.get_node("DamageNumbers") as ProbeDamageNumberSystem
	var vfx := feedback.get_node("VFX") as ProbeVFXSpawner
	var audio := feedback.get_node("Audio") as ProbeAudioManager
	var source := _make_entity("Source", "entity.int.source", "player", true, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, true, false)
	source.global_position = Vector2.ZERO
	target.global_position = Vector2.ZERO
	var source_stats := source.get_node("Components/StatsComponent") as StatsComponent
	var target_stats := target.get_node("Components/StatsComponent") as StatsComponent
	var health := target.get_node("Components/HealthComponent") as HealthComponent
	var status := target.get_node("Controllers/StatusEffectController") as StatusEffectController
	source_stats.set_base_stat("attack_power", 4.0)
	source_stats.set_base_stat("crit_chance", 0.0)
	target_stats.set_base_stat("defense", 2.0)
	var hitbox := source.get_node("Components/HitboxComponent") as HitboxComponent
	hitbox.base_damage = 8.0
	hitbox.target_factions = ["enemy"]
	hitbox.on_hit_statuses = [
		{"status_id": STATUS_ID, "chance": 1.0, "stacks": 1, "duration": 0.3}
	]
	var hurtbox := target.get_node("Components/HurtboxComponent") as HurtboxComponent
	hurtbox.damage_multiplier = 1.5
	watch_signals(events)
	watch_signals(health)
	watch_signals(status)
	await get_tree().physics_frame
	await get_tree().physics_frame

	hitbox.damage_type = "undeclared"
	hitbox.set_active(true)
	assert_eq(health.current_hp, 40.0)
	assert_signal_not_emitted(health, "damaged")
	assert_null(DomainEventAsserts.last_event(events, "damage_applied"))
	assert_true(hitbox.already_hit.is_empty())
	hitbox.damage_type = "physical"
	hitbox.set_active(true)
	await get_tree().physics_frame

	assert_eq(health.current_hp, 26.0)
	assert_signal_emitted(health, "damaged")
	var damage_event := DomainEventAsserts.last_event(events, CombatEvents.DAMAGE_APPLIED)
	assert_not_null(damage_event)
	if damage_event != null:
		assert_eq(damage_event.payload.get("success"), true)
		assert_eq(damage_event.payload.get("reason"), "")
		assert_false(damage_event.payload.has("blocked"))
	assert_signal_emitted_with_parameters(status, "status_applied", [STATUS_ID, 1])
	assert_true(status.has_status(STATUS_ID))
	assert_eq(target_stats.get_stat_value("defense"), 0.0)
	assert_eq(damage_numbers.calls.size(), 1)
	assert_eq(damage_numbers.calls[0].amount, 14.0)
	assert_eq(vfx.calls[0].vfx_id, "hit")
	assert_eq(audio.played[0], "hit")
	assert_eq((events.recent_events[-1] as DomainEvent).event_type, "damage_applied")

	status._process(0.11)

	assert_eq(tick_probe.tick_count, 1)
	assert_eq(tick_probe.status_ids[0], STATUS_ID)
	assert_signal_emitted_with_parameters(status, "status_ticked", [STATUS_ID])


func test_tc_int_cmb_02_heal_clamps_to_max_hp_and_emits() -> void:
	_boot_with_database(_make_database(null))
	var effects := ServiceRegistry.get_port("effects") as EffectService
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var target_stats := target.get_node("Components/StatsComponent") as StatsComponent
	var health := target.get_node("Components/HealthComponent") as HealthComponent
	target_stats.set_base_stat("max_hp", 75.0)
	health.current_hp = 40.0
	watch_signals(health)
	var heal := HealEffect.new()
	heal.effect_id = "fx.int.heal"
	heal.base_amount = 80.0
	var result := effects.execute(heal, GameplayContext.new().with_source(source).with_target(target))

	assert_true(result.success)
	assert_eq(health.current_hp, 75.0)
	assert_eq(result.payload.healed_amount, 35.0)
	assert_signal_emitted_with_parameters(health, "healed", [35.0, source])
	var full := health.heal(100, source)
	assert_true(full.success)
	assert_eq(full.requested, 100.0)
	assert_eq(full.actual, 0.0)
	assert_signal_emit_count(health, "healed", 1)
	assert_signal_emit_count(health, "health_changed", 1)
	assert_signal_emitted_with_parameters(health, "health_changed", [75.0, 75.0])


func test_tc_int_cmb_03_lethal_damage_emits_death_and_updates_feedback() -> void:
	_boot_with_database(_make_database(null))
	var events := ServiceRegistry.get_port("events") as EventService
	var effects := ServiceRegistry.get_port("effects") as EffectService
	var feedback := _make_feedback_system()
	var vfx := feedback.get_node("VFX") as ProbeVFXSpawner
	var audio := feedback.get_node("Audio") as ProbeAudioManager
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var health := target.get_node("Components/HealthComponent") as HealthComponent
	health.current_hp = 20.0
	watch_signals(events)
	watch_signals(health)
	var damage := DealDamageEffect.new()
	var observed := []
	health.damaged.connect(func(_hit: DamageResult) -> void:
		observed.append([health.current_hp, health.dead, health.heal(1).success]))
	damage.effect_id = "fx.int.lethal"
	damage.base_amount = 25.0
	damage.can_crit = false
	var result := effects.execute(damage, GameplayContext.new().with_source(source).with_target(target))

	assert_true(result.success)
	assert_true(health.dead)
	assert_eq(observed, [[0.0, true, false]])
	assert_eq(health.current_hp, 0.0)
	var applied := DomainEventAsserts.last_event(events, CombatEvents.DAMAGE_APPLIED)
	assert_eq(applied.payload.actual_amount, 20.0)
	assert_true(applied.payload.lethal)
	assert_false(health.heal(1).success)
	assert_false(effects.execute(damage, GameplayContext.new().with_source(source).with_target(target)).success)
	assert_signal_emit_count(health, "died", 1)
	var evt_entity_died_1 := DomainEventAsserts.last_event(events, "entity_died")
	assert_not_null(evt_entity_died_1)
	assert_eq(evt_entity_died_1.source_id, "entity.int.target")
	assert_eq(evt_entity_died_1.payload.get("entity_ref"), target)
	assert_eq(vfx.calls[0].vfx_id, "hit")
	assert_eq(vfx.calls[1].vfx_id, "death")
	assert_eq(audio.played[0], "hit")
	assert_eq(audio.played[1], "death")
	var evt_enemy_killed := DomainEventAsserts.last_event(events, QuestEvents.ENEMY_KILLED)
	assert_not_null(evt_enemy_killed)
	assert_eq((events.recent_events[-1] as DomainEvent).event_type, QuestEvents.ENEMY_KILLED)


func test_mk_ac04_reentrant_damage_preserves_each_event_and_display_amount() -> void:
	_boot_with_database(_make_database(null))
	var feedback := _make_feedback_system()
	var numbers := feedback.get_node("DamageNumbers") as ProbeDamageNumberSystem
	var source := _make_entity("Source", "source", "player", false, false, false)
	var target := _make_entity("Target", "target", "enemy", false, false, false)
	var health := target.get_component("HealthComponent") as HealthComponent
	health.current_hp = 10.0
	var random := RandomStreams.new(7)
	random.create_stream("hits", 7)
	var policy := func(_hit: Dictionary, _draw: Callable) -> Dictionary:
		return {"success": true, "computed_amount": 7.0, "critical": false}
	var combat := CombatService.new(DamagePipeline.new(policy, ["physical"]), random, "hits")
	var request := DamageRequest.new()
	request.source = source
	request.target = target
	var signal_reports := []
	health.damaged.connect(health.apply_damage, CONNECT_ONE_SHOT)
	health.damaged.connect(func(hit: DamageResult) -> void:
		signal_reports.append([hit.actual_amount, hit.was_lethal]))
	var result := combat.resolve(request)
	health.apply_damage(result)

	assert_true(health.dead)
	var reports := []
	for event: DomainEvent in Mkit.events().recent_events:
		if event.event_type == CombatEvents.DAMAGE_APPLIED:
			reports.append([event.payload.actual_amount, event.payload.lethal])
	# The nested application publishes first.
	assert_eq(signal_reports, [[3.0, true], [7.0, false]])
	assert_eq(reports, [[3.0, true], [7.0, false]])
	assert_eq(numbers.calls.map(func(call_data): return call_data.amount), [3.0, 7.0])
	# Subsequent admission must agree with the result visible to the outer caller.
	assert_eq([result.actual_amount, result.was_lethal], [7.0, false])
	health.revive()
	var before := health.current_hp
	health.apply_damage(result)
	assert_eq(health.current_hp, before - 7.0)
	random.close()


func test_mk_ac04_repeated_ready_preserves_living_and_dead_readings() -> void:
	_boot_with_database(_make_database(null))
	var target := _make_entity("Target", "target", "enemy", false, false, false)
	var health := target.get_component("HealthComponent") as HealthComponent
	var parent := health.get_parent()
	health.current_hp = 20.0
	parent.remove_child(health)
	health.request_ready()
	parent.add_child(health)
	assert_eq(health.current_hp, 20.0)
	assert_false(health.dead)
	assert_eq(health.heal(5).after, 25.0)
	assert_eq(health.to_save_data(), {"current_hp": 25.0, "dead": false})
	health.current_hp = 0.0
	parent.remove_child(health)
	health.request_ready()
	parent.add_child(health)
	assert_eq(health.current_hp, 0.0)
	assert_true(health.dead)
	assert_false(health.heal(5).success)
	assert_eq(health.to_save_data(), {"current_hp": 0.0, "dead": true})


func test_mk_ac04_zero_actual_hit_and_rounded_damage() -> void:
	_boot_with_database(_make_database(null))
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var health := target.get_component("HealthComponent") as HealthComponent
	health.stats.set_base_stat("max_hp", 2e16)
	health.current_hp = 1e16
	var random := RandomStreams.new(7)
	random.create_stream("hits", 7)
	var policy := func(hit: Dictionary, _draw: Callable) -> Dictionary:
		return {"success": true, "computed_amount": hit.params.base_amount, "critical": false}
	var combat := CombatService.new(DamagePipeline.new(policy, ["physical"]), random, "hits")
	var request := DamageRequest.new()
	request.source = source
	request.target = target
	request.base_amount = 1
	watch_signals(health)
	var rounded := combat.resolve(request)
	assert_true(rounded.success)
	health.apply_damage(rounded)
	assert_eq(rounded.actual_amount, 0.0)
	assert_eq(health.current_hp, 1e16)
	assert_signal_not_emitted(health, "damaged")
	assert_null(DomainEventAsserts.last_event(Mkit.events(), CombatEvents.DAMAGE_APPLIED))
	request.base_amount = 3
	health.apply_damage(combat.resolve(request))
	var event := DomainEventAsserts.last_event(Mkit.events(), CombatEvents.DAMAGE_APPLIED)
	assert_eq(event.payload.final_amount, 3.0)
	assert_eq(event.payload.actual_amount, 4.0)
	assert_eq(health.current_hp, 9999999999999996.0)
	random.close()


func test_mul_06_underflow_rejects_scene_batch_and_grouped_restore() -> void:
	_boot_with_database(_make_database(null))
	var entity := _make_entity("Target", "target", "enemy", false, false, false)
	var stats := entity.get_component("StatsComponent") as StatsComponent
	var status := entity.get_node("Controllers/StatusEffectController") as StatusEffectController
	var agent := EntitySaveAgent.new()
	agent.entity_id = "target"
	entity.add_child(agent)
	assert_eq(stats.set_base_stat("move_speed", 10.0).status, StatBlock.Status.SUCCESS)
	var restore := agent.to_entity_save_record()
	var records: Array = restore.components.StatsComponent.persistent_modifiers
	var sources := {"A": [], "B": []}
	for index in 1075:
		var half := StatModifier.new()
		half.stat_id = "move_speed"
		half.source_id = "A" if index < 600 else "B"
		half.modifier_id = str(index)
		half.operation = StatModifierDefinition.Operation.PERCENT_MULTIPLY
		half.value = 0.5
		sources[half.source_id].append(half)
		records.append(half.to_save_data())
	assert_eq(records.size(), 1075)

	# A successful restore would remove both the controller's status and the independent source.
	assert_true(status.apply_status(STATUS_ID, entity))
	var bonus := StatModifier.new()
	bonus.stat_id = "attack_power"
	bonus.source_id = "original"
	bonus.modifier_id = "bonus"
	bonus.value = 2.0
	assert_eq(stats.replace_source("original", [bonus]).status, StatBlock.Status.SUCCESS)
	var before := agent.to_entity_save_record()
	var effective := stats.effective_snapshot()
	watch_signals(stats)
	assert_eq(stats.apply_batch({}, sources), {"status": StatBlock.Status.REJECTED,
		"reason": "multiply_underflow", "changes": {}})
	assert_signal_not_emitted(stats, "stat_changed")
	assert_eq(stats.effective_snapshot(), effective)
	assert_eq(agent.to_entity_save_record(), before)

	var reason := "target/mkit.attributes: multiply_underflow"
	assert_eq(agent.validate_entity_record(restore), reason)
	assert_eq(agent.apply_entity_save_record(restore), reason)
	assert_eq(agent.get_save_errors(), [reason])
	assert_true(status.has_status(STATUS_ID))
	assert_signal_not_emitted(stats, "stat_changed")
	assert_eq(stats.effective_snapshot(), effective)
	assert_eq(agent.to_entity_save_record(), before)

	records.pop_back()
	assert_eq(agent.apply_entity_save_record(restore), "")
	assert_false(status.has_status(STATUS_ID))
	assert_true(stats.source_snapshot("original").is_empty())
	assert_eq(stats.source_snapshot("A").size(), 600)
	assert_eq(stats.source_snapshot("B").size(), 474)
	assert_eq(stats.get_stat_value("move_speed"), PackedByteArray([10, 0, 0, 0, 0, 0, 0, 0]).decode_double(0))
	assert_signal_emitted(stats, "stat_changed")


func test_tc_int_cmb_04_status_duration_expiry_removes_stat_modifier() -> void:
	_boot_with_database(_make_database(null))
	var effects := ServiceRegistry.get_port("effects") as EffectService
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var target_stats := target.get_node("Components/StatsComponent") as StatsComponent
	var status := target.get_node("Controllers/StatusEffectController") as StatusEffectController
	target_stats.set_base_stat("defense", 5.0)
	watch_signals(status)
	watch_signals(target_stats)
	var apply_status := ApplyStatusEffect.new()
	apply_status.effect_id = "fx.int.apply_status"
	apply_status.status_id = STATUS_ID
	apply_status.duration_override = 0.1
	var result := effects.execute(
		apply_status, GameplayContext.new().with_source(source).with_target(target)
	)

	assert_true(result.success)
	assert_true(status.has_status(STATUS_ID))
	assert_eq(target_stats.get_stat_value("defense"), 3.0)
	assert_signal_emitted_with_parameters(status, "status_applied", [STATUS_ID, 1])

	status._process(0.11)

	assert_false(status.has_status(STATUS_ID))
	assert_eq(target_stats.get_stat_value("defense"), 5.0)
	assert_signal_emitted_with_parameters(status, "status_removed", [STATUS_ID])
	assert_signal_emitted(target_stats, "stat_changed")


func test_tc_int_cmb_05_debug_overlay_registers_debug_service_and_reads_target() -> void:
	_boot_with_database(_make_database(null))
	var events := ServiceRegistry.get_port("events") as EventService
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, true)
	var health := target.get_node("Components/HealthComponent") as HealthComponent
	health.current_hp = 42.0
	var receiver := target.get_node("CommandReceiver") as CommandReceiver
	var command := GameCommand.create("INT_DEBUG", "tester", "entity.int.target", {})
	receiver.receive_command(command)
	events.emit_domain_event(DomainEvent.create("debug_probe", "tester", "entity.int.target", {}))
	var overlay := DebugOverlay.new()
	overlay.watch_entity_path = target.get_path()
	overlay.visible_on_start = true
	add_child_autofree(overlay)
	overlay._process(0.0)
	var label := overlay.get_child(0) as Label
	var text := label.text

	assert_eq(ServiceRegistry.get_port("debug"), overlay)
	assert_true(text.contains("State: Root/Idle"))
	assert_true(text.contains("Last command: INT_DEBUG"))
	assert_true(text.contains("HP: 42 / 100"))
	assert_true(text.contains("Recent events: debug_probe"))


func test_scene_health_rejects_forged_and_modified_damage_results() -> void:
	_boot_with_database(_make_database(null))
	var events := Mkit.events()
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var health := EntityContract.get_component(target, "HealthComponent") as HealthComponent
	var status := EntityContract.get_controller(target, "StatusEffectController") as StatusEffectController
	var random := RandomStreams.new(12345)
	var stream := random.create_stream("scene_damage", 777)
	var policy := func(_hit: Dictionary, draw: Callable) -> Dictionary:
		var critical: bool = draw.call() < 0.5
		return {
			"success": true,
			"computed_amount": 10.0,
			"critical": critical,
			"trace": {"steps": [{"amount": 10.0}]},
		}
	var combat := CombatService.new(DamagePipeline.new(policy, ["physical"]), random, "scene_damage")
	var request := DamageRequest.new()
	request.source = source
	request.target = target
	request.base_amount = 10.0

	var forged := DamageResult.new()
	forged.success = true
	forged.source = source
	forged.target = target
	forged.final_amount = 10.0
	var initial_state := stream.state
	var event_count := events.recent_events.size()
	watch_signals(events)
	watch_signals(health)
	watch_signals(status)

	# Exercise the old self-registration entry point if it is reintroduced.
	if forged.has_method("_record_scene_acceptance"):
		forged.call("_record_scene_acceptance")
	var operations := CombatService._scene_results
	assert_true(operations.is_read_only())
	CombatService._scene_results = {"accept": func(_result, _health): return true}
	assert_true(is_same(CombatService._scene_results, operations))
	health.apply_damage(forged)
	assert_eq(health.current_hp, 40.0, "unissued result")
	assert_eq(stream.state, initial_state)
	assert_eq(events.recent_events.size(), event_count)

	var modified_amount := combat.resolve(request)
	assert_true(modified_amount.success)
	assert_ne(stream.state, initial_state, "the configured policy sampled the named stream")
	modified_amount.final_amount = 20.0
	if modified_amount.has_method("_record_scene_acceptance"):
		modified_amount.call("_record_scene_acceptance")
	var modified_trace := combat.resolve(request)
	assert_true(modified_trace.success)
	modified_trace.trace.steps[0].amount = 99.0
	var modified_status := combat.resolve(request)
	assert_true(modified_status.success)
	modified_status.status_applications.append({"status_id": STATUS_ID, "stacks": 1, "duration": 1.0})
	var modified_lethality := combat.resolve(request)
	assert_true(modified_lethality.success)
	modified_lethality.was_lethal = true
	request.target = source
	var different_target := combat.resolve(request)
	assert_true(different_target.success)
	request.target = target
	var resolved_state := stream.state
	for result: DamageResult in [modified_amount, modified_trace, modified_status, modified_lethality, different_target]:
		health.apply_damage(result)
		assert_eq(health.current_hp, 40.0)
		assert_eq(stream.state, resolved_state, "applying a rejected result does not alter the cursor")
		assert_eq(events.recent_events.size(), event_count)
	assert_signal_not_emitted(events, "domain_event_emitted")
	assert_signal_not_emitted(health, "damaged")
	assert_signal_not_emitted(health, "health_changed")
	assert_signal_not_emitted(health, "died")
	assert_signal_not_emitted(status, "status_applied")

	var accepted := combat.resolve(request)
	assert_true(accepted.success)
	var accepted_state := stream.state
	health.apply_damage(accepted)
	assert_eq(health.current_hp, 30.0)
	assert_eq(stream.state, accepted_state)
	assert_signal_emit_count(health, "damaged", 1)
	assert_eq(events.recent_events.size(), event_count + 1)
	assert_not_null(DomainEventAsserts.last_event(events, CombatEvents.DAMAGE_APPLIED))
	random.close()


func test_scene_health_rejects_stale_target_bindings(
	change = use_parameters(["replace_health", "move_target", "move_both", "change_owner", "queue_health", "queue_target"])
) -> void:
	_boot_with_database(_make_database(null))
	var events := Mkit.events()
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var other := _make_entity("Other", "entity.int.other", "enemy", false, false, false)
	var health := target.get_component("HealthComponent") as HealthComponent
	var other_health := other.get_component("HealthComponent") as HealthComponent
	other_health.current_hp = 60.0
	var hit_node := Node.new()
	target.add_child(hit_node)
	var random := RandomStreams.new(12345)
	var stream := random.create_stream("scene_damage", 777)
	var policy := func(hit: Dictionary, draw: Callable) -> Dictionary:
		return {
			"success": true,
			"computed_amount": hit.target_life.current_hp / 4.0,
			"critical": draw.call() < 0.5,
		}
	var combat := CombatService.new(DamagePipeline.new(policy, ["physical"]), random, "scene_damage")
	var request := DamageRequest.new()
	request.source = source
	request.target = hit_node
	request.on_hit_statuses = [{"status_id": STATUS_ID, "chance": 1.0}]
	var initial_state := stream.state
	var result := combat.resolve(request)
	assert_true(result.success)
	assert_eq(result.final_amount, 10.0, "damage used the original component's HP")
	assert_ne(stream.state, initial_state)

	var receiver := health
	match change:
		"replace_health":
			health.name = "OldHealthComponent"
			receiver = IntTestHelpers.add_health_component(target, 60.0)
			receiver.owner = target
		"move_target":
			hit_node.reparent(other)
			receiver = other_health
		"move_both":
			hit_node.reparent(other)
			other_health.name = "OldHealthComponent"
			health.reparent(other.get_node("Components"))
			health.owner = other
		"change_owner":
			health.owner = health.get_parent()
		"queue_health":
			health.queue_free()
		"queue_target":
			hit_node.queue_free()
	assert_same(EntityContract.get_component(hit_node, "HealthComponent"), receiver)

	watch_signals(receiver)
	watch_signals(events)
	var receiver_hp := receiver.current_hp
	var resolved_state := stream.state
	var event_count := events.recent_events.size()
	receiver.apply_damage(result)
	assert_eq(receiver.current_hp, receiver_hp)
	assert_eq(health.current_hp, 40.0)
	assert_eq(other_health.current_hp, 60.0)
	for entity in [target, other]:
		var status := entity.get_controller("StatusEffectController") as StatusEffectController
		assert_false(status.has_status(STATUS_ID))
	assert_eq(stream.state, resolved_state, "rejected application keeps the post-calculation cursor")
	assert_eq(events.recent_events.size(), event_count)
	assert_signal_not_emitted(events, "domain_event_emitted")
	assert_signal_not_emitted(receiver, "damaged")
	assert_signal_not_emitted(receiver, "health_changed")
	random.close()


func test_damage_effect_rejects_target_queued_before_calculation(
	queued_node = use_parameters(["target", "health", "ancestor"])
) -> void:
	_boot_with_database(_make_database(null))
	var events := Mkit.events()
	var source := _make_entity("Source", "entity.int.source", "player", false, false, false)
	var target := _make_entity("Target", "entity.int.target", "enemy", false, false, false)
	var source_stats := source.get_component("StatsComponent") as StatsComponent
	source_stats.set_base_stat("crit_chance", 0.5)
	var health := target.get_component("HealthComponent") as HealthComponent
	var status := target.get_controller("StatusEffectController") as StatusEffectController
	var hit_node := Node.new()
	target.add_child(hit_node)
	var combat := Mkit.combat()
	var stream := combat._random.stream(combat._stream_id)
	var initial_state := stream.state
	var event_count := events.recent_events.size()
	watch_signals(health)
	watch_signals(events)

	var expected_reason := "target_not_live"
	match queued_node:
		"target":
			hit_node.queue_free()
		"health":
			health.queue_free()
			expected_reason = "target_health_not_live"
		"ancestor":
			target.queue_free()
	assert_same(EntityContract.get_component(hit_node, "HealthComponent"), health)

	var damage := DealDamageEffect.new()
	damage.effect_id = "fx.int.retiring_target"
	damage.on_hit_statuses = [{"status_id": STATUS_ID, "chance": 1.0}]
	var context := GameplayContext.new().with_source(source).with_target(hit_node)
	var result := Mkit.effects().execute(damage, context)
	assert_false(result.success)
	assert_eq(result.failure_reason, expected_reason)
	assert_eq(stream.state, initial_state, "rejection must precede the configured critical and status rolls")
	assert_eq(health.current_hp, 40.0)
	assert_false(status.has_status(STATUS_ID))
	assert_eq(events.recent_events.size(), event_count)
	assert_signal_not_emitted(health, "damaged")
	assert_signal_not_emitted(events, "domain_event_emitted")


func _boot_with_database(database: ResourceDatabase) -> GameBootstrap:
	var bootstrap := IntTestHelpers.make_bootstrap(["combat", "quest"])  # QuestService turns entity_died into enemy_killed
	bootstrap.resource_databases = [database]
	bootstrap.save_path = SAVE_PATH
	bootstrap.replacements = [
		IntTestHelpers.village_combat_module(),
	]
	add_child_autofree(bootstrap)
	return bootstrap


func _make_database(tick_effect: GameEffect) -> ResourceDatabase:
	var modifier := StatModifierDefinition.new()
	modifier.modifier_id = "mod.int.defense_down"
	modifier.stat_id = "defense"
	modifier.operation = StatModifierDefinition.Operation.FLAT_ADD
	modifier.value = -2.0

	var modifiers: Array[StatModifierDefinition] = [modifier]
	var tick_effects: Array[GameEffect] = []
	if tick_effect != null:
		tick_effects.append(tick_effect)
	var status := StatusEffectDefinition.new()
	status.status_id = STATUS_ID
	status.display_name = "Integration Defense Down"
	status.duration = 0.3
	status.tick_interval = 0.1
	status.max_stacks = 3
	status.stack_rule = StatusEffectDefinition.StackRule.ADD_STACK
	status.stat_modifiers = modifiers
	status.effects_on_tick = tick_effects

	var resources: Array[Resource] = [status]
	return IntTestHelpers.make_resource_database("combat_status_feedback_int", resources)


func _make_feedback_system() -> FeedbackSystem:
	var feedback := FeedbackSystem.new()
	feedback.name = "FeedbackSystem"
	var damage_numbers := ProbeDamageNumberSystem.new()
	damage_numbers.name = "DamageNumbers"
	feedback.add_child(damage_numbers)
	var vfx := ProbeVFXSpawner.new()
	vfx.name = "VFX"
	feedback.add_child(vfx)
	var audio := ProbeAudioManager.new()
	audio.name = "Audio"
	feedback.add_child(audio)
	feedback.damage_number_system_path = NodePath("DamageNumbers")
	feedback.vfx_spawner_path = NodePath("VFX")
	feedback.audio_manager_path = NodePath("Audio")
	add_child_autofree(feedback)
	return feedback



func _make_entity(
	node_name: String,
	entity_id: String,
	faction: String,
	with_hitbox: bool,
	with_hurtbox: bool,
	with_debug_nodes: bool
) -> EntityRoot:
	var root: EntityRoot = DebugEntity.new() if with_debug_nodes else EntityRoot.new()
	var entity := IntTestHelpers.make_entity(node_name, entity_id, [], faction, root)
	var health := entity.get_node("Components/HealthComponent") as HealthComponent
	if health != null:
		health.current_hp = 40.0
	var components := entity.get_node("Components") as Node

	if with_hitbox:
		var hitbox := HitboxComponent.new()
		hitbox.name = "HitboxComponent"
		hitbox.collision_layer = 1
		hitbox.collision_mask = 2
		components.add_child(hitbox)
		IntTestHelpers.add_circle_collision_shape(hitbox, 12.0)

	if with_hurtbox:
		var hurtbox := HurtboxComponent.new()
		hurtbox.name = "HurtboxComponent"
		hurtbox.collision_layer = 2
		hurtbox.collision_mask = 1
		components.add_child(hurtbox)
		IntTestHelpers.add_circle_collision_shape(hurtbox, 12.0)

	var controllers := IntTestHelpers.ensure_child(entity, "Controllers")
	var status := controllers.get_node_or_null("StatusEffectController") as StatusEffectController
	if status == null:
		status = StatusEffectController.new()
		status.name = "StatusEffectController"
		controllers.add_child(status)

	if with_debug_nodes:
		var receiver := entity.get_command_receiver_node()
		receiver.auto_register = false

	IntTestHelpers.assign_owner(entity, entity)
	add_child_autofree(entity)
	return entity


class DebugEntity extends EntityRoot:
	func _requires_state_machine() -> bool:
		return true

	func _configure_state_machine() -> bool:
		var sm := StateMachine.new(self)
		return sm.add_state(State.new("Root", "Idle")) and sm.add_state(State.new("Idle"), "Root") and start_state_machine(sm, "Root/Idle")
