import LayeredBalance
import CompoundRouting
import EdgeIndex
import Geom
import LayeredGroup
import LayeredGrouped
import LayeredOrder
import LayeredPlace
import LayeredRank
import Paths
import PrefixCounts
import Route
import Solver

## Layered layouts for directed graphs read as flow — a complete
## Sugiyama-style pipeline: break cycles with a greedy vertex-ordering
## heuristic that preserves acyclic input, reduce total edge span with a
## bounded network simplex, insert virtual chains,
## order layers by scored median sweeps with transpose polishing, assign
## coordinates by the Brandes-Kopf four-alignment median extended for node
## widths, and route edges as lines, polylines, or smooth curve chains whose
## endpoints clip to the node boundaries. A branch-and-bound layer ordering
## with lower-bound pruning under an explicit effort budget backs the exact
## variant of the public API; every other phase is shared with the sweep.
##
## The public API has a build/run witness and reports edges drawn against the
## flow. Each phase below is a pure helper with bounded iteration and
## deterministic tie-breaking, and is independently tested.
LayeredInternals :: {}.{

	## `[0, 1, .., n - 1]`, the shared building block for every phase below
	## that needs to walk a bounded range of indices.
	indices_up_to : U64 -> List(U64)
	indices_up_to = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## `count` flags, set at each index of `items` below `count`.
	membership_flags : U64, List(U64) -> List(Bool)
	membership_flags = |count, items| items.fold(
		List.repeat(False, count),
		|acc, i| if i < count {
			acc.set(i, True) ?? []
		} else {
			acc
		},
	)

	## Weighted, constrained ranking used by the public Spec surface: the
	## GKNV network simplex with per-edge minimum spans and weighted cut
	## values, so a completed pivot sequence minimizes sum(weight * span).
	rank_nodes_spec : U64, List({ from : U64, to : U64 }), List(F64), List(U64) -> List(U64)
	rank_nodes_spec = |node_count, edges, weights, min_spans| LayeredRank.rank(node_count, edges, weights, min_spans)

	## Start with feasible longest-path ranks and shorten the total edge
	## span by exchanging edges of a tight spanning forest. The exchange
	## limit can stop the search before it reaches the minimum. Every
	## component starts at layer zero. Ignore self-loops. The pipeline
	## orients the other edges to make the graph acyclic first.
	rank_nodes : U64, List({ from : U64, to : U64 }) -> List(U64)
	rank_nodes = |node_count, edges| LayeredRank.rank(node_count, edges, [], [])

	## The total number of layers all edges span under a ranking, self-loops
	## ignored. Lower values mean shorter edges.
	total_span : List(U64), List({ from : U64, to : U64 }) -> U64
	total_span = |ranks, edges|
		edges.fold(
			0,
			|acc, edge| if edge.from == edge.to {
				acc
			} else {
				acc + (ranks.get(edge.to) ?? 0) - (ranks.get(edge.from) ?? 0)
			},
		)

	## Test oracle only: the smallest total edge span over every rank
	## assignment with ranks below `depth`, or `None` when none is feasible.
	## Exponential enumeration — the expects below run it on tiny graphs to
	## check whether `rank_nodes` reaches the minimum on small inputs.
	brute_force_min_span : U64, U64, List({ from : U64, to : U64 }) -> [Some(U64), None]
	brute_force_min_span = |node_count, depth, edges| {
		combo_count = LayeredInternals.indices_up_to(node_count).fold(1, |acc, _i| acc * depth)

		LayeredInternals.indices_up_to(combo_count).fold(
			None,
			|best, code| {
				ranks = LayeredInternals.indices_up_to(node_count).fold(
					{ rest: code, out: [] },
					|state, _i| { rest: state.rest // depth, out: state.out.append(state.rest % depth) },
				).out
				feasible = edges.all(|edge| edge.from == edge.to or (ranks.get(edge.to) ?? 0) > (ranks.get(edge.from) ?? 0))
				if !feasible {
					best
				} else {
					total = LayeredInternals.total_span(ranks, edges)
					match best {
						None => Some(total)
						Some(low) => if total < low {
							Some(total)
						} else {
							Some(low)
						}
					}
				}
			},
		)
	}

	## Splits every edge spanning more than one rank into a chain of unit-span
	## edges through virtual waypoint nodes (zero size), appended after the
	## real nodes. Returns the extended per-node rank list (real ++ virtual),
	## the unit-span edge list over the extended index space, and — index
	## aligned to the original `edges` list — each original edge's full chain
	## of node indices from `from` to `to` inclusive.
	insert_virtual_chains : List(U64), List({ from : U64, to : U64 }) -> { ranks : List(U64), unit_edges : List({ from : U64, to : U64 }), chains : List(List(U64)) }
	insert_virtual_chains = |real_ranks, edges| LayeredOrder.insert_virtual_chains(real_ranks, edges)

	## Groups node indices by rank, in ascending rank then ascending index
	## order — the deterministic initial ordering before median sweeps run.
	group_by_rank : List(U64) -> List(List(U64))
	group_by_rank = |ranks| LayeredOrder.group_by_rank(ranks)

	## Seeds real-node order from a finite node-indexed hint table. Virtual waypoints
	## interpolate their owning edge's endpoints before each layer is sorted.
	hinted_layers : List(List(U64)), List(List(U64)), List({ x : F64, y : F64 }), List(Bool) -> List(List(U64))
	hinted_layers = |layers, chains, hints, reversed_flags| {
		# A real node can be isolated or have only non-ranking edges.
		# Give each one its key before interpolating virtual waypoints.
		# Every node appears once and virtual indices follow real ones.
		count = layers.fold(0, |n, layer| n + layer.len())
		var $keys = List.repeat(0.F64, count)
		for i in 0..<hints.len() {
			$keys = $keys.set(i, (hints.get(i) ?? crash "missing hint").x) ?? []
		}
		if count > hints.len() {
			for edge in 0..<chains.len() {
				chain = chains.get(edge) ?? crash "missing chain"
				if chain.len() > 2 {
					last = chain.len() - 1
					reverse = reversed_flags.get(edge) ?? False
					a = chain.first() ?? crash "missing source"
					b = chain.last() ?? crash "missing target"
					start = (
						hints.get(
							if reverse {
								b
							} else {
								a
							},
						) ?? crash "missing start"
					).x
					end = (
						hints.get(
							if reverse {
								a
							} else {
								b
							},
						) ?? crash "missing end"
					).x
					# Keep the same direction of interpolation for reversed
					# edges to preserve floating-point rounding.
					for i in 1..<last {
						node = chain.get(i) ?? crash "missing waypoint"
						step = if reverse {
							last - i
						} else {
							i
						}
						fraction = step.to_f64() / last.to_f64()
						$keys = $keys.set(node, start + (end - start) * fraction) ?? []
					}
				}
			}
		}
		keys = $keys
		layers.map(
			|layer| layer.sort_with(
				|a, b| {
					ak = keys.get(a) ?? 0
					bk = keys.get(b) ?? 0
					if ak < bk {
						Before
					} else if ak > bk {
						After
					} else if a < b {
						Before
					} else if a > b {
						After
					} else {
						Same
					}
				},
			),
		)
	}

	canonical_hints : List({ node : U64, x : F64, y : F64 }), U64, [Down, Up, Left, Right] -> [Some({ points : List({ x : F64, y : F64 }), by_node : List([Some({ node : U64, x : F64, y : F64 }), None]) }), None]
	canonical_hints = |hints, node_count, direction| {
		valid = hints.keep_if(|hint| hint.node < node_count and F64.is_finite(hint.x) and F64.is_finite(hint.y))
		if valid.is_empty() {
			None
		} else {
			base = LayeredInternals.indices_up_to(node_count).map(|node| Geom.point(node.to_f64(), 0))
			canonical = valid.fold(
				base,
				|points, hint| {
					point = match direction {
						Down => Geom.point(hint.x, hint.y)
						Up => Geom.point(hint.x, 0 - hint.y)
						Right => Geom.point(hint.y, hint.x)
						Left => Geom.point(hint.y, 0 - hint.x)
					}
					points.set(hint.node, point) ?? []
				},
			)
			# Invalid hints were filtered out above. The last valid hint
			# wins for both ordering and the two placement axes.
			by_node = valid.fold(List.repeat(None, node_count), |table, hint| table.set(hint.node, Some(hint)) ?? [])
			Some({ points: canonical, by_node })
		}
	}

	## In declaration order a single pass often suffices. Each raise
	## is forced in every solution, so a feasible result is already
	## the least extension. Check both original edges and all rules.
	ordered_ranks = |initial, edges, min_spans, constraints| {
		var $candidate = initial
		for rule in constraints {
			match rule {
				BeforeLayer(item) => {
					base = $candidate.get(item.first) ?? 0
					wanted = base.plus_wrap(item.minimum_span)
					if wanted < base {
						return None
					}
					if wanted > ($candidate.get(item.second) ?? 0) {
						$candidate = $candidate.set(item.second, wanted) ?? []
					}
				}
				_ => {}
			}
		}
		ranks = $candidate
		lowest = ranks.min() ?? 0
		highest = ranks.max() ?? 0
		at = |node| ranks.get(node) ?? crash "missing layer rank"
		fits = |a, b, gap| at(b) >= at(a) and at(b) - at(a) >= gap
		for rule in constraints {
			holds = match rule {
				SameLayer(pair) => at(pair.first) == at(pair.second)
				BeforeLayer(item) => fits(item.first, item.second, item.minimum_span)
				FirstLayer(node) => at(node) == lowest
				LastLayer(node) => at(node) == highest
			}
			if !holds {
				return None
			}
		}
		for i in 0..<edges.len() {
			e = edges.get(i) ?? crash "missing ranked edge"
			if e.from != e.to and !fits(e.from, e.to, min_spans.get(i) ?? 1) {
				return None
			}
		}
		Some(
			if lowest == 0 {
				ranks
			} else {
				ranks.map(|rank| rank - lowest)
			},
		)
	}

	## Same-layer rules join nodes into groups. Two extra nodes collect
	## all first and all last nodes, even when the rules interleave.
	## Every remaining link has a positive span, so a cycle is impossible
	## to satisfy. In topological order each group needs only one visit.
	constrain_ranks = |node_count, edges, min_spans, initial, constraints| {
		if constraints.is_empty() {
			return Some(initial)
		}
		match LayeredInternals.ordered_ranks(initial, edges, min_spans, constraints) {
			Some(ready) => return Some(ready)
			None => {}
		}
		var $equalities = []
		for rule in constraints {
			match rule {
				SameLayer(pair) => {
					$equalities = $equalities.append({ from: pair.first, to: pair.second })
				}
				FirstLayer(node) => {
					$equalities = $equalities.append({ from: node_count, to: node })
				}
				LastLayer(node) => {
					$equalities = $equalities.append({ from: node_count + 1, to: node })
				}
				BeforeLayer(_) => {}
			}
		}
		groups = Paths.components(Paths.adjacency(node_count + 2, $equalities))
		group = |node| groups.labels.get(node) ?? crash "missing layer group"
		first = group(node_count)
		last = group(node_count + 1)
		var $links = List.with_capacity(edges.len() + constraints.len())
		var $spans = List.with_capacity(edges.len() + constraints.len())
		for i in 0..<edges.len() {
			edge = edges.get(i) ?? crash "missing ranked edge"
			if edge.from != edge.to {
				$links = $links.append({ from: group(edge.from), to: group(edge.to) })
				$spans = $spans.append(min_spans.get(i) ?? 1)
			}
		}
		for rule in constraints {
			match rule {
				BeforeLayer(item) => {
					$links = $links.append({ from: group(item.first), to: group(item.second) })
					$spans = $spans.append(item.minimum_span)
				}
				_ => {}
			}
		}
		links = $links
		spans = $spans
		# No positive link can end at a first node, start at a last
		# node or stay within a group. Sharing both extremes forces
		# the entire drawing onto one layer.
		if first == last {
			return if links.is_empty() {
				Some(List.repeat(0.U64, node_count))
			} else {
				None
			}
		}
		if links.any(|e| e.from == e.to or e.to == first or e.from == last) {
			return None
		}
		outgoing = EdgeIndex.build(groups.count, links, True)
		order = match EdgeIndex.topological_order(groups.count, links, outgoing) {
			Err(Cyclic) => return None
			Ok(sorted) => sorted
		}
		# Preserve the least feasible extension of the original ranks.
		# First groups have no predecessors. Last groups have no
		# successors, so they can take the final maximum in one step.
		var $ranks = List.repeat(0.U64, groups.count)
		for i in 0..<node_count {
			key = group(i)
			base = initial.get(i) ?? crash "missing base rank"
			$ranks = $ranks.set(key, base.max($ranks.get(key) ?? 0)) ?? []
		}
		floor_rank = $ranks.get(first) ?? 0
		var $highest = floor_rank
		for key in order {
			rank = floor_rank.max($ranks.get(key) ?? 0)
			$highest = $highest.max(rank)
			$ranks = $ranks.set(key, rank) ?? []
			for i in EdgeIndex.items(outgoing, key) {
				edge = links.get(i) ?? crash "missing layer link"
				span = spans.get(i) ?? crash "missing layer span"
				wanted = rank.plus_wrap(span)
				if wanted < rank {
					return None
				}
				if wanted > ($ranks.get(edge.to) ?? 0) {
					$ranks = $ranks.set(edge.to, wanted) ?? []
				}
			}
		}
		ranks = $ranks.set(last, $highest) ?? []
		raw = initial.map_with_index(|_, i| ranks.get(group(i)) ?? crash "missing group rank")
		lowest = raw.min() ?? 0
		Some(
			if lowest == 0 {
				raw
			} else {
				raw.map(|rank| rank - lowest)
			},
		)
	}

	explicit_precedences = |rules| rules.map(|rule| { before: rule.before, after: rule.after })

	## Public ordering follows the displayed cross-axis, which is the canonical
	## x axis for every direction transform.
	canonical_precedences = |rules, direction| match direction {
		Down | Up | Right | Left => rules
	}

	precedences_hold = |layers, precedences| {
		if precedences.is_empty() {
			return True
		}
		# Every real and virtual node occurs exactly once.
		count = layers.fold(0, |total, layer| total + layer.len())
		LayeredInternals.precedences_hold_at(LayeredPlace.positions(count, layers), precedences)
	}

	precedences_hold_at = |at, precedences| {
		precedences.all(
			|rule| at.layer_of.get(rule.before) != at.layer_of.get(rule.after)
				or (at.pos.get(rule.before) ?? 0) < (at.pos.get(rule.after) ?? 0),
		)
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
						return LayeredInternals.multi_chains(node_count, forest, rules, required)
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
		labels = forest.end.map_with_index(|end, i| { chain: $id.get(end) ?? 64, at: end - (forest.first.get(i) ?? crash "missing position") })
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
						if (prev.stamp != stamp or prev.at < $best) and LayeredInternals.chain_level(levels, bases, next, $best) <= ceiling {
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
		{ count, widths, labels } = match LayeredInternals.chain_labels(node_count, forest, rules) {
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
				ceiling = LayeredInternals.chain_level($levels, bases, before.chain, before.at)
				if $index > required and LayeredInternals.chain_level($levels, bases, after.chain, after.at) <= ceiling {
					result = LayeredInternals.chain_conflict($reach, { before, after, stamp: $index, ceiling }, { offsets: $offsets, mask: $mask, tree: $tree, count, bases, levels: $levels })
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

	# Record which sampled nodes reach each vertex (or are reachable
	# in the reverse traversal). One new rule propagates only the bits
	# missing from its destination. Each vertex enters the queue once
	# for this update because the same bits travel along every path.
	propagate = |known, queue, root, bits, heads, links, forward| {
		var $known = known
		var $queue = queue
		old = $known.get(root) ?? 0
		if old.bitwise_or(bits) != old {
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
					if prior.bitwise_or(bits) != prior {
						$known = $known.set(w, prior.bitwise_or(bits)) ?? []
						$queue = $queue.set($tail, w) ?? []
						$tail = $tail + 1
					}
				}
			}
		}
		{ known: $known, queue: $queue }
	}

	# Try a single preferred path whose hard rules all point in one
	# direction along it. Keep the simple path certificate even when
	# a hard rule leaves that path or points against another rule.
	monotone_preferences = |node_count, hard, preferred| {
		if preferred.len() >= node_count {
			return None
		}
		first = (preferred.first() ?? crash "missing preference").before
		var $at = List.repeat(0.U64, node_count).set(first, 1) ?? []
		var $last = first
		var $step = 1.U64
		for rule in preferred {
			if rule.before != $last or ($at.get(rule.after) ?? 0) != 0 {
				return None
			}
			$step = $step + 1
			$at = $at.set(rule.after, $step) ?? []
			$last = rule.after
		}
		var $forward = False
		var $backward = False
		for rule in hard {
			a = $at.get(rule.before) ?? 0
			b = $at.get(rule.after) ?? 0
			if a == 0 or b == 0 or a == b {
				return MixedPath
			}
			$forward = $forward or a < b
			$backward = $backward or b < a
			if $forward and $backward {
				return MixedPath
			}
		}
		if !$backward {
			return Some(hard.concat(preferred))
		}
		# A hard edge landing anywhere in the current run reaches
		# its last vertex along accepted preferences. An edge landing
		# earlier cannot re-enter the run. Every hard edge goes back
		# and the only preference crossing that boundary was rejected.
		var $furthest = List.repeat(0.U64, node_count)
		for rule in hard {
			end = $at.get(rule.after) ?? 0
			if end > ($furthest.get(rule.before) ?? 0) {
				$furthest = $furthest.set(rule.before, end) ?? []
			}
		}
		var $start = 1.U64
		var $accepted = hard
		for rule in preferred {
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
	compatible_precedences = |node_count, hard, preferred| {
		if preferred.is_empty() {
			return hard
		}
		if hard.is_empty() {
			return preferred
		}
		path = match LayeredInternals.monotone_preferences(node_count, hard, preferred) {
			Some(accepted) => return accepted
			MixedPath => True
			None => False
		}
		# Start with a topological order of the hard rules. A path
		# back to a candidate's start cannot run past its interval.
		# Cross-layer attachment rules can form a cycle globally, in
		# which case all nodes share one position and we search freely.
		edges = hard.map(|rule| { from: rule.before, to: rule.after })
		outgoing = EdgeIndex.build(node_count, edges, True)
		sorted = EdgeIndex.topological_order(node_count, edges, outgoing)
		forest = LayeredInternals.precedence_forest(
			node_count,
			match sorted {
				Ok(nodes) => nodes
				Err(Cyclic) => LayeredInternals.indices_up_to(node_count)
			},
			outgoing,
			edges,
		)
		rules = hard.concat(preferred)
		# Spread labels across the available range. A move can then
		# pass its target without immediately tying the next vertex.
		# Each preference changes the extremes by at most one, so
		# reserving that many steps at each end also covers cycles.
		stride = (U64.highest - 2 * preferred.len()) // node_count.max(1)
		var $positions = match sorted {
			Ok(order) => match LayeredInternals.chain_precedences(node_count, forest, rules, hard.len()) {
				Some(accepted) => {
					return accepted
				}
				None => {
					# A subtree covering one more node than there are
					# hard rules uses all of them as discovery edges.
					# Its branches stay together in discovery order.
					# Keep independent trees in topological queue order
					# to avoid repeatedly moving entire runs of pairs.
					one_tree = hard.any(
						|e| {
							start = forest.first.get(e.before) ?? crash "missing subtree"
							end = forest.end.get(e.before) ?? crash "missing subtree"
							end - start == hard.len() + 1
						},
					)
					if one_tree {
						forest.first.map(|i| { pos: i * stride + preferred.len(), seen: 0.U64 })
					} else {
						var $initial = List.repeat({ pos: 0.U64, seen: 0.U64 }, node_count)
						for i in 0..<order.len() {
							v = order.get(i) ?? crash "missing vertex"
							$initial = $initial.set(v, { pos: i * stride + preferred.len(), seen: 0.U64 }) ?? []
						}
						$initial
					}
				}
			}
			Err(Cyclic) => List.repeat({ pos: preferred.len(), seen: 0.U64 }, node_count)
		}
		# Every accepted rule points to an equal or larger position.
		# A conflict needs a return path within the two positions.
		# Search both ways, marking disjoint sets in the same queue.
		# When either side runs out we can accept the rule and move
		# that side alone one step beyond the opposite endpoint.
		var $outgoing_heads = List.repeat(0.U64, node_count)
		var $incoming_heads = List.repeat(0.U64, node_count)
		var $links = List.with_capacity(rules.len())
		var $accepted = List.with_capacity(rules.len())

		# One bit per sampled meeting point. For each vertex, upstream
		# records samples that reach it and downstream records samples
		# it reaches. Only accepted rules propagate these facts.
		var $upstream = []
		var $downstream = []
		# As the masks fill, charge each additional sample to a
		# longer search. Common paths can already use earlier bits.
		var $sample = 0.U64
		var $queue = List.repeat(0.U64, node_count)
		var $index = 0.U64
		for rule in rules {
			# Look for a path in the opposite direction to this candidate.
			source = rule.after
			target = rule.before
			$index = $index + 1
			var $meeting = node_count
			var $blocked = False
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
					# Take two forward steps per reverse step. The new
					# endpoint often has few successors, while the previous
					# one has accumulated a long run of predecessors.
					var $reverse_count = 0.U64
					while !$blocked and $forward_count < $left and $reverse_count < node_count - $right {
						v = $queue.get($forward_count) ?? crash "precedence queue"
						u = $queue.get(node_count - 1 - $reverse_count) ?? crash "precedence queue"
						$forward_count = $forward_count + 1
						var $next = $outgoing_heads.get(v) ?? 0
						while !$blocked and $next != 0 {
							w = ($links.get($next - 1) ?? crash "precedence link").after
							$next = ($links.get($next - 1) ?? crash "precedence link").outgoing
							entry = $positions.get(w) ?? crash "missing vertex"
							mark = entry.seen
							if mark == back {
								$blocked = True
								if $forward_count > 256 + 32 * $sample and $sample < 64 {
									$meeting = w
								}
							} else if mark != front and entry.pos <= from {
								$positions = $positions.set(w, { ..entry, seen: front }) ?? []
								$queue = $queue.set($left, w) ?? []
								$left = $left + 1
							}
						}
						$next = if $forward_count == $left or $forward_count % 2 != 0 {
							0
						} else {
							$reverse_count = $reverse_count + 1
							$incoming_heads.get(u) ?? 0
						}
						while !$blocked and $next != 0 {
							w = ($links.get($next - 1) ?? crash "precedence link").before
							$next = ($links.get($next - 1) ?? crash "precedence link").incoming
							entry = $positions.get(w) ?? crash "missing vertex"
							mark = entry.seen
							if mark == front {
								$blocked = True
								if $forward_count > 256 + 32 * $sample and $sample < 64 {
									$meeting = w
								}
							} else if mark != back and entry.pos >= to {
								$positions = $positions.set(w, { ..entry, seen: back }) ?? []
								$right = $right - 1
								$queue = $queue.set($right, w) ?? []
							}
						}
					}
					if !$blocked {
						# Unvisited successors already lie strictly past
						# `from`, so moving to `from + 1` preserves order.
						# Unvisited predecessors lie strictly below `to`.
						forward = $forward_count == $left
						first = if forward {
							0
						} else {
							$right
						}
						pos = if forward {
							from + 1
						} else {
							to - 1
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
			if $meeting != node_count or (!$blocked and $sample > 0) {
				sampling = $meeting != node_count
				if $sample == 0 {
					$upstream = List.repeat(0.U64, node_count)
					$downstream = List.repeat(0.U64, node_count)
				}
				bit = (1.U64).shl_wrap($sample.to_u8_wrap())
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
				f = LayeredInternals.propagate($upstream, $queue, start, bits, $outgoing_heads, $links, True)
				$upstream = f.known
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
				b = LayeredInternals.propagate($downstream, f.queue, finish, back_bits, $incoming_heads, $links, False)
				$downstream = b.known
				$queue = b.queue
				if sampling {
					$sample = $sample + 1
				}
			}
			if !$blocked {
				$accepted = $accepted.append(rule)
				incoming = $incoming_heads.get(source) ?? 0
				out_head = $outgoing_heads.get(target) ?? 0
				first = $incoming_heads.get(target) ?? 0
				# A simple path never names this start vertex again. Leave
				# its rule in the result but bypass it in future searches
				# when redirecting a bounded number of links suffices.
				finished = path and $index > hard.len()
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
					while $cursor != 0 and $count < 4.U64 {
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

	## Hard ordering constraints induced by attachment-rule declaration order. For two
	## consecutive rules on one node, their opposite endpoints must appear
	## in the same order whenever they share a layer.
	attachment_precedences = |graph, attachments| {
		if attachments.len() < 2 {
			return []
		}
		# Orient each validated attachment from the node that owns it,
		# then group by node while retaining declaration order.
		ends = attachments.map(
			|rule| {
				edge = graph.edges.get(rule.edge) ?? crash "validated attachment"
				if rule.endpoint == From {
					edge
				} else { from: edge.to, to: edge.from }
			},
		)
		by_node = EdgeIndex.build(graph.nodes.len(), ends, True)
		var $rules = []
		for n in 0..<graph.nodes.len() {
			var $previous = graph.nodes.len()
			for i in EdgeIndex.items(by_node, n) {
				next = (ends.get(i) ?? crash "attachment index").to
				if $previous != graph.nodes.len() and $previous != next {
					$rules = $rules.append({ before: $previous, after: next })
				}
				$previous = next
			}
		}
		$rules
	}

	## Reproduce repeated passes that move a misplaced predecessor
	## immediately before its successor. The first node can only be
	## overtaken by its predecessors and their own predecessors. The
	## first rule to insert a node there makes it the new first node,
	## so its predecessors get the same treatment starting *after*
	## that rule, wrapping at the end of the pass. Other predecessors
	## of the original node follow in rule order.
	##
	## Visit those groups depth first, emitting each node on return.
	## An already visited node belongs to an earlier group. Each rule
	## is inspected at most twice. A cycle has no valid permutation
	## and is rejected by the precedence check during preparation.
	enforce_precedences = |layers, precedences| {
		if precedences.is_empty() {
			return layers
		}
		size = layers.fold(0, |acc, layer| layer.fold(acc, |inner, v| inner.max(v + 1)))
		at = LayeredPlace.positions(size, layers)
		if LayeredInternals.precedences_hold_at(at, precedences) {
			return layers
		}
		incoming = EdgeIndex.build(size, precedences.map(|rule| { from: rule.before, to: rule.after }), False)
		var $seen = List.repeat(False, size)
		var $ordered = List.with_capacity(layers.len())
		for layer in layers {
			var $result = List.with_capacity(layer.len())
			var $stack = layer.rev().map(|v| Visit(v, 0))
			while !$stack.is_empty() {
				frame = $stack.last() ?? crash "pending precedence"
				$stack = $stack.drop_last(1)
				match frame {
					Finish(v) => {
						$result = $result.append(v)
					}
					Visit(v, _) if ($seen.get(v) ?? False) => {}
					Visit(v, start) => {
						$seen = $seen.set(v, True) ?? []
						$stack = $stack.append(Finish(v))
						row = EdgeIndex.items(incoming, v)
						split = row.find_first_index(|j| j >= start) ?? 0
						# Push the rotated row backwards for LIFO traversal.
						for k in 0..<row.len() {
							slot = (split + row.len() - 1 - k) % row.len()
							j = row.get(slot) ?? crash "incoming rule"
							u = (precedences.get(j) ?? crash "rule index").before
							if at.layer_of.get(u) == at.layer_of.get(v) {
								$stack = $stack.append(Visit(u, j + 1))
							}
						}
					}
				}
			}
			$ordered = $ordered.append($result)
		}
		$ordered
	}

	## Total crossings of a complete ordering — the score the ordering phase
	## minimizes and reports its best against. Nodes at or beyond
	## `node_total` belong to no layer.
	total_crossings : U64, List(List(U64)), List({ from : U64, to : U64 }) -> U64
	total_crossings = |_node_total, layers, unit_edges| LayeredOrder.total_crossings(layers, unit_edges)

	## Orders every layer to reduce edge crossings: rounds of a down then up
	## median sweep followed by an adjacent-swap transpose polish, each round
	## scored by total crossings. The best-scoring ordering seen is kept, and
	## the search stops early when a round fails to improve it, at a perfect
	## score of zero, or at the round cap. Every choice inside is
	## deterministic, so the result is too.
	order_layers : List(List(U64)), List({ from : U64, to : U64 }), U64 -> List(List(U64))
	order_layers = |layers, unit_edges, rounds| LayeredOrder.order(layers, unit_edges, rounds, Median)

	## `order_layers` with a choice of sweep: `Median` as above, or `Average`
	## sweeps keyed by mean neighbor position without the swap polish.
	order_layers_by : List(List(U64)), List({ from : U64, to : U64 }), U64, [Median, Average] -> List(List(U64))
	order_layers_by = |layers, unit_edges, rounds, method| LayeredOrder.order(layers, unit_edges, rounds, method)

	## Exact crossing minimization by branch and bound: minimizes the total
	## number of edge crossings between adjacent layers over every per-layer
	## ordering. The scored sweep above provides the incumbent ordering and
	## its crossing count; layers are then fixed top to bottom, each layer's
	## permutations enumerated lexicographically over node indices, and a
	## branch is pruned once the crossings among its fully fixed layer pairs
	## reach the incumbent's count. Every permutation step tried spends one
	## unit of `effort_cap`, so a cap of 0 returns the sweep's ordering
	## unsearched. `proven_optimal` is `True` when the search space was
	## exhausted within the cap or the best ordering reached zero crossings
	## (trivially optimal), and `False` when the cap ended the search first —
	## the best ordering seen, never worse than the sweep's, is still
	## returned. Fixed enumeration order and no randomness keep the search
	## deterministic.
	exact_order_layers : List(List(U64)), List({ from : U64, to : U64 }), U64 -> { layers : List(List(U64)), proven_optimal : Bool }
	exact_order_layers = |layers, unit_edges, effort_cap| {
		incumbent = LayeredInternals.order_layers(layers, unit_edges, 4)
		initial = LayeredOrder.flatten(incumbent, unit_edges)
		shape = initial.shape
		outgoing = LayeredRank.adjacency(shape.size, unit_edges, True)
		var $best = initial.order.flat
		var $least = LayeredOrder.total_flat(shape, initial.order, outgoing, unit_edges)
		if $least == 0 or effort_cap == 0 {
			return { layers: incumbent, proven_optimal: $least == 0 }
		}

		# Each layer has a circular list of unused nodes, with a sentinel
		# after the node IDs. Append in ID order for lexicographic search.
		# A removed node keeps its two links until we undo its choice.
		n = initial.order.flat.len()
		var $next = LayeredOrder.indices(shape.size + layers.len())
		var $prev = LayeredOrder.indices(shape.size + layers.len())
		for v in 0..<shape.size {
			layer = shape.layer_of.get(v) ?? crash "missing node layer"
			if layer < layers.len() {
				head = shape.size + layer
				tail = $prev.get(head) ?? crash "missing layer sentinel"
				$next = $next.set(tail, v) ?? []
				$prev = $prev.set(v, tail) ?? []
				$next = $next.set(v, head) ?? []
				$prev = $prev.set(head, v) ?? []
			}
		}

		# The first depth entries hold the chosen prefix. A full layer
		# fixes the next gap, so score just its outgoing edges with the
		# same strict inversion counter used by the sweep.
		var $flat = List.repeat(0.U64, n)
		var $pos = List.repeat(0.U64, shape.size)
		var $cost = List.repeat(0.U64, n + 1)
		var $depth = 0.U64
		var $left = effort_cap
		first = initial.order.flat.first() ?? crash "a crossing requires nodes"
		var $cursor = $next.get(shape.size + (shape.layer_of.get(first) ?? crash "missing first layer")) ?? crash "missing first choice"
		while $least != 0 {
			if $cursor >= shape.size {
				# No more siblings. Restore the parent and resume at its
				# successor. Backtracking never consumes effort.
				if $depth == 0 {
					break
				}
				$depth = $depth - 1
				v = $flat.get($depth) ?? crash "missing previous choice"
				a = $prev.get(v) ?? crash "missing predecessor"
				b = $next.get(v) ?? crash "missing successor"
				$next = $next.set(a, v) ?? []
				$prev = $prev.set(b, v) ?? []
				$cursor = b
			} else {
				if $left == 0 {
					return { layers: LayeredOrder.unflatten(shape, $best), proven_optimal: False }
				}
				$left = $left - 1
				v = $cursor
				a = $prev.get(v) ?? crash "missing predecessor"
				b = $next.get(v) ?? crash "missing successor"
				$next = $next.set(a, b) ?? []
				$prev = $prev.set(b, a) ?? []
				layer = shape.layer_of.get(v) ?? crash "missing layer"
				start = shape.starts.get(layer) ?? crash "missing layer start"
				end = shape.starts.get(layer + 1) ?? crash "missing layer end"
				$flat = $flat.set($depth, v) ?? []
				$pos = $pos.set(v, $depth - start) ?? []
				prefix = $cost.get($depth) ?? crash "missing prefix cost"
				$depth = $depth + 1
				complete = $depth == end
				added = if complete and layer > 0 {
					LayeredOrder.gap_crossings(shape, { flat: $flat, pos: $pos }, outgoing, unit_edges, layer - 1)
				} else {
					0
				}
				total = prefix + added
				$cost = $cost.set($depth, total) ?? []
				if $depth == n {
					if total < $least {
						$least = total
						$best = $flat
					}
					$cursor = shape.size
				} else if complete and total >= $least {
					$cursor = shape.size
				} else {
					node = initial.order.flat.get($depth) ?? crash "missing layer slot"
					row = shape.layer_of.get(node) ?? crash "missing slot layer"
					$cursor = $next.get(shape.size + row) ?? crash "missing layer choice"
				}
			}
		}
		{ layers: LayeredOrder.unflatten(shape, $best), proven_optimal: True }
	}

	## One median sweep: reorders every layer but the first by the median
	## position of its neighbors in the previous layer (`Down`), or every
	## layer but the last by the median position in the next layer (`Up`).
	## Ties keep their current order, so a sweep is deterministic.
	sweep_median : List(List(U64)), List({ from : U64, to : U64 }), [Down, Up] -> List(List(U64))
	sweep_median = |layers, unit_edges, direction| LayeredOrder.sweep_layers(layers, unit_edges, direction)

	layer_max_height : List(U64), List(F64) -> F64
	layer_max_height = |layer, heights|
		layer.fold(
			0,
			|acc, node| {
				h = heights.get(node) ?? 0
				if h > acc {
					h
				} else {
					acc
				}
			},
		)

	## One Brandes-Kopf vertical alignment in transformed space: layers arrive
	## top to bottom with nodes ordered left to right for the favored corner.
	## Each node aligns to the median of its upper neighbors when that segment
	## is not a type-1 conflict (an ordinary segment crossing an inner segment
	## between two virtual waypoints) and alignment stays left-to-right
	## monotone within the layer, chaining nodes into vertical blocks. Returns
	## each node's block root (the block's topmost node in transformed space).
	block_roots : U64, List(List(U64)), U64, List({ from : U64, to : U64 }) -> List(U64)
	block_roots = |node_total, layers, real_count, unit_edges| LayeredPlace.block_roots(node_total, layers, real_count, unit_edges)

	## Left-compacts one alignment: every block sits as far left as the
	## separation constraints between horizontally adjacent nodes allow —
	## centers at least (width_u + width_v) / 2 + node_gap apart — the
	## longest-path solution over the block ordering, which is acyclic
	## because aligned blocks never cross.
	compact_blocks : U64, List(List(U64)), List(U64), List(F64), F64 -> List(F64)
	compact_blocks = |node_total, layers, roots, widths, node_gap| LayeredPlace.compact_blocks(node_total, layers, roots, widths, node_gap)

	## One of the four alignment candidates. Mirrored layer orders reuse the
	## same upper-left core: reversing each layer favors the right corner
	## (flip x back by negation), reversing the layer list favors the lower
	## one.
	alignment_candidate : U64, List(List(U64)), U64, List({ from : U64, to : U64 }), List(F64), F64, [UpperLeft, UpperRight, LowerLeft, LowerRight] -> List(F64)
	alignment_candidate = |node_total, layers, real_count, unit_edges, widths, node_gap, corner| {
		transformed = match corner {
			UpperLeft => layers
			UpperRight => layers.map(|layer| layer.rev())
			LowerLeft => layers.rev()
			LowerRight => layers.rev().map(|layer| layer.rev())
		}
		roots = LayeredInternals.block_roots(node_total, transformed, real_count, unit_edges)
		xs = LayeredInternals.compact_blocks(node_total, transformed, roots, widths, node_gap)
		match corner {
			UpperLeft => xs
			LowerLeft => xs
			UpperRight => xs.map(|x| 0 - x)
			LowerRight => xs.map(|x| 0 - x)
		}
	}

	## Horizontal extent of a candidate assignment, node widths included.
	candidate_extent : U64, List(F64), List(F64) -> { lo : F64, hi : F64 }
	candidate_extent = |node_total, xs, widths|
		match LayeredInternals.indices_up_to(node_total).fold(
			None,
			|acc, v| {
				x = xs.get(v) ?? 0
				w = widths.get(v) ?? 0
				left = x - w / 2
				right = x + w / 2
				match acc {
					None => Some({ lo: left, hi: right })
					Some(e) => Some({ lo: e.lo.min(left), hi: e.hi.max(right) })
				}
			},
		) {
			None => { lo: 0, hi: 0 }
			Some(extent) => extent
		}

	## Balanced per-node median of the four alignment candidates: candidates
	## align on the narrowest one — left-favoring candidates by left edge,
	## right-favoring by right edge — then every node takes the average of
	## its two middle values. Separation survives the median because every
	## candidate satisfies it.
	balanced_median_x : U64, List(List(U64)), U64, List({ from : U64, to : U64 }), List(F64), F64 -> List(F64)
	balanced_median_x = |node_total, layers, real_count, unit_edges, widths, node_gap| {
		ul = LayeredInternals.alignment_candidate(node_total, layers, real_count, unit_edges, widths, node_gap, UpperLeft)
		ur = LayeredInternals.alignment_candidate(node_total, layers, real_count, unit_edges, widths, node_gap, UpperRight)
		ll = LayeredInternals.alignment_candidate(node_total, layers, real_count, unit_edges, widths, node_gap, LowerLeft)
		lr = LayeredInternals.alignment_candidate(node_total, layers, real_count, unit_edges, widths, node_gap, LowerRight)

		extents = [ul, ur, ll, lr].map(|xs| LayeredInternals.candidate_extent(node_total, xs, widths))
		first_extent = extents.get(0) ?? { lo: 0, hi: 0 }
		narrowest = extents.fold_with_index(
			{ index: 0, width: first_extent.hi - first_extent.lo },
			|acc, extent, i| {
				width = extent.hi - extent.lo
				if width < acc.width {
					{ index: i, width }
				} else {
					acc
				}
			},
		)
		target = extents.get(narrowest.index) ?? { lo: 0, hi: 0 }

		shifts = extents.map_with_index(
			|extent, i| if i == 0 or i == 2 {
				target.lo - extent.lo
			} else {
				target.hi - extent.hi
			},
		)

		ul_shift = shifts.get(0) ?? 0
		ur_shift = shifts.get(1) ?? 0
		ll_shift = shifts.get(2) ?? 0
		lr_shift = shifts.get(3) ?? 0
		ul.map_with_index(
			|x, v| LayeredBalance.middle_mean(
				x + ul_shift,
				(ur.get(v) ?? 0) + ur_shift,
				(ll.get(v) ?? 0) + ll_shift,
				(lr.get(v) ?? 0) + lr_shift,
			),
		)
	}

	## Brandes-Kopf coordinate assignment, extended for real node widths:
	## mark type-1 conflicts, run the four direction-favoring alignment and
	## compaction passes, take the balanced per-node median, then shift so the
	## leftmost node box starts at x = 0. Layer tops stack by cumulative
	## per-layer maximum height plus `layer_gap`. Chains of virtual
	## waypoints align vertically, so long edges run straight.
	assign_coordinates : List(List(U64)), List({ from : U64, to : U64 }), U64, List(F64), List(F64), F64, F64 -> List({ x : F64, y : F64 })
	assign_coordinates = |layers, unit_edges, real_count, widths, heights, node_gap, layer_gap| {
		node_total = widths.len()
		xs = LayeredInternals.balanced_median_x(node_total, layers, real_count, unit_edges, widths, node_gap)
		left_edge = LayeredInternals.candidate_extent(node_total, xs, widths).lo
		var $positions = List.repeat(Geom.point(0, 0), node_total)
		var $y_cursor = 0
		for layer in layers {
			max_height = LayeredInternals.layer_max_height(layer, heights)
			for node in layer {
				if node < node_total {
					x = (xs.get(node) ?? 0) - left_edge
					h = heights.get(node) ?? 0
					$positions = $positions.set(node, Geom.point(x, $y_cursor + h / 2)) ?? []
				}
			}
			$y_cursor = $y_cursor + max_height + layer_gap
		}
		$positions
	}

	distance : { x : F64, y : F64 }, { x : F64, y : F64 } -> F64
	distance = |a, b| {
		dx = b.x - a.x
		dy = b.y - a.y
		(dx * dx + dy * dy).sqrt()
	}

	## Clips a source-to-target point list's two endpoints to the source and
	## target node boxes, so arrowheads land on the boundary rather than
	## inside it. Interior waypoints are untouched; a route shorter than two
	## points passes through unchanged.
	clip_route_ends : List({ x : F64, y : F64 }), { width : F64, height : F64 }, { width : F64, height : F64 } -> List({ x : F64, y : F64 })
	clip_route_ends = |points, source_size, target_size| {
		count = points.len()
		if count < 2 {
			points
		} else {
			first = points.get(0) ?? Geom.point(0, 0)
			second = points.get(1) ?? Geom.point(0, 0)
			second_last = points.get(count - 2) ?? Geom.point(0, 0)
			last = points.get(count - 1) ?? Geom.point(0, 0)

			clipped_first = Geom.clip_to_node(first, source_size, second)
			clipped_last = Geom.clip_to_node(last, target_size, second_last)

			# Both indices exist because count is at least two.
			with_first = points.set(0, clipped_first) ?? []
			with_first.set(count - 1, clipped_last) ?? []
		}
	}

	## One tangent vector per point of a smooth curve through `points`: an
	## interior tangent follows the direction between its two neighbors,
	## scaled to a third of the shorter adjacent segment (so the curve never
	## overshoots past a neighboring waypoint); an endpoint tangent follows
	## its one adjacent segment, scaled to a third of that segment's length.
	## Coincident points produce a zero tangent, keeping the curve finite.
	curve_tangents : List({ x : F64, y : F64 }) -> List({ x : F64, y : F64 })
	curve_tangents = |points| {
		count = points.len()
		if count < 2 {
			points.map(|_point| Geom.point(0, 0))
		} else {
			points.map_with_index(
				|point, i| {
					if i == 0 {
						next = points.get(1) ?? point
						Geom.point((next.x - point.x) / 3, (next.y - point.y) / 3)
					} else if i == count - 1 {
						prev = points.get(i - 1) ?? point
						Geom.point((point.x - prev.x) / 3, (point.y - prev.y) / 3)
					} else {
						prev = points.get(i - 1) ?? point
						next = points.get(i + 1) ?? point
						dx = next.x - prev.x
						dy = next.y - prev.y
						len = (dx * dx + dy * dy).sqrt()
						if len == 0 {
							Geom.point(0, 0)
						} else {
							scale = LayeredInternals.distance(prev, point).min(LayeredInternals.distance(point, next)) / 3
							Geom.point(dx / len * scale, dy / len * scale)
						}
					}
				},
			)
		}
	}

	## A cubic segment per consecutive point pair, control points one tangent
	## along from each end — a deterministic smooth path through every
	## waypoint.
	curve_through : List({ x : F64, y : F64 }) -> List(
		{
			from : { x : F64, y : F64 },
			ctl_a : { x : F64, y : F64 },
			ctl_b : { x : F64, y : F64 },
			to : { x : F64, y : F64 },
		},
	)
	curve_through = |points| {
		tangents = LayeredInternals.curve_tangents(points)
		segment_count = if points.len() < 2 {
			0
		} else {
			points.len() - 1
		}

		LayeredInternals.indices_up_to(segment_count).map(
			|i| {
				from = points.get(i) ?? Geom.point(0, 0)
				to = points.get(i + 1) ?? Geom.point(0, 0)
				from_tangent = tangents.get(i) ?? Geom.point(0, 0)
				to_tangent = tangents.get(i + 1) ?? Geom.point(0, 0)
				{
					from,
					ctl_a: Geom.point(from.x + from_tangent.x, from.y + from_tangent.y),
					ctl_b: Geom.point(to.x - to_tangent.x, to.y - to_tangent.y),
					to,
				}
			},
		)
	}

	# An edge without interior points needs no temporary list. Clip
	# each end toward the other node's original center.
	clipped_line : Geom.Point, Geom.Point, { width : F64, height : F64 }, { width : F64, height : F64 } -> Geom.Route
	clipped_line = |from, to, source_size, target_size| Line(Geom.clip_to_node(from, source_size, to), Geom.clip_to_node(to, target_size, from))

	## Builds one route from an already clipped source-to-target point list.
	## Two points always draw a straight `Line`; longer chains keep their
	## bends as a `Polyline` or smooth them into a `Curves` chain, per the
	## requested style.
	make_route : List({ x : F64, y : F64 }), [Straight, Curved] -> Geom.Route
	make_route = |points, route_style|
		match points {
			[a, b] => Line(a, b)
			_ =>
				match route_style {
					Straight => Polyline(points)
					Curved => Curves(LayeredInternals.curve_through(points))
				}
		}

	# Fold the two endpoints of a line in place. Keep the same order
	# as a walk over the full list, including control points on curves.
	fold_route = |route, initial, visit| match route {
		Line(a, b) => visit(visit(initial, a), b)
		_ => LayeredInternals.route_extent_points(route).fold(initial, visit)
	}

	## Every point a route can reach, control points included — the set a
	## bounding box must cover.
	route_extent_points : Geom.Route -> List({ x : F64, y : F64 })
	route_extent_points = |route|
		match route {
			Line(a, b) => [a, b]
			Polyline(points) => points
			Curves(segments) =>
				segments.fold(
					[],
					|acc, segment| acc.append(segment.from).append(segment.ctl_a).append(segment.ctl_b).append(segment.to),
				)
		}

	translate_route : Geom.Route, F64, F64 -> Geom.Route
	translate_route = |route, dx, dy| {
		shift = |p| Geom.point(p.x + dx, p.y + dy)
		match route {
			Line(a, b) => Line(shift(a), shift(b))
			Polyline(points) => Polyline(points.map(shift))
			Curves(segments) =>
				Curves(
					segments.map(
						|segment| {
							from: shift(segment.from),
							ctl_a: shift(segment.ctl_a),
							ctl_b: shift(segment.ctl_b),
							to: shift(segment.to),
						},
					),
				)
		}
	}

	transform_point = |point, direction| match direction {
		Down => point
		Up => Geom.point(point.x, 0 - point.y)
		Right => Geom.point(point.y, point.x)
		Left => Geom.point(0 - point.y, point.x)
	}

	transform_route = |route, direction| {
		shift = |p| LayeredInternals.transform_point(p, direction)
		match route {
			Line(a, b) => Line(shift(a), shift(b))
			Polyline(points) => Polyline(points.map(shift))
			Curves(segments) => Curves(segments.map(|s| { from: shift(s.from), ctl_a: shift(s.ctl_a), ctl_b: shift(s.ctl_b), to: shift(s.to) }))
		}
	}

	## The placement router needs the interior virtual-chain points, without
	## the clipped node-boundary endpoints of the provisional route.
	interior_route_points = |candidate_route| match candidate_route {
		Polyline(points) if points.len() > 2 => points.drop_first(1).drop_last(1)
		_ => []
	}

	flow_coordinate = |point, direction| match direction {
		Down | Up => point.y
		Left | Right => point.x
	}

	cross_coordinate = |point, direction| match direction {
		Down | Up => point.x
		Left | Right => point.y
	}

	with_flow = |point, value, direction| match direction {
		Down | Up => { ..point, y: value }
		Left | Right => { ..point, x: value }
	}

	with_cross = |point, value, direction| match direction {
		Down | Up => { ..point, x: value }
		Left | Right => { ..point, y: value }
	}

	apply_pins = |positions, ranks, pins, direction| {
		if pins.is_empty() {
			return positions
		}
		# Preserve the first pin's flow coordinate on each layer, including
		# the sign of zero. Ranks are bounded by the prepared layer count.
		var $flows = List.repeat(None, (ranks.max() ?? 0) + 1)
		for pin in pins {
			rank = ranks.get(pin.node) ?? crash "validated pin"
			if ($flows.get(rank) ?? None) == None {
				$flows = $flows.set(rank, Some(LayeredInternals.flow_coordinate(pin, direction))) ?? []
			}
		}
		flows = $flows
		flowed = positions.map_with_index(
			|position, node| match flows.get(ranks.get(node) ?? 0) ?? None {
				Some(value) => LayeredInternals.with_flow(position, value, direction)
				None => position
			},
		)
		pins.fold(
			flowed,
			|placed, pin| {
				point = placed.get(pin.node) ?? crash "validated pin"
				placed.set(pin.node, LayeredInternals.with_cross(point, LayeredInternals.cross_coordinate(pin, direction), direction)) ?? []
			},
		)
	}

	valid_hint_for = |hints, node| match hints.get(node) ?? None {
		Some(hint) => Ok(hint)
		None => Err(Missing)
	}

	apply_hints = |positions, ordered_layers, nodes, hints, direction, node_gap, layer_gap| {
		real_layers = ordered_layers.map(|layer| layer.keep_if(|node| node < nodes.len())).keep_if(|layer| !layer.is_empty())
		crossed = real_layers.fold(
			positions,
			|placed, layer| {
				variables = layer.map(
					|node| match LayeredInternals.valid_hint_for(hints, node) {
						Ok(hint) => { position: LayeredInternals.cross_coordinate(hint, direction), weight: 4 }
						Err(_) => { position: LayeredInternals.cross_coordinate(placed.get(node) ?? Geom.point(0, 0), direction), weight: 1 }
					},
				)
				constraints = if layer.len() < 2 {
					[]
				} else {
					LayeredInternals.indices_up_to(layer.len() - 1).map(
						|i| {
							left_node = nodes.get(layer.get(i) ?? 0) ?? { width: 0, height: 0 }
							right_node = nodes.get(layer.get(i + 1) ?? 0) ?? { width: 0, height: 0 }
							left_size = match direction {
								Down | Up => left_node.width
								Left | Right => left_node.height
							}
							right_size = match direction {
								Down | Up => right_node.width
								Left | Right => right_node.height
							}
							{ left: i, right: i + 1, gap: left_size / 2 + right_size / 2 + node_gap }
						},
					)
				}
				solved = Solver.project(variables, constraints)
				layer.fold_with_index(placed, |updated, node, i| updated.set(node, LayeredInternals.with_cross(updated.get(node) ?? Geom.point(0, 0), solved.get(i) ?? 0, direction)) ?? [])
			},
		)
		flow_variables = real_layers.map(
			|layer| {
				hinted = layer.keep_oks(|node| LayeredInternals.valid_hint_for(hints, node))
				base = LayeredInternals.flow_coordinate(crossed.get(layer.first() ?? 0) ?? Geom.point(0, 0), direction)
				target = if hinted.is_empty() {
					base
				} else {
					hinted.map(|hint| LayeredInternals.flow_coordinate(hint, direction)).sum() / hinted.len().to_f64()
				}
				signed = match direction {
					Down | Right => target
					Up | Left => 0 - target
				}
				{
					position: signed,
					weight: if hinted.is_empty() {
						1
					} else {
						4
					},
				}
			},
		)
		flow_constraints = if real_layers.len() < 2 {
			[]
		} else {
			LayeredInternals.indices_up_to(real_layers.len() - 1).map(
				|i| {
					layer_size = |layer| layer.fold(
						0,
						|largest, node| {
							item = nodes.get(node) ?? { width: 0, height: 0 }
							size = match direction {
								Down | Up => item.height
								Left | Right => item.width
							}
							largest.max(size)
						},
					)
					left_size = layer_size(real_layers.get(i) ?? [])
					right_size = layer_size(real_layers.get(i + 1) ?? [])
					{ left: i, right: i + 1, gap: left_size / 2 + right_size / 2 + layer_gap }
				},
			)
		}
		flow_solved = Solver.project(flow_variables, flow_constraints)
		real_layers.fold_with_index(
			crossed,
			|placed, layer, i| {
				signed = flow_solved.get(i) ?? 0
				flow = match direction {
					Down | Right => signed
					Up | Left => 0 - signed
				}
				layer.fold(placed, |updated, node| updated.set(node, LayeredInternals.with_flow(updated.get(node) ?? Geom.point(0, 0), flow, direction)) ?? [])
			},
		)
	}

	pin_geometry_conflict = |layers, nodes, pins, direction, node_gap, layer_gap| {
		if pins.len() < 2 {
			return False
		}
		# Every accepted pin names a different node. The real layers are
		# in flow order and each layer is in cross-axis order.
		by_node = pins.fold(List.repeat(None, nodes.len()), |table, pin| table.set(pin.node, Some(pin)) ?? [])
		var $last_flow = None
		for layer in layers {
			var $previous = []
			var $widest = 0.F64
			for node in layer {
				match by_node.get(node) ?? None {
					None => {}
					Some(pin) => {
						flow = LayeredInternals.flow_coordinate(pin, direction)
						match $last_flow {
							Some(last) if $previous.is_empty() => {
								delta = match direction {
									Down | Right => flow - last
									Up | Left => last - flow
								}
								if delta < layer_gap {
									return True
								}
							}
							Some(last) if last != flow => return True
							_ => {}
						}
						$last_flow = Some(flow)
						item = nodes.get(node) ?? crash "real layer node"
						width = match direction {
							Down | Up => item.width
							Left | Right => item.height
						}
						cross = LayeredInternals.cross_coordinate(pin, direction)
						# Check the nearest pin first. Earlier pins are at least as
						# far away. Stop once even the widest would fit, retaining
						# the exact pairwise comparison for mixed sizes.
						var $i = $previous.len()
						while $i > 0 {
							$i = $i - 1
							other = $previous.get($i) ?? crash "earlier pin"
							gap = cross - other.cross
							if gap < other.width / 2 + width / 2 + node_gap {
								return True
							}
							if gap >= $widest / 2 + width / 2 + node_gap {
								break
							}
						}
						$widest = $widest.max(width)
						$previous = $previous.append({ cross, width })
					}
				}
			}
		}
		False
	}

	move_waypoints = |routes, old_positions, new_positions, edges, direction| routes.map_with_index(
		|candidate, edge_index| {
			old = LayeredInternals.interior_route_points(candidate)
			edge = edges.get(edge_index) ?? { from: 0, to: 0 }
			from_old = old_positions.get(edge.from) ?? Geom.point(0, 0)
			to_old = old_positions.get(edge.to) ?? from_old
			from_new = new_positions.get(edge.from) ?? from_old
			to_new = new_positions.get(edge.to) ?? to_old
			count = old.len() + 1
			old.map_with_index(
				|point, i| {
					fraction = (i + 1).to_f64() / count.to_f64()
					from_delta = LayeredInternals.flow_coordinate(from_new, direction) - LayeredInternals.flow_coordinate(from_old, direction)
					to_delta = LayeredInternals.flow_coordinate(to_new, direction) - LayeredInternals.flow_coordinate(to_old, direction)
					delta = from_delta * (1 - fraction) + to_delta * fraction
					flowed = LayeredInternals.with_flow(point, LayeredInternals.flow_coordinate(point, direction) + delta, direction)
					from_cross = LayeredInternals.cross_coordinate(from_new, direction)
					to_cross = LayeredInternals.cross_coordinate(to_new, direction)
					cross = LayeredInternals.cross_coordinate(flowed, direction)
					bounded_cross = if from_cross == to_cross {
						cross
					} else {
						cross.max(from_cross.min(to_cross)).min(from_cross.max(to_cross))
					}
					LayeredInternals.with_cross(flowed, bounded_cross, direction)
				},
			)
		},
	)

	## Full minimal Sugiyama pipeline: rank, split long edges into virtual
	## chains, order layers by median sweeps, assign coordinates, then route
	## each original edge as a `Line` (unit span) or `Polyline` (through its
	## chain's virtual waypoints). Output `positions`/`routes` are index
	## aligned to the input `nodes`/`edges`; virtual nodes never escape.
	sugiyama : List({ width : F64, height : F64 }),
	List({ from : U64, to : U64 }),
	F64,
	F64 -> {
		positions : List({ x : F64, y : F64 }),
		bounds : { x : F64, y : F64, width : F64, height : F64 },
		routes : List(Geom.Route),
	}
	sugiyama = |nodes, edges, node_gap, layer_gap| {
		if nodes.is_empty() {
			{ positions: [], bounds: Geom.empty_bounds, routes: [] }
		} else {
			real_ranks = LayeredInternals.rank_nodes(nodes.len(), edges)
			extended = LayeredInternals.insert_virtual_chains(real_ranks, edges)

			virtual_count = extended.ranks.len() - nodes.len()
			widths = nodes.map(|n| n.width).concat(List.repeat(0, virtual_count))
			heights = nodes.map(|n| n.height).concat(List.repeat(0, virtual_count))

			layers = LayeredInternals.group_by_rank(extended.ranks)
			ordered = LayeredInternals.order_layers(layers, extended.unit_edges, 4)
			all_positions = LayeredInternals.assign_coordinates(ordered, extended.unit_edges, nodes.len(), widths, heights, node_gap, layer_gap)

			positions = all_positions.take_first(nodes.len())

			routes = extended.chains.map(
				|chain|
					match chain {
						[a, b] => Line(all_positions.get(a) ?? Geom.point(0, 0), all_positions.get(b) ?? Geom.point(0, 0))
						_ => Polyline(chain.keep_oks(|idx| all_positions.get(idx)))
					},
			)

			max_right = positions.fold_with_index(
				0,
				|acc, p, i| {
					w = (nodes.get(i) ?? { width: 0, height: 0 }).width
					right = p.x + w / 2
					if right > acc {
						right
					} else {
						acc
					}
				},
			)
			max_bottom = positions.fold_with_index(
				0,
				|acc, p, i| {
					h = (nodes.get(i) ?? { width: 0, height: 0 }).height
					bottom = p.y + h / 2
					if bottom > acc {
						bottom
					} else {
						acc
					}
				},
			)

			{
				positions,
				bounds: { ..Geom.empty_bounds, width: max_right, height: max_bottom },
				routes,
			}
		}
	}

	## `Layered.Sweep`: the bounded-effort Sugiyama pipeline above.
	sweep : List({ width : F64, height : F64 }),
	List({ from : U64, to : U64 }),
	F64,
	F64 -> {
		positions : List({ x : F64, y : F64 }),
		bounds : { x : F64, y : F64, width : F64, height : F64 },
		routes : List(Geom.Route),
	}
	sweep = |nodes, edges, node_gap, layer_gap| LayeredInternals.sugiyama(nodes, edges, node_gap, layer_gap)

	## Orient every edge forward along a greedy vertex ordering (the
	## Eades-Lin-Smyth feedback-arc heuristic): repeatedly move a sink to the
	## right end of the ordering, else a source to the left end, else the
	## vertex maximizing outdegree minus indegree to the left end; edges that
	## point backward in the finished ordering are reversed. An acyclic graph
	## always yields an ordering with no backward edge — whatever its index
	## order — so callers' orientations survive untouched, and on cyclic
	## graphs fewer than half of all edges are ever reversed. Ties break by
	## lowest vertex index, keeping the orientation deterministic.
	orient_edges : U64,
	List({ from : U64, to : U64 }) -> {
		edges : List({ from : U64, to : U64 }),
		reversed : List(U64),
		reversed_flags : List(Bool),
	}
	orient_edges = |node_count, edges| LayeredRank.orient(node_count, edges)

	## Everything downstream of layer ordering, shared by the sweep and exact
	## witnesses: assign coordinates to the ordered layers, route every
	## original edge through its chain (re-reversing routes for edges drawn
	## against the flow), and normalize positions, routes, and bounds so the
	## drawing starts at the origin.
	finish_layout : {
		nodes : List({ width : F64, height : F64 }),
		edges : List({ from : U64, to : U64 }),
		reversed : List(U64),
		reversed_flags : List(Bool),
		real_ranks : List(U64),
		extended_ranks : List(U64),
		chains : List(List(U64)),
		unit_edges : List({ from : U64, to : U64 }),
		ordered_layers : List(List(U64)),
		direction : [Down, Up, Left, Right],
		edge_labels : List(Route.EdgeLabel),
		node_gap : F64,
		layer_gap : F64,
		route_style : [Straight, Curved],
	} -> {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		layers : List(U64),
		backward_edges : List(U64),
	}
	finish_layout = |prepared| {
		virtual_count = prepared.extended_ranks.len() - prepared.nodes.len()
		# Coordinate assignment always works in the canonical downward
		# orientation. Horizontal output rotates that geometry, so its canonical
		# cross-axis width is the displayed height and its canonical layer-axis
		# height is the displayed width.
		canonical_nodes = match prepared.direction {
			Down | Up => prepared.nodes
			Left | Right => prepared.nodes.map(|node| { width: node.height, height: node.width })
		}
		base_widths = canonical_nodes.map(|node| node.width).concat(List.repeat(0, virtual_count))
		base_heights = canonical_nodes.map(|node| node.height).concat(List.repeat(0, virtual_count))
		label_sizes = prepared.edge_labels.fold(
			{ widths: base_widths, heights: base_heights },
			|state, label| match label.placement {
				Near(_) => state
				Center => {
					chain = prepared.chains.get(label.edge) ?? []
					middle = chain.get(chain.len() // 2) ?? 0
					canonical_label = match prepared.direction {
						Down | Up => { width: label.width, height: label.height }
						Left | Right => { width: label.height, height: label.width }
					}
					width = (state.widths.get(middle) ?? 0).max(canonical_label.width)
					height = (state.heights.get(middle) ?? 0).max(canonical_label.height)
					{ widths: state.widths.set(middle, width) ?? [], heights: state.heights.set(middle, height) ?? [] }
				}
			},
		)
		widths = label_sizes.widths
		heights = label_sizes.heights
		all_positions = LayeredInternals.assign_coordinates(prepared.ordered_layers, prepared.unit_edges, prepared.nodes.len(), widths, heights, prepared.node_gap, prepared.layer_gap)
		positions = all_positions.take_first(prepared.nodes.len())

		routes = prepared.chains.map_with_index(
			|chain, edge_index| {
				edge = prepared.edges.get(edge_index) ?? { from: 0, to: 0 }
				source_size = canonical_nodes.get(edge.from) ?? { width: 0, height: 0 }
				target_size = canonical_nodes.get(edge.to) ?? { width: 0, height: 0 }
				if chain.len() == 2 {
					# The original edge already has the source-to-target
					# direction, even when ranking reversed its chain.
					from = all_positions.get(edge.from) ?? crash "missing source position"
					to = all_positions.get(edge.to) ?? crash "missing target position"
					LayeredInternals.clipped_line(from, to, source_size, target_size)
				} else {
					points = chain.keep_oks(|index| all_positions.get(index))
					oriented_points = if prepared.reversed_flags.get(edge_index) ?? False {
						points.rev()
					} else {
						points
					}
					clipped = LayeredInternals.clip_route_ends(oriented_points, source_size, target_size)
					LayeredInternals.make_route(clipped, prepared.route_style)
				}
			},
		)

		max_right = positions.fold_with_index(
			0,
			|acc, point, index| {
				width = (canonical_nodes.get(index) ?? { width: 0, height: 0 }).width
				right = point.x + width / 2
				if right > acc {
					right
				} else {
					acc
				}
			},
		)
		max_bottom = positions.fold_with_index(
			0,
			|acc, point, index| {
				height = (canonical_nodes.get(index) ?? { width: 0, height: 0 }).height
				bottom = point.y + height / 2
				if bottom > acc {
					bottom
				} else {
					acc
				}
			},
		)

		# Node boxes are anchored at the origin, but route points — virtual
		# waypoints have zero size, and curve control points extend past their
		# anchors — may lie outside every node box. Extend the bounds to cover
		# them, and translate everything back to the origin if any escaped
		# above or to the left.
		extent = routes.fold(
			{ min_x: 0, min_y: 0, max_x: max_right, max_y: max_bottom },
			|acc, route|
				LayeredInternals.fold_route(
					route,
					acc,
					|inner, point| {
						min_x: if point.x < inner.min_x {
							point.x
						} else {
							inner.min_x
						},
						min_y: if point.y < inner.min_y {
							point.y
						} else {
							inner.min_y
						},
						max_x: if point.x > inner.max_x {
							point.x
						} else {
							inner.max_x
						},
						max_y: if point.y > inner.max_y {
							point.y
						} else {
							inner.max_y
						},
					},
				),
		)

		shift_x = 0 - extent.min_x
		shift_y = 0 - extent.min_y
		final_positions = if shift_x == 0 and shift_y == 0 {
			positions
		} else {
			positions.map(|point| Geom.point(point.x + shift_x, point.y + shift_y))
		}
		final_routes = if shift_x == 0 and shift_y == 0 {
			routes
		} else {
			routes.map(|route| LayeredInternals.translate_route(route, shift_x, shift_y))
		}

		canonical = {
			layout: {
				positions: final_positions,
				bounds: { ..Geom.empty_bounds, width: extent.max_x - extent.min_x, height: extent.max_y - extent.min_y },
				routes: final_routes,
			},
			layers: prepared.real_ranks,
			backward_edges: prepared.reversed,
		}

		transformed_positions = canonical.layout.positions.map(|p| LayeredInternals.transform_point(p, prepared.direction))
		transformed_routes = canonical.layout.routes.map(|r| LayeredInternals.transform_route(r, prepared.direction))
		label_points = prepared.edge_labels.map(
			|label| {
				chain = prepared.chains.get(label.edge) ?? []
				middle = chain.get(chain.len() // 2) ?? 0
				point = all_positions.get(middle) ?? Geom.point(0, 0)
				LayeredInternals.transform_point(Geom.point(point.x + shift_x, point.y + shift_y), prepared.direction)
			},
		)
		node_extent = transformed_positions.fold_with_index(
			{ min_x: 0, min_y: 0, max_x: 0, max_y: 0 },
			|acc, p, i| {
				node = prepared.nodes.get(i) ?? { width: 0, height: 0 }
				size = node
				{
					min_x: acc.min_x.min(p.x - size.width / 2),
					min_y: acc.min_y.min(p.y - size.height / 2),
					max_x: acc.max_x.max(p.x + size.width / 2),
					max_y: acc.max_y.max(p.y + size.height / 2),
				}
			},
		)
		extent2 = transformed_routes.fold(
			node_extent,
			|acc, route| LayeredInternals.fold_route(
				route,
				acc,
				|inner, p| {
					min_x: inner.min_x.min(p.x),
					min_y: inner.min_y.min(p.y),
					max_x: inner.max_x.max(p.x),
					max_y: inner.max_y.max(p.y),
				},
			),
		)
		label_extent = prepared.edge_labels.fold_with_index(
			extent2,
			|acc, label, i| {
				p = label_points.get(i) ?? Geom.point(0, 0)
				{ min_x: acc.min_x.min(p.x - label.width / 2), min_y: acc.min_y.min(p.y - label.height / 2), max_x: acc.max_x.max(p.x + label.width / 2), max_y: acc.max_y.max(p.y + label.height / 2) }
			},
		)
		dx = 0 - label_extent.min_x
		dy = 0 - label_extent.min_y
		{
			..canonical,
			layout: {
				positions: transformed_positions.map(|p| Geom.point(p.x + dx, p.y + dy)),
				routes: transformed_routes.map(|r| LayeredInternals.translate_route(r, dx, dy)),
				bounds: { ..Geom.empty_bounds, width: label_extent.max_x - label_extent.min_x, height: label_extent.max_y - label_extent.min_y },
			},
		}
	}

	## The finished drawing's edges: the points each edge passes on the layers
	## between its ends (moved with any hinted or pinned nodes), then either
	## straight routes through those points or orthogonal routes the router
	## guides through them.
	deliver = |spec, finished, positions| {
		layer_points = LayeredInternals.move_waypoints(finished.routes, finished.positions, positions, spec.edges, spec.direction)
		match spec.routing {
			Straight => LayeredInternals.straight_delivery(spec, positions, layer_points)
			Orthogonal(settings) => {
				guides = layer_points.map_with_index(|points, edge| { edge, points })
				base = { ..Route.default_input, graph: { nodes: spec.nodes, edges: spec.edges }, positions, attachments: spec.attachments, boundaries: spec.boundaries, edge_labels: spec.edge_labels }
				match Route.layout({ ..base, guides }, settings) {
					Ok(value) => { layout: value.layout, label_anchors: value.label_anchors, attachments: value.attachments, layer_points }
					Err(_) =>
						match Route.layout(base, settings) {
							Ok(value) => { layout: value.layout, label_anchors: value.label_anchors, attachments: value.attachments, layer_points }
							Err(_) => {
								pinned = { ..finished, positions }
								{ layout: pinned, label_anchors: LayeredInternals.label_anchors(spec.edge_labels, pinned.routes), attachments: [], layer_points }
							}
						}
				}
			}
		}
	}

	## Straight routes: each edge runs from its source's boundary through its
	## layer points to its target's boundary. A centered label sits on the
	## layer point reserved for it; any other label sits on its route.
	straight_delivery = |spec, positions, layer_points| {
		zero = { width: 0, height: 0 }
		routes = spec.edges.map_with_index(
			|edge, i| {
				from = positions.get(edge.from) ?? Geom.point(0, 0)
				to = positions.get(edge.to) ?? from
				source_size = spec.nodes.get(edge.from) ?? zero
				target_size = spec.nodes.get(edge.to) ?? zero
				middle = layer_points.get(i) ?? []
				if middle.is_empty() {
					LayeredInternals.clipped_line(from, to, source_size, target_size)
				} else {
					points = [from].concat(middle).append(to)
					LayeredInternals.make_route(LayeredInternals.clip_route_ends(points, source_size, target_size), Straight)
				}
			},
		)
		anchors = spec.edge_labels.map(
			|label| {
				route = routes.get(label.edge) ?? Polyline([])
				count = (spec.chains.get(label.edge) ?? []).len()
				middle = count // 2
				match label.placement {
					Center if count >= 3 => {
						k = if spec.reversed_flags.get(label.edge) ?? False {
							count - 2 - middle
						} else {
							middle - 1
						}
						(layer_points.get(label.edge) ?? []).get(k) ?? CompoundRouting.route_anchor(route, Center)
					}
					placement => CompoundRouting.route_anchor(route, placement)
				}
			},
		)
		grow = |box, min_x, min_y, max_x, max_y| match box {
			None => Some({ min_x, min_y, max_x, max_y })
			Some(b) => Some({ min_x: b.min_x.min(min_x), min_y: b.min_y.min(min_y), max_x: b.max_x.max(max_x), max_y: b.max_y.max(max_y) })
		}
		with_nodes = positions.fold_with_index(
			None,
			|box, p, i| {
				n = spec.nodes.get(i) ?? zero
				grow(box, p.x - n.width / 2, p.y - n.height / 2, p.x + n.width / 2, p.y + n.height / 2)
			},
		)
		with_routes = routes.fold(with_nodes, |box, route| LayeredInternals.fold_route(route, box, |inner, p| grow(inner, p.x, p.y, p.x, p.y)))
		with_labels = spec.edge_labels.fold_with_index(
			with_routes,
			|box, label, i| {
				p = anchors.get(i) ?? Geom.point(0, 0)
				grow(box, p.x - label.width / 2, p.y - label.height / 2, p.x + label.width / 2, p.y + label.height / 2)
			},
		)
		bounds = match with_labels {
			None => Geom.empty_bounds
			Some(b) => { x: b.min_x, y: b.min_y, width: Geom.saturate(b.max_x - b.min_x), height: Geom.saturate(b.max_y - b.min_y) }
		}
		{ layout: { positions, routes, bounds }, label_anchors: anchors, attachments: [], layer_points }
	}

	label_anchors = |labels, routes| labels.map(
		|label| {
			route = routes.get(label.edge) ?? Polyline([])
			points = LayeredInternals.route_extent_points(route)
			if points.is_empty() {
				Geom.point(0, 0)
			} else {
				first = points.get(0) ?? Geom.point(0, 0)
				last = points.get(points.len() - 1) ?? first
				Geom.point((first.x + last.x) / 2, (first.y + last.y) / 2)
			}
		},
	)

	# Keep invalid references out of the table. A valid reference whose
	# payload is invalid still counts as the first occurrence.
	duplicates : U64, List(U64) -> List(Bool)
	duplicates = |count, indices| {
		if indices.is_empty() {
			return []
		}
		var $seen = List.repeat(False, count)
		var $duplicates = List.with_capacity(indices.len())
		for index in indices {
			$duplicates = $duplicates.append($seen.get(index) ?? False)
			if index < count {
				$seen = $seen.set(index, True) ?? []
			}
		}
		$duplicates
	}

	validation_problems = |spec, config| {
		node_problems = spec.graph.nodes.fold_with_index(
			[],
			|problems, node, index| {
				width_problems = if !F64.is_finite(node.width) or node.width < 0 {
					problems.append(InvalidNodeWidth(index))
				} else {
					problems
				}

				if !F64.is_finite(node.height) or node.height < 0 {
					width_problems.append(InvalidNodeHeight(index))
				} else {
					width_problems
				}
			},
		)

		edge_problems = spec.graph.edges.fold_with_index(
			node_problems,
			|problems, edge, index| {
				from_problems = if edge.from >= spec.graph.nodes.len() {
					problems.append(MissingEdgeStart(index, edge.from))
				} else {
					problems
				}

				if edge.to >= spec.graph.nodes.len() {
					from_problems.append(MissingEdgeEnd(index, edge.to))
				} else {
					from_problems
				}
			},
		)

		gap_problems = if !F64.is_finite(config.node_gap) or config.node_gap < 0 {
			edge_problems.append(InvalidNodeGap)
		} else {
			edge_problems
		}

		if !F64.is_finite(config.layer_gap) or config.layer_gap < 0 {
			gap_problems.append(InvalidLayerGap)
		} else {
			edge_count = spec.graph.edges.len()
			duplicate_ends = LayeredInternals.duplicates(
				2 * edge_count,
				spec.attachments.map(
					|rule| if rule.edge >= edge_count {
						2 * edge_count
					} else if rule.endpoint == From {
						rule.edge
					} else {
						edge_count + rule.edge
					},
				),
			)
			metadata = spec.attachments.fold_with_index(
				gap_problems,
				|acc, rule, i| if rule.edge >= spec.graph.edges.len() {
					acc.append(InvalidAttachmentEdge(i))
				} else {
					valid = match rule.attachment {
						Fixed(payload) => F64.is_finite(payload.offset) and payload.offset >= 0 and payload.offset <= 1
						_ => True
					}
					duplicate = duplicate_ends.get(i) ?? False
					if !valid {
						acc.append(InvalidAttachmentOffset(i))
					} else if duplicate {
						acc.append(DuplicateAttachment(i))
					} else {
						acc
					}
				},
			)
			labels = spec.edge_labels.fold_with_index(
				metadata,
				|acc, label, i| if label.edge >= spec.graph.edges.len() {
					acc.append(InvalidEdgeLabelEdge(i))
				} else if !F64.is_finite(label.width) or label.width < 0 {
					acc.append(InvalidEdgeLabelWidth(i))
				} else if !F64.is_finite(label.height) or label.height < 0 {
					acc.append(InvalidEdgeLabelHeight(i))
				} else {
					acc
				},
			)
			duplicate_nodes = LayeredInternals.duplicates(spec.graph.nodes.len(), spec.boundaries.map(|rule| rule.node))
			boundaries = spec.boundaries.fold_with_index(
				labels,
				|acc, rule, i| if rule.node >= spec.graph.nodes.len() {
					acc.append(InvalidBoundaryNode(i))
				} else if duplicate_nodes.get(i) ?? False {
					acc.append(DuplicateBoundary(i))
				} else {
					acc
				},
			)
			duplicate_pins = LayeredInternals.duplicates(spec.graph.nodes.len(), config.pins.map(|pin| pin.node))
			pin_problems = config.pins.fold_with_index(
				boundaries,
				|acc, pin, i| if pin.node >= spec.graph.nodes.len() {
					acc.append(MissingPinNode(i, pin.node))
				} else if !F64.is_finite(pin.x) or !F64.is_finite(pin.y) {
					acc.append(InvalidPin(i))
				} else if duplicate_pins.get(i) ?? False {
					acc.append(DuplicatePin(i))
				} else {
					acc
				},
			)
			layer_rules = spec.layer_constraints.fold_with_index(
				pin_problems,
				|acc, rule, i| match rule {
					SameLayer(pair) => if pair.first >= spec.graph.nodes.len() {
						acc.append(MissingLayerConstraintNode(i, pair.first))
					} else if pair.second >= spec.graph.nodes.len() {
						acc.append(MissingLayerConstraintNode(i, pair.second))
					} else {
						acc
					}
					BeforeLayer(item) => if item.minimum_span < 1 {
						acc.append(InvalidLayerConstraintSpan(i))
					} else if item.first >= spec.graph.nodes.len() {
						acc.append(MissingLayerConstraintNode(i, item.first))
					} else if item.second >= spec.graph.nodes.len() {
						acc.append(MissingLayerConstraintNode(i, item.second))
					} else {
						acc
					}
					FirstLayer(node) => if node >= spec.graph.nodes.len() {
						acc.append(MissingLayerConstraintNode(i, node))
					} else {
						acc
					}
					LastLayer(node) => if node >= spec.graph.nodes.len() {
						acc.append(MissingLayerConstraintNode(i, node))
					} else {
						acc
					}
				},
			)
			order_rules = spec.order_constraints.fold_with_index(
				layer_rules,
				|acc, rule, i| if rule.before >= spec.graph.nodes.len() {
					acc.append(MissingOrderConstraintNode(i, rule.before))
				} else if rule.after >= spec.graph.nodes.len() {
					acc.append(MissingOrderConstraintNode(i, rule.after))
				} else {
					acc
				},
			)
			duplicate_edges = LayeredInternals.duplicates(edge_count, spec.non_ranking_edges)
			non_ranking_flags = if spec.non_ranking_edges.is_empty() {
				[]
			} else {
				LayeredInternals.membership_flags(edge_count, spec.non_ranking_edges)
			}
			non_ranking = spec.non_ranking_edges.fold_with_index(
				order_rules,
				|acc, edge, i| if edge >= spec.graph.edges.len() {
					acc.append(MissingNonRankingEdge(i, edge))
				} else if duplicate_edges.get(i) ?? False {
					acc.append(DuplicateNonRankingEdge(i))
				} else {
					acc
				},
			)
			spec.edge_weights.fold_with_index(
				non_ranking,
				|acc, item, index| if item.edge >= spec.graph.edges.len() {
					acc.append(MissingEdgeWeightEdge(item.edge))
				} else if !F64.is_finite(item.weight) or item.weight < 0 {
					acc.append(InvalidEdgeWeight(item.edge))
				} else if non_ranking_flags.get(item.edge) ?? False {
					acc.append(NonRankingEdgeWeight(index, item.edge))
				} else {
					acc
				},
			).concat(
				spec.min_spans.fold_with_index(
					[],
					|acc, item, index| if item.edge >= spec.graph.edges.len() {
						acc.append(MissingMinimumSpanEdge(item.edge))
					} else if item.span < 1 {
						acc.append(InvalidMinimumSpan(item.edge))
					} else if non_ranking_flags.get(item.edge) ?? False {
						acc.append(NonRankingMinimumSpan(index, item.edge))
					} else {
						acc
					},
				),
			)
		}
	}
}

## A validated and precomputed bounded-effort layered layout.
##
## `Sweep.build` is the only fallible boundary. The opaque value contains a
## canonical acyclic reading plus ranks, virtual chains, and layer order, so
## `Sweep.run` performs geometry only and is total.
Prepared := {
	nodes : List({ width : F64, height : F64 }),
	edges : List({ from : U64, to : U64 }),
	reversed : List(U64),
	reversed_flags : List(Bool),
	real_ranks : List(U64),
	extended_ranks : List(U64),
	chains : List(List(U64)),
	unit_edges : List({ from : U64, to : U64 }),
	ordered_layers : List(List(U64)),
	direction : [Down, Up, Left, Right],
	max_sweeps : U64,
	ordering : [Median, Average],
	node_gap : F64,
	layer_gap : F64,
	routing : [Straight, Orthogonal(Route.Settings)],
	attachments : List(Route.AttachmentRule),
	boundaries : List(Route.BoundaryRule),
	edge_labels : List(Route.EdgeLabel),
	pins : List({ node : U64, x : F64, y : F64 }),
	precedences : List({ before : U64, after : U64 }),
}.{
	Config : { node_gap : F64, layer_gap : F64, routing : [Straight, Orthogonal(Route.Settings)], direction : [Down, Up, Left, Right], max_sweeps : U64, ordering : [Median, Average], pins : List({ node : U64, x : F64, y : F64 }) }
	Spec : {
		graph : {
			nodes : List({ width : F64, height : F64 }),
			edges : List({ from : U64, to : U64 }),
		},
		edge_weights : List({ edge : U64, weight : F64 }),
		min_spans : List({ edge : U64, span : U64 }),
		attachments : List(Route.AttachmentRule),
		boundaries : List(Route.BoundaryRule),
		edge_labels : List(Route.EdgeLabel),
		layer_constraints : List(Layered.LayerConstraint),
		order_constraints : List({ before : U64, after : U64 }),
		non_ranking_edges : List(U64),
	}
	Problem := [
		InvalidNodeWidth(U64),
		InvalidNodeHeight(U64),
		MissingEdgeStart(U64, U64),
		MissingEdgeEnd(U64, U64),
		InvalidNodeGap,
		InvalidLayerGap,
		MissingEdgeWeightEdge(U64),
		InvalidEdgeWeight(U64),
		NonRankingEdgeWeight(U64, U64),
		MissingMinimumSpanEdge(U64),
		InvalidMinimumSpan(U64),
		NonRankingMinimumSpan(U64, U64),
		InvalidAttachmentEdge(U64),
		InvalidAttachmentOffset(U64),
		DuplicateAttachment(U64),
		InvalidBoundaryNode(U64),
		DuplicateBoundary(U64),
		MissingPinNode(U64, U64),
		InvalidPin(U64),
		DuplicatePin(U64),
		ConflictingPins,
		InvalidEdgeLabelEdge(U64),
		InvalidEdgeLabelWidth(U64),
		InvalidEdgeLabelHeight(U64),
		MissingLayerConstraintNode(U64, U64),
		InvalidLayerConstraintSpan(U64),
		ConflictingLayerConstraints,
		MissingOrderConstraintNode(U64, U64),
		OrderConstraintAcrossLayers(U64),
		ConflictingOrderConstraints,
		MissingNonRankingEdge(U64, U64),
		DuplicateNonRankingEdge(U64),
		InvalidRouting(Route.Problem),
	].{
		is_eq : _

		## Turn one typed problem into a short explanation for a person reading a
		## log or error message. List positions and referenced values start at zero.
		to_str : Problem -> Str
		to_str = |problem| match problem {
			InvalidNodeWidth(node) => "Node ${node.to_str()} has a width that is negative or not a finite number."
			InvalidNodeHeight(node) => "Node ${node.to_str()} has a height that is negative or not a finite number."
			MissingEdgeStart(edge, node) => "Edge ${edge.to_str()} refers to source node ${node.to_str()}, which does not exist."
			MissingEdgeEnd(edge, node) => "Edge ${edge.to_str()} refers to target node ${node.to_str()}, which does not exist."
			InvalidNodeGap => "The node gap must be a finite number that is zero or greater."
			InvalidLayerGap => "The layer gap must be a finite number that is zero or greater."
			MissingEdgeWeightEdge(edge) => "An edge-weight setting refers to edge ${edge.to_str()}, which does not exist."
			InvalidEdgeWeight(edge) => "The weight for edge ${edge.to_str()} must be a finite number that is zero or greater."
			NonRankingEdgeWeight(item, edge) => "Edge-weight setting ${item.to_str()} refers to non-ranking edge ${edge.to_str()}, so it cannot affect layer assignment."
			MissingMinimumSpanEdge(edge) => "A minimum-span setting refers to edge ${edge.to_str()}, which does not exist."
			InvalidMinimumSpan(edge) => "The minimum span for edge ${edge.to_str()} must be at least one layer."
			NonRankingMinimumSpan(item, edge) => "Minimum-span setting ${item.to_str()} refers to non-ranking edge ${edge.to_str()}, so it cannot affect layer assignment."
			InvalidAttachmentEdge(item) => "Attachment rule ${item.to_str()} refers to an edge that does not exist."
			InvalidAttachmentOffset(item) => "Attachment rule ${item.to_str()} has an offset outside the range from 0 to 1."
			DuplicateAttachment(item) => "Attachment rule ${item.to_str()} repeats a rule for the same end of an edge."
			InvalidBoundaryNode(item) => "Boundary rule ${item.to_str()} refers to a node that does not exist."
			DuplicateBoundary(item) => "Boundary rule ${item.to_str()} repeats a rule for the same node."
			MissingPinNode(item, node) => "Pin ${item.to_str()} refers to node ${node.to_str()}, which does not exist."
			InvalidPin(item) => "Pin ${item.to_str()} has a coordinate that is not finite."
			DuplicatePin(item) => "Pin ${item.to_str()} repeats a pin for the same node."
			ConflictingPins => "The exact pins cannot coexist with aligned layers and the configured node and layer gaps."
			InvalidEdgeLabelEdge(item) => "Edge label ${item.to_str()} refers to an edge that does not exist."
			InvalidEdgeLabelWidth(item) => "Edge label ${item.to_str()} has a width that is negative or not finite."
			InvalidEdgeLabelHeight(item) => "Edge label ${item.to_str()} has a height that is negative or not finite."
			MissingLayerConstraintNode(item, node) => "Layer constraint ${item.to_str()} refers to node ${node.to_str()}, which does not exist."
			InvalidLayerConstraintSpan(item) => "Layer constraint ${item.to_str()} has a minimum span smaller than one."
			ConflictingLayerConstraints => "The layer constraints conflict with each other or with the graph's directed flow."
			MissingOrderConstraintNode(item, node) => "Order constraint ${item.to_str()} refers to node ${node.to_str()}, which does not exist."
			OrderConstraintAcrossLayers(item) => "Order constraint ${item.to_str()} names nodes that do not share a layer."
			ConflictingOrderConstraints => "The order constraints conflict with each other or with endpoint attachment order."
			MissingNonRankingEdge(item, edge) => "Non-ranking edge entry ${item.to_str()} refers to edge ${edge.to_str()}, which does not exist."
			DuplicateNonRankingEdge(item) => "Non-ranking edge entry ${item.to_str()} repeats an earlier edge."
			InvalidRouting(route_problem) => "Routing settings are invalid: ${route_problem.to_str()}"
		}
	}

	defaults : Config
	defaults = { node_gap: 24, layer_gap: 70, routing: Orthogonal(Route.default_settings), direction: Down, max_sweeps: 4, ordering: Median, pins: [] }

	default_spec : Spec
	default_spec = { graph: { nodes: [], edges: [] }, edge_weights: [], min_spans: [], attachments: [], boundaries: [], edge_labels: [], layer_constraints: [], order_constraints: [], non_ranking_edges: [] }

	build : Spec, Config -> [Ok(Prepared), Err(List(Problem))]
	build = |spec, config| {
		routing_problems = match config.routing {
			Straight => []
			Orthogonal(settings) =>
				match Route.layout(Route.default_input, settings) {
					Ok(_) => []
					Err(items) => items.map(|item| InvalidRouting(item))
				}
		}
		problems = LayeredInternals.validation_problems(spec, { node_gap: config.node_gap, layer_gap: config.layer_gap, route_style: Straight, direction: config.direction, max_sweeps: config.max_sweeps, pins: config.pins }).concat(routing_problems)
		if !problems.is_empty() {
			Err(problems)
		} else {
			non_ranking_flags = LayeredInternals.membership_flags(spec.graph.edges.len(), spec.non_ranking_edges)
			active_indices = LayeredInternals.indices_up_to(spec.graph.edges.len()).keep_if(|i| !(non_ranking_flags.get(i) ?? False))
			active_edges = active_indices.map(|i| spec.graph.edges.get(i) ?? { from: 0, to: 0 })
			active_oriented = LayeredInternals.orient_edges(spec.graph.nodes.len(), active_edges)
			active_reversed = active_indices.fold_with_index(
				[],
				|acc, edge, i| if active_oriented.reversed_flags.get(i) ?? False {
					acc.append(edge)
				} else {
					acc
				},
			)
			active_flags = LayeredInternals.membership_flags(spec.graph.edges.len(), active_reversed)
			oriented_edges = spec.graph.edges.map_with_index(
				|edge, i| if active_flags.get(i) ?? False {
					{ from: edge.to, to: edge.from }
				} else {
					edge
				},
			)
			weights = spec.edge_weights.fold(List.repeat(1, spec.graph.edges.len()), |acc, item| acc.set(item.edge, item.weight) ?? [])
			base_spans = spec.min_spans.fold(List.repeat(1, spec.graph.edges.len()), |acc, item| acc.set(item.edge, item.span) ?? [])
			spans = spec.edge_labels.fold(
				base_spans,
				|acc, label| match label.placement {
					Center => acc.set(label.edge, (acc.get(label.edge) ?? 1).max(2)) ?? []
					Near(_) => acc
				},
			)
			active_weights = active_indices.map(|i| weights.get(i) ?? 1)
			active_spans = active_indices.map(|i| spans.get(i) ?? 1)
			base_ranks = LayeredInternals.rank_nodes_spec(spec.graph.nodes.len(), active_oriented.edges, active_weights, active_spans)
			real_ranks = match LayeredInternals.constrain_ranks(spec.graph.nodes.len(), active_oriented.edges, active_spans, base_ranks, spec.layer_constraints) {
				Some(values) => values
				None => return Err([ConflictingLayerConstraints])
			}
			extended = LayeredInternals.insert_virtual_chains(real_ranks, oriented_edges)
			ordered_layers = LayeredInternals.order_layers_by(LayeredInternals.group_by_rank(extended.ranks), extended.unit_edges, config.max_sweeps, config.ordering)
			precedences = LayeredInternals.canonical_precedences(LayeredInternals.attachment_precedences(spec.graph, spec.attachments).concat(LayeredInternals.explicit_precedences(spec.order_constraints)), config.direction)
			order_problems = spec.order_constraints.fold_with_index(
				[],
				|acc, rule, i| if (real_ranks.get(rule.before) ?? 0) != (real_ranks.get(rule.after) ?? 0) {
					acc.append(OrderConstraintAcrossLayers(i))
				} else {
					acc
				},
			)
			legal_layers = LayeredInternals.enforce_precedences(ordered_layers, precedences)
			if !order_problems.is_empty() {
				Err(order_problems)
			} else if !LayeredInternals.precedences_hold(legal_layers, precedences) {
				Err([ConflictingOrderConstraints])
			} else {
				candidate = {
					nodes: spec.graph.nodes,
					edges: spec.graph.edges,
					reversed: active_reversed,
					reversed_flags: active_flags,
					real_ranks,
					extended_ranks: extended.ranks,
					chains: extended.chains,
					unit_edges: extended.unit_edges,
					ordered_layers,
					precedences,
					direction: config.direction,
					max_sweeps: config.max_sweeps,
					ordering: config.ordering,
					node_gap: config.node_gap,
					layer_gap: config.layer_gap,
					routing: config.routing,
					attachments: spec.attachments,
					boundaries: spec.boundaries,
					edge_labels: spec.edge_labels,
					pins: config.pins,
				}
				real_layers = candidate.ordered_layers.map(|layer| layer.keep_if(|node| node < candidate.nodes.len())).keep_if(|layer| !layer.is_empty())
				if LayeredInternals.pin_geometry_conflict(real_layers, candidate.nodes, candidate.pins, candidate.direction, candidate.node_gap, candidate.layer_gap) {
					Err([ConflictingPins])
				} else {
					Ok(candidate)
				}
			}
		}
	}

	RunArgs : { hints : List({ node : U64, x : F64, y : F64 }), stability : [Reflow, PreserveOrder] }

	## Reflow for best layout quality without previous-position hints.
	default_run : RunArgs
	default_run = { hints: [], stability: Reflow }

	run : Prepared,
	RunArgs -> {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		layers : List(U64),
		backward_edges : List(U64),
		label_anchors : List({ x : F64, y : F64 }),
		attachments : List(Route.EdgeAttachments),
		layer_points : List(List({ x : F64, y : F64 })),
	}
	run = |sweep, args| {
		canonical = LayeredInternals.canonical_hints(args.hints, sweep.nodes.len(), sweep.direction)
		seeded = match canonical {
			None => LayeredInternals.group_by_rank(sweep.extended_ranks)
			Some(hints) => LayeredInternals.hinted_layers(LayeredInternals.group_by_rank(sweep.extended_ranks), sweep.chains, hints.points, sweep.reversed_flags)
		}
		stable = match (args.stability, canonical) {
			(PreserveOrder, Some(hints)) => seeded.map(
				|layer| {
					hinted = layer.keep_if(|node| (hints.by_node.get(node) ?? None) != None)
					if hinted.len() < 2 {
						[]
					} else {
						LayeredInternals.indices_up_to(hinted.len() - 1).map(|i| { before: hinted.get(i) ?? 0, after: hinted.get(i + 1) ?? 0 })
					}
				},
			).join()
			_ => []
		}
		precedences = LayeredInternals.compatible_precedences(sweep.extended_ranks.len(), sweep.precedences, stable)
		# Without hints or ordering rules, the ordering is exactly the one
		# preparation already computed from the same rank grouping.
		ordered = match canonical {
			None if precedences.is_empty() => sweep.ordered_layers
			_ => LayeredInternals.enforce_precedences(LayeredInternals.order_layers_by(LayeredInternals.enforce_precedences(seeded, precedences), sweep.unit_edges, sweep.max_sweeps, sweep.ordering), precedences)
		}
		finished = LayeredInternals.finish_layout({
			nodes: sweep.nodes,
			edges: sweep.edges,
			reversed: sweep.reversed,
			reversed_flags: sweep.reversed_flags,
			real_ranks: sweep.real_ranks,
			extended_ranks: sweep.extended_ranks,
			chains: sweep.chains,
			unit_edges: sweep.unit_edges,
			ordered_layers: ordered,
			direction: sweep.direction,
			edge_labels: sweep.edge_labels,
			node_gap: sweep.node_gap,
			layer_gap: sweep.layer_gap,
			route_style: Straight,
		})
		by_node = match canonical {
			Some(hints) => hints.by_node
			None => []
		}
		hinted_positions = LayeredInternals.apply_hints(finished.layout.positions, ordered, sweep.nodes, by_node, sweep.direction, sweep.node_gap, sweep.layer_gap)
		positions = LayeredInternals.apply_pins(hinted_positions, sweep.real_ranks, sweep.pins, sweep.direction)
		delivered = LayeredInternals.deliver(
			{ nodes: sweep.nodes, edges: sweep.edges, chains: sweep.chains, reversed_flags: sweep.reversed_flags, attachments: sweep.attachments, boundaries: sweep.boundaries, edge_labels: sweep.edge_labels, direction: sweep.direction, routing: sweep.routing },
			finished.layout,
			positions,
		)
		{ layout: delivered.layout, layers: finished.layers, backward_edges: finished.backward_edges, label_anchors: delivered.label_anchors, attachments: delivered.attachments, layer_points: delivered.layer_points }
	}

	layout : Spec,
	Config,
	RunArgs -> [
		Ok(
			{
				layout : {
					positions : List({ x : F64, y : F64 }),
					bounds : { x : F64, y : F64, width : F64, height : F64 },
					routes : List(Geom.Route),
				},
				layers : List(U64),
				backward_edges : List(U64),
				label_anchors : List({ x : F64, y : F64 }),
				attachments : List(Route.EdgeAttachments),
				layer_points : List(List({ x : F64, y : F64 })),
			},
		),
		Err(List(Problem)),
	]
	layout = |spec, config, args|
		match Prepared.build(spec, config) {
			Ok(sweep) => Ok(sweep.run(args))
			Err(problems) => Err(problems)
		}
}

## A validated and precomputed exact-ordering layered layout.
##
## Same canonical acyclic reading, ranks, and virtual chains as `Prepared`,
## but the layer ordering comes from the bounded branch-and-bound crossing
## search, and the witness records whether that search proved its ordering
## optimal. `ExactPrepared.run` performs geometry only and is total.
ExactPrepared := {
	nodes : List({ width : F64, height : F64 }),
	edges : List({ from : U64, to : U64 }),
	reversed : List(U64),
	reversed_flags : List(Bool),
	real_ranks : List(U64),
	extended_ranks : List(U64),
	chains : List(List(U64)),
	unit_edges : List({ from : U64, to : U64 }),
	ordered_layers : List(List(U64)),
	direction : [Down, Up, Left, Right],
	proven_optimal : Bool,
	node_gap : F64,
	layer_gap : F64,
	routing : [Straight, Orthogonal(Route.Settings)],
	attachments : List(Route.AttachmentRule),
	boundaries : List(Route.BoundaryRule),
	edge_labels : List(Route.EdgeLabel),
	precedences : List({ before : U64, after : U64 }),
	pins : List({ node : U64, x : F64, y : F64 }),
}.{
	Config : { node_gap : F64, layer_gap : F64, routing : [Straight, Orthogonal(Route.Settings)], effort_cap : U64, direction : [Down, Up, Left, Right], pins : List({ node : U64, x : F64, y : F64 }) }
	Spec : {
		graph : {
			nodes : List({ width : F64, height : F64 }),
			edges : List({ from : U64, to : U64 }),
		},
		edge_weights : List({ edge : U64, weight : F64 }),
		min_spans : List({ edge : U64, span : U64 }),
		attachments : List(Route.AttachmentRule),
		boundaries : List(Route.BoundaryRule),
		edge_labels : List(Route.EdgeLabel),
		layer_constraints : List(Layered.LayerConstraint),
		order_constraints : List({ before : U64, after : U64 }),
		non_ranking_edges : List(U64),
	}
	Problem : Prepared.Problem

	## Turn one typed problem into a short explanation for a person reading a
	## log or error message. List positions and referenced values start at zero.
	problem_to_str : Problem -> Str
	problem_to_str = |problem| match problem {
		InvalidNodeWidth(node) => "Node ${node.to_str()} has a width that is negative or not a finite number."
		InvalidNodeHeight(node) => "Node ${node.to_str()} has a height that is negative or not a finite number."
		MissingEdgeStart(edge, node) => "Edge ${edge.to_str()} refers to source node ${node.to_str()}, which does not exist."
		MissingEdgeEnd(edge, node) => "Edge ${edge.to_str()} refers to target node ${node.to_str()}, which does not exist."
		InvalidNodeGap => "The node gap must be a finite number that is zero or greater."
		InvalidLayerGap => "The layer gap must be a finite number that is zero or greater."
		MissingEdgeWeightEdge(edge) => "An edge-weight setting refers to edge ${edge.to_str()}, which does not exist."
		InvalidEdgeWeight(edge) => "The weight for edge ${edge.to_str()} must be a finite number that is zero or greater."
		NonRankingEdgeWeight(item, edge) => "Edge-weight setting ${item.to_str()} refers to non-ranking edge ${edge.to_str()}, so it cannot affect layer assignment."
		MissingMinimumSpanEdge(edge) => "A minimum-span setting refers to edge ${edge.to_str()}, which does not exist."
		InvalidMinimumSpan(edge) => "The minimum span for edge ${edge.to_str()} must be at least one layer."
		NonRankingMinimumSpan(item, edge) => "Minimum-span setting ${item.to_str()} refers to non-ranking edge ${edge.to_str()}, so it cannot affect layer assignment."
		InvalidAttachmentEdge(item) => "Attachment rule ${item.to_str()} refers to an edge that does not exist."
		InvalidAttachmentOffset(item) => "Attachment rule ${item.to_str()} has an offset outside the range from 0 to 1."
		DuplicateAttachment(item) => "Attachment rule ${item.to_str()} repeats a rule for the same end of an edge."
		InvalidBoundaryNode(item) => "Boundary rule ${item.to_str()} refers to a node that does not exist."
		DuplicateBoundary(item) => "Boundary rule ${item.to_str()} repeats a rule for the same node."
		MissingPinNode(item, node) => "Pin ${item.to_str()} refers to node ${node.to_str()}, which does not exist."
		InvalidPin(item) => "Pin ${item.to_str()} has a coordinate that is not finite."
		DuplicatePin(item) => "Pin ${item.to_str()} repeats a pin for the same node."
		ConflictingPins => "The exact pins cannot coexist with aligned layers and the configured node and layer gaps."
		InvalidEdgeLabelEdge(item) => "Edge label ${item.to_str()} refers to an edge that does not exist."
		InvalidEdgeLabelWidth(item) => "Edge label ${item.to_str()} has a width that is negative or not finite."
		InvalidEdgeLabelHeight(item) => "Edge label ${item.to_str()} has a height that is negative or not finite."
		MissingLayerConstraintNode(item, node) => "Layer constraint ${item.to_str()} refers to node ${node.to_str()}, which does not exist."
		InvalidLayerConstraintSpan(item) => "Layer constraint ${item.to_str()} has a minimum span smaller than one."
		ConflictingLayerConstraints => "The layer constraints conflict with each other or with the graph's directed flow."
		MissingOrderConstraintNode(item, node) => "Order constraint ${item.to_str()} refers to node ${node.to_str()}, which does not exist."
		OrderConstraintAcrossLayers(item) => "Order constraint ${item.to_str()} names nodes that do not share a layer."
		ConflictingOrderConstraints => "The order constraints conflict with each other or with endpoint attachment order."
		MissingNonRankingEdge(item, edge) => "Non-ranking edge entry ${item.to_str()} refers to edge ${edge.to_str()}, which does not exist."
		DuplicateNonRankingEdge(item) => "Non-ranking edge entry ${item.to_str()} repeats an earlier edge."
		InvalidRouting(route_problem) => "Routing settings are invalid: ${route_problem.to_str()}"
	}

	defaults : Config
	defaults = { node_gap: 24, layer_gap: 70, routing: Orthogonal(Route.default_settings), effort_cap: 100_000, direction: Down, pins: [] }

	build : Spec, Config -> [Ok(ExactPrepared), Err(List(Problem))]
	build = |spec, config| {
		routing_problems = match config.routing {
			Straight => []
			Orthogonal(settings) =>
				match Route.layout(Route.default_input, settings) {
					Ok(_) => []
					Err(items) => items.map(|item| InvalidRouting(item))
				}
		}
		problems = LayeredInternals.validation_problems(spec, { node_gap: config.node_gap, layer_gap: config.layer_gap, route_style: Straight, direction: config.direction, max_sweeps: 4, pins: config.pins }).concat(routing_problems)
		if !problems.is_empty() {
			Err(problems)
		} else {
			non_ranking_flags = LayeredInternals.membership_flags(spec.graph.edges.len(), spec.non_ranking_edges)
			active_indices = LayeredInternals.indices_up_to(spec.graph.edges.len()).keep_if(|i| !(non_ranking_flags.get(i) ?? False))
			active_edges = active_indices.map(|i| spec.graph.edges.get(i) ?? { from: 0, to: 0 })
			active_oriented = LayeredInternals.orient_edges(spec.graph.nodes.len(), active_edges)
			active_reversed = active_indices.fold_with_index(
				[],
				|acc, edge, i| if active_oriented.reversed_flags.get(i) ?? False {
					acc.append(edge)
				} else {
					acc
				},
			)
			active_flags = LayeredInternals.membership_flags(spec.graph.edges.len(), active_reversed)
			oriented_edges = spec.graph.edges.map_with_index(
				|edge, i| if active_flags.get(i) ?? False {
					{ from: edge.to, to: edge.from }
				} else {
					edge
				},
			)
			weights = spec.edge_weights.fold(List.repeat(1, spec.graph.edges.len()), |acc, item| acc.set(item.edge, item.weight) ?? [])
			base_spans = spec.min_spans.fold(List.repeat(1, spec.graph.edges.len()), |acc, item| acc.set(item.edge, item.span) ?? [])
			spans = spec.edge_labels.fold(
				base_spans,
				|acc, label| match label.placement {
					Center => acc.set(label.edge, (acc.get(label.edge) ?? 1).max(2)) ?? []
					Near(_) => acc
				},
			)
			active_weights = active_indices.map(|i| weights.get(i) ?? 1)
			active_spans = active_indices.map(|i| spans.get(i) ?? 1)
			base_ranks = LayeredInternals.rank_nodes_spec(spec.graph.nodes.len(), active_oriented.edges, active_weights, active_spans)
			real_ranks = match LayeredInternals.constrain_ranks(spec.graph.nodes.len(), active_oriented.edges, active_spans, base_ranks, spec.layer_constraints) {
				Some(values) => values
				None => return Err([ConflictingLayerConstraints])
			}
			extended = LayeredInternals.insert_virtual_chains(real_ranks, oriented_edges)
			precedences = LayeredInternals.canonical_precedences(LayeredInternals.attachment_precedences(spec.graph, spec.attachments).concat(LayeredInternals.explicit_precedences(spec.order_constraints)), config.direction)
			order_problems = spec.order_constraints.fold_with_index(
				[],
				|acc, rule, i| if (real_ranks.get(rule.before) ?? 0) != (real_ranks.get(rule.after) ?? 0) {
					acc.append(OrderConstraintAcrossLayers(i))
				} else {
					acc
				},
			)
			legal_layers = LayeredInternals.enforce_precedences(LayeredInternals.group_by_rank(extended.ranks), precedences)
			if !order_problems.is_empty() {
				Err(order_problems)
			} else if !LayeredInternals.precedences_hold(legal_layers, precedences) {
				Err([ConflictingOrderConstraints])
			} else {
				constrained_layers = legal_layers
				searched = LayeredInternals.exact_order_layers(constrained_layers, extended.unit_edges, config.effort_cap)
				exact_legal = LayeredInternals.enforce_precedences(searched.layers, precedences)
				sweep_legal = LayeredInternals.enforce_precedences(LayeredInternals.order_layers(constrained_layers, extended.unit_edges, 4), precedences)
				exact_cost = LayeredInternals.total_crossings(extended.ranks.len(), exact_legal, extended.unit_edges)
				sweep_cost = LayeredInternals.total_crossings(extended.ranks.len(), sweep_legal, extended.unit_edges)
				chosen = if exact_cost <= sweep_cost {
					exact_legal
				} else {
					sweep_legal
				}

				candidate = {
					nodes: spec.graph.nodes,
					edges: spec.graph.edges,
					reversed: active_reversed,
					reversed_flags: active_flags,
					real_ranks,
					extended_ranks: extended.ranks,
					chains: extended.chains,
					unit_edges: extended.unit_edges,
					ordered_layers: chosen,
					precedences,
					direction: config.direction,
					# The current exhaustive search enumerates unconstrained permutations;
					# post-enforcement is deterministic but cannot certify constrained
					# optimality until the search enumerates linear extensions directly.
					proven_optimal: searched.proven_optimal and precedences.is_empty(),
					node_gap: config.node_gap,
					layer_gap: config.layer_gap,
					routing: config.routing,
					attachments: spec.attachments,
					boundaries: spec.boundaries,
					edge_labels: spec.edge_labels,
					pins: config.pins,
				}
				real_layers = candidate.ordered_layers.map(|layer| layer.keep_if(|node| node < candidate.nodes.len())).keep_if(|layer| !layer.is_empty())
				if LayeredInternals.pin_geometry_conflict(real_layers, candidate.nodes, candidate.pins, candidate.direction, candidate.node_gap, candidate.layer_gap) {
					Err([ConflictingPins])
				} else {
					Ok(candidate)
				}
			}
		}
	}

	run : ExactPrepared -> {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		layers : List(U64),
		backward_edges : List(U64),
		proven_optimal : Bool,
		label_anchors : List({ x : F64, y : F64 }),
		attachments : List(Route.EdgeAttachments),
		layer_points : List(List({ x : F64, y : F64 })),
	}
	run = |exact| {
		finished = LayeredInternals.finish_layout({
			nodes: exact.nodes,
			edges: exact.edges,
			reversed: exact.reversed,
			reversed_flags: exact.reversed_flags,
			real_ranks: exact.real_ranks,
			extended_ranks: exact.extended_ranks,
			chains: exact.chains,
			unit_edges: exact.unit_edges,
			ordered_layers: exact.ordered_layers,
			direction: exact.direction,
			edge_labels: exact.edge_labels,
			node_gap: exact.node_gap,
			layer_gap: exact.layer_gap,
			route_style: Straight,
		})

		positions = LayeredInternals.apply_pins(finished.layout.positions, exact.real_ranks, exact.pins, exact.direction)
		delivered = LayeredInternals.deliver(
			{ nodes: exact.nodes, edges: exact.edges, chains: exact.chains, reversed_flags: exact.reversed_flags, attachments: exact.attachments, boundaries: exact.boundaries, edge_labels: exact.edge_labels, direction: exact.direction, routing: exact.routing },
			finished.layout,
			positions,
		)
		{
			layout: delivered.layout,
			layers: finished.layers,
			backward_edges: finished.backward_edges,
			proven_optimal: exact.proven_optimal,
			label_anchors: delivered.label_anchors,
			attachments: delivered.attachments,
			layer_points: delivered.layer_points,
		}
	}

	layout : Spec,
	Config -> [
		Ok(
			{
				layout : {
					positions : List({ x : F64, y : F64 }),
					bounds : { x : F64, y : F64, width : F64, height : F64 },
					routes : List(Geom.Route),
				},
				layers : List(U64),
				backward_edges : List(U64),
				proven_optimal : Bool,
				label_anchors : List({ x : F64, y : F64 }),
				attachments : List(Route.EdgeAttachments),
				layer_points : List(List({ x : F64, y : F64 })),
			},
		),
		Err(List(Problem)),
	]
	layout = |spec, config|
		match ExactPrepared.build(spec, config) {
			Ok(exact) => Ok(exact.run())
			Err(problems) => Err(problems)
		}
}

## Directed graph layout read as flow.
##
## `layout` is the usual entry point. For repeated layouts of unchanged input,
## call `prepare` once and pass the result to `layout_prepared`. For small,
## important drawings, `layout_exact` searches for the layer orderings with
## the fewest edge crossings under an explicit effort cap and reports whether
## optimality was proven.
Layered := [].{

	## Recursive ownership for coordinated directed flow. Children are `Node`
	## indices or `Nested` groups. `Together` lets edges influence placement
	## across group borders; `Separate(direction)` completes a child drawing
	## before arranging it with its siblings. Padding and measured labels are
	## geometric reservations, in the caller's units.
	Group : LayeredGroup

	## A group's direct members and geometric reservations. `flow` is
	## `Together`, or `Separate(direction)` to complete an independent child.
	## `spacing` is `Inherit` or `Set(gaps)`. Padding reserves space inside
	## the frame; `GroupedInput.group_reservations` reserves measured exterior
	## space without changing the group's own dimensions.
	GroupOptions : {
		children : List([Node(U64), Nested(Group)]),
		flow : [Together, Separate([Down, Up, Left, Right])],
		spacing : [Inherit, Set(GroupedSpacing)],
		padding : { top : F64, right : F64, bottom : F64, left : F64 },
		min_width : F64,
		min_height : F64,
	}

	## Construct a group from structural and measured geometric input.
	group : GroupOptions -> Group
	group = |options| Group(options)

	## Empty membership with inherited flow/spacing and zero reservations.
	default_group_options : GroupOptions
	default_group_options = { children: [], flow: Together, spacing: Inherit, padding: { top: 0, right: 0, bottom: 0, left: 0 }, min_width: 0, min_height: 0 }

	## Nodes and edges retain input order. Group indices are root-first
	## preorder: group zero is the root drawing and cannot be an edge endpoint.
	## Every node must occur exactly once in the ownership tree. Edge labels
	## reserve measured rectangles at the middle of their routes.
	GroupedInput : {
		nodes : List({ width : F64, height : F64 }),
		edges : List({ from : [Node(U64), Group(U64)], to : [Node(U64), Group(U64)] }),
		edge_labels : List({ edge : U64, width : F64, height : F64 }),
		end_labels : List({ edge : U64, endpoint : [From, To], width : F64, height : F64 }),
		group_reservations : List({ group : U64, width : F64, height : F64 }),
		root : Group,
	}

	## Flow direction and default geometric spacing. A group's `Set` spacing
	## overrides the inherited spacing for that group's contents.
	GroupedSettings : { direction : [Down, Up, Left, Right], spacing : GroupedSpacing }

	## Distances between node boxes, layers, ports, edges and measured labels.
	## Names ending in `between_layers` apply along the flow. Other gaps apply
	## across the flow; `ports_surrounding` reserves room around port positions.
	GroupedSpacing : {
		node_node : F64,
		node_node_between_layers : F64,
		edge_node : F64,
		edge_node_between_layers : F64,
		edge_edge : F64,
		edge_edge_between_layers : F64,
		edge_label : F64,
		label_label : F64,
		port_port : F64,
		node_self_loop : F64,
		ports_surrounding : F64,
	}

	## An explicit seed selects deterministic ordering variants. It affects
	## solving only, so prepared input can be reused with different seeds.
	GroupedRunArgs : { seed : U32 }

	## Independent input problems, reported together during preparation.
	## Node problems are `InvalidNodeWidth(node)`, `InvalidNodeHeight(node)`,
	## `MissingMember(node)`, `MissingNode(node)` and `DuplicateNode(node)`.
	## Group problems are `InvalidGroupSize(group)`, `InvalidGroupPadding(group)`
	## and `InvalidGroupSpacing(group)`. `InvalidSpacing` identifies the defaults.
	## `MissingEdgeStart(edge)` and `MissingEdgeEnd(edge)` include nonexistent
	## endpoints and attempts to connect to the root drawing.
	##
	## Sparse measured inputs use their own list indices: `MissingLabelEdge`,
	## `InvalidLabelSize`, `DuplicateLabel`, `MissingEndLabelEdge`,
	## `InvalidEndLabelSize`, `DuplicateEndLabel`, `MissingReservationGroup`,
	## `InvalidReservationSize` and `DuplicateReservation`. Each carries one
	## index. All sizes, padding and distances must be finite and nonnegative;
	## every node occurs exactly once, each edge has at most one center label
	## and one label per endpoint, and each group has at most one reservation.
	## Use `grouped_problem_to_str` for a full explanation of one problem.
	GroupedProblem : LayeredGrouped.Problem

	## Explain a grouped preparation problem. List positions and group indices
	## start at zero; groups use root-first preorder.
	grouped_problem_to_str : GroupedProblem -> Str
	grouped_problem_to_str = LayeredGrouped.problem_to_str

	## Validated structural input and reusable hierarchical edge segmentation.
	GroupedPrepared : LayeredGrouped.Prepared

	## Source-aligned geometry, group rectangles in root-first preorder,
	## center-label anchors in label-input order, node layers local to their
	## containing graph, and original edge indices drawn against the flow.
	## `attachments` reports each route's actual endpoint and rectangle side;
	## a corner selects the first side clockwise from the top. Grouped flow
	## assigns ports automatically. Use `Route` on the resulting geometry when
	## a caller needs authored attachment constraints or a different router.
	GroupedResult : {
		layout : { positions : List(Geom.Point), routes : List(Geom.Route), bounds : Geom.Rect },
		nodes : List(Geom.Rect),
		groups : List(Geom.Rect),
		label_anchors : List(Geom.Point),
		end_label_placements : List({ point : Geom.Point, port : Geom.Point }),
		attachments : List({ from : { point : Geom.Point, side : [Top, Right, Bottom, Left] }, to : { point : Geom.Point, side : [Top, Right, Bottom, Left] } }),
		layers : List(U64),
		backward_edges : List(U64),
	}

	## Empty group with inherited flow/spacing and no geometric reservations.
	default_group : Group
	default_group = LayeredGrouped.default_group

	## Empty coordinated flow input. Replace nodes, edges and root by record update.
	default_grouped_input : GroupedInput
	default_grouped_input = LayeredGrouped.default_input

	## Top-to-bottom flow with ordinary node, layer, port and label gaps.
	default_grouped_settings : GroupedSettings
	default_grouped_settings = LayeredGrouped.default_settings

	## Fixed seed zero, with no ambient randomness.
	default_grouped_run : GroupedRunArgs
	default_grouped_run = LayeredGrouped.default_run

	## Validate all structural and spatial inputs, then construct reusable
	## hierarchy and edge indices. Geometry is computed during layout.
	prepare_grouped : GroupedInput, GroupedSettings -> [Ok(GroupedPrepared), Err(List(GroupedProblem))]
	prepare_grouped = LayeredGrouped.prepare

	## Lay out validated grouped input. This operation cannot fail.
	layout_grouped_prepared : GroupedPrepared, GroupedRunArgs -> GroupedResult
	layout_grouped_prepared = LayeredGrouped.layout_prepared

	## Lay out a nested directed graph in one call. Use this when edges crossing
	## group boundaries should influence the groups' internal flow. For mixed
	## layout families and independent group composition, use `Compound`.
	layout_grouped : GroupedInput, GroupedSettings, GroupedRunArgs -> [Ok(GroupedResult), Err(List(GroupedProblem))]
	layout_grouped = LayeredGrouped.layout

	## Hard relationships between node layers. `BeforeLayer` follows the
	## selected flow direction, so it has the same meaning for every direction.
	LayerConstraint : [SameLayer({ first : U64, second : U64 }), BeforeLayer({ first : U64, second : U64, minimum_span : U64 }), FirstLayer(U64), LastLayer(U64)]

	## Directed flow input. Edge identity is its index. Most callers only set
	## `graph`; the sparse lists add labels, endpoint geometry, or authored
	## placement. Layer constraints describe flow-relative rows, order
	## constraints arrange nodes that share a row, and non-ranking edges are
	## routed without influencing rows or cycle breaking. In an order
	## constraint, `before` means visually left of `after` for vertical flow and
	## visually above it for horizontal flow, regardless of direction.
	Input : {
		graph : {
			nodes : List({ width : F64, height : F64 }),
			edges : List({ from : U64, to : U64 }),
		},
		edge_weights : List({ edge : U64, weight : F64 }),
		min_spans : List({ edge : U64, span : U64 }),
		attachments : List(Route.AttachmentRule),
		boundaries : List(Route.BoundaryRule),
		edge_labels : List(Route.EdgeLabel),
		layer_constraints : List(LayerConstraint),
		order_constraints : List({ before : U64, after : U64 }),
		non_ranking_edges : List(U64),
	}

	## How edges are drawn once nodes are placed.
	##
	## `Orthogonal` routes every edge with right-angled segments clear of all
	## node boxes, guided through its `layer_points`. Its settings set
	## clearance, edge separation, and path preferences exactly as for
	## `Route.layout`.
	##
	## `Straight` draws each edge as straight segments from its source's
	## boundary through its layer points to its target's boundary. It skips
	## routing, which is most of the cost of laying out a large graph, and
	## suits callers that draw edges themselves from `layer_points`. A
	## self-loop has no straight route: it is a zero-length line at its node's
	## center. Straight drawings report no `attachments`.
	Routing : [Straight, Orthogonal(Route.Settings)]

	## Space between nodes on the same layer (`node_gap`) and between adjacent
	## layers (`layer_gap`), the way the flow runs, how layers are ordered,
	## and how edges are drawn (`routing`).
	##
	## `max_sweeps` caps the rounds of crossing reduction. `ordering` chooses
	## how each round orders a layer from its neighbors in the adjacent one:
	##
	## - `Median` moves each node toward the median position of its
	##   neighbors, then swaps adjacent nodes wherever that removes crossings.
	##   It usually draws the fewest crossings, and is the default.
	## - `Average` moves each node toward the average position of its
	##   neighbors, keeps nodes that tie in their current order (at first,
	##   the input order), and makes no swaps. Drawings follow the input
	##   order more closely, as ELK's layered layouts (used by Mermaid) do,
	##   at the cost of some crossings `Median` would remove.
	##
	## Sparse pins hold node centers exactly; preparation reports pins that
	## cannot coexist with strict layer alignment and configured gaps.
	Settings : { node_gap : F64, layer_gap : F64, routing : Routing, direction : [Down, Up, Left, Right], max_sweeps : U64, ordering : [Median, Average], pins : List({ node : U64, x : F64, y : F64 }) }

	## Per-layout choices. Hints are sparse and addressed by node index; invalid
	## run-time entries are ignored and the final valid duplicate wins.
	## `PreserveOrder` keeps the mutual within-layer order of hinted nodes while
	## allowing unhinted nodes to be inserted. Authored constraints take priority.
	RunArgs : { hints : List({ node : U64, x : F64, y : F64 }), stability : [Reflow, PreserveOrder] }

	## Invalid sizes, spacing, references, or authored relationships found while
	## checking input. `NonRankingEdgeWeight` and
	## `NonRankingMinimumSpan` report the sparse setting index followed by its
	## edge index.
	Problem : Prepared.Problem

	## Explain one validation problem in plain language. Numbers identify
	## zero-based positions or referenced values as stated in each message.
	problem_to_str : Problem -> Str
	problem_to_str = |problem| ExactPrepared.problem_to_str(problem)

	## Geometry plus each node's layer and any edges drawn against the flow.
	## Positions hold node centers; route endpoints lie on the source and
	## target node boundaries.
	##
	## `layer_points` holds, for each edge, one point on every layer strictly
	## between its two nodes, in order from source to target; an edge between
	## adjacent layers has none. Along the flow each point lies on the side of
	## its layer that the flow reaches first; across the flow it is spaced
	## from its neighbors like a node of zero width. A centered edge label
	## takes its edge's middle point, which is then the center of the space
	## reserved for the label. Straight routes pass through exactly these
	## points; orthogonal routes are guided by them.
	##
	## `attachments` reports where each orthogonal route meets its two nodes.
	Result : {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		layers : List(U64),
		backward_edges : List(U64),
		label_anchors : List({ x : F64, y : F64 }),
		attachments : List(Route.EdgeAttachments),
		layer_points : List(List({ x : F64, y : F64 })),
	}

	## Empty flow input. Replace `graph` by record update.
	default_input : Input
	default_input = Prepared.default_spec

	## Settings that produce a readable top-to-bottom layout in common cases.
	default_settings : Settings
	default_settings = Prepared.defaults

	## Reflow for best layout quality without previous-position hints.
	default_run : RunArgs
	default_run = Prepared.default_run

	## Check the input and settings, then cache work reusable across layouts.
	prepare : Input, Settings -> [Ok(Prepared), Err(List(Problem))]
	prepare = |input, settings| Prepared.build(input, settings)

	## Lay out previously prepared input. This operation cannot fail.
	layout_prepared : Prepared, RunArgs -> Result
	layout_prepared = |prepared, args| prepared.run(args)

	## Check and lay out input in one call. This is the usual entry point.
	layout : Input, Settings, RunArgs -> [Ok(Result), Err(List(Problem))]
	layout = |input, settings, args| Prepared.layout(input, settings, args)

	## Settings for `layout_exact`: spacing and routing exactly as in
	## `Settings`, plus `effort_cap` — the most ordering choices the crossing
	## search may try before stopping with the best ordering found so far.
	## Higher caps prove optimality on wider layers at higher cost; a cap of
	## zero still returns a deterministic best-known order. Pins have the same
	## exact-coordinate and preparation-conflict behavior as `Settings`.
	## `0` skips the search entirely and keeps the ordering `layout` would
	## produce.
	ExactSettings : { node_gap : F64, layer_gap : F64, routing : Routing, effort_cap : U64, direction : [Down, Up, Left, Right], pins : List({ node : U64, x : F64, y : F64 }) }

	## Everything `Result` reports, plus whether the crossing search proved
	## its ordering has the fewest crossings any ordering can achieve:
	## `True` when the search finished within the effort cap or the ordering
	## is crossing-free, `False` when the cap stopped the search early or hard
	## ordering rules were applied after the unconstrained search.
	ExactResult : {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		layers : List(U64),
		backward_edges : List(U64),
		proven_optimal : Bool,
		label_anchors : List({ x : F64, y : F64 }),
		attachments : List(Route.EdgeAttachments),
		layer_points : List(List({ x : F64, y : F64 })),
	}

	## Default spacing and routing with an effort cap of 100,000 ordering
	## choices — enough to prove optimality for small drawings.
	default_exact_settings : ExactSettings
	default_exact_settings = ExactPrepared.defaults

	## Check the input and settings, run the crossing search, and cache the
	## chosen ordering with everything else reusable across layouts.
	prepare_exact : Input, ExactSettings -> [Ok(ExactPrepared), Err(List(Problem))]
	prepare_exact = |input, settings| ExactPrepared.build(input, settings)

	## Lay out previously prepared exact input. This operation cannot fail.
	layout_exact_prepared : ExactPrepared -> ExactResult
	layout_exact_prepared = |prepared| prepared.run()

	## Check and lay out input with the fewest edge crossings the effort cap
	## allows, in one call. Direction handling, layer assignment, spacing,
	## and routes are exactly as in `layout`; only the ordering of nodes
	## within each layer differs, chosen by exhaustive search rather than
	## heuristic sweeps. The search cost grows steeply with layer width, so
	## the effort cap bounds it: at the cap the best ordering found — never
	## worse than `layout`'s — is returned with `proven_optimal: False`.
	layout_exact : Input, ExactSettings -> [Ok(ExactResult), Err(List(Problem))]
	layout_exact = |input, settings| ExactPrepared.layout(input, settings)
}

## Ranking: a diamond DAG (0 -> 1, 0 -> 2, 1 -> 3, 2 -> 3) ranks by longest path.
expect LayeredInternals.rank_nodes(4, [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 3 }]) == [0, 1, 1, 2]

## Ranking: an isolated node with no edges ranks 0.
expect LayeredInternals.rank_nodes(1, []) == [0]

## Ranking is exact where longest path is not: a source feeding both a long
## chain and the chain's end should sit at a middle rank, not rank 0. Node 4
## lands on rank 2, and the total span matches the brute-force optimum.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 4, to: 3 }]
	ranks = LayeredInternals.rank_nodes(5, edges)
	total = LayeredInternals.total_span(ranks, edges)
	ranks == [0, 1, 2, 3, 2] and Some(total) == LayeredInternals.brute_force_min_span(5, 4, edges)
}

## Ranking: parallel edges outweigh a single edge, forcing a simplex pivot —
## node 4 hangs from the chain's end (two edges pulling) rather than from the
## source (one edge). Exactness verified against brute force.
expect {
	edges = [
		{ from: 0, to: 1 },
		{ from: 1, to: 2 },
		{ from: 2, to: 3 },
		{ from: 0, to: 4 },
		{ from: 4, to: 3 },
		{ from: 4, to: 3 },
	]
	ranks = LayeredInternals.rank_nodes(5, edges)
	total = LayeredInternals.total_span(ranks, edges)
	ranks == [0, 1, 2, 3, 2] and Some(total) == LayeredInternals.brute_force_min_span(5, 4, edges)
}

## Ranking matches the brute-force optimum on a DAG with merging branches,
## and the result is feasible: every non-loop edge spans at least one layer
## and the lowest rank is 0.
expect {
	edges = [
		{ from: 0, to: 1 },
		{ from: 0, to: 2 },
		{ from: 1, to: 3 },
		{ from: 2, to: 3 },
		{ from: 3, to: 4 },
		{ from: 0, to: 5 },
		{ from: 5, to: 4 },
	]
	ranks = LayeredInternals.rank_nodes(6, edges)
	total = LayeredInternals.total_span(ranks, edges)
	feasible = edges.all(|edge| (ranks.get(edge.to) ?? 0) > (ranks.get(edge.from) ?? 0))
	has_zero = ranks.count_if(|rank| rank == 0) > 0
	feasible and has_zero and Some(total) == LayeredInternals.brute_force_min_span(6, 4, edges)
}

## Ranking: each disconnected component starts at layer 0, isolated nodes
## included.
expect LayeredInternals.rank_nodes(6, [{ from: 0, to: 1 }, { from: 3, to: 4 }, { from: 4, to: 5 }]) == [0, 1, 0, 0, 1, 2]

## Virtual chains: a 2-node, 2-span edge gets one virtual waypoint.
expect {
	result = LayeredInternals.insert_virtual_chains([0, 2], [{ from: 0, to: 1 }])
	result == {
		ranks: [0, 2, 1],
		unit_edges: [{ from: 0, to: 2 }, { from: 2, to: 1 }],
		chains: [[0, 2, 1]],
	}
}

## Virtual chains: a unit-span edge passes through unchanged.
expect {
	result = LayeredInternals.insert_virtual_chains([0, 1], [{ from: 0, to: 1 }])
	result == {
		ranks: [0, 1],
		unit_edges: [{ from: 0, to: 1 }],
		chains: [[0, 1]],
	}
}

## Grouping: ranks bucket into ascending-rank, ascending-index layers.
expect LayeredInternals.group_by_rank([0, 1, 1, 2]) == [[0], [1, 2], [3]]

## Crossing counter: the classic two-edge X counts one crossing, and parallel
## (non-inverting) edges count none.
expect {
	x_layers = [[0, 1], [2, 3]]
	crossed = LayeredOrder.total_crossings(x_layers, [{ from: 0, to: 3 }, { from: 1, to: 2 }])
	parallel = LayeredOrder.total_crossings(x_layers, [{ from: 0, to: 2 }, { from: 1, to: 3 }])
	total = LayeredInternals.total_crossings(4, x_layers, [{ from: 0, to: 3 }, { from: 1, to: 2 }])
	crossed == 1 and parallel == 0 and total == 1
}

## Ordering: with tied medians the sweeps alone leave a crossing — node 3
## has two edges up to node 1 and one to node 0, so swapping it before node 2
## helps, but both share median position 1 — and the transpose polish removes
## it. `order_layers` therefore ends crossing-free.
expect {
	layers = [[0, 1], [2, 3]]
	unit_edges = [{ from: 1, to: 2 }, { from: 0, to: 3 }, { from: 1, to: 3 }, { from: 1, to: 3 }]
	down = LayeredInternals.sweep_median(layers, unit_edges, Down)
	swept = LayeredInternals.sweep_median(down, unit_edges, Up)
	swept_score = LayeredInternals.total_crossings(4, swept, unit_edges)
	final = LayeredInternals.order_layers(layers, unit_edges, 4)
	final_score = LayeredInternals.total_crossings(4, final, unit_edges)
	swept_score == 1 and final_score == 0
}

## Ordering never ends worse than it started, and is deterministic.
expect {
	layers = [[0, 1, 2], [3, 4, 5], [6, 7]]
	unit_edges = [
		{ from: 0, to: 5 },
		{ from: 1, to: 4 },
		{ from: 2, to: 3 },
		{ from: 2, to: 4 },
		{ from: 3, to: 7 },
		{ from: 4, to: 6 },
		{ from: 5, to: 6 },
	]
	initial = LayeredInternals.total_crossings(8, layers, unit_edges)
	ordered = LayeredInternals.order_layers(layers, unit_edges, 4)
	final = LayeredInternals.total_crossings(8, ordered, unit_edges)
	final <= initial and ordered == LayeredInternals.order_layers(layers, unit_edges, 4)
}

## Full pipeline: a 5-node diamond-plus-tail places every node without overlap
## and reports a tight bounds.
expect {
	nodes = [
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
	]
	edges = [
		{ from: 0, to: 1 },
		{ from: 0, to: 2 },
		{ from: 1, to: 3 },
		{ from: 2, to: 3 },
		{ from: 3, to: 4 },
	]
	result = LayeredInternals.sugiyama(nodes, edges, 10, 30)

	result.positions.len() == 5 and result.routes.len() == 5 and result.bounds.width > 0 and result.bounds.height > 0
}

## Full pipeline: the empty graph yields an empty layout at the origin.
expect LayeredInternals.sugiyama([], [], 10, 30) == { positions: [], bounds: Geom.empty_bounds, routes: [] }

## Full pipeline: a single node with no edges sits at its own center.
expect {
	result = LayeredInternals.sugiyama([{ width: 10, height: 6 }], [], 4, 20)
	result == {
		positions: [{ x: 5, y: 3 }],
		bounds: { x: 0, y: 0, width: 10, height: 6 },
		routes: [],
	}
}

## Exemplar contract: build reports every independent boundary problem.
expect {
	spec = {
		..Prepared.default_spec,
		graph: {
			nodes: [{ width: -1, height: -2 }],
			edges: [{ from: 0, to: 3 }],
		},
	}
	config = { ..Prepared.defaults, node_gap: -4 }
	match Prepared.build(spec, config) {
		Ok(_) => False
		Err(problems) => problems == [
			InvalidNodeWidth(0),
			InvalidNodeHeight(0),
			MissingEdgeEnd(0, 3),
			InvalidNodeGap,
		]
	}
}

## Orientation: a lone edge from a higher index to a lower one is acyclic, so
## nothing is reversed — the caller's direction survives, node 1 simply ranks
## above node 0, and the route runs with the flow from node 1's bottom edge to
## node 0's top edge.
expect {
	spec = {
		..Prepared.default_spec,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 1, to: 0 }],
		},
	}
	match Prepared.build(spec, Prepared.defaults) {
		Err(_) => False
		Ok(sweep) => {
			result = sweep.run(Prepared.default_run)
			result.backward_edges == [] and result.layers == [1, 0] and result.layout.routes.len() == 1 and result.attachments.len() == 1
		}
	}
}

## Orientation: an acyclic graph given in scrambled index order reverses no
## edge at all — every caller edge keeps its direction.
expect {
	oriented = LayeredInternals.orient_edges(4, [{ from: 3, to: 1 }, { from: 1, to: 0 }, { from: 3, to: 0 }, { from: 2, to: 3 }])
	oriented.reversed == [] and oriented.edges == [{ from: 3, to: 1 }, { from: 1, to: 0 }, { from: 3, to: 0 }, { from: 2, to: 3 }]
}

## Orientation: a 2-cycle reverses exactly one of its two edges, the run stays
## total, and the reversed edge's route still runs in the caller's direction —
## from node 1's top boundary back up to node 0's bottom boundary.
expect {
	spec = {
		..Prepared.default_spec,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 0 }],
		},
	}
	match Prepared.build(spec, Prepared.defaults) {
		Err(_) => False
		Ok(sweep) => {
			result = sweep.run(Prepared.default_run)
			result.backward_edges == [1] and result.layers == [0, 1] and result.layout.routes.len() == 2 and result.attachments.len() == 2
		}
	}
}

## Orientation: a 3-cycle reverses exactly one edge.
expect {
	oriented = LayeredInternals.orient_edges(3, [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }])
	oriented.reversed == [2] and oriented.edges.get(2) == Ok({ from: 0, to: 2 })
}

## Orientation: even on a graph of overlapping cycles, fewer than half of all
## edges are reversed, and reversing them leaves the caller's other edges
## untouched.
expect {
	edges = [
		{ from: 0, to: 1 },
		{ from: 1, to: 2 },
		{ from: 2, to: 0 },
		{ from: 1, to: 3 },
		{ from: 3, to: 0 },
	]
	oriented = LayeredInternals.orient_edges(4, edges)
	oriented.reversed.len() * 2 < edges.len()
}

## The one-shot API is exactly build followed by run.
expect {
	spec = { ..Prepared.default_spec, graph: { nodes: [{ width: 8, height: 4 }], edges: [] } }
	match Prepared.build(spec, Prepared.defaults) {
		Err(_) => False
		Ok(prepared) => Prepared.layout(spec, Prepared.defaults, Prepared.default_run) == Ok(prepared.run(Prepared.default_run))
	}
}

## A unit-span route's endpoints lie exactly on the two nodes' facing edges:
## the source's bottom edge and the target's top edge.
expect {
	spec = {
		..Prepared.default_spec,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 0, to: 1 }],
		},
	}
	match Prepared.layout(spec, Prepared.defaults, Prepared.default_run) {
		Err(_) => False
		Ok(result) => match result.attachments.first() {
			Ok(ends) => ends.from.side == Bottom and ends.to.side == Top
			Err(_) => False
		}
	}
}

## The default routes every span through the shared orthogonal solver.
expect {
	spec = {
		..Prepared.default_spec,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 2 }],
		},
	}
	match Prepared.layout(spec, Prepared.defaults, Prepared.default_run) {
		Err(_) => False
		Ok(result) => result.layout.routes.len() == 3 and result.layout.routes.all(
			|route| match route {
				Polyline(points) => points.len() >= 2
				_ => False
			},
		)
	}
}

