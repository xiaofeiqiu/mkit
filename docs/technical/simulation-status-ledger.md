# WS1-M03-S02 模拟时间状态台账 StatusLedger（候选）

在战斗模拟模块新增一个纯值的 `StatusLedger`。它按调用方给出的整数逻辑毫秒记录状态实例，按 `(target_key, status_id, source_key)` 归并，执行四种叠层规则，并按确定顺序逐个交出周期触发和到期事件。台账不持有时钟，不读帧 delta，也不执行任何效果；伤害、治疗和属性修饰由下游在拿到事件后自行结算。

| 任务项 | 本次交付 |
| --- | --- |
| Task ID / Objective | WS1-M03-S02。冻结上游 `StatusLedger` 的公共契约、数据模型、失败语义、快照格式与验收向量，供 Petbound M03-S05 的状态运行时消费。 |
| Scope / Complexity | 本设计只新增本文件并在[索引](README.md#当前独立设计)登记，不写生产代码。后续实现限于 `addons/mkit/modules/combat/simulation/` 下一个新脚本、一个单元测试文件及正式文档。Complexity：Medium，风险集中在同刻顺序、相位保留、整体拒绝和快照校验。 |
| Recommended Model / Recommended Reasoning Effort | 实现沿用 M03 Milestone S02 行：Codex GPT-6.2 Astra / High（不低于 Sol High）。独立 Code Review 使用不同于实现方的会话，推荐另一组模型、High。 |
| Technical Design Required / Design Requirement Rationale | Yes。新增公共 API，并确定时间、确定性、失败与持久化（快照）语义，按 [AGENTS.md](https://github.com/xiaofeiqiu/mkit/blob/421ca1ee87e1c3214507cc976f54cc2b93942962/AGENTS.md) 与本目录工作流须先独立设计。 |
| Dependencies | Petbound WS1-M03-S01 已交付设计（`0e94a4c7c218a26c4b9e1935faa8451860b17ae7`）。MKit 基线 `421ca1ee87e1c3214507cc976f54cc2b93942962`。不依赖其他未交付能力。 |
| Acceptance Criteria / Validation Plan | 下文 SL-AC01–SL-AC08 与 L01–L15 向量，关联 Petbound M03-AC04、M03-AC05（机制前置）。Manual Acceptance Required: No；按 Review + Verification 验收。 |

## 1. 依据与现状

**基线。** MKit main `421ca1ee87e1c3214507cc976f54cc2b93942962`，与 Petbound `petbound/mkit.lock` 一致。消费要求来自 Petbound master `0e94a4c` 的 [WS1-M03-S01 技术设计](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/0e94a4c7c218a26c4b9e1935faa8451860b17ae7/docs/v2/project-management/ws1-systems-engineering/technical/WS1_M03_S01_Technical_Design.md)：§2.3 消费要求，§5.2 叠层语义，§5.4 结束原因，§5.5 防递归，§8 V04；以及 [M03 Milestone S02](https://github.com/xiaofeiqiu/petbound-idle-rpg/blob/0e94a4c7c218a26c4b9e1935faa8451860b17ae7/docs/v2/project-management/ws1-systems-engineering/milestones/WS1_M03_Ability_And_Status_Runtime.md) 一节。本文只引用这些消费要求；Petbound 的产品规则（D-M03-05/07/08/09/12 等）不由本文批准，也不进入 MKit。

**现有实现。** `modules/combat/status_effects/` 的 `StatusEffectController` 是 Node 组件：`_process(delta)` 递减秒制时长；`active_statuses` 以 status id 为键，同一状态只能有一个实例，因此 `StackRule.INDEPENDENT_STACKS` 虽有枚举却无法实现；`StatusEffectInstance.setup` 用 `Time.get_ticks_usec()` 生成实例 ID，不可复现；tick 与效果执行耦合在 `GameEffect` 上。它属于帧时间域，无法在 Simulation 的逻辑格点中确定性推进。

**复用与缺口。** 可复用的只有叠层规则的概念。帧时间控制器、`ContentDefinition` 资源、`GameEffect` 执行与 `StatsComponent` 接入都不适用：模拟路径要求值语义、整数时间、实例可并存和可复现身份。`SimulationClock`、`CombatRuntime` 和 `CombatWorld` 不提供状态台账。缺口就是一个与游戏规则无关、无 Node、按调用方时刻推进的状态容器。

**备选方案。**

| 方案 | 结论 |
| --- | --- |
| A. 改造 `StatusEffectController` 读取逻辑时钟 | 不采用。它与 Node、EntityRoot、`StatsComponent`、存档组和 `GameEffect` 深度绑定，改造会让同一类在两个时间域间二选一，还要先修复实例键模型。 |
| B. 台账注册 `SimulationClock` 任务，到期时回调 | 不采用。回调引入重入与执行顺序问题，也与 Petbound 只在 `_dispatch_spatial` 格点阶段推进的所有权冲突。 |
| **C. 纯值台账，调用方传入时刻、逐个出队事件** | **采用**。台账只管理身份、层数、时长与相位；何时推进、事件如何执行、执行顺序在哪一阶段都由调用方决定。无回调就无递归。 |

## 2. 位置、边界与依赖

- **位置与命名。** `addons/mkit/modules/combat/simulation/status_ledger.gd`，`class_name StatusLedger`，`extends RefCounted`，附带受跟踪的 `.uid`。单元测试为 `test/unit/modules/test_status_ledger.gd`（GUT，经 `make ut-modules` 运行）。
- **依赖方向。** 只使用 GDScript 内建类型。不引用 Node、场景树、`Engine`、`Time`、`OS`、随机数、`Callable`、Signal、`ServiceRegistry`/`Mkit` 门面、`Simulation`、`CombatRuntime` 或 `CombatWorld`。不注册服务、不发事件、不改模块清单，因此 `make layering`、`make modules-check` 的结论不变。
- **不改动。** `StatusEffectController`、`StatusEffectDefinition`、`StatusEffectInstance`、`AbilityController`、`ActionService` 及其测试不改。是否把 Node 控制器迁移到台账由 MKit 另立任务决定，不是 Petbound M03 的前置。
- **不包含游戏规则。** 台账不知道伤害、治疗、属性修饰、标签、来源死亡政策或作用域关闭。`payload` 是不透明的值，台账只校验其可值拷贝并原样返回。效果执行、结束原因映射（如 Petbound 的 `target_dead`、`source_dead`、`world_closed`）、触发链限制与效果预算都属于下游。
- **时间所有权。** 台账不读时钟。调用方以整数逻辑毫秒调用 `apply(now_ms, …)` 和 `next_due(through_ms)`；台账只保存一个单调的时间游标，用于拒绝时间倒退。暂停、切分和驱动方式对台账不可见。
- **并发与重入。** 台账没有回调、信号或外部调用，任一公共方法在返回前完成全部工作，不存在重入路径。它不是线程安全的；与 Simulation 其他状态一样由单一 owner 在同一线程调用。

## 3. 公共契约

### 3.1 常量、枚举与构造

```gdscript
class_name StatusLedger
extends RefCounted

enum StackRule { REFRESH = 0, ADD_STACK = 1, REPLACE = 2, INDEPENDENT = 3 }

const SNAPSHOT_FORMAT := 1
const MAX_MS := 4611686018427387903        # 2^62 - 1
const MAX_CAPACITY := 1048576              # 2^20
const MAX_STACKS := 2147483647             # 2^31 - 1
const MAX_PAYLOAD_DEPTH := 16

static func create(capacity: Variant) -> StatusLedger
static func restore(snapshot: Variant) -> StatusLedger
func apply(now_ms: Variant, target_key: Variant, source_key: Variant, spec: Variant, stacks: Variant = 1) -> Dictionary
func next_due(through_ms: Variant) -> Dictionary
func remove_instance(instance_id: Variant) -> Dictionary
func remove_target(target_key: Variant) -> Dictionary
func remove_source(source_key: Variant) -> Dictionary
func clear() -> Dictionary
func read_target(target_key: Variant) -> Array
func size() -> int
func snapshot() -> Dictionary
```

- 枚举数值是公共契约的一部分，快照按数值保存，后续不得重排。只有这四种规则；其他数值一律拒绝，不预留扩展点。
- **参数以 Variant 接收。** GDScript 的类型化 `int` 参数会把 `float` 隐式转换，`Dictionary` 参数遇到 `null` 会触发脚本错误；两者都会绕过"非法输入整体拒绝"。因此入口按 `typeof` 精确校验：时刻、时长、层数与容量必须是 `TYPE_INT`，键与 ID 必须是 `TYPE_STRING`（`StringName` 也拒绝），规格与快照必须是 `TYPE_DICTIONARY`。
- `create(capacity)`：`capacity` 为 `[1, MAX_CAPACITY]` 内的整数时返回空台账（游标 0，下一个序号 1），否则返回 `null`。`capacity` 是同时存活的实例总数上限。
- 直接 `StatusLedger.new()` 不属于契约；为避免出现未定义状态，它得到容量 0 的空台账，任何会新增实例的 `apply` 都以 `capacity_exceeded` 拒绝。
- `restore(snapshot)` 见 §3.7；非法时返回 `null`，不影响任何已有台账。

### 3.2 规格、实例与键

**规格 `spec`** 是恰好含以下六个键的 Dictionary，多键或缺键都拒绝：

| 键 | 类型与合法域 |
| --- | --- |
| `status_id` | 非空 String |
| `duration_ms` | int，`1 ≤ duration_ms ≤ MAX_MS` |
| `period_ms` | int，`0` 表示无周期；否则 `1 ≤ period_ms ≤ duration_ms` |
| `stack_rule` | int，`StackRule` 的四个值之一 |
| `max_stacks` | int，`1 ≤ max_stacks ≤ MAX_STACKS` |
| `payload` | 值负载，见下 |

**`payload` 合法域。** 递归只允许：`null`、bool、int、有限 float、String、未类型化 Array、键全为 String 的未类型化 Dictionary；容器嵌套深度不超过 `MAX_PAYLOAD_DEPTH`（自引用容器因此必然被拒）。Object、Callable、StringName、Vector、Packed 数组、NaN 与 ±INF 都拒绝。台账在接收时深拷贝，在每次返回时再深拷贝，调用方修改传入或返回的值都不影响台账。payload 相等采用**类型严格**的结构比较：同一 Variant 类型、Array 按顺序、Dictionary 按键集合与对应值（与插入顺序无关），标量用 `==`。因此 `1` 与 `1.0` 不相等。

**实例行**（所有返回值中的实例都是这种 Dictionary 的独立副本）：

| 字段 | 含义 |
| --- | --- |
| `instance_id` | `"status_N"`，N 为十进制正整数序号，无前导零 |
| `target_key`、`source_key` | 施加时的键（非空 String） |
| `status_id`、`duration_ms`、`period_ms`、`stack_rule`、`max_stacks`、`payload` | 该实例当前采用的规格副本 |
| `stacks` | 当前层数，`1 ≤ stacks ≤ max_stacks`；`INDEPENDENT` 恒为 1 |
| `applied_ms` | 实例创建时刻；刷新和加层不改变它 |
| `expires_ms` | 到期时刻 |
| `next_tick_ms` | 下一相位点；`period_ms = 0` 时为 `-1` |
| `tick_count` | 已交出的周期触发次数 |

**相位不变量。** `period_ms > 0` 时，`next_tick_ms = applied_ms + (tick_count + 1) × period_ms`。相位点只在交出一次触发时前进，从不跳过。只有 `next_tick_ms ≤ expires_ms` 时该实例才有待触发事件。所以 REFRESH 或 ADD_STACK 延长了到期时刻后，原相位上的下一个点会重新成为待触发（见 L12）。

**归并键**为 `(target_key, status_id, source_key)`；不同来源各自独立。同一键下的实例必须使用相同的 `stack_rule` 与 `max_stacks`。

**实例序号。** 台账内的计数器从 1 开始，每创建一个实例（包括 REPLACE 的新实例）加 1，不复用，`clear` 也不重置，并随快照导出。所有遍历和返回顺序只取决于序号，不依赖 Dictionary 的哈希或插入顺序。`next_ordinal` 已等于 `MAX_MS` 时，新增实例以 `ordinal_exhausted` 拒绝，因此可用序号上限为 `MAX_MS − 1`。

### 3.3 `apply`

`apply(now_ms, target_key, source_key, spec, stacks := 1)` 对键 `(target_key, spec.status_id, source_key)` 施加一次状态。

**前置条件**（任一不满足即整体拒绝，见 §3.6）：

1. `0 ≤ now_ms`、`now_ms + duration_ms ≤ MAX_MS`，且 `now_ms ≥` 时间游标。
2. 不存在 `due_ms < now_ms`（严格早于本刻）的未出队事件。早于本刻的触发与到期在逻辑上已经发生，必须先由 `next_due` 交出，才能在本刻改变台账；否则对一个早已到期的实例施加 REFRESH 会错误地复活它。`due_ms = now_ms` 的同刻事件**不**阻止施加：S01 §3.2 在同一格点先排空投射物（第 2 步，命中即按 `on_hit_status` 施加，S01 §4.4），后出队台账事件（第 3.2 步），所以同刻施加先于同刻出队是下游已批准的合法顺序。同刻的语义见下文"未出队同刻事件"。
3. `stacks` 为 int，`1 ≤ stacks ≤ max_stacks`；规则为 `INDEPENDENT` 时必须为 1。
4. 键冲突检查见下文 `spec_conflict`。
5. 施加后的存活实例数不超过容量。

**语义**（T 为 `now_ms`，D 为 `duration_ms`，P 为 `period_ms`）：

| 规则 | 键下无实例 | 键下已有实例 |
| --- | --- | --- |
| 任意 | 新实例：新 ID，`stacks`，`applied_ms = T`，`expires_ms = T + D`，`next_tick_ms = T + P`（P = 0 时为 −1），`tick_count = 0`。结果 `created` | — |
| `REFRESH` | 同上 | 同一实例：`expires_ms = T + D`，层数、`applied_ms`、`next_tick_ms`、`tick_count` 不变。结果 `refreshed` |
| `ADD_STACK` | 同上 | 同一实例：`stacks = min(stacks_old + stacks, max_stacks)`，`expires_ms = T + D`，相位不变。层数增加时结果 `stacked`；已在上限时只刷新时长，结果 `refreshed` |
| `REPLACE` | 同上 | 旧实例以 `replaced` 结束；新实例按新规格创建，相位从 T 重新计算。结果 `replaced` |
| `INDEPENDENT` | 同上 | 总是新实例。若键下已有 `max_stacks` 个实例，序号最小者以 `capacity_replaced` 结束。结果 `created` |

**规格冲突（`spec_conflict`）。** 键下已有实例时：`stack_rule` 或 `max_stacks` 与已有实例不同即拒绝。REFRESH 与 ADD_STACK 会原地修改已有实例，所以还要求 `duration_ms`、`period_ms` 与 `payload` 都和已有实例相同。REPLACE 与 INDEPENDENT 的新实例采用本次规格。拒绝而不是静默选用某一份规格，是为了避免同一实例在两份定义之间漂移。

REFRESH 与 ADD_STACK 在时长相同、`T ≥` 上次施加时刻的前提下，`T + D` 不会早于原到期时刻，所以刷新从不缩短剩余时长。

**未出队同刻事件。** 台账按调用顺序生效：`due_ms = T` 但尚未出队的事件只是实例当前状态的一部分，`apply(T)` 直接作用于该状态，事件按施加后的状态决定是否仍存在（L15）。

- REFRESH / ADD_STACK：实例仍存活。待触发的 T 相位点保留，稍后出队时携带施加后的层数；`expires_ms = T` 的到期被新的 `T + D` 取代，不再出队。
- REPLACE / INDEPENDENT 满额替换：被结束的实例连同其 T 时刻尚未出队的触发与到期一起消失，与 `remove_*` 相同。`ended` 行保留 `next_tick_ms`、`expires_ms` 与 `tick_count`，调用方可据此看到被取代的待处理事件。新实例的首个事件不早于 `T + P`（无周期时为 `T + D`），不会在本刻出队。
- 其他键在 T 的未出队事件不受影响，之后照常按 §3.4 的顺序出队。

**返回**（接受时）：

```
{ "result": "created" | "stacked" | "refreshed" | "replaced",
  "instance": <施加后的实例行>,
  "ended": [<被结束的实例行，附加 "reason": "replaced" | "capacity_replaced">] }
```

`ended` 至多一行，没有时为空数组。接受后游标设为 `now_ms`。

### 3.4 `next_due`

`next_due(through_ms)` 每次弹出一个 `due_ms ≤ through_ms` 的最早事件。`through_ms` 须为 `[0, MAX_MS]` 内的 int，且 `≥` 游标；接受后游标设为 `through_ms`（即使没有事件）。

**全局顺序**为 `(due_ms, kind, 序号)` 的字典序，其中 `kind` 中 `tick` 先于 `expire`。因此同一毫秒内，所有实例的周期触发都先于所有到期；同类事件按实例序号升序。到期时刻恰为相位点时，该次触发先交出，随后才是到期。不足一个周期的尾段不补触发。

**返回：**

- 无事件：空 Dictionary `{}`。
- 周期触发：`{"result": "tick", "due_ms": d, "tick_index": k, "instance": <触发后的行>}`。`tick_index` 从 1 开始，等于触发后的 `tick_count`；行里的 `stacks` 是触发时的层数，`next_tick_ms` 已前进一个周期。
- 到期：`{"result": "expired", "due_ms": d, "instance": <结束时的行>}`。实例随之移除。

同一毫秒重复调用 `next_due` 不会重复交出已出队的事件。由于台账不回调，调用方可以在本刻出队之前或两次 `next_due` 之间调用 `apply(T)` 与 `remove_*`，结果只取决于调用顺序；被结束实例尚未出队的事件随之消失（§3.3"未出队同刻事件"）。

### 3.5 移除、清空与读取

- `remove_instance(instance_id)`、`remove_target(target_key)`、`remove_source(source_key)`、`clear()` 返回 `{"result": "removed", "removed": [<行>…]}`，行按序号升序，不带 `reason`。下游按自己的语义（如 `target_dead`、`world_closed`）解释。
- 参数须为非空 String，否则拒绝；键或 ID 不存在时返回空的 `removed`，不算错误。
- 移除不检查、不改变时间游标，也不要求先排空事件。这满足 S01 §3.2 的生命周期清扫在事件出队之前执行，以及在出队过程中目标死亡后立即清除。
- `remove_instance` 不在 S01 §2.3 的操作清单中，但 S01 §5.4 的 `source_dead` 行要求"只结束带周期效果的实例，纯属性修饰实例保留"。只有 `remove_source` 做不到这种按实例的选择；以 payload 过滤属于下游规则，不能进入台账。最小正确做法是：下游用 `read_target`/`snapshot` 选出实例，再逐个移除。
- `read_target(target_key)` 返回该目标当前全部实例行的副本，按序号升序；非法参数返回空数组。`size()` 返回存活实例数。二者都不改变状态。

### 3.6 失败与整体拒绝

拒绝返回 `{"result": "rejected", "reason": <code>}`。被拒调用不改变任何状态：实例、层数、时长、相位、待出队事件、序号计数器与时间游标都保持原值，下一次成功创建取得的 ID 与拒绝前预期的一致。实现须先完成全部校验与候选计算，再一次提交。

检查顺序固定如下，出现多个问题时报告第一个：

| 顺序 | reason | 条件 |
| --- | --- | --- |
| 1 | `invalid_time` | 时刻不是 int、为负、超出 `MAX_MS`，或 `now_ms + duration_ms > MAX_MS`（在规格可读后检查） |
| 2 | `time_regressed` | 时刻小于游标 |
| 3 | `invalid_key` | 键或 ID 不是非空 String |
| 4 | `invalid_spec` | 规格不是 Dictionary，键集合不对，或 `status_id`、`duration_ms`、`period_ms`、`max_stacks` 不合法 |
| 5 | `unsupported_stack_rule` | `stack_rule` 不是 int 或不在四个值内 |
| 6 | `invalid_payload` | payload 超出合法域 |
| 7 | `invalid_stacks` | `stacks` 不是 int，越界，或 INDEPENDENT 时不为 1 |
| 8 | `due_pending` | 存在 `due_ms < now_ms` 的未出队事件 |
| 9 | `spec_conflict` | 见 §3.3 |
| 10 | `capacity_exceeded` | 施加后存活实例数超过容量 |
| 11 | `ordinal_exhausted` | 需要新序号但 `next_ordinal` 已等于 `MAX_MS` |

`invalid_time` 中依赖 `duration_ms` 的上界检查在规格通过第 4 项后执行，仍报告 `invalid_time`。`next_due` 只适用第 1、2 项；移除操作只适用第 3 项。

### 3.7 快照与恢复

`snapshot()` 返回独立的值副本：

```
{ "format": 1, "capacity": int, "now_ms": int, "next_ordinal": int,
  "instances": [<实例行>…] }     # 按序号严格升序
```

`restore(snapshot)` 校验以下全部条件后返回一个新台账，否则返回 `null`：

- 顶层与每行的键集合完全相等，类型精确（int 字段不接受 float）；`format == SNAPSHOT_FORMAT`。
- `1 ≤ capacity ≤ MAX_CAPACITY`，`0 ≤ now_ms ≤ MAX_MS`，`1 ≤ next_ordinal ≤ MAX_MS`，实例数 ≤ `capacity`。
- 每行 ID 合乎 `status_N` 格式，序号严格递增且都小于 `next_ordinal`；规格字段与 payload 满足 §3.2；`stacks` 满足 §3.3 第 3 条。
- 时间：`0 ≤ applied_ms ≤ now_ms`；`applied_ms + duration_ms ≤ expires_ms ≤ now_ms + duration_ms`；REPLACE 与 INDEPENDENT 从不刷新，所以要求 `expires_ms = applied_ms + duration_ms`。
- 相位：`period_ms = 0` 时 `next_tick_ms = -1` 且 `tick_count = 0`；否则 `tick_count ≥ 0`，`tick_count × period_ms ≤ expires_ms − applied_ms`（先用除法检查以免溢出），`applied_ms + tick_count × period_ms ≤ now_ms`，且满足相位不变量。
- 键：REFRESH、ADD_STACK、REPLACE 每键至多一个实例；INDEPENDENT 键内实例数 ≤ `max_stacks`；同键实例的 `stack_rule`、`max_stacks` 相同。

快照允许包含 `due_ms ≤ now_ms` 的未出队事件，因为它可能在一次排空的中途被读取。恢复后的台账与原台账在后续相同调用序列下的全部返回值逐项相等，且 `restore(s).snapshot()` 与 `s` 相等。快照只含 null、bool、int、float、String、Array、Dictionary；持久化（Petbound M12）须选用保留 int 与 float 区别的编码（如 `var_to_bytes`），JSON 会把 int 读回为 float，导致恢复被拒。

### 3.8 确定性与复杂度

- **确定性。** 相同的 `create`/`restore` 输入与相同的调用序列，得到逐项相等的返回值与快照。台账不读取时间、随机数、实例地址或哈希顺序。
- **复杂度（规范性要求）。** 每个实例在一个按 `(due_ms, kind, 序号)` 排序的索引最小堆中恰有一项，即它的下一事件：若 `period_ms > 0` 且 `next_tick_ms ≤ expires_ms` 则为该触发，否则为到期。`apply`、`next_due` 与 `remove_instance` 为 O(log n + k)，k 为 INDEPENDENT 键内实例数（≤ `max_stacks`）；`remove_target`、`remove_source` 为 O(m log n)，m 为被移除数；`read_target` 为 O(m)；`snapshot`、`restore` 为 O(n log n) 加 payload 大小。实现须维护按键、按目标、按来源的索引，不得在每次调用时扫描全部实例。不得使用随写入无界增长的惰性失效堆。
- **内存。** 与存活实例数和 payload 大小成正比，受 `capacity` 约束。

**性能参考目标**（不是硬门槛；按 Product Owner 2026-12-06 的容差，实测超出不超过 1 秒判通过，Reviewer 不得据此给出 Blocking Finding）：在锁定引擎的 headless 单元测试中，容量 4096、常驻 1024 个实例（各一半 ADD_STACK 周期 250 ms 与 INDEPENDENT 周期 100 ms），以 10 ms 步长推进 60 000 ms，每步先排空再施加 4 次。整段总耗时参考目标 ≤ 2 秒；结束时对 1024 个实例执行一次 `snapshot` + `restore`，参考目标 ≤ 0.2 秒。测试记录实测值，只断言最终快照与独立计算的实例数和计数器一致，不以耗时断言失败。Petbound 的代表性负载（约 40 个实例）预算由 M03-S07 按其 §10 协议统一测量。

## 4. 下游接缝（Petbound，只作说明）

- `target_key`、`source_key` 传 M01 Actor ID；`instance_id` 直接作为状态事实与 `status:<instance_id>` 修饰来源的身份。
- S01 §3.2 第 3.2 步为循环 `next_due(now)` 直到返回 `{}`；`tick` 事件携带结算所需的 `stacks` 与 `tick_index`；`expired` 对应 `status_ended` 的 `expired`。
- 第 2 步投射物命中附加的状态在第 3.2 步之前施加，适用 §3.3"未出队同刻事件"：同键 REFRESH / ADD_STACK 使本刻到期的实例延续，本刻触发按新层数结算；REPLACE 或 INDEPENDENT 满额替换会取消被替换实例在本刻尚未出队的触发与到期。这是按 S01 调用顺序得到的机制结果；若 Petbound 认为与 D-M03-07 的产品意图不符，由下游调整调用阶段，不需要改变台账契约。
- `apply` 的 `ended` 对应 `replaced` / `capacity_replaced`；`remove_target`、`remove_instance`、`clear` 的结果由下游映射为 `target_dead`、`source_dead`、`world_closed` 等原因。
- 格点倍数校验、来源与目标存活、效果执行、修饰提交与预算都在 Petbound。台账只要求非负整数毫秒。
- `read_state().world.statuses` 可直接由 `snapshot().instances` 投影得到。

## 5. 验收标准

| AC | 前置 / 操作 | 可观察的通过标准 | 证据 |
| --- | --- | --- | --- |
| SL-AC01 契约与边界 | 实现候选 | 唯一新增生产脚本为 `status_ledger.gd`（及 `.uid`）；签名、枚举数值、常量、返回结构与本文一致；不引用 §2 列出的禁用依赖；`status_effects/`、`abilities/`、`actions/` 无差异 | 静态 diff 审查；`make layering`、`make modules-check` |
| SL-AC02 叠层与相位 | L01–L04、L12 | 每个返回值与表中独立期望逐项相等 | GUT 断言 |
| SL-AC03 同刻排序与出队 | L05、L11、L15 | 事件序列与期望完全相同；重复出队无新事件 | GUT 断言 |
| SL-AC04 归并、移除与清空 | L06、L07 | 结果与顺序同期望；序号不复用 | GUT 断言 |
| SL-AC05 整体拒绝 | L08、L09 | 每种非法输入返回期望 reason；拒绝前后 `snapshot()` 相等，且之后首个成功创建的 ID 等于期望；外部修改不影响台账 | GUT 断言 |
| SL-AC06 快照、恢复与确定性 | L10、L13 | 往返相等；恢复后续跑与原台账逐项相等；每种篡改都返回 `null` | GUT 断言 |
| SL-AC07 文档与 reference | 实现候选 | 公共成员都有 `##` 注释；`make docs-api` 生成页包含 `StatusLedger`；`make docs-check` 通过；CHANGELOG 与 Architecture 已更新；本设计按 §7 退出活动索引 | `make check` 输出与 diff |
| SL-AC08 回归与参考性能 | 实现候选 | `make check` 全部通过（锁定 Godot）；L14 记录实测耗时 | `make check` 日志；CI |

## 6. 测试向量与独立期望

以下期望由本文按 §3 语义手算得出，实施时以字面值写入测试，不从实现回读。每个向量（及其中的"另测""对照"）都使用新建台账，除特别说明外为 `create(8)`；键写作 `(目标, 状态, 来源)`，`sN` 表示 `"status_N"`，"排空至 t" 表示循环 `next_due(t)` 直到 `{}`。事件写作 `t:类别 sN#tick_index(stacks)`。

**L01 REFRESH 与相位保留。** 规格 R：REFRESH，D 600，P 200，max 1，payload `{"heal": 3}`。

- `apply(100,"P","regen","P",R)` → `created`，s1：stacks 1，applied 100，expires 700，next_tick 300，tick_count 0。
- `next_due(250)` → `{}`；之后 `apply(240, …)` → `time_regressed`。
- 排空至 300 → `300:tick s1#1(1)`，行 next_tick 500；再次 `next_due(300)` → `{}`。
- `apply(400, 同键, R)` → `refreshed`，s1 不变 ID，expires 1000，next_tick 500，tick_count 1，`ended` 为空。
- 排空至 1000 → `500:tick s1#2`、`700:tick s1#3`、`900:tick s1#4`、`1000:expired s1`。触发 4 次，与 Petbound V04"刷新"的 12 点治疗（4 × 3）一致。

**L02 ADD_STACK、上限与相位。** 规格 B：ADD_STACK，D 1000，P 250，max 3。键 (E, burn, P)。

| 调用 | 返回 | 行 |
| --- | --- | --- |
| `apply(100,…,1)` | created s1 | stacks 1，expires 1100，next_tick 350 |
| 排空至 300 → `{}`；`apply(300,…,1)` | stacked | stacks 2，expires 1300，next_tick 350 |
| 排空至 500 → `350:tick s1#1(2)`；`apply(500,…,1)` | stacked | stacks 3，expires 1500 |
| 排空至 700 → `600:tick s1#2(3)`；`apply(700,…,1)` | refreshed | stacks 3，expires 1700 |
| 排空至 2000 | `850:tick #3(3)`、`1100:tick #4(3)`、`1350:tick #5(3)`、`1600:tick #6(3)`、`1700:expired s1` | 1850 > 1700，无第 7 次 |

触发层数之和 2 + 3 × 5 = 17，乘每层 2 点即 Petbound V04 的 34。另测：`apply(0,…,2)` 得 stacks 2，再 `apply(0,…,2)` 得 `stacked`、stacks 3（截断到上限）；`apply(0,…,4)` → `invalid_stacks`。

**L03 REPLACE 与对照。** 规格 C：REPLACE，D 500，P 100，max 1。

- `apply(100)` → created s1（expires 600，next 200）。排空至 250 → `200:tick s1#1`。
- `apply(250)` → `replaced`，`ended = [s1 + reason "replaced"]`（tick_count 1，expires 600），instance s2：applied 250，expires 750，next_tick 350。
- 排空至 1000 → `350/450/550/650/750:tick s2#1–#5`，然后 `750:expired s2`。共 6 次触发。
- **对照**：在另一台账上把规则换成 REFRESH，按相同时刻调用 → 250 处 `refreshed`，s1 expires 750，相位保持；排空得 `200`（已出）、`300/400/500/600/700:tick`，`750:expired`，下一相位 800 > 750。两种规则次数相同而时刻不同，证明 REPLACE 重置相位、REFRESH 保留相位。

**L04 INDEPENDENT 与容量替换。** 规格 I：INDEPENDENT，D 400，P 100，max 2。

- `apply(100)` → created s1（expires 500）。排空至 200 → `200:tick s1#1`。
- `apply(200)` → created s2（expires 600，next 300）。排空至 300 → `300:tick s1#2`、`300:tick s2#1`。
- `apply(300)` → created s3（expires 700，next 400），`ended = [s1 + "capacity_replaced"]`（tick_count 2）。
- 排空至 1000 → `400:tick s2#2`、`400:tick s3#1`、`500:tick s2#3`、`500:tick s3#2`、`600:tick s2#4`、`600:tick s3#3`、`600:expired s2`、`700:tick s3#4`、`700:expired s3`。
- 触发总数 2 + 4 + 4 = 10，与 Petbound V04"独立计时"一致。另测：`apply(…, I, 2)` → `invalid_stacks`。

**L05 同刻全局排序。** 在 t 0 依次施加 s1 = (B, burn, P) REFRESH D 200 P 100；s2 = (A, slow, P) REFRESH D 200 P 0；s3 = (A, burn, Q) REFRESH D 200 P 200。

- 排空至 199 → 仅 `100:tick s1#1`。
- 排空至 200 → `200:tick s1#2`、`200:tick s3#1`、`200:expired s1`、`200:expired s2`、`200:expired s3`。
- 这证明：同刻触发先于到期，跨实例也如此；同类按序号，而不按目标键的字典序（"A" < "B" 但 s1 在前）；`now_ms = 0` 合法；无周期实例只有到期事件。

**L06 归并键。** 规格 B（L02）。`apply(0,"E","burn","P")` → s1；`apply(0,"E","burn","Q")` → created s2（来源不同，不归并）；`apply(0,"F","burn","P")` → created s3；`apply(0,"E","burn","P")` → stacked s1（stacks 2）。`read_target("E")` → [s1, s2]。

**L07 移除与清空。** 规格 R′：REFRESH，D 200，P 0，max 1。t 0 依次施加 s1 (E,a,P)、s2 (F,a,P)、s3 (E,b,Q)、s4 (F,b,Q)。

- `remove_target("E")` → removed [s1, s3]；`remove_source("Q")` → [s4]；`remove_target("Z")` → []；`remove_instance("status_9")` → []；`remove_target("")` → `invalid_key`；`clear()` → [s2]；`clear()` → []。
- 随后 `apply(0,"E","a","P",R′)` → created **s5**（序号不复用，clear 不重置）。
- 未排空移除：新台账在 t 0 施加 s1 (E,a,P)（R′，expires 200），`next_due(150)` → `{}`，`remove_target("E")` → [s1]，`next_due(300)` → `{}`，`size()` 为 0。出队途中移除：L05 布置下排空至 199，再调用 `next_due(200)` 得 `200:tick s1#2`，此时 `remove_target("A")` → [s2, s3]，继续排空只剩 `200:expired s1`。

**L08 整体拒绝。** 每条从同一布置开始：`L = create(2)`，`apply(100,"E","x","P",R)`（L01 的 R，得 s1），`next_due(100)`。对每条非法调用断言 reason，断言前后 `snapshot()` 相等，然后执行一次合法的 `apply(100,"F","y","P",R)`，断言得到 **s2**。

| 非法调用 | reason |
| --- | --- |
| `apply(-1, …)`；`apply(100.0, …)`；`apply(MAX_MS − 599, …, R)` | `invalid_time` |
| `apply(99, …)`；`next_due(99)` | `time_regressed` |
| 目标为 `""`、`&"E"`、`1`；来源为 `""` | `invalid_key` |
| spec 为 `null`；缺 `payload`；多出 `"tags"`；`status_id` 为 `""`；`duration_ms` 为 0、−1、`600.0`；`period_ms` 为 −1、601；`max_stacks` 为 0 | `invalid_spec` |
| `stack_rule` 为 4、−1、`"REFRESH"` | `unsupported_stack_rule` |
| payload 含 Node、RefCounted、Callable、`NAN`、`INF`、`&"s"`、`Vector2.ZERO`、`{1: 2}`、类型化 `Array[int]`、自引用 Array、17 层嵌套 | `invalid_payload` |
| `stacks` 为 0、2（max 1）、`1.0` | `invalid_stacks` |
| 新台账在 100 施加 R 后不排空，`apply(500, 其他键)`（300 处触发严格早于 500 且未出队） | `due_pending` |
| `apply(100,"E","x","P", R 但 duration 700)`；R 但 payload `{"heal": 3.0}`；R 但 `stack_rule = ADD_STACK` | `spec_conflict` |
| 先加 s2（合法）使容量满，再 `apply(100,"G","z","P",R)`；本条的后续检查改为 `remove_instance("status_2")` 后合法创建得到 **s3** | `capacity_exceeded` |

容量边界的正例：容量已满时，对已有 REPLACE 键再次施加、对满额 INDEPENDENT 键再施加，都因净数量不变而被接受。`create(0)`、`create(-1)`、`create(MAX_CAPACITY + 1)`、`create(1.0)`、`create(null)` 返回 `null`；`create(MAX_CAPACITY)` 成功。

**L09 值隔离。** 施加后修改传入的 `spec.payload` 及其内层 Array；修改 `apply` 返回行、`read_target` 行与 `snapshot()` 中的 payload 和标量。之后 `snapshot()` 与修改前取得的深拷贝相等。

**L10 快照、恢复与确定性。** 脚本 S：把 L02 全部调用与 L04 的调用（改用另一目标键）按时刻合并执行，再穿插一次 `remove_source` 和一次 `remove_instance`，在 L02 的 `apply(500)` 之后、尚未排空 600 前取快照 X。

- `restore(X).snapshot() == X`。
- A 继续执行 S 剩余调用；`restore(X)` 得到 B，执行同样剩余调用。每次返回值逐项相等，最终快照相等。
- 两个新台账从头执行 S，所有返回与快照逐项相等。
- 在排空中途（L04 布置下 600 的第一个事件出队后）取快照，`restore` 成功，后续出队序列与原台账相同。

**L11 边界。** P = D：`apply(0, D 100, P 100)` → 排空至 100 得 `100:tick #1`、`100:expired`。P = 0：只有 `expired`。`apply(MAX_MS − 600, …, R)` 成功（expires = MAX_MS）；排空至 `MAX_MS` 得 3 次触发与到期，无溢出。`next_due(MAX_MS + 1)` → `invalid_time`。

**L12 相位越过到期后恢复。** 规格：REFRESH，D 150，P 100。`apply(0)` → s1（expires 150）。排空至 120 → `100:tick s1#1`，此时 next_tick 200 > 150，无待触发。`apply(120)` → refreshed，expires 270。排空至 400 → `200:tick s1#2`、`270:expired s1`。

**L13 恢复拒绝。** 从 L10 的 X 出发，每条篡改一处，`restore` 均返回 `null`：format 为 2；多/缺顶层或行键；`capacity` 为 0 或小于实例数；`now_ms` 为 float；`next_ordinal` 不大于最大序号；两行同 ID；行乱序；ID 为 `"status_01"`、`"s1"`；REFRESH 键出现两个实例；INDEPENDENT 键超过 `max_stacks`；同键 `max_stacks` 不同；`stacks` 超过上限；INDEPENDENT 行 `stacks` 为 2；`next_tick_ms` 偏离相位不变量；`applied_ms > now_ms`；`expires_ms > now_ms + duration_ms`；REPLACE 行 `expires_ms ≠ applied_ms + duration_ms`；`period_ms = 0` 而 `tick_count = 1`；payload 含 Object。每次调用后原台账快照不变。

**L14 参考性能。** 按 §3.8 的负载执行。断言最终存活实例数与 `next_ordinal` 等于脚本独立推算的值，记录总耗时与 snapshot/restore 耗时；不以耗时失败。

**L15 未出队同刻事件上的施加。** 每条在 T = 200 处施加之前都**不**调用 `next_due(200)`，模拟 S01 第 2 步先于第 3.2 步。

- **a REFRESH。** 规格 D 200、P 100。`apply(0)` → s1（expires 200）。排空至 100 → `100:tick s1#1`。`apply(200, 同键)` → `refreshed`，expires 400，next_tick 200，tick_count 1。排空至 400 → `200:tick s1#2`、`300:tick #3`、`400:tick #4`、`400:expired s1`；原定 200 的到期不出现。
- **b ADD_STACK。** 规格 max 3、D 300、P 100。`apply(0,1)` → s1。排空至 100 → `100:tick s1#1(1)`。`apply(200,1)` → `stacked`，stacks 2，expires 500。排空至 500 → `200:tick s1#2(2)`、`300:tick #3(2)`、`400:tick #4(2)`、`500:tick #5(2)`、`500:expired s1`。本刻触发携带施加后的层数。
- **c REPLACE。** 规格 D 300、P 100。`apply(0)` → s1。排空至 100 → `100:tick s1#1`。`apply(200)` → `replaced`，`ended = [s1 + "replaced"]`，其中 tick_count 1、next_tick_ms 200、expires_ms 300；instance s2：applied 200，expires 500，next_tick 300。`next_due(200)` → `{}`（s1 在 200 的触发已随替换消失）。排空至 500 → `300/400/500:tick s2#1–#3`、`500:expired s2`。
- **d INDEPENDENT 满额。** 规格 max 1、D 200、P 0。`apply(0)` → s1（expires 200）。`apply(200)` → `created` s2（expires 400），`ended = [s1 + "capacity_replaced"]`。`next_due(200)` → `{}`；排空至 400 → `400:expired s2`。
- **e 其他键与严格早于。** 规格 REFRESH、D 200、P 100。`apply(0,"E","x","P")` → s1；排空至 100 → `100:tick s1#1`。`apply(200,"E","y","P")` → `created` s2（next_tick 300），s1 不受影响；排空至 200 → `200:tick s1#2`、`200:expired s1`。此时 s2 在 300 的触发未出队，`apply(400,"F","x","P")` → `due_pending`，前后快照相等；`apply(300,"F","x","P")` → `created` s3。

## 7. 实施拆分与交付顺序

本设计的实现仍使用 Task ID **WS1-M03-S02**（Implementation，Manual Acceptance Required: No），单一候选交付：

1. **设计门禁。** 本文作为普通技术设计经独立 Design Review PASS，并按 AGENTS.md 的本地交付流程进入 MKit main 后，才开始生产实现。新增公共入口若被 PM 判定需要负责人的公共契约决定，按正式规范另行取得，不以本候选代替。
2. **MKit 实现**（一个候选，一次独立 Code Review）：
   - 新增 `status_ledger.gd`（含 `##` 注释）与 `.uid`；新增 `test_status_ledger.gd` 与 `.uid`，覆盖 L01–L15。
   - Architecture 的战斗模拟段落增加一段 StatusLedger 的边界说明；`CHANGELOG.md` 的 Unreleased 增加 WS1-M03-S02 条目（新增 API，非 breaking）；运行 `make docs-api` 提交生成的 reference。
   - 按[本目录生命周期](README.md#生命周期与批准证据)，正式契约归档后把本设计从活动索引和目录移除。
   - 在锁定 Godot 上运行 `make check` 与 `make forest-test`；独立 Code Review 依据本文 §5、§6 核对测试的实际断言与覆盖。
   - 交付后由 Delivery Guard 推送并核对远程 CI。
3. **Petbound 同步**（属于同一 Task ID 的下游部分，Petbound 仓库执行）：上游实现提交进入 MKit main 且远程 CI 通过后，把 `petbound/addons/mkit/` 副本同步到该精确提交，更新 `mkit.lock`，逐文件核验副本，运行 Petbound `make check`。Petbound 不直接编辑副本。在此之前，Petbound M03-S05 不得开始使用台账的正式实现；S03 可与本任务并行。
4. **不在范围内**：Node `StatusEffectController` 的迁移或 `INDEPENDENT_STACKS` 修复、任何效果执行、作用域清理政策、持久化编码（M12）。

## 8. 验证与批准状态

本候选只新增本文并修改索引一行，属于 docs-only 变更。验证方式：核对本地链接与锚点，`git diff --stat` 只含这两个文件，运行 `python3 tools/check_docs_sync.py`；不涉及生成 reference 与 GUT。L01–L15 的数值由设计方手算，Reviewer 须按 §3 独立复算。

本文是候选设计，Reviewed SHA 与批准记录以独立 Design Review 和交付记录为准。批准前，`StatusLedger` 不是 MKit 当前能力；批准后、实现交付前也不是。
