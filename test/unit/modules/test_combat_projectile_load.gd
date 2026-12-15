extends GutTest
## S06 projectile scan: discrete-fact equivalence oracle and per-tick load reference.
##
## The equivalence oracle (res://test/oracles/projectile_equivalence.json) stores one
## SHA-256 per seeded scenario. Each hash covers every drained contact (end facts,
## hit facts and target identity) and every flight read() after every tick, with
## floats encoded by their exact binary64 bits. The hashes were recorded by the
## unoptimized implementation at ee34764 with MKIT_PROJECTILE_ORACLE_OUT set.

const ProjectileRoot = preload("res://addons/mkit/modules/combat/simulation/projectile_number.gd").Root
const ORACLE := "res://test/oracles/projectile_equivalence.json"
const ORACLE_BASELINE := "ee34764b2a55fd7f46ecbcc3a45d645b6444db2f"
const ENEMIES := ["enemy"]

var sim: Simulation
var runtime: CombatRuntime
var context: CombatContext
var activation: RefCounted


func _policy(request: Dictionary, _draw: Callable) -> Dictionary:
	return {"success": true, "computed_amount": request.params.x, "critical": false}


func _actor(hp := 10.0) -> CombatRuntime.Actor:
	var cap := StatDefinition.new()
	cap.stat_id = "capacity"
	var actor := runtime.create_actor(context, [cap], {"capacity": 10.0}, "capacity", hp,
		ActorLife.MaxPolicy.KEEP_CURRENT, false)
	assert_true(runtime.bind_actors(context, [actor]))
	return actor


func _setup() -> void:
	sim = Simulation.new(12345, 10000)
	sim.random.create_stream("hits", 777)
	runtime = CombatRuntime.attach(sim, _policy, ["physical"])
	context = runtime.create_context(sim.clock.root_scope, "hits")
	activation = context.begin_activation()


func after_each() -> void:
	if runtime != null:
		assert_true(runtime.close())
		runtime = null
	if sim != null:
		sim.dispose()
		sim = null


# ---------------------------------------------------------------------------
# Canonical fact encoding

static func _bits(value: float) -> String:
	return "%016x" % PackedFloat64Array([value]).to_byte_array().decode_u64(0)


func _encode(value: Variant, names: Dictionary) -> String:
	match typeof(value):
		TYPE_FLOAT:
			return "f" + _bits(value)
		TYPE_VECTOR2:
			return "v(%s,%s)" % [_bits(value.x), _bits(value.y)]
		TYPE_DICTIONARY:
			# Keys mix String and StringName, whose mutual order is not stable. Sort text.
			var keys := {}
			for key in value:
				keys[str(key)] = key
			var ordered: Array = keys.keys()
			ordered.sort()
			var parts := PackedStringArray()
			for key: String in ordered:
				parts.append("%s=%s" % [key, _encode(value[keys[key]], names)])
			return "{" + ",".join(parts) + "}"
		TYPE_ARRAY:
			var parts := PackedStringArray()
			for item in value:
				parts.append(_encode(item, names))
			return "[" + ",".join(parts) + "]"
		TYPE_OBJECT:
			assert_true(names.has(value), "unnamed object in a projectile fact")
			return "o:" + str(names.get(value, "?"))
		_:
			return var_to_str(value)


# ---------------------------------------------------------------------------
# Seeded equivalence scenarios

class Scenario:
	var scenario_seed: int
	var world: CombatWorld
	var origin: CombatWorld.Member
	var members: Array = []
	var actors: Dictionary = {}
	var names: Dictionary = {}
	var flights: Array = []
	var sequence := 0
	var rng := RandomNumberGenerator.new()
	var trace := PackedStringArray()
	var counts := {}
	var settle := false


static func _pick(rng: RandomNumberGenerator, values: Array) -> Variant:
	return values[rng.randi_range(0, values.size() - 1)]


