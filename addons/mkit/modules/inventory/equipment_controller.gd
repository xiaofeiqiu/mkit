class_name EquipmentController
extends SaveableComponent
## 说明：`EquipmentController` 是 背包与装备系统 的实体控制器，负责协调实体组件、服务和运行时状态。
## 上游：通常由 EntityRoot、CommandReceiver、状态机、玩家输入或 AI 创建或调用。
## 下游：会连接组件、ActionService、EffectService、ContentService 和 EventService，不直接依赖具体游戏内容。
## 使用：当项目实体需要把输入、状态机和组件能力组合成可调用行为时使用它。
## 示例：`var instance := EquipmentController.new()`

## 当 `EquipmentController` 发生 `equipment changed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal equipment_changed(slot_id: String, item: ItemInstance)
## 该装备控制器允许使用的槽位 id 列表。
@export var allowed_slots: Array[String] = ["weapon", "helmet", "armor", "ring", "amulet"]
## 已装备物品表；key 为槽位 id，value 为 ItemInstance。
var equipped: Dictionary = {}


## 用 GameplayContext 和当前运行时状态判断是否允许 `equip`；失败原因由对应查询 API 提供。
func can_equip(item: ItemInstance, slot_id: String) -> bool:
	if item == null:
		return false
	if not allowed_slots.has(slot_id):
		return false
	var definition := get_item_definition(item.definition_id)
	if definition == null:
		return false
	return definition.equipment_slot == slot_id


## Equip one item only after its complete modifier source and the displaced source validate together.
func equip(item: ItemInstance, slot_id: String) -> bool:
	if not can_equip(item, slot_id) or item.instance_id.strip_edges().is_empty():
		return false
	for other_slot in equipped:
		if other_slot != slot_id and (equipped[other_slot] as ItemInstance).instance_id == item.instance_id:
			return false
	var modifiers: Variant = _item_modifiers(item)
	if modifiers == null:
		return false
	var changes: Dictionary = {}
	if equipped.has(slot_id):
		var previous: ItemInstance = equipped[slot_id]
		changes[previous.instance_id] = []
	changes[item.instance_id] = modifiers
	if not _apply_sources(changes):
		return false
	equipped[slot_id] = item
	equipment_changed.emit(slot_id, item)
	return true


## Remove an item's complete source before clearing its slot; reject if the new attributes are invalid.
func unequip(slot_id: String) -> ItemInstance:
	if not equipped.has(slot_id):
		return null
	var item := equipped[slot_id] as ItemInstance
	if not _apply_sources({item.instance_id: []}):
		return null
	equipped.erase(slot_id)
	equipment_changed.emit(slot_id, null)
	return item


## 读取当前对象中的 `equipped`；未找到时返回 null、空集合或该 API 的默认值。
func get_equipped(slot_id: String) -> ItemInstance:
	return equipped.get(slot_id, null)


## 读取当前对象中的 `item_definition`；未找到时返回 null、空集合或该 API 的默认值。
func get_item_definition(item_id: String) -> ItemDefinition:
	var content := Mkit.content()
	if content == null:
		return null
	return content.get_resource(item_id) as ItemDefinition


## 导出当前运行时状态给 SaveService；只包含恢复该对象所需字段。
func to_save_data() -> Dictionary:
	var slots: Dictionary = {}
	for slot_id in equipped.keys():
		var item := equipped[slot_id] as ItemInstance
		if item != null:
			slots[str(slot_id)] = item.to_save_data()
	return {"slots": slots}


## Restore the declared slots and all equipment modifier sources in one validated attribute batch.
func from_save_data(data: Dictionary) -> void:
	var slots: Variant = data.get("slots", {})
	if not slots is Dictionary:
		push_warning("EquipmentController: invalid saved slots")
		return
	var restored: Dictionary = {}
	var changes: Dictionary = {}
	var identities: Dictionary = {}
	for item in equipped.values():
		if item is ItemInstance:
			changes[item.instance_id] = []
	for slot_id in slots:
		if not allowed_slots.has(slot_id) or not slots[slot_id] is Dictionary:
			push_warning("EquipmentController: invalid saved slot")
			return
		var item := ItemInstance.from_save_data(slots[slot_id])
		if not can_equip(item, slot_id) or item.instance_id.strip_edges().is_empty() or identities.has(item.instance_id):
			push_warning("EquipmentController: invalid saved item")
			return
		var modifiers: Variant = _item_modifiers(item)
		if modifiers == null:
			push_warning("EquipmentController: invalid saved modifiers")
			return
		identities[item.instance_id] = true
		restored[slot_id] = item
		changes[item.instance_id] = modifiers
	if not _apply_sources(changes):
		push_warning("EquipmentController: saved attribute sources rejected")
		return
	equipped = restored
	for slot_id in equipped:
		equipment_changed.emit(slot_id, equipped[slot_id])


func _item_modifiers(item: ItemInstance) -> Variant:
	var definition := get_item_definition(item.definition_id)
	if definition == null:
		return null
	var modifiers: Array[StatModifier] = []
	for mod_def in definition.stat_modifiers:
		if mod_def == null:
			return null
		modifiers.append(StatModifier.from_definition(mod_def, item.instance_id))
	for rolled in item.rolled_affixes:
		if rolled == null:
			return null
		var modifier := rolled.copy()
		modifier.source_id = item.instance_id
		modifiers.append(modifier)
	return modifiers


func _apply_sources(changes: Dictionary) -> bool:
	var stats := EntityContract.get_component(owner, "StatsComponent") as StatsComponent
	if stats == null:
		for modifiers in changes.values():
			if not modifiers.is_empty():
				return false
		return true
	return stats.apply_batch({}, changes).status != StatBlock.Status.REJECTED
