class_name ActorLife
extends RefCounted
## Node-independent current HP for one configured StatBlock. The block owns the
## effective maximum. A bound life participates in every batch on that block.

## On maximum growth, retain current HP or add the increase to living actors.
enum MaxPolicy { KEEP_CURRENT, ADD_MAX_INCREASE }

var _stats: StatBlock
var _max_id: String
var _policy: int
var _hp: float


## Bind once to a declared positive finite maximum. Supply a MaxPolicy and explicitly
## permit or forbid zero starting HP. Rejection leaves both objects available for retry.
func configure(stats: StatBlock, max_id: String, hp: float, policy: Variant, allow_dead: bool) -> bool:
	if _stats != null or stats == null or not policy is int or policy not in MaxPolicy.values():
		return false
	var reading := stats.query(max_id)
	if reading.status != StatBlock.Status.SUCCESS or not _valid_hp(hp, reading.value):
		return false
	if (hp == 0.0 and not allow_dead) or (stats._life != null and stats._life.get_ref() != null):
		return false
	_stats = stats
	_max_id = max_id
	_policy = policy
	_hp = hp
	stats._life = weakref(self)
	return true


## Read current HP, or NAN before configuration.
func current_hp() -> float:
	return _hp if _stats != null else NAN


## Query the effective maximum directly from the bound attribute.
func max_hp() -> float:
	return _stats.query(_max_id).value if _stats != null else NAN


## Death is committed by the same write that reduces HP to exactly zero.
func is_dead() -> bool:
	return _stats != null and _hp == 0.0


## Commit finite nonnegative computed damage. Success includes before, after, max,
## computed, actual (before minus after) and lethal. Dead actors reject ordinary hits.
func damage(computed: float) -> Dictionary:
	return _change(computed, false)


## Commit finite nonnegative requested healing. Success includes before, after, max,
## requested, actual (after minus before) and lethal=false, including full-health heals.
func heal(requested: float) -> Dictionary:
	return _change(requested, true)


func _change(amount: float, healing: bool) -> Dictionary:
	var result := _candidate(amount, healing)
	if result.success:
		_hp = result.after
	return result


func _candidate(amount: float, healing: bool) -> Dictionary:
	var maximum := max_hp()
	if not _valid_hp(_hp, maximum) or is_dead() or not is_finite(amount) or amount < 0.0:
		return {"success": false, "reason": "invalid_life_or_amount"}
	var before := _hp
	var after: float
	if healing:
		after = maximum if amount >= maximum - before else minf(maximum, before + amount)
	else:
		after = 0.0 if amount >= before else before - amount
	var actual := after - before if healing else before - after
	if not _valid_hp(after, maximum) or not is_finite(actual) or actual < 0.0:
		return {"success": false, "reason": "invalid_candidate"}
	var result := {"success": true, "before": before, "after": after, "max": maximum,
		"actual": actual, "lethal": after == 0.0}
	result["requested" if healing else "computed"] = amount
	return result


func _max_candidate(old_max: float, new_max: float) -> Dictionary:
	if not _valid_hp(_hp, old_max) or not is_finite(new_max) or new_max <= 0.0:
		return {}
	var after := minf(_hp, new_max)
	if not is_dead() and new_max > old_max and _policy == MaxPolicy.ADD_MAX_INCREASE:
		var delta := new_max - old_max
		after = new_max if delta >= new_max - _hp else minf(new_max, _hp + delta)
	if not _valid_hp(after, new_max) or (new_max > old_max and after < _hp):
		return {}
	return {"before": _hp, "after": after, "old_max": old_max, "new_max": new_max,
		"actual": after - _hp, "reason": "max_changed"}


static func _valid_hp(hp: float, maximum: float) -> bool:
	return is_finite(maximum) and maximum > 0.0 and is_finite(hp) and hp >= 0.0 and hp <= maximum
