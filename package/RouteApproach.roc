import Geom
import RouteSort
import RouteNeighbors

## Keep nearby segments in order. On a free line, separate
## touching runs when their incident legs determine a consistent order.
RouteApproach :: {}.{
	project : List(Mark), { walls : U64, spacing : Spacing, may_touch : Bool } -> List(F64)
	project = |marks, { walls, spacing, may_touch }| {
		gap = spacing.obstacle_gap + spacing.edge_gap
		var $rows = []
		values = marks.map(|m| m.value)
		order = RouteSort.by_value(values)
		index = |i| order.get(i) ?? crash "missing approach line"
		mark = |i| marks.get(index(i)) ?? crash "missing mark"
		var $out = values
		var $previous_start = 0.U64
		var $previous_value = 0.F64
		var $previous_goal = 0.F64
		var $i = 0.U64
		var $blocked = False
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
			# A free row needs at least two pairs of corners.
			if may_touch and !$pinned and $i >= start + 4 and ($i - start) % 2 == 0 {
				$rows = $rows.append({ start, end: $i })
			}
			# Port and wall lines never move. Opposite requests on a
			# shared line would shorten one of the two approaches.
			goal = if ($pinned or ($low < value and $high > value)) value else if ($high > value) $high else $low
			{ low: left, high: right } = if start == 0 {
				{ low: 0, high: goal.min(value) }
			} else divide({ a: $previous_value, b: value, left: $previous_goal, right: goal, gap })
			if start > 0 and left > $previous_value {
				$changed = True
				for k in $previous_start..<start {
					$out = $out.set(index(k), left) ?? []
				}
			}
			to = if ($i == marks.len() and goal > value) goal else right
			if to != value {
				$changed = True
				for k in start..<$i {
					$out = $out.set(index(k), to) ?? []
				}
			}
			# A parallel edge, a wall and a port need different
			# clearances. A request limited by the full approach
			# distance can still have room to move.
			if start > 0 and (to > goal or left < $previous_goal) {
				$blocked = True
			}
			$previous_start = start
			$previous_value = value
			$previous_goal = goal
		}
		placed = if $rows.is_empty() {
			$out
		} else separate($out, { marks, order, rows: $rows, walls, spacing })
		# Splitting a chain can change the order within its row.
		result = if $blocked {
			relax(placed, { marks, order: if ($rows.is_empty()) order else RouteSort.by_value(placed), walls, spacing })
		} else placed
		if ($changed or ((!$rows.is_empty() or $blocked) and result != values)) result else []
	}

	axis = |routes, { positions, nodes, spacing, horizontal, count, may_touch }| {
		gap = spacing.obstacle_gap + spacing.edge_gap
		coord = |p| if (horizontal) p.x else p.y
		across = |p| if (horizontal) p.y else p.x
		var $marks = List.with_capacity(count)
		var $needed = may_touch

		for i in 0..<positions.len() {
			center = coord(positions.get(i) ?? crash "missing center")
			node = nodes.get(i) ?? crash "missing node"
			half = if (horizontal) node.width / 2 else node.height / 2
			along = across(positions.get(i) ?? crash "missing center")
			radius = if (horizontal) node.height / 2 else node.width / 2
			fixed = |value| { value, goal: value, along: along - radius, end: along + radius, fixed: True }
			$marks = $marks.append(fixed(center - half)).append(fixed(center + half))
		}
		for route in routes {
			match route {
				Polyline(points) => {
					last = points.len().max(1) - 1
					for i in 0..<points.len() {
						point = points.get(i) ?? crash "missing point"
						value = coord(point)
						var $goal = value
						if last >= 3 and (i == 1 or i + 1 == last) {
							port = coord(points.get(if (i == 1) 0 else last) ?? crash "missing port")
							if port != value and (port - value).abs() < gap {
								$needed = True
								$goal = if (port < value) port + gap else port - gap
							}
						}
						prior = if i == 0 {
							point
						} else points.get(i - 1) ?? crash "missing preceding turn"
						end = if (coord(prior) == value) across(prior) else across(point)
						$marks = $marks.append({ value, along: across(point), end, goal: $goal, fixed: i == 0 or i == last })
					}
				}
				_ => return routes
			}
		}
		marks = $marks
		if !$needed or marks.any(|m| !m.value.is_finite() or !m.goal.is_finite()) {
			return routes
		}
		result = RouteApproach.project(marks, { walls: 2 * positions.len(), spacing, may_touch })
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

	# A false tie flag proves no two movable spans share that
	# coordinate. Use both flags after any untracked change.
	space : List(Geom.Route), { positions : List(Geom.Point), nodes : List({ width : F64, height : F64 }), spacing : Spacing, ties : { x : Bool, y : Bool } } -> List(Geom.Route)
	space = |routes, { positions, nodes, spacing, ties }| {
		gap = spacing.obstacle_gap + spacing.edge_gap
		short = |a, b| (a.x - b.x).abs() + (a.y - b.y).abs() < gap
		needs_space = |route| match route {
			Polyline(ps) if ps.len() >= 4 => {
				at = |i| ps.get(i) ?? crash "missing turn"
				short(at(0), at(1)) or short(at(ps.len() - 1), at(ps.len() - 2))
			}
			_ => False
		}
		if !gap.is_finite() or (!ties.x and !ties.y and !routes.any(needs_space)) {
			return routes
		}
		count = routes.fold(
			2 * positions.len(),
			|n, route| match route {
				Polyline(ps) => n + ps.len()
				_ => n
			},
		)
		xs = RouteApproach.axis(routes, { positions, nodes, spacing, horizontal: True, count, may_touch: ties.x })
		RouteApproach.axis(xs, { positions, nodes, spacing, horizontal: False, count, may_touch: ties.y })
	}
}

