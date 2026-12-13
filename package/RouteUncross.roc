import EdgeIndex
import Geom
import Paths
import RouteNeighbors
import RouteSort

## Order parallel turns to remove repeated crossings. Keep other
## overlapping spans in order. If the spacing constraints have no
## solution, leave the incoming polylines alone on that axis.
RouteUncross :: {}.{
	place : List(Geom.Route), Scene -> List(Geom.Route)
	place = |routes, scene| {
		if routes.len() < 2 or scene.spacing.edge_gap <= 0 {
			return routes
		}
		# In a simplified orthogonal path, at most half the legs
		# (rounded up) change one coordinate. Reserve the first point too.
		var $capacity = 2 * scene.positions.len()
		for route in routes {
			match route {
				Polyline(ps) => {
					$capacity = $capacity + 1 + ps.len() // 2
				}
				_ => return routes
			}
		}
		horizontal = place_axis(routes, { scene, axis: X, capacity: $capacity })
		place_axis(horizontal, { scene, axis: Y, capacity: $capacity })
	}
}

Scene : { positions : List(Geom.Point), nodes : List({ width : F64, height : F64 }), spacing : { obstacle_gap : F64, edge_gap : F64 } }

Axis : [X, Y]

Track : { x : F64, low : F64, high : F64, motion : [Wall, Pinned, Slide(Turn), Detour({ edge : U64, near : F64 })] }

Turn : { edge : U64, left : F64, right : F64, enter : F64, exit : F64 }

# Work in coordinates where the sliding leg is vertical. A horizontal
# port is a point span, so the same sweep protects ports and walls.
place_axis : List(Geom.Route), { scene : Scene, axis : Axis, capacity : U64 } -> List(Geom.Route)
place_axis = |routes, { scene, axis, capacity }| {
	x = |p| if (axis == X) p.x else p.y
	y = |p| if (axis == X) p.y else p.x
	var $tracks = List.with_capacity(capacity)
	var $movable = 0.U64
	for i in 0..<routes.len() {
		ps = match routes.get(i) {
			Ok(Polyline(points)) => points
			_ => return routes
		}
		var $start = 0.U64
		while $start < ps.len() {
			a = ps.get($start) ?? crash "missing first point"
			var $end = $start
			while $end + 1 < ps.len() and x(ps.get($end + 1) ?? crash "missing turn") == x(a) {
				$end = $end + 1
			}
			if $end > $start + 1 {
				return routes
			}
			b = ps.get($end) ?? crash "missing last point"
			var $motion = Pinned
			if $start > 0 and $end + 1 < ps.len() and y(a) != y(b) {
				l = x(ps.get($start - 1) ?? crash "missing approach")
				r = x(ps.get($end + 1) ?? crash "missing departure")
				if l.min(r) < x(a) and x(a) < l.max(r) {
					$motion = Slide({ edge: i, left: l.min(r), right: l.max(r), enter: if (l < r) y(a) else y(b), exit: if (l < r) y(b) else y(a) })
				} else {
					# Both legs return to the same side. The nearer end
					# limits how far the detour can shrink.
					$motion = Detour({ edge: i, near: if (l < x(a)) l.max(r) else l.min(r) })
				}
				$movable = $movable + 1
			}
			$tracks = $tracks.append({ x: x(a), low: y(a).min(y(b)), high: y(a).max(y(b)), motion: $motion })
			$start = $end + 1
		}
	}
	if $movable < 2 {
		return routes
	}
	for i in 0..<scene.positions.len() {
		p = scene.positions.get(i) ?? crash "missing position"
		node = scene.nodes.get(i) ?? crash "missing box"
		w = (if (axis == X) node.width else node.height) / 2
		h = (if (axis == X) node.height else node.width) / 2
		side = { x: x(p) - w, low: y(p) - h, high: y(p) + h, motion: Wall }
		$tracks = $tracks.append(side).append({ ..side, x: x(p) + w })
	}
	tracks = $tracks
	if tracks.any(|t| !t.x.is_finite() or !t.low.is_finite() or !t.high.is_finite()) {
		return routes
	}
	order = RouteSort.by_value(tracks.map(|t| t.x))
	sorted = order.map(|i| tracks.get(i) ?? crash "missing sorted track")
	result = resolve(sorted, scene.spacing)
	if result.is_empty() {
		return routes
	}
	var $values = List.repeat(0.F64, tracks.len())
	for i in 0..<order.len() {
		$values = $values.set(order.get(i) ?? crash "missing index", result.get(i) ?? crash "missing value") ?? []
	}
	var $out = List.with_capacity(routes.len())
	var $line = 0.U64
	for route in routes {
		match route {
			Polyline(ps) => {
				var $points = ps
				for i in 0..<ps.len() {
					p = ps.get(i) ?? crash "missing turn"
					if i != 0 and x(ps.get(i - 1) ?? crash "missing point") != x(p) {
						$line = $line + 1
					}
					value = $values.get($line) ?? crash "missing projected track"
					if value != x(p) {
						moved = if (axis == X) { ..p, x: value } else { ..p, y: value }
						$points = $points.set(i, moved) ?? []
					}
				}
				if !ps.is_empty() {
					$line = $line + 1
				}
				$out = $out.append(Polyline($points))
			}
			_ => return routes
		}
	}
	$out
}

