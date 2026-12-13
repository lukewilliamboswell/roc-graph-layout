app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import star.Star
import RouteIndex
import OrthogonalSweep

## The router's spatial indices answer exactly what a scan of every box or
## every route segment would. Boxes (coarse coordinates, so shared edges,
## zero-size boxes and boxes far outside the others are common) and routes
## come from the input; routes are then replaced and removed. For segments
## from the input:
##
## - `segment_blocked` agrees with testing every kept box;
## - `point_blocked` agrees with testing every kept box;
## - `boxes_meeting` and `segments_meeting` report each meeting box or
##   live segment once, and nothing else;
## - `touching` agrees with counting over every segment of every other route;
## - contact counts for both elbows and a three-leg path agree with
##   scanning the other routes one leg at a time.
## - crossing counts and shared lengths agree with a full scan.
##
## The input is also repeated as 1 and 8 side-by-side copies. Building both
## indices and asking every question of the copies may allocate at most a
## little more than 8 times as often as for one copy, and frees everything.
Shape : { boxes : List(RouteIndex.Bounds), routes : List(List(RouteIndex.Point)), queries : List({ a : RouteIndex.Point, b : RouteIndex.Point }) }

shape : List(U8), U64 -> Shape
shape = |bytes, copies| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	coordinate = |i| (byte(i) % 17).to_f64() * 10 - 30
	box_count = byte(0) % 12
	route_count = byte(1) % 6
	query_count = 1 + byte(2) % 8
	var $boxes = []
	var $routes = []
	var $queries = []
	for copy in 0..<copies {
		shift = copy.to_f64() * 200
		for k in 0..<box_count {
			x = coordinate(10 + 4 * k) + shift
			y = coordinate(11 + 4 * k)
			w = (byte(12 + 4 * k) % 4).to_f64() * 10
			h = (byte(13 + 4 * k) % 4).to_f64() * 10
			$boxes = $boxes.append({ min_x: x, min_y: y, max_x: x + w, max_y: y + h })
		}
		for r in 0..<route_count {
			count = 1 + byte(60 + r) % 5
			var $points = []
			var $at = { x: coordinate(70 + 8 * r) + shift, y: coordinate(71 + 8 * r) }
			for k in 0..<count {
				$points = $points.append($at)
				$at = if k % 2 == byte(66 + r) % 2 {
					{ x: coordinate(72 + 8 * r + k) + shift, y: $at.y }
				} else {
					{ x: $at.x, y: coordinate(72 + 8 * r + k) }
				}
			}
			$routes = $routes.append($points)
		}
		for q in 0..<query_count {
			a = { x: coordinate(120 + 4 * q) + shift, y: coordinate(121 + 4 * q) }
			b = if byte(122 + 4 * q) % 2 == 0 {
				{ x: coordinate(123 + 4 * q) + shift, y: a.y }
			} else {
				{ x: a.x, y: coordinate(123 + 4 * q) }
			}
			$queries = $queries.append({ a, b })
		}
	}
	{ boxes: $boxes, routes: $routes, queries: $queries }
}

hits = |a, b, box| RouteIndex.segment_hits(a, b, box)

## The routes after replacing every third one by its successor and removing
## every fifth, as the router does when it improves routes.
edited : Shape, RouteIndex.Strategy -> RouteIndex.Segments
edited = |s, mode| {
	first = s.routes.fold_with_index(RouteIndex.empty(mode, s.routes.len()), |acc, points, edge| RouteIndex.set_route(acc, edge, points))
	s.routes.fold_with_index(
		first,
		|acc, _, edge| if edge % 5 == 4 {
			RouteIndex.set_route(acc, edge, [])
		} else if edge % 3 == 2 {
			RouteIndex.set_route(acc, edge, s.routes.get((edge + 1) % s.routes.len()) ?? [])
		} else {
			acc
		},
	)
}

## The same routes as plain point lists.
edited_routes : Shape -> List(List(RouteIndex.Point))
edited_routes = |s| s.routes.map_with_index(
	|points, edge| if edge % 5 == 4 {
		[]
	} else if edge % 3 == 2 {
		s.routes.get((edge + 1) % s.routes.len()) ?? []
	} else {
		points
	},
)

segments_of = |points| points.map_with_index(|c, i| { c, d: points.get(i + 1) ?? c, last: i + 1 >= points.len() }).keep_if(|item| !item.last)

sorted = |ids| ids.sort_with(
	|x, y| if x < y {
		Before
	} else if x > y {
		After
	} else {
		Same
	},
)

