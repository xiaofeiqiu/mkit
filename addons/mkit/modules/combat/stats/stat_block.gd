class_name StatBlock
extends RefCounted
## Node-independent authority for declared base attributes and source modifiers.
## Every mutation validates a complete candidate before committing. Effective values
## are cached eagerly, so reads and rejected mutations do not change internal state.
## No clock, scene, game-specific stat identifiers, global services or fallback values.

## Outcome of a query or mutation. Rejections include a non-empty reason.
enum Status { SUCCESS, NO_CHANGE, REJECTED }

var _life: WeakRef
var _initialized := false
var _definitions: Dictionary = {}
var _base: Dictionary = {}
var _sources: Dictionary = {}
var _values: Dictionary = {}


## Configure once from explicit definitions and initial values; failed configuration is retryable.
## Required definitions must be supplied; optional definitions use their declared default.
func configure(definitions: Array[StatDefinition], initial_values: Dictionary) -> Dictionary:
	if _initialized:
		return _rejected("already_configured")
	var catalog: Dictionary = {}
	var base: Dictionary = {}
	var values: Dictionary = {}
	for definition in definitions:
		if definition == null:
			return _rejected("null_definition")
		var reason := definition.validate_domain()
		if not reason.is_empty():
			return _rejected(reason)
		if catalog.has(definition.stat_id):
			return _rejected("duplicate_stat_id")
		catalog[definition.stat_id] = definition.duplicate(true)
	for key in initial_values:
		if typeof(key) != TYPE_STRING or not catalog.has(key):
			return _rejected("unknown_stat_id")
	for key in catalog:
		var definition: StatDefinition = catalog[key]
		if definition.required and not initial_values.has(key):
			return _rejected("missing_required_stat")
		var raw: Variant = initial_values.get(key, definition.default_value)
		if not _numeric(raw) or not definition.contains(float(raw)):
			return _rejected("invalid_base")
		base[key] = float(raw)
		values[key] = float(raw)
	_definitions = catalog
	_base = base
	_values = values
	_initialized = true
	return _result(Status.SUCCESS)


## Query a declared effective value; unknown ids and unconfigured blocks are rejected.
## The returned dictionary contains status, reason and, on success, value.
func query(stat_id: String) -> Dictionary:
	if not _initialized or not _values.has(stat_id):
		return _rejected("unknown_stat_id" if _initialized else "not_configured")
	return {"status": Status.SUCCESS, "reason": "", "value": _values[stat_id]}


## Whether the block has been successfully configured.
func is_configured() -> bool:
	return _initialized


## Return independent base values, including explicit optional defaults.
func base_snapshot() -> Dictionary:
	return _base.duplicate()


## Return an independent snapshot of all declared effective values.
func effective_snapshot() -> Dictionary:
	return _values.duplicate()


## Return copies of modifiers for one source; never return the owned objects.
func source_snapshot(source_id: String) -> Array[StatModifier]:
	var result: Array[StatModifier] = []
	for modifier: StatModifier in _sources.get(source_id, []):
		result.append(modifier.copy())
	return result


## Return copies of all modifiers in canonical order (stat, priority, source, modifier).
func modifiers_snapshot() -> Array[StatModifier]:
	var result: Array[StatModifier] = []
	for source_id in _sources:
		result.append_array(source_snapshot(source_id))
	result.sort_custom(_canonical_before)
	return result


## Change a set of declared base values atomically.
func set_base_batch(values: Dictionary) -> Dictionary:
	return apply_batch(values, {})


## Replace exactly one source with its complete modifier set.
## Every modifier must explicitly belong to this source; empty means remove.
func replace_source(source_id: String, modifiers: Array) -> Dictionary:
	return apply_batch({}, {source_id: modifiers})


## Remove exactly one source. An absent source returns NO_CHANGE.
func remove_source(source_id: String) -> Dictionary:
	return replace_source(source_id, [])


## Atomically apply base changes and complete source replacements/removals.
## This also supports real scene equipment swaps and save restoration without intermediate commits.
## Each source_changes value is an Array of StatModifier; an empty array removes that source.
## Results include changed effective values (old/new). A bound ActorLife maximum change
## includes life (before/after HP, old_max/new_max, signed actual and reason=max_changed).
## While accumulating PERCENT_MULTIPLY factors in (priority, source_id, modifier_id)
## order and applying their product to the additive result, two nonzero operands
## rounding to zero reject the batch with reason "multiply_underflow". This check
## precedes overrides and clamps. Explicit zero and nonzero subnormal results are
## allowed subject to the stat domain. The PERCENT_ADD step is unchanged.
## Rejected batches return empty changes and no life entry, leaving all attributes,
## sources and HP unchanged. This also applies when removing a source.
func apply_batch(base_changes: Dictionary, source_changes: Dictionary) -> Dictionary:
	var staged := {}
	var result := _prepare_batch(base_changes, source_changes, staged)
	if result.status == Status.SUCCESS:
		_commit_prepared(staged, result)
	return result


