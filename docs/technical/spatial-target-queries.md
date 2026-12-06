# WS1-M02-S04 空间选敌查询（候选设计）

| 任务项 | 定义 |
| --- | --- |
| Task ID / Objective | WS1-M02-S04。供技能、敌人行为和任务调用方读取当前遭遇内符合条件的有序 Actor ID。 |
| Scope / Complexity | MKit 战斗模拟模块的上游技术契约及索引。Medium，主要风险是精确边界、成员撤销和跨实例隔离。 |
| Recommended Model / Recommended Reasoning Effort | Codex GPT-6.2 Sol / Medium，沿用 S04 规划。 |
| Technical Design Required / Design Requirement Rationale | Yes。新增公共查询入口、数值判定和拒绝语义，先进行独立技术设计。 |
| Dependencies | 已交付的 S01、S02、M01 Actor 绑定与生命；移动重查验收使用已交付的 S03；产品依据为已批准的 GDD §1.2。 |
| Acceptance Criteria / Validation Plan | 按下文 S04-01–06 核对 M02-AC02、AC03 的查询切片及 AC05 的驱动等价切片。Manual Acceptance Required: No。 |

## 正式基线与复用

- MKit main 为 `4cafc41298278838c43af72ab8ad7bd9a782d38a`。[Architecture](../architecture.md)、[Compatibility](../compatibility.md)、[S02 生命周期](spatial-world-actor-lifecycle.md)及 [S03 格点提交](spatial-movement.md)提供边界依据。
- Petbound master 为 `ac985d034aceaf0262875fb321bb02384cfbf2d0`。`petbound/mkit.lock` 锁定上述 MKit SHA 与 Godot `4.7.dev5.official.a8643700c`，两个提交的 addon 子树均为 `694a11c03a66009e34ab75ab0709012bf8b4e47d`。采用该版本经独立评审、负责人原生审批和远端 CI 的 [Combat GDD §1.2](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ac985d034aceaf0262875fb321bb02384cfbf2d0/docs/v2/gdd/GDD_04_Combat.md#12-选敌与空间查询ws1-m02-s04-产品修订候选)、[S01 §4](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ac985d034aceaf0262875fb321bb02384cfbf2d0/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M02_S01_Technical_Design.md#4-几何及查询的消费契约)及 [S04 与 Milestone AC](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/ac985d034aceaf0262875fb321bb02384cfbf2d0/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M02_Spatial_And_Actor_Runtime.md#ws1-m02-s04--target-selection--spatial-queries)。
- [锁定的 CombatWorld](https://github.com/xiaofeiqiu/mkit/blob/4cafc41298278838c43af72ab8ad7bd9a782d38a/addons/mkit/modules/combat/simulation/combat_world.gd)由唯一 CombatContext 的 Record 持有。`_record()` 核对世界对象，`Record._live()` 检查运行、Context、原随机流和作用域活性；`entries` 以确切 Member 对象为键，Entry 关联真实 Actor 和原始分配序号。公开 `snapshot()` 返回独立布局和几何副本，按数值序输出仍有绑定的成员，死亡行保留。`eligible(member)` 核对精确世界成员和上下文当前生命。[CombatContext.read_actor](https://github.com/xiaofeiqiu/mkit/blob/4cafc41298278838c43af72ab8ad7bd9a782d38a/addons/mkit/modules/combat/simulation/combat_context.gd) 验证真实绑定，再由 [CombatRuntime.read_actor](https://github.com/xiaofeiqiu/mkit/blob/4cafc41298278838c43af72ab8ad7bd9a782d38a/addons/mkit/modules/combat/simulation/combat_runtime.gd) 读取已提交生命。解绑通过 Runtime 撤销原空间登记，重新登记发放新 Member。
- `commit_motion` 先准备全批结果，再原子更新原 Entry 的 position 和 facing。Petbound 的 `PetboundCombatRun._dispatch_spatial` 在收到成功回执后更新 view 的 `last_step_ms`。已有 [MKit S02/S03 测试](https://github.com/xiaofeiqiu/mkit/blob/4cafc41298278838c43af72ab8ad7bd9a782d38a/test/unit/modules/test_combat_runtime.gd)验证死亡事实发布时的资格、移除/重开、格点重入以及位置的原子提交；Petbound 的 `test_petbound_spatial_world.gd` 验证真实遭遇接入。

在 `CombatWorld` 直接扫描该 Record 的当前成员并排序。以公开 `snapshot()` 在游戏层实现查询会要求消费方自行重建精确资格，复制整张布局，也会让几何算法分散。空间索引会引入需与移动、死亡和撤销同步的派生状态。当前设计共享世界已有身份和资格检查，使用同步值运算，扫描 N 个登记项并排序 K 个结果，遍历与排序成本为 O(N + K log K)。依赖方向为 Game → Combat Module → Kernel，查询走同一 Simulation 的本地状态。

## 公共入口

以下为候选实例方法签名，归 `CombatWorld`，供受信任的遭遇组合层使用。

```text
query_nearest(source: Member, allowed_factions: PackedStringArray) -> Dictionary
query_circle(source: Member, allowed_factions: PackedStringArray, radius: float) -> Dictionary
query_direction(source: Member, allowed_factions: PackedStringArray, facing: Vector2,
                cosine_squared_numerator: int, cosine_squared_denominator: int,
                radius: float, radial_mode: RadialMode) -> Dictionary
```

| 项 | 契约 |
| --- | --- |
| 查询来源 | `source` 必须是接收世界的精确且现行登记，成员 scope 开放、真实 Actor 仍绑定该 Context 且存活。中心由该 Member 的已提交 position 得出。遭遇 owner 在当前逻辑时刻同步调用，格点提交之间沿用最近一次位置，无历史时刻或插值坐标输入。 |
| 候选 | 只扫描接收世界。排除 source 自身及 scope 关闭、失去绑定、死亡、已移除的登记。未登记 Actor 无候选资格。源与候选复用同一精确活性检查。外部世界、兄弟 Context、另一 Runtime 内的同名 Actor 或旧 Member 均不能凭 ID 获得资格。 |
| 阵营策略 | `allowed_factions` 是调用方为此来源预先声明的允许名单，按世界登记的原 String 精确匹配，区分大小写。条目去除首尾空白后必须非空，匹配使用未修整的原值，与 register 的合法域一致。重复项允许且等价于一次，顺序无效；空名单或没有匹配的合法阵营均合法。Petbound 以自己的来源阵营和敌对规则生成名单，排除同阵营与非敌对；MKit 不定义敌我关系。值输入使查询无需调用可重入的策略回调。 |
| 圆与径向范围 | 半径以逻辑空间单位计，接受所有有限非负 Godot float，负零等同零。`RadialMode` 仅有 `CENTER = 0`（候选中心在闭圆内）和 `HURT_CIRCLE = 1`（查询圆与受击圆相交含相切）。方向查询必填模式和半径。GDD 验收向量用 `HURT_CIRCLE`。 |
| 朝向与半角 | `facing` 是本次查询显式中线，调用方可传已提交朝向。两个实际存储分量必须有限且至少一项非零。长度不参与合法性判断，朝向比例不影响分类，只要新分量仍精确表示同一射线。半角 θ ∈ [0,π] 以有符号的余弦平方 `p/q = sign(cos θ) · cos² θ` 声明。p、q 为 GDScript int，`1 ≤ q ≤ INT64_MAX` 且 `−q ≤ p ≤ q`，无需约分。完整端点为 `1/1`（0°）、`0/1`（90°）、`−1/1`（180°）。 |
| 成功 | 字典只含 `actor_ids: PackedStringArray`。三个入口均以中心距离平方升序、等距按 Entry 原始数值分配序升序输出全部匹配 ID。最近查询首元素即最近目标。范围和方向采用同一顺序实现稳定性，Petbound 技能如何截取或锁定由后续产品设计决定。 |
| 拒绝 | 返回 `{}`，沿用 `commit_motion` 的成功/拒绝区别。世界失效、假造/空/外部/过期/已死来源或任何非法参数均拒绝。参数和来源校验先于扫描，空名单也须校验其它参数。合法无匹配返回 `{"actor_ids": PackedStringArray()}`。动态调用传错静态参数类型仍遵守 GDScript 的类型规则。 |

结果持有独立的值，可修改或保留用于观测。ID 只在调用的世界内解释，结果描述调用点的状态；在下一阶段使用时应重查，后续写入始终通过对应入口复核确切活性。调用仅依赖读门禁，允许在 idle、暂停、格点分派、同步事实观察及完成交接处读取；同一格点内按实际提交顺序读取。死亡提交后的首条事实观察已能排除死者。移除、解绑、退休、裸取消、故障关闭及重开都沿用实际世界与 Context 的撤销。查询不获取写入窗口，不调策略回调，不推进时钟，不修改 Actor、成员、已记录目标、缓存、随机流、ID、任务、订阅和事实，也不签发 hit 或伤害回执。

## 判定与精度

设 Δ 为候选中心减来源中心的两个**已存储分量的精确差**，D = Δ·Δ。最近及平局直接比较 D。圆形范围比较 `D ≤ (R+r)²`，其中 R 为请求半径，r 为候选的完整受击半径。方向的 CENTER 模式比较 `D ≤ R²`，HURT_CIRCLE 使用同一圆交圆谓词。地形、阻挡盒及遮挡不参与查询。

方向模式先应用径向约束。D=0 时角度条件成立。其余情况以 F 为输入朝向，U = F·F，w = F·Δ，比较 `w / √(U D) ≥ cos θ`。先按符号分支，再比较交叉乘积，含等号。

| 半角声明 | 角度条件 |
| --- | --- |
| p > 0 | w > 0 且 `q w² ≥ p U D` |
| p = 0 | w ≥ 0 |
| p < 0 | w ≥ 0 时成立；w < 0 时要求 `q w² ≤ (−p) U D` |

半角编码使 GDD 的 60°（1/4）、沿 (3,4) 的边界（9/25）和 45°（1/2）可直接声明。对需要近似的内容角度，内容层选择有理值，边界以所声明比值为准。固定 binary32 的 Vector2 与 binary64 标量均按输入实际表示值解释。精确谓词在做差、求和、相乘和比较前保留这些值，不能用舍入后的 Vector2 差、归一化、浮点三角函数或隐式 epsilon 判边或平局。可复用 `motion_integer.gd` 现有 limb 加乘和 binary32 分量解码，查询侧按需加入 binary64 半径的尾数/指数解码及对齐和 int64 系数的多 limb 转换。计算宽度由有限输入的编码界定，避免超大半径平方溢出和极小量归零。若实现采用浮点快速路径，仅在可证明比较结果时直接返回，其余情况保留精确比较。实现阶段用独立有理数 oracle 验证全域代表边界。

## 验收向量与独立预期

每行使用独立世界，地图 `[-32,32]²`、无障碍、阻挡盒半尺寸 (0.25,0.25)、来源活且位于 (0,0)，默认候选半径 1、均为当前遭遇有效活敌。Actor 先创建以固定序号，再改变登记顺序。ID 列表以 A 等代称，测试须断言完整实际 ID。方向和圆的边界均闭合。表中为验算预期。

| GDD 向量 / AC | 布置、操作与独立预期 |
| --- | --- |
| S04-01 / AC02 | A=(2,0), r=0.5, 序号 7；B=(3,4), r=4, 序号 2；C=(3,−4), r=1, 序号 10。分别以 ABC、CBA 登记。D 为 4、25、25，B 的序号先于 C。最近、圆 R=6、+X 方向 p/q=1/4 且 HURT_CIRCLE R=6 均精确返回 `[A,B,C]`。B/C 的归一化投影为 3/5，大于 1/2。 |
| S04-02 / AC02、AC03 | R=4，A/B/C/D 在 x=2/4/5/6、y=0。中心距离平方 4、16、25、36，比较界 25，返回 `[A,B,C]`。相切 C 在列表，HP 与命中事实维持原值。 |
| S04-03 / AC02、AC03 | F=(1,0)、p/q=9/25、HURT_CIRCLE R=8。A–G 的中心依次为 (3,0)、(3,4)、(3,−4)、(3,5)、(0,0)、(20,0)、(−3,0)，按 A–G 分配序号。B/C 满足 `25×9 = 9×25`；D 为 `225 < 306`，G 投影为负，F 的 D=400 大于径向界 81；E 同心。返回 `[E,A,B,C]`，同心也没有 hit 或 HP 变化。 |
| S04-04 / AC02、AC05 | 固定 A=(−2,0)、B=(4,0)，用 S03 将来源从 (0,0) 提交至 (2,0)。初次 D 为 4、16，提交后为 16、4；最近依次 `[A,B]`、`[B,A]`；圆 R=2 依次 `[A]`、`[B]`；+X、p/q=1/2、HURT_CIRCLE R=2 依次 `[]`、`[B]`。首个位置提交前的格点间读同初次，提交后的同刻读用新位置。 |
| S04-05 / AC02、AC05 | A=(1,0)、B=(2,0)，自身、同阵营、非敌对、兄弟遭遇和独立实例敌方均在原点；独立实例的 Actor 复用 A 的本地序号。查最近、圆 R=3、+X 方向 p/q=1/2 且 HURT_CIRCLE R=3。三入口均先 `[A,B]`；用真实 M01 命中使 A 死亡但保留登记，首条事实观察及随后的查询均 `[B]`；移除仍活的 B 后均成功 `[]`。向接收世界显式传入兄弟或外部 Member 时三入口均返回 `{}`。检查两个实例，只有显式死亡与移除操作产生各自预期变更。 |
| S04-06 / AC02 | 留一个有效敌方，分别以 R=−1 查圆、F=(0,0) 查方向，均 `{}`。按 S04-05 的清空条件再查成功返回 `actor_ids=[]`，三次查询均无写入。 |

补充向量用于识别舍入、模式、活性与参数回归。

- **圆边与距离平局。** R=4，单候选 C=(5,0)，分别用来源 x=−2⁻⁶⁰、0、+2⁻⁶⁰（y=0）。精确距离依次为 5+2⁻⁶⁰、5、5−2⁻⁶⁰，结果依次为空、有 C、有 C。再从 (0,2⁻⁶⁰) 查 C，D=25+2⁻¹²⁰，应为空。最近排序用来源 (2⁻⁶⁰,0)，序号 2 在 (−5,0)、序号 10 在 (5,0)，应先 10；来源在 (0,0) 时才按 2、10。
- **方向边界。** 复用 S04-03 的方向和径向条件，分别取 (3,±y)，y=4−2⁻²²、4、4+2⁻²¹。代入 `225 ≥ 9(9+y²)`，两侧分别为内、边、外。从来源 (±2⁻⁶⁰,0) 另查 (3,4)，正偏移在角外，负偏移在角内，二者的普通浮点差都可能舍入为 3。另以 F=(10,0) 复查相同分类。F=(1,0)，R=8，p/q=−9/25，候选 (−3,±y) 在相同三个 y 上依次为外、边、内；+X 方向在钝角内。θ=0° 仅同向射线和同心，90° 接受 w=0 的两条边，180° 接受全部径向合格成员。
- **径向模式与数域。** A=(4,0)、B=(5,0)，F=(1,0)、p/q=1/1、R=4，CENTER 得 `[A]`，HURT_CIRCLE 得 `[A,B]`。零半径时，(0,0) 的 CENTER 可入，(1,0) 的半径 1 受击圆恰触点，也可入 HURT_CIRCLE。最大有限 binary64 半径包含测试图内所有活敌，将 R 置为最小正 binary64，CENTER 仅纳入同心而排除中心 (2⁻¹⁴⁹,0)；对后者的半径 1 受击圆，HURT_CIRCLE 应纳入。F=(2⁻¹⁴⁹,0) 接受并与 +X 同类，F=(2¹²⁷,0) 同样成立。覆盖 NaN/±Inf 半径和朝向、q=0、q<0、p 超域含 INT64_MIN、未知径向模式、空白阵营及空名单搭配非法参数，均拒绝；合法空名单成功为空。
- **撤销及返回所有权。** 假造、死去或移除后的来源，以及解绑重绑、重开世界前的旧 Member 均拒绝；真实新 Member 立即可用。候选解绑或退休后立即排除。裸取消期间和关闭后旧世界拒绝，兄弟世界继续工作。修改返回字典与 ID 数组后重查，原快照与原顺序保持。重复阵营及反序阵营名单无影响，检查大小写或空白差异按原值匹配。

## 验证分工与交付门禁

- **设计验证。** 在候选 diff 上检查本地链接、Markdown 范围、锁定子树和向量算式。独立只读 Reviewer 对照候选完整 SHA 与 MKit 正式基线 SHA，使用同一 Petbound 依据验证实际接口、向量和门禁，记录评审身份、结论及验证证据。候选含文档站 HTML 导航，按仓库规则运行完整 CI 对应检查。
- **MKit 实现验证。** 在 `test/unit/modules/test_combat_runtime.gd` 以真实 Simulation、Actor、Context、World 和格点回调跑全部通用向量，补公开方法的源码说明、生成 reference 和版本记录，按锁定引擎执行 `make check GODOT=<Godot>` 及 CI 的 `make forest-test`。测试将查询夹在前后两个观察点，比较世界快照、HP/dead、时钟与待办、命中/伤害/死亡事实及回执。用同种子对照组比较后续随机值与 ID，验证查询未推进随机流或序号。目标记录的前后对照归下游。格点/生命周期用真实提交与发布路径；独立 oracle 从实际精确输入计算预期，避免复用生产谓词。
- **Petbound 动态验证。** 待 MKit 实现正式交付、适用远端检查通过并精确同步 lock 后，在实际遭遇组合、`test_petbound_spatial_world.gd` 及项目 `make check` 中执行 S04-01–06。S04-04、05 固定引擎、平台、初态、种子及逻辑命令时刻和顺序，以实际 RealtimeDriver 1×、0.25× 及无界面手动 advance 各复跑单次、等分和不规则切分。每个外部命令区间保持相同逻辑边界；例如 10 ms 格点下用 30 ms、6×5 ms、3+16+11 ms 送同一区间，慢速按倍率换算墙钟。用预定格点/事实观察点取样，保留格点间及暂停检查点，不为取样改变推进切分。各轮先对照独立列表，再逐项比较逻辑时刻、完整 ID、空集或拒绝、HP、活性、已记录目标及事实；暂停不补进度，另一实例结果与其独立运行一致。S04-04 可在首个有效位移段设 200 单位/逻辑秒，10 ms 预期位移为 (2,0)；S04-05 的死亡和移除在各轮相同阶段提交。保存输入带、参数、种子、检查时刻与实际输出作为证据。
- **性能参考。** S01 §8 的代表性全系统参考为锁定版本、无界面 1 玩家 + 32 敌人、每 100 逻辑 ms 每敌一次最近/方向查询，按该节协议报告每 10 ms 格点 p95 2 ms、p99 4 ms 的参考目标与实测。完整场景测量归后续 S09；S04 实现可另列同规模查询实测、查询数和方法，供定位成本。依负责人 2026-12-06 标准，功能可正常使用且实测超时间目标不超过 1 秒时，性能项视为通过，记录目标与实测，无阻塞、P0/P1、修复或单独 Issue。超过 1 秒报告目标、实测、方法及建议，由 PM 决定推进；卡死、崩溃、超时失败和数据错误按功能缺陷处理，功能 AC 保持。
- **交付顺序。** 此文档候选由后续步骤完成独立评审及适用公共契约授权，经 ForgeRelay 门禁正式交付后才启动生产实现。新增入口与现有 API 兼容，当前使用方仍以锁定代码和生成 reference 为准。Petbound 同步、实际消费和 S04 Tracker 完成随相应后续交付推进。S05 依赖已交付且锁定的查询能力，判定身份、攻击形状、命中事实及显式结算另行设计与验证。
