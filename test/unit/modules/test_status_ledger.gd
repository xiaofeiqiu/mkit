extends GutTest
## WS1-M03-S02 StatusLedger acceptance vectors L01-L15 (SL-AC02 to SL-AC06, SL-AC08).
##
## Expectations are the literal values hand-computed in the approved design
## docs/technical/simulation-status-ledger.md at MKit 39acfa6372c932cf9dc287bff4f329122808d037
## (section 6); they are never read back from the implementation. Vector keys are written
## (target, status, source) as in the design: _ap(L, t, target, status, source, spec) applies
## spec with status_id = status. Every checked item prints "[ok] Lnn ..." or "[FAIL] Lnn ...".

const MAX_MS := 4611686018427387903
const MAX_CAPACITY := 1048576
const REFRESH := 0
const ADD_STACK := 1
const REPLACE := 2
const INDEPENDENT := 3


# ---------------------------------------------------------------------------
# Helpers

static func _spec(rule: int, duration: int, period: int, max_stacks: int, payload: Variant = {}) -> Dictionary:
	return {"status_id": "status", "duration_ms": duration, "period_ms": period,
		"stack_rule": rule, "max_stacks": max_stacks, "payload": payload}


static func _with(spec: Dictionary, field: String, value: Variant) -> Dictionary:
	var copy := spec.duplicate(true)
	copy[field] = value
	return copy


func _ap(ledger: StatusLedger, now: Variant, target: Variant, status: String, source: Variant,
		spec: Dictionary, stacks: Variant = 1) -> Dictionary:
	return ledger.apply(now, target, source, _with(spec, "status_id", status), stacks)


# Type-strict structural equality written independently of the implementation.
static func _same(a: Variant, b: Variant) -> bool:
	if typeof(a) != typeof(b):
		return false
	if typeof(a) == TYPE_ARRAY:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _same(a[i], b[i]):
				return false
		return true
	if typeof(a) == TYPE_DICTIONARY:
		if a.size() != b.size():
			return false
		for key: Variant in a:
			if not b.has(key) or not _same(a[key], b[key]):
				return false
		return true
	return a == b


func _check(label: String, actual: Variant, expected: Variant) -> void:
	var ok := _same(actual, expected)
	assert_true(ok, "%s\n  expected %s\n  actual   %s" % [label, str(expected), str(actual)])
	print("  [%s] %s" % ["ok" if ok else "FAIL", label])


func _pick(row: Dictionary, expected: Dictionary) -> Dictionary:
	var picked := {}
	for key: Variant in expected:
		picked[key] = row.get(key, "<missing>")
	return picked


func _check_row(label: String, row: Variant, expected: Dictionary) -> void:
	_check(label, _pick(row, expected) if typeof(row) == TYPE_DICTIONARY else row, expected)


static func _short(id: String) -> String:
	return "s" + id.substr(7)


# Event text "t:tick sN#k(stacks)" / "t:expired sN". Ticks also verify tick_index ==
# tick_count and the phase invariant on the returned row.
static func _text(event: Dictionary) -> String:
	if event.is_empty():
		return "{}"
	if event.result == "rejected":
		return "rejected:" + event.reason
	var row: Dictionary = event.instance
	if event.result == "expired":
		return "%d:expired %s" % [event.due_ms, _short(row.instance_id)]
	var text := "%d:tick %s#%d(%d)" % [event.due_ms, _short(row.instance_id), event.tick_index, row.stacks]
	if event.tick_index != row.tick_count \
			or row.next_tick_ms != row.applied_ms + (row.tick_count + 1) * row.period_ms:
		text += " <phase mismatch>"
	return text


static func _drain_raw(ledger: StatusLedger, through: int) -> Array:
	var events := []
	for i in 1000000:
		var event := ledger.next_due(through)
		if event.is_empty():
			break
		events.append(event)
		if event.result == "rejected":
			break
	return events


static func _drain(ledger: StatusLedger, through: int) -> Array:
	var texts := []
	for event: Dictionary in _drain_raw(ledger, through):
		texts.append(_text(event))
	return texts


static func _ids(rows: Array) -> Array:
	var ids := []
	for row: Dictionary in rows:
		ids.append(row.instance_id)
	return ids


static func _reject(reason: String) -> Dictionary:
	return {"result": "rejected", "reason": reason}


# ---------------------------------------------------------------------------
# L01 REFRESH and phase retention (SL-AC02)

func test_L01_refresh_keeps_phase() -> void:
	var regen := _spec(REFRESH, 600, 200, 1, {"heal": 3})
	var ledger := StatusLedger.create(8)
	var applied := _ap(ledger, 100, "P", "regen", "P", regen)
	_check("L01 apply(100) result", applied.result, "created")
	_check("L01 apply(100) full row", applied.instance, {
		"instance_id": "status_1", "target_key": "P", "source_key": "P", "status_id": "regen",
		"duration_ms": 600, "period_ms": 200, "stack_rule": REFRESH, "max_stacks": 1,
		"payload": {"heal": 3}, "stacks": 1, "applied_ms": 100, "expires_ms": 700,
		"next_tick_ms": 300, "tick_count": 0})
	_check("L01 apply(100) ended", applied.ended, [])
	_check("L01 next_due(250)", ledger.next_due(250), {})
	_check("L01 apply(240) after cursor 250", _ap(ledger, 240, "P", "regen", "P", regen), _reject("time_regressed"))
	var first := _drain_raw(ledger, 300)
	_check("L01 drain 300", first.map(_text), ["300:tick s1#1(1)"])
	_check_row("L01 tick row", first[0].instance, {"next_tick_ms": 500, "tick_count": 1})
	_check("L01 repeated next_due(300)", ledger.next_due(300), {})
	var refreshed := _ap(ledger, 400, "P", "regen", "P", regen)
	_check("L01 apply(400) result", refreshed.result, "refreshed")
	_check_row("L01 apply(400) row", refreshed.instance, {"instance_id": "status_1", "stacks": 1,
		"applied_ms": 100, "expires_ms": 1000, "next_tick_ms": 500, "tick_count": 1})
	_check("L01 apply(400) ended", refreshed.ended, [])
	var rest := _drain_raw(ledger, 1000)
	_check("L01 drain 1000", rest.map(_text),
		["500:tick s1#2(1)", "700:tick s1#3(1)", "900:tick s1#4(1)", "1000:expired s1"])
	_check_row("L01 expired row", rest[3].instance, {"expires_ms": 1000, "next_tick_ms": 1100, "tick_count": 4})
	_check("L01 size after expiry", ledger.size(), 0)


# ---------------------------------------------------------------------------
# L02 ADD_STACK, cap and phase (SL-AC02)

