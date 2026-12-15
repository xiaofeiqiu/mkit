extends RefCounted

const Integer = preload("motion_integer.gd").Integer
const Radius = preload("target_geometry.gd").Radius

# Binary32 normal range limits, 2^-126 and 2^127, plus the absolute rounding
# slack 2^-50 used by [method certified_single].
const _MIN_NORMAL_SINGLE := 1.1754943508222875e-38
const _MAX_BINADE_SINGLE := 1.7014118346046923e+38
const _ROUNDING_SLACK := 8.881784197001252e-16


## Return the binary32 nearest-even rounding of a real known only to lie within
## [estimate - error, estimate + error], or NAN when that interval is not strictly
## inside one rounding cell of a normal binary32. A finite result is exact.
static func certified_single(estimate: float, error: float) -> float:
	var magnitude := absf(estimate)
	if not is_finite(magnitude) or not is_finite(error) or error < 0.0:
		return NAN
	# Absorb the rounding of the two subtractions below.
	var slack := error + magnitude * _ROUNDING_SLACK
	if magnitude - slack <= _MIN_NORMAL_SINGLE or magnitude + slack >= _MAX_BINADE_SINGLE:
		return NAN
	var bits := PackedFloat32Array([magnitude]).to_byte_array().decode_u32(0)
	var cells := PackedInt32Array([bits - 1, bits, bits + 1]).to_byte_array()
	var below := cells.decode_float(0)
	var nearest := cells.decode_float(4)
	var above := cells.decode_float(8)
	# Sums of adjacent binary32 values are exact in binary64.
	if magnitude - slack <= (below + nearest) * 0.5 or magnitude + slack >= (nearest + above) * 0.5:
		return NAN
	return nearest if estimate > 0.0 else -nearest

# Signed rational coefficients. Strip shared binary factors after each operation.
class Q:
	var n: Integer
	var d: Integer

	func _init(num: Integer, den := Integer.unit()) -> void:
		if den.signum < 0:
			num = num.negated()
			den = den.negated()
		var shift := mini(num.trailing_zeros(), den.trailing_zeros())
		n = num.shifted_right(shift)
		d = den.shifted_right(shift) if n.signum else Integer.unit()

	static func whole(i: int) -> Q:
		var v := Integer.from_unsigned(absi(i))
		return Q.new(v.negated() if i < 0 else v)

	static func scalar(value: float) -> Q:
		var parts := Radius.new(absf(value))
		var num := parts.significand.shifted_left(maxi(parts.exponent, 0))
		return Q.new(num.negated() if value < 0 else num, Integer.unit().shifted_left(maxi(-parts.exponent, 0)))

	static func magnitude(bytes: PackedByteArray) -> Integer:
		var result := Integer.new()
		for octet in bytes:
			result = result.shifted_left(8).plus(Integer.from_unsigned(octet))
		return result

	func add(o: Q) -> Q:
		return Q.new(n.times(o.d).plus(o.n.times(d)), d.times(o.d))

	func sub(o: Q) -> Q:
		return Q.new(n.times(o.d).plus(o.n.negated().times(d)), d.times(o.d))

	func mul(o: Q) -> Q:
		return Q.new(n.times(o.n), d.times(o.d))

	func div(o: Q) -> Q:
		return Q.new(n.times(o.d), d.times(o.n))


