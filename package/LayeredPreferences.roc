import EdgeIndex
import Paths
import PrefixCounts

## Choose the hinted order rules that can coexist with the required
## rules. Keep the required rules first and consider each hint in order.
LayeredPreferences :: {}.{
	Rule : { before : U64, after : U64 }

	# Each child has a single parent, so it can also hold the link
	# to its next sibling. Prepending children gives the same order
	# as the stack traversal. Parent links let the walk climb back up.
	directed_forest = |node_count, hard| {
		var $children = List.repeat(node_count, node_count)
		var $links = List.repeat({ parent: node_count, next: node_count }, node_count)
		for { before, after } in hard {
			if ($links.get(after) ?? crash "missing child").parent != node_count {
				return None
			}
			next = $children.get(before) ?? crash "missing parent"
			$children = $children.set(before, after) ?? []
			$links = $links.set(after, { parent: before, next }) ?? []
		}
		var $first = List.repeat(node_count, node_count)
		var $end = List.repeat(node_count, node_count)
		var $count = 0.U64
		var $leaves = 0.U64
		for root in 0..<node_count {
			if ($links.get(root) ?? crash "missing vertex").parent == node_count {
				var $v = root
				while $v < node_count {
					$first = $first.set($v, $count) ?? []
					$count = $count + 1
					child = $children.get($v) ?? crash "missing child"
					if child < node_count {
						$v = child
					} else {
						if $v != root {
							$leaves = $leaves + 1
						}
						while $v < node_count {
							$end = $end.set($v, $count) ?? []
							link = $links.get($v) ?? crash "missing parent"
							if link.next < node_count {
								$v = link.next
								break
							}
							$v = link.parent
						}
					}
				}
			}
		}
		# In-degree is at most one, so any cycle is unreachable
		# from the roots. Leave such inputs to the general search.
		if ($count == node_count) Some((Directed($leaves), { first: $first, end: $end })) else None
	}

	# Disjoint preference paths can activate directed trees lazily.
	# Otherwise keep the topological order for positioning. Cross-layer
	# attachments may contain cycles, so retain the unordered fallback.
	search_order = |node_count, hard, disjoint| {
		if disjoint and hard.len() < node_count {
			match LayeredPreferences.directed_forest(node_count, hard) {
				Some(result) => return result
				None => {}
			}
		}
		edges = hard.map(|rule| { from: rule.before, to: rule.after })
		outgoing = EdgeIndex.build(node_count, edges, True)
		(mode, order) = match EdgeIndex.topological_order(node_count, edges, outgoing) {
			Ok(nodes) => (Ordered(nodes), nodes)
			Err(Cyclic) => (Cyclic, Paths.indices_up_to(node_count))
		}
		(mode, LayeredPreferences.precedence_forest(node_count, order, outgoing, edges))
	}

	## A depth-first forest certifies reachability through hard rules.
	## Each subtree occupies a half-open interval of discovery indices.
	## Reaching a node in the forest also reaches its entire subtree.
	precedence_forest = |node_count, order, outgoing, edges| {
		var $first = List.repeat(node_count, node_count)
		var $end = List.repeat(node_count, node_count)
		var $stack = List.with_capacity(node_count)
		var $count = 0.U64
		for root in order {
			if ($first.get(root) ?? 0) == node_count {
				$stack = $stack.append(Visit(root))
				while !$stack.is_empty() {
					frame = $stack.last() ?? crash "precedence forest"
					$stack = $stack.drop_last(1)
					match frame {
						Finish(v) => {
							$end = $end.set(v, $count) ?? []
						}
						Visit(v) if ($first.get(v) ?? 0) == node_count => {
							$first = $first.set(v, $count) ?? []
							$count = $count + 1
							$stack = $stack.append(Finish(v))
							for slot in (outgoing.offsets.get(v) ?? 0)..<(outgoing.offsets.get(v + 1) ?? 0) {
								i = outgoing.items.get(slot) ?? crash "precedence arc"
								$stack = $stack.append(Visit((edges.get(i) ?? crash "precedence target").to))
							}
						}
						Visit(_) => {}
					}
				}
			}
		}
		{ first: $first, end: $end }
	}

	## Nodes with the same DFS subtree end form a chain. With at
	## most two such chains, reaching the opposite chain takes just
	## one crossing rule. Any further crossings would re-enter a
	## chain farther along it, since accepted rules are acyclic.
	##
	## Index crossings by their start, in reverse discovery order.
	## Each chain's Fenwick table gives the earliest opposite node
	## reachable from this start or any later start on the chain.
	chain_precedences = |node_count, forest, rules, required| {
		first = rules.first() ?? crash "missing rule"
		first_chain = forest.end.get(first.before) ?? crash "precedence start"
		# Subtree ends are one-based, so zero marks an unused chain.
		var $second = 0.U64
		for rule in rules {
			for side in 0..<2.U64 {
				v = if side == 0 {
					rule.before
				} else {
					rule.after
				}
				chain = forest.end.get(v) ?? crash "precedence node"
				if chain != first_chain {
					if $second != 0 and $second != chain {
						return LayeredPreferences.multi_chains(node_count, forest, rules, required)
					}
					$second = chain
				}
			}
		}
		# Fenwick slots are one-based. The two tables share storage
		# at offsets zero and node_count. A single chain needs neither.
		var $earliest = if $second == 0 {
			[]
		} else {
			List.repeat(node_count, 2 * node_count + 1)
		}
		var $accepted = List.with_capacity(rules.len())
		var $index = 0.U64
		for rule in rules {
			from = forest.first.get(rule.before) ?? crash "precedence start"
			to = forest.first.get(rule.after) ?? crash "precedence end"
			before = forest.end.get(rule.before) ?? crash "precedence start"
			after = forest.end.get(rule.after) ?? crash "precedence end"
			$index = $index + 1
			var $blocked = False
			if before == after {
				$blocked = $index > required and to <= from
			} else {
				read = if after == first_chain {
					0
				} else {
					node_count
				}
				if $index > required {
					var $slot = node_count - to
					while !$blocked and $slot > 0 {
						$blocked = ($earliest.get(read + $slot) ?? node_count) <= from
						$slot = $slot - PrefixCounts.low_bit($slot)
					}
				}
				if !$blocked {
					# An earlier crossing already recorded here also
					# reached every ancestor slot, so stop at the first equal or earlier destination.
					write = node_count - read
					var $slot = node_count - from
					while $slot <= node_count and to < ($earliest.get(write + $slot) ?? node_count) {
						$earliest = $earliest.set(write + $slot, to) ?? []
						$slot = $slot + PrefixCounts.low_bit($slot)
					}
				}
			}
			if !$blocked {
				$accepted = $accepted.append(rule)
			}
		}
		Some($accepted)
	}

	# Give each participating chain one bit. Within a chain, earlier
	# nodes have a larger distance to the common subtree end. A path
	# reaching position p reaches every position from 1 through p that
	# occurs on that chain. Gaps in the numbering are harmless.
	chain_labels = |node_count, forest, rules| {
		var $id = List.repeat(64.U64, node_count + 1)
		var $widths = List.repeat(0.U64, 64)
		var $count = 0.U64
		for rule in rules {
			for side in 0..<2.U64 {
				v = if side == 0 {
					rule.before
				} else {
					rule.after
				}
				end = forest.end.get(v) ?? crash "missing end"
				if ($id.get(end) ?? 64) == 64 {
					if $count == 64 {
						return None
					}
					$id = $id.set(end, $count) ?? []
					$count = $count + 1
				}
				c = $id.get(end) ?? crash "missing chain"
				width = end - (forest.first.get(v) ?? crash "missing position")
				if width > ($widths.get(c) ?? 0) {
					$widths = $widths.set(c, width) ?? []
				}
			}
		}
		id = $id
		labels = forest.end.map_with_index(|end, i| { chain: id.get(end) ?? 64, at: end - (forest.first.get(i) ?? crash "missing position") })
		Some({ labels, widths: $widths, count: $count })
	}

	# Each accepted edge goes to an equal or greater level. A
	# return path cannot visit anything above its goal's level.
	# Without a level table, all nodes share level zero.
	chain_level = |levels, bases, chain, at| {
		if levels.is_empty() {
			0.U64
		} else {
			base = bases.get(chain) ?? crash "missing chain base"
			levels.get(base + at - 1) ?? crash "missing chain level"
		}
	}

	# A new rule is blocked if its end can reach its start. Advance
	# the frontier by one crossing per round. We need at most k-1
	# rounds for k chains. A path returning to a chain can only
	# arrive farther along it, since accepted rules are acyclic.
	# The hard chain already connects those two visits.
	chain_conflict = |reach, query, index| {
		{ before, after, stamp, ceiling } = query
		{ offsets, mask, tree, count, bases, levels } = index
		var $reach = reach.set(after.chain, { stamp, at: after.at }) ?? []
		var $pending = (1.U64).shl_wrap(after.chain.to_u8_wrap())
		var $visited = $pending
		var $round = 1.U64
		while $pending != 0 and $round < count {
			var $current = $pending
			$pending = 0
			$round = $round + 1
			while $current != 0 {
				c = $current.count_trailing_zero_bits().to_u64()
				$current = $current.bitwise_and($current.minus_wrap(1))
				at = ($reach.get(c) ?? crash "missing frontier").at
				# Both chain numbers are below count, at most 64.
				# Each nonzero slot indexes its own allocated row,
				# so base + slot is at most tree.len().
				offset = c.times_wrap(count)
				var $rest = mask.get(c) ?? 0
				while $rest != 0 {
					next = $rest.count_trailing_zero_bits().to_u64()
					bit = PrefixCounts.low_bit($rest)
					$rest = $rest.minus_wrap(bit)
					base = offsets.get(offset.plus_wrap(next)) ?? crash "missing chain offset"
					var $best = tree.get(base.plus_wrap(at).minus_wrap(1)) ?? crash "missing crossing"
					var $slot = at - PrefixCounts.low_bit(at)
					while $slot > 0 {
						$best = $best.max(tree.get(base.plus_wrap($slot).minus_wrap(1)) ?? crash "missing crossing")
						$slot = $slot - PrefixCounts.low_bit($slot)
					}
					if next == before.chain and $best >= before.at {
						return { blocked: True, reach: $reach, visited: 0 }
					} else if $best > 0 {
						prev = $reach.get(next) ?? crash "missing chain"
						if (prev.stamp != stamp or prev.at < $best) and LayeredPreferences.chain_level(levels, bases, next, $best) <= ceiling {
							$reach = $reach.set(next, { stamp, at: $best }) ?? []
							$visited = $visited.bitwise_or(bit)
							# A chain still in this round will read the
							# improved position when its turn comes.
							if $current.bitwise_and(bit) == 0 {
								$pending = $pending.bitwise_or(bit)
							}
						}
					}
				}
			}
		}
		{ blocked: False, reach: $reach, visited: $visited }
	}

	# A table per directed pair of chains stores the earliest
	# destination over a suffix of the source chain. Allocate only
	# for pairs we use. If the tables would exceed eight slots per
	# node, leave the decision to the vertex search instead.
	multi_chains = |node_count, forest, rules, required| {
		{ count, widths, labels } = match LayeredPreferences.chain_labels(node_count, forest, rules) {
			None => return None
			Some(index) => index
		}
		var $offsets = List.repeat(0.U64, count * count)
		var $mask = List.repeat(0.U64, count)
		# Slots on a chain run backwards from its subtree end. A
		# branching subtree can leave gaps, so bound their total
		# before allocating one level per slot.
		var $sum = 0.U64
		var $bases = List.with_capacity(count)
		for c in 0..<count {
			$bases = $bases.append($sum)
			$sum = $sum + (widths.get(c) ?? 0)
		}
		bases = $bases
		var $levels = if $sum <= 2 * node_count {
			List.repeat(0.U64, $sum)
		} else []
		var $changes = 0.U64
		var $tree = []
		var $accepted = List.with_capacity(rules.len())
		var $reach = List.repeat({ stamp: 0.U64, at: 0.U64 }, count)
		var $index = 0.U64
		for rule in rules {
			before = labels.get(rule.before) ?? crash "missing start"
			after = labels.get(rule.after) ?? crash "missing end"
			$index = $index + 1
			var $blocked = False
			if before.chain == after.chain {
				$blocked = $index > required and after.at >= before.at
			} else {
				ceiling = LayeredPreferences.chain_level($levels, bases, before.chain, before.at)
				if $index > required and LayeredPreferences.chain_level($levels, bases, after.chain, after.at) <= ceiling {
					result = LayeredPreferences.chain_conflict($reach, { before, after, stamp: $index, ceiling }, { offsets: $offsets, mask: $mask, tree: $tree, count, bases, levels: $levels })
					$reach = result.reach
					$blocked = result.blocked
					# Raise every reachable suffix through the old ceiling.
					# Its other successors already lie above the ceiling.
					# This also includes nodes beyond the goal on its own
					# chain. The highest level grows by at most one per rule.
					if !$blocked and !$levels.is_empty() {
						var $visiting = result.visited
						while $visiting != 0 {
							c = $visiting.count_trailing_zero_bits().to_u64()
							$visiting = $visiting.bitwise_and($visiting.minus_wrap(1))
							start = bases.get(c) ?? crash "missing chain"
							var $stop = start + ($reach.get(c) ?? crash "missing reach").at
							while $stop > start and ($levels.get($stop - 1) ?? 0) <= ceiling {
								$levels = $levels.set($stop - 1, ceiling + 1) ?? []
								$stop = $stop - 1
								$changes = $changes + 1
							}
						}
						# One pass can touch at most the whole table.
						# Stop maintaining levels after a linear budget.
						# The crossing index alone still decides each rule.
						if $changes > 32 * node_count {
							$levels = []
						}
					}
				}
				if !$blocked {
					pair = before.chain * count + after.chain
					width = widths.get(before.chain) ?? crash "missing chain"
					bit = (1.U64).shl_wrap(after.chain.to_u8_wrap())
					known = $mask.get(before.chain) ?? crash "missing chain mask"
					if known.bitwise_and(bit) == 0 {
						if $tree.len() + width > 8 * node_count {
							return None
						}
						$offsets = $offsets.set(pair, $tree.len()) ?? []
						$mask = $mask.set(before.chain, known.bitwise_or(bit)) ?? []
						for _ in 0..<width {
							$tree = $tree.append(0.U64)
						}
					}
					base = $offsets.get(pair) ?? crash "missing chain offset"
					var $slot = before.at
					while $slot <= width and after.at > ($tree.get(base + $slot - 1) ?? crash "missing crossing") {
						$tree = $tree.set(base + $slot - 1, after.at) ?? []
						$slot = $slot + PrefixCounts.low_bit($slot)
					}
				}
			}
			if !$blocked {
				$accepted = $accepted.append(rule)
			}
		}
		Some($accepted)
	}

	# Each bit names a sampled vertex. Intersect the sets of samples
	# reaching those vertices. A predecessor reaching any member of
	# the intersection already reaches all the requested samples.
	# One lookup per set bit, at most 64 per accepted rule.
	common_ancestors : U64, List(U64), List(U64) -> U64
	common_ancestors = |bits, samples, upstream| {
		var $remaining = bits
		var $common = U64.highest
		while $remaining != 0 and $common != 0 {
			i = $remaining.count_trailing_zero_bits().to_u64()
			v = samples.get(i) ?? crash "missing sample"
			$common = $common.bitwise_and(upstream.get(v) ?? 0)
			$remaining = $remaining.bitwise_and($remaining.minus_wrap(1))
		}
		$common
	}

	# Record which sampled nodes reach each vertex (or are reachable
	# in the reverse traversal). One new rule propagates only the bits
	# missing from its destination. Each vertex enters the queue once
	# for this update because the same bits travel along every path.
	propagate = |known, queue, root, bits, heads, links, forward, covered_by| {
		var $known = known
		var $queue = queue
		old = $known.get(root) ?? 0
		if old.bitwise_or(bits) != old and old.bitwise_and(covered_by) == 0 {
			$known = $known.set(root, old.bitwise_or(bits)) ?? []
			$queue = $queue.set(0, root) ?? []
			var $head = 0.U64
			var $tail = 1.U64
			while $head < $tail {
				v = $queue.get($head) ?? crash "missing vertex"
				$head = $head + 1
				var $next = heads.get(v) ?? 0
				while $next != 0 {
					link = links.get($next - 1) ?? crash "missing link"
					w = if forward {
						link.after
					} else {
						link.before
					}
					$next = if forward {
						link.outgoing
					} else {
						link.incoming
					}
					prior = $known.get(w) ?? 0
					if prior.bitwise_or(bits) != prior and prior.bitwise_and(covered_by) == 0 {
						$known = $known.set(w, prior.bitwise_or(bits)) ?? []
						$queue = $queue.set($tail, w) ?? []
						$tail = $tail + 1
					}
				}
			}
		}
		{ known: $known, queue: $queue }
	}

	# Label every path with its first node. Unhinted nodes get a
	# separate label. If no hard rule crosses labels, a search from
	# one path cannot reach a vertex of any other path.
	independent_paths = |node_count, hard, preferred| {
		var $owner = List.repeat(node_count, node_count)
		for link in preferred {
			first = $owner.get(link.before) ?? crash "missing path start"
			head = if (first == node_count) link.before else first
			if first == node_count {
				$owner = $owner.set(head, head) ?? []
			}
			$owner = $owner.set(link.after, head) ?? []
		}
		for edge in hard {
			if $owner.get(edge.before) != $owner.get(edge.after) {
				return False
			}
		}
		True
	}

	# Number nodes along the preferred paths in input order. The paths
	# need not cover every node. A break can start a new layer only
	# at an unseen node. A repeated node requires the general search.
	# If every hard rule advances in this order, no cycle can form.
	monotone_preferences = |node_count, hard, preferred| {
		if preferred.len() >= node_count {
			return None
		}
		first = (preferred.first() ?? crash "missing preference").before
		var $at = List.repeat(0.U64, node_count).set(first, 1) ?? []
		var $last = first
		var $step = 1.U64
		for rule in preferred {
			if rule.before != $last {
				if ($at.get(rule.before) ?? 0) != 0 {
					return None
				}
				$step = $step + 1
				$at = $at.set(rule.before, $step) ?? []
			}
			if ($at.get(rule.after) ?? 0) != 0 {
				return None
			}
			$step = $step + 1
			$at = $at.set(rule.after, $step) ?? []
			$last = rule.after
		}
		# On one path with one hard predecessor, only the preference
		# entering that node can close a cycle. Across multiple paths an
		# earlier child might belong to a different path.
		parent = (hard.first() ?? crash "missing hard rule").before
		if $step == preferred.len() + 1 and hard.all(|rule| rule.before == parent) {
			position = $at.get(parent) ?? 0
			at = $at
			if position > 1 and hard.any(
				|rule| {
					child = at.get(rule.after) ?? 0
					child > 0 and child < position
				},
			) {
				# Positions start at one. The link into position p has index p - 2.
				return Some(hard.concat(preferred.take_first(position - 2)).concat(preferred.drop_first(position - 1)))
			}
			return Some(hard.concat(preferred))
		}
		var $forward = False
		var $backward = False
		for rule in hard {
			a = $at.get(rule.before) ?? 0
			b = $at.get(rule.after) ?? 0
			$forward = $forward or a < b
			$backward = $backward or b < a
			if a == 0 or b == 0 or a == b or ($forward and $backward) {
				if $step == preferred.len() + 1 {
					return MixedPaths
				}
				return if (LayeredPreferences.independent_paths(node_count, hard, preferred)) Independent else MixedPaths
			}
		}
		if !$backward {
			return Some(hard.concat(preferred))
		}
		# A hard edge landing anywhere in the current run reaches
		# its last vertex along accepted preferences. An edge landing
		# earlier cannot re-enter the run. Every hard edge goes back
		# and no accepted preference crosses a break between runs.
		var $furthest = List.repeat(0.U64, node_count)
		for rule in hard {
			end = $at.get(rule.after) ?? 0
			if end > ($furthest.get(rule.before) ?? 0) {
				$furthest = $furthest.set(rule.before, end) ?? []
			}
		}
		var $start = 1.U64
		var $accepted = hard
		$last = first
		for rule in preferred {
			if rule.before != $last {
				$start = $at.get(rule.before) ?? crash "missing preference start"
			}
			$last = rule.after
			if ($furthest.get(rule.after) ?? 0) >= $start {
				$start = $at.get(rule.after) ?? crash "missing preference end"
			} else {
				$accepted = $accepted.append(rule)
			}
		}
		Some($accepted)
	}

	## Each preferred chain follows one layer's hinted order. Without
	## hard rules the chains are disjoint. Otherwise append each preference
	## only if it cannot reach back to its start through accepted rules.
	accept : U64, List(Rule), List(Rule) -> List(Rule)
	accept = |node_count, hard, preferred| {
		if preferred.is_empty() {
			return hard
		}
		if hard.is_empty() {
			return preferred
		}
		(disjoint, independent) = match LayeredPreferences.monotone_preferences(node_count, hard, preferred) {
			Some(accepted) => return accepted
			MixedPaths => (True, False)
			Independent => (True, True)
			None => (False, False)
		}
		(mode, forest) = LayeredPreferences.search_order(node_count, hard, disjoint)
		# Each non-isolated leaf occurs in a rule and has its own
		# subtree end. Skip the 64-bit chain index when those leaves
		# alone would exhaust it.
		total = hard.len() + preferred.len()
		skip_chains = match mode {
			Directed(leaves) => leaves > 64
			_ => False
		}
		rules = if (skip_chains) preferred else hard.concat(preferred)
		if !skip_chains and mode != Cyclic {
			match LayeredPreferences.chain_precedences(node_count, forest, rules, hard.len()) {
				Some(accepted) => return accepted
				None => {}
			}
		}
		# Spread labels across the available range. A move can then
		# pass its target without immediately tying the next vertex.
		# Reserve one step per remaining preference at each end,
		# including when a cycle forces all initial positions to tie.
		stride = (U64.highest - 2 * preferred.len()) // node_count.max(1)
		defer_children = match mode {
			Directed(_) => True
			_ => False
		}
		var $positions = match mode {
			Directed(_) => List.repeat({ pos: preferred.len() + 1, seen: 0.U64 }, node_count)
			Ordered(order) => if !disjoint and hard.any(
				|e| {
					start = forest.first.get(e.before) ?? crash "missing subtree"
					end = forest.end.get(e.before) ?? crash "missing subtree"
					end - start == hard.len() + 1
				},
			) {
				# One subtree uses every hard rule. Keep its branches together.
				forest.first.map(|i| { pos: i * stride + preferred.len(), seen: 0.U64 })
			} else {
				# Keep independent trees in topological queue order
				# to avoid repeatedly moving entire runs of pairs.
				var $initial = List.repeat({ pos: 0.U64, seen: 0.U64 }, node_count)
				for i in 0..<order.len() {
					v = order.get(i) ?? crash "missing vertex"
					$initial = $initial.set(v, { pos: i * stride + preferred.len(), seen: 0.U64 }) ?? []
				}
				$initial
			}
			Cyclic => List.repeat({ pos: preferred.len(), seen: 0.U64 }, node_count)
		}
		# Every accepted rule points to an equal or larger position.
		# A conflict needs a return path within the two positions.
		# Search both ways, marking disjoint sets in the same queue.
		# When either side runs out we can accept the rule and move
		# that side alone beyond the opposite endpoint.
		var $outgoing_heads = List.repeat(0.U64, node_count)
		var $incoming_heads = List.repeat(0.U64, node_count)
		var $links = List.with_capacity(total)
		var $accepted = List.with_capacity(total)

		# One bit per sampled meeting point. For each vertex, upstream
		# records samples that reach it and downstream records samples
		# it reaches. Only accepted rules propagate these facts.
		var $upstream = []
		var $downstream = []
		# As the masks fill, charge each additional sample to a
		# longer search. Common paths can already use earlier bits.
		var $samples = []
		var $queue = List.repeat(0.U64, node_count)
		# A subtree untouched by the paths has no way back to
		# an earlier endpoint. Keep its links out of both searches and
		# mask updates until a path first enters it. Each non-root
		# has one parent. Store that parent in the unused visit mark.
		# Zero denotes an inactive position. Active positions start
		# above the number of possible decrements.
		var $pending = List.repeat(0.U64, if (defer_children) node_count else 0)
		var $last = node_count
		var $index = 0.U64
		if defer_children {
			for rule in hard {
				$accepted = $accepted.append(rule)
				$positions = $positions.set(rule.after, { pos: 0, seen: rule.before }) ?? []
				$pending = $pending.set(rule.before, ($pending.get(rule.before) ?? 0) + 1) ?? []
			}
			$index = hard.len()
		}
		# Propagating a new bit can touch the entire active tree.
		# Increase the sampling threshold gradually as trees grow.
		# Earlier samples can stop a reverse pass partway through.
		sample_step = if defer_children {
			16 + node_count // 16384
		} else 32
		for rule in (if (defer_children) preferred else rules) {
			# Look for a path in the opposite direction to this candidate.
			source = rule.after
			target = rule.before
			$index = $index + 1
			var $meeting = node_count
			var $blocked = False
			# Reuse the sample bits across independent paths. The masks
			# on this path are still zero because no earlier traversal
			# could have entered it. Keep both node-sized arrays.
			if independent and $index > hard.len() and target != $last {
				$samples = []
			}
			if defer_children {
				# At a path boundary, activate both endpoints. Within a
				# path the previous endpoint is already active.
				# Walk up to the closest active ancestor, then add the
				# branches parent first. Each link enters the queue once
				# here. A new child inherits its parent's position and
				# upstream mask and cannot reach any sampled vertex yet.
				for side in (if (target == $last) 1.U64 else 0)..<2 {
					var $v = if (side == 0) target else source
					var $depth = 0.U64
					var $entry = $positions.get($v) ?? crash "missing endpoint"
					while $entry.pos == 0 {
						$queue = $queue.set($depth, $v) ?? []
						$depth = $depth + 1
						$v = $entry.seen
						$entry = $positions.get($v) ?? crash "missing ancestor"
					}
					while $depth != 0 {
						$depth = $depth - 1
						child = $queue.get($depth) ?? crash "missing child"
						$pending = $pending.set($v, ($pending.get($v) ?? 0) - 1) ?? []
						head = $outgoing_heads.get($v) ?? 0
						$links = $links.append({ before: $v, after: child, outgoing: head, incoming: 0.U64 })
						$outgoing_heads = $outgoing_heads.set($v, $links.len()) ?? []
						$incoming_heads = $incoming_heads.set(child, $links.len()) ?? []
						$positions = $positions.set(child, { pos: $entry.pos, seen: 0.U64 }) ?? []
						if !$samples.is_empty() {
							bits = $upstream.get($v) ?? 0
							$upstream = $upstream.set(child, bits) ?? []
						}
						$v = child
					}
				}
			}
			$last = source
			if $index > hard.len() {
				from = ($positions.get(target) ?? crash "missing vertex").pos
				to = ($positions.get(source) ?? crash "missing vertex").pos
				# Check the two endpoints once. Any other hard edge is
				# already covered by the two adjacency lists below.
				start = forest.first.get(source) ?? crash "precedence end"
				end = forest.end.get(source) ?? crash "precedence end"
				goal = forest.first.get(target) ?? crash "precedence start"
				$blocked = (start <= goal and goal < end) or ($downstream.get(source) ?? 0.U64).bitwise_and($upstream.get(target) ?? 0) != 0
				if !$blocked and to <= from and ($outgoing_heads.get(source) ?? 0) == 0 {
					# A sink has no return path and can move alone.
					$positions = $positions.set(source, { pos: from + 1, seen: 0 }) ?? []
				} else if !$blocked and to <= from {
					# A node enters at most one queue. The two marks for
					# each rule keep old visits distinct without a reset.
					front = 2 * $index
					back = front + 1
					$queue = $queue.set(0, source) ?? []
					$queue = $queue.set(node_count - 1, target) ?? []
					$positions = $positions.set(source, { pos: to, seen: front }) ?? []
					$positions = $positions.set(target, { pos: from, seen: back }) ?? []
					var $left = 1.U64
					var $right = node_count - 1
					var $forward_count = 0.U64
					var $reverse_count = 0.U64
					# Track the nearest successors and predecessors outside
					# the search. Leave one step for each later preference.
					remaining = total - $index
					var $ceiling = U64.highest - remaining
					var $floor = remaining
					# Alternate one link at a time. Large adjacency lists
					# on either side cannot starve the opposite search.
					var $front_link = 0.U64
					var $back_link = 0.U64
					while !$blocked and $forward_count < $left and $reverse_count < node_count - $right {
						if $front_link == 0 {
							v = $queue.get($forward_count) ?? crash "precedence queue"
							$front_link = $outgoing_heads.get(v) ?? 0
						}
						if $front_link != 0 {
							link = $links.get($front_link - 1) ?? crash "precedence link"
							w = link.after
							$front_link = link.outgoing
							entry = $positions.get(w) ?? crash "missing vertex"
							mark = entry.seen
							if mark == back {
								$blocked = True
								if $forward_count >= 256 + sample_step * $samples.len() and $samples.len() < 64 {
									$meeting = w
								}
							} else if entry.pos > from {
								$ceiling = $ceiling.min(entry.pos)
							} else if mark != front {
								$positions = $positions.set(w, { ..entry, seen: front }) ?? []
								$queue = $queue.set($left, w) ?? []
								$left = $left + 1
							}
						}

						if $front_link == 0 {
							$forward_count = $forward_count + 1
						}
						if !$blocked and $forward_count < $left {
							if $back_link == 0 {
								u = $queue.get(node_count - 1 - $reverse_count) ?? crash "precedence queue"
								$back_link = $incoming_heads.get(u) ?? 0
							}
							if $back_link != 0 {
								link = $links.get($back_link - 1) ?? crash "precedence link"
								w = link.before
								$back_link = link.incoming
								entry = $positions.get(w) ?? crash "missing vertex"
								mark = entry.seen
								if mark == front {
									$blocked = True
									if $forward_count >= 256 + sample_step * $samples.len() and $samples.len() < 64 {
										$meeting = w
									}
								} else if entry.pos < to {
									$floor = $floor.max(entry.pos)
								} else if mark != back {
									$positions = $positions.set(w, { ..entry, seen: back }) ?? []
									$right = $right - 1
									$queue = $queue.set($right, w) ?? []
								}
							}

							if $back_link == 0 {
								$reverse_count = $reverse_count + 1
							}
						}
					}

					if !$blocked {
						# Leave room for later insertions before moving a
						# large group again. Keep small forward moves close
						# because the endpoint often starts the next rule.
						# The gaps are at least one. Tying an outside neighbor
						# is safe, but we must pass the opposite endpoint.
						forward = $forward_count == $left
						first = if forward {
							0
						} else {
							$right
						}
						pos = if forward {
							if $forward_count > 16 {
								from + ($ceiling - from) // 2 + 1
							} else from + 1
						} else {
							to - (to - $floor) // 2 - 1
						}
						length = if forward {
							$forward_count
						} else $reverse_count
						for i in first..<(first + length) {
							w = $queue.get(i) ?? crash "precedence queue"
							$positions = $positions.set(w, { pos, seen: 0 }) ?? []
						}
					}
				}
			}
			# A meeting after a long search can certify future conflicts.
			# At most 64 samples fit in the two masks per vertex.
			if $meeting != node_count or (!$blocked and !$samples.is_empty()) {
				sampling = $meeting != node_count
				if $upstream.is_empty() {
					$samples = List.with_capacity(64)
					$upstream = List.repeat(0.U64, node_count)
					$downstream = List.repeat(0.U64, node_count)
				}
				bit = (1.U64).shl_wrap($samples.len().to_u8_wrap())
				start = if sampling {
					$meeting
				} else {
					source
				}
				bits = if sampling {
					bit
				} else {
					$upstream.get(target) ?? 0
				}
				if bits != 0 {
					f = LayeredPreferences.propagate($upstream, $queue, start, bits, $outgoing_heads, $links, True, 0)
					$upstream = f.known
					$queue = f.queue
				}
				finish = if sampling {
					$meeting
				} else {
					target
				}
				back_bits = if sampling {
					bit
				} else {
					$downstream.get(source) ?? 0
				}
				if back_bits != 0 {
					# Stop at predecessors that already reach a sample
					# upstream of finish, or one reaching all requested
					# samples by other paths. Forward propagation carries
					# that bit to their successors. A new sample has no
					# entry yet, so read its ancestors directly.
					ancestors = $upstream.get(finish) ?? 0
					covered_by = if sampling {
						ancestors
					} else {
						ancestors.bitwise_or(LayeredPreferences.common_ancestors(back_bits, $samples, $upstream))
					}
					b = LayeredPreferences.propagate($downstream, $queue, finish, back_bits, $incoming_heads, $links, False, covered_by)
					$downstream = b.known
					$queue = b.queue
				}
				if sampling {
					$samples = $samples.append($meeting)
				}
			}
			if $blocked {
				# The paths are disjoint. Once a path
				# leaves a sink with no pending children, no later rule
				# can use it. Unlink it where the parent's first link
				# leads to it. Never scan the parent's other children.
				if defer_children and ($outgoing_heads.get(target) ?? 0) == 0 and ($pending.get(target) ?? 0) == 0 {
					var $next = $incoming_heads.get(target) ?? 0
					while $next != 0 {
						link = $links.get($next - 1) ?? crash "missing predecessor"
						if ($outgoing_heads.get(link.before) ?? 0) == $next {
							$outgoing_heads = $outgoing_heads.set(link.before, link.outgoing) ?? []
						}
						$next = link.incoming
					}
				}
			} else {
				$accepted = $accepted.append(rule)
				incoming = $incoming_heads.get(source) ?? 0
				out_head = $outgoing_heads.get(target) ?? 0
				first = $incoming_heads.get(target) ?? 0
				# No later path can name this start vertex again. Leave
				# its rule in the result but bypass it in future searches
				# when redirecting a bounded number of links suffices.
				# Keep the parent available until all children are linked.
				finished = disjoint and $index > hard.len() and ($pending.get(target) ?? 0) == 0
				var $replaced = False
				# With one parent, redirect that parent's link to the new
				# endpoint and give it all the former children as well.
				if finished and out_head != 0 and first != 0 {
					parent = $links.get(first - 1) ?? crash "missing parent"
					if parent.incoming == 0 and parent.before != target {
						var $cursor = out_head
						var $count = 0.U64
						while $count < 5 and $cursor != 0 {
							$cursor = ($links.get($cursor - 1) ?? crash "missing rule").outgoing
							$count = $count + 1
						}
						if $cursor == 0 {
							$replaced = True
							other = $outgoing_heads.get(parent.before) ?? 0
							$links = $links.set(first - 1, { ..parent, after: source, incoming }) ?? []
							$cursor = out_head
							while $cursor != 0 {
								link = $links.get($cursor - 1) ?? crash "missing rule"
								tail = if link.outgoing == 0 {
									other
								} else link.outgoing
								$links = $links.set($cursor - 1, { ..link, before: parent.before, outgoing: tail }) ?? []
								$cursor = link.outgoing
							}
							$incoming_heads = $incoming_heads.set(source, first) ?? []
							$outgoing_heads = $outgoing_heads.set(parent.before, out_head) ?? []
						}
					}
				}
				# For a former sink, redirect all parents to the sole
				# successor instead. Both splices follow mask propagation.
				var $bypass = finished and out_head == 0
				var $cursor = first
				if $bypass {
					var $count = 0.U64
					while $cursor != 0 and $count < 8.U64 {
						$cursor = ($links.get($cursor - 1) ?? crash "missing incoming rule").incoming
						$count = $count + 1
					}
					$bypass = $cursor == 0
				}
				if $bypass {
					$cursor = first
					while $cursor != 0 {
						link = $links.get($cursor - 1) ?? crash "missing incoming rule"
						tail = if link.incoming == 0 {
							incoming
						} else link.incoming
						$links = $links.set($cursor - 1, { ..link, after: source, incoming: tail }) ?? []
						$cursor = link.incoming
					}
					if first != 0 {
						$incoming_heads = $incoming_heads.set(source, first) ?? []
					}
				} else if !$replaced {
					$links = $links.append({ before: target, after: source, outgoing: out_head, incoming })
					$outgoing_heads = $outgoing_heads.set(target, $links.len()) ?? []
					$incoming_heads = $incoming_heads.set(source, $links.len()) ?? []
				}
			}
		}
		$accepted
	}
}

