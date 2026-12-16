extends RefCounted

const V = preload("checkpoint_values.gd")
const Segment = preload("projectile_segment.gd")
const MAX_TIME := 0x7fffffffffffffff

var record := CombatWorld.Record.new()
var members := {}
var flights := {}
var _last_grid: int


static func _capture_flight(flight: CombatWorld.Flight, data: CombatWorld.InFlight) -> Dictionary:
	var state := flight._state
	var factions := data.factions.keys()
	factions.sort()
	return {"sequence": str(state.sequence), "source_id": state.source_id, "at_ms": str(state.at_ms),
		"origin": V.components(state.origin), "raw_direction": V.components(data.raw_direction),
		"speed": V.bits(state.speed), "travel_range": V.bits(data.distance),
		"lifetime_ms": str(data.deadline - state.at_ms), "factions": factions, "elapsed_ms": str(data.elapsed),
		"last_step_ms": str(state.last_step_ms), "position": V.components(state.position),
		"remaining_range": V.bits(state.remaining_range), "remaining_lifetime_ms": str(state.remaining_lifetime_ms)}


static func capture(world: CombatWorld.Record) -> Dictionary:
	var obstacles := []
	for obstacle: Dictionary in world.obstacles:
		obstacles.append({"id": obstacle.id, "rect": V.corners(obstacle.rect)})
	var registrations := []
	for entry: CombatWorld.Entry in world.entries.values():
		var g := entry.geometry
		registrations.append({"actor_id": g.actor_id, "registered_ms": str(entry.registered_ms),
			"spawn": V.components(entry.spawn), "position": V.components(g.position),
			"facing": V.components(g.facing), "faction": g.faction,
			"half_extents": V.components(g.half_extents), "hurt_radius": V.bits(g.hurt_radius)})
	var active := []
	for flight in world.flights:
		active.append(_capture_flight(flight, world.flights[flight]))
	return {"opened_ms": str(world.opened_ms), "period_ms": str(world.period),
		"next_due_ms": str(world.clock.next_due_ms()), "bounds": V.corners(world.bounds), "obstacles": obstacles,
		"attack_sequence": str(world.attack_sequence), "flight_sequence": str(world.flight_sequence),
		"members": registrations, "flights": active}


static func next_due(opened: int, now: int, period: int) -> int:
	if opened < 0 or opened > now or period <= 0:
		return -1
	var last := now - ((now - opened) % period)
	if last > MAX_TIME - period or last + period > MAX_TIME - period:
		return -1
	return last + period


func decode(value: Variant, now: int, runtime: CombatRuntime, actors: Dictionary, context: CombatContext) -> bool:
	if not V.row(value, ["opened_ms", "period_ms", "next_due_ms", "bounds", "obstacles",
			"attack_sequence", "flight_sequence", "members", "flights"]):
		return false
	record.opened_ms = V.natural(value.opened_ms)
	record.period = V.natural(value.period_ms)
	record.restored_at = now
	record.restored_due = next_due(record.opened_ms, now, record.period)
	record.attack_sequence = V.natural(value.attack_sequence)
	record.flight_sequence = V.natural(value.flight_sequence)
	if (record.restored_due < 0 or record.restored_due != V.natural(value.next_due_ms)
			or record.attack_sequence < 0 or record.flight_sequence < 0
			or not value.obstacles is Array or not value.members is Array or not value.flights is Array):
		return false
	_last_grid = record.restored_due - record.period
	record.context = context
	record.bounds = V.rectangle(value.bounds)
	record.obstacles = []
	for obstacle: Variant in value.obstacles:
		if not V.row(obstacle, ["id", "rect"]) or not obstacle.id is String:
			return false
		record.obstacles.append({"id": obstacle.id, "rect": V.rectangle(obstacle.rect)})
	if not CombatWorld._valid_layout(record.bounds, record.obstacles):
		return false

	var registered := record.opened_ms
	for row: Variant in value.members:
		var entry := _member(row, runtime, actors)
		if entry == null or entry.registered_ms < registered:
			return false
		registered = entry.registered_ms
	var sequence := 0
	var launched := record.opened_ms
	for row: Variant in value.flights:
		var flight := _flight(row, runtime)
		if flight == null or flight._state.sequence <= sequence or flight._state.at_ms < launched:
			return false
		sequence = flight._state.sequence
		launched = flight._state.at_ms
	return true


