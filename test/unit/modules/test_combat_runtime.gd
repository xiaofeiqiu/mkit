extends GutTest

class EventListener extends Node:
	var received: Array[String] = []

	func record(event: DomainEvent) -> void:
		received.append(event.event_id)

var sim: Simulation
var runtime: CombatRuntime
var context: CombatContext
var activation: RefCounted
var source: CombatRuntime.Actor
var target: CombatRuntime.Actor
var policy_probe: Callable


func _policy(request: Dictionary, draw: Callable) -> Dictionary:
	if policy_probe.is_valid():
		policy_probe.call()
	var critical: bool = request.params.p > 0 and draw.call() < request.params.p
	return {"success": true, "computed_amount": (request.params.x + 5.0) * (2 if critical else 1), "critical": critical}


func _actor(owner: CombatRuntime, lifetime: CombatContext, hp: float, maximum: float) -> CombatRuntime.Actor:
	var cap := StatDefinition.new()
	cap.stat_id = "capacity"
	return owner.create_actor(lifetime, [cap], {"capacity": maximum}, "capacity", hp, ActorLife.MaxPolicy.KEEP_CURRENT, false)


func _setup(hp := 100.0, maximum := 100.0, counters := {}, same_time_limit := 10000) -> void:
	sim = Simulation.new(12345, same_time_limit)
	sim.ids.from_save_data(counters)
	sim.random.create_stream("hits", 777)
	runtime = CombatRuntime.attach(sim, _policy, ["physical", "magic"])
	context = runtime.create_context(sim.clock.root_scope, "hits")
	activation = context.begin_activation()
	source = _actor(runtime, context, maximum, maximum)
	target = _actor(runtime, context, hp, maximum)
	assert_true(runtime.bind_actors(context, [source, target]))


func after_each() -> void:
	policy_probe = Callable()
	if runtime != null:
		assert_true(runtime.close())
	if sim != null:
		sim.dispose()


func _hit(x := 10.0, p := 0.0, type := "physical") -> CombatRuntime.Hit:
	return context.issue_hit(activation, source, target, type, {"x": x, "p": p})


func _state() -> Array:
	return [runtime.read_actor(source), runtime.read_actor(target), null if sim.ids.is_closed else sim.ids.to_save_data(),
		sim.random.to_save_data(), sim.events.get_subscription_count(), sim.events.recent_events.size(),
		sim.clock.root_scope.pending_count()]


func _types(result: Dictionary) -> Array:
	return result.receipts.map(func(r: Dictionary) -> String: return r.event_type)


func _observe(event: DomainEvent, log: Array) -> void:
	log.append({"event_id": event.event_id, "source_id": event.source_id, "target_id": event.target_id,
		"event_type": event.event_type, "sim_time_ms": event.payload.sim_time_ms, "payload": event.payload})


func _recent_facts() -> Array:
	var facts := []
	for event in sim.events.recent_events:
		_observe(event, facts)
	return facts


func _assert_context_queries(subjects: Array[CombatContext], expected: Array[bool]) -> void:
	var before := _state()
	var now := sim.clock.now_ms
	var due := sim.clock.next_due_ms()
	var facts := _recent_facts()
	var reads: Array[bool] = []
	# Activation tokens are RefCounted and retained by their context. Check for new
	# retained objects without reading the runtime's private activation table.
	var objects := Performance.get_monitor(Performance.OBJECT_COUNT)
	for attempt in 2:
		for subject in subjects:
			reads.append(runtime.is_context_live(subject))
	var objects_after := Performance.get_monitor(Performance.OBJECT_COUNT)
	assert_eq(reads, expected + expected)
	assert_eq(objects_after, objects, "queries must not retain new objects such as activation tokens")
	assert_eq(_state(), before)
	assert_eq(sim.clock.now_ms, now)
	assert_eq(sim.clock.next_due_ms(), due)
	assert_eq(_recent_facts(), facts)


func test_mk_ac06_context_liveness_is_read_only_at_each_clock_boundary() -> void:
	_setup()
	var empty := runtime.create_context(sim.clock.root_scope.child(), "hits")
	var independent := Simulation.new(42)
	independent.random.create_stream("hits", 777)
	var other := CombatRuntime.attach(independent, _policy, ["physical"])
	var foreign := other.create_context(independent.clock.root_scope, "hits")
	var subjects: Array[CombatContext] = [empty, context, null, CombatContext.new(), foreign]
	var expected: Array[bool] = [true, true, false, false, false]
	var phases := []
	var observed := []
	var results := []
	var hit := _hit(10, 0.5)
	assert_true(context.subscribe("*", _observe.bind(observed)))
	assert_true(empty.subscribe("hit_resolved", func(_event: DomainEvent) -> void:
		assert_true(sim.events.is_publishing())
		_assert_context_queries(subjects, expected)
		assert_null(empty.begin_activation())
		assert_false(runtime.retire_context(empty))
		phases.append("publish")))
	var task := sim.clock.at(5, func() -> void:
		assert_true(sim.clock.is_advancing())
		assert_false(sim.clock.is_completing())
		_assert_context_queries(subjects, expected)
		assert_false(runtime.retire_context(empty))
		phases.append("advance")
		results.append(context.submit(hit)))
	assert_true(sim.clock.connect_advance_completed(func() -> void:
		assert_true(sim.clock.is_advancing())
		assert_true(sim.clock.is_completing())
		_assert_context_queries(subjects, expected)
		assert_null(empty.begin_activation())
		phases.append("complete")))
	_assert_context_queries(subjects, expected)
	sim.clock.pause(&"menu")
	_assert_context_queries(subjects, expected)
	assert_true(sim.clock.is_paused())
	assert_true(task.is_pending())
	assert_true(observed.is_empty())
	sim.clock.resume(&"menu")
	assert_eq(sim.clock.advance(5), 5)
	assert_eq(phases, ["advance", "publish", "complete"])
	assert_eq(results.size(), 1)
	if not results.is_empty():
		assert_eq(results[0].status, "COMMITTED")
		assert_eq(results[0].event_ids, ["event_1", "event_2"])
		assert_eq(results[0].receipts, observed)
	assert_false(task.is_pending())
	assert_true(other.is_context_live(foreign))
	assert_false(other.is_context_live(context))
	assert_true(other.close())
	independent.dispose()


func test_mk_ac06_context_liveness_requires_original_named_stream() -> void:
	_setup()
	var original := sim.random.create_stream("local", 88)
	var local := runtime.create_context(sim.clock.root_scope, "local")
	assert_true(runtime.is_context_live(local))
	sim.random.remove_stream("local")
	_assert_context_queries([local, context], [false, true])
	var replacement := sim.random.create_stream("local", 88)
	assert_ne(replacement, original)
	_assert_context_queries([local, context], [false, true])
	assert_null(local.begin_activation())
	assert_true(runtime.retire_context(local))
	_assert_context_queries([local, context], [false, true])


func test_mk_ac05_distinct_hits_and_retries() -> void:
	_setup()
	var cursor := sim.random.stream("hits").state
	var observed := []
	sim.events.subscribe("*", _observe.bind(observed))
	var log := []
	var h1 := _hit()
	var first := context.submit(h1)
	assert_eq(first.after, 85.0)
	log.append_array(first.receipts)
	var before := _state()
	var retry := context.submit(h1)
	assert_eq(retry.status, "DUPLICATE")
	assert_eq(retry.event_ids, ["event_1", "event_2"])
	assert_eq(retry.receipts, [])
	assert_eq(_state(), before)
	for hp: float in [70, 55]:
		var independent := context.submit(_hit(10, 0, "magic"))
		assert_eq(independent.after, hp)
		assert_eq(_types(independent), ["hit_resolved", "damage_applied"])
		log.append_array(independent.receipts)
	var pending := _hit()
	var last := context.submit(_hit(75))
	assert_eq(last.actual_amount, 55.0)
	assert_eq(_types(last), ["hit_resolved", "damage_applied", "entity_died"])
	log.append_array(last.receipts)
	assert_eq(log, observed)
	assert_eq(log.size(), 9)
	for index in log.size():
		assert_eq(log[index].event_id, "event_%s" % (index + 1))
		assert_eq(log[index].sim_time_ms, 0)
	before = _state()
	first.event_ids.clear()
	first.receipts.clear()
	first.after = 999
	retry = context.submit(h1)
	assert_eq(retry.status, "DUPLICATE")
	assert_eq(retry.after, 85.0)
	assert_eq(retry.event_ids, ["event_1", "event_2"])
	assert_eq(context.submit(pending).status, "REJECTED")
	assert_null(_hit())
	assert_eq(context.heal(source, target, 1).status, "REJECTED")
	assert_eq(_state(), before)
	assert_eq(sim.random.stream("hits").state, cursor)


func test_mk_ac05_stochastic_hits_consume_exactly_three_draws() -> void:
	_setup(1000, 1000)
	var reference := RandomNumberGenerator.new()
	reference.seed = 777
	var hp := 1000.0
	for index in 3:
		var hit := _hit(10, 0.5)
		var critical := reference.randf() < 0.5
		hp -= 30 if critical else 15
		var result := context.submit(hit)
		assert_eq(result.critical, critical)
		assert_eq(result.after, hp)
		assert_eq(runtime.read_actor(target).current_hp, hp)
		assert_eq(sim.random.stream("hits").state, reference.state)
		var before := _state()
		assert_eq(context.submit(hit).receipts, [])
		assert_eq(_state(), before)
		assert_eq(sim.ids.to_save_data(), {"actor": 2, "hit": index + 1, "event": (index + 1) * 2})


func test_mk_ac05_heal_and_zero_damage_and_max_change() -> void:
	_setup()
	var observed := []
	var log := []
	sim.events.subscribe("*", _observe.bind(observed))
	var full := context.heal(source, target, 100)
	assert_eq(_types(full), ["heal_resolved"])
	assert_eq(full.requested_amount, 100.0)
	assert_eq(full.actual_amount, 0.0)
	log.append_array(full.receipts)
	var zero := context.submit(_hit(-5))
	assert_eq(_types(zero), ["hit_resolved"])
	log.append_array(zero.receipts)
	log.append_array(context.submit(_hit()).receipts)
	var partial := context.heal(source, target, 100)
	assert_eq(_types(partial), ["heal_resolved", "health_restored"])
	for receipt: Dictionary in partial.receipts:
		assert_eq(receipt.payload.requested_amount, 100.0)
		assert_eq(receipt.payload.actual_amount, 15.0)
		assert_eq(receipt.payload.after, 100.0)
	log.append_array(partial.receipts)
	var changed := context.apply_stats(target, {"capacity": 50}, {})
	assert_eq(_types(changed), ["health_changed"])
	assert_eq(changed.old_max, 100.0)
	assert_eq(changed.after, 50.0)
	log.append_array(changed.receipts)
	assert_eq(observed, log)
	var before := _state()
	assert_eq(context.heal(source, target, NAN).status, "REJECTED")
	assert_eq(context.apply_stats(target, {"capacity": 0}, {}).status, "REJECTED")
	assert_null(context.issue_hit(activation, source, target, "other", {}))
	assert_null(context.issue_hit(activation, source, target, "magic", {"x": INF}))
	assert_eq(context.apply_stats(target, {"capacity": 50}, {}).status, "NO_CHANGE")
	assert_eq(_state(), before)


func test_mk_ac06_exact_lethal_receipts_with_and_without_observer(mode = use_parameters([0, 1, 2])) -> void:
	_setup(70, 100)
	var observed := []
	if mode != 0:
		sim.events.subscribe("*", _observe.bind(observed))
	if mode == 2:
		sim.events.max_recent_events = 0
	var lethal := context.submit(_hit(75))
	assert_eq(lethal.status, "COMMITTED")
	assert_eq(_types(lethal), ["hit_resolved", "damage_applied", "entity_died"])
	assert_eq(lethal.event_ids, ["event_1", "event_2", "event_3"])
	for receipt: Dictionary in lethal.receipts:
		assert_eq(receipt.source_id, "actor_1")
		assert_eq(receipt.target_id, "actor_2")
		assert_eq(receipt.sim_time_ms, 0)
		assert_eq(receipt.payload.actual_amount, 70.0)
		assert_true(receipt.payload.dead)
	if mode != 0:
		assert_eq(lethal.receipts, observed)
	if mode == 2:
		assert_true(sim.events.recent_events.is_empty())


func test_mk_ac06_accepted_prefix_and_sticky_failure(mode = use_parameters([
		"exhaust", "dispose", "close_bus", "scheduled_exhaust", "scheduled_dispose"])) -> void:
	var exhausted: bool = mode.ends_with("exhaust")
	_setup(70, 100, {"event": SaveData.MAX_SAFE_INT - 1} if exhausted else {})
	sim.events.max_recent_events = 0
	var bus := sim.events
	var clock := sim.clock
	var observed := []
	var results := []
	for type in ["hit_resolved", "damage_applied", "entity_died"]:
		assert_true(context.subscribe(type, _observe.bind(observed)))
	if not exhausted:
		bus.subscribe("hit_resolved", func(_e: DomainEvent) -> void:
			assert_true(runtime.is_context_live(context))
			if mode.ends_with("dispose"):
				sim.dispose()
			else:
				bus.close()
			assert_false(runtime.is_context_live(context))
			assert_false(runtime.close()))
	var hit := _hit(75)
	var submit := func() -> void:
		results.append(context.submit(hit))
		assert_false(runtime.is_context_live(context))
		assert_eq(context.submit(hit).status, "REJECTED")
		assert_eq(runtime.read_actor(target).current_hp, 0.0)
		assert_true(runtime.read_actor(target).dead)
	if mode.begins_with("scheduled_"):
		clock.at(7, submit)
		clock.at(8, func(): fail_test("No pending work should run after the handoff"), runtime._contexts[context].scope)
		assert_true(clock.connect_advance_completed(func() -> void:
			assert_eq(results.size(), 1)
			assert_false(runtime.is_context_live(context))
			assert_true(runtime.close())))
		clock.advance(7)
	else:
		submit.call()
		assert_true(runtime.close())
	if exhausted:
		assert_push_error("EventBus: local event ID allocation failed")
	assert_eq(results.size(), 1)
	if results.is_empty():
		return
	var result: Dictionary = results[0]
	assert_eq(result.status, "ACCEPTED_FAILED")
	assert_eq(_types(result), ["hit_resolved"])
	assert_eq(result.receipts, observed)
	assert_eq(result.receipts[0].event_id, "event_%d" % SaveData.MAX_SAFE_INT if exhausted else "event_1")
	assert_eq(result.receipts[0].payload.actual_amount, 70.0)
	assert_true(bus.recent_events.is_empty())
	assert_eq(bus.get_subscription_count(), 0)
	assert_eq(clock.root_scope.pending_count(), 0)
	assert_eq(context.submit(hit).status, "REJECTED")
	assert_null(context.begin_activation())
	assert_true(runtime.close())
	assert_eq(runtime.read_actor(target), {})


func test_mk_ac06_one_guard_for_policy_and_first_fact() -> void:
	_setup(70, 100)
	var other := runtime.create_context(sim.clock.root_scope, "hits")
	var spare := _actor(runtime, null, 100, 100)
	var bound := _actor(runtime, other, 100, 100)
	assert_true(runtime.bind_actors(other, [bound]))
	var token := other.begin_activation()
	var pending := other.issue_hit(token, bound, bound, "physical", {"x": 10, "p": 0})
	var phases := []
	var probe := func() -> void:
		var before := _state()
		assert_null(_actor(runtime, other, 100, 100))
		assert_false(runtime.bind_actors(other, [spare]))
		assert_false(runtime.unbind_actor(other, bound))
		assert_false(runtime.retire_actor(bound))
		assert_eq(other.submit(pending).status, "REJECTED")
		assert_null(other.issue_hit(token, bound, bound, "physical", {}))
		assert_false(other.end_activation(token))
		assert_eq(other.heal(bound, bound, 100).status, "REJECTED")
		assert_eq(other.apply_stats(bound, {"capacity": 3}, {}).status, "REJECTED")
		assert_false(other.subscribe("*", _observe.bind([])))
		assert_false(runtime.retire_scope_contexts(sim.clock.root_scope))
		assert_false(runtime.retire_context(other))
		assert_false(runtime.close())
		assert_eq(_state(), before)
		phases.append(runtime.read_actor(target).current_hp)
	policy_probe = probe
	sim.events.subscribe("hit_resolved", func(_e: DomainEvent) -> void:
		assert_true(runtime.read_actor(target).dead)
		probe.call())
	var lethal := context.submit(_hit(75))
	assert_eq(phases, [70.0, 0.0])
	assert_eq(lethal.event_ids, ["event_1", "event_2", "event_3"])
	assert_eq(runtime.read_actor(bound).current_hp, 100.0)
	assert_eq(sim.ids.to_save_data(), {"actor": 4, "hit": 2, "event": 3})


func test_mk_ac06_actor_identity_across_contexts_and_simulations(observe = use_parameters([true, false])) -> void:
	_setup()
	var second := runtime.create_context(sim.clock.root_scope.child(), "hits")
	var b1 := _actor(runtime, second, 100, 100)
	var b2 := _actor(runtime, second, 100, 100)
	assert_true(runtime.bind_actors(second, [b1, b2]))
	var independent := Simulation.new(12345)
	independent.random.create_stream("hits", 777)
	var rc := CombatRuntime.attach(independent, _policy, ["physical"])
	var c := rc.create_context(independent.clock.root_scope, "hits")
	var c1 := _actor(rc, c, 100, 100)
	var c2 := _actor(rc, c, 100, 100)
	assert_true(rc.bind_actors(c, [c1, c2]))
	var log := []
	var observed := []
	var c_observed := []
	sim.events.max_recent_events = 0
	independent.events.max_recent_events = 0
	if observe:
		sim.events.subscribe("*", _observe.bind(observed))
		independent.events.subscribe("*", _observe.bind(c_observed))
	var h1 := _hit()
	var a_result := context.submit(h1)
	log.append_array(a_result.receipts)
	var params := {"x": 10, "p": 0}
	var token := second.begin_activation()
	var b_hit := second.issue_hit(token, b1, b2, "physical", params)
	var c_hit := c.issue_hit(c.begin_activation(), c1, c2, "physical", params)
	params.x = 900
	var b_result := second.submit(b_hit)
	log.append_array(b_result.receipts)
	var c_result := c.submit(c_hit)
	assert_eq(c_result, a_result)
	assert_eq(b_result.after, 85.0)
	for i in log.size():
		assert_eq(log[i].event_id, "event_%d" % (i + 1))
		assert_eq(log[i].source_id, "actor_1" if i < 2 else "actor_3")
		assert_eq(log[i].target_id, "actor_2" if i < 2 else "actor_4")
		assert_eq(log[i].sim_time_ms, 0)
		assert_eq(log[i].payload.actual_amount, 15.0)
	if observe:
		assert_eq(log, observed)
		assert_eq(c_result.receipts, c_observed)
	var before := _state()
	for batch: Array in [[source], [b1], [c1], ["actor_1"], [CombatRuntime.Actor.new()]]:
		assert_false(runtime.bind_actors(second, batch))
	assert_null(second.issue_hit(token, b1, c2, "physical", {}))
	assert_eq(second.submit(c_hit).status, "REJECTED")
	assert_eq(second.submit(CombatRuntime.Hit.new()).status, "REJECTED")
	assert_eq(_state(), before)
	assert_true(runtime.retire_context(context))
	assert_eq(context.submit(h1).status, "REJECTED")
	assert_false(runtime.bind_actors(second, [source]))
	var next := runtime.create_context(sim.clock.root_scope, "hits")
	var d1 := _actor(runtime, next, 100, 100)
	var d2 := _actor(runtime, next, 100, 100)
	var ids_before := sim.ids.to_save_data()
	assert_false(runtime.bind_actors(next, [d1, d1]))
	assert_false(runtime.bind_actors(next, [d1, c1]))
	assert_eq(sim.ids.to_save_data(), ids_before)
	assert_true(runtime.bind_actors(next, [d1, d2]))
	var d_result := next.submit(next.issue_hit(next.begin_activation(), d1, d2, "physical", {"x": 10, "p": 0}))
	assert_eq(d_result.receipts[0].source_id, "actor_5")
	assert_eq(d_result.receipts[0].target_id, "actor_6")
	assert_eq(d_result.after, 85.0)
	assert_eq(runtime.read_actor(b2).current_hp, 85.0)
	assert_eq(rc.read_actor(c2).current_hp, 85.0)
	assert_eq(independent.ids.to_save_data(), {"actor": 2, "hit": 1, "event": 2})
	assert_eq(a_result.receipts[0].target_id, "actor_2")
	assert_true(rc.close())
	independent.dispose()


func test_mk_ac06_scoped_rebinding_and_teardown() -> void:
	_setup()
	var persistent := _actor(runtime, null, 100, 100)
	assert_true(runtime.bind_actors(context, [persistent]))
	var old := context.issue_hit(activation, source, persistent, "physical", {"x": 10, "p": 0})
	assert_eq(context.submit(old).after, 85.0)
	var external := sim.clock.root_scope.child()
	var next := runtime.create_context(external, "hits")
	assert_true(runtime.retire_context(context))
	assert_eq(context.submit(old).status, "REJECTED")
	assert_true(runtime.bind_actors(next, [persistent]))
	assert_eq(runtime.read_actor(persistent).current_hp, 85.0)
	var token := next.begin_activation()
	var hit := next.issue_hit(token, persistent, persistent, "physical", {"x": 10, "p": 0})
	var result := next.submit(hit)
	assert_eq(result.after, 70.0)
	assert_eq(result.receipts[0].target_id, "actor_3")
	assert_true(next.end_activation(token))
	assert_eq(next.submit(hit).status, "REJECTED")
	assert_true(runtime.retire_actor(persistent))
	assert_false(runtime.bind_actors(next, [persistent]))
	var unbound := _actor(runtime, null, 100, 100)
	var counters := sim.ids.to_save_data()
	sim.clock.pause(&"menu")
	assert_true(runtime.close())
	assert_true(runtime.close())
	assert_eq(runtime.read_actor(unbound), {})
	assert_null(next.begin_activation())
	assert_false(external.is_closed)
	assert_false(sim.ids.is_closed)
	assert_eq(sim.ids.to_save_data(), counters)
	assert_null(CombatRuntime.attach(sim, _policy, ["physical"]))


func test_mk_ac06_creation_and_exhaustion_gates() -> void:
	sim = Simulation.new(12345)
	sim.ids.from_save_data({"actor": SaveData.MAX_SAFE_INT})
	var stream := sim.random.create_stream("hits", 777)
	var initial := stream.state
	assert_null(CombatRuntime.attach(sim, Callable(), ["physical"]))
	assert_null(CombatRuntime.attach(sim, _policy, []))
	runtime = CombatRuntime.attach(sim, _policy, ["physical"])
	assert_not_null(runtime)
	assert_null(CombatRuntime.attach(sim, _policy, ["physical"]))
	var other := Simulation.new(1)
	assert_false(runtime.retire_scope_contexts(other.clock.root_scope))
	assert_false(runtime.retire_scope_contexts(TaskScope.new(sim.clock)))
	assert_null(runtime.create_context(other.clock.root_scope, "hits"))
	assert_null(runtime.create_context(TaskScope.new(sim.clock), "hits"))
	assert_null(runtime.create_context(sim.clock.root_scope, "missing"))
	var fake := CombatRuntime.new()
	assert_null(fake.create_context(sim.clock.root_scope, "hits"))
	assert_null(_actor(fake, null, 100, 100))
	assert_eq(CombatContext.new().submit(null).status, "REJECTED")
	context = runtime.create_context(sim.clock.root_scope, "hits")
	assert_not_null(context)
	assert_null(_actor(runtime, context, 100, 100))
	assert_eq(sim.ids.to_save_data(), {"actor": SaveData.MAX_SAFE_INT})
	assert_eq(sim.clock.root_scope.pending_count(), 0)
	assert_eq(stream.state, initial)
	assert_eq(sim.events.get_subscription_count(), 0)
	assert_true(sim.events.recent_events.is_empty())
	other.dispose()


func test_pending_occurrence_cannot_survive_unbind_or_cancel() -> void:
	_setup()
	var hit := _hit()
	assert_true(runtime.unbind_actor(context, target))
	assert_true(runtime.bind_actors(context, [target]))
	assert_eq(context.submit(hit).status, "REJECTED")
	var other := runtime.create_context(sim.clock.root_scope, "hits")
	assert_eq(other.read_actor(target), {})
	assert_eq(context.read_actor(target).current_hp, 100.0)
	assert_true(runtime.unbind_actor(context, target))
	assert_false(runtime.bind_actors(other, [target]))
	assert_true(runtime.bind_actors(context, [target]))
	hit = _hit()
	assert_true(context.end_activation(activation))
	assert_eq(context.submit(hit).status, "REJECTED")
	assert_null(_hit())


func test_invalid_computation_leaves_hit_pending_and_cursor_unchanged() -> void:
	_setup()
	var hit := _hit(-100, 0.5)
	var before := _state()
	for i in 2:
		var result := context.submit(hit)
		assert_eq(result.status, "REJECTED")
		assert_eq(result.reason, "invalid_policy_output")
		assert_eq(_state(), before)
		assert_true(runtime.is_context_live(context))
	var reference := RandomNumberGenerator.new()
	reference.seed = 777
	var result := context.submit(_hit(10, 0.5))
	assert_eq(result.critical, reference.randf() < 0.5)
	assert_eq(sim.random.stream("hits").state, reference.state)


func test_policy_scope_cancel_discards_staged_draw_and_hp() -> void:
	_setup()
	var outside := runtime.create_context(sim.clock.root_scope, "hits")
	var child := runtime._contexts[context].scope
	var log := []
	assert_true(context.subscribe("*", _observe.bind(log)))
	var hit := _hit(10, 0.5)
	var before := _state()
	policy_probe = func() -> void:
		child.cancel()
		_assert_context_queries([context, outside], [false, true])
		assert_false(runtime.retire_context(context))
	assert_eq(context.submit(hit).status, "REJECTED")
	assert_eq(_state(), before)
	assert_null(_hit())
	assert_true(runtime.retire_context(context))
	assert_eq(sim.events.get_subscription_count(), 0)
	assert_eq(runtime.read_actor(target), {})
	assert_true(log.is_empty())
	assert_true(runtime.is_context_live(outside))


func test_scheduled_owner_submission_and_safe_exit_retirement() -> void:
	_setup()
	var results := []
	sim.clock.at(7, func() -> void:
		assert_false(runtime.retire_context(context))
		results.append(context.submit(_hit())))
	sim.clock.connect_advance_completed(func() -> void: assert_true(runtime.close()))
	sim.clock.advance(10)
	assert_eq(results.size(), 1)
	assert_eq(results[0].after, 85.0)
	assert_eq(results[0].receipts[0].sim_time_ms, 7)
	assert_eq(runtime.read_actor(target), {})


func test_only_exact_issued_hit_can_replay_and_its_inputs_are_fixed() -> void:
	_setup()
	var hit := _hit()
	# Exercise the caller-visible handle itself, in addition to the original input.
	hit.set("_params", {"x": 900.0, "p": 0.0})
	var first := context.submit(hit)
	assert_eq(first.actual_amount, 15.0)
	var clone := CombatRuntime.Hit.new()
	for field in hit.get_property_list():
		if field.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			clone.set(field.name, hit.get(field.name))
	var before := _state()
	assert_eq(context.submit(clone).status, "REJECTED")
	hit.set("_result", {"after": 999.0})
	var replay := context.submit(hit)
	assert_eq(replay.status, "DUPLICATE")
	assert_eq(replay.after, 85.0)
	assert_eq(replay.receipts, [])
	assert_eq(_state(), before)


func test_actor_ids_survive_handle_writes_before_and_during_publication() -> void:
	_setup(70, 100)
	source.set("_id", "wrong_source")
	sim.events.subscribe("hit_resolved", func(_event: DomainEvent) -> void:
		target.set("_id", "wrong_target"))
	var result := context.submit(_hit(75))
	assert_eq(_types(result), ["hit_resolved", "damage_applied", "entity_died"])
	for receipt: Dictionary in result.receipts:
		assert_eq(receipt.source_id, "actor_1")
		assert_eq(receipt.target_id, "actor_2")
		assert_eq(receipt.payload.entity_id, "actor_2")
		assert_eq(receipt.payload.killer_id, "actor_1")
	assert_eq(source.id(), "actor_1")
	assert_eq(target.id(), "actor_2")
	assert_eq(runtime.read_actor(target).actor_id, "actor_2")


func _close_and_release_combat(owner: Simulation) -> Array[WeakRef]:
	owner.random.create_stream("hits", 777)
	var local := CombatRuntime.attach(owner, _policy, ["physical"])
	var ctx := local.create_context(owner.clock.root_scope, "hits")
	var token := ctx.begin_activation()
	var actor := _actor(local, ctx, 100, 100)
	assert_true(local.bind_actors(ctx, [actor]))
	var settled := ctx.issue_hit(token, actor, actor, "physical", {"x": 10, "p": 0})
	var pending := ctx.issue_hit(token, actor, actor, "physical", {"x": 10, "p": 0})
	assert_eq(ctx.submit(settled).after, 85.0)
	var refs: Array[WeakRef] = []
	for obj in [local, ctx, token, actor, settled, pending]:
		refs.append(weakref(obj))
	assert_true(local.close())
	assert_true(local.close())
	return refs


func test_close_releases_combat_objects_while_simulation_remains_live() -> void:
	var owner := Simulation.new(12345)
	var observed := []
	owner.events.subscribe("*", _observe.bind(observed))
	var subscriptions := owner.events.get_subscription_count()
	var refs := _close_and_release_combat(owner)
	assert_eq(observed.size(), 2)
	assert_eq(owner.events.get_subscription_count(), subscriptions)
	assert_eq(owner.clock.root_scope.pending_count(), 0)
	for ref in refs:
		assert_null(ref.get_ref())
	assert_true(owner.events.emit_event("after_close"))
	assert_eq(observed.size(), 3)
	owner.dispose()


func _release_hit(committed: bool) -> Array[WeakRef]:
	var hit := _hit()
	if committed:
		assert_eq(context.submit(hit).status, "COMMITTED")
	return [weakref(hit), weakref(runtime._issued[hit.get_instance_id()])]


func test_live_activation_releases_abandoned_and_consumed_hit_records() -> void:
	_setup()
	var retained := _hit()
	assert_eq(context.submit(retained).after, 85.0)
	for committed in [false, true]:
		var refs := _release_hit(committed)
		for ref in refs:
			assert_null(ref.get_ref())
	assert_eq(context.submit(retained).status, "DUPLICATE")
	assert_true(runtime.unbind_actor(context, target))
	assert_true(runtime.bind_actors(context, [target]))
	assert_eq(context.submit(retained).status, "REJECTED")