# For two interleaved vertical spans, each inner horizontal leg
# crosses the other span. The outer legs must stay outside it.
lens : { a : Track, b : Track, gap : F64 } -> Bool
lens = |{ a, b, gap }| match (a.motion, b.motion) {
	(Slide(u), Slide(v)) if u.edge != v.edge and u.right > b.x and v.left < a.x and a.x < b.x => {
		rising = u.enter < v.enter and v.enter < u.exit and u.exit < v.exit
		falling = u.enter > v.enter and v.enter > u.exit and u.exit > v.exit
		(rising or falling) and (u.enter - v.exit).abs() >= gap
	}
	# For nested detours the two crossings lie on the longer span.
	# Exchanging their coordinates trades equal amounts of length.
	(Detour(u), Detour(v)) if u.edge != v.edge and a.x < b.x => {
		(u.near < a.x and v.near < a.x and a.low < b.low and b.high < a.high)
			or (u.near > b.x and v.near > b.x and b.low < a.low and a.high < b.high)
	}
	_ => False
}

# Slots are positions in the original sweep. The first and last
# slot bound a block. The occupant takes this slot in the new order.
# The target is the preferred coordinate of the original track.
Slot : { first : U64, last : U64, occupant : U64, target : F64 }

# Turns on separate rows can be interleaved in coordinate order.
# Use the sweep links to find connected turns in the same opening.
channel_slots : List(Track), List(RouteNeighbors.Pair), F64 -> List(Slot)
channel_slots = |tracks, pairs, gap| {
	n = tracks.len()
	at = |i| tracks.get(i) ?? crash "missing channel track"
	var $links = []
	var $seen = []
	var $multiple = False
	for { a, b } in pairs {
		match (at(a).motion, at(b).motion) {
			(Slide(u), Slide(v)) if u.left == v.left and u.right == v.right and (u.enter < u.exit) == (v.enter < v.exit) => {
				if at(a).high.min(at(b).high) - at(a).low.max(at(b).low) >= gap {
					# Disjoint pairs need no component traversal.
					if !$multiple {
						if $seen.is_empty() {
							$seen = List.repeat(False, n)
						}
						$multiple = ($seen.get(a) ?? False) or ($seen.get(b) ?? False)
						$seen = $seen.set(a, True) ?? []
						$seen = $seen.set(b, True) ?? []
					}
					$links = $links.append({ from: a, to: b })
				}
			}
			_ => {}
		}
	}
	var $slots = tracks.map_with_index(|t, i| { first: i, last: i, occupant: i, target: t.x })
	if !$multiple {
		return $slots
	}
	{ labels, count } = Paths.components(Paths.adjacency(n, $links))
	by_channel = EdgeIndex.build(n, labels.map_with_index(|from, to| { from, to }), True)
	for id in 0..<count {
		lines = EdgeIndex.items(by_channel, id)
		if lines.len() > 2 {
			order = channel_order(tracks, lines, gap)
			first = lines.first() ?? crash "missing first line"
			last = lines.last() ?? crash "missing last line"
			for rank in 0..<order.len() {
				line = lines.get(rank) ?? crash "missing slot"
				occupant = order.get(rank) ?? crash "missing occupant"
				$slots = $slots.set(line, { first, last, occupant, target: at(line).x }) ?? []
			}
			# Keep the old spread when the permutation already fits.
			for rank in 0..<order.len() {
				line = lines.get(rank) ?? crash "missing slot"
				occupant = order.get(rank) ?? crash "missing occupant"
				slot = $slots.get(occupant) ?? crash "missing occupant slot"
				$slots = $slots.set(occupant, { ..slot, target: at(line).x }) ?? []
			}
		}
	}
	$slots
}

