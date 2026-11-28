extends GutTest
## Every built-in module boots on its own (dependencies are added automatically), and composing
## all of them yields the former ModuleBootstrap service set plus ids and wall_clock.

const FORMER_MODULE_BOOTSTRAP_SERVICES := [
	"events", "content", "random", "time", "actions", "effects", "commands", "scenes", "pool",
	"save", "audio", "combat", "progression", "quest", "shop", "dialogue", "world", "loot",
	"death_loot",
]


func after_each() -> void:
	IntTestHelpers.cleanup_service_registry()


func _boot(modules: PackedStringArray) -> GameBootstrap:
	var bootstrap := IntTestHelpers.make_bootstrap(modules)
	bootstrap.load_profile_on_boot = false
	add_child_autofree(bootstrap)
	return bootstrap


func test_each_builtin_module_boots_alone() -> void:
	for module_id in IntTestHelpers.ALL_BUILTIN_MODULES:
		var bootstrap := _boot([module_id])
		assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.NONE, module_id)
		assert_true(bootstrap.composition.has(module_id), module_id)
		assert_true(ServiceRegistry.has_service(module_id), "%s provides its service" % module_id)
		assert_true(ServiceRegistry.shutdown_owned_services(), module_id)
		assert_eq(ServiceRegistry.get_registered_service_ids(), [] as Array[String], module_id)


func test_dependencies_are_completed_and_uncomposed_services_are_absent() -> void:
	var bootstrap := _boot(["world"])
	assert_eq(bootstrap.composition, PackedStringArray(["core", "audio", "effects", "loot", "scenes", "world"]))
	for absent in ["combat", "quest", "shop", "dialogue", "commands", "pool", "death_loot", "progression"]:
		assert_false(ServiceRegistry.has_service(absent), "%s is not composed" % absent)


func test_all_builtin_modules_yield_the_former_service_set_plus_new_core_services() -> void:
	_boot(IntTestHelpers.ALL_BUILTIN_MODULES)
	var expected: Array = FORMER_MODULE_BOOTSTRAP_SERVICES.duplicate()
	expected.append("ids")
	expected.append("wall_clock")
	expected.sort()
	var owned := Array(ServiceRegistry.get_owned_service_ids())
	owned.sort()
	assert_eq(owned, expected)
