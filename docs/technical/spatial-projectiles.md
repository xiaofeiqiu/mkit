# WS1-M02-S06 投射物运动、首接触与结束事实（候选）

| 任务项 | 定义 |
| --- | --- |
| Task ID / Objective | WS1-M02-S06。让遭遇执行者发射实际存在于本世界的点弹，从连续路径取得一次终止结果。 |
| Scope / Complexity | MKit combat 模块技术契约、索引和验收依据。High，主要风险是段内排序、截短和结算中资格变化。 |
| Recommended Model / Recommended Reasoning Effort | Codex Astra / High（S01 §6）。 |
| Technical Design Required / Design Requirement Rationale | Yes。新增世界所有的在途身份、时间栅栏、连续几何与生命周期契约。 |
| Dependencies | M01 与 S01–05，以下述两仓提交为准。 |
| Acceptance Criteria / Validation Plan | 下列 S06-01–09，映射 M02-AC03/05。Manual Acceptance Required: No。 |

## 基线与消费方

MKit main `861a8d3a30cf2d6247437b01b8c7c9489dcac6db`；Petbound master `b1131075c136e5d8378489898e22d54eedac3269` 的 petbound/mkit.lock 指向该提交，两仓 addon 子树同为 `fe5bbc2b75f316c9ed7fd5bb47470349e861e07b`，Godot 4.7.dev5.official.a8643700c。依据为该 Petbound 提交中的 [S06 及 AC03/05](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/b1131075c136e5d8378489898e22d54eedac3269/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M02_Spatial_And_Actor_Runtime.md)、[S01 §3–4、§6、§8](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/b1131075c136e5d8378489898e22d54eedac3269/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M02_S01_Technical_Design.md) 和[战斗 GDD §1–3、PB-C04](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/b1131075c136e5d8378489898e22d54eedac3269/docs/v2/gdd/GDD_04_Combat.md)。手动与远征共用 Simulation。远程敌人及后续技能给出释放请求，场景 Sprite、Area2D 和动画只消费结果。Godot 物理帧不能提供无场景推进的同一世界时间轴。

