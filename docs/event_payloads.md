# Event Payloads

本页列出 mkit 内置模块公开发布的固定 `DomainEvent` 类型与 payload key。`EventService.emit_event()`、`LogEffect.event_type` 和游戏侧自定义事件是开放扩展点，不在这个固定目录中。

读取 payload 时仍应使用 `event.payload.get("key", default)`，因为部分 key 只在有对应上下文时出现。

## 场景事件目录

| 事件目录 / 来源 | event_type | source_id | target_id | payload keys |
| --- | --- | --- | --- | --- |
| `CombatEvents.DAMAGE_APPLIED` | `damage_applied` | 伤害来源实体 id | 受击目标实体 id | `base_amount`, `final_amount`（计算量）, `actual_amount`（实际扣血量）, `damage_type`, `element_type`, `critical`, `evaded`, `success`, `reason`, `lethal`, `applied_status_effects`, `trace`, `result` |
| `CombatEvents.ENTITY_DIED` | `entity_died` | 死亡实体 id | none | `entity_id`, `entity_ref`, `killer_id`, `killer_ref`, `tags`, `faction`, `definition_id`, `killer_tags`, `killer_faction`, `killer_definition_id` |
| `DialogueEvents.DIALOGUE_STARTED` | `dialogue_started` | 对话 id | none | `dialogue_id` |
| `DialogueEvents.DIALOGUE_ENDED` | `dialogue_ended` | 对话 id | none | `dialogue_id` |
| `DialogueEvents.NPC_TALKED` | `npc_talked` | NPC id | none | `npc_id` |
| `InventoryEvents.INVENTORY_CHANGED` | `inventory_changed` | 拥有者实体 id | 物品 id 或空 | `owner_id`, `item_id`, `quantity`, `change_type` |
| `LootEvents.REWARD_SELECTED` | `reward_selected` | 选择来源 id 或空 | none | `reward_id` |
| `LootEvents.LOOT_DROPPED` | `loot_dropped` | 死亡实体 id | 击杀者实体 id 或空 | `drop` |
| `QuestEvents.QUEST_ACCEPTED` | `quest_accepted` | 任务 id | none | `quest_id` |
| `QuestEvents.QUEST_OBJECTIVE_ADVANCED` | `quest_objective_advanced` | 任务 id | 目标 id | `quest_id`, `objective_id`, `current`, `required` |
| `QuestEvents.QUEST_COMPLETED` | `quest_completed` | 任务 id | none | `quest_id` |
| `QuestEvents.QUEST_TURNED_IN` | `quest_turned_in` | 任务 id | none | `quest_id` |
| `QuestEvents.ENEMY_KILLED` | `enemy_killed` | 死亡实体 id | none | `entity_id`, `tags`, `faction`, `definition_id` |
| `QuestService` synthetic item event | `item_acquired` | 背包拥有者实体 id | 物品 id | `owner_id`, `item_id`, `quantity`, `change_type`, `amount` |
| `ShopEvents.ITEM_PURCHASED` | `item_purchased` | 商店 id | 物品 id | `shop_id`, `item_id`, `quantity` |
| `ShopEvents.ITEM_SOLD` | `item_sold` | 商店 id | 物品 id | `shop_id`, `item_id`, `quantity` |
| `WorldEvents.ROOM_CLEARED` | `room_cleared` | 房间 runtime id | none | none |
| `WorldEvents.ZONE_CHANGED` | `zone_changed` | 来源 zone id | 目标 zone id | `from_zone_id`, `to_zone_id` |
| `WorldService` zone entry event | `zone_entered` | 当前 zone id | none | `zone_id` |
| `WorldEvents.RUN_STARTED` | `run_started` | run id | none | `seed` |
| `WorldEvents.RUN_FINISHED` | `run_finished` | run id | none | `result` |

场景中的 `HealthComponent` 在应用成功且未闪避的伤害结果后，通过应用事件服务发布 `damage_applied`。常规场景发布的 `success` 为 `true`，`reason` 为空字符串。伤害计算被拒绝时，调用方从 `DamageResult.reason` 读取原因。原有 `blocked` 字段随旧伤害管线移除。`result` 为场景 `DamageResult` 引用。

## Simulation 实例战斗事实

在同一 Simulation 内，CombatContext 提交的命中和治疗使用实际参与者的 `source_id`、`target_id`；上限调整两者均为被调整的 Actor。每条回执包含 `event_id`、`event_type`、这两个 Actor ID、`sim_time_ms` 和独立的 `payload` 值快照。payload 也含逻辑时间和关联的 `operation_id`。

| 提交 | 事实顺序 | payload |
| --- | --- | --- |
| 命中 | `hit_resolved`，实际扣血大于零时 `damage_applied`，首次致死时 `entity_died` | `operation_id`, `hit_id`, `computed_amount`, `actual_amount`, `damage_type`, `critical`, `before`, `after`, `max`, `lethal`, `dead`, `entity_id`, `killer_id`（非致死时为空） |
| 治疗 | `heal_resolved`，实际恢复大于零时 `health_restored` | `operation_id`, `requested_amount`, `actual_amount`, `before`, `after`, `max`, `dead` |
| 属性批次导致生命上限变化 | `health_changed` | `operation_id`, `before`, `after`, `old_max`, `new_max`, `actual`（有符号 HP 差值）, `reason`（max_changed）, `dead` |

owner 在返回时将 `receipts` 依次追加到运行日志。重复提交同一有效命中返回首次结果的数值与 `event_ids`，本次 `receipts` 为空。发布中断时 `ACCEPTED_FAILED` 仍携带真实前缀，owner 交付后在安全边界关闭 Runtime。

## 使用边界

- 新的内置模块事件应优先放进对应 `XxxEvents` 目录类，定义常量和静态构造函数。
- 新的公开固定事件需要同步更新本页；`make docs-check` 会校验事件名与 payload key。
- 调试事件、游戏侧事件和临时 effect 事件可以继续用自由 `event_type`，不需要加入本页。
