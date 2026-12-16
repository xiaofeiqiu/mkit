extends GutTest

var events: EventService
var _received: Array = []


func before_each() -> void:
	events = EventService.new()
	add_child_autofree(events)
	_received = []


func _record_event(event: DomainEvent) -> void:
	_received.append(event)


# --- emit_domain_event ---


func test_tc_er_01_domain_event_emitted_signal_fires() -> void:
	var evt := DomainEvent.create("test_event", "src", "tgt", {"key": 1})
	watch_signals(events)
	events.emit_domain_event(evt)
	assert_signal_emitted(events, "domain_event_emitted")
	assert_signal_emitted_with_parameters(events, "domain_event_emitted", [evt])


func test_tc_er_02_recent_events_grows() -> void:
	for i in 3:
		events.emit_domain_event(DomainEvent.create("e", "s", "t", {}))
	assert_eq(events.recent_events.size(), 3)


func test_tc_er_03_recent_events_capped_at_max() -> void:
	events.max_recent_events = 5
	for i in 8:
		events.emit_domain_event(DomainEvent.create("e", "s", "t", {}))
	assert_eq(events.recent_events.size(), 5)


func test_tc_er_04_oldest_event_discarded_when_full() -> void:
	events.max_recent_events = 2
	var evt1 := DomainEvent.create("first", "s", "t", {})
	var evt2 := DomainEvent.create("second", "s", "t", {})
	var evt3 := DomainEvent.create("third", "s", "t", {})
	events.emit_domain_event(evt1)
	events.emit_domain_event(evt2)
	events.emit_domain_event(evt3)
	assert_eq(events.recent_events[0], evt2)
	assert_eq(events.recent_events[1], evt3)


func test_tc_er_05_null_event_is_ignored() -> void:
	watch_signals(events)
	events.emit_domain_event(null)
	assert_signal_not_emitted(events, "domain_event_emitted")
	assert_eq(events.recent_events.size(), 0)


# --- emit_event convenience ---


func test_tc_er_06_emit_event_builds_domain_event() -> void:
	events.emit_event("room_cleared", "r01", "t01", {"reason": "all_dead"})
	var de: DomainEvent = events.recent_events.back()
	assert_eq(de.event_type, "room_cleared")
	assert_eq(de.source_id, "r01")
	assert_eq(de.target_id, "t01")
	assert_eq(de.payload.get("reason"), "all_dead")


# --- subscribe / unsubscribe ---


func test_tc_er_07_subscriber_receives_matching_event() -> void:
	events.subscribe("entity_died", _record_event)
	var evt := DomainEvent.create("entity_died", "e01", "", {})
	events.emit_domain_event(evt)
	assert_eq(_received.size(), 1)
	assert_eq(_received[0], evt)


func test_tc_er_08_subscriber_ignores_other_event_types() -> void:
	events.subscribe("entity_died", _record_event)
	events.emit_event("room_cleared", "r01")
	assert_eq(_received.size(), 0)


func test_tc_er_09_duplicate_subscribe_is_noop() -> void:
	events.subscribe("entity_died", _record_event)
	events.subscribe("entity_died", _record_event)
	events.emit_event("entity_died", "e01")
	assert_eq(_received.size(), 1)


func test_tc_er_10_unsubscribe_stops_delivery() -> void:
	events.subscribe("entity_died", _record_event)
	events.unsubscribe("entity_died", _record_event)
	events.emit_event("entity_died", "e01")
	assert_eq(_received.size(), 0)


func test_tc_er_11_is_subscribed_reflects_state() -> void:
	assert_false(events.is_subscribed("entity_died", _record_event))
	events.subscribe("entity_died", _record_event)
	assert_true(events.is_subscribed("entity_died", _record_event))
	events.unsubscribe("entity_died", _record_event)
	assert_false(events.is_subscribed("entity_died", _record_event))


func test_tc_er_12_subscriber_also_gets_signal_dispatch() -> void:
	events.subscribe("entity_died", _record_event)
	watch_signals(events)
	events.emit_event("entity_died", "e01")
	assert_signal_emitted(events, "domain_event_emitted")
	assert_eq(_received.size(), 1)


func test_tc_er_13_any_event_subscriber_receives_all_events_once() -> void:
	events.subscribe(EventService.ANY_EVENT, _record_event)
	events.subscribe("entity_died", _record_event)

	events.emit_event("entity_died", "e01")
	events.emit_event("room_cleared", "r01")

	assert_eq(_received.size(), 2)
	assert_eq((_received[0] as DomainEvent).event_type, "entity_died")
	assert_eq((_received[1] as DomainEvent).event_type, "room_cleared")


