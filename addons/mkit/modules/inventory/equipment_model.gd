class_name EquipmentModel
extends RefCounted
## Owns equipped instances. Swaps transfer the actual object out of its warehouse slot.

## Equipped item by slot; an empty slot has no entry.
var slots: Dictionary = {}
## Accepted definition tags for each slot.
var accepts: Dictionary = {}


## Swap one independent warehouse item with the current occupant of the requested slot.
func equip_from(bag: InventoryModel, uid: String, position: String, definition: ItemDefinition) -> bool:
	if definition == null or definition.stackable or not accepts.has(position):
		return false
	var tags := definition.slot_tags.duplicate()
	if not definition.equipment_slot.is_empty():
		tags.append(definition.equipment_slot)
	if not tags.any(func(tag): return tag in accepts[position]):
		return false
	for item: ItemInstance in slots.values():
		if item.instance_id == uid:
			return false
	for slot in bag.slots:
		if slot.item != null and slot.item.instance_id == uid and slot.item.definition_id == definition.item_id:
			var next := slot.item
			slot.item = slots.get(position)
			slots[position] = next
			return true
	return false


## Serialize the equipped instances, independently from warehouse slots.
func to_save_data() -> Dictionary:
	var result := {}
	for position in slots:
		result[position] = slots[position].to_save_data()
	return result
