extends RefCounted

const Q = preload("projectile_number.gd").Q
const Root = preload("projectile_number.gd").Root

# Each axis is intercept + slope * u, in whole-step coordinates.
class Axis:
	var intercept: Q
	var slope: Q

	func _init(base: Q, rate: Q) -> void:
		intercept = base
		slope = rate

	func crossing(face: Q) -> Root:
		return Root.rational(face.sub(intercept).div(slope))

class Path:
	var x: Axis
	var y: Axis

	func _init(horizontal: Axis, vertical: Axis) -> void:
		x = horizontal
		y = vertical

	func position(u: Root) -> Vector2:
		return Vector2(u.affine(x.intercept, x.slope).project(true), u.affine(y.intercept, y.slope).project(true))

# Conservative binary64 enclosure of one segment, used only to skip exact work
# that provably cannot offer an event. Every rejection must hold for the exact
# point origin + velocity * ms / 1000 at each ms in [elapsed, elapsed + period].
# A skipped test never changes a fact. Doubt, overflow and underflow keep the
# exact test.
class Sweep:
	# 2^-40 absorbs every rounding below by a factor of at least 2^8. 2^-1000
	# covers subnormal results, which have absolute rather than relative error.
	const RELATIVE := 9.094947017729282e-13
	const ABSOLUTE := 9.332636185032189e-302
	const LIMIT := 1e250

	var valid := false
	var low := PackedFloat64Array([0.0, 0.0])
	var high := PackedFloat64Array([0.0, 0.0])
	var slack := 0.0
	var travel := INF

	func _init(origin: Vector2, vx: float, vy: float, elapsed: int, period: int) -> void:
		var finish := elapsed + period
		var magnitude := 0.0
		for axis in 2:
			var velocity := vx if axis == 0 else vy
			# Each endpoint is within 3 * 2^-53 * (|origin| + |offset|) of exact.
			var first := velocity * elapsed / 1000.0
			var last := velocity * finish / 1000.0
			var start := origin[axis] + first
			var end := origin[axis] + last
			low[axis] = minf(start, end)
			high[axis] = maxf(start, end)
			magnitude = maxf(magnitude, absf(origin[axis]) + maxf(absf(first), absf(last)))
		var speed2 := vx * vx + vy * vy
		valid = is_finite(magnitude) and magnitude < LIMIT and finish < (1 << 52)
		slack = magnitude * RELATIVE + ABSOLUTE
		# The travelled length is within 5 * 2^-53 relative error unless the
		# squared speed leaves the normal range.
		if valid and speed2 > 1e-250 and speed2 < LIMIT:
			travel = sqrt(speed2) * finish / 1000.0

	func _tolerance(a: float, b: float, pad: float) -> float:
		return slack + (absf(a) + absf(b) + pad) * RELATIVE + ABSOLUTE

	## Exact travel at the segment end is certainly below distance.
	func short_of(distance: float) -> bool:
		return valid and is_finite(travel) and travel * (1.0 + RELATIVE) < distance

	## Both endpoints, hence the whole segment, are strictly inside rect.
	func inside(rect: Rect2) -> bool:
		if not valid:
			return false
		for axis in 2:
			var lo: float = rect.position[axis]
			var hi: float = lo + rect.size[axis]
			var tolerance := _tolerance(lo, hi, 0.0)
			if low[axis] <= lo + tolerance or high[axis] >= hi - tolerance:
				return false
		return true

	## The segment may touch the closed rect. Its far faces are summed in binary64.
	func reaches_rect(rect: Rect2) -> bool:
		return _reaches(rect.position.x, rect.position.y, rect.position.x + rect.size.x,
			rect.position.y + rect.size.y, 0.0)

	## The segment may come within pad of the closed box spanned by two points.
	func reaches_span(a: Vector2, b: Vector2, pad: float) -> bool:
		return _reaches(minf(a.x, b.x), minf(a.y, b.y), maxf(a.x, b.x), maxf(a.y, b.y), pad)

	func _reaches(lo_x: float, lo_y: float, hi_x: float, hi_y: float, pad: float) -> bool:
		if not valid or not is_finite(pad) or absf(pad) >= LIMIT:
			return true
		var tolerance := _tolerance(lo_x, hi_x, pad)
		if low[0] > hi_x + pad + tolerance or high[0] < lo_x - pad - tolerance:
			return false
		tolerance = _tolerance(lo_y, hi_y, pad)
		return low[1] <= hi_y + pad + tolerance and high[1] >= lo_y - pad - tolerance

