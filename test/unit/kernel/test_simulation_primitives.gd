extends GutTest


func test_seed_getter_tracks_the_actual_generator_and_rejects_assignment() -> void:
	var random := RandomStreams.new(-17)
	assert_eq(random.seed_value, -17)
	var borrowed := random.rng
	random.set_seed(42)
	assert_same(random.rng, borrowed)
	assert_eq(random.seed_value, 42)
	assert_eq(borrowed.seed, 42)
	borrowed.seed = -123
	assert_eq(random.seed_value, -123)
	var expected := RandomStreams.new(-123)
	assert_eq(random.randf(), expected.randf())
	var previous_state: int = borrowed.state
	random.seed_value = 99
	assert_push_error("RandomStreams.seed_value is read-only")
	random.rng = RandomNumberGenerator.new()
	assert_push_error("RandomStreams.rng is read-only")
	random.is_closed = true
	assert_push_error("RandomStreams.is_closed is read-only")
	assert_false(random.is_closed)
	assert_same(random.rng, borrowed)
	assert_eq(random.seed_value, -123)
	assert_eq(borrowed.state, previous_state)
	random.close()
	random.is_closed = false
	assert_push_error("RandomStreams.is_closed is read-only")
	assert_true(random.is_closed)
	expected.close()


func test_application_randomization_reports_the_actual_seed() -> void:
	var app := RandomService.new()
	assert_eq(app.seed_value, app.rng.seed)
	app.set_seed(37)
	assert_eq(app.seed_value, 37)
	var actual: int = app.randomize_seed()
	assert_eq(actual, app.rng.seed)
	assert_eq(app.seed_value, actual)
	# Randomization is permitted for the application owner, not simulation code.
	app.rng.randomize()
	assert_eq(app.seed_value, app.rng.seed)
	app.close()


func test_seeded_default_and_named_streams_are_independent() -> void:
	var a := RandomStreams.new(-17)
	var b := RandomStreams.new(-17)
	var app := RandomService.new()
	app.set_seed(99)
	var app_stream := app.create_stream("loot", 12)
	var app_state := app_stream.state
	assert_eq(a.randf(), b.randf())
	var a_stream := a.create_stream("loot", 9223372036854775807)
	var b_stream := b.create_stream("loot", 9223372036854775807)
	a.create_stream("other", 41).randi()
	assert_eq(a_stream.randi(), b_stream.randi())
	assert_same(a.create_stream("loot", 42), a_stream)
	assert_eq(a_stream.randi(), b_stream.randi())
	var snapshot := a.to_save_data()
	var expected := a_stream.randi()
	a.from_save_data(snapshot)
	assert_eq(a_stream.randi(), expected)
	a.close()
	assert_false(b.is_closed)
	assert_false(app.is_closed)
	assert_eq(app_stream.state, app_state)
	b.close()
	app.close()


