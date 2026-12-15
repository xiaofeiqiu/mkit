extends RefCounted
# Private file port for one DurableDocumentStore operation. Test fixtures may
# override individual operations. Production callers use only the store API.

class Observation:
	var present: Variant # true, false, or null when presence cannot be determined
	var bytes: PackedByteArray
	var error: Error

	func _init(exists: Variant, failure: Error = OK, data := PackedByteArray()) -> void:
		present = exists
		error = failure
		bytes = data


var _writer: FileAccess


func exists(path: String) -> bool:
	return FileAccess.file_exists(path)


func observe(path: String, read_contents := true) -> Observation:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _probe_failed_open(path, FileAccess.get_open_error())
	if not read_contents:
		file.close()
		return Observation.new(true)
	var length := file.get_length()
	var error := file.get_error()
	var data := PackedByteArray()
	if error == OK and length > 0:
		data = file.get_buffer(length)
		error = file.get_error()
	file.close()
	if error == OK and data.size() != length:
		error = ERR_FILE_CANT_READ
	return Observation.new(true, error, data)


func _probe_failed_open(path: String, error: Error) -> Observation:
	# A false file_exists() alone also covers inaccessible files. Require a
	# successful parent listing before reporting an absent entry.
	if exists(path):
		return Observation.new(true, error)
	var parent := DirAccess.open(path.get_base_dir())
	if parent == null:
		return Observation.new(null, DirAccess.get_open_error())
	parent.include_hidden = true
	var listing_error := parent.list_dir_begin()
	if listing_error != OK:
		return Observation.new(null, listing_error)
	var name := parent.get_next()
	while not name.is_empty():
		if name == path.get_file():
			parent.list_dir_end()
			return Observation.new(true, error)
		name = parent.get_next()
	parent.list_dir_end()
	if error != ERR_FILE_NOT_FOUND and error != ERR_FILE_CANT_OPEN:
		return Observation.new(null, error)
	return Observation.new(false)


func open_temp(path: String) -> Error:
	_writer = FileAccess.open(path, FileAccess.WRITE)
	return FileAccess.get_open_error() if _writer == null else OK


func store(data: PackedByteArray) -> Error:
	var wrote := _writer.store_buffer(data)
	var error := _writer.get_error()
	return ERR_FILE_CANT_WRITE if not wrote and error == OK else error


func flush() -> Error:
	_writer.flush()
	return _writer.get_error()


func close() -> void:
	_writer.close()


func copy(source: String, temporary: String) -> Error:
	return DirAccess.copy_absolute(source, temporary)


func rename(temporary: String, target: String) -> Error:
	return DirAccess.rename_absolute(temporary, target)


func remove(temporary: String) -> Error:
	if DirAccess.dir_exists_absolute(temporary):
		return ERR_FILE_CANT_WRITE
	return DirAccess.remove_absolute(temporary)
