import EdgeIndex
import SlotSet
import RouteSort
import RoundedShifts

## Project ordered separation constraints by merging rigid blocks. A block
## links its members starting at its representative. The logical offset
## of a member is the sum of the block bias and the stored offset.
Solver :: {}.{

	## A separation rule between two variables addressed by index:
	## `position[right] - position[left] >= gap` must hold in the result.
	Constraint : { left : U64, right : U64, gap : F64 }

	Block : { tail : U64, weight : F64, weighted : F64, bias : F64, mass : U64, first : U64 }
	Member : { block : U64, offset : F64, next : U64 }

	## A singleton keeps its exact position, including when multiplication
	## followed by division would round to another value.
	position_of : Block, Member, F64 -> F64
	position_of = |block, member, desired| {
		if block.tail == member.block {
			desired
		} else {
			block.weighted / block.weight + (block.bias + member.offset)
		}
	}

	repeated_sums : List(F64) -> [Some(List(F64)), None]
	repeated_sums = |gaps| {
		n = gaps.len()
		# In a short repeating pattern, suffixes starting in the same
		# phase share their entire prefix of rounded sums.
		if n >= 16 {
			for period in 1..<9.U64 {
				var $same = True
				for j in period..<n {
					if gaps.get(j) != gaps.get(j - period) {
						$same = False
						break
					}
				}
				if $same {
					var $totals = List.repeat(0.F64, n)
					for phase in 0..<period {
						var $sum = 0.F64
						var $slot = phase + (n - 1 - phase) // period * period
						for j in phase..<n {
							$sum = $sum + (gaps.get(j) ?? 0)
							if j - phase + 1 == n - $slot {
								$totals = $totals.set($slot, $sum) ?? []
								if $slot < period {
									break
								}
								$slot = $slot - period
							}
						}
					}
					return Some($totals)
				}
			}
		}
		None
	}

	# Sum every suffix of a list of positive gaps, adding from left to
	# right in each suffix. Reassociating these sums would move nodes.
	# Earlier suffixes stay at least as large as later ones. At a given
	# exponent they enter and leave in order, once each. Within that
	# range the floats are equally spaced, so an addition translates the
	# whole queue by one integer distance, except for ties to even.
	suffix_sums : List(F64) -> List(F64)
	suffix_sums = |gaps| {
		n = gaps.len()
		match Solver.repeated_sums(gaps) {
			Some(totals) => return totals
			None => {}
		}
		var $rows = gaps.map_with_index(|gap, i| { bits: gap.to_bits(), at: i + 1 })
		width = 4503599627370496.U64
		# Finish the longest tail whose sums are exact. Trailing
		# zero bits give the power of two dividing each gap. A
		# subnormal has the spacing of the first normal range.
		# Positive partial sums never exceed the total, so if
		# the spacing at the total divides every gap, any order is exact.
		var $count = n
		var $unit = U64.highest
		var $sum = 0.F64
		while $count > 0 {
			i = $count - 1
			gap = gaps.get(i) ?? crash "missing gap"
			bits = gap.to_bits()
			$unit = $unit.min(bits.shr_zf_wrap(52).max(1) + bits.count_trailing_zero_bits().to_u64().min(52))
			$sum = $sum + gap
			total = $sum.to_bits()
			if total.shr_zf_wrap(52) > $unit or !F64.is_finite($sum) {
				break
			}
			# Every i belongs to the original gap list and its row.
			$rows = $rows.set(i, { bits: total, at: n }) ?? []
			$count = i
		}
		# Scan only the unfinished prefix by index. Earlier rows
		# still consume all n gaps in their original order.
		# The least unfinished exponent increases on every pass.
		for _ in 0..<2047.U64 {
			var $low = F64.infinity.to_bits()
			for i in 0..<$count {
				row = $rows.get(i) ?? crash "missing prefix"
				if row.at < n {
					$low = $low.min(row.bits)
				}
			}
			if $low == F64.infinity.to_bits() {
				break
			}
			start = $low.shr_zf_wrap(52) * width
			stop = start + width
			var $head = 0.U64
			var $end = 0.U64
			var $tied = 0.U64
			var $shift = 0.U64
			var $j = 0.U64
			while $head < $count {
				while $head == $end and $head < $count {
					row = $rows.get($head) ?? crash "missing suffix"
					if row.bits >= stop or row.at == n {
						$head = $head + 1
						$end = $head
					} else {
						$j = row.at
						$shift = 0
						break
					}
				}
				# Store queue entries relative to the current translation.
				while $end < $count {
					row = $rows.get($end) ?? crash "missing incoming suffix"
					if $j == n or row.at != $j or row.bits >= stop {
						break
					}
					$rows = $rows.set($end, { bits: row.bits.minus_wrap($shift), at: row.at }) ?? []
					$end = $end + 1
				}
				gap = gaps.get($j) ?? 0.F64
				while $head < $end {
					row = $rows.get($head) ?? crash "missing active suffix"
					before = row.bits.plus_wrap($shift)
					after = (F64.from_bits(before) + gap).to_bits()
					if after >= stop or $j == n {
						# Crossing a power of two changes the spacing. Use the
						# rounded addition itself, then resume at the next gap.
						$rows = $rows.set($head, { bits: after, at: ($j + 1).min(n) }) ?? []
						$head = $head + 1
					} else {
						change = after - before
						$shift = $shift.plus_wrap(change)
						# At a tie all older entries already have the same
						# parity. Correct only arrivals since the last tie.
						other = before.bitwise_xor(1)
						if (F64.from_bits(other) + gap).to_bits() != other + change {
							for k in $tied.max($head)..<$end {
								item = $rows.get(k) ?? crash "missing rounded suffix"
								old = item.bits.plus_wrap($shift).minus_wrap(change)
								value = (F64.from_bits(old) + gap).to_bits()
								$rows = $rows.set(k, { bits: value.minus_wrap($shift), at: item.at }) ?? []
							}
							$tied = $end
						}
						break
					}
				}
				$j = $j + 1
			}
		}
		$rows.map(|r| F64.from_bits(r.bits))
	}

	# A chain must never revisit a node. An inward star needs a
	# different leaf at each step. Once indices change direction,
	# mark the entire sequence, including the starting node.
	has_distinct_nodes : List(Constraint), U64, U64, [Left, Right] -> Bool
	has_distinct_nodes = |rules, count, start, side| {
		var $seen = List.repeat(False, count).set(start, True) ?? return False
		for rule in rules {
			node = match side {
				Left => rule.left
				Right => rule.right
			}
			if $seen.get(node) ?? True {
				return False
			}
			$seen = $seen.set(node, True) ?? []
		}
		True
	}

	# A chain can merge in a single sweep, from either end.
	# Verify every merge in solver order before committing. In a reverse
	# chain each merge adds its gap to all existing offsets. Compute
	# those sums just once, in the same order, even for fractional gaps.
	chain : List({ position : F64, weight : F64 }), List(Constraint), List(F64) -> [Merged(List(F64)), General]
	chain = |variables, rules, desired| {
		if rules.len() < 2 or rules.len() >= variables.len() {
			return General
		}
		first = rules.get(0) ?? crash "first rule"
		second = rules.get(1) ?? crash "second rule"
		backward = first.left == second.right
		root = if backward {
			first.right
		} else {
			first.left
		}
		seed = variables.get(root) ?? return General
		gap = first.gap
		if !F64.is_finite(gap) or gap <= 0 {
			return General
		}
		var $uniform = True
		var $checked = False
		var $end = root
		var $weight = seed.weight
		var $weighted = seed.weight * seed.position
		var $position = seed.position
		var $distance = 0.F64
		for rule in rules {
			if rule.gap <= 0 or !F64.is_finite(rule.gap) or rule.left == rule.right {
				return General
			}
			current = if backward {
				rule.right
			} else {
				rule.left
			}
			if current != $end {
				return General
			}
			if !$checked and (rule.left < rule.right) != (first.left < first.right) {
				side = if backward {
					Left
				} else {
					Right
				}
				if !Solver.has_distinct_nodes(rules, variables.len(), root, side) {
					return General
				}
				$checked = True
			}
			$end = if backward {
				rule.left
			} else {
				rule.right
			}
			next = variables.get($end) ?? return General
			separation = if backward {
				$position - next.position
			} else {
				next.position - $position
			}
			if !(separation < rule.gap) {
				return General
			}
			$uniform = $uniform and rule.gap == gap
			w = next.position * next.weight
			if backward {
				$weighted = w + $weighted - rule.gap * $weight
			} else {
				$distance = $distance + rule.gap
				$weighted = $weighted + w - $distance * next.weight
			}
			$weight = $weight + next.weight
			$position = $weighted / $weight + $distance
		}
		base = $weighted / $weight
		start = if backward {
			$end
		} else {
			root
		}
		var $result = desired.set(start, base + 0.F64) ?? []
		if backward and !$uniform {
			offsets = Solver.suffix_sums(rules.map(|r| r.gap))
			for j in 0..<rules.len() {
				rule = rules.get(j) ?? crash "chain rule"
				$result = $result.set(rule.right, base + (offsets.get(j) ?? 0)) ?? []
			}
			return Merged($result)
		}
		$distance = 0
		for i in 0..<rules.len() {
			index = if backward {
				rules.len() - 1 - i
			} else {
				i
			}
			rule = rules.get(index) ?? crash "chain rule"
			$distance = $distance + rule.gap
			$result = $result.set(rule.right, base + $distance) ?? []
		}
		Merged($result)
	}

	# Each rule brings a new leaf to the same center. Only the center's
	# position is needed to test the next rule. Defer moving the leaves.
	# A satisfied rule can stay out if it also holds after the sweep.
	inward : List({ position : F64, weight : F64 }), List(Constraint), List(F64) -> [Merged(List(F64)), General]
	inward = |variables, rules, desired| {
		if rules.len() < 2 or rules.len() >= variables.len() {
			return General
		}
		center = (rules.first() ?? crash "first rule").right
		if (rules.get(1) ?? crash "second rule").right != center {
			return General
		}
		hub = variables.get(center) ?? return General
		var $weight = hub.weight
		var $weighted = hub.weight * hub.position
		var $position = hub.position
		var $offset = 0.F64
		var $smallest = F64.highest
		var $largest = 0.F64
		var $next = 0.U64
		var $checked = False
		var $shifts = List.with_capacity(rules.len())
		var $active = List.with_capacity(rules.len())
		for rule in rules {
			if rule.right != center or rule.left == center or rule.gap <= 0 or !F64.is_finite(rule.gap) {
				return General
			}
			if !$checked and rule.left < $next {
				if !Solver.has_distinct_nodes(rules, variables.len(), center, Left) {
					return General
				}
				$checked = True
			}
			leaf = variables.get(rule.left) ?? return General
			$next = rule.left + 1
			if $position - leaf.position < rule.gap {
				$smallest = $smallest.min(rule.gap)
				$largest = $largest.max(rule.gap)
				delta = rule.gap - $offset
				if !F64.is_finite(delta) {
					return General
				}
				$weighted = leaf.position * leaf.weight + $weighted - delta * $weight
				$weight = leaf.weight + $weight
				$offset = $offset + delta
				$position = $weighted / $weight + $offset
				if delta != 0 {
					$shifts = $shifts.append(delta)
				}
				$active = $active.append($shifts.len())
			} else {
				$active = $active.append(0)
			}
		}
		shifts = $shifts
		# Each leaf needs only the shifts after its own merge. A
		# constant gap usually leaves no such shifts. For mixed signs,
		# bound the cost of replaying each distinct suffix directly.
		tail = shifts.drop_first(1)
		# If the merged gaps differ by at most a factor of two,
		# Sterbenz's lemma makes every difference exact. The center
		# takes each gap exactly and each leaf keeps the difference
		# between the current gap and the gap at its own merge.
		exact = $largest <= 2 * $smallest
		base = $weighted / $weight
		offsets = if exact {
			[]
		} else if tail.all(|x| x > 0) {
			Solver.suffix_sums(tail)
		} else if tail.all(|x| x < 0) {
			Solver.suffix_sums(tail.map(|x| 0 - x)).map(|x| 0 - x)
		} else if tail.len() <= 32 * rules.len() // tail.len() {
			tail.map_with_index(|_, i| tail.drop_first(i).fold(0.F64, |sum, x| sum + x))
		} else {
			match Solver.repeated_sums(tail) {
				Some(totals) => totals
				None => match RoundedShifts.offsets_at(tail, $largest, base) {
					Some(values) => values
					None => return General
				}
			}
		}
		var $result = desired.set(center, $position) ?? []
		for i in 0..<rules.len() {
			rule = rules.get(i) ?? crash "missing hub rule"
			at = $active.get(i) ?? crash "missing leaf"
			if at == 0 {
				if $position - (desired.get(rule.left) ?? 0) < rule.gap {
					return General
				}
			} else {
				shift = if exact {
					$offset - rule.gap
				} else {
					offsets.get(at - 1) ?? 0
				}
				$result = $result.set(rule.left, base + shift) ?? []
			}
		}
		Merged($result)
	}

	# Check all rules from the left block to the right one. Looking
	# through outgoing rules on the left or incoming rules on the right
	# finds exactly the same boundary. Preserve the original scan order
	# in the inexact case by always choosing the right block there.
	Origin : { id : U64, bias : F64 }
	widest : List(Constraint), EdgeIndex.Table, List(Member), U64, Origin, Origin, F64 -> F64
	widest = |rules, table, members, moving, left, right, initial| {
		var $delta = initial
		var $i = moving
		while $i < members.len() {
			start = table.offsets.get($i) ?? 0
			stop = table.offsets.get($i + 1) ?? start
			for slot in start..<stop {
				index = table.items.get(slot) ?? crash "missing incident constraint"
				edge = rules.get(index) ?? crash "missing constraint"
				source = members.get(edge.left) ?? crash "missing constraint source"
				target = members.get(edge.right) ?? crash "missing constraint target"
				if source.block == left.id and target.block == right.id {
					$delta = $delta.max(left.bias + source.offset + edge.gap - (right.bias + target.offset))
				}
			}
			$i = (members.get($i) ?? crash "missing member").next
		}
		$delta
	}

	# Once repeated sweeps cost more than building a work list, keep
	# a ring of incident rules per block. A block's index anchors its
	# ring. Each rule has two links, one for each end.
	boundaries : List(Constraint), List(Member) -> List(U64)
	boundaries = |rules, members| {
		n = members.len()
		var $links = List.repeat(0.U64, n + 2 * rules.len())
		for i in 0..<n {
			$links = $links.set(i, i) ?? []
		}
		for i in 0..<rules.len() {
			r = rules.get(i) ?? crash "missing rule"
			if r.left < n and r.right < n {
				a = (members.get(r.left) ?? crash "left end").block
				b = (members.get(r.right) ?? crash "right end").block
				if a != b {
					left = n + 2 * i
					right = left + 1
					$links = $links.set(left, $links.get(a) ?? crash "left ring") ?? []
					$links = $links.set(right, $links.get(b) ?? crash "right ring") ?? []
					$links = $links.set(a, left) ?? []
					$links = $links.set(b, right) ?? []
				}
			}
		}
		$links
	}

	Queues : { links : List(U64), base : U64, current : List(U64), later : List(U64) }

	recheck : List(Constraint), List(Member), U64, { left : U64, right : U64, left_seen : Bool, right_seen : Bool }, Queues -> Queues
	recheck = |ordered, members, at, pair, queues| {
		count = members.len()
		var $links = queues.links
		var $current = queues.current
		var $later = queues.later
		# A changed block can activate a later rule in
		# this sweep. Recheck its whole boundary next
		# sweep too, even if it merges again meanwhile.
		for side in 0..<2 {
			(anchor, visited) = if side == 0 {
				(pair.left, pair.left_seen)
			} else {
				(pair.right, pair.right_seen)
			}
			if !visited {
				var $prev = anchor
				var $link = $links.get(anchor) ?? crash "ring anchor"
				while $link != anchor {
					next = $links.get($link) ?? crash "ring link"
					# Old anchors and internal rules can never affect a merge.
					var $keep = False
					if $link >= count {
						slot = ($link - count) // 2
						edge = ordered.get(slot) ?? crash "boundary rule"
						source = members.get(edge.left) ?? crash "source"
						target = members.get(edge.right) ?? crash "target"
						if source.block != target.block {
							$keep = True
							if slot > at {
								$current = SlotSet.insert($current, queues.base, slot)
							}
							$later = SlotSet.insert($later, queues.base, slot)
						}
					}
					if $keep {
						$prev = $link
					} else {
						$links = $links.set($prev, next) ?? []
					}
					$link = next
				}
			}
		}
		# Splice the two rings by swapping successors.
		old = $links.get(pair.left) ?? crash "retained ring"
		$links = $links.set(pair.left, $links.get(pair.right) ?? crash "joined ring") ?? []
		$links = $links.set(pair.right, old) ?? []
		{ links: $links, base: queues.base, current: $current, later: $later }
	}

	## Project in deterministic constraint order, rechecking after merges.
	## A merged block stays rigid, so a conflicting or redundant requirement
	## inside a block may still need a correction by the caller.
	## Skip invalid indices and self-pairs. Callers supply positive weights.
	project : List({ position : F64, weight : F64 }), List(Constraint) -> List(F64)
	project = |variables, constraints| Solver.project_with_budget(variables, constraints, 3 * constraints.len())

	# Sort by the left position, preserving source order on ties.
	# Across all tied runs, allow at most one shift per rule on average.
	# Many inversions instead use stable numeric passes from the
	# least significant key to the most significant.
	mixed_order : List(Constraint), List(F64), (Constraint, Constraint -> [Before, Same, After]) -> List(Constraint)
	mixed_order = |rules, desired, compare| {
		position = |r| desired.get(r.left) ?? 0
		keys = rules.map(position)
		if !keys.all(F64.is_finite) {
			return rules.sort_with(compare)
		}
		var $budget = rules.len()
		var $sorted = List.with_capacity(rules.len())
		for k in RouteSort.by_value(keys) {
			rule = rules.get(k) ?? crash "missing constraint"
			var $at = $sorted.len()
			$sorted = $sorted.append(rule)
			while $at > 0 {
				prior = $sorted.get($at - 1) ?? crash "missing earlier constraint"
				if compare(prior, rule) != After {
					break
				}
				if $budget == 0 {
					# Preserve exact index comparisons even for invalid
					# references beyond the precision of an F64.
					if rules.any(|r| r.left > 9_007_199_254_740_992 or r.right > 9_007_199_254_740_992 or !F64.is_finite(r.gap)) {
						return rules.sort_with(compare)
					}
					by_key = |rs, key| RouteSort.by_value(rs.map(key)).map(|i| rs.get(i) ?? crash "missing constraint")
					gaps = by_key(rules, |r| 0 - r.gap)
					rights = by_key(gaps, |r| r.right.to_f64())
					lefts = by_key(rights, |r| r.left.to_f64())
					return by_key(lefts, position)
				}
				$budget = $budget - 1
				# Each shift writes into the slot just vacated. The
				# append above reserves the last slot of the run.
				$sorted = $sorted.set($at, prior) ?? []
				$at = $at - 1
			}
			if $at + 1 != $sorted.len() {
				$sorted = $sorted.set($at, rule) ?? []
			}
		}
		$sorted
	}

	# Order by position, then both endpoints, then largest gap first.
	order_constraints : List(Constraint), List(F64) -> List(Constraint)
	order_constraints = |constraints, desired| {
		constraint_order = |a, b| {
			a_key = desired.get(a.left) ?? 0
			b_key = desired.get(b.left) ?? 0
			if a_key < b_key {
				Before
			} else if a_key > b_key {
				After
			} else if a.left < b.left {
				Before
			} else if a.left > b.left {
				After
			} else if a.right < b.right {
				Before
			} else if a.right > b.right {
				After
			} else if a.gap > b.gap {
				Before
			} else if a.gap < b.gap {
				After
			} else {
				Same
			}
		}
		# A strictly decreasing run can be reversed without changing
		# ties. Mixed rules sort by the left coordinate first.
		var $ascending = True
		var $descending = True
		for i in 1..<constraints.len() {
			previous = constraints.get(i - 1) ?? crash "previous constraint"
			current = constraints.get(i) ?? crash "current constraint"
			if constraint_order(previous, current) == After {
				$ascending = False
			} else {
				$descending = False
			}
			if !$ascending and !$descending {
				break
			}
		}
		if $ascending {
			constraints
		} else if $descending {
			constraints.rev()
		} else {
			Solver.mixed_order(constraints, desired, constraint_order)
		}
	}

	# Limit contiguous scans before switching to the changing boundary.
	# Tests compare both schedules with identical arithmetic and rule order.
	project_with_budget : List({ position : F64, weight : F64 }), List(Constraint), U64 -> List(F64)
	project_with_budget = |variables, constraints, budget| {
		count = variables.len()
		desired = variables.map(|v| v.position)
		# Already satisfied variables pass through without any block storage.
		if !constraints.any(|c| c.left < count and c.right < count and c.left != c.right and (desired.get(c.right) ?? 0) - (desired.get(c.left) ?? 0) < c.gap) {
			return desired
		}
		ordered = Solver.order_constraints(constraints, desired)
		match Solver.chain(variables, ordered, desired) {
			Merged(result) => return result
			General => {}
		}
		match Solver.inward(variables, ordered, desired) {
			Merged(result) => return result
			General => {}
		}
		# Logical offsets are signed sums along paths in the tree of
		# accepted rules, even when a wider parallel rule sets the gap.
		# If all gaps are multiples of 2^-16, with each scaled path
		# bounded by 2^49, rebasing even the intermediate differences
		# stays within the 53 exact integer bits of an F64. Otherwise
		# retain the original order of additions to every member.
		limit = 562949953421312.F64 / count.to_f64()
		exact = ordered.all(
			|rule| {
				scaled = rule.gap * 65536
				scaled.abs() <= limit and scaled.to_i64_wrap().to_f64() == scaled
			},
		)
		edges = ordered.map(|c| { from: c.left, to: c.right })
		incoming = EdgeIndex.build(count, edges, False)
		outgoing = EdgeIndex.build(count, edges, True)
		# Weigh a block by both members and incident rules. The first
		# rule touching it bounds how far to rewind after a merge.
		var $blocks = variables.map_with_index(
			|v, i| {
				in_start = incoming.offsets.get(i) ?? 0
				in_count = (incoming.offsets.get(i + 1) ?? in_start) - in_start
				out_start = outgoing.offsets.get(i) ?? 0
				out_count = (outgoing.offsets.get(i + 1) ?? out_start) - out_start
				first_in = if in_count == 0 {
					ordered.len()
				} else {
					incoming.items.get(in_start) ?? 0
				}
				first_out = if out_count == 0 {
					ordered.len()
				} else {
					outgoing.items.get(out_start) ?? 0
				}
				{ tail: i, weight: v.weight, weighted: v.position * v.weight, bias: 0.F64, mass: in_count + out_count + 1, first: first_in.min(first_out) }
			},
		)
		var $members = variables.map_with_index(|_, i| { block: i, offset: 0.F64, next: count })
		var $start = 0.U64
		var $stop = ordered.len()
		var $budget = budget
		var $links = []
		var $base = 0.U64
		var $current = []
		var $later = []
		# Each productive sweep reduces the number of blocks. A rule
		# before the first incident index of any merged block has not
		# changed. A rule beyond the last unmerged pair is internal
		# forever. Preserve the order of everything in between.
		for sweep in 0..<count {
			if $links.is_empty() {
				if $stop - $start > $budget {
					$links = Solver.boundaries(ordered, $members)
					{ base, words } = SlotSet.empty(ordered.len())
					$base = base
					$current = words
					$later = words
					for slot in $start..<$stop {
						$current = SlotSet.toggle($current, { base, slot })
					}
				} else {
					$budget = $budget - ($stop - $start)
				}
			}
			sparse = !$links.is_empty()
			# Once we use the rings, first records the last sweep that
			# visited this block. Initial rule indices never exceed len.
			stamp = ordered.len() + 1 + sweep
			var $rewind = ordered.len()
			var $live_end = $start
			var $cursor = $start
			while $cursor < $stop {
				at = if sparse {
					if $current.first() == Ok(0) {
						break
					}
					slot = SlotSet.first_slot($current, $base)
					$current = SlotSet.toggle($current, { base: $base, slot })
					slot
				} else {
					$cursor
				}
				$cursor = at + 1
				rule = ordered.get(at) ?? crash "rule within sweep"
				if rule.left < count and rule.right < count and rule.left != rule.right {
					a = $members.get(rule.left) ?? crash "missing left member"
					b = $members.get(rule.right) ?? crash "missing right member"
					if a.block != b.block {
						lhs = $blocks.get(a.block) ?? crash "missing left block"
						rhs = $blocks.get(b.block) ?? crash "missing right block"
						left = Solver.position_of(lhs, a, desired.get(rule.left) ?? 0)
						right = Solver.position_of(rhs, b, desired.get(rule.right) ?? 0)
						if right - left < rule.gap {
							first = lhs.first.min(rhs.first)
							$rewind = $rewind.min(first)
							# The logical left origin and weighted sum are independent
							# of which list is shorter. Each moved member joins a
							# block at least twice as heavy when rebasing is exact.
							swap = exact and lhs.mass < rhs.mass
							(root, moving, tail, new_tail, table) = if swap {
								(b.block, a.block, rhs.tail, lhs.tail, outgoing)
							} else {
								(a.block, b.block, lhs.tail, rhs.tail, incoming)
							}
							delta = Solver.widest(ordered, table, $members, moving, { id: a.block, bias: lhs.bias }, { id: b.block, bias: rhs.bias }, lhs.bias + a.offset + rule.gap - (rhs.bias + b.offset))
							# Keep the retained list's stored offsets unchanged. Only
							# members on the moving list need a new representative.
							(bias, shift) = if swap {
								(rhs.bias + delta, lhs.bias - (rhs.bias + delta))
							} else {
								(lhs.bias, rhs.bias + delta - lhs.bias)
							}
							var $i = moving
							while $i < count {
								member = $members.get($i) ?? crash "missing member"
								$members = $members.set($i, { ..member, block: root, offset: member.offset + shift }) ?? []
								$i = member.next
							}
							last = $members.get(tail) ?? crash "missing block tail"
							$members = $members.set(tail, { ..last, next: moving }) ?? []
							if sparse {
								updated = Solver.recheck(
									ordered,
									$members,
									at,
									{
										left: a.block,
										right: b.block,
										left_seen: lhs.first == stamp,
										right_seen: rhs.first == stamp,
									},
									{ links: $links, base: $base, current: $current, later: $later },
								)
								$links = updated.links
								$current = updated.current
								$later = updated.later
							}
							$blocks = $blocks.set(
								root,
								{
									tail: new_tail,
									weight: lhs.weight + rhs.weight,
									weighted: lhs.weighted + rhs.weighted - delta * rhs.weight,
									bias,
									mass: lhs.mass + rhs.mass,
									first: if sparse {
										stamp
									} else {
										first
									},
								},
							) ?? []
						} else {
							$live_end = at + 1
						}
					}
				}
			}
			if sparse {
				if $later.first() == Ok(0) {
					break
				}
				empty = $current
				$current = $later
				$later = empty
				$start = 0
				$stop = ordered.len()
			} else {
				if $rewind >= $live_end {
					break
				}
				$start = $rewind
				$stop = $live_end
			}
		}
		blocks = $blocks
		$members.map_with_index(|member, i| Solver.position_of(blocks.get(member.block) ?? crash "missing final block", member, desired.get(i) ?? 0))
	}
}

