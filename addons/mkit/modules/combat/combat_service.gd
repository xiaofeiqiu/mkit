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

# The callables share a lexical ledger. Callers can ask the service to resolve
# a request or apply an issued result, but cannot access or replace the ledger.
static var _scene_results := _make_scene_result_operations():
	get:
		return _scene_results
	set(_replacement):
		pass


static func _make_scene_result_operations() -> Dictionary:
	var issued: Dictionary[int, Dictionary] = {}
	var operations := {
		"resolve": func(service: CombatService, request: DamageRequest) -> DamageResult:
			return _calculate_scene(service, request, issued),
		"apply": func(result: DamageResult, health: HealthComponent) -> void:
			var id := result.get_instance_id()
			if not issued.has(id):
				return
			if not is_instance_valid(result.source):
				return
			if not EntityContract.is_live_node(result.target) or not EntityContract.is_live_node(health):
				return
			if EntityContract.get_component(result.target, "HealthComponent") != health:
				return
			var snapshot := issued[id]
			if _scene_health_binding(result.target, health) != snapshot["binding"]:
				return
			var values: Dictionary = snapshot["values"]
			if not ValueSnapshot._matches_dictionary(_scene_values(result), values):
				return
			var applied := health._life.damage(result.final_amount)
			if not applied.success:
				return
			# A nested application borrows the same issued object. Keep the outer
			# outcome on this call stack until synchronous delivery resumes.
			var nested: bool = snapshot.notifying
			var previous_actual := result.actual_amount
			var previous_lethal := result.was_lethal
			snapshot.notifying = true
			_set_scene_outcome(result, values, applied.actual, applied.lethal)
			health._notify_damage(result, applied)
			snapshot.notifying = nested
			if nested:
				_set_scene_outcome(result, values, previous_actual, previous_lethal),
		"forget": func(id: int) -> void:
			issued.erase(id),
	}
	operations.make_read_only()
	return operations


static func _set_scene_outcome(result: DamageResult, values: Dictionary, actual: float, lethal: bool) -> void:
	result.actual_amount = actual
	result.was_lethal = lethal
	values["actual_amount"] = actual
	values["lethal"] = lethal


static func _scene_health_binding(target: Node, health: HealthComponent) -> Dictionary:
	var entity := EntityContract.resolve_entity_root(target)
	return {
		"health_id": health.get_instance_id(),
		"entity_id": entity.get_instance_id(),
		"owner_id": health.owner.get_instance_id() if health.owner != null else 0,
	}


static func _scene_values(result: DamageResult) -> Dictionary:
	var values := DamageResult._debug_values(result)
	values["source"] = result.source.get_instance_id()
	values["target"] = result.target.get_instance_id()
	values["status_applications"] = result.status_applications
	return values


static func _apply_scene_result(result: DamageResult, health: HealthComponent) -> void:
	_scene_results["apply"].call(result, health)


static func _forget_scene_result(id: int) -> void:
	_scene_results["forget"].call(id)


## Bind the scene calculation to a pipeline and an existing named stream.
## An unconfigured service rejects resolve calls.
func _init(pipeline: DamagePipeline = null, random: RandomStreams = null, stream_id: String = "") -> void:
	_pipeline = pipeline
	_random = random
	_stream_id = stream_id


## Snapshot scene stats and life, then resolve through the injected policy.
## A target or attached target HealthComponent outside the scene tree or queued for
## deletion (including an ancestor queued for deletion) is rejected before any rolls.
## Policies for this adapter may report evasion using the boolean trace key "evaded".
## Existing on-hit status rolls use the same explicitly configured stream after a successful
## non-evaded calculation. Only the live HealthComponent used for the target's life snapshot
## can apply the original, unmodified result, while its entity and scene owner still match.
func resolve(request: DamageRequest) -> DamageResult:
	return _scene_results["resolve"].call(self, request)


static func _calculate_scene(
	service: CombatService, request: DamageRequest, issued: Dictionary[int, Dictionary]
) -> DamageResult:
	var result := DamageResult.new()
	if service._resolving:
		return _reject(result, "evaluation_in_progress")
	if request == null or not is_instance_valid(request.source) or not is_instance_valid(request.target):
		return _reject(result, "missing_source_or_target")
	if not EntityContract.is_live_node(request.target):
		return _reject(result, "target_not_live")
	if service._pipeline == null:
		return _reject(result, "missing_policy")

	var target_health := EntityContract.get_component(request.target, "HealthComponent") as HealthComponent
	if target_health != null and not EntityContract.is_live_node(target_health):
		return _reject(result, "target_health_not_live")
	if target_health != null and target_health.dead:
		return _reject(result, "target_dead")
	var target_binding := _scene_health_binding(request.target, target_health) if target_health != null else {}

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

	var source_health := EntityContract.get_component(request.source, "HealthComponent") as HealthComponent
	var hit := {
		"source_id": str(request.source.get_instance_id()),
		"target_id": str(request.target.get_instance_id()),
		"damage_type": request.damage_type,
		"source_stats": source_stats["values"],
		"target_stats": target_stats["values"],
		"source_life": _life(source_health),
		"target_life": _life(target_health),
		"params": {
			"base_amount": request.base_amount,
			"element_type": request.element_type,
			"can_crit": request.can_crit,
			"can_evade": request.can_evade,
			"tags": request.tags,
			"payload": request.payload,
		},
	}
	service._resolving = true
	var computed := service._pipeline.evaluate(hit, service._random, service._stream_id)
	service._resolving = false
	if not computed.success:
		return _reject(result, computed.reason)
	result.success = true
	result.final_amount = computed.computed_amount
	result.was_critical = computed.critical
	result.trace = computed.trace
	result.was_evaded = is_same(result.trace.get("evaded"), true)
	if not result.was_evaded and not statuses.is_empty():
		_resolve_statuses(statuses, result, service._random.stream(service._stream_id))
	if not result.was_evaded and not target_binding.is_empty():
		issued[result.get_instance_id()] = {
			"binding": target_binding,
			"notifying": false,
			"values": ValueSnapshot.copy_dictionary(_scene_values(result)),
		}
	return result


static func _status_candidates(entries: Array[Dictionary]) -> Variant:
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


static func _resolve_statuses(statuses: Array[Dictionary], result: DamageResult, stream: RandomNumberGenerator) -> void:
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


static func _stats(entity: Node) -> Dictionary:
	var stats := EntityContract.get_component(entity, "StatsComponent") as StatsComponent
	if stats == null:
		return {"status": StatBlock.Status.SUCCESS, "values": {}}
	return stats.effective_snapshot()


static func _life(health: HealthComponent) -> Dictionary:
	if health == null:
		return {}
	return {"current_hp": health.current_hp, "max_hp": health.get_max_hp()}


static func _reject(result: DamageResult, reason: String) -> DamageResult:
	result.reason = reason
	result.trace["failure"] = reason
	return result
