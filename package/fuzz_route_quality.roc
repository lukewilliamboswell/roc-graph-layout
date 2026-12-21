app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Geom
import Metrics
import Route
import RouteApproach
import RouteChannel
import RouteEnds
import RouteIndex
import RouteNeighbors
import RouteSeparation
import RouteStaircase
import RouteUncross
import RouteWalls

## Measure the finished drawing, including port assignment, lane separation
## and refinement. These small scenes have known solutions. Different paths
## can meet the same length, bend and clearance requirements.
target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "inverted ports sharing their middle track", revision: "1", make: || [6, 3, 8, 5] }),
		Fuzz.example({ name: "alternating peaks release distant turns", revision: "1", make: || [5, 192, 6, 3] }),
		Fuzz.example({ name: "wall starting inside a track and wall covering its lower end", revision: "1", make: || [6, 5, 0, 8, 12, 8, 2, 3, 4, 4, 7, 6, 12] }),
		Fuzz.example({ name: "reconsider a short jog after a blocked turn", revision: "1", make: || [5, 13, 19, 4, 2, 28, 16, 11, 6] }),
		Fuzz.example({ name: "short runs between opposite steps", revision: "1", make: || [5, 96, 3, 31, 19, 7, 51, 10, 19, 7, 51, 10, 19, 7] }),
		Fuzz.example({ name: "zigzag with cancelling steps", revision: "1", make: || [5, 32, 6, 1, 3, 2, 35, 4, 7, 5, 39, 6] }),
		Fuzz.example({ name: "two turns with only their existing gap available", revision: "1", make: || [6, 2, 2, 0] }),
		Fuzz.example({ name: "three interleaved turns between facing ports", revision: "1", make: || [6, 0, 0, 0] }),
		Fuzz.example({ name: "two crossings between staggered turns", revision: "1", make: || [6, 0, 80, 0] }),
		Fuzz.example({ name: "three tight gaps sharing the room after an arrow request", revision: "1", make: || [7, 0, 0, 0, 2] }),
		Fuzz.example({ name: "approaches pushing in opposite directions", revision: "1", make: || [15, 24, 0, 1, 2, 3, 4, 5, 6, 7] }),
		Fuzz.example({ name: "mixed turns across one channel", revision: "1", make: || [12, 6, 5, 2, 1, 7, 4, 3, 0] }),
		Fuzz.example({ name: "six turning edges with two aligned rows", revision: "1", make: || [13, 2, 9, 3, 1, 10, 4, 1, 7, 6, 5, 8, 10] }),
		Fuzz.example({ name: "six turns in a dependency cycle", revision: "1", make: || [13, 0, 1, 3, 5, 7, 9, 2, 4, 6, 8, 9, 0] }),
		Fuzz.example({ name: "shared rows forcing interleaved turns", revision: "1", make: || [13, 3, 2, 5, 6, 0, 1, 3, 7, 5, 8] }),
		Fuzz.example({ name: "disjoint exchanges under an enclosing turn", revision: "1", make: || [13, 0, 1, 5, 7, 11, 12, 5, 1, 11, 7] }),
		Fuzz.example({ name: "nested turns with aligned ports", revision: "1", make: || [13, 0, 1, 2, 3, 2, 0] }),
		Fuzz.example({ name: "short and long connections along a row", revision: "1", make: || [16, 0, 0] }),
		Fuzz.example({ name: "three branches joining a shared trunk", revision: "1", make: || [4, 0, 32] }),
		Fuzz.example({ name: "shared source with fixed branch ports", revision: "1", make: || [4, 11, 8] }),
		Fuzz.example({ name: "shared branches facing away from the junction", revision: "1", make: || [4, 12, 32] }),
		Fuzz.example({ name: "two edges entering the next layer", revision: "1", make: || [32, 0, 21, 14] }),
		Fuzz.example({ name: "guide crossing the first leg", revision: "1", make: || [65, 0, 0] }),
		Fuzz.example({ name: "one detour around four walls", revision: "1", make: || [192, 16, 0, 0, 0, 0] }),
		Fuzz.example({ name: "zigzag between four walls", revision: "1", make: || [192, 47, 240, 240, 240, 240] }),
		Fuzz.example({ name: "wall beyond both search windows", revision: "1", make: || [0, 32, 32, 24, 1] }),
		Fuzz.example({ name: "blocked corridor", revision: "1", make: || [0, 32, 32, 16] }),
		Fuzz.example({ name: "parallel crossings", revision: "1", make: || [1, 1, 0] }),
		Fuzz.example({ name: "three tracks in an off-center opening", revision: "1", make: || [9, 0, 1, 2] }),
		Fuzz.example({ name: "two openings with only one wide enough", revision: "1", make: || [9, 24, 195, 0] }),
		Fuzz.example({ name: "opposing approaches with one fixed port", revision: "1", make: || [6, 16, 23] }),
		Fuzz.example({ name: "parallel overlap", revision: "1", make: || [1, 1, 4] }),
		Fuzz.example({ name: "three parallel return paths", revision: "1", make: || [11, 1, 0, 31] }),
		Fuzz.example({ name: "coincident ports", revision: "1", make: || [2, 0, 20] }),
		Fuzz.example({ name: "compact loop", revision: "1", make: || [2, 4, 20] }),
		Fuzz.example({ name: "quarter-unit gap", revision: "1", make: || [2, 11, 20] }),
		Fuzz.example({ name: "two loops at one port", revision: "1", make: || [2, 15, 20] }),
		Fuzz.example({ name: "loop through a waypoint", revision: "1", make: || [2, 19, 20] }),
		Fuzz.example({ name: "opposite ports beside a node", revision: "1", make: || [128, 0, 9, 0] }),
		Fuzz.example({ name: "reverse port order", revision: "1", make: || [3, 1] }),
		Fuzz.example({ name: "off-center root inside a branch", revision: "1", make: || [8, 0, 48, 24] }),
		Fuzz.example({ name: "leaving a branch through its side", revision: "1", make: || [24, 7, 0, 255] }),
		Fuzz.example({ name: "branch offset rounds below its port", revision: "1", make: || [8, 24, 51, 0] }),
		Fuzz.example({ name: "touching corners in a narrow opening", revision: "1", make: || [14, 5, 6, 0, 10] }),
		Fuzz.example({ name: "parallel spans sharing a line and touching a point", revision: "1", make: || [15, 2, 26, 65, 43, 192, 201] }),
		Fuzz.example({ name: "two approaches competing for the same gap", revision: "1", make: || [10, 0, 0, 59, 80] }),
	],
	name: "graph-layout-route-quality",
	generator: Fuzz.raw_bytes,
	test,
	show: Str.inspect,
})

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	a = bytes.get(1) ?? 32
	b = bytes.get(2) ?? 32
	match (bytes.first() ?? 0) % 4 {
		0 => check_corridor({
			long: (bytes.get(4) ?? 0) % 2 == 1,
			end_y: (a % 65).to_f64() - 32,
			center_y: (b % 65).to_f64() - 32,
			half_height: ((bytes.get(3) ?? 10) % 32).to_f64(),
		})
		1 => check_parallel(2 + (a % 4).to_u64(), b, [])
		2 => check_loop(a, b.to_f64())
		_ => check_reversed_ports((1 + a % 3).to_f64() / 8)
	}
	# Keep the original four checks for every existing corpus input.
	if (bytes.first() ?? 0) >= 4 and (bytes.first() ?? 0) < 16 {
		check_shared(a, b)
	}
	if (bytes.first() ?? 0) >= 16 and (bytes.first() ?? 0) < 32 {
		check_row(a, b)
	}
	if (bytes.first() ?? 0) >= 32 and (bytes.first() ?? 0) < 64 {
		check_merge(a, b, bytes.get(3) ?? 14)
	}
	if (bytes.first() ?? 0) >= 64 and (bytes.first() ?? 0) < 128 {
		check_guides(a, b)
	}
	if (bytes.first() ?? 0) >= 128 and (bytes.first() ?? 0) < 192 {
		check_opposite_ports(a, 2 + (b % 10).to_u64(), (1 + ((bytes.get(3) ?? 0) % 48)).to_f64() / 4)
	}
	if (bytes.first() ?? 0) >= 192 {
		check_walls(a, bytes.drop_first(2))
	}
	if (bytes.first() ?? 0) % 16 == 5 {
		check_staircase(a, b, bytes.drop_first(3))
		if a >= 128 {
			check_peaks(a, 2 + (b % 7).to_u64())
		}
	}
	if (bytes.first() ?? 0) % 16 == 6 {
		check_exchange({ left: 3 + a % 4, right: 3 + b % 4, gap: 1 + (bytes.get(3) ?? 0) % 3 })
		check_uncross({ flags: a, extra: b, offset: bytes.get(3) ?? 0 })
		check_inversion(a, b)
		check_facing(a, b)
		check_wall_limits(bytes.drop_first(1))
		check_turn_order(if (a % 2 == 0) permutations else four_permutations, b.to_u64(), a // 2)
	}
	if (bytes.first() ?? 0) % 16 == 7 {
		check_chain_gap({
			i: a,
			j: b,
			k: bytes.get(3) ?? 0,
			spare: bytes.get(4) ?? 2,
			flags: (bytes.first() ?? 0) // 16,
		})
	}
	if (bytes.first() ?? 0) % 16 == 8 {
		check_branch(a, b, bytes.get(3) ?? 32)
	}
	if (bytes.first() ?? 0) % 16 == 9 {
		check_opening(a, b, bytes.get(3) ?? 0)
	}
	if (bytes.first() ?? 0) % 16 == 10 {
		check_approaches(a, b, bytes.get(3) ?? 10, bytes.get(4) ?? 80)
		check_span_clearance(a, b)
	}
	if (bytes.first() ?? 0) % 16 == 11 {
		check_return(2 + (a % 8).to_u64(), b, (1 + (bytes.get(3) ?? 0).to_f64()) / 4)
	}
	if (bytes.first() ?? 0) % 16 == 12 {
		n = 2 + (a % 7).to_u64()
		var $order = List.repeat({}, n).map_with_index(|_, i| i)
		for i in 1..<n {
			j = (bytes.get(i + 1) ?? 0).to_u64() % (i + 1)
			x = $order.get(i) ?? crash "missing port"
			y = $order.get(j) ?? crash "missing port"
			$order = ($order.set(i, y) ?? []).set(j, x) ?? []
		}
		check_channel($order, b % 2 == 0, b % 4 >= 2)
	}
	# Arbitrary edge order and unequal spaces between port rows.
	if (bytes.first() ?? 0) % 16 == 13 and bytes.len() >= 7 {
		n = ((bytes.len() - 1) // 2).min(12)
		rows = bytes.drop_first(1).take_first(2 * n).map(|v| v.to_f64() / 3)
		near = rows.take_first(n)
		far = rows.drop_first(n)
		var $distinct = True
		for i in 0..<n {
			a_row = near.get(i) ?? crash "missing start"
			b_row = far.get(i) ?? crash "missing finish"
			if a_row == b_row or near.take_first(i).contains(a_row) or far.take_first(i).contains(b_row) {
				$distinct = False
			}
		}
		if $distinct {
			_ = check_turns(near, far)
		}
	}
	if (bytes.first() ?? 0) % 16 == 14 {
		check_contacts({ flags: a, size: 2 + (b % 11).to_u64(), left: bytes.get(3) ?? 0, right: bytes.get(4) ?? 10 })
	}
	if (bytes.first() ?? 0) % 16 == 15 {
		spans = bytes.drop_first(2).take_first(16).map(
			|v| {
				low = ((v // 8) % 8).to_f64()
				{ line: (v % 8).to_u64(), low, high: low + (v // 64).to_f64() }
			},
		)
		settings = { count: 8, gap: (a % 7).to_f64() / 2 }
		check_neighbors(spans, settings)
		check_push(spans, settings, a, bytes.drop_first(2))
	}
	Fuzz.keep
}

# Pin both ends of four gaps. The first movable track requests
# one unit to the right. Reflection makes the request point left.
check_chain_gap : { i : U8, j : U8, k : U8, spare : U8, flags : U8 } -> {}
check_chain_gap = |{ i, j, k, spare, flags }| {
	a = (1 + i % 6).to_f64()
	b = (1 + j % 6).to_f64()
	c = (1 + k % 6).to_f64()
	last = a + b + c + 6 + (1 + spare % 16).to_f64()
	tracks = [0.F64, a, a + b, a + b + c, last].map_with_index(
		|value, t| {
			fixed = t == 0 or t == 4
			{
				value,
				low: if (fixed) value else 0.F64,
				high: if (fixed) value else last,
				goal: if (t == 1) value + 1 else value,
				wall: False,
			}
		},
	)
	links = [{ a: 0.U64, b: 1.U64 }, { a: 1, b: 2 }, { a: 2, b: 3 }, { a: 3, b: 4 }]
	reflected = flags % 2 == 1
	input = if reflected {
		tracks.rev().map(|t| { ..t, value: -t.value, low: -t.high, high: -t.low, goal: -t.goal })
	} else tracks
	order = if (flags // 2 % 2 == 1) links.rev() else links
	spacing = { obstacle_gap: 8.F64, edge_gap: 6.F64 }
	coverage = if flags // 4 % 2 == 0 {
		All
	} else {
		spans = input.map_with_index(|_, line| { line, low: 0.F64, high: 10.F64 })
		Spans(spans)
	}
	result = RouteSeparation.solve(
		input,
		{
			pairs: order,
			spacing,
			coverage,
		},
	)
	positions = if (reflected) result.rev().map(|x| -x) else result
	(x, y, z) = match positions {
		[lo, first, second, third, hi] if lo == 0 and hi == last => (first, second, third)
		_ => crash "missing track or moved endpoint in ${Str.inspect({ input, result })}"
	}
	if !(x >= a + 1 and y - x >= b and z - y >= c and last - z >= 6) {
		crash "chain lost the arrow request or a required gap in ${Str.inspect({ input, result })}"
	}

	# Reserve six for the last gap. A minimum g fits in the rest iff
	# max(a+1,g) + max(b,g) + max(c,g) <= room. The three bounds
	# correspond to raising all three gaps, the two smallest, or one.
	room = last - 6
	largest = (a + 1).max(b).max(c)
	two_largest = a + 1 + b + c - (a + 1).min(b).min(c)
	best = (6.F64).min(room / 3).min((room - largest) / 2).min(room - two_largest)
	actual = (6.F64).min(x).min(y - x).min(z - y)
	if (actual - best).abs() > 0.000001 {
		crash "chain missed the largest minimum gap in ${Str.inspect({ input, result, actual, best })}"
	}
	{}
}

## Six choices for each of three gaps and sixteen amounts of spare room.
expect {
	for i in 0.U8..<6 {
		for j in 0.U8..<6 {
			for k in 0.U8..<6 {
				for spare in 0.U8..<16 {
					check_chain_gap({
						i,
						j,
						k,
						spare,
						flags: 0,
					})
					check_chain_gap({
						i,
						j,
						k,
						spare,
						flags: 7,
					})
				}
			}
		}
	}
	True
}

# Compare the sparse constraints against every nearby pair in
# reverse order. Use exactly representable distances so the two
# scans must agree on every coordinate, even behind a hidden wall.
check_push : List(RouteNeighbors.Span), { count : U64, gap : F64 }, U8, List(U8) -> {}
check_push = |spans, settings, flags, choices| {
	tracks = List.repeat({}, settings.count).map_with_index(
		|_, i| {
			value = i.to_f64() * 5
			v = choices.get(i) ?? 0
			wall = v % 8 == 7
			move = if (wall) 0.F64 else (1 + v % 12).to_f64()
			goal = if (v % 3 == 0) value else if (v % 3 == 1) value + move else value - move
			{ value, low: value - move, high: value + move, goal, wall }
		},
	)
	spacing = { obstacle_gap: (flags // 8).to_f64(), edge_gap: (1 + flags % 7).to_f64() }
	var $all = []
	for x in spans {
		for y in spans {
			if x.line < y.line and x.low.max(y.low) - x.high.min(y.high) <= settings.gap {
				$all = $all.append({ a: x.line, b: y.line })
			}
		}
	}
	sparse = RouteNeighbors.pairs(spans, settings)
	out = RouteSeparation.solve(
		tracks,
		{
			pairs: sparse,
			spacing,
			coverage: All,
		},
	)
	if out.len() != tracks.len() or out != RouteSeparation.solve(
		tracks,
		{
			pairs: $all.rev(),
			spacing,
			coverage: All,
		},
	) {
		crash "sparse constraints changed the solution"
	}
	for pair in $all {
		a = tracks.get(pair.a) ?? crash "missing track"
		b = tracks.get(pair.b) ?? crash "missing track"
		x = out.get(pair.a) ?? crash "missing position"
		y = out.get(pair.b) ?? crash "missing position"
		gap = if (a.wall or b.wall) spacing.obstacle_gap else spacing.edge_gap
		if x >= y or y - x < (b.value - a.value).min(gap) {
			crash "propagation lost a required gap"
		}
	}
	{}
}

# Enumerate every nearby pair directly. The sparse result may omit a
# pair only when a path of increasing line indices connects its ends.
check_neighbors : List(RouteNeighbors.Span), { count : U64, gap : F64 } -> {}
check_neighbors = |spans, settings| {
	check_relation(spans, { settings, relation: Interior })
	check_relation(spans, { settings, relation: Nearby })
}

check_relation = |spans, { settings, relation }| {
	strict = relation == Interior
	pairs = || if (strict) RouteNeighbors.overlapping(spans, settings.count) else RouteNeighbors.pairs(spans, settings)
	result = pairs()
	if result.len() > 2 * spans.len() or result != pairs() {
		crash "unstable or oversized neighbor list"
	}
	var $near = []
	for x in spans {
		for y in spans {
			distance = x.low.max(y.low) - x.high.min(y.high)
			if x.line < y.line and (if (strict) distance < 0 else distance <= settings.gap) {
				$near = $near.append({ a: x.line, b: y.line })
			}
		}
	}
	for pair in result {
		if !$near.contains(pair) {
			crash "neighbor pair has no nearby spans"
		}
	}
	for source in 0..<settings.count {
		var $reached = [source]
		for line in source..<settings.count {
			if $reached.contains(line) {
				for pair in result {
					if pair.a == line {
						$reached = $reached.append(pair.b)
					}
				}
			}
		}
		for pair in $near {
			if pair.a == source and !$reached.contains(pair.b) {
				crash "missing increasing path between nearby spans"
			}
		}
	}
}

## A second span keeps the middle line active when the first ends.
## Its new span reaches the last point only with a one-unit gap.
expect {
	spans = [
		{ line: 2, low: 3, high: 3 },
		{ line: 1, low: 0, high: 1 },
		{ line: 3, low: 5, high: 5 },
		{ line: 0, low: 0, high: 3 },
		{ line: 1, low: 1, high: 4 },
	]
	check_neighbors([], { count: 0, gap: 0 })
	check_neighbors(spans, { count: 4, gap: 0 })
	check_neighbors(spans.rev(), { count: 4, gap: 1 })
	True
}

## fuzz regression: multiplying the step by eleven puts the last
## track a fraction beyond the upper wall.
expect {
	check_contacts({ flags: 185, size: 12, left: 254, right: 1 })
	True
}

simplify_steps : List(Geom.Point) -> List(Geom.Point)
simplify_steps = |raw| {
	var $out = []
	for p in raw {
		if $out.last() != Ok(p) {
			if $out.len() >= 2 {
				q = $out.last() ?? crash "missing last point"
				r = $out.get($out.len() - 2) ?? crash "missing previous point"
				if (p.x == q.x and q.x == r.x) or (p.y == q.y and q.y == r.y) {
					$out = $out.drop_last(1)
				}
			}
			$out = $out.append(p)
		}
	}
	$out
}

# Rebuild the entire path after each accepted move and start
# again at the first bend. Vary which corners are unavailable
# so the local scan must reconsider previously blocked windows.
check_staircase : U8, U8, List(U8) -> {}
check_staircase = |flags, size, lengths| {
	var $points = [Geom.point(0, 0)]
	zigzag = flags % 64 >= 32
	narrow = zigzag and flags % 128 >= 64
	count = if (zigzag) 5 + 2 * (size % 12).to_u64() else 4 + (size % 24).to_u64()
	for i in 0..<count {
		last = $points.last() ?? crash "missing starting point"
		code = lengths.get(i) ?? flags
		magnitude = 1 + code.to_f64() % 32
		step = if zigzag and i % 2 == 0 {
			if (narrow) magnitude else 17 + magnitude
		} else if zigzag and code % 64 >= 32 {
			-magnitude
		} else magnitude
		horizontal = i % 2 == (flags % 2).to_u64()
		dx = if (flags % 4 < 2) step else -step
		dy = if (flags % 8 < 4) step else -step
		$points = $points.append(if (horizontal) Geom.point(last.x + dx, last.y) else Geom.point(last.x, last.y + dy))
	}
	points = $points
	clear = |a, turn, b| {
		key = if (narrow) turn.x + turn.y else a.x + turn.y + b.x
		key.abs() % 5 != (flags % 5).to_f64()
	}
	compare_scan(points, clear)
}

# Alternating cancellations at two separated peaks release a split
# at the other peak. Vary the number and orientation of the steps.
check_peaks : U8, U64 -> {}
check_peaks = |flags, size| {
	p = |x, y| if (flags % 2 == 0) Geom.point(x, y) else Geom.point(y, -x)
	var $points = [p(0, 0)]
	for k in 0.U64..<(2 + (flags % 3).to_u64()) {
		x = 32 * (k + 1).to_f64()
		for i in 0..<(2 * size) {
			level = (i.min(2 * size - i)).to_f64()
			y = if (flags % 4 < 2) 32.F64 else -32.F64
			column = x + i.to_f64()
			$points = $points.append(p(column, y * level)).append(p(column, y * (if (i < size) level + 1 else level - 1)))
		}
	}
	compare_scan($points.append(p(192, 0)), |a, b, c| a == b or b == c)
}

compare_scan : List(Geom.Point), (Geom.Point, Geom.Point, Geom.Point -> Bool) -> {}
compare_scan = |points, clear| {
	var $expected = points
	for _ in 0..<points.len() {
		ps = $expected
		at = |i| ps.get(i) ?? crash "missing reference point"
		var $changed = False
		for j in 1..<(ps.len() - 2) {
			if (at(j).x - at(j + 1).x).abs() + (at(j).y - at(j + 1).y).abs() < 18 {
				for start in [j - 1, if (j > 1) j - 2 else ps.len()] {
					if start + 4 < ps.len() {
						# A split in any of these four legs would either
						# break the jog or turn the moved leg diagonal.
						vertical = |k| at(k).x == at(k + 1).x
						alternating = vertical(start) != vertical(start + 1) and vertical(start + 1) != vertical(start + 2) and vertical(start + 2) != vertical(start + 3)
						a = at(start)
						b = at(start + 4)
						turn = if (at(start + 1).x == a.x) Geom.point(a.x, b.y) else Geom.point(b.x, a.y)
						if alternating and clear(a, turn, b) {
							# Rebuild and simplify independently of the scan.
							raw = if start == j - 1 {
								ps.take_first(j + 1).append(turn).concat(ps.drop_first(j + 3))
							} else {
								ps.take_first(j - 1).append(turn).concat(ps.drop_first(j + 1))
							}
							$expected = simplify_steps(raw)
							$changed = True
							break
						}
					}
				}
			}
			if $changed {
				break
			}
		}
		if !$changed {
			break
		}
	}
	if !RouteStaircase.eligible(points) or RouteStaircase.reduce(points, 18, clear) != $expected {
		crash "local jog scan differs from restarting the scan"
	}
	{}
}

expect {
	for flags in 0.U8..<32 {
		check_peaks(flags, 4)
		check_staircase(flags, 19, [4, 2, 28, 16, 11, 6])
		check_staircase(flags + 96, 3, [31, 19, 7, 51, 10, 19, 7, 51, 10, 19, 7])
		check_staircase(flags + 32, 6, [1, 3, 2, 35, 4, 7, 5, 39, 6])
	}
	True
}

# A's exit crosses B's turn and B's entrance crosses A's turn.
# Swapping their track order removes both crossings. Any placement
# between the ports with that order keeps the original path lengths.
check_uncross : { flags : U8, extra : U8, offset : U8 } -> {}
check_uncross = |{ flags, extra, offset }| {
	transpose = flags % 2 == 1
	sx = if (flags % 4 < 2) 1.F64 else -1.F64
	sy = if (flags % 8 < 4) 1.F64 else -1.F64
	point = |{ x, y }| if (transpose) Geom.point(sy * y, sx * x) else Geom.point(sx * x, sy * y)
	width = 60 + extra.to_f64() / 2
	step = 20 + offset.to_f64() / 4
	track = 20 + extra.to_f64() / 8
	path = |{ row, x }| Polyline([
		point({ x: 0, y: row }),
		point({ x, y: row }),
		point({ x, y: row + 2 * step }),
		point({ x: width, y: row + 2 * step }),
	])
	a = path({ row: 0, x: track })
	b = path({ row: step, x: width - track })
	swap = flags % 16 >= 8
	before = if (swap) [b, a] else [a, b]
	input = {
		positions: [
			point({ x: -5, y: 0 }),
			point({ x: -5, y: step }),
			point({ x: width + 5, y: 2 * step }),
			point({ x: width + 5, y: 3 * step }),
		],
		nodes: List.repeat({ width: 10, height: 10 }, 4),
		spacing: { obstacle_gap: 8, edge_gap: 6 },
	}
	after = RouteUncross.place(before, input)
	if Metrics.crossings(before) != 2 or Metrics.crossings(after) != 0 or after.len() != 2 or after != RouteUncross.place(before, input) {
		crash "expected a repeatable placement without either crossing"
	}
	turn = |row| {
		index = if ((row == 0) == swap) 1.U64 else 0
		route = after.get(index) ?? crash "missing route"
		bend = points_of(route).get(1) ?? crash "missing turn"
		x = sx * (if (transpose) bend.y else bend.x)
		if x < 14 or width - x < 14 or route != path({ row, x }) {
			crash "uncrossing changed a port, row, clearance or path length"
		}
		x
	}
	if turn(0) - turn(step) < 6 {
		crash "uncrossing left the staggered turns too close"
	}
	# At equal inner rows the two legs run together. Their outer
	# rows determine whether separating them reveals a crossing.
	for row in [step / 2, 2 * step] {
		leg = |x, from, to| Polyline([point({ x: 0, y: from }), point({ x, y: from }), point({ x, y: to }), point({ x: width, y: to })])
		u = leg(track, 0, step)
		v = leg(width - track, step, row)
		orders = if (swap) [v, u] else [u, v]
		resolved = RouteUncross.place(orders, { positions: [], nodes: [], spacing: input.spacing })
		column = |i| {
			turn_point = points_of(resolved.get(i) ?? crash "missing path").get(1) ?? crash "missing turn"
			sx * (if (transpose) turn_point.y else turn_point.x)
		}
		if (if (swap) column(1) - column(0) else column(0) - column(1)) < 6 or Metrics.crossings(resolved) != (if (row < step) 1 else 0) {
			crash "terminal legs shared a track or crossed unnecessarily"
		}
	}
	# Opposite ports share both rows. A single extra change of
	# column should expose one crossing, even when the original
	# turns coincide. A third route through the strip blocks it.
	dogleg = |x, start, end| {
		ps = [point({ x: 0, y: start }), point({ x, y: start }), point({ x, y: end }), point({ x: width, y: end })]
		Polyline(if (flags % 32 >= 16) ps.rev() else ps)
	}
	back = dogleg(if (flags % 64 >= 32) track else width - track, step, 0)
	cycle = [dogleg(track, 0, step), back]
	original = if (swap) cycle.rev() else cycle
	strip_scene = { nodes: [], positions: [], spacing: input.spacing }
	open = RouteUncross.place(original, strip_scene)
	if Metrics.bends(open) != 6 or Metrics.crossings(open) != 1 or open != RouteUncross.place(original, strip_scene) {
		crash "a clear strip needs one crossing and six bends"
	}
	for i in 0.U64..<2 {
		from = points_of(original.get(i) ?? crash "missing input")
		to = points_of(open.get(i) ?? crash "missing result")
		if from.first() != to.first() or from.last() != to.last() {
			crash "changed a channel port"
		}
	}
	occupied = original.append(Polyline([point({ x: 0, y: step / 2 }), point({ x: width, y: step / 2 })]))
	if RouteUncross.place(occupied, strip_scene) != occupied {
		crash "moved into an occupied strip"
	}
	# Two paths leave and return to the same side. The pair has
	# less than the requested spacing. Trading the existing tracks
	# preserves the gap and the sum of the two path lengths.
	detour = |{ row, x }| {
		end = 3 * step - row
		Polyline([point({ x: 0, y: row }), point({ x, y: row }), point({ x, y: end }), point({ x: 0, y: end })])
	}
	pair = |outer, inner| {
		u = detour({ row: 0, x: outer })
		v = detour({ row: step, x: inner })
		if (swap) [v, u] else [u, v]
	}
	nested = pair(track, track + 6)
	expected = pair(track + 6, track)
	space = { positions: [], nodes: [], spacing: { obstacle_gap: 8, edge_gap: 12 } }
	if Metrics.crossings(nested) != 2 or Metrics.crossings(expected) != 0 or RouteUncross.place(nested, space) != expected or RouteUncross.place(expected, space) != expected {
		crash "the longer span belongs outside the shorter one"
	}
	# One rising turn exits on the entry row of the final falling
	# turn. Each falling turn must precede the next to avoid crossing
	# it twice. The first turn must therefore move behind all k of
	# them. At width 14 + 6k + 14 the new columns are unique.
	k = 2.U64 + (extra % 8).to_u64()
	span = 6 * k.to_f64()
	strip = |end, rotated| {
		leg_at = |start, finish, x, right| {
			ps = [point({ x: 12, y: start }), point({ x, y: start }), point({ x, y: finish }), point({ x: right, y: finish })]
			Polyline(if (flags % 32 >= 16) ps.rev() else ps)
		}
		high = 3 * k.to_f64() * step
		first = leg_at(-step, high, if (rotated) 26 + span else 30, end)
		rest = List.repeat({}, k).map_with_index(
			|_, i| {
				row = i.to_f64() * step
				x = (if (rotated) 26 else 36) + 6 * i.to_f64()
				leg_at(high - (k - i - 1).to_f64() * step, row, x, 160)
			},
		)
		paths = [first].concat(rest)
		if (swap) paths.rev() else paths
	}
	narrow = { ..space, spacing: input.spacing }
	blocked = strip(39 + span, False)
	if RouteUncross.place(blocked, narrow) != blocked or RouteUncross.place(strip(40 + span, False), narrow) != strip(40 + span, True) {
		crash "shared row violated the tight order for ${Str.inspect({ k, flags })}"
	}

	# A wall near an end of the outer leg can block the exchange
	# without meeting the shorter span.
	wall = { ..space, positions: [point({ x: track + 6, y: 0 })], nodes: [{ width: 4, height: 4 }] }
	if RouteUncross.place(nested, wall) != nested {
		crash "the outer detour crossed a wall"
	}
	{}
}

## Reflect both axes, transpose the drawing and vary the edge order.
expect {
	for flags in 0.U8..<64 {
		check_uncross({ flags, extra: 80, offset: 0 })
		check_uncross({ flags, extra: 87, offset: 0 })
	}
	True
}

# Two interleaved turns can exchange their order only if both
# terminal legs keep their lengths up to the requested approach
# and the two tracks keep their old gap up to the requested gap.
# Rounding both coordinates down preserves every integer bound
# and difference, so enumerating whole units decides feasibility.
check_exchange : { left : U8, right : U8, gap : U8 } -> {}
check_exchange = |{ left, right, gap }| {
	width = left + gap + right
	w = width.to_f64()
	a = left.to_f64()
	b = a + gap.to_f64()
	fits = |old, new| new >= old.min(5) and w - new >= (w - old).min(5)
	allowed = |x, y| fits(a, x) and fits(b, y) and x - y >= (b - a).min(2)
	var $best_gap = 0.F64
	for i in 3.U8..=(width - 3) {
		for j in 3.U8..<i {
			if allowed(i.to_f64(), j.to_f64()) {
				$best_gap = $best_gap.max((i - j).to_f64().min(2))
			}
		}
	}
	p = Geom.point
	path = |row, x| Polyline([p(0, row), p(x, row), p(x, row + 16), p(w, row + 16)])
	before = [path(0, a), path(8, b)]
	after = RouteUncross.place(
		before,
		{
			positions: [p(-1, 4), p(w + 1, 20)],
			nodes: List.repeat({ width: 2, height: 12 }, 2),
			spacing: { obstacle_gap: 3, edge_gap: 2 },
		},
	)
	if $best_gap > 0 {
		track = |i| (points_of(after.get(i) ?? crash "missing route").get(1) ?? crash "missing turn").x
		x = track(0)
		y = track(1)
		if !allowed(x, y) or x - y < $best_gap or after != [path(0, x), path(8, y)] or Metrics.crossings(after) != 0 {
			crash "missed a feasible exchange in ${Str.inspect({ before, after })}"
		}
	} else if after != before {
		crash "moved turns without enough room to exchange"
	}
	{}
}

expect {
	for left in 3.U8..=6 {
		for right in 3.U8..=6 {
			for gap in 1.U8..=3 {
				check_exchange({ left, right, gap })
			}
		}
	}
	True
}

# Touching middle spans form a chain with a forced track order.
# The sum of its consecutive gaps cannot exceed the aperture.
check_contacts : { flags : U8, size : U64, left : U8, right : U8 } -> {}
check_contacts = |{ flags, size, left, right }| {
	vertical = flags % 2 == 0
	sign = if (flags % 4 < 2) 1.F64 else -1.F64
	point = |{ along, track }| if (vertical) Geom.point(sign * track, along) else Geom.point(along, sign * track)
	at = |p| sign * (if (vertical) p.x else p.y)
	lo = 0 - left.to_f64() / 4
	hi = right.to_f64() / 4
	order = List.repeat({}, size).map_with_index(|_, i| (i + flags.to_u64()) % size)
	paths = order.map(
		|index| {
			x = index.to_f64() * 32
			ps = [point({ along: x, track: 128 }), point({ along: x, track: 0 }), point({ along: x + 32, track: 0 }), point({ along: x + 32, track: -128 })]
			Polyline(if (flags % 8 < 4) ps else ps.rev())
		},
	)
	input = {
		positions: [point({ along: -40, track: lo - 10 }), point({ along: -40, track: hi + 10 })],
		nodes: List.repeat({ width: 4, height: 4 }, 2),
		spacing: { obstacle_gap: 8, edge_gap: 6 },
		ties: { x: True, y: True },
	}
	after = RouteApproach.space(paths, input)
	if after != RouteApproach.space(paths, input) or after.len() != size or Metrics.crossings(after) != 0 or Metrics.bends(after) != 2 * size {
		crash "separating corners changed the path structure"
	}
	var $tracks = List.repeat(0.F64, size)
	for i in 0..<size {
		old = points_of(paths.get(i) ?? crash "missing original path")
		new = points_of(after.get(i) ?? crash "missing moved path")
		if new.len() != 4 or old.first() != new.first() or old.last() != new.last() {
			crash "separating corners changed the ports"
		}
		value = at(new.get(1) ?? crash "missing track")
		if value != at(new.get(2) ?? crash "missing turn") or value < lo or value > hi {
			crash "track left the available opening"
		}
		$tracks = $tracks.set(order.get(i) ?? crash "missing rank", value) ?? []
	}
	expected = ((hi - lo) / (size - 1).to_f64()).min(6)
	for i in 1..<size {
		gap = ($tracks.get(i) ?? crash "missing successor") - ($tracks.get(i - 1) ?? crash "missing predecessor")
		if (gap - expected).abs() > 1e-9 {
			crash "corner order or separation missed the bound"
		}
	}
	{}
}

expect {
	for flags in 0.U8..<8 {
		check_contacts({ flags, size: 7, left: 0, right: 10 })
		check_contacts({ flags, size: 4, left: 96, right: 96 })
		check_contacts({ flags, size: 3, left: 0, right: 0 })
	}
	True
}

# A branch root sits off center in its group. With one crossing on
# the facing side, every turn can happen outside the group. Measure in
# a common frame from the outside node toward the root.
check_branch : U8, U8, U8 -> {}
check_branch = |flags, position, spacing| {
	(start, end) = match flags % 4 {
		0 => (Bottom, Top)
		1 => (Top, Bottom)
		2 => (Right, Left)
		_ => (Left, Right)
	}
	reverse = flags // 4 % 2 == 1
	vertical = flags % 4 < 2
	sign = if (flags % 2 == 0) 1.F64 else -1.F64
	point = |across, along| if (vertical) Geom.point(across, sign * along) else Geom.point(sign * along, across)
	size = |w, h| if (vertical) { width: w, height: h } else { width: h, height: w }
	width = 128 + (flags // 8).to_f64()
	inset = 16 + spacing.to_f64() / 4
	near = 72 + (position % 32).to_f64()
	depth = inset + 48
	corner = point(0, if (sign > 0) near else near + depth)
	box = size(width, depth)
	inside = 32 + (position % 65).to_f64()
	outside = if (position < 128) 20.F64 else 108
	edge = if (reverse) { from: 1, to: 0 } else { from: 0, to: 1 }
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat(size(40, 20), 2), edges: [edge] },
		positions: [point(outside, 0), point(inside, near + inset + 10)],
		groups: [{ rect: { x: corner.x, y: corner.y, width: box.width, height: box.height }, parent: Root }],
		memberships: [{ node: 1, group: 0 }],
		attachments: [
			{ edge: 0, endpoint: if (reverse) To else From, attachment: On(start) },
			{ edge: 0, endpoint: if (reverse) From else To, attachment: On(end) },
		],
		group_attachments: [{ edge: 0, group: 0, attachment: On(end) }],
	}
	result = match Route.layout(input, Route.default_settings) {
		Ok(value) => value
		Err(problems) => crash "branch rejected ${Str.inspect(problems)}"
	}
	ends = result.attachments.first() ?? crash "missing branch ports"
	(outer, inner) = if (reverse) (ends.to, ends.from) else (ends.from, ends.to)
	path = points_of(result.layout.routes.first() ?? crash "missing branch")
	across = |p| if (vertical) p.x else p.y
	along = |p| sign * if (vertical) p.y else p.x
	match result.group_crossings {
		[[crossing]] if crossing.group == 0 and crossing.side == end and crossing.point == point(across(inner.point), near) => {}
		_ => crash "misaligned branch crossing ${Str.inspect({ flags, position, spacing, ends, path, crossings: result.group_crossings })}"
	}
	points = if (reverse) path.rev() else path
	bends = if (across(outer.point) == across(inner.point)) 0.U64 else 2
	if outer.side != start or inner.side != end or points.first() != Ok(outer.point) or points.last() != Ok(inner.point) or Metrics.bends(result.layout.routes) != bends {
		crash "branch detour ${Str.inspect({ flags, position, spacing, ends, path })}"
	}
	gap = Route.default_settings.obstacle_gap
	for (a, b) in segments(points) {
		if along(a) > along(b) or (across(a) != across(b) and (along(a) < 10 + gap or along(a) > near - gap)) {
			crash "branch lost clearance ${Str.inspect({ flags, position, spacing, ends, path })}"
		}
	}
}

## fuzz regression: the crossing at 83 in a 131-unit span used to
## round down. Test that span in both directions on all four sides.
expect {
	for flags in 0..<8 {
		check_branch((flags + 24).to_u8_wrap(), 51, 0)
		check_branch(flags.to_u8_wrap(), 48, 0)
		check_branch(flags.to_u8_wrap(), 255, 255)
	}
	True
}

# A guide through a previous leg should yield to the direct route.
# Moving just one leg past the corner makes the entire path usable.
# Mandatory points must survive in both cases, even at a crossing.
check_guides : U8, U8 -> {}
check_guides = |direction, amount| {
	sign = if direction % 2 == 0 {
		1.F64
	} else {
		-1.F64
	}
	p = |x, y| if direction % 4 < 2 {
		Geom.point(sign * x, y)
	} else {
		Geom.point(y, sign * x)
	}
	# Keep every leg longer than the short jogs the router can remove.
	h = 32 + (amount.to_f64() + 1) / 4
	input = { ..Route.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }, positions: [p(0, 0), p(100, 0)] }
	draw = |i| points_of(routes_for(i).first() ?? crash "missing route")
	for x in [20.F64, 60] {
		stops = [p(40, 0), p(40, h), p(x, h), p(x, 0 - h), p(80, 0 - h), p(80, 0)]
		rules = [{ edge: 0.U64, points: stops }]
		path = [p(5, 0)].concat(stops).append(p(95, 0))
		expected = if x < 40 {
			[p(5, 0), p(95, 0)]
		} else {
			path
		}
		guided = draw({ ..input, guides: rules })
		required = draw({ ..input, waypoints: rules })
		if guided != expected or required != path {
			crash "unexpected path through ${Str.inspect({ stops, guided, required })}"
		}
	}
}

expect {
	for direction in 0..<4.U64 {
		check_guides(direction.to_u8_wrap(), 0)
		check_guides(direction.to_u8_wrap(), 255)
	}
	True
}

routes_for : Route.Input -> List(Geom.Route)
routes_for = |input| routes_with(input, Route.default_settings)

routes_with : Route.Input, Route.Settings -> List(Geom.Route)
routes_with = |input, settings| {
	result = match Route.layout(input, settings) {
		Err(problems) => crash "routes_for rejected a valid fixture ${Str.inspect(problems)}"
		Ok(first) => first
	}
	if result.layout.positions != input.positions or result.layout.routes.len() != input.graph.edges.len() {
		crash "routes_for lost source alignment"
	}
	second = match Route.layout(input, settings) {
		Err(problems) => crash "routes_for rejected on repetition ${Str.inspect(problems)}"
		Ok(again) => again
	}
	if second != result {
		crash "routes_for changed on repetition"
	}
	result.layout.routes
}

segments : List(Geom.Point) -> List((Geom.Point, Geom.Point))
segments = |points| points.drop_last(1).map2(points.drop_first(1), |a, b| (a, b))

points_of : Geom.Route -> List(Geom.Point)
points_of = |route| {
	points = match route {
		Line(a, b) => [a, b]
		Polyline(ps) => ps
		Curves(_) => crash "points_of expected an orthogonal route"
	}
	if points.len() < 2 or !points.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y)) {
		crash "points_of found missing or nonfinite geometry"
	}
	for (a, b) in segments(points) {
		if a == b or (a.x != b.x and a.y != b.y) {
			crash "points_of found an empty or diagonal segment in ${Str.inspect(points)}"
		}
	}
	points
}

# The short leg needs more room, but only a wall near the
# middle span can stop it. Check both axes and both directions.
check_span_clearance : U8, U8 -> {}
check_span_clearance = |flags, offset| {
	sign = if (flags % 2 == 0) 1.F64 else -1.F64
	p = |u, v| if (flags % 4 < 2) Geom.point(sign * u, v) else Geom.point(v, sign * u)
	gap = 6 + (flags // 4).to_f64() / 4
	near = gap - 3
	start = offset.to_f64() / 2 - 32
	wall = gap + 1
	path = |x| Polyline([p(0, 0), p(x, 0), p(x, 64), p(80, 64)])
	before = [path(near)]
	input = {
		positions: [p(wall + 1, start + 1)],
		nodes: [{ width: 2, height: 2 }],
		spacing: { obstacle_gap: gap / 2, edge_gap: gap / 2 },
		ties: { x: False, y: False },
	}
	# A wall farther away on the other axis already has its full
	# clearance even if the two coordinates become equal.
	margin = input.spacing.obstacle_gap
	expected = if (start > 64 + margin or start + 2 < 0 - margin) gap else near.max(wall - input.spacing.obstacle_gap)
	after = RouteApproach.space(before, input)
	if after != [path(expected)] or after != RouteApproach.space(before, input) {
		crash "wall proximity disagrees with approach spacing"
	}
	{}
}

expect {
	for flags in 0.U8..<4 {
		for offset in [0.U8, 48, 53, 54, 120, 198, 199, 204, 205] {
			check_span_clearance(flags, offset)
		}
	}
	True
}

## The fixed segment at 13 hides the wall at 14 throughout its span.
## With eight units of wall clearance the turn can reach 6. Swapping
## the two gaps makes the fixed segment stop it at 5 instead.
expect {
	for flags in 0.U8..<8 {
		sign = if (flags % 2 == 0) 1.F64 else -1.F64
		p = |u, v| if (flags % 4 < 2) Geom.point(sign * u, v) else Geom.point(v, sign * u)
		path = |ps| Polyline(if (flags < 4) ps else ps.rev())
		routes = |x| [path([p(0, 0), p(x, 0), p(x, 64), p(80, 64)]), path([p(13, 20), p(13, 50)])]
		for (obstacle_gap, edge_gap, limit) in [(8.F64, 2.F64, 6.F64), (2, 8, 5)] {
			input = {
				positions: [p(15, 32)],
				nodes: [{ width: 2, height: 2 }],
				spacing: { obstacle_gap, edge_gap },
				ties: { x: False, y: False },
			}
			if RouteApproach.space(routes(2), input) != routes(limit) {
				crash "approach missed the tighter clearance behind a nearby line"
			}
		}
	}
	True
}

# The first approach needs six more units. Reflect the opening,
# transpose the axes and reverse each path to test either terminal.
check_track_push : [RemoteWall, Open, Limited] -> Bool
check_track_push = |scene| {
	for flags in 0.U8..<8 {
		sign = if (flags % 2 == 0) 1.F64 else -1.F64
		p = |u, v| if (flags % 4 < 2) Geom.point(sign * u, v) else Geom.point(v, sign * u)
		path = |ps| Polyline(if (flags < 4) ps else ps.rev())
		first = |x| path([p(0, 0), p(x, 0), p(x, 64), p(80, 64)])
		pair = |x, stop| [first(x), path([p(-20, -16), p(x + 6, -16), p(x + 6, 48), p(stop, 48)])]
		input = { positions: [], nodes: [], spacing: { obstacle_gap: 8.F64, edge_gap: 6.F64 }, ties: { x: False, y: False } }
		ok = match scene {
			RemoteWall => {
				box = { ..input, positions: [p(7, 96)], nodes: [{ width: 2, height: 2 }] }
				RouteApproach.space([first(8)], box) == [first(14)]
			}
			Open => RouteApproach.space(pair(8, 80), input) == pair(14, 80)
			Limited => RouteApproach.space(pair(8, 30), input) == pair(10, 30)
		}
		if !ok {
			return False
		}
	}
	True
}

## The wall shares the turn coordinate but ends outside its span.
expect check_track_push(RemoteWall)

## A free neighboring track at the minimum gap moves with the turn.
expect check_track_push(Open)

## The second track must stop at 16 to leave 14 units before its port
## at 30. The first track can therefore move only as far as 10.
expect check_track_push(Limited)

# A four-bend route shares a turn coordinate with a two-bend route.
# Compare nearby spans directly. Each terminal leg must keep its
# combined clearance even if another span lies between its ends.
check_approaches : U8, U8, U8, U8 -> {}
check_approaches = |flags, offsets, spacing, wall| {
	sign = if (flags % 2 == 0) 1.F64 else -1.F64
	p = |u, v| if (flags % 4 < 2) Geom.point(sign * u, v) else Geom.point(v, sign * u)
	width = 36 + (flags // 4).to_f64()
	a = 1 + (offsets % 16).to_f64()
	b = width - 1 - (offsets // 16).to_f64()
	gap = 4 + (spacing % 64).to_f64() / 4
	side = (wall % 128).to_f64()
	before = [
		Polyline([p(0, 0), p(a, 0), p(a, 20), p(width, 20)]),
		Polyline([p(width, 10), p(b, 10), p(b, -20), p(a, -20), p(a, -40), p(0, -40)]),
	]
	# Both sides of the box cover the full extent of both routes.
	obstacle_gap = match spacing // 64 {
		1 => gap / 4
		2 => 3 * gap / 4
		_ => gap / 2
	}
	edge_gap = gap - obstacle_gap
	box = if (flags % 4 < 2) { width: 4.F64, height: 124.F64 } else { width: 124.F64, height: 4.F64 }
	space = || RouteApproach.space(before, { positions: [p(side + 2, -10)], nodes: [box], spacing: { obstacle_gap, edge_gap }, ties: { x: True, y: True } })
	after = space()
	if after != space() or after.len() != before.len() or Metrics.bends(after) != Metrics.bends(before) {
		crash "approach spacing changed on repetition or lost a bend"
	}
	along = |q| sign * (if (flags % 4 < 2) q.x else q.y)
	across = |q| if (flags % 4 < 2) q.y else q.x
	length = |ps| segments(ps).fold(0.F64, |sum, (u, v)| sum + (u.x - v.x).abs() + (u.y - v.y).abs())
	kept = |x, y, u, v, limit| if x < y {
		v - u >= (y - x).min(limit)
	} else if x > y {
		u - v >= (x - y).min(limit)
	} else u == v
	var $spans = []
	for i in 0..<before.len() {
		old = points_of(before.get(i) ?? crash "missing original route")
		new = points_of(after.get(i) ?? crash "missing spaced route")
		if old.len() != new.len() or old.first() != new.first() or old.last() != new.last() or length(old) != length(new) {
			crash "approach spacing changed a port, point count or path length"
		}
		for j in 0..<old.len() {
			start = old.get(j) ?? crash "missing original point"
			finish = old.get(j + 1) ?? start
			moved = new.get(j) ?? crash "missing spaced point"
			x = along(start)
			u = along(moved)
			if across(start) != across(moved) or !kept(x, side, u, side, obstacle_gap) or !kept(x, side + 4, u, side + 4, obstacle_gap) {
				crash "approach changed rows or lost wall clearance"
			}
			if j == 0 or j + 2 == old.len() {
				v = along(new.get(j + 1) ?? crash "missing terminal leg")
				if !kept(x, along(finish), u, v, gap) {
					crash "approach shortened a terminal leg"
				}
			}
			# A perpendicular leg contributes a point at each end.
			lo = across(start).min(across(finish))
			hi = across(start).max(across(finish))
			for other in $spans {
				if lo.max(other.lo) - hi.min(other.hi) <= edge_gap.max(obstacle_gap) and !kept(x, other.x, u, other.u, edge_gap) {
					crash "approach spacing changed order or narrowed a short edge gap"
				}
			}
			$spans = $spans.append({ x, u, lo, hi })
		}
	}
	if side >= width and width >= 2 * gap + edge_gap and a < gap and width - b < gap {
		first = points_of(after.first() ?? crash "missing spaced route")
		last = points_of(after.last() ?? crash "missing spaced route")
		if first.get(1) != Ok(p(gap, 0)) or last.get(1) != Ok(p(width - gap, 10)) {
			crash "both approaches fit in the open channel"
		}
	}
	{}
}

expect {
	for flags in 0.U64..<4 {
		check_approaches(flags.to_u8_wrap(), 0, 32, 80)
		check_approaches(flags.to_u8_wrap(), 0, 40, 80)
		check_approaches(flags.to_u8_wrap(), 0, 59, 80)
		check_approaches(flags.to_u8_wrap(), 0, 8, 1)
	}
	True
}

# Two nested shortcuts leave the same side of a row. A crossing
# count alone misses a shared track between the two bends.
check_row : U8, U8 -> {}
check_row = |direction, spacing| {
	vertical = direction % 2 == 1
	step = 110 + (spacing % 64).to_f64()
	node = if vertical {
		{ width: 30, height: 86 }
	} else {
		{ width: 86, height: 30 }
	}
	p = |i| if vertical {
		Geom.point(0, i * step)
	} else {
		Geom.point(i * step, 0)
	}
	side = if (vertical) Right else Bottom
	ends = |edge, offset| [
		{ edge, endpoint: From, attachment: Fixed({ side, offset: 1 - offset }) },
		{ edge, endpoint: To, attachment: Fixed({ side, offset }) },
	]
	routes = routes_with(
		{
			..Route.default_input,
			graph: { nodes: List.repeat(node, 5), edges: [{ from: 0, to: 2 }, { from: 0, to: 4 }] },
			positions: [p(0), p(1), p(2), p(3), p(4)],
			attachments: ends(0, 0.25).concat(ends(1, 0.375)),
		},
		{ ..Route.default_settings, obstacle_gap: 12, edge_gap: 16 },
	)
	tracks = routes.map(
		|route| match points_of(route) {
			[_, a, b, _] if (if (vertical) a.x == b.x else a.y == b.y) => if (vertical) a.x else a.y
			_ => crash "expected two bends around the row"
		},
	)
	match tracks {
		[inner, outer] if inner >= 27 and outer >= inner + 8 and Metrics.crossings(routes) == 0 => {}
		_ => crash "row shortcuts share a track or cross in ${Str.inspect(routes)}"
	}
}

expect {
	for spacing in [0.U8, 32, 63] {
		check_row(0, spacing)
		check_row(1, spacing)
	}
	True
}

# Two incoming edges meet one box. With free space between the
# layers, the default clearance and a half-gap clearance should both
# give the same balanced approaches after refinement.
check_merge : U8, U8, U8 -> {}
check_merge = |direction, clearance, spread| {
	gap = 16 + (clearance % 32).to_f64()
	offset = 32 + (spread % 64).to_f64()
	(start, end) = match direction % 4 {
		0 => (Right, Left)
		1 => (Left, Right)
		2 => (Bottom, Top)
		_ => (Top, Bottom)
	}
	horizontal = direction % 4 < 2
	sign = if (direction % 2 == 0) 1.F64 else -1.F64
	p = |x, y| if (horizontal) Geom.point(sign * x, y) else Geom.point(y, sign * x)
	along = |point| sign * if (horizontal) point.x else point.y
	node = if (horizontal) { width: 90, height: 40 } else { width: 40, height: 90 }
	edges = [{ from: 0, to: 2 }, { from: 1, to: 2 }]
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat(node, 3), edges },
		positions: [p(0, 0 - offset), p(0, offset), p(90 + 2 * gap, 0)],
		attachments: edges.map_with_index(
			|_, edge| [
				{ edge, endpoint: From, attachment: On(start) },
				{ edge, endpoint: To, attachment: On(end) },
			],
		).join(),
	}
	for settings in [Route.default_settings, { ..Route.default_settings, obstacle_gap: gap }] {
		routes = routes_with(input, settings)
		if Metrics.crossings(routes) != 0 or Metrics.bends(routes) != 4 {
			crash "check_merge expected two turns per edge and no crossings in ${Str.inspect(routes)}"
		}
		for route in routes {
			points = points_of(route)
			match points {
				[a, b, c, d] if along(b) - along(a) == gap and along(d) - along(c) == gap => {}
				_ => crash "check_merge lost terminal clearance ${gap.to_str()} in ${Str.inspect(points)}"
			}
		}
	}
}

expect {
	for direction in 0..<4.U64 {
		check_merge(direction.to_u8_wrap(), 21, 14)
	}
	True
}

# The outer nodes sit diagonally across from the junction. A route
# can miss every obstacle yet run along the face of its own node.
check_shared : U8, U8 -> {}
check_shared = |variant, clearance| {
	reversed = variant % 2 == 1
	rotated = variant % 4 >= 2
	(common, branch) = if (reversed) (From, To) else (To, From)
	p = |x, y| if (rotated) Geom.point(y, x) else Geom.point(x, y)
	node = if (rotated) { width: 48, height: 120 } else { width: 120, height: 48 }
	mode = (variant // 4) % 4
	sides = if mode == 3 {
		if (rotated) [Top, Top, Bottom] else [Left, Left, Right]
	} else {
		if (rotated) [Bottom, Left, Top] else [Right, Top, Left]
	}
	edges = [1.U64, 2, 3].map(|i| if (reversed) { from: 0, to: i } else { from: i, to: 0 })
	attachments = sides.map_with_index(
		|side, edge| {
			attachment = match mode {
				0 => Automatic
				1 => On(side)
				_ => Fixed({ side, offset: 0.25 })
			}
			{ edge, endpoint: branch, attachment }
		},
	)
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat(node, 4), edges },
		positions: [p(0, 0), p(-217, 146), p(0, 146), p(217, 146)],
		attachments,
		shared_ends: [{ edges: [0, 1, 2], endpoint: common, attachment: On(if (rotated) Right else Bottom) }],
	}
	gap = (clearance % 64).to_f64() / 4
	# With no penalty, a returning path through the middle node would
	# be just as cheap as turning at the escape point.
	penalty = if (mode == 3) 0 else Route.default_settings.shared_path_penalty
	result = match Route.layout(input, { ..Route.default_settings, obstacle_gap: gap, shared_path_penalty: penalty }) {
		Ok(value) => value
		Err(_) => crash "shared end rejected"
	}
	shared = result.shared_routes.first() ?? crash "shared trunk missing"
	for i in 0..<3.U64 {
		points = points_of(result.layout.routes.get(i) ?? crash "branch missing")
		ends = result.attachments.get(i) ?? crash "branch attachment missing"
		port = if (reversed) ends.to else ends.from
		if mode != 0 and sides.get(i) != Ok(port.side) {
			crash "shared branch ignored its requested side"
		}
		(at_node, next, at_trunk) = if reversed {
			(points.last(), points.get(points.len() - 2), points.first())
		} else {
			(points.first(), points.get(1), points.last())
		}
		adjacent = next ?? crash "branch has no stem"
		advance = match port.side {
			Right => adjacent.x - port.point.x
			Left => port.point.x - adjacent.x
			Bottom => adjacent.y - port.point.y
			Top => port.point.y - adjacent.y
		}
		if at_node != Ok(port.point) or at_trunk != Ok(shared.junction) or advance <= 0 or advance < gap {
			crash "branch lost its port, clearance or junction in ${Str.inspect({ points, port, gap })}"
		}
	}
}

expect {
	for variant in 0..<16.U64 {
		check_shared(variant.to_u8_wrap(), 32)
		check_shared(variant.to_u8_wrap(), 1)
		check_shared(variant.to_u8_wrap(), 0)
	}
	True
}

## Two fixed, facing ports with one obstacle between them. If either
## endpoint row clears the inflated box, two turns (zero on a shared row)
## achieve the Manhattan distance. Otherwise the shortest detour touches
## the nearer of the box's top and bottom and needs four turns.
check_corridor : { long : Bool, end_y : F64, center_y : F64, half_height : F64 } -> {}
check_corridor = |scene| {
	gap = Route.default_settings.obstacle_gap
	span = if scene.long {
		32000.F64
	} else {
		200
	}
	half = if scene.long {
		scene.half_height * 256
	} else {
		scene.half_height
	}
	top = scene.center_y - half - gap
	bottom = scene.center_y + half + gap
	end_y = scene.end_y
	blocked = top < end_y.min(0) and bottom > end_y.max(0)
	vertical = if blocked {
		(end_y - 2 * top).min(2 * bottom - end_y)
	} else {
		end_y.abs()
	}
	bends = if blocked {
		4
	} else if end_y == 0 {
		0
	} else {
		2
	}
	node = { width: 20, height: 20 }
	routes = routes_for({
		..Route.default_input,
		graph: {
			nodes: [node, node, { width: 20, height: half * 2 }],
			edges: [{ from: 0, to: 1 }],
		},
		positions: [Geom.point(0, 0), Geom.point(span, end_y), Geom.point(span / 2, scene.center_y)],
		attachments: [
			{ edge: 0, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) },
			{ edge: 0, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) },
		],
	})
	points = points_of(routes.first() ?? crash "check_corridor lost its edge")
	if points.first() != Ok(Geom.point(10, 0)) or points.last() != Ok(Geom.point(span - 10, end_y)) {
		crash "check_corridor moved a fixed port"
	}
	var $length = 0.F64
	for (a, b) in segments(points) {
		if a.x.min(b.x) < span / 2 + 10 + gap and a.x.max(b.x) > span / 2 - 10 - gap and a.y.min(b.y) < bottom and a.y.max(b.y) > top {
			crash "check_corridor crossed the obstacle in ${Str.inspect(points)}"
		}
		$length = $length + (b.x - a.x).abs() + (b.y - a.y).abs()
	}
	if $length != span - 20 + vertical or Metrics.bends(routes) != bends {
		crash "check_corridor expected length ${(span - 20 + vertical).to_str()} and ${bends.to_str()} bends in ${Str.inspect(points)}"
	}
	{}
}

