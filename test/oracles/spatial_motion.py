"""Exact static motion oracle for the standard Godot binary32 Vector2 build.

Run with --write to regenerate spatial_motion.json. With no arguments, verify
the checked-in fixture. All sweep and rounding decisions use Fraction.
"""
import argparse
import json
from fractions import Fraction as F
from pathlib import Path


def power(exponent):
    return F(2) ** exponent


def quantum(value):
    """Spacing above a positive binary32 magnitude (including subnormals)."""
    exponent = value.numerator.bit_length() - value.denominator.bit_length()
    if value < power(exponent):
        exponent -= 1
    return power(max(exponent - 23, -149))


def binary32(value):
    if not value:
        return F(0)
    unit = quantum(abs(value))
    rounded = round(value / unit) * unit  # Fraction rounds exact ties to even.
    return rounded if abs(rounded) < power(128) else None


def toward(value, direction):
    step = quantum(abs(value)) if value else power(-149)
    if value * direction < 0:
        # Probe just below this magnitude for the spacing on the inner side.
        step = quantum(abs(value) - step / 2)
    return value + direction * step


def faces(rect, half, expand):
    return [(F(rect[i]) - expand * half[i],
             F(rect[i]) + F(rect[i + 2]) + expand * half[i]) for i in range(2)]


def point(start, delta, time):
    return tuple(c + d * time for c, d in zip(start, delta))


def inside(position, box):
    return all(lo < c < hi for c, (lo, hi) in zip(position, box))


def sweep(start, delta, bounds, solids):
    """Probe open intervals between exact face crossings, including beyond t=1."""
    contacts = []
    for axis, d in enumerate(delta):
        if d:
            boundary = bounds[axis][int(d > 0)]
            time = (boundary - start[axis]) / d
            if 0 <= time <= 1:
                contacts.append((time, [(axis, boundary, -1 if d > 0 else 1)]))

    for box in solids:
        events = {F(0)}
        for c, d, limits in zip(start, delta, box):
            if d:
                events.update((v - c) / d for v in limits if (v - c) / d >= 0)
        times = sorted(events)
        for first, last in zip(times, times[1:] + [times[-1] + 1]):
            if first > 1:
                break
            if inside(point(start, delta, (first + last) / 2), box):
                entry = point(start, delta, first)
                normals = [(axis, v, -1 if side == 0 else 1)
                           for axis, limits in enumerate(box)
                           for side, v in enumerate(limits) if entry[axis] == v]
                contacts.append((first, normals))
                break
    if not contacts:
        return False, F(1), []
    time = min(t for t, _ in contacts)
    return True, time, [n for t, normals in contacts if t == time for n in normals]


def representable(center, half, radius):
    for c, h in zip(center, half):
        for extent in (h, radius):
            lo, hi = binary32(c - extent), binary32(c + extent)
            if lo is None or hi is None or lo >= hi:
                return False
    return True


