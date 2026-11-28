class_name GameAction
extends RefCounted
## 说明：`GameAction` 是动作管线的行为基类，负责统一启动、更新、取消、完成和附带效果触发。
## 上游：通常由需要前摇、持续时间、取消窗口或统一 effect 链的 controller、状态或内容资源创建。
## 下游：会通过 `EffectService` 触发配置好的 `GameEffect`，不直接依赖具体游戏内容。
## effects 是 core 的可选依赖（用到时明确报错）：动作带有要执行的效果、而组合中没有 effects 时输出 error，这些效果不执行；
## 没有效果的动作不需要 effects。
## 使用：当行为需要跨帧生命周期、可取消流程或数据驱动效果链时使用；普通同步查询或数值变化可直接调用组件、领域服务或 `EffectService`。
## 示例：`var instance := GameAction.new()`

## 当 `GameAction` 发生 `completed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal completed(action: GameAction)
## 当 `GameAction` 发生 `cancelled` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal cancelled(action: GameAction, reason: String)
## 引用的 action id；为空字符串表示未绑定，使用前应由调用方处理缺失情况。
var action_id: String = ""
## 当前执行上下文；动作启动后供阶段逻辑、条件和效果读取。
var context: ActionContext = null
## 动作已运行的秒数；每次 update 后累加，用于判断持续时间和阶段切换。
var elapsed: float = 0.0
## 动作是否已经完成；完成后 ActionService 会从 active_actions 中移除它。
var finished: bool = false
## 动作是否已经被取消；取消完成后不会再触发正常完成逻辑。
var cancelled_flag: bool = false
## 取消动作时可匹配的标签；用于按类型批量终止动作。
var cancel_tags: Array[String] = []
## 动作启动时按顺序执行的效果列表。
var on_start_effects: Array[GameEffect] = []
## 动作正常完成时按顺序执行的效果列表。
var on_complete_effects: Array[GameEffect] = []
## 动作被取消时按顺序执行的效果列表。
var on_cancel_effects: Array[GameEffect] = []



var _reserved: bool = false
var _accepted: bool = false
var _started: bool = false
var _source_ref: WeakRef
var _root_ref: WeakRef

## 一次执行的实际 source；不随调用方修改 context.source 而改变。
func get_bound_source() -> Node:
	return _source_ref.get_ref() as Node if _source_ref != null else null


## 当前实例是否可用于一次新的动作；terminal 或已预留的实例不可复用。
func is_available_to_start() -> bool:
	return not _reserved and not _started and not is_finished()


## 查询本次绑定的生命周期。真正无源动作合法；已释放或改变归属的源拒绝。
func source_failure_reason() -> String:
	if not _reserved or context == null:
		return "missing_action_binding"
	if _source_ref == null:
		return "" if typeof(context.source) == TYPE_NIL else "source_changed"
	var source := get_bound_source()
	if not is_instance_valid(source):
		return "source_freed"
	if context.source != source:
		return "source_changed"
	var root := EntityContract.resolve_entity_root(source)
	if _root_ref != null:
		var original := _root_ref.get_ref() as EntityRoot
		if not is_instance_valid(original) or original != root:
			return "source_root_changed"
	elif root != null:
		return "source_root_changed"
	return EntityContract.source_lifecycle_failure(source)


func _reserve_context(ctx: ActionContext) -> bool:
	if not is_available_to_start() or ctx == null:
		return false
	if typeof(ctx.source) != TYPE_NIL:
		if not is_instance_valid(ctx.source) or not EntityContract.source_lifecycle_failure(ctx.source).is_empty():
			return false
		_source_ref = weakref(ctx.source)
		var root := EntityContract.resolve_entity_root(ctx.source)
		if root != null:
			_root_ref = weakref(root)
	context = ctx
	_reserved = true
	return true


func _release_reservation() -> void:
	if _accepted or _started or is_finished():
		return
	context = null
	_reserved = false
	_source_ref = null
	_root_ref = null


func _accept_reserved() -> void:
	_accepted = _reserved


