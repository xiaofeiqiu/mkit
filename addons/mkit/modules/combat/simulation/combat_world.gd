class_name CombatWorld
extends RefCounted
## Encounter-local spatial capability issued for one CombatContext.
## Positions use logical +X right, +Y down. The context owns all spatial state.

const _MotionSweep = preload("motion_sweep.gd")
const _TargetGeometry = preload("target_geometry.gd")

const _Segment = preload("projectile_segment.gd")
const _Number = preload("projectile_number.gd")
const _Rational = preload("projectile_number.gd").Q
const _Root = preload("projectile_number.gd").Root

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

	var _generation: RefCounted

## Read-only identity for one world-local release. Terminal values survive closure.
class Flight:
	extends RefCounted
	var _state: Dictionary

	## Copy sequence, source_id, at_ms, origin, unit direction, speed, position,
	## remaining_range, remaining_lifetime_ms, last_step_ms and status (active or
	## ended). An ended flight also contains its immutable end fact.
	func read() -> Dictionary:
		return _state.duplicate(true)

class InFlight:
	var source: Member
	var factions: Dictionary[String, bool] = {}
	var raw_direction: Vector2
	var vx: float
	var vy: float
	var elapsed := 0
	var distance: float
	# Exact squared speed per millisecond, (vx^2 + vy^2) / 10^6.
	var speed2: _Rational
	var range_value: _Rational
	var approximate_speed: float
	var certified_speed: _Number.CertifiedSpeed
	var deadline: int
	# Built on demand for the current segment only when exact work is needed.
	var segment: _Segment
	var moving := false

class Entry:
	var registered_ms: int
	var spawn: Vector2
	var actor: CombatRuntime.Actor
	var scope: TaskScope
	var ordinal: int
	var geometry: Dictionary

class TargetMatch:
	var entry: Entry
	var estimated_distance: float
	var distance_squared: _TargetGeometry.Integer

	func _init(actor_entry: Entry, estimate: float, exact_distance: _TargetGeometry.Integer) -> void:
		entry = actor_entry
		estimated_distance = estimate
		distance_squared = exact_distance

	func _exact_distance(negative_x: _TargetGeometry.Integer, negative_y: _TargetGeometry.Integer) -> _TargetGeometry.Integer:
		if distance_squared == null:
			distance_squared = _TargetGeometry.Components.difference(entry.geometry.position, negative_x, negative_y).distance_squared()
		return distance_squared

	func _precedes(other: TargetMatch, negative_x: _TargetGeometry.Integer, negative_y: _TargetGeometry.Integer) -> bool:
		var order := _TargetGeometry.certified_squared_order(estimated_distance, other.estimated_distance)
		if order == 0:
			order = _exact_distance(negative_x, negative_y).compare(other._exact_distance(negative_x, negative_y))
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
	var clock: SimulationClock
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
	var generation := RefCounted.new()
	var flights: Dictionary[Flight, InFlight] = {}
	var flight_sequence := 0
	var opened_ms: int
	var checkpoint_phase := false
	var restored_at := -1
	var restored_due := -1
	var period := 0
	var first_segment_start_ms := 0
	var draining := false
	var events: Array[Dictionary] = []
	var invalidations: Array[Dictionary] = []
	var cursor: _Root
	var index := 0

	func _now() -> int:
		return clock.now_ms

	func _invalidate(member: Member) -> void:
		for flight: Flight in flights.keys():
			if flights[flight].source == member:
				var end := handle._finish(self, flight, "source_invalid", cursor if draining else null)
				if draining:
					invalidations.append(end)

	func _live() -> bool:
		var runtime := context._runtime()
		return runtime != null and runtime.is_context_live(context) and not scope.is_closed

	func _eligible(entry: Entry) -> bool:
		# Only within a live world check, never across a callback or settlement.
		return entry != null and not entry.scope.is_closed and context._runtime()._bound_and_alive(context, entry.actor)

	func _writable() -> bool:
		return _live() and context._runtime()._writable() and (
			not context._runtime()._sim().clock.is_advancing() or dispatching)

	func _admits_owner(require_motion := false) -> bool:
		if draining or (require_motion and dispatching and not motion_committed):
			return false
		if _writable():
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
			if handle._record() == self and _live() and (draining or (not flights.is_empty() and not motion_committed)):
				# A partially drained tick cannot be resumed against another motion receipt.
				context._runtime()._retire_context(context)

	func _drop_subscription(subscription: Subscription) -> void:
		var events := context._runtime()._events.get_ref() as EventBus
		if events != null and not events.is_closed:
			events.unsubscribe(subscription.type, subscription._forward)
		subscriptions.erase(subscription)

	func _remove(member: Member) -> void:
		_invalidate(member)
		var entry := entries[member]
		entries.erase(member)
		by_actor.erase(entry.actor)
		entry.scope.cancel()
		for subscription: Subscription in subscriptions.duplicate():
			if subscription.member == member:
				_drop_subscription(subscription)

	func _close() -> void:
		for flight: Flight in flights.keys():
			handle._finish(self, flight, "world_closed")
		events.clear()
		invalidations.clear()
		cursor = null
		draining = false
		handle._owner = null
		for member: Member in entries.keys():
			_remove(member)
		scope.cancel()
		for subscription: Subscription in subscriptions.duplicate():
			_drop_subscription(subscription)
		clock = null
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


