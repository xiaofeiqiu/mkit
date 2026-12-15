extends GutTest

const FaultFiles := preload("res://test/support/document_fault_files.gd")
const Store := preload("res://addons/mkit/kernel/save/durable_document_store.gd")
const Status := Store.Status
const Code := Store.Code
const Step := Store.Step
const Presence := Store.Presence
const PRESERVE := Store.BackupPolicy.PRESERVE


class ObservedStore extends DurableDocumentStore:
	var files: FaultFiles
	var points: Array[String] = []
	var snapshots: Array[Array] = []

	func _init(path: String, count: int) -> void:
		super(path, count)
		files = FaultFiles.new(path)

	func _make_files() -> _Files:
		return files

	func _on_checkpoint(point: String, index: int) -> void:
		points.append("%s/%d" % [point, index])
		var snapshot := []
		for suffix in ["", ".bak1", ".bak2", ".tmp", ".bak1.tmp", ".bak2.tmp"]:
			var name: String = _path + suffix
			snapshot.append(FileAccess.get_file_as_string(name) if FileAccess.file_exists(name) else null)
		snapshots.append(snapshot)


class ObservedSave extends SaveService:
	var store: ObservedStore

	func _make_document_store() -> DurableDocumentStore:
		return store


class LegacyProvider extends Saveable:
	var revision := 0

	func to_save_data() -> Dictionary:
		return {"revision": revision, "location": Vector2(2, 5), "ids": PackedInt32Array([1, 2])}

	func from_save_data(data: Dictionary) -> void:
		revision = int(data.revision)


class PayloadProvider extends Saveable:
	var payload := {}

	func to_save_data() -> Dictionary:
		return payload

	func from_save_data(data: Dictionary) -> void:
		payload = data


class HeadlessRun extends RunDirector:
	# Exercise the real start and scope paths without loading a room scene.
	func enter_next_room() -> void:
		pass


class AlteredStore extends ObservedStore:
	var change_temp := false
	var original_number: String
	var number: String

	func _on_checkpoint(point: String, index: int) -> void:
		super(point, index)
		if point == "K1":
			# Change only the number, keeping all other fields (including any timestamp).
			var temp := _path + ".tmp"
			var changed := FileAccess.get_file_as_string(temp).replace(original_number, number)
			if change_temp:
				files._put(temp, changed)
			else:
				files.replacement_text = changed


var _id: String
var _dir: String
var _path: String


func before_each() -> void:
	_id = str(Time.get_ticks_usec())
	_dir = "user://dd_" + _id
	assert_eq(DirAccess.make_dir_absolute(_dir), OK)
	_path = _dir.path_join("document")


func after_each() -> void:
	_clear_files()
	assert_eq(DirAccess.remove_absolute(_dir), OK)


func _clear_files() -> void:
	for name in DirAccess.get_files_at(_dir):
		assert_eq(DirAccess.remove_absolute(_dir.path_join(name)), OK)


func _put(suffix: String, text: String) -> void:
	var file := FileAccess.open(_path + suffix, FileAccess.WRITE)
	assert_not_null(file)
	assert_true(file.store_string(text))
	file.close()


func _text(suffix: String = "") -> Variant:
	return FileAccess.get_file_as_string(_path + suffix) if FileAccess.file_exists(_path + suffix) else null


func _raw(revision: int) -> String:
	return ' { "revision" : %d }\n' % revision


func _seed(primary := 3, first := 2, second := 1) -> void:
	_clear_files()
	for pair in [["", primary], [".bak1", first], [".bak2", second]]:
		if pair[1] > 0:
			_put(pair[0], _raw(pair[1]))


func _formal() -> Array:
	return [_text(), _text(".bak1"), _text(".bak2")]


func _accept(_data: Dictionary) -> String:
	return ""


func _validate(data: Dictionary) -> String:
	return "" if SaveData.read_int(data.get("revision"), 1) != null else "bad revision"


func _assert_result(result: Store.WriteResult, status: Store.Status, code: Store.Code, step: Store.Step, label := "") -> void:
	assert_eq([result.status, result.code, result.step], [status, code, step], label)
	assert_true(result.diagnostics.is_read_only())


func test_dd01_roundtrip_owned_values_and_empty_document() -> void:
	var store := Store.new(_path, 2)
	var source := {"revision": 1, "count": 9007199254740991, "enabled": true, "items": [null, "a"]}
	var result := store.write_document(source, _validate)
	_assert_result(result, Status.COMMITTED, Code.OK, Step.NONE)
	assert_true(result.diagnostics.is_empty())
	source.items.append("changed")
	var read := store.read_candidates(_validate)
	assert_eq(read.status, Code.OK)
	assert_eq(read.candidates.size(), 3)
	assert_true(read.candidates.is_read_only())
	assert_true(read.temporaries.is_read_only())
	assert_true(read.candidates[0].valid)
	var doc: Dictionary = read.candidates[0].document
	assert_eq(SaveData.read_int(doc.revision), 1)
	assert_eq(SaveData.read_int(doc.count), 9007199254740991)
	assert_eq(doc.enabled, true)
	assert_eq(doc.items, [null, "a"])
	for index in [1, 2]:
		assert_eq(read.candidates[index].presence, Presence.MISSING)
		assert_eq(read.candidates[index].code, Code.MISSING)
		assert_null(read.candidates[index].document)
	doc.items.clear()
	assert_eq(store.read_candidates(_accept).candidates[0].document.items, [null, "a"])
	assert_eq(store.write_document({}, _accept).status, Status.COMMITTED)
	var empty := store.read_candidates(_accept).candidates[0]
	assert_true(empty.valid)
	assert_eq(empty.document, {})