# Mix lattice values, which produce exact ties and tangencies, with arbitrary floats.
static func _coordinate(rng: RandomNumberGenerator, span: float) -> float:
	match rng.randi_range(0, 3):
		0:
			return float(rng.randi_range(int(-span), int(span)))
		1:
			return rng.randi_range(int(-span * 4), int(span * 4)) * 0.25
		_:
			return rng.randf_range(-span, span)


static func _direction(rng: RandomNumberGenerator) -> Vector2:
	match rng.randi_range(0, 4):
		0:
			return _pick(rng, [Vector2.RIGHT, Vector2.LEFT, Vector2.UP, Vector2.DOWN])
		1:
			return Vector2(_pick(rng, [-1, 1]), _pick(rng, [-1, 1]))
		2:
			return Vector2(rng.randi_range(-4, 4), rng.randi_range(-4, 4))
		_:
			# Split a single RNG word into exact, signed binary32 components.
			# This fixture hashes float bits and cannot depend on native sin/cos.
			var word := rng.randi()
			return Vector2((word & 0xffff) - 32768, (word >> 16) - 32768)


func _launch_random(state: Scenario) -> void:
	var rng := state.rng
	if state.members.is_empty() and rng.randf() < 0.5:
		return
	var origin := Vector2(_coordinate(rng, 10), _coordinate(rng, 10))
	var layout := state.world.snapshot()
	var roll := rng.randf()
	if roll < 0.3:
		# Release from a target center or from its hurt circle edge.
		var row: Dictionary = layout.members[rng.randi_range(0, layout.members.size() - 1)]
		origin = row.position + Vector2(row.hurt_radius * _pick(rng, [0.0, 1.0, -1.0]), 0)
	elif roll < 0.45:
		# Release on a closed map or obstacle face, including corners.
		var rect: Rect2 = layout.bounds
		if not layout.obstacles.is_empty() and rng.randf() < 0.6:
			rect = _pick(rng, layout.obstacles).rect
		var along := rng.randf()
		var corner := rng.randf() < 0.2
		if rng.randf() < 0.5:
			origin = Vector2(_pick(rng, [rect.position.x, rect.end.x]),
				_pick(rng, [rect.position.y, rect.end.y]) if corner else rect.position.y + rect.size.y * along)
		else:
			origin = Vector2(_pick(rng, [rect.position.x, rect.end.x]) if corner else rect.position.x + rect.size.x * along,
				_pick(rng, [rect.position.y, rect.end.y]))
	var direction := _direction(rng)
	if direction == Vector2.ZERO:
		direction = Vector2.RIGHT
	var speed: float = _pick(rng, [1000.0, 500.0, 250.0, 125.0, rng.randf_range(10.0, 1500.0)])
	var travel: float = _pick(rng, [30.0, 3.0, 4.75, 2.5, rng.randf_range(0.5, 20.0)])
	var lifetime: int = _pick(rng, [100, 3, 15, 25, rng.randi_range(1, 60)])
	var factions := PackedStringArray(ENEMIES if rng.randf() < 0.85 else [])
	state.sequence += 1
	var release := state.world.launch(state.sequence, state.origin, sim.clock.now_ms, origin, direction,
		speed, travel, lifetime, factions)
	if release.ok:
		state.names[release.flight] = "flight_%d" % state.sequence
		state.flights.append(release.flight)
	else:
		state.sequence -= 1