func test_L02_add_stack_cap_and_phase() -> void:
	var burn := _spec(ADD_STACK, 1000, 250, 3, {"per_stack": 2})
	var ledger := StatusLedger.create(8)
	var step := _ap(ledger, 100, "E", "burn", "P", burn, 1)
	_check("L02 apply(100) result", step.result, "created")
	_check_row("L02 apply(100) row", step.instance,
		{"instance_id": "status_1", "stacks": 1, "expires_ms": 1100, "next_tick_ms": 350})
	_check("L02 drain 300", _drain(ledger, 300), [])
	step = _ap(ledger, 300, "E", "burn", "P", burn, 1)
	_check("L02 apply(300) result", step.result, "stacked")
	_check_row("L02 apply(300) row", step.instance, {"stacks": 2, "expires_ms": 1300, "next_tick_ms": 350})
	_check("L02 drain 500", _drain(ledger, 500), ["350:tick s1#1(2)"])
	step = _ap(ledger, 500, "E", "burn", "P", burn, 1)
	_check("L02 apply(500) result", step.result, "stacked")
	_check_row("L02 apply(500) row", step.instance, {"stacks": 3, "expires_ms": 1500})
	_check("L02 drain 700", _drain(ledger, 700), ["600:tick s1#2(3)"])
	step = _ap(ledger, 700, "E", "burn", "P", burn, 1)
	_check("L02 apply(700) result", step.result, "refreshed")
	_check_row("L02 apply(700) row", step.instance, {"stacks": 3, "expires_ms": 1700})
	_check("L02 drain 2000", _drain(ledger, 2000), ["850:tick s1#3(3)", "1100:tick s1#4(3)",
		"1350:tick s1#5(3)", "1600:tick s1#6(3)", "1700:expired s1"])

	var other := StatusLedger.create(8)
	var two := _ap(other, 0, "E", "burn", "P", burn, 2)
	_check("L02 other apply(0,2)", [two.result, two.instance.stacks], ["created", 2])
	var capped := _ap(other, 0, "E", "burn", "P", burn, 2)
	_check("L02 other second apply(0,2) result", capped.result, "stacked")
	_check_row("L02 other second apply(0,2) stacks truncated", capped.instance, {"stacks": 3})
	_check("L02 other apply(0,4)", _ap(other, 0, "E", "burn", "P", burn, 4), _reject("invalid_stacks"))


# ---------------------------------------------------------------------------
# L03 REPLACE versus REFRESH (SL-AC02)

func test_L03_replace_resets_phase() -> void:
	var replace := _spec(REPLACE, 500, 100, 1)
	var ledger := StatusLedger.create(8)
	_check_row("L03 apply(100)", _ap(ledger, 100, "E", "c", "P", replace).instance,
		{"instance_id": "status_1", "expires_ms": 600, "next_tick_ms": 200})
	_check("L03 drain 250", _drain(ledger, 250), ["200:tick s1#1(1)"])
	var replaced := _ap(ledger, 250, "E", "c", "P", replace)
	_check("L03 apply(250) result", replaced.result, "replaced")
	_check("L03 apply(250) ended", replaced.ended.map(func(row): return _pick(row,
		{"instance_id": 0, "reason": 0, "tick_count": 0, "expires_ms": 0})),
		[{"instance_id": "status_1", "reason": "replaced", "tick_count": 1, "expires_ms": 600}])
	_check_row("L03 apply(250) instance", replaced.instance,
		{"instance_id": "status_2", "applied_ms": 250, "expires_ms": 750, "next_tick_ms": 350, "tick_count": 0})
	_check("L03 drain 1000", _drain(ledger, 1000), ["350:tick s2#1(1)", "450:tick s2#2(1)",
		"550:tick s2#3(1)", "650:tick s2#4(1)", "750:tick s2#5(1)", "750:expired s2"])

	var control := StatusLedger.create(8)
	var refresh := _spec(REFRESH, 500, 100, 1)
	_ap(control, 100, "E", "c", "P", refresh)
	_check("L03 control drain 250", _drain(control, 250), ["200:tick s1#1(1)"])
	var refreshed := _ap(control, 250, "E", "c", "P", refresh)
	_check("L03 control apply(250) result", refreshed.result, "refreshed")
	_check_row("L03 control apply(250) row", refreshed.instance,
		{"instance_id": "status_1", "expires_ms": 750, "next_tick_ms": 300})
	_check("L03 control drain 1000", _drain(control, 1000), ["300:tick s1#2(1)", "400:tick s1#3(1)",
		"500:tick s1#4(1)", "600:tick s1#5(1)", "700:tick s1#6(1)", "750:expired s1"])


# ---------------------------------------------------------------------------
# L04 INDEPENDENT and capacity replacement (SL-AC02)

func test_L04_independent_capacity_replacement() -> void:
	var bleed := _spec(INDEPENDENT, 400, 100, 2)
	var ledger := StatusLedger.create(8)
	_check_row("L04 apply(100)", _ap(ledger, 100, "E", "i", "P", bleed).instance,
		{"instance_id": "status_1", "expires_ms": 500})
	_check("L04 drain 200", _drain(ledger, 200), ["200:tick s1#1(1)"])
	var second := _ap(ledger, 200, "E", "i", "P", bleed)
	_check("L04 apply(200) result", second.result, "created")
	_check_row("L04 apply(200) row", second.instance,
		{"instance_id": "status_2", "expires_ms": 600, "next_tick_ms": 300})
	_check("L04 apply(200) ended", second.ended, [])
	_check("L04 drain 300", _drain(ledger, 300), ["300:tick s1#2(1)", "300:tick s2#1(1)"])
	var third := _ap(ledger, 300, "E", "i", "P", bleed)
	_check("L04 apply(300) result", third.result, "created")
	_check_row("L04 apply(300) row", third.instance,
		{"instance_id": "status_3", "expires_ms": 700, "next_tick_ms": 400})
	_check("L04 apply(300) ended", third.ended.map(func(row): return _pick(row,
		{"instance_id": 0, "reason": 0, "tick_count": 0})),
		[{"instance_id": "status_1", "reason": "capacity_replaced", "tick_count": 2}])
	_check("L04 drain 1000", _drain(ledger, 1000), ["400:tick s2#2(1)", "400:tick s3#1(1)",
		"500:tick s2#3(1)", "500:tick s3#2(1)", "600:tick s2#4(1)", "600:tick s3#3(1)",
		"600:expired s2", "700:tick s3#4(1)", "700:expired s3"])
	_check("L04 apply stacks 2", _ap(ledger, 1000, "E", "i", "P", bleed, 2), _reject("invalid_stacks"))


# ---------------------------------------------------------------------------
# L05 global same-millisecond order (SL-AC03)

func _l05_setup() -> StatusLedger:
	var ledger := StatusLedger.create(8)
	_ap(ledger, 0, "B", "burn", "P", _spec(REFRESH, 200, 100, 1))
	_ap(ledger, 0, "A", "slow", "P", _spec(REFRESH, 200, 0, 1))
	_ap(ledger, 0, "A", "burn", "Q", _spec(REFRESH, 200, 200, 1))
	return ledger


