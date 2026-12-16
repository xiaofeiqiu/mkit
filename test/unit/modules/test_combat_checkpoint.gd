extends GutTest

const MAP := Rect2(-16, -16, 48, 48)
const HALF := Vector2(0.125, 0.125)
const TYPES := ["physical", "magic"]
const ADD := ActorLife.MaxPolicy.ADD_MAX_INCREASE
const KEEP := ActorLife.MaxPolicy.KEEP_CURRENT
const Op = StatModifierDefinition.Operation

# One owner per side. The tick records the actual public receipts, exact
# per-step observations, contact order and any resulting settlements.
class Run:
	var sim: Simulation
	var parent: TaskScope
	var runtime: CombatRuntime
	var context: CombatContext
	var world: CombatWorld
	var actors := {}
	var members := {}
	var flights := {}
	var activations := {}
	var trace := []
	var ends := []
	var settlements := []
	var motion := []
	var settle := false
	var reject_damage := false
	var policy_probe: Callable
	var drain_probe: Callable
	var callbacks := 0

	func policy(request: Dictionary, _draw: Callable) -> Dictionary:
		callbacks += 1
		if reject_damage:
			return {"success": false, "reason": "retry"}
		if policy_probe.is_valid():
			policy_probe.call()
		return {"success": true, "computed_amount": request.params.amount, "critical": false}

	func gate(_world: CombatWorld) -> bool:
		callbacks += 1
		return false

	func start(obstacles: Array, guarded: bool, opened: int, budget: int) -> void:
		sim = Simulation.new(97, budget)
		sim.random.create_stream("hits", 139)
		sim.clock.advance(opened)
		parent = sim.clock.root_scope.child()
		runtime = CombatRuntime.attach(sim, policy, TYPES)
		context = runtime.create_context(parent, "hits")
		world = context.open_world(MAP, obstacles, gate if guarded else Callable())

	func prepare(data: Dictionary) -> void:
		sim = Simulation.new(data.seed.to_int(), 1)
		sim.ids.from_save_data(data.ids)
		sim.random.from_save_data(data.streams)
		sim.clock.advance(data.time_ms.to_int())
		parent = sim.clock.root_scope.child()

	func restore(data: Dictionary) -> Dictionary:
		var result := CombatRuntime.restore_checkpoint(sim, parent, policy, TYPES,
			gate if data.guarded else Callable(), data)
		if result.ok:
			runtime = result.runtime
			context = result.context
			world = result.world
			actors = result.actors
			members = result.members
			flights = result.flights
			activations = result.activations
		return result

	func export_data() -> Dictionary:
		return runtime.export_checkpoint(world, activations)

	func add(hp := 10.0, base := 10.0, max_policy := KEEP, persistent := false,
			bind := true, extra: Array[StatDefinition] = []) -> CombatRuntime.Actor:
		var cap := StatDefinition.new()
		cap.stat_id = "cap"
		var defs: Array[StatDefinition] = [cap]
		defs.append_array(extra)
		var actor := runtime.create_actor(null if persistent else context, defs, {"cap": base}, "cap", hp, max_policy, true)
		actors[actor.id()] = actor
		if bind:
			runtime.bind_actors(context, [actor])
		return actor

	func register(id: String, at := Vector2.ZERO, facing := Vector2.RIGHT, radius := 0.25) -> CombatWorld.Member:
		var member := world.register(actors[id], "ally" if id == "actor_1" else "enemy", at, facing, HALF, radius)
		members[id] = member
		return member

	func launch(seq := 7, origin := Vector2.ZERO, direction := Vector2.RIGHT, speed := 125.0,
			distance := 8.0, life := 70, enemies := true) -> Dictionary:
		var result := world.launch(seq, members.actor_1, sim.clock.now_ms, origin, direction, speed,
			distance, life, PackedStringArray(["enemy"] if enemies else []))
		if result.ok:
			flights[seq] = result.flight
		return result

	func issue(id := "actor_2", amount := 10.0) -> CombatRuntime.Hit:
		return context.issue_hit(activations.cast, actors.actor_1, actors[id], "physical", {"amount": amount})

	func inspect() -> Array:
		return [sim.clock.now_ms, sim.clock.next_due_ms(), sim.clock.root_scope.pending_count(),
			sim.ids.to_save_data(), sim.random.to_save_data(), sim.events.get_subscription_count(),
			sim.events.recent_events.size(), parent._children.duplicate(), callbacks]

	func tick() -> void:
		callbacks += 1
		trace.append(world.commit_motion(motion))
		motion.clear()
		if drain_probe.is_valid():
			drain_probe.call()
		var contact := world.next_projectile_contact()
		while contact.has("end"):
			ends.append(contact.end)
			trace.append(contact.end)
			if contact.has("hit"):
				trace.append(contact.hit)
				if settle:
					var hit := issue(contact.hit.target_id)
					var result := context.submit(hit)
					settlements.append(result)
					trace.append(result)
					trace.append(context.submit(hit))
			contact = world.next_projectile_contact()
		trace.append(contact)
		trace.append(world.snapshot())
		for flight: CombatWorld.Flight in flights.values():
			trace.append(flight.read())
		trace.append(sim.ids.to_save_data())
		trace.append(sim.random.to_save_data())

	func close() -> void:
		if runtime != null:
			runtime.close()
		if sim != null:
			sim.dispose()
		policy_probe = Callable()
		drain_probe = Callable()


var _runs: Array[Run] = []


func after_each() -> void:
	for run in _runs:
		run.close()
	_runs.clear()


func _new_run() -> Run:
	var run := Run.new()
	_runs.append(run)
	return run


func _start(obstacles := [], guarded := false, first := 10, opened := 0, budget := 1) -> Run:
	var run := _new_run()
	run.start(obstacles, guarded, opened, budget)
	if first > 0:
		assert_true(run.world.install_tick(10, first, run.tick))
	return run


func _source(obstacles := [], guarded := false, first := 10, opened := 0) -> Run:
	var run := _start(obstacles, guarded, first, opened)
	run.add()
	assert_not_null(run.register("actor_1"))
	return run


func _json_values(value: Variant) -> Variant:
	if value is Dictionary or value is Array:
		var keys: Array = value.keys() if value is Dictionary else range(value.size())
		for key: Variant in keys:
			value[key] = _json_values(value[key])
	if value is float:
		return SaveData.read_int(value)
	return value


func _capture(run: Run) -> Dictionary:
	run.sim.clock.pause(&"capture")
	var before := run.inspect()
	var result := run.export_data()
	assert_true(result.ok, str(result.get("reason", "")))
	assert_eq(run.inspect(), before)
	var data: Dictionary = _json_values(JSON.parse_string(JSON.stringify(result.data)))
	assert_eq(data, result.data)
	assert_eq(CombatRuntime.validate_checkpoint(data), {"ok": true})
	return data


