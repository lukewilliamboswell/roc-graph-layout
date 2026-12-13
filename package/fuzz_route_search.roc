app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import star.Star
import RouteGrid

## The router's grid path search, against a plain Dijkstra search that
## scans every grid state for the next one and every grid point for the
## moves out of it, and rescans every earlier route for every move. Both
## ignore obstacles that hold an end, which no path can avoid. On
## obstacles, earlier routes and penalties drawn from the input (coarse
## coordinates make coincident lines and degenerate boxes common), the A*
## search finds a path exactly when the reference does, its path runs from
## the start to the finish along clear axis-aligned moves, and its cost
## equals the reference's least cost including both endpoint turns.
##
## The input is also repeated as 1 and 8 side-by-side copies; the larger
## search may allocate at most a little more than 8 times as often per box
## as the smaller one, and must free what it allocates.
Case : { start : RouteGrid.Point, finish : RouteGrid.Point, boxes : List(RouteGrid.Bounds), prior : List(List(RouteGrid.Point)), bend : F64, shared : F64, ends : RouteGrid.Ends }

free : RouteGrid.Ends
free = RouteGrid.free

case : List(U8), U64 -> Case
case = |bytes, copies| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	coordinate = |i| (byte(i) % 13).to_f64() * 10
	box_count = byte(0) % 9
	width = 140.0
	var $boxes = []
	var $prior = []
	for copy in 0..<copies {
		shift = copy.to_f64() * width
		for k in 0..<box_count {
			x = coordinate(10 + 4 * k) + shift
			y = coordinate(11 + 4 * k)
			w = (byte(12 + 4 * k) % 5).to_f64() * 8
			h = (byte(13 + 4 * k) % 5).to_f64() * 8
			$boxes = $boxes.append({ min_x: x, min_y: y, max_x: x + w, max_y: y + h })
		}
		for r in 0..<(byte(1) % 4) {
			count = 2 + byte(50 + r) % 4
			var $points = []
			var $at = { x: coordinate(60 + 8 * r) + shift, y: coordinate(61 + 8 * r) }
			for k in 0..<count {
				$points = $points.append($at)
				$at = if k % 2 == 0 {
					{ x: coordinate(62 + 8 * r + k) + shift, y: $at.y }
				} else {
					{ x: $at.x, y: coordinate(62 + 8 * r + k) }
				}
			}
			$prior = $prior.append($points)
		}
	}
	span = (copies - 1).to_f64() * width
	penalty = |b| match b % 4 {
		0 => 0
		1 => 4
		2 => 16
		_ => 300
	}
	axis = |b| match b % 3 {
		0 => Free
		1 => Horizontal
		_ => Vertical
	}
	{
		ends: { entry: axis(byte(8)), exit: axis(byte(9)) },
		start: { x: coordinate(2), y: coordinate(3) },
		finish: { x: coordinate(4) + span, y: coordinate(5) },
		boxes: $boxes,
		prior: $prior,
		bend: penalty(byte(6)),
		shared: penalty(byte(7)),
	}
}

# Add a source and sink to Dijkstra implicitly. The edges to and from
# them charge for an axis change at the respective end of the path.
reference : Case -> F64
reference = |c| {
	inside = |point, box| point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y
	boxes = c.boxes.keep_if(|box| !inside(c.start, box) and !inside(c.finish, box))
	xs = unique_values([c.start.x, c.finish.x].concat(boxes.fold([], |acc, box| acc.concat([box.min_x, box.max_x]))))
	ys = unique_values([c.start.y, c.finish.y].concat(boxes.fold([], |acc, box| acc.concat([box.min_y, box.max_y]))))
	points = xs.map(|x| ys.map(|y| { x, y })).join().keep_if(|point| !boxes.any(|box| inside(point, box)))
	start_index = points.find_first_index(|point| point == c.start) ?? 0
	finish_index = points.find_first_index(|point| point == c.finish) ?? start_index
	state_count = points.len() * 2
	start_horizontal = start_index * 2
	start_vertical = start_horizontal + 1
	start_costs = axis_costs(c.ends.entry, c.bend)
	initial_distances = (List.repeat(F64.infinity, state_count).set(start_horizontal, start_costs.horizontal) ?? []).set(start_vertical, start_costs.vertical) ?? []
	grid_walk(points, boxes, finish_index, c, initial_distances, List.repeat(False, state_count), state_count)
}