func test_L05_same_millisecond_order() -> void:
	var ledger := _l05_setup()
	_check("L05 ids", _ids(ledger.snapshot().instances), ["status_1", "status_2", "status_3"])
	_check("L05 drain 199", _drain(ledger, 199), ["100:tick s1#1(1)"])
	_check("L05 drain 200", _drain(ledger, 200), ["200:tick s1#2(1)", "200:tick s3#1(1)",
		"200:expired s1", "200:expired s2", "200:expired s3"])
	_check("L05 repeated next_due(200)", ledger.next_due(200), {})


# ---------------------------------------------------------------------------
# L06 merge key (SL-AC04)

func test_L06_merge_key() -> void:
	var burn := _spec(ADD_STACK, 1000, 250, 3)
	var ledger := StatusLedger.create(8)
	var a := _ap(ledger, 0, "E", "burn", "P", burn)
	_check("L06 (E,burn,P)", [a.result, a.instance.instance_id], ["created", "status_1"])
	var b := _ap(ledger, 0, "E", "burn", "Q", burn)
	_check("L06 (E,burn,Q)", [b.result, b.instance.instance_id], ["created", "status_2"])
	var c := _ap(ledger, 0, "F", "burn", "P", burn)
	_check("L06 (F,burn,P)", [c.result, c.instance.instance_id], ["created", "status_3"])
	var d := _ap(ledger, 0, "E", "burn", "P", burn)
	_check("L06 (E,burn,P) again", [d.result, d.instance.instance_id, d.instance.stacks], ["stacked", "status_1", 2])
	_check("L06 read_target(E)", _ids(ledger.read_target("E")), ["status_1", "status_2"])


# ---------------------------------------------------------------------------
# L07 removal and clearing (SL-AC04)

func test_L07_remove_and_clear() -> void:
	var short := _spec(REFRESH, 200, 0, 1)
	var ledger := StatusLedger.create(8)
	_ap(ledger, 0, "E", "a", "P", short)
	_ap(ledger, 0, "F", "a", "P", short)
	_ap(ledger, 0, "E", "b", "Q", short)
	_ap(ledger, 0, "F", "b", "Q", short)
	var removed := ledger.remove_target("E")
	_check("L07 remove_target(E)", [removed.result, _ids(removed.removed)], ["removed", ["status_1", "status_3"]])
	_check("L07 remove_target rows have no reason", removed.removed.any(func(row): return row.has("reason")), false)
	_check("L07 remove_source(Q)", _ids(ledger.remove_source("Q").removed), ["status_4"])
	_check("L07 remove_target(Z)", ledger.remove_target("Z"), {"result": "removed", "removed": []})
	_check("L07 remove_instance(status_9)", ledger.remove_instance("status_9"), {"result": "removed", "removed": []})
	_check("L07 remove_target('')", ledger.remove_target(""), _reject("invalid_key"))
	_check("L07 clear()", _ids(ledger.clear().removed), ["status_2"])
	_check("L07 clear() again", ledger.clear(), {"result": "removed", "removed": []})
	var again := _ap(ledger, 0, "E", "a", "P", short)
	_check("L07 apply after clear", [again.result, again.instance.instance_id], ["created", "status_5"])
	_check("L07 remove_instance(status_5)", _ids(ledger.remove_instance("status_5").removed), ["status_5"])
	for bad: Variant in [null, 5, &"E", ""]:
		_check("L07 invalid key %s on remove_instance/target/source" % [var_to_str(bad)],
			[ledger.remove_instance(bad), ledger.remove_target(bad), ledger.remove_source(bad)],
			[_reject("invalid_key"), _reject("invalid_key"), _reject("invalid_key")])
	_check("L07 read_target invalid", [ledger.read_target(""), ledger.read_target(1), ledger.read_target("Z")], [[], [], []])

	var undrained := StatusLedger.create(8)
	_ap(undrained, 0, "E", "a", "P", short)
	_check("L07 undrained next_due(150)", undrained.next_due(150), {})
	_check("L07 undrained remove_target(E)", _ids(undrained.remove_target("E").removed), ["status_1"])
	_check("L07 undrained next_due(300)", undrained.next_due(300), {})
	_check("L07 undrained size", undrained.size(), 0)

	var mid := _l05_setup()
	_check("L07 mid drain 199", _drain(mid, 199), ["100:tick s1#1(1)"])
	_check("L07 mid next_due(200)", _text(mid.next_due(200)), "200:tick s1#2(1)")
	_check("L07 mid remove_target(A)", _ids(mid.remove_target("A").removed), ["status_2", "status_3"])
	_check("L07 mid drain 200", _drain(mid, 200), ["200:expired s1"])


# ---------------------------------------------------------------------------
# L08 whole-call rejection (SL-AC05)

var _regen := _spec(REFRESH, 600, 200, 1, {"heal": 3})


static func _x_spec(payload: Variant) -> Dictionary:
	return {"status_id": "x", "duration_ms": 600, "period_ms": 200, "stack_rule": REFRESH,
		"max_stacks": 1, "payload": payload}


func _l08_base(drained := true) -> StatusLedger:
	var ledger := StatusLedger.create(2)
	_ap(ledger, 100, "E", "x", "P", _regen)
	if drained:
		ledger.next_due(100)
	return ledger


func _l08_case(label: String, call: Callable, reason: String, drained := true) -> void:
	var ledger := _l08_base(drained)
	var before := ledger.snapshot()
	_check("L08 %s -> %s" % [label, reason], call.call(ledger), _reject(reason))
	_check("L08 %s snapshot unchanged" % label, ledger.snapshot(), before)
	var legal := _ap(ledger, 100, "F", "y", "P", _regen)
	_check("L08 %s next create" % label, [legal.result, legal.instance.instance_id], ["created", "status_2"])