## Already-feasible input passes through unchanged — no variable moves.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 20, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }],
) == [0, 20]

## Two equal-weight variables both at 0 needing a gap of 10 split the
## movement equally: -5 and +5.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 0, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }],
) == [0 - 5, 5]

## Unequal weights share movement inversely: weight 3 and weight 1, both at
## 0 with gap 8, minimize 3a^2 + b^2 under b - a = 8 at a = -2, b = 6 — the
## heavy variable moves 2, the light one 6, and the weighted average holds.
expect Solver.project(
	[{ position: 0, weight: 3 }, { position: 0, weight: 1 }],
	[{ left: 0, right: 1, gap: 8 }],
) == [0 - 2, 6]

## A chain of three at 0 with two gaps of 10 spreads symmetrically about
## the middle variable: -10, 0, +10.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 0, weight: 1 }, { position: 0, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }, { left: 1, right: 2, gap: 10 }],
) == [0 - 10, 0, 10]

## A merge leaves a distant constraint satisfied. With desired 0, 100, 1,
## constraint (0,1) starts satisfied, but merging 1 with 2 pulls 1 down to
## (100 + 1 - 10) / 2 = 45.5. Both constraints hold in the optimum
## 0, 45.5, 55.5 — and (0,1) survives because 45.5 - 0 >= 10.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 100, weight: 1 }, { position: 1, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }, { left: 1, right: 2, gap: 10 }],
) == [0, 45.5, 55.5]