# Limit a turn approaching a fixed port or wall. If it already has
# less than the requested room, keep the whole existing clearance.
limit : F64, F64, { stop : F64, gap : F64 } -> F64
limit = |value, goal, { stop, gap }| {
	if goal > value and stop > value {
		divide({ a: value, b: stop, left: goal, right: stop, gap }).low
	} else if goal < value and stop < value {
		divide({ a: stop, b: value, left: stop, right: goal, gap }).high
	} else goal
}

# Allow only moves that transfer length from one incident leg to
# the other. Walls and ports remain anchored. A perpendicular segment
# is represented by its two ends, so the same constraints preserve
# intersections as well as clearance to parallel segments.
relax : List(F64), { marks : List(Mark), order : List(U64), walls : U64, spacing : Spacing } -> List(F64)
relax = |values, { marks, order, walls, spacing }| {
	gap = spacing.obstacle_gap + spacing.edge_gap
	id = |i| order.get(i) ?? crash "missing sorted point"
	at = |i| values.get(i) ?? crash "missing coordinate"
	mark = |i| marks.get(i) ?? crash "missing mark"
	var $lines = []
	var $previous_wall = marks.len()
	var $needed = False
	var $i = 0.U64
	while $i < order.len() {
		first = $i
		value = at(id(first))
		line = $lines.len()
		var $fixed = False
		var $lo = value
		var $left = F64.lowest
		var $right = F64.highest
		var $hi = value
		while $i < order.len() {
			k = id($i)
			if at(k) != value {
				break
			}
			m = mark(k)
			$fixed = $fixed or m.fixed
			if m.goal < m.value {
				$lo = $lo.min(m.goal)
			} else if m.goal > m.value {
				$hi = $hi.max(m.goal)
			}
			# Every interior point has both neighbors. Keep the
			# approach bound only for its own incident ports.
			if !m.fixed {
				a = at(k - 1)
				b = at(k + 1)
				if mark(k - 1).fixed {
					if a < value {
						$left = $left.max(a)
					} else if a > value {
						$right = $right.min(a)
					}
				} else if a == value {
					incoming = at(k - 2)
					$fixed = $fixed or incoming.min(b) >= value or incoming.max(b) <= value
				}
				if mark(k + 1).fixed {
					if b < value {
						$left = $left.max(b)
					} else if b > value {
						$right = $right.min(b)
					}
				}
			}
			$i = $i + 1
		}
		request = if ($fixed or ($lo < value and $hi > value)) value else if ($hi > value) $hi else $lo
		goal = limit(value, request, { stop: if (request < value) $left else $right, gap })
		$needed = $needed or goal != value
		# Walls precede route points in stable coordinate order.
		if id(first) < walls {
			$previous_wall = line
		}
		$lines = $lines.append({ value, goal, first, end: $i, prior: $previous_wall })
	}
	if !$needed {
		return values
	}
	lines = $lines
	at_line = |i| lines.get(i) ?? crash "missing line"
	var $next = List.repeat(lines.len(), lines.len())
	var $wall = lines.len()
	for j in 0..<lines.len() {
		i = lines.len() - j - 1
		if at_line(i).prior == i {
			$wall = i
		}
		$next = $next.set(i, $wall) ?? []
	}
	pairs = constraints(lines, { marks, order, gap })
	var $limits = lines.map(|l| l.goal)
	for pair in pairs {
		a = at_line(pair.a)
		b = at_line(pair.b)
		bound = divide({ a: a.value, b: b.value, left: a.goal, right: b.goal, gap: spacing.edge_gap })
		# On an increasing path to a wall, the first neighbor
		# can be closer than the wall. Bound the turn directly
		# by the first wall at or beyond that neighbor as well.
		if a.goal > a.value {
			prior = $limits.get(pair.a) ?? crash "missing upper limit"
			wall = $next.get(pair.b) ?? crash "missing next wall"
			to = if wall < lines.len() {
				limit(a.value, bound.low, { stop: at_line(wall).value, gap: spacing.obstacle_gap })
			} else bound.low
			$limits = $limits.set(pair.a, prior.min(to)) ?? []
		}
		if b.goal < b.value {
			prior = $limits.get(pair.b) ?? crash "missing lower limit"
			to = if a.prior < lines.len() {
				limit(b.value, bound.high, { stop: at_line(a.prior).value, gap: spacing.obstacle_gap })
			} else bound.high
			$limits = $limits.set(pair.b, prior.max(to)) ?? []
		}
	}
	var $out = values
	for i in 0..<lines.len() {
		line = lines.get(i) ?? crash "missing line"
		to = $limits.get(i) ?? crash "missing limit"
		if to != line.value {
			for k in line.first..<line.end {
				$out = $out.set(id(k), to) ?? []
			}
		}
	}
	$out
}

