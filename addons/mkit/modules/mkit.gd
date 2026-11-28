class_name Mkit
extends RefCounted
## 说明：`Mkit` 是 ServiceRegistry 的类型化门面，是游戏和模块代码访问内置服务的推荐入口。
## 访问未组合模块的服务时输出 error「Mkit.<name>(): module '<id>' is not composed」并返回 null；`ui()` 例外，见其说明。
## 上游：通常由 game、module、controller 或测试代码调用。
## 下游：会通过 ServiceRegistry 取回具体服务实例，并让调用点获得类型提示和检查。
## 使用：当调用方需要访问 mkit 内置服务时，优先使用这里的静态 accessor。
## 示例：`var combat := Mkit.combat()`


## 返回 ServiceRegistry 中注册的 EventService；未组合时报错并返回 null。
static func events() -> EventService:
	return _composed("events", EventService.SERVICE_ID, "core") as EventService


## 返回 ContentService，用于按 content id 或类型读取 ResourceDatabase 已加载的定义资源。
static func content() -> ContentService:
	return _composed("content", ContentService.SERVICE_ID, "core") as ContentService


## 返回 RandomService，供 gameplay 代码使用同一个可设 seed 的随机源。
static func random() -> RandomService:
	return _composed("random", RandomService.SERVICE_ID, "core") as RandomService


## 返回旧帧驱动 TimeService，供旧系统读取缩放 delta 与暂停状态。
static func time() -> TimeService:
	return _composed("time", TimeService.SERVICE_ID, "core") as TimeService


## 返回 core WallClock，提供与逻辑时间、暂停及倍速独立的 Unix 秒。
static func wall_clock() -> WallClock:
	return _composed("wall_clock", WallClock.SERVICE_ID, "core") as WallClock


## 返回 ActionService，用于启动、更新和取消 GameAction 流程。
static func actions() -> ActionService:
	return _composed("actions", ActionService.SERVICE_ID, "core") as ActionService


## 返回 EffectService，用于统一执行 GameEffect 并取得 EffectResult。
static func effects() -> EffectService:
	return _composed("effects", EffectService.SERVICE_ID, "effects") as EffectService


## 返回 CommandService；调用方只有 `target_id` 时可用它路由 GameCommand。
static func commands() -> CommandService:
	return _composed("commands", CommandService.SERVICE_ID, "commands") as CommandService


## 返回 SceneService，用于切换或重载当前 Godot 场景。
static func scenes() -> SceneService:
	return _composed("scenes", SceneService.SERVICE_ID, "scenes") as SceneService


## 返回 PoolService，用于复用 PackedScene 实例和临时节点。
static func pool() -> PoolService:
	return _composed("pool", PoolService.SERVICE_ID, "pool") as PoolService


## 返回 IdService，用于分配可持久化的实例 ID。
static func ids() -> IdService:
	return _composed("ids", IdService.SERVICE_ID, "core") as IdService


## 返回 SaveService；实际保存与读取由返回的服务执行。
static func save() -> SaveService:
	return _composed("save", SaveService.SERVICE_ID, "core") as SaveService


## 返回 AudioService，用于播放 AudioDefinition 注册的音效和音乐。
static func audio() -> AudioService:
	return _composed("audio", AudioService.SERVICE_ID, "audio") as AudioService


## 返回 CombatService，用于统一解析 DamageRequest。
static func combat() -> CombatService:
	return _composed("combat", CombatService.SERVICE_ID, "combat") as CombatService


## 返回 ProgressionService，用于经验、等级、货币和升级相关流程。
static func progression() -> ProgressionService:
	return _composed("progression", ProgressionService.SERVICE_ID, "progression") as ProgressionService


## 返回 QuestService，用于接受、推进、完成和保存任务状态。
static func quest() -> QuestService:
	return _composed("quest", QuestService.SERVICE_ID, "quest") as QuestService


## 返回 ShopService，用于检查价格、购买、出售和发出商店事件。
static func shop() -> ShopService:
	return _composed("shop", ShopService.SERVICE_ID, "shop") as ShopService


## 返回 DialogueService，用于启动 dialogue、选择分支并联动任务事件。
static func dialogue() -> DialogueService:
	return _composed("dialogue", DialogueService.SERVICE_ID, "dialogue") as DialogueService


## 返回 WorldService，用于按 ZoneDefinition 切换区域并保存当前 zone。
static func world() -> WorldService:
	return _composed("world", WorldService.SERVICE_ID, "world") as WorldService


## 返回 LootService，用于按 loot table 掷出掉落并生成奖励结果。
static func loot() -> LootService:
	return _composed("loot", LootService.SERVICE_ID, "loot") as LootService


## 返回 DeathLootService，用于根据实体死亡事件查找并投放死亡掉落规则。
static func death_loot() -> DeathLootService:
	return _composed("death_loot", DeathLootService.SERVICE_ID, "death_loot") as DeathLootService


## 返回可选 UIManager；UI 服务未进入场景树或未注册时返回 null 且不输出 warning。
static func ui() -> UIManager:
	return _get_optional_port(UIManager.SERVICE_ID) as UIManager


static func _get_optional_port(service_id: String) -> Object:
	if not ServiceRegistry.has_service(service_id):
		return null
	return ServiceRegistry.get_port(service_id)


static func _composed(accessor: String, service_id: String, module_id: String) -> Object:
	if not ServiceRegistry.has_service(service_id):
		push_error("Mkit.%s(): module '%s' is not composed" % [accessor, module_id])
		return null
	return ServiceRegistry.get_port(service_id)
