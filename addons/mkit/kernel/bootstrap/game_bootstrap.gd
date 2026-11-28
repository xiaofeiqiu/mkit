class_name GameBootstrap
extends Node
## 说明：`GameBootstrap` 是组合根：按 `modules` 解析并组合模块、创建并初始化服务、加载内容、按配置读档，然后请求进入初始场景。
## 上游：项目主场景中的启动节点（通常是本类的小子类，覆写 `_register_modules()` 登记 modules 层或游戏自己的模块）。
## 下游：`ModuleCatalog`、`ServiceRegistry`（取得组合出的服务的所有权）、`ContentService`、`SaveService`、`SceneService`。
## 使用：在 `_ready()` 中自动调用 `boot()`。任一步失败都会撤销本次启动创建的全部服务，并在 `failed_step`、`boot_errors` 中报告。
## 示例：`func _register_modules(catalog: ModuleCatalog) -> void: MkitModules.register(catalog)`
##
## `boot()` 返回 true 表示服务全部就绪、内容已校验（严格模式下必须有效）、存档按配置处理完毕，并且初始场景已加载、实例化、进入请求已被接受
## （`initial_scene_path` 为空时没有最后一项，供测试与 headless 入口使用）。应用就绪以初始场景确认进入为准：
## `SceneService` 发出 `scene_changed` 并打印 `[mkit] application ready: entered <path>`；已接受的进入请求之后
## 发生的失败是致命错误，应用以退出码 1 退出。

## 启动失败所在的步骤；成功时为 `NONE`。
enum BootStep { NONE, PRECONDITION, RESOLVE, CREATE, REGISTER, INITIALIZE, CONTENT, PROFILE, ENTRY }

## 游戏显式列出的模块 id；依赖自动补齐，`core` 总是组合。
@export var modules: PackedStringArray = PackedStringArray()
## 启动时加载进 ContentService 的资源数据库列表；顺序会影响重复 id 的报错位置。
@export var resource_databases: Array[ResourceDatabase] = []
## 启动成功后请求进入的场景路径（res:// 开头的 .tscn）；非空时组合中必须有 scenes，且不能是启动节点所在的场景。
@export var initial_scene_path: String = ""
## 存档文件路径；为空时沿用 `SaveService.save_path` 的默认值。创建 SaveService 后立即应用，与是否读档无关。
@export var save_path: String = ""
## 存档轮换备份数量；创建 SaveService 后立即应用。
@export_range(0, 2) var save_backup_count := 0
## 内容加载、注册或校验有错误时终止启动；关闭时仍保留 content_errors 并报告错误。
@export var fail_on_content_errors := false
## 启动时是否读档；测试与批量模拟关闭它。
@export var load_profile_on_boot := true

## 本次启动的模块初始化顺序。
var composition: PackedStringArray = PackedStringArray()
## 启动失败所在的步骤；成功时为 `BootStep.NONE`。
var failed_step: BootStep = BootStep.NONE
## 启动失败的全部原因。
var boot_errors: Array[String] = []
## 内容校验错误（无论是否因此终止启动）。
var content_errors: Array[String] = []
## 读档结果：new、primary、backup_1、backup_2 或 blocked；不读档时保持 new。
var profile_status := "new"
## 本次启动是否尝试过读档。
var profile_load_attempted := false

var _entry_failure_reason := ""


func _ready() -> void:
	boot()


