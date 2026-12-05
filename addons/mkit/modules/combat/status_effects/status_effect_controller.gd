class_name StatusEffectController
extends SaveableComponent
## 说明：`StatusEffectController` 是 状态效果系统 的实体控制器，负责协调实体组件、服务和运行时状态。
## 上游：通常由 EntityRoot、CommandReceiver、状态机、玩家输入或 AI 创建或调用。
## 下游：会连接组件、ActionService、EffectService、ContentService 和 EventService，不直接依赖具体游戏内容。
## 使用：当项目实体需要把输入、状态机和组件能力组合成可调用行为时使用它。
## 示例：`var instance := StatusEffectController.new()`

## 当 `StatusEffectController` 发生 `status applied` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal status_applied(status_id: String, stacks: int)
## 当 `StatusEffectController` 发生 `status removed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal status_removed(status_id: String)
## 当 `StatusEffectController` 发生 `status ticked` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal status_ticked(status_id: String)
## 持有属性来源的状态实例表，含到期后等待合法清理的实例；key 为 status id。
var active_statuses: Dictionary = {}
var _attribute_restore_busy := false


func _process(delta: float) -> void:
	if active_statuses.is_empty() or StatsComponent._attribute_members_busy(StatsComponent._attribute_members_for(self)):
		return
	for status_id in active_statuses.keys():
		var instance := active_statuses.get(status_id) as StatusEffectInstance
		if instance == null:
			continue
		# An expired instance only owns a pending source cleanup. Never tick it again.
		if instance.remaining_duration <= 0.0:
			_expire_status(status_id, instance)
			continue
		var definition := get_definition(status_id)
		if definition == null:
			continue
		# Preserve the existing single-tick-per-frame policy, including a tick due
		# exactly at expiry, but never advance a timer past the status lifetime.
		var elapsed := minf(delta, instance.remaining_duration)
		instance.remaining_duration -= elapsed
		instance.tick_timer -= elapsed
		if definition.tick_interval > 0 and instance.tick_timer <= 0.0:
			_tick_status(instance, definition)
			# Effects/observers may remove or replace an instance synchronously.
			if active_statuses.get(status_id) != instance:
				continue
			instance.tick_timer = definition.tick_interval
		if instance.remaining_duration <= 0.0:
			_expire_status(status_id, instance)


func _expire_status(status_id: String, instance: StatusEffectInstance) -> void:
	instance.remaining_duration = 0.0
	if remove_status(status_id):
		return
	# A rejected attribute mutation keeps its source and instance intact.
	# Report once per retained instance, and retry cleanup without ticking.
	if not instance.expiration_blocked:
		instance.expiration_blocked = true
		push_warning("StatusEffectController: expired status '%s' source removal rejected; cleanup pending" % status_id)


## Apply or refresh a status; an expired instance awaiting source cleanup rejects reapplication.
## A rejection does not publish status_applied or change the retained instance.
## A new instance and its sources are committed before stat_changed; gameplay
## apply effects and status_applied follow that commit.
func apply_status(
	status_id: String, source: Node, stacks: int = 1, duration_override: float = -1.0
) -> bool:
	if StatsComponent._attribute_members_busy(StatsComponent._attribute_members_for(self)):
		return false
	var definition := get_definition(status_id)
	if definition == null:
		return false
	if active_statuses.has(status_id):
		var existing := active_statuses[status_id] as StatusEffectInstance
		if existing.remaining_duration <= 0.0:
			return false
		_apply_stack_rule(existing, definition, stacks, duration_override)
		status_applied.emit(status_id, existing.stacks)
		return true
	var instance := StatusEffectInstance.new()
	instance.setup(definition, source, owner, stacks, duration_override)
	instance.source_id = _get_source_id(source)
	var modifiers: Variant = _build_stat_modifiers(instance, definition)
	if modifiers == null:
		return false
	var next := active_statuses.duplicate()
	next[status_id] = instance
	if not StatsComponent._apply_owned_attribute_plan(self, {
		"state": next, "remove": {}, "sources": {instance.instance_id: modifiers}
	}):
		return false
	_execute_effects(definition.effects_on_apply, instance)
	status_applied.emit(status_id, instance.stacks)
	return true


