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
var _attribute_restore_busy := false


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
## Publish stat_changed and equipment_changed only after the slot and sources are committed.
func equip(item: ItemInstance, slot_id: String) -> bool:
	if _attribute_restore_busy or not can_equip(item, slot_id) or item.instance_id.strip_edges().is_empty():
		return false
	for other_slot in equipped:
		if other_slot != slot_id and (equipped[other_slot] as ItemInstance).instance_id == item.instance_id:
			return false
	var modifiers: Variant = _item_modifiers(item)
	if modifiers == null:
		return false
	var removed: Dictionary = {}
	if equipped.has(slot_id):
		var previous: ItemInstance = equipped[slot_id]
		removed[previous.instance_id] = true
	var next := equipped.duplicate()
	next[slot_id] = item
	return StatsComponent._apply_owned_attribute_plan(self, {
		"state": next, "remove": removed, "sources": {item.instance_id: modifiers},
		"notifications": {slot_id: item}
	})


## Remove an item's complete source before clearing its slot; reject if the new attributes are invalid.
func unequip(slot_id: String) -> ItemInstance:
	if _attribute_restore_busy or not equipped.has(slot_id):
		return null
	var item := equipped[slot_id] as ItemInstance
	var next := equipped.duplicate()
	next.erase(slot_id)
	if not StatsComponent._apply_owned_attribute_plan(self, {
		"state": next, "remove": {item.instance_id: true}, "sources": {},
		"notifications": {slot_id: null}
	}):
		return null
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


## Restore slots and their complete sources, or leave both unchanged on rejection.
func from_save_data(data: Dictionary) -> void:
	var members := StatsComponent._attribute_members_for(self)
	var error := StatsComponent._restore_attribute_group(members, {self: data}, false)
	if not error.is_empty():
		push_warning("EquipmentController load rejected: " + error)


func _entity_restore_group() -> String:
	return StatsComponent._ATTRIBUTE_GROUP


func _entity_restore_role() -> String:
	return StatsComponent._LEGACY_ATTRIBUTE_ROLES["EquipmentController"]


func _entity_restore_legacy_roles() -> Dictionary:
	return StatsComponent._LEGACY_ATTRIBUTE_ROLES.duplicate()


func _entity_restore_busy() -> bool:
	return _attribute_restore_busy


func _restore_entity_group(members: Array, payloads: Dictionary, validate_only: bool) -> String:
	return StatsComponent._restore_attribute_group(members, payloads, validate_only)


func _attribute_restore_plan(data: Dictionary) -> Dictionary:
	var slots: Variant = data.get("slots", {})
	if not slots is Dictionary:
		return {"error": "invalid saved slots"}
	var restored: Dictionary = {}
	var removed: Dictionary = {}
	var sources: Dictionary = {}
	for item in equipped.values():
		if item is ItemInstance:
			removed[item.instance_id] = true
	for slot_id in slots:
		if typeof(slot_id) != TYPE_STRING or not allowed_slots.has(slot_id) or not slots[slot_id] is Dictionary:
			return {"error": "invalid saved slot"}
		var raw: Dictionary = slots[slot_id]
		if not _valid_saved_item(raw):
			return {"error": "invalid saved item data"}
		var item := ItemInstance.from_save_data(raw.duplicate(true))
		if not can_equip(item, slot_id) or item.instance_id.strip_edges().is_empty() or sources.has(item.instance_id):
			return {"error": "invalid or duplicate saved item"}
		var modifiers: Variant = _item_modifiers(item)
		if modifiers == null:
			return {"error": "invalid saved modifiers"}
		restored[slot_id] = item
		sources[item.instance_id] = modifiers
	var notifications: Dictionary = {}
	for slot_id in equipped:
		if not restored.has(slot_id):
			notifications[slot_id] = null
	for slot_id in restored:
		if not equipped.has(slot_id) or equipped[slot_id].to_save_data() != restored[slot_id].to_save_data():
			notifications[slot_id] = restored[slot_id]
	return {"state": restored, "remove": removed, "sources": sources, "notifications": notifications, "legacy_mirrors": sources}


func _valid_saved_item(raw: Dictionary) -> bool:
	for key in ["instance_id", "definition_id"]:
		if typeof(raw.get(key, "")) != TYPE_STRING:
			return false
	if SaveData.read_int(raw.get("quantity", 1), 1) == null or SaveData.read_int(raw.get("upgrade_level", 0), 0) == null:
		return false
	var durability: Variant = raw.get("durability", 1.0)
	if typeof(durability) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(durability)):
		return false
	if not raw.get("metadata", {}) is Dictionary or not raw.get("rolled_affixes", []) is Array:
		return false
	for affix in raw.get("rolled_affixes", []):
		if not affix is Dictionary:
			return false
	return true


func _commit_attribute_plan(plan: Dictionary) -> void:
	equipped = plan.state


func _notify_attribute_plan(plan: Dictionary) -> void:
	var slots: Array = plan.notifications.keys()
	slots.sort()
	for slot_id in slots:
		equipment_changed.emit(slot_id, plan.notifications[slot_id])


func _item_modifiers(item: ItemInstance) -> Variant:
	var definition := get_item_definition(item.definition_id)
	if definition == null:
		return null
	var modifiers: Array[StatModifier] = []
	for mod_def in definition.stat_modifiers:
		if mod_def == null:
			return null
		var modifier := StatModifier.from_definition(mod_def, item.instance_id)
		modifier.restored_by_owner = true
		modifiers.append(modifier)
	for rolled in item.rolled_affixes:
		if rolled == null:
			return null
		var modifier := rolled.copy()
		modifier.source_id = item.instance_id
		modifier.restored_by_owner = true
		modifiers.append(modifier)
	return modifiers