func test_L08_whole_call_rejection() -> void:
	var r := _regen
	_l08_case("apply(-1)", func(l): return _ap(l, -1, "E", "x", "P", r), "invalid_time")
	_l08_case("apply(100.0)", func(l): return _ap(l, 100.0, "E", "x", "P", r), "invalid_time")
	_l08_case("apply(MAX_MS-599)", func(l): return _ap(l, MAX_MS - 599, "E", "x", "P", r), "invalid_time")
	_l08_case("apply(MAX_MS+1)", func(l): return _ap(l, MAX_MS + 1, "E", "x", "P", r), "invalid_time")
	_l08_case("apply('100')", func(l): return _ap(l, "100", "E", "x", "P", r), "invalid_time")
	_l08_case("apply(99)", func(l): return _ap(l, 99, "E", "x", "P", r), "time_regressed")
	_l08_case("next_due(99)", func(l): return l.next_due(99), "time_regressed")
	_l08_case("next_due(-1)", func(l): return l.next_due(-1), "invalid_time")
	_l08_case("next_due(100.0)", func(l): return l.next_due(100.0), "invalid_time")
	_l08_case("target ''", func(l): return _ap(l, 100, "", "x", "P", r), "invalid_key")
	_l08_case("target &'E'", func(l): return _ap(l, 100, &"E", "x", "P", r), "invalid_key")
	_l08_case("target 1", func(l): return _ap(l, 100, 1, "x", "P", r), "invalid_key")
	_l08_case("source ''", func(l): return _ap(l, 100, "E", "x", "", r), "invalid_key")
	_l08_case("spec null", func(l): return l.apply(100, "E", "P", null), "invalid_spec")
	var missing := r.duplicate(true)
	missing.erase("payload")
	_l08_case("spec missing payload", func(l): return l.apply(100, "E", "P", missing), "invalid_spec")
	_l08_case("spec extra tags", func(l): return _ap(l, 100, "E", "x", "P", _with(r, "tags", [])), "invalid_spec")
	_l08_case("status_id ''", func(l): return l.apply(100, "E", "P", _with(r, "status_id", "")), "invalid_spec")
	_l08_case("status_id &'x'", func(l): return l.apply(100, "E", "P", _with(r, "status_id", &"x")), "invalid_spec")
	for duration: Variant in [0, -1, 600.0]:
		_l08_case("duration_ms %s" % var_to_str(duration),
			func(l): return _ap(l, 100, "E", "x", "P", _with(r, "duration_ms", duration)), "invalid_spec")
	for period: Variant in [-1, 601]:
		_l08_case("period_ms %s" % var_to_str(period),
			func(l): return _ap(l, 100, "E", "x", "P", _with(r, "period_ms", period)), "invalid_spec")
	_l08_case("max_stacks 0", func(l): return _ap(l, 100, "E", "x", "P", _with(r, "max_stacks", 0)), "invalid_spec")
	for rule: Variant in [4, -1, "REFRESH"]:
		_l08_case("stack_rule %s" % var_to_str(rule),
			func(l): return _ap(l, 100, "E", "x", "P", _with(r, "stack_rule", rule)), "unsupported_stack_rule")

	var node := Node.new()
	var self_ref := []
	self_ref.append(self_ref)
	var typed: Array[int] = [1]
	var typed_dict: Dictionary[String, int] = {"a": 1}
	var deep: Variant = 1
	for i in 17:
		deep = [deep]
	var bad_payloads := {
		"Node": {"v": node}, "RefCounted": {"v": RefCounted.new()}, "Callable": {"v": func(): pass},
		"NAN": {"v": NAN}, "INF": {"v": INF}, "StringName": {"v": &"s"}, "Vector2": {"v": Vector2.ZERO},
		"int key": {1: 2}, "Array[int]": {"v": typed}, "Dictionary[String, int]": {"v": typed_dict},
		"StringName key": {&"k": 1}, "self-referencing Array": self_ref,
		"17 levels": deep, "-INF": [-INF], "PackedByteArray": [PackedByteArray()],
	}
	for label: String in bad_payloads:
		var payload: Variant = bad_payloads[label]
		# Build the spec without duplicate(true), which cannot copy a self-referencing Array.
		_l08_case("payload %s" % label,
			func(l): return l.apply(100, "E", "P", _x_spec(payload)), "invalid_payload")
	self_ref.clear()
	node.free()

	for stacks: Variant in [0, 2, 1.0]:
		_l08_case("stacks %s" % var_to_str(stacks), func(l): return _ap(l, 100, "E", "x", "P", r, stacks), "invalid_stacks")
	_l08_case("apply(500) with tick 300 pending", func(l): return _ap(l, 500, "F", "y", "P", r), "due_pending", false)
	_l08_case("duration 700 conflict", func(l): return _ap(l, 100, "E", "x", "P", _with(r, "duration_ms", 700)), "spec_conflict")
	_l08_case("payload heal 3.0 conflict", func(l): return _ap(l, 100, "E", "x", "P", _with(r, "payload", {"heal": 3.0})), "spec_conflict")
	_l08_case("ADD_STACK conflict", func(l): return _ap(l, 100, "E", "x", "P", _with(r, "stack_rule", ADD_STACK)), "spec_conflict")

	var full := _l08_base()
	_check("L08 capacity fill s2", _ap(full, 100, "F", "y", "P", r).instance.instance_id, "status_2")
	var before := full.snapshot()
	_check("L08 capacity apply(G,z,P)", _ap(full, 100, "G", "z", "P", r), _reject("capacity_exceeded"))
	_check("L08 capacity snapshot unchanged", full.snapshot(), before)
	_check("L08 capacity remove_instance(status_2)", _ids(full.remove_instance("status_2").removed), ["status_2"])
	_check("L08 capacity next create", _ap(full, 100, "F", "y", "P", r).instance.instance_id, "status_3")

	var bare := StatusLedger.new()
	_check("L08 StatusLedger.new() apply", _ap(bare, 0, "E", "x", "P", r), _reject("capacity_exceeded"))
	_check("L08 StatusLedger.new() size", bare.size(), 0)


func test_L08_capacity_boundaries_and_order() -> void:
	var at_capacity := StatusLedger.create(2)
	var replace := _spec(REPLACE, 100, 0, 1)
	var single := _spec(INDEPENDENT, 100, 0, 1)
	_ap(at_capacity, 0, "E", "r", "P", replace)
	_ap(at_capacity, 0, "E", "i", "P", single)
	_check("L08 full REPLACE re-apply", _ap(at_capacity, 10, "E", "r", "P", replace).result, "replaced")
	var swapped := _ap(at_capacity, 10, "E", "i", "P", single)
	_check("L08 full INDEPENDENT re-apply", [swapped.result, swapped.ended[0].reason], ["created", "capacity_replaced"])
	_check("L08 full size", at_capacity.size(), 2)
	_check("L08 full new key", _ap(at_capacity, 10, "F", "r", "P", replace), _reject("capacity_exceeded"))

	for capacity: Variant in [0, -1, MAX_CAPACITY + 1, 1.0, null, "8", true]:
		_check("L08 create(%s) is null" % var_to_str(capacity), StatusLedger.create(capacity) == null, true)
	var largest := StatusLedger.create(MAX_CAPACITY)
	_check("L08 create(MAX_CAPACITY)", largest != null and largest.snapshot().capacity == MAX_CAPACITY, true)

	# First failing check wins, in the fixed order of the design table.
	var r := _regen
	var ordered := _l08_base()
	_check("L08 order time_regressed before invalid_key", _ap(ordered, 99, "", "x", "P", r), _reject("time_regressed"))
	_check("L08 order invalid_key before invalid_spec", ordered.apply(100, "", "P", null), _reject("invalid_key"))
	_check("L08 order duration-dependent invalid_time after invalid_key",
		_ap(ordered, MAX_MS - 599, "", "x", "P", r), _reject("invalid_key"))
	_check("L08 order duration-dependent invalid_time before unsupported_stack_rule",
		_ap(ordered, MAX_MS - 599, "E", "x", "P", _with(r, "stack_rule", 9)), _reject("invalid_time"))
	_check("L08 order invalid_spec before unsupported_stack_rule",
		_ap(ordered, 100, "E", "x", "P", _with(_with(r, "stack_rule", 9), "max_stacks", 0)), _reject("invalid_spec"))
	_check("L08 order unsupported_stack_rule before invalid_payload",
		_ap(ordered, 100, "E", "x", "P", _with(_with(r, "stack_rule", 9), "payload", NAN)), _reject("unsupported_stack_rule"))
	_check("L08 order invalid_payload before invalid_stacks",
		_ap(ordered, 100, "E", "x", "P", _with(r, "payload", NAN), 0), _reject("invalid_payload"))
	_check("L08 order invalid_stacks before due_pending", _ap(ordered, 400, "E", "x", "P", r, 0), _reject("invalid_stacks"))
	_check("L08 order due_pending before spec_conflict",
		_ap(ordered, 400, "E", "x", "P", _with(r, "duration_ms", 700)), _reject("due_pending"))
	var tight := StatusLedger.create(1)
	var pair := _spec(INDEPENDENT, 600, 0, 2)
	_ap(tight, 0, "E", "i", "P", pair)
	_check("L08 order spec_conflict before capacity_exceeded",
		_ap(tight, 0, "E", "i", "P", _with(pair, "max_stacks", 3)), _reject("spec_conflict"))
	_check("L08 INDEPENDENT below max_stacks on a full ledger",
		_ap(tight, 0, "E", "i", "P", pair), _reject("capacity_exceeded"))

	var deep: Variant = 1
	for i in 16:
		deep = [deep]
	_check("L08 16-level payload accepted",
		_ap(StatusLedger.create(1), 0, "E", "x", "P", _with(r, "payload", deep)).result, "created")
	var nested := {"a": [null, true, 1, 1.5, "s", {"b": []}]}
	_check("L08 every payload scalar kind accepted",
		_ap(StatusLedger.create(1), 0, "E", "x", "P", _with(r, "payload", nested)).instance.payload, nested)


