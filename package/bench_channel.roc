app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import RouteIndex
import RouteApproach
import RouteStaircase
import RouteUncross
import RouteWalls
import RouteChannel
import RouteNeighbors
import RouteSeparation
import Geom

## Measure obstacle lookup and track assignment independently of path finding.
target = Star.suite([
	window(Shuffled),
	window(Missed),
	window(Dense),
	strip(Apart),
	strip(Exchange),
	strip(Blocked),
	strip(Stacked),
	channel(Separate),
	channel(Connected),
	channel(Dense),
	channel(Exchanged),
	channel(Chain),
	channel(Interleaved),
	channel(Cycle),
	channel(Joined),
	channel(Mirrored),
	channel(Enclosed),
	channel(Mixed),
	channel(Blocked),
	channel(Offset),
	approach(Contact),
	approach(Apart),
	approach(Remote),
	approach(Aligned),
	approach(Clear),
	approach(Reverse),
	staircase,
	peaks(One),
	peaks(Two),
	peaks(Distant),
	neighbors(Dense),
	neighbors(Staggered),
	neighbors(Apart),
	push(False),
	push(True),
	spacing(Limited),
	spacing(Full),
	spacing(Disjoint),
	uncross(Ordered),
	uncross(Staggered),
	uncross(Reverse),
	uncross(Tied),
	uncross(Tight),
	uncross(Trapped),
	triples(Free),
	triples(Locked),
	triples(Apart),
	joint(Reversed),
	joint(Ordered),
	joint(Shuffled),
	joint(Blocked),
	walls(Ascending),
	walls(Descending),
	walls(Coincident),
	nested(True),
	nested(False),
])

Shape : [Separate, Connected, Dense, Exchanged, Chain, Interleaved, Cycle, Joined, Mirrored, Enclosed, Mixed, Blocked, Offset]