func _restored(data: Dictionary) -> Run:
	var run := _new_run()
	run.prepare(data)
	var stream := run.sim.random.stream("hits")
	assert_true(run.restore(data).ok)
	assert_same(run.sim.random.stream("hits"), stream)
	assert_eq(run.callbacks, 0)
	assert_eq(run.sim.clock.root_scope.pending_count(), 0)
	assert_eq(run.sim.events.get_subscription_count(), 0)
	assert_eq(run.sim.events.recent_events.size(), 0)
	var delay: int = data.world.next_due_ms.to_int() - run.sim.clock.now_ms
	assert_true(run.world.install_tick(data.world.period_ms.to_int(), delay, run.tick))
	assert_eq(run.sim.clock.root_scope.pending_count(), 1)
	assert_eq(run.sim.clock.next_due_ms(), data.world.next_due_ms.to_int())
	run.sim.clock.pause(&"capture")
	assert_eq(run.export_data(), {"ok": true, "data": data})
	return run


# All schedules see the same commands at the same T, regardless of the
# advance partition. No checkpoint is used to generate the expected facts.
func _resume(source: Run, data: Dictionary, until: int, inputs := Callable()) -> void:
	var copies: Array[Run] = [_restored(data), _restored(data), _restored(data)]
	source.trace.clear()
	source.ends.clear()
	source.settlements.clear()
	var span := until - source.sim.clock.now_ms
	for run: Run in [source, copies[0], copies[1], copies[2]]:
		run.settle = source.settle
		run.sim.clock.resume(&"capture")
		if inputs.is_valid():
			run.trace.append(inputs.call(run))
		var steps := [span]
		if run == copies[1]:
			steps.resize(span)
			steps.fill(1)
		elif run == copies[2]:
			steps.clear()
			var remaining := span
			while remaining > 0:
				var step := mini(remaining, [3, 16, 1, 11][steps.size() % 4])
				steps.append(step)
				remaining -= step
		for step: int in steps:
			assert_eq(run.sim.clock.advance(step), step)
		assert_eq(run.sim.clock.now_ms, until)
		assert_eq(run.trace, source.trace)
		assert_eq(run.ends, source.ends)
		assert_eq(run.settlements, source.settlements)
		assert_eq(run.export_data(), source.export_data())


func test_c1_registration_time(mode = use_parameters(["original", "replace", "late", "grid"])) -> void:
	var run := _source()
	run.add()
	if mode in ["original", "replace"]:
		assert_not_null(run.register("actor_2", Vector2(4.5, 0)))
	assert_true(run.launch().ok)
	run.sim.clock.advance(30 if mode == "grid" else 33)
	if mode == "replace":
		assert_true(run.world.remove(run.members.actor_2))
	if mode != "original":
		assert_not_null(run.register("actor_2", Vector2(4.5, 0)))
	if mode == "grid":
		run.sim.clock.advance(3)
	var data := _capture(run)
	assert_eq(data.world.next_due_ms, "40")
	assert_eq(data.world.members[1].registered_ms, "0" if mode == "original" else ("30" if mode == "grid" else "33"))
	_resume(run, data, 80)
	var hit: bool = mode in ["original", "grid"]
	assert_eq(run.ends.size(), 1)
	var end: Dictionary = run.ends[0]
	assert_eq(end.reason, "target" if hit else "range")
	assert_eq(end.u, 0.4)
	assert_eq(end.at_ms, 40 if hit else 70)
	assert_eq(end.position, Vector2(4.25 if hit else 8.0, 0))
	assert_eq(end.get("target_id", ""), "actor_2" if hit else "")


func test_c2_deadline_and_first_moving_segment(mode = use_parameters(["8", "9", "5ms", "long", "boundary"])) -> void:
	var run := _source()
	var boundary: bool = mode == "boundary"
	if not boundary:
		run.sim.clock.advance(5)
	var life := 3 if mode in ["8", "9"] else (5 if mode == "5ms" else 70)
	var origin := Vector2(0, -16) if boundary else Vector2.ZERO
	assert_true(run.launch(7, origin, Vector2.RIGHT, 125.0, 8.0, life, false).ok)
	if not boundary:
		run.sim.clock.advance(3 if mode == "8" else 4)
	var data := _capture(run)
	var row: Dictionary = data.world.flights[0]
	assert_eq(row.elapsed_ms, "0")
	assert_eq(row.last_step_ms, "0" if boundary else "5")
	assert_eq(row.remaining_lifetime_ms, str(life))
	assert_eq(row.position, row.origin)
	_resume(run, data, 10)
	if mode == "long":
		assert_eq(run.flights[7].read().position, Vector2.ZERO)
		_resume(run, _capture(run), 20)
		assert_eq(run.flights[7].read().position, Vector2(1.25, 0))
		return
	assert_eq(run.ends.size(), 1)
	assert_eq(run.ends[0].reason, "boundary" if boundary else "lifetime")
	assert_eq(run.ends[0].u, 0.0 if boundary else (1.0 if life == 5 else 0.8))
	assert_eq(run.ends[0].position, origin)
	assert_eq(_capture(run).world.flights, [])


func test_c3_wall_and_diagonal(t = use_parameters([10, 13])) -> void:
	var run := _source()
	run.add()
	var target := run.register("actor_2", Vector2(4.5, 0), Vector2.ONE)
	run.motion.append({"member": target, "delta": Vector2(31, 0), "facing": Vector2.ZERO})
	assert_true(run.launch(7, Vector2.ZERO, Vector2(5, 9), 125, 8, 70, false).ok)
	run.sim.clock.advance(t)
	assert_eq(run.world.snapshot().members[1].position, Vector2(31.875, 0))
	var data := _capture(run)
	var member: Dictionary = data.world.members[1]
	assert_eq(member.facing, ["3f3504f3", "3f3504f3"])
	var bad := data.duplicate(true)
	bad.world.members[1].spawn = member.position
	assert_eq(CombatRuntime.validate_checkpoint(bad), {"ok": false, "reason": "invalid_value"})
	_resume(run, data, 20)
	assert_eq(run.export_data().data.world.flights[0].position, ["3f9b67de", "400bdd7b"])
	assert_eq(run.flights[7].read().remaining_range, 5.5)


func _modifier(id := "gear", value := 5.0, operation := Op.FLAT_ADD, stat := "cap") -> StatModifier:
	var m := StatModifier.new()
	m.source_id = id
	m.modifier_id = "bonus"
	m.stat_id = stat
	m.value = value
	m.operation = operation
	return m


func _optional(id: String, default_value := -0.0) -> StatDefinition:
	var d := StatDefinition.new()
	d.stat_id = id
	d.required = false
	d.default_value = default_value
	d.min_value = -1.0
	d.min_inclusive = false
	d.max_value = 10.0
	d.max_policy = StatDefinition.BoundaryPolicy.CLAMP
	return d


