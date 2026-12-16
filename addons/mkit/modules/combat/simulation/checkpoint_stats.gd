extends RefCounted

const V = preload("checkpoint_values.gd")


static func capture(actor: CombatRuntime.ActorRecord) -> Dictionary:
	var block := actor.stats
	var stats := []
	for definition: StatDefinition in block._definitions.values():
		var id := definition.stat_id
		stats.append({"stat_id": id, "required": definition.required,
			"default_value": null if is_nan(definition.default_value) else V.bits(definition.default_value),
			"min_value": null if definition.min_value == -INF else V.bits(definition.min_value),
			"max_value": null if definition.max_value == INF else V.bits(definition.max_value),
			"min_inclusive": definition.min_inclusive, "max_inclusive": definition.max_inclusive,
			"min_policy": definition.min_policy, "max_policy": definition.max_policy,
			"base": V.bits(block._base[id]), "effective": V.bits(block._values[id])})
	var modifiers := []
	for m in block.modifiers_snapshot():
		modifiers.append({"stat_id": m.stat_id, "source_id": m.source_id, "modifier_id": m.modifier_id,
			"operation": m.operation, "priority": str(m.priority), "value": V.bits(m.value),
			"remaining_duration": V.bits(m.remaining_duration), "restored_by_owner": m.restored_by_owner,
			"tags": m.tags.duplicate()})
	return {"actor_id": actor.id, "lifetime": "runtime" if actor.lifetime == null else "context",
		"bound": actor.context != null, "stats": stats, "modifiers": modifiers,
		"max_id": actor.life._max_id, "max_policy": actor.life._policy, "hp": V.bits(actor.life.current_hp())}


static func _definition(row: Variant) -> StatDefinition:
	if not V.row(row, ["stat_id", "required", "default_value", "min_value", "max_value",
			"min_inclusive", "max_inclusive", "min_policy", "max_policy", "base", "effective"]):
		return null
	if (not row.stat_id is String or not row.required is bool
			or not row.min_inclusive is bool or not row.max_inclusive is bool
			or not row.min_policy is int or not row.max_policy is int or not row.effective is String):
		return null
	var d := StatDefinition.new()
	d.stat_id = row.stat_id
	d.required = row.required
	if typeof(row.default_value) != TYPE_NIL:
		d.default_value = V.number(row.default_value)
		if not is_finite(d.default_value):
			return null
	if typeof(row.min_value) != TYPE_NIL:
		d.min_value = V.number(row.min_value)
	if typeof(row.max_value) != TYPE_NIL:
		d.max_value = V.number(row.max_value)
	d.min_inclusive = row.min_inclusive
	d.max_inclusive = row.max_inclusive
	d.min_policy = row.min_policy
	d.max_policy = row.max_policy
	return d


static func _modifier(row: Variant) -> StatModifier:
	if not V.row(row, ["source_id", "stat_id", "modifier_id", "operation", "priority",
			"value", "remaining_duration", "restored_by_owner", "tags"]):
		return null
	var priority: Variant = V.decimal(row.priority)
	if (not row.source_id is String or not row.stat_id is String or not row.modifier_id is String
			or not row.operation is int or priority == null or not row.restored_by_owner is bool or not row.tags is Array):
		return null
	var m := StatModifier.new()
	m.source_id = row.source_id
	m.stat_id = row.stat_id
	m.modifier_id = row.modifier_id
	m.operation = row.operation
	m.priority = priority
	m.value = V.number(row.value)
	m.remaining_duration = V.number(row.remaining_duration)
	m.restored_by_owner = row.restored_by_owner
	for tag: Variant in row.tags:
		if not tag is String:
			return null
		m.tags.append(tag)
	return m


static func decode(row: Variant, context: CombatContext) -> CombatRuntime.ActorRecord:
	if not V.row(row, ["actor_id", "lifetime", "bound", "stats", "modifiers", "max_id", "max_policy", "hp"]):
		return null
	if (not row.actor_id is String or not row.lifetime is String or row.lifetime not in ["context", "runtime"]
			or not row.bound is bool or not row.stats is Array or not row.modifiers is Array or not row.max_id is String):
		return null
	var actor := CombatRuntime.ActorRecord.new()
	actor.id = row.actor_id
	actor.lifetime = context if row.lifetime == "context" else null
	actor.context = context if row.bound else null
	var block := actor.stats
	var definitions: Array[StatDefinition] = []
	var bases := {}
	for stat: Variant in row.stats:
		var d := _definition(stat)
		if d == null:
			return null
		definitions.append(d)
		bases[d.stat_id] = V.number(stat.base)
	if block.configure(definitions, bases).status != StatBlock.Status.SUCCESS:
		return null

	# Apply the complete source set before binding life. Replaying changes on
	# a bound block would change HP under ADD_MAX_INCREASE.
	var sources := {}
	var affected := {}
	var previous: StatModifier
	for item: Variant in row.modifiers:
		var m := _modifier(item)
		if m == null or (previous != null and not block._canonical_before(previous, m)):
			return null
		previous = m
		if not sources.has(m.source_id):
			sources[m.source_id] = []
		sources[m.source_id].append(m)
		affected[m.stat_id] = true
	if not sources.is_empty() and block.apply_batch({}, sources).status != StatBlock.Status.SUCCESS:
		return null
	for stat: Dictionary in row.stats:
		var id: String = stat.stat_id
		if V.bits(block._values[id]) == stat.effective:
			continue
		# Only an unmodified -0 may have a different bit pattern after a
		# source was removed. Keep the actual result of that evaluation.
		if affected.has(id) or stat.base != "8000000000000000":
			return null
		var computed := block._evaluate(block._definitions[id], bases[id], {})
		if computed.status != StatBlock.Status.SUCCESS or V.bits(computed.value) != stat.effective:
			return null
		block._values[id] = computed.value
	if not actor.life.configure(block, row.max_id, V.number(row.hp), row.max_policy, true):
		return null
	return actor
