app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Geom
import Metrics

byte_at = |bytes, i| bytes.get(i) ?? 0

# Each horizontal leg runs from x = 0 to its turn at (k, k).
# The vertical leg there crosses exactly the other rows whose turn
# lies strictly between k and its finish. Ties only touch or overlap.
check_fan : List(U8) -> Bool
check_fan = |bytes| {
	n = 9 + (byte_at(bytes, 0) % 13).to_u64()
	transpose = byte_at(bytes, 1) % 2 == 1
	legs = List.repeat({}, n).map_with_index(
		|_, i| {
			b = byte_at(bytes, 2 + 2 * i)
			{ k: 1 + (b % 24).to_f64(), finish: (byte_at(bytes, 3 + 2 * i) % 31).to_f64(), flip: b >= 128 }
		},
	)
	point = |x, y| if transpose {
		{ x: y, y: x }
	} else {
		{ x, y }
	}
	routes = legs.map(
		|leg| {
			points = [point(0, leg.k), point(leg.k, leg.k), point(leg.k, leg.finish)]
			Polyline(
				if leg.flip {
					points.rev()
				} else {
					points
				},
			)
		},
	)
	var $expected = 0.U64
	for a in legs {
		for b in legs {
			if a.k < b.k and b.k < a.finish {
				$expected = $expected + 1
			}
		}
	}
	Metrics.crossings(routes) == $expected
}

test = |bytes| {
	if !check_fan(bytes) {
		crash "orthogonal crossing count disagrees with the turn order"
	}
	n = (byte_at(bytes, 0) % 9).to_u64()
	points = List.repeat({}, n).map_with_index(
		|_, i| {
			x: (byte_at(bytes, 1 + i * 2) % 41).to_f64() - 20,
			y: (byte_at(bytes, 2 + i * 2) % 41).to_f64() - 20,
		},
	)
	sizes = List.repeat({}, n).map_with_index(
		|_, i| {
			width: (byte_at(bytes, 20 + i * 2) % 13).to_f64(),
			height: (byte_at(bytes, 21 + i * 2) % 13).to_f64(),
		},
	)
	dx = (byte_at(bytes, 40) % 21).to_f64() - 10
	dy = (byte_at(bytes, 41) % 21).to_f64() - 10
	shifted = points.map(|p| { x: p.x + dx, y: p.y + dy })
	routes : List(Geom.Route)
	routes = points.map_with_index(|p, i| Line(p, points.get((i + 1) % n.max(1)) ?? p))
	shifted_routes : List(Geom.Route)
	shifted_routes = shifted.map_with_index(|p, i| Line(p, shifted.get((i + 1) % n.max(1)) ?? p))
	gap = (byte_at(bytes, 42) % 7).to_f64()
	d0 = Metrics.displacement(points, points)
	dshift = Metrics.displacement(points, shifted)
	translation_length = ((dx * dx) + (dy * dy)).sqrt()
	ok = d0 == { mean: 0, max: 0 }
		and Metrics.separation_violations(points, sizes, gap) == Metrics.separation_violations(shifted, sizes, gap)
		and Metrics.crossings(routes) == Metrics.crossings(shifted_routes)
		and Metrics.bends(routes) == 0
		and (n == 0 or ((dshift.mean - translation_length).abs() <= 0.000000001 and (dshift.max - translation_length).abs() <= 0.000000001))
	if ok {
		Fuzz.keep
	} else {
		crash "metrics violated a translation or trivial-layout identity"
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "crossing fan", revision: "1", make: || [0, 0, 0, 10, 1, 10, 2, 10, 3, 10, 4, 10, 5, 10, 6, 10, 7, 10, 8, 10] }),
		Fuzz.example({ name: "tied turns", revision: "1", make: || [0, 1, 144, 4, 1, 3, 1, 4, 2, 2, 3, 1, 3, 9] }),
	],
	name: "graph-layout-metrics",
	generator: Fuzz.list(Fuzz.u8, 44),
	test,
	show: |input| Str.inspect(input),
})
