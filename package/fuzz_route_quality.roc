app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Geom
import Metrics
import Route

## Measure the finished drawing, including port assignment, lane separation
## and refinement. These small scenes have known solutions. Different paths
## can meet the same length, bend and clearance requirements.
target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "wall beyond both search windows", revision: "1", make: || [0, 32, 32, 24, 1] }),
		Fuzz.example({ name: "blocked corridor", revision: "1", make: || [0, 32, 32, 16] }),
		Fuzz.example({ name: "parallel crossings", revision: "1", make: || [1, 1, 0] }),
		Fuzz.example({ name: "parallel overlap", revision: "1", make: || [1, 1, 4] }),
		Fuzz.example({ name: "coincident ports", revision: "1", make: || [2, 0, 20] }),
		Fuzz.example({ name: "compact loop", revision: "1", make: || [2, 4, 20] }),
		Fuzz.example({ name: "quarter-unit gap", revision: "1", make: || [2, 11, 20] }),
		Fuzz.example({ name: "two loops at one port", revision: "1", make: || [2, 15, 20] }),
		Fuzz.example({ name: "loop through a waypoint", revision: "1", make: || [2, 19, 20] }),
		Fuzz.example({ name: "reverse port order", revision: "1", make: || [3, 1] }),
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
	Fuzz.keep
}

routes_for : Route.Input -> List(Geom.Route)
routes_for = |input| {
	result = match Route.layout(input, Route.default_settings) {
		Err(problems) => crash "routes_for rejected a valid fixture ${Str.inspect(problems)}"
		Ok(first) => first
	}
	if result.layout.positions != input.positions or result.layout.routes.len() != input.graph.edges.len() {
		crash "routes_for lost source alignment"
	}
	if Route.layout(input, Route.default_settings) != Ok(result) {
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

check_reversed_ports : F64 -> {}
check_reversed_ports = |upper| {
	pair = |edge, offset| [
		{ edge, endpoint: From, attachment: Fixed({ side: Right, offset }) },
		{ edge, endpoint: To, attachment: Fixed({ side: Left, offset }) },
	]
	check_parallel(2, 0, pair(0, 1 - upper).concat(pair(1, upper)))
}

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
			if compact and a.x.min(b.x) < marker.x + radius and a.x.max(b.x) > marker.x - radius and a.y.min(b.y) < marker.y + radius and a.y.max(b.y) > marker.y - radius {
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
