extends RefCounted

# Finite binary32 components are integers in units of 2^-149. Even the widest
# face difference needs fewer than 280 bits. Base 2^24 keeps limb products and
# division by a binary32 significand within GDScript's signed 64-bit range.
class Integer:
	const BASE := 1 << 24
	var signum: int
	var digits: PackedInt32Array

	func _init(sign_value: int = 0, magnitude := PackedInt32Array()) -> void:
		while not magnitude.is_empty() and magnitude[-1] == 0:
			magnitude.resize(magnitude.size() - 1)
		digits = magnitude
		signum = 0 if digits.is_empty() else sign_value

	static func unit() -> Integer:
		return Integer.new(1, PackedInt32Array([1]))

	static func from_unsigned(value: int) -> Integer:
		var limbs := PackedInt32Array()
		while value > 0:
			limbs.append(value & (BASE - 1))
			value >>= 24
		return Integer.new(1, limbs)

	static func from_component(value: float) -> Integer:
		var bits := PackedFloat32Array([value]).to_byte_array().decode_u32(0)
		var exponent := (bits >> 23) & 255
		var significand := bits & 0x7fffff
		if exponent > 0:
			significand |= 1 << 23
		var shift := maxi(0, exponent - 1)
		var limbs := PackedInt32Array()
		@warning_ignore("integer_division")
		limbs.resize(shift / 24)
		var shifted := significand << (shift % 24)
		limbs.append(shifted % BASE)
		limbs.append(shifted >> 24)
		return Integer.new(-1 if value < 0 else 1, limbs)

	func negated() -> Integer:
		return Integer.new(-signum, digits)

	func compare(other: Integer) -> int:
		if signum != other.signum:
			return signi(signum - other.signum)
		if digits.size() != other.digits.size():
			return signum * signi(digits.size() - other.digits.size())
		for i in range(digits.size() - 1, -1, -1):
			if digits[i] != other.digits[i]:
				return signum * signi(digits[i] - other.digits[i])
		return 0

	func plus(other: Integer) -> Integer:
		# Accumulate signed digits in the sign of the result. Arithmetic right
		# shift propagates either a carry or a borrow into the next limb.
		var result_sign := signum
		if signum != other.signum:
			result_sign = compare(other.negated())
			if result_sign == 0:
				return Integer.new()
		var result := PackedInt32Array()
		var carry := 0
		for i in maxi(digits.size(), other.digits.size()):
			if i < digits.size():
				carry += digits[i] * signum * result_sign
			if i < other.digits.size():
				carry += other.digits[i] * other.signum * result_sign
			result.append(carry & (BASE - 1))
			carry >>= 24
		result.append(carry)
		return Integer.new(result_sign, result)

	func times(other: Integer) -> Integer:
		var result := PackedInt32Array()
		result.resize(digits.size() + other.digits.size())
		for i in digits.size():
			var carry := 0
			for j in other.digits.size():
				carry += digits[i] * other.digits[j] + result[i + j]
				result[i + j] = carry & (BASE - 1)
				carry >>= 24
			if not other.digits.is_empty():
				result[i + other.digits.size()] = carry
		return Integer.new(signum * other.signum, result)

	# Callers use this on nonzero values to remove their common binary scale.
	func trailing_zeros() -> int:
		var count := 0
		for limb in digits:
			if limb != 0:
				while (limb & 1) == 0:
					count += 1
					limb >>= 1
				break
			count += 24
		return count

	func shifted_left(bits: int) -> Integer:
		if signum == 0 or bits == 0:
			return self
		var result := PackedInt32Array()
		@warning_ignore("integer_division")
		result.resize(bits / 24)
		var shift := bits % 24
		var carry := 0
		for limb in digits:
			var shifted: int = (limb << shift) | carry
			result.append(shifted & (BASE - 1))
			carry = shifted >> 24
		result.append(carry)
		return Integer.new(signum, result)

	func shifted_right(bits: int) -> Integer:
		var result := PackedInt32Array()
		@warning_ignore("integer_division")
		var first := bits / 24
		var carry := 0
		var shift := bits % 24
		result.resize(digits.size() - first)
		for i in range(digits.size() - 1, first - 1, -1):
			result[i - first] = carry | (digits[i] >> shift)
			carry = (digits[i] << (24 - shift)) & (BASE - 1)
		return Integer.new(signum, result)

	func divide_small(divisor: int, quotient: PackedInt32Array) -> int:
		var remainder := 0
		quotient.resize(digits.size())
		for i in range(digits.size() - 1, -1, -1):
			var combined := (remainder << 24) + digits[i]
			@warning_ignore("integer_division")
			quotient[i] = combined / divisor
			remainder = combined % divisor
		return remainder

	func bytes_divided_by(divisor: int) -> PackedByteArray:
		var quotient := PackedInt32Array()
		divide_small(divisor, quotient)
		var bytes := PackedByteArray()
		for i in range(quotient.size() - 1, -1, -1):
			for shift in [16, 8, 0]:
				var octet := (quotient[i] >> int(shift)) & 255
				if octet != 0 or not bytes.is_empty():
					bytes.append(octet)
		if bytes.is_empty():
			bytes.append(0)
		return bytes
