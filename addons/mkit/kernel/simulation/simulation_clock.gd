class_name SimulationClock
extends RefCounted
## Single-owner integer millisecond clock and indexed task scheduler. Manual and
## real-time advancement use the same execution path. No scene tree or global time.
## The simulation owner must explicitly close its clock to release captured callbacks.

## Largest representable logical millisecond, task ID and sequence counter.
const _MAX_INT: int = 9223372036854775807
## Reserved sticky fault pause reason; callers cannot remove it.
const _FAULT: StringName = &"fault"

## Eight distinct outcomes of a bounded manual run. Only CONDITION_MET means the
## requested condition was reached. INVALID_CALL and DISPOSED are not recoverable pauses.
enum StopReason {
	CONDITION_MET, ## The supplied predicate is true.
	PAUSED, ## A pause reason or an in-operation pause interruption stopped advancement.
	IDLE, ## No queued task can advance an unmet condition.
	TIME_LIMIT, ## The next task is beyond the inclusive time horizon.
	TASK_LIMIT, ## The task budget is exhausted before the next eligible task.
	SAME_TIME_LIMIT, ## Sticky same-millisecond runaway protection.
	INVALID_CALL, ## Invalid arguments, predicate, reentry or lack of advancement authority.
	DISPOSED, ## The clock was permanently closed before or during this run.
}

## Internal synchronous lifecycle handoff. Use only the controlled public
## connect_advance_completed / disconnect_advance_completed methods.
signal _advance_completed

## Internal outcomes distinguish execution budgets from retiring an invalid queue record.
enum _StepResult { EXECUTED, RETIRED_INVALID, TASK_LIMIT, SAME_TIME_LIMIT }

class TaskRecord:
	extends RefCounted
	var id: int
	var due_ms: int
	var order: int
	var enqueue_seq: int
	var period_ms: int
	var scope: TaskScope
	var callback: Callable
	var heap_index: int = -1

var _now_ms: int = 0
var _root_scope: TaskScope
var _closed: bool = false
var _heap: Array[TaskRecord] = []
var _tasks: Dictionary = {}
var _last_id: int = 0
var _last_seq: int = 0
var _max_tasks_per_time: int
var _tasks_at_now: int = 0
var _pause_reasons: Dictionary = {}
var _pause_revision: int = 0
var _advancing: bool = false
var _completing: bool = false
var _fault_diagnostic: Dictionary = {}
var _interrupted: bool = false
var _driver_ref: WeakRef
var _binding_token: int = 0
var _last_binding_token: int = 0

## Current logical time in integer milliseconds.
var now_ms: int:
	get:
		return _now_ms
	set(_value):
		push_error("SimulationClock.now_ms is read-only")

## Root task scope; cancellation closes the task tree without closing the clock.
var root_scope: TaskScope:
	get:
		return _root_scope
	set(_value):
		push_error("SimulationClock.root_scope is read-only")

## Whether the clock has permanently closed.
var is_closed: bool:
	get:
		return _closed
	set(_value):
		push_error("SimulationClock.is_closed is read-only")

## Incremented on each effective pause/resume transition, even at the same logical time.
var pause_revision: int:
	get:
		return _pause_revision
	set(_value):
		push_error("SimulationClock.pause_revision is read-only")


func _init(max_tasks_per_time_ms: int = 10000) -> void:
	_root_scope = TaskScope.new(self)
	_max_tasks_per_time = max_tasks_per_time_ms
	if max_tasks_per_time_ms <= 0:
		push_error("SimulationClock: same-time task limit must be positive")
		_close()


## Schedule at an absolute logical millisecond. Returns an inert handle on invalid input.
func at(time_ms: int, task: Callable, scope: TaskScope = null, order: int = 0) -> TaskHandle:
	return _schedule(time_ms, 0, task, scope, order)


## Schedule after a nonnegative logical millisecond delay.
func after(delay_ms: int, task: Callable, scope: TaskScope = null, order: int = 0) -> TaskHandle:
	if not _can_add(_now_ms, delay_ms):
		return _invalid_handle("invalid delay or due time overflow")
	return _schedule(_now_ms + delay_ms, 0, task, scope, order)