func test_c4_sources_life_and_lifetime() -> void:
	var run := _start()
	for policy: int in [ADD, KEEP, ADD]:
		var actor := run.add(0.0 if run.actors.size() == 2 else 7.0, 10.0, policy)
		assert_eq(run.context.apply_stats(actor, {}, {"gear": [_modifier()]}).status, "COMMITTED")
	var baseline := run.add()
	var multiplied := run.add(5.0, 5.0)
	assert_eq(run.context.apply_stats(multiplied, {}, {"gear": [_modifier("gear", 2.0, Op.PERCENT_MULTIPLY)]}).status, "COMMITTED")
	assert_eq(run.context.read_actor(baseline).max_hp, run.context.read_actor(multiplied).max_hp)
	var data := _capture(run)
	_resume(run, data, 10, func(side: Run):
		var changes := []
		for i in 5:
			var actor: CombatRuntime.Actor = side.actors["actor_%d" % (i + 1)]
			var before := side.context.read_actor(actor)
			assert_eq(before.current_hp, [12.0, 7.0, 0.0, 10.0, 5.0][i])
			assert_eq(before.max_hp, 15.0 if i < 3 else 10.0)
			var changed := side.context.apply_stats(actor, {}, {"gear": []})
			assert_eq(changed.status, "NO_CHANGE" if i == 3 else "COMMITTED")
			var after := side.context.read_actor(actor)
			assert_eq(after.current_hp, [10.0, 7.0, 0.0, 10.0, 5.0][i])
			assert_eq(after.max_hp, 5.0 if i == 4 else 10.0)
			changes.append(changed)
		return changes)


func test_c4_optional_domain_signed_zero_and_full_modifier_order() -> void:
	var run := _start()
	var actor := run.add(8.0, 10.0, KEEP, false, true,
		[_optional("z"), _optional("a"), _optional("n", 9.0), _optional("tiny", PackedInt64Array([1]).to_byte_array().decode_double(0))])
	assert_eq(run.context.apply_stats(actor, {}, {"old": [_modifier("old", 1.0, Op.FLAT_ADD, "a")]}).status, "COMMITTED")
	assert_eq(run.context.apply_stats(actor, {}, {"old": []}).status, "COMMITTED")
	var early := _modifier("Z", 2.0, Op.FLAT_ADD, "n")
	early.priority = -9223372036854775807 - 1
	early.restored_by_owner = true
	early.remaining_duration = PackedInt64Array([1 << 63]).to_byte_array().decode_double(0)
	early.tags = ["tag", "", "tag"]
	var late := _modifier("A", 2.0, Op.FLAT_ADD, "n")
	late.priority = 9223372036854775807
	assert_eq(run.context.apply_stats(actor, {}, {"A": [late], "Z": [early]}).status, "COMMITTED")
	var data := _capture(run)
	var row: Dictionary = data.actors[0]
	assert_eq(row.stats[1].stat_id, "z")
	assert_eq(row.stats[1].effective, "8000000000000000")
	assert_eq(row.stats[2].base, "8000000000000000")
	assert_eq(row.stats[2].effective, "0000000000000000")
	assert_eq(row.stats[4].effective, "0000000000000001")
	assert_eq(row.modifiers[0].priority, "-9223372036854775808")
	assert_eq(row.modifiers[1].priority, "9223372036854775807")
	assert_eq(row.modifiers[0].tags, ["tag", "", "tag"])
	assert_true(row.modifiers[0].restored_by_owner)
	assert_eq(row.modifiers[0].remaining_duration, "8000000000000000")
	_resume(run, data, 10, func(side: Run):
		var a: CombatRuntime.Actor = side.actors.actor_1
		assert_eq(side.context.read_actor(a).stats.n, 10.0)
		assert_eq(side.context.apply_stats(a, {"n": -1.0}, {}).status, "REJECTED")
		var result := side.context.apply_stats(a, {}, {"Z": [], "A": []})
		assert_eq(side.context.read_actor(a).stats.n, 9.0)
		return result)


func test_c4_retirement_and_high_water() -> void:
	var run := _start()
	for persistent: bool in [true, false]:
		for bound: bool in [true, false]:
			run.add(7.0, 10.0, KEEP, persistent, bound)
	assert_true(run.runtime.retire_actor(run.add()))
	run.actors.erase("actor_5")
	var data := _capture(run)
	assert_eq(data.ids.actor, 5)
	assert_eq(data.actors.size(), 4)
	_resume(run, data, 10, func(side: Run):
		assert_eq(side.add().id(), "actor_6")
		assert_eq(side.context.read_actor(side.actors.actor_2), {})
		assert_eq(side.context.read_actor(side.actors.actor_4), {})
		return side.context.read_actor(side.actors.actor_3))
	for side in _runs:
		assert_true(side.runtime.retire_context(side.context))
		assert_eq(side.parent.pending_count(), 0)
		for id: String in side.actors:
			if id in ["actor_1", "actor_2"]:
				assert_eq(side.runtime.read_actor(side.actors[id]).current_hp, 7.0)
			else:
				assert_eq(side.runtime.read_actor(side.actors[id]), {})
		var next := side.runtime.create_context(side.parent, "hits")
		assert_true(side.runtime.bind_actors(next, [side.actors.actor_1, side.actors.actor_2]))


func test_c5_cursors_and_receipts() -> void:
	var run := _start([], true)
	var actor := run.add(7, 10, ADD)
	run.sim.random.create_stream("unused", -90)
	run.sim.random.create_stream(" ", 51)
	assert_eq(run.context.apply_stats(actor, {}, {"gear": [_modifier()]}).status, "COMMITTED")
	run.sim.clock.advance(33)
	assert_eq(run.sim.random.stream("hits").randi(), 2584091752)
	var data := _capture(run)
	assert_eq(data.ids, {"actor": 1, "operation": 1, "event": 1})
	assert_eq(data.streams.hits, {"seed": "139", "state": "-6735593892939457332"})
	assert_eq(data.seed, "97")
	assert_true(data.guarded)
	_resume(run, data, 55, func(side: Run):
		assert_eq(side.sim.random.stream("hits").randi(), 3948291340)
		var result := side.context.heal(side.actors.actor_1, side.actors.actor_1, 1.0)
		assert_eq(result.operation_id, "operation_2")
		assert_eq(result.event_ids, ["event_2", "event_3"])
		assert_eq(result.after, 13.0)
		return result)


func test_c5_live_activations_hits_and_dead_registration() -> void:
	var run := _source()
	run.add()
	run.register("actor_2", Vector2(5, 0))
	run.activations["cast"] = run.context.begin_activation()
	run.activations["cleanup"] = run.context.begin_activation()
	run.activations["B"] = run.context.begin_activation()
	var original := run.issue("actor_2", 0.0)
	assert_eq(run.context.submit(original).hit_id, "hit_1")
	original = null
	var data := _capture(run)
	assert_eq(data.activation_keys, ["B", "cast", "cleanup"])
	_resume(run, data, 10, func(side: Run):
		var hit := side.issue()
		var result := side.context.submit(hit)
		assert_eq(result.hit_id, "hit_2")
		assert_eq(result.event_ids, ["event_2", "event_3", "event_4"])
		assert_eq(result.receipts.map(func(r): return r.event_type), ["hit_resolved", "damage_applied", "entity_died"])
		var retry := side.context.submit(hit)
		assert_eq(retry.status, "DUPLICATE")
		assert_eq(retry.receipts, [])
		assert_true(side.context.end_activation(side.activations.cast))
		side.activations.erase("cast")
		assert_eq(side.context.submit(hit).status, "REJECTED")
		return result)
	var dead := _capture(run)
	assert_eq(dead.world.members.size(), 2)
	assert_eq(dead.activation_keys, ["B", "cleanup"])
	var fresh := _restored(dead)
	assert_false(fresh.world.eligible(fresh.members.actor_2))
	assert_null(fresh.context.issue_hit(fresh.activations.cleanup, fresh.actors.actor_2, fresh.actors.actor_1, "physical", {}))
	assert_true(fresh.context.end_activation(fresh.activations.cleanup))