func test_mk_ac06_paused_retirement_releases_only_owned_work(mode = use_parameters([
		"child", "subtree", "raw_child", "raw_parent", "close"])) -> void:
	_setup()
	# The setup context and this game task live outside the game parent.
	var root := sim.clock.root_scope
	var outside_calls := []
	var outside := sim.clock.after(50, func(): outside_calls.append("outside"), root)
	var parent := root.child()
	var a := runtime.create_context(parent, "hits")
	var b := runtime.create_context(parent.child(), "hits")
	var persistent := _actor(runtime, null, 100, 100)
	var local_a := _actor(runtime, a, 100, 100)
	var local_b := _actor(runtime, b, 100, 100)
	var spare := _actor(runtime, null, 100, 100)
	assert_true(runtime.bind_actors(a, [persistent, local_a]))
	assert_true(runtime.bind_actors(b, [local_b]))
	var token := a.begin_activation()
	var old := a.issue_hit(token, persistent, local_a, "physical", {"x": 10, "p": 0})
	var b_hit := b.issue_hit(b.begin_activation(), local_b, local_b, "physical", {"x": 10, "p": 0})
	var log := []
	var observer := _observe.bind(log)
	sim.events.subscribe("probe", observer)
	for ctx in [a, b]:
		assert_true(ctx.subscribe("probe", observer))
		assert_true(ctx.subscribe("probe", observer))
		assert_true(ctx.subscribe("*", observer))
	assert_eq(sim.events.get_subscription_count(), 5)
	assert_true(sim.events.emit_event("probe"))
	assert_eq(log.size(), 3)
	# White-box fault injection and real clock tasks on the runtime's private scopes.
	var a_scope := runtime._contexts[a].scope
	var a_task := sim.clock.after(1, func(): pass, a_scope)
	var b_task := sim.clock.after(1, func(): pass, runtime._contexts[b].scope)
	assert_eq(parent.pending_count(), 2)
	var counters := sim.ids.to_save_data()
	var rng := sim.random.to_save_data()
	sim.clock.pause(&"menu")
	var both: bool = mode in ["subtree", "raw_parent", "close"]
	_assert_context_queries([a, b, context], [true, true, true])
	match mode:
		"child":
			assert_true(runtime.retire_context(a))
		"subtree":
			assert_true(runtime.retire_scope_contexts(parent))
			assert_false(parent.is_closed)
			assert_eq(parent.pending_count(), 0)
			parent.cancel()
		"close":
			assert_true(runtime.close())
			assert_true(runtime.close())
		_:
			if both:
				parent.cancel()
			else:
				a_scope.cancel()
			_assert_context_queries([a, b, context], [false, not both, true])
			assert_null(a.begin_activation())
			assert_eq(a.submit(old).status, "REJECTED")
			assert_false(a.subscribe("x", observer))
			assert_true(sim.events.emit_event("probe"))
			assert_eq(log.size(), 4 if both else 5)
			counters = sim.ids.to_save_data()
			assert_true(runtime.retire_context(a))
			if both:
				assert_true(runtime.retire_context(b))
	_assert_context_queries([a, b, context], [false, not both, mode != "close"])
	assert_eq(sim.clock.now_ms, 0)
	assert_eq(sim.ids.to_save_data(), counters)
	assert_eq(sim.random.to_save_data(), rng)
	assert_false(a_task.is_pending())
	assert_eq(b_task.is_pending(), not both)
	assert_eq(root.pending_count(), 1 if both else 2)
	assert_true(outside.is_pending())
	assert_null(a.begin_activation())
	assert_eq(a.submit(old).status, "REJECTED")
	assert_eq(runtime.read_actor(local_a), {})
	assert_eq(sim.events.get_subscription_count(), 1 if both else 3)
	var count := log.size()
	assert_true(sim.events.emit_event("probe"))
	assert_eq(log.size() - count, 1 if both else 2)
	assert_eq(b.submit(b_hit).status, "REJECTED" if both else "COMMITTED")
	if mode == "close":
		assert_eq(runtime.read_actor(spare), {})
		assert_eq(runtime.read_actor(persistent), {})
		assert_eq(runtime.read_actor(source), {})
		assert_null(CombatRuntime.attach(sim, _policy, ["physical"]))
		var clock := sim.clock
		var events := sim.events
		var ids := sim.ids
		var random := sim.random
		assert_false(random.is_closed)
		assert_false(ids.is_closed)
		sim.dispose()
		assert_true(clock.is_closed and events.is_closed and ids.is_closed and random.is_closed)
	else:
		assert_true(runtime.bind_actors(context, [persistent]))
		assert_eq(context.submit(_hit()).after, 85.0)
		var pending := context.issue_hit(activation, persistent, source, "physical", {"x": 10, "p": 0})
		assert_true(runtime.retire_actor(persistent))
		assert_eq(context.submit(pending).status, "REJECTED")
		assert_false(runtime.bind_actors(context, [persistent]))
		assert_eq(runtime.read_actor(spare).current_hp, 100.0)
		sim.clock.resume(&"menu")
		assert_eq(sim.clock.advance(50), 50)
		assert_eq(outside_calls, ["outside"])


func test_mk_ac06_subtree_retirement_preserves_outside_context_subscription() -> void:
	_setup()
	var parent := sim.clock.root_scope.child()
	var a := runtime.create_context(parent, "hits")
	var b := runtime.create_context(parent.child(), "hits")
	var received := []
	assert_true(a.subscribe("probe", func(_e: DomainEvent): received.append("a")))
	assert_true(b.subscribe("probe", func(_e: DomainEvent): received.append("b")))
	assert_true(context.subscribe("probe", func(_e: DomainEvent): received.append("outside")))
	sim.clock.pause(&"menu")
	assert_eq(sim.events.get_subscription_count(), 3)
	assert_true(sim.events.emit_event("probe"))
	assert_eq(received, ["a", "b", "outside"])
	received.clear()
	assert_true(runtime.retire_scope_contexts(parent))
	_assert_context_queries([a, b, context], [false, false, true])
	assert_eq(sim.events.get_subscription_count(), 1)
	assert_true(sim.events.emit_event("probe"))
	assert_eq(received, ["outside"])
	received.clear()
	parent.cancel()
	assert_eq(sim.events.get_subscription_count(), 1)
	assert_true(sim.events.emit_event("probe"))
	assert_eq(received, ["outside"])


func test_mk_ac06_raw_cancel_is_visible_at_first_advance_handoff(mode = use_parameters(["child", "parent"])) -> void:
	_setup()
	var clock := sim.clock
	var parent := clock.root_scope.child()
	var local := runtime.create_context(parent, "hits")
	var log := []
	assert_true(local.subscribe("probe", _observe.bind(log)))
	# Use the runtime's private scope only to simulate an unexpected cancellation.
	var child := runtime._contexts[local].scope
	var calls := []
	var owned := clock.at(1, func(): calls.append("revoked"), child)
	var survivor := clock.at(2, func(): calls.append("outside"))
	assert_true(owned.is_pending())
	if mode == "child":
		child.cancel()
		assert_false(parent.is_closed)
	else:
		parent.cancel()
	_assert_context_queries([local, context], [false, true])
	assert_eq(sim.events.get_subscription_count(), 1)
	assert_true(sim.events.emit_event("probe"))
	assert_true(log.is_empty())
	var handoff := func() -> void:
		assert_true(clock.is_completing())
		_assert_context_queries([local, context], [false, true])
		assert_true(runtime.retire_context(local))
		assert_false(runtime.retire_context(local))
		assert_eq(sim.events.get_subscription_count(), 0)
	assert_true(clock.connect_advance_completed(handoff))
	assert_eq(clock.advance(1), 1)
	assert_true(clock.disconnect_advance_completed(handoff))
	assert_false(owned.is_pending())
	assert_true(survivor.is_pending())
	assert_true(calls.is_empty())
	assert_eq(sim.events.get_subscription_count(), 0)
	assert_eq(clock.advance(1), 1)
	assert_eq(calls, ["outside"])
	assert_true(runtime.is_context_live(context))


func test_freed_context_listener_releases_all_registrations_on_matching_dispatch() -> void:
	_setup()
	var node := EventListener.new()
	var listener := node.record
	var observed := []
	assert_true(context.subscribe("probe", listener))
	assert_true(context.subscribe("*", listener))
	assert_true(context.subscribe("other", listener))
	assert_true(context.subscribe("probe", _observe.bind(observed)))
	assert_eq(sim.events.get_subscription_count(), 4)
	assert_true(sim.events.emit_event("probe"))
	assert_eq(node.received, ["event_1"])
	observed.clear()
	node.free()
	assert_true(sim.events.emit_event("probe"))
	assert_eq(observed.size(), 1)
	assert_eq(sim.events.get_subscription_count(), 1)
	assert_eq(runtime._contexts[context].observers.size(), 1)
	assert_true(sim.events.emit_event("probe"))
	assert_eq(observed.size(), 2)
	assert_true(runtime.retire_context(context))
	assert_eq(sim.events.get_subscription_count(), 0)


func test_mk_ac06_faulted_owner_cleanup(mode = use_parameters([
		"dispose", "bus", "clock", "ids", "random", "root", "clock_fault"])) -> void:
	_setup(100, 100, {}, 1)
	var bus := sim.events
	var empty := runtime.create_context(sim.clock.root_scope, "hits")
	var log := []
	assert_true(context.subscribe("*", _observe.bind(log)))
	var task := sim.clock.after(5, func(): pass, runtime._contexts[context].scope)
	var hit := _hit()
	match mode:
		"dispose": sim.dispose()
		"bus": bus.close()
		"clock": sim.clock._close()
		"ids": sim.ids.close()
		"random": sim.random.close()
		"root": sim.clock.root_scope.cancel()
		"clock_fault":
			sim.clock.at(0, func(): pass)
			sim.clock.at(0, func(): pass)
			sim.clock.advance(0)
			assert_push_error("SimulationClock: same-time task limit")
			assert_true(sim.clock.is_faulted())
	assert_false(runtime.is_context_live(context))
	assert_false(runtime.is_context_live(empty))
	if mode == "random":
		assert_true(bus.emit_event("probe"))
	assert_true(log.is_empty())
	assert_eq(context.submit(hit).status, "REJECTED")
	assert_true(runtime.close())
	assert_false(task.is_pending())
	assert_eq(bus.get_subscription_count(), 0)
	assert_eq(runtime.read_actor(target), {})


func _isolated_hit(dispose_peer: bool) -> Dictionary:
	var independent := Simulation.new(12345)
	independent.random.create_stream("hits", 777)
	var owner := CombatRuntime.attach(independent, _policy, ["physical"])
	var ctx := owner.create_context(independent.clock.root_scope, "hits")
	assert_true(owner.is_context_live(ctx))
	var attacker := _actor(owner, ctx, 100, 100)
	var defender := _actor(owner, ctx, 100, 100)
	assert_true(owner.bind_actors(ctx, [attacker, defender]))
	var hit := ctx.issue_hit(ctx.begin_activation(), attacker, defender, "physical", {"x": 10, "p": 0.5})
	var observed := []
	assert_true(ctx.subscribe("*", _observe.bind(observed)))
	if dispose_peer:
		_setup(70, 100)
		var peer_log := []
		assert_true(context.subscribe("hit_resolved", func(e: DomainEvent):
			_observe(e, peer_log)
			sim.dispose()
			assert_false(runtime.close())))
		var result := context.submit(_hit(75))
		assert_eq(result.status, "ACCEPTED_FAILED")
		assert_eq(_types(result), ["hit_resolved"])
		assert_eq(result.receipts, peer_log)
		assert_true(runtime.close())
		assert_false(runtime.is_context_live(context))
		assert_true(owner.is_context_live(ctx))
		assert_true(observed.is_empty())
	var settled := ctx.submit(hit)
	assert_eq(settled.status, "COMMITTED")
	assert_eq(observed, settled.receipts)
	var snapshot := {"result": settled, "actor": ctx.read_actor(defender),
		"ids": independent.ids.to_save_data(), "rng": independent.random.to_save_data()}
	assert_true(owner.close())
	independent.dispose()
	return snapshot


func test_mk_ac06_independent_simulation_matches_standalone_after_peer_disposal() -> void:
	var standalone := _isolated_hit(false)
	assert_eq(_isolated_hit(true), standalone)


func _run_timeline(parts: Array, observe: bool) -> Dictionary:
	_setup()
	sim.events.max_recent_events = 0
	var log := []
	var observed := []
	var hp := []
	if observe:
		assert_true(context.subscribe("*", _observe.bind(observed)))
	for due: int in [0, 10, 20]:
		sim.clock.at(due, func():
			var result: Dictionary
			if due == 10:
				result = context.heal(source, target, 10)
			else:
				result = context.submit(_hit(10 if due == 0 else 95))
			assert_eq(result.status, "COMMITTED")
			log.append_array(result.receipts)
			hp.append(context.read_actor(target).current_hp))
	var rng := sim.random.to_save_data()
	sim.clock.pause(&"menu")
	sim.clock.pause(&"dialog")
	for reason: StringName in [&"menu", &"dialog"]:
		assert_eq(sim.clock.advance(30), 0)
		assert_eq(sim.clock.now_ms, 0)
		assert_eq(sim.clock.root_scope.pending_count(), 3)
		assert_eq(sim.random.to_save_data(), rng)
		assert_true(log.is_empty())
		sim.clock.resume(reason)
	for part: int in parts:
		assert_eq(sim.clock.advance(part), part)
	assert_eq(sim.clock.now_ms, 30)
	assert_eq(sim.clock.root_scope.pending_count(), 0)
	assert_eq(hp, [85.0, 95.0, 0.0])
	assert_true(context.read_actor(target).dead)
	assert_eq(_types({"receipts": log}), ["hit_resolved", "damage_applied", "heal_resolved",
		"health_restored", "hit_resolved", "damage_applied", "entity_died"])
	for i in log.size():
		assert_eq(log[i].event_id, "event_%d" % (i + 1))
		assert_eq(log[i].sim_time_ms, [0, 0, 10, 10, 20, 20, 20][i])
	assert_eq(log.back().payload.actual_amount, 95.0)
	assert_eq(sim.random.to_save_data(), rng)
	if observe:
		assert_eq(observed, log)
	var snapshot := {"log": log, "hp": hp, "rng": rng, "ids": sim.ids.to_save_data()}
	assert_true(runtime.close())
	sim.dispose()
	return snapshot


func test_mk_ac07_equivalent_time_partitions_and_observation() -> void:
	var control := _run_timeline([30], false)
	for parts: Array in [[30], [10, 10, 10], [7, 23]]:
		for observe in [false, true]:
			assert_eq(_run_timeline(parts, observe), control)


const WORLD_BOUNDS := Rect2(0, 0, 10, 8)
const WALL := {"id": "wall", "rect": Rect2(4, 2, 2, 2)}


func _register(world: CombatWorld, actor: CombatRuntime.Actor, pos := Vector2(8, 6), faction := "C") -> CombatWorld.Member:
	return world.register(actor, faction, pos, Vector2(2, 0), Vector2(0.5, 0.5), 0.5)


func test_s02_v1_layout_copy_and_allocation_order() -> void:
	_setup()
	var obstacles := [WALL.duplicate()]
	var world := context.open_world(WORLD_BOUNDS, obstacles)
	var tenth: CombatRuntime.Actor
	for i in 8:
		tenth = _actor(runtime, context, 100, 100)
	assert_true(runtime.bind_actors(context, [tenth]))
	var before := _state()
	assert_not_null(_register(world, tenth))
	assert_not_null(_register(world, target, Vector2(3.5, 3), "B"))
	assert_not_null(_register(world, source, Vector2(0.5, 1), "A"))
	obstacles[0].rect = Rect2()
	var copy := world.snapshot()
	copy.members[0].position = Vector2.ZERO
	copy.members.clear()
	copy.obstacles.clear()
	var read := world.snapshot()
	assert_eq(read.bounds, WORLD_BOUNDS)
	assert_eq(read.obstacles, [WALL])
	var expected := [
		["actor_1", "A", Vector2(0.5, 1)], ["actor_2", "B", Vector2(3.5, 3)], ["actor_10", "C", Vector2(8, 6)]]
	assert_eq(read.members.size(), 3)
	for i in expected.size():
		var row: Dictionary = read.members[i]
		assert_eq([row.actor_id, row.faction, row.position], expected[i])
		assert_eq(row.facing, Vector2.RIGHT)
	assert_eq(_state(), before)


func test_s02_v2_rejection_is_atomic() -> void:
	_setup()
	assert_null(context.open_world(WORLD_BOUNDS, [WALL, WALL]))
	for obstacle in [{"rect": WORLD_BOUNDS}, {"id": "a", "rect": Rect2(-1, 0, 1, 1)}, {"id": 2, "rect": WORLD_BOUNDS}]:
		assert_null(context.open_world(WORLD_BOUNDS, [obstacle]))
	assert_null(context.open_world(Rect2(1e20, 0, 1, 2), []))
	assert_null(context.open_world(WORLD_BOUNDS, [{"id": "beyond", "rect": Rect2(9.5, 1, 0.5000000596046448, 1)}]))
	var world := context.open_world(WORLD_BOUNDS, [WALL])
	assert_null(context.open_world(WORLD_BOUNDS, []))
	var peer := Simulation.new(12345)
	peer.random.create_stream("hits", 777)
	var owner := CombatRuntime.attach(peer, _policy, ["physical"])
	var other := owner.create_context(peer.clock.root_scope, "hits")
	var same_id := _actor(owner, other, 10, 10)
	assert_true(owner.bind_actors(other, [same_id]))
	assert_eq(same_id.id(), source.id())
	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var foreign := _actor(runtime, sibling, 10, 10)
	assert_true(runtime.bind_actors(sibling, [foreign]))
	var before := _state()
	var empty := world.snapshot()
	for actor in [null, CombatRuntime.Actor.new(), same_id, foreign]:
		assert_null(_register(world, actor))
	var pos := Vector2(8, 6)
	var half := Vector2(0.5, 0.5)
	for bad in [
		["A", Vector2(3.5, 3), Vector2.RIGHT, Vector2(0.5000000596046448, 0.5), 0.5],
		["A", Vector2(9.5, 3), Vector2.RIGHT, Vector2(0.5000000596046448, 0.5), 0.5],
		["A", Vector2(0.25, 1), Vector2.RIGHT, half, 0.5], ["A", Vector2(3.75, 3), Vector2.RIGHT, half, 0.5],
		["A", Vector2(NAN, 1), Vector2.RIGHT, half, 0.5], ["A", pos, Vector2.ZERO, half, 0.5],
		["A", pos, Vector2(1e30, 1), half, 0.5], ["A", pos, Vector2(1e-30, 0), half, 0.5],
		["A", pos, Vector2.RIGHT, Vector2.ZERO, 0.5], ["A", pos, Vector2.RIGHT, half, 1e-30],
		["A", Vector2(0.5, 1), Vector2.RIGHT, half, 0.50000000001], ["A", pos, Vector2.RIGHT, half, 3.0], ["  ", pos, Vector2.RIGHT, half, 0.5]]:
		assert_null(world.register(source, bad[0], bad[1], bad[2], bad[3], bad[4]))
		assert_eq(world.snapshot(), empty)
		assert_eq(_state(), before)
	assert_not_null(_register(world, source, Vector2(3.5, 3)))
	var first := world.snapshot()
	assert_null(_register(world, source))
	assert_eq(world.snapshot(), first)
	assert_eq(_state(), before)
	assert_eq(sibling.read_actor(foreign).current_hp, 10.0)
	assert_eq(other.read_actor(same_id).current_hp, 10.0)
	assert_true(owner.close())
	peer.dispose()


func test_s02_v2_contact_below_endpoint_ulp() -> void:
	_setup()
	var shift := 2.0 ** -60
	var half := Vector2(1, 0.5)
	# Each layout has its limiting face at x=1. All inputs are exact binary values.
	for has_wall in [true, false]:
		var bounds := Rect2(-2, -2, 4 if has_wall else 3, 4)
		var obstacles := [{"id": "wall", "rect": Rect2(1, -1, 1, 2)}] if has_wall else []
		var world := context.open_world(bounds, obstacles)
		assert_not_null(world.register(source, "A", Vector2.ZERO, Vector2.RIGHT, half, 0.5))
		var before := world.snapshot()
		var pending := sim.clock.root_scope.pending_count()
		assert_null(world.register(target, "B", Vector2(shift, 0), Vector2.RIGHT, half, 0.5))
		assert_eq(world.snapshot(), before)
		assert_eq(sim.clock.root_scope.pending_count(), pending)
		assert_not_null(world.register(target, "B", Vector2(-shift, 0), Vector2.RIGHT, half, 0.5))
		assert_true(world.close())

	# Both upper endpoints round to 1, but the obstacle extends past the map.
	var offset_bounds := Rect2(shift, -2, 1, 4)
	assert_null(context.open_world(offset_bounds, [{"id": "wall", "rect": Rect2(2 * shift, -1, 1, 2)}]))
	assert_not_null(context.open_world(offset_bounds, [{"id": "wall", "rect": Rect2(shift, -1, 1, 2)}]))


func test_s02_v3_death_removal_and_binding_revocation() -> void:
	_setup(10, 10)
	var world := context.open_world(WORLD_BOUNDS, [])
	var b := _register(world, target)
	var c := _register(world, source)
	var observed := []
	assert_true(world.subscribe("hit_resolved", func(_event): observed.append([world.snapshot().members[1].dead, world.eligible(b)])))
	var lethal := _hit(5)
	assert_eq(_types(context.submit(lethal)), ["hit_resolved", "damage_applied", "entity_died"])
	assert_eq(_types(context.submit(lethal)), [])
	assert_eq(observed, [[true, false]])
	assert_eq(world.snapshot().members[1].position, Vector2(8, 6))
	var calls := []
	var listener := _observe.bind(calls)
	assert_true(world.subscribe("probe", func(_event): assert_true(world.unsubscribe("probe", listener, c))))
	assert_true(world.subscribe("probe", listener, c))
	assert_true(sim.events.emit_event("probe"))
	assert_eq(calls, [])
	assert_true(world.eligible(c))
	assert_true(world.subscribe("probe", listener, c))
	assert_true(world.remove(c))
	assert_eq(sim.events.get_subscription_count(), 2)
	assert_false(world.remove(c))
	assert_eq(world.snapshot().members.size(), 1)
	for i in 2:
		assert_true(runtime.unbind_actor(context, source))
		assert_true(runtime.bind_actors(context, [source]))
		assert_false(world.eligible(c))
		assert_eq(context.read_actor(source).current_hp, 10.0)
		c = _register(world, source)
		assert_true(world.eligible(c))
	assert_true(runtime.retire_actor(source))
	assert_false(world.eligible(c))
	assert_eq(world.snapshot().members.size(), 1)


func test_s02_v4_scoped_world_cleanup(mode = use_parameters(["idle", "raw_paused", "raw_callback"])) -> void:
	_setup()
	var keep := context.open_world(WORLD_BOUNDS, [])
	var sibling := _register(keep, source)
	var peer := Simulation.new(12345)
	peer.random.create_stream("hits", 777)
	var peer_runtime := CombatRuntime.attach(peer, _policy, ["physical"])
	var peer_context := peer_runtime.create_context(peer.clock.root_scope, "hits")
	var peer_actor := _actor(peer_runtime, peer_context, 100, 100)
	assert_true(peer_runtime.bind_actors(peer_context, [peer_actor]))
	var peer_world := peer_context.open_world(WORLD_BOUNDS, [])
	var peer_member := _register(peer_world, peer_actor)
	assert_false(keep.remove(peer_member))
	assert_false(peer_world.eligible(sibling))
	var peer_ticks := []
	var peer_events := []
	assert_true(peer_world.install_tick(20, 20, func(): peer_ticks.append(peer.clock.now_ms)))
	assert_true(peer_world.subscribe("probe", _observe.bind(peer_events)))
	var parent := sim.clock.root_scope.child()
	var ctx := runtime.create_context(parent, "hits")
	var world := ctx.open_world(WORLD_BOUNDS, [])
	var persistent := _actor(runtime, null, 7, 10)
	var local := _actor(runtime, ctx, 10, 10)
	assert_true(runtime.bind_actors(ctx, [persistent, local]))
	var original := ctx.read_actor(persistent)
	var old := _register(world, persistent)
	assert_not_null(_register(world, local))
	var active := []
	var retired := []
	assert_true(world.install_tick(20, 20, func(): retired.append("tick")))
	assert_true(world.subscribe("probe", _observe.bind(retired)))
	assert_true(keep.install_tick(20, 20, func(): active.append("tick")))
	assert_true(keep.subscribe("probe", _observe.bind(active)))
	if mode == "raw_callback":
		sim.clock.after(1, func():
			parent.cancel()
			assert_eq(world.snapshot(), {})
			assert_true(sim.events.emit_event("probe"))
			assert_false(world.close()))
		var reconcile := func(): assert_true(runtime.retire_context(ctx))
		assert_true(sim.clock.connect_advance_completed(reconcile))
		sim.clock.advance(1)
		assert_true(sim.clock.disconnect_advance_completed(reconcile))
	else:
		sim.clock.pause(&"menu")
		if mode == "raw_paused":
			parent.cancel()
			assert_false(world.eligible(old))
			assert_true(sim.events.emit_event("probe"))
		assert_true(runtime.retire_context(ctx))
		sim.clock.resume(&"menu")
	assert_eq(sim.events.get_subscription_count(), 1)
	assert_true(world.close())
	assert_true(world.close())
	assert_eq(world.snapshot(), {})
	assert_eq(parent.pending_count(), 0)
	assert_eq(runtime.read_actor(local), {})
	assert_eq(runtime.read_actor(persistent), original)
	assert_true(keep.eligible(sibling))
	active.clear()
	assert_true(sim.events.emit_event("probe"))
	sim.clock.advance(20)
	assert_eq(active.size(), 2)
	assert_eq(active.back(), "tick")
	assert_eq(retired, [])
	assert_true(peer_world.eligible(peer_member))
	assert_eq(peer_ticks, [])
	assert_eq(peer_events, [])
	assert_true(peer.events.emit_event("probe"))
	peer.clock.advance(20)
	assert_eq(peer_events.size(), 1)
	assert_eq(peer_ticks, [20])
	assert_eq(peer_world.snapshot(), keep.snapshot())
	assert_true(peer_runtime.close())
	peer.dispose()


func test_s02_v5_grid_order_and_reentry(mode = use_parameters([0, 1, 2, 3])) -> void:
	_setup()
	# Mirror the consumer's schedule_input protocol. Only its owner holds this
	# state and only a successful end_activation opens the synchronous input stack.
	var owner := {"scheduled": null, "worlds": {}}
	var admits_input := func(candidate: CombatWorld, encounter: CombatContext) -> bool:
		return owner.scheduled == encounter and owner.worlds[encounter] == candidate
	var world := context.open_world(WORLD_BOUNDS, [], admits_input.bind(context))
	owner.worlds[context] = world
	var order := []
	var token := _register(world, source)
	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var other := sibling.open_world(WORLD_BOUNDS, [], admits_input.bind(sibling))
	owner.worlds[sibling] = other
	var local := _actor(runtime, sibling, 10, 10)
	assert_true(runtime.bind_actors(sibling, [local]))
	var submitted := []
	if mode % 2 == 1:
		assert_true(world.subscribe("grid", func(_e):
			assert_false(world.remove(token))
			assert_false(world.close())
			assert_eq(sim.clock.advance(1), 0)
			assert_push_error("SimulationClock: invalid or reentrant advance")))
	if mode % 2 == 1:
		assert_true(world.subscribe("input_probe", func(_event):
			assert_false(world.remove(token))
			assert_null(_register(world, target))))
	var permit := context.begin_activation()
	sim.clock.at(10, func():
		assert_false(sibling.end_activation(permit))
		assert_false(world.remove(token))
		assert_true(context.end_activation(permit))
		owner.scheduled = context
		order.append(["input", submitted.back()])
		assert_null(_register(other, local))
		assert_true(sim.events.emit_event("input_probe"))
		var temporary := _register(world, target)
		assert_true(world.eligible(temporary))
		assert_true(world.remove(temporary))
		owner.scheduled = null
		assert_null(_register(world, target)))
	assert_true(world.install_tick(10, 10, func():
		var now := sim.clock.now_ms
		assert_null(_register(other, local))
		var temporary := _register(world, target)
		assert_true(world.eligible(temporary))
		assert_true(world.remove(temporary))
		submitted.append(now)
		order.append(["grid", now])
		assert_true(sim.events.emit_event("grid"))))
	sim.clock.pause(&"menu")
	assert_eq(sim.clock.advance(20), 0)
	assert_eq(order, [])
	sim.clock.resume(&"menu")
	for delta: int in ([21] if mode < 2 else [1, 8, 2, 10]):
		sim.clock.advance(delta)
	assert_eq(order, [["grid", 10], ["input", 10], ["grid", 20]])
	assert_eq(world.snapshot().members[0].actor_id, "actor_1")


func test_s02_v6_reopen_releases_only_first_world() -> void:
	_setup(10, 10)
	var w1 := context.open_world(WORLD_BOUNDS, [])
	var first := _register(w1, source)
	var ticks := []
	var events1 := []
	var events2 := []
	var first_tick := func(): ticks.append([w1, sim.clock.now_ms])
	assert_false(w1.install_tick(9223372036854775807, 1, first_tick))
	assert_eq(sim.clock.root_scope.pending_count(), 0)
	assert_eq(sim.clock.next_due_ms(), -1)
	assert_eq(ticks, [])
	assert_true(w1.install_tick(10, 10, first_tick))
	assert_true(w1.subscribe("probe", _observe.bind(events1)))
	var task := runtime._contexts[context].world.tick
	var scope := runtime._contexts[context].world.scope
	var wrapper := runtime._contexts[context].world.subscriptions[0]._forward
	var before := context.read_actor(source)
	sim.clock.advance(5)
	assert_true(w1.close())
	assert_false(task.is_pending())
	assert_eq(scope.pending_count(), 0)
	assert_false(sim.events.is_subscribed("probe", wrapper))
	assert_eq(context.read_actor(source), before)
	assert_true(w1.close())
	var w2 := context.open_world(WORLD_BOUNDS, [])
	assert_eq(w2.snapshot().members, [])
	assert_false(w2.eligible(first))
	assert_false(w2.remove(first))
	assert_true(w2.eligible(_register(w2, source)))
	var tick := func(): ticks.append([w2, sim.clock.now_ms])
	assert_false(w2.install_tick(0, 5, tick))
	assert_false(w2.install_tick(10, 0, tick))
	assert_false(w2.install_tick(10, 9223372036854775807, tick))
	assert_true(w2.install_tick(10, 5, tick))
	assert_false(w2.install_tick(10, 1, tick))
	assert_true(w2.subscribe("probe", _observe.bind(events2)))
	assert_true(w1.close())
	assert_false(w1.install_tick(10, 5, tick))
	assert_true(sim.events.emit_event("probe"))
	sim.clock.advance(16)
	assert_eq(ticks, [[w2, 10], [w2, 20]])
	assert_eq(events1.size(), 0)
	assert_eq(events2.size(), 1)
	assert_eq(sim.clock.root_scope.pending_count(), 1)
	assert_eq(sim.clock.next_due_ms(), 30)