## The default router keeps the same long edge as an orthogonal polyline.
expect {
	spec = {
		..Prepared.default_spec,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 2 }],
		},
	}
	match Prepared.layout(spec, Prepared.defaults, Prepared.default_run) {
		Err(_) => False
		Ok(result) => match result.layout.routes.get(2) ?? Polyline([]) {
			Polyline(points) => points.len() >= 2
			_ => False
		}
	}
}

## Coordinates: a symmetric diamond centers the source and the sink at the
## same x, midway between its two equal-width branches, which sit a full
## separation apart. No two nodes in a layer overlap.
expect {
	nodes = [
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
		{ width: 20, height: 10 },
	]
	edges = [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 3 }]
	result = LayeredInternals.sugiyama(nodes, edges, 10, 30)
	x0 = (result.positions.get(0) ?? Geom.point(0, 0)).x
	x1 = (result.positions.get(1) ?? Geom.point(0, 0)).x
	x2 = (result.positions.get(2) ?? Geom.point(0, 0)).x
	x3 = (result.positions.get(3) ?? Geom.point(0, 0)).x
	x0 == x3 and x0 == (x1 + x2) / 2 and (x1 - x2).abs() >= 30
}

## Coordinates: nodes sharing a layer never overlap, whatever their widths —
## centers stay at least half their widths plus the node gap apart.
expect {
	nodes = [
		{ width: 40, height: 10 },
		{ width: 30, height: 10 },
		{ width: 10, height: 10 },
		{ width: 50, height: 10 },
	]
	edges = [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }]
	result = LayeredInternals.sugiyama(nodes, edges, 12, 30)
	ranks = LayeredInternals.rank_nodes(4, edges)
	violations = LayeredInternals.indices_up_to(4).fold(
		0,
		|acc, i|
			LayeredInternals.indices_up_to(4).fold(
				acc,
				|inner, j| {
					same_layer = i < j and (ranks.get(i) ?? 0) == (ranks.get(j) ?? 0)
					if !same_layer {
						inner
					} else {
						xi = (result.positions.get(i) ?? Geom.point(0, 0)).x
						xj = (result.positions.get(j) ?? Geom.point(0, 0)).x
						wi = (nodes.get(i) ?? { width: 0, height: 0 }).width
						wj = (nodes.get(j) ?? { width: 0, height: 0 }).width
						if (xi - xj).abs() + 0.000001 >= (wi + wj) / 2 + 12 {
							inner
						} else {
							inner + 1
						}
					}
				},
			),
	)
	violations == 0
}

