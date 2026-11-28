class_name StateMachine
extends RefCounted
## 单一的扁平/层级状态机。显式注册、启动、驱动和停止，不拥有时间。
## owner 应持有机器并在销毁前 stop；owner、State 回指均为弱引用。
## Blackboard 与 ctx 不得保存指向机器、状态或 owner 的强引用环。
## 同步观察者只读；Guard 不得修改业务数据。没有任意 hook 的事务回滚。

## 每次外层操作最多尝试的转换次数（包含 no-op 和失败）。
const MAX_TRANSITIONS_PER_OPERATION: int = 64

## 一次完整转换成功后的通知；观察者可读取最终活动路径。
signal state_changed(from_path: String, to_path: String, reason: String)
## 路径、Guard 或连锁超限失败；不会为 busy 重入递归发出。
signal transition_failed(from_path: String, to_path: String, reason: String)

## 外层操作及其不可重入阶段。
enum _Phase { IDLE, CHECK, GUARD, HOOK, NOTIFY, STOP, RESTORE }

var _phase: _Phase = _Phase.IDLE
var _owner_ref: WeakRef
var _blackboard: Blackboard = Blackboard.new()
var _last_failure: String = ""
var _frozen: bool = false
var _faulted: bool = false
var _states: Dictionary[String, State] = {}
var _parents: Dictionary[String, String] = {}
var _active: Array[String] = []
var _pending: Array[Dictionary] = []

## 业务 owner。未指定 owner 的独立机器合法；已绑定 owner 释放后拒绝驱动。
var owner: Object:
	get:
		return _owner_ref.get_ref() as Object if _owner_ref != null else null
	set(_value):
		push_warning("StateMachine.owner is read-only")

## 每台机器独立持有的临时共享数据，不进入 snapshot。
var blackboard: Blackboard:
	get:
		return _blackboard
	set(_value):
		push_warning("StateMachine.blackboard is read-only")

## 最近一次失败原因；fault 期间保留连锁超限诊断直到显式 stop。
var last_failed_transition_reason: String:
	get:
		return _last_failure
	set(_value):
		push_warning("StateMachine.last_failed_transition_reason is read-only")


func _init(runtime_owner: Object = null) -> void:
	if runtime_owner != null:
		_owner_ref = weakref(runtime_owner)


## 是否正在执行外层操作（含通知和 FIFO 消费）。
func is_busy() -> bool:
	return _phase != _Phase.IDLE


## 是否因连锁超限进入 sticky fault；仅显式 stop 可清除。
func is_faulted() -> bool:
	return _faulted


## 命令准入。false 表示 rejected 而不是合法 unhandled。
func can_accept_command() -> bool:
	return not is_busy() and not _faulted and not _active.is_empty() and _owner_valid()


## 按父级先于子级注册。首次成功启动/恢复后拓扑永久冻结。
func add_state(state: State, parent_path: String = "") -> bool:
	if is_busy() or _frozen:
		return _reject("registration requires an idle, unfrozen machine")
	if state == null or not _valid_id(state.id):
		return _reject("invalid state id")
	if not state.initial_child_id.is_empty() and not _valid_id(state.initial_child_id):
		return _reject("invalid initial child id")
	if not parent_path.is_empty() and not _states.has(parent_path):
		return _reject("unknown parent path: " + parent_path)
	var path := state.id if parent_path.is_empty() else parent_path + "/" + state.id
	if _states.has(path):
		return _reject("duplicate state path: " + path)
	if not state._bind(self):
		return _reject("state is already registered")
	_states[path] = state
	_parents[path] = parent_path
	return true


## 从 stopped 进入目标及其默认子链；bool 仅表示初始转换成功。
## 调用方必须另行检查 is_faulted()，因为初始 enter 可以产生连锁。
func start(initial_path: String, ctx: Dictionary = {}) -> bool:
	if is_busy() or _faulted or not _active.is_empty() or not _owner_valid():
		return _reject("start requires an idle, stopped, non-faulted machine with a valid owner")
	_begin()
	var error := _graph_error()
	var accepted := false
	if not error.is_empty():
		_fail(initial_path, error)
	else:
		accepted = _execute(initial_path, ctx.duplicate(true))
		if accepted:
			_drain(1)
	_end()
	return accepted