func test_repeated_independent_owners_do_not_consume_application_state() -> void:
	var app_random := RandomService.new()
	app_random.set_seed(71)
	var app_ids := IdService.new()
	_prime_persistent_owner(app_random, app_ids)
	var app_before := _owner_state(app_random, app_ids)

	# Restore a separate sandbox from the application's value snapshots.
	var sandbox := RandomStreams.new(71)
	var sandbox_ids := IdSequence.new()
	assert_true(sandbox.validate_save_data(app_random.to_save_data()).is_empty())
	assert_true(sandbox_ids.validate_save_data(app_ids.to_save_data()).is_empty())
	sandbox.from_save_data(app_random.to_save_data())
	sandbox_ids.from_save_data(app_ids.to_save_data())
	sandbox.rng.state = app_random.rng.state
	assert_ne(sandbox.stream("loot").get_instance_id(), app_random.stream("loot").get_instance_id())
	assert_ne(sandbox.rng.get_instance_id(), app_random.rng.get_instance_id())
	# Advance sandbox independently so it has nonzero counters and different positions.
	sandbox.randf()
	sandbox.stream("loot").randi()
	sandbox_ids.next_id("item")
	var sandbox_before := _owner_state(sandbox, sandbox_ids)

	# Use the engine's explicitly seeded generators as the sequence oracle.
	var ref_default := RandomNumberGenerator.new()
	ref_default.seed = 25
	var ref_loot := RandomNumberGenerator.new()
	ref_loot.seed = 9223372036854775807
	var ref_encounter := RandomNumberGenerator.new()
	ref_encounter.seed = -9223372036854775807 - 1
	var expected_default: float = ref_default.randf()
	var expected_loot: Array[int] = [ref_loot.randi(), ref_loot.randi(), ref_loot.randi()]
	var expected_encounter: Array[int] = [ref_encounter.randi(), ref_encounter.randi(), ref_encounter.randi()]

	for index in range(1000):
		var a := RandomStreams.new(25)
		var b := RandomStreams.new(25)
		var a_ids := IdSequence.new()
		var b_ids := IdSequence.new()
		var a_loot := a.create_stream("loot", 9223372036854775807)
		var a_encounter := a.create_stream("encounter", -9223372036854775807 - 1)
		# Different creation and consumption orders must not couple the streams.
		var b_encounter := b.create_stream("encounter", -9223372036854775807 - 1)
		var b_loot := b.create_stream("loot", 9223372036854775807)
		assert_eq(a.randf(), expected_default, "default A at %d" % index)
		assert_eq(b.randf(), expected_default, "default B at %d" % index)
		assert_eq(a_ids.next_id("actor"), "actor_1")
		assert_eq(b_ids.next_id("actor"), "actor_1")
		assert_eq(a_loot.randi(), expected_loot[0])
		assert_eq(b_encounter.randi(), expected_encounter[0])
		assert_eq(a_encounter.randi(), expected_encounter[0])
		assert_eq(b_loot.randi(), expected_loot[0])
		var saved := a.to_save_data()
		var saved_ids := a_ids.to_save_data()
		assert_true(a.validate_save_data(saved).is_empty())
		assert_eq(a_loot.randi(), expected_loot[1])
		assert_eq(a_encounter.randi(), expected_encounter[1])
		assert_eq(a_ids.next_id("actor"), "actor_2")
		a.from_save_data(saved)
		a_ids.from_save_data(saved_ids)
		assert_same(a.create_stream("loot", 99), a_loot)
		assert_eq(a_loot.randi(), expected_loot[1])
		assert_eq(a_encounter.randi(), expected_encounter[1])
		assert_eq(a_ids.next_id("actor"), "actor_2")
		var b_before := _owner_state(b, b_ids)
		a.close()
		a_ids.close()
		assert_eq(_owner_state(b, b_ids), b_before, "closing A must not change B at %d" % index)
		assert_eq(b_encounter.randi(), expected_encounter[1])
		assert_eq(b_loot.randi(), expected_loot[1])
		assert_eq(b_loot.randi(), expected_loot[2])
		assert_eq(b_encounter.randi(), expected_encounter[2])
		assert_eq(b_ids.next_id("actor"), "actor_2")
		b.close()
		b_ids.close()

	assert_eq(_owner_state(app_random, app_ids), app_before)
	assert_eq(_owner_state(sandbox, sandbox_ids), sandbox_before)
	sandbox.close()
	sandbox_ids.close()
	app_random.close()
	app_ids.close()


