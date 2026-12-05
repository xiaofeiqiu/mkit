# Simulation Combat Contracts — Candidate Technical Design

> **WS1-M01-S06 本轮评审范围**为 §7.1 的增量修订。原 MK-D06 / MK-AC06 已进入正式基线。§1–10 其余内容保留原设计及当时验证记录。本轮采用基线 AGENTS.md 的 ForgeRelay 普通技术设计流程。

> 原设计提交时状态：候选技术设计，负责人已确认架构方向，待当前修订版独立 Design Review、完整契约批准及正式合入；未实现。真实消费方：Petbound WS1-M01-S01，覆盖 S02–S06。依 [Technical Design Workflow](README.md) 独立评审、负责人批准并合入 main 后才可实施；本文不替代当前源码 API。

## 1. 调查范围与证据

基线 main `52402553cc939d943ada7e9702a2dc6a204fe42b`；Petbound lock `02fb1fc22e5ffd5d169fdee4c7696ceb6ea0a1d7`，Godot 4.7.dev5.official.a8643700c。[版本比较](https://github.com/xiaofeiqiu/mkit/compare/02fb1fc22e5ffd5d169fdee4c7696ceb6ea0a1d7...52402553cc939d943ada7e9702a2dc6a204fe42b)：仅 AGENTS.md 与文档差异；调查中 main 更新的 2 commits 只改 Tracker 门禁，不改变源码。依据 [AGENTS](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/AGENTS.md)、[Architecture](../architecture.md)、[Compatibility](../compatibility.md)、[消费方 M01 Plan](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7c2affad1bc304e99fe25860c876c931e5e44662/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M01_Combat_Attributes_And_Health.md)、[M00-S03](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7c2affad1bc304e99fe25860c876c931e5e44662/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M00_S03_Technical_Design.md) SIM/TIME/ID/DEF/FAIL。目标：唯一节点无关属性/伤害/生命机制、显式随机、操作消费、已提交事实和实例隔离。非目标：空间、技能/状态计时、永久事务、存档恢复、ECS、驱动托管、游戏专属规则或新时钟。

| 实际源码 | 现状及缺口 | 复用/改造 |
| --- | --- | --- |
| [StatBlock](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/stats/stat_block.gd)、[StatDefinition](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/stats/stat_definition.gd) | 纯对象分阶段聚合；公开字典，查询原地排序，同优先级不确定、缺定义域校验 | 保留算法，封装权威来源/校验 |
| [StatsComponent](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/stats/stats_component.gd)、[StatModifier](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/stats/stat_modifier.gd) | Node 持有修饰缓存和 tick；可变引用绕 dirty；highest/lowest 边删边拒绝 | 核心承接来源原子变更，组件适配；M03 负责时序 |
| [DamagePipeline](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/damage_pipeline.gd)、[DamageRequest](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/damage_request.gd)、[DamageResult](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/damage_result.gd) | Resource 可变 Callable 列表、Node 请求、硬编码属性/抗性/HP/命中/格挡/最小伤害；缺流回退全局 RNG；未知类型当物理 | 一个显式计算核心；数值快照、配置与合法域；拒绝隐式默认 |
| [CombatService](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/combat_service.gd) | 无 pipeline 时另用 Node 公式和 RNG，含状态概率 | 显式统一计算，服务仅组合/适配；状态触发非本范围 |
| [HealthComponent](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/health/health_component.gd)、[ResourceSet](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/resource_set.gd) | Node 持有 HP/dead；先 status、damaged 和应用事件再 die；治疗回报请求量；ResourceSet 缺严格初始化/校验 | 复用私有资源存储、权威生命变更与实际差值；先提交后发布 |
| [CombatEvents](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/combat_events.gd)、[DealDamageEffect](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/damage/deal_damage_effect.gd)、[HealEffect](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/health/heal_effect.gd)、[ApplyStatModifierEffect](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/modules/combat/stats/apply_stat_modifier_effect.gd) | Node/Object payload、全局服务、组件提交 | 值事实契约与现有场景消费方迁移 |
| [Simulation](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/simulation/simulation.gd)、[SimulationClock](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/simulation/simulation_clock.gd)、[TaskScope](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/simulation/task_scope.gd)、[RandomStreams](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/services/random_streams.gd)、[EventBus](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/events/event_bus.gd) | 本地 clock/ids/random/events；同步事件值快照、is_publishing，close 可中止分发；裸 RNG 关闭后不可撤销 | 复用同一实例、子 Scope、命名流、事件；不把裸写能力交观察者 |

已读 [test_combat_service](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/test/unit/modules/test_combat_service.gd) TC-CMBT-01–18（旧 Node 公式、随机闪避、暴击、状态和 ResourceSet）；[test_simulation](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/test/unit/kernel/test_simulation.gd)（值快照、非法 payload 不耗 ID、ID 耗尽、1000 生命周期、发布栈关闭、无观察者一致）；[test_simulation_primitives](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/test/unit/kernel/test_simulation_primitives.gd)（命名流与关闭）；[test_simulation_clock](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/test/unit/kernel/test_simulation_clock.gd)、[combat integration](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/test/integration/test_combat_status_feedback_integration.gd) 回归入口。静态证据不等于执行测试。

## 2. 选型与模块边界（MK-D01，方向已确认）

A 直接在 headless 树组装组件：短期复用但仍依赖 Node/全局状态、违反所有权；B 演进现有 combat module 的无节点核心，真实 Node 用途适配同一算法和生命机制（推荐）；C 新 ECS/第二 combat engine：重复权威且过度设计，拒绝。Game → combat module → kernel，反向禁止；应用 Registry 不拥有 Simulation Actor。**候选责任划分（语义名，尚非当前 API）**：使用 combat 的每个 Simulation 生命周期内恰一个 MKit combat module 的 CombatRuntime；不使用 combat 的 Simulation 不创建它。不是每个 context 一个 Runtime，也不引入通用 Actor registry。以下接口形状和新增唯一性门禁为当前修订候选，待独立评审与完整设计批准。

| 角色 | 权威与职责 | 不负责 |
| --- | --- | --- |
| Simulation owner（下游运行组合根） | 持有 Simulation 及唯一 CombatRuntime 强引用、显式配置游戏 Policy、创建/结束游戏 Actor、安排合法命中发生及逻辑调度；消费直接事实、决定业务生命周期与合法暂停命令；在安全交接关闭 Runtime 再 dispose Simulation | 不自行分配运行 Actor ID、签发/校验框架句柄、维护第二份 combat 归属映射/属性/HP 或发布同一结算事实 |
| CombatRuntime（MKit combat module，无节点） | 绑定一个 Simulation，唯一执行 Actor ID 分配/句柄签发与校验、活跃 Actor combat 记录及跨 context 绑定唯一性；持有唯一 Actor StatBlock/生命记录与全部受控 context/activation 登记；实例级 operation guard、计算调用/提交/事实发布与作用域退休强制点 | 不拥有 Simulation/驱动/游戏规则/空间或技能状态；不提供通用 ECS、全局 registry 或第二 ID 序列 |
| CombatContext（MKit combat module，per-context 受控门面） | 从 Runtime 创建、借用同一 Simulation 的专属 child Scope 和显式命名随机流；持有受控 context/activation 身份与只读查询/授权操作入口，转交 Runtime 校验和结算 | 不独立分配 Actor ID、不维护第二份 Actor/HP/属性、不自行 publish 战斗事实或关闭整个 Simulation |
| ActorLife（MKit 内部每 Actor 的生命状态记录，语义名） | Runtime 私有唯一 current HP/dead；max 查询该 Actor 的唯一 StatBlock；按 §5 产生候选生命变化 | 不独立对外提交/发布或持有第二份 max HP；不是运行/上下文 owner |

原来 per-context 门面持有身份/状态的表述被此边界取代；游戏 Actor 只持有上游只读身份句柄及自身其他领域状态。游戏目录、类型/数值、玩法规则由下游选择，不嵌入框架。

### 唯一 Runtime 的强制入口

现有 [Simulation](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/simulation/simulation.gd) 是固定组件 RefCounted，当前没有 module 附加/唯一声明入口，kernel 不能引用 CombatRuntime。仅规定由下游创建一次、每 context 各自校验或用全局 map 都无法满足框架独立验收。候选选择**最小 Simulation 局部一次性所有权声明**：在 kernel Simulation 增加内部 module 协作接口（语义名 `try_claim_runtime_domain(key: StringName) -> bool`），只在该 Simulation 私有集合记录已经成功声明的非空 domain key；不持有模块对象、不提供服务查找、替换、解除声明或全局索引。实际需要的唯一消费者为 combat module，使用固定保留 key `mkit.combat`；kernel 不认识该具体 key 或任何 combat 类型。不引入通用模块管理/插件注册系统、不使用对象元数据或静态全局表绕过所有权。具体公开/内部命名随完整设计评审确定。

- 创建必须由 Simulation owner 在正常非推进/非发布/非故障安全边界调用 CombatRuntime 的唯一工厂（语义名 `attach(sim, ...)`）。先验证精确 live sim/clock/events/ids/random、作用域及必要只读配置，构造未激活候选，不调外部可写回调、不分配 Actor/事件 ID、不抽样、不注册任务/订阅；最后同步向 sim 声明固定 key，成功才激活并交付强引用。声明入口检查 sim/clock/events/ids 存活、clock 非推进/非故障、EventBus 非发布、key 非空且未声明；检查和写入集合无用户回调、不消耗 ID/RNG、不部分写入。重复 attach（含另一个 owner/工厂及尝试关闭后重建）、空 key、disposed/故障/不安全边界均拒绝，既有 Runtime 与所有状态不变。未成功的候选不具备公开写入能力，直接构造未 attach 的对象不合法；成功声明与候选激活间不允许任何用户代码或其他可拒绝步骤。若不可恢复内部故障发生于该边界之后，视为技术故障，停止该运行，不释放声明再创建。
- Simulation owner 持有 Runtime 强引用；Runtime 仅弱引用精确 Simulation（不反向拥有 sim），持有活跃记录及 context；context/句柄不拥有 Runtime 或其权威状态，回指为弱引用/只读身份并由 Runtime 核验精确对象。声明在该 Simulation 整个生命周期内不可释放，Runtime close 后仍拒绝第二个 Runtime；dispose 后即使集合释放也禁止重建。正常关闭顺序及异常 fail closed 见 §7。仅可信组合根获得写入口，裸 GDScript 内部字段/保留 key/核心容器写入不是受支持 API；不声称脚本沙盒安全。此窄 kernel 变更属 §8 S05 的实现与独立回归范围，未在本 PR 实现。

## 3. 属性公共契约（MK-D02，S02）

输入：只读属性定义（稳定非空 id、必需/可省略、可省略时显式有限默认值、有效值域与边界策略）、主体初值；必需项缺失拒绝，可省略才用声明默认，未知 id 不默认为零。权威 StatBlock 持有 copy-in 的数据；查询返回值，无可写容器/修饰引用。候选操作 query(id)、replace_source(source_id, modifiers)、remove_source(source_id)、set_base_batch；结果为 success/no-change/rejected+原因。修饰 key=(source,modifier,stat)，不同来源不互删；同源整批替换/移除，失败保持原状态与缓存。不存在的来源删除为 no-change。

### 域与原子校验（候选最小契约）

- 每个定义可独立声明下/上界（可无界），有界端为有限值、inclusive/exclusive 与越界策略 REJECT 或 CLAMP。CLAMP 只可用于闭端；开放端必须 REJECT，不发明 epsilon/最小正值。定义区间须非空；相等端点只有两端闭合才合法。基础值及默认值必须 finite 且已在声明域内，越界即拒绝，不默默修复内容。定义域不等于修饰值域。
- 修饰 raw 值必须有限；flat、percent_add 可正可负；percent_multiply 为非负因子（1.2 而非 .2）；override 与 clamp 值有限，override 按最终有效值策略处理，不要求 raw 属于基础值域。来源 clamp 端为闭端。未知 id/空 key、重复 key、无效枚举/因子或非有限输入整批拒绝。不存在的属性不可由修饰偷偷创建。
- 先按确定顺序聚合：(base+sum flat)×(1+sum percent_add)×product factors → override；任何中间非有限/溢出立即拒绝，即使后续 override 可遮蔽。排序 (priority,source_id,modifier_id) 固定字典序，最大 key override 胜（候选，待批准），不依赖插入/Hash。然后核对来源 clamp 闭区间与定义域交集非空（包含开放端）；先对来源 clamp 夹取，再按定义域逐端应用 REJECT/CLAMP。若最终值不同时满足来源 clamp 与定义域则拒绝（例如来源把有效值压到开放端）；不将 REJECT 当 clamp。有限 float，读不修改列表。
- 所有受影响属性的候选有效值、缓存失效及必要的生命上限重整（§5）先验证再一次提交；失败时基础/来源、既有缓存/dirty 状态、HP/dead 及事实不变。计算候选不得污染已预热缓存；成功后才 invalidate/更新受影响项。所有已进入 Simulation 的公开 mutation 经过 §2 CombatRuntime 同一实例级 guard；低层独立属性/生命算法可作单测，不向运行内外暴露第二写入口；低层不计时。

旧 UNIQUE/HIGHEST/LOWEST 选择语义仅真实调用方需要时显式映射；不能静默删其他来源或形成平行算术。未来状态叠层/计时的授权移除由实际消费者设计。下游选择各属性的边界政策；框架不硬编码属性名称或域。

## 4. 伤害公共契约（MK-D03，S03）

**候选改变：不在 MKit 定义游戏伤害公式，也不为下游未来平衡预设内置公式集合。** 既有 DamagePipeline 演进为统一计算执行器；各游戏在组合时显式提供唯一受信任、只读配置的计算 policy，MKit 不依赖游戏实现。旧公式如仍有真实场景消费者，迁移为明确选用的 policy（不得作为缺失策略的 fallback）；复用同一计算/校验入口，不引入 DSL、规则图或多套结算器。

候选接口语义：evaluate(合法请求值快照, policy, explicit stream) → success(computed_amount, critical, 可选 finite acyclic value trace) 或 rejected/error。请求仅含局部 source/target ID、已声明类型、各自有效属性/生命读数的只读值副本、该次命中已校验的只读参数；具体属性目录、映射、攻击/防御计算、暴击资格/倍率/随机规则、舍入、最低伤害与零伤规则由 policy 决定。当前 HP 由 CombatRuntime 的 ActorLife 私有记录读出，不复制到 StatBlock。通用入口拒绝缺 policy/不合法 Runtime 或未授权操作、未知未配置类型、无效或非有限值、缺所需流；policy 明确检查自身必需读数/参数、输入域、中间算术与输出，成功 computed_amount 必须非负 finite、critical 明确 bool，trace 不含 Node、Callable 或运行时对象。不允许调用方传入已经计算的任意结果跳过该入口；MKit 不隐式追加减伤、取整、最小伤害或随机命中/闪避。

确定性与无副作用候选：policy 为受信任的同步游戏代码（不是任意不可信脚本沙盒），只读值输入、无外部写入/时钟/全局 RNG/订阅/跨实例引用；不得在共享 Resource 挂可变 Callable 列表。使用本 Simulation 命名流，缺流拒绝（即使 policy 不抽样）。为支持公式替换且不因无效 policy 输出消耗权威 RNG，执行器从显式命名流当前 seed/state 初始化一次操作私有的临时 RNG，给 policy 仅限本次调用的受控取样方法（例如 randf，关闭后不可调用；不交出裸生成器/重设 seed 能力）；这是同一流的候选游标，不是新的持续流。先校验身份、配置、payload、scope 等，再在 operation guard 内调用 policy；任何计算失败、非法输出或候选 HP 失败丢弃暂存状态；原权威流/HP/ID 不变。成功后仅由 CombatRuntime 一次提交最终候选 RNG state 与 §5–6 的权威结果；独立计算验收可显式接受计算并提交该流进度，但不会提交 HP 或事实，不可把输出当重放请求。计算 guard 也防止 policy 间接重入；失败和回调异常按可检测的错误返回处理，Godot 脚本无法捕获的运行错误属技术故障，不能声称已经原子处理任意异常。

没有游戏策略默认抽样规则；仅 fixture/下游选择 p=0/1 或不具暴击资格时零抽样、0<p<1 恰一次 randf()<p。框架只验证概率方法合法并保证同 seed/state 与同样调用顺序一致；无隐式 RNG 回落。校验策略替换、拒绝后权威 RNG state 不变及过期采样能力失效；验收不承诺不同平台/引擎位级相同。临时 RNG seed/state 复制、同步 scoped callable 及释放的 GDScript 可行性尚需验证；若不能保证该边界，先回到设计审批，不落地另一套公式或静默消费随机。

## 5. 权威生命（MK-D04，S04）

CombatRuntime 创建 Actor 时显式初始化其唯一 ActorLife 的 current HP；max 只查询同一 Actor 的权威属性；可私有复用 ResourceSet（消除隐式初始化满值及不合法 provider）；0<=HP<=max、max>0、值 finite；dead 与 HP=0 一致并与生命一步提交。死后普通新伤害/治疗拒绝，无隐式复活；初始死者资格由配置明确。

候选数值表示为有限 binary64；先计算并校验可表示的 after，再以实际提交的 before/after 求变化量，不把理论限额当作已扣血量。伤害：computed>=before 时 after=0，否则 after=before-computed；恢复：requested>=max-before 时 after=max，否则 after=min(max,before+requested)；输入须非负 finite，候选运算非有限、越界或方向错误拒绝，不产生部分写入。伤害 actual=before-after，治疗 actual=after-before，均按已提交值的有限差值记录；返回 before/after/max/requested 或 computed/actual/lethal（仅 alive→dead）。当浮点舍入导致 after=before，actual=0，不发布虚假伤害/恢复变化；合法零变化命中按 §6 处理。反向舍入可能使 actual 略大于请求量；本候选明确只保证表示状态与差值一致，不保证连续实数下的严格请求守恒、不补最小 1、不累计隐藏余数、不使用 epsilon 触发死亡。若产品要求每次小伤必生效或不超请求的精确守恒，应先批准有界/量化数值模型（或其他可证明的表示），不能把本候选默认为满足这些产品约束。

max 属性变更使用同一批次候选计算，先验证新 max，再按显式策略重整 HP：本阶段提供明确、只读的上限重整策略选项（语义名，签名待评审）：KEEP_CURRENT（原有 Node 消费行为）与 ADD_MAX_INCREASE（当前下游明确消费需求）。两者在 dead 时保持0、new_max<=old_max 时 after=min(before,new_max)；在 alive 且 new_max>old_max 时，前者保持 before，后者令 delta=new_max-old_max，若 delta>=new_max-before 则 after=new_max，否则 after=min(new_max,before+delta)。按有限 binary64 校验 after>=before 且 after<=new_max，不伪造不可表示的差值；非有限/方向非法拒绝。由实际游戏或场景消费方在组合时显式选择，不设隐式默认，不把某游戏选择固化为框架规则。属性与 HP 原子提交；保比例等其他策略等真实需求，不预造。合法下限为正且有限，非有限/无合法 HP 候选拒绝；上限变化的事实携带 before/after HP 及 old/new max 和实际变化原因（不是伤害或治疗）。低层不自行发布或调用状态/奖励。负责人已确认有限 binary64 方向，并明确下游需采用 ADD_MAX_INCREASE；具体公共契约及可行性仍待独立评审与完整设计批准。

## 6. 单次消费、状态提交及实例事实（MK-D05，S05）

### Actor 身份与注册（Simulation 作用域）

一个 Simulation（实际运行）中，所有可观察 Actor ID **跨 combat context 唯一、稳定且不重用**，而不是 context 内局部唯一。直接复用该 Simulation 的 `IdSequence.next_id("actor")`（[IdSequence](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/addons/mkit/kernel/services/id_sequence.gd)），由 Simulation owner 授权调用 CombatRuntime 创建入口，实际分配及注册由 Runtime 强制执行；不按 context 重置计数，不以角色名称、Definition id、节点名或调用方传入的字符串作为运行 Actor ID。不新增 kernel Actor registry、第二个 ID 序列或应用全局服务。Actor 创建由 CombatRuntime 在统一 guard 内先校验精确 Runtime、live Simulation/Scope、Definition/初始状态、授权与全部可检查前置条件，随后一次从该 Simulation.ids 分配并建立活跃身份及唯一权威 combat 状态；分配耗尽/非法输入纯拒绝，不建立身份、不修改计数/随机/HP/事实。M01 创建单 Actor；批量创建若将来确需则另定原子契约，不以重置/恢复活动 IdSequence 回滚已发行身份。

- CombatRuntime 私有活跃映射是 combat 身份及绑定唯一性的**唯一执行点**：每条记录含分配的 Actor ID、Runtime 签发的精确身份句柄、唯一 StatBlock/ActorLife、明确的 Actor 所属生命周期（runtime-scoped 或指定 context-scoped）、当前绑定 context（可空）。不维护全历史 ID 台账或通用 ECS registry；只登记实际活跃 Actor。句柄是只读身份引用，不持有状态写能力，校验须匹配该 Runtime 活跃映射中原始对象身份（不只比较字符串/字段），并校验当前 runtime/sim/有效作用域。context 的注册/解除绑定经 Runtime 统一入口；Runtime 校验目标 context 属于自身且活跃、句柄真实、生命周期允许、未绑定其他活动 context；批量绑定（含同批重复句柄）先完整校验再提交。已绑定重复/跨 context 注册、伪造字符串或句柄、过期/退休身份及跨 Simulation 引用均拒绝，不替换已有 Actor，不分配 ID 或消耗 RNG、不改状态/订阅/事实；合法 context 绑定不分配第二 Actor ID。所有绑定检查与写入共享同一 guard，不在每个 context 中各自维护权威映射。
- Simulation owner 在创建时显式选择 Actor 生命周期：runtime-scoped（可解绑/在 Runtime 内合法换绑，由 Simulation owner 显式请求实际退休或 Runtime close 时退休），或指定当前活跃 context 的 context-scoped（只可绑定该 context，随其退休）；不自动推断玩家/敌人类型。Runtime 在 context 退休时解除其全部绑定并失效相关 activation，自动退休其 context-scoped Actor；runtime-scoped Actor 留在同一 Runtime，可在后续合法 context 重新绑定，保留原 ID 与唯一 HP/属性状态；显式退休只能经 Runtime，先解除绑定及失效涉及该 Actor 的相关 pending activation/凭据，再移除活跃记录，旧句柄永久失效。新 Actor 即使同名/同 Definition 也分配新 ID，计数不回退。Runtime close 退休全部剩余 Actor（含未绑定的 runtime-scoped Actor）；不以 context 关闭重建 Runtime。M02 具体空间生命周期/合法编排另行设计；本契约只约束 combat 身份及权威归属。保留 actor 前缀由 Runtime 发行，可信组合根禁止活动运行期间调用 raw IdSequence.from_save_data 或自行分配/重设该前缀；底层裸容器并非沙盒。本次不改 ID 存档协议，M12 恢复必须在新恢复运行的 attach/发行前验证同一逻辑运行身份及计数高水位，禁止旧 ID 对应新主体。
- 同一 Simulation 的 `source_id`/`target_id`（Actor 字段）以及 payload 中的 actor/killer 等身份统一取已验证的权威 Actor ID；hit/operation/event ID 仍由本 Simulation 的对应序列分配，不能代替 Actor 身份。不同 Simulation 可以出现同一文本 ID，但运行身份/Simulation 归属隔离；跨运行日志以运行身份限定，不将局部 ID 直接当全局 ID。事实及 receipt 直接沿用这些 Actor ID，不需要 UI、监听者或日志事后补 context 前缀。非 Actor 来源若业务允许则按其显式类型/来源契约表达，不能伪装成 Actor ID。

### 单次发生与消费

空间、技能判断命中合法性，结算只接受受权的 occurrence。候选三种去重：按 target/time 错杀同刻合法命中；全历史全局 ID map 无界；推荐真实发生的生产者每次只向 CombatRuntime 请求签发一次 context/activation 绑定凭据（Runtime 用局部 IdSequence 分配 hit id，immutable source/target/参数，PENDING→COMMITTED/FAILED/RETIRED）。Runtime 提交验证精确凭据、所属 Runtime、context、Actor 绑定与 activation（不是可伪造字符串），copy-in；拒绝发行不分配 ID，重复提交不重分配、不重抽。已消费凭据携带已有结果副本（含最终状态及事实身份；新接受事实前缀为空），活跃 activation 仅保留尚待提交凭据；关闭/取消使旧引用无效、回收 pending slots，不维护无界全历史。有效重复返回已有结果（在所属 Runtime/context/activation 及绑定仍有效时先于目标死亡判定）；失效凭据拒绝。真实 occurrence 不可重新签发属于生产者责任，M02/M03 需验证，独立攻击同刻分别签发。GDScript 封装、生命周期及保存恢复仍须后续验证，不保证任意复制/栈内保存。

- 准入：CombatRuntime 校验 live runtime/context/scope/clock、Actor 绑定、Simulation owner 授权及 flow，busy 或 EventBus.is_publishing 拒绝外部重入；合法 Simulation owner 编排的定时任务可在 clock 推进内执行（不能一概拒绝 is_advancing）。新请求检查 actor 所属、存活资格、授权凭据、数值、流、可达算术、值 payload；拒绝无 HP/属性/RNG/ID/任务/连接/成功事实副作用。延迟攻击的 source 死亡/快照政策由调用者显式声明，M03 批准后接入。
- 进入唯一 CombatRuntime 的 Simulation 级 operation guard（跨全部 context），读取当时权威数值，按 §4 暂存 RNG 与 policy 结果、按 §5 计算候选 HP；已知非法的计算/HP 候选在消费提交前拒绝并丢弃暂存，不改变权威 RNG/HP/ID/凭据；全部准入后唯一消费并提交 RNG state+HP+death+凭据状态，最终结果在发布结束后携带事实交付记录；影响 max 的属性变更也同一 guard。每个运行写入口（创建/注册/解绑/退休 Actor、创建/关闭 context、伤害/恢复/属性/发行/关闭 Runtime）均检查同一 guard 与发布栈；policy 执行期间也不能绕另一 context 写入。观察者只获独立值快照；不能写另一 Actor 或直接推进；M03 合法触发走其获批逻辑调度。
- 候选通用 CombatEvents 值事实：每次合法命中 `hit_resolved`（hit id、computed/actual、type、critical、before/after/max、lethal）；actual>0 接 `damage_applied`；alive→dead 接 `entity_died`；每次合法治疗完成发布 `heal_resolved`（操作 id、requested_amount，即调用方显式提供的已计算治疗量；actual_amount、before/after/max，允许 actual=0），实际治疗>0 再发布 `health_restored`（同一操作 id、requested_amount、actual_amount、before/after/max）；max 变化 `health_changed`。关联操作 ID、按本节 Simulation 级身份契约确定的 source/target（包括 actor/killer payload）；EventBus 注入 sim_time_ms/event ID，不传 Node/可变结果；damage_applied/health_restored 只基于 §5 的实际可表示差值，不以 computed/requested 为变化量。零伤仍有 hit_resolved、但无 damage_applied；满血合法治疗只有 heal_resolved、无 health_restored；非法/拒绝操作无成功事实。requested 与 actual 分开，显示和任何产品统计策略由下游选择，不能把 requested 伪称真实 HP 增量。名称、payload、顺序为当前候选公共契约，待独立评审与完整设计批准。首事实前已完整 HP/dead，CombatRuntime 唯一发布；返回和已提交状态一致。
- **直接交付已接受事实（候选）**：现有 EventBus.emit_event() 仅返回 bool，且 close() 清空 recent cache；不能从监听者、缓存、预测 event ID 或事后重发推导接受记录。建议 kernel 的同一个 simulation 发布路径增加最小的 receipt 返回入口（候选 emit_event_with_receipt），既有 bool emit_event 委托同一路径判断 accepted。现有校验/复制/本地 ID 分配/元数据注入保持一处；成功分配并形成事实时在分发前捕获独立有限值 receipt（event_id、event_type、source_id、target_id、sim_time_ms、完整已接受 payload），同一个事实只 dispatch 一次；失败返回 rejected/no receipt，不分配额外 ID。同步分发期间意外 close 仍返回已经接受的 receipt，即使后续 listener 未获通知。保持应用 EventService/既有 bool 语义，不另造 EventBus；改动归 MKit S05，kernel 不依赖 combat。
- 结算入口持有本次操作内按发布顺序的 receipt 前缀；每次取得 receipt 立即追加，不依赖 observer。返回值包含 status（COMMITTED/ACCEPTED_FAILED/REJECTED/已消费重试）、操作身份、真实 HP/死亡/诊断，以及本次新接受的有序 receipt 前缀；历史重复返回原结果快照但新前缀为空，明确禁止再次追加日志或发布。Simulation owner 在 Runtime 结算返回（含故障）立即取走该前缀，作为同一权威日志的一次直接交付；按 receipt 身份/顺序记录，无观察者、有观察者、缓存容量0均一致；在退休/释放前先交付，不等下一帧。无需维护第二份长期框架日志。若一次结算的第 k 个必需事实不被接受、或已接受后实例意外关闭/故障，停止后续发布、锁存故障并返回 ACCEPTED_FAILED，前缀仅含真实接受的事实（含导致关闭的事实），保留已提交 HP/dead/RNG、凭据不可重用；不回滚已观察事实、不重抽/重发、不伪造玩法结局；Simulation owner 在安全退出边界调用 Runtime 退休。正常路径保证全序；故障路径保证已接受前缀真实，不保证所有 listener 获通知。

## 7. Runtime 与 Context 生命周期（MK-D06，S06）

Simulation owner 按 §2 在安全边界一次 attach CombatRuntime，保持强引用直至完成 Runtime close；Runtime 借用精确 Simulation，不新建 Simulation、绑定 driver、advance、读帧或全局服务。Runtime 的 context 创建入口验证 live runtime/sim、属于本 sim 的活跃父 Scope、显式命名流、必要 Definition/Policy 及授权；仅通过 Runtime 创建/登记专属 child Scope、context 与 activation，失败不部分注册。Scope 祖先关系必须属于本时钟（使用现有 clock/TaskScope 所有权关系；若需要公开只读归属校验，作为该切片最小 kernel 接缝评审，不复制 scope 树）。Context 仅引用 Runtime 的受控记录；不存在脱离 Runtime 的有效 context。操作顺序沿现有 due_ms/order/enqueue_seq；暂停冻结定时任务，合法暂停期命令由 Simulation owner 准入（不推进时间），Runtime 仍检查统一 guard。

**统一显式退休**：TaskScope.cancel() / clock._cancel_scope() 只取消任务，不解绑 EventBus。CombatRuntime 管理自身全部 context、Actor、activation 与受控订阅的所属关系，拥有 context 专属 child Scope 的取消权。Simulation owner 负责游戏决定、外层编排、最后 receipt 交付及实际父 Scope 的关闭，不能自行清理框架记录。所有以下操作在合法 D5 安全边界执行（含授权 advance_completed 退休交接，不在事件/普通 callback 中销毁）：

- 结束单一 context：Simulation owner 请求 Runtime.retire_context（语义名），由 Runtime 先禁止所属新写/订阅，确认已返回的最后 receipt 已由 Simulation owner 交付，失效 activation/凭据，解除登记和 Actor 绑定、退休 context-scoped Actor（保留 runtime-scoped Actor 及其唯一状态），释放 context 流/状态引用，再取消该 context 自有 child Scope。不能跳过 Runtime 直接取消 child Scope。
- 取消含 context 的游戏父 Scope：Simulation owner 先请求 Runtime 统一退休该子树内的全部 context（语义名 retire_scope_contexts），Runtime 验证归属并根据真实 scope 祖先关系识别受影响者，按上述顺序完成清理/取消各自 child；随后 Simulation owner 取消其实际拥有的父 Scope。子树外的 context/Actor 绑定/任务/订阅不受影响；runtime-scoped Actor 不因某一 context/子树结束自动退休。直接裸 parent.cancel() 绕过该入口不受支持。
- 关闭整个 combat Runtime：Simulation owner 在安全交接调用 Runtime.close，Runtime 进入 closing 禁止新写，退休所有 context（按同一入口、确定的创建顺序），退休全部剩余 Actor（包括未绑定的 runtime-scoped Actor）、失效所有句柄/activation，释放自身订阅、状态/流及 sim 弱引用，标记 closed。幂等；不取消非 combat Scope，不关闭 clock/EventBus/random/ids，不清除 §2 一次性声明，不允许恢复或重新 attach。Simulation owner 确认最后 receipt 已交付及 Runtime 已关闭后才能释放 Runtime 并正常调用 Simulation.dispose；现有 dispose 顺序（clock._close→events.close→random.close→ids.close）不改，所有 combat 正常清理发生于 IdSequence.close 之前。不依赖引用计数析构触发业务清理。暂停且永不再推进也可显式同步退休。

**防御性处理**：未经约定的 raw child/parent cancel 或意外 sim/bus/clock/ids/random 关闭/故障后，Runtime 依据精确 sim、容器、scope 活性使相应写入口和旧受控回调立即 fail closed；跨 context Runtime guard 保持到当前合法操作及事实交付结束。若发布过程中 raw dispose，已接受 receipt 前缀仍按 §6 返回给 Simulation owner，不因容器已关闭而丢失；由 Simulation owner 在当前外层命令/推进返回或 advance_completed 的安全交接调用 Runtime 退休受影响 context 或 close（整个 sim/核心容器故障时关闭全部）。异常清理不得再调用已关闭 EventBus/clock/ids/random 的写入口；已关闭的资源视为已解绑/取消，未关闭的由 Runtime 显式释放；不需要活的 IdSequence 才能废止旧句柄。非所属 Scope 不受影响；不依赖下一次战斗写入。越权 raw cancel/dispose 若无任何 owner 交接，当前 kernel 不提供自动通知，不声称瞬时解除订阅；发现即技术故障，Simulation owner 必须显式完成 Runtime 清理，不能创建有效新 Runtime 或使用旧引用。正常生命周期不新增 kernel 取消监听机制或反向依赖，裸 RNG 不可撤销、禁止向观察者/旧 activation 暴露。

验收需测试由 Runtime 同步退休单一 child 与 parent 子树（Simulation 保持活跃）、runtime-scoped Actor 换绑/显式退休、Runtime close 与正常 Simulation dispose 顺序、重复 attach/close、异常 dispose 后清理；包含暂停不再推进、所属订阅计数回归、pending=0、旧凭据/句柄/回调失效、其他 Scope 独立，见 MK-AC06。不依赖 GC 或 EventBus recent cache。

### 7.1 S06 修订：在安全交接识别失效 Context

| 任务字段 | 本轮定义 |
| --- | --- |
| Task ID / Objective | WS1-M01-S06。在第一个安全交接识别已失效的 Context，使 owner 能在下一笔输入到期前完成所属资源清理。 |
| Scope / Dependencies | 修订 MK-D06 和 MK-AC06 对 PB-T03 / PB-V06 的交接约定。沿用既有 owner、时钟、运行时及退休入口。依赖 S05 直接回执交付和 S06 已交付的按身份、按子树退休能力。 |
| Complexity / Recommended Model / Recommended Reasoning Effort | 中等；Codex Sol / High。风险集中在任务与订阅释放可同步重入，以及局部撤销和整实例故障的区分。 |
| Technical Design Required / Design Requirement Rationale | Yes。为既有生命周期判定增加受支持的只读公共接口，需绑定调用时序与所有权。 |
| Acceptance Criteria / Validation Plan | 下表沿用 MK-AC06、PB-V06，分别由上游模块测试和下游真实 owner 集成测试验收。Manual Acceptance Required: No。 |

#### 已复现的调用链

MKit 正式基线为 `bc17b883477f24299a22fd5a9116093c99fdbce6`。Petbound 正式基线为 `73ae4545752257ff531dde6fa9f2a8876c195840`，其 [S01 技术设计](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/73ae4545752257ff531dde6fa9f2a8876c195840/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M01_S01_Technical_Design.md) 的 PB-T03、PB-V06 规定 owner 交接及最后回执顺序。受阻运行 `f486444a-7e08-4576-a86e-96e1b2d8f5da` 的本地候选为 `cez/f486444a` / `3f7f387fa66de22d0485b41b49cc2259504428b4`。两版的 `petbound/mkit.lock` 均指向上述 MKit SHA。

1. Petbound 的 `EncounterCombat.RuntimeEncounter.open` 创建业务 Scope，再由 `CombatRuntime.create_context` 在其下创建私有 child。`PetboundCombatRun.schedule_input` 在业务 Scope 上排队。裸取消框架 child 会阻止旧 Context 写入及回调交付，但业务 Scope 仍活跃，EventBus 仍可持有受控订阅。
2. `AdventureRuntime._on_pb_advance_completed` 调用 `_check_pb_advance_health`，战斗子类进入 `_reconcile_combat`。候选只检查业务 Scope 关闭或 encounter 的撤销标记。在无人尝试新写入、输入尚未到期时，两项都未触发。`CombatContext.read_actor` 需要绑定的 Actor；`CombatRuntime.read_actor` 读取仍登记的记录；尝试 `begin_activation` 会在成功时创建状态。三者均不能作任意 Context 的只读探针。
3. 在只读导出的候选上运行以下命令（从持有该候选的 Petbound 仓库运行，需锁定 Godot 及锁定上游可访问）。归档不含本地导入缓存，项目验证入口自行隔离存档、验证 vendor 和 GUT 沙箱。

```sh
set -e
repro=$(mktemp -d)
git archive 3f7f387fa66de22d0485b41b49cc2259504428b4 | tar -x -C "$repro"
(cd "$repro" && make check GODOT=/Applications/Godot.app/Contents/MacOS/Godot)
```

本轮复跑 Godot `4.7.dev5.official.a8643700c`，unit 129/129，integration 63/64，`make check` 退出 2。唯一失败用例在 `petbound/tests/integration/test_petbound_combat_lifecycle.gd` 的 `test_v06_raw_child_retires_at_handoff_before_next_due_input`。取消 child、推进到 1 ms 后暂停，321、322 行在有 Actor 和无 Actor 两组均读到 pending=1、订阅数=1（预期均为 0），324 行在有 Actor 组仍读到 actor_1（预期空快照）。共五个失败断言。上游既有 `test_mk_ac06_paused_retirement_releases_only_owned_work` 在注入后直接指定已知的 A/B 调用退休，覆盖清理效果，未覆盖 owner 如何发现失效者。

#### 候选接口与交接协议

**仅新增 `CombatRuntime.is_context_live(context: CombatContext) -> bool`。** 接收 owner 持有的精确对象，直接复用 `combat_runtime.gd` 的 `_live_context`，内外共用一个判定。返回 true 要求该 Runtime 仍登记同一个 Context，Runtime 和 Simulation 及所需核心容器健康（含 clock、root Scope），专属 child 未关闭，命名流仍解析为原对象。null、手工构造、其他 Runtime 签发、已退休、流丢失或被替换、整体关闭或故障均返回 false。结果与 Actor 数量无关。健康 Context 在暂停、发布、推进及完成回调中仍可读取真实活性；读取不进入写门禁，不分配 activation/ID、不抽样、不发布、不改变队列或订阅。结果仅描述读取当下，后续写入及退休仍执行各自原有校验。

**Petbound owner 负责发现，MKit Runtime 负责撤销。** owner 已有按创建顺序登记的 encounter 及精确 Context。在受权的 `advance_completed`（clock 仍 advancing 且 completing）和外层命令的首个安全返回边界（含暂停时显式协调）执行同一检查。普通定时回调、policy、事件发布及结算栈内只允许既有 fail-closed 检查。到期输入在调用业务 Callable 前仍须验证其准入能力。没有 owner 交接时，自行裸取消不会同步通知 owner。

1. 当前结算先返回，owner 在其写门禁内按顺序把本次新接受的 receipts 值副本各记一次。若在普通推进回调内，保留诊断，推迟破坏性清理到受权完成回调。若 owner 的运行根 Scope 被取消、clock 关闭/故障、events/ids/random 已关闭、Simulation 已 dispose 或结算返回 `ACCEPTED_FAILED`，按整实例故障收尾；单个查询为 false 本身不足以判定整实例故障。
2. owner 持有同一防重入门禁直至本次交接结束，期间禁止新增 encounter。每轮先复查第 1 步的实例健康条件；若已故障，直接转第 3 步。实例健康时，从头按创建顺序检查仍登记的 encounter 的业务 Scope 和 Context 活性，包括没有 Actor 或到期任务的 encounter。
   - 发现首个已撤销者，禁止其新输入，按精确身份调用 `retire_context`。Runtime 释放受控订阅、activation/命中资格、绑定、context-scoped Actor 和剩余 child 工作。成功后 owner 移除对应 encounter，取消其独占业务 Scope 或所属输入句柄。显式结束整个活动子树时，先用 `retire_scope_contexts(parent)` 退休其 Context 再取消 parent；已经裸取消的 child/parent 无法通过 `owns_active_scope` 重建原子树，按身份清理，保留其他合法分支。
   - 每次实际退休及相关引用释放完毕，都在**同一次交接**重新开始一轮。显式单项或子树退休的外层命令也须在释放后执行此检查。释放订阅或任务能同步触发绑定对象的 `NOTIFICATION_PREDELETE`；即使 owner 拒绝重入，该对象仍可直接 `cancel()` 已检查过的业务 Scope。只有实例健康且完整一轮未发现撤销项，才能结束正常交接。设门禁开始时登记了 N 个 encounter，每个有进展的轮次至少移除一个，因此最多 N 个退休轮次加一次完整检查。若退休遭拒，保留待清理记录和失败诊断，不计作进展或成功，不在同一门禁内空转；遇到整实例故障按第 3 步收尾。
3. 正常退出或整实例故障时，owner 先完成最后回执交付，在安全边界调用并确认 `Runtime.close()`，再释放业务资源、解绑 driver，最后对尚存的 Simulation 调用 `dispose()`。已裸 dispose 时，Runtime 仅清理残存登记和仍开放的资源，随后 owner 完成剩余本地退出，不再写已关闭的容器。生命周期通知在逻辑退休之后。释放订阅/任务引用引起的同步回调也受 owner 门禁约束。

此方案在 combat module 增加一个布尔读取，既有 0.x 调用签名及正常退休路径继续使用。公开 child 或私有表会将取消权交给消费方；仅让 Runtime 自动扫除失效项也无法处理 Petbound 的业务队列。无需新增 kernel 监听、战斗依赖、长驻轮询或第二份 Scope 树。

#### MK-AC06 / PB-V06 实施验收

每行独立建立 fixture。MKit 使用真实 attach 的 R 与 Context，白盒访问仅限测试注入 raw 故障；通过公开查询、运行结果、队列与订阅计数断言。Petbound 使用真实 run/encounter/driver 交接。除释放回调向量另行指定外，A 为受影响者，B 在同实例被撤销子树外，C 为独立 Simulation。计数均比较所属项或剩余合法基线。

| 归属与边界 | 输入与检查点 | 必须观察到的结果 |
| --- | --- | --- |
| MK-AC06 查询 | 创建空 A 与有 Actor 的 B；对同一对象在 idle、暂停、健康发布/推进/完成回调内重复读。分别传 null、新构造对象、C 的合法 Context。分组撤销 A 的 child、替换同名流、退休 A、关闭 R 或核心容器。 | 活的本地对象为 true，非法或失效对象为 false；C 的 Context 在自己的 Runtime 仍为 true。查询前后比较 HP、ID、RNG、激活/待处理数、订阅及事实，不产生副作用。写门禁保持原有拒绝。 |
| MK-AC06 / PB-V06 正常局部退休 | 暂停且不再推进。分别结束单 A、结束包含多个 Context 的活动 parent。每个分支保留待执行任务、受控订阅、旧命中，另有 runtime-scoped Actor。 | 返回前所属 pending=0、订阅数降至合法余量，旧 Context 查询 false、旧 activation 无法签发、旧命中提交 REJECTED、旧监听不再交付、context-scoped Actor 的 Runtime 读为空。runtime-scoped Actor 可携原 ID/HP 换绑；owner 仅在 Runtime 退休完成后取消自己的业务 Scope。时钟不动。 |
| MK-AC06 / PB-V06 raw child、raw parent | 分别裸取消单个框架 child 或含多个 encounter 的业务 parent。交接前尝试旧命中与新订阅，并发出测试事件。另以暂停状态调用显式 owner 交接，以及由 policy 在提交前撤销、外层命令返回的场景验证同步清理。 | 当即查询 false，旧写入拒绝，旧 listener 不执行。交接前允许尚有登记。首个安全交接返回时达成上一行的清理结果；重复交接无重复释放/日志。另在首次交接前让旧输入到期：其业务 Callable 执行次数为 0，完成回调仍负责清理。普通业务拒绝不撤销仍活的 Context。 |
| PB-V06 原 P0 | 分有/无 Actor 两组；A 各挂一个 H 订阅、一个 90 ms 输入；只取消框架 child，业务 Scope 保持活跃。从 0 推进至 1 ms，无到期输入、无显式提示 revoked。在 advance 返回即检查，再暂停且不推进。 | 两个检查点均为 A 的 pending=0、订阅回到基线；有 Actor 时旧局部 Actor 读为空。之后恢复并越过 90 ms 无旧回调。B 仍可订阅和提交，同条件夹具 HP 100→85，首 H 为 event_1。 |
| PB-V06 释放回调撤销先前检查过的 A | 同一 run 按 A、B、S 顺序创建三个独立业务分支，各绑定局部 Actor、登记一个 H 订阅、排入 90 ms 输入。沿用 `test_v06_retirement_blocks_close_from_subscription_release` 的 ReleaseWitness：B 的订阅独占该对象，析构时记录次数并直接取消 A 的业务父 Scope。初始仅裸取消 B 的框架 child，随后 `advance(1)`。 | 首次 advance 返回、pause 或任何显式协调之前：析构执行一次，A/B 所属 pending 均为 0，Runtime 对两名旧 Actor 的读取均为空，H 订阅只余 S。S 的输入仍 pending、Actor 快照与交接前一致；经 S 提交合法命中可收到 H，推进到 90 ms 时仅 S 输入执行一次。单次从头到尾的扫描会留下 A 的订阅和 Actor，须在本用例失败。 |
| MK-AC06 / PB-V06 隔离 | 上述局部或子树退休时保留 B 的合法队列、订阅和绑定；C 采用独立 seed、可有同名 Actor ID，与同 seed 的单独对照交错执行。 | B 的输入到期恰执行一次、监听仍收到事实、Actor 可读可用；C 的 HP、ID 序列、RNG、回执/日志、生命周期与对照一致，跨 Runtime 句柄拒绝。整实例关闭只影响本实例。 |
| MK-AC06 / PB-V06 最后回执及退出 | 正常退出时在业务任务释放和 Simulation.dispose 入口取样；另在首 H 监听中 raw dispose 或令第二事实分配失败，分别由外层命令及定时命令结算，cache=0。保留旧命中、任务、订阅并尝试重入/重复提交。 | 正常路径在业务释放前已记录最后 receipts 并撤销 Actor，dispose 入口 R 已关闭。故障路径只交付真实首 H 一次，致死夹具 HP0/dead 已提交，返回 ACCEPTED_FAILED，无后续 D/死亡事实、重发、重抽或玩法结局；安全退出后登记、所属任务及旧 Actor 清空。对已关闭容器无写入，退出通知一次；释放时重入遭拒。 |

**跨仓交付顺序。** 先按基线 AGENTS.md 由独立只读 Design Reviewer 核对此修订与复现，ForgeRelay 交付设计并核实远端。随后 MKit 独立实现唯一查询、补上述模块回归，更新源码 `##`、CHANGELOG、架构生命周期说明并运行 `make docs-api`、锁定引擎的 `make check` 与 `make forest-test`。独立 Code Review、交付及远端验证通过后，Petbound 才同步该确切实现 SHA 与 lock，在现有 S06 修正 owner 交接，复跑原失败用例及 PB-V06、既有跨驱动 V07 和项目 `make check` / 适用 CI。本轮交付物仅为设计修订和复现证据；实现、锁更新与 P0 的最终关闭以各仓实际验证为准。

## 8. 实施依赖及 0.x 迁移（候选）

S02→S03/S04（S03 独立合法 HP 读数 fixture，不依赖 S04 实现；S04 独立 ActorLife/属性算法，运行内权威由 S05 组装）；S03+S04→S05（MKit CombatRuntime 唯一 attach/身份/活跃状态/guard/结算，含 kernel 一次性声明、共享 EventBus receipt 与必要只读 Scope 归属接缝及 kernel 回归，不将 combat 引入 kernel）→S06（多 context 生命周期、父 Scope 安全退休、独立运行与驱动集成验收）。S05 即具备唯一 Runtime 与最小受控 context 的正常创建/关闭，不能先交付允许重复 attach 或绕过身份权威的临时入口；S06 补全共享 Scope 退休与跨驱动/实例生命周期验证。上游设计批准合入后才开生产 PR；各切片独立测试、Review、批准合入；下游同步锁版本后真实消费。检查 Node Stats/Health、CombatService、GameEffect、TimedAttack/Ability/Status、CombatEvents、Whispering Forest、cookbook 03/04/12 和旧测试。0.x 可破坏性演进，按真实调用迁移/退役，不为假想兼容增两套引擎；旧场景规则如必要迁移为显式 policy，使用同一执行器；现有应用层消费者的随机、状态及命中行为按真实调用链核实迁移，不为实例引入默认规则；不能静默 fallback。实际 effect/状态迁移边界需后续调用链验证；重大扩范围重新审批。每次实现同步源码 ##、CHANGELOG、适用 Architecture/Compatibility/事件/cookbook，make docs-api；全部实现后按 Workflow 移除活动候选保留 PR 历史。下游只引用上游已批准契约，不阻塞无关切片。

## 9. 验收向量（全部候选、尚未执行）

Manual Acceptance Required: No（纯技术客观证据；需人工验收 AC：无）。以下独立测试 policy 仅 fixture：F1 输入 x,y，正常量 x+y，若 fixture 声明概率 p 且合格则以一次 randf()<p 选两倍结果；不合格或 p=0/1 不抽（p=1 必暴）；F2 使用同一输入但正常量 max(0,x-y)，同样由 fixture 自身声明随机规则。fixture 不随生产模块提供或定义游戏公式。失败测试独立断言 state、RNG、ID、事实次数及任务/订阅。

| ID / Story | 操作 | 独立预期 |
| --- | --- | --- |
| MK-AC01 / S02 | base100, A+20, B add .25, C factor1.2；替换 A+40，移除 B、A；另一主体；同优先级 override70/80 后 cap75；闭域 [0,1] base.9+flat .3 配 CLAMP；开域 (0,+∞) base1+flat(-1) 配 REJECT；同批另改 max100→60 | 180→210→168→120；另一主体100；override75；逆插入同序；闭域结果1；开域变更拒绝，预热 cache/dirty、来源、max100/current70/HP/dead 均不变；base1.2 在闭域即使 CLAMP 也拒绝；来源 clamp 到开放端或交集空拒绝；NaN/未知/重复 key/非法因子/中间溢出整批拒绝，输入外部修改不影响结果 |
| MK-AC02 / S03 | 同 x=10,y=5，分别绑定 F1/F2；禁用/p0/p1；另测试 x=.25,y=0，无舍入；无 policy、缺流、未知类型、NaN、非法输出与 policy 在暂存抽样后返回失败 | F1 15/30，F2 5/10，边界0抽；.25 原样返回，无最小1；策略替换不改框架；失败权威 RNG state/ID/HP/事实均不变，过期取样句柄拒绝；计算不写 HP/事件 |
| MK-AC03 / S03 | seed12345，命名流 seed777；F1 x10,y5,p=.5，固定 N=16 次；独立同引擎 RNG seed777 每次取 u | u<.5 则30否则15，N 次结果与末 state 一致；若该固定 seed 未覆盖两分支，另用预先记录固定 seed 夹具保证覆盖；禁用/0/1/非法 state 不变，其他流与应用 RNG 不变；测试拒绝后下一合法请求与未发生失败的对照相同 |
| MK-AC04 / S04 | max100/current70，伤20、疗30、疗999、max60 clamp、max120、伤999、死后疗/新伤；另 fresh max100/current60→max150，分别显式 KEEP_CURRENT/ADD_MAX_INCREASE；测试满血100/100合法疗100、缺失/非法策略、死者 max 增、极大值上限增长；max=2e16,current=1e16，分别伤/疗1与伤/疗3（各 fresh），再 ordinary 小量 current=.25 伤.125；非法 max0/NaN 与原子批次 | ADD_MAX_INCREASE：50,80,100,60,120,0；实际伤20/120，疗30/20；KEEP_CURRENT 同序为50,80,100,60,60,0、伤20/60；fresh 60/100→60/150 或110/150；满血疗100 after100 actual0，仅 heal_resolved（requested100 actual0）；非法策略原子拒绝；大数上限增长按可表示 after 差值记录，alive 不变 dead；death once；大数±1 after=1e16 actual0，伤3 after=9999999999999996 actual4、疗3 after=10000000000000004 actual4（binary64 nearest-even），.25→.125 actual.125；事件只报实际差值，actual0 无 damage_applied/health_restored 变化事实（仍有合法 hit_resolved/heal_resolved）；非法 max/属性原子拒绝，死者 max 增仍0 |
| MK-AC05 / S05 | HP100，F1 x10,y5,p0；H1 同凭据提交两次，H2/H3 同刻独立；H4 x75,y5；致死首事实观察并重入 damage/heal/replace/close；H1 再重试 | HP85,85,70,55,0；H4 actual55；前三组 hit,damage，最后 hit,damage,death，总9条；p0 全程零抽样；另以 fresh HP1000、p=.5、seed777、H1/H2/H3 三个独立凭据、同样重试及同刻操作，独立 RNG 三次抽样，每次伤15或30，HP=1000−三次实际伤害之和，末 state 与独立 RNG 相同；重复无 RNG/ID/新 receipt/事实增加；首 H4 fact 已0/dead；重入/过期/跨实例/新死目标拒绝，零伤仅 hit；另 fresh HP100/max100，合法疗100、伤15、疗100；前一治疗仅 heal_resolved（requested100 actual0），后一治疗先 heal_resolved 再 health_restored（requested100 actual15），无错误恢复事实，回执与直接日志同序 |
| MK-AC06 / S05–06 | F1 x75,y5,p0 对 current70，分别无监听/有监听/缓存0；注入第2个事实 ID 分配失败、首事实已接受后 listener raw close；两个同 sim context A/B 不同 scope，再独立 sim C；A child 退休、parent 子树含A/B退休（分别 fresh），暂停；注入 raw child/parent cancel；另执行下述同 Simulation 身份向量 | 正常3 receipt 与直接日志相等（身份、source/target、sim_time_ms、payload、顺序），HP0/dead；首事实后关闭或第2事实失败时仅1条 hit receipt，已接受 ID/值保留（cache 空亦可），ACCEPTED_FAILED、无重发/虚假结局；已知非法纯拒绝；合法子/父退休在 sim 仍活跃时同步 pending0、所属订阅释放、旧凭据/回调拒绝、外部 scope 正常；raw cancel 立即 fail closed、owner 安全交接清理；独立 C 与单独对照不变；身份向量断言 source/target 与 receipt、HP/ID/RNG/生命周期隔离 |
| MK-AC07 / S06 | HP100，F1 x10,y5,p0，0ms H1 伤15、10ms 疗10、20ms H2（x95,y5）伤100；推进30 vs10+10+10 vs7+23；暂停叠加、恢复、无观察/有观察 | 各操作后 HP85→95→0/dead，最后实际损失95，事实 hit,damage,heal_resolved,health_restored,hit,damage,death 共7条且时间0/10/20ms；直接 receipt/日志及 ID 同序；暂停不耗逻辑时间/RNG/任务；相同版本/平台等价 |

**MK-AC06 身份子向量（必验，S05–06）**：不依赖游戏 fixture owner 实现注册规则；直接以真实 MKit CombatRuntime 工厂及公开受控入口验证。fresh Simulation S 的 actor counter=0，合法 attach 唯一 R，创建 context A/B，经 R 创建两名同名/同 Definition 的 context-scoped Actor 并分别绑定（A 源/目标 actor_1/actor_2，B 源/目标 actor_3/actor_4），各目标 HP100；显式 F1 x10,y5,p0 在同一 0ms 先 A、后 B 提交合法命中，另独立 Simulation C 通过自己的 Runtime RC 从 actor_1/actor_2 开始、只打一次。各合法目标 HP85、source/target 分别为 (actor_1,actor_2)/(actor_3,actor_4)，S 的有序 H/D receipt（event 前缀连续；各组实际15，time=0）及直接日志区分主体，C 文本可同名且不混入 S 的身份/状态/事实；各自的 actor/operation/event/RNG 独立。由同一真实 R 对 A/B 已绑定 Actor 句柄尝试重复或跨 context 注册、构造同一字符串或伪造句柄、RC 的句柄注册入 R，及合法批量绑定中混入非法项（含同批重复句柄）；均纯拒绝，断言活跃集合/绑定、所有 HP、ID 计数、RNG、订阅、日志不变。新 Actor 分配失败（含 actor counter 耗尽的独立 fixture）无部分注册/身份或事实；不通过回拨活动计数制造失败。

S 内合法退休 A 及其两个实际结束生命周期的 Actor（B 仍活，Simulation 不 dispose），再次提交 A 的旧凭据/旧句柄注册拒绝；在新的 context D 创建同名新 Actor，预期 actor_5/actor_6，合法 F1 对 fresh HP100 结算后 HP85，receipt source/target 为 actor_5/actor_6，A 历史 receipt 仍为 actor_1/actor_2，B HP85/绑定及旧记录不变。另 fresh 子向量：在 R 显式创建 runtime-scoped Actor，以合法命中到 HP85；R 退休其 context 后该 Actor 仍活跃、绑定为空，由 R 的真实入口合法换绑到后续 context，不分配第二个 ID、原 HP85 不重置，旧 context 凭据拒绝；新合法命中以原 Actor ID 产生事实。若 Actor 已退休，不能走该路径。C 与单独执行对照一致；所有断言包含无监听/cache0 与有观察者的直接 receipt/log 一致性。此子向量只检验身份与绑定权威，不引入 M02 的正式空间生命周期实现。

**MK-AC06 唯一执行点与生命周期子向量（必验，S05–06）**：

- fresh S：无效配置首次 attach 拒绝且不占声明；合法 attach 成功（无 Actor/事件 ID、RNG、任务/订阅副作用）。同一 S 经另一个工厂/调用方尝试第二次 attach，及直接构造未激活对象创建 Actor/context/结算，均拒绝；原 R 保持有效，无计数、任务、订阅或 HP/状态变化；独立 C 可合法 attach。另 kernel 直接验证空 key、重复 key、disposed/故障/推进/发布时声明拒绝，合法 key 首次成功、第二次失败；不同 Simulation 的声明互不影响，不持有模块引用。非法首次 attach 后可合法成功；成功后 Runtime.close 仍不允许再 attach（不得重置 actor counter）。独立 kernel 测试不引用 combat module，combat 测试验证固定 key 真实工厂而非伪造 fixture owner。
- 在 R 的 A 结算 policy 内尝试通过 B 创建/绑定/解绑/退休 Actor、提交命中、关闭 context/Runtime；在 A 事实 observer 内重复这些请求。均由同一 R guard 纯拒绝（不允许跨 context 绕行），A/B Actor 身份、HP、ID、RNG、receipt 与无重入对照一致。对合法运行 scoped Actor 执行显式退休及旧句柄验证；context-scoped Actor 不能换绑到其他 context。单一 child/父 scope 子树退休后 runtime-scoped Actor 仅解绑，context-scoped Actor 退休；其他分支状态及订阅不变。
- 正常结束：保留一个未绑定的 runtime-scoped Actor、多个 context 与外部非 combat Scope，调用 R.close（可暂停）：全部 combat 句柄/凭据/登记失效，活跃映射/绑定/owned pending/订阅清空，外部 Scope 保持可用，sim/ids/events/random/clock 仍活、ID 高水位不回退；重复 close 幂等、第二 attach 拒绝，随后 Simulation owner dispose 关闭底层容器。另注入 observer 在首事实已接受后 raw sim.dispose，R 拒绝后续写、返回真实 accepted-failed receipt 前缀，Simulation owner 安全交接显式 R.close 时清理余下本地记录且不调用已关闭容器写入；旧句柄/回调失效、独立 C 不受影响。重复 close/释放引用后无保留的订阅或循环引用；异常清理不得以新 Runtime 恢复。该验证针对真实框架生命周期及已有失败语义，不定义游戏终局。

后续真实 module 单测及集成测试、kernel Simulation 一次性声明/既有 dispose 与 Scope 归属回归、EventBus receipt/既有 bool 回归（接受后 close、ID 耗尽、cache0、值快照与订阅一致）、scope/clock 回归、旧场景回归，执行 [Makefile](https://github.com/xiaofeiqiu/mkit/blob/52402553cc939d943ada7e9702a2dc6a204fe42b/Makefile) make check GODOT=锁定引擎、make forest-test、public 变更 make docs-api；记录 fixture、状态/随机/事实、Head、实际输出与失败注入。下游联合验收不反向阻塞上游独立 AC。

## 10. 决策与限制

负责人在本次会话确认 MK-D01–06 候选架构方向、有限 binary64 表示、游戏层公式延至数值平衡，并进一步确认实际消费方在 max 增加时增加等量当前 HP，合法零伤记录命中、合法满血治疗区分请求治疗量与实际0；设计方转述记录见 [PR #22](https://github.com/xiaofeiqiu/mkit/pull/22) 说明。本文据此提交 ADD_MAX_INCREASE 及独立 heal_resolved 候选契约，不把产品显示规则放进框架。本轮依据第 2 轮 P1 将此前未明确的身份强制点落在 MKit CombatRuntime，并提出最小 kernel-neutral 一次性声明；这是具体候选所有权契约，须随当前修订独立评审及负责人完整批准，不是对既有正式基线的生产改动。方向确认不是当前完整设计的独立 Review PASS、最终契约批准或 Merge 授权；policy 暂存 RNG、来源排序、数值表示边界、单次凭据、receipt/fault 与生命周期等细节仍须核验。此稿静态核对 G-01–04、S02–06、单一 HP/时钟、非法与重复、同刻、提交后事实/重入、部分发布、隔离、0.x 迁移及测试入口。policy 暂存 RNG/封装、唯一 CombatRuntime attach 与跨 context guard、Simulation 级 Actor 句柄与归属/重复绑定验证、receipt 及取消/失败注入与实际调用迁移未实测，必要时按 Workflow 独立非生产验证；不声称已交付 API。纯文档，无新增运行时测试；未执行 Godot、make check、forest-test、docs-api；独立评审与批准未完成。
