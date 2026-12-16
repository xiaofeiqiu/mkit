extends GutTest
## Service lifecycle with every built-in module composed: no subscription or save scope survives
## shutdown, the business scene leaves the tree while services are still alive, and explicit
## shutdown is refused while a native scene change cannot be cancelled.

const WORK_DIR := "user://tests/service_lifecycle"
const BUSINESS_SCENE := WORK_DIR + "/business.tscn"
const BUSINESS_SCRIPT := WORK_DIR + "/business.gd"
const BUSINESS_SOURCE := """extends Node

func _ready() -> void:
	get_tree().get_meta("lifecycle_log").append("ready")


func _exit_tree() -> void:
	var events := Mkit.events()
	var quest := Mkit.quest()
	var alive := events != null and quest != null and is_instance_valid(events)
	var not_shut_down := alive and events.is_subscribed(EventService.ANY_EVENT, quest.notify_event)
	get_tree().get_meta("lifecycle_log").append("exit:alive=%s:not_shut_down=%s" % [alive, not_shut_down])
"""


## Initialized right after core, so it receives its shutdown hook after every non-core service.
class ProbeService:
	extends Node
	static var report: Dictionary = {}

	func _on_services_ready() -> Error:
		var events := ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService
		var save := ServiceRegistry.get_port(SaveService.SERVICE_ID) as SaveService
		report["subscriptions_at_ready"] = events.get_subscription_count()
		report["scopes_at_ready"] = save.get_registered_scope_snapshot()
		return OK

	func _on_services_shutdown() -> void:
		var events := ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService
		var save := ServiceRegistry.get_port(SaveService.SERVICE_ID) as SaveService
		report["subscriptions_at_shutdown"] = events.get_subscription_count()
		report["scopes_at_shutdown"] = save.get_registered_scope_snapshot()


func before_all() -> void:
	DirAccess.make_dir_recursive_absolute(WORK_DIR)
	var script := GDScript.new()
	script.source_code = BUSINESS_SOURCE
	ResourceSaver.save(script, BUSINESS_SCRIPT)
	var root := Node.new()
	root.name = "BusinessScene"
	root.set_script(load(BUSINESS_SCRIPT))
	var packed := PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, BUSINESS_SCENE)
	root.free()


func after_all() -> void:
	DirAccess.remove_absolute(BUSINESS_SCENE)
	DirAccess.remove_absolute(BUSINESS_SCRIPT)


func before_each() -> void:
	ProbeService.report = {}
	get_tree().set_meta("lifecycle_log", [])


func after_each() -> void:
	IntTestHelpers.cleanup_service_registry()
	get_tree().unload_current_scene()
	get_tree().remove_meta("lifecycle_log")


func _boot(initial_scene := "") -> IntTestHelpers.ModulesBootstrap:
	var modules := PackedStringArray(["probe"])
	modules.append_array(IntTestHelpers.ALL_BUILTIN_MODULES)
	var bootstrap := IntTestHelpers.make_bootstrap(modules)
	bootstrap.extra_modules = [MkitModule.define("probe", [], {"probe": ProbeService})]
	bootstrap.initial_scene_path = initial_scene
	bootstrap.load_profile_on_boot = false
	add_child_autofree(bootstrap)
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.NONE, "boot succeeds")
	return bootstrap


func test_shutdown_leaves_no_subscription_or_save_scope_behind() -> void:
	var bootstrap := _boot()
	assert_eq(bootstrap.composition[0], "core")
	assert_eq(bootstrap.composition[1], "probe", "the probe initializes first after core")
	var events := ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService
	assert_true(events.get_subscription_count() > ProbeService.report["subscriptions_at_ready"], "modules subscribed")

	assert_true(ServiceRegistry.shutdown_owned_services())

	assert_eq(ProbeService.report["subscriptions_at_shutdown"], ProbeService.report["subscriptions_at_ready"])
	assert_eq(ProbeService.report["scopes_at_shutdown"], ProbeService.report["scopes_at_ready"])
	assert_eq(ServiceRegistry.get_owned_service_ids(), PackedStringArray())


func test_business_scene_leaves_the_tree_before_services_shut_down() -> void:
	_boot(BUSINESS_SCENE)
	var scenes := ServiceRegistry.get_port(SceneService.SERVICE_ID) as SceneService
	await wait_for_signal(scenes.scene_changed, 2.0)
	var scene_id := get_tree().current_scene.get_instance_id()

	assert_true(ServiceRegistry.shutdown_owned_services())

	var log: Array = get_tree().get_meta("lifecycle_log")
	assert_eq(log, ["ready", "exit:alive=true:not_shut_down=true"], "the scene exits while services are intact")
	assert_false(is_instance_id_valid(scene_id), "the business scene is freed")
	assert_null(get_tree().current_scene)
	await wait_process_frames(3)
	assert_eq(get_tree().get_meta("lifecycle_log").size(), 2, "nothing enters after shutdown")


func test_shutdown_is_refused_while_a_native_change_cannot_be_cancelled() -> void:
	_boot(BUSINESS_SCENE)
	var scenes := ServiceRegistry.get_port(SceneService.SERVICE_ID) as SceneService
	var outcome := {}
	_try_shutdown_after_native_call.call_deferred(outcome)

	await wait_for_signal(scenes.scene_changed, 2.0)

	assert_eq(outcome.get("result"), false, "shutdown was refused while the change was in flight")
	assert_push_error("native scene change to %s is in progress and cannot be cancelled" % BUSINESS_SCENE)
	assert_eq(outcome.get("owned"), ServiceRegistry.get_owned_service_ids(), "nothing changed")
	assert_eq(get_tree().current_scene.name, "BusinessScene", "the scene entered with services alive")
	assert_true(ServiceRegistry.shutdown_owned_services(), "shutdown succeeds after entry is confirmed")