## A forward path accepts every preference. Reversing it starts
## a new run at each conflict. The hard edge 3 → 0 crosses the
## rejected link 1 → 2 and cannot block the preference 2 → 3.
## Both outgoing rules at 4 still apply, in either source order.
expect {
	hard = [{ before: 4, after: 0 }, { before: 2, after: 1 }, { before: 3, after: 0 }, { before: 4, after: 3 }]
	path = [{ before: 0, after: 1 }, { before: 1, after: 2 }, { before: 2, after: 3 }, { before: 3, after: 4 }]
	reverse = path.rev().map(|e| { before: e.after, after: e.before })
	LayeredPreferences.accept(5, hard, path) == hard.concat([{ before: 0, after: 1 }, { before: 2, after: 3 }])
		and LayeredPreferences.accept(5, hard.rev(), path) == hard.rev().concat([{ before: 0, after: 1 }, { before: 2, after: 3 }])
		and LayeredPreferences.accept(5, hard, reverse) == hard.concat(reverse)
}

## A backward preference expands the search for a later conflict.
## After accepting 3 before 0, the path from 1 through 3 blocks 0 before 1.
expect {
	hard = [{ before: 0, after: 2 }, { before: 1, after: 3 }]
	preferred = [{ before: 3, after: 0 }, { before: 0, after: 1 }]
	LayeredPreferences.accept(4, hard, preferred) == hard.append({ before: 3, after: 0 })
}