## Coordinates: the inner segments of a long edge's virtual chain lie on one
## straight vertical line, so the routed polyline bends only at its ends.
expect {
	nodes = [
		{ width: 10, height: 6 },
		{ width: 10, height: 6 },
		{ width: 10, height: 6 },
		{ width: 10, height: 6 },
	]
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 3 }]
	result = LayeredInternals.sugiyama(nodes, edges, 8, 24)
	match result.routes.get(3) ?? Polyline([]) {
		Polyline([_start, way_a, way_b, _end]) => way_a.x == way_b.x
		_ => False
	}
}

## Coordinates: the same input always produces bit-identical geometry.
expect {
	nodes = [
		{ width: 20, height: 10 },
		{ width: 12, height: 10 },
		{ width: 28, height: 10 },
		{ width: 20, height: 10 },
		{ width: 16, height: 10 },
	]
	edges = [
		{ from: 0, to: 1 },
		{ from: 0, to: 2 },
		{ from: 1, to: 3 },
		{ from: 2, to: 3 },
		{ from: 0, to: 4 },
		{ from: 4, to: 3 },
	]
	LayeredInternals.sugiyama(nodes, edges, 10, 30) == LayeredInternals.sugiyama(nodes, edges, 10, 30)
}

## Determinism: laying out the same input twice produces identical results.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 2 }],
		},
	}
	Layered.layout(input, Layered.default_settings, Layered.default_run) == Layered.layout(input, Layered.default_settings, Layered.default_run)
}

