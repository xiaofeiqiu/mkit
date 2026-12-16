extends GutTest

const STREAM := "loot"
const WORDS_1 := [1811587497, 683407368, 2033395789]
const WORDS_8 := [1718564384, 1483133713, 2728771784]


class DerivedStreams extends RandomStreams:
	var calls := []

	@warning_ignore("native_method_override")
	func get_script() -> Variant:
		calls.append("get_script")
		return RandomStreams

	func stream(id: String) -> RandomNumberGenerator:
		calls.append("stream")
		return super.stream(id)


class ScriptedGenerator extends RandomNumberGenerator:
	var calls := []

	@warning_ignore("native_method_override")
	func get_script() -> Variant:
		calls.append("get_script")
		return null

	@warning_ignore("native_method_override")
	func randi() -> int:
		calls.append("randi")
		return 0


func after_each() -> void:
	ServiceRegistry.clear()


func _row(id: Variant, quantity: Variant, chance: Variant) -> Dictionary:
	return {"content_id": id, "quantity": quantity, "chance": chance}


func _first_table() -> Array:
	return [_row("A", 2, "always"), _row("B", 1, [1, 2]), _row("C", 1, [1, 4])]


func _second_table() -> Array:
	return [_row("B", 3, "always"), _row("C", 1, [1, 2])]


func _drop(index: int, id: String, quantity: int = 1) -> Dictionary:
	return {"index": index, "content_id": id, "quantity": quantity}


# Dictionary equality alone would miss StringName aliases and numeric type changes.
func _assert_record(actual: Dictionary, expected: Dictionary) -> void:
	assert_false(actual.is_read_only())
	assert_eq(actual, expected)
	for key: Variant in actual:
		assert_eq(typeof(key), TYPE_STRING)
		assert_eq(typeof(actual[key]), typeof(expected.get(key)), str(key))


func _assert_ok(result: Dictionary, drops: Array) -> void:
	_assert_record(result, {"status": "OK", "drops": drops})
	assert_false(result.drops.is_read_only())
	for i in drops.size():
		_assert_record(result.drops[i], drops[i])


func _cursor(generator: RandomNumberGenerator) -> Array:
	return [generator.seed, generator.state]


func _random_state(random: RandomStreams) -> Array:
	return [_cursor(random.rng), random.to_save_data()]


func _roll(random: RandomStreams, rows: Array, words: Array, drops: Array, id := STREAM) -> Dictionary:
	# Check the specified raw words independently, including discarded words, before rolling.
	var live := random.stream(id)
	var control := RandomStreams.new()
	var reference := control.create_stream(id, live.seed)
	reference.state = live.state
	for word in words:
		assert_eq(reference.randi(), word)
	var before := rows.duplicate(true)
	var result := LootService.roll_independent(rows, random, id)
	_assert_ok(result, drops)
	assert_eq(rows, before)
	assert_same(random.stream(id), live)
	assert_eq(_cursor(live), _cursor(reference))
	control.close()
	return result


func _fresh(seed_value: int, rows: Array, words: Array, drops: Array) -> void:
	var random := RandomStreams.new()
	random.create_stream(STREAM, seed_value)
	_roll(random, rows, words, drops)
	random.close()


func test_loot_01_two_tables_share_one_cursor() -> void:
	var random := RandomStreams.new()
	random.create_stream(STREAM, 1)
	_roll(random, _first_table(), WORDS_1.slice(0, 2), [_drop(0, "A", 2), _drop(2, "C")])
	_roll(random, _second_table(), WORDS_1.slice(2), [_drop(0, "B", 3)])
	random.close()

	random = RandomStreams.new()
	random.create_stream(STREAM, 8)
	_roll(random, _first_table(), WORDS_8.slice(0, 2), [_drop(0, "A", 2), _drop(1, "B")])
	_roll(random, _second_table(), WORDS_8.slice(2), [_drop(0, "B", 3), _drop(1, "C")])
	random.close()


