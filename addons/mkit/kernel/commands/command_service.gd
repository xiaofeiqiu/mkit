class_name CommandService
extends Node
## 可选命令路由；direct 与 routed 共享 CommandReceiver 准入。
## 通知仅用于观察，通知中的递归 dispatch 被拒绝，不再递归发失败信号。

## 非空命令的投递通知（包含未找到接收器等失败路径）。
signal command_dispatched(command: GameCommand)
## 未被接收器处理的投递及原因。
signal command_failed(command: GameCommand, reason: String)
## 服务注册 id。
const SERVICE_ID: String = "commands"
var _receivers: Dictionary = {}
var _notifying: bool = false


## 登记当前 ready 的 receiver；重复相同绑定幂等，id 冲突或关闭 receiver 拒绝。
func register_receiver(receiver_id: String, receiver: CommandReceiver) -> bool:
	if receiver_id.strip_edges().is_empty() or not is_instance_valid(receiver):
		push_warning("CommandService: invalid receiver registration")
		return false
	var existing = _receivers.get(receiver_id)
	if is_instance_valid(existing) and existing != receiver:
		push_warning("CommandService: duplicate receiver id: " + receiver_id)
		return false
	if not receiver._bind_router(self, receiver_id):
		return false
	_receivers[receiver_id] = receiver
	return true


## 注销路由；expected_receiver 非空时只移除该 receiver 自己的绑定。
func unregister_receiver(receiver_id: String, expected_receiver: CommandReceiver = null) -> void:
	var existing = _receivers.get(receiver_id)
	if expected_receiver != null and existing != expected_receiver:
		return
	_receivers.erase(receiver_id)
	if is_instance_valid(existing):
		(existing as CommandReceiver)._router_unregistered(self, receiver_id)


## 将命令路由至已登记 receiver，返回实际消费结果；通知内的递归路由直接拒绝。
func dispatch(command: GameCommand) -> bool:
	if _notifying or command == null:
		return false
	_notifying = true
	command_dispatched.emit(command)
	_notifying = false
	if command.consumed:
		return _fail(command, "Command already consumed")
	if command.target_id.strip_edges().is_empty():
		return _fail(command, "Missing target_id")
	var receiver = _receivers.get(command.target_id)
	if not is_instance_valid(receiver):
		return _fail(command, "No receiver for target_id: " + command.target_id)
	var handled: bool = receiver.receive_command(command)
	if not handled:
		return _fail(command, "Receiver did not handle command: " + command.command_type)
	return true


func _fail(command: GameCommand, reason: String) -> bool:
	_notifying = true
	command_failed.emit(command, reason)
	_notifying = false
	return false


## 服务关闭时撤销全部登记，不保留接收器或旧 id。
func _on_services_shutdown() -> void:
	for id in _receivers.keys():
		unregister_receiver(id)
