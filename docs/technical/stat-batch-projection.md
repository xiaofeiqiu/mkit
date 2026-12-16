# CombatContext 区间属性批次预览

**候选技术设计 · Petbound WS1-M09-S05 上游依赖 · Review + Verification · Manual Acceptance Required: No**

## 1. 决策与依据

同一笔上限减值，基础 21 减 20 恰得 1，基础 20 减 20 后由闭下界抬到 1。两个批次都能提交，提交后的上限也相同。调用方需要在提交前区分它们，同时核实其他属性与实际 HP 的变化。建议只增加一个同步查询，在现有区间准入通过后，返回批次前后的有效读数和本批上限计算是否触发下界钳制。

- MKit 基线 `1f95feb7197a865679f719c9c30ff99f5464b5fd`。沿用[属性权威与写入边界](../architecture.md)、[区间写入和只读准入](../cookbook/03_health_and_stats.md#只读检查属性批次)及源码 `##`。原[准入设计](https://github.com/xiaofeiqiu/mkit/blob/d8c2abe10b4c3e7777fc775768031126be4b39ca/docs/technical/stat-batch-admission.md)已随 `c57328d` 实现并归档。
- 真实需求见 Petbound [M09-S02 §4、§6、§7 V4](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/4ba36d53577dcc33ac879b8d9eec7a5d8d17485d/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M09_S02_Technical_Design.md)。该版 [lock](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/4ba36d53577dcc33ac879b8d9eec7a5d8d17485d/petbound/mkit.lock) 为 `22427259639252179a8cffb70cbfa1fa6a48e56d`，副本与该提交的 `modules/combat` 树均为 `af77256b284789ce78602406c02c0a6e8ae0081f`。现上游仍沿用同一属性算法和区间入口，写入门禁另含恢复后等待安装 tick 的限制。预览沿用当前门禁，无须捕获或恢复世界。
- S05 玩家按 S02 §2 注册为移动成员。[change_attributes](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/4ba36d53577dcc33ac879b8d9eec7a5d8d17485d/petbound/game/gameplay/combat/petbound_combat_run.gd#L314-L335) 对该成员用 `apply_stats_in_ranges`，必须同时验证最终移速。普通写入分支无需新增入口。筛选、确认、业务来源限制、合法时机及移速范围归下游，MKit 不识别具体属性名、代价、层数或玩法预算。

`read_actor` 只见提交值。例如上限 150 可能来自基础 150，或基础 100 加 50%。新增固定 −20 后分别为 130 和 120。外部另建属性表无法从读数还原私有来源。`validate_stats_in_ranges` 只返回准入结果，既有测试还逐字段断言其形状。试写再撤回无法收回事实、编号和 HP 变化。单独的查询可保持旧接口与写入开销边界，代价是复制两份读数，稍后的正式写入也须重新校验。

## 2. 唯一新增的公开契约

在 `CombatContext` 上提供以下签名。

```gdscript
func project_stats_in_ranges(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary,
        stat_id: Variant, ranges: Variant) -> Dictionary
```

同 `validate_stats_in_ranges`，调用者串行执行并保持输入至返回。Actor 必须精确绑定本 Context，允许死亡。基础字典按已声明 String 键给出变更，int 或 float 转为有限 float 后须在定义域内。来源字典按非空白 String 键提供该源的完整 StatModifier 数组，空数组删除，未列出者保留。每项须属于该源，按属性和修饰 ID 唯一，沿用 StatBlock 的全部操作、元数据和数值校验。一次只限制一个已声明的 String 属性。区间为非空 Array，每项为两个有限 float 组成的 Array，低端不大于高端。允许无序、重叠、重复和单点。

返回独立 Dictionary，仅含下表所列字段。所有状态都有 String `status` 和新空 Array `receipts`。不返回操作号、事件号、来源、对象句柄或提交凭据。

| status | 其余字段 | 与同一时刻同输入的区间写入对应关系 |
| --- | --- | --- |
| `REJECTED` | 仅非空 String `reason`，无部分读数 | 同一首个拒绝原因 |
| `NO_CHANGE` | `before`、`after`、`max_lower_clamped` | 基础、来源均未变，前后值一致，本批未钳制，无需操作号 |
| `ADMISSIBLE` | 同上 | 基础或来源改变且操作号可用，即使所有有效数值相等也成立。正式写入可提交，发布仍可能失败 |

- `before` 与 `after` 均按当前 `read_actor` 的成功形状返回。含同一 String `actor_id`、所有已声明属性的 String → float 字典 `stats`、float `current_hp`、float `max_hp` 和 bool `dead`。上限取绑定的 `ActorLife._max_id` 所对应的有效值，死亡等价于 HP 为零。前者为当前读数，后者为同批提交后的读数。逐属性以旧值和新值的精确数值不等判断实际变化，保留两侧原始 binary64 表示，含符号零。无需另发稀疏变化表。各容器分别归调用者所有，前后值即使相同也不能共享可写容器。
- bool `max_lower_clamped` 只描述**本批对生命上限的求值**。取覆盖操作之后、来源夹取之前的值 v，来源夹取后为 s，定义域解析后为 e。在本批重算上限且成功时，判据为 `s > v or e > s`。来源 CLAMP_MIN 和定义域下界 CLAMP 均可触发，恰好命中下界、仅向下夹取、HP 随上限收缩、其他属性的钳制均不触发。即使新旧上限相等也必须保留本次实际发生的向上夹取。未重算上限时为 false，含 NO_CHANGE 和仅改无关属性的批次。该位不追溯存量值的形成历史，不可用它推断上限已降低。

## 3. 共用准入与求值

在 `modules/combat/simulation` 沿用 `CombatContext._stat_batch → CombatRuntime._stat_batch → _resolve_stats`。内部明确区分写入、仅验证、预览。两种只读模式共用同一准入和退出路径，只在允许返回时区分是否复制读数。不能先调用公开验证再组装第二次候选。按下列顺序处理。

1. 门面失去 Runtime 返回 `inactive_context`。Runtime 的 `_writable`、`_live_context` 或 `_bound` 失败均为 `invalid_actor`。核实原登记、作用域、命名流、实例与精确绑定，拒绝等待恢复 tick、故障、关闭、忙栈、发布及推进完成窗口。暂停本身及普通定时任务执行不阻断。通过才取得实例级忙标记，所有出口只释放自己取得的标记。
2. 未声明或非 String 属性先报 `unknown_stat_id`。复用 `_range_bounds` 逐项核对并复制全部端点，非法报 `invalid_stat_ranges`。随后由 `_has_only_builtin_stat_scripts` 对所有存量定义、存量及输入修饰使用静态类型的原生脚本身份检查，含将删除、无关的来源。派生脚本报 `unsupported_stat_script`，不调用覆写。其余输入错误归原批次检查。
3. 在私有 StatBlock 上调用一次 `_prepare_batch`。沿用基础值比较、来源规范排序及 `_same_modifiers` 完整比较。变更来源的旧、新属性并集与变更基础的并集才是重算集。每个属性经 `_evaluate` 一次，按优先级、来源、修饰 ID 顺序聚合。保留加值、加算百分比、连乘、覆盖、夹取与定义域的运算次序。中间非有限及连乘累积或最终乘积两非零操作数舍到零仍在覆盖前拒绝，显式零和非零次正规值沿用现有规则。空夹取交集、开放端与 REJECT 均不改判。直接从成功的同一次夹取取得 §2 判据，只经私有暂存传给预览，禁止写入权威缓存、公开 StatBlock 返回值或持久状态。
4. 有效上限改变时复用该批已有的 `ActorLife._max_candidate`，含正有限上限、KEEP_CURRENT、ADD_MAX_INCREASE、已死不复活和有限 HP 校验。拒绝保留原批次原因。随后按原路径复核 Context 与绑定，失效依次报 `inactive_context`、`invalid_actor`。
5. 区间检查用 SUCCESS 的 `staged["values"]` 或 NO_CHANGE 的当前有效值。闭区间并集精确比较，正负零等价，不匹配报 `effective_value_outside_ranges`。通过后仅 SUCCESS 用本实例 `ids._can_allocate("operation")` 判断余额，不足报 `operation_id_exhausted`。不预检发布。
6. 只在通过后复制当前读数。SUCCESS 的后值直接复制完整暂存有效值，HP 取 `candidate.life.after`，无 life 则保留当前 HP。NO_CHANGE 无暂存值，独立复制当前读数。不要由变化表回填后值，也不要用理论增减量反推 HP。返回即丢弃私有候选。

**所有预览出口**均不调用提交、分配、发布、死亡来源撤销或任何写入收尾。不运行调用方策略、谓词、信号或监听器，不调度、不推进、不取随机数。输入、来源、基础、有效缓存、HP、故障、身份与绑定、激活与命中、空间成员、在途及待交付记录、时钟、流、计数、订阅与事实均保持原状。沿用框架串行所有权，不支持并发篡改或替换内部记录。

**稍后写入**仍独立按实际输入和当时状态准备一次，成功时直接提交该次候选。上限改变时首条 `health_changed` 前已提交全部属性与 HP，命令返回生命字段，其他属性用提交后读数核实。无上限改变时沿用 `changes` 与空回执。发布失败保留提交和已接受前缀，按原契约处理 `ACCEPTED_FAILED`。预览不锁价、不预约、不触发重试。下游须在独占窗口以原项复查，逐值核对告知并自行处理失配。

## 4. 验收向量与证据

以下 AC 均为 Review + Verification，Manual Acceptance Required: No。

**PROJ-D01 · 设计交付。** 对照基线 `combat_context.gd`、`combat_runtime.gd`、`stats/stat_block.gd`、`stats/stat_definition.gd` 和 `health/actor_life.gd`，从 §1 两个反例走到 §3 各出口。核对下表的期望、所有权和首次不可逆操作，确认无第二套求值、无正式 API 变更。现有 `test/unit/modules/test_combat_runtime.gd` 的 `test_admit_01`、`test_range_02`、`test_admit_04` 与 `test_range_07` 分别证明已有的来源差异、同值区间、编号边界与发布失败行为，尚未验证预览。交付本设计和两处导航，记录差异、链接检查、确切基线与候选的独立设计评审。

**PROJ-01 至 08 · 后续实现交付。** 在上述运行时测试及适用的 `test_stat_block.gd`、`test_actor_life.gd`、`test_combat_checkpoint.gd` 补齐自动化断言。各例独立建局，默认原版定义，绑定上限属性 cap，基础 100，闭下界 1 且 CLAMP，HP 90，KEEP_CURRENT。另一无界属性 x 初值 2，以 x 和 `[[0.0,0.0],[1.0,4.0]]` 作区间检查。不同项用唯一键。除明示外操作号充足，预期为 ADMISSIBLE 且钳制位 false。表中小数端点均传 float。

| AC | 输入与必须观察的结果 |
| --- | --- |
| PROJ-01 | 同批新增 cap 加值 −20 与 x 加值 1。HP 初值 90、60 分别得到 80、60，cap 均 100 → 80，x 均 2 → 3。另对照 §1 同为 150 的两例，结果 130、120，HP 均保持 90。再将基础 100 改为 120，KEEP_CURRENT、ADD_MAX_INCREASE 分别得 90、110，起始已死者均保持 0。 |
| PROJ-02 | 初始 cap 为 21、20，HP 10，分别加 −20。均得 cap=HP=1，钳制位依次 false、true。另以基础 1、HP 1 分别加 −2⁻⁵³ 和 −2⁻⁵⁴，前者低于 1，后者舍回 1，均有来源变化，位依次 true、false。改为上限基础 100，先加 −120 再由 OVERRIDE 设为 5，位 false。另加 CLAMP_MIN 6 得 6 且 true，换为 CLAMP_MAX 4 得 4 且 false。另设 x 下界 0 且 CLAMP，x 加 −3 得 0，位 false。 |
| PROJ-03 | cap 基础 20，HP 10，已提交来源 A 加 −19，当前上限 1。将 A 完整替换为 −20，前后上限与 HP 均为 1，位 true，实际写入消耗一号，变化表为空且无事实。提交后以等价新对象重复为 NO_CHANGE，位 false。只改 x 时也为 false。删除 A 后 cap 回到 20，HP 仍为 1。另设 cap 基础 100，A 加 20，B 加 50%，当前 180。整源替换 A 为仅给 x 加 1，cap 回到 150，x 变为 3。 |
| PROJ-04 | x=8 时空批、只改 cap 或增加 ×1 均报 `effective_value_outside_ranges`。改查 [8,8]，操作计数设为 `SaveData.MAX_SAFE_INT`，空批与删除不存在来源为 NO_CHANGE，另两项报 `operation_id_exhausted`。余一号时两次查询 ×1 均准入，实际写一次用尽。相同来源重交仍为 NO_CHANGE。 |
| PROJ-05 | x 取 1−2⁻⁵³、4+2⁻⁵⁰ 均越区间，端点恰等通过。初始 x=−0.0，以 ×1 新来源触发 `base + 0.0`，核对预览两侧位表示及正式写后 +0.0。最小正 binary64 乘 0.5、连续 1075 个 0.5 因子均先报 `multiply_underflow`，即使另有覆盖。显式 ×0 通过。另以 x 基础 1e308 ×2、x 来源下界 3 高于上界 2、x 基础 2 加 −2 恰落开放下端 0、无界 cap 改为零、重复修饰键分别报 `non_finite_intermediate`、`empty_clamp_intersection`、`effective_value_outside_domain`、`invalid_life_maximum`、`duplicate_modifier_key`，均先于最终区间检查。 |
| PROJ-06 | 复用 `test_range_04` 派生脚本探针。StringName 属性先报 `unknown_stat_id`，空集、首项匹配而尾项非法、反序、非有限或 int 端点先报 `invalid_stat_ranges`。合法条件下派生定义、输入修饰或普通写入留存的派生修饰（含待删除者）均先于非法基础报 `unsupported_stat_script`，伪装 get_script 及覆写调用数均为零。 |
| PROJ-07 | 无 Runtime 报 `inactive_context`。门面仍持有效 Runtime 时跨实例同号、解绑、父作用域取消、命名流替换、恢复后等待 tick、实例故障、策略或发布栈跨 Context 重入、推进完成窗口均先报 `invalid_actor`。合法暂停、普通定时任务内可准入。复用 `_range_world_trace` 与 `test_s06_ordered_settlement` 的 source_died 样例，在待命中及死亡撤销已排队时插入查询，后续命中、重试、飞行与结束顺序同无查询组，序号 2 的 source_invalid 仅交付一次。 |
| PROJ-08 | 预览 cap=50 后改成非法基础 0，实际写入报 `invalid_base`，另试解绑后写入报 `invalid_actor`。分别使 event 计数耗尽、监听 health_changed 时关闭总线。预览仍准入且无监听调用，实际写后 HP=50，均为 ACCEPTED_FAILED，分别为 `publication_failed` 零回执与 `owner_closed` 一条回执。 |

每个向量连续预览两次，断言完整字段、独立期望、与原区间验证的状态及原因一致。复用 `_admission_state` 并检查浮点位、暂存与忙标记，逐次核对 §3 不变量。篡改返回值的嵌套字典、数组，验证另一侧、另一次结果和权威不受影响。相同初态、输入与门禁下执行正式区间写入，比对前后 `read_actor` 的每个字段和浮点位、编号消耗、回执及首个监听时已提交的值。发布故障后用 Runtime 读取已提交状态。另保留输入或门禁改变后的反例。回归普通写入的子类支持和原两种验证的精确返回形状。无新增测试专用生产接口。

## 5. 交付边界

按[设计流程](README.md)及上游协作规则，经独立评审、适用批准并正式合入后再单独实施。按 [0.x 兼容规则](../compatibility.md) 增量交付，现有调用方无需迁移。Kernel、场景组件、生命策略、事件载荷及存档与检查点格式不变。实现时更新源码 `##`、Architecture、属性用例、CHANGELOG，运行 `make docs-api`。用 Godot `4.7.dev5.official.a8643700c` 经隔离入口执行 `make ut-modules`、`make check` 与 `make forest-test`，保留自动化断言、独立代码评审、确切提交和适用 CI 证据。完整交付时移除此设计及两处导航。下游待正式实现与检查通过后同步确切提交及 lock，另以 M09-S02 V4 验证实际来源、运动门禁、确认与业务预算。