## 显式 teardown：不执行退出 Guard，不允许 exit 排队；保留拓扑和 Blackboard。
## stopped 时幂等；成功后清除 sticky fault。
func stop(ctx: Dictionary = {}) -> bool:
	if is_busy():
		return _reject("stop is not allowed during an operation")
	if not _owner_valid():
		return _reject("stop requires a live owner to execute teardown hooks")
	_begin()
	var previous := get_current_path()
	_phase = _Phase.STOP
	var copied := ctx.duplicate(true)
	while not _active.is_empty():
		var path: String = _active.back()
		_states[path].exit(copied)
		_active.pop_back()
	_pending.clear()
	_faulted = false
	_last_failure = ""
	if not previous.is_empty():
		_emit_changed(previous, "", str(copied.get("reason", "stop")))
	_end()
	return true


## 空闲时同步转换并排空 FIFO；返回原始转换结果，不代表后续请求成功。
func transition_to(path: String, ctx: Dictionary = {}) -> bool:
	if not can_accept_command():
		return _reject("transition requires an idle, running, non-faulted machine with a valid owner")
	_begin()
	var result := _execute(path, ctx.duplicate(true))
	_drain(1)
	_end()
	return result


## 钩子内排队；空闲时同步执行及 drain。true 只表示请求已接收。
## Guard、通知、恢复与显式停止阶段禁止请求。
func request_transition(path: String, ctx: Dictionary = {}) -> bool:
	if _faulted or not _owner_valid():
		return _reject("transition request rejected: faulted or invalid owner")
	if is_busy():
		if _phase != _Phase.HOOK:
			return _reject("transition request is not allowed in the current operation phase")
		_pending.append({"path": path, "ctx": ctx.duplicate(true)})
		return true
	if _active.is_empty():
		return _reject("transition request requires a running machine")
	_begin()
	_pending.append({"path": path, "ctx": ctx.duplicate(true)})
	_drain(0)
	_end()
	return true


## 由活动末端向根冒泡。true 仅表示意图已消费；不标记 GameCommand.consumed。
## 未消费 hook 留下的请求被丢弃，整个冒泡完成后才执行合法 FIFO。
func handle_command(cmd: GameCommand) -> bool:
	if not can_accept_command() or cmd == null or cmd.consumed:
		return _reject("command rejected: not ready, null or already consumed")
	_begin()
	_phase = _Phase.HOOK
	var handled := false
	for i in range(_active.size() - 1, -1, -1):
		var before := _pending.size()
		if _states[_active[i]].handle_command(cmd):
			handled = true
			break
		if _pending.size() > before:
			_pending.resize(before)
			_reject("unhandled command hook queued a transition")
	_drain(0)
	_end()
	return handled


## 实时驱动：根到末端各一次；整个活动链完成后才消费 FIFO。
## 不读取时间；负数或非有限 delta 被拒绝。
func update(delta: float) -> void:
	if not can_accept_command() or not is_finite(delta) or delta < 0.0:
		_reject("update rejected: not ready or invalid delta")
		return
	_begin()
	_phase = _Phase.HOOK
	for path in _active:
		_states[path].update(delta)
	_drain(0)
	_end()


## 当前活动末端的完整逻辑路径；stopped 时为空。
func get_current_path() -> String:
	return _active.back() if not _active.is_empty() else ""


## 查询路径是否为活动链的精确成员；不使用字符串前缀匹配。
func is_in(path: String) -> bool:
	return _active.has(path)


## 只在技术稳定点返回独立的活动路径字典；非法状态返回空字典。
## 业务检查点合法性由 owner 另行保证。
func snapshot() -> Dictionary:
	if not can_accept_command() or not _pending.is_empty():
		_reject("snapshot requires an idle, running, non-faulted machine with an empty queue")
		return {}
	return {"active_path": get_current_path()}


