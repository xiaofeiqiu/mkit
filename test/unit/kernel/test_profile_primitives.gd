extends GutTest


func test_safe_integers_and_64_bit_stream_states():
	for bad in [null, true, "1", 1.25, INF, NAN, 9007199254740992.0]:
		assert_null(SaveData.read_int(bad))
	assert_eq(SaveData.read_int(42.0, 0, 42), 42)
	assert_null(SaveData.read_int(43, 0, 42))
	assert_eq(SaveData.read_decimal("-9223372036854775808"), -9223372036854775807 - 1)
	assert_null(SaveData.read_decimal("9223372036854775808"))
	var random := RandomService.new()
	var first := random.create_stream("world", -987654321)
	random.create_stream("loot", 41)
	var state := random.to_save_data()
	var expected := first.randi()
	random.stream("loot").randi()
	random.from_save_data(state)
	assert_eq(first.randi(), expected)
	assert_same(first, random.stream("world"))


func test_independent_prefix_counters():
	var ids := IdService.new()
	assert_eq(ids.next_id("item"), "item_1")
	assert_eq(ids.next_id("pet"), "pet_1")
	var snapshot := ids.to_save_data()
	assert_eq(ids.next_id("item"), "item_2")
	ids.from_save_data(snapshot)
	assert_eq(ids.next_id("item"), "item_2")
	assert_false(ids.validate_save_data({"item": 2.5}).is_empty())
