import EdgeIndex
import RouteSort
import Solver
import SlotSet

# When every pair separates along one axis, the solver visits
# tied pairs by left index then right index. It merges a prefix of
# the input with one singleton at a time when the required gaps
# never increase along each row. Otherwise later boxes can join
# first, leaving gaps in the merged block.
Pileup :: {}.{
	Point : { x : F64, y : F64 }
	Size : { width : F64, height : F64 }

	project : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), Horizontal(List(Point)), General]
	project = |positions, sizes, gap, tolerance| {
		if positions.len() < 2 {
			return Projected(positions)
		}
		if positions.len() != sizes.len() {
			return General
		}
		center = positions.first() ?? crash "nonempty pileup"
		if !positions.all(|p| p.x.to_bits() == center.x.to_bits() and p.y.to_bits() == center.y.to_bits()) {
			return General
		}
		match Pileup.spread(center, sizes, gap, tolerance) {
			Projected(result) => Projected(result)
			Horizontal(partial) => Horizontal(partial)
			Clear => Projected(positions)
			Mixed => {
				if sizes.len() < 16 {
					return General
				}
				match Pileup.repeated(center, positions, sizes, gap, tolerance, True) {
					Projected(ps) => {
						match Pileup.repeated(center, ps, sizes, gap, tolerance, False) {
							Projected(result) => Projected(result)
							General => Horizontal(ps)
						}
					}
					General => General
				}
			}
			General => General
		}
	}

	spread : Point, List(Size), F64, F64 -> [Projected(List(Point)), Clear, Horizontal(List(Point)), Mixed, General]
	spread = |center, sizes, gap, tolerance| {
		if !F64.is_finite(center.x) or !F64.is_finite(center.y) {
			return General
		}
		var $min_x = F64.infinity
		var $min_y = F64.infinity
		var $max_x = 0.F64
		var $max_y = 0.F64
		for s in sizes {
			if !(s.width >= 0 and s.height >= 0) {
				return General
			}
			$min_x = $min_x.min(s.width)
			$min_y = $min_y.min(s.height)
			$max_x = $max_x.max(s.width)
			$max_y = $max_y.max(s.height)
		}
		dx = ($max_x + $max_x) / 2 + gap
		dy = ($max_y + $max_y) / 2 + gap
		if !F64.is_finite(dx) or !F64.is_finite(dy) {
			return General
		}
		if dx <= tolerance or dy <= tolerance {
			return Clear
		}
		# Every pair must overlap and prefer the same direction.
		# Bound each pair with the same operations as the full scan.
		min_x = ($min_x + $min_x) / 2 + gap
		min_y = ($min_y + $min_y) / 2 + gap
		# Width <= height for each individual box also proves
		# the weak inequality for every summed pair by monotonicity.
		# The reverse test must be strict even after rounding both
		# additions. Each rounding error after halving is at most
		# 2^-52 times the largest step, so allow 32 such errors.
		horizontal = dx <= min_y or sizes.all(|s| s.width <= s.height)
		guard = dx.max(dy) / 140737488355328
		vertical = dy < min_x or (!horizontal and sizes.all(|s| s.width > s.height + guard))
		if min_x <= tolerance or min_y <= tolerance {
			return General
		}
		if !horizontal and !vertical {
			return Mixed
		}
		bound = if horizontal {
			dx
		} else {
			dy
		}
		match Pileup.prefix(center, sizes, gap, tolerance, bound, horizontal) {
			Projected(ps) => Projected(ps)
			Horizontal(ps) => Horizontal(ps)
			General => Pileup.indexed(center, sizes, gap, bound, horizontal)
		}
	}

	extent : Size, Bool -> F64
	extent = |s, horizontal| if horizontal {
		s.width
	} else {
		s.height
	}

	prefix : Point, List(Size), F64, F64, F64, Bool -> [Projected(List(Point)), Horizontal(List(Point)), General]
	prefix = |center, sizes, gap, tolerance, bound, horizontal| {
		desired = if horizontal {
			center.x
		} else {
			center.y
		}
		# A failed comparison rules out all subsequent singletons
		# for this left index when lengths never increase.
		# Each merged member already satisfies every earlier
		# gap to it. Those same gaps can only shrink for later
		# members, and offsets never decrease, even after rounding.
		# The same induction applies to the final sweep.
		var $sum = desired
		var $offset = 0.F64
		var $weight = 1.F64
		var $length = Pileup.extent(sizes.first() ?? crash "nonempty pile", horizontal)
		for i in 1..<sizes.len() {
			next_length = Pileup.extent(sizes.get(i) ?? crash "pile member", horizontal)
			if next_length > $length {
				return Pileup.unordered(center, sizes, gap, bound, horizontal)
			}
			distance = ($length + next_length) / 2 + gap
			$length = next_length
			if desired - ($sum / $weight + $offset) >= distance {
				return General
			}
			$offset = $offset + distance
			$sum = $sum + desired - $offset
			$weight = $weight + 1
			if !F64.is_finite($sum) or !F64.is_finite($offset) {
				return General
			}
		}
		reference = $sum / $weight
		$offset = 0
		var $previous = 0 - F64.infinity
		var $result = List.with_capacity(sizes.len())
		for i in 0..<sizes.len() {
			next_length = Pileup.extent(sizes.get(i) ?? crash "pile member", horizontal)
			distance = if i > 0 {
				($length + next_length) / 2 + gap
			} else {
				0.F64
			}
			$length = next_length
			$offset = $offset + distance
			value = reference + $offset
			if !F64.is_finite(value) {
				return General
			}
			if horizontal {
				# The vertical pass must be empty after rounding.
				if value - $previous < distance - tolerance {
					return General
				}
				$result = $result.append({ ..center, x: value })
				$previous = value
			} else {
				y = value.max($previous + distance)
				if !F64.is_finite(y) {
					return General
				}
				$result = $result.append({ ..center, y })
				$previous = y
			}
		}
		Projected($result)
	}

	# Separated groups of boxes can join the main block out of
	# order. Each range stores the largest remaining singleton,
	# the smallest occupied center and the largest width along
	# the chosen axis. With exact steps, low and high track both
	# occupied edges relative to a shared bias. Otherwise high
	# tracks the largest occupied center and the bias is zero.
	Interval : { available : F64, width : F64, low : F64, high : F64, origin : F64 }
	empty_range : Interval
	empty_range = { available: -1, width: 0, low: F64.infinity, high: 0 - F64.infinity, origin: F64.infinity }

	combine : Interval, Interval -> Interval
	combine = |a, b| {
		available: a.available.max(b.available),
		width: a.width.max(b.width),
		low: a.low.min(b.low),
		high: a.high.max(b.high),
		origin: a.origin.min(b.origin),
	}

	occupy : List(Interval), U64, F64, Bool -> List(Interval)
	occupy = |tree, leaf, offset, exact_steps| {
		w = (tree.get(leaf) ?? crash "missing singleton").width
		var $nodes = tree.set(
			leaf,
			{
				available: -1,
				width: w,
				low: offset - w / 2,
				high: if exact_steps {
					offset + w / 2
				} else {
					offset
				},
				origin: offset,
			},
		) ?? []
		var $p = leaf // 2
		while $p > 0 {
			a = $nodes.get(2 * $p) ?? crash "missing range"
			b = $nodes.get(2 * $p + 1) ?? crash "missing range"
			next = Pileup.combine(a, b)
			if $nodes.get($p) == Ok(next) {
				break
			}
			$nodes = $nodes.set($p, next) ?? []
			$p = $p // 2
		}
		$nodes
	}

	# Maximum occupied end strictly before an index, or minimum
	# occupied start strictly after it. In each case collect just
	# the siblings on that side of the path to the root.
	edge : List(Interval), U64, Bool -> F64
	edge = |nodes, leaf, before| {
		var $at = leaf
		var $value = if before {
			0 - F64.infinity
		} else {
			F64.infinity
		}
		while $at > 1 {
			if before and $at % 2 == 1 {
				$value = $value.max((nodes.get($at - 1) ?? crash "missing lower sibling").high)
			} else if !before and $at % 2 == 0 {
				$value = $value.min((nodes.get($at + 1) ?? crash "missing upper sibling").low)
			}
			$at = $at // 2
		}
		$value
	}

	# Choose the first remaining target in source order. For
	# existing members the widest box and lowest center give
	# a conservative comparison until we reach a single box.
	# Keep the original operation order for rounding at ties.
	next_target : List(Interval), U64, U64, { width : F64, left : F64, desired : F64, gap : F64, fresh : Bool, base : F64, bias : F64 }, U64 -> { leaf : U64, budget : U64, skipped : F64 }
	next_target = |nodes, start, base, row, budget| {
		var $at = start
		var $skipped = 0 - F64.infinity
		var $budget = budget
		while $at > 0 {
			r = nodes.get($at) ?? crash "missing search range"
			if (r.available >= 0 and row.desired - row.left < (row.width + r.available) / 2 + row.gap)
				or (row.fresh and row.base + (row.bias + r.origin) - row.left < (row.width + r.width) / 2 + row.gap) {
				if $at >= base {
					return { leaf: $at, budget: $budget, skipped: $skipped }
				}
				if $budget == 0 {
					break
				}
				$budget = $budget - 1
				$at = 2 * $at
			} else {
				$skipped = $skipped.max(r.high)
				while $at % 2 == 1 {
					$at = $at // 2
				}
				if $at > 0 {
					$at = $at + 1
				}
			}
		}
		{ leaf: 0, budget: $budget, skipped: $skipped }
	}

	# Reassociating a rounded sum can change the winning rule.
	# Visit the ranges before the singleton from right to left.
	# A range's largest center paired with its widest box bounds
	# every rule in the range by monotonicity. At a leaf these
	# come from the same box, giving the solver's exact sum.
	rounded_delta : List(Interval), U64, U64, F64, F64, U64 -> { value : F64, budget : U64 }
	rounded_delta = |nodes, base, leaf, width, gap, budget| {
		var $value = 0 - F64.infinity
		var $budget = budget
		var $pivot = leaf
		while $pivot > 1 {
			if $pivot % 2 == 1 {
				root = $pivot - 1
				var $at = root
				while $at > 0 {
					item = nodes.get($at) ?? crash "missing occupied range"
					step = (item.width + width) / 2 + gap
					upper = item.high + step
					if $at < base and upper > $value {
						if $budget == 0 {
							return { value: $value, budget: 0 }
						}
						$budget = $budget - 1
						$at = 2 * $at + 1
					} else {
						# Unoccupied leaves have high = -infinity.
						$value = $value.max(upper)
						while $at != root and $at % 2 == 0 {
							$at = $at // 2
						}
						if $at == root {
							break
						}
						$at = $at - 1
					}
				}
			}
			$pivot = $pivot // 2
		}
		{ value: $value, budget: $budget }
	}

	# Merged offsets are sums of pair gaps. Exact multiples of
	# 2^-16 with the same path bound as Solver.project let us
	# combine the two half-widths after selecting each extreme.
	# Visit rules in solver order, skipping satisfied singletons.
	# Each completed row must leave just one merged block. If
	# another block survives or a bound fails, replay all rules.
	indexed : Point, List(Size), F64, F64, Bool -> [Projected(List(Point)), Horizontal(List(Point)), General]
	indexed = |center, sizes, gap, bound, horizontal| {
		n = sizes.len()
		exact = |value| value.to_i64_wrap().to_f64() == value
		if n < 16 or bound * 65536 > 562949953421312.F64 / n.to_f64() {
			return General
		}
		desired = if horizontal {
			center.x
		} else {
			center.y
		}
		var $width = 1.U64
		while $width < n {
			$width = $width * 2
		}
		base = $width
		var $exact_steps = exact(gap * 65536)
		var $tree = List.repeat(Pileup.empty_range, base * 2)
		for i in 0..<n {
			s = sizes.get(i) ?? crash "missing pile size"
			w = Pileup.extent(s, horizontal)
			$exact_steps = $exact_steps and exact(w * 32768)
			$tree = $tree.set(base + i, { ..Pileup.empty_range, available: w, width: w }) ?? []
		}
		for k in 1..<base {
			i = base - k
			a = $tree.get(2 * i) ?? crash "first child"
			b = $tree.get(2 * i + 1) ?? crash "second child"
			$tree = $tree.set(i, Pileup.combine(a, b)) ?? []
		}
		$tree = Pileup.occupy($tree, base, 0, $exact_steps)
		# Without exact steps each shift must add to every member
		# separately. Keep just those leaves for bounded replays.
		var $occupied = if $exact_steps {
			[]
		} else {
			List.with_capacity(n).append(base)
		}
		var $bias = 0.F64
		var $sum = desired
		var $weight = 1.F64
		# Leaf base + i represents input i. The first unoccupied
		# leaf is the first possible singleton for the next row.
		var $first = base + 1
		# Each singleton joins once. Occupying a leaf and
		# finding a prefix or suffix extreme cost O(log n).
		# Bound both extra descents for loose range bounds and
		# individual comparisons and shifts for rounded steps.
		var $budget = 64 * n
		for i in base..<(base + n) {
			if $first == base + n {
				break
			}
			entry = $tree.get(i) ?? crash "missing row"
			# A skipped box can start its own block. Until it
			# joins the main one it only grows to the right.
			var $group = []
			var $local = desired
			var $high = entry.width / 2
			if entry.available >= 0 {
				$group = $group.append({ index: i, offset: 0.F64 })
			}
			var $cursor = $first.max(i + 1)
			var $previous_end = 0 - F64.infinity
			while $cursor < base + n {
				fresh = !$group.is_empty()
				left = if fresh {
					$local / $group.len().to_f64()
				} else {
					$sum / $weight + ($bias + ($tree.get(i) ?? crash "row source").origin)
				}
				# No occupied target can join this block. Stop once
				# even the largest singleton gap would be satisfied.
				if !fresh and desired - left >= bound {
					break
				}
				row = { width: entry.width, left, desired, gap, fresh, base: $sum / $weight, bias: $bias }
				found = Pileup.next_target($tree, $cursor, base, row, $budget)
				$budget = found.budget
				if $budget == 0 {
					return General
				}
				j = found.leaf
				if j == 0 {
					break
				}
				target = $tree.get(j) ?? crash "row target"
				if target.available < 0 {
					# This group is the left block. Find the widest
					# rule from any member to a later main-block box.
					var $shift = 0 - F64.infinity
					if $exact_steps {
						for member in $group {
							w = ($tree.get(member.index) ?? crash "local box").width
							low = Pileup.edge($tree, member.index, False)
							$shift = $shift.max(member.offset + w / 2 + gap - ($bias + low))
						}
						$bias = $bias + $shift
					} else {
						for member in $group {
							if $occupied.len() >= $budget {
								return General
							}
							$budget = $budget - $occupied.len()
							w = ($tree.get(member.index) ?? crash "local box").width
							for k in $occupied {
								if k > member.index {
									box = $tree.get(k) ?? crash "merged box"
									step = (w + box.width) / 2 + gap
									$shift = $shift.max(member.offset + step - box.origin)
								}
							}
						}
						for k in $occupied {
							offset = ($tree.get(k) ?? crash "merged box").origin
							$tree = Pileup.occupy($tree, k, offset + $shift, False)
						}
					}
					$sum = $local + $sum - $shift * $weight
					$weight = $weight + $group.len().to_f64()
					for member in $group {
						$tree = Pileup.occupy($tree, member.index, member.offset - $bias, $exact_steps)
						if !$exact_steps {
							$occupied = $occupied.append(member.index)
						}
					}
					$group = []
				} else if fresh {
					delta = if $exact_steps {
						$high + target.width / 2 + gap
					} else {
						if $group.len() >= $budget {
							return General
						}
						$budget = $budget - $group.len()
						var $widest = 0 - F64.infinity
						for member in $group {
							w = ($tree.get(member.index) ?? crash "local box").width
							$widest = $widest.max(member.offset + ((w + target.width) / 2 + gap))
						}
						$widest
					}
					$group = $group.append({ index: j, offset: delta })
					$local = $local + desired - delta
					$high = delta + target.width / 2
				} else {
					delta = if $exact_steps {
						# After the first merge in this row, the target
						# search already visits every range between the
						# previous singleton and this one.
						end = if F64.is_finite($previous_end) {
							$previous_end.max(found.skipped)
						} else {
							Pileup.edge($tree, j, True)
						}
						next = end + target.width / 2 + gap
						$previous_end = next + target.width / 2
						next
					} else {
						comparison = Pileup.rounded_delta($tree, base, j, target.width, gap, $budget)
						$budget = comparison.budget
						if $budget == 0 {
							return General
						}
						$occupied = $occupied.append(j)
						comparison.value
					}
					$sum = $sum + desired - ($bias + delta)
					$weight = $weight + 1
					$tree = Pileup.occupy($tree, j, delta, $exact_steps)
				}
				if !F64.is_finite($sum) or !F64.is_finite($local) {
					return General
				}
				$cursor = j + 1
			}
			if !$group.is_empty() {
				return General
			}
			while $first < base + n and ($tree.get($first) ?? crash "next free box").available < 0 {
				$first = $first + 1
			}
		}
		if $first < base + n {
			return General
		}
		var $result = List.with_capacity(n)
		var $prior = 0 - F64.infinity
		var $prev = 0.F64
		for i in base..<(base + n) {
			member = $tree.get(i) ?? crash "missing result"
			value = $sum / $weight + ($bias + member.origin)
			if !F64.is_finite(value) {
				return General
			}
			if horizontal {
				$result = $result.append({ ..center, x: value })
			} else {
				y = value.max($prior + (($prev + member.width) / 2 + gap))
				# The immediate predecessor dominates every older
				# lower bound when the gain of going through it is
				# greater than rounding in both the pair gaps
				# and the addition to the previous position.
				if !F64.is_finite(y) or y.abs().max(bound) / 140737488355328 > member.width + gap {
					return General
				}
				$result = $result.append({ ..center, y })
				$prior = y
				$prev = member.width
			}
		}
		if horizontal {
			Horizontal($result)
		} else {
			Projected($result)
		}
	}

	# A larger box can join before one nearer the start. Track
	# unmerged singletons and each merged member's offset instead
	# of storing a separation rule for every pair. As long as every
	# row starts in the same block, no other block can form.
	unordered : Point, List(Size), F64, F64, Bool -> [Projected(List(Point)), Horizontal(List(Point)), General]
	unordered = |center, sizes, gap, bound, horizontal| {
		n = sizes.len()
		length = |i| {
			s = sizes.get(i) ?? crash "pile size"
			if horizontal {
				s.width
			} else {
				s.height
			}
		}
		desired = if horizontal {
			center.x
		} else {
			center.y
		}
		step = |i, j| (length(i) + length(j)) / 2 + gap
		# Store maximum remaining lengths by suffix. Within a row
		# a failed comparison with this bound skips all later boxes.
		var $tail = List.repeat(0.F64, n)
		var $max = 0.F64
		var $ascending = True
		for k in 0..<n {
			i = n - 1 - k
			$max = $max.max(length(i))
			$tail = $tail.set(i, $max) ?? []
			if i > 0 and length(i - 1) > length(i) {
				$ascending = False
			}
		}

		# Negative offsets mark unmerged boxes. The first member
		# always has zero offset. All required gaps are positive.
		var $offsets = List.repeat(-1.F64, n).set(0, 0.F64) ?? []
		var $start = 1.U64
		var $sum = desired
		var $weight = 1.F64
		# Cap repeated visits when many early merges leave holes
		# in the input order. Binary search skips a run of misses
		# when the lengths increase.
		var $budget = 32 * n
		var $largest = 0.F64
		var $active = List.repeat(0.U64, n)
		var $count = 1.U64
		for i in 0..<n {
			if $start == n {
				break
			}
			if i >= $start {
				return General
			}
			offset = $offsets.get(i) ?? crash "merged box"
			var $j = $start
			while $j < n {
				if $budget == 0 {
					return General
				}
				$budget = $budget - 1
				space = desired - ($sum / $weight + offset)
				if space >= (length(i) + ($tail.get($j) ?? crash "missing suffix")) / 2 + gap {
					break
				}
				if $ascending and space >= step(i, $j) {
					# The last length attains the suffix bound, so a
					# failing gap exists before n.
					var $low = $j + 1
					var $high = n
					while $low < $high {
						mid = ($low + $high) // 2
						if space >= step(i, mid) {
							$low = mid + 1
						} else {
							$high = mid
						}
					}
					$j = $low
				}
				if ($offsets.get($j) ?? crash "missing candidate") < 0 and space < step(i, $j) {
					# Every singleton follows the merged prefix. Its
					# largest offset is a lower bound on all future
					# shifts. Discard members that cannot win even
					# with the largest possible pair gap.
					if $count > $budget {
						return General
					}
					$budget = $budget - $count
					var $delta = $largest.max(offset + step(i, $j))
					var $kept = 0.U64
					for index in 0..<$count {
						k = $active.get(index) ?? crash "active member"
						prior = $offsets.get(k) ?? crash "merged offset"
						if prior + bound > $largest {
							if k < $j {
								$delta = $delta.max(prior + step(k, $j))
							}
							if $kept != index {
								$active = $active.set($kept, k) ?? []
							}
							$kept = $kept + 1
						}
					}
					$active = $active.set($kept, $j) ?? []
					$count = $kept + 1
					$offsets = $offsets.set($j, $delta) ?? []
					$sum = $sum + desired - $delta
					if !F64.is_finite($sum) {
						return General
					}
					$weight = $weight + 1
					while $start < n and ($offsets.get($start) ?? -1) >= 0 {
						$largest = $largest.max($offsets.get($start) ?? 0)
						$start = $start + 1
					}
				}
				$j = $j + 1
			}
		}
		if $start < n {
			return General
		}
		base = $sum / $weight
		if horizontal {
			# A later box can have joined out of order, leaving
			# vertical work even after every x merge.
			if !F64.is_finite(base + $largest) {
				return General
			}
			return Horizontal($offsets.map(|offset| { ..center, x: base + offset }))
		}
		var $previous = 0 - F64.infinity
		var $earlier = $previous
		var $result = List.with_capacity(n)
		for i in 0..<n {
			value = base + ($offsets.get(i) ?? 0)
			y = if i > 0 {
				value.max($previous + step(i - 1, i))
			} else {
				value
			}
			if !F64.is_finite(y) or y < $earlier + bound {
				return General
			}
			$result = $result.append({ ..center, y })
			$earlier = $previous
			$previous = y
		}
		Projected($result)
	}

	# At a common center, equal boxes have the same rule and gap
	# to any given box. Keep a queue in source order for each size.
	# After x moves we also group by x for the vertical rules.
	# Charge actual queue probes, row scans and matrix entries
	# to a linear work budget. Each queue ends at n,
	# which also marks boxes with no possible vertical rule.
	Queues : { ids : List(U64), heads : List(U64), next : List(U64), matrix : List(F64), exact : Bool, probes : U64 }
	build_queues : Point, List(Point), List(Size), F64, F64, Bool -> [Ready(Queues), General]
	build_queues = |center, points, sizes, gap, tolerance, horizontal| {
		n = points.len()
		# When moved boxes are already separated in input order,
		# only those near the original center can have vertical rules.
		var $moving = 0.F64
		var $stationary = 0.F64
		if !horizontal {
			for i in 0..<n {
				w = (sizes.get(i) ?? crash "pile size").width
				if (points.get(i) ?? crash "pile point").x == center.x {
					$stationary = $stationary.max(w)
				} else {
					$moving = $moving.max(w)
				}
			}
		}
		var $kinds = []
		# A full row may scan the queues several times. Charge
		# actual probes so a rare size need not rule out the pile.
		var $probes = 128 * n
		var $heads = []
		var $next = List.repeat(n, n)
		var $ids = List.repeat(n, n)
		var $prior = F64.infinity
		for k in 0..<n {
			i = n - 1 - k
			p = points.get(i) ?? crash "pile point"
			s = sizes.get(i) ?? crash "pile size"
			if !horizontal and p.x != center.x {
				if $prior - p.x < ($moving + $moving) / 2 + gap - tolerance {
					return General
				}
				$prior = p.x
			}
			if horizontal or p.x == center.x or (p.x - center.x).abs() < (s.width + $stationary) / 2 + gap - tolerance {
				key = { x: p.x, width: s.width, height: s.height }
				var $kind = 0.U64
				while $kind < $kinds.len() and $kinds.get($kind) != Ok(key) {
					$kind = $kind + 1
				}
				if $kind >= $probes {
					return General
				}
				$probes = $probes - ($kind + 1)
				if $kind == $kinds.len() {
					# The square table may use at most 32 bytes per box.
					if ($kind + 1) * ($kind + 1) > 4 * n {
						return General
					}
					$kinds = $kinds.append(key)
					$heads = $heads.append(i)
				} else {
					$next = $next.set(i, $heads.get($kind) ?? crash "kind head") ?? []
					$heads = $heads.set($kind, i) ?? []
				}
				$ids = $ids.set(i, $kind) ?? []
			}
		}
		count = $kinds.len()
		if count * count > $probes {
			return General
		}
		$probes = $probes - count * count
		kinds = $kinds
		none = 0 - F64.infinity
		# Every pair in a mixed pile needs more than the tolerance
		# along both axes before projection. Negative infinity means
		# there is no constraint between these two kinds on this axis.
		var $matrix = List.with_capacity(count * count)
		var $exact = True
		for a in kinds {
			for b in kinds {
				dx = (a.width + b.width) / 2 + gap
				dy = (a.height + b.height) / 2 + gap
				step = if horizontal {
					if dx <= dy {
						dx
					} else {
						none
					}
				} else if (a.x - b.x).abs() < dx - tolerance {
					dy
				} else {
					none
				}
				if step != none {
					# Use the same 2^-16 grid and conservative 2^49
					# path bound as Solver.project for exact rebasing.
					scaled = step * 65536
					$exact = $exact and scaled <= 562949953421312.F64 / n.to_f64() and scaled.to_i64_wrap().to_f64() == scaled
				}
				$matrix = $matrix.append(step)
			}
		}
		Ready({ ids: $ids, heads: $heads, next: $next, matrix: $matrix, exact: $exact, probes: $probes })
	}

	# The block can absorb a singleton on its left. Check the
	# remaining row in order up to the last merged member. Going
	# past an unmerged neighbor first would form a second block.
	# The largest shift uses all rules into the block, even ones
	# the solver has yet to visit.
	left_shift : Queues, List(F64), U64, U64, F64, F64, F64 -> [Shift(F64), General]
	left_shift = |queues, offsets, i, stop, base, bias, desired| {
		n = offsets.len()
		count = queues.heads.len()
		a = queues.ids.get(i) ?? crash "left kind"
		var $shift = 0 - F64.infinity
		var $joined = False
		for j in (i + 1)..<stop {
			b = queues.ids.get(j) ?? crash "right kind"
			if b != n {
				step = queues.matrix.get(a * count + b) ?? crash "kind pair"
				if step != 0 - F64.infinity {
					offset = offsets.get(j) ?? crash "pile offset"
					if offset == 0 - F64.infinity {
						if !$joined {
							return General
						}
					} else {
						if base + (bias + offset) - desired < step {
							$joined = True
						}
						$shift = $shift.max(step - (bias + offset))
					}
				}
			}
		}
		if $joined and F64.is_finite($shift) {
			Shift($shift)
		} else {
			General
		}
	}

	# Every non-isolated member must join one block during the
	# first sweep. Heads follow the current source index. Each
	# row tracks the first unmerged target of one kind instead.
	Block : { offsets : List(F64), base : F64, bias : F64 }
	merge : Queues, F64 -> [Merged(Block), Clear, General]
	merge = |queues, desired| {
		{ ids, next, matrix, .. } = queues
		n = ids.len()
		count = queues.heads.len()
		var $heads = queues.heads
		none = 0 - F64.infinity
		step = |a, b| matrix.get(a * count + b) ?? crash "kind pair"
		kind = |i| ids.get(i) ?? crash "pile kind"
		firsts = $heads
		var $rows = $heads.map(|head| { head, scanned: 0.U64, widest: none })
		var $offsets = List.repeat(none, n)
		var $weight = 0.F64
		var $sum = 0.F64
		var $bias = 0.F64
		var $stop = 0.U64
		var $budget = 16 * n
		var $probes = queues.probes
		for i in 0..<n {
			a = kind(i)
			if a != n {
				$heads = $heads.set(a, next.get(i) ?? n) ?? []
				if $offsets.get(i) == Ok(none) {
					# One scan finds the first neighbor. The next checks
					# isolation or updates the newly merged member.
					if 2 * count > $probes {
						return General
					}
					$probes = $probes - 2 * count
					# A new row may start at an isolated box. Otherwise
					# it must join the current block before growing it.
					var $first = n
					for b in 0..<count {
						if step(a, b) != none {
							$first = $first.min($heads.get(b) ?? n)
						}
					}
					if $first == n {
						for b in 0..<count {
							if step(a, b) != none and (firsts.get(b) ?? n) < i {
								return General
							}
						}
					} else {
						if $weight == 0 {
							$sum = desired
							$weight = 1
						} else {
							if $stop <= i or $stop - i > $budget {
								return General
							}
							$budget = $budget - ($stop - i)
							shift = match Pileup.left_shift(queues, $offsets, i, $stop, $sum / $weight, $bias, desired) {
								Shift(d) => d
								General => return General
							}
							$sum = desired + $sum - shift * $weight
							if queues.exact {
								$bias = $bias + shift
							} else {
								# With rounded gaps, reproduce every addition in
								# solver order. Clear the cached maxima and
								# charge for recomputing them on the next merge.
								if $stop > $budget // (count + 1) {
									return General
								}
								$budget = $budget - $stop * (count + 1)
								for j in 0..<$stop {
									$offsets = $offsets.set(j, ($offsets.get(j) ?? none) + shift) ?? []
								}
								for b in 0..<count {
									row = $rows.get(b) ?? crash "target row"
									$rows = $rows.set(b, { ..row, scanned: 0, widest: none }) ?? []
								}
							}
							$weight = $weight + 1
						}
						$offsets = $offsets.set(i, 0 - $bias) ?? []
						$rows = $rows.set(a, { ..($rows.get(a) ?? crash "row"), head: next.get(i) ?? n }) ?? []
						for b in 0..<count {
							row = $rows.get(b) ?? crash "row"
							if i < row.scanned and step(a, b) != none {
								$rows = $rows.set(b, { ..row, widest: row.widest.max(step(a, b) - $bias) }) ?? []
							}
						}
					}
				}
				if $offsets.get(i) != Ok(none) {
					# A failed comparison rules out the whole kind
					# until the next merge. If a skipped target would
					# now win, defer to the full solver.
					# Reserve one row per merged member for the final
					# corrections if this is the vertical pass.
					if count > $probes {
						return General
					}
					$probes = $probes - count
					var $cursor = i
					# Each merge advances the cursor to a later target.
					for _ in i..<n {
						if count > $probes {
							return General
						}
						$probes = $probes - count
						position = $sum / $weight + ($bias + ($offsets.get(i) ?? none))
						var $target = n
						for b in 0..<count {
							front = ($rows.get(b) ?? crash "row").head
							if front < n and desired - position < step(a, b) {
								if front <= $cursor {
									return General
								}
								$target = $target.min(front)
							}
						}
						if $target == n {
							break
						}
						j = $target
						b = kind(j)
						row = $rows.get(b) ?? crash "target"
						# Each kind advances its own maximum through the
						# merged offsets preceding its target. A box can
						# join behind another kind's scan, so also update
						# any maxima already past this index.
						# The target's queue only advances. Charge the
						# newly covered prefix and the row update.
						work = (j - row.scanned) + count
						if work > $probes {
							return General
						}
						$probes = $probes - work
						var $widest = row.widest
						for k in row.scanned..<j {
							if kind(k) != n and step(kind(k), b) != none {
								$widest = $widest.max(($offsets.get(k) ?? none) + step(kind(k), b))
							}
						}
						if !F64.is_finite($widest) {
							return General
						}
						$rows = $rows.set(b, { head: next.get(j) ?? n, scanned: j, widest: $widest }) ?? []
						$offsets = $offsets.set(j, $widest) ?? []
						$sum = $sum + desired - ($bias + $widest)
						$weight = $weight + 1
						for c in 0..<count {
							r = $rows.get(c) ?? crash "row"
							if j < r.scanned and step(b, c) != none {
								$rows = $rows.set(c, { ..r, widest: r.widest.max($widest + step(b, c)) }) ?? []
							}
						}
						$stop = $stop.max(j + 1)
						$cursor = j
					}
				}
			}
		}
		if $weight == 0 {
			Clear
		} else {
			Merged({ offsets: $offsets, base: $sum / $weight, bias: $bias })
		}
	}

	repeated : Point, List(Point), List(Size), F64, F64, Bool -> [Projected(List(Point)), General]
	repeated = |center, points, sizes, gap, tolerance, horizontal| {
		queues = match Pileup.build_queues(center, points, sizes, gap, tolerance, horizontal) {
			Ready(q) => q
			General => return General
		}
		desired = if horizontal {
			center.x
		} else {
			center.y
		}
		block = match Pileup.merge(queues, desired) {
			Merged(b) => b
			Clear => return Projected(points)
			General => return General
		}
		n = points.len()
		count = queues.heads.len()
		none = 0 - F64.infinity
		var $result = List.with_capacity(n)
		# The final y sweep propagates identical lower bounds
		# to all later members of a kind. Keep just the greatest.
		var $corrections = List.repeat(none, count)
		for i in 0..<n {
			p = points.get(i) ?? crash "pile point"
			offset = block.offsets.get(i) ?? none
			if offset == none {
				$result = $result.append(p)
			} else {
				value = block.base + (block.bias + offset)
				if !F64.is_finite(value) {
					return General
				}
				if horizontal {
					$result = $result.append({ ..p, x: value })
				} else {
					a = queues.ids.get(i) ?? crash "source kind"
					y = value.max($corrections.get(a) ?? none)
					if !F64.is_finite(y) {
						return General
					}
					for b in 0..<count {
						$corrections = $corrections.set(b, ($corrections.get(b) ?? none).max(y + (queues.matrix.get(a * count + b) ?? crash "kind pair"))) ?? []
					}
					$result = $result.append({ ..p, y })
				}
			}
		}
		Projected($result)
	}

	# Horizontal merges can leave many equal-height boxes at
	# each of several distinct x positions. A vertical rule joins
	# only boxes in the same column if even the widest previous
	# box would fit at the closest earlier x. Stable sorting keeps
	# each column in source order, as in the full vertical sweep.
	columns : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), General]
	columns = |points, sizes, gap, tolerance| {
		height = (sizes.first() ?? crash "nonempty pile").height
		if points.len() < 16 or !sizes.all(|s| s.height == height) {
			return General
		}
		distance = (height + height) / 2 + gap
		order = RouteSort.by_value(points.map(|p| p.x))
		at = |rank| order.get(rank) ?? crash "column rank"
		point = |rank| points.get(at(rank)) ?? crash "column point"
		var $result = List.repeat({ x: 0.F64, y: 0.F64 }, points.len())
		var $previous = 0 - F64.infinity
		var $widest = 0.F64
		var $start = 0.U64
		while $start < points.len() {
			center = point($start)
			var $end = $start
			var $width = 0.F64
			while $end < points.len() and point($end).x.to_bits() == center.x.to_bits() {
				$width = $width.max((sizes.get(at($end)) ?? crash "column size").width)
				$end = $end + 1
			}
			if center.x - $previous < ($widest + $width) / 2 + gap - tolerance {
				return General
			}
			if $end == $start + 1 {
				$result = $result.set(at($start), center) ?? []
			} else {
				members = order.sublist({ start: $start, len: $end - $start }).map(|i| sizes.get(i) ?? crash "column member")
				match Pileup.prefix(center, members, gap, tolerance, distance, False) {
					Projected(column) => {
						for i in 0..<column.len() {
							$result = $result.set(at($start + i), column.get(i) ?? crash "column member") ?? []
						}
					}
					General | Horizontal(_) => return General
				}
			}
			$widest = $widest.max($width)
			$previous = center.x
			$start = $end
		}
		Projected($result)
	}

	# Only try independent piles after both one-dimensional scans
	# become crowded. Stable x order keeps each pile in source order.
	# Distinct piles must have no horizontal rules initially and no
	# vertical rules after any horizontal movement.
	groups : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), General]
	groups = |points, sizes, gap, tolerance| {
		if points.len() != sizes.len() {
			return General
		}
		width = sizes.fold(0.F64, |max_width, size| max_width.max(size.width))
		bound = (width + width) / 2 + gap
		if !F64.is_finite(bound) {
			return General
		}
		order = RouteSort.by_value(points.map(|p| p.x))
		at = |rank| order.get(rank) ?? crash "pile rank"
		point = |rank| points.get(at(rank)) ?? crash "pile center"
		var $result = List.repeat({ x: 0.F64, y: 0.F64 }, points.len())
		var $prior = 0 - F64.infinity
		var $start = 0.U64
		while $start < points.len() {
			center = point($start)
			var $end = $start + 1
			while $end < points.len() {
				next = point($end)
				if next.x - center.x >= bound {
					break
				}
				if next.x.to_bits() != center.x.to_bits() or next.y.to_bits() != center.y.to_bits() {
					return General
				}
				$end = $end + 1
			}
			if $end == $start + 1 {
				if center.x - $prior < bound {
					return General
				}
				$result = $result.set(at($start), center) ?? []
				$prior = center.x
			} else {
				members = order.sublist({ start: $start, len: $end - $start }).map(|i| sizes.get(i) ?? crash "pile size")
				match Pileup.spread(center, members, gap, tolerance) {
					# A tiny vertical gap can still be enforced if
					# another pile triggers the vertical pass.
					Mixed | Clear | General | Horizontal(_) => return General
					Projected(group) => {
						if (group.first() ?? crash "first pile member").x - $prior < bound {
							return General
						}
						for i in 0..<group.len() {
							$result = $result.set(at($start + i), group.get(i) ?? crash "pile member") ?? []
						}
						$prior = (group.last() ?? crash "last pile member").x
					}
				}
			}
			$start = $end
		}
		Projected($result)
	}
}