func test_random_close_releases_owned_references_and_rejects_every_entry() -> void:
	var random := RandomStreams.new(7)
	var default_ref := weakref(random.rng) as WeakRef
	var stream_ref := weakref(random.create_stream("run", 11)) as WeakRef
	random.close()
	random.close()
	assert_true(random.is_closed)
	assert_null(default_ref.get_ref())
	assert_null(stream_ref.get_ref())
	assert_null(random.rng)
	assert_push_error("RandomStreams: container is closed")
	assert_eq(random.seed_value, 0)
	assert_push_error("RandomStreams: container is closed")
	assert_true(is_nan(random.randf()))
	assert_push_error("RandomStreams: container is closed")
	assert_true(is_nan(random.randf_range(0.0, 1.0)))
	assert_push_error("RandomStreams: container is closed")
	assert_eq(random.randi_range(1, 3), 0)
	assert_push_error("RandomStreams: container is closed")
	assert_false(random.chance(1.0))
	assert_push_error("RandomStreams: container is closed")
	assert_null(random.weighted_pick([{"weight": 1}]))
	assert_push_error("RandomStreams: container is closed")
	random.set_seed(17)
	assert_push_error("RandomStreams: container is closed")
	assert_null(random.create_stream("run", 17))
	assert_push_error("RandomStreams: container is closed")
	assert_null(random.stream("run"))
	assert_push_error("RandomStreams: container is closed")
	random.remove_stream("run")
	assert_push_error("RandomStreams: container is closed")
	assert_true(random.to_save_data().is_empty())
	assert_push_error("RandomStreams: container is closed")
	assert_false(random.validate_save_data({}).is_empty())
	assert_push_error("RandomStreams: container is closed")
	random.from_save_data({"run": {"seed": "17", "state": "17"}})
	assert_push_error("RandomStreams: container is closed")
	assert_true(random.is_closed)


func test_borrowed_rng_after_close_is_isolated_not_revoked() -> void:
	var old := RandomStreams.new(9)
	var old_ids := IdSequence.new()
	_prime_persistent_owner(old, old_ids)
	var borrowed_default := old.rng
	var borrowed_named := old.stream("loot")
	var old_state := _owner_state(old, old_ids)

	var live := RandomStreams.new(9)
	var live_ids := IdSequence.new()
	_prime_persistent_owner(live, live_ids)
	var live_before := _owner_state(live, live_ids)
	assert_eq(live_before, old_state)

	var app := RandomService.new()
	app.set_seed(9)
	var app_ids := IdService.new()
	_prime_persistent_owner(app, app_ids)
	var app_before := _owner_state(app, app_ids)

	var sandbox := RandomStreams.new(9)
	var sandbox_ids := IdSequence.new()
	sandbox.from_save_data(app.to_save_data())
	sandbox_ids.from_save_data(app_ids.to_save_data())
	sandbox.rng.state = app.rng.state
	sandbox.stream("loot").randi()
	sandbox_ids.next_id("item")
	var sandbox_before := _owner_state(sandbox, sandbox_ids)

	# The old borrowed RNGs still generate their own sequence, but the owner is closed.
	var default_oracle := RandomNumberGenerator.new()
	default_oracle.seed = borrowed_default.seed
	default_oracle.state = borrowed_default.state
	var named_oracle := RandomNumberGenerator.new()
	named_oracle.seed = borrowed_named.seed
	named_oracle.state = borrowed_named.state
	old.close()
	old_ids.close()
	var fresh := RandomStreams.new(9)
	var fresh_ids := IdSequence.new()
	_prime_persistent_owner(fresh, fresh_ids)
	var fresh_before := _owner_state(fresh, fresh_ids)
	assert_eq(fresh_before, old_state)
	for index in range(8):
		assert_eq(borrowed_default.randi(), default_oracle.randi(), "default borrow %d" % index)
		assert_eq(borrowed_named.randi(), named_oracle.randi(), "named borrow %d" % index)
	assert_true(old.is_closed)
	assert_true(old_ids.is_closed)
	assert_null(old.rng)
	assert_push_error("RandomStreams: container is closed")
	assert_null(old.stream("loot"))
	assert_push_error("RandomStreams: container is closed")
	old.from_save_data(live.to_save_data())
	assert_push_error("RandomStreams: container is closed")
	old_ids.from_save_data(live_ids.to_save_data())
	assert_push_error("IdSequence: container is closed")
	assert_true(old.is_closed)
	assert_true(old_ids.is_closed)
	assert_eq(_owner_state(live, live_ids), live_before)
	assert_eq(_owner_state(fresh, fresh_ids), fresh_before)
	assert_eq(_owner_state(app, app_ids), app_before)
	assert_eq(_owner_state(sandbox, sandbox_ids), sandbox_before)

	var later := RandomStreams.new(9)
	var later_ids := IdSequence.new()
	_prime_persistent_owner(later, later_ids)
	assert_eq(_owner_state(later, later_ids), old_state)
	later.close()
	later_ids.close()
	live.close()
	live_ids.close()
	fresh.close()
	fresh_ids.close()
	app.close()
	app_ids.close()
	sandbox.close()
	sandbox_ids.close()


