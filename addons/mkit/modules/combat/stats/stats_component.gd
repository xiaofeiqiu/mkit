class_name StatsComponent
extends SaveableComponent
## Scene adapter over one StatBlock. Exported values are assembly configuration;
## after initialization all queries, source changes, and base changes delegate to that block.
## Scene consumers own duration and lifecycle policy; this component does not advance time.

## Emitted in stat-id order for changed effective values after an entire batch commits.
signal stat_changed(stat_id: String, old_value: float, new_value: float)

var _block := StatBlock.new()
var _configured_base: Dictionary = {}
var _initial_base_stats: Dictionary = {}
var _publishing := false

## Initial values for scene assembly. If stat_definitions is empty, these keys explicitly
## declare required, unbounded attributes. At runtime the getter returns an independent
## base snapshot and the setter is rejected; use set_base_batch() to change values.
@export var base_stats: Dictionary:
	get:
		return _block.base_snapshot() if _block.is_configured() else _configured_base.duplicate(true)
	set(values):
		if _block.is_configured():
			push_error("StatsComponent: base_stats is assembly-only")
			return
		_configured_base = values.duplicate(true)

## Optional complete attribute catalog; when supplied, unknown base keys are rejected.
## Resources are copied into the block, not shared as mutable runtime state.
@export var stat_definitions: Array[StatDefinition] = []


func _ready() -> void:
	var result := initialize()
	if result.status == StatBlock.Status.REJECTED:
		push_error("StatsComponent initialization rejected: " + result.reason)


## Initialize the authority once, including explicit spawn-time overrides before attachment.
## Repeated calls with no overrides are no-change; overrides after initialization are rejected.
func initialize(overrides: Dictionary = {}) -> Dictionary:
	if _block.is_configured():
		if overrides.is_empty():
			return {"status": StatBlock.Status.NO_CHANGE, "reason": ""}
		return _reject("already_configured")
	var initial := _configured_base.duplicate(true)
	initial.merge(overrides, true)
	var definitions: Array[StatDefinition] = stat_definitions.duplicate()
	if definitions.is_empty():
		for key in initial:
			if typeof(key) != TYPE_STRING:
				return _reject("invalid_stat_id")
			var definition := StatDefinition.new()
			definition.stat_id = key
			definitions.append(definition)
	var result := _block.configure(definitions, initial)
	if result.status == StatBlock.Status.SUCCESS:
		_initial_base_stats = _block.base_snapshot()
		_configured_base.clear()
	return result


## Query the underlying authority. An unknown stat has a rejected status, not a default value.
func query(stat_id: String) -> Dictionary:
	var initialized := initialize()
	if initialized.status == StatBlock.Status.REJECTED:
		return initialized
	return _block.query(stat_id)


## Return a status and independent effective values, or a rejected status and reason.
func effective_snapshot() -> Dictionary:
	var initialized := initialize()
	if initialized.status == StatBlock.Status.REJECTED:
		return initialized
	return {"status": StatBlock.Status.SUCCESS, "values": _block.effective_snapshot()}


## Whether a stat is explicitly declared and queryable; consumers choose any optional fallback.
func has_stat(stat_id: String) -> bool:
	return query(stat_id).status == StatBlock.Status.SUCCESS


## Read a declared effective value. NAN indicates a rejected query; use query() for its reason.
func get_stat_value(stat_id: String) -> float:
	var result := query(stat_id)
	return result.value if result.status == StatBlock.Status.SUCCESS else NAN


## Change one declared base attribute with the same validation as a batch.
func set_base_stat(stat_id: String, value: float) -> Dictionary:
	return set_base_batch({stat_id: value})


## Atomically change declared base attributes.
func set_base_batch(values: Dictionary) -> Dictionary:
	return apply_batch(values, {})


## Atomically replace a complete modifier source, without affecting any other source.
func replace_source(source_id: String, modifiers: Array) -> Dictionary:
	return apply_batch({}, {source_id: modifiers})


## Remove a source, returning no-change if absent.
func remove_source(source_id: String) -> Dictionary:
	return replace_source(source_id, [])


## Atomically apply base changes and complete source replacements/removals.
## StatBlock rejection (including multiply_underflow) is returned unchanged,
## without emitting stat_changed.
## Reentrant mutations during this adapter's synchronous signal delivery are rejected.
func apply_batch(base_changes: Dictionary, source_changes: Dictionary) -> Dictionary:
	if _publishing:
		return _reject("stat_notification_in_progress")
	var initialized := initialize()
	if initialized.status == StatBlock.Status.REJECTED:
		return initialized
	var result := _block.apply_batch(base_changes, source_changes)
	if result.status == StatBlock.Status.SUCCESS:
		_publishing = true
		_publish_stat_changes(result.changes)
		_publishing = false
	return result


