extends GameBootstrap
## Boot script of the village RPG demo (game/bootstrap.tscn). The module list lives in the scene;
## this script registers the game's scene router and damage policy before boot.

const EmbeddedSceneRouter := preload("res://game/embedded_scene_router.gd")


func _register_modules(catalog: ModuleCatalog) -> void:
	MkitModules.register(catalog)
	catalog.replace(MkitModule.define("scenes", [], {SceneService.SERVICE_ID: EmbeddedSceneRouter}))
	catalog.replace(MkitModule.define("combat", ["effects"], {CombatService.SERVICE_ID: preload("res://game/village_combat.gd")}))