## Order preservation property: after projection every constraint holds,
## so each left variable sits strictly below its right one.
expect {
	constraints = [
		{ left: 0, right: 1, gap: 2 },
		{ left: 1, right: 2, gap: 2 },
		{ left: 0, right: 3, gap: 1 },
	]
	result = Solver.project(
		[
			{ position: 5, weight: 1 },
			{ position: 3, weight: 2 },
			{ position: 4, weight: 1 },
			{ position: 3.5, weight: 1 },
		],
		constraints,
	)
	constraints.fold(
		True,
		|ok, c| {
			left_pos = result.get(c.left) ?? 0
			right_pos = result.get(c.right) ?? 0
			ok and right_pos - left_pos >= c.gap and left_pos < right_pos
		},
	)
}

## Determinism: identical input produces identical output, bit for bit.
expect {
	variables = [{ position: 9, weight: 2 }, { position: 1, weight: 1 }, { position: 4, weight: 3 }]
	constraints = [{ left: 0, right: 1, gap: 3 }, { left: 1, right: 2, gap: 3 }]
	Solver.project(variables, constraints) == Solver.project(variables, constraints)
}

## Constraints already in canonical order take the fast path, while the same
## constraints in another order are sorted and produce the identical result.
expect {
	variables = [{ position: 0, weight: 1 }, { position: 0, weight: 1 }, { position: 0, weight: 1 }]
	ordered = [
		{ left: 0, right: 1, gap: 4 },
		{ left: 0, right: 2, gap: 8 },
		{ left: 1, right: 2, gap: 4 },
	]
	shuffled = [ordered.get(2)?, ordered.get(0)?, ordered.get(1)?]
	Solver.project(variables, ordered) == Solver.project(variables, shuffled) and Solver.project(variables, ordered) == Solver.project(variables, ordered.rev())
}

