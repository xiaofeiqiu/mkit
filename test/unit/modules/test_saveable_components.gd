extends GutTest


class StubContent:
	extends ContentService
	var _defs: Dictionary = {}

	func get_resource(id: String) -> Resource:
		return _defs.get(id, null)


class OrdinarySaveProbe:
	extends SaveableComponent
	var value: int = 0

	func to_save_data() -> Dictionary:
		return {"value": value}

	func from_save_data(data: Dictionary) -> void:
		value = int(data.get("value", value))


class SourceProbeEffect:
	extends GameEffect
	var calls: int = 0
	var last_source: Node = null
	var last_payload: Dictionary = {}

	func _apply_impl(context: GameplayContext) -> EffectResult:
		calls += 1
		last_source = context.source
		last_payload = context.payload.duplicate(true)
		return EffectResult.ok(effect_id)


class RemovalStatProbeEffect:
	extends GameEffect
	var calls: int = 0
	var observed_value: float = NAN
	var observed_source_count: int = -1
	var source_id: String = ""

	func _apply_impl(context: GameplayContext) -> EffectResult:
		calls += 1
		var stats := EntityContract.get_component(context.target, "StatsComponent") as StatsComponent
		observed_value = stats.get_stat_value("attack_speed")
		observed_source_count = stats.source_snapshot(source_id).size()
		return EffectResult.ok(effect_id)


var content: StubContent


func before_each() -> void:
	content = StubContent.new()
	add_child_autofree(content)
	ServiceRegistry.register_service("content", content)
	ServiceRegistry.register_service("effects", EffectService.new())
	var events := EventService.new()
	add_child_autofree(events)
	ServiceRegistry.register_service("events", events)


func after_each() -> void:
	ServiceRegistry.clear()


func test_tc_svc_01_p1a_components_use_saveable_component_base() -> void:
	var nodes: Array[Node] = [
		HealthComponent.new(),
		StatsComponent.new(),
		ResourcePoolComponent.new(),
		StatusEffectController.new(),
		AbilityController.new(),
		InventoryController.new(),
		EquipmentController.new()
	]
	for node in nodes:
		node.name = node.get_script().resource_path.get_file().get_basename().to_pascal_case()
		assert_true(node is SaveableComponent)
		assert_false(node is Saveable)
		assert_eq((node as SaveableComponent).get_save_key(), node.name)
		node.free()


func test_tc_svc_17_global_systems_use_saveable_base() -> void:
	var nodes: Array[Node] = [
		ProgressionService.new(),
		QuestService.new(),
		AudioService.new()
	]
	for node in nodes:
		assert_true(node is Saveable)
		assert_false(node is SaveableComponent)
		node.free()


func test_tc_svc_02_health_roundtrip_clamps_current_hp_after_stats_restore() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity, {"max_hp": 50.0})
	var health := _add_health(entity, 10.0)
	add_child_autofree(entity)
	assert_eq(stats.get_stat_value("max_hp"), 50.0)
	health.from_save_data({"current_hp": 80.0, "dead": false})
	assert_eq(health.current_hp, 50.0)
	assert_false(health.dead)
	health.from_save_data({"current_hp": 20.0, "dead": true})
	assert_eq(health.current_hp, 0.0)
	assert_true(health.dead)


func test_tc_svc_03_stats_roundtrip_persists_base_overrides_and_permanent_modifiers() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	add_child_autofree(entity)
	stats.set_base_stat("attack_power", 15.0)
	assert_ne(stats.replace_source("mod.permanent.attack", [_make_modifier("mod.permanent.attack", "attack_power", 5.0, -1.0)]).status, StatBlock.Status.REJECTED)
	assert_ne(stats.replace_source("mod.temp.attack", [_make_modifier("mod.temp.attack", "attack_power", 100.0, 3.0)]).status, StatBlock.Status.REJECTED)
	var data := stats.to_save_data()
	assert_eq(data["base_overrides"]["attack_power"], 15.0)
	assert_eq((data["persistent_modifiers"] as Array).size(), 1)
	assert_eq((data["persistent_modifiers"] as Array)[0]["modifier_id"], "mod.permanent.attack")
	var restored_entity := _make_entity("Restored", "player_002")
	var restored := _add_stats(restored_entity)
	add_child_autofree(restored_entity)
	restored.from_save_data(data)
	assert_eq(restored.get_stat_value("attack_power"), 20.0)
	var restored_modifiers: Array = restored.modifiers_snapshot().filter(func(m: StatModifier) -> bool: return m.stat_id == "attack_power")
	assert_eq(restored_modifiers.size(), 1)


func test_tc_svc_11_stats_load_resets_missing_base_overrides_to_baseline() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity, {"attack_power": 24.0})
	add_child_autofree(entity)
	var data := stats.to_save_data()
	assert_true((data["base_overrides"] as Dictionary).is_empty())
	stats.set_base_stat("attack_power", 1.0)
	assert_eq(stats.get_stat_value("attack_power"), 1.0)
	stats.from_save_data(data)
	assert_eq(stats.get_stat_value("attack_power"), 24.0)


func test_tc_svc_12_stats_load_replaces_persistent_modifiers() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	add_child_autofree(entity)
	assert_ne(stats.replace_source("mod.permanent.attack", [_make_modifier("mod.permanent.attack", "attack_power", 5.0, -1.0)]).status, StatBlock.Status.REJECTED)
	var data := stats.to_save_data()

	assert_ne(stats.replace_source("mod.stale.attack", [_make_modifier("mod.stale.attack", "attack_power", 100.0, -1.0)]).status, StatBlock.Status.REJECTED)
	assert_gt(stats.get_stat_value("attack_power"), 100.0)
	stats.from_save_data(data)

	assert_eq(stats.get_stat_value("attack_power"), 15.0)
	var restored_modifiers: Array = stats.modifiers_snapshot().filter(func(m: StatModifier) -> bool: return m.stat_id == "attack_power")
	assert_eq(restored_modifiers.size(), 1)
	assert_eq((restored_modifiers[0] as StatModifier).modifier_id, "mod.permanent.attack")


func test_tc_svc_04_resource_pool_roundtrip_preserves_current_values() -> void:
	var entity := _make_entity("Player", "player_001")
	_add_stats(entity, {"max_mana": 100.0})
	var pool := _add_resource_pool(entity, {"mana": 80.0})
	add_child_autofree(entity)
	pool.spend("mana", 35.0)
	var data := pool.to_save_data()
	var restored_entity := _make_entity("Restored", "player_002")
	_add_stats(restored_entity, {"max_mana": 100.0})
	var restored := _add_resource_pool(restored_entity)
	add_child_autofree(restored_entity)
	restored.from_save_data(data)
	assert_eq(restored.get_current("mana"), 45.0)


func test_tc_svc_05_status_effect_roundtrip_restores_active_state_and_stat_modifier() -> void:
	content._defs["status.weak"] = _make_status("status.weak", "defense", -2.0)
	var source := _make_entity("Caster", "caster_001")
	var entity := _make_entity("Target", "target_001")
	var stats := _add_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(source)
	add_child_autofree(entity)
	assert_true(status.apply_status("status.weak", source, 2, 4.5))
	var data := status.to_save_data()
	assert_eq((data["active"] as Array)[0]["source_id"], "caster_001")
	var restored_entity := _make_entity("Restored", "target_002")
	var restored_stats := _add_stats(restored_entity)
	var restored_status := _add_status(restored_entity)
	add_child_autofree(restored_entity)
	restored_status.from_save_data(data)
	assert_true(restored_status.has_status("status.weak"))
	var instance := restored_status.active_statuses["status.weak"] as StatusEffectInstance
	assert_eq(instance.stacks, 2)
	assert_almost_eq(instance.remaining_duration, 4.5, 0.001)
	assert_eq(instance.source_id, "caster_001")
	assert_eq(restored_stats.get_stat_value("defense"), -2.0)


func test_tc_svc_06_ability_roundtrip_restores_learned_ids_and_cooldowns() -> void:
	content._defs["ability.dash"] = _make_ability("ability.dash", 3.0, 3)
	content._defs["ability.strike"] = _make_ability("ability.strike", 0.0)
	var entity := _make_entity("Player", "player_001")
	var ability := _add_ability(entity)
	add_child_autofree(entity)
	assert_true(ability.register_ability("ability.dash"))
	assert_true(ability.register_ability("ability.strike"))
	(ability.abilities["ability.dash"] as AbilityInstance).cooldown_remaining = 1.25
	(ability.abilities["ability.dash"] as AbilityInstance).current_charges = 2
	(ability.abilities["ability.dash"] as AbilityInstance).set_recharge_duration(3.0)
	var data := ability.to_save_data()
	assert_eq(data["learned"], ["ability.dash", "ability.strike"])
	assert_eq(data["cooldowns"]["ability.dash"], 1.25)
	assert_eq(data["charges"]["ability.dash"], 2)
	assert_eq(data["recharge_durations"]["ability.dash"], 3.0)
	var restored_entity := _make_entity("Restored", "player_002")
	var restored := _add_ability(restored_entity)
	add_child_autofree(restored_entity)
	restored.from_save_data(data)
	assert_true(restored.has_ability("ability.dash"))
	assert_true(restored.has_ability("ability.strike"))
	assert_almost_eq(restored.get_cooldown_remaining("ability.dash"), 1.25, 0.001)
	assert_true(restored.is_cooldown_ready("ability.dash"))
	assert_eq((restored.abilities["ability.dash"] as AbilityInstance).current_charges, 2)


