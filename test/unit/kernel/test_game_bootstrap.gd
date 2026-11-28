extends GutTest
## GameBootstrap 的启动断言矩阵：用假模块与假服务覆盖每个失败步骤的注册表、钩子、读档与进入结果。

const SCENE_DIR := "user://tests/game_bootstrap"
const ENTRY_PATH := SCENE_DIR + "/entry.tscn"
const BROKEN_ENTRY_PATH := SCENE_DIR + "/broken_entry.tscn"
const SAVE_PATH := SCENE_DIR + "/profile.json"
const OWN_SCENE_PATH := "res://game_template/starter_scene.tscn"


## Journal shared by every probe; entries are "ready:<id>" and "shutdown:<id>".
class Journal:
	static var entries: Array[String] = []
	static var created_ids: Array[int] = []
	static var factory_calls: int = 0
	# service id -> service ids visible in ServiceRegistry when its shutdown hook ran
	static var visible_at_shutdown: Dictionary = {}

	static func reset() -> void:
		entries = []
		created_ids = []
		factory_calls = 0
		visible_at_shutdown = {}


class ProbeService:
	extends Node
	var service_id := ""
	var ready_result: Error = OK

	func _init() -> void:
		Journal.created_ids.append(get_instance_id())

	func _on_services_ready() -> Error:
		Journal.entries.append("ready:%s" % service_id)
		return ready_result

	func _on_services_shutdown() -> void:
		Journal.entries.append("shutdown:%s" % service_id)
		Journal.visible_at_shutdown[service_id] = ServiceRegistry.get_registered_service_ids()


class ProbeRefService:
	extends RefCounted
	var service_id := ""

	func _on_services_ready() -> Error:
		Journal.entries.append("ready:%s" % service_id)
		return OK

	func _on_services_shutdown() -> void:
		Journal.entries.append("shutdown:%s" % service_id)


class NoReturnService:
	extends Node
	var service_id := ""

	func _init() -> void:
		Journal.created_ids.append(get_instance_id())

	func _on_services_ready() -> void:
		Journal.entries.append("ready:%s" % service_id)

	func _on_services_shutdown() -> void:
		Journal.entries.append("shutdown:%s" % service_id)


## Module whose services are probes named after their ids. `failing` maps service id -> Error.
class ProbeModule:
	extends MkitModule
	var failing: Dictionary = {}

	func _init(module_id: String, required: PackedStringArray = [], service_classes: Dictionary = {}) -> void:
		id = module_id
		requires = required
		services = service_classes

	func create_services() -> Dictionary:
		Journal.factory_calls += 1
		var created := super()
		for service_id in created:
			created[service_id].service_id = service_id
			if failing.has(service_id):
				created[service_id].ready_result = failing[service_id]
		return created


## Module whose factory returns services that do not match its declaration.
class MismatchedModule:
	extends ProbeModule

	func create_services() -> Dictionary:
		Journal.factory_calls += 1
		var created := {"mismatch.a": ProbeService.new()}
		created["mismatch.a"].service_id = "mismatch.a"
		created["mismatch.extra"] = ProbeService.new()
		return created


## Module that declares ProbeService but creates another class.
class WrongClassModule:
	extends ProbeModule

	func create_services() -> Dictionary:
		Journal.factory_calls += 1
		var service := NoReturnService.new()
		service.service_id = "wrong.s"
		return {"wrong.s": service}


class TestBootstrap:
	extends GameBootstrap
	var extra: Array[MkitModule] = []
	var replacements: Array[MkitModule] = []
	var duplicate_adds: Array[MkitModule] = []

	func _register_modules(catalog: ModuleCatalog) -> void:
		for module in extra:
			catalog.add(module)
		for module in duplicate_adds:
			catalog.add(module)
		for module in replacements:
			catalog.replace(module)


var _empty_scene: PackedScene = null