## 仅 stopped 机器可恢复。严格验证 schema 与 canonical 活动末端。
## 成功后清空 Blackboard，调用根到末端的 restore 钩子，不调用 enter 或 Guard。
## 返回非空错误数组表示校验失败，原活动链和 Blackboard 保持不变。
func restore(data: Dictionary, ctx: Dictionary = {}) -> Array[String]:
	var errors: Array[String] = []
	if is_busy() or _faulted or not _active.is_empty() or not _owner_valid():
		errors.append("restore requires an idle, stopped, non-faulted machine with a valid owner")
		_reject(errors[0])
		return errors
	_begin()
	var error := _graph_error()
	var chain: Array[String] = []
	if not error.is_empty():
		errors.append(error)
	elif data.size() != 1 or not data.has("active_path") or typeof(data["active_path"]) != TYPE_STRING:
		errors.append("invalid snapshot schema: expected exactly active_path: String")
	else:
		var path: String = data["active_path"]
		chain = _canonical_chain(path)
		if chain.is_empty() or chain.back() != path:
			errors.append("snapshot active_path is not a canonical state path: " + path)
	if not errors.is_empty():
		_last_failure = errors[0]
		_end()
		return errors
	_frozen = true
	_blackboard.clear()
	_active = chain
	_phase = _Phase.RESTORE
	var copied := ctx.duplicate(true)
	for path in _active:
		_states[path].restore(copied)
	_end()
	return errors


func _owner_valid() -> bool:
	return _owner_ref == null or is_instance_valid(owner)


func _reject(reason: String) -> bool:
	push_warning("StateMachine: " + reason)
	return false


func _valid_id(value: String) -> bool:
	if value.is_empty() or value != value.strip_edges() or value == "." or value == ".." or "/" in value:
		return false
	for i in range(value.length()):
		var code := value.unicode_at(i)
		if code < 32 or (code >= 127 and code <= 159):
			return false
	return true


func _graph_error() -> String:
	for path in _states:
		var child := _states[path].initial_child_id
		if not child.is_empty() and not _states.has(path + "/" + child):
			return "missing initial child: " + path + "/" + child
	return ""


func _canonical_chain(path: String) -> Array[String]:
	var chain: Array[String] = []
	if not _states.has(path):
		return chain
	var cursor := path
	while not cursor.is_empty():
		chain.push_front(cursor)
		cursor = _parents[cursor]
	cursor = path
	while not _states[cursor].initial_child_id.is_empty():
		cursor += "/" + _states[cursor].initial_child_id
		if not _states.has(cursor):
			chain.clear()
			return chain
		chain.append(cursor)
	return chain


func _begin() -> void:
	_phase = _Phase.CHECK
	_last_failure = ""


func _end() -> void:
	_phase = _Phase.IDLE


func _emit_changed(from_path: String, to_path: String, reason: String) -> void:
	_phase = _Phase.NOTIFY
	state_changed.emit(from_path, to_path, reason)
	_phase = _Phase.CHECK


func _fail(target: String, reason: String) -> bool:
	_last_failure = reason
	_phase = _Phase.NOTIFY
	transition_failed.emit(get_current_path(), target, reason)
	_phase = _Phase.CHECK
	return false


func _execute(target: String, ctx: Dictionary) -> bool:
	_phase = _Phase.CHECK
	if not _owner_valid():
		return _fail(target, "invalid owner")
	var chain := _canonical_chain(target)
	if chain.is_empty():
		return _fail(target, "unknown or invalid state path: " + target)
	if chain == _active:
		return true
	var previous := get_current_path()
	var common := 0
	while common < mini(_active.size(), chain.size()) and _active[common] == chain[common]:
		common += 1
	_phase = _Phase.GUARD
	for i in range(_active.size() - 1, common - 1, -1):
		var path := _active[i]
		var denial := _states[path].can_exit(ctx)
		if not denial.is_empty():
			return _fail(target, "can_exit %s: %s" % [path, denial])
	for i in range(common, chain.size()):
		var path := chain[i]
		var denial := _states[path].can_enter(ctx)
		if not denial.is_empty():
			return _fail(target, "can_enter %s: %s" % [path, denial])
	# Freeze before any lifecycle hook, even if drain subsequently faults.
	_frozen = true
	_phase = _Phase.HOOK
	for i in range(_active.size() - 1, common - 1, -1):
		_states[_active[i]].exit(ctx)
		_active.pop_back()
	for i in range(common, chain.size()):
		_active.append(chain[i])
		_states[chain[i]].enter(ctx)
	_emit_changed(previous, get_current_path(), str(ctx.get("reason", "")))
	return true


func _drain(attempted: int) -> void:
	while not _pending.is_empty():
		if attempted >= MAX_TRANSITIONS_PER_OPERATION:
			var target: String = _pending[0]["path"]
			_faulted = true
			_pending.clear()
			_fail(target, "chain_limit_exceeded")
			return
		var next: Dictionary = _pending.pop_front()
		var path: String = next["path"]
		var ctx: Dictionary = next["ctx"]
		attempted += 1
		_execute(path, ctx)
