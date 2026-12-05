extends CombatService
## Whispering Forest's base_amount is the complete outgoing hit, with its own defense curve.

const STREAM_ID := "forest_damage"
var _owned_random := RandomService.new()


func _init() -> void:
	super(DamagePipeline.new(_calculate, ["physical"]), _owned_random, STREAM_ID)
	_owned_random.create_stream(STREAM_ID, _owned_random.seed_value)


func _on_services_shutdown() -> void:
	_owned_random.close()


static func _calculate(hit: Dictionary, draw: Callable) -> Dictionary:
	var params: Dictionary = hit.params
	var source: Dictionary = hit.source_stats
	var defense := maxf(0.0, hit.target_stats.get("defense", 0.0))
	var amount := maxf(0.0, params.base_amount)
	var probability: float = source.get("crit_chance", 0.05)
	var critical: bool = params.can_crit and (probability >= 1.0 or (probability > 0.0 and draw.call() < probability))
	if critical:
		amount *= source.get("crit_damage", 1.5)
	var numerator := amount * 100.0
	var denominator := 100.0 + defense
	if not is_finite(amount) or not is_finite(numerator) or not is_finite(denominator):
		return {"success": false, "reason": "damage_overflow"}
	var final := maxf(1.0, roundf(numerator / denominator))
	return {
		"success": true,
		"computed_amount": final,
		"critical": critical,
		"trace": {"outgoing": params.base_amount, "defense": defense, "final": final},
	}
