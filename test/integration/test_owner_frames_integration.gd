extends GutTest


class FrameProbe:
	extends Node
	var sample: Callable

	func _process(_delta: float) -> void:
		sample.call()


func _observe(priority: int, sample: Callable) -> void:
	var probe := FrameProbe.new()
	probe.process_priority = priority
	probe.sample = sample
	add_child_autofree(probe)


func test_of_02_real_engine_frames_never_consume_owner_alignment_time_or_carry() -> void:
	var sim := Simulation.new(12)
	var clock := sim.clock
	var driver := RealtimeDriver.new()
	add_child_autofree(driver)
	var samples: Array = []
	_observe(-1, func() -> void: samples.append(["before", clock.now_ms]))
	_observe(1, func() -> void: samples.append(["after", clock.now_ms]))
	var completions: Array[int] = []
	assert_true(clock.connect_advance_completed(func() -> void: completions.append(clock.now_ms)))
	assert_true(driver.is_processing())
	assert_eq(driver.process_priority, 0)
	await get_tree().process_frame
	samples.clear()
	var key := driver.bind_owner(sim, 100)
	assert_not_null(key)
	await get_tree().process_frame
	assert_eq(samples, [["before", 0], ["after", 0]])
	assert_true(completions.is_empty())
	assert_eq(driver.advance_frame(key, 0.025),
		{"status": "aligned", "budget_ms": 0, "advanced_ms": 0, "remainder_ms": 0.0})
	await get_tree().process_frame
	assert_eq(driver.advance_frame(key, 0.0165),
		{"status": "complete", "budget_ms": 16, "advanced_ms": 16, "remainder_ms": 0.5})
	await get_tree().process_frame
	assert_eq(driver.advance_frame(key, 0.0165),
		{"status": "complete", "budget_ms": 17, "advanced_ms": 17, "remainder_ms": 0.0})
	await get_tree().process_frame
	assert_eq(samples, [["before", 0], ["after", 0], ["before", 0], ["after", 0],
		["before", 16], ["after", 16], ["before", 33], ["after", 33]])
	assert_eq(completions, [16, 33] as Array[int])
	driver.unbind()
	sim.dispose()