func _start_reserved() -> void:
	if not _accepted or _started or is_finished():
		return
	var reason := source_failure_reason()
	if not reason.is_empty():
		_cancel_unstarted(reason)
		return
	_started = true
	elapsed = 0.0
	_on_start()
	if cancelled_flag:
		return
	reason = source_failure_reason()
	if not reason.is_empty():
		if not is_finished():
			cancel(reason)
		return
	_fire_effects(on_start_effects + _resolve_effects(context))
	if not is_finished():
		reason = source_failure_reason()
		if not reason.is_empty():
			cancel(reason)


func _cancel_unstarted(reason: String) -> void:
	if not _accepted or _started or is_finished():
		return
	cancelled_flag = true
	cancelled.emit(self, reason)


func _cancel_if_invalid() -> bool:
	if is_finished():
		return true
	var reason := source_failure_reason()
	if reason.is_empty():
		return false
	cancel(reason)
	return true


func _has_safe_cancel_context() -> bool:
	if context == null:
		return false
	if _source_ref == null:
		return typeof(context.source) == TYPE_NIL
	var source := get_bound_source()
	return is_instance_valid(source) and context.source == source


## 直接同步启动一次动作。无效 source 或重复实例不执行业务 hook。
func start(ctx: ActionContext) -> void:
	if not _reserve_context(ctx):
		push_warning("GameAction.start: action or source rejected")
		return
	_accept_reserved()
	_start_reserved()


## 仅推进已启动且 source 仍有效的动作。每次 hook 后再次检查关闭状态。
func update(delta: float) -> void:
	if not _started or is_finished() or _cancel_if_invalid():
		return
	elapsed += delta
	_on_update(delta)
	if not is_finished():
		_cancel_if_invalid()


## 取消已接受的动作；未实际启动时不运行取消 hook/effects。
## 已失效 source/context 仅安全终止并报告生命周期错误。
func cancel(reason: String = "") -> void:
	if not _accepted or is_finished():
		return
	if not _started:
		_cancel_unstarted(reason)
		return
	cancelled_flag = true
	if _has_safe_cancel_context():
		_on_cancel(reason)
		_fire_effects(on_cancel_effects)
	else:
		push_error("GameAction: source or context invalid during cancellation: " + reason)
	cancelled.emit(self, reason)


## 在不可逆 completion 之前重新验证已绑定 source。
## 通过后开始的 completion 不因其内部通知请求关闭而回滚。
func complete() -> void:
	if not _started or is_finished() or _cancel_if_invalid():
		return
	finished = true
	_on_complete()
	_fire_effects(on_complete_effects + _resolve_effects(context))
	completed.emit(self)


## 返回 action 是否已经完成或取消；ActionService 用它从 active_actions 中移除实例。
func is_finished() -> bool:
	return finished or cancelled_flag


## 检查 cancel_tags 是否包含指定 tag；用于按来源或动作类型批量取消。
func can_cancel_with(tag: String) -> bool:
	return cancel_tags.has(tag)


func _fire_effects(effects: Array[GameEffect]) -> void:
	if effects.is_empty():
		return
	if not ServiceRegistry.has_service(EffectService.SERVICE_ID):
		push_error(
			"GameAction %s: module 'effects' is not composed; %d effect(s) were not executed" % [action_id, effects.size()]
		)
		return
	var svc := ServiceRegistry.get_port(EffectService.SERVICE_ID) as EffectService
	svc.execute_many(effects, context)


func _resolve_effects(_ctx: ActionContext) -> Array[GameEffect]:
	return []


## GameAction 启动 hook；ActionService 调用后子类可初始化移动、计时或效果状态。
func _on_start() -> void:
	pass


## GameAction 更新 hook；ActionService 每帧传入 delta，子类可推进计时或移动。
func _on_update(delta: float) -> void:
	pass


## GameAction 取消 hook；流程中断时接收 reason，子类可清理临时状态。
func _on_cancel(reason: String) -> void:
	pass


## GameAction 完成 hook；流程成功结束时调用，子类可提交最终效果或清理状态。
func _on_complete() -> void:
	pass