static func _fits_after_motion(bounds: Rect2, obstacles: Array, center: Vector2, half: Vector2, radius: float) -> bool:
	return _representable(center, half, radius) and _contains_extent(bounds, center, half.x, half.y) and (
		_avoids_obstacles(obstacles, center, half))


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
## After [method CombatRuntime.restore_checkpoint] install exactly the saved period
## and next_due_ms minus time_ms before advancing, pausing or scheduling other work.
## Rejection leaves a pending installation retryable at that time. Closing instead
## invalidates the restored domain for writes.
func install_tick(period_ms: int, first_delay_ms: int, dispatch: Callable) -> bool:
	var record := _record()
	if record == null or record.tick != null or period_ms <= 0 or first_delay_ms <= 0 or not record._live():
		return false
	var runtime := record.context._runtime()
	var clock := record.clock
	if runtime._awaiting_tick:
		if (not runtime._idle_for_write() or clock.is_paused() or clock.root_scope.pending_count() != 0
				or clock.now_ms != record.restored_at or period_ms != record.period
				or first_delay_ms != record.restored_due - record.restored_at):
			return false
	elif not record._writable():
		return false
	if clock.is_advancing() or not dispatch.is_valid() or dispatch.get_argument_count() != 0:
		return false
	if not clock._can_add(clock.now_ms, first_delay_ms) or not clock._can_add(clock.now_ms + first_delay_ms, period_ms):
		return false
	var task := clock.every(period_ms, record._tick, first_delay_ms, record.scope, -1)
	if not task.is_pending():
		return false
	record.checkpoint_phase = runtime._awaiting_tick or (record.opened_ms == clock.now_ms and period_ms == first_delay_ms)
	runtime._awaiting_tick = false
	record.period = period_ms
	record.first_segment_start_ms = clock.now_ms + first_delay_ms - period_ms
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
	member._generation = record.generation
	entry.registered_ms = record._now()
	entry.spawn = position
	record.entries[member] = entry
	record.by_actor[actor] = member
	return member


## During this world's synchronous tick, atomically move exact living members once.
## Each row requires member (Member), delta and facing (Vector2). Zero facing keeps
## the old direction. Turning applies even when movement is blocked.
## The only optional key is zero_delta_direction (Vector2i, default Vector2i.ZERO).
## On each axis supply -1 or +1 only for motion in that direction quantized to
## exactly zero in delta. Use 0 for a stationary axis or any nonzero delta.
## A sign adds no travel and cannot cross a gap. Outward motion at a touching
## map edge blocks immediately. Motion into a touching obstacle face blocks
## when the other axis is inside or enters, even later in the segment.
## A mere corner graze does not block. Signs apply only to this request.
## The blocking box stops at first map or obstacle contact, including an entering
## contact at the segment endpoint. Other members and hurt circles do not block.
## An empty batch consumes the tick's commit opportunity.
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
		if not row is Dictionary or not row.get("member") is Member or not (
				row.get("delta") is Vector2 and row.get("facing") is Vector2):
			return {}
		if row.size() != 3:
			if row.size() != 4 or not row.get("zero_delta_direction") is Vector2i:
				return {}
			var signs: Vector2i = row.zero_delta_direction
			var delta: Vector2 = row.delta
			for axis in 2:
				if absi(signs[axis]) > 1 or (signs[axis] != 0 and delta[axis] != 0.0):
					return {}
		var entry: Entry = record.entries.get(row.member)
		if not record._eligible(entry) or requests.has(entry):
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
		var result := _MotionSweep.resolve(record.bounds, record.obstacles, geometry.position,
			row.delta, half, row.get("zero_delta_direction", Vector2i.ZERO))
		if result.is_empty():
			return {}
		var center: Vector2 = result.position
		if not _fits_after_motion(record.bounds, record.obstacles, center, half, geometry.hurt_radius):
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
	if not record.flights.is_empty():
		var trajectories := {}
		for i in entries.size():
			trajectories[record.by_actor[entries[i].actor]] = results[i]
		_prepare_flights(record, trajectories)
	return {"step_ms": record.context._runtime()._sim().clock.now_ms, "members": results}


