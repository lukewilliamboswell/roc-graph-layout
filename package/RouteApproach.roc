import Geom
import RouteSort
import RouteNeighbors
import RouteSeparation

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
			if (goal == value and ($low < value or $high > value)) or (start > 0 and (to > goal or left < $previous_goal)) {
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
			relax(placed, { marks, walls, spacing })
		} else placed
		if ($changed or ((!$rows.is_empty() or $blocked) and result != values)) result else []
	}

	axis = |routes, { positions, nodes, spacing, horizontal, count, may_touch }| {
		gap = spacing.obstacle_gap + spacing.edge_gap
		coord = |p| if (horizontal) p.x else p.y
		across = |p| if (horizontal) p.y else p.x
		var $marks = List.with_capacity(count)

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
		if marks.any(|m| !m.value.is_finite() or !m.goal.is_finite()) {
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
					# Share unchanged polylines. Each coordinate corresponds
					# to one point in the input, in source order.
					var $placed = points
					for i in 0..<points.len() {
						point = points.get(i) ?? crash "missing point"
						v = result.get($offset) ?? crash "missing projected approach"
						if v.to_bits() != coord(point).to_bits() {
							next = if (horizontal) { ..point, x: v } else { ..point, y: v }
							$placed = $placed.set(i, next) ?? []
						}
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
		if !gap.is_finite() {
			return routes
		}
		# A terminal leg can request room only on its own axis.
		# Moving x leaves all y coordinates unchanged.
		short = |a, b| a != b and (a - b).abs() < gap
		var $x = ties.x
		var $y = ties.y
		var $count = 2 * positions.len()
		for route in routes {
			match route {
				Polyline(ps) => {
					n = ps.len()
					$count = $count + n
					if n >= 4 and (!$x or !$y) {
						at = |i| ps.get(i) ?? crash "missing turn"
						a = at(0)
						b = at(1)
						c = at(n - 2)
						d = at(n - 1)
						$x = $x or short(a.x, b.x) or short(c.x, d.x)
						$y = $y or short(a.y, b.y) or short(c.y, d.y)
					}
				}
				_ => return routes
			}
		}
		xs = if $x {
			RouteApproach.axis(routes, { positions, nodes, spacing, horizontal: True, count: $count, may_touch: ties.x })
		} else routes
		if $y {
			RouteApproach.axis(xs, { positions, nodes, spacing, horizontal: False, count: $count, may_touch: ties.y })
		} else xs
	}
}

# Adjacent intervals on a common coordinate belong to one track
# only while their spans are connected on the transverse axis.
relax : List(F64), { marks : List(Mark), walls : U64, spacing : Spacing } -> List(F64)
relax = |values, { marks, walls, spacing }| {
	gap = spacing.obstacle_gap + spacing.edge_gap
	margin = spacing.obstacle_gap.max(spacing.edge_gap)
	at = |i| values.get(i) ?? crash "missing coordinate"
	mark = |i| marks.get(i) ?? crash "missing mark"
	starts = RouteSort.by_value(marks.map(|m| m.along.min(m.end)))
	indices = RouteSort.by_value(starts.map(at))
	id = |i| starts.get(indices.get(i) ?? crash "missing order") ?? crash "missing mark index"
	var $tracks = List.with_capacity(marks.len())
	var $spans = List.with_capacity(marks.len())
	var $ends = List.with_capacity(marks.len())
	var $needed = False
	var $i = 0.U64
	while $i < indices.len() {
		start = id($i)
		value = at(start)
		first = mark(start)
		along = first.along.min(first.end)
		var $end = along
		var $fixed = False
		var $wall = False
		var $lo = value
		var $hi = value
		var $low = (value - gap).max(F64.lowest)
		var $high = (value + gap).min(F64.highest)
		while $i < indices.len() {
			k = id($i)
			m = mark(k)
			if at(k) != value or m.along.min(m.end) - $end > margin {
				break
			}
			$end = $end.max(m.along.max(m.end))
			$fixed = $fixed or m.fixed
			$wall = $wall or k < walls
			if m.goal < m.value {
				$lo = $lo.min(m.goal)
			} else if m.goal > m.value {
				$hi = $hi.max(m.goal)
			}
			# A monotone run transfers length between incident legs.
			# A port keeps its full approach or the space it has.
			if !m.fixed {
				a = at(k - 1)
				b = at(k + 1)
				if mark(k - 1).fixed {
					if a < value {
						$low = $low.max(-RouteSeparation.before(-value, { stop: -a, gap: gap }))
					} else if a > value {
						$high = $high.min(RouteSeparation.before(value, { stop: a, gap: gap }))
					}
				} else if a == value {
					incoming = at(k - 2)
					$fixed = $fixed or incoming.min(b) >= value or incoming.max(b) <= value
				}
				if mark(k + 1).fixed {
					if b < value {
						$low = $low.max(-RouteSeparation.before(-value, { stop: -b, gap: gap }))
					} else if b > value {
						$high = $high.min(RouteSeparation.before(value, { stop: b, gap: gap }))
					}
				}
			}
			$i = $i + 1
		}
		if $fixed {
			$low = value
			$high = value
		}
		request = if ($lo < value and $hi > value) value else if ($hi > value) $hi else $lo
		goal = request.max($low).min($high)
		$needed = $needed or goal != value
		$spans = $spans.append({ line: $tracks.len(), low: along, high: $end })
		$tracks = $tracks.append({ value, low: $low, high: $high, goal, wall: $wall })
		$ends = $ends.append($i)
	}
	if !$needed {
		return values
	}
	tracks = $tracks
	spans = $spans
	simple = direct(tracks, { spans, margin })
	result = if simple.is_empty() {
		pairs = RouteNeighbors.pairs(spans, { count: tracks.len(), gap: margin })
		RouteSeparation.solve(
			tracks,
			{
				pairs,
				spacing,
				coverage: Spans(spans),
			},
		)
	} else simple
	if result.is_empty() {
		return values
	}
	var $out = values
	var $from = 0.U64
	for i in 0..<result.len() {
		end = $ends.get(i) ?? crash "missing track end"
		to = result.get(i) ?? crash "missing position"
		if to != at(id($from)) {
			for k in $from..<end {
				$out = $out.set(id(k), to) ?? []
			}
		}
		$from = end
	}
	$out
}

# If every goal fits, no neighbor needs to move on its behalf.
# A nearby adjacent wall gives a necessary limit. Check the full
# order with the larger gap, which implies every pairwise bound.
direct : List(RouteSeparation.Track), { spans : List(RouteNeighbors.Span), margin : F64 } -> List(F64)
direct = |tracks, { spans, margin }| {
	at = |i| tracks.get(i) ?? crash "missing track"
	span = |i| spans.get(i) ?? crash "missing span"
	var $out = List.with_capacity(tracks.len())
	var $last = 0.F64
	for i in 0..<tracks.len() {
		t = at(i)
		var $to = t.goal
		if (t.goal > t.value and i + 1 < tracks.len()) or (t.goal < t.value and i > 0) {
			up = t.goal > t.value
			j = if (up) i + 1 else i - 1
			w = at(j)
			if w.wall and span(i).low.max(span(j).low) - span(i).high.min(span(j).high) <= margin {
				$to = if up {
					RouteSeparation.before(t.value, { stop: w.value, gap: margin })
				} else {
					-RouteSeparation.before(-t.value, { stop: -w.value, gap: margin })
				}
			}
			$to = if (up) $to.min(t.goal) else $to.max(t.goal)
		}
		if i > 0 {
			d = t.value - at(i - 1).value
			if $to - $last < d.min(margin) or (d > 0 and $to <= $last) {
				return []
			}
		}
		$last = $to
		$out = $out.append($to)
	}
	$out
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

## Two turns compete for the same interval. Give unused space to the
## longer request. If rounding would merge the lines, move neither.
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