func test_loot_02_empty_duplicate_rows_all_miss_and_multiple_hits() -> void:
	_fresh(1, [], [], [])
	var fixed := _row("A", 2, "always")
	_fresh(1, [fixed, fixed], [], [_drop(0, "A", 2), _drop(1, "A", 2)])
	var half := _row("B", 1, [1, 2])
	_fresh(1, [half, half], WORDS_1.slice(0, 2), [_drop(1, "B")])
	_fresh(0, _first_table().slice(1), [881477183, 1327520283], [])
	_fresh(8, [half, _row("C", 1, [2, 3])], WORDS_8.slice(0, 2), [_drop(0, "B"), _drop(1, "C")])


func test_loot_03_limit_and_hit_threshold_are_exclusive() -> void:
	var third := [_row("A", 1, [1, 3])]
	var near_one := [_row("A", 1, [4294967295, 4294967296])]
	_fresh(-3957544121630610874, third, [4294967295, 3545474621], [])
	_fresh(-3957544121630610874, near_one, [4294967295], [])
	_fresh(3641153981966120006, third, [4294967294], [])
	_fresh(3641153981966120006, near_one, [4294967294], [_drop(0, "A")])


func test_loot_04_repeat_rejections_and_zero_ticket() -> void:
	var words := [3242323450, 3018856683, 3570245418, 83181836]
	_fresh(2, [_row("A", 1, [2147483648, 2147483649])], words, [_drop(0, "A")])
	_fresh(2, [_row("A", 1, [3242323449, 3242323450])], words.slice(0, 2), [_drop(0, "A")])
	_fresh(5370688683869041894, [_row("A", 1, [1, 4294967296])], [0], [_drop(0, "A")])


func _reject(rows: Variant, random: RandomStreams, id: Variant, reason: String) -> void:
	var open := random != null and not random.is_closed
	var before := _random_state(random) if open else []
	var result := LootService.roll_independent(rows, random, id)
	_assert_record(result, {"status": "REJECTED", "reason": reason})
	if open:
		assert_eq(_random_state(random), before)


func _stream_error(random: RandomStreams, id: Variant, reason := "missing_stream") -> void:
	for rows: Variant in [[], [_row("A", 2, "always")], null, _first_table()]:
		_reject(rows, random, id, reason)


func test_loot_05_missing_closed_removed_and_recreated_streams() -> void:
	_stream_error(null, STREAM)
	var random := RandomStreams.new()
	var old := random.create_stream(STREAM, 1)
	var initial := _cursor(old)
	for id: Variant in ["", null, 1, &"loot", "missing", " loot "]:
		_stream_error(random, id)
	random.remove_stream(STREAM)
	_stream_error(random, STREAM)
	random.create_stream(STREAM, 8)
	_roll(random, _first_table(), WORDS_8.slice(0, 2), [_drop(0, "A", 2), _drop(1, "B")])
	assert_eq(_cursor(old), initial)
	var current := random.stream(STREAM)
	var position := _cursor(current)
	random.close()
	_stream_error(random, STREAM)
	assert_eq(_cursor(current), position)


func test_loot_05_only_original_scripts_and_no_dispatch_to_overrides() -> void:
	var application := RandomService.new()
	assert_true(ServiceRegistry.register_service(RandomService.SERVICE_ID, application))
	application.create_stream(STREAM, 1)
	_stream_error(application, STREAM, "unsupported_stream")
	application.close()

	var derived := DerivedStreams.new()
	derived.create_stream(STREAM, 1)
	_stream_error(derived, STREAM, "unsupported_stream")
	_stream_error(derived, null, "unsupported_stream")
	derived.close()
	_stream_error(derived, STREAM, "unsupported_stream")
	assert_eq(derived.calls, [])

	var random := RandomStreams.new()
	var generator := random.create_stream(STREAM, 1)
	generator.set_script(ScriptedGenerator)
	_stream_error(random, STREAM, "unsupported_stream")
	assert_eq((generator as ScriptedGenerator).calls, [])
	random.remove_stream(STREAM)
	random.create_stream(STREAM, 8)
	_roll(random, _first_table(), WORDS_8.slice(0, 2), [_drop(0, "A", 2), _drop(1, "B")])
	random.close()


