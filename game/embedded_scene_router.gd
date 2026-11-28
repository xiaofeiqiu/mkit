extends SceneService
## Demo-only SceneService implementation, swapped into the `scenes` module before boot with
## `ModuleCatalog.replace()` (see demo_bootstrap.gd). While `host` is set, zone scenes are
## instanced under it inside the demo scene instead of replacing the whole scene; with no host
## it falls back to SceneService's native change. The demo scene sets `host` when it is ready
## and clears it when it leaves the tree. WorldService always keeps this same router.

## Node that receives embedded zone scenes; null means native whole-scene changes.
var host: Node = null


func change_scene(scene_path: String, boot_entry: bool = false) -> bool:
	if host == null or not is_instance_valid(host):
		return super.change_scene(scene_path, boot_entry)
	if _reject_if_pending(scene_path):
		return false
	if scene_path == "" or not ResourceLoader.exists(scene_path, "PackedScene"):
		scene_change_failed.emit(scene_path, "scene_not_found")
		return false
	var packed := load(scene_path) as PackedScene
	var instance := packed.instantiate() if packed != null else null
	if instance == null:
		scene_change_failed.emit(scene_path, "instantiate_failed")
		return false
	for child in host.get_children():
		host.remove_child(child)
		child.queue_free()
	scene_change_requested.emit(scene_path)
	host.add_child(instance)
	current_scene_path = scene_path
	scene_changed.emit(scene_path)
	return true
