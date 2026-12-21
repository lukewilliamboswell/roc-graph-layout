import EdgeIndex
import SlotSet

# Non-loop separations between merged variables. Adjacency tables use
# compact slots. Only the original rule indices leave this module.
SeparationGraph :: {}.{
	Rule : { index : U64, left : U64, right : U64, gap : F64 }
	Bound : { lo : F64, hi : F64 }

	# Kosaraju's two walks use explicit stacks even on a single long ring.
	# Finish a vertex only after consuming its entire outgoing row.
	components : U64, List(Rule), EdgeIndex.Table, EdgeIndex.Table -> { roots : List(U64), local : List(U64), sizes : List(U64) }
	components = |n, rules, outgoing, incoming| {
		var $seen = List.repeat(False, n)
		var $next = outgoing.offsets
		var $finished = List.with_capacity(n)
		var $stack = List.with_capacity(n)
		for start in 0..<n {
			if !($seen.get(start) ?? True) {
				$stack = $stack.append(start)
				$seen = $seen.set(start, True) ?? []
				while !$stack.is_empty() {
					node = $stack.last() ?? crash "empty DFS stack"
					pos = $next.get(node) ?? crash "missing cursor"
					if pos == (outgoing.offsets.get(node + 1) ?? pos) {
						$stack = $stack.drop_last(1)
						$finished = $finished.append(node)
					} else {
						$next = $next.set(node, pos + 1) ?? []
						slot = outgoing.items.get(pos) ?? crash "missing outgoing rule"
						to = (rules.get(slot) ?? crash "missing rule").right
						if !($seen.get(to) ?? True) {
							$seen = $seen.set(to, True) ?? []
							$stack = $stack.append(to)
						}
					}
				}
			}
		}
		var $root = List.repeat(n, n)
		var $local = List.repeat(n, n)
		var $sizes = List.repeat(0.U64, n)
		for i in 0..<n {
			start = $finished.get(n - 1 - i) ?? crash "missing finished vertex"
			if $root.get(start) == Ok(n) {
				$root = $root.set(start, start) ?? []
				$stack = $stack.append(start)
				while !$stack.is_empty() {
					node = $stack.last() ?? crash "empty reverse stack"
					$stack = $stack.drop_last(1)
					for slot in EdgeIndex.items(incoming, node) {
						from = (rules.get(slot) ?? crash "missing rule").left
						if $root.get(from) == Ok(n) {
							$root = $root.set(from, start) ?? []
							$stack = $stack.append(from)
						}
					}
				}
			}
			# Visit every component's vertices in reverse finish order,
			# numbering them densely for the signed constraint checks.
			root = $root.get(start) ?? crash "missing component"
			count = $sizes.get(root) ?? crash "missing component count"
			$local = $local.set(start, count) ?? []
			$sizes = $sizes.set(root, count + 1) ?? []
		}
		{ roots: $root, local: $local, sizes: $sizes }
	}

	# Sum magnitudes in units of the smallest subnormal. Every finite F64
	# fits in 2098 bits, so even a U64 count of them fits in 34 words.
	# Adding the two parts separately lets a carry cross word boundaries.
	add_word : List(U64), U64, U64 -> List(U64)
	add_word = |words, start, value| {
		var $sum = words
		var $at = start
		var $carry = value
		while $carry != 0 {
			prev = $sum.get($at) ?? crash "sum exceeds 34 words"
			next = prev.plus_wrap($carry)
			$sum = $sum.set($at, next) ?? []
			$carry = if next < prev {
				1
			} else {
				0
			}
			$at = $at + 1
		}
		$sum
	}

	add_gap : List(U64), F64 -> List(U64)
	add_gap = |words, gap| {
		bits = gap.abs().to_bits()
		exp = bits.shr_zf_wrap(52)
		implicit = (1.U64).shl_wrap(52)
		fraction = bits.bitwise_and(implicit - 1)
		mantissa = if exp == 0 {
			fraction
		} else {
			fraction + implicit
		}
		shift = exp.max(1) - 1
		offset = (shift % 64).to_u8_wrap()
		low = SeparationGraph.add_word(words, shift // 64, mantissa.shl_wrap(offset))
		if offset == 0 {
			low
		} else {
			SeparationGraph.add_word(low, shift // 64 + 1, mantissa.shr_zf_wrap(64 - offset))
		}
	}

	# A single ring needs only the sign of its total gap. Compare exact
	# sums so a small gap survives cancellation and even an overflowing
	# partial sum cannot hide a contradiction.
	positive_ring : List(Rule), List(U64) -> Bool
	positive_ring = |rules, slots| {
		var $plus = List.repeat(0.U64, 34)
		var $minus = List.repeat(0.U64, 34)
		for slot in slots {
			gap = (rules.get(slot) ?? crash "missing ring edge").gap
			if gap > 0 {
				$plus = SeparationGraph.add_gap($plus, gap)
			} else {
				$minus = SeparationGraph.add_gap($minus, gap)
			}
		}
		for i in 0..<34 {
			a = $plus.get(33 - i) ?? 0
			b = $minus.get(33 - i) ?? 0
			if a != b {
				return a > b
			}
		}
		False
	}

	# In a directed cactus, cycles may meet at vertices but share no
	# edges. Grow a tree from any vertex in the component. Each extra
	# edge must close a path up the tree. A consumed tree edge can never
	# be used again, so even an unsuccessful check takes linear time.
	# These paths give all the simple cycles: each tree edge can be
	# balanced only by the one return crossing its subtree boundary.
	disjoint_cycles : U64, List(Rule), EdgeIndex.Table -> [Clear, Conflict(U64), Unknown]
	disjoint_cycles = |size, rules, outgoing| {
		unseen = rules.len()
		used = unseen + 1
		var $parent = List.repeat(unseen, size).set(0, used) ?? []
		var $queue = List.with_capacity(size).append(0.U64)
		var $head = 0.U64
		var $result = Clear
		while $head < $queue.len() {
			node = $queue.get($head) ?? crash "missing queued vertex"
			$head = $head + 1
			for slot in EdgeIndex.items(outgoing, node) {
				r = rules.get(slot) ?? crash "missing internal rule"
				if $parent.get(r.right) == Ok(unseen) {
					$parent = $parent.set(r.right, slot) ?? []
					$queue = $queue.append(r.right)
				} else {
					# A pair of opposite rules needs only a comparison,
					# with no temporary list or rounded sum.
					prev = $parent.get(node) ?? used
					if prev >= unseen {
						return Unknown
					}
					parent = rules.get(prev) ?? crash "missing tree edge"
					$parent = $parent.set(node, used) ?? []
					var $last = r.index.max(parent.index)
					positive = if parent.left == r.right {
						r.gap > 0 - parent.gap
					} else {
						var $cycle = [slot, prev]
						var $at = parent.left
						while $at != r.right {
							next = $parent.get($at) ?? used
							if next >= unseen {
								return Unknown
							}
							edge = rules.get(next) ?? crash "missing tree path"
							$parent = $parent.set($at, used) ?? []
							$cycle = $cycle.append(next)
							$last = $last.max(edge.index)
							$at = edge.left
						}
						SeparationGraph.positive_ring(rules, $cycle)
					}
					if positive {
						# Preserve the ordered sweep's choice between
						# competing contradictions.
						if $result != Clear {
							return Unknown
						}
						$result = Conflict($last)
					}
				}
			}
		}
		$result
	}

	# Vertices are numbered in reverse DFS finishing order, so tree and
	# forward edges can propagate signed distances in one sweep. Sweep
	# back as well, then accept only if the candidate meets every rule.
	proves_feasible : U64, List(Rule), EdgeIndex.Table -> Bool
	proves_feasible = |size, rules, outgoing| {
		var $dist = List.repeat(0.F64, size)
		for reverse in [False, True] {
			for i in 0..<size {
				node = if reverse {
					size - 1 - i
				} else {
					i
				}
				left = $dist.get(node) ?? crash "missing source"
				for slot in EdgeIndex.items(outgoing, node) {
					r = rules.get(slot) ?? crash "missing outgoing edge"
					value = left + r.gap
					if value > ($dist.get(r.right) ?? 0) {
						$dist = $dist.set(r.right, value) ?? []
					}
				}
			}
		}
		for r in rules {
			left = $dist.get(r.left) ?? crash "missing left distance"
			right = $dist.get(r.right) ?? crash "missing right distance"
			sum = left + r.gap
			if !F64.is_finite(sum) or sum > right {
				return False
			}
			if sum == right {
				# FastTwoSum: subtract the larger magnitude first. A
				# discarded positive residual would break this equality.
				if left.abs() >= r.gap.abs() {
					if r.gap > sum - left {
						return False
					}
				} else if left > sum - r.gap {
					return False
				}
			}
		}
		True
	}

	# Sweep nonnegative gaps in dependency order before checking returns.
	# Number just this component's vertices so independent problems don't
	# each allocate tables for the whole graph.
	mixed_conflict : U64, List(Rule) -> [None, Some(U64)]
	mixed_conflict = |size, rules| {
		all_edges = EdgeIndex.build(size, rules.map(|r| { from: r.left, to: r.right }), True)
		match SeparationGraph.disjoint_cycles(size, rules, all_edges) {
			Clear => return None
			Conflict(index) => return Some(index)
			Unknown if SeparationGraph.proves_feasible(size, rules, all_edges) => return None
			Unknown => {}
		}
		# Kahn's initial queue breaks ties by vertex number. Keep the
		# first-source order here so the diagnostic selected among
		# multiple positive cycles does not depend on DFS order.
		var $rank = List.repeat(size, size)
		var $count = 0.U64
		for r in rules {
			if $rank.get(r.left) == Ok(size) {
				$rank = $rank.set(r.left, $count) ?? []
				$count = $count + 1
			}
		}
		rank = $rank
		forward = rules.keep_if(|r| r.gap >= 0)
		links = forward.map(|r| { from: rank.get(r.left) ?? crash "missing source", to: rank.get(r.right) ?? crash "missing target" })
		outgoing = EdgeIndex.build(size, links, True)
		var $dist = List.repeat(0.F64, size)
		var $pred = List.repeat(rules.len(), size)
		# Indices refer to the same list throughout the relaxation.
		ordered = match EdgeIndex.topological_order(size, links, outgoing) {
			Err(Cyclic) => rules
			Ok(order) => {
				var $rows = List.with_capacity(rules.len())
				for node in order {
					for slot in EdgeIndex.items(outgoing, node) {
						$rows = $rows.append(forward.get(slot) ?? crash "missing forward rule")
					}
				}
				for r in rules {
					if r.gap < 0 {
						$rows = $rows.append(r)
					}
				}
				$rows
			}
		}
		# An unchanged source cannot improve a rule a second time. Once
		# the first pass finishes, queue only the affected outgoing rows
		# in sweep order. This preserves the last change in every pass.
		var $pending = { current: [], later: [] }
		var $base = 0.U64
		var $cursor = []
		var $rows = { offsets: [], items: [] }
		var $epoch = 0.U64
		var $jump = []
		var $path = []
		for round in 0..<size {
			if round == 1 {
				# The first pass may already have found a contradiction.
				# Build the queue only when a second pass is necessary.
				{ base, words } = SlotSet.empty(ordered.len())
				$base = base
				var $initial = words
				for slot in 0..<ordered.len() {
					r = ordered.get(slot) ?? crash "missing initial rule"
					prev = $pred.get(r.left) ?? ordered.len()
					# Revisit a rule if the last update to its source
					# followed it in the initial sweep.
					if prev < ordered.len() and prev > slot {
						$initial = SlotSet.insert($initial, base, slot)
					}
				}
				$pending = { current: $initial, later: words }
				$rows = EdgeIndex.build(size, ordered.map(|r| { from: r.left, to: r.right }), True)
				$cursor = List.repeat({ round: 0.U64, start: 0.U64 }, size)
				$jump = List.repeat({ epoch: size, stop: size }, size)
				$path = List.with_capacity(size)
			}
			var $changed = size
			var $next = 0.U64
			while (round == 0 and $next < ordered.len()) or ($pending.current.first() ?? 0) != 0 {
				slot = if round == 0 {
					$next = $next + 1
					$next - 1
				} else {
					hit = SlotSet.first_slot($pending.current, $base)
					$pending = { current: SlotSet.toggle($pending.current, { base: $base, slot: hit }), later: $pending.later }
					hit
				}
				r = ordered.get(slot) ?? crash "missing signed rule"
				value = ($dist.get(r.left) ?? 0) + r.gap
				if value > ($dist.get(r.right) ?? 0) {
					$dist = $dist.set(r.right, value) ?? []
					old = $pred.get(r.right) ?? ordered.len()
					# Parallel rules change the diagnostic index but leave
					# the path intact when they share a predecessor.
					if old != ordered.len() and old != slot and (ordered.get(old) ?? crash "missing prior rule").left != r.left {
						$epoch = round
					}
					$pred = $pred.set(r.right, slot) ?? []
					$changed = r.right
					if round > 0 {
						row = EdgeIndex.items($rows, r.right)
						cursor = $cursor.get(r.right) ?? crash "missing signed row"
						update = SeparationGraph.schedule($pending, $base, row, cursor, round, slot)
						$pending = update.pending
						$cursor = $cursor.set(r.right, update.cursor) ?? []
					}
				}
			}
			if $changed == size {
				break
			}
			$pending = { current: $pending.later, later: $pending.current }
			# Follow predecessors until a cycle or the end of an open path.
			# Remember open paths only. Extending one at its end leaves
			# every shortcut to that end valid. Replacing a predecessor
			# invalidates all shortcuts. Each step covers at least one
			# link, so after size steps we must be inside a cycle. Sum
			# the original rules to recover its exact sign and index.
			var $node = $changed
			for _ in 0..<size {
				prev = $pred.get($node) ?? ordered.len()
				if prev == ordered.len() {
					break
				}
				if round > 0 {
					$path = $path.append($node)
				}
				$node = match $jump.get($node) {
					Ok(jump) if jump.epoch == $epoch => jump.stop
					_ => (ordered.get(prev) ?? crash "missing predecessor rule").left
				}
			}
			if $pred.get($node) != Ok(ordered.len()) {
				entry = $node
				var $last = 0.U64
				var $cycle = []
				for _ in 0..<size {
					prev = $pred.get($node) ?? crash "missing cycle"
					r = ordered.get(prev) ?? crash "missing cycle rule"
					$cycle = $cycle.append(prev)
					$last = $last.max(r.index)
					$node = r.left
					if $node == entry {
						break
					}
				}
				if SeparationGraph.positive_ring(ordered, $cycle) {
					return Some($last)
				}
			} else {
				for v in $path {
					$jump = $jump.set(v, { epoch: $epoch, stop: $node }) ?? []
				}
			}
			$path = $path.drop_last($path.len())
		}
		None
	}

	# Every edge internal to a strongly connected component has a return
	# path. With nonnegative gaps any positive edge there proves a conflict.
	# For a single ring, one exact sum also handles negative gaps. Only
	# more general signed components need longest-path relaxation.
	conflicts : U64, List(Rule), EdgeIndex.Table, EdgeIndex.Table -> List(U64)
	conflicts = |n, rules, outgoing, incoming| {
		{ roots, sizes, local } = SeparationGraph.components(n, rules, outgoing, incoming)
		# Out-of-range endpoints omit links between components.
		groups = EdgeIndex.build(
			n,
			rules.map(
				|r| {
					a = roots.get(r.left) ?? n
					b = roots.get(r.right) ?? n
					{
						from: if a == b {
							a
						} else {
							n
						},
						to: b,
					}
				},
			),
			True,
		)
		var $marked = List.repeat(False, rules.len())
		for root in 0..<n {
			size = sizes.get(root) ?? 0
			if size > 1 {
				slots = EdgeIndex.items(groups, root)
				var $negative = False
				var $positive = rules.len()
				for slot in slots {
					r = rules.get(slot) ?? crash "missing internal rule"
					if r.gap > 0 {
						$positive = slot
					}
					$negative = $negative or r.gap < 0
				}
				if $positive != rules.len() {
					if !$negative {
						$marked = $marked.set($positive, True) ?? []
					} else if slots.len() == size {
						if SeparationGraph.positive_ring(rules, slots) {
							$marked = $marked.set(slots.last() ?? crash "empty ring", True) ?? []
						}
					} else {
						var $component = List.with_capacity(slots.len())
						for slot in slots {
							r = rules.get(slot) ?? crash "missing component edge"
							edge = {
								index: slot,
								left: local.get(r.left) ?? crash "missing local source",
								right: local.get(r.right) ?? crash "missing local destination",
								gap: r.gap,
							}
							# An identical consecutive rule cannot improve
							# the first or change its diagnostic index.
							match $component.last() {
								Ok(prior) if prior.left == edge.left and prior.right == edge.right and prior.gap == edge.gap => {}
								_ => {
									$component = $component.append(edge)
								}
							}
						}
						match SeparationGraph.mixed_conflict(size, $component) {
							Some(slot) => {
								$marked = $marked.set(slot, True) ?? []
							}
							None => {}
						}
					}
				}
			}
		}
		marked = $marked
		rules.fold_with_index(
			[],
			|acc, r, i| if marked.get(i) == Ok(True) {
				acc.append(r.index)
			} else {
				acc
			},
		)
	}

	# Incident rows are in input order. On the first change in a pass,
	# queue the entire row. Further changes only need to queue the rules
	# visited since that change. The remaining suffix is already pending.
	Cursor : { round : U64, start : U64 }
	Pending : { current : List(U64), later : List(U64) }
	schedule : Pending, U64, List(U64), Cursor, U64, U64 -> { pending : Pending, cursor : Cursor }
	schedule = |{ current, later }, base, row, cursor, round, slot| {
		var $later = later
		var $current = current
		var $start = if round == cursor.round {
			cursor.start
		} else {
			0
		}
		while $start < row.len() {
			next = row.get($start) ?? crash "missing incident separation"
			if next > slot {
				break
			}
			$later = SlotSet.insert($later, base, next)
			$start = $start + 1
		}
		# Every rule starts pending on pass zero.
		if round != cursor.round {
			for i in $start..<row.len() {
				next = row.get(i) ?? crash "missing pending rule"
				$current = SlotSet.insert($current, base, next)
			}
		}
		{ pending: { current: $current, later: $later }, cursor: { round, start: $start } }
	}

	# Process exactly the input-order passes that can still change a bound.
	# A raised lower bound affects outgoing rules, a lowered upper bound
	# affects incoming rules. Slots already visited wait for the next pass.
	first_empty : List(Bound), List(Rule), EdgeIndex.Table, EdgeIndex.Table -> [None, Some(U64)]
	first_empty = |initial, rules, outgoing, incoming| {
		var $bounds = initial
		{ base, words } = SlotSet.empty(rules.len())
		var $current = words
		var $later = words
		for i in 0..<rules.len() {
			$current = SlotSet.insert($current, base, i)
		}
		zero = { round: 0.U64, start: 0.U64 }
		# A path has no multi-rule rows. Keep no cursor tables for it.
		var $lower = []
		var $upper = []
		for round in 0..<(initial.len() + 1) {
			while ($current.first() ?? 0) != 0 {
				slot = SlotSet.first_slot($current, base)
				$current = SlotSet.toggle($current, { base, slot })
				r = rules.get(slot) ?? crash "missing pending separation"
				left = $bounds.get(r.left) ?? crash "missing left interval"
				right = $bounds.get(r.right) ?? crash "missing right interval"
				lo = left.lo + r.gap
				hi = right.hi - r.gap
				if lo > right.hi or hi < left.lo {
					return Some(r.index)
				}
				if lo > right.lo {
					$bounds = $bounds.set(r.right, { ..right, lo }) ?? []
					row = EdgeIndex.items(outgoing, r.right)
					state = SeparationGraph.schedule({ current: $current, later: $later }, base, row, $lower.get(r.right) ?? zero, round, slot)
					$current = state.pending.current
					$later = state.pending.later
					if row.len() > 1 {
						if $lower.is_empty() {
							$lower = List.repeat(zero, initial.len())
						}
						$lower = $lower.set(r.right, state.cursor) ?? []
					}
				}
				if hi < left.hi {
					$bounds = $bounds.set(r.left, { ..left, hi }) ?? []
					row = EdgeIndex.items(incoming, r.left)
					state = SeparationGraph.schedule({ current: $current, later: $later }, base, row, $upper.get(r.left) ?? zero, round, slot)
					$current = state.pending.current
					$later = state.pending.later
					if row.len() > 1 {
						if $upper.is_empty() {
							$upper = List.repeat(zero, initial.len())
						}
						$upper = $upper.set(r.left, state.cursor) ?? []
					}
				}
			}
			if ($later.first() ?? 0) == 0 {
				break
			}
			empty = $current
			$current = $later
			$later = empty
		}
		None
	}
}

## Two cycles may share a vertex. Check the longer one exactly even
## when opposite finite gaps swallow the sign of the middle gap.
expect {
	check = |gap| {
		rules = [
			{ index: 3, left: 0, right: 1, gap: F64.highest },
			{ index: 5, left: 1, right: 2, gap },
			{ index: 6, left: 2, right: 0, gap: 0 - F64.highest },
			{ index: 8, left: 1, right: 3, gap: 2 },
			{ index: 9, left: 3, right: 1, gap: -2 },
		]
		SeparationGraph.mixed_conflict(4, rules)
	}
	check(1e-200) == Some(6) and check(0) == None and check(-1) == None
}

## The shared paths need a consistent assignment. A rounded equality
## cannot prove that a positive residual fits.
expect {
	check = |first, second, back| {
		rules = [
			{ index: 0, left: 1, right: 2, gap: second },
			{ index: 1, left: 0, right: 1, gap: first },
			{ index: 2, left: 1, right: 0, gap: 0 - first },
			{ index: 3, left: 2, right: 0, gap: back },
		]
		outgoing = EdgeIndex.build(3, rules.map(|r| { from: r.left, to: r.right }), True)
		SeparationGraph.proves_feasible(3, rules, outgoing)
	}
	check(2, -1, -1) and !check(2, -1, 0)
		and !check(F64.highest, 1, 0 - F64.highest)
		and !check(1, F64.highest, 0 - F64.highest)
}

## Repeated return rules retain their first index. When two cycles
## conflict, source order still chooses the reported one.
expect {
	check = |rules| {
		links = rules.map(|r| { from: r.left, to: r.right })
		SeparationGraph.conflicts(3, rules, EdgeIndex.build(3, links, True), EdgeIndex.build(3, links, False))
	}
	check([
		{ index: 1, left: 1, right: 2, gap: -1 },
		{ index: 3, left: 0, right: 1, gap: 2 },
		{ index: 4, left: 2, right: 0, gap: 0 },
		{ index: 6, left: 2, right: 0, gap: 0 },
	]) == [4]
		and check([
			{ index: 0, left: 0, right: 1, gap: -2 },
			{ index: 1, left: 1, right: 0, gap: 3 },
			{ index: 2, left: 0, right: 2, gap: -2 },
			{ index: 3, left: 2, right: 0, gap: 3 },
		]) == [1]
}

## In the second pass the path from 1 through 0 ends at 3.
## The third pass replaces 0's predecessor with 1. Reusing the
## path to 3 would miss the new cycle between 0 and 1.
expect {
	rules = [
		{ left: 1, right: 2, gap: -1, index: 3 },
		{ left: 1, right: 0, gap: 0, index: 5 },
		{ left: 0, right: 1, gap: 1, index: 8 },
		{ left: 3, right: 0, gap: 2, index: 11 },
		{ left: 2, right: 3, gap: -8, index: 13 },
	]
	SeparationGraph.mixed_conflict(4, rules) == Some(8)
}

## A change travels through several words of pending slots.
## The weaker chord shares the return rule with the long cycle.
expect {
	check = |closing| {
		n = 140.U64
		var $rules = []
		for i in 0..<(n - 1) {
			left = n - 2 - i
			gap = if left % 2 == 0 {
				1.F64
			} else {
				-1
			}
			$rules = $rules.append({ left, right: left + 1, gap, index: i })
		}
		rules = $rules.append({ left: 0, right: n - 2, gap: -1, index: n }).append({ left: n - 1, right: 0, gap: closing, index: n + 3 })
		SeparationGraph.mixed_conflict(n, rules)
	}
	check(-1) == None and check(0) == Some(143)
}
