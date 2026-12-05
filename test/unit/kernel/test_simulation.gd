extends GutTest


func test_event_metadata_and_observer_snapshots_are_instance_local() -> void:
	var a := Simulation.new(42)
	var b := Simulation.new(42)
	var payload := {"nested": [{"value": 7}], "other": 2}
	var seen: Array[DomainEvent] = []
	var b_seen: Array[DomainEvent] = []
	a.events.subscribe("hit", func(event: DomainEvent) -> void:
		event.event_type = "tampered"
		event.event_id = "tampered"
		event.timestamp = -1.0
		event.payload["nested"][0]["value"] = 99
		event.payload["sim_time_ms"] = -1
	)
	a.events.subscribe(EventBus.ANY_EVENT, func(event: DomainEvent) -> void: seen.append(event))
	b.events.subscribe("hit", func(event: DomainEvent) -> void: b_seen.append(event))
	a.clock.advance(13)
	assert_true(a.events.emit_event("hit", "actor_1", "actor_2", payload))
	assert_eq(seen.size(), 1)
	assert_eq(seen[0].event_type, "hit")
	assert_eq(seen[0].event_id, "event_1")
	assert_eq(seen[0].timestamp, 0.013)
	assert_eq(seen[0].payload["sim_time_ms"], 13)
	assert_eq(seen[0].payload["nested"][0]["value"], 7)
	assert_eq(payload["nested"][0]["value"], 7)
	assert_false(payload.has("sim_time_ms"))
	assert_true(b_seen.is_empty())
	assert_true(b.events.emit_event("hit"))
	assert_eq(b_seen[0].event_id, "event_1")
	assert_eq(b_seen[0].payload["sim_time_ms"], 0)
	var history := a.events.recent_events
	history[0].payload["nested"][0]["value"] = 55
	history[0].source_id = "wrong"
	history.clear()
	assert_eq(a.events.recent_events[0].payload["nested"][0]["value"], 7)
	assert_eq(a.events.recent_events[0].source_id, "actor_1")
	assert_false(a.events.has_method("emit_domain_event"))
	a.dispose()
	b.dispose()


func test_invalid_payload_does_not_consume_ids_or_touch_cache() -> void:
	var sim := Simulation.new(9)
	var bad_object := RefCounted.new()
	var cyclic_array: Array = []
	cyclic_array.append(cyclic_array)
	var cyclic_dict: Dictionary = {}
	cyclic_dict["self"] = cyclic_dict
	var invalid: Array[Dictionary] = [
		{"object": bad_object}, {"callback": func() -> void: pass}, {"bad": Vector2.ONE},
		{"nan": NAN}, {"inf": INF}, {"nested": {1: "bad"}}, {"cycle": cyclic_array}, cyclic_dict,
	]
	for data in invalid:
		assert_false(sim.events.emit_event("hit", "", "", data))
		assert_push_error("EventBus: simulation payload must be finite acyclic value data")
	for data: Dictionary in [{"sim_time_ms": 0}, {&"sim_time_ms": 0}]:
		assert_false(sim.events.emit_event("hit", "", "", data))
		assert_push_error("EventBus: sim_time_ms is reserved")
	assert_false(sim.events.emit_event(""))
	assert_push_error("EventBus: invalid simulation event type")
	assert_false(sim.events.emit_event(EventBus.ANY_EVENT))
	assert_push_error("EventBus: invalid simulation event type")
	assert_true(sim.ids.to_save_data().is_empty())
	assert_true(sim.events.recent_events.is_empty())
	# Release intentionally constructed cycles; the bus never retained either.
	cyclic_array.clear()
	cyclic_dict.clear()
	var shared: Array = [1, &"value", null, true]
	assert_true(sim.events.emit_event("hit", "", "", {"left": shared, "right": shared}))
	var cached := sim.events.recent_events[0]
	assert_eq(cached.event_id, "event_1")
	cached.payload["left"][0] = 2
	assert_eq(cached.payload["right"][0], 1)
	sim.dispose()