## Return current combat qualification, including exact membership, binding and M01 life.
func eligible(member: Member) -> bool:
	return _eligible_entry(_record(), member) != null


static func _eligible_entry(record: Record, member: Member) -> Entry:
	if record == null or not record._live():
		return null
	var entry: Entry = record.entries.get(member)
	return entry if record._eligible(entry) else null


## Return a new dictionary containing only the boolean in_range. Test the exact
## distance from the source's last committed center to point against the closed
## radius. Ignore obstacles, facing, member shapes, factions and projectiles.
## A finite point may lie outside the map. Radius must be finite and nonnegative.
## Return {} for invalid inputs or if [method eligible] fails. This synchronous
## read works during pause, tick dispatch, publication and advance completion.
func query_point_range(source: Member, point: Vector2, radius: float) -> Dictionary:
	var origin := _eligible_entry(_record(), source)
	if origin == null or not point.is_finite() or not is_finite(radius) or radius < 0.0:
		return {}
	return {"in_range": _TargetGeometry.point_in_range(origin.geometry.position, point, radius)}


## Return a new dictionary containing only the boolean blocked. The zero-width
## segment from the source's last committed center to point must enter the open
## interior of a static rectangle to be blocked. Touching an edge or corner
## alone is clear. Ignore map boundaries, distance limits, members and projectiles.
## Use exact stored components. Apply the same read windows and source and point
## checks as [method query_point_range], returning {} on rejection.
func query_segment_blocked(source: Member, point: Vector2) -> Dictionary:
	var record := _record()
	var origin := _eligible_entry(record, source)
	if origin == null or not point.is_finite():
		return {}
	return {"blocked": _MotionSweep.segment_blocked(record.obstacles, origin.geometry.position, point)}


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
	var origin := _eligible_entry(record, source)
	if origin == null:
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
		var estimate := _TargetGeometry.distance_estimate(center, entry.geometry.position)
		var hurt_radius: float = entry.geometry.hurt_radius if radial_mode == RadialMode.HURT_CIRCLE else 0.0
		var order := -1
		if radius != null:
			var limit := radius.magnitude + hurt_radius
			order = _TargetGeometry.certified_squared_order(estimate, limit * limit)
		if order > 0:
			continue
		var distance: _TargetGeometry.Integer
		if order == 0 or cone != null:
			var offset := _TargetGeometry.Components.difference(entry.geometry.position, negative_x, negative_y)
			if order == 0:
				distance = offset.distance_squared()
				if not radius.contains(distance, hurt_radius):
					continue
			if cone != null and not cone.contains(offset):
				continue
		matches.append(TargetMatch.new(entry, estimate, distance))
	matches.sort_custom(func(a: TargetMatch, b: TargetMatch) -> bool: return a._precedes(b, negative_x, negative_y))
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


## Release a point projectile from an explicit world-space origin. Supply the current
## clock millisecond, increasing world-local sequence, speed in units/second,
## positive travel range and lifetime in milliseconds. Factions follow query_nearest.
## Success returns ok and flight. Rejections return ok=false and the first applicable
## reason: world_closed, wrong_world (unsigned source: invalid_source), paused,
## stale_time/future_time, invalid_window, invalid_source, invalid_sequence or
## invalid_parameters. A rejected release leaves the sequence available.
## When the first tick is delayed by more than one period, launches before
## its segment start (first due time minus period) return invalid_window.
func launch(sequence: int, source: Member, at_ms: int, origin: Vector2, direction: Vector2,
		speed: float, travel_range: float, lifetime_ms: int, allowed_factions: PackedStringArray) -> Dictionary:
	var record := _record()
	if record == null or not record._live():
		return _reject_launch("world_closed")
	if source == null or source._generation == null:
		return _reject_launch("invalid_source")
	if source._generation != record.generation:
		return _reject_launch("wrong_world")
	var clock := record.context._runtime()._sim().clock
	if clock.is_paused():
		return _reject_launch("paused")
	if at_ms != clock.now_ms:
		return _reject_launch("stale_time" if at_ms < clock.now_ms else "future_time")
	if record.tick == null or at_ms < record.first_segment_start_ms or not record._admits_owner(true):
		return _reject_launch("invalid_window" if record._live() else "world_closed")
	if clock.is_paused():
		return _reject_launch("paused")
	if not eligible(source):
		return _reject_launch("invalid_source")
	if sequence <= record.flight_sequence:
		return _reject_launch("invalid_sequence")
	var flight := Flight.new()
	var data := _prepare_launch(record, flight, sequence, source, at_ms, origin, direction,
		speed, travel_range, lifetime_ms, allowed_factions)
	if data == null:
		return _reject_launch("invalid_parameters")
	record.flights[flight] = data
	record.flight_sequence = sequence
	return {"ok": true, "flight": flight}