# Prove separation conservatively using the largest box on each axis.
# If the proof fails, the ordinary passes use the exact pairwise sizes.
Separated :: {}.{
	partition : List({ x : F64, y : F64 }), F64 -> { ids : List(U64), count : U64 }
	partition = |points, dx| {
		# Partition by x without rounding coordinates to cell numbers.
		# Each strip spans less than dx. Non-neighboring strips have
		# a whole strip between their starts and are at least dx apart.
		var $strip = List.repeat(0.U64, points.len())
		var $last = 0.U64
		var $start = 0.F64
		# Rows in a grid often repeat the first row's x coordinates.
		# Reuse the corresponding strip IDs up to a partial final row.
		n = points.len()
		var $period = n
		var $previous = 0 - F64.infinity
		var $regular = True
		for i in 0..<n {
			p = points.get(i) ?? crash "grid point"
			if $period == n and p.x < $previous {
				$period = i
			}
			if i >= $period {
				if p.x != (points.get(i - $period) ?? crash "previous row").x {
					$regular = False
					break
				}
				$strip = $strip.set(i, $strip.get(i - $period) ?? 0) ?? []
			} else {
				if $last == 0 or p.x - $start >= dx {
					$start = p.x
					$last = $last + 1
				}
				$strip = $strip.set(i, $last) ?? []
			}
			$previous = p.x
		}
		if $regular {
			return { ids: $strip, count: $last }
		}
		$last = 0
		for i in RouteSort.by_value(points.map(|p| p.x)) {
			p = points.get(i) ?? crash "x order"
			if $last == 0 or p.x - $start >= dx {
				$start = p.x
				$last = $last + 1
			}
			$strip = $strip.set(i, $last) ?? []
		}
		{ ids: $strip, count: $last }
	}

	check : List({ x : F64, y : F64 }), List({ width : F64, height : F64 }), F64 -> Bool
	check = |points, sizes, gap| {
		n = points.len()
		var $width = 0.F64
		var $height = 0.F64
		for i in 0..<n.min(sizes.len()) {
			s = sizes.get(i) ?? crash "aligned size"
			if !F64.is_finite(s.width) or !F64.is_finite(s.height) {
				return False
			}
			$width = $width.max(s.width)
			$height = $height.max(s.height)
		}
		dx = ($width + $width) / 2 + gap
		dy = ($height + $height) / 2 + gap
		if !F64.is_finite(dx) or !F64.is_finite(dy) {
			return False
		}

		# An ordered grid only needs adjacent checks, including a
		# single row or column. Accept either traversal direction.
		var $ascending = True
		var $descending = True
		for i in 0..<n {
			p = points.get(i) ?? crash "point"
			if !F64.is_finite(p.x) or !F64.is_finite(p.y) {
				return False
			}
			if i > 0 {
				q = points.get(i - 1) ?? crash "previous point"
				if p.y == q.y {
					$ascending = $ascending and p.x - q.x >= dx
					$descending = $descending and q.x - p.x >= dx
				} else {
					$ascending = $ascending and p.y - q.y >= dy
					$descending = $descending and q.y - p.y >= dy
				}
				if !$ascending and !$descending and dx != 0 and dy != 0 {
					break
				}
			}
		}
		if $ascending or $descending or dx == 0 or dy == 0 {
			return True
		}

		# A row can vary in y. If every successive x clears the
		# preceding box in one direction, no y sort is necessary.
		# A close adjacent pair rules out the proof immediately.
		var $right = True
		var $left = True
		for i in 1..<n {
			p = points.get(i) ?? crash "point"
			q = points.get(i - 1) ?? crash "previous point"
			if !F64.is_finite(p.x) or !F64.is_finite(p.y) or ((p.x - q.x).abs() < dx and (p.y - q.y).abs() < dy) {
				return False
			}
			$right = $right and p.x - q.x >= dx
			$left = $left and q.x - p.x >= dx
		}
		if $right or $left {
			return True
		}

		strips = Separated.partition(points, dx)
		# Sweep in ascending y. Before the first possible collision,
		# each strip has at most one point in the previous dy units.
		# Empty sentinels on both ends keep all three reads in bounds.
		var $latest = List.repeat(n, strips.count + 2)
		for i in RouteSort.by_value(points.map(|p| p.y)) {
			p = points.get(i) ?? crash "y order"
			band = strips.ids.get(i) ?? crash "strip index"
			for j in (band - 1)..<(band + 2) {
				match points.get($latest.get(j) ?? n) {
					Ok(q) if p.y - q.y < dy and (p.x - q.x).abs() < dx => return False
					_ => {}
				}
			}
			$latest = $latest.set(band, i) ?? []
		}
		True
	}
}

