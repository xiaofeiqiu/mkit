extends GutTest

const STREAM := "combat"
var simulation: Simulation
var stream: RandomNumberGenerator
var other_stream: RandomNumberGenerator
var application_random: RandomService
var source: StatBlock
var target: StatBlock
var hit: Dictionary
var pipeline: DamagePipeline


func before_each() -> void:
	simulation = Simulation.new(12345)
	stream = simulation.random.create_stream(STREAM, 777)
	other_stream = simulation.random.create_stream("loot", 999)
	application_random = RandomService.new()
	ServiceRegistry.register_service(RandomService.SERVICE_ID, application_random)
	source = _make_stats("x", 8.0)
	target = _make_stats("y", 5.0)
	var modifier := StatModifier.new()
	modifier.stat_id = "x"
	modifier.modifier_id = "attack_bonus"
	modifier.source_id = "buff"
	modifier.value = 2.0
	assert_eq(source.replace_source("buff", [modifier]).status, StatBlock.Status.SUCCESS)
	hit = {
		"source_id": "actor_1",
		"target_id": "actor_2",
		"damage_type": "fixture",
		"source_stats": {"x": source.query("x").value},
		"target_stats": {"y": target.query("y").value},
		"source_life": {"current_hp": 50.0, "max_hp": 100.0},
		"target_life": {"current_hp": 70.0, "max_hp": 100.0},
		"params": {"p": 0.5, "enabled": true, "nested": [{"label": "fixture"}]},
	}
	pipeline = DamagePipeline.new(_f1, ["fixture"])


func after_each() -> void:
	ServiceRegistry.clear()
	application_random.close()
	simulation.dispose()


func test_mk_ac02_policies_use_same_effective_attributes_with_no_implicit_rounding() -> void:
	var initial_state := stream.state
	var alternative := DamagePipeline.new(_f2, ["fixture"])
	hit.params.enabled = false
	_assert_damage(pipeline, 15.0, false)
	_assert_damage(alternative, 5.0, false)
	hit.params.enabled = true
	hit.params.p = 0.0
	_assert_damage(pipeline, 15.0, false)
	_assert_damage(alternative, 5.0, false)
	hit.params.p = 1.0
	_assert_damage(pipeline, 30.0, true)
	_assert_damage(alternative, 10.0, true)
	assert_eq(source.set_base_batch({"x": -1.75}).status, StatBlock.Status.SUCCESS)
	assert_eq(target.set_base_batch({"y": 0.0}).status, StatBlock.Status.SUCCESS)
	hit.source_stats = source.effective_snapshot()
	hit.target_stats = target.effective_snapshot()
	hit.params.p = 0.0
	_assert_damage(pipeline, 0.25, false)
	assert_eq(stream.state, initial_state)


func test_mk_ac02_read_only_input_and_expired_sampler_with_reentry() -> void:
	var captured := {}
	var policy := func(snapshot: Dictionary, draw: Callable) -> Dictionary:
		captured["snapshot"] = snapshot
		captured["draw"] = draw
		captured["nested_result"] = captured.pipeline.evaluate(hit, simulation.random, STREAM)
		return {"success": true, "computed_amount": draw.call(), "critical": false, "trace": {"input": snapshot.params.nested}}
	var subject := DamagePipeline.new(policy, ["fixture"])
	captured.pipeline = subject
	var result := subject.evaluate(hit, simulation.random, STREAM)
	captured.erase("pipeline")
	assert_true(result.success)
	assert_eq(captured.nested_result.reason, "evaluation_in_progress")
	assert_true(captured.snapshot.is_read_only())
	assert_true(captured.snapshot.source_stats.is_read_only())
	assert_true(captured.snapshot.params.nested.is_read_only())
	assert_true(captured.snapshot.params.nested[0].is_read_only())
	hit.params.nested[0].label = "mutated"
	assert_eq(captured.snapshot.params.nested[0].label, "fixture")
	assert_eq(result.trace.input[0].label, "fixture")
	var final_state := stream.state
	assert_true(is_nan(captured.draw.call()))
	assert_eq(stream.state, final_state)


