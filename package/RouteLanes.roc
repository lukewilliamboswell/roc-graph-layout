import RouteSort

## Assign the fewest tracks that separate movable segments with
## overlapping interiors on the same line. Each connected group of
## intervals uses its own centered set of tracks. The router checks
## each proposed move against the rest of the drawing.
RouteLanes :: {}.{
	Segment : { edge : U64, index : U64, horizontal : Bool, coord : F64, low : F64, high : F64, movable : Bool }

	shift : F64, U64, U64, F64 -> F64
	shift = |coord, rank, count, gap| coord + (rank.to_f64() - (count - 1).to_f64() / 2) * gap

	ordered_lines : List(RouteLanes.Segment), List(F64) -> List(U64)
	ordered_lines = |segments, coords| {
		# Sort the movable coordinates together. Splitting by direction
		# afterwards keeps ties in source order on each line.
		var $rows = 0.U64
		var $columns = 0.U64
		for segment in segments {
			if segment.movable {
				if segment.horizontal {
					$rows = $rows + 1
				} else {
					$columns = $columns + 1
				}
			}
		}
		count = $rows + $columns
		if count < 2 {
			return []
		}
		ordered = if count == segments.len() {
			RouteSort.by_value(coords)
		} else {
			var $movable = List.with_capacity(count)
			var $i = 0.U64
			for segment in segments {
				if segment.movable {
					$movable = $movable.append($i)
				}
				$i = $i + 1
			}
			ids = $movable
			RouteSort.by_value(ids.map(|id| coords.get(id) ?? crash "missing coordinate")).map(|k| ids.get(k) ?? crash "missing movable segment")
		}
		if $columns == 0 or $rows == 0 {
			return ordered
		}
		# The counts reserve exactly one slot per movable segment.
		var $grouped = List.repeat(0.U64, count)
		var $vertical = 0.U64
		var $horizontal = $columns
		for id in ordered {
			if (segments.get(id) ?? crash "missing segment").horizontal {
				$grouped = $grouped.set($horizontal, id) ?? []
				$horizontal = $horizontal + 1
			} else {
				$grouped = $grouped.set($vertical, id) ?? []
				$vertical = $vertical + 1
			}
		}
		$grouped
	}

	# An isolated pair of turns has two possible track orders. For
	# inverted ports both orders cross once. Between the tracks, the
	# earlier turn's exit runs beside the later turn's entrance.
	# Choose the larger clearance and keep the existing order on ties.
	pair = |coords, windows, segments, i, j| {
		a = segments.get(i) ?? crash "missing turn"
		b = segments.get(j) ?? crash "missing neighbor"
		match (RouteLanes.passage(segments, i, a), RouteLanes.passage(segments, j, b)) {
			(Through(u), Through(v)) if a.edge != b.edge and RouteLanes.is_inverted(u, v) => {
				x = coords.get(i) ?? crash "missing lane"
				y = coords.get(j) ?? crash "missing lane"
				first = (u.exit - v.enter).abs()
				second = (v.exit - u.enter).abs()
				out = if (x < y and first < second) or (y < x and second < first) {
					(coords.set(i, y) ?? []).set(j, x) ?? []
				} else coords
				# When the lower edge index moves, its partner is still
				# on the original line. The common opening bounds the
				# moves that reveal their crossing.
				edge = a.edge.min(b.edge)
				limits = if windows.is_empty() {
					last = segments.last() ?? crash "missing final segment"
					List.repeat({ low: 0.F64, high: 0.F64 }, last.edge + 1)
				} else windows
				(out, limits.set(edge, { low: u.left.max(v.left), high: u.right.min(v.right) }) ?? [])
			}
			_ => (coords, windows)
		}
	}

	place_line : List(F64), List(Window), { segments : List(Segment), line : List(U64), gap : F64 } -> { coords : List(F64), windows : List(Window), touching : Bool }
	place_line = |coords, windows, { segments, line, gap }| {
		var $windows = windows
		var $result = coords
		id_at = |k| line.get(k) ?? crash "missing segment on line"
		first = segments.get(id_at(0)) ?? crash "missing first segment"
		var $latest = first.low
		var $earliest = first.high
		var $forward = True
		var $backward = True
		var $apart = True
		var $touching = False
		var $prev = first
		for k in 1..<line.len() {
			s = segments.get(id_at(k)) ?? crash "missing segment"
			$latest = $latest.max(s.low)
			$earliest = $earliest.min(s.high)
			$forward = $forward and $prev.low <= s.low and $prev.high <= s.high
			$backward = $backward and $prev.low > s.low and $prev.high > s.high
			$apart = $apart and ($prev.high <= s.low or s.high <= $prev.low)
			$touching = $touching or $prev.high == s.low or s.high == $prev.low
			$prev = s
		}
		if $latest < $earliest {
			# Each interval needs its own track.
			for k in 0..<line.len() {
				id = id_at(k)
				$result = $result.set(id, RouteLanes.shift((segments.get(id) ?? crash "missing segment").coord, k, line.len(), gap)) ?? []
			}
			if line.len() == 2 {
				(out, limits) = RouteLanes.pair($result, $windows, segments, id_at(0), id_at(1))
				return { coords: out, windows: limits, touching: False }
			}
			return { coords: $result, windows: $windows, touching: False }
		}

		# Sweep starts and ends independently. When both streams
		# already agree, read the input in the appropriate direction.
		n = line.len()
		ordered = $forward or $backward
		if ordered and $apart {
			return { coords: $result, windows: $windows, touching: $touching }
		}
		lows = if (ordered) [] else RouteSort.by_value(line.map(|id| (segments.get(id) ?? crash "missing segment").low))
		highs = if (ordered) [] else RouteSort.by_value(line.map(|id| (segments.get(id) ?? crash "missing segment").high))
		backward = $backward
		at = |order, i| if ordered {
			if (backward) n - 1 - i else i
		} else order.get(i) ?? crash "missing endpoint"
		segment = |i| segments.get(id_at(i)) ?? crash "missing segment"

		# Each end releases its track once. Reuse the earliest free
		# track, including one ending exactly at the new start. A new
		# track is necessary only when all existing tracks are busy.
		var $tracks = List.repeat(0.U64, n)
		var $start = 0.U64
		while $start < n {
			# The first interval opens track zero. Its slot already holds zero.
			var $limit = $start + 1
			var $reuse = $start
			var $far = segment(at(lows, $start)).high
			var $count = 1.U64
			while $limit < n {
				index = at(lows, $limit)
				s = segment(index)
				if s.low >= $far {
					# The next component may touch this one without
					# sharing any length. Preserve that distinction.
					$touching = $touching or s.low == $far
					break
				}
				$far = $far.max(s.high)
				end = at(highs, $reuse)
				track = if segment(end).high <= s.low {
					$reuse = $reuse + 1
					$tracks.get(end) ?? crash "missing released track"
				} else {
					$count = $count + 1
					$count - 1
				}
				# Both streams permute the same n local indices.
				$tracks = $tracks.set(index, track) ?? []
				$limit = $limit + 1
			}
			if $count > 1 {
				for i in $start..<$limit {
					index = at(lows, i)
					rank = $tracks.get(index) ?? crash "missing track"
					id = id_at(index)
					$result = $result.set(id, RouteLanes.shift(segment(index).coord, rank, $count, gap)) ?? []
				}
			}
			if $limit == $start + 2 {
				(out, limits) = RouteLanes.pair($result, $windows, segments, id_at(at(lows, $start)), id_at(at(lows, $start + 1)))
				$result = out
				$windows = limits
			}
			$start = $limit
		}
		{ coords: $result, windows: $windows, touching: $touching }
	}

	## The lane coordinate of every segment, index-aligned with `segments`,
	## which must be listed in order of edge and then of segment index.
	lanes : List(Segment), F64 -> List(F64)
	lanes = |segments, gap| RouteLanes.spread(segments, gap).coords

	Ties : { x : Bool, y : Bool }
	spread : List(Segment), F64 -> { order : List(U64), coords : List(F64), windows : List(Window), ties : Ties }
	spread = |segments, gap| {
		coords = segments.map(|segment| segment.coord)
		order = RouteLanes.ordered_lines(segments, coords)
		var $windows = []
		var $columns = False
		var $rows = False
		var $result = coords
		var $start = 0
		while $start < order.len() {
			first = segments.get(order.get($start) ?? crash "missing line") ?? crash "missing route segment"
			var $end = $start + 1
			while $end < order.len() {
				next = segments.get(order.get($end) ?? crash "missing line") ?? crash "missing route segment"
				if next.coord != first.coord or next.horizontal != first.horizontal {
					break
				}
				$end = $end + 1
			}
			if $end > $start + 1 {
				line = order.sublist({ start: $start, len: $end - $start })
				placed = RouteLanes.place_line($result, $windows, { segments, line, gap })
				$result = placed.coords
				$windows = placed.windows
				if placed.touching {
					$columns = $columns or !first.horizontal
					$rows = $rows or first.horizontal
				}
			}
			$start = $end
		}
		{ order, coords: $result, windows: $windows, ties: { x: $columns, y: $rows } }
	}

	# Normalize a monotone two-bend path from left to right
	# (or top to bottom), regardless of which end owns the arrow.
	Passage : { left : F64, right : F64, enter : F64, exit : F64, forward : Bool }

	passage : List(Segment), U64, Segment -> [None, Through(Passage)]
	passage = |segments, i, mid| {
		if mid.index != 1 or i == 0 or i + 1 >= segments.len() {
			return None
		}
		first = segments.get(i - 1) ?? crash "missing approach"
		last = segments.get(i + 1) ?? crash "missing departure"
		if first.edge != mid.edge or last.edge != mid.edge or last.movable or first.horizontal == mid.horizontal or last.horizontal == mid.horizontal or first.high <= first.low or last.high <= last.low {
			return None
		}
		if first.high == mid.coord and last.low == mid.coord {
			Through({ left: first.low, right: last.high, enter: first.coord, exit: last.coord, forward: True })
		} else if first.low == mid.coord and last.high == mid.coord {
			Through({ left: last.low, right: first.high, enter: last.coord, exit: first.coord, forward: False })
		} else {
			None
		}
	}

	# Strictly inverted port orders force one crossing in either
	# track order. Equal rows can leave a shared approach instead.
	is_inverted : Passage, Passage -> Bool
	is_inverted = |a, b| {
		((a.enter < b.enter and a.exit > b.exit) or (a.enter > b.enter and a.exit < b.exit))
			and a.enter != b.exit and a.exit != b.enter
	}

	Window : { low : F64, high : F64 }

	# At a crossing, separate opposite turns so readers can follow
	# both lines. The router checks both proposed moves for obstacles.
	opposed : List(Segment), List(U64), F64, F64, List(F64) -> List(F64)
	opposed = |segments, order, gap, clearance, coords| {
		var $coords = coords
		for k in 1..<order.len() {
			i = order.get(k - 1) ?? crash "lower track"
			j = order.get(k) ?? crash "upper track"
			a = segments.get(i) ?? crash "missing lower track"
			b = segments.get(j) ?? crash "missing upper track"
			distance = b.coord - a.coord
			near = a.horizontal == b.horizontal and distance > 0 and distance < gap
			if near and a.low < b.high and b.low < a.high and $coords.get(i) == Ok(a.coord) and $coords.get(j) == Ok(b.coord) {
				match (RouteLanes.passage(segments, i, a), RouteLanes.passage(segments, j, b)) {
					(Through(u), Through(v)) if u.forward != v.forward => {
						step = (gap - distance) / 2
						low = a.coord - step
						high = b.coord + step
						if low >= u.left + clearance and high <= v.right - clearance and low.is_finite() and high.is_finite() {
							$coords = $coords.set(i, low) ?? []
							$coords = $coords.set(j, high) ?? []
						}
					}
					_ => {}
				}
			}
		}
		$coords
	}

	# Distances are measured away from the shared node. Near and
	# far are the coordinates of its port and the leg after the turn.
	Branch : { middle : U64, near : F64, far : F64, origin : F64, limit : F64, other : U64, detour : Bool, shared : Bool }

	# Normalize both axes. The outside branch bends closest to
	# the shared node, followed by progressively shorter branches.
	fan : List(Branch), F64, F64, F64, F64, List(F64) -> List(F64)
	fan = |branches, sign, gap, clearance, limit, coords| {
		if branches.len() < 2 {
			return coords
		}
		first = branches.first() ?? crash "missing branch"
		origin = first.origin
		base = origin + clearance
		room = limit - clearance - base
		if room <= 0 or !room.is_finite() {
			return coords
		}
		# Keep an existing separation when the full spacing would
		# span more than the entire gap between faces, or a longer
		# path can block the move at its other end.
		shared = branches.any(|b| b.shared)
		if shared and ((branches.len() - 1).to_f64() * gap > limit - origin or branches.any(|b| b.detour)) {
			return coords
		}
		# A bundle with one opposite node keeps its existing lanes.
		if branches.all(|b| b.other == first.other) {
			return coords
		}
		order = RouteSort.by_value(branches.map(|b| b.near))
		at = |k| branches.get(order.get(k) ?? crash "missing rank") ?? crash "missing branch"
		var $prev = at(0)
		var $out_of_order = False
		var $crowded = False
		var $sum = 0.F64
		var $last_start = F64.highest

		# Neighboring tracks must overlap and both ends must advance in
		# the same order.
		for k in 0..<order.len() {
			b = at(k)
			$sum = $sum + (b.limit - clearance - base)
			$last_start = $last_start.min(b.limit - clearance - k.to_f64() * gap)
			if b.origin != origin {
				return coords
			}

			if k > 0 {
				if b.near <= $prev.near or b.far <= $prev.far or b.far >= $prev.near {
					return coords
				}
				here = coords.get(b.middle) ?? crash "missing lane"
				before = coords.get($prev.middle) ?? crash "missing lane"
				if sign * (here - before) <= 0 {
					$out_of_order = True
				} else if sign * (here - before) < gap {
					$crowded = True
				}
			}
			$prev = b
		}
		count = order.len().to_f64()
		# Nearly coincident tracks can already be in the right order.
		# Center them as a group only if there is ample room for the
		# outer legs and no extra turns need to move with them.
		if !$out_of_order {
			margin = (room - gap * (count - 1)) / 2
			if !$crowded or shared or margin < 0 or clearance + margin <= 2 * gap or branches.any(|b| b.detour) {
				return coords
			}
		}
		# In an open channel, keep the tracks centered on the individual
		# gaps. A tight fan needs the opening shared by both directions.
		# Offset its middle track from the center so it does not land on
		# an elbow still waiting to move.
		open = !shared and room >= gap * count and $sum.is_finite()
		step = if (open or !$out_of_order) gap else gap.min(room / (count + 1))
		width = (count - 1) * step
		start = if !$out_of_order {
			base + (room - width) / 2
		} else if open {
			(base + ($sum / count - width) / 2).max(base).min($last_start)
		} else {
			base + (room - width) / 3
		}
		var $result = coords
		for k in 0..<order.len() {
			b = at(k)
			lane = sign * (start + k.to_f64() * step)
			if lane.is_finite() {
				$result = $result.set(b.middle, lane) ?? []
			}
		}
		$result
	}

	## Suggest a track even for distinct lines in a fan. The router
	## still checks escapes, obstacles, fixed stops and crossings.
	route_lanes : List(Segment), { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }, F64, F64 -> { coords : List(F64), windows : List(Window), ties : Ties }
	route_lanes = |segments, graph, gap, clearance| {
		placed = RouteLanes.spread(segments, gap)
		if gap == 0 or graph.edges.len() < 2 or segments.len() < 6 or placed.order.len() < 2 {
			return { coords: placed.coords, ties: placed.ties, windows: placed.windows }
		}
		var $coords = RouteLanes.opposed(segments, placed.order, gap, clearance, placed.coords)
		# Link each terminal leg to the fan at its node. A two-bend
		# route contributes the same middle track to both fans.
		stop = segments.len()
		var $heads = List.repeat({ head: stop, straight: stop }, graph.nodes.len())
		var $links = List.repeat(stop, stop)
		for i in 0..<stop {
			m = segments.get(i) ?? crash "missing track"
			if m.index == 0 and (i + 1 == stop or (segments.get(i + 1) ?? m).edge != m.edge) {
				# A straight branch can end on a wider box than either wing.
				# Keep the last one as a bound. The router still checks
				# each proposed move against all boxes.
				edge = graph.edges.get(m.edge) ?? crash "missing edge"
				a = $heads.get(edge.from) ?? crash "missing source"
				b = $heads.get(edge.to) ?? crash "missing target"
				$heads = $heads.set(edge.from, { ..a, straight: i }) ?? []
				$heads = $heads.set(edge.to, { ..b, straight: i }) ?? []
			} else if m.movable and i > 0 and i + 1 < stop {
				a = segments.get(i - 1) ?? crash "missing start"
				b = segments.get(i + 1) ?? crash "missing end"
				# Include the first and last turns of longer detours.
				# Skip interior turns, zero-length legs and U-turns.
				terminal = a.edge == m.edge and b.edge == m.edge and (!a.movable or !b.movable) and b.high > b.low and a.high > a.low
				facing = (a.high == m.coord and b.low == m.coord) or (a.low == m.coord and b.high == m.coord)
				if terminal and facing and b.horizontal != m.horizontal and a.horizontal != m.horizontal {
					edge = graph.edges.get(m.edge) ?? crash "missing edge"
					if !a.movable {
						entry = $heads.get(edge.from) ?? crash "missing source"
						$links = $links.set(i - 1, entry.head) ?? []
						$heads = $heads.set(edge.from, { ..entry, head: i - 1 }) ?? []
					}
					if !b.movable {
						entry = $heads.get(edge.to) ?? crash "missing target"
						$links = $links.set(i + 1, entry.head) ?? []
						$heads = $heads.set(edge.to, { ..entry, head: i + 1 }) ?? []
					}
				}
			}
		}
		for { head, straight } in $heads {
			# Take both turn directions on a side together. Unrelated
			# branches stay linked for at most three further scans.
			var $rest = head
			while $rest < stop and ($links.get($rest) ?? stop) < stop {
				var $slot = $rest
				$rest = stop
				var $decreasing = []
				var $increasing = []
				var $limit = F64.highest
				var $side = (False, False)
				while $slot < stop {
					next = $links.get($slot) ?? crash "missing link"
					a = segments.get($slot) ?? crash "missing branch"
					from = a.index == 0
					middle = if (from) $slot + 1 else $slot - 1
					m = segments.get(middle) ?? crash "missing track"
					b = segments.get(if (from) middle + 1 else middle - 1) ?? crash "missing opposite"
					forward = a.high == m.coord
					group = (a.horizontal, forward)
					if $decreasing.is_empty() and $increasing.is_empty() {
						$side = group
						match segments.get(straight) {
							Ok(d) if d.horizontal == a.horizontal and (if (forward) d.low == a.low else d.high == a.high) => {
								$limit = if (forward) d.high else 0 - d.low
							}
							_ => {}
						}
					}
					if group == $side {
						$limit = $limit.min(if (forward) b.high else 0 - b.low)
						edge = graph.edges.get(m.edge) ?? crash "missing edge"
						outside = if (a.coord > b.coord) 1.F64 else -1.F64
						# A portal retained on a straight approach splits the
						# segment without adding another turn.
						detour = b.movable and (segments.get(if (from) middle + 2 else middle - 2) ?? b).horizontal != b.horizontal
						branch = {
							detour,
							shared: $coords.get(middle) != Ok(m.coord),
							middle,
							origin: if (forward) a.low else 0 - a.high,
							limit: if (forward) b.high else 0 - b.low,
							near: outside * a.coord,
							far: outside * b.coord,
							other: if (from) edge.to else edge.from,
						}
						if a.coord > b.coord {
							$decreasing = $decreasing.append(branch)
						} else {
							$increasing = $increasing.append(branch)
						}
					} else {
						$links = $links.set($slot, $rest) ?? []
						$rest = $slot
					}
					$slot = next
				}
				(_, forward) = $side
				sign = if (forward) 1.F64 else -1.F64
				$coords = RouteLanes.fan($decreasing, sign, gap, clearance, $limit, $coords)
				$coords = RouteLanes.fan($increasing, sign, gap, clearance, $limit, $coords)
			}
		}
		{ coords: $coords, ties: placed.ties, windows: placed.windows }
	}
}