unique_values = |values| values.fold(
	[],
	|acc, value| if acc.contains(value) {
		acc
	} else {
		acc.append(value)
	},
)

# For an axis-aligned segment its bounding box is the segment.
# Intersect its projections independently of the grid search.
intersects : { a : RouteGrid.Point, b : RouteGrid.Point }, RouteGrid.Bounds -> Bool
intersects = |{ a, b }, box| {
	a.x.min(b.x) < box.max_x and a.x.max(b.x) > box.min_x
		and a.y.min(b.y) < box.max_y and a.y.max(b.y) > box.min_y
}

is_visible : { a : RouteGrid.Point, b : RouteGrid.Point }, List(RouteGrid.Bounds) -> Bool
is_visible = |{ a, b }, boxes| (a.x == b.x or a.y == b.y) and !boxes.any(|box| intersects({ a, b }, box))

is_clear : List(RouteGrid.Point), List(RouteGrid.Bounds) -> Bool
is_clear = |points, boxes| {
	for i in 1..<points.len() {
		a = points.get(i - 1) ?? crash "missing reference start"
		b = points.get(i) ?? crash "missing reference finish"
		if !is_visible({ a, b }, boxes) {
			return False
		}
	}
	True
}

shared_count = |a, b, prior| {
	zero : U64
	zero = 0
	prior.fold(
		zero,
		|count, points| points.fold_with_index(
			count,
			|n, c, i| match points.get(i + 1) {
				Ok(d) => if intersects({ a, b }, { min_x: c.x.min(d.x) - 0.000001, min_y: c.y.min(d.y) - 0.000001, max_x: c.x.max(d.x) + 0.000001, max_y: c.y.max(d.y) + 0.000001 }) {
					n + 1
				} else {
					n
				}
				Err(_) => n
			},
		),
	)
}

axis_costs : [Free, Horizontal, Vertical], F64 -> { horizontal : F64, vertical : F64 }
axis_costs = |axis, bend| {
	horizontal: if (axis == Vertical) bend else 0,
	vertical: if (axis == Horizontal) bend else 0,
}

grid_walk = |points, boxes, finish_index, c, distances, visited, fuel| {
	finish_costs = axis_costs(c.ends.exit, c.bend)
	horizontal = (distances.get(finish_index * 2) ?? F64.infinity) + finish_costs.horizontal
	vertical = (distances.get(finish_index * 2 + 1) ?? F64.infinity) + finish_costs.vertical
	sink = horizontal.min(vertical)
	chosen = distances.fold_with_index(
		{ index: 0, distance: F64.infinity },
		|best, distance, i| if (visited.get(i) ?? True) == False and distance < best.distance {
			{ index: i, distance }
		} else {
			best
		},
	)
	point_index = chosen.index // 2
	# The first arrival may face the wrong way. Stop at the sink.
	if fuel == 0 or chosen.distance >= sink {
		sink
	} else {
		from_point = points.get(point_index) ?? { x: 0, y: 0 }
		arrival_axis = chosen.index % 2
		relaxed = points.fold_with_index(
			distances,
			|state, point, i| if i == point_index or !is_visible({ a: from_point, b: point }, boxes) {
				state
			} else {
				move_axis = if from_point.y == point.y {
					0
				} else {
					1
				}
				next_state = i * 2 + move_axis
				turn = if arrival_axis == move_axis {
					0
				} else {
					c.bend
				}
				shared = shared_count(from_point, point, c.prior).to_f64() * c.shared
				candidate = chosen.distance + (point.x - from_point.x).abs() + (point.y - from_point.y).abs() + turn + shared
				if (visited.get(next_state) ?? False) == False and candidate < (state.get(next_state) ?? F64.infinity) {
					state.set(next_state, candidate) ?? []
				} else {
					state
				}
			},
		)
		grid_walk(points, boxes, finish_index, c, relaxed, visited.set(chosen.index, True) ?? [], fuel - 1)
	}
}

