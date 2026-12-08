class_name StatusLedger
extends RefCounted
## Pure-value status ledger driven by caller-supplied integer logical milliseconds.
##
## The ledger records status instances keyed by [code](target_key, status_id, source_key)[/code],
## applies one of four stack rules and yields periodic ticks and expirations one at a time in
## the global order [code](due_ms, kind, ordinal)[/code], where every tick at a millisecond
## precedes every expiration at that millisecond. It owns no clock, reads no frame delta,
## registers no service and executes no effect: callers settle damage, healing and modifiers
## after receiving an event. There are no callbacks, so no public method can reenter.
## [br][br]
## Every instance row returned by any method is an independent Dictionary copy with
## [code]instance_id[/code] ([code]"status_N"[/code]), [code]target_key[/code],
## [code]source_key[/code], [code]status_id[/code], [code]duration_ms[/code],
## [code]period_ms[/code], [code]stack_rule[/code], [code]max_stacks[/code],
## [code]payload[/code], [code]stacks[/code], [code]applied_ms[/code],
## [code]expires_ms[/code], [code]next_tick_ms[/code] ([code]-1[/code] without a period) and
## [code]tick_count[/code]. When [code]period_ms > 0[/code],
## [code]next_tick_ms == applied_ms + (tick_count + 1) * period_ms[/code]; a tick is pending
## only while [code]next_tick_ms <= expires_ms[/code].
## [br][br]
## A rejected call returns [code]{"result": "rejected", "reason": code}[/code] and changes no
## state: instances, stacks, timing, pending events, the ordinal counter and the time cursor all
## keep their values. Arguments are received as Variant and checked with exact
## [code]typeof[/code]: times, durations, stacks and capacity must be [code]int[/code], keys and
## IDs non-empty [code]String[/code], specs and snapshots [code]Dictionary[/code].
## Not thread-safe; one owner drives it from one thread.

## Stack rule shared by every instance under one merge key. Snapshots store the numeric values,
## which are part of the public contract.
enum StackRule {
	## Keep the instance and its phase; reset expiry to now + duration.
	REFRESH = 0,
	## Add stacks up to max_stacks, keep the phase and reset expiry to now + duration.
	ADD_STACK = 1,
	## End the existing instance with reason "replaced" and create a new one with a new phase.
	REPLACE = 2,
	## Always create a new one-stack instance; at max_stacks the lowest ordinal ends with
	## reason "capacity_replaced".
	INDEPENDENT = 3,
}

## Snapshot format accepted by [method restore].
const SNAPSHOT_FORMAT := 1
## Largest logical millisecond, duration or ordinal bound, 2^62 - 1.
const MAX_MS := 4611686018427387903
## Largest instance capacity accepted by [method create] and [method restore], 2^20.
const MAX_CAPACITY := 1048576
## Largest max_stacks value, 2^31 - 1.
const MAX_STACKS := 2147483647
## Deepest container nesting allowed in a payload; the outermost container is level 1.
const MAX_PAYLOAD_DEPTH := 16

## Exact key set of an apply spec.
const _SPEC_KEYS := ["status_id", "duration_ms", "period_ms", "stack_rule", "max_stacks", "payload"]
## Exact key set of an instance row.
const _ROW_KEYS := ["instance_id", "target_key", "source_key", "status_id", "duration_ms",
	"period_ms", "stack_rule", "max_stacks", "payload", "stacks", "applied_ms", "expires_ms",
	"next_tick_ms", "tick_count"]
## Exact top-level key set of a snapshot.
const _SNAPSHOT_KEYS := ["format", "capacity", "now_ms", "next_ordinal", "instances"]
## Instance IDs are this prefix followed by the decimal ordinal without leading zeros.
const _ID_PREFIX := "status_"
## Heap tie-break key: (kind << 62) | ordinal with kind 0 for a tick and 1 for an expiry.
## Ordinals stay below MAX_MS = 2^62 - 1, so the key orders (kind, ordinal) within one int.
const _EXPIRE_ORDER := 1 << 62

class _Entry:
	var ordinal: int
	var instance_id: String
	var merge_key: String
	var target_key: String
	var source_key: String
	var status_id: String
	var duration_ms: int
	var period_ms: int
	var stack_rule: int
	var max_stacks: int
	var payload: Variant
	var stacks: int
	var applied_ms: int
	var expires_ms: int
	var next_tick_ms: int
	var tick_count: int
	# Position of the instance's single event in the heap arrays.
	var heap_index := -1

