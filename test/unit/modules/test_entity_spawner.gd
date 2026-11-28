extends GutTest


const STATS_SCENE_PATH := "res://test/unit/modules/tmp_entity_spawner_stats_probe.tscn"
const COMMAND_SCENE_PATH := "res://test/unit/modules/tmp_entity_spawner_command_probe.tscn"


class StubContent:
	extends ContentService
	var _defs: Dictionary = {}

	func get_resource(id: String) -> Resource:
		return _defs.get(id, null)


func _make_def(id: String, scene: String = "") -> EntityDefinition:
	var d := EntityDefinition.new()
	d.entity_definition_id = id
	d.scene_path = scene
	d.base_stats = {}
	d.starting_ability_ids = []
	d.tags = []
	d.default_faction = "neutral"
	return d


var spawner: EntitySpawner
var content: StubContent
var parent_node: Node


func before_each() -> void:
	content = StubContent.new()
	add_child_autofree(content)
	ServiceRegistry.register_service("content", content)
	spawner = EntitySpawner.new()
	add_child_autofree(spawner)
	spawner._ready()
	parent_node = Node.new()
	add_child_autofree(parent_node)


func after_each() -> void:
	_remove_file(STATS_SCENE_PATH)
	_remove_file("%s.uid" % STATS_SCENE_PATH)
	_remove_file(COMMAND_SCENE_PATH)
	_remove_file("%s.uid" % COMMAND_SCENE_PATH)
	ServiceRegistry.clear()


# --- spawn_entity failure paths ---


func test_tc_es_01_empty_definition_id_emits_spawn_failed() -> void:
	watch_signals(spawner)
	var result := spawner.spawn_entity("", parent_node)
	assert_null(result)
	assert_signal_emitted_with_parameters(
		spawner, "entity_spawn_failed", ["", "empty_definition_id"]
	)


func test_tc_es_02_null_parent_emits_spawn_failed() -> void:
	content._defs["slime"] = _make_def("slime")
	watch_signals(spawner)
	var result := spawner.spawn_entity("slime", null)
	assert_null(result)
	assert_signal_emitted_with_parameters(
		spawner, "entity_spawn_failed", ["slime", "missing_parent"]
	)


func test_tc_es_03_missing_definition_emits_spawn_failed() -> void:
	watch_signals(spawner)
	var result := spawner.spawn_entity("ghost", parent_node)
	assert_null(result)
	assert_signal_emitted_with_parameters(
		spawner, "entity_spawn_failed", ["ghost", "missing_definition"]
	)


func test_tc_es_04_empty_scene_path_emits_spawn_failed() -> void:
	content._defs["hollow"] = _make_def("hollow", "")
	watch_signals(spawner)
	var result := spawner.spawn_entity("hollow", parent_node)
	assert_null(result)
	assert_signal_emitted_with_parameters(
		spawner, "entity_spawn_failed", ["hollow", "missing_scene_path"]
	)


func test_tc_es_05_missing_content_service_emits_spawn_failed() -> void:
	ServiceRegistry.unregister_service("content")
	watch_signals(spawner)
	var result := spawner.spawn_entity("anything", parent_node)
	assert_null(result)
	assert_signal_emitted(spawner, "entity_spawn_failed")


func test_tc_es_06_spawned_definition_base_stats_are_save_baseline() -> void:
	_save_stats_scene()
	var definition := _make_def("stat_entity", STATS_SCENE_PATH)
	definition.base_stats = {"max_hp": 44.0, "attack_power": 12.0}
	content._defs["stat_entity"] = definition
	var entity := spawner.spawn_entity("stat_entity", parent_node)
	assert_not_null(entity)
	var stats := entity.get_node("Components/StatsComponent") as StatsComponent
	assert_eq(stats.get_stat_value("max_hp"), 44.0)
	assert_eq(stats.get_stat_value("attack_power"), 12.0)
	var data := stats.to_save_data()
	assert_true((data["base_overrides"] as Dictionary).is_empty())


func test_tc_es_07_spawned_command_receiver_tracks_runtime_identity() -> void:
	_save_command_scene()
	var router := CommandService.new()
	add_child_autofree(router)
	ServiceRegistry.register_service("commands", router)
	var definition := _make_def("command_entity", COMMAND_SCENE_PATH)
	content._defs["command_entity"] = definition
	var entity := spawner.spawn_entity("command_entity", parent_node, Vector2.ZERO, "runtime.command.001")
	assert_not_null(entity)
	var identity := entity.get_node("EntityIdentity") as EntityIdentity
	var receiver := entity.get_node("CommandReceiver") as CommandReceiver
	assert_eq(identity.entity_id, "runtime.command.001")
	assert_eq(receiver.receiver_id, identity.entity_id)
	assert_true(router._receivers.has(identity.entity_id))
	assert_false(router._receivers.has("scene.command.static"))


