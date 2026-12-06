class_name CombatWorld
extends RefCounted
## Encounter-local spatial capability issued by CombatContext.open_world.
## Positions use logical +X right, +Y down. The context owns all spatial state.

const _MotionSweep = preload("motion_sweep.gd")
const _TargetGeometry = preload("target_geometry.gd")

## Radial test used by query_direction.
enum RadialMode {
	## Require the target center to lie in the closed query circle.
	CENTER = 0,
	## Include any intersection or tangency with the complete target hurt circle.
	HURT_CIRCLE = 1,
}

## Exact, single-registration identity. Rebinding an actor issues a new membership.
class Member:
	extends RefCounted

class Entry:
	var actor: CombatRuntime.Actor
	var scope: TaskScope
	var ordinal: int
	var geometry: Dictionary

class TargetMatch:
	var entry: Entry
	var distance_squared: _TargetGeometry.Integer

	func _init(actor_entry: Entry, distance: _TargetGeometry.Integer) -> void:
		entry = actor_entry
		distance_squared = distance

	func _precedes(other: TargetMatch) -> bool:
		var order := distance_squared.compare(other.distance_squared)
		return order < 0 if order != 0 else entry.ordinal < other.entry.ordinal

class Subscription:
	var state: WeakRef
	var member: Member
	var listener: Callable
	var type: String

	func _forward(event: DomainEvent) -> void:
		var record := state.get_ref() as Record
		if record != null and record._live() and (member == null or record.entries.has(member)):
			if listener.is_valid():
				listener.call(event)
			else:
				record._drop_subscription(self)

class Record:
	var handle: CombatWorld
	var context: CombatContext
	var scope: TaskScope
	var bounds: Rect2
	var obstacles: Array
	var entries: Dictionary[Member, Entry] = {}
	var by_actor: Dictionary[CombatRuntime.Actor, Member] = {}
	var subscriptions: Array[Subscription] = []
	var tick: TaskHandle
	var dispatch: Callable
	var dispatching := false
	var motion_committed := false
	var attack_sequence := 0
	var admits_input: Callable

	func _live() -> bool:
		var runtime := context._runtime()
		return runtime != null and runtime.is_context_live(context) and not scope.is_closed

	func _eligible(entry: Entry) -> bool:
		return entry != null and not entry.scope.is_closed and not context.read_actor(entry.actor).get("dead", true)

	func _writable() -> bool:
		return _live() and context._runtime()._writable() and (
			not context._runtime()._sim().clock.is_advancing() or dispatching)

	func _admits_owner(require_motion := false) -> bool:
		if _writable() and (not require_motion or not dispatching or motion_committed):
			return true
		if not _live() or not admits_input.is_valid():
			return false
		var runtime := context._runtime()
		if not runtime._writable():
			return false
		# Only the composition owner knows its current authenticated input stack.
		# Protect the probe against reentrant writes and recheck raw scope cancellation.
		runtime._busy = true
		var admitted: Variant = admits_input.call(handle)
		runtime._busy = false
		return admitted is bool and admitted and _live() and runtime._writable()

	func _tick() -> void:
		if _live() and context._runtime()._writable() and dispatch.is_valid():
			motion_committed = false
			dispatching = true
			dispatch.call()
			dispatching = false

	func _drop_subscription(subscription: Subscription) -> void:
		var events := context._runtime()._events.get_ref() as EventBus
		if events != null and not events.is_closed:
			events.unsubscribe(subscription.type, subscription._forward)
		subscriptions.erase(subscription)

	func _remove(member: Member) -> void:
		var entry := entries[member]
		entries.erase(member)
		by_actor.erase(entry.actor)
		entry.scope.cancel()
		for subscription: Subscription in subscriptions.duplicate():
			if subscription.member == member:
				_drop_subscription(subscription)

	func _close() -> void:
		handle._owner = null
		for member: Member in entries.keys():
			_remove(member)
		scope.cancel()
		for subscription: Subscription in subscriptions.duplicate():
			_drop_subscription(subscription)
		dispatch = Callable()
		admits_input = Callable()
		context._runtime()._contexts[context].world = null

