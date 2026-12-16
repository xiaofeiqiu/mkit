# CombatContext 属性批次的只读准入

**候选技术设计 · WS1-M03-S05 上游依赖 · Manual Acceptance Required: No**

## 1. 需要决定什么

在当前写入窗口，若调用方提交一名 Actor 的完整属性批次，框架会以什么原因拒绝，还是会允许操作？组合层有时必须先作此判断，且无论结果如何都不能提交。建议在 CombatContext 增加两个同步查询，与相应写入共用准入流程，在第一次不可逆操作之前返回。查询不授予未来的写入权。

MKit 基线为 `a941151cdf1f49c2d3b9e257cc94c88ad127d736`。Petbound [锁定版本](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/85aa9060a963b94625aebb952d9ed15c438c95f3/petbound/mkit.lock)相同。其基线 `85aa906`、S05 本地候选 `a91e79836b7fddb5478b5051a98a286f9abdac6e` 与上游的 `modules/combat` 子树均为 `44267fba2679118fad50a8607224a47951904d02`。已有[闭区间写入设计](https://github.com/xiaofeiqiu/mkit/blob/1c32e20592d3ccd6c5f39dfa337a429a0dae38a2/docs/technical/stat-candidate-check.md)已随 `27054c9` 实现并归档。当前依据为[属性权威](../architecture.md)、[属性与生命](../cookbook/03_health_and_stats.md)、源码 `##` 和[模拟战斗契约](simulation-combat-contracts.md)。

真实需求来自 Petbound [WS1-M03-S01 §5.5–6、§7、V04](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/85aa9060a963b94625aebb952d9ed15c438c95f3/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M03_S01_Technical_Design.md) 与 S05 首轮评审 F2。候选 `PetboundStatusRuntime.apply` 在台账接受后先调用 `consume_effect`，再构建整源撤换批次。余额为零时，这个顺序能把本应普通拒绝的属性批次误判为合法效果超额。先调用正式写入又可能提前改变属性、HP 和事件流。

- `CombatContext.read_actor` 只读已提交结果。例如 x 要求严格大于零，基础 2 与基础 1 叠加来源 ×2 的当前值同为 2。另加一个来源 −1 后，前者得 1，后者得 0 并拒绝。重建一份 StatBlock 会丢失私有来源。`StatBlock.validate_batch` 也不掌握 Runtime 绑定、可写性、临时区间或操作号。
- 试写后回滚无法收回已交付事实。借出候选、预留操作号或发放提交令牌需要额外生命周期和失效处理。外部谓词会在校验中执行用户代码。两种只读入口直接复用已验证的计算与判断，代价是调用方若随后写入，写入仍须独立完成一次校验。

## 2. 公开契约

| 新增的 CombatContext 方法 | 对应的正式命令 |
| --- | --- |
| `validate_stats(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary) -> Dictionary` | `apply_stats`，无区间条件 |
| `validate_stats_in_ranges(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary, stat_id: Variant, ranges: Variant) -> Dictionary` | `apply_stats_in_ranges`，一次限定一个属性 |

沿用相应命令的参数类型。基础变更按已声明属性给出，来源字典按来源 ID 提供完整修饰数组，空数组删除，未列出的来源保留。每次只检查一个精确绑定的 Actor。死亡本身不拒绝属性操作，禁止借上限改变复活。调用者串行执行，在返回前保持输入稳定。只借用本次输入，原始数据及查询结果归调用者。每次返回独立字典和空数组，字段仅如下表。

| 查询结果 | 在相同状态和输入下执行对应命令 |
| --- | --- |
| `{status: "REJECTED", reason: <非空 String>, receipts: []}` | 在下述共同支持域内，拒绝原因及先后顺序一致 |
| `{status: "NO_CHANGE", receipts: []}` | 允许操作，基础和来源均无变化，无需操作号 |
| `{status: "ADMISSIBLE", receipts: []}` | 允许有变化的批次，操作号尚有余额。实际提交后可能为 `COMMITTED` 或 `ACCEPTED_FAILED` |

**脚本边界。** 两项查询和区间写入都只接受原版 StatDefinition 和 StatModifier，覆盖全部已存定义、全部已存修饰及本次输入修饰。旧普通写入保留子类行为。因此普通查询的 `unsupported_stat_script` 表示超出可无回调判断的范围，不能据此声称旧 `apply_stats` 会拒绝。任意子类可在 `copy`、`to_save_data`、`contains` 或 `resolve_effective` 中改写外部状态，禁止执行它们来预测结果，也不能强制按基类解释。普通查询和普通命令在原版数据域逐项一致，区间查询和区间命令连同脚本拒绝也一致。

**时间边界。** 结果仅描述本次同步调用。此后任何输入、来源、身份、时钟阶段或计数变化都可能改变结论。无预约、候选值、变更表、生命数据、操作号或回放能力。即使 event ID 已耗尽也不预判发布失败。发布故障发生于提交之后，只有正式写入可以报告。

## 3. 共用的准入与分流

在 `modules/combat/simulation/combat_context.gd` 及 `combat_runtime.gd` 复用现有 `_apply_stats` / `_commit_stats` 路径。内部明确区分查询与写入、无条件与有条件。四种调用按以下顺序返回首个失败。命令每次最多准备一次候选，通过后直接提交同一份数据，不能先调用公开查询再由命令重算。

1. 门面无 Runtime 返回 `inactive_context`。Runtime 依次检查 `_writable()`、`_live_context(context)`、`_bound(context, actor)`，任一失败返回 `invalid_actor`。须为本实例登记的原句柄、原命名流和活跃作用域。暂停本身及普通定时任务执行不封锁属性操作。发布栈、推进完成回调、同一 Runtime 任意 Context 的结算、故障或关闭的核心容器均不可写。门禁通过才取得 `_busy`，所有返回路径仅释放本次取得的门禁。
2. 带区间时，先查 `stat_id` 为已声明的 String，否则 `unknown_stat_id`。再以 `_range_bounds` 检查并复制所有端点。要求非空 Array，每项为恰含两个有限 float 且下界不大于上界的 Array，否则 `invalid_stat_ranges`。可无序、重叠、重复或单点。首项匹配也须验证后续每项。不可隐式转换或把非法条件降级为普通调用。
3. 两项查询和区间命令在准备前执行 `StatBlock._has_only_builtin_stat_scripts(sources)`。使用静态类型的原生 `get_script` 核对实际脚本身份，不经 Variant 动态分派。即便旧来源将删除或未受本批影响也检查。遇派生脚本返回 `unsupported_stat_script`。非数组来源、非修饰元素等普通格式错误仍由批次校验处理。旧普通命令跳过此步。
4. 只在 Runtime 私有的 StatBlock 上调用一次 `_prepare_batch(bases, sources, staged)`。保留基础与来源校验、整源复制与比较、按序重算、两处 `multiply_underflow`、覆盖、夹取、定义域及 `ActorLife._max_candidate` 的全部原始拒绝原因。批次拒绝优先，否则复核 Context 活性和精确绑定，分别以 `inactive_context`、`invalid_actor` 拒绝失效。
5. 带区间时，SUCCESS 从 `staged["values"][stat_id]` 取完整最终有效值，包含未变属性。NO_CHANGE 无暂存值，取当前 `stats.query(stat_id).value`。沿用 `_in_ranges` 对 binary64 精确做闭区间并集判断，正负零等价。无一匹配则 `effective_value_outside_ranges`。之后 NO_CHANGE 直接返回。新增来源即便有效值不变也可能为 SUCCESS，不能按 `changes` 是否为空判断。
6. 仅 SUCCESS 需要操作号。在 `kernel/services/id_sequence.gd` 把 `next_id` 的可分配条件提取为框架内部的只读判断，供查询及原分配器共用。序列开放、前缀去首尾空白后非空、该原始前缀的末次计数（缺省 0）小于 `SaveData.MAX_SAFE_INT` 才可分配。保留原 `next_id` 的关闭诊断、格式和计数语义。CombatRuntime 仅问本 Simulation 的 `"operation"` 是否可分配，不读私有计数表、不复制全表、不试领再恢复。不可分配返回 `operation_id_exhausted`，可分配时查询返回 ADMISSIBLE 并丢弃候选。Kernel 不依赖 Combat。

**查询所有出口均无外部副作用。** 禁止调用 `next_id`、`_commit_prepared`、`_deliver`、`_revoke_dead_source` 及任何写入收尾。禁止执行用户谓词、策略、信号或监听器，不等待、不调度。不得改变基础、来源、缓存、HP、死亡、身份、激活、命中记录、绑定、世界成员、在途投射物、待交付结束事实、故障状态、时钟、随机流、ID、订阅或事实。临时候选仅活在当前栈内。沿用框架固定容器和串行所有权约束，不支持篡改私有记录、替换运行脚本或并发修改。

**旧命令保持原行为。** 有变化的命令仍以实际 `next_id("operation")` 为准，分配失败原样拒绝。成功后一次提交属性与生命，按原规则发布和返回[事实与回执](../event_payloads.md)。发布失败保留已提交结果及已接受前缀，锁存故障。现有普通命令进入门内后对拒绝和 NO_CHANGE 也会执行 `_revoke_dead_source`，区间命令仅在已提交时执行。保留此区别，查询必须在两种收尾之外返回。

## 4. 兼容与实际消费边界

按 [0.x 兼容规则](../compatibility.md) 增量交付。既有调用方无需迁移。StatBlock 独立接口、Actor 创建、场景组件、StatusLedger、存档与事件格式均不变。MKit 不接收游戏预算、状态 ID、成员政策或速度阈值。下游在自己的写入窗口内决定使用哪种入口、提供哪个属性和哪些区间，并负责跨调用的状态稳定性。

S05 的 `PetboundCombatAttributes.definitions_for` 和 `PetboundStatusRuntime._modifiers` 均构造原版脚本，但只检查新批次无法排除历史子类。非移动 Actor 的 `change_attributes` 经 `validate_sources` 接受 `is StatModifier` 且运算受支持的实例。若装备修饰子类的 `copy()` 返回自身，旧普通命令可以将其保留。之后即便只提交无关的原版状态来源，普通查询也将拒绝。上游 `test_range_04_no_calls_to_derived_modifier_in_input_or_retained_by_ordinary_write` 已覆盖这种留存方式。

下游须在 S05 新增的状态施加路径中保证有余额和零余额采用相同的脚本域、成员条件及整源批次。普通路径可在两种余额下都调用普通查询，准入且有余额时才调用旧命令。区间命令已有相同的脚本限制。不能只在余额为零时新增脚本限制，或据此收窄旧的通用属性入口。没有属性批次的施加无需探测。额外求值成本由下游在代表性负载下验证。

下游单独复验 V04、V05。覆盖有无余额下的历史子类、替换旧来源、非法属性和运动域拒绝。普通拒绝保留原原因和已提交前缀，恢复台账及下一序号，不写状态事实、不扣费。零余额且下一项合法（含属性 NO_CHANGE）才在提交前锁存超额故障。已接受后的发布故障按原路径交付实际回执并退休。上游不实现或验收这些游戏规则。

## 5. 验收与交付

以下各项均为 Review + Verification，Manual Acceptance Required: No。

**ADMIT-D01 · 设计。** 对照基线源码、`test/unit/modules/test_combat_runtime.gd` 的 `test_range_01` 至 `test_range_08`、`test_stat_block.gd`、`test_actor_life.gd` 和 `test/unit/kernel/test_simulation_primitives.gd`，逐项走查下表预期、共享判断和不可逆边界。复核 §1 两个读数相同的 Actor 产生不同结果及 §4 子类反例。交付设计、索引与导航，提供链接检查、差异检查及独立设计评审记录。现有测试只证明已有写入和底层行为。

**ADMIT-01 至 08 · 后续实现。** 在上述模块和内核测试入口补齐自动化断言。除特别说明外，每例从独立 Simulation 开始。绑定 Actor 的 x 为无界属性，基础 2，生命上限属性 cap 无界、基础 100，HP 90，KEEP_CURRENT。修饰键各异。记 R 为 `[[0.0, 0.0], [1.0, 4.0]]`。适用向量分别走普通和区间入口。预期直接取下表，另在相同初态执行对应写入对照。

每个查询都连续执行两次，检查精确字段及结果独立性。复用 `_range_state`、`_state`、`_recent_facts`，补查激活与待交付记录。已关闭的容器仅核对关闭状态和剩余可读记录。逐次比较 §3 全部不变量及输入，改写返回字典与数组不能影响下一次结果或权威。可写且 ID 充足的实例用后续合法命令证明门禁释放。模块内测试可核对私有记录，禁止新增测试专用生产入口。

| AC | 操作与独立预期 |
| --- | --- |
| ADMIT-01 | 复现 §1 反例，x 下界 0 开放并 REJECT。加 −1 后分别为 ADMISSIBLE、`effective_value_outside_domain`。另设基础 8、A +4、C ×0.5，当前 6。同批改基础为 14、cap 为 50、撤 A、加 B +2、保留 C，得到 8。普通与 [8,8] 准入，[6,6] 返回 `effective_value_outside_ranges`。查询后仍为 x=6、HP=90。真实准入写入仅发一条 health_changed，监听时 x=8、HP=上限=50、actual=−40。 |
| ADMIT-02 | 同批令 x=8、cap=0，按 R 先报 `invalid_life_maximum`。改用重复键、非数组来源、数组含 null、负倍率分别先报 `duplicate_modifier_key`、`invalid_source_modifiers`、`invalid_modifier`、`negative_factor`。基础 10 配 1075 个 ×0.5，或最小正 binary64 配一个 ×0.5，均报 `multiply_underflow`，显式 ×0 仍准入。用 ADD_MAX_INCREASE 将 cap 改为 120，活体和已死者均准入。查询 HP 仍为 90、0，实际写后为 110、0。 |
| ADMIT-03 | 对 R，x 取 −0.0、1、4 时准入，1−2⁻⁵³、4+2⁻⁵⁰ 和 10×2⁻⁶⁰⁰ 越域，后三者普通查询准入。另设 x 下界 0 闭合并 CLAMP，基础 1 加 −2 按 R 准入。重排、重叠及重复区间不改变匹配。未声明属性和 StringName 先报 `unknown_stat_id`。合法属性配空集、错长度、反向、非有限、int、bool、Callable 或首项匹配而尾项非法，均报 `invalid_stat_ranges`，无调用。 |
| ADMIT-04 | 初始化 operation 计数为 `SaveData.MAX_SAFE_INT`。空批、等值基础、撤不存在来源返回 NO_CHANGE。另设 x=8 按 R，空批、只改 cap 及加 ×1 均先报 `effective_value_outside_ranges`。改为 [8,8] 后空批仍 NO_CHANGE，后两项均报 `operation_id_exhausted`。计数改用上限减一重新建局，两次查询 ×1 均准入，实际写一次取得最后一个号且 changes 为空。后续改变基础拒绝，重复原来源 NO_CHANGE。内核另测独立前缀、空白前缀、关闭诊断及正常递增。 |
| ADMIT-05 | 复用 DerivedDefinition、DerivedModifier 探针。分别使用派生定义、本批派生修饰、§4 的留存子类（含无关来源和本次删除），两项查询均报 `unsupported_stat_script`，各覆写方法及伪装的 `get_script` 调用数均为零。非法区间优先于脚本拒绝，脚本拒绝优先于未知基础键。旧普通命令仍能提交该派生修饰并执行其复制方法，区间命令仍拒绝。普通写入撤下该来源后，两项查询恢复准入。 |
| ADMIT-06 | 使用无 owner 或已退休的 Context 返回 `inactive_context`。使用同 ID 伪造或跨实例 Actor、错误 Context、解绑、已退休 Actor、取消父作用域、替换同名流、时钟故障或关闭 ID 序列，门面仍有 Runtime 时均先报 `invalid_actor`。伤害策略、health_changed、独立事件发布和完成回调中尝试跨 Context 查询均拒绝且不释放外层门禁，完整外层轨迹与未查询组一致。暂停中与合法定时任务内均可准入。 |
| ADMIT-07 | 以 `_range_world_trace` 安排在途投射物与待结算命中，插入准入、拒绝及 NO_CHANGE 查询。成员、飞行、结束事实顺序、后续命中和重试均与未查询组一致。另用 `test_s06_ordered_settlement` 的 `source_died` 场景，在致死结算后、再次调用 `next_projectile_contact` 前对死者查询，队列保留唯一一条序号 2 的 `source_invalid`，随后只交付一次。静态核查两种查询所有出口均绕过死亡撤销。 |
| ADMIT-08 | cap 降到 50，分别预置 event 计数满额、安装会关闭总线的 health_changed 监听器。两种查询仍准入，无调用、无故障、HP=90。实际写后 HP=50，均为 ACCEPTED_FAILED，原因依次为 `publication_failed`、`owner_closed`，回执分别为零条、一条。另在查询准入后修改输入使 cap=0，或解绑 Actor，正式写入须按新条件拒绝。 |

设计按[上游流程](README.md)及本仓库直交规则独立评审，完成适用批准并合入正式基线后才开始实施。实现交付共用准入、两个查询、上述测试、源码 `##`、Architecture、用法与 CHANGELOG，运行 `make docs-api`。用 Godot `4.7.dev5.official.a8643700c` 通过隔离入口执行 `make check` 与 `make forest-test`，记录实际断言、独立代码评审及远程验证。契约完整交付时移除此候选文档及两处导航，以正式实现和生成的 API 为准。下游待上游实现正式交付和适用检查通过后，同步确切提交与 lock，再验证集成。