func test_tc_es_08_spawned_entity_without_abilities_does_not_require_ability_controller() -> void:
	_save_stats_scene()
	var definition := _make_def("plain_entity", STATS_SCENE_PATH)
	content._defs["plain_entity"] = definition
	var entity := spawner.spawn_entity("plain_entity", parent_node)
	assert_not_null(entity)
	assert_false(entity.has_node("Controllers/AbilityController"))


func _save_stats_scene() -> void:
	var entity := EntityRoot.new()
	entity.name = "StatsEntity"
	var identity := EntityIdentity.new()
	identity.name = "EntityIdentity"
	entity.add_child(identity)
	var components := Node.new()
	components.name = "Components"
	entity.add_child(components)
	var stats := StatsComponent.new()
	stats.name = "StatsComponent"
	components.add_child(stats)
	_assign_owner(entity, entity)
	var scene := PackedScene.new()
	assert_eq(scene.pack(entity), OK)
	assert_eq(ResourceSaver.save(scene, STATS_SCENE_PATH), OK)
	entity.free()


func _save_command_scene() -> void:
	var entity := EntityRoot.new()
	entity.name = "CommandEntity"
	var identity := EntityIdentity.new()
	identity.name = "EntityIdentity"
	identity.entity_id = "scene.command.static"
	entity.add_child(identity)
	var receiver := CommandReceiver.new()
	receiver.name = "CommandReceiver"
	receiver.receiver_id = "scene.command.static"
	entity.add_child(receiver)
	_assign_owner(entity, entity)
	var scene := PackedScene.new()
	assert_eq(scene.pack(entity), OK)
	assert_eq(ResourceSaver.save(scene, COMMAND_SCENE_PATH), OK)
	entity.free()


func _assign_owner(node: Node, owner_node: Node) -> void:
	for child in node.get_children():
		child.owner = owner_node
		_assign_owner(child, owner_node)


func _remove_file(path: String) -> void:
	if not FileAccess.file_exists(path):
		return
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


const SPAWN_PROBE_PATH := "res://test/support/m0_3_spawn_probe.tscn"
const SpawnProbe = preload("res://test/support/m0_3_spawn_probe.gd")


class ProbeRouter extends CommandService:
	var registrations: Array[String] = []

	func register_receiver(id: String, receiver: CommandReceiver) -> bool:
		registrations.append(id)
		return super.register_receiver(id, receiver)


func _register_probe_content() -> ProbeRouter:
	for id in ["scene.grant", "def.a", "def.b", "def.close", "scene.close_controller", "scene.queue_controller",
			"def.close_controller", "def.queue_controller", "def.close_parent"]:
		var ability := AbilityDefinition.new()
		ability.ability_id = id
		content._defs[id] = ability
	var router := ProbeRouter.new()
	add_child_autofree(router)
	ServiceRegistry.register_service("commands", router)
	return router


func _assert_not_admitted(observation: Dictionary) -> void:
	assert_eq(observation, {
		"finalize": false, "ready": false, "direct": false, "routed": false, "cast": false,
		"detach": false, "history": 0, "registered": false,
	})


func test_external_spawn_initial_enter_sees_complete_inputs() -> void:
	var router := _register_probe_content()
	var def := _make_def("probe", SPAWN_PROBE_PATH)
	def.base_stats = {"attack_power": 37.0}
	def.starting_ability_ids = ["def.a", "def.b"]
	content._defs["probe"] = def
	var transformed := Node2D.new()
	transformed.position = Vector2(120, -50)
	transformed.rotation = 0.3
	transformed.scale = Vector2(2, 1.5)
	parent_node.add_child(transformed)
	watch_signals(spawner)
	var trace: Array = []
	transformed.set_meta("spawn_trace", trace)
	var target := Vector2(52, 81)
	var entity := spawner.spawn_entity("probe", transformed, target, "probe.runtime") as SpawnProbe
	assert_not_null(entity)
	if entity == null:
		return
	assert_true(entity.is_runtime_ready())
	assert_eq(entity.initial_enter_count, 1)
	assert_eq(trace, ["grant:scene.grant", "grant:def.a", "grant:def.b", "enter"])
	assert_eq(router.registrations, ["probe.runtime"])
	assert_almost_eq(entity.entered_position.x, target.x, 0.001)
	assert_almost_eq(entity.entered_position.y, target.y, 0.001)
	assert_eq(entity.entered_attack, 37.0)
	assert_eq(entity.entered_abilities, ["def.a", "def.b", "scene.grant"])
	assert_eq(entity.grant_observations.size(), 3)
	for observation in entity.grant_observations:
		_assert_not_admitted(observation)
	_assert_not_admitted(entity.entry_admission)
	assert_eq(router._receivers.get("probe.runtime"), entity.get_command_receiver_node())
	assert_signal_emit_count(spawner, "entity_spawned", 1)
	assert_signal_not_emitted(spawner, "entity_spawn_failed")
	assert_true(entity.finalize_runtime())
	assert_eq(entity.initial_enter_count, 1)
	assert_eq(router.registrations, ["probe.runtime"])


