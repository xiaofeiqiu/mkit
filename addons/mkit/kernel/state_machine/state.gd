class_name State
extends RefCounted
## 节点无关的状态。由 StateMachine 持有；回指使用弱引用。
## 业务持久数据属于 owner。Guard 必须只读；生命周期钩子内通过
## request_transition 排队，退出时清理本次 activation 的临时资源。

var _id: String = ""
var _initial_child_id: String = ""
var _bound: bool = false
var _machine_ref: WeakRef

## 状态的局部标识。注册成功后不可修改。
var id: String:
	get:
		return _id
	set(value):
		if _bound:
			push_warning("State.id is frozen after registration")
			return
		_id = value

## 默认直接子状态的局部标识，空表示不下沉。注册后不可修改。
var initial_child_id: String:
	get:
		return _initial_child_id
	set(value):
		if _bound:
			push_warning("State.initial_child_id is frozen after registration")
			return
		_initial_child_id = value

## 持有本状态的机器；机器释放后为 null。
var machine: StateMachine:
	get:
		return _machine_ref.get_ref() as StateMachine if _machine_ref != null else null
	set(_value):
		push_warning("State.machine is read-only")

## 当前业务所有者；状态不保活 owner。
var owner: Object:
	get:
		var sm := machine
		return sm.owner if sm != null else null
	set(_value):
		push_warning("State.owner is read-only")

## 所属机器的临时共享数据；未绑定或机器已释放时为 null。
var blackboard: Blackboard:
	get:
		var sm := machine
		return sm.blackboard if sm != null else null
	set(_value):
		push_warning("State.blackboard is read-only")


func _init(state_id: String = "", default_child_id: String = "") -> void:
	id = state_id
	initial_child_id = default_child_id


func _bind(sm: StateMachine) -> bool:
	if _bound:
		return false
	_bound = true
	_machine_ref = weakref(sm)
	return true


## 请求转换；钩子内只表示已入队，不保证最终转换成功。
func request_transition(path: String, ctx: Dictionary = {}) -> bool:
	var sm := machine
	if sm == null:
		push_warning("Cannot request transition without a live machine")
		return false
	return sm.request_transition(path, ctx)


## 进入状态。此时本状态已成为活动链末端。
func enter(_ctx: Dictionary) -> void:
	pass


## 退出状态。此时本状态仍是活动链末端。
func exit(_ctx: Dictionary) -> void:
	pass


## 实时驱动钩子；逻辑模拟不依赖帧更新。
func update(_delta: float) -> void:
	pass


## 返回 true 表示消费命令意图；false 不得留下业务副作用或转移请求。
func handle_command(_cmd: GameCommand) -> bool:
	return false


## 空字符串允许进入，非空字符串是拒绝原因。只读，不得排队转换。
func can_enter(_ctx: Dictionary) -> String:
	return ""


## 空字符串允许退出，非空字符串是拒绝原因。显式 stop 不执行 Guard。
func can_exit(_ctx: Dictionary) -> String:
	return ""


## 从已还原的 owner model 重建临时接线；不得重放 enter 副作用或请求转换。
func restore(_ctx: Dictionary) -> void:
	pass