var _owner: WeakRef


func _record() -> Record:
	var record := _owner.get_ref() as Record if _owner != null else null
	return record if record != null and record.handle == self else null


static func _ordered(lo: Vector2, hi: Vector2) -> bool:
	return lo.is_finite() and hi.is_finite() and lo.x < hi.x and lo.y < hi.y


# FastTwoSum recovers the exact rounding residual when the larger-magnitude
# operand is subtracted first. Callers have already checked finite endpoints.
static func _sum_residual(a: float, b: float, rounded: float) -> float:
	if absf(a) >= absf(b):
		return b - (rounded - a)
	return a - (rounded - b)


# Endpoints are origin + signed extent. Rounded sums preserve ordering except
# for ties, where comparing their residuals distinguishes contact from overlap.
static func _endpoint_less(a: float, extent_a: float, b: float, extent_b: float) -> bool:
	var left := a + extent_a
	var right := b + extent_b
	if left != right:
		return left < right
	return _sum_residual(a, extent_a, left) < _sum_residual(b, extent_b, right)


static func _inside(bounds: Rect2, rect: Rect2) -> bool:
	return _ordered(rect.position, rect.end) and rect.position.x >= bounds.position.x and rect.position.y >= bounds.position.y and (
		not _endpoint_less(bounds.position.x, bounds.size.x, rect.position.x, rect.size.x) and
		not _endpoint_less(bounds.position.y, bounds.size.y, rect.position.y, rect.size.y))


static func _valid_layout(bounds: Rect2, obstacles: Array) -> bool:
	if not _ordered(bounds.position, bounds.end):
		return false
	var ids := {}
	for item: Variant in obstacles:
		if not item is Dictionary or item.size() != 2 or not item.get("id") is String or not item.get("rect") is Rect2:
			return false
		var rect: Rect2 = item.rect
		if item.id.is_empty() or ids.has(item.id) or not _inside(bounds, rect):
			return false
		ids[item.id] = true
	return true


# Check representability at engine precision, then compare the original scalar
# components so rounding an endpoint cannot turn penetration into contact.
static func _fits_layout(bounds: Rect2, obstacles: Array, center: Vector2, half: Vector2, radius: float) -> bool:
	return _representable(center, half, radius) and _contains_extent(bounds, center,
		maxf(half.x, radius), maxf(half.y, radius)) and _avoids_obstacles(obstacles, center, half)


static func _representable(center: Vector2, half: Vector2, radius: float) -> bool:
	var circle := Vector2(radius, radius)
	return _ordered(center - half, center + half) and _ordered(center - circle, center + circle)


static func _contains_extent(bounds: Rect2, center: Vector2, extent_x: float, extent_y: float) -> bool:
	return not (_endpoint_less(center.x, -extent_x, bounds.position.x, 0.0)
			or _endpoint_less(bounds.position.x, bounds.size.x, center.x, extent_x)
			or _endpoint_less(center.y, -extent_y, bounds.position.y, 0.0)
			or _endpoint_less(bounds.position.y, bounds.size.y, center.y, extent_y))


static func _avoids_obstacles(obstacles: Array, center: Vector2, half: Vector2) -> bool:
	for obstacle: Dictionary in obstacles:
		var rect: Rect2 = obstacle.rect
		if (_endpoint_less(rect.position.x, 0.0, center.x, half.x)
				and _endpoint_less(center.x, -half.x, rect.position.x, rect.size.x)
				and _endpoint_less(rect.position.y, 0.0, center.y, half.y)
				and _endpoint_less(center.y, -half.y, rect.position.y, rect.size.y)):
			return false
	return true


