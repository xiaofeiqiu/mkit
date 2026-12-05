class_name EntitySaveAgent
extends Node
## 说明：`EntitySaveAgent` 是 存档系统 的公开 API 类型，负责承载该领域的可复用运行时数据或行为。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在存档系统中复用这段契约或状态时使用它。
## 示例：`var instance := EntitySaveAgent.new()`


## 稳定标识 `ENTITY_SAVE_PARTICIPANT_GROUP`；用于事件、命令、类型或存档字段，调用方应引用常量避免手写字符串。
const ENTITY_SAVE_PARTICIPANT_GROUP: String = "mkit_entity_save_participant"
## 运行时实体 id；保存、命令路由和事件归因使用它定位同一个实体。
@export var entity_id: String = ""
## 要加载或实例化的场景路径；应填写 res:// 开头的 .tscn 资源。
@export var scene_path: String = ""
## ZoneDefinition 在 ContentService 中的稳定 id。
@export var zone_id: String = ""
## 参与保存的根节点路径；为空时使用 EntitySaveAgent 所在节点。
@export var root_path: NodePath = NodePath("")
## 恢复存档时的排序权重；数值越小越早恢复。
@export var restore_order: int = 0
## 保存实体时是否包含符合 save/load duck typing 的参与节点。
@export var include_duck_participants: bool = true
var _last_errors: Array[String] = []
var _restoring := false


## 读取当前对象中的 `entity_id`；未找到时返回 null、空集合或该 API 的默认值。
func get_entity_id() -> String:
	return entity_id.strip_edges()


## Export component payloads and an explicit restore_groups map (including when
## empty). Each grouped key identifies both its transaction group and owner role.
## Records without the map are legacy records; ordinary component keys are not
## inferred from their names in a tagged record.
func to_entity_save_record() -> Dictionary:
	_last_errors.clear()
	var root := _resolve_root()
	var components: Dictionary = {}
	var groups: Dictionary = {}
	if root == null:
		_last_errors.append("missing entity root: %s" % get_entity_id())
		return _make_record(components)
	for node in _collect_participants(root):
		var key := str(node.call("get_save_key")).strip_edges()
		if key == "":
			_last_errors.append("empty component save key on entity: %s" % get_entity_id())
			continue
		if components.has(key):
			_last_errors.append(
				"duplicate component save key: %s on entity: %s" % [key, get_entity_id()]
			)
			continue
		var raw_data = node.call("to_save_data")
		if not (raw_data is Dictionary):
			_last_errors.append(
				"component save data is not a Dictionary: %s on entity: %s"
				% [key, get_entity_id()]
			)
			continue
		if node.has_method("_entity_restore_group"):
			var identity := _restore_group_identity(node)
			if identity.is_empty():
				_last_errors.append("invalid grouped component identity: %s/%s" % [get_entity_id(), key])
				continue
			groups[key] = identity
		components[key] = raw_data
	var record := _make_record(components)
	record["restore_groups"] = groups
	return record


## Restore grouped participants before independent consumers. Returns an empty
## string on success or the rejection reason for this invocation. Reentrant
## rejection never overwrites the admitted operation's diagnostics. Unmatched
## ordinary component records remain nonfatal diagnostics in get_save_errors().
func apply_entity_save_record(record: Dictionary) -> String:
	if _restore_is_busy():
		return "entity restore in progress: %s" % get_entity_id()
	_restoring = true
	var error := validate_entity_record(record)
	var diagnostics: Array[String] = []
	if error.is_empty():
		var participants := _collect_participants(_resolve_root())
		var components: Dictionary = record.components
		error = _restore_groups(participants, components, false)
		if error.is_empty():
			var restored: Dictionary = {}
			for node in participants:
				var key := str(node.call("get_save_key")).strip_edges()
				if components.has(key):
					restored[key] = true
					if not node.has_method("_entity_restore_group"):
						node.call("from_save_data", components[key])
			for key in components:
				if not restored.has(key):
					diagnostics.append("missing component for save key: %s on entity: %s" % [key, get_entity_id()])
	if not error.is_empty():
		diagnostics.append(error)
	# Publish only this invocation's result, not a nested observer's result.
	_last_errors = diagnostics
	_restoring = false
	return error


# A live restore is different from publication of an already committed
# ordinary attribute mutation: only the former has other participants pending.
func _is_restoring() -> bool:
	return _restoring


# Admission only: candidate validation is also used by save_game and must be
# allowed to read the already committed state during synchronous notifications.
func _restore_is_busy() -> bool:
	if _restoring:
		return true
	var root := _resolve_root()
	if root == null:
		return false
	for node in _collect_participants(root):
		if node.has_method("_entity_restore_busy") and node.call("_entity_restore_busy"):
			return true
	return false


# Group names identify a joint commit boundary, not the payload owner's role.
# The module supplies both stable identifiers; the kernel interprets neither.
func _restore_group_identity(node: Node) -> Dictionary:
	if not node.has_method("_entity_restore_group") or not node.has_method("_entity_restore_role") or not node.has_method("_restore_entity_group"):
		return {}
	var group: Variant = node.call("_entity_restore_group")
	var role: Variant = node.call("_entity_restore_role")
	if typeof(group) != TYPE_STRING or String(group).strip_edges().is_empty() or typeof(role) != TYPE_STRING or String(role).strip_edges().is_empty():
		return {}
	return {"group": group, "role": role}