func test_tc_svc_09_ability_roundtrip_continues_multi_charge_recharge() -> void:
	content._defs["ability.blink"] = _make_ability("ability.blink", 4.0, 3)
	var entity := _make_entity("Player", "player_001")
	var ability := _add_ability(entity)
	add_child_autofree(entity)
	assert_true(ability.register_ability("ability.blink"))
	var instance := ability.abilities["ability.blink"] as AbilityInstance
	instance.current_charges = 1
	instance.cooldown_remaining = 0.5
	instance.set_recharge_duration(4.0)
	var data := ability.to_save_data()
	var restored_entity := _make_entity("Restored", "player_002")
	var restored := _add_ability(restored_entity)
	add_child_autofree(restored_entity)
	restored.from_save_data(data)
	restored._process(0.6)
	var restored_instance := restored.abilities["ability.blink"] as AbilityInstance
	assert_eq(restored_instance.current_charges, 2)
	assert_almost_eq(restored_instance.cooldown_remaining, 4.0, 0.001)


func test_tc_svc_07_inventory_roundtrip_preserves_item_payload() -> void:
	content._defs["item.key"] = _make_item("item.key", "", true, 9)
	var entity := _make_entity("Player", "player_001")
	var inventory := _add_inventory(entity, 4)
	add_child_autofree(entity)
	assert_true(inventory.add_item(ItemInstance.create("item.key", 3)))
	var data := inventory.to_save_data()
	var restored_entity := _make_entity("Restored", "player_002")
	var restored := _add_inventory(restored_entity, 1)
	add_child_autofree(restored_entity)
	restored.from_save_data(data)
	assert_eq(restored.capacity, 4)
	assert_eq(restored.find_item_by_definition("item.key").quantity, 3)


func test_tc_svc_08_equipment_roundtrip_restores_slots_and_affix_modifiers() -> void:
	var static_mod := _make_modifier_definition("mod.weapon.attack", "attack_power", 3.0)
	var item_def := _make_item("item.blade", "weapon", false, 1)
	item_def.stat_modifiers = [static_mod]
	content._defs["item.blade"] = item_def
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	var equipment := _add_equipment(entity)
	add_child_autofree(entity)
	var item := ItemInstance.create("item.blade", 1)
	item.instance_id = "blade_001"
	item.rolled_affixes.append(_make_modifier("mod.rolled.crit", "crit_chance", 0.1, -1.0))
	assert_true(equipment.equip(item, "weapon"))
	var data := equipment.to_save_data()
	assert_eq((data["slots"]["weapon"]["rolled_affixes"] as Array).size(), 1)
	var restored_entity := _make_entity("Restored", "player_002")
	var restored_stats := _add_stats(restored_entity)
	var restored_equipment := _add_equipment(restored_entity)
	add_child_autofree(restored_entity)
	restored_equipment.from_save_data(data)
	var restored_item := restored_equipment.get_equipped("weapon")
	assert_not_null(restored_item)
	assert_eq(restored_item.instance_id, "blade_001")
	assert_eq(restored_item.rolled_affixes.size(), 1)
	assert_eq(restored_stats.get_stat_value("attack_power"), 13.0)
	assert_almost_eq(restored_stats.get_stat_value("crit_chance"), 0.15, 0.001)
	assert_eq(stats.get_stat_value("attack_power"), 13.0)


func test_tc_svc_18_equipment_restore_does_not_duplicate_modifiers_after_stats_restore() -> void:
	var static_mod := _make_modifier_definition("mod.weapon.attack", "attack_power", 3.0)
	var item_def := _make_item("item.blade", "weapon", false, 1)
	item_def.stat_modifiers = [static_mod]
	content._defs["item.blade"] = item_def
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	var equipment := _add_equipment(entity)
	var agent := _attach_attribute_save_agent(entity, "equipment_roundtrip")
	add_child_autofree(entity)
	var item := ItemInstance.create("item.blade", 1)
	item.instance_id = "blade_001"
	item.rolled_affixes.append(_make_modifier("mod.rolled.crit", "crit_chance", 0.1, -1.0))
	assert_true(equipment.equip(item, "weapon"))
	var record := agent.to_entity_save_record()
	assert_true(record.components.StatsComponent.persistent_modifiers.is_empty(), "equipment owns its persisted source")

	var restored_entity := _make_entity("Restored", "player_002")
	var restored_stats := _add_stats(restored_entity)
	var restored_equipment := _add_equipment(restored_entity)
	var restored_agent := _attach_attribute_save_agent(restored_entity, "equipment_roundtrip")
	add_child_autofree(restored_entity)
	for attempt in range(2):
		restored_agent.apply_entity_save_record(record)
		assert_false(restored_agent.has_save_errors())
		assert_eq(restored_stats.get_stat_value("attack_power"), 13.0)
		assert_almost_eq(restored_stats.get_stat_value("crit_chance"), 0.15, 0.001)
		assert_eq(_modifier_source_count(restored_stats, "blade_001"), 2)
		assert_eq(restored_equipment.to_save_data(), equipment.to_save_data())
		assert_eq(restored_agent.to_entity_save_record(), record)
	# Prior save format mirrored equipment modifiers in StatsComponent. Accept
	# precisely matching derived data, but never an inconsistent second source.
	var legacy := record.duplicate(true)
	for modifier in stats.source_snapshot("blade_001"):
		modifier.restored_by_owner = false
		legacy.components.StatsComponent.persistent_modifiers.append(modifier.to_save_data())
	restored_agent.apply_entity_save_record(legacy)
	assert_false(restored_agent.has_save_errors())
	assert_eq(restored_agent.to_entity_save_record(), record)
	legacy.components.StatsComponent.persistent_modifiers[0].value += 1.0
	restored_agent.apply_entity_save_record(legacy)
	assert_true(restored_agent.has_save_errors())
	assert_eq(restored_agent.to_entity_save_record(), record)


func test_tc_svc_10_status_restore_rebinds_source_for_tick_effects() -> void:
	var probe := SourceProbeEffect.new()
	content._defs["status.mark"] = _make_status("status.mark", "defense", -1.0)
	(content._defs["status.mark"] as StatusEffectDefinition).tick_interval = 1.0
	(content._defs["status.mark"] as StatusEffectDefinition).effects_on_tick = [probe]
	var source := _make_entity("Caster", "caster_001")
	var entity := _make_entity("Target", "target_001")
	_add_stats(entity)
	var status := _add_status(entity)
	var plain_node := Node.new()
	plain_node.name = "PlainNode"
	add_child_autofree(source)
	add_child_autofree(entity)
	add_child_autofree(plain_node)
	assert_true(status.apply_status("status.mark", source, 1, 5.0))
	var data := status.to_save_data()
	var restored_entity := _make_entity("Restored", "target_002")
	_add_stats(restored_entity)
	var restored_status := _add_status(restored_entity)
	add_child_autofree(restored_entity)
	restored_status.from_save_data(data)
	restored_status._process(1.1)
	assert_eq(probe.last_source, source)
	assert_eq(probe.last_payload.get("source_id"), "caster_001")


