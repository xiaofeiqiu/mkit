extends GutTest


func _definition(id: String) -> StatDefinition:
	var definition := StatDefinition.new()
	definition.stat_id = id
	return definition


func _block(definitions: Array[StatDefinition], values: Dictionary) -> StatBlock:
	var block := StatBlock.new()
	assert_eq(block.configure(definitions, values).status, StatBlock.Status.SUCCESS)
	return block


func _modifier(source: String, id: String, stat: String, operation: int, value: float, priority: int = 0) -> StatModifier:
	var modifier := StatModifier.new()
	modifier.source_id = source
	modifier.modifier_id = id
	modifier.stat_id = stat
	modifier.operation = operation
	modifier.value = value
	modifier.priority = priority
	return modifier


func _value(block: StatBlock, id: String) -> float:
	var result := block.query(id)
	assert_eq(result.status, StatBlock.Status.SUCCESS)
	return result.get("value", NAN)


func _reject_unchanged(block: StatBlock, source: String, modifiers: Array, stat: String, expected: float) -> void:
	var before := block.base_snapshot()
	var snapshots: Array[Dictionary] = []
	for modifier in block.modifiers_snapshot():
		snapshots.append(modifier.to_save_data())
	var result := block.replace_source(source, modifiers)
	assert_eq(result.status, StatBlock.Status.REJECTED)
	assert_ne(result.reason, "")
	assert_eq(block.base_snapshot(), before)
	assert_eq(_value(block, stat), expected)
	var after: Array[Dictionary] = []
	for modifier in block.modifiers_snapshot():
		after.append(modifier.to_save_data())
	assert_eq(after, snapshots)


func test_mk_ac01_add_replace_remove_and_isolation() -> void:
	var definition := _definition("attack")
	var player := _block([definition], {"attack": 100.0})
	var enemy := _block([definition], {"attack": 100.0})
	var a := _modifier("A", "bonus", "attack", StatModifierDefinition.Operation.FLAT_ADD, 20.0)
	var b := _modifier("B", "bonus", "attack", StatModifierDefinition.Operation.PERCENT_ADD, 0.25)
	var c := _modifier("C", "bonus", "attack", StatModifierDefinition.Operation.PERCENT_MULTIPLY, 1.2)
	assert_eq(player.replace_source("A", [a]).status, StatBlock.Status.SUCCESS)
	assert_eq(player.replace_source("B", [b]).status, StatBlock.Status.SUCCESS)
	assert_eq(player.replace_source("C", [c]).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(player, "attack"), 180.0)
	assert_eq(_value(enemy, "attack"), 100.0)
	a.value = 40.0
	assert_eq(_value(player, "attack"), 180.0, "input ownership")
	assert_eq(player.replace_source("A", [a]).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(player, "attack"), 210.0)
	assert_eq(player.remove_source("B").status, StatBlock.Status.SUCCESS)
	assert_eq(_value(player, "attack"), 168.0)
	assert_eq(player.remove_source("A").status, StatBlock.Status.SUCCESS)
	assert_eq(_value(player, "attack"), 120.0)
	assert_eq(player.remove_source("A").status, StatBlock.Status.NO_CHANGE)
	assert_true(player.source_snapshot("B").is_empty())
	assert_true(player.source_snapshot("A").is_empty())
	assert_eq(player.replace_source("C", [c]).status, StatBlock.Status.NO_CHANGE)
	var detached := player.source_snapshot("C")
	detached[0].value = 99.0
	var detached_base := player.base_snapshot()
	detached_base["attack"] = 1.0
	definition.min_value = 500.0
	assert_eq(_value(player, "attack"), 120.0)
	assert_eq(player.set_base_batch({"attack": 200.0}).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(player, "attack"), 240.0)
	assert_eq(_value(enemy, "attack"), 100.0)