# Internal entity-local seam. The kernel does not interpret module payloads or
# own a transaction: a participating module validates and commits its own group.
func _restore_groups(participants: Array[Node], components: Dictionary, validate_only: bool) -> String:
	var groups: Dictionary = {}
	for node in participants:
		if not node.has_method("_entity_restore_group"):
			continue
		var group: String = node.call("_entity_restore_group")
		if group.is_empty() or not node.has_method("_restore_entity_group"):
			return "Invalid entity restore group: %s" % get_entity_id()
		var members: Array = groups.get(group, [])
		members.append(node)
		groups[group] = members
	for group in groups:
		var members: Array = groups[group]
		var payloads: Dictionary = {}
		for node: Node in members:
			var key := str(node.call("get_save_key")).strip_edges()
			if components.has(key):
				payloads[node] = components[key]
		if payloads.is_empty():
			continue
		var error: String = members[0].call("_restore_entity_group", members, payloads, validate_only)
		if not error.is_empty():
			return "%s/%s: %s" % [get_entity_id(), group, error]
	return ""


## 检查当前集合或对象是否包含 `save_errors`；缺失或空值时返回 false。
func has_save_errors() -> bool:
	return not _last_errors.is_empty()


## 读取当前对象中的 `save_errors`；未找到时返回 null、空集合或该 API 的默认值。
func get_save_errors() -> Array[String]:
	var result: Array[String] = []
	for error in _last_errors:
		result.append(error)
	return result


func _make_record(components: Dictionary) -> Dictionary:
	return {
		"scene_path": scene_path,
		"zone_id": zone_id,
		"components": components,
	}


func _resolve_root() -> Node:
	if root_path != NodePath(""):
		var explicit := get_node_or_null(root_path)
		if explicit != null:
			return explicit
	if owner != null:
		return owner
	return get_parent()


func _collect_participants(root: Node) -> Array[Node]:
	var result: Array[Node] = []
	for node in root.find_children("*", "", true, false):
		if node == self:
			continue
		if _is_participant(node):
			result.append(node)
	return result


func _is_participant(node: Node) -> bool:
	if node is SaveableComponent:
		return true
	return (
		include_duck_participants
		and node.is_in_group(ENTITY_SAVE_PARTICIPANT_GROUP)
		and node.has_method("get_save_key")
		and node.has_method("to_save_data")
		and node.has_method("from_save_data")
	)


## Check record structure and participating component validators before restoring any entity.
func validate_entity_record(record: Dictionary) -> String:
	var root := _resolve_root()
	if root == null or not record.get("components") is Dictionary:
		return "Invalid entity components: %s" % get_entity_id()
	var components: Dictionary = record.components
	for key in components:
		if not components[key] is Dictionary:
			return "Invalid component payload: %s/%s" % [get_entity_id(), key]
	var seen: Dictionary = {}
	var legacy_groups: Dictionary = {}
	var tagged: Variant = record.get("restore_groups", {})
	var has_tags := record.has("restore_groups")
	if not tagged is Dictionary:
		return "Invalid entity restore groups: %s" % get_entity_id()
	var participants := _collect_participants(root)
	for node in participants:
		var key := str(node.call("get_save_key")).strip_edges()
		if key.is_empty() or seen.has(key):
			return "Invalid or duplicate component key: %s/%s" % [get_entity_id(), key]
		var identity: Dictionary = {}
		if node.has_method("_entity_restore_group"):
			identity = _restore_group_identity(node)
			if identity.is_empty():
				return "invalid grouped component identity: %s/%s" % [get_entity_id(), key]
			if not has_tags and node.has_method("_entity_restore_legacy_roles"):
				var legacy_roles: Dictionary = node.call("_entity_restore_legacy_roles")
				for legacy_key in legacy_roles:
					var legacy_identity := {"group": identity.group, "role": legacy_roles[legacy_key]}
					if legacy_groups.has(legacy_key) and legacy_groups[legacy_key] != legacy_identity:
						return "conflicting legacy grouped component identity: %s/%s" % [get_entity_id(), legacy_key]
					legacy_groups[legacy_key] = legacy_identity
		seen[key] = identity
		if components.has(key) and node.has_method("validate_save_data"):
			var errors: Array = node.call("validate_save_data", components[key])
			if not errors.is_empty():
				return "%s/%s: %s" % [get_entity_id(), key, ", ".join(errors)]
	if has_tags:
		for key in tagged:
			var identity: Variant = tagged[key]
			if not identity is Dictionary or not components.has(key) or seen.get(key, {}) != identity or identity.is_empty():
				return "missing or mismatched grouped component identity: %s/%s" % [get_entity_id(), key]
		for key in components:
			# A tagged record also explicitly identifies ordinary payloads by
			# absence from its group map. Do not route those to a new group owner.
			var identity: Dictionary = seen.get(key, {})
			if not identity.is_empty() and not tagged.has(key):
				return "missing grouped component identity: %s/%s" % [get_entity_id(), key]
	else:
		# Only genuinely untagged legacy records use known historical names.
		for key in components:
			if legacy_groups.has(key) and seen.get(key, {}) != legacy_groups[key]:
				return "missing or mismatched legacy grouped component identity: %s/%s" % [get_entity_id(), key]
	return _restore_groups(participants, components, true)