## Both ordering modes must keep equal nodes together while propagating
## spans through a mixture of graph edges and reverse-ordered rules.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 6), edges: [{ from: 1, to: 2 }, { from: 3, to: 3 }] },
		layer_constraints: [
			LastLayer(5),
			BeforeLayer({ first: 3, second: 4, minimum_span: 2 }),
			SameLayer({ first: 2, second: 3 }),
			BeforeLayer({ first: 0, second: 1, minimum_span: 3 }),
			FirstLayer(0),
			LastLayer(4),
		],
	}
	match (Layered.layout(input, Layered.default_settings, Layered.default_run), Layered.layout_exact(input, Layered.default_exact_settings)) {
		(Ok(a), Ok(b)) => a.layers == [0, 3, 4, 4, 6, 6] and b.layers == a.layers
		_ => False
	}
}

## Reject contradictions even when the positive link only becomes
## a loop after several equalities have joined its endpoints.
expect {
	graph = { nodes: List.repeat({ width: 10, height: 6 }, 3), edges: [{ from: 0, to: 1 }] }
	[
		[FirstLayer(1)],
		[LastLayer(0)],
		[SameLayer({ first: 0, second: 2 }), SameLayer({ first: 2, second: 1 })],
		[BeforeLayer({ first: 1, second: 2, minimum_span: 1 }), BeforeLayer({ first: 2, second: 0, minimum_span: 1 })],
		[FirstLayer(2), LastLayer(2)],
	].all(
		|layer_constraints| {
			input = { ..Layered.default_input, graph, layer_constraints }
			match (Layered.prepare(input, Layered.default_settings), Layered.prepare_exact(input, Layered.default_exact_settings)) {
				(Err([ConflictingLayerConstraints]), Err([ConflictingLayerConstraints])) => True
				_ => False
			}
		},
	)
}