Line : { first : U64, end : U64, value : F64, goal : F64, prior : U64 }

# If every adjacent gap that could shrink has a nearby pair,
# its constraint is necessary. Together these pairs protect the
# entire order. Otherwise use the span sweep to skip distant lines.
constraints : List(Line), { marks : List(Mark), order : List(U64), gap : F64 } -> List(RouteNeighbors.Pair)
constraints = |lines, { marks, order, gap }| {
	at = |i| lines.get(i) ?? crash "missing line"
	var $pairs = []
	for i in 1..<lines.len() {
		a = at(i - 1)
		b = at(i)
		if a.goal > a.value or b.goal < b.value {
			if !nearby(marks, { order, first: a.first, middle: b.first, end: b.end, gap }) {
				var $spans = List.with_capacity(marks.len())
				for j in 0..<lines.len() {
					l = at(j)
					for k in l.first..<l.end {
						m = marks.get(order.get(k) ?? crash "missing order") ?? crash "missing mark"
						$spans = $spans.append({ line: j, low: m.along.min(m.end), high: m.along.max(m.end) })
					}
				}
				return RouteNeighbors.pairs($spans, { count: lines.len(), gap })
			}
			$pairs = $pairs.append({ a: i - 1, b: i })
		}
	}
	$pairs
}

