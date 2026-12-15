extends "res://addons/mkit/kernel/save/document_files.gd"
# Exercise real files except for the specific operation under test.

var primary: String
var fault := ""
var cleanup_failure := false
var after_error := ""
var replacement_text := ""
var operations: Array[String] = []
var attempts := 0


func _init(path: String) -> void:
	primary = path


func observe(path: String, read_contents := true) -> Observation:
	operations.append("observe " + path)
	var failure := fault
	if attempts > 0 and path == primary:
		failure = after_error
	if failure == "unknown" and path == primary:
		return Observation.new(null, ERR_FILE_NO_PERMISSION)
	if failure == "unreadable" and path == primary:
		return Observation.new(true, ERR_FILE_CANT_READ)
	if failure == "source_unknown" and path == primary + ".bak1":
		return Observation.new(null, ERR_FILE_NO_PERMISSION)
	if read_contents and failure == "temp_read" and path == primary + ".tmp":
		return Observation.new(true, ERR_FILE_CANT_READ)
	return super(path, read_contents)


func open_temp(path: String) -> Error:
	operations.append("open " + path)
	if fault == "temp_open":
		return ERR_FILE_CANT_OPEN
	return super(path)


func store(data: PackedByteArray) -> Error:
	if fault == "partial":
		super(data.slice(0, 2))
		return ERR_FILE_CANT_WRITE
	if fault == "parse":
		return super("{".to_utf8_buffer())
	if fault == "mismatch":
		return super('{"revision":5}'.to_utf8_buffer())
	return super(data)


func flush() -> Error:
	var error := super()
	return ERR_FILE_CANT_WRITE if fault == "flush" else error


func copy(source: String, temporary: String) -> Error:
	operations.append("copy " + temporary)
	var target := temporary.trim_suffix(".tmp").trim_prefix(primary + ".bak")
	if fault == "copy" + target:
		_put(temporary, "{")
		return ERR_FILE_CANT_WRITE
	if fault == "corrupt_copy" + target:
		_put(temporary, '{"revision":8}')
		return OK
	return super(source, temporary)


func rename(temporary: String, target: String) -> Error:
	operations.append("rename " + target)
	if target != primary:
		if fault == "rename" + target.trim_prefix(primary + ".bak"):
			return ERR_FILE_CANT_WRITE
		return super(temporary, target)
	attempts += 1
	if fault == "applied":
		var applied := super(temporary, target)
		assert(applied == OK)
		return ERR_FILE_CANT_WRITE
	if fault == "rename" or not after_error.is_empty() or not replacement_text.is_empty():
		if not replacement_text.is_empty():
			_put(target, replacement_text)
		return ERR_FILE_CANT_WRITE
	return super(temporary, target)


func remove(temporary: String) -> Error:
	operations.append("remove " + temporary)
	if cleanup_failure:
		return ERR_FILE_NO_PERMISSION
	return super(temporary)


func _put(path: String, data: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(data)
	file.close()