expect {
	LayeredInternals.constrain_ranks(3, [], [], [0.U64, 2, 4], [LastLayer(1), FirstLayer(1)]) == Some([0, 0, 0])
		and LayeredInternals.constrain_ranks(3, [], [], [0.U64, 2, 4], [FirstLayer(1)]) == Some([0, 0, 2])
		and LayeredInternals.constrain_ranks(3, [], [], [0.U64, 2, 4], [LastLayer(0)]) == Some([2, 0, 2])
}

## Caller constraints use flow-relative language and remain hard through the
## crossing sweeps: nodes 0 and 1 share the first layer in the requested order.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 3), edges: [{ from: 0, to: 2 }, { from: 1, to: 2 }] },
		layer_constraints: [SameLayer({ first: 0, second: 1 }), FirstLayer(0)],
		order_constraints: [{ before: 1, after: 0 }],
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Ok(result) => result.layers == [0, 0, 1] and (result.layout.positions.get(1) ?? Geom.point(0, 0)).x <= (result.layout.positions.get(0) ?? Geom.point(0, 0)).x
		Err(_) => False
	}
}

## A non-ranking relationship is still routed in source order but does not
## make the active flow cyclic or appear among the reversed edges.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 3), edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }] },
		non_ranking_edges: [2],
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Ok(result) => result.layers == [0, 1, 2] and result.backward_edges == [] and result.layout.routes.len() == 3
		Err(_) => False
	}
}