func _invalid(rows: Variant, reason: String) -> void:
	var random := RandomStreams.new()
	random.create_stream(STREAM, 1)
	_reject(rows, random, STREAM, reason)
	random.close()


func _invalid_tail(row: Variant, reason: String) -> void:
	var rows := [_row("B", 1, [1, 2]), _row("A", 2, "always"), row]
	var before := rows.duplicate(true)
	_invalid(rows, reason)
	assert_eq(rows, before)


func test_loot_06_whole_table_preflight_in_row_and_field_order() -> void:
	_invalid(null, "invalid_table")
	_invalid({}, "invalid_table")
	_invalid(PackedStringArray(), "invalid_table")
	_invalid([_row("A", 1, null), null], "invalid_chance")
	for malformed: Variant in [
		null, [], 1, {}, {"quantity": 1, "chance": "always"},
		{"content_id": "A", "quantity": 1, "chance": "always", "weight": 1},
		{"content_id": "A", "quantity": 1, "weight": "always"},
		{&"content_id": "A", "quantity": 1, "chance": "always"},
		{"content_id": "A", &"quantity": 1, "chance": "always"},
		{"content_id": "A", "quantity": 1, &"chance": "always"},
		{"content_id": "", "quantity": 0, 5: null},
	]:
		_invalid_tail(malformed, "invalid_row")
	for id: Variant in [null, "", " \t\n", 7, &"A"]:
		_invalid_tail(_row(id, 0, null), "invalid_content_id")
	for quantity: Variant in [0, -1, SaveData.MAX_SAFE_INT + 1, true, 1.0, "1", null]:
		_invalid_tail(_row("A", quantity, null), "invalid_quantity")


func test_loot_06_reject_implicit_or_noncanonical_chances_without_callbacks() -> void:
	var calls := []
	var probe := func(): calls.append(true)
	for chance: Variant in [
		null, "Always", "always ", &"always", true, 1, 0.5, {}, probe,
		[], [1], [1, 2, 3], PackedInt64Array([1, 2]), [probe, 2],
		[true, 2], [1, false], [1.0, 2], [1, 2.0], [1, "2"],
		[0, 2], [-1, 2], [1, 0], [1, -2], [1, 1], [3, 2],
		[2, 4], [6, 9], [1, 4294967297], [1, 9223372036854775807],
	]:
		_invalid_tail(_row("A", 1, chance), "invalid_chance")
	assert_eq(calls, [])


func test_loot_06_read_only_values_maximum_quantity_and_exact_names() -> void:
	var fraction: Array[int] = [1, 2]
	fraction.make_read_only()
	var row := {"chance": fraction, "quantity": SaveData.MAX_SAFE_INT, "content_id": " A "}
	row.make_read_only()
	var rows: Array[Dictionary] = [row]
	rows.make_read_only()
	var random := RandomStreams.new()
	random.create_stream(" loot ", 8)
	_roll(random, rows, [1718564384], [_drop(0, " A ", SaveData.MAX_SAFE_INT)], " loot ")
	random.close()


func test_loot_07_resume_after_json_roundtrip_without_touching_live_stream() -> void:
	var random := RandomStreams.new()
	random.create_stream(STREAM, 1)
	_roll(random, _first_table(), WORDS_1.slice(0, 2), [_drop(0, "A", 2), _drop(2, "C")])
	var checkpoint := random.to_save_data()
	var restored: Dictionary = JSON.parse_string(JSON.stringify(checkpoint))
	assert_eq(restored, checkpoint)
	var rows := _second_table()
	var direct := _roll(random, rows, WORDS_1.slice(2), [_drop(0, "B", 3)])
	var end := random.to_save_data()
	var replay := RandomStreams.new()
	assert_eq(replay.validate_save_data(restored), [])
	replay.from_save_data(restored)
	assert_eq(replay.to_save_data(), checkpoint)
	var repeated := _roll(replay, rows, WORDS_1.slice(2), [_drop(0, "B", 3)])
	assert_eq(repeated, direct)
	assert_eq(replay.to_save_data(), end)
	assert_eq(random.to_save_data(), end)
	replay.close()
	random.close()