# Both passes use the exact pairwise gaps. To find candidates, scan
# outward from each center to the distance it needs from a box of
# its own size. The larger box on that axis covers the pair's full
# required distance. Comparing differences avoids rounding a box edge
# towards its center at large coordinates.
Nearby :: {}.{
	Point : { x : F64, y : F64 }
	Size : { width : F64, height : F64 }
	Rule : { left : U64, right : U64, gap : F64 }

	Pass : { rules : List(Rule), violated : Bool, column : List(U64) }

	# Either axis can exclude pairs on the first pass. A distant
	# outlier can make the longer axis the more crowded one. Try
	# the other axis when the first window scan becomes expensive.
	# On the second pass even distant rows can need a vertical rule.
	rules : List(Point), List(Size), F64, F64, [First, Alternate, Second] -> [Found(Pass), Projected(List(Point))]
	rules = |points, sizes, gap, tolerance, mode| {
		horizontal = mode != Second
		var $visits = 0.U64
		var $min_x = F64.highest
		var $min_y = F64.highest
		var $max_x = 0 - F64.highest
		var $max_y = 0 - F64.highest
		var $finite = True
		var $descending = True
		for p in points {
			$descending = $descending and p.x <= $min_x
			$finite = $finite and F64.is_finite(p.x) and F64.is_finite(p.y)
			$min_x = $min_x.min(p.x)
			$max_x = $max_x.max(p.x)
			$min_y = $min_y.min(p.y)
			$max_y = $max_y.max(p.y)
		}
		by_y = horizontal and (($max_y - $min_y > $max_x - $min_x) != (mode == Alternate))
		axis = |p| if by_y {
			p.y
		} else {
			p.x
		}
		extent = |s| if by_y {
			s.height
		} else {
			s.width
		}
		# Non-finite coordinates cannot define an order. Compare every
		# pair in source order in that case.
		sweep = $finite and sizes.all(|s| F64.is_finite(s.width) and F64.is_finite(s.height))
		var $limited = sweep
		order = if sweep and !by_y and $descending and $min_x < $max_x {
			# On x, source indices decide ties when building rules.
			# The column fast path still needs stable y order.
			List.repeat(0, points.len()).map_with_index(|_, i| points.len() - 1 - i)
		} else if sweep {
			RouteSort.by_value(points.map(axis))
		} else {
			List.repeat(0, points.len()).map_with_index(|_, i| i)
		}
		var $rules = []
		var $violated = False
		for rank in 0..<order.len() {
			i = order.get(rank) ?? crash "center rank"
			a = points.get(i) ?? crash "center index"
			s = sizes.get(i) ?? { width: 0, height: 0 }
			size = extent(s)
			reach = (size + size) / 2 + gap
			center = axis(a)
			var $first = rank
			var $end = order.len()
			if sweep {
				while $first > 0 {
					p = points.get(order.get($first - 1) ?? order.len()) ?? crash "preceding center"
					if center - axis(p) >= reach {
						break
					}
					$first = $first - 1
				}
				$end = rank + 1
				while $end < order.len() {
					p = points.get(order.get($end) ?? order.len()) ?? crash "following center"
					if axis(p) - center >= reach {
						break
					}
					$end = $end + 1
				}
			}
			if $limited {
				$visits = $visits + ($end - $first)
			}
			if $limited and $visits > 4 * points.len() {
				if mode == First {
					return Nearby.rules(points, sizes, gap, tolerance, Alternate)
				}
				# Neither a sparse first pass nor a short list of
				# vertical rules is guaranteed. Try the two-dimensional
				# sweep once before continuing this full scan.
				match Sparse.project(points, sizes, gap, tolerance, horizontal) {
					Projected(result) => return Projected(result)
					General => {
						if horizontal {
							match Pileup.groups(points, sizes, gap, tolerance) {
								Projected(result) => return Projected(result)
								General => {}
							}
						}
						$limited = False
					}
				}
			}
			for k in $first..<$end {
				j = order.get(k) ?? crash "candidate rank"
				t = sizes.get(j) ?? { width: 0, height: 0 }
				other = extent(t)
				# The larger box owns the comparison. Equal sizes use
				# source order. Solver.project sorts the resulting rules.
				if i != j and (!sweep or size > other or (size == other and i < j)) {
					b = points.get(j) ?? crash "candidate index"
					dx = (s.width + t.width) / 2 + gap
					dy = (s.height + t.height) / 2 + gap
					x = (b.x - a.x).abs()
					y = (b.y - a.y).abs()
					if horizontal {
						if dx - x > tolerance and dy - y > tolerance and dx - x <= dy - y {
							if a.x < b.x or (a.x == b.x and i < j) {
								$rules = $rules.append({ left: i, right: j, gap: dx })
							} else {
								$rules = $rules.append({ left: j, right: i, gap: dx })
							}
						}
					} else if x < dx - tolerance {
						if a.y < b.y or (a.y == b.y and i < j) {
							$rules = $rules.append({ left: i, right: j, gap: dy })
						} else {
							$rules = $rules.append({ left: j, right: i, gap: dy })
						}
					}
					# Projection compares gaps exactly. Invoke it on y only
					# when a pair violates its gap beyond the tolerance.
					if x < dx - tolerance and y < dy - tolerance {
						$violated = True
					}
				}
			}
		}
		Found({
			rules: $rules,
			violated: $violated,
			column: if sweep and by_y {
				order
			} else {
				[]
			},
		})
	}

	# For a narrow column in source order, certify that each block
	# absorbs its immediate successor until the block is final. This
	# follows Solver.project's order and arithmetic without constructing
	# every pair. Any uncertain comparison takes the general path.
	ordered : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), General]
	ordered = |points, sizes, gap, tolerance| {
		n = points.len()
		if sizes.len() != n {
			return General
		}
		var $max_height = 0.F64
		var $prior_y = 0 - F64.infinity
		for i in 0..<n {
			p = points.get(i) ?? crash "column center"
			s = sizes.get(i) ?? crash "column size"
			if p.y < $prior_y or s.height <= 0 or !F64.is_finite(p.x) {
				return General
			}
			$prior_y = p.y
			$max_height = $max_height.max(s.height)
		}
		bound = ($max_height + $max_height) / 2 + gap
		if !F64.is_finite(bound) {
			return General
		}
		at = |i| points.get(i) ?? crash "column point"
		size = |i| sizes.get(i) ?? crash "column size"
		height = |i| size(i).height
		linked = |i, j| (at(i).x - at(j).x).abs() < (size(i).width + size(j).width) / 2 + gap - tolerance
		step = |i, j| (height(i) + height(j)) / 2 + gap
		var $result = List.with_capacity(n)
		var $offsets = List.repeat(0.F64, n)
		var $start = 0.U64
		var $peak = 0 - F64.infinity
		var $budget = 16 * n
		while $start < n {
			var $end = $start + 1
			var $sum = at($start).y
			var $left = $start
			while $left < $end {
				var $looking = True
				while $looking and $end < n {
					weight = ($end - $start).to_f64()
					value = if $end == $start + 1 {
						$sum
					} else {
						$sum / weight + ($offsets.get($left) ?? 0)
					}
					next = at($end).y
					if next - value < step($left, $end) and linked($left, $end) {
						last = $end - 1
						# The triggering pair and the pair determining
						# the offset must both have vertical rules.
						if !linked(last, $end) {
							return General
						}
						delta = ($offsets.get(last) ?? 0) + step(last, $end)
						# The last member must impose the largest shift.
						if last > $start and ($offsets.get(last - 1) ?? 0) + bound > delta {
							return General
						}
						$offsets = $offsets.set($end, delta) ?? []
						$sum = $sum + next - delta
						base = $sum / (weight + 1)
						if !F64.is_finite(base) or !F64.is_finite(base + delta) {
							return General
						}
						$end = $end + 1
					} else {
						# The next singleton can be in another column.
						# Check every farther singleton still in reach.
						var $j = $end + 1
						while $j < n and at($j).y - value < bound {
							if $budget == 0 or (linked($left, $j) and at($j).y - value < step($left, $j)) {
								return General
							}
							$budget = $budget - 1
							$j = $j + 1
						}
						$looking = False
					}
				}
				$left = $left + 1
			}
			base = $sum / ($end - $start).to_f64()
			var $older = 0 - F64.infinity
			var $last = 0 - F64.infinity
			for i in $start..<$end {
				point = at(i)
				var $y = point.y
				if $end > $start + 1 {
					$y = base + ($offsets.get(i) ?? 0)
				}
				# In the first sweep every rule from an earlier block
				# was checked against this box as a singleton. Those
				# rules are next visited with both blocks complete.
				# Compare the new position with corrected predecessors,
				# which also bound their uncorrected positions.
				var $j = $start
				while $j > 0 {
					$j = $j - 1
					previous = $offsets.get($j) ?? crash "prior maximum"
					if $y - previous >= bound and $y > previous + bound {
						break
					}
					if $budget == 0 {
						return General
					}
					$budget = $budget - 1
					if linked($j, i) {
						p = $result.get($j) ?? crash "earlier column point"
						distance = step($j, i)
						if $y - p.y < distance or $y <= p.y + distance {
							return General
						}
					}
				}
				if i > $start {
					required = $last + step(i - 1, i)
					if $older + bound > required {
						return General
					}
					$y = $y.max(required)
				}
				# Reuse finished offsets for prefix maxima.
				$peak = $peak.max($y)
				$offsets = $offsets.set(i, $peak) ?? []
				$older = $last
				$last = $y
				$result = $result.append({ ..point, y: $y })
			}
			$start = $end
		}
		Projected($result)
	}

	# A merge joins two blocks along a rule whose endpoints now
	# differ by its gap. The chosen rules form a tree. From any
	# member of a k-site tree, the sorted distances in edges are
	# at most 0, 1, ..., k - 1. Thus its offset differs from the
	# mean offset by at most (k - 1) / 2 times the largest gap.
	# Add that radius to the range of desired positions to bound
	# every intermediate projection, including smaller subtrees.
	#
	# Let scale bound desired positions and gaps. Even during a
	# merge, offsets are below 2 k times scale and weighted sums
	# below 8 k² times scale. Allow 128 ulps at that magnitude
	# per merge for offset updates, sums, division and comparisons.
	# When this margin spans the input range no cut is useful.
	groups : List(Point), List(Size), List(U64), F64, F64 -> [Projected(List(Point)), General]
	groups = |points, sizes, order, gap, tolerance| {
		if points.len() != sizes.len() or gap > 1e9 {
			return General
		}
		var $largest = 0.F64
		var $scale = 1.F64
		var $budget = 32 * points.len()
		for i in order {
			s = sizes.get(i) ?? crash "column size"
			p = points.get(i) ?? crash "column point"
			if !(s.height >= 0 and s.height <= 1e9 and p.y.abs() <= 1e9) {
				return General
			}
			$largest = $largest.max(s.height)
			$scale = $scale.max(p.y.abs())
		}
		bound = $largest + gap
		scale = $scale.max(bound)
		at = |rank| order.get(rank) ?? crash "column rank"
		position = |i| points.get(i) ?? crash "column center"
		var $start = 0.U64
		var $prior = 0 - F64.infinity
		var $rules = []
		var $violated = False
		while $start < order.len() {
			var $end = $start + 1
			while $end < order.len() and position(at($end)).y - position(at($end - 1)).y <= bound {
				$end = $end + 1
			}
			# Bound the total number of comparisons across all groups.
			count = $end - $start
			members = count.to_f64()
			# 128 * 8 * 2^-52 = 2^-42.
			margin = members * members * members * scale / 4_398_046_511_104
			if margin >= 2 * scale or count * (count - 1) // 2 > $budget {
				return General
			}
			$budget = $budget - count * (count - 1) // 2
			radius = (members - 1) * bound / 2 + margin
			if position(at($start)).y - radius - $prior <= bound {
				return General
			}
			$prior = position(at($end - 1)).y + radius
			for k in $start..<$end {
				i = at(k)
				a = position(i)
				s = sizes.get(i) ?? crash "column size"
				for l in (k + 1)..<$end {
					j = at(l)
					b = position(j)
					t = sizes.get(j) ?? crash "column size"
					if (b.x - a.x).abs() < (s.width + t.width) / 2 + gap - tolerance {
						dy = (s.height + t.height) / 2 + gap
						$violated = $violated or b.y - a.y < dy - tolerance
						$rules = $rules.append({ left: i, right: j, gap: dy })
					}
				}
			}
			$start = $end
		}
		if !$violated {
			return Projected(points)
		}
		# The final forward correction may move a center beyond the
		# projection envelope. Check every cut again with its actual
		# corrected positions before accepting the result.
		result = Nearby.vertical(points, $rules, order)
		$prior = 0 - F64.infinity
		var $high = $prior
		var $previous = $prior
		for i in order {
			p = position(i)
			q = result.get(i) ?? crash "corrected center"
			if p.y - $previous > bound {
				$prior = $high
			}
			if q.y <= $prior + bound {
				return General
			}
			$high = $high.max(q.y)
			$previous = p.y
		}
		Projected(result)
	}

	# Repeat the weighted sum and offsets from Solver.project, then
	# enforce the lower bound even if it differs by a rounding error.
	vertical_pair : F64, F64, F64 -> { left : F64, right : F64, last : F64 }
	vertical_pair = |a, b, gap| {
		merge = b - a < gap
		base = (a + b - gap) / 2
		left = if merge {
			base + 0.F64
		} else {
			a
		}
		right = if merge {
			base + gap
		} else {
			b
		}
		{ left, right, last: right.max(left + gap) }
	}

	# With at most one rule per point, each block is a singleton
	# or a pair. No other merge can affect either end, so the rules
	# can be visited in any order. Use Solver.project's unit-weight
	# arithmetic and apply the vertical sweep to each pair immediately.
	disjoint : List(Point), List(Rule), Bool -> [Projected(List(Point)), General]
	disjoint = |points, constraints, horizontal| {
		if constraints.len() > points.len() // 2 {
			return General
		}
		var $used = List.repeat(False, points.len())
		var $result = points
		for rule in constraints {
			i = rule.left
			j = rule.right
			if ($used.get(i) ?? True) or ($used.get(j) ?? True) {
				return General
			}
			# Every rule names two distinct centers in this placement.
			$used = ($used.set(i, True) ?? []).set(j, True) ?? []
			a = points.get(i) ?? crash "missing left center"
			b = points.get(j) ?? crash "missing right center"
			if horizontal {
				# Horizontal rules are emitted only for violations.
				base = (a.x + b.x - rule.gap) / 2
				$result = ($result.set(i, { ..a, x: base + 0.F64 }) ?? []).set(j, { ..b, x: base + rule.gap }) ?? []
			} else {
				pair = Nearby.vertical_pair(a.y, b.y, rule.gap)
				$result = ($result.set(i, { ..a, y: pair.left }) ?? []).set(j, { ..b, y: pair.last }) ?? []
			}
		}
		Projected($result)
	}

	# Most centers in a packed drawing can have no incident rule.
	# Keep the active ones in source order so solver ties are unchanged.
	solve : List(Point), List(Rule), Bool -> List(Point)
	solve = |points, constraints, horizontal| {
		variable = |p| {
			position: if horizontal {
				p.x
			} else {
				p.y
			},
			weight: 1.F64,
		}
		update = |p, v| if horizontal {
			{ ..p, x: v }
		} else {
			{ ..p, y: v }
		}
		n = points.len()
		if constraints.len() >= n // 4 {
			solved = Solver.project(points.map(variable), constraints)
			return points.map_with_index(|p, i| update(p, solved.get(i) ?? crash "missing projection"))
		}
		# All constraints name distinct centers in the drawing.
		var $map = List.repeat(n, n)
		for r in constraints {
			$map = ($map.set(r.left, 0) ?? []).set(r.right, 0) ?? []
		}
		var $active = List.with_capacity(2 * constraints.len())
		for i in 0..<n {
			if ($map.get(i) ?? n) != n {
				$map = $map.set(i, $active.len()) ?? []
				$active = $active.append(i)
			}
		}
		active = $active
		ids = $map
		point = |i| points.get(i) ?? crash "active center"
		compact = |i| ids.get(i) ?? crash "missing constraint index"
		solved = Solver.project(
			active.map(|i| variable(point(i))),
			constraints.map(|r| { ..r, left: compact(r.left), right: compact(r.right) }),
		)
		var $result = points
		for i in 0..<active.len() {
			id = active.get(i) ?? crash "active index"
			$result = $result.set(id, update(point(id), solved.get(i) ?? crash "active value")) ?? []
		}
		$result
	}

	project_x : List(Point), List(Rule) -> List(Point)
	project_x = |positions, x_rules| {
		if x_rules.is_empty() {
			positions
		} else {
			match Nearby.disjoint(positions, x_rules, True) {
				Projected(result) => return result
				General => {}
			}
			Nearby.solve(positions, x_rules, True)
		}
	}

	vertical : List(Point), List(Rule), List(U64) -> List(Point)
	vertical = |with_x, y_rules, order| {
		projected = Nearby.solve(with_x, y_rules, False)
		# A redundant requirement inside a rigid block can still be
		# violated. Every rule points forward in the original y order
		# (ties by index). Propagate bounds in that order, visiting
		# each rule once after its source reaches its final y.
		outgoing = EdgeIndex.build(with_x.len(), y_rules.map(|r| { from: r.left, to: r.right }), True)
		var $swept = projected
		for i in order {
			other = $swept.get(i) ?? crash "vertical order"
			for j in EdgeIndex.items(outgoing, i) {
				rule = y_rules.get(j) ?? crash "vertical rule"
				point = $swept.get(rule.right) ?? crash "vertical target"
				y = point.y.max(other.y + rule.gap)
				$swept = $swept.set(rule.right, { ..point, y }) ?? []
			}
		}
		$swept
	}

	finish : List(Point), List(Size), F64, F64 -> List(Point)
	finish = |with_x, sizes, safe_gap, tolerance| {
		second = match Nearby.rules(with_x, sizes, safe_gap, tolerance, Second) {
			Found(pass) => pass
			Projected(result) => return result
		}
		y_rules = second.rules
		if !second.violated {
			with_x
		} else {
			match Nearby.disjoint(with_x, y_rules, False) {
				Projected(result) => result
				General => Nearby.vertical(with_x, y_rules, RouteSort.by_value(with_x.map(|p| p.y)))
			}
		}
	}

	# A narrow column can have quadratically many vertical rules.
	# After moving x, try independent pairs. Bound all y values
	# before and after the merge and final sweep. Strict separation
	# of consecutive bounds proves that every omitted rule is inert.
	isolated : List(Point), List(Size), List(U64), F64, F64 -> [Projected(List(Point)), General]
	isolated = |points, sizes, order, gap, tolerance| {
		height = sizes.fold(0.F64, |largest, s| largest.max(s.height))
		bound = (height + height) / 2 + gap
		if !F64.is_finite(bound) {
			return General
		}
		var $result = points
		var $violated = False
		var $prior = 0 - F64.infinity
		var $rank = 0.U64
		while $rank < order.len() {
			i = order.get($rank) ?? crash "first in column"
			a = points.get(i) ?? crash "first point"
			$rank = $rank + 1
			var $low = a.y
			var $high = a.y
			if $rank < order.len() {
				j = order.get($rank) ?? crash "second in column"
				b = points.get(j) ?? crash "second point"
				if b.y - a.y <= bound {
					$rank = $rank + 1
					$high = b.y
					s = sizes.get(i) ?? { width: 0, height: 0 }
					t = sizes.get(j) ?? { width: 0, height: 0 }
					if (b.x - a.x).abs() < (s.width + t.width) / 2 + gap - tolerance {
						dy = (s.height + t.height) / 2 + gap
						$violated = $violated or b.y - a.y < dy - tolerance
						{ left, right, last } = Nearby.vertical_pair(a.y, b.y, dy)
						if !F64.is_finite(left) or !F64.is_finite(right) or !F64.is_finite(last) {
							return General
						}
						$low = $low.min(left).min(right).min(last)
						$high = $high.max(left).max(right).max(last)
						$result = $result.set(i, { ..a, y: left }) ?? []
						$result = $result.set(j, { ..b, y: last }) ?? []
					}
				}
			}
			# Check both forms. Projection compares a difference and
			# the final sweep adds a gap, with different rounding.
			if $low - $prior < bound or $low <= $prior + bound {
				return General
			}
			$prior = $high
		}
		Projected(
			if $violated {
				$result
			} else {
				points
			},
		)
	}
}

