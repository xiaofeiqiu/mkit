class_name DamagePipeline
extends Resource
## Optional stat-block damage rules. A request without a pipeline retains the legacy formula.

## Stats used for physical and spell resistance, and hit accuracy minus target evade.
@export var armor_stat := "armor"
## Target resistance to spells.
@export var resist_stat := "resist"
## Attacker hit probability before evasion.
@export var accuracy_stat := "accuracy"
## Positive reduction numerator. Zero disables proportional resistance.
@export var resistance_scale := 20.0
## Apply hit probability before intermediate damage stages.
@export var check_hit := true
## Quantization applied after modifiers and critical hits.
@export_enum("Nearest", "Down", "Up") var rounding := 0
## Optional multiplicative stages; each callable receives the request.
var modifiers: Array[Callable] = []


## Resolve the existing scene pipeline from caller-provided declared stat blocks.
## Missing optional inputs use this legacy pipeline's explicit defaults, not StatBlock defaults.
func evaluate(req: DamageRequest) -> DamageResult:
	var result := DamageResult.new()
	result.source = req.source
	result.target = req.target
	result.damage_type = req.damage_type
	result.element_type = req.element_type
	result.base_amount = req.base_amount
	var source := req.source_stats
	var target := req.target_stats
	if source == null or target == null:
		result.trace.failure = "missing stat block"
		return result
	if check_hit and req.can_evade and not _roll(_stat(source, accuracy_stat, 1) - _stat(target, "evade_chance", 0.0), req):
		result.was_missed = true
		result.was_evaded = true
		return result
	var hp := _stat(target, "hp", 0.0)
	var maximum := _stat(target, "max_hp", hp)
	var basis := maximum
	if req.hp_basis == "current":
		basis = hp
	elif req.hp_basis == "missing":
		basis = maximum - hp
	var portion := minf(basis * req.hp_ratio, req.hp_term_cap)
	var raw := maxf(0.0, req.base_amount + _stat(source, "attack_power", 0.0) * req.attack_ratio + _stat(source, "magic_power", 0.0) * req.magic_ratio + portion)
	result.trace.raw = raw
	var amount := raw
	if req.damage_type != "true":
		var defense := _stat(target, resist_stat if req.damage_type == "magic" else armor_stat, 0.0)
		if resistance_scale > 0:
			amount *= resistance_scale / (resistance_scale + maxf(0, defense))
		if req.can_block and _roll(_stat(target, "block_chance", 0.0), req):
			result.was_blocked = true
			amount *= 1.0 - clampf(_stat(target, "block_reduction", 0.0), 0, 1)
		for modifier in modifiers:
			amount *= maxf(0, modifier.call(req))
		if req.can_crit and _roll(_stat(source, "crit_chance", 0.0), req):
			result.was_critical = true
			amount *= _stat(source, "crit_damage", 1.5)
	var rounded := roundf(amount)
	if rounding == 1:
		rounded = floorf(amount)
	elif rounding == 2:
		rounded = ceilf(amount)
	result.final_amount = minf(maxf(1, rounded), maxf(0, hp - req.min_target_hp)) if amount > 0 else 0.0
	result.was_lethal = hp > 0 and result.final_amount >= hp
	result.lifesteal_amount = roundf(result.final_amount * maxf(0, _stat(source, "lifesteal", 0.0)))
	return result


func _stat(block: StatBlock, id: String, optional_default: float) -> float:
	var result := block.query(id)
	return result.value if result.status == StatBlock.Status.SUCCESS else optional_default


func _roll(chance: float, req: DamageRequest) -> bool:
	if chance <= 0 or chance >= 1:
		return chance >= 1
	if req.stream != null:
		return req.stream.randf() < chance
	var random := Mkit.random()
	return (random.randf() if random != null else randf()) < chance