## Empty variables are defined: constraints referencing nothing are skipped
## and the result is empty.
expect Solver.project([], [{ left: 0, right: 1, gap: 5 }]) == []

## Empty constraints move nothing.
expect Solver.project([{ position: 7, weight: 2 }], []) == [7]

## Out-of-range constraint indices are skipped defensively, leaving valid
## variables untouched.
expect Solver.project(
	[{ position: 1, weight: 1 }, { position: 2, weight: 1 }],
	[{ left: 0, right: 9, gap: 4 }],
) == [1, 2]

## Two already merged pairs must use the widest requirement crossing
## both blocks, even when a shorter one triggered their merge.
expect {
	vars = List.repeat({ position: 0.F64, weight: 1.F64 }, 4)
	rules = [{ left: 0, right: 1, gap: 2.F64 }, { left: 2, right: 3, gap: 3 }, { left: 3, right: 0, gap: 5 }, { left: 3, right: 1, gap: 10 }]
	result = Solver.project(vars, rules)
	result.len() == 4 and rules.all(|r| (result.get(r.right) ?? 0) - (result.get(r.left) ?? 0) >= r.gap)
}

## The last constraint activates the preceding one on every sweep.
## The final displacement keeps the sum of the positions unchanged.
expect {
	variables = List.repeat(0, 16).map_with_index(|_, i| { position: i.to_f64(), weight: 1.F64 })
	rules = List.repeat(0, 15).map_with_index(
		|_, i| {
			left: i,
			right: i + 1,
			gap: if i == 14 {
				17.F64
			} else {
				1
			},
		},
	)
	Solver.project(variables, rules) == variables.map_with_index(
		|v, i| if i == 15 {
			30.F64
		} else {
			v.position - 1
		},
	)
}

