class_name CombatRuntime
extends RefCounted
## Instance-local combat authority. The simulation owner holds the sole attached
## runtime, delivers each returned receipts array once, and closes before disposal.
## Commands return COMMITTED, DUPLICATE, NO_CHANGE, REJECTED or ACCEPTED_FAILED. After a
## publication failure the owner receives the accepted prefix and must close.

## Internal mode of a single stat batch. Only WRITE may commit or revoke.
enum _StatMode { WRITE, VALIDATE, PROJECT }

const _Checkpoint = preload("combat_checkpoint.gd")

## Stable identity. The runtime checks exact issued handles for every mutation.
class Actor:
	var _id: String:
		set(value):
			if _id.is_empty():
				_id = value

	## Simulation-local actor ID for correlation with receipts.
	func id() -> String:
		return _id

## Opaque occurrence. Only its issuer can settle it. The producer retains it for retries.
class Hit:
	# The native object is already unavailable to get_instance_id during predelete.
	var _key := get_instance_id():
		set(_value):
			pass
	# Release the issuer's record when the producer drops the last handle reference.
	var _issuer: WeakRef:
		set(value):
			if _issuer == null:
				_issuer = value

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and _issuer != null:
			var runtime := _issuer.get_ref() as CombatRuntime
			if runtime != null:
				runtime._issued.erase(_key)

class HitRecord:
	var handle: WeakRef
	var activation: RefCounted
	var source: Actor
	var target: Actor
	var damage_type: String
	var params: Dictionary
	var id: String
	var result: Dictionary

class ActorRecord:
	var id: String
	var stats := StatBlock.new()
	var life := ActorLife.new()
	var lifetime: CombatContext
	var context: CombatContext

class Observer:
	var context: CombatContext
	var listener: Callable
	var types: Array[String] = []

	func _forward(event: DomainEvent) -> void:
		var runtime := context._runtime()
		if runtime == null:
			return
		if not listener.is_valid():
			_unsubscribe(runtime._events.get_ref() as EventBus)
			runtime._contexts[context].observers.erase(listener)
		elif runtime._live_context(context):
			listener.call(event)

	func _unsubscribe(events: EventBus) -> void:
		if events != null and not events.is_closed:
			for type in types:
				events.unsubscribe(type, _forward)

class ContextRecord:
	var world: CombatWorld.Record
	var scope: TaskScope
	var stream_id: String
	var stream: RandomNumberGenerator
	var activations: Dictionary = {}
	var observers: Dictionary[Callable, Observer] = {}

var _simulation: WeakRef
var _clock: WeakRef
var _events: WeakRef
var _pipeline: DamagePipeline
var _actors: Dictionary[Actor, ActorRecord] = {}
var _contexts: Dictionary[CombatContext, ContextRecord] = {}
# Only live, unrevoked handles have records. Object IDs are lookup keys, and the
# weak reference verifies the exact instance without retaining consumed handles.
var _issued: Dictionary[int, HitRecord] = {}
var _busy := false
var _faulted := false
var _closed := false
var _awaiting_tick := false


## Attach at an idle boundary. Invalid policy/types leave the simulation claim available.
static func attach(sim: Simulation, policy: Callable, types: PackedStringArray) -> CombatRuntime:
	if sim == null or not _valid_policy(policy, types):
		return null
	var runtime := CombatRuntime.new()
	return runtime if runtime._claim(sim, policy, types) else null


static func _valid_policy(policy: Callable, types: PackedStringArray) -> bool:
	if not policy.is_valid() or policy.get_argument_count() != 2 or types.is_empty():
		return false
	for type in types:
		if type.strip_edges().is_empty() or types.count(type) != 1:
			return false
	return true


func _claim(sim: Simulation, policy: Callable, types: PackedStringArray) -> bool:
	_pipeline = DamagePipeline.new(policy, types)
	if not sim.try_claim_runtime_domain(&"mkit.combat"):
		return false
	_simulation = weakref(sim)
	_clock = weakref(sim.clock)
	_events = weakref(sim.events)
	return true


## Capture the sole live context and its exact world between operations, possibly paused.
## Supply a bijection from stable nonblank String keys to all live activation tokens.
## Requires one pending world tick installed at opening with first delay equal to
## period, original stat scripts and no outstanding Hit (including retries and duplicates).
## Returns {ok: true, data} or {ok: false, reason}. Reasons in order are inactive,
## busy, unsupported, outstanding_hit, invalid_activations and invalid_value.
## The isolated data contains no handles. See [method validate_checkpoint] for v1.
## The owner must first collect all results and independently persist game state.
func export_checkpoint(world: CombatWorld, activations: Dictionary) -> Dictionary:
	return _Checkpoint.capture(self, world, activations)