var _capacity := 0
var _cursor := 0
var _next_ordinal := 1
# Ordering invariant: entries enter every index below only on creation, and creation always
# takes the next (largest) ordinal; restore inserts rows in strictly ascending ordinal order.
# Dictionary iteration follows insertion and erasure keeps the remaining order, so every
# iteration below is ascending ordinal order without sorting.
var _entries := {}    # ordinal -> _Entry
var _by_id := {}      # instance_id -> _Entry
var _by_key := {}     # merge key -> {ordinal: _Entry}
var _by_target := {}  # target_key -> {ordinal: _Entry}
var _by_source := {}  # source_key -> {ordinal: _Entry}
# Indexed binary min-heap holding exactly one event per instance: the next tick while one is
# pending (next_tick_ms <= expires_ms), otherwise the expiry. Slot i orders by
# (_heap_due[i], _heap_order[i]); keys are unique because the order key embeds the ordinal.
var _heap: Array[_Entry] = []
var _heap_due := PackedInt64Array()
var _heap_order := PackedInt64Array()


## Return an empty ledger (time cursor 0, next ordinal 1) holding at most [param capacity] live
## instances, or [code]null[/code] unless [param capacity] is an int in [1, MAX_CAPACITY].
## A bare [code]StatusLedger.new()[/code] is not part of the contract; it has capacity 0 and
## rejects every application that would add an instance with [code]capacity_exceeded[/code].
static func create(capacity: Variant) -> StatusLedger:
	if typeof(capacity) != TYPE_INT or capacity < 1 or capacity > MAX_CAPACITY:
		return null
	var ledger := StatusLedger.new()
	ledger._capacity = capacity
	return ledger


## Return a new ledger equal to the one that produced [param snapshot], or [code]null[/code] when
## any key set, exact type, range, ordinal, timing, phase, stack or merge-key invariant fails.
## The snapshot may contain unconsumed events at or before its [code]now_ms[/code]. The argument
## is only read; no existing ledger is affected either way.
static func restore(snapshot: Variant) -> StatusLedger:
	if typeof(snapshot) != TYPE_DICTIONARY or not _has_exact_keys(snapshot, _SNAPSHOT_KEYS):
		return null
	var format: Variant = snapshot["format"]
	var capacity: Variant = snapshot["capacity"]
	var now: Variant = snapshot["now_ms"]
	var next_ordinal: Variant = snapshot["next_ordinal"]
	var rows: Variant = snapshot["instances"]
	if typeof(format) != TYPE_INT or format != SNAPSHOT_FORMAT:
		return null
	if typeof(capacity) != TYPE_INT or capacity < 1 or capacity > MAX_CAPACITY:
		return null
	if not _is_time(now):
		return null
	if typeof(next_ordinal) != TYPE_INT or next_ordinal < 1 or next_ordinal > MAX_MS:
		return null
	if typeof(rows) != TYPE_ARRAY or rows.size() > capacity:
		return null
	var entries: Array[_Entry] = []
	var keys := {}  # merge key -> [stack_rule, max_stacks, count]
	var previous := 0
	for row: Variant in rows:
		var entry := _entry_from_row(row, now)
		if entry == null or entry.ordinal <= previous or entry.ordinal >= next_ordinal:
			return null
		previous = entry.ordinal
		var group: Variant = keys.get(entry.merge_key)
		if group == null:
			keys[entry.merge_key] = [entry.stack_rule, entry.max_stacks, 1]
		else:
			if group[0] != entry.stack_rule or group[1] != entry.max_stacks:
				return null
			group[2] += 1
			if entry.stack_rule != StackRule.INDEPENDENT or group[2] > entry.max_stacks:
				return null
		entries.append(entry)
	var ledger := StatusLedger.new()
	ledger._capacity = capacity
	ledger._cursor = now
	ledger._next_ordinal = next_ordinal
	# Validated entries are in ascending ordinal order (see the ordering invariant).
	for entry: _Entry in entries:
		ledger._index(entry)
	return ledger