## Inward edges keep absorbing the block with the most incident rules.
## Choosing its representative still splits all four gaps symmetrically.
expect {
	variables = List.repeat({ position: 0.F64, weight: 1.F64 }, 5)
	rules = [1.U64, 2, 3, 4].map(|i| { left: i, right: 0, gap: 5.F64 })
	Solver.project(variables, rules) == [4, -1, -1, -1, -1]
}

## Each prepended link adds 0.1 to the existing offsets. Multiplying
## the count by 0.1 would change the rounded endpoint of this path.
expect {
	variables = List.repeat({ position: 0.F64, weight: 1.F64 }, 11)
	rules = List.repeat(0, 10).map_with_index(|_, i| { left: i + 1, right: i, gap: 0.1.F64 })
	extra = { left: 0.U64, right: 0.U64, gap: 0.25.F64 }
	bits = |xs| xs.map(|x| x.to_bits())
	result = Solver.project(variables, rules)
	bits(result) == bits(Solver.project(variables, rules.append(extra)))
		and result.first() == Ok(0.4999999999999998.F64)
}

## A gap between satisfied neighbors separates two independent runs.
expect {
	variables = [0.F64, 0, 20, 20].map(|position| { position, weight: 1.F64 })
	rules = [0.U64, 1, 2].map(|i| { left: i, right: i + 1, gap: 2.F64 })
	Solver.project(variables, rules) == [-1, 1, 19, 21]
}

