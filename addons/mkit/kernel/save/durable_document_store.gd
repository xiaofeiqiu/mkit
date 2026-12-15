class_name DurableDocumentStore
extends RefCounted
## Synchronous, Node-free storage for one JSON object and zero to two backups.
## Construct with DurableDocumentStore.new("user://profile.json", 2). Supply a
## writable user://, res:// or absolute regular-file location in an existing
## directory. The caller owns the path, .bak1/.bak2 and corresponding .tmp
## names exclusively, without aliases or symlinks, and serializes all access
## across instances and processes. Calls on the same instance reject reentry.
## Both methods take a deterministic, synchronous, side-effect-free validator
## accepting one independent decoded Dictionary and returning a String (empty
## means valid). Use SaveData.read_int for integer fields. No adoption, restore,
## signal, retry or application state is part of this store.

## ROTATE retains prior valid versions. PRESERVE never touches any backup or
## backup temporary, even when the old primary is valid. Applies to one call.
enum BackupPolicy {
	## Normal writes may rotate the chain when the previous primary is valid.
	ROTATE,
	## Recovery writes change only the primary and its temporary.
	PRESERVE,
}

## Only COMMITTED authorizes adoption. UNCERTAIN requires caller reconciliation.
enum Status {
	## Failed before primary replacement, or confirmed the old state.
	NOT_COMMITTED,
	## Rename succeeded or the new valid value was confirmed after an error.
	COMMITTED,
	## Neither the new value nor unchanged prior bytes could be confirmed.
	UNCERTAIN,
}

## UNKNOWN cannot establish a new, empty store.
enum Presence {
	## The path exists. Check the slot code for read or validation failures.
	PRESENT,
	## The file is confirmed absent.
	MISSING,
	## Access or probe failures prevented determining presence.
	UNKNOWN,
}

## Stable machine-readable outcomes. CLEANUP_FAILED is diagnostic only.
enum Code {
	OK, INVALID_ARGUMENT, REENTRANT, INVALID_DOCUMENT, ENCODE_FAILED,
	TEMP_OPEN_FAILED, TEMP_WRITE_FAILED, TEMP_FLUSH_FAILED, TEMP_READ_FAILED,
	TEMP_PARSE_FAILED, TEMP_MISMATCH, VALIDATOR_CONTRACT_ERROR, VALIDATION_FAILED,
	BACKUP_COPY_FAILED, BACKUP_REPLACE_FAILED, PRIMARY_REPLACE_FAILED,
	REPLACE_UNCERTAIN, REPLACE_CONFIRMED, CLEANUP_FAILED,
	MISSING, PRESENCE_UNKNOWN, READ_FAILED, INVALID_JSON,
}

## Failed step or RECONCILE when a reported primary replacement error was resolved.
enum Step {
	NONE, PREPARE, TEMP_OPEN, TEMP_WRITE, TEMP_FLUSH_CLOSE, TEMP_READ,
	TEMP_VALIDATE, BACKUP_COPY, BACKUP_REPLACE, PRIMARY_REPLACE, RECONCILE,
}


## Evidence for a single location. Slot 0 is primary. Error is the engine
## error when available, and detail includes the validator's reason.
class Diagnostic:
	## Primary is 0. Backups are numbered from 1.
	var slot: int:
		get: return _slot
	## Exact location of this operation, including any temporary suffix.
	var path: String:
		get: return _path
	## Machine-readable result at this location.
	var code: Code:
		get: return _code
	## Godot Error if reported, otherwise OK.
	var error: Error:
		get: return _error
	## Human-readable detail such as the validator rejection reason.
	var detail: String:
		get: return _detail

	var _slot: int
	var _path: String
	var _code: Code
	var _error: Error
	var _detail: String

	func _init(index: int, location: String, reason: Code, failure: Error = OK, message := "") -> void:
		_slot = index
		_path = location
		_code = reason
		_error = failure
		_detail = message