func _scenario_tick(state: Scenario) -> void:
	var rng := state.rng
	var rows := []
	for member: CombatWorld.Member in state.members:
		if state.world.eligible(member) and rng.randf() < 0.5:
			var delta := Vector2(_coordinate(rng, 2), _coordinate(rng, 2))
			if rng.randf() < 0.3:
				delta = Vector2(_pick(rng, [-1, 0, 1]) * 0.25, _pick(rng, [-1, 0, 1]) * 0.25)
			rows.append({"member": member, "delta": delta, "facing": Vector2.ZERO})
	assert_false(state.world.commit_motion(rows).is_empty())
	var tick := PackedStringArray(["t=%d" % sim.clock.now_ms])
	var event := state.world.next_projectile_contact()
	while event.has("end"):
		tick.append(_encode(event, state.names))
		var reason: String = event.end.reason
		state.counts[reason] = state.counts.get(reason, 0) + 1
		if event.has("hit") and state.settle:
			var hit := context.issue_hit(activation, state.actors[event.source],
				state.actors[event.target], "physical", {"x": 5.0})
			if hit != null:
				tick.append(str(context.submit(hit).status))
		event = state.world.next_projectile_contact()
	assert_eq(event, {"done": true})
	for flight: CombatWorld.Flight in state.flights:
		tick.append(_encode(flight.read(), state.names))
	state.trace.append(";".join(tick))
	for attempt in rng.randi_range(0, 3):
		_launch_random(state)


func _run_scenario(scenario_seed: int, slicing: int) -> Scenario:
	_setup()
	var state := Scenario.new()
	state.scenario_seed = scenario_seed
	state.rng.seed = scenario_seed
	var rng := state.rng
	var bounds := Rect2(-16, -16, 32, 32)
	if rng.randf() < 0.4:
		bounds = Rect2(_pick(rng, [-12.0, -16.0, -12.5]), _pick(rng, [-12.0, -16.0, -9.75]),
			_pick(rng, [24.0, 28.0, 25.5]), _pick(rng, [24.0, 20.0, 26.25]))
	var walls := []
	for i in rng.randi_range(0, 4):
		var rect := Rect2(_coordinate(rng, 10), _coordinate(rng, 10),
			_pick(rng, [0.125, 1.0, 2.0, rng.randf_range(0.05, 3.0)]),
			_pick(rng, [0.125, 1.0, 4.0, rng.randf_range(0.05, 3.0)]))
		if bounds.encloses(rect):
			walls.append({"id": _pick(rng, ["a", "b", "z", "w%d" % i]) + str(i), "rect": rect})
	state.world = context.open_world(bounds, walls, func(_world: CombatWorld) -> bool: return true)
	var source := _actor()
	state.origin = state.world.register(source, "party", Vector2.ZERO, Vector2.RIGHT,
		Vector2(0.125, 0.125), 0.25)
	if state.origin == null:
		# A wall covers the release origin; keep the scenario but without walls.
		walls.clear()
		state.world.close()
		state.world = context.open_world(bounds, walls, func(_world: CombatWorld) -> bool: return true)
		state.origin = state.world.register(source, "party", Vector2.ZERO, Vector2.RIGHT,
			Vector2(0.125, 0.125), 0.25)
	assert_not_null(state.origin)
	state.actors[state.origin] = source
	state.names[state.origin] = "origin"
	state.settle = rng.randf() < 0.5
	for i in rng.randi_range(0, 7):
		var actor := _actor()
		var radius: float = _pick(rng, [0.25, 1.0, 0.5, rng.randf_range(0.05, 2.0)])
		var member := state.world.register(actor, _pick(rng, ["enemy", "enemy", "party"]),
			Vector2(_coordinate(rng, 9), _coordinate(rng, 9)), Vector2.RIGHT, Vector2(0.125, 0.125), radius)
		if member != null:
			state.members.append(member)
			state.actors[member] = actor
			state.names[member] = "member_%d" % i
	assert_true(state.world.install_tick(10, 10, _scenario_tick.bind(state)))
	for attempt in rng.randi_range(1, 4):
		_launch_random(state)
	# Releases between ticks travel only from the next segment start.
	sim.clock.after(3, func(): _launch_random(state))
	var slices: Array = [[10], [5, 5], [3, 7], [1, 9]][slicing]
	for repeat in 9:
		for dt: int in slices:
			sim.clock.advance(dt)
	return state


