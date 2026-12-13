import RouteSort

## Fit ordered turns in an opening. The caller checks the complete
## path from each actual port against the obstacles.
RouteChannel :: {}.{
	Interval : { low : F64, high : F64 }
	Space : { mid : F64, width : F64 }

	# A positive opening and at least two tracks are required. Adjacent
	# tracks share one gap. Measure from the middle for the turn and
	# from either end for the outward runs of a returning path.
	track : F64, F64, { rank : U64, count : U64 } -> { offset : F64, before : F64, after : F64 }
	track = |width, gap, parallel| {
		steps = (parallel.count - 1).to_f64()
		rank = parallel.rank.to_f64()
		spacing = gap.min(width / steps)
		{ offset: (rank - steps / 2) * spacing, before: rank * spacing, after: (steps - rank) * spacing }
	}

	# Project a clearance rectangle onto the axis along which turns
	# slide. If it cuts the approach from the left, every turn beyond
	# its left face is blocked. Apply the reverse rule from the right.
	project : Interval, F64, F64, Interval, Interval -> [Free, Blocked(Interval)]
	project = |range, left, right, along, across| {
		if along.low >= range.high or along.high <= range.low or across.low >= left.max(right) or across.high <= left.min(right) {
			return Free
		}
		low = if (across.low < right and right < across.high) range.low else along.low
		high = if (across.low < left and left < across.high) range.high else along.high
		Blocked({ low, high })
	}

	# Sweep the union of blocked intervals. Keep a bundle in one free
	# interval so no obstacle lies between its tracks. The widest one
	# allows the greatest spacing, then the most slack on both sides.
	# Break ties by distance to the midpoint, then by lower coordinate.
	widest : Interval, List(Interval) -> Space
	widest = |range, blocked| {
		center = range.low / 2 + range.high / 2
		var $best = { mid: center, width: 0.F64 }
		var $start = range.low
		order = RouteSort.by_value(blocked.map(|b| b.low))
		for i in 0..=order.len() {
			stop = match order.get(i) {
				Ok(j) => blocked.get(j) ?? crash "missing channel interval"
				Err(_) => { low: range.high, high: range.high }
			}
			width = stop.low - $start
			if width > 0 {
				mid = $start / 2 + stop.low / 2
				if width > $best.width or (width == $best.width and (mid - center).abs() < ($best.mid - center).abs()) {
					$best = { mid, width }
				}
			}
			$start = $start.max(stop.high)
		}
		$best
	}
}

## Compare with exhaustive unit strips. Test every subset of walls
## blocking either approach or only the turns, including ties.
expect {
	range = { low: 0.F64, high: 8.F64 }
	boxes = [{ x: 2.F64, y: 0.F64 }, { x: 3, y: 4 }, { x: 1, y: 8 }, { x: 6, y: 4 }, { x: 8, y: 8 }, { x: 4, y: 0 }]
	List.repeat(0.U64, 64).map_with_index(|_, i| i).all(
		|mask| {
			var $walls = []
			var $blocked = []
			for i in 0..<boxes.len() {
				if mask.bitwise_and((1.U64).shl_wrap(i.to_u8_wrap())) != 0 {
					p = boxes.get(i) ?? crash "missing box"
					$walls = $walls.append(p)
					match RouteChannel.project(range, 0, 8, { low: p.x - 1, high: p.x + 1 }, { low: p.y - 1, high: p.y + 1 }) {
						Free => {}
						Blocked(interval) => {
							$blocked = $blocked.append(interval)
						}
					}
				}
			}
			actual = RouteChannel.widest(range, $blocked)
			var $width = 0.F64
			var $mid = 4.F64
			for lo in 0.U64..<8 {
				for hi in (lo + 1)..=8 {
					a = lo.to_f64()
					b = hi.to_f64()
					# For a turn in [a,b], the first leg can reach b,
					# the last can start at a, and the middle sweeps [a,b].
					legal = $walls.all(|p| (p.y != 0 or b <= p.x - 1) and (p.y != 8 or a >= p.x + 1) and (a >= p.x + 1 or b <= p.x - 1))
					center = (a + b) / 2
					if legal and (b - a > $width or (b - a == $width and (center - 4).abs() < ($mid - 4).abs())) {
						$width = b - a
						$mid = center
					}
				}
			}
			actual == { width: $width, mid: $mid }
		},
	)
}