Wall : { x : F64, top : F64, bottom : F64 }

# Each wall blocks the port row. Give the closer side 8 to 23 units
# of clearance from that row and the farther side 36 to 111. Swap
# sides at every wall. Dimensions here include the obstacle gap.
walls_for : U8, List(U8) -> List(Wall)
walls_for = |flags, heights| List.repeat({}, 2 + (flags // 8 % 3).to_u64()).map_with_index(
	|_, i| {
		value = heights.get(i) ?? 0
		near = 8 + (value % 16).to_f64()
		far = 36 + (value // 16).to_f64() * 5
		above = (i + (flags % 2).to_u64()) % 2 == 0
		{
			x: 72 * (i + 1).to_f64(),
			top: if above {
				0 - near
			} else {
				0 - far
			},
			bottom: if above {
				far
			} else {
				near
			},
		}
	},
)

# The walls have disjoint x ranges. Cross each on one clear row and
# change rows in the gaps. Any route must cross the walls in order,
# and a row change between horizontal legs costs two turns. A run
# can slide to a wall boundary or the port row without increasing
# its cost. Try every such row without using the router's grid.
wall_cost : List(Wall), F64 -> F64
wall_cost = |walls, penalty| {
	rows = walls.map(|wall| [wall.top, wall.bottom]).join()
	change = |from, to| if from == to {
		0.F64
	} else {
		(from - to).abs() + 2 * penalty
	}
	var $states = [{ y: 0.F64, cost: 0.F64 }]
	for wall in walls {
		previous = $states
		$states = rows.keep_if(|y| y <= wall.top or y >= wall.bottom).map(
			|y| {
				cost = previous.fold(F64.infinity, |best, p| best.min(p.cost + change(p.y, y)))
				{ y, cost }
			},
		)
	}
	$states.fold(F64.infinity, |best, p| best.min(p.cost + change(p.y, 0)))
}

check_walls : U8, List(U8) -> {}
check_walls = |flags, heights| {
	walls = walls_for(flags, heights)
	span = 72 * (walls.len() + 1).to_f64()
	gap = Route.default_settings.obstacle_gap
	# Generate clearances in the horizontal frame. Reflect the direction
	# and transpose both the ports and the boxes, then undo this on output.
	flip = flags // 2 % 2 == 1
	transpose = flags // 4 % 2 == 1
	sign = if flip {
		-1.F64
	} else {
		1.F64
	}
	point = |x, y| if transpose {
		Geom.point(y, sign * x)
	} else {
		Geom.point(sign * x, y)
	}
	(start, end) = if transpose {
		if flip {
			(Top, Bottom)
		} else {
			(Bottom, Top)
		}
	} else if flip {
		(Left, Right)
	} else {
		(Right, Left)
	}
	ordered = if flags // 24 % 2 == 0 {
		walls
	} else {
		walls.rev()
	}
	node = { width: 20.F64, height: 20.F64 }
	boxes = ordered.map(
		|wall| {
			h = wall.bottom - wall.top - 2 * gap
			if transpose {
				{ width: h, height: 20.F64 }
			} else {
				{ width: 20.F64, height: h }
			}
		},
	)
	centers = ordered.map(|wall| point(wall.x, (wall.top + wall.bottom) / 2))
	routes = routes_for({
		..Route.default_input,
		graph: { nodes: [node, node].concat(boxes), edges: [{ from: 0, to: 1 }] },
		positions: [point(0, 0), point(span, 0)].concat(centers),
		attachments: [
			{ edge: 0, endpoint: From, attachment: Fixed({ side: start, offset: 0.5 }) },
			{ edge: 0, endpoint: To, attachment: Fixed({ side: end, offset: 0.5 }) },
		],
	})
	points = points_of(routes.first() ?? crash "missing multi-wall route").map(
		|p| if transpose {
			Geom.point(sign * p.y, p.x)
		} else {
			Geom.point(sign * p.x, p.y)
		},
	)
	if points.first() != Ok(Geom.point(10, 0)) or points.last() != Ok(Geom.point(span - 10, 0)) {
		crash "moved multi-wall port"
	}
	var $length = 0.F64
	var $bends = 0.U64
	var $horizontal = True
	for (a, b) in segments(points) {
		for wall in walls {
			if a.x.min(b.x) < wall.x + 10 + gap and a.x.max(b.x) > wall.x - 10 - gap and a.y.min(b.y) < wall.bottom and a.y.max(b.y) > wall.top {
				crash "route through wall ${Str.inspect(wall)} in ${Str.inspect(points)}"
			}
		}
		if a.x > b.x or (a.x == b.x and (a.x < 10 + gap or a.x > span - 10 - gap)) {
			crash "multi-wall route doubles back or clips terminal clearance in ${Str.inspect(points)}"
		}
		if $horizontal != (a.y == b.y) {
			$bends = $bends + 1
			$horizontal = a.y == b.y
		}
		$length = $length + (b.x - a.x).abs() + (b.y - a.y).abs()
	}
	penalty = Route.default_settings.bend_penalty
	expected = span - 20 + wall_cost(walls, penalty)
	if $length + $bends.to_f64() * penalty != expected or Metrics.bends(routes) != $bends {
		crash "expected cost ${expected.to_str()} for ${Str.inspect(walls)}, got ${$length.to_str()} with ${$bends.to_str()} bends in ${Str.inspect(points)}"
	}
	{}
}

## Check the reference calculation against three optimal paths. A
## single detour goes 36 units out and back. The mixed path changes
## rows once, from -8 to 36. The zigzag alternates between -8 and 8.
expect {
	wall_cost(walls_for(16, [0, 0, 0, 0]), 16) == 72 + 4 * 16
		and wall_cost(walls_for(16, [240, 240, 0, 0]), 16) == 88 + 6 * 16
		and wall_cost(walls_for(16, [240, 240, 240, 240]), 16) == 64 + 10 * 16
}

## Reverse the input order of the four walls independently of rotation
## and reflection. Either side is fine when two choices cost the same.
expect {
	for orientation in 0..<8 {
		for flags in [orientation + 16, orientation + 40] {
			check_walls(flags.to_u8_wrap(), [0, 0, 0, 0])
			check_walls(flags.to_u8_wrap(), [240, 240, 0, 0])
			check_walls(flags.to_u8_wrap(), [240, 240, 240, 240])
		}
	}
	True
}

# A two-bend path goes from row a to row b on track x. When x is
# before y, only the exit of x and the entrance of y can overlap.
# Each vertical leg can cross one horizontal leg of the other path.
ChannelPath : { a : F64, b : F64, x : F64 }

pair_fits : ChannelPath, ChannelPath -> Bool
pair_fits = |p, q| {
	(first, second) = if (p.x < q.x) (p, q) else (q, p)
	if first.x == second.x {
		return first.a.max(first.b) < second.a.min(second.b) or second.a.max(second.b) < first.a.min(first.b)
	}
	if first.b == second.a {
		return False
	}
	cuts = |v, row| v.a.min(v.b) < row and row < v.a.max(v.b)
	cross_first = cuts(first, second.a)
	cross_second = cuts(second, first.b)
	inverted = (p.a < q.a) != (p.b < q.b)
	if (inverted) (cross_first != cross_second) else (!cross_first and !cross_second)
}

has_valid_pairs : List(ChannelPath) -> Bool
has_valid_pairs = |paths| {
	for i in 0..<paths.len() {
		path = paths.get(i) ?? crash "missing path"
		if !paths.take_first(i).all(|prev| pair_fits(prev, path)) {
			return False
		}
	}
	True
}

# Try all six track orders for triples. For larger fuzz inputs, test
# every pair directly. A path that fits before every other remaining
# path can go first in any solution without disturbing the others.
# Disjoint turns sharing a track can be separated in either order.
has_order : List(ChannelPath) -> Bool
has_order = |paths| {
	if paths.len() == 3 {
		return permutations.any(|order| has_valid_pairs(paths.map_with_index(|p, i| { ..p, x: (order.get(i) ?? crash "missing track").to_f64() })))
	}
	var $remaining = paths
	while !$remaining.is_empty() {
		left = $remaining
		match left.find_first(|p| left.all(|q| p.a == q.a or pair_fits({ ..p, x: 0 }, { ..q, x: 1 }))) {
			Err(_) => return False
			Ok(first) => {
				$remaining = left.keep_if(|p| p.a != first.a)
			}
		}
	}
	True
}

Span : { x : F64, low : F64, high : F64 }

# Build the full set of ordering constraints from the finished drawing.
# Every overlapping pair must stay in left-to-right order. A chain of
# h spans needs h - 1 gaps, even when some neighbors only touch at a row.
check_spacing : List(Geom.Route), F64 -> {}
check_spacing = |routes, requested| {
	var $spans = []
	for route in routes {
		pts = points_of(route)
		for (a, b) in segments(pts) {
			if a.x == b.x {
				$spans = $spans.append({ x: a.x, low: a.y.min(b.y), high: a.y.max(b.y) })
			}
		}
	}
	spans : List(Span)
	spans = $spans
	compare = |a, b| if (a < b) Before else if (a > b) After else Same
	by_row = spans.sort_with(|a, b| compare(a.low, b.low))
	var $start = 0.U64
	while $start < by_row.len() {
		var $end = $start
		var $high = (by_row.get($start) ?? crash "missing first span").high
		while $end < by_row.len() {
			span = by_row.get($end) ?? crash "missing span"
			if span.low > $high {
				break
			}
			$high = $high.max(span.high)
			$end = $end + 1
		}
		if $end > $start + 1 {
			group = by_row.drop_first($start).take_first($end - $start).sort_with(|a, b| compare(a.x, b.x))
			var $prior = []
			var $longest = 0.U64
			var $gap = F64.highest
			for span in group {
				var $length = 1.U64
				for (other, length) in $prior {
					if span.low <= other.high and other.low <= span.high {
						$length = $length.max(length + 1)
						$gap = $gap.min(span.x - other.x)
					}
				}
				$prior = $prior.append((span, $length))
				$longest = $longest.max($length)
			}
			if $longest < 2 or $gap + 1e-10 < requested.min(64 / ($longest - 1).to_f64()) {
				crash "turns missed their spacing bound"
			}
		}
		$start = $end
	}
}

# Count every contact in the final polylines. Only intersections
# strictly inside perpendicular segments can represent a crossing.
check_doglegs : List(ChannelPath), List(Geom.Route) -> {}
check_doglegs = |paths, routes| {
	var $prior = []
	var $split = False
	for i in 0..<routes.len() {
		edge = paths.get(i) ?? crash "missing input ports"
		pts = points_of(routes.get(i) ?? crash "missing dogleg")
		if pts.first() != Ok(Geom.point(0, edge.a)) or pts.last() != Ok(Geom.point(80, edge.b)) {
			crash "changed a dogleg port"
		}
		if pts.len() == 6 {
			$split = True
		} else if pts.len() != 4 {
			crash "expected two or four bends"
		}
		legs = segments(pts)
		for (a, b) in legs {
			if a.x > b.x or (a.y != b.y and ((a.y < b.y) != (edge.a < edge.b) or a.x < 8 or a.x > 72)) {
				crash "dogleg left its opening or reversed direction"
			}
		}
		for other in $prior {
			var $hits = 0.U64
			for (a, b) in legs {
				for (c, d) in other.legs {
					if a.x.max(c.x) <= b.x.min(d.x) and a.y.min(b.y).max(c.y.min(d.y)) <= a.y.max(b.y).min(c.y.max(d.y)) {
						(h, k, v, w) = if (a.y == b.y) (a, b, c, d) else (c, d, a, b)
						if !(h.y == k.y and v.x == w.x and h.x < v.x and v.x < k.x and v.y.min(w.y) < h.y and h.y < v.y.max(w.y)) {
							crash "dogleg touched or shared another segment"
						}
						$hits = $hits + 1
					}
				}
			}
			inverted = (edge.a < other.edge.a) != (edge.b < other.edge.b)
			if $hits != (if (inverted) 1 else 0) {
				crash "dogleg crossings disagree with port inversions"
			}
		}
		$prior = $prior.append({ edge, legs })
	}
	if !$split {
		crash "missing required dogleg"
	}
}

check_turns : List(F64), List(F64) -> [Doglegs, Solved]
check_turns = |near, far| {
	paths = near.map_with_index(|a, edge| { a, b: far.get(edge) ?? crash "missing far port", x: 40.F64 })
	possible = has_order(paths)
	before = match RouteChannel.predecessors(near, far) {
		Ordered(indices) => indices
		General => crash "ports on each face are distinct"
	}
	turns = paths.map_with_index(|p, edge| RouteChannel.turn(edge, p.a, p.b))
	routes = paths.map(|p| Polyline([Geom.point(0, p.a), Geom.point(p.x, p.a), Geom.point(p.x, p.b), Geom.point(80, p.b)]))
	# Request the full opening so even small components need to share tracks.
	requested = 64.F64
	match RouteChannel.place(turns, before, routes, True, { low: 8, high: 72 }, requested) {
		General => crash "distinct small port rows have room for doglegs"
		Placed(result) => {
			if result.len() != paths.len() {
				crash "lost channel turn"
			}
			check_spacing(result, requested)
			if !possible {
				check_doglegs(paths, result)
				return Doglegs
			}
			actual = result.map_with_index(
				|route, edge| {
					expected = paths.get(edge) ?? crash "unexpected edge"
					match route {
						Polyline([a, b, c, d]) if a == Geom.point(0, expected.a) and d == Geom.point(80, expected.b) and b.y == a.y and c.y == d.y and b.x == c.x and b.x >= 8 and b.x <= 72 => { ..expected, x: b.x }
						_ => crash "channel changed a port or left the opening"
					}
				},
			)
			if !has_valid_pairs(actual) {
				crash "invalid two-bend channel assignment"
			}
			Solved
		}
	}
}

permutations : List(List(U64))
permutations = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]