func before_all() -> void:
	DirAccess.make_dir_recursive_absolute(SCENE_DIR)
	var root := Node.new()
	root.name = "BootEntry"
	var packed := PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, ENTRY_PATH)
	root.free()
	# Loads from the cache, but instantiate() fails: an initial scene the request must reject.
	_empty_scene = PackedScene.new()
	_empty_scene.take_over_path(BROKEN_ENTRY_PATH)


func after_all() -> void:
	_empty_scene = null
	DirAccess.remove_absolute(ENTRY_PATH)


func before_each() -> void:
	Journal.reset()
	assert_true(ServiceRegistry.get_registered_service_ids().is_empty(), "each case starts empty")


func after_each() -> void:
	for suffix in ["", ".bak1", ".bak2", ".tmp"]:
		DirAccess.remove_absolute(SAVE_PATH + suffix)
	if ServiceRegistry.has_service(SceneService.SERVICE_ID):
		var scenes := ServiceRegistry.get_port(SceneService.SERVICE_ID) as SceneService
		if scenes.is_transition_pending():
			await wait_for_signal(scenes.scene_changed, 2.0)
	assert_true(ServiceRegistry.clear())
	get_tree().unload_current_scene()


# --- helpers ---


func _probe_modules() -> Array[MkitModule]:
	return [
		ProbeModule.new("alpha", [], {"alpha.a": ProbeService, "alpha.r": ProbeRefService}),
		ProbeModule.new("beta", ["alpha"], {"beta.b": ProbeService}),
		ProbeModule.new("gamma", ["beta"], {"gamma.c": ProbeService}),
	]


func _make_bootstrap(modules: PackedStringArray = ["gamma"], extra: Array[MkitModule] = []) -> TestBootstrap:
	var bootstrap := TestBootstrap.new()
	bootstrap.modules = modules
	bootstrap.extra = extra if not extra.is_empty() else _probe_modules()
	bootstrap.load_profile_on_boot = false
	return bootstrap


# Entering the tree runs GameBootstrap._ready(), which calls boot() exactly as a game scene does.
func _boot(bootstrap: TestBootstrap) -> bool:
	add_child_autofree(bootstrap)
	return bootstrap.failed_step == GameBootstrap.BootStep.NONE and not bootstrap.composition.is_empty()


# Only probe services write to the journal.
func _probe_entries(prefix: String) -> Array[String]:
	var result: Array[String] = []
	for entry in Journal.entries:
		if entry.begins_with(prefix):
			result.append(entry)
	return result


func _assert_no_owned_services() -> void:
	assert_eq(ServiceRegistry.get_owned_service_ids(), PackedStringArray(), "no owned services remain")
	assert_eq(ServiceRegistry.get_registered_service_ids(), [] as Array[String], "registry is empty")


func _assert_created_nodes_freed() -> void:
	for instance_id in Journal.created_ids:
		assert_false(is_instance_id_valid(instance_id), "created Node service %d is freed" % instance_id)


func _write_corrupt_save() -> void:
	var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	file.store_string("{not json")
	file.close()


# --- PRECONDITION ---


func test_precondition_existing_registration_is_left_untouched() -> void:
	var existing := Node.new()
	add_child_autofree(existing)
	ServiceRegistry.register_service("existing", existing)
	var bootstrap := _make_bootstrap()

	assert_false(_boot(bootstrap))

	assert_push_error("ServiceRegistry must be empty before boot")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.PRECONDITION)
	assert_eq(ServiceRegistry.get_registered_service_ids(), ["existing"] as Array[String])
	assert_eq(ServiceRegistry.get_port("existing"), existing)
	assert_eq(Journal.factory_calls, 0)
	assert_eq(Journal.entries, [] as Array[String])
	ServiceRegistry.unregister_service("existing")


