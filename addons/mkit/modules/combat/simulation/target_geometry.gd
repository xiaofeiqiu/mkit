extends RefCounted

const Integer = preload("motion_integer.gd").Integer

# Both coordinates start in units of 2^-149. Factor out common trailing bits
# before multiplying. The cone comparison is invariant under that scaling.
class Components:
	var x: Integer
	var y: Integer
	var shift: int
	var squared: Integer

	func _init(unscaled_x: Integer, unscaled_y: Integer) -> void:
		x = unscaled_x
		y = unscaled_y
		if x.signum != 0 or y.signum != 0:
			shift = (y.trailing_zeros() if x.signum == 0 else x.trailing_zeros())
			if y.signum != 0:
				shift = mini(shift, y.trailing_zeros())
			if x.signum != 0:
				x = x.shifted_right(shift)
			if y.signum != 0:
				y = y.shifted_right(shift)
		squared = x.times(x).plus(y.times(y))

	static func difference(to: Vector2, negative_x: Integer, negative_y: Integer) -> Components:
		return Components.new(Integer.from_component(to.x).plus(negative_x),
			Integer.from_component(to.y).plus(negative_y))

	func distance_squared() -> Integer:
		return squared.shifted_left(2 * shift)


class Radius:
	var significand: Integer
	var exponent: int

	func _init(value: float) -> void:
		var bits := PackedFloat64Array([value]).to_byte_array().decode_u64(0)
		var biased := (bits >> 52) & 2047
		var fraction := bits & ((1 << 52) - 1)
		if biased != 0:
			fraction |= 1 << 52
		significand = Integer.from_unsigned(fraction)
		exponent = maxi(1, biased) - 1075
		if significand.signum != 0:
			var shift := significand.trailing_zeros()
			significand = significand.shifted_right(shift)
			exponent += shift

	func contains(distance_squared: Integer, hurt_radius: float) -> bool:
		var total := significand
		var unit := exponent
		if hurt_radius != 0.0:
			var hurt := Radius.new(hurt_radius)
			if total.signum == 0:
				total = hurt.significand
				unit = hurt.exponent
			else:
				unit = mini(exponent, hurt.exponent)
				total = total.shifted_left(exponent - unit).plus(
					hurt.significand.shifted_left(hurt.exponent - unit))
		var limit := total.times(total)
		# Distance uses 2^-298. Align the two squared quantities without rounding.
		var shift := 2 * unit + 298
		if shift >= 0:
			return distance_squared.compare(limit.shifted_left(shift)) <= 0
		return distance_squared.shifted_left(-shift).compare(limit) <= 0


class Cone:
	var facing: Components
	var numerator: int
	var denominator: Integer
	var scaled_facing_squared: Integer

	func _init(direction: Vector2, p: int, q: int) -> void:
		facing = Components.new(Integer.from_component(direction.x), Integer.from_component(direction.y))
		numerator = p
		denominator = Integer.from_unsigned(q)
		scaled_facing_squared = Integer.from_unsigned(absi(p)).times(facing.squared)

	func contains(offset: Components) -> bool:
		if offset.squared.signum == 0:
			return true
		var dot := facing.x.times(offset.x).plus(facing.y.times(offset.y))
		if numerator <= 0 and dot.signum >= 0:
			return true
		if numerator >= 0 and dot.signum <= 0:
			return false
		var projection := denominator.times(dot.times(dot))
		var threshold := scaled_facing_squared.times(offset.squared)
		var comparison := projection.compare(threshold)
		return comparison >= 0 if numerator > 0 else comparison <= 0
