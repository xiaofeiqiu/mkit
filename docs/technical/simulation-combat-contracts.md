# Simulation Combat Contracts — Candidate Technical Design

> 候选，未批准、未实现。真实消费方：Petbound WS1-M01-S01，覆盖 S02–S06。依 [Technical Design Workflow](README.md) 独立评审、负责人批准并合入 main 后才可实施；本文不替代当前源码 API。

## 1. 调查范围与证据

基线 main `52402553cc939d943ada7e9702a2dc6a204fe42b`；Petbound lock `02fb1fc22e5ffd5d169fdee4c7696ceb6ea0a1d7`，Godot 4.7.dev5.official.a8643700c。[版本比较](https://github.com/xiaofeiqiu/mkit/compare/02fb1fc22e5ffd5d169fdee4c7696ceb6ea0a1d7...52402553cc939d943ada7e9702a2dc6a204fe42b)：仅 AGENTS.md 与文档差异；调查中 main 更新的 2 commits 只改 Tracker 门禁，不改变源码。依据 [AGENTS](../../AGENTS.md)、[Architecture](../architecture.md)、[Compatibility](../compatibility.md)、[消费方 M01 Plan](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7c2affad1bc304e99fe25860c876c931e5e44662/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M01_Combat_Attributes_And_Health.md)、[M00-S03](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7c2affad1bc304e99fe25860c876c931e5e44662/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M00_S03_Technical_Design.md) SIM/TIME/ID/DEF/FAIL。目标：唯一节点无关属性/伤害/生命机制、显式随机、操作消费、已提交事实和实例隔离。非目标：空间、技能/状态计时、永久事务、存档恢复、ECS、驱动托管、游戏专属规则或新时钟。

| 实际源码 | 现状及缺口 | 复用/改造 |
| --- | --- | --- |
| [StatBlock](../../addons/mkit/modules/combat/stats/stat_block.gd)、[StatDefinition](../../addons/mkit/modules/combat/stats/stat_definition.gd) | 纯对象分阶段聚合；公开字典，查询原地排序，同优先级不确定、缺定义域校验 | 保留算法，封装权威来源/校验 |
| [StatsComponent](../../addons/mkit/modules/combat/stats/stats_component.gd)、[StatModifier](../../addons/mkit/modules/combat/stats/stat_modifier.gd) | Node 持有修饰缓存和 tick；可变引用绕 dirty；highest/lowest 边删边拒绝 | 核心承接来源原子变更，组件适配；M03 负责时序 |
| [DamagePipeline](../../addons/mkit/modules/combat/damage_pipeline.gd)、[DamageRequest](../../addons/mkit/modules/combat/damage_request.gd)、[DamageResult](../../addons/mkit/modules/combat/damage_result.gd) | Resource 可变 Callable 列表、Node 请求、硬编码属性/抗性/HP/命中/格挡/最小伤害；缺流回退全局 RNG；未知类型当物理 | 一个显式计算核心；数值快照、配置与合法域；拒绝隐式默认 |
| [CombatService](../../addons/mkit/modules/combat/combat_service.gd) | 无 pipeline 时另用 Node 公式和 RNG，含状态概率 | 显式统一计算，服务仅组合/适配；状态触发非本范围 |
| [HealthComponent](../../addons/mkit/modules/combat/health/health_component.gd)、[ResourceSet](../../addons/mkit/modules/combat/resource_set.gd) | Node 持有 HP/dead；先 status、damaged 和应用事件再 die；治疗回报请求量；ResourceSet 缺严格初始化/校验 | 复用私有资源存储、权威生命变更与实际差值；先提交后发布 |
| [CombatEvents](../../addons/mkit/modules/combat/combat_events.gd)、[DealDamageEffect](../../addons/mkit/modules/combat/damage/deal_damage_effect.gd)、[HealEffect](../../addons/mkit/modules/combat/health/heal_effect.gd)、[ApplyStatModifierEffect](../../addons/mkit/modules/combat/stats/apply_stat_modifier_effect.gd) | Node/Object payload、全局服务、组件提交 | 值事实契约与现有场景消费方迁移 |
| [Simulation](../../addons/mkit/kernel/simulation/simulation.gd)、[SimulationClock](../../addons/mkit/kernel/simulation/simulation_clock.gd)、[TaskScope](../../addons/mkit/kernel/simulation/task_scope.gd)、[RandomStreams](../../addons/mkit/kernel/services/random_streams.gd)、[EventBus](../../addons/mkit/kernel/events/event_bus.gd) | 本地 clock/ids/random/events；同步事件值快照、is_publishing，close 可中止分发；裸 RNG 关闭后不可撤销 | 复用同一实例、子 Scope、命名流、事件；不把裸写能力交观察者 |

已读 [test_combat_service](../../test/unit/modules/test_combat_service.gd) TC-CMBT-01–18（旧 Node 公式、随机闪避、暴击、状态和 ResourceSet）；[test_simulation](../../test/unit/kernel/test_simulation.gd)（值快照、非法 payload 不耗 ID、ID 耗尽、1000 生命周期、发布栈关闭、无观察者一致）；[test_simulation_primitives](../../test/unit/kernel/test_simulation_primitives.gd)（命名流与关闭）；[test_simulation_clock](../../test/unit/kernel/test_simulation_clock.gd)、[combat integration](../../test/integration/test_combat_status_feedback_integration.gd) 回归入口。静态证据不等于执行测试。

## 2. 选型与模块边界（MK-D01，待批准）

A 直接在 headless 树组装组件：短期复用但仍依赖 Node/全局状态、违反所有权；B 演进现有 combat module 的无节点核心，真实 Node 用途适配同一算法和生命机制（推荐）；C 新 ECS/第二 combat engine：重复权威且过度设计，拒绝。Game → combat module → kernel，反向禁止；应用 Registry 不拥有 Simulation Actor。候选门面借用已有 Simulation、专属 child Scope、命名流，持有战斗属性/生命/身份映射（不是通用 Actor registry）。以下为待批准语义及接口形状，具体方法命名随批准稿确定；游戏目录、类型/数值、玩法规则由下游选择，不嵌入框架。

## 3. 属性公共契约（MK-D02，S02）

输入：只读属性定义（稳定非空 id、有限默认值、显式合法域，可声明无界但实际值 finite）、主体初值；必需项缺失拒绝，可省略才用定义默认，未知 id 不默认为零。权威 StatBlock 持有 copy-in 的数据；查询返回值，无可写容器/修饰引用。候选操作 query(id)、replace_source(source_id, modifiers)、remove_source(source_id)、set_base_batch；结果为 success/no-change/rejected+原因。修饰 key=(source,modifier,stat)，不同来源不互删；同源整批替换/移除，失败保持原状态与缓存。校验完整批次（空 id/未知属性、重复 key、枚举、非有限值、越界、溢出、空 clamp 交集）。保留阶段：(base+sum flat)×(1+sum percent_add)×product factors → override → clamp（定义域与各来源夹值交集）。乘数为 1.2 而非 .2；排序 (priority,source_id,modifier_id) 固定字典序，最大 key override 胜；备选为同优先级冲突拒绝，待评审，不依赖插入/Hash 顺序。有限 float；稳定排序累积；成功批次才 invalidate cache；读不修改列表。低层不计时。旧 UNIQUE/HIGHEST/LOWEST 选择语义仅真实调用方需要时显式映射；不能静默删其他来源或形成平行算术。未来状态叠层/计时的授权移除由实际消费者设计。

## 4. 伤害公共契约（MK-D03，S03）

候选节点无关请求包含局部 source/target ID、已解析类型、权威快照的有限 base/攻击读数/系数/防御读数、显式策略参数、crit eligibility/probability/multiplier；实际需要才支持 HP 项，HP 读数由生命 owner 提供，不在 StatBlock 重复当前 HP。DamagePipeline 单一执行器提供明确策略：基础+系数项，复用有理减伤 scale/(scale+defense)；线性减法若旧真实调用仍需要则作为显式策略而非 fallback。不引入 DSL/共享可变 Callable。产品选择映射、公式、最小伤害、舍入与零值政策；候选显式舍入策略包含 NONE（保留有限 float）及真实消费所需的舍入模式；无隐式最小 1 或舍入。若配置零伤不具暴击资格，在抽样前根据合法的 pre-crit 量确定资格；未知类型/缺输入/非有限值/负量/无效 scale/概率不在 [0,1] 拒绝；计算所有可达分支的有限性（含舍入）在抽样前验证。无需传统随机命中或格挡的实例请求不抽该随机；旧场景策略若必要必须显式选择且不进入实例路径。输出 computed_amount、critical、值 trace/错误；无 HP 提交、无事实；不将计算结果作为可任意重放的提交请求，实际扣血由 §5–6。

实例绑定本 Simulation 命名流，缺流即拒绝（即使本请求不抽样）；不得回退全局或暴露裸 RNG 给观察者。候选：不具资格、p=0/1 不抽样（1 必暴），0<p<1 恰一次 randf()<p；零伤的资格由消费规则明示。拒绝不改变 RNG/ID；接受后故障另行报告。测试使用同版本/平台 seed/state，不承诺跨引擎版本位级相同。

## 5. 权威生命（MK-D04，S04）

唯一 owner 显式初始化 current HP，max 只查询权威属性；可私有复用 ResourceSet（必须消除隐式初始化满值和不合法 provider），dead 派生或同一步提交；0<=HP<=max、max>0、值 finite。damage actual=min(computed,current)，heal actual=min(requested,max-current)，结果 before/after/max/actual/lethal（仅 alive→dead）。死后普通新伤害/治疗拒绝，无隐式复活；初始死者资格由配置明确。max 属性变更先计算候选 max，再按显式合法策略重整 HP（clamp current 或保比例，按真实消费需求支持），属性与 HP 一步提交，非法不部分写；死者不复活。低层不自行发布或调用状态/奖励。0值、恢复与死亡后业务语义由消费方选择。

## 6. 单次消费、状态提交及实例事实（MK-D05，S05）

同一 context 局部 actor identity 唯一；owner 发行/注册，校验精确上下文与身份，不仅比较 ID 字符串。空间、技能判断命中合法性，结算只接受受权的 occurrence。候选三种去重：按 target/time 错杀同刻合法命中；全历史全局 ID map 无界；推荐真实发生的生产者每次只签发一次 context/activation 绑定凭据（局部 IdSequence 分配 hit id，immutable source/target/参数，PENDING→COMMITTED/FAILED/RETIRED）。提交验证精确凭据、所属 owner 与 activation（不是可伪造字符串），copy-in；拒绝发行不分配 ID，重复提交不重分配、不重抽。已消费凭据携带已有结果副本，活跃 activation 仅保留尚待提交凭据；关闭/取消使旧引用无效、回收 pending slots，不维护无界全历史。有效重复返回已有结果（先于目标死亡判定）；失效凭据拒绝。真实 occurrence 不可重新签发属于生产者责任，M02/M03 需验证，独立攻击同刻分别签发。GDScript 封装、生命周期及保存恢复仍须后续验证，不保证任意复制/栈内保存。

- 准入：live context/scope/clock/owner/flow，busy 或 EventBus.is_publishing 拒绝外部重入；合法 owner 定时任务可在 clock 推进内执行（不能一概拒绝 is_advancing）。新请求检查 actor 所属、存活资格、授权凭据、数值、流、可达算术、值 payload；拒绝无 HP/属性/RNG/ID/任务/连接/成功事实副作用。延迟攻击的 source 死亡/快照政策由调用者显式声明，M03 批准后接入。
- 进入实例级 operation guard 后唯一消费、读取当时权威数值、计算、提交 HP+death+凭据结果；影响 max 的属性变更也同一 guard。每个写入口（伤害/恢复/属性/发行/关闭）均检查 guard 和发布栈。观察者只获独立值快照；不能写另一 Actor 或直接推进；M03 合法触发走其获批逻辑调度。
- 候选通用 CombatEvents 值事实：每次合法命中 `hit_resolved`（hit id、computed/actual、type、critical、before/after/max、lethal）；actual>0 接 `damage_applied`；alive→dead 接 `entity_died`；实际治疗>0 `health_restored`；max 变化 `health_changed`。关联操作 ID、稳定 source/target；EventBus 注入 sim_time_ms/event ID，不传 Node/可变结果。零伤是否发布 hit、满血治疗 no-change、名称及顺序待批准。首事实前已完整 HP/dead，门面唯一发布；返回和已提交状态一致。
- 检查每个 emit 返回及实例活性。总线现有逐事件分发可能因 ID 耗尽/意外关闭中断；不声称批事务或阻止拥有裸 Simulation 引用的任意代码。已知非法条件前置拒绝；commit 后必需发布失败锁存故障，保留真实已提交状态/已发布事实、凭据不可重用，返回 ACCEPTED_FAILED+诊断（非成功/纯拒绝）；通知唯一运行 owner 在安全边界退休，不回滚已观察事实、不重抽/补发不确定事实、不伪造玩法结局。正常路径保证全序，故障路径只保证已发布事实真实。

## 7. Context 生命周期（MK-D06，S06）

唯一 Simulation owner 在安全边界组装，要求 live sim、合法 child Scope、命名流、定义及身份；失败不部分注册。门面不新建 Simulation、绑定 driver、advance、读帧或全局服务；顺序沿既有 due_ms/order/enqueue_seq。暂停冻结定时任务；显式暂停期合法命令由 owner 准入（不推进时间）；不允许 observer 直接操作。关闭先拒绝新写、取消专属 Scope/activation、显式释放订阅与流/状态引用；不关其他 scope/整个 Simulation，后者由其 owner dispose。close 幂等，取消/故障/过期拒绝后续写；一组不影响另一组；裸 RNG 不可撤销，禁止向观察者/旧 activation 暴露。不得靠 GC 清订阅或靠 EventBus recent cache 推导权威。

## 8. 实施依赖及 0.x 迁移（候选）

S02→S03/S04（S03 独立合法 HP 读数 fixture，不依赖 S04 实现）；S03+S04→S05→S06。上游设计批准合入后才开生产 PR；各切片独立测试、Review、批准合入；下游同步锁版本后真实消费。检查 Node Stats/Health、CombatService、GameEffect、TimedAttack/Ability/Status、CombatEvents、Whispering Forest、cookbook 03/04/12 和旧测试。0.x 可破坏性演进，按真实调用迁移/退役，不为假想兼容增两套引擎；旧场景规则如必要使用同一显式核心，不能静默 fallback。实际 effect/状态迁移边界需后续调用链验证；重大扩范围重新审批。每次实现同步源码 ##、CHANGELOG、适用 Architecture/Compatibility/事件/cookbook，make docs-api；全部实现后按 Workflow 移除活动候选保留 PR 历史。下游只引用上游已批准契约，不阻塞无关切片。

## 9. 验收向量（全部候选、尚未执行）

Manual Acceptance Required: No（纯技术客观证据；需人工验收 AC：无）。下面是通用 fixture，不是任何具体游戏规则；失败测试独立断言 state、RNG、ID、事实次数及任务/订阅。

| ID / Story | 操作 | 独立预期 |
| --- | --- | --- |
| MK-AC01 / S02 | base100, A+20, B add .25, C factor1.2；替换 A+40，移除 B、A；另一主体；同优先级 override70/80 后 cap75 | 180→210→168→120；另一主体100；override75；逆插入同序；NaN/未知/重复 key/空 clamp/溢出整批拒绝，输入外部修改不影响结果 |
| MK-AC02 / S03 | fixture base10 attack40 coeff.5 defense20 scale20, nearest, crit×2；另 attack80 def60，分别 nearest 和 NONE | raw30→15，禁用/p0=15,p1=30（均0抽样）；另12.5→13（nearest），12.5（NONE）；缺流/未知/非法/溢出无抽样，计算不写 HP/事件 |
| MK-AC03 / S03 | seed12345，命名流 seed777；p=.5，N 次；独立同引擎 RNG seed777 每次取 u | u<.5 则30否则15，N 次结果与末 state 一致；补种子确保两分支，禁用/0/1/非法 state 不变，其他流与应用 RNG 不变 |
| MK-AC04 / S04 | max100/current70，伤20、疗30、疗999、max60 clamp、max120、伤999、死后疗/新伤 | 50,80,100,60,60,0；实际伤20/60，疗30/20；death once；非法 max/属性原子拒绝 |
| MK-AC05 / S05 | HP100，base5 attack10 coeff1 defense0 scale20，p0；H1 同凭据提交两次，H2/H3 同刻独立；H4 改 base70，致死首事实观察并重入 damage/heal/replace/close；有效 H1 再重试 | HP85,85,70,55,0；H4 actual55；前三组 hit,damage，最后 hit,damage,death，总9条；p0 全程零抽样；另以 fresh HP1000、p=.5、seed777、H1/H2/H3 三个独立凭据、同样重试及同刻操作，独立 RNG 三次抽样，每次伤15或30，HP=1000−三次实际伤害之和，末 state 与独立 RNG 相同；重复无 RNG/ID/事实增加；首 H4 fact 已0/dead；重入/过期/跨实例/新死目标拒绝，零伤仅 hit |
| MK-AC06 / S05–06 | 注入 event ID 耗尽、首事实后意外关闭，两实例相同局部 ID，取消其中一组 | 已知非法纯拒绝；commit 后故障为 accepted-failed、无虚假成功/重抽；真实已提交事实保留；取消组 pending0、订阅释放、旧凭据拒绝；另一组独立对照不变 |
| MK-AC07 / S06 | HP100，base5 attack10 coeff1 defense0 scale20 p0，0ms H1 伤15、10ms 疗10、20ms H2（base90）伤100；推进30 vs10+10+10 vs7+23；暂停叠加、恢复、无观察/有观察 | 各操作后 HP85→95→0/dead，最后实际损失95，事实 hit,damage,heal,hit,damage,death 共6条且时间0/10/20ms；暂停不耗逻辑时间/RNG/任务；相同版本/平台等价 |

后续真实 module 单测及集成测试、kernel 回归、旧场景回归，执行 [Makefile](../../Makefile) make check GODOT=锁定引擎、make forest-test、public 变更 make docs-api；记录 fixture、状态/随机/事实、Head、实际输出与失败注入。下游联合验收不反向阻塞上游独立 AC。

## 10. 决策与限制

MK-D01–06 均待负责人批准；特别是通用策略范围、来源排序/原子属性、显式 RNG、生命 owner、单次凭据及发布故障、context 授权生命周期。此稿静态核对 G-01–04、S02–06、单一 HP/时钟、非法与重复、同刻、提交后事实/重入、部分发布、隔离、0.x 迁移及测试入口。封装/取消/失败注入与实际调用迁移未实测，必要时按 Workflow 独立非生产验证；不声称已交付 API。纯文档，无新增运行时测试；未执行 Godot、make check、forest-test、docs-api；独立评审与批准未完成。