func _scenario_digest(scenario_seed: int) -> Dictionary:
	var reference: Scenario
	var digest := ""
	for slicing in 2:
		var state := _run_scenario(scenario_seed, slicing * 2 + scenario_seed % 2)
		var text := "\n".join(state.trace)
		if reference == null:
			reference = state
			digest = text.sha256_text()
		else:
			assert_eq(text.sha256_text(), digest, "seed %d differs across clock slicing" % scenario_seed)
		after_each()
	return {"seed": scenario_seed, "sha256": digest, "counts": reference.counts}


func test_s06_discrete_facts_match_unoptimized_oracle() -> void:
	var rows := []
	var totals := {}
	for scenario_seed in range(1, 161):
		var row := _scenario_digest(scenario_seed)
		rows.append(row)
		for reason: String in row.counts:
			totals[reason] = totals.get(reason, 0) + row.counts[reason]
	print("S06 equivalence totals ", totals)
	var out := OS.get_environment("MKIT_PROJECTILE_ORACLE_OUT")
	if not out.is_empty():
		var file := FileAccess.open(out, FileAccess.WRITE)
		file.store_string(JSON.stringify({"version": 1, "recorded_by": OS.get_environment("MKIT_PROJECTILE_ORACLE_SOURCE"),
			"scenarios": rows}, "\t", false) + "\n")
		file.close()
		pass_test("recorded oracle to " + out)
		return
	var fixture: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(ORACLE))
	assert_eq(fixture.recorded_by, ORACLE_BASELINE)
	assert_eq(fixture.scenarios.size(), rows.size())
	for i in mini(rows.size(), fixture.scenarios.size()):
		var expected: Dictionary = fixture.scenarios[i]
		assert_eq(int(expected.seed), rows[i].seed)
		assert_eq(expected.sha256, rows[i].sha256, "seed %d discrete facts changed" % rows[i].seed)
	# Every end reason must actually be exercised by the oracle.
	for reason in ["target", "obstacle", "boundary", "range", "lifetime"]:
		assert_gt(totals.get(reason, 0), 0, "oracle exercises " + reason)


# ---------------------------------------------------------------------------
# Load reference

class Load:
	var world: CombatWorld
	var origin: CombatWorld.Member
	var targets: Array = []
	var flights := 0
	var active := 0
	var sequence := 0
	var rng := RandomNumberGenerator.new()
	var factions := PackedStringArray(ENEMIES)
	var ends := {}
	var short_range := false
	var short_flight: CombatWorld.Flight
	var tick := 0


func _load_tick(state: Load) -> void:
	var rows := []
	state.tick += 1
	for i in state.targets.size():
		var angle := (state.tick + i * 7) * 0.05
		rows.append({"member": state.targets[i], "delta": Vector2(cos(angle), sin(angle)) * 0.04, "facing": Vector2.ZERO})
	assert_false(state.world.commit_motion(rows).is_empty())
	var event := state.world.next_projectile_contact()
	while event.has("end"):
		state.active -= 1
		var reason: String = event.end.reason
		state.ends[reason] = state.ends.get(reason, 0) + 1
		if state.short_range:
			assert_eq(reason, "range")
			assert_eq(event.end.position, Vector2(3, 0))
			assert_eq(_bits(state.short_flight.read().remaining_range), "0000000000000000")
		event = state.world.next_projectile_contact()
	assert_eq(event, {"done": true})
	_load_refill(state)


func _load_refill(state: Load) -> void:
	while state.active < state.flights:
		state.sequence += 1
		var release: Dictionary
		if state.short_range:
			release = state.world.launch(state.sequence, state.origin, sim.clock.now_ms, Vector2.ZERO,
				Vector2.RIGHT, 1000.0, 3.0, 100, PackedStringArray())
			state.short_flight = release.flight
		else:
			release = state.world.launch(state.sequence, state.origin, sim.clock.now_ms, Vector2.ZERO,
				Vector2.from_angle(state.rng.randf() * TAU), 12.0, 30.0, 5000, state.factions)
		assert_true(release.ok)
		state.active += 1