# Construct a private candidate from the original input. The rounded display
# direction cannot reproduce the velocity components for a restored path.
static func _prepare_launch(record: Record, flight: Flight, sequence: int, source: Member, at_ms: int,
		origin: Vector2, direction: Vector2, speed: float, travel_range: float, lifetime_ms: int,
		allowed_factions: PackedStringArray) -> InFlight:
	var data := InFlight.new()
	if (not direction.is_finite() or direction == Vector2.ZERO or not is_finite(speed) or speed <= 0
			or not is_finite(travel_range) or travel_range <= 0 or lifetime_ms <= 0
			or at_ms > 0x7fffffffffffffff - lifetime_ms or not origin.is_finite()
			or not _contains_extent(record.bounds, origin, 0, 0) or not _avoids_obstacles(record.obstacles, origin, Vector2.ZERO)
			or not _collect_factions(allowed_factions, data.factions)):
		return null
	var scale := maxf(absf(direction.x), absf(direction.y))
	var x := direction.x / scale
	var y := direction.y / scale
	var length := sqrt(x*x + y*y)
	data.vx = x / length * speed
	data.vy = y / length * speed
	if data.vx == 0 and data.vy == 0:
		return null
	data.raw_direction = direction
	data.source = source
	data.distance = travel_range
	data.range_value = _Rational.scalar(travel_range)
	data.approximate_speed = sqrt(data.vx * data.vx + data.vy * data.vy) / 1000.0
	var exact_x := _Rational.scalar(data.vx)
	var exact_y := _Rational.scalar(data.vy)
	data.speed2 = exact_x.mul(exact_x).add(exact_y.mul(exact_y)).div(_Rational.whole(1000000))
	data.deadline = at_ms + lifetime_ms
	flight._state = {"sequence": sequence, "source_id": record.entries[source].geometry.actor_id,
		"at_ms": at_ms, "origin": origin, "direction": Vector2(x / length, y / length), "speed": speed,
		"position": origin, "remaining_range": travel_range, "remaining_lifetime_ms": lifetime_ms,
		"last_step_ms": at_ms, "status": "active"}
	return data


static func _reject_launch(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason}


## End this exact active flight at its last committed position, during the current
## unpaused owner input window. Returns the unique end fact or an empty dictionary.
func cancel(flight: Flight, at_ms: int) -> Dictionary:
	var record := _record()
	if record == null or not record._live() or not record.flights.has(flight):
		return {}
	var clock := record.context._runtime()._sim().clock
	if at_ms != clock.now_ms or clock.is_paused() or not record._admits_owner(true):
		return {}
	return {} if clock.is_paused() else _finish(record, flight, "cancelled")