const MOTION_MAP := Rect2(0, 0, 32, 32)
const THIN_WALL := {"id": "thin", "rect": Rect2(8, 0, 0.125, 20)}
const CENTER := Vector2(4, 4)


func _motion_row(member: CombatWorld.Member, delta: Vector2, facing := Vector2.ZERO) -> Dictionary:
	return {"member": member, "delta": delta, "facing": facing}


func _motion_member(world: CombatWorld, actor: CombatRuntime.Actor, pos := CENTER, radius := 0.5) -> CombatWorld.Member:
	return world.register(actor, "party", pos, Vector2.RIGHT, Vector2.ONE, radius)


func _fraction(n_hex: String, d_hex: String) -> Dictionary:
	return {"numerator": n_hex.hex_decode(), "denominator": d_hex.hex_decode()}


# Replay one member's command tape using the actual order -1 dispatch. Expected
# columns: delta, facing input, committed position, committed facing, blocked,
# n/d and (optionally) zero_delta_direction.
func _motion_tape(world: CombatWorld, member: CombatWorld.Member, steps: Array, per_tick := false) -> Array:
	var receipts := []
	var actor_id: String = context.read_actor(source).actor_id
	assert_true(world.install_tick(10, 10, func():
		var i := receipts.size()
		var expected := world.snapshot()
		var start: Vector2 = expected.members[0].position
		var step: Array = steps[i]
		var before := _state()
		var row := _motion_row(member, step[0], step[1])
		if step.size() == 7:
			row.zero_delta_direction = step[6]
		var result := world.commit_motion([row])
		receipts.append(result)
		assert_eq(result, {"step_ms": (i + 1) * 10, "members": [{
			"actor_id": actor_id, "start": start, "position": step[2],
			"facing": step[3], "blocked": step[4], "fraction": step[5]}]})
		expected.members[0].position = step[2]
		expected.members[0].facing = step[3]
		assert_eq(world.snapshot(), expected)
		assert_eq(_state(), before)))
	if per_tick:
		for _step in steps:
			sim.clock.advance(10)
	else:
		sim.clock.advance(steps.size() * 10)
	assert_eq(receipts.size(), steps.size())
	return receipts


func test_s03_v1_translation_turn_and_stop(diagonal = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [])
	var member := _motion_member(world, source)
	var full := _fraction("01", "01")
	if diagonal:
		var unit := Vector2.ONE.normalized()
		var delta := unit * 5
		_motion_tape(world, member, [[delta, Vector2.ONE, CENTER + delta, unit, false, full]])
		assert_almost_eq(CENTER.distance_to(world.snapshot().members[0].position), 5.0, 0.00001)
	else:
		_motion_tape(world, member, [
			[Vector2(5, 0), Vector2.RIGHT, Vector2(9, 4), Vector2.RIGHT, false, full],
			[Vector2(0, 5), Vector2.DOWN, Vector2(9, 9), Vector2.DOWN, false, full],
			[Vector2.ZERO, Vector2.ZERO, Vector2(9, 9), Vector2.DOWN, false, full],
			[Vector2.ZERO, Vector2.LEFT, Vector2(9, 9), Vector2.LEFT, false, full]])


func test_s03_v2_v4_sweep_and_hurt_radius(radius = use_parameters([0.5, 2.0])) -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [THIN_WALL])
	var member := _motion_member(world, source, CENTER, radius)
	var full := _fraction("01", "01")
	_motion_tape(world, member, [
		[Vector2(12, 6), Vector2.ZERO, Vector2(7, 5.5), Vector2.RIGHT, true, _fraction("01", "04")],
		[Vector2(2, 1), Vector2.ZERO, Vector2(7, 5.5), Vector2.RIGHT, true, _fraction("00", "01")],
		[Vector2(0, 2), Vector2.ZERO, Vector2(7, 7.5), Vector2.RIGHT, false, full],
		[Vector2(-2, 0), Vector2.ZERO, Vector2(5, 7.5), Vector2.RIGHT, false, full]])
	assert_eq(world.snapshot().members[0].hurt_radius, radius)


func test_s03_v4_boundary_uses_box_only(radius = use_parameters([0.5, 2.0])) -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [])
	var member := _motion_member(world, source, CENTER, radius)
	_motion_tape(world, member, [
		[Vector2(-5, 0), Vector2.LEFT, Vector2(1, 4), Vector2.LEFT, true, _fraction("03", "05")]])
	assert_eq(world.snapshot().members[0].hurt_radius, radius)


func test_s03_v3_simultaneous_faces(mode = use_parameters(["map", "walls", "reversed", "endpoint"])) -> void:
	_setup(10, 10)
	var walls := [{"id": "x", "rect": Rect2(8, 0, 1, 20)}, {"id": "y", "rect": Rect2(0, 8, 20, 1)}]
	if mode == "reversed":
		walls.reverse()
	var world := context.open_world(MOTION_MAP, [] if mode == "map" else walls)
	var member := _motion_member(world, source)
	var half := _fraction("01", "02")
	var full := _fraction("01", "01")
	if mode == "map":
		_motion_tape(world, member, [
			[Vector2(-6, -6), Vector2.ZERO, Vector2.ONE, Vector2.RIGHT, true, half],
			[Vector2(0, 2), Vector2.ZERO, Vector2(1, 3), Vector2.RIGHT, false, full]])
	elif mode == "endpoint":
		_motion_tape(world, member, [[Vector2(3, 0), Vector2.ZERO, Vector2(7, 4), Vector2.RIGHT, true, full]])
	else:
		_motion_tape(world, member, [[Vector2(6, 6), Vector2.ZERO, Vector2(7, 7), Vector2.RIGHT, true, half]])


func test_s03_v4_members_pass_through_each_other() -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [])
	var a := _motion_member(world, source)
	var b := _motion_member(world, target, Vector2(6, 4))
	var observed := []
	assert_true(world.install_tick(10, 10, func():
		var result := world.commit_motion([_motion_row(b, Vector2.ZERO), _motion_row(a, Vector2(2, 0))])
		var positions := []
		for row: Dictionary in result.members:
			assert_eq(row.blocked, false)
			assert_eq(row.fraction, _fraction("01", "01"))
			positions.append(row.position)
		var snapshot := world.snapshot()
		assert_eq(positions, [snapshot.members[0].position, snapshot.members[1].position])
		observed.append(positions)))
	sim.clock.advance(20)
	assert_eq(observed, [[Vector2(6, 4), Vector2(6, 4)], [Vector2(8, 4), Vector2(6, 4)]])
	assert_eq([context.read_actor(source).current_hp, context.read_actor(target).current_hp], [10.0, 10.0])
	assert_eq(sim.events.recent_events.size(), 0)