func _judge(run: Run, sequence: int) -> Dictionary:
	return run.world.judge_attack(sequence, run.members.actor_1, run.sim.clock.now_ms,
		Vector2.ZERO, Vector2.RIGHT, {"kind": "circle", "radius": 1.0}, ["enemy"])


func test_c6_attack_and_flight_watermarks() -> void:
	var run := _source([], false, 10, 5)
	assert_eq(_judge(run, 9).facts, [])
	assert_true(run.launch().ok)
	assert_true(run.launch(11).ok)
	assert_eq(run.world.cancel(run.flights[11], 5).reason, "cancelled")
	run.flights.erase(11)
	run.sim.clock.advance(13)
	var data := _capture(run)
	assert_eq(data.world.opened_ms, "5")
	assert_eq(data.world.next_due_ms, "25")
	assert_eq(data.world.attack_sequence, "9")
	assert_eq(data.world.flight_sequence, "11")
	_resume(run, data, 37, func(side: Run):
		assert_eq(side.flights.keys(), [7])
		assert_eq(_judge(side, 9), {})
		assert_eq(side.launch(11), {"ok": false, "reason": "invalid_sequence"})
		assert_eq(_judge(side, 10).sequence, 10)
		assert_true(side.launch(12).ok)
		var removed: CombatWorld.Member = side.members.actor_1
		assert_true(side.world.remove(removed))
		assert_false(side.world.remove(removed))
		assert_not_same(side.register("actor_1"), removed)
		for seq in [7, 12]:
			assert_eq(side.flights[seq].read().end.reason, "source_invalid")
			assert_eq(side.world.cancel(side.flights[seq], 18), {})
		assert_eq(side.export_data().data.world.flights, [])
		return [side.flights[7].read(), side.flights[12].read()])


func test_c6_numeric_order_and_exact_ties(mode = use_parameters(["retarget", "solid", "ulp", "range"])) -> void:
	var obstacles := []
	if mode == "solid":
		for id: String in ["wall_B", "wall_A"]:
			obstacles.append({"id": id, "rect": Rect2(4.75, -1, 0.125, 2)})
	var run := _source(obstacles)
	for unused in 9:
		run.add()
	assert_not_null(run.register("actor_10", Vector2(5, 0), Vector2.RIGHT, PackedInt64Array([0x3ff0000000000001]).to_byte_array().decode_double(0) if mode == "ulp" else 0.25))
	assert_not_null(run.register("actor_2", Vector2(5, 0), Vector2.RIGHT, 1.0 if mode == "ulp" else 0.25))
	run.activations["cast"] = run.context.begin_activation()
	run.settle = true
	assert_true(run.launch(1, Vector2.ZERO, Vector2.RIGHT, 1000, 4.75, 100, mode != "range").ok)
	if mode in ["retarget", "range"]:
		assert_true(run.launch(2, Vector2.ZERO, Vector2.RIGHT, 1000, 4.75).ok)
	run.sim.clock.advance(5)
	_resume(run, _capture(run), 20)
	var ends := run.ends
	match mode:
		"retarget":
			assert_eq(ends.map(func(e): return [e.sequence, e.target_id, e.u]), [[1, "actor_2", 0.475], [2, "actor_10", 0.475]])
			assert_eq(run.settlements.map(func(r): return r.hit_id), ["hit_1", "hit_2"])
			assert_true(run.settlements.all(func(r): return r.lethal and r.receipts.size() == 3))
		"solid":
			assert_eq([ends.size(), ends[0].reason, ends[0].obstacle_id, ends[0].u], [1, "obstacle", "wall_A", 0.475])
			assert_eq(run.settlements, [])
		"ulp":
			assert_eq([ends.size(), ends[0].target_id, ends[0].position], [1, "actor_10", Vector2(4, 0)])
		"range":
			assert_eq(ends.map(func(e): return [e.sequence, e.reason, e.u]), [[1, "range", 0.475], [2, "target", 0.475]])
			assert_eq(ends[1].target_id, "actor_2")


func _refuse(run: Run, reason: String, mapping: Variant = null) -> void:
	var before := run.inspect()
	var snapshot := run.world.snapshot()
	var issued := run.runtime._issued.keys()
	var tokens := run.runtime._contexts[run.context].activations.keys() if run.runtime._contexts.has(run.context) else []
	var result := run.runtime.export_checkpoint(run.world, run.activations if mapping == null else mapping)
	assert_eq(result, {"ok": false, "reason": reason})
	assert_eq(run.inspect(), before)
	assert_eq(run.world.snapshot(), snapshot)
	assert_eq(run.runtime._issued.keys(), issued)
	if run.runtime._contexts.has(run.context):
		assert_eq(run.runtime._contexts[run.context].activations.keys(), tokens)


func test_c7_reentrant_operations_and_hit_retention() -> void:
	var run := _source()
	run.add()
	run.activations["cast"] = run.context.begin_activation()
	var hit := run.issue("actor_2", 1.0)
	_refuse(run, "outstanding_hit", {})
	var probed := []
	run.policy_probe = func():
		_refuse(run, "busy")
		probed.append("policy")
	assert_true(run.context.subscribe("*", func(_e: DomainEvent):
		_refuse(run, "busy")
		probed.append("event")))
	assert_eq(run.context.submit(hit).status, "COMMITTED")
	_refuse(run, "outstanding_hit")
	assert_eq(run.context.submit(hit).status, "DUPLICATE")
	hit = null
	assert_true(run.export_data().ok)
	assert_true(run.launch().ok)
	run.drain_probe = func():
		_refuse(run, "busy")
		probed.append("drain")
	assert_true(run.sim.clock.connect_advance_completed(func():
		_refuse(run, "busy")
		probed.append("handoff")))
	assert_eq(run.sim.clock.advance(10), 10)
	assert_eq(probed, ["policy", "event", "event", "drain", "handoff"])
	assert_true(run.export_data().ok)
	# Isolate pure bus publication from Runtime's own write lock.
	assert_true(run.sim.events.emit_event("external"))
	assert_eq(probed.back(), "event")
	assert_true(run.export_data().ok)