func test_dd02_dd08_dd10_rotation_snapshots_with_real_replace_and_observer_parity() -> void:
	for count in [0, 1, 2]:
		_seed()
		var store := ObservedStore.new(_path, count)
		_assert_result(store.write_document({"revision": 4}, _validate), Status.COMMITTED, Code.OK, Step.NONE)
		var points := ["K1/0", "K2/0"]
		var new_text := '{"revision":4}'
		var initial := [_raw(3), _raw(2), _raw(1), new_text, null, null]
		var expected := [initial, initial]
		if count == 2:
			points.append("K3/2")
			expected.append([_raw(3), _raw(2), _raw(1), new_text, null, _raw(2)])
		var second := _raw(2) if count == 2 else _raw(1)
		if count > 0:
			points.append("K3/1")
			expected.append([_raw(3), _raw(2), second, new_text, _raw(3), null])
		var first := _raw(3) if count > 0 else _raw(2)
		points.append_array(["K4/0", "K5/0"])
		expected.append([_raw(3), first, second, new_text, null, null])
		expected.append([new_text, first, second, null, null, null])
		assert_eq(store.points, points)
		assert_eq_deep(store.snapshots, expected)
		assert_eq(_formal(), [new_text, first, second])
		assert_eq(store.read_candidates(_validate).candidates.size(), count + 1)
		assert_eq(store.files.attempts, 1)
		assert_false(store.files.operations.has("remove " + _path))
		_seed()
		var plain := Store.new(ProjectSettings.globalize_path(_path), count)
		_assert_result(plain.write_document({"revision": 4}, _validate), Status.COMMITTED, Code.OK, Step.NONE)
		assert_eq(_formal(), [new_text, first, second])
	_seed(1, 0, 0)
	assert_eq(Store.new(_path).write_document({"revision": 2}, _validate).status, Status.COMMITTED)
	assert_null(_text(".bak1"))


func test_dd03_precommit_failures_preserve_primary_and_complete_backups() -> void:
	var cases := [
		["temp_open", Code.TEMP_OPEN_FAILED, Step.TEMP_OPEN, 0],
		["partial", Code.TEMP_WRITE_FAILED, Step.TEMP_WRITE, 0],
		["flush", Code.TEMP_FLUSH_FAILED, Step.TEMP_FLUSH_CLOSE, 0],
		["temp_read", Code.TEMP_READ_FAILED, Step.TEMP_READ, 0],
		["parse", Code.TEMP_PARSE_FAILED, Step.TEMP_VALIDATE, 0],
		["mismatch", Code.TEMP_MISMATCH, Step.TEMP_VALIDATE, 0],
		["reject", Code.VALIDATION_FAILED, Step.TEMP_VALIDATE, 0],
		["source_unknown", Code.PRESENCE_UNKNOWN, Step.BACKUP_COPY, 1],
	]
	for index in [2, 1]:
		cases.append(["copy%d" % index, Code.BACKUP_COPY_FAILED, Step.BACKUP_COPY, index])
		cases.append(["corrupt_copy%d" % index, Code.BACKUP_COPY_FAILED, Step.BACKUP_COPY, index])
		cases.append(["rename%d" % index, Code.BACKUP_REPLACE_FAILED, Step.BACKUP_REPLACE, index])
	for row in cases:
		_seed()
		var store := ObservedStore.new(_path, 2)
		store.files.fault = row[0]
		var reject := func(_data: Dictionary) -> String: return "schema refused"
		var result := store.write_document({"revision": 4}, reject if row[0] == "reject" else _validate)
		_assert_result(result, Status.NOT_COMMITTED, row[1], row[2], row[0])
		assert_eq(result.diagnostics[0].slot, row[3])
		if row[0] == "reject":
			assert_eq(result.diagnostics[0].detail, "schema refused")
		assert_eq(store.files.attempts, 0)
		var rolled_two: bool = row[3] == 1 and row[0] != "source_unknown"
		assert_eq(_formal(), [_raw(3), _raw(2), _raw(2 if rolled_two else 1)], row[0])
		for suffix in [".tmp", ".bak1.tmp", ".bak2.tmp"]:
			assert_null(_text(suffix))


func test_dd03_cleanup_failure_is_diagnostic_only() -> void:
	_seed()
	var store := ObservedStore.new(_path, 2)
	store.files.fault = "copy1"
	store.files.cleanup_failure = true
	var result := store.write_document({"revision": 4}, _validate)
	_assert_result(result, Status.NOT_COMMITTED, Code.BACKUP_COPY_FAILED, Step.BACKUP_COPY)
	assert_eq(_formal(), [_raw(3), _raw(2), _raw(2)])
	assert_eq(result.diagnostics.size(), 3)
	for index in [1, 2]:
		var evidence := result.diagnostics[index]
		assert_eq(evidence.code, Code.CLEANUP_FAILED)
		assert_eq(evidence.slot, 2 - index)
		assert_eq(evidence.error, ERR_FILE_NO_PERMISSION)
	assert_eq(_text(".bak1.tmp"), "{")
	assert_eq(_text(".tmp"), '{"revision":4}')


