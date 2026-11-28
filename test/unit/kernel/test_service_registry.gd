extends GutTest

var reg: Node


## Records every lifecycle hook into a shared log and can run an action inside its shutdown hook.
class LifecycleProbe:
	extends Node
	var service_id := ""
	var log: Array = []
	var registry: Node = null
	var blocker := ""
	var on_shutdown: Callable = Callable()
	var visible_in_shutdown: Array = []
	var shutting_down_in_hook := false

	func _services_shutdown_blocker() -> String:
		log.append("blocker:%s" % service_id)
		return blocker

	func _on_services_stopping() -> void:
		log.append("stopping:%s" % service_id)

	func _on_services_shutdown() -> void:
		log.append("shutdown:%s" % service_id)
		visible_in_shutdown = registry.get_registered_service_ids()
		shutting_down_in_hook = registry.is_shutting_down()
		if on_shutdown.is_valid():
			on_shutdown.call()


class RefProbe:
	extends RefCounted
	var log: Array = []

	func _on_services_shutdown() -> void:
		log.append("shutdown:ref")


func before_each() -> void:
	reg = load("res://addons/mkit/kernel/services/service_registry.gd").new()


func after_each() -> void:
	reg.free()


# --- register_service ---


func test_tc_sr_01_register_and_retrieve() -> void:
	var obj := Node.new()
	assert_true(reg.register_service("foo", obj))
	assert_true(reg.has_service("foo"))
	assert_eq(reg.get_port("foo"), obj)
	obj.free()


func test_tc_sr_02_empty_id_is_noop() -> void:
	var obj := Node.new()
	assert_false(reg.register_service("", obj))
	assert_push_error("service_id is empty")
	assert_false(reg.has_service(""))
	obj.free()


func test_tc_sr_03_null_service_is_noop() -> void:
	assert_false(reg.register_service("bar", null))
	assert_push_error("service is null")
	assert_false(reg.has_service("bar"))


func test_tc_sr_04_duplicate_id_is_rejected() -> void:
	var obj1 := Node.new()
	var obj2 := Node.new()
	assert_true(reg.register_service("dup", obj1))
	assert_false(reg.register_service("dup", obj2))
	assert_push_error("Service already registered")
	assert_eq(reg.get_port("dup"), obj1)
	obj1.free()
	obj2.free()


func test_tc_sr_05_replace_service_replaces_existing() -> void:
	var obj1 := Node.new()
	var obj2 := Node.new()
	assert_true(reg.register_service("replace_me", obj1))
	assert_true(reg.replace_service("replace_me", obj2))
	assert_eq(reg.get_port("replace_me"), obj2)
	obj1.free()
	obj2.free()


func test_tc_sr_06_replace_service_rejects_missing_id() -> void:
	var obj := Node.new()
	assert_false(reg.replace_service("missing", obj))
	assert_push_error("missing service id")
	assert_false(reg.has_service("missing"))
	obj.free()


# --- has_service ---


func test_tc_sr_07_has_service_false_for_missing() -> void:
	assert_false(reg.has_service("not_there"))


func test_tc_sr_08_has_service_false_for_whitespace() -> void:
	assert_false(reg.has_service("   "))


# --- get_port ---


func test_tc_sr_09_get_port_null_for_missing() -> void:
	assert_null(reg.get_port("missing"))


func test_tc_sr_10_get_port_null_for_empty() -> void:
	assert_null(reg.get_port(""))


# --- unregister_service ---


func test_tc_sr_11_unregister_removes_service() -> void:
	var obj := Node.new()
	assert_true(reg.register_service("x", obj))
	reg.unregister_service("x")
	assert_false(reg.has_service("x"))
	obj.free()


func test_tc_sr_12_unregister_missing_is_safe() -> void:
	var obj := Node.new()
	assert_true(reg.register_service("kept", obj))
	reg.unregister_service("does_not_exist")
	assert_true(reg.has_service("kept"))
	assert_eq(reg.get_port("kept"), obj)
	assert_eq(reg.get_registered_service_ids(), ["kept"])
	obj.free()


# --- clear ---


