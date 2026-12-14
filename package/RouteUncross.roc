import RouteStrip
import RouteWalls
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
		vertical = place_axis(horizontal.routes, { scene, axis: Y, capacity: $capacity })
		RouteStrip.separate(vertical.routes, horizontal.pairs.concat(vertical.pairs), scene)
	}
}

Scene : { positions : List(Geom.Point), nodes : List({ width : F64, height : F64 }), spacing : { obstacle_gap : F64, edge_gap : F64 } }

Axis : [X, Y]

Track : { x : F64, low : F64, high : F64, motion : [Wall, Pinned, Slide(Turn), Detour({ edge : U64, near : F64 })] }

Turn : { edge : U64, left : F64, right : F64, enter : F64, exit : F64 }

# Work in coordinates where the sliding leg is vertical. A horizontal
# port is a point span, so the same sweep protects ports and walls.
place_axis : List(Geom.Route), { scene : Scene, axis : Axis, capacity : U64 } -> { routes : List(Geom.Route), pairs : List(RouteStrip.Pair) }
place_axis = |routes, { scene, axis, capacity }| {
	x = |p| if (axis == X) p.x else p.y
	y = |p| if (axis == X) p.y else p.x
	var $tracks = List.with_capacity(capacity)
	var $movable = 0.U64
	for i in 0..<routes.len() {
		ps = match routes.get(i) {
			Ok(Polyline(points)) => points
			_ => return { routes, pairs: [] }
		}
		var $start = 0.U64
		while $start < ps.len() {
			a = ps.get($start) ?? crash "missing first point"
			var $end = $start
			while $end + 1 < ps.len() and x(ps.get($end + 1) ?? crash "missing turn") == x(a) {
				$end = $end + 1
			}
			if $end > $start + 1 {
				return { routes, pairs: [] }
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
		return { routes, pairs: [] }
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
		return { routes, pairs: [] }
	}
	order = RouteSort.by_value(tracks.map(|t| t.x))
	sorted = order.map(|i| tracks.get(i) ?? crash "missing sorted track")
	{ result, pairs } = resolve(sorted, scene.spacing)
	if result.is_empty() {
		return { routes, pairs }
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
			_ => return { routes, pairs: [] }
		}
	}
	{ routes: $out, pairs }
}

# For two interleaved vertical spans, each inner horizontal leg
# crosses the other span. The outer legs must stay outside it.
# When the exit of the left turn and the entry of the right turn
# lie on one row, their approaches coincide. Reverse the columns to
# separate them. The two outer rows then need at least one gap.
# If both lie on the same side of the shared row, the order on the
# two faces differs and one crossing is unavoidable in this strip.
Exchange : [Double, Direct, Mixed, Reversed(RouteStrip.Pair), None]

exchange_kind : Track, Track, F64 -> Exchange
exchange_kind = |a, b, gap| match (a.motion, b.motion) {
	(Slide(u), Slide(v)) if u.edge != v.edge and u.right > b.x and v.left < a.x => {
		rising = u.enter < v.enter and v.enter < u.exit and u.exit < v.exit
		falling = u.enter > v.enter and v.enter > u.exit and u.exit > v.exit
		if u.exit == v.enter and u.enter == v.exit {
			Reversed({ a: u.edge, b: v.edge })
		} else if a.x == b.x {
			None
		} else if (rising or falling) and (u.enter - v.exit).abs() >= gap {
			Double
		} else if u.exit == v.enter and (u.enter - v.exit).abs() >= gap {
			Direct
		} else if (u.enter < u.exit) != (v.enter < v.exit) {
			Mixed
		} else None
	}
	# For nested detours the two crossings lie on the longer span.
	# Exchanging their coordinates trades equal amounts of length.
	(Detour(u), Detour(v)) if u.edge != v.edge and a.x < b.x => {
		nested = (u.near < a.x and v.near < a.x and a.low < b.low and b.high < a.high)
			or (u.near > b.x and v.near > b.x and b.low < a.low and a.high < b.high)
		if (nested) Double else None
	}
	_ => None
}

# A blocked contact can prevent an independent double crossing
# from being removed. Prefer those exchanges, then direct contacts,
# then contacts hidden by intervening turns of opposite slope.
# Reversed rows always need a third track. Collect those pairs
# independently so both axes can share one clearance check.
choose_exchange : List(Track), List(RouteNeighbors.Pair), F64 -> { mode : Exchange, splits : List(RouteStrip.Pair) }
choose_exchange = |tracks, pairs, gap| {
	at = |i| tracks.get(i) ?? crash "missing turn"
	var $mode = None
	var $splits = []
	for { a, b } in pairs {
		match exchange_kind(at(a), at(b), gap) {
			Double => {
				$mode = Double
			}
			Reversed(pair) => {
				$splits = $splits.append(pair)
			}
			Direct if $mode != Double => {
				$mode = Direct
			}
			Mixed if $mode == None => {
				$mode = Mixed
			}
			_ => {}
		}
	}
	mode = if ($mode == Mixed and !has_shared_row(tracks)) None else $mode
	{ mode, splits: $splits }
}

Interval : { low : F64, high : F64 }

# Exchange is impossible even before other tracks are considered if
# the rightmost position of a falls short of the leftmost of b.
can_reverse : List(Track), List(Interval), { a : U64, b : U64, gap : F64 } -> Bool
can_reverse = |tracks, ranges, { a, b, gap }| {
	high = (ranges.get(a) ?? crash "missing first bound").high
	low = (ranges.get(b) ?? crash "missing second bound").low
	xa = (tracks.get(a) ?? crash "missing first track").x
	xb = (tracks.get(b) ?? crash "missing second track").x
	high - low >= (xb - xa).min(gap)
}

# Slots are positions in the original sweep. The first and last
# slot bound a block. The occupant takes this slot in the new order.
# The target is the preferred coordinate of the original track.

Slot : { first : U64, last : U64, previous : U64, occupant : U64, target : F64 }

# Turns on separate rows can be interleaved in coordinate order.
# Use the sweep links to find connected turns in the same opening.
channel_slots : List(Track), List(RouteNeighbors.Pair), { gap : F64, ranges : List(Interval), mode : Exchange } -> List(Slot)
channel_slots = |tracks, pairs, { gap, ranges, mode }| {
	n = tracks.len()
	at = |i| tracks.get(i) ?? crash "missing channel track"
	var $links = []
	var $seen = []
	var $multiple = False
	for { a, b } in pairs {
		match (at(a).motion, at(b).motion) {
			(Slide(u), Slide(v)) if (
				if mode != Double {
					u.edge != v.edge and u.right > at(b).x and v.left < at(a).x and at(a).x < at(b).x
				} else (u.left == v.left or u.right == v.right) and (u.enter < u.exit) == (v.enter < v.exit)
			) => {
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
			_ => {}
		}
	}
	var $slots = tracks.map_with_index(|t, i| { first: i, last: i, previous: i, occupant: i, target: t.x })
	if !$multiple {
		return $slots
	}
	{ labels, count } = Paths.components(Paths.adjacency(n, $links))
	by_channel = EdgeIndex.build(n, labels.map_with_index(|from, to| { from, to }), True)
	for id in 0..<count {
		lines = EdgeIndex.items(by_channel, id)
		if lines.len() > 2 {
			order = if (mode != Double) mixed_order(tracks, lines, gap) else channel_order(tracks, lines, { gap, ranges })
			# A prefix is independent as soon as it contains the same
			# tracks before and after sorting. Only link slots within a
			# minimal interval of the permutation.
			var $start = 0.U64
			var $end = 0.U64
			for rank in 0..<order.len() {
				last = lines.get(rank) ?? crash "missing last slot"
				$end = $end.max(order.get(rank) ?? crash "missing occupant")
				if $end == last {
					first = lines.get($start) ?? crash "missing first slot"
					var $previous = first
					var $earliest = 0 - F64.highest
					for j in $start..<(rank + 1) {
						line = lines.get(j) ?? crash "missing slot"
						occupant = order.get(j) ?? crash "missing occupant"
						# Every consecutive pair gets a direct spacing
						# constraint in both projections. Reject the axis
						# early if even the smaller gap cannot fit.
						if mode != Double {
							bounds = ranges.get(occupant) ?? crash "missing range"
							if $previous != line {
								prior = ($slots.get($previous) ?? crash "missing prior slot").occupant
								$earliest = $earliest + (at(prior).x - at(occupant).x).abs().min(gap)
							}
							$earliest = $earliest.max(bounds.low)
							if $earliest > bounds.high {
								return []
							}
						}
						$slots = $slots.set(line, { first, last, previous: $previous, occupant, target: at(line).x }) ?? []
						$previous = line
					}
					$start = rank + 1
				}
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

# The sparse sweep connects all turns spanning a common row, but
# an intervening turn can hide two approaches on the same row.
# Read the endpoints in column order, preserving that order on
# a row. A shared run needs an exit before an entry somewhere.
has_shared_row : List(Track) -> Bool
has_shared_row = |tracks| {
	var $rows = []
	for t in tracks {
		match t.motion {
			Slide(u) => {
				$rows = $rows.append(u.enter).append(u.exit)
			}
			_ => {}
		}
	}
	order = RouteSort.by_value($rows)
	for i in 1..<order.len() {
		a = order.get(i - 1) ?? crash "missing endpoint"
		b = order.get(i) ?? crash "missing endpoint"
		if a % 2 == 1 and b % 2 == 0 and $rows.get(a) == $rows.get(b) {
			return True
		}
	}
	False
}

# Opposite slopes spanning a common strip cross once in either
# order when all four rows differ. Keep each slope in order.
# An entry on a shared row must turn before the exit starts.
# These constraints suffice to avoid every shared row without
# introducing any pair of crossings. A cycle needs a new path.
mixed_order : List(Track), List(U64), F64 -> List(U64)
mixed_order = |tracks, lines, gap| {
	n = lines.len()
	at = |i| tracks.get(lines.get(i) ?? crash "missing line") ?? crash "missing track"
	turn = |i| match at(i).motion {
		Slide(u) => u
		_ => crash "only movable tracks"
	}
	var $low = at(0).low
	var $high = at(0).high
	var $rise = n
	var $fall = n
	var $links = []
	for i in 0..<n {
		t = at(i)
		u = turn(i)
		if u.left >= at(0).x or u.right <= at(n - 1).x or (i > 0 and at(i - 1).x >= t.x) {
			return []
		}
		$low = $low.max(t.low)
		$high = $high.min(t.high)
		rising = u.enter < u.exit
		prev = if (rising) $rise else $fall
		if prev < n {
			$links = $links.append({ from: prev, to: i })
		}
		if rising {
			$rise = i
		} else {
			$fall = i
		}
	}
	if $rise == n or $fall == n or $high <= $low {
		return []
	}
	ends = lines.map_with_index(|_, i| turn(i).enter).concat(lines.map_with_index(|_, i| turn(i).exit))
	ordered = RouteSort.by_value(ends)
	var $change = False
	for i in 1..<ordered.len() {
		a = ordered.get(i - 1) ?? crash "missing endpoint"
		b = ordered.get(i) ?? crash "missing endpoint"
		distance = (ends.get(b) ?? crash "missing end") - (ends.get(a) ?? crash "missing start")
		# Equal row positions sort with entries first. A second
		# entry or exit on the same row is outside this model.
		if distance < gap {
			if distance != 0 or a >= n or b < n or turn(a).edge == turn(b - n).edge {
				return []
			}
			$links = $links.append({ from: a, to: b - n })
			$change = $change or a > b - n
		}
	}
	if !$change {
		return []
	}
	match EdgeIndex.topological_order(n, $links, EdgeIndex.build(n, $links, True)) {
		Err(Cyclic) => []
		Ok(order) => order.map(|i| lines.get(i) ?? crash "missing track")
	}
}

# If both port orders agree and every turn crosses a common strip,
# each inversion costs exactly two crossings. Use RouteChannel's
# order without enumerating the potentially quadratic set of pairs.
channel_order : List(Track), List(U64), { gap : F64, ranges : List(Interval) } -> List(U64)
channel_order = |tracks, lines, { gap, ranges }| {
	at = |i| tracks.get(i) ?? crash "missing channel track"
	first = at(lines.first() ?? crash "missing first track")
	turn = |t| match t.motion {
		Slide(u) => u
		_ => crash "only slides are linked"
	}
	increasing = turn(first).enter < turn(first).exit
	var $left = turn(first).left
	var $right = turn(first).right
	var $low = first.low
	var $high = first.high
	var $prior = first
	var $ordered = True
	for line in lines.drop_first(1) {
		t = at(line)
		$left = $left.max(turn(t).left)
		$right = $right.min(turn(t).right)
		$ordered = $ordered and (if (increasing) $prior.low >= t.low else $prior.low <= t.low)
		$low = $low.max(t.low)
		$high = $high.min(t.high)
		$prior = t
	}
	if $ordered or $high <= $low or $left >= first.x or $right <= $prior.x {
		return []
	}
	order = RouteSort.by_value(lines.map(|i| at(i).low)).map(|i| lines.get(i) ?? crash "missing rank")
	var $previous = at(order.first() ?? crash "empty channel")
	for i in order.drop_first(1) {
		t = at(i)
		if $previous.low >= t.low or $previous.high >= t.high or t.high - $previous.low < gap {
			return []
		}
		$previous = t
	}
	desired = if (increasing) order.rev() else order
	# Adjacent ranks can be forced into the opposite order by
	# their approach bounds. Preserve each such chain as a unit.
	var $out = []
	var $start = 0.U64
	for rank in 1..<(desired.len() + 1) {
		locked = if rank < desired.len() {
			a = desired.get(rank) ?? crash "missing rank"
			b = desired.get(rank - 1) ?? crash "missing rank"
			at(a).x == at(b).x or (at(a).x < at(b).x and !can_reverse(tracks, ranges, { a, b, gap }))
		} else False
		if !locked {
			for j in $start..<rank {
				$out = $out.append(desired.get(rank - 1 - (j - $start)) ?? crash "missing rank")
			}
			$start = rank
		}
	}
	$out
}

# Walls impose bounds on individual tracks, independent of their
# order. Only walls whose padded height meets this track limit it.
movement : List(Track), { obstacle_gap : F64, approach : F64 } -> { walls : RouteWalls.Limits, ranges : List(Interval) }
movement = |tracks, { obstacle_gap, approach }| {
	n = tracks.len()
	at = |i| tracks.get(i) ?? crash "missing track"
	walls = RouteWalls.limits(
		tracks.map(
			|t| match t.motion {
				Wall => { wall: True, low: Geom.saturate(t.low - obstacle_gap), high: Geom.saturate(t.high + obstacle_gap) }
				_ => { wall: False, low: t.low, high: t.high }
			},
		),
	)
	ranges = tracks.map_with_index(
		|t, i| {
			left = walls.before.get(i) ?? crash "missing left bound"
			right = walls.after.get(i) ?? crash "missing right bound"
			lo = if (left < n) (at(left).x + obstacle_gap).min(t.x) else at(0).x
			hi = if (right < n) (at(right).x - obstacle_gap).max(t.x) else at(n - 1).x
			match t.motion {
				Slide(turn) => { low: lo.max(t.x.min(turn.left + approach)), high: hi.min(t.x.max(turn.right - approach)) }
				_ => { low: lo, high: hi }
			}
		},
	)
	{ walls, ranges }
}

# On a common strip the sweep links consecutive tracks, but
# it can also report a pair before an intervening track opens.
# For three tracks crossing one row, the nearer neighbor already
# enforces the order. The outer pair cannot exchange on its own.
adjacent_pairs : List(Track), List(RouteNeighbors.Pair) -> List(RouteNeighbors.Pair)
adjacent_pairs = |tracks, pairs| {
	if pairs.len() < 2 {
		return pairs
	}
	n = tracks.len()
	var $next = List.repeat(n, n)
	var $branching = False
	for { a, b } in pairs {
		prior = $next.get(a) ?? crash "missing turn"
		$branching = $branching or prior != n
		$next = $next.set(a, prior.min(b)) ?? []
	}
	if !$branching {
		return pairs
	}
	next = $next
	at = |i| tracks.get(i) ?? crash "missing track"
	pairs.keep_if(
		|{ a, b }| {
			i = next.get(a) ?? crash "missing neighbor"
			if i == b {
				return True
			}
			u = at(a)
			v = at(b)
			m = at(i)
			m.low.max(u.low).max(v.low) >= m.high.min(u.high).min(v.high)
		},
	)
}

# If all spans cross one interior row, each consecutive pair
# must be linked. Every other link has an intervening neighbor on
# that row and adjacent_pairs would remove it. The producer visits
# each line once in column order, so no event sweep is needed.
neighbors : List(Track), List(RouteNeighbors.Span) -> List(RouteNeighbors.Pair)
neighbors = |tracks, spans| {
	var $low = 0 - F64.highest
	var $high = F64.highest
	for span in spans {
		$low = $low.max(span.low)
		$high = $high.min(span.high)
		if $low >= $high {
			return adjacent_pairs(tracks, RouteNeighbors.pairs(spans, { count: tracks.len(), gap: 0 }))
		}
	}
	var $pairs = List.with_capacity(spans.len())
	var $prior = tracks.len()
	for span in spans {
		if $prior < tracks.len() {
			$pairs = $pairs.append({ a: $prior, b: span.line })
		}
		$prior = span.line
	}
	$pairs
}

resolve : List(Track), { obstacle_gap : F64, edge_gap : F64 } -> { result : List(F64), pairs : List(RouteStrip.Pair) }
resolve = |tracks, { obstacle_gap, edge_gap }| {
	approach = obstacle_gap + edge_gap
	if !approach.is_finite() {
		return { result: [], pairs: [] }
	}
	at = |i| tracks.get(i) ?? crash "missing constraint track"
	spans = tracks.map_with_index(|t, line| { line, low: t.low, high: t.high }).keep_if(
		|s| match at(s.line).motion {
			Wall => False
			_ => True
		},
	)
	# Discover exchanges on closed spans. A shared approach can
	# connect turns that meet only at an endpoint. Ignore points
	# during discovery, then include them when checking clearance.
	adjacent = neighbors(tracks, spans.keep_if(|s| s.high > s.low))
	{ mode, splits } = choose_exchange(tracks, adjacent, edge_gap)
	result = exchange_tracks(tracks, { adjacent, mode, spans, approach, edge_gap, obstacle_gap })
	{ result, pairs: splits }
}

exchange_tracks : List(Track), { adjacent : List(RouteNeighbors.Pair), mode : Exchange, spans : List(RouteNeighbors.Span), approach : F64, edge_gap : F64, obstacle_gap : F64 } -> List(F64)
exchange_tracks = |tracks, { adjacent, mode, spans, approach, edge_gap, obstacle_gap }| {
	n = tracks.len()
	margin = obstacle_gap.max(edge_gap)
	at = |i| tracks.get(i) ?? crash "missing constraint track"
	if mode == None {
		return []
	}
	{ walls, ranges } = movement(tracks, { obstacle_gap, approach })
	var $slots = channel_slots(tracks, adjacent, { gap: edge_gap, ranges, mode })
	if $slots.is_empty() {
		return []
	}
	var $changed = mode != Double and $slots.any(|s| s.first != s.last)
	if mode != Mixed {
		for { a, b } in adjacent {
			if exchange_kind(at(a), at(b), edge_gap) == mode {
				if can_reverse(tracks, ranges, { a, b, gap: edge_gap }) {
					$changed = True
					u = $slots.get(a) ?? crash "missing first slot"
					v = $slots.get(b) ?? crash "missing second slot"
					if u.first != v.first {
						if u.first != u.last or v.first != v.last {
							return []
						}
						$slots = $slots.set(a, { first: a, last: b, previous: a, occupant: b, target: at(a).x }) ?? []
						$slots = $slots.set(b, { first: a, last: b, previous: a, occupant: a, target: at(b).x }) ?? []
					}
				}
			}
		}
	}
	if !$changed {
		return []
	}
	# Prefer clearance even between tracks whose spans only come
	# close. If it cannot fit, preserve clearance where spans
	# meet and order nearby approaches that could overlap.
	pairs = RouteNeighbors.pairs(spans, { count: n, gap: margin })
	constraints = { tracks, spans, pairs, slots: $slots, edge_gap, obstacle_gap, approach, walls, ranges }
	full = project(constraints, Preferred)
	if !full.is_empty() {
		return full
	}
	project(constraints, Required(approach_order(tracks, spans, pairs, edge_gap)))
}

# On two disjoint slides of opposite slope, the closest horizontal
# legs face the same way. Passing each other cannot start a new
# overlap between them. If both slides span at least a gap, their
# other ends are too far apart to matter. Otherwise check both
# low ends and both high ends, the pairs that face opposite ways.
# The closed-span sweep still protects all actual intersections.
approach_order : List(Track), List(RouteNeighbors.Span), List(RouteNeighbors.Pair), F64 -> List(RouteNeighbors.Pair)
approach_order = |tracks, spans, pairs, gap| {
	direction = |i| {
		t = tracks.get(i) ?? crash "missing approach"
		match t.motion {
			Slide(u) => if (u.enter < u.exit) Increasing else Decreasing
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
	both = links(Increasing).concat(links(Decreasing))
	if !tracks.any(
		|t| match t.motion {
			Slide(_) => t.high - t.low < gap
			_ => False
		},
	) {
		return both
	}
	points = |low| RouteNeighbors.pairs(
		spans.map(
			|s| {
				y = if (low) s.low else s.high
				{ line: s.line, low: y, high: y }
			},
		),
		{ count: tracks.len(), gap },
	)
	both.concat(points(True)).concat(points(False))
}

Constraints : {
	tracks : List(Track),
	spans : List(RouteNeighbors.Span),
	pairs : List(RouteNeighbors.Pair),
	slots : List(Slot),
	edge_gap : F64,
	obstacle_gap : F64,
	approach : F64,
	walls : RouteWalls.Limits,
	ranges : List(Interval),
}

# The first graph fixes the order. The second sweep in that order
# supplies distances for the tracks that actually face each other.
project : Constraints, [Preferred, Required(List(RouteNeighbors.Pair))] -> List(F64)
project = |input, level| {
	{ tracks, spans, pairs, slots, edge_gap, obstacle_gap, .. } = input
	margin = edge_gap.max(obstacle_gap)
	n = tracks.len()
	at = |i| tracks.get(i) ?? crash "missing constraint track"
	# Redirect external links to the ends of
	# the block. If such a path went through an outside track,
	# it now forms a cycle and the placement is rejected.
	slot_at = |i| slots.get(i) ?? crash "missing track slot"
	constraints = match level {
		Preferred => pairs
		Required(required) => {
			closed = RouteNeighbors.pairs(spans, { count: n, gap: 0 })
			closed.concat(required)
		}
	}
	var $links = List.with_capacity(constraints.len())
	var $gaps = List.with_capacity(constraints.len())
	# A nearby line can hide an internal link in a sparse sweep.
	# Constrain every consecutive pair of occupants explicitly.
	for i in 0..<n {
		slot = slot_at(i)
		if slot.previous != i {
			a = slot_at(slot.previous).occupant
			b = slot.occupant
			$links = $links.append({ from: a, to: b })
			minimum = match (level, at(a).motion) {
				(Preferred, Slide(_)) => edge_gap
				_ => (at(a).x - at(b).x).abs().min(edge_gap)
			}
			$gaps = $gaps.append(minimum)
		}
	}

	for { a, b } in constraints {
		u = slot_at(a)
		v = slot_at(b)
		if u.first != v.first {
			$links = $links.append({ from: slot_at(u.last).occupant, to: slot_at(v.first).occupant })
			$gaps = $gaps.append(
				match level {
					Preferred => (at(v.last).x - at(u.first).x).min(margin)
					Required(_) => 0.F64
				},
			)
		}
	}
	first_out = EdgeIndex.build(n, $links, True)
	order = match EdgeIndex.topological_order(n, $links, first_out) {
		Err(Cyclic) => return []
		Ok(ids) => ids
	}
	out = match level {
		Preferred => first_out
		Required(_) => {
			# Order and spacing have different neighbors. A point beside
			# one turn need not face the entire block after reordering.
			id = |i| order.get(i) ?? crash "missing track"
			ordered = order.map_with_index(|i, line| { line, low: at(i).low, high: at(i).high }).keep_if(
				|s| match at(id(s.line)).motion {
					Wall => False
					_ => True
				},
			)
			for { a, b } in RouteNeighbors.pairs(ordered, { count: n, gap: 0 }) {
				from = id(a)
				to = id(b)
				$links = $links.append({ from, to })
				$gaps = $gaps.append((at(from).x - at(to).x).abs().min(edge_gap))
			}
			EdgeIndex.build(n, $links, True)
		}
	}
	links = $links
	gaps = $gaps
	place_ordered(input, { order, links, gaps, out })
}

place_ordered : Constraints, { order : List(U64), links : List({ from : U64, to : U64 }), gaps : List(F64), out : EdgeIndex.Table } -> List(F64)
place_ordered = |{ tracks, spans, pairs, slots, edge_gap, obstacle_gap, approach, walls, ranges }, { order, links, gaps, out }| {
	n = tracks.len()
	at = |i| tracks.get(i) ?? crash "missing constraint track"
	slot_at = |i| slots.get(i) ?? crash "missing track slot"
	gap = |slot| gaps.get(slot) ?? crash "missing minimum gap"
	# A detour can only exchange its coordinate with its partner.
	# Other moves could increase total length.
	exchange = |i| at(slot_at(i).occupant).x
	var $high = tracks.map_with_index(
		|t, i| match t.motion {
			Pinned | Wall => t.x
			Slide(_) => (ranges.get(i) ?? crash "missing range").high
			Detour(_) => exchange(i)
		},
	)
	var $low = tracks.map_with_index(
		|t, i| match t.motion {
			Pinned | Wall => t.x
			Slide(_) => (ranges.get(i) ?? crash "missing range").low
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
		left = walls.before.get(i) ?? crash "missing left wall"
		right = walls.after.get(i) ?? crash "missing right wall"
		if (left < n and v(i) - at(left).x < (t.x - at(left).x).min(obstacle_gap)) or (right < n and at(right).x - v(i) < (at(right).x - t.x).min(obstacle_gap)) {
			return []
		}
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
			# Within either direction use the proposed order. Two
			# legs extending the same way already ran alongside one another.
			order = RouteSort.by_value(values.sublist({ start, len: $i - start }))
			for side in 0.U64..<2 {
				for offset in order {
					j = start + offset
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

## fuzz regression: a short wall hides the middle link in a block.
## Omitting it can reverse the order again and move the third turn
## onto the side of the first box at x = 31.
expect {
	p = Geom.point
	paths = |a, b, c, d| [
		Polyline([p(0, 21), p(a, 21), p(a, 59), p(100, 59)]),
		Polyline([p(29, 24), p(b, 24), p(b, 67), p(100, 67)]),
		Polyline([p(0, 26), p(c, 26), p(c, 68), p(100, 68)]),
		Polyline([p(0, 31), p(d, 31), p(d, 71), p(100, 71)]),
	]
	RouteUncross.place(
		paths(40, 50, 51, 60),
		{
			positions: [p(26, 37), p(54, 15)],
			nodes: [{ width: 10, height: 4 }, { width: 10, height: 10 }],
			spacing: { obstacle_gap: 2, edge_gap: 6 },
		},
	) == paths(47, 41, 40, 34)
}

## An immobile pair must not cancel an independent exchange in the
## same opening. The two rightmost turns cannot exchange columns.
expect {
	p = Geom.point
	turn = |left, x, y| Polyline([p(left, y), p(x, y), p(x, y - 40), p(30, y - 40)])
	paths = |a, b| [turn(0, a, 55), turn(0, b, 50), turn(10, 20, 65), turn(10, 21, 60)]
	RouteUncross.place(paths(15, 18), { positions: [], nodes: [], spacing: { obstacle_gap: 8, edge_gap: 3 } }) == paths(17, 14)
}

## Two turns use the same row between their columns. With outer
## rows on opposite sides they can separate without crossing. With
## both above that row, separation reveals the inversion. Reject
## swaps that would recreate the shared track on the other side.
## Exchanging rows needs a third track and two extra bends.
expect {
	p = Geom.point
	scene = { positions: [], nodes: [], spacing: { edge_gap: 6, obstacle_gap: 8 } }
	paths = |a, b, row| [
		Polyline([p(0, 0), p(a, 0), p(a, 20), p(100, 20)]),
		Polyline([p(0, 20), p(b, 20), p(b, row), p(100, row)]),
	]
	place = |row| RouteUncross.place(paths(30, 70, row), scene)
	split = [Polyline([p(0, 0), p(44, 0), p(44, 10), p(56, 10), p(56, 20), p(100, 20)]), Polyline([p(0, 20), p(50, 20), p(50, 0), p(100, 0)])]
	place(40) == paths(76, 70, 40) and place(10) == paths(76, 70, 10)
		and place(0) == split and RouteUncross.place(paths(50, 50, 0), scene) == split
		and place(5) == paths(30, 70, 5)
}

## The first turn exits where the third enters. A direct swap
## would make the middle turn cross the third twice. The only
## order preserving their order while separating the approaches
## is middle, third, first. This needs at least 14 + 6 + 6 + 14
## units between the left and right ports.
expect {
	p = Geom.point
	scene = { nodes: [], positions: [], spacing: { edge_gap: 6, obstacle_gap: 8 } }
	paths = |a, b, c, end| [
		Polyline([p(12, 10), p(a, 10), p(a, 90), p(end, 90)]),
		Polyline([p(12, 80), p(b, 80), p(b, 0), p(100, 0)]),
		Polyline([p(12, 90), p(c, 90), p(c, 30), p(100, 30)]),
	]
	solve = |end| RouteUncross.place(paths(30, 36, 42, end), scene)
	solve(100) == paths(42, 30, 36, 100)
		and solve(52) == paths(38, 26, 32, 52)
		and solve(51) == paths(30, 36, 42, 51)
}

## Reflect a strip in either axis. The insertion sweep may see
## the outer turns first. Once the middle turn is present those
## outer turns cannot exchange independently. Compare the order
## of columns because more than one placement can have that order.
expect {
	scene = { nodes: [], positions: [], spacing: { edge_gap: 6, obstacle_gap: 8 } }
	for mirror in [True, False] {
		for flip in [True, False] {
			along = |x| if (mirror) 100 - x else x
			p = |x, y| Geom.point(along(x), if (flip) 80 - y else y)
			turn = |x, a, b| Polyline([p(0, a), p(x, a), p(x, b), p(100, b)])
			columns = |routes| RouteUncross.place(routes, scene).map(
				|route| match route {
					Polyline([_, a, _, _]) => along(a.x)
					_ => crash "missing turn"
				},
			)
			# The second and third approaches share row 20.
			shared = columns([turn(30, 10, 70), turn(36, 60, 20), turn(42, 20, 80), turn(48, 0, 60)])
			# The first two turns cross twice. The last is behind the
			# third and cannot join them in one exchange.
			repeated = columns([turn(30, 0, 60), turn(36, 10, 70), turn(42, 60, 0), turn(48, 20, 80)])
			if RouteSort.by_value(shared) != [0, 2, 1, 3] or RouteSort.by_value(repeated) != [1, 0, 2, 3] {
				crash "reflection changed the order of turns"
			}
		}
	}
	True
}

## Four distinct boxes exchange two rows. The common opening has
## exactly three tracks. A wall or an unrelated straight connection
## anywhere in the swept strip must veto the change.
expect {
	for horizontal in [True, False] {
		p = |x, y| if (horizontal) Geom.point(x, y) else Geom.point(y, x)
		center = |x, y| p(x, y)
		b = if (horizontal) { width: 20.F64, height: 16.F64 } else { width: 16.F64, height: 20.F64 }
		scene = { positions: [center(50, 10), center(50, 54), center(-18, 10), center(-10, 54)], nodes: List.repeat(b, 4), spacing: { edge_gap: 6, obstacle_gap: 8 } }
		# Normalized left ports differ by eight units.
		a = Polyline([p(40, 10), p(21, 10), p(21, 54), p(0, 54)])
		b_path = Polyline([p(-8, 10), p(15, 10), p(15, 54), p(40, 54)])
		clear = Polyline([p(8, 78), p(30, 78)])
		before = [a, clear, b_path]
		after = [
			Polyline([p(40, 10), p(20, 10), p(20, 54), p(0, 54)]),
			clear,
			Polyline([p(-8, 10), p(14, 10), p(14, 32), p(26, 32), p(26, 54), p(40, 54)]),
		]
		if RouteUncross.place(before, scene) != after or RouteUncross.place(before.rev(), scene) != after.rev() {
			crash "an isolated strip must keep its ports and separate the approaches"
		}
		barrier = [a, Polyline([p(0, 31), p(40, 31)]), b_path]
		blocked = { ..scene, positions: scene.positions.append(p(28, 30)), nodes: scene.nodes.append({ width: 2, height: 2 }) }
		if RouteUncross.place(barrier, scene) != barrier or RouteUncross.place(before, blocked) != before {
			crash "an unrelated segment or obstacle occupies the strip"
		}
	}
	True
}

## Every turn crosses row 10. Interleaved points leave
## holes in the line indices. Vary the opening order and compare
## the consecutive pairs with those from the general sweep.
expect {
	for i in 0.U64..<16 {
		tracks = List.repeat({}, 8).map_with_index(
			|_, j| {
				low = if (i.bitwise_and((1.U64).shl_wrap((j // 2).to_u8_wrap())) != 0) 5.F64 else 0.F64
				{ x: j.to_f64(), low, high: if (j % 2 == 0) 20.F64 else low, motion: Pinned }
			},
		)
		spans = tracks.map_with_index(|t, line| { line, low: t.low, high: t.high }).keep_if(|t| t.high > t.low)
		links = neighbors(tracks, spans)
		swept = adjacent_pairs(tracks, RouteNeighbors.pairs(spans, { count: tracks.len(), gap: 0 }))
		if links.len() != 3 or links.len() != swept.len() or !links.all(|p| swept.contains(p)) {
			crash "the initial ordering changed the strip neighbors"
		}
	}
	True
}
