class_name EntitySpawner
extends Node
## 说明：`EntitySpawner` 是 实体系统 的公开 API 类型，负责承载该领域的可复用运行时数据或行为。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在实体系统中复用这段契约或状态时使用它。
## 示例：`var instance := EntitySpawner.new()`

## 当 `EntitySpawner` 发生 `entity spawned` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal entity_spawned(entity: Node, definition_id: String)
## 当 `EntitySpawner` 发生 `entity spawn failed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal entity_spawn_failed(definition_id: String, reason: String)
## 缓存的 ContentService 引用；生成实体前用于按 id 查找定义资源。
var content: ContentService = null


func _ready() -> void:
	content = Mkit.content()


## 同步生成完整 EntityRoot；拒绝离树 parent 或非实体场景根。
## 必须具备 EntityIdentity；若配置了 base_stats，则必须具备 StatsComponent。
## 已存在的 CommandReceiver 必须类型正确且与 runtime identity 一致。
## 所有显式输入成功装配后才 finalize 并发布 entity_spawned。
func spawn_entity(
	definition_id: String, parent: Node, position: Vector2 = Vector2.ZERO, runtime_id: String = ""
) -> Node:
	if definition_id.strip_edges().is_empty():
		return _fail(definition_id, "empty_definition_id")
	var parent_failure := _parent_failure(parent)
	if not parent_failure.is_empty():
		return _fail(definition_id, parent_failure)
	var definition := _get_definition(definition_id)
	if definition == null:
		return _fail(definition_id, "missing_definition")
	if definition.scene_path.is_empty():
		return _fail(definition_id, "missing_scene_path")
	var scene := load(definition.scene_path) as PackedScene
	if scene == null:
		return _fail(definition_id, "cannot_load_scene")
	var candidate := scene.instantiate()
	if candidate == null:
		return _fail(definition_id, "cannot_instantiate_scene")
	if not candidate is EntityRoot:
		candidate.free()
		return _fail(definition_id, "invalid_entity_root")
	var entity := candidate as EntityRoot
	var initialized := entity.initialize_external_runtime(
		_assemble_entity.bind(entity, definition, parent, position, runtime_id)
	)
	if not initialized or not entity.is_runtime_ready():
		if entity.get_parent() == null:
			entity.free()
		elif entity.prepare_for_detach():
			entity.get_parent().remove_child(entity)
			entity.free()
		else:
			push_error("EntitySpawner: candidate still busy after initialization")
			entity.queue_free()
		return _fail(definition_id, "runtime_initialization_failed")
	entity_spawned.emit(entity, definition_id)
	return entity


func _assemble_entity(
	entity: EntityRoot, definition: EntityDefinition, parent: Node, position: Vector2, runtime_id: String
) -> bool:
	if not _initialize_identity(entity, definition, runtime_id):
		return false
	if not _initialize_command_receiver(entity):
		return false
	if not _initialize_stats(entity, definition):
		return false
	if entity.is_queued_for_deletion() or not _parent_failure(parent).is_empty():
		return false
	parent.add_child(entity)
	if not entity.is_runtime_initializing():
		return false
	entity.global_position = position
	return _initialize_abilities(entity, definition)


func _parent_failure(parent: Node) -> String:
	if not is_instance_valid(parent):
		return "missing_parent"
	if not EntityContract.is_live_node(parent):
		return "parent_not_live"
	var parent_root := EntityContract.resolve_entity_root(parent)
	if parent_root != null and parent_root.is_runtime_closing():
		return "parent_closing"
	return ""


func _fail(definition_id: String, reason: String) -> Node:
	entity_spawn_failed.emit(definition_id, reason)
	return null


func _get_definition(definition_id: String) -> EntityDefinition:
	if definition_id.strip_edges() == "":
		return null
	if content == null:
		content = Mkit.content()
	if content == null:
		return null
	return content.get_resource(definition_id) as EntityDefinition


func _initialize_identity(entity: EntityRoot, definition: EntityDefinition, runtime_id: String) -> bool:
	var identity := entity.get_entity_identity()
	if not is_instance_valid(identity) or identity.is_queued_for_deletion():
		push_warning("EntitySpawner: valid EntityIdentity required for " + definition.entity_definition_id)
		return false
	identity.definition_id = definition.entity_definition_id
	identity.display_name = definition.display_name
	identity.faction = definition.default_faction
	identity.tags = definition.tags.duplicate()
	if runtime_id != "":
		identity.entity_id = runtime_id
	else:
		identity.entity_id = (
			"%s_%d" % [definition.entity_definition_id.replace(".", "_"), Time.get_ticks_usec()]
		)
	return true


func _initialize_command_receiver(entity: EntityRoot) -> bool:
	# A receiver is optional for non-command entities, but a malformed receiver
	# must not silently become a successful entity without its configured route.
	if not entity.has_node("CommandReceiver"):
		return true
	var receiver := entity.get_command_receiver_node()
	if not is_instance_valid(receiver) or receiver.is_queued_for_deletion():
		push_warning("EntitySpawner: invalid CommandReceiver")
		return false
	var identity := entity.get_entity_identity()
	receiver.configure_receiver_id(identity.entity_id)
	return receiver.receiver_id == identity.entity_id


func _initialize_stats(entity: EntityRoot, definition: EntityDefinition) -> bool:
	if definition.base_stats.is_empty():
		return true
	var stats := entity.get_component("StatsComponent") as StatsComponent
	if not is_instance_valid(stats) or stats.is_queued_for_deletion():
		push_warning("EntitySpawner: configured base_stats require a valid StatsComponent")
		return false
	# Validate the configured values before invoking setters with synchronous observers.
	for key in definition.base_stats:
		var value: Variant = definition.base_stats[key]
		if str(key).is_empty() or typeof(value) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(value)):
			push_warning("EntitySpawner: invalid base stat: " + str(key))
			return false
	for stat_id in definition.base_stats:
		if entity.is_queued_for_deletion() or stats.is_queued_for_deletion():
			return false
		stats.set_base_stat(str(stat_id), float(definition.base_stats[stat_id]))
	# The configured values must actually have been applied, even with observers.
	for key in definition.base_stats:
		var stat_id := str(key)
		if not stats.base_stats.has(stat_id) or stats.base_stats[stat_id] != float(definition.base_stats[key]):
			push_warning("EntitySpawner: configured base stat was not applied: " + stat_id)
			return false
	if entity.is_queued_for_deletion() or stats.is_queued_for_deletion():
		return false
	stats.mark_save_baseline()
	return true


func _initialize_abilities(entity: EntityRoot, definition: EntityDefinition) -> bool:
	var ids: Array[String] = []
	for ability_id in definition.starting_ability_ids:
		var id := str(ability_id).strip_edges()
		if not id.is_empty():
			ids.append(id)
	if ids.is_empty():
		return true
	var abilities := entity.get_controller("AbilityController") as AbilityController
	if not is_instance_valid(abilities):
		return false
	for ability_id in ids:
		if not entity.is_runtime_initializing() or not abilities.can_grant_initial_abilities():
			return false
		if not abilities.register_ability(ability_id):
			return false
		if not abilities.can_grant_initial_abilities() or not abilities.has_ability(ability_id):
			entity.fail_runtime_initialization("definition_ability_grant_interrupted: " + ability_id)
			return false
	return entity.is_runtime_initializing() and abilities.can_grant_initial_abilities()
