# 投射物步进与成员资格查询开销

WS1-M03-S06 的 MKit 独立技术设计候选。目标是降低 `CombatWorld` 每格计算剩余射程和筛选有效成员的开销，保持全部公开值逐位一致。对应下游 M03-AC05 的负载部分。设计与后续独立实现均为 Review + Verification，**Manual Acceptance Required: No**。

## 1. 依据与范围

- MKit 基线 `69302ee52a9e5e6cd644f7c1b3e5658c9f982e8c`，沿用 [Architecture](../architecture.md)、[Compatibility](../compatibility.md)、[投射物契约与验收向量](spatial-projectiles.md) 及已交付的 [M02-S09 优化](https://github.com/xiaofeiqiu/mkit/commit/421ca1ee87e1c3214507cc976f54cc2b93942962)。当前公开契约以源码 `##` 为准。
- 实际消费方为 Petbound [WS1-M03-S06](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7476ab70fdcf1a00e6b2bede70ef0fe0d43daf81/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M03_Ability_And_Status_Runtime.md) 和 [S01 §10](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7476ab70fdcf1a00e6b2bede70ef0fe0d43daf81/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M03_S01_Technical_Design.md)。诊断版本 `7476ab70fdcf1a00e6b2bede70ef0fe0d43daf81` 的 `petbound/mkit.lock` 锁定 `80772330f862ce8039ce446200b682496c93d0f9`，其 `addons/mkit/modules/combat` 和本基线的 Git 子树均为 `182fb672a84e176326145f51231ad22f4da0f124`。
- [PetboundCombatRun](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/7476ab70fdcf1a00e6b2bede70ef0fe0d43daf81/petbound/game/gameplay/combat/petbound_combat_run.gd) 在 `_dispatch_spatial` 中提交一次运动，随即循环排空投射物，每一命中都可同步结算，再执行到期技能、敌人决策和后续输入。`_log_ended_projectiles` 每格读取存活句柄，把计算延后到 `Flight.read()` 仍需支付成本，还会使读取成本不稳定。

PM 根据上述触发条件启动了此切片。下游同种子、32 敌人、16 在途、装备技能并有观察者的初测平均 16.93 ms/格，p95 为 70.912 ms。另一次分项采样平均 17.127 ms，其中排空 9.047 ms，运动提交前段 2.979 ms。1000 格内 68 次射程结束约占 4.392 ms/格，85 次目标结束约占 0.388 ms/格。纯值重放 68 次射程结束中即将被覆写的余量计算共耗 3,819,980 μs。15,847 次常态余量计算约占 4.108 ms/格，其中余量不足 1 的 575 次约占 1.625 ms/格。数据来自 PM 的不同诊断切面，不相加推算达标。这组尚未加入完整状态负载。

只改 combat 模块内部。沿用 `Game → Modules → Kernel`、原世界和时钟、原始速度分量、`ActorLife` 与原有读写窗口。无新 API、服务、时间源、随机消耗、存档、选项或下游特例。保持所有合法输入及拒绝顺序，包括有限极值、非整格发射、停顿、撤销和关闭。下游决策、技能、日志与最终联合预算留在下游。跨格缓存候选或生命会在结算、解绑和重开时失效。本切片也不另建空间索引，不改碰撞算法。

## 2. 选定的三处改动

源码位置均相对 `addons/mkit/modules/combat/simulation/`。按现有调用栈执行，不插入回调。

### 2.1 只去掉射程结束时一定会被覆写的值

`combat_world.gd` 的 `_finish` 在 `_progress` 返回后，对最终 `reason == "range"` 无条件写入 `remaining_range = 0.0`，两步之间没有可见读取。将**已选中的结束原因**传递给内部推进逻辑。仅在这一分支跳过求运动毫秒的仿射变换、平方、乘精确速率平方及 `Root.remaining`，保留唯一的正零写入。数学上 `projectile_segment.gd` 的 `cutoff` 正根也满足累计路程等于射程。消去这次写入无需借助浮点相等判断。

仍按原顺序更新最后时刻和寿命、以精确根求 `path.position(u)`、投影 `u`、封存结束值、移出在途表并返回独立副本。候选中出现 range、显示比例相等或射程接近零都不足以进入此分支。固体、目标、寿命、排空中的 `source_invalid` 即便恰在同一根上也走原来的精确推进。等待期仍无位移。无 `u` 的显式取消、场外失效和关闭沿用上次已提交位置及余量。

### 2.2 对仍在飞行的整格余量证明舍入结果

仅处理 `moving && u == null` 的正常段尾推进。记 `R` 为原始射程，`T = elapsed + period` 为累计运动毫秒，`D = (vx² + vy²) / 10⁶` 为 `InFlight.speed2` 中已有的精确有理数。结果必须是对实数 `R − T√D` 一次 binary64 最近偶数舍入。位置仍由原 `_end_position` 和其精确回退产生。不得使用声明速度替代实际编码分量，不累减上格显示值，不用余量决定接触。

仅改进 `Root.remaining` 的初猜（例如有理化差值）仍需为每弹每格构造大整数并验证中点。改为每弹一次校验速率误差，随后用标量运算夹住真实余量。以下整数界为内部适用范围，界外继续使用原算法。

**速率校验。** 在 `projectile_number.gd` 复用 `Q` 和 `Root`。首次需要整格余量时至多尝试一次，`InFlight` 仅保留结果或不可用标记，随弹释放。令 `h` 为已有的 `approximate_speed`，要求 `R,h` 有限且都在闭区间 [2⁻⁶⁴, 2⁶⁴]。

1. 在 Q 中先求 `D − h²`，再用有理根的 `estimate()` 除以 `2h` 得到 binary64 修正项 `c`。要求有限且 `|c| ≤ h·2⁻⁴⁸`。若 `|c| < h·2⁻⁹⁶`，先置零。估计精度不作为正确性前提。
2. 用 **Q 精确运算**构造 `L = h + c − h·2⁻⁹⁰` 和 `U = h + c + h·2⁻⁹⁰`。各浮点项单独按编码转 Q，禁止先在 binary64 中合并。只有 `0 < L` 且 `L² ≤ D ≤ U²` 时才可复用。因此 `|√D − (h+c)| ≤ h·2⁻⁹⁰`。
3. 清除正数 `h` 的 binary64 尾数低 27 位得到 `H`，令 `J = h − H`。两者分别至多 26、27 个有效位，差可精确表示，`H + J = h`。保存这两个数及 `c`，不持有世界、成员或回调。

**逐格判定。** 限 `1 ≤ T < 2²⁶`，先按整数检查。以下 `fl` 为锁定引擎的标量 binary64 最近偶数舍入，逐式存入 float，不能重排、融合、转 Vector2 或使用近似相等。复用 `CombatWorld._sum_residual(a,b,z)` 取得按绝对值排序的 FastTwoSum 残差，前提为 `z = fl(a+b)`。

| 步骤 | 运算与含义 |
| --- | --- |
| 精确乘积 | `A = H·T`、`B = J·T` 各至多 53 个有效位。令 `p = fl(A+B)`、`e = residual(A,B,p)`，则 `p + e = h·T`。 |
| 精确差 | `q = fl(R−p)`、`s = residual(R,−p,q)`，则 `q + s = R − p`。 |
| 低位与保护量 | `b = fl(fl(s−e) − fl(c·T))`，`M = max(R,p)`，`g = M·2⁻⁸⁰`。 |
| 舍入 | 分别算 `fl(q + fl(b−g))` 与 `fl(q + fl(b+g))`。仅当两端均有限、严格为正且完全相等时直接采用该值。 |

**为什么不会错舍入。** 上述域内乘积小于 2⁹⁰，各标量与中间残差都远离溢出。非零 `c` 至少 2⁻¹⁶⁰，所有非零和差及乘积均可用不细于 2⁻²¹² 的二进制单位表示，避开下溢。FastTwoSum 两个等式成立。令 `ε = 2⁻⁵³`，则 `hT < 2M`，`|e| ≤ 2εM`、`|s| ≤ εM`、`|cT| ≤ 2⁻⁴⁷M`。计算 `b` 的三个舍入及任一内端点 `fl(b±g)` 的舍入，每个绝对误差都小于 2⁻⁹⁸M（各未舍入量绝对值小于 2⁻⁴⁵M）。速率校验带来的距离误差小于 2⁻⁸⁹M。总误差小于 2⁻⁸⁸M，严格小于 `g`。所以两次最外层加法在舍入前严格夹住真值。最近偶数舍入单调，两端同值即为精确答案。真值在舍入中点时两端会分离。

**回退。** 缺少上述数值前提、速率校验失败、时长越界、端点不同或非正等任何不确定情形，都按原 `_progress` 由精确 `D·T²` 调用 `Root.remaining`，保留原初猜、精确中点、最近偶数与全域搜索。速率不可用只禁用此弹的快捷计算，单格判定不通过仅回退该格。不能因此拒绝发射、丢弹、改事件或返回近似值。不得把这套判定用于任意段内根。

### 2.3 在已校验的世界内查询成员资格

`Record._eligible` 通过 `CombatContext.read_actor` 取得 `dead`，因此每次都复制 `StatBlock.effective_snapshot()`，查询最大 HP 并重复检查 context。`CombatRuntime.read_actor` 的 `dead` 唯一来自 `ActorLife.is_dead()`。在 `combat_runtime.gd` 内增加私有布尔查询，对**已经确认存活的确切 context** 使用原 `_bound(context, actor)` 且读取同一 ActorRecord 的 `not life.is_dead()`。不向世界返回 ActorRecord、HP 或属性。保留公开快照、登记和伤害策略所需的完整读取。

世界仍从本 Record 的 `entries` 按原 Member 取 Entry，要求存在且成员 scope 未关闭。在下列一次同步调用内才可共用世界活性检查。活性包含原 runtime、context、scope 和命名随机流身份等现有检查。

| 入口 | 必须保留的前提 |
| --- | --- |
| `eligible`、`_query_targets` | 每次公开调用先验证本世界 `_live()`，随后查真实绑定及当下生命。 |
| `judge_attack` | `_admits_owner(true)` 成功，包含外部谓词返回后的活性复查。 |
| `commit_motion` → `_prepare_motion` → `_prepare_flights` | 入口 `_writable()` 已核实世界，写锁内不调用外部代码。运动行可直接按本 Record 检查，保留重复行拒绝、整批回滚、段初登记限制及各候选的源排除与阵营过滤。 |
| `next_projectile_contact` | 每次调用重新验证写入窗口。仍跳过已撤销的弹，对目标调用原 `eligible` 重新读生命与绑定。不得把准备时的资格带过结算。 |

不改变 `_prepare_flights` 的保守包围判断、精确分段、`_earlier_event` 排序或扫描游标。仍由 Runtime 在死亡结算后撤销来源，按原先顺序交付失效队列。任何回调、发布、owner 交接、重试或下次公开调用之后重新校验。无跨调用的生命、绑定或活性缓存。由此保留旧查询失败即不合格的行为，避免属性复制与重复的活性遍历。

## 3. 实现验收

以下各项均为 **Manual Acceptance Required: No**。在 `test/unit/modules/test_combat_runtime.gd`、`test_combat_projectile_load.gd` 复用现有真实 Simulation、Context、World 和 GUT 入口。记录基线与候选 SHA、引擎版本、平台、命令、断言及原始计时。位模式是 16 位十六进制 binary64 编码。禁止用容差代替位比较。

### COST-01 结束值与顺序

以 [S06-04/05](spatial-projectiles.md) 的 t0 发射、10 ms 格点、速度 1000、沿 +X、无障碍为基础。补充或加强逐项断言。

- 空名单、射程 3、寿命 100，t10 在 (3,0) 结束，`u = 0.3`、原因 range，余量正零，余寿 90。寿命改 3，原因仍为 range、余寿 0。改为射程 30、寿命 3，原因 lifetime、余量 27。核对一次终止、重复 done、封存后读取副本不受外改影响。
- 复跑 `test_s06_swept_contacts` 和 `test_s06_ordered_settlement`。同弹端点命中仍先于 range，等时固体先于目标。跨弹平局仍先交付较小序号的非固体结束。第一弹于 x=4.75 杀死另一枚弹的来源，第二弹原点同为 (0,0)、射程 30，在同一游标收到一次 source_invalid，位置 (4.75,0)、余量 25.25。无效旧目标跳过后仍能选中后方新首选。

### COST-02 常态舍入与回退

每行独立开世界，地图 [−40,40]²，无障碍，空名单，t0 从 (0,1) 沿 +X 发射，寿命长于测量时长。除多格测试外令周期与首延迟均为 T。检查公开 `Flight.read()`。另直接测试内部数值函数的成功或不确定返回，防止全程只走回退却通过。不得为测试增加公开开关。

| 输入 | 独立预期 |
| --- | --- |
| 速度 12，R=30，周期 10，T=10 至 2490 | 每格均可直接判定，真值为 `(30000 − 12T)/1000`。T=2490 得 `3fbeb851eb851eb8`。t2500 以 range 结束，余量正零。 |
| 上例方向改 (3,4) | 按发射公式编码的 vx、vy 分别是 `401ccccccccccccc`、`4023333333333334`。T=2490 可直接判定为 `3fbeb851eb851e39`。若替换为名义速度 12，结果会错。 |
| T=125，R=2，速度分别取 `401fffffffffffff`、`401ffffffffffffd` | 真值分别为 1+2⁻⁵³ 和 1+3·2⁻⁵³，均在中点。须回退，最近偶数分别为 `3ff0000000000000`、`3ff0000000000002`。 |
| T=10，速度 300，R 取 `4008000000000001` | 尚未结束，余量 2⁻⁵¹ 即 `3cc0000000000000`，区间无法认证，回退。下一格才以 range 结束。 |
| 速度 1000·2⁻²⁶，R=2，T 分别为 2²⁶−1 与 2²⁶ | 前者可直接得到 1+2⁻²⁶，后者超出整数界回退得 1。 |
| T=125，速度 2⁻⁸⁰，R=1 | 速率超出适用域仍接受，精确余量 1−2⁻⁸³ 舍入为 1。 |

在内部数值测试中以 `D=1`、故意偏大的 `h=1+2⁻²⁰` 验证拒绝不可靠估计，另检验零与非有限速率估计。单测平方夹逼步骤时直接给出精确 `D=1+2⁻⁷⁰`、`h=1` 和错误修正 `c=0`，此时 `U² < D`，必须拒绝。对角向量的独立校核可将期望编码相邻的两个中点分别记为 l、r，将 vx、vy 按编码解为有理数，直接验证 `(30−r)² < (vx²+vy²)·(2490/1000)² < (30−l)²`。不得从待测余量反推预期。

### COST-03 资格与完整回归

- 对照 `test_s02_v3_death_removal_and_binding_revocation`、`test_s04_05_target_reads_use_current_life_and_exact_world_membership`、`test_s05_06_owner_probe_and_cancellation`、`test_s06_late_registration`。死亡提交后的首个发布回调即见 dead 且资格为假。解绑再绑同一 Actor 仍拒绝旧 Member，段中重登记不能沿用旧轨迹。补测丢失原随机流或取消父 scope 后，即使仍持有句柄，`eligible` 为假、目标查询失败且无新命中。保留运动拒绝后同格重试、等待、暂停、结算失败前缀、未排空退休、兄弟世界及关闭后终态测试。
- 保持 `test/oracles/projectile_equivalence.json` 和 `ee34764b2a55fd7f46ecbcc3a45d645b6444db2f` 来源不变，清除环境变量 `MKIT_PROJECTILE_ORACLE_OUT`。运行 `test_s06_discrete_facts_match_unoptimized_oracle`，160 个种子各两种切分，每个 SHA-256 都须与固定预期相同，覆盖每次接触、目标身份、逐格全部 Flight 读取值与五类几何结束原因。复跑 `test_s06_driver_tape` 手动、1×、0.25× 三种驱动和不同切分，逐条比较事实与 HP。
- 使用 Godot `4.7.dev5.official.a8643700c` 运行 `make check GODOT="$GODOT"` 和 `make forest-test GODOT="$GODOT"`。出现精度、时序、状态、隔离或清理差异均阻塞，不准刷新预期或减载换取通过。

### COST-04 相同工作量下验证耗时

同机、同一锁定引擎、隔离无界面进程，基线与候选交替各跑三次。在同一份测试夹具中对 **整次** `sim.clock.advance(10)` 计微秒，包含运动、排空和补弹。可在两个独立副本上复用候选的纯测试计时增量，对基线不得移入生产改动。每次先预热 20 格，不把启动、摘要输出和预热计入样本。分别保留结束计数、均值、p50/p95/p99、最大值及原始样本，比较三次均值的中位数。

1. 沿用 `test_s06_projectile_load_reference` 的 seed 2026 和四种（弹数，目标数）组合 (16,32)、(16,0)、(1,32)、(0,32)。设 `MKIT_PROJECTILE_LOAD_SAMPLES=1000`。原 `_measure` 只列分位数和最大值，实施时补充均值与样本证据。保持现有测试默认规模，长测单独执行。
2. 用同一循环增加一个短射程对照，1 弹、0 目标、无障碍、t0 从原点沿 +X 速度 1000、射程 3、寿命 100，逐格结束并补足。预热后测 100 格，应有 100 次 range，均在 x=3、余量正零。
3. 各组基线和候选的推进格数、发射数、结束分类及最终在途数相同。主负载 (16,32)、无目标 (16,0) 和短射程对照三组均应比基线快。其余两组用于分辨运动与筛选开销，报告差异。若结果无法复现或存在明显回退，核查实际分支、计时和输入后再交审。计时作为同机交付证据，不将设备相关的毫秒门槛写入常规 CI。

## 4. 门禁与交接

本次仅交付本文、[索引](README.md)和[文档导航](../index.html)中的对应条目。设计验收 **COST-D** 由独立 Reviewer 在确切基线逐项对照现有调用栈、舍入推导、反例和 COST-01 至 04 的可执行性，核对文档范围、导航、链接与空白。包含 HTML 导航变更，交付须按完整 CI 验证。静态检查不证明引擎上的数值路径、实际加速或下游达标。

按仓库 ForgeRelay 规则，普通设计独立 PASS 并正式交付后，才单独实现和评审。0.x 公开接口与行为不变，无数据迁移。实现完成后按[技术设计工作流](README.md)移除本临时设计及 README、HTML 导航中的对应条目，保留既有契约与真实测试。若必须改变公开语义，停止该部分并另行设计。

MKit 实现正式交付及适用远端检查成功后，Petbound 才同步精确提交与 lock，复验原等价性和完整 S01 §10 负载（含 32 个周期实例、8 个属性修饰及有观察和无订阅对照）。有观察组平均每格 ≤10 ms 的实时检查、增量参考目标、内存和联合验收由 Petbound 负责。若仍不足，报告剩余热点，由 PM 按实测安排后续工作。上游改进不单独完成下游 Story。