# Spans are in source order. A missed overlap only causes a sweep.
nearby : List(Mark), { order : List(U64), first : U64, middle : U64, end : U64, gap : F64 } -> Bool
nearby = |marks, { order, first, middle, end, gap }| {
	at = |k| marks.get(order.get(k) ?? crash "missing order") ?? crash "missing span"
	var $i = first
	var $j = middle
	while $i < middle and $j < end {
		a = at($i)
		b = at($j)
		if a.along.min(a.end) - b.along.max(b.end) > gap {
			$j = $j + 1
		} else if b.along.min(b.end) - a.along.max(a.end) > gap {
			$i = $i + 1
		} else {
			return True
		}
	}
	False
}

# Use the room between adjacent lines once. Keep the requested
# separation, or the whole existing gap if it is smaller. When
# two lines want the same space, split it equally and let either
# use what the other does not need. A line can claim space in
# only one direction, so the gaps can be solved independently.
divide : { a : F64, b : F64, left : F64, right : F64, gap : F64 } -> { low : F64, high : F64 }
divide = |{ a, b, left, right, gap }| {
	free = b - a - gap
	if free <= 0 or (left <= a and right >= b) {
		return { low: a, high: b }
	}
	x = left.max(a) - a
	y = b - right.min(b)
	l = (a + x.min((free / 2).max(free - y))).min(left.max(a))
	r = (b - y.min((free / 2).max(free - x))).max(right.min(b))
	# At large coordinates both additions can round into the gap.
	if l >= a and r <= b and l < r and r - l >= gap {
		{ low: l, high: r }
	} else {
		{ low: a, high: b }
	}
}

# Two turns compete for the same interval. Give unused space to the
# longer request. If rounding would merge the lines, move neither.
expect {
	a = 9007199254740992.F64
	divide({ a: 0, b: 20, left: 10, right: 10, gap: 8 }) == { low: 6, high: 14 }
		and divide({ a: 0, b: 20, left: 2, right: 10, gap: 8 }) == { low: 2, high: 10 }
		and divide({ a: 0, b: 20, left: 10, right: 18, gap: 8 }) == { low: 10, high: 18 }
		and divide({ a: 0, b: 4, left: 2, right: 2, gap: 8 }) == { low: 0, high: 4 }
		and divide({ a: a, b: a + 4, left: a + 2, right: a + 2, gap: 1 }) == { low: a, high: a + 4 }
}

Row : { start : U64, end : U64 }

Spacing : { obstacle_gap : F64, edge_gap : F64 }

Mark : { value : F64, along : F64, end : F64, goal : F64, fixed : Bool }

Window : { low : F64, high : F64, center : F64, gap : F64 }

# Use the projected positions as a common snapshot. Consulting a
# previously moved point could spend the space between two rows twice.
separate : List(F64), { marks : List(Mark), order : List(U64), rows : List(Row), walls : U64, spacing : Spacing } -> List(F64)
separate = |values, { marks, order, rows, walls, spacing }| {
	var $out = values
	for i in 0..<rows.len() {
		row = rows.get(i) ?? crash "missing free row"
		window = opening(values, { order, rows, row, i, walls, spacing })
		if window.low < window.high {
			$out = place_row($out, { marks, order, row, window })
		}
	}
	$out
}