## A zigzag crosses both arms of the diamond. A preference may close a
## cycle through either arm, even when the forest follows the other.
expect {
	hard = [
		{ before: 0, after: 1 },
		{ before: 0, after: 2 },
		{ before: 1, after: 3 },
		{ before: 2, after: 3 },
		{ before: 3, after: 4 },
		{ before: 3, after: 5 },
		{ before: 4, after: 6 },
		{ before: 5, after: 6 },
	]
	preferred = [
		{ before: 6, after: 0 },
		{ before: 0, after: 5 },
		{ before: 5, after: 1 },
		{ before: 1, after: 4 },
		{ before: 4, after: 2 },
		{ before: 2, after: 3 },
	]
	LayeredPreferences.accept(7, hard, preferred) == hard.concat([
		{ before: 0, after: 5 },
		{ before: 1, after: 4 },
		{ before: 2, after: 3 },
	])
}

## Each crossing reaches the start of the next chain through its
## last member. The final link back would close the entire cycle.
## Check both the full word of chain flags and the vertex search
## when another independent chain needs its own flag.
expect {
	[3.U64, 5, 64, 65].all(
		|count| {
			hard = Paths.indices_up_to(count).map(|i| { before: i, after: i + count })
			links = Paths.indices_up_to(count).map(|i| { before: i + count, after: (i + 1) % count })
			LayeredPreferences.accept(2 * count, hard, links) == hard.concat(links.drop_last(1))
		},
	)
}