func test_s03_v5_exact_face_and_grazing(grazing = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var world := context.open_world(Rect2(-8, -8, 16, 16), [{"id": "face", "rect": Rect2(1, -2, 1, 4)}])
	var member := _motion_member(world, source, Vector2(-1, 2) if grazing else Vector2.ZERO)
	var full := _fraction("01", "01")
	if grazing:
		_motion_tape(world, member, [[Vector2(2, 2), Vector2.ZERO, Vector2(1, 4), Vector2.RIGHT, false, full]])
	else:
		var tiny := Vector2(pow(2.0, -60), 0)
		_motion_tape(world, member, [
			[tiny, Vector2.ZERO, Vector2.ZERO, Vector2.RIGHT, true, _fraction("00", "01")],
			[-tiny, Vector2.ZERO, -tiny, Vector2.RIGHT, false, full],
			[2 * tiny, Vector2.ZERO, Vector2.ZERO, Vector2.RIGHT, true, _fraction("01", "02")]])


func test_s03_v5b_sub_ulp_stop_times(exponent = use_parameters([0, 60, 100])) -> void:
	_setup(10, 10)
	var start := Vector2.ZERO if exponent == 0 else Vector2(pow(2.0, -exponent), 0)
	var world := context.open_world(Rect2(-8, -8, 16, 16), [{"id": "face", "rect": Rect2(2, -2, 1, 4)}])
	var member := _motion_member(world, source, start)
	var expected := _fraction("01", "01")
	if exponent == 60:
		expected = _fraction("0fffffffffffffff", "1000000000000000")
	elif exponent == 100:
		expected = _fraction("0fffffffffffffffffffffffff", "10000000000000000000000000")
	var receipts := _motion_tape(world, member, [[Vector2.RIGHT, Vector2.ZERO, Vector2.RIGHT, Vector2.RIGHT, true, expected]])
	if exponent != 100:
		var fraction: Dictionary = receipts[0].members[0].fraction
		var n := fraction.numerator.hex_encode().hex_to_int() as int
		var d := fraction.denominator.hex_encode().hex_to_int() as int
		# Both denominators divide 2^61. Compare q to the returned stop time
		# in that common integer unit, including the positive stationary tail.
		@warning_ignore("integer_division")
		var stop := n * ((1 << 61) / d)
		assert_eq(((1 << 61) - 1) > stop, exponent == 60)
		assert_eq((1 << 61) - stop, 2 if exponent == 60 else 0)


func _invalid_direction_rows(member: CombatWorld.Member) -> Array:
	var rows := []
	for signs: Variant in [null, Vector2.RIGHT, [1, 0], Vector2i(2, 0), Vector2i(-2, 0),
			Vector2i(0, 2), Vector2i(0, -2), Vector2i(-2147483648, 0)]:
		var row := _motion_row(member, Vector2.ZERO)
		row.zero_delta_direction = signs
		rows.append(row)
	for signs: Vector2i in [Vector2i.RIGHT, Vector2i.DOWN]:
		for amount: float in [1.0, -1.0, 2.0 ** -149, -(2.0 ** -149)]:
			var row := _motion_row(member, Vector2(signs) * amount)
			row.zero_delta_direction = signs
			rows.append(row)
	for key: String in ["member", "delta", "facing", "extra"]:
		var row := _motion_row(member, Vector2.DOWN)
		row.zero_delta_direction = Vector2i.RIGHT
		if key == "extra":
			row.extra = 1
		else:
			row.erase(key)
		rows.append(row)
	return rows


func test_s03_v6_failed_batches_leave_one_commit_and_no_side_effects(marked = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [])
	var a := _motion_member(world, source)
	var stale := _motion_member(world, target)
	assert_true(runtime.unbind_actor(context, target))
	assert_true(runtime.bind_actors(context, [target]))
	var dead_member := _motion_member(world, target)
	assert_eq(_types(context.submit(_hit(5))), ["hit_resolved", "damage_applied", "entity_died"])
	var third := _actor(runtime, context, 10, 10)
	assert_true(runtime.bind_actors(context, [third]))
	var living := _motion_member(world, third)
	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var other := sibling.open_world(MOTION_MAP, [])
	var foreign_actor := _actor(runtime, sibling, 10, 10)
	assert_true(runtime.bind_actors(sibling, [foreign_actor]))
	var foreign := _motion_member(other, foreign_actor)
	var good := _motion_row(a, Vector2.RIGHT, Vector2.DOWN)
	var extra_key := _motion_row(living, Vector2.ONE)
	extra_key.extra = 1
	var notifications := []
	assert_true(world.subscribe("probe", func(_e): notifications.append(true), a))
	var invalid := [
		null, {}, extra_key, {"member": living, "delta": 1, "facing": Vector2.ZERO},
		_motion_row(a, Vector2.ONE), _motion_row(CombatWorld.Member.new(), Vector2.ONE),
		_motion_row(foreign, Vector2.ONE), _motion_row(stale, Vector2.ONE), _motion_row(dead_member, Vector2.ONE),
		_motion_row(living, Vector2(NAN, 0)), _motion_row(living, Vector2(0, INF)),
		_motion_row(living, Vector2(1e38, 0)), _motion_row(living, Vector2.ZERO, Vector2(INF, 0)),
		_motion_row(living, Vector2.ZERO, Vector2(1e-40, 0))]
	if marked:
		good.zero_delta_direction = Vector2i.UP
		invalid.append_array(_invalid_direction_rows(living))
	var flights := []
	var ticks := []
	assert_true(world.install_tick(10, 10, func():
		ticks.append(sim.clock.now_ms)
		var snapshot := world.snapshot()
		var before := _state()
		var facts := _recent_facts()
		var initial_flight: Dictionary = flights[0].read() if marked else {}
		for bad: Variant in invalid:
			for batch: Array in [[good, bad], [bad, good]]:
				assert_eq(world.commit_motion(batch), {})
				assert_eq(world.snapshot(), snapshot)
				assert_eq(_state(), before)
				assert_eq(_recent_facts(), facts)
				if marked:
					assert_eq(flights[0].read(), initial_flight)
					assert_eq(world.next_projectile_contact(), {})
		var result := world.commit_motion([good])
		assert_eq(result.get("step_ms"), 10)
		assert_eq(world.commit_motion([]), {})
		assert_eq(world.snapshot().members[0].position, CENTER + Vector2.RIGHT)
		assert_eq(world.snapshot().members[0].facing, Vector2.DOWN)
		assert_eq(world.snapshot().members[1], snapshot.members[1])
		assert_eq(world.snapshot().members[2], snapshot.members[2])
		if marked:
			assert_eq(world.next_projectile_contact(), {"done": true})
			assert_eq(flights[0].read().position, CENTER + Vector2.RIGHT)
		assert_eq(_state(), before)
		assert_eq(_recent_facts(), facts)))
	if marked:
		flights.append(world.launch(1, a, 0, CENTER, Vector2.RIGHT, 100, 20, 100, PackedStringArray()).flight)
	sim.clock.advance(10)
	assert_eq(ticks, [10])
	assert_true(sim.events.emit_event("probe"))
	assert_eq(notifications, [true])


func test_s03_v6_empty_commit_only_inside_own_dispatch(mixed = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [], func(_world): return true)
	var a := _motion_member(world, source)
	var batch := [_motion_row(a, Vector2.ONE)]
	if mixed:
		var row := _motion_row(_motion_member(world, target), Vector2.DOWN)
		row.zero_delta_direction = Vector2i.LEFT
		batch.append(row)
	var snapshot := world.snapshot()
	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var other := sibling.open_world(MOTION_MAP, [])
	var observations := []
	assert_eq(world.commit_motion(batch), {})
	assert_true(other.install_tick(100, 2, func(): observations.append(["sibling", world.commit_motion(batch)])))
	sim.clock.at(3, func(): observations.append(["input", world.commit_motion(batch)]))
	var completion := func(): observations.append(["completion", world.commit_motion(batch)])
	assert_true(sim.clock.connect_advance_completed(completion))
	assert_true(world.subscribe("probe", func(_e): observations.append(["publication", world.commit_motion(batch)])))
	assert_true(world.install_tick(10, 10, func():
		assert_true(sim.events.emit_event("probe"))
		var empty := world.commit_motion([])
		observations.append(["tick", empty])
		assert_eq(world.commit_motion(batch), {})))
	sim.clock.advance(10)
	assert_true(sim.clock.disconnect_advance_completed(completion))
	assert_eq(observations, [["sibling", {}], ["input", {}], ["publication", {}],
		["tick", {"step_ms": 10, "members": []}], ["completion", {}]])
	assert_eq(world.snapshot().members[0].position, CENTER)
	assert_eq(world.snapshot(), snapshot)


func test_s03_v6_numeric_order_and_copy_ownership(mixed = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var tenth: CombatRuntime.Actor
	for i in 8:
		tenth = _actor(runtime, context, 10, 10)
	assert_true(runtime.bind_actors(context, [tenth]))
	var world := context.open_world(MOTION_MAP, [])
	var a10 := _motion_member(world, tenth)
	var a2 := _motion_member(world, target)
	var steps := []
	assert_true(world.install_tick(10, 10, func():
		var first := _motion_row(a10, Vector2.DOWN)
		if mixed:
			first.zero_delta_direction = Vector2i.LEFT
		var result := world.commit_motion([first, _motion_row(a2, Vector2.RIGHT)])
		first.clear()
		var members: Array = result.members
		assert_eq(result, {"step_ms": 10, "members": [
			{"actor_id": "actor_2", "start": CENTER, "position": CENTER + Vector2.RIGHT,
				"facing": Vector2.RIGHT, "blocked": false, "fraction": _fraction("01", "01")},
			{"actor_id": "actor_10", "start": CENTER, "position": CENTER + Vector2.DOWN,
				"facing": Vector2.RIGHT, "blocked": false, "fraction": _fraction("01", "01")}]})
		steps.append([members[0].actor_id, members[1].actor_id])
		var snapshot := world.snapshot()
		members[0].position = Vector2.ZERO
		members[0].fraction.numerator[0] = 0
		assert_eq(members[1].fraction, _fraction("01", "01"))
		members.clear()
		snapshot.members[1].facing = Vector2.LEFT
		var stored := world.snapshot()
		assert_eq([stored.members[0].position, stored.members[1].position, stored.members[1].facing],
			[CENTER + Vector2.RIGHT, CENTER + Vector2.DOWN, Vector2.RIGHT])))
	sim.clock.advance(10)
	assert_eq(steps, [["actor_2", "actor_10"]])


func test_s03_rounded_segment_cannot_cut_a_grazed_corner() -> void:
	_setup(10, 10)
	# With h=1/8, expanded corner (3/4,1/4) lies on y=x/3.
	# At x=1 the nearest Vector2 stores y just ABOVE 1/3. Its chord
	# would enter the corner obstacle even though both endpoints are legal.
	var obstacles := [{"id": "corner", "rect": Rect2(0, 0.375, 0.625, 1)},
		{"id": "stop", "rect": Rect2(1.125, -1, 1, 3)}]
	var world := context.open_world(Rect2(-8, -8, 16, 16), obstacles)
	var a := _motion_member(world, source, Vector2(-4, -4))
	var b := world.register(target, "party", Vector2.ZERO, Vector2.RIGHT, Vector2(0.125, 0.125), 0.5)
	assert_not_null(b)
	var observations := []
	assert_true(world.install_tick(10, 10, func():
		var before := world.snapshot()
		var valid := _motion_row(a, Vector2.RIGHT, Vector2.LEFT)
		observations.append(world.commit_motion([valid, _motion_row(b, Vector2(3, 1))]))
		assert_eq(world.snapshot(), before)
		assert_eq(world.commit_motion([valid]).get("step_ms"), 10)))
	sim.clock.advance(10)
	assert_eq(observations, [{}])


func test_s03_v7_grid_order_and_paused_tail(mode = use_parameters(["whole", "unit", "irregular"])) -> void:
	var parts := [[15], [10], [15]]
	if mode == "irregular":
		parts = [[7, 8], [3, 7], [7, 8]]
	elif mode == "unit":
		for interval: Array in parts:
			interval.resize(interval[0])
			interval.fill(1)
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [])
	var member := _motion_member(world, source)
	var expected := [Vector2(5, 4), Vector2(6, 4), Vector2(6, 5), Vector2(6, 6)]
	var rows := []
	var ordinary := []
	# Supply the previous segment's displacement directly at the upstream seam.
	assert_true(world.install_tick(10, 10, func():
		var direction := Vector2.RIGHT if rows.size() < 2 else Vector2.DOWN
		var result := world.commit_motion([_motion_row(member, direction, direction)])
		var row: Dictionary = result.members[0]
		rows.append([result.step_ms, row.actor_id, row.position, row.facing, row.blocked, row.fraction])))
	for time: int in [10, 20, 30, 40]:
		sim.clock.at(time, func(): ordinary.append(world.snapshot().members[0].position))
	for interval: Array in parts:
		for duration: int in interval:
			sim.clock.advance(duration)
		if sim.clock.now_ms == 15:
			assert_eq(world.snapshot().members[0].position, expected[0])
		if sim.clock.now_ms == 25:
			sim.clock.pause(&"menu")
			assert_eq(sim.clock.advance(1000), 0)
			assert_eq(world.commit_motion([_motion_row(member, Vector2.LEFT)]), {})
			assert_eq(sim.clock.now_ms, 25)
			assert_eq(rows.size(), 2)
			assert_eq(world.snapshot().members[0].position, expected[1])
			sim.clock.resume(&"menu")
	assert_eq(rows.size(), 4)
	for i in 4:
		assert_eq(rows[i], [(i + 1) * 10, "actor_1", expected[i], Vector2.RIGHT if i < 2 else Vector2.DOWN,
			false, _fraction("01", "01")])
	assert_eq(ordinary, expected)
	assert_eq(context.read_actor(source).current_hp, 10.0)
	assert_eq(sim.events.recent_events.size(), 0)


func test_s03_v7b_blocked_grid_replay(parts = use_parameters([[30], [5, 5, 5, 5, 5, 5], [3, 16, 11]])) -> void:
	_setup(10, 10)
	var world := context.open_world(MOTION_MAP, [THIN_WALL])
	var member := _motion_member(world, source)
	var trace := []
	assert_true(world.install_tick(10, 10, func():
		var result := world.commit_motion([_motion_row(member, Vector2(12, 0))])
		var r: Dictionary = result.members[0]
		trace.append([result.step_ms, r.actor_id, r.start, r.position, r.facing, r.blocked, r.fraction,
			world.snapshot().members[0].position, context.read_actor(source).current_hp, sim.events.recent_events.size()])))
	for duration: int in parts:
		sim.clock.advance(duration)
	var stop := Vector2(7, 4)
	assert_eq(trace.size(), 3)
	for i in 3:
		assert_eq(trace[i], [(i + 1) * 10, "actor_1", CENTER if i == 0 else stop, stop, Vector2.RIGHT, true,
			_fraction("01", "04") if i == 0 else _fraction("00", "01"), stop, 10.0, 0])


func test_s03_contact_rounds_to_feasible_side() -> void:
	_setup(10, 10)
	var world := context.open_world(Rect2(-8, -8, 16, 16), [{"id": "face", "rect": Rect2(4, -2, 1, 4)}])
	var half := Vector2(1.0 + pow(2.0, -23), 1)
	var member := world.register(source, "party", Vector2.ZERO, Vector2.RIGHT, half, 0.5)
	# Exact contact is 3 - 2^-23. The nearest-even 3 penetrates.
	var stop := Vector2(3.0 - pow(2.0, -22), 0)
	_motion_tape(world, member, [[Vector2(4, 0), Vector2.ZERO, stop, Vector2.RIGHT, true,
		_fraction("017fffff", "02000000")]])


func _peer_motion_trace(close_neighbor: Callable) -> Array:
	var peer := Simulation.new(12345)
	peer.random.create_stream("hits", 777)
	var owner := CombatRuntime.attach(peer, _policy, ["physical"])
	var encounter := owner.create_context(peer.clock.root_scope, "hits")
	var actor := _actor(owner, encounter, 10, 10)
	assert_true(owner.bind_actors(encounter, [actor]))
	var world := encounter.open_world(MOTION_MAP, [])
	var member := _motion_member(world, actor)
	var trace := []
	assert_true(world.install_tick(10, 10, func():
		var result := world.commit_motion([_motion_row(member, Vector2.RIGHT)])
		var stored: Dictionary = world.snapshot().members[0]
		trace.append([result, stored.position, encounter.read_actor(actor).current_hp, peer.events.recent_events.size()])))
	peer.clock.advance(10)
	if close_neighbor.is_valid():
		close_neighbor.call(member)
	peer.clock.advance(10)
	assert_true(owner.close())
	peer.dispose()
	return trace


func test_s03_v8_reopened_world_rejects_old_commands_and_preserves_peer_trace() -> void:
	_setup(10, 10)
	var solo := _peer_motion_trace(Callable())
	var old := context.open_world(MOTION_MAP, [])
	var original := _motion_member(old, source)
	var stale_calls := []
	assert_true(old.install_tick(10, 10, func(): stale_calls.append("tick")))
	assert_true(old.subscribe("probe", func(_e): stale_calls.append("event")))
	var interleaved := _peer_motion_trace(func(peer_member: CombatWorld.Member):
		sim.clock.advance(5)
		assert_true(old.remove(original))
		var replacement := _motion_member(old, source)
		assert_true(old.eligible(replacement))
		sim.clock.pause(&"menu")
		assert_true(old.close())
		assert_eq(old.snapshot(), {})
		assert_eq(sim.clock.root_scope.pending_count(), 0)
		assert_eq(sim.events.get_subscription_count(), 0)
		sim.clock.resume(&"menu")
		var reopened := context.open_world(MOTION_MAP, [])
		var fresh := _motion_member(reopened, source)
		var receipts := []
		assert_true(reopened.install_tick(10, 5, func():
			for revoked: CombatWorld.Member in [original, replacement, peer_member]:
				assert_eq(reopened.commit_motion([_motion_row(revoked, Vector2.LEFT)]), {})
			assert_eq(old.commit_motion([_motion_row(replacement, Vector2.LEFT)]), {})
			receipts.append(reopened.commit_motion([_motion_row(fresh, Vector2.DOWN)]))))
		assert_true(old.close())
		assert_eq(sim.events.recent_events.size(), 0)
		assert_true(sim.events.emit_event("probe"))
		sim.clock.advance(5)
		assert_eq(receipts.size(), 1)
		assert_eq(receipts[0].members[0].actor_id, "actor_1")
		assert_eq(reopened.snapshot().members[0].position, CENTER + Vector2.DOWN)
		assert_eq(stale_calls, []))
	assert_eq(interleaved, solo)
	assert_eq(interleaved.size(), 2)
	for i in 2:
		var position := CENTER + (i + 1) * Vector2.RIGHT
		var expected := {"step_ms": (i + 1) * 10, "members": [{"actor_id": "actor_1", "start": CENTER + i * Vector2.RIGHT,
			"position": position, "facing": Vector2.RIGHT, "blocked": false, "fraction": _fraction("01", "01")}]}
		assert_eq(interleaved[i], [expected, position, 10.0, 0])


func test_s03_sub_ulp_competing_faces(reverse = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var walls := [{"id": "a-later", "rect": Rect2(-2, 2, 8, 1)}, {"id": "z-earlier", "rect": Rect2(2, -2, 1, 8)}]
	if reverse:
		walls.reverse()
	var world := context.open_world(Rect2(-8, -8, 16, 16), walls)
	var member := _motion_member(world, source, Vector2(pow(2.0, -60), pow(2.0, -61)))
	# Both candidate times round to binary64 1. The x face is earlier,
	# regardless of obstacle iteration order or lexicographic tie priority.
	_motion_tape(world, member, [[Vector2.ONE, Vector2.ZERO, Vector2.ONE, Vector2.RIGHT, true,
		_fraction("0fffffffffffffff", "1000000000000000")]])


func test_s03_unblocked_endpoint_rounds_inside_map() -> void:
	_setup(10, 10)
	var bounds := Rect2(-pow(2, -26), 0, 4, 32)
	var world := context.open_world(bounds, [])
	var start := Vector2(1 + pow(2, -23), 4)
	var member := _motion_member(world, source, start)
	# The exact endpoint 3 - 2^-23 precedes the face 3 - 2^-26.
	# Nearest-even rounds to 3, outside the exact map.
	var delta := Vector2(2 - pow(2, -22), 0)
	var stored := Vector2(3 - pow(2, -22), 4)
	_motion_tape(world, member, [[delta, Vector2.ZERO, stored, Vector2.RIGHT, false, _fraction("01", "01")]])


func _fixture_rect(values: Array) -> Rect2:
	return Rect2(values[0], values[1], values[2], values[3])


func test_s03_exact_oracle_fixtures(explicit_zero = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var fixture: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://test/oracles/spatial_motion.json"))
	assert_eq(fixture.version, 1.0)
	assert_gte(fixture.cases.size(), 39)
	for sample: Dictionary in fixture.cases:
		var obstacles := []
		for wall: Dictionary in sample.obstacles:
			obstacles.append({"id": wall.id, "rect": _fixture_rect(wall.rect)})
		var world := context.open_world(_fixture_rect(sample.bounds), obstacles)
		var start := Vector2(sample.start[0], sample.start[1])
		var delta := Vector2(sample.delta[0], sample.delta[1])
		var half := Vector2(sample.half[0], sample.half[1])
		var member := world.register(source, "party", start, Vector2.RIGHT, half, sample.radius)
		assert_not_null(member, sample.id)
		var results := []
		assert_true(world.install_tick(10, 10, func():
			var row := _motion_row(member, delta)
			if explicit_zero:
				row.zero_delta_direction = Vector2i.ZERO
			results.append(world.commit_motion([row]))
			if sample.expected.is_empty():
				assert_eq(world.snapshot().members[0].position, start, sample.id)
				assert_false(world.commit_motion([]).is_empty(), sample.id)))
		sim.clock.advance(10)
		assert_eq(results.size(), 1, sample.id)
		var expected: Dictionary = sample.expected
		if expected.is_empty():
			assert_eq(results[0], {}, sample.id)
		else:
			var fraction: Dictionary = expected.fraction
			var position := Vector2(expected.position[0], expected.position[1])
			assert_eq(results[0], {"step_ms": sim.clock.now_ms, "members": [{
				"actor_id": context.read_actor(source).actor_id, "start": start,
				"facing": Vector2.RIGHT, "position": position, "blocked": expected.blocked,
				"fraction": {"numerator": PackedByteArray(fraction.numerator),
					"denominator": PackedByteArray(fraction.denominator)}}]}, sample.id)
		assert_true(world.close())


const CONTACT_MAP := Rect2(-8, -8, 16, 16)
const CONTACT_AXES := [Vector2i.RIGHT, Vector2i.LEFT, Vector2i.DOWN, Vector2i.UP]


func _contact_tape(start: Vector2, walls: Array, steps: Array, bounds := CONTACT_MAP) -> void:
	_setup(10, 10)
	var world := context.open_world(bounds, walls)
	var member := _motion_member(world, source, start, 0.25)
	assert_not_null(member)
	assert_eq(world.snapshot().members[0].position, start)
	_motion_tape(world, member, steps, true)


func test_s11_z1_rounded_flush(mode = use_parameters(["into", "omitted", "zero", "away"])) -> void:
	var u := 2.0 ** -17
	var full := _fraction("01", "01")
	var second := [Vector2(0, u / 8), Vector2.ZERO, Vector2(64, u / 8), Vector2.RIGHT, false, full]
	match mode:
		"into":
			second = [Vector2(0, u / 8), Vector2.ZERO, Vector2(64, 0), Vector2.RIGHT, true,
				_fraction("00", "01"), Vector2i.RIGHT]
		"zero":
			second.append(Vector2i.ZERO)
		"away":
			second.append(Vector2i.LEFT)
	# 64 - U/8 rounds to the face at 64 without entering it in the first tick.
	_contact_tape(Vector2(64 - u / 2, 0), [{"id": "wall", "rect": Rect2(65, -2, 1, 4)}], [
		[Vector2(3 * u / 8, 0), Vector2.ZERO, Vector2(64, 0), Vector2.RIGHT, false, full],
		second], Rect2(0, -8, 128, 16))


func test_s11_z1_delayed_entry(mode = use_parameters(["endpoint", "gap", "half", "mirror", "swap", "both"])) -> void:
	var u := 2.0 ** -17
	var normal := Vector2.DOWN if mode in ["swap", "both"] else Vector2.RIGHT
	if mode in ["mirror", "both"]:
		normal = -normal
	var along := Vector2(normal.y, normal.x)
	var gap := u if mode == "gap" else 0.0
	var y := -u / 8 if mode == "endpoint" else -u / 16
	var bounds := Rect2(-8 * along, 128 * normal + 16 * along).abs()
	var wall := Rect2((65 + gap) * normal + along, normal + 2 * along).abs()
	var flush := 64 * normal
	var stop := flush + (u / 16) * along if mode == "gap" else flush
	var full := _fraction("01", "01")
	_contact_tape((64 - u / 2) * normal + y * along, [{"id": "wall", "rect": wall}], [
		[(3 * u / 8) * normal, Vector2.ZERO, flush + y * along, Vector2.RIGHT, false, full],
		[(u / 8) * along, Vector2.ZERO, stop, Vector2.RIGHT, mode != "gap",
			full if mode in ["endpoint", "gap"] else _fraction("01", "02"), Vector2i(normal)]], bounds)


func test_s11_z2_zero_travel_then_subnormal(signs = use_parameters(CONTACT_AXES)) -> void:
	var normal := Vector2(signs)
	var along := Vector2(normal.y, normal.x)
	var wall := Rect2(normal - 2 * along, normal + 4 * along).abs()
	var tiny := normal * (2.0 ** -149)
	var zero := Vector2.ZERO
	var full := _fraction("01", "01")
	var into := [zero, zero, zero, Vector2.RIGHT, true, _fraction("00", "01"), signs]
	var away := [zero, zero, zero, Vector2.RIGHT, false, full, -signs]
	_contact_tape(zero, [{"id": "wall", "rect": wall}], [
		into, into, away, away, [-tiny, zero, -tiny, Vector2.RIGHT, false, full]])


func test_s11_z2_positive_subnormal_gap(signs = use_parameters(CONTACT_AXES)) -> void:
	var normal := Vector2(signs)
	var along := Vector2(normal.y, normal.x)
	var wall := Rect2(normal - 2 * along, normal + 4 * along).abs()
	var tiny := normal * (2.0 ** -149)
	var full := _fraction("01", "01")
	assert_ne(tiny, Vector2.ZERO)
	assert_eq(tiny.length(), 0.0)
	_contact_tape(-tiny, [{"id": "wall", "rect": wall}], [
		[Vector2.ZERO, Vector2.ZERO, -tiny, Vector2.RIGHT, false, full, signs],
		[tiny, Vector2.ZERO, Vector2.ZERO, Vector2.RIGHT, true, full]])


func test_s11_z2_open_corner(signs = use_parameters(CONTACT_AXES)) -> void:
	var along := Vector2i(signs.y, signs.x)
	var corner := Vector2(signs + along)
	var z := Vector2.ZERO
	var full := _fraction("01", "01")
	_contact_tape(z, [{"id": "corner", "rect": Rect2(corner, corner).abs()}], [
		[Vector2(-0.0, -0.0), z, z, Vector2.RIGHT, true, _fraction("00", "01"), signs + along],
		[z, z, z, Vector2.RIGHT, false, full, signs],
		[z, z, z, Vector2.RIGHT, false, full, signs - along],
		[-Vector2(along), z, -Vector2(along), Vector2.RIGHT, false, full, signs]])


func test_s11_z2_map_and_facing(signs = use_parameters(CONTACT_AXES)) -> void:
	var start := Vector2(signs) * 7
	var delta := Vector2(signs.y, signs.x) * 2
	_contact_tape(start, [], [
		[delta, Vector2.DOWN, start, Vector2.DOWN, true, _fraction("00", "01"), signs],
		[delta, Vector2.ZERO, start + delta, Vector2.DOWN, false, _fraction("01", "01")]])


func test_s11_z2_map_away_or_gap(mode = use_parameters(["away", "gap"])) -> void:
	var start := Vector2(7 - 2.0 ** -21 if mode == "gap" else 7, 0)
	var signs := Vector2i.RIGHT if mode == "gap" else Vector2i.LEFT
	_contact_tape(start, [], [[Vector2(0, 2), Vector2.ZERO, Vector2(start.x, 2), Vector2.RIGHT,
		false, _fraction("01", "01"), signs]])


func test_s11_z2_map_corner_and_coincident_faces(signs = use_parameters([
		Vector2i.ONE, Vector2i.LEFT, Vector2i.RIGHT])) -> void:
	var start := Vector2(7, 7) if signs == Vector2i.ONE else Vector2.ZERO
	var bounds := CONTACT_MAP if signs == Vector2i.ONE else Rect2(-1, -8, 2, 16)
	_contact_tape(start, [], [[Vector2.ZERO, Vector2.ZERO, start, Vector2.RIGHT,
		true, _fraction("00", "01"), signs]], bounds)


func test_s11_z2_exact_far_face_gap(map_edge = use_parameters([true, false])) -> void:
	# Both far faces would appear flush if calculated via Rect2.end.
	var start := Vector2(2, 0) if map_edge else Vector2.ZERO
	var bounds := Rect2(-1.5 + 2.0 ** -23, -8, 4.5, 16) if map_edge else CONTACT_MAP
	var wall := Rect2(-2, -2, 1 - 2.0 ** -24, 4)
	var signs := Vector2i.RIGHT if map_edge else Vector2i.LEFT
	_contact_tape(start, [] if map_edge else [{"id": "wall", "rect": wall}], [
		[Vector2.DOWN, Vector2.ZERO, start + Vector2.DOWN, Vector2.RIGHT, false,
			_fraction("01", "01"), signs]], bounds)


# Verify the private tie-break and face mask alongside the public receipts.
func _check_first_contact(start: Vector2, walls: Array, first_id: String, normals: int) -> void:
	const Sweep = preload("res://addons/mkit/modules/combat/simulation/motion_sweep.gd")
	var origin := Sweep._components(start)
	var half := Sweep._components(Vector2.ONE)
	var solids: Dictionary[String, Array] = {}
	for wall: Dictionary in walls:
		solids[wall.id] = Sweep._faces(wall.rect, origin, half, false)
	var map := Sweep._faces(CONTACT_MAP, origin, half, true)
	var contact := Sweep._sweep(map, solids, Sweep._components(Vector2.DOWN), Vector2i.RIGHT)
	assert_eq([contact.blocked, contact.first_id, contact.normals], [true, first_id, normals])


func test_s11_z3_exact_order(mode = use_parameters(["tie", "tie_reversed", "earlier", "earlier_reversed"])) -> void:
	var start := Vector2(0, 2.0 ** -60)
	var earlier: bool = mode.begins_with("earlier")
	var walls := [{"id": "b", "rect": Rect2(1, 2, 1, 1)},
		{"id": "a", "rect": Rect2(-1, 1.5 if earlier else 2, 1, 1)}]
	if mode.ends_with("reversed"):
		walls.reverse()
	var fraction := _fraction("07ffffffffffffff" if earlier else "0fffffffffffffff", "1000000000000000")
	_contact_tape(start, walls, [[Vector2.DOWN, Vector2.ZERO, Vector2(0, 0.5 if earlier else 1),
		Vector2.RIGHT, true, fraction, Vector2i.RIGHT]])
	_check_first_contact(start, walls, "a", 2)


func test_s11_z3_simultaneous_map_and_obstacle() -> void:
	var start := Vector2(7, 0)
	var walls := [{"id": "wall", "rect": Rect2(6, 1, 1, 1)}]
	_contact_tape(start, walls, [[Vector2.DOWN, Vector2.ZERO, start, Vector2.RIGHT,
		true, _fraction("00", "01"), Vector2i.RIGHT]])
	_check_first_contact(start, walls, "", 3)


func test_s11_z4_flight_uses_committed_motion(mode = use_parameters(["retry", "direct", "omitted", "stationary"])) -> void:
	_setup(10, 10)
	var world := context.open_world(Rect2(0, 0, 16, 16), [{"id": "wall", "rect": Rect2(7, 5, 1, 2)}])
	var origin := Vector2(2, 4)
	var start := Vector2(6, 4) if mode == "stationary" else Vector2(6, 2)
	var friend := _motion_member(world, source, origin, 0.25)
	var enemy := world.register(target, "enemy", start, Vector2.RIGHT, Vector2.ONE, 0.25)
	var flights := []
	var observed := []
	assert_true(world.install_tick(10, 10, func():
		var before := _state()
		var snapshot := world.snapshot()
		var initial: Dictionary = flights[0].read()
		var row := _motion_row(enemy, Vector2(0, 4))
		if mode == "retry":
			row.zero_delta_direction = Vector2i.ONE
			assert_eq(world.commit_motion([row]), {})
			assert_eq(world.next_projectile_contact(), {})
			assert_eq(flights[0].read(), initial)
			assert_eq(world.snapshot(), snapshot)
			assert_eq(_state(), before)
		var blocked: bool = mode != "omitted"
		var stop := Vector2(6, 4) if blocked else Vector2(6, 6)
		var fraction := _fraction("01", "01")
		if blocked:
			row.zero_delta_direction = Vector2i.RIGHT
			fraction = _fraction("00", "01") if mode == "stationary" else _fraction("01", "02")
		var motion := world.commit_motion([row])
		assert_eq(motion, {"step_ms": 10, "members": [{"actor_id": "actor_2", "start": start,
			"position": stop, "facing": Vector2.RIGHT, "blocked": blocked, "fraction": fraction}]})
		assert_eq(world.commit_motion([row]), {})
		row.clear()
		motion.members[0].position = Vector2.ZERO
		motion.members[0].fraction.numerator[0] = 99
		snapshot.members[1].position = stop
		assert_eq(world.snapshot(), snapshot)
		if blocked:
			# The target is stationary at (6,4) when 2 + 5u first reaches 5.75.
			var hit := {"sequence": 1, "source_id": "actor_1", "target_id": "actor_2",
				"at_ms": 10, "a": 0, "b": 10, "u": 0.75, "position": Vector2(5.75, 4),
				"target_position": Vector2(6, 4)}
			var end := hit.duplicate()
			end.reason = "target"
			assert_eq(world.next_projectile_contact(), {"done": false, "source": friend,
				"target": enemy, "hit": hit, "end": end})
			assert_eq(flights[0].read().end, end)
		assert_eq(world.next_projectile_contact(), {"done": true})
		assert_eq(_state(), before)
		observed.append(sim.clock.now_ms)))
	var release := world.launch(1, friend, 0, origin, Vector2.RIGHT, 500, 20, 100, PackedStringArray(["enemy"]))
	assert_true(release.ok)
	flights.append(release.flight)
	sim.clock.advance(10)
	assert_eq(observed, [10])
	assert_true(runtime.is_context_live(context))
	var flight: Dictionary = release.flight.read()
	if mode == "omitted":
		assert_eq([flight.status, flight.position], ["active", Vector2(7, 4)])
	else:
		assert_eq([flight.status, flight.position], ["ended", Vector2(5.75, 4)])


const TARGET_MAP := Rect2(-32, -32, 64, 64)
const ENEMIES := ["enemy"]


func _target_member(world: CombatWorld, actor: CombatRuntime.Actor, pos: Vector2,
		faction := "enemy", radius := 1.0) -> CombatWorld.Member:
	var member := world.register(actor, faction, pos, Vector2.RIGHT, Vector2(0.25, 0.25), radius)
	assert_not_null(member)
	return member


func _target_reads(world: CombatWorld, origin: CombatWorld.Member,
		factions := PackedStringArray(ENEMIES), radius := 3.0) -> Array:
	return [world.query_nearest(origin, factions), world.query_circle(origin, factions, radius),
		world.query_direction(origin, factions, Vector2.RIGHT, 1, 2, radius, CombatWorld.RadialMode.HURT_CIRCLE)]


func _target_result(ids: Array) -> Dictionary:
	return {"actor_ids": PackedStringArray(ids)}


func _all_target_results(ids: Array) -> Array:
	return [_target_result(ids), _target_result(ids), _target_result(ids)]


func _target_state(world: CombatWorld, actors: Array) -> Array:
	return [world.snapshot(), _state(), actors.map(func(actor): return runtime.read_actor(actor)),
		_recent_facts(), sim.clock.now_ms, sim.clock.next_due_ms()]


func _fixture_vector(encoded: String) -> Vector2:
	var bytes := encoded.hex_decode()
	return Vector2(bytes.decode_float(0), bytes.decode_float(4))


func test_s04_exact_target_oracle_fixtures() -> void:
	var fixture: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://test/oracles/spatial_targets.json"))
	assert_eq(fixture.version, 1.0)
	assert_gt(fixture.cases.size(), 0)
	for sample: Array in fixture.cases:
		_setup()
		var world := context.open_world(TARGET_MAP, [])
		var origin := _target_member(world, source, _fixture_vector(sample[1]), "party")
		var actors: Array = [null, source, target]
		var largest := 2
		for row: Array in sample[2]:
			largest = maxi(largest, int(row[0]))
		while actors.size() <= largest:
			var actor := _actor(runtime, context, 100, 100)
			assert_true(runtime.bind_actors(context, [actor]))
			actors.append(actor)
		for row: Array in sample[2]:
			_target_member(world, actors[int(row[0])], _fixture_vector(row[1]), "enemy",
				String(row[2]).hex_decode().decode_double(0))
		var before := _target_state(world, actors.slice(1))
		for check: Array in sample[3]:
			var result: Dictionary
			var radius := String(check[1]).hex_decode().decode_double(0)
			match check[0]:
				"nearest":
					result = world.query_nearest(origin, PackedStringArray(ENEMIES))
				"circle":
					result = world.query_circle(origin, PackedStringArray(ENEMIES), radius)
				"direction":
					result = world.query_direction(origin, PackedStringArray(ENEMIES), _fixture_vector(check[2]),
						String(check[3]).to_int(), String(check[4]).to_int(), radius, int(check[5]))
				_:
					fail_test("Unknown oracle query: " + str(check[0]))
			assert_eq(result, _target_result(check[6]), "%s %s" % [sample[0], str(check)])
		assert_eq(_target_state(world, actors.slice(1)), before, sample[0])
		assert_true(runtime.close())
		sim.dispose()
		runtime = null
		sim = null


func test_s04_04_target_reads_follow_committed_motion(parts = use_parameters([[30], [5, 5, 5, 5, 5, 5], [3, 16, 11]])) -> void:
	_setup()
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	_target_member(world, target, Vector2(-2, 0))
	var other := _actor(runtime, context, 100, 100)
	assert_true(runtime.bind_actors(context, [other]))
	_target_member(world, other, Vector2(4, 0))
	var initial := [_target_result(["actor_2", "actor_3"]), _target_result(["actor_2"]), _target_result([])]
	var moved := [_target_result(["actor_3", "actor_2"]), _target_result(["actor_3"]), _target_result(["actor_3"])]
	var reads := []
	var observe := func():
		var before := _target_state(world, [source, target, other])
		reads.append([sim.clock.now_ms, _target_reads(world, origin, PackedStringArray(ENEMIES), 2)])
		assert_eq(_target_state(world, [source, target, other]), before)
	observe.call()
	sim.clock.pause(&"menu")
	assert_eq(sim.clock.advance(1000), 0)
	observe.call()
	sim.clock.resume(&"menu")
	assert_true(world.install_tick(10, 10, func():
		if sim.clock.now_ms == 10:
			observe.call()
			var receipt := world.commit_motion([_motion_row(origin, Vector2(2, 0))])
			assert_eq(receipt.get("step_ms"), 10)
			assert_eq(receipt.members[0].position, Vector2(2, 0))
			observe.call()))
	sim.clock.at(5, observe)
	sim.clock.at(10, observe)
	sim.clock.at(15, observe)
	assert_true(sim.clock.connect_advance_completed(func():
		if sim.clock.now_ms == 30:
			observe.call()))
	for duration: int in parts:
		sim.clock.advance(duration)
	assert_eq(reads, [[0, initial], [0, initial], [5, initial], [10, initial],
		[10, moved], [10, moved], [15, moved], [30, moved]])


func test_s04_05_target_reads_use_current_life_and_exact_world_membership() -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	var doomed := _target_member(world, target, Vector2.RIGHT)
	var remaining := _actor(runtime, context, 10, 10)
	var ally := _actor(runtime, context, 10, 10)
	var neutral := _actor(runtime, context, 10, 10)
	var unregistered := _actor(runtime, context, 10, 10)
	assert_true(runtime.bind_actors(context, [remaining, ally, neutral, unregistered]))
	var other := _target_member(world, remaining, Vector2(2, 0))
	_target_member(world, ally, Vector2.ZERO, "party")
	_target_member(world, neutral, Vector2.ZERO, "neutral")

	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var sibling_actor := _actor(runtime, sibling, 10, 10)
	assert_true(runtime.bind_actors(sibling, [sibling_actor]))
	var sibling_world := sibling.open_world(TARGET_MAP, [])
	var sibling_member := _target_member(sibling_world, sibling_actor, Vector2.ZERO)
	var peer := Simulation.new(12345)
	peer.random.create_stream("hits", 777)
	var peer_runtime := CombatRuntime.attach(peer, _policy, ["physical"])
	var peer_context := peer_runtime.create_context(peer.clock.root_scope, "hits")
	var peer_source := _actor(peer_runtime, peer_context, 10, 10)
	var peer_actor := _actor(peer_runtime, peer_context, 10, 10)
	assert_true(peer_runtime.bind_actors(peer_context, [peer_source, peer_actor]))
	var peer_world := peer_context.open_world(TARGET_MAP, [])
	var peer_origin := _target_member(peer_world, peer_source, Vector2.ZERO, "party")
	var peer_member := _target_member(peer_world, peer_actor, Vector2.RIGHT)
	assert_eq(peer_context.read_actor(peer_actor).actor_id, context.read_actor(target).actor_id)
	var peer_before := [peer_world.snapshot(), peer_context.read_actor(peer_actor),
		peer.ids.to_save_data(), peer.random.to_save_data(), peer.clock.now_ms]
	for bad_source: CombatWorld.Member in [null, CombatWorld.Member.new(), sibling_member, peer_member]:
		assert_eq(_target_reads(world, bad_source), [{}, {}, {}])
		assert_eq(_attack(world, bad_source, 1), {})
	assert_eq(_target_reads(peer_world, doomed), [{}, {}, {}])
	assert_eq(_attack(peer_world, doomed, 1), {})
	assert_eq(_target_reads(world, origin), _all_target_results(["actor_2", "actor_3"]))
	assert_eq(_target_reads(world, origin, PackedStringArray(["enemy", "party"])),
		_all_target_results(["actor_4", "actor_2", "actor_3"]))

	var first_facts := []
	var listener := func(event: DomainEvent):
		var before := _target_state(world, [source, target, remaining])
		first_facts.append([event.event_type, _target_reads(world, origin), _target_reads(world, doomed)])
		assert_eq(_target_state(world, [source, target, remaining]), before)
	assert_true(world.subscribe("hit_resolved", listener))
	var lethal := _hit(5)
	assert_eq(_types(context.submit(lethal)), ["hit_resolved", "damage_applied", "entity_died"])
	assert_eq(first_facts, [["hit_resolved", _all_target_results(["actor_3"]), [{}, {}, {}]]])
	assert_eq(_target_reads(world, origin), _all_target_results(["actor_3"]))
	assert_true(world.snapshot().members[1].dead)
	assert_true(world.remove(other))
	assert_eq(_target_reads(world, other), [{}, {}, {}])
	assert_eq(_target_reads(world, origin), _all_target_results([]))
	assert_eq(context.read_actor(remaining).current_hp, 10.0)
	assert_eq(_target_reads(sibling_world, sibling_member), _all_target_results([]))
	assert_eq(_target_reads(peer_world, peer_origin), _all_target_results(["actor_2"]))
	assert_eq([peer_world.snapshot(), peer_context.read_actor(peer_actor), peer.ids.to_save_data(),
		peer.random.to_save_data(), peer.clock.now_ms], peer_before)
	assert_true(peer_runtime.close())
	peer.dispose()


func test_s04_06_parameter_rejection_faction_rules_and_result_ownership() -> void:
	_setup()
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	_target_member(world, target, Vector2.RIGHT)
	var spaced := _actor(runtime, context, 100, 100)
	assert_true(runtime.bind_actors(context, [spaced]))
	var spaced_member := _target_member(world, spaced, Vector2(2, 0), " enemy ")
	var reference := Simulation.new(12345)
	reference.random.create_stream("hits", 777)
	reference.ids.from_save_data(sim.ids.to_save_data())
	var before := _target_state(world, [source, target, spaced])
	var empty := PackedStringArray()
	var blank := PackedStringArray(["enemy", " \t\n"])
	assert_eq(_target_reads(world, origin, blank), [{}, {}, {}])
	assert_eq(_target_reads(world, origin, empty), _all_target_results([]))
	assert_eq(_target_reads(world, origin, PackedStringArray(["Enemy", "enemy "])), _all_target_results([]))
	assert_eq(_target_reads(world, origin, PackedStringArray([" enemy "])), _all_target_results(["actor_3"]))
	for list: PackedStringArray in [PackedStringArray(ENEMIES), empty]:
		for radius: float in [-1.0, NAN, INF, -INF]:
			assert_eq(world.query_circle(origin, list, radius), {})
			assert_eq(world.query_direction(origin, list, Vector2.RIGHT, 1, 1, radius, CombatWorld.RadialMode.CENTER), {})
		for facing: Vector2 in [Vector2.ZERO, Vector2(NAN, 0), Vector2(0, INF), Vector2(-INF, 0)]:
			assert_eq(world.query_direction(origin, list, facing, 1, 1, 4, CombatWorld.RadialMode.CENTER), {})
		for ratio: Array in [[0, 0], [0, -1], [2, 1], [-2, 1], [-9223372036854775807 - 1, 9223372036854775807]]:
			assert_eq(world.query_direction(origin, list, Vector2.RIGHT,
				ratio[0], ratio[1], 4, CombatWorld.RadialMode.CENTER), {})
		assert_eq(world.query_direction(origin, list, Vector2.RIGHT, 1, 1, 4, 2), {})
		assert_eq(world.query_direction(origin, list, Vector2.RIGHT, 1, 1, 4, 1 << 32), {})
	for list: PackedStringArray in [PackedStringArray(["enemy", " enemy "]),
			PackedStringArray([" enemy ", "enemy", "enemy"])]:
		var results := _target_reads(world, origin, list)
		assert_eq(results, _all_target_results(["actor_2", "actor_3"]))
		for result: Dictionary in results:
			var ids: PackedStringArray = result.actor_ids
			ids[0] = "modified"
			result.erase("actor_ids")
		assert_eq(_target_reads(world, origin, list), _all_target_results(["actor_2", "actor_3"]))
	assert_eq(_target_state(world, [source, target, spaced]), before)
	for i in 3:
		assert_eq(sim.random.stream("hits").randi(), reference.random.stream("hits").randi())
		assert_eq(sim.ids.next_id("actor"), reference.ids.next_id("actor"))
	reference.dispose()

	assert_true(world.remove(spaced_member))
	assert_true(runtime.unbind_actor(context, target))
	assert_eq(_target_reads(world, origin), _all_target_results([]))
	assert_true(runtime.bind_actors(context, [target]))
	_target_member(world, target, Vector2.RIGHT)
	assert_eq(_target_reads(world, origin), _all_target_results(["actor_2"]))
	assert_true(runtime.retire_actor(target))
	assert_eq(_target_reads(world, origin), _all_target_results([]))
	assert_true(runtime.unbind_actor(context, source))
	assert_eq(_target_reads(world, origin), [{}, {}, {}])
	assert_true(runtime.bind_actors(context, [source]))
	var rebound := _target_member(world, source, Vector2.ZERO, "party")
	assert_eq(_target_reads(world, rebound), _all_target_results([]))
	assert_eq(_target_reads(world, origin), [{}, {}, {}])
	assert_true(world.close())
	var reopened := context.open_world(TARGET_MAP, [])
	var fresh := _target_member(reopened, source, Vector2.ZERO, "party")
	assert_eq(_target_reads(world, rebound), [{}, {}, {}])
	assert_eq(_target_reads(reopened, rebound), [{}, {}, {}])
	assert_eq(_target_reads(reopened, fresh), _all_target_results([]))


func test_s04_query_rejects_raw_cancellation_before_cleanup() -> void:
	_setup()
	var keep := context.open_world(TARGET_MAP, [])
	var kept := _target_member(keep, source, Vector2.ZERO)
	var parent := sim.clock.root_scope.child()
	var cancelled := runtime.create_context(parent, "hits")
	var world := cancelled.open_world(TARGET_MAP, [])
	var actor := _actor(runtime, cancelled, 100, 100)
	assert_true(runtime.bind_actors(cancelled, [actor]))
	var member := _target_member(world, actor, Vector2.ZERO)
	sim.clock.after(1, func():
		assert_eq(_target_reads(world, member), _all_target_results([]))
		parent.cancel()
		assert_eq(_target_reads(world, member), [{}, {}, {}])
		assert_eq(_target_reads(keep, kept), _all_target_results([])))
	sim.clock.advance(1)
	assert_true(runtime.retire_context(cancelled))
	assert_eq(_target_reads(world, member), [{}, {}, {}])
	assert_eq(_target_reads(keep, kept), _all_target_results([]))


func test_s04_query_rejects_a_faulted_world() -> void:
	_setup(100, 100, {}, 1)
	var world := context.open_world(TARGET_MAP, [])
	var member := _target_member(world, source, Vector2.ZERO, "party")
	_target_member(world, target, Vector2.RIGHT)
	assert_eq(_target_reads(world, member), _all_target_results(["actor_2"]))
	sim.clock.at(0, func(): pass)
	sim.clock.at(0, func(): pass)
	sim.clock.advance(0)
	assert_push_error("SimulationClock: same-time task limit")
	assert_true(sim.clock.is_faulted())
	assert_eq(_target_reads(world, member), [{}, {}, {}])


func test_s04_query_load_reference() -> void:
	_setup()
	var world := context.open_world(TARGET_MAP, [])
	_target_member(world, source, Vector2.ZERO, "party")
	var enemies: Array[CombatWorld.Member] = []
	var directions: Array[Vector2] = []
	for index in 32:
		var actor := target
		if index > 0:
			actor = _actor(runtime, context, 100, 100)
			assert_true(runtime.bind_actors(context, [actor]))
		var position := Vector2(4 + index % 8, -2 + (index >> 3))
		enemies.append(_target_member(world, actor, position))
		directions.append(-position)
	var party := PackedStringArray(["party"])
	var expected := _target_result(["actor_1"])
	var bursts := []
	assert_true(world.install_tick(10, 10, func():
		if sim.clock.now_ms % 100 != 0:
			return
		var valid := true
		for index in enemies.size():
			var nearest := world.query_nearest(enemies[index], party)
			var direction := world.query_direction(enemies[index], party, directions[index],
				1, 4, 24, CombatWorld.RadialMode.HURT_CIRCLE)
			valid = valid and nearest == expected and direction == expected
		bursts.append(valid)))
	for index in 500:
		sim.clock.advance(10)
	bursts.clear()
	var ticks := PackedInt64Array()
	for index in 1000:
		var start_us := Time.get_ticks_usec()
		sim.clock.advance(10)
		ticks.append(Time.get_ticks_usec() - start_us)
	ticks.sort()
	assert_eq(bursts.size(), 100)
	assert_false(bursts.has(false))
	print("S04 query-only load: 1000 ticks, 6400 queries, p50=%d us p95=%d us p99=%d us max=%d us" %
		[ticks[499], ticks[949], ticks[989], ticks[-1]])


const ATTACK_CIRCLE := {"kind": "circle", "radius": 4.0}
const ATTACK_RECT := {"kind": "rect", "half_extents": Vector2(2, 1)}


func _expected_attack(sequence: int, at_ms: int, targets: Dictionary,
		shape: Dictionary, anchor := Vector2.ZERO, facing := Vector2.RIGHT) -> Dictionary:
	var facts := []
	for id: String in targets:
		facts.append({"sequence": sequence, "at_ms": at_ms, "source_id": "actor_1", "target_id": id,
			"source_position": Vector2.ZERO, "target_position": targets[id], "anchor": anchor,
			"facing": facing, "shape": shape.duplicate()})
	return {"sequence": sequence, "at_ms": at_ms, "facts": facts}


func _attack(world: CombatWorld, member: CombatWorld.Member, sequence: int,
		shape := ATTACK_CIRCLE, anchor := Vector2.ZERO, facing := Vector2.RIGHT) -> Dictionary:
	return world.judge_attack(sequence, member, sim.clock.now_ms, anchor, facing, shape, PackedStringArray(ENEMIES))


func test_s05_01_committed_motion(shape = use_parameters([{"kind": "circle", "radius": 2.0}, ATTACK_RECT])) -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	var circle: bool = shape.kind == "circle"
	var start := Vector2(4, 0) if circle else Vector2(0, 3)
	var delta := Vector2.LEFT if circle else Vector2.UP
	var moving := _target_member(world, target, start)
	assert_eq(_attack(world, origin, 1, shape), _expected_attack(1, 0, {}, shape))
	assert_true(world.install_tick(10, 10, func():
		var first := sim.clock.now_ms == 10
		var seq := 2 if first else 4
		assert_eq(_attack(world, origin, seq, shape), {})
		var motion := world.commit_motion([_motion_row(moving, delta if first else -delta)])
		assert_eq(motion.members[0].position, start + delta if first else start)
		assert_eq(_attack(world, origin, seq, shape), _expected_attack(seq, sim.clock.now_ms,
			{"actor_2": start + delta} if first else {}, shape))))
	sim.clock.advance(15)
	assert_eq(_attack(world, origin, 3, shape), _expected_attack(3, 15, {"actor_2": start + delta}, shape))
	sim.clock.advance(5)
	assert_eq(context.read_actor(target).current_hp, 10.0)
	assert_eq(sim.events.recent_events.size(), 0)


func test_s05_02_oriented_rectangle_oracle(direction = use_parameters([Vector2(0, 2), Vector2(3, 4), Vector2(6, 8)])) -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	var anchor := Vector2(5, 5)
	var vertical: bool = direction.x == 0
	var half := Vector2(2, 1) if vertical else Vector2(5, 2)
	var shape := {"kind": "rect", "half_extents": half}
	var points := [anchor, Vector2(5, 8), Vector2(7, 7), Vector2(7, 8)] if vertical else [
		anchor + Vector2(3, 4), anchor + Vector2(-4, 3)]
	var expected := {}
	for index in points.size():
		var actor := target
		if index > 0:
			actor = _actor(runtime, context, 10, 10)
			assert_true(runtime.bind_actors(context, [actor]))
		var point: Vector2 = points[index]
		_target_member(world, actor, point)
		# Independent nearest point in the rectangle's local basis.
		var offset := point - anchor
		var u: Vector2 = direction.normalized()
		var local := Vector2(offset.dot(u), offset.dot(u.orthogonal()))
		var distance := local.distance_squared_to(local.clamp(-half, half))
		assert_eq(distance, [0.0, 1.0, 1.0, 2.0][index] if vertical else [0.0, 9.0][index])
		if distance <= 1:
			expected[context.read_actor(actor).actor_id] = point
	assert_eq(_attack(world, origin, 1, shape, anchor, direction),
		_expected_attack(1, 0, expected, shape, anchor, direction))


func test_s05_03_numeric_order_and_exact_members() -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	for i in 7:
		var excluded := _actor(runtime, context, 10, 10)
		assert_true(runtime.bind_actors(context, [excluded]))
		_target_member(world, excluded, Vector2.ZERO, "neutral" if i % 2 else "party")
	var last := _actor(runtime, context, 10, 10)
	assert_true(runtime.bind_actors(context, [last]))
	var ten := _target_member(world, last, Vector2.RIGHT)
	var two := _target_member(world, target, Vector2(5, 0))
	var expected := _expected_attack(1, 0, {"actor_2": Vector2(5, 0), "actor_10": Vector2.RIGHT}, ATTACK_CIRCLE)
	var first := _attack(world, origin, 1)
	assert_eq(first, expected)
	var entries := world._record().entries
	assert_eq(CombatWorld._attack_facts([entries[ten], entries[two], entries[ten], entries[two]],
		entries[origin], 1, 0, Vector2.ZERO, Vector2.RIGHT, ATTACK_CIRCLE), expected.facts)
	first.facts[0].shape.radius = 0.0
	assert_eq(first.facts[1].shape, ATTACK_CIRCLE)
	first.facts.clear()
	assert_eq(_attack(world, origin, 2).facts.size(), 2)
	assert_eq(context.submit(_hit(5)).after, 0.0)
	assert_eq(_attack(world, origin, 3), _expected_attack(3, 0, {"actor_10": Vector2.RIGHT}, ATTACK_CIRCLE))
	assert_eq(_attack(world, two, 4), {})
	assert_true(world.remove(ten))
	assert_eq(_attack(world, origin, 4), _expected_attack(4, 0, {}, ATTACK_CIRCLE))


func test_s05_04_05_explicit_settlement(damage = use_parameters([0.0, 3.0, 10.0])) -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	var victim := _target_member(world, target, Vector2.ZERO)
	var issued := []
	var observed := []
	sim.events.subscribe("*", _observe.bind(observed))
	var before := _state()
	assert_eq(world.query_circle(origin, PackedStringArray(ENEMIES), 0), _target_result(["actor_2"]))
	for sequence in [7, 8]:
		var expected := {} if damage == 10.0 and sequence == 8 else {"actor_2": Vector2.ZERO}
		var judgment := _attack(world, origin, sequence)
		assert_eq(judgment, _expected_attack(sequence, 0, expected, ATTACK_CIRCLE))
		assert_eq(_attack(world, origin, sequence), {})
		assert_eq(_attack(world, origin, sequence - 1), {})
		assert_eq(_state(), before)
		for fact: Dictionary in judgment.facts:
			assert_eq(fact.target_id, context.read_actor(target).actor_id)
			assert_true(world.eligible(origin) and world.eligible(victim))
			var hit := _hit(damage - 5.0)
			assert_not_null(hit)
			assert_false(issued.has(hit))
			issued.append(hit)
			assert_true(world.eligible(origin) and world.eligible(victim))
			var size_before := observed.size()
			var result := context.submit(hit)
			var types := ["hit_resolved"]
			if damage > 0:
				types.append("damage_applied")
			if damage == 10:
				types.append("entity_died")
			assert_eq(_types(result), types)
			assert_eq(observed.slice(size_before), result.receipts)
			assert_eq(result.after, 10.0 - damage * issued.size())
		before = _state()
	assert_eq(issued.size(), 1 if damage == 10.0 else 2)
	for hit: CombatRuntime.Hit in issued:
		var retry := context.submit(hit)
		assert_eq(retry.status, "DUPLICATE")
		assert_eq(retry.receipts, [])
	assert_eq(_state(), before)
	assert_true(context.end_activation(activation))
	assert_eq(context.submit(issued[0]).status, "REJECTED")


func test_s05_06_invalid_inputs_leave_sequence_available() -> void:
	_setup()
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO)
	var before := _state()
	var empty := PackedStringArray()
	for invalid: Dictionary in [{}, {"kind": "cone", "radius": 1.0}, {"kind": "circle", "radius": 2},
			{"kind": "circle", "radius": -1.0}, {"kind": "circle", "radius": INF},
			{"kind": "circle", "radius": NAN}, {"kind": "circle", "radius": 2.0, "extra": true},
			{"kind": "rect", "half_extents": Vector2(0, 1)}, {"kind": "rect", "half_extents": Vector2(INF, 1)}]:
		assert_eq(world.judge_attack(9, origin, 0, Vector2.ZERO, Vector2.RIGHT, invalid, empty), {})
	for at_ms in [-1, 1]:
		assert_eq(world.judge_attack(9, origin, at_ms, Vector2.ZERO, Vector2.RIGHT, ATTACK_CIRCLE, empty), {})
	assert_eq(_attack(world, origin, 0), {})
	assert_eq(_attack(world, CombatWorld.Member.new(), 9), {})
	assert_eq(_attack(world, origin, 9, ATTACK_RECT, Vector2(NAN, 0)), {})
	for direction: Vector2 in [Vector2.ZERO, Vector2(0, INF)]:
		assert_eq(_attack(world, origin, 9, ATTACK_CIRCLE, Vector2.ZERO, direction), {})
	assert_eq(world.judge_attack(9, origin, 0, Vector2.ZERO, Vector2.RIGHT, ATTACK_CIRCLE, ["  "]), {})
	sim.clock.pause(&"menu")
	assert_eq(_attack(world, origin, 9), {})
	sim.clock.resume(&"menu")
	assert_eq(_state(), before)
	assert_eq(world.judge_attack(9, origin, 0, Vector2.ZERO, Vector2.RIGHT, ATTACK_CIRCLE, empty),
		_expected_attack(9, 0, {}, ATTACK_CIRCLE))
	assert_eq(_attack(world, origin, 9), {})
	assert_true(runtime.unbind_actor(context, source))
	assert_true(runtime.bind_actors(context, [source]))
	var replacement := _target_member(world, source, Vector2.ZERO)
	assert_eq(_attack(world, origin, 10), {})
	assert_eq(_attack(world, replacement, 10), _expected_attack(10, 0, {}, ATTACK_CIRCLE))
	assert_true(world.close())
	var fresh := context.open_world(TARGET_MAP, [])
	var current := _target_member(fresh, source, Vector2.ZERO)
	assert_eq(_attack(world, replacement, 11), {})
	assert_eq(_attack(fresh, replacement, 1), {})
	assert_eq(_attack(fresh, current, 1), _expected_attack(1, 0, {}, ATTACK_CIRCLE))


func test_s05_07_exact_tangency(shape = use_parameters([ATTACK_RECT, ATTACK_CIRCLE])) -> void:
	_setup()
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	var rect: bool = shape.kind == "rect"
	var point := Vector2(3 if rect else 5, 0)
	_target_member(world, target, point)
	var seq := 0
	for facing: Vector2 in [Vector2.RIGHT, Vector2(pow(2, -149), 0)]:
		for sign_value: int in [-1, 0, 1]:
			var displacement := sign_value * pow(2, -60)
			var anchor := Vector2(displacement, 0) if rect else Vector2(0, displacement)
			var covered := sign_value >= 0 if rect else sign_value == 0
			seq += 1
			assert_eq(_attack(world, origin, seq, shape, anchor, facing), _expected_attack(seq, 0,
				{"actor_2": point} if covered else {}, shape, anchor, facing))


func test_s05_partial_publication_stops_batch() -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	var members := {"actor_2": _target_member(world, target, Vector2.ZERO)}
	var last := _actor(runtime, context, 10, 10)
	assert_true(runtime.bind_actors(context, [last]))
	members.actor_3 = _target_member(world, last, Vector2.RIGHT)
	var actors := {"actor_2": target, "actor_3": last}
	var observed := []
	sim.events.subscribe("hit_resolved", func(event: DomainEvent):
		_observe(event, observed)
		assert_eq(_attack(world, origin, 2), {})
		sim.events.close())
	var result := _attack(world, origin, 1)
	assert_eq(result, _expected_attack(1, 0, {"actor_2": Vector2.ZERO, "actor_3": Vector2.RIGHT}, ATTACK_CIRCLE))
	var issued := {}
	for fact: Dictionary in result.facts:
		assert_true(world.eligible(origin) and world.eligible(members[fact.target_id]))
		var hit := context.issue_hit(activation, source, actors[fact.target_id], "physical", {"x": 5.0, "p": 0.0})
		assert_not_null(hit)
		issued[fact.target_id] = hit
		assert_true(world.eligible(origin) and world.eligible(members[fact.target_id]))
		var settlement := context.submit(hit)
		if settlement.status == "ACCEPTED_FAILED":
			assert_eq(_types(settlement), ["hit_resolved"])
			assert_eq(settlement.receipts, observed)
			break
	assert_eq(issued.keys(), ["actor_2"])
	assert_eq(runtime.read_actor(target).current_hp, 0.0)
	assert_eq(runtime.read_actor(last).current_hp, 10.0)
	assert_eq(_attack(world, origin, 2), {})
	assert_eq(context.submit(issued.actor_2).status, "REJECTED")
	assert_true(runtime.close())


func test_s05_06_owner_probe_and_cancellation() -> void:
	_setup()
	var state := {"admit": false, "cancel": false}
	var parent := sim.clock.root_scope.child()
	var local := runtime.create_context(parent, "hits")
	var actor := _actor(runtime, local, 10, 10)
	assert_true(runtime.bind_actors(local, [actor]))
	var member: Array[CombatWorld.Member] = []
	var world := local.open_world(TARGET_MAP, [], func(candidate: CombatWorld):
		assert_eq(_attack(candidate, member[0], 100), {})
		if state.cancel:
			parent.cancel()
		return state.admit)
	member.append(_target_member(world, actor, Vector2.ZERO))
	sim.clock.after(1, func():
		assert_eq(_attack(world, member[0], 1), {})
		state.admit = true
		assert_eq(_attack(world, member[0], 1), _expected_attack(1, 1, {}, ATTACK_CIRCLE))
		state.cancel = true
		assert_eq(_attack(world, member[0], 2), {}))
	assert_true(sim.clock.connect_advance_completed(func():
		assert_eq(_attack(world, member[0], 2), {})))
	sim.clock.advance(1)
	assert_true(runtime.retire_context(local))


func test_s05_attack_load_reference() -> void:
	_setup()
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	for i in 32:
		var actor := target
		if i > 0:
			actor = _actor(runtime, context, 100, 100)
			assert_true(runtime.bind_actors(context, [actor]))
		_target_member(world, actor, Vector2(i % 8, i >> 3))
	var count := [0]
	var hits := []
	assert_true(world.install_tick(10, 10, func():
		assert_false(world.commit_motion([]).is_empty())
		var phase := sim.clock.now_ms % 250
		if phase == 0 or phase == 120:
			count[0] += 1
			var shape := ATTACK_RECT if phase == 0 else ATTACK_CIRCLE
			hits.append(_attack(world, origin, count[0], shape).facts.size())))
	for i in 500:
		sim.clock.advance(10)
	hits.clear()
	var ticks := PackedInt64Array()
	for i in 1000:
		var start_us := Time.get_ticks_usec()
		sim.clock.advance(10)
		ticks.append(Time.get_ticks_usec() - start_us)
	assert_eq(hits.size(), 80)
	for i in hits.size():
		# Integer lattice in the first quadrant. Circle x maxima by row: 5,4,4,4.
		# Rectangle x maxima: 3,3,2,none (exclude outer corner).
		assert_eq(hits[i], 21 if i % 2 == 0 else 11)
	ticks.sort()
	print("S05 attack-only load: 500 warmup + 1000 ticks, 80 judgments, p95=%d us p99=%d us max=%d us" %
		[ticks[949], ticks[989], ticks[-1]])


func test_s05_committed_source_and_completion_window() -> void:
	_setup(10, 10)
	var world := context.open_world(TARGET_MAP, [])
	var origin := _target_member(world, source, Vector2.ZERO, "party")
	_target_member(world, target, Vector2(3, 0))
	assert_true(world.install_tick(10, 10, func():
		assert_eq(world.commit_motion([_motion_row(origin, Vector2.LEFT)]).members[0].position, Vector2.LEFT)))
	assert_true(sim.clock.connect_advance_completed(func():
		assert_eq(_attack(world, origin, 1), {})))
	sim.clock.advance(10)
	var expected := _expected_attack(1, 10, {"actor_2": Vector2(3, 0)}, ATTACK_RECT)
	expected.facts[0].source_position = Vector2.LEFT
	assert_eq(_attack(world, origin, 1, ATTACK_RECT), expected)


const FLIGHT_MAP := Rect2(-16, -16, 48, 48)


func _flight_member(world: CombatWorld, actor: CombatRuntime.Actor, pos: Vector2,
		faction := "enemy", radius := 0.25) -> CombatWorld.Member:
	return world.register(actor, faction, pos, Vector2.RIGHT, Vector2(0.125, 0.125), radius)


func _launch(world: CombatWorld, member: CombatWorld.Member, sequence := 1, distance := 30.0,
		lifetime := 100, factions := PackedStringArray(ENEMIES)) -> Dictionary:
	return world.launch(sequence, member, sim.clock.now_ms, Vector2.ZERO, Vector2.RIGHT,
		1000, distance, lifetime, factions)


func _drain(world: CombatWorld, ends: Array, rows := []) -> void:
	assert_false(world.commit_motion(rows).is_empty())
	var event := world.next_projectile_contact()
	while event.has("end"):
		ends.append(event)
		event = world.next_projectile_contact()
	assert_eq(event, {"done": true})
	assert_eq(world.next_projectile_contact(), event)


static func _double_bits(value: float) -> int:
	return PackedFloat64Array([value]).to_byte_array().decode_s64(0)


func test_cost_01_terminal_range_and_lifetime(row = use_parameters([
		[3.0, 100, "range", 0.0, 90], [3.0, 3, "range", 0.0, 0], [30.0, 3, "lifetime", 27.0, 0]])) -> void:
	_setup()
	var world := context.open_world(FLIGHT_MAP, [])
	var member := _flight_member(world, source, Vector2.ZERO, "party")
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	var flight: CombatWorld.Flight = _launch(world, member, 1, row[0], row[1], PackedStringArray()).flight
	sim.clock.advance(10)
	var state := flight.read()
	assert_eq(state.status, "ended")
	assert_eq(state.last_step_ms, 10)
	assert_eq(state.remaining_lifetime_ms, row[4])
	assert_eq(_double_bits(state.remaining_range), _double_bits(row[3]))
	assert_eq(state.position, Vector2(3, 0))
	assert_eq(state.end, {"sequence": 1, "source_id": "actor_1", "at_ms": 10,
		"reason": row[2], "a": 0, "b": 10, "u": 0.3, "position": Vector2(3, 0)})
	assert_eq(_double_bits(state.end.u), 0x3fd3333333333333)
	assert_eq(ends, [{"done": false, "end": state.end}])
	var saved := state.duplicate(true)
	state.remaining_range = 9.0
	state.end.reason = "changed"
	ends[0].end.position = Vector2.ZERO
	sim.clock.advance(10)
	assert_eq(ends.size(), 1)
	assert_eq(flight.read(), saved)


const ProjectileNumber = preload("res://addons/mkit/modules/combat/simulation/projectile_number.gd")


func _range_flight(world: CombatWorld, ends: Array, period: int, speed: float, distance: float,
		direction := Vector2.RIGHT) -> CombatWorld.Flight:
	var member := _flight_member(world, source, Vector2.ZERO, "party")
	assert_true(world.install_tick(period, period, func(): _drain(world, ends)))
	var release := world.launch(1, member, 0, Vector2.DOWN, direction, speed, distance, 300 * period, PackedStringArray())
	assert_true(release.ok)
	return release.flight


func test_cost_02_full_steps(diagonal = use_parameters([false, true])) -> void:
	_setup()
	var world := context.open_world(Rect2(-40, -40, 80, 80), [])
	var ends := []
	var flight := _range_flight(world, ends, 10, 12.0, 30.0, Vector2(3, 4) if diagonal else Vector2.RIGHT)
	var data := world._record().flights[flight]
	assert_null(data.certified_speed)
	if diagonal:
		assert_eq(_double_bits(data.vx), 0x401ccccccccccccc)
		assert_eq(_double_bits(data.vy), 0x4023333333333334)
	var speed: ProjectileNumber.CertifiedSpeed
	for ms in range(10, 2500, 10):
		sim.clock.advance(10)
		if ms == 10:
			speed = data.certified_speed
			assert_not_null(speed)
		assert_same(data.certified_speed, speed)
		if not diagonal or ms == 2490:
			# The diagonal expectation uses the encoded components. At 2490,
			# (30 - upper_midpoint)^2 < (vx² + vy²) * (249/100)^2 < (30 - lower_midpoint)^2.
			var expected := 0x3fbeb851eb851e39 if diagonal else _double_bits((30000 - 12 * ms) / 1000.0)
			assert_eq(_double_bits(CombatWorld._certified_remaining(speed, 30.0, ms)), expected)
			assert_eq(_double_bits(flight.read().remaining_range), expected)
	assert_eq(ends, [])
	assert_eq(_double_bits(flight.read().remaining_range), 0x3fbeb851eb851e39 if diagonal else 0x3fbeb851eb851eb8)
	sim.clock.advance(10)
	assert_eq(ends.size(), 1)
	assert_eq(flight.read().end.reason, "range")
	assert_eq(_double_bits(flight.read().remaining_range), 0)


func test_cost_02_certification_and_exact_fallback(row = use_parameters([
		# period, speed, range, expected bits, branch
		[125, 0x401fffffffffffff, 2.0, 0x3ff0000000000000, "tie_down"],
		[125, 0x401ffffffffffffd, 2.0, 0x3ff0000000000002, "tie_up"],
		[125, 0x400ffffffffffffe, 2.0, 0x3ff8000000000000, "tie_then_exact"],
		[10, 300.0, 3.0 + 2.0 ** -51, 0x3cc0000000000000, "near_end"],
		[(1 << 26) - 1, 1000.0 * 2.0 ** -26, 2.0, 0x3ff0000004000000, "certified"],
		[1 << 26, 1000.0 * 2.0 ** -26, 2.0, 0x3ff0000000000000, "duration"],
		[125, 2.0 ** -80, 1.0, 0x3ff0000000000000, "tiny"]])) -> void:
	_setup()
	var world := context.open_world(Rect2(-40, -40, 80, 80), [])
	var ends := []
	var ms: int = row[0]
	var speed: float = PackedInt64Array([row[1]]).to_byte_array().decode_double(0) if row[1] is int else row[1]
	var flight := _range_flight(world, ends, ms, speed, row[2])
	sim.clock.advance(ms)
	assert_eq(ends, [])
	assert_eq(flight.read().status, "active")
	assert_eq(_double_bits(flight.read().remaining_range), row[3])
	var certified := world._record().flights[flight].certified_speed
	if row[4] == "tiny":
		assert_null(certified)
		return
	assert_not_null(certified)
	var result := CombatWorld._certified_remaining(certified, row[2], ms)
	if row[4] == "certified":
		assert_eq(_double_bits(result), row[3])
	else:
		assert_true(is_nan(result))
	if row[4] == "near_end":
		sim.clock.advance(ms)
		assert_eq(ends.size(), 1)
		assert_eq(flight.read().end.reason, "range")
		assert_eq(_double_bits(flight.read().remaining_range), 0)
	elif row[4] == "tie_then_exact":
		sim.clock.advance(ms)
		assert_same(world._record().flights[flight].certified_speed, certified)
		assert_eq(_double_bits(CombatWorld._certified_remaining(certified, row[2], 2 * ms)), 0x3ff0000000000001)
		assert_eq(_double_bits(flight.read().remaining_range), 0x3ff0000000000001)


func test_cost_02_speed_bounds_reject_uncertain_inputs() -> void:
	var one := ProjectileNumber.Q.whole(1)
	for invalid: float in [0.0, INF, -INF, NAN, 2.0 ** -65, 2.0 ** 65]:
		assert_null(ProjectileNumber.CertifiedSpeed.try_create(one, invalid, 1.0))
		assert_null(ProjectileNumber.CertifiedSpeed.try_create(one, 1.0, invalid))
	assert_null(ProjectileNumber.CertifiedSpeed.try_create(one, 1.0 + 2.0 ** -20, 1.0))
	var error := ProjectileNumber.Q.scalar(2.0 ** -70)
	assert_false(ProjectileNumber.CertifiedSpeed._encloses_speed(one.add(error), 1.0, 0.0))
	assert_false(ProjectileNumber.CertifiedSpeed._encloses_speed(one.sub(error), 1.0, 0.0))
	for h: float in [2.0 ** -64, 2.0 ** 64]:
		var speed2 := ProjectileNumber.Q.scalar(h * h)
		var certified := ProjectileNumber.CertifiedSpeed.try_create(speed2, h, h)
		assert_not_null(certified)
		for ms: int in [0, 1, 2]:
			assert_true(is_nan(CombatWorld._certified_remaining(certified, h, ms)))


func test_cost_02_seeded_remaining_matches_exact_squared_distance() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 2026
	var certified_count := 0
	for i in 128:
		# Vary the component ratio, exponent, product rounding and cancellation.
		var scale := 2.0 ** rng.randi_range(-60, 30)
		var vx := (1.0 + rng.randf()) * scale * 1000.0
		var vy := rng.randf() * scale * 1000.0
		var x := ProjectileNumber.Q.scalar(vx)
		var y := ProjectileNumber.Q.scalar(vy)
		var data := CombatWorld.InFlight.new()
		data.speed2 = x.mul(x).add(y.mul(y)).div(ProjectileNumber.Q.whole(1000000))
		data.approximate_speed = sqrt(vx * vx + vy * vy) / 1000.0
		var ms := rng.randi_range(1, (1 << 26) - 1)
		data.distance = data.approximate_speed * ms * (1.0 + 2.0 ** -rng.randi_range(0, 36))
		data.range_value = ProjectileNumber.Q.scalar(data.distance)
		var travel2 := ProjectileNumber.Root.rational(data.speed2.mul(ProjectileNumber.Q.whole(ms * ms)))
		var expected := travel2.remaining(data.range_value)
		var actual := CombatWorld._end_remaining(data, ms)
		assert_eq(_double_bits(actual), _double_bits(expected), "sample %d" % i)
		assert_not_null(data.certified_speed)
		if not is_nan(CombatWorld._certified_remaining(data.certified_speed, data.distance, ms)):
			certified_count += 1
	assert_gt(certified_count, 64)
	assert_lt(certified_count, 128)


func test_cost_03_loss_of_world_liveness_before_drain(mode = use_parameters(["stream", "parent"])) -> void:
	_setup()
	var parent := sim.clock.root_scope.child()
	var local := runtime.create_context(parent, "hits")
	var owner := _actor(runtime, local, 10, 10)
	var enemy := _actor(runtime, local, 10, 10)
	assert_true(runtime.bind_actors(local, [owner, enemy]))
	var world := local.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, owner, Vector2.ZERO, "party")
	var member := _flight_member(world, enemy, Vector2(2, 0))
	var events := []
	assert_true(world.install_tick(10, 10, func():
		assert_false(world.commit_motion([]).is_empty())
		assert_true(world.eligible(member))
		assert_eq(_target_reads(world, origin), _all_target_results([local.read_actor(enemy).actor_id]))
		if mode == "stream":
			sim.random.remove_stream("hits")
			sim.random.create_stream("hits", 777)
		else:
			parent.cancel()
		assert_false(world.eligible(origin))
		assert_false(world.eligible(member))
		assert_eq(_target_reads(world, origin), [{}, {}, {}])
		events.append(world.next_projectile_contact())))
	var flight: CombatWorld.Flight = _launch(world, origin).flight
	sim.clock.advance(20)
	assert_eq(events, [{}])
	assert_eq(flight.read().status, "active")
	assert_eq(flight.read().position, Vector2.ZERO)
	assert_true(runtime.retire_context(local))
	assert_eq(flight.read().end.reason, "world_closed")


func test_s06_swept_contacts(mode = use_parameters(["thin", "cross", "escape", "tangent",
		"outside", "overlap", "parallel", "stop", "wall", "wall_tie", "boundary", "range",
		"lifetime", "both", "endpoint", "beyond", "empty", "near_ulp", "huge_speed"])) -> void:
	_setup(10, 10)
	var pos := Vector2(5, 0)
	var delta := Vector2.ZERO
	var walls := []
	var bounds := FLIGHT_MAP
	var distance := 30.0
	var lifetime := 100
	var u := 19.0 / 40
	var reason := "target"
	var target_id := "actor_2"
	match mode:
		"cross":
			pos.y = -5
			delta.y = 10
			# Correct binary64 rounding of the analytic crossing (100-digit Decimal oracle).
			u = 0.4823223304703363
		"escape":
			delta.y = 10
			reason = ""
		"tangent":
			pos.y = 0.25
			u = 0.5
		"outside":
			pos.y = 0.2500000298023224
			reason = ""
		"overlap", "parallel":
			pos = Vector2.ZERO if mode == "overlap" else Vector2.DOWN
			delta.x = 10
			u = 0.0
			reason = "target" if mode == "overlap" else ""
		"stop":
			pos = Vector2(8, -2)
			delta.y = 10
			walls = [{"id": "ledge", "rect": Rect2(7, 0.125, 2, 1)}]
			u = 31.0/40
		"wall", "wall_tie":
			var x := 4.0 if mode == "wall" else 4.75
			for id in ["z", "a"]:
				walls.append({"id": id, "rect": Rect2(x, -2, 0.125, 4)})
			reason = "obstacle"
			u = x/10
		"boundary":
			bounds.size.x = 22
			pos.y = 2
			reason = "boundary"
			u = 0.6
		"range", "lifetime", "both", "endpoint", "beyond":
			u = 0.3
			distance = 30 if mode == "lifetime" else 3
			lifetime = 3 if mode in ["lifetime", "both"] else 100
			reason = "lifetime" if mode == "lifetime" else "range"
			if mode == "endpoint":
				pos.x = 3.25
				reason = "target"
			if mode == "beyond":
				pos.x = 3.250000238418579
		"empty":
			reason = ""
		"near_ulp":
			target_id = "actor_3"
			u = PackedInt64Array([0x3fd9999999999999]).to_byte_array().decode_double(0)
		"huge_speed":
			u = 4.75e-305
	var world := context.open_world(bounds, walls)
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var enemy := _flight_member(world, target, pos, "enemy", 1.0 if mode == "near_ulp" else 0.25)
	if mode == "near_ulp":
		var later := _actor(runtime, context, 10, 10)
		assert_true(runtime.bind_actors(context, [later]))
		var radius := PackedInt64Array([0x3ff0000000000001]).to_byte_array().decode_double(0)
		assert_not_null(_flight_member(world, later, pos, "enemy", radius))
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends,
		[] if delta == Vector2.ZERO else [_motion_row(enemy, delta)])))
	var factions := PackedStringArray([] if mode == "empty" else ENEMIES)
	var release := world.launch(1, origin, 0, Vector2.ZERO, Vector2.RIGHT,
		1e307 if mode == "huge_speed" else 1000.0, distance, lifetime, factions)
	assert_true(release.ok)
	sim.clock.advance(10)
	var state: Dictionary = release.flight.read()
	assert_eq(ends.size(), 0 if reason.is_empty() else 1)
	if reason.is_empty():
		assert_eq(state.position, Vector2(10, 0))
		assert_eq(state.remaining_range, 20.0)
	else:
		assert_eq(state.end.reason, reason)
		assert_eq(state.end.at_ms, 10)
		assert_eq(state.end.u, u)
		assert_almost_eq(state.position.x, 4.75 if mode == "huge_speed" else 10*u, 1e-5)
		assert_eq(ends[0].has("hit"), reason == "target")
		if reason == "target":
			assert_eq(ends[0].hit.target_id, target_id)
		if mode in ["cross", "stop"]:
			var center := Vector2(5, -5 + 10*u) if mode == "cross" else Vector2(8, 0)
			for fact: Dictionary in [ends[0].hit, ends[0].end]:
				assert_almost_eq(fact.position.x, 10*u, 1e-5)
				assert_almost_eq(fact.position.y, 0.0, 1e-5)
				assert_almost_eq(fact.target_position.x, center.x, 1e-5)
				assert_almost_eq(fact.target_position.y, center.y, 1e-5)
		if reason == "obstacle":
			assert_eq(state.end.obstacle_id, "a")
	assert_eq(context.read_actor(target).current_hp, 10.0)
	assert_eq(sim.events.recent_events.size(), 0)