## Authored order is stronger than edit-to-edit stability. Reversed previous
## positions cannot overturn the prepared rule.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 2), edges: [] },
		layer_constraints: [SameLayer({ first: 0, second: 1 })],
		order_constraints: [{ before: 0, after: 1 }],
	}
	args = { hints: [{ node: 0, x: 100, y: 0 }, { node: 1, x: 0, y: 0 }], stability: PreserveOrder }
	match Layered.layout(input, Layered.default_settings, args) {
		Ok(result) => (result.layout.positions.get(0) ?? Geom.point(0, 0)).x < (result.layout.positions.get(1) ?? Geom.point(0, 0)).x
		Err(_) => False
	}
}

## `before` always follows the visible cross-axis: left-to-right for vertical
## flow and top-to-bottom for horizontal flow.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 2), edges: [] },
		layer_constraints: [SameLayer({ first: 0, second: 1 })],
		order_constraints: [{ before: 0, after: 1 }],
	}
	[Down, Up, Right, Left].all(
		|direction| match Layered.layout(input, { ..Layered.default_settings, direction }, Layered.default_run) {
			Err(_) => False
			Ok(result) => {
				a = result.layout.positions.get(0) ?? Geom.point(0, 0)
				b = result.layout.positions.get(1) ?? Geom.point(0, 0)
				match direction {
					Down | Up => a.x < b.x
					Right | Left => a.y < b.y
				}
			}
		},
	)
}