func test_c7_activation_bijection_and_foreign_world() -> void:
	var run := _source()
	var other := _source()
	var a := run.context.begin_activation()
	var b := run.context.begin_activation()
	var stale := run.context.begin_activation()
	assert_true(run.context.end_activation(stale))
	for bad: Dictionary in [{"a": a}, {"a": a, "b": a}, {"a": a, "b": stale},
			{"a": a, "b": other.context.begin_activation()}, {"a": a, "  ": b}, {"a": a, &"b": b}]:
		_refuse(run, "invalid_activations", bad)
	run.activations = {"b": b, "a": a}
	assert_eq(run.export_data().data.activation_keys, ["a", "b"])
	assert_eq(run.runtime.export_checkpoint(other.world, {}), {"ok": false, "reason": "inactive"})
	assert_eq(run.runtime.export_checkpoint(null, {}), {"ok": false, "reason": "inactive"})


class DerivedDefinition extends StatDefinition:
	var probes := 0

	func contains(value: float) -> bool:
		probes += 1
		return super.contains(value)


class DerivedModifier extends StatModifier:
	var probes := 0

	func copy() -> StatModifier:
		probes += 1
		return self


func test_c7_reject_stat_overrides_before_dispatch() -> void:
	var run := _start()
	var d := DerivedDefinition.new()
	d.stat_id = "cap"
	var actor := run.runtime.create_actor(run.context, [d], {"cap": 10}, "cap", 7, KEEP, false)
	var stored: DerivedDefinition = run.runtime._actors[actor].stats._definitions.cap
	var before := stored.probes
	_refuse(run, "unsupported")
	assert_eq(stored.probes, before)
	assert_true(run.runtime.retire_actor(actor))
	assert_true(run.export_data().ok)
	var m := DerivedModifier.new()
	m.modifier_id = "id"
	m.stat_id = "cap"
	m.source_id = "gear"
	assert_eq(run.context.apply_stats(run.add(), {}, {"gear": [m]}).status, "COMMITTED")
	before = m.probes
	_refuse(run, "unsupported")
	assert_eq(m.probes, before)


func test_c7_inactive_or_unsupported() -> void:
	var run := _source()
	var extra := run.runtime.create_context(run.parent, "hits")
	_refuse(run, "unsupported")
	assert_true(run.runtime.retire_context(extra))
	var task := run.sim.clock.after(50, func(): pass)
	_refuse(run, "unsupported")
	task.cancel()
	assert_true(run.export_data().ok)
	run.runtime._contexts[run.context].world.tick.cancel()
	_refuse(run, "unsupported")
	_refuse(_source([], false, 0), "unsupported")
	_refuse(_source([], false, 20), "unsupported")
	var late := _source([], false, 0)
	late.sim.clock.advance(10)
	assert_true(late.world.install_tick(10, 10, late.tick))
	_refuse(late, "unsupported")
	var cancelled := _source()
	cancelled.parent.cancel()
	_refuse(cancelled, "inactive")
	var lost := _source()
	lost.sim.random.remove_stream("hits")
	lost.sim.random.create_stream("hits", 139)
	_refuse(lost, "inactive")
	var closed := _source()
	assert_true(closed.world.close())
	_refuse(closed, "inactive")
	assert_true(closed.runtime.close())
	_refuse(closed, "inactive")
	var faulted := _source()
	faulted.sim.clock.at(10, func(): pass)
	faulted.sim.clock.advance(10)
	assert_push_error("SimulationClock: same-time task limit")
	assert_true(faulted.sim.clock.is_faulted())
	_refuse(faulted, "inactive")


func test_c7_partial_publication_fault_preserves_prefix() -> void:
	var run := _source()
	run.add()
	run.activations["cast"] = run.context.begin_activation()
	var ids := run.sim.ids.to_save_data()
	ids["event"] = SaveData.MAX_SAFE_INT - 1
	run.sim.ids.from_save_data(ids)
	var result := run.context.submit(run.issue())
	assert_push_error("EventBus: local event ID allocation failed")
	assert_eq(result.status, "ACCEPTED_FAILED")
	assert_eq(result.receipts.size(), 1)
	assert_eq(result.receipts[0].event_type, "hit_resolved")
	_refuse(run, "inactive")
	assert_eq(run.sim.events.recent_events.size(), 1)
	assert_true(run.runtime.read_actor(run.actors.actor_2).dead)
	assert_true(run.runtime.close())


func _malformed(candidate: Run, value: Variant, reason := "invalid_value", label := "") -> void:
	var before := candidate.inspect()
	var expected := {"ok": false, "reason": reason}
	assert_eq(CombatRuntime.validate_checkpoint(value), expected, label)
	assert_eq(CombatRuntime.restore_checkpoint(candidate.sim, candidate.parent, candidate.policy, TYPES,
		Callable(), value), expected, label)
	assert_eq(candidate.inspect(), before, label)


func _populated() -> Run:
	var run := _source([{"id": "wall", "rect": Rect2(2, -1, 1, 2)}])
	run.add()
	assert_not_null(run.register("actor_2", Vector2(6, 0)))
	run.activations = {"a": run.context.begin_activation(), "b": run.context.begin_activation()}
	var first := _modifier()
	var second := _modifier("second", 3.0)
	second.priority = 1
	assert_eq(run.context.apply_stats(run.actors.actor_1, {}, {"gear": [first], "second": [second]}).status, "COMMITTED")
	assert_true(run.launch().ok)
	run.sim.clock.advance(5)
	assert_true(run.launch(11).ok)
	run.sim.clock.advance(8)
	return run


func _rows(data: Dictionary) -> Array:
	var world: Dictionary = data.world
	var a: Dictionary = data.actors[0]
	return [data, data.streams.hits, a, a.stats[0], a.modifiers[0], world,
		world.obstacles[0], world.members[0], world.flights[0]]