## Apply [param spec] once to the key [code](target_key, spec.status_id, source_key)[/code] at
## logical time [param now_ms] with [param stacks] stacks. [param spec] holds exactly
## [code]status_id[/code] (non-empty String), [code]duration_ms[/code] (int in [1, MAX_MS]),
## [code]period_ms[/code] (0 for none, else int in [1, duration_ms]), [code]stack_rule[/code]
## ([enum StackRule] value), [code]max_stacks[/code] (int in [1, MAX_STACKS]) and
## [code]payload[/code] (null, bool, int, finite float, String, or untyped Array / String-keyed
## untyped Dictionary of those, at most MAX_PAYLOAD_DEPTH levels deep; deep-copied in and out).
## [br][br]
## Accepted: [code]{"result": "created" | "stacked" | "refreshed" | "replaced", "instance": row,
## "ended": [row + "reason"]}[/code] with at most one ended row ([code]"replaced"[/code] or
## [code]"capacity_replaced"[/code]); the cursor becomes [param now_ms]. Events due exactly at
## [param now_ms] that were not yet consumed do not block the call and are judged on the state
## after it: a refreshed or stacked instance keeps its pending tick (carrying the new stacks)
## and drops its superseded expiry; an instance ended here loses its pending events.
## [br][br]
## Rejection reasons, first failing check reported: [code]invalid_time[/code] (not an int in
## [0, MAX_MS], or [code]now_ms + duration_ms > MAX_MS[/code] once the spec is readable),
## [code]time_regressed[/code], [code]invalid_key[/code], [code]invalid_spec[/code],
## [code]unsupported_stack_rule[/code], [code]invalid_payload[/code],
## [code]invalid_stacks[/code] (not an int in [1, max_stacks], or not 1 for INDEPENDENT),
## [code]due_pending[/code] (an unconsumed event is due strictly before [param now_ms]),
## [code]spec_conflict[/code] (existing instances under the key use another stack_rule or
## max_stacks, or for REFRESH / ADD_STACK another duration_ms, period_ms or type-strict payload),
## [code]capacity_exceeded[/code] and [code]ordinal_exhausted[/code].
func apply(now_ms: Variant, target_key: Variant, source_key: Variant, spec: Variant, stacks: Variant = 1) -> Dictionary:
	if not _is_time(now_ms):
		return _reject("invalid_time")
	if now_ms < _cursor:
		return _reject("time_regressed")
	if not _is_key(target_key) or not _is_key(source_key):
		return _reject("invalid_key")
	if not _is_spec(spec):
		return _reject("invalid_spec")
	var duration: int = spec["duration_ms"]
	var period: int = spec["period_ms"]
	var max_stacks: int = spec["max_stacks"]
	var rule: Variant = spec["stack_rule"]
	if now_ms + duration > MAX_MS:
		return _reject("invalid_time")
	if typeof(rule) != TYPE_INT or rule < StackRule.REFRESH or rule > StackRule.INDEPENDENT:
		return _reject("unsupported_stack_rule")
	if not _is_payload(spec["payload"], 1):
		return _reject("invalid_payload")
	if typeof(stacks) != TYPE_INT or stacks < 1 or stacks > max_stacks \
			or (rule == StackRule.INDEPENDENT and stacks != 1):
		return _reject("invalid_stacks")
	if not _heap.is_empty() and _heap_due[0] < now_ms:
		return _reject("due_pending")
	var key := _merge_key(target_key, spec["status_id"], source_key)
	var group: Dictionary = _by_key.get(key, {})
	var current: _Entry = null
	for ordinal: int in group:
		current = group[ordinal]  # The lowest ordinal; a key's entries share rule and max_stacks.
		break
	if current != null:
		if current.stack_rule != rule or current.max_stacks != max_stacks:
			return _reject("spec_conflict")
		if (rule == StackRule.REFRESH or rule == StackRule.ADD_STACK) and (
				current.duration_ms != duration or current.period_ms != period
				or not _same_value(current.payload, spec["payload"])):
			return _reject("spec_conflict")
	var evicted: _Entry = null
	if current != null and (rule == StackRule.REPLACE
			or (rule == StackRule.INDEPENDENT and group.size() >= max_stacks)):
		evicted = current
	var creates: bool = current == null or rule == StackRule.REPLACE or rule == StackRule.INDEPENDENT
	var added := 1 if creates and evicted == null else 0
	if _entries.size() + added > _capacity:
		return _reject("capacity_exceeded")
	if creates and _next_ordinal >= MAX_MS:
		return _reject("ordinal_exhausted")

	# Every check has passed; commit.
	_cursor = now_ms
	var ended := []
	if evicted != null:
		var row := _row(evicted)
		row["reason"] = "replaced" if rule == StackRule.REPLACE else "capacity_replaced"
		ended.append(row)
		_unindex(evicted)
	if creates:
		var entry := _Entry.new()
		entry.ordinal = _next_ordinal
		_next_ordinal += 1
		entry.instance_id = _ID_PREFIX + str(entry.ordinal)
		entry.merge_key = key
		entry.target_key = target_key
		entry.source_key = source_key
		entry.status_id = spec["status_id"]
		entry.duration_ms = duration
		entry.period_ms = period
		entry.stack_rule = rule
		entry.max_stacks = max_stacks
		entry.payload = _copy(spec["payload"])
		entry.stacks = stacks
		entry.applied_ms = now_ms
		entry.expires_ms = now_ms + duration
		entry.next_tick_ms = now_ms + period if period > 0 else -1
		entry.tick_count = 0
		_index(entry)
		return {"result": "replaced" if evicted != null and rule == StackRule.REPLACE else "created",
			"instance": _row(entry), "ended": ended}
	var result := "refreshed"
	if rule == StackRule.ADD_STACK and current.stacks < max_stacks:
		current.stacks = mini(current.stacks + stacks, max_stacks)
		result = "stacked"
	current.expires_ms = now_ms + duration
	_reschedule(current)
	return {"result": result, "instance": _row(current), "ended": ended}