func test_dispose_from_event_retires_remaining_callbacks_and_all_containers() -> void:
	var sim := Simulation.new(11)
	var clock := sim.clock
	var events := sim.events
	var random := sim.random
	var ids := sim.ids
	var calls: Array[String] = []
	var scope := clock.root_scope.child()
	var handle := clock.every(5, func() -> void: calls.append("unexpected"), 0, scope)
	events.subscribe("end", func(_event: DomainEvent) -> void:
		calls.append("end")
		sim.dispose()
	)
	events.subscribe("end", func(_event: DomainEvent) -> void: calls.append("later"))
	assert_true(events.emit_event("end"))
	assert_eq(calls, ["end"] as Array[String])
	assert_true(sim.is_disposed)
	assert_null(sim.clock)
	assert_null(sim.random)
	assert_null(sim.events)
	assert_null(sim.ids)
	assert_true(clock.is_closed)
	assert_true(events.is_closed)
	assert_true(random.is_closed)
	assert_true(ids.is_closed)
	assert_true(scope.is_closed)
	assert_false(handle.is_pending())
	assert_eq(clock.root_scope.pending_count(), 0)
	assert_eq(events.get_subscription_count(), 0)
	assert_true(events.recent_events.is_empty())
	assert_false(events.emit_event("end"))
	assert_push_error("EventBus: bus is closed")
	sim.dispose()


func test_dispose_breaks_callback_ownership_cycles_and_leaves_other_simulation_alive() -> void:
	var sim := Simulation.new(12)
	var other := Simulation.new(12)
	var clock := sim.clock
	var bus := sim.events
	# Construct bound Callables in a separate frame so VM temporaries in the
	# assertion's frame cannot keep their captured argument alive.
	var retained_ref := _install_captured_owner(clock, bus)
	assert_true(_ref_alive(retained_ref))
	assert_eq(sim.random.randf(), other.random.randf())
	assert_eq(sim.ids.next_id("actor"), other.ids.next_id("actor"))
	sim.dispose()
	assert_null(retained_ref.get_ref())
	assert_eq(other.ids.next_id("actor"), "actor_2")
	assert_eq(other.clock.advance(100), 100)
	assert_true(other.events.emit_event("x"))
	other.dispose()


func _install_captured_owner(clock: SimulationClock, bus: EventBus) -> WeakRef:
	var owner := RefCounted.new()
	clock.after(100, _keep_object.bind(owner))
	bus.subscribe("x", _keep_event_object.bind(owner))
	return weakref(owner) as WeakRef


func _ref_alive(value: WeakRef) -> bool:
	return value.get_ref() != null


func _keep_object(_value: RefCounted) -> void:
	pass


func _keep_event_object(_event: DomainEvent, _value: RefCounted) -> void:
	pass


func test_thousand_isolated_simulation_lifetimes_have_identical_traces_and_release_components() -> void:
	var reference := Simulation.new(772)
	var expected := _schedule_isolation_fixture(reference)
	reference.clock.advance(20)
	assert_eq(expected.size(), 3)
	reference.dispose()

	for iteration in range(1000):
		var a := Simulation.new(772)
		var b := Simulation.new(772)
		var a_log := _schedule_isolation_fixture(a)
		var b_log := _schedule_isolation_fixture(b)
		var component_refs := _simulation_component_refs(a)
		_advance_fixture(a, 3)
		_advance_fixture(b, 9)
		_advance_fixture(a, 17)
		assert_eq(a_log, expected, "simulation A trace %d" % iteration)
		a.dispose()
		for component_ref in component_refs:
			assert_null(component_ref.get_ref())
		_advance_fixture(b, 11)
		assert_eq(b_log, expected, "simulation B trace %d" % iteration)
		b.dispose()


