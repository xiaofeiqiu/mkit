class_name ActionService
extends Node
## 跨帧动作 runner。唯一同步接受接缝在准入之后、实际 start 之前。
## 不拥有新的时钟；保留 TimeService 的帧推进规则。

## 实际开始且尚未在启动钩子中取消的动作通知。
signal action_started(action: GameAction)
## 正常完成动作退休时的观察通知。
signal action_completed(action: GameAction)
## 已接受动作的取消通知；包括尚未 start 即取消。
signal action_cancelled(action: GameAction, reason: String)
## 服务注册 id。
const SERVICE_ID: String = "actions"
## 同步领域提交结果：拒绝、接受、接受后关闭（无需启动）。
enum CommitOutcome { REJECTED, ACCEPTED, ACCEPTED_CANCELLED }
## 当前已接受并开始的动作，terminal 在下一次推进时幂等退休。
var active_actions: Array[GameAction] = []
var _time: TimeService
var _starting: Dictionary = {}
var _accepting: bool = true


## 初始化 core 的 TimeService 依赖。
func _on_services_ready() -> Error:
	_time = ServiceRegistry.get_port(TimeService.SERVICE_ID) as TimeService
	_accepting = _time != null
	return OK if _accepting else ERR_UNCONFIGURED


## 同步接受期间不允许显式关闭服务组合。
func _services_shutdown_blocker() -> String:
	return "action start in progress" if not _starting.is_empty() else ""


## 撤销服务连接；业务实体应先在 stopping 阶段卸载。
func _on_services_shutdown() -> void:
	_accepting = false
	for action in active_actions:
		_disconnect_action(action)
	active_actions.clear()
	_time = null


## 验证 action/context/source 后才调用可选 commit；返回非 null 表示已接受，
## 不表示正常开始或完成。callback 必须同步返回 CommitOutcome，不得跨帧保存。
func start_action(
	action: GameAction, ctx: ActionContext, commit_before_start: Callable = Callable()
) -> GameAction:
	if not _accepting or ServiceRegistry.is_shutting_down() or not EntityContract.is_live_node(self):
		return null
	if action == null or ctx == null or _starting.has(action) or not action.is_available_to_start():
		return null
	if not commit_before_start.is_null() and not commit_before_start.is_valid():
		return null
	if not action._reserve_context(ctx):
		return null
	var root := EntityContract.resolve_entity_root(action.get_bound_source())
	if root != null and not root.begin_runtime_operation():
		action._release_reservation()
		return null
	_starting[action] = true
	var outcome: int = CommitOutcome.ACCEPTED
	if commit_before_start.is_valid():
		var result = commit_before_start.call()
		if typeof(result) != TYPE_INT or result not in [CommitOutcome.REJECTED, CommitOutcome.ACCEPTED, CommitOutcome.ACCEPTED_CANCELLED]:
			push_error("ActionService: invalid commit outcome")
			outcome = CommitOutcome.REJECTED
		else:
			outcome = result
	if outcome == CommitOutcome.REJECTED:
		action._release_reservation()
		_finish_start(action, root)
		return null
	action._accept_reserved()
	action.cancelled.connect(_on_action_cancelled)
	var reason := action.source_failure_reason()
	if outcome == CommitOutcome.ACCEPTED_CANCELLED or not reason.is_empty():
		action._cancel_unstarted(reason if not reason.is_empty() else "commit_cancelled")
		_disconnect_action(action)
		_finish_start(action, root)
		return action
	active_actions.append(action)
	action._start_reserved()
	if not action.cancelled_flag:
		action_started.emit(action)
		if not action.is_finished():
			action._cancel_if_invalid()
	_finish_start(action, root)
	return action


func _finish_start(action: GameAction, root: EntityRoot) -> void:
	_starting.erase(action)
	if is_instance_valid(root):
		root.end_runtime_operation()


func _process(delta: float) -> void:
	_resolve_time_service()
	var scaled_delta := _time.get_scaled_delta(delta) if is_instance_valid(_time) else delta
	for action in active_actions.duplicate():
		if not active_actions.has(action) or _starting.has(action):
			continue
		if action == null:
			active_actions.erase(action)
			continue
		# Re-evaluate per item, not once per batch. A prior action can queue_free B.
		if not action.is_finished() and not action._cancel_if_invalid():
			action.update(scaled_delta)
		if action.is_finished():
			_retire(action)


## 取消本次实际 source 匹配的动作；不读取可能已失效的 context.source。
func cancel_actions_for_source(source: Node, reason: String = "") -> void:
	if not is_instance_valid(source):
		return
	for action in active_actions.duplicate():
		if action != null and active_actions.has(action) and action.get_bound_source() == source:
			action.cancel(reason)


func _retire(action: GameAction) -> void:
	if not active_actions.has(action):
		return
	active_actions.erase(action)
	_disconnect_action(action)
	if action.finished and not action.cancelled_flag:
		action_completed.emit(action)


func _disconnect_action(action: GameAction) -> void:
	if action != null and action.cancelled.is_connected(_on_action_cancelled):
		action.cancelled.disconnect(_on_action_cancelled)


func _on_action_cancelled(action: GameAction, reason: String) -> void:
	action_cancelled.emit(action, reason)


func _resolve_time_service() -> void:
	if not is_instance_valid(_time) and ServiceRegistry.has_service(TimeService.SERVICE_ID):
		_time = ServiceRegistry.get_port(TimeService.SERVICE_ID) as TimeService
