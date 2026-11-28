extends GutTest
## ModuleCatalog: registration, dependency completion, deterministic order, unknown modules,
## cycles, and every rule of the replacement contract.


class BaseService:
	extends Node


class DerivedService:
	extends BaseService


class UnrelatedService:
	extends Node


class PlainObject:
	extends Object


var catalog: ModuleCatalog


func before_each() -> void:
	catalog = ModuleCatalog.new()
	assert_true(catalog.add(MkitModule.define("core")))


func _ids(modules: Array[MkitModule]) -> PackedStringArray:
	var ids := PackedStringArray()
	for module in modules:
		ids.append(module.id)
	return ids


func _resolve(requested: PackedStringArray) -> Dictionary:
	var errors: Array[String] = []
	var ordered := catalog.resolve(requested, errors)
	return {"ids": _ids(ordered), "errors": errors}


func test_add_and_lookup() -> void:
	var module := MkitModule.define("a", [], {"a.s": BaseService})
	assert_true(catalog.add(module))
	assert_true(catalog.has_module("a"))
	assert_eq(catalog.get_module("a"), module)
	assert_null(catalog.get_module("missing"))
	assert_eq(catalog.get_errors(), [] as Array[String])


func test_duplicate_and_invalid_declarations_are_recorded() -> void:
	assert_true(catalog.add(MkitModule.define("a")))
	assert_false(catalog.add(MkitModule.define("a")))
	assert_false(catalog.add(MkitModule.define("")))
	assert_false(catalog.add(MkitModule.define("self", ["self"])))
	assert_false(catalog.add(MkitModule.define("bad", [], {"bad.s": null})))
	assert_false(catalog.add(MkitModule.define("res", [], {"res.s": PlainObject})))
	assert_false(catalog.add(null))
	var errors := catalog.get_errors()
	assert_eq(errors.size(), 6)
	assert_string_contains(errors[0], "duplicate module id 'a'")
	assert_string_contains(errors[2], "requires itself")
	assert_string_contains(errors[3], "without a class")
	assert_string_contains(errors[4], "must extend Node or RefCounted")
	var result := _resolve(["a"])
	assert_eq(result.ids, PackedStringArray(), "a catalog with errors resolves nothing")
	assert_eq(result.errors.size(), 6)


func test_core_cannot_require_modules() -> void:
	var fresh := ModuleCatalog.new()
	assert_false(fresh.add(MkitModule.define("core", ["x"])))
	assert_string_contains(fresh.get_errors()[0], "cannot require other modules")


func test_resolve_completes_dependencies_in_post_order() -> void:
	catalog.add(MkitModule.define("effects"))
	catalog.add(MkitModule.define("loot", ["effects"]))
	catalog.add(MkitModule.define("scenes"))
	catalog.add(MkitModule.define("audio"))
	catalog.add(MkitModule.define("world", ["audio", "loot", "scenes"]))
	catalog.add(MkitModule.define("game", ["world", "effects"]))

	var result := _resolve(["game"])

	assert_eq(result.errors, [] as Array[String])
	assert_eq(result.ids, PackedStringArray(["core", "audio", "effects", "loot", "scenes", "world", "game"]))


func test_resolve_is_deterministic_and_follows_list_order() -> void:
	catalog.add(MkitModule.define("b"))
	catalog.add(MkitModule.define("a"))
	catalog.add(MkitModule.define("c", ["a"]))
	assert_eq(_resolve(["b", "c"]).ids, PackedStringArray(["core", "b", "a", "c"]))
	assert_eq(_resolve(["c", "b"]).ids, PackedStringArray(["core", "a", "c", "b"]))
	assert_eq(_resolve(["c", "b"]).ids, _resolve(["c", "b"]).ids)


func test_duplicates_and_explicit_core_are_accepted() -> void:
	catalog.add(MkitModule.define("a"))
	assert_eq(_resolve(["core", "a", "a", "core"]).ids, PackedStringArray(["core", "a"]))


func test_optional_dependencies_are_not_composed_or_ordered() -> void:
	catalog.add(MkitModule.define("pool"))
	catalog.add(MkitModule.define("effects", [], {}, ["pool"]))
	assert_eq(_resolve(["effects"]).ids, PackedStringArray(["core", "effects"]))


