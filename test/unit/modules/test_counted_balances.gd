extends GutTest

const LIMIT := 9007199254740991
const Code := CountedBalances.Code

var counts: CountedBalances


func before_each() -> void:
	counts = CountedBalances.new()


func _assert_state(model: CountedBalances, expected: Dictionary) -> void:
	var snapshot := model.to_save_data()
	assert_eq(snapshot, expected)
	for key in snapshot:
		assert_eq(typeof(key), TYPE_STRING)
		assert_eq(typeof(snapshot[key]), TYPE_INT)
	for key in expected:
		assert_eq(model.get_balance(key), expected[key])


func _check_batch(batch: Variant, code: int, index: int, expected: Dictionary) -> Dictionary:
	var before := var_to_bytes(batch)
	var result := counts.apply_deltas(batch)
	assert_eq(result, {"code": code, "index": index})
	assert_eq(typeof(result.code), TYPE_INT)
	assert_eq(typeof(result.index), TYPE_INT)
	assert_eq(var_to_bytes(batch), before, "batch and entries must remain unchanged")
	_assert_state(counts, expected)
	if typeof(batch) == TYPE_ARRAY:
		for entry in batch:
			if typeof(entry) == TYPE_ARRAY and entry.size() == 2:
				var key: Variant = entry[0]
				var value: int = expected.get(key, 0) if typeof(key) == TYPE_STRING else 0
				assert_eq(counts.get_balance(key), value)
	return result


func _check_load(data: Variant, valid: bool, expected: Dictionary) -> void:
	# A byte snapshot distinguishes integer and float inputs and preserves NaN.
	var before := var_to_bytes(data)
	var previous := counts.to_save_data()
	assert_eq(CountedBalances.validate_save_data(data).is_empty(), valid)
	assert_eq(var_to_bytes(data), before, "validation must preserve input")
	_assert_state(counts, previous)
	assert_eq(counts.from_save_data(data), valid)
	assert_eq(var_to_bytes(data), before, "load must preserve input")
	_assert_state(counts, expected)
	for key in previous:
		assert_eq(counts.get_balance(key), expected.get(key, 0))
	if typeof(data) == TYPE_DICTIONARY:
		for key in data:
			var value: int = expected.get(key, 0) if typeof(key) == TYPE_STRING else 0
			assert_eq(counts.get_balance(key), value)


func test_cb_01_empty_and_ordered_batch_are_instance_local() -> void:
	var other := CountedBalances.new()
	assert_eq(counts.get_balance("missing"), 0)
	_assert_state(counts, {})
	_check_batch([], Code.OK, -1, {})
	_check_batch([["a", 5], ["b", 2], ["a", -3]], Code.OK, -1, {"a": 2, "b": 2})
	_assert_state(other, {})


func test_cb_02_order_matters_and_zero_removes_the_key() -> void:
	_check_load({"a": 3}, true, {"a": 3})
	_check_batch([["a", 2], ["a", -5]], Code.OK, -1, {})
	_check_load({"a": 3}, true, {"a": 3})
	_check_batch([["a", -5], ["a", 2]], Code.INSUFFICIENT_BALANCE, 0, {"a": 3})


func test_cb_03_failure_rolls_back_other_keys_and_allows_retry() -> void:
	_check_load({"a": 7, "b": 1}, true, {"a": 7, "b": 1})
	_check_batch([["a", -3], ["b", -2], ["a", 1]], Code.INSUFFICIENT_BALANCE, 1, {"a": 7, "b": 1})
	_check_batch([["a", -3], ["b", 2]], Code.OK, -1, {"a": 4, "b": 3})


func test_cb_04_intermediate_overflow_rejects_even_if_later_cancelled() -> void:
	_check_load({"a": LIMIT - 1}, true, {"a": LIMIT - 1})
	_check_batch([["a", 1]], Code.OK, -1, {"a": LIMIT})
	_check_batch([["b", 1], ["a", 1], ["a", -1]], Code.BALANCE_OVERFLOW, 1, {"a": LIMIT})


func test_cb_05_full_int64_deltas_do_not_wrap() -> void:
	_check_load({"a": LIMIT}, true, {"a": LIMIT})
	_check_batch([["a", 9223372036854775807]], Code.BALANCE_OVERFLOW, 0, {"a": LIMIT})
	_check_batch([["a", -9223372036854775807 - 1]], Code.INSUFFICIENT_BALANCE, 0, {"a": LIMIT})
	_check_batch([["a", -LIMIT]], Code.OK, -1, {})


