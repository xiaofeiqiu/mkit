extends GutTest

const UNDERFLOW := {"status": StatBlock.Status.REJECTED, "reason": "multiply_underflow", "changes": {}}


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


# The least positive binary64 is one unit in the last place at zero.
func _least_positive() -> float:
	var u := PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0]).decode_double(0)
	assert_true(u > 0.0)
	assert_eq(u * 0.5, 0.0)
	return u


func _factor(source: String, value: float, index := 0) -> StatModifier:
	return _modifier(source, str(index), "x", StatModifierDefinition.Operation.PERCENT_MULTIPLY, value, index)


func _halves(source: String, count: int) -> Array[StatModifier]:
	var modifiers: Array[StatModifier] = []
	for index in count:
		modifiers.append(_modifier(source, str(index), "x", StatModifierDefinition.Operation.PERCENT_MULTIPLY, 0.5))
	return modifiers


func _snapshot(block: StatBlock, life: ActorLife = null) -> Dictionary:
	var records: Array[Dictionary] = []
	for modifier in block.modifiers_snapshot():
		records.append(modifier.to_save_data())
	var values := block.effective_snapshot()
	var queries := {}
	for id in values:
		queries[id] = block.query(id)
	var state := {"base": block.base_snapshot(), "records": records, "values": values, "queries": queries}
	if life != null:
		state.life = [life.max_hp(), life.current_hp(), life.is_dead()]
	return state


func _assert_underflow(block: StatBlock, bases: Dictionary, sources: Dictionary, life: ActorLife = null) -> void:
	var before := _snapshot(block, life)
	assert_eq(block.validate_batch(bases, sources), UNDERFLOW)
	assert_eq(_snapshot(block, life), before)
	assert_eq(block.apply_batch(bases, sources), UNDERFLOW)
	assert_eq(_snapshot(block, life), before)


func test_mul_01_cumulative_factor_binary64_boundary_across_sources() -> void:
	var u := _least_positive()
	var block := _block([_definition("x")], {"x": 10.0})
	var a := _halves("A", 600)
	var b := _halves("B", 474)
	assert_eq(block.replace_source("A", a).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "x"), 10.0 * pow(2.0, -600))
	assert_eq(block.replace_source("B", b).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "x"), 10.0 * u)
	b.append(_factor("B", 0.5, 474))
	var before := _snapshot(block)
	assert_eq(block.replace_source("B", b), UNDERFLOW)
	assert_eq(_snapshot(block), before)
	assert_eq(block.source_snapshot("B").size(), 474)
	var empty := _block([_definition("x")], {"x": 10.0})
	_assert_underflow(empty, {}, {"A": a, "B": b})
	a.reverse()
	b.reverse()
	_assert_underflow(empty, {}, {"B": b, "A": a})


func test_mul_02_final_product_signed_zero_and_base_change() -> void:
	var u := _least_positive()
	var half := {"A": [_factor("A", 0.5)]}
	for base in [u, -u]:
		_assert_underflow(_block([_definition("x")], {"x": base}), {}, half)
	var block := _block([_definition("x")], {"x": 2.0 * u})
	assert_eq(block.apply_batch({}, half).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "x"), u)
	var before := _snapshot(block)
	assert_eq(block.set_base_batch({"x": u}), UNDERFLOW)
	assert_eq(_snapshot(block), before)


func test_mul_03_legitimate_zeroes() -> void:
	var u := _least_positive()
	var half := _factor("A", 0.5, 1)
	for modifiers in [
		[_factor("A", 0.0), half],
		[_factor("A", -0.0), half],
		[_modifier("A", "flat", "x", StatModifierDefinition.Operation.FLAT_ADD, -10.0), half],
		[_modifier("A", "percent", "x", StatModifierDefinition.Operation.PERCENT_ADD, -1.0), half],
		[_modifier("A", "override", "x", StatModifierDefinition.Operation.OVERRIDE, 0.0)],
		[_modifier("A", "cap", "x", StatModifierDefinition.Operation.CLAMP_MAX, 0.0)],
		[_factor("A", 0.0), _factor("A", u, 1), _factor("A", 0.5, 2)]
	]:
		var block := _block([_definition("x")], {"x": 10.0})
		assert_eq(block.replace_source("A", modifiers).status, StatBlock.Status.SUCCESS)
		assert_eq(_value(block, "x"), 0.0)
	var additive := _block([_definition("x")], {"x": u})
	var percent := _modifier("A", "percent", "x", StatModifierDefinition.Operation.PERCENT_ADD, -0.5)
	assert_eq(additive.replace_source("A", [percent]).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(additive, "x"), 0.0)