func test_tc_sr_13_unregister_strips_edges() -> void:
	var obj := Node.new()
	assert_true(reg.register_service("trimmed", obj))
	reg.unregister_service("  trimmed  ")
	assert_false(reg.has_service("trimmed"))
	obj.free()


func test_tc_sr_14_clear_removes_all() -> void:
	var a := Node.new()
	var b := Node.new()
	assert_true(reg.register_service("a", a))
	assert_true(reg.register_service("b", b))
	reg.clear()
	assert_false(reg.has_service("a"))
	assert_false(reg.has_service("b"))
	a.free()
	b.free()


func test_tc_sr_15_registered_service_ids_are_sorted() -> void:
	var z := Node.new()
	var a := Node.new()
	assert_true(reg.register_service("zeta", z))
	assert_true(reg.register_service("alpha", a))
	assert_eq(reg.get_registered_service_ids(), ["alpha", "zeta"])
	z.free()
	a.free()



# --- ownership and lifecycle ---


func _probe(service_id: String, log: Array) -> LifecycleProbe:
	var probe := LifecycleProbe.new()
	probe.service_id = service_id
	probe.log = log
	probe.registry = reg
	return probe


func _adopt_three(log: Array) -> Dictionary:
	var services := {"first": _probe("first", log), "ref": RefProbe.new(), "last": _probe("last", log)}
	(services["ref"] as RefProbe).log = log
	assert_true(reg.adopt_services(services))
	return services


func test_tc_sr_16_adopt_registers_in_order_and_parents_nodes() -> void:
	var services := _adopt_three([])
	assert_eq(reg.get_owned_service_ids(), PackedStringArray(["first", "ref", "last"]))
	assert_eq((services["first"] as Node).get_parent(), reg)
	assert_eq(reg.get_port("ref"), services["ref"])


func test_tc_sr_17_adopt_conflict_registers_nothing() -> void:
	var existing := Node.new()
	assert_true(reg.register_service("taken", existing))
	var fresh := Node.new()
	var other := Node.new()

	assert_false(reg.adopt_services({"fresh": fresh, "taken": other}))
	assert_push_error("service id taken is already registered")
	assert_false(reg.has_service("fresh"))
	assert_eq(reg.get_port("taken"), existing)
	assert_eq(reg.get_owned_service_ids(), PackedStringArray())
	assert_null(fresh.get_parent())

	var plain := Object.new()
	assert_false(reg.adopt_services({"plain": plain}))
	assert_push_error("must be a Node or RefCounted")
	plain.free()
	existing.free()
	fresh.free()
	other.free()


func test_tc_sr_18_owned_ids_cannot_be_unregistered_or_replaced() -> void:
	var services := _adopt_three([])
	var replacement := Node.new()

	assert_false(reg.unregister_service("first"))
	assert_push_error("first is owned by the module composition")
	assert_false(reg.replace_service("first", replacement))
	assert_push_error("cannot be replaced at runtime")
	assert_eq(reg.get_port("first"), services["first"])
	replacement.free()


func test_tc_sr_19_non_owned_registrations_still_unregister_and_replace() -> void:
	_adopt_three([])
	var double := Node.new()
	var other := Node.new()
	assert_true(reg.register_service("double", double))
	assert_true(reg.replace_service("double", other))
	assert_true(reg.unregister_service("double"))
	assert_false(reg.unregister_service("double"), "missing id returns false")
	double.free()
	other.free()


func test_tc_sr_20_explicit_shutdown_runs_phases_in_reverse_then_releases() -> void:
	var log: Array = []
	var services := _adopt_three(log)
	var first_id := (services["first"] as Node).get_instance_id()
	var last_id := (services["last"] as Node).get_instance_id()
	var ref_watch: WeakRef = weakref(services["ref"])
	services.clear()

	assert_true(reg.shutdown_owned_services())

	assert_eq(
		log,
		["blocker:last", "blocker:first", "stopping:last", "stopping:first", "shutdown:last", "shutdown:ref", "shutdown:first"],
		"blockers, then stopping, then shutdown, each in reverse initialization order"
	)
	assert_false(is_instance_id_valid(first_id), "Node services are freed")
	assert_false(is_instance_id_valid(last_id))
	assert_null(ref_watch.get_ref(), "RefCounted services are released")
	assert_eq(reg.get_owned_service_ids(), PackedStringArray())
	assert_eq(reg.get_registered_service_ids(), [] as Array[String])

	log.clear()
	assert_true(reg.shutdown_owned_services(), "repeated call is a no-op")
	assert_eq(log, [])


