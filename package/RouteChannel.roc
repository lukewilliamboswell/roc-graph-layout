import Geom
import RouteSort

## Fit ordered turns in an opening. The caller checks the complete
## path from each actual port against the obstacles.
RouteChannel :: {}.{
	Interval : { low : F64, high : F64 }
	Space : { mid : F64, width : F64 }

	# A single strip between parallel faces. The caller certifies that
	# there are no obstacles in the strip or fixed interior points.
	# Normalize direction so even reversed edges read left to right.
	Turn : { edge : U64, low : F64, high : F64, increasing : Bool }

	# An approach from the left must turn before an approach to the
	# right on the same line. Each port has at most one such dependency.
	predecessors : List(F64), List(F64) -> [Ordered(List(U64)), General]
	predecessors = |near, far| {
		n = near.len()
		# Sort both faces together. Three equal positions or two on
		# the same face mean shared ports, outside this model.
		values = near.concat(far)
		order = RouteSort.by_value(values)
		var $before = List.repeat(n, n)
		for i in 1..<order.len() {
			a = order.get(i - 1) ?? crash "missing first port"
			b = order.get(i) ?? crash "missing second port"
			if values.get(a) == values.get(b) {
				# Stable ties put the near face first.
				if a >= n or b < n {
					return General
				}
				if a != b - n {
					$before = $before.set(b - n, a) ?? []
				}
			}
		}
		Ordered($before)
	}

	# Sweep connected components of closed intervals. Within each one,
	# increasing turns take tracks in descending order of their starts,
	# decreasing turns in ascending order of their ends. Merge the two
	# orders subject to the approach dependencies. Each cursor visits
	# each turn at most once. A cycle requires the general router.
	place : List(Turn), List(U64), List(Geom.Route), Bool, Interval, F64 -> [Placed(List(Geom.Route)), General]
	place = |turns, before, routes, horizontal, opening, gap| {
		order = RouteSort.by_value(turns.map(|t| t.low))
		at = |i| turns.get(order.get(i) ?? crash "missing rank") ?? crash "missing turn"
		dependency = |i| before.get(at(i).edge) ?? crash "missing approach"
		width = opening.high - opening.low
		center = opening.low / 2 + opening.high / 2
		var $out = routes
		# The sentinel at routes.len() represents an unconstrained turn.
		var $done = List.repeat(False, routes.len()).append(True)
		var $start = 0.U64
		while $start < order.len() {
			var $end = $start + 1
			var $high = at($start).high
			while $end < order.len() and at($end).low <= $high {
				$high = $high.max(at($end).high)
				$end = $end + 1
			}
			count = $end - $start
			var $front = $start
			var $back = $end
			var $previous = 0 - F64.highest
			for rank in 0..<count {
				while $front < $end and at($front).increasing {
					$front = $front + 1
				}
				while $back > $start and !at($back - 1).increasing {
					$back = $back - 1
				}
				t = if $front < $end and ($done.get(dependency($front)) ?? False) {
					$front = $front + 1
					at($front - 1)
				} else if $back > $start and ($done.get(dependency($back - 1)) ?? False) {
					$back = $back - 1
					at($back)
				} else {
					return General
				}
				x = if (count == 1) center else center + RouteChannel.track(width, gap, { rank, count }).offset
				# Rounding must not merge adjacent tracks or move a turn past the opening.
				if !(x > $previous and x >= opening.low and x <= opening.high) {
					return General
				}
				$previous = x
				$done = $done.set(t.edge, True) ?? []
				moved = match routes.get(t.edge) {
					Ok(Polyline([a, b, c, d])) => {
						slide = |p| if (horizontal) { ..p, x } else { ..p, y: x }
						Polyline([a, slide(b), slide(c), d])
					}
					_ => crash "missing two-bend route"
				}
				$out = $out.set(t.edge, moved) ?? []
			}
			$start = $end
		}
		Placed($out)
	}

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

# Both routes use the top row. The increasing turn must come first,
# even though the decreasing turn could otherwise be taken first.
# Aligning the bottom row as well creates a cycle.
expect {
	solve = |end| {
		p = Geom.point
		routes = [
			Polyline([p(0, 0), p(40, 0), p(40, end), p(80, end)]),
			Polyline([p(0, 60), p(40, 60), p(40, 0), p(80, 0)]),
		]
		turns = [{ edge: 0, low: 0, high: end, increasing: True }, { edge: 1, low: 0, high: 60, increasing: False }]
		match RouteChannel.predecessors([0, 60], [end, 0]) {
			Ordered(before) => RouteChannel.place(turns, before, routes, True, { low: 8, high: 72 }, 6)
			General => crash "ports on each face are distinct"
		}
	}
	match (solve(40), solve(60)) {
		(Placed([Polyline([_, a, ..]), Polyline([_, b, ..])]), General) => a.x < b.x
		_ => False
	}
}

expect RouteChannel.predecessors([0, 0], [1, 2]) == General and RouteChannel.predecessors([0, 1], [1, 1]) == General
