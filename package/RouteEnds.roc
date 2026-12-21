import Geom
import RouteIndex
import RouteSort
import RouteStrip

## Separate opposing approaches by moving one flexible port along
## its own face. The turn keeps its column and moves toward the
## next bend, so the approach keeps its length and the path shortens.
## Tip 2*i starts edge i. Tip 2*i+1 ends it.
RouteEnds :: {}.{
	separate : List(Geom.Route), Scene, (U64, U64 -> Bool) -> List(Geom.Route)
	separate = |routes, scene, flexible| {
		if routes.len() < 2 or scene.gap <= 0 {
			return routes
		}
		var $xs = []
		var $ys = []
		for i in 0..<routes.len() {
			match routes.get(i) {
				Ok(Polyline(points)) if points.len() >= 4 => {
					for tip in (2 * i)..<(2 * i + 2) {
						p = end_point(points, tip, 0)
						q = end_point(points, tip, 1)
						if p.x == q.x and p.y != q.y {
							$xs = $xs.append({ tip, row: p.x, start: p.y })
						} else if p.y == q.y and p.x != q.x {
							$ys = $ys.append({ tip, row: p.y, start: p.x })
						}
					}
				}
				_ => {}
			}
		}
		moves = proposals($xs, False, routes, scene, flexible).concat(proposals($ys, True, routes, scene, flexible))
		if moves.is_empty() {
			return routes
		}
		areas = moves.map(|m| m.area)
		counts = RouteStrip.contacts(areas, areas.len(), routes)
		var $out = routes
		for i in 0..<moves.len() {
			# The window must meet itself, the two facing approaches
			# and their two turns. Any other contact blocks the move.
			if counts.get(i) == Ok(5) {
				move = moves.get(i) ?? crash "missing move"
				edge = move.tip // 2
				points = path($out, move.tip)
				a = if (move.tip % 2 == 0) 0 else points.len() - 1
				b = if (a == 0) 1 else a - 1
				next = points.set(a, move.port) ?? []
				$out = $out.set(edge, Polyline(next.set(b, move.turn) ?? [])) ?? []
			}
		}
		$out
	}
}

Scene : { edges : List({ from : U64, to : U64 }), positions : List(Geom.Point), nodes : List({ width : F64, height : F64 }), gap : F64, obstacles : RouteIndex.Boxes }

End : { tip : U64, row : F64, start : F64 }

Move : { tip : U64, port : Geom.Point, turn : Geom.Point, area : RouteIndex.Bounds }

path : List(Geom.Route), U64 -> List(Geom.Point)
path = |routes, tip| match routes.get(tip // 2) {
	Ok(Polyline(points)) => points
	_ => crash "missing terminal path"
}

end_point : List(Geom.Point), U64, U64 -> Geom.Point
end_point = |ps, tip, k| ps.get(if (tip % 2 == 0) k else ps.len() - 1 - k) ?? crash "missing terminal point"

proposals : List(End), Bool, List(Geom.Route), Scene, (U64, U64 -> Bool) -> List(Move)
proposals = |ends, horizontal, routes, scene, flexible| {
	if ends.len() < 2 {
		return []
	}
	# An isolated pair is consecutive when ordered by its port
	# coordinates. Any intervening port would meet their approaches.
	by_start = RouteSort.by_value(ends.map(|e| e.start))
	at = |i| ends.get(by_start.get(i) ?? crash "missing port index") ?? crash "missing port"
	order = RouteSort.by_value(by_start.map(|i| (ends.get(i) ?? crash "missing port").row))
	item = |i| at(order.get(i) ?? crash "missing port order")
	var $moves = []
	for i in 1..<order.len() {
		left = item(i - 1)
		right = item(i)
		if left.row == right.row and left.tip // 2 != right.tip // 2 {
			match separate_pair(left, right, horizontal, routes, scene, flexible) {
				Some(move) => {
					$moves = $moves.append(move)
				}
				None => {}
			}
		}
	}
	$moves
}