func test_c8_shape_and_value_rejections() -> void:
	var source := _populated()
	var data := _capture(source)
	var run := _new_run()
	run.prepare(data)
	for bad: Variant in [null, 1, {}, [], {"version": 1.0}, {"version": true}, {&"version": 1}]:
		_malformed(run, bad)
	_malformed(run, {"version": 2}, "unsupported_version")
	# Every required field at every depth. Use separate copies for mutations.
	for i in _rows(data).size():
		var extra := data.duplicate(true)
		_rows(extra)[i]["unknown"] = true
		_malformed(run, extra)
		for field: String in _rows(data)[i]:
			var missing := data.duplicate(true)
			_rows(missing)[i].erase(field)
			_malformed(run, missing, "invalid_value", field)
			var wrong := data.duplicate(true)
			_rows(wrong)[i][field] = RefCounted.new()
			_malformed(run, wrong, "invalid_value", field)
	var cyclic := data.duplicate(true)
	cyclic.world.flights[0].position = [cyclic, "00000000"]
	_malformed(run, cyclic)
	cyclic.world.flights[0].position.clear()
	var key := data.duplicate(true)
	key.world.erase("members")
	key.world[&"members"] = data.world.members
	_malformed(run, key)
	var overflow := data.duplicate(true)
	overflow.time_ms = "9223372036854775792"
	overflow.world.opened_ms = overflow.time_ms
	overflow.world.next_due_ms = "9223372036854775802"
	overflow.world.members = []
	overflow.world.flights = []
	_malformed(run, overflow)
	for mutation: Callable in [
			func(x): x.ids["actor"] = 1,
			func(x): x.ids["actor"] = 2.0,
			func(x): x.ids["x"] = SaveData.MAX_SAFE_INT + 1,
			func(x): x.ids[" "] = 0,
			func(x): x.ids["x"] = -1,
			func(x): x.streams.erase("hits"),
			func(x): x.streams.hits.seed = "+139",
			func(x): x.streams.hits.state = "-9223372036854775809",
			func(x): x.stream_id = &"hits",
			func(x): x.time_ms = "0013",
			func(x): x.seed = "-0",
			func(x): x.damage_types = ["a", "a"],
			func(x): x.damage_types = [],
			func(x): x.damage_types = [" "],
			func(x): x.guarded = 0,
			func(x): x.activation_keys = ["b", "a"],
			func(x): x.activation_keys = ["a", "a"],
			func(x): x.actors.reverse(),
			func(x): x.actors[0].actor_id = "actor_01",
			func(x): x.actors[1].actor_id = "actor_1",
			func(x): x.actors[0].hp = "4033000000000000",
			func(x): x.actors[0].hp = "402400000000000G",
			func(x): x.actors[0].hp = "7ff0000000000000",
			func(x): x.actors[0].hp = "7ff8000000000000",
			func(x): x.actors[0].hp = "0000000000000000",
			func(x): x.actors[0].lifetime = "other",
			func(x): x.actors[0].bound = false,
			func(x): x.actors[0].max_id = "other",
			func(x): x.actors[0].max_policy = 1.0,
			func(x): x.actors[0].stats.append(x.actors[0].stats[0]),
			func(x): x.actors[0].stats[0].effective = "4024000000000000",
			func(x): x.actors[0].stats[0].min_value = "4033000000000000",
			func(x): x.actors[0].stats[0].min_policy = 2,
			func(x): x.actors[0].stats[0].required = false,
			func(x): x.actors[0].modifiers.reverse(),
			func(x): x.actors[0].modifiers[1].source_id = "gear",
			func(x): x.actors[0].modifiers[1].operation = 9,
			func(x): x.actors[0].modifiers[1].tags = [&"tag"],
			func(x): x.actors[0].modifiers[1].priority = "01",
			func(x): x.world.period_ms = "0",
			func(x): x.world.opened_ms = "14",
			func(x): x.world.next_due_ms = "21",
			func(x): x.world.attack_sequence = "9223372036854775808",
			func(x): x.world.flight_sequence = "10",
			func(x): x.world.obstacles.append(x.world.obstacles[0]),
			func(x): x.world.obstacles[0].rect[0][0] = "42000000",
			func(x): x.world.members[0].actor_id = "actor_2",
			func(x): x.world.members[0].registered_ms = "14",
			func(x): x.world.members[0].faction = " ",
			func(x): x.world.members[0].facing = ["00000000", "00000000"],
			func(x): x.world.members[0].spawn = ["43000000", "00000000"],
			func(x): x.world.members[0].position = ["42000000", "00000000"],
			func(x): x.world.members[0].position = ["40000000", "00000000"],
			func(x): x.world.members[0].half_extents[0] = "00000000",
			func(x): x.world.members[1].registered_ms = "14",
			func(x): x.world.flights.reverse(),
			func(x): x.world.flights[0].source_id = "actor_3",
			func(x): x.world.flights[0].sequence = "11",
			func(x): x.world.flights[0].lifetime_ms = "10",
			func(x): x.world.flights[1].lifetime_ms = "9223372036854775807",
			func(x): x.world.flights[0].raw_direction = ["00000000", "00000000"],
			func(x): x.world.flights[0].origin[0] = "7f800000",
			func(x): x.world.flights[0].origin[0] = "3F800000",
			func(x): x.world.flights[0].speed = "0000000000000000",
			func(x): x.world.flights[0].elapsed_ms = "0",
			func(x): x.world.flights[0].last_step_ms = "13",
			func(x): x.world.flights[0].position[0] = "3fa00001",
			func(x): x.world.flights[0].remaining_range = "401b000000000001",
			func(x): x.world.flights[0].remaining_lifetime_ms = "61",
			func(x): x.world.flights[0].factions = ["z", "a"],
			func(x): x.world.flights[0].factions = ["enemy", "enemy"],
			func(x): x.world.obstacles[0].rect[0][0] = "3fa00000",
	]:
		var bad := data.duplicate(true)
		mutation.call(bad)
		_malformed(run, bad, "invalid_value", str(mutation))
	assert_true(run.restore(data).ok)
	assert_eq(source.export_data().data, data)


func test_c8_inconsistent_motion_and_reached_range() -> void:
	var data := _capture(_populated())
	var run := _new_run()
	run.prepare(data)
	var early := data.duplicate(true)
	early.world.members[0].registered_ms = "1"
	early.world.members[1].registered_ms = "2"
	_malformed(run, early)
	var unordered := data.duplicate(true)
	unordered.world.members[0].registered_ms = "1"
	unordered.world.flights = []
	_malformed(run, unordered)
	var moved := data.duplicate(true)
	moved.world.members[1].registered_ms = "11"
	moved.world.members[1].position[0] = "41000000"
	_malformed(run, moved)
	var exhausted := data.duplicate(true)
	exhausted.world.flights[0].travel_range = "3ff4000000000000"
	exhausted.world.flights[0].remaining_range = "0000000000000000"
	_malformed(run, exhausted)
	var underflow := data.duplicate(true)
	for m: Dictionary in underflow.actors[0].modifiers:
		m.operation = Op.PERCENT_MULTIPLY
		m.value = "0000000000000001"
	_malformed(run, underflow)


func _reject_import(run: Run, data: Dictionary, reason: String, options := {}) -> void:
	var before := run.inspect()
	var result := CombatRuntime.restore_checkpoint(run.sim, options.get("parent", run.parent),
		options.get("policy", run.policy), options.get("types", TYPES),
		options.get("gate", run.gate if data.guarded else Callable()), data)
	assert_eq(result, {"ok": false, "reason": reason})
	assert_eq(run.inspect(), before)