func test_L08_ordinal_exhausted() -> void:
	var exhausted := StatusLedger.restore({"format": 1, "capacity": 2, "now_ms": 0,
		"next_ordinal": MAX_MS, "instances": [{
			"instance_id": "status_%d" % (MAX_MS - 1), "target_key": "E", "source_key": "P",
			"status_id": "x", "duration_ms": 100, "period_ms": 0, "stack_rule": REFRESH,
			"max_stacks": 1, "payload": null, "stacks": 1, "applied_ms": 0, "expires_ms": 100,
			"next_tick_ms": -1, "tick_count": 0}]})
	_check("L08 restore with next_ordinal MAX_MS", exhausted != null, true)
	var before := exhausted.snapshot()
	_check("L08 new instance -> ordinal_exhausted",
		_ap(exhausted, 0, "F", "x", "P", _spec(REFRESH, 100, 0, 1, null)), _reject("ordinal_exhausted"))
	_check("L08 ordinal_exhausted snapshot unchanged", exhausted.snapshot(), before)
	var refreshed := _ap(exhausted, 0, "E", "x", "P", _spec(REFRESH, 100, 0, 1, null))
	_check("L08 refresh needs no ordinal",
		[refreshed.result, refreshed.instance.instance_id], ["refreshed", "status_%d" % (MAX_MS - 1)])
	_check("L08 ordinal_exhausted snapshot after refresh", exhausted.snapshot().next_ordinal, MAX_MS)
	var full := StatusLedger.restore(_with(exhausted.snapshot(), "capacity", 1))
	_check("L08 order capacity_exceeded before ordinal_exhausted",
		_ap(full, 0, "F", "x", "P", _spec(REFRESH, 100, 0, 1, null)), _reject("capacity_exceeded"))


# ---------------------------------------------------------------------------
# L09 value isolation (SL-AC05)

func test_L09_value_isolation() -> void:
	var ledger := StatusLedger.create(4)
	var spec := _spec(ADD_STACK, 1000, 100, 3, {"list": [1, [2]], "n": 1})
	spec["status_id"] = "x"
	var applied := ledger.apply(0, "E", "P", spec)
	var expected := ledger.snapshot().duplicate(true)
	spec["payload"]["list"][1].append(3)
	spec["payload"]["list"].append(4)
	spec["payload"]["n"] = 9
	spec["duration_ms"] = 5
	applied.instance.payload.list.append(5)
	applied.instance.stacks = 99
	applied.instance.expires_ms = 1
	var read: Dictionary = ledger.read_target("E")[0]
	read.payload["n"] = 7
	read.tick_count = 40
	var snap := ledger.snapshot()
	snap.instances[0].payload.list[1].append(6)
	snap.instances[0].next_tick_ms = 3
	snap.capacity = 1
	snap.instances.append({})
	_check("L09 snapshot after external writes", ledger.snapshot(), expected)
	var tick := ledger.next_due(100)
	tick.instance.payload.list.clear()
	tick.instance.tick_count = 0
	_check("L09 payload after tick-row write", ledger.read_target("E")[0].payload, {"list": [1, [2]], "n": 1})
	_check("L09 tick count after tick-row write", ledger.read_target("E")[0].tick_count, 1)
	var stacked := ledger.apply(100, "E", "P", _with(_with(spec, "payload", {"list": [1, [2]], "n": 1}), "duration_ms", 1000))
	_check("L09 type-strict equal payload accepted", stacked.result, "stacked")
	var restored := StatusLedger.restore(snap)
	_check("L09 tampered copy is not the ledger", restored == null, true)


# ---------------------------------------------------------------------------
# L10 snapshot, restore and determinism (SL-AC06)

var _burn := _spec(ADD_STACK, 1000, 250, 3, {"per_stack": 2})
var _bleed := _spec(INDEPENDENT, 400, 100, 2)
var _mark := _spec(REFRESH, 200, 0, 1)


# Script S: L02 on (E,burn,P) and L04 on (G,bleed,P) merged by time, with one remove_source and
# one remove_instance. "snap" marks X, after L02's apply(500) and before draining 600.
func _script_s() -> Array:
	return [
		["apply", 100, "E", "burn", "P", _burn], ["apply", 100, "G", "bleed", "P", _bleed],
		["drain", 200], ["apply", 200, "G", "bleed", "P", _bleed], ["drain", 300],
		["apply", 300, "E", "burn", "P", _burn], ["apply", 300, "G", "bleed", "P", _bleed],
		["apply", 300, "H", "mark", "Z", _mark], ["apply", 300, "H", "mark2", "Y", _mark],
		["drain", 400], ["remove_source", "Z"], ["remove_instance", "status_6"],
		["drain", 500], ["apply", 500, "E", "burn", "P", _burn],
		["snap"],
		["drain", 700], ["apply", 700, "E", "burn", "P", _burn], ["drain", 2000],
	]


