extends Node
## 说明：`ServiceRegistry` 是唯一的 autoload：保存服务查找表，并拥有 `GameBootstrap` 组合出的服务及其关闭责任。
## 上游：`GameBootstrap` 经 `adopt_services()` 交入组合出的服务；场景节点（如 `UIManager`）与测试替身经 `register_service()` 登记。
## 下游：按初始化逆序调用拥有服务的生命周期钩子并释放它们；不依赖任何具体服务。
## 使用：查找用 `Mkit` 门面或 `get_port()`。拥有的服务在运行期不可注销或替换，需要不同实现时在启动前经 `ModuleCatalog.replace()` 换入。
## 示例：`var events := ServiceRegistry.get_port(EventService.SERVICE_ID) as EventService`
##
## 服务的生命周期钩子（鸭子类型，均为可选）：
## - `_on_services_ready() -> Error`：`GameBootstrap` 按初始化顺序调用；返回值不是 `OK`（包括没有返回值）即初始化失败。
## - `_services_shutdown_blocker() -> String`：显式关闭前查询，返回非空字符串表示现在不能安全关闭（例如原生场景切换已执行、无法撤回），整次关闭被拒绝且不改变任何状态。只读，不得有副作用。
## - `_on_services_stopping() -> void`：显式关闭的第一阶段，按初始化逆序调用，此时所有服务都完整可用；停止仍会使用服务的外部活动（例如卸载本服务进入的业务场景）。
## - `_on_services_shutdown() -> void`：撤销本服务在初始化与运行期间产生的全部外部影响；任何状态下都必须能安全调用（从未初始化、初始化中途失败、已经关闭过）；不得假设节点仍在场景树中，不得调用可选依赖。


var _services: Dictionary = {}
# 拥有的服务 id，按初始化顺序。
var _owned_ids: PackedStringArray = PackedStringArray()
# 关闭进行中：拒绝重入关闭、adopt_services()、对拥有 id 的注销与替换；查找照常可用。
var _shutting_down: bool = false


## 以 service_id 登记一个不被拥有的服务（场景自注册服务、测试替身）；空 id、null service 或重复 id 会输出 error 并返回 false。
## 登记方负责在对象释放前调用 `unregister_service()`。
func register_service(service_id: String, service: Object) -> bool:
	var id := service_id.strip_edges()
	if id == "":
		push_error("ServiceRegistry.register_service: service_id is empty")
		return false
	if service == null:
		push_error("ServiceRegistry.register_service: service is null for id %s" % service_id)
		return false
	if _services.has(id):
		push_error("Service already registered: %s. Use replace_service() for intentional overrides." % id)
		return false
	_services[id] = service
	return true


## 替换一个不被拥有的登记；目标 id 缺失、被拥有、空 id 或 null service 会输出 error 并返回 false。
func replace_service(service_id: String, service: Object) -> bool:
	var id := service_id.strip_edges()
	if id == "":
		push_error("ServiceRegistry.replace_service: service_id is empty")
		return false
	if service == null:
		push_error("ServiceRegistry.replace_service: service is null for id %s" % service_id)
		return false
	if not _services.has(id):
		push_error("ServiceRegistry.replace_service: missing service id %s" % id)
		return false
	if _owned_ids.has(id):
		push_error(
			"ServiceRegistry.replace_service: %s is owned by the module composition and cannot be replaced at runtime; replace its module with ModuleCatalog.replace() before boot" % id
		)
		return false
	_services[id] = service
	return true


## 检查去空白后的 service_id 是否已经登记；不会输出 missing-service warning。
func has_service(service_id: String) -> bool:
	return _services.has(service_id.strip_edges())


## 低层服务查找入口；缺失时会输出 warning。kernel 内部可直接使用，game/module 代码优先使用 `Mkit` 门面。
func get_port(service_id: String) -> Object:
	var id := service_id.strip_edges()
	if id == "":
		push_warning("ServiceRegistry.get_port: service_id is empty")
		return null
	var service := _services.get(id, null) as Object
	if service == null:
		push_warning("Missing service: %s" % id)
		return null
	return service


## `service` 是否是某个已登记 id（拥有或不拥有）的实例。
func is_registered_instance(service: Object) -> bool:
	return service != null and _services.values().has(service)


## 返回当前已登记 service id 的排序列表（含拥有与不拥有的登记），供调试、文档示例和测试断言使用。
func get_registered_service_ids() -> Array[String]:
	var ids: Array[String] = []
	for service_id in _services.keys():
		ids.append(str(service_id))
	ids.sort()
	return ids


## 移除一个不被拥有的登记并返回 true；空 id 输出 warning，缺失 id 返回 false，拥有的 id 输出 error 并返回 false。
func unregister_service(service_id: String) -> bool:
	var id := service_id.strip_edges()
	if id == "":
		push_warning("ServiceRegistry.unregister_service: service_id is empty")
		return false
	if _owned_ids.has(id):
		push_error(
			"ServiceRegistry.unregister_service: %s is owned by the module composition; it is released by shutdown_owned_services() or at application exit" % id
		)
		return false
	return _services.erase(id)


