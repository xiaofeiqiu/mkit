# 成员到指定点的闭圆与静态障碍查询

候选技术设计，待独立评审及正式交付。范围限于 Combat 模块的两个同步只读方法。本文不交付可调用的 API。

## 需求与现有能力

[Petbound WS1-M09-S02](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/4ba36d53577dcc33ac879b8d9eec7a5d8d17485d/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M09_S02_Technical_Design.md) §2–4、§6、§7 给出两个独立问题。S04 对采样点、标记和组锚检查距离，不检查墙。S05 在同一操作内还要判断到交互点的连线能否穿入墙内。分别支持 [M09](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/4ba36d53577dcc33ac879b8d9eec7a5d8d17485d/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M09_Dungeon_Objectives_And_Blessings.md) AC01、03 和 AC03–05 的空间部分。正半径及其大小关系、布局准入、发现记录、交互许可和失败处置归游戏层。

MKit main 核对点为 `1f95feb7197a865679f719c9c30ff99f5464b5fd`。上述下游版本锁定 `22427259639252179a8cffb70cbfa1fa6a48e56d`，下游副本与该锁定提交的 addon 子树均为 `ea3c65d11ddf636291300157798d9684d3563eac`，引擎为 `4.7.dev5.official.a8643700c`。两个 MKit 版本的选敌与运动精确算法相同，均缺少上述公开入口。

