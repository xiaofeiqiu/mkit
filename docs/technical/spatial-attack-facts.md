# WS1-M02-S05 攻击形状与命中事实（候选设计）

| 任务项 | 定义 |
| --- | --- |
| Task ID / Objective | WS1-M02-S05。让遭遇执行者在当前逻辑时刻取得真实形状覆盖的有序命中事实，以真实 M01 入口显式结算。 |
| Scope / Complexity | MKit 上游契约与索引。High，风险集中在旋转矩形边界、同刻生命变化与重复签发。 |
| Recommended Model / Recommended Reasoning Effort | Codex Astra / High，沿用 S01 任务表。 |
| Technical Design Required / Design Requirement Rationale | Yes。须约定新的判定身份、几何精度、事实及消费寿命。 |
| Dependencies | S01、S02、S04、M01 实例战斗已交付。移动与躲避验收使用已交付的 S03。 |
| Acceptance Criteria / Validation Plan | S05-01 至 07 对应 M02-AC02/03 的本切片。Manual Acceptance Required: No。 |

## 基线与真实调用方

MKit main `62545e61b807bcd7bbf5be5173a84f4714b4143b`，Petbound master `47f28aae6f5e9955c660b510675001112e43d307`。该版本 `petbound/mkit.lock` 锁定上述 MKit 提交及 Godot `4.7.dev5.official.a8643700c`。两侧 addon 子树均为 `5958d1c39d81382513dccaff4aa57a428bce1797`。产品允许重击时走出范围，排除接触伤害和随机命中率。各次实际命中独立结算。正式技能、数值、源死亡后已释放效果的存续、施放和多段编排归对应内容和 M03，连续投射物归 S06。本切片的两种灰盒几何已获 S01 §4 覆盖。[战斗 GDD §1–3、PB-C04](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/47f28aae6f5e9955c660b510675001112e43d307/docs/v2/gdd/GDD_04_Combat.md) · [S05 和 Milestone AC](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/47f28aae6f5e9955c660b510675001112e43d307/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M02_Spatial_And_Actor_Runtime.md) · [S01 §3–4、§8](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/47f28aae6f5e9955c660b510675001112e43d307/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M02_S01_Technical_Design.md)