func _publish_stat_changes(changes: Dictionary) -> void:
	for id in changes:
		var change: Dictionary = changes[id]
		stat_changed.emit(id, change.old, change.new)


## Copy the modifiers belonging to one source for inspection.
func source_snapshot(source_id: String) -> Array[StatModifier]:
	return _block.source_snapshot(source_id)


## Copy all current modifiers in canonical order for save and presentation consumers.
func modifiers_snapshot() -> Array[StatModifier]:
	return _block.modifiers_snapshot()


## Export base overrides and persistent modifier value records. Sources explicitly marked
## restored_by_owner are restored by their owning scene controller, regardless of duration.
func to_save_data() -> Dictionary:
	var initialized := initialize()
	if initialized.status == StatBlock.Status.REJECTED:
		return {}
	var overrides: Dictionary = {}
	var base := _block.base_snapshot()
	for key in base:
		var value: float = base[key]
		if value != _initial_base_stats[key]:
			overrides[key] = value
	var persistent: Array[Dictionary] = []
	for modifier in _block.modifiers_snapshot():
		if not modifier.restored_by_owner and modifier.remaining_duration <= 0.0:
			persistent.append(modifier.to_save_data())
	return {"base_overrides": overrides, "persistent_modifiers": persistent}


## Restore the independently persisted sources and base. Owner-managed sources
## are retained on a standalone restore; EntitySaveAgent restores all present
## attribute participants together instead of replaying standalone restores.
func from_save_data(data: Dictionary) -> void:
	var initialized := initialize()
	if initialized.status == StatBlock.Status.REJECTED:
		push_warning("StatsComponent load rejected: " + initialized.reason)
		return
	var error := _restore_attribute_group([self], {self: data}, false)
	if not error.is_empty():
		push_warning("StatsComponent load rejected: " + error)


## Stable identifier of the entity-local attribute restore group.
const _ATTRIBUTE_GROUP := "mkit.attributes"
## Stable attribute owner roles, keyed by historical default component names.
## Only untagged legacy records infer roles from these names.
const _LEGACY_ATTRIBUTE_ROLES := {
	"StatsComponent": "stats",
	"EquipmentController": "equipment",
	"StatusEffectController": "status",
}


func _entity_restore_group() -> String:
	return _ATTRIBUTE_GROUP


func _entity_restore_role() -> String:
	return _LEGACY_ATTRIBUTE_ROLES["StatsComponent"]


func _entity_restore_legacy_roles() -> Dictionary:
	return _LEGACY_ATTRIBUTE_ROLES.duplicate()


func _entity_restore_busy() -> bool:
	return _publishing


func _restore_entity_group(members: Array, payloads: Dictionary, validate_only: bool) -> String:
	return StatsComponent._restore_attribute_group(members, payloads, validate_only)


func _attribute_restore_plan(data: Dictionary) -> Dictionary:
	var overrides: Variant = data.get("base_overrides", {})
	var records: Variant = data.get("persistent_modifiers", [])
	if not overrides is Dictionary or not records is Array:
		return {"error": "invalid attribute payload"}
	var next_base := _initial_base_stats.duplicate()
	next_base.merge(overrides, true)
	var removed: Dictionary = {}
	for modifier in _block.modifiers_snapshot():
		if not modifier.restored_by_owner:
			removed[modifier.source_id] = true
	var sources: Dictionary = {}
	for raw in records:
		if not raw is Dictionary:
			return {"error": "invalid modifier"}
		var modifier := StatModifier.from_save_data(raw)
		if modifier == null or modifier.restored_by_owner or modifier.remaining_duration > 0.0:
			return {"error": "invalid persistent modifier"}
		var list: Array = sources.get(modifier.source_id, [])
		list.append(modifier)
		sources[modifier.source_id] = list
	return {"base": next_base, "remove": removed, "sources": sources}


# The restore coordinator prepares detached plans; normal owner changes prepare
# plans from their existing live instances. Both use the same admission,
# collision validation, StatBlock commit and post-commit publication.
static func _restore_attribute_group(members: Array, payloads: Dictionary, validate_only: bool) -> String:
	if not validate_only and _attribute_members_busy(members):
		return "attribute mutation in progress"
	var plans: Dictionary = {}
	for node: Node in payloads:
		var plan: Dictionary = node.call("_attribute_restore_plan", payloads[node])
		if plan.has("error"):
			return plan.error
		plans[node] = plan
	return _apply_attribute_plans(members, plans, validate_only)


static func _attribute_members_for(controller: Node) -> Array:
	var members: Array = [controller]
	# An authority is optional for controllers with no attribute modifiers.
	var stats := EntityContract.get_contract_node(controller.owner, "Components", "StatsComponent") as StatsComponent
	if stats != null:
		members.append(stats)
	return members