channel : Shape -> Target
channel = |shape| Bench.workload({
	name: match shape {
		Separate => "channel separate"
		Connected => "channel connected"
		Dense => "channel dense"
		Exchanged => "channel exchanged"
		Chain => "channel chain"
		Interleaved => "channel interleaved"
		Cycle => "channel cycle"
		Joined => "channel joined"
		Mirrored => "channel mirrored"
		Enclosed => "channel enclosed"
		Mixed => "channel mixed"
		Blocked => "channel blocked"
		Offset => "channel offset"
	},
	max_growth: Linear,
	cases: [384.U64, 768, 1536, 3072, 6144, 12288],
	setup: |n| {
		count = if (shape == Mixed or shape == Enclosed or shape == Connected or shape == Joined or shape == Mirrored) n + 1 else n
		pairs = List.repeat({}, count).map_with_index(
			|_, i| {
				base = (i // 3).to_f64() * 4
				s = i.to_f64()
				match shape {
					# Each triple needs its enclosing span first. A long
					# additional turn joins otherwise disjoint triples.
					Separate | Connected => if (i == n) (-1.F64, 2 * n.to_f64()) else match i % 3 {
						0 => (base, base + 3)
						1 => (base + 1, base + 2)
						_ => (base + 2, base)
					}
					# One long span joins exchanges. Unequal gaps force
					# opposite directions for the initial moves.
					Joined | Mirrored => {
						x = (i // 3).to_f64() * 8
						step = if (shape == Joined) 3.F64 else 1.F64
						if (i == n) (-1.F64, 3 * n.to_f64()) else match i % 3 {
							0 => (x, x + 4)
							1 => (x + 4, x)
							_ => (x + step, x + step + 0.25)
						}
					}
					# All inner spans fit on one track, with no shifts.
					Enclosed => if (i == n) (-1.F64, 2 * n.to_f64()) else (2 * s, 2 * s + 1)
					# A tie at each end forces the directions to interleave.
					# The long turn joins otherwise disjoint pairs.
					Mixed => {
						a = (i // 2).to_f64() * 4
						if (i == n) (-1.F64, 3 * n.to_f64()) else if i < n // 2 {
							if (i % 2 == 0) (a + 2, a) else (a + 1, a + 2)
						} else {
							if (i % 2 == 0) (a, a + 2) else (a + 1, a)
						}
					}
					# One turn depends on all the inner turns. Moving
					# a single port off its shared row lets the merge
					# succeed without changing any pair of crossings.
					Blocked | Offset => {
						size = n.to_f64()
						if (i == 0) (0.F64, 2 * size) else if (i == 1) (1.F64, size) else if i + 1 == n {
							(size + (if (shape == Blocked) 1 else 0.5), 0.F64)
						} else (s, 2 * size - 1 - s)
					}
					Exchanged => (s, if (i % 2 == 0) s + 1 else s - 1)
					Dense => (s, s + n.to_f64())
					Chain => (s, s + 1)
					# Later interior turns block all earlier interior turns.
					Interleaved => if (i == 0) (0.F64, 2 * n.to_f64()) else if (i == n - 1) (2 * n.to_f64() - 2, 0.F64) else (s, s + n.to_f64())
					# Follow a chain of blockers back to its first row.
					Cycle => if (i == n - 1) (2 * s - 1, 0.F64) else ((2 * s - 1).max(0), (2 * s + 2).min(2 * n.to_f64() - 3))
				}
			},
		)
		near = pairs.map(|(a, _)| a)
		far = pairs.map(|(_, b)| b)
		turns = pairs.map_with_index(|(a, b), edge| RouteChannel.turn(edge, a, b))
		routes = pairs.map(|(a, b)| Polyline([Geom.point(0, a), Geom.point(40, a), Geom.point(40, b), Geom.point(80, b)]))
		{ near, far, turns, routes }
	},
	run: |{ near, far, turns, routes }| {
		before = match RouteChannel.predecessors(near, far) {
			Ordered(order) => order
			General => crash "distinct ports"
		}
		match RouteChannel.place(turns, before, routes, True, { low: 8, high: 72 }, 6) {
			Placed(paths) => {
				if paths.len() != turns.len() {
					crash "unexpected channel assignment"
				}
				paths.len()
			}
			General => crash "missed channel assignment"
		}
	},
})

# Vary the number of equal-coordinate rows independently of
# the number of touching corners. Clear has no short approaches.
Corners : [Contact, Apart, Remote, Aligned, Clear, Reverse]

approach : Corners -> Target
approach = |shape| Bench.workload({
	name: match shape {
		Contact => "approach touching"
		Apart => "approach separate"
		Remote => "approach remote"
		Aligned => "approach aligned"
		Clear => "approach long"
		Reverse => "approach reverse"
	},
	max_growth: Linear,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192],
	setup: |n| {
		var $routes = List.with_capacity(2 * n)
		var $positions = List.with_capacity(n)
		for i in 0..<n {
			x = i.to_f64() * 120
			y = if shape == Aligned or shape == Reverse {
				0.F64
			} else {
				i.to_f64() * 120
			}
			h = if shape == Clear {
				24.F64
			} else {
				8.F64
			}
			u = if shape == Apart or shape == Remote {
				x + 46
			} else {
				x + 40
			}
			$routes = $routes.append(Polyline([Geom.point(x, y + 40), Geom.point(x, y), Geom.point(x + 40, y), Geom.point(x + 40, y - h)]))
			$routes = $routes.append(Polyline([Geom.point(u, y + 40), Geom.point(u, y), Geom.point(x + 80, y), Geom.point(x + 80, y - 32)]))
			wall = if (shape == Remote) x + 112 else x + 72
			$positions = $positions.append(Geom.point(wall, y + 20.5))
		}
		{ routes: if (shape == Reverse) $routes.rev() else $routes, positions: $positions, nodes: List.repeat({ width: 16.F64, height: 20.F64 }, n) }
	},
	run: |{ routes, positions, nodes }| {
		result = RouteApproach.space(routes, { positions, nodes, ties: { x: False, y: shape != Apart and shape != Remote }, spacing: { obstacle_gap: 8, edge_gap: 6 } })
		result.len()
	},
})

# Every short leg moves one row of a single long polyline too.
# Replacing all its interior points must copy the list at most once.
staircase : Target
staircase = Bench.workload({
	name: "approach staircase",
	max_growth: Linear,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192],
	setup: |n| {
		var $routes = List.with_capacity(n + 1)
		var $steps = List.with_capacity(2 * n + 2)
		$steps = $steps.append(Geom.point(0, -80))
		for i in 0..<n {
			v = i.to_f64() * 120
			$steps = $steps.append(Geom.point(v, v)).append(Geom.point(v + 120, v))
			$routes = $routes.append(Polyline([Geom.point(-80, v - 8), Geom.point(-80, v), Geom.point(-40, v), Geom.point(-40, v + 40)]))
		}
		end = n.to_f64() * 120
		$routes.append(Polyline($steps.append(Geom.point(end, end))))
	},
	run: |routes| {
		result = RouteApproach.space(routes, { positions: [], nodes: [], ties: { x: False, y: True }, spacing: { obstacle_gap: 8, edge_gap: 6 } })
		result.len()
	},
})