## Check a checkpoint without a Simulation, callbacks or retained authorization.
## Returns {ok: true} or {ok: false, reason}. Missing or non-int version and invalid
## values give invalid_value. An int version other than 1 gives unsupported_version.
## v1 contains version, time_ms, seed, ids, streams, stream_id, damage_types, guarded,
## activation_keys, actors and world. Only String-key dictionaries, arrays, Strings,
## bools, null and safe ints are accepted. Convert JSON numbers with SaveData.read_int
## first. Times, seeds, stream states, priorities and world sequences are canonical
## int64 decimal strings. Finite floats are 16 lowercase hex digits, most significant
## first. Vector2 uses a pair of 8-digit component encodings. Rect2 pairs position
## and size. Keep the complete value, array order and original engine precision.
##
## ids and streams are complete IdSequence and RandomStreams values. The stream_id
## names the borrowed stream. Preserve damage_types order, guarded input gate flag
## and sorted unique activation_keys. Actor rows in increasing numeric ID order
## store actor_id, lifetime (runtime or context), bound, stats, modifiers, max_id,
## max_policy and hp. Each stat in declaration order stores stat_id, required,
## default_value, min_value, max_value, min_inclusive, max_inclusive, min_policy,
## max_policy, base and effective. Null represents an absent default or unbounded
## endpoint. Each modifier in StatBlock.modifiers_snapshot order stores source_id,
## stat_id, modifier_id, operation, priority, value, remaining_duration,
## restored_by_owner and ordered tags. Definitions, sources and HP are revalidated.
##
## World fields are opened_ms, period_ms, next_due_ms, bounds, obstacles (id and
## rect), attack_sequence, flight_sequence, members and flights. Each member in
## registration order stores actor_id, registered_ms, spawn, position, facing,
## faction, half_extents and hurt_radius. Active flights in sequence order store
## sequence, source_id, at_ms, origin, raw_direction, speed, travel_range, lifetime_ms,
## sorted unique factions, elapsed_ms, last_step_ms, position, remaining_range and
## remaining_lifetime_ms. Phase and path are measured through the last completed grid.
## Validation checks current consistency, not provenance, past contacts or game rules.
static func validate_checkpoint(data: Variant) -> Dictionary:
	return _Checkpoint.new().decode(data)


## Revalidate and silently claim a new combat domain. Use an exclusive, idle,
## unpaused Simulation at the saved time with matching seed, IDs and named streams,
## no tasks, driver or listeners and a live parent. Match the original damage type
## order, two-argument policy and optional one-argument input gate. Serialize access
## and keep arguments stable. No callback, allocation of business IDs, draw or replay.
## After value checks the failure reasons are invalid_owner, invalid_callbacks,
## state_mismatch, scope_failed and domain_unavailable. Failure leaves the owner intact.
## Success returns ok, runtime, context, world and independent handle dictionaries
## actors and members by actor_id, flights by int sequence and activations by key.
## Only reads and safe teardown are available until the exact saved tick is installed
## via [method CombatWorld.install_tick] at the original time. Then reconnect listeners,
## pauses and driving. On subsequent setup failure close and dispose this candidate.
## Claims are permanent. No default RNG, status ledger or game state is restored.
static func restore_checkpoint(sim: Simulation, parent: TaskScope, policy: Callable, types: PackedStringArray,
		admits_input: Callable, data: Variant) -> Dictionary:
	var candidate := _Checkpoint.new()
	var checked := candidate.decode(data)
	if not checked.ok:
		return checked
	return candidate.restore(sim, parent, policy, types, admits_input, data)


func _sim() -> Simulation:
	return _simulation.get_ref() as Simulation if _simulation != null else null


func _live() -> bool:
	var sim := _sim()
	return not _closed and not _faulted and sim != null and not sim.is_disposed and not (
		sim.clock.is_closed or sim.clock.is_faulted() or sim.clock.root_scope.is_closed or
		sim.random.is_closed or sim.events.is_closed or sim.ids.is_closed)


func _writable() -> bool:
	return not _awaiting_tick and _idle_for_write()


func _idle_for_write() -> bool:
	return not _busy and _live() and not _sim().events.is_publishing() and not _sim().clock.is_completing()


