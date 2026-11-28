class_name ModuleCatalog
extends RefCounted
## 说明：`ModuleCatalog` 是启动前的模块目录：登记模块、在启动前受约束地替换模块，并把请求的模块补齐依赖、排成初始化顺序。
## 上游：`GameBootstrap` 先调用 `KernelModules.register()`，再调用游戏覆写的 `_register_modules()`。
## 下游：`resolve()` 返回的有序模块列表交给 `GameBootstrap` 创建服务。
## 使用：`add()` 登记新模块；`replace()` 换入同一模块的子类实现（契约见下）；`resolve()` 由 `GameBootstrap` 调用。
## 示例：`catalog.replace(MkitModule.define("combat", ["effects"], {CombatService.SERVICE_ID: MyCombat}))`
##
## 排序：先放 `core`，再按请求列表的顺序做深度优先后序遍历，`requires` 按声明顺序访问；同一输入总是得到同一顺序，
## 被依赖的模块总在前面。重复请求或显式请求 `core` 不报错；可选依赖不参与排序。
##
## 替换契约：只能替换已登记的模块（包括 `core`，例如测试换入确定性的 RandomService 子类）；id 相同；声明的服务 id 集合与原模块完全相同；每个服务类与原模块
## 对应的类相同或是它的子类；`requires` 包含原模块的全部 `requires`。违反时记录错误并返回 false，之后的
## `resolve()` 因目录有错误而失败。替换只发生在启动前，运行期不能替换拥有的服务。

## kernel 核心模块的 id；隐含为所有模块的依赖。
const CORE_ID := "core"

var _modules: Dictionary = {}
var _errors: Array[String] = []


## 登记一个新模块；模块无效或 id 重复时记录错误（见 `get_errors()`）并返回 false。
func add(module: MkitModule) -> bool:
	var problems := _declaration_problems(module)
	if problems.is_empty() and _modules.has(module.id):
		problems.append("duplicate module id '%s'" % module.id)
	if not problems.is_empty():
		_record("ModuleCatalog.add", problems)
		return false
	_modules[module.id] = module
	return true


## 按替换契约换入已登记模块的另一种实现；违反契约时记录错误并返回 false，原模块保留。
func replace(module: MkitModule) -> bool:
	var problems := _declaration_problems(module)
	if problems.is_empty():
		problems = _replacement_problems(module)
	if not problems.is_empty():
		_record("ModuleCatalog.replace", problems)
		return false
	_modules[module.id] = module
	return true


## 目录中是否有该模块。
func has_module(module_id: String) -> bool:
	return _modules.has(module_id)


## 返回已登记的模块；没有时返回 null。
func get_module(module_id: String) -> MkitModule:
	return _modules.get(module_id, null) as MkitModule


## 返回登记与替换时记录的全部错误。
func get_errors() -> Array[String]:
	return _errors.duplicate()


## 补齐 `requested` 的传递依赖并返回初始化顺序；目录有错误、模块未知（报告引用路径）或依赖成环（报告完整环）时
## 把原因追加到 `errors` 并返回空数组。
func resolve(requested: PackedStringArray, errors: Array[String]) -> Array[MkitModule]:
	var ordered: Array[MkitModule] = []
	if not _errors.is_empty():
		errors.append_array(_errors)
		return ordered
	if not _modules.has(CORE_ID):
		errors.append("module catalog has no '%s' module" % CORE_ID)
		return ordered
	var state := {}
	var local_errors: Array[String] = []
	var roots := PackedStringArray([CORE_ID])
	roots.append_array(requested)
	for module_id in roots:
		_visit(module_id, PackedStringArray(), state, ordered, local_errors)
	if not local_errors.is_empty():
		errors.append_array(local_errors)
		return [] as Array[MkitModule]
	return ordered


func _visit(
	module_id: String,
	path: PackedStringArray,
	state: Dictionary,
	ordered: Array[MkitModule],
	errors: Array[String]
) -> void:
	var visit_state: String = state.get(module_id, "")
	if visit_state == "done":
		return
	var chain := path.duplicate()
	chain.append(module_id)
	if visit_state == "visiting":
		var start := chain.find(module_id)
		errors.append("dependency cycle: %s" % " -> ".join(chain.slice(start)))
		return
	var module := _modules.get(module_id, null) as MkitModule
	if module == null:
		if path.is_empty():
			errors.append("unknown module '%s' (listed in modules)" % module_id)
		else:
			errors.append("unknown module '%s' (required via %s)" % [module_id, " -> ".join(chain)])
		state[module_id] = "done"
		return
	state[module_id] = "visiting"
	if module_id != CORE_ID:
		_visit(CORE_ID, chain, state, ordered, errors)
	for dependency in module.requires:
		_visit(dependency, chain, state, ordered, errors)
	state[module_id] = "done"
	ordered.append(module)


func _declaration_problems(module: MkitModule) -> Array[String]:
	var problems: Array[String] = []
	if module == null:
		problems.append("module is null")
		return problems
	if module.id.strip_edges() == "" or module.id != module.id.strip_edges():
		problems.append("module id '%s' is empty or has surrounding whitespace" % module.id)
	if module.id == CORE_ID and not module.requires.is_empty():
		problems.append("module '%s' cannot require other modules" % CORE_ID)
	if module.requires.has(module.id):
		problems.append("module '%s' requires itself" % module.id)
	for service_id in module.services:
		var script := module.services[service_id] as Script
		if typeof(service_id) != TYPE_STRING or str(service_id).strip_edges() == "":
			problems.append("module '%s' declares an invalid service id '%s'" % [module.id, service_id])
		elif script == null:
			problems.append("module '%s' declares service '%s' without a class" % [module.id, service_id])
		elif not _extends_node_or_ref_counted(script):
			problems.append("module '%s' service '%s' must extend Node or RefCounted" % [module.id, service_id])
	return problems


func _extends_node_or_ref_counted(script: Script) -> bool:
	var base := script.get_instance_base_type()
	return ClassDB.is_parent_class(base, &"Node") or ClassDB.is_parent_class(base, &"RefCounted")


func _replacement_problems(module: MkitModule) -> Array[String]:
	var problems: Array[String] = []
	var original := _modules.get(module.id, null) as MkitModule
	if original == null:
		problems.append("cannot replace unknown module '%s'" % module.id)
		return problems
	var original_ids := _sorted_keys(original.services)
	var replacement_ids := _sorted_keys(module.services)
	if original_ids != replacement_ids:
		problems.append(
			"replacement for '%s' must declare exactly the services %s, got %s" % [module.id, original_ids, replacement_ids]
		)
	else:
		for service_id in original.services:
			var base := original.services[service_id] as Script
			var replacement := module.services[service_id] as Script
			if not MkitModule.script_inherits(replacement, base):
				problems.append(
					"replacement for '%s' service '%s' must be %s or a subclass of it" % [module.id, service_id, base.resource_path]
				)
	for dependency in original.requires:
		if not module.requires.has(dependency):
			problems.append("replacement for '%s' must keep requiring '%s'" % [module.id, dependency])
	return problems


func _sorted_keys(values: Dictionary) -> Array:
	var keys := values.keys()
	keys.sort()
	return keys


# 只记录，不输出；GameBootstrap 在解析失败时一次性报告全部原因。
func _record(source: String, problems: Array[String]) -> void:
	for problem in problems:
		_errors.append("%s: %s" % [source, problem])