## Install this world's sole order -1 periodic callback at idle. Both delays must be
## positive milliseconds. The callback may register/remove members of this world.
func install_tick(period_ms: int, first_delay_ms: int, dispatch: Callable) -> bool:
	var record := _record()
	if record == null or not record._writable() or record.tick != null or period_ms <= 0 or first_delay_ms <= 0:
		return false
	var clock := record.context._runtime()._sim().clock
	if clock.is_advancing() or not dispatch.is_valid() or dispatch.get_argument_count() != 0:
		return false
	if not clock._can_add(clock.now_ms, first_delay_ms) or not clock._can_add(clock.now_ms + first_delay_ms, period_ms):
		return false
	var task := clock.every(period_ms, record._tick, first_delay_ms, record.scope, -1)
	if not task.is_pending():
		return false
	record.tick = task
	record.dispatch = dispatch
	return true


## Register a living bound actor once. Both complete shapes must fit within bounds.
## The blocking box may touch obstacle faces. The hurt circle does not block.
func register(actor: CombatRuntime.Actor, faction: String, position: Vector2, facing: Vector2, half_extents: Vector2, hurt_radius: float) -> Member:
	var record := _record()
	if record == null or not record._admits_owner() or record.by_actor.has(actor) or faction.strip_edges().is_empty():
		return null
	var life := record.context.read_actor(actor)
	var length := facing.length()
	if life.is_empty() or life.dead or not is_finite(length) or length == 0:
		return null
	var direction := facing.normalized()
	if not direction.is_normalized():
		return null
	if not _fits_layout(record.bounds, record.obstacles, position, half_extents, hurt_radius):
		return null
	var id: String = life.actor_id
	var ordinal := id.trim_prefix("actor_").to_int()
	if ordinal <= 0 or id != "actor_%d" % ordinal:
		return null
	var entry := Entry.new()
	entry.scope = record.scope.child()
	if entry.scope == null:
		return null
	entry.actor = actor
	entry.ordinal = ordinal
	entry.geometry = {"actor_id": id, "position": position, "facing": direction, "faction": faction,
		"half_extents": half_extents, "hurt_radius": hurt_radius}
	var member := Member.new()
	record.entries[member] = entry
	record.by_actor[actor] = member
	return member


## During this world's synchronous tick, atomically move exact living members once.
## Each row contains exactly member, delta and facing. Zero facing keeps the old
## direction. The blocking box stops at first map or obstacle contact, including
## an entering contact at the segment endpoint. Other members and hurt circles
## do not block. An empty batch consumes the tick's commit opportunity.
## Success returns step_ms and members in actor allocation order. Each result has
## actor_id, start, position, facing, blocked and fraction. Its numerator and
## denominator are reduced unsigned big-endian PackedByteArrays. An empty result
## rejects the entire batch and leaves the tick available for a corrected retry.
func commit_motion(rows: Array) -> Dictionary:
	var record := _record()
	if record == null or not record.dispatching or record.motion_committed or not record._writable():
		return {}
	var runtime := record.context._runtime()
	runtime._busy = true
	var receipt := _prepare_motion(record, rows)
	runtime._busy = false
	return receipt


