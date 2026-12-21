import RouteSort

## Internal orthogonal path search for the router: the cheapest route between
## two points over the grid formed by every obstacle edge line, where a move
## runs along one grid line to any point it can see, costs its length, a
## bend penalty when it turns, and a penalty for every earlier route segment
## it touches.
##
## The grid is never materialized. Grid lines are kept in their order of
## first appearance, which fixes each point's place in the deterministic
## tie-break; their sorted order drives the walks along a line. Each line
## normally has its own list of obstacles and earlier segments. When
## many lines cross the same intervals, adjacent lines share a list.
## A priority queue picks the next point.
RouteGrid :: {}.{
	Point : { x : F64, y : F64 }
	Bounds : { min_x : F64, min_y : F64, max_x : F64, max_y : F64 }

	## Axes of the legs immediately before and after this search. A free
	## end has no adjacent leg, so either direction costs the same there.
	Ends : { entry : [Free, Horizontal, Vertical], exit : [Free, Horizontal, Vertical] }

	Query : {
		start : Point,
		finish : Point,
		boxes : List(Bounds),
		bend_penalty : F64,
		shared_penalty : F64,
		shared : List(Bounds),
		limits : Bounds,
		budget : U64,
		ends : Ends,
	}

	## The positions `0..<n`.
	indices : U64 -> List(U64)
	indices = |n| List.repeat(0, n).map_with_index(|_, i| i)

	# A state's tie-break uses coordinates in first-appearance order.
	# A walk needs the same coordinates in spatial order. One stable
	# sort gives both permutations, including the sign of the first zero.
	Axis : { values : List(F64), sorted : List(F64), order : List(U64), rank : List(U64) }
	axis : F64, F64, List(Bounds), { low : F64, high : F64, horizontal : Bool } -> Axis
	axis = |start, finish, boxes, { low, high, horizontal }| {
		var $values = List.with_capacity(boxes.len() * 2 + 4).append(start).append(finish)
		if F64.is_finite(low) and F64.is_finite(high) and high - low < F64.highest {
			$values = $values.append(low).append(high)
		}
		for box in boxes {
			lo = if horizontal {
				box.min_x
			} else {
				box.min_y
			}
			hi = if horizontal {
				box.max_x
			} else {
				box.max_y
			}
			if lo >= low and lo <= high {
				$values = $values.append(lo)
			}
			if hi >= low and hi <= high {
				$values = $values.append(hi)
			}
		}
		values = $values
		n = values.len()
		var $first = List.repeat(n, n)
		var $sorted = List.with_capacity(n)
		for i in RouteSort.by_value(values) {
			v = values.get(i) ?? crash "missing input coordinate"
			if $sorted.last() != Ok(v) {
				$first = $first.set(i, $sorted.len()) ?? []
				$sorted = $sorted.append(v)
			}
		}
		count = $sorted.len()
		var $order = List.repeat(0.U64, count)
		var $rank = List.with_capacity(count)
		var $unique = List.with_capacity(count)
		for i in 0..<n {
			at = $first.get(i) ?? n
			if at < n {
				$order = $order.set(at, $unique.len()) ?? []
				$rank = $rank.append(at)
				$unique = $unique.append(values.get(i) ?? crash "missing first coordinate")
			}
		}
		{ values: $unique, sorted: $sorted, order: $order, rank: $rank }
	}

	## The first position whose value is greater than `value`.
	first_above : List(F64), F64 -> U64
	first_above = |sorted, value| {
		var $lo = 0
		var $hi = sorted.len()
		while $lo < $hi {
			mid = ($lo + $hi) // 2
			if (sorted.get(mid) ?? 0) > value {
				$hi = mid
			} else {
				$lo = mid + 1
			}
		}
		$lo
	}

	## The first position whose value is at least `value`.
	first_at_least : List(F64), F64 -> U64
	first_at_least = |sorted, value| {
		var $lo = 0
		var $hi = sorted.len()
		while $lo < $hi {
			mid = ($lo + $hi) // 2
			if (sorted.get(mid) ?? 0) >= value {
				$hi = mid
			} else {
				$lo = mid + 1
			}
		}
		$lo
	}

	## The two sweeps share the same ranges and counts. Only the
	## order of intervals inside each line changes.
	LineRanges : { shift : U8, offsets : List(U64), ranges : List({ from : U64, to : U64 }), total : U64 }
	line_ranges : List(F64), List({ lo : F64, hi : F64 }) -> LineRanges
	line_ranges = |sorted, intervals| {
		# An interval can span every line even when all boxes are
		# disjoint. Limit the total number of entries by collecting
		# neighboring lines in power-of-two blocks. Each interval
		# touches at most its length divided by block size plus two.
		var $ranges = List.with_capacity(intervals.len())
		var $span = 0.U64
		for interval in intervals {
			from = RouteGrid.first_above(sorted, interval.lo)
			to = RouteGrid.first_at_least(sorted, interval.hi).max(from)
			$ranges = $ranges.append({ from, to })
			$span = $span + (to - from)
		}
		var $shift = 0.U8
		while $span.shr_zf_wrap($shift) > 8 * (sorted.len() + intervals.len()) {
			$shift = $shift + 1
		}
		shift = $shift
		if shift > 0 {
			for i in 0..<$ranges.len() {
				range = $ranges.get(i) ?? crash "missing line range"
				if range.from < range.to {
					$ranges = $ranges.set(i, { from: range.from.shr_zf_wrap(shift), to: (range.to - 1).shr_zf_wrap(shift) + 1 }) ?? []
				}
			}
		}
		ranges = $ranges
		lines = if sorted.is_empty() {
			0.U64
		} else {
			(sorted.len() - 1).shr_zf_wrap(shift) + 1
		}
		var $counts = List.repeat(0, lines + 1)
		for range in ranges {
			if range.from < range.to {
				for line in range.from..<range.to {
					$counts = $counts.set(line, ($counts.get(line) ?? 0) + 1) ?? []
				}
			}
		}
		var $offsets = List.with_capacity(lines + 1)
		var $total = 0
		for line in 0..<(lines + 1) {
			$offsets = $offsets.append($total)
			$total = $total + ($counts.get(line) ?? 0)
		}
		{ shift, offsets: $offsets, ranges, total: $total }
	}

	## For each block of lines, list candidate intervals in sweep
	## order. A block of one line gives exact membership. For larger
	## blocks, check each candidate against the actual coordinate.
	crossing_lines : LineRanges, List(U64) -> { offsets : List(U64), entries : List(U64) }
	crossing_lines = |plan, order| {
		{ offsets, ranges, total, shift: _ } = plan
		var $cursor = offsets
		var $entries = List.repeat(0, total)
		for index in order {
			range = ranges.get(index) ?? { from: 0, to: 0 }
			if range.from < range.to {
				for line in range.from..<range.to {
					slot = $cursor.get(line) ?? 0
					$entries = $entries.set(slot, index) ?? []
					$cursor = $cursor.set(line, slot + 1) ?? []
				}
			}
		}
		{ offsets, entries: $entries }
	}

	point_blocked : Point, List(Bounds) -> Bool
	point_blocked = |point, boxes| boxes.any(|box| point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y)

	segment_hits : Point, Point, Bounds -> Bool
	segment_hits = |a, b, box| if a.x == b.x {
		a.x > box.min_x and a.x < box.max_x and a.y.min(b.y) < box.max_y and a.y.max(b.y) > box.min_y
	} else if a.y == b.y {
		a.y > box.min_y and a.y < box.max_y and a.x.min(b.x) < box.max_x and a.x.max(b.x) > box.min_x
	} else {
		False
	}

	path_visible : List(Point), List(Bounds) -> Bool
	path_visible = |points, boxes| points.fold_with_index(
		True,
		|clear, a, i| match points.get(i + 1) {
			Ok(b) => clear and (a.x == b.x or a.y == b.y) and boxes.all(|box| RouteGrid.segment_hits(a, b, box) == False)
			Err(_) => clear
		},
	)

	## The thin box around every segment of every earlier route; touching it
	## counts as sharing that segment.
	segment_boxes : List(List(Point)) -> List(Bounds)
	segment_boxes = |routes| {
		var $boxes = []
		for points in routes {
			var $previous = Err(NoPoint)
			for d in points {
				match $previous {
					Ok(c) => {
						$boxes = $boxes.append({ min_x: c.x.min(d.x) - 0.000001, min_y: c.y.min(d.y) - 0.000001, max_x: c.x.max(d.x) + 0.000001, max_y: c.y.max(d.y) + 0.000001 })
					}
					Err(_) => {}
				}
				$previous = Ok(d)
			}
		}
		$boxes
	}

	# Keep one entry per candidate. Move parents or children into
	# the hole and write the displaced entry once, at its final slot.
	Entry : { estimate : F64, cost : F64, state : U64, slot : U64 }

	heap_less : Entry, Entry -> Bool
	heap_less = |a, b| a.estimate < b.estimate or (a.estimate == b.estimate and a.state < b.state)

	push : List(Entry), Entry -> List(Entry)
	push = |heap, entry| {
		var $at = heap.len()
		var $queue = heap.append(entry)
		while $at > 0 {
			parent = ($at - 1) // 2
			above = $queue.get(parent) ?? crash "missing search parent"
			if !RouteGrid.heap_less(entry, above) {
				break
			}
			$queue = $queue.set($at, above) ?? []
			$at = parent
		}
		$queue.set($at, entry) ?? []
	}

	pop : List(Entry) -> List(Entry)
	pop = |heap| {
		last = heap.last() ?? crash "empty search queue"
		var $queue = heap.drop_last(1)
		size = $queue.len()
		if size == 0 {
			return $queue
		}
		var $at = 0.U64
		while 2 * $at + 1 < size {
			left = 2 * $at + 1
			first = $queue.get(left) ?? crash "missing left child"
			right = left + 1
			second = $queue.get(right) ?? first
			before = RouteGrid.heap_less(second, first)
			next = if before {
				second
			} else {
				first
			}
			if !RouteGrid.heap_less(next, last) {
				break
			}
			$queue = $queue.set($at, next) ?? []
			$at = if before {
				right
			} else {
				left
			}
		}
		$queue.set($at, last) ?? []
	}

	everywhere : Bounds
	everywhere = { min_x: 0 - F64.highest, min_y: 0 - F64.highest, max_x: F64.highest, max_y: F64.highest }

	free : Ends
	free = { entry: Free, exit: Free }

	## Find a least-cost grid path including both endpoints. Count bends
	## at the joins to any fixed legs. Ignore boxes containing an endpoint.
	## Return an empty list if the goal is unreachable within the window
	## or the expansion budget runs out.
	between : Query -> List(Point)
	between = |query| RouteGrid.search(query, Pruned)

	# A straight leg crossing a centered wall needs at least two bends
	# and twice the half-height in extra distance. When the nearest rows
	# are both clear and unshared, going directly via either row attains
	# that bound. The grid encounters the lower coordinate first. An
	# equally cheap subdivision cannot replace a direct predecessor.
	# With fixed ends the same detour remains optimal. In the horizontal
	# case every path must move vertically, horizontally past the wall,
	# then vertically back. Each horizontal end adds at least one bend
	# to those two. This detour attains that bound for every pair of ends.
	aligned_detour : Point, Point, List(Bounds), F64, List(Bounds), Bounds, U64 -> List(Point)
	aligned_detour = |start, finish, boxes, bend, shared, window, budget| {
		RouteGrid.detour_in(start, finish, boxes.len(), |i| boxes.get(i) ?? crash "missing obstacle", |_, _| True, bend, shared, window, budget)
	}

	# A spatial index can supply an upper bound on candidate count
	# without first listing every obstacle. Check membership only
	# when a box could establish or disqualify a detour.
	detour_in : Point, Point, U64, (U64 -> Bounds), (U64, Bounds -> Bool), F64, List(Bounds), Bounds, U64 -> List(Point)
	detour_in = |start, finish, count, box_at, kept, bend, shared, window, budget| {
		vertical = start.x.to_bits() == finish.x.to_bits()
		if (!vertical and start.y.to_bits() != finish.y.to_bits()) or start == finish or bend <= 0 {
			return []
		}
		# Only the center and the two detour rows can be expanded before
		# the goal. Count both arrival directions at every possible column.
		if budget <= (count * 2 + 4) * 6 {
			return []
		}
		orient = |box| if vertical {
			{ min_x: box.min_y, max_x: box.max_y, min_y: box.min_x, max_y: box.max_x }
		} else box
		from = if (vertical) start.y else start.x
		to = if (vertical) finish.y else finish.x
		y = if (vertical) start.x else start.y
		lo = from.min(to)
		hi = from.max(to)
		limits = orient(window)
		var $wall = limits
		var $found = False
		for i in 0..<count {
			rect = box_at(i)
			box = orient(rect)
			if box.min_y < y and y < box.max_y and box.min_x < hi and box.max_x > lo and kept(i, rect) {
				$wall = box
				$found = True
				break
			}
		}
		if !$found {
			return []
		}
		wall = $wall
		height = y - wall.min_y
		allowance = height + bend
		extra = allowance * 2
		cost = hi - lo + extra
		if wall.min_x >= wall.max_x or wall.max_y - y != height or !F64.is_finite(cost) {
			return []
		}
		# The window edges must lie well beyond the cheapest path.
		# Visiting one costs at least twice the allowance for the
		# whole detour. Require that even 1/32 of that gap exceeds
		# rounding error in a cost addition.
		if cost + extra / 32 <= cost or y - limits.min_y <= extra or limits.max_y - y <= extra or lo - limits.min_x <= extra or limits.max_x - hi <= extra {
			return []
		}
		for rect in shared {
			box = orient(rect)
			if box.max_y >= wall.min_y and box.min_y <= wall.max_y {
				return []
			}
		}
		# Fractional grid steps can make a subdivided move round down.
		# Require whole multiples of the spacing at the final cost so
		# every sum up to that cost is exact. The power of two at the
		# start of its exponent range has the same spacing.
		scale = F64.from_bits(cost.to_bits().bitwise_and(0x7ff0000000000000))
		exact = |v| v.abs() >= scale or (scale + v.abs()) - scale == v.abs()
		if !exact(from) or !exact(to) or !exact(y) or !exact(bend) {
			return []
		}
		for i in 0..<count {
			rect = box_at(i)
			box = orient(rect)
			precise = exact(box.min_x) and exact(box.max_x) and exact(box.min_y) and exact(box.max_y)
			same = box.min_y.to_bits() == wall.min_y.to_bits() and box.max_y.to_bits() == wall.max_y.to_bits()
			# A different edge within reach could change the row order
			# or the expansion count. A taller box might obstruct a turn.
			far = y - box.max_y > allowance or box.min_y - y > allowance
			conflict = !same and !far and ((box.min_x < hi and box.max_x > lo) or y - box.min_y <= allowance or box.max_y - y <= allowance)
			if (!precise or conflict) and kept(i, rect) {
				return []
			}
		}
		if vertical {
			[start, { x: wall.min_y, y: from }, { x: wall.min_y, y: to }, finish]
		} else {
			[start, { x: from, y: wall.min_y }, { x: to, y: wall.min_y }, finish]
		}
	}

	# A ray beyond the goal's projection cannot get cheaper. Keep
	# separate minima for queue priority and cost after a required
	# turn. Different rays can attain the two minima.
	Deferred : { estimate : F64, cost : F64 }
	defer_ray : Deferred, F64, F64, F64 -> Deferred
	defer_ray = |tails, candidate, distance, turn| {
		estimate: tails.estimate.min(candidate + distance),
		cost: tails.cost.min(candidate + turn),
	}

	# Both modes respect the same window and expansion budget.
	# Full omits the shortcut and deferral of distant moves.
	search : Query, [Pruned, Full] -> List(Point)
	search = |query, mode| {
		{ start, finish, boxes: all_boxes, bend_penalty, shared_penalty, shared, limits, budget, ends } = query
		inside = |point, box| point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y
		boxes = all_boxes.keep_if(|box| !inside(start, box) and !inside(finish, box))
		if mode == Pruned {
			shortcut = RouteGrid.aligned_detour(start, finish, boxes, bend_penalty, shared, limits, budget)
			if !shortcut.is_empty() {
				return shortcut
			}
		}
		low_x = limits.min_x.min(start.x).min(finish.x)
		high_x = limits.max_x.max(start.x).max(finish.x)
		low_y = limits.min_y.min(start.y).min(finish.y)
		high_y = limits.max_y.max(start.y).max(finish.y)
		{ values: xs, sorted: sorted_x, rank: x_rank, order: x_order } = RouteGrid.axis(start.x, finish.x, boxes, { low: low_x, high: high_x, horizontal: True })
		{ values: ys, sorted: sorted_y, rank: y_rank, order: y_order } = RouteGrid.axis(start.y, finish.y, boxes, { low: low_y, high: high_y, horizontal: False })
		remaining = |key| ((xs.get(key // ys.len().max(1)) ?? 0) - finish.x).abs() + ((ys.get(key % ys.len().max(1)) ?? 0) - finish.y).abs()
		nx = xs.len()
		ny = ys.len()
		every_box = RouteGrid.indices(boxes.len())
		row_plan = RouteGrid.line_ranges(sorted_y, boxes.map(|box| { lo: box.min_y, hi: box.max_y }))
		rows = RouteGrid.crossing_lines(row_plan, every_box)
		column_plan = RouteGrid.line_ranges(sorted_x, boxes.map(|box| { lo: box.min_x, hi: box.max_x }))
		columns = RouteGrid.crossing_lines(column_plan, every_box)
		shared_y = RouteGrid.line_ranges(sorted_y, shared.map(|box| { lo: box.min_y, hi: box.max_y }))
		shared_x = RouteGrid.line_ranges(sorted_x, shared.map(|box| { lo: box.min_x, hi: box.max_x }))
		rows_by_min = RouteGrid.crossing_lines(shared_y, RouteSort.by_value(shared.map(|box| box.min_x)))
		rows_by_max = RouteGrid.crossing_lines(shared_y, RouteSort.by_value(shared.map(|box| 0 - box.max_x)))
		columns_by_min = RouteGrid.crossing_lines(shared_x, RouteSort.by_value(shared.map(|box| box.min_y)))
		columns_by_max = RouteGrid.crossing_lines(shared_x, RouteSort.by_value(shared.map(|box| 0 - box.max_y)))
		# A grid point's key orders points as the search's deterministic tie-break.
		# Neither end lies inside a kept obstacle, so both are grid points.
		origin = 0
		if nx == 0 {
			[]
		} else {
			fx = if finish.x == start.x {
				0
			} else {
				1
			}
			fy = if finish.y == start.y {
				0
			} else {
				1
			}
			finish_key = fx * ny + fy
			# Only reached states are stored: a state's slot is found through an
			# open-addressing table keyed by state, and cost, predecessor and
			# visited flag live in slot-indexed lists.
			state_count = nx * ny * 2
			unset = state_count
			# Scan at most one expansion budget along a ray unless the
			# target lies farther ahead. Past its projection both the cost
			# and the remaining distance are nondecreasing, so the first
			# deferred move bounds the whole tail. Always admit the goal.
			ray_limit = if (mode == Pruned) budget else U64.highest
			var $deferred = { estimate: F64.infinity, cost: F64.infinity }
			empty = U64.highest
			var $table = List.repeat(empty, 64)
			var $table_slot = List.repeat(0, 64)
			var $slot_state = [origin * 2, origin * 2 + 1]
			var $cost = [0.0, 0.0]
			var $previous = [unset, unset]
			var $visited = [False, False]
			first_at = RouteGrid.table_find($table, origin * 2)
			$table = $table.set(first_at, origin * 2) ?? []
			$table_slot = $table_slot.set(first_at, 0) ?? []
			second_at = RouteGrid.table_find($table, origin * 2 + 1)
			$table = $table.set(second_at, origin * 2 + 1) ?? []
			$table_slot = $table_slot.set(second_at, 1) ?? []
			# The queue orders by cost so far plus the remaining Manhattan
			# distance, which never overestimates.
			initial = { estimate: remaining(origin), cost: 0.F64, state: origin * 2, slot: 0.U64 }
			# Start as if we just arrived on the preceding leg. A free
			# start keeps the existing expansion order and budget.
			vertical = { ..initial, state: origin * 2 + 1, slot: 1 }
			var $heap = match ends.entry {
				Horizontal => [initial]
				Vertical => [vertical]
				Free => [initial, vertical]
			}
			# The first goal popped must already include its final turn.
			# Only the arrival perpendicular to the following leg pays it.
			turn_at_exit = match ends.exit {
				Horizontal => finish_key * 2 + 1
				Vertical => finish_key * 2
				Free => unset
			}
			# Moves found from the current point; the list is reused, and only its
			# first `$move_count` entries belong to the current point.
			var $moves = List.with_capacity(64)
			var $move_count = 0
			var $searching = True
			var $expanded = 0
			var $goal_cost = F64.infinity
			var $exhausted = False
			while $searching {
				# A deferred move might win even a tie. Restart once with
				# the same budget before we would expand a different state.
				if $deferred.estimate < F64.infinity and $deferred.cost <= $goal_cost and $expanded < budget and ($heap.first() ?? { ..initial, estimate: F64.infinity }).estimate >= $deferred.estimate {
					return RouteGrid.search(query, Full)
				}
				if $heap.is_empty() {
					$searching = False
				} else if $expanded >= budget {
					$searching = False
					$exhausted = True
				} else {
					best = $heap.first() ?? crash "missing search candidate"
					popped_cost = best.cost
					popped = best.state
					popped_slot = best.slot
					$heap = RouteGrid.pop($heap)
					stale = ($visited.get(popped_slot) ?? True) or popped_cost != ($cost.get(popped_slot) ?? F64.infinity)
					key = popped // 2
					arrival_axis = popped % 2
					xi = key // ny
					yi = key % ny
					# Leaving the line or changing axis at the exit costs
					# at least one turn. Add just that charge so the bound
					# also holds for rounded sums. Keep all possible ties.
					after_row = if (yi != fy or ends.exit == Vertical) bend_penalty else 0
					after_column = if (xi != fx or ends.exit == Horizontal) bend_penalty else 0
					required = if (arrival_axis == 0) after_row else after_column
					if stale or (key != origin and key != finish_key and popped_cost + required > $goal_cost) {
						{}
					} else if key == finish_key {
						$searching = False
					} else {
						$expanded = $expanded + 1
						px = xs.get(xi) ?? 0
						py = ys.get(yi) ?? 0
						rx = x_rank.get(xi) ?? 0
						ry = y_rank.get(yi) ?? 0
						free_start = key == origin and ends.entry == Free
						nothing = { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
						$move_count = 0
						# Moves along the row: everything visible left and right.
						row_turn = if free_start or arrival_axis == 0 {
							0
						} else {
							bend_penalty
						}
						var $right_limit = F64.infinity
						var $left_limit = 0 - F64.infinity
						rows_block = ry.shr_zf_wrap(row_plan.shift)
						for slot in (rows.offsets.get(rows_block) ?? 0)..<(rows.offsets.get(rows_block + 1) ?? 0) {
							box = boxes.get(rows.entries.get(slot) ?? 0) ?? nothing
							if row_plan.shift == 0 or (box.min_y < py and py < box.max_y) {
								if box.max_x > px and box.min_x < $right_limit {
									$right_limit = box.min_x
								}
								if box.min_x < px and box.max_x > $left_limit {
									$left_limit = box.max_x
								}
							}
						}
						rows_by_block = ry.shr_zf_wrap(shared_y.shift)
						row_end = rows_by_min.offsets.get(rows_by_block + 1) ?? 0
						var $pointer = rows_by_min.offsets.get(rows_by_block) ?? 0
						var $touching = 0.U64
						var $b = rx + 1
						while $b < nx and (sorted_x.get($b) ?? 0) <= $right_limit {
							qx = sorted_x.get($b) ?? 0
							while $pointer < row_end and (shared.get(rows_by_min.entries.get($pointer) ?? 0) ?? nothing).min_x < qx {
								segment = (shared.get(rows_by_min.entries.get($pointer) ?? 0) ?? nothing)
								if segment.max_x > px and (shared_y.shift == 0 or (segment.min_y < py and py < segment.max_y)) {
									$touching = $touching + 1
								}
								$pointer = $pointer + 1
							}
							candidate = popped_cost + (qx - px).abs() + (py - py).abs() + row_turn + $touching.to_f64() * shared_penalty
							if qx > finish.x and $b - rx > ray_limit {
								$deferred = RouteGrid.defer_ray($deferred, candidate, (qx - finish.x).abs() + (py - finish.y).abs(), after_row)
								break
							}
							$moves = if $move_count < $moves.len() {
								($moves.set($move_count, { state: ((x_order.get($b) ?? 0) * ny + yi) * 2, candidate }) ?? [])
							} else {
								$moves.append({ state: ((x_order.get($b) ?? 0) * ny + yi) * 2, candidate })
							}
							$move_count = $move_count + 1
							$b = $b + 1
						}
						row_back_end = rows_by_max.offsets.get(rows_by_block + 1) ?? 0
						$pointer = rows_by_max.offsets.get(rows_by_block) ?? 0
						$touching = 0
						$b = rx
						while $b > 0 and (sorted_x.get($b - 1) ?? 0) >= $left_limit {
							qx = sorted_x.get($b - 1) ?? 0
							while $pointer < row_back_end and (shared.get(rows_by_max.entries.get($pointer) ?? 0) ?? nothing).max_x > qx {
								segment = (shared.get(rows_by_max.entries.get($pointer) ?? 0) ?? nothing)
								if segment.min_x < px and (shared_y.shift == 0 or (segment.min_y < py and py < segment.max_y)) {
									$touching = $touching + 1
								}
								$pointer = $pointer + 1
							}
							candidate = popped_cost + (qx - px).abs() + (py - py).abs() + row_turn + $touching.to_f64() * shared_penalty
							if qx < finish.x and rx - $b + 1 > ray_limit {
								$deferred = RouteGrid.defer_ray($deferred, candidate, (qx - finish.x).abs() + (py - finish.y).abs(), after_row)
								break
							}
							$moves = if $move_count < $moves.len() {
								($moves.set($move_count, { state: ((x_order.get($b - 1) ?? 0) * ny + yi) * 2, candidate }) ?? [])
							} else {
								$moves.append({ state: ((x_order.get($b - 1) ?? 0) * ny + yi) * 2, candidate })
							}
							$move_count = $move_count + 1
							$b = $b - 1
						}
						# Moves along the column: everything visible up and down.
						column_turn = if free_start or arrival_axis == 1 {
							0
						} else {
							bend_penalty
						}
						var $down_limit = F64.infinity
						var $up_limit = 0 - F64.infinity
						columns_block = rx.shr_zf_wrap(column_plan.shift)
						for slot in (columns.offsets.get(columns_block) ?? 0)..<(columns.offsets.get(columns_block + 1) ?? 0) {
							box = boxes.get(columns.entries.get(slot) ?? 0) ?? nothing
							if column_plan.shift == 0 or (box.min_x < px and px < box.max_x) {
								if box.max_y > py and box.min_y < $down_limit {
									$down_limit = box.min_y
								}
								if box.min_y < py and box.max_y > $up_limit {
									$up_limit = box.max_y
								}
							}
						}
						columns_by_block = rx.shr_zf_wrap(shared_x.shift)
						column_end = columns_by_min.offsets.get(columns_by_block + 1) ?? 0
						$pointer = columns_by_min.offsets.get(columns_by_block) ?? 0
						$touching = 0
						var $c = ry + 1
						while $c < ny and (sorted_y.get($c) ?? 0) <= $down_limit {
							qy = sorted_y.get($c) ?? 0
							while $pointer < column_end and (shared.get(columns_by_min.entries.get($pointer) ?? 0) ?? nothing).min_y < qy {
								segment = (shared.get(columns_by_min.entries.get($pointer) ?? 0) ?? nothing)
								if segment.max_y > py and (shared_x.shift == 0 or (segment.min_x < px and px < segment.max_x)) {
									$touching = $touching + 1
								}
								$pointer = $pointer + 1
							}
							candidate = popped_cost + (px - px).abs() + (qy - py).abs() + column_turn + $touching.to_f64() * shared_penalty
							if qy > finish.y and $c - ry > ray_limit {
								$deferred = RouteGrid.defer_ray($deferred, candidate, (px - finish.x).abs() + (qy - finish.y).abs(), after_column)
								break
							}
							$moves = if $move_count < $moves.len() {
								($moves.set($move_count, { state: (xi * ny + (y_order.get($c) ?? 0)) * 2 + 1, candidate }) ?? [])
							} else {
								$moves.append({ state: (xi * ny + (y_order.get($c) ?? 0)) * 2 + 1, candidate })
							}
							$move_count = $move_count + 1
							$c = $c + 1
						}
						column_back_end = columns_by_max.offsets.get(columns_by_block + 1) ?? 0
						$pointer = columns_by_max.offsets.get(columns_by_block) ?? 0
						$touching = 0
						$c = ry
						while $c > 0 and (sorted_y.get($c - 1) ?? 0) >= $up_limit {
							qy = sorted_y.get($c - 1) ?? 0
							while $pointer < column_back_end and (shared.get(columns_by_max.entries.get($pointer) ?? 0) ?? nothing).max_y > qy {
								segment = (shared.get(columns_by_max.entries.get($pointer) ?? 0) ?? nothing)
								if segment.min_y < py and (shared_x.shift == 0 or (segment.min_x < px and px < segment.max_x)) {
									$touching = $touching + 1
								}
								$pointer = $pointer + 1
							}
							candidate = popped_cost + (px - px).abs() + (qy - py).abs() + column_turn + $touching.to_f64() * shared_penalty
							if qy < finish.y and ry - $c + 1 > ray_limit {
								$deferred = RouteGrid.defer_ray($deferred, candidate, (px - finish.x).abs() + (qy - finish.y).abs(), after_column)
								break
							}
							$moves = if $move_count < $moves.len() {
								($moves.set($move_count, { state: (xi * ny + (y_order.get($c - 1) ?? 0)) * 2 + 1, candidate }) ?? [])
							} else {
								$moves.append({ state: (xi * ny + (y_order.get($c - 1) ?? 0)) * 2 + 1, candidate })
							}
							$move_count = $move_count + 1
							$c = $c - 1
						}
						# Every move reaches a distinct state, so their order does not matter.
						for move_index in 0..<$move_count {
							move = $moves.get(move_index) ?? { state: 0, candidate: F64.infinity }
							cost_to_move = if move.state == turn_at_exit {
								move.candidate + bend_penalty
							} else move.candidate
							found_at = RouteGrid.table_find($table, move.state)
							known = ($table.get(found_at) ?? empty) == move.state
							slot = if known {
								$table_slot.get(found_at) ?? 0
							} else {
								$slot_state.len()
							}
							improves = if known {
								!($visited.get(slot) ?? True) and cost_to_move < ($cost.get(slot) ?? F64.infinity)
							} else {
								cost_to_move < F64.infinity
							}
							if improves {
								if known {
									$cost = $cost.set(slot, cost_to_move) ?? []
									$previous = $previous.set(slot, popped) ?? []
								} else {
									$table = $table.set(found_at, move.state) ?? []
									$table_slot = $table_slot.set(found_at, slot) ?? []
									$slot_state = $slot_state.append(move.state)
									$cost = $cost.append(cost_to_move)
									$previous = $previous.append(popped)
									$visited = $visited.append(False)
									if $slot_state.len() * 2 > $table.len() {
										# Keep the table at most half full.
										capacity = $table.len() * 2
										var $grown = List.repeat(empty, capacity)
										var $grown_slot = List.repeat(0, capacity)
										for index in 0..<$slot_state.len() {
											state = $slot_state.get(index) ?? 0
											at = RouteGrid.table_find($grown, state)
											$grown = $grown.set(at, state) ?? []
											$grown_slot = $grown_slot.set(at, index) ?? []
										}
										$table = $grown
										$table_slot = $grown_slot
									}
								}
								if move.state // 2 == finish_key {
									$goal_cost = $goal_cost.min(cost_to_move)
								}
								$heap = RouteGrid.push($heap, { estimate: cost_to_move + remaining(move.state // 2), cost: cost_to_move, state: move.state, slot })
							}
						}
						$visited = $visited.set(popped_slot, True) ?? []
					}
				}
			}
			table = $table
			table_slot = $table_slot
			cost = $cost
			previous = $previous
			cost_of = |state| {
				at = RouteGrid.table_find(table, state)
				if (table.get(at) ?? empty) == state {
					cost.get(table_slot.get(at) ?? 0) ?? F64.infinity
				} else {
					F64.infinity
				}
			}
			previous_of = |state| {
				at = RouteGrid.table_find(table, state)
				if (table.get(at) ?? empty) == state {
					previous.get(table_slot.get(at) ?? 0) ?? unset
				} else {
					unset
				}
			}
			finish_horizontal = finish_key * 2
			finish_vertical = finish_horizontal + 1
			finish_state = if cost_of(finish_horizontal) <= cost_of(finish_vertical) {
				finish_horizontal
			} else {
				finish_vertical
			}
			if $exhausted or F64.is_finite(cost_of(finish_state)) == False {
				[]
			} else {
				# Walk back to the origin; an unrecorded step stands for the finish.
				var $reversed = []
				var $state = finish_state
				var $fuel = state_count + 1
				while $fuel > 0 and $state // 2 != origin {
					if $state == unset {
						$reversed = $reversed.append(finish)
						$state = origin * 2
					} else {
						k = $state // 2
						$reversed = $reversed.append({ x: xs.get(k // ny) ?? 0, y: ys.get(k % ny) ?? 0 })
						$state = previous_of($state)
					}
					$fuel = $fuel - 1
				}
				rebuilt = [start].concat($reversed.rev())
				if RouteGrid.path_visible(rebuilt, boxes) {
					rebuilt
				} else {
					[]
				}
			}
		}
	}

	## The table position holding `state`, or the empty position where it
	## belongs. The table is a power of two in size and never full.
	table_find : List(U64), U64 -> U64
	table_find = |table, state| {
		mask = table.len() - 1
		var $at = state.times_wrap(11400714819323198485).shr_zf_wrap(29).bitwise_and(mask)
		var $looking = True
		while $looking {
			here = table.get($at) ?? U64.highest
			if here == state or here == U64.highest {
				$looking = False
			} else {
				$at = ($at + 1).bitwise_and(mask)
			}
		}
		$at
	}
}

## A centered wall has equally short detours on both sides.
## Even with many intermediate lines, the first side wins the same
## tie as the ordinary search, in either direction on either axis.
expect {
	limits = { min_x: -1000.F64, min_y: -1000.F64, max_x: 1000.F64, max_y: 1000.F64 }
	[True, False].all(
		|vertical| {
			point = |x, y| if vertical {
				{ x: y, y: x }
			} else { x, y }
			box = |left, right, low, high| if vertical {
				{ min_x: low, max_x: high, min_y: left, max_y: right }
			} else { min_x: left, max_x: right, min_y: low, max_y: high }
			distant = RouteGrid.indices(24).map(
				|i| {
					x = i.to_f64() * 4 + 0.125
					box(x, x + 1, 128, 144)
				},
			)
			boxes = distant.append(box(20, 40, -12, 12)).append(box(100, 160, -32, 32))
			[True, False].all(
				|reverse| {
					x = if (reverse) 100.F64 else 0
					y = 100 - x
					a = point(x, 0)
					b = point(y, 0)
					via = RouteGrid.aligned_detour(a, b, boxes, 16, [], limits, 4000)
					via == [a, point(x, -12), point(y, -12), b]
						and via == RouteGrid.search({ start: a, finish: b, boxes, bend_penalty: 16, shared_penalty: 4, shared: [], limits, budget: 4000, ends: RouteGrid.free }, Full)
						and RouteGrid.aligned_detour(a, b, boxes, 16, [], limits, 8).is_empty()
						and RouteGrid.aligned_detour(a, b, boxes, 16, [box(10, 30, -13, -11)], limits, 4000).is_empty()
						and RouteGrid.aligned_detour(a, b, boxes.append(box(0.1, 1, 128, 144)), 16, [], limits, 4000).is_empty()
						and RouteGrid.aligned_detour(a, b, boxes.append(box(60, 80, -12, 14)), 16, [], limits, 4000).is_empty()
				},
			)
		},
	)
}

## The elbow costs 24 units of travel and one turn. Continuing straight
## past the elbow cannot avoid that turn. Even with many distant lines,
## the same elbow should win within a small expansion budget.
expect {
	start = { x: -32.F64, y: 0.F64 }
	finish = { x: -16.F64, y: -8.F64 }
	boxes = RouteGrid.indices(125).map(
		|i| {
			at = i.to_f64() * 2
			{ min_x: at + 10, max_x: at + 11, min_y: at + 1, max_y: at + 2 }
		},
	)
	query = { start, finish, boxes, bend_penalty: 300.F64, shared_penalty: 0.F64, shared: [], limits: RouteGrid.everywhere, budget: 64.U64, ends: RouteGrid.free }
	expected = [start, { x: start.x, y: finish.y }, finish]
	RouteGrid.between(query) == expected
		and RouteGrid.search(query, Full) == expected
		and RouteGrid.between({ ..query, budget: 1 }).is_empty()
}

## A shallow wall and a tall wall must give the same answer as
## scanning every visible move at each expansion limit.
expect {
	start = { x: 0.F64, y: 0.F64 }
	finish = { x: 100.F64, y: 0.F64 }
	limits = { min_x: -1000.F64, min_y: -1000.F64, max_x: 1000.F64, max_y: 1000.F64 }
	extras = RouteGrid.indices(30).map(
		|i| {
			at = 750 + i.to_f64() * 4
			{ min_x: at, min_y: at, max_x: at + 1, max_y: at + 1 }
		},
	)
	# The end axes determine which elbow wins.
	high_bend = RouteGrid.between({
		start,
		finish: { x: 100, y: 50 },
		boxes: extras,
		bend_penalty: 300,
		shared_penalty: 0,
		shared: [],
		limits,
		budget: 1000,
		ends: { entry: Horizontal, exit: Vertical },
	})
	high_bend == [start, finish, { x: 100, y: 50 }] and [20.F64, 500].all(
		|height| {
			boxes = extras.append({ min_x: 40, max_x: 60, min_y: 0 - height, max_y: height })
			[1.U64, 3, 8, 32, 1000].all(
				|budget| {
					query = { start, finish, boxes, bend_penalty: 16, shared_penalty: 4, shared: [], limits, budget, ends: RouteGrid.free }
					path = RouteGrid.between(query)
					path == RouteGrid.search(query, Full) and (budget != 1000 or !path.is_empty())
				},
			)
		},
	)
}

# Adjacent lines share storage, including on interval boundaries.
# Filtering must preserve exactly the original sweep order.
expect {
	ids = RouteGrid.indices(96)
	lines = ids.map(|i| i.to_f64())
	intervals = ids.map(|i| { lo: (i % 32).to_f64(), hi: 95 - (i % 34).to_f64() }).concat([{ lo: 48, hi: 48 }, { lo: -2, hi: -1 }])
	order = RouteGrid.indices(intervals.len()).map(|i| intervals.len() - 1 - i)
	plan = RouteGrid.line_ranges(lines, intervals)
	table = RouteGrid.crossing_lines(plan, order)
	plan.shift > 0 and plan.total <= 8 * lines.len() + 10 * intervals.len() and ids.all(
		|line| {
			block = line.shr_zf_wrap(plan.shift)
			from = table.offsets.get(block) ?? crash "missing block"
			to = table.offsets.get(block + 1) ?? crash "missing end"
			crosses = |i| {
				range = intervals.get(i) ?? crash "missing interval"
				range.lo < line.to_f64() and line.to_f64() < range.hi
			}
			table.entries.drop_first(from).take_first(to - from).keep_if(crosses) == order.keep_if(crosses)
		},
	)
}

expect {
	axis = RouteGrid.axis(-0.0, 0.0, [{ min_x: -1, max_x: 1, min_y: 2, max_y: 3 }], { low: -2, high: 2, horizontal: True })
	axis.rank == [2, 0, 4, 1, 3] and axis.order == [1, 3, 0, 4, 2] and (axis.sorted.get(2) ?? 1).to_bits() == (-0.0.F64).to_bits()
}