# If both port orders agree and every turn crosses a common strip,
# each inversion costs exactly two crossings. Use RouteChannel's
# order without enumerating the potentially quadratic set of pairs.
channel_order : List(Track), List(U64), F64 -> List(U64)
channel_order = |tracks, lines, gap| {
	at = |i| tracks.get(i) ?? crash "missing channel track"
	first = at(lines.first() ?? crash "missing first track")
	increasing = match first.motion {
		Slide(t) => t.enter < t.exit
		_ => crash "only slides are linked"
	}
	var $low = first.low
	var $high = first.high
	var $prior = first
	var $ordered = True
	for line in lines.drop_first(1) {
		t = at(line)
		if $prior.x == t.x {
			return []
		}
		$ordered = $ordered and (if (increasing) $prior.low >= t.low else $prior.low <= t.low)
		$low = $low.max(t.low)
		$high = $high.min(t.high)
		$prior = t
	}
	if $ordered or $high - $low < gap {
		return []
	}
	order = RouteSort.by_value(lines.map(|i| at(i).low)).map(|i| lines.get(i) ?? crash "missing rank")
	var $previous = at(order.first() ?? crash "empty channel")
	for i in order.drop_first(1) {
		t = at(i)
		if $previous.low >= t.low or $previous.high >= t.high {
			return []
		}
		$previous = t
	}
	if (increasing) order.rev() else order
}

resolve : List(Track), { obstacle_gap : F64, edge_gap : F64 } -> List(F64)
resolve = |tracks, { obstacle_gap, edge_gap }| {
	n = tracks.len()
	margin = obstacle_gap.max(edge_gap)
	approach = obstacle_gap + edge_gap
	if !approach.is_finite() {
		return []
	}
	at = |i| tracks.get(i) ?? crash "missing constraint track"
	spans = tracks.map_with_index(|t, line| { line, low: t.low, high: t.high })
	pairs = RouteNeighbors.pairs(spans, { count: n, gap: margin })
	var $slots = []
	for { a, b } in pairs {
		if lens({ a: at(a), b: at(b), gap: edge_gap }) {
			if $slots.is_empty() {
				$slots = channel_slots(tracks, pairs, edge_gap)
			}
			u = $slots.get(a) ?? crash "missing first slot"
			v = $slots.get(b) ?? crash "missing second slot"
			if u.first != v.first {
				if u.first != u.last or v.first != v.last {
					return []
				}
				$slots = $slots.set(a, { first: a, last: b, occupant: b, target: at(a).x }) ?? []
				$slots = $slots.set(b, { first: a, last: b, occupant: a, target: at(b).x }) ?? []
			}
		}
	}
	if $slots.is_empty() {
		return []
	}
	# Prefer clearance even between tracks whose spans only come
	# close. If it cannot fit, preserve clearance where spans
	# meet and order nearby approaches that could overlap.
	constraints = { tracks, spans, pairs, slots: $slots, edge_gap, margin, approach }
	full = project(constraints, Preferred)
	if !full.is_empty() {
		return full
	}
	# Include a wall's clearance on both ends. A segment just
	# beyond a corner can still run into the padded box.
	closed = tracks.map_with_index(
		|t, line| {
			match t.motion {
				Wall => { line, low: Geom.saturate(t.low - obstacle_gap), high: Geom.saturate(t.high + obstacle_gap) }
				_ => { line, low: t.low, high: t.high }
			}
		},
	)
	clearance = RouteNeighbors.pairs(closed, { count: n, gap: 0 })
	project(constraints, Required({ clearance, order: approach_order(tracks, spans, pairs, edge_gap) }))
}