# The two inner segments each have one earlier and one later
# neighbor. Ranking them locally would put both on the center line.
# Two tracks suffice throughout. The last segment only touches.
expect {
	chain = [0.F64, 1, 2, 3, 5].map_with_index(
		|low, edge| { edge, index: 1.U64, horizontal: True, coord: 10.F64, low, high: low + 2, movable: True },
	)
	RouteLanes.lanes(chain, 6) == [7, 13, 7, 13, 10] and
		RouteLanes.lanes(chain.rev(), 6) == [10, 13, 7, 13, 7]
}

# Mix directions and fixed endpoints at the same coordinate. Every
# movable pair overlaps. The earlier segment must get the lower lane.
expect {
	segments = List.repeat(0, 320).map_with_index(
		|_, i| {
			edge: i,
			index: 0,
			horizontal: i % 2 == 0,
			coord: ((i // 5) * 37 % 64).to_f64(),
			low: 0,
			high: 8,
			movable: i % 5 != 2,
		},
	)
	RouteLanes.lanes(segments, 4) == segments.map_with_index(
		|segment, i| if i % 5 < 2 {
			segment.coord - 2
		} else if i % 5 > 2 {
			segment.coord + 2
		} else {
			segment.coord
		},
	)
}

## A return path and a shorter incoming edge turn on the same side of
## a node. The longer vertical span must turn closer to the shared node.
expect {
	leg = |edge, index, horizontal, coord, low, high, movable| { edge, index, horizontal, coord, low, high, movable }
	segments = [
		leg(0, 0, True, 90, 64, 82, False),
		leg(0, 1, False, 82, 8, 90, True),
		leg(0, 2, True, 8, 82, 100, False),
		leg(1, 0, True, 4, 92, 100, False),
		leg(1, 1, False, 92, 4, 40, True),
		leg(1, 2, True, 40, 10, 92, True),
		leg(1, 3, False, 10, 0, 40, True),
		leg(1, 4, True, 0, 0, 10, False),
	]
	graph = { nodes: List.repeat({ width: 20, height: 20 }, 3), edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }] }
	lanes = RouteLanes.route_lanes(segments, graph, 6, 8).coords
	match (lanes.get(1), lanes.get(4)) {
		(Ok(incoming), Ok(returning)) => incoming >= returning + 6 and incoming <= 92 and returning >= 18
		_ => False
	}
}