func test_c9_owner_callbacks_and_cursor_failures_retry_same_instance() -> void:
	var source := _source([], true)
	source.sim.ids.next_id("historical")
	source.sim.random.create_stream("other", 987)
	source.sim.clock.advance(7)
	var data := _capture(source)
	var original := source.inspect()
	var run := _new_run()
	var earlier := data.duplicate(true)
	earlier.time_ms = "6"
	run.prepare(earlier)
	_reject_import(run, data, "state_mismatch")
	run.sim.clock.advance(1)
	_reject_import(run, data, "invalid_owner", {"parent": source.parent})
	_reject_import(run, data, "invalid_owner", {"parent": null})
	var cancelled := run.parent.child()
	cancelled.cancel()
	_reject_import(run, data, "invalid_owner", {"parent": cancelled})
	run.sim.clock.pause(&"pause")
	_reject_import(run, data, "invalid_owner", {"gate": Callable()})
	run.sim.clock.resume(&"pause")
	var other := run.sim.clock.after(1, func(): run.callbacks += 1)
	_reject_import(run, data, "invalid_owner")
	other.cancel()
	for options: Dictionary in [{"policy": Callable()}, {"policy": run.tick}, {"types": ["magic", "physical"]},
			{"types": ["physical"]}, {"gate": Callable()}, {"gate": run.policy}]:
		_reject_import(run, data, "invalid_callbacks", options)
	var unguarded := data.duplicate(true)
	unguarded.guarded = false
	_reject_import(run, unguarded, "invalid_callbacks", {"gate": run.gate})
	run.sim.random.set_seed(17)
	_reject_import(run, data, "state_mismatch")
	run.sim.random.set_seed(97)
	for stream: String in ["hits", "other"]:
		run.sim.random.remove_stream(stream)
		_reject_import(run, data, "state_mismatch")
		run.sim.random.from_save_data(data.streams)
		run.sim.random.stream(stream).randi()
		_reject_import(run, data, "state_mismatch")
		run.sim.random.from_save_data(data.streams)
	run.sim.ids.from_save_data({"actor": 1})
	_reject_import(run, data, "state_mismatch")
	run.sim.ids.from_save_data(data.ids)
	assert_true(run.restore(data).ok)
	assert_eq(run.callbacks, 0)
	assert_eq(source.inspect(), original)
	assert_eq(source.export_data().data, data)


func test_c9_claim_failure_discards_only_candidate_tree() -> void:
	var source := _source()
	var data := _capture(source)
	var run := _new_run()
	run.prepare(data)
	run.runtime = CombatRuntime.attach(run.sim, run.policy, TYPES)
	run.context = run.runtime.create_context(run.parent, "hits")
	var calls := []
	assert_true(run.context.subscribe("*", func(e: DomainEvent): calls.append(e.event_id)))
	var sibling := run.parent.child()
	for unused in 2:
		_reject_import(run, data, "domain_unavailable")
	assert_false(sibling.is_closed)
	assert_eq(calls, [])
	assert_true(run.runtime.is_context_live(run.context))
	assert_eq(run.add().id(), "actor_2")
	assert_eq(run.context.heal(run.actors.actor_2, run.actors.actor_2, 1).status, "COMMITTED")
	assert_eq(calls, ["event_1"])


func test_c9_owner_reentry_during_publication_and_handoff() -> void:
	var data := _capture(_source())
	var run := _new_run()
	run.prepare(data)
	var checks := []
	run.sim.events.subscribe("external", func(_event: DomainEvent):
		_reject_import(run, data, "invalid_owner")
		checks.append("event"))
	assert_true(run.sim.events.emit_event("external"))
	assert_true(run.sim.clock.connect_advance_completed(func():
		_reject_import(run, data, "invalid_owner")
		checks.append("handoff")))
	run.sim.clock.advance(0)
	assert_eq(checks, ["event", "handoff"])


func test_c9_installation_quarantine_and_teardown() -> void:
	var origin := _source()
	origin.sim.clock.advance(3)
	var data := _capture(origin)
	var run := _new_run()
	run.prepare(data)
	assert_true(run.restore(data).ok)
	var actor: CombatRuntime.Actor = run.actors.actor_1
	assert_eq(run.context.read_actor(actor).current_hp, 10.0)
	assert_true(run.world.eligible(run.members.actor_1))
	var expected := run.inspect()
	assert_null(run.runtime.create_context(run.parent, "hits"))
	assert_null(run.context.begin_activation())
	assert_false(run.runtime.unbind_actor(run.context, actor))
	assert_eq(run.context.heal(actor, actor, 1).status, "REJECTED")
	assert_eq(run.context.apply_stats(actor, {"cap": 20}, {}).status, "REJECTED")
	assert_eq(run.context.validate_stats(actor, {"cap": 20}, {}).status, "REJECTED")
	# PROJ-07. The restored actor is readable, but no write window exists yet.
	var rejected := {"status": "REJECTED", "reason": "invalid_actor", "receipts": []}
	var bases := {"cap": 20}
	for ranges in [[], [[20.0, 20.0]]]:
		assert_eq(run.context.validate_stats_in_ranges(actor, bases, {}, "cap", ranges), rejected)
		for attempt in 2:
			var preview := run.context.project_stats_in_ranges(actor, bases, {}, "cap", ranges)
			assert_eq(preview, rejected)
			preview.receipts.append("caller_edit")
			assert_false(run.runtime._busy)
			assert_eq(run.inspect(), expected)
		assert_eq(run.context.apply_stats_in_ranges(actor, bases, {}, "cap", ranges), rejected)
	assert_false(run.world.remove(run.members.actor_1))
	assert_false(run.context.subscribe("*", run.gate))
	assert_false(run.world.subscribe("*", run.gate))
	assert_eq(_judge(run, 1), {})
	assert_false(run.world.install_tick(10, 10, run.tick))
	assert_false(run.world.install_tick(9, 7, run.tick))
	assert_false(run.world.install_tick(10, 7, run.policy))
	run.sim.clock.pause(&"pre")
	assert_false(run.world.install_tick(10, 7, run.tick))
	run.sim.clock.resume(&"pre")
	var other := run.sim.clock.after(3, run.tick)
	assert_false(run.world.install_tick(10, 7, run.tick))
	other.cancel()
	assert_eq(run.inspect(), expected)
	assert_true(run.world.install_tick(10, 7, run.tick))
	assert_false(run.world.install_tick(10, 7, run.tick))
	assert_eq(run.sim.clock.root_scope.pending_count(), 1)
	assert_eq(run.sim.clock.next_due_ms(), 10)
	assert_true(run.world.subscribe("*", run.gate))
	assert_true(run.context.subscribe("*", run.gate))
	assert_eq(run.sim.events.get_subscription_count(), 2)
	assert_true(run.runtime.retire_scope_contexts(run.parent))
	assert_eq(run.sim.events.get_subscription_count(), 0)
	assert_eq(run.sim.clock.root_scope.pending_count(), 0)
	assert_eq(run.parent._children, [])
	assert_true(run.world.close())
	assert_true(run.runtime.close())
	assert_true(run.runtime.close())
	assert_null(CombatRuntime.attach(run.sim, run.policy, TYPES))
	for mode: String in ["world", "context", "late"]:
		var pending := _new_run()
		pending.prepare(data)
		assert_true(pending.restore(data).ok)
		match mode:
			"world":
				assert_true(pending.world.close())
				assert_null(pending.context.open_world(MAP, []))
			"context":
				assert_true(pending.runtime.retire_context(pending.context))
			"late":
				pending.sim.clock.advance(1)
				assert_false(pending.world.install_tick(10, 6, pending.tick))
		assert_null(pending.runtime.create_context(pending.parent, "hits"))
		assert_false(pending.world.install_tick(10, 7, pending.tick))
		assert_true(pending.runtime.close())
		assert_eq(pending.parent._children, [])


