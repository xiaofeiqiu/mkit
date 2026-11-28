class_name CommandReceiver
extends Node
## 命令接收器。统一 direct/routed 准入，只有真正未消费时才执行 fallback。
## 可选依赖 commands：不存在时保留 direct 命令；存在时可按 receiver_id 路由。
## 实体 receiver 的 readiness 由 EntityRoot 的唯一 finalization 发布。

## 路由 id；应在实体装配期间配置。
@export var receiver_id: String = ""
## 是否在 ready 后自动登记到可选 CommandService。
@export var auto_register: bool = true
## 最近通过准入的命令；被拒绝的命令不写入历史。
var command_history: Array[GameCommand] = []
## 历史长度上限。
var max_history: int = 20

var _root: EntityRoot
var _ready_for_commands: bool = false
var _closing: bool = false
var _dispatching: bool = false
var _registered_router: CommandService
var _registered_id: String = ""


func _enter_tree() -> void:
	_root = EntityContract.resolve_entity_root(self)
	_closing = false
	_ready_for_commands = false
	set_process(false)


func _ready() -> void:
	if receiver_id.is_empty() and _root != null:
		var identity := _root.get_entity_identity()
		if identity != null:
			receiver_id = identity.entity_id
	_ready_for_commands = true
	if _root == null:
		_publish_runtime_ready()


func _process(_delta: float) -> void:
	if not _attachment_ready():
		set_process(false)
		return
	if not _publish_runtime_ready():
		push_error("CommandReceiver: late route registration failed: " + receiver_id)
		close_runtime_connection()
		if is_instance_valid(_root):
			_root.begin_runtime_closing()


func _exit_tree() -> void:
	if is_instance_valid(_root):
		_root.begin_runtime_closing()
	close_runtime_connection()
	_ready_for_commands = false
	request_ready()


## 是否处于完整同步投递操作（包括 fallback）。
func is_dispatching() -> bool:
	return _dispatching


## 幂等停止接收与迟到注册，注销当前准确的 router/id。
func close_runtime_connection() -> void:
	_closing = true
	set_process(false)
	_unregister_router()


## 在装配或显式运行期配置 id。未 ready 时仅保存配置，不注册。
func configure_receiver_id(id: String) -> void:
	if id.is_empty() or id == receiver_id:
		return
	_unregister_router()
	receiver_id = id
	if _attachment_ready() and not _publish_runtime_ready():
		close_runtime_connection()
		if is_instance_valid(_root):
			_root.begin_runtime_closing()


## 接受未消费的命令；busy、fault、未 ready、closing 等拒绝不进入 fallback。
func receive_command(command: GameCommand) -> bool:
	if command == null or command.consumed or _dispatching or not _attachment_ready():
		return false
	var machine := _root.get_state_machine() if _root != null else null
	if machine != null and not machine.can_accept_command():
		return false
	_dispatching = true
	_record_command(command)
	var handled := false
	if machine != null:
		handled = machine.handle_command(command)
		_root._report_machine_fault()
	if not handled and _attachment_ready():
		var current := _root.get_state_machine() if _root != null else null
		if current == machine and (current == null or current.can_accept_command()):
			handled = handle_unhandled_command(command)
	if handled:
		command.mark_consumed()
	_dispatching = false
	return handled


## 子类仅在合法未消费或无机/standalone 路径中处理命令。
func handle_unhandled_command(_command: GameCommand) -> bool:
	return false


func _record_command(command: GameCommand) -> void:
	command_history.append(command)
	while command_history.size() > maxi(0, max_history):
		command_history.pop_front()


func _attachment_ready() -> bool:
	if not _ready_for_commands or _closing or not EntityContract.is_live_node(self):
		return false
	if _root != null:
		return is_instance_valid(_root) and EntityContract.resolve_entity_root(self) == _root and _root.is_runtime_ready()
	return EntityContract.resolve_entity_root(self) == null


func _publish_runtime_ready() -> bool:
	if not _attachment_ready():
		return false
	if not auto_register or receiver_id.is_empty() or is_instance_valid(_registered_router):
		set_process(false)
		return true
	if not ServiceRegistry.has_service(CommandService.SERVICE_ID):
		set_process(true)
		return true
	var router := ServiceRegistry.get_port(CommandService.SERVICE_ID) as CommandService
	if not is_instance_valid(router):
		return false
	var registered := router.register_receiver(receiver_id, self)
	set_process(false)
	return registered


func _bind_router(router: CommandService, id: String) -> bool:
	if not _attachment_ready():
		return false
	if is_instance_valid(_registered_router):
		return _registered_router == router and _registered_id == id
	_registered_router = router
	_registered_id = id
	return true


func _router_unregistered(router: CommandService, id: String) -> void:
	if _registered_router == router and _registered_id == id:
		_registered_router = null
		_registered_id = ""


func _unregister_router() -> void:
	var router := _registered_router
	var id := _registered_id
	_registered_router = null
	_registered_id = ""
	if is_instance_valid(router):
		router.unregister_receiver(id, self)
