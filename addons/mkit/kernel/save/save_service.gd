class_name SaveService
extends Node
## 说明：`SaveService` 是 存档系统 的存档服务，负责收集根节点、实体和作用域 payload 并写入或恢复存档。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在存档系统中复用这段契约或状态时使用它。
## 示例：`var instance := SaveService.new()`

## 当 `SaveService` 发生 `save completed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal save_completed(path: String)
## 当 `SaveService` 发生 `load completed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal load_completed(path: String)
## 当 `SaveService` 发生 `save failed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal save_failed(path: String, reason: String)
## 当 `SaveService` 发生 `load failed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal load_failed(path: String, reason: String)
## 服务注册 id，供 GameBootstrap、ServiceRegistry 和 Mkit 查找 `SaveService`。
const SERVICE_ID: String = "save"
## 默认 scope 名；Saveable 未提供专用 scope 时会归入这个存档范围。
const DEFAULT_SCOPE: String = "global"
## 当前 SaveService 支持的 envelope schema；读取存档时用于拒绝不兼容结构。
const CURRENT_SCHEMA_VERSION: int = 2
const _Codec := preload("res://addons/mkit/kernel/save/document_codec.gd")

## 存档文件路径；通常使用 user://，为空时调用方应显式决定是否跳过读写。
@export var save_path: String = "user://save.json"
## 写入存档的应用存档版本；用于迁移或显示。
@export var save_version: int = 1
## 存档结构版本；SaveService 用它判断当前读取逻辑是否兼容。
@export var schema_version: int = CURRENT_SCHEMA_VERSION
## 写入存档的游戏版本字符串；用于排查跨版本存档问题。
@export var game_version: String = "0.1.0"
## 默认存档档案 id；多档案系统可用它区分玩家档案。
@export var profile_id: String = "profile_001"
## Number of preceding validated snapshots to retain, up to two.
@export_range(0, 2) var backup_count := 0
## Origin of the latest restore, or blocked if no valid copy could be restored.
var last_load_status := "new"
## Diagnostics for rejected candidates or failed restoration.
var load_errors: Array[String] = []

var _blocked_paths: Dictionary = {}
var _registered_scopes: Dictionary = {}
var _loading := false


## 从 root 下收集 Saveable roots、EntitySaveAgent entities 和 scope providers，
## 沿用原 JSON 编码和 schema 2 的 envelope，通过 DurableDocumentStore 轮转备份并提交。
## 支持有符号 64 位整数的十进制 JSON 整数记法。独立文档接口仍限制为安全整数。
## 仅已提交时发一次 save_completed 并返回 true，包括替换报错但确认新值已生效。
## 未提交或结果不确定时发一次 save_failed 并返回 false。不确定时阻断该路径的
## 后续保存，直到 load_game 成功从主档或启用的备份恢复。
## Saving a committed attribute notification is allowed; an entity still
## restoring its participants cannot be written back as a complete save.
func save_game(root: Node) -> bool:
	if _blocked_paths.has(save_path):
		save_failed.emit(save_path, "Restore a valid copy before saving")
		return false
	var roots: Dictionary = {}
	var saveables := _collect_saveables(root)
	var scope_data: Dictionary = {}
	for saveable in saveables:
		var save_id := saveable.get_save_id()
		if save_id == "":
			push_warning("SaveService.save_game: skipping Saveable with empty save id")
			continue
		if roots.has(save_id):
			return _fail_save("Duplicate root save id: %s" % save_id)
		roots[save_id] = saveable.to_save_data()
		for scope in saveable.get_save_scopes():
			var normalized_scope := _normalize_scope(scope)
			var scoped_data: Dictionary = scope_data.get(normalized_scope, {})
			scoped_data[save_id] = saveable.get_save_payload_for_scope(normalized_scope)
			scope_data[normalized_scope] = scoped_data
	var entities: Dictionary = {}
	for agent in _collect_entity_agents(root):
		if agent._is_restoring():
			save_failed.emit(save_path, "Entity restore in progress: %s" % agent.get_entity_id())
			return false
		var entity_id := agent.get_entity_id()
		if entity_id == "":
			push_warning("SaveService.save_game: skipping EntitySaveAgent with empty entity id")
			continue
		if entities.has(entity_id):
			return _fail_save("Duplicate entity save id: %s" % entity_id)
		var record := agent.to_entity_save_record()
		if agent.has_save_errors():
			return _fail_save(_format_errors(agent.get_save_errors()))
		entities[entity_id] = record
	var data := {
		"schema_version": schema_version,
		"save_version": save_version,
		"game_version": game_version,
		"timestamp": Time.get_datetime_string_from_system(true),
		"profile_id": profile_id,
		"roots": roots,
		"entities": entities,
		"scopes": scope_data,
	}
	# Preserve the scene codec's normalization of legacy Godot payload types.
	# Only this adapter accepts implicit conversions. The store takes JSON values.
	var codec := _Codec.new(_validate_candidate.bind(root), _Codec.Format.SAVE_ENVELOPE)
	var envelope: Variant = codec.decode(_Codec.encode(data, false))
	if envelope == null:
		return _fail_save("Cannot encode save")
	var result := _make_document_store()._write(envelope, codec)
	if result.status != DurableDocumentStore.Status.COMMITTED:
		if result.status == DurableDocumentStore.Status.UNCERTAIN:
			_blocked_paths[save_path] = true
		var reason: String = DurableDocumentStore.Code.keys()[result.code]
		if not result.diagnostics.is_empty() and not result.diagnostics[0].detail.is_empty():
			reason += ": " + result.diagnostics[0].detail
		return _fail_save(reason)
	save_completed.emit(save_path)
	return true


