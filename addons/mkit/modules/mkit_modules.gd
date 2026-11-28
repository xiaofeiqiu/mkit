class_name MkitModules
extends RefCounted
## 说明：`MkitModules` 声明 modules 层提供服务的内置模块；游戏在 `GameBootstrap._register_modules()` 中调用 `register()`。
## 上游：游戏的 `GameBootstrap` 子类。
## 下游：向 `ModuleCatalog` 加入 combat、progression、loot、death_loot、quest、shop、dialogue、world。
## 使用：登记后在 `GameBootstrap.modules` 中列出要用的模块 id，依赖自动补齐。inventory、entity、ai、interaction、ui
## 只含类、不提供服务，无需组合，直接使用其类。
## 示例：`func _register_modules(catalog: ModuleCatalog) -> void: MkitModules.register(catalog)`


## 把内置 gameplay 模块加入目录。
static func register(catalog: ModuleCatalog) -> void:
	catalog.add(MkitModule.define("combat", ["effects"], {CombatService.SERVICE_ID: CombatService}))
	catalog.add(MkitModule.define("progression", ["effects"], {ProgressionService.SERVICE_ID: ProgressionService}))
	catalog.add(MkitModule.define("loot", ["effects"], {LootService.SERVICE_ID: LootService}))
	catalog.add(MkitModule.define("death_loot", ["loot"], {DeathLootService.SERVICE_ID: DeathLootService}))
	catalog.add(MkitModule.define("quest", ["effects"], {QuestService.SERVICE_ID: QuestService}))
	catalog.add(MkitModule.define("shop", ["effects"], {ShopService.SERVICE_ID: ShopService}))
	catalog.add(MkitModule.define("dialogue", ["effects"], {DialogueService.SERVICE_ID: DialogueService}))
	catalog.add(MkitModule.define("world", ["audio", "loot", "scenes"], {WorldService.SERVICE_ID: WorldService}))