## Ranking settings on a non-ranking edge are contradictory and identify both
## the sparse-list item and the edge.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 2), edges: [{ from: 0, to: 1 }] },
		non_ranking_edges: [0],
		edge_weights: [{ edge: 0, weight: 2 }],
		min_spans: [{ edge: 0, span: 2 }],
	}
	match Layered.prepare(input, Layered.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [NonRankingEdgeWeight(0, 0), NonRankingMinimumSpan(0, 0)]
	}
}

## Public problem text distinguishes a sparse-list position from the node or
## edge value it references and delegates nested routing details.
expect Layered.problem_to_str(MissingLayerConstraintNode(3, 12)) == "Layer constraint 3 refers to node 12, which does not exist."
expect Layered.problem_to_str(NonRankingMinimumSpan(2, 7)) == "Minimum-span setting 2 refers to non-ranking edge 7, so it cannot affect layer assignment."
expect Layered.problem_to_str(InvalidRouting(InvalidEdgeGap)) == "Routing settings are invalid: The edge gap must be a finite number that is zero or greater."

## Relationship names and endpoint roles may coexist on one edge. Only the
## center label reserves a layer; anchors stay label-input aligned.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 2), edges: [{ from: 0, to: 1 }] },
		edge_labels: [{ edge: 0, width: 50, height: 12, placement: Center }, { edge: 0, width: 10, height: 6, placement: Near(To) }],
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Ok(result) => result.layers == [0, 2] and result.label_anchors.len() == 2
		Err(_) => False
	}
}

## Port declaration order is a hard priority for both ordering paths. Even
## when the initial node order is reversed, the two targets follow their attachment
## order and no residual violation is reported.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 3), edges: [{ from: 0, to: 2 }, { from: 0, to: 1 }] },
		attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Bottom, offset: 0.25 }) }, { edge: 1, endpoint: From, attachment: Fixed({ side: Bottom, offset: 0.75 }) }],
	}
	sweep = Layered.layout(input, Layered.default_settings, { hints: [{ node: 0, x: 0, y: 0 }, { node: 1, x: 0, y: 20 }, { node: 2, x: 0, y: 0 }], stability: Reflow })
	exact = Layered.layout_exact(input, Layered.default_exact_settings)
	match (sweep, exact) {
		(Ok(a), Ok(b)) => a.attachments.len() == 2 and b.attachments.len() == 2 and (a.layout.positions.get(2) ?? Geom.point(0, 0)).x <= (a.layout.positions.get(1) ?? Geom.point(0, 0)).x
		_ => False
	}
}

## A label reserves a middle virtual layer and its box contributes to bounds.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }], edges: [{ from: 0, to: 1 }] },
		edge_labels: [{ edge: 0, width: 120, height: 30, placement: Center }],
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Ok(result) => result.layers == [0, 2] and result.label_anchors.len() == 1 and result.layout.bounds.width >= 120
		Err(_) => False
	}
}

## Direction normalization keeps complete node rectangles inside bounds,
## including non-square nodes whose width and height swap after rotation.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: [{ width: 90, height: 40 }, { width: 30, height: 70 }], edges: [{ from: 0, to: 1 }] },
	}
	[Down, Up, Left, Right].all(
		|direction| match Layered.layout(input, { ..Layered.default_settings, direction }, Layered.default_run) {
			Err(_) => False
			Ok(result) => result.layout.positions.fold_with_index(
				True,
				|inside, p, i| {
					node = input.graph.nodes.get(i) ?? { width: 0, height: 0 }
					size = node
					inside and p.x - size.width / 2 >= 0 and p.y - size.height / 2 >= 0 and p.x + size.width / 2 <= result.layout.bounds.width and p.y + size.height / 2 <= result.layout.bounds.height
				},
			)
		},
	)
}

## Horizontal directions reserve displayed widths between layers and displayed
## heights within a layer. Unequal rectangles therefore keep the requested
## gaps after canonical coordinates are rotated in either direction.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: [{ width: 140, height: 24 }, { width: 70, height: 80 }, { width: 110, height: 36 }],
			edges: [{ from: 0, to: 2 }, { from: 1, to: 2 }],
		},
	}
	settings = { ..Layered.default_settings, node_gap: 30, layer_gap: 60 }
	[Right, Left].all(
		|direction| match Layered.layout(input, { ..settings, direction }, Layered.default_run) {
			Err(_) => False
			Ok(result) => {
				a = result.layout.positions.get(0) ?? Geom.point(0, 0)
				b = result.layout.positions.get(1) ?? Geom.point(0, 0)
				c = result.layout.positions.get(2) ?? Geom.point(0, 0)
				within_gap = (a.y - b.y).abs() >= (24 + 80) / 2 + settings.node_gap
				layer_gap = match direction {
					Right => c.x - 110 / 2 - (a.x + 140 / 2) >= settings.layer_gap and c.x - 110 / 2 - (b.x + 70 / 2) >= settings.layer_gap
					Left => a.x - 140 / 2 - (c.x + 110 / 2) >= settings.layer_gap and b.x - 70 / 2 - (c.x + 110 / 2) >= settings.layer_gap
					_ => False
				}
				within_gap and layer_gap
			}
		},
	)
}

## Exact ordering beats the sweep: on this two-layer graph the median sweeps
## and transpose polish stall at one crossing, but a crossing-free ordering
## exists and the exact search finds it and proves it optimal.
expect {
	edges = [{ from: 0, to: 3 }, { from: 0, to: 5 }, { from: 1, to: 4 }, { from: 2, to: 5 }]
	layers = LayeredInternals.group_by_rank(LayeredInternals.rank_nodes(6, edges))
	swept = LayeredInternals.order_layers(layers, edges, 4)
	sweep_score = LayeredInternals.total_crossings(6, swept, edges)
	searched = LayeredInternals.exact_order_layers(layers, edges, 100_000)
	exact_score = LayeredInternals.total_crossings(6, searched.layers, edges)
	sweep_score == 1 and exact_score == 0 and searched.proven_optimal
}

## The public exact layout proves optimality on the sweep-beating graph with
## the default effort cap, and its shared phases agree with the sweep's.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: List.repeat({ width: 10, height: 6 }, 6),
			edges: [{ from: 0, to: 3 }, { from: 0, to: 5 }, { from: 1, to: 4 }, { from: 2, to: 5 }],
		},
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Err(_) => False
		Ok(sweep_result) =>
			match Layered.layout_exact(input, Layered.default_exact_settings) {
				Err(_) => False
				Ok(exact_result) =>
					exact_result.proven_optimal
						and exact_result.layout.positions.len() == 6
						and exact_result.layout.routes.len() == 4
						and exact_result.layers == sweep_result.layers
						and exact_result.backward_edges == sweep_result.backward_edges
			}
	}
}

## The exact layout is proven optimal on a trivially small graph.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: [{ width: 10, height: 6 }, { width: 10, height: 6 }, { width: 10, height: 6 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 2 }],
		},
	}
	match Layered.layout_exact(input, Layered.default_exact_settings) {
		Err(_) => False
		Ok(result) => result.proven_optimal and result.layout.positions.len() == 3 and result.layout.routes.len() == 3
	}
}

## An effort cap of 0 skips the search: on a graph where the sweep leaves a
## crossing, the exact layout equals the sweep's layout exactly and does not
## claim optimality.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: List.repeat({ width: 10, height: 6 }, 6),
			edges: [{ from: 0, to: 3 }, { from: 0, to: 5 }, { from: 1, to: 4 }, { from: 2, to: 5 }],
		},
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Err(_) => False
		Ok(sweep_result) =>
			match Layered.layout_exact(input, { ..Layered.default_exact_settings, effort_cap: 0 }) {
				Err(_) => False
				Ok(exact_result) =>
					!exact_result.proven_optimal
						and exact_result.layout == sweep_result.layout
						and exact_result.layers == sweep_result.layers
						and exact_result.backward_edges == sweep_result.backward_edges
			}
	}
}

## A tiny effort cap on a wider instance stops the search unproven, yet the
## returned ordering never crosses more than the sweep's and the public
## layout stays complete.
expect {
	edges = [{ from: 0, to: 4 }, { from: 1, to: 3 }, { from: 1, to: 5 }, { from: 2, to: 4 }, { from: 2, to: 5 }]
	layers = LayeredInternals.group_by_rank(LayeredInternals.rank_nodes(6, edges))
	swept = LayeredInternals.order_layers(layers, edges, 4)
	sweep_score = LayeredInternals.total_crossings(6, swept, edges)
	searched = LayeredInternals.exact_order_layers(layers, edges, 3)
	exact_score = LayeredInternals.total_crossings(6, searched.layers, edges)

	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, 6), edges },
	}
	layout_ok = match Layered.layout_exact(input, { ..Layered.default_exact_settings, effort_cap: 3 }) {
		Err(_) => False
		Ok(result) => !result.proven_optimal and result.layout.positions.len() == 6 and result.layout.routes.len() == 5
	}

	sweep_score == 2 and !searched.proven_optimal and exact_score <= sweep_score and layout_ok
}

## When every ordering crosses — the complete two-by-two bipartite graph —
## the exhausted search proves the single unavoidable crossing optimal.
expect {
	edges = [{ from: 0, to: 2 }, { from: 0, to: 3 }, { from: 1, to: 2 }, { from: 1, to: 3 }]
	layers = LayeredInternals.group_by_rank(LayeredInternals.rank_nodes(4, edges))
	searched = LayeredInternals.exact_order_layers(layers, edges, 100_000)
	LayeredInternals.total_crossings(4, searched.layers, edges) == 1 and searched.proven_optimal
}

## With two nodes in each layer, expanding every permutation takes
## twelve choices. The last one proves the unavoidable crossing.
expect {
	edges = List.repeat([{ from: 0.U64, to: 2.U64 }, { from: 0, to: 3 }, { from: 1, to: 2 }, { from: 1, to: 3 }], 32).join_map(|gap| gap)
	layers = [[1.U64, 0], [3, 2]]
	partial = LayeredInternals.exact_order_layers(layers, edges, 11)
	full = LayeredInternals.exact_order_layers(layers, edges, 12)
	!partial.proven_optimal and full.proven_optimal and partial.layers == full.layers and LayeredOrder.total_crossings(full.layers, edges) == 1024
}

## Exact and sweep share every phase but ordering: on a cycle both report the
## same layers and the same edge drawn against the flow.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: List.repeat({ width: 10, height: 6 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }],
		},
	}
	match Layered.layout(input, Layered.default_settings, Layered.default_run) {
		Err(_) => False
		Ok(sweep_result) =>
			match Layered.layout_exact(input, Layered.default_exact_settings) {
				Err(_) => False
				Ok(exact_result) => exact_result.layers == sweep_result.layers and exact_result.backward_edges == sweep_result.backward_edges
			}
	}
}

## Exact layout is deterministic, and the one-shot operation is exactly
## prepare followed by layout.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: List.repeat({ width: 10, height: 6 }, 6),
			edges: [{ from: 0, to: 3 }, { from: 0, to: 5 }, { from: 1, to: 4 }, { from: 2, to: 5 }],
		},
	}
	repeated = Layered.layout_exact(input, Layered.default_exact_settings) == Layered.layout_exact(input, Layered.default_exact_settings)
	staged = match Layered.prepare_exact(input, Layered.default_exact_settings) {
		Err(_) => False
		Ok(prepared) => Layered.layout_exact(input, Layered.default_exact_settings) == Ok(Layered.layout_exact_prepared(prepared))
	}
	repeated and staged
}