# Boxes scattered across several rows and columns can still
# generate a vertical rule for every pair in a column. Retain nearby
# rules only when no merge or final sweep can activate a distant one.
Sparse :: {}.{
	Point : { x : F64, y : F64 }
	Rule : { left : U64, right : U64, gap : F64 }

	Size : { width : F64, height : F64 }

	# Every pair of boxes in one column has a vertical rule.
	# Track the minimum unmerged y by source index and the largest
	# merged offset by y rank. The tallest box bounds both searches.
	# Evaluate each surviving rule with the original pair's heights
	# so the comparison and offset round exactly as in the solver.
	shuffled : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), General]
	shuffled = |points, sizes, gap, tolerance| {
		var $tallest = 0.F64
		for s in sizes {
			if s.height <= 0 {
				return General
			}
			$tallest = $tallest.max(s.height)
		}
		height = |i| (sizes.get(i) ?? crash "column height").height
		step = |i, j| (height(i) + height(j)) / 2 + gap
		tallest = $tallest
		equal = sizes.all(|s| s.height == tallest)
		bound = (tallest + tallest) / 2 + gap
		n = points.len()
		if n < 2 {
			return General
		}
		order = RouteSort.by_value(points.map(|p| p.y))
		first = order.get(0) ?? crash "first column point"
		y = |i| (points.get(i) ?? crash "column point").y
		second = order.get(1) ?? crash "second point"
		if y(second) - y(first) >= step(first, second) - tolerance {
			return General
		}
		var $width = 1.U64
		while $width < n {
			$width = $width * 2
		}
		base = $width
		var $rank = List.repeat(0.U64, n)
		var $low = List.repeat(F64.infinity, 2 * base)
		var $high = List.repeat(0 - F64.infinity, 2 * base).set(base, 0) ?? []
		var $ancestor = base // 2
		while $ancestor > 0 {
			$high = $high.set($ancestor, 0) ?? []
			$ancestor = $ancestor // 2
		}
		for k in 0..<n {
			i = order.get(k) ?? crash "column order"
			$rank = $rank.set(i, k) ?? []
			if k != 0 {
				$low = $low.set(base + i, y(i)) ?? []
			}
		}
		for k in 1..<base {
			j = base - k
			$low = $low.set(j, ($low.get(2 * j) ?? F64.infinity).min($low.get(2 * j + 1) ?? F64.infinity)) ?? []
		}
		# There are fewer than n merges. Charge extra candidates to
		# a shared budget, since a tall outlier can defeat pruning.
		var $budget = 32 * n
		var $sum = y(first)
		var $count = 1.U64
		for k in 0..<n {
			if $count == n {
				break
			}
			offset = $high.get(base + k) ?? crash "column offset"
			# Until this check fails, all remaining singletons follow
			# the current left box in y order. The solver would visit
			# every one of these targets in source order.
			if offset < 0 {
				return General
			}
			left = order.get(k) ?? crash "column left"
			reach = if equal {
				bound
			} else {
				(height(left) + tallest) / 2 + gap
			}
			var $at = 1.U64
			while $at > 0 {
				pos = $sum / $count.to_f64() + offset
				distance = ($low.get($at) ?? F64.infinity) - pos
				if distance >= reach or (!equal and $at >= base and distance >= step(left, $at - base)) {
					if distance < reach {
						if $budget == 0 {
							return General
						}
						$budget = $budget - 1
					}
					while $at % 2 == 1 {
						$at = $at // 2
					}
					if $at > 0 {
						$at = $at + 1
					}
				} else if $at < base {
					$at = 2 * $at
				} else {
					i = $at - base
					j = $rank.get(i) ?? crash "column rank"
					# Left siblings partition the prefix before j. Equal
					# heights make each subtree maximum exact. Otherwise
					# descend only where the bound could improve delta.
					var $before = base + j
					delta = if equal {
						var $max = 0.F64
						while $before > 1 {
							if $before % 2 == 1 {
								$max = $max.max($high.get($before - 1) ?? 0)
							}
							$before = $before // 2
						}
						$max + bound
					} else {
						limit = (height(i) + tallest) / 2 + gap
						var $best = offset + step(left, i)
						while $before > 1 {
							if $before % 2 == 0 {
								$before = $before // 2
							} else {
								$before = $before - 1
								while $before < base and ($high.get($before) ?? 0) + limit > $best {
									if $budget == 0 {
										return General
									}
									$budget = $budget - 1
									$before = 2 * $before + 1
								}
								if $before >= base {
									member = order.get($before - base) ?? crash "earlier column member"
									$best = $best.max(($high.get($before) ?? 0) + step(member, i))
								}
							}
						}
						$best
					}
					$sum = $sum + y(i) - delta
					$count = $count + 1
					var $insert = base + j
					while $insert > 0 and ($high.get($insert) ?? 0) < delta {
						$high = $high.set($insert, delta) ?? []
						$insert = $insert // 2
					}
					$low = $low.set($at, F64.infinity) ?? []
					var $remove = $at // 2
					while $remove > 0 {
						$low = $low.set($remove, ($low.get(2 * $remove) ?? F64.infinity).min($low.get(2 * $remove + 1) ?? F64.infinity)) ?? []
						$remove = $remove // 2
					}
					# The consumed leaf is now empty. The next
					# search resumes at its following sibling.
				}
			}
		}
		if $count != n {
			return General
		}
		origin = $sum / n.to_f64()
		var $last = 0 - F64.infinity
		var $older = $last
		var $prior = first
		var $result = points
		for k in 0..<n {
			i = order.get(k) ?? crash "column result"
			p = $result.get(i) ?? crash "column member"
			# Each swept center is at least as high as its predecessor.
			# Verify that the adjacent rule dominates every older one.
			required = $last + (
				if equal {
					bound
				} else {
					step($prior, i)
				}
			)
			if !equal and $older + ((tallest + height(i)) / 2 + gap) > required {
				return General
			}
			$prior = i
			$older = $last
			$last = (origin + ($high.get(base + k) ?? 0)).max(required)
			$result = $result.set(i, { ..p, y: $last }) ?? []
		}
		Projected($result)
	}

	# A final row on different centers can join otherwise independent
	# columns. For equal boxes and aligned rows the earlier columns
	# advance identically until every complete row has joined. No
	# target in the final row is closer than a remaining full row.
	last_row : List(Point), F64, F64, F64 -> [Projected(List(Point)), General]
	last_row = |points, dx, step, tolerance| {
		n = points.len()
		at = |i| points.get(i) ?? crash "row member"
		var $width = 1.U64
		while $width < n and at($width).y == at(0).y {
			$width = $width + 1
		}
		var $end = n - 1
		while $end > 0 and at($end - 1).y == at(n - 1).y {
			$end = $end - 1
		}
		width = $width
		end = $end
		rows = end // width
		tail = n - end
		if rows < 2 or end % width != 0 {
			return General
		}
		# A pair of separated rows can only link adjacent entries
		# in their combined x order. Any point between them would
		# be too close to the endpoint in its own row.
		x = |i| if i < width {
			at(i).x
		} else {
			at(end + (i - width)).x
		}
		count = width + tail
		order = RouteSort.by_value(List.repeat(0, count).map_with_index(|_, i| x(i)))
		var $previous = count
		var $column = 0 - F64.infinity
		var $last = 0 - F64.infinity
		var $neighbors = List.repeat({ first: count, second: count }, width)
		for i in order {
			if i < width {
				if x(i) - $column < dx {
					return General
				}
				$column = x(i)
			} else {
				if x(i) - $last < dx {
					return General
				}
				$last = x(i)
			}
			if $previous != count and x(i) - x($previous) < dx {
				left = i.min($previous)
				right = i.max($previous)
				prior = ($neighbors.get(left) ?? crash "full column").first
				$neighbors = $neighbors.set(left, { first: prior.min(right), second: prior.max(right) }) ?? []
			}
			$previous = i
		}
		# Preserve source order for both ends of every constraint.
		var $links = List.with_capacity(2 * width)
		for i in 0..<width {
			pair = $neighbors.get(i) ?? crash "column neighbors"
			if pair.first < count {
				$links = $links.append({ left: i, right: pair.first })
			}
			if pair.second < count {
				$links = $links.append({ left: i, right: pair.second })
			}
		}
		links = $links
		y = |k| at(k * width).y
		for i in width..<end {
			if at(i).x != at(i % width).x or at(i).y != y(i // width) {
				return General
			}
		}
		if y(1) - y(0) >= step - tolerance {
			return General
		}
		# Keep one shared prefix of offsets. When the last full row
		# joins, other columns finish the same merges before reaching
		# their first rule to the final row.
		var $offsets = List.with_capacity(rows).append(0.F64)
		var $sum = y(0)
		var $left = 0.U64
		while $offsets.len() < rows {
			offset = $offsets.get($left) ?? -1
			if offset < 0 {
				return General
			}
			k = $offsets.len()
			if y(k) - ($sum / k.to_f64() + offset) < step {
				delta = ($offsets.last() ?? 0) + step
				$sum = $sum + y(k) - delta
				$offsets = $offsets.append(delta)
			} else {
				$left = $left + 1
			}
		}
		# Every edge to a final singleton requires the same maximum
		# offset, from the last full row. Once attached, a final box
		# joins two blocks with zero shift. Replay the solver's exact
		# order of additions and divisions, including fractional gaps.
		offsets = $offsets
		final = (offsets.last() ?? 0) + step
		var $blocks = List.repeat({ sum: $sum, count: rows }, width).concat(List.repeat({ sum: at(end).y, count: 1 }, tail))
		var $owner = List.repeat(0, width + tail).map_with_index(|_, i| i)
		# In x order the links form disjoint paths. Merging on a
		# link leaves at most one other link from each endpoint.
		# Keep these two boundary links on the surviving block.
		link_count = links.len()
		var $boundary = List.repeat({ a: link_count, b: link_count }, count)
		other = |ends, j| if ends.a == j {
			ends.b
		} else {
			ends.a
		}
		{ base, words } = SlotSet.empty(rows * link_count)
		var $queue = words
		var $later = []
		for j in 0..<link_count {
			link = links.get(j) ?? crash "column link"
			for side in 0..<2 {
				i = if side == 0 {
					link.left
				} else {
					link.right
				}
				ends = $boundary.get(i) ?? crash "row boundary"
				$boundary = $boundary.set(i, { a: j, b: ends.a }) ?? []
			}
			$queue = SlotSet.insert($queue, base, $left * link_count + j)
		}
		# Initially visit every link in solver order. After that,
		# only a merge can activate a satisfied link. Revisit its
		# neighbors in the current and following sweeps. Each of
		# at most two links per column merges at most once, and
		# each scheduling visits at most one copy per complete row.
		while ($queue.first() ?? 0) != 0 {
			slot = SlotSet.first_slot($queue, base)
			$queue = SlotSet.toggle($queue, { base, slot })
			k = slot // link_count
			j = slot % link_count
			link = links.get(j) ?? crash "column link"
			a = Sparse.root($owner, link.left)
			b = Sparse.root($owner, link.right)
			if a != b {
				p = $blocks.get(a) ?? crash "left block"
				q = $blocks.get(b) ?? crash "right block"
				lo = p.sum / p.count.to_f64() + (offsets.get(k) ?? crash "row offset")
				hi = if q.count == 1 {
					q.sum
				} else {
					q.sum / q.count.to_f64() + final
				}
				if hi - lo < step {
					delta = if q.count == 1 {
						final
					} else {
						0
					}
					# Choose the larger tree without changing arithmetic.
					(parent, child) = if p.count >= q.count {
						(a, b)
					} else {
						(b, a)
					}
					$blocks = $blocks.set(parent, { sum: p.sum + q.sum - delta, count: p.count + q.count }) ?? []
					$owner = $owner.set(child, parent) ?? []
					left = other($boundary.get(a) ?? crash "left boundary", j)
					right = other($boundary.get(b) ?? crash "right boundary", j)
					$boundary = $boundary.set(parent, { a: left, b: right }) ?? []
					for side in 0..<2 {
						edge = if side == 0 {
							left
						} else {
							right
						}
						if edge < link_count {
							row = if edge > j {
								k
							} else {
								k + 1
							}
							if row < rows {
								$queue = SlotSet.insert($queue, base, row * link_count + edge)
							}
							$later = $later.append(edge)
						}
					}
				} else if k + 1 < rows {
					$queue = SlotSet.insert($queue, base, slot + link_count)
				}
			}
			if $queue.first() == Ok(0) {
				for edge in $later {
					$queue = SlotSet.insert($queue, base, edge)
				}
				$later = []
			}
		}
		for i in 0..<count {
			$owner = $owner.set(i, Sparse.root($owner, i)) ?? []
		}
		owner = $owner
		blocks = $blocks
		block = |k| blocks.get(owner.get(k) ?? crash "row root") ?? crash "row block"
		var $result = points
		for i in 0..<end {
			part = block(i % width)
			p = at(i)
			raw = part.sum / part.count.to_f64() + (offsets.get(i // width) ?? 0)
			placed = if i < width {
				raw
			} else {
				raw.max(($result.get(i - width) ?? crash "earlier point").y + step)
			}
			$result = $result.set(i, { ..p, y: placed }) ?? []
		}
		for j in 0..<tail {
			q = block(width + j)
			p = at(end + j)
			raw = if q.count == 1 {
				p.y
			} else {
				q.sum / q.count.to_f64() + final
			}
			$result = $result.set(end + j, { ..p, y: raw }) ?? []
		}
		for link in links {
			i = end + (link.right - width)
			p = $result.get(i) ?? crash "final center"
			before = $result.get(end - width + link.left) ?? crash "last row"
			$result = $result.set(i, { ..p, y: p.y.max(before.y + step) }) ?? []
		}
		Projected($result)
	}

	# Small shifts between rows can link adjacent columns. Replay
	# merges in source order when equal boxes arrive in y order and
	# one block absorbs the rows. Keep a prefix maximum up to the
	# first unmerged box so an earlier rule can be skipped only when
	# it cannot increase the target's required offset.
	staggered : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), General]
	staggered = |points, sizes, gap, tolerance| {
		size = sizes.first() ?? crash "missing band size"
		if !sizes.all(|s| s == size) {
			return General
		}
		n = points.len()
		at = |i| points.get(i) ?? crash "band member"
		dx = (size.width + size.width) / 2 + gap - tolerance
		step = (size.height + size.height) / 2 + gap
		linked = |i, j| (at(i).x - at(j).x).abs() < dx
		for i in 1..<n {
			if at(i).y < at(i - 1).y {
				return General
			}
		}
		if at(1).y == at(0).y {
			match Sparse.last_row(points, dx, step, tolerance) {
				Projected(result) => return Projected(result)
				General => {}
			}
		}
		# Charge each scan of targets, offsets and corrections
		# to the same linear budget. A singleton has no offset.
		# A merged member can fall on either side of the origin.
		var $budget = 32 * n
		missing = 0 - F64.infinity
		var $offsets = List.repeat(missing, n).set(0, 0) ?? []
		var $prefix = List.repeat(0.F64, n)
		var $count = 1.U64
		var $sum = at(0).y
		var $first = 1.U64
		var $last = 0.U64
		var $violated = False
		for i in 0..<n {
			if $count == n {
				break
			}
			var $left = $offsets.get(i) ?? crash "band left"
			var $next = $first
			if $left == missing {
				if $last <= i {
					return General
				}
				# This left singleton must join the existing block
				# before reaching any other singleton.
				var $delta = 0 - F64.infinity
				var $hit = n
				for k in (i + 1)..<($last + 1) {
					if $budget == 0 {
						return General
					}
					$budget = $budget - 1
					if linked(i, k) {
						t = $offsets.get(k) ?? crash "band target"
						if t == missing {
							if $hit == n {
								return General
							}
						} else {
							$delta = $delta.max(step - t)
							if $hit == n and $sum / $count.to_f64() + t - at(i).y < step {
								$hit = k
							}
						}
					}
				}
				if $hit == n {
					return General
				}
				# When the singleton becomes the new origin, add the
				# shift to each member separately to preserve rounding.
				# The prefix maxima stop just before this singleton.
				if $delta != 0 {
					if $last + 1 > $budget {
						return General
					}
					$budget = $budget - ($last + 1)
					var $peak = missing
					for k in 0..<($last + 1) {
						offset = $offsets.get(k) ?? crash "band member"
						if offset != missing {
							shifted = offset + $delta
							$offsets = $offsets.set(k, shifted) ?? []
							if k < i {
								$peak = $peak.max(shifted)
								$prefix = $prefix.set(k, $peak) ?? []
							}
						}
					}
				}
				$sum = at(i).y + $sum - $delta * $count.to_f64()
				$count = $count + 1
				$left = 0
				$offsets = $offsets.set(i, 0) ?? []
				$next = $hit + 1
			}
			while $next < n {
				if $budget == 0 {
					return General
				}
				$budget = $budget - 1
				j = $next
				$next = $next + 1
				if at(j).y - ($sum / $count.to_f64() + $left) >= step {
					break
				}
				if ($offsets.get(j) ?? missing) == missing and linked(i, j) {
					$violated = $violated or at(j).y - at(i).y < step - tolerance
					var $before = j
					var $best = 0 - F64.infinity
					while $before > 0 {
						if $budget == 0 {
							return General
						}
						$budget = $budget - 1
						$before = $before - 1
						if $before < $first and ($prefix.get($before) ?? 0) <= $best {
							break
						}
						v = $offsets.get($before) ?? crash "earlier offset"
						if v != missing and linked($before, j) {
							$best = $best.max(v)
						}
					}
					delta = $best + step
					$sum = $sum + at(j).y - delta
					$count = $count + 1
					$offsets = $offsets.set(j, delta) ?? []
					$last = $last.max(j)
				}
			}
			while $first < n and ($offsets.get($first) ?? missing) != missing {
				value = ($prefix.get($first - 1) ?? 0).max($offsets.get($first) ?? 0)
				$prefix = $prefix.set($first, value) ?? []
				$first = $first + 1
			}
		}
		if !$violated or $count != n {
			return General
		}
		origin = $sum / n.to_f64()
		var $result = points
		# Reuse the prefix table for the final forward correction.
		# A smaller previous maximum excludes every earlier rule.
		var $max = 0 - F64.infinity
		for i in 0..<n {
			var $y = origin + ($offsets.get(i) ?? 0)
			var $k = i
			while $k > 0 {
				if $budget == 0 {
					return General
				}
				$budget = $budget - 1
				$k = $k - 1
				if ($prefix.get($k) ?? 0) + step < $y {
					break
				}
				if linked($k, i) {
					p = $result.get($k) ?? crash "earlier height"
					$y = $y.max(p.y + step)
				}
			}
			$max = $max.max($y)
			$prefix = $prefix.set(i, $max) ?? []
			$result = $result.set(i, { ..at(i), y: $y }) ?? []
		}
		Projected($result)
	}

	# A crowded strip can still contain independent columns after
	# moving x. Stable sorting preserves the original rule order
	# within each column. The original projection runs on all columns
	# together if any one of them has an overlap beyond tolerance.
	# Sparse.project checks each width plus gap exceeds tolerance.
	# Compare the nearest earlier x with the two widest boxes to
	# exclude every rule between different columns.
	columns : List(Point), List(Size), F64, F64 -> [Projected(List(Point)), General]
	columns = |points, sizes, gap, tolerance| {
		n = points.len()
		order = RouteSort.by_value(points.map(|p| p.x))
		at = |k| order.get(k) ?? crash "column rank"
		point = |k| points.get(at(k)) ?? crash "column point"
		size = |k| sizes.get(at(k)) ?? crash "column size"
		var $first = 0.U64
		var $previous = 0 - F64.infinity
		var $widest = 0.F64
		var $violated = False
		var $result = List.repeat({ x: 0.F64, y: 0.F64 }, n)
		while $first < n {
			center = point($first)
			var $end = $first
			var $width = 0.F64
			while $end < n and point($end).x == center.x {
				current = size($end)
				$width = $width.max(current.width)
				if !$violated and $end > $first {
					dy = (size($end - 1).height + current.height) / 2 + gap
					$violated = (point($end).y - point($end - 1).y).abs() < dy - tolerance
				}
				$end = $end + 1
			}
			if center.x - $previous < ($widest + $width) / 2 + gap - tolerance {
				return Sparse.staggered(points, sizes, gap, tolerance)
			}
			if $end == $first + 1 {
				$result = $result.set(at($first), center) ?? []
			} else {
				ids = order.sublist({ start: $first, len: $end - $first })
				ps = ids.map(|i| points.get(i) ?? crash "column member")
				ss = ids.map(|i| sizes.get(i) ?? crash "column size")
				column = match Nearby.ordered(ps, ss, gap, tolerance) {
					Projected(result) => result
					General => match Sparse.shuffled(ps, ss, gap, tolerance) {
						General => return General
						Projected(result) => {
							$violated = True
							result
						}
					}
				}
				for i in 0..<column.len() {
					$result = $result.set(at($first + i), column.get(i) ?? crash "projected member") ?? []
				}
			}
			$widest = $widest.max($width)
			$previous = center.x
			$first = $end
		}
		if $violated {
			Projected($result)
		} else {
			General
		}
	}

	# Use bounded components or join smaller trees to larger ones.
	root : List(U64), U64 -> U64
	root = |parents, site| {
		var $i = site
		while True {
			next = parents.get($i) ?? crash "component"
			if next == $i {
				break
			}
			$i = next
		}
		$i
	}

	Bounds : { dx : F64, dy : F64, gap : F64, sizes : List(Size) }

	# A packed drawing usually spans few columns. Bucket x directly
	# when there is room for the strip table. A strip 9/8 of the
	# largest separation lets every relevant pair fall in the same
	# or adjacent strips even after rounding. The largest allowed
	# quotient has an ulp below 1/4096, well within the 1/9 strip
	# margin. Exact differences decide each rule.
	buckets : List(Point), F64 -> { ids : List(U64), count : U64 }
	buckets = |points, dx| {
		var $low = F64.highest
		var $high = 0 - F64.highest
		for p in points {
			$low = $low.min(p.x)
			$high = $high.max(p.x)
		}
		span = 1.125 * dx
		count = ($high - $low) / span
		if count > 2 * points.len().to_f64() or count > 1e12 {
			return Separated.partition(points, dx)
		}
		low = $low
		{ ids: points.map(|p| 1 + ((p.x - low) / span).to_u64_wrap()), count: 1 + count.to_u64_wrap() }
	}

	# At each site, scan the preceding sites within reach in the
	# three possible strips. Ties on y follow input order.
	scan : List(Point), List(U64), Bounds, F64, F64, Bool -> [Found(List(Rule), List(Rule)), General]
	scan = |points, order, bounds, tolerance, slack, horizontal| {
		n = points.len()
		strips = Sparse.buckets(points, bounds.dx)
		reach = if horizontal {
			bounds.dy
		} else {
			7 * bounds.dy + slack
		}
		var $latest = List.repeat(n, strips.count + 2)
		var $next = List.repeat(n, n)
		var $rules = []
		var $outer = []
		var $visits = 0.U64
		var $violated = False
		for i in order {
			p = points.get(i) ?? crash "site"
			a = bounds.sizes.get(i) ?? crash "site size"
			band = strips.ids.get(i) ?? crash "site strip"
			for j in (band - 1)..<(band + 2) {
				var $prior = $latest.get(j) ?? n
				while $prior < n {
					q = points.get($prior) ?? crash "prior site"
					y = p.y - q.y
					if y > reach {
						break
					}
					$visits = $visits + 1
					if $visits > 16 * n {
						return General
					}
					x = (q.x - p.x).abs()
					b = bounds.sizes.get($prior) ?? crash "prior size"
					dx = (a.width + b.width) / 2 + bounds.gap
					dy = (a.height + b.height) / 2 + bounds.gap
					if horizontal {
						if dx - x > tolerance and dy - y > tolerance and dx - x <= dy - y {
							if q.x < p.x or (q.x == p.x and $prior < i) {
								$rules = $rules.append({ left: $prior, right: i, gap: dx })
							} else {
								$rules = $rules.append({ left: i, right: $prior, gap: dx })
							}
						}
					} else if x < dx - tolerance {
						rule = { left: $prior, right: i, gap: dy }
						if y <= 2 * bounds.dy + slack {
							$rules = $rules.append(rule)
							$violated = $violated or y < dy - tolerance
						} else {
							$outer = $outer.append(rule)
						}
					}
					$prior = $next.get($prior) ?? n
				}
			}
			$next = $next.set(i, $latest.get(band) ?? n) ?? []
			$latest = $latest.set(band, i) ?? []
		}
		if horizontal or $violated {
			Found($rules, $outer)
		} else {
			Found([], [])
		}
	}

	project : List(Point), List(Size), F64, F64, Bool -> [Projected(List(Point)), General]
	project = |points, sizes, gap, tolerance, horizontal| {
		n = points.len()
		if n < 16 or n != sizes.len() {
			return General
		}
		# The largest dimensions bound the search and possible
		# movement. Every actual rule uses the sizes of its two boxes.
		var $dx = 0.F64
		var $dy = 0.F64
		for s in sizes {
			x = (s.width + s.width) / 2 + gap
			y = (s.height + s.height) / 2 + gap
			if !(x > tolerance and x <= 1e9 and y >= 1 and y <= 1e9) {
				return General
			}
			$dx = $dx.max(x)
			$dy = $dy.max(y)
		}
		if !points.all(|p| p.y.abs() <= 1e9 and p.x.abs() <= 1e9) {
			return General
		}
		dy = $dy
		bounds = { dx: $dx, dy, gap, sizes }
		# With at most three merges and unit weights, offsets are at
		# most 3 * dy and weighted sums below 2^36. Reserve over 60
		# ulps at that upper limit for rounding in the movement bounds.
		slack = 0.001
		order = RouteSort.by_value(points.map(|p| p.y))
		with_x = if horizontal {
			match Sparse.scan(points, order, bounds, tolerance, slack, True) {
				General => return General
				Found(rules, _) => Nearby.project_x(points, rules)
			}
		} else {
			points
		}
		if !with_x.all(|p| F64.is_finite(p.x)) {
			return General
		}
		(rules, outer) = match Sparse.scan(with_x, order, bounds, tolerance, slack, False) {
			General => return Sparse.columns(with_x, sizes, gap, tolerance)
			Found(inner, rest) => (inner, rest)
		}
		if rules.is_empty() {
			return Projected(with_x)
		}

		# A k-site block can move any site at most (k-1)*dy/2.
		# Indeed every rule follows original y order, so by induction
		# two blocks of sizes a,b lack at most (a+b)*dy/2 on any
		# rule between them. The left block moves b/(a+b) of that
		# distance and the right block a/(a+b).
		var $parents = List.repeat(0, n).map_with_index(|_, i| i)
		var $counts = List.repeat(1.U64, n)
		for rule in rules {
			a = Sparse.root($parents, rule.left)
			b = Sparse.root($parents, rule.right)
			if a != b {
				count = ($counts.get(a) ?? 0) + ($counts.get(b) ?? 0)
				if count > 4 {
					return Sparse.columns(with_x, sizes, gap, tolerance)
				}
				$parents = $parents.set(b, a) ?? []
				$counts = $counts.set(a, count) ?? []
			}
		}
		# Keep all internal rules for the final sweep. Between
		# components, check the combined size, at most eight.
		# More distant pairs are always safe.
		var $kept = rules
		var $sums = []
		for rule in outer {
			a = Sparse.root($parents, rule.left)
			b = Sparse.root($parents, rule.right)
			count = ($counts.get(a) ?? 0) + ($counts.get(b) ?? 0)
			p = points.get(rule.left) ?? crash "left site"
			q = points.get(rule.right) ?? crash "right site"
			if a == b {
				$kept = $kept.append(rule)
			} else if q.y - p.y <= count.to_f64() * dy / 2 + slack {
				# Refine a close call with the component means. A proper
				# subset moves at most (k-2)*dy/2. Once all k sites join,
				# their mean is fixed and each site lies within (k-1)*dy/2
				# of it. Each merge adds one link of length at most dy.
				# The sum of path lengths from a site in the resulting
				# tree is at most dy*k*(k-1)/2.
				if $sums.is_empty() {
					$sums = List.repeat(0.F64, n)
					for i in 0..<n {
						component = Sparse.root($parents, i)
						site = points.get(i) ?? crash "missing component site"
						$sums = $sums.set(component, ($sums.get(component) ?? 0) + site.y) ?? []
					}
				}
				left_mean = ($sums.get(a) ?? 0) / ($counts.get(a) ?? 1).to_f64()
				right_mean = ($sums.get(b) ?? 0) / ($counts.get(b) ?? 1).to_f64()
				# Keep the original bound. Tighten it by at most half
				# a gap so it also covers every proper subset.
				left = p.y.min(left_mean.max(p.y - dy / 2))
				right = q.y.max(right_mean.min(q.y + dy / 2))
				if right - left <= count.to_f64() * dy / 2 + slack {
					return General
				}
			}
		}
		result = Nearby.vertical(with_x, $kept, order)
		# The forward sweep can add up to three gaps to the
		# upper bound of 1.5 gaps. It never reduces a site. Thus
		# sites originally over seven gaps apart still clear one
		# another. Check the rest at their actual final positions.
		for rule in outer {
			p = result.get(rule.left) ?? crash "swept source"
			q = result.get(rule.right) ?? crash "swept target"
			if q.y <= p.y + dy and Sparse.root($parents, rule.left) != Sparse.root($parents, rule.right) {
				return General
			}
		}
		Projected(result)
	}
}

