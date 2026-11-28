extends GutTest
## Lifecycle hooks of the services with external effects: _on_services_shutdown() is safe before
## initialization, after it, and when called twice, and it undoes every subscription, signal
## connection and save scope the service created.

var events: EventService
var content: ContentService
var save: SaveService
var scenes: SceneService
var time: TimeService


func before_each() -> void:
	events = EventService.new()
	content = ContentService.new()
	save = SaveService.new()
	scenes = SceneService.new()
	time = TimeService.new()
	for node in [events, content, save, scenes]:
		add_child_autofree(node)
	ServiceRegistry.register_service(EventService.SERVICE_ID, events)
	ServiceRegistry.register_service(ContentService.SERVICE_ID, content)
	ServiceRegistry.register_service(SaveService.SERVICE_ID, save)
	ServiceRegistry.register_service(SceneService.SERVICE_ID, scenes)
	ServiceRegistry.register_service(TimeService.SERVICE_ID, time)
	ServiceRegistry.register_service(EffectService.SERVICE_ID, EffectService.new())


func after_each() -> void:
	assert_true(ServiceRegistry.clear())


func test_event_service_shutdown_clears_subscriptions() -> void:
	# A pre-initialization shutdown is safe and irreversible for that instance.
	var unused := EventService.new()
	add_child_autofree(unused)
	unused._on_services_shutdown()
	unused._on_services_shutdown()
	assert_eq(unused.get_subscription_count(), 0)
	unused.subscribe("x", _noop)
	assert_push_error("EventService: service is closed")
	events.subscribe("x", _noop)
	events.subscribe(EventService.ANY_EVENT, _noop)
	events.emit_event("x")
	assert_eq(events.get_subscription_count(), 2)
	events._on_services_shutdown()
	events._on_services_shutdown()
	assert_eq(events.get_subscription_count(), 0)
	assert_eq(events.recent_events.size(), 0)


func test_quest_service_hooks() -> void:
	var quest := QuestService.new()
	add_child_autofree(quest)
	quest._on_services_shutdown()
	assert_eq(events.get_subscription_count(), 0, "uninitialized: nothing to undo")

	assert_eq(quest._on_services_ready(), OK)
	assert_true(events.is_subscribed(EventService.ANY_EVENT, quest.notify_event))
	assert_true(events.is_subscribed(CombatEvents.ENTITY_DIED, quest._on_entity_died))

	quest._on_services_shutdown()
	quest._on_services_shutdown()
	assert_eq(events.get_subscription_count(), 0)


func test_quest_service_reports_missing_required_dependency() -> void:
	ServiceRegistry.unregister_service(EffectService.SERVICE_ID)
	var quest := QuestService.new()
	add_child_autofree(quest)
	assert_eq(quest._on_services_ready(), ERR_UNCONFIGURED)
	assert_push_error("Mkit.effects(): module 'effects' is not composed")
	quest._on_services_shutdown()


func test_death_loot_service_hooks() -> void:
	var death_loot := DeathLootService.new()
	add_child_autofree(death_loot)
	death_loot._on_services_shutdown()

	assert_eq(death_loot._on_services_ready(), OK)
	assert_eq(death_loot._on_services_ready(), OK, "initializing twice does not subscribe twice")
	assert_eq(events.get_subscription_count(), 1)

	death_loot._on_services_shutdown()
	death_loot._on_services_shutdown()
	assert_eq(events.get_subscription_count(), 0)


func test_world_service_hooks() -> void:
	var world := WorldService.new()
	add_child_autofree(world)
	world._on_services_shutdown()
	assert_false(save.get_registered_scope_snapshot().has("world.zone"))

	assert_eq(world._on_services_ready(), OK)
	assert_true(save.get_registered_scope_snapshot().has("world.zone"))
	assert_true(scenes.scene_changed.is_connected(world._on_scene_changed))

	world._on_services_shutdown()
	world._on_services_shutdown()
	assert_false(save.get_registered_scope_snapshot().has("world.zone"), "save scope unregistered")
	assert_false(scenes.scene_changed.is_connected(world._on_scene_changed), "scene_changed disconnected")
	assert_null(world.scene_router)


func test_action_service_hooks() -> void:
	var actions := ActionService.new()
	add_child_autofree(actions)
	actions._on_services_shutdown()

	assert_eq(actions._on_services_ready(), OK)
	var action := GameAction.new()
	actions.start_action(action, ActionContext.new())
	assert_true(action.cancelled.is_connected(actions._on_action_cancelled))

	actions._on_services_shutdown()
	actions._on_services_shutdown()
	assert_false(action.cancelled.is_connected(actions._on_action_cancelled))
	assert_eq(actions.active_actions.size(), 0)
	assert_false(action.cancelled_flag, "shutdown does not run cancel effects")


func test_scene_service_hooks_disconnect_from_the_tree() -> void:
	scenes._on_services_shutdown()
	scenes._on_services_shutdown()
	assert_false(get_tree().scene_changed.is_connected(scenes._on_tree_scene_changed))
	assert_false(get_tree().process_frame.is_connected(scenes._on_tree_process_frame))


func _noop(_event: DomainEvent) -> void:
	pass