## Final commit decision. A confirmed replacement has status COMMITTED,
## code REPLACE_CONFIRMED and step RECONCILE, retaining the rename error.
class WriteResult:
	## Commit decision independent of cleanup diagnostics.
	var status: Status:
		get: return _status
	## Outcome code. REPLACE_CONFIRMED also denotes success.
	var code: Code:
		get: return _code
	## NONE for normal success, otherwise the failure or reconciliation stage.
	var step: Step:
		get: return _step
	## Read-only evidence for this call, including cleanup errors.
	var diagnostics: Array[Diagnostic]:
		get: return _diagnostics

	var _status: Status
	var _code: Code
	var _step: Step
	var _diagnostics: Array[Diagnostic]

	func _init(outcome: Status, reason: Code, stage: Step, evidence: Array[Diagnostic]) -> void:
		_status = outcome
		_code = reason
		_step = stage
		_diagnostics = evidence


## Slot presence and diagnostics. Temporary files are observed without parsing.
class Slot:
	## Primary is 0. Backups are numbered from 1.
	var slot: int:
		get: return _diagnostic.slot
	## Exact location of this operation, including any temporary suffix.
	var path: String:
		get: return _diagnostic.path
	## Whether the file exists, independently of validity.
	var presence: Presence:
		get: return _presence
	## Machine-readable result at this location.
	var code: Code:
		get: return _diagnostic.code
	## Observation for this slot only.
	var diagnostic: Diagnostic:
		get: return _diagnostic

	var _diagnostic: Diagnostic
	var _presence: Presence

	func _init(evidence: Diagnostic, state: Presence) -> void:
		_diagnostic = evidence
		_presence = state


## Only a valid candidate has a document. Its Dictionary belongs to this
## result, separate from callback input, other slots and subsequent reads.
class Candidate extends Slot:
	## True only for a successfully parsed and validated document.
	var valid: bool:
		get: return code == Code.OK
	## An independent decoded Dictionary on success, null on failure.
	var document: Variant:
		get: return _document

	var _document: Variant

	func _init(evidence: Diagnostic, state: Presence, value: Variant = null) -> void:
		super(evidence, state)
		_document = value


## Status describes call admission. Inspect individual candidates even on OK.
## Candidates and temporaries are ordered by slot, including absent entries.
class ReadResult:
	## Call status. OK allows any combination of individual slot results.
	var status: Code:
		get: return _status
	## Read-only evidence for rejected slots, residual temporaries or admission failure.
	var diagnostics: Array[Diagnostic]:
		get: return _diagnostics
	## Primary and each enabled backup in slot order.
	var candidates: Array[Candidate]:
		get: return _candidates
	## Separate probes for each enabled temporary in slot order.
	var temporaries: Array[Slot]:
		get: return _temporaries

	var _status: Code
	var _diagnostics: Array[Diagnostic] = []
	var _candidates: Array[Candidate] = []
	var _temporaries: Array[Slot] = []

	func _init(outcome: Code) -> void:
		_status = outcome


const _Files := preload("res://addons/mkit/kernel/save/document_files.gd")
const _Codec := preload("res://addons/mkit/kernel/save/document_codec.gd")

var _path: String
var _count: int
var _busy := false


func _init(path: String, backup_count: int = 0) -> void:
	_path = path
	_count = backup_count


## Write an acyclic value tree of string-keyed dictionaries, arrays, null,
## booleans, strings, finite floats and integers within SaveData.MAX_SAFE_INT.
## StringName normalizes to String. Other Variants and lossy encodings fail.
## After flush, close and validated readback, ROTATE copies valid sources in
## descending slot order via verified temporaries. Use PRESERVE for recovery.
## Same-directory primary rename commits. Errors reconcile by comparing the
## new decoded value first, then exact old bytes or confirmed absence. Cleanup
## cannot change status. Assumes atomic rename and process termination only.
## No guarantee of persistence across power loss or an OS crash.
func write_document(document: Dictionary, validate: Callable, backup_policy: BackupPolicy = BackupPolicy.ROTATE) -> WriteResult:
	return _write(document, _Codec.new(validate), backup_policy)


