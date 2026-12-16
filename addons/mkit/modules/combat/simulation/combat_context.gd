class_name CombatContext
extends RefCounted
## Owner-facing capability for one runtime child scope and named stream.
## Only exact contexts issued by CombatRuntime admit operations.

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
	return _stat_batch(actor, bases, sources, CombatRuntime._StatMode.WRITE)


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
	return _stat_batch(actor, bases, sources, CombatRuntime._StatMode.WRITE, {"stat_id": stat_id, "ranges": ranges})


## Check admission for [method apply_stats] in the current write window without
## allocating IDs, committing state, invoking callbacks or publishing facts.
## Pass an exactly bound actor (living or dead), declared base changes and complete
## modifier arrays by source ID. An empty array removes a source. Unlisted sources
## remain active. Serialize calls and keep inputs stable until the query returns.
##
## Returns a fresh dictionary with status and a fresh empty receipts array.
## Only REJECTED adds a reason. Checks context and binding (inactive_context or
## invalid_actor), scripts, batch errors including life limits, then operation_id_exhausted.
## All admission queries reject derived StatDefinition or StatModifier scripts anywhere in
## stored or supplied data with unsupported_stat_script. Ordinary apply_stats still
## supports subclasses, so this rejection does not predict its outcome.
##
## NO_CHANGE needs no operation ID. ADMISSIBLE means the batch changes bases or
## sources and an ID is available. Nothing is reserved. A later command validates
## again and may still return ACCEPTED_FAILED if publication fails after commit.
func validate_stats(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary) -> Dictionary:
	return _stat_batch(actor, bases, sources, CombatRuntime._StatMode.VALIDATE)


## Check admission for [method apply_stats_in_ranges] with the read-only behavior
## and result of [method validate_stats]. Uses the command's exact inputs and
## rejection order. Checks the declared String stat_id and all closed float ranges
## before scripts, then the final effective value after batch validation and before
## checking ID availability. A mismatch rejects even an otherwise unchanged batch.
func validate_stats_in_ranges(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		stat_id: Variant, ranges: Variant) -> Dictionary:
	return _stat_batch(actor, bases, sources, CombatRuntime._StatMode.VALIDATE, {"stat_id": stat_id, "ranges": ranges})


## Preview [method apply_stats_in_ranges] with the same inputs, read-only guarantees
## and rejection order as [method validate_stats_in_ranges]. Serialize calls and keep
## inputs stable until return. No IDs are reserved and publication is never attempted.
## A later write checks its own inputs and may fail even after committing.
##
## Returns status and fresh empty receipts. REJECTED adds only the first reason.
## NO_CHANGE and ADMISSIBLE add independent before and after snapshots in the shape
## of [method read_actor] (actor_id, all effective stats, current_hp, max_hp, dead)
## and a bool max_lower_clamped. Values preserve binary64 representations, including
## signed zero. A source change can be ADMISSIBLE even with identical readings.
##
## max_lower_clamped is true only if this batch recomputes the bound maximum and
## a source minimum raises the post-override value or the domain minimum raises
## the source-clamped value. Exactly reaching a floor, reducing HP to fit the new
## maximum and NO_CHANGE do not set the flag. It never reports prior clamps.
func project_stats_in_ranges(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		stat_id: Variant, ranges: Variant) -> Dictionary:
	return _stat_batch(actor, bases, sources, CombatRuntime._StatMode.PROJECT, {"stat_id": stat_id, "ranges": ranges})


func _stat_batch(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		mode: CombatRuntime._StatMode, condition: Dictionary = {}) -> Dictionary:
	var runtime := _runtime()
	if runtime == null:
		return CombatRuntime._reject("inactive_context")
	return runtime._stat_batch(self, actor, bases, sources, mode, condition)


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
	record.opened_ms = record.clock.now_ms
	record.admits_input = admits_input
	record.bounds = bounds
	record.obstacles = obstacles.duplicate(true)
	record.handle = CombatWorld.new()
	record.handle._owner = weakref(record)
	context_record.world = record
	return record.handle