## Reaching a later node in the destination chain does not imply
## reaching its predecessor. Only the last preference closes a cycle.
expect {
	hard = [{ before: 0, after: 1 }, { before: 2, after: 3 }, { before: 4, after: 5 }]
	first = [{ before: 1, after: 3 }, { before: 3, after: 5 }]
	prefs = first.concat([{ before: 4, after: 0 }, { before: 5, after: 0 }])
	LayeredPreferences.accept(6, hard, prefs) == hard.concat(prefs.take_first(3))
}

## Two independent chains are joined by a preference. The next preference
## back across the chains would close a cycle through the first.
expect {
	hard = [
		{ before: 0, after: 2 },
		{ before: 2, after: 4 },
		{ before: 1, after: 3 },
		{ before: 3, after: 5 },
	]
	preferred = [
		{ before: 4, after: 1 },
		{ before: 1, after: 5 },
		{ before: 5, after: 0 },
		{ before: 0, after: 2 },
		{ before: 2, after: 3 },
	]
	LayeredPreferences.accept(6, hard, preferred) == hard.concat(preferred.take_first(2)).concat(preferred.drop_first(3))
}

## The preference 0 → 2 also raises 1 on the first chain via 2 → 1.
## Forgetting to raise the later member would let 1 → 2 close a cycle.
expect {
	hard = [{ before: 0, after: 1 }, { before: 2, after: 3 }, { before: 2, after: 1 }, { before: 4, after: 5 }]
	prefs = [{ before: 0, after: 2 }, { before: 1, after: 2 }]
	LayeredPreferences.accept(6, hard, prefs) == hard.append({ before: 0, after: 2 })
}

