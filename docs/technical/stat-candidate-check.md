# CombatContext 属性批次提交前的有效值校验

**候选技术设计 · WS1-M03-S05 上游依赖 · Manual Acceptance Required: No**

## 需求与裁决

MKit 基线 `2c2a2bcbffc8048735b4846d3783f34ef3ffb62e` 与 Petbound `518a5720cc0009d38dd15466dedf146736f37dbf` 锁定的 MKit `69302ee52a9e5e6cd644f7c1b3e5658c9f982e8c` 及其下游副本的 `modules/combat` 子树均为 `182fb672a84e176326145f51231ad22f4da0f124`。下游 [WS1-M03-S01 §5.6、V04](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/518a5720cc0009d38dd15466dedf146736f37dbf/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M03_S01_Technical_Design.md) 要求在同一批次合成所有来源后，按当前成员资格检验一项有效值。按 `movable = false` 登记的成员可以接受某些可表示的正值，可移动成员可能无法消费同一个值，即使当前没有移动意图。合法零仍须保留。运动表示域及其证明归 [WS1-M02-S11/S12](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/518a5720cc0009d38dd15466dedf146736f37dbf/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M02_Spatial_And_Actor_Runtime.md)。

依照[属性权威](../architecture.md)与[模拟战斗契约 §2、3、5、6](simulation-combat-contracts.md)，运行中 Actor 的 StatBlock 和 ActorLife 由 CombatRuntime 私有持有。`CombatContext.read_actor` 只读已提交值，`apply_stats` 可能在返回前已提交 HP 并发布事实。独立 StatBlock 的 `validate_batch` 无法访问该 Actor 的来源。固定 StatDefinition 只有一个区间，且不能随成员资格切换。预览后再提交会让两次调用间的来源、输入或绑定变化影响结果。保存候选令牌需另管版本和失效，外部谓词则把用户代码带入提交前的写入门禁。

**裁决为新增一条带条件的同步命令。** 调用方声明一个属性的允许区间，框架在已有写入门禁内用同一份候选校验并提交。区间并集可以同时表达孤立值与连续区间。无需游戏复制属性算法、接触候选对象或先写后撤。只扩展 Combat Module，无 Kernel、场景、存档或状态台账改动。

## 候选公共契约

`CombatContext.apply_stats_in_ranges(actor: CombatRuntime.Actor, bases: Dictionary, sources: Dictionary, stat_id: Variant, ranges: Variant) -> Dictionary`

- 前三项沿用 `apply_stats`。一次处理一个已绑定 Actor，包含基础值变更、整源替换、空数组移除与保留的其他来源。允许给死者调整属性，仍禁止隐式复活。
- 后两项必填，用 Variant 保留原始类型。`stat_id` 须为已声明的精确 String。`ranges` 是非空 Array，每项是长度为 2 的 Array，两个元素均为有限的 Godot float，且 `lo <= hi`。不隐式转换 int、bool、字符串或 Vector2。单点、无序、重复、重叠区间均合法。先验证每一项，即使第一项已匹配，后续非法项也拒绝。无空值或空集合退回普通提交的路径。
- 最终有效值 `x` 通过当且仅当存在一项满足 `lo <= x and x <= hi`。按 binary64 精确比较，正负零等价，不使用容差、量化、夹取或重算。例 `[[0.0, 0.0], [1.0, 4.0]]` 允许零及闭区间 [1,4]，拒绝 0.5。框架无特殊零规则。
- 约束仅作用于本次调用，不保留输入引用，不注册回调或规则。属性输入仍按 [StatBlock 的完整来源语义](../cookbook/03_health_and_stats.md)复制。调用方串行执行，禁止并发改写输入。进入已提交的事实回调后，修改原输入不能影响结果。只接收框架本身的属性数据类型，具体检查见下节。既有 `apply_stats` 不附加本条件，签名与调用行为保留。

## 校验与提交顺序

复用 `addons/mkit/modules/combat/simulation/` 中 `combat_context.gd` → `combat_runtime.gd` 的 `_apply_stats`、`_commit_stats`。让两个入口共享提交流程，仅新入口要求以下区间和数据类型检查。按下列顺序返回首个失败。