# The clearance predicate permits only exact cancellations. Two
# peaks release each other's split after every edit. In the control
# the second half only rises. Distant adds an unchanged middle run.
peaks : [One, Two, Distant] -> Target
peaks = |mode| Bench.workload({
	name: match mode {
		One => "straighten one peak"
		Two => "straighten alternating peaks"
		Distant => "straighten distant peaks"
	},
	max_growth: Linear,
	cases: [16, 32, 64, 128, 256, 512],
	setup: |n| {
		pitch = 8 * n.to_f64()
		var $ps = [Geom.point(0, 0)]
		var $x = 0.F64
		var $y = 0.F64
		for phase in 0.U64..<3 {
			if phase == 0 or phase == 2 or mode == Distant {
				for i in 0.U64..<(2 * n) {
					$x = $x + (if (phase == 1 or i == 0) pitch else 1)
					$ps = $ps.append(Geom.point($x, $y))
					$y = $y + (if ((phase == 2 and mode == One) or phase == 1 or i < n) pitch else -pitch)
					$ps = $ps.append(Geom.point($x, $y))
				}
			}
		}
		{ points: $ps.append(Geom.point($x + pitch, $y)), limit: pitch / 2 }
	},
	run: |s| RouteStaircase.reduce(s.points, s.limit, |a, b, c| a == b or b == c).len(),
})

# Dense opens every line together. Apart closes each line before
# the next opens, so both sort the same number of spans.
Neighbors : [Dense, Staggered, Apart]

