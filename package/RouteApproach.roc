import Geom
import RouteSort

## Move complete coordinate lines, preserving their strict order on both
## axes. This keeps all crossings, contacts and bends, even on other edges.
RouteApproach :: {}.{
	Mark : { value : F64, goal : F64, fixed : Bool }
	# Use the room between adjacent lines once. Keep the requested
	# separation, or the whole existing gap if it is smaller. When
	# two lines want the same space, split it equally and let either
	# use what the other does not need. A line can claim space in
	# only one direction, so the gaps can be solved independently.
	divide : F64, F64, F64, F64, F64 -> (F64, F64)
	divide = |a, b, left, right, gap| {
		free = b - a - gap
		if free <= 0 or (left <= a and right >= b) {
			return (a, b)
		}
		x = left.max(a) - a
		y = b - right.min(b)
		l = (a + x.min((free / 2).max(free - y))).min(left.max(a))
		r = (b - y.min((free / 2).max(free - x))).max(right.min(b))
		# At large coordinates both additions can round into the gap.
		if l >= a and r <= b and r - l >= gap {
			(l, r)
		} else {
			(a, b)
		}
	}

	project : List(Mark), F64 -> List(F64)
	project = |marks, gap| {
		values = marks.map(|m| m.value)
		order = RouteSort.by_value(values)
		index = |i| order.get(i) ?? crash "missing approach line"
		mark = |i| marks.get(index(i)) ?? crash "missing mark"
		var $out = values
		var $previous_start = 0.U64
		var $previous_value = 0.F64
		var $previous_goal = 0.F64
		var $i = 0.U64
		var $changed = False
		while $i < marks.len() {
			start = $i
			value = mark(start).value
			var $low = value
			var $high = value
			var $pinned = False
			while $i < marks.len() {
				item = mark($i)
				if item.value != value {
					break
				}
				$pinned = $pinned or item.fixed
				$low = $low.min(item.goal)
				$high = $high.max(item.goal)
				$i = $i + 1
			}
			# Port and wall lines never move. Opposite requests on a
			# shared line would shorten one of the two approaches.
			goal = if ($pinned or ($low < value and $high > value)) value else if ($high > value) $high else $low
			(left, right) = if start == 0 {
				(0, goal.min(value))
			} else RouteApproach.divide($previous_value, value, $previous_goal, goal, gap)
			if left > $previous_value {
				for k in $previous_start..<start {
					$out = $out.set(index(k), left) ?? []
				}
				$changed = True
			}
			to = if ($i == marks.len() and goal > value) goal else right
			if to != value {
				for k in start..<$i {
					$out = $out.set(index(k), to) ?? []
				}
				$changed = True
			}
			$previous_start = start
			$previous_value = value
			$previous_goal = goal
		}
		if ($changed) $out else []
	}

	axis = |routes, positions, nodes, gap, horizontal, count| {
		coord = |p| if (horizontal) p.x else p.y
		fixed = |value| { value, goal: value, fixed: True }
		var $marks = List.with_capacity(count)
		var $needed = False
		for i in 0..<positions.len() {
			center = coord(positions.get(i) ?? crash "missing center")
			node = nodes.get(i) ?? crash "missing node"
			half = if (horizontal) node.width / 2 else node.height / 2
			$marks = $marks.append(fixed(center - half)).append(fixed(center + half))
		}
		for route in routes {
			match route {
				Polyline(points) => {
					last = points.len().max(1) - 1
					for i in 0..<points.len() {
						value = coord(points.get(i) ?? crash "missing point")
						var $goal = value
						if last >= 3 and (i == 1 or i + 1 == last) {
							port = coord(points.get(if (i == 1) 0 else last) ?? crash "missing port")
							if port != value and (port - value).abs() < gap {
								$needed = True
								$goal = if (port < value) port + gap else port - gap
							}
						}
						$marks = $marks.append({ value, goal: $goal, fixed: i == 0 or i == last })
					}
				}
				_ => return routes
			}
		}
		marks = $marks
		if !$needed or marks.any(|m| !m.value.is_finite() or !m.goal.is_finite()) {
			return routes
		}
		result = RouteApproach.project(marks, gap)
		if result.is_empty() {
			return routes
		}
		var $offset = positions.len() * 2
		var $out = List.with_capacity(routes.len())
		for route in routes {
			match route {
				Polyline(points) => {
					var $placed = List.with_capacity(points.len())
					for point in points {
						v = result.get($offset) ?? crash "missing projected approach"
						$placed = $placed.append(if (horizontal) { ..point, x: v } else { ..point, y: v })
						$offset = $offset + 1
					}
					$out = $out.append(Polyline($placed))
				}
				_ => return routes
			}
		}
		$out
	}

	space : List(Geom.Route), List(Geom.Point), List({ width : F64, height : F64 }), F64 -> List(Geom.Route)
	space = |routes, positions, nodes, gap| {
		short = |a, b| (a.x - b.x).abs() + (a.y - b.y).abs() < gap
		needs_space = |route| match route {
			Polyline(ps) if ps.len() >= 4 => {
				at = |i| ps.get(i) ?? crash "missing turn"
				short(at(0), at(1)) or short(at(ps.len() - 1), at(ps.len() - 2))
			}
			_ => False
		}
		if !gap.is_finite() or !routes.any(needs_space) {
			return routes
		}
		count = routes.fold(
			2 * positions.len(),
			|n, route| match route {
				Polyline(ps) => n + ps.len()
				_ => n
			},
		)
		xs = RouteApproach.axis(routes, positions, nodes, gap, True, count)
		RouteApproach.axis(xs, positions, nodes, gap, False, count)
	}
}

# Two turns compete for the same interval. Give unused space to the
# longer request. If rounding would merge the lines, move neither.
expect {
	a = 9007199254740992.F64
	RouteApproach.divide(0, 20, 10, 10, 8) == (6, 14)
		and RouteApproach.divide(0, 20, 2, 10, 8) == (2, 10)
		and RouteApproach.divide(0, 20, 10, 18, 8) == (10, 18)
		and RouteApproach.divide(0, 4, 2, 2, 8) == (0, 4)
		and RouteApproach.divide(a, a + 4, a + 2, a + 2, 1) == (a, a + 4)
}