1. 同普通提交。门面无 Runtime 返回 `inactive_context`。Runtime 检查 `_writable()`、`_live_context(context)`、`_bound(context, actor)`，失败返回 `invalid_actor`。覆盖伪造、已解绑、跨实例或错误 Context 的句柄、失效作用域、发布栈、完成回调及同一 Runtime 任一 Context 正在结算。暂停本身不禁止属性操作。进入同一 `_busy` 门禁，保持到本命令所有提交与发布结束，所有正常返回路径均释放本次取得的门禁。
2. 在门内检查属性名及声明，缺失或类型错误返回 `unknown_stat_id`。验证全部区间并复制数值，格式错误返回 `invalid_stat_ranges`。只检查固定两层类型和长度，不递归复制任意对象或调用其方法。
3. 防止数据对象覆盖 `contains`、`resolve_effective`、`copy` 或 `to_save_data` 执行用户代码。StatBlock 在计算前以脚本身份核对已持有的全部定义与修饰，以及本批来源数组中的 StatModifier 实例。只允许原版 StatDefinition / StatModifier 脚本，子类返回 `unsupported_stat_script`，包括经旧入口留下的子类。检查仅看实际脚本，不调用可覆写的数据方法。普通格式错误（如非数组、非修饰元素）仍由原批次校验拒绝。这项只读检查额外线性扫描定义和修饰，不做第二次属性求值。不承诺防御私有字段篡改、并发修改或引擎故障。
4. 调用一次 `stats._prepare_batch(bases, sources, staged)`。沿用 `stats/stat_block.gd` 的顺序与全部错误原因，包括来源、计算、覆盖、夹取、定义域和 `health/actor_life.gd` 的 `_max_candidate`（无效上限为 `invalid_life_maximum`）。若拒绝立即返回该原因。复核 Context 和精确绑定，失效分别返回 `inactive_context`、`invalid_actor`。
5. SUCCESS 从 `staged["values"][stat_id]` 取合成后的最终值，包含未受影响的属性。不得只查 `changes`。NO_CHANGE 没有 staged 数据，用同一门内的 `stats.query(stat_id)` 取当前有效值。两种情况均检查区间，越域返回 `effective_value_outside_ranges`。通过后 NO_CHANGE 直接返回 `{status: "NO_CHANGE", receipts: []}`。来源或基础改变但有效值相同仍属 SUCCESS。
6. 仅通过检查的 SUCCESS 分配一个 operation ID，耗尽返回 `operation_id_exhausted`。随后直接以原 staged 和原生命候选调用一次 `_commit_prepared`。从准备到提交之间无用户回调、信号、等待、外部交接或再次读取输入。调用者不能提交、修改或重放暂存数据。

**拒绝**统一返回 `{status: "REJECTED", reason: <原因>, receipts: []}`。拒绝和 NO_CHANGE 均不写基础、来源、缓存、HP、死亡、绑定或战斗记录，不耗 ID、随机数、时间或任务，不增删订阅，不发信号或事件。注意基线 `_apply_stats` 返回前还会执行 `_revoke_dead_source`。新命令只在已提交的路径保留此收尾，拒绝和 NO_CHANGE 不触碰世界、投射物或待交付结束事实。

**已提交**沿用普通操作的结果与[事实格式](../event_payloads.md)。无上限变化返回 `{status: "COMMITTED", operation_id, changes, receipts: []}`，允许空 changes。上限变化时先提交全部属性和 HP，再由 `_deliver` 发布一次 `health_changed`，返回生命 payload 字段、status、event_ids、receipts。发布失败或发布期间关闭仍为 `ACCEPTED_FAILED`（`publication_failed` 或 `owner_closed`），交付真实已接受前缀，锁存故障并由 owner 安全关闭。不得当作候选拒绝回滚或重试。

## 兼容与下游边界