- [CombatWorld](https://github.com/xiaofeiqiu/mkit/blob/1f95feb7197a865679f719c9c30ff99f5464b5fd/addons/mkit/modules/combat/simulation/combat_world.gd) 的 `query_circle` 测其他成员的受击圆，`query_direction` 的 CENTER 仍只选成员。为点登记 Actor 会改写身份、成员和战斗候选。快照会复制整个世界，调用方还得重做资格和精度判断。
- `commit_motion` 按阻挡盒、地图边界和运动意图计算首次接触，终点刚好抵墙也可能受阻。投射物另有时间、目标和结束规则。这里仅需零宽线段是否进入任一矩形内部。
- 沿用[实例空间边界](../architecture.md)和世界私有几何。分开调用使大量距离检查无需遍历墙，检测遮挡也无需虚设半径。无需公开数值工具、暴露障碍身份、增加索引或维护第二份地图。

## 候选公开契约

受信组合层在当前 `CombatWorld` 上调用下列实例方法。所有几何量均为同一世界的逻辑坐标。

| 方法 | 成功结果的全部字段 |
| --- | --- |
| `query_point_range(source: Member, point: Vector2, radius: float) -> Dictionary` | `{"in_range": bool}`。已提交中心到点的距离小于或等于半径时为真。 |
| `query_segment_blocked(source: Member, point: Vector2) -> Dictionary` | `{"blocked": bool}`。从同一中心到点的闭线段与至少一个静态矩形的开内部有交集时为真。 |

1. 先核对本世界确切记录和活性，再用原 Member 对象查本世界的 Entry，复用 `eligible` 的 `_live`、`_eligible` 读条件。成员作用域须开放，Actor 仍绑定当前 Context 且存活。空、伪造、异世界、死亡、移除、解绑、退休或重新登记前的旧来源均拒绝。关闭、作用域取消或运行失效即拒绝，重开不能复活旧句柄。不得按 Actor ID 回查替代。
2. 点的两个分量须有限。允许重合、落在墙上或墙内、位于地图外。地图边界不充当静态障碍，不裁剪、吸附或修正点。半径接受所有有限非负 Godot float，含正负零。非有限点、非法半径或上述资格失败均返回空字典 `{}`，无障碍或点重合也先校验。类型错误沿用 GDScript 参数规则。
3. 合法的假值仍返回含唯一布尔字段的新字典。结果可修改、保留，不借出句柄或状态。两项独立，距离忽略遮挡，线段忽略距离上限。两者都忽略朝向、阵营、所有成员的受击圆和阻挡盒、飞行物。调用者需要两项时在同一无写入区间分别读取，先识别拒绝，不能把空字典当作圈外或畅通。
4. 取调用时的 `Entry.geometry.position`，初值为登记位置，之后取最近成功提交位置。暂停、格点分派、同步发布和推进完成回调中可读，按实际提交次序观察，不插值。死亡提交后首条通知中即拒绝该来源。只用读门禁，不调用输入准入谓词或其他外部回调，不要求运动提交、排空飞行或取得写权限。
5. 成功与拒绝均不改生命、登记、布局、运动、序号、时钟、任务、订阅、随机状态、在途记录或检查点，不发事实。没有跨调用状态，查询结果不给予后续操作资格。

## 精确判定与复用

以存储的 binary32 坐标和矩形分量、binary64 半径表示的精确实数为准。令中心为 C，点为 P，差为 Δ = P − C。两个向量分别解码后再相减。不能先做 Vector2 减法、取舍入的 Rect2.end、以浮点商判相等或用容差改变边界。

**闭圆**　比较 `Δx² + Δy² ≤ radius²`。复用 [target_geometry.gd](https://github.com/xiaofeiqiu/mkit/blob/1f95feb7197a865679f719c9c30ff99f5464b5fd/addons/mkit/modules/combat/simulation/target_geometry.gd) 的 `Components.difference`、`distance_squared()` 和 `Radius.contains(distance_squared, 0.0)`。坐标单位为 2⁻¹⁴⁹，平方单位为 2⁻²⁹⁸。按半径尾数与指数用 [Integer](https://github.com/xiaofeiqiu/mkit/blob/1f95feb7197a865679f719c9c30ff99f5464b5fd/addons/mkit/modules/combat/simulation/motion_integer.gd) 移位对齐。允许沿用 `certified_squared_order` 快速分离，结果为 0（含估值溢出或不确定）必须回到精确比较。有限半径即使浮点平方溢出或下溢仍有定义。

**线段**　对每个矩形独立求是否存在同一个 `t ∈ [0,1]`，使两轴均满足 `lo < C + tΔ < hi`。lo 取 position，hi 取 position 与 size 的精确和。沿边、仅触角或仅在终点接触外表面放行。穿角后入内、终点在内部及穿透后落在另一边上均阻挡。相邻障碍的共享边按各自开内部判断。

- Δ 分量为零时，该轴中心严格在两面之间才可继续，且不约束 t。其余轴以两面相对中心的偏移分别除以该轴 Δ，按大小取开区间。取所有下界和 0 的最大值 L，所有上界和 1 的最小值 U，恰在 `L < U` 时阻挡。开内部排除仅一点的相切。若端点严格在内部，连续性保证邻近也有内部点。重合时起点由登记与移动不变量保证在障碍内部之外。
- 在 [motion_sweep.gd](https://github.com/xiaofeiqiu/mkit/blob/1f95feb7197a865679f719c9c30ff99f5464b5fd/addons/mkit/modules/combat/simulation/motion_sweep.gd) 内复用 `_components`、`_faces` 和 `_obstacle`。半边长全零，按障碍生成面，位移取上述精确差，零轴意图为零。合法来源的中心在每个障碍内部之外，故任何可达内部区间的进入时刻均非负。`_obstacle` 已要求出口晚于入口，`Ratio.compare` 以正分母交叉乘比较。只接受有接触且精确进入时刻**严格小于 1** 的结果。不要走含地图的 `_sweep`、运动终点量化或 `Ratio.receipt`，两坐标的精确差不保证满足回执对单个 binary32 位移的假设。保留运动现有终点接触语义。

固定编码宽度下距离检查为常数成本，线段最多扫描所有静态障碍，命中即可停止。均不扫描成员列表。实际调用量和分配成本仍需在下游最大布局验证。

## 验收与交付

以下均按 Review + Verification，Manual Acceptance Required: No。设计验收 **PQ-D** 要求对上述两个基线复核公开缺口、读门禁和整数复用路径，按公式独立推导下表并检查导航、相对链接和差异范围。保留版本、静态检查及独立设计评审结论。下表为后续实现的自动验收，不能用设计评审代替。

使用真实 Simulation、CombatRuntime、Context、世界和已绑定活成员。除注明外，每组独立开 `Rect2(-8,-8,16,16)`，阻挡半边长均为 1/8，受击半径 1/2。距离组无墙，线段组默认墙为 `Rect2(0,0,1,1)`。逐项断言完整字典、字段类型和布尔值。极值用原始位模式构造并核对，预期不调用生产几何工具。

| AC | 输入和操作 | 独立预期 |
| --- | --- | --- |
| PQ-01 闭圆 | C=(0,0)，R=1，P 依次为 (0.5,0)、(1,0)、(1,2⁻²⁸)。再取 C=(−2⁻¹⁰⁰,0)，P=(1,0)。 | 依次真、真、假、假。第三项平方为 1+2⁻⁵⁶，第四项水平差为 1+2⁻¹⁰⁰，二者直接用 binary64 也可能误收。 |
| PQ-02 数值域 | C=(0,0)。R=±0 试重合和 (2⁻¹⁴⁹,0)。对后一点再用 R=2⁻¹⁰⁷⁴ 和 2⁻¹⁴⁹。对 (1,0) 用 1−2⁻⁵³，再对两个分量均为最大有限 binary32 的点用最大有限 binary64 半径。 | 零半径只收重合。后四次依次假、真、假、真。地图外有限点合法。 |
| PQ-03 边与端点 | 从 (−1,y) 到 (2,y)，y 取 0、2⁻¹⁰、1。交换 x/y 复跑。再从 (2,0.5) 到 (1,0.5)、(0.5,0.5)、(0,0.5) 和起点。 | 前三次假、真、假，换轴相同。反向四次假、真、真、假。 |
| PQ-04 角与舍入 | 从 (−1,1) 到 (1,−1)、(0,0)、(2⁻¹⁰⁰,0)，另从 (−1,−1) 到 (2,2)。再把墙改为 (2⁻¹⁰⁰,0,1,1)，从 (2,0.5) 到 (1,0.5)。 | 假、假、真、真、真。第三项在 `1/(1+2⁻¹⁰⁰) < t < 1` 内穿入。末项右面精确为 1+2⁻¹⁰⁰。 |
| PQ-05 独立性 | 从 (−1,0.5) 到 (2,0.5)，R=3 与 2。加墙 (4,4,1,1) 并逆序，再去掉全部墙，在路径上登记另一成员。另用默认墙和墙 (0,−1,1,1)，从 (−1,0) 到 (2,0)。 | 距离依次真、假，有墙均阻挡，重排不变。无墙时两个距离结果不变，均畅通。共边畅通。 |
| PQ-06 拒绝 | 无障碍世界分别传入点任一分量 NaN、±∞，重合点试半径 −1、NaN、±∞。两方法再试空、伪造、同号异实例、兄弟世界、移除重登、解绑重绑、退休、死亡首条通知、裸取消、故障及关闭重开前的来源。 | 每个适用方法均为 `{}`。同号对端仍可在本世界读取，新登记成功，旧来源始终拒绝。 |
| PQ-07 提交顺序 | C=(−1,−1)，P=(2,1)，R=3。暂停、恢复，在 10 ms 格点内先提交同一成员重复两行的批次，再成功向右移动 (2,0)。比较格点前、失败后、成功后及推进完成回调，按 [10] 和 [3,7] ms 分段重复。 | 原位置距离平方 13，线段在 x=0.5 后进入墙。提交前及失败后两项为假、真。成功后平方 5，线段 x≥1，两项为真、假。暂停与分段不影响读数。 |
| PQ-08 无副作用 | 同种子两局，一局插入成功、失败和暂停重查，篡改返回字典。比较世界快照、生命、时钟与待办、ID 和随机流、谓词调用及事件计数，再按相同输入提交运动并排空同一路径的在途投射物。 | 重查取得原值，查询前后各项相等，无新增回调或事实。两局下一次取号、随机数、运动回执与飞行结束事实按局部身份和值一致。 |

实现须接入 `test/unit/modules` 的 GUT 入口 `make ut-modules`。[test_combat_runtime.gd](https://github.com/xiaofeiqiu/mkit/blob/1f95feb7197a865679f719c9c30ff99f5464b5fd/test/unit/modules/test_combat_runtime.gd) 的 `test_s04_exact_target_oracle_fixtures`、`test_s04_04_target_reads_follow_committed_motion`、`test_s04_05_target_reads_use_current_life_and_exact_world_membership`、`test_s03_v3_simultaneous_faces` 和 `test_s03_v5_exact_face_and_grazing` 可作现有行为回归，尚未覆盖新入口。保留各 AC 输入、实际输出、断言和锁定引擎下 `make check`、`make forest-test` 结果。

按[技术设计流程](README.md)及适用授权独立评审、批准并合入正式基线后另行实施。按 [0.x 兼容约定](../compatibility.md) 增量发布，保留选敌、移动、飞行及存档格式，无迁移。实施交付同步源码 `##`、`make docs-api`、架构说明、调用示例与 CHANGELOG，按已交付范围归档本设计。上游实现通过独立评审、正式交付并核实适用 CI 后，下游再同步精确版本及 lock，按 S02 §7 V1、V3 验证真实发现、激活及交互。