# (p + k sqrt(rad)) / q. The sign of a two-radical difference needs at
# most two squarings; equality terminates even for different polynomials.
class Root:
	var p: Integer
	var q: Integer
	var k := Integer.new()
	var rad := Integer.new()

	static func rational(value: Q) -> Root:
		var r := Root.new()
		r.p = value.n
		r.q = value.d
		return r

	static func quadratic(a: Q, b: Q, c: Q, upper: bool) -> Root:
		var aa := a.n.times(b.d).times(c.d)
		var bb := b.n.times(a.d).times(c.d)
		var cc := c.n.times(a.d).times(b.d)
		var disc := bb.times(bb).plus(aa.times(cc).shifted_left(2).negated())
		if disc.signum < 0:
			return null
		var r := Root.new()
		r.p = bb.negated()
		r.q = aa.shifted_left(1)
		r.rad = disc
		r.k = Integer.unit() if upper else Integer.unit().negated()
		return r

	static func _radical_sign(a: Integer, b: Integer, d: Integer) -> int:
		if d.signum == 0 or b.signum == 0:
			return a.signum
		if a.signum == 0 or a.signum == b.signum:
			return b.signum
		return a.signum * a.times(a).compare(b.times(b).times(d))

	func compare(o: Root) -> int:
		var a := p.times(o.q).plus(o.p.times(q).negated())
		var b := k.times(o.q)
		var c := o.k.times(q).negated()
		var left := _radical_sign(a, b, rad)
		if c.signum == 0 or o.rad.signum == 0:
			return left
		if left == 0 or left == c.signum:
			return c.signum
		var constant := a.times(a).plus(b.times(b).times(rad)).plus(c.times(c).times(o.rad).negated())
		return left * _radical_sign(constant, a.times(b).shifted_left(1), rad)

	func affine(offset: Q, slope: Q) -> Root:
		var r := Root.new()
		r.p = offset.n.times(q).times(slope.d).plus(p.times(slope.n).times(offset.d))
		r.q = q.times(slope.d).times(offset.d)
		r.k = k.times(slope.n).times(offset.d)
		r.rad = rad
		return r

	func squared() -> Root:
		var r := Root.new()
		r.p = p.times(p).plus(k.times(k).times(rad))
		r.k = p.times(k).shifted_left(1)
		r.q = q.times(q)
		r.rad = rad
		return r

	func _compare_rational(value: Q) -> int:
		return _radical_sign(p.times(value.d).plus(value.n.times(q).negated()), k.times(value.d), rad)

	# Compare range - sqrt(self) with sample without rounding the travelled distance.
	func _compare_remaining(sample: Q, limit: Q) -> int:
		var gap := limit.sub(sample)
		if gap.n.signum < 0:
			return -1
		return -_compare_rational(gap.mul(gap))

	func remaining(limit: Q, guess := NAN) -> float:
		if not is_finite(guess):
			guess = _ratio(limit.n, limit.d) - sqrt(maxf(estimate(), 0.0))
		return _rounded_positive(_compare_remaining.bind(limit), false, guess)

	func project(single_precision := false) -> float:
		var sign_value := _radical_sign(p, k, rad)
		if sign_value == 0:
			return 0.0
		if sign_value < 0:
			return -affine(Q.whole(0), Q.whole(-1)).project(single_precision)
		return _rounded_positive(_compare_rational, single_precision, estimate())

	# Binary64 estimate. It only seeds the exact rounding and need not be accurate.
	func estimate() -> float:
		var value := _ratio(p, q)
		if k.signum != 0 and rad.signum > 0:
			var root := _parts(rad)
			var half: int = root[1] >> 1
			value += _ratio(k, q) * sqrt(root[0]) * pow(2.0, half)
		return value

	# Up to the four leading base-2^24 limbs as significand * 2^exponent.
	static func _parts(value: Integer) -> Array:
		var digits := value.digits
		var first := maxi(digits.size() - 4, 0)
		var significand := 0.0
		for i in range(digits.size() - 1, first - 1, -1):
			significand = significand * 16777216.0 + digits[i]
		return [significand * value.signum, 24 * first]

	static func _ratio(num: Integer, den: Integer) -> float:
		if num.signum == 0:
			return 0.0
		var top := _parts(num)
		var bottom := _parts(den)
		return top[0] / bottom[0] * pow(2.0, top[1] - bottom[1])

	# Exact midpoint between the positive encodings bits and bits + 1. The next
	# encoding always adds one unit of the lower one, across binades and from
	# subnormal to normal values.
	static func _midpoint(bits: int, single_precision: bool) -> Q:
		var width := 23 if single_precision else 52
		var biased := bits >> width
		var significand := bits & ((1 << width) - 1)
		if biased != 0:
			significand |= 1 << width
		var exponent := maxi(biased, 1) - (151 if single_precision else 1076)
		var odd := Integer.from_unsigned(2 * significand + 1)
		return Q.new(odd.shifted_left(maxi(exponent, 0)), Integer.unit().shifted_left(maxi(-exponent, 0)))

	# Adjacent ordered IEEE encodings enclose the result. Compare their exact
	# midpoint for the final ties-to-even decision, including underflow to zero.
	# A positive guess is accepted only when the result lies strictly between the
	# exact midpoints around its rounding, where nearest-even has a single answer.
	static func _rounded_positive(compare_sample: Callable, single_precision := false, guess := NAN) -> float:
		var lo := 0
		var hi := 0x7f7fffff if single_precision else 0x7fefffffffffffff
		var bits := PackedByteArray()
		bits.resize(8)
		if is_finite(guess) and guess > 0.0:
			var nearest := 0
			if single_precision:
				bits.encode_float(0, guess)
				nearest = bits.decode_u32(0)
			else:
				bits.encode_double(0, guess)
				nearest = bits.decode_s64(0)
			# Cancellation can move a usable estimate a few ULPs away from the
			# answer. Certify neighbouring cells before searching the entire range.
			for attempt in 4:
				if nearest <= 0 or nearest >= hi:
					break
				var lower: int = compare_sample.call(_midpoint(nearest - 1, single_precision))
				if lower < 0:
					nearest -= 1
					continue
				if lower == 0:
					nearest -= nearest & 1
				else:
					var upper: int = compare_sample.call(_midpoint(nearest, single_precision))
					if upper > 0:
						nearest += 1
						continue
					if upper == 0:
						nearest += nearest & 1
				bits.encode_s64(0, nearest)
				return bits.decode_float(0) if single_precision else bits.decode_double(0)
		while hi - lo > 1:
			var mid := lo + ((hi - lo) >> 1)
			bits.encode_s64(0, mid)
			var sample := bits.decode_float(0) if single_precision else bits.decode_double(0)
			var order: int = compare_sample.call(Q.scalar(sample))
			if order == 0:
				return sample
			if order < 0:
				hi = mid
			else:
				lo = mid
		bits.encode_s64(0, lo)
		var low := bits.decode_float(0) if single_precision else bits.decode_double(0)
		bits.encode_s64(0, hi)
		var high := bits.decode_float(0) if single_precision else bits.decode_double(0)
		var midpoint := Q.scalar(low).add(Q.scalar(high)).mul(Q.scalar(0.5))
		var side: int = compare_sample.call(midpoint)
		return low if side < 0 or (side == 0 and lo % 2 == 0) else high


