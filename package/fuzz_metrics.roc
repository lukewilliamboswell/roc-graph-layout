app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Geom
import Metrics
import Paths

byte_at = |bytes, i| bytes.get(i) ?? 0

# The points (x, x²) follow the perimeter of a strictly convex
# polygon. Two chords cross exactly when their four ends alternate.
check_chords : List(U8) -> Bool
check_chords = |bytes| {
	ends = List.repeat(0, 22).map_with_index(
		|_, i| {
			a = byte_at(bytes, 2 * i) % 29
			b = byte_at(bytes, 2 * i + 1) % 29
			{ low: a.min(b), high: a.max(b) }
		},
	)
	var $expected = 0.U64
	for p in ends {
		for q in ends {
			if p.low < q.low and q.low < p.high and p.high < q.high {
				$expected = $expected + 1
			}
		}
	}
	point = |v| {
		x = v.to_f64() - 14
		Geom.point(x, x * x)
	}
	routes = ends.map_with_index(
		|p, i| if i % 2 == 0 {
			Line(point(p.low), point(p.high))
		} else {
			Line(point(p.high), point(p.low))
		},
	)
	Metrics.crossings(routes) == $expected
}

# For lines joining two columns, count one crossing for each pair
# with strictly opposite endpoint orders. Repeated ports can be far
# apart, and the two sides need not have the same spacing.
check_ports : List(U8) -> Bool
check_ports = |bytes| {
	n = 12 + (byte_at(bytes, 0) % 11).to_u64()
	left = 1 + byte_at(bytes, 1).to_f64()
	right = 1 + byte_at(bytes, 2).to_f64()
	ends = List.repeat({}, n).map_with_index(
		|_, i| {
			a: (byte_at(bytes, i + 3) % 5).to_f64() * left - 100,
			b: (byte_at(bytes, i + 19) % 7).to_f64() * right - 40,
		},
	)
	var $expected = 0.U64
	for p in ends {
		for q in ends {
			if p.a < q.a and p.b > q.b {
				$expected = $expected + 1
			}
		}
	}
	lines = ends.map(|p| Line(Geom.point(4, p.a), Geom.point(-2, p.b)))
	Metrics.crossings(lines) == $expected
}