func _simulation_component_refs(sim: Simulation) -> Array[WeakRef]:
	return [
		weakref(sim.clock) as WeakRef,
		weakref(sim.clock.root_scope) as WeakRef,
		weakref(sim.random) as WeakRef,
		weakref(sim.ids) as WeakRef,
		weakref(sim.events) as WeakRef,
	]


func _advance_fixture(sim: Simulation, delta_ms: int) -> void:
	sim.clock.advance(delta_ms)


func _schedule_isolation_fixture(sim: Simulation) -> Array[Dictionary]:
	var output: Array[Dictionary] = []
	var scope := sim.clock.root_scope.child()
	sim.random.create_stream("loot", 9223372036854775807)
	sim.random.create_stream("encounter", -101)
	sim.events.subscribe("sample", func(event: DomainEvent) -> void:
		output.append(event.payload)
	)
	for due: int in [2, 7, 13]:
		sim.clock.at(due, func() -> void:
			sim.events.emit_event("sample", sim.ids.next_id("actor"), "", {
				"actor": sim.ids.next_id("cast"),
				"loot": sim.random.stream("loot").randi(),
				"encounter": sim.random.stream("encounter").randi(),
			})
		, scope)
	return output



func test_event_id_exhaustion_is_atomic_and_foreign_event_objects_are_rejected() -> void:
	var a := Simulation.new(1)
	var b := Simulation.new(2)
	assert_true(b.events.emit_event("foreign"))
	var foreign := b.events.recent_events[0]
	assert_false(a.events.emit_event("x", "", "", {"event": foreign}))
	assert_push_error("EventBus: simulation payload must be finite acyclic value data")
	assert_true(a.ids.to_save_data().is_empty())
	var saturated := {"event": SaveData.MAX_SAFE_INT}
	assert_true(a.ids.validate_save_data(saturated).is_empty())
	a.ids.from_save_data(saturated)
	assert_false(a.events.emit_event("x"))
	assert_push_error("EventBus: local event ID allocation failed")
	assert_eq(a.ids.to_save_data(), saturated)
	assert_true(a.events.recent_events.is_empty())
	a.dispose()
	b.dispose()


func test_authoritative_trace_is_same_without_subscribers_and_with_observers() -> void:
	var a := Simulation.new(7)
	var b := Simulation.new(7)
	var observed: Array[int] = []
	b.events.subscribe("step", func(event: DomainEvent) -> void:
		observed.append(int(event.payload["sim_time_ms"]))
		# Observation may mutate its copy, never the authoritative values.
		event.payload["roll"] = -1
	)
	var a_trace := _schedule_authoritative_fixture(a)
	var b_trace := _schedule_authoritative_fixture(b)
	a.clock.advance(20)
	assert_eq(b.clock.run_until(func() -> bool: return b_trace.size() == 3, 20, 3), SimulationClock.StopReason.CONDITION_MET)
	assert_eq(a_trace, b_trace)
	assert_eq(observed, [2, 7, 13] as Array[int])
	assert_eq(a.events.get_subscription_count(), 0)
	a.dispose()
	b.dispose()


func _schedule_authoritative_fixture(sim: Simulation) -> Array[Dictionary]:
	var trace: Array[Dictionary] = []
	sim.random.create_stream("run", 77)
	for due: int in [2, 7, 13]:
		sim.clock.at(due, func() -> void:
			var entry := {
				"time": sim.clock.now_ms,
				"roll": sim.random.stream("run").randi(),
				"id": sim.ids.next_id("actor"),
			}
			trace.append(entry)
			sim.events.emit_event("step", "", "", entry)
		)
	return trace