func _prepare_motion(record: Record, rows: Array) -> Dictionary:
	var requests: Dictionary[Entry, Dictionary] = {}
	for row: Variant in rows:
		if not row is Dictionary or row.size() != 3 or not row.get("member") is Member or not (
				row.get("delta") is Vector2 and row.get("facing") is Vector2):
			return {}
		var member: Member = row.member
		if not eligible(member):
			return {}
		var entry := record.entries[member]
		if entry.scope.is_closed or requests.has(entry):
			return {}
		requests[entry] = row
	var entries := requests.keys()
	entries.sort_custom(func(a: Entry, b: Entry) -> bool: return a.ordinal < b.ordinal)
	var results: Array[Dictionary] = []
	for entry: Entry in entries:
		var row := requests[entry]
		var geometry := entry.geometry
		var direction: Vector2 = row.facing
		if direction == Vector2.ZERO:
			direction = geometry.facing
		else:
			if not direction.is_finite() or not is_finite(direction.length()) or direction.length() == 0:
				return {}
			direction = direction.normalized()
			if not direction.is_normalized():
				return {}
		var half: Vector2 = geometry.half_extents
		var result := _MotionSweep.resolve(record.bounds, record.obstacles, geometry.position, row.delta, half)
		if result.is_empty():
			return {}
		var center: Vector2 = result.position
		if not _representable(center, half, geometry.hurt_radius) or not (
				_contains_extent(record.bounds, center, half.x, half.y) and _avoids_obstacles(record.obstacles, center, half)):
			return {}
		result.actor_id = geometry.actor_id
		result.start = geometry.position
		result.facing = direction
		results.append(result)
	for i in entries.size():
		var entry: Entry = entries[i]
		entry.geometry.position = results[i].position
		entry.geometry.facing = results[i].facing
	record.motion_committed = true
	return {"step_ms": record.context._runtime()._sim().clock.now_ms, "members": results}


## Return current combat qualification, including exact membership, binding and M01 life.
func eligible(member: Member) -> bool:
	var record := _record()
	return record != null and record._live() and record._eligible(record.entries.get(member))


## Read all other living members in the exact source's world, using committed
## centers. The result contains only actor_ids, a new PackedStringArray ordered
## by exact squared center distance and then numeric actor allocation order.
## Factions match the allowed list exactly and case-sensitively. Items must
## contain a non-whitespace character. An empty list succeeds with no matches.
## An invalid source, world or faction list returns an empty dictionary.
func query_nearest(source: Member, allowed_factions: PackedStringArray) -> Dictionary:
	return _query_targets(source, allowed_factions)


## Apply the same membership, ordering and result rules as [method query_nearest].
## Include complete hurt circles that intersect or touch the closed query circle
## centered on source. Radius must be finite and nonnegative.
func query_circle(source: Member, allowed_factions: PackedStringArray, radius: float) -> Dictionary:
	if not is_finite(radius) or radius < 0.0:
		return {}
	return _query_targets(source, allowed_factions, _TargetGeometry.Radius.new(radius))


## Apply the same membership, ordering and result rules as [method query_nearest].
## First apply the selected radial test with a finite, nonnegative radius, then
## a closed cone around the finite, nonzero facing vector. A coincident center
## satisfies the angle test. The half-angle is declared by signed cosine squared
## p/q with 1 <= q and -q <= p <= q. 1/1, 0/1 and -1/1 give 0, 90 and 180 degrees.
## All geometry uses the exact stored input components. Invalid parameters
## return an empty dictionary even when the faction list is empty.
func query_direction(source: Member, allowed_factions: PackedStringArray, facing: Vector2,
		cosine_squared_numerator: int, cosine_squared_denominator: int,
		radius: float, radial_mode: RadialMode) -> Dictionary:
	if (not facing.is_finite() or facing == Vector2.ZERO
			or cosine_squared_denominator <= 0
			or cosine_squared_numerator < -cosine_squared_denominator
			or cosine_squared_numerator > cosine_squared_denominator
			or not is_finite(radius) or radius < 0.0
			or radial_mode not in [RadialMode.CENTER, RadialMode.HURT_CIRCLE]):
		return {}
	var cone := _TargetGeometry.Cone.new(facing, cosine_squared_numerator, cosine_squared_denominator)
	return _query_targets(source, allowed_factions, _TargetGeometry.Radius.new(radius), radial_mode, cone)