func test_unknown_module_reports_reference_path() -> void:
	catalog.add(MkitModule.define("game", ["combat"]))
	catalog.add(MkitModule.define("combat", ["effects"]))

	var listed := _resolve(["nope"])
	assert_eq(listed.ids, PackedStringArray())
	assert_eq(listed.errors, ["unknown module 'nope' (listed in modules)"] as Array[String])

	var nested := _resolve(["game"])
	assert_eq(nested.ids, PackedStringArray())
	assert_eq(nested.errors, ["unknown module 'effects' (required via game -> combat -> effects)"] as Array[String])


func test_cycles_report_the_full_cycle() -> void:
	catalog.add(MkitModule.define("a", ["b"]))
	catalog.add(MkitModule.define("b", ["c"]))
	catalog.add(MkitModule.define("c", ["a"]))
	catalog.add(MkitModule.define("entry", ["a"]))

	var result := _resolve(["entry"])

	assert_eq(result.ids, PackedStringArray())
	assert_eq(result.errors, ["dependency cycle: a -> b -> c -> a"] as Array[String])


func test_cycle_through_core_is_reported() -> void:
	var fresh := ModuleCatalog.new()
	fresh.add(MkitModule.define("core"))
	fresh.add(MkitModule.define("x", ["x2"]))
	fresh.add(MkitModule.define("x2", ["x"]))
	var errors: Array[String] = []
	assert_eq(fresh.resolve(["x"], errors).size(), 0)
	assert_eq(errors, ["dependency cycle: x -> x2 -> x"] as Array[String])


func test_missing_core_fails() -> void:
	var fresh := ModuleCatalog.new()
	var errors: Array[String] = []
	assert_eq(fresh.resolve([], errors).size(), 0)
	assert_string_contains(errors[0], "no 'core' module")


# --- replacement contract ---


func _original() -> MkitModule:
	var module := MkitModule.define("svc", ["dep"], {"svc.main": BaseService, "svc.extra": BaseService})
	catalog.add(MkitModule.define("dep"))
	catalog.add(MkitModule.define("other"))
	catalog.add(module)
	return module


func test_valid_replacement_with_same_or_derived_classes_and_more_requires() -> void:
	_original()
	var replacement := MkitModule.define(
		"svc", ["dep", "other"], {"svc.main": DerivedService, "svc.extra": BaseService}
	)
	assert_true(catalog.replace(replacement))
	assert_eq(catalog.get_module("svc"), replacement)
	assert_eq(catalog.get_errors(), [] as Array[String])
	assert_eq(_resolve(["svc"]).ids, PackedStringArray(["core", "dep", "other", "svc"]))


func test_core_may_be_replaced_under_the_same_contract() -> void:
	var fresh := ModuleCatalog.new()
	fresh.add(MkitModule.define("core", [], {"core.s": BaseService}))
	assert_true(fresh.replace(MkitModule.define("core", [], {"core.s": DerivedService})))
	assert_false(fresh.replace(MkitModule.define("core", [], {"core.s": UnrelatedService})))


func test_replacement_violations_are_rejected_and_keep_the_original() -> void:
	var original := _original()
	var violations := {
		"unknown module": MkitModule.define("ghost", [], {}),
		"missing service": MkitModule.define("svc", ["dep"], {"svc.main": BaseService}),
		"extra service": MkitModule.define(
			"svc", ["dep"], {"svc.main": BaseService, "svc.extra": BaseService, "svc.more": BaseService}
		),
		"unrelated class": MkitModule.define("svc", ["dep"], {"svc.main": UnrelatedService, "svc.extra": BaseService}),
		"dropped requires": MkitModule.define("svc", [], {"svc.main": BaseService, "svc.extra": BaseService}),
	}
	var expected := {
		"unknown module": "cannot replace unknown module 'ghost'",
		"missing service": "must declare exactly the services",
		"extra service": "must declare exactly the services",
		"unrelated class": "must be",
		"dropped requires": "must keep requiring 'dep'",
	}
	for name in violations:
		var errors_before := catalog.get_errors().size()
		assert_false(catalog.replace(violations[name]), name)
		assert_eq(catalog.get_errors().size(), errors_before + 1, name)
		assert_string_contains(catalog.get_errors().back(), expected[name])
		assert_eq(catalog.get_module("svc"), original, "%s keeps the original" % name)
	assert_eq(_resolve(["svc"]).ids, PackedStringArray(), "resolve fails after a rejected replacement")