func _measure(flights: int, targets: int, samples: int, short_range := false) -> Dictionary:
	_setup()
	var state := Load.new()
	state.rng.seed = 2026
	state.flights = flights
	state.short_range = short_range
	var walls := [] if short_range else [{"id": "n", "rect": Rect2(-2, -30, 4, 2)}, {"id": "s", "rect": Rect2(-2, 28, 4, 2)}]
	state.world = context.open_world(Rect2(-40, -40, 80, 80), walls)
	state.origin = state.world.register(_actor(), "party", Vector2.ZERO, Vector2.RIGHT, Vector2(0.5, 0.5), 0.5)
	for i in targets:
		var position := Vector2((i % 8) * 8 - 28, (i >> 3) * 16 - 24 + (i % 2) * 4)
		var member := state.world.register(_actor(), "enemy", position, Vector2.LEFT, Vector2(0.5, 0.5), 0.75)
		assert_not_null(member)
		state.targets.append(member)
	assert_true(state.world.install_tick(10, 10, _load_tick.bind(state)))
	_load_refill(state)
	for i in 20:
		sim.clock.advance(10)
	var warmup_ends := state.ends
	state.ends = {}
	var ticks := PackedInt64Array()
	var total := 0
	for i in samples:
		var start := Time.get_ticks_usec()
		sim.clock.advance(10)
		var elapsed := Time.get_ticks_usec() - start
		ticks.append(elapsed)
		total += elapsed
	var ordered := ticks.duplicate()
	ticks.sort()
	var result := {"flights": flights, "targets": targets, "samples": samples, "ends": state.ends,
		"short_range": short_range, "warmup_ends": warmup_ends, "ticks": state.tick,
		"launches": state.sequence, "active": state.active, "mean_us": float(total) / samples,
		"p50": ticks[int(samples * 0.50) - 1], "p95": ticks[int(samples * 0.95) - 1],
		"p99": ticks[int(samples * 0.99) - 1], "max": ticks[-1]}
	assert_eq(state.tick, samples + 20)
	assert_eq(state.active, flights)
	var ended := 0
	for count: int in warmup_ends.values() + state.ends.values():
		ended += count
	assert_eq(state.sequence, flights + ended)
	if OS.has_environment("MKIT_PROJECTILE_LOAD_SAMPLES"):
		result.raw_us = ordered
	print("S06 projectile load (us) ", JSON.stringify(result))
	after_each()
	return result


func test_s06_projectile_load_reference(shape = use_parameters([[16, 32], [16, 0], [1, 32], [0, 32]])) -> void:
	var samples := int(OS.get_environment("MKIT_PROJECTILE_LOAD_SAMPLES")) if OS.has_environment("MKIT_PROJECTILE_LOAD_SAMPLES") else 200
	var result := _measure(shape[0], shape[1], samples)
	assert_eq(result.samples, samples)


func test_s06_projectile_load_short_range() -> void:
	var result := _measure(1, 0, 100, true)
	assert_eq(result.warmup_ends, {"range": 20})
	assert_eq(result.ends, {"range": 100})


func test_seeded_rounding_certifies_adjacent_cells_and_exact_ties() -> void:
	for single: bool in [false, true]:
		var first := 0x3f800000 if single else 0x3ff0000000000000
		for offset in 2:
			var lower := first + offset
			var midpoint := ProjectileRoot._midpoint(lower, single)
			var compare := func(sample: Variant) -> int: return midpoint.sub(sample).n.signum
			var bits := PackedByteArray()
			bits.resize(8)
			bits.encode_s64(0, lower + (lower & 1))
			var expected := bits.decode_float(0) if single else bits.decode_double(0)
			for displacement: int in [-2, 0, 1, 3, 32]:
				bits.encode_s64(0, lower + displacement)
				var guess := bits.decode_float(0) if single else bits.decode_double(0)
				assert_eq(ProjectileRoot._rounded_positive(compare, single, guess), expected)
