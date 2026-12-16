# Architecture

Mkit 的当前分层模型、依赖规则、ServiceRegistry 服务边界、实体契约和启动边界。读完能回答"我的代码放哪层、为什么"。

---

## 属性权威（Combat Module）

`StatBlock` 是无 Node 的唯一属性计算和可变来源权威；`StatDefinition` 在初始化时 copy-in 声明必需/可省略属性及合法域，`StatModifier` 提供有稳定身份的来源数据。查询只返回值；有效值缓存随已验证批次一次提交，未知属性拒绝，无全局服务或游戏专属属性规则。Node `StatsComponent` 仅组合/委托同一个 StatBlock，场景配置及保存 baseline 不作为另一份运行时权威。装备、状态、奖励各自选择稳定来源并提交完整来源批次；框架不按 modifier id 跨来源删除或实现状态时钟。ActorLife 持有当前 HP，向同一个 StatBlock 查询上限。属性批次在发布前原子提交上限和 HP，死亡由 HP 为零确定。HealthComponent 采用 KEEP_CURRENT；无 StatsComponent 的独立场景节点使用上限 100。Simulation owner 通过 CombatRuntime.attach 绑定唯一实例，显式创建 context、Actor 与 activation。Runtime 私有持有 StatBlock 与 ActorLife，在统一写入门禁内结算，首条领域事实发布前已提交 HP、死亡与 RNG。调用方在命令返回时按顺序接收 receipts；ACCEPTED_FAILED 仅交付实际接受的前缀，随后由 owner 安全关闭。