func test_mk_ac01_override_tie_and_deterministic_float_order() -> void:
	var definition := _definition("attack")
	var a := _modifier("A", "one", "attack", StatModifierDefinition.Operation.OVERRIDE, 70.0, 4)
	var b := _modifier("B", "two", "attack", StatModifierDefinition.Operation.OVERRIDE, 80.0, 4)
	var c := _modifier("C", "cap", "attack", StatModifierDefinition.Operation.CLAMP_MAX, 75.0)
	var forward := _block([definition], {"attack": 100.0})
	var reverse := _block([definition], {"attack": 100.0})
	assert_eq(forward.apply_batch({}, {"A": [a], "B": [b], "C": [c]}).status, StatBlock.Status.SUCCESS)
	assert_eq(reverse.apply_batch({}, {"C": [c], "B": [b], "A": [a]}).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(forward, "attack"), 75.0)
	assert_eq(_value(reverse, "attack"), 75.0)
	assert_eq(forward.remove_source("C").status, StatBlock.Status.SUCCESS)
	assert_eq(_value(forward, "attack"), 80.0)
	var f := _modifier("float", "a", "attack", StatModifierDefinition.Operation.FLAT_ADD, 1e16)
	var g := _modifier("float", "b", "attack", StatModifierDefinition.Operation.FLAT_ADD, -1e16)
	var h := _modifier("float", "c", "attack", StatModifierDefinition.Operation.FLAT_ADD, 1.0)
	var first := _block([definition], {"attack": 0.0})
	var second := _block([definition], {"attack": 0.0})
	assert_eq(first.replace_source("float", [f, g, h]).status, StatBlock.Status.SUCCESS)
	assert_eq(second.replace_source("float", [h, g, f]).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(first, "attack"), 1.0)
	assert_eq(_value(second, "attack"), 1.0)
	assert_eq(second.replace_source("float", [g, f, h]).status, StatBlock.Status.NO_CHANGE)


func test_mk_ac01_domains_and_atomic_multi_stat_rejection() -> void:
	var probability := _definition("probability")
	probability.min_value = 0.0
	probability.max_value = 1.0
	probability.max_policy = StatDefinition.BoundaryPolicy.CLAMP
	var speed := _definition("speed")
	speed.min_value = 0.0
	speed.min_inclusive = false
	var maximum := _definition("maximum")
	maximum.min_value = 0.0
	maximum.min_inclusive = false
	var block := _block([probability, speed, maximum], {"probability": 0.9, "speed": 1.0, "maximum": 100.0})
	var bonus := _modifier("bonus", "flat", "probability", StatModifierDefinition.Operation.FLAT_ADD, 0.3)
	assert_eq(block.replace_source("bonus", [bonus]).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "probability"), 1.0)
	assert_eq(_value(block, "speed"), 1.0)
	assert_eq(_value(block, "maximum"), 100.0)
	var slow := _modifier("slow", "flat", "speed", StatModifierDefinition.Operation.FLAT_ADD, -1.0)
	assert_eq(block.apply_batch({"maximum": 60.0}, {"slow": [slow]}).status, StatBlock.Status.REJECTED)
	assert_eq(_value(block, "speed"), 1.0)
	assert_eq(_value(block, "maximum"), 100.0)
	assert_eq(_value(block, "probability"), 1.0)
	assert_true(block.source_snapshot("slow").is_empty())
	assert_eq(block.set_base_batch({"probability": 1.2, "maximum": 60.0}).status, StatBlock.Status.REJECTED)
	assert_eq(block.base_snapshot()["probability"], 0.9)
	assert_eq(_value(block, "maximum"), 100.0)
	var zero_cap := _modifier("cap", "zero", "speed", StatModifierDefinition.Operation.CLAMP_MAX, 0.0)
	_reject_unchanged(block, "cap", [zero_cap], "speed", 1.0)
	var outside := _modifier("cap", "min", "probability", StatModifierDefinition.Operation.CLAMP_MIN, 1.2)
	_reject_unchanged(block, "cap", [outside], "probability", 1.0)
	var open_cap := _modifier("cap", "zero", "speed", StatModifierDefinition.Operation.CLAMP_MIN, 0.0)
	var zero := _modifier("cap", "override", "speed", StatModifierDefinition.Operation.OVERRIDE, 0.0)
	_reject_unchanged(block, "cap", [open_cap, zero], "speed", 1.0)