func test_dd04_reconcile_uses_new_value_then_original_raw_bytes_or_proven_absence() -> void:
	for row in [
		[_raw(3), "rename", "", "", Status.NOT_COMMITTED],
		[_raw(3), "applied", "", "", Status.COMMITTED],
		[_raw(3), "", "unreadable", "", Status.UNCERTAIN],
		[_raw(3), "", "unknown", "", Status.UNCERTAIN],
		[_raw(3), "", "", _raw(9), Status.UNCERTAIN],
		[_raw(3), "", "", "broken", Status.UNCERTAIN],
		[_raw(3), "", "", '{"revision":3}', Status.UNCERTAIN],
		[null, "rename", "", "", Status.NOT_COMMITTED],
		["broken", "rename", "", "", Status.NOT_COMMITTED],
		[_raw(4), "rename", "", "", Status.COMMITTED],
		[_raw(3), "unknown", "", _raw(3), Status.UNCERTAIN],
		[_raw(3), "unknown", "", _raw(4), Status.COMMITTED],
	]:
		_clear_files()
		if row[0] != null:
			_put("", row[0])
		var store := ObservedStore.new(_path, 0)
		store.files.fault = row[1]
		store.files.after_error = row[2]
		store.files.replacement_text = row[3]
		store.files.cleanup_failure = true
		var result := store.write_document({"revision": 4}, _validate)
		match row[4]:
			Status.COMMITTED:
				_assert_result(result, Status.COMMITTED, Code.REPLACE_CONFIRMED, Step.RECONCILE)
				assert_eq(SaveData.read_int(JSON.parse_string(_text()).revision), 4)
				assert_eq(store.points, ["K1/0", "K2/0", "K4/0", "K5/0"])
			Status.NOT_COMMITTED:
				_assert_result(result, Status.NOT_COMMITTED, Code.PRIMARY_REPLACE_FAILED, Step.PRIMARY_REPLACE)
				assert_eq(_text(), row[0])
			Status.UNCERTAIN:
				_assert_result(result, Status.UNCERTAIN, Code.REPLACE_UNCERTAIN, Step.RECONCILE)
				assert_eq(_text(), row[3] if row[3] != "" else row[0])
		assert_eq(result.diagnostics[0].error, ERR_FILE_CANT_WRITE)
		assert_eq(store.files.attempts, 1)
		if row[1] != "applied":
			assert_eq(result.diagnostics.back().code, Code.CLEANUP_FAILED)
		if row[4] != Status.COMMITTED:
			assert_eq(store.points, ["K1/0", "K2/0", "K4/0"])


func test_dd03_dd04_safe_integer_decimal_cannot_confirm_a_neighboring_value() -> void:
	var boundary := '{"revision":9007199254740991.0}'
	var neighbor := {"revision": SaveData.MAX_SAFE_INT - 1}
	_seed()
	var temp := AlteredStore.new(_path, 2)
	temp.original_number = str(neighbor.revision)
	temp.number = "9007199254740991.0"
	temp.change_temp = true
	_assert_result(temp.write_document(neighbor, _validate), Status.NOT_COMMITTED, Code.TEMP_MISMATCH, Step.TEMP_VALIDATE)
	assert_eq(temp.points, ["K1/0"])
	assert_eq(temp.files.attempts, 0)
	assert_eq(_formal(), [_raw(3), _raw(2), _raw(1)])

	_seed()
	var store := ObservedStore.new(_path, 0)
	store.files.replacement_text = boundary
	_assert_result(store.write_document(neighbor, _validate), Status.UNCERTAIN, Code.REPLACE_UNCERTAIN, Step.RECONCILE)
	assert_eq(_text(), boundary)
	store.files.replacement_text = ""
	store.files.fault = "rename"
	_assert_result(store.write_document(neighbor, _validate), Status.NOT_COMMITTED, Code.PRIMARY_REPLACE_FAILED, Step.PRIMARY_REPLACE)
	assert_false(store.points.has("K5/0"))
	var equivalent := store.write_document({"revision": SaveData.MAX_SAFE_INT}, _validate)
	_assert_result(equivalent, Status.COMMITTED, Code.REPLACE_CONFIRMED, Step.RECONCILE)
	assert_eq(store.points.count("K5/0"), 1)
	assert_eq(_text(), boundary)


func test_dd05_invalid_or_missing_sources_never_destroy_valid_backups() -> void:
	for old in [null, "{", _raw(0)]:
		_seed(0)
		if old != null:
			_put("", old)
		var store := ObservedStore.new(_path, 2)
		assert_eq(store.write_document({"revision": 5}, _validate).status, Status.COMMITTED)
		assert_eq(_formal(), ['{"revision":5}', _raw(2), _raw(1)])
		assert_eq(store.points, ["K1/0", "K2/0", "K4/0", "K5/0"])
	for prior in [null, "broken", _raw(0)]:
		_seed(3, 0)
		if prior != null:
			_put(".bak1", prior)
		var store := ObservedStore.new(_path, 2)
		assert_eq(store.write_document({"revision": 5}, _validate).status, Status.COMMITTED)
		assert_eq(_formal(), ['{"revision":5}', _raw(3), _raw(1)])
		assert_eq(store.points, ["K1/0", "K2/0", "K3/1", "K4/0", "K5/0"])