func _prepare_flights(record: Record, trajectories: Dictionary) -> void:
	var b := record._now()
	var a := b - record.period
	record.cursor = _Root.rational(_Rational.whole(0))
	record.draining = true
	record.index = 0
	record.events.clear()
	# No owner code runs while the segment is prepared, so per-member target
	# qualification is the same for every flight. Keep registration order.
	var targets: Array[Entry] = []
	var rows: Array[Dictionary] = []
	for member in record.entries:
		var entry := record.entries[member]
		if entry.registered_ms <= a and record._eligible(entry):
			targets.append(entry)
			rows.append(trajectories.get(member, {}))
	for flight: Flight in record.flights:
		var data := record.flights[flight]
		var state := flight._state
		data.moving = a >= int(state.at_ms)
		data.segment = null
		if data.deadline <= b:
			_segment(record, flight).offer(_Root.rational(_Rational.whole(data.deadline - a).div(_Rational.whole(record.period))), "lifetime")
		if data.moving:
			# The float sweep only skips exact tests that cannot offer an event.
			var sweep := _Segment.Sweep.new(state.origin, data.vx, data.vy, data.elapsed, record.period)
			if not sweep.short_of(data.distance):
				_segment(record, flight).cutoff(data.distance, data.elapsed, record.period)
			if not sweep.inside(record.bounds):
				_segment(record, flight).solids(record.bounds)
			for wall: Dictionary in record.obstacles:
				if sweep.reaches_rect(wall.rect):
					_segment(record, flight).solids(wall.rect, wall.id)
			for i in targets.size():
				var entry := targets[i]
				var member := record.by_actor[entry.actor]
				if member == data.source or not data.factions.has(entry.geometry.faction):
					continue
				var row := rows[i]
				var start: Vector2 = row.get("start", entry.geometry.position)
				if not sweep.reaches_span(start, entry.geometry.position, entry.geometry.hurt_radius):
					continue
				var fraction := _Rational.whole(0)
				if not row.is_empty():
					fraction = _Rational.new(_Rational.magnitude(row.fraction.numerator), _Rational.magnitude(row.fraction.denominator))
				_segment(record, flight).target(member, entry.ordinal, start,
					entry.geometry.position, fraction, entry.geometry.hurt_radius)
		if data.segment != null:
			for event in data.segment.events:
				event.flight = flight
				record.events.append(event)
			data.segment.events.clear()
	# Segment geometry is fixed. A latched registration can lose qualification,
	# but a new registration cannot acquire its trajectory. Scanning this sorted
	# list once therefore preserves the exact global cursor across settlements.
	record.events.sort_custom(_earlier_event)


func _segment(record: Record, flight: Flight) -> _Segment:
	var data := record.flights[flight]
	if data.segment == null:
		data.segment = _Segment.new(flight._state.origin, data.vx, data.vy, data.elapsed, record.period)
	return data.segment


static func _earlier_event(lhs: Dictionary, rhs: Dictionary) -> bool:
	var order: int = lhs.u.compare(rhs.u)
	if order != 0:
		return order < 0
	const PRIORITY := ["boundary", "obstacle", "target", "range", "lifetime"]
	var left := PRIORITY.find(lhs.reason)
	var right := PRIORITY.find(rhs.reason)
	if (left < 2) != (right < 2):
		return left < 2
	if lhs.flight != rhs.flight:
		return lhs.flight._state.sequence < rhs.flight._state.sequence
	if left != right:
		return left < right
	if left == 1:
		return lhs.obstacle_id < rhs.obstacle_id
	return lhs.get("ordinal", 0) < rhs.get("ordinal", 0)


# Without u, progress to the segment end. Remaining range is the rounded
# distance - |v| * ms / 1000 at the exact elapsed millisecond ms of u.
func _progress(record: Record, flight: Flight, u: _Root = null, reason := "") -> void:
	var state := flight._state
	var data := record.flights[flight]
	state.last_step_ms = record._now()
	state.remaining_lifetime_ms = maxi(0, data.deadline - record._now())
	if not data.moving:
		return
	if u == null:
		var finish := data.elapsed + record.period
		state.position = _end_position(record, flight, finish)
		state.remaining_range = _end_remaining(data, finish)
	else:
		state.position = _segment(record, flight).path.position(u)
		# Only the winning range event sets an unconditional +0 in _finish.
		if reason != "range":
			var ms := u.affine(_Rational.whole(data.elapsed), _Rational.whole(record.period))
			var travel2 := ms.squared().affine(_Rational.whole(0), data.speed2)
			state.remaining_range = travel2.remaining(data.range_value)


static func _end_remaining(data: InFlight, finish: int) -> float:
	# The first complete moving segment starts at elapsed zero. A failed
	# certification stays null, while a rounding ambiguity lasts just one tick.
	if data.elapsed == 0:
		data.certified_speed = _Number.CertifiedSpeed.try_create(data.speed2, data.approximate_speed, data.distance)
	if data.certified_speed != null:
		var remaining := _certified_remaining(data.certified_speed, data.distance, finish)
		if not is_nan(remaining):
			return remaining
	return _exact_remaining(data, finish)


