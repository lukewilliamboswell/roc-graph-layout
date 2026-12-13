import RouteSort

## Internal lane separation for the router. Movable route segments that lie
## on the same line and overlap are spread into evenly spaced lanes, in
## order of edge and then of segment along the route.
##
## A segment's lanes are decided only by the segments it overlaps itself:
## with `k` such segments (itself included) and `r` of them earlier in
## order, it moves by `(r - (k - 1) / 2) * gap`. Count overlaps per line. Shared
## spans and ordered ends take a scan. Other orders use sorted ends
## and Fenwick trees.
RouteLanes :: {}.{
	Segment : { edge : U64, index : U64, horizontal : Bool, coord : F64, low : F64, high : F64, movable : Bool }

	# Each endpoint has its own slot, even for equal coordinates.
	# Pack 64 slots per word. A Fenwick tree counts complete words.
	Word : { bits : U64, count : U64 }

	prefix : List(RouteLanes.Word), U64 -> U64
	prefix = |tree, count| {
		var $at = count // 64
		var $sum = 0.U64
		if count % 64 != 0 {
			block = tree.get($at) ?? crash "missing partial word"
			mask = (1.U64).shl_wrap((count % 64).to_u8_wrap()) - 1
			$sum = block.bits.bitwise_and(mask).count_one_bits().to_u64()
		}
		while $at > 0 {
			block = tree.get($at - 1) ?? crash "missing complete word"
			$sum = $sum + block.count
			$at = $at.bitwise_and($at - 1)
		}
		$sum
	}

	insert : List(RouteLanes.Word), U64 -> List(RouteLanes.Word)
	insert = |tree, slot| {
		i = slot // 64
		word = tree.get(i) ?? crash "missing endpoint word"
		bits = word.bits.bitwise_or((1.U64).shl_wrap((slot % 64).to_u8_wrap()))
		var $tree = tree.set(i, { ..word, bits }) ?? []
		var $at = i
		while $at < $tree.len() {
			block = $tree.get($at) ?? crash "missing endpoint count"
			$tree = $tree.set($at, { ..block, count: block.count + 1 }) ?? []
			$at = $at.bitwise_or($at + 1)
		}
		$tree
	}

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

	Place : { low : U64, high : U64, reach : U64, behind : U64 }

	endpoints : List(RouteLanes.Segment), List(U64) -> List(RouteLanes.Place)
	endpoints = |segments, line| {
		id_at = |k| line.get(k) ?? crash "missing segment on line"
		lows_order = RouteSort.by_value(line.map(|id| (segments.get(id) ?? crash "missing segment").low))
		highs_order = RouteSort.by_value(line.map(|id| (segments.get(id) ?? crash "missing segment").high))
		# Merge the endpoint streams once. Each low records
		# how many highs precede it and conversely. End a
		# segment before starting any that just touch it.
		var $places = List.repeat({ low: 0.U64, high: 0.U64, reach: 0.U64, behind: 0.U64 }, line.len())
		var $started = 0.U64
		var $ended = 0.U64
		while $ended < line.len() {
			b = highs_order.get($ended) ?? crash "missing high endpoint"
			match lows_order.get($started) {
				Ok(start) if (segments.get(id_at(start)) ?? crash "missing start").low < (segments.get(id_at(b)) ?? crash "missing end").high => {
					slot = $places.get(start) ?? crash "missing start"
					$places = $places.set(start, { ..slot, low: $started, behind: $ended }) ?? []
					$started = $started + 1
				}
				_ => {
					slot = $places.get(b) ?? crash "missing end"
					$places = $places.set(b, { ..slot, high: $ended, reach: $started }) ?? []
					$ended = $ended + 1
				}
			}
		}
		$places
	}

	place_line : List(RouteLanes.Segment), List(U64), F64, List(F64) -> List(F64)
	place_line = |segments, line, gap, coords| {
		var $result = coords
		id_at = |k| line.get(k) ?? crash "missing segment on line"
		first = segments.get(id_at(0)) ?? crash "missing first segment"
		var $latest = first.low
		var $earliest = first.high
		var $forward = True
		var $backward = True
		var $prev = first
		for k in 1..<line.len() {
			s = segments.get(id_at(k)) ?? crash "missing segment"
			$latest = $latest.max(s.low)
			$earliest = $earliest.min(s.high)
			$forward = $forward and $prev.low <= s.low and $prev.high <= s.high
			$backward = $backward and $prev.low >= s.low and $prev.high >= s.high
			$prev = s
		}
		if $latest < $earliest {
			# Every pair overlaps, so the input rank is final.
			for k in 0..<line.len() {
				id = id_at(k)
				$result = $result.set(id, RouteLanes.shift((segments.get(id) ?? crash "missing segment").coord, k, line.len(), gap)) ?? []
			}
		} else if $forward or $backward {
			# In spatial order both ends advance together. The
			# overlapping range [left, right) only moves forward.
			backward = $backward
			index = |k| if backward {
				line.len() - 1 - k
			} else {
				k
			}
			ordered = |k| segments.get(id_at(index(k))) ?? crash "missing ordered segment"
			var $left = 0.U64
			var $right = 0.U64
			for k in 0..<line.len() {
				s = ordered(k)
				while $left < k and ordered($left).high <= s.low {
					$left = $left + 1
				}
				while $right < line.len() and ordered($right).low < s.high {
					$right = $right + 1
				}
				count = $right - $left
				if count > 1 {
					rank = if backward {
						$right - 1 - k
					} else {
						k - $left
					}
					id = id_at(index(k))
					$result = $result.set(id, RouteLanes.shift(s.coord, rank, count, gap)) ?? []
				}
			}
		} else {
			places = RouteLanes.endpoints(segments, line)
			var $low_tree = List.repeat({ bits: 0.U64, count: 0.U64 }, (line.len() + 63) // 64)
			var $high_tree = List.repeat({ bits: 0.U64, count: 0.U64 }, (line.len() + 63) // 64)
			for k in 0..<line.len() {
				id = id_at(k)
				s = segments.get(id) ?? crash "missing segment"
				# Segments overlapping `s`: those starting before it ends, less
				# those ending where it starts or earlier.
				{ low, high, reach, behind } = places.get(k) ?? crash "missing endpoint ranks"
				count = reach - behind
				rank = RouteLanes.prefix($low_tree, reach) - RouteLanes.prefix($high_tree, behind)
				if count > 1 {
					$result = $result.set(id, RouteLanes.shift(s.coord, rank, count, gap)) ?? []
				}
				$low_tree = RouteLanes.insert($low_tree, low)
				$high_tree = RouteLanes.insert($high_tree, high)
			}
		}
		$result
	}

	## The lane coordinate of every segment, index-aligned with `segments`,
	## which must be listed in order of edge and then of segment index.
	lanes : List(Segment), F64 -> List(F64)
	lanes = |segments, gap| RouteLanes.spread(segments, gap).coords

	spread : List(Segment), F64 -> { order : List(U64), coords : List(F64) }
	spread = |segments, gap| {
		coords = segments.map(|segment| segment.coord)
		order = RouteLanes.ordered_lines(segments, coords)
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
				# One line, in segment order (sorting kept equal lines in input order).
				line = order.sublist({ start: $start, len: $end - $start })
				$result = RouteLanes.place_line(segments, line, gap, $result)
			}
			$start = $end
		}
		{ order, coords: $result }
	}

	# Only slide the middle of a two-turn path whose outer legs
	# advance in the same direction. Reject detours and fixed stops.
	advance = |segments, i, mid| {
		if mid.index != 1 or i == 0 or i + 1 >= segments.len() {
			return None
		}
		first = segments.get(i - 1) ?? crash "missing first leg"
		last = segments.get(i + 1) ?? crash "missing last leg"
		if first.edge != mid.edge or last.edge != mid.edge or last.movable {
			return None
		}
		if first.high == mid.coord and last.low == mid.coord {
			Forward(first.low, last.high)
		} else if first.low == mid.coord and last.high == mid.coord {
			Backward(last.low, first.high)
		} else {
			None
		}
	}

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
				match (RouteLanes.advance(segments, i, a), RouteLanes.advance(segments, j, b)) {
					(Forward(start, _), Backward(_, end)) | (Backward(start, _), Forward(_, end)) => {
						step = (gap - distance) / 2
						low = a.coord - step
						high = b.coord + step
						if low >= start + clearance and high <= end - clearance and low.is_finite() and high.is_finite() {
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
	route_lanes : List(Segment), { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }, F64, F64 -> List(F64)
	route_lanes = |segments, graph, gap, clearance| {
		placed = RouteLanes.spread(segments, gap)
		if gap == 0 or graph.edges.len() < 2 or segments.len() < 6 or placed.order.len() < 2 {
			return placed.coords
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
		$coords
	}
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
	lanes = RouteLanes.route_lanes(segments, graph, 6, 8)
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
	RouteLanes.route_lanes(segments, graph, 6, 8) == [10, 23.5, 50, 0, 17.5, 60]
		and RouteLanes.route_lanes(segments, graph, 6, 18) == segments.map(|s| s.coord)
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
	RouteLanes.route_lanes(segments, graph, 6, 8) == [50, 21, 10, 60, 27, 30]
		and RouteLanes.route_lanes(segments, parallel, 6, 8) == segments.map(|s| s.coord)
}