## Schedule periodically from the previous planned due time. -1 first delay means period.
func every(period_ms: int, task: Callable, first_delay_ms: int = -1, scope: TaskScope = null, order: int = 0) -> TaskHandle:
	if period_ms <= 0:
		return _invalid_handle("period must be positive")
	var delay: int = period_ms if first_delay_ms == -1 else first_delay_ms
	if not _can_add(_now_ms, delay):
		return _invalid_handle("invalid first delay or due time overflow")
	return _schedule(_now_ms + delay, period_ms, task, scope, order)


## Earliest queued due time; -1 if none remain.
func next_due_ms() -> int:
	return -1 if _heap.is_empty() else _heap[0].due_ms


## Advance manually by nonnegative logical milliseconds, executing all tasks due through the target.
## Zero advances drain tasks due now. Paused, interrupted or invalid calls do not incur time debt.
func advance(delta_ms: int) -> int:
	return _advance(delta_ms, null, 0)


## Jump directly between scheduled task times until stop is true or a bounded stop reason occurs.
## The zero-argument predicate must return bool and only inspect owner state. Both budgets
## are nonnegative; the time horizon is inclusive and relative to the entry time.
## Manual run_until is unavailable while a RealtimeDriver owns this clock.
func run_until(stop: Callable, max_ms: int, max_tasks: int) -> StopReason:
	if _closed:
		push_error("SimulationClock: run_until on disposed clock")
		return StopReason.DISPOSED
	if _advancing or not _can_add(_now_ms, max_ms) or max_tasks < 0 or not _valid_stop(stop):
		push_error("SimulationClock: invalid or reentrant run_until")
		return StopReason.INVALID_CALL
	if not _authorized(null, 0):
		push_error("SimulationClock: run_until without current driver authority")
		return StopReason.INVALID_CALL
	_advancing = true
	_interrupted = false
	var reason: StopReason = _run_until(stop, _now_ms + max_ms, max_tasks)
	_finish_advance()
	return reason


func _valid_stop(stop: Callable) -> bool:
	return stop.is_valid() and stop.get_argument_count() == 0


func _run_until(stop: Callable, horizon: int, max_tasks: int) -> StopReason:
	var executed: int = 0
	var check_stop: bool = true
	# A disposed or faulted clock must not evaluate a potentially released owner.
	while not _closed and not is_faulted():
		if check_stop:
			if not _valid_stop(stop):
				push_error("SimulationClock: run_until predicate is no longer valid")
				return StopReason.INVALID_CALL
			var satisfied: Variant = stop.call()
			# Disposal and sticky fault outrank the result, including a true predicate.
			if _closed:
				return StopReason.DISPOSED
			if is_faulted():
				return StopReason.SAME_TIME_LIMIT
			if typeof(satisfied) != TYPE_BOOL:
				push_error("SimulationClock: run_until predicate must return bool")
				return StopReason.INVALID_CALL
			if satisfied:
				return StopReason.CONDITION_MET
		if _interrupted or is_paused():
			return StopReason.PAUSED
		if _heap.is_empty():
			return StopReason.IDLE
		if _heap[0].due_ms > horizon:
			_move_to(horizon)
			return StopReason.TIME_LIMIT
		var step: _StepResult = _execute_next(executed < max_tasks)
		match step:
			_StepResult.TASK_LIMIT:
				return StopReason.TASK_LIMIT
			_StepResult.SAME_TIME_LIMIT:
				return StopReason.SAME_TIME_LIMIT
			_StepResult.EXECUTED:
				executed += 1
				check_stop = true
			_StepResult.RETIRED_INVALID:
				# Retirement did not invoke a task or change the logical time.
				check_stop = false
	# Loop exit is only possible on permanent disposal or a sticky same-time fault.
	return StopReason.DISPOSED if _closed else StopReason.SAME_TIME_LIMIT


## Add a nonempty, nonreserved reason. A valid request to pause an unpaused
## clock interrupts an active advance even if the pause revision is exhausted.
## On exhaustion the error is reported and the pause set/revision stay unchanged;
## the current operation stops after its callback, not at the requested horizon.
## This interruption is not a sticky fault and does not admit an invalid request.
func pause(reason: StringName) -> void:
	if not _valid_pause_reason(reason):
		return
	if _pause_reasons.has(reason):
		return
	if _pause_reasons.is_empty():
		# Interruption belongs to this admitted operation; persistent pause
		# state still requires a fresh revision. Rejecting that revision
		# must not allow later tasks or the unused budget to run.
		if _advancing:
			_interrupted = true
		if not _bump_pause_revision():
			return
	_pause_reasons[reason] = true