## Use `remove` to separate overlapping boxes in an existing placement.
## Pass the center and size of each box in the same order.
Overlap :: {}.{

	## Move centers so the boxes clear the requested gap. The result
	## follows input order. A missing size means a zero-size point, so
	## a waypoint on the edge of a box expanded by the gap stays put.
	## A negative or non-finite gap means zero.
	##
	## The two passes preserve relative order along the axis that
	## separates each pair. When coordinates tie, the smaller index
	## comes first.
	##
	## 1. For each overlapping pair, compare how far the boxes must
	##    move to separate horizontally or vertically. Separate them
	##    horizontally if that needs less movement or the amounts tie.
	## 2. Separate every pair still too close horizontally by moving
	##    centers vertically. A pair that starts far enough apart can
	##    still move when another box pushes against it.
	##
	## An overlap of at most `1e-9` units counts as resolved. If all
	## boxes already clear the gap, their centers stay unchanged.
	##
	## Boxes at one point can usually separate in linear time when
	## they share a shorter side, such as labels of the same height.
	## For a few repeating sizes, each axis can often skip most
	## pairs even when some boxes move horizontally and others
	## move vertically.
	## When the largest dimensions still leave enough room for every
	## pair, ordered rows take linear time and other arrangements take
	## at most O(n log n). With mixed sizes a sorted scan narrows the
	## pairs to check. Disjoint pairs can move independently. A narrow
	## column can often move in one pass when the input follows it
	## from top to bottom. A grid with small groups of overlaps can
	## often skip distant rows. Crowded rows or columns can still
	## require quadratic work and additional passes.
	remove : List({ x : F64, y : F64 }), List({ width : F64, height : F64 }), F64 -> List({ x : F64, y : F64 })
	remove = |positions, sizes, gap| {
		safe_gap = if F64.is_finite(gap) and gap > 0 {
			gap
		} else {
			0.0
		}
		tolerance = 0.000000001
		match Pileup.project(positions, sizes, safe_gap, tolerance) {
			Projected(result) => return result
			Horizontal(partial) => {
				match Pileup.columns(partial, sizes, safe_gap, tolerance) {
					Projected(result) => return result
					General => return Nearby.finish(partial, sizes, safe_gap, tolerance)
				}
			}
			General => {}
		}
		if Separated.check(positions, sizes, safe_gap) {
			return positions
		}
		# Scattered equal boxes benefit from checking both axes before
		# either one-dimensional window accumulates many candidates.
		if positions.len() >= 16 and positions.len() == sizes.len() {
			s = sizes.first() ?? crash "aligned boxes"
			first_x = (positions.first() ?? crash "nonempty drawing").x
			if sizes.all(|box| box == s) and positions.any(|p| (p.x - first_x).abs() >= s.width + safe_gap) {
				match Sparse.project(positions, sizes, safe_gap, tolerance, True) {
					Projected(result) => return result
					General => {}
				}
			}
		}
		first = match Nearby.rules(positions, sizes, safe_gap, tolerance, First) {
			Found(pass) => pass
			Projected(result) => return result
		}
		x_rules = first.rules
		if x_rules.is_empty() and !first.violated {
			return positions
		}
		with_x = Nearby.project_x(positions, x_rules)

		if !first.column.is_empty() {
			match Nearby.isolated(with_x, sizes, first.column, safe_gap, tolerance) {
				Projected(result) => return result
				General => {}
			}
			if x_rules.is_empty() {
				match Nearby.ordered(with_x, sizes, safe_gap, tolerance) {
					Projected(result) => return result
					General => {}
				}
			}
			match Nearby.groups(with_x, sizes, first.column, safe_gap, tolerance) {
				Projected(result) => return result
				General => {}
			}
		}
		Nearby.finish(with_x, sizes, safe_gap, tolerance)
	}
}