- [0.x 兼容](../compatibility.md)采用新增入口。StatBlock 独立 API、Actor 创建、属性定义、命中与场景组件继续沿用原契约。现有调用者可保持原调用。采用新入口的调用者须提供原版数据对象和 float 端点。下游 `PetboundCombatAttributes.definitions_for` 已构造原版定义。
- [乘算下溢设计](https://github.com/xiaofeiqiu/mkit/blob/0d0f39e0d76eef49e9c50cef6fc16d482f4f50fb/docs/technical/stat-multiply-underflow.md)（设计提交 `0d0f39e`，并入本基线）独立负责所有入口的乘算拒绝。该能力在本基线尚未实现。其交付后 `multiply_underflow` 在第 4 步直接返回，即使允许零也不能挽救下溢。本设计只校验最终值，不能从合法零反推中间乘法。两项可独立交付，下游减速接入需两项实际实现及组合验证。
- Petbound 在 owner 写入窗口内核对当前世界、绑定和成员资格，决定是否提供 `move_speed` 区间。可移动成员用该入口覆盖基础调整、来源新增、替换、撤下与到期清理，合法零可单列。区间端点由运动表示域推导，不能按当前意图、位置或持续时间抬高速度。非移动成员继续用普通入口。登记或变为可移动时由下游核对已有有效值。MKit 不知道属性名、成员政策或阈值。
- 原子范围止于单个 Actor 的一次属性操作。下游负责台账、activation、预算、强制清理失败及故障退休。当前 `PetboundCombatRun.change_attributes` 在拒绝后仍可进入 `_record_settlement` 和 `_refresh_motion_at_boundary`。下游接入时须确保拒绝不排空既有事实、不改运动锁存或量化差。已接受的回执仍由 owner 按顺序交付。

## 验收与交付

所有 AC 均为 Review + Verification，Manual Acceptance Required: No。设计阶段对照上述源码与 `test/unit/modules/` 的 `test_stat_block.gd`、`test_actor_life.gd`、`test_combat_runtime.gd` 走查分支和数值，验证文档链接与导航。既有测试覆盖整源回滚、HP 联动及跨 Context 写入防护，新入口须在独立实现中补齐下表自动化断言。

默认使用已绑定 Actor，上限属性 `cap` 无界、初值 100，HP 90，KEEP_CURRENT，属性 `x` 无界、初值 2。各例独立，修饰使用唯一键。记 R 为 `[[0.0, 0.0], [1.0, 4.0]]`。所有普通拒绝核对精确结果和前后不变量，比较 Actor 读数、基础快照、按序来源记录、有效缓存、ID 计数、随机流、时钟、任务、订阅、事件及监听日志。私有状态可由模块内测试核查，不新增生产查询口。复用 `_state`、`_recent_facts`。对仍可写且未耗尽 ID 的实例，用合法后续操作验证门禁释放。

| AC | 操作及独立预期 |
| --- | --- |
| RANGE-01 | x 基础 8，已有 A +4、C ×0.5 得 6。同批改 x 基础为 14、cap 为 50，移除 A、新增 B +2，保留 C，得到 (14+2)×0.5 = 8。只允许 [6,6] 时越域，原 HP 90、上限 100。改为只允许 [8,8] 重试成功，来源只剩 B、C。首条且唯一的 health_changed 中读到 x=8、HP=上限=50，actual=−40。回调内修改原批次、修饰和区间，返回后再改回执，权威不变。 |
| RANGE-02 | x 基础 1，A +3、B ×0.5 得 2。按 R 单撤 A 得 0.5，越域，A 留存。同撤 A、B 得 1，成功且无事实。另以 x=8 按 R 测空批、删除不存在的来源、只改 cap、加 ×1，均越域。允许 [8,8] 后前两者 NO_CHANGE，单加 ×1 为 COMMITTED、changes 为空、分配一个 operation ID。 |
| RANGE-03 | 以 R 分别提交 0、1、4、1−2⁻⁵³、4+2⁻⁵⁰、10×2⁻⁶⁰⁰，前三项通过，后三项越域。最后一项以基础 10、600 个 ×0.5 构造，改为允许该单点可精确提交。另测 x 下界 0 且 CLAMP，基础 1 加 −2 后 R 接受 0，只允许 [1,4] 则拒绝。覆盖为 3 后来源上限 2，按 [2,2] 接受。 |
| RANGE-04 | 未声明属性、StringName 返回 unknown_stat_id。空集、空项、错长度、反向、int、bool、NaN、无穷、Callable 及首项匹配但尾项非法均返回 invalid_stat_ranges，Callable 调用数为零。重排、重叠、重复合法区间不改结果。用可记录调用的派生定义、输入修饰和旧入口留存的派生修饰，均在调用其覆写方法前返回 unsupported_stat_script。 |
| RANGE-05 | 按 R 同批改 x 为 8 并分别提交 cap=0、重复修饰键，先报 invalid_life_maximum、duplicate_modifier_key。operation 计数已到 SaveData.MAX_SAFE_INT 时，越域仍报区间错误，域内有变化则报 operation_id_exhausted。另测 ADD_MAX_INCREASE 下 cap 增至 120 时活体 HP 110、死者仍 0，越域均保持原值。 |
| RANGE-06 | 按既有身份与 guard 测试覆盖解绑、其他 Context、跨实例、已退休、失效流、完成回调、伤害策略及 health_changed 监听中跨 Context 重入。逐项按步骤 1 拒绝，外层与无重入对照一致。暂停时合法批次可提交。带在途投射物和待提交命中的世界中拒绝一次，核对成员快照、飞行与结束序列和下一次命中结果与无该调用的对照一致。 |
| RANGE-07 | 通过区间并降低 cap 至 50。分别耗尽 event ID、在 health_changed 监听中关闭总线，均为 ACCEPTED_FAILED，原因依次为 publication_failed、owner_closed，回执为零条、一条。Runtime 仍读到已提交的上限与 HP 50，后续写入拒绝。 |
| RANGE-08 | 两项上游能力均具备时，同一 R 下以基础 10 和 1075 个 ×0.5、最小正 binary64 和一个 ×0.5 分别验证 multiply_underflow。显式 ×0 仍通过。两入口对下溢的拒绝原因一致，普通入口仍允许 10×2⁻⁶⁰⁰。 |

本次只交付设计与索引。经独立 Design Review、适用批准并进入正式基线后另行实现。实现时更新源码 `##`、用法、架构说明及 `CHANGELOG.md`，运行 `make docs-api`。用 Godot `4.7.dev5.official.a8643700c` 运行 `make check` 和 `make forest-test`，提交断言与执行记录并独立评审。RANGE-08 由后交付的一项承担，不以单项通过代替组合验收。全部实现交付后按[设计流程](README.md)移除相应临时设计与索引。下游仅在上游正式交付后同步确切版本、更新锁并完成自身 V04、V05 集成验证。
