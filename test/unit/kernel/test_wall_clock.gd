extends GutTest


class Source:
	extends RefCounted
	var value: Variant = 100

	func read() -> Variant:
		return value

	func needs_argument(_value: int) -> int:
		return 0


func test_fixed_dynamic_and_rollback_are_independent_of_legacy_time() -> void:
	var clock := WallClock.new()
	var legacy := TimeService.new()
	assert_true(clock.set_override(123))
	legacy.set_paused(true)
	legacy.set_gameplay_time_scale(4.0)
	assert_eq(legacy.advance(2.0), 0.0)
	assert_eq(clock.now_unix(), 123)
	var source := Source.new()
	assert_true(clock.set_override(source.read))
	assert_eq(clock.now_unix(), 100)
	source.value = 97
	legacy.set_paused(false)
	legacy.advance(1.0)
	assert_eq(clock.now_unix(), 97)
	source.value = 0
	assert_eq(clock.now_unix(), 0)


func test_invalid_override_is_atomic_and_invalid_result_never_uses_system_time() -> void:
	var clock := WallClock.new()
	var source := Source.new()
	assert_true(clock.set_override(91))
	for bad: Variant in [-1, 1.5, true, "91", Callable(), source.needs_argument]:
		assert_false(clock.set_override(bad))
		assert_push_error("WallClock: invalid override")
		assert_eq(clock.now_unix(), 91)
	assert_true(clock.set_override(source.read))
	for bad: Variant in [-1, 1.0, NAN, INF, null, "91", false]:
		source.value = bad
		assert_eq(clock.now_unix(), -1)
		assert_push_error("WallClock: override must return nonnegative integer Unix seconds")
	source.value = 19
	assert_eq(clock.now_unix(), 19)
	assert_true(clock.set_override(null))
	_assert_real_wall_time(clock)


func test_freed_callback_is_rejected_and_shutdown_releases_override() -> void:
	var clock := WallClock.new()
	var source := Source.new()
	assert_true(clock.set_override(source.read))
	var source_ref := weakref(source) as WeakRef
	source = null
	assert_null(source_ref.get_ref(), "a method Callable does not own its target")
	assert_eq(clock.now_unix(), -1)
	assert_push_error("WallClock: invalid override callback")
	assert_true(clock.set_override(33))
	clock._on_services_shutdown()
	clock._on_services_shutdown()
	_assert_real_wall_time(clock)


func _assert_real_wall_time(clock: WallClock) -> void:
	var before := int(Time.get_unix_time_from_system())
	var current := clock.now_unix()
	var after := int(Time.get_unix_time_from_system())
	assert_true(current >= mini(before, after) and current <= maxi(before, after))