four_permutations : List(List(U64))
four_permutations = permutations.join_map(
	|order| [0.U64, 1, 2, 3].map(|i| order.take_first(i).append(3).concat(order.drop_first(i))),
)

# All middle spans overlap. Test every assignment of tracks to ports
# with independent segment comparisons. Only the track order matters
# because every pair of ports is farther apart than the requested gap.
check_turn_order : List(List(U64)), U64, U8 -> {}
check_turn_order = |orders, index, flags| {
	transpose = flags % 2 == 1
	sx = if (flags % 4 < 2) 1.F64 else -1.F64
	sy = if (flags % 8 < 4) 1.F64 else -1.F64
	point = |x, y| if (transpose) Geom.point(sy * y, sx * x) else Geom.point(sx * x, sy * y)
	initial = orders.get(index % orders.len()) ?? crash "missing track order"
	rows = initial.map_with_index(
		|track, i| {
			row = ((i + (flags // 8).to_u64()) % initial.len()).to_f64()
			{ a: 10 * row, b: 60 + 12 * row, x: 20 + 20 * track.to_f64() }
		},
	)
	valid = orders.keep_if(
		|order| has_valid_pairs(rows.map_with_index(|r, i| { ..r, x: (order.get(i) ?? crash "missing rank").to_f64() })),
	)
	if valid.len() != 1 {
		crash "expected a unique crossing-free order"
	}
	path = |r| Polyline([point(0, r.a), point(r.x, r.a), point(r.x, r.b), point(100, r.b)])
	before = rows.map(path)
	input = {
		positions: [point(-20, 15), point(120, 78)],
		nodes: List.repeat({ width: 40, height: 40 }, 2),
		spacing: { obstacle_gap: 8, edge_gap: 6 },
	}
	after = RouteUncross.place(before, input)
	if after.len() != before.len() or after != RouteUncross.place(before, input) {
		crash "expected one repeatable route per edge"
	}
	tracks = after.map_with_index(
		|route, i| {
			turn = points_of(route).get(1) ?? crash "missing turn"
			x = sx * (if (transpose) turn.y else turn.x)
			r = rows.get(i) ?? crash "missing ports"
			if x < 14 or x > 86 or route != path({ ..r, x }) {
				crash "joint ordering moved a port or lost clearance"
			}
			x
		},
	)
	for i in 0..<tracks.len() {
		x = tracks.get(i) ?? crash "missing track"
		if tracks.take_first(i).any(|other| (x - other).abs() < 6) {
			crash "joint ordering lost track spacing"
		}
	}
	actual = tracks.map(|x| tracks.keep_if(|other| other < x).len())
	if valid.first() != Ok(actual) {
		crash "missed the crossing-free order in ${Str.inspect({ before, after, valid, actual })}"
	}
	{}
}

expect {
	for orders in [permutations, four_permutations] {
		for index in 0..<orders.len() {
			for flags in 0.U8..<8 {
				check_turn_order(orders, index, flags)
			}
		}
	}
	True
}

## Keep the six turns of the sparse two-layer example in source order.
## The second input forces a cycle through all six turns.
expect check_turns([2, 9, 3, 1, 10, 4], [1, 7, 6, 5, 8, 10]) == Solved and check_turns([0, 1, 3, 5, 7, 9], [2, 4, 6, 8, 9, 0]) == Doglegs

## A cycle can require a split even when no two paths exchange rows.
expect check_turns([0, 1, 2, 4], [3, 4, 5, 0]) == Doglegs

## Separated inner spans can reuse a track even though they meet one
## outer span. Test each direction and a tie that forces reflection.
expect {
	check_turns([0, 1, 3], [5, 2, 4]) == Solved
		and check_turns([5, 2, 4], [0, 1, 3]) == Solved
		and check_turns([0, 1, 4, 6], [8, 2, 1, 7]) == Solved
}

## The first pair shares a high row, the second a low row. Both
## pairs fit on two tracks, with a third for the enclosing turn.
expect check_turns([3, 2, 5, 6, 0], [1, 3, 7, 5, 8]) == Solved

## Two separated triples require the exact dependency order. Neither
## triple should consume the other's tracks.
expect check_turns([0, 1, 2, 4, 5, 6, -1], [3, 2, 0, 7, 6, 4, 8]) == Solved

## An enclosing turn joins disjoint exchanges in a narrow opening.
## Reversing the gaps between rows changes which direction splits.
expect {
	for step in [1.F64, 3.F64] {
		near = [0, 1, 5, 1 + step, 7, 11, 7 + step, 13, 17, 13 + step, 19, 23, 19 + step]
		far = [24, 5, 1, 1.25 + step, 11, 7, 7.25 + step, 17, 13, 13.25 + step, 23, 19, 19.25 + step]
		if check_turns(near, far) != Doglegs {
			crash "mutual predecessors require doglegs"
		}
	}
	True
}

## Three turns have at most six distinct rows. Rank the used rows
## consecutively, label edges by near port and exclude straight routes.
expect {
	var $faces = []
	for a in 0..<4 {
		for b in (a + 1)..<5 {
			for c in (b + 1)..<6 {
				$faces = $faces.append([a.to_f64(), b.to_f64(), c.to_f64()])
			}
		}
	}
	var $with_doglegs = 0
	var $total = 0
	for near in $faces {
		for opposite in $faces {
			rows = near.concat(opposite)
			if rows.all(|r| r == 0 or rows.contains(r - 1)) {
				for order in permutations {
					far = order.map(|i| opposite.get(i) ?? crash "missing row")
					if order.all(|i| near.get(i) != far.get(i)) {
						$total = $total + 1
						match check_turns(near, far) {
							Solved => {}
							Doglegs => {
								$with_doglegs = $with_doglegs + 1
							}
						}
					}
				}
			}
		}
	}
	$total == 278 and $with_doglegs == 16
}

# Place one port per node on two parallel faces. Stagger opposite
# ports so every permutation admits a drawing without shared tracks.
# A pair whose order changes must cross exactly once in this strip.
check_channel : List(U64), Bool, Bool -> {}
check_channel = |permutation, rotated, reversed| {
	point = |x, y| if (rotated) Geom.point(y, x) else Geom.point(x, y)
	n = permutation.len()
	ids = permutation.map_with_index(|_, i| i)
	row = |i| 40 * i.to_f64()
	positions = ids.map(|i| point(0, row(i))).concat(ids.map(|i| point(80, row(i) + 20)))
	edges = permutation.map_with_index(|j, i| if (reversed) { from: n + j, to: i } else { from: i, to: n + j })
	left = if (rotated) Bottom else Right
	right = if (rotated) Top else Left
	attachments = ids.join_map(
		|edge| [
			{ edge, endpoint: From, attachment: On(if (reversed) right else left) },
			{ edge, endpoint: To, attachment: On(if (reversed) left else right) },
		],
	)
	input = { ..Route.default_input, graph: { nodes: List.repeat({ width: 12, height: 12 }, n * 2), edges }, positions, attachments }
	routes = routes_with(input, { ..Route.default_settings, max_sweeps: 0, shared_path_penalty: 0 })
	var $prior = []
	for i in 0..<n {
		j = permutation.get(i) ?? crash "missing target"
		path = points_of(routes.get(i) ?? crash "missing channel route")
		points = match path {
			[a, b, c, d] if reversed => [d, c, b, a]
			_ => path
		}
		track = match points {
			[a, b, c, d] if a == point(6, row(i)) and d == point(74, row(j) + 20) => {
				x = if (rotated) b.y else b.x
				if !(x >= 14 and x <= 66) or b != point(x, row(i)) or c != point(x, row(j) + 20) {
					crash "channel turn outside the opening"
				}
				{ x, low: row(i).min(row(j) + 20), high: row(i).max(row(j) + 20), j, points }
			}
			_ => crash "channel route changed ports or bend count"
		}
		for prev in $prior {
			if track.x == prev.x and track.low <= prev.high and prev.low <= track.high {
				crash "overlapping channel tracks"
			}
			if Metrics.crossings([Polyline(prev.points), Polyline(points)]) != (if (prev.j > j) 1 else 0) {
				crash "channel crossing disagreed with port order"
			}
		}
		$prior = $prior.append(track)
	}
	{}
}

## Exhaust all 24 port orders, including mixed turn directions.
expect {
	for order in four_permutations {
		check_channel(order, False, False)
		check_channel(order, True, True)
	}
	True
}

## In an open channel, parallel edges can all take two turns without
## crossing or sharing their middle segment. Check both axes and signs.
check_parallel : U64, U8, List(Route.AttachmentRule) -> {}
check_parallel = |count, orientation, attachments| {
	across = if orientation % 2 == 0 {
		200
	} else {
		-200
	}
	along = if orientation // 2 % 2 == 0 {
		100
	} else {
		-100
	}
	horizontal = orientation // 4 % 2 == 0
	end = if horizontal {
		Geom.point(across, along)
	} else {
		Geom.point(along, across)
	}
	routes = routes_for({
		..Route.default_input,
		graph: {
			nodes: List.repeat({ width: 20, height: 20 }, 2),
			edges: List.repeat({ from: 0, to: 1 }, count),
		},
		positions: [Geom.point(0, 0), end],
		attachments,
	})
	if Metrics.crossings(routes) != 0 {
		crash "check_parallel found an avoidable crossing in ${Str.inspect(routes)}"
	}
	for rule in attachments {
		points = points_of(routes.get(rule.edge) ?? crash "check_parallel missing fixed edge")
		match rule.attachment {
			Fixed(port) => {
				y = port.offset * 20 - 10
				endpoint_ok = match rule.endpoint {
					From => points.first() == Ok(Geom.point(10, y))
					To => points.last() == Ok(Geom.point(190, 100 + y))
				}
				if !endpoint_ok {
					crash "check_parallel moved a fixed attachment"
				}
			}
			_ => crash "check_parallel expected a fixed attachment"
		}
	}
	var $tracks = []
	for route in routes {
		points = points_of(route)
		match points {
			[_, b, _, _] => {
				track = if horizontal {
					b.x
				} else {
					b.y
				}
				length = segments(points).fold(0.F64, |sum, (p, q)| sum + (p.x - q.x).abs() + (p.y - q.y).abs())
				if Metrics.bends([route]) != 2 or length != 280 {
					crash "check_parallel found a detour in ${Str.inspect(points)}"
				}
				if $tracks.contains(track) {
					crash "check_parallel found overlapping tracks in ${Str.inspect(routes)}"
				}
				$tracks = $tracks.append(track)
			}
			_ => crash "check_parallel expected two turns in ${Str.inspect(points)}"
		}
	}
	{}
}

## Opposite ports extend past each other. Check the four bends, the
## opening, the separation of all three sets of interior segments
## and how far the final spacing pass can extend the approaches.
check_return : U64, U8, F64 -> {}
check_return = |count, flags, width| {
	horizontal = flags % 2 == 0
	sign = if (flags // 2 % 2 == 0) 1.F64 else -1.F64
	direction = if (flags // 4 % 2 == 0) 1.F64 else -1.F64
	point = |along, across| if (horizontal) Geom.point(sign * along, direction * across) else Geom.point(direction * across, sign * along)
	along = |p| if (horizontal) p.x else p.y
	across = |p| direction * (if (horizontal) p.y else p.x)
	side = |s| if (horizontal) (if (s > 0) Right else Left) else (if (s > 0) Bottom else Top)
	padding = 10 + Route.default_settings.obstacle_gap
	edges = List.repeat({ from: 0.U64, to: 1.U64 }, count)
	routes = routes_for({
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges },
		positions: [point(0, 0), point(8, 2 * padding + width)],
		attachments: edges.map_with_index(
			|_, edge| [
				{ edge, endpoint: From, attachment: On(side(sign)) },
				{ edge, endpoint: To, attachment: On(side(0 - sign)) },
			],
		).join(),
	})
	if Metrics.crossings(routes) != 0 or Metrics.bends(routes) != 4 * count {
		crash "return paths cross or take a detour in ${Str.inspect(routes)}"
	}
	gap = Route.default_settings.edge_gap.min(width / (count - 1).to_f64())
	# The two ports are on opposite faces of identical boxes. Each
	# outward leg must clear its box. Every other track forces one
	# extra gap on exactly one end of this route. Final spacing may
	# extend a short run up to the requested approach length.
	approach = Route.default_settings.obstacle_gap + Route.default_settings.edge_gap
	within_bounds = |run, neighbors| {
		minimum = Route.default_settings.obstacle_gap + neighbors.to_f64() * gap
		run + 0.000001 >= minimum and run <= minimum.max(approach) + 0.000001
	}
	var $prior = []
	for route in routes {
		match points_of(route) {
			[start, a, b, c, d, finish] => {
				first_run = sign * (along(a) - along(start))
				last_run = sign * (along(finish) - along(d))
				before = $prior.len()
				after = count - 1 - before
				if !within_bounds(first_run.min(last_run), before.min(after)) or !within_bounds(first_run.max(last_run), before.max(after)) {
					crash "return path missed the outward travel bound in ${Str.inspect(route)}"
				}
				y = across(b)
				if y < padding or y > padding + width or across(c) != y or along(a) != along(b) or along(c) != along(d) {
					crash "return path left the opening in ${Str.inspect(route)}"
				}
				for (first, middle, last) in $prior {
					if (along(a) - first).abs().min((y - middle).abs()).min((along(d) - last).abs()) + 0.000001 < gap {
						crash "return tracks are too close in ${Str.inspect(routes)}"
					}
				}
				$prior = $prior.append((along(a), y, along(d)))
			}
			_ => crash "expected four turns"
		}
	}
	{}
}

expect {
	for flags in 0.U64..<8 {
		for n in 2.U64..=9 {
			for width in [0.25.F64, 8, 48] {
				check_return(n, flags.to_u8_wrap(), width)
			}
		}
	}
	True
}

## The walls on the port rows bound the range of two-bend tracks.
## An optional middle wall leaves a second opening narrower than
## one gap. The whole bundle fits at full spacing in [low, high].
check_opening : U8, U8, U8 -> {}
check_opening = |offset, flags, extra| {
	count = 2 + (flags % 4).to_u64()
	gap = Route.default_settings.edge_gap
	padding = 10 + Route.default_settings.obstacle_gap
	split = flags // 64 % 2 == 1
	before = flags >= 128
	room = if (split) 2 * padding + gap / 2 else 0.F64
	end = 200 + room
	low = 48 + (offset % 50).to_f64() + (if (before) room else 0)
	high = low + gap * (count - 1).to_f64() + (extra % 21).to_f64()
	horizontal = flags // 4 % 2 == 0
	sign = if (flags // 8 % 2 == 0) 1.F64 else -1.F64
	point = |u, v| {
		x = sign * u
		y = if (flags // 16 % 2 == 0) v else 0 - v
		if (horizontal) Geom.point(x, y) else Geom.point(y, x)
	}
	edge = if (flags // 32 % 2 == 0) { from: 0.U64, to: 1.U64 } else { from: 1, to: 0 }
	left = low - padding - (if (before) room else 0)
	right = high + padding + (if (before) 0 else room)
	walls = [point(right, 0), point(left, 100)]
	obstacles = if split {
		walls.append(point(if (before) low - padding else high + padding, 50))
	} else walls
	routes = routes_for({
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 20 }, 2 + obstacles.len()), edges: List.repeat(edge, count) },
		positions: [point(0, 0), point(end, 100)].concat(obstacles),
	})
	if Metrics.crossings(routes) != 0 {
		crash "tracks cross in an open channel"
	}
	along = |p| sign * (if (horizontal) p.x else p.y)
	across = |p| if (horizontal) p.y else p.x
	var $turns = []
	for route in routes {
		match points_of(route) {
			[first, a, b, last] => {
				(start, finish) = if (edge.from == 0) (first, last) else (last, first)
				if along(start) != 10 or along(finish) != end - 10 or across(start).abs() > 10 or (across(finish) - across(point(end, 100))).abs() > 10 {
					crash "parallel route missed a facing side"
				}
				turn = along(a)
				other = along(b)
				if turn != other or turn < low or turn > high or $turns.any(|v| (turn - v).abs() < gap) {
					crash "parallel tracks missed the available opening in ${Str.inspect(routes)}"
				}
				$turns = $turns.append(turn)
			}
			_ => crash "two bends suffice in this channel"
		}
	}
	{}
}

## Put the narrower opening on each side of the tracks. Reflect and
## transpose the drawing and reverse the edges in every orientation.
expect {
	for flags in 0.U64..<64 {
		check_opening(0, (64 + flags).to_u8_wrap(), 0)
		check_opening(49, (192 + flags).to_u8_wrap(), 0)
	}
	True
}

# Inverted port order forces exactly one crossing in this opening.
# A shared track would hide it. Reverse either path independently.
check_inversion : U8, U8 -> {}
check_inversion = |flags, extra| {
	transpose = flags % 2 == 1
	point = |x, y| if (transpose) Geom.point(y, x) else Geom.point(x, y)
	start = if (transpose) Bottom else Right
	finish = if (transpose) Top else Left
	size = if (transpose) { width: 80.F64, height: 20.F64 } else { width: 20.F64, height: 80.F64 }
	width = 80 + extra.to_f64()
	middle = width / 2
	reverse = |i| if (i == 0) flags % 4 >= 2 else flags % 8 >= 4
	ids = if (flags % 16 < 8) [0.U64, 1] else [1.U64, 0]
	edges = ids.map(|i| if (reverse(i)) { from: 1.U64, to: 0.U64 } else { from: 0.U64, to: 1.U64 })
	row = |i| if (i == 0) -20.F64 else 20.F64
	attachments = ids.map_with_index(
		|i, edge| [
			{ edge, endpoint: if (reverse(i)) To else From, attachment: Fixed({ side: start, offset: 0.5 + row(i) / 80 }) },
			{ edge, endpoint: if (reverse(i)) From else To, attachment: Fixed({ side: finish, offset: 0.5 - row(i) / 160 }) },
		],
	).join_map(|pair| pair)
	guides = ids.map_with_index(
		|i, edge| {
			ps = [point(middle, row(i)), point(middle, -row(i) / 2)]
			{ edge, points: if (reverse(i)) ps.rev() else ps }
		},
	)
	input = { ..Route.default_input, graph: { nodes: [size, size], edges }, positions: [point(-10, 0), point(width + 10, 0)], attachments, guides }
	settings = { ..Route.default_settings, max_sweeps: 0 }
	draw = || match Route.layout(input, settings) {
		Ok(result) => result.layout.routes
		Err(_) => crash "valid inverted pair rejected"
	}
	routes = draw()
	if routes != draw() or routes.len() != 2 or Metrics.crossings(routes) != 1 {
		crash "inverted pair must cross exactly once"
	}
	var $previous = 0.F64
	for edge in 0.U64..<2 {
		i = ids.get(edge) ?? crash "missing source"
		path = points_of(routes.get(edge) ?? crash "missing inverted pair")
		ps = if (reverse(i)) path.rev() else path
		bend = ps.get(1) ?? crash "missing bend"
		x = if (transpose) bend.y else bend.x
		if ps != [point(0, row(i)), point(x, row(i)), point(x, -row(i) / 2), point(width, -row(i) / 2)] or (edge == 1 and (x - $previous).abs() < settings.edge_gap) {
			crash "inverted pair lost its port or separation"
		}
		$previous = x
	}
}

expect {
	for flags in 0.U8..<16 {
		check_inversion(flags, 100)
	}
	True
}

check_reversed_ports : F64 -> {}
check_reversed_ports = |upper| {
	pair = |edge, offset| [
		{ edge, endpoint: From, attachment: Fixed({ side: Right, offset }) },
		{ edge, endpoint: To, attachment: Fixed({ side: Left, offset }) },
	]
	check_parallel(2, 0, pair(0, 1 - upper).concat(pair(1, upper)))
}

# For an axis-aligned segment, strict overlap on both axes
# excludes a legal run along the boundary.
enters_square : Geom.Point, Geom.Point, Geom.Point, F64 -> Bool
enters_square = |a, b, marker, radius| a.x.min(b.x) < marker.x + radius and a.x.max(b.x) > marker.x - radius and a.y.min(b.y) < marker.y + radius and a.y.max(b.y) > marker.y - radius

## A loop at one fixed port must enclose area. A degenerate segment or
## a path that retraces itself has zero signed area on either axis.
check_loop : U8, F64 -> {}
check_loop = |index, size| {
	(side, point) = match index % 4 {
		0 => (Top, Geom.point(0, 0 - size / 2))
		1 => (Bottom, Geom.point(0, size / 2))
		2 => (Left, Geom.point(0 - size / 2, 0))
		_ => (Right, Geom.point(size / 2, 0))
	}
	attachment = Fixed({ side, offset: 0.5 })
	# A neighbour leaves either eight units or a quarter unit between
	# clearance boxes. A smaller loop can still fit in the gap.
	scene = index // 4 % 5
	compact = scene == 1 or scene == 2
	count = if scene == 3 {
		2
	} else {
		1
	}
	radius = 10 + Route.default_settings.obstacle_gap
	room = if scene == 1 {
		8
	} else {
		0.25
	}
	distance = if scene == 4 {
		size / 2 + 60
	} else {
		size / 2 + Route.default_settings.obstacle_gap + radius + room
	}
	marker = match side {
		Top => Geom.point(0, 0 - distance)
		Bottom => Geom.point(0, distance)
		Left => Geom.point(0 - distance, 0)
		Right => Geom.point(distance, 0)
	}
	node = { width: size, height: size }
	origin = Geom.point(0, 0)
	routes = routes_for({
		..Route.default_input,
		graph: {
			nodes: if compact {
				[node, { width: 20, height: 20 }]
			} else {
				[node]
			},
			edges: List.repeat({ from: 0, to: 0 }, count),
		},
		positions: if compact {
			[origin, marker]
		} else {
			[origin]
		},
		waypoints: if scene == 4 {
			[{ edge: 0, points: [marker] }]
		} else {
			[]
		},
		attachments: List.repeat({}, count).map_with_index(
			|_, edge| [
				{ edge, endpoint: From, attachment },
				{ edge, endpoint: To, attachment },
			],
		).join(),
	})
	if Metrics.crossings(routes) > 0 or (count == 2 and routes.first() == routes.last()) {
		crash "check_loop found crossing or identical loops at a single port"
	}
	for route in routes {
		points = points_of(route)
		if points.first() != Ok(point) or points.last() != Ok(point) {
			crash "check_loop moved a fixed port"
		}
		if scene == 4 and !points.contains(marker) {
			crash "check_loop missed the turn at the requested waypoint"
		}
		var $twice_area = 0.F64
		for (a, b) in segments(points) {
			if compact and enters_square(a, b, marker, radius) {
				crash "check_loop crossed the neighbour's clearance boundary in ${Str.inspect(points)}"
			}
			$twice_area = $twice_area + a.x * b.y - b.x * a.y
		}
		if $twice_area == 0 {
			crash "check_loop found a collapsed loop in ${Str.inspect(points)}"
		}
	}
	{}
}

## Several loops leave opposite fixed ports on the same node. Check
## every leg, including the two straight runs between the ports and the
## first turns. The neighboring box leaves enough room for a detour.
check_opposite_ports : U8, U64, F64 -> {}
check_opposite_ports = |direction, count, room| {
	(side, other, normal) = match direction % 4 {
		0 => (Right, Left, Geom.point(1, 0))
		1 => (Left, Right, Geom.point(-1, 0))
		2 => (Top, Bottom, Geom.point(0, -1))
		_ => (Bottom, Top, Geom.point(0, 1))
	}
	at = |distance| Geom.point(normal.x * distance, normal.y * distance)
	radius = 10 + Route.default_settings.obstacle_gap
	marker = at(2 * radius + room)
	node = { width: 20, height: 20 }
	routes = routes_for({
		..Route.default_input,
		graph: { nodes: [node, node], edges: List.repeat({ from: 0, to: 0 }, count) },
		positions: [Geom.point(0, 0), marker],
		attachments: List.repeat({}, count).map_with_index(
			|_, edge| [
				{ edge, endpoint: From, attachment: Fixed({ side, offset: 0.5 }) },
				{ edge, endpoint: To, attachment: Fixed({ side: other, offset: 0.5 }) },
			],
		).join(),
	})
	for route in routes {
		points = points_of(route)
		if points.first() != Ok(at(10)) or points.last() != Ok(at(-10)) {
			crash "loop moved an opposite port"
		}
		for (a, b) in segments(points) {
			if enters_square(a, b, at(0), 10) {
				crash "loop passed through its own node in ${Str.inspect(points)}"
			}
			if enters_square(a, b, marker, radius) {
				crash "loop from opposite ports entered the neighbor in ${Str.inspect(points)}"
			}
		}
	}
	{}
}

## fuzz regression: the outer loop crossed a neighbor before its first turn.
expect {
	for side in 0..<4 {
		check_opposite_ports(side.to_u8_wrap(), 11, 0.25)
		check_opposite_ports(side.to_u8_wrap(), 3, 12)
	}
	True
}

## A clear path can run along a box boundary. Moving the box one unit
## toward the port row forces a detour.
expect {
	for y in [-19, -18, -17, 0, 17, 18, 19] {
		for end_y in [-32, -5, 0, 5, 32] {
			check_corridor({ long: False, end_y, center_y: y, half_height: 10 })
		}
	}
	True
}

## A very long connection still finds the nearest end of a wall
## beyond both local windows. The route must clear it on either side.
expect {
	check_corridor({ long: True, end_y: 0, center_y: 4, half_height: 24 })
	check_corridor({ long: True, end_y: 0, center_y: -4, half_height: 24 })
	True
}

## fuzz regression: three parallel routes crossed twice to the right.
## Transposing the drawing hid the crossings in two overlapping tracks.
expect {
	for orientation in 0..<8 {
		for count in 2..<6 {
			check_parallel(count, orientation.to_u8_wrap(), [])
		}
	}
	True
}

## fuzz regression: a self-loop collapsed at identical top ports and
## doubled back at identical left ports.
expect {
	for side in 0..<4 {
		check_loop(side.to_u8_wrap(), 0)
		check_loop(side.to_u8_wrap(), 20)
	}
	True
}

## fuzz regression: a loop at a fixed top port extended into the next
## node even though a smaller loop would fit in the gap.
expect {
	for side in 4..<8 {
		check_loop(side.to_u8_wrap(), 20)
	}
	True
}

## fuzz regression: edge order reversed the fixed port order and caused
## two avoidable crossings.
expect {
	check_reversed_ports(0.25)
	True
}

## fuzz regression: shrinking a loop a fixed number of times still cut
## into an obstacle across a quarter-unit gap.
expect {
	for side in 8..<12 {
		check_loop(side.to_u8_wrap(), 20)
	}
	True
}

## fuzz regression: two loops sharing the same port crossed each other
## outside their common stem.
expect {
	for side in 12..<16 {
		check_loop(side.to_u8_wrap(), 20)
	}
	True
}

## fuzz regression: a loop ignored the waypoint or doubled back
## along the outward leg. It must turn there and enclose area.
expect {
	for side in 16..<20 {
		check_loop(side.to_u8_wrap(), 20)
	}
	True
}

# Exhaustive interval intersection is cheap for a small row of tracks.
check_wall_limits : List(U8) -> {}
check_wall_limits = |bytes| {
	spans = bytes.take_first(48).map_with_index(
		|x, i| {
			y = bytes.get(i + 1) ?? x
			a = (x % 16).to_f64() / 3
			b = (y % 16).to_f64() / 3
			{ low: a.min(b), high: a.max(b), wall: x % 2 == 1 }
		},
	)
	limits = RouteWalls.limits(spans)
	if limits != RouteWalls.limits(spans) or limits.before.len() != spans.len() or limits.after.len() != spans.len() {
		crash "wall lookup is not deterministic and index aligned"
	}
	for i in 0..<spans.len() {
		t = spans.get(i) ?? crash "missing track"
		var $before = spans.len()
		var $after = spans.len()
		if !t.wall {
			for j in 0..<spans.len() {
				wall = spans.get(j) ?? crash "missing wall"
				if wall.wall and wall.high >= t.low and wall.low <= t.high {
					if j < i {
						$before = j
					} else {
						$after = $after.min(j)
					}
				}
			}
		}
		if limits.before.get(i) != Ok($before) or limits.after.get(i) != Ok($after) {
			crash "wall index missed the nearest intersecting side"
		}
	}
}

expect {
	check_wall_limits([])
	check_wall_limits([0, 2, 4, 6])
	check_wall_limits([1, 1, 1, 1])
	check_wall_limits([5, 0, 8, 12, 8, 2, 3, 4, 4, 7, 6, 12])
	True
}

# In a clear opening the two approaches overlap by twelve units.
# Moving either port by exactly one gap is optimal among moves
# keeping the other port fixed. Reflect, transpose and reverse them.
check_facing = |flags, size| {
	transpose = flags % 2 == 1
	sx = if ((flags // 2) % 2 == 1) -1.F64 else 1.F64
	sy = if ((flags // 4) % 2 == 1) -1.F64 else 1.F64
	reverse = (flags // 8) % 2 == 1
	fixed = (flags // 16) % 4
	blocked = flags >= 64
	gap = (1 + (size % 32)).to_f64() / 4
	p = |x, y| if (transpose) Geom.point(sy * y, sx * x) else Geom.point(sx * x, sy * y)
	leg = |a, b, c, y| {
		ps = [p(a, y), p(b, y), p(b, 60), p(c, 60)]
		Polyline(if (reverse) ps.rev() else ps)
	}
	paths = |first, second| {
		both = [leg(0, 28, 80, first), leg(60, 16, -20, second)]
		if blocked {
			both.append(Polyline([p(10, gap + gap / 2), p(35, gap + gap / 2)]))
		} else both
	}
	positions = [p(-10, 0), p(70, 0), p(90, 60), p(-30, 60)]
	size_x = if (transpose) 40.F64 else 20.F64
	size_y = if (transpose) 20.F64 else 40.F64
	bounds = positions.map(|v| { min_x: v.x - size_x / 2 - 8, max_x: v.x + size_x / 2 + 8, min_y: v.y - size_y / 2 - 8, max_y: v.y + size_y / 2 + 8 })
	edges = [0.U64, 1].map(|i| if (reverse) { from: i + 2, to: i } else { from: i, to: i + 2 })
	scene = { edges, positions, nodes: List.repeat({ width: size_x, height: size_y }, 4), gap, obstacles: RouteIndex.boxes(bounds) }
	allowed = |_, node| if (node == 0) fixed % 2 == 0 else fixed < 2
	original = paths(0, 0)
	actual = RouteEnds.separate(original, scene, allowed)
	expected = if blocked or fixed == 3 {
		original
	} else if fixed % 2 == 0 {
		paths(gap, 0)
	} else paths(0, gap)
	if actual != expected or actual != RouteEnds.separate(original, scene, allowed) {
		crash "unexpected flexible port assignment"
	}
}

expect {
	for flags in 0.U8..<128 {
		check_facing(flags, flags)
	}
	True
}
