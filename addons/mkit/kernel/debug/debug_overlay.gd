class_name DebugOverlay
extends CanvasLayer
## 说明：`DebugOverlay` 是 调试界面 的公开 API 类型，负责承载该领域的可复用运行时数据或行为。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在调试界面中复用这段契约或状态时使用它。
## 示例：`var instance := DebugOverlay.new()`

## DebugOverlay 观察的实体 NodePath；为空时不显示实体状态。
@export var watch_entity_path: NodePath
## 可提供调试状态文本的节点路径；目标节点需暴露约定的状态接口。
@export var status_provider_path: NodePath
## 调试覆盖层是否在启动时可见；关闭后仍可由外部逻辑切换显示。
@export var visible_on_start: bool = true
## 场景自注册的服务 id；不由任何模块提供，不在组合范围内。
const SERVICE_ID: String = "debug"
## 是否显示 ServiceRegistry 中已注册的服务列表。
@export var show_registered_services: bool = true
var _label: Label = null
var _events: EventService = null


func _ready() -> void:
	_label = Label.new()
	add_child(_label)
	visible = visible_on_start
	if ServiceRegistry.has_service(EventService.SERVICE_ID):
		_events = ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService


# 场景自注册的服务归本节点所有：进入场景树时登记（已有其他 DebugOverlay 时不覆盖），离开时注销自己
# （只在注册表仍指向自己时）。
func _enter_tree() -> void:
	if not ServiceRegistry.has_service(SERVICE_ID):
		ServiceRegistry.register_service(SERVICE_ID, self)


func _exit_tree() -> void:
	if ServiceRegistry.has_service(SERVICE_ID) and ServiceRegistry.get_port(SERVICE_ID) == self:
		ServiceRegistry.unregister_service(SERVICE_ID)


func _process(_delta: float) -> void:
	if visible:
		_label.text = _build_text()


## 切换调试 overlay 的可见状态；启用后继续读取观察实体和服务状态。
func toggle() -> void:
	visible = not visible


func _build_text() -> String:
	var lines: Array[String] = []
	if show_registered_services and ServiceRegistry.has_method("get_registered_service_ids"):
		lines.append("Services: %s" % ", ".join(ServiceRegistry.get_registered_service_ids()))
	_append_status_provider_lines(lines)
	var entity := get_node_or_null(watch_entity_path)
	if entity != null:
		var sm := EntityContract.get_state_machine(entity)
		if sm != null:
			lines.append("State: %s" % sm.get_current_path())
			if sm.is_faulted():
				lines.append("State machine faulted")
			if sm.last_failed_transition_reason != "":
				lines.append("Last failed transition: %s" % sm.last_failed_transition_reason)
		var receiver := EntityContract.get_command_receiver(entity)
		if receiver != null and not receiver.command_history.is_empty():
			lines.append("Last command: %s" % receiver.command_history[-1].command_type)
		var health := EntityContract.get_component(entity, "HealthComponent")
		if health != null and "current_hp" in health and health.has_method("get_max_hp"):
			lines.append("HP: %.0f / %.0f" % [health.current_hp, health.get_max_hp()])
	if _events != null and not _events.recent_events.is_empty():
		var recent := _events.recent_events.slice(
			max(0, _events.recent_events.size() - 5), _events.recent_events.size()
		)
		var names: Array[String] = []
		for e in recent:
			names.append(e.event_type)
		lines.append("Recent events: %s" % ", ".join(names))
	return "\n".join(lines)


func _append_status_provider_lines(lines: Array[String]) -> void:
	var provider := get_node_or_null(status_provider_path)
	if provider == null or not provider.has_method("get_debug_status_lines"):
		return
	var raw_lines = provider.call("get_debug_status_lines")
	if raw_lines is Array:
		for line in raw_lines:
			lines.append(str(line))
	elif str(raw_lines) != "":
		lines.append(str(raw_lines))