func test_s06_reopen(slices = use_parameters([[15], [5,5,5], [2,11,2]])) -> void:
	_setup(10, 10)
	var old := context.open_world(FLIGHT_MAP, [])
	var callbacks := []
	assert_true(old.install_tick(10, 10, func(): callbacks.append("old")))
	sim.clock.advance(5)
	assert_true(old.close())
	var world := context.open_world(FLIGHT_MAP, [])
	var member := _flight_member(world, source, Vector2.ZERO, "party")
	var victim := _flight_member(world, target, Vector2(5, 0))
	var ends := []
	var flights := []
	assert_true(world.install_tick(10, 5, func():
		callbacks.append(sim.clock.now_ms)
		_drain(world, ends)
		if sim.clock.now_ms == 10:
			assert_eq(flights[0].read().position, Vector2.ZERO)
			assert_eq(ends.size(), 0)
			assert_eq(context.read_actor(target).current_hp, 10.0)
		else:
			assert_eq(ends[0].target, victim)
			assert_eq(ends[0].hit.position, Vector2(4.75, 0))
			assert_eq(ends[0].end.u, 19.0/40)
			var hit := _hit(5)
			assert_eq(_types(context.submit(hit)), ["hit_resolved", "damage_applied", "entity_died"])
			assert_eq(context.submit(hit).receipts, [])))
	flights.append(_launch(world, member).flight)
	for dt: int in slices:
		sim.clock.advance(dt)
	assert_eq(callbacks, [10,20])
	assert_eq(ends.size(), 1)
	assert_eq(context.read_actor(target).current_hp, 0.0)