## Pop the single earliest event due at or before [param through_ms] in
## [code](due_ms, tick before expire, ordinal)[/code] order. [param through_ms] must be an int in
## [0, MAX_MS] not below the cursor ([code]invalid_time[/code], [code]time_regressed[/code]);
## once accepted the cursor becomes [param through_ms] even when nothing is due.
## Returns [code]{}[/code] when nothing is due;
## [code]{"result": "tick", "due_ms": d, "tick_index": k, "instance": row}[/code] for a periodic
## tick, where k counts from 1 and the row already shows the advanced phase and the stacks at
## the tick; or [code]{"result": "expired", "due_ms": d, "instance": row}[/code] for an expiry,
## which removes the instance. A tick due at the expiry millisecond is yielded before the expiry;
## a partial final period yields nothing. Consumed events are never yielded again.
func next_due(through_ms: Variant) -> Dictionary:
	# Hot path: the checks of _is_time and _schedule are inlined here.
	if typeof(through_ms) != TYPE_INT or through_ms < 0 or through_ms > MAX_MS:
		return _reject("invalid_time")
	if through_ms < _cursor:
		return _reject("time_regressed")
	_cursor = through_ms
	if _heap.is_empty() or _heap_due[0] > through_ms:
		return {}
	var entry := _heap[0]
	var due := _heap_due[0]
	if _heap_order[0] >= _EXPIRE_ORDER:
		_unindex(entry)
		return {"result": "expired", "due_ms": due, "instance": _row(entry)}
	entry.tick_count += 1
	entry.next_tick_ms += entry.period_ms
	# The next event is a later tick or an expiry no earlier than this tick, so it only sinks.
	if entry.next_tick_ms <= entry.expires_ms:
		_heap_due[0] = entry.next_tick_ms
	else:
		_heap_due[0] = entry.expires_ms
		_heap_order[0] = _EXPIRE_ORDER | entry.ordinal
	_sift_down(0)
	return {"result": "tick", "due_ms": due, "tick_index": entry.tick_count, "instance": _row(entry)}


## Remove the instance with ID [param instance_id] without reading or moving the time cursor or
## requiring due events to be consumed first, discarding its unconsumed events. Returns
## [code]{"result": "removed", "removed": [row]}[/code], with an empty array when no such
## instance exists; rejects with [code]invalid_key[/code] unless the ID is a non-empty String.
func remove_instance(instance_id: Variant) -> Dictionary:
	if not _is_key(instance_id):
		return _reject("invalid_key")
	var entry: _Entry = _by_id.get(instance_id)
	return _remove_all([entry] if entry != null else [])


## Remove every instance on [param target_key] like [method remove_instance], returning the
## removed rows in ascending ordinal order.
func remove_target(target_key: Variant) -> Dictionary:
	if not _is_key(target_key):
		return _reject("invalid_key")
	return _remove_all(_by_target.get(target_key, {}).values())


## Remove every instance applied by [param source_key] like [method remove_instance], returning
## the removed rows in ascending ordinal order.
func remove_source(source_key: Variant) -> Dictionary:
	if not _is_key(source_key):
		return _reject("invalid_key")
	return _remove_all(_by_source.get(source_key, {}).values())