func test_mk_ac02_rejections_preserve_hp_ids_facts_and_authoritative_cursor() -> void:
	var initial := stream.state
	var ids := simulation.ids.to_save_data()
	var facts: Array[DomainEvent] = []
	var observe := func(event: DomainEvent) -> void: facts.append(event)
	simulation.events.subscribe(EventBus.ANY_EVENT, observe)
	assert_eq(DamagePipeline.new().evaluate(hit, simulation.random, STREAM).reason, "missing_policy")
	assert_eq(pipeline.evaluate(hit, simulation.random, "missing").reason, "missing_stream")
	assert_eq(pipeline.evaluate(hit, null, STREAM).reason, "missing_stream")
	var closed := RandomStreams.new(0)
	closed.create_stream(STREAM, 777)
	closed.close()
	assert_eq(pipeline.evaluate(hit, closed, STREAM).reason, "missing_stream")
	hit.damage_type = "undeclared"
	assert_eq(pipeline.evaluate(hit, simulation.random, STREAM).reason, "unknown_damage_type")
	hit.damage_type = "fixture"
	hit.source_stats.x = NAN
	assert_eq(pipeline.evaluate(hit, simulation.random, STREAM).reason, "invalid_request")
	hit.source_stats.x = 10.0
	hit.target_life.current_hp = 110.0
	assert_eq(pipeline.evaluate(hit, simulation.random, STREAM).reason, "invalid_request")
	hit.target_life.current_hp = 70.0
	hit.params.p = -0.1
	assert_eq(pipeline.evaluate(hit, simulation.random, STREAM).reason, "invalid_fixture_probability")
	hit.params.p = 0.5
	hit.params.cycle = hit.params
	assert_eq(pipeline.evaluate(hit, simulation.random, STREAM).reason, "invalid_request")
	hit.params.erase("cycle")

	var cyclic := {}
	cyclic.self = cyclic
	for raw in [
		null,
		{"success": true, "computed_amount": -1.0, "critical": false},
		{"success": true, "computed_amount": INF, "critical": false},
		{"success": true, "computed_amount": 10.0, "critical": 1},
		{"success": true, "computed_amount": 10.0, "critical": false, "trace": {"object": source}},
		{"success": true, "computed_amount": 10.0, "critical": false, "trace": cyclic},
		{"success": false, "reason": "rejected_after_draw"},
	]:
		var fixture := func(_snapshot: Dictionary, draw: Callable) -> Variant:
			draw.call()
			return raw
		var failing := DamagePipeline.new(fixture, ["fixture"])
		assert_false(failing.evaluate(hit, simulation.random, STREAM).success)
		assert_eq(stream.state, initial)
	cyclic.clear()

	var untouched := RandomStreams.new(12345)
	var control := untouched.create_stream(STREAM, 777)
	var expected := pipeline.evaluate(hit, untouched, STREAM)
	assert_eq(pipeline.evaluate(hit, simulation.random, STREAM), expected)
	assert_eq(stream.state, control.state)
	assert_eq(hit.target_life.current_hp, 70.0)
	assert_eq(simulation.ids.to_save_data(), ids)
	assert_true(facts.is_empty())
	assert_true(simulation.events.is_subscribed(EventBus.ANY_EVENT, observe))
	untouched.close()


func test_mk_ac03_seeded_named_stream_matches_independent_engine_rng() -> void:
	var expected := RandomNumberGenerator.new()
	expected.seed = 777
	var other_state := other_stream.state
	var default_state := simulation.random.rng.state
	var application_state := application_random.rng.state
	var critical_count := 0
	for index in range(16):
		var critical := expected.randf() < 0.5
		_assert_damage(pipeline, 30.0 if critical else 15.0, critical)
		critical_count += int(critical)
		assert_eq(stream.state, expected.state, "cursor after draw %s" % index)
	assert_true(critical_count > 0 and critical_count < 16)
	assert_eq(other_stream.state, other_state)
	assert_eq(simulation.random.rng.state, default_state)
	assert_eq(application_random.rng.state, application_state)


func _assert_damage(subject: DamagePipeline, amount: float, critical: bool) -> void:
	var result := subject.evaluate(hit, simulation.random, STREAM)
	assert_true(result.success, str(result))
	assert_eq(result.get("computed_amount"), amount)
	assert_eq(result.get("critical"), critical)


func _f1(snapshot: Dictionary, draw: Callable) -> Dictionary:
	return _fixture(snapshot, draw, snapshot.source_stats.x + snapshot.target_stats.y)


func _f2(snapshot: Dictionary, draw: Callable) -> Dictionary:
	return _fixture(snapshot, draw, maxf(0.0, snapshot.source_stats.x - snapshot.target_stats.y))


func _fixture(snapshot: Dictionary, draw: Callable, amount: float) -> Dictionary:
	var probability: float = snapshot.params.p
	if probability < 0.0 or probability > 1.0:
		return {"success": false, "reason": "invalid_fixture_probability"}
	var critical: bool = snapshot.params.enabled and (
		probability == 1.0 or (probability > 0.0 and draw.call() < probability)
	)
	return {"success": true, "computed_amount": amount * (2.0 if critical else 1.0), "critical": critical}


func _make_stats(id: String, value: float) -> StatBlock:
	var definition := StatDefinition.new()
	definition.stat_id = id
	var block := StatBlock.new()
	assert_eq(block.configure([definition], {id: value}).status, StatBlock.Status.SUCCESS)
	return block
