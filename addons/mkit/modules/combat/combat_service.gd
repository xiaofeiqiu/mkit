class_name CombatService
extends RefCounted
## Adapts scene combat requests to the configured DamagePipeline.
## The game composition supplies its calculation policy and named random stream.

## ServiceRegistry key for the combat module.
const SERVICE_ID: String = "combat"

var _pipeline: DamagePipeline
var _random: RandomStreams
var _stream_id: String
var _resolving := false


## Bind the scene calculation to a pipeline and an existing named stream.
## An unconfigured service rejects resolve calls.
func _init(pipeline: DamagePipeline = null, random: RandomStreams = null, stream_id: String = "") -> void:
	_pipeline = pipeline
	_random = random
	_stream_id = stream_id


## Snapshot scene stats and life, then resolve through the injected policy.
## Policies for this adapter may report evasion using the boolean trace key "evaded".
## Existing on-hit status rolls use the same explicitly configured stream after a successful
## non-evaded calculation. Pass the original, unmodified result to the target's HealthComponent
## to apply damage and publish scene events.
func resolve(request: DamageRequest) -> DamageResult:
	var result := DamageResult.new()
	if _resolving:
		return _reject(result, "evaluation_in_progress")
	if request == null or not is_instance_valid(request.source) or not is_instance_valid(request.target):
		return _reject(result, "missing_source_or_target")
	if _pipeline == null:
		return _reject(result, "missing_policy")

	result.source = request.source
	result.target = request.target
	result.base_amount = request.base_amount
	result.damage_type = request.damage_type
	result.element_type = request.element_type

	var source_stats := _stats(request.source)
	var target_stats := _stats(request.target)
	if source_stats.status != StatBlock.Status.SUCCESS or target_stats.status != StatBlock.Status.SUCCESS:
		return _reject(result, "invalid_attributes")
	var statuses: Variant = _status_candidates(request.on_hit_statuses)
	if statuses == null:
		return _reject(result, "invalid_on_hit_status")

	var hit := {
		"source_id": str(request.source.get_instance_id()),
		"target_id": str(request.target.get_instance_id()),
		"damage_type": request.damage_type,
		"source_stats": source_stats["values"],
		"target_stats": target_stats["values"],
		"source_life": _life(request.source),
		"target_life": _life(request.target),
		"params": {
			"base_amount": request.base_amount,
			"element_type": request.element_type,
			"can_crit": request.can_crit,
			"can_evade": request.can_evade,
			"tags": request.tags,
			"payload": request.payload,
		},
	}
	_resolving = true
	var computed := _pipeline.evaluate(hit, _random, _stream_id)
	_resolving = false
	if not computed.success:
		return _reject(result, computed.reason)
	result.success = true
	result.final_amount = computed.computed_amount
	result.was_critical = computed.critical
	result.trace = computed.trace
	result.was_evaded = is_same(result.trace.get("evaded"), true)
	if not result.was_evaded and not statuses.is_empty():
		_resolve_statuses(statuses, result, _random.stream(_stream_id))
	result._record_scene_acceptance()
	return result


func _status_candidates(entries: Array[Dictionary]) -> Variant:
	var statuses: Array[Dictionary] = []
	for entry in entries:
		var id: Variant = entry.get("status_id", "")
		var chance: Variant = entry.get("chance", 1.0)
		var stacks: Variant = entry.get("stacks", 1)
		var duration: Variant = entry.get("duration", -1.0)
		if not id is String or not stacks is int:
			return null
		if not (chance is float or chance is int) or not is_finite(float(chance)):
			return null
		if not (duration is float or duration is int) or not is_finite(float(duration)):
			return null
		if not id.is_empty():
			statuses.append({"status_id": id, "chance": float(chance), "stacks": maxi(1, stacks), "duration": float(duration)})
	return statuses


func _resolve_statuses(statuses: Array[Dictionary], result: DamageResult, stream: RandomNumberGenerator) -> void:
	for status in statuses:
		if not stream.randf() < status.chance:
			continue
		result.applied_status_effects.append(status.status_id)
		result.status_applications.append({
			"status_id": status.status_id,
			"stacks": status.stacks,
			"duration": status.duration,
		})
	result.trace["applied_status_effects"] = result.applied_status_effects.duplicate()


func _stats(entity: Node) -> Dictionary:
	var stats := EntityContract.get_component(entity, "StatsComponent") as StatsComponent
	if stats == null:
		return {"status": StatBlock.Status.SUCCESS, "values": {}}
	return stats.effective_snapshot()


func _life(entity: Node) -> Dictionary:
	var health := EntityContract.get_component(entity, "HealthComponent") as HealthComponent
	if health == null:
		return {}
	return {"current_hp": health.current_hp, "max_hp": health.get_max_hp()}


func _reject(result: DamageResult, reason: String) -> DamageResult:
	result.reason = reason
	result.trace["failure"] = reason
	return result