func test_tc_sr_21_dependencies_stay_available_and_protected_during_hooks() -> void:
	var log: Array = []
	var services := _adopt_three(log)
	var first := services["first"] as LifecycleProbe
	var outcomes := {}
	var stranger := Node.new()
	first.on_shutdown = func() -> void:
		outcomes["reentrant_shutdown"] = reg.shutdown_owned_services()
		outcomes["clear"] = reg.clear()
		outcomes["unregister_owned"] = reg.unregister_service("last")
		outcomes["replace_owned"] = reg.replace_service("last", stranger)
		outcomes["adopt"] = reg.adopt_services({"new": RefCounted.new()})
		outcomes["lookup_last"] = reg.get_port("last") != null
		outcomes["visible"] = reg.get_registered_service_ids()
		outcomes["shutting_down"] = reg.is_shutting_down()

	assert_true(reg.shutdown_owned_services())

	assert_eq(outcomes["visible"], ["first", "last", "ref"], "every owned service is still registered")
	assert_true(outcomes["shutting_down"])
	for key in ["reentrant_shutdown", "clear", "unregister_owned", "replace_owned", "adopt"]:
		assert_false(outcomes[key], "%s is refused during shutdown" % key)
	assert_true(outcomes["lookup_last"], "lookups keep working during shutdown")
	assert_push_error("reentrant call refused")
	assert_push_error("reentrant call refused")
	assert_push_error("last is owned by the module composition")
	assert_push_error("cannot be replaced at runtime")
	assert_push_error("refused while owned services are shutting down")
	assert_false(reg.is_shutting_down())
	stranger.free()


func test_tc_sr_22_blocker_refuses_shutdown_without_any_change() -> void:
	var log: Array = []
	var services := _adopt_three(log)
	(services["first"] as LifecycleProbe).blocker = "scene change in progress"

	assert_false(reg.shutdown_owned_services())

	assert_push_error("refused, nothing changed: first: scene change in progress")
	assert_eq(log, ["blocker:last", "blocker:first"], "no stopping or shutdown hook ran")
	assert_eq(reg.get_owned_service_ids(), PackedStringArray(["first", "ref", "last"]))
	assert_false(reg.is_shutting_down())
	assert_false(reg.clear(), "clear() is refused too")
	assert_push_error("refused, nothing changed")
	assert_true(reg.has_service("first"))

	(services["first"] as LifecycleProbe).blocker = ""
	assert_true(reg.shutdown_owned_services(), "shutdown succeeds once the blocker is gone")


func test_tc_sr_23_clear_shuts_down_owned_then_drops_other_registrations() -> void:
	var log: Array = []
	_adopt_three(log)
	var double := Node.new()
	assert_true(reg.register_service("double", double))

	assert_true(reg.clear())

	assert_true(log.has("shutdown:first"))
	assert_eq(reg.get_registered_service_ids(), [] as Array[String])
	assert_true(is_instance_valid(double), "non-owned objects are not freed")
	double.free()


func test_tc_sr_24_exit_path_runs_shutdown_hooks_only_and_does_not_free() -> void:
	var log: Array = []
	var services := _adopt_three(log)
	var first := services["first"] as Node
	var last := services["last"] as Node

	reg._shutdown_on_exit()

	assert_eq(log, ["shutdown:last", "shutdown:ref", "shutdown:first"], "no blocker or stopping phase at exit")
	assert_true(is_instance_valid(first), "the engine frees Node services with the registry")
	assert_true(is_instance_valid(last))
	assert_eq(reg.get_owned_service_ids(), PackedStringArray())
	assert_eq(reg.get_registered_service_ids(), [] as Array[String])
	log.clear()
	reg._shutdown_on_exit()
	assert_eq(log, [], "repeated exit handling is a no-op")
	# after_each frees the registry, which frees its children.