func test_precondition_rejects_invalid_initial_scenes() -> void:
	var cases := {
		SCENE_DIR + "/missing.tscn": "existing PackedScene",
		"res://test/unit/kernel/test_game_bootstrap.gd": "existing PackedScene",
		OWN_SCENE_PATH: "contains this GameBootstrap",
	}
	for path in cases:
		Journal.reset()
		var bootstrap := _make_bootstrap()
		bootstrap.initial_scene_path = path
		if path == OWN_SCENE_PATH:
			bootstrap.scene_file_path = OWN_SCENE_PATH
		assert_false(_boot(bootstrap), path)
		assert_push_error(cases[path])
		assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.PRECONDITION, path)
		_assert_no_owned_services()
		assert_eq(Journal.factory_calls, 0, path)


# --- RESOLVE ---


func test_resolve_failures_construct_nothing() -> void:
	var cycle_a := ProbeModule.new("cycle_a", ["cycle_b"], {"cycle_a.s": ProbeService})
	var cycle_b := ProbeModule.new("cycle_b", ["cycle_a"], {"cycle_b.s": ProbeService})
	var bad_replacement := ProbeModule.new("alpha", [], {"alpha.a": ProbeService})
	var cases: Array[Dictionary] = [
		{"name": "unknown", "modules": ["gamma", "nope"], "error": "unknown module 'nope'"},
		{"name": "cycle", "modules": ["cycle_a"], "extra": [cycle_a, cycle_b], "error": "dependency cycle: cycle_a -> cycle_b -> cycle_a"},
		{"name": "duplicate", "modules": ["gamma"], "duplicate": [ProbeModule.new("beta")], "error": "duplicate module id 'beta'"},
		{"name": "replacement", "modules": ["gamma"], "replace": [bad_replacement], "error": "must declare exactly the services"},
		{"name": "missing scenes", "modules": ["gamma"], "initial": ENTRY_PATH, "error": "module 'scenes' is not composed"},
	]
	for case in cases:
		Journal.reset()
		var extra: Array[MkitModule] = _probe_modules()
		for module in case.get("extra", []):
			extra.append(module)
		var bootstrap := _make_bootstrap(PackedStringArray(case.modules), extra)
		for module in case.get("duplicate", []):
			bootstrap.duplicate_adds.append(module)
		for module in case.get("replace", []):
			bootstrap.replacements.append(module)
		bootstrap.initial_scene_path = case.get("initial", "")
		assert_false(_boot(bootstrap), case.name)
		assert_push_error(case.error)
		assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.RESOLVE, case.name)
		assert_eq(Journal.factory_calls, 0, "%s: no service constructed" % case.name)
		_assert_no_owned_services()


# --- CREATE ---


func test_create_service_id_conflict_frees_nothing_registers_nothing() -> void:
	var extra := _probe_modules()
	extra.append(ProbeModule.new("delta", ["gamma"], {"beta.b": ProbeService}))
	var bootstrap := _make_bootstrap(["delta"], extra)

	assert_false(_boot(bootstrap))

	assert_push_error("service id 'beta.b' is declared by both 'beta' and 'delta'")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.CREATE)
	assert_eq(Journal.factory_calls, 0, "ids are checked before any factory runs")
	_assert_no_owned_services()


func test_create_mismatch_frees_created_nodes_and_calls_no_hook() -> void:
	var extra := _probe_modules()
	extra.append(MismatchedModule.new("mismatch", ["gamma"], {"mismatch.a": ProbeService}))
	var bootstrap := _make_bootstrap(["mismatch"], extra)

	assert_false(_boot(bootstrap))

	assert_push_error("module 'mismatch' created services")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.CREATE)
	assert_eq(Journal.factory_calls, 4, "core is not a probe; alpha, beta, gamma, mismatch ran")
	assert_eq(Journal.entries, [] as Array[String], "no hook is called")
	_assert_no_owned_services()
	_assert_created_nodes_freed()


