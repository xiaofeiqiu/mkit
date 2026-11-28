extends GutTest
## Mkit facade: composed accessors return the registered service; uncomposed ones report the
## missing module and return null; ui() stays optional.

const ACCESSORS := {
	"events": ["core", EventService.SERVICE_ID],
	"content": ["core", ContentService.SERVICE_ID],
	"random": ["core", RandomService.SERVICE_ID],
	"ids": ["core", IdService.SERVICE_ID],
	"time": ["core", TimeService.SERVICE_ID],
	"wall_clock": ["core", WallClock.SERVICE_ID],
	"actions": ["core", ActionService.SERVICE_ID],
	"save": ["core", SaveService.SERVICE_ID],
	"effects": ["effects", EffectService.SERVICE_ID],
	"commands": ["commands", CommandService.SERVICE_ID],
	"scenes": ["scenes", SceneService.SERVICE_ID],
	"pool": ["pool", PoolService.SERVICE_ID],
	"audio": ["audio", AudioService.SERVICE_ID],
	"combat": ["combat", CombatService.SERVICE_ID],
	"progression": ["progression", ProgressionService.SERVICE_ID],
	"loot": ["loot", LootService.SERVICE_ID],
	"death_loot": ["death_loot", DeathLootService.SERVICE_ID],
	"quest": ["quest", QuestService.SERVICE_ID],
	"shop": ["shop", ShopService.SERVICE_ID],
	"dialogue": ["dialogue", DialogueService.SERVICE_ID],
	"world": ["world", WorldService.SERVICE_ID],
}


func after_each() -> void:
	assert_true(ServiceRegistry.clear())


func test_every_accessor_returns_the_composed_service() -> void:
	var bootstrap := IntTestHelpers.make_bootstrap()
	bootstrap.load_profile_on_boot = false
	add_child_autofree(bootstrap)
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.NONE)
	for accessor in ACCESSORS:
		var service_id: String = ACCESSORS[accessor][1]
		assert_not_null(_access(accessor), accessor)
		assert_eq(_access(accessor), ServiceRegistry.get_port(service_id), accessor)


func test_uncomposed_accessors_report_the_module_and_return_null() -> void:
	for accessor in ACCESSORS:
		assert_null(_access(accessor), accessor)
		assert_push_error("Mkit.%s(): module '%s' is not composed" % [accessor, ACCESSORS[accessor][0]])


func test_ids_accessor_uses_the_core_id_service() -> void:
	var ids := IdService.new()
	ServiceRegistry.register_service(IdService.SERVICE_ID, ids)
	assert_eq(Mkit.ids(), ids)
	assert_eq(Mkit.ids().next_id("pet"), "pet_1")


func test_ui_is_optional_and_self_registered() -> void:
	assert_null(Mkit.ui(), "no error when no UIManager is in the scene")
	var ui := UIManager.new()
	add_child_autofree(ui)
	assert_eq(Mkit.ui(), ui)
	remove_child(ui)
	assert_null(Mkit.ui(), "UIManager unregisters itself when it leaves the tree")
	add_child(ui)
	assert_eq(Mkit.ui(), ui)


# Accessors are static; an instance lets the test call them by name.
func _access(accessor: String) -> Object:
	return Mkit.new().call(accessor)