## 只供 `GameBootstrap`：按字典的插入顺序（即初始化顺序）登记 service_id → 服务实例并取得所有权，Node 服务挂到注册表下。
## 服务必须是 Node 或 RefCounted。任一 id 无效或已登记、服务无效或已有父节点、关闭进行中时输出 error、一个也不登记并返回 false。
## Node 服务在全部登记完成后依次入树，此时触发它们的 `_ready()`。
func adopt_services(ordered_services: Dictionary) -> bool:
	if _shutting_down:
		push_error("ServiceRegistry.adopt_services: refused while owned services are shutting down")
		return false
	var errors: Array[String] = []
	for service_id in ordered_services:
		var id := str(service_id).strip_edges()
		var service := ordered_services[service_id] as Object
		if typeof(service_id) != TYPE_STRING or id == "" or id != str(service_id):
			errors.append("invalid service id '%s'" % service_id)
		elif _services.has(id):
			errors.append("service id %s is already registered" % id)
		if service == null:
			errors.append("service %s is null" % service_id)
		elif not (service is Node or service is RefCounted):
			errors.append("service %s must be a Node or RefCounted" % service_id)
		elif service is Node and (service as Node).get_parent() != null:
			errors.append("service %s already has a parent" % service_id)
	if not errors.is_empty():
		push_error("ServiceRegistry.adopt_services: nothing adopted: %s" % "; ".join(errors))
		return false
	for service_id in ordered_services:
		_services[service_id] = ordered_services[service_id]
		_owned_ids.append(service_id)
	for service_id in ordered_services:
		var node := ordered_services[service_id] as Node
		if node != null:
			node.name = _service_node_name(node)
			add_child(node)
	return true


## 返回拥有的服务 id，按初始化顺序。
func get_owned_service_ids() -> PackedStringArray:
	return _owned_ids.duplicate()


## 拥有的服务是否正在关闭。
func is_shutting_down() -> bool:
	return _shutting_down


## 显式关闭（启动回滚、测试、headless 入口）。依次：
## 1. 逆序查询 `_services_shutdown_blocker()`；任一服务报告不能关闭时输出 error、不改变任何状态并返回 false；
## 2. 逆序调用 `_on_services_stopping()`（例如 `SceneService` 卸载它进入的业务场景，使业务代码不再使用服务）；
## 3. 逆序调用 `_on_services_shutdown()`，期间全部服务仍登记、可以查找；
## 4. 逆序注销并释放：Node 服务移出并 `free()`，RefCounted 服务释放引用。
## 整个过程中拥有的 id 仍受保护；重入调用输出 error 并返回 false。没有拥有的服务时直接返回 true；非拥有的登记原样保留。
## 调用方负责事先移除不是由 `SceneService` 进入、却仍在使用服务的节点。
func shutdown_owned_services() -> bool:
	if _shutting_down:
		push_error("ServiceRegistry.shutdown_owned_services: already shutting down (reentrant call refused)")
		return false
	if _owned_ids.is_empty():
		return true
	var order := _reverse_owned_ids()
	var blockers: Array[String] = []
	for service_id in order:
		var service := _services.get(service_id) as Object
		if service != null and service.has_method("_services_shutdown_blocker"):
			var blocker := str(service.call("_services_shutdown_blocker"))
			if blocker != "":
				blockers.append("%s: %s" % [service_id, blocker])
	if not blockers.is_empty():
		push_error("ServiceRegistry.shutdown_owned_services: refused, nothing changed: %s" % "; ".join(blockers))
		return false
	_shutting_down = true
	_call_hook(order, "_on_services_stopping")
	_call_hook(order, "_on_services_shutdown")
	for service_id in order:
		var service := _services.get(service_id) as Object
		_services.erase(service_id)
		_owned_ids.remove_at(_owned_ids.find(service_id))
		var node := service as Node
		if node != null and is_instance_valid(node):
			if node.get_parent() != null:
				node.get_parent().remove_child(node)
			node.free()
	_shutting_down = false
	return true


## 先 `shutdown_owned_services()`，再清空其余登记（不释放非拥有的对象）。关闭被拒绝或正在关闭时返回 false 且什么也不清空。
func clear() -> bool:
	if not shutdown_owned_services():
		return false
	_services.clear()
	return true


func _exit_tree() -> void:
	_shutdown_on_exit()


# 应用退出路径：当前场景与本节点的子节点已经离开场景树（引擎的退出顺序），只调用关闭钩子并丢弃引用；
# Node 服务随本节点由引擎正常释放，不重复释放。退出时引擎已完成待执行的原生场景切换，因此不查询 blocker、
# 不调用 stopping 阶段。
func _shutdown_on_exit() -> void:
	if _shutting_down or _owned_ids.is_empty():
		return
	_shutting_down = true
	_call_hook(_reverse_owned_ids(), "_on_services_shutdown")
	_owned_ids = PackedStringArray()
	_services.clear()
	_shutting_down = false


func _call_hook(order: PackedStringArray, hook: String) -> void:
	for service_id in order:
		var service := _services.get(service_id) as Object
		if service != null and is_instance_valid(service) and service.has_method(hook):
			service.call(hook)


func _reverse_owned_ids() -> PackedStringArray:
	var order := _owned_ids.duplicate()
	order.reverse()
	return order


func _service_node_name(service: Node) -> String:
	var script := service.get_script() as Script
	if script != null and script.get_global_name() != &"":
		return str(script.get_global_name())
	return service.get_class()