func _query_targets(source: Member, allowed_factions: PackedStringArray,
		radius: _TargetGeometry.Radius = null, radial_mode := RadialMode.HURT_CIRCLE,
		cone: _TargetGeometry.Cone = null) -> Dictionary:
	var record := _record()
	if record == null or not record._live():
		return {}
	var origin: Entry = record.entries.get(source)
	if not record._eligible(origin):
		return {}
	var factions: Dictionary[String, bool] = {}
	if not _collect_factions(allowed_factions, factions):
		return {}
	var ids := PackedStringArray()
	if factions.is_empty():
		return {"actor_ids": ids}
	var center: Vector2 = origin.geometry.position
	var negative_x := _TargetGeometry.Integer.from_component(center.x).negated()
	var negative_y := _TargetGeometry.Integer.from_component(center.y).negated()
	var matches: Array[TargetMatch] = []
	for member: Member in record.entries:
		var entry := record.entries[member]
		if member == source or not factions.has(entry.geometry.faction) or not record._eligible(entry):
			continue
		var offset := _TargetGeometry.Components.difference(entry.geometry.position, negative_x, negative_y)
		var distance := offset.distance_squared()
		var hurt_radius: float = entry.geometry.hurt_radius if radial_mode == RadialMode.HURT_CIRCLE else 0.0
		if radius != null and not radius.contains(distance, hurt_radius):
			continue
		if cone != null and not cone.contains(offset):
			continue
		matches.append(TargetMatch.new(entry, distance))
	matches.sort_custom(func(a: TargetMatch, b: TargetMatch) -> bool: return a._precedes(b))
	for match_row: TargetMatch in matches:
		ids.append(match_row.entry.geometry.actor_id)
	return {"actor_ids": ids}


static func _collect_factions(allowed_factions: PackedStringArray, factions: Dictionary[String, bool]) -> bool:
	for faction in allowed_factions:
		if faction.strip_edges().is_empty():
			return false
		factions[faction] = true
	return true


## Judge a closed circle (kind "circle", finite float radius >= 0) or oriented rectangle
## (kind "rect", finite positive Vector2 half_extents) against committed living hurt circles.
## Supply a finite world-space center and finite nonzero facing for either shape.
## Requires the current unpaused clock time. During advance the owner must be in
## this world's post-motion tick dispatch or its authenticated input callback.
## Sequence must exceed every successful sequence in this world, including misses.
## Returns {sequence, at_ms, facts} in numeric target allocation order. Each fact
## copies sequence, at_ms, source_id, target_id, source_position, target_position,
## anchor, facing and shape. An empty dictionary rejects without consuming sequence.
## Uses the faction rules of [method query_nearest]. Facts carry no actor capability.
## Before issuing or submitting a new Hit, recheck the original memberships and life.
## Retrying a settlement requires its original Hit.
func judge_attack(sequence: int, source: Member, at_ms: int, anchor: Vector2, facing: Vector2,
		shape: Dictionary, allowed_factions: PackedStringArray) -> Dictionary:
	var record := _record()
	if record == null or not record._admits_owner(true):
		return {}
	var clock := record.context._runtime()._sim().clock
	var origin: Entry = record.entries.get(source)
	if (clock.is_paused() or clock.now_ms != at_ms or sequence <= record.attack_sequence
			or not record._eligible(origin) or not anchor.is_finite()
			or not facing.is_finite() or facing == Vector2.ZERO):
		return {}
	var factions: Dictionary[String, bool] = {}
	if not _collect_factions(allowed_factions, factions) or shape.size() != 2 or not shape.get("kind") is String:
		return {}
	var circle: _TargetGeometry.Radius
	var rect: _TargetGeometry.Rectangle
	match shape.kind:
		"circle":
			if not shape.get("radius") is float or not is_finite(shape.radius) or shape.radius < 0:
				return {}
			circle = _TargetGeometry.Radius.new(shape.radius)
		"rect":
			if not shape.get("half_extents") is Vector2:
				return {}
			var half: Vector2 = shape.half_extents
			if not half.is_finite() or half.x <= 0 or half.y <= 0:
				return {}
			rect = _TargetGeometry.Rectangle.new(facing, half)
		_:
			return {}

	var negative_x := _TargetGeometry.Integer.from_component(anchor.x).negated()
	var negative_y := _TargetGeometry.Integer.from_component(anchor.y).negated()
	var matches: Array[Entry] = []
	for member: Member in record.entries:
		var entry := record.entries[member]
		if member == source or not factions.has(entry.geometry.faction) or not record._eligible(entry):
			continue
		var offset := _TargetGeometry.Components.difference(entry.geometry.position, negative_x, negative_y)
		if (circle.contains(offset.distance_squared(), entry.geometry.hurt_radius) if circle != null
				else rect.contains(offset, entry.geometry.hurt_radius)):
			matches.append(entry)
	var facts := _attack_facts(matches, origin, sequence, at_ms, anchor, facing, shape)
	record.attack_sequence = sequence
	return {"sequence": sequence, "at_ms": at_ms, "facts": facts}


