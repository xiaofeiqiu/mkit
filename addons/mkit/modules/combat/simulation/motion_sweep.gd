extends RefCounted

const Integer = preload("motion_integer.gd").Integer

class Ratio:
	var n: Integer
	var d: Integer

	func _init(numerator: Integer, denominator: Integer) -> void:
		if denominator.signum < 0:
			n = numerator.negated()
			d = denominator.negated()
		else:
			n = numerator
			d = denominator

	func compare(other: Ratio) -> int:
		return n.times(other.d).compare(other.n.times(d))

	func receipt() -> Dictionary:
		if n.signum == 0:
			return {"numerator": PackedByteArray([0]), "denominator": PackedByteArray([1])}
		# d is either one or an original binary32 displacement. Its odd
		# factor therefore fits in one limb, even if d itself has 277 bits.
		var twos := d.trailing_zeros()
		var shift := mini(n.trailing_zeros(), twos)
		var numerator := n.shifted_right(shift)
		var odd := d.shifted_right(twos).digits[0]
		var gcd := odd
		var remainder := numerator.divide_small(odd, PackedInt32Array())
		while remainder:
			var next := gcd % remainder
			gcd = remainder
			remainder = next
		return {"numerator": numerator.bytes_divided_by(gcd),
			"denominator": d.shifted_right(shift).bytes_divided_by(gcd)}

class Contact:
	var time := Ratio.new(Integer.unit(), Integer.unit())
	var blocked := false
	var first_id := "" # Map faces precede all nonempty obstacle IDs.
	# Axes of entering faces at the earliest time (including simultaneous
	# walls). Only these axes may need directional rounding.
	var normals := 0

	func consider(candidate: Ratio, axes: int, source_id: String) -> void:
		var order := candidate.compare(time)
		if order <= 0 and candidate.n.signum >= 0:
			if order < 0:
				normals = 0
			if order < 0 or not blocked or source_id < first_id:
				time = candidate
				first_id = source_id
			normals |= axes
			blocked = true


static func _components(v: Vector2) -> Array[Integer]:
	return [Integer.from_component(v.x), Integer.from_component(v.y)]


# All faces are expressed relative to the original center. Never form a
# Rect2.end or subtract two positions at Vector2 precision.
static func _faces(rect: Rect2, center: Array[Integer], half: Array[Integer], inward: bool) -> Array:
	var lo := _components(rect.position)
	var size := _components(rect.size)
	var hi: Array[Integer] = []
	for axis in 2:
		var origin := lo[axis].plus(center[axis].negated())
		var inset := half[axis] if inward else half[axis].negated()
		lo[axis] = origin.plus(inset)
		hi.append(origin.plus(size[axis]).plus(inset.negated()))
	return [lo, hi]


static func _obstacle(contact: Contact, faces: Array, delta: Array[Integer], obstacle_id: String) -> void:
	var enter: Ratio
	var exit_time: Ratio
	var axes := 0
	for axis in 2:
		var low: Integer = faces[0][axis]
		var high: Integer = faces[1][axis]
		if delta[axis].signum == 0:
			if low.signum >= 0 or high.signum <= 0:
				return
			continue
		var near := Ratio.new(low, delta[axis])
		var far := Ratio.new(high, delta[axis])
		if delta[axis].signum < 0:
			var swap := far
			far = near
			near = swap
		var order := near.compare(enter) if enter != null else 1
		if order > 0:
			enter = near
			axes = 1 << axis
		elif order == 0:
			axes |= 1 << axis
		if exit_time == null or far.compare(exit_time) < 0:
			exit_time = far
	# Start is feasible, so entering strictly before zero cannot block.
	if enter != null and exit_time.compare(enter) > 0:
		contact.consider(enter, axes, obstacle_id)


