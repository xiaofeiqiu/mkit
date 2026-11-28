class_name MkitModule
extends RefCounted
## 说明：`MkitModule` 是一个可组合模块的静态声明：模块 id、必需依赖、可选依赖和它提供的服务类。
## 上游：由 `KernelModules`、`MkitModules` 或游戏的模块子类创建，并加入 `ModuleCatalog`。
## 下游：`GameBootstrap` 在创建步骤调用 `create_services()`，再把服务交给 `ServiceRegistry`。
## 使用：内置模块用 `define()` 一行声明；游戏模块可以继承本类并在 `_init()` 中设置字段。
## 示例：`MkitModule.define("combat", ["effects"], {CombatService.SERVICE_ID: CombatService})`
##
## 依赖语义：`requires` 中的模块由组合保证存在，先于本模块初始化，直接取用、不写 `has_service` 回退；
## `optional` 中的模块不加入组合、不参与排序，只能在 `boot()` 完成后的运行期按需取用（先 `has_service`），
## 缺失时要么等价回退，要么在用到时明确报错（写在相应类的 `##` 注释里）。

## 模块 id；同一个目录中唯一。`core` 由 kernel 提供，并隐含为所有模块的依赖。
var id: String = ""
## 必需依赖的模块 id，按声明顺序参与排序；`core` 可以省略。
var requires: PackedStringArray = PackedStringArray()
## 可选依赖的模块 id：不会被自动加入组合，也不参与初始化排序。
var optional: PackedStringArray = PackedStringArray()
## 静态声明的服务：service_id → 服务类（Script）。服务类必须继承 Node 或 RefCounted。
var services: Dictionary = {}


## 构造本模块的服务并返回 service_id → 实例；只构造，不产生副作用（不登记、不订阅、不入树）。
## 默认按 `services` 逐个 `new()`；子类可以覆写以配置实例，但返回的 id 集合必须与 `services` 相同，
## 每个实例的脚本必须是所声明的类或其子类，`GameBootstrap` 会逐项检查。
func create_services() -> Dictionary:
	var created := {}
	for service_id in services:
		var script := services[service_id] as Script
		created[service_id] = script.new() if script != null else null
	return created


## 以一行声明创建模块。
static func define(
	module_id: String,
	required: PackedStringArray = PackedStringArray(),
	service_classes: Dictionary = {},
	optional_ids: PackedStringArray = PackedStringArray()
) -> MkitModule:
	var module := MkitModule.new()
	module.id = module_id
	module.requires = required
	module.services = service_classes
	module.optional = optional_ids
	return module


## `script` 是否就是 `base`，或沿 `get_base_script()` 链继承自 `base`。
static func script_inherits(script: Script, base: Script) -> bool:
	var current := script
	while current != null:
		if current == base:
			return true
		current = current.get_base_script()
	return false