func test_dd06_read_all_slots_and_temporaries_without_adoption_or_repair() -> void:
	_put("", "{")
	_put(".bak1", _raw(1))
	_put(".tmp", _raw(100))
	_put(".bak2.tmp", "unfinished")
	var store := ObservedStore.new(_path, 2)
	var read := store.read_candidates(_validate)
	assert_eq(read.status, Code.OK)
	assert_eq(read.candidates.size(), 3)
	assert_eq(read.temporaries.size(), 3)
	for index in range(3):
		var candidate := read.candidates[index]
		assert_eq(candidate.slot, index)
		assert_eq(candidate.path, _path + ["", ".bak1", ".bak2"][index])
		assert_eq(candidate.presence, [Presence.PRESENT, Presence.PRESENT, Presence.MISSING][index])
		assert_eq(candidate.code, [Code.INVALID_JSON, Code.OK, Code.MISSING][index])
		assert_eq(candidate.valid, index == 1)
		assert_eq(candidate.document, {"revision": 1.0} if index == 1 else null)
		var temp := read.temporaries[index]
		assert_eq(temp.slot, index)
		assert_eq(temp.path, candidate.path + ".tmp")
		assert_eq(temp.presence, Presence.MISSING if index == 1 else Presence.PRESENT)
	for row in [["unknown", Presence.UNKNOWN, Code.PRESENCE_UNKNOWN], ["unreadable", Presence.PRESENT, Code.READ_FAILED]]:
		store.files.fault = row[0]
		var candidate := store.read_candidates(_validate).candidates[0]
		assert_eq(candidate.presence, row[1])
		assert_eq(candidate.code, row[2])
		assert_ne(candidate.diagnostic.error, OK)
		assert_null(candidate.document)
	assert_eq(_formal(), ["{", _raw(1), null])
	assert_eq([_text(".tmp"), _text(".bak1.tmp"), _text(".bak2.tmp")], [_raw(100), null, "unfinished"])
	assert_eq(store.files.attempts, 0)
	assert_true(store.points.is_empty())
	for operation in store.files.operations:
		assert_true(operation.begins_with("observe "))
	var missing_parent := Store.new(_dir.path_join("absent/file"))
	assert_eq(missing_parent.read_candidates(_validate).candidates[0].presence, Presence.UNKNOWN)


func test_dd06_dd07_exact_safe_decimals_and_exponents_keep_float_semantics() -> void:
	var store := Store.new(_path, 1)
	_put("", '{"z":[0.25,{"n":-9007199254740991.0}],"revision":9007199254740991.0}')
	_put(".bak1", '{"revision":90071992547409910e-1,"f":[1.5,1e16,1e20]}')
	var read := store.read_candidates(_validate)
	for candidate in read.candidates:
		assert_true(candidate.valid)
		assert_eq(SaveData.read_int(candidate.document.revision), SaveData.MAX_SAFE_INT)
	assert_eq(SaveData.read_int(read.candidates[0].document.z[1].n), -SaveData.MAX_SAFE_INT)
	assert_eq(read.candidates[1].document.f, [1.5, 1e16, 1e20])
	var floats := {"values": [float(SaveData.MAX_SAFE_INT), 1.5, 1e16, 1e20]}
	_assert_result(store.write_document(floats, _accept), Status.COMMITTED, Code.OK, Step.NONE)
	assert_eq_deep(store.read_candidates(_accept).candidates[0].document, floats)


func test_dd06_invalid_json_and_validator_rejections_never_expose_a_document() -> void:
	var store := Store.new(_path)
	for text in [
		"[]", "null", "{} trailing", '{"a":1,}', '{"a":1,"a":2}', '{"a":1,"\\u0061":2}',
		'{"a":9007199254740993}', '{"a":-9007199254740992}', '{"a":01}', '{"a":1.}', '{"a":"a\nb"}',
		'{"a":9223372036854775807}', '{"a":-9223372036854775808}',
	]:
		_put("", text)
		var bad := store.read_candidates(_accept).candidates[0]
		assert_eq(bad.code, Code.INVALID_JSON, text)
		assert_null(bad.document)
	_put("", "{}")
	var rejected := store.read_candidates(_validate).candidates[0]
	assert_eq(rejected.code, Code.VALIDATION_FAILED)
	assert_eq(rejected.diagnostic.detail, "bad revision")
	assert_null(rejected.document)
	var invalid := store.read_candidates(func(_value): return true).candidates[0]
	assert_eq(invalid.code, Code.VALIDATOR_CONTRACT_ERROR)
	assert_null(invalid.document)


func test_dd07_invalid_tree_config_and_callbacks_reject_before_io() -> void:
	_seed()
	_put(".tmp", "untouched")
	var store := ObservedStore.new(_path, 2)
	var cycle := []
	cycle.append(cycle)
	var cyclic_dict := {}
	cyclic_dict.next = cyclic_dict
	for value: Variant in [NAN, INF, -INF, 9007199254740992, -9007199254740992, cycle, cyclic_dict, RefCounted.new(), Vector2.ONE, {1: "a"}, PackedInt32Array([2])]:
		var result := store.write_document({"nested": [value]}, _accept)
		_assert_result(result, Status.NOT_COMMITTED, Code.INVALID_DOCUMENT, Step.PREPARE)
	cycle.clear()
	cyclic_dict.clear()
	for callable: Callable in [Callable(), func(): return "", func(_data): return 1, func(_data): return &""]:
		var result := store.write_document({}, callable)
		_assert_result(result, Status.NOT_COMMITTED, Code.VALIDATOR_CONTRACT_ERROR, Step.PREPARE)
	assert_eq(store.read_candidates(Callable()).status, Code.VALIDATOR_CONTRACT_ERROR)
	assert_true(store.files.operations.is_empty())
	for config in [["", 0], ["relative", 0], ["user://", 1], ["other://path", 1], [_path, -1], [_path, 3]]:
		var bad := ObservedStore.new(config[0], config[1])
		_assert_result(bad.write_document({}, _accept), Status.NOT_COMMITTED, Code.INVALID_ARGUMENT, Step.PREPARE)
		assert_eq(bad.read_candidates(_accept).status, Code.INVALID_ARGUMENT)
		assert_true(bad.files.operations.is_empty())
	assert_eq(_formal(), [_raw(3), _raw(2), _raw(1)])
	assert_eq(_text(".tmp"), "untouched")