func test_mul_03_later_modifiers_and_domain_cannot_mask_underflow() -> void:
	var u := _least_positive()
	var tiny := _factor("A", u)
	var half := _factor("A", 0.5, 1)
	var ordinary := _block([_definition("x")], {"x": 10.0})
	_assert_underflow(ordinary, {}, {"A": [_factor("A", 0.0, 2), half, tiny]})
	_assert_underflow(ordinary, {"x": 0.0}, {"A": [tiny, half, _factor("A", 2.0, 2)]})
	var small := _block([_definition("x")], {"x": u})
	for operation in [StatModifierDefinition.Operation.OVERRIDE, StatModifierDefinition.Operation.CLAMP_MIN]:
		_assert_underflow(small, {}, {"A": [half, _modifier("A", "limit", "x", operation, 1.0)]})
	var bounded := _definition("x")
	bounded.min_value = 1.0
	bounded.min_policy = StatDefinition.BoundaryPolicy.CLAMP
	_assert_underflow(_block([bounded], {"x": 1.0}), {}, {"A": [tiny, half]})
	var large := _factor("A", 1e308)
	var overflow := _factor("A", 1e308, 1)
	assert_eq(ordinary.replace_source("A", [large, overflow, _factor("A", 0.0, 2)]).reason, "non_finite_intermediate")
	assert_eq(ordinary.replace_source("A", [tiny, half, _factor("A", -1.0, 2)]).reason, "negative_factor")


func test_mul_04_removal_must_validate_remaining_product() -> void:
	var u := _least_positive()
	var block := _block([_definition("x")], {"x": u})
	var sources := {"A": [_factor("A", 2.0)], "B": [_factor("B", 0.5)]}
	assert_eq(block.apply_batch({}, sources).status, StatBlock.Status.SUCCESS)
	assert_eq(_value(block, "x"), u)
	var before := _snapshot(block)
	_assert_underflow(block, {}, {"A": []})
	assert_eq(block.remove_source("A"), UNDERFLOW)
	assert_eq(_snapshot(block), before)
	assert_eq(block.apply_batch({}, {"A": [], "B": []}).status, StatBlock.Status.SUCCESS)
	assert_true(block.modifiers_snapshot().is_empty())
	assert_eq(block.remove_source("A").status, StatBlock.Status.NO_CHANGE)


func test_mul_05_rejection_preserves_bound_life_and_all_attributes() -> void:
	var block := _block([_definition("capacity"), _definition("x")], {"capacity": 100.0, "x": _least_positive()})
	var life := ActorLife.new()
	assert_true(life.configure(block, "capacity", 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, false))
	_assert_underflow(block, {"capacity": 50.0}, {"A": [_factor("A", 0.5)]}, life)
	assert_eq(block.set_base_batch({"capacity": 50.0}).status, StatBlock.Status.SUCCESS)
	assert_eq(life.max_hp(), 50.0)
	assert_eq(life.current_hp(), 50.0)
	assert_false(life.is_dead())


func test_proj_03_clamp_diagnostic_is_private_even_on_equal_values() -> void:
	var cap := _definition("limit")
	cap.min_value = 1.0
	cap.min_policy = StatDefinition.BoundaryPolicy.CLAMP
	var block := _block([cap], {"limit": 1.0})
	var life := ActorLife.new()
	assert_true(life.configure(block, "limit", 1.0, ActorLife.MaxPolicy.KEEP_CURRENT, false))
	var reduction := _modifier("A", "m", "limit", StatModifierDefinition.Operation.FLAT_ADD, -1.0)
	var sources := {"A": [reduction]}
	var expected := {"status": StatBlock.Status.SUCCESS, "reason": "", "changes": {}}
	var staged := {}
	assert_eq(block._prepare_batch({}, sources, staged), expected)
	assert_true(staged.max_lower_clamped)
	assert_eq(staged["values"], {"limit": 1.0})
	assert_eq(block.validate_batch({}, sources), expected)
	assert_eq(block.source_snapshot("A"), [])
	assert_eq(block.apply_batch({}, sources), expected)
	assert_eq(block.effective_snapshot(), {"limit": 1.0})
	assert_eq(block.query("limit"), {"status": StatBlock.Status.SUCCESS, "reason": "", "value": 1.0})
	var unchanged := {}
	assert_eq(block._prepare_batch({}, sources, unchanged), {
		"status": StatBlock.Status.NO_CHANGE, "reason": "", "changes": {}})
	assert_eq(unchanged, {})