## Remove every instance, returning [code]{"result": "removed", "removed": rows}[/code] in
## ascending ordinal order. The time cursor and the ordinal counter are kept, so ordinals are
## never reused.
func clear() -> Dictionary:
	var removed := []
	for entry: _Entry in _entries.values():
		removed.append(_row(entry))
	_entries.clear()
	_by_id.clear()
	_by_key.clear()
	_by_target.clear()
	_by_source.clear()
	_heap.clear()
	_heap_due.clear()
	_heap_order.clear()
	return {"result": "removed", "removed": removed}


## Return copies of every live instance row on [param target_key] in ascending ordinal order,
## or an empty array for an unknown or invalid key. Changes no state.
func read_target(target_key: Variant) -> Array:
	var rows := []
	if _is_key(target_key):
		for entry: _Entry in _by_target.get(target_key, {}).values():
			rows.append(_row(entry))
	return rows


## Return the number of live instances.
func size() -> int:
	return _entries.size()


## Return an independent value copy
## [code]{"format": 1, "capacity": int, "now_ms": int, "next_ordinal": int, "instances": rows}[/code]
## with rows in strictly ascending ordinal order. Snapshots contain only null, bool, int, float,
## String, Array and Dictionary; persist them with an encoding that keeps int distinct from
## float (such as var_to_bytes), because [method restore] rejects floats in int fields.
func snapshot() -> Dictionary:
	var rows := []
	for entry: _Entry in _entries.values():
		rows.append(_row(entry))
	return {"format": SNAPSHOT_FORMAT, "capacity": _capacity, "now_ms": _cursor,
		"next_ordinal": _next_ordinal, "instances": rows}


# ---------------------------------------------------------------------------
# Indexes and heap

func _index(entry: _Entry) -> void:
	_entries[entry.ordinal] = entry
	_by_id[entry.instance_id] = entry
	_group(_by_key, entry.merge_key)[entry.ordinal] = entry
	_group(_by_target, entry.target_key)[entry.ordinal] = entry
	_group(_by_source, entry.source_key)[entry.ordinal] = entry
	entry.heap_index = _heap.size()
	_heap.append(entry)
	_heap_due.append(0)
	_heap_order.append(0)
	_schedule(entry)
	_sift_up(entry.heap_index)


func _unindex(entry: _Entry) -> void:
	_entries.erase(entry.ordinal)
	_by_id.erase(entry.instance_id)
	_ungroup(_by_key, entry.merge_key, entry.ordinal)
	_ungroup(_by_target, entry.target_key, entry.ordinal)
	_ungroup(_by_source, entry.source_key, entry.ordinal)
	var index := entry.heap_index
	var last := _heap.size() - 1
	entry.heap_index = -1
	var moved: _Entry = null
	if index != last:
		moved = _heap[last]
		_move(last, index)
	_heap.resize(last)
	_heap_due.resize(last)
	_heap_order.resize(last)
	if moved != null:
		_sift_up(index)
		_sift_down(moved.heap_index)


func _remove_all(entries: Array) -> Dictionary:
	var removed := []
	for entry: _Entry in entries:
		removed.append(_row(entry))
		_unindex(entry)
	return {"result": "removed", "removed": removed}


static func _group(index: Dictionary, key: String) -> Dictionary:
	var group: Variant = index.get(key)
	if group == null:
		group = {}
		index[key] = group
	return group


static func _ungroup(index: Dictionary, key: String, ordinal: int) -> void:
	var group: Dictionary = index[key]
	group.erase(ordinal)
	if group.is_empty():
		index.erase(key)


# Store the event key of [param entry] in its heap slot without restoring heap order.
func _schedule(entry: _Entry) -> void:
	var index := entry.heap_index
	if entry.period_ms > 0 and entry.next_tick_ms <= entry.expires_ms:
		_heap_due[index] = entry.next_tick_ms
		_heap_order[index] = entry.ordinal
	else:
		_heap_due[index] = entry.expires_ms
		_heap_order[index] = _EXPIRE_ORDER | entry.ordinal


func _reschedule(entry: _Entry) -> void:
	_schedule(entry)
	var index := entry.heap_index
	_sift_up(index)
	_sift_down(entry.heap_index)