# Compare all seven legs of the two elbows and the middle channel
# against a scan of the edited routes, independent of the index.
check_contacts : RouteIndex.Segments, { routes : List(List(RouteIndex.Point)), from : RouteIndex.Point, to : RouteIndex.Point, excluded : U64 } -> Bool
check_contacts = |index, { routes, from, to, excluded }| match RouteIndex.direct_hits(index, { from, to, excluded }) {
	Scan => True
	Cached(counts) => {
		middle = (from.y + to.y) / 2
		left = { x: from.x, y: middle }
		right = { x: to.x, y: middle }
		hv = { x: to.x, y: from.y }
		vh = { x: from.x, y: to.y }
		legs = [
			{ a: from, b: hv, count: counts.from_y },
			{ a: hv, b: to, count: counts.to_x },
			{ a: from, b: vh, count: counts.from_x },
			{ a: vh, b: to, count: counts.to_y },
			{ a: from, b: left, count: counts.enter },
			{ a: left, b: right, count: counts.middle },
			{ a: right, b: to, count: counts.leave },
		]
		legs.all(
			|leg| {
				var $expected = 0.U64
				for edge in 0..<routes.len() {
					if edge != excluded {
						for seg in segments_of(routes.get(edge) ?? []) {
							if hits(leg.a, leg.b, RouteIndex.touch_box(seg.c, seg.d)) {
								$expected = $expected + 1
							}
						}
					}
				}
				leg.count == $expected
			},
		)
	}
}

check : Shape -> Bool
check = |s| check_index(s, Hierarchy) and check_index(s, Cells(RouteIndex.grid_for(s.boxes, s.boxes.len() + s.routes.len())))

check_index : Shape, RouteIndex.Strategy -> Bool
check_index = |s, mode| {
	index = RouteIndex.boxes(s.boxes)
	skip_odd = |id| id % 2 == 1
	routes = edited_routes(s)
	segments = edited(s, mode)
	s.queries.all(
		|query| {
			a = query.a
			b = query.b
			kept = s.boxes.map_with_index(|box, id| { box, id }).keep_if(|item| !skip_odd(item.id))
			blocked = RouteIndex.segment_blocked(index, a, b, skip_odd) == kept.any(|item| hits(a, b, item.box))
			point = RouteIndex.point_blocked(index, a, skip_odd) == kept.any(|item| a.x > item.box.min_x and a.x < item.box.max_x and a.y > item.box.min_y and a.y < item.box.max_y)
			extent = RouteIndex.segment_extent(a, b)
			meeting = sorted(RouteIndex.boxes_meeting(index, extent)) == s.boxes.map_with_index(|box, id| { box, id }).keep_if(|item| RouteIndex.overlaps(extent, item.box)).map(|item| item.id)
			excluded = 1
			expected_touch = routes.fold_with_index(
				0,
				|count, points, edge| if edge == excluded {
					count
				} else {
					segments_of(points).fold(
						count,
						|n, seg| if hits(a, b, RouteIndex.touch_box(seg.c, seg.d)) {
							n + 1
						} else {
							n
						},
					)
				},
			)
			touch = RouteIndex.touching(segments, a, b, excluded) == expected_touch
			live = segments_meeting_expected(routes, extent, excluded)
			found = RouteIndex.segments_meeting(segments, extent, excluded).map(|id| { owner: segments.owners.get(id) ?? 0, position: segments.positions.get(id) ?? 0 })
			listed = found.len() == live.len() and live.all(|item| found.contains(item))
			expected = routes.fold_with_index(
				{ crossings: 0.U64, shared: 0.F64 },
				|score, points, edge| if edge == excluded {
					score
				} else {
					segments_of(points).fold(
						score,
						|total, segment| {
							other = RouteIndex.segment_extent(segment.c, segment.d)
							dx = extent.max_x.min(other.max_x) - extent.min_x.max(other.min_x)
							dy = extent.max_y.min(other.max_y) - extent.min_y.max(other.min_y)
							crosses = extent.min_x < other.max_x and other.min_x < extent.max_x and extent.min_y < other.max_y and other.min_y < extent.max_y
							{
								crossings: total.crossings + (
									if crosses {
										1
									} else {
										0
									}
								),
								shared: total.shared + (
									if dx >= 0 and dy >= 0 {
										dx + dy
									} else {
										0
									}
								),
							}
						},
					)
				},
			)
			scored = RouteIndex.score(segments, [a, b], excluded) == (
				if mode == Hierarchy {
					Ok(expected)
				} else {
					Err(OrderedSum)
				}
			)
			# Use different queries to get diagonal corners.
			corner = (s.queries.first() ?? query).a
			blocked and point and meeting and touch and listed and scored
				and check_contacts(segments, { routes, from: corner, to: b, excluded })
		},
	)
}