# On two disjoint slides of opposite slope, the closest horizontal
# legs face the same way. Passing each other cannot start a new
# overlap between them. If both slides span at least a gap, their
# other ends are too far apart to matter. Keep short and fixed
# spans in both sweeps. Actual intersections are always constrained
# separately, regardless of slope.
approach_order : List(Track), List(RouteNeighbors.Span), List(RouteNeighbors.Pair), F64 -> List(RouteNeighbors.Pair)
approach_order = |tracks, spans, pairs, gap| {
	direction = |i| {
		t = tracks.get(i) ?? crash "missing approach"
		match t.motion {
			Slide(u) if t.high - t.low >= gap => if (u.enter < u.exit) Increasing else Decreasing
			_ => Both
		}
	}
	if !pairs.any(
		|p| {
			a = direction(p.a)
			b = direction(p.b)
			a != Both and b != Both and a != b
		},
	) {
		return pairs
	}
	links = |skip| RouteNeighbors.pairs(spans.keep_if(|s| direction(s.line) != skip), { count: tracks.len(), gap })
	links(Increasing).concat(links(Decreasing))
}

Constraints : {
	tracks : List(Track),
	spans : List(RouteNeighbors.Span),
	pairs : List(RouteNeighbors.Pair),
	slots : List(Slot),
	edge_gap : F64,
	margin : F64,
	approach : F64,
}

