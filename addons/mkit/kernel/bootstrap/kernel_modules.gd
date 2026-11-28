class_name KernelModules
extends RefCounted
## 说明：`KernelModules` 声明 kernel 提供的模块；`GameBootstrap` 在调用 `_register_modules()` 之前自动登记它们。
## 上游：只由 `GameBootstrap` 调用。
## 下游：向 `ModuleCatalog` 加入 core、effects、commands、scenes、pool、audio。
## 使用：游戏不需要调用；要组合这些模块，在 `GameBootstrap.modules` 中列出它们的 id（core 总是组合）。
## 示例：`KernelModules.register(catalog)`
##
## - core：events、content、random、ids、save、time、wall_clock、actions；可选 effects（`GameAction` 执行效果时需要，缺失时报错）。
## - effects：可选 pool（`SpawnSceneEffect` 没有 pool 时直接实例化，结果相同）。
## - commands：`CommandReceiver` 位于本模块目录；没有 commands 时在本地处理命令。
## - scenes：设置了 `GameBootstrap.initial_scene_path` 时必须组合。
## - pool、audio：无依赖。


## 把 kernel 模块加入目录。
static func register(catalog: ModuleCatalog) -> void:
	catalog.add(
		MkitModule.define(
			ModuleCatalog.CORE_ID,
			[],
			{
				EventService.SERVICE_ID: EventService,
				ContentService.SERVICE_ID: ContentService,
				RandomService.SERVICE_ID: RandomService,
				IdService.SERVICE_ID: IdService,
				SaveService.SERVICE_ID: SaveService,
				TimeService.SERVICE_ID: TimeService,
				WallClock.SERVICE_ID: WallClock,
				ActionService.SERVICE_ID: ActionService,
			},
			["effects"]
		)
	)
	catalog.add(MkitModule.define("effects", [], {EffectService.SERVICE_ID: EffectService}, ["pool"]))
	catalog.add(MkitModule.define("commands", [], {CommandService.SERVICE_ID: CommandService}))
	catalog.add(MkitModule.define("scenes", [], {SceneService.SERVICE_ID: SceneService}))
	catalog.add(MkitModule.define("pool", [], {PoolService.SERVICE_ID: PoolService}))
	catalog.add(MkitModule.define("audio", [], {AudioService.SERVICE_ID: AudioService}))