func test_dd07_validator_mutation_reentry_and_precision() -> void:
	var store := Store.new(_path)
	var original := {"a": [1, 0.12345678912345678, null], &"k": &"value", "escapes": "\\v" + String.chr(1) + String.chr(11)}
	var attempted := []
	var mutate := func(data: Dictionary) -> String:
		data.a.clear()
		data.k = "changed"
		var nested := store.write_document({}, _accept)
		attempted.append(nested.code)
		attempted.append(store.read_candidates(_accept).status)
		return ""
	var write := store.write_document(original, mutate)
	_assert_result(write, Status.COMMITTED, Code.OK, Step.NONE)
	assert_eq(original.a, [1, 0.12345678912345678, null])
	assert_eq(original.k, &"value")
	var doc: Dictionary = store.read_candidates(mutate).candidates[0].document
	assert_eq(doc.a, [1.0, 0.12345678912345678, null])
	assert_eq(doc.k, "value")
	assert_eq(doc.escapes, original.escapes)
	assert_false(attempted.is_empty())
	for code in attempted:
		assert_eq(code, Code.REENTRANT)
	assert_eq(store.write_document({}, _accept).status, Status.COMMITTED)


func test_dd07_replacement_equality_preserves_json_types_and_array_order() -> void:
	for row in [
		[' { "b" : true, "a" : [1.0,2e0] } ', Status.COMMITTED],
		['{"b":1,"a":[1,2]}', Status.UNCERTAIN],
		['{"b":true,"a":["1",2]}', Status.UNCERTAIN],
		['{"b":true,"a":[true,2]}', Status.UNCERTAIN],
		['{"b":true,"a":[2,1]}', Status.UNCERTAIN],
		['{"b":true,"a":[1.000000000000001,2]}', Status.UNCERTAIN],
	]:
		_seed()
		var store := ObservedStore.new(_path, 0)
		store.files.replacement_text = row[0]
		var result := store.write_document({"a": [1, 2], "b": true}, _accept)
		assert_eq(result.status, row[1], row[0])


func test_dd09_legacy_codec_clamp_scope_fallback_and_schema_migration() -> void:
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = _path
	save.backup_count = 4
	var provider := LegacyProvider.new()
	add_child_autofree(provider)
	provider.save_id = "owner"
	provider.save_scope = "portable"
	save.register_saveable_scope(provider)
	watch_signals(save)
	assert_false(save.has_save_files())
	for revision in [1, 2, 3]:
		provider.revision = revision
		assert_true(save.save_game(null))
		assert_eq(JSON.parse_string(_text()).roots.owner, JSON.parse_string(JSON.stringify(provider.to_save_data())))
	assert_signal_emit_count(save, "save_completed", 3)
	assert_signal_not_emitted(save, "save_failed")
	assert_null(_text(".bak3"))
	assert_eq(SaveData.read_int(JSON.parse_string(_text(".bak2")).scopes.portable.owner.revision), 1)
	_put("", "{")
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "backup_1")
	assert_eq(save.load_errors, ["Invalid JSON"])
	assert_eq(provider.revision, 2)
	assert_true(save.save_game(null))
	assert_eq(SaveData.read_int(JSON.parse_string(_text(".bak1")).roots.owner.revision), 2)
	assert_eq(SaveData.read_int(JSON.parse_string(_text(".bak2")).roots.owner.revision), 1)
	assert_eq(DirAccess.remove_absolute(_path), OK)
	assert_true(save.has_save_files())
	save.backup_count = -1
	assert_false(save.has_save_files())
	save.backup_count = 2
	var v1 := '{"schema_version":1,"roots":{"owner":{"revision":23}}}'
	_put(".bak1", v1)
	assert_true(save.load_game(null))
	assert_eq(provider.revision, 23)
	assert_eq(_text(".bak1"), v1)
	assert_eq(save.last_load_status, "backup_1")
	assert_signal_emit_count(save, "load_completed", 2)


func _legacy_save(payload: Dictionary) -> String:
	# The schema 2 writer used Godot's indented JSON directly.
	return JSON.stringify({
		"schema_version": 2, "save_version": 1, "game_version": "0.1.0",
		"timestamp": "2026-12-01T00:00:00", "profile_id": "profile_001",
		"roots": {"owner": payload}, "entities": {}, "scopes": {"global": {"owner": payload}},
	}, "  ")