## Remove only the specified reason. The reserved fault cannot be cleared.
func resume(reason: StringName) -> void:
	if not _valid_pause_reason(reason):
		return
	if not _pause_reasons.has(reason):
		return
	if _pause_reasons.size() == 1 and not _bump_pause_revision():
		return
	_pause_reasons.erase(reason)


## True while any effective pause reason remains.
func is_paused() -> bool:
	return not _pause_reasons.is_empty()


## True for the complete admitted outer operation, including its exit handoff.
## Independent of pause/fault state and remains true through in-flight disposal.
func is_advancing() -> bool:
	return _advancing


## True only inside the synchronous exit handoff of an admitted advance.
func is_completing() -> bool:
	return _completing


## Register one synchronous zero-argument exit callback (including valid bound Callables).
## Reject invalid, duplicate, busy or closed registration without changing connections.
## Each admitted outer advance/run_until emits once after its result is fixed, with
## is_advancing() still true. The authorized owner may cancel, unbind or dispose here;
## other observers are read-only. No native connection flags or direct signal access.
func connect_advance_completed(callback: Callable) -> bool:
	if _closed or _advancing:
		push_error("SimulationClock: cannot connect completion while advancing or closed")
		return false
	if not callback.is_valid() or callback.get_argument_count() != 0:
		push_error("SimulationClock: completion callback must be a valid zero-argument Callable")
		return false
	if _advance_completed.is_connected(callback):
		push_error("SimulationClock: completion callback already connected")
		return false
	return _advance_completed.connect(callback) == OK


## Remove an existing callback while open, including during the synchronous handoff.
## False for a missing connection or closed clock. Close releases all remaining
## connections immediately when idle, or after the final in-flight handoff returns.
func disconnect_advance_completed(callback: Callable) -> bool:
	if _closed or not _advance_completed.is_connected(callback):
		return false
	_advance_completed.disconnect(callback)
	return true


## True when the sticky same-time limit fault has been entered, even after close.
func is_faulted() -> bool:
	return not _fault_diagnostic.is_empty()


## Independent value-only snapshot of the first sticky fault, or an empty dictionary.
## Includes reason, now_ms, due_ms, task_id and order; retained after disposal.
func get_fault_diagnostic() -> Dictionary:
	return _fault_diagnostic.duplicate()


func _can_add(base: int, delta: int) -> bool:
	return delta >= 0 and base <= _MAX_INT - delta


func _invalid_handle(reason: String) -> TaskHandle:
	push_error("SimulationClock: " + reason)
	return TaskHandle.new()


## True for a registered live scope in this clock’s tree. If within is supplied,
## it must be that scope or one of its actual ancestors.
func owns_active_scope(scope: TaskScope, within: TaskScope = null) -> bool:
	if scope == null or scope._closed or scope._clock() != self:
		return false
	var cursor := scope
	var inside := within == null or cursor == within
	while cursor != _root_scope:
		var parent := cursor._parent()
		if parent == null or parent._closed or not parent._children.has(cursor):
			return false
		cursor = parent
		inside = inside or cursor == within
	return inside and not cursor._closed


func _create_child(parent: TaskScope) -> TaskScope:
	if _closed or _completing or is_faulted() or not owns_active_scope(parent):
		push_error("SimulationClock: invalid or closed parent scope")
		return null
	var scope := TaskScope.new(self, parent)
	parent._children.append(scope)
	return scope


func _schedule(due: int, period: int, callback: Callable, scope: TaskScope, order: int) -> TaskHandle:
	if _closed:
		return _invalid_handle("clock is closed")
	if _completing or is_faulted():
		return _invalid_handle("cannot schedule during exit handoff or sticky fault")
	if due < _now_ms:
		return _invalid_handle("cannot schedule in the past")
	if not callback.is_valid() or callback.get_argument_count() != 0:
		return _invalid_handle("task must be a valid zero-argument Callable")
	if scope == null:
		scope = _root_scope
	if not owns_active_scope(scope):
		return _invalid_handle("invalid or closed task scope")
	if _last_id == _MAX_INT or _last_seq == _MAX_INT:
		return _invalid_handle("task id or queue sequence exhausted")
	_last_id += 1
	_last_seq += 1
	var record := TaskRecord.new()
	record.id = _last_id
	record.due_ms = due
	record.order = order
	record.enqueue_seq = _last_seq
	record.period_ms = period
	record.scope = scope
	record.callback = callback
	_tasks[record.id] = record
	scope._task_ids[record.id] = true
	_heap_push(record)
	return TaskHandle.new(self, record.id)