static func _attack_facts(entries: Array, origin: Entry, sequence: int, at_ms: int,
		anchor: Vector2, facing: Vector2, shape: Dictionary) -> Array:
	entries.sort_custom(func(a: Entry, b: Entry) -> bool: return a.ordinal < b.ordinal)
	var facts := []
	var previous: Entry
	for entry: Entry in entries:
		if entry != previous:
			facts.append({"sequence": sequence, "at_ms": at_ms, "source_id": origin.geometry.actor_id,
				"target_id": entry.geometry.actor_id, "source_position": origin.geometry.position,
				"target_position": entry.geometry.position, "anchor": anchor, "facing": facing,
				"shape": shape.duplicate()})
			previous = entry
	return facts


## Copy bounds, obstacles and members in numeric actor allocation order. Dead rows
## remain observable until removed. A revoked world returns an empty dictionary.
func snapshot() -> Dictionary:
	var record := _record()
	if record == null or not record._live():
		return {}
	var entries := record.entries.values()
	entries.sort_custom(func(a: Entry, b: Entry) -> bool: return a.ordinal < b.ordinal)
	var rows := []
	for entry: Entry in entries:
		var life := record.context.read_actor(entry.actor)
		if not life.is_empty():
			var row := entry.geometry.duplicate()
			row.dead = life.dead
			rows.append(row)
	return {"bounds": record.bounds, "obstacles": record.obstacles.duplicate(true), "members": rows}


## Listen on the local bus until world closure or optional exact member removal.
func subscribe(event_type: String, listener: Callable, member: Member = null) -> bool:
	var record := _record()
	if record == null or not record._writable() or (member != null and not record.entries.has(member)):
		return false
	if event_type.is_empty() or not listener.is_valid() or listener.get_argument_count() != 1:
		return false
	for existing in record.subscriptions:
		if existing.type == event_type and existing.member == member and existing.listener == listener:
			return true
	var subscription := Subscription.new()
	subscription.state = weakref(record)
	subscription.type = event_type
	subscription.listener = listener
	subscription.member = member
	record.context._runtime()._sim().events.subscribe(event_type, subscription._forward)
	record.subscriptions.append(subscription)
	return true


## Release one matching observation, including during synchronous publication.
## The local bus skips a revoked registration already in its dispatch snapshot.
func unsubscribe(event_type: String, listener: Callable, member: Member = null) -> bool:
	var record := _record()
	if record == null or not record._live():
		return false
	for subscription in record.subscriptions:
		if subscription.type == event_type and subscription.member == member and subscription.listener == listener:
			record._drop_subscription(subscription)
			return true
	return false


## Remove exactly this membership and its owned work. The actor retains its binding and HP.
func remove(member: Member) -> bool:
	var record := _record()
	if record == null or not record._admits_owner() or not record.entries.has(member):
		return false
	var runtime := record.context._runtime()
	runtime._busy = true
	record._remove(member)
	runtime._busy = false
	return true


## At a safe boundary revoke all spatial work and release the encounter's world slot.
## Repeated close succeeds even after the same context opens another world.
func close() -> bool:
	var record := _record()
	if record == null:
		return true
	var runtime := record.context._runtime()
	if not runtime._safe_retirement():
		return false
	runtime._busy = true
	record._close()
	runtime._busy = false
	return true