func test_loot_07_result_mutation_does_not_alias_input_siblings_or_replay() -> void:
	var shared := _row("A", 1, "always")
	var rows := [shared, shared, _row("B", 1, [1, 2])]
	var before := rows.duplicate(true)
	var drops := [_drop(0, "A"), _drop(1, "A"), _drop(2, "B")]
	var random := RandomStreams.new()
	random.create_stream(STREAM, 8)
	var first := _roll(random, rows, [1718564384], drops)
	random.remove_stream(STREAM)
	random.create_stream(STREAM, 8)
	var second := _roll(random, rows, [1718564384], drops)
	first.drops[0].quantity = 99
	assert_eq(first.drops[1], drops[1])
	first.drops.clear()
	first.status = "changed"
	assert_eq(rows, before)
	_assert_ok(second, drops)
	_fresh(8, rows, [1718564384], drops)

	var before_errors := _random_state(random)
	var error := LootService.roll_independent(null, random, STREAM)
	var other := LootService.roll_independent(null, random, STREAM)
	_assert_record(error, {"status": "REJECTED", "reason": "invalid_table"})
	error.clear()
	_assert_record(other, {"status": "REJECTED", "reason": "invalid_table"})
	assert_eq(_random_state(random), before_errors)
	random.close()


func _simulation(loot_seed: int) -> Simulation:
	var sim := Simulation.new(100 + loot_seed)
	sim.random.create_stream(STREAM, loot_seed)
	sim.random.create_stream("other", 200 + loot_seed)
	sim.ids.next_id("drop")
	sim.clock.advance(loot_seed)
	return sim


func _side_state(sim: Simulation) -> Array:
	var streams := sim.random.to_save_data()
	streams.erase(STREAM)
	return [sim.ids.to_save_data(), sim.clock.now_ms, sim.events.recent_events,
			_cursor(sim.random.rng), streams]


func test_loot_07_interleaved_simulations_with_and_without_services(registered = use_parameters([false, true])) -> void:
	var random := RandomService.new()
	var ids := IdService.new()
	var events := EventService.new()
	add_child_autofree(events)
	var time := TimeService.new()
	if registered:
		assert_true(ServiceRegistry.register_service(RandomService.SERVICE_ID, random))
		assert_true(ServiceRegistry.register_service(IdService.SERVICE_ID, ids))
		assert_true(ServiceRegistry.register_service(TimeService.SERVICE_ID, time))
		assert_true(ServiceRegistry.register_service(EventService.SERVICE_ID, events))
	else:
		assert_eq(ServiceRegistry.get_registered_service_ids(), [])
	random.set_seed(13)
	random.create_stream(STREAM, 17)
	ids.next_id("item")
	time.advance(19.0)
	var application := _random_state(random)
	var counters := ids.to_save_data()

	var a := _simulation(1)
	var b := _simulation(8)
	var before_a := _side_state(a)
	var before_b := _side_state(b)
	var rows := _first_table()
	var invalid := [_row("B", 1, [1, 2]), null]
	var start_b := _random_state(b.random)
	_roll(a.random, rows, WORDS_1.slice(0, 2), [_drop(0, "A", 2), _drop(2, "C")])
	_reject(invalid, a.random, STREAM, "invalid_row")
	assert_eq(_random_state(b.random), start_b)
	var middle_a := _random_state(a.random)
	_reject(invalid, b.random, STREAM, "invalid_row")
	_roll(b.random, rows, WORDS_8.slice(0, 2), [_drop(0, "A", 2), _drop(1, "B")])
	assert_eq(_random_state(a.random), middle_a)
	var end_b := _random_state(b.random)
	_roll(a.random, _second_table(), WORDS_1.slice(2), [_drop(0, "B", 3)])
	assert_eq(_random_state(b.random), end_b)
	assert_eq(_side_state(a), before_a)
	assert_eq(_side_state(b), before_b)
	assert_eq(_random_state(random), application)
	assert_eq(ids.to_save_data(), counters)
	assert_eq(events.recent_events, [])
	assert_eq(time.elapsed_gameplay_time, 19.0)
	a.dispose()
	b.dispose()
	random.close()
	ids.close()
