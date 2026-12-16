extends RefCounted

const Integer = preload("motion_integer.gd").Integer

# Positions in Vector2 are binary32 on the locked engine. Differences and
# squared distances computed in binary64 cannot underflow or overflow here.
static func distance_estimate(origin: Vector2, to: Vector2) -> float:
	var x := float(to.x) - origin.x
	var y := float(to.y) - origin.y
	return x * x + y * y


# Accept a separation only beyond the rounding error of the two component
# subtractions, squares and sum, or the radius addition and square. The
# absolute term also sends near-underflow radius squares to the exact path.
static func certified_squared_order(left: float, right: float) -> int:
	if not is_finite(left) or not is_finite(right):
		return 0
	var difference := left - right
	var error := maxf(left, right) * 3.552713678800501e-15 + 1.0e-300
	if absf(difference) <= error:
		return 0
	return -1 if difference < 0.0 else 1


static func point_in_range(center: Vector2, point: Vector2, radius: float) -> bool:
	var order := certified_squared_order(distance_estimate(center, point), radius * radius)
	if order != 0:
		return order < 0
	var offset := Components.difference(point, Integer.from_component(center.x).negated(),
		Integer.from_component(center.y).negated())
	return Radius.new(radius).contains(offset.distance_squared(), 0.0)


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
	var magnitude: float
	var significand: Integer
	var exponent: int

	func _init(value: float) -> void:
		magnitude = value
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


# Work in a common integer length unit for offset, extents and hurt radius.
# The direction's scale cancels, so its two components use their own unit.
class Rectangle:
	var facing: Components
	var half: Components

	func _init(direction: Vector2, extents: Vector2) -> void:
		facing = Components.new(Integer.from_component(direction.x), Integer.from_component(direction.y))
		half = Components.new(Integer.from_component(extents.x), Integer.from_component(extents.y))

	func contains(offset: Components, hurt_radius: float) -> bool:
		var radius := Radius.new(hurt_radius)
		var unit := mini(mini(offset.shift, half.shift) - 149, radius.exponent)
		var offset_shift := offset.shift - 149 - unit
		var extent_shift := half.shift - 149 - unit
		var dot := offset.x.times(facing.x).plus(offset.y.times(facing.y))
		var cross := offset.x.times(facing.y).plus(offset.y.times(facing.x).negated())
		var projections := [dot.shifted_left(offset_shift), cross.shifted_left(offset_shift)]
		var extents := [half.x.shifted_left(extent_shift), half.y.shifted_left(extent_shift)]
		var r := radius.significand.shifted_left(radius.exponent - unit)
		var length_squared := facing.squared
		# Expand sum(max(|projection| - extent * sqrt(L), 0)^2) <= r^2 * L.
		# Keep the rational and radical coefficients separate until comparison.
		var rational := r.times(r).times(length_squared).negated()
		var radical := Integer.new()
		for axis in 2:
			var z: Integer = projections[axis]
			var h: Integer = extents[axis]
			var z2 := z.times(z)
			var h2l := h.times(h).times(length_squared)
			if z2.compare(h2l) > 0:
				rational = rational.plus(z2).plus(h2l)
				if z.signum < 0:
					z = z.negated()
				radical = radical.plus(z.times(h).shifted_left(1))
		return rational.signum <= 0 or rational.times(rational).compare(radical.times(radical).times(length_squared)) <= 0