当某项属性的消费条件随运行状态变化时，组合层可在写入时用 [CombatContext.apply_stats_in_ranges](cookbook/03_health_and_stats.md#simulation-属性批次的临时条件) 声明本次允许的闭区间并集。Runtime 在同一写入门禁内检查原版属性脚本，复用 `apply_stats` 的单次批次计算，在分配操作 ID 前校验最终有效值。通过后直接提交同一份属性与生命候选。候选不外借，校验期间不运行调用方谓词。范围选择、适用时机和跨操作的一致性由组合层负责。框架不保存条件，拒绝与无变化均不触碰空间世界。

组合层需要先判断当前能否写入时，使用 [CombatContext.validate_stats 或 validate_stats_in_ranges](cookbook/03_health_and_stats.md#只读检查属性批次)。两项查询与对应命令共用 Runtime 写入门禁、私有来源、生命上限校验和可选的区间检查。查询只向本实例的 IdSequence 检查操作号是否可分配，随即丢弃候选。它不会预留 ID、提交状态、撤销投射物、发布事实或执行用户回调。为保证这一点，两项查询和区间写入都限制为原版属性脚本，普通写入保留对子类的支持。查询结果仅描述本次调用，后续命令会独立校验并处理提交后的发布结果。

要查看区间批次对属性与 HP 的影响，可用 [CombatContext.project_stats_in_ranges](cookbook/03_health_and_stats.md#预览区间属性批次)。预览沿用区间准入的门禁与单次求值。StatBlock 在私有候选中标记本批是否向上钳制了生命上限。Runtime 仅在准入通过后复制批次前后的完整有效值，HP 沿用同一批的 ActorLife 候选。读数和标记均不写入权威状态或检查点。组合层负责在实际提交前复核预览，并处理写入和发布结果。

CombatContext.subscribe 将 Simulation EventBus 的订阅寿命绑定到 context。owner 交付最后一批 receipts 后，可在安全边界调用 retire_context，或先调用 retire_scope_contexts(parent) 同步退休活动子树中的 context，再取消自己的 parent。暂停期间无需推进时钟。Runtime 自动退休 context-scoped Actor；runtime-scoped Actor 保留原身份与 HP，可换绑或显式退休。若意外裸取消 Scope，旧回调立即停止交付。owner 可在安全交接用 `CombatRuntime.is_context_live(context)` 识别失效的 Context，再逐个调用 retire_context。查询支持无 Actor 的 Context，并可在暂停、发布、推进和完成回调中读取当下活性。整个 Simulation 或核心容器故障时调用 Runtime.close；正常顺序为先 Runtime.close，再 Simulation.dispose。

CombatContext 可在 idle 打开一个 CombatWorld。布局由边界和带唯一 ID 的矩形障碍组成，成员以真实 Actor 句柄登记。世界保存空间几何；每次快照和资格判断都从当前绑定读取生命状态。解绑、退休 Actor 或移除成员会撤销该次成员资格。组合层可在打开世界时绑定只读谓词，在已消费本遭遇 activation 的受信输入栈内核对当前遭遇与世界对象，以允许同步增删成员。发布与结算重入仍由 Runtime 写门拦截。世界的周期任务使用 SimulationClock，事件订阅使用本地 EventBus。关闭世界会取消空间子树并释放订阅，同一遭遇保留原 Actor 绑定与 HP，可再次打开空世界。

世界的同步格点回调可通过 `CombatWorld.commit_motion` 一次提交成员的位移与朝向。阻挡盒遇到地图边界或静态矩形即停止，受击圆及其他成员不参与阻挡。回执按 Actor 分配序返回，以最简分数保留精确的首交时刻。整批失败可在同一格点重试。速度、输入锁存、量化差额及后续玩法阶段归组合层所有。

### 量化后的贴面判定

组合层可在某轴的非零位移量化为零时，用 `zero_delta_direction` 保留该轴的方向。世界只在本次请求的首次扫掠中使用它。存点复核只看实际坐标差，投射物轨迹取已提交的起止坐标和移动比例。比如成员向右下移动，向右的分量被舍入为零，在格点回调中可提交这一行。

```gdscript
var receipt := world.commit_motion([{
    "member": member, "delta": Vector2(0, 4), "facing": Vector2.ZERO,
    "zero_delta_direction": Vector2i.RIGHT
}])
```

若阻挡盒右侧已贴住墙的左侧，且纵向已重叠，整段在起点受阻。若向下走 2 才进入墙的纵向范围，回执为 `blocked=true`、比例 1/2。只要横向还有间隙，这个方向就无法触及该墙。纯沿墙移动应省略该键或传 `Vector2i.ZERO`。同一批可以混用两种行。每个非零位移分量对应的方向都必须为 0，非法输入拒绝整批。详见 [CombatWorld](generated/html/classes/CombatWorld.html)。

### 成员到指定点的查询

[CombatWorld](generated/html/classes/CombatWorld.html) 从当前有效成员最近提交的中心读取空间关系。两项查询独立使用世界私有几何，按存储分量精确比较。点可以在地图外，无需登记为成员。暂停、格点分派、同步发布和推进完成回调中都可读。查询不调用输入准入谓词，不推进运动或飞行，也不写入检查点。

- `query_point_range` 判断中心到点的距离是否小于或等于半径。半径须有限且非负。障碍不影响距离结果。
- `query_segment_blocked` 判断零宽线段是否进入任一静态矩形的内部。仅沿边、擦角或在终点刚好碰到墙面都算畅通。地图边界、成员和投射物不遮挡线段。

组合层需要两项结果时，在两次读取之间保持世界不变。世界失效、来源不再符合资格、点含非有限分量或半径非法时，相关方法返回空字典。应先处理拒绝，再读取布尔值。下面的示例保留了拒绝与合法假值的区别。

```gdscript
func inspect_point(world: CombatWorld, source: CombatWorld.Member, point: Vector2, radius: float) -> Dictionary:
    var distance := world.query_point_range(source, point, radius)
    if distance.is_empty():
        return {}
    var segment := world.query_segment_blocked(source, point)
    if segment.is_empty():
        return {}
    return {"in_range": distance.in_range, "blocked": segment.blocked}
```

结果只反映查询当时的状态。组合层负责选择半径、决定是否检查遮挡，并在后续操作时重新核对资格。

### 投射物与运动提交

世界拥有每次 `launch` 签发的 Flight。组合层在同一格点的运动提交后循环调用 `next_projectile_contact`，每次取得一个结束事实；目标接触还返回几何命中及原成员，供调用者显式签发、提交 M01 Hit。返回 `done` 后才进入本格的普通攻击和发射。弹道按完整运动段推进，等待期间寿命照计。世界关闭时已有句柄保留终态。几何与格点规则见[投射物契约](technical/spatial-projectiles.md)。

### 战斗检查点与静默恢复

[CombatRuntime](generated/html/classes/CombatRuntime.html) 在一次完整操作结束后导出一个 Context 和一个 World。组合层先交接全部结果，释放不再重试的 Hit，并给每个活激活提供一个稳定的字符串键。可在暂停时捕获。原世界须在开启时安装首延迟等于周期的格点任务，捕获时只允许它挂起。推进、完成交接、发布或段内排空期间不能捕获。调用方保证所有格点按约定完成，任务号、同刻任务预算和排队前缀不会影响续行。

检查点包含活身份、作用域归属、属性声明和来源、实际 HP、成员登记顺序和原始几何、攻击与发射水位、在途路径、激活键和 Simulation 游标。世界保留原开启时刻 W。捕获于 T、周期为 P 时，最近格点为 `L = T − ((T − W) % P)`，下一到期为 `L + P`。恢复用原始发射方向重建精确速度，只核验至 L 的完整运动段。已到期但仍待下一格消费的飞行保留原截止时刻。静态障碍和射程可沿累计路径复核，过去的动态目标接触不能从当前位置推断。组合层负责内容版本、业务身份、历史计数、激活共用关系、状态台账、暂停、操作回执和日志。

1. 用 `validate_checkpoint(data)` 做无实例校验，再核对外层引用与业务规则。JSON 数值先按 `SaveData.read_int` 转回安全整数。只使用命名随机流，默认生成器的位置不参与恢复。
2. 新建同种子、同任务预算且独占的 Simulation。装载完整 `ids` 和 `streams`，空队列推进到 T，建立业务父 TaskScope。保持无驱动、无订阅、无完成回调、无暂停。
3. 用 `CombatRuntime.restore_checkpoint(sim, parent, policy, types, admits_input, data)` 重验并构建新域。认领前检查全部值、游标和作用域。失败取消本次候选子树。成功只交付新对象和关联表，不取新号、不发布、不调策略、不挂任务。同号的旧句柄不能操作新域。
4. 按原身份映射后，在 T 调用返回世界的 `install_tick(P, L + P − T, dispatch)`。安装前只读或安全清理，装错参数可在原时刻纠正。安装后再接订阅、暂停与驱动。后续装配失败须关闭新域、释放父作用域、销毁新 Simulation，另建实例重试。原局由其自身 owner 单独退休。

### 状态台账

`StatusLedger` 是战斗模拟中无 Node 的纯值状态台账，不依赖 Simulation、CombatRuntime 或 CombatWorld。owner 以整数逻辑毫秒调用 `apply` 与 `next_due`；台账不持有时钟、不读帧 delta、不注册服务、不发事件，也没有回调。它按 `(target_key, status_id, source_key)` 归并实例，执行 REFRESH、ADD_STACK、REPLACE、INDEPENDENT 四种叠层规则，并按到期时刻、同刻触发先于到期、实例序号的顺序逐个交出周期触发和到期。何时推进、事件在哪一阶段出队都由 owner 决定。非法调用整体拒绝且不改变状态；`snapshot` 与 `restore` 以校验过的值快照往返。效果执行、结束原因映射、作用域清理与持久化编码归组合层。场景域 `StatusEffectController` 保持帧时间语义，与台账互不依赖。契约见 API reference 中的 StatusLedger。

## 文档存储与场景恢复（Kernel/save）

`DurableDocumentStore` 为独占路径提供同步 JSON 存储。它无需 Node 或服务注册表，不发布事件，也不选择恢复来源。调用方串行化同一路径及其后缀文件的访问，提交完整值文档并提供同步、确定、无副作用的校验器。读取得到主档及各启用备份的独立候选和临时文件诊断。存在性未知时，调用方不能据此判断为新档。

存储先写同目录临时文件，flush 并关闭后回读核验。常规写入按逆序复制并核验有效旧档，主档不合法时保留整个备份链。恢复写入可显式指定 `BackupPolicy.PRESERVE`，所有备份及其临时文件均保持原样。两种模式都以同目录主档替换为提交点，替换报错时依据新文档的结构等价和原主档的字节观测收敛为已提交、未提交或不确定。持久性以文件系统支持同目录原子替换为前提，覆盖目标是进程异常终止。断电和系统崩溃不在保证范围内。

`SaveService` 使用同一个文件协议，保留场景收集、旧类型的 JSON 归一、envelope 迁移、预检、恢复、写入阻断和信号。只有确认已提交才发布一次成功信号。不确定时阻断该路径的保存，直到成功恢复。文档调用方自行决定何时采用候选和如何处理不确定结果。使用示例见[存档入口](cookbook/11_progression_and_save.md#独立文档的提交与恢复)。

## 计数资源（Inventory Module）

调用方持有独立的 [CountedBalances](generated/html/classes/CountedBalances.html) 实例，管理无需背包槽位或物品实例的资源。它只依赖 Kernel 的 `SaveData`，在单线程内按顺序校验每一步增减，整批成功才替换余额。存档输入也须整体合法，输出为仅含正整数余额的独立字典。资源目录、跨对象事务、写盘和事件发布由调用方负责。

`InventoryModel` 继续管理背包槽位，`ProgressionState` 继续使用原有 `Wallet`。三者之间没有自动同步。每种资源应由一个模型持有权威余额。

## 当前层模型

```mermaid
flowchart TB
    Game["**Game Content**\nres://game/\n你的场景、关卡、角色脚本\n.tres 配置资源"]
    Modules["**Mkit Modules**\naddons/mkit/modules/\ncombat、entity、inventory、quest、dialogue、world、shop…"]
    Kernel["**Kernel Runtime**\naddons/mkit/kernel/\nCommand / StateMachine / Action / Effect / Event\nContentService / SaveService / ServiceRegistry"]

    Game -->|"依赖"| Modules
    Game -->|"依赖"| Kernel
    Modules -->|"依赖"| Kernel

    classDef mkitCore  fill:#4A90D9,color:#fff,stroke:#2C6FAC
    classDef userOwned fill:#7ED321,color:#fff,stroke:#5A9A18

    class Modules,Kernel mkitCore
    class Game userOwned
```

🟢 绿色 = 你实现 / 🔵 蓝色 = mkit 负责

| 层 | 职责 | 路径 |
|----|------|------|
| **Game Content** | 你的游戏逻辑、场景、配置 | `res://game/` |
| **Mkit Modules** | 可复用的游戏系统（战斗、任务、对话、世界、商店…） | `addons/mkit/modules/` |
| **Kernel Runtime** | 框架骨架（ServiceRegistry、管线、服务注册、内容、存档…） | `addons/mkit/kernel/` |

**依赖只能向下，不能反向。** kernel 不依赖任何 module；modules 不依赖 game。该规则由 `make layering`（`tools/check_layering.py`）在 CI 中强制：kernel 引用任何 module 类即失败。

模块服务的接入走**显式模块组合**（见下文「模块组合与服务生命周期」）：游戏在 `GameBootstrap.modules` 中列出要用的模块 id，依赖自动补齐；kernel 的模块（core、effects、commands、scenes、pool、audio）由 `GameBootstrap` 自动登记，modules 层的模块（combat、progression、loot、death_loot、quest、shop、dialogue、world）由游戏在 `_register_modules()` 中调用 `MkitModules.register(catalog)` 登记。同样，`EventService` 只提供通用总线，业务事件的类型常量与构造函数住在各模块的事件目录（`CombatEvents`、`QuestEvents`、`WorldEvents`、`DialogueEvents`、`ShopEvents`、`InventoryEvents`、`LootEvents`）。

没有列出的模块不会创建服务，`Mkit` 门面访问它们时报错 `module '<id>' is not composed`。inventory、entity、ai、interaction、ui 只含类、不提供服务，无需组合，直接使用其类。

---

## 大改后已落地的核心边界

当前实现已经从旧的"到处取字符串服务 + 直接找固定节点路径"收敛到以下边界：

| 边界 | 当前实现 | 说明 |
|------|----------|------|
| 服务访问 | `Mkit.combat()` 等类型化门面 | `ServiceRegistry` 是唯一 autoload；游戏/模块代码走 `Mkit` 静态门面，kernel 内部用 `get_port` |
| 实体契约 | `EntityRoot` + `EntityContract` | `Components/`、`Controllers/` 是默认布局，模块代码优先通过契约入口取组件 |
| 战斗计算 | `DamagePipeline.evaluate()` | 接收只读值快照，执行游戏注入的策略，并暂存显式命名流的随机进度。场景使用 `CombatService.resolve()` 适配。 |
| 可变资源 | `ResourceSet` | mana/stamina 等当前值与上限查询统一为资源池模型 |
| 货币 | `Wallet` | 货币从普通 Dictionary 语义收敛为离散余额模型 |
| 存档 scope | `SaveService.register_saveable_scope(...)` + `Saveable.get_save_scopes()` | 场景树扫描仍可用，scope provider 支持无完整场景树恢复 |

模块组合在启动时按依赖拓扑排序一次完成；不支持自动插件发现、动态加载、运行时增删模块或替换拥有的服务。文档和代码不要把自动发现、运行时模块图、event DSL、通用存档迁移框架或 ECS/component registry 写成当前能力。

---

## 状态机与实体生命周期

- `StateMachine` / `State` 是 RefCounted 纯对象。扁平状态、嵌套状态共用一个实现，不依赖场景树和全局时间。
- owner 显式注册状态、启动、推进和停止；机器独占拓扑，状态与 owner 的回指为弱引用。首次成功启动或恢复后拓扑冻结。
- 转换先解析完整目标链及默认子状态，再按 LCA 预检全部 Guard；Guard 返回空字符串表示通过，非空为拒绝原因。通过后才 exit/enter。钩子中的转换进入 FIFO，外层操作返回前排空；超限进入 sticky fault。同步观察者不得重入。
- snapshot 只保存稳定活动路径，业务持久数据由 owner 持有。restore 先严格校验，清空临时 Blackboard，调用 restore 而非 enter；不重复触发业务效果。
- `EntityRoot` 在完整初始化后才发布 ready 并注册 receiver；外部 spawner 通过 `initialize_external_runtime(assemble)` 在根节点持有的同步装配作用域内完成挂载、身份、位置、属性和能力授予；定义生成要求有效 `EntityIdentity`，非空 `base_stats` 要求有效 `StatsComponent`，已有 `CommandReceiver` 必须类型正确且与 runtime identity 一致；回调成功返回后由根节点执行唯一 finalization。装配中的公开 `finalize_runtime()` 调用被拒绝，不会提前启动机器或发布路由。实体可不需要机器；需要机器的实体覆盖 `_requires_state_machine()` 与 `_configure_state_machine()`。根节点负责唯一的物理帧驱动。
- direct 和 routed 命令共享准入；busy、closing、fault 不是合法未处理，不进入 fallback。显式 detach 先关闭准入，再 stop、清理路由和在途动作。
- `ActionService` 绑定真实 source，在支付前验证准入，并通过同步 commit 接缝接受；已接受后同步关闭可取消，但不回滚已提交的费用。每次 update 和 completion 前重查 source 生命周期（含排队销毁的祖先）。

## ServiceRegistry / Mkit 门面模式

`ServiceRegistry` 是整个框架唯一的 autoload。游戏/模块代码统一通过类型化门面 `Mkit` 获取内置服务（kernel 内部及自定义服务用 `ServiceRegistry.get_port`）：

```gdscript
# 获取已组合模块的服务；boot() 成功后组合内的服务保证存在
var combat := Mkit.combat()
var result := combat.resolve(req)

# 可选使用某个模块：先判断，只在 boot() 完成后的运行期取用
if ServiceRegistry.has_service(PoolService.SERVICE_ID):
    var pool := Mkit.pool()
```

`ServiceRegistry.register_service()` 只接受新 id；空 id、null service、重复 id 都会报错并返回 `false`。它用于不被拥有的登记：场景节点自注册的服务（`UIManager` 的 `ui`、`DebugOverlay` 的 `debug`，它们在离开场景树时注销自己）与单元测试替身。`GameBootstrap` 组合出的服务归 `ServiceRegistry` 所有，运行期不能 `unregister_service()` 或 `replace_service()`；需要不同实现时，在启动前用 `ModuleCatalog.replace()` 换入。

## 模块组合与服务生命周期

### 模块与目录

- `MkitModule`：静态声明 `id`、`requires`（必需依赖，先于本模块初始化）、`optional`（可选依赖，不加入组合、不参与排序）与 `services`（service_id → 服务类）。`create_services()` 只构造，不产生副作用。
- `ModuleCatalog`：`add()` 登记，`replace()` 在启动前换入同一模块的实现（服务 id 集合相同、每个类相同或是子类、`requires` 不减少），`resolve()` 补齐依赖并排序：先放 core，再按 `modules` 列表顺序深度优先后序遍历，同一输入总是得到同一顺序。

| 模块 | 服务 | requires | optional |
|---|---|---|---|
| core | events、content、random、ids、save、time、wall_clock、actions | — | effects |
| effects | effects | — | pool |
| commands | commands | — | — |
| scenes | scenes | — | — |
| pool | pool | — | — |
| audio | audio | — | — |
| combat、progression、loot、quest、shop、dialogue | 同名服务 | effects | — |
| death_loot | death_loot | loot | — |
| world | world | audio、loot、scenes | — |

**依赖的语义**

- **必需依赖**由组合保证存在、先于本模块初始化，直接取用，不写 `has_service` 回退；万一取不到（只可能是绕过组合的误用），初始化钩子返回 `ERR_UNCONFIGURED`，或由门面在调用处报错。
- **可选依赖**只在 `boot()` 完成后的运行期按需取用（先 `has_service`），不在初始化或关闭钩子中使用，也不在初始化时缓存。缺失时只有两种处理，写在相应类的 `##` 注释里：**等价回退**（pool → `SpawnSceneEffect` 直接实例化；commands → `CommandReceiver` 在本地处理命令）或**用到时明确报错**（`GameAction` 带效果但没有组合 effects 时报错，效果不执行）。
- 模块拥有其服务类所在的目录及子目录，目录中的非服务类（组件、效果、动作等）也算该模块的代码；对本模块自己的服务可以直接访问，表示「使用这个类就必须组合本模块」。不归任何模块的目录（inventory、entity、ai、interaction、ui、debug）访问 core 之外的服务时必须先判断。

`make modules-check`（`tools/check_module_requires.py`，`make check` 的一部分）按以上规则静态检查 `Mkit.xxx()` 与 `ServiceRegistry.get_port/has_service()` 的每处访问；它是正则级检查，`MkitModule.define()` 必须写成固定格式。

### 启动步骤（`GameBootstrap.boot()`，在 `_ready()` 中调用）

| 步骤 | 失败条件 | 失败时 |
|---|---|---|
| PRECONDITION | 注册表不为空；`initial_scene_path` 不是存在的场景或就是启动节点所在的场景 | 不创建任何服务，已有登记不变 |
| RESOLVE | 目录错误、未知模块、依赖成环；设置了初始场景却没有组合 scenes | 不创建任何服务 |
| CREATE | 服务 id 冲突；创建结果与声明不符 | 释放已创建的 Node 服务，不调用钩子 |
| REGISTER | `adopt_services()` 拒绝 | 同上 |
| INITIALIZE | 按顺序调用 `_on_services_ready() -> Error`，返回值不是 `OK`（包括没有返回值） | `shutdown_owned_services()` |
| CONTENT | `fail_on_content_errors` 下数据库路径加载、资源注册或内容校验有错误（含 null 数据库） | 同上，不读档 |
| PROFILE | `load_profile_on_boot` 为真且读档结果为 `blocked` | 同上，不请求进入 |
| ENTRY | 初始场景的进入请求被拒绝 | 同上，启动场景保持为当前场景 |

`boot()` 返回 true 表示服务全部就绪、内容已校验（严格模式下必须有效）、存档按配置处理完毕，并且初始场景的进入请求已被接受。**应用就绪**以初始场景确认进入为准：`SceneService` 发出 `scene_changed` 并打印 `[mkit] application ready: entered <path>`。已接受的进入请求之后发生的失败是致命错误，应用以退出码 1 退出。失败时 `failed_step`、`boot_errors` 记录失败步骤与全部原因。`save_path`、`save_backup_count` 在创建 SaveService 后立即应用，与是否读档无关。

`ResourceDatabase.get_all_resources(errors)` 收集有效资源，并把每条无法加载的路径（数据库 id / 路径 / 索引）加入调用方的错误数组。`ContentService.load_database()` 将加载错误与注册错误一并保留，`validate_all()` 汇总它们和 ContentDefinition 的校验错误。严格模式在 CONTENT 失败、逆序释放服务、不读档、不进入场景；非严格模式继续使用有效资源，但明确报错，且 `content_errors` / `validate_all()` 保留诊断，不得视为内容有效。

### 服务钩子（鸭子类型）

| 钩子 | 何时调用 | 要求 |
|---|---|---|
| `_on_services_ready() -> Error` | 启动时按初始化顺序 | 跨服务的初始化放这里，不放 `_ready()`；必需依赖缺失返回 `ERR_UNCONFIGURED` |
| `_services_shutdown_blocker() -> String` | 显式关闭前 | 只读；返回非空表示现在不能安全关闭（`SceneService`：原生切换已执行、无法撤回） |
| `_on_services_stopping()` | 显式关闭第一阶段，全部服务仍可用 | 停止仍会使用服务的外部活动（`SceneService` 卸载它进入的业务场景） |
| `_on_services_shutdown()` | 两条关闭路径，按初始化逆序 | 撤销订阅、信号连接、存档 scope、缓存的服务引用、进行中的动作与请求；任何状态下都能安全调用；不得假设节点仍在树中，不得调用可选依赖 |

### 两条关闭路径

- **显式关闭** `ServiceRegistry.shutdown_owned_services()`（启动回滚、测试、headless 入口）：先查询全部 blocker，有任何一个就整次拒绝、不改变状态；然后逆序 stopping、逆序 shutdown 钩子（期间全部服务仍登记），最后逆序注销并释放（Node `free()`，RefCounted 释放引用）。关闭期间所有权保护一直有效：重入关闭、`clear()`、`adopt_services()`、对拥有 id 的注销与替换都被拒绝，查找照常可用。调用方负责事先移除不是由 `SceneService` 进入、却仍在使用服务的节点。
- **应用退出** `ServiceRegistry._exit_tree()`：引擎退出时当前场景先离开，之后只逆序调用 shutdown 钩子并丢弃引用，Node 服务随 `ServiceRegistry` 由引擎释放。

### 完整服务 ID 对照表

| 服务 ID 常量 | 服务 ID | 类型 | 说明 |
|--------------|----------|------|------|
| `EventService.SERVICE_ID` | `"events"` | `EventService` | 领域事件广播与订阅 |
| `ContentService.SERVICE_ID` | `"content"` | `ContentService` | ContentDefinition 注册与按 ID 查询 |
| `RandomService.SERVICE_ID` | `"random"` | `RandomService` | 有种子随机数，支持复现 |
| `TimeService.SERVICE_ID` | `"time"` | `TimeService` | 旧帧驱动 delta / 暂停管理 |
| `WallClock.SERVICE_ID` | `"wall_clock"` | `WallClock` | 独立现实时间（Unix 秒），支持测试注入 |
| `ActionService.SERVICE_ID` | `"actions"` | `ActionService` | GameAction 生命周期管理 |
| `EffectService.SERVICE_ID` | `"effects"` | `EffectService` | GameEffect 执行链，含 trace |
| `CommandService.SERVICE_ID` | `"commands"` | `CommandService` | GameCommand 路由分发 |
| `SceneService.SERVICE_ID` | `"scenes"` | `SceneService` | 场景切换封装 |
| `PoolService.SERVICE_ID` | `"pool"` | `PoolService` | 对象池（Node 实例复用） |
| `SaveService.SERVICE_ID` | `"save"` | `SaveService` | 存读档，收集场景树 `Saveable` 并写 `scopes`（支持无场景树恢复） |
| `AudioService.SERVICE_ID` | `"audio"` | `AudioService` | 音频播放 |
| `CombatService.SERVICE_ID`* | `"combat"` | `CombatService` | 伤害结算（base → 暴击 → 防御 → final） |
| `ProgressionService.SERVICE_ID`* | `"progression"` | `ProgressionService` | 经验、升级、货币 |
| `QuestService.SERVICE_ID`* | `"quest"` | `QuestService` | 任务接受 / 推进 / 完成 |
| `ShopService.SERVICE_ID`* | `"shop"` | `ShopService` | 商店购买 |
| `DialogueService.SERVICE_ID`* | `"dialogue"` | `DialogueService` | 对话树运行时 |
| `WorldService.SERVICE_ID`* | `"world"` | `WorldService` | 世界区域 / Zone 管理 |
| `LootService.SERVICE_ID`* | `"loot"` | `LootService` | 战利品掷骰与奖励分发 |
| `DeathLootService.SERVICE_ID`* | `"death_loot"` | `DeathLootService` | 敌人死亡事件到掉落规则的桥接 |
| `UIManager.SERVICE_ID` | `"ui"` | `UIManager` | UIManager.open_screen 与 UI 生命周期；由场景中的 UIManager 自注册 |

> `*` 是 modules 层的模块服务，游戏在 `_register_modules()` 中登记 `MkitModules` 后才能组合。`IdService.SERVICE_ID`（`"ids"`，`IdService`，可持久化的实例 ID 序列）随 core 组合。
> `random`、`ids`、`time`、`wall_clock`、`effects`、`combat`、`loot` 是 `RefCounted` 服务，不作为 `ServiceRegistry` 子节点加入场景树；其他内置服务是 `Node`，由 `ServiceRegistry.adopt_services()` 挂到 `ServiceRegistry` 下。`ui` 不由任何模块提供，由游戏场景里的 `UIManager` 节点自注册。

---

## Addon 脚本资源标识

框架脚本与稳定的 UID sidecar 一同纳入版本控制；下游严格按上游 Git tree 同步，不在游戏工程重新生成另一份 UID。唯一 UID 门禁 `make uid-check` 基于 Git index 检查跟踪的脚本/着色器 sidecar、孤儿 UID 及 `.gdignore` 缺失豁免，并校验跟踪的 addon GDScript/sidecar 对的 ResourceUID 格式、63 位数值范围及唯一性（读取 index 内容）。

## 模拟逻辑时间与驱动

`SimulationClock` 按 (due_ms, order, enqueue_seq) 使用索引最小堆调度。advance(0) 处理当前逻辑毫秒；周期任务按上次计划时刻重排。TaskScope 组织取消生命周期，TaskHandle 只弱引用时钟；同刻保护和暂停原因属于实例而非帧。RealtimeDriver 从时钟获取唯一推进权，只累积有效帧，暂停/恢复混合帧及绑定首帧不产生时间债务；离树立即撤权，不销毁 Simulation。

有效的 pause 请求在活跃推进内即建立本次操作的中断事实；即使暂停 revision 达到 int64 上限而拒绝提交暂停原因，仍报错且保持原因集与 revision 不变，但当前任务返回后不得再执行任务或消耗剩余逻辑时间。该中断不是 sticky fault；run_until 按既有优先级在 stop 条件未满足时返回 PAUSED（中断，不代表 is_paused 为 true）。RealtimeDriver 同样丢弃中断帧的整数剩余预算及小数余量，包括已到达整数 horizon 的情况。非法暂停原因、关闭/交接中调用仍按原门禁拒绝。

手动 headless 驱动使用 advance 或 run_until；两者共享同一单任务执行路径。run_until 的非负时间/任务预算按入口计算，直接跳到下一任务时刻，不空跑帧。D1 已由项目负责人批准：StopReason 包含 CONDITION_MET、PAUSED、IDLE、TIME_LIMIT、TASK_LIMIT、SAME_TIME_LIMIT、INVALID_CALL、DISPOSED。只有 CONDITION_MET 代表目标条件达成。合法运行中的检查优先级为销毁 → sticky fault → stop 条件 → 暂停/中断 → 空队列 → 下一任务超出 inclusive horizon → task budget。非法参数、无效谓词、重入或缺少推进权报错返回 INVALID_CALL；对已销毁的 clock 调用报错返回 DISPOSED。stop 为无参、只读、返回 bool 的谓词；销毁后不再调用它。

**D5 安全退出与执行门禁**：clock.is_advancing() 从合法外层 advance/run_until 入口覆盖任务、谓词与同步 advance_completed 交接；无效/重入调用不产生通知。交接前捕获返回值、完成时间与诊断写入，busy 保持到交接返回。授权 owner 可以取消、解绑、dispose；普通观察者只读，交接不执行任务、不新增调度或暂停变更、不允许重新推进/绑定。关闭中的旧 clock 保留只读 sticky fault 快照（reason/now_ms/due_ms/task_id/order），通过 get_fault_diagnostic() 返回独立值；内部原生 `_advance_completed` signal 不作为公开连接入口；仅 `connect_advance_completed(callback)` / `disconnect_advance_completed(callback)` 受支持，不暴露 flags。登记要求未关闭且非推进中、有效零参 Callable（允许 bind），重复、忙时、无效或关闭后登记拒绝并报错；解除仅在未关闭且实际存在连接时成功，含交接中解除自身连接。空闲关闭立即释放所有连接，活跃关闭保留最后同步交接并在返回后释放。EventBus.is_publishing() 由共享发布深度派生，覆盖应用原生通知、可控 listener、嵌套及 close 后未返回的活跃栈；Registry blocker 使用同一事实来源。RealtimeDriver.is_processing_frame() 覆盖自动帧与托管帧的处理和退出写回，独立于 Node.is_processing() 的启用状态，禁止忙时换绑/倍速修改，保留授权即时撤权。游戏外部控制还需检查业务、machine 和所有相关核心门禁，不直接暴露写入口；MKit 不承担业务终止规则。失效任务在时间 horizon 内同步退休但不调用、不跳时、不占执行预算或同刻 cap；仅实际调用计数。EventBus listener 的有效未绑定参数数量须为 1，保留合法 bind 形式。

### 托管实时帧与同步交接

[RealtimeDriver](generated/html/classes/RealtimeDriver.html) 每次绑定选择一种输入方式。原有 `bind(sim)` 由引擎自动送帧，不设帧上限。主线程托管方可用 `bind_owner(sim, max_frame_ms)` 独占送帧，保管返回的凭据，强持有实例，保证驱动存活到调用返回。即使启用节点处理，自动帧也不消耗对齐、时间或余量。共享凭据等同授予推进权。丢失凭据要显式解绑，重绑会签发新凭据。两种方式共用时钟授权、调度、暂停中断与撤权处理。

托管帧先按倍率换算逻辑毫秒再截断，超限部分直接丢弃。整数预算与小数分开，满额帧保留原余量。完整的零预算帧也会执行此刻到期的任务。若整数目标超出 int64，`target_overflow` 保留原时刻和余量，不执行任务，不向时钟写故障。发生同刻任务超限时，`faulted` 优先于撤权，从原时钟读取诊断。回执描述推进过程，任务的业务结果由托管方保管。

托管方控制每个真实帧只送一次，框架不读取墙钟或帧号去重。以下是持有实例的 Node 片段。假设 `driver` 是其 RealtimeDriver 子节点，`app_events` 是已组合的应用 EventService，其他业务入口也遵守 `blocked`。示例上限 100 ms 由应用选择。

```gdscript
var key: RefCounted
var blocked := false

func _ready() -> void:
    key = driver.bind_owner(sim, 100)
    blocked = key == null

func _process(delta: float) -> void:
    if blocked or driver.simulation != sim:
        return
    var clock := sim.clock
    var bus := sim.events
    if _busy(clock, bus):
        return
    blocked = true
    var receipt := driver.advance_frame(key, delta)
    if _busy(clock, bus):
        _hold_for_outer_call(receipt, clock, bus)
        return
    blocked = not _collect_and_check(receipt, clock, bus)

func _busy(clock: SimulationClock, bus: EventBus) -> bool:
    return (driver.is_processing_frame() or clock.is_advancing()
        or bus.is_publishing() or app_events.is_publishing() or _business_busy())
```

`_business_busy`、`_hold_for_outer_call` 和 `_collect_and_check` 由应用实现。检查覆盖相关状态机与业务操作。若仍有外层调用，在其返回处交接，期间保留结果并阻断新操作。空闲时先取走已产生的结果，再按回执、原时钟诊断、实际绑定和业务状态决定是否放行。零推进、中断、故障或失权都要检查。完成通知仅用于授权退出处理，交接不能推迟到下一帧。直接命令和暂停中操作也要遵守该顺序，交接结束前阻断保存、切换和释放。安全关闭时先退休运行时，再解绑并销毁实例。

## 应用事件与模拟事件

`EventService` 保留 Node、原生信号及应用事件对象身份，持有唯一的 `EventBus` 分发实现；`Simulation` 则持有绑定本地时钟和 ID 的 EventBus，不使用应用服务。精确类型订阅先于通配；两组在原生通知前固定快照。退订或关闭立即使尚未调用的登记失效。[EventService.is_publishing()](generated/html/classes/EventService.html) 与 Registry shutdown / clear 的阻断检查共用应用总线的发布深度。从原生通知到精确及通配订阅者，包括内层发布返回后的外层回调，查询均为真，关闭和清空原子拒绝。最外层返回后查询为假，托管方可以重试。

模拟事件只接受值 payload，拒绝循环、对象、非有限浮点和调用方指定的 sim_time_ms；分配本地 ID，注入整数逻辑毫秒。每位订阅者和历史查询获得独立值快照，不共享可变事件。DomainEvent / GameCommand 的 create_at 接收显式元数据，不读取 tick；旧应用 factory 保持原行为。

## 独立随机流与 ID 序列

`RandomStreams` 和 `IdSequence` 是无节点、无 Registry 依赖的独立所有权容器；应用级 `RandomService`、`IdService` 分别继承相同实现，由 core 组合管理。需要确定性局部随机源时显式以 seed 构造 `RandomStreams`，命名流以显式 seed 创建；局部 ID 使用独立 `IdSequence`，不消耗应用持久计数。命名 RNG 的 seed/state 继续以十进制字符串保存。owner 结束时显式 close，关闭不可逆；core 应用服务由 Registry shutdown 关闭。默认 seed 的唯一权威来源是默认 RNG 自身的 seed，容器的 `seed_value` 只读并即时查询。模拟内借用默认或命名 RNG 时禁止系统随机化；已经借出的裸 RNG 不能被撤销，关闭后只允许作为隔离的旧引用，不得转交给新的 owner。

---

## 独立掉落与交付边界

`modules/loot` 的 [LootService.roll_independent](generated/html/classes/LootService.html) 是同步静态入口，可直接使用当前 Simulation 的原版 `RandomStreams`。它不需要组合应用模块，不访问 Registry、系统时间或全局随机，不发事件、分配 ID、修改库存或写档。调用方独占表和容器，每次调用都按原名重新借用当前流。删除流后调用会失败，同名重建后只使用新流。调用方负责选择正确的实例和流代次。

整表通过检查后才判定，唯一可能变化的是指定流的位置。必给行不抽样，每个分数行独立抽一张整数票，舍弃的不完整尾段也计入消耗。空表和全落空均成功，后者消耗抽样用字。返回的命中项按原表顺序保留零基下标，重复内容各自独立。游戏在调用前核验内容目录、资格与总量限制，再按命中位置决定身份、收集、提交和重试。再次抽取会继续推进流，调用方应保存已生成的结果供交付重试使用。

复验时保留表的版本和顺序、引擎与算法版本、完整结果及流的前后快照。只在干净的独立容器上恢复起点、重放并核对末态。参见[按行独立判定与复验](cookbook/08_loot_and_rewards.md#按行独立判定与复验)。现有应用服务仍通过 `roll` 或 `roll_table` 加权抽取并创建物品实例，`DeathLootService` 继续桥接死亡事件。

---

## Definition / Runtime / Component / Service 四分模式

每个游戏系统的对象都遵循同一形状：

| 角色 | 基类 | 生命周期 | 示例 |
|------|------|----------|------|
| **Definition** | `Resource` / `ContentDefinition` | 静态，编辑器配置，保存为 `.tres` | `AbilityDefinition` |
| **Runtime / Instance** | `RefCounted` | 运行时，每个实体或系统持有一份 | `AbilityInstance`, `DamageRequest`, `Wallet` |
| **Controller / Component** | `Node` / `SaveableComponent` | 挂在实体节点树上，生命周期绑定实体 | `AbilityController`, `HealthComponent` |
| **System / Service** | `Node` / `RefCounted` | 全局单例，通过 ServiceRegistry 获取 | `CombatService`, `QuestService` |

```gdscript
# Definition — 编辑器创建，通过 ContentService 查询
var def := Mkit.content()
var ability_def := def.get_resource("fireball") as AbilityDefinition

# Component / Controller — 从 EntityContract 语义入口查找
var ability_ctrl := EntityContract.get_controller(owner, "AbilityController") as AbilityController

# System — ServiceRegistry 获取
var combat := Mkit.combat()
```

---

## 实体契约与默认节点布局

每个游戏实体仍建议遵循默认节点树结构，但模块间访问的语义入口是 `EntityContract`：

```
EntityRoot                   ← 继承 EntityRoot，持有 entity_id
  EntityIdentity             ← 唯一实体 ID（运行时生成）
  Components/                ← 数据组件
    HealthComponent
    StatsComponent
    ResourcePoolComponent
    ExperienceComponent
    InventoryController
    AbilityController
    …
  Controllers/               ← 系统控制器（输入、AI、交互）
    InteractionComponent
    …
  Presentation/              ← 渲染与动画
    AnimationPlayer          ← Action 播动画的接缝节点（固定路径）
    Sprite2D / …
```

默认布局是可读约定，`EntityContract` 是代码访问合约。新接入代码优先通过 `EntityContract.get_component()` / `get_controller()` 获取组件与控制器，避免直接散落 `owner.get_node_or_null("Components/...")`。

```gdscript
# 推荐：通过 EntityContract 访问
var health := EntityContract.get_component(owner, "HealthComponent") as HealthComponent

# 错误：硬编码绝对路径或依赖节点顺序
var health := get_node("/root/World/Player/Components/HealthComponent")  # 脆弱
```

---

## 实体属性来源恢复（S02）

`StatBlock` 仍是基础属性和完整来源集合的唯一权威。`EntitySaveAgent` 对同一实体内的属性参与者先做联合候选校验，再由属性模块一次性提交基础覆盖、独立持久来源、装备与状态来源；控制器状态在任何属性或装备通知之前提交。存档按来源所有权保存：装备和状态只由其控制器记录并重建，独立持久来源由 StatsComponent 记录。此前保存格式中装备的重复属性记录仅在与装备重建的持久修饰完全一致时作为旧格式镜像接纳；冲突则拒绝，不保留第二份权威。未知、非法或冲突的候选拒绝，不暴露非法中间值；失败通过 agent 当前操作的返回值（非空错误原因）传递给 SaveService，不发成功通知；同步重入拒绝不污染外层结果，也不将存档标记 blocked。独立组件恢复保留其他所有者的来源，完整实体恢复应走 agent。缺失组件数据保留当前状态；新实体记录始终写入 `restore_groups` 映射（没有组成员时为空），每个组成员以保存 key 对应 `{group, role}`：group 标识联合提交边界，role 标识 owner 的稳定职责（stats、equipment、status）。在任何提交前拒绝缺失、错误组/职责或缺少必需标记的成员；已标记记录不按名称推断，普通组件可以使用历史默认 key。仅真正无标记的旧记录由已安装的属性组识别历史默认组件 key 及角色；无法识别归属的旧 key（以及未知普通组件）保留非致命诊断。正常装备替换/卸装、状态首次施加/移除与恢复共用属性候选提交路径：先提交属性和所有者状态，再通知，随后执行状态业务效果。正常属性变更的已提交通知内可以读取、校验及保存一致快照；实际实体读档未结束时仍可读取已提交属性组，但禁止 SaveService 将未恢复完的实体写回文件。重入属性写入及读档在准入处拒绝。该内部接缝仅覆盖实体级属性来源，不是跨实体、root 或 scope 的全局存档事务，也不实现未来状态调度系统。Kernel 只分派内部实体组，不引用 module 类型。

## 扩展 Bootstrap

游戏的启动脚本是 `GameBootstrap` 的小子类：登记 modules 层的内置模块和游戏自己的模块，模块列表写在启动场景里。

```gdscript
extends GameBootstrap

func _register_modules(catalog: ModuleCatalog) -> void:
    MkitModules.register(catalog)
    catalog.add(MkitModule.define("my_game", ["combat", "scenes"], {
        MyService.SERVICE_ID: MyService,
    }))
    # 需要不同实现时，在启动前按替换契约换入子类：
    catalog.replace(MkitModule.define("combat", ["effects"], {CombatService.SERVICE_ID: MyCombat}))
```

```text
# bootstrap.tscn
modules = PackedStringArray("my_game")   # combat、effects、scenes 自动补齐
```

> 当前限制、下一步路线和实现边界见 [roadmap.md](roadmap.md)；本文描述的是当前代码已实现的运行时形态。
