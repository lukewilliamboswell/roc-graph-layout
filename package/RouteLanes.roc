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
	lanes = |segments, gap| {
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
		$result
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
