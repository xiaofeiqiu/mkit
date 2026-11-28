class_name WorldService
extends Saveable
## 说明：`WorldService` 是 世界与场景系统 的运行时服务，负责集中处理该领域的跨节点规则和查询。
## 上游：通常由 GameBootstrap、ModuleBootstrap、Mkit 门面或其他领域服务创建或调用。
## 下游：会连接 ContentService、EventService、组件、定义资源或场景节点，不直接依赖具体游戏内容。
## 使用：当项目需要从多个节点共享同一套领域规则或查询入口时使用它。
## 示例：`ServiceRegistry.register_service(WorldService.SERVICE_ID, WorldService.new())`

## 当 `WorldService` 发生 `zone changed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal zone_changed(from_zone_id: String, to_zone_id: String)
## 服务注册 id，供 GameBootstrap、ModuleBootstrap、ServiceRegistry 和 Mkit 查找 `WorldService`。
const SERVICE_ID: String = "world"
## 场景切换后延迟查找 spawn point 的最大重试次数；只供 WorldService 内部 finalize 使用。
const _MAX_FINALIZE_RETRIES: int = 1
## 查找玩家实体时使用的 Godot 分组名称。
@export var player_group: String = "player"
## WorldService 当前所在 ZoneDefinition id。
var current_zone_id: String = ""
var _pending_zone_id: String = ""
var _pending_spawn_id: String = ""
## WorldService 使用的 SceneService 引用；切换区域时通过它加载场景。
var scene_router: SceneService = null
var _connected_scene_router: SceneService = null
var _save: SaveService = null


func _ready() -> void:
	if save_id == "":
		save_id = "world"


## 初始化钩子：取得 SceneService 并连接其 `scene_changed`，向 SaveService 注册 `world.zone` scope；
## 必需依赖 scenes 或 core 的 save 缺失时返回 `ERR_UNCONFIGURED`。
func _on_services_ready() -> Error:
	_resolve_services()
	_save = ServiceRegistry.get_port(SaveService.SERVICE_ID) as SaveService
	if scene_router == null or _save == null:
		return ERR_UNCONFIGURED
	_save.register_saveable_scope(self)
	return OK


## 关闭钩子：注销存档 scope、断开 `scene_changed` 并清除进行中的 zone 切换；任何状态下都可以安全调用。
func _on_services_shutdown() -> void:
	if _save != null and is_instance_valid(_save):
		_save.unregister_saveable_scope(self)
	_save = null
	if (
		_connected_scene_router != null
		and is_instance_valid(_connected_scene_router)
		and _connected_scene_router.scene_changed.is_connected(_on_scene_changed)
	):
		_connected_scene_router.scene_changed.disconnect(_on_scene_changed)
	_connected_scene_router = null
	scene_router = null
	_pending_zone_id = ""
	_pending_spawn_id = ""


## 声明 WorldService 写入 `scopes` 的 zone scope；由 SaveService.save_game 调用。
func get_save_scopes() -> Array[String]:
	return ["world.zone"]


## 导出当前 zone、pending zone 和 pending spawn；scope 不是 `world.zone` 时返回空 Dictionary。
func get_save_payload_for_scope(scope: String) -> Dictionary:
	if scope.strip_edges() != "world.zone":
		return {}
	return {
		"current_zone_id": current_zone_id,
		"pending_zone_id": _pending_zone_id,
		"pending_spawn_id": _pending_spawn_id
	}


## 从 `world.zone` scope 恢复 zone 状态；必要时通过 SceneService 切回保存的 zone scene。
func apply_save_payload_for_scope(scope: String, data: Dictionary) -> bool:
	if scope.strip_edges() != "world.zone":
		return false
	var previous_zone_id := current_zone_id
	current_zone_id = str(data.get("current_zone_id", current_zone_id))
	_pending_zone_id = str(data.get("pending_zone_id", _pending_zone_id))
	_pending_spawn_id = str(data.get("pending_spawn_id", _pending_spawn_id))
	_restore_loaded_zone_scene(previous_zone_id, current_zone_id)
	return true


func _resolve_services() -> void:
	if scene_router == null:
		scene_router = Mkit.scenes()
	_bind_scene_router()


func _bind_scene_router() -> void:
	if scene_router == _connected_scene_router:
		return
	if (
		_connected_scene_router != null
		and _connected_scene_router.scene_changed.is_connected(_on_scene_changed)
	):
		_connected_scene_router.scene_changed.disconnect(_on_scene_changed)
	_connected_scene_router = scene_router
	if scene_router != null and not scene_router.scene_changed.is_connected(_on_scene_changed):
		scene_router.scene_changed.connect(_on_scene_changed)