var path: Path
var zero := Root.rational(Q.whole(0))
var one := Root.rational(Q.whole(1))
var events: Array[Dictionary] = []

func _init(origin: Vector2, vx: float, vy: float, elapsed: int, period: int) -> void:
	var x := Q.scalar(vx).div(Q.whole(1000))
	var y := Q.scalar(vy).div(Q.whole(1000))
	path = Path.new(Axis.new(Q.scalar(origin.x).add(x.mul(Q.whole(elapsed))), x.mul(Q.whole(period))),
		Axis.new(Q.scalar(origin.y).add(y.mul(Q.whole(elapsed))), y.mul(Q.whole(period))))

func offer(u: Root, reason: String, extra := {}) -> void:
	if u == null or u.compare(zero) < 0 or u.compare(one) > 0:
		return
	var row := {"u": u, "reason": reason}
	row.merge(extra)
	events.append(row)

func cutoff(distance: float, elapsed: int, period: int) -> void:
	var elapsed_steps := Q.whole(elapsed).div(Q.whole(period))
	var length2 := path.x.slope.mul(path.x.slope).add(path.y.slope.mul(path.y.slope))
	var radius := Q.scalar(distance)
	# |delta|^2 * (elapsed_steps + u)^2 = range^2.
	var upper := Root.quadratic(length2, length2.mul(elapsed_steps).mul(Q.whole(2)),
		length2.mul(elapsed_steps).mul(elapsed_steps).sub(radius.mul(radius)), true)
	offer(upper, "range")

func solids(rect: Rect2, obstacle_id := "") -> void:
	var enter := zero
	var leave: Root
	for i in 2:
		var axis := path.x if i == 0 else path.y
		var low := Q.scalar(rect.position[i])
		var high := low.add(Q.scalar(rect.size[i]))
		if axis.slope.n.signum == 0:
			var below := axis.intercept.sub(low).n.signum
			var above := axis.intercept.sub(high).n.signum
			if obstacle_id.is_empty() and (below == 0 or above == 0):
				offer(zero, "boundary")
				return
			if below < 0 or above > 0:
				return
			continue
		var near := axis.crossing(low if axis.slope.n.signum > 0 else high)
		var far := axis.crossing(high if axis.slope.n.signum > 0 else low)
		if near.compare(enter) > 0:
			enter = near
		if leave == null or far.compare(leave) < 0:
			leave = far
	if obstacle_id.is_empty():
		offer(leave, "boundary")
	elif leave != null and enter.compare(leave) <= 0:
		offer(enter, "obstacle", {"obstacle_id": obstacle_id})

func target(member: RefCounted, ordinal: int, start: Vector2, finish: Vector2,
		f: Q, radius: float) -> void:
	var stop := Root.rational(f)
	if f.n.signum > 0:
		var moving := Path.new(Axis.new(Q.scalar(start.x), Q.scalar(finish.x).sub(Q.scalar(start.x)).div(f)),
			Axis.new(Q.scalar(start.y), Q.scalar(finish.y).sub(Q.scalar(start.y)).div(f)))
		if _circle(member, ordinal, moving, radius, zero, stop, Q.whole(0)):
			return
	if stop.compare(one) < 0:
		var resting := Path.new(Axis.new(Q.scalar(finish.x), Q.whole(0)), Axis.new(Q.scalar(finish.y), Q.whole(0)))
		_circle(member, ordinal, resting, radius, stop, one, f)

func _circle(member: RefCounted, ordinal: int, center: Path, radius: float,
		lo: Root, hi: Root, lower_value: Q) -> bool:
	var dx := path.x.intercept.sub(center.x.intercept)
	var dy := path.y.intercept.sub(center.y.intercept)
	var vx := path.x.slope.sub(center.x.slope)
	var vy := path.y.slope.sub(center.y.slope)
	var a := vx.mul(vx).add(vy.mul(vy))
	var b := dx.mul(vx).add(dy.mul(vy)).mul(Q.whole(2))
	var c := dx.mul(dx).add(dy.mul(dy)).sub(Q.scalar(radius).mul(Q.scalar(radius)))
	var root := lo
	if a.mul(lower_value).add(b).mul(lower_value).add(c).n.signum > 0:
		if a.n.signum == 0:
			return false
		root = Root.quadratic(a, b, c, false)
		if root == null or root.compare(lo) < 0 or root.compare(hi) > 0:
			return false
	offer(root, "target", {"target": member, "ordinal": ordinal, "center": center})
	return true