## 执行完整启动流程并返回是否成功，见类说明。注册表不为空时在前置检查失败，不改动已有登记。
func boot() -> bool:
	composition = PackedStringArray()
	failed_step = BootStep.NONE
	boot_errors = []
	content_errors = []
	profile_status = "new"
	profile_load_attempted = false

	var errors := _check_preconditions()
	if not errors.is_empty():
		return _fail(BootStep.PRECONDITION, errors)

	var catalog := ModuleCatalog.new()
	KernelModules.register(catalog)
	_register_modules(catalog)
	var resolved := catalog.resolve(modules, errors)
	if errors.is_empty() and initial_scene_path != "" and not _has_module(resolved, "scenes"):
		errors.append("initial_scene_path is set but module 'scenes' is not composed")
	if not errors.is_empty():
		return _fail(BootStep.RESOLVE, errors)
	for module in resolved:
		composition.append(module.id)

	var services := _create_services(resolved, errors)
	if not errors.is_empty():
		_free_created(services)
		return _fail(BootStep.CREATE, errors)
	_configure_save_service(services[SaveService.SERVICE_ID] as SaveService)

	if not ServiceRegistry.adopt_services(services):
		_free_created(services)
		return _fail(BootStep.REGISTER, ["ServiceRegistry refused to adopt the composed services"])

	errors = _initialize_services(services)
	if not errors.is_empty():
		return _fail_and_shutdown(BootStep.INITIALIZE, errors)

	errors = _load_content()
	if not errors.is_empty():
		return _fail_and_shutdown(BootStep.CONTENT, errors)

	errors = _load_profile()
	if not errors.is_empty():
		return _fail_and_shutdown(BootStep.PROFILE, errors)

	errors = _request_initial_scene()
	if not errors.is_empty():
		return _fail_and_shutdown(BootStep.ENTRY, errors)

	print("[mkit] GameBootstrap modules: %s" % ", ".join(composition))
	print("[mkit] GameBootstrap services: %s" % ", ".join(ServiceRegistry.get_owned_service_ids()))
	return true


## 虚方法：在 kernel 模块之后登记 modules 层或游戏自己的模块（`catalog.add()`），或换入实现（`catalog.replace()`）。
func _register_modules(_catalog: ModuleCatalog) -> void:
	pass


func _check_preconditions() -> Array[String]:
	var errors: Array[String] = []
	if ServiceRegistry.is_shutting_down():
		errors.append("ServiceRegistry is shutting down")
	var registered := ServiceRegistry.get_registered_service_ids()
	if not registered.is_empty():
		errors.append("ServiceRegistry must be empty before boot, but has: %s" % ", ".join(registered))
	if initial_scene_path != "":
		if not _is_packed_scene_path(initial_scene_path):
			errors.append("initial_scene_path must point to an existing PackedScene, but got: %s" % initial_scene_path)
		elif _is_own_scene(initial_scene_path):
			errors.append(
				"initial_scene_path (%s) is the scene that contains this GameBootstrap; put GameBootstrap in a minimal scene and point initial_scene_path at a different scene" % initial_scene_path
			)
	return errors


func _create_services(resolved: Array[MkitModule], errors: Array[String]) -> Dictionary:
	var services := {}
	var declared_by := {}
	for module in resolved:
		for service_id in module.services:
			if declared_by.has(service_id):
				errors.append(
					"service id '%s' is declared by both '%s' and '%s'" % [service_id, declared_by[service_id], module.id]
				)
			else:
				declared_by[service_id] = module.id
	if not errors.is_empty():
		return services
	for module in resolved:
		var created := module.create_services()
		for service_id in created:
			if created[service_id] is Object and not services.has(service_id):
				services[service_id] = created[service_id]
		errors.append_array(_creation_problems(module, created))
		if not errors.is_empty():
			# 未登记的多余实例也要释放。
			for service_id in created:
				var extra := created[service_id] as Node
				if extra != null and services.get(service_id) != extra and extra.get_parent() == null:
					extra.free()
			return services
	return services


func _creation_problems(module: MkitModule, created: Dictionary) -> Array[String]:
	var problems: Array[String] = []
	var declared := module.services.keys()
	declared.sort()
	var actual := created.keys()
	actual.sort()
	if declared != actual:
		problems.append("module '%s' created services %s but declares %s" % [module.id, actual, declared])
		return problems
	for service_id in module.services:
		var service := created[service_id] as Object
		var declared_class := module.services[service_id] as Script
		if service == null:
			problems.append("module '%s' created no instance for service '%s'" % [module.id, service_id])
		elif not MkitModule.script_inherits(service.get_script() as Script, declared_class):
			problems.append(
				"module '%s' service '%s' is not an instance of %s" % [module.id, service_id, declared_class.resource_path]
			)
	return problems


func _free_created(services: Dictionary) -> void:
	for service_id in services:
		var node := services[service_id] as Node
		if node != null and is_instance_valid(node) and node.get_parent() == null:
			node.free()
	services.clear()


