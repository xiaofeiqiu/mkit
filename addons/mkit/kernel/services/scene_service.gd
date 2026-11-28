class_name SceneService
extends Node
## 说明：`SceneService` 是整场景切换的唯一入口，复用 Godot 的原生切换 `SceneTree.change_scene_to_node()`，并在新场景确认进入后才报告成功。
## 上游：由 `GameBootstrap`（进入初始场景）、`WorldService`、游戏代码或 `Mkit.scenes()` 调用。
## 下游：只调用 `SceneTree`；不依赖其他服务。
## 使用：`change_scene()` 同步校验并接受请求，原生切换在下一次空闲时执行；确认进入后发出 `scene_changed`，失败时发出 `scene_change_failed`。同一时间只处理一个请求。
## 示例：`if Mkit.scenes().change_scene("res://scenes/main.tscn"): await Mkit.scenes().scene_changed`

## 请求被接受、原生切换尚未执行时发出。
signal scene_change_requested(scene_path: String)
## 新场景已经成为 `SceneTree.current_scene` 后发出；此时 `current_scene_path` 已更新。
signal scene_changed(scene_path: String)
## 请求被拒绝或已接受的请求没有进入时发出。reason：`transition_pending`、`empty_scene_path`、`scene_not_found`、`load_failed`、`instantiate_failed`、`no_scene_tree`、`native_error_<code>`、`superseded`（等待确认时另有代码直接切换了场景）、`not_entered`（原生切换已执行，但帧号前进后仍未进入，例如待进入的实例被别处释放）。
signal scene_change_failed(scene_path: String, reason: String)
## 服务注册 id，供 `GameBootstrap`、`ServiceRegistry` 和 `Mkit` 查找 `SceneService`。
const SERVICE_ID: String = "scenes"
## 最近一次确认进入的场景路径；只在 `scene_changed` 发出前更新，请求被接受或失败时不变。
var current_scene_path: String = ""

var _pending_path: String = ""
var _pending_boot_entry: bool = false
# 请求被接受、原生调用之前持有的实例；原生调用之后归引擎所有，改为只记录 instance id。
var _pending_node: Node = null
var _pending_node_id: int = 0
# 原生调用之后收到的 SceneTree.process_frame 次数；-1 表示原生调用尚未执行。
var _frames_since_native: int = -1
var _connected_tree: SceneTree = null
# 最近一次由本服务确认进入的场景实例 id；显式关闭时据此卸载业务场景。
var _entered_scene_id: int = 0


## 请求切换到 `scene_path`。同步完成校验、加载与实例化后接受请求并返回 true，原生切换在下一次空闲时执行；
## 确认进入后发出 `scene_changed(scene_path)`。已有待处理的请求、路径为空、文件不存在、加载或实例化失败时
## 发出 `scene_change_failed` 并返回 false，不改变任何状态。
## `boot_entry` 只由 `GameBootstrap` 传入：已接受的初始场景请求没有进入时视为致命错误，应用以退出码 1 退出。
func change_scene(scene_path: String, boot_entry: bool = false) -> bool:
	if _reject_if_pending(scene_path):
		return false
	var reason := ""
	var node: Node = null
	if scene_path == "":
		reason = "empty_scene_path"
	elif not ResourceLoader.exists(scene_path, "PackedScene"):
		reason = "scene_not_found"
	else:
		var packed := load(scene_path) as PackedScene
		if packed == null:
			reason = "load_failed"
		else:
			node = packed.instantiate()
			if node == null:
				reason = "instantiate_failed"
			elif _scene_tree() == null:
				node.free()
				node = null
				reason = "no_scene_tree"
	if reason != "":
		scene_change_failed.emit(scene_path, reason)
		return false
	_pending_path = scene_path
	_pending_boot_entry = boot_entry
	_pending_node = node
	_frames_since_native = -1
	scene_change_requested.emit(scene_path)
	_execute_native_change.call_deferred()
	return true


## 是否有已接受、尚未确认进入或失败的请求。
func is_transition_pending() -> bool:
	return _pending_path != ""


# 已有待处理请求时发出 transition_pending 并返回 true。上一个请求的实例已经是 current_scene 时
# （例如新场景在自己的 _ready() 中发起下一次切换：引擎在 _ready() 之后才发出 SceneTree.scene_changed），
# 先确认进入、发出 scene_changed，再接受新请求。供覆写 change_scene() 的子类复用。
func _reject_if_pending(scene_path: String) -> bool:
	if _frames_since_native >= 0 and _pending_instance_is_current():
		_confirm()
	if not is_transition_pending():
		return false
	scene_change_failed.emit(scene_path, "transition_pending")
	return true


## 重新加载最近一次确认进入的场景；没有记录路径或已有待处理请求时返回 false。
func reload_current_scene() -> bool:
	if current_scene_path == "":
		return false
	return change_scene(current_scene_path)