func test_d5_simulation_publication_gate_survives_nested_close_until_outer_exit() -> void:
	var sim := Simulation.new(5)
	var bus := sim.events
	var log: Array[String] = []
	assert_false(bus.is_publishing())
	bus.subscribe("outer", func(_event: DomainEvent) -> void:
		assert_true(bus.is_publishing())
		log.append("outer")
		assert_true(bus.emit_event("inner"))
		assert_true(bus.is_publishing(), "nested close must not clear outer publication gate")
		log.append("outer_exit")
	)
	bus.subscribe("inner", func(_event: DomainEvent) -> void:
		assert_true(bus.is_publishing())
		log.append("inner")
		sim.dispose()
		assert_true(bus.is_publishing(), "logical close cannot release active publication gate")
	)
	bus.subscribe(EventBus.ANY_EVENT, func(_event: DomainEvent) -> void: log.append("unexpected"))
	assert_true(bus.emit_event("outer"))
	assert_false(bus.is_publishing())
	assert_true(bus.is_closed)
	assert_eq(log, ["outer", "inner", "outer_exit"] as Array[String])
	assert_eq(bus.get_subscription_count(), 0)


func test_simulation_listener_arity_and_bound_callback_use_shared_admission() -> void:
	var sim := Simulation.new(5)
	var bus := sim.events
	var log: Array[String] = []
	bus.subscribe("x", func() -> void: pass)
	assert_push_error("EventBus.subscribe: listener must accept exactly one unbound event argument")
	bus.subscribe("x", func(_event: DomainEvent, _extra: int) -> void: pass)
	assert_push_error("EventBus.subscribe: listener must accept exactly one unbound event argument")
	assert_eq(bus.get_subscription_count(), 0)
	bus.subscribe("x", _record_bound_event.bind(log))
	assert_true(bus.emit_event("x"))
	assert_eq(log, ["event_1"] as Array[String])
	assert_false(bus.is_publishing())
	sim.dispose()


func _record_bound_event(event: DomainEvent, log: Array[String]) -> void:
	log.append(event.event_id)


func test_runtime_domain_claims_require_an_idle_live_owner() -> void:
	var sim := Simulation.new(1, 1)
	var other := Simulation.new(1)
	assert_false(sim.try_claim_runtime_domain(&""))
	assert_true(sim.try_claim_runtime_domain(&"one"))
	assert_false(sim.try_claim_runtime_domain(&"one"))
	assert_true(other.try_claim_runtime_domain(&"one"))
	sim.events.subscribe("probe", func(_event: DomainEvent) -> void:
		assert_false(sim.try_claim_runtime_domain(&"busy")))
	assert_true(sim.events.emit_event("probe"))
	sim.clock.at(0, func() -> void: assert_false(sim.try_claim_runtime_domain(&"busy")))
	sim.clock.advance(0)
	assert_true(sim.try_claim_runtime_domain(&"busy"))
	sim.clock.at(0, func() -> void: pass)
	sim.clock.advance(0)
	assert_push_error("SimulationClock: same-time task limit")
	assert_true(sim.clock.is_faulted())
	assert_false(sim.try_claim_runtime_domain(&"faulted"))
	sim.dispose()
	assert_false(sim.try_claim_runtime_domain(&"disposed"))
	other.dispose()


func test_receipt_survives_close_and_is_independent_of_observer_and_cache() -> void:
	var sim := Simulation.new(1)
	sim.events.max_recent_events = 0
	sim.clock.advance(7)
	var input := {"nested": [{"n": 4}]}
	sim.events.subscribe("fact", func(event: DomainEvent) -> void:
		event.payload.nested[0].n = 99
		sim.events.close())
	var receipt := sim.events.emit_event_with_receipt("fact", "s", "t", input)
	assert_eq(receipt, {"event_id": "event_1", "event_type": "fact", "source_id": "s",
		"target_id": "t", "sim_time_ms": 7, "payload": {"sim_time_ms": 7, "nested": [{"n": 4}]}})
	receipt.payload.nested[0].n = 5
	assert_eq(input.nested[0].n, 4)
	assert_eq(sim.ids.to_save_data(), {"event": 1})
	assert_true(sim.events.recent_events.is_empty())
	sim.dispose()