func _live_context(context: CombatContext) -> bool:
	var record := _contexts.get(context) as ContextRecord
	return record != null and _live() and not record.scope.is_closed and _sim().random.stream(record.stream_id) == record.stream


## Return true for this runtime's exact registered context while its runtime, simulation,
## child scope and original named stream are live. Null and foreign contexts return false.
## Works without actors, while paused and during publication, advance or its completion handoff.
## Has no side effects. Writes and retirement still check their own admission rules.
func is_context_live(context: CombatContext) -> bool:
	return _live_context(context)


## Create a context under an actual live scope of this simulation. Borrow a precreated stream.
func create_context(parent: TaskScope, stream_id: String) -> CombatContext:
	if not _writable() or not _sim().clock.owns_active_scope(parent):
		return null
	var stream := _sim().random.stream(stream_id)
	if stream == null:
		return null
	var record := ContextRecord.new()
	record.scope = parent.child()
	if record.scope == null:
		return null
	record.stream_id = stream_id
	record.stream = stream
	var context := CombatContext.new()
	context._owner = weakref(self)
	_contexts[context] = record
	return context


## Create an unbound actor with private copied stats and life. Pass null lifetime for
## runtime scope, or its only permitted context. Bind explicitly before issuing hits.
func create_actor(lifetime: CombatContext, definitions: Array[StatDefinition], bases: Dictionary, max_id: String,
		hp: float, max_policy: Variant, allow_dead: bool) -> Actor:
	if not _writable() or (lifetime != null and not _live_context(lifetime)):
		return null
	_busy = true
	var record := ActorRecord.new()
	var configured := record.stats.configure(definitions, bases)
	var actor: Actor
	if configured.status == StatBlock.Status.SUCCESS and record.life.configure(record.stats, max_id, hp, max_policy, allow_dead):
		if _live() and (lifetime == null or _live_context(lifetime)):
			var id := _sim().ids.next_id("actor")
			if not id.is_empty():
				actor = Actor.new()
				actor._id = id
				record.id = id
				record.lifetime = lifetime
				_actors[actor] = record
	_busy = false
	return actor


## Read copied effective stats and committed life, including inside fact callbacks.
func read_actor(actor: Actor) -> Dictionary:
	var record := _actors.get(actor) as ActorRecord
	if record == null:
		return {}
	return _actor_snapshot(record, record.stats.effective_snapshot(), record.life.current_hp())


# Each caller supplies an independent copy of the complete effective values.
func _actor_snapshot(record: ActorRecord, values: Dictionary, hp: float) -> Dictionary:
	return {"actor_id": record.id, "stats": values,
		"current_hp": hp, "max_hp": values[record.life._max_id], "dead": hp == 0.0}


## Bind unbound, live handles atomically. A duplicate or foreign entry rejects the batch.
func bind_actors(context: CombatContext, actors: Array) -> bool:
	if not _writable() or not _live_context(context) or actors.is_empty():
		return false
	var seen := {}
	for actor: Variant in actors:
		if not actor is Actor or not _actors.has(actor) or seen.has(actor):
			return false
		var record := _actors[actor]
		if record.context != null or (record.lifetime != null and record.lifetime != context):
			return false
		seen[actor] = true
	for actor: Actor in actors:
		_actors[actor].context = context
	return true


func _bound(context: CombatContext, actor: Actor) -> bool:
	return _actors.has(actor) and _actors[actor].context == context


# CombatWorld has already checked this context within the same synchronous call.
# Revisit the exact binding and committed life, without copying a stats snapshot.
func _bound_and_alive(context: CombatContext, actor: Actor) -> bool:
	return _bound(context, actor) and not _actors[actor].life.is_dead()


## Unbind one actor and revoke its spatial membership, pending hits and retry eligibility.
func unbind_actor(context: CombatContext, actor: Actor) -> bool:
	if not _writable() or not _live_context(context) or not _bound(context, actor):
		return false
	_busy = true
	_unbind(actor)
	_busy = false
	return true


func _unbind(actor: Actor) -> void:
	var record := _actors[actor]
	if record.context != null and _contexts.has(record.context):
		var world := _contexts[record.context].world
		if world != null and world.by_actor.has(actor):
			world._remove(world.by_actor[actor])
	for key: int in _issued.keys():
		var hit := _issued[key]
		if hit.source == actor or hit.target == actor:
			_issued.erase(key)
	record.context = null