## Two edges enter a heavier block. The second one sets the shift even
## though the first one triggers the merge. Another prepend tests the
## resulting offsets when the old right block is again the larger one.
expect {
	vars = List.repeat({ position: 0.F64, weight: 1.F64 }, 5)
	rules = [
		{ left: 0, right: 1, gap: 2.F64 },
		{ left: 1, right: 2, gap: 3 },
		{ left: 3, right: 0, gap: 4 },
		{ left: 3, right: 1, gap: 10 },
		{ left: 4, right: 3, gap: 1 },
	]
	Solver.project(vars, rules) == [2, 4, 7, -6, -7]
}

## Two independent chains each have a final gap that moves the entire
## chain. Their active rules are far apart in the ordered list.
expect {
	n = 160.U64
	variables = List.repeat(0, n).map_with_index(|_, i| { position: i.to_f64(), weight: 1.F64 })
	rules = List.repeat(0, n - 1).map_with_index(|_, i| i)
		.keep_if(|i| i != 79)
		.map(
			|i| {
				left: i,
				right: i + 1,
				gap: if i % 80 == 78 {
					81.F64
				} else {
					1
				},
			},
		)
	expected = variables.map_with_index(
		|v, i| if i % 80 == 79 {
			v.position + 79
		} else {
			v.position - 1
		},
	)
	Solver.project(variables, rules) == expected
		and Solver.project_with_budget(variables, rules, 0) == expected
		and Solver.project_with_budget(variables, rules, U64.highest) == expected
}