static func _attribute_members_busy(members: Array) -> bool:
	for node: Node in members:
		if node.call("_entity_restore_busy"):
			return true
	return false


static func _apply_owned_attribute_plan(controller: Node, plan: Dictionary) -> bool:
	var members := _attribute_members_for(controller)
	if _attribute_members_busy(members):
		return false
	for node: Node in members:
		if node is StatsComponent:
			var stats := node as StatsComponent
			if stats.initialize().status == StatBlock.Status.REJECTED:
				return false
	return _apply_attribute_plans(members, {controller: plan}, false).is_empty()


# StatBlock is the sole evaluator and writer. Validation has no publication
# guard because the complete committed state is readable during publication.
static func _apply_attribute_plans(members: Array, plans: Dictionary, validate_only: bool) -> String:
	if not validate_only and _attribute_members_busy(members):
		return "attribute mutation in progress"
	var stats: StatsComponent = null
	var entity: Node = members[0].owner
	for node: Node in members:
		if node.owner != entity:
			return "attribute participants do not belong to one entity"
		if node is StatsComponent:
			if stats != null:
				return "multiple attribute authorities"
			stats = node
	if stats != null and not stats._block.is_configured():
		return "attribute authority not configured"
	var base: Dictionary = {}
	var changes: Dictionary = {}
	var existing: Dictionary = {}
	if stats != null:
		for modifier in stats._block.modifiers_snapshot():
			if existing.has(modifier.source_id) and existing[modifier.source_id] != modifier.restored_by_owner:
				return "mixed attribute source ownership: %s" % modifier.source_id
			existing[modifier.source_id] = modifier.restored_by_owner
	for node: Node in plans:
		var plan: Dictionary = plans[node]
		if node == stats:
			base = plan.base
		for id in plan.remove:
			if node != stats and existing.has(id) and not existing[id]:
				return "owner cannot remove an independent attribute source: %s" % id
			changes[id] = []
	# Previous versions also mirrored permanent equipment modifiers into the
	# stats record. Accept only an exact derived mirror, never two authorities.
	if stats != null and plans.has(stats):
		var independent: Dictionary = plans[stats].sources
		for node: Node in plans:
			if node == stats:
				continue
			var mirrors: Dictionary = plans[node].get("legacy_mirrors", {})
			for id in mirrors:
				if not independent.has(id):
					continue
				if not _matches_legacy_mirror(independent[id], mirrors[id]):
					return "conflicting legacy equipment source: %s" % id
				independent.erase(id)
	# All removals are known before any source is claimed. Two owners
	# cannot overwrite one another, nor an unrelated retained source.
	var claimed: Dictionary = {}
	for node: Node in plans:
		for id in plans[node].sources:
			if claimed.has(id) or (existing.has(id) and not changes.has(id)):
				return "conflicting attribute source: %s" % id
			claimed[id] = true
			changes[id] = plans[node].sources[id]
	if stats == null:
		for modifiers in changes.values():
			if not modifiers.is_empty():
				return "missing attribute authority"
	if validate_only:
		if stats != null:
			var checked := stats._block.validate_batch(base, changes)
			if checked.status == StatBlock.Status.REJECTED:
				return checked.reason
		return ""
	var result: Dictionary = {"changes": {}}
	if stats != null:
		result = stats._block.apply_batch(base, changes)
		if result.status == StatBlock.Status.REJECTED:
			return result.reason
		stats._publishing = true
	for node: Node in members:
		if node != stats:
			node.set("_attribute_restore_busy", true)
	for node: Node in plans:
		if node != stats:
			node.call("_commit_attribute_plan", plans[node])
	if stats != null:
		stats._publish_stat_changes(result.changes)
	for node: Node in plans:
		if node != stats:
			node.call("_notify_attribute_plan", plans[node])
	for node: Node in members:
		if node != stats:
			node.set("_attribute_restore_busy", false)
	if stats != null:
		stats._publishing = false
	return ""


static func _matches_legacy_mirror(saved: Array, owned: Array) -> bool:
	var expected: Array[Dictionary] = []
	for modifier: StatModifier in owned:
		if modifier.remaining_duration <= 0.0:
			var record := modifier.to_save_data()
			record.erase("restored_by_owner")
			expected.append(record)
	if saved.size() != expected.size():
		return false
	for modifier: StatModifier in saved:
		var index := expected.find(modifier.to_save_data())
		if index < 0:
			return false
		expected.remove_at(index)
	return expected.is_empty()


func _reject(reason: String) -> Dictionary:
	return {"status": StatBlock.Status.REJECTED, "reason": reason, "changes": {}}