func _run(ledger: StatusLedger, ops: Array) -> Array:
	var results := []
	for op: Array in ops:
		match op[0]:
			"apply":
				results.append(_ap(ledger, op[1], op[2], op[3], op[4], op[5]))
			"drain":
				results.append(_drain_raw(ledger, op[1]))
			"remove_source":
				results.append(ledger.remove_source(op[1]))
			"remove_instance":
				results.append(ledger.remove_instance(op[1]))
			"snap":
				results.append(ledger.snapshot())
	return results


func _script_split() -> Array:
	var ops := _script_s()
	var at := ops.find(["snap"])
	return [ops.slice(0, at), ops.slice(at + 1)]


static func _x_expected() -> Dictionary:
	return {"format": 1, "capacity": 8, "now_ms": 500, "next_ordinal": 7, "instances": [
		{"instance_id": "status_1", "target_key": "E", "source_key": "P", "status_id": "burn",
			"duration_ms": 1000, "period_ms": 250, "stack_rule": ADD_STACK, "max_stacks": 3,
			"payload": {"per_stack": 2}, "stacks": 3, "applied_ms": 100, "expires_ms": 1500,
			"next_tick_ms": 600, "tick_count": 1},
		{"instance_id": "status_3", "target_key": "G", "source_key": "P", "status_id": "bleed",
			"duration_ms": 400, "period_ms": 100, "stack_rule": INDEPENDENT, "max_stacks": 2,
			"payload": {}, "stacks": 1, "applied_ms": 200, "expires_ms": 600,
			"next_tick_ms": 600, "tick_count": 3},
		{"instance_id": "status_4", "target_key": "G", "source_key": "P", "status_id": "bleed",
			"duration_ms": 400, "period_ms": 100, "stack_rule": INDEPENDENT, "max_stacks": 2,
			"payload": {}, "stacks": 1, "applied_ms": 300, "expires_ms": 700,
			"next_tick_ms": 600, "tick_count": 2},
	]}


func test_L10_snapshot_restore_determinism() -> void:
	var parts := _script_split()
	var a := StatusLedger.create(8)
	var head := _run(a, parts[0])
	_check("L10 S events before X", [head[2].map(_text), head[4].map(_text), head[9].map(_text), head[12].map(_text)], [
		["200:tick s2#1(1)"], ["300:tick s2#2(1)", "300:tick s3#1(1)"],
		["350:tick s1#1(2)", "400:tick s3#2(1)", "400:tick s4#1(1)"],
		["500:tick s3#3(1)", "500:tick s4#2(1)"]])
	_check("L10 S removals", [_ids(head[10].removed), _ids(head[11].removed)], [["status_5"], ["status_6"]])
	_check("L10 S capacity replacement", _ids(head[6].ended), ["status_2"])
	var x := a.snapshot()
	_check("L10 X literal", x, _x_expected())
	var b := StatusLedger.restore(x)
	_check("L10 restore(X).snapshot() == X", b.snapshot(), x)
	var tail_a := _run(a, parts[1])
	var tail_b := _run(b, parts[1])
	_check("L10 S events after X", [tail_a[0].map(_text), tail_a[1].result, tail_a[2].map(_text)], [
		["600:tick s1#2(3)", "600:tick s3#4(1)", "600:tick s4#3(1)", "600:expired s3",
			"700:tick s4#4(1)", "700:expired s4"],
		"refreshed",
		["850:tick s1#3(3)", "1100:tick s1#4(3)", "1350:tick s1#5(3)", "1600:tick s1#6(3)", "1700:expired s1"]])
	_check("L10 A and restored B return values", tail_b, tail_a)
	_check("L10 A and restored B final snapshot", b.snapshot(), a.snapshot())

	var c := StatusLedger.create(8)
	var d := StatusLedger.create(8)
	var run_c := _run(c, _script_s())
	var run_d := _run(d, _script_s())
	_check("L10 fresh replay returns", run_d, run_c)
	_check("L10 fresh replay snapshots", d.snapshot(), c.snapshot())
	_check("L10 fresh replay equals A", run_c, head + [x] + tail_a)

	var mid := StatusLedger.create(8)
	_ap(mid, 100, "E", "i", "P", _bleed)
	_drain(mid, 200)
	_ap(mid, 200, "E", "i", "P", _bleed)
	_drain(mid, 300)
	_ap(mid, 300, "E", "i", "P", _bleed)
	_check("L10 mid-drain until 600", _drain(mid, 599), ["400:tick s2#2(1)", "400:tick s3#1(1)",
		"500:tick s2#3(1)", "500:tick s3#2(1)"])
	_check("L10 mid-drain first 600 event", _text(mid.next_due(600)), "600:tick s2#4(1)")
	var y := mid.snapshot()
	var resumed := StatusLedger.restore(y)
	_check("L10 mid-drain restore succeeds", resumed != null and _same(resumed.snapshot(), y), true)
	var expected := ["600:tick s3#3(1)", "600:expired s2", "700:tick s3#4(1)", "700:expired s3"]
	_check("L10 mid-drain original continues", _drain(mid, 1000), expected)
	_check("L10 mid-drain restored continues", _drain(resumed, 1000), expected)


# ---------------------------------------------------------------------------
# L11 boundaries (SL-AC03)

func test_L11_boundaries() -> void:
	var equal := StatusLedger.create(2)
	_ap(equal, 0, "E", "x", "P", _spec(REFRESH, 100, 100, 1))
	_check("L11 P = D", _drain(equal, 100), ["100:tick s1#1(1)", "100:expired s1"])
	var none := StatusLedger.create(2)
	_ap(none, 0, "E", "x", "P", _spec(REFRESH, 100, 0, 1))
	_check("L11 P = 0", _drain(none, 100), ["100:expired s1"])
	var edge := StatusLedger.create(2)
	var late := _ap(edge, MAX_MS - 600, "E", "x", "P", _regen)
	_check_row("L11 apply(MAX_MS - 600)", late.instance, {"applied_ms": MAX_MS - 600, "expires_ms": MAX_MS})
	var events := _drain_raw(edge, MAX_MS)
	_check("L11 drain to MAX_MS", events.map(func(e): return [e.result, e.due_ms]),
		[["tick", MAX_MS - 400], ["tick", MAX_MS - 200], ["tick", MAX_MS], ["expired", MAX_MS]])
	_check("L11 final row", _pick(events[3].instance, {"tick_count": 0, "next_tick_ms": 0}),
		{"tick_count": 3, "next_tick_ms": MAX_MS + 200})
	_check("L11 next_due(MAX_MS + 1)", edge.next_due(MAX_MS + 1), _reject("invalid_time"))
	_check("L11 next_due(MAX_MS)", edge.next_due(MAX_MS), {})


# ---------------------------------------------------------------------------
# L12 phase past expiry resumes after refresh (SL-AC02)