func test_admit_04_id_availability_is_prefix_local_and_does_not_reserve() -> void:
	var ids := IdSequence.new()
	var counters := {"operation": SaveData.MAX_SAFE_INT - 1, "event": SaveData.MAX_SAFE_INT}
	ids.from_save_data(counters)
	for attempt in 2:
		assert_true(ids._can_allocate("operation"))
		assert_false(ids._can_allocate("event"))
		assert_true(ids._can_allocate(" event "))
		assert_false(ids._can_allocate(" \t "))
		assert_false(ids._can_allocate(""))
		assert_eq(ids.to_save_data(), counters)
	assert_eq(ids.next_id("operation"), "operation_%d" % SaveData.MAX_SAFE_INT)
	assert_false(ids._can_allocate("operation"))
	assert_eq(ids.next_id("operation"), "")
	assert_eq(ids.next_id("event"), "")
	assert_eq(ids.next_id(" \t "), "")
	assert_eq(ids.next_id(" event "), " event _1")
	assert_true(ids._can_allocate(" event "))
	assert_eq(ids.next_id(" event "), " event _2")
	assert_eq(ids.to_save_data(), {"operation": SaveData.MAX_SAFE_INT, "event": SaveData.MAX_SAFE_INT, " event ": 2})
	ids.close()
	assert_false(ids._can_allocate("other"))
	assert_eq(ids.next_id("other"), "")
	assert_push_error("IdSequence: container is closed")


func test_id_sequence_close_and_snapshot_isolation() -> void:
	var a := IdSequence.new()
	var b := IdSequence.new()
	assert_eq(a.next_id("actor"), "actor_1")
	assert_eq(b.next_id("actor"), "actor_1")
	assert_eq(a.next_id("cast"), "cast_1")
	var snapshot := a.to_save_data()
	assert_eq(a.next_id("actor"), "actor_2")
	a.from_save_data(snapshot)
	assert_eq(a.next_id("actor"), "actor_2")
	a.close()
	a.close()
	assert_true(a.is_closed)
	assert_eq(a.next_id("actor"), "")
	assert_push_error("IdSequence: container is closed")
	assert_true(a.to_save_data().is_empty())
	assert_push_error("IdSequence: container is closed")
	assert_false(a.validate_save_data(snapshot).is_empty())
	assert_push_error("IdSequence: container is closed")
	a.from_save_data(snapshot)
	assert_push_error("IdSequence: container is closed")
	assert_true(a.is_closed)
	assert_eq(b.next_id("actor"), "actor_2")
	assert_false(b.is_closed)
	b.close()


func test_application_randomize_rejected_after_close() -> void:
	var random := RandomService.new()
	random.close()
	assert_eq(random.randomize_seed(), 0)
	assert_push_error("RandomStreams: container is closed")


# Prime real owner-local values; never share generator objects between owners.
func _prime_persistent_owner(random: RandomStreams, ids: IdSequence) -> void:
	random.randf()
	random.create_stream("loot", 11).randi()
	random.create_stream("world", 23).randi()
	ids.next_id("item")
	ids.next_id("item")
	ids.next_id("run")


func _owner_state(random: RandomStreams, ids: IdSequence) -> Dictionary:
	return {
		"seed": random.seed_value,
		"default_state": random.rng.state,
		"streams": random.to_save_data(),
		"ids": ids.to_save_data(),
	}