# Bound each side by the nearest wall and the nearest route line.
# Between two free rows, divide gives the same rounded limits to both.
opening : List(F64), { order : List(U64), rows : List(Row), row : Row, i : U64, walls : U64, spacing : Spacing } -> Window
opening = |values, { order, rows, row, i, walls, spacing }| {
	id = |j| order.get(j) ?? crash "missing row index"
	adjacent = |j| values.get(id(j)) ?? crash "missing adjacent line"
	value = adjacent(row.start)
	gap = spacing.obstacle_gap + spacing.edge_gap
	var $low = F64.lowest
	var $high = F64.highest
	var $prior = row.start
	while $prior > 0 {
		if id($prior - 1) >= walls {
			break
		}
		$prior = $prior - 1
	}
	if $prior < row.start {
		wall = adjacent(row.start - 1)
		$low = divide({ a: wall, b: value, left: wall, right: wall, gap: spacing.obstacle_gap }).high
	}
	if $prior > 0 {
		previous = adjacent($prior - 1)
		shared = i > 0 and (rows.get(i - 1) ?? row).end == $prior
		bound = divide({ a: previous, b: value, left: if (shared) value else previous, right: previous, gap })
		$low = $low.max(bound.high)
	}
	var $next = row.end
	while $next < order.len() {
		if id($next) >= walls {
			break
		}
		$next = $next + 1
	}
	if $next > row.end {
		wall = adjacent(row.end)
		$high = divide({ a: value, b: wall, left: wall, right: wall, gap: spacing.obstacle_gap }).low
	}
	if $next < order.len() {
		following = adjacent($next)
		shared = (rows.get(i + 1) ?? row).start == $next
		bound = divide({ a: value, b: following, left: following, right: if (shared) value else following, gap })
		$high = $high.min(bound.low)
	}
	low = if (row.start == 0) value else $low
	high = if (row.end == order.len()) value else $high
	{ low, high, center: value, gap: spacing.edge_gap }
}

# Sort the spans by their lower endpoints. In a connected component
# every consecutive pair must meet at a single endpoint. Order the
# tracks by the perpendicular legs that continue from that point.
place_row : List(F64), { marks : List(Mark), order : List(U64), row : Row, window : Window } -> List(F64)
place_row = |values, { marks, order, row, window }| {
	id = |i| order.get(i) ?? crash "missing corner index"
	mark = |i| marks.get(i) ?? crash "missing row point"
	var $out = values
	n = (row.end - row.start) // 2
	at = |k| id(row.start + 2 * k)
	# Port marks pin their whole row, so an unpinned pair
	# has a preceding and following point on the same path.
	start = |k| mark(at(k)).along.min(mark(at(k) + 1).along)
	stop = |k| mark(at(k)).along.max(mark(at(k) + 1).along)
	var $sorted = True
	var $prev = F64.lowest
	for k in 0..<n {
		i = at(k)
		if id(row.start + 2 * k + 1) != i + 1 or mark(i - 1).value == mark(i).value or mark(i + 2).value == mark(i).value {
			return values
		}
		x = start(k)
		$sorted = $sorted and x >= $prev
		$prev = x
	}
	indices = if ($sorted) [] else RouteSort.by_value(List.repeat({}, n).map_with_index(|_, k| start(k)))
	item = |k| if (indices.is_empty()) k else indices.get(k) ?? crash "missing sorted span"
	var $a = 0.U64
	while $a < n {
		var $b = $a
		var $end = start(item($a))
		var $rising = False
		var $chain = True
		while $b < n {
			k = item($b)
			if start(k) > $end {
				break
			}
			i = at(k)
			enter = mark(i - 1).value
			leave = mark(i + 2).value
			rising = (enter > leave) == (mark(i).along < mark(i + 1).along)
			center = mark(i).value
			monotone = enter.min(leave) < center and enter.max(leave) > center
			$chain = $chain and monotone and ($a == $b or $rising == rising) and start(k) == $end and stop(k) > $end
			$rising = rising
			$end = $end.max(stop(k))
			$b = $b + 1
		}
		if $chain and $b > $a + 1 {
			match uniform(window, $b - $a) {
				NoRoom => {}
				Fits({ from, step }) => {
					for j in $a..<$b {
						index = at(item(j))
						rank = if ($rising) j - $a else $b - 1 - j
						pos = (from + step * rank.to_f64()).min(window.high)
						# Both points were checked against the same row.
						$out = $out.set(index, pos) ?? []
						$out = $out.set(index + 1, pos) ?? []
					}
				}
			}
		}
		$a = $b
	}
	$out
}

