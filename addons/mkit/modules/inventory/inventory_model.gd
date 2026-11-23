class_name InventoryModel
extends RefCounted
## 说明：`InventoryModel` 是 背包与装备系统 的运行时模型，负责保存领域对象集合和查询入口。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在背包与装备系统中复用这段契约或状态时使用它。
## 示例：`var instance := InventoryModel.new()`

## 背包拥有者 id；用于存档、事件归因和多背包区分。
var owner_id: String = ""
## 背包容量，单位为槽位数量；0 或负数表示不能存放物品。
var capacity: int = 30
## 背包槽位列表；长度通常等于 capacity。
var slots: Array[InventorySlot] = []


## 绑定运行时依赖并初始化内部状态；通常由 controller 或 service 在流程开始前调用。
func setup(slot_count: int) -> void:
	capacity = slot_count
	slots.clear()
	for i in range(slot_count):
		var slot := InventorySlot.new()
		slot.index = i
		slots.append(slot)


## 执行 `find_first_empty_slot` API；读取当前运行时状态，并通过返回值、signal 或事件报告结果。
func find_first_empty_slot() -> InventorySlot:
	for slot in slots:
		if slot.is_empty():
			return slot
	return null


## 执行 `find_stackable_slot` API；读取当前运行时状态，并通过返回值、signal 或事件报告结果。
func find_stackable_slot(definition: ItemDefinition, item: ItemInstance) -> InventorySlot:
	if not definition.stackable:
		return null
	for slot in slots:
		if (
			slot.item != null
			and slot.item.definition_id == item.definition_id
			and slot.item.quantity < definition.max_stack
		):
			return slot
	return null


## 读取当前对象中的 `items`；未找到时返回 null、空集合或该 API 的默认值。
func get_items() -> Array[ItemInstance]:
	var result: Array[ItemInstance] = []
	for slot in slots:
		if slot.item != null:
			result.append(slot.item)
	return result

## Per-definition override for the active warehouse tier. Return a positive stack limit.
var stack_limit: Callable


## Return available units across matching stacks and empty slots.
func free_space_for(definition: ItemDefinition) -> int:
	var limit := effective_limit(definition)
	var total := 0
	for slot in slots:
		if slot.is_empty():
			total += limit
		elif definition.stackable and slot.item.definition_id == definition.item_id:
			total += maxi(0, limit - slot.item.quantity)
	return total


## Use one limit for placement, capacity previews and save validation.
func effective_limit(definition: ItemDefinition) -> int:
	if not definition.stackable:
		return 1
	return int(stack_limit.call(definition)) if stack_limit.is_valid() else definition.max_stack


## Place all units or reject the entire addition. Additional stacks receive fresh identities.
func insert(item: ItemInstance, definition: ItemDefinition, allocate: Callable = Callable()) -> bool:
	if item == null or definition == null or item.definition_id != definition.item_id or item.quantity <= 0:
		return false
	if effective_limit(definition) < 1 or free_space_for(definition) < item.quantity:
		return false
	var remaining := item.quantity
	var limit := effective_limit(definition)
	if definition.stackable:
		for slot in slots:
			if not slot.is_empty() and slot.item.definition_id == item.definition_id:
				var moved := mini(remaining, limit - slot.item.quantity)
				slot.item.quantity += moved
				remaining -= moved
				if remaining == 0:
					return true
	var first := true
	while remaining > 0:
		var stack := item
		if not first:
			stack = ItemInstance.from_save_data(item.to_save_data())
			stack.instance_id = allocate.call() if allocate.is_valid() else ItemInstance.create(item.definition_id).instance_id
		stack.quantity = mini(remaining, limit)
		find_first_empty_slot().item = stack
		remaining -= stack.quantity
		first = false
	return true


## Export every slot, retaining holes and stable instance identities.
func to_save_data() -> Dictionary:
	var entries := []
	for slot in slots:
		entries.append(slot.item.to_save_data() if slot.item != null else null)
	return {"capacity": capacity, "items": entries}


## Preflight the entire inventory before changing its slots.
func from_save_data(data: Dictionary, lookup: Callable = Callable()) -> bool:
	var size_: Variant = SaveData.read_int(data.get("capacity"), 1)
	if size_ == null or not data.get("items") is Array or data.items.size() != size_:
		return false
	var seen := {}
	for raw in data.items:
		if raw == null:
			continue
		if not raw is Dictionary or not raw.get("definition_id") is String or not raw.get("instance_id") is String:
			return false
		var uid: String = raw.instance_id
		if uid.is_empty() or seen.has(uid) or SaveData.read_int(raw.get("quantity"), 1) == null:
			return false
		if not raw.get("metadata", {}) is Dictionary or not raw.get("rolled_affixes", []) is Array:
			return false
		if lookup.is_valid():
			var def: ItemDefinition = lookup.call(raw.definition_id)
			if def == null or int(raw.quantity) > effective_limit(def):
				return false
		seen[uid] = true
	setup(size_)
	for i in range(capacity):
		if data.items[i] != null:
			slots[i].item = ItemInstance.from_save_data(data.items[i])
	return true