func test_dd09_legacy_raw_controls_restore_rotate_by_bytes_and_resave_as_standard_json() -> void:
	var controls := ""
	for code in range(1, 32):
		if code < 8 or code > 13:
			controls += String.chr(code)
	var payload := {"origin": "primary", "fields": {controls: ['"\\' + controls, "\\u0000", "\\u0001", "\n\t"]}}
	var older := {"origin": "backup", "value": controls}
	var primary := _legacy_save(payload)
	var backup := _legacy_save(older)
	assert_true(primary.contains(controls))
	assert_eq_deep(JSON.parse_string(primary).roots.owner, payload)
	_put("", primary)
	_put(".bak1", backup)
	_put(".bak2", _legacy_save({"origin": "oldest"}))
	var store := ObservedStore.new(_path, 2)
	var read := store.read_candidates(_accept)
	assert_eq(read.candidates[0].code, Code.INVALID_JSON)
	assert_eq(read.candidates[1].code, Code.INVALID_JSON)
	assert_true(read.candidates[2].valid)
	var save := ObservedSave.new()
	add_child_autofree(save)
	save.store = store
	save.save_path = _path
	save.backup_count = 2
	save.save_version = 2 # The attempted value must differ even if timestamps match.
	var provider := PayloadProvider.new()
	add_child_autofree(provider)
	provider.save_id = "owner"
	save.register_saveable_scope(provider)
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "primary")
	assert_true(save.load_errors.is_empty())
	assert_eq_deep(provider.payload, payload)
	store.files.fault = "rename"
	assert_false(save.save_game(null))
	assert_push_error("PRIMARY_REPLACE_FAILED")
	for suffix in ["", ".bak1", ".bak2"]:
		var expected := backup if suffix == ".bak2" else primary
		assert_eq(FileAccess.get_file_as_bytes(_path + suffix), expected.to_utf8_buffer())
	store.files.fault = ""
	_put("", "{")
	provider.payload.clear()
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "backup_1")
	assert_eq_deep(provider.payload, payload)
	assert_true(save.save_game(null))
	var rewritten := store.read_candidates(_accept).candidates[0]
	assert_true(rewritten.valid)
	assert_eq_deep(rewritten.document.scopes.global.owner, payload)
	provider.payload.clear()
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "primary")
	assert_eq_deep(provider.payload, payload)
	assert_eq(_text(".bak1"), primary)
	assert_eq(_text(".bak2"), backup)
	_put("", "{")
	_put(".bak1", "{")
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "backup_2")
	assert_eq_deep(provider.payload, older)


func test_dd09_equivalent_legacy_escapes_do_not_prove_old_bytes_are_unchanged() -> void:
	var original := _legacy_save({"text": String.chr(1)})
	var escaped := original.replace(String.chr(1), "\\u0001")
	assert_ne(original, escaped)
	assert_eq_deep(JSON.parse_string(original), JSON.parse_string(escaped))
	_put("", original)
	var save := ObservedSave.new()
	add_child_autofree(save)
	save.save_path = _path
	save.store = ObservedStore.new(_path, 0)
	save.store.files.replacement_text = escaped
	assert_false(save.save_game(null))
	assert_push_error("REPLACE_UNCERTAIN")
	assert_eq(_text(), escaped)
	assert_true(save.load_game(null))


func test_dd09_legacy_control_exception_only_applies_inside_old_quoted_strings() -> void:
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = _path
	var store := Store.new(_path)
	var envelope := _legacy_save({"value": "marker"})
	for code in range(1, 32):
		var control := String.chr(code)
		var quoted := envelope.replace("marker", control)
		_put("", quoted)
		assert_eq(store.read_candidates(_accept).candidates[0].code, Code.INVALID_JSON, str(code))
		assert_eq(save.load_game(null), code < 8 or code > 13, str(code))
		if code not in [9, 10, 13]:
			_put("", envelope.replace('"marker"', control + '"marker"'))
			assert_eq(store.read_candidates(_accept).candidates[0].code, Code.INVALID_JSON, str(code))
			assert_false(save.load_game(null), str(code))
	for invalid in ["\\u0000", "\\v", "\\" + String.chr(1)]:
		_put("", envelope.replace("marker", invalid))
		assert_eq(store.read_candidates(_accept).candidates[0].code, Code.INVALID_JSON)
		assert_false(save.load_game(null))


func test_dd09_legacy_integer_tokens_restore_resave_and_rotate_without_rounding() -> void:
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = _path
	save.backup_count = 2
	var owner := PayloadProvider.new()
	add_child_autofree(owner)
	owner.save_id = "owner"
	save.register_saveable_scope(owner)
	# Unsorted keys, mixed nested fields and strings resembling numeric tokens.
	var legacy := (
		'{"schema_version":1,"roots":{"owner":{"z":9007199254740992,'
		+ '"nested":[1.25,{"9007199254740993":"\\"-9007199254740992\\"",'
		+ '"b":-9007199254740992,"a":9007199254740993},[4e0,-9007199254740993]],'
		+ '"safe":9007199254740991.0,"max":9223372036854775807,"min":-9223372036854775808}}}'
	)
	var expected := {
		"z": 9007199254740992,
		"nested": [1.25, {"9007199254740993": '"-9007199254740992"', "b": -9007199254740992, "a": 9007199254740993}, [4.0, -9007199254740993]],
		"safe": float(SaveData.MAX_SAFE_INT), "max": 9223372036854775807, "min": -9223372036854775807 - 1,
	}
	_put("", legacy)
	_put(".bak1", legacy.replace('"z":9007199254740992', '"z":9007199254740993'))
	var first: String = _text(".bak1")
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "primary")
	assert_eq_deep(owner.payload, expected)
	assert_true(save.save_game(null))
	assert_eq(_text(".bak1"), legacy)
	assert_eq(_text(".bak2"), first)
	owner.payload.clear()
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "primary")
	assert_eq_deep(owner.payload, expected)
	assert_eq(Store.new(_path).read_candidates(_accept).candidates[0].code, Code.INVALID_JSON)
	_put("", "{")
	for index in [1, 2]:
		owner.payload.clear()
		assert_true(save.load_game(null))
		assert_eq(save.last_load_status, "backup_%d" % index)
		assert_eq_deep(owner.payload, expected)
		_put(".bak%d" % index, "{")
		expected.z = 9007199254740993


