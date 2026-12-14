import layout.Geom

# Fingerprint the geometry in source order. Keep this work after
# Measure.finish! so it cannot hide the cost of a cheap layout.
GeometryHash :: {}.{
	points : Str, List(Geom.Point) -> Str
	points = |sample, positions| with_hash(sample, points_hash(positions))

	layout : Str, { positions : List(Geom.Point), routes : List(Geom.Route), bounds : Geom.Rect } -> Str
	layout = |sample, result| {
		h = points_hash(result.positions)
		b = result.bounds
		box = number(number(number(number(h, b.x), b.y), b.width), b.height)
		with_hash(sample, result.routes.fold(mix(box, result.routes.len()), route))
	}
}

with_hash = |sample, hash| Str.join_with([sample, ",\"geometry_hash\":", hash.to_str()], "")

# Mix whole words, including the sign of zero. Multiplication wraps
# intentionally. Fold high bits down before the next coordinate.
mix : U64, U64 -> U64
mix = |hash, word| {
	x = hash.bitwise_xor(word).times_wrap(0x9E3779B185EBCA87)
	x.bitwise_xor(x.shr_zf_wrap(31))
}

number : U64, F64 -> U64
number = |hash, value| {
	if !F64.is_finite(value) {
		crash "nonfinite benchmark geometry"
	}
	mix(hash, value.to_bits())
}

point : U64, Geom.Point -> U64
point = |hash, p| number(number(hash, p.x), p.y)

points_hash : List(Geom.Point) -> U64
points_hash = |positions| positions.fold(mix(0xCBF29CE484222325, positions.len()), point)

route : U64, Geom.Route -> U64
route = |hash, path| match path {
	Line(a, b) => point(point(mix(hash, 1), a), b)
	Polyline(points) => points.fold(mix(mix(hash, 2), points.len()), point)
	Curves(curves) => curves.fold(mix(mix(hash, 3), curves.len()), |h, c| point(point(point(point(h, c.from), c.ctl_a), c.ctl_b), c.to))
}

## Equal counts can hide a displaced bend, swapped nodes, a different
## curve handle or even a change between a line and a two-point polyline.
expect {
	a = Geom.point(0, 0)
	b = Geom.point(1, 2)
	c = Geom.point(3, 4)
	line = Line(a, b)
	curve = |handle| Curves([{ from: a, ctl_a: handle, ctl_b: c, to: b }])
	points_hash([a, b]) != points_hash([b, a])
		and number(1, 0.F64) != number(1, F64.from_bits(0x8000000000000000))
		and route(1, line) != route(1, Polyline([a, b]))
		and route(1, Polyline([a, b, c])) != route(1, Polyline([a, a, c]))
		and route(1, curve(b)) != route(1, curve(a))
}

expect {
	rect = { x: 0.F64, y: 0.F64, width: 10.F64, height: 1.F64 }
	base = { positions: [Geom.point(1, 2)], routes: [], bounds: rect }
	GeometryHash.layout("sample", base) != GeometryHash.layout("sample", { ..base, bounds: { ..rect, width: 11 } })
}
