import LayeredFlowRandom
import RouteSort

# The full lane pass scores every pair. For a set of overlapping
# spans, first assume that port groups at each end are disjoint.
# Crossings then depend on two orders and the signed port counts.
# Apply exact corrections for nearby and overlapping groups.
# Reproduce its two FIFO queues and its random choices on ties.
LayeredFlowScores :: {}.{
	Band : { low : I64, high : I64 }
	Extremes : { first : U64, last : U64 }
	Lanes : { order : List(U64), ends : List(U64), ranks : List(U64), classes : List(Band), ids : List(U64), base : U64 }
	Sum : { count : I64, weight : I64 }

	# A radix-16 Fenwick tree favors frequent reads. Cell k stores
	# the interval ending at k (exclusive) back to the prefix formed
	# by clearing its lowest nonzero digit. A change touches each
	# subsequent prefix within that digit, then the next digit.
	change : List(Sum), U64, I64, I64 -> List(Sum)
	change = |tree, id, weight, delta| {
		var $tree = tree
		length = tree.len()
		var $unit = 1.U64
		while $unit < length {
			start = (id // $unit + 1) * $unit
			limit = (id // (16 * $unit) + 1) * (16 * $unit)
			var $slot = start
			while $slot < limit and $slot < length {
				old = $tree.get($slot) ?? crash "port sum"
				$tree = $tree.set($slot, { count: old.count + delta, weight: old.weight + weight }) ?? []
				$slot = $slot + $unit
			}
			$unit = $unit * 16
		}
		$tree
	}

	# The caller bounds n below 2^57, so clearing the digit shifts
	# by at most 60 bits. Position zero has an empty prefix.
	before : List(Sum), U64 -> Sum
	before = |tree, id| {
		var $slot = id
		var $count = 0.I64
		var $weight = 0.I64
		while $slot > 0 {
			s = tree.get($slot) ?? crash "port prefix"
			$count = $count + s.count
			$weight = $weight + s.weight
			$slot = $slot.bitwise_and(U64.highest.shl_wrap((4 + 4 * ($slot.count_trailing_zero_bits() // 4)).to_u8_wrap()))
		}
		{ count: $count, weight: $weight }
	}

	# Each sibling on the path to the root covers earlier or later
	# starts. Split again by end rank. Each quadrant has one weight
	# for a fixed pair of bands. If the entire range supplies an
	# incoming or outgoing edge, wait until its last member leaves.
	# Otherwise watch one qualifying leaf. The sentinel means that
	# no positive edge remains in the requested direction.
	watch : Lanes, List(Extremes), U64, Bool -> U64
	watch = |data, tree, i, outgoing| {
		{ order, ends, ranks, ids, classes, base } = data
		n = order.len()
		c = classes.get(ids.get(i) ?? crash "band") ?? crash "port counts"
		y = ranks.get(i) ?? crash "end"
		var $pos = base + i
		while $pos > 1 {
			earlier = $pos % 2 == 1
			row = $pos.bitwise_xor(1) * classes.len()
			for id in 0..<classes.len() {
				e = tree.get(row + id) ?? crash "missing range"
				if e.first < n {
					b = classes.get(id) ?? crash "missing band"
					lo = if earlier {
						0 - c.low - b.high
					} else {
						b.low - b.high
					}
					hi = if earlier {
						c.high - c.low
					} else {
						c.high + b.low
					}
					left = e.first < y and lo != 0 and (lo > 0) == outgoing
					right = e.last > y and hi != 0 and (hi > 0) == outgoing
					if left or right {
						if (left or e.first > y) and (right or e.last < y) {
							return row + id
						}
						lane = ends.get(if (left) e.first else e.last) ?? crash "live lane"
						return (base + lane) * classes.len() + id
					}
				}
			}
			$pos = $pos // 2
		}
		tree.len()
	}

	# In a run of balanced lanes with consecutive, reversed end
	# ranks, members of one band tie each other and agree against
	# every outsider. Keep one score per such group. Bound the
	# group count so that even the full table of counts by source
	# index stays linear in the number of lanes.
	tied_runs : Lanes, LayeredFlowRandom.Random -> [Some({ lanes : List(U64), random : LayeredFlowRandom.Random }), None]
	tied_runs = |data, seed| {
		{ order, classes, ids, base, ranks, .. } = data
		n = order.len()
		rank = |i| ranks.get(i) ?? crash "missing end"
		kind = |i| ids.get(i) ?? crash "missing band"
		band = |i| classes.get(kind(i)) ?? crash "missing port count"
		var $groups = []
		var $runs = []
		var $classes = []
		var $start = 0.U64
		for i in 0..<n {
			c = band(i)
			if c.low != c.high {
				return None
			}
			if i > 0 and rank(i) + 1 != rank(i - 1) {
				$start = $classes.len()
			}
			var $group = $start
			while $group < $classes.len() and $classes.get($group) != Ok(kind(i)) {
				$group = $group + 1
			}
			if $group == $classes.len() {
				if $group >= 8 {
					return None
				}
				$classes = $classes.append(kind(i))
				$runs = $runs.append(i)
			}
			$groups = $groups.append($group)
		}
		width = $runs.len()
		if width >= n {
			return None
		}
		# Every pair in different runs either advances together
		# or nests. Within a run all pairs have zero net weight.
		runs = $runs
		at = |k| runs.get(k) ?? crash "missing representative"
		var $weights = List.with_capacity(width * width)
		for g in 0..<width {
			for h in 0..<width {
				a = at(g)
				b = at(h)
				w = band(a).low + band(b).low
				$weights = $weights.append(
					if g < h and rank(a) < rank(b) {
						w
					} else if g > h and rank(a) > rank(b) {
						0 - w
					} else {
						0
					},
				)
			}
		}
		weights = $weights
		weight = |i, j| weights.get(i * width + j) ?? crash "missing group weight"
		# Associate every live source index with its group. Each
		# subtree counts members of each group separately, so a
		# draw can include interleaved members of several groups.
		index = |i| order.get(i) ?? crash "missing lane"
		source = RouteSort.by(n, |i, j| index(i) < index(j))
		groups = $groups
		member = |i| groups.get(source.get(i) ?? crash "missing source") ?? crash "missing group"
		var $tree = List.repeat(0.U64, 2 * base * width)
		for i in 0..<n {
			$tree = $tree.set((base + i) * width + member(i), 1) ?? []
		}
		for k in 1..<base {
			row = (base - k) * width
			for g in 0..<width {
				$tree = $tree.set(row + g, ($tree.get(2 * row + g) ?? 0) + ($tree.get(2 * row + width + g) ?? 0)) ?? []
			}
		}
		bit = |g| (1.U64).shl_wrap(g.to_u8_wrap())
		var $queued = 0.U64
		var $sinks = []
		var $sources = []
		var $sink_head = 0.U64
		var $source_head = 0.U64
		var $random = seed
		var $changed = True
		for _ in 0..<n {
			# Only the last deletion from a group can create
			# new sinks or sources. Enqueue these in input order.
			var $winners = 0.U64
			var $choices = 0.U64
			if $changed or ($sink_head == $sinks.len() and $source_head == $sources.len()) {
				var $best = I64.lowest
				var $to_sink = 0.U64
				var $to_source = 0.U64
				for g in 0..<width {
					count = $tree.get(width + g) ?? 0
					if count > 0 and $queued.bitwise_and(bit(g)) == 0 {
						var $score = 0.I64
						var $has_in = False
						var $has_out = False
						for h in 0..<width {
							total = weight(g, h) * ($tree.get(width + h) ?? 0).to_i64_wrap()
							$score = $score + total
							$has_in = $has_in or total < 0
							$has_out = $has_out or total > 0
						}
						if !$has_out {
							$to_sink = $to_sink.bitwise_or(bit(g))
						} else if !$has_in {
							$to_source = $to_source.bitwise_or(bit(g))
						} else if $score > $best {
							$best = $score
							$winners = bit(g)
							$choices = count
						} else if $score == $best {
							$winners = $winners.bitwise_or(bit(g))
							$choices = $choices + count
						}
					}
				}
				ready = $to_sink.bitwise_or($to_source)
				if ready != 0 {
					$queued = $queued.bitwise_or(ready)
					for i in 0..<n {
						g = member(i)
						if ready.bitwise_and(bit(g)) != 0 and $tree.get((base + i) * width + g) == Ok(1) {
							if $to_sink.bitwise_and(bit(g)) != 0 {
								$sinks = $sinks.append(i)
							} else {
								$sources = $sources.append(i)
							}
						}
					}
				}
			}
			i = if $sink_head < $sinks.len() {
				$sink_head = $sink_head + 1
				$sinks.get($sink_head - 1) ?? crash "missing sink"
			} else if $source_head < $sources.len() {
				$source_head = $source_head + 1
				$sources.get($source_head - 1) ?? crash "missing source"
			} else {
				# Tied cycle choices are visited in reverse input order.
				(random, draw) = LayeredFlowRandom.next_int($random, $choices)
				$random = random
				var $pick = draw
				var $node = 1.U64
				while $node < base {
					right = 2 * $node + 1
					var $count = 0.U64
					for g in 0..<width {
						if $winners.bitwise_and(bit(g)) != 0 {
							$count = $count + ($tree.get(right * width + g) ?? 0)
						}
					}
					if $pick < $count {
						$node = right
					} else {
						$pick = $pick - $count
						$node = right - 1
					}
				}
				$sources = $sources.append($node - base)
				$source_head = $source_head + 1
				$node - base
			}
			g = member(i)
			var $node = base + i
			while $node > 0 {
				row = $node * width + g
				$tree = $tree.set(row, ($tree.get(row) ?? crash "missing live group") - 1) ?? []
				$node = $node // 2
			}
			$changed = $tree.get(width + g) == Ok(0)
		}
		Some({ lanes: $sources.concat($sinks.rev()).map(|i| index(source.get(i) ?? crash "missing lane")), random: $random })
	}

	# When both ends advance together, every lane to the right
	# contributes c.high + b.low, and every lane to the left gives
	# -c.low - b.high. Keep the positions of the extreme signed
	# counts in each range instead of a table per pair of counts.
	# With shuffled ends, two further views track the difference
	# between the counts and the end rank.
	merge : Extremes, Extremes, List(Band), U64, List(U64) -> Extremes
	merge = |left, right, bands, view, ranks| {
		if left.first == bands.len() {
			return right
		}
		if right.first == bands.len() {
			return left
		}
		value = |i| {
			c = bands.get(i) ?? crash "missing count"
			match view {
				0 => c.low
				1 => c.high
				2 => c.low - c.high
				_ => (ranks.get(i) ?? crash "missing end").to_i64_wrap()
			}
		}
		{
			first: if (value(left.first) <= value(right.first)) left.first else right.first,
			last: if (value(left.last) >= value(right.last)) left.last else right.last,
		}
	}

	watch_advancing : List(Band), List(Extremes), U64, U64, Bool -> U64
	watch_advancing = |bands, tree, base, i, outgoing| {
		c = bands.get(i) ?? crash "missing port counts"
		var $pos = base + i
		while $pos > 1 {
			earlier = $pos % 2 == 1
			row = $pos.bitwise_xor(1)
			e = tree.get(if (earlier) 2 * base + row else row) ?? crash "missing port range"
			if e.first < bands.len() {
				qualifies = |j| {
					b = bands.get(j) ?? crash "missing other count"
					w = if (earlier) 0 - c.low - b.high else c.high + b.low
					w != 0 and (w > 0) == outgoing
				}
				maximum = outgoing != earlier
				best = if (maximum) e.last else e.first
				if qualifies(best) {
					if qualifies(if (maximum) e.first else e.last) {
						return row
					}
					return base + best
				}
			}
			$pos = $pos // 2
		}
		tree.len()
	}

	# A sibling range can span both earlier and later ends.
	# Check the extrema of each possible weight and split only
	# when a candidate lies on the wrong side of the end rank.
	# A split visits both children and spends one unit of the
	# same inspection budget as the cycle search.
	watch_varied : List(Band), List(Extremes), U64, List(U64), U64, Bool, U64, List(U64) -> { slot : U64, left : U64 }
	watch_varied = |bands, tree, base, ranks, i, outgoing, budget, excluded| {
		c = bands.get(i) ?? crash "missing port counts"
		rank = |k| ranks.get(k) ?? crash "missing end"
		y = rank(i)
		qualifies = |w| w != 0 and (w > 0) == outgoing
		var $left = budget
		var $pos = base + i
		while $pos > 1 {
			earlier = $pos % 2 == 1
			root = $pos.bitwise_xor(1)
			var $node = root
			while $node >= root {
				node = $node
				view = |v| tree.get(2 * base * v + node) ?? crash "missing port range"
				ends = view(3)
				var $split = False
				if !excluded.is_empty() and excluded.get(node) == Ok(i) {
					$split = node < base
				} else if ends.first < bands.len() {
					lower = rank(ends.first) < y
					upper = rank(ends.last) > y
					a = view(if (earlier) 1 else 2)
					b = view(0)
					low = |k| {
						p = bands.get(k) ?? crash "missing earlier ports"
						qualifies(if (earlier) 0 - c.low - p.high else p.low - p.high)
					}
					high = |k| {
						p = bands.get(k) ?? crash "missing later ports"
						qualifies(if (earlier) c.high - c.low else c.high + p.low)
					}
					x = if (outgoing != earlier) a.last else a.first
					z = if (outgoing) b.last else b.first
					lo = lower and low(x)
					hi = upper and high(z)
					if lo or hi {
						all_lo = !lower or (lo and low(if (outgoing != earlier) a.first else a.last))
						all_hi = !upper or (hi and (earlier or high(if (outgoing) b.first else b.last)))
						if all_lo and all_hi {
							return { slot: node, left: $left }
						}
						if lo and (all_lo or rank(x) < y) {
							return { slot: base + if (all_lo) ends.first else x, left: $left }
						}
						if hi and (all_hi or rank(z) > y) {
							return { slot: base + if (all_hi) ends.last else z, left: $left }
						}
						$split = True
					}
				}
				if $split {
					if $left == 0 {
						return { slot: tree.len(), left: 0 }
					}
					$left = $left - 1
					$node = 2 * node
				} else {
					# Skip completed right branches, then visit the
					# sibling of the last completed left branch.
					while $node > root and $node % 2 == 1 {
						$node = $node // 2
					}
					if $node == root {
						break
					}
					$node = $node + 1
				}
			}
			$pos = $pos // 2
		}
		{ slot: tree.len(), left: $left }
	}

	# Net contribution of b to a before local corrections. The
	# later start and the earlier end lie inside the opposite span.
	pair_weight : Band, Band, Bool, Bool -> I64
	pair_weight = |a, b, starts_first, ends_first| {
		x = if (starts_first) b.low else 0 - a.low
		y = if (ends_first) a.high else 0 - b.high
		x + y
	}

	Changes : { heads : List(U64), links : List({ other : U64, delta : I64, next : U64 }), limit : I64, reversed : Bool }
	no_changes : Changes
	no_changes = { heads: [], links: [], limit: 0, reversed: False }

	# When b leaves, the score of lane c can gain c.low or
	# -b.low at the start and b.high or -c.high at the end.
	# Store the maximum low and minimum high for each group.
	# Split each direction by count to reduce unnecessary score
	# checks. This costs four rows however many port counts occur.
	varied : List(U64), List(Band), List(U64), Changes, LayeredFlowRandom.Random -> [Some({ lanes : List(U64), random : LayeredFlowRandom.Random }), None]
	varied = |order, bands, ranks, changes, seed| {
		var $base = 1.U64
		while $base < order.len() {
			$base = $base * 2
		}
		var $largest = 0.I64
		var $max_low = 0.I64
		var $max_falling = 0.I64
		for c in bands {
			$largest = $largest.max(c.low.abs()).max(c.high.abs())
			$max_low = $max_low.max(c.low)
			$max_falling = $max_falling.max(0 - c.high)
		}
		var $bounds = List.repeat({ low: I64.lowest, high: I64.highest }, 4)
		var $groups = List.with_capacity(order.len())
		for c in bands {
			g = if c.low > 0 {
				if (c.low > $max_low // 2) 1.U64 else 0
			} else {
				if (0 - c.high > $max_falling // 2) 3.U64 else 2
			}
			$groups = $groups.append(g)
			b = $bounds.get(g) ?? crash "missing bucket"
			$bounds = $bounds.set(g, { low: b.low.max(c.low), high: b.high.min(c.high) }) ?? []
		}
		data = { order, classes: $bounds, base: $base, ids: $groups, ranks, ends: [] }
		LayeredFlowScores.rank_lanes(data, seed, 2 * $largest + changes.limit, bands, changes)
	}

	# The caller supplies one permutation of each endpoint order
	# and at most six bands. All state is keyed by start rank.
	resolve : Lanes, LayeredFlowRandom.Random -> [Some({ lanes : List(U64), random : LayeredFlowRandom.Random }), None]
	resolve = |data, seed| {
		match LayeredFlowScores.tied_runs(data, seed) {
			Some(done) => return Some(done)
			None => {}
		}
		LayeredFlowScores.rank_lanes(data, seed, 0, [], LayeredFlowScores.no_changes)
	}

	# For many port sizes the bands give each lane's signed port
	# counts and classes give bounds on the gains. With a few
	# sizes, classes already give the exact counts by group.
	rank_lanes : Lanes, LayeredFlowRandom.Random, I64, List(Band), Changes -> [Some({ lanes : List(U64), random : LayeredFlowRandom.Random }), None]
	rank_lanes = |data, seed, weight_limit, bands, changes| {
		{ order, classes, ids, base, ranks, .. } = data
		n = order.len()
		wide = !bands.is_empty()
		ordered = wide and ranks.is_empty()
		views = if (ordered) 2.U64 else 4
		width = if (wide) 1 else classes.len()
		groups = classes.len()
		group_for = |i| ids.get(i) ?? crash "missing lane type"
		part = |i| if (wide) 0 else group_for(i)
		band = |i| if wide {
			bands.get(i) ?? crash "missing port counts"
		} else {
			classes.get(group_for(i)) ?? crash "missing port class"
		}
		rank = |i| if (ordered) i else ranks.get(i) ?? crash "missing lane end"
		index = |i| order.get(i) ?? crash "missing lane start"
		empty = { first: n, last: 0.U64 }
		var $tree = List.repeat(empty, if (wide) 2 * views * base else 2 * base * width)
		zero = { count: 0.I64, weight: 0.I64 }
		var $lo = List.repeat(zero, n + 1)
		var $hi = List.repeat(zero, if (ordered) 0 else n + 1)
		var $low_total = 0.I64
		for i in 0..<n {
			y = rank(i)
			if wide {
				for v in 0..<views {
					$tree = $tree.set((2 * v + 1) * base + i, { first: i, last: i }) ?? []
				}
			} else {
				$tree = $tree.set((base + i) * width + part(i), { first: y, last: y }) ?? []
			}
			c = band(i)
			if ordered {
				# One tree for each signed count. Both prefix sums
				# use the same rank, so store their sum just once.
				$lo = LayeredFlowScores.change($lo, i, c.low + c.high, 1)
			} else {
				$lo = LayeredFlowScores.change($lo, i, c.low, 1)
				$hi = LayeredFlowScores.change($hi, y, c.high, 1)
			}
			$low_total = $low_total + c.low
		}
		for k in 1..<base {
			row = (base - k) * width
			if wide {
				for v in 0..<views {
					shift = 2 * v * base
					l = $tree.get(shift + 2 * row) ?? empty
					r = $tree.get(shift + 2 * row + 1) ?? empty
					$tree = $tree.set(shift + row, LayeredFlowScores.merge(l, r, bands, v, ranks)) ?? []
				}
			} else {
				for id in 0..<width {
					l = $tree.get(2 * row + id) ?? empty
					r = $tree.get(2 * row + width + id) ?? empty
					$tree = $tree.set(row + id, { first: l.first.min(r.first), last: l.last.max(r.last) }) ?? []
				}
			}
		}
		# The even slot watches outgoing edges and the odd slot
		# watches incoming edges. Each slot is linked into one
		# range at a time. A queued lane ignores its other slot.
		var $heads = List.repeat(2 * n, 2 * base * width)
		var $links = List.repeat(2 * n, 2 * n)
		var $state = List.repeat(Pending, n)
		var $sinks = []
		var $sources = []
		var $sink_head = 0.U64
		var $source_head = 0.U64
		# Bound the total number of inspections, including stale
		# entries and ties. Each costs at most logarithmic work.
		# On exhaustion restart full scoring with the original seed.
		var $budget = 128 * n
		var $random = seed
		# For lane c against b, the contribution of the start is
		# b.low if c starts first, otherwise -c.low. The end adds
		# c.high if c ends first, otherwise -b.high. Sum both maxima
		# to bound every lane of c's class, including a nonnegative
		# allowance for itself. Removing b subtracts both minima
		# from the bound. Thus bound minus exact score never shrinks
		# and never exceeds the sum of the two ranges over all b.
		#
		# Each list groups scores by this difference rounded down.
		# Allow at most eight buckets per lane per class plus one.
		# Even a very large port count then costs linear space.
		var $rows = []
		# When classes are exact, the initial allowance covers
		# just the corrections. With many sizes each pair contributes at most
		# weight_limit in either direction. A live pair can
		# lower the score by this much. A removed one can
		# increase the bound by this much, never both.
		initial = weight_limit * n.to_i64_wrap()
		span = 2 * initial
		scale = 1 + span // (8 * n.to_i64_wrap())
		var $buckets = List.with_capacity(if (wide) groups * ((span // scale).to_u64_wrap() + 1) else 0)
		var $next = List.repeat(n, n)
		var $checked = List.repeat(n, n)
		for group in 0..<groups {
			c = classes.get(group) ?? crash "score band"
			var $limit = initial
			var $range = span
			var $first = n
			for j in 0..<n {
				if !wide {
					b = band(j)
					$limit = $limit + b.low.max(0 - c.low) + c.high.max(0 - b.high)
					$range = $range + (c.low + b.low).abs() + (c.high + b.high).abs()
				}
				if group_for(j) == group {
					$next = $next.set(j, $first) ?? []
					$first = j
				}
			}
			unit = 1 + $range // (8 * n.to_i64_wrap())
			count = ($range // unit).to_u64_wrap() + 1
			$rows = $rows.append({ base: $buckets.len(), limit: $limit, unit, first: 0.U64, count })
			$buckets = $buckets.append($first).concat(List.repeat(n, count - 1))
		}
		# A changed pair can lose its original sign only when the
		# correction is worth at least one crossing. Mark the paths to
		# those leaves so a whole-range watch cannot rely on them.
		var $excluded = List.repeat(n, if (changes.reversed) 2 * base else 0)
		var $extra = List.with_capacity(changes.heads.len())
		for head in changes.heads {
			var $at = head
			var $sum = 0.I64
			while $at > 0 {
				link = changes.links.get($at - 1) ?? crash "missing change"
				$sum = $sum + link.delta
				$at = link.next
			}
			$extra = $extra.append($sum)
		}
		var $slot = 0.U64
		var $wake = []
		for step in 0..<n {
			# The first pass visits every slot. Later passes visit only
			# the lists released by the preceding deletion.
			var $ready = []
			while $slot < 2 * n or !$wake.is_empty() {
				if $slot >= 2 * n {
					$slot = $wake.last() ?? crash "pending watch"
					$wake = $wake.drop_last(1)
				}
				if $budget == 0 {
					return None
				}
				$budget = $budget - 1
				slot = $slot
				i = slot // 2
				$slot = if step == 0 {
					slot + 1
				} else {
					$links.get(slot) ?? crash "watch list"
				}
				if $state.get(i) == Ok(Pending) {
					var $other = $tree.len()
					if changes.reversed {
						var $at = changes.heads.get(i) ?? crash "missing head"
						while $at > 0 {
							if $budget == 0 {
								return None
							}
							$budget = $budget - 1
							link = changes.links.get($at - 1) ?? crash "missing correction"
							p = link.other
							if $state.get(p) != Ok(Gone) {
								b = band(p)
								c = band(i)
								w = LayeredFlowScores.pair_weight(c, b, i < p, rank(i) < rank(p))
								corrected = w + link.delta
								if corrected != 0 and (corrected > 0) == (slot % 2 == 0) {
									$other = (base + p) * width + part(p)
									break
								}
								if w != 0 and (w > 0) == (slot % 2 == 0) {
									var $node = base + p
									while $node > 0 {
										$excluded = $excluded.set($node, i) ?? []
										$node = $node // 2
									}
								}
							}
							$at = link.next
						}
					}
					regular = if $other != $tree.len() {
						$other
					} else if ordered {
						LayeredFlowScores.watch_advancing(bands, $tree, base, i, slot % 2 == 0)
					} else if wide {
						hit = LayeredFlowScores.watch_varied(bands, $tree, base, ranks, i, slot % 2 == 0, $budget, $excluded)
						if hit.left == 0 {
							return None
						}
						$budget = hit.left
						hit.slot
					} else {
						LayeredFlowScores.watch(data, $tree, i, slot % 2 == 0)
					}
					$other = regular
					# With every strict sign preserved, only ties can add edges.
					if regular == $tree.len() and changes.limit > 0 and !changes.reversed {
						var $at = changes.heads.get(i) ?? crash "missing head"
						while $at > 0 {
							if $budget == 0 {
								return None
							}
							$budget = $budget - 1
							link = changes.links.get($at - 1) ?? crash "missing link"
							if $state.get(link.other) != Ok(Gone) and (link.delta > 0) == (slot % 2 == 0) {
								p = link.other
								b = band(p)
								c = band(i)
								if LayeredFlowScores.pair_weight(c, b, i < p, rank(i) < rank(p)) == 0 {
									$other = (base + p) * width + part(p)
									break
								}
							}
							$at = link.next
						}
					}
					other = $other
					if other == $tree.len() {
						$state = $state.set(i, Queued) ?? []
						$ready = $ready.append(slot)
					} else {
						$links = $links.set(slot, $heads.get(other) ?? crash "watch head") ?? []
						$heads = $heads.set(other, slot) ?? []
					}
				}
			}
			# Full adjacency lists visit a batch in source order.
			ready = $ready
			if !ready.is_empty() {
				item = |i| ready.get(i) ?? crash "ready slot"
				for k in RouteSort.by(ready.len(), |i, j| index(item(i) // 2) < index(item(j) // 2)) {
					s = item(k)
					if s % 2 == 0 {
						$sinks = $sinks.append(s // 2)
					} else {
						$sources = $sources.append(s // 2)
					}
				}
			}
			i = if $sink_head < $sinks.len() {
				$sink_head = $sink_head + 1
				$sinks.get($sink_head - 1) ?? crash "missing sink"
			} else if $source_head < $sources.len() {
				$source_head = $source_head + 1
				$sources.get($source_head - 1) ?? crash "missing source"
			} else {
				# A cycle remains. Pair scores cancel in the sum, so
				# at least one score is nonnegative. Refresh every
				# bucket that can still attain or tie the maximum.
				var $winners = []
				var $winner = n
				var $best = 0.I64
				for group in 0..<groups {
					row = $rows.get(group) ?? crash "score row"
					unit = row.unit
					var $pos = row.first
					while $pos < row.count and row.limit - $pos.to_i64_wrap() * unit >= $best {
						var $at = $buckets.get(row.base + $pos) ?? crash "score bucket"
						$buckets = $buckets.set(row.base + $pos, n) ?? []
						while $at < n {
							if $budget == 0 {
								return None
							}
							$budget = $budget - 1
							p = $at
							$at = $next.get(p) ?? crash "score links"
							# A refreshed entry may have moved to another
							# bucket still reachable in this same search.
							if $checked.get(p) == Ok(step) {
								$next = $next.set(p, $buckets.get(row.base + $pos) ?? n) ?? []
								$buckets = $buckets.set(row.base + $pos, p) ?? []
							} else if $state.get(p) != Ok(Gone) {
								c = band(p)
								x = LayeredFlowScores.before($lo, p)
								y = if (ordered) { count: x.count, weight: 0.I64 } else LayeredFlowScores.before($hi, rank(p))
								# The two prefix sums omit the current lane.
								# Subtract its low count from the suffix too.
								score = $low_total - x.weight - (x.count + 1) * c.low + ((n - step - 1).to_i64_wrap() - y.count) * c.high - y.weight + ($extra.get(p) ?? 0)
								place = ((row.limit - score) // unit).to_u64_wrap()
								$next = $next.set(p, $buckets.get(row.base + place) ?? crash "new bucket") ?? []
								$buckets = $buckets.set(row.base + place, p) ?? []
								if place > $pos {
									$checked = $checked.set(p, step) ?? []
								}
								if score >= $best {
									if score > $best or $winner == n {
										$winners = []
										$winner = p
									} else {
										if $winners.is_empty() {
											$winners = $winners.append($winner)
										}
										$winners = $winners.append(p)
									}
									$best = score
								}
							}
						}
						$pos = $pos + 1
					}
					var $first = row.first
					while $first < row.count and $buckets.get(row.base + $first) == Ok(n) {
						$first = $first + 1
					}
					$rows = $rows.set(group, { ..row, first: $first }) ?? []
				}
				# The full pass enumerates ties in reverse source
				# order and draws even for a single winner.
				winners = $winners
				(random, pick) = LayeredFlowRandom.next_int($random, winners.len().max(1))
				$random = random
				candidate = |j| winners.get(j) ?? crash "missing winning lane"
				chosen = if winners.is_empty() {
					$winner
				} else {
					sorted = RouteSort.by(winners.len(), |a, b| index(candidate(a)) > index(candidate(b)))
					candidate(sorted.get(pick) ?? crash "missing tied lane")
				}
				$sources = $sources.append(chosen)
				$source_head = $source_head + 1
				chosen
			}
			$state = $state.set(i, Gone) ?? []

			c = band(i)
			for g in 0..<groups {
				row = $rows.get(g) ?? crash "score shift"
				b = classes.get(g) ?? crash "score group"
				gain = if b.low == I64.lowest {
					0
				} else if ordered {
					(b.low + c.high).max(0 - b.high - c.low)
				} else {
					b.low.max(0 - c.low) + c.high.max(0 - b.high)
				}
				# A removed lane changes each neighbor by at most
				# one additional penalty beyond the crossing gain.
				limit = row.limit + gain + changes.limit
				$rows = $rows.set(g, { ..row, limit }) ?? []
			}
			# A pair contributes opposite adjustments. Removing i
			# adds i's adjustment back to its remaining neighbor.
			var $at = changes.heads.get(i) ?? 0
			while $at > 0 {
				link = changes.links.get($at - 1) ?? crash "missing link"
				$extra = $extra.set(link.other, ($extra.get(link.other) ?? 0) + link.delta) ?? []
				$at = link.next
			}
			$low_total = $low_total - c.low
			if ordered {
				$lo = LayeredFlowScores.change($lo, i, 0 - c.low - c.high, -1)
			} else {
				$lo = LayeredFlowScores.change($lo, i, 0 - c.low, -1)
				$hi = LayeredFlowScores.change($hi, rank(i), 0 - c.high, -1)
			}
			id = part(i)
			var $pos = base + i
			$tree = $tree.set($pos * width + id, empty) ?? []
			if wide {
				for v in 1..<views {
					$tree = $tree.set(2 * v * base + $pos, empty) ?? []
				}
			}
			$slot = $heads.get($pos * width + id) ?? crash "leaf watches"
			while $pos > 1 {
				$pos = $pos // 2
				l = $tree.get(2 * $pos * width + id) ?? empty
				r = $tree.get((2 * $pos + 1) * width + id) ?? empty
				if wide {
					# A deletion can only affect a range when the
					# removed lane supplies one of its extrema.
					var $changed = False
					for v in 0..<views {
						shift = 2 * base * v
						old = $tree.get(shift + $pos) ?? empty
						if old.first == i or old.last == i {
							left = $tree.get(shift + 2 * $pos) ?? empty
							right = $tree.get(shift + 2 * $pos + 1) ?? empty
							$tree = $tree.set(shift + $pos, LayeredFlowScores.merge(left, right, bands, v, ranks)) ?? []
							$changed = True
						}
					}
					if !$changed {
						break
					}
				} else {
					$tree = $tree.set($pos * width + id, { first: l.first.min(r.first), last: l.last.max(r.last) }) ?? []
				}
				if l.first == n and r.first == n {
					head = $heads.get($pos * width + id) ?? crash "range watches"
					if head < 2 * n {
						$wake = $wake.append(head)
					}
				}
			}
		}
		Some({ lanes: $sources.concat($sinks.rev()).map(index), random: $random })
	}
}

## Check the partial row and both radix boundaries after deletions.
expect {
	zero = { count: 0.I64, weight: 0.I64 }
	var $tree = List.repeat(zero, 260)
	for k in 0..<259 {
		$tree = LayeredFlowScores.change($tree, k, if (k % 2 == 0) 2 else -3, 1)
	}
	for k in [0.U64, 15, 16, 255, 256] {
		$tree = LayeredFlowScores.change($tree, k, if (k % 2 == 0) -2 else 3, -1)
	}
	var $expected = zero
	var $matches = True
	for k in 0..<260 {
		$matches = $matches and LayeredFlowScores.before($tree, k) == $expected
		if ![0.U64, 15, 16, 255, 256].contains(k) {
			$expected = { count: $expected.count + 1, weight: $expected.weight + if (k % 2 == 0) 2 else -3 }
		}
	}
	$matches
}
