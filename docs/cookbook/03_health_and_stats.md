# Recipe 03：血量 / 属性 / 伤害 / 死亡  ·  难度 ★★☆  ·  预计 25 分钟

## 本篇结束后，你的项目新增了什么

玩家有血量（`HealthComponent`）和属性（`StatsComponent`），可以受到伤害。血量归零时触发死亡。控制台打印伤害数值和 `entity_died` 事件。

## 前置

- 需完成：[Recipe 02](02_player_entity.md)（玩家实体场景树已建好）
- 通过 [Recipe 01 方式 B](01_bootstrap.md#步骤-2创建-bootstrap-场景) 组合 `combat`，显式绑定伤害策略、伤害类型及命名随机流。参见 [伤害计算](../pipeline.md#p1-7damage-resolution)。
- 用到的概念：[concepts.md — 模型 1：标准管线](../concepts.md#模型-1标准管线时序图)（Effect → CombatService 段）

## 你负责 / mkit 负责

| 你写的 | mkit 处理的 |
|--------|------------|
| 在 `Components/` 下添加 `StatsComponent` 节点，配置 `base_stats` | 属性修改器合并计算（flat / percent / override）|
| 在 `Components/` 下添加 `HealthComponent` 节点，设 `current_hp` | 从 `StatsComponent.get_stat_value("max_hp")` 读上限；死亡后 `die()` |
| 创建 `DealDamageEffect` 资源，配置 `base_amount` | 通过 `EntityContract` 查找 `HealthComponent`，调用 `CombatService.resolve()` 计算最终伤害 |
| 用 `EffectService.execute(effect, ctx)` 触发伤害 | 将有效属性交给游戏的伤害策略，应用成功结果并广播 `damage_applied` 事件 |
| 通过 `EventService.domain_event_emitted` 监听 `entity_died`，处理死亡逻辑 | 广播 `entity_died` 事件 |

治疗返回 requested 和 actual，满血时 actual 为零。场景节点上限降低时将 HP 夹至新上限，提高时保留当前 HP。伤害显示读取 DamageResult.actual_amount；final_amount 为策略计算量。

## 本篇路径

### Minimal path：已有目标节点，直接改血或执行 effect

1. 先按步骤 1 在 `PlayerEntity/Components/` 下加 `StatsComponent` 和 `HealthComponent`，并把 `max_hp` / `current_hp` 设成 `100`。
2. 做治疗、脚本扣血或调试时，写一个临时函数直接取组件：

```gdscript
func heal_player(player: Node) -> void:
    var health := EntityContract.get_component(player, "HealthComponent") as HealthComponent
    if health != null:
        health.heal(25.0, player)
```

3. 要走伤害结算时，把 `res://data/effects/test_damage_10.tres` 拖到脚本的 `damage_effect` 导出字段。
4. 按键触发时执行：

```gdscript
var ctx := GameplayContext.from_nodes(player, player)
Mkit.effects().execute(damage_effect, ctx)
```

5. 看到玩家 HP 减少、`damage_applied` 事件出现，就完成了本篇 minimal path。

### Standard path：伤害来自输入或 AI 命令

1. 不要在输入脚本里直接扣目标 HP；输入脚本只发送 `attack` 或 `cast_ability` 命令给玩家自己的 `CommandReceiver`。
2. 在 `Idle` / `Move` state 的 `handle_command()` 里判断是否允许攻击。
3. 允许时，临时项目可以直接执行上面的 `DealDamageEffect`；正式攻击时继续到 Recipe 04，把伤害放到攻击 action / hitbox 命中后触发。
4. 验证方式：按攻击键时 state 日志出现，HP 变化发生在 state 或后续 action 中，而不是输入脚本中。

### Advanced path：本篇不启动 action

1. 如果你只是在测试数值、治疗、陷阱伤害或脚本事件，停在 Minimal path。
2. 如果攻击需要前摇、命中窗口、取消或恢复时间，不要在本篇临时拼 `_process()` 计时器。
3. 继续到 [Recipe 04](04_attack_action.md)，在那里新建 `Attack` state 和 `TimedAttackAction`，由 `ActionService` 每帧推进。

## 步骤

### 步骤 1：在玩家场景树中添加组件

在 `PlayerEntity/Components/` 下添加两个节点：

**StatsComponent（附加内置脚本 `StatsComponent`）**

在 Inspector 中修改 `base_stats`（Dictionary）：
```
max_hp         = 100.0
attack_power   = 15.0
defense        = 2.0
move_speed     = 160.0
```

**HealthComponent（附加内置脚本 `HealthComponent`）**

- `current_hp` = `100.0`
- `destroy_on_death` = `false`（死亡后保留节点，由游戏逻辑处理）

确认场景树：
```
PlayerEntity  (EntityRoot)
├── EntityIdentity
│   └── Root
│       ├── Idle
│       └── Move
├── CommandReceiver
├── Components/
│   ├── StatsComponent    ← 新增
│   └── HealthComponent   ← 新增
├── Controllers/
└── Presentation/
```

### 步骤 2：创建 DealDamageEffect 资源

在编辑器 → New Resource → `DealDamageEffect`，保存为 `res://data/effects/test_damage_10.tres`：

- `effect_id` = `"test_damage_10"`
- `base_amount` = `10.0`
- `damage_type` = `"physical"`
- `can_crit` = `true`

### 步骤 3：用代码触发伤害（测试用）

在主场景或玩家控制器中添加一个测试触发，按 Space 对玩家造成伤害：

```gdscript
# res://game/debug/damage_tester.gd
extends Node

var _effect_svc: EffectService = null
var _event_svc: EventService = null
var _player: Node = null

@export var damage_effect: DealDamageEffect = null  # 拖入 test_damage_10.tres


func _ready() -> void:
    _effect_svc = Mkit.effects()
    _event_svc = Mkit.events()

    if _event_svc != null:
        _event_svc.domain_event_emitted.connect(_on_domain_event)

    # 拿到玩家节点（按实际场景结构调整）
    _player = get_tree().get_first_node_in_group("player")


func _process(_delta: float) -> void:
    if Input.is_action_just_pressed("ui_accept") and _player != null:
        _deal_test_damage()


func _deal_test_damage() -> void:
    if _effect_svc == null or damage_effect == null or _player == null:
        return
    var ctx := GameplayContext.new()
    ctx.source = _player          # 攻击来源（测试用自伤）
    ctx.target = _player          # 受击目标
    var result := _effect_svc.execute(damage_effect, ctx)
    if not result.success:
        print("Damage failed: %s" % result.failure_reason)


func _on_domain_event(event: DomainEvent) -> void:
    match event.event_type:
        CombatEvents.DAMAGE_APPLIED:
            print("Damage applied: actual=%.1f crit=%s" % [event.payload.actual_amount, event.payload.critical])
        CombatEvents.ENTITY_DIED:
            print("Entity died: %s" % event.source_id)
```

将 `DamageTester` 挂到主场景并将 `damage_effect` 属性拖入资源文件。

### 步骤 4：让玩家加入 "player" group

在玩家实体场景根节点 Inspector → Groups → 添加 `"player"`，供 `get_first_node_in_group("player")` 定位。

### 步骤 5：（可选）让死亡状态可见

在 `PlayerIdleState` 或监听 `HealthComponent.died` 信号：

```gdscript
# 在玩家实体场景的 _ready 中
func _ready() -> void:
    var health := EntityContract.get_component(self, "HealthComponent") as HealthComponent
    if health != null:
        health.died.connect(_on_player_died)


func _on_player_died(_entity: Node) -> void:
    # 切到死亡状态、播放动画、显示 Game Over 等
    var sm := EntityContract.get_state_machine(self)
    if sm != null:
        sm.transition_to("Root/Dead")  # Recipe 04+ 再加 Dead 状态
```

## 运行验证

使用 Recipe 01 的策略，按 Space 键触发伤害。每次结算的伤害值为 10，暴击时为 20，HP 归零时打印死亡事件。下面是可能的输出：

```
Damage applied: final=10.0 crit=false
Damage applied: final=20.0 crit=true
...
Entity died: player_12345
```

在 Remote 调试器可查看 `HealthComponent.current_hp` 的实时变化。

## 字段参考

### StatsComponent

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `base_stats` | Dictionary = {} | 装配时显式声明基础属性；运行时 getter 返回独立快照，不可直接改写。`max_<资源id>` 仍由 ResourcePoolComponent 消费 | 装配时配置；运行时用 `set_base_batch()` |
| `stat_definitions` | Array[StatDefinition] = [] | 非空时为完整属性目录，空时 base_stats 的 key 显式声明必需、无界属性 | 需要必需/默认值及上下限策略时配置 |

### HealthComponent

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `current_hp` | float = 100.0 | 当前生命值；`_ready` 时被夹到 `max_hp`（来自 StatsComponent，无则 100）以内 | 见步骤 1 |
| `destroy_on_death` | bool = false | 死亡时是否自动 `queue_free()` 拥有者实体。敌人通常 `true`（掉落/事件已在释放前广播）；玩家保持 `false`，由游戏逻辑接管死亡演出（步骤 5）| 敌人实体设 `true`（[Recipe 06](06_ai_enemy.md)）|

### StatDefinition（属性目录与合法域）

将完整 `StatDefinition` 目录显式交给 `StatsComponent.stat_definitions`，或在无节点代码中调用 `StatBlock.configure(definitions, initial_values)`。未知 id、缺失必需值、无效域及越界基础值均拒绝。`query(id)` 返回 status/reason/value；仅成功有 value。

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `stat_id` | String = "" | 稳定 id，对应 `base_stats` 的 key | 必填 |
| `display_name` | String = "" | UI 显示名 | 做属性面板时填 |
| `required` | bool = true | 必需属性须显式提供初值 | 根据游戏目录配置 |
| `default_value` | float = NAN | 可省略属性必须显式设置有限且在域内的默认值 | required=false 时必填 |
| `min_value` / `max_value` | float = -INF / INF | 有界端须有限；±INF 为无界标记 | 根据游戏合法域配置 |
| `min_inclusive` / `max_inclusive` | bool = true | 有界端是否闭合，区间必须非空 | 开端不接受端点值 |
| `min_policy` / `max_policy` | BoundaryPolicy = REJECT | 有效值越界 REJECT 或闭端 CLAMP；基础值与默认值一律严格校验 | 开端必须 REJECT |
| `is_percent` | bool = false | 是否按百分比**显示**（0.05 → "5%"）；只影响 UI 约定，不改变数值计算 | `crit_chance`、`cooldown_reduction` 等设 `true` |

### StatModifierDefinition（buff / 装备改属性的最小单元）

挂在 `StatusEffectDefinition.stat_modifiers`（[Recipe 12](12_status_effects.md)）或装备上，由 `StatsComponent.replace_source(source_id, modifiers)` 作为完整来源参与计算：

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `modifier_id` | String = "" | 在同一 source_id + stat_id 内的稳定非空 id；不同来源可拥有同名 modifier | 必填 |
| `stat_id` | String = "" | 修改哪个属性（`base_stats` 的 key）| 必填 |
| `operation` | enum = FLAT_ADD | 运算类型，6 个取值（计算顺序固定，见下）：<br>`FLAT_ADD` — 加法：所有 FLAT_ADD 先求和加到基础值<br>`PERCENT_ADD` — 加法百分比：所有 PERCENT_ADD 求和后 `×(1 + 总和)`（0.1 = +10%，两个 0.1 = +20%）<br>`PERCENT_MULTIPLY` — 乘法百分比：逐个连乘（两个 1.1 = ×1.21）<br>`OVERRIDE` — 无视前面全部计算直接覆盖为 value（多个 OVERRIDE 时最大排序 key 生效）<br>`CLAMP_MIN` / `CLAMP_MAX` — 最后把结果夹到下限/上限（多个时取最严格的）<br>完整公式：`(base + ΣFLAT) × (1 + ΣPERCENT_ADD) × ΠPERCENT_MULTIPLY → OVERRIDE → 来源 CLAMP → 定义域策略` | buff 加攻用 FLAT_ADD；"伤害提高 20%" 用 PERCENT_ADD；"虚弱：攻击减半" 用 PERCENT_MULTIPLY(0.5) |
| `value` | float = 0.0 | 有限数值；PERCENT_MULTIPLY 是非负倍率（1.2 而非 0.2）| 必填 |
| `priority` | int = 0 | 固定 `(priority, source_id, modifier_id)` 升序，最大 key 的 OVERRIDE 胜；所有聚合均按该序保证浮点确定性 | 需要明确顺序时配置 |
| `tags` | Array[String] = [] | 标签；供查询/事件过滤，mkit 不做规则判定 | 一般留空 |

> `StatModifierDefinition` 是静态定义；`StatModifier` 的 source、modifier、stat 三元组唯一。`replace_source` 替换整个来源，`remove_source` 只清除该来源；`apply_batch` 可同时更改基础值和多个完整来源。中间非有限值、重复 key、非法因子、来源夹取与定义域冲突均拒绝整批，已缓存值保持不变。查询不会排序或改写存储。状态效果到期由实际 scene controller 移除其来源，StatBlock 不计时。

**倍率下溢**。按上述顺序从 1 开始累乘 `PERCENT_MULTIPLY`，再把累计倍率乘到加法与百分比加成的结果上。这两步中的任一次乘法，若两个操作数都非零而乘积舍入为正零或负零，`validate_batch` 和 `apply_batch` 都返回 `REJECTED`，原因为 `multiply_underflow`。例如先后施加 1075 个 0.5，第 1074 次仍得到可表示的非零次正规数，第 1075 次就会拒绝。后续显式零、覆盖或夹取都无法挽救已发生的下溢。合法的显式零、加法抵消、百分比加成步骤本身产生的零仍按原定义域处理。

移除来源也要检查返回值。若剩余倍率会使乘积下溢，原来源保留，可在同一个 `apply_batch` 中联合替换或移除相关来源。拒绝时不改变基础值、来源、缓存与 HP，也不发出 `stat_changed`。升级前应检查旧内容和存档，重建这类倍率的实体属性组会拒绝恢复。确实需要零时，在定义域允许的前提下显式使用零倍率。

### Simulation 属性批次的临时条件

对已绑定的 Actor，如果本次批次要求某个属性的最终有效值落在指定范围内，用 `CombatContext.apply_stats_in_ranges`。例如，`x` 当前基础值为 1，来源 A 加 3，来源 B 乘 0.5。只允许零或闭区间 [1, 4] 时，单撤 A 会得到 0.5。下面第一次调用返回 `REJECTED` 和 `effective_value_outside_ranges`，A 仍在。第二次一起撤下 A、B，得到 1，返回 `COMMITTED`。

```gdscript
var allowed := [[0.0, 0.0], [1.0, 4.0]]
var single := context.apply_stats_in_ranges(actor, {}, {"A": []}, "x", allowed)
var both := context.apply_stats_in_ranges(actor, {}, {"A": [], "B": []}, "x", allowed)
```

属性名用已声明的 String。闭区间用非空 Array，每项是两个有限 float 组成的 Array，左端不得大于右端。允许单点、任意顺序和重叠，所有项都须合法。比较使用精确的 binary64，正负零相等。该入口只接受原版 `StatDefinition` 和 `StatModifier` 脚本，包括其他操作留下的定义和修饰。调用方串行执行，在发布前保持输入不变。条件仅用于本次调用，不影响普通 `apply_stats`。

即使该属性没变或整个批次没有变化，也要满足条件。有效值已计入所有保留来源、覆盖、夹取与定义域策略。原批次错误优先，例如允许零仍不能通过 `multiply_underflow`。拒绝和 `NO_CHANGE` 均不分配操作 ID，也不发布事实。若生命上限变化，按顺序交付返回的 [health_changed 回执](../event_payloads.md#simulation-实例战斗事实)。`ACCEPTED_FAILED` 表示属性和 HP 已提交，交付已接受的回执后在安全边界关闭 Runtime，不要重试。

### 只读检查属性批次

如果需要在写入前做决定，可以把同一批基础值和完整来源传给 [CombatContext](../generated/html/classes/CombatContext.html) 的查询方法。沿用上例，在撤下任何来源之前，比较两个条件。

```gdscript
var remove_a := {"A": []}
var plain := context.validate_stats(actor, {}, remove_a)
var limited := context.validate_stats_in_ranges(actor, {}, remove_a, "x", [[0.0, 0.0], [1.0, 4.0]])
```

假设写入窗口开放、操作号充足且定义域允许 0.5，`plain.status` 为 `ADMISSIBLE`。0.5 落在两个区间之间，`limited.status` 为 `REJECTED`，`limited.reason` 为 `effective_value_outside_ranges`。两次查询后 A 和 B 都在，x 仍为 2。

| status | 含义 |
|---|---|
| `REJECTED` | 当前条件下拒绝，`reason` 给出首个原因。 |
| `NO_CHANGE` | 允许操作，基础值和来源都没变，无需操作号。 |
| `ADMISSIBLE` | 允许操作，基础值或来源有变化，操作号可用。即使新增来源只乘 1，也可能属于这种情况。 |

每次返回独立字典，`receipts` 都是新的空数组，只有拒绝时才有 `reason`。两项查询都要求使用原版 `StatDefinition` 和 `StatModifier`。检查范围包括本次输入和所有已存定义与修饰，即使打算删除旧来源也会检查。普通写入仍支持子类，因此 `validate_stats` 返回 `unsupported_stat_script` 时，不能推断 `apply_stats` 也会拒绝。

两项查询都要求精确绑定的 Actor 和可写的 Runtime。暂停或执行普通定时任务时可以查询。在同一 Runtime 的结算期间、事件发布中和时钟推进完成回调内，即使换一个 Context 也会拒绝。请串行调用，返回前保持输入稳定。查询不预留操作号，也不预测发布能否成功。后续写入会重新检查当时的输入和绑定，仍须处理实际结果及回执。

### 预览区间属性批次

要同时检查最终属性和生命值，用 `CombatContext.project_stats_in_ranges`。输入、准入条件和首个拒绝原因与 `validate_stats_in_ranges` 相同。假设生命上限用 `cap` 表示，闭下界为 1 且采用 CLAMP，当前 HP 为 10，另有属性 `x` 为 2。两项都没有其他修饰。可以这样预览上限减少 20 的结果。

```gdscript
var reduction := StatModifier.new()
reduction.stat_id = "cap"
reduction.source_id = "adjustment"
reduction.modifier_id = "reduce"
reduction.operation = StatModifierDefinition.Operation.FLAT_ADD
reduction.value = -20.0
var sources := {"adjustment": [reduction]}
var allowed := [[0.0, 0.0], [1.0, 4.0]]
var preview := context.project_stats_in_ranges(actor, {}, sources, "x", allowed)
if preview.status == "REJECTED":
    print(preview.reason)
else:
    print(preview.before.max_hp, " -> ", preview.after.max_hp)
    print(preview.after.current_hp, preview.after.stats.x, preview.max_lower_clamped)
```

上限基础值为 21 或 20 时，预览的上限与 HP 都降到 1，x 仍为 2。前者恰好达到下界，`max_lower_clamped` 为 false。后者由定义域下界抬到 1，标记为 true。来源的 CLAMP_MIN 抬高覆盖后的数值也会设置该标记。即使上限读数前后相同，本批仍可能触发钳制。未重算上限、仅向下夹取、仅 HP 收缩或其他属性触发钳制时均为 false。

`ADMISSIBLE` 和 `NO_CHANGE` 都返回独立的 `before`、`after` 读数，字段与 `read_actor` 一致。两份读数包含所有有效属性和实际 HP，保留浮点数的原始位。拒绝时只返回状态、原因和空回执。预览不提交或预留操作号。若要确认后写入，请在独占窗口用原输入重新预览并核对读数，再调用 `apply_stats_in_ranges`，按实际返回状态处理回执，包括发布失败时的已接受前缀。

### ResourcePoolComponent

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `starting_values` | Dictionary = {} | 资源池**当前值**初值表，如 `{"mana": 50.0}`。上限不在这里配——来自 StatsComponent 的 `max_<资源id>` stat；不写的资源默认满值开局。它是技能 `cost_type` 的扣费来源（[Recipe 05](05_ability.md) 步骤 3 完整演示）| 半蓝/空怒气开局时填 |

## 常见错误

| 现象 | 原因 | 修复 |
|------|------|------|
| `DealDamageEffect` 执行失败，原因 `no_health_component` | `EntityContract` 找不到目标的 `HealthComponent` | 确认目标在 `EntityRoot` 下，且默认布局中存在 `Components/HealthComponent` |
| 伤害计算被拒绝 | 策略、类型、命名流或输入无效 | 查阅 `DamageResult.reason` 或 effect 的 `failure_reason` |
| 伤害为 0 | `DamageResult.was_evaded = true`、base_amount = 0 或防御抵消 | 检查 `DealDamageEffect.base_amount`、目标 `evade_chance` / `defense` 和 `DamageResult.trace` |
| `entity_died` 未触发 | `HealthComponent.die()` 未被调用 | 确认 HP 确实降到 0；`die()` 内部有 `dead` 标记防止重复触发 |
| `EventService` 为 null | Bootstrap 未运行 | 确认 Bootstrap 场景是第一个场景 |
| 伤害一直相同，无暴击 | `StatsComponent` 中 `crit_chance` = 0 | 在 `base_stats` 里设 `"crit_chance": 0.3` |

## 延伸阅读

- [HealthComponent ref](../generated/html/classes/HealthComponent.html)
- [StatsComponent ref](../generated/html/classes/StatsComponent.html)
- [DealDamageEffect ref](../generated/html/classes/DealDamageEffect.html)
- [GameplayContext ref](../generated/html/classes/GameplayContext.html) — source / target / tags / payload
- [EffectService ref](../generated/html/classes/EffectService.html) — execute / execute_many / trace
- [pipeline.md — Damage Resolution](../pipeline.md#p1-7damage-resolution) — 伤害结算完整时序
