class_name StatBlock
extends RefCounted
## Node-independent base stats and ordered modifiers used by components and combat.

## Base values keyed by stat identifier.
var base_stats: Dictionary = {}
## Per-stat modifiers, with the same stacking and calculation order as StatsComponent.
var modifiers_by_stat: Dictionary = {}


## Calculate a modified stat with fallback for absent values.
func get_stat_value(stat_id: String, fallback: float = 0.0) -> float:
	var base_value := float(base_stats.get(stat_id, fallback))
	var value := base_value
	var modifiers: Array[StatModifier] = []
	if modifiers_by_stat.has(stat_id):
		modifiers = modifiers_by_stat[stat_id]
	var flat_add := 0.0
	var percent_add := 0.0
	var percent_multiply := 1.0
	var override_values: Array[float] = []
	var clamp_min := -INF
	var clamp_max := INF
	modifiers.sort_custom(func(a, b): return a.priority < b.priority)
	for m: StatModifier in modifiers:
		match m.operation:
			StatModifierDefinition.Operation.FLAT_ADD:
				flat_add += m.value
			StatModifierDefinition.Operation.PERCENT_ADD:
				percent_add += m.value
			StatModifierDefinition.Operation.PERCENT_MULTIPLY:
				percent_multiply *= m.value
			StatModifierDefinition.Operation.OVERRIDE:
				override_values.append(m.value)
			StatModifierDefinition.Operation.CLAMP_MIN:
				clamp_min = max(clamp_min, m.value)
			StatModifierDefinition.Operation.CLAMP_MAX:
				clamp_max = min(clamp_max, m.value)
	value = base_value + flat_add
	value *= 1.0 + percent_add
	value *= percent_multiply
	if override_values.size() > 0:
		value = override_values[-1]
	value = clamp(value, clamp_min, clamp_max)
	return value