func test_cb_06_first_invalid_entry_rejects_the_whole_batch() -> void:
	_check_load({"a": 2}, true, {"a": 2})
	for batch in [null, {}]:
		_check_batch(batch, Code.INVALID_BATCH, -1, {"a": 2})
	for entry in [null, [], ["b"], ["b", 1, 2], {"b": 1}]:
		_check_batch([["a", -1], entry], Code.INVALID_ENTRY, 1, {"a": 2})
	for key in ["", 1, &"a", null]:
		_check_batch([["a", -1], [key, 1]], Code.INVALID_KEY, 1, {"a": 2})
	for delta in [0, 1.0, 1.5, true, "1", null]:
		_check_batch([["a", -1], ["b", delta]], Code.INVALID_DELTA, 1, {"a": 2})
	_check_batch([["a", 1], ["", 0], null], Code.INVALID_KEY, 1, {"a": 2})


func test_cb_06_stable_code_values() -> void:
	assert_eq(Code.OK, 0)
	assert_eq(Code.INVALID_BATCH, 1)
	assert_eq(Code.INVALID_ENTRY, 2)
	assert_eq(Code.INVALID_KEY, 3)
	assert_eq(Code.INVALID_DELTA, 4)
	assert_eq(Code.INSUFFICIENT_BALANCE, 5)
	assert_eq(Code.BALANCE_OVERFLOW, 6)


func test_cb_07_exact_string_keys() -> void:
	_check_load({"a": 1}, true, {"a": 1})
	var expected := {"a": 1, "A": 1, " a ": 2, " ": 1}
	_check_batch([["A", 1], [" a ", 2], [" ", 1]], Code.OK, -1, expected)
	for invalid in ["missing", &"a", "", 1, null]:
		assert_eq(counts.get_balance(invalid), 0)
	_assert_state(counts, expected)


func test_cb_08_replace_json_round_trip_and_clear() -> void:
	_check_load({"old": 7}, true, {"old": 7})
	_check_load({"a": 1, "b": LIMIT}, true, {"a": 1, "b": LIMIT})
	var original := counts
	var parsed: Variant = JSON.parse_string(JSON.stringify(original.to_save_data()))
	assert_eq(typeof(parsed["b"]), TYPE_FLOAT)
	counts = CountedBalances.new()
	_check_load(parsed, true, {"a": 1, "b": LIMIT})
	_check_load({}, true, {})
	_assert_state(original, {"a": 1, "b": LIMIT})


func test_cb_09_invalid_saves_never_partially_replace_balances() -> void:
	_check_load({"old": 7}, true, {"old": 7})
	for data in [null, []]:
		_check_load(data, false, {"old": 7})
	for key in ["", 1, &"a", null]:
		_check_load({"valid": 5, key: 1}, false, {"old": 7})
	for value in [0, -1, LIMIT + 1, 1.25, true, "1", null, INF, NAN]:
		_check_load({"valid": 5, "a": value}, false, {"old": 7})
	_check_load({"a": 3.0}, true, {"a": 3})


func test_cb_10_inputs_outputs_and_failure_results_are_independent() -> void:
	var data := {"a": 3}
	_check_load(data, true, {"a": 3})
	data["a"] = -1
	_assert_state(counts, {"a": 3})
	var snapshot := counts.to_save_data()
	snapshot["a"] = 9
	_assert_state(counts, {"a": 3})
	var entry := ["a", 2]
	var success := _check_batch([entry], Code.OK, -1, {"a": 5})
	entry[1] = 100
	assert_eq(snapshot, {"a": 9})
	_assert_state(counts, {"a": 5})
	var failed := _check_batch([["a", -6]], Code.INSUFFICIENT_BALANCE, 0, {"a": 5})
	assert_eq(success, {"code": Code.OK, "index": -1})
	failed["code"] = Code.OK
	failed["index"] = -1
	_assert_state(counts, {"a": 5})
	_check_batch([["a", -6]], Code.INSUFFICIENT_BALANCE, 0, {"a": 5})
	assert_eq(failed, {"code": Code.OK, "index": -1})
	_assert_state(CountedBalances.new(), {})