func test_s06_late_registration(rebind = use_parameters([false, true])) -> void:
	_setup(10, 10)
	var world := context.open_world(FLIGHT_MAP, [])
	var member := _flight_member(world, source, Vector2.ZERO, "party")
	var pos := Vector2(2.25, 0)
	var old := _flight_member(world, target, pos) if rebind else null
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	var first: CombatWorld.Flight = _launch(world, member).flight
	sim.clock.advance(8)
	if rebind:
		assert_true(world.remove(old))
	var current := _flight_member(world, target, pos)
	sim.clock.advance(2)
	assert_eq(ends, [])
	assert_eq(first.read().position, Vector2(10,0))
	assert_true(_launch(world, member, 2).ok)
	sim.clock.advance(10)
	assert_eq(first.read().position, Vector2(20,0))
	assert_eq(ends.size(), 1)
	assert_eq(ends[0].target, current)
	assert_eq(ends[0].end.u, 0.2)
	assert_eq(ends[0].end.position, Vector2(2,0))


func test_s06_ordered_settlement(mode = use_parameters(["retarget", "ordinal", "range_tie",
		"source_died", "source_died_control", "partial"])) -> void:
	_setup(10, 10)
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var later := _actor(runtime, context, 10, 10)
	if mode == "ordinal":
		for unused in 6:
			_actor(runtime, context, 10, 10)
		later = _actor(runtime, context, 10, 10)
	assert_true(runtime.bind_actors(context, [later]))
	var second := _flight_member(world, later, Vector2(5 if mode == "ordinal" else 8, 0))
	var first := _flight_member(world, target, Vector2(5,0))
	var actors := {first: target, second: later}
	var facts := []
	var ends := []
	var remaining := []
	if mode == "partial":
		sim.events.subscribe("hit_resolved", func(_event: DomainEvent):
			assert_eq(_launch(world, origin, 9), {"ok": false, "reason": "invalid_window"})
			assert_eq(world.next_projectile_contact(), {})
			sim.events.close())
	assert_true(world.install_tick(10, 10, func():
		assert_false(world.commit_motion([]).is_empty())
		var event := world.next_projectile_contact()
		while event.has("end"):
			if event.has("hit"):
				facts.append(["hit", event.hit.sequence, event.hit.target_id, event.hit.at_ms])
			ends.append(event.end)
			facts.append([event.end.reason, event.end.sequence, event.end.u, event.end.at_ms])
			if event.has("hit"):
				assert_true(world.eligible(event.source) and world.eligible(event.target))
				var hit := context.issue_hit(activation, source, actors[event.target], "physical", {"x": 5, "p": 0})
				var settlement := context.submit(hit)
				facts.append_array(_types(settlement))
				if mode == "partial":
					assert_eq(settlement.status, "ACCEPTED_FAILED")
					assert_eq(world.next_projectile_contact(), {})
					return
				assert_eq(settlement.status, "COMMITTED")
				if mode in ["source_died", "source_died_control"]:
					var queue := runtime._contexts[context].world.invalidations
					assert_eq(queue, [remaining[0].read().end])
					assert_eq(queue[0].sequence, 2)
					assert_eq(queue[0].reason, "source_invalid")
					if mode == "source_died":
						for ranged in [false, true]:
							var preview := _assert_admission(target, {"capacity": 20.0}, {}, "ADMISSIBLE",
								ranged, [[20.0, 20.0]], "capacity")
							if ranged:
								_assert_snapshot(preview.after, {"actor_id": target.id(), "stats": {"capacity": 20.0},
									"current_hp": 0.0, "max_hp": 20.0, "dead": true})
					assert_eq(queue, [remaining[0].read().end])
				assert_eq(context.submit(hit).receipts, [])
			event = world.next_projectile_contact()
		assert_eq(event, {"done": true})))
	assert_true(_launch(world, origin, 1, 4.75 if mode == "range_tie" else 30.0, 100,
		PackedStringArray([] if mode == "range_tie" else ENEMIES)).ok)
	remaining.append(_launch(world, first if mode in ["source_died", "source_died_control"] else origin, 2,
		4.75 if mode == "range_tie" else 30.0).flight)
	sim.clock.advance(20)
	var expected := []
	if mode == "range_tie":
		expected.append(["range", 1, 0.475, 10])
	var n := 2 if mode == "range_tie" else 1
	expected.append_array([["hit", n, "actor_2", 10], ["target", n, 0.475, 10], "hit_resolved"])
	if mode != "partial":
		expected.append_array(["damage_applied", "entity_died"])
	if mode in ["retarget", "ordinal"]:
		var u := 0.475 if mode == "ordinal" else 0.775
		expected.append_array([["hit", 2, "actor_10" if mode == "ordinal" else "actor_3", 10],
			["target", 2, u, 10], "hit_resolved", "damage_applied", "entity_died"])
	if mode in ["source_died", "source_died_control"]:
		expected.append(["source_invalid", 2, 0.475, 10])
		assert_eq(runtime._contexts[context].world.invalidations, [])
		assert_eq(remaining[0].read().end.position, Vector2(4.75,0))
		assert_eq(remaining[0].read().position, Vector2(4.75, 0))
		assert_eq(_double_bits(remaining[0].read().remaining_range), _double_bits(25.25))
	assert_eq(facts, expected)
	assert_eq(runtime.read_actor(target).current_hp, 0.0)
	if mode == "partial":
		assert_true(runtime.close())
		assert_eq(remaining[0].read().end.reason, "world_closed")


func test_s06_wait_and_pause(short_life = use_parameters([false, true])) -> void:
	_setup(10,10)
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	_flight_member(world, target, Vector2(5,0))
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	sim.clock.advance(5)
	var flight: CombatWorld.Flight = _launch(world, origin, 1, 30, 3 if short_life else 100).flight
	sim.clock.advance(10)
	assert_eq(flight.read().position, Vector2.ZERO)
	assert_eq(flight.read().last_step_ms, 10)
	sim.clock.pause("test")
	assert_eq(_launch(world, origin, 2), {"ok": false, "reason":"paused"})
	sim.clock.advance(1000)
	assert_eq(sim.clock.now_ms, 15)
	sim.clock.resume("test")
	sim.clock.advance(5)
	assert_eq(ends.size(), 1)
	assert_eq(ends[0].end.reason, "lifetime" if short_life else "target")
	assert_eq(ends[0].end.at_ms, 10 if short_life else 20)
	assert_eq(ends[0].end.u, 0.8 if short_life else 0.475)
	assert_eq(ends[0].end.position, Vector2.ZERO if short_life else Vector2(4.75,0))


func test_s06_retirement(mode = use_parameters(["cancel", "remove", "unbind", "close", "parent", "kill"])) -> void:
	_setup(10,10)
	var before := sim.clock.root_scope.pending_count()
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	var flight: CombatWorld.Flight = _launch(world, origin).flight
	var other: CombatWorld.Flight = _launch(world, origin, 2).flight
	sim.clock.advance(5)
	var reason := "source_invalid"
	match mode:
		"cancel":
			reason = "cancelled"
			assert_eq(world.cancel(flight, 5).reason, reason)
			assert_eq(world.cancel(flight, 5), {})
			assert_eq(world.cancel(other, 5).reason, reason)
		"remove":
			assert_true(world.remove(origin))
			assert_not_null(_flight_member(world, source, Vector2.ZERO))
		"unbind":
			assert_true(runtime.unbind_actor(context, source))
			assert_true(runtime.bind_actors(context, [source]))
			assert_not_null(_flight_member(world, source, Vector2.ZERO))
		"kill":
			var hit := context.issue_hit(activation, target, source, "physical", {"x": 5, "p": 0})
			assert_eq(_types(context.submit(hit)), ["hit_resolved", "damage_applied", "entity_died"])
		"parent", "close":
			reason = "world_closed"
			if mode == "parent":
				sim.clock.root_scope.cancel()
				assert_eq(_launch(world, origin, 3), {"ok": false, "reason":"world_closed"})
			assert_true(world.close())
	var saved := flight.read()
	assert_eq(saved.end.reason, reason)
	assert_eq(saved.end.at_ms, 5)
	assert_eq(saved.end.position, Vector2.ZERO)
	assert_eq(other.read().end.reason, reason)
	assert_true(world.close())
	if mode != "parent":
		sim.clock.advance(25)
	assert_eq(flight.read(), saved)
	assert_eq(ends, [])
	assert_eq(sim.clock.root_scope.pending_count(), before)


func test_s06_admission_and_isolation() -> void:
	_setup(10,10)
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var revoked := _flight_member(world, target, Vector2.ZERO)
	assert_true(world.remove(revoked))
	var peer := Simulation.new(12345)
	peer.random.create_stream("hits", 777)
	var pr := CombatRuntime.attach(peer, _policy, ["physical"])
	var pc := pr.create_context(peer.clock.root_scope, "hits")
	var pa := _actor(pr, pc, 10, 10)
	assert_true(pr.bind_actors(pc, [pa]))
	var pw := pc.open_world(FLIGHT_MAP, [])
	var pm := _flight_member(pw, pa, Vector2.ZERO, "party")
	var ends := []
	assert_eq(_launch(world, origin), {"ok": false, "reason":"invalid_window"})
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	assert_true(pw.install_tick(10, 10, func(): _drain(pw, ends)))
	var peer_flight: CombatWorld.Flight = pw.launch(7, pm, 0, Vector2.ZERO, Vector2.RIGHT,
		1000, 30, 100, PackedStringArray()).flight
	sim.clock.advance(5)
	var before := _state()
	var valid := [7, origin, 5, Vector2.ZERO, Vector2.RIGHT, 1000.0, 30.0, 100, PackedStringArray(ENEMIES)]
	for change in [[2,4,"stale_time"], [2,6,"future_time"], [1,null,"invalid_source"],
			[1,CombatWorld.Member.new(),"invalid_source"], [1,pm,"wrong_world"], [1,revoked,"invalid_source"],
			[4,Vector2.ZERO,"invalid_parameters"], [5,NAN,"invalid_parameters"], [6,-1,"invalid_parameters"],
			[7,9223372036854775807,"invalid_parameters"], [8,PackedStringArray([" "]),"invalid_parameters"]]:
		var args := valid.duplicate()
		args[change[0]] = change[1]
		assert_eq(world.launch.callv(args), {"ok": false, "reason": change[2]})
		assert_eq(_state(), before)
	assert_eq(world.cancel(peer_flight, 5), {})
	assert_true(world.launch.callv(valid).ok)
	assert_eq(world.launch.callv(valid), {"ok": false, "reason":"invalid_sequence"})
	assert_true(world.close())
	peer.clock.advance(10)
	var copy := peer_flight.read()
	copy.position = Vector2.ZERO
	assert_eq(peer_flight.read().position, Vector2(10,0))
	assert_eq(pw.cancel(peer_flight, 10).reason, "cancelled")
	assert_true(pr.close())
	peer.dispose()


func test_s06_delayed_first_dispatch() -> void:
	_setup(10, 10)
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	_flight_member(world, target, Vector2(5, 0))
	var ticks := []
	var ends := []
	assert_true(world.install_tick(10, 30, func():
		ticks.append(sim.clock.now_ms)
		_drain(world, ends)))
	assert_eq(_launch(world, origin, 1, 30, 3), {"ok": false, "reason": "invalid_window"})
	sim.clock.advance(19)
	assert_eq(_launch(world, origin, 2), {"ok": false, "reason": "invalid_window"})
	sim.clock.advance(1)
	assert_eq(ticks, [])
	assert_true(_launch(world, origin, 1).ok)
	sim.clock.advance(20)
	assert_eq(ticks, [30, 40])
	assert_eq(ends.size(), 1)
	if ends.size() == 1:
		assert_eq(ends[0].end.reason, "target")
		assert_eq(ends[0].end.sequence, 1)
		assert_eq(ends[0].end.at_ms, 30)
		assert_eq(ends[0].end.u, 0.475)
		assert_eq(ends[0].end.position, Vector2(4.75, 0))


func test_s06_sibling_encounters_share_only_clock() -> void:
	_setup(10, 10)
	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var actor := _actor(runtime, sibling, 10, 10)
	assert_true(runtime.bind_actors(sibling, [actor]))
	var world := context.open_world(FLIGHT_MAP, [])
	var other := sibling.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var peer := _flight_member(other, actor, Vector2.ZERO, "party")
	var left := []
	var right := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, left)))
	assert_true(other.install_tick(10, 10, func(): _drain(other, right)))
	assert_eq(_launch(world, peer, 7), {"ok": false, "reason": "wrong_world"})
	assert_eq(_launch(other, origin, 7), {"ok": false, "reason": "wrong_world"})
	var flight: CombatWorld.Flight = _launch(world, origin, 7).flight
	var survivor: CombatWorld.Flight = _launch(other, peer, 7, 15).flight
	sim.clock.advance(5)
	assert_eq(world.cancel(survivor, 5), {})
	assert_eq(other.cancel(flight, 5), {})
	assert_true(world.close())
	assert_eq(flight.read().end.reason, "world_closed")
	sim.clock.advance(5)
	assert_eq(survivor.read().position, Vector2(10, 0))
	assert_eq(right, [])
	sim.clock.advance(20)
	assert_eq(left, [])
	assert_eq(right.size(), 1)
	assert_eq(right[0].end.reason, "range")
	assert_eq(right[0].end.at_ms, 20)
	assert_eq(right[0].end.u, 0.5)
	assert_eq(right[0].end.position, Vector2(15, 0))
	assert_eq(right[0].end.sequence, 7)


func test_s06_driver_tape(mode = use_parameters(["still", "cross", "escape", "retarget"])) -> void:
	var reference := []
	for multiplier: float in [0.0, 1.0, 0.25]:
		for slices: Array in [[30], [5,5,5,5,5,5], [3,16,11]]:
			var trace := _run_flight_tape(mode, multiplier, slices)
			if reference.is_empty():
				reference = trace
				print("S06 tape ", mode, " seed=12345/777 ", trace)
			else:
				assert_eq(trace, reference)


func _run_flight_tape(mode: String, multiplier: float, slices: Array) -> Array:
	_setup(10,10)
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var moving := _flight_member(world, target, Vector2(5,-5 if mode == "cross" else 0))
	var actors := {moving: target}
	var other: CombatRuntime.Actor
	if mode == "retarget":
		other = _actor(runtime, context, 10, 10)
		assert_true(runtime.bind_actors(context, [other]))
		actors[_flight_member(world, other, Vector2(8,0))] = other
	var trace := []
	var flights := []
	assert_true(world.install_tick(10, 10, func():
		var b := sim.clock.now_ms
		var rows := []
		if b == 40 and mode in ["escape", "cross"]:
			rows.append(_motion_row(moving, Vector2(0,10)))
		assert_false(world.commit_motion(rows).is_empty())
		var facts := []
		var summary := []
		var event := world.next_projectile_contact()
		while event.has("end"):
			if event.has("hit"):
				facts.append(event.hit)
				summary.append(["hit", event.hit.target_id])
			facts.append(event.end)
			summary.append([event.end.reason, event.end.sequence, event.end.u, event.end.at_ms])
			if event.has("hit"):
				assert_eq(event.source, origin)
				assert_true(world.eligible(event.target))
				var hit := context.issue_hit(activation, source, actors[event.target], "physical", {"x":5,"p":0})
				var result := context.submit(hit)
				facts.append_array(result.receipts)
				summary.append_array(_types(result))
			event = world.next_projectile_contact()
		assert_eq(event, {"done":true})
		var expected := []
		if b == 40:
			if mode == "escape":
				expected = [["range",1,1.0,40]]
			else:
				var u := 0.4823223304703363 if mode == "cross" else 0.475
				expected = [["hit","actor_2"],["target",1,u,40],"hit_resolved","damage_applied","entity_died"]
				if mode == "retarget":
					expected.append_array([["hit","actor_3"],["target",2,0.775,40],"hit_resolved","damage_applied","entity_died"])
			for flight: CombatWorld.Flight in flights:
				assert_eq(flight.read().status, "ended")
		assert_eq(summary, expected)
		var hp: float = context.read_actor(target).current_hp
		assert_eq(hp, 0.0 if b >= 40 and mode != "escape" else 10.0)
		if other != null:
			assert_eq(context.read_actor(other).current_hp, 0.0 if b >= 40 else 10.0)
		trace.append([b, facts, hp])))
	var driver: RealtimeDriver
	if multiplier > 0.0:
		driver = RealtimeDriver.new()
		assert_true(driver.bind(sim))
		assert_true(driver.set_speed(multiplier))
		driver._process(0)
		driver._process(0.03/multiplier)
	else:
		sim.clock.advance(30)
	flights.append(_launch(world, origin, 1, 10).flight)
	if mode == "retarget":
		flights.append(_launch(world, origin, 2, 10).flight)
	for dt: int in slices:
		if driver != null:
			driver._process(dt/1000.0/multiplier)
		else:
			sim.clock.advance(dt)
	assert_eq(trace.map(func(row: Array): return row[0]), [10,20,30,40,50,60])
	if driver != null:
		driver.unbind()
		driver.free()
	assert_true(runtime.close())
	sim.dispose()
	return trace


func test_s06_tick_reference_measurement() -> void:
	_setup(10,10)
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	_flight_member(world, target, Vector2(5,0))
	var timings := []
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	for i in 120:
		assert_true(_launch(world, origin, i+1).ok)
		var start := Time.get_ticks_usec()
		sim.clock.advance(10)
		if i >= 20:
			timings.append(Time.get_ticks_usec()-start)
	assert_eq(ends.size(), 120)
	timings.sort()
	print("S06 10ms tick, warmup=20 samples=100 launches=120 motion_commits=120 targets=1 hits=120 ends=120 p95=",
		timings[94], "us p99=", timings[98], "us targets=2000/4000us")


func test_s06_incomplete_motion_retires_encounter(commit = use_parameters([true, false])) -> void:
	_setup()
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var ticks := []
	assert_true(world.install_tick(10, 10, func():
		ticks.append(sim.clock.now_ms)
		if commit:
			assert_false(world.commit_motion([]).is_empty())
		assert_eq(_launch(world, origin, 2), {"ok":false,"reason":"invalid_window"})))
	var flight: CombatWorld.Flight = _launch(world, origin).flight
	sim.clock.advance(30)
	assert_eq(ticks, [10])
	assert_false(runtime.is_context_live(context))
	assert_eq(flight.read().end.reason, "world_closed")
	assert_eq(flight.read().end.at_ms, 10)
	assert_eq(sim.clock.root_scope.pending_count(), 0)


func test_s06_owner_probe() -> void:
	_setup()
	var members := []
	var parent := sim.clock.root_scope.child()
	var local := runtime.create_context(parent, "hits")
	var actor := _actor(runtime, local, 10, 10)
	assert_true(runtime.bind_actors(local, [actor]))
	var state := {"admit":false, "close":false}
	var world := local.open_world(FLIGHT_MAP, [], func(candidate: CombatWorld):
		assert_eq(_launch(candidate, members[0], 99), {"ok":false, "reason":"invalid_window"})
		if state.close:
			parent.cancel()
		return state.admit)
	members.append(_flight_member(world, actor, Vector2.ZERO, "party"))
	var results := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, results)))
	var flights := []
	sim.clock.after(5, func():
		assert_eq(_launch(world, members[0], 7), {"ok":false,"reason":"invalid_window"})
		state.admit = true
		flights.append(_launch(world, members[0], 7).flight))
	assert_true(sim.clock.connect_advance_completed(func():
		if sim.clock.now_ms == 5:
			assert_eq(_launch(world, members[0], 8), {"ok":false,"reason":"invalid_window"})
			assert_eq(world.cancel(flights[0], 5), {})))
	sim.clock.advance(5)
	sim.clock.after(1, func():
		state.close = true
		assert_eq(_launch(world, members[0], 8), {"ok":false,"reason":"world_closed"}))
	sim.clock.advance(1)
	assert_true(runtime.retire_context(local))
	assert_eq(flights[0].read().end.reason, "world_closed")


func test_s06_simulation_disposal_keeps_terminal_time() -> void:
	_setup()
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	assert_true(world.install_tick(10, 10, func(): pass))
	sim.clock.advance(2)
	var flight: CombatWorld.Flight = _launch(world, origin).flight
	sim.clock.advance(3)
	sim.dispose()
	assert_eq(world.cancel(flight, 5), {})
	assert_true(runtime.close())
	assert_eq(flight.read().end, {"sequence":1,"source_id":"actor_1","at_ms":5,
		"reason":"world_closed","position":Vector2.ZERO})
	assert_true(world.close())


func test_s06_solid_order_and_closed_faces() -> void:
	_setup()
	var world := context.open_world(FLIGHT_MAP, [{"id":"wall", "rect":Rect2(5,4,2,2)}])
	var origin := _flight_member(world, source, Vector2.ZERO, "party")
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	# Range and obstacle at u=1/2 on separate paths. Also exercise a surface
	# release heading away and both parallel and inward releases on the map edge.
	for input in [[1, Vector2.ZERO, Vector2.RIGHT, 5], [2, Vector2(0,4), Vector2.RIGHT, 30],
			[3, Vector2(5,4), Vector2.LEFT, 30], [4, Vector2(32,0), Vector2.UP, 30],
			[5, Vector2(32,0), Vector2.LEFT, 30]]:
		assert_true(world.launch(input[0], origin, 0, input[1], input[2], 1000, input[3], 100, []).ok)
	sim.clock.advance(10)
	var ordered := []
	for row: Dictionary in ends:
		ordered.append([row.end.sequence, row.end.reason, row.end.u])
	assert_eq(ordered, [[3,"obstacle",0.0],[4,"boundary",0.0],[2,"obstacle",0.5],[1,"range",0.5]])


func test_mul_05_underflow_rejects_before_operation_id_or_health_event() -> void:
	_setup()
	var capacity := StatDefinition.new()
	capacity.stat_id = "capacity"
	var x := StatDefinition.new()
	x.stat_id = "x"
	var u := PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0]).decode_double(0)
	assert_true(u > 0.0)
	assert_eq(u * 0.5, 0.0)
	var actor := runtime.create_actor(context, [capacity, x], {"capacity": 100.0, "x": u},
		"capacity", 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, false)
	assert_true(runtime.bind_actors(context, [actor]))
	var half := StatModifier.new()
	half.stat_id = "x"
	half.source_id = "A"
	half.modifier_id = "half"
	half.operation = StatModifierDefinition.Operation.PERCENT_MULTIPLY
	half.value = 0.5
	var observed := []
	assert_true(context.subscribe("*", _observe.bind(observed)))
	var before := _state()
	var original := context.read_actor(actor)
	var facts := _recent_facts()
	var rejected := context.apply_stats(actor, {"capacity": 50.0}, {"A": [half]})
	assert_eq(rejected, {"status": "REJECTED", "reason": "multiply_underflow", "receipts": []})
	assert_eq(context.read_actor(actor), original)
	assert_eq(_state(), before)
	assert_eq(_recent_facts(), facts)
	assert_true(observed.is_empty())
	var changed := context.apply_stats(actor, {"capacity": 50.0}, {})
	assert_eq(changed.status, "COMMITTED")
	assert_eq(changed.get("operation_id", ""), "operation_1")
	assert_eq(_types(changed), ["health_changed"])
	assert_eq(changed.receipts, observed)
	assert_eq(context.read_actor(actor).current_hp, 50.0)
	assert_eq(context.read_actor(actor).stats.x, u)


# Conditional attribute batches (WS1-M03-S05).
const X_RANGES := [[0.0, 0.0], [1.0, 4.0]]
const OUTSIDE := "effective_value_outside_ranges"
const Op := StatModifierDefinition.Operation
var range_events: Array = []
var range_readings: Array = []


func _setup_ranges(counters := {}) -> void:
	_setup(100.0, 100.0, counters)
	range_events.clear()
	range_readings.clear()
	assert_true(context.subscribe("health_changed", func(event: DomainEvent) -> void:
		for handle: CombatRuntime.Actor in runtime._actors:
			if handle.id() == event.target_id:
				range_readings.append(context.read_actor(handle))))
	assert_true(context.subscribe("*", _observe.bind(range_events)))


func _range_actor(x := 2.0, hp := 90.0, policy := ActorLife.MaxPolicy.KEEP_CURRENT,
		definition := StatDefinition.new(), owner := context, maximum := 100.0, floor_at_one := false) -> CombatRuntime.Actor:
	var cap := StatDefinition.new()
	cap.stat_id = "cap"
	if floor_at_one:
		cap.min_value = 1.0
		cap.min_policy = StatDefinition.BoundaryPolicy.CLAMP
	definition.stat_id = "x"
	var actor := runtime.create_actor(owner, [cap, definition], {"cap": maximum, "x": x},
		"cap", hp, policy, hp == 0.0)
	assert_true(runtime.bind_actors(owner, [actor]))
	return actor


func _x_modifier(source_id: String, value: float, op := Op.FLAT_ADD, id := "m") -> StatModifier:
	var modifier := StatModifier.new()
	modifier.stat_id = "x"
	modifier.source_id = source_id
	modifier.modifier_id = id
	modifier.operation = op
	modifier.value = value
	return modifier


func _halves(count: int) -> Array[StatModifier]:
	var modifiers: Array[StatModifier] = []
	for index in count:
		modifiers.append(_x_modifier("A", 0.5, Op.PERCENT_MULTIPLY, str(index)))
	return modifiers


func _modifier_state(m: StatModifier) -> Array:
	# Keep identity and values. Calling copy or to_save_data would invoke the probes.
	return [m.get_instance_id(), m.source_id, m.stat_id, m.modifier_id, m.operation, _double_bits(m.value),
		m.priority, _double_bits(m.remaining_duration), m.tags.duplicate(), m.restored_by_owner]


func _range_state(actor: CombatRuntime.Actor) -> Array:
	var state := [_state(), _recent_facts(), range_events.duplicate(true), sim.clock.now_ms,
		sim.clock.next_due_ms(), sim.clock.is_paused(), runtime._busy, runtime._faulted,
		runtime._issued.keys(), runtime.read_actor(actor), range_readings.duplicate(true)]
	if runtime._actors.has(actor):
		var record := runtime._actors[actor]
		state.append_array([record.context, record.stats.base_snapshot(), record.stats.effective_snapshot(),
			_double_bits(record.life.current_hp()), _range_input(record.stats._base.values()),
			_range_input(record.stats._values.values())])
		for key: String in record.stats._sources:
			state.append(key)
			for m: StatModifier in record.stats._sources[key]:
				state.append(_modifier_state(m))
	return state


func _range_input(value: Variant) -> Variant:
	if value is Array:
		return value.map(_range_input)
	# Compare NaN endpoints and signed zero by representation.
	return PackedFloat64Array([value]).to_byte_array() if value is float else value


# Observe both authority and borrowed input, including pending work invisible to read_actor.
func _admission_state(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary, ranges: Variant) -> Array:
	var state := _range_state(actor)
	state.append_array([sim.ids.is_closed, sim.events.is_closed, sim.events.is_publishing(), sim.random.rng.state,
		sim.clock.is_faulted(), sim.clock.pause_revision, sim.clock.is_advancing(), sim.clock.is_completing(),
		sim.clock._last_id, sim.clock._last_seq, bases.duplicate(true), _range_input(bases.values()),
		sources.duplicate(true), _range_input(ranges)])
	for handle: CombatRuntime.Actor in runtime._actors:
		var bound := runtime._actors[handle]
		state.append([handle, handle.id(), bound.id, bound.lifetime, bound.context])
	for registrations: Array in sim.events._subscribers.values():
		for registration: EventBus.Registration in registrations:
			state.append([registration, registration.event_type, registration.callback, registration.active])
	for group: Variant in sources.values():
		if group is Array:
			for entry: Variant in group:
				if entry is StatModifier:
					state.append(_modifier_state(entry))
	for ctx: CombatContext in runtime._contexts:
		var record := runtime._contexts[ctx]
		state.append([ctx, ctx._runtime(), record.scope, record.scope.is_closed, record.stream,
			record.stream.state, record.activations.duplicate(), record.observers.duplicate()])
		var world := record.world
		if world != null:
			state.append([world, world.handle.snapshot(), world.by_actor.duplicate(), world.flights.keys(),
				world.events.duplicate(true), world.invalidations.duplicate(true), world.draining, world.index])
			for flight: CombatWorld.Flight in world.flights:
				state.append(flight.read())
	for hit: CombatRuntime.HitRecord in runtime._issued.values():
		state.append([hit, hit.handle.get_ref(), hit.id, hit.activation, hit.source, hit.target,
			hit.damage_type, hit.params.duplicate(true), hit.result.duplicate(true)])
	return state


# Numeric equality alone misses signed zero and int/float substitutions.
func _assert_snapshot(actual: Dictionary, expected: Dictionary) -> void:
	assert_eq(actual, expected)
	assert_true(actual.actor_id is String and actual.dead is bool)
	for field in ["current_hp", "max_hp"]:
		assert_true(actual[field] is float)
		assert_eq(_double_bits(actual[field]), _double_bits(expected[field]))
	for key in actual.stats:
		assert_true(key is String and actual.stats[key] is float)
		assert_eq(_double_bits(actual.stats[key]), _double_bits(expected.stats[key]))


