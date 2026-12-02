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
		for id in result.changes:
			var change: Dictionary = result.changes[id]
			stat_changed.emit(id, change.old, change.new)
		_publishing = false
	return result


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


## Restore the baseline plus saved overrides and persistent sources in a single validated batch.
## Invalid payloads leave the existing stat authority intact.
func from_save_data(data: Dictionary) -> void:
	var initialized := initialize()
	if initialized.status == StatBlock.Status.REJECTED:
		push_warning("StatsComponent load rejected: " + initialized.reason)
		return
	var overrides: Variant = data.get("base_overrides", {})
	var records: Variant = data.get("persistent_modifiers", [])
	if not overrides is Dictionary or not records is Array:
		push_warning("StatsComponent load rejected: invalid payload")
		return
	var next_base := _initial_base_stats.duplicate()
	next_base.merge(overrides, true)
	var sources: Dictionary = {}
	for modifier in _block.modifiers_snapshot():
		sources[modifier.source_id] = []
	for raw in records:
		if not raw is Dictionary:
			push_warning("StatsComponent load rejected: invalid modifier")
			return
		var modifier := StatModifier.from_save_data(raw)
		if modifier == null or modifier.restored_by_owner or modifier.remaining_duration > 0.0:
			push_warning("StatsComponent load rejected: invalid persistent modifier")
			return
		var list: Array = sources.get(modifier.source_id, [])
		list.append(modifier)
		sources[modifier.source_id] = list
	var result := apply_batch(next_base, sources)
	if result.status == StatBlock.Status.REJECTED:
		push_warning("StatsComponent load rejected: " + result.reason)


func _reject(reason: String) -> Dictionary:
	return {"status": StatBlock.Status.REJECTED, "reason": reason, "changes": {}}