- [CombatWorld](https://github.com/xiaofeiqiu/mkit/blob/861a8d3a30cf2d6247437b01b8c7c9489dcac6db/addons/mkit/modules/combat/simulation/combat_world.gd) 的 Record 持有布局、成员、Actor 数值 ordinal、scope 和唯一 order −1 周期任务。`commit_motion(rows)` 仅在该 dispatch 内成功一次，空批也消费提交机会。返回 step_ms 与按 ordinal 排列的 members，每项有 actor_id、start、position、facing、blocked、fraction；后者为约分的大端无符号 numerator/denominator 字节串。[MotionSweep](https://github.com/xiaofeiqiu/mkit/blob/861a8d3a30cf2d6247437b01b8c7c9489dcac6db/addons/mkit/modules/combat/simulation/motion_sweep.gd) 将接触中心舍入到可行位置。对段初已采样且仍有效的成员，缺行表示静止；失败返回 {}，调用者不能拿上次回执继续。
- [PetboundCombatRun](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/b1131075c136e5d8378489898e22d54eedac3269/petbound/game/gameplay/combat/petbound_combat_run.gd) 的 _dispatch_spatial 先设置受信 encounter，提交已锁存的运动，保存回执与 last_step_ms，然后执行 step，再锁存下一段。新增在途阶段安排在成功提交之后、step 中的到期攻击之前。S04 复用成员资格和显式阵营过滤；S05 judge_attack 只读当前提交形状，不能以段末查询替代扫掠。resolve_spatial_attack 也会重新判形，不能用来消费飞行中已发生的接触。
- [CombatContext](https://github.com/xiaofeiqiu/mkit/blob/861a8d3a30cf2d6247437b01b8c7c9489dcac6db/addons/mkit/modules/combat/simulation/combat_context.gd) 提供 begin_activation、issue_hit、submit、end_activation；[CombatRuntime](https://github.com/xiaofeiqiu/mkit/blob/861a8d3a30cf2d6247437b01b8c7c9489dcac6db/addons/mkit/modules/combat/simulation/combat_runtime.gd) 管理绑定、死亡、直接回执与去重。复核入口为[框架单测](https://github.com/xiaofeiqiu/mkit/blob/861a8d3a30cf2d6247437b01b8c7c9489dcac6db/test/unit/modules/test_combat_runtime.gd) 中 test_s03_v7b_blocked_grid_replay、test_s04_05_target_reads_use_current_life_and_exact_world_membership、test_s05_04_05_explicit_settlement、test_s05_partial_publication_stops_batch。它们覆盖依赖行为，新增 S06 扫掠仍需独立断言。

## 世界所有权、发射与读写窗口

建议在 CombatWorld 增量提供以下操作。Game → combat → Kernel；每个 Record 自有在途表与正 int64 发射水位，从 0 开始。无跨实例注册表、随机抽样、每弹定时器或第二份 HP。投射物标识由确切世界代及发射序号组成；下游日志补 run/encounter/world_generation。命令使用实际能力对象；日志中的数字或字典不能换取能力。

1. `launch(sequence, source: Member, at_ms, origin: Vector2, direction: Vector2, speed, range, lifetime_ms, allowed_factions) -> Dictionary`。成功返回 `{ok:true, flight:Flight}`，句柄可读释放记录（sequence、source_id、at_ms、origin、方向）；失败返回 `{ok:false, reason:String}`。要求已安装格点，当前未暂停，at_ms 等于本 clock.now_ms，sequence 严格大于最近成功值（不得回绕），source 为本 Record 当前登记并绑定的 M01 活体。origin 为显式世界坐标，须在闭地图内且不在障碍内部，可从已提交源中心或内容指定锚点发射。方向有限非零，速度与射程为有限正数（单位/秒、单位），寿命为正整数毫秒且截止可表示。阵营按 S04 原字符串规则复制、去重，空名单可飞，空白项拒绝；始终排除源。下游选择敌对名单。校验输入、派生速度和时间后才一次登记、推进水位；不得留下半个对象或消耗序号。
   由 CombatWorld 在同一次准入中直接选取首个失败原因，Petbound 将此回执原样带回命令方。顺序为：世界已关闭或 scope 失活 `world_closed`；非本世界签发的 Member 为 `wrong_world`（比较签发时绑定的私有世界代标记，跨 Simulation 即使同号也不同；空或伪造未签发为 `invalid_source`）；clock 暂停为 `paused`；at_ms 小于、大于 now_ms 分别为 `stale_time`、`future_time`；未安装周期或当前写入/阶段不准入为 `invalid_window`；本代原登记已撤销、解绑或死亡为 `invalid_source`；序号非正或未超过水位为 `invalid_sequence`；其余参数或派生数域不合法为 `invalid_parameters`。探测 owner 后若世界失活仍返回 world_closed。世界代标记只描述出处，不授予写权限。组合层在进入已撤销的遭遇前可直接据其原世界代返回 world_closed，不另选当前世界重试。
2. `flight.read()` 返回最近提交的独立值副本，包括序号、source_id、释放毫秒、原点、单位方向、速度、当前位置、剩余距离、剩余寿命、最后处理毫秒、状态及可选唯一结束记录。读不推进，可在暂停或发布中观察；外部不能据快照改写世界。只发布完整提交。世界退休后已持有的句柄只保留终态值，不强持世界、成员或回调。
3. `cancel(flight, at_ms) -> Dictionary` 在受信 owner 写窗口提前结束，返回一次结束事实，非法或重复返回 {}。发射和取消沿用 _admits_owner 的 idle 或已认证本遭遇输入窗口；格点内在提交及在途阶段完成后才能接受新的普通请求。拒绝外世界、旧代、伪造、暂停、过期/未来、发布和完成回调重入。授信谓词执行期间禁写，返回后复查活性。同刻按 owner 接收序处理，不能倒插已执行阶段。内部退休清理不依赖外部取消准入。
4. 格点内由受信 owner 调用 `next_projectile_contact() -> Dictionary` 逐个提交当前段最早有效结果，事件返回 {done:false, end}，命中另带 hit 值（弹号、源/目标 ID、段末毫秒、u、两处交点位置）和供本次同步消费绑定的原 Member；无剩余事件时一次提交其余弹的位置并返回 {done:true}。重复读取 done 无副作用，非法调用返回 {}。world 在 commit_motion 成功时按段初锁存的确切 Member 关联本次私有轨迹，不接收调用方构造的回执、候选或时间段。只有同一 dispatch、同一次运动提交后的在途阶段可调用，返回后释放内部写锁，允许 owner 显式结算，再继续 drain。该循环完成才进入 S05/普通输入；漏跑或中途丢弃未完成段属于组合层故障，关闭当前遭遇，不在下一格补算。无在途物的既有调用方无需新增操作。

格点原点是**遭遇打开的逻辑时刻** E，Petbound 周期 P=10 ms。同一遭遇内重开世界沿用 E。按 [S02 世界生命周期](spatial-world-actor-lifecycle.md) 和 [S03 运动](spatial-movement.md)，新世界在时刻 W 打开时，owner 传给 install_tick 的首次延迟为 P−((W−E) mod P)，首次回调落在严格下一个遭遇格点 B。若 W 本身为格点，可在 W 的输入栅栏锁存 [W,B]，到 B 提交完整首段。若 B−P < W < B，则 B 的回调仍执行正常 S03 提交并处理已释放弹的等待期寿命，但投射物零位移、无扫掠；不回放 [B−P,W) 的旧世界，也不积分 [W,B] 的残段。此时 B 才是新世界可锁存的首个完整运动段 [B,B+P] 的起点。实际释放时间立即登记，整格点释放从该点起飞，格点间释放从下个格点起飞，之前保持原点且不扫掠。寿命自释放起算，射程仅随实际路程消耗。暂停冻结相位，advance 结束不产生额外提交。若寿命在等待期耗尽，于首次覆盖截止的段末报告 lifetime，零路程。格点间的显式取消/源移除取当前操作毫秒和最后提交位置，胜过尚未提交的飞行推演。

## 一段飞行如何裁剪与排序

以本段 [a,b] 的统一参数 u=(t−a)/(b−a) 求首交。点弹直线匀速。用 binary64 分量从原方向经尺度缩放归一化，乘速度得到每秒速度 V，有限且非零；将编码后的 V 视作精确输入，轨迹从释放锚点和累计**运动**时间求值，避免累加显示用 Vector2。以 |V| 计实际路程。截取可飞区间至段尾、射程终点、绝对寿命截止三者最早者。与可达的地图/障碍比较时可先在精确域裁剪，禁止把远端未裁剪点强转 Vector2 导致溢出。几何使用编码值，连续输出最终才舍入。格点间不得用剩余寿命推断额外飞行时间。

在每个段首 a，Record 锁存本世界有效 Member 及起点，段首必须是遭遇格点且本世界在 a 已打开。新世界只从上述首个完整段开始锁存自己的登记，旧世界的锁存表及游标随关闭撤销。在同刻输入栅栏内（含 t0 初始布置），对即将开始的 [a,b] 按接收顺序纳入新登记、剔除已撤销项；clock 离开 a 后冻结这一集合，直至 b 的上一段处理完毕。可在世界登记时记录逻辑毫秒和对应的首个可参与段首，以精确 Member 为键维护当前段和下一段资格。b 的回执只与段初原登记匹配；commit 时和每次选取/消费时都重查确切登记、绑定及生命。段中新增或重绑仅能从下一段参与；相同 Actor 或字符串 ID 不可把新登记拼回旧轨迹。段初锁存、至段末仍有效且缺运动行者，才在锁存起点静止全段。

运动行的停止比例 f 精确解码为 n/d。u∈[0,f] 时中心由 start 线性插值到**实际提交** position，随后静止；f=0 使用提交中心，f=1 无第二段。按相同 u 与弹的有效区间相交，再对每个子段用相对起点 D 和相对位移 E 求 |D+sE|²≤r² 的最早 s∈[0,1]。起点包含取 0，零相对位移否则无解，判别式零的切线也成立。将子段根换回整段 u，保留真实点弹交点及接触时目标中心。后续重新扫描仅从已消费的全局 u（包含端点）开始；不会复活已结束弹。静态矩形用两轴 slab，障碍为闭集（擦角也终止）；边界取点弹首次到达地图边缘，在边上朝内可离面，沿边或向外取 0。初始在障碍表面取 0。演员移动仍按 S03 阻挡盒和允许贴面规则。

先为每枚弹取最早 u 的唯一候选。同弹同 u 依次取固体、目标、截断；固体内边界优先，再按障碍 ID 的 Godot 字符串升序；目标按 actor 数值 ordinal，同一目标去重；射程与寿命同时耗尽取 range。由此，同弹端点接触先于到期。再在各弹候选间按精确 u、是否固体（固体优先）、弹数值序号、目标数值 ordinal 交付。目标与截断均属非固体，不在跨弹序号之前区分。选一次即关闭此弹，发一次 end；target 时同时记录唯一几何命中，顺序 hit → end → 可选 M01 回执。每轮重查本世界、源、目标原登记、绑定、阵营及生存；前次结算杀死某候选时，余弹从当前 u 求新首选，不能预先把整个格点的旧目标列表作为事实。源随前次结算失效则在该进度取消，优先于此源的任何余下接触。多枚同源取消按发射序号。

排序不能用显示交点、近似平方根、容差或字典遍历顺序。可沿用 S03 大整数解码二进有理系数，slab 用分数，圆交取二次式在区间的最小根，射程截断以平方路程方程求正根。分段仿射换元后统一在 u 上比较；先用有理隔离区间分离不同根，共根须先用精确多项式 GCD 和根所在区间/分支判断相等，避免同根无限细分。保存候选的精确比较键到本段结束；公开比例可投影 binary64，仅用于观察。有限输入的中间溢出不能悄悄改变次序。实施阶段需覆盖根近于一个浮点 ULP 和真正共根。例如两个静止敌人中心同为 (5,0)，半径分别为 1 和比 1 大一个 binary64 ULP 的值，把较大半径给较晚分配的 Actor。第二个圆的左交点严格更早，即使显示坐标均为 (4,0)，也必须选中第二个。

## 终止、撤销及 M01 消费

结束值包含 sequence、source_id、at_ms、reason、position；段内结果另含 a、b、整段比例 u。target 附 target_id 和目标中心，obstacle 附布局 ID。原因枚举 target、obstacle、boundary、range、lifetime、cancelled、source_invalid、world_closed。段内事实和 M01 提交都记 b，实际到达点由 u 区分。等待期寿命耗尽亦记录实际截止对应 u。释放、显式取消及场外清理记操作毫秒；结束值不可二次改写。正常关闭时先为所有活弹按序封存 world_closed，再清空表与扫描游标、取消世界周期任务及订阅。重复关闭、context/Simulation 退休幂等。父 scope 裸取消或故障立即撤销写入和派发；在安全清理边界封存剩余终态，不在失活总线上补发事件。

灰盒中，remove/解绑/退休同步撤销原 Member 所有活弹，保留 source_invalid 终态。源在 M01 中死亡后立即失去资格，在本次结算返回后的安全边界、对外读结果或处理下一命令前完成取消；发布中的观察只读当时已提交版本。旧 Member 重绑相同 Actor 也不得接管。关闭整世界以 world_closed 优先于逐成员拆除。测试以 Flight 的封存终态和 owner 直接事实记录核对清场，表现脱订不影响命中。灰盒选择首触即停、源无效即撤销。正式技能的死后存续/归因、属性快照、穿透、弹射、多弹及参数留 M03/内容决定；不由本任务改变 GDD 已有玩法范围。

几何只写在途状态和事实。Petbound 执行者以本次发射保存的 activation 或当前合法 activation、原 source/target Member 对应 Actor，在同一同步窗口复查后显式 issue_hit、submit_hit。每个 (世界代,弹序号) 最多成功签发一次，保留原 Hit；签发拒绝无提交，重试提交仅用原凭据。成功后重复提交为 DUPLICATE 且无新回执；end_activation 撤销凭据。关闭、跨实例或重建后不能凭历史 ID/快照结算。提交失败不重放接触。ACCEPTED_FAILED 保存实际已发布前缀及已提交 HP/RNG，停止 drain，owner 安全退休。非法请求原子拒绝，不写序号、几何、结束记录、时钟、HP 或 RNG；格点计算先完成全部几何输入及数域验证才逐项交付，内部不变量失败故障退休，已经交付的前缀不得回滚。

## 验收命令带与独立预期

每行独立新建真实 Simulation、context、world 与绑定 Actor；地图默认 [−16,32]²，源 (0,0)，朝 +X，t0 发射，速度 1000，射程 30，寿命 100 ms，敌方目标 HP 10、受击半径 0.25、阻挡半尺寸 (0.125,0.125)。每步 10 ms，几何默认无结算。下表 x 为弹位置，u 为整格比例；ID 用实际分配序号映射。每例断言命中和结束计数、事实时刻、原因、目标及顺序，禁止仅比较两次运行彼此相同。

| AC | 操作与预期 |
| --- | --- |
| S06-01 / AC03 | 静止薄目标 (5,0)，段两端均在圆外；t10 首触 x=4.75、u=19/40，target 一次。测试消费者固定伤害 10，M01 依次 HIT_RESOLVED、DAMAGE_APPLIED、ENTITY_DIED，HP=0；重交同 Hit 新回执 0，t20 无第二次命中。另以空敌对名单重跑，t10 x=10、HP=10。 |
| S06-02 / AC03 | 敌人 (5,−5) 在首段移动 (0,10)，同刻穿过路径，两端均不重合；u=(5−0.25/√2)/10。改为 (5,0) 向上移动 10，最小相对距 5/√2，大于半径，t10 无命中。切线 (5,0.25) 静止取 u=1/2；向外移一个可表示间隔即无命中。初始重合、同速同向取 0；平行相隔 1 则空。 |
| S06-03 / AC03 | 目标 (8,−2)，首段 delta=(0,10)，在 y=0.125 设置横墙的入面（矩形从 y=0.125 向 +Y 延伸，x∈[7,9]）。S03 应于 f=1/5 停在 (8,0)；弹沿 y=0 不碰墙，t10 u=31/40，x=7.75 命中停驻目标。若错误地将终点摊到整步，此比例时目标仍在圆外。 |
| S06-04 / AC03 | 竖墙 x∈[4,4.125] 覆盖弹道，薄目标 x=5，先得 obstacle@t10、u=2/5。墙改在 x=4.75，敌人阻挡盒仍与墙分离，等时固体胜。两墙共面取较小 ID；去墙，将 ordinal 2 与 10 的敌人同置 x=5、反转登记，选 2。两弹同轨，另设 x=8 的活敌，先发弹杀 2，下一弹同 u 选 10；删除 10 重跑则第二弹在 u=31/40 选 x=8。地图右界改 x=6、无目标，于 t10 boundary、u=3/5。 |
| S06-05 / AC03 | 无目标，射程 3 或寿命 3 ms 分别在 t10、u=0.3、x=3 得 range 或 lifetime，两者并到取 range。目标移至 x=3.25，截短端点接触优先得 target；中心再远一格浮点间隔即仅到期。t5 离格释放、寿命 3，在 t10 得 lifetime、u=0.8、x=0；长寿命时 t10 仍 x=0，t20 x=4.75 命中 x=5。 |
| S06-04/05 跨弹平局 / AC03、05 | 两弹 t0 同轨，x=5 有一敌。1 号为空名单、射程 4.75；2 号允许该敌、射程也为 4.75。两者均在 t10、u=19/40、x=4.75 终止。完整空间事实依次是 end(1,range,无目标)、hit(2,敌)、end(2,target,敌)。显式固定伤害 10 后才出现该敌的三条 M01 回执，HP=0。 |
| S06-06 / AC03、05 | t0 发射，t5 主动取消/移除源/解绑分别得 cancelled/source_invalid/source_invalid、x=0；原目标 HP=10。另用合法 M01 杀源，得 source_invalid，来源重绑/新源不可恢复原弹。t5 关世界，两弹按序 world_closed，重复关、推进至 t30 后任务与订阅回到开世界前计数，终态与命中数不变。另测父 scope 裸取消后写拒绝、安全退休后无残留。 |
| S06-07 / AC05 | 创建同号的两个 Simulation 和兄弟遭遇。拒绝异世界 Member、Flight、旧代、非当前时刻、暂停、发布重入、零方向、NaN、负射程、截止溢出和重复序号；比较两侧前后快照、任务数、HP、事实数。修正未用号后仅成功一次。重复取消、改写返回字典及旧 Hit 均不能改新世界。关闭一侧，另一侧命令带与单独运行相同。 |
| S06-06 段中登记 / AC03、05 | t0 发射，t8 才在 (2.25,0) 登记敌人；另起一局，t0 同处已有敌人，t8 移除并将同一 Actor 原处重新登记。两局 t10 都应无 hit/end、x=10、敌 HP=10（几何上的 u=1/5 对应 t2，两种新登记当时均不存在）。t10 在原点另发一弹，t20 新弹命中这一次登记、u=1/5、x=2；旧弹继续到 x=20。 |
| S06-07 发射拒绝 / AC05 | 在 t5 用活世界和未用号 7，分别单独制造错误：提交 t4 → stale_time，t6 → future_time，暂停且提交 t5 → paused，提交另一 Simulation 同号 Member → wrong_world，提交本世界已移除的原 Member → invalid_source。每例独立从相同水位开始，逐条断言 ok=false、指定 reason、无句柄/释放事实；解除暂停或修正时间、来源后同号 7 成功一次，再用 7 得 invalid_sequence。 |
| S06-08 / AC05 | 定点 t5 发射，t10 核对在途原点，t15 暂停并尝试发射、推进 1000 ms，仍为 t15、last_step_ms=10，恢复至 t20 得 S06-05 长寿命结果。各外部命令前精确推进到同一毫秒；无外部输入的 [30,60] 段以 30、6×5、3+16+11 分别推进（另起一组，t0 打开遭遇，t30 从原点按 S06-01 发射），t40 命中，此后无新增。用 RealtimeDriver 1×、0.25× 与无画面手动各跑三种切分，逐格记录；同一版本/平台、seed 12345/777、初态与输入序下，比较完整事实时刻、ID、原因、HP、死亡和 M01 前缀。几何坐标逐分量绝对误差 ≤1e−5，判定与排序不用容差。 |
| S06-08 同遭遇重开 / AC03、05 | 遭遇与 W1 在 t0 打开，t5 关闭 W1 并在原遭遇打开 W2，以新 Member 登记源和 (5,0) 的静止薄目标，从 (0,0) 发射默认长寿命点弹。t5 释放事实属于 W2；t10 首次回调弹仍在 (0,0)，hit/end 均为 0，敌 HP=10；[10,20] 才运动，t20 在 (4.75,0)、u=19/40 依次记录 hit、end(target)，目标为 W2 登记的敌人。启用固定伤害 10，随后按 S06-01 结算，HP=0。W1 关闭后无新增事实或回调。以 [5,20] 一次 15、3×5、2+11+2 ms 分别推进，在真实格点记录断言，三组回调均严格为 (W2,10)、(W2,20)。此用例扩展 Petbound 的 test_world_generation_and_dispatch_order。 |
| S06-09 / AC03 | 在首次 hit_resolved 发布时关闭该测试世界使用的本地 EventBus，验证 ACCEPTED_FAILED 的实际前缀仅 hit_resolved、致死 HP 已提交，后续弹不再签发。另以不调用消费者的命中向量确认几何命中一次、HP 10、M01 回执 0，断开表现监听仍产生同样结束事实。 |

**S06-08 动态命令带（AC03/05）。** 每个变体都执行上述三驱动 × 三切分的九组组合。t0 布置；[0,30] 保持静止。t30 已到期格点完成后按序提交本段运动意图、发射；[30,60] 内没有外部输入，使用受信格点记录 t40/50/60，不能为取样拆开一次 30 ms 推进。各组先核对以下独立预期，再比较日志。hit 后立即记同弹 end(target)，再显式结算固定伤害 10；每次致死均按 S06-01 顺序记录三条 M01 回执。u 比对解析值的 binary64 投影（正确舍入）；ID、时刻、原因和顺序精确一致。

| t30 输入 | t40 有序结果 | t50、t60 |
| --- | --- | --- |
| 敌 A 从 (5,−5) 向 +Y，速度 1000；1 号弹向 +X，射程 10 | 命中 A，u=(5−0.25/√2)/10，交点 (10u,0)；end、三条回执，A 从 10 HP 到 0 | 无在途弹、无新增事实，A 为 0 HP |
| 敌 A 从 (5,0) 以同速向 +Y；其余输入相同 | 段内最小距离 5/√2，只有 end(1,range)，u=1、x=10，无目标及回执，A 为 10 HP | 无在途弹、无新增投射物或结算事实，A 为 10 HP |
| 敌 A、B 分别静止在 x=5、8；依序发射同轨 1、2 号弹 | 1 号在 u=19/40 命中 A、结束、结算至 0 HP；2 号重查后在 u=31/40 命中 B、结束、结算至 0 HP。交点 x 分别为 4.75、7.75，只有两组 M01 回执 | 无在途弹、无新增事实，两敌均为 0 HP |

**可运行的设计校核。** 在仓库根目录将下面的 Python 3 片段送入解释器。它只用解析位置与手算比例核对薄目标、停驻、切线和截短的边界条件；生产实现必须通过真实入口复跑上表。

```python
from fractions import Fraction as Q

r = Q(1, 4)
for center, u in [(5, Q(19, 40)), (8, Q(31, 40))]:
    assert (center - 10*u)**2 == r*r
    assert (center - 10)**2 > r*r and center**2 > r*r
stop = (Q(1, 8) - Q(1, 8) + 2) / 10
assert stop == Q(1, 5) < Q(31, 40)
assert abs(-2 + 2*Q(31, 40)) > r
assert (5 - 10*Q(1, 2))**2 + r*r == r*r
assert Q(4) < 5-r and Q(19, 4) == 5-r
assert Q(3) == Q(13, 4)-r and 5+3 < 10
# 段中登记反例与同刻跨弹反例
late_contact_u = (Q(9, 4)-r)/10
assert late_contact_u == Q(1, 5) and 10*late_contact_u == 2 < 8
assert Q(19, 4)/10 == (5-r)/10 == Q(19, 40)
# 动态穿越的首次进入点满足 2*(5-10u)^2=r^2，躲离的最近距平方为 25/2
from decimal import Decimal, localcontext
with localcontext() as ctx:
    ctx.prec = 80
    u_enter = (5 - Decimal("0.25") / Decimal(2).sqrt()) / 10
    assert Decimal("0.48232") < u_enter < Decimal("0.48233")
    assert abs(2*(5-10*u_enter)**2 - Decimal("0.0625")) < Decimal("1e-75")
assert Q(25, 2) > r*r
# 同遭遇重开：回调日程来自遭遇，首个完整飞行段从 10 开始
encounter_open, world_open, period = 0, 5, 10
first_tick = world_open + period - (world_open - encounter_open) % period
assert (first_tick, first_tick + period) == (10, 20)
for slices in ((15,), (5, 5, 5), (2, 11, 2)):
    now, ticks = world_open, []
    for dt in slices:
        ticks.extend(t for t in (10, 20) if now < t <= now + dt)
        now += dt
    assert ticks == [10, 20]
assert (5-r)/(1000*Q(period, 1000)) == Q(19, 40)
print("S06 geometry vectors OK")
```

实现验收将 S06-01–09 接入上述 test_combat_runtime.gd 与下游 petbound/tests/integration/test_petbound_spatial_world.gd，保存引擎/平台、布局、seed、输入、逐格事实与原始 M01 回执。上游覆盖精确数值反例、拒绝/退休和受信窗口，下游以真实 run、空间成员映射、三种驱动和测试结算配置验证 AC03/05。实现阶段运行锁定引擎的 make check 和 make forest-test；本次 docs-only 不声称已运行投射物实现或通过 Story 验收。

**性能参考与交接。** 实施时记录平台、预热、采样数、单格处理时长 p95/p99 与实测操作计数；S01 参考目标为 10 ms 格点 p95 2 ms、p99 4 ms，完整联合负载归 S09。功能可用且超目标不超过 1 秒即通过，记录实测与目标，不列 Blocking 或 P0/P1，不要求修复或另建 Issue。超过 1 秒报告实测、目标、方法与建议，PM 直接推进。卡死、崩溃、超时失败、数据错误按功能缺陷处理。

本设计候选交独立只读 Design Reviewer，记录 Reviewed SHA、Reviewed Base SHA、轮次、证据及结论；ForgeRelay 按已验证门禁正式交付。设计合入才可实施，增量实现按 0.x 规则同步源码注释、生成 API、CHANGELOG 与测试。上游实现交付并验证后，下游才同步精确锁并完成集成验收。设计阶段保持既有完成状态，S06 的 Petbound Tracker 由下游集成验收交付更新。S06 收尾后项目暂停，不启动下一 Story。