# SaveService supplies its envelope codec for this call only. Every file
# observation in a write uses the same decoding and validation rules.
func _write(document: Dictionary, codec: _Codec, backup_policy: BackupPolicy = BackupPolicy.ROTATE) -> WriteResult:
	var admission := _admit(codec.validate)
	if admission == Code.OK and backup_policy not in [BackupPolicy.ROTATE, BackupPolicy.PRESERVE]:
		admission = Code.INVALID_ARGUMENT
	if admission != Code.OK:
		return _rejected(admission)
	_busy = true
	var result := _prepare(document, codec, backup_policy)
	result.diagnostics.make_read_only()
	_busy = false
	return result


## Enumerate enabled primary/backup slots and their temporaries without
## modifying files. Malformed, unreadable and absent entries remain distinct.
## Invalid callable admission rejects the call. A non-String result is a
## VALIDATOR_CONTRACT_ERROR on the affected candidate.
func read_candidates(validate: Callable) -> ReadResult:
	var result := ReadResult.new(_admit(validate))
	if result.status == Code.OK:
		_busy = true
		var files := _make_files()
		var codec := _Codec.new(validate)
		for index in range(_count + 1):
			var path := _slot_path(index)
			var candidate := _read_slot(files, index, codec)
			result.candidates.append(candidate)
			if not candidate.valid and candidate.presence != Presence.MISSING:
				result.diagnostics.append(candidate.diagnostic)
			var temp := path + ".tmp"
			var observation := files.observe(temp, false)
			var diagnostic := _file_diagnostic(index, temp, observation)
			var slot := Slot.new(diagnostic, _presence(observation))
			result.temporaries.append(slot)
			if slot.presence != Presence.MISSING:
				result.diagnostics.append(diagnostic)
		_busy = false
	else:
		result.diagnostics.append(Diagnostic.new(0, _path, result.status))
	result.candidates.make_read_only()
	result.temporaries.make_read_only()
	result.diagnostics.make_read_only()
	return result


func _admit(validate: Callable) -> Code:
	if _busy:
		return Code.REENTRANT
	if _count < 0 or _count > 2 or not _path.is_absolute_path() or _path.get_file() in ["", ".", ".."]:
		return Code.INVALID_ARGUMENT
	if _path.contains("://") and not (_path.begins_with("user://") or _path.begins_with("res://")):
		return Code.INVALID_ARGUMENT
	if not validate.is_valid() or validate.get_argument_count() != 1:
		return Code.VALIDATOR_CONTRACT_ERROR
	return Code.OK


func _slot_path(index: int) -> String:
	return _path if index == 0 else "%s.bak%d" % [_path, index]


func _presence(observation: _Files.Observation) -> Presence:
	if observation.present == null:
		return Presence.UNKNOWN
	return Presence.PRESENT if observation.present else Presence.MISSING


func _file_diagnostic(index: int, path: String, observation: _Files.Observation) -> Diagnostic:
	var code := Code.OK
	match _presence(observation):
		Presence.MISSING:
			code = Code.MISSING
		Presence.UNKNOWN:
			code = Code.PRESENCE_UNKNOWN
		Presence.PRESENT:
			if observation.error != OK:
				code = Code.READ_FAILED
	return Diagnostic.new(index, path, code, observation.error)


func _validate(index: int, path: String, document: Dictionary, validate: Callable) -> Diagnostic:
	# Dictionary.duplicate(true) stops at the engine recursion limit and
	# would silently hand deep validators a truncated tree.
	var reason: Variant = validate.call(ValueSnapshot.copy_dictionary(document))
	if not reason is String:
		return Diagnostic.new(index, path, Code.VALIDATOR_CONTRACT_ERROR)
	return Diagnostic.new(index, path, Code.OK if reason == "" else Code.VALIDATION_FAILED, OK, reason)


# SaveService also uses the per-slot reader for its lazy scene preflight.
func _read_slot(files: _Files, index: int, codec: _Codec) -> Candidate:
	return _candidate(index, files.observe(_slot_path(index)), codec)