## Remove the status instance and source together before any notifications or removal effects; a rejected source
## removal retains the instance and source. An expired instance only retries cleanup.
## Missing statuses are a no-op.
func remove_status(status_id: String) -> bool:
	if StatsComponent._attribute_members_busy(StatsComponent._attribute_members_for(self)):
		return false
	if not active_statuses.has(status_id):
		return true
	var instance := active_statuses[status_id] as StatusEffectInstance
	var next := active_statuses.duplicate()
	next.erase(status_id)
	if not StatsComponent._apply_owned_attribute_plan(self, {
		"state": next, "remove": {instance.instance_id: true}, "sources": {}
	}):
		return false
	var definition := get_definition(status_id)
	if definition != null:
		_execute_effects(definition.effects_on_remove, instance)
	status_removed.emit(status_id)
	return true


## Whether the controller still owns the status, including an expired pending source cleanup.
func has_status(status_id: String) -> bool:
	return active_statuses.has(status_id)


## 导出当前运行时状态给 SaveService；只包含恢复该对象所需字段。
func to_save_data() -> Dictionary:
	var active: Array = []
	for status_id in active_statuses.keys():
		var instance := active_statuses[status_id] as StatusEffectInstance
		if instance != null:
			active.append(
				{
					"status_id": instance.definition_id,
					"instance_id": instance.instance_id,
					"stacks": instance.stacks,
					"remaining_duration": instance.remaining_duration,
					"source_id": instance.source_id
				}
			)
	return {"active": active}


## Restore status instances and sources without replaying apply/remove effects.
## Nonpositive remaining duration resumes pending cleanup, never ticking again.
func from_save_data(data: Dictionary) -> void:
	var members := StatsComponent._attribute_members_for(self)
	var error := StatsComponent._restore_attribute_group(members, {self: data}, false)
	if not error.is_empty():
		push_warning("StatusEffectController load rejected: " + error)


func _entity_restore_group() -> String:
	return StatsComponent._ATTRIBUTE_GROUP


func _entity_restore_role() -> String:
	return StatsComponent._LEGACY_ATTRIBUTE_ROLES["StatusEffectController"]


func _entity_restore_legacy_roles() -> Dictionary:
	return StatsComponent._LEGACY_ATTRIBUTE_ROLES.duplicate()


func _entity_restore_busy() -> bool:
	return _attribute_restore_busy


func _restore_entity_group(members: Array, payloads: Dictionary, validate_only: bool) -> String:
	return StatsComponent._restore_attribute_group(members, payloads, validate_only)


func _attribute_restore_plan(data: Dictionary) -> Dictionary:
	var entries: Variant = data.get("active", [])
	if not entries is Array:
		return {"error": "invalid saved status entries"}
	var restored: Dictionary = {}
	var removed: Dictionary = {}
	var sources: Dictionary = {}
	for instance: StatusEffectInstance in active_statuses.values():
		removed[instance.instance_id] = true
	for raw in entries:
		if not raw is Dictionary:
			return {"error": "invalid saved status"}
		for key in ["status_id", "source_id", "instance_id"]:
			if typeof(raw.get(key, "")) != TYPE_STRING:
				return {"error": "invalid saved status identity"}
		var status_id: String = raw.get("status_id", "")
		var definition := get_definition(status_id)
		if definition == null or restored.has(status_id):
			return {"error": "unknown or duplicate saved status"}
		var stacks: Variant = SaveData.read_int(raw.get("stacks", 1), 1)
		var duration: Variant = raw.get("remaining_duration", definition.duration)
		if stacks == null or typeof(duration) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(duration)):
			return {"error": "invalid saved status fields"}
		var instance := StatusEffectInstance.new()
		var source_id: String = raw.get("source_id", "")
		instance.setup(definition, _resolve_source(source_id), owner, stacks, float(duration))
		instance.source_id = source_id
		instance.remaining_duration = float(duration)
		if raw.has("instance_id"):
			instance.instance_id = raw.instance_id
		elif active_statuses.has(status_id):
			instance.instance_id = active_statuses[status_id].instance_id
		if instance.instance_id.strip_edges().is_empty() or sources.has(instance.instance_id):
			return {"error": "invalid or duplicate status source identity"}
		var modifiers: Variant = _build_stat_modifiers(instance, definition)
		if modifiers == null:
			return {"error": "invalid saved modifier source"}
		sources[instance.instance_id] = modifiers
		restored[status_id] = instance
	return {"state": restored, "remove": removed, "sources": sources}


