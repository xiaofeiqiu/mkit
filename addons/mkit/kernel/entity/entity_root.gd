class_name EntityRoot
extends CharacterBody2D
## 实体的组合与生命周期所有者。只在完整装配后发布 runtime ready。
## 纯对象状态机由派生实体按需创建，只有本根节点进行物理帧驱动。
## 同步回调可标记 closing/queue_free；实际拆树必须在外层操作返回后执行。

## 实体的 Identity 子节点缓存。
var identity: EntityIdentity
## 实体的 CommandReceiver 子节点缓存。
var command_receiver: CommandReceiver

## 实体当前 activation 的初始化和关闭阶段。
enum _RuntimePhase { DETACHED, INITIALIZING, READY, FAILED, CLOSING }
var _runtime_phase: _RuntimePhase = _RuntimePhase.DETACHED
var _machine: StateMachine
var _machine_required: bool = false
var _components_ready: bool = false
var _attaching: bool = false
var _external_initialization: bool = false
var _finalizing: bool = false
var _operation_depth: int = 0
var _tearing_down: bool = false
var _teardown_complete: bool = false
var _initialization_error: String = ""
var _fault_reported: bool = false


func _enter_tree() -> void:
	_attaching = true
	_runtime_phase = _RuntimePhase.INITIALIZING
	_components_ready = false
	_teardown_complete = false
	_initialization_error = ""
	_fault_reported = false
	set_physics_process(false)


func _ready() -> void:
	_components_ready = true
	if not _external_initialization:
		finalize_runtime()
	_attaching = false


func _physics_process(delta: float) -> void:
	if is_runtime_ready() and _machine != null:
		_machine.update(delta)
	_report_machine_fault()


func _exit_tree() -> void:
	if not prepare_for_detach():
		push_error("EntityRoot: raw detach during an active runtime operation: " + str(name))
	_runtime_phase = _RuntimePhase.DETACHED
	_attaching = false
	_components_ready = false
	_external_initialization = false
	identity = null
	command_receiver = null
	request_ready()


## 实体持有的纯状态机；不需要状态机的实体合法返回 null。
func get_state_machine() -> StateMachine:
	return _machine


## 完整初始化成功、源及其祖先有效、必需状态机无 fault 时允许业务操作。
## 不检查 machine.is_busy()：状态自己的 hook 可发起合法的业务动作。
func is_runtime_ready() -> bool:
	return (
		_runtime_phase == _RuntimePhase.READY
		and _has_live_runtime_attachment()
		and (_machine != null or not _machine_required)
		and (_machine == null or (not _machine.is_faulted() and not _machine.get_current_path().is_empty()))
	)


## 自身或上层实体显式关闭，或不再处于有效树生命周期。关闭不表示已完成 teardown。
func is_runtime_closing() -> bool:
	return _runtime_phase == _RuntimePhase.CLOSING or not _has_live_runtime_attachment()


func _has_live_runtime_attachment() -> bool:
	if not EntityContract.is_live_node(self):
		return false
	# A parent entity can close synchronously without queue_free. Every enclosing
	# entity must still admit this attachment, including after initial enter.
	var parent_root := EntityContract.resolve_entity_root(get_parent())
	return parent_root == null or not parent_root.is_runtime_closing()


## 对离树候选执行一次由根节点持有的同步外部装配。
## assemble 必须同步配置并挂载当前实体，完成全部输入后返回 bool；不允许 await 或拆树。
## 根节点持有装配 hold，回调返回 true 且当前 activation 仍可初始化后才执行唯一 finalization。
## 回调内公开 finalize_runtime() 一律拒绝；失败时调用者负责回收候选。
func initialize_external_runtime(assemble: Callable) -> bool:
	if (
		is_inside_tree() or _runtime_phase != _RuntimePhase.DETACHED
		or _operation_depth != 0 or _external_initialization or not assemble.is_valid()
	):
		return false
	_external_initialization = true
	_operation_depth += 1
	var assembled: Variant = assemble.call()
	var accepted := false
	if typeof(assembled) == TYPE_BOOL and assembled and is_runtime_initializing():
		accepted = _finalize_runtime()
	if not accepted:
		fail_runtime_initialization("external_assembly_failed")
	_external_initialization = false
	end_runtime_operation()
	return accepted


## 是否仍处于有效装配阶段；spawner 在每个同步授予通知后重新检查。
func is_runtime_initializing() -> bool:
	return _runtime_phase == _RuntimePhase.INITIALIZING and _has_live_runtime_attachment()


## 初始化阶段由组件报告不可发布的失败；失败不退化为无状态机的 ready 实体。
func fail_runtime_initialization(reason: String) -> void:
	if _runtime_phase != _RuntimePhase.INITIALIZING:
		return
	_initialization_error = reason
	_runtime_phase = _RuntimePhase.FAILED
	set_physics_process(false)
	push_warning("EntityRoot initialization failed: %s: %s" % [name, reason])


## 场景直接初始化的公开入口；外部装配期间不允许观察者提前发布。
## 已 ready 的重复调用幂等，真正的 finalization 由根节点统一执行。
func finalize_runtime() -> bool:
	if _external_initialization:
		return false
	return _finalize_runtime()