project : Constraints, [Preferred, Required({ clearance : List(RouteNeighbors.Pair), order : List(RouteNeighbors.Pair) })] -> List(F64)
project = |{ tracks, spans, pairs, slots, edge_gap, margin, approach }, level| {
	n = tracks.len()
	at = |i| tracks.get(i) ?? crash "missing constraint track"
	# The sweep supplies a path between consecutive slots on
	# the common row. Redirect external links to the ends of
	# the block. If such a path went through an outside track,
	# it now forms a cycle and the placement is rejected.
	slot_at = |i| slots.get(i) ?? crash "missing track slot"
	# Keep the clearance links first. The remaining links carry
	# order only, even when they duplicate a clearance link.
	(clearance_count, constraints) = match level {
		Preferred => (pairs.len(), pairs)
		Required({ clearance, order: required }) => (clearance.len(), clearance.concat(required))
	}
	var $links = List.with_capacity(constraints.len())
	var $gaps = List.with_capacity(constraints.len())
	for { a, b } in constraints {
		u = slot_at(a)
		v = slot_at(b)
		if u.first == v.first {
			$links = $links.append({ from: u.occupant, to: v.occupant })
			# New neighbors might have been far apart. The old block
			# width bounds every previous pairwise gap.
			minimum = match (level, at(a).motion) {
				(Preferred, Slide(_)) => edge_gap
				_ => (at(u.last).x - at(u.first).x).min(edge_gap)
			}
			$gaps = $gaps.append(minimum)
		} else {
			$links = $links.append({ from: slot_at(u.last).occupant, to: slot_at(v.first).occupant })
			# The old span includes the original gap. Capping each
			# distance preserves the same cap along an entire path.
			minimum = if ($gaps.len() < clearance_count) (at(v.last).x - at(u.first).x).min(margin) else 0.F64
			$gaps = $gaps.append(minimum)
		}
	}
	links = $links
	gaps = $gaps
	gap = |slot| gaps.get(slot) ?? crash "missing minimum gap"
	out = EdgeIndex.build(n, links, True)
	order = match EdgeIndex.topological_order(n, links, out) {
		Err(Cyclic) => return []
		Ok(ids) => ids
	}
	# A detour can only exchange its coordinate with its partner.
	# Other moves could increase total length.
	exchange = |i| at(slot_at(i).occupant).x
	var $high = tracks.map_with_index(
		|t, i| match t.motion {
			Pinned | Wall => t.x
			Slide(turn) => t.x.max(turn.right - approach)
			Detour(_) => exchange(i)
		},
	)
	var $low = tracks.map_with_index(
		|t, i| match t.motion {
			Pinned | Wall => t.x
			Slide(turn) => t.x.min(turn.left + approach)
			Detour(_) => exchange(i)
		},
	)
	for i in order.rev() {
		var $limit = $high.get(i) ?? crash "missing upper limit"
		for slot in EdgeIndex.items(out, i) {
			e = links.get(slot) ?? crash "missing constraint"
			$limit = $limit.min(($high.get(e.to) ?? crash "missing limit") - gap(slot))
		}
		$high = $high.set(i, $limit) ?? []
	}
	for i in order {
		lo = $low.get(i) ?? crash "missing lower limit"
		hi = $high.get(i) ?? crash "missing upper limit"
		if lo > hi {
			return []
		}
		value = slot_at(i).target.max(lo).min(hi)
		if !value.is_finite() {
			return []
		}
		$low = $low.set(i, value) ?? []
		for slot in EdgeIndex.items(out, i) {
			e = links.get(slot) ?? crash "missing constraint"
			prior = $low.get(e.to) ?? crash "missing limit"
			$low = $low.set(e.to, prior.max(value + gap(slot))) ?? []
		}
	}
	values = $low
	v = |i| values.get(i) ?? crash "missing placement"
	# Adding a small clearance to a large coordinate may round back
	# to the coordinate itself. Check distances after placement too.
	for i in 0..<n {
		t = at(i)
		match t.motion {
			Pinned | Wall => {}
			Detour(turn) => {
				if (v(i) - turn.near).abs() < (t.x - turn.near).abs().min(approach) {
					return []
				}
			}
			Slide(turn) => {
				if v(i) - turn.left < (t.x - turn.left).min(approach) or turn.right - v(i) < (turn.right - t.x).min(approach) {
					return []
				}
			}
		}
	}
	for slot in 0..<links.len() {
		e = links.get(slot) ?? crash "missing constraint"
		if v(e.to) - v(e.from) < gap(slot) {
			return []
		}
	}
	# The order of two equal coordinates alone cannot show
	# whether separating them creates a new crossing or contact.
	if pairs.any(|p| at(p.a).x == at(p.b).x and v(p.a) != v(p.b)) {
		if !clear_ties(tracks, { spans, values, edge_gap }) {
			return []
		}
	}
	values
}

# An old contact must stay a contact. Sweep closed spans without
# the margin so even a point hidden behind a nearby line is tested.
# At a tie, a leg going left must end no later than a nearby leg
# going right begins. Otherwise they gain a parallel run or overlap.
clear_ties : List(Track), { spans : List(RouteNeighbors.Span), values : List(F64), edge_gap : F64 } -> Bool
clear_ties = |tracks, { spans, values, edge_gap }| {
	at = |i| tracks.get(i) ?? crash "missing tied track"
	v = |i| values.get(i) ?? crash "missing placement"
	for { a, b } in RouteNeighbors.pairs(spans, { count: tracks.len(), gap: 0 }) {
		if at(a).x == at(b).x and v(a) != v(b) {
			return False
		}
	}
	var $ends = []
	var $ids = []
	var $i = 0.U64
	while $i < tracks.len() {
		start = $i
		x = at(start).x
		$i = $i + 1
		while $i < tracks.len() {
			if at($i).x != x {
				break
			}
			$i = $i + 1
		}
		if $i > start + 1 {
			# Give all leftward ends lower indices than all rightward
			# ends in this group. A fixed span protects both directions.
			for side in 0.U64..<2 {
				for j in start..<$i {
					t = at(j)
					span = match t.motion {
						Slide(turn) => {
							y = if (side == 0) turn.enter else turn.exit
							{ line: $ids.len(), low: y, high: y }
						}
						Pinned | Wall | Detour(_) => { line: $ids.len(), low: t.low, high: t.high }
					}
					$ends = $ends.append(span)
					$ids = $ids.append(j)
				}
			}
		}
	}
	for p in RouteNeighbors.pairs($ends, { count: $ids.len(), gap: edge_gap }) {
		a = $ids.get(p.a) ?? crash "missing endpoint"
		b = $ids.get(p.b) ?? crash "missing endpoint"
		if at(a).x == at(b).x and v(a) > v(b) {
			return False
		}
	}
	True
}