def bytes_be(number):
    return list(number.to_bytes(max(1, (number.bit_length() + 7) // 8), 'big'))


def motion(case):
    start, delta, half = (tuple(map(F, case[key])) for key in ('start', 'delta', 'half'))
    radius = F(case['radius'])
    bounds = faces(case['bounds'], half, -1)
    solids = [faces(wall['rect'], half, 1) for wall in case['obstacles']]
    registration = faces(case['bounds'], [max(h, radius) for h in half], -1)
    assert representable(start, half, radius)
    assert all(lo <= c <= hi for c, (lo, hi) in zip(start, registration))
    assert not any(inside(start, box) for box in solids)
    # The approved representability domain requires a finite engine length.
    # Vector2.length() takes the square root of a binary32 sum of squares.
    squares = [binary32(d * d) for d in delta]
    if None in squares or binary32(sum(squares)) is None:
        return {}
    if any(binary32(v) is None for v in point(start, delta, 1)):
        return {}
    blocked, time, normals = sweep(start, delta, bounds, solids)
    stored = [binary32(v) for v in point(start, delta, time)]
    for axis, face, direction in normals:
        if (stored[axis] - face) * direction < 0:
            stored[axis] = toward(stored[axis], direction)
    for axis, (lo, hi) in enumerate(bounds):
        if stored[axis] < lo:
            stored[axis] = toward(stored[axis], 1)
        elif stored[axis] > hi:
            stored[axis] = toward(stored[axis], -1)
    if not representable(stored, half, radius):
        return {}
    if any(c < lo or c > hi for c, (lo, hi) in zip(stored, bounds)):
        return {}
    if any(inside(stored, box) for box in solids):
        return {}
    actual_delta = [end - begin for begin, end in zip(start, stored)]
    if sweep(start, actual_delta, bounds, solids)[1] < 1:
        return {}
    return dict(position=list(map(float, stored)), blocked=blocked,
                fraction=dict(numerator=bytes_be(time.numerator), denominator=bytes_be(time.denominator)))


def example(name, start, delta, walls=(), bounds=(0, 0, 32, 32), half=(1, 1), radius=0.5):
    case = dict(id=name, bounds=bounds, obstacles=[dict(id=k, rect=v) for k, v in walls],
                start=start, delta=delta, half=half, radius=radius)
    # A JSON number must denote an actual binary32 input in this corpus.
    for values in (bounds, start, delta, half, (radius,), *(rect for _, rect in walls)):
        assert all(binary32(F(x)) == F(x) for x in values)
    case['expected'] = motion(case)
    return case


def cases():
    thin = [('thin', (8, 0, 0.125, 20))]
    corner = [('x', (8, 0, 1, 20)), ('y', (0, 8, 20, 1))]
    local = (-8, -8, 16, 16)
    wall = [('wall', (1, -2, 1, 4))]
    near = [('wall', (2, -2, 1, 4))]
    shift = 2.0 ** -60
    tiny = 2.0 ** -149
    yield example('thin_wall', (4, 4), (12, 6), thin)
    yield example('touch_inward', (7, 5.5), (2, 1), thin)
    yield example('along_face', (7, 5.5), (0, 2), thin)
    yield example('away_from_face', (7, 7.5), (-2, 0), thin)
    yield example('stationary_on_face', (7, 4), (0, 0), thin)
    yield example('map_corner', (4, 4), (-6, -6))
    yield example('map_along_face', (1, 1), (0, 2))
    yield example('two_walls', (4, 4), (6, 6), corner)
    yield example('two_walls_reversed', (4, 4), (6, 6), corner[::-1])
    yield example('endpoint_wall', (4, 4), (3, 0), thin)
    yield example('endpoint_map', (4, 4), (-3, 0))
    yield example('map_and_obstacle', (4, 4), (-6, 6), [corner[1]])
    yield example('large_circle_wall', (4, 4), (12, 6), thin, radius=2)
    yield example('large_circle_map', (4, 4), (-5, 0), radius=2)
    yield example('sub_ulp_inward', (0, 0), (shift, 0), wall, local)
    yield example('sub_ulp_away', (0, 0), (-shift, 0), wall, local)
    yield example('sub_ulp_return', (-shift, 0), (2 * shift, 0), wall, local)
    yield example('corner_graze', (-1, 2), (2, 2), wall, local)
    yield example('early_near_one', (shift, 0), (1, 0), near, local)
    yield example('exact_one', (0, 0), (1, 0), near, local)
    yield example('149_bit_contact', (tiny, 0), (1, 0), near, local)
    # Both ratios round to 1 in binary64. The earlier y wall is listed last.
    yield example('near_tie_walls', (shift, 2 * shift), (1, 1),
                  near + [('y', (-2, 2, 4, 1))], local)
    # A binary64 division would turn the free y coordinate into an exact
    # midpoint and round it up. Its rational value is strictly below that tie.
    yield example('sub_ulp_below_midpoint', (shift, 1 + 2.0 ** -23),
                  (1, 2.0 ** -24), near, local)
    # The open interval exists only when x enters before y leaves. Both
    # crossing times round to 1.0 in binary64 for both orders.
    sliver = [('sliver', (2, -1, 1, 1))]
    yield example('sub_ulp_overlap', (2 * shift, shift), (1, 1), sliver, local)
    yield example('sub_ulp_miss', (shift, 2 * shift), (1, 1), sliver, local)
    yield example('subnormal_midpoint', (0, 0), (2, tiny), near, local)
    larger_half = (1 + 2.0 ** -23, 1)
    yield example('feasible_wall_upper', (4, 4), (4, 0), thin, half=larger_half)
    yield example('feasible_map_upper', (0, 0), (8, 0), bounds=local, half=larger_half)
    yield example('feasible_map_lower', (0, 0), (-8, 0), bounds=local, half=larger_half)
    # At x=2 the ulp doubles. The exact upper contact rounds to 2.
    yield example('feasible_binade_boundary', (1, 0), (4, 0),
                  bounds=(-2.0 ** -25, -8, 3, 16))
    yield example('even_midpoint_down', (1, 2), (2.0 ** -24, 0), bounds=local)
    yield example('even_midpoint_up', (1 + 2.0 ** -23, 2), (2.0 ** -24, 0), bounds=local)
    # Exact y=x/3 grazes the expanded corner (3,1) and hits x=4.
    # Stored y=round32(4/3)>4/3. Its chord crosses the first solid, yet ends outside.
    yield example('resweep_reject', (0, 0), (6, 2),
                  [('graze', (1, 2, 1, 1)), ('stop', (5, -2, 1, 6))], local)
    yield example('resweep_control', (0, 0), (6, 2), [('stop', (5, -2, 1, 6))], local)
    yield example('degenerate_stored_shape', (0, 0), (2.0 ** 26, 0),
                  bounds=(-2, -2, 2.0 ** 28, 4))
    huge = 2.0 ** 126
    yield example('unblocked_map_rounding', (1 + 2.0 ** -23, 4), (2 - 2.0 ** -22, 0),
                  bounds=(-2.0 ** -26, 0, 4, 32))
    yield example('wide_finite_length_ratio', (tiny, 0), (float.fromhex('0x1.fffffep62'), 0),
                  near, local)
    yield example('max_finite_delta', (0, 0), (float.fromhex('0x1.fffffep127'), 0),
                  near, local)
    yield example('overflow_before_clip', (huge, 0), (3.5 * huge, 0),
                  bounds=(0, -huge, 2 * huge, 2 * huge), half=(huge / 4, 1), radius=huge / 8)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    rows = list(cases())
    assert len({r['id'] for r in rows}) == len(rows)
    # One compact, independently consumable record per line.
    body = ',\n'.join('  ' + json.dumps(row, allow_nan=False) for row in rows)
    fixture = '{"version":1,"cases":[\n' + body + '\n]}\n'
    path = Path(__file__).with_name('spatial_motion.json')
    if args.write:
        path.write_text(fixture)
    elif path.read_text() != fixture:
        raise SystemExit('Fixture differs from exact oracle. Run with --write and inspect the diff.')
    print(f'{len(rows)} spatial motion cases verified')


if __name__ == '__main__':
    main()