## 从 `save_path` 读取 JSON envelope，校验 schema_version、roots、entities、scopes 后恢复 root saveables 和 entity agents。
## 文件缺失、JSON 无效、重复 id 或 restore 错误会发 `load_failed` 并返回 false；全部恢复成功时发 `load_completed`。
## Reentrant admission rejects with false and a warning without changing the active load's result or publishing a second completion/failure signal.
func load_game(root: Node) -> bool:
	if _loading:
		push_warning("SaveService.load_game: restore already in progress")
		return false
	for agent in _collect_entity_agents(root):
		if agent._restore_is_busy():
			push_warning("SaveService.load_game: entity restore in progress")
			return false
	_loading = true
	var result := _load_game_impl(root)
	_loading = false
	return result


func _load_game_impl(root: Node) -> bool:
	load_errors.clear()
	last_load_status = "new"
	var store := _make_document_store()
	var files := store._make_files()
	var codec := _Codec.new(_validate_candidate.bind(root), _Codec.Format.SAVE_ENVELOPE)
	for index in range(clampi(backup_count, 0, 2) + 1):
		# Stop at the first valid document. Never run scene preflight for
		# later backups after selecting a candidate, even on restore failure.
		var candidate := store._read_slot(files, index, codec)
		if candidate.presence == DurableDocumentStore.Presence.MISSING:
			continue
		if not candidate.valid:
			match candidate.code:
				DurableDocumentStore.Code.VALIDATION_FAILED:
					load_errors.append(candidate.diagnostic.detail)
				DurableDocumentStore.Code.INVALID_JSON:
					load_errors.append("Invalid JSON")
				_:
					load_errors.append("Cannot open file for read")
			continue
		var data: Dictionary = candidate.document
		# Preflight ran on a private value. Migrate only the selected value
		# for restore, keeping raw document comparisons free of migrations.
		var migration_error := _validate_save_envelope(data)
		if not migration_error.is_empty():
			load_errors.append(migration_error)
			break
		var restore_error := _restore_saveables(root, data.roots, data.scopes)
		if restore_error.is_empty():
			restore_error = _restore_entities(root, data.entities)
		if not restore_error.is_empty():
			load_errors.append(restore_error)
			break
		_blocked_paths.erase(save_path)
		last_load_status = "primary" if index == 0 else "backup_%d" % index
		load_completed.emit(save_path)
		return true
	if not load_errors.is_empty() or _blocked_paths.has(save_path):
		_blocked_paths[save_path] = true
		last_load_status = "blocked"
	load_failed.emit(save_path, "; ".join(load_errors) if not load_errors.is_empty() else "Save file does not exist")
	return false


## Check for a primary or any enabled backup, including a missing-primary recovery.
func has_save_files() -> bool:
	var store := _make_document_store()
	var files := store._make_files()
	for index in range(clampi(backup_count, 0, 2) + 1):
		if files.exists(store._slot_path(index)):
			return true
	return false


# Tests alone may override this factory to exercise the real adapter with
# fault-injected file operations. Production always uses the shared store.
func _make_document_store() -> DurableDocumentStore:
	return DurableDocumentStore.new(save_path, clampi(backup_count, 0, 2))


func _validate_candidate(data: Dictionary, root: Node) -> String:
	var error := _validate_save_envelope(data)
	return _preflight(root, data) if error.is_empty() else error