# Center the maximum feasible uniform gap as close as possible to the
# original line. Reject the whole chain if even one gap rounds away.
uniform : Window, U64 -> [Fits({ from : F64, step : F64 }), NoRoom]
uniform = |{ low, high, center, gap }, size| {
	count = (size - 1).to_f64()
	step = gap.min((high - low) / count)
	width = step * count
	from = (center - width / 2).min(high - width).max(low)
	if !from.is_finite() or !width.is_finite() or from > high {
		return NoRoom
	}
	# Multiplying a rounded step by the count can exceed the
	# opening by one rounding error. Bound the last point too.
	var $last = from
	for t in 1..<size {
		p = (from + step * t.to_f64()).min(high)
		if p <= $last {
			return NoRoom
		}
		$last = p
	}
	Fits({ from, step })
}

## The lower port leaves no room and a wall caps the other side.
expect {
	p = Geom.point
	routes = [Polyline([p(11.25, 173.5), p(11.25, 77.5), p(80.25, 77.5), p(80.25, 69.5)]), Polyline([p(80.25, 171), p(80.25, 77.5), p(171.25, 77.5), p(171.25, 24)])]
	moved = RouteApproach.space(routes, { ties: { x: True, y: True }, positions: [p(171.25, 100)], nodes: [{ width: 54, height: 24 }], spacing: { obstacle_gap: 8, edge_gap: 6 } })
	moved == [Polyline([p(11.25, 173.5), p(11.25, 77.5), p(80.25, 77.5), p(80.25, 69.5)]), Polyline([p(80.25, 171), p(80.25, 80), p(171.25, 80), p(171.25, 24)])]
}

## A wall can hide a port from the adjacent line. Keep the port's
## full approach even when the wall would allow a shorter one.
expect {
	p = Geom.point
	paths = [
		Polyline([p(0, 70), p(0, 24), p(20, 24), p(20, 8)]),
		Polyline([p(20, 70), p(20, 24), p(40, 24), p(40, 8)]),
	]
	after = RouteApproach.space(
		paths,
		{
			positions: [p(100, 9.5)],
			nodes: [{ width: 2, height: 1 }],
			spacing: { obstacle_gap: 8, edge_gap: 6 },
			ties: { x: False, y: True },
		},
	)
	after == [
		Polyline([p(0, 70), p(0, 22), p(20, 22), p(20, 8)]),
		Polyline([p(20, 70), p(20, 28), p(40, 28), p(40, 8)]),
	]
}

## When two requests round to the same position, neither may
## consume the shared space. A chain also needs every interior
## position to remain distinct after rounding.
expect {
	a = 9007199254740992.F64
	b = 72057594037927936.F64
	divide({ a, b: a + 4, left: a + 4, right: a, gap: 0.25 }) == { low: a, high: a + 4 }
		and uniform({ low: b - 48, high: b + 48, center: b, gap: 6 }, 3) == NoRoom
}

## A reversal or an interior overlap breaks the order implied by
## touching corners. Keep the group together in either case.
expect {
	p = Geom.point
	for next in [
		Polyline([p(20, -64), p(20, 0), p(40, 0), p(40, 64)]),
		Polyline([p(19, 64), p(19, 0), p(40, 0), p(40, -64)]),
		Polyline([p(20, 64), p(20, 0), p(40, 0), p(40, 64)]),
	] {
		paths = [Polyline([p(0, 64), p(0, 0), p(20, 0), p(20, -64)]), next]
		if RouteApproach.space(paths, { positions: [], nodes: [], spacing: { obstacle_gap: 8, edge_gap: 6 }, ties: { x: False, y: True } }) != paths {
			crash "ambiguous order"
		}
	}
	True
}