segments_meeting_expected = |routes, extent, excluded| routes.fold_with_index(
	[],
	|acc, points, edge| if edge == excluded {
		acc
	} else {
		segments_of(points).fold_with_index(
			acc,
			|inner, seg, position| if RouteIndex.overlaps(extent, RouteIndex.touch_box(seg.c, seg.d)) {
				inner.append({ owner: edge, position })
			} else {
				inner
			},
		)
	},
)

## Building both indices and asking every question once.
work : Shape -> U64
work = |s| {
	index = RouteIndex.boxes(s.boxes)
	segments = edited(s, Hierarchy)
	s.queries.fold(
		0,
		|acc, query| {
			blocked = if RouteIndex.segment_blocked(index, query.a, query.b, |_| False) {
				1
			} else {
				0
			}
			acc + blocked + RouteIndex.boxes_meeting(index, RouteIndex.segment_extent(query.a, query.b)).len() + RouteIndex.touching(segments, query.a, query.b, 0)
		},
	)
}

# Draw an orthogonal walk, including zero-length steps and retraced
# intervals. Compare the sweep with every nonadjacent pair. A contact
# only at the end of a segment does not count as a crossing.
walk = |bytes| {
	var $points = [{ x: 0.F64, y: 0.F64 }]
	var $p = { x: 0.F64, y: 0.F64 }
	for i in 0..<bytes.len().min(96) {
		code = (bytes.get(i) ?? 0).to_u64()
		step = (code % 17).to_f64() - 8
		$p = if code % 2 == 0 {
			{ ..$p, x: $p.x + step }
		} else {
			{ ..$p, y: $p.y + step }
		}
		$points = $points.append($p)
	}
	$points
}

simple_by_pairs : List(RouteIndex.Point) -> Bool
simple_by_pairs = |points| {
	lines = segments_of(points).map(|s| RouteIndex.segment_extent(s.c, s.d))
	for i in 0..<lines.len() {
		a = lines.get(i) ?? crash "missing first segment"
		for j in (i + 2)..<lines.len().max(i + 2) {
			b = lines.get(j) ?? crash "missing second segment"
			cross = a.min_x < b.max_x and b.min_x < a.max_x and a.min_y < b.max_y and b.min_y < a.max_y
			dx = a.max_x.min(b.max_x) - a.min_x.max(b.min_x)
			dy = a.max_y.min(b.max_y) - a.min_y.max(b.min_y)
			if cross or (dx >= 0 and dy >= 0 and dx + dy > 0) {
				return False
			}
		}
	}
	True
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	path = walk(bytes)
	if OrthogonalSweep.simple(path) != simple_by_pairs(path) {
		crash "a self-intersection check disagrees with a full scan of ${Str.inspect(path)}"
	}
	small = shape(bytes, 1)
	if !check(small) {
		crash "a spatial index disagrees with a full scan"
	}
	large = shape(bytes, 8)
	small_cost = allocation_calls(Star.measure!("allocations", || work(small)).stats)
	large_cost = allocation_calls(Star.measure!("allocations", || work(large)).stats)
	# Results are dropped inside each closure: the dev backend keeps a value
	# bound to `_` alive until its block ends, which would read as a leak.
	Star.expect_no_leaks!(
		|| {
			_ = work(large)
			{}
		},
	)
	if large_cost > small_cost * 10 + 512 {
		crash "8 copies took ${large_cost.to_str()} allocations, against ${small_cost.to_str()} for one"
	}
	Fuzz.keep
}

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "walk through an earlier leg", revision: "1", make: || [14, 29, 4, 19] }),
		Fuzz.example({
			name: "replace and remove crossing routes",
			revision: "1",
			make: || {
				boxes = [2, 5, 2].concat(List.repeat(0, 7)).concat([4, 3, 2, 2, 6, 3, 0, 2])
				lengths = [2, 2, 1, 2, 2, 0, 0, 1, 0, 1]
				paths = [1, 4, 8, 7, 0, 0, 0, 0, 5, 2, 8, 7, 0, 0, 0, 0, 2, 6, 7, 0, 0, 0, 0, 0, 6, 1, 9, 2, 0, 0, 0, 0, 1, 5, 9, 6]
				queries = [0, 4, 0, 10, 5, 0, 1, 9, 6, 2, 1, 7]
				boxes.concat(List.repeat(0, 42)).concat(lengths).concat(paths).concat(List.repeat(0, 14)).concat(queries)
			},
		}),
	],
	name: "graph-layout-route-index",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| Str.inspect(shape(bytes, 1)),
})

expect {
	List.repeat(0, 96).map_with_index(|_, i| i).all(
		|seed| {
			bytes = List.repeat(0, 160).map_with_index(|_, i| ((i * 53 + seed * 97 + (i * seed) % 23) % 256).to_u8_wrap())
			check(shape(bytes, 1)) and check(shape(bytes, 3))
		},
	)
}

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs

# Long runs with a shared port, disjoint intervals spanned by a single
# query, and repeated turns in the last bucket. Edits leave dead leaves
# below several complete trees. A query on the touching margin lists a
# segment even when it misses the open interior used for counting.
expect {
	p = |x, y| { x, y }
	routes = List.repeat(0, 33).map_with_index(
		|_, i| {
			x = (i + 1).to_f64() * 1000
			[p(0, 0), p(x, 0), p(x, 1), p(x + 2, 1), p(x + 2, 0), p(x, 0), p(x, 1), p(x, 1), p(x, 2), p(x + 2, 2), p(x + 2, 3)]
		},
	)
	[routes, routes.map_with_index(|_, i| routes.get(routes.len() - i - 1) ?? []), List.repeat(routes.first() ?? [], 33)].all(
		|paths| check({
			boxes: [],
			routes: paths,
			queries: [
				{ a: p(0, 0), b: p(0, 0) },
				{ a: p(0, 0.000001), b: p(40000, 0.000001) },
				{ a: p(40000, 1), b: p(0, 1) },
				{ a: p(0, 2), b: p(40000, 2) },
				{ a: p(1000, 4), b: p(1000, -1) },
				{ a: p(7002, -1), b: p(7002, 4) },
			],
		}),
	)
}

# The fast sum must decline cases where order can change the last bit.
expect {
	p = |x| { x, y: 0.F64 }
	index = RouteIndex.set_route(RouteIndex.segments(2), 0, [p(0), p(9007199254740992)])
	RouteIndex.score(index, [p(0), p(1.25)], 1) == Err(OrderedSum)
		and RouteIndex.score(index, [p(0), p(9007199254740992)], 1) == Err(OrderedSum)
		and RouteIndex.score(index, [p(0), p(3)], 1) == Ok({ crossings: 0, shared: 3 })
}

# The binary range tree can skip a whole empty channel. Alternating
# boxes above and below the channel instead force its grid fallback.
# Exercise a non-power-of-two leaf count and an excluded obstacle.
expect {
	[True, False].all(
		|horizontal| {
			point = |x, y| if horizontal {
				{ x, y }
			} else {
				{ x: y, y: x }
			}
			[True, False].all(
				|alternate| {
					boxes = List.repeat(0, 97).map_with_index(
						|_, i| {
							x = i.to_f64() * 20
							y = if i == 1 {
								0
							} else if alternate and i % 2 == 0 {
								-20
							} else {
								20
							}
							RouteIndex.segment_extent(point(x - 3, y - 3), point(x + 3, y + 3))
						},
					)
					check({
						boxes,
						routes: [],
						queries: [
							{ a: point(-200, 0), b: point(2400, 0) },
							{ a: point(2100, 17), b: point(-10, 17) },
							{ a: point(150, 20), b: point(1250, 20) },
							{ a: point(1220, -20), b: point(280, -20) },
							{ a: point(-400, -10), b: point(410, -10) },
						],
					})
				},
			)
		},
	)
}

# A narrow query spans rows, including cells reached by several
# links to the same segment. Removal and replacement leave dead links.
expect {
	p = |x, y| { x, y }
	routes = [
		[p(-2, 10), p(15, 10)],
		[p(5, -4), p(5, 22)],
		[p(1, 6), p(4, 6)],
		[p(1, -4), p(1, 24)],
		[p(2, 10), p(12, 10)],
		[p(5, 5), p(5, 5)],
	]
	shape_value = { boxes: [], routes, queries: [] }
	segments = edited(shape_value, Cells({ cell_width: 5, cell_height: 4, columns: 5, rows: 7, min_x: 0, min_y: 0 }))
	live = edited_routes(shape_value)
	a = p(1, 0)
	b = p(5, 20)
	fast = match RouteIndex.direct_hits(segments, { from: a, to: b, excluded: 1 }) {
		Cached(_) => True
		Scan => False
	}
	fast and RouteIndex.touching(segments, a, b, 1) == 0
		and check_contacts(segments, { routes: live, from: a, to: b, excluded: 1 })
		and check_contacts(segments, { routes: live, from: b, to: a, excluded: 1 })
		and check_contacts(segments, { routes: live, from: p(1.000001, 0), to: b, excluded: 1 })
		and RouteIndex.direct_hits(segments, { from: a, to: p(18, 20), excluded: 1 }) == Scan
		and RouteIndex.direct_hits(segments, { from: p(1, F64.highest), to: p(5, F64.highest), excluded: 1 }) == Scan
}