## Validate the identical complete candidate with the same rejection reasons as
## apply_batch, without mutating base, sources, cached values or HP.
func validate_batch(base_changes: Dictionary, source_changes: Dictionary) -> Dictionary:
	return _prepare_batch(base_changes, source_changes, {})


# Admission queries and conditional writes must not dispatch to user overrides during validation,
# copying, source comparison or evaluation. Use typed native get_script calls
# so a script cannot shadow that method. Leave malformed data to _prepare_batch.
func _has_only_builtin_stat_scripts(source_changes: Dictionary) -> bool:
	for definition: StatDefinition in _definitions.values():
		if definition.get_script() != StatDefinition:
			return false
	for sources: Dictionary in [_sources, source_changes]:
		for group: Variant in sources.values():
			if not group is Array:
				continue
			for entry: Variant in group:
				if entry is StatModifier and (entry as StatModifier).get_script() != StatModifier:
					return false
	return true


func _prepare_batch(base_changes: Dictionary, source_changes: Dictionary, staged: Dictionary) -> Dictionary:
	if not _initialized:
		return _rejected("not_configured")
	var next_base := _base.duplicate()
	var next_sources := _sources.duplicate()
	var affected: Dictionary = {}
	for key in base_changes:
		if typeof(key) != TYPE_STRING or not _definitions.has(key):
			return _rejected("unknown_stat_id")
		var definition: StatDefinition = _definitions[key]
		var raw: Variant = base_changes[key]
		if not _numeric(raw) or not definition.contains(float(raw)):
			return _rejected("invalid_base")
		if float(raw) != _base[key]:
			next_base[key] = float(raw)
			affected[key] = true
	for source_id in source_changes:
		if typeof(source_id) != TYPE_STRING or String(source_id).strip_edges().is_empty():
			return _rejected("empty_or_invalid_source_id")
		if not source_changes[source_id] is Array:
			return _rejected("invalid_source_modifiers")
		var supplied: Array = source_changes[source_id]
		var copied: Array[StatModifier] = []
		var keys: Dictionary = {}
		for raw in supplied:
			if not raw is StatModifier:
				return _rejected("invalid_modifier")
			var modifier: StatModifier = raw
			if modifier.source_id != source_id or modifier.modifier_id.strip_edges().is_empty():
				return _rejected("invalid_modifier_key")
			if not _definitions.has(modifier.stat_id):
				return _rejected("unknown_stat_id")
			if not is_finite(modifier.value) or not is_finite(modifier.remaining_duration):
				return _rejected("non_finite_modifier")
			if modifier.operation not in [
				StatModifierDefinition.Operation.FLAT_ADD, StatModifierDefinition.Operation.PERCENT_ADD,
				StatModifierDefinition.Operation.PERCENT_MULTIPLY, StatModifierDefinition.Operation.OVERRIDE,
				StatModifierDefinition.Operation.CLAMP_MIN, StatModifierDefinition.Operation.CLAMP_MAX
			]:
				return _rejected("invalid_operation")
			if modifier.operation == StatModifierDefinition.Operation.PERCENT_MULTIPLY and modifier.value < 0.0:
				return _rejected("negative_factor")
			var modifier_ids: Dictionary = keys.get(modifier.stat_id, {})
			if modifier_ids.has(modifier.modifier_id):
				return _rejected("duplicate_modifier_key")
			modifier_ids[modifier.modifier_id] = true
			keys[modifier.stat_id] = modifier_ids
			copied.append(modifier.copy())
		copied.sort_custom(_canonical_before)
		var old: Array = _sources.get(source_id, [])
		if _same_modifiers(old, copied):
			continue
		for modifier: StatModifier in old:
			affected[modifier.stat_id] = true
		for modifier in copied:
			affected[modifier.stat_id] = true
		if copied.is_empty():
			next_sources.erase(source_id)
		else:
			next_sources[source_id] = copied
	if affected.is_empty():
		return _result(Status.NO_CHANGE)
	var ids: Array = affected.keys()
	ids.sort()
	var next_values := _values.duplicate()
	var changes: Dictionary = {}
	for id in ids:
		var definition: StatDefinition = _definitions[id]
		var evaluated := _evaluate(definition, next_base[id], next_sources)
		if evaluated.status == Status.REJECTED:
			return evaluated
		# The maximum can hit a floor even when its effective value does not change.
		if evaluated.lower_clamped and _life != null:
			var bound := _life.get_ref() as ActorLife
			if bound != null and id == bound._max_id:
				staged.max_lower_clamped = true
		next_values[id] = evaluated.value
		if _values[id] != evaluated.value:
			changes[id] = {"old": _values[id], "new": evaluated.value}
	var result := {"status": Status.SUCCESS, "reason": "", "changes": changes}
	var life: ActorLife = _life.get_ref() if _life != null else null
	if life != null and changes.has(life._max_id):
		var limit: Dictionary = changes[life._max_id]
		var candidate := life._max_candidate(limit.old, limit.new)
		if candidate.is_empty():
			return _rejected("invalid_life_maximum")
		result.life = candidate
	staged.base = next_base
	staged.sources = next_sources
	staged.values = next_values
	return result