static func _exact_remaining(data: InFlight, finish: int) -> float:
	var ms := _Rational.whole(finish)
	var travel2 := _Root.rational(data.speed2.mul(ms.mul(ms)))
	return travel2.remaining(data.range_value, data.distance - data.approximate_speed * finish)


# For the original range and integral motion time only. Do not reassociate or
# fuse these binary64 operations. NAN requests exact midpoint comparisons.
static func _certified_remaining(speed: _Number.CertifiedSpeed, distance: float, finish: int) -> float:
	if finish < 1 or finish >= (1 << 26):
		return NAN
	# Both products fit exactly in 53 bits. Recover the two rounding errors.
	var a := speed.high * finish
	var b := speed.low * finish
	var product := a + b
	var product_error := _sum_residual(a, b, product)
	var difference := distance - product
	var difference_error := _sum_residual(distance, -product, difference)
	var residual := difference_error - product_error
	var correction := speed.correction * finish
	var tail := residual - correction
	# In units of max(distance, product), speed error is below 2^-89
	# and rounding of the low terms costs less than 4 * 2^-98.
	const GUARD := 2.0 ** -80
	var guard := maxf(distance, product) * GUARD
	var lower := tail - guard
	var upper := tail + guard
	var lo := difference + lower
	var hi := difference + upper
	return lo if is_finite(lo) and lo > 0.0 and lo == hi else NAN


# Each coordinate is origin + v * ms / 1000, evaluated in binary64 within
# 3 * 2^-53 * (|origin| + |offset|). Only an uncertain rounding uses exact work.
func _end_position(record: Record, flight: Flight, finish: int) -> Vector2:
	var data := record.flights[flight]
	var origin: Vector2 = flight._state.origin
	var position := Vector2.ZERO
	for axis in 2:
		var offset := (data.vx if axis == 0 else data.vy) * finish / 1000.0
		var value := _Number.certified_single(origin[axis] + offset,
			(absf(origin[axis]) + absf(offset)) * _Segment.Sweep.RELATIVE + _Segment.Sweep.ABSOLUTE)
		if is_nan(value):
			var segment := _segment(record, flight)
			return segment.path.position(segment.one)
		position[axis] = value
	return position


func _finish(record: Record, flight: Flight, reason: String, u: _Root = null, extra := {}) -> Dictionary:
	var state := flight._state
	var end := {"sequence": state.sequence, "source_id": state.source_id, "at_ms": record._now(), "reason": reason}
	if u != null:
		_progress(record, flight, u, reason)
		end.a = record._now() - record.period
		end.b = record._now()
		end.u = u.project()
	else:
		state.last_step_ms = record._now()
		state.remaining_lifetime_ms = maxi(0, record.flights[flight].deadline - record._now())
	if reason == "range":
		state.remaining_range = 0.0
	end.position = state.position
	end.merge(extra)
	state.status = "ended"
	state.end = end
	record.flights.erase(flight)
	return end.duplicate(true)


## After commit_motion in the same tick, consume one earliest still-qualified end.
## A target result includes hit, source and target (the original Member handles).
## The owner may explicitly settle M01 before the next call. Drain to done=true
## before ordinary input. Outside the post-motion dispatch this returns {}.
func next_projectile_contact() -> Dictionary:
	var record := _record()
	if record == null or not record.dispatching or not record.motion_committed or not record._writable():
		return {}
	if not record.draining:
		return {"done": true}
	if not record.invalidations.is_empty():
		return {"done": false, "end": record.invalidations.pop_front()}
	while record.index < record.events.size():
		var event := record.events[record.index]
		record.index += 1
		var flight: Flight = event.flight
		if not record.flights.has(flight):
			continue
		var data := record.flights[flight]
		var extra := {}
		var result := {"done": false}
		if event.reason == "target":
			if not eligible(event.target):
				continue
			extra.target_id = record.entries[event.target].geometry.actor_id
			extra.target_position = event.center.position(event.u)
			result.source = data.source
			result.target = event.target
		elif event.reason == "obstacle":
			extra.obstacle_id = event.obstacle_id
		record.cursor = event.u
		result.end = _finish(record, flight, event.reason, event.u, extra)
		if event.reason == "target":
			result.hit = result.end.duplicate(true)
			result.hit.erase("reason")
		return result
	for flight in record.flights:
		var data := record.flights[flight]
		_progress(record, flight)
		if data.moving:
			data.elapsed += record.period
		data.segment = null
	record.events.clear()
	record.cursor = null
	record.draining = false
	return {"done": true}