## A third track crosses both spans. Moving either one past it
## would change other crossings. Keep the order when the redirected
## constraints form a cycle, or a wall leaves no room to swap.
expect {
	p = Geom.point
	a = Polyline([p(0, 0), p(30, 0), p(30, 40), p(100, 40)])
	b = Polyline([p(0, 20), p(70, 20), p(70, 60), p(100, 60)])
	c = Polyline([p(50, 10), p(50, 50)])
	fixed = [a, c, b]
	wall = { positions: [p(50, 30)], nodes: [{ width: 10, height: 10 }], spacing: { edge_gap: 6, obstacle_gap: 8 } }
	RouteUncross.place(fixed, { ..wall, positions: [], nodes: [] }) == fixed and RouteUncross.place([a, b], wall) == [a, b]
}

## Two disjoint legs may share a column. A box ending two units
## above the same bend still needs three units of clearance.
expect {
	p = Geom.point
	turn = |row, x| Polyline([p(0, row), p(x, row), p(x, row + 16), p(11, row + 16)])
	nearby = Polyline([p(6, -8), p(6, -1)])
	before = [turn(0, 5), turn(8, 6), nearby]
	after = [turn(0, 6), turn(8, 5), nearby]
	scene = { positions: [], nodes: [], spacing: { obstacle_gap: 3, edge_gap: 2 } }
	box = { ..scene, positions: [p(9, -4)], nodes: [{ width: 2, height: 4 }] }
	pair = before.take_first(2)
	RouteUncross.place(before, scene) == after and RouteUncross.place(pair, box) == pair
}

## If two legs have the same coordinate, a third track can hide a
## contact between them in the proximity sweep. Check the closed
## spans and both directions of the incident horizontal legs.
expect {
	turn = |lo, hi| { x: 20.F64, low: lo, high: hi, motion: Slide({ edge: 0.U64, left: 0.F64, right: 40.F64, enter: lo, exit: hi }) }
	check = |tracks| clear_ties(tracks, { spans: tracks.map_with_index(|t, line| { line, low: t.low, high: t.high }), values: [15, 20, 25], edge_gap: 6 })
	!check([turn(0, 15), turn(4, 7), turn(13, 25)])
		and !check([turn(0, 10), turn(20, 21), turn(14, 18)])
		and check([turn(0, 10), turn(20, 25), turn(35, 40)])
}

## Three turns share an opening. A box beside the lowest port
## limits the last turn to x ≤ 85. Keeping the original approaches
## and two six-unit gaps needs x ≥ 95. Moving the box ten units
## makes exactly one ordered placement possible.
expect {
	p = Geom.point
	paths = |a, b, c| [
		Polyline([p(69, 28), p(a, 28), p(a, 6), p(115, 6)]),
		Polyline([p(69, 33), p(b, 33), p(b, 12), p(115, 12)]),
		Polyline([p(69, 38), p(c, 38), p(c, 18), p(115, 18)]),
	]
	original = paths(86, 92, 77)
	place = |wall| RouteUncross.place(
		original,
		{
			positions: [p(wall + 40, 58)],
			nodes: [{ width: 80, height: 28 }],
			spacing: { obstacle_gap: 8, edge_gap: 6 },
		},
	)
	# A fourth path turns away. Only its left approach comes
	# close to the three turns, so it need not follow them.
	branch = Polyline([p(69, 42), p(89, 42), p(89, 58), p(103, 58)])
	alongside = RouteUncross.place(
		original.append(branch),
		{
			positions: [p(143, 58)],
			nodes: [{ width: 80, height: 28 }],
			spacing: { obstacle_gap: 8, edge_gap: 6 },
		},
	)
	place(93) == original and place(102) == original and place(103) == paths(83, 89, 95)
		and alongside == paths(83, 89, 95).append(branch)
}