## Two overlapping equal squares separate along x to exactly touching plus
## the gap, splitting the movement symmetrically: centers 4 apart with
## 10-wide boxes and gap 2 need 12, so each moves 4 and order is preserved.
expect Overlap.remove(
	[{ x: 0, y: 0 }, { x: 4, y: 0 }],
	[{ width: 10, height: 10 }, { width: 10, height: 10 }],
	2,
) == [{ x: 0 - 4, y: 0 }, { x: 8, y: 0 }]

## Already-separated input is returned exactly unchanged, bit for bit.
expect Overlap.remove(
	[{ x: 0, y: 0 }, { x: 100, y: 0.5 }, { x: 3, y: 40 }],
	[{ width: 10, height: 10 }, { width: 10, height: 10 }, { width: 10, height: 10 }],
	2,
) == [{ x: 0, y: 0 }, { x: 100, y: 0.5 }, { x: 3, y: 40 }]

## A zero-size waypoint exactly on a box's gap-expanded edge is touching,
## not overlapping, so nothing moves.
expect Overlap.remove(
	[{ x: 0, y: 0 }, { x: 5, y: 0 }],
	[{ width: 10, height: 10 }, { width: 0, height: 0 }],
	0,
) == [{ x: 0, y: 0 }, { x: 5, y: 0 }]

## A vertically-overlapping pair separates on y when y needs the smaller
## movement, leaving x untouched.
expect Overlap.remove(
	[{ x: 0, y: 0 }, { x: 2, y: 8 }],
	[{ width: 10, height: 10 }, { width: 10, height: 10 }],
	0,
) == [{ x: 0, y: 0 - 1 }, { x: 2, y: 9 }]

## A three-node pileup at one point resolves with no remaining overlaps and
## deterministic order by index, and the result is stable across calls.
expect {
	positions = [{ x: 0, y: 0 }, { x: 0, y: 0 }, { x: 0, y: 0 }]
	sizes = [{ width: 8, height: 8 }, { width: 8, height: 8 }, { width: 8, height: 8 }]
	result = Overlap.remove(positions, sizes, 0)
	separated = result.fold_with_index(
		True,
		|ok_outer, a, i| result.fold_with_index(
			ok_outer,
			|ok, b, j| if j <= i {
				ok
			} else {
				clear_x = (b.x - a.x).abs() >= 8 - 0.000000001
				clear_y = (b.y - a.y).abs() >= 8 - 0.000000001
				ok and (clear_x or clear_y)
			},
		),
	)
	x0 = (result.get(0) ?? { x: 0, y: 0 }).x
	x1 = (result.get(1) ?? { x: 0, y: 0 }).x
	x2 = (result.get(2) ?? { x: 0, y: 0 }).x
	separated and x0 < x1 and x1 < x2 and result == Overlap.remove(positions, sizes, 0)
}

## Heterogeneous sizes: a big box overlapped by two small ones resolves with
## no remaining overlaps, deterministically.
expect {
	positions = [{ x: 0, y: 0 }, { x: 8, y: 1 }, { x: 1, y: 8 }]
	sizes = [{ width: 20, height: 20 }, { width: 4, height: 4 }, { width: 4, height: 4 }]
	result = Overlap.remove(positions, sizes, 0)
	separated = result.fold_with_index(
		True,
		|ok_outer, a, i| result.fold_with_index(
			ok_outer,
			|ok, b, j| if j <= i {
				ok
			} else {
				size_a = sizes.get(i) ?? { width: 0.0, height: 0.0 }
				size_b = sizes.get(j) ?? { width: 0.0, height: 0.0 }
				need_x = (size_a.width + size_b.width) / 2
				need_y = (size_a.height + size_b.height) / 2
				clear_x = (b.x - a.x).abs() >= need_x - 0.000000001
				clear_y = (b.y - a.y).abs() >= need_y - 0.000000001
				ok and (clear_x or clear_y)
			},
		),
	)
	separated and result == Overlap.remove(positions, sizes, 0)
}

## Idempotence: removing overlaps from an already-cleaned placement changes
## nothing.
expect {
	positions = [{ x: 0, y: 0 }, { x: 3, y: 1 }, { x: 10, y: 10 }, { x: 11, y: 12 }, { x: 6, y: 0.5 }]
	sizes = List.repeat({ width: 6, height: 4 }, 5)
	once = Overlap.remove(positions, sizes, 1)
	Overlap.remove(once, sizes, 1) == once
}

## Relative order is preserved: for every initially-overlapping pair, the
## node with the smaller coordinate on the pair's separating axis (the axis
## needing less movement) keeps the smaller coordinate afterward, and every
## pair ends clear of the gap within 1e-9.
expect {
	positions = [{ x: 0, y: 0 }, { x: 3, y: 1 }, { x: 10, y: 10 }, { x: 11, y: 12 }, { x: 6, y: 0.5 }]
	sizes = List.repeat({ width: 6, height: 4 }, 5)
	result = Overlap.remove(positions, sizes, 1)
	check = positions.fold_with_index(
		True,
		|ok_outer, a, i| positions.fold_with_index(
			ok_outer,
			|ok, b, j| if j <= i {
				ok
			} else {
				need_x = 7.0
				need_y = 5.0
				overlap_x = need_x - (b.x - a.x).abs()
				overlap_y = need_y - (b.y - a.y).abs()
				out_a = result.get(i) ?? { x: 0, y: 0 }
				out_b = result.get(j) ?? { x: 0, y: 0 }
				clear = (out_b.x - out_a.x).abs() >= need_x - 0.000000001
					or (out_b.y - out_a.y).abs() >= need_y - 0.000000001
				order = if overlap_x > 0 and overlap_y > 0 {
					if overlap_x <= overlap_y {
						if a.x <= b.x {
							out_a.x < out_b.x
						} else {
							out_b.x < out_a.x
						}
					} else {
						if a.y <= b.y {
							out_a.y < out_b.y
						} else {
							out_b.y < out_a.y
						}
					}
				} else {
					True
				}
				ok and clear and order
			},
		),
	)
	check
}

## The gap parameter is respected: boxes clear each other by the full gap.
expect Overlap.remove(
	[{ x: 0, y: 0 }, { x: 4, y: 0 }],
	[{ width: 10, height: 10 }, { width: 10, height: 10 }],
	3,
) == [{ x: 0 - 4.5, y: 0 }, { x: 8.5, y: 0 }]

## A negative, infinite, or NaN gap behaves as a gap of 0.
expect {
	positions = [{ x: 0, y: 0 }, { x: 4, y: 0 }]
	sizes = [{ width: 10, height: 10 }, { width: 10, height: 10 }]
	base = Overlap.remove(positions, sizes, 0)
	huge = 10000000000.0
	h2 = huge * huge
	h4 = h2 * h2
	h8 = h4 * h4
	h16 = h8 * h8
	inf = h16 * h16
	nan = inf - inf
	Overlap.remove(positions, sizes, 0 - 5) == base
		and Overlap.remove(positions, sizes, inf) == base
		and Overlap.remove(positions, sizes, nan) == base
}

## Empty input gives an empty result.
expect Overlap.remove([], [], 5) == []

## fuzz regression: a mixed box-and-waypoint pileup with a positive gap must
## leave every pair separated, including coincident zero-size waypoints.
expect {
	positions = [{ x: 0 - 10.0, y: 5.0 }, { x: 0 - 17.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }]
	sizes = [{ width: 10, height: 10 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }]
	result = Overlap.remove(positions, sizes, 6)
	result.fold_with_index(
		True,
		|outer, a, i| result.fold_with_index(
			outer,
			|ok, b, j| if j <= i {
				ok
			} else {
				sa = sizes.get(i) ?? { width: 0, height: 0 }
				sb = sizes.get(j) ?? { width: 0, height: 0 }
				ok and ((b.x - a.x).abs() >= (sa.width + sb.width) / 2 + 6 - 0.000000001 or (b.y - a.y).abs() >= (sa.height + sb.height) / 2 + 6 - 0.000000001)
			},
		),
	)
}

## fuzz regression: boxes whose vertical requirements already hold, two of
## them touching after round-off, must come back unchanged by a second pass.
## The projection used to run on requirements that held, and its exact block
## merge moved boxes by about 1e-15 each time.
expect {
	positions = [{ x: 6, y: 6 }, { x: 6, y: 15 }, { x: 6, y: 6 }, { x: 6, y: 6 }, { x: 6, y: 15 }]
	sizes = [{ width: 6, height: 3 }, { width: 6, height: 6 }, { width: 6, height: 6 }, { width: 6, height: 6 }, { width: 0, height: 0 }]
	result = Overlap.remove(positions, sizes, 5)
	Overlap.remove(result, sizes, 5) == result
}

## fuzz regression: a redundant transitive vertical requirement inside a rigid
## block can stay violated after projection. The sweep in the original vertical
## order must still separate every pair, here boxes 0 and 1 by 14.5.
expect {
	positions = [{ x: 0 - 9.0, y: 0 - 9.0 }, { x: 0 - 9.0, y: 0 - 9.0 }, { x: 0 - 6.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }, { x: 0 - 20.0, y: 0 - 20.0 }]
	sizes = [{ width: 4, height: 4 }, { width: 11, height: 9 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }, { width: 0, height: 0 }]
	result = Overlap.remove(positions, sizes, 8)
	result.fold_with_index(
		True,
		|outer, a, i| result.fold_with_index(
			outer,
			|ok, b, j| if j <= i {
				ok
			} else {
				sa = sizes.get(i) ?? { width: 0, height: 0 }
				sb = sizes.get(j) ?? { width: 0, height: 0 }
				ok and ((b.x - a.x).abs() >= (sa.width + sb.width) / 2 + 8 - 0.000000001 or (b.y - a.y).abs() >= (sa.height + sb.height) / 2 + 8 - 0.000000001)
			},
		),
	)
}

## A position without a matching size is a zero-size point: strictly inside
## another box it still gets pushed clear, with spacing measured from its
## point extent.
expect Overlap.remove(
	[{ x: 0, y: 0 }, { x: 1, y: 0 }],
	[{ width: 10, height: 10 }],
	0,
) == [{ x: 0 - 2, y: 0 }, { x: 3, y: 0 }]