## A merge can activate a later edge in the same sweep. Parallel
## constraints and a second merge at that edge must use the same order
## as a full scan, even when gaps have no short binary representation.
expect {
	vars = [0.F64, 1, 2, 3, 4, 5].map(|position| { position, weight: 1.F64 })
	rules = [
		{ left: 0, right: 1, gap: 1 },
		{ left: 1, right: 2, gap: 3.1 },
		{ left: 2, right: 3, gap: 1 },
		{ left: 2, right: 3, gap: 0.75 },
		{ left: 3, right: 4, gap: 1 },
		{ left: 4, right: 5, gap: 1.25 },
	]
	bits = |budget| Solver.project_with_budget(vars, rules, budget).map(|v| v.to_bits())
	bits(0) == bits(U64.highest) and bits(1) == bits(U64.highest)
}

## Ties at the same position use both endpoints and descending gaps.
## Swapping adjacent gaps uses the local repair. Shuffling all the
## rules exceeds its budget and exercises all four stable passes.
expect {
	positions = List.repeat(0.F64, 52)
	ids = List.repeat(0, 384).map_with_index(|_, i| i)
	expected = ids.map(
		|i| {
			left: i / 8,
			right: i / 8 + 1 + (i % 8) / 2,
			gap: if i % 2 == 0 {
				2.F64
			} else {
				1.5
			},
		},
	)
	swapped = ids.map(|i| expected.get(i.bitwise_xor(1)) ?? crash "swapped rule")
	shuffled = ids.map(|i| expected.get((157 * i) % 384) ?? crash "shuffled rule")
	Solver.order_constraints(swapped, positions) == expected
		and Solver.order_constraints(shuffled, positions) == expected
}

## A smaller gap can already be satisfied after earlier merges.
## A self-pair forces the general solver to check each rule again.
expect {
	variables = [{ position: 0.F64, weight: 17.F64 }, { position: 0.2, weight: 8 }, { position: 0.4, weight: 23 / 3 }, { position: 0.6, weight: 16 }]
	rules = [{ left: 0.U64, right: 1.U64, gap: 0.3.F64 }, { left: 1, right: 2, gap: 0.2 }, { left: 2, right: 3, gap: 0.1 }]
	bits = |rs| Solver.project(variables, rs).map(|x| x.to_bits())
	bits(rules) == bits(rules.append({ left: 0, right: 0, gap: 0.1 }))
}