func _preflight(root: Node, data: Dictionary) -> String:
	for scope in data.scopes:
		if not data.scopes[scope] is Dictionary:
			return "Invalid scope: %s" % scope
	var seen := {}
	for provider in _collect_saveables(root):
		var id := provider.get_save_id()
		if id == "":
			continue
		if seen.has(id):
			return "Duplicate root save id: %s" % id
		seen[id] = true
		var found: bool = data.roots.has(id)
		if found:
			if not data.roots[id] is Dictionary:
				return "Invalid root: %s" % id
			var errors := provider.validate_save_data(data.roots[id])
			if not errors.is_empty():
				return "%s: %s" % [id, ", ".join(errors)]
		for raw_scope in provider.get_save_scopes():
			var scope := _normalize_scope(raw_scope)
			var entries: Dictionary = data.scopes.get(scope, {})
			if entries.has(id):
				found = true
				if not entries[id] is Dictionary:
					return "Invalid scope payload: %s/%s" % [scope, id]
				var errors := provider.validate_save_payload_for_scope(scope, entries[id])
				if not errors.is_empty():
					return "%s/%s: %s" % [scope, id, ", ".join(errors)]
		if provider.required_in_save and not found:
			return "Missing required provider: %s" % id
	seen.clear()
	for agent in _collect_entity_agents(root):
		var id := agent.get_entity_id()
		if id == "":
			continue
		if seen.has(id):
			return "Duplicate entity save id: %s" % id
		seen[id] = true
		if data.entities.has(id):
			if not data.entities[id] is Dictionary:
				return "Invalid entity payload for id: %s" % id
			var error := agent.validate_entity_record(data.entities[id])
			if error != "":
				return error
	return ""


func _collect_saveables(root: Node) -> Array[Saveable]:
	var result: Array[Saveable] = []
	var seen: Dictionary = {}
	if root != null:
		for node in root.find_children("*", "", true, false):
			if node.is_queued_for_deletion():
				continue
			if _is_inactive_service_registry_child(node):
				continue
			if node is Saveable:
				var saveable := node as Saveable
				var key := str(saveable.get_instance_id())
				if seen.has(key):
					continue
				seen[key] = true
				result.append(saveable)
	for scope_name in _registered_scopes.keys():
		for registered in _registered_scopes[scope_name]:
			if registered == null:
				continue
			if registered.is_queued_for_deletion():
				continue
			if _is_inactive_service_registry_child(registered):
				continue
			var key := str(registered.get_instance_id())
			if seen.has(key):
				continue
			seen[key] = true
			result.append(registered)
	result.sort_custom(
		func(left: Saveable, right: Saveable) -> bool:
			return _restore_order(left) < _restore_order(right)
	)
	return result


func _collect_entity_agents(root: Node) -> Array[EntitySaveAgent]:
	var result: Array[EntitySaveAgent] = []
	var seen: Dictionary = {}
	if root != null:
		for node in root.find_children("*", "", true, false):
			if node.is_queued_for_deletion():
				continue
			if node is EntitySaveAgent:
				var agent := node as EntitySaveAgent
				var key := str(agent.get_instance_id())
				if seen.has(key):
					continue
				seen[key] = true
				result.append(agent)
	result.sort_custom(
		func(left: EntitySaveAgent, right: EntitySaveAgent) -> bool:
			return _restore_order(left) < _restore_order(right)
	)
	return result


func _restore_saveables(root: Node, roots: Dictionary, scoped_payload: Dictionary) -> String:
	var saveables := _collect_saveables(root)
	var seen: Dictionary = {}
	for saveable in saveables:
		var id := saveable.get_save_id()
		if id == "":
			continue
		if seen.has(id):
			return "Duplicate root save id: %s" % id
		seen[id] = true
		var restored := false
		for scope in saveable.get_save_scopes():
			var normalized_scope := _normalize_scope(scope)
			var scoped_data := _dictionary_value(scoped_payload, normalized_scope)
			if scoped_data is Dictionary and scoped_data.has(id):
				var raw_data = scoped_data[id]
				if raw_data is Dictionary:
					var scoped_root_data: Dictionary = raw_data
					if saveable.apply_save_payload_for_scope(normalized_scope, scoped_root_data):
						restored = true
		if not restored and roots.has(id):
			var raw_root_data = roots[id]
			if raw_root_data is Dictionary:
				var root_data: Dictionary = raw_root_data
				saveable.from_save_data(root_data)
	return ""


func _restore_entities(root: Node, entities: Dictionary) -> String:
	var seen: Dictionary = {}
	for agent in _collect_entity_agents(root):
		var entity_id := agent.get_entity_id()
		if entity_id == "":
			continue
		if seen.has(entity_id):
			return "Duplicate entity save id: %s" % entity_id
		seen[entity_id] = true
		var record: Dictionary = {}
		var has_record := false
		if entities.has(entity_id):
			var raw_record = entities[entity_id]
			if not (raw_record is Dictionary):
				return "Invalid entity payload for id: %s" % entity_id
			var entity_record: Dictionary = raw_record
			record = entity_record
			has_record = true
		if has_record:
			var error := agent.apply_entity_save_record(record)
			if not error.is_empty():
				return error
			for diagnostic in agent.get_save_errors():
				push_warning("SaveService.load_game: %s" % diagnostic)
	return ""