- [CombatWorld](https://github.com/xiaofeiqiu/mkit/blob/62545e61b807bcd7bbf5be5173a84f4714b4143b/addons/mkit/modules/combat/simulation/combat_world.gd) 用确切 Member 查 Entry，保存 Actor、数值分配序号、位置、朝向、阵营与受击半径。`commit_motion` 批量提交。S04 三种查询用当前登记和 M01 生命返回独立的 actor_ids，按精确中心距平方、序号排序。圆查询固定以来源为中心，方向查询测试锥角。S05 复用登记、资格和[精确几何](https://github.com/xiaofeiqiu/mkit/blob/62545e61b807bcd7bbf5be5173a84f4714b4143b/addons/mkit/modules/combat/simulation/target_geometry.gd)，在世界内扫描原 Entry，支持独立锚点、矩形及序号排序。不能用锥角近似矩形，或从 S04 的 ID 列表恢复授权。
- [CombatContext](https://github.com/xiaofeiqiu/mkit/blob/62545e61b807bcd7bbf5be5173a84f4714b4143b/addons/mkit/modules/combat/simulation/combat_context.gd) 提供 begin_activation、issue_hit、submit、end_activation。[CombatRuntime](https://github.com/xiaofeiqiu/mkit/blob/62545e61b807bcd7bbf5be5173a84f4714b4143b/addons/mkit/modules/combat/simulation/combat_runtime.gd) 每次成功签发均创建新 Hit，只有复用原 Hit 的 submit 才有去重语义。[现有测试](https://github.com/xiaofeiqiu/mkit/blob/62545e61b807bcd7bbf5be5173a84f4714b4143b/test/unit/modules/test_combat_runtime.gd)中的 test_s04_05_target_reads_use_current_life_and_exact_world_membership 通过真实死亡和成员撤销验证当前资格。
- [PetboundCombatRun](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/47f28aae6f5e9955c660b510675001112e43d307/petbound/game/gameplay/combat/petbound_combat_run.gd) 的 _dispatch_spatial 在提交成功、更新 last_step_ms 后调用 step。组合层持有 Actor ↔ Member 映射与遭遇凭据，拥有敌对名单、攻击输入顺序和消费台账。Game → combat 模块 → Kernel，不增加全局事件、SceneTree/Area2D、物理帧或第二份 HP。[架构](../architecture.md) · [兼容性](../compatibility.md)

## 世界接口和一次判定的寿命

建议新增同步 `CombatWorld.judge_attack(sequence: int, source: Member, at_ms: int, anchor: Vector2, facing: Vector2, shape: Dictionary, allowed_factions: PackedStringArray) -> Dictionary`。调用者持有当前世界能力。判定身份为**确切世界这一代与正 int64 发生序号的组合**。组合层按本世界发生顺序单调分配序号，可跳号。世界仅保存最近成功的序号（初始 0），包括成功空集。先完成整次校验和求值，再推进水位并返回。旧号或同号重放整次拒绝，拒绝不占号。达到 int64 上限后不得回绕。新请求使用更大序号，即使同刻同参也重读世界。身份跨进程观察由下游附加 run、遭遇及 world 代号；整数本身不授予任何能力。

- at_ms 必须等于本 Simulation.clock.now_ms。锚点是攻击定义在逻辑世界坐标系内给出的圆心或矩形中心，可使用预警时锁定的中心。朝向为显式逻辑向量，锚点两分量必须有限；两个形状的朝向均要求有限非零，事实保留原值，矩形采用其单位方向。来源、目标位置均取判定时最近一次完整提交，格点之间沿用最近位置；不做预测、插值或历史回放。若使用来源当前中心/朝向，由执行者在同一同步操作读取其已提交值。格点到期攻击由 owner 在移动提交和在途物阶段之后、下一段意图之前按发生序号串行处理，每次消费结束才处理下次攻击。
- 限合法 owner 操作。核验 Record、Context、Simulation、未暂停的时钟、可写且无发布/完成重入；推进中仅限本世界已提交运动的受信 dispatch，或由现有 admits_input 确认的本遭遇输入栈（沿用只读探测和返回后活性复核）。来源必须是本世界当前登记且活的精确 Member。世界关闭、父 scope 裸取消、故障退休、来源死亡/移除/解绑后均拒绝；新世界从 0 开始，旧世界及 Member 无法操作新世界。新一代必须经新入口分派，禁止将旧请求改绑到新世界重放。
- 每个候选须为同一 Record 的当前登记、有效绑定和 M01 活体，排除自身和所有不在显式允许名单中的阵营。Petbound 按来源构造名单，排除同阵营及非敌对；MKit 与 S04 共用原值匹配规则。阵营按原字符串精确匹配，重复项无影响，空白项拒绝，空名单为合法空集。内部每次按精确目标成员合并重复候选，按 Actor **数值分配序号**升序输出。调用者不能注入外部候选、Actor ID、伪造 Member 或外部 Hit 作为几何依据。
- 成功返回 `{sequence, at_ms, facts: Array}`，每条值事实含 sequence、at_ms、source_id、target_id、source_position、target_position、anchor、facing、shape（独立副本）。facts 为空表示合法未命中；非法返回空字典。事实只描述该世界该时刻的覆盖，连同所在世界的来源记录交给执行者。结果无活 Actor/Member 引用，修改返回数组/字典不影响模拟。判定只推进本地判定水位，无 RNG、HP、M01 事件、Actor/Hit ID、任务或时钟写入。它不因单纯移动、静态接触或 S04 查询而自动发生。

## 闭合几何与精度

shape 只接受两种完整记录，未知标签、缺失/额外字段、错误类型、非有限坐标或尺寸、零朝向整次拒绝。圆为 `{"kind":"circle","radius": float}`，半径 ≥ 0。定向矩形为 `{"kind":"rect","half_extents": Vector2}`，两个分量均 > 0，分别沿 facing 及其垂线。受击圆由登记项提供。地图边界与障碍只约束已提交运动，攻击形状不裁剪到地图，也不引入视线规则。

设 P 是目标中心减锚点，r 是受击半径。圆取 P·P ≤ (R+r)²。矩形取 u=F/|F|、v=(−u.y,u.x)，最近点的两个局部分量为将 P·u、P·v 各自夹紧到 [−a,a]、[−b,b]。中心到最近点的距离平方 ≤ r² 即命中，覆盖角点、边、中心位于形内与相切。单轴扩张矩形会错收外角。

按实际编码值精确比较（Vector2 分量 binary32、float 半径 binary64）。验收容差仅用于连续位置观察，离散事实、顺序与边界必须完全一致。矩形实现可避免归一化舍入：令 L=F·F，X=|P·F|，Y=|P×F|。以 X²>a²L、Y²>b²L 判越轴，仅对越轴的 (Z,h) 计入和；最近距条件化为 A=Σ(Z²+h²L)−r²L ≤ B√L，其中 B=2ΣZh ≥ 0。A≤0 直接成立，否则比较 A²≤B²L。用现有 limb 整数与二进制指数对齐，在差、积运算之前解码，覆盖极小方向、超大有限半径及消去误差；不加 epsilon。全扫描 N 项，临时存储 K 个不同目标，排序 O(K log K)，每世界常驻一个水位。

## 显式结算与失败

合法测试执行者或后续技能执行者在当前遭遇开启 M01 activation，先记录 judge_attack 的值事实，再按事实顺序决定是否结算。它用自己在登记时保存的映射找到**判定时那一次**源/目标 Member 和对应真实 Actor；在同一同步操作内绑定事实和凭据，不能只凭公开 ID 或外来字典消费。每次签发及首次提交前复查确切世界、原两项登记、阵营和存活；先前结算使任一资格失效即跳过。不得跨回调排队把过时覆盖当作新攻击。死者可保留在快照，新的独立判定立即排除；若死亡的是来源，整次拒绝。

每个 (世界代、sequence、target) 最多一次成功签发。执行者用当前 activation、真实 Actors、明确的伤害类型及参数调用 CombatContext.issue_hit，保存原 Hit，再调用 CombatContext.submit。在 Petbound 使用 run.issue_hit、run.submit_hit，由 run._record_settlement 记录实际前缀。签发返回 null 时无提交；有效 Hit 遭可重试拒绝时只重用它。成功后重试在原 activation 与绑定仍有效时得 DUPLICATE 和空 receipts（含已致死目标），不得重新签发。结束 activation 后丢弃台账，旧 Hit 失效。几何水位阻止以重放重新打开同一判定。发布中禁止重入写操作。ACCEPTED_FAILED 保留已提交变化和已接收的有序前缀，停止本批，由 owner 按现行故障路径关闭，禁止回滚或重放前缀。几何事实本身没有伤害类型、随机抽样或结算权限。

## 实现验收向量

每行新建真实 Simulation、Context、World，使用隔离测试入口。除另述，逻辑地图 [−32,32]²，无障碍，来源 (0,0)，目标为敌方、受击半径 1，阻挡半尺寸 (0.25,0.25)，HP 10。朝向 (1,0)，锚点 (0,0)。表中序号代称须替换成实际完整 ID。每次核对完整有序事实及所有字段，比较调用前后 HP、M01 直接回执与发布日志。

| AC / 切片 | 输入、操作与独立预期 |
| --- | --- |
| S05-01 / AC03 | 圆 R=2，敌人从 (4,0) 经真实 S03 格点位移 (−1,0) 后到 (3,0)，下一格移动 (+1,0)。格前、提交后、下一提交后用三个新序号，依次空、相切一条、空。在第二格前格点间重查仍为一条。将重击安排在最后提交后可躲开，HP=10、结算数 0。矩形半尺寸 (2,1) 改沿 y 从 3 到 2 再到 3，同样空、一条、空。 |
| S05-02 / AC03 | 矩形中心 (5,5)，朝向 (0,2)，半尺寸 (2,1)。目标中心 (5,5)、(5,8)、(7,7)、(7,8) 的最近距平方为 0、1、1、2，前三者命中。另取 F=(3,4)、半尺寸 (5,2)，同中心目标偏移 (3,4) 在长轴端，偏移 (−4,3) 沿短轴超出 3，后者未命中。放大朝向两倍不变。 |
| S05-03 / AC02、03 | 圆 R=4；数值序号 2 在 (5,0)，10 在 (1,0)，反转登记仍返回 [2,10]。内部候选归并路径送入 [10,2,10,2] 也只得两条（测试内部归并入口，不开放可注入的公开 API）。加自身、同阵营、中立、兄弟遭遇及另一 Simulation 的同号敌人均不增加结果。用 M01 先杀 2 后同刻新判定仅 [10]；移除 10 后成功空。 |
| S05-04 / AC02、03 | 成功序号 7 后重放 7 或回退 6 都拒绝，新号 8 在未移动时再次得到同一目标但身份不同。以 HP 10、固定伤害 3 分别消费这两次独立判定，预期两枚不同 Hit、HP 依次 7、4；重试任一原 Hit 均无新增回执。9 首次传负半径拒绝，修正后成功；随后再次请求新号读取 S05-01 的最新位置。改写第一个回执的 shape 和 facts，后续结果及世界快照保持原预期。 |
| S05-05 / AC03 | 让存活异阵营双方重合，记录 HP=10，接触、S04 查询、单独几何判定都产生 0 条 M01 回执，HP 仍为 10。在授权操作用一条合法事实和固定伤害 10 的测试策略签发一次，submit 依次返回 HIT_RESOLVED、DAMAGE_APPLIED、ENTITY_DIED，HP=0；同 Hit 再提交为 DUPLICATE、0 条新回执。下一发生序号同刻查询空，签发数仍为 1；另以伤害 0 重跑首击仅 HIT_RESOLVED。 |
| S05-06 / AC02、03 | 来源分别为假造、死亡、外部、解绑重绑后的旧 Member 或关闭重开前旧 Member；原世界裸取消、暂停、发布重入；时间过期/未来、序号 0、空白阵营、未知形状、NaN/Inf、零方向、矩形半尺寸 0 均拒绝。对活世界修正非法输入后原未用号可成功。合法空名单返回成功空集；空名单搭配任一非法形状仍拒绝。同号兄弟世界不受影响；旧 activation 不能提交历史 Hit。 |
| S05-07 / AC03 | 圆 R=4、中心 (0,±2⁻⁶⁰)，目标 (5,0)，距离平方 25+2⁻¹²⁰，两次均在外；锚点回原点则相切。轴向矩形半尺寸 (2,1)、目标 (3,0)，锚点 x 分别 −2⁻⁶⁰、0、+2⁻⁶⁰ 时为空、命中、命中。以最小正 binary32 的 +X 朝向复跑矩形，结果一致。 |

MKit 实现将上述断言接入 test/unit/modules/test_combat_runtime.gd，几何 oracle 单独从输入计算最近点，定向边界同时用可手算向量核对。测试保留种子、命令、判定时刻/序号、全部输出和每次签发/提交计数；在首条 hit_resolved 发布时关闭本地 EventBus，复用现有 M01 故障用例：预期 ACCEPTED_FAILED、仅一条 hit_resolved 直接回执、致死 HP 已提交，余下目标签发数为 0。下游锁定实现后在 petbound/tests/integration/test_petbound_spatial_world.gd 的真实遭遇用同一命令带复跑，以 10 ms 格点分别一次推进 30 ms、6×5 ms、3+16+11 ms；同刻阶段固定，比较命中与躲避、死亡、顺序、HP、回执和时间。使用实时 1×、慢速 0.25×、手动无画面推进，离散结果一致。正式技能形状与参数由内容交付决定。

**性能参考。** S01 §8 联合负载为 1 玩家、32 敌、16 在途弹，每秒 8 次范围判定，10 ms 格点 p95 2 ms、p99 4 ms；完整系统测量归 S09。实现阶段可在相同规模记录判定次数、实测耗时、预热、平台及采样方法。功能可用且时间超目标不超过 1 秒，记录目标与实测即通过，无 Blocking、P0/P1、修复或独立 Issue。超过 1 秒报告目标、实测、方法与建议，PM 直接推进。卡死、崩溃、超时失败或数据错误按功能缺陷处理。

**交付顺序。** 本候选只增加设计及索引。独立只读 Design Review 绑定候选与基线 SHA，经 ForgeRelay 正式交付及适用远端验证后才可实施。实现为增量入口，保留既有 S04 和 M01 行为，同步源码说明、生成 API、CHANGELOG 及测试，运行锁定版本的 make check、make forest-test 并独立评审。上游实现正式交付后，Petbound 才同步精确锁定并验证真实消费。S05 Tracker 由实际满足完成条件的后续交付更新。