## The exact path validates jointly through the same checks as the sweep,
## reporting every independent boundary problem.
expect {
	input = {
		..Layered.default_input,
		graph: {
			nodes: [{ width: -1, height: -2 }],
			edges: [{ from: 0, to: 3 }],
		},
	}
	settings = { ..Layered.default_exact_settings, node_gap: -4 }
	match Layered.prepare_exact(input, settings) {
		Ok(_) => False
		Err(problems) => problems == [
			InvalidNodeWidth(0),
			InvalidNodeHeight(0),
			MissingEdgeEnd(0, 3),
			InvalidNodeGap,
		]
	}
}

## Exact pins retain their caller-space coordinates while preserving strict
## layer alignment and routing through the pinned placement.
expect {
	input = { ..Layered.default_input, graph: { nodes: [{ width: 20, height: 12 }, { width: 20, height: 12 }], edges: [{ from: 0, to: 1 }] } }
	settings = { ..Layered.default_settings, pins: [{ node: 0, x: 100, y: 100 }, { node: 1, x: 100, y: 200 }] }
	match Layered.layout(input, settings, Layered.default_run) {
		Ok(result) => result.layout.positions == [Geom.point(100, 100), Geom.point(100, 200)]
		Err(_) => False
	}
}

## Sparse soft hints influence both placement axes while separation remains
## enforced. Nodes without a hint retain the deterministic base target.
expect {
	input = { ..Layered.default_input, graph: { nodes: [{ width: 20, height: 10 }, { width: 20, height: 10 }], edges: [] }, layer_constraints: [SameLayer({ first: 0, second: 1 })] }
	args = { hints: [{ node: 0, x: 100, y: 50 }, { node: 1, x: 300, y: 50 }], stability: PreserveOrder }
	match Layered.layout(input, Layered.default_settings, args) {
		Ok(result) => result.layout.positions == [Geom.point(100, 50), Geom.point(300, 50)]
		Err(_) => False
	}
}

## Moving a horizontal layout's real nodes across the flow must not drag a
## long edge's virtual guide into an unrelated node. Routing succeeds rather
## than returning new positions with provisional routes from the old geometry.
expect {
	nodes = [{ width: 160, height: 56 }, { width: 160, height: 56 }, { width: 160, height: 56 }]
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 2 }]
	input = { ..Layered.default_input, graph: { nodes, edges } }
	args = { hints: [{ node: 0, x: 580, y: 28 }, { node: 1, x: 350, y: 154 }, { node: 2, x: 120, y: 280 }], stability: PreserveOrder }
	match Layered.layout(input, { ..Layered.default_settings, direction: Left }, args) {
		Ok(result) => result.attachments.len() == edges.len() and result.layout.routes.len() == edges.len()
		Err(_) => False
	}
}

## A preserved long-edge guide outside the new endpoint span must not force a
## collinear reversal after exact pins move the endpoints across the layer.
expect {
	nodes = [{ width: 160, height: 56 }, { width: 160, height: 56 }, { width: 160, height: 56 }]
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 2 }]
	input = { ..Layered.default_input, graph: { nodes, edges } }
	settings = { ..Layered.default_settings, pins: [{ node: 0, x: 543, y: 108 }, { node: 2, x: 421, y: 372 }] }
	args = { hints: [{ node: 0, x: 543, y: 108 }, { node: 1, x: 80, y: 214 }, { node: 2, x: 421, y: 372 }], stability: PreserveOrder }
	match Layered.layout(input, settings, args) {
		Ok(result) => match result.layout.routes.get(2) ?? Polyline([]) {
			Polyline(points) => !points.fold_with_index(
				False,
				|reverses, a, i| match (points.get(i + 1), points.get(i + 2)) {
					(Ok(b), Ok(c)) => reverses or (a.y == b.y and b.y == c.y and (b.x - a.x) * (c.x - b.x) < 0) or (a.x == b.x and b.x == c.x and (b.y - a.y) * (c.y - b.y) < 0)
					_ => reverses
				},
			)
			_ => False
		}
		Err(_) => False
	}
}

## Pins on one strict layer must agree on its flow coordinate.
expect {
	input = { ..Layered.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [] }, layer_constraints: [SameLayer({ first: 0, second: 1 })] }
	settings = { ..Layered.default_settings, pins: [{ node: 0, x: 0, y: 10 }, { node: 1, x: 40, y: 20 }] }
	match Layered.prepare(input, settings) {
		Ok(_) => False
		Err(problems) => problems == [ConflictingPins]
	}
}

## Pin validation reports independent reference, numeric, and duplicate
## problems together at preparation.
expect {
	settings = { ..Layered.default_settings, pins: [{ node: 4, x: 0, y: 0 }, { node: 0, x: F64.nan, y: 0 }, { node: 0, x: 20, y: 0 }] }
	match Layered.prepare({ ..Layered.default_input, graph: { nodes: [{ width: 1, height: 1 }], edges: [] } }, settings) {
		Err([MissingPinNode(0, 4), InvalidPin(1), DuplicatePin(2)]) => True
		Err(_) => False
		Ok(_) => False
	}
}

## Layer points: one per layer strictly between an edge's ends, in order from
## source to target, also for an edge drawn against the flow. Straight
## routes pass through exactly those points and report no attachments.
expect {
	nodes = List.repeat({ width: 20, height: 10 }, 4)
	# 0 -> 1 -> 2 -> 3 and a long edge 0 -> 3, plus 3 -> 0 closing a cycle.
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 3 }, { from: 3, to: 0 }]
	input = { ..Layered.default_input, graph: { nodes, edges } }
	settings = { ..Layered.default_settings, routing: Straight }
	match Layered.layout(input, settings, Layered.default_run) {
		Ok(result) => {
			long = result.layer_points.get(3) ?? []
			back = result.layer_points.get(4) ?? []
			through = result.layout.routes.map_with_index(
				|route, i| match route {
					Polyline(points) => points.drop_first(1).drop_last(1) == (result.layer_points.get(i) ?? [])
					Line(_, _) => (result.layer_points.get(i) ?? []).is_empty()
					Curves(_) => False
				},
			)
			descending = |points| points.fold_with_index(True, |ok, p, i| ok and (i == 0 or p.y > ((points.get(i - 1) ?? p).y)))
			ascending_back = back.fold_with_index(True, |ok, p, i| ok and (i == 0 or p.y < ((back.get(i - 1) ?? p).y)))
			long.len() == 2
				and back.len() == 2
				and descending(long)
				and ascending_back
				and result.backward_edges == [4]
				and through.all(|ok| ok)
				and result.attachments == []
				and result.layer_points.len() == edges.len()
		}
		Err(_) => False
	}
}

## Straight routing equals preparing then laying out, and the layer points
## are the same as with orthogonal routing: routing never moves them.
expect {
	nodes = [{ width: 30, height: 10 }, { width: 10, height: 20 }, { width: 16, height: 16 }, { width: 8, height: 8 }]
	edges = [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 0, to: 3 }, { from: 2, to: 2 }]
	input = { ..Layered.default_input, graph: { nodes, edges }, edge_labels: [{ edge: 3, width: 12, height: 6, placement: Center }, { edge: 0, width: 4, height: 4, placement: Near(From) }] }
	straight = { ..Layered.default_settings, routing: Straight, direction: Right }
	orthogonal = { ..Layered.default_settings, direction: Right }
	one_call = Layered.layout(input, straight, Layered.default_run)
	staged = match Layered.prepare(input, straight) {
		Ok(prepared) => Ok(Layered.layout_prepared(prepared, Layered.default_run))
		Err(problems) => Err(problems)
	}
	match (one_call, Layered.layout(input, orthogonal, Layered.default_run)) {
		(Ok(a), Ok(b)) => {
			points = a.layer_points.get(3) ?? []
			span = (a.layers.get(3) ?? 0) - (a.layers.get(0) ?? 0)
			# The chain has span + 1 nodes; its middle one is interior point
			# (span + 1) // 2 - 1.
			label_point = points.get((span + 1) // 2 - 1) ?? { x: -1, y: -1 }
			one_call == staged
				and a.layer_points == b.layer_points
				and a.layout.positions == b.layout.positions
				and span >= 2
				and points.len() == span - 1
				and a.label_anchors.get(0) == Ok(label_point)
		}
		_ => False
	}
}

## Routing settings are only checked when edges are routed orthogonally.
expect {
	bad = { ..Route.default_settings, obstacle_gap: -1 }
	input = { ..Layered.default_input, graph: { nodes: [{ width: 1, height: 1 }], edges: [] } }
	orthogonal = match Layered.prepare(input, { ..Layered.default_settings, routing: Orthogonal(bad) }) {
		Err([InvalidRouting(_)]) => True
		_ => False
	}
	straight = match Layered.prepare(input, { ..Layered.default_settings, routing: Straight }) {
		Ok(_) => True
		Err(_) => False
	}
	orthogonal and straight
}

## Average ordering keeps the input order where averages tie and is
## deterministic; both orderings produce complete, index-aligned layouts.
expect {
	nodes = List.repeat({ width: 10, height: 10 }, 6)
	edges = [{ from: 0, to: 3 }, { from: 0, to: 4 }, { from: 1, to: 5 }, { from: 2, to: 3 }, { from: 2, to: 5 }]
	input = { ..Layered.default_input, graph: { nodes, edges } }
	average = { ..Layered.default_settings, ordering: Average, routing: Straight }
	median = { ..Layered.default_settings, routing: Straight }
	match (Layered.layout(input, average, Layered.default_run), Layered.layout(input, median, Layered.default_run)) {
		(Ok(a), Ok(m)) => Layered.layout(input, average, Layered.default_run) == Ok(a) and a.layout.positions.len() == 6 and m.layout.positions.len() == 6 and a.layers == m.layers
		_ => False
	}
}

## An empty graph lays out with either routing.
expect {
	straight = Layered.layout(Layered.default_input, { ..Layered.default_settings, routing: Straight }, Layered.default_run)
	match straight {
		Ok(result) => result.layout.positions == [] and result.layer_points == [] and result.layout.bounds == Geom.empty_bounds
		Err(_) => False
	}
}

## A malformed payload still claims its valid attachment endpoint.
## Invalid references never shadow a valid endpoint or node.
expect {
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 4, height: 4 }, 2), edges: [{ from: 0, to: 1 }] },
		attachments: [
			{ edge: U64.highest, endpoint: From, attachment: Automatic },
			{ edge: 0, endpoint: From, attachment: Fixed({ side: Bottom, offset: 2 }) },
			{ edge: 0, endpoint: To, attachment: Automatic },
			{ edge: 0, endpoint: From, attachment: Automatic },
		],
		boundaries: [{ node: 0, outline: Ellipse }, { node: 2, outline: Rectangle }, { node: 0, outline: Rectangle }],
		non_ranking_edges: [0, 1, 0],
		edge_weights: [{ edge: 0, weight: 0 }],
		min_spans: [{ edge: 0, span: 1 }],
	}
	match Layered.prepare(input, Layered.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [
			InvalidAttachmentEdge(0),
			InvalidAttachmentOffset(1),
			DuplicateAttachment(3),
			InvalidBoundaryNode(1),
			DuplicateBoundary(2),
			MissingNonRankingEdge(1, 1),
			DuplicateNonRankingEdge(2),
			NonRankingEdgeWeight(0, 0),
			NonRankingMinimumSpan(0, 0),
		]
	}
}

## Attachments can alternate ends and owners. Group rules by owner
## index, keep declaration order within each group and skip repeats.
expect {
	graph = { nodes: List.repeat({ width: 1, height: 1 }, 4), edges: [{ from: 1, to: 3 }, { from: 1, to: 0 }, { from: 2, to: 3 }, { from: 2, to: 1 }, { from: 1, to: 2 }] }
	rules = [(2, To), (3, To), (0, To), (4, From), (1, From)].map(|(edge, endpoint)| { edge, endpoint, attachment: Automatic })
	LayeredInternals.attachment_precedences(graph, rules) == [{ before: 2, after: 0 }, { before: 2, after: 1 }]
}

## Check pins in layer order even when supplied in reverse order.
## A gap exactly at the configured minimum is enough.
expect {
	nodes = [{ width: 1, height: 12 }, { width: 2, height: 4 }, { width: 3, height: 6 }, { width: 4, height: 8 }]
	pins = [{ node: 3, x: 50, y: 0 }, { node: 2, x: 60, y: 14 }, { node: 0, x: 60, y: 4 }]
	conflict = |ps| LayeredInternals.pin_geometry_conflict([[0, 1, 2], [3]], nodes, ps, Left, 1, 10)
	!conflict(pins) and conflict(pins.append({ node: 1, x: 60, y: 10 })) and conflict([{ node: 3, x: 51, y: 0 }].concat(pins.drop_first(1)))
}

## Invalid or out-of-bounds hints never hide an earlier finite position.
## Ordering and placement use the last valid entry for each real node.
expect {
	input = { ..Layered.default_input, graph: { nodes: List.repeat({ width: 10, height: 5 }, 4), edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 3 }] } }
	settings = { ..Layered.default_settings, routing: Straight }
	last = [{ node: 1, x: 300, y: 10 }, { node: 2, x: 40, y: 10 }]
	all = [{ node: 1, x: 10, y: 10 }, { node: 8, x: 20, y: 10 }].concat(last).append({ node: 1, x: F64.nan, y: 15 })
	[Reflow, PreserveOrder].all(
		|stability| match Layered.layout(input, settings, { hints: all, stability }) {
			Ok(result) => Layered.layout(input, settings, { hints: last, stability }) == Ok(result)
			Err(_) => False
		},
	)
}

## A forward path accepts every preference. Reversing it starts
## a new run at each conflict. The hard edge 3 → 0 crosses the
## rejected link 1 → 2 and cannot block the preference 2 → 3.
## Both outgoing rules at 4 still apply, in either source order.
expect {
	hard = [{ before: 4, after: 0 }, { before: 2, after: 1 }, { before: 3, after: 0 }, { before: 4, after: 3 }]
	path = [{ before: 0, after: 1 }, { before: 1, after: 2 }, { before: 2, after: 3 }, { before: 3, after: 4 }]
	reverse = path.rev().map(|e| { before: e.after, after: e.before })
	LayeredInternals.compatible_precedences(5, hard, path) == hard.concat([{ before: 0, after: 1 }, { before: 2, after: 3 }])
		and LayeredInternals.compatible_precedences(5, hard.rev(), path) == hard.rev().concat([{ before: 0, after: 1 }, { before: 2, after: 3 }])
		and LayeredInternals.compatible_precedences(5, hard, reverse) == hard.concat(reverse)
}

## A preferred chain can close a cycle through hard rules. Reject only
## the offending link, preserving the order of the other preferences.
expect {
	hard = [{ before: 0, after: 3 }]
	preferred = [{ before: 3, after: 2 }, { before: 2, after: 1 }, { before: 1, after: 0 }, { before: 0, after: 4 }]
	accepted = LayeredInternals.compatible_precedences(5, hard, preferred)
	accepted == hard.concat(preferred.take_first(2)).append({ before: 0, after: 4 }) and
		LayeredInternals.enforce_precedences([[4, 1, 2, 3, 0]], accepted) == [[0, 4, 3, 2, 1]]
}

## Pulling 1 before 0 starts with the next rule, 3 before 1, then
## wraps to 2 before 1. Node 2 is also needed by 0 and appears once.
expect {
	rules = [
		{ before: 2, after: 1 },
		{ before: 1, after: 0 },
		{ before: 3, after: 1 },
		{ before: 2, after: 0 },
		{ before: 6, after: 1 },
		{ before: 4, after: 0 },
		{ before: 5, after: 2 },
	]
	LayeredInternals.enforce_precedences([[0, 1, 2, 3, 4, 5], [6]], rules) == [[3, 5, 2, 1, 4, 0], [6]]
}

## A backward preference expands the search for a later conflict.
## After accepting 3 before 0, the path from 1 through 3 blocks 0 before 1.
expect {
	hard = [{ before: 0, after: 2 }, { before: 1, after: 3 }]
	preferred = [{ before: 3, after: 0 }, { before: 0, after: 1 }]
	LayeredInternals.compatible_precedences(4, hard, preferred) == hard.append({ before: 3, after: 0 })
}

## Attachment rules across layers can cycle without contradicting a
## layer's order. Check each preference against the whole reachable set.
expect {
	hard = [{ before: 0, after: 1 }, { before: 1, after: 0 }, { before: 1, after: 2 }]
	preferred = [{ before: 2, after: 0 }, { before: 0, after: 3 }]
	accepted = LayeredInternals.compatible_precedences(4, hard, preferred)
	accepted == hard.append({ before: 0, after: 3 }) and
		LayeredInternals.enforce_precedences([[3, 0, 2], [1]], accepted) == [[0, 3, 2], [1]]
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
	LayeredInternals.compatible_precedences(7, hard, preferred) == hard.concat([
		{ before: 0, after: 5 },
		{ before: 1, after: 4 },
		{ before: 2, after: 3 },
	])
}

## fuzz regression: isolated nodes have no edge chains to carry their
## hints. Preserve their requested order on either drawing axis.
expect {
	input = { ..Layered.default_input, graph: { nodes: List.repeat({ width: 10, height: 6 }, 3), edges: [] } }
	hints = [2.U64, 0, 1].map_with_index(|node, i| { node, x: i.to_f64() * 50, y: i.to_f64() * 50 })
	[Down, Up, Left, Right].all(
		|direction| match Layered.layout(input, { ..Layered.default_settings, direction, routing: Straight }, { hints, stability: PreserveOrder }) {
			Err(_) => False
			Ok(r) => {
				at = |i| LayeredInternals.cross_coordinate(r.layout.positions.get(i) ?? crash "missing isolated node", direction)
				at(2) < at(0) and at(0) < at(1)
			}
		},
	)
}

## Each crossing reaches the start of the next chain through its
## last member. The final link back would close the entire cycle.
## Check both the full word of chain flags and the vertex search
## when another independent chain needs its own flag.
expect {
	[3.U64, 5, 64, 65].all(
		|count| {
			hard = LayeredInternals.indices_up_to(count).map(|i| { before: i, after: i + count })
			links = LayeredInternals.indices_up_to(count).map(|i| { before: i + count, after: (i + 1) % count })
			LayeredInternals.compatible_precedences(2 * count, hard, links) == hard.concat(links.drop_last(1))
		},
	)
}

## Reaching a later node in the destination chain does not imply
## reaching its predecessor. Only the last preference closes a cycle.
expect {
	hard = [{ before: 0, after: 1 }, { before: 2, after: 3 }, { before: 4, after: 5 }]
	first = [{ before: 1, after: 3 }, { before: 3, after: 5 }]
	prefs = first.concat([{ before: 4, after: 0 }, { before: 5, after: 0 }])
	LayeredInternals.compatible_precedences(6, hard, prefs) == hard.concat(prefs.take_first(3))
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
	LayeredInternals.compatible_precedences(6, hard, preferred) == hard.concat(preferred.take_first(2)).concat(preferred.drop_first(3))
}

## The preference 0 → 2 also raises 1 on the first chain via 2 → 1.
## Forgetting to raise the later member would let 1 → 2 close a cycle.
expect {
	hard = [{ before: 0, after: 1 }, { before: 2, after: 3 }, { before: 2, after: 1 }, { before: 4, after: 5 }]
	prefs = [{ before: 0, after: 2 }, { before: 1, after: 2 }]
	LayeredInternals.compatible_precedences(6, hard, prefs) == hard.append({ before: 0, after: 2 })
}

## After 1 → 2, the only parent of 1 must reach both the new
## successor and the former children. The old 0 → 1 → 130 route
## plus the accepted 130 → 6 blocks the last preference.
expect {
	hard = LayeredInternals.indices_up_to(65).map(|i| { before: 2 * i, after: 2 * i + 1 }).concat([{ before: 1, after: 130 }, { before: 1, after: 131 }, { before: 130, after: 2 }])
	path = [{ before: 1, after: 2 }, { before: 2, after: 130 }, { before: 130, after: 6 }, { before: 6, after: 0 }]
	LayeredInternals.compatible_precedences(132, hard, path) == hard.concat([{ before: 1, after: 2 }, { before: 130, after: 6 }])
}

## After accepting 1 → 2, the first pair reaches the second through
## the former sink 1. Reject 2 → 0 but keep the later 0 → 3.
expect {
	hard = LayeredInternals.indices_up_to(65).map(|i| { before: 2 * i, after: 2 * i + 1 })
	path = [{ before: 1, after: 2 }, { before: 2, after: 0 }, { before: 0, after: 3 }]
	LayeredInternals.compatible_precedences(130, hard, path) == hard.concat([{ before: 1, after: 2 }, { before: 0, after: 3 }])
}

## Interleaving two long chains raises overlapping suffixes until the
## level table retires. Keep checking cycles against the crossing index.
expect {
	hard = LayeredInternals.indices_up_to(254).map(|i| { before: i, after: i + 2 }).append({ before: 256, after: 257 })
	links = LayeredInternals.indices_up_to(255).map(|i| { before: i, after: i + 1 })
	extend = { before: 255, after: 256 }
	prefs = links.append({ before: 255, after: 0 }).append(extend).append({ before: 257, after: 1 })
	LayeredInternals.compatible_precedences(258, hard, prefs) == hard.concat(links).append(extend)
}

## Cross two long chains from the last pair back to the first. A return
## link to an earlier index conflicts, but a later index is safe.
expect {
	chain = |start| LayeredInternals.indices_up_to(319).map(|i| { before: start + i, after: start + i + 1 })
	extra = LayeredInternals.indices_up_to(31).map(|i| { before: 640 + i, after: 671 + i })
	hard = chain(0).concat(chain(320)).concat(extra)
	links = LayeredInternals.indices_up_to(320).map(|i| { before: 319 - i, after: 639 - i })
	safe = { before: 320, after: 1 }
	preferred = links.concat([{ before: 321, after: 0 }, safe])
	LayeredInternals.compatible_precedences(702, hard, preferred) == hard.concat(links).append(safe)
}

## A search along 300 joined pairs meets in the middle. Extending
## the path on both ends must carry the meeting point to the new ends.
expect {
	hard = LayeredInternals.indices_up_to(300).map(|i| { before: 2 * i, after: 2 * i + 1 })
	links = LayeredInternals.indices_up_to(299).map(|i| { before: 2 * i + 1, after: 2 * i + 2 })
	extend = [{ before: 600, after: 0 }, { before: 599, after: 601 }]
	preferred = links.append({ before: 599, after: 0 }).concat(extend).append({ before: 601, after: 600 })
	LayeredInternals.compatible_precedences(602, hard, preferred) == hard.concat(links).concat(extend)
}