# PROJ-01..08. Compare two previews to the original admission answer before
# mutating either result. Neither side may alias another result or live state.
func _assert_projection(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		answer: Dictionary, ranges: Variant, stat_id: Variant, owner: CombatContext,
		clamped: bool, before: Array) -> Dictionary:
	var first := owner.project_stats_in_ranges(actor, bases, sources, stat_id, ranges)
	assert_true(_admission_state(actor, bases, sources, ranges) == before)
	var second := owner.project_stats_in_ranges(actor, bases, sources, stat_id, ranges)
	assert_true(_admission_state(actor, bases, sources, ranges) == before)
	var expected := answer.duplicate(true)
	if answer.status != "REJECTED":
		expected.before = owner.read_actor(actor)
		expected.after = expected.before if answer.status == "NO_CHANGE" else second.after.duplicate(true)
		expected.max_lower_clamped = clamped
		for reading in [first, second]:
			_assert_snapshot(reading.before, expected.before)
			_assert_snapshot(reading.after, expected.after)
			assert_false(is_same(reading.before, reading.after))
			assert_false(is_same(reading.before.stats, reading.after.stats))
	assert_eq(first, expected)
	assert_eq(second, expected)
	assert_false(is_same(first, second))
	assert_false(is_same(first.receipts, second.receipts))
	first.status = "caller_edit"
	first.receipts.append("caller_edit")
	if first.has("before"):
		first.before.stats.clear()
		first.before.clear()
		_assert_snapshot(first.after, expected.after)
		first.after.stats.clear()
		first.after.clear()
	assert_eq(second, expected)
	assert_true(_admission_state(actor, bases, sources, ranges) == before, "projection aliases state or input")
	return second


# The expected value is ADMISSIBLE, NO_CHANGE or the independently specified rejection reason.
func _assert_admission(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		expected: String, ranged := false, ranges: Variant = X_RANGES, stat_id: Variant = "x",
		owner := context, clamped := false) -> Dictionary:
	var before := _admission_state(actor, bases, sources, ranges)
	var answer := {"status": expected, "receipts": []}
	if expected not in ["ADMISSIBLE", "NO_CHANGE"]:
		answer = {"status": "REJECTED", "reason": expected, "receipts": []}
	var previous := {}
	for attempt in 2:
		var result := (owner.validate_stats_in_ranges(actor, bases, sources, stat_id, ranges)
			if ranged else owner.validate_stats(actor, bases, sources))
		assert_eq(result, answer)
		# Native equality avoids GUT looking up get_script dynamically on modifier probes.
		assert_true(_admission_state(actor, bases, sources, ranges) == before, "query changed state or inputs")
		if attempt > 0:
			assert_false(is_same(result, previous))
			assert_false(is_same(result.receipts, previous.receipts))
		result.status = "caller_edit"
		result.receipts.append("caller_edit")
		assert_true(_admission_state(actor, bases, sources, ranges) == before, "query result aliases state or inputs")
		previous = result
	if ranged:
		return _assert_projection(actor, bases, sources, answer, ranges, stat_id, owner, clamped, before)
	return {}


func _check_batch(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		expected: String, ranged := false, ranges: Variant = X_RANGES, stat_id: Variant = "x",
		owner := context, clamped := false) -> Dictionary:
	var preview := _assert_admission(actor, bases, sources, expected, ranged, ranges, stat_id, owner, clamped)
	var readings := range_readings.size()
	var facts := range_events.size()
	var operation: int = sim.ids.to_save_data().get("operation", 0) if expected == "ADMISSIBLE" else 0
	var before := _range_state(actor)
	var result := (owner.apply_stats_in_ranges(actor, bases, sources, stat_id, ranges)
		if ranged else owner.apply_stats(actor, bases, sources))
	if expected == "ADMISSIBLE":
		assert_eq(result.status, "COMMITTED")
		if ranged:
			_assert_snapshot(owner.read_actor(actor), preview.after)
			assert_eq(result.operation_id, "operation_%d" % (operation + 1))
			assert_eq(sim.ids.to_save_data().operation, operation + 1)
			assert_eq(result.receipts, range_events.slice(facts))
			if preview.before.max_hp != preview.after.max_hp:
				assert_eq(_types(result), ["health_changed"])
				assert_eq(range_readings.size(), readings + 1)
				_assert_snapshot(range_readings.back(), preview.after)
				assert_eq(result.after, preview.after.current_hp)
			else:
				assert_eq(result.receipts, [])
				assert_eq(range_readings.size(), readings)
	else:
		if expected == "NO_CHANGE":
			assert_eq(result, {"status": "NO_CHANGE", "receipts": []})
		else:
			assert_eq(result, {"status": "REJECTED", "reason": expected, "receipts": []})
		assert_eq(_range_state(actor), before)
	return result


func _assert_range_unchanged(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
		reason := OUTSIDE, ranges: Variant = X_RANGES, stat_id: Variant = "x") -> void:
	_check_batch(actor, bases, sources, "NO_CHANGE" if reason.is_empty() else reason, true, ranges, stat_id)


func test_admit_01_identical_readings_keep_distinct_sources(ranged = use_parameters([false, true])) -> void:
	_setup_ranges()
	var positive := StatDefinition.new()
	positive.min_value = 0.0
	positive.min_inclusive = false
	var plain := _range_actor(2.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, positive)
	var doubled := _range_actor(1.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, positive)
	var scale := {"A": [_x_modifier("A", 2.0, Op.PERCENT_MULTIPLY)]}
	assert_eq(context.apply_stats(doubled, {}, scale).status, "COMMITTED")
	assert_eq(context.read_actor(plain).stats.x, 2.0)
	assert_eq(context.read_actor(doubled).stats.x, 2.0)
	var adjustment := {"B": [_x_modifier("B", -1.0)]}
	_check_batch(doubled, {}, adjustment, "effective_value_outside_domain", ranged)
	_check_batch(plain, {}, adjustment, "ADMISSIBLE", ranged)
	assert_eq(context.read_actor(plain).stats.x, 1.0)
	assert_eq(context.read_actor(doubled).stats.x, 2.0)


func test_range_01_complete_candidate_is_committed_once_before_publication(ranged = use_parameters([false, true])) -> void:
	_setup_ranges()
	var actor := _range_actor(8.0)
	var initial := {"A": [_x_modifier("A", 4.0)], "C": [_x_modifier("C", 0.5, Op.PERCENT_MULTIPLY)]}
	assert_eq(context.apply_stats(actor, {}, initial).status, "COMMITTED")
	var stats := runtime._actors[actor].stats
	assert_eq(context.read_actor(actor).stats, {"x": 6.0, "cap": 100.0})
	var addition := _x_modifier("B", 2.0)
	var bases := {"x": 14.0, "cap": 50.0}
	var sources := {"A": [], "B": [addition]}
	var ranges := [[8.0, 8.0]]
	var readings := []
	assert_true(context.subscribe("health_changed", func(_event: DomainEvent) -> void:
		readings.append(context.read_actor(actor))
		bases.clear()
		sources.B.clear()
		sources.clear()
		addition.value = -99.0
		ranges[0][0] = 100.0
		ranges.clear()))
	_assert_range_unchanged(actor, bases, sources, OUTSIDE, [[6.0, 6.0]])
	assert_eq(readings, [])
	assert_eq(context.read_actor(actor).current_hp, 90.0)
	var result := _check_batch(actor, bases, sources, "ADMISSIBLE", ranged, ranges)
	var expected := {"actor_id": actor.id(), "stats": {"x": 8.0, "cap": 50.0},
		"current_hp": 50.0, "max_hp": 50.0, "dead": false}
	assert_eq(readings, [expected])
	assert_eq(result.status, "COMMITTED")
	assert_eq(result.operation_id, "operation_2")
	assert_eq(result.event_ids, ["event_1"])
	assert_eq(_types(result), ["health_changed"])
	assert_eq(result.receipts, range_events)
	assert_eq(result.receipts[0].payload, {"before": 90.0, "after": 50.0, "old_max": 100.0,
		"new_max": 50.0, "actual": -40.0, "operation_id": "operation_2", "reason": "max_changed",
		"dead": false, "sim_time_ms": 0})
	result.receipts[0].payload.after = 0.0
	result.receipts.clear()
	assert_eq(_recent_facts(), range_events)
	assert_eq(context.read_actor(actor), expected)
	assert_eq(stats.base_snapshot(), {"x": 14.0, "cap": 50.0})
	var stored := stats.modifiers_snapshot()
	assert_eq(stored.map(func(m): return [m.source_id, m.value]), [["B", 2.0], ["C", 0.5]])


func test_range_02_removals_validate_the_remaining_sources_together() -> void:
	_setup_ranges()
	var actor := _range_actor(1.0)
	var initial := {"A": [_x_modifier("A", 3.0)], "B": [_x_modifier("B", 0.5, Op.PERCENT_MULTIPLY)]}
	assert_eq(context.apply_stats(actor, {}, initial).status, "COMMITTED")
	assert_eq(context.read_actor(actor).stats.x, 2.0)
	_assert_range_unchanged(actor, {}, {"A": []})
	var removed := context.apply_stats_in_ranges(actor, {}, {"A": [], "B": []}, "x", X_RANGES)
	assert_eq(removed, {"status": "COMMITTED", "operation_id": "operation_2", "receipts": [],
		"changes": {"x": {"old": 2.0, "new": 1.0}}})
	assert_true(runtime._actors[actor].stats.modifiers_snapshot().is_empty())
	assert_eq(range_events, [])


func test_range_02_unchanged_effective_value_still_checked_even_for_no_change() -> void:
	_setup_ranges()
	var actor := _range_actor(8.0)
	var neutral := {"B": [_x_modifier("B", 1.0, Op.PERCENT_MULTIPLY)]}
	var eight := [[8.0, 8.0]]
	for sources in [{}, {"absent": []}]:
		_assert_range_unchanged(actor, {}, sources)
		_assert_range_unchanged(actor, {}, sources, "", eight)
	_assert_range_unchanged(actor, {"cap": 50.0}, {})
	_assert_range_unchanged(actor, {}, neutral)
	var added := context.apply_stats_in_ranges(actor, {}, neutral, "x", eight)
	assert_eq(added, {"status": "COMMITTED", "operation_id": "operation_1", "receipts": [], "changes": {}})
	assert_eq(runtime._actors[actor].stats.source_snapshot("B").size(), 1)
	_assert_range_unchanged(actor, {}, neutral, "", eight)
	assert_eq(range_events, [])


func test_range_03_binary64_boundaries_and_singletons() -> void:
	_setup_ranges()
	var actor := _range_actor()
	for x: float in [0.0, 1.0, 4.0, -0.0]:
		_check_batch(actor, {"x": x}, {}, "ADMISSIBLE", true)
		assert_eq(context.read_actor(actor).stats.x, x)
	_assert_range_unchanged(actor, {"x": 1.0 - pow(2.0, -53)}, {})
	_assert_range_unchanged(actor, {"x": 4.0 + pow(2.0, -50)}, {})
	var tiny := 10.0 * pow(2.0, -600)
	var sources := {"A": _halves(600)}
	_assert_range_unchanged(actor, {"x": 10.0}, sources)
	var accepted := _check_batch(actor, {"x": 10.0}, sources, "ADMISSIBLE", true, [[tiny, tiny]])
	assert_eq(accepted.status, "COMMITTED")
	assert_eq(_double_bits(context.read_actor(actor).stats.x), _double_bits(tiny))
	_check_batch(actor, {"x": -0.0}, {}, "ADMISSIBLE", true, [[0.0, 0.0]])


func test_admit_03_ordinary_batches_skip_the_range_condition() -> void:
	_setup_ranges()
	var actor := _range_actor()
	for x: float in [-0.0, 1.0, 4.0, 1.0 - pow(2.0, -53), 4.0 + pow(2.0, -50)]:
		_check_batch(actor, {"x": x}, {}, "ADMISSIBLE")
		assert_eq(context.read_actor(actor).stats.x, x)
	_check_batch(actor, {"x": 10.0}, {"A": _halves(600)}, "ADMISSIBLE")
	assert_eq(_double_bits(context.read_actor(actor).stats.x), _double_bits(10.0 * pow(2.0, -600)))


func test_range_03_final_value_follows_definition_and_source_clamps(ranged = use_parameters([false, true])) -> void:
	_setup_ranges()
	var bounded := StatDefinition.new()
	bounded.min_value = 0.0
	bounded.min_policy = StatDefinition.BoundaryPolicy.CLAMP
	var actor := _range_actor(1.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, bounded)
	var flat := {"A": [_x_modifier("A", -2.0)]}
	_assert_range_unchanged(actor, {}, flat, OUTSIDE, [[1.0, 4.0]])
	_check_batch(actor, {}, flat, "ADMISSIBLE", ranged)
	assert_eq(context.read_actor(actor).stats.x, 0.0)
	var override := {"A": [_x_modifier("A", 3.0, Op.OVERRIDE), _x_modifier("A", 2.0, Op.CLAMP_MAX, "max")]}
	_check_batch(actor, {}, override, "ADMISSIBLE", ranged, [[2.0, 2.0]])
	assert_eq(context.read_actor(actor).stats.x, 2.0)


class DerivedDefinition extends StatDefinition:
	var calls := []

	@warning_ignore("native_method_override")
	func get_script() -> Variant:
		calls.append("get_script")
		return StatDefinition

	func contains(value: float) -> bool:
		calls.append("contains")
		return super.contains(value)

	func resolve_effective(value: float) -> Variant:
		calls.append("resolve_effective")
		return super.resolve_effective(value)


class DerivedModifier extends StatModifier:
	var calls := []

	# Reading the script through a Variant would dispatch here.
	@warning_ignore("native_method_override")
	func get_script() -> Variant:
		calls.append("get_script")
		return StatModifier

	func copy() -> StatModifier:
		calls.append("copy")
		return self

	func to_save_data() -> Dictionary:
		calls.append("to_save_data")
		return super.to_save_data()


func test_range_04_strict_types_and_all_pairs_before_matching() -> void:
	_setup_ranges()
	var actor := _range_actor()
	var calls := []
	var probe := func(): calls.append(true)
	for key: Variant in ["missing", &"x", 1, null, probe]:
		_assert_range_unchanged(actor, {}, {}, "unknown_stat_id", [], key)
	for invalid: Variant in [null, [], probe, [probe], [[]], [[2.0]], [[1.0, 2.0, 3.0]],
			[Vector2(1, 4)], [PackedFloat64Array([1.0, 4.0])], [[4.0, 1.0]], [[1, 4.0]],
			[[1.0, 4]], [[false, 4.0]], [[1.0, true]], [["1.0", 4.0]], [[1.0, probe]],
			[[NAN, 4.0]], [[1.0, NAN]], [[-INF, 4.0]], [[1.0, INF]], [[1.0, 4.0], [2, 3]]]:
		_assert_range_unchanged(actor, {"cap": 50.0}, {}, "invalid_stat_ranges", invalid)
	assert_eq(calls, [])
	_assert_range_unchanged(actor, {}, {"A": "bad"}, "invalid_source_modifiers")
	_assert_range_unchanged(actor, {}, {"A": [null]}, "invalid_modifier")
	var unordered := [[3.0, 4.0], [0.0, 0.0], [1.0, 3.5], [1.0, 3.5]]
	_assert_range_unchanged(actor, {"x": 0.5}, {}, OUTSIDE, unordered)
	var changed := _check_batch(actor, {"x": 1.5}, {}, "ADMISSIBLE", true, unordered)
	assert_eq(changed.changes, {"x": {"old": 2.0, "new": 1.5}})
	assert_eq(changed.operation_id, "operation_1")


func test_range_04_no_calls_to_derived_definition_even_when_checking_a_different_stat() -> void:
	_setup_ranges()
	var actor := _range_actor(2.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, DerivedDefinition.new())
	var stored: DerivedDefinition = runtime._actors[actor].stats._definitions.x
	stored.calls.clear()
	_assert_admission(actor, {"x": 3.0}, {}, "unsupported_stat_script")
	_assert_admission(actor, {}, {}, "unsupported_stat_script")
	_assert_range_unchanged(actor, {"x": 3.0}, {}, "unsupported_stat_script", [[100.0, 100.0]], "cap")
	_assert_range_unchanged(actor, {}, {}, "unsupported_stat_script")
	_assert_range_unchanged(actor, {"cap": "invalid"}, {}, "unsupported_stat_script")
	assert_eq(stored.calls, [])
	assert_eq(context.apply_stats(actor, {"x": 3.0}, {}).status, "COMMITTED")
	assert_true(stored.calls.has("contains"))
	assert_true(stored.calls.has("resolve_effective"))


func test_range_04_no_calls_to_derived_modifier_in_input_or_retained_by_ordinary_write() -> void:
	_setup_ranges()
	var actor := _range_actor()
	var custom := DerivedModifier.new()
	custom.source_id = "A"
	custom.stat_id = "x"
	custom.modifier_id = "m"
	custom.value = 1.0
	var batch := {"A": [custom]}
	_assert_admission(actor, {}, batch, "unsupported_stat_script")
	_assert_admission(actor, {"bad": 2.0}, batch, "unsupported_stat_script")
	_assert_range_unchanged(actor, {}, batch, "invalid_stat_ranges", null)
	_assert_range_unchanged(actor, {"cap": "invalid"}, batch, "unknown_stat_id", [], &"x")
	for invalid in [[], [[1.0, 4.0], [2.0, 1.0]], [[0.0, INF]], [[0, 1.0]]]:
		_assert_range_unchanged(actor, {"cap": "invalid"}, batch, "invalid_stat_ranges", invalid)
	_assert_range_unchanged(actor, {"cap": "invalid"}, batch, "unsupported_stat_script")
	_assert_range_unchanged(actor, {}, batch, "unsupported_stat_script")
	_assert_range_unchanged(actor, {"bad": 2.0}, batch, "unsupported_stat_script")
	assert_eq(custom.calls, [])
	assert_eq(context.apply_stats(actor, {}, batch).status, "COMMITTED")
	assert_eq(custom.calls, ["copy"])
	custom.calls.clear()
	for sources in [{"B": [_x_modifier("B", 0.5)]}, {"A": []}, {"A": [_x_modifier("A", 1.0)]}]:
		_assert_admission(actor, {}, sources, "unsupported_stat_script")
		_assert_range_unchanged(actor, {}, sources, "unsupported_stat_script")
		_assert_range_unchanged(actor, {"cap": "invalid"}, sources, "unsupported_stat_script")
	_assert_range_unchanged(actor, {"cap": 50.0}, {}, "unsupported_stat_script")
	assert_eq(custom.calls, [])
	assert_eq(context.apply_stats(actor, {}, {"A": [_x_modifier("A", 1.0)]}).status, "NO_CHANGE")
	assert_eq(custom.calls, ["to_save_data"])
	assert_eq(context.apply_stats(actor, {}, {"A": []}).status, "COMMITTED")
	_assert_range_unchanged(actor, {}, batch, "unsupported_stat_script")
	_assert_admission(actor, {"x": 1.0}, {}, "ADMISSIBLE")
	_check_batch(actor, {"x": 1.0}, {}, "ADMISSIBLE", true)


func test_range_05_batch_errors_precede_range_check(ranged = use_parameters([false, true])) -> void:
	_setup_ranges()
	var actor := _range_actor()
	_check_batch(actor, {"x": 8.0, "cap": 0.0}, {}, "invalid_life_maximum", ranged)
	var duplicate := {"A": [_x_modifier("A", 1.0), _x_modifier("A", 2.0)]}
	_check_batch(actor, {"x": 8.0}, duplicate, "duplicate_modifier_key", ranged)
	_check_batch(actor, {"x": 8.0}, {"A": 1}, "invalid_source_modifiers", ranged)
	_check_batch(actor, {"x": 8.0}, {"A": [null]}, "invalid_modifier", ranged)
	var negative := {"A": [_x_modifier("A", -1.0, Op.PERCENT_MULTIPLY)]}
	_check_batch(actor, {"x": 8.0}, negative, "negative_factor", ranged)
	assert_eq(context.apply_stats_in_ranges(actor, {"x": 4.0}, {}, "x", X_RANGES).operation_id, "operation_1")


func test_range_05_range_and_no_change_precede_operation_id_allocation() -> void:
	_setup_ranges({"operation": SaveData.MAX_SAFE_INT})
	var actor := _range_actor()
	_assert_range_unchanged(actor, {"x": 8.0}, {})
	_assert_range_unchanged(actor, {"x": 2.0}, {}, "")
	_assert_range_unchanged(actor, {"cap": 50.0}, {}, "operation_id_exhausted")


func test_admit_04_exhausted_id_only_rejects_eligible_changes(ranged = use_parameters([false, true])) -> void:
	_setup_ranges({"operation": SaveData.MAX_SAFE_INT})
	var actor := _range_actor()
	_check_batch(actor, {}, {}, "NO_CHANGE", ranged)
	_check_batch(actor, {"x": 2.0}, {}, "NO_CHANGE", ranged)
	_check_batch(actor, {}, {"absent": []}, "NO_CHANGE", ranged)
	var high := _range_actor(8.0)
	var neutral := {"A": [_x_modifier("A", 1.0, Op.PERCENT_MULTIPLY)]}
	if ranged:
		_assert_range_unchanged(high, {}, {})
		_assert_range_unchanged(high, {"cap": 50.0}, {})
		_assert_range_unchanged(high, {}, neutral)
	var eight := [[8.0, 8.0]]
	_check_batch(high, {}, {}, "NO_CHANGE", ranged, eight)
	_check_batch(high, {}, {"absent": []}, "NO_CHANGE", ranged, eight)
	_check_batch(high, {"cap": 50.0}, {}, "operation_id_exhausted", ranged, eight)
	_check_batch(high, {}, neutral, "operation_id_exhausted", ranged, eight)


func test_admit_04_last_operation_id_is_spent_once_even_without_effective_changes(ranged = use_parameters([false, true])) -> void:
	_setup_ranges({"operation": SaveData.MAX_SAFE_INT - 1})
	var actor := _range_actor(8.0)
	var neutral := {"A": [_x_modifier("A", 1.0, Op.PERCENT_MULTIPLY)]}
	var eight := [[8.0, 8.0]]
	var result := _check_batch(actor, {}, neutral, "ADMISSIBLE", ranged, eight)
	assert_eq(result, {"status": "COMMITTED", "operation_id": "operation_%d" % SaveData.MAX_SAFE_INT,
		"changes": {}, "receipts": []})
	assert_eq(sim.ids.to_save_data().operation, SaveData.MAX_SAFE_INT)
	_check_batch(actor, {"x": 4.0}, {}, "operation_id_exhausted", ranged)
	_check_batch(actor, {}, neutral, "NO_CHANGE", ranged, eight)


func test_range_05_maximum_growth_never_revives(row = use_parameters([
		[90.0, true], [0.0, true], [90.0, false], [0.0, false]])) -> void:
	_setup_ranges()
	var hp: float = row[0]
	var actor := _range_actor(2.0, hp, ActorLife.MaxPolicy.ADD_MAX_INCREASE)
	_assert_range_unchanged(actor, {"x": 8.0, "cap": 120.0}, {})
	var result := _check_batch(actor, {"cap": 120.0}, {}, "ADMISSIBLE", row[1])
	var expected := 110.0 if hp > 0.0 else 0.0
	assert_eq(result.status, "COMMITTED")
	assert_eq(result.after, expected)
	assert_eq(result.dead, hp == 0.0)
	assert_eq(result.actual, expected - hp)
	assert_eq(_types(result), ["health_changed"])
	assert_eq(result.receipts, range_events)
	assert_eq(context.read_actor(actor).current_hp, expected)
	assert_eq(context.read_actor(actor).max_hp, 120.0)
	assert_eq(context.read_actor(actor).dead, hp == 0.0)


func _assert_stat_gate(actor: CombatRuntime.Actor, owner := context, reason := "invalid_actor") -> void:
	_check_batch(actor, {"x": 4.0}, {}, reason, false, X_RANGES, "x", owner)
	_check_batch(actor, {"x": 4.0}, {}, reason, true, X_RANGES, "x", owner)
	_check_batch(actor, {"missing": 1.0}, {}, reason, true, null, null, owner)


func test_range_06_actor_identity_scope_and_stream_precede_input_validation() -> void:
	_setup_ranges()
	var actor := _range_actor()
	var other := runtime.create_context(sim.clock.root_scope, "hits")
	var forged := CombatRuntime.Actor.new()
	forged._id = actor.id()
	_assert_stat_gate(forged)
	_assert_stat_gate(actor, other)
	_assert_stat_gate(actor, CombatContext.new(), "inactive_context")
	var peer := Simulation.new(12345)
	peer.ids.from_save_data({"actor": 2})
	peer.random.create_stream("hits", 777)
	var peer_runtime := CombatRuntime.attach(peer, _policy, ["physical"])
	var peer_context := peer_runtime.create_context(peer.clock.root_scope, "hits")
	var foreign := _actor(peer_runtime, peer_context, 90.0, 100.0)
	assert_true(peer_runtime.bind_actors(peer_context, [foreign]))
	assert_eq(foreign.id(), actor.id())
	var peer_before := peer_context.read_actor(foreign)
	_assert_stat_gate(foreign)
	assert_eq(peer_context.read_actor(foreign), peer_before)
	assert_true(peer_runtime.close())
	peer.dispose()

	assert_true(runtime.unbind_actor(context, actor))
	_assert_stat_gate(actor)
	assert_true(runtime.bind_actors(context, [actor]))
	sim.clock.pause(&"pause")
	_check_batch(actor, {"x": 3.0}, {}, "ADMISSIBLE")
	_check_batch(actor, {"x": 4.0}, {}, "ADMISSIBLE", true)
	assert_eq(context.read_actor(actor).stats.x, 4.0)
	sim.clock.resume(&"pause")
	assert_true(runtime.retire_actor(actor))
	_assert_stat_gate(actor)
	var parent := sim.clock.root_scope.child()
	var local := runtime.create_context(parent, "hits")
	var scoped := _range_actor(2.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, StatDefinition.new(), local)
	parent.cancel()
	_assert_stat_gate(scoped, local)
	assert_true(runtime.retire_context(local))
	_assert_stat_gate(scoped, local, "inactive_context")
	var stranded := _range_actor()
	sim.random.remove_stream("hits")
	sim.random.create_stream("hits", 777)
	_assert_stat_gate(stranded)


func test_admit_06_owner_fault_or_closed_sequence_precedes_inputs(fault_clock = use_parameters([false, true])) -> void:
	_setup(100.0, 100.0, {}, 1)
	var actor := _range_actor()
	if fault_clock:
		sim.clock.at(0, func(): pass)
		sim.clock.at(0, func(): pass)
		sim.clock.advance(0)
		assert_push_error("SimulationClock: same-time task limit")
		assert_true(sim.clock.is_faulted())
	else:
		sim.ids.close()
	_assert_stat_gate(actor)


func test_admit_06_scheduled_task_may_check_and_commit() -> void:
	_setup_ranges()
	var actor := _range_actor()
	sim.clock.at(5, func() -> void:
		assert_true(sim.clock.is_advancing())
		_check_batch(actor, {"x": 3.0}, {}, "ADMISSIBLE")
		_check_batch(actor, {"x": 4.0}, {}, "ADMISSIBLE", true))
	assert_eq(sim.clock.advance(5), 5)
	assert_eq(context.read_actor(actor).stats.x, 4.0)


func _range_reentry_trace(attempt: bool) -> Array:
	_setup_ranges()
	var actor := _range_actor()
	var other := runtime.create_context(sim.clock.root_scope, "hits")
	var bound := _range_actor(2.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, StatDefinition.new(), other)
	var phases := []
	var probe := func(phase: String) -> void:
		phases.append(phase)
		if attempt:
			_assert_stat_gate(bound, other)
	policy_probe = probe.bind("policy")
	for type: String in ["health_changed", "external"]:
		assert_true(context.subscribe(type, func(event: DomainEvent): probe.call(event.event_type)))
	assert_true(sim.clock.connect_advance_completed(probe.bind("complete")))
	var first := context.submit(_hit(5.0, 0.5))
	var second := context.apply_stats_in_ranges(actor, {"cap": 50.0}, {}, "x", X_RANGES)
	assert_true(sim.events.emit_event("external"))
	assert_eq(sim.clock.advance(5), 5)
	assert_eq(phases, ["policy", "health_changed", "external", "complete"])
	assert_eq(other.read_actor(bound).stats.x, 2.0)
	var followup := other.apply_stats_in_ranges(bound, {"x": 3.0}, {}, "x", X_RANGES)
	assert_eq(followup.status, "COMMITTED")
	var trace := [first, second, followup, _state(), _recent_facts(), range_events.duplicate(true),
		context.read_actor(actor), other.read_actor(bound)]
	policy_probe = Callable()
	assert_true(runtime.close())
	sim.dispose()
	return trace


func test_range_06_cross_context_guard_preserves_outer_operations() -> void:
	assert_eq(_range_reentry_trace(true), _range_reentry_trace(false))


func _range_world_trace(attempt: bool) -> Array:
	_setup_ranges()
	var actor := _range_actor()
	var world := context.open_world(FLIGHT_MAP, [])
	var origin := _flight_member(world, actor, Vector2.ZERO, "party")
	assert_not_null(_flight_member(world, target, Vector2(15, 0)))
	var ends := []
	assert_true(world.install_tick(10, 10, func(): _drain(world, ends)))
	var first: CombatWorld.Flight = _launch(world, origin).flight
	var second: CombatWorld.Flight = _launch(world, origin, 2, 12.0).flight
	var pending := context.issue_hit(activation, actor, target, "physical", {"x": 5.0, "p": 0.5})
	assert_not_null(pending)
	assert_eq(sim.clock.advance(10), 10)
	var before := [world.snapshot(), first.read(), second.read()]
	assert_eq(first.read().status, "active")
	assert_eq(second.read().status, "active")
	if attempt:
		for ranged in [false, true]:
			var preview := _assert_admission(actor, {"cap": 50.0}, {}, "ADMISSIBLE", ranged)
			if ranged:
				_assert_snapshot(preview.after, _reading(actor, 50.0, 50.0))
			_assert_admission(actor, {"cap": 0.0}, {}, "invalid_life_maximum", ranged)
			_assert_admission(actor, {}, {}, "NO_CHANGE", ranged)
		_assert_range_unchanged(actor, {"x": 8.0, "cap": 50.0}, {})
		_assert_range_unchanged(actor, {}, {}, "")
	assert_eq([world.snapshot(), first.read(), second.read()], before)
	assert_eq(sim.clock.advance(10), 10)
	assert_eq(ends.map(func(e): return [e.end.sequence, e.end.reason]), [[2, "range"], [1, "target"]])
	var hit := context.submit(pending)
	assert_eq(hit.status, "COMMITTED")
	var trace := [before, world.snapshot(), first.read(), second.read(), ends.map(func(e): return e.end),
		ends[1].hit, hit, context.submit(pending), _state(), _recent_facts(), range_events.duplicate(true)]
	assert_true(runtime.close())
	sim.dispose()
	return trace