func test_dd09_legacy_out_of_range_integer_fails_before_restore() -> void:
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = _path
	var provider := LegacyProvider.new()
	add_child_autofree(provider)
	provider.save_id = "owner"
	save.register_saveable_scope(provider)
	for token in ["9223372036854775808", "-9223372036854775809", "9999999999999999999999999999999"]:
		_put("", '{"schema_version":1,"roots":{"owner":{"revision":%s}}}' % token)
		assert_false(save.load_game(null))
		assert_eq(save.load_errors, ["Invalid JSON"])
		assert_eq(provider.revision, 0)


func test_dd09_run_seed_and_wallet_roundtrip_as_integer_tokens() -> void:
	var events := EventService.new()
	add_child_autofree(events)
	assert_true(ServiceRegistry.register_service(EventService.SERVICE_ID, events))
	assert_true(ServiceRegistry.register_service(RandomService.SERVICE_ID, RandomService.new()))
	var save := SaveService.new()
	add_child_autofree(save)
	save.save_path = _path
	var director: HeadlessRun = autofree(HeadlessRun.new())
	director.save_id = "run_director"
	director.run_length = 1
	director.first_floor_room_pool = ["room"]
	var progression := ProgressionService.new()
	add_child_autofree(progression)
	save.register_saveable_scope(director)
	save.register_saveable_scope(progression)
	for value in [9007199254740992, 9007199254740993, 9223372036854775807]:
		director.start_run(-value)
		progression.state.wallet.set_balance("coins", value)
		assert_true(save.save_game(null))
		var raw: String = _text()
		assert_true(raw.contains('"seed":-%d,' % value))
		assert_true(raw.contains('"coins":%d}' % value))
		director.run_state.seed = 0
		progression.state.wallet.set_balance("coins", 0)
		assert_true(save.load_game(null))
		assert_eq(director.run_state.seed, -value)
		assert_eq(progression.get_currency("coins"), value)
	assert_true(ServiceRegistry.unregister_service(RandomService.SERVICE_ID))
	assert_true(ServiceRegistry.unregister_service(EventService.SERVICE_ID))


func test_dd09_legacy_temp_and_reconcile_compare_exact_numbers() -> void:
	var provider := LegacyProvider.new()
	add_child_autofree(provider)
	provider.save_id = "owner"
	provider.revision = 9007199254740993
	for row in [
		[true, "9007199254740992", "TEMP_MISMATCH"],
		[false, "9007199254740992", "REPLACE_UNCERTAIN"],
		[false, "9007199254740992.0", "REPLACE_UNCERTAIN"],
		[false, "9007199254740993.1", "REPLACE_UNCERTAIN"],
		[false, "9007199254740993.0", ""],
		[false, "9.007199254740993e15", ""],
	]:
		_clear_files()
		var store := AlteredStore.new(_path, 0)
		store.original_number = str(provider.revision)
		store.change_temp = row[0]
		store.number = row[1]
		var save := ObservedSave.new()
		add_child_autofree(save)
		save.store = store
		save.save_path = _path
		save.register_saveable_scope(provider)
		watch_signals(save)
		assert_eq(save.save_game(null), row[2] == "", str(row))
		assert_eq(store.files.attempts, 0 if row[0] else 1)
		if row[2] != "":
			assert_push_error(row[2])
			assert_signal_emit_count(save, "save_failed", 1)
			assert_signal_not_emitted(save, "save_completed")
		else:
			assert_signal_emit_count(save, "save_completed", 1)
			assert_signal_not_emitted(save, "save_failed")
			provider.revision = 0
			assert_true(save.load_game(null))
			assert_eq(provider.revision, 9007199254740993)


func test_dd09_replace_status_signals_and_uncertain_blocks_until_successful_load() -> void:
	var save := ObservedSave.new()
	add_child_autofree(save)
	save.save_path = _path
	save.store = ObservedStore.new(_path, 0)
	watch_signals(save)
	save.store.files.fault = "rename"
	assert_false(save.save_game(null))
	assert_push_error("PRIMARY_REPLACE_FAILED")
	assert_signal_emit_count(save, "save_failed", 1)
	assert_signal_not_emitted(save, "save_completed")
	save.store.files.fault = "applied"
	assert_true(save.save_game(null))
	assert_signal_emit_count(save, "save_completed", 1)
	assert_signal_emit_count(save, "save_failed", 1)
	var saved := str(_text())
	save.save_version += 1
	save.store.files.fault = ""
	save.store.files.replacement_text = "{"
	assert_false(save.save_game(null))
	assert_push_error("REPLACE_UNCERTAIN")
	assert_signal_emit_count(save, "save_failed", 2)
	assert_signal_emit_count(save, "save_completed", 1)
	save.store.files.replacement_text = ""
	assert_false(save.save_game(null))
	assert_false(save.load_game(null))
	assert_eq(save.last_load_status, "blocked")
	_put("", saved)
	assert_false(save.save_game(null))
	assert_signal_emit_count(save, "save_failed", 4)
	assert_eq(save.store.files.attempts, 3)
	assert_true(save.load_game(null))
	assert_eq(save.last_load_status, "primary")
	assert_true(save.save_game(null))
	assert_eq(save.store.files.attempts, 4)
	assert_signal_emit_count(save, "save_completed", 2)
	assert_signal_emit_count(save, "save_failed", 4)


func _recovery_seed(count: int) -> void:
	_seed(10, 11 if count > 0 else 0, 9 if count > 1 else 0)
	for index in range(1, count + 1):
		_put(".bak%d.tmp" % index, "orphan %d" % index)


