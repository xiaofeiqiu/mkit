"""Generate or verify CombatWorld query fixtures using independent Fraction math.

Run python3 test/oracles/spatial_targets.py --write to regenerate the JSON.
Input floats are serialized as little-endian hex so Godot reads the same bits.
"""
import argparse
import json
import struct
from fractions import Fraction
from pathlib import Path
from random import Random


def floats(fmt, values):
    return struct.pack("<" + fmt * len(values), *values)


def exact(fmt, data):
    return tuple(map(Fraction, struct.unpack("<" + fmt * (len(data) // struct.calcsize(fmt)), data)))


def squared(vector):
    return sum(value**2 for value in vector)


def included(kind, delta, hurt, direction, p, q, radius, mode):
    distance = squared(delta)
    if kind == "nearest":
        return True
    if distance > (radius + (hurt if mode else 0))**2:
        return False
    if kind == "circle" or not distance:
        return True
    projection = sum(a * b for a, b in zip(direction, delta))
    # Signed squared normalized projection is monotonic in the actual cosine.
    signed_square = projection * abs(projection) / (squared(direction) * distance)
    return signed_square >= Fraction(p, q)


def query(kind, radius=0, direction=(1, 0), p=1, q=1, mode=1):
    return kind, radius, direction, p, q, mode


def candidate(ordinal, x, y=0, hurt=1):
    return ordinal, (x, y), hurt


def build_case(name, start, candidates, queries):
    start_bits = floats("f", start)
    origin = exact("f", start_bits)
    rows = []
    positions = []
    for ordinal, center, hurt in candidates:
        center_bits = floats("f", center)
        hurt_bits = floats("d", [hurt])
        delta = tuple(a - b for a, b in zip(exact("f", center_bits), origin))
        positions.append((ordinal, delta, exact("d", hurt_bits)[0]))
        rows.append([ordinal, center_bits.hex(), hurt_bits.hex()])
    checks = []
    for kind, radius, direction, p, q, mode in queries:
        radius_bits = floats("d", [radius])
        facing_bits = floats("f", direction)
        expected = sorted((squared(delta), ordinal) for ordinal, delta, hurt in positions
                          if included(kind, delta, hurt, exact("f", facing_bits), p, q,
                                      exact("d", radius_bits)[0], mode))
        checks.append([kind, radius_bits.hex(), facing_bits.hex(), str(p), str(q), mode,
                       [f"actor_{ordinal}" for _, ordinal in expected]])
    return [name, start_bits.hex(), rows, checks]


def fixtures():
    nearest = query("nearest")
    small = 2.0**-60
    tiny32 = 2.0**-149
    tiny64 = 2.0**-1074
    big64 = float.fromhex("0x1.fffffffffffffp+1023")
    max_int = 2**63 - 1
    circle = query("circle", 4)
    acute = query("direction", 8, p=9, q=25)
    spread = [candidate(i, 3, sign * y)
              for i, (sign, y) in enumerate(
                  ((sign, y) for sign in (1, -1) for y in (4 - 2**-22, 4, 4 + 2**-21)), 2)]
    points = [candidate(7, 2, hurt=0.5), candidate(2, 3, 4, 4), candidate(10, 3, -4)]
    cases = [
        ("S04-01 ABC", (0, 0), points,
         [nearest, query("circle", 6), query("direction", 6, p=1, q=4)]),
        ("S04-01 CBA", (0, 0), points[::-1],
         [nearest, query("circle", 6), query("direction", 6, p=1, q=4)]),
        ("S04-02", (0, 0), [candidate(i, x) for i, x in enumerate((2, 4, 5, 6), 2)], [circle]),
        ("S04-03", (0, 0),
         [candidate(i, x, y) for i, (x, y) in enumerate(
             ((3, 0), (3, 4), (3, -4), (3, 5), (0, 0), (20, 0), (-3, 0)), 2)], [acute]),
        ("circle outside sub-ulp", (-small, 0), [candidate(2, 5)], [circle]),
        ("circle inside sub-ulp", (small, 0), [candidate(2, 5)], [circle]),
        ("circle outside from orthogonal sub-ulp offset", (0, small), [candidate(2, 5)], [circle]),
        ("nearer despite rounded tie", (small, 0), [candidate(2, -5), candidate(10, 5)], [nearest]),
        ("exact tie with reversed registration", (0, 0), [candidate(10, 5), candidate(2, -5)], [nearest]),
        ("acute edge", (0, 0), spread, [acute, query("direction", 8, (10, 0), 9, 25)]),
        ("obtuse edge", (0, 0), [(i, (-xy[0], xy[1]), r) for i, xy, r in spread] + [candidate(8, 3)],
         [query("direction", 8, p=-9, q=25)]),
        ("acute outside sub-ulp", (small, 0), [candidate(2, 3, 4)], [acute]),
        ("acute inside sub-ulp", (-small, 0), [candidate(2, 3, 4)], [acute]),
        ("acute inside with negative subnormal origin", (-tiny32, 0), [candidate(2, 3, 4)], [acute]),
        ("radial modes", (0, 0), [candidate(2, 4), candidate(3, 5)],
         [query("direction", 4, mode=0), query("direction", 4)]),
        ("radius domains and angle endpoints", (0, 0),
         [candidate(2, 0), candidate(3, 1), candidate(4, tiny32), candidate(5, 0, 1),
          candidate(6, 0, -1), candidate(7, -1), candidate(8, 1, tiny32)],
         [query("circle", -0.0), query("circle", big64), query("direction", tiny64, mode=0),
          query("direction", tiny64), query("direction", 0), query("direction", 0, mode=0),
          query("direction", 4, (tiny32, 0)), query("direction", 4, (2**127, 0)),
          query("direction", 4, (-tiny32, 0)), query("direction", 4, (2**127, tiny32)),
          query("direction", 4, p=0), query("direction", 4, p=-1),
          query("direction", 4, p=max_int, q=max_int),
          query("direction", 4, p=-max_int, q=max_int)]),
        ("binary64 hurt radius changes tangency", (0, 0),
         [candidate(2, 5, hurt=1 - 2**-53), candidate(3, 5, hurt=1 + 2**-52),
          candidate(4, 5)], [circle]),
        ("binary64 query radius changes tangency", (0, 0), [candidate(2, 5)],
         [query("circle", 4 - 2**-51), circle, query("circle", 4 + 2**-50)]),
        ("binary64 radius addition overflow avoided", (0, 0), [candidate(2, 5)],
         [query("circle", big64)]),
    ]
    rng = Random(402)
    for index in range(24):
        positions = [candidate(i, rng.randrange(-24, 25) / 4, rng.randrange(-24, 25) / 4,
                               rng.choice([0.5, 1, 1 + 2**-52, 3]))
                     for i in range(2, 10)]
        rng.shuffle(positions)
        direction = rng.choice([(3, 4), (tiny32, -3), (-1, 2**127), (-6, -8)])
        p = rng.choice([0, 1, -1, max_int - 1, -max_int + 1])
        radius = rng.choice([tiny64, 2, 5, big64])
        cases.append((f"seed 402 case {index}", (rng.choice([0, small, -tiny32]), -1),
                      positions, [nearest, query("circle", radius),
                                  query("direction", radius, direction, p, max_int, index % 2)]))
    return [build_case(*case) for case in cases]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    path = Path(__file__).with_suffix(".json")
    rows = ",\n".join("    " + json.dumps(case, separators=(",", ":")) for case in fixtures())
    expected = '{\n  "version": 1,\n  "cases": [\n' + rows + "\n  ]\n}\n"
    if args.write:
        path.write_text(expected, encoding="utf-8")
    if path.read_text(encoding="utf-8") != expected:
        parser.exit(1, "spatial_targets.json is stale; regenerate it with --write\n")
    print(f"Verified {len(fixtures())} exact query fixture cases")


if __name__ == "__main__":
    main()