## fuzz regression: a dense coincident pileup beside a thin box — five
## zero-size points stacked at one spot, a sixth beside them, and a
## zero-width height-11 box, all needing a gap of 7 — must come back with
## every pair clear on at least one axis. The former bounded-rounds scheme
## exhausted its cap on this input and returned coincident points.
expect {
	positions = [
		{ x: 5, y: 0 - 1.0 },
		{ x: 0 - 19.0, y: 0 - 20.0 },
		{ x: 0 - 20.0, y: 0 - 20.0 },
		{ x: 0 - 20.0, y: 0 - 20.0 },
		{ x: 0 - 20.0, y: 0 - 20.0 },
		{ x: 0 - 20.0, y: 0 - 20.0 },
		{ x: 0 - 20.0, y: 0 - 20.0 },
	]
	sizes = [
		{ width: 0, height: 11 },
		{ width: 0, height: 0 },
		{ width: 0, height: 0 },
		{ width: 0, height: 0 },
		{ width: 0, height: 0 },
		{ width: 0, height: 0 },
		{ width: 0, height: 0 },
	]
	result = Overlap.remove(positions, sizes, 7)
	result.fold_with_index(
		True,
		|ok_outer, a, i| result.fold_with_index(
			ok_outer,
			|ok, b, j| if j <= i {
				ok
			} else {
				size_a = sizes.get(i) ?? { width: 0.0, height: 0.0 }
				size_b = sizes.get(j) ?? { width: 0.0, height: 0.0 }
				clear_x = (b.x - a.x).abs() >= (size_a.width + size_b.width) / 2 + 7 - 0.000000001
				clear_y = (b.y - a.y).abs() >= (size_a.height + size_b.height) / 2 + 7 - 0.000000001
				ok and (clear_x or clear_y)
			},
		),
	)
		and Overlap.remove(result, sizes, 7) == result
}

## The dense solver is the bit-level reference, including repeated
## fractional additions, ties on x and the final vertical sweep.
expect {
	var $same = True
	for n in [2.U64, 3, 8, 17] {
		for step in [0.1.F64, 2.125, 4] {
			desired = -3.73
			points = List.repeat({ x: desired, y: desired }, n)
			var $rules = []
			for i in 0..<n {
				for j in (i + 1)..<n {
					$rules = $rules.append({ left: i, right: j, gap: step })
				}
			}
			projected = Solver.project(List.repeat({ position: desired, weight: 1 }, n), $rules)
			xs = Overlap.remove(points, List.repeat({ width: step, height: step }, n), -1)
			ys = Overlap.remove(points, List.repeat({ width: step + 1, height: step }, n), F64.infinity)
			var $swept = []
			for i in 0..<n {
				value = projected.get(i) ?? crash "missing projection"
				y = $swept.fold(value, |best, prev| best.max(prev + step))
				$swept = $swept.append(y)
				x_point = xs.get(i) ?? crash "missing x"
				y_point = ys.get(i) ?? crash "missing y"
				$same = $same and x_point.x.to_bits() == value.to_bits() and y_point.y.to_bits() == y.to_bits()
					and x_point.y == desired and y_point.x == desired
			}
		}
	}
	$same
}

expect {
	points = List.repeat({ x: 1.25, y: -2.75 }, 6)
	Overlap.remove(points, List.repeat({ width: 0, height: 8 }, 6), 0) == points
		and Overlap.remove(points, List.repeat({ width: 8, height: 1e-9 }, 6), F64.nan) == points
}

## Two interleaved piles move on different axes. Compare the bits
## with the projection of every pair, including the vertical sweep.
expect {
	ids = List.repeat(0, 32).map_with_index(|_, i| i)
	points = ids.map(|i| { x: (i % 2).to_f64() * 512, y: -3.73.F64 })
	short = |i| 12.F64 + (32 - i).to_f64() / 17
	sizes = ids.map(
		|i| if i % 2 == 0 {
			{ width: short(i), height: 24 }
		} else {
			{ width: 24 + (i % 5).to_f64(), height: short(i) }
		},
	)
	var $xs = []
	var $ys = []
	for i in ids {
		for j in (i + 1)..<ids.len() {
			if i % 2 == j % 2 {
				rule = { left: i, right: j, gap: (short(i) + short(j)) / 2 + 0.1 }
				if i % 2 == 0 {
					$xs = $xs.append(rule)
				} else {
					$ys = $ys.append(rule)
				}
			}
		}
	}
	expected = Nearby.vertical(Nearby.project_x(points, $xs), $ys, ids)
	bits = |ps| ps.map(|p| { x: p.x.to_bits(), y: p.y.to_bits() })
	Pileup.groups(points, sizes, 0.1, 1e-9) == Projected(expected)
		and bits(Overlap.remove(points, sizes, 0.1)) == bits(expected)
}

## Initially separate piles can touch after the first projection.
expect {
	points = List.repeat([{ x: 0, y: 1 }, { x: 12, y: 1 }], 8).join()
	sizes = List.repeat({ width: 4, height: 5 }, points.len())
	Pileup.groups(points, sizes, 0, 1e-9) == General
}

## A large later box can join first. Compare the result bit for bit
## with projection of every rule, including the final vertical sweep
## after horizontal merges. Equal sides break ties horizontally.
expect {
	n = 37.U64
	ids = List.repeat(0, n).map_with_index(|_, i| i)
	points = List.repeat({ x: -3.73.F64, y: -3.73.F64 }, n)
	bits = |ps| ps.map(|p| { x: p.x.to_bits(), y: p.y.to_bits() })
	[True, False].all(
		|increasing| {
			size = |i| if increasing {
				12 + i.to_f64() / 37
			} else {
				12 + (i % 7).to_f64()
			}
			var $rules = []
			for i in ids {
				for j in (i + 1)..<n {
					$rules = $rules.append({ left: i, right: j, gap: (size(i) + size(j)) / 2 + 0.1 })
				}
			}
			wide = ids.map(|i| { width: size(i) + 1, height: size(i) })
			square = ids.map(|i| { width: size(i), height: size(i) })
			expected_y = Nearby.vertical(points, $rules, ids)
			expected_x = Nearby.project_x(points, $rules)
			Pileup.project(points, wide, 0.1, 1e-9) == Projected(expected_y)
				and Pileup.project(points, square, 0.1, 1e-9) == Horizontal(expected_x)
				and bits(Overlap.remove(points, wide, 0.1)) == bits(expected_y)
				and bits(Overlap.remove(points, square, 0.1)) == bits(Nearby.finish(expected_x, square, 0.1, 1e-9))
		},
	)
}

## A skipped singleton can grow a block of its own before
## joining the main block. Compare the indexed merges with
## every pair in source order on both axes. Decimal sizes and
## gaps require rounding each shift separately for each member.
expect {
	n = 48.U64
	ids = List.repeat(0, n).map_with_index(|_, i| i)
	center = { x: -3.73.F64, y: -3.73.F64 }
	points = List.repeat(center, n)
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	[First, Last, Repeated, Saw, Shuffled, Decimal, DecimalGap].all(
		|order| {
			size = |i| match order {
				First => if i == 0 {
					100000.F64
				} else {
					12
				}
				Last => if i + 1 == n {
					100000
				} else {
					12
				}
				Repeated => 1 + (i % 19).to_f64()
				Saw => 1 + (i % 31).to_f64()
				Shuffled => 1 + ((37 * i) % 137).to_f64()
				Decimal => 1 + (i % 137).to_f64() / 10
				DecimalGap => 1 + (i % 137).to_f64()
			}
			gap = if order == DecimalGap {
				0.1.F64
			} else {
				1.F64
			}
			var $rules = []
			for i in ids {
				for j in (i + 1)..<n {
					$rules = $rules.append({ left: i, right: j, gap: (size(i) + size(j)) / 2 + gap })
				}
			}
			wide = ids.map(|i| { width: 1000000.F64, height: size(i) })
			tall = ids.map(|i| { width: size(i), height: 1000000.F64 })
			expected_y = Nearby.vertical(points, $rules, ids)
			expected_x = Nearby.project_x(points, $rules)
			final = Nearby.finish(expected_x, tall, gap, 1e-9)
			Pileup.indexed(center, wide, gap, 100001, False) == Projected(expected_y)
				and (order != First or Pileup.prefix(center, wide, gap, 1e-9, 100001, False) == Projected(expected_y))
				and Pileup.indexed(center, tall, gap, 100001, True) == Horizontal(expected_x)
				and bits(Overlap.remove(points, wide, gap)) == bits(expected_y)
				and (order != Last or Pileup.columns(expected_x, tall, gap, 1e-9) == Projected(final))
				and bits(Overlap.remove(points, tall, gap)) == bits(final)
		},
	)
}

## At very different scales, rounding the gap to a large box
## can exceed the gain from going through its tiny neighbor.
## Leave the final sweep to the full set of rules.
expect {
	center = { x: 0.F64, y: 0.F64 }
	sizes = List.repeat({ width: 200000000.F64, height: 1.1e-9.F64 }, 16)
		.append({ width: 200000000, height: 100000000 })
	Pileup.indexed(center, sizes, 0, 100000000, False) == General
}

## Mixed sizes can put a box on the left of a growing block.
## Compare both passes with every pair, including ties and a
## fractional gap where shifting a block can round each offset.
expect {
	n = 48.U64
	ids = List.repeat(0, n).map_with_index(|_, i| i)
	points = List.repeat({ x: -3.73.F64, y: 1.6.F64 }, n)
	bits = |ps| ps.map(|p| { x: p.x.to_bits(), y: p.y.to_bits() })
	[Alternating, Repeated(7.U64), Repeated(9)].all(
		|shape| {
			sizes = ids.map(
				|i| match shape {
					Repeated(count) => { width: 12.F64 + (i % count).to_f64(), height: 12.F64 + (count - 1 - i % count).to_f64() }
					Alternating => if i % 2 == 0 {
						{ width: 12, height: 18 }
					} else {
						{ width: 24, height: 12 }
					}
				},
			)
			[1.F64, 0.1].all(
				|gap| {
					size = |i| sizes.get(i) ?? crash "size"
					dx = |i, j| (size(i).width + size(j).width) / 2 + gap
					dy = |i, j| (size(i).height + size(j).height) / 2 + gap
					var $xs = []
					for i in ids {
						for j in (i + 1)..<n {
							if dx(i, j) <= dy(i, j) {
								$xs = $xs.append({ left: i, right: j, gap: dx(i, j) })
							}
						}
					}
					with_x = Nearby.project_x(points, $xs)
					x = |i| (with_x.get(i) ?? crash "center").x
					var $ys = []
					for i in ids {
						for j in (i + 1)..<n {
							if (x(i) - x(j)).abs() < dx(i, j) - 1e-9 {
								$ys = $ys.append({ left: i, right: j, gap: dy(i, j) })
							}
						}
					}
					expected = Nearby.vertical(with_x, $ys, ids)
					fast = match Pileup.project(points, sizes, gap, 1e-9) {
						Horizontal(partial) => shape != Alternating and bits(partial) == bits(with_x)
						Projected(result) => bits(result) == bits(expected)
						General => False
					}
					fast and bits(Overlap.remove(points, sizes, gap)) == bits(expected)
				},
			)
		},
	)
}

## The same sizes can justify the pair table for a long pile
## while exceeding its storage budget for a short one.
expect {
	center = { x: 0.F64, y: 0.F64 }
	points = List.repeat(center, 128)
	sizes = points.map_with_index(|_, i| { width: 12 + (i % 17).to_f64(), height: 28 - (i % 17).to_f64() })
	match Pileup.build_queues(center, points, sizes, 1, 1e-9, True) {
		Ready(q) => {
			short = Pileup.build_queues(center, points.take_first(64), sizes.take_first(64), 1, 1e-9, True)
			q.heads.len() == 17
				and Pileup.merge(q, 0) != General
				and Pileup.merge({ ..q, probes: 1 }, 0) == General
				and short == General
		}
		General => False
	}
}

## The first pair to merge can leave an independent pair that
## merges before reaching the growing block. Use ordinary projection.
expect {
	heights = [6.F64, 3, 6, 3, 0, 2, 4, 3, 3, 6, 6, 2, 3, 2, 4, 1]
	sizes = heights.map(|h| { width: 12 + h, height: 18 - h })
	points = List.repeat({ x: 0, y: 0 }, sizes.len())
	Pileup.project(points, sizes, 1, 1e-9) == General
}

## A singleton outside the growing block can begin a second block.
## Near ties can round to equality, which selects the horizontal axis.
expect {
	points = List.repeat({ x: 0, y: 0 }, 8)
	sizes = List.repeat({ width: 1.0e6, height: 12.F64 }, 7).append({ width: 1.0e6, height: 100000 })
	ties = [{ width: 10.F64, height: 9.999999999999998 }, { width: 11, height: 10.999999999999998 }]
	Pileup.project(points, sizes, 1, 1e-9) == General
		and Pileup.project(points.take_first(2), ties, 1e10, 1e-9) == General
}

## Shuffled rows, touching edges and equal keys use the strip sweep.
## A collision can span adjacent strips, including the final strip.
expect {
	points = [{ x: 8, y: 2 }, { x: 0, y: 0 }, { x: 4, y: 2 }, { x: 0, y: 2 }, { x: 8, y: 0 }, { x: 4, y: 0 }]
	sizes = List.repeat({ width: 3, height: 1 }, points.len())
	crossing = [{ x: 0, y: 50 }, { x: 3, y: 0 }, { x: 4, y: 1 }]
	Separated.check(points, sizes, 1)
		and Overlap.remove(points, sizes, 1) == points
		and !Separated.check(crossing, sizes, 1)
		and Overlap.remove(crossing, sizes, 1) != crossing
}

## A single wide box may defeat the bound without requiring movement.
expect {
	points = [{ x: 8, y: 1 }, { x: -2, y: 1 }, { x: -4, y: 1 }]
	sizes = [{ width: 10, height: 1 }, { width: 2, height: 1 }, { width: 2, height: 1 }]
	!Separated.check(points, sizes, 0) and Overlap.remove(points, sizes, 0) == points
}

## The wider box must find a narrow neighbor outside that neighbor's
## own search radius on either side. The other pair moves vertically.
expect {
	points = [{ x: 14, y: 0 }, { x: 80, y: 8 }, { x: 0, y: 0 }, { x: 80, y: 0 }, { x: 146, y: 0 }, { x: 160, y: 0 }]
	sizes = [{ width: 4, height: 20 }, { width: 10, height: 10 }, { width: 28, height: 20 }, { width: 10, height: 10 }, { width: 4, height: 20 }, { width: 28, height: 20 }]
	Overlap.remove(points, sizes, 0) == [{ x: 15, y: 0 }, { x: 80, y: 9 }, { x: -1, y: 0 }, { x: 80, y: -1 }, { x: 145, y: 0 }, { x: 161, y: 0 }]
}

## In a column of well separated pairs, the full set of rules gives
## the same bits as independent merges, including the final sweep.
expect {
	ys = [0.13.F64, 0.16, 1.2, 1.2, 2.8, 2.94]
	points = ys.map(|y| { x: 0, y })
	sizes = List.repeat({ width: 1, height: 0.1 }, ys.len())
	gap = 0.025
	var $rules = []
	for i in 0..<ys.len() {
		for j in (i + 1)..<ys.len() {
			$rules = $rules.append({ left: i, right: j, gap: 0.1 + gap })
		}
	}
	solved = Solver.project(ys.map(|y| { position: y, weight: 1 }), $rules)
	var $swept = []
	for value in solved {
		$swept = $swept.append($swept.fold(value, |y, above| y.max(above + (0.1 + gap))))
	}
	bits = |ps| ps.map(|p| p.y.to_bits())
	expected = $swept.map(|y| y.to_bits())

	# The tied centers still separate in input order when reversed.
	bits(Overlap.remove(points, sizes, gap)) == expected
		and bits(Overlap.remove(points.rev(), sizes, gap)) == expected.rev().swap(2, 3)?
}

## The first pair's movement would collide with the next box. Its
## projection cannot be accepted independently.
expect {
	points = [{ x: 0, y: 0 }, { x: 0, y: 4 }, { x: 0, y: 14 }]
	sizes = List.repeat({ width: 20, height: 10 }, 3)
	Overlap.remove(points, sizes, 0) == [{ x: 0, y: -4 }, { x: 0, y: 6 }, { x: 0, y: 16 }]
}

## After the first pair moves apart horizontally, its vertical rule
## disappears. The other pair resolves vertically in the same column.
expect {
	points = [{ x: 0, y: 0 }, { x: 6, y: 1 }, { x: 0, y: 64 }, { x: 6, y: 74 }]
	sizes = List.repeat([{ width: 12, height: 16 }, { width: 18, height: 16 }], 2).join_map(|pair| pair)
	Overlap.remove(points, sizes, 1) == [{ x: -5, y: 0 }, { x: 11, y: 1 }, { x: 0, y: 60.5 }, { x: 6, y: 77.5 }]
}

## A narrow column can merge a prefix of four unequal boxes even
## when the first box overlaps the third. Source order breaks ties.
expect {
	points = [0.U64, 1, 2, 3].map(|i| { x: (i % 2).to_f64() * 3, y: i.to_f64() * 7 })
	sizes = [14.F64, 16, 18, 14].map(|height| { width: 24.F64, height })
	Overlap.remove(points, sizes, 1).map(|p| p.y) == [-14.75, 1.25, 19.25, 36.25]
}

## A short box can clear its predecessor while the next, taller box
## needs more room. Do not discard a rule just because it skips a row.
expect {
	points = [0.F64, 10, 11].map(|y| { x: 0.F64, y })
	sizes = [2.F64, 2, 24].map(|height| { width: 40.F64, height })
	match Nearby.ordered(points, sizes, 0, 0.000000001) {
		General => True
		Projected(_) => False
	}
}

## Cluster separation must hold during projection, even when the
## desired centers of two groups are more than one box height apart.
expect {
	points = [0.F64, 1, 2, 13, 14, 15].map(|y| { x: 0.F64, y })
	sizes = List.repeat({ width: 20.F64, height: 10.F64 }, 6)
	order = [0.U64, 1, 2, 3, 4, 5]
	match Nearby.groups(points, sizes, order, 0, 0.000000001) {
		General => True
		Projected(_) => False
	}
}