## Retire an active identity permanently, releasing any binding.
func retire_actor(actor: Actor) -> bool:
	if not _writable() or not _actors.has(actor):
		return false
	var record := _actors[actor]
	if (record.context != null and not _live_context(record.context)) or (record.lifetime != null and not _live_context(record.lifetime)):
		return false
	_busy = true
	_unbind(actor)
	_actors.erase(actor)
	_busy = false
	return true


func _subscribe(context: CombatContext, event_type: String, listener: Callable) -> bool:
	if not _writable() or not _live_context(context) or event_type.is_empty():
		return false
	if not listener.is_valid() or listener.get_argument_count() != 1:
		return false
	var observers := _contexts[context].observers
	var observer := observers.get(listener) as Observer
	if observer == null:
		observer = Observer.new()
		# Reuse the same callback across precise and wildcard registrations so
		# EventBus delivers only once. Each context owns its own registration.
		observer.context = context
		observer.listener = listener
		observers[listener] = observer
	if not observer.types.has(event_type):
		_sim().events.subscribe(event_type, observer._forward)
		observer.types.append(event_type)
	return true


func _begin_activation(context: CombatContext) -> RefCounted:
	if not _writable() or not _live_context(context):
		return null
	var token := RefCounted.new()
	_contexts[context].activations[token] = true
	return token


func _end_activation(context: CombatContext, token: RefCounted) -> bool:
	if not _writable() or not _live_context(context) or not _contexts[context].activations.erase(token):
		return false
	for key: int in _issued.keys():
		if _issued[key].activation == token:
			_issued.erase(key)
	return true


func _issue(context: CombatContext, token: RefCounted, source: Actor, target: Actor, type: String, params: Dictionary) -> Hit:
	if not _writable() or not _live_context(context) or not _contexts[context].activations.has(token):
		return null
	if not _bound(context, source) or not _bound(context, target) or not _pipeline._damage_types.has(type):
		return null
	if _actors[source].life.is_dead() or _actors[target].life.is_dead():
		return null
	var copied: Variant = ValueSnapshot.copy_dictionary(params)
	if copied == null:
		return null
	var id := _sim().ids.next_id("hit")
	if id.is_empty():
		return null
	var hit := Hit.new()
	hit._issuer = weakref(self)
	var record := HitRecord.new()
	record.handle = weakref(hit)
	record.id = id
	record.activation = token
	record.source = source
	record.target = target
	record.damage_type = type
	record.params = copied
	_issued[hit.get_instance_id()] = record
	return hit


func _submit(context: CombatContext, hit: Hit) -> Dictionary:
	if not _writable() or not _live_context(context) or hit == null:
		return _reject("inactive_occurrence")
	var record := _issued.get(hit.get_instance_id()) as HitRecord
	if record == null or record.handle.get_ref() != hit:
		return _reject("unknown_occurrence")
	if not _contexts[context].activations.has(record.activation):
		return _reject("inactive_occurrence")
	if not _bound(context, record.source) or not _bound(context, record.target):
		return _reject("invalid_binding")
	if not record.result.is_empty():
		var duplicate := record.result.duplicate(true)
		duplicate.status = "DUPLICATE"
		return duplicate
	_busy = true
	var result := _settle(context, record)
	_revoke_dead_source(context, record.target)
	_busy = false
	return result


func _revoke_dead_source(context: CombatContext, actor: Actor) -> void:
	var world := _contexts[context].world
	if world != null and world._live() and world.by_actor.has(actor) and _actors[actor].life.is_dead():
		world._invalidate(world.by_actor[actor])


func _life_reading(life: ActorLife) -> Dictionary:
	return {"current_hp": life.current_hp(), "max_hp": life.max_hp()}


func _settle(context: CombatContext, hit: HitRecord) -> Dictionary:
	var source := _actors[hit.source]
	var target := _actors[hit.target]
	if target.life.is_dead() or source.life.is_dead():
		return _reject("dead_actor")
	var record := _contexts[context]
	var request := {"source_id": source.id, "target_id": target.id, "damage_type": hit.damage_type,
		"source_stats": source.stats.effective_snapshot(), "target_stats": target.stats.effective_snapshot(),
		"source_life": _life_reading(source.life), "target_life": _life_reading(target.life), "params": hit.params}
	var evaluation := _pipeline._stage(request, _sim().random, record.stream_id)
	if not evaluation.success:
		return _reject(evaluation.reason)
	if not _live_context(context):
		return _reject("inactive_context")
	var change := target.life.damage(evaluation.computed_amount)
	if not change.success:
		return _reject(change.reason)
	record.stream.state = evaluation.next_state
	var payload := {"hit_id": hit.id, "operation_id": hit.id, "damage_type": hit.damage_type,
		"critical": evaluation.critical, "computed_amount": change.computed, "actual_amount": change.actual,
		"before": change.before, "after": change.after, "max": change.max, "lethal": change.lethal,
		"dead": target.life.is_dead(), "entity_id": target.id, "killer_id": source.id if change.lethal else ""}
	var types := [CombatEvents.HIT_RESOLVED]
	if change.actual > 0:
		types.append(CombatEvents.DAMAGE_APPLIED)
	if change.lethal:
		types.append(CombatEvents.ENTITY_DIED)
	var result := _deliver(context, source.id, target.id, types, payload)
	hit.params.clear()
	hit.result = result.duplicate(true)
	hit.result.receipts = []
	return result


