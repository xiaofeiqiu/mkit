extends GutTest

var registry: ContentService
const DATABASE_TEST_DIR := "user://tests/content_service"
const VALID_RESOURCE_PATH := DATABASE_TEST_DIR + "/valid.tres"
const MISSING_RESOURCE_PATH := DATABASE_TEST_DIR + "/missing.tres"
const CORRUPT_RESOURCE_PATH := DATABASE_TEST_DIR + "/corrupt.tres"


func before_each() -> void:
	registry = ContentService.new()
	add_child_autofree(registry)
	DirAccess.make_dir_recursive_absolute(DATABASE_TEST_DIR)


func after_each() -> void:
	for path in [VALID_RESOURCE_PATH, MISSING_RESOURCE_PATH, CORRUPT_RESOURCE_PATH]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)


# --- new rpg content ids resolve through _extract_content_id ---


func test_tc_cr_01_registers_and_gets_by_quest_id() -> void:
	var res := _QuestRes.new()
	res.quest_id = "quest.gather_herbs"
	registry.register_resource(res)
	assert_true(registry.has("quest.gather_herbs"))
	assert_eq(registry.get_resource("quest.gather_herbs"), res)


func test_tc_cr_02_registers_and_gets_by_dialogue_id() -> void:
	var res := _DialogueRes.new()
	res.dialogue_id = "dlg.elder"
	registry.register_resource(res)
	assert_eq(registry.get_resource("dlg.elder"), res)


func test_tc_cr_03_registers_and_gets_by_shop_id() -> void:
	var res := _ShopRes.new()
	res.shop_id = "shop.village"
	registry.register_resource(res)
	assert_eq(registry.get_resource("shop.village"), res)


func test_tc_cr_04_registers_and_gets_by_zone_id() -> void:
	var res := _ZoneRes.new()
	res.zone_id = "zone.field"
	registry.register_resource(res)
	assert_eq(registry.get_resource("zone.field"), res)


func test_tc_cr_05_existing_item_id_still_resolves() -> void:
	var res := _ItemRes.new()
	res.item_id = "item.potion"
	registry.register_resource(res)
	assert_eq(registry.get_resource("item.potion"), res)


func test_tc_cr_06_unregistered_id_returns_null() -> void:
	assert_null(registry.get_resource("quest.missing"))
	assert_false(registry.has("quest.missing"))


func test_tc_cr_07_get_typed_resource_returns_resource_on_type_match() -> void:
	var res := _ItemRes.new()
	res.item_id = "item.sword"
	registry.register_resource(res)
	var result := registry.get_typed_resource("item.sword", _ItemRes as Script)
	assert_eq(result, res)


func test_tc_cr_08_get_typed_resource_returns_null_on_type_mismatch() -> void:
	var res := _ItemRes.new()
	res.item_id = "item.shield"
	registry.register_resource(res)
	var result := registry.get_typed_resource("item.shield", _QuestRes as Script)
	assert_null(result)
	assert_push_error("item.shield")


func test_tc_cr_09_validation_result_tracks_warnings_and_errors() -> void:
	var result := ContentValidationResult.new()
	assert_true(result.success)
	assert_true(result.errors.is_empty())
	assert_true(result.warnings.is_empty())

	result.add_warning("duplicate optional tag")
	assert_true(result.success)
	assert_eq(result.warnings, ["duplicate optional tag"])
	assert_true(result.errors.is_empty())

	result.add_error("missing content id")
	assert_false(result.success)
	assert_eq(result.errors, ["missing content id"])


func test_database_loads_valid_path_and_embedded_resource() -> void:
	var stored := AudioDefinition.new()
	stored.audio_id = "sfx.path_valid"
	assert_eq(ResourceSaver.save(stored, VALID_RESOURCE_PATH), OK)
	var embedded := AudioDefinition.new()
	embedded.audio_id = "sfx.embedded_valid"
	var database := ResourceDatabase.new()
	database.database_id = "valid"
	database.resources = [embedded]
	database.resource_paths = [VALID_RESOURCE_PATH]
	registry.load_database(database)
	assert_eq(registry.get_resource(embedded.audio_id), embedded)
	var loaded := registry.get_resource(stored.audio_id) as AudioDefinition
	assert_not_null(loaded)
	assert_eq(registry.get_all_by_type(AudioDefinition.TYPE_NAME).size(), 2)
	assert_true(registry.validate_all().success)


func test_database_records_missing_and_empty_paths_without_losing_valid_content() -> void:
	var stored := AudioDefinition.new()
	stored.audio_id = "sfx.valid_after_missing"
	assert_eq(ResourceSaver.save(stored, VALID_RESOURCE_PATH), OK)
	var database := ResourceDatabase.new()
	database.database_id = "mixed"
	database.resource_paths = [MISSING_RESOURCE_PATH, VALID_RESOURCE_PATH, ""]
	registry.load_database(database)
	var result := registry.validate_all()
	assert_false(result.success)
	assert_eq(result.errors, [
		"ResourceDatabase 'mixed' resource_paths[0]: failed to load resource '%s'" % MISSING_RESOURCE_PATH,
		"ResourceDatabase 'mixed' resource_paths[2]: failed to load resource ''",
	] as Array[String])
	assert_true(registry.has(stored.audio_id))
	assert_eq(registry.validate_all().errors, result.errors, "Repeated validation retains diagnostics")


func test_database_records_a_path_that_exists_but_cannot_load() -> void:
	var file := FileAccess.open(CORRUPT_RESOURCE_PATH, FileAccess.WRITE)
	assert_not_null(file)
	if file == null:
		return
	file.store_string("not a valid resource")
	file.close()
	assert_true(ResourceLoader.exists(CORRUPT_RESOURCE_PATH))
	var database := ResourceDatabase.new()
	database.database_id = "corrupt"
	database.resource_paths = [CORRUPT_RESOURCE_PATH]
	registry.load_database(database)
	# Godot itself reports the parser/load failures; the framework must retain
	# the path as a structured validation error as well.
	assert_engine_error("Parse Error")
	assert_engine_error("Failed loading resource")
	assert_engine_error('Condition "err != OK" is true. Returning: ret')
	var result := registry.validate_all()
	assert_false(result.success)
	assert_eq(result.errors, [
		"ResourceDatabase 'corrupt' resource_paths[0]: failed to load resource '%s'" % CORRUPT_RESOURCE_PATH,
	] as Array[String])


func test_null_database_is_invalid_not_silently_ignored() -> void:
	registry.load_database(null)
	var result := registry.validate_all()
	assert_false(result.success)
	assert_eq(result.errors, ["Resource database is null"] as Array[String])


class _QuestRes:
	extends ContentDefinition
	@export var quest_id: String = ""
	func get_content_id() -> String: return quest_id


class _DialogueRes:
	extends ContentDefinition
	@export var dialogue_id: String = ""
	func get_content_id() -> String: return dialogue_id


class _ShopRes:
	extends ContentDefinition
	@export var shop_id: String = ""
	func get_content_id() -> String: return shop_id


class _ZoneRes:
	extends ContentDefinition
	@export var zone_id: String = ""
	func get_content_id() -> String: return zone_id


class _ItemRes:
	extends ContentDefinition
	@export var item_id: String = ""
	func get_content_id() -> String: return item_id
