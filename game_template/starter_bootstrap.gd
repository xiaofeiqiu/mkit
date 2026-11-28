extends GameBootstrap
## Boot script of the starter template: registers the built-in gameplay modules so the
## module list in bootstrap.tscn can name them. Add your own modules here with catalog.add().


func _register_modules(catalog: ModuleCatalog) -> void:
	MkitModules.register(catalog)