func test_create_rejects_instances_of_another_class() -> void:
	var extra := _probe_modules()
	extra.append(WrongClassModule.new("wrong", ["gamma"], {"wrong.s": ProbeService}))
	var bootstrap := _make_bootstrap(["wrong"], extra)

	assert_false(_boot(bootstrap))

	assert_push_error("module 'wrong' service 'wrong.s' is not an instance of")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.CREATE)
	assert_eq(Journal.entries, [] as Array[String])
	_assert_no_owned_services()
	_assert_created_nodes_freed()


# --- INITIALIZE ---


func test_initialize_failure_shuts_down_every_owned_service_once_in_reverse() -> void:
	var modules := _probe_modules()
	(modules[1] as ProbeModule).failing = {"beta.b": ERR_CANT_CREATE}
	var bootstrap := _make_bootstrap(["gamma"], modules)

	assert_false(_boot(bootstrap))

	assert_push_error("service 'beta.b' _on_services_ready() failed")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.INITIALIZE)
	assert_eq(_probe_entries("ready:"), ["ready:alpha.a", "ready:alpha.r", "ready:beta.b"] as Array[String])
	assert_eq(
		_probe_entries("shutdown:"),
		["shutdown:gamma.c", "shutdown:beta.b", "shutdown:alpha.r", "shutdown:alpha.a"] as Array[String],
		"the failing service and the never-initialized gamma.c also get the hook"
	)
	_assert_no_owned_services()
	_assert_created_nodes_freed()
	assert_false(bootstrap.profile_load_attempted)


func test_initialize_hook_without_return_value_fails() -> void:
	var extra := _probe_modules()
	extra.append(ProbeModule.new("silent", ["gamma"], {"silent.s": NoReturnService}))
	var bootstrap := _make_bootstrap(["silent"], extra)

	assert_false(_boot(bootstrap))

	assert_push_error("service 'silent.s' _on_services_ready() returned no Error value")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.INITIALIZE)
	assert_true(Journal.entries.has("shutdown:silent.s"))
	_assert_no_owned_services()


# --- CONTENT / PROFILE / ENTRY ---


func test_content_failure_does_not_read_the_profile() -> void:
	_write_corrupt_save()
	var first := AudioDefinition.new()
	first.audio_id = "sfx.dup"
	var second := AudioDefinition.new()
	second.audio_id = "sfx.dup"
	var database := ResourceDatabase.new()
	database.resources = [first, second]
	var bootstrap := _make_bootstrap()
	bootstrap.resource_databases = [database]
	bootstrap.fail_on_content_errors = true
	bootstrap.load_profile_on_boot = true
	bootstrap.save_path = SAVE_PATH

	assert_false(_boot(bootstrap))

	assert_push_error("Duplicate content id: sfx.dup")
	assert_push_error("failed at CONTENT: content: Duplicate content id: sfx.dup")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.CONTENT)
	assert_false(bootstrap.profile_load_attempted, "profile is not attempted")
	assert_true(bootstrap.content_errors.size() > 0)
	assert_eq(_probe_entries("shutdown:").size(), 4)
	_assert_no_owned_services()


func test_missing_resource_path_aborts_strict_boot_before_profile_or_scene() -> void:
	_write_corrupt_save()
	var missing := SCENE_DIR + "/missing_content.tres"
	var database := ResourceDatabase.new()
	database.database_id = "strict_boot"
	database.resource_paths = [missing]
	var bootstrap := _make_bootstrap(["gamma", "scenes"])
	bootstrap.resource_databases = [database]
	bootstrap.fail_on_content_errors = true
	bootstrap.load_profile_on_boot = true
	bootstrap.save_path = SAVE_PATH
	bootstrap.initial_scene_path = ENTRY_PATH
	var diagnostic := "ResourceDatabase 'strict_boot' resource_paths[0]: failed to load resource '%s'" % missing

	assert_false(_boot(bootstrap))
	assert_push_error("failed at CONTENT: content: " + diagnostic)
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.CONTENT)
	assert_eq(bootstrap.content_errors, [diagnostic] as Array[String])
	assert_eq(bootstrap.boot_errors, ["content: " + diagnostic] as Array[String])
	assert_false(bootstrap.profile_load_attempted)
	assert_eq(_probe_entries("shutdown:").size(), 4)
	_assert_no_owned_services()
	_assert_created_nodes_freed()
	await wait_process_frames(2)
	assert_null(get_tree().current_scene, "strict failure did not enter a scene")