## Keep both parities on ties and carry each suffix across changes
## of exponent, including the transition from subnormal to normal.
expect {
	tiny = F64.from_bits(1)
	half = F64.from_bits((970.U64).shl_wrap(52))
	ids = List.repeat({}, 83).map_with_index(|_, i| i)
	mixed = ids.map(|i| (i * 37 % 239 + 1).to_f64() / 100)
	cases = [
		[tiny, F64.from_bits(4503599627370495), tiny, tiny],
		[tiny, 1, half, half].concat(ids.map(|i| (i + 1).to_f64() / 1024)),
		ids.map(|i| (i + 1).to_f64() / 10 - i.to_f64() / 10),
		[1, half, half, half, half],
		[half, half, 1, half, half, 0.5, 0.5, 2, half, half],
		[F64.highest, F64.highest, 1, 1],
		mixed,
		ids.map(|i| (1 + i % 7).to_f64() / 10),
	]
	cases.all(
		|gaps| {
			sums = Solver.suffix_sums(gaps)
			expected = gaps.map_with_index(|_, k| gaps.drop_first(k).fold(0.F64, |acc, x| acc + x))
			sums.map(|x| x.to_bits()) == expected.map(|x| x.to_bits())
		},
	)
}

## Changed gaps at one center can move older leaves repeatedly.
## Compare every position, including leaves that never joined.
expect {
	ids = List.repeat({}, 240).map_with_index(|_, i| i)
	vars = List.repeat({ position: 0.F64, weight: 1.F64 }, 241)
	[ids.map(|i| i.to_f64() / 10 + 0.1), ids.map(|i| (240 - i).to_f64() / 10), ids.map(|i| (100 + i * 37 % 100).to_f64() / 10)].all(
		|gaps| {
			rules = gaps.map_with_index(|gap, i| { left: i + 1, right: 0.U64, gap })
			ref = Solver.project(vars, rules.append({ left: 0, right: 0, gap: 0.1 }))
			match Solver.inward(vars, rules, List.repeat(0, vars.len())) {
				Merged(actual) => actual.map(|x| x.to_bits()) == ref.map(|x| x.to_bits())
				General => False
			}
		},
	)
}

## Node numbers need not follow the order of merges. Compare both
## paths with the general solver, including every rounded addition.
expect {
	ids = [1.U64, 0, 3, 2, 5, 4]
	vs = ids.map(|i| { position: i.to_f64() / 100, weight: 1.F64 })
	desired = vs.map(|v| v.position)
	chain = ids.drop_first(1).map_with_index(|left, i| { left, right: ids.get(i) ?? crash "missing node", gap: 0.1.F64 })
	hub = chain.map(|r| { ..r, right: 1 })
	same = |rules, result| match result {
		Merged(actual) => {
			expected = Solver.project(vs, rules.append({ left: 0, right: 0, gap: 0.1 }))
			actual.map(|x| x.to_bits()) == expected.map(|x| x.to_bits())
		}
		General => False
	}
	same(chain, Solver.chain(vs, chain, desired)) and same(hub, Solver.inward(vs, hub, desired))
}

## Reject a return to the first node or a second visit to a leaf.
expect {
	vs = List.repeat({ position: 0.F64, weight: 1.F64 }, 5)
	desired = List.repeat(0.F64, vs.len())
	cycle = [{ left: 2.U64, right: 0.U64, gap: 0.1.F64 }, { left: 3, right: 2, gap: 0.1 }, { left: 0, right: 3, gap: 0.1 }]
	hub = [0.U64, 2, 0].map(|left| { left, right: 1.U64, gap: 0.1.F64 })
	Solver.chain(vs, cycle, desired) == General and Solver.inward(vs, hub, desired) == General
}

## Starting a suffix partway through a repeating sequence must keep
## its phase, even when the final period is incomplete.
expect {
	ids = List.repeat({}, 127).map_with_index(|_, i| i)
	[2.U64, 3, 5, 8].all(
		|period| {
			steps = ids.map(|i| (i % period).to_f64() / 10 - 0.1)
			match Solver.repeated_sums(steps) {
				Some(sums) => sums.map(|x| x.to_bits()) == ids.map(|i| steps.drop_first(i).fold(0.F64, |sum, x| sum + x).to_bits())
				None => False
			}
		},
	)
}

## Every leaf joins. Force the general solver with a self-pair
## and compare the position of every member, including the center.
expect {
	vars = List.repeat({}, 259).map_with_index(|_, i| { position: 6 * i.to_f64(), weight: 1.F64 })
	rules = vars.map_with_index(|_, i| { left: i, right: 0.U64, gap: (i.times_wrap(11400714819323198485) % 523 + 1).to_f64() / 100 }).drop_first(1)
	[
		rules,
		# Span 117 exponents, including almost exact cancellation.
		rules.map(
			|r| {
				bits = (r.left + 1).times_wrap(6364136223846793005).plus_wrap(1442695040888963407).shr_zf_wrap(11)
				exp = (907 + bits % 117).shl_wrap(52)
				{ ..r, gap: F64.from_bits(exp.plus_wrap(bits % 17).minus_wrap(8)) }
			},
		),
		rules.map(|r| { ..r, gap: r.gap * 1.0e-300 }),
		rules.map(
			|r| if r.left % 7 < 4 {
				{ ..r, gap: r.gap * 1.0e-100 }
			} else r,
		),
	].all(
		|input| {
			ref = Solver.project(vars, input.append({ left: 0, right: 0, gap: 0.1 }))
			match Solver.inward(vars, input, vars.map(|v| v.position)) {
				Merged(actual) => actual.map(|x| x.to_bits()) == ref.map(|x| x.to_bits())
				General => False
			}
		},
	)
}
