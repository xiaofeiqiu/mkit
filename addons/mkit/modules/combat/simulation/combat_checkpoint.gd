extends RefCounted
# A single-use private candidate. Validation builds detached combat records,
# without any Simulation, scopes, subscriptions or external callbacks.

const V = preload("checkpoint_values.gd")
const Stats = preload("checkpoint_stats.gd")
const World = preload("checkpoint_world.gd")

var _runtime := CombatRuntime.new()
var _context := CombatContext.new()
var _record := CombatRuntime.ContextRecord.new()
var _spatial := World.new()
var _actors := {}


static func _fail(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


static func _active_world(runtime: CombatRuntime, handle: CombatWorld) -> CombatWorld.Record:
	if not runtime._live() or handle == null:
		return null
	var clock := runtime._sim().clock
	for context in runtime._contexts:
		var record := runtime._contexts[context]
		var world := record.world
		if world == null or world.handle != handle:
			continue
		if (not runtime._live_context(context) or not clock.owns_active_scope(world.scope, record.scope)
				or handle._record() != world):
			return null
		for entry: CombatWorld.Entry in world.entries.values():
			if not clock.owns_active_scope(entry.scope, world.scope):
				return null
		return world
	return null


static func _supported(runtime: CombatRuntime, world: CombatWorld.Record) -> bool:
	var clock := world.clock
	if (runtime._contexts.size() != 1 or not world.checkpoint_phase or world.tick == null
			or not world.tick.is_pending() or not world.dispatch.is_valid() or world.dispatch.get_argument_count() != 0
			or clock.root_scope.pending_count() != 1
			or clock.next_due_ms() != World.next_due(world.opened_ms, clock.now_ms, world.period)
			or not CombatRuntime._valid_policy(runtime._pipeline._policy, runtime._pipeline._damage_types)
			or not _valid_gate(world.admits_input, not world.admits_input.is_null())):
		return false
	for actor: CombatRuntime.ActorRecord in runtime._actors.values():
		if not actor.stats._has_only_builtin_stat_scripts({}):
			return false
	return true


static func _valid_gate(gate: Callable, guarded: bool) -> bool:
	return (gate.is_valid() and gate.get_argument_count() == 1) if guarded else gate.is_null()


static func _paired(keys: Dictionary, active: Dictionary) -> bool:
	if keys.size() != active.size():
		return false
	var seen := {}
	for key: Variant in keys:
		if not key is String or key.strip_edges().is_empty():
			return false
		var token: Variant = keys[key]
		if not token is RefCounted or not active.has(token) or seen.has(token):
			return false
		seen[token] = true
	return true


static func capture(runtime: CombatRuntime, handle: CombatWorld, activations: Dictionary) -> Dictionary:
	var world := _active_world(runtime, handle)
	if world == null:
		return _fail("inactive")
	var sim := runtime._sim()
	if (runtime._busy or sim.clock.is_advancing() or sim.events.is_publishing() or world.dispatching
			or world.draining or not world.events.is_empty() or not world.invalidations.is_empty() or world.cursor != null):
		return _fail("busy")
	if not _supported(runtime, world):
		return _fail("unsupported")
	if not runtime._issued.is_empty():
		return _fail("outstanding_hit")
	var record := runtime._contexts[world.context]
	if not _paired(activations, record.activations):
		return _fail("invalid_activations")
	var keys := activations.keys()
	keys.sort()
	var actors := []
	for actor: CombatRuntime.ActorRecord in runtime._actors.values():
		actors.append(Stats.capture(actor))
	var data := {"version": 1, "time_ms": str(sim.clock.now_ms), "seed": str(sim.random.seed_value),
		"ids": sim.ids.to_save_data(), "streams": sim.random.to_save_data(), "stream_id": record.stream_id,
		"damage_types": Array(runtime._pipeline._damage_types), "guarded": not world.admits_input.is_null(),
		"activation_keys": keys, "actors": actors, "world": World.capture(world)}
	var result := CombatRuntime.validate_checkpoint(data)
	if result.ok:
		result.data = data
	return result


static func _witnesses(data: Dictionary) -> bool:
	if (V.decimal(data.seed) == null or not data.ids is Dictionary or not data.streams is Dictionary
			or not data.stream_id is String or data.stream_id.is_empty()):
		return false
	for prefix: Variant in data.ids:
		if (not prefix is String or prefix.strip_edges().is_empty() or not data.ids[prefix] is int
				or SaveData.read_int(data.ids[prefix], 0) == null):
			return false
	for id: Variant in data.streams:
		var stream: Variant = data.streams[id]
		if (not id is String or id.is_empty() or not V.row(stream, ["seed", "state"])
				or V.decimal(stream.seed) == null or V.decimal(stream.state) == null):
			return false
	return data.streams.has(data.stream_id)


func _decode_actors(rows: Array, high_water: int) -> bool:
	var previous := 0
	for row: Variant in rows:
		var record := Stats.decode(row, _context)
		if record == null:
			return false
		var ordinal := V.natural(record.id.trim_prefix("actor_"))
		if ordinal <= previous or ordinal > high_water or record.id != "actor_%d" % ordinal:
			return false
		var actor := CombatRuntime.Actor.new()
		actor._id = record.id
		_runtime._actors[actor] = record
		_actors[record.id] = actor
		previous = ordinal
	return true


func decode(data: Variant) -> Dictionary:
	if not data is Dictionary or not data.get("version") is int:
		return _fail("invalid_value")
	if data.version != 1:
		return _fail("unsupported_version")
	if not V.row(data, ["version", "time_ms", "seed", "ids", "streams", "stream_id", "damage_types",
			"guarded", "activation_keys", "actors", "world"]):
		return _fail("invalid_value")
	var now := V.natural(data.time_ms)
	if (now < 0 or not _witnesses(data) or not V.names(data.damage_types, false) or data.damage_types.is_empty()
			or not data.guarded is bool or not V.names(data.activation_keys) or not data.actors is Array
			or not _decode_actors(data.actors, data.ids.get("actor", 0))
			or not _spatial.decode(data.world, now, _runtime, _actors, _context)):
		return _fail("invalid_value")
	return {"ok": true}


static func _valid_owner(sim: Simulation, parent: TaskScope) -> bool:
	if (sim == null or sim.get_script() != Simulation or parent == null or parent.get_script() != TaskScope
			or sim.is_disposed or sim.clock.is_closed or sim.clock.is_faulted() or sim.clock.is_advancing()
			or sim.clock.is_paused() or sim.events.is_closed or sim.events.is_publishing()
			or sim.ids.is_closed or sim.random.is_closed):
		return false
	return sim.clock.owns_active_scope(parent) and sim.clock.root_scope.pending_count() == 0


func _bind_scopes(parent: TaskScope) -> bool:
	_record.scope = parent.child()
	if _record.scope == null:
		return false
	var world := _spatial.record
	world.scope = _record.scope.child()
	if world.scope == null:
		return false
	for entry: CombatWorld.Entry in world.entries.values():
		entry.scope = world.scope.child()
		if entry.scope == null:
			return false
	return true


func restore(sim: Simulation, parent: TaskScope, policy: Callable, types: PackedStringArray,
		gate: Callable, data: Dictionary) -> Dictionary:
	if not _valid_owner(sim, parent):
		return _fail("invalid_owner")
	if (not CombatRuntime._valid_policy(policy, types) or types != PackedStringArray(data.damage_types)
			or not _valid_gate(gate, data.guarded)):
		return _fail("invalid_callbacks")
	if (sim.clock.now_ms != _spatial.record.restored_at or str(sim.random.seed_value) != data.seed
			or sim.ids.to_save_data() != data.ids or sim.random.to_save_data() != data.streams):
		return _fail("state_mismatch")
	if not _bind_scopes(parent):
		if _record.scope != null:
			_record.scope.cancel()
		return _fail("scope_failed")

	_context._owner = weakref(_runtime)
	_record.stream_id = data.stream_id
	_record.stream = sim.random.stream(data.stream_id)
	var tokens := {}
	for key: String in data.activation_keys:
		var token := RefCounted.new()
		_record.activations[token] = true
		tokens[key] = token
	var world := _spatial.record
	world.handle = CombatWorld.new()
	world.handle._owner = weakref(world)
	world.clock = sim.clock
	world.admits_input = gate
	_record.world = world
	_runtime._contexts[_context] = _record
	_runtime._awaiting_tick = true

	# No fallible step after the permanent claim. On rejection the scopes
	# below this candidate are the only externally reachable allocations.
	if not _runtime._claim(sim, policy, types):
		_record.scope.cancel()
		return _fail("domain_unavailable")
	return {"ok": true, "runtime": _runtime, "context": _context, "world": world.handle, "actors": _actors,
		"members": _spatial.members, "flights": _spatial.flights, "activations": tokens}