func _backup_snapshot() -> Array:
	return [_text(".bak1"), _text(".bak2"), _text(".bak1.tmp"), _text(".bak2.tmp")]


func test_dd11_preserve_never_touches_backups_across_outcomes_and_checkpoints() -> void:
	for count in [0, 1, 2]:
		for row in [
			["", "", "", Status.COMMITTED, Code.OK, Step.NONE],
			["applied", "", "", Status.COMMITTED, Code.REPLACE_CONFIRMED, Step.RECONCILE],
			["flush", "", "", Status.NOT_COMMITTED, Code.TEMP_FLUSH_FAILED, Step.TEMP_FLUSH_CLOSE],
			["rename", "", "", Status.NOT_COMMITTED, Code.PRIMARY_REPLACE_FAILED, Step.PRIMARY_REPLACE],
			["", "unreadable", "", Status.UNCERTAIN, Code.REPLACE_UNCERTAIN, Step.RECONCILE],
			["", "", _raw(42), Status.UNCERTAIN, Code.REPLACE_UNCERTAIN, Step.RECONCILE],
		]:
			_recovery_seed(count)
			var before := _backup_snapshot()
			var store := ObservedStore.new(_path, count)
			store.files.fault = row[0]
			store.files.after_error = row[1]
			store.files.replacement_text = row[2]
			var result := store.write_document({"revision": 12}, _validate, PRESERVE)
			_assert_result(result, row[3], row[4], row[5])
			assert_eq(_backup_snapshot(), before)
			for operation in store.files.operations:
				assert_false(operation.contains(".bak"), operation)
			var new_text := '{"revision":12}'
			var points := ["K1/0", "K2/0", "K4/0"]
			if row[3] == Status.COMMITTED:
				points.append("K5/0")
				assert_eq(_text(), new_text)
			else:
				assert_eq(_text(), _raw(42) if row[2] != "" else _raw(10))
			if row[0] == "flush":
				points.clear()
			assert_eq(store.files.attempts, 0 if points.is_empty() else 1)
			assert_eq(store.points, points)
			for i in range(points.size()):
				var snapshot: Array = store.snapshots[i]
				assert_eq(snapshot[0], new_text if points[i] == "K5/0" else _raw(10))
				assert_eq([snapshot[1], snapshot[2], snapshot[4], snapshot[5]], before)
			store.files.after_error = ""
			var read := store.read_candidates(_validate)
			assert_eq(read.candidates.size(), count + 1)
			for i in range(1, count + 1):
				assert_eq(SaveData.read_int(read.candidates[i].document.revision), 11 if i == 1 else 9)
				assert_eq(read.temporaries[i].presence, Presence.PRESENT)


func test_dd11_preserve_policy_is_per_write_with_invalid_primary_and_absent_backups() -> void:
	_recovery_seed(2)
	var store := ObservedStore.new(_path, 2)
	var before := _backup_snapshot()
	var invalid := 99 as Store.BackupPolicy
	var result := store.write_document({"revision": 12}, _validate, invalid)
	_assert_result(result, Status.NOT_COMMITTED, Code.INVALID_ARGUMENT, Step.PREPARE)
	assert_true(store.files.operations.is_empty())
	assert_eq(_backup_snapshot(), before)
	_put("", "{")
	assert_eq(store.write_document({"revision": 12}, _validate, PRESERVE).status, Status.COMMITTED)
	assert_eq(_backup_snapshot(), before)
	assert_eq(store.write_document({"revision": 13}, _validate).status, Status.COMMITTED)
	assert_eq(_formal(), ['{"revision":13}', '{"revision":12}', _raw(11)])
	_seed(10, 0, 0)
	assert_eq(store.write_document({"revision": 12}, _validate, PRESERVE).status, Status.COMMITTED)
	assert_eq(_backup_snapshot(), [null, null, null, null])
	assert_eq(store.read_candidates(_validate).candidates[2].presence, Presence.MISSING)


func test_dd11_preserve_process_hard_stop_at_k4_keeps_primary_and_backup_bytes() -> void:
	for count in [1, 2]:
		_recovery_seed(count)
		var before := _backup_snapshot()
		var output := []
		var status := OS.execute(OS.get_executable_path(), [
			"--headless", "--path", ProjectSettings.globalize_path("res://"),
			"--script", "res://test/support/document_preserve_kill.gd", "--", _id, str(count),
		], output, true)
		assert_ne(status, 0, str(output))
		assert_eq(_text(".marker"), "K4", str(output))
		assert_eq(_text(), _raw(10))
		assert_eq(_text(".tmp"), '{"revision":12}')
		assert_eq(_backup_snapshot(), before)
		var read := Store.new(_path, count).read_candidates(_validate)
		assert_eq(read.candidates.size(), count + 1)
		for index in range(count + 1):
			var candidate := read.candidates[index]
			assert_true(candidate.valid)
			assert_eq(SaveData.read_int(candidate.document.revision), [10, 11, 9][index])
		assert_eq(read.temporaries[0].presence, Presence.PRESENT)


func test_dd07_deep_callback_receives_the_entire_tree() -> void:
	var document := {"value": "leaf"}
	for index in range(130):
		document = {"child": document}
	var validate := func(data: Dictionary) -> String:
		for index in range(130):
			if not data.has("child"):
				return "truncated at %d" % index
			data = data.child
		return "" if data.get("value") == "leaf" else "missing leaf"
	var store := Store.new(_path)
	assert_eq(store.write_document(document, validate).status, Status.COMMITTED)
	assert_true(store.read_candidates(validate).candidates[0].valid)