## After 1 → 2, the only parent of 1 must reach both the new
## successor and the former children. The old 0 → 1 → 130 route
## plus the accepted 130 → 6 blocks the last preference.
expect {
	hard = Paths.indices_up_to(65).map(|i| { before: 2 * i, after: 2 * i + 1 }).concat([{ before: 1, after: 130 }, { before: 1, after: 131 }, { before: 130, after: 2 }])
	path = [{ before: 1, after: 2 }, { before: 2, after: 130 }, { before: 130, after: 6 }, { before: 6, after: 0 }]
	LayeredPreferences.accept(132, hard, path) == hard.concat([{ before: 1, after: 2 }, { before: 130, after: 6 }])
}

## After accepting 1 → 2, the first pair reaches the second through
## the former sink 1. Reject 2 → 0 but keep the later 0 → 3.
expect {
	hard = Paths.indices_up_to(65).map(|i| { before: 2 * i, after: 2 * i + 1 })
	path = [{ before: 1, after: 2 }, { before: 2, after: 0 }, { before: 0, after: 3 }]
	LayeredPreferences.accept(130, hard, path) == hard.concat([{ before: 1, after: 2 }, { before: 0, after: 3 }])
}

## Interleaving two long chains raises overlapping suffixes until the
## level table retires. Keep checking cycles against the crossing index.
expect {
	hard = Paths.indices_up_to(254).map(|i| { before: i, after: i + 2 }).append({ before: 256, after: 257 })
	links = Paths.indices_up_to(255).map(|i| { before: i, after: i + 1 })
	extend = { before: 255, after: 256 }
	prefs = links.append({ before: 255, after: 0 }).append(extend).append({ before: 257, after: 1 })
	LayeredPreferences.accept(258, hard, prefs) == hard.concat(links).append(extend)
}