query : Case -> RouteGrid.Query
query = |c| {
	start: c.start,
	finish: c.finish,
	boxes: c.boxes,
	bend_penalty: c.bend,
	shared_penalty: c.shared,
	shared: RouteGrid.segment_boxes(c.prior),
	limits: RouteGrid.everywhere,
	budget: U64.highest,
	ends: c.ends,
}

search : Case -> List(RouteGrid.Point)
search = |c| RouteGrid.between(query(c))

# Count axis changes on the assembled path, including the two joins.
cost : Case, List(RouteGrid.Point) -> F64
cost = |c, points| {
	turn = |a, b| if (a == Free or b == Free or a == b) 0 else c.bend
	path = points.fold_with_index(
		{ total: 0, axis: c.ends.entry },
		|state, a, i| match points.get(i + 1) {
			Ok(b) => {
				axis = if (a.y == b.y) Horizontal else Vertical
				touching = shared_count(a, b, c.prior).to_f64() * c.shared
				length = (b.x - a.x).abs() + (b.y - a.y).abs()
				{ total: state.total + length + turn(state.axis, axis) + touching, axis }
			}
			Err(_) => state
		},
	)
	path.total + turn(path.axis, c.ends.exit)
}

## A* must agree on reachability, return a clear orthogonal path
## and match the minimum cost within rounding tolerance.
agree : Case -> Bool
agree = |c| {
	found = search(c)
	expected_cost = reference(c)
	inside = |point, box| point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y
	kept = c.boxes.keep_if(|box| !inside(c.start, box) and !inside(c.finish, box))
	if !F64.is_finite(expected_cost) or found.is_empty() {
		!F64.is_finite(expected_cost) and found.is_empty()
	} else {
		ends = found.first() == Ok(c.start) and found.last() == Ok(c.finish)
		found_cost = cost(c, found)
		ends and is_clear(found, kept) and (found_cost - expected_cost).abs() <= 0.000001 * expected_cost.abs().max(1)
	}
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	small = case(bytes, 1)
	if !agree(small) {
		crash "the A* search disagrees with the reference search"
	}
	# Dijkstra checks the optimum. With limited work, deferring moves
	# must also preserve the exact path, ties and budget exhaustion.
	budget = (bytes.get(46) ?? (bytes.get(0) ?? 0)).to_u64() % 32
	limited = { ..query(small), budget }
	if RouteGrid.between(limited) != RouteGrid.search(limited, Full) {
		crash "deferred moves changed the path or exhausted the budget"
	}
	large = case(bytes, 8)
	small_cost = allocation_calls(Star.measure!("allocations", || search(small)).stats)
	large_cost = allocation_calls(Star.measure!("allocations", || search(large)).stats)
	# Results are dropped inside each closure: the dev backend keeps a value
	# bound to `_` alive until its block ends, which would read as a leak.
	Star.expect_no_leaks!(
		|| {
			_ = search(large)
			{}
		},
	)
	small_size = small.boxes.len() + small.prior.len() + 1
	large_size = large.boxes.len() + large.prior.len() + 1
	if large_cost > small_cost * large_size * 5 // (4 * small_size) + 512 {
		crash "searching ${large_size.to_str()} boxes and routes took ${large_cost.to_str()} allocations, against ${small_cost.to_str()} for ${small_size.to_str()}"
	}
	Fuzz.keep
}

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "detour around a zero width wall", revision: "1", make: || [1, 0, 0, 1, 4, 1, 2, 0, 0, 0, 2, 0, 0, 3] }),
		Fuzz.example({ name: "short detour shares a previous route", revision: "1", make: || [1, 1, 0, 3, 8, 3, 1, 2, 0, 0, 3, 2, 3, 4].concat(List.repeat(0, 46)).concat([0, 2, 8]) }),
	],
	name: "graph-layout-route-search",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| Str.inspect(case(bytes, 1)),
})

