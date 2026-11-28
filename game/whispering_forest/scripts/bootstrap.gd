extends GameBootstrap
## Whispering Forest boot script. It swaps its own CombatService subclass into the combat module
## and keeps a separate profile that the village scene loads itself, so the bootstrap does not
## read a profile (load_profile_on_boot = false in bootstrap.tscn).


func _register_modules(catalog: ModuleCatalog) -> void:
	MkitModules.register(catalog)
	catalog.replace(
		MkitModule.define(
			"combat",
			["effects"],
			{CombatService.SERVICE_ID: preload("res://game/whispering_forest/scripts/combat.gd")}
		)
	)