func test_same_modifier_id_in_distinct_sources_is_not_deleted() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	add_child_autofree(entity)
	var high := _make_modifier("mod.boost", "attack_power", 20.0, -1.0)
	high.source_id = "high"
	var low := _make_modifier("mod.boost", "attack_power", 5.0, -1.0)
	low.source_id = "low"
	assert_eq(stats.replace_source("high", [high]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.replace_source("low", [low]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_power"), 35.0)
	assert_eq(stats.modifiers_snapshot().size(), 2)
	assert_eq(stats.remove_source("high").status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_power"), 15.0)
	assert_eq(stats.source_snapshot("low").size(), 1)


func test_replacing_a_source_replaces_its_entire_batch_without_affecting_others() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	add_child_autofree(entity)
	var a := _make_modifier("mod.boost", "attack_power", 5.0, -1.0)
	var b := _make_modifier("mod.defense", "defense", 2.0, -1.0)
	a.source_id = "shared"
	b.source_id = "shared"
	var other := _make_modifier("mod.boost", "attack_power", 1.0, -1.0)
	other.source_id = "other"
	assert_eq(stats.replace_source("shared", [a, b]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.replace_source("other", [other]).status, StatBlock.Status.SUCCESS)
	a.value = 10.0
	assert_eq(stats.replace_source("shared", [a]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_power"), 21.0)
	assert_eq(stats.get_stat_value("defense"), 0.0)
	assert_eq(stats.source_snapshot("other").size(), 1)


func test_rejected_attribute_batch_keeps_health_and_signals_unchanged() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity, {"max_hp": 100.0, "attack_speed": 1.0})
	var hp_def := StatDefinition.new()
	hp_def.stat_id = "max_hp"
	hp_def.min_value = 0.0
	hp_def.min_inclusive = false
	var speed_def := StatDefinition.new()
	speed_def.stat_id = "attack_speed"
	speed_def.min_value = 0.0
	speed_def.min_inclusive = false
	stats.stat_definitions = [hp_def, speed_def]
	var health := _add_health(entity, 70.0)
	add_child_autofree(entity)
	assert_eq(stats.get_stat_value("max_hp"), 100.0)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	watch_signals(stats)
	watch_signals(health)
	var slow := _make_modifier("slow", "attack_speed", -1.0, -1.0)
	var rejected := stats.apply_batch({"max_hp": 60.0}, {"slow": [slow]})
	assert_eq(rejected.status, StatBlock.Status.REJECTED)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(stats.get_stat_value("max_hp"), 100.0)
	assert_eq(health.current_hp, 70.0)
	assert_false(health.dead)
	assert_true(stats.source_snapshot("slow").is_empty())
	assert_signal_not_emitted(stats, "stat_changed")
	assert_signal_not_emitted(health, "health_changed")
	assert_eq(stats.set_base_batch({"max_hp": 60.0, "attack_speed": 2.0}).status, StatBlock.Status.SUCCESS)
	assert_eq(health.current_hp, 60.0)
	assert_eq(stats.get_stat_value("attack_speed"), 2.0)


func test_equipment_rejects_invalid_replacement_without_losing_previous_source() -> void:
	var valid := _make_item("item.valid", "weapon", false, 1)
	valid.stat_modifiers = [_make_modifier_definition("good", "attack_power", 5.0)]
	content._defs["item.valid"] = valid
	var invalid := _make_item("item.invalid", "weapon", false, 1)
	invalid.stat_modifiers = [_make_modifier_definition("bad", "unknown", 100.0)]
	content._defs["item.invalid"] = invalid
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	var equipment := _add_equipment(entity)
	add_child_autofree(entity)
	var a := ItemInstance.create("item.valid", 1)
	a.instance_id = "a"
	var b := ItemInstance.create("item.invalid", 1)
	b.instance_id = "b"
	assert_true(equipment.equip(a, "weapon"))
	assert_false(equipment.equip(b, "weapon"))
	assert_eq(equipment.get_equipped("weapon"), a)
	assert_eq(stats.get_stat_value("attack_power"), 15.0)
	assert_eq(stats.source_snapshot("a").size(), 1)
	assert_true(stats.source_snapshot("b").is_empty())


func test_status_apply_rejection_keeps_state_effects_and_signals_unchanged() -> void:
	var probe := SourceProbeEffect.new()
	probe.effect_id = "fx.apply"
	var unknown := _make_status("status.unknown_stat", "unknown", 2.0)
	unknown.effects_on_apply = [probe]
	content._defs[unknown.status_id] = unknown
	var out_of_domain := _make_status("status.invalid_speed", "attack_speed", -1.0)
	out_of_domain.effects_on_apply = [probe]
	content._defs[out_of_domain.status_id] = out_of_domain
	var entity := _make_entity("Target", "target_001")
	var stats := _add_positive_speed_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(entity)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	watch_signals(stats)
	watch_signals(status)

	assert_false(status.apply_status(unknown.status_id, entity))
	assert_false(status.apply_status(out_of_domain.status_id, entity))
	assert_true(status.active_statuses.is_empty())
	assert_true(stats.modifiers_snapshot().is_empty())
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_true(probe.last_payload.is_empty())
	assert_null(probe.last_source)
	assert_signal_not_emitted(stats, "stat_changed")
	assert_signal_not_emitted(status, "status_applied")

	var no_stats := _make_entity("WithoutStats", "target_002")
	var no_stats_status := _add_status(no_stats)
	add_child_autofree(no_stats)
	watch_signals(no_stats_status)
	assert_false(no_stats_status.apply_status(out_of_domain.status_id, no_stats))
	assert_true(no_stats_status.active_statuses.is_empty())
	assert_null(probe.last_source)
	assert_true(probe.last_payload.is_empty())
	assert_signal_not_emitted(no_stats_status, "status_applied")


func test_status_remove_rejection_preserves_source_and_success_removes_before_effect() -> void:
	var probe := RemovalStatProbeEffect.new()
	probe.effect_id = "fx.remove"
	var definition := _make_status("status.speed", "attack_speed", 1.0)
	definition.effects_on_remove = [probe]
	content._defs[definition.status_id] = definition
	var entity := _make_entity("Target", "target_001")
	var stats := _add_positive_speed_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(entity)
	assert_true(status.apply_status(definition.status_id, entity))
	var instance := status.active_statuses.get(definition.status_id) as StatusEffectInstance
	assert_not_null(instance)
	if instance == null:
		return
	probe.source_id = instance.instance_id
	var offset := _make_modifier("offset", "attack_speed", -1.0, -1.0)
	assert_eq(stats.replace_source("offset", [offset]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	var before := status.to_save_data()
	var sources_before := _source_records(stats)
	watch_signals(stats)
	watch_signals(status)

	# Without the status, the remaining source would make the open lower endpoint zero.
	assert_false(status.remove_status(definition.status_id))
	assert_eq(status.active_statuses.get(definition.status_id), instance)
	assert_eq(status.to_save_data(), before)
	assert_eq(_source_records(stats), sources_before)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(probe.calls, 0)
	assert_signal_not_emitted(stats, "stat_changed")
	assert_signal_not_emitted(status, "status_removed")

	# Make the removal valid, and observe the live source from inside its removal effect.
	assert_eq(stats.remove_source("offset").status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_speed"), 2.0)
	assert_true(status.remove_status(definition.status_id))
	assert_false(status.has_status(definition.status_id))
	assert_true(stats.source_snapshot(instance.instance_id).is_empty())
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(probe.calls, 1)
	assert_eq(probe.observed_source_count, 0)
	assert_eq(probe.observed_value, 1.0)
	assert_signal_emitted_with_parameters(status, "status_removed", [definition.status_id])
	assert_signal_emit_count(status, "status_removed", 1)


func test_status_expiry_rejection_stops_ticks_and_retries_cleanup() -> void:
	var tick_probe := SourceProbeEffect.new()
	tick_probe.effect_id = "fx.expiry_tick"
	var remove_probe := RemovalStatProbeEffect.new()
	remove_probe.effect_id = "fx.expiry_remove"
	var definition := _make_status("status.expiry", "attack_speed", 1.0)
	definition.duration = 1.0
	definition.tick_interval = 0.5
	definition.effects_on_tick = [tick_probe]
	definition.effects_on_remove = [remove_probe]
	content._defs[definition.status_id] = definition
	var entity := _make_entity("Target", "target_001")
	var stats := _add_positive_speed_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(entity)
	status.set_process(false)
	assert_true(status.apply_status(definition.status_id, entity))
	var instance := status.active_statuses.get(definition.status_id) as StatusEffectInstance
	assert_not_null(instance)
	if instance == null:
		return
	remove_probe.source_id = instance.instance_id
	var offset := _make_modifier("offset", "attack_speed", -1.0, -1.0)
	assert_eq(stats.replace_source("offset", [offset]).status, StatBlock.Status.SUCCESS)
	var sources_before := _source_records(stats)
	watch_signals(stats)
	watch_signals(status)

	status._process(0.5)
	assert_eq(tick_probe.calls, 1)
	assert_eq(instance.remaining_duration, 0.5)
	status._process(0.5)
	# The final due tick is legal, but the source cannot yet be removed.
	assert_eq(tick_probe.calls, 2)
	assert_eq(instance.remaining_duration, 0.0)
	assert_true(instance.expiration_blocked)
	assert_eq(status.active_statuses.get(definition.status_id), instance)
	assert_eq(_source_records(stats), sources_before)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(remove_probe.calls, 0)
	assert_signal_not_emitted(stats, "stat_changed")
	assert_signal_not_emitted(status, "status_removed")

	status._process(5.0)
	status._process(5.0)
	assert_false(status.apply_status(definition.status_id, entity))
	assert_eq(tick_probe.calls, 2)
	assert_signal_emit_count(status, "status_ticked", 2)
	assert_eq(instance.remaining_duration, 0.0)
	assert_eq(_source_records(stats), sources_before)
	assert_eq(remove_probe.calls, 0)
	assert_signal_not_emitted(status, "status_applied")
	assert_signal_not_emitted(status, "status_removed")
	assert_signal_not_emitted(stats, "stat_changed")

	# Correct the conflicting source without bypassing the StatBlock domain.
	assert_eq(stats.remove_source("offset").status, StatBlock.Status.SUCCESS)
	status._process(5.0)
	assert_false(status.has_status(definition.status_id))
	assert_true(stats.source_snapshot(instance.instance_id).is_empty())
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(tick_probe.calls, 2)
	assert_eq(remove_probe.calls, 1)
	assert_eq(remove_probe.observed_source_count, 0)
	assert_eq(remove_probe.observed_value, 1.0)
	assert_signal_emit_count(status, "status_removed", 1)
	status._process(5.0)
	assert_eq(remove_probe.calls, 1)
	assert_signal_emit_count(status, "status_removed", 1)


func test_status_normal_expiry_only_ticks_within_lifetime() -> void:
	var tick_probe := SourceProbeEffect.new()
	tick_probe.effect_id = "fx.normal_expiry_tick"
	var remove_probe := RemovalStatProbeEffect.new()
	remove_probe.effect_id = "fx.normal_expiry_remove"
	var definition := _make_status("status.normal_expiry", "attack_speed", 1.0)
	definition.tick_interval = 1.0
	definition.effects_on_tick = [tick_probe]
	definition.effects_on_remove = [remove_probe]
	content._defs[definition.status_id] = definition
	var entity := _make_entity("Target", "target_001")
	var stats := _add_positive_speed_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(entity)
	status.set_process(false)
	watch_signals(status)

	# No tick is due before this short status expires, even on a long frame.
	assert_true(status.apply_status(definition.status_id, entity, 1, 0.5))
	var instance := status.active_statuses.get(definition.status_id) as StatusEffectInstance
	assert_not_null(instance)
	if instance == null:
		return
	remove_probe.source_id = instance.instance_id
	status._process(2.0)
	assert_false(status.has_status(definition.status_id))
	assert_false(instance.expiration_blocked)
	assert_eq(tick_probe.calls, 0)
	assert_eq(remove_probe.calls, 1)
	assert_eq(remove_probe.observed_source_count, 0)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)

	# A tick exactly at expiry retains the existing tick-before-remove ordering.
	assert_true(status.apply_status(definition.status_id, entity, 1, 1.0))
	instance = status.active_statuses.get(definition.status_id) as StatusEffectInstance
	assert_not_null(instance)
	if instance == null:
		return
	remove_probe.source_id = instance.instance_id
	status._process(1.0)
	assert_false(status.has_status(definition.status_id))
	assert_eq(tick_probe.calls, 1)
	assert_eq(remove_probe.calls, 2)
	assert_eq(remove_probe.observed_source_count, 0)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_signal_emit_count(status, "status_ticked", 1)
	assert_signal_emit_count(status, "status_removed", 2)


func test_restored_expired_status_only_retries_cleanup_and_is_not_saved_twice() -> void:
	var tick_probe := SourceProbeEffect.new()
	tick_probe.effect_id = "fx.restored_expiry_tick"
	var definition := _make_status("status.restored_expiry", "attack_speed", 1.0)
	definition.duration = 0.5
	definition.tick_interval = 1.0
	definition.effects_on_tick = [tick_probe]
	content._defs[definition.status_id] = definition
	var entity := _make_entity("Target", "target_001")
	var stats := _add_positive_speed_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(entity)
	status.set_process(false)
	assert_true(status.apply_status(definition.status_id, entity))
	var offset := _make_modifier("offset", "attack_speed", -1.0, -1.0)
	assert_eq(stats.replace_source("offset", [offset]).status, StatBlock.Status.SUCCESS)
	status._process(0.5)
	assert_eq(tick_probe.calls, 0)
	var saved_status := status.to_save_data()
	var saved_stats := stats.to_save_data()
	assert_eq(saved_status.active[0].remaining_duration, 0.0)
	assert_eq(saved_stats.persistent_modifiers.size(), 1)
	assert_eq(saved_stats.persistent_modifiers[0].source_id, "offset")

	# Restore the controller's record on its live stat authority. This specifically
	# checks source ownership and expiry, not a cross-component SaveService transaction.
	watch_signals(status)
	watch_signals(stats)
	status.from_save_data(saved_status)
	var restored := status.active_statuses.get(definition.status_id) as StatusEffectInstance
	assert_not_null(restored)
	if restored == null:
		return
	assert_eq(restored.remaining_duration, 0.0)
	assert_eq(stats.modifiers_snapshot().size(), 2)
	var restored_source := stats.source_snapshot(restored.instance_id)
	assert_eq(restored_source.size(), 1)
	if restored_source.size() != 1:
		return
	assert_true(restored_source[0].restored_by_owner)
	assert_eq(restored_source[0].remaining_duration, 0.0)
	assert_eq(stats.to_save_data(), saved_stats)
	assert_false(status.apply_status(definition.status_id, entity))
	status._process(5.0)
	assert_true(restored.expiration_blocked)
	assert_eq(tick_probe.calls, 0)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(stats.to_save_data(), saved_stats)
	assert_signal_not_emitted(status, "status_ticked")
	assert_signal_not_emitted(status, "status_applied")
	assert_signal_not_emitted(status, "status_removed")
	assert_signal_not_emitted(stats, "stat_changed")
	assert_eq(stats.remove_source("offset").status, StatBlock.Status.SUCCESS)
	status._process(5.0)
	assert_false(status.has_status(definition.status_id))
	assert_true(stats.modifiers_snapshot().is_empty())
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(tick_probe.calls, 0)
	assert_signal_emit_count(status, "status_removed", 1)


func test_status_restore_rejects_mixed_invalid_entries_without_partial_commit() -> void:
	var apply_probe := SourceProbeEffect.new()
	apply_probe.effect_id = "fx.restore_apply"
	var remove_probe := SourceProbeEffect.new()
	remove_probe.effect_id = "fx.restore_remove"
	var original := _make_status("status.original", "attack_power", 2.0)
	original.effects_on_remove = [remove_probe]
	var valid := _make_status("status.valid", "attack_power", 7.0)
	valid.effects_on_apply = [apply_probe]
	var invalid := _make_status("status.bad_stat", "unknown", 9.0)
	for definition in [original, valid, invalid]:
		content._defs[definition.status_id] = definition
	var entity := _make_entity("Target", "target_001")
	var stats := _add_stats(entity)
	var status := _add_status(entity)
	add_child_autofree(entity)
	assert_true(status.apply_status(original.status_id, entity, 2, 4.5))
	var instance := status.active_statuses.get(original.status_id) as StatusEffectInstance
	var before := status.to_save_data()
	var sources_before := _source_records(stats)
	assert_eq(stats.get_stat_value("attack_power"), 12.0)
	watch_signals(stats)
	watch_signals(status)
	# A valid new entry precedes each invalid one, exercising whole-load rejection.
	var valid_entry := {"status_id": valid.status_id, "stacks": 1, "remaining_duration": 3.0}
	for bad_entry in [
		{"status_id": "status.missing"},
		valid_entry.duplicate(true),
		{"status_id": invalid.status_id}
	]:
		status.from_save_data({"active": [valid_entry, bad_entry]})
		assert_eq(status.active_statuses.size(), 1)
		assert_eq(status.active_statuses.get(original.status_id), instance)
		assert_eq(status.to_save_data(), before)
		assert_eq(_source_records(stats), sources_before)
		assert_eq(stats.get_stat_value("attack_power"), 12.0)
		assert_true(apply_probe.last_payload.is_empty())
		assert_true(remove_probe.last_payload.is_empty())
		assert_signal_not_emitted(stats, "stat_changed")
		assert_signal_not_emitted(status, "status_applied")
		assert_signal_not_emitted(status, "status_removed")


func test_equipment_restore_rejects_mixed_invalid_slots_items_and_sources_atomically() -> void:
	var original := _make_item("item.original", "weapon", false, 1)
	original.stat_modifiers = [_make_modifier_definition("original", "attack_power", 2.0)]
	var valid := _make_item("item.valid", "weapon", false, 1)
	valid.stat_modifiers = [_make_modifier_definition("valid", "attack_power", 7.0)]
	var invalid := _make_item("item.invalid", "helmet", false, 1)
	invalid.stat_modifiers = [_make_modifier_definition("bad", "unknown", 9.0)]
	for definition in [original, valid, invalid]:
		content._defs[definition.item_id] = definition
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	var equipment := _add_equipment(entity)
	add_child_autofree(entity)
	var old_item := ItemInstance.create(original.item_id)
	old_item.instance_id = "old_item"
	assert_true(equipment.equip(old_item, "weapon"))
	var new_item := ItemInstance.create(valid.item_id)
	new_item.instance_id = "new_item"
	var bad_item := ItemInstance.create(invalid.item_id)
	bad_item.instance_id = "bad_item"
	var before := equipment.to_save_data()
	var sources_before := _source_records(stats)
	assert_eq(stats.get_stat_value("attack_power"), 12.0)
	watch_signals(stats)
	watch_signals(equipment)
	var missing_item := ItemInstance.create("item.missing")
	missing_item.instance_id = "missing_item"
	for slots in [
		{"weapon": new_item.to_save_data(), "invalid_slot": bad_item.to_save_data()},
		{"weapon": new_item.to_save_data(), "helmet": missing_item.to_save_data()},
		{"weapon": new_item.to_save_data(), "helmet": bad_item.to_save_data()}
	]:
		equipment.from_save_data({"slots": slots})
		assert_eq(equipment.equipped.size(), 1)
		assert_eq(equipment.get_equipped("weapon"), old_item)
		assert_eq(equipment.to_save_data(), before)
		assert_eq(_source_records(stats), sources_before)
		assert_eq(stats.get_stat_value("attack_power"), 12.0)
		assert_signal_not_emitted(stats, "stat_changed")
		assert_signal_not_emitted(equipment, "equipment_changed")


func test_stats_restore_rejects_malformed_records_and_invalid_batch_atomically() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	add_child_autofree(entity)
	assert_eq(stats.set_base_stat("attack_power", 15.0).status, StatBlock.Status.SUCCESS)
	var permanent := _make_modifier("permanent", "attack_power", 2.0, -1.0)
	var temporary := _make_modifier("temporary", "attack_power", 3.0, 5.0)
	assert_eq(stats.replace_source("permanent", [permanent]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.replace_source("temporary", [temporary]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_power"), 20.0)
	var before := stats.to_save_data()
	var base_before := stats.base_stats
	var sources_before := _source_records(stats)
	var valid := _make_modifier("new", "attack_power", 7.0, -1.0).to_save_data()
	var malformed := valid.duplicate(true)
	malformed["value"] = "not a number"
	var unknown := _make_modifier("unknown_source", "unknown", 1.0, -1.0).to_save_data()
	watch_signals(stats)
	for invalid in [malformed, unknown, valid.duplicate(true)]:
		stats.from_save_data({
			"base_overrides": {"attack_power": 30.0},
			"persistent_modifiers": [valid, invalid]
		})
		assert_eq(stats.base_stats, base_before)
		assert_eq(stats.to_save_data(), before)
		assert_eq(_source_records(stats), sources_before)
		assert_eq(stats.get_stat_value("attack_power"), 20.0)
		assert_signal_not_emitted(stats, "stat_changed")


func test_stat_effect_fixed_source_replaces_instead_of_stacking() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_stats(entity)
	add_child_autofree(entity)
	var effect := ApplyStatModifierEffect.new()
	effect.effect_id = "blessing"
	effect.stat_id = "attack_power"
	effect.value = 5.0
	effect.stack_each_application = false
	var context := GameplayContext.from_nodes(entity, entity)
	watch_signals(stats)
	assert_true(effect.apply(context).success)
	assert_true(effect.apply(context).success)
	assert_eq(stats.get_stat_value("attack_power"), 15.0)
	assert_eq(stats.modifiers_snapshot().size(), 1)
	assert_eq(stats.source_snapshot("effect_fixed:blessing").size(), 1)
	assert_signal_emit_count(stats, "stat_changed", 1)
	effect.value = 8.0
	assert_true(effect.apply(context).success)
	assert_eq(stats.get_stat_value("attack_power"), 18.0)
	assert_eq(stats.source_snapshot("effect_fixed:blessing").size(), 1)
	assert_eq(stats.modifiers_snapshot().size(), 1)
	assert_signal_emit_count(stats, "stat_changed", 2)

	# A failed replacement must also preserve the prior successful fixed source.
	var before := _source_records(stats)
	effect.stat_id = "unknown"
	assert_false(effect.apply(context).success)
	assert_eq(stats.get_stat_value("attack_power"), 18.0)
	assert_eq(_source_records(stats), before)
	assert_signal_emit_count(stats, "stat_changed", 2)


func test_stat_effect_stack_sources_are_distinct_and_failure_consumes_no_slot() -> void:
	var entity := _make_entity("Player", "player_001")
	var stats := _add_positive_speed_stats(entity)
	add_child_autofree(entity)
	var effect := ApplyStatModifierEffect.new()
	effect.effect_id = "training"
	effect.stat_id = "attack_speed"
	effect.value = -1.0
	effect.stack_each_application = true
	var context := GameplayContext.from_nodes(entity, entity)
	watch_signals(stats)
	assert_false(effect.apply(context).success)
	assert_true(stats.modifiers_snapshot().is_empty())
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_signal_not_emitted(stats, "stat_changed")

	effect.value = 1.0
	assert_true(effect.apply(context).success)
	assert_true(effect.apply(context).success)
	assert_eq(stats.get_stat_value("attack_speed"), 3.0)
	assert_eq(stats.source_snapshot("effect_stack:training:1").size(), 1)
	assert_eq(stats.source_snapshot("effect_stack:training:2").size(), 1)
	assert_eq(stats.modifiers_snapshot().size(), 2)
	assert_signal_emit_count(stats, "stat_changed", 2)

	var before := _source_records(stats)
	effect.value = -3.0
	assert_false(effect.apply(context).success)
	assert_eq(stats.get_stat_value("attack_speed"), 3.0)
	assert_eq(_source_records(stats), before)
	assert_true(stats.source_snapshot("effect_stack:training:3").is_empty())
	assert_signal_emit_count(stats, "stat_changed", 2)


func test_entity_save_agent_cold_restore_preserves_mutually_constrained_sources() -> void:
	var definition := _make_status("status.cold_restore", "attack_speed", 1.0)
	definition.duration = 0.5
	definition.tick_interval = 1.0
	content._defs[definition.status_id] = definition

	var original := _make_entity("Original", "cold_restore")
	var original_stats := _add_positive_speed_stats(original)
	var original_status := _add_status(original)
	var original_agent := _attach_attribute_save_agent(original, "cold_restore")
	add_child_autofree(original)
	original_status.set_process(false)
	assert_true(original_status.apply_status(definition.status_id, original))
	var offset := _make_modifier("offset", "attack_speed", -1.0, -1.0)
	assert_eq(original_stats.replace_source("offset", [offset]).status, StatBlock.Status.SUCCESS)
	original_status._process(0.5)
	assert_eq(original_stats.get_stat_value("attack_speed"), 1.0)
	assert_true(original_status.has_status(definition.status_id))
	var record := original_agent.to_entity_save_record()
	assert_false(original_agent.has_save_errors())

	# A separate fresh authority, not the still-populated original StatBlock.
	var fresh := _make_entity("Fresh", "cold_restore_fresh")
	var fresh_stats := _add_positive_speed_stats(fresh)
	var fresh_status := _add_status(fresh)
	var fresh_agent := _attach_attribute_save_agent(fresh, "cold_restore")
	add_child_autofree(fresh)
	fresh_status.set_process(false)
	assert_true(fresh_stats.modifiers_snapshot().is_empty())
	fresh_agent.apply_entity_save_record(record)
	assert_false(fresh_agent.has_save_errors())
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 1.0)
	assert_eq(fresh_stats.source_snapshot("offset").size(), 1)
	assert_eq(fresh_stats.modifiers_snapshot().size(), 2)
	assert_true(fresh_status.has_status(definition.status_id))
	if not fresh_status.has_status(definition.status_id):
		return
	var restored := fresh_status.active_statuses[definition.status_id] as StatusEffectInstance
	assert_eq(restored.remaining_duration, 0.0)
	fresh_status._process(1.0)
	assert_true(fresh_status.has_status(definition.status_id), "cleanup must still reject after cold restore")
	assert_eq(fresh_stats.to_save_data(), record.components.StatsComponent)
	assert_eq(fresh_stats.remove_source("offset").status, StatBlock.Status.SUCCESS)
	fresh_status._process(1.0)
	assert_false(fresh_status.has_status(definition.status_id))
	assert_true(fresh_stats.modifiers_snapshot().is_empty())
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 1.0)


func test_entity_attribute_restore_all_sources_and_rejection_are_atomic() -> void:
	var definition := _make_status("status.joint", "attack_speed", 2.0)
	content._defs[definition.status_id] = definition
	var item_def := _make_item("item.joint", "weapon", false, 1)
	item_def.stat_modifiers = [_make_modifier_definition("mod.joint", "attack_speed", -2.0)]
	content._defs[item_def.item_id] = item_def
	var original := _make_entity("JointOriginal", "joint_original")
	var stats := _add_positive_speed_stats(original)
	var equipment := _add_equipment(original)
	var status := _add_status(original)
	var agent := _attach_attribute_save_agent(original, "joint")
	add_child_autofree(original)
	status.set_process(false)
	assert_eq(stats.set_base_stat("attack_speed", 2.0).status, StatBlock.Status.SUCCESS)
	assert_true(status.apply_status(definition.status_id, null))
	var item := ItemInstance.create(item_def.item_id, 1)
	item.instance_id = "joint_item"
	assert_true(equipment.equip(item, "weapon"))
	assert_eq(stats.replace_source("joint_offset", [_make_modifier("joint_offset", "attack_speed", -1.0, -1.0)]).status, StatBlock.Status.SUCCESS)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	var record := agent.to_entity_save_record()

	var fresh := _make_entity("JointFresh", "joint_fresh")
	fresh.move_child(fresh.get_node("Controllers"), 0)
	var fresh_stats := _add_positive_speed_stats(fresh)
	fresh_stats.base_stats = {"attack_speed": 0.5}
	var fresh_equipment := _add_equipment(fresh)
	var fresh_status := _add_status(fresh)
	var fresh_agent := _attach_attribute_save_agent(fresh, "joint")
	add_child_autofree(fresh)
	fresh_status.set_process(false)
	var observed: Array = []
	var stat_observed: Array = []
	fresh_stats.stat_changed.connect(func(_id: String, _old: float, _new: float) -> void:
		stat_observed.append([fresh_stats.get_stat_value("attack_speed"), fresh_status.has_status(definition.status_id), fresh_equipment.get_equipped("weapon") != null])
		stat_observed.append(fresh_stats.set_base_stat("attack_speed", 9.0).status)
		stat_observed.append(fresh_status.apply_status(definition.status_id, null))
		stat_observed.append(fresh_equipment.unequip("weapon") == null))
	fresh_equipment.equipment_changed.connect(func(_slot: String, _item: ItemInstance) -> void:
		observed.append([fresh_stats.get_stat_value("attack_speed"), fresh_status.has_status(definition.status_id)]))
	watch_signals(fresh_stats)
	watch_signals(fresh_equipment)
	watch_signals(fresh_status)
	for attempt in range(2):
		fresh_agent.apply_entity_save_record(record)
		assert_false(fresh_agent.has_save_errors())
		assert_eq(fresh_agent.to_entity_save_record(), record)
		assert_eq(fresh_stats.get_stat_value("attack_speed"), 1.0)
		assert_eq(fresh_stats.base_stats, {"attack_speed": 2.0})
		assert_eq(_source_records(fresh_stats), _source_records(stats))
	assert_eq(observed, [[1.0, true]])
	assert_eq(stat_observed, [[1.0, true, true], StatBlock.Status.REJECTED, false, true])
	assert_signal_emit_count(fresh_stats, "stat_changed", 1)
	assert_signal_emit_count(fresh_equipment, "equipment_changed", 1)
	assert_signal_emit_count(fresh_status, "status_applied", 0)
	var before := fresh_agent.to_entity_save_record()
	var before_sources := _source_records(fresh_stats)
	var before_item := fresh_equipment.get_equipped("weapon")
	var before_status: StatusEffectInstance = fresh_status.active_statuses[definition.status_id]
	var invalids: Array[Dictionary] = []
	var invalid_domain := record.duplicate(true)
	invalid_domain.components.StatsComponent.base_overrides.attack_speed = 1.0
	invalids.append(invalid_domain)
	var invalid_affix := record.duplicate(true)
	invalid_affix.components.StatsComponent.base_overrides.attack_speed = 3.0
	invalid_affix.components.EquipmentController.slots.weapon.rolled_affixes = ["invalid"]
	invalids.append(invalid_affix)
	var invalid_status := record.duplicate(true)
	invalid_status.components.StatsComponent.base_overrides.attack_speed = 3.0
	invalid_status.components.EquipmentController.slots.weapon.durability = 0.5
	invalid_status.components.StatusEffectController.active[0].status_id = "missing"
	invalids.append(invalid_status)
	var invalid_collision := record.duplicate(true)
	invalid_collision.components.StatsComponent.base_overrides.attack_speed = 3.0
	invalid_collision.components.StatusEffectController.active[0].instance_id = "joint_item"
	invalids.append(invalid_collision)
	for invalid in invalids:
		assert_ne(fresh_agent.validate_entity_record(invalid), "")
		fresh_agent.apply_entity_save_record(invalid)
		assert_true(fresh_agent.has_save_errors())
		assert_eq(fresh_agent.to_entity_save_record(), before)
		assert_eq(_source_records(fresh_stats), before_sources)
		assert_eq(fresh_stats.get_stat_value("attack_speed"), 1.0)
		assert_same(fresh_equipment.get_equipped("weapon"), before_item)
		assert_same(fresh_status.active_statuses[definition.status_id], before_status)
	assert_eq(observed, [[1.0, true]])
	assert_eq(stat_observed, [[1.0, true, true], StatBlock.Status.REJECTED, false, true])
	assert_signal_emit_count(fresh_stats, "stat_changed", 1)
	assert_signal_emit_count(fresh_equipment, "equipment_changed", 1)
	assert_signal_emit_count(fresh_status, "status_applied", 0)


func test_save_service_rejects_invalid_entity_attribute_candidate() -> void:
	var entity := _make_entity("SaveServiceJoint", "service_joint")
	var stats := _add_positive_speed_stats(entity)
	var status := _add_status(entity)
	var agent := _attach_attribute_save_agent(entity, "service_joint")
	var definition := _make_status("status.service_joint", "attack_speed", 1.0)
	content._defs[definition.status_id] = definition
	add_child_autofree(entity)
	status.set_process(false)
	assert_true(status.apply_status(definition.status_id, null))
	assert_eq(stats.replace_source("service_offset", [_make_modifier("service_offset", "attack_speed", -1.0, -1.0)]).status, StatBlock.Status.SUCCESS)
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = "user://mkit_test_joint_attribute_save.json"
	watch_signals(save)
	assert_true(save.save_game(entity))
	var envelope: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(save.save_path))
	assert_true(save.load_game(entity))
	assert_signal_emit_count(save, "load_completed", 1)
	var before := agent.to_entity_save_record()
	envelope.entities.service_joint.components.StatusEffectController.active = []
	var file := FileAccess.open(save.save_path, FileAccess.WRITE)
	assert_not_null(file)
	if file == null:
		return
	file.store_string(JSON.stringify(envelope))
	file.close()
	assert_false(save.load_game(entity))
	assert_eq(save.last_load_status, "blocked")
	assert_false(save.load_errors.is_empty())
	assert_signal_emit_count(save, "load_completed", 1)
	assert_signal_emit_count(save, "load_failed", 1)
	assert_eq(agent.to_entity_save_record(), before)
	assert_eq(stats.get_stat_value("attack_speed"), 1.0)
	assert_true(status.has_status(definition.status_id))
	DirAccess.remove_absolute(save.save_path)


func test_entity_save_agent_missing_group_member_is_not_an_unknown_ordinary_key() -> void:
	var original := _make_entity("MissingGroupOriginal", "missing_group_original")
	var stats := _add_positive_speed_stats(original)
	var equipment := _add_equipment(original)
	equipment.name = "CustomEquipment"
	var agent := _attach_attribute_save_agent(original, "missing_group")
	var item_def := _make_item("item.missing_group", "weapon", false, 1)
	item_def.stat_modifiers = [_make_modifier_definition("mod.missing_group", "attack_speed", 1.0)]
	content._defs[item_def.item_id] = item_def
	add_child_autofree(original)
	var item := ItemInstance.create(item_def.item_id, 1)
	item.instance_id = "missing_group_item"
	assert_true(equipment.equip(item, "weapon"))
	var record := agent.to_entity_save_record()
	assert_eq(record.restore_groups, {
		"StatsComponent": {"group": "mkit.attributes", "role": "stats"},
		"CustomEquipment": {"group": "mkit.attributes", "role": "equipment"},
	})
	assert_eq(stats.get_stat_value("attack_speed"), 2.0)

	var fresh := _make_entity("MissingGroupFresh", "missing_group_fresh")
	var fresh_stats := _add_positive_speed_stats(fresh)
	var fresh_agent := _attach_attribute_save_agent(fresh, "missing_group")
	add_child_autofree(fresh)
	watch_signals(fresh_stats)
	var before := fresh_agent.to_entity_save_record()
	assert_ne(fresh_agent.validate_entity_record(record), "")
	assert_ne(fresh_agent.apply_entity_save_record(record), "")
	assert_true(fresh_agent.has_save_errors())
	assert_eq(fresh_agent.to_entity_save_record(), before)
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 1.0)
	assert_true(fresh_stats.modifiers_snapshot().is_empty())
	assert_signal_not_emitted(fresh_stats, "stat_changed")

	# Without the new ownership metadata, installed attribute participants
	# still recognize the historical default key of a missing controller.
	var legacy := record.duplicate(true)
	legacy.erase("restore_groups")
	legacy.components.EquipmentController = legacy.components.CustomEquipment
	legacy.components.erase("CustomEquipment")
	assert_ne(fresh_agent.validate_entity_record(legacy), "")
	# Tagged keys must also match their group, not merely a reused node name.
	var unrelated := SaveableComponent.new()
	unrelated.name = "CustomEquipment"
	fresh.get_node("Components").add_child(unrelated)
	unrelated.owner = fresh
	assert_ne(fresh_agent.validate_entity_record(record), "")

	# New records remain fail-closed even if the target has no group members.
	var empty := _make_entity("MissingGroupEmpty", "missing_group_empty")
	var empty_agent := _attach_attribute_save_agent(empty, "missing_group")
	add_child_autofree(empty)
	assert_ne(empty_agent.validate_entity_record(record), "")

	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = "user://mkit_test_missing_attribute_group.json"
	assert_true(save.save_game(original))
	watch_signals(save)
	assert_false(save.load_game(fresh))
	assert_eq(save.last_load_status, "blocked")
	assert_signal_emit_count(save, "load_failed", 1)
	assert_signal_not_emitted(save, "load_completed")
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 1.0)
	assert_false(save.save_game(fresh))
	DirAccess.remove_absolute(save.save_path)


func test_entity_restore_rejects_same_group_wrong_role_before_commit() -> void:
	var original := _make_entity("RoleOriginal", "role_original")
	var stats := _add_positive_speed_stats(original)
	var equipment := _add_equipment(original)
	equipment.name = "CustomEquipment"
	var agent := _attach_attribute_save_agent(original, "role")
	var item_def := _make_item("item.role", "weapon", false, 1)
	item_def.stat_modifiers = [_make_modifier_definition("mod.role", "attack_speed", 1.0)]
	content._defs[item_def.item_id] = item_def
	add_child_autofree(original)
	var item := ItemInstance.create(item_def.item_id, 1)
	item.instance_id = "role_item"
	assert_true(equipment.equip(item, "weapon"))
	assert_eq(stats.get_stat_value("attack_speed"), 2.0)
	var record := agent.to_entity_save_record()
	assert_eq(record.restore_groups.CustomEquipment, {"group": "mkit.attributes", "role": "equipment"})

	var fresh := _make_entity("RoleFresh", "role_fresh")
	var fresh_stats := _add_positive_speed_stats(fresh)
	var status := _add_status(fresh)
	status.name = "CustomEquipment"
	var fresh_agent := _attach_attribute_save_agent(fresh, "role")
	var definition := _make_status("status.role", "attack_speed", 3.0)
	content._defs[definition.status_id] = definition
	add_child_autofree(fresh)
	status.set_process(false)
	assert_true(status.apply_status(definition.status_id, null))
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 4.0)
	var before := fresh_agent.to_entity_save_record()
	var before_sources := _source_records(fresh_stats)
	var before_status: StatusEffectInstance = status.active_statuses[definition.status_id]
	assert_eq(before.restore_groups.CustomEquipment, {"group": "mkit.attributes", "role": "status"})
	watch_signals(fresh_stats)
	watch_signals(status)
	var reason := fresh_agent.validate_entity_record(record)
	assert_string_contains(reason, "CustomEquipment")
	assert_ne(fresh_agent.apply_entity_save_record(record), "")
	assert_true(fresh_agent.has_save_errors())
	assert_eq(fresh_agent.to_entity_save_record(), before)
	assert_eq(_source_records(fresh_stats), before_sources)
	assert_same(status.active_statuses[definition.status_id], before_status)
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 4.0)

	# A real persisted equipment record must also be rejected at load preflight.
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = "user://mkit_test_attribute_role_mismatch.json"
	assert_true(save.save_game(original))
	watch_signals(save)
	assert_false(save.load_game(fresh))
	assert_eq(save.last_load_status, "blocked")
	assert_signal_emit_count(save, "load_failed", 1)
	assert_signal_not_emitted(save, "load_completed")
	assert_eq(fresh_agent.to_entity_save_record(), before)
	assert_eq(_source_records(fresh_stats), before_sources)
	assert_same(status.active_statuses[definition.status_id], before_status)
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 4.0)
	assert_signal_not_emitted(fresh_stats, "stat_changed")
	assert_signal_not_emitted(status, "status_applied")
	assert_signal_not_emitted(status, "status_removed")

	# Untagged records with the historical default key also need the right role.
	status.name = "EquipmentController"
	var legacy := record.duplicate(true)
	legacy.erase("restore_groups")
	legacy.components.EquipmentController = legacy.components.CustomEquipment
	legacy.components.erase("CustomEquipment")
	assert_ne(fresh_agent.validate_entity_record(legacy), "")
	DirAccess.remove_absolute(save.save_path)


func test_tagged_ordinary_component_can_use_historical_attribute_key() -> void:
	var entity := _make_entity("OrdinaryRoleOriginal", "ordinary_role_original")
	var stats := _add_positive_speed_stats(entity)
	var ordinary := OrdinarySaveProbe.new()
	ordinary.name = "EquipmentController"
	entity.get_node("Components").add_child(ordinary)
	ordinary.owner = entity
	ordinary.value = 42
	var agent := _attach_attribute_save_agent(entity, "ordinary_role")
	add_child_autofree(entity)
	assert_eq(stats.set_base_stat("attack_speed", 2.0).status, StatBlock.Status.SUCCESS)
	var record := agent.to_entity_save_record()
	assert_eq(record.restore_groups, {"StatsComponent": {"group": "mkit.attributes", "role": "stats"}})
	assert_eq(record.components.EquipmentController, {"value": 42})
	assert_eq(agent.validate_entity_record(record), "")
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = "user://mkit_test_tagged_ordinary_role.json"
	assert_true(save.save_game(entity), "a new record must not reinterpret an ordinary historical name")

	var fresh := _make_entity("OrdinaryRoleFresh", "ordinary_role_fresh")
	var fresh_stats := _add_positive_speed_stats(fresh)
	var fresh_ordinary := OrdinarySaveProbe.new()
	fresh_ordinary.name = "EquipmentController"
	fresh.get_node("Components").add_child(fresh_ordinary)
	fresh_ordinary.owner = fresh
	var fresh_agent := _attach_attribute_save_agent(fresh, "ordinary_role")
	add_child_autofree(fresh)
	watch_signals(save)
	assert_true(save.load_game(fresh))
	assert_eq(save.last_load_status, "primary")
	assert_signal_emit_count(save, "load_completed", 1)
	assert_signal_not_emitted(save, "load_failed")
	assert_eq(fresh_ordinary.value, 42)
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 2.0)
	assert_eq(fresh_agent.to_entity_save_record(), record)
	assert_true(save.save_game(fresh))

	# For new records, a present grouped payload must have its own identity.
	var invalid := record.duplicate(true)
	invalid.restore_groups.erase("StatsComponent")
	assert_ne(fresh_agent.validate_entity_record(invalid), "")
	invalid = record.duplicate(true)
	invalid.restore_groups.StatsComponent = {"group": "mkit.attributes", "role": "equipment"}
	assert_ne(fresh_agent.validate_entity_record(invalid), "")
	invalid = record.duplicate(true)
	invalid.restore_groups.StatsComponent = "mkit.attributes"
	assert_ne(fresh_agent.validate_entity_record(invalid), "")

	# A truly untagged legacy record still has the historical ambiguity.
	var legacy := record.duplicate(true)
	legacy.erase("restore_groups")
	assert_ne(fresh_agent.validate_entity_record(legacy), "")
	DirAccess.remove_absolute(save.save_path)


func test_save_service_outer_restore_result_survives_reentrant_agent_and_service_rejection() -> void:
	var definition := _make_item("item.reentry", "weapon", false, 1)
	definition.stat_modifiers = [_make_modifier_definition("mod.reentry", "attack_speed", 2.0)]
	content._defs[definition.item_id] = definition
	var original := _make_entity("ReentryOriginal", "reentry_original")
	var stats := _add_positive_speed_stats(original)
	var equipment := _add_equipment(original)
	var agent := _attach_attribute_save_agent(original, "reentry")
	add_child_autofree(original)
	var item := ItemInstance.create(definition.item_id, 1)
	item.instance_id = "reentry_item"
	assert_true(equipment.equip(item, "weapon"))
	assert_eq(stats.get_stat_value("attack_speed"), 3.0)
	var record := agent.to_entity_save_record()
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = "user://mkit_test_restore_reentry.json"
	assert_true(save.save_game(original))

	var fresh := _make_entity("ReentryFresh", "reentry_fresh")
	var fresh_stats := _add_positive_speed_stats(fresh)
	var fresh_equipment := _add_equipment(fresh)
	var fresh_agent := _attach_attribute_save_agent(fresh, "reentry")
	add_child_autofree(fresh)
	var nested_record := record.duplicate(true)
	nested_record.components.StatsComponent.base_overrides.attack_speed = 8.0
	var nested_results: Array = []
	var nested_saves: Array = []
	var snapshots: Array = []
	var file_before := FileAccess.get_file_as_string(save.save_path)
	var attempt_nested := func() -> void:
		nested_results.append(fresh_agent.apply_entity_save_record(nested_record))
		nested_results.append(save.load_game(fresh))
		nested_saves.append(save.save_game(fresh))
		snapshots.append(fresh_agent.to_entity_save_record())
	fresh_stats.stat_changed.connect(func(_id: String, _old: float, _new: float) -> void:
		attempt_nested.call())
	fresh_equipment.equipment_changed.connect(func(_slot: String, _item: ItemInstance) -> void:
		attempt_nested.call())
	watch_signals(save)
	watch_signals(fresh_stats)
	watch_signals(fresh_equipment)
	assert_true(save.load_game(fresh))
	assert_false(fresh_agent.has_save_errors())
	assert_eq(save.last_load_status, "primary")
	assert_true(save.load_errors.is_empty())
	assert_signal_emit_count(save, "load_completed", 1)
	assert_signal_not_emitted(save, "load_failed")
	assert_eq(nested_results.size(), 4)
	for i in range(0, nested_results.size(), 2):
		assert_string_contains(nested_results[i], "in progress")
		assert_false(nested_results[i + 1])
	assert_eq(snapshots, [record, record])
	assert_eq(nested_saves, [false, false], "do not overwrite a file while the entity is still restoring other participants")
	assert_signal_emit_count(save, "save_failed", 2)
	assert_signal_not_emitted(save, "save_completed")
	assert_eq(FileAccess.get_file_as_string(save.save_path), file_before)
	assert_eq(fresh_agent.to_entity_save_record(), record)
	assert_eq(fresh_stats.get_stat_value("attack_speed"), 3.0)
	assert_eq(fresh_stats.source_snapshot("reentry_item").size(), 1)
	assert_signal_emit_count(fresh_stats, "stat_changed", 1)
	assert_signal_emit_count(fresh_equipment, "equipment_changed", 1)
	# Successful outer restore must not mark the path blocked.
	assert_true(save.save_game(fresh))
	DirAccess.remove_absolute(save.save_path)


func test_normal_attribute_notifications_allow_consistent_save_and_cold_roundtrip() -> void:
	var gear_one := _make_item("item.notify_one", "weapon", false, 1)
	gear_one.stat_modifiers = [_make_modifier_definition("mod.notify_one", "attack_speed", 1.0)]
	var gear_two := _make_item("item.notify_two", "weapon", false, 1)
	gear_two.stat_modifiers = [_make_modifier_definition("mod.notify_two", "attack_speed", 2.0)]
	var invalid_gear := _make_item("item.notify_invalid", "weapon", false, 1)
	invalid_gear.stat_modifiers = [_make_modifier_definition("mod.notify_invalid", "attack_speed", -2.0)]
	for item_def in [gear_one, gear_two, invalid_gear]:
		content._defs[item_def.item_id] = item_def
	var definition := _make_status("status.notify", "attack_speed", 1.0)
	content._defs[definition.status_id] = definition
	var entity := _make_entity("NotifyEntity", "notify_entity")
	var stats := _add_positive_speed_stats(entity)
	var equipment := _add_equipment(entity)
	var status := _add_status(entity)
	var agent := _attach_attribute_save_agent(entity, "notify")
	add_child_autofree(entity)
	status.set_process(false)
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = "user://mkit_test_attribute_notification.json"
	watch_signals(save)
	watch_signals(stats)
	watch_signals(equipment)
	watch_signals(status)
	var records: Array[Dictionary] = []
	var saved_files: Array[String] = []
	var observations: Array = []
	var equipment_observations: Array = []
	var reentrant_loads: Array = []
	var reentrant_agents: Array = []
	var capture := func() -> void:
		var item := equipment.get_equipped("weapon")
		observations.append([stats.get_stat_value("attack_speed"), item.instance_id if item != null else "", status.has_status(definition.status_id)])
		var record := agent.to_entity_save_record()
		records.append(record)
		assert_true(save.save_game(entity), "a published complete attribute state must be saveable")
		saved_files.append(FileAccess.get_file_as_string(save.save_path))
		reentrant_loads.append(save.load_game(entity))
		reentrant_agents.append(agent.apply_entity_save_record(record))
	stats.stat_changed.connect(func(_id: String, _old: float, _new: float) -> void:
		capture.call())
	equipment.equipment_changed.connect(func(_slot: String, _item: ItemInstance) -> void:
		equipment_observations.append([stats.get_stat_value("attack_speed"), agent.to_entity_save_record()]))
	var first := ItemInstance.create(gear_one.item_id, 1)
	first.instance_id = "notify_one"
	var second := ItemInstance.create(gear_two.item_id, 1)
	second.instance_id = "notify_two"
	var invalid := ItemInstance.create(invalid_gear.item_id, 1)
	invalid.instance_id = "notify_invalid"
	assert_eq(stats.set_base_stat("attack_speed", 2.0).status, StatBlock.Status.SUCCESS)
	assert_true(equipment.equip(first, "weapon"))
	assert_true(equipment.equip(second, "weapon"))
	assert_same(equipment.unequip("weapon"), second)
	assert_true(status.apply_status(definition.status_id, null))
	assert_true(status.remove_status(definition.status_id))
	assert_false(equipment.equip(invalid, "weapon"))
	assert_eq(stats.set_base_stat("attack_speed", 0.0).status, StatBlock.Status.REJECTED)
	assert_eq(observations, [[2.0, "", false], [3.0, "notify_one", false], [4.0, "notify_two", false], [2.0, "", false], [3.0, "", true], [2.0, "", false]])
	assert_eq(equipment_observations, [[3.0, records[1]], [4.0, records[2]], [2.0, records[3]]])
	assert_signal_emit_count(stats, "stat_changed", 6)
	assert_signal_emit_count(equipment, "equipment_changed", 3)
	assert_signal_emit_count(status, "status_applied", 1)
	assert_signal_emit_count(status, "status_removed", 1)
	assert_signal_emit_count(save, "save_completed", 6)
	assert_signal_not_emitted(save, "save_failed")
	assert_signal_not_emitted(save, "load_failed")
	assert_eq(save.last_load_status, "new")
	assert_true(save.load_errors.is_empty())
	assert_eq(reentrant_loads, [false, false, false, false, false, false])
	for reason in reentrant_agents:
		assert_string_contains(reason, "in progress")
	# Validate actual JSON captured synchronously during each notification on
	# distinct fresh authorities, not the still-populated source entity.
	for i in range(saved_files.size()):
		var file := FileAccess.open(save.save_path, FileAccess.WRITE)
		assert_not_null(file)
		if file == null:
			break
		file.store_string(saved_files[i])
		file.close()
		var fresh := _make_entity("NotifyFresh%d" % i, "notify_fresh_%d" % i)
		var fresh_stats := _add_positive_speed_stats(fresh)
		var fresh_equipment := _add_equipment(fresh)
		var fresh_status := _add_status(fresh)
		var fresh_agent := _attach_attribute_save_agent(fresh, "notify")
		add_child_autofree(fresh)
		fresh_status.set_process(false)
		assert_true(save.load_game(fresh))
		assert_eq(fresh_agent.to_entity_save_record(), records[i])
		assert_eq(fresh_stats.get_stat_value("attack_speed"), observations[i][0])
		var fresh_item := fresh_equipment.get_equipped("weapon")
		assert_eq(fresh_item.instance_id if fresh_item != null else "", observations[i][1])
		assert_eq(fresh_status.has_status(definition.status_id), observations[i][2])
		assert_eq(fresh_stats.modifiers_snapshot().size(), 1 if observations[i][1] != "" or observations[i][2] else 0)
	DirAccess.remove_absolute(save.save_path)


func _attach_attribute_save_agent(entity: Node, id: String) -> EntitySaveAgent:
	var agent := EntitySaveAgent.new()
	agent.name = "EntitySaveAgent"
	agent.entity_id = id
	entity.add_child(agent)
	agent.owner = entity
	return agent


func _add_positive_speed_stats(entity: Node) -> StatsComponent:
	var stats := _add_stats(entity, {"attack_speed": 1.0})
	var definition := StatDefinition.new()
	definition.stat_id = "attack_speed"
	definition.min_value = 0.0
	definition.min_inclusive = false
	stats.stat_definitions = [definition]
	return stats


func _source_records(stats: StatsComponent) -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	for modifier in stats.modifiers_snapshot():
		records.append(modifier.to_save_data())
	return records


func _make_entity(entity_name: String, entity_id: String) -> EntityRoot:
	var entity := EntityRoot.new()
	entity.name = entity_name
	var identity := EntityIdentity.new()
	identity.name = "EntityIdentity"
	identity.entity_id = entity_id
	entity.add_child(identity)
	var receiver := CommandReceiver.new()
	receiver.name = "CommandReceiver"
	entity.add_child(receiver)
	var components := Node.new()
	components.name = "Components"
	entity.add_child(components)
	var controllers := Node.new()
	controllers.name = "Controllers"
	entity.add_child(controllers)
	_assign_owner(entity, entity)
	return entity


func _assign_owner(node: Node, owner_node: Node) -> void:
	for child in node.get_children():
		child.owner = owner_node
		_assign_owner(child, owner_node)


func _add_stats(entity: Node, base_stats: Dictionary = {}) -> StatsComponent:
	var stats := StatsComponent.new()
	stats.name = "StatsComponent"
	if base_stats.is_empty():
		base_stats = {"max_hp": 100.0, "attack_power": 10.0, "defense": 0.0,
			"move_speed": 160.0, "max_mana": 0.0, "max_stamina": 100.0,
			"attack_speed": 1.0, "crit_chance": 0.05, "crit_damage": 1.5,
			"cooldown_reduction": 0.0, "luck": 0.0, "damage_multiplier": 1.0,
			"healing_multiplier": 1.0}
	stats.base_stats = base_stats.duplicate(true)
	entity.get_node("Components").add_child(stats)
	stats.owner = entity
	return stats


func _add_health(entity: Node, current_hp: float) -> HealthComponent:
	var health := HealthComponent.new()
	health.name = "HealthComponent"
	health.current_hp = current_hp
	entity.get_node("Components").add_child(health)
	health.owner = entity
	return health


func _add_resource_pool(entity: Node, starting_values: Dictionary = {}) -> ResourcePoolComponent:
	var pool := ResourcePoolComponent.new()
	pool.name = "ResourcePoolComponent"
	pool.starting_values = starting_values.duplicate(true)
	entity.get_node("Components").add_child(pool)
	pool.owner = entity
	return pool


func _add_status(entity: Node) -> StatusEffectController:
	var status := StatusEffectController.new()
	status.name = "StatusEffectController"
	entity.get_node("Controllers").add_child(status)
	status.owner = entity
	return status


func _add_ability(entity: Node) -> AbilityController:
	var ability := AbilityController.new()
	ability.name = "AbilityController"
	entity.get_node("Controllers").add_child(ability)
	ability.owner = entity
	return ability


func _add_inventory(entity: Node, capacity: int) -> InventoryController:
	var inventory := InventoryController.new()
	inventory.name = "InventoryController"
	inventory.capacity = capacity
	entity.get_node("Controllers").add_child(inventory)
	inventory.owner = entity
	return inventory


func _add_equipment(entity: Node) -> EquipmentController:
	var equipment := EquipmentController.new()
	equipment.name = "EquipmentController"
	entity.get_node("Controllers").add_child(equipment)
	equipment.owner = entity
	return equipment


func _make_modifier(
	modifier_id: String, stat_id: String, value: float, duration: float
) -> StatModifier:
	var modifier := StatModifier.new()
	modifier.modifier_id = modifier_id
	modifier.stat_id = stat_id
	modifier.source_id = modifier_id
	modifier.operation = StatModifierDefinition.Operation.FLAT_ADD
	modifier.value = value
	modifier.remaining_duration = duration
	return modifier


func _make_modifier_definition(
	modifier_id: String, stat_id: String, value: float
) -> StatModifierDefinition:
	var modifier := StatModifierDefinition.new()
	modifier.modifier_id = modifier_id
	modifier.stat_id = stat_id
	modifier.operation = StatModifierDefinition.Operation.FLAT_ADD
	modifier.value = value
	return modifier


func _modifier_source_count(stats: StatsComponent, source_id: String) -> int:
	return stats.source_snapshot(source_id).size()


func _make_status(status_id: String, stat_id: String, value: float) -> StatusEffectDefinition:
	var status := StatusEffectDefinition.new()
	status.status_id = status_id
	status.duration = 6.0
	status.tick_interval = 0.0
	status.max_stacks = 3
	status.stat_modifiers = [_make_modifier_definition("mod.%s" % status_id, stat_id, value)]
	return status


func _make_ability(ability_id: String, cooldown: float, charges: int = 1) -> AbilityDefinition:
	var ability := AbilityDefinition.new()
	ability.ability_id = ability_id
	ability.cooldown = cooldown
	ability.charges = charges
	ability.cost_type = "none"
	ability.effects = []
	ability.conditions = []
	return ability


func _make_item(
	item_id: String, equipment_slot: String, stackable: bool, max_stack: int
) -> ItemDefinition:
	var item := ItemDefinition.new()
	item.item_id = item_id
	item.equipment_slot = equipment_slot
	item.stackable = stackable
	item.max_stack = max_stack
	return item