func _is_task_pending(task_id: int) -> bool:
	var record := _tasks.get(task_id) as TaskRecord
	return record != null and record.heap_index >= 0


func _cancel_task(task_id: int) -> void:
	var record := _tasks.get(task_id) as TaskRecord
	if record == null:
		return
	if record.heap_index >= 0:
		_heap_remove(record.heap_index)
	_tasks.erase(task_id)
	record.scope._task_ids.erase(task_id)
	record.scope = null
	record.callback = Callable()


func _cancel_scope(scope: TaskScope) -> void:
	if scope == null or scope._closed:
		return
	if not owns_active_scope(scope):
		push_error("SimulationClock: scope does not belong to this clock")
		return
	# Mark the entire subtree closed before releasing any callback references.
	var subtree: Array[TaskScope] = []
	var stack: Array[TaskScope] = [scope]
	while not stack.is_empty():
		var current := stack.pop_back() as TaskScope
		current._closed = true
		subtree.append(current)
		stack.append_array(current._children)
	var parent := scope._parent()
	if parent != null:
		parent._children.erase(scope)
	for current in subtree:
		for task_id: int in current._task_ids.keys():
			_cancel_task(task_id)
		current._children.clear()
		current._parent_ref = null
		current._clock_ref = null


func _valid_pause_reason(reason: StringName) -> bool:
	if _closed or _completing or reason == &"" or reason == _FAULT:
		push_error("SimulationClock: invalid pause reason or closed clock")
		return false
	return true


func _bump_pause_revision() -> bool:
	if _pause_revision == _MAX_INT:
		push_error("SimulationClock: pause revision exhausted")
		return false
	_pause_revision += 1
	return true


func _move_to(time_ms: int) -> void:
	if time_ms > _now_ms:
		_now_ms = time_ms
		_tasks_at_now = 0


# Shared indexed-heap selection and execution for both advancement modes.
# Invalid head records are retired within the time horizon before checking the
# execution budget or same-time cap. They invoke no callback and advance no time.
func _execute_next(can_execute: bool = true) -> _StepResult:
	var record := _heap[0]
	var callback: Callable = record.callback
	if not callback.is_valid() or callback.get_argument_count() != 0:
		push_error("SimulationClock: task callback is no longer valid")
		_cancel_task(record.id)
		return _StepResult.RETIRED_INVALID
	if not can_execute:
		return _StepResult.TASK_LIMIT
	_move_to(record.due_ms)
	if _tasks_at_now >= _max_tasks_per_time:
		if _pause_reasons.is_empty():
			_bump_pause_revision()
		# Latch value-only diagnostics before any notification or error logging.
		_fault_diagnostic = {
			"reason": "same_time_limit",
			"now_ms": _now_ms,
			"due_ms": record.due_ms,
			"task_id": record.id,
			"order": record.order,
		}
		_pause_reasons[_FAULT] = true
		_interrupted = true
		push_error("SimulationClock: same-time task limit at %d order=%d task=%d" % [record.due_ms, record.order, record.id])
		return _StepResult.SAME_TIME_LIMIT
	_tasks_at_now += 1
	_heap_remove(0)
	callback.call()
	# Cancellation or disposal may have retired this record synchronously.
	if not _tasks.has(record.id):
		return _StepResult.EXECUTED
	if record.period_ms == 0:
		_cancel_task(record.id)
		return _StepResult.EXECUTED
	if not _can_add(record.due_ms, record.period_ms) or _last_seq == _MAX_INT:
		push_error("SimulationClock: periodic due time or queue sequence overflow")
		_cancel_task(record.id)
		return _StepResult.EXECUTED
	if not record.callback.is_valid() or record.callback.get_argument_count() != 0:
		push_error("SimulationClock: periodic callback is no longer valid")
		_cancel_task(record.id)
		return _StepResult.EXECUTED
	record.due_ms += record.period_ms
	_last_seq += 1
	record.enqueue_seq = _last_seq
	_heap_push(record)
	return _StepResult.EXECUTED