func _move(from: int, to: int) -> void:
	var moved := _heap[from]
	_heap[to] = moved
	_heap_due[to] = _heap_due[from]
	_heap_order[to] = _heap_order[from]
	moved.heap_index = to


# The comparisons below inline (due, order) tuple comparison on the heap arrays.
func _sift_up(index: int) -> void:
	var entry := _heap[index]
	var due := _heap_due[index]
	var order := _heap_order[index]
	while index > 0:
		var parent := (index - 1) >> 1
		var parent_due := _heap_due[parent]
		if due > parent_due or (due == parent_due and order > _heap_order[parent]):
			break
		_move(parent, index)
		index = parent
	_heap[index] = entry
	_heap_due[index] = due
	_heap_order[index] = order
	entry.heap_index = index


func _sift_down(index: int) -> void:
	var count := _heap.size()
	var entry := _heap[index]
	var due := _heap_due[index]
	var order := _heap_order[index]
	var child := 2 * index + 1
	while child < count:
		var child_due := _heap_due[child]
		var child_order := _heap_order[child]
		var right := child + 1
		if right < count:
			var right_due := _heap_due[right]
			if right_due < child_due or (right_due == child_due and _heap_order[right] < child_order):
				child = right
				child_due = right_due
				child_order = _heap_order[right]
		if due < child_due or (due == child_due and order < child_order):
			break
		var moved := _heap[child]
		_heap[index] = moved
		_heap_due[index] = child_due
		_heap_order[index] = child_order
		moved.heap_index = index
		index = child
		child = 2 * index + 1
	_heap[index] = entry
	_heap_due[index] = due
	_heap_order[index] = order
	entry.heap_index = index


# ---------------------------------------------------------------------------
# Values

static func _row(entry: _Entry) -> Dictionary:
	return {
		"instance_id": entry.instance_id,
		"target_key": entry.target_key,
		"source_key": entry.source_key,
		"status_id": entry.status_id,
		"duration_ms": entry.duration_ms,
		"period_ms": entry.period_ms,
		"stack_rule": entry.stack_rule,
		"max_stacks": entry.max_stacks,
		"payload": _copy(entry.payload),
		"stacks": entry.stacks,
		"applied_ms": entry.applied_ms,
		"expires_ms": entry.expires_ms,
		"next_tick_ms": entry.next_tick_ms,
		"tick_count": entry.tick_count,
	}


# Validate one snapshot row against cursor [param now] and build its entry, or return null.
static func _entry_from_row(row: Variant, now: int) -> _Entry:
	if typeof(row) != TYPE_DICTIONARY or not _has_exact_keys(row, _ROW_KEYS):
		return null
	var ordinal := _parse_ordinal(row["instance_id"])
	if ordinal < 1 or not _is_key(row["target_key"]) or not _is_key(row["source_key"]):
		return null
	var spec := {}
	for key: String in _SPEC_KEYS:
		spec[key] = row[key]
	if not _is_spec(spec):
		return null
	var rule: Variant = spec["stack_rule"]
	if typeof(rule) != TYPE_INT or rule < StackRule.REFRESH or rule > StackRule.INDEPENDENT:
		return null
	if not _is_payload(spec["payload"], 1):
		return null
	for key: String in ["stacks", "applied_ms", "expires_ms", "next_tick_ms", "tick_count"]:
		if typeof(row[key]) != TYPE_INT:
			return null
	var entry := _Entry.new()
	entry.ordinal = ordinal
	entry.instance_id = row["instance_id"]
	entry.target_key = row["target_key"]
	entry.source_key = row["source_key"]
	entry.status_id = spec["status_id"]
	entry.merge_key = _merge_key(entry.target_key, entry.status_id, entry.source_key)
	entry.duration_ms = spec["duration_ms"]
	entry.period_ms = spec["period_ms"]
	entry.stack_rule = rule
	entry.max_stacks = spec["max_stacks"]
	entry.stacks = row["stacks"]
	entry.applied_ms = row["applied_ms"]
	entry.expires_ms = row["expires_ms"]
	entry.next_tick_ms = row["next_tick_ms"]
	entry.tick_count = row["tick_count"]
	if entry.stacks < 1 or entry.stacks > entry.max_stacks \
			or (rule == StackRule.INDEPENDENT and entry.stacks != 1):
		return null
	if entry.applied_ms < 0 or entry.applied_ms > now:
		return null
	if entry.expires_ms < entry.applied_ms + entry.duration_ms \
			or entry.expires_ms > now + entry.duration_ms:
		return null
	if (rule == StackRule.REPLACE or rule == StackRule.INDEPENDENT) \
			and entry.expires_ms != entry.applied_ms + entry.duration_ms:
		return null
	if entry.period_ms == 0:
		if entry.next_tick_ms != -1 or entry.tick_count != 0:
			return null
	else:
		# Divide first so tick_count * period_ms cannot overflow.
		if entry.tick_count < 0 \
				or entry.tick_count > (entry.expires_ms - entry.applied_ms) / entry.period_ms:
			return null
		var elapsed := entry.tick_count * entry.period_ms
		if entry.applied_ms + elapsed > now \
				or entry.next_tick_ms != entry.applied_ms + elapsed + entry.period_ms:
			return null
	entry.payload = _copy(spec["payload"])
	return entry