func test_scene_authored_grant_cannot_detach_before_root_ready() -> void:
	var router := _register_probe_content()
	var entity := (load(SPAWN_PROBE_PATH) as PackedScene).instantiate() as SpawnProbe
	parent_node.add_child(entity)
	assert_true(entity.is_runtime_ready())
	assert_eq(entity.initial_enter_count, 1)
	assert_eq(entity.grant_observations.size(), 1)
	_assert_not_admitted(entity.grant_observations[0])
	_assert_not_admitted(entity.entry_admission)
	assert_eq(router._receivers.get("probe.static"), entity.get_command_receiver_node())


func test_spawn_failure_does_not_publish_partial_ability_grants_or_route() -> void:
	var router := _register_probe_content()
	var def := _make_def("probe", SPAWN_PROBE_PATH)
	def.starting_ability_ids = ["def.a", "def.missing"]
	content._defs["probe"] = def
	watch_signals(spawner)
	assert_null(spawner.spawn_entity("probe", parent_node, Vector2.ZERO, "probe.failed"))
	assert_eq(parent_node.get_child_count(), 0)
	assert_false(router._receivers.has("probe.failed"))
	assert_signal_emit_count(spawner, "entity_spawn_failed", 1)
	assert_signal_not_emitted(spawner, "entity_spawned")


func test_queue_free_during_grant_does_not_publish_or_leave_entity() -> void:
	var router := _register_probe_content()
	var def := _make_def("probe", SPAWN_PROBE_PATH)
	def.starting_ability_ids = ["def.close", "def.b"]
	content._defs["probe"] = def
	watch_signals(spawner)
	assert_null(spawner.spawn_entity("probe", parent_node, Vector2.ZERO, "probe.closed"))
	assert_eq(parent_node.get_child_count(), 0)
	assert_false(router._receivers.has("probe.closed"))
	assert_signal_emit_count(spawner, "entity_spawn_failed", 1)
	assert_signal_not_emitted(spawner, "entity_spawned")


func test_off_tree_parent_rejected_without_attaching_candidate() -> void:
	var detached := Node.new()
	autofree(detached)
	content._defs["probe"] = _make_def("probe", SPAWN_PROBE_PATH)
	watch_signals(spawner)
	assert_null(spawner.spawn_entity("probe", detached))
	assert_eq(detached.get_child_count(), 0)
	assert_signal_emitted_with_parameters(spawner, "entity_spawn_failed", ["probe", "parent_not_live"])
	assert_signal_not_emitted(spawner, "entity_spawned")


func _assert_no_spawn_publication(router: ProbeRouter, runtime_id: String) -> void:
	assert_false(router._receivers.has(runtime_id))
	assert_false(router.registrations.has(runtime_id), "No transient route publication")
	assert_signal_emit_count(spawner, "entity_spawn_failed", 1)
	assert_signal_not_emitted(spawner, "entity_spawned")


func test_scene_grant_interrupted_by_controller_close_or_queue_free() -> void:
	var router := _register_probe_content()
	for first in ["scene.close_controller", "scene.queue_controller"]:
		var entity := (load(SPAWN_PROBE_PATH) as PackedScene).instantiate() as SpawnProbe
		var controller := entity.get_controller("AbilityController") as AbilityController
		controller.starting_ability_ids = [first, "scene.grant"]
		var trace: Array = []
		parent_node.set_meta("spawn_trace", trace)
		parent_node.add_child(entity)
		assert_eq(trace, ["grant:" + first])
		assert_false(controller.has_ability("scene.grant"))
		assert_false(entity.is_runtime_ready())
		assert_eq(entity.initial_enter_count, 0)
		assert_null(entity.get_state_machine())
		assert_false(entity.finalize_runtime())
		assert_false(router.registrations.has("probe.static"))
		assert_false(router._receivers.has("probe.static"))
		assert_true(entity.prepare_for_detach())
		parent_node.remove_child(entity)
		entity.free()