# Work in coordinates with two horizontal approaches. The strict
# order of the four points means each turn is inside the opposite
# approach. Both paths must leave the shared row in the same direction.
separate_pair : End, End, Bool, List(Geom.Route), Scene, (U64, U64 -> Bool) -> [None, Some(Move)]
separate_pair = |left, right, horizontal, routes, scene, flexible| {
	x = |p| if (horizontal) p.x else p.y
	y = |p| if (horizontal) p.y else p.x
	point = |u, v| if (horizontal) Geom.point(u, v) else Geom.point(v, u)
	l = path(routes, left.tip)
	r = path(routes, right.tip)
	a = end_point(l, left.tip, 1)
	b = end_point(r, right.tip, 1)
	if !(left.start < x(b) and x(b) < x(a) and x(a) < right.start) {
		return None
	}
	c = end_point(l, left.tip, 2)
	d = end_point(r, right.tip, 2)
	if x(a) != x(c) or x(b) != x(d) {
		return None
	}
	# One gap for the displacement and one more for clearance.
	# Both turns must run beyond the window. Reject rounded gaps.
	row = left.row
	up = y(c) < row
	gap = scene.gap
	to = if (up) row - gap else row + gap
	limit = if (up) to - gap else to + gap
	beyond = |v| if (up) v < limit else v > limit
	if !limit.is_finite() or (to - row).abs() < gap or (limit - to).abs() < gap or !beyond(y(c)) or !beyond(y(d)) {
		return None
	}
	# Either choice separates the runs with minimum displacement.
	# Use source order to break the tie.
	for tip in [left.tip.min(right.tip), left.tip.max(right.tip)] {
		e = scene.edges.get(tip // 2) ?? crash "missing edge"
		node = if (tip % 2 == 0) e.from else e.to
		center = scene.positions.get(node) ?? crash "missing node"
		size = scene.nodes.get(node) ?? crash "missing size"
		half = (if (horizontal) size.height else size.width) / 2
		start = if (tip == left.tip) left.start else right.start
		end = if (tip == left.tip) x(a) else x(b)
		port = point(start, to)
		turn = point(end, to)
		outward = if (tip == left.tip) start > x(center) else start < x(center)
		outer = if (start < end) start - gap else start + gap
		if outer.is_finite() and outward and flexible(tip, node) and half - (to - y(center)).abs() >= gap and !RouteIndex.segment_blocked(scene.obstacles, port, turn, |id| id == node) {
			return Some({ tip, port, turn, area: RouteIndex.segment_extent(point(outer, row), point(end, limit)) })
		}
	}
	None
}

## A neighbor segment within `gap` just beyond the moved port `start`
## blocks the shift in both directions (`start < end` and `start > end`),
## while a segment outside that clearance still allows it.
expect {
	gap = 4.F64
	check = |transpose, move_right, close| {
		p = |u, v| if (transpose) Geom.point(v, u) else Geom.point(u, v)
		leg = |a, b, c, y| Polyline([p(a, y), p(b, y), p(b, 60), p(c, 60)])
		offset = if (close) gap / 2 else gap + 1
		blocker_x = if (move_right) 60 + offset else 0 - offset
		blocker = Polyline([p(blocker_x, gap), p(blocker_x, gap + 1)])
		routes = [leg(0, 28, 80, 0), leg(60, 16, -20, 0), blocker]
		positions = [p(-10, 0), p(70, 0), p(90, 60), p(-30, 60)]
		size_x = if (transpose) 40.F64 else 20.F64
		size_y = if (transpose) 20.F64 else 40.F64
		bounds = positions.map(|v| { min_x: v.x - size_x / 2 - 8, max_x: v.x + size_x / 2 + 8, min_y: v.y - size_y / 2 - 8, max_y: v.y + size_y / 2 + 8 })
		scene = {
			edges: [{ from: 0, to: 2 }, { from: 1, to: 3 }, { from: 0, to: 1 }],
			positions,
			nodes: List.repeat({ width: size_x, height: size_y }, 4),
			gap,
			obstacles: RouteIndex.boxes(bounds),
		}
		flexible = |_, node| if (move_right) node == 1 else node == 0
		actual = RouteEnds.separate(routes, scene, flexible)
		expected = if close {
			routes
		} else if move_right {
			[leg(0, 28, 80, 0), leg(60, 16, -20, gap), blocker]
		} else {
			[leg(0, 28, 80, gap), leg(60, 16, -20, 0), blocker]
		}
		actual == expected
	}
	[False, True].all(
		|transpose| [False, True].all(
			|move_right| check(transpose, move_right, True) and check(transpose, move_right, False),
		),
	)
}