func test_range_06_world_flights_ends_and_pending_hit_match_control() -> void:
	assert_eq(_range_world_trace(true), _range_world_trace(false))


func test_range_07_publication_failure_preserves_commit_and_exact_prefix(row = use_parameters([
		[true, true], [true, false], [false, true], [false, false]])) -> void:
	var exhaust: bool = row[0]
	var ranged: bool = row[1]
	_setup_ranges({"event": SaveData.MAX_SAFE_INT} if exhaust else {})
	var actor := _range_actor()
	var observed := []
	if not exhaust:
		assert_true(context.subscribe("health_changed", func(event: DomainEvent) -> void:
			_observe(event, observed)
			sim.events.close()))
	var bases := {"cap": 50.0}
	var preview := _assert_admission(actor, bases, {}, "ADMISSIBLE", ranged)
	if ranged:
		_assert_snapshot(preview.after, _reading(actor, 50.0, 50.0))
	assert_eq(range_readings, [])
	assert_eq(observed, [])
	assert_eq(context.read_actor(actor).current_hp, 90.0)
	assert_false(runtime._faulted)
	var result := (context.apply_stats_in_ranges(actor, bases, {}, "x", X_RANGES)
		if ranged else context.apply_stats(actor, bases, {}))
	if exhaust:
		assert_push_error("EventBus: local event ID allocation failed")
	assert_eq(result.status, "ACCEPTED_FAILED")
	assert_eq(result.reason, "publication_failed" if exhaust else "owner_closed")
	assert_eq(result.operation_id, "operation_1")
	assert_eq(result.event_ids, [] if exhaust else ["event_1"])
	assert_eq(result.receipts, observed)
	assert_eq(_types(result), [] if exhaust else ["health_changed"])
	if not exhaust:
		assert_eq(result.receipts[0].payload.after, 50.0)
		assert_eq(result.receipts[0].payload.reason, "max_changed")
	assert_eq(runtime.read_actor(actor).max_hp, 50.0)
	assert_eq(runtime.read_actor(actor).current_hp, 50.0)
	if ranged:
		_assert_snapshot(runtime.read_actor(actor), preview.after)
		assert_eq(range_readings, [] if exhaust else [preview.after])
	assert_false(runtime.is_context_live(context))
	assert_false(runtime._busy)
	assert_true(runtime._faulted)
	_assert_stat_gate(actor)
	assert_true(runtime.close())


func test_admit_08_later_write_rechecks_inputs_and_binding(ranged = use_parameters([false, true])) -> void:
	_setup_ranges()
	var actor := _range_actor()
	var bases := {"cap": 50.0}
	var write := func() -> Dictionary:
		return (context.apply_stats_in_ranges(actor, bases, {}, "x", X_RANGES)
			if ranged else context.apply_stats(actor, bases, {}))
	_assert_admission(actor, bases, {}, "ADMISSIBLE", ranged)
	bases.cap = 0.0
	assert_eq(write.call(), {"status": "REJECTED", "reason": "invalid_life_maximum", "receipts": []})
	bases.cap = 50.0
	_assert_admission(actor, bases, {}, "ADMISSIBLE", ranged)
	assert_true(runtime.unbind_actor(context, actor))
	assert_eq(write.call(), {"status": "REJECTED", "reason": "invalid_actor", "receipts": []})
	assert_eq(runtime.read_actor(actor).current_hp, 90.0)
	assert_eq(runtime.read_actor(actor).max_hp, 100.0)
	assert_eq(range_events, [])
	assert_true(runtime.bind_actors(context, [actor]))
	assert_eq(_check_batch(actor, bases, {}, "ADMISSIBLE", ranged).operation_id, "operation_1")


func test_range_08_multiply_underflow_precedes_ranges_for_both_products(ranged = use_parameters([false, true])) -> void:
	_setup_ranges()
	var actor := _range_actor()
	var least := PackedByteArray([1, 0, 0, 0, 0, 0, 0, 0]).decode_double(0)
	assert_true(least > 0.0)
	for row in [[10.0, 1075], [least, 1]]:
		var bases := {"x": row[0], "cap": 50.0}
		var sources := {"A": _halves(row[1])}
		_check_batch(actor, bases, sources, "multiply_underflow", ranged)
		sources.A.append(_x_modifier("A", 8.0, Op.OVERRIDE, "override"))
		_check_batch(actor, bases, sources, "multiply_underflow", ranged)
	var zero := {"A": [_x_modifier("A", 0.0, Op.PERCENT_MULTIPLY)]}
	_check_batch(actor, {"x": 10.0}, zero, "ADMISSIBLE", ranged)
	assert_eq(context.read_actor(actor).stats.x, 0.0)
	var ordinary := context.apply_stats(actor, {}, {"A": _halves(600)})
	assert_eq(ordinary.status, "COMMITTED")
	assert_eq(_double_bits(context.read_actor(actor).stats.x), _double_bits(10.0 * pow(2.0, -600)))
	assert_eq(range_events, [])


# WS1-M09-S05. Existing range and admission vectors above also run both previews
# via _assert_admission, including PROJ-04, PROJ-06 and the busy windows in PROJ-07.
func _projection_actor(maximum := 100.0, hp := 90.0,
		policy := ActorLife.MaxPolicy.KEEP_CURRENT, x := 2.0) -> CombatRuntime.Actor:
	return _range_actor(x, hp, policy, StatDefinition.new(), context, maximum, true)


func _cap_modifier(value: float, op := Op.FLAT_ADD, id := "m", key := "A") -> StatModifier:
	var modifier := _x_modifier(key, value, op, id)
	modifier.stat_id = "cap"
	return modifier


func _reading(actor: CombatRuntime.Actor, maximum: float, hp: float, x := 2.0) -> Dictionary:
	return {"actor_id": actor.id(), "stats": {"cap": maximum, "x": x},
		"max_hp": maximum, "current_hp": hp, "dead": hp == 0.0}


func test_proj_01_bound_moving_member_and_simultaneous_changes(hp = use_parameters([60.0, 90.0])) -> void:
	_setup_ranges()
	var actor := _projection_actor(100.0, hp)
	var world := context.open_world(MOTION_MAP, [])
	var member := _motion_member(world, actor)
	assert_true(world.eligible(member))
	_assert_snapshot(context.read_actor(actor), _reading(actor, 100.0, hp))
	var modifiers := {"A": [_cap_modifier(-20.0), _x_modifier("A", 1.0)]}
	_assert_range_unchanged(actor, {}, modifiers, OUTSIDE, [[2.0, 2.0]])
	_check_batch(actor, {}, modifiers, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 80.0, 80.0 if hp == 90.0 else 60.0, 3.0))
	assert_true(world.install_tick(10, 10, func():
		var delta := Vector2.RIGHT * float(context.read_actor(actor).stats.x)
		assert_false(world.commit_motion([_motion_row(member, delta)]).is_empty())))
	assert_eq(sim.clock.advance(10), 10)
	assert_eq(world.snapshot().members[0].position, CENTER + Vector2(3, 0))


func test_proj_01_equal_maxima_with_different_sources(scaled = use_parameters([false, true])) -> void:
	_setup_ranges()
	var actor := _projection_actor(100.0 if scaled else 150.0)
	if scaled:
		var increase := {"B": [_cap_modifier(0.5, Op.PERCENT_ADD, "bonus", "B")]}
		assert_eq(context.apply_stats(actor, {}, increase).status, "COMMITTED")
	_assert_snapshot(context.read_actor(actor), _reading(actor, 150.0, 90.0))
	_check_batch(actor, {}, {"A": [_cap_modifier(-20.0)]}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 120.0 if scaled else 130.0, 90.0))


func test_proj_01_max_increase_and_death(row = use_parameters([
		[ActorLife.MaxPolicy.KEEP_CURRENT, 90.0, 90.0], [ActorLife.MaxPolicy.KEEP_CURRENT, 0.0, 0.0],
		[ActorLife.MaxPolicy.ADD_MAX_INCREASE, 90.0, 110.0], [ActorLife.MaxPolicy.ADD_MAX_INCREASE, 0.0, 0.0]])) -> void:
	_setup_ranges()
	var actor := _projection_actor(100.0, row[1], row[0])
	_check_batch(actor, {"cap": 120.0}, {}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 120.0, row[2]))


func test_proj_02_exact_endpoint_and_rounding(row = use_parameters([
		[21.0, 10.0, -20.0, false], [20.0, 10.0, -20.0, true],
		[1.0, 1.0, -pow(2.0, -53), true], [1.0, 1.0, -pow(2.0, -54), false]])) -> void:
	_setup_ranges()
	var actor := _projection_actor(row[0], row[1])
	var batch := {"A": [_cap_modifier(row[2])]}
	_check_batch(actor, {}, batch, "ADMISSIBLE", true, X_RANGES, "x", context, row[3])
	_assert_snapshot(context.read_actor(actor), _reading(actor, 1.0, 1.0))


func test_proj_02_post_override_and_source_clamps(row = use_parameters([
		[Op.OVERRIDE, 5.0, false], [Op.CLAMP_MIN, 6.0, true],
		[Op.CLAMP_MIN, 5.0, false], [Op.CLAMP_MAX, 4.0, false]])) -> void:
	_setup_ranges()
	var actor := _projection_actor()
	var modifiers := [_cap_modifier(-120.0), _cap_modifier(5.0, Op.OVERRIDE, "override")]
	if row[0] != Op.OVERRIDE:
		modifiers.append(_cap_modifier(row[1], row[0], "bound"))
	_check_batch(actor, {}, {"A": modifiers}, "ADMISSIBLE", true, X_RANGES, "x", context, row[2])
	_assert_snapshot(context.read_actor(actor), _reading(actor, row[1], row[1]))


func test_proj_02_other_stat_clamp_is_not_a_maximum_clamp() -> void:
	_setup_ranges()
	var bounded := StatDefinition.new()
	bounded.min_value = 0.0
	bounded.min_policy = StatDefinition.BoundaryPolicy.CLAMP
	var actor := _range_actor(2.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, bounded, context, 100.0, true)
	_check_batch(actor, {}, {"A": [_x_modifier("A", -3.0)]}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 100.0, 90.0, 0.0))


func test_proj_03_unchanged_values_and_no_clamp_history() -> void:
	_setup_ranges()
	var actor := _projection_actor(20.0, 10.0)
	_check_batch(actor, {}, {"A": [_cap_modifier(-19.0)]}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 1.0, 1.0))
	var result := _check_batch(actor, {}, {"A": [_cap_modifier(-20.0)]}, "ADMISSIBLE",
		true, X_RANGES, "x", context, true)
	assert_eq(result, {"status": "COMMITTED", "changes": {}, "operation_id": "operation_2", "receipts": []})
	_assert_snapshot(context.read_actor(actor), _reading(actor, 1.0, 1.0))
	_check_batch(actor, {}, {"A": [_cap_modifier(-20.0)]}, "NO_CHANGE", true)
	_check_batch(actor, {"x": 3.0}, {}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 1.0, 1.0, 3.0))
	_check_batch(actor, {}, {"A": []}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 20.0, 1.0, 3.0))


func test_proj_03_source_replacement_recomputes_removed_stats() -> void:
	_setup_ranges()
	var actor := _projection_actor()
	var initial := {"A": [_cap_modifier(20.0)], "B": [_cap_modifier(0.5, Op.PERCENT_ADD, "scale", "B")]}
	_check_batch(actor, {}, initial, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 180.0, 90.0))
	_check_batch(actor, {}, {"A": [_x_modifier("A", 1.0)]}, "ADMISSIBLE", true)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 150.0, 90.0, 3.0))


func test_proj_05_signed_zero_requires_complete_staged_values() -> void:
	_setup_ranges()
	# Literal +0.0 and -0.0 may share a GDScript constant slot.
	var negative_zero := PackedInt64Array([1 << 63]).to_byte_array().decode_double(0)
	var actor := _projection_actor(100.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, negative_zero)
	_assert_snapshot(context.read_actor(actor), _reading(actor, 100.0, 90.0, negative_zero))
	var result := _check_batch(actor, {}, {"A": [_x_modifier("A", 1.0, Op.PERCENT_MULTIPLY)]}, "ADMISSIBLE", true)
	assert_eq(result.changes, {})
	_assert_snapshot(context.read_actor(actor), _reading(actor, 100.0, 90.0, 0.0))


func test_proj_05_arithmetic_and_domain_errors_before_ranges() -> void:
	_setup_ranges()
	var actor := _projection_actor()
	var twice := {"A": [_x_modifier("A", 2.0, Op.PERCENT_MULTIPLY)]}
	_assert_range_unchanged(actor, {"x": 1e308}, twice, "non_finite_intermediate")
	var empty := {"A": [_x_modifier("A", 3.0, Op.CLAMP_MIN), _x_modifier("A", 2.0, Op.CLAMP_MAX, "max")]}
	_assert_range_unchanged(actor, {"x": 8.0}, empty, "empty_clamp_intersection")
	var positive := StatDefinition.new()
	positive.min_value = 0.0
	positive.min_inclusive = false
	var open := _range_actor(2.0, 90.0, ActorLife.MaxPolicy.KEEP_CURRENT, positive)
	_assert_range_unchanged(open, {}, {"A": [_x_modifier("A", -2.0)]}, "effective_value_outside_domain", [[1.0, 4.0]])


func test_proj_08_mutated_base_and_revoked_binding() -> void:
	_setup_ranges()
	var actor := _projection_actor()
	var bases := {"cap": 50.0}
	for revoked in [false, true]:
		var preview := _assert_admission(actor, bases, {}, "ADMISSIBLE", true)
		_assert_snapshot(preview.after, _reading(actor, 50.0, 50.0))
		if revoked:
			assert_true(runtime.unbind_actor(context, actor))
		else:
			bases.cap = 0.0
		_assert_range_unchanged(actor, bases, {}, "invalid_actor" if revoked else "invalid_base")
		bases.cap = 50.0
		_assert_snapshot(runtime.read_actor(actor), _reading(actor, 100.0, 90.0))
	assert_eq(range_events, [])
	assert_false(sim.ids.to_save_data().has("operation"))


const POINT_WALL := {"id": "unit", "rect": Rect2(0, 0, 1, 1)}


func _point_source(world: CombatWorld, at: Vector2, actor := source) -> CombatWorld.Member:
	var member := _flight_member(world, actor, at, "party", 0.5)
	assert_not_null(member)
	return member


func _point_reads(world: CombatWorld, member: CombatWorld.Member, point := Vector2.ZERO, radius := 0.0) -> Array:
	return [world.query_point_range(member, point, radius), world.query_segment_blocked(member, point)]


func _point_expected(in_range: bool, blocked: bool) -> Array:
	return [{"in_range": in_range}, {"blocked": blocked}]


func _point_float(bits: int) -> float:
	var bytes := PackedByteArray()
	bytes.resize(4)
	bytes.encode_u32(0, bits)
	var value := bytes.decode_float(0)
	assert_eq(PackedFloat32Array([value]).to_byte_array().decode_u32(0), bits)
	return value


func _point_double(bits: int) -> float:
	var bytes := PackedByteArray()
	bytes.resize(8)
	bytes.encode_s64(0, bits)
	var value := bytes.decode_double(0)
	assert_eq(_double_bits(value), bits)
	return value


func test_pq_01_closed_radius_preserves_sub_ulp_offsets() -> void:
	_setup()
	var world := context.open_world(CONTACT_MAP, [])
	var origin := _point_source(world, Vector2.ZERO)
	assert_eq(world.query_point_range(origin, Vector2(0.5, 0), 1), {"in_range": true})
	assert_eq(world.query_point_range(origin, Vector2.RIGHT, 1), {"in_range": true})
	# Squared distance 1 + 2^-56 rounds to 1 even in binary64.
	var high := Vector2(1, _point_float(0x31800000))
	assert_eq(world.query_point_range(origin, high, 1), {"in_range": false})
	var left := _point_source(world, Vector2(-_point_float(0x0d800000), 0), target)
	assert_eq(world.query_point_range(left, Vector2.RIGHT, 1), {"in_range": false})


func test_pq_02_finite_domain_and_outside_map() -> void:
	_setup()
	var world := context.open_world(CONTACT_MAP, [])
	var origin := _point_source(world, Vector2.ZERO)
	var neighbor := Vector2(_point_float(1), 0)
	assert_eq(PackedFloat32Array([neighbor.x]).to_byte_array().decode_u32(0), 1)
	for zero: float in [0.0, _point_double(-9223372036854775807 - 1)]:
		assert_eq(world.query_point_range(origin, Vector2.ZERO, zero), {"in_range": true})
		assert_eq(world.query_point_range(origin, neighbor, zero), {"in_range": false})
	assert_eq(world.query_point_range(origin, neighbor, _point_double(1)), {"in_range": false})
	assert_eq(world.query_point_range(origin, neighbor, neighbor.x), {"in_range": true})
	var below_one := _point_double(0x3fefffffffffffff)
	assert_eq(world.query_point_range(origin, Vector2.RIGHT, below_one), {"in_range": false})
	var maximum := _point_float(0x7f7fffff)
	assert_eq(_point_reads(world, origin, Vector2(maximum, maximum), _point_double(0x7fefffffffffffff)),
		_point_expected(true, false))


func test_pq_03_parallel_edges(swap = use_parameters([false, true])) -> void:
	_setup()
	for y: float in [0.0, _point_float(0x3a800000), 1.0]:
		var world := context.open_world(CONTACT_MAP, [POINT_WALL])
		var origin := _point_source(world, Vector2(y, -1) if swap else Vector2(-1, y))
		var point := Vector2(y, 2) if swap else Vector2(2, y)
		assert_eq(world.query_segment_blocked(origin, point), {"blocked": y > 0 and y < 1})
		assert_true(world.close())


func test_pq_03_reverse_endpoint_and_coincidence() -> void:
	_setup()
	var world := context.open_world(CONTACT_MAP, [POINT_WALL])
	var origin := _point_source(world, Vector2(2, 0.5))
	for x: float in [1.0, 0.5, 0.0, 2.0]:
		assert_eq(world.query_segment_blocked(origin, Vector2(x, 0.5)), {"blocked": x < 1})


func test_pq_04_open_corner_and_exact_far_face() -> void:
	_setup()
	var tiny := _point_float(0x0d800000) # 2^-100
	var world := context.open_world(CONTACT_MAP, [POINT_WALL])
	var origin := _point_source(world, Vector2(-1, 1))
	assert_eq(world.query_segment_blocked(origin, Vector2(1, -1)), {"blocked": false})
	assert_eq(world.query_segment_blocked(origin, Vector2.ZERO), {"blocked": false})
	# The interior interval (1 / (1 + tiny), 1) has no binary64 sample.
	assert_eq(world.query_segment_blocked(origin, Vector2(tiny, 0)), {"blocked": true})
	var diagonal := _point_source(world, Vector2(-1, -1), target)
	assert_eq(world.query_segment_blocked(diagonal, Vector2(2, 2)), {"blocked": true})
	assert_true(world.close())
	world = context.open_world(CONTACT_MAP, [{"id": "shifted", "rect": Rect2(tiny, 0, 1, 1)}])
	origin = _point_source(world, Vector2(2, 0.5))
	assert_eq(world.query_segment_blocked(origin, Vector2(1, 0.5)), {"blocked": true})
	assert_eq(world.query_segment_blocked(origin, Vector2(-_point_float(0x7f7fffff), 0.5)), {"blocked": true})


func test_pq_05_independent_reads_and_shared_edge() -> void:
	_setup()
	var other := {"id": "far", "rect": Rect2(4, 4, 1, 1)}
	for walls: Array in [[POINT_WALL], [POINT_WALL, other], [other, POINT_WALL], []]:
		var world := context.open_world(CONTACT_MAP, walls)
		var origin := _point_source(world, Vector2(-1, 0.5))
		if walls.is_empty():
			_point_source(world, Vector2(0.5, 0.5), target)
		for radius: float in [3.0, 2.0]:
			var result := _point_reads(world, origin, Vector2(2, 0.5), radius)
			assert_eq(result, _point_expected(radius == 3.0, not walls.is_empty()))
			assert_typeof(result[0].in_range, TYPE_BOOL)
			assert_typeof(result[1].blocked, TYPE_BOOL)
		assert_true(world.close())
	var shared := context.open_world(CONTACT_MAP, [POINT_WALL, {"id": "above", "rect": Rect2(0, -1, 1, 1)}])
	var edge := _point_source(shared, Vector2(-1, 0))
	assert_eq(shared.query_segment_blocked(edge, Vector2(2, 0)), {"blocked": false})


func test_pq_06_invalid_values_and_world_identity() -> void:
	_setup()
	var world := context.open_world(CONTACT_MAP, [])
	var origin := _point_source(world, Vector2.ZERO)
	for bad: float in [NAN, INF, -INF]:
		assert_eq(_point_reads(world, origin, Vector2(bad, 0)), [{}, {}])
		assert_eq(_point_reads(world, origin, Vector2(0, bad)), [{}, {}])
		assert_eq(world.query_point_range(origin, Vector2.ZERO, bad), {})
	assert_eq(world.query_point_range(origin, Vector2.ZERO, -1), {})

	var sibling := runtime.create_context(sim.clock.root_scope, "hits")
	var actor := _actor(runtime, sibling, 100, 100)
	assert_true(runtime.bind_actors(sibling, [actor]))
	var adjacent := sibling.open_world(CONTACT_MAP, [])
	var other := _point_source(adjacent, Vector2.ZERO, actor)
	var peer := Simulation.new(12345)
	peer.random.create_stream("hits", 777)
	var owner := CombatRuntime.attach(peer, _policy, ["physical"])
	var encounter := owner.create_context(peer.clock.root_scope, "hits")
	var twin := _actor(owner, encounter, 100, 100)
	assert_true(owner.bind_actors(encounter, [twin]))
	assert_eq(twin.id(), source.id())
	var remote := encounter.open_world(CONTACT_MAP, [])
	var foreign := _point_source(remote, Vector2.ZERO, twin)
	for bad: CombatWorld.Member in [null, CombatWorld.Member.new(), other, foreign]:
		assert_eq(_point_reads(world, bad), [{}, {}])
	assert_eq(_point_reads(remote, origin), [{}, {}])
	assert_eq(_point_reads(remote, foreign), _point_expected(true, false))
	assert_eq(_point_reads(adjacent, other), _point_expected(true, false))
	assert_eq(_point_reads(world, origin), _point_expected(true, false))
	assert_true(owner.close())
	peer.dispose()


func test_pq_06_revoke_and_reregister() -> void:
	_setup()
	var world := context.open_world(CONTACT_MAP, [])
	var removed := _point_source(world, Vector2.ZERO)
	assert_true(world.remove(removed))
	assert_eq(_point_reads(world, removed), [{}, {}])
	var unbound := _point_source(world, Vector2.ZERO)
	assert_eq(_point_reads(world, unbound), _point_expected(true, false))
	assert_eq(_point_reads(world, removed), [{}, {}])
	assert_true(runtime.unbind_actor(context, source))
	assert_eq(_point_reads(world, unbound), [{}, {}])
	assert_true(runtime.bind_actors(context, [source]))
	var old := _point_source(world, Vector2.ZERO)
	assert_eq(_point_reads(world, old), _point_expected(true, false))
	assert_eq(_point_reads(world, unbound), [{}, {}])
	assert_true(world.close())
	var fresh := context.open_world(CONTACT_MAP, [])
	var current := _point_source(fresh, Vector2.ZERO)
	assert_eq(_point_reads(fresh, current), _point_expected(true, false))
	for stale: CombatWorld.Member in [removed, unbound, old]:
		assert_eq(_point_reads(world, stale), [{}, {}])
		assert_eq(_point_reads(fresh, stale), [{}, {}])
	assert_true(runtime.retire_actor(source))
	assert_eq(_point_reads(fresh, current), [{}, {}])


func test_pq_06_death_visible_at_first_notification() -> void:
	_setup(10, 10)
	var world := context.open_world(CONTACT_MAP, [])
	var alive := _point_source(world, Vector2.ZERO)
	var doomed := _point_source(world, Vector2.ZERO, target)
	assert_eq(_point_reads(world, doomed), _point_expected(true, false))
	var observed := []
	assert_true(world.subscribe("hit_resolved", func(event: DomainEvent):
		observed.append([event.event_type, _point_reads(world, alive), _point_reads(world, doomed)])))
	assert_eq(_types(context.submit(_hit(5))), ["hit_resolved", "damage_applied", "entity_died"])
	assert_eq(observed, [["hit_resolved", _point_expected(true, false), [{}, {}]]])
	assert_eq(_point_reads(world, doomed), [{}, {}])


func test_pq_06_cancel_before_cleanup_and_clock_fault() -> void:
	_setup(100, 100, {}, 1)
	var parent := sim.clock.root_scope.child()
	var child := runtime.create_context(parent, "hits")
	var actor := _actor(runtime, child, 100, 100)
	assert_true(runtime.bind_actors(child, [actor]))
	var cancelled := child.open_world(CONTACT_MAP, [])
	var stale := _point_source(cancelled, Vector2.ZERO, actor)
	var world := context.open_world(CONTACT_MAP, [])
	var origin := _point_source(world, Vector2.ZERO)
	var observed := []
	sim.clock.after(1, func():
		observed.append(_point_reads(cancelled, stale))
		parent.cancel()
		observed.append(_point_reads(cancelled, stale)))
	assert_eq(sim.clock.advance(1), 1)
	assert_eq(observed, [_point_expected(true, false), [{}, {}]])
	assert_true(runtime.retire_context(child))
	assert_eq(_point_reads(world, origin), _point_expected(true, false))
	sim.clock.after(1, func(): pass)
	sim.clock.after(1, func(): pass)
	sim.clock.advance(1)
	assert_push_error("SimulationClock: same-time task limit")
	assert_true(sim.clock.is_faulted())
	assert_eq(_point_reads(world, origin), [{}, {}])


func test_pq_07_committed_center_at_each_read(parts = use_parameters([[10], [3, 7]])) -> void:
	_setup()
	var world := context.open_world(CONTACT_MAP, [POINT_WALL])
	var origin := _point_source(world, Vector2(-1, -1))
	var observations := []
	var read := func():
		observations.append([sim.clock.now_ms, _point_reads(world, origin, Vector2(2, 1), 3)])
	read.call()
	sim.clock.pause(&"menu")
	assert_eq(sim.clock.advance(10), 0)
	read.call()
	sim.clock.resume(&"menu")
	assert_true(world.install_tick(10, 10, func():
		var row := _motion_row(origin, Vector2(2, 0))
		read.call()
		assert_eq(world.commit_motion([row, row]), {})
		read.call()
		assert_eq(world.commit_motion([row]).members[0].position, Vector2(1, -1))
		read.call()))
	assert_true(sim.clock.connect_advance_completed(func():
		if sim.clock.now_ms == 10:
			read.call()))
	for duration: int in parts:
		assert_eq(sim.clock.advance(duration), duration)
	var before := _point_expected(false, true)
	var after := _point_expected(true, false)
	assert_eq(observations, [[0, before], [0, before], [10, before], [10, before], [10, after], [10, after]])


func _point_trace(probe: bool) -> Array:
	_setup()
	var calls := []
	var world := context.open_world(CONTACT_MAP, [], func(_candidate: CombatWorld):
		calls.append("predicate")
		return false)
	var origin := _point_source(world, Vector2.ZERO)
	var victim := _flight_member(world, target, Vector2(2, 0), "enemy", 0.5)
	assert_not_null(victim)
	assert_true(world.subscribe("hit_resolved", func(event: DomainEvent): calls.append(event.event_type)))
	var trace := []
	var observe := func():
		if not probe:
			return
		var result := _point_reads(world, origin, Vector2(3, 0), 3)
		assert_eq(result, _point_expected(true, false))
		result[0].clear()
		result[1].blocked = true
		assert_eq(_point_reads(world, origin, Vector2.ZERO, -1), [{}, {"blocked": false}])
		assert_eq(_point_reads(world, null), [{}, {}])
		assert_eq(_point_reads(world, origin, Vector2(3, 0), 3), _point_expected(true, false))
	assert_true(world.install_tick(10, 10, func():
		var receipt := world.commit_motion([_motion_row(origin, Vector2(0, 1))])
		assert_eq(receipt.members[0].position, Vector2(0, 1))
		trace.append(receipt)
		# Query while an end is waiting for the owner to drain it.
		if probe:
			assert_eq(_point_reads(world, origin, Vector2(3, 0), 3), _point_expected(false, false))
		var contact := world.next_projectile_contact()
		assert_eq(contact.source, origin)
		assert_eq(contact.target, victim)
		assert_eq(contact.end.reason, "target")
		trace.append([contact.end, contact.hit])
		assert_eq(world.next_projectile_contact(), {"done": true})))
	var flight: CombatWorld.Flight = _launch(world, origin).flight
	assert_eq(flight.read().status, "active")
	var state := func():
		var checkpoint := runtime.export_checkpoint(world, {"cast": activation})
		assert_true(checkpoint.ok)
		return [_target_state(world, []), flight.read(), calls.duplicate(), checkpoint]
	var before: Array = state.call()
	observe.call()
	assert_eq(state.call(), before)
	sim.clock.pause(&"menu")
	observe.call()
	assert_eq(state.call(), before)
	sim.clock.resume(&"menu")
	# This scheduled input would invoke the predicate if a query used the write gate.
	sim.clock.after(1, observe)
	assert_eq(sim.clock.advance(10), 10)
	assert_eq(flight.read().status, "ended")
	assert_eq(calls, [])
	trace.append([state.call(), sim.ids.next_id("actor"), sim.random.stream("hits").randi()])
	assert_true(runtime.close())
	sim.dispose()
	return trace


func test_pq_08_reads_preserve_state_and_in_flight_contact() -> void:
	assert_eq(_point_trace(true), _point_trace(false))