func test_mk_ac01_bad_keys_numeric_and_intermediate_rejection() -> void:
	var block := _block([_definition("attack"), _definition("other")], {"attack": 100.0, "other": 5.0})
	var a := _modifier("A", "ok", "attack", StatModifierDefinition.Operation.FLAT_ADD, 20.0)
	assert_eq(block.replace_source("A", [a]).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "attack"), 120.0)
	_reject_unchanged(block, "A", [a, a], "attack", 120.0)
	_reject_unchanged(block, "", [a], "attack", 120.0)
	for bad in [
		_modifier("A", "", "attack", StatModifierDefinition.Operation.FLAT_ADD, 1.0),
		_modifier("different", "ok", "attack", StatModifierDefinition.Operation.FLAT_ADD, 1.0),
		_modifier("A", "ok", "unknown", StatModifierDefinition.Operation.FLAT_ADD, 1.0),
		_modifier("A", "ok", "attack", 99, 1.0),
		_modifier("A", "ok", "attack", StatModifierDefinition.Operation.PERCENT_MULTIPLY, -0.1),
		_modifier("A", "ok", "attack", StatModifierDefinition.Operation.FLAT_ADD, NAN),
		_modifier("A", "ok", "attack", StatModifierDefinition.Operation.FLAT_ADD, INF)
	]:
		_reject_unchanged(block, "A", [bad], "attack", 120.0)
	var large := _modifier("A", "a", "attack", StatModifierDefinition.Operation.FLAT_ADD, 1e308)
	var another := _modifier("A", "b", "attack", StatModifierDefinition.Operation.FLAT_ADD, 1e308)
	var overriding :=  _modifier("A", "c", "attack", StatModifierDefinition.Operation.OVERRIDE, 1.0)
	_reject_unchanged(block, "A", [large, another, overriding], "attack", 120.0)
	large.operation = StatModifierDefinition.Operation.PERCENT_MULTIPLY
	another.operation = StatModifierDefinition.Operation.PERCENT_MULTIPLY
	_reject_unchanged(block, "A", [large, another, overriding], "attack", 120.0)
	assert_eq(block.set_base_batch({"other": 6.0, "unknown": 0.0}).status, StatBlock.Status.REJECTED)
	assert_eq(block.set_base_batch({"other": 6.0, "attack": NAN}).status, StatBlock.Status.REJECTED)
	assert_eq(_value(block, "other"), 5.0)
	assert_eq(block.query("unknown").status, StatBlock.Status.REJECTED)
	assert_false(block.query("unknown").has("value"))


func test_required_optional_and_definition_validation() -> void:
	var required := _definition("required")
	var optional := _definition("optional")
	optional.required = false
	optional.default_value = 2.0
	var block := StatBlock.new()
	assert_eq(block.configure([required, optional], {}).status, StatBlock.Status.REJECTED)
	assert_false(block.is_configured())
	assert_eq(block.configure([required, required], {"required": 1.0}).status, StatBlock.Status.REJECTED)
	assert_eq(block.configure([required], {"required": "1.0"}).status, StatBlock.Status.REJECTED)
	assert_eq(block.configure([required], {"required": 1.0, "unknown": 1.0}).status, StatBlock.Status.REJECTED)
	assert_eq(block.configure([required, optional], {"required": 1.0}).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "optional"), 2.0)
	assert_eq(block.set_base_batch({"required": 1.0}).status, StatBlock.Status.NO_CHANGE)
	var invalid := _definition("invalid")
	invalid.required = false
	assert_eq(StatBlock.new().configure([invalid], {}).status, StatBlock.Status.REJECTED)
	invalid.required = true
	invalid.min_value = 1.0
	invalid.max_value = 1.0
	invalid.min_inclusive = false
	assert_eq(StatBlock.new().configure([invalid], {"invalid": 1.0}).status, StatBlock.Status.REJECTED)
	invalid.max_value = 2.0
	invalid.min_policy = StatDefinition.BoundaryPolicy.CLAMP
	assert_eq(StatBlock.new().configure([invalid], {"invalid": 1.5}).status, StatBlock.Status.REJECTED)
	invalid.min_inclusive = true
	invalid.min_policy = StatDefinition.BoundaryPolicy.REJECT
	invalid.max_value = 1.0
	assert_eq(StatBlock.new().configure([invalid], {"invalid": 1.0}).status, StatBlock.Status.SUCCESS)


func test_removal_is_validated_and_atomic() -> void:
	var definition := _definition("bounded")
	definition.min_value = 0.0
	definition.max_value = 10.0
	var block := _block([definition], {"bounded": 5.0})
	var positive := _modifier("positive", "add", "bounded", StatModifierDefinition.Operation.FLAT_ADD, 8.0)
	var negative := _modifier("negative", "add", "bounded", StatModifierDefinition.Operation.FLAT_ADD, -8.0)
	assert_eq(block.apply_batch({}, {"positive": [positive], "negative": [negative]}).status, StatBlock.Status.SUCCESS)
	assert_eq(block.remove_source("negative").status, StatBlock.Status.REJECTED)
	assert_eq(block.source_snapshot("negative").size(), 1)
	assert_eq(block.source_snapshot("positive").size(), 1)
	assert_eq(_value(block, "bounded"), 5.0)
	assert_eq(block.apply_batch({}, {"positive": [], "negative": []}).status, StatBlock.Status.SUCCESS)
	assert_true(block.modifiers_snapshot().is_empty())
	assert_eq(_value(block, "bounded"), 5.0)
