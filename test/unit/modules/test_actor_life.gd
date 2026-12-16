extends GutTest

var block: StatBlock
var life: ActorLife


func _setup_life(hp: float, maximum: float, policy: Variant) -> bool:
	var cap := StatDefinition.new()
	cap.stat_id = "capacity"
	var power := StatDefinition.new()
	power.stat_id = "power"
	block = StatBlock.new()
	block.configure([cap, power], {"capacity": maximum, "power": 1.0})
	life = ActorLife.new()
	return life.configure(block, "capacity", hp, policy, true)


func test_mk_ac04_life_sequence(policy = use_parameters([0, 1])) -> void:
	assert_true(_setup_life(70, 100, policy))
	assert_eq(life.damage(20), {"success": true, "before": 70.0, "after": 50.0,
		"max": 100.0, "computed": 20.0, "actual": 20.0, "lethal": false})
	var healed := life.heal(30)
	assert_eq(healed.after, 80.0)
	assert_eq(healed.actual, 30.0)
	assert_eq(life.heal(999).actual, 20.0)
	assert_eq(life.current_hp(), 100.0)
	var full := life.heal(100)
	assert_eq(full.requested, 100.0)
	assert_eq(full.actual, 0.0)
	var lowered := block.set_base_batch({"capacity": 60})
	assert_eq(lowered.life.after, 60.0)
	assert_eq(lowered.life.actual, -40.0)
	var raised := block.set_base_batch({"capacity": 120})
	var expected := 60.0 if policy == ActorLife.MaxPolicy.KEEP_CURRENT else 120.0
	assert_eq(raised.life, {"before": 60.0, "after": expected, "old_max": 60.0,
		"new_max": 120.0, "actual": expected - 60.0, "reason": "max_changed"})
	var lethal := life.damage(999)
	assert_eq(lethal.actual, expected)
	assert_true(lethal.lethal)
	assert_eq(life.current_hp(), 0.0)
	assert_false(life.heal(100).success)
	assert_false(life.damage(5).success)
	assert_eq(block.set_base_batch({"capacity": 150}).life.after, 0.0)
	assert_true(life.is_dead())


func test_mk_ac04_growth(policy = use_parameters([0, 1])) -> void:
	assert_true(_setup_life(60, 100, policy))
	assert_eq(block.set_base_batch({"capacity": 150}).life.after, 60.0 if policy == 0 else 110.0)
	assert_eq(life.max_hp(), 150.0)
	assert_true(_setup_life(1e308, 1e308, policy))
	var big := block.set_base_batch({"capacity": 1.7e308})
	assert_eq(big.life.after, 1e308 if policy == 0 else 1.7e308)
	assert_eq(big.life.actual, life.current_hp() - 1e308)
	assert_false(life.is_dead())


func test_mk_ac04_binary64() -> void:
	for amount: float in [0.0, 1.0, 3.0]:
		var actual := 4.0 if amount == 3.0 else 0.0
		assert_true(_setup_life(1e16, 2e16, ActorLife.MaxPolicy.KEEP_CURRENT))
		assert_eq(life.damage(amount).actual, actual)
		assert_eq(life.current_hp(), 1e16 - actual)
		assert_true(_setup_life(1e16, 2e16, ActorLife.MaxPolicy.KEEP_CURRENT))
		assert_eq(life.heal(amount).actual, actual)
		assert_eq(life.current_hp(), 1e16 + actual)
	assert_true(_setup_life(0.25, 1, ActorLife.MaxPolicy.KEEP_CURRENT))
	assert_eq(life.damage(0.125).actual, 0.125)
	assert_eq(life.current_hp(), 0.125)


func test_mk_ac04_atomic_rejection() -> void:
	for policy: Variant in [null, -1, 2, false]:
		assert_false(_setup_life(60, 100, policy))
		assert_true(life.configure(block, "capacity", 60, ActorLife.MaxPolicy.KEEP_CURRENT, false))
	assert_true(_setup_life(60, 100, ActorLife.MaxPolicy.ADD_MAX_INCREASE))
	var modifier := StatModifier.new()
	modifier.source_id = "item"
	modifier.modifier_id = "bonus"
	modifier.stat_id = "power"
	modifier.value = 2
	for maximum: float in [0.0, NAN, -1.0, INF]:
		var failed := block.apply_batch({"power": 9, "capacity": maximum}, {"item": [modifier]})
		assert_eq(failed.status, StatBlock.Status.REJECTED)
		assert_eq(block.base_snapshot(), {"capacity": 100.0, "power": 1.0})
		assert_eq(block.effective_snapshot(), block.base_snapshot())
		assert_true(block.source_snapshot("item").is_empty())
		assert_eq(life.current_hp(), 60.0)
	assert_eq(block.apply_batch({"capacity": 30, "power": NAN}, {}).status, StatBlock.Status.REJECTED)
	assert_eq(life.max_hp(), 100.0)
	for amount: float in [-1, NAN, INF, -INF]:
		assert_false(life.damage(amount).success)
		assert_false(life.heal(amount).success)
		assert_eq(life.current_hp(), 60.0)
	assert_false(life.is_dead())


func test_mk_ac04_initial_state_and_modifier_max() -> void:
	assert_false(_setup_life(101, 100, 0))
	assert_false(life.configure(block, "unknown", 1, 0, true))
	assert_false(life.configure(block, "capacity", NAN, 0, true))
	assert_false(life.configure(block, "capacity", 0, 0, false))
	assert_true(life.configure(block, "capacity", 0, 0, true))
	assert_true(life.is_dead())
	assert_false(ActorLife.new().configure(block, "capacity", 50, 1, true))
	assert_true(_setup_life(60, 100, ActorLife.MaxPolicy.ADD_MAX_INCREASE))
	var modifier := StatModifier.new()
	modifier.source_id = "item"
	modifier.modifier_id = "bonus"
	modifier.stat_id = "capacity"
	modifier.value = 50
	assert_eq(block.validate_batch({}, {"item": [modifier]}).life.after, 110.0)
	assert_eq(life.current_hp(), 60.0)
	assert_eq(block.replace_source("item", [modifier]).life.after, 110.0)
	assert_eq(life.max_hp(), 150.0)
	assert_eq(block.remove_source("item").life.after, 100.0)


func test_proj_01_clamped_max_growth_stages_hp_without_publishing_diagnostics() -> void:
	assert_true(_setup_life(60.0, 100.0, ActorLife.MaxPolicy.ADD_MAX_INCREASE))
	var lower := StatModifier.new()
	lower.stat_id = "capacity"
	lower.source_id = "S"
	lower.modifier_id = "minimum"
	lower.operation = StatModifierDefinition.Operation.CLAMP_MIN
	lower.value = 120.0
	var sources := {"S": [lower]}
	var expected := {"status": StatBlock.Status.SUCCESS, "reason": "",
		"changes": {"capacity": {"old": 100.0, "new": 120.0}},
		"life": {"before": 60.0, "after": 80.0, "old_max": 100.0, "new_max": 120.0,
			"actual": 20.0, "reason": "max_changed"}}
	assert_eq(block.validate_batch({}, sources), expected)
	assert_eq(life.max_hp(), 100.0)
	assert_eq(life.current_hp(), 60.0)
	assert_eq(block.apply_batch({}, sources), expected)
	assert_eq(life.max_hp(), 120.0)
	assert_eq(life.current_hp(), 80.0)
