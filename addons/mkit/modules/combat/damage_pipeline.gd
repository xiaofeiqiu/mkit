class_name DamagePipeline
extends RefCounted
## Node-independent damage calculation with an explicit policy and named random stream.
## The configured synchronous policy receives a deep read-only request snapshot and a
## zero-argument randf Callable. It may consume that sampler only during this invocation.
## Policies are trusted game code and must not access external state or use other random sources.

var _policy: Callable
var _damage_types: PackedStringArray
var _evaluating := false


## Bind one policy and the exact set of admitted nonempty damage type IDs.
## The policy returns {success: true, computed_amount: float, critical: bool, trace?: Dictionary}
## or {success: false, reason: String}. A missing or malformed policy is rejected on evaluation.
func _init(policy: Callable = Callable(), damage_types: PackedStringArray = PackedStringArray()) -> void:
	_policy = policy
	_damage_types = damage_types.duplicate()


## Request fields are nonempty source_id, target_id and damage_type strings, source_stats
## and target_stats dictionaries of finite numbers, source_life and target_life dictionaries,
## and a params dictionary of finite value data. A life reading is {current_hp, max_hp}
## or an empty dictionary if that participant has no life reading. Policies decide which
## readings and parameters they require.
## A successful standalone calculation commits only the named RNG cursor. Rejections leave
## the cursor unchanged. No operation here writes HP, allocates IDs or publishes events.
func evaluate(request: Dictionary, random: RandomStreams, stream_id: String) -> Dictionary:
	var result := _stage(request, random, stream_id)
	if result.success:
		random.stream(stream_id).state = result.next_state
		result.erase("next_state")
	return result


func _stage(request: Dictionary, random: RandomStreams, stream_id: String) -> Dictionary:
	if _evaluating:
		return _reject("evaluation_in_progress")
	if not _policy.is_valid():
		return _reject("missing_policy")
	if _policy.get_argument_count() != 2:
		return _reject("invalid_policy")
	if not _valid_request(request):
		return _reject("invalid_request")
	if not _damage_types.has(request.damage_type):
		return _reject("unknown_damage_type")
	var snapshot: Variant = ValueSnapshot.copy_dictionary(request, true)
	if snapshot == null:
		return _reject("invalid_request")
	if random == null or random.is_closed or stream_id.is_empty():
		return _reject("missing_stream")
	var authoritative := random.stream(stream_id)
	if authoritative == null:
		return _reject("missing_stream")

	var seed := authoritative.seed
	var state := authoritative.state
	var sampler := OperationSampler.new(seed, state)
	_evaluating = true
	var draw := func() -> float: return sampler._draw()
	var raw: Variant = _policy.call(snapshot, draw)
	var next_state := sampler._finish()
	_evaluating = false
	var result := _validate_output(raw)
	if not result.success:
		return result
	if random.is_closed or random.stream(stream_id) != authoritative or authoritative.seed != seed or authoritative.state != state:
		return _reject("stream_changed")
	result.next_state = next_state
	return result


func _valid_request(request: Dictionary) -> bool:
	for key: String in ["source_id", "target_id", "damage_type"]:
		var id: Variant = request.get(key)
		if not id is String or id.is_empty():
			return false
	for key: String in ["source_stats", "target_stats"]:
		var stats: Variant = request.get(key)
		if not stats is Dictionary:
			return false
		for id: Variant in stats:
			if not id is String or id.is_empty() or not _finite_number(stats[id]):
				return false
	for key: String in ["source_life", "target_life"]:
		var life: Variant = request.get(key)
		if not life is Dictionary:
			return false
		if not life.is_empty():
			var current: Variant = life.get("current_hp")
			var maximum: Variant = life.get("max_hp")
			if life.size() != 2 or not _finite_number(current) or not _finite_number(maximum):
				return false
			if current < 0 or maximum <= 0 or current > maximum:
				return false
	return request.get("params") is Dictionary


func _validate_output(raw: Variant) -> Dictionary:
	if not raw is Dictionary or not raw.get("success") is bool:
		return _reject("invalid_policy_output")
	if not raw.success:
		var reason: Variant = raw.get("reason")
		return _reject(reason if reason is String and not reason.is_empty() else "policy_rejected")
	var amount: Variant = raw.get("computed_amount")
	var critical: Variant = raw.get("critical")
	var trace: Variant = raw.get("trace", {})
	if not _finite_number(amount) or amount < 0 or not critical is bool or not trace is Dictionary:
		return _reject("invalid_policy_output")
	var copied: Variant = ValueSnapshot.copy_dictionary(trace)
	if copied == null:
		return _reject("invalid_policy_trace")
	return {"success": true, "computed_amount": float(amount), "critical": critical, "trace": copied}


func _finite_number(value: Variant) -> bool:
	return (value is float or value is int) and is_finite(float(value))


func _reject(reason: String) -> Dictionary:
	return {"success": false, "reason": reason}


## Internal candidate RNG cursor. Policy code receives only the draw Callable.
class OperationSampler:
	var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

	func _init(seed: int, state: int) -> void:
		_rng.seed = seed
		_rng.state = state

	func _draw() -> float:
		return _rng.randf() if _rng != null else NAN

	func _finish() -> int:
		var state := _rng.state
		_rng = null
		return state