func test_definition_grant_interrupted_by_controller_close_or_queue_free() -> void:
	var router := _register_probe_content()
	watch_signals(spawner)
	for first in ["def.close_controller", "def.queue_controller"]:
		var def := _make_def("probe", SPAWN_PROBE_PATH)
		def.starting_ability_ids = [first, "def.b"]
		content._defs["probe"] = def
		var trace: Array = []
		parent_node.set_meta("spawn_trace", trace)
		assert_null(spawner.spawn_entity("probe", parent_node, Vector2.ZERO, first))
		assert_eq(trace, ["grant:scene.grant", "grant:" + first])
		assert_eq(parent_node.get_child_count(), 0)
		assert_false(router.registrations.has(first))
		assert_false(router._receivers.has(first))
	assert_signal_emit_count(spawner, "entity_spawn_failed", 2)
	assert_signal_not_emitted(spawner, "entity_spawned")


func test_parent_runtime_closes_during_definition_grant() -> void:
	var router := _register_probe_content()
	var parent_entity := EntityRoot.new()
	parent_node.add_child(parent_entity)
	var trace: Array = []
	parent_entity.set_meta("spawn_trace", trace)
	var def := _make_def("probe", SPAWN_PROBE_PATH)
	def.starting_ability_ids = ["def.close_parent", "def.b"]
	content._defs["probe"] = def
	watch_signals(spawner)
	assert_null(spawner.spawn_entity("probe", parent_entity, Vector2.ZERO, "probe.parent_closed"))
	assert_true(parent_entity.is_runtime_closing())
	assert_false(parent_entity.is_queued_for_deletion())
	assert_eq(trace, ["grant:scene.grant", "grant:def.close_parent"])
	assert_eq(parent_entity.get_child_count(), 0)
	_assert_no_spawn_publication(router, "probe.parent_closed")


func test_parent_runtime_closes_during_initial_enter() -> void:
	var router := _register_probe_content()
	var parent_entity := EntityRoot.new()
	parent_node.add_child(parent_entity)
	var trace: Array = []
	parent_entity.set_meta("spawn_trace", trace)
	parent_entity.set_meta("close_parent_on_enter", true)
	var def := _make_def("probe", SPAWN_PROBE_PATH)
	def.starting_ability_ids = ["def.a", "def.b"]
	content._defs["probe"] = def
	watch_signals(spawner)
	assert_null(spawner.spawn_entity("probe", parent_entity, Vector2.ZERO, "probe.enter_parent_closed"))
	assert_eq(trace, ["grant:scene.grant", "grant:def.a", "grant:def.b", "enter"])
	assert_true(parent_entity.is_runtime_closing())
	assert_false(parent_entity.is_queued_for_deletion())
	assert_eq(parent_entity.get_child_count(), 0)
	_assert_no_spawn_publication(router, "probe.enter_parent_closed")


func test_external_assembly_scope_rejects_nested_entry_and_releases_hold_on_failure() -> void:
	var candidate := EntityRoot.new()
	autofree(candidate)
	var assembly := func() -> bool:
		assert_false(candidate.initialize_external_runtime(func(): return true))
		assert_false(candidate.finalize_runtime())
		parent_node.add_child(candidate)
		assert_true(candidate.is_runtime_initializing())
		assert_false(candidate.finalize_runtime())
		assert_false(candidate.prepare_for_detach())
		return false
	assert_false(candidate.initialize_external_runtime(assembly))
	assert_false(candidate.is_runtime_ready())
	assert_false(candidate.finalize_runtime())
	assert_true(candidate.prepare_for_detach(), "Assembly hold must be released on failure")
	parent_node.remove_child(candidate)
	parent_node.add_child(candidate)
	assert_true(candidate.is_runtime_ready(), "Next activation is ordinary scene initialization")


func test_failed_definition_after_reentrant_finalize_attempt_never_publishes() -> void:
	var router := _register_probe_content()
	var def := _make_def("probe", SPAWN_PROBE_PATH)
	def.starting_ability_ids = ["def.a", "def.missing"]
	content._defs["probe"] = def
	var trace: Array = []
	parent_node.set_meta("spawn_trace", trace)
	watch_signals(spawner)
	assert_null(spawner.spawn_entity("probe", parent_node, Vector2.ZERO, "probe.early_finalize"))
	assert_eq(trace, ["grant:scene.grant", "grant:def.a"])
	assert_eq(parent_node.get_child_count(), 0)
	_assert_no_spawn_publication(router, "probe.early_finalize")