func test_non_strict_boot_reports_resource_error_and_keeps_valid_content() -> void:
	var item := AudioDefinition.new()
	item.audio_id = "sfx.valid"
	var database := ResourceDatabase.new()
	database.database_id = "lenient_boot"
	database.resources = [item]
	database.resource_paths = [SCENE_DIR + "/missing_content.tres"]
	var bootstrap := _make_bootstrap()
	bootstrap.resource_databases = [database]
	bootstrap.fail_on_content_errors = false

	assert_true(_boot(bootstrap))
	assert_push_error("Content validation failed:")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.NONE)
	assert_eq(bootstrap.content_errors.size(), 1)
	assert_string_contains(bootstrap.content_errors[0], "ResourceDatabase 'lenient_boot' resource_paths[0]")
	assert_true(bootstrap.boot_errors.is_empty())
	var content := ServiceRegistry.get_port(ContentService.SERVICE_ID) as ContentService
	assert_eq(content.get_resource(item.audio_id), item)
	assert_false(content.validate_all().success)


func test_null_database_aborts_strict_boot() -> void:
	var bootstrap := _make_bootstrap()
	bootstrap.resource_databases = [null]
	bootstrap.fail_on_content_errors = true
	bootstrap.load_profile_on_boot = true

	assert_false(_boot(bootstrap))
	assert_push_error("failed at CONTENT: content: Resource database is null")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.CONTENT)
	assert_eq(bootstrap.content_errors, ["Resource database is null"] as Array[String])
	assert_false(bootstrap.profile_load_attempted)
	_assert_no_owned_services()


func test_blocked_profile_fails_after_attempting_it() -> void:
	_write_corrupt_save()
	var bootstrap := _make_bootstrap()
	bootstrap.load_profile_on_boot = true
	bootstrap.save_path = SAVE_PATH

	assert_false(_boot(bootstrap))

	assert_push_error("could not be loaded")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.PROFILE)
	assert_true(bootstrap.profile_load_attempted)
	assert_eq(bootstrap.profile_status, "blocked")
	_assert_no_owned_services()


func test_rejected_entry_request_rolls_back_and_keeps_current_scene() -> void:
	var bootstrap := _make_bootstrap(["gamma", "scenes"])
	bootstrap.initial_scene_path = BROKEN_ENTRY_PATH

	assert_false(_boot(bootstrap))

	assert_engine_error("Failed to instantiate scene state")
	assert_push_error("was rejected: instantiate_failed")
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.ENTRY)
	_assert_no_owned_services()
	await wait_process_frames(2)
	assert_null(get_tree().current_scene, "nothing was entered")


func test_success_with_initial_scene_accepts_the_entry_request() -> void:
	var bootstrap := _make_bootstrap(["gamma", "scenes"])
	bootstrap.initial_scene_path = ENTRY_PATH

	assert_true(_boot(bootstrap))

	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.NONE)
	assert_eq(bootstrap.composition, PackedStringArray(["core", "alpha", "beta", "gamma", "scenes"]))
	var expected_owned := PackedStringArray([
		EventService.SERVICE_ID, ContentService.SERVICE_ID, RandomService.SERVICE_ID, IdService.SERVICE_ID,
		SaveService.SERVICE_ID, TimeService.SERVICE_ID, WallClock.SERVICE_ID, ActionService.SERVICE_ID,
		"alpha.a", "alpha.r", "beta.b", "gamma.c", SceneService.SERVICE_ID,
	])
	assert_eq(ServiceRegistry.get_owned_service_ids(), expected_owned, "initialization order follows composition")
	assert_false(ServiceRegistry.has_service(EffectService.SERVICE_ID), "uncomposed modules have no services")
	assert_eq(_probe_entries("shutdown:"), [] as Array[String])
	var scenes := ServiceRegistry.get_port(SceneService.SERVICE_ID) as SceneService
	assert_true(scenes.is_transition_pending(), "entry request accepted, not yet entered")
	await wait_for_signal(scenes.scene_changed, 2.0)
	assert_eq(get_tree().current_scene.name, "BootEntry")