func test_L12_phase_resumes_after_refresh() -> void:
	var spec := _spec(REFRESH, 150, 100, 1)
	var ledger := StatusLedger.create(2)
	_check_row("L12 apply(0)", _ap(ledger, 0, "E", "x", "P", spec).instance, {"instance_id": "status_1", "expires_ms": 150})
	var first := _drain_raw(ledger, 120)
	_check("L12 drain 120", first.map(_text), ["100:tick s1#1(1)"])
	_check_row("L12 phase beyond expiry", first[0].instance, {"next_tick_ms": 200, "expires_ms": 150})
	var refreshed := _ap(ledger, 120, "E", "x", "P", spec)
	_check("L12 apply(120)", [refreshed.result, refreshed.instance.expires_ms], ["refreshed", 270])
	_check("L12 drain 400", _drain(ledger, 400), ["200:tick s1#2(1)", "270:expired s1"])


# ---------------------------------------------------------------------------
# L13 restore rejection (SL-AC06)

func _l13_ledger() -> StatusLedger:
	var ledger := StatusLedger.create(8)
	_run(ledger, _script_split()[0])
	return ledger


func test_L13_restore_rejection() -> void:
	var a := _l13_ledger()
	var x := a.snapshot()
	_check("L13 base X literal", x, _x_expected())
	var cases := {
		"format 2": func(s): s.format = 2,
		"format '1'": func(s): s.format = "1",
		"extra top key": func(s): s.extra = 0,
		"missing top key": func(s): s.erase("next_ordinal"),
		"extra row key": func(s): s.instances[0].reason = "x",
		"missing row key": func(s): s.instances[0].erase("tick_count"),
		"capacity 0": func(s): s.capacity = 0,
		"capacity below instance count": func(s): s.capacity = 2,
		"capacity MAX_CAPACITY + 1": func(s): s.capacity = MAX_CAPACITY + 1,
		"now_ms float": func(s): s.now_ms = 500.0,
		"now_ms -1": func(s): s.now_ms = -1,
		"next_ordinal equals largest ordinal": func(s): s.next_ordinal = 4,
		"next_ordinal MAX_MS + 1": func(s): s.next_ordinal = MAX_MS + 1,
		"instances not Array": func(s): s.instances = {},
		"row not Dictionary": func(s): s.instances[0] = [],
		"duplicate ID": func(s): s.instances[2].instance_id = "status_3",
		"rows out of order": func(s): s.instances = [s.instances[0], s.instances[2], s.instances[1]],
		"ID status_01": func(s): s.instances[0].instance_id = "status_01",
		"ID s1": func(s): s.instances[0].instance_id = "s1",
		"ID status_0": func(s): s.instances[0].instance_id = "status_0",
		"ID 20 digits": func(s): s.instances[0].instance_id = "status_10000000000000000001",
		"REFRESH key with two instances": func(s):
			var copy: Dictionary = s.instances[0].duplicate(true)
			copy.instance_id = "status_7"
			s.instances[0].stack_rule = REFRESH
			copy.stack_rule = REFRESH
			s.instances.append(copy)
			s.next_ordinal = 8,
		"INDEPENDENT key over max_stacks": func(s):
			var copy: Dictionary = s.instances[2].duplicate(true)
			copy.instance_id = "status_7"
			s.instances.append(copy)
			s.next_ordinal = 8,
		"same key with different max_stacks": func(s): s.instances[2].max_stacks = 3,
		"stacks over max_stacks": func(s): s.instances[0].stacks = 4,
		"stacks float": func(s): s.instances[0].stacks = 3.0,
		"INDEPENDENT stacks 2": func(s): s.instances[1].stacks = 2,
		"next_tick_ms off phase": func(s): s.instances[0].next_tick_ms = 601,
		"applied_ms > now_ms": func(s): s.instances[2].applied_ms = 501,
		"expires_ms > now_ms + duration_ms": func(s): s.instances[0].expires_ms = 1501,
		"expires_ms < applied_ms + duration_ms": func(s): s.instances[0].expires_ms = 1099,
		"REPLACE expires_ms != applied_ms + duration_ms": func(s): s.instances[0].stack_rule = REPLACE,
		"period_ms 0 with tick_count 1": func(s):
			s.instances[0].period_ms = 0
			s.instances[0].next_tick_ms = -1,
		"tick_count -1": func(s):
			s.instances[0].tick_count = -1
			s.instances[0].next_tick_ms = 100,
		"ticks after now_ms": func(s):
			s.instances[2].tick_count = 3
			s.instances[2].next_tick_ms = 700,
		"stack_rule 4": func(s): s.instances[0].stack_rule = 4,
		"status_id StringName": func(s): s.instances[0].status_id = &"burn",
		"payload with Object": func(s): s.instances[0].payload = {"o": RefCounted.new()},
		"not a Dictionary": func(s): s.clear(),
	}
	for label: String in cases:
		var tampered := x.duplicate(true)
		cases[label].call(tampered)
		var input := tampered.duplicate(true)
		_check("L13 %s -> null" % label, StatusLedger.restore(tampered if label != "not a Dictionary" else null) == null, true)
		_check("L13 %s leaves input unchanged" % label, tampered, input)
		_check("L13 %s leaves original ledger unchanged" % label, a.snapshot(), x)

	# Positive controls: the same edits with the violated invariant repaired restore successfully.
	var controls := {
		"distinct status_id instead of shared REFRESH key": func(s):
			var copy: Dictionary = s.instances[0].duplicate(true)
			copy.instance_id = "status_7"
			copy.status_id = "burn2"
			s.instances[0].stack_rule = REFRESH
			copy.stack_rule = REFRESH
			s.instances.append(copy)
			s.next_ordinal = 8,
		"INDEPENDENT key at raised max_stacks": func(s):
			var copy: Dictionary = s.instances[2].duplicate(true)
			copy.instance_id = "status_7"
			s.instances.append(copy)
			for i in [1, 2, 3]:
				s.instances[i].max_stacks = 3
			s.next_ordinal = 8,
		"REPLACE with expires_ms = applied_ms + duration_ms": func(s):
			s.instances[0].stack_rule = REPLACE
			s.instances[0].expires_ms = 1100,
		"period_ms 0 with tick_count 0": func(s):
			s.instances[0].period_ms = 0
			s.instances[0].next_tick_ms = -1
			s.instances[0].tick_count = 0,
	}
	for label: String in controls:
		var repaired := x.duplicate(true)
		controls[label].call(repaired)
		var restored := StatusLedger.restore(repaired)
		_check("L13 control %s restores" % label, restored != null and _same(restored.snapshot(), repaired), true)


# ---------------------------------------------------------------------------
# L14 reference performance (SL-AC08). Timing is recorded, never asserted.