func test_shutdown_before_the_native_call_cancels_the_entry() -> void:
	_boot(BUSINESS_SCENE)

	assert_true(ServiceRegistry.shutdown_owned_services())

	await wait_process_frames(3)
	assert_null(get_tree().current_scene)
	assert_eq(get_tree().get_meta("lifecycle_log"), [], "the cancelled scene never ran")


func _try_shutdown_after_native_call(outcome: Dictionary) -> void:
	outcome["result"] = ServiceRegistry.shutdown_owned_services()
	outcome["owned"] = ServiceRegistry.get_owned_service_ids()


func test_registry_shutdown_and_clear_refuse_full_nested_event_publication() -> void:
	_boot()
	var events := ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService
	var nonowned := Node.new()
	add_child_autofree(nonowned)
	assert_true(ServiceRegistry.register_service("m0.5.nonowned", nonowned))
	var idle := EventService.new()
	add_child_autofree(idle)
	var delivered: Array[String] = []
	var observe := func(stage: String) -> void:
		delivered.append(stage)
		assert_true(events.is_publishing())
		assert_false(idle.is_publishing())
		_assert_shutdown_refused_during_publication(events, false)
		_assert_shutdown_refused_during_publication(events, true)
		assert_true(events.is_publishing())
	events.domain_event_emitted.connect(func(event: DomainEvent) -> void:
		observe.call("signal:" + event.event_type)
	)
	events.subscribe("m0.5.outer", func(_event: DomainEvent) -> void:
		observe.call("outer_before")
		events.emit_event("m0.5.inner")
		observe.call("outer_after")
	)
	events.subscribe("m0.5.inner", func(_event: DomainEvent) -> void:
		observe.call("inner")
	)
	events.subscribe(EventService.ANY_EVENT, func(event: DomainEvent) -> void:
		observe.call("wildcard:" + event.event_type)
	)
	assert_false(events.is_publishing())
	events.emit_event("m0.5.outer")
	assert_eq(delivered, ["signal:m0.5.outer", "outer_before", "signal:m0.5.inner", "inner",
		"wildcard:m0.5.inner", "outer_after", "wildcard:m0.5.outer"] as Array[String])
	assert_false(events.is_publishing())
	assert_false(idle.is_publishing())
	var event_node_id := events.get_instance_id()
	assert_true(ServiceRegistry.shutdown_owned_services())
	assert_false(is_instance_id_valid(event_node_id))
	assert_same(ServiceRegistry.get_port("m0.5.nonowned"), nonowned)
	assert_true(ServiceRegistry.clear())
	assert_false(ServiceRegistry.has_service("m0.5.nonowned"))


func _assert_shutdown_refused_during_publication(events: EventService, clear_all: bool) -> void:
	var owned := ServiceRegistry.get_owned_service_ids()
	var registered := ServiceRegistry.get_registered_service_ids()
	var objects: Dictionary = {}
	for id in registered:
		objects[id] = ServiceRegistry.get_port(id)
	var subscriptions := events.get_subscription_count()
	var recent := events.recent_events.duplicate()
	var parent := events.get_parent()
	var result: bool = ServiceRegistry.clear() if clear_all else ServiceRegistry.shutdown_owned_services()
	assert_false(result)
	assert_push_error("events: event publication is in progress")
	assert_eq(ServiceRegistry.get_owned_service_ids(), owned)
	assert_eq(ServiceRegistry.get_registered_service_ids(), registered)
	for id in registered:
		assert_same(ServiceRegistry.get_port(id), objects[id])
	assert_eq(events.get_subscription_count(), subscriptions)
	assert_eq(events.recent_events, recent)
	assert_same(events.get_parent(), parent)


func test_simulation_event_and_rng_id_state_are_isolated_from_composed_application() -> void:
	_boot()
	var app_events := ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService
	var app_random := ServiceRegistry.get_port(RandomService.SERVICE_ID) as RandomService
	var app_ids := ServiceRegistry.get_port(IdService.SERVICE_ID) as IdService
	app_random.set_seed(41)
	app_random.create_stream("loot", 42).randi()
	app_ids.next_id("actor")
	var app_rng_before := app_random.to_save_data()
	var app_ids_before := app_ids.to_save_data()
	var app_default_before: int = app_random.rng.state
	var app_history := app_events.recent_events.duplicate()
	var delivered: Array[DomainEvent] = []
	app_events.subscribe(EventService.ANY_EVENT, func(event: DomainEvent) -> void: delivered.append(event))
	var sim := Simulation.new(41)
	var local: Array[DomainEvent] = []
	sim.events.subscribe("m0.5.local", func(event: DomainEvent) -> void: local.append(event))
	sim.random.create_stream("loot", 42).randi()
	sim.random.randf()
	assert_eq(sim.ids.next_id("actor"), "actor_1")
	sim.clock.at(5, func() -> void: sim.events.emit_event("m0.5.local"))
	sim.clock.advance(10)
	assert_eq(local.size(), 1)
	assert_eq(local[0].payload["sim_time_ms"], 5)
	assert_true(delivered.is_empty())
	assert_eq(app_events.recent_events, app_history)
	sim.dispose()
	assert_eq(app_random.to_save_data(), app_rng_before)
	assert_eq(app_random.rng.state, app_default_before)
	assert_eq(app_ids.to_save_data(), app_ids_before)
	assert_true(ServiceRegistry.shutdown_owned_services())