# Return N for "status_N" (decimal, no leading zero, below MAX_MS), otherwise 0.
static func _parse_ordinal(id: Variant) -> int:
	if typeof(id) != TYPE_STRING or not id.begins_with(_ID_PREFIX):
		return 0
	var digits: String = id.substr(_ID_PREFIX.length())
	var bound := str(MAX_MS)
	if digits.is_empty() or digits[0] == "0" or digits.length() > bound.length():
		return 0
	for character in digits:
		if character < "0" or character > "9":
			return 0
	# Equal-length decimal strings compare like their values; this keeps to_int in range.
	if digits.length() == bound.length() and digits >= bound:
		return 0
	return digits.to_int()


static func _merge_key(target_key: String, status_id: String, source_key: String) -> String:
	return "%d:%s%d:%s%s" % [target_key.length(), target_key, status_id.length(), status_id, source_key]


static func _is_time(value: Variant) -> bool:
	return typeof(value) == TYPE_INT and value >= 0 and value <= MAX_MS


static func _is_key(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and not value.is_empty()


static func _has_exact_keys(value: Dictionary, keys: Array) -> bool:
	if value.size() != keys.size():
		return false
	for key: Variant in value:
		if typeof(key) != TYPE_STRING or not keys.has(key):
			return false
	return true


# Check the key set and the status_id, duration_ms, period_ms and max_stacks domains.
static func _is_spec(spec: Variant) -> bool:
	if typeof(spec) != TYPE_DICTIONARY or not _has_exact_keys(spec, _SPEC_KEYS):
		return false
	var status_id: Variant = spec["status_id"]
	var duration: Variant = spec["duration_ms"]
	var period: Variant = spec["period_ms"]
	var max_stacks: Variant = spec["max_stacks"]
	if typeof(status_id) != TYPE_STRING or status_id.is_empty():
		return false
	if typeof(duration) != TYPE_INT or duration < 1 or duration > MAX_MS:
		return false
	if typeof(period) != TYPE_INT or period < 0 or period > duration:
		return false
	return typeof(max_stacks) == TYPE_INT and max_stacks >= 1 and max_stacks <= MAX_STACKS


# [param level] is the nesting level a container at this position would occupy.
static func _is_payload(value: Variant, level: int) -> bool:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return true
		TYPE_FLOAT:
			return is_finite(value)
		TYPE_ARRAY:
			if level > MAX_PAYLOAD_DEPTH or value.is_typed():
				return false
			for item: Variant in value:
				if not _is_payload(item, level + 1):
					return false
			return true
		TYPE_DICTIONARY:
			if level > MAX_PAYLOAD_DEPTH or value.is_typed():
				return false
			for key: Variant in value:
				if typeof(key) != TYPE_STRING or not _is_payload(value[key], level + 1):
					return false
			return true
	return false


static func _copy(value: Variant) -> Variant:
	if typeof(value) == TYPE_ARRAY or typeof(value) == TYPE_DICTIONARY:
		return value.duplicate(true)
	return value


# Type-strict structural equality: same Variant type, Arrays in order, Dictionaries by key set.
static func _same_value(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return false
	match typeof(a):
		TYPE_ARRAY:
			if a.size() != b.size():
				return false
			for i in a.size():
				if not _same_value(a[i], b[i]):
					return false
			return true
		TYPE_DICTIONARY:
			if a.size() != b.size():
				return false
			for key: Variant in a:
				if not b.has(key) or not _same_value(a[key], b[key]):
					return false
			return true
	return a == b


static func _reject(reason: String) -> Dictionary:
	return {"result": "rejected", "reason": reason}
