import Geom
import RouteSort
import RouteTracks

## Fit ordered turns in an opening. The caller checks the complete
## path from each actual port against the obstacles.
RouteChannel :: {}.{
	Interval : { low : F64, high : F64 }
	Space : { mid : F64, width : F64 }

	# A single strip between parallel faces. The caller certifies that
	# there are no obstacles in the strip or fixed interior points.
	# Normalize direction so even reversed edges read left to right.
	Direction : [Increasing, Decreasing]
	Turn : { edge : U64, low : F64, high : F64, direction : Direction }

	# Straight paths contribute ports but never enter the turn list.
	turn : U64, F64, F64 -> Turn
	turn = |edge, start, finish| if start < finish {
		{ edge, low: start, high: finish, direction: Increasing }
	} else {
		{ edge, low: finish, high: start, direction: Decreasing }
	}

	Shift : [Stay, Move({ row : F64, clearance : F64 })]
	Ports : { before : List(U64), shifts : List(Shift) }

	# An approach from the left must turn before an approach to the
	# right on the same line. Each port has at most one such dependency.
	predecessors : List(F64), List(F64) -> [Ordered(Ports), General]
	predecessors = |near, far| {
		n = near.len()
		# Sort both faces together. Three equal positions or two on
		# the same face mean shared ports, outside this model.
		values = near.concat(far)
		order = RouteSort.by_value(values)
		var $before = List.repeat(n, n)
		var $shifts = []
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
					# A change of direction at a shared row is the only
					# dependency that can block a uniform order. Find its
					# empty interval including ports of straight paths.
					row = values.get(a) ?? crash "missing shared row"
					target = values.get(n + a) ?? crash "missing destination row"
					origin = values.get(b - n) ?? crash "missing origin row"
					if (target > row) == (origin > row) {
						# The opposite endpoint exists on the chosen side.
						other = if (target > row) i + 1 else i - 2
						adjacent = values.get(order.get(other) ?? crash "missing neighbor") ?? crash "missing adjacent row"
						mid = row / 2 + adjacent / 2
						clearance = if (mid > row.min(adjacent) and mid < row.max(adjacent)) (mid - row).abs().min((mid - adjacent).abs()) else 0
						if $shifts.is_empty() {
							$shifts = List.repeat(Stay, n)
						}
						$shifts = $shifts.set(a, Move({ row: mid, clearance })) ?? []
					}
				}
			}
		}
		Ordered({ before: $before, shifts: $shifts })
	}

	# Sweep connected components of closed intervals. Within each one,
	# increasing turns take tracks in descending order of their starts,
	# decreasing turns in ascending order of their ends. Merge the two
	# orders subject to the approach dependencies. Each cursor visits
	# each turn at most once. If both block, drop the optional ordering
	# constraints on the remaining turns before concluding there is a cycle.
	place : List(Turn), Ports, List(Geom.Route), Bool, Interval, F64 -> [Placed(List(Geom.Route)), General]
	place = |turns, { before, shifts }, routes, horizontal, opening, gap| {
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
			var $min_high = $high
			while $end < order.len() and at($end).low <= $high {
				$high = $high.max(at($end).high)
				$min_high = $min_high.min(at($end).high)
				$end = $end + 1
			}
			count = $end - $start
			# A common row forces distinct tracks. Otherwise try
			# reusing tracks when the requested spacing does not fit.
			crowded = count > 1 and $min_high < at($end - 1).low and gap > width / (count - 1).to_f64()
			choice = if crowded {
				run_order(shifts, at, $start, $end)
			} else Merge
			match choice {
				Sweep(last_direction) => {
					component = List.repeat({}, count).map_with_index(|_, i| at($start + i))
					match place_runs($out, { turns: component, shifts: [], horizontal, opening, gap }, last_direction) {
						General => return General
						Placed(paths) => {
							$out = paths
						}
					}
				}
				Merge => {
					var $ordered = []
					var $front = $start
					var $back = $end
					var $previous = 0 - F64.highest
					# The first blocked rank starts a suffix in exact dependency
					# order. The emitted prefix already obeys every requirement.
					var $tail = []
					var $pending = []
					var $offset = count
					for rank in 0..<count {
						while $front < $end and at($front).direction == Increasing {
							$front = $front + 1
						}
						while $back > $start and at($back - 1).direction == Decreasing {
							$back = $back - 1
						}
						next_turn = if rank >= $offset {
							index = $tail.get(rank - $offset) ?? crash "missing resolved rank"
							$pending.get(index) ?? crash "missing resolved turn"
						} else if $front < $end and ($done.get(dependency($front)) ?? False) {
							$front = $front + 1
							at($front - 1)
						} else if $back > $start and ($done.get(dependency($back - 1)) ?? False) {
							$back = $back - 1
							at($back)
						} else {
							var $remaining = List.with_capacity(count - rank)
							for i in $start..<$end {
								item = at(i)
								if $done.get(item.edge) == Ok(False) {
									$remaining = $remaining.append(item)
								}
							}
							# Mutual predecessors already prove a cycle.
							swap = $front < $end and $back > $start and dependency($front) == at($back - 1).edge and dependency($back - 1) == at($front).edge
							result = if (swap) Cycle else resolve($remaining)
							match result {
								Cycle => {
									# A new first track changes the spacing of the
									# whole component, including any placed prefix.
									component = if (rank == 0) $remaining else List.repeat({}, count).map_with_index(|_, i| at($start + i))
									match doglegs($out, { turns: component, shifts, horizontal, opening, gap }) {
										General => return General
										Placed(paths) => {
											$out = paths
											break
										}
									}
								}
								Ordered(tail) => {
									$tail = tail
									$pending = $remaining
									$offset = rank
									$pending.get(tail.first() ?? crash "empty resolved order") ?? crash "missing first turn"
								}
							}
						}
						edge = next_turn.edge
						$done = $done.set(edge, True) ?? []
						if crowded {
							if rank == 0 {
								$ordered = List.with_capacity(count)
							}
							$ordered = $ordered.append(next_turn)
						} else {
							x = if (count == 1) center else center + RouteChannel.track(width, gap, { rank, count }).offset
							# Rounding must not merge adjacent tracks or move a turn past the opening.
							if !(x > $previous and x >= opening.low and x <= opening.high) {
								return General
							}
							$previous = x
							moved = match routes.get(edge) {
								Ok(Polyline([a, b, c, d])) => {
									slide = |p| if (horizontal) { ..p, x } else { ..p, y: x }
									Polyline([a, slide(b), slide(c), d])
								}
								_ => crash "missing two-bend route"
							}
							$out = $out.set(edge, moved) ?? []
						}
					}
					# A cycle placed the whole component, leaving only
					# a partial order here. Otherwise assign all ranks.
					if $ordered.len() == count {
						plan = RouteTracks.compact($ordered.map(|item| item.low), $ordered.map(|item| item.high))
						match place_tracks($out, { turns: $ordered, shifts: [], horizontal, opening, gap }, plan.count, Ordered(plan.half_steps)) {
							General => return General
							Placed(paths) => {
								$out = paths
							}
						}
					}
				}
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

# Putting one direction entirely before the other is legal unless a
# shared row forces the opposite order. If both orders are blocked,
# merge the directions before considering any extra bends.
run_order : List(RouteChannel.Shift), (U64 -> RouteChannel.Turn), U64, U64 -> [Merge, Sweep(RouteChannel.Direction)]
run_order = |shifts, at, start, end| {
	if shifts.is_empty() {
		return Sweep(Increasing)
	}
	var $increasing_last = True
	var $decreasing_last = True
	for i in start..<end {
		turn = at(i)
		if (shifts.get(turn.edge) ?? crash "missing port shift") != Stay {
			if turn.direction == Increasing {
				$increasing_last = False
			} else {
				$decreasing_last = False
			}
			if !$increasing_last and !$decreasing_last {
				return Merge
			}
		}
	}
	Sweep(if ($increasing_last) Increasing else Decreasing)
}

# Sweep from smaller to larger rows. For each direction the turns
# covering this row must take distinct tracks in start order, counted
# from their side of the opening. Keep the deepest active turn on top.
Active : { high : F64, depth : U64 }

expire : List(Active), F64 -> List(Active)
expire = |stack, row| {
	var $live = stack
	while !$live.is_empty() {
		last = $live.last() ?? crash "empty active stack"
		if last.high >= row {
			break
		}
		$live = $live.drop_last(1)
	}
	$live
}

depth : List(Active) -> U64
depth = |stack| match stack.last() {
	Ok(top) => top.depth
	Err(_) => 0
}

# Reflect the rows so all initial moves go toward larger coordinates.
# A move occupies just the start row and part of the following empty
# interval. The decreasing turn ending there spans the entire move.
compact : List(RouteChannel.Turn), List(RouteChannel.Shift), RouteChannel.Direction -> { count : U64, depths : List(U64) }
compact = |turns, shifts, last_direction| {
	order = if (last_direction == Increasing) [] else RouteSort.by_value(turns.map(|t| 0 - t.high))
	index = |i| if (last_direction == Increasing) i else (order.get(i) ?? crash "missing reflected rank")
	at = |i| turns.get(index(i)) ?? crash "missing compacted turn"
	low = |turn| if (last_direction == Increasing) turn.low else 0 - turn.high
	var $next = if (shifts.is_empty()) turns.len() else 0.U64
	var $left = []
	var $right = []
	var $count = 0.U64
	var $depths = List.repeat(0.U64, turns.len())
	for i in 0..<turns.len() {
		turn = at(i)
		row = low(turn)
		high = if (last_direction == Increasing) turn.high else 0 - turn.low
		$left = expire($left, row)
		$right = expire($right, row)
		if turn.direction == last_direction {
			# Increasing turns take tracks from the far side inward.
			d = depth($right) + 1
			$right = $right.append({ high, depth: d })
			$depths = $depths.set(index(i), d) ?? []
		} else {
			# The first near-side track is reserved only where a move
			# intersects this span. Later turns inherit that constraint.
			while $next < turns.len() {
				candidate = at($next)
				if candidate.direction == last_direction and low(candidate) >= row and (shifts.get(candidate.edge) ?? crash "missing move") != Stay {
					break
				}
				$next = $next + 1
			}
			reserved = if ($next < turns.len() and low(at($next)) <= high) 1.U64 else 0
			d = depth($left).max(reserved) + 1
			$left = $left.append({ high, depth: d })
			$depths = $depths.set(index(i), d) ?? []
		}
		# Any chain switches sides at most once. At the shared row
		# its two depths add, and this many tracks always suffice.
		$count = $count.max(depth($left) + depth($right))
	}
	{ count: $count, depths: $depths }
}

Group : {
	turns : List(RouteChannel.Turn),
	shifts : List(RouteChannel.Shift),
	horizontal : Bool,
	opening : RouteChannel.Interval,
	gap : F64,
}

# The two uniform orders resolve every crossing constraint. Each must
# first vacate a set of shared rows. Prefer the order with fewer moves,
# then the one with more room around its tightest intermediate row.
Cost : { moves : U64, clearance : F64 }

charge : Cost, RouteChannel.Shift -> Cost
charge = |cost, shift| match shift {
	Stay => cost
	Move(step) => { moves: cost.moves + 1, clearance: cost.clearance.min(step.clearance) }
}

# An initial move goes toward the destination within one empty row
# interval. All these intervals are disjoint, so the moves use one track.
# No source changes order. Place the other direction's turns next,
# followed by the turns in the direction of the initial moves.
doglegs : List(Geom.Route), Group -> [Placed(List(Geom.Route)), General]
doglegs = |routes, group| {
	turns = group.turns
	shifts = group.shifts
	none = { moves: 0.U64, clearance: F64.highest }
	var $increasing = none
	var $decreasing = none
	for turn in turns {
		step = shifts.get(turn.edge) ?? crash "missing port shift"
		if turn.direction == Increasing {
			$increasing = charge($increasing, step)
		} else {
			$decreasing = charge($decreasing, step)
		}
	}
	if $increasing.clearance <= 0 and $decreasing.clearance <= 0 {
		return General
	}
	last_direction = if $increasing.clearance <= 0 {
		Decreasing
	} else if $decreasing.clearance <= 0 {
		Increasing
	} else if $increasing.moves == $decreasing.moves {
		if ($increasing.clearance >= $decreasing.clearance) Increasing else Decreasing
	} else if $increasing.moves < $decreasing.moves {
		Increasing
	} else {
		Decreasing
	}
	place_runs(routes, group, last_direction)
}

# A connected group of at least two turns needs at least two tracks.
# Two turns always intersect and can reach this phase only on a cycle.
place_runs : List(Geom.Route), Group, RouteChannel.Direction -> [Placed(List(Geom.Route)), General]
place_runs = |routes, group, last_direction| {
	turns = group.turns
	# Two mutually blocked turns form a chain of three spans.
	# They cannot reuse any track, so no sweep is needed.
	(count, plan) = if turns.len() == 2 {
		(3.U64, Exchange(last_direction))
	} else {
		swept = compact(turns, group.shifts, last_direction)
		(swept.count, Swept(last_direction, swept.depths))
	}
	place_tracks(routes, group, count, plan)
}

Plan : [Exchange(RouteChannel.Direction), Swept(RouteChannel.Direction, List(U64)), Ordered(List(U64))]

place_tracks : List(Geom.Route), Group, U64, Plan -> [Placed(List(Geom.Route)), General]
place_tracks = |routes, { turns, shifts, horizontal, opening, gap }, count, plan| {
	center = opening.low / 2 + opening.high / 2
	width = opening.high - opening.low
	track = |rank| center + RouteChannel.track(width, gap, { rank, count }).offset
	first = track(0)
	if !(first >= opening.low and first < opening.high) {
		return General
	}
	var $previous = first
	for rank in 1..<count {
		x = track(rank)
		if !(x > $previous and x <= opening.high) {
			return General
		}
		$previous = x
	}
	var $out = routes
	for i in 0..<turns.len() {
		turn = turns.get(i) ?? crash "missing channel turn"
		x = match plan {
			Ordered(half_steps) => {
				steps = half_steps.get(i) ?? crash "missing track position"
				lower = track(steps // 2)
				if steps % 2 == 0 {
					lower
				} else {
					upper = track(steps // 2 + 1)
					mid = lower / 2 + upper / 2
					# Stay in [lower, upper) even if the midpoint rounds
					# up. A turn one full step later then stays distinct.
					if (mid >= lower and mid < upper) mid else lower
				}
			}
			Exchange(last_direction) => track(if (turn.direction == last_direction) 2 else 1)
			Swept(last_direction, depths) => {
				level = depths.get(i) ?? crash "missing turn depth"
				track(if (turn.direction == last_direction) count - level else level - 1)
			}
		}
		step = match plan {
			Ordered(_) => Stay
			Exchange(last_direction) | Swept(last_direction, _) => if (!shifts.is_empty() and turn.direction == last_direction) (shifts.get(turn.edge) ?? crash "missing port shift") else Stay
		}
		moved = match $out.get(turn.edge) {
			Ok(Polyline([a, b, c, d])) => {
				slide = |p| if (horizontal) { ..p, x } else { ..p, y: x }
				match step {
					Stay => Polyline([a, slide(b), slide(c), d])
					Move({ row, .. }) => {
						forward = if (horizontal) a.x < d.x else a.y < d.y
						(p, q) = if (forward) (a, d) else (d, a)
						point = |u, v| if (horizontal) Geom.point(u, v) else Geom.point(v, u)
						across = |v| if (horizontal) v.y else v.x
						start = point(first, across(p))
						enter = point(first, row)
						leave = point(x, row)
						end = point(x, across(q))
						Polyline(if (forward) [p, start, enter, leave, end, q] else [q, end, leave, enter, start, p])
					}
				}
			}
			_ => crash "missing channel route"
		}
		$out = $out.set(turn.edge, moved) ?? []
	}
	Placed($out)
}

# Indices in the sorted list of ports. A nonempty leaf identifies the
# destination of the turn starting there. Only unfinished turns are live.
Extent : { low : U64, high : U64 }

empty : Extent
empty = { low: U64.highest, high: 0 }

union : Extent, Extent -> Extent
union = |a, b| { low: a.low.min(b.low), high: a.high.max(b.high) }

# Query just the starts strictly between a turn's two ports. A turn
# reaching beyond the destination in the same direction must go first,
# or the paths will cross twice. A start exactly on the destination row
# must also go first, regardless of direction.
blocker : List(Extent), { start : U64, finish : U64, shared : Bool } -> U64
blocker = |tree, span| {
	base = tree.len() // 2
	if span.shared {
		occupied = tree.get(base + span.finish - 1) ?? crash "missing aligned port"
		if occupied.high != 0 {
			return occupied.high
		}
	}
	increasing = span.start < span.finish
	var $lo = base + span.start.min(span.finish) + 1
	var $hi = base + span.start.max(span.finish)
	while $lo < $hi {
		var $reach = empty
		if $lo % 2 == 1 {
			$reach = tree.get($lo) ?? crash "missing lower range"
			$lo = $lo + 1
		}
		if $hi % 2 == 1 {
			$hi = $hi - 1
			$reach = union($reach, tree.get($hi) ?? crash "missing upper range")
		}
		if increasing and $reach.high > span.finish {
			return $reach.high
		}
		if !increasing and $reach.low < span.finish {
			return $reach.low
		}
		$lo = $lo // 2
		$hi = $hi // 2
	}
	0
}

# Both cursors are blocked. Keep the prefix already placed, then order
# the remaining turns by the necessary pairwise constraints alone.
# The range tree finds one prerequisite at a time without storing pairs.
resolve : List(RouteChannel.Turn) -> [Ordered(List(U64)), Cycle]
resolve = |turns| {
	n = turns.len()
	starts = turns.map(|t| if (t.direction == Increasing) t.low else t.high)
	finishes = turns.map(|t| if (t.direction == Increasing) t.high else t.low)
	rows = starts.concat(finishes)
	ports = RouteSort.by_value(rows)
	# One-based ranks leave zero for an empty leaf. Stable ties put
	# the start immediately before a finish on the same row.
	var $ranks = List.repeat(0.U64, ports.len())
	for i in 0..<ports.len() {
		port = ports.get(i) ?? crash "missing port"
		$ranks = $ranks.set(port, i + 1) ?? []
	}
	ranks = $ranks
	base = ports.len() + 1
	# Leaves occupy base through 2 * base - 1. Every parent
	# below base has both children inside the preallocated tree.
	var $tree = List.repeat(empty, 2 * base)
	var $spans = List.with_capacity(n)
	for i in 0..<n {
		start = ranks.get(i) ?? crash "missing start"
		finish = ranks.get(i + n) ?? crash "missing finish"
		shared = finish > 1 and rows.get(ports.get(finish - 2) ?? crash "missing adjacent port") == rows.get(n + i)
		$spans = $spans.append({ start, finish, shared })
		$tree = $tree.set(base + start, { low: finish, high: finish }) ?? []
	}
	spans = $spans
	for i in 1..<base {
		parent = base - i
		$tree = $tree.set(parent, union($tree.get(2 * parent) ?? empty, $tree.get(2 * parent + 1) ?? empty)) ?? []
	}
	# Leave ancestors live until they finish. Discovering one again
	# proves a cycle. Each step pushes or emits a turn.
	var $state = List.repeat(Unseen, n)
	var $stack = List.with_capacity(n)
	var $order = List.with_capacity(n)
	for root in 0..<n {
		if $state.get(root) == Ok(Unseen) {
			$state = $state.set(root, Active) ?? []
			$stack = $stack.append(root)
			while !$stack.is_empty() {
				i = $stack.last() ?? crash "missing active turn"
				span = spans.get(i) ?? crash "missing port range"
				rank = blocker($tree, span)
				if rank != 0 {
					prior = (ports.get(rank - 1) ?? crash "missing destination") - n
					if $state.get(prior) == Ok(Active) {
						return Cycle
					}
					$state = $state.set(prior, Active) ?? []
					$stack = $stack.append(prior)
				} else {
					$stack = $stack.drop_last(1)
					$state = $state.set(i, Done) ?? []
					$order = $order.append(i)
					var $slot = base + span.start
					$tree = $tree.set($slot, empty) ?? []
					while $slot > 1 {
						$slot = $slot // 2
						joined = union($tree.get(2 * $slot) ?? empty, $tree.get(2 * $slot + 1) ?? empty)
						if $tree.get($slot) == Ok(joined) {
							break
						}
						$tree = $tree.set($slot, joined) ?? []
					}
				}
			}
		}
	}
	Ordered($order)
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
		turns = [RouteChannel.turn(0, 0, end), RouteChannel.turn(1, 60, 0)]
		match RouteChannel.predecessors([0, 60], [end, 0]) {
			Ordered(before) => RouteChannel.place(turns, before, routes, True, { low: 8, high: 72 }, 6)
			General => crash "ports on each face are distinct"
		}
	}
	match (solve(40), solve(60)) {
		(Placed([Polyline([_, a, ..]), Polyline([_, b, ..])]), Placed([Polyline([_, u, v, w, x, _]), Polyline([_, m, n, _])])) => a.x < b.x and u.x < m.x and m.x < x.x and v.y == 30 and w.y == 30 and n.x == m.x
		_ => False
	}
}

expect RouteChannel.predecessors([0, 0], [1, 2]) == General and RouteChannel.predecessors([0, 1], [1, 1]) == General

## The intermediate row must also clear straight paths. Exchange axes
## and reverse the first path to check its output order.
expect {
	p = Geom.point
	straight = Line(p(30, 0), p(30, 80))
	forward = Polyline([p(60, 0), p(60, 40), p(0, 40), p(0, 80)])
	routes = [Polyline([p(60, 80), p(60, 40), p(0, 40), p(0, 0)]), forward, straight]
	turns = [RouteChannel.turn(0, 0, 60), RouteChannel.turn(1, 60, 0)]
	match RouteChannel.predecessors([0, 60, 30], [60, 0, 30]) {
		Ordered(ports) => RouteChannel.place(turns, ports, routes, False, { low: 8, high: 72 }, 6) == Placed([Polyline([p(60, 80), p(60, 46), p(15, 46), p(15, 34), p(0, 34), p(0, 0)]), forward, straight])
		General => False
	}
}

## Adjacent floating-point rows have no representable intermediate row.
expect {
	low = 9007199254740992.F64
	high = low + 2
	p = Geom.point
	path = |a, b| Polyline([p(0, a), p(40, a), p(40, b), p(80, b)])
	turns = [RouteChannel.turn(0, low, high), RouteChannel.turn(1, high, low)]
	match RouteChannel.predecessors([low, high], [high, low]) {
		Ordered(ports) => RouteChannel.place(turns, ports, [path(low, high), path(high, low)], True, { low: 8, high: 72 }, 6) == General
		General => False
	}
}