func test_L14_reference_performance() -> void:
	var ledger := StatusLedger.create(4096)
	var burn := _spec(ADD_STACK, 70000, 250, 5, {"per_stack": 2})
	var bleed := _spec(INDEPENDENT, 70000, 100, 8, {"per_tick": 1})
	# 512 ADD_STACK keys plus 64 INDEPENDENT keys at max_stacks 8: 1024 resident instances.
	for k in 512:
		_ap(ledger, 0, "a%d" % k, "burn", "P", burn)
	for k in 64:
		for n in 8:
			_ap(ledger, 0, "i%d" % k, "bleed", "Q", bleed)
	var burn_ticks := 0
	var events := 0
	var rejected := 0
	var started := Time.get_ticks_usec()
	for step in range(1, 6001):
		var now := step * 10
		while true:
			var event := ledger.next_due(now)
			if event.is_empty():
				break
			events += 1
			if event.result == "tick" and event.instance.status_id == "burn":
				burn_ticks += 1
		# Two ADD_STACK refreshes (no new ordinal) and two INDEPENDENT applications on full keys
		# (one capacity replacement each): the resident count stays 1024.
		for j in 2:
			if _ap(ledger, now, "a%d" % ((2 * step + j) % 512), "burn", "P", burn).result == "rejected":
				rejected += 1
			if _ap(ledger, now, "i%d" % ((2 * step + j) % 64), "bleed", "Q", bleed).result == "rejected":
				rejected += 1
	var advance_usec := Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	var snap := ledger.snapshot()
	var restored := StatusLedger.restore(snap)
	var snapshot_usec := Time.get_ticks_usec() - started
	print("  L14 measured: advance 60000 ms = %.3f s (reference <= 2 s), snapshot+restore of %d = %.3f s (reference <= 0.2 s), events %d" % [
		advance_usec / 1e6, snap.instances.size(), snapshot_usec / 1e6, events])
	_check("L14 no rejected application", rejected, 0)
	# Independent count: 1024 resident; 1 + 1024 setup ordinals + 12000 INDEPENDENT creations.
	_check("L14 resident instances", [ledger.size(), snap.instances.size()], [1024, 1024])
	_check("L14 next_ordinal", snap.next_ordinal, 13025)
	# Each ADD_STACK instance ticks at 250, 500, ..., 60000: 240 ticks x 512.
	_check("L14 ADD_STACK ticks", burn_ticks, 122880)
	_check("L14 restore round trip", restored != null and _same(restored.snapshot(), snap), true)


# ---------------------------------------------------------------------------
# L15 application over unconsumed same-millisecond events (SL-AC03)

func test_L15a_refresh_keeps_same_ms_tick() -> void:
	var spec := _spec(REFRESH, 200, 100, 1)
	var ledger := StatusLedger.create(4)
	_ap(ledger, 0, "E", "x", "P", spec)
	_check("L15a drain 100", _drain(ledger, 100), ["100:tick s1#1(1)"])
	var refreshed := _ap(ledger, 200, "E", "x", "P", spec)
	_check("L15a apply(200) result", refreshed.result, "refreshed")
	_check_row("L15a apply(200) row", refreshed.instance, {"expires_ms": 400, "next_tick_ms": 200, "tick_count": 1})
	_check("L15a drain 400", _drain(ledger, 400),
		["200:tick s1#2(1)", "300:tick s1#3(1)", "400:tick s1#4(1)", "400:expired s1"])


func test_L15b_add_stack_same_ms_tick_uses_new_stacks() -> void:
	var spec := _spec(ADD_STACK, 300, 100, 3)
	var ledger := StatusLedger.create(4)
	_ap(ledger, 0, "E", "x", "P", spec, 1)
	_check("L15b drain 100", _drain(ledger, 100), ["100:tick s1#1(1)"])
	var stacked := _ap(ledger, 200, "E", "x", "P", spec, 1)
	_check("L15b apply(200)", [stacked.result, stacked.instance.stacks, stacked.instance.expires_ms], ["stacked", 2, 500])
	_check("L15b drain 500", _drain(ledger, 500), ["200:tick s1#2(2)", "300:tick s1#3(2)",
		"400:tick s1#4(2)", "500:tick s1#5(2)", "500:expired s1"])


func test_L15c_replace_drops_pending_events() -> void:
	var spec := _spec(REPLACE, 300, 100, 1)
	var ledger := StatusLedger.create(4)
	_ap(ledger, 0, "E", "x", "P", spec)
	_check("L15c drain 100", _drain(ledger, 100), ["100:tick s1#1(1)"])
	var replaced := _ap(ledger, 200, "E", "x", "P", spec)
	_check("L15c apply(200) result", replaced.result, "replaced")
	_check("L15c ended", replaced.ended.map(func(row): return _pick(row,
		{"instance_id": 0, "reason": 0, "tick_count": 0, "next_tick_ms": 0, "expires_ms": 0})),
		[{"instance_id": "status_1", "reason": "replaced", "tick_count": 1, "next_tick_ms": 200, "expires_ms": 300}])
	_check_row("L15c instance", replaced.instance,
		{"instance_id": "status_2", "applied_ms": 200, "expires_ms": 500, "next_tick_ms": 300})
	_check("L15c next_due(200)", ledger.next_due(200), {})
	_check("L15c drain 500", _drain(ledger, 500),
		["300:tick s2#1(1)", "400:tick s2#2(1)", "500:tick s2#3(1)", "500:expired s2"])


func test_L15d_full_independent_drops_pending_expiry() -> void:
	var spec := _spec(INDEPENDENT, 200, 0, 1)
	var ledger := StatusLedger.create(4)
	_check_row("L15d apply(0)", _ap(ledger, 0, "E", "x", "P", spec).instance, {"instance_id": "status_1", "expires_ms": 200})
	var created := _ap(ledger, 200, "E", "x", "P", spec)
	_check("L15d apply(200)", [created.result, created.instance.instance_id, created.instance.expires_ms],
		["created", "status_2", 400])
	_check("L15d ended", created.ended.map(func(row): return [row.instance_id, row.reason]),
		[["status_1", "capacity_replaced"]])
	_check("L15d next_due(200)", ledger.next_due(200), {})
	_check("L15d drain 400", _drain(ledger, 400), ["400:expired s2"])


func test_L15e_other_keys_and_strictly_earlier() -> void:
	var spec := _spec(REFRESH, 200, 100, 1)
	var ledger := StatusLedger.create(4)
	_ap(ledger, 0, "E", "x", "P", spec)
	_check("L15e drain 100", _drain(ledger, 100), ["100:tick s1#1(1)"])
	var other := _ap(ledger, 200, "E", "y", "P", spec)
	_check("L15e apply(200,E,y,P)", [other.result, other.instance.instance_id, other.instance.next_tick_ms],
		["created", "status_2", 300])
	_check("L15e drain 200", _drain(ledger, 200), ["200:tick s1#2(1)", "200:expired s1"])
	var before := ledger.snapshot()
	_check("L15e apply(400,F,x,P)", _ap(ledger, 400, "F", "x", "P", spec), _reject("due_pending"))
	_check("L15e snapshot unchanged", ledger.snapshot(), before)
	var later := _ap(ledger, 300, "F", "x", "P", spec)
	_check("L15e apply(300,F,x,P)", [later.result, later.instance.instance_id], ["created", "status_3"])