func _heal(context: CombatContext, source: Actor, target: Actor, amount: float) -> Dictionary:
	if not _writable() or not _live_context(context) or not _bound(context, source) or not _bound(context, target):
		return _reject("invalid_heal")
	var life := _actors[target].life
	var change := life._candidate(amount, true)
	if not change.success or _actors[source].life.is_dead():
		return _reject("invalid_heal")
	var id := _sim().ids.next_id("operation")
	if id.is_empty():
		return _reject("operation_id_exhausted")
	_busy = true
	life._hp = change.after
	var types := [CombatEvents.HEAL_RESOLVED]
	if change.actual > 0:
		types.append(CombatEvents.HEALTH_RESTORED)
	var payload := {"operation_id": id, "requested_amount": amount, "actual_amount": change.actual,
		"before": change.before, "after": change.after, "max": change.max, "dead": false}
	var result := _deliver(context, _actors[source].id, _actors[target].id, types, payload)
	_busy = false
	return result


func _stat_batch(context: CombatContext, actor: Actor, bases: Dictionary, sources: Dictionary,
		mode: _StatMode, condition: Dictionary) -> Dictionary:
	if not _writable() or not _live_context(context) or not _bound(context, actor):
		return _reject("invalid_actor")
	_busy = true
	var result := _resolve_stats(context, actor, bases, sources, mode, condition)
	# Ordinary writes also revoke on rejection or NO_CHANGE. Queries never revoke.
	if mode == _StatMode.WRITE and (condition.is_empty() or result.status in ["COMMITTED", "ACCEPTED_FAILED"]):
		_revoke_dead_source(context, actor)
	_busy = false
	return result


func _range_bounds(ranges: Variant) -> PackedFloat64Array:
	var bounds := PackedFloat64Array()
	if not ranges is Array:
		return bounds
	for pair: Variant in ranges:
		if not pair is Array or pair.size() != 2 or not pair[0] is float or not pair[1] is float:
			return PackedFloat64Array()
		if not is_finite(pair[0]) or not is_finite(pair[1]) or pair[0] > pair[1]:
			return PackedFloat64Array()
		bounds.append(pair[0])
		bounds.append(pair[1])
	return bounds


func _in_ranges(value: float, bounds: PackedFloat64Array) -> bool:
	for i in range(0, bounds.size(), 2):
		if bounds[i] <= value and value <= bounds[i + 1]:
			return true
	return false


