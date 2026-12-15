class_name CombatContext
extends RefCounted
## Owner-facing capability for one runtime child scope and named stream.
## Only contexts issued by CombatRuntime.create_context admit operations.

var _owner: WeakRef


func _runtime() -> CombatRuntime:
	return _owner.get_ref() as CombatRuntime if _owner != null else null


## Read an independent snapshot of this context’s bound actor, including during publication.
func read_actor(actor: CombatRuntime.Actor) -> Dictionary:
	var runtime := _runtime()
	if runtime == null or not runtime._live_context(self) or not runtime._bound(self, actor):
		return {}
	return runtime.read_actor(actor)


## Listen on the simulation bus until this context retires. Accepts the EventBus
## event type or wildcard and a single-event listener. The next matching event removes
## all of this context’s registrations for a freed listener. A closed scope stops delivery
## immediately, including before the owner completes exceptional cleanup.
func subscribe(event_type: String, listener: Callable) -> bool:
	var runtime := _runtime()
	return runtime != null and runtime._subscribe(self, event_type, listener)


## Start an occurrence producer lifetime. Retiring it invalidates its hits and retries.
func begin_activation() -> RefCounted:
	var runtime := _runtime()
	return runtime._begin_activation(self) if runtime != null else null


## Revoke the exact activation and discard its pending hits.
func end_activation(activation: RefCounted) -> bool:
	var runtime := _runtime()
	return runtime != null and runtime._end_activation(self, activation)


## Issue once per real occurrence for two living, bound actors. Params are copied.
func issue_hit(activation: RefCounted, source: CombatRuntime.Actor, target: CombatRuntime.Actor, damage_type: String, params: Dictionary) -> CombatRuntime.Hit:
	var runtime := _runtime()
	return runtime._issue(self, activation, source, target, damage_type, params) if runtime != null else null


## Consume a hit or return its historical result with an empty new receipt prefix.
func submit(hit: CombatRuntime.Hit) -> Dictionary:
	var runtime := _runtime()
	return runtime._submit(self, hit) if runtime != null else CombatRuntime._reject("inactive_context")


## Commit explicit nonnegative healing and deliver heal_resolved then any health_restored.
func heal(source: CombatRuntime.Actor, target: CombatRuntime.Actor, amount: float) -> Dictionary:
	var runtime := _runtime()
	return runtime._heal(self, source, target, amount) if runtime != null else CombatRuntime._reject("inactive_context")


## Atomically change bases and replace complete modifier sources on a bound actor.
## A maximum change publishes health_changed after the attributes and HP commit.
## StatBlock rejection (including multiply_underflow) returns REJECTED with the
## original reason and empty receipts before allocating an operation ID or publishing.
func apply_stats(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary) -> Dictionary:
	var runtime := _runtime()
	return runtime._apply_stats(self, actor, bases, sources) if runtime != null else CombatRuntime._reject("inactive_context")


## Apply the same batch as [method apply_stats] only if one final effective value
## lies in at least one closed range. This condition applies to this call alone.
## Pass a declared String stat_id and a nonempty Array of two-element Arrays of
## finite floats (low <= high). Singletons, duplicates and overlaps are allowed.
## All pairs are checked and copied. Comparisons are exact, including on NO_CHANGE.
## Serialize writes and leave inputs unchanged until publication. Actors may be dead.
##
## REJECTED has a reason and empty receipts. Check order is context and binding
## (inactive_context or invalid_actor), unknown_stat_id, invalid_stat_ranges,
## unsupported_stat_script (only original StatDefinition and StatModifier scripts,
## including stored data), ordinary batch errors, effective_value_outside_ranges
## and operation_id_exhausted. Rejection and NO_CHANGE publish nothing and consume no ID.
## COMMITTED returns operation_id and either changes with empty receipts, or the
## health_changed fields, event_ids and receipts for a maximum change. On
## ACCEPTED_FAILED (publication_failed or owner_closed) the batch is committed.
## Deliver the accepted receipt prefix and close the runtime at a safe boundary
## without retrying the write.
func apply_stats_in_ranges(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		stat_id: Variant, ranges: Variant) -> Dictionary:
	var runtime := _runtime()
	if runtime == null:
		return CombatRuntime._reject("inactive_context")
	return runtime._apply_stats(self, actor, bases, sources, {"stat_id": stat_id, "ranges": ranges})


## Open one world at idle. Obstacles are dictionaries with a unique nonempty String
## id and a Rect2 rect fully inside bounds. Invalid layouts leave the slot available.
## An optional owner predicate admits_input(world) must return true only on the stack
## of its authenticated input for this exact encounter and current world. It must be
## a synchronous, read-only check. Registration, removal, attack judgments and projectile input consult this gate during advance.
func open_world(bounds: Rect2, obstacles: Array, admits_input: Callable = Callable()) -> CombatWorld:
	var runtime := _runtime()
	if runtime == null or not runtime._writable() or not runtime.is_context_live(self) or runtime._sim().clock.is_advancing():
		return null
	if not admits_input.is_null() and (not admits_input.is_valid() or admits_input.get_argument_count() != 1):
		return null
	var context_record := runtime._contexts[self]
	if context_record.world != null or not CombatWorld._valid_layout(bounds, obstacles):
		return null
	var record := CombatWorld.Record.new()
	record.scope = context_record.scope.child()
	if record.scope == null:
		return null
	record.context = self
	record.clock = runtime._sim().clock
	record.admits_input = admits_input
	record.bounds = bounds
	record.obstacles = obstacles.duplicate(true)
	record.handle = CombatWorld.new()
	record.handle._owner = weakref(record)
	context_record.world = record
	return record.handle