## Cross two long chains from the last pair back to the first. A return
## link to an earlier index conflicts, but a later index is safe.
expect {
	chain = |start| Paths.indices_up_to(319).map(|i| { before: start + i, after: start + i + 1 })
	extra = Paths.indices_up_to(31).map(|i| { before: 640 + i, after: 671 + i })
	hard = chain(0).concat(chain(320)).concat(extra)
	links = Paths.indices_up_to(320).map(|i| { before: 319 - i, after: 639 - i })
	safe = { before: 320, after: 1 }
	preferred = links.concat([{ before: 321, after: 0 }, safe])
	LayeredPreferences.accept(702, hard, preferred) == hard.concat(links).append(safe)
}

## A search along 300 joined pairs meets in the middle. Extending
## the path on both ends must carry the meeting point to the new ends.
expect {
	hard = Paths.indices_up_to(300).map(|i| { before: 2 * i, after: 2 * i + 1 })
	links = Paths.indices_up_to(299).map(|i| { before: 2 * i + 1, after: 2 * i + 2 })
	extend = [{ before: 600, after: 0 }, { before: 599, after: 601 }]
	preferred = links.append({ before: 599, after: 0 }).concat(extend).append({ before: 601, after: 600 })
	LayeredPreferences.accept(602, hard, preferred) == hard.concat(links).concat(extend)
}