## 按 ZoneDefinition id 请求切换场景；会记录 pending zone/spawn，并通过 SceneService.change_scene 进入目标 scene_path。
## 当前已有 pending 切换、zone 缺失或 SceneService 缺失时返回 false。
func go_to_zone(zone_id: String, spawn_id: String = "") -> bool:
	_resolve_services()
	if _pending_zone_id != "":
		return false
	var definition := get_zone(zone_id)
	if definition == null:
		return false
	if scene_router == null:
		return false
	_pending_zone_id = zone_id
	_pending_spawn_id = spawn_id if spawn_id != "" else definition.default_spawn_id
	if not scene_router.change_scene(definition.scene_path):
		_pending_zone_id = ""
		_pending_spawn_id = ""
		return false
	return true


## 返回 current_zone_id 对应的 ZoneDefinition；尚未进入 zone 或 content 缺失时返回 null。
func get_current_zone() -> ZoneDefinition:
	return get_zone(current_zone_id)


## 从 ContentService 读取 ZoneDefinition；ContentService 未注册或 zone id 缺失时返回 null。
func get_zone(zone_id: String) -> ZoneDefinition:
	var content := Mkit.content()
	if content == null:
		return null
	return content.get_resource(zone_id) as ZoneDefinition


## 查找指定 SpawnPoint 和 player_group 中的玩家节点，并把玩家 global_position 移到 spawn。
## spawn 或玩家缺失时返回 false，不改变 current_zone_id。
func place_player_at_spawn(spawn_id: String) -> bool:
	var spawn := _find_spawn_point(spawn_id)
	if spawn == null:
		return false
	var player := _find_player()
	if player == null:
		return false
	player.global_position = spawn.global_position
	return true


func _on_scene_changed(_scene_path: String) -> void:
	if _pending_zone_id == "":
		return
	_finalize_zone_entry.call_deferred(_MAX_FINALIZE_RETRIES)


func _finalize_zone_entry(retries_left: int) -> void:
	if _pending_zone_id == "":
		return
	if not place_player_at_spawn(_pending_spawn_id):
		if retries_left > 0:
			_finalize_zone_entry.call_deferred(retries_left - 1)
			return
		push_warning(
			(
				"WorldService: could not place player at spawn '%s' while entering zone '%s'"
				% [_pending_spawn_id, _pending_zone_id]
			)
		)
	var from_zone_id := current_zone_id
	var to_zone_id := _pending_zone_id
	_pending_zone_id = ""
	_pending_spawn_id = ""
	_publish_zone_entry(from_zone_id, to_zone_id)


func _restore_loaded_zone_scene(from_zone_id: String, to_zone_id: String) -> void:
	if to_zone_id == "":
		return
	_resolve_services()
	if scene_router == null or scene_router.current_scene_path == "":
		return
	var definition := get_zone(to_zone_id)
	if definition == null or definition.scene_path == "":
		return
	if scene_router.current_scene_path == definition.scene_path:
		return
	var saved_pending_zone_id := _pending_zone_id
	var saved_pending_spawn_id := _pending_spawn_id
	_pending_zone_id = ""
	_pending_spawn_id = ""
	if not scene_router.change_scene(definition.scene_path):
		_pending_zone_id = saved_pending_zone_id
		_pending_spawn_id = saved_pending_spawn_id
		return
	_publish_zone_entry(from_zone_id, to_zone_id)


func _publish_zone_entry(from_zone_id: String, to_zone_id: String) -> void:
	current_zone_id = to_zone_id
	zone_changed.emit(from_zone_id, to_zone_id)
	var events := Mkit.events()
	if events != null:
		events.emit_domain_event(WorldEvents.zone_changed(from_zone_id, to_zone_id))
		events.emit_domain_event(
			DomainEvent.create("zone_entered", to_zone_id, "", {"zone_id": to_zone_id})
		)
	var definition := get_zone(to_zone_id)
	if definition != null and definition.bgm_id != "":
		var audio := _get_audio()
		if audio != null:
			audio.play_music(definition.bgm_id)


func _find_spawn_point(spawn_id: String) -> Node2D:
	var tree := get_tree()
	if tree == null:
		return null
	for node in tree.get_nodes_in_group(SpawnPoint.GROUP):
		var spawn := node as SpawnPoint
		if spawn != null and spawn.spawn_id == spawn_id:
			return spawn
	return null


func _find_player() -> Node2D:
	var tree := get_tree()
	if tree == null:
		return null
	var players := tree.get_nodes_in_group(player_group)
	if players.is_empty():
		return null
	return players[0] as Node2D


func _get_audio() -> AudioService:
	return Mkit.audio()