func _commit_attribute_plan(plan: Dictionary) -> void:
	active_statuses = plan.state


func _notify_attribute_plan(_plan: Dictionary) -> void:
	# Restoration intentionally does not replay gameplay status notifications.
	pass


## 读取当前对象中的 `definition`；未找到时返回 null、空集合或该 API 的默认值。
func get_definition(status_id: String) -> StatusEffectDefinition:
	var content := Mkit.content()
	if content == null:
		return null
	return content.get_resource(status_id) as StatusEffectDefinition


func _tick_status(instance: StatusEffectInstance, definition: StatusEffectDefinition) -> void:
	_execute_effects(definition.effects_on_tick, instance)
	status_ticked.emit(definition.status_id)


func _execute_effects(effects: Array[GameEffect], instance: StatusEffectInstance) -> void:
	var context := GameplayContext.from_nodes(instance.source, instance.target)
	context.payload["status_id"] = instance.definition_id
	context.payload["stacks"] = instance.stacks
	context.payload["source_id"] = instance.source_id
	var executor := Mkit.effects()
	if executor != null:
		executor.execute_many(effects, context)


func _apply_stack_rule(
	instance: StatusEffectInstance,
	definition: StatusEffectDefinition,
	stacks: int,
	duration_override: float
) -> void:
	var duration := duration_override if duration_override > 0 else definition.duration
	match definition.stack_rule:
		StatusEffectDefinition.StackRule.REFRESH_DURATION:
			instance.remaining_duration = duration
		StatusEffectDefinition.StackRule.ADD_STACK:
			instance.stacks = min(definition.max_stacks, instance.stacks + stacks)
			instance.remaining_duration = duration
		StatusEffectDefinition.StackRule.REPLACE:
			instance.stacks = stacks
			instance.remaining_duration = duration
		StatusEffectDefinition.StackRule.IGNORE:
			pass
		StatusEffectDefinition.StackRule.EXTEND_DURATION:
			instance.remaining_duration += duration
		_:
			pass


func _build_stat_modifiers(instance: StatusEffectInstance, definition: StatusEffectDefinition) -> Variant:
	var modifiers: Array[StatModifier] = []
	for mod_def in definition.stat_modifiers:
		if mod_def == null:
			return null
		var modifier := StatModifier.from_definition(mod_def, instance.instance_id, instance.remaining_duration)
		# The controller restores this source from its status record, even at expiry.
		modifier.restored_by_owner = true
		modifiers.append(modifier)
		instance.applied_modifier_ids.append(modifier.modifier_id)
	return modifiers


func _get_source_id(source: Node) -> String:
	if source == null:
		return ""
	return EntityContract.get_entity_id(source)


func _resolve_source(source_id: String) -> Node:
	if source_id.strip_edges() == "":
		return null
	var root := owner
	if root == null:
		return null
	if root.get_tree() != null:
		root = root.get_tree().root
	else:
		while root.get_parent() != null:
			root = root.get_parent()
	return _find_entity_by_id(root, source_id)


func _find_entity_by_id(node: Node, entity_id: String) -> Node:
	if node == null:
		return null
	var identity := node.get_node_or_null("EntityIdentity") as EntityIdentity
	if identity != null and identity.entity_id == entity_id:
		return node
	for child in node.get_children():
		var found := _find_entity_by_id(child, entity_id)
		if found != null:
			return found
	return null