## Decimal spacing and mixed heights still permit separate groups.
## Interleave their indices and compare against every vertical rule.
expect {
	rows = List.repeat(0, 32).map_with_index(|_, i| i * 13 % 32)
	points = rows.map(|r| { x: (r % 3).to_f64() * 15, y: (r // 8).to_f64() * 260 + (r % 8).to_f64() * 10.1 })
	sizes = rows.map(|r| { width: 24.F64, height: 14.F64 + (r % 3).to_f64() * 2 })
	order = RouteSort.by_value(points.map(|p| p.y))
	height = |i| (sizes.get(i) ?? crash "group size").height
	x = |i| (points.get(i) ?? crash "group point").x
	var $rules = []
	for k in 0..<order.len() {
		i = order.get(k) ?? crash "group rank"
		for j in order.drop_first(k + 1) {
			if (x(j) - x(i)).abs() < 25 - 1e-9 {
				$rules = $rules.append({ left: i, right: j, gap: (height(i) + height(j)) / 2 + 1 })
			}
		}
	}
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	expected = bits(Nearby.vertical(points, $rules, order))
	match Nearby.groups(points, sizes, order, 1, 1e-9) {
		Projected(result) => bits(result) == expected and bits(Overlap.remove(points, sizes, 1)) == expected
		General => False
	}
}

## Four heights separate the two nearest centers in each column.
## The means give enough space to separate the groups independently.
expect {
	points = [0.F64, 80].join_map(|x| [0.F64, 1, 2, 3, 67, 68, 69, 70].map(|y| { x, y }))
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, 16)
	[points, points.rev()].all(
		|input| {
			order = RouteSort.by_value(input.map(|p| p.y))
			var $rules = []
			for k in 0..<order.len() {
				i = order.get(k) ?? crash "column index"
				for j in order.drop_first(k + 1) {
					if i // 8 == j // 8 {
						$rules = $rules.append({ left: i, right: j, gap: 16.F64 })
					}
				}
			}
			expected = Nearby.vertical(input, $rules, order)
			Sparse.project(input, sizes, 0, 1e-9, True) == Projected(expected)
		},
	)
}

## Each column contains two groups of four boxes. At five heights
## apart they can move independently. Three heights leave too little
## room for the two inner boxes, so retain the cross-group rules.
expect {
	make = |distance| [0.F64, 80].join_map(|x| [0.F64, distance].join_map(|y| List.repeat({ x, y }, 4)))
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, 16)
	match (Sparse.project(make(80), sizes, 0, 0.000000001, True), Sparse.project(make(48), sizes, 0, 0.000000001, True)) {
		(Projected(result), General) => result.map(|p| p.y) == List.repeat([-24.F64, -8, 8, 24, 56, 72, 88, 104], 2).join_map(|ys| ys)
		_ => False
	}
}

## The first pair moves on x, the second on y. Both passes must
## preserve source order even when the entire drawing is reversed.
expect {
	points = [{ x: 0, y: 0 }, { x: 6, y: 1 }, { x: 64, y: 0 }, { x: 70, y: 10 }]
	sizes = List.repeat([{ width: 12, height: 16 }, { width: 18, height: 16 }], 2).join()
	expected = [{ x: -5, y: 0 }, { x: 11, y: 1 }, { x: 64, y: -3.5 }, { x: 70, y: 13.5 }]
	Overlap.remove(points, sizes, 1) == expected and Overlap.remove(points.rev(), sizes.rev(), 1) == expected.rev()
}

## The vertical sweep includes an already satisfied pair. A shared
## end, even on the last rule, requires the general projection.
expect {
	points = [{ x: 3, y: -1.4 }, { x: 3, y: 2.5 }, { x: 1, y: 9.2 }, { x: 1, y: 9.2 }, { x: 0, y: 10 }, { x: 0, y: 12 }]
	rules = [{ left: 2, right: 3, gap: 2.9 }, { left: 0, right: 1, gap: 3.1 }]
	reference = Nearby.vertical(points, rules, [0, 1, 2, 3, 4, 5])
	to_bits = |ps| ps.map(|p| { x: p.x.to_bits(), y: p.y.to_bits() })
	match Nearby.disjoint(points, rules, False) {
		Projected(result) => to_bits(reference) == to_bits(result)
			and Nearby.disjoint(points, rules.append({ left: 3, right: 4, gap: 4 }), False) == General
		General => False
	}
}

## Reuse the strip IDs of a repeated row, including a partial last
## row. A single mismatch requires sorting the full set of centers.
expect {
	strips = |xs| Separated.partition(xs.map(|x| { x, y: 0.F64 }), 4)
	strips([0, 3, 6, 0, 3, 6, 0]) == { ids: [1, 1, 2, 1, 1, 2, 1], count: 2 }
		and strips([0, 3, 6, 0, 3, 6, 12]) == { ids: [1, 1, 2, 1, 1, 2, 3], count: 3 }
}

## A distant center stretches x beyond the full column height.
## The first two boxes push the third box, then the movement stops.
expect {
	ids = List.repeat(0, 33).map_with_index(|_, i| i)
	points = ids.map(|i| { x: 0.F64, y: i.to_f64() * 17 }).set(0, { x: 0, y: 4 })?.set(32, { x: 2000, y: 544 })?
	sizes = ids.map(|i| { width: 16.F64, height: 12.F64 + (i % 2).to_f64() * 6 })
	rules = [{ left: 0, right: 1, gap: 16 }, { left: 0, right: 2, gap: 13 }, { left: 1, right: 2, gap: 16 }]
	expected = Nearby.vertical(points, rules, ids)
	row = points.map(|p| { x: p.y, y: p.x })
	rotated = sizes.map(|s| { width: s.height, height: s.width })
	# In the row, the first move leaves the second and third
	# centers too close on x. They separate on the vertical pass.
	shifted = row.set(0, { x: 2.5, y: 0 })?.set(1, { x: 18.5, y: -8.5 })?.set(2, { x: 34, y: 8.5 })?
	Overlap.remove(points, sizes, 1) == expected and Overlap.remove(row, rotated, 1) == shifted
}

## A box that sits beside the column cannot push its neighbors on y.
expect {
	points = [{ x: 0, y: 0 }, { x: 60, y: 4 }, { x: 0, y: 6 }]
	sizes = List.repeat({ width: 16, height: 8 }, 3)
	Nearby.ordered(points, sizes, 0, 1e-9) == General
		and Overlap.remove(points, sizes, 0) == [{ x: 0, y: -1 }, { x: 60, y: 4 }, { x: 0, y: 7 }]
}

## Compare the bounded sweep to every same-column rule. Two columns
## allow small fractional groups. Five require a wider search.
expect {
	ids = List.repeat(0, 26).map_with_index(|_, i| i)
	sizes = ids.map(|i| { width: 24.F64 + (i % 2).to_f64(), height: 16.2.F64 + (i % 3).to_f64() / 4 })
	[2.U64, 5].all(
		|columns| {
			points = ids.map(
				|i| {
					x: (i % columns).to_f64() * 64,
					y: if i == columns {
						8.F64
					} else {
						(i // columns).to_f64() * 64
					},
				},
			)
			var $rules = []
			for i in ids {
				for j in (i + 1)..<ids.len() {
					if i % columns == j % columns {
						a = sizes.get(i) ?? crash "source"
						b = sizes.get(j) ?? crash "target"
						$rules = $rules.append({ left: i, right: j, gap: (a.height + b.height) / 2 + 1 })
					}
				}
			}
			expected = Nearby.vertical(points, $rules, ids)
			Sparse.project(points, sizes, 1, 1e-9, True) == Projected(expected)
				and Overlap.remove(points, sizes, 1) == expected
		},
	)
}

## An overlap across a bucket boundary must keep its vertical rule.
## When the columns are too far apart to index directly, the same
## pair still moves by the same amount.
expect {
	points = List.repeat(0, 20).map_with_index(|_, i| { x: 0.F64, y: i.to_f64() * 64 })
	near = points.set(3, { x: 8.99, y: 6 })?.set(17, { x: 9.01, y: 10 })?
	[0.F64, -1e8].all(
		|x| {
			input = near.set(0, { x, y: -40 }) ?? crash "first point"
			expected = (input.set(3, { x: 8.99, y: 5 }) ?? []).set(17, { x: 9.01, y: 11 }) ?? crash "projected pair"
			Sparse.project(input, List.repeat({ width: 8, height: 6 }, 20), 0, 1e-9, True) == Projected(expected)
		},
	)
}

## Compacting a sparse projection preserves source order at tied
## positions, including untouched negative zeros.
expect {
	negative = F64.from_bits(9223372036854775808)
	points = List.repeat({ x: negative, y: 0.F64 }, 40)
	rules = [{ left: 7.U64, right: 32.U64, gap: 2.1.F64 }, { left: 2, right: 32, gap: 3.1 }, { left: 2, right: 7, gap: 1.9 }]
	expected = Solver.project(points.map(|p| { position: p.x, weight: 1 }), rules)
	Nearby.solve(points, rules, True).map(|p| p.x.to_bits()) == expected.map(|x| x.to_bits())
}

## Horizontal row pairs move into two independent columns. Shuffling
## whole rows changes the order of their vertical rules. Check the
## result against all pairs, including the final rounding correction.
expect {
	n = 48.U64
	ids = List.repeat(0, n).map_with_index(|_, i| i)
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, n)
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	[1.U64, 29, 47].all(
		|stride| {
			points = ids.map(
				|i| {
					j = i * stride % n
					{ x: (j % 2).to_f64() * 18, y: (j // 2).to_f64() * 12.1 }
				},
			)
			with_x = points.map(
				|p| {
					..p,
					x: if p.x == 0 {
						-3.5
					} else {
						21.5
					},
				},
			)
			order = RouteSort.by_value(points.map(|p| p.y))
			var $rules = []
			for k in ids {
				i = order.get(k) ?? crash "first"
				for j in order.drop_first(k + 1) {
					if i % 2 == j % 2 {
						$rules = $rules.append({ left: i, right: j, gap: 17.F64 })
					}
				}
			}
			expected = Nearby.vertical(with_x, $rules, order)
			Sparse.columns(with_x, sizes, 1, 1e-9) == Projected(expected)
				and bits(Overlap.remove(points, sizes, 1)) == bits(expected)
		},
	)
}

## In source order the next singleton can lie above a nearer one.
## Check both the triggering pair and the strongest offset against
## a full projection when steps vary and the origin can round.
expect {
	n = 32.U64
	ids = List.repeat(0, n).map_with_index(|_, i| i)
	bits = |ps| ps.map(|p| p.y.to_bits())
	[11.U64, 19, 31].all(
		|stride| {
			rows = ids.map(|i| i * stride % n)
			sizes = rows.map(|r| { width: 24.F64, height: 14.1.F64 + (r % 3).to_f64() * 2 })
			height = |i| (sizes.get(i) ?? crash "column height").height
			points = rows.map(|r| { x: 0.F64, y: r.to_f64() * 12.1 - 92.8 })
			order = RouteSort.by_value(points.map(|p| p.y))
			var $rules = []
			for k in ids {
				i = order.get(k) ?? crash "earlier row"
				for j in order.drop_first(k + 1) {
					$rules = $rules.append({ left: i, right: j, gap: (height(i) + height(j)) / 2 + 1 })
				}
			}
			expected = Nearby.vertical(points, $rules, order)
			match Sparse.shuffled(points, sizes, 1, 1e-9) {
				Projected(result) => bits(result) == bits(expected)
				General => False
			}
		},
	)
}

## A last row joins the other columns through several tied constraints.
## Compare both the first pass and any revisits with all vertical rules.
expect {
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	[1.U64, 2, 3].all(
		|tail| {
			ids = List.repeat(0, 60 + tail).map_with_index(|_, i| i)
			points = ids.map(
				|i| {
					x: if i < 60 {
						(i % 4).to_f64() * 25 - 10.5
					} else {
						(i - 60).to_f64() * 25 - (tail - 1).to_f64() * 3.5
					},
					y: (i // 4).to_f64() * 12.1 - 78.67,
				},
			)
			sizes = List.repeat({ width: 24.F64, height: 16.1.F64 }, ids.len())
			x = |i| (points.get(i) ?? crash "row center").x
			var $rules = []
			for i in ids {
				for j in (i + 1)..<ids.len() {
					if (x(i) - x(j)).abs() < 25 - 1e-9 {
						$rules = $rules.append({ left: i, right: j, gap: 17.1.F64 })
					}
				}
			}
			expected = Nearby.vertical(points, $rules, ids)
			match Sparse.columns(points, sizes, 1, 1e-9) {
				Projected(result) => bits(result) == bits(expected)
				General => False
			}
		},
	)
}

## The x order of both rows differs from the solver's tie order.
## Cross a slot word boundary when rechecking the two surviving links.
expect {
	width = 23.U64
	end = 4 * width
	tail = 19.U64
	ids = List.repeat(0, end + tail).map_with_index(|_, i| i)
	x = |i| if i < end {
		(i * 11 % width).to_f64() * 25
	} else {
		((i - end) * 7 % tail).to_f64() * 25 + 12.5
	}
	points = ids.map(|i| { x: x(i), y: (i // width).to_f64() * 12.1 - 23.7 })
	sizes = List.repeat({ width: 24.F64, height: 16.1.F64 }, ids.len())
	var $rules = []
	for i in ids {
		for j in (i + 1)..<ids.len() {
			if (x(i) - x(j)).abs() < 25 - 1e-9 {
				$rules = $rules.append({ left: i, right: j, gap: 17.1.F64 })
			}
		}
	}
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	expected = bits(Nearby.vertical(points, $rules, ids))
	match Sparse.columns(points, sizes, 1, 1e-9) {
		Projected(result) => bits(result) == expected and bits(Overlap.remove(points, sizes, 1)) == expected
		General => False
	}
}

## Starting a second block changes which rows must be revisited.
## Overlapping columns of unequal boxes need the full scan too.
expect {
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, 4)
	column = [0.F64, 3, 128, 129].map(|y| { x: 0.F64, y })
	cross = [0.F64, 12, 24, 36].map_with_index(|y, i| { x: (i % 2).to_f64() * 20, y })
	mixed = sizes.set(0, { width: 23, height: 15 }) ?? []
	Sparse.shuffled(column, sizes, 1, 1e-9) == General and Sparse.columns(cross, mixed, 1, 1e-9) == General
}

## If a different column triggers the solver, the entire drawing
## participates. A near-tie can then move even within tolerance.
expect {
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, 4)
	points = [{ x: 0.F64, y: 0.F64 }, { x: 32, y: 0 }, { x: 0, y: 17 - 5.0e-10 }, { x: 32, y: 12 }]
	rules = [{ left: 0.U64, right: 2.U64, gap: 17.F64 }, { left: 1, right: 3, gap: 17 }]
	expected = Nearby.vertical(points, rules, [0, 1, 3, 2])
	Sparse.columns(points, sizes, 1, 1e-9) == Projected(expected)
		and expected.first() != points.first()
		and Sparse.columns(points.take_first(1).append(points.get(2) ?? crash "third"), sizes.take_first(2), 1, 1e-9) == General
}

## Offsetting alternate rows connects the two columns. The second
## box joins an existing block as its left member. Verify all later
## merges and corrections against the full set of vertical rules.
expect {
	ids = List.repeat(0, 48).map_with_index(|_, i| i)
	points = ids.map(|i| { x: (i % 2).to_f64() * 18 + ((i // 2) % 2).to_f64(), y: (i // 2).to_f64() * 12 })
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, 48)
	moved = points.map_with_index(
		|p, i| {
			..p,
			x: p.x + (
				if i % 2 == 0 {
					-3.5
				} else {
					3.5
				}
			),
		},
	)
	var $rules = []
	for i in ids {
		a = moved.get(i) ?? crash "left member"
		for j in ids.drop_first(i + 1) {
			b = moved.get(j) ?? crash "right member"
			if (b.x - a.x).abs() < 25 - 1e-9 {
				$rules = $rules.append({ left: i, right: j, gap: 17.F64 })
			}
		}
	}
	expected = Nearby.vertical(moved, $rules, ids)
	Sparse.staggered(moved, sizes, 1, 1e-9) == Projected(expected)
		and Overlap.remove(points, sizes, 1) == expected
		and Sparse.staggered(moved.rev(), sizes, 1, 1e-9) == General
}

## A single band can produce several blocks with overlapping
## vertical spans. Tighter spacing can join them into one block
## whose origin changes twice. Compare both paths with every rule.
expect {
	ids = List.repeat(0, 60).map_with_index(|_, i| i)
	sizes = List.repeat({ width: 24.F64, height: 16.F64 }, ids.len())
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	[(3.U64, 10.1.F64, 1.F64, True), (3, 10.1, 0.9, True), (4, 10.1, 1, False), (3, 11.4, 1, False)].all(
		|(columns, spacing, gap, staggered)| {
			points = ids.map(|i| { x: (i % columns).to_f64() * 15, y: i.to_f64() * spacing - 23.1 })
			var $rules = []
			for i in ids {
				x = (points.get(i) ?? crash "left member").x
				for j in ids.drop_first(i + 1) {
					other = points.get(j) ?? crash "right member"
					if (other.x - x).abs() < 24 + gap - 1e-9 {
						$rules = $rules.append({ left: i, right: j, gap: 16 + gap })
					}
				}
			}
			expected = bits(Nearby.vertical(points, $rules, ids))
			result = if staggered {
				Sparse.staggered(points, sizes, gap, 1e-9)
			} else {
				Nearby.ordered(points, sizes, gap, 1e-9)
			}
			match result {
				Projected(actual) => bits(actual) == expected and bits(Overlap.remove(points, sizes, gap)) == expected
				General => False
			}
		},
	)
}

## The second pair can push the third box into the first pair.
## Leave that merge for the next sweep of the general solver.
expect {
	points = [0.F64, 9, 20, 25].map(|y| { x: 0.F64, y })
	sizes = List.repeat({ width: 20.F64, height: 10.F64 }, points.len())
	Nearby.ordered(points, sizes, 0, 1e-9) == General
		and Overlap.remove(points, sizes, 0).map(|p| p.y) == [-1.5, 8.5, 18.5, 28.5]
}