static func _sweep(map: Array, solids: Dictionary[String, Array], delta: Array[Integer]) -> Contact:
	var contact := Contact.new()
	for axis in 2:
		var direction := delta[axis].signum
		if direction != 0:
			var face: Integer = map[1 if direction > 0 else 0][axis]
			contact.consider(Ratio.new(face, delta[axis]), 1 << axis, "")
	for id: String in solids:
		_obstacle(contact, solids[id], delta, id)
	return contact


static func _approximate(integer: Integer) -> float:
	var magnitude := 0.0
	for i in range(integer.digits.size() - 1, -1, -1):
		magnitude = magnitude * Integer.BASE + integer.digits[i]
	return integer.signum * magnitude


static func _from_bits(bits: int) -> float:
	var bytes := PackedByteArray()
	bytes.resize(4)
	bytes.encode_u32(0, bits)
	return bytes.decode_float(0)


static func _adjacent(bits: int, value: float, direction: int) -> float:
	if value == 0:
		return _from_bits(1 if direction > 0 else 0x80000001)
	return _from_bits(bits + (direction if value > 0 else -direction))


# The exact numerator is assembled before conversion, so cancellation cannot
# corrupt the initial binary64 estimate. It is within one binary32 neighbour.
# Classify against their exact midpoint, including subnormals and ties.
static func _coordinate(start: Integer, delta: Integer, contact: Contact, axis: int) -> float:
	var denominator := contact.time.d
	var numerator := start.times(denominator).plus(delta.times(contact.time.n))
	var estimate := _approximate(numerator) / _approximate(denominator) * pow(2.0, -149)
	var bytes := PackedFloat32Array([estimate]).to_byte_array()
	var rounded := bytes.decode_float(0)
	var rounded_scaled := Integer.from_component(rounded).times(denominator)
	var order := numerator.compare(rounded_scaled)
	if order == 0:
		return rounded
	var bits := bytes.decode_u32(0)
	var adjacent := _adjacent(bits, rounded, order)
	if not is_finite(adjacent):
		return rounded
	if contact.normals & (1 << axis):
		return adjacent if order == -delta.signum else rounded
	var midpoint := rounded_scaled.plus(Integer.from_component(adjacent).times(denominator))
	var side := numerator.plus(numerator).compare(midpoint)
	if side == order or (side == 0 and (bits & 1) != 0):
		return adjacent
	return rounded


static func resolve(bounds: Rect2, obstacles: Array, start: Vector2, movement: Vector2, extent: Vector2) -> Dictionary:
	if not movement.is_finite() or not is_finite(movement.length()) or not (start + movement).is_finite():
		return {}
	var origin := _components(start)
	var delta := _components(movement)
	var half := _components(extent)
	var map := _faces(bounds, origin, half, true)
	var solids: Dictionary[String, Array] = {}
	for obstacle: Dictionary in obstacles:
		solids[obstacle.id] = _faces(obstacle.rect, origin, half, false)
	var contact := _sweep(map, solids, delta)
	var stored := Vector2.ZERO
	var actual: Array[Integer] = []
	for axis in 2:
		stored[axis] = _coordinate(origin[axis], delta[axis], contact, axis)
		var offset := Integer.from_component(stored[axis]).plus(origin[axis].negated())
		# Even an unblocked endpoint just inside the map can round outside.
		# The exact endpoint is inside, so at most one neighbour is needed.
		var inward := 0
		if offset.compare(map[0][axis]) < 0:
			inward = 1
		elif offset.compare(map[1][axis]) > 0:
			inward = -1
		if inward != 0:
			var bits := PackedFloat32Array([stored[axis]]).to_byte_array().decode_u32(0)
			stored[axis] = _adjacent(bits, stored[axis], inward)
			offset = Integer.from_component(stored[axis]).plus(origin[axis].negated())
		actual.append(offset)
	var check := _sweep(map, solids, actual)
	if check.blocked and check.time.n.compare(check.time.d) < 0:
		return {}
	return {"position": stored, "blocked": contact.blocked, "fraction": contact.time.receipt()}