func _candidate(index: int, observation: _Files.Observation, codec: _Codec) -> Candidate:
	var path := _slot_path(index)
	var diagnostic := _file_diagnostic(index, path, observation)
	if diagnostic.code != Code.OK:
		return Candidate.new(diagnostic, _presence(observation))
	var document: Variant = codec.decode(observation.bytes)
	if document == null:
		return Candidate.new(Diagnostic.new(index, path, Code.INVALID_JSON), Presence.PRESENT)
	diagnostic = _validate(index, path, document, codec.validate)
	return Candidate.new(diagnostic, Presence.PRESENT, document if diagnostic.code == Code.OK else null)


func _rejected(code: Code) -> WriteResult:
	var evidence: Array[Diagnostic] = [Diagnostic.new(0, _path, code)]
	evidence.make_read_only()
	return WriteResult.new(Status.NOT_COMMITTED, code, Step.PREPARE, evidence)


func _prepare(document: Dictionary, codec: _Codec, policy: BackupPolicy) -> WriteResult:
	var canonical: Variant = codec.canonical_value(document)
	if canonical == null:
		return _rejected(Code.INVALID_DOCUMENT)
	var bytes := _Codec.encode(document)
	var decoded: Variant = codec.decode(bytes)
	if decoded == null or not ValueSnapshot._matches_dictionary(canonical, decoded):
		return _rejected(Code.ENCODE_FAILED)
	# Verify the callback contract before touching the temporary. The actual
	# schema decision is made on a fresh parse of the on-disk bytes.
	if _validate(0, _path, decoded, codec.validate).code == Code.VALIDATOR_CONTRACT_ERROR:
		return _rejected(Code.VALIDATOR_CONTRACT_ERROR)
	var files := _make_files()
	var temp := _path + ".tmp"
	var error := files.open_temp(temp)
	if error != OK:
		return _failed(Step.TEMP_OPEN, Diagnostic.new(0, temp, Code.TEMP_OPEN_FAILED, error))
	var result := _commit(files, bytes, decoded, codec, policy)
	if result.code != Code.OK:
		_cleanup(files, 0, result.diagnostics)
	return result


func _failed(step: Step, diagnostic: Diagnostic) -> WriteResult:
	return WriteResult.new(Status.NOT_COMMITTED, diagnostic.code, step, [diagnostic])


func _commit(files: _Files, bytes: PackedByteArray, expected: Dictionary, codec: _Codec, policy: BackupPolicy) -> WriteResult:
	var temp := _path + ".tmp"
	var write_error := files.store(bytes)
	var flush_error := files.flush()
	files.close()
	if write_error != OK:
		return _failed(Step.TEMP_WRITE, Diagnostic.new(0, temp, Code.TEMP_WRITE_FAILED, write_error))
	if flush_error != OK:
		return _failed(Step.TEMP_FLUSH_CLOSE, Diagnostic.new(0, temp, Code.TEMP_FLUSH_FAILED, flush_error))
	_on_checkpoint("K1", 0)
	var readback := files.observe(temp)
	if not readback.present or readback.error != OK:
		return _failed(Step.TEMP_READ, Diagnostic.new(0, temp, Code.TEMP_READ_FAILED, readback.error))
	var actual: Variant = codec.decode(readback.bytes)
	if actual == null:
		return _failed(Step.TEMP_VALIDATE, Diagnostic.new(0, temp, Code.TEMP_PARSE_FAILED))
	if not ValueSnapshot._matches_dictionary(actual, expected):
		return _failed(Step.TEMP_VALIDATE, Diagnostic.new(0, temp, Code.TEMP_MISMATCH))
	var validation := _validate(0, temp, actual, codec.validate)
	if validation.code != Code.OK:
		return _failed(Step.TEMP_VALIDATE, validation)
	_on_checkpoint("K2", 0)
	var before := files.observe(_path)
	if policy == BackupPolicy.ROTATE and _count > 0:
		var failure := _rotate(files, before, codec)
		if failure != null:
			return failure
	_on_checkpoint("K4", 0)
	var error := files.rename(temp, _path)
	var result := WriteResult.new(Status.COMMITTED, Code.OK, Step.NONE, [])
	if error != OK:
		result = _reconcile(files.observe(_path), before, expected, codec, error)
	if result.status == Status.COMMITTED:
		_on_checkpoint("K5", 0)
	return result