func test_owned_random_and_id_services_close_on_shutdown() -> void:
	var bootstrap := _make_bootstrap()
	assert_true(_boot(bootstrap))
	var random := ServiceRegistry.get_port(RandomService.SERVICE_ID) as RandomService
	var ids := ServiceRegistry.get_port(IdService.SERVICE_ID) as IdService
	assert_not_null(random)
	assert_not_null(ids)
	var local_random := RandomStreams.new(17)
	var local_ids := IdSequence.new()
	random.set_seed(17)
	random.create_stream("profile", 99)
	ids.next_id("item")
	local_ids.next_id("actor")

	assert_true(ServiceRegistry.shutdown_owned_services())
	assert_true(random.is_closed)
	assert_true(ids.is_closed)
	assert_false(local_random.is_closed)
	assert_false(local_ids.is_closed)
	assert_eq(local_ids.next_id("actor"), "actor_2")
	assert_eq(local_random.randf(), RandomStreams.new(17).randf())
	local_random.close()
	local_ids.close()


func test_explicit_shutdown_after_success_releases_owned_and_keeps_others() -> void:
	var bootstrap := _make_bootstrap()
	assert_true(_boot(bootstrap))
	var self_registered := Node.new()
	add_child_autofree(self_registered)
	ServiceRegistry.register_service("ui", self_registered)
	var node_ids: Array[int] = []
	for service_id in ServiceRegistry.get_owned_service_ids():
		var node := ServiceRegistry.get_port(service_id) as Node
		if node != null:
			node_ids.append(node.get_instance_id())

	assert_true(ServiceRegistry.shutdown_owned_services())

	assert_eq(
		_probe_entries("shutdown:"),
		["shutdown:gamma.c", "shutdown:beta.b", "shutdown:alpha.r", "shutdown:alpha.a"] as Array[String]
	)
	for service_id in ["gamma.c", "beta.b", "alpha.a"]:
		var visible: Array = Journal.visible_at_shutdown[service_id]
		assert_true(visible.has("alpha.a") and visible.has("gamma.c") and visible.has(EventService.SERVICE_ID), "%s sees every service during the hook phase" % service_id)
	assert_eq(ServiceRegistry.get_owned_service_ids(), PackedStringArray())
	assert_eq(ServiceRegistry.get_registered_service_ids(), ["ui"] as Array[String])
	for instance_id in node_ids:
		assert_false(is_instance_id_valid(instance_id), "owned Node services are freed")

	Journal.entries = []
	assert_true(ServiceRegistry.shutdown_owned_services(), "second call is a no-op")
	assert_eq(Journal.entries, [] as Array[String])
	ServiceRegistry.unregister_service("ui")


func test_load_profile_on_boot_false_skips_existing_profile_but_applies_save_config() -> void:
	_write_corrupt_save()
	var bootstrap := _make_bootstrap()
	bootstrap.save_path = SAVE_PATH
	bootstrap.save_backup_count = 2
	bootstrap.load_profile_on_boot = false

	assert_true(_boot(bootstrap), "a corrupt profile is not read, so boot succeeds")

	assert_false(bootstrap.profile_load_attempted)
	assert_eq(bootstrap.profile_status, "new")
	var save := ServiceRegistry.get_port(SaveService.SERVICE_ID) as SaveService
	assert_eq(save.save_path, SAVE_PATH)
	assert_eq(save.backup_count, 2)