func _advance(delta_ms: int, owner: Object, token: int) -> int:
	if _closed or _advancing or not _can_add(_now_ms, delta_ms):
		push_error("SimulationClock: invalid or reentrant advance")
		return 0
	if not _authorized(owner, token):
		push_error("SimulationClock: advance without current driver authority")
		return 0
	var initial: int = _now_ms
	var target: int = initial + delta_ms
	_advancing = true
	_interrupted = false
	while not _closed and not _interrupted and not is_paused() and _authorized(owner, token) and not _heap.is_empty() and _heap[0].due_ms <= target:
		if _execute_next() == _StepResult.SAME_TIME_LIMIT:
			break
	if not _closed and not _interrupted and not is_paused() and _authorized(owner, token):
		_move_to(target)
	var advanced: int = _now_ms - initial
	_finish_advance()
	return advanced


# Both public modes and the authorized real-time path use exactly this tail.
# No task, predicate or time write follows notification; only release the busy gate.
func _finish_advance() -> void:
	_completing = true
	_advance_completed.emit()
	if _closed:
		_disconnect_completion_listeners()
	_completing = false
	_advancing = false


func _disconnect_completion_listeners() -> void:
	# The controlled entry registers only ordinary, non-reference-counted connections.
	for connection: Dictionary in _advance_completed.get_connections():
		var callback: Callable = connection["callable"]
		if _advance_completed.is_connected(callback):
			_advance_completed.disconnect(callback)


func _current_driver() -> Object:
	return _driver_ref.get_ref() as Object if _driver_ref != null else null


func _authorized(owner: Object, token: int) -> bool:
	if token == 0:
		return owner == null and _current_driver() == null
	return _driver_matches(owner, token)


func _driver_matches(owner: Object, token: int) -> bool:
	return not _closed and owner != null and token > 0 and token == _binding_token and _current_driver() == owner


func _bind_driver(owner: Object) -> int:
	if _closed or _advancing or owner == null or _current_driver() != null or _last_binding_token == _MAX_INT:
		push_error("SimulationClock: cannot acquire driver authority")
		return 0
	_last_binding_token += 1
	_binding_token = _last_binding_token
	_driver_ref = weakref(owner)
	return _binding_token


func _unbind_driver(owner: Object, token: int) -> void:
	if _driver_matches(owner, token):
		_driver_ref = null
		_binding_token = 0


func _close() -> void:
	if _closed:
		return
	_closed = true
	_interrupted = true
	_driver_ref = null
	_binding_token = 0
	_cancel_scope(_root_scope)
	_pause_reasons.clear()
	# In-flight close retains only the final handoff until the active stack exits.
	if not _advancing:
		_disconnect_completion_listeners()


func _less(a: TaskRecord, b: TaskRecord) -> bool:
	if a.due_ms != b.due_ms:
		return a.due_ms < b.due_ms
	if a.order != b.order:
		return a.order < b.order
	return a.enqueue_seq < b.enqueue_seq


func _heap_swap(a: int, b: int) -> void:
	var temp := _heap[a]
	_heap[a] = _heap[b]
	_heap[b] = temp
	_heap[a].heap_index = a
	_heap[b].heap_index = b


func _sift_up(index: int) -> void:
	while index > 0:
		var parent: int = (index - 1) >> 1
		if not _less(_heap[index], _heap[parent]):
			break
		_heap_swap(index, parent)
		index = parent


func _sift_down(index: int) -> void:
	while true:
		var child: int = index * 2 + 1
		if child >= _heap.size():
			return
		var right: int = child + 1
		if right < _heap.size() and _less(_heap[right], _heap[child]):
			child = right
		if not _less(_heap[child], _heap[index]):
			return
		_heap_swap(index, child)
		index = child


func _heap_push(record: TaskRecord) -> void:
	record.heap_index = _heap.size()
	_heap.append(record)
	record.scope._queued_count += 1
	_sift_up(record.heap_index)


func _heap_remove(index: int) -> void:
	var removed := _heap[index]
	var last := _heap.pop_back() as TaskRecord
	removed.heap_index = -1
	removed.scope._queued_count -= 1
	if index == _heap.size():
		return
	_heap[index] = last
	last.heap_index = index
	if index > 0 and _less(last, _heap[(index - 1) >> 1]):
		_sift_up(index)
	else:
		_sift_down(index)