## Each failed return along a long path records a meeting point.
## Joining the two paths can stop the second mark at the first one.
## Returns across both marks and across only the second still fail.
expect {
	hard = Paths.indices_up_to(600).map(|i| { before: 2 * i, after: 2 * i + 1 })
	path = |start| Paths.indices_up_to(299).map(|i| { before: start + 2 * i + 1, after: start + 2 * i + 2 })
	paths = path(0).concat(path(600))
	join = { before: 599, after: 600 }
	preferred = paths.concat([
		{ before: 599, after: 0 },
		{ before: 1199, after: 600 },
		join,
		{ before: 1199, after: 0 },
		{ before: 1199, after: 599 },
	])
	LayeredPreferences.accept(1200, hard, preferred) == hard.concat(paths).append(join)
}

## After 1 → 2, the child 3 of 1 is still inactive. Reject 2 → 4
## because 4 already reaches 2. Adding 4 → 3 and 3 → 5 must keep
## the route 0 → 1 → 3 → 5, which blocks the last preference.
expect {
	hard = Paths.indices_up_to(70).map(|i| { before: 6, after: i + 7 }).concat([
		{ before: 6, after: 0 },
		{ before: 6, after: 4 },
		{ before: 4, after: 2 },
		{ before: 0, after: 1 },
		{ before: 1, after: 3 },
	])
	first = { before: 1, after: 2 }
	next = [{ before: 4, after: 3 }, { before: 3, after: 5 }]
	path = [first, { before: 2, after: 4 }].concat(next).append({ before: 5, after: 0 })
	LayeredPreferences.accept(77, hard, path) == hard.append(first).concat(next)
}

