import EdgeIndex
import SlotSet

# Non-loop separations between merged variables. Adjacency tables use
# compact slots. Only the original rule indices leave this module.
SeparationGraph :: {}.{
	Rule : { index : U64, left : U64, right : U64, gap : F64 }
	Bound : { lo : F64, hi : F64 }

	# Kosaraju's two walks use explicit stacks even on a single long ring.
	# Finish a vertex only after consuming its entire outgoing row.
	components : U64, List(Rule), EdgeIndex.Table, EdgeIndex.Table -> List(U64)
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
		}
		$root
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

	# Sweep nonnegative gaps in dependency order before checking returns.
	# Number just this component's vertices so independent problems don't
	# each allocate tables for the whole graph.
	mixed_conflict : U64, List(Rule) -> [None, Some(U64)]
	mixed_conflict = |size, rules| {
		forward = rules.keep_if(|r| r.gap >= 0)
		links = forward.map(|r| { from: r.left, to: r.right })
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
		for _ in 0..<size {
			var $changed = size
			for slot in 0..<ordered.len() {
				r = ordered.get(slot) ?? crash "missing signed rule"
				value = ($dist.get(r.left) ?? 0) + r.gap
				if value > ($dist.get(r.right) ?? 0) {
					$dist = $dist.set(r.right, value) ?? []
					$pred = $pred.set(r.right, slot) ?? []
					$changed = r.right
				}
			}
			if $changed == size {
				break
			}
			# A last improvement can be downstream from a cycle. Following
			# size predecessors enters the cycle or reaches an open path.
			# An exact positive sum is a proof even in the first sweep.
			var $node = $changed
			for _ in 0..<size {
				prev = $pred.get($node) ?? ordered.len()
				if prev == ordered.len() {
					break
				}
				$node = (ordered.get(prev) ?? crash "missing predecessor rule").left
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
			}
		}
		None
	}

	# Every edge internal to a strongly connected component has a return
	# path. With nonnegative gaps any positive edge there proves a conflict.
	# For a single ring, one exact sum also handles negative gaps. Only
	# more general signed components need longest-path relaxation.
	conflicts : U64, List(Rule), EdgeIndex.Table, EdgeIndex.Table -> List(U64)
	conflicts = |n, rules, outgoing, incoming| {
		roots = SeparationGraph.components(n, rules, outgoing, incoming)
		var $sizes = List.repeat(0.U64, n)
		for root in roots {
			$sizes = $sizes.set(root, ($sizes.get(root) ?? 0) + 1) ?? []
		}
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
		var $local = List.repeat(n, n)
		var $marked = List.repeat(False, rules.len())
		for root in 0..<n {
			size = $sizes.get(root) ?? 0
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
						# Components are disjoint. Every vertex in one of
						# these components has an internal outgoing edge.
						var $count = 0.U64
						for slot in slots {
							left = (rules.get(slot) ?? crash "missing component rule").left
							if $local.get(left) == Ok(n) {
								$local = $local.set(left, $count) ?? []
								$count = $count + 1
							}
						}
						var $component = List.with_capacity(slots.len())
						for slot in slots {
							r = rules.get(slot) ?? crash "missing component edge"
							$component = $component.append({
								index: slot,
								left: $local.get(r.left) ?? crash "missing local source",
								right: $local.get(r.right) ?? crash "missing local destination",
								gap: r.gap,
							})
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