func test_c9_handle_identity_and_copy_isolation() -> void:
	var source := _source()
	source.add()
	source.register("actor_2", Vector2(5, 0))
	source.activations["cast"] = source.context.begin_activation()
	assert_true(source.launch().ok)
	var gear := _modifier()
	gear.tags = ["original"]
	assert_eq(source.context.apply_stats(source.actors.actor_1, {}, {"gear": [gear]}).status, "COMMITTED")
	source.sim.clock.advance(13)
	var data := _capture(source)
	var expected := data.duplicate(true)
	var run := _new_run()
	run.prepare(data)
	var result := run.restore(data)
	assert_true(result.ok)
	assert_true(run.world.install_tick(10, 7, run.tick))
	var actor: CombatRuntime.Actor = result.actors.actor_1
	var target: CombatRuntime.Actor = result.actors.actor_2
	var token: RefCounted = result.activations.cast
	var member: CombatWorld.Member = result.members.actor_1
	var flight: CombatWorld.Flight = result.flights[7]
	data.actors[0].modifiers[0].tags[0] = "tampered"
	data.world.flights[0].factions.clear()
	data.world.members[0].position.clear()
	data.streams.clear()
	data.damage_types.clear()
	data.ids.clear()
	result.actors.clear()
	result.members.clear()
	result.activations.clear()
	result.flights.clear()
	assert_eq(source.export_data().data, expected)
	assert_eq(run.runtime.export_checkpoint(run.world, {"cast": token}).data, expected)
	var old_hit := source.issue()
	assert_eq(run.context.submit(old_hit).status, "REJECTED")
	assert_null(run.context.issue_hit(source.activations.cast, actor, target, "physical", {}))
	assert_null(run.context.issue_hit(token, source.actors.actor_1, target, "physical", {}))
	assert_false(run.runtime.unbind_actor(run.context, source.actors.actor_1))
	assert_false(run.context.end_activation(source.activations.cast))
	assert_false(run.world.eligible(source.members.actor_1))
	assert_false(run.world.remove(source.members.actor_1))
	assert_eq(run.world.cancel(source.flights[7], 13), {})
	assert_eq(run.world.launch(8, source.members.actor_1, 13, Vector2.ZERO, Vector2.RIGHT,
		125, 8, 70, []), {"ok": false, "reason": "wrong_world"})
	assert_eq(run.runtime.export_checkpoint(run.world, {"cast": token}).data, expected)
	assert_true(source.runtime.close())
	assert_eq(source.flights[7].read().end.reason, "world_closed")
	assert_true(run.world.eligible(member))
	assert_eq(flight.read().status, "active")
	assert_eq(run.context.read_actor(actor).max_hp, 15.0)
	assert_true(run.context.end_activation(token))
	assert_eq(run.sim.clock.advance(27), 27)
	assert_eq(flight.read().end.target_id, "actor_2")
	var actor_ref: WeakRef = weakref(actor)
	var member_ref: WeakRef = weakref(member)
	var flight_ref: WeakRef = weakref(flight)
	var token_ref: WeakRef = weakref(token)
	actor = null
	member = null
	flight = null
	token = null
	assert_true(run.runtime.close())
	for ref: WeakRef in [actor_ref, member_ref, flight_ref, token_ref]:
		assert_null(ref.get_ref())


func test_c2_positive_residual_rounded_to_zero() -> void:
	var run := _source()
	var least := PackedInt64Array([1]).to_byte_array().decode_double(0)
	# 0.99 of the least binary64 subnormal has been travelled at 10 ms.
	# The positive residual rounds to zero but the exact cutoff is still ahead.
	assert_true(run.launch(7, Vector2.ZERO, Vector2.RIGHT, least * 99, least, 70, false).ok)
	run.sim.clock.advance(10)
	var data := _capture(run)
	assert_eq(data.world.flights[0].remaining_range, "0000000000000000")
	_resume(run, data, 20)
	assert_eq(run.ends.size(), 1)
	assert_eq(run.ends[0].reason, "range")
	assert_eq(run.ends[0].u, 1.0 / 99.0)


func test_c6_empty_and_maximum_watermarks() -> void:
	var empty := _start()
	var fresh := _capture(empty)
	assert_eq(fresh.ids, {})
	assert_eq(fresh.actors, [])
	assert_eq(fresh.world.members, [])
	_resume(empty, fresh, 11)
	var run := _source()
	var maximum := 9223372036854775807
	assert_eq(_judge(run, maximum).sequence, maximum)
	assert_true(run.launch(maximum).ok)
	var data := _capture(run)
	assert_eq(data.world.attack_sequence, "9223372036854775807")
	assert_eq(data.world.flight_sequence, "9223372036854775807")
	_resume(run, data, 20, func(side: Run):
		assert_eq(_judge(side, maximum), {})
		assert_eq(side.launch(maximum), {"ok": false, "reason": "invalid_sequence"})
		return side.flights[maximum].read())


func test_c7_retryable_hit_survives_refusal() -> void:
	var run := _source()
	run.add()
	run.activations["cast"] = run.context.begin_activation()
	var hit := run.issue()
	run.reject_damage = true
	assert_eq(run.context.submit(hit).status, "REJECTED")
	_refuse(run, "outstanding_hit")
	run.reject_damage = false
	assert_eq(run.context.submit(hit).hit_id, "hit_1")
	assert_true(run.context.end_activation(run.activations.cast))
	run.activations.clear()
	assert_true(run.export_data().ok)
	assert_eq(run.context.submit(hit).status, "REJECTED")


class DerivedSimulation extends Simulation:
	var probed := false

	func try_claim_runtime_domain(_key: StringName) -> bool:
		probed = true
		return true


class DerivedScope extends TaskScope:
	var probed := false

	func child() -> TaskScope:
		probed = true
		return null


func test_c9_owner_script_and_container_rejections() -> void:
	var source := _source()
	var data := _capture(source)
	var simulated := DerivedSimulation.new(97)
	var run := _new_run()
	run.prepare(data)
	var scope := DerivedScope.new(run.sim.clock)
	var failed := {"ok": false, "reason": "invalid_owner"}
	assert_eq(CombatRuntime.restore_checkpoint(simulated, simulated.clock.root_scope, run.policy, TYPES, Callable(), data), failed)
	assert_eq(CombatRuntime.restore_checkpoint(run.sim, scope, run.policy, TYPES, Callable(), data), failed)
	assert_false(simulated.probed)
	assert_false(scope.probed)
	simulated.dispose()
	run.sim.ids.close()
	assert_eq(CombatRuntime.restore_checkpoint(run.sim, run.parent, run.policy, TYPES, Callable(), data), failed)
	run.sim.dispose()
	assert_eq(CombatRuntime.restore_checkpoint(run.sim, run.parent, run.policy, TYPES, Callable(), data), failed)
	assert_eq(run.callbacks, 0)