## The first join moves 0..18 after 39 but must leave them before
## 19. The second moves 59 before 1 but must leave it after 58.
## Both return paths still go through 19 to 20.
expect {
	chain = |start, length| Paths.indices_up_to(length).map(|i| { before: start + i, after: start + i + 1 })
	pairs = Paths.indices_up_to(65).map(|i| { before: 60 + 2 * i, after: 61 + 2 * i })
	hard = chain(0, 20).concat(chain(21, 18)).concat(chain(40, 19)).concat(pairs)
	joins = [{ before: 39, after: 0 }, { before: 59, after: 1 }]
	returns = [{ before: 20, after: 21 }, { before: 20, after: 58 }]
	LayeredPreferences.accept(190, hard, joins.concat(returns)) == hard.concat(joins)
}

## After 4 → 3 fails, 4 still has an unseen child. When 5 joins,
## the accepted 1 → 4 must keep 6 → 1 → 4 → 5 → 2 reachable.
## The last link starts a fresh run after rejecting 2 → 6.
expect {
	hard = Paths.indices_up_to(65).map(|i| { before: 0, after: i + 7 }).concat([
		{ before: 0, after: 6 },
		{ before: 6, after: 1 },
		{ before: 0, after: 3 },
		{ before: 3, after: 4 },
		{ before: 4, after: 5 },
		{ before: 0, after: 2 },
	])
	first = { before: 1, after: 4 }
	next = [{ before: 3, after: 5 }, { before: 5, after: 2 }]
	last = { before: 6, after: 7 }
	preferred = [first, { before: 4, after: 3 }].concat(next).concat([{ before: 2, after: 6 }, last])
	LayeredPreferences.accept(72, hard, preferred) == hard.append(first).concat(next).append(last)
}

## The hard parent can only conflict when the path enters it. An
## earlier child blocks that link even with unrelated nodes between.
## Children omitted from the path cannot block anything.
expect {
	hard = [{ before: 2, after: 0 }, { before: 2, after: 3 }, { before: 2, after: 4 }]
	path = [{ before: 0, after: 1 }, { before: 1, after: 2 }, { before: 2, after: 3 }]
	LayeredPreferences.accept(5, hard, path) == hard.concat([{ before: 0, after: 1 }, { before: 2, after: 3 }])
		and LayeredPreferences.accept(5, hard, path.drop_first(1)) == hard.concat(path.drop_first(1))
		and LayeredPreferences.accept(5, hard, path.take_first(1)) == hard.concat(path.take_first(1))
}

## The hub and its first destination both have long lists of neighbors.
## Node 0 discovers the destination before the hub, so the search for
## 1 → 128 → 129 needs to resume at least one of those lists.
expect {
	fan = Paths.indices_up_to(126)
	hard = [{ before: 0, after: 129 }, { before: 1, after: 128 }, { before: 128, after: 129 }]
		.concat(fan.map(|i| { before: 2 + i, after: 129 }))
		.concat(fan.map(|i| { before: 128, after: 130 + i }))
	first = { before: 129, after: 256 }
	hints = [{ before: 129, after: 1 }, first, { before: 256, after: 1 }]
	LayeredPreferences.accept(257, hard, hints) == hard.append(first)
		and LayeredPreferences.accept(257, hard.rev(), hints) == hard.rev().append(first)
}

## One hinted path joins two independent trees. Keep the accepted link
## 2 → 1 when a later preference first activates 1's child 3. Those
## links lead from 0 to 3 and block 3 → 0.
expect {
	hard = Paths.indices_up_to(130).map(|i| { before: i % 2, after: i + 2 })
	first = { before: 2, after: 1 }
	second = { before: 1, after: 3 }
	hints = [first, second, { before: 3, after: 0 }]
	LayeredPreferences.accept(132, hard, hints) == hard.concat([first, second])
}

## Visit roots by index and siblings in reverse insertion order. The
## three non-isolated leaves have distinct ends. Isolated roots at
## either end do not count against the chain limit.
expect {
	edges = [{ before: 4, after: 1 }, { before: 4, after: 2 }, { before: 2, after: 3 }, { before: 5, after: 6 }]
	LayeredPreferences.directed_forest(8, edges) == Some((Directed(3), { first: [0, 4, 2, 3, 1, 5, 6, 7], end: [1, 5, 4, 4, 5, 7, 7, 8] }))
}

## Each vertex can have at most one parent. A detached cycle can
## satisfy that restriction but still fail the root walk.
expect {
	edge = |before, after| { before, after }
	LayeredPreferences.directed_forest(6, [edge(0, 1), edge(2, 1)]) == None
		and LayeredPreferences.directed_forest(6, [edge(0, 1), edge(2, 3), edge(3, 2)]) == None
		and LayeredPreferences.directed_forest(6, [edge(0, 1), edge(2, 2)]) == None
}

## The paths from 5 to 3 and 7 both pass 2. Reaching 2 suffices
## for both requests. Vertex 6 has independent predecessors.
expect {
	samples = [5.U64, 2, 3, 7, 6]
	upstream = [0.U64, 0, 3, 7, 0, 1, 16, 11]
	common = |bits| LayeredPreferences.common_ancestors(bits, samples, upstream)
	common(4) == 7 and common(12) == 3 and common(28) == 0
}

## The second path starts at a child of 4. Its final preference
## cannot enter 4, even though 4 was absent from the first path.
## The earlier child of 3 belongs to another path and cannot
## reach back to 2 across the break.
expect {
	paths = [{ before: 0, after: 1 }, { before: 2, after: 3 }, { before: 3, after: 4 }]
	back = [{ before: 3, after: 0 }, { before: 4, after: 2 }]
	hub = [{ before: 3, after: 0 }, { before: 3, after: 1 }]
	mixed = back.append({ before: 0, after: 1 })
	LayeredPreferences.accept(5, back, paths) == back.concat(paths.take_first(2))
		and LayeredPreferences.accept(5, hub, paths) == hub.concat(paths)
		and LayeredPreferences.accept(5, mixed, paths) == mixed.concat(paths.take_first(2))
}