func _commit_prepared(staged: Dictionary, result: Dictionary) -> void:
	if result.has("life"):
		var life := _life.get_ref() as ActorLife
		life._hp = result.life.after
	_base = staged.base
	_sources = staged.sources
	_values = staged.values


func _evaluate(definition: StatDefinition, base: float, sources: Dictionary) -> Dictionary:
	var modifiers: Array[StatModifier] = []
	for source_id in sources:
		for modifier: StatModifier in sources[source_id]:
			if modifier.stat_id == definition.stat_id:
				modifiers.append(modifier)
	modifiers.sort_custom(_before)
	var flat := 0.0
	var percent := 0.0
	var factor := 1.0
	var override_value: Variant = null
	var lower := -INF
	var upper := INF
	for modifier in modifiers:
		match modifier.operation:
			StatModifierDefinition.Operation.FLAT_ADD:
				flat += modifier.value
			StatModifierDefinition.Operation.PERCENT_ADD:
				percent += modifier.value
			StatModifierDefinition.Operation.PERCENT_MULTIPLY:
				var next_factor := factor * modifier.value
				if _multiply_underflow(factor, modifier.value, next_factor):
					return _rejected("multiply_underflow")
				factor = next_factor
			StatModifierDefinition.Operation.OVERRIDE:
				override_value = modifier.value
			StatModifierDefinition.Operation.CLAMP_MIN:
				lower = maxf(lower, modifier.value)
			StatModifierDefinition.Operation.CLAMP_MAX:
				upper = minf(upper, modifier.value)
		if not is_finite(flat) or not is_finite(percent) or not is_finite(factor):
			return _rejected("non_finite_intermediate")
	var value := base + flat
	var additive_factor := 1.0 + percent
	if not is_finite(value) or not is_finite(additive_factor):
		return _rejected("non_finite_intermediate")
	value *= additive_factor
	if not is_finite(value):
		return _rejected("non_finite_intermediate")
	var product := value * factor
	if _multiply_underflow(value, factor, product):
		return _rejected("multiply_underflow")
	value = product
	if not is_finite(value):
		return _rejected("non_finite_intermediate")
	if override_value != null:
		value = float(override_value)
	var intersect_min := maxf(lower, definition.min_value)
	var intersect_max := minf(upper, definition.max_value)
	if intersect_min > intersect_max or (intersect_min == intersect_max and not definition.contains(intersect_min)):
		return _rejected("empty_clamp_intersection")
	var clamped := clampf(value, lower, upper)
	var resolved: Variant = definition.resolve_effective(clamped)
	if resolved == null or float(resolved) < lower or float(resolved) > upper:
		return _rejected("effective_value_outside_domain")
	return {"status": Status.SUCCESS, "reason": "", "value": resolved,
		"lower_clamped": clamped > value or float(resolved) > clamped}


func _multiply_underflow(left: float, right: float, product: float) -> bool:
	return product == 0.0 and left != 0.0 and right != 0.0


func _canonical_before(a: StatModifier, b: StatModifier) -> bool:
	return a.stat_id < b.stat_id if a.stat_id != b.stat_id else _before(a, b)


func _before(a: StatModifier, b: StatModifier) -> bool:
	if a.priority != b.priority:
		return a.priority < b.priority
	if a.source_id != b.source_id:
		return a.source_id < b.source_id
	return a.modifier_id < b.modifier_id


func _same_modifiers(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for index in a.size():
		if a[index].to_save_data() != b[index].to_save_data():
			return false
	return true


func _numeric(value: Variant) -> bool:
	return typeof(value) in [TYPE_INT, TYPE_FLOAT] and is_finite(float(value))


func _result(status: Status) -> Dictionary:
	return {"status": status, "reason": "", "changes": {}}


func _rejected(reason: String) -> Dictionary:
	return {"status": Status.REJECTED, "reason": reason, "changes": {}}