expect {
	# Every byte pattern in a small sweep agrees with the reference.
	List.repeat(0, 64).map_with_index(|_, i| i).all(
		|seed| {
			bytes = List.repeat(0, 96).map_with_index(|_, i| ((i * 37 + seed * 101 + (i * seed) % 17) % 256).to_u8_wrap())
			c = case(bytes, 1)
			agree({ ..c, ends: free }) and (c.ends == free or agree(c))
		},
	)
}

expect {
	# An obstacle holding the start is ignored; the path still avoids the
	# other one.
	c = { ends: free, start: { x: 5, y: 5 }, finish: { x: 40, y: 5 }, boxes: [{ min_x: 0, min_y: 0, max_x: 10, max_y: 10 }, { min_x: 20, min_y: 0, max_x: 30, max_y: 20 }], prior: [[{ x: 0, y: 20 }, { x: 40, y: 20 }]], bend: 16, shared: 4 }
	agree(c) and search(c).first() == Ok(c.start) and search(c).last() == Ok(c.finish)
}

expect {
	# A zero-width obstacle still blocks a move that crosses its line.
	c = { ends: free, start: { x: 0, y: 5 }, finish: { x: 20, y: 5 }, boxes: [{ min_x: 10, min_y: 0, max_x: 10, max_y: 10 }], prior: [], bend: 16, shared: 4 }
	agree(c) and search(c).len() > 2
}

# Both elbows in an open rectangle have the same length and bend count.
# A prior connector crossing just one side breaks the tie in either direction.
expect {
	start = { x: 0.F64, y: 0.F64 }
	finish = { x: 20.F64, y: 10.F64 }
	top = [start, { x: finish.x, y: start.y }, finish]
	bottom = [start, { x: start.x, y: finish.y }, finish]
	check = |y, clear, crossed| {
		prior = [[{ x: 10, y: y - 2 }, { x: 10, y: y + 2 }]]
		c = { ends: free, start, finish, boxes: [], prior, bend: 16, shared: 4 }
		agree(c) and search(c) == clear and cost(c, clear) == 46 and cost(c, crossed) == 50
	}
	check(start.y, bottom, top) and check(finish.y, top, bottom)
}

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs

# Many wide obstacles share the same two boundaries along y. Their
# projections overlap on x, where neighboring lines share a candidate
# list. The route can follow an obstacle edge without crossing it.
expect {
	boxes = List.repeat(0, 40).map_with_index(|_, i| { min_x: i.to_f64(), max_x: 100 - i.to_f64(), min_y: 0.F64, max_y: 10.F64 })
	c = { ends: free, start: { x: 0, y: 5 }, finish: { x: 100, y: 5 }, boxes, prior: [[{ x: 0, y: 0 }, { x: 100, y: 0 }]], bend: 4, shared: 16 }
	agree(c)
}

# On an open rectangle, a single wall and staggered walls, vary the
# two terminal axes independently. On the staggered walls, finishing
# horizontally wins the free tie but adds two turns to vertical stubs.
expect {
	axes = [Free, Horizontal, Vertical]
	centered = [{ min_x: 40.F64, min_y: -10.F64, max_x: 60.F64, max_y: 10.F64 }]
	staggered = [
		{ min_x: 65, min_y: -5, max_x: 70, max_y: 5 },
		{ min_x: 30, min_y: 45, max_x: 35, max_y: 55 },
		{ min_x: 5, min_y: 20, max_x: 10, max_y: 30 },
	]
	axes.all(
		|entry| axes.all(
			|exit| {
				c = { start: { x: 0.F64, y: 0.F64 }, finish: { x: 100.F64, y: 50.F64 }, boxes: staggered, prior: [], bend: 16.F64, shared: 0.F64, ends: { entry, exit } }
				agree(c)
					and agree({ ..c, boxes: [] })
					and agree({ ..c, finish: c.start })
					and agree({ ..c, boxes: centered, finish: { x: 100, y: 0 } })
					and (entry != Vertical or exit != Vertical or cost(c, search(c)) == 182)
			},
		),
	)
}