## Two paths through a channel turn in opposite directions. Leave a
## visible crossing between them and preserve the outer legs.
expect {
	leg = |edge, index, horizontal, coord, low, high, movable| { edge, index, horizontal, coord, low, high, movable }
	segments = [
		leg(0, 0, True, 10, 0, 21, False),
		leg(0, 1, False, 21, 10, 50, True),
		leg(0, 2, True, 50, 21, 42, False),
		leg(1, 0, True, 0, 20, 40, False),
		leg(1, 1, False, 20, 0, 60, True),
		leg(1, 2, True, 60, 0, 20, False),
	]
	graph = { nodes: List.repeat({ width: 10, height: 10 }, 4), edges: [{ from: 0, to: 2 }, { from: 1, to: 3 }] }
	RouteLanes.route_lanes(segments, graph, 6, 8).coords == [10, 23.5, 50, 0, 17.5, 60]
		and RouteLanes.route_lanes(segments, graph, 6, 18).coords == segments.map(|s| s.coord)
}

## The two turns already follow the port order, but differ by only
## one unit. Center them together when both approaches have room.
expect {
	leg = |edge, index, horizontal, coord, low, high, movable| { edge, index, horizontal, coord, low, high, movable }
	segments = [
		leg(0, 0, True, 50, 0, 24, False),
		leg(0, 1, False, 24, 10, 50, True),
		leg(0, 2, True, 10, 24, 48, False),
		leg(1, 0, True, 60, 0, 25, False),
		leg(1, 1, False, 25, 30, 60, True),
		leg(1, 2, True, 30, 25, 50, False),
	]
	graph = { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }] }
	parallel = { ..graph, edges: List.repeat({ from: 0, to: 1 }, 2) }
	RouteLanes.route_lanes(segments, graph, 6, 8).coords == [50, 21, 10, 60, 27, 30]
		and RouteLanes.route_lanes(segments, parallel, 6, 8).coords == segments.map(|s| s.coord)
}