func _configure_save_service(save: SaveService) -> void:
	if save_path != "":
		save.save_path = save_path
	save.backup_count = save_backup_count


func _initialize_services(services: Dictionary) -> Array[String]:
	var errors: Array[String] = []
	for service_id in services:
		var service := services[service_id] as Object
		if not service.has_method("_on_services_ready"):
			continue
		var result: Variant = service.call("_on_services_ready")
		if typeof(result) != TYPE_INT:
			errors.append("service '%s' _on_services_ready() returned no Error value" % service_id)
		elif result != OK:
			errors.append("service '%s' _on_services_ready() failed: %s" % [service_id, error_string(result)])
		if not errors.is_empty():
			return errors
	return errors


func _load_content() -> Array[String]:
	var errors: Array[String] = []
	var content := ServiceRegistry.get_port(ContentService.SERVICE_ID) as ContentService
	for db in resource_databases:
		content.load_database(db)
	if composition.has("audio"):
		var audio := ServiceRegistry.get_port(AudioService.SERVICE_ID) as AudioService
		audio.register_audio_definitions(content.get_all_by_type(AudioDefinition.TYPE_NAME))
	var result := content.validate_all()
	content_errors = result.errors
	if not result.success:
		if fail_on_content_errors:
			for error in result.errors:
				errors.append("content: %s" % error)
		else:
			push_error("Content validation failed: %s" % result.errors)
	return errors


func _load_profile() -> Array[String]:
	var errors: Array[String] = []
	if not load_profile_on_boot:
		return errors
	var save := ServiceRegistry.get_port(SaveService.SERVICE_ID) as SaveService
	profile_load_attempted = true
	if save.has_save_files():
		save.load_game(get_tree().root)
	profile_status = save.last_load_status
	if profile_status == "blocked":
		errors.append("profile %s could not be loaded from the primary file or any backup" % save.save_path)
	return errors


func _request_initial_scene() -> Array[String]:
	var errors: Array[String] = []
	if initial_scene_path == "":
		return errors
	var scenes := ServiceRegistry.get_port(SceneService.SERVICE_ID) as SceneService
	_entry_failure_reason = ""
	scenes.scene_change_failed.connect(_on_entry_rejected)
	var accepted := scenes.change_scene(initial_scene_path, true)
	scenes.scene_change_failed.disconnect(_on_entry_rejected)
	if not accepted:
		errors.append("initial scene %s was rejected: %s" % [initial_scene_path, _entry_failure_reason])
	return errors


func _on_entry_rejected(_scene_path: String, reason: String) -> void:
	_entry_failure_reason = reason


func _fail_and_shutdown(step: BootStep, errors: Array[String]) -> bool:
	_fail(step, errors)
	if not ServiceRegistry.shutdown_owned_services():
		push_error("[mkit] GameBootstrap: rollback could not shut down the composed services")
	return false


func _fail(step: BootStep, errors: Array[String]) -> bool:
	failed_step = step
	boot_errors = errors.duplicate()
	push_error("[mkit] GameBootstrap failed at %s: %s" % [BootStep.keys()[step], "; ".join(errors)])
	return false


func _has_module(resolved: Array[MkitModule], module_id: String) -> bool:
	for module in resolved:
		if module.id == module_id:
			return true
	return false


func _is_own_scene(target_path: String) -> bool:
	var own_root: Node = self if scene_file_path != "" else owner
	if own_root == null or own_root.scene_file_path == "":
		return false
	return _normalize_scene_path(target_path) == _normalize_scene_path(own_root.scene_file_path)


# ResourceLoader.exists() ignores its type hint, so the scene type is checked by extension.
func _is_packed_scene_path(path: String) -> bool:
	var resolved := _normalize_scene_path(path)
	if not ResourceLoader.exists(resolved):
		return false
	return ResourceLoader.get_recognized_extensions_for_type("PackedScene").has(resolved.get_extension())


func _normalize_scene_path(path: String) -> String:
	if path.begins_with("uid://"):
		var id := ResourceUID.text_to_id(path)
		if ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return path