# Explicit definition data is not optional just because its target component is
# absent. Check the rejection before attach, not merely cleanup after ready.
func _save_input_contract_scene(identity_node: Node, receiver_node: Node, stats_node: Node = null) -> void:
	var entity := EntityRoot.new()
	entity.name = "InputContractProbe"
	if identity_node != null:
		identity_node.name = "EntityIdentity"
		entity.add_child(identity_node)
	if receiver_node != null:
		receiver_node.name = "CommandReceiver"
		entity.add_child(receiver_node)
	if stats_node != null:
		var components := Node.new()
		components.name = "Components"
		entity.add_child(components)
		stats_node.name = "StatsComponent"
		components.add_child(stats_node)
	_assign_owner(entity, entity)
	var scene := PackedScene.new()
	assert_eq(scene.pack(entity), OK)
	assert_eq(ResourceSaver.save(scene, COMMAND_SCENE_PATH), OK)
	entity.free()


func _assert_invalid_inputs_rejected(base_stats: Dictionary) -> void:
	var router := _register_probe_content()
	var def := _make_def("probe.invalid_input", COMMAND_SCENE_PATH)
	def.base_stats = base_stats
	content._defs[def.entity_definition_id] = def
	var attachments: Array[String] = []
	parent_node.child_entered_tree.connect(func(node: Node): attachments.append(str(node.name)))
	watch_signals(spawner)
	assert_null(spawner.spawn_entity(def.entity_definition_id, parent_node, Vector2.ZERO, "probe.invalid_input"))
	assert_eq(attachments, [], "Invalid configured inputs must reject before attach")
	assert_eq(parent_node.get_child_count(), 0)
	assert_eq(router.registrations, [])
	_assert_no_spawn_publication(router, "probe.invalid_input")


func test_nonempty_base_stats_require_stats_component() -> void:
	_save_command_scene()
	_assert_invalid_inputs_rejected({"attack_power": 12.0})


func test_nonempty_base_stats_reject_wrong_component_type() -> void:
	_save_input_contract_scene(EntityIdentity.new(), CommandReceiver.new(), Node.new())
	_assert_invalid_inputs_rejected({"attack_power": 12.0})


func test_explicit_runtime_identity_requires_identity_component() -> void:
	_save_input_contract_scene(null, CommandReceiver.new())
	_assert_invalid_inputs_rejected({})


func test_explicit_runtime_identity_rejects_wrong_component_type() -> void:
	_save_input_contract_scene(Node.new(), CommandReceiver.new())
	_assert_invalid_inputs_rejected({})


func test_existing_receiver_rejects_wrong_component_type() -> void:
	_save_input_contract_scene(EntityIdentity.new(), Node.new())
	_assert_invalid_inputs_rejected({})


func test_no_base_stats_and_no_abilities_remains_valid_without_stats() -> void:
	_save_command_scene()
	var router := _register_probe_content()
	var def := _make_def("probe.plain", COMMAND_SCENE_PATH)
	def.display_name = "Plain NPC"
	def.default_faction = "village"
	def.tags = ["npc"]
	content._defs[def.entity_definition_id] = def
	watch_signals(spawner)
	var entity := spawner.spawn_entity(def.entity_definition_id, parent_node, Vector2.ZERO, "probe.plain") as EntityRoot
	assert_not_null(entity)
	if entity == null:
		return
	assert_true(entity.is_runtime_ready())
	assert_false(entity.has_node("Components/StatsComponent"))
	assert_false(entity.has_node("Controllers/AbilityController"))
	var identity := entity.get_entity_identity()
	assert_eq(identity.entity_id, "probe.plain")
	assert_eq(identity.definition_id, def.entity_definition_id)
	assert_eq(identity.display_name, "Plain NPC")
	assert_eq(identity.faction, "village")
	assert_eq(identity.tags, ["npc"])
	assert_eq(router.registrations, ["probe.plain"])
	assert_signal_emit_count(spawner, "entity_spawned", 1)
	assert_signal_not_emitted(spawner, "entity_spawn_failed")


func test_invalid_base_stat_value_rejected_before_attach() -> void:
	_save_input_contract_scene(EntityIdentity.new(), CommandReceiver.new(), StatsComponent.new())
	_assert_invalid_inputs_rejected({"attack_power": "not a number"})