func _member(row: Variant, runtime: CombatRuntime, actors: Dictionary) -> CombatWorld.Entry:
	if not V.row(row, ["actor_id", "registered_ms", "spawn", "position", "facing", "faction", "half_extents", "hurt_radius"]):
		return null
	if (not row.actor_id is String or members.has(row.actor_id) or not actors.has(row.actor_id)
			or not row.faction is String or row.faction.strip_edges().is_empty()):
		return null
	var entry := CombatWorld.Entry.new()
	entry.actor = actors[row.actor_id]
	entry.ordinal = row.actor_id.trim_prefix("actor_").to_int()
	entry.registered_ms = V.natural(row.registered_ms)
	if not runtime._bound(record.context, entry.actor) or entry.registered_ms > record.restored_at:
		return null
	entry.spawn = V.vector(row.spawn)
	var position := V.vector(row.position)
	var facing := V.vector(row.facing)
	var half := V.vector(row.half_extents)
	var radius := V.number(row.hurt_radius)
	if (not facing.is_finite() or not facing.is_normalized() or not half.is_finite() or half.x <= 0 or half.y <= 0
			or not is_finite(radius) or radius <= 0 or not position.is_finite()
			or not CombatWorld._fits_layout(record.bounds, record.obstacles, entry.spawn, half, radius)
			or not CombatWorld._fits_after_motion(record.bounds, record.obstacles, position, half, radius)):
		return null
	if (_last_grid == record.opened_ms or entry.registered_ms > _last_grid) and row.position != row.spawn:
		return null
	entry.geometry = {"actor_id": row.actor_id, "position": position, "facing": facing,
		"faction": row.faction, "half_extents": half, "hurt_radius": radius}
	var member := CombatWorld.Member.new()
	member._generation = record.generation
	record.entries[member] = entry
	record.by_actor[entry.actor] = member
	members[row.actor_id] = member
	return entry


func _flight(row: Variant, runtime: CombatRuntime) -> CombatWorld.Flight:
	if not V.row(row, ["sequence", "source_id", "at_ms", "origin", "raw_direction", "speed", "travel_range",
			"lifetime_ms", "factions", "elapsed_ms", "last_step_ms", "position", "remaining_range", "remaining_lifetime_ms"]):
		return null
	var sequence := V.natural(row.sequence)
	var at := V.natural(row.at_ms)
	if (sequence <= 0 or sequence > record.flight_sequence or at > record.restored_at or not V.names(row.factions)
			or not row.source_id is String or not members.has(row.source_id)):
		return null
	var source: CombatWorld.Member = members[row.source_id]
	var entry := record.entries[source]
	if at < entry.registered_ms or not runtime._bound_and_alive(record.context, entry.actor):
		return null
	var flight := CombatWorld.Flight.new()
	var data := CombatWorld._prepare_launch(record, flight, sequence, source, at, V.vector(row.origin),
		V.vector(row.raw_direction), V.number(row.speed), V.number(row.travel_range),
		V.natural(row.lifetime_ms), PackedStringArray(row.factions))
	if data == null or data.deadline <= _last_grid:
		return null

	# Only whole segments move. A deadline past the last grid may already
	# have elapsed at capture time without its end fact having been consumed.
	var state := flight._state
	state.last_step_ms = maxi(at, _last_grid)
	state.remaining_lifetime_ms = data.deadline - state.last_step_ms
	var span := maxi(_last_grid - at, 0)
	var elapsed := span - (span % record.period)
	if (V.natural(row.last_step_ms) != state.last_step_ms or V.natural(row.elapsed_ms) != elapsed
			or V.natural(row.remaining_lifetime_ms) != state.remaining_lifetime_ms):
		return null
	if elapsed > 0:
		# One exact closed segment suffices for fixed solids and range. Target
		# history is unknown. Never invent a contact from a current center.
		var segment := Segment.new(state.origin, data.vx, data.vy, 0, elapsed)
		segment.solids(record.bounds)
		for obstacle: Dictionary in record.obstacles:
			segment.solids(obstacle.rect, obstacle.id)
		segment.cutoff(data.distance, 0, elapsed)
		if not segment.events.is_empty():
			return null
		state.position = segment.path.position(segment.one)
		state.remaining_range = CombatWorld._exact_remaining(data, elapsed)
		data.elapsed = elapsed
	if (not V.vector(row.position).is_finite() or row.position != V.components(state.position)
			or not row.remaining_range is String or row.remaining_range != V.bits(state.remaining_range)):
		return null
	record.flights[flight] = data
	flights[sequence] = flight
	return flight
