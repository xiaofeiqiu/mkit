# Recipe 10：任务接受 / 推进 / 完成  ·  难度 ★★★  ·  预计 25 分钟

## 本篇结束后，你的项目新增了什么

对话里多了一个"我来帮忙"选项，点它就**接下一个任务**（击杀 3 只野兽）。之后你每杀一只敌人，任务目标自动 +1——不用写任何推进代码，`QuestService` 监听领域事件自动计数。集满 3 只后任务自动完成并发放奖励（永久 +攻击力）。

## 前置

- 需完成：[Recipe 09](09_npc_dialogue.md)（对话选项可挂 effect）、[Recipe 07](07_room.md)（有会死的敌人）
- 用到的概念：[concepts.md — 模型 1：标准管线](../concepts.md#模型-1标准管线时序图)（事件驱动）

## 你负责 / mkit 负责

| 你写的 | mkit 处理的 |
|--------|------------|
| 创建 `QuestDefinition` (.tres)：目标 + 奖励 | `QuestService` 注册、校验、按 id 查询 |
| 在对话选项挂 `AcceptQuestEffect` | `accept_quest()` 校验前置/条件，创建 `QuestState`，发 `quest_accepted` |
| 把目标的 `event_type` 对准某个领域事件 | `QuestService` 通过 `EventService.ANY_EVENT` 订阅领域事件，自动匹配并推进目标 |
| （可选）监听 `quest_completed` / `quest_turned_in` 做 UI | 目标集满后自动完成；`auto_complete` 时自动上交并跑 `reward_effects` |

## 本篇路径

### Minimal path：剧情或测试直接接任务

1. 先按步骤 1 创建 `res://data/quests/cull_beasts.tres`，并加入 `ResourceDatabase.resources`。
2. 在测试脚本里拿到 `player` 和发任务的 `npc`，构造上下文：

```gdscript
var ctx := GameplayContext.from_nodes(player, npc)
```

3. 直接接任务：

```gdscript
if not Mkit.quest().accept_quest("quest.cull_beasts", ctx):
    push_warning("接任务失败：检查 quest id、前置条件或是否已接")
```

4. 如果 `auto_complete = false` 且你要测试交付，完成目标后再调用：

```gdscript
Mkit.quest().turn_in_quest("quest.cull_beasts", ctx)
```

5. 看到 `quest_accepted` / `quest_turned_in` 事件或奖励效果执行，说明任务资源本身可用。

### Standard path：任务由对话、战斗和事件推进

1. 在 Recipe 09 的 `elder_intro.tres` 里新增“我来帮忙”选项，并把 `AcceptQuestEffect(quest_id="quest.cull_beasts")` 放进该选项的 `effects`。
2. 玩家对话时点击该选项，`DialogueService` 执行 effect，`QuestService.accept_quest(...)` 创建任务状态。
3. 敌人死亡时不要手动推进任务；`HealthComponent.die(killer)` 发出死亡事件，`QuestService` 会合成并匹配 `"enemy_killed"`。
4. 任务 objective 的 `match_key` / `match_value` 命中后自动 +1，达到 `required_count = 3` 后自动完成。
5. 验证方式：接任务后杀 3 只敌人，看到 `quest_completed`，并且 `quest_reward_atk.tres` 的奖励效果执行。

本篇不需要 `CommandService` 或 `GameAction`。只有当某个任务目标要求玩家执行“攻击、互动、施法”这类实体行为时，才回到对应 recipe 的 command / action path。

## 它如何"自动"推进

`QuestService` 在 `_ready()` 时订阅全部领域事件，并额外订阅 `entity_died`。敌人死亡时，它会合成一个 `"enemy_killed"` 领域事件并发回 `EventService`，payload 携带死者的 `faction` / `tags` / `definition_id`。每个活跃任务的目标若 `event_type` 与之匹配、`match_key`/`match_value` 也对得上，就自动 +1。**所以"杀 3 只敌人"这种目标完全不需要你手动调用推进接口。**

```mermaid
flowchart LR
    A["敌人 HealthComponent.die()"]:::mkitCore -->
    B["CombatEvents.entity_died 领域事件"]:::mkitCore -->
    C["QuestService._on_entity_died\n发出 enemy_killed 领域事件"]:::mkitCore -->
    D["ANY_EVENT 订阅匹配活跃任务目标"]:::mkitCore -->
    E["objective_advanced (+1)"]:::mkitCore -->
    F["集满 → quest_completed → 跑 reward_effects"]:::mkitCore

    classDef mkitCore fill:#4A90D9,color:#fff,stroke:#2C6FAC
```
> 🔵 全程由 mkit 处理，你只负责配置目标和接受任务。

## 步骤

### 步骤 1：创建 QuestDefinition

新建 Resource → `QuestDefinition`，存为 `res://data/quests/cull_beasts.tres`：

| 字段 | 值 |
|------|----|
| `quest_id` | `"quest.cull_beasts"` |
| `display_name` | `"清剿野兽"` |
| `description` | `"消灭 3 只野兽。"` |
| `quest_type` | `"side"` |
| `objectives` | 见下（1 个 `QuestObjectiveDefinition`）|
| `auto_complete` | `true`（集满即自动完成并上交）|
| `reward_effects` | `[res://data/effects/quest_reward_atk.tres]` |

`objectives` 里建一个 `QuestObjectiveDefinition`：

```
objective_id      = "kill_beasts"
description        = "消灭野兽"
event_type        = "enemy_killed"     # ← 对准 QuestService 合成的事件
match_key         = "faction"          # 看事件 payload 的哪个字段
match_value       = "enemy"            # 字段值要等于它
count_payload_key = ""                 # 留空 → 每个匹配事件计 +1
required_count    = 3
optional          = false
```

> 想"只统计某种敌人"，把 `match_key` 改成 `"definition_id"`、`match_value` 改成 `"enemy.field_beast"`；想按标签，用 `match_key="tags"`（payload 里 `tags` 是数组，会用 `has()` 匹配）。

`quest_reward_atk.tres` 用 `ApplyStatModifierEffect`：
- `effect_id` = `"quest.reward.attack"`, `stat_id` = `"attack_power"`, `operation` = `FLAT_ADD`, `value` = `3.0`
- `duration` = `-1.0`（永久）, `apply_to_source` = `true`（作用于接任务的玩家）

把 `cull_beasts.tres` 加入 `ResourceDatabase.resources`。

### 步骤 2：在对话选项上挂 AcceptQuestEffect

回到 [Recipe 09](09_npc_dialogue.md) 的 `elder_intro.tres`，给 `greet` 节点加一个新选项 `choice_help`：

```
choice_help:
  text         = "我来帮忙。"
  next_node_id = "info"
  conditions   = []
  effects      = [AcceptQuestEffect(quest_id = "quest.cull_beasts")]
```

`AcceptQuestEffect` 是带 `@export var quest_id` 的 effect，可直接在 Inspector 里内联到 `choices[].effects`。玩家点这个选项时，effect 以对话上下文执行（`source` = 玩家），`QuestService.accept_quest()` 记录该上下文，之后发奖励时作用回玩家身上。

### 步骤 3：（可选）监听任务信号做反馈

任务推进/完成都有信号，可接 UI 或打 log：

```gdscript
# 主场景 _ready 中
func _ready() -> void:
    var quest := Mkit.quest()
    if quest == null:
        return
    quest.quest_accepted.connect(func(id: String):
        print("接受任务: %s" % id)
    )
    quest.objective_advanced.connect(func(qid: String, oid: String, cur: int, req: int):
        print("目标推进 %s/%s: %d/%d" % [qid, oid, cur, req])
    )
    quest.quest_completed.connect(func(id: String):
        print("任务完成: %s" % id)
    )
    quest.quest_turned_in.connect(func(id: String):
        print("任务上交（已发奖励）: %s" % id)
    )
```

### 步骤 4：（可选）用 QuestLogUI 显示任务列表

内置 `QuestLogUI`（`extends Control`）能渲染当前所有任务及进度。搭一个带 `QuestContainer`（VBoxContainer）子节点的场景，在 `_ready` 里 `bind(quest_service)` 即可，它会自动随信号刷新。

### 步骤 5：（可选）改成"回去交任务"而非自动完成

把 `QuestDefinition.auto_complete` 设为 `false`，则集满目标只触发 `quest_completed`（状态变 `completed`），需要玩家回 NPC 处用一个挂了 `CompleteQuestEffect`（`turn_in = true`）的对话选项才上交、发奖励。`CompleteQuestEffect` 会在 `completed` 状态下自动走 `turn_in_quest()`。

## 字段参考

### QuestDefinition

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `quest_type` | String = `"side"` | 任务分类字符串；mkit 不按它分支，只保存给 UI、筛选、日志或游戏代码使用 | 主线填 `"main"`，日常/循环任务可填 `"daily"`、`"repeatable"` 等项目约定值 |
| `auto_complete` | bool = `false` | 所有非 `optional` 目标达标后，`QuestService` 是否立刻 `complete_quest()`；为 `true` 时还会自动 `turn_in_quest()` 并执行 `reward_effects` | 击杀/收集达标即领奖时设 `true`；需要回 NPC 交付时设 `false` |
| `repeatable` | bool = `false` | 已上交任务是否允许再次接取。上交后若为 `true`，状态会重置为 `available` 并清空进度；活跃或已完成未上交时仍不能重复接 | 日常、刷怪悬赏、可重复挑战设 `true` |
| `accept_conditions` | Array[Condition] = [] | `can_accept()` 的最后一道门禁（在前置任务、重复性检查之后求值），任一失败则接取被拒 | 等级/声望门槛任务；条件写法见 [Recipe 21](21_conditions.md) |

### QuestObjectiveDefinition

| 字段 | 类型/默认 | 含义 | 什么时候改 |
|------|----------|------|-----------|
| `optional` | bool = `false` | 可选目标不会阻止 `is_quest_complete()` 返回 true；它仍可被事件推进、显示在 UI、发出进度信号 | 额外奖励、支线挑战、"可救可不救"目标设 `true` |
| `count_payload_key` | String = `""` | 匹配事件后，从 `DomainEvent.payload` 的这个 key 读取本次增加量；为空时每个事件固定 +1。读取到 ≤0 时忽略本次事件 | 一次事件代表多个数量时使用，如 `{"quantity": 5}` 对应填 `"quantity"` |

## 运行验证

1. 与 NPC 对话，点"我来帮忙" → 控制台 `接受任务: quest.cull_beasts`
2. 进房间杀敌人，每杀一只 → `目标推进 .../kill_beasts: 1/3`、`2/3`、`3/3`
3. 第 3 只死亡 → `任务完成` + `任务上交（已发奖励）`
4. 玩家 `StatsComponent.get_stat_value("attack_power")` 增加了 3
5. `EventService.recent_events` 里有 `quest_accepted` / `quest_objective_advanced` / `quest_completed` / `quest_turned_in`

## 常见错误

| 现象 | 原因 | 修复 |
|------|------|------|
| 接不了任务 | `can_accept` 失败：前置任务未交、`accept_conditions` 不满足、已接过且不可重复 | 检查 `prerequisite_quest_ids` / `accept_conditions` / `repeatable` |
| 杀敌不推进 | 目标 `event_type` / `match_key` / `match_value` 对不上事件 payload | 击杀用 `event_type="enemy_killed"`；敌人 `EntityIdentity.faction` 要等于 `match_value` |
| 推进了但不完成 | 还有非 `optional` 目标没满，或 `auto_complete=false` | 确认所有必做目标达标；要自动完成则设 `auto_complete=true` |
| 完成了没发奖励 | `reward_effects` 为空，或某 effect 失败 | `turn_in` 要求所有 reward effect 成功；看 `EffectService.recent_results` |
| 奖励作用错对象 | reward effect 用 `apply_to_source=false`（默认对 target）| 任务奖励一般 `apply_to_source=true` / `give_to_source=true` |

## 延伸阅读

- [QuestService ref](../generated/html/classes/QuestService.html) — accept_quest / advance_objective / complete_quest / turn_in_quest
- [QuestDefinition ref](../generated/html/classes/QuestDefinition.html) · [QuestObjectiveDefinition ref](../generated/html/classes/QuestObjectiveDefinition.html)
- [AcceptQuestEffect ref](../generated/html/classes/AcceptQuestEffect.html) · [AdvanceObjectiveEffect ref](../generated/html/classes/AdvanceObjectiveEffect.html) · [CompleteQuestEffect ref](../generated/html/classes/CompleteQuestEffect.html)
- [pipeline.md — Quest Lifecycle](../pipeline.md#12-quest-lifecycle)
- [cookbook/11_progression_and_save.md](11_progression_and_save.md) — 任务/击杀给 XP，并把进度存档