neighbors : Neighbors -> Target
neighbors = |shape| Bench.workload({
	name: match shape {
		Dense => "neighbors dense"
		Staggered => "neighbors staggered"
		Apart => "neighbors apart"
	},
	max_growth: Linear,
	cases: [1024.U64, 2048, 4096, 8192, 16384, 32768],
	setup: |n| {
		count = if (shape == Staggered) (n + 1) // 2 else n
		spans = List.repeat({}, n).map_with_index(
			|_, i| {
				(line, low) = match shape {
					Dense => (i, 0.F64)
					Apart => (i, 4 * i.to_f64())
					# Two spans per line, in order 1, 0, 3, 2, ...
					# The last exit on an interior line exposes a pair.
					Staggered => ((i // 2).bitwise_xor(1).min(count - 1), i.to_f64())
				}
				{ line, low, high: low + 2 }
			},
		)
		{ spans, count }
	},
	run: |{ spans, count }| RouteNeighbors.pairs(spans, { count, gap: 1 }).len(),
})

# A single request must reach every track. Anchor the far end
# in the control so the reverse pass must stop the entire chain.
push : Bool -> Target
push = |pinned| Bench.workload({
	name: if (pinned) "push pinned" else "push open",
	max_growth: Linear,
	cases: [1024.U64, 2048, 4096, 8192, 16384, 32768],
	setup: |n| {
		tracks = List.repeat({}, n).map_with_index(
			|_, i| {
				value = i.to_f64() * 6
				wall = pinned and i + 1 == n
				{ value, low: value, high: if (wall) value else value + 6, goal: if (i == 0) value + 6 else value, wall }
			},
		)
		links = List.repeat({}, n - 1).map_with_index(|_, i| { a: n - 2 - i, b: n - 1 - i })
		{ tracks, links }
	},
	run: |{ tracks, links }| {
		result = RouteSeparation.solve(
			tracks,
			{
				pairs: links,
				spacing: { edge_gap: 6, obstacle_gap: 8 },
				coverage: All,
			},
		)
		result.last() ?? crash "missing final track"
	},
})

# All movable tracks start one unit apart. The last gap must
# keep six units. The remaining width allows two or six units
# per gap, including the first track's request to move to two.
# Disjoint repeats the same limited opening every five tracks.
Spacing : [Limited, Full, Disjoint]

spacing : Spacing -> Target
spacing = |shape| Bench.workload({
	name: match shape {
		Limited => "spacing limited"
		Full => "spacing full"
		Disjoint => "spacing disjoint"
	},
	max_growth: Linear,
	cases: [1000.U64, 2000, 4000, 8000, 16000, 32000],
	setup: |n| spacing_case(n, shape),
	run: |{ tracks, links }| {
		result = RouteSeparation.solve(
			tracks,
			{
				pairs: links,
				spacing: { edge_gap: 6, obstacle_gap: 8 },
				coverage: All,
			},
		)
		if result.len() != tracks.len() {
			crash "missing track placement"
		}
		result.len()
	},
})

# A size override can leave a short final chain. Give that chain
# its own endpoint and never link across the end of the input.
spacing_case : U64, Spacing -> { tracks : List(RouteSeparation.Track), links : List(RouteNeighbors.Pair) }
spacing_case = |n, shape| {
	count = if (shape == Disjoint) 5 else n
	step = if (shape == Full) 6.F64 else 2.F64
	stride = (count.max(2) - 2).to_f64() * step + 12
	var $tracks = List.with_capacity(n)
	var $links = List.with_capacity(n)
	for i in 0..<n {
		offset = i % count
		size = count.min(n - (i - offset))
		start = (i // count).to_f64() * stride
		end = if (size == 1) start else start + (size - 2).to_f64() * step + 6
		last = offset + 1 == size
		value = if (last) end else start + offset.to_f64()
		fixed = offset == 0 or last
		goal = if (!fixed and offset == 1) start + 2 else value
		$tracks = $tracks.append({
			value,
			low: if (fixed) value else start,
			high: if (fixed) value else end,
			goal,
			wall: False,
		})
		if !last {
			$links = $links.append({ a: i, b: i + 1 })
		}
	}
	{ tracks: $tracks, links: $links }
}

## Every remainder, including the eight-track smoke check, ends on a fixed track.
expect {
	for n in 0.U64..<16 {
		{ tracks, links } = spacing_case(n, Disjoint)
		if tracks.len() != n or links.len() + (n + 4) // 5 != n {
			crash "wrong size for disjoint chains"
		}
		for p in links {
			if p.b >= n or p.a + 1 != p.b or p.a // 5 != p.b // 5 {
				crash "link left its chain"
			}
		}
		result = RouteSeparation.solve(
			tracks,
			{
				pairs: links,
				spacing: { edge_gap: 6, obstacle_gap: 8 },
				coverage: All,
			},
		)
		if result.len() != n {
			crash "incomplete disjoint placement"
		}
	}
	True
}

# Two paths in each independent opening. Ordered has the same
# spans without crossings. Tied repeats the same x coordinates
# on distinct rows. Reverse supplies the openings in reverse order.
Turns : [Ordered, Staggered, Reverse, Tied, Tight, Trapped]

uncross : Turns -> Target
uncross = |shape| Bench.workload({
	name: match shape {
		Ordered => "uncross ordered"
		Staggered => "uncross staggered"
		Reverse => "uncross reverse"
		Tied => "uncross equal coordinates"
		Tight => "uncross tight"
		Trapped => "uncross trapped"
	},
	max_growth: Linear,
	# Measure the two early returns beyond the jump at 4,096.
	cases: match shape {
		Ordered | Trapped => [256.U64, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
		_ => [256.U64, 512, 1024, 2048, 4096, 8192]
	},
	setup: |n| {
		var $routes = List.with_capacity(2 * n)
		# A fourteen-unit approach at each end leaves either
		# three or two units for a pair originally three apart.
		(width, first, second) = match shape {
			Tight => (31.F64, 14.F64, 17.F64)
			Trapped => (30, 13, 16)
			Ordered => (100, 70, 30)
			_ => (100, 30, 70)
		}
		for i in 0..<n {
			x = if (shape == Tied) 0.F64 else i.to_f64() * 160
			y = if (shape == Tied) i.to_f64() * 100 else 0.F64
			turn = |row, offset| Polyline([Geom.point(x, row), Geom.point(x + offset, row), Geom.point(x + offset, row + 40), Geom.point(x + width, row + 40)])
			$routes = $routes.append(turn(y, first))
			$routes = $routes.append(turn(y + 20, second))
		}
		if (shape == Reverse) $routes.rev() else $routes
	},
	run: |routes| {
		result = RouteUncross.place(routes, { nodes: [], positions: [], spacing: { edge_gap: 6, obstacle_gap: 8 } })
		if result.is_empty() {
			return 0.F64
		}
		first = if (shape == Reverse) result.len() - 1 else 0
		second = if (shape == Reverse) result.len() - 2 else 1
		match (result.get(first), result.get(second)) {
			(Ok(Polyline([_, a, _, _])), Ok(Polyline([_, b, _, _]))) if shape == Tight and a.x - b.x == 3 => 3
			(Ok(Polyline([_, a, _, _])), Ok(Polyline([_, b, _, _]))) if shape == Trapped and a.x == 13 and b.x == 16 => 0
			(Ok(Polyline([_, a, _, _])), Ok(Polyline([_, b, _, _]))) if a.x - b.x >= 6 => a.x - b.x
			_ => crash "missing separated tracks"
		}
	},
})

# Both paths turn back towards their ports. In the wrong order,
# the two ends of the inner span cut through the outer span.
nested : Bool -> Target
nested = |ordered| Bench.workload({
	name: if (ordered) "nested ordered" else "nested reversed",
	max_growth: Linear,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
	setup: |n| {
		var $routes = List.with_capacity(2 * n)
		for i in 0..<n {
			x = i.to_f64() * 160
			detour = |{ low, high, offset }| Polyline([Geom.point(x, low), Geom.point(x + offset, low), Geom.point(x + offset, high), Geom.point(x, high)])
			$routes = $routes.append(detour({ low: 0, high: 60, offset: if (ordered) 66 else 60 }))
			$routes = $routes.append(detour({ low: 20, high: 40, offset: if (ordered) 60 else 66 }))
		}
		$routes
	},
	run: |routes| {
		result = RouteUncross.place(routes, { nodes: [], positions: [], spacing: { edge_gap: 12, obstacle_gap: 38 } })
		if result.is_empty() {
			return 0.F64
		}
		match (result.get(0), result.get(1)) {
			(Ok(Polyline([_, a, _, _])), Ok(Polyline([_, b, _, _]))) if a.x - b.x == 6 => a.x - b.x
			_ => crash "missing nested tracks"
		}
	},
})

# Every turn crosses a common row. The obstacle beside the first
# port in the blocked case prevents it taking the last column.
joint : [Reversed, Ordered, Shuffled, Blocked] -> Target
joint = |shape| Bench.workload({
	name: match shape {
		Reversed => "joint reversed"
		Ordered => "joint ordered"
		Shuffled => "joint shuffled"
		Blocked => "joint blocked"
	},
	max_growth: Linear,
	cases: [128.U64, 256, 512, 1024, 2048, 4096],
	setup: |n| {
		width = 40 + 10 * n.to_f64()
		List.repeat({}, n).map_with_index(
			|_, i| {
				x = 20 + (
					match shape {
						Ordered => n - 1 - i
						Shuffled => (i * 317) % n
						_ => i
					}
				).to_f64() * 10
				y = 10 * i.to_f64()
				end = width + y
				Polyline([Geom.point(0, y), Geom.point(x, y), Geom.point(x, end), Geom.point(width, end)])
			},
		)
	},
	run: |routes| {
		wall = shape == Blocked
		result = RouteUncross.place(
			routes,
			{
				positions: if (wall) [Geom.point(28, 0)] else [],
				nodes: if (wall) [{ width: 4, height: 4 }] else [],
				spacing: { edge_gap: 6, obstacle_gap: 8 },
			},
		)
		match result.first() {
			Ok(Polyline([_, a, _, _])) if a.x == (if (wall) 20 else 20 + (routes.len() - 1).to_f64() * 10) => a.x
			_ => crash "missing joint order"
		}
	},
})

# Interleave walls and tracks. Every closed track meets both
# neighbors, even when all walls share an endpoint.
walls : [Ascending, Descending, Coincident] -> Target
walls = |shape| Bench.workload({
	name: match shape {
		Ascending => "wall limits ascending"
		Descending => "wall limits descending"
		Coincident => "wall limits coincident"
	},
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384],
	setup: |n| List.repeat({}, n).map_with_index(
		|_, i| {
			low = match shape {
				Ascending => i.to_f64()
				Descending => (n - i).to_f64()
				Coincident => 1.F64
			}
			{ low, high: low + 1, wall: i % 2 == 0 }
		},
	),
	run: |spans| {
		limits = RouteWalls.limits(spans)
		if limits.before.get(1) != Ok(0) or limits.after.get(1) != Ok(2) {
			crash "missing bounding walls"
		}
		limits.after.len()
	},
})

# The outer pair can exchange only if the middle turn goes first.
# The blocked case leaves one unit too little space.
triples : [Free, Locked, Apart] -> Target
triples = |kind| Bench.workload({
	name: match kind {
		Free => "mixed turns shared"
		Locked => "mixed turns blocked"
		Apart => "mixed turns separate"
	},
	cases: [256.U64, 512, 1024, 2048, 4096, 8192],
	max_growth: Linear,
	setup: |n| {
		var $routes = List.with_capacity(n * 3)
		for i in 0..<n {
			x = 160 * i.to_f64()
			p = |a, b| Geom.point(x + a, b)
			end = if (kind == Locked) 51.F64 else 52
			bottom = if (kind == Apart) 88.F64 else 90
			$routes = $routes.append(Polyline([p(12, 10), p(30, 10), p(30, 90), p(end, 90)]))
				.append(Polyline([p(12, 80), p(36, 80), p(36, 0), p(100, 0)]))
				.append(Polyline([p(12, bottom), p(42, bottom), p(42, 30), p(100, 30)]))
		}
		$routes
	},
	run: |routes| {
		result = RouteUncross.place(routes, { nodes: [], positions: [], spacing: { edge_gap: 6, obstacle_gap: 8 } })
		match result.get(0) {
			Ok(Polyline([_, a, _, _])) => a.x
			_ => crash "missing"
		}
	},
})

# Exchange two occupied rows. Compare rejected moves, independent
# strips on the same rows and strips with the same columns.
strip : [Apart, Exchange, Blocked, Stacked] -> Target
strip = |shape| Bench.workload({
	name: match shape {
		Apart => "strip apart"
		Exchange => "strip exchange"
		Blocked => "strip blocked"
		Stacked => "strip stacked"
	},
	max_growth: Linear,
	cases: [128.U64, 256, 512, 1024, 2048, 4096],
	setup: |n| {
		var $paths = List.with_capacity(3 * n)
		p = Geom.point
		for i in 0..<n {
			x = if (shape == Stacked) 0.F64 else i.to_f64() * 160
			y = if (shape == Stacked) i.to_f64() * 160 else 0.F64
			$paths = $paths.append(Polyline([p(x, y), p(x + 30, y), p(x + 30, y + 40), p(x + 100, y + 40)]))
			stop = if (shape == Apart) y + 10 else y
			$paths = $paths.append(Polyline([p(x, y + 40), p(x + 70, y + 40), p(x + 70, stop), p(x + 100, stop)]))
			if shape == Blocked {
				$paths = $paths.append(Polyline([p(x + 5, y + 15), p(x + 95, y + 15)]))
			}
		}
		$paths
	},
	run: |paths| {
		out = RouteUncross.place(paths, { nodes: [], positions: [], spacing: { edge_gap: 6, obstacle_gap: 8 } })
		points = out.fold(
			0.F64,
			|total, r| match r {
				Polyline(ps) => total + ps.len().to_f64()
				_ => crash "not polyline"
			},
		)
		expected = if (shape == Apart) 8.U64 else 10
		if points != (expected * (paths.len() // (if (shape == Blocked) 3 else 2))).to_f64() {
			crash "unexpected number of bends in channel"
		}
		points
	},
})

# A query per row descends one tree path. A single query covering
# all rows measures the cost of returning every hit in grid order.
window : [Shuffled, Missed, Dense] -> Target
window = |shape| Bench.workload({
	name: match shape {
		Shuffled => "window shuffled rows"
		Missed => "window between rows"
		Dense => "window all rows"
	},
	max_growth: if (shape == Dense) Linear else NLogN,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| {
		size = n.to_f64()
		boxes = List.repeat({}, n).map_with_index(
			|_, i| {
				row = if shape == Shuffled {
					(i * 3863) % n
				} else i
				y = 2 * row.to_f64()
				{ min_x: 0.F64, max_x: 2 * size, min_y: y, max_y: y + 1 }
			},
		)
		data = RouteIndex.boxes(boxes)
		{ data, n }
	},
	run: |{ data, n }| {
		var $total = 0.U64
		for i in 0..<(if (shape == Dense) 1 else n) {
			y = 2 * i.to_f64() + (if (shape == Missed) 1.5 else 0.5)
			hits = RouteIndex.boxes_meeting(data, { min_x: 0, max_x: 1, min_y: y, max_y: if (shape == Dense) 2 * n.to_f64() else y })
			$total = $total + hits.len()
		}
		if $total != (if (shape == Missed) 0 else n) {
			crash "wrong contacts"
		}
		$total
	},
})
