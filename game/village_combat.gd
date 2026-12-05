extends CombatService
## Village RPG's existing damage rules, selected by the demo composition.

const STREAM_ID := "village_damage"
var _owned_random := RandomService.new()


func _init() -> void:
	super(DamagePipeline.new(_calculate, ["physical", "magical"]), _owned_random, STREAM_ID)
	_owned_random.create_stream(STREAM_ID, _owned_random.seed_value)


func _on_services_shutdown() -> void:
	_owned_random.close()


static func _calculate(hit: Dictionary, draw: Callable) -> Dictionary:
	var params: Dictionary = hit.params
	var source: Dictionary = hit.source_stats
	var target: Dictionary = hit.target_stats
	if params.can_evade and _roll(target.get("evade_chance", 0.0), draw):
		return {"success": true, "computed_amount": 0.0, "critical": false, "trace": {"evaded": true}}

	var after_attack: float = params.base_amount + source.get("attack_power", 0.0)
	var after_multiplier: float = after_attack * source.get("damage_multiplier", 1.0)
	var critical: bool = params.can_crit and _roll(source.get("crit_chance", 0.0), draw)
	var after_crit: float = after_multiplier * (source.get("crit_damage", 1.5) if critical else 1.0)
	var after_defense: float = after_crit - target.get("defense", 0.0)
	if not is_finite(after_attack) or not is_finite(after_multiplier) or not is_finite(after_crit) or not is_finite(after_defense):
		return {"success": false, "reason": "damage_overflow"}
	var amount := maxf(0.0, after_defense)
	return {
		"success": true,
		"computed_amount": amount,
		"critical": critical,
		"trace": {
			"base": params.base_amount,
			"after_attack_power": after_attack,
			"after_damage_multiplier": after_multiplier,
			"after_crit": after_crit,
			"after_defense": amount,
			"final": amount,
		},
	}


static func _roll(probability: float, draw: Callable) -> bool:
	if probability <= 0.0 or probability >= 1.0:
		return probability >= 1.0
	return draw.call() < probability