# A split binary64 speed per millisecond, corrected to within h * 2^-90 of
# sqrt(speed2). The original range and h must be in [2^-64, 2^64] so that
# scalar error bounds for the segment end stay clear of overflow and underflow.
class CertifiedSpeed:
	var high: float
	var low: float
	var correction: float

	static func try_create(speed2: Q, h: float, distance: float) -> CertifiedSpeed:
		const MINIMUM := 2.0 ** -64
		const MAXIMUM := 2.0 ** 64
		if (not is_finite(h) or h < MINIMUM or h > MAXIMUM
				or not is_finite(distance) or distance < MINIMUM or distance > MAXIMUM):
			return null
		var exact := Q.scalar(h)
		var c := Root.rational(speed2.sub(exact.mul(exact))).estimate() / (2.0 * h)
		if not is_finite(c) or absf(c) > h * (2.0 ** -48):
			return null
		if absf(c) < h * (2.0 ** -96):
			c = 0.0
		if not _encloses_speed(speed2, h, c):
			return null
		# Clearing 27 fraction bits leaves at most 26 significant bits above
		# the split, and at most 27 below. Subtraction is exact.
		var bits := PackedFloat64Array([h]).to_byte_array()
		bits.encode_s64(0, bits.decode_s64(0) & ~((1 << 27) - 1))
		var speed := CertifiedSpeed.new()
		speed.high = bits.decode_double(0)
		speed.low = h - speed.high
		speed.correction = c
		return speed

	# The estimate is only a proposal. Verify both inequalities exactly,
	# converting each term separately before summing the rational numbers.
	static func _encloses_speed(speed2: Q, h: float, c: float) -> bool:
		var center := Q.scalar(h).add(Q.scalar(c))
		var error := Q.scalar(h * (2.0 ** -90))
		var lower := center.sub(error)
		var upper := center.add(error)
		return (lower.n.signum > 0 and lower.mul(lower).sub(speed2).n.signum <= 0
			and upper.mul(upper).sub(speed2).n.signum >= 0)