func _rotate(files: _Files, primary: _Files.Observation, codec: _Codec) -> WriteResult:
	var current := _candidate(0, primary, codec)
	if current.code == Code.VALIDATOR_CONTRACT_ERROR:
		return _failed(Step.BACKUP_COPY, current.diagnostic)
	if not current.valid:
		return null # Keep the entire chain when the primary is not known good.
	for index in range(_count, 0, -1):
		var source := primary
		if index > 1:
			source = files.observe(_slot_path(index - 1))
			var prior := _candidate(index - 1, source, codec)
			if prior.code in [Code.PRESENCE_UNKNOWN, Code.READ_FAILED, Code.VALIDATOR_CONTRACT_ERROR]:
				return _failed(Step.BACKUP_COPY, prior.diagnostic)
			if not prior.valid:
				continue
		var failure := _copy_backup(files, index, source.bytes)
		if failure != null:
			_cleanup(files, index, failure.diagnostics)
			return failure
	return null


func _copy_backup(files: _Files, index: int, expected: PackedByteArray) -> WriteResult:
	var target := _slot_path(index)
	var temp := target + ".tmp"
	var error := files.copy(_slot_path(index - 1), temp)
	if error == OK:
		var copy := files.observe(temp)
		error = copy.error
		if error == OK and (not copy.present or copy.bytes != expected):
			error = ERR_FILE_CORRUPT
	if error != OK:
		return _failed(Step.BACKUP_COPY, Diagnostic.new(index, temp, Code.BACKUP_COPY_FAILED, error))
	_on_checkpoint("K3", index)
	error = files.rename(temp, target)
	if error != OK:
		return _failed(Step.BACKUP_REPLACE, Diagnostic.new(index, target, Code.BACKUP_REPLACE_FAILED, error))
	return null


func _reconcile(after: _Files.Observation, before: _Files.Observation, expected: Dictionary, codec: _Codec, error: Error) -> WriteResult:
	var evidence: Array[Diagnostic] = [Diagnostic.new(0, _path, Code.PRIMARY_REPLACE_FAILED, error)]
	var candidate := _candidate(0, after, codec)
	if candidate.valid and ValueSnapshot._matches_dictionary(candidate.document, expected):
		return WriteResult.new(Status.COMMITTED, Code.REPLACE_CONFIRMED, Step.RECONCILE, evidence)
	if not candidate.valid:
		evidence.append(candidate.diagnostic)
	var unchanged := _presence(before) == Presence.MISSING and candidate.presence == Presence.MISSING
	if before.present and before.error == OK and after.present and after.error == OK:
		unchanged = before.bytes == after.bytes
	if unchanged:
		return WriteResult.new(Status.NOT_COMMITTED, Code.PRIMARY_REPLACE_FAILED, Step.PRIMARY_REPLACE, evidence)
	return WriteResult.new(Status.UNCERTAIN, Code.REPLACE_UNCERTAIN, Step.RECONCILE, evidence)


func _cleanup(files: _Files, index: int, evidence: Array[Diagnostic]) -> void:
	var temp := _slot_path(index) + ".tmp"
	var probe := files.observe(temp, false)
	if _presence(probe) == Presence.MISSING:
		return
	var error := files.remove(temp)
	if error != OK:
		evidence.append(Diagnostic.new(index, temp, Code.CLEANUP_FAILED, error))


# Test-only seams. Production code must not call or override these. Each
# operation gets one file port, never shared through a global switch.
func _make_files() -> _Files:
	return _Files.new()


# K1 closed temp, K2 verified temp, K3 verified backup copy (slot 2 or 1),
# K4 before primary rename, K5 confirmed commit. Tests may stop their process.
func _on_checkpoint(_point: String, _slot: int) -> void:
	pass
