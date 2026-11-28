extends GameBootstrap
## Boot script of the village RPG demo (game/bootstrap.tscn). The module list lives in the scene;
## this script registers the built-in gameplay modules and swaps the demo's embedded scene router
## into the `scenes` module before boot.

const EmbeddedSceneRouter := preload("res://game/embedded_scene_router.gd")


func _register_modules(catalog: ModuleCatalog) -> void:
	MkitModules.register(catalog)
	catalog.replace(MkitModule.define("scenes", [], {SceneService.SERVICE_ID: EmbeddedSceneRouter}))