## 注册一个多 scope Saveable provider；save_game 会把 provider 的每个 scope payload 写入 `scopes`。
func register_saveable_scope(provider: Saveable) -> void:
	if provider == null:
		push_warning("SaveService.register_saveable_scope: provider is null")
		return
	for scope in provider.get_save_scopes():
		var normalized_scope := _normalize_scope(scope)
		var providers: Array = _registered_scopes.get(normalized_scope, [])
		if not providers.has(provider):
			providers.append(provider)
		_registered_scopes[normalized_scope] = providers


## 注销多 scope Saveable provider；之后 save_game 不再从它收集 scoped payload。
func unregister_saveable_scope(provider: Saveable) -> void:
	if provider == null:
		return
	for scope_name in _registered_scopes.keys():
		var providers := _registered_scopes.get(scope_name, [])
		if providers.has(provider):
			providers.erase(provider)
		if providers.is_empty():
			_registered_scopes.erase(scope_name)
		else:
			_registered_scopes[scope_name] = providers


## 返回当前 scope 注册表的只读快照；key 是 scope 名，value 是 provider save id 列表。
func get_registered_scope_snapshot() -> Dictionary:
	var snapshot: Dictionary = {}
	for scope_name in _registered_scopes.keys():
		var ids: Array = []
		for provider in _registered_scopes[scope_name]:
			var saveable := provider as Saveable
			if saveable == null:
				continue
			var save_id := saveable.get_save_id()
			if save_id != "":
				ids.append(save_id)
		ids.sort()
		snapshot[scope_name] = ids
	return snapshot


func _validate_save_envelope(data: Dictionary) -> String:
	var raw_version: Variant = SaveData.read_int(data.get("schema_version"), 1)
	if raw_version == null:
		return "Invalid save schema version"
	var found_schema_version := int(raw_version)
	if found_schema_version <= 0:
		return "Unsupported save schema version: %d" % found_schema_version
	if found_schema_version > schema_version:
		return "Unsupported save schema version: %d" % found_schema_version
	while found_schema_version < schema_version:
		var migrate_error := _migrate_save_envelope(
			data, found_schema_version, found_schema_version + 1
		)
		if migrate_error != "":
			return migrate_error
		found_schema_version = int(data.get("schema_version", found_schema_version + 1))
	if found_schema_version != schema_version:
		return "Unsupported save schema version: %d" % found_schema_version
	for legacy_key in ["payload", "scope_manifest", "save_scopes"]:
		if data.has(legacy_key):
			return "Save file contains legacy field: %s" % legacy_key
	for key in ["roots", "entities", "scopes"]:
		if not data.has(key):
			return "Save file missing current field: %s" % key
		var raw_value = data[key]
		if not (raw_value is Dictionary):
			return "Save file field must be Dictionary: %s" % key
	return ""


func _migrate_save_envelope(
	data: Dictionary, from_schema_version: int, to_schema_version: int
) -> String:
	if from_schema_version == 1 and to_schema_version == 2:
		for legacy_key in ["payload", "scope_manifest", "save_scopes"]:
			if data.has(legacy_key):
				return "Save file contains legacy field: %s" % legacy_key
		if not data.has("roots"):
			data["roots"] = {}
		if not data.has("entities"):
			data["entities"] = {}
		if not data.has("scopes"):
			data["scopes"] = {}
		data["schema_version"] = to_schema_version
		return ""
	push_error(
		(
			"SaveService._migrate_save_envelope: no migration from schema %d to %d"
			% [from_schema_version, to_schema_version]
		)
	)
	return (
		"No save migration from schema version %d to %d"
		% [from_schema_version, to_schema_version]
	)


func _dictionary_value(data: Dictionary, key: String) -> Dictionary:
	var raw_value = data.get(key, {})
	if raw_value is Dictionary:
		var value: Dictionary = raw_value
		return value
	return {}


func _restore_order(node: Node) -> int:
	var value: Variant = node.get("restore_order")
	if value == null:
		return 0
	return int(value)


func _is_inactive_service_registry_child(node: Node) -> bool:
	if ServiceRegistry == null:
		return false
	if node.get_parent() != ServiceRegistry:
		return false
	return not ServiceRegistry.is_registered_instance(node)


func _format_errors(errors: Array[String]) -> String:
	var result := ""
	for error in errors:
		if result != "":
			result += "; "
		result += error
	return result


func _fail_save(reason: String) -> bool:
	push_error(reason)
	save_failed.emit(save_path, reason)
	return false


func _normalize_scope(scope_name: String) -> String:
	var normalized_scope := scope_name.strip_edges()
	if normalized_scope == "":
		return DEFAULT_SCOPE
	return normalized_scope