# Each horizontal leg runs from x = 0 to its turn at (k, k).
# The vertical leg there crosses exactly the other rows whose turn
# lies strictly between k and its finish. Ties only touch or overlap.
check_fan : List(U8) -> Bool
check_fan = |bytes| {
	n = 9 + (byte_at(bytes, 0) % 13).to_u64()
	transpose = byte_at(bytes, 1) % 2 == 1
	ordered = byte_at(bytes, 1) >= 128
	legs = List.repeat({}, n).map_with_index(
		|_, i| {
			b = byte_at(bytes, 2 + 2 * i)
			if ordered {
				j = if byte_at(bytes, 1) >= 192 {
					n - i - 1
				} else {
					i
				}
				k = 1 + (j // 2).to_f64()
				{ k, finish: k + 3, flip: b >= 128 }
			} else {
				{ k: 1 + (b % 24).to_f64(), finish: (byte_at(bytes, 3 + 2 * i) % 31).to_f64(), flip: b >= 128 }
			}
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

# A diagonal crosses exactly the opposite diagonals in its own
# four-unit cell. Neighboring cells can touch only at an endpoint.
check_diagonals : List(U8) -> Bool
check_diagonals = |bytes| {
	n = 17 + (byte_at(bytes, 0) % 23).to_u64()
	offset = if byte_at(bytes, 1) % 2 == 0 {
		0.25.F64
	} else {
		0.1
	}
	var $rising = List.repeat(0.U64, 8)
	var $falling = List.repeat(0.U64, 8)
	var $routes = List.with_capacity(n)
	for i in 0..<n {
		b = byte_at(bytes, i + 2)
		cell = (b % 8).to_u64()
		y = cell.to_f64() * 4 + offset
		next_y = (cell + 1).to_f64() * 4 + offset
		if b % 16 < 8 {
			$rising = $rising.set(cell, ($rising.get(cell) ?? 0) + 1) ?? []
			$routes = $routes.append(Line(Geom.point(0, y), Geom.point(4, next_y)))
		} else {
			$falling = $falling.set(cell, ($falling.get(cell) ?? 0) + 1) ?? []
			$routes = $routes.append(Polyline([Geom.point(4, y), Geom.point(0, next_y)]))
		}
	}
	expected = $rising.map2($falling, |a, b| a * b).fold(0.U64, |sum, k| sum + k)
	Metrics.crossings($routes) == expected
}

# Compare the sweep to the defining pair test. Small coordinates force
# equal endpoints, empty spans, and contacts exactly at the required gap.
check_boxes : List(U8) -> Bool
check_boxes = |bytes| {
	n = if byte_at(bytes, 0) % 8 == 7 {
		# The 64th neighbor can still be in range. Compare the
		# grouped count against every pair, including rounded ties.
		96.U64
	} else {
		16 + (byte_at(bytes, 0) % 15).to_u64()
	}
	b = |i| (byte_at(bytes, i % 44) % 11).to_f64()
	step = if byte_at(bytes, 1) % 2 == 0 {
		0.25.F64
	} else {
		0.1
	}
	same = byte_at(bytes, 2) % 2 == 1
	points = List.repeat({}, n).map_with_index(|_, i| { x: (b(i + 2) - 5) * step, y: (b(i + 17) - 5) * step })
	sizes = List.repeat({}, n).map_with_index(
		|_, i| {
			j = if same {
				0.U64
			} else {
				i
			}
			{ width: b(j + 27) * step, height: b(j + 33) * step }
		},
	)
	gap = if byte_at(bytes, 3) % 2 == 0 {
		0.F64
	} else {
		step
	}
	var $count = 0.U64
	for i in 0..<n {
		p = points.get(i) ?? crash "one center per box"
		a = sizes.get(i) ?? crash "one size per box"
		for j in (i + 1)..<n {
			q = points.get(j) ?? crash "one center per box"
			c = sizes.get(j) ?? crash "one size per box"
			if (p.x - q.x).abs() < (a.width + c.width) / 2 + gap and (p.y - q.y).abs() < (a.height + c.height) / 2 + gap {
				$count = $count + 1
			}
		}
	}
	Metrics.separation_violations(points, sizes, gap) == $count
}

# Compare with a fresh unrestricted search from each positioned
# source. Include duplicate edges, invalid references and paths
# through vertices without positions.
check_stress : List(U8) -> Bool
check_stress = |bytes| {
	n = 4 + (byte_at(bytes, 0) % 10).to_u64()
	count = n - (byte_at(bytes, 1) % 4).to_u64()
	nodes = List.repeat({ width: 1.F64, height: 1.F64 }, n)
	positions = Paths.indices_up_to(count).map(|i| Geom.point(i.to_f64(), byte_at(bytes, i + 2).to_f64()))
	edges = if byte_at(bytes, 0) >= 128 {
		# Later nodes are parents, so the root can be unpositioned.
		Paths.indices_up_to(n - 1).map(|i| { from: n - 2 - i, to: n - 1 - byte_at(bytes, i + 2).to_u64() % (i + 1) })
	} else {
		Paths.indices_up_to(n).join_map(|i| Paths.indices_up_to(i).keep_if(|j| byte_at(bytes, i * (i + 1) // 2 + j + 1) % 4 != 1).map(|j| { from: i, to: j }))
	}
	all_edges = edges.concat(edges.keep_if(|e| e.from % 3 == 0)).append({ from: 0, to: n })
	adj = Paths.adjacency(n, all_edges)
	var $sum = 0.F64
	for i in 0..<count {
		distances = Paths.bfs_distances(adj, i)
		a = positions.get(i) ?? crash "missing position"
		for j in (i + 1)..<count {
			ideal = (distances.get(j) ?? F64.infinity) * 0.25
			if F64.is_finite(ideal) {
				b = positions.get(j) ?? crash "missing position"
				error = (Geom.hypot(b.x - a.x, b.y - a.y) - ideal) / ideal
				$sum = $sum + error * error
			}
		}
	}
	Metrics.stress({ nodes, edges: all_edges }, positions, 0.25).to_bits() == $sum.to_bits()
}

test = |bytes| {
	if !check_stress(bytes) {
		crash "stress differs from unrestricted graph distances"
	}
	if !check_chords(bytes) {
		crash "convex chord count disagrees with alternating endpoints"
	}
	if !check_ports(bytes) {
		crash "strip crossings disagree with strict endpoint inversions"
	}
	if !check_boxes(bytes) {
		crash "separation count disagrees with the pair test"
	}
	if !check_diagonals(bytes) {
		crash "the diagonal crossing count disagrees with the number of opposing pairs"
	}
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
		Fuzz.example({ name: "shared chord endpoints", revision: "1", make: || [0, 15, 1, 14, 1, 14, 14, 2, 4, 8, 0, 0, 4, 15, 22, 6, 7, 26, 3, 19, 15, 7, 14, 10] }),
		Fuzz.example({ name: "spaced ports", revision: "1", make: || [0, 41, 31, 4, 4, 1, 2, 3, 1, 2, 0, 3, 0, 0, 1, 0, 0, 0, 0, 0, 3, 6, 2, 5, 3, 2, 2, 1, 1, 5, 2] }),
		Fuzz.example({ name: "descending tied fan", revision: "1", make: || [10, 193, 0, 5, 141, 2, 9, 71, 128] }),
		Fuzz.example({ name: "crowded fractional boxes", revision: "1", make: || [7, 1, 4, 1, 5, 3, 9, 10, 4, 1, 8, 3, 3, 5, 7, 0, 4, 2, 1, 2, 3, 0, 1, 4, 6, 9, 5, 10, 6, 9, 9, 5, 1, 8, 10, 4, 9, 3, 9, 4, 5, 1, 7, 6] }),
		Fuzz.example({ name: "tied box boundaries", revision: "1", make: || [4, 0, 0, 0, 1, 2, 3, 4, 1, 1, 2, 2, 3, 4, 5, 0, 0, 0, 0, 2, 2, 3, 1, 1, 2, 1, 2, 0, 2, 3, 1, 0, 1, 4, 2, 0, 4, 5, 5, 4, 0] }),
		Fuzz.example({ name: "diagonal cells", revision: "1", make: || [22, 1, 0, 1, 8, 9, 9, 0, 7, 15, 8, 6, 14, 5, 8] }),
		Fuzz.example({ name: "crossing fan", revision: "1", make: || [0, 0, 0, 10, 1, 10, 2, 10, 3, 10, 4, 10, 5, 10, 6, 10, 7, 10, 8, 10] }),
		Fuzz.example({ name: "tied turns", revision: "1", make: || [0, 1, 144, 4, 1, 3, 1, 4, 2, 2, 3, 1, 3, 9] }),
	],
	name: "graph-layout-metrics",
	generator: Fuzz.list(Fuzz.u8, 44),
	test,
	show: |input| Str.inspect(input),
})