func _resolve_stats(context: CombatContext, actor: Actor, bases: Dictionary, sources: Dictionary,
		mode: _StatMode, condition: Dictionary) -> Dictionary:
	var stats := _actors[actor].stats
	var stat_id: String
	var bounds := PackedFloat64Array()
	if not condition.is_empty():
		if not condition.stat_id is String or stats.query(condition.stat_id).status != StatBlock.Status.SUCCESS:
			return _reject("unknown_stat_id")
		stat_id = condition.stat_id
		bounds = _range_bounds(condition.ranges)
		if bounds.is_empty():
			return _reject("invalid_stat_ranges")
	if (mode != _StatMode.WRITE or not condition.is_empty()) and not stats._has_only_builtin_stat_scripts(sources):
		return _reject("unsupported_stat_script")
	var staged := {}
	var candidate := stats._prepare_batch(bases, sources, staged)
	if candidate.status == StatBlock.Status.REJECTED or not _live_context(context):
		return _reject(candidate.reason if not candidate.reason.is_empty() else "inactive_context")
	if not _bound(context, actor):
		return _reject("invalid_actor")
	if not bounds.is_empty():
		# NO_CHANGE has no staged data. A changed batch always stages every effective value.
		var value: float = (stats.query(stat_id).value if candidate.status == StatBlock.Status.NO_CHANGE
			else staged["values"][stat_id])
		if not _in_ranges(value, bounds):
			return _reject("effective_value_outside_ranges")
	var changed: bool = candidate.status == StatBlock.Status.SUCCESS
	if mode != _StatMode.WRITE or not changed:
		if changed and not _sim().ids._can_allocate("operation"):
			return _reject("operation_id_exhausted")
		var result := {"status": "ADMISSIBLE" if changed else "NO_CHANGE", "receipts": []}
		if mode == _StatMode.PROJECT:
			result.before = read_actor(actor)
			result.max_lower_clamped = staged.get("max_lower_clamped", false)
			if changed:
				var hp: float = candidate.life.after if candidate.has("life") else result.before.current_hp
				result.after = _actor_snapshot(_actors[actor], staged["values"].duplicate(), hp)
			else:
				result.after = result.before.duplicate(true)
		return result
	var id := _sim().ids.next_id("operation")
	if id.is_empty():
		return _reject("operation_id_exhausted")
	stats._commit_prepared(staged, candidate)
	if candidate.has("life"):
		var payload: Dictionary = candidate.life
		payload.operation_id = id
		payload.dead = _actors[actor].life.is_dead()
		return _deliver(context, _actors[actor].id, _actors[actor].id, [CombatEvents.HEALTH_CHANGED], payload)
	return {"status": "COMMITTED", "operation_id": id, "receipts": [], "changes": candidate.changes}


func _deliver(context: CombatContext, source_id: String, target_id: String, types: Array, payload: Dictionary) -> Dictionary:
	var result := payload.duplicate(true)
	result.status = "COMMITTED"
	result.receipts = []
	result.event_ids = []
	for type: String in types:
		var receipt := _sim().events.emit_event_with_receipt(type, source_id, target_id, payload)
		if not receipt.is_empty():
			result.receipts.append(receipt)
			result.event_ids.append(receipt.event_id)
		if receipt.is_empty() or not _live_context(context):
			_faulted = true
			result.status = "ACCEPTED_FAILED"
			result.reason = "publication_failed" if receipt.is_empty() else "owner_closed"
			break
	return result


static func _reject(reason: String) -> Dictionary:
	return {"status": "REJECTED", "reason": reason, "receipts": []}


func _safe_retirement() -> bool:
	var clock := _clock.get_ref() as SimulationClock if _clock != null else null
	var events := _events.get_ref() as EventBus if _events != null else null
	return not _busy and (events == null or not events.is_publishing()) and (
		clock == null or not clock.is_advancing() or clock.is_completing())


## At a safe boundary retire contexts beneath this live simulation scope in creation
## order. Leaves the parent and unrelated tasks active for their owner to cancel.
## After raw cancellation, retire affected contexts individually or close the runtime.
func retire_scope_contexts(parent: TaskScope) -> bool:
	if not _safe_retirement() or not _live() or not _sim().clock.owns_active_scope(parent):
		return false
	_busy = true
	var retiring: Array[CombatContext] = []
	for context: CombatContext in _contexts:
		if _sim().clock.owns_active_scope(_contexts[context].scope, parent):
			retiring.append(context)
	for context in retiring:
		_retire_context(context)
	_busy = false
	return true


## At a safe boundary revoke this context, retire its actors and unbind survivors.
func retire_context(context: CombatContext) -> bool:
	if not _safe_retirement() or not _contexts.has(context):
		return false
	_busy = true
	_retire_context(context)
	_busy = false
	return true


func _retire_context(context: CombatContext) -> void:
	var record := _contexts[context]
	if record.world != null:
		record.world._close()
	_contexts.erase(context)
	context._owner = null
	var events := _events.get_ref() as EventBus
	for observer: Observer in record.observers.values():
		observer._unsubscribe(events)
	record.observers.clear()
	record.activations.clear()
	for actor: Actor in _actors.keys():
		if _actors[actor].context == context:
			_unbind(actor)
		if _actors[actor].lifetime == context:
			_actors.erase(actor)
	record.stream = null
	if not record.scope.is_closed:
		record.scope.cancel()


## Irreversibly release owned combat state at a safe boundary. Leaves the domain claimed.
func close() -> bool:
	if _closed:
		return true
	if _simulation == null or not _safe_retirement():
		return false
	_closed = true
	_issued.clear()
	for context: CombatContext in _contexts.keys():
		_retire_context(context)
	_actors.clear()
	_pipeline = null
	_simulation = null
	_events = null
	_clock = null
	return true