## 显式关闭前的检查：原生切换已经执行、尚未确认进入时无法撤回，返回原因以拒绝本次关闭
## （否则新场景会在服务释放后进入并使用它们）；等待 `scene_changed` 或 `scene_change_failed` 后再关闭。
func _services_shutdown_blocker() -> String:
	if _frames_since_native >= 0 and not _pending_instance_is_current():
		return "native scene change to %s is in progress and cannot be cancelled" % _pending_path
	return ""


## 显式关闭的第一阶段（全部服务仍可用）：取消原生调用尚未执行的请求，并卸载本服务进入、仍是当前场景的业务场景，
## 使业务代码在服务释放前离开场景树。由其他代码直接切入的场景不在此处理。
func _on_services_stopping() -> void:
	var business_scene_id := _entered_scene_id
	if _frames_since_native >= 0 and _pending_instance_is_current():
		business_scene_id = _pending_node_id
	_cancel_pending()
	_entered_scene_id = 0
	var tree := _scene_tree()
	if tree != null and tree.current_scene != null and tree.current_scene.get_instance_id() == business_scene_id:
		tree.unload_current_scene()


## 关闭钩子：原生调用尚未执行时取消请求并释放保存的实例；原生调用已经执行时（引擎的切换无法撤回）只断开连接、
## 清除状态。两种情况都不再发出任何信号，也不触发致命退出。任何状态下都可以安全调用。
func _on_services_shutdown() -> void:
	_cancel_pending()
	_entered_scene_id = 0


func _execute_native_change() -> void:
	if _pending_node == null:
		return
	var tree := _scene_tree()
	if tree == null:
		_discard_pending_node()
		_fail("no_scene_tree")
		return
	var node := _pending_node
	var error := tree.change_scene_to_node(node)
	if error != OK:
		_discard_pending_node()
		_fail("native_error_%d" % error)
		return
	_pending_node = null
	_pending_node_id = node.get_instance_id()
	_frames_since_native = 0
	_connected_tree = tree
	tree.scene_changed.connect(_on_tree_scene_changed)
	tree.process_frame.connect(_on_tree_process_frame)


func _on_tree_scene_changed() -> void:
	if _frames_since_native < 0 or _connected_tree == null:
		return
	if _pending_instance_is_current():
		_confirm()
	else:
		_fail("superseded")


# 兜底：引擎在原生调用之后开始的第一次 SceneTree.process() 末尾刷新场景切换。process_frame 在 process() 开头发出，
# 原生调用若发生在物理步或上一帧末尾的延迟调用中，第一次 process_frame 仍早于刷新；第二次一定晚于刷新。
func _on_tree_process_frame() -> void:
	if _frames_since_native < 0:
		return
	_frames_since_native += 1
	if _frames_since_native >= 2:
		_fail("not_entered")


func _confirm() -> void:
	var path := _pending_path
	var boot_entry := _pending_boot_entry
	var entered_id := _pending_node_id
	_clear_pending()
	_entered_scene_id = entered_id
	current_scene_path = path
	scene_changed.emit(path)
	if boot_entry:
		print("[mkit] application ready: entered %s" % path)


func _fail(reason: String) -> void:
	var path := _pending_path
	var boot_entry := _pending_boot_entry
	_clear_pending()
	scene_change_failed.emit(path, reason)
	if boot_entry:
		push_error("[mkit] initial scene %s was accepted but not entered (%s); quitting" % [path, reason])
		_quit_on_fatal_entry(1)


# 内部方法：致命的初始场景进入失败时退出应用。只为让 mkit 自己的测试替换退出动作而单独存在，不属于公开 API。
func _quit_on_fatal_entry(exit_code: int) -> void:
	var tree := _scene_tree()
	if tree != null:
		tree.quit(exit_code)


func _cancel_pending() -> void:
	_discard_pending_node()
	_clear_pending()


func _discard_pending_node() -> void:
	if _pending_node != null and is_instance_valid(_pending_node):
		_pending_node.free()
	_pending_node = null


func _clear_pending() -> void:
	if _connected_tree != null:
		if _connected_tree.scene_changed.is_connected(_on_tree_scene_changed):
			_connected_tree.scene_changed.disconnect(_on_tree_scene_changed)
		if _connected_tree.process_frame.is_connected(_on_tree_process_frame):
			_connected_tree.process_frame.disconnect(_on_tree_process_frame)
	_connected_tree = null
	_pending_path = ""
	_pending_boot_entry = false
	_pending_node = null
	_pending_node_id = 0
	_frames_since_native = -1


func _pending_instance_is_current() -> bool:
	if _connected_tree == null:
		return false
	var current := _connected_tree.current_scene
	return current != null and current.get_instance_id() == _pending_node_id


func _scene_tree() -> SceneTree:
	if is_inside_tree():
		return get_tree()
	return Engine.get_main_loop() as SceneTree