func test_signal_and_both_groups_are_snapshotted_before_notification() -> void:
	var log: Array[String] = []
	var precise := func(_event: DomainEvent) -> void: log.append("precise")
	var replaced := func(_event: DomainEvent) -> void: log.append("replaced")
	var late := func(_event: DomainEvent) -> void: log.append("late")
	var wildcard := func(_event: DomainEvent) -> void: log.append("wildcard")
	events.subscribe("x", precise)
	events.subscribe("x", replaced)
	events.subscribe(EventService.ANY_EVENT, precise)
	events.subscribe(EventService.ANY_EVENT, wildcard)
	events.domain_event_emitted.connect(func(_event: DomainEvent) -> void:
		log.append("signal")
		events.unsubscribe("x", replaced)
		events.subscribe("x", replaced)
		events.subscribe(EventService.ANY_EVENT, late)
	, CONNECT_ONE_SHOT)
	events.emit_event("x")
	assert_eq(log, ["signal", "precise", "wildcard"] as Array[String])
	log.clear()
	events.emit_event("x")
	assert_eq(log, ["precise", "replaced", "wildcard", "late"] as Array[String])


func test_controlled_listener_can_retire_later_registration_before_turn() -> void:
	var log: Array[String] = []
	var later := func(_event: DomainEvent) -> void: log.append("later")
	events.subscribe("x", func(_event: DomainEvent) -> void:
		log.append("first")
		events.unsubscribe("x", later)
	)
	events.subscribe("x", later)
	events.emit_event("x")
	assert_eq(log, ["first"] as Array[String])


func test_cache_limit_changes_trim_existing_history() -> void:
	events.emit_event("first")
	events.emit_event("second")
	events.emit_event("third")
	events.max_recent_events = 1
	assert_eq(events.recent_events.size(), 1)
	assert_eq(events.recent_events[0].event_type, "third")
	events.max_recent_events = 0
	events.emit_event("fourth")
	assert_true(events.recent_events.is_empty())


func test_freed_listener_is_retired_before_dispatch() -> void:
	var target := Node.new()
	var listener := Callable(target, "set_name")
	events.subscribe("x", listener)
	assert_eq(events.get_subscription_count(), 1)
	target.free()
	events.emit_event("x")
	assert_eq(events.get_subscription_count(), 0)



func _record_with_tag(event: DomainEvent, tag: String, records: Array[String]) -> void:
	records.append(tag + ":" + event.event_type)


func test_listener_arity_admission_rejects_zero_and_two_accepts_bound_callable() -> void:
	var log: Array[String] = []
	events.subscribe("x", func() -> void: pass)
	assert_push_error("EventBus.subscribe: listener must accept exactly one unbound event argument")
	events.subscribe("x", func(_event: DomainEvent, _other: int) -> void: pass)
	assert_push_error("EventBus.subscribe: listener must accept exactly one unbound event argument")
	assert_eq(events.get_subscription_count(), 0)
	events.subscribe("x", _record_with_tag.bind("bound", log))
	events.subscribe("x", func(event: DomainEvent) -> void: log.append("plain:" + event.event_type))
	events.emit_event("x")
	assert_eq(log, ["bound:x", "plain:x"] as Array[String])
	assert_eq(events.get_subscription_count(), 2)


func test_of_10_publication_query_tracks_only_service_dispatch_and_survives_shutdown() -> void:
	var seen: Array[bool] = []
	events.domain_event_emitted.connect(func(_event: DomainEvent) -> void:
		seen.append(events.is_publishing())
	)
	events.subscribe("publish", func(_event: DomainEvent) -> void:
		assert_true(events.is_publishing())
		events._on_services_shutdown()
		assert_push_error("EventService: cannot shut down during publication")
		assert_true(events.is_publishing())
	)
	events.subscribe(EventService.ANY_EVENT, func(_event: DomainEvent) -> void:
		seen.append(events.is_publishing())
	)
	assert_false(events.is_publishing())
	events.domain_event_emitted.emit(DomainEvent.create("external"))
	events.emit_event("publish")
	assert_eq(seen, [false, true, true] as Array[bool])
	assert_false(events.is_publishing())
	events._on_services_shutdown()
	assert_false(events.is_publishing())
	assert_eq(events.get_subscription_count(), 0)