func _finalize_runtime() -> bool:
	if _finalizing:
		return false
	if _runtime_phase == _RuntimePhase.READY:
		return is_runtime_ready()
	if not _components_ready or _runtime_phase != _RuntimePhase.INITIALIZING:
		return false
	if not _has_live_runtime_attachment():
		fail_runtime_initialization("invalid_attachment")
		return false
	_finalizing = true
	_operation_depth += 1
	_machine_required = _requires_state_machine()
	var configured := is_runtime_initializing() and _configure_state_machine()
	var machine_ready := (
		(_machine == null and not _machine_required)
		or (_machine != null and _machine.can_accept_command())
	)
	var accepted := (
		configured and machine_ready and is_runtime_initializing()
	)
	if accepted:
		# No user hook between publishing ready and registering the receiver.
		_runtime_phase = _RuntimePhase.READY
		var receiver := get_command_receiver_node()
		if receiver != null and not receiver._publish_runtime_ready():
			_runtime_phase = _RuntimePhase.INITIALIZING
			accepted = false
	if accepted:
		set_physics_process(_machine != null)
	else:
		fail_runtime_initialization("state_machine_or_receiver_initialization_failed")
		if _machine != null:
			_machine.stop()
			_machine = null
	_finalizing = false
	end_runtime_operation()
	return accepted


## 仅在派生配置 hook 内安装并启动机器；机器必须属于当前实体。
func start_state_machine(machine: StateMachine, initial_path: String, ctx: Dictionary = {}) -> bool:
	if not _finalizing or not is_runtime_initializing() or _machine != null:
		return false
	if machine == null or machine.owner != self:
		return false
	_machine = machine
	return machine.start(initial_path, ctx) and not machine.is_faulted()


## 同步业务操作 hold；仅 ready 实体可以开始，允许同一实体内合法嵌套。
func begin_runtime_operation() -> bool:
	if not is_runtime_ready():
		return false
	_operation_depth += 1
	return true


## 释放一个同步 hold。不会自动重试关闭或启动新的操作。
func end_runtime_operation() -> void:
	if _operation_depth <= 0:
		push_error("EntityRoot: unbalanced runtime operation")
		return
	_operation_depth -= 1


## 关闭新业务准入、驱动与路由。允许在同步 hook 中调用；不执行 teardown hook。
func begin_runtime_closing() -> void:
	if _runtime_phase == _RuntimePhase.DETACHED:
		return
	_runtime_phase = _RuntimePhase.CLOSING
	set_physics_process(false)
	var receiver := get_command_receiver_node()
	if is_instance_valid(receiver):
		receiver.close_runtime_connection()


## 操作边界上的显式卸载；busy/dispatch/hold 期间拒绝且不提前关闭。
## 原生离树由 _exit_tree 调用同一幂等流程。
func prepare_for_detach() -> bool:
	if _teardown_complete:
		return true
	var receiver := get_command_receiver_node()
	if (
		_tearing_down or _attaching or _operation_depth > 0 or (_machine != null and _machine.is_busy())
		or (is_instance_valid(receiver) and receiver.is_dispatching())
	):
		return false
	_tearing_down = true
	begin_runtime_closing()
	if _machine != null:
		_machine.stop()
	_on_runtime_stopping()
	if ServiceRegistry.has_service(ActionService.SERVICE_ID):
		var actions := ServiceRegistry.get_port(ActionService.SERVICE_ID) as ActionService
		if is_instance_valid(actions):
			actions.cancel_actions_for_source(self, "entity_exit")
	_machine = null
	_teardown_complete = true
	_tearing_down = false
	return true


func _requires_state_machine() -> bool:
	return false


func _configure_state_machine() -> bool:
	return true


func _on_runtime_stopping() -> void:
	pass


func _report_machine_fault() -> void:
	if _machine != null and _machine.is_faulted() and not _fault_reported:
		_fault_reported = true
		push_error("EntityRoot state machine fault: %s: %s" % [name, _machine.last_failed_transition_reason])
		begin_runtime_closing()


## 读取当前对象中的 `entity_identity`；未找到时返回 null、空集合或该 API 的默认值。
func get_entity_identity() -> EntityIdentity:
	if not is_instance_valid(identity):
		identity = get_node_or_null("EntityIdentity") as EntityIdentity
	return identity


## 读取当前对象中的 `command_receiver_node`；未找到时返回 null、空集合或该 API 的默认值。
func get_command_receiver_node() -> CommandReceiver:
	if not is_instance_valid(command_receiver):
		command_receiver = get_node_or_null("CommandReceiver") as CommandReceiver
	return command_receiver


## 读取当前对象中的 `entity_id`；未找到时返回 null、空集合或该 API 的默认值。
func get_entity_id() -> String:
	var resolved_identity := get_entity_identity()
	if resolved_identity == null:
		return name
	return resolved_identity.entity_id


## 读取当前对象中的 `component`；未找到时返回 null、空集合或该 API 的默认值。
func get_component(component_name: Variant) -> Node:
	return get_contract_node("Components", component_name)


## 读取当前对象中的 `controller`；未找到时返回 null、空集合或该 API 的默认值。
func get_controller(controller_name: Variant) -> Node:
	return get_contract_node("Controllers", controller_name)


## 从约定容器中按节点名或脚本类型读取成员；Components、Controllers 和 Presentation 共用同一查找规则。
func get_contract_node(container: String, member: Variant) -> Node:
	if container.strip_edges() == "":
		return null
	if member is String or member is StringName:
		return get_node_or_null("%s/%s" % [container, str(member)])
	if member is Script:
		var container_node := get_node_or_null(container) as Node
		if container_node == null:
			return null
		for child in container_node.get_children():
			if child != null and child.get_script() == member:
				return child
	return null


## 检查当前集合或对象是否包含 `contract_node`；缺失或空值时返回 false。
func has_contract_node(container: String, member: Variant) -> bool:
	return get_contract_node(container, member) != null
