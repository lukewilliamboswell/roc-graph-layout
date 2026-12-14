import EdgeIndex
import LayeredGrid
import NetworkSimplex
import SlotSet

## Internal layer assignment for the layered family. Break cycles by a
## greedy vertex ordering, then minimize weighted edge spans.
##
## Directed rectangular grids with equal positive weights use the least
## optimum when their spans fit the integer distance tables. The general
## network simplex solver breaks ties by edge index. It skips exchanges when every
## edge is already tight and updates cuts on the exchanged path.
## For fractional weights, sum in source order when rounding could
## change the sign of a cut.
LayeredRank :: {}.{

	## Edge indices grouped by one endpoint: the edges of node `v` are
	## `items[offsets[v] ..< offsets[v + 1]]`, in ascending edge index.
	Adjacency : EdgeIndex.Table

	## A binary-heap entry ordered by `key`, then by `item`.
	Entry : { key : I64, item : U64 }

	adjacency : U64, List({ from : U64, to : U64 }), Bool -> Adjacency
	adjacency = EdgeIndex.build

	edges_of : Adjacency, U64 -> List(U64)
	edges_of = EdgeIndex.items

	entry_before : Entry, Entry -> Bool
	entry_before = |a, b| a.key < b.key or (a.key == b.key and a.item < b.item)

	heap_push : List(Entry), Entry -> List(Entry)
	heap_push = |heap, entry| {
		var $h = heap.append(entry)
		var $i = $h.len() - 1
		var $moving = True
		while $moving and $i > 0 {
			parent = ($i - 1) // 2
			child_entry = $h.get($i) ?? entry
			parent_entry = $h.get(parent) ?? entry
			if LayeredRank.entry_before(child_entry, parent_entry) {
				$h = ($h.set($i, parent_entry) ?? []).set(parent, child_entry) ?? []
				$i = parent
			} else {
				$moving = False
			}
		}
		$h
	}

	## Remove the least entry. An empty heap stays empty.
	heap_pop : List(Entry) -> List(Entry)
	heap_pop = |heap| {
		count = heap.len()
		if count <= 1 {
			[]
		} else {
			last = heap.get(count - 1) ?? { key: 0, item: 0 }
			var $h = (heap.set(0, last) ?? []).drop_last(1)
			size = count - 1
			var $i = 0
			var $moving = True
			while $moving {
				left = 2 * $i + 1
				right = left + 1
				current = $h.get($i) ?? last
				smallest = if left < size and LayeredRank.entry_before($h.get(left) ?? last, current) {
					left
				} else {
					$i
				}
				smallest_entry = $h.get(smallest) ?? last
				best = if right < size and LayeredRank.entry_before($h.get(right) ?? last, smallest_entry) {
					right
				} else {
					smallest
				}
				if best == $i {
					$moving = False
				} else {
					best_entry = $h.get(best) ?? last
					$h = ($h.set($i, best_entry) ?? []).set(best, current) ?? []
					$i = best
				}
			}
			$h
		}
	}

	# Bit positions follow the greedy order. Sinks occupy the first
	# n positions, sources the next n. For the remaining vertices
	# use increasing indegree minus outdegree, then source index.
	Priorities : { n : U64, bias : U64, ranks : List(U64), owners : List(U64), slots : U64 }

	# Small degree ranges fit directly into one bit per (score,node)
	# pair. For larger ranges, count only the scores each vertex can
	# attain before it becomes a source or sink. With in and out both
	# positive, 1-out <= score <= in-1. Thus all ranges together
	# need at most two slots per edge, even for stars.
	priorities : { incoming : Adjacency, outgoing : Adjacency, indeg : List(U64), outdeg : List(U64) } -> Priorities
	priorities = |{ incoming, outgoing, indeg, outdeg }| {
		n = indeg.len()
		bias = outdeg.fold(0.U64, |a, b| a.max(b))
		width = bias + indeg.fold(0.U64, |a, b| a.max(b))
		if width <= 64 {
			return { n, bias, ranks: [], owners: [], slots: (2 + width) * n }
		}
		var $ends = List.repeat(0.U64, width)
		for i in 0..<n {
			out = outdeg.get(i) ?? 0
			inn = indeg.get(i) ?? 0
			if out > 0 and inn > 0 {
				for score in (bias + 1 - out)..<(bias + inn) {
					$ends = $ends.set(score, ($ends.get(score) ?? 0) + 1) ?? []
				}
			}
		}
		var $total = 0.U64
		for score in 0..<width {
			count = $ends.get(score) ?? 0
			$ends = $ends.set(score, $total) ?? []
			$total = $total + count
		}
		var $ranks = List.repeat(0.U64, incoming.items.len() * 2)
		var $owners = List.repeat(0.U64, $total)
		for i in 0..<n {
			out = outdeg.get(i) ?? 0
			inn = indeg.get(i) ?? 0
			if out > 0 and inn > 0 {
				center = (outgoing.offsets.get(i + 1) ?? 0) + (incoming.offsets.get(i) ?? 0)
				for score in (bias + 1 - out)..<(bias + inn) {
					at = $ends.get(score) ?? crash "missing score cursor"
					$ends = $ends.set(score, at + 1) ?? []
					$ranks = $ranks.set(center + score - bias, 2 * n + at) ?? []
					$owners = $owners.set(at, i) ?? []
				}
			}
		}
		{ n, bias, ranks: $ranks, owners: $owners, slots: 2 * n + $total }
	}

	priority : Priorities, { node : U64, inn : U64, out : U64, center : U64 } -> U64
	priority = |order, { node, inn, out, center }| {
		if out == 0 {
			node
		}
		else if inn == 0 {
			order.n + node
		}
		else if order.ranks.is_empty() {
			2 * order.n + (order.bias + inn - out) * order.n + node
		}
		else {
			order.ranks.get(center + inn - out) ?? crash "missing score rank"
		}
	}

	## Orient every edge forward along the greedy (Eades-Lin-Smyth) vertex
	## ordering: repeatedly take the lowest-index sink to the right end, else
	## the lowest-index source to the left end, else the lowest-index vertex
	## with the largest outdegree minus indegree to the left end. Edges that
	## point backward in that ordering are reversed. An acyclic graph keeps
	## every edge as given.
	orient : U64, List({ from : U64, to : U64 }) -> { edges : List({ from : U64, to : U64 }), reversed : List(U64), reversed_flags : List(Bool) }
	orient = |node_count, edges| {
		outgoing = LayeredRank.adjacency(node_count, edges, True)
		match EdgeIndex.topological_order(node_count, edges, outgoing) {
			Ok(_) => { edges, reversed: [], reversed_flags: List.repeat(False, edges.len()) }
			Err(Cyclic) => {
				incoming = LayeredRank.adjacency(node_count, edges, False)
				var $outdeg = List.repeat(0, node_count)
				var $indeg = List.repeat(0, node_count)
				for e in edges {
					if e.from != e.to and e.from < node_count and e.to < node_count {
						$outdeg = $outdeg.set(e.from, ($outdeg.get(e.from) ?? 0) + 1) ?? []
						$indeg = $indeg.set(e.to, ($indeg.get(e.to) ?? 0) + 1) ?? []
					}
				}
				order = LayeredRank.priorities({ incoming, outgoing, indeg: $indeg, outdeg: $outdeg })
				{ base, words } = SlotSet.empty(order.slots)
				var $bits = words
				var $active = List.with_capacity(node_count)
				center = |v| (outgoing.offsets.get(v + 1) ?? 0) + (incoming.offsets.get(v) ?? 0)
				for node in 0..<node_count {
					slot = LayeredRank.priority(order, { node, inn: $indeg.get(node) ?? 0, out: $outdeg.get(node) ?? 0, center: center(node) })
					$active = $active.append(slot)
					$bits = SlotSet.toggle($bits, { base, slot })
				}
				var $position = List.repeat(node_count, node_count)
				var $left = 0.U64
				var $right = node_count
				for _ in 0..<node_count {
					slot = SlotSet.first_slot($bits, base)
					v = if slot < 2 * order.n or order.ranks.is_empty() {
						slot % node_count
					} else {
						order.owners.get(slot - 2 * order.n) ?? crash "missing priority owner"
					}
					$bits = SlotSet.toggle($bits, { base, slot })
					if slot < node_count {
						$right = $right - 1
						$position = $position.set(v, $right) ?? []
					} else {
						$position = $position.set(v, $left) ?? []
						$left = $left + 1
					}
					for k in (outgoing.offsets.get(v) ?? 0)..<(outgoing.offsets.get(v + 1) ?? 0) {
						i = outgoing.items.get(k) ?? crash "missing outgoing edge"
						w = (edges.get(i) ?? crash "invalid outgoing edge").to
						if $position.get(w) == Ok(node_count) {
							left_in = ($indeg.get(w) ?? 1) - 1
							$indeg = $indeg.set(w, left_in) ?? []
							old = $active.get(w) ?? crash "missing outgoing neighbor"
							next = LayeredRank.priority(order, { node: w, inn: left_in, out: $outdeg.get(w) ?? 0, center: center(w) })
							if old != next {
								$active = $active.set(w, next) ?? []
								$bits = SlotSet.toggle($bits, { base, slot: old })
								$bits = SlotSet.toggle($bits, { base, slot: next })
							}
						}
					}
					for k in (incoming.offsets.get(v) ?? 0)..<(incoming.offsets.get(v + 1) ?? 0) {
						i = incoming.items.get(k) ?? crash "missing incoming edge"
						u = (edges.get(i) ?? crash "invalid incoming edge").from
						if $position.get(u) == Ok(node_count) {
							left_out = ($outdeg.get(u) ?? 1) - 1
							$outdeg = $outdeg.set(u, left_out) ?? []
							old = $active.get(u) ?? crash "missing incoming neighbor"
							next = LayeredRank.priority(order, { node: u, inn: $indeg.get(u) ?? 0, out: left_out, center: center(u) })
							if old != next {
								$active = $active.set(u, next) ?? []
								$bits = SlotSet.toggle($bits, { base, slot: old })
								$bits = SlotSet.toggle($bits, { base, slot: next })
							}
						}
					}
				}
				position = $position
				var $oriented = List.with_capacity(edges.len())
				var $reversed = []
				var $flags = List.with_capacity(edges.len())
				for i in 0..<edges.len() {
					e = edges.get(i) ?? { from: 0, to: 0 }
					backward = (position.get(e.from) ?? 0) > (position.get(e.to) ?? 0)
					if backward {
						$oriented = $oriented.append({ from: e.to, to: e.from })
						$reversed = $reversed.append(i)
					} else {
						$oriented = $oriented.append(e)
					}
					$flags = $flags.append(backward)
				}
				{ edges: $oriented, reversed: $reversed, reversed_flags: $flags }
			}
		}
	}

	## Longest-path ranks honoring per-edge minimum spans: sources rank 0,
	## every other node the largest predecessor rank plus that edge's span.
	## For cyclic input this is the bounded node-count-pass relaxation the
	## reference definition specifies.
	initial_ranks : U64, List({ from : U64, to : U64 }), List(U64) -> List(U64)
	initial_ranks = |node_count, edges, spans| LayeredRank.longest_paths(node_count, edges, spans, LayeredRank.adjacency(node_count, edges, True))

	longest_paths : U64, List({ from : U64, to : U64 }), List(U64), Adjacency -> List(U64)
	longest_paths = |node_count, edges, spans, outgoing| {
		match EdgeIndex.topological_order(node_count, edges, outgoing) {
			Ok(order) => {
				var $ranks = List.repeat(0, node_count)
				for u in order {
					base = $ranks.get(u) ?? 0
					for i in LayeredRank.edges_of(outgoing, u) {
						e = edges.get(i) ?? { from: 0, to: 0 }
						if e.from != e.to {
							wanted = base + (spans.get(i) ?? 1)
							if wanted > ($ranks.get(e.to) ?? 0) {
								$ranks = $ranks.set(e.to, wanted) ?? []
							}
						}
					}
				}
				$ranks
			}
			Err(Cyclic) => {
				var $ranks = List.repeat(0, node_count)
				for _ in 0..<node_count {
					for i in 0..<edges.len() {
						e = edges.get(i) ?? { from: 0, to: 0 }
						if e.from != e.to and e.from < node_count and e.to < node_count {
							wanted = ($ranks.get(e.from) ?? 0) + (spans.get(i) ?? 1)
							if wanted > ($ranks.get(e.to) ?? 0) {
								$ranks = $ranks.set(e.to, wanted) ?? []
							}
						}
					}
				}
				$ranks
			}
		}
	}

	# If tight edges connect every vertex to one root, the forest
	# never shifts. Prim's rule then selects the unique minimum
	# tree by edge index. Kruskal's rule gives that same tree in
	# a single pass over the edges with no sorting or heaps.
	tight_tree : U64, List({ from : U64, to : U64 }), List(U64), List(I64) -> [Some(List(Bool)), None]
	tight_tree = |count, edges, spans, init| {
		if count == 0 or edges.len() < count - 1 {
			return None
		}
		var $parent = List.repeat(count, count)
		var $size = List.repeat(1.U64, count)
		var $tree = List.repeat(False, edges.len())
		var $components = count
		for i in 0..<edges.len() {
			e = edges.get(i) ?? crash "spanning edge"
			length = (init.get(e.to) ?? 0) - (init.get(e.from) ?? 0)
			minimum = (spans.get(i) ?? 1).to_i64_wrap()
			if length < minimum {
				return None
			}
			if length == minimum and $components > 1 {
				var $a = e.from
				var $b = e.to
				# Shorten both paths by skipping every other link.
				for dir in 0..<2 {
					var $v = if (dir == 0) $a else $b
					while True {
						p = $parent.get($v) ?? count
						if p == count {
							break
						}
						g = $parent.get(p) ?? count
						if g == count {
							$v = p
							break
						}
						$parent = $parent.set($v, g) ?? []
						$v = g
					}
					if dir == 0 {
						$a = $v
					} else {
						$b = $v
					}
				}
				if $a != $b {
					left = $size.get($a) ?? 0
					right = $size.get($b) ?? 0
					small = if (left < right) $a else $b
					big = if (left < right) $b else $a
					$parent = $parent.set(small, big) ?? []
					$size = $size.set(big, left + right) ?? []
					$tree = $tree.set(i, True) ?? []
					$components = $components - 1
				}
			}
		}
		if ($components == 1) Some($tree) else None
	}

	## A spanning forest of tight edges, one tree per weakly connected
	## component, grown from the lowest unvisited node: repeatedly add the
	## incident edge of least slack (lowest index on ties), shifting the
	## partial tree so that edge becomes tight. Every edge must have distinct
	## endpoints inside `0 ..< node_count`.
	tight_forest : U64, List({ from : U64, to : U64 }), List(U64), List(I64) -> { ranks : List(I64), tree : List(Bool) }
	tight_forest = |node_count, edges, spans, init| {
		outgoing = LayeredRank.adjacency(node_count, edges, True)
		LayeredRank.grow_forest(node_count, edges, spans, init, outgoing)
	}

	grow_forest : U64, List({ from : U64, to : U64 }), List(U64), List(I64), Adjacency -> { ranks : List(I64), tree : List(Bool) }
	grow_forest = |node_count, edges, spans, init, outgoing| {
		match LayeredRank.tight_tree(node_count, edges, spans, init) {
			Some(tree) => return { tree, ranks: init }
			None => {}
		}
		incoming = LayeredRank.adjacency(node_count, edges, False)
		span_of = |i| (spans.get(i) ?? 1).to_i64_wrap()
		var $ranks = init
		var $stored = init
		var $joined = List.repeat(False, node_count)
		var $tree = List.repeat(False, edges.len())
		for start in 0..<node_count {
			if !($joined.get(start) ?? True) {
				var $offset = 0
				var $members = []
				# Edges leaving the tree, keyed by slack plus offset; edges
				# entering it, keyed by slack minus offset.
				var $leaving = []
				var $entering = []
				var $next = start
				var $growing = True
				while $growing {
					v = $next
					$joined = $joined.set(v, True) ?? []
					$members = $members.append(v)
					stored_v = ($ranks.get(v) ?? 0) - $offset
					$stored = $stored.set(v, stored_v) ?? []
					for i in LayeredRank.edges_of(outgoing, v) {
						e = edges.get(i) ?? { from: 0, to: 0 }
						if !($joined.get(e.to) ?? True) {
							key = ($ranks.get(e.to) ?? 0) - stored_v - span_of(i)
							$leaving = LayeredRank.heap_push($leaving, { key, item: i })
						}
					}
					for i in LayeredRank.edges_of(incoming, v) {
						e = edges.get(i) ?? { from: 0, to: 0 }
						if !($joined.get(e.from) ?? True) {
							key = stored_v - ($ranks.get(e.from) ?? 0) - span_of(i)
							$entering = LayeredRank.heap_push($entering, { key, item: i })
						}
					}
					# Discard edges whose far end has joined since.
					var $cleaning = True
					while $cleaning {
						match $leaving.get(0) {
							Ok(top) if ($joined.get((edges.get(top.item) ?? { from: 0, to: 0 }).to) ?? False) => {
								$leaving = LayeredRank.heap_pop($leaving)
							}
							_ => {
								$cleaning = False
							}
						}
					}
					$cleaning = True
					while $cleaning {
						match $entering.get(0) {
							Ok(top) if ($joined.get((edges.get(top.item) ?? { from: 0, to: 0 }).from) ?? False) => {
								$entering = LayeredRank.heap_pop($entering)
							}
							_ => {
								$cleaning = False
							}
						}
					}
					choice = match ($leaving.get(0), $entering.get(0)) {
						(Ok(out), Ok(inn)) => {
							out_slack = out.key - $offset
							in_slack = inn.key + $offset
							if out_slack < in_slack or (out_slack == in_slack and out.item < inn.item) {
								Leave(out.item, out_slack)
							} else {
								Enter(inn.item, in_slack)
							}
						}
						(Ok(out), Err(_)) => Leave(out.item, out.key - $offset)
						(Err(_), Ok(inn)) => Enter(inn.item, inn.key + $offset)
						(Err(_), Err(_)) => Done
					}
					match choice {
						Leave(i, slack) => {
							$leaving = LayeredRank.heap_pop($leaving)
							$offset = $offset + slack
							$tree = $tree.set(i, True) ?? []
							$next = (edges.get(i) ?? { from: 0, to: 0 }).to
						}
						Enter(i, slack) => {
							$entering = LayeredRank.heap_pop($entering)
							$offset = $offset - slack
							$tree = $tree.set(i, True) ?? []
							$next = (edges.get(i) ?? { from: 0, to: 0 }).from
						}
						Done => {
							$growing = False
						}
					}
				}
				for m in $members {
					$ranks = $ranks.set(m, ($stored.get(m) ?? 0) + $offset) ?? []
				}
			}
		}
		{ ranks: $ranks, tree: $tree }
	}

	# All cut sums are exact when the total fits in 53 bits of
	# the finest weight unit, even for fractional or tiny weights.
	# The exponent of the absolute sum can only grow. The first
	# sum to exceed that range rounds to at least the next power
	# of two, so testing the final exponent suffices.
	CutScale : { unit : F64, margin : F64 }
	cut_scale : U64, U64, List(F64) -> [Some(CutScale), None]
	cut_scale = |count, m, weights| {
		if weights.is_empty() and m <= (1.U64).shl_wrap(52) {
			return Some({ unit: 1, margin: 0 })
		}
		var $finest = 2047.U64
		var $total = 0.F64
		for i in 0..<m {
			w = (weights.get(i) ?? 1).abs()
			$total = $total + w
			if w != 0 {
				bits = w.to_bits()
				# A subnormal uses the same unit as the smallest
				# normal. A normal has an implicit bit at position 52.
				exponent = bits.shr_zf_wrap(52).max(1)
				$finest = $finest.min(exponent + bits.count_trailing_zero_bits().to_u64().min(52))
			}
		}
		if $total.to_bits().shr_zf_wrap(52) <= $finest and F64.is_finite($total) {
			return Some({ unit: 1, margin: 0 })
		}

		# In roughly 2^50 units the absolute total stays below 2^52,
		# so subtree sums and exchange updates use exact integers.
		# A non-exact total is at least 2^53 subnormal steps, so
		# rounding its unit leaves at least eight steps. Keep room
		# for rounding in both the original and scaled sums.
		if m + count > (1.U64).shl_wrap(40) or $total > F64.highest / 2 {
			return None
		}
		# Rounding the division and truncating loses less than two
		# units per edge. NetworkSimplex's rounding bound contributes
		# at most (5m + 2n + 4) * 2.3e-16 * 2^51 units. Check every
		# sign within their combined margin in source order.
		Some({ unit: $total / (1.U64).shl_wrap(50).to_f64(), margin: 8 * (m + count + 1).to_f64() })
	}

	# Store a tree edge and its cut at the child. Reversing a path
	# moves each link to its former parent and flips its direction.
	# Root links use the vertex and edge counts as sentinels.
	# A folded link can contain edges in both directions. Store
	# the minimum source index in each direction. "other" is
	# U32.highest if no edge opposes the representative.
	Link : { up : U64, edge : U64, outgoing : Bool, cut : F64, other : U32 }

	## Root the forest once. The cut value of each tree edge is the net
	## incoming weight of its head side. Sum from leaves to roots, negating
	## a subtree's total when its parent edge points out of it.
	initial_cuts : U64, List({ from : U64, to : U64 }), List(Bool), Adjacency, Adjacency, List(F64), CutScale -> { parent : List(Link), component : List(U64), pending : List(U64), first : U64 }
	initial_cuts = |count, edges, tree, outgoing, incoming, weights, scale| {
		m = edges.len()
		var $net = List.repeat(0.F64, count)
		for i in 0..<m {
			e = edges.get(i) ?? crash "edge index"
			weight = weights.get(i) ?? 1
			w = if (scale.margin == 0) weight else (weight / scale.unit).to_i64_wrap().to_f64()
			$net = $net.set(e.to, ($net.get(e.to) ?? 0) + w) ?? []
			$net = $net.set(e.from, ($net.get(e.from) ?? 0) - w) ?? []
		}
		var $component = List.repeat(count, count)
		var $parent = List.repeat({ up: count, edge: m, other: U32.highest, outgoing: False, cut: 0.F64 }, count)
		var $order = List.with_capacity(count)
		var $cursor = 0
		for start in 0..<count {
			if ($component.get(start) ?? count) == count {
				$component = $component.set(start, start) ?? []
				$order = $order.append(start)
				while $cursor < $order.len() {
					v = $order.get($cursor) ?? crash "forest queue"
					$cursor = $cursor + 1
					for dir in 0..<2 {
						for i in LayeredRank.edges_of(
							if dir == 0 {
								outgoing
							} else {
								incoming
							},
							v,
						) {
							if (tree.get(i) ?? False) and i != ($parent.get(v) ?? crash "forest vertex").edge {
								e = edges.get(i) ?? crash "forest edge"
								w = if e.from == v {
									e.to
								} else {
									e.from
								}
								$component = $component.set(w, start) ?? []
								$parent = $parent.set(w, { up: v, edge: i, other: U32.highest, outgoing: e.from == w, cut: 0 }) ?? []
								$order = $order.append(w)
							}
						}
					}
				}
			}
		}
		{ base: first, words } = SlotSet.empty(m)
		var $pending = words
		for j in 0..<count {
			v = $order.get(count - 1 - j) ?? crash "reverse forest order"
			link = $parent.get(v) ?? crash "tree link"
			if link.edge != m {
				i = link.edge
				p = link.up
				sum = $net.get(v) ?? 0
				$net = $net.set(p, ($net.get(p) ?? 0) + sum) ?? []
				cut = if link.outgoing {
					0 - sum
				} else {
					sum
				}
				$parent = $parent.set(v, { ..link, cut }) ?? []
				if cut < scale.margin {
					$pending = SlotSet.insert($pending, first, i)
				}
			}
		}
		{ parent: $parent, component: $component, pending: $pending, first }
	}

	# Check nearby ancestors before writing traversal marks. Keeping
	# a fixed number of indices in locals avoids a second work list.
	# The first match on the right climb is the lowest common ancestor.
	# Roots and hidden midpoints lead outside the node range. If the
	# climbs do not meet here, run the full search from both starts.
	short_ancestor : List(Link), U64, U64 -> U64
	short_ancestor = |parent, left, right| {
		n = parent.len()
		up = |v| match parent.get(v) {
			Ok(link) => link.up
			Err(_) => n
		}
		a = up(left)
		b = up(a)
		c = up(b)
		d = up(c)
		e = up(d)
		f = up(e)
		var $v = right
		for _ in 0..<7 {
			if $v == left or $v == a or $v == b or $v == c or $v == d or $v == e or $v == f {
				return $v
			}
			$v = up($v)
			if $v >= n {
				break
			}
		}
		n
	}

	# Walk up alternating branches until they meet. A short cycle
	# costs just its path length, even deep in a tree.
	ancestor : List(Link), U64, U64, List(U64), U64 -> { meet : U64, resume : U64, seen : List(U64) }
	ancestor = |parent, left, right, seen, stamp| {
		var $seen = seen
		var $a = left
		var $b = right
		var $meet = parent.len()
		while $meet == parent.len() {
			v = $a
			$a = $b
			if v < parent.len() {
				if ($seen.get(v) ?? 0) == stamp {
					$meet = v
				} else {
					$b = (parent.get(v) ?? crash "ancestor link").up
					# Ask the caller to split a compressed run here.
					if $b > parent.len() {
						$meet = parent.len() + 1 + v
					} else {
						$seen = $seen.set(v, stamp) ?? []
					}
				}
			} else {
				$b = parent.len()
			}
		}
		{ meet: $meet, resume: $a, seen: $seen }
	}

	Side : { seen : List(U64), queue : List(U64), start : U64, end : U64, small_head : Bool, inside : U64 }

	cut_side : List({ from : U64, to : U64 }), List(Bool), U64, Adjacency, Adjacency, List(U64), List(U64), U64 -> Side
	cut_side = |edges, tree, out, outgoing, incoming, seen, queue, first_stamp| {
		count = seen.len()
		var $seen = seen
		var $queue = queue
		leaving = edges.get(out) ?? crash "leaving edge"
		# Grow both sides one node at a time, stopping as soon as one
		# is complete. The queues grow from opposite ends and cannot
		# overlap because deleting a tree edge separates its endpoints.
		head = first_stamp
		tail = head + 1
		$seen = ($seen.set(leaving.to, head) ?? []).set(leaving.from, tail) ?? []
		$queue = ($queue.set(0, leaving.to) ?? []).set(count - 1, leaving.from) ?? []
		var $heads = 1
		var $tails = 1
		var $cursor = 0
		while $cursor < $heads and $cursor < $tails {
			for dir in 0..<2 {
				stamp = if dir == 0 {
					head
				} else {
					tail
				}
				v = $queue.get(
					if dir == 0 {
						$cursor
					} else {
						count - 1 - $cursor
					},
				) ?? crash "side queue"
				for pass in 0..<2 {
					for i in LayeredRank.edges_of(
						if pass == 0 {
							outgoing
						} else {
							incoming
						},
						v,
					) {
						if i != out and (tree.get(i) ?? False) {
							e = edges.get(i) ?? crash "tree edge"
							w = if e.from == v {
								e.to
							} else {
								e.from
							}
							if ($seen.get(w) ?? 0) != stamp {
								$seen = $seen.set(w, stamp) ?? []
								if dir == 0 {
									$queue = $queue.set($heads, w) ?? []
									$heads = $heads + 1
								} else {
									$queue = $queue.set(count - 1 - $tails, w) ?? []
									$tails = $tails + 1
								}
							}
						}
					}
				}
			}
			$cursor = $cursor + 1
		}
		small_head = $heads == $cursor
		inside = if small_head {
			head
		} else {
			tail
		}
		start = if small_head {
			0
		} else {
			count - $cursor
		}
		{ seen: $seen, queue: $queue, start, end: start + $cursor, small_head, inside }
	}

	ScanWork : { seen : List(U64), queue : List(U64), ranks : List(I64), offset : List(I64) }

	# When a cut is too wide to index within the linear storage
	# budget, find the crossing edge by visiting the smaller side.
	scan_cut : List({ from : U64, to : U64 }), List(U64), List(Bool), U64, Adjacency, Adjacency, U64, ScanWork, U64 -> { best : Entry, work : ScanWork }
	scan_cut = |edges, spans, tree, out, outgoing, incoming, root, work, first_stamp| {
		{ seen, queue, ranks, offset } = work
		m = edges.len()
		var $ranks = ranks
		var $offset = offset
		{ seen: marked, queue: sites, small_head, inside, start, end } = LayeredRank.cut_side(edges, tree, out, outgoing, incoming, seen, queue, first_stamp)
		candidates = if small_head {
			outgoing
		} else {
			incoming
		}
		var $best = { key: 0.I64, item: m }
		for k in start..<end {
			v = sites.get(k) ?? crash "cut member"
			for i in LayeredRank.edges_of(candidates, v) {
				e = edges.get(i) ?? crash "incident edge"
				w = if small_head {
					e.to
				} else {
					e.from
				}
				if (marked.get(w) ?? 0) != inside {
					key = ($ranks.get(e.to) ?? 0) - ($ranks.get(e.from) ?? 0) - (spans.get(i) ?? 1).to_i64_wrap()
					if $best.item == m or LayeredRank.entry_before({ key, item: i }, $best) {
						$best = { key, item: i }
					}
				}
			}
		}

		if $best.item != m {
			# Moving the tail by -slack is equivalent to shifting
			# the head by slack plus a component-wide offset.
			if $best.key != 0 {
				shift = if small_head {
					$best.key
				} else {
					0 - $best.key
				}
				if !small_head {
					$offset = $offset.set(root, ($offset.get(root) ?? 0) + $best.key) ?? []
				}
				for k in start..<end {
					v = sites.get(k) ?? crash "rank shift"
					$ranks = $ranks.set(v, ($ranks.get(v) ?? 0) + shift) ?? []
				}
			}
		}
		{ best: $best, work: { seen: marked, queue: sites, ranks: $ranks, offset: $offset } }
	}

	# A tight tree is determined by its root rank and edge spans.
	# Reconstruct ranks once when done or switching to cut scans.
	tree_ranks : U64, List(U64), List(Link), List(I64) -> List(I64)
	tree_ranks = |count, spans, parent, roots| {
		var $ranks = roots
		var $known = List.repeat(False, count)
		var $path = List.with_capacity(count)
		for start in 0..<count {
			var $v = start
			while !($known.get($v) ?? False) {
				$known = $known.set($v, True) ?? []
				link = parent.get($v) ?? crash "rank link"
				if link.up < count {
					$path = $path.append($v)
					$v = link.up
				}
			}
			while !$path.is_empty() {
				next = $path.last() ?? crash "rank path"
				$path = $path.drop_last(1)
				link = parent.get(next) ?? crash "parent link"
				span = (spans.get(link.edge) ?? 1).to_i64_wrap()
				shift = if link.outgoing {
					0 - span
				} else {
					span
				}
				$ranks = $ranks.set(next, ($ranks.get($v) ?? 0) + shift) ?? []
				$v = next
			}
		}
		$ranks
	}

	Crossing : { edge : U64, forward : Bool, next : U64 }

	# Build one linked list of signed crossings per tree edge. A
	# non-tree edge crosses exactly the cuts on its unique tree path.
	# Use one-based links with zero for the end of the list.
	crossings : List({ from : U64, to : U64 }), List(U64), List(I64), List(Bool), List(Link), U64 -> { rows : List(U64), entries : List(Crossing), slack : List(I64) }
	crossings = |edges, spans, init_ranks, init_tree, parent, budget| {
		m = edges.len()
		var $seen = List.repeat(0.U64, parent.len())
		var $rows = List.repeat(0.U64, m)
		var $entries = List.with_capacity(3 * m)
		var $slack = List.repeat(0.I64, m)
		for j in 0..<m {
			e = edges.get(j) ?? crash "crossing edge"
			if !(init_tree.get(j) ?? False) {
				$slack = $slack.set(j, (init_ranks.get(e.to) ?? 0) - (init_ranks.get(e.from) ?? 0) - (spans.get(j) ?? 1).to_i64_wrap()) ?? []
				{ meet, seen, resume: _ } = LayeredRank.ancestor(parent, e.from, e.to, $seen, j + 1)
				$seen = seen
				for dir in 0..<2 {
					var $at = if dir == 0 {
						e.from
					} else {
						e.to
					}
					while $at != meet {
						link = parent.get($at) ?? crash "parent"
						i = link.edge
						forward = link.outgoing == (dir == 0)
						$entries = $entries.append({ edge: j, forward, next: $rows.get(i) ?? 0 })
						$rows = $rows.set(i, $entries.len()) ?? []
						$at = link.up
					}
				}
			}

			if $entries.len() > budget {
				return { rows: [], entries: [], slack: [] }
			}
		}
		{ rows: $rows, entries: $entries, slack: $slack }
	}

	# The pivot row is already marked. For each other affected row,
	# a fresh stamp distinguishes shared entries (which cancel) from
	# entries in just the pivot. The leaving edge is new in this row.
	merge_cut : List(Crossing), List(U64), U64, U64, U64, U64, Bool -> { entries : List(Crossing), marks : List(U64), first : U64 }
	merge_cut = |entries, marks, stamp, row, other, out, forward| {
		var $entries = entries
		var $marks = marks
		$entries = $entries.append({ edge: out, forward, next: 0 })
		var $combined = $entries.len()
		var $old = other
		while $old != 0 {
			member = $entries.get($old - 1) ?? crash "other member"
			if ($marks.get(member.edge) ?? 0) != 0 {
				$marks = $marks.set(member.edge, stamp) ?? []
			} else {
				$entries = $entries.append({ ..member, next: $combined })
				$combined = $entries.len()
			}
			$old = member.next
		}
		var $entry = row
		while $entry != 0 {
			member = $entries.get($entry - 1) ?? crash "crossing member"
			if ($marks.get(member.edge) ?? 0) != stamp {
				$entries = $entries.append({ ..member, forward: member.forward == forward, next: $combined })
				$combined = $entries.len()
			}
			$entry = member.next
		}

		{ entries: $entries, marks: $marks, first: $combined }
	}

	# Each crossing has one endpoint on the smaller side. If that
	# side contains the head, outgoing edges have negative weight.
	# Otherwise incoming edges have negative weight.
	crossing_slots : List({ from : U64, to : U64 }), Adjacency, Adjacency, Side, List(U64), U64 -> List(U64)
	crossing_slots = |edges, outgoing, incoming, side, words, base| {
		var $words = words
		for k in side.start..<side.end {
			v = side.queue.get(k) ?? crash "cut vertex"
			for forward in [True, False] {
				adj = if (forward) outgoing else incoming
				for i in LayeredRank.edges_of(adj, v) {
					e = edges.get(i) ?? crash "incident edge"
					w = if (forward) e.to else e.from
					if (side.seen.get(w) ?? 0) != side.inside {
						slot = 2 * i + (if (forward == side.small_head) 1 else 0)
						$words = SlotSet.toggle($words, { base, slot })
					}
				}
			}
		}
		$words
	}

	# Sum the crossing edges in original edge order. The low bit
	# distinguishes outgoing weights, which the reference subtracts.
	# Drain the set before returning to reuse it for the next cut.
	source_cut : List(F64), List(U64), U64 -> { negative : Bool, words : List(U64) }
	source_cut = |weights, words, base| {
		var $words = words
		var $value = 0.F64
		while ($words.first() ?? 0) != 0 {
			slot = SlotSet.first_slot($words, base)
			weight = weights.get(slot // 2) ?? 1
			$value = if (slot % 2 == 0) $value + weight else $value - weight
			$words = SlotSet.toggle($words, { base, slot })
		}
		{ negative: $value < 0, words: $words }
	}

	Dual : { edges : List({ from : U64, to : U64 }), nodes : List(Branch) }

	# Try the cyclic order right, down, left, up at each vertex.
	# Among larger neighbours the nearer index lies to the right,
	# and among smaller neighbours it lies to the left. This accepts
	# row-major meshes even when other components interleave their
	# indices. A lone neighbour can use either slot in its pair.
	# Each directed half-edge leads to the next around its face.
	index_slots : U64, List({ from : U64, to : U64 }) -> List(U64)
	index_slots = |count, edges| {
		m = edges.len()
		end = 2 * m
		# Even half-edges follow the input direction. The low bit
		# switches to the other endpoint of the same edge.
		var $slots = List.repeat(end, 4 * count)
		for i in 0..<m {
			e = edges.get(i) ?? crash "mesh edge"
			low = e.from.min(e.to)
			high = e.from.max(e.to)
			gap = high - low
			fwd = 2 * i + (if (e.from == low) 0 else 1)
			for side in 0..<2 {
				near = if (side == 0) 4 * low else 4 * high + 2
				half = fwd.bitwise_xor(side)
				# Adjacent indices always take the near slot. Place
				# longer edges in the far slot until a second arrives.
				slot = if (gap == 1) near else near + 1
				prev = $slots.get(slot) ?? end
				if prev == end {
					$slots = $slots.set(slot, half) ?? []
				} else {
					if gap == 1 or $slots.get(near) != Ok(end) {
						return []
					}
					old = edges.get(prev // 2) ?? crash "mesh neighbour"
					distance = old.from.max(old.to) - old.from.min(old.to)
					if gap == distance {
						return []
					}
					if gap < distance {
						$slots = $slots.set(near, half) ?? []
					} else {
						$slots = ($slots.set(near, prev) ?? []).set(slot, half) ?? []
					}
				}
			}
		}
		$slots
	}

	# Numbering can hide both axes of a rectangular grid. From one
	# corner the distances are x + y. From the nearest other corner
	# they are width - 1 - x + y, with the shorter axis called x.
	# The two changes along a step identify its direction. Other
	# shapes can still use this order if the faces pass the forest
	# check. A collision leaves the ordinary cut search in place.
	corner_slots : U64, List({ from : U64, to : U64 }), Adjacency, Adjacency -> List(U64)
	corner_slots = |count, edges, outgoing, incoming| {
		row_size = |offsets, v| (offsets.get(v + 1) ?? crash "row end") - (offsets.get(v) ?? crash "row start")
		degree = |v| row_size(outgoing.offsets, v) + row_size(incoming.offsets, v)
		var $first = count
		for v in 0..<count {
			d = degree(v)
			if d == 1 or d > 4 {
				return []
			}
			if d == 2 and $first == count {
				$first = v
			}
		}
		if $first == count {
			return []
		}
		# Each component needs just two traversals, regardless of
		# how many degree-two vertices it contains.
		var $dist = List.repeat(count, 2 * count)
		var $queue = List.with_capacity(count)
		for corner in $first..<count {
			if $dist.get(corner) == Ok(count) and degree(corner) == 2 {
				var $start = corner
				for offset in [0.U64, count] {
					$dist = $dist.set(offset + $start, 0) ?? []
					$queue = $queue.append($start)
					var $nearest = count
					var $head = 0.U64
					while $head < $queue.len() {
						v = $queue.get($head) ?? crash "corner queue"
						$head = $head + 1
						if $nearest == count and v != $start and degree(v) == 2 {
							$nearest = v
						}
						next = ($dist.get(offset + v) ?? crash "queued vertex") + 1
						for side in 0..<2 {
							adj = if (side == 0) outgoing else incoming
							for at in (adj.offsets.get(v) ?? crash "row start")..<(adj.offsets.get(v + 1) ?? crash "row end") {
								e = edges.get(adj.items.get(at) ?? crash "incident index") ?? crash "incident edge"
								w = if (side == 0) e.to else e.from
								if $dist.get(offset + w) == Ok(count) {
									$dist = $dist.set(offset + w, next) ?? []
									$queue = $queue.append(w)
								}
							}
						}
					}
					if $nearest == count {
						return []
					}
					$start = $nearest
					$queue = $queue.drop_last($queue.len())
				}
			}
		}
		end = 2 * edges.len()
		var $slots = List.repeat(end, 4 * count)
		for i in 0..<edges.len() {
			e = edges.get(i) ?? crash "mesh edge"
			a = $dist.get(e.from) ?? count
			b = $dist.get(e.to) ?? count
			c = $dist.get(count + e.from) ?? count
			d = $dist.get(count + e.to) ?? count
			if a == b or c == d {
				return []
			}
			dir = if a < b {
				if (c > d) 0.U64 else 1
			} else {
				if (c < d) 2 else 3
			}
			from = 4 * e.from + dir
			to = 4 * e.to + dir.bitwise_xor(2)
			if $slots.get(from) != Ok(end) or $slots.get(to) != Ok(end) {
				return []
			}
			$slots = ($slots.set(from, 2 * i) ?? []).set(to, 2 * i + 1) ?? []
		}
		$slots
	}

	# A step into the next row can reach the same column or either
	# adjacent column. The three index gaps therefore differ by at
	# most two. Allow one longer step size for edges around the outside.
	# Reject other patterns before allocating the larger slot table.
	diagonal_slots : U64, List({ from : U64, to : U64 }) -> List(U64)
	diagonal_slots = |count, edges| {
		var $shortest = count
		var $longest = 0.U64
		var $second = 0.U64
		for e in edges {
			gap = e.from.max(e.to) - e.from.min(e.to)
			if gap > 1 {
				$shortest = $shortest.min(gap)
				if gap > $longest {
					$second = $longest
					$longest = gap
				} else if gap < $longest {
					$second = $second.max(gap)
				}
				if $second > $shortest + 2 {
					return []
				}
			}
		}
		# Walk right, down-right, down, down-left, then around
		# the other side. If the stride is ambiguous, try the
		# smaller one. The face check still has to certify the order.
		stride = if ($longest == $shortest + 2 or $second == $shortest + 2) $shortest + 1 else $shortest
		end = 2 * edges.len()
		var $slots = List.repeat(end, 8 * count)
		for i in 0..<edges.len() {
			e = edges.get(i) ?? crash "mesh edge"
			low = e.from.min(e.to)
			high = e.from.max(e.to)
			gap = high - low
			dir = if (gap == 1) 0.U64 else if (gap == stride + 1) 1 else if (gap == stride) 2 else 3
			from = 8 * low + dir
			to = 8 * high + dir + 4
			if $slots.get(from) != Ok(end) or $slots.get(to) != Ok(end) {
				return []
			}
			half = 2 * i + (if (e.from == low) 0 else 1)
			$slots = ($slots.set(from, half) ?? []).set(to, half.bitwise_xor(1)) ?? []
		}
		$slots
	}

	dual_tree : U64, List({ from : U64, to : U64 }), List(U64), List(I64), List(Bool), Adjacency, Adjacency -> Dual
	dual_tree = |count, edges, spans, ranks, tree, outgoing, incoming| {
		empty = { edges: [], nodes: [] }
		m = edges.len()
		# A planar mesh without parallel edges has fewer than three
		# edges per vertex on average, counting each edge once.
		if m == 0 or m > 3 * count {
			return empty
		}
		# A tight tree bounds each slack by the sum of all spans.
		# In radix m the low digit holds the edge index. Compare
		# (slack, index) pairs with one signed minimum. The largest
		# integer denotes a missing edge. Fall back to explicit
		# cuts if a packed value could reach that sentinel.
		var $limit = I64.highest.to_u64_wrap() // m
		for i in 0..<m {
			span = spans.get(i) ?? 1
			if span >= $limit {
				return empty
			}
			$limit = $limit - span
		}
		if m <= 2 * count {
			indexed = LayeredRank.check_faces(count, edges, spans, ranks, tree, ByIndex)
			if !indexed.edges.is_empty() {
				return indexed
			}
			corners = LayeredRank.check_faces(count, edges, spans, ranks, tree, ByCorners({ outgoing, incoming }))
			if !corners.edges.is_empty() {
				return corners
			}
		}
		LayeredRank.check_faces(count, edges, spans, ranks, tree, WithDiagonals)
	}

	check_faces : U64, List({ from : U64, to : U64 }), List(U64), List(I64), List(Bool), [ByIndex, ByCorners({ outgoing : Adjacency, incoming : Adjacency }), WithDiagonals] -> Dual
	check_faces = |count, edges, spans, ranks, tree, order| {
		empty = { edges: [], nodes: [] }
		(slots, width) = match order {
			ByIndex => (LayeredRank.index_slots(count, edges), 4.U64)
			ByCorners(rows) => (LayeredRank.corner_slots(count, edges, rows.outgoing, rows.incoming), 4)
			WithDiagonals => (LayeredRank.diagonal_slots(count, edges), 8)
		}
		if slots.is_empty() {
			return empty
		}
		m = edges.len()
		end = 2 * m
		var $next = List.repeat(end, end)
		for v in 0..<count {
			var $first = end
			var $prev = end
			for j in 0..<width {
				half = slots.get(width * v + j) ?? end
				if half < end {
					if $prev == end {
						$first = half
					} else {
						$next = $next.set($prev, half) ?? []
					}
					$prev = half.bitwise_xor(1)
				}
			}
			if $prev < end {
				$next = $next.set($prev, $first) ?? []
			}
		}

		var $face = List.repeat(end, end)
		var $starts = List.with_capacity(count)
		for start in 0..<end {
			if $face.get(start) == Ok(end) {
				var $at = start
				while $face.get($at) == Ok(end) {
					$face = $face.set($at, $starts.len()) ?? []
					$at = $next.get($at) ?? crash "face successor"
				}
				$starts = $starts.append(start)
			}
		}

		# Certify the embedding by checking that the non-tree edges
		# form a forest on the faces. Its incidence matrix has full
		# column rank, so the face circulations span the cycle space.
		# A nonplanar order would leave a cycle in this forest.
		# Each original component has its own outside face. Bridges
		# touch the same face on both sides and need no dual link.
		faces = $starts.len()
		var $parent = List.repeat(m, faces)
		var $queue = List.with_capacity(faces)
		var $cursor = 0.U64
		for root in 0..<faces {
			if $parent.get(root) == Ok(m) {
				$queue = $queue.append(root)
				while $cursor < $queue.len() {
					here = $queue.get($cursor) ?? crash "dual queue"
					$cursor = $cursor + 1
					start = $starts.get(here) ?? crash "face start"
					var $half = start
					var $more = True
					while $more {
						i = $half // 2
						if !(tree.get(i) ?? False) and $parent.get(here) != Ok(i) {
							other = $face.get($half.bitwise_xor(1)) ?? crash "adjacent face"
							if other == root or $parent.get(other) != Ok(m) {
								return empty
							}
							$parent = $parent.set(other, i) ?? []
							$queue = $queue.append(other)
						}
						$half = $next.get($half) ?? crash "face successor"
						$more = $half != start
					}
				}
			}
		}
		var $dual = List.with_capacity(m)
		missing = I64.highest
		nil = { left: 0.U64, right: 0.U64, parent: 0.U64, forward: False, reverse: False, delta: 0.I64, along: missing, against: missing, gap: missing }
		var $nodes = List.repeat(nil, 1 + faces)
		for i in 0..<m {
			from = 1 + ($face.get(2 * i) ?? 0)
			to = 1 + ($face.get(2 * i + 1) ?? 0)
			$dual = $dual.append({ from, to })
			if !(tree.get(i) ?? False) {
				e = edges.get(i) ?? crash "original edge"
				key = (ranks.get(e.to) ?? 0) - (ranks.get(e.from) ?? 0) - (spans.get(i) ?? 1).to_i64_wrap()
				forward = $parent.get(to - 1) == Ok(i)
				node = { ..nil, forward, gap: key * m.to_i64_wrap() + i.to_i64_wrap(), parent: if (forward) from else to }
				$nodes = $nodes.set(if (forward) to else from, node) ?? []
			}
		}
		{ edges: $dual, nodes: $nodes }
	}

	# The link-cut tree finds a crossing and updates its whole path
	# in amortized logarithmic time per exchange. The number of
	# exchanges and the primal path lengths still depend on the graph.
	# Use one node per face. Store the edge to the neighbouring
	# path segment in the child, outside its own pair of minima.
	# For a left child this edge follows the segment, for a right
	# child it precedes it. A path root carries the edge from its
	# path parent if any. Slot zero denotes an empty subtree.
	# The gap and each minimum retain the source index to settle
	# ties independently of path order and rotations.
	Branch : { left : U64, right : U64, parent : U64, forward : Bool, reverse : Bool, delta : I64, along : I64, against : I64, gap : I64 }

	pull : List(Branch), Branch -> Branch
	pull = |nodes, node| {
		l = nodes.get(node.left) ?? crash "left subtree"
		r = nodes.get(node.right) ?? crash "right subtree"
		along = l.along.min(r.along)
		against = l.against.min(r.against)
		with_left = if l.forward {
			{ along: along.min(l.gap), against }
		} else {
			{ along, against: against.min(l.gap) }
		}
		if r.forward {
			{ ..node, along: with_left.along.min(r.gap), against: with_left.against }
		} else {
			{ ..node, along: with_left.along, against: with_left.against.min(r.gap) }
		}
	}

	# Reverse before applying a lazy offset. Descendants have
	# not yet seen either change, so reversing negates the
	# outstanding offset and swaps the two minima. Offsets use the
	# same units as packed gaps. Every shift is a multiple of the
	# edge count and leaves the index intact. A leaf has no
	# descendants that could still need an offset.
	adjust : Branch, Bool, I64 -> Branch
	adjust = |node, reverse, delta| {
		base = if reverse {
			{ ..node, left: node.right, right: node.left, along: node.against, against: node.along, forward: !node.forward, reverse: !node.reverse, delta: 0 - node.delta }
		} else node
		if delta == 0 {
			base
		} else {
			along = base.along
			against = base.against
			gap = base.gap
			key = if (gap == I64.highest) gap else if (base.forward) gap + delta else gap - delta
			next_along = if (along == I64.highest) along else along + delta
			next_against = if (against == I64.highest) against else against - delta
			{ ..base, delta: if (base.left == 0 and base.right == 0) 0 else base.delta + delta, gap: key, along: next_along, against: next_against }
		}
	}

	push_child : List(Branch), U64, Branch -> List(Branch)
	push_child = |nodes, child, parent| {
		if child == 0 {
			return nodes
		}
		v = nodes.get(child) ?? crash "deferred child"
		nodes.set(child, LayeredRank.adjust(v, parent.reverse, parent.delta)) ?? []
	}

	# A path root has no parent inside its splay tree. Its
	# parent link leads to the next path towards the root.
	# Return the promoted node separately. Both callers change
	# its children before writing it back at i.
	splay : List(Branch), U64 -> { nodes : List(Branch), root : Branch }
	splay = |nodes, i| {
		var $nodes = nodes

		# Promote i two levels at a time. Its subtree has the old
		# grandparent's exact path order, so it inherits both minima.
		# Only the descending nodes need fresh minima. Their parent
		# still points at the old path until its own turn to descend.
		var $old = i
		var $x = $nodes.get(i) ?? crash "promoted face"
		while True {
			j = $x.parent
			parent = $nodes.get(j) ?? crash "parent"
			if parent.left != $old and parent.right != $old {
				# A root reached without rotating may still carry
				# changes for its children.
				if $x.reverse or $x.delta != 0 {
					$nodes = LayeredRank.push_child($nodes, $x.left, $x)
					$nodes = LayeredRank.push_child($nodes, $x.right, $x)
				}
				$x = { ..$x, reverse: False, delta: 0 }
				break
			}
			k = parent.parent
			grand = $nodes.get(k) ?? crash "grandparent"
			twice = grand.left == j or grand.right == j
			# Push only through this pair of rotations. An offset
			# above them still applies to the same whole subtree.
			# A reversal above them would mirror both turns,
			# preserving whether they have the same direction.
			# Leave both changes pending until reaching the ancestor.
			var $y = parent
			if twice and (grand.reverse or grand.delta != 0) {
				child = if (grand.left == j) grand.right else grand.left
				$nodes = LayeredRank.push_child($nodes, child, grand)
				$y = LayeredRank.adjust(parent, grand.reverse, grand.delta)
			}
			if $y.reverse or $y.delta != 0 {
				child = if ($y.left == $old) $y.right else $y.left
				$nodes = LayeredRank.push_child($nodes, child, $y)
				$x = LayeredRank.adjust($x, $y.reverse, $y.delta)
			}
			if $x.reverse or $x.delta != 0 {
				$nodes = LayeredRank.push_child($nodes, $x.left, $x)
				$nodes = LayeredRank.push_child($nodes, $x.right, $x)
			}
			x = { ..$x, reverse: False, delta: 0 }
			y = { ..$y, reverse: False, delta: 0 }
			z = if (twice) { ..grand, reverse: False, delta: 0 } else y
			right = y.right == $old
			b = if (right) x.left else x.right
			# The edge before a moving subtree and the edge after it
			# stay in the same path order, so swap their owners.
			inner = $nodes.get(b) ?? crash "inner path"
			if b != 0 {
				$nodes = $nodes.set(b, { ..inner, parent: j, gap: x.gap, forward: x.forward }) ?? []
			}
			near = if (b == 0) x else inner
			# For two turns in the same direction, the old grandparent
			# descends under the parent. For opposite turns the two
			# become siblings. A final single turn only moves the parent.
			same = twice and (z.right == j) == right
			if twice {
				c = if same {
					if (right) y.left else y.right
				} else if (right) x.right else x.left
				outer = $nodes.get(c) ?? crash "outer path"
				if c != 0 {
					$nodes = $nodes.set(c, { ..outer, parent: k, gap: y.gap, forward: y.forward }) ?? []
				}
				far = if (c == 0) y else outer
				down = {
					..z,
					parent: if (same) j else i,
					gap: far.gap,
					forward: far.forward,
					left: if (z.left == j) c else z.left,
					right: if (z.right == j) c else z.right,
				}
				$nodes = $nodes.set(k, LayeredRank.pull($nodes, down)) ?? []
			}
			middle = {
				..y,
				parent: i,
				gap: near.gap,
				forward: near.forward,
				left: if (!right) b else if (same) k else y.left,
				right: if (right) b else if (same) k else y.right,
			}
			$nodes = $nodes.set(j, LayeredRank.pull($nodes, middle)) ?? []
			left = if (right) j else if (twice and !same) k else x.left
			next_right = if (!right) j else if (twice and !same) k else x.right
			$x = { ..x, left, right: next_right, parent: z.parent, along: z.along, against: z.against, gap: z.gap, forward: z.forward }
			$old = k
			if !twice {
				break
			}
		}
		{ nodes: $nodes, root: $x }
	}

	# Join preferred paths until i and the root share one tree.
	# Replacing a right child leaves its parent link in place.
	# It becomes the path link of the newly detached subtree.
	# Expose the first endpoint as a preferred path. Exposing
	# the second then ends at their common ancestor. Return the
	# two branches there separately, both directed away from
	# that ancestor, so we never have to reroot the whole tree.
	expose : List(Branch), U64 -> { nodes : List(Branch), meet : U64, head : Branch, branch : U64 }
	expose = |path, i| {
		var $path = path
		var $prev = 0.U64
		var $at = i
		while True {
			# Only branches below the root receive lazy updates.
			# A path root can keep its children untouched when its
			# preferred child is already correct. Replacing that child
			# requires pushing any updates to the old children first.
			current = $path.get($at) ?? crash "current face"
			if current.parent == 0 {
				return { nodes: $path, meet: $at, head: current, branch: $prev }
			}
			above = $path.get(current.parent) ?? crash "adjacent face"
			if above.left != $at and above.right != $at and (current.right == $prev or (!current.reverse and current.delta == 0)) {
				if current.right != $prev {
					$path = $path.set($at, LayeredRank.pull($path, { ..current, right: $prev })) ?? []
				}
				$prev = $at
				$at = current.parent
			} else {
				{ nodes, root: x } = LayeredRank.splay($path, $at)
				if x.parent == 0 {
					return { nodes, meet: $at, head: x, branch: $prev }
				}
				y = if x.right == $prev {
					x
				} else {
					LayeredRank.pull(nodes, { ..x, right: $prev })
				}
				$path = nodes.set($at, y) ?? []
				$prev = $at
				$at = x.parent
			}
		}
	}

	branches : List(Branch), { from : U64, to : U64 } -> { nodes : List(Branch), meet : U64, head : Branch, branch : U64 }
	branches = |path, leaving| {
		first = LayeredRank.expose(path, leaving.from)
		# We only query the two branches, never their combined
		# minimum. Leave the top node's minima unused. A rotation
		# that moves it below the top recomputes both before
		# they can contribute to a branch.
		top = { ..first.head, right: first.branch }
		first_nodes = first.nodes.set(first.meet, top) ?? []
		LayeredRank.expose(first_nodes, leaving.to)
	}

	# A cut with an uncertain sign needs the crossing weights in
	# source order. In a mesh the two exposed paths list exactly
	# those crossings, apart from the leaving edge itself. Avoid
	# visiting the vertices on either side of a long, narrow cut.
	dual_slots : Dual, U64, List(U64), U64, List(U64) -> { dual : Dual, words : List(U64), stack : List(U64) }
	dual_slots = |dual, out, words, base, stack| {
		m = dual.edges.len()
		leaving = dual.edges.get(out) ?? crash "dual edge"
		{ nodes, meet, head, branch } = LayeredRank.branches(dual.nodes, leaving)
		var $words = SlotSet.toggle(words, { base, slot: 2 * out })
		var $stack = stack
		# The low bit says which direction leaves the head side.
		# Pending reversals flip it for both children. Lazy shifts
		# are multiples of m and cannot affect the edge index.
		for side in 0..<2 {
			root = if (side == 0) head.right else branch
			$stack = $stack.set(0, 2 * root + side) ?? []
			var $size = if (root == 0) 0.U64 else 1
			while $size != 0 {
				$size = $size - 1
				entry = $stack.get($size) ?? crash "dual stack"
				link = nodes.get(entry // 2) ?? crash "cut branch"
				negative = link.forward == (entry % 2 == 1)
				edge = link.gap.to_u64_wrap() % m
				slot = 2 * edge + (if (negative) 1 else 0)
				$words = SlotSet.toggle($words, { base, slot })
				direction = if (link.reverse) 1 - entry % 2 else entry % 2
				# The stack has one slot per face. Each child is pushed once.
				if link.left != 0 {
					$stack = $stack.set($size, 2 * link.left + direction) ?? []
					$size = $size + 1
				}
				if link.right != 0 {
					$stack = $stack.set($size, 2 * link.right + direction) ?? []
					$size = $size + 1
				}
			}
		}
		placed = nodes.set(meet, head) ?? []
		{ dual: { edges: dual.edges, nodes: placed }, words: $words, stack: $stack }
	}

	# A primal cut is a cycle in the dual. The first branch
	# goes against the cycle path and the second goes with it.
	dual_exchange : Dual, U64 -> { best : Entry, dual : Dual }
	dual_exchange = |dual, out| {
		m = dual.edges.len()
		leaving = dual.edges.get(out) ?? crash "dual edge"
		{ nodes, meet, head, branch } = LayeredRank.branches(dual.nodes, leaving)
		# Each branch's gap is its edge to the common ancestor.
		# Include that edge alongside the subtree's own minimum.
		a = nodes.get(head.right) ?? crash "first branch"
		b = nodes.get(branch) ?? crash "second branch"
		left = if a.forward {
			a.against
		} else a.against.min(a.gap)
		right = if b.forward {
			b.along.min(b.gap)
		} else b.along
		missing = I64.highest
		minimum = left.min(right)
		if minimum == missing {
			placed = nodes.set(meet, head) ?? []
			return { best: { key: missing, item: m }, dual: { edges: dual.edges, nodes: placed } }
		}
		best = { key: minimum // m.to_i64_wrap(), item: minimum.to_u64_wrap() % m }
		change = minimum - best.item.to_i64_wrap()
		var $nodes = nodes
		if change != 0 {
			if head.right != 0 {
				$nodes = $nodes.set(head.right, LayeredRank.adjust(a, False, change)) ?? []
			}
			if branch != 0 {
				$nodes = $nodes.set(branch, LayeredRank.adjust(b, False, 0 - change)) ?? []
			}
		}
		# Keep the path to the unaffected endpoint preferred.
		# The other branch now has a path link to the ancestor.
		from_left = left < right
		keep = if from_left {
			branch
		} else head.right
		y = { ..head, right: keep }
		$nodes = $nodes.set(meet, y) ?? []
		# Promote the child of the entering edge. Its left
		# subtree, if present, keeps the old path link. Reverse
		# just the detached suffix to join the other endpoint
		# across the leaving edge.
		cross = dual.edges.get(best.item) ?? crash "minimum edge"
		at = if from_left {
			cross.from
		} else cross.to
		parts = LayeredRank.splay($nodes, at)
		x = parts.root
		suffix = if x.right == 0 {
			{ ..x, left: 0, along: missing, against: missing }
		} else {
			tail = LayeredRank.pull(parts.nodes, { ..x, left: 0 })
			LayeredRank.adjust(tail, True, 0)
		}
		replacement = { ..suffix, parent: if (from_left) leaving.to else leaving.from, gap: change + out.to_i64_wrap(), forward: !from_left }
		$nodes = parts.nodes
		if x.left != 0 {
			prefix = $nodes.get(x.left) ?? crash "cut prefix"
			$nodes = $nodes.set(x.left, { ..prefix, parent: meet, gap: x.gap, forward: x.forward }) ?? []
		}
		$nodes = $nodes.set(at, replacement) ?? []
		{ best, dual: { edges: dual.edges, nodes: $nodes } }
	}

	# Fold adjacent links carrying the same flow along a path.
	# Oppositely directed edges have opposite cuts. Keep their
	# minima separately so a sign change can transfer the pending
	# bit from one direction to the other. A zero flow has no bit.
	# When both halves have a bit, merging clears the larger of
	# the two indices and splitting restores it.
	#
	# A hidden midpoint stores up = count + 1 + low and uses
	# outgoing to remember whether the two representatives oppose
	# each other. Its link and Piece retain the indices in each
	# half. Restore any later folds at the endpoints first, since
	# they can have reversed this path or changed the shared flow.
	Piece : { high : U64, edge : U32, other : U32 }

	negative_edge : U64, U32, F64 -> U64
	negative_edge = |edge, other, cut| if (cut < 0) edge else if (cut > 0) other.to_u64() else U32.highest.to_u64()

	expand : List(Link), List(Piece), List(U64), U64, List(U64), U64, List(U64) -> { parent : List(Link), pending : List(U64), trail : List(U64), seen : List(U64) }
	expand = |parent, parts, pending, first, trail, start, seen| {
		var $seen = seen
		n = parent.len()
		var $parent = parent
		var $pending = pending
		# A single split needs no stack. Save a midpoint only when
		# another fold at one of its endpoints must be opened first.
		var $trail = trail
		var $current = start
		while True {
			v = $current
			fold = $parent.get(v) ?? crash "folded link"
			low = fold.up - n - 1
			piece = parts.get(v) ?? crash "folded midpoint"
			high = piece.high
			a = $parent.get(low) ?? crash "lower endpoint"
			b = $parent.get(high) ?? crash "upper endpoint"
			if a.up > n {
				$trail = $trail.append(v)
				$current = low
			} else if b.up > n {
				$trail = $trail.append(v)
				$current = high
			} else {
				reverse = a.up != high
				child = if reverse {
					high
				} else low
				link = if reverse {
					b
				} else a
				lo = { ..link, edge: fold.edge, other: fold.other }
				hi = if fold.outgoing {
					{ ..link, edge: piece.edge.to_u64(), other: piece.other, outgoing: !link.outgoing, cut: 0 - link.cut }
				} else {
					{ ..link, edge: piece.edge.to_u64(), other: piece.other }
				}
				first_link = if reverse {
					hi
				} else lo
				next_link = if reverse {
					lo
				} else hi
				# If a climb already traversed this link, it also
				# visited the midpoint. Carry that mark to the split.
				$seen = $seen.set(v, $seen.get(child) ?? 0) ?? []
				$parent = $parent.set(child, { ..first_link, up: v }) ?? []
				$parent = $parent.set(v, next_link) ?? []
				first_edge = LayeredRank.negative_edge(lo.edge, lo.other, lo.cut)
				next_edge = LayeredRank.negative_edge(hi.edge, hi.other, hi.cut)
				index = first_edge.max(next_edge)
				if index != U32.highest.to_u64() {
					$pending = SlotSet.toggle($pending, { base: first, slot: index })
				}
				$current = $trail.last() ?? break
				$trail = $trail.drop_last(1)
			}
		}
		{ parent: $parent, pending: $pending, trail: $trail, seen: $seen }
	}

	## Only the cycle closed by the entering edge changes. Keep
	## potentially negative cuts in a set keyed by edge index.
	## In an exact mesh each pending cut is negative. Elsewhere
	## discard stale entries when they reach the top.
	incremental : U64, List({ from : U64, to : U64 }), List(F64), List(U64), List(I64), List(Bool), U64, U64 -> List(I64)
	incremental = |count, edges, weights, spans, init_ranks, init_tree, cap, budget| {
		outgoing = LayeredRank.adjacency(count, edges, True)
		LayeredRank.refine_forest(count, edges, weights, spans, init_ranks, init_tree, cap, budget, outgoing).ranks
	}

	# A pivot replaces one tree edge with another inside the same
	# component. Retain the initial labels for the final shift.
	refine_forest : U64, List({ from : U64, to : U64 }), List(F64), List(U64), List(I64), List(Bool), U64, U64, Adjacency -> { ranks : List(I64), component : List(U64) }
	refine_forest = |count, edges, weights, spans, init_ranks, init_tree, cap, budget, outgoing| {
		m = edges.len()
		scale = match LayeredRank.cut_scale(count, m, weights) {
			Some(value) => value
			None => return { component: [], ranks: NetworkSimplex.refine(count, edges, weights, spans, init_ranks, init_tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex }) }
		}
		incoming = LayeredRank.adjacency(count, edges, False)
		margin = scale.margin
		{ parent, component, pending, first } = LayeredRank.initial_cuts(count, edges, init_tree, outgoing, incoming, weights, scale)
		if (pending.get(0) ?? 0) == 0 {
			return { ranks: init_ranks, component }
		}
		var $parent = parent
		var $pending = pending
		{ base, words } = SlotSet.empty(if (margin == 0) 0 else 2 * m)
		var $words = words
		var $inspection = 0.U64
		var $tree = init_tree
		var $ranks = init_ranks
		var $seen = List.repeat(0.U64, count)
		# A mesh can have many long cuts. Keep its crossing slacks
		# in the dual tree instead of copying them into every cut.
		# For small graphs the explicit lists are cheaper to build.
		var $dual = if count >= 64 and cap > 0 and budget > 0 {
			LayeredRank.dual_tree(count, edges, spans, init_ranks, init_tree, outgoing, incoming)
		} else {
			{ edges: [], nodes: [] }
		}
		mesh = !$dual.edges.is_empty()
		# Only exact mesh cuts can share an update. Approximate
		# signs may need a separate check of each edge. Folded
		# indices must fit below the U32.highest sentinel.
		compact = mesh and margin == 0 and m <= U32.highest.to_u64()
		var $parts = List.repeat(
			{ high: 0.U64, edge: 0.U32, other: 0.U32 },
			if compact {
				count
			} else {
				0
			},
		)
		var $trail = []
		# Else try a bounded index. If it overflows, finish with
		# two-sided scans. With either index we only update root
		# ranks and reconstruct the rest after the last exchange.
		{ rows, entries, slack } = if mesh {
			{ rows: [], entries: [], slack: [] }
		} else {
			LayeredRank.crossings(edges, spans, init_ranks, init_tree, parent, budget)
		}
		var $indexed = !rows.is_empty()
		var $entries = entries
		var $rows = rows
		var $slack = slack
		var $marks = List.repeat(0.U64, if ($indexed) m else 0)
		var $stamp = 1.U64
		var $queue = List.repeat(
			0.U64,
			if compact {
				0
			} else if mesh {
				$dual.nodes.len()
			} else count,
		)
		var $offset = List.repeat(0.I64, if (mesh) 0 else count)
		var $steps = 0
		while ($pending.get(0) ?? 0) != 0 and $steps < cap {
			out = SlotSet.first_slot($pending, first)

			# A pending sign can be stale. The edge itself is still
			# in the tree because removing it drains its slot first.
			leaving = edges.get(out) ?? crash "leaving edge"
			if compact {
				for dir in 0..<2 {
					v = if dir == 0 {
						leaving.from
					} else {
						leaving.to
					}
					if ($parent.get(v) ?? crash "vertex").up > count {
						split = LayeredRank.expand($parent, $parts, $pending, first, $trail, v, $seen)
						$parent = split.parent
						$pending = split.pending
						$trail = split.trail
						$seen = split.seen
					}
				}
			}
			$pending = SlotSet.toggle($pending, { base: first, slot: out })
			head = $parent.get(leaving.to) ?? crash "head link"
			detached_head = head.edge == out
			delta = if detached_head {
				head.cut
			} else {
				($parent.get(leaving.from) ?? crash "tail link").cut
			}
			# Each inspection can use two marks to check the sign,
			# two to find a crossing and one for the common ancestor.
			# A rejected cut consumes no exchange from the effort cap.
			$inspection = $inspection + 1
			stamp = 5 * $inspection
			var $negative = delta < 0 - margin
			if !$negative and delta < margin {
				if $indexed {
					# The tree edge itself enters the head side.
					$words = SlotSet.toggle($words, { base, slot: 2 * out })
					var $member = $rows.get(out) ?? 0
					while $member != 0 {
						crossing = $entries.get($member - 1) ?? crash "cut crossing"
						slot = 2 * crossing.edge + (if (crossing.forward) 0 else 1)
						$words = SlotSet.toggle($words, { base, slot })
						$member = crossing.next
					}
				} else if mesh {
					cycle = LayeredRank.dual_slots($dual, out, $words, base, $queue)
					$dual = cycle.dual
					$words = cycle.words
					$queue = cycle.stack
				} else {
					side = LayeredRank.cut_side(edges, $tree, out, outgoing, incoming, $seen, $queue, stamp + 3)
					$seen = side.seen
					$queue = side.queue
					$words = LayeredRank.crossing_slots(edges, outgoing, incoming, side, $words, base)
				}
				checked = LayeredRank.source_cut(weights, $words, base)
				$words = checked.words
				$negative = checked.negative
			}
			if $negative {
				$steps = $steps + 1
				row = $rows.get(out) ?? 0
				var $best = { key: 0.I64, item: m }
				var $entry = row
				root = component.get(leaving.to) ?? crash "component"
				if mesh {
					step = LayeredRank.dual_exchange($dual, out)
					$best = step.best
					$dual = step.dual
				} else if !$indexed {
					work = { seen: $seen, queue: $queue, ranks: $ranks, offset: $offset }
					scan = LayeredRank.scan_cut(edges, spans, $tree, out, outgoing, incoming, root, work, stamp)
					$best = scan.best
					$seen = scan.work.seen
					$queue = scan.work.queue
					$ranks = scan.work.ranks
					$offset = scan.work.offset
				}
				while $indexed and $entry != 0 {
					crossing = $entries.get($entry - 1) ?? crash "candidate"
					if !crossing.forward {
						item = crossing.edge
						key = $slack.get(item) ?? 0
						if $best.item == m or LayeredRank.entry_before({ key, item }, $best) {
							$best = { key, item }
						}
					}
					$marks = $marks.set(crossing.edge, 1) ?? []
					$entry = crossing.next
				}
				enter = $best.item
				if enter == m {
					$steps = cap
				} else {
					hit = edges.get(enter) ?? crash "entering edge"
					# Climbing from the detached end of the new edge must
					# pass through the old edge before the two paths can
					# meet. Start that climb on the retained side of the cut.
					from_start = if detached_head {
						leaving.from
					} else {
						hit.from
					}
					to_start = if detached_head {
						hit.to
					} else {
						leaving.to
					}
					near = if compact {
						LayeredRank.short_ancestor($parent, from_start, to_start)
					} else {
						count
					}
					path = if near < count {
						{ meet: near, resume: to_start, seen: $seen }
					} else {
						LayeredRank.ancestor($parent, from_start, to_start, $seen, stamp + 2)
					}
					$seen = path.seen
					var $ancestor = path.meet
					var $resume = path.resume
					# Resume both climbs where they stopped, even
					# when the other climb crossed this run already.
					while $ancestor > count {
						v = $ancestor - count - 1
						split = LayeredRank.expand($parent, $parts, $pending, first, $trail, v, $seen)
						$parent = split.parent
						$pending = split.pending
						$trail = split.trail
						retry = LayeredRank.ancestor($parent, v, $resume, split.seen, stamp + 2)
						$seen = retry.seen
						$ancestor = retry.meet
						$resume = retry.resume
					}
					meet = $ancestor
					if ($indexed or mesh) and !detached_head and $best.key != 0 {
						$ranks = $ranks.set(root, ($ranks.get(root) ?? 0) + $best.key) ?? []
					}
					# Route -delta along the entering edge. Subtract it
					# from forward edges on the old tree path and add it
					# to backward edges. This cancels the leaving cut.
					for dir in 0..<2 {
						var $v = if dir == 0 {
							hit.from
						} else {
							hit.to
						}
						var $reverse = (dir == 0) == detached_head
						var $previous = {
							up: if dir == 0 {
								hit.to
							} else {
								hit.from
							},
							edge: enter,
							other: U32.highest,
							outgoing: dir == 0,
							cut: 0 - delta,
						}
						# Repeated exchanges near the entering edge can
						# split a fold as soon as it forms. Keep a short
						# prefix explicit on each side of the cycle.
						prefix = 8.U64
						var $hops = 0.U64
						if compact {
							# Most arms end in this prefix. Keep the sign
							# changes and reversals inline, then resume the
							# general walk for longer arms or a hidden midpoint.
							while $v != meet and $hops < prefix {
								link = $parent.get($v) ?? crash "short link"
								if link.up > count {
									break
								}
								before = link.cut
								after = if link.outgoing == (dir == 0) {
									before + delta
								} else {
									before - delta
								}
								if link.edge != out and (before < 0) != (after < 0) {
									$pending = SlotSet.toggle($pending, { base: first, slot: link.edge })
								}
								if link.other != U32.highest and (before > 0) != (after > 0) {
									$pending = SlotSet.toggle($pending, { base: first, slot: link.other.to_u64() })
								}
								if $reverse {
									$parent = $parent.set($v, $previous) ?? []
									$previous = { ..link, up: $v, outgoing: !link.outgoing, cut: after }
									$reverse = link.edge != out
								} else {
									$parent = $parent.set($v, { ..link, cut: after }) ?? []
								}
								$v = link.up
								$hops = $hops + 1
							}
						}
						while $v != meet {
							$hops = $hops + 1
							# The skipped climb can enter a folded run from a
							# side branch. Split it before reading its cut. The
							# part already reversed lies below that junction.
							if compact and ($parent.get($v) ?? crash "detached link").up > count {
								split = LayeredRank.expand($parent, $parts, $pending, first, $trail, $v, $seen)
								$parent = split.parent
								$pending = split.pending
								$trail = split.trail
								$seen = split.seen
							}
							link = $parent.get($v) ?? crash "path to ancestor"
							var $next = link.up
							var $edge = link.edge
							var $other = link.other
							# Fold adjacent pairs on each pass. That way
							# a single long path cannot build a chain
							# of nested folds in one exchange. Keep the
							# leaving edge separate in both directions.
							if compact and $hops > prefix and $edge != out and $next != meet {
								following = $parent.get($next) ?? crash "next link"
								opposite = following.outgoing != link.outgoing
								aligned = if opposite {
									0 - following.cut
								} else following.cut
								# A hidden midpoint does not yet have its own cut.
								if following.up <= count and aligned == link.cut and following.edge != out {
									$parts = $parts.set($next, { high: following.up, edge: following.edge.to_u32_wrap(), other: following.other }) ?? []
									$parent = $parent.set($next, { ..link, up: count + 1 + $v, outgoing: opposite }) ?? []
									first_edge = LayeredRank.negative_edge(link.edge, link.other, link.cut)
									next_edge = LayeredRank.negative_edge(following.edge, following.other, following.cut)
									index = first_edge.max(next_edge)
									if index != U32.highest.to_u64() {
										$pending = SlotSet.toggle($pending, { base: first, slot: index })
									}
									$edge = $edge.min(if (opposite) following.other.to_u64() else following.edge)
									$other = $other.min(if (opposite) following.edge.to_u32_wrap() else following.other)
									$next = following.up
								}
							}
							i = $edge
							forward = link.outgoing == (dir == 0)
							before = link.cut
							after = if forward {
								before + delta
							} else {
								before - delta
							}
							if compact {
								# Only a change of sign affects the set.
								# We already cleared the leaving bit.
								if i != out and (before < 0) != (after < 0) {
									$pending = SlotSet.toggle($pending, { base: first, slot: i })
								}
								if $other != U32.highest and (before > 0) != (after > 0) {
									$pending = SlotSet.toggle($pending, { base: first, slot: $other.to_u64() })
								}
							} else if i != out and after < margin {
								$pending = SlotSet.insert($pending, first, i)
							}
							# A path cut changes by the leaving cut, with
							# sign determined by path direction. Edges in
							# both sets cancel, including the entering edge.
							if $indexed and i != out and $entries.len() <= budget {
								$stamp = $stamp + 1
								merged = LayeredRank.merge_cut($entries, $marks, $stamp, row, $rows.get(i) ?? 0, out, forward)
								$entries = merged.entries
								$marks = merged.marks
								$rows = $rows.set(i, merged.first) ?? []
							}
							# Reattach the detached branch at the hit and
							# reverse parent links up to the leaving edge.
							if $reverse {
								$parent = $parent.set($v, $previous) ?? []
								$previous = { up: $v, edge: i, other: $other, outgoing: !link.outgoing, cut: after }
								$reverse = i != out
							} else {
								$parent = $parent.set($v, { ..link, up: $next, edge: i, other: $other, cut: after }) ?? []
							}
							$v = $next
						}
					}
					if $indexed {
						# The entering edge takes the opposite cut. Replace
						# its crossing with the leaving edge in the same slot.
						$slack = $slack.set(out, $best.key) ?? []
						$entry = row
						while $entry != 0 {
							crossing = $entries.get($entry - 1) ?? crash "pivot member"
							change = if crossing.forward {
								$best.key
							} else {
								0 - $best.key
							}
							$slack = $slack.set(crossing.edge, ($slack.get(crossing.edge) ?? 0) + change) ?? []
							$marks = $marks.set(crossing.edge, 0) ?? []
							reversed = if crossing.edge == enter {
								{ ..crossing, edge: out }
							} else {
								{ ..crossing, forward: !crossing.forward }
							}
							$entries = $entries.set($entry - 1, reversed) ?? []
							$entry = crossing.next
						}
						$rows = $rows.set(enter, row) ?? []
						if $entries.len() > budget {
							$ranks = LayeredRank.tree_ranks(count, spans, $parent, $ranks)
							$indexed = False
							$entries = []
							$rows = []
							$slack = []
							$marks = []
						}
					}
					# Only scans outside the mesh need the tree bitmap.
					if !mesh {
						$tree = ($tree.set(out, False) ?? []).set(enter, True) ?? []
					}
				}
			}
		}
		if compact {
			for v in 0..<count {
				if ($parent.get(v) ?? crash "vertex").up > count {
					split = LayeredRank.expand($parent, $parts, $pending, first, $trail, v, $seen)
					$parent = split.parent
					$pending = split.pending
					$trail = split.trail
					$seen = split.seen
				}
			}
		}
		result = if $indexed or mesh {
			LayeredRank.tree_ranks(count, spans, $parent, $ranks)
		} else {
			for v in 0..<count {
				$ranks = $ranks.set(v, ($ranks.get(v) ?? 0) + ($offset.get(component.get(v) ?? 0) ?? 0)) ?? []
			}
			$ranks
		}
		{ ranks: result, component }
	}

	## Network-simplex refinement with weighted cut values: while some tree
	## edge (lowest index first) has a negative cut value, exchange it for the
	## least-slack non-tree edge (lowest index on ties) crossing the cut the
	## other way, and shift the head side so that edge becomes tight. At most
	## `8 + 4 * (node_count + edge_count)` exchanges.
	improve : U64, List({ from : U64, to : U64 }), List(F64), List(U64), List(I64), List(Bool) -> List(I64)
	improve = |node_count, edges, weights, spans, init_ranks, init_tree| {
		cap = LayeredRank.exchange_limit(node_count, edges.len())
		LayeredRank.incremental(node_count, edges, weights, spans, init_ranks, init_tree, cap, 4 * edges.len())
	}

	exchange_limit : U64, U64 -> U64
	exchange_limit = |node_count, edge_count| 8 + 4 * (node_count + edge_count)

	## Shift every weakly connected component so its lowest rank is 0.
	normalize : U64, List({ from : U64, to : U64 }), List(I64) -> List(U64)
	normalize = |node_count, edges, ranks| {
		outgoing = LayeredRank.adjacency(node_count, edges, True)
		incoming = LayeredRank.adjacency(node_count, edges, False)
		var $label = List.repeat(node_count, node_count)
		for start in 0..<node_count {
			if ($label.get(start) ?? 0) == node_count {
				$label = $label.set(start, start) ?? []
				var $queue = [start]
				var $head = 0
				while $head < $queue.len() {
					v = $queue.get($head) ?? 0
					$head = $head + 1
					for dir in 0..<2 {
						adj = if dir == 0 {
							outgoing
						} else {
							incoming
						}
						for i in LayeredRank.edges_of(adj, v) {
							e = edges.get(i) ?? { from: 0, to: 0 }
							w = if e.from == v {
								e.to
							} else {
								e.from
							}
							if ($label.get(w) ?? 0) == node_count {
								$label = $label.set(w, start) ?? []
								$queue = $queue.append(w)
							}
						}
					}
				}
			}
		}
		LayeredRank.shift_ranks(ranks, $label)
	}

	shift_ranks : List(I64), List(U64) -> List(U64)
	shift_ranks = |ranks, component| {
		# Roots are the least index of their component. On the
		# first visit, initialize its minimum with its own rank.
		var $lowest = List.repeat(0.I64, ranks.len())
		for v in 0..<ranks.len() {
			root = component.get(v) ?? crash "component root"
			r = ranks.get(v) ?? crash "component rank"
			if root == v or r < ($lowest.get(root) ?? 0) {
				$lowest = $lowest.set(root, r) ?? []
			}
		}
		lowest = $lowest
		ranks.map_with_index(
			|rank_value, v| {
				shifted = rank_value - (lowest.get(component.get(v) ?? 0) ?? 0)
				if shifted < 0 {
					0
				} else {
					shifted.to_u64_wrap()
				}
			},
		)
	}

	## A forest can make every edge tight even when its sources need
	## different ranks. Walk each component in both directions, fixing
	## each rank relative to the first vertex. If a cycle disagrees,
	## discard the trial and use the ordinary weighted solver.
	tight_components : U64, List({ from : U64, to : U64 }), List(U64) -> [Some(List(U64)), None]
	tight_components = |count, edges, spans| {
		# A trial path uses at most count edges, including the closing
		# edge. Keep its signed sum and the final translation in range.
		max_span = I64.highest.to_u64_wrap() // count
		if spans.any(|span| span > max_span) {
			return None
		}
		outgoing = LayeredRank.adjacency(count, edges, True)
		incoming = LayeredRank.adjacency(count, edges, False)
		var $visited = List.repeat(False, count)
		var $rank = List.repeat(0.I64, count)
		var $queue = List.with_capacity(count)
		var $head = 0
		# Every nontrivial component has an edge. Isolated vertices
		# already have rank zero and need no queue or neighbor lookup.
		for edge in edges {
			start = edge.from
			if !($visited.get(start) ?? True) {
				first = $head
				$visited = $visited.set(start, True) ?? []
				$queue = $queue.append(start)
				var $minimum = 0.I64
				while $head < $queue.len() {
					v = $queue.get($head) ?? crash "component queue"
					$head = $head + 1
					base = $rank.get(v) ?? crash "component vertex"
					for forward in [True, False] {
						adj = if forward {
							outgoing
						} else {
							incoming
						}
						var $at = adj.offsets.get(v) ?? crash "vertex offset"
						end = adj.offsets.get(v + 1) ?? crash "next offset"
						while $at < end {
							i = adj.items.get($at) ?? crash "incident index"
							$at = $at + 1
							e = edges.get(i) ?? crash "incident edge"
							w = if forward {
								e.to
							} else {
								e.from
							}
							span = (spans.get(i) ?? 1).to_i64_wrap()
							wanted = if forward {
								base + span
							} else {
								base - span
							}
							if $visited.get(w) ?? True {
								if ($rank.get(w) ?? 0) != wanted {
									return None
								}
							} else {
								$visited = $visited.set(w, True) ?? []
								$rank = $rank.set(w, wanted) ?? []
								$minimum = $minimum.min(wanted)
								$queue = $queue.append(w)
							}
						}
					}
				}
				if $minimum < 0 {
					for j in first..<$head {
						v = $queue.get(j) ?? crash "component queue"
						$rank = $rank.set(v, ($rank.get(v) ?? 0) - $minimum) ?? []
					}
				}
			}
		}
		Some($rank.map(|r| r.to_u64_wrap()))
	}

	# A tight spine can have leaves that rejoin it several layers
	# later. With exactly n - 1 tight edges, a unique incoming tight
	# edge per child makes this the only initial tree. Every spine
	# cut contains forward edges only, even after a leaf moves.
	# Removing a leaf's parent edge isolates that leaf. Its cut is
	# negative exactly when the outgoing weight exceeds the incoming
	# weight. Its sole possible exchange makes the outgoing edge
	# tight. Equal weights keep the initial rank.
	spine_ranks : List(U64), List({ from : U64, to : U64 }), List(F64), U64 -> [Some(List(U64)), None]
	spine_ranks = |initial, edges, weights, top| {
		n = initial.len()
		m = edges.len()
		# Leave extreme totals on the same path as general ranking.
		if !weights.is_empty() {
			match LayeredRank.cut_scale(n, m, weights) {
				None => return None
				Some(_) => {}
			}
		}
		var $spine = List.repeat(n, top + 1)
		var $incoming = List.repeat(m, n)
		for i in 0..<m {
			e = edges.get(i) ?? crash "spine edge"
			if e.from != e.to {
				low = initial.get(e.from) ?? crash "spine source"
				high = initial.get(e.to) ?? crash "spine target"
				if high <= low {
					return None
				}
				if high == low + 1 {
					# All tight edges crossing this layer must leave
					# the same vertex. Other vertices here are leaves.
					parent = $spine.get(low) ?? n
					if (parent != n and parent != e.from) or ($incoming.get(e.to) ?? m) != m {
						return None
					}
					$spine = $spine.set(low, e.from) ?? []
					$incoming = $incoming.set(e.to, i) ?? []
				}
			}
		}
		var $ranks = initial
		for i in 0..<m {
			e = edges.get(i) ?? crash "loose edge"
			low = initial.get(e.from) ?? crash "edge source"
			high = initial.get(e.to) ?? crash "edge target"
			if high > low + 1 {
				# Loose edges must end on the spine or at a final
				# vertex. Parallel shortcuts along the spine are fine.
				if high != top and ($spine.get(high) ?? n) != e.to {
					return None
				}
				if ($spine.get(low) ?? n) != e.from {
					parent = $incoming.get(e.from) ?? m
					if parent == m {
						return None
					}
					# Consuming this slot rules out a second exit.
					$incoming = $incoming.set(e.from, m) ?? []
					if (weights.get(i) ?? 1) > (weights.get(parent) ?? 1) {
						$ranks = $ranks.set(e.from, high - 1) ?? []
					}
				}
			}
		}
		Some($ranks)
	}

	# A directed path of tight edges fixes a lower bound on the
	# span of any shortcut joining its ends. If every loose edge
	# has such a path, no edge can shorten. Every cut crossed by a
	# loose edge also has a tight crossing in the same direction,
	# so the simplex can only exchange edges with zero slack.
	#
	# Share one search per source across all its shortcuts. Stop
	# after a linear number of edge visits and use the regular
	# solver if many searches would cover the same ground.
	tight_paths_cover : List(U64), List({ from : U64, to : U64 }), List(U64), Adjacency, List(F64), U64 -> Bool
	tight_paths_cover = |ranks, edges, spans, outgoing, weights, loose_count| {
		n = ranks.len()
		var $budget = 4 * edges.len()
		var $seen = List.repeat(n, n)
		var $queue = List.repeat(0.U64, n)
		for source in 0..<n {
			base = ranks.get(source) ?? crash "shortcut source"
			var $head = 0.U64
			var $tail = 0.U64
			for i in LayeredRank.edges_of(outgoing, source) {
				target = (edges.get(i) ?? crash "shortcut edge").to
				end = ranks.get(target) ?? crash "shortcut target"
				if source != target and end != base + (spans.get(i) ?? 1) {
					if end < base + (spans.get(i) ?? 1) {
						return False
					}
					if $tail == 0 {
						$queue = $queue.set(0, source) ?? []
						$seen = $seen.set(source, source) ?? []
						$tail = 1
						# With only one loose edge x → y, a tight path
						# from a parent of x to y can also rule out a move.
						# A cut containing x but excluding y must cross
						# the path outward or take the parent edge inward.
						# In the latter case the incoming weight covers
						# the entire outgoing weight of the loose edge.
						if loose_count == 1 {
							cost = weights.get(i) ?? 1
							for j in 0..<edges.len() {
								e = edges.get(j) ?? crash "parent edge"
								if e.to == source and (weights.get(j) ?? 1) >= cost and $seen.get(e.from) != Ok(source) {
									$seen = $seen.set(e.from, source) ?? []
									$queue = $queue.set($tail, e.from) ?? []
									$tail = $tail + 1
								}
							}
						}
					}
					while $seen.get(target) != Ok(source) {
						if $head == $tail {
							return False
						}
						v = $queue.get($head) ?? crash "shortcut queue"
						$head = $head + 1
						level = ranks.get(v) ?? crash "path source"
						for j in LayeredRank.edges_of(outgoing, v) {
							if $budget == 0 {
								return False
							}
							$budget = $budget - 1
							w = (edges.get(j) ?? crash "path edge").to
							if $seen.get(w) != Ok(source) and ranks.get(w) == Ok(level + (spans.get(j) ?? 1)) {
								# Each vertex enters the queue at most once per source.
								$seen = $seen.set(w, source) ?? []
								$queue = $queue.set($tail, w) ?? []
								$tail = $tail + 1
							}
						}
					}
				}
			}
		}
		True
	}

	# Without loops all three arrays already use the solver's edge
	# indices, including omitted defaults.
	without_loops : List({ from : U64, to : U64 }), List(F64), List(U64), U64 -> { edges : List({ from : U64, to : U64 }), weights : List(F64), spans : List(U64) }
	without_loops = |edges, weights, spans, loops| {
		if loops == 0 {
			return { edges, weights, spans }
		}
		var $spanning = List.with_capacity(edges.len() - loops)
		var $spanning_weights = List.with_capacity(edges.len() - loops)
		var $spanning_spans = List.with_capacity(edges.len() - loops)
		for i in 0..<edges.len() {
			e = edges.get(i) ?? crash "missing ranking edge"
			if e.from != e.to {
				$spanning = $spanning.append(e)
				$spanning_weights = $spanning_weights.append(weights.get(i) ?? 1)
				$spanning_spans = $spanning_spans.append(spans.get(i) ?? 1)
			}
		}
		{ edges: $spanning, weights: $spanning_weights, spans: $spanning_spans }
	}

	# Batch the improving pivots of a rectangular mesh. Horizontal
	# edges come first, then vertical edges, each in row-major order.
	# The initial tight tree consists of the top row and all columns.
	# In the other rows the slack may vary by column but must agree
	# across rows. Actual spans and column heights need not be uniform.
	#
	# The first j lower columns form a subtree rooted at the jth
	# down edge from the top. Its cut is j - (height - 1). While
	# negative, it leaves before any deeper edge. All right edges
	# across its boundary have equal slack, so the first lower row
	# supplies the entering edge. This lifts the prefix by that slack
	# and joins it to the next column. The new horizontal links have
	# positive cuts (the opposite signs of those prefix cuts), and the
	# top edges still separate only forward crossings. Thus at most
	# width - 1 improving pivots occur, within rank's exchange limit.
	#
	# At that point no further pivot can improve the objective.
	# Pair each lower row with a distinct column from the left until
	# one runs out. The sum of the two endpoint differences cannot
	# decrease: there are tight paths from the column top to the row
	# right end (across the top, then down), and from the row left
	# end to the column bottom (down, then across the tight prefix).
	# The top and any unpaired rows or columns are themselves tight.
	# Remaining negative cuts therefore exchange at zero slack.
	mesh_prefix_ranks : U64, List({ from : U64, to : U64 }), List(U64) -> [Some(List(U64)), None]
	mesh_prefix_ranks = |n, edges, spans| {
		if edges.len() < n or n < 4 {
			return None
		}
		var $width = 1.U64
		while $width <= n // 2 and edges.get($width - 1) == Ok({ from: $width - 1, to: $width }) {
			$width = $width + 1
		}
		width = $width
		height = n // width
		if width < 2 or height < 2 or width * height != n or edges.len() != (n - height) + (n - width) {
			return None
		}
		# The first row already has the expected endpoints.
		# Extend its ranks down each column, checking the other
		# edges have strictly positive slack in this longest path tree.
		down = n - height
		# Reject ordinary grids before allocating tables. In every
		# cell of the first strip the top-right path must be longer
		# than the left-bottom path.
		length = |i| (spans.get(i) ?? 1).to_u128()
		for x in 0..<(width - 1) {
			if length(x) + length(down + x + 1) <= length(down + x) + length(width - 1 + x) {
				return None
			}
		}
		limit = I64.highest.to_u64_wrap()
		var $ranks = List.with_capacity(n).append(0.U64)
		var $slacks = List.repeat(0.U64, width)
		for v in 1..<n {
			x = v % width
			y = v // width
			i = if (y == 0) v - 1 else down + v - width
			parent = if (y == 0) v - 1 else v - width
			if y > 0 and edges.get(i) != Ok({ from: parent, to: v }) {
				return None
			}
			base = $ranks.get(parent) ?? crash "mesh parent"
			span = spans.get(i) ?? 1
			if span > limit - base {
				return None
			}
			rank_v = base + span
			if y > 0 and x > 0 {
				j = v - y - 1
				if edges.get(j) != Ok({ from: v - 1, to: v }) {
					return None
				}
				left = $ranks.last() ?? crash "mesh row"
				gap = spans.get(j) ?? 1
				if rank_v <= left or rank_v - left <= gap {
					return None
				}
				slack = rank_v - left - gap
				if y == 1 {
					$slacks = $slacks.set(x - 1, slack) ?? []
				} else if $slacks.get(x - 1) != Ok(slack) {
					return None
				}
			}
			$ranks = $ranks.append(rank_v)
		}
		# The lift of column x is the sum of prefix lifts that
		# include x. It never exceeds the rest of the row's length.
		var $lift = 0.U64
		for offset in 0..<width {
			x = width - 1 - offset
			if x < height - 2 {
				$lift = $lift + ($slacks.get(x) ?? 0)
			}
			$slacks = $slacks.set(x, $lift) ?? []
		}
		lifts = $slacks
		for v in width..<n {
			$ranks = $ranks.set(v, ($ranks.get(v) ?? 0) + (lifts.get(v % width) ?? 0)) ?? []
		}
		Some($ranks)
	}

	## Assign layers on an acyclic graph. Respect each minimum span
	## and reduce the sum of weight times span. If the exchange limit
	## stops refinement early, the result can cost more than the minimum.
	## Ignore loops and start each weakly connected component at zero.
	rank : U64, List({ from : U64, to : U64 }), List(F64), List(U64) -> List(U64)
	rank = |node_count, edges, weights, spans| {
		if node_count == 0 {
			[]
		} else {
			if !spans.is_empty() and weights.all(|w| w == 1) {
				match LayeredRank.mesh_prefix_ranks(node_count, edges, spans) {
					Some(ranks) => return ranks
					None => {}
				}
			}
			match LayeredGrid.rank({ n: node_count, edges, weights, spans }) {
				Ranked(ranks) => return ranks
				Unproven => {}
			}
			outgoing = LayeredRank.adjacency(node_count, edges, True)
			init = LayeredRank.longest_paths(node_count, edges, spans, outgoing)
			# With every edge tight, all forest exchanges have zero slack.
			# Each component already has a source at rank zero.
			var $tight = True
			var $tight_count = 0.U64
			var $loops = 0.U64
			for i in 0..<edges.len() {
				e = edges.get(i) ?? { from: 0, to: 0 }
				if e.from != e.to {
					if (init.get(e.to) ?? 0) == (init.get(e.from) ?? 0) + (spans.get(i) ?? 1) {
						$tight_count = $tight_count + 1
					} else {
						$tight = False
					}
				} else {
					$loops = $loops + 1
				}
			}
			# With unit spans, reaching rank n - 1 requires a path through
			# every node. No feasible ranking can shorten a path edge or
			# any edge that skips ahead along it. The unit-weight simplex
			# therefore has no improving exchange, even with parallel edges.
			top = if ($tight) 0 else (init.max() ?? 0)
			if $tight or (top == node_count - 1 and spans.all(|span| span == 1) and weights.all(|weight| weight == 1)) {
				init
			} else {
				if top < node_count and $tight_count == node_count - 1 and spans.all(|span| span == 1) {
					match LayeredRank.spine_ranks(init, edges, weights, top) {
						Some(ranks) => return ranks
						None => {}
					}
				}
				loose_count = edges.len() - $loops - $tight_count
				if LayeredRank.tight_paths_cover(init, edges, spans, outgoing, weights, loose_count) {
					return init
				}
				active = LayeredRank.without_loops(edges, weights, spans, $loops)
				# Forests have fewer edges than nodes. A disconnected graph
				# can still contain cycles, so verify every equality.
				if active.edges.len() < node_count {
					match LayeredRank.tight_components(node_count, active.edges, active.spans) {
						Some(ranks) => return ranks
						None => {}
					}
				}
				# Removing loops changes the edge indices. Otherwise the
				# original outgoing table still names the same edges.
				rows = if $loops == 0 {
					outgoing
				} else {
					LayeredRank.adjacency(node_count, active.edges, True)
				}
				forest = LayeredRank.grow_forest(node_count, active.edges, active.spans, init.map(|r| r.to_i64_wrap()), rows)
				cap = LayeredRank.exchange_limit(node_count, active.edges.len())
				{ ranks, component } = LayeredRank.refine_forest(node_count, active.edges, active.weights, active.spans, forest.ranks, forest.tree, cap, 4 * active.edges.len(), rows)
				if component.is_empty() {
					return LayeredRank.normalize(node_count, edges, ranks)
				}
				LayeredRank.shift_ranks(ranks, component)
			}
		}
	}
}

test_dual : U64, List({ from : U64, to : U64 }), List(U64), List(I64), List(Bool) -> LayeredRank.Dual
test_dual = |count, edges, spans, ranks, tree| LayeredRank.dual_tree(count, edges, spans, ranks, tree, LayeredRank.adjacency(count, edges, True), LayeredRank.adjacency(count, edges, False))

expect {
	heap = [{ key: 5, item: 0 }, { key: 1, item: 4 }, { key: 3, item: 2 }, { key: 1, item: 1 }].fold([], |h, e| LayeredRank.heap_push(h, e))
	first = heap.get(0) ?? { key: 0, item: 0 }
	rest = LayeredRank.heap_pop(heap)
	second = rest.get(0) ?? { key: 0, item: 0 }
	first == { key: 1, item: 1 } and second == { key: 1, item: 4 } and LayeredRank.heap_pop(LayeredRank.heap_pop(LayeredRank.heap_pop(rest))) == []
}

## Acyclic input keeps every edge as given, whatever its index order.
expect {
	edges = [{ from: 3, to: 1 }, { from: 1, to: 0 }, { from: 3, to: 0 }, { from: 2, to: 3 }, { from: 2, to: 2 }]
	LayeredRank.orient(4, edges) == { edges, reversed: [], reversed_flags: [False, False, False, False, False] }
}

## A three-cycle reverses exactly one edge.
expect {
	oriented = LayeredRank.orient(3, [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }])
	oriented.reversed.len() == 1
}

## Every leaf of a high-degree hub wins the same tie. The compact
## score ranges must preserve both copies of each returning edge.
expect {
	leaves = List.repeat(0, 69).map_with_index(|_, i| i + 1)
	edges = leaves.join_map(|node| [{ from: 0, to: node }, { from: node, to: 0 }, { from: node, to: 0 }])
	oriented = LayeredRank.orient(70, edges)
	oriented.reversed == leaves.map(|node| 3 * (node - 1)) and oriented.reversed_flags == leaves.join_map(|_| [True, False, False])
}

## A diamond ranks by longest path; a lone node ranks 0; empty input is empty.
expect LayeredRank.rank(4, [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 3 }], [], []) == [0, 1, 1, 2]
expect LayeredRank.rank(1, [], [], []) == [0]
expect LayeredRank.rank(0, [], [], []) == []

## A heavy edge stays short at the cost of light ones.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 3 }, { from: 4, to: 3 }]
	LayeredRank.rank(5, edges, [1, 1, 1, 1, 1], [1, 1, 1, 1, 1]) == [0, 1, 2, 3, 2]
}

## Minimum spans hold, disconnected components each start at rank 0, and
## self-loops are ignored.
expect {
	ranks = LayeredRank.rank(5, [{ from: 0, to: 1 }, { from: 1, to: 1 }, { from: 2, to: 3 }, { from: 3, to: 4 }], [1, 1, 1, 1], [3, 1, 1, 2])
	ranks == [0, 3, 0, 1, 3]
}

## Reverse producer order, parallel edges, variable spans and a loop.
expect {
	edges = [{ from: 4, to: 1 }, { from: 3, to: 1 }, { from: 2, to: 2 }, { from: 5, to: 4 }, { from: 5, to: 3 }, { from: 5, to: 3 }]
	LayeredRank.rank(6, edges, [2, 1, 6, 3, 5, 4], [1, 3, 9, 4, 2, 2]) == [0, 5, 0, 2, 4, 0]
}

## Four exchanges include two zero-slack ties and shifts of both the
## larger and smaller sides. Compare rank offsets before normalization.
expect {
	edges = [{ from: 2, to: 4 }, { from: 3, to: 6 }, { from: 2, to: 5 }, { from: 0, to: 3 }, { from: 1, to: 5 }, { from: 1, to: 3 }, { from: 0, to: 5 }, { from: 3, to: 5 }, { from: 4, to: 6 }, { from: 1, to: 2 }, { from: 0, to: 4 }]
	weights = [5, 7, 2, 5, 4, 2, 8, 6, 3, 5, 8]
	spans = [1, 4, 4, 2, 4, 4, 4, 2, 4, 3, 4]
	forest = LayeredRank.tight_forest(7, edges, spans, [0, 0, 3, 4, 4, 7, 8])
	expected = [3, 0, 3, 5, 7, 7, 11]
	LayeredRank.improve(7, edges, weights, spans, forest.ranks, forest.tree) == expected
		# Nineteen crossings fit before the first exchange. Force a
		# switch to scans mid-solve, and independently start with scans.
		and LayeredRank.incremental(7, edges, weights, spans, forest.ranks, forest.tree, 80, 19) == expected
		and LayeredRank.incremental(7, edges, weights, spans, forest.ranks, forest.tree, 80, 0) == expected
		and NetworkSimplex.refine(7, edges, weights, spans, forest.ranks, forest.tree, { effort_cap: 80, cut_tolerance: 0, order: ByIndex }) == expected
}

## A path through all nodes fixes the span of its shortcuts even when
## edges run against index order or occur more than once.
expect {
	edges = [{ from: 2, to: 1 }, { from: 2, to: 1 }, { from: 2, to: 0 }, { from: 3, to: 3 }, { from: 0, to: 3 }, { from: 3, to: 1 }]
	LayeredRank.rank(4, edges, [], []) == [1, 3, 0, 2]
		and LayeredRank.rank(4, edges.rev(), List.repeat(1, 6), List.repeat(1, 6)) == [1, 3, 0, 2]
}

## The diagonal and corner shortcuts cannot shorten, even with
## fractional weights, extra minimum spans or reversed input order.
expect {
	ids = List.repeat(0, 9).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 3 != 2).map(|i| { from: i, to: i + 1 })
	down = ids.take_first(6).map(|i| { from: i, to: i + 3 })
	shortcuts = [{ from: 0, to: 4 }, { from: 0, to: 8 }, { from: 0, to: 8 }, { from: 4, to: 4 }, { from: 4, to: 8 }]
	edges = right.concat(down).concat(shortcuts)
	spans = List.repeat(2.U64, 12)
	weights = List.repeat(0.1.F64, edges.len())
	initial = [0.U64, 2, 4, 2, 4, 6, 4, 6, 8, 0]
	LayeredRank.tight_paths_cover(initial, edges, spans, LayeredRank.adjacency(10, edges, True), weights, 4)
		and LayeredRank.rank(10, edges, weights, spans) == initial
		and LayeredRank.rank(10, edges.rev(), weights, List.repeat(1, shortcuts.len()).concat(spans)) == initial
}

## A path to the same target from a different source cannot certify
## a shortcut. Its source must move to tighten the last edge.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 3 }, { from: 4, to: 3 }]
	initial = [0.U64, 1, 2, 3, 0]
	!LayeredRank.tight_paths_cover(initial, edges, [], LayeredRank.adjacency(5, edges, True), [], 2)
		and LayeredRank.rank(5, edges, [], []) == [0, 1, 2, 3, 2]
}

## A larger minimum span can reach rank n - 1 without a spanning path.
expect {
	edges = [{ from: 0, to: 1 }, { from: 2, to: 1 }]
	LayeredRank.rank(3, edges, [], [2, 1]) == [0, 2, 1]
}

## Each connected component has its own zero point. A shortcut
## contradicting a tight path must still go through refinement.
expect {
	edges = [{ from: 0, to: 1 }, { from: 2, to: 1 }, { from: 3, to: 4 }]
	spans = [4, 1, 2]
	LayeredRank.rank(6, edges, [0, 1, 2], spans) == [0, 4, 3, 0, 2, 0]
		and LayeredRank.tight_components(6, edges.append({ from: 0, to: 2 }), spans.append(1)) == None
}

## Removing the loop renumbers both components' edges. Neither
## component's first vertex has its minimum rank. The isolated
## vertex between them still has its own zero.
expect {
	a = { from: 0, to: 1 }
	b = { from: 5, to: 4 }
	edges = [{ from: 3, to: 3 }, a, { from: 2, to: 1 }, b, { from: 6, to: 4 }, a, b, b]
	spans = [9, 1, 4, 6, 2, 1, 6, 6]
	expected = [3, 4, 0, 0, 6, 0, 4]
	LayeredRank.rank(7, edges, [], spans) == expected
		and LayeredRank.rank(7, edges.drop_first(1), [], spans.drop_first(1)) == expected
		# Tiny weights use the shared solver, which returns no labels.
		and LayeredRank.rank(7, edges, List.repeat(1.0e-300, 8), spans) == expected
}

## The same edges in two orders produce different rounded cut signs.
## 0.7 - 0.2 - 0.5 < 0, but -0.2 - 0.5 + 0.7 == 0. Check both the
## crossing index and the small-side scan.
expect {
	chain = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }]
	feed = { from: 0, to: 4 }
	drain = { from: 4, to: 3 }
	verify = |connections, values, goal| {
		edges = chain.concat(connections)
		weights = [1.F64, 1, 1].concat(values)
		ranks = [0.I64, 1, 2, 3, 1]
		forest = LayeredRank.tight_forest(5, edges, [], ranks)
		expected = NetworkSimplex.refine(5, edges, weights, [], forest.ranks, forest.tree, { effort_cap: 52, cut_tolerance: 0, order: ByIndex })
		expected == [0, 1, 2, 3, goal]
			and LayeredRank.improve(5, edges, weights, [], forest.ranks, forest.tree) == expected
			and LayeredRank.incremental(5, edges, weights, [], forest.ranks, forest.tree, 52, 0) == expected
	}
	verify([feed, drain, drain], [0.7, 0.2, 0.5], 2) and verify([drain, drain, feed], [0.2, 0.5, 0.7], 1)
}

## Tiny and huge finite totals use the original weights directly.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 4 }, { from: 4, to: 3 }, { from: 4, to: 3 }]
	[1.0e-300.F64, 2.0e307].all(|weight| LayeredRank.rank(5, edges, List.repeat(weight, edges.len()), []) == [0, 1, 2, 3, 2])
}

## Leaves can join and leave the path at different ranks. Only the
## first moves. The next has a heavier parent and the last is tied.
expect {
	chain = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }, { from: 4, to: 5 }]
	leaves = [{ from: 0, to: 6 }, { from: 6, to: 4 }, { from: 1, to: 7 }, { from: 7, to: 5 }, { from: 1, to: 8 }, { from: 8, to: 5 }]
	edges = chain.concat(leaves)
	weights = [1, 1, 1, 1, 1, 0.1, 0.2, 0.4, 0.3, 0.7, 0.7]
	initial = [0.U64, 1, 2, 3, 4, 5, 1, 2, 2]
	expected = [0.U64, 1, 2, 3, 4, 5, 3, 2, 2]
	forest = LayeredRank.tight_forest(9, edges, [], initial.map(|r| r.to_i64_wrap()))
	reference = NetworkSimplex.refine(9, edges, weights, [], forest.ranks, forest.tree, { effort_cap: 88, cut_tolerance: 0, order: ByIndex })
	LayeredRank.spine_ranks(initial, edges, weights, 5) == Some(expected)
		and LayeredRank.rank(9, edges.rev(), weights.rev(), []) == expected
		and LayeredRank.normalize(9, edges, reference) == expected
}

## Two individually lighter exits can outweigh their parent together.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }, { from: 4, to: 5 }, { from: 0, to: 6 }, { from: 6, to: 4 }, { from: 6, to: 5 }]
	weights = [1, 1, 1, 1, 1, 5, 3, 3]
	LayeredRank.spine_ranks([0, 1, 2, 3, 4, 5, 1], edges, weights, 5) == None
		and LayeredRank.rank(7, edges, weights, []) == [0, 1, 2, 3, 4, 5, 3]
}

## Zero weights still tie. A loop cannot affect a leaf's cut.
## Overflow still needs the shared solver. Subnormal weights can sum exactly.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 4 }, { from: 4, to: 3 }]
	looped = edges.append({ from: 4, to: 4 })
	initial = [0.U64, 1, 2, 3, 1]
	shifted = [0.U64, 1, 2, 3, 2]
	extreme = List.repeat(F64.highest, edges.len())
	tiny = List.repeat(F64.from_bits(1), edges.len())
	LayeredRank.rank(5, looped, [0, 0, 0, 0, 0, 1], []) == initial
		and LayeredRank.rank(5, looped, [0, 0, 0, 0, 1, 1], []) == shifted
		and LayeredRank.spine_ranks(initial, edges, extreme, 3) == None
		and LayeredRank.rank(5, edges, extreme, []) == initial
		and LayeredRank.rank(5, edges, [F64.highest, F64.highest, F64.highest, 0, F64.highest], []) == shifted
		and LayeredRank.spine_ranks(initial, edges, tiny, 3) == Some(initial)
		and LayeredRank.rank(5, edges, tiny.set(3, 0) ?? crash "leaf", []) == shifted
		and LayeredRank.rank(5, edges, tiny, []) == initial
}

## Shortening the loose edge would lengthen its source's only
## incoming edge. A tie leaves the source in place. Two exits
## outweigh that incoming edge even when each weight is one.
expect {
	edges = [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 2, to: 3 }, { from: 1, to: 3 }]
	spans = [1, 1, 2, 1]
	initial = [0.U64, 1, 1, 3]
	outgoing = LayeredRank.adjacency(4, edges, True)
	LayeredRank.tight_paths_cover(initial, edges, spans, outgoing, [], 1)
		and LayeredRank.rank(4, edges, [], spans) == initial
		and LayeredRank.rank(4, edges, [0, 1, 1, 0], spans) == initial
		and !LayeredRank.tight_paths_cover(initial, edges, spans, outgoing, [0, 1, 1, 1], 1)
		and LayeredRank.rank(4, edges, [0, 1, 1, 1], spans) == [0, 2, 1, 3]
		and LayeredRank.rank(4, edges.append({ from: 1, to: 3 }), [], spans) == [0, 2, 1, 3]
}

## Prim and Kruskal select the same source indices on ties. A
## disconnected tight subgraph still needs the shifting forest.
expect {
	edges = [{ from: 1, to: 3 }, { from: 2, to: 3 }, { from: 0, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }]
	initial = [0.I64, 1, 1, 2]
	LayeredRank.tight_tree(4, edges, [], initial) == Some([True, True, True, False, False])
		and LayeredRank.tight_tree(4, edges, [1, 1, 1, 1, 3], initial) == None
		and LayeredRank.tight_tree(4, edges, [], [0, 1, 1, 3]) == None
}

## A valid degree pattern alone cannot prove the proposed order.
## Both chords would cross the same face. Fall back to cut lists.
expect {
	chain = List.repeat(0, 4).map_with_index(|_, i| { from: i, to: i + 1 })
	edges = chain.concat([{ from: 0, to: 4 }, { from: 1, to: 3 }])
	test_dual(5, edges, [], [0, 1, 2, 3, 4], [True, True, True, True, False, False]).edges.is_empty()
}

## Sum the spans along each row and column. After cancellation,
## the differences from 8 to 13 and 2 to 7 cost at least 2 each,
## 4 to 14 and 1 to 11 cost at least 5 each, and 0 to 15 costs
## at least 8 twice. Only node 5 can vary at the minimum of 30.
## With rightward edges first, the first exchange uses the
## entire one-step budget without moving any node. The grid solver
## selects the least optimum for both edge orders.
expect {
	ids = List.repeat(0, 16).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 4 != 3).map(|i| { from: i, to: i + 1 })
	down = ids.take_first(12).map(|i| { from: i, to: i + 4 })
	edges = right.concat(down)
	minimums = |arcs| arcs.map(|e| if (e.to == 2 or e.to == 4 or e.to == 8) 2.U64 else 1)
	spans = minimums(edges)
	initial = [0.I64, 1, 3, 4, 2, 3, 4, 5, 4, 5, 6, 7, 5, 6, 7, 8]
	forest = LayeredRank.tight_forest(16, edges, spans, initial)
	solve = |cap| LayeredRank.incremental(16, edges, [], spans, forest.ranks, forest.tree, cap, 4 * edges.len())
	optimum = |middle| [0.U64, 2, 4, 5, 2, middle, 5, 6, 4, 5, 6, 7, 5, 6, 7, 8]
	swapped = down.concat(right)
	solve(1) == initial
		and solve(2) == optimum(4).map(|r| r.to_i64_wrap())
		and LayeredGrid.rank({ n: 16, edges, weights: [], spans }) == Ranked(optimum(3))
		and LayeredRank.rank(16, edges, [], spans) == optimum(3)
		and LayeredRank.rank(16, swapped, [], minimums(swapped)) == optimum(3)
}

## Count the implicit unit weights too. The least positive weight
## can be subnormal, and the scaled unit must never round to zero.
expect {
	tiny = F64.from_bits(1)
	exact = |m, weights| match LayeredRank.cut_scale(4, m, weights) {
		Some(scale) => scale.margin == 0
		None => False
	}
	boundary = F64.from_bits(0x0020000000000000)
	exact(5, [0.125, 0.5, 1.75, 0]) and exact(2, [tiny, boundary - tiny - tiny])
		and !exact(2, [tiny, boundary - tiny]) and !exact(3, [tiny, tiny])
		and !exact(3, [0.1, 0.1, 0.1]) and !exact(2, [F64.highest, F64.highest])
		and match LayeredRank.cut_scale(4, 2, [tiny, boundary]) {
			Some(scale) => scale.unit > 0 and scale.margin > 0
			None => False
		}
}

## Compare the dynamic tree with explicit scans before normalizing.
## Also compare intermediate states with short exchange budgets.
expect {
	ids = List.repeat(0, 81).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 9 != 8).map(|i| { from: i, to: i + 1 })
	down = ids.take_first(72).map(|i| { from: i, to: i + 9 })
	grid = right.concat(down)
	[(grid, 7.U64, 0.U64), (grid.rev(), 7, 0), (grid, 10, 5)].all(
		|(edges, period, offset)| {
			spans = edges.map_with_index(|_, i| if (i % period == offset) 2.U64 else 1)
			init = LayeredRank.initial_ranks(81, edges, spans)
			forest = LayeredRank.tight_forest(81, edges, spans, init.map(|r| r.to_i64_wrap()))
			dual = test_dual(81, edges, spans, forest.ranks, forest.tree)
			weights = edges.map_with_index(|_, i| ((i % 5) + 1).to_f64() / 10)
			halves = edges.map_with_index(|_, i| if (i % 2 == 0) 0.5.F64 else 1)
			tiny = weights.map(|w| w * 1.0e-299)
			dual.edges.len() == edges.len() and [[], weights, halves, tiny].all(
				|costs| {
					[3.U64, 12, 19, 908].all(
						|cap| {
							solve = |budget| LayeredRank.incremental(81, edges, costs, spans, forest.ranks, forest.tree, cap, budget)
							reference = NetworkSimplex.refine(81, edges, costs, spans, forest.ranks, forest.tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex })
							solve(4 * edges.len()) == reference and solve(0) == reference
						},
					)
				},
			)
		},
	)
}

## A diagonal can fill each cell, or one long edge can pass
## around the outside. Preserve choices even when refinement
## stops after a few exchanges. A repeated edge needs the fallback.
expect {
	ids = List.repeat({}, 80).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 10 < 9).map(|i| { from: i, to: i + 1 })
	down = ids.take_first(70).map(|i| { from: i, to: i + 10 })
	grid = right.concat(down)
	cells = ids.take_first(70).keep_if(|i| i % 10 < 9)
	across = cells.map(|i| { from: i, to: i + 11 })
	zigzag = cells.map(|i| if (i % 2 == 0) { from: i + 1, to: i + 10 } else { from: i, to: i + 11 })
	shortcut = grid.append({ from: 0, to: 79 })
	LayeredRank.diagonal_slots(80, shortcut.append({ from: 0, to: 79 })).is_empty() and [shortcut, grid.concat(across), grid.concat(zigzag).rev()].all(
		|edges| {
			spans = edges.map_with_index(|_, i| if (i % 7 == 0) 2.U64 else 1)
			init = LayeredRank.initial_ranks(80, edges, spans)
			forest = LayeredRank.tight_forest(80, edges, spans, init.map(|r| r.to_i64_wrap()))
			dual = test_dual(80, edges, spans, forest.ranks, forest.tree)
			dual.edges.len() == edges.len() and [3.U64, 1200].all(
				|cap| {
					expected = NetworkSimplex.refine(80, edges, [], spans, forest.ranks, forest.tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex })
					LayeredRank.incremental(80, edges, [], spans, forest.ranks, forest.tree, cap, 4 * edges.len()) == expected
				},
			)
		},
	)
}

## Interleaving two grids puts gaps between horizontal neighbours.
## Try both arrival orders for the nearer and farther neighbour.
expect {
	ids = List.repeat({}, 72).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 12 < 10).map(|i| { from: i, to: i + 2 })
	down = ids.take_first(60).map(|i| { from: i, to: i + 12 })
	grid = right.concat(down)
	[grid, grid.rev()].all(
		|edges| {
			spans = edges.map_with_index(|_, i| if (i % 7 == 0) 2.U64 else 1)
			init = LayeredRank.initial_ranks(72, edges, spans)
			forest = LayeredRank.tight_forest(72, edges, spans, init.map(|r| r.to_i64_wrap()))
			dual = test_dual(72, edges, spans, forest.ranks, forest.tree)
			dual.edges.len() == edges.len() and [3.U64, 776].all(
				|cap| {
					expected = NetworkSimplex.refine(72, edges, [], spans, forest.ranks, forest.tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex })
					LayeredRank.incremental(72, edges, [], spans, forest.ranks, forest.tree, cap, 4 * edges.len()) == expected
				},
			)
		},
	)
}

## Two independent rectangles with scrambled node indices need
## separate pairs of corners. Reversing the edge order preserves
## the shape but can change the choices at ties.
expect {
	ids = List.repeat({}, 80).map_with_index(|_, i| i)
	index = |v| (v * 37 + 15) % 80
	right = ids.keep_if(|v| v % 8 < 7).map(|v| { from: index(v), to: index(v + 1) })
	down = ids.keep_if(|v| v % 40 < 32).map(|v| { from: index(v), to: index(v + 8) })
	grid = right.concat(down)
	[grid, grid.rev()].all(
		|edges| {
			spans = edges.map_with_index(|_, i| if (i % 7 == 0) 2.U64 else 1)
			init = LayeredRank.initial_ranks(80, edges, spans)
			forest = LayeredRank.tight_forest(80, edges, spans, init.map(|r| r.to_i64_wrap()))
			dual = test_dual(80, edges, spans, forest.ranks, forest.tree)
			LayeredRank.index_slots(80, edges).is_empty() and dual.edges.len() == edges.len() and [3.U64, 900].all(
				|cap| {
					expected = NetworkSimplex.refine(80, edges, [], spans, forest.ranks, forest.tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex })
					LayeredRank.incremental(80, edges, [], spans, forest.ranks, forest.tree, cap, 4 * edges.len()) == expected
				},
			)
		},
	)
}

## Exchange 132 reaches a hidden midpoint beyond the explicit
## prefix. Its stored cut happens to match the preceding link.
## Folding the pair again would break the detached path.
expect {
	ids = List.repeat(0, 529).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 23 != 22).map(|i| { from: i, to: i + 1 })
	down = ids.take_first(506).map(|i| { from: i, to: i + 23 })
	edges = right.concat(down)
	spans = edges.map_with_index(|_, i| if (i % 13 == 9) 2.U64 else 1)
	init = LayeredRank.initial_ranks(529, edges, spans)
	forest = LayeredRank.tight_forest(529, edges, spans, init.map(|r| r.to_i64_wrap()))
	solve = |budget| LayeredRank.incremental(529, edges, [], spans, forest.ranks, forest.tree, 132, budget)
	solve(4 * edges.len()) == solve(0)
}

## The four upward edges tie on slack. Choose the first input edge
## even though it splits the face path in the middle. Swapping back
## must restore the same minimum, including after a lazy reversal.
expect {
	edges = [
		{ from: 8, to: 3 },
		{ from: 6, to: 1 },
		{ from: 9, to: 4 },
		{ from: 7, to: 2 },
		{ from: 0, to: 5 },
		{ from: 0, to: 1 },
		{ from: 1, to: 2 },
		{ from: 2, to: 3 },
		{ from: 3, to: 4 },
		{ from: 6, to: 5 },
		{ from: 7, to: 6 },
		{ from: 8, to: 7 },
		{ from: 9, to: 8 },
	]
	spans = [7.U64, 1, 10, 4, 1, 2, 2, 2, 2, 1, 1, 1, 1]
	ranks = [0.I64, 2, 4, 6, 8, 1, 0, -1, -2, -3]
	tree = List.repeat(False, 4).concat(List.repeat(True, 9))
	dual = test_dual(10, edges, spans, ranks, tree)
	first = LayeredRank.dual_exchange(dual, 4)
	back = LayeredRank.dual_exchange(first.dual, 0)
	again = LayeredRank.dual_exchange(back.dual, 4)
	first.best == { item: 0, key: 1 } and back.best == { item: 4, key: 1 } and again.best == first.best
}

## A rotation below the new top recomputes the former top's
## minima even when its old summaries no longer describe the path.
expect {
	nil : LayeredRank.Branch
	nil = { left: 0, right: 0, parent: 0, forward: False, reverse: False, delta: 0, along: I64.highest, against: I64.highest, gap: I64.highest }
	top = { ..nil, right: 2, along: 0, against: 0 }
	middle = { ..nil, right: 3, parent: 1, forward: True, gap: 7, against: 13 }
	last = { ..nil, parent: 2, gap: 13 }
	path = LayeredRank.expose([nil, top, middle, last], 3)
	child = path.nodes.get(path.head.left) ?? crash "remaining path"
	path.meet == 3 and child.along == 7 and child.against == I64.highest and child.gap == 13 and !child.forward
}

## Keep the source index when a slack shift is near the packed
## limit. A larger span must use the ordinary cut search.
expect {
	edges = [{ from: 0.U64, to: 1.U64 }, { from: 1, to: 3 }, { from: 0, to: 2 }, { from: 2, to: 3 }]
	large = I64.highest.to_u64_wrap() // 4 - 4
	mesh = |size| test_dual(4, edges, [size], [0, size.to_i64_wrap(), 1, size.to_i64_wrap() + 1], [True, True, True, False])
	first = LayeredRank.dual_exchange(mesh(large), 2)
	back = LayeredRank.dual_exchange(first.dual, 3)
	first.best == { item: 3, key: large.to_i64_wrap() - 1 }
		and back.best == { item: 2, key: large.to_i64_wrap() - 1 }
		and mesh(large + 1).edges.is_empty()
}

## Expanding a reversed path must restore the pending bit of
## each half, even after the shared flow has changed sign.
expect {
	root : LayeredRank.Link
	root = { up: 3, edge: 9, other: U32.highest, outgoing: False, cut: 0 }
	mid = { ..root, up: 4, edge: 8, other: 7, outgoing: True }
	reversed = { ..root, up: 0, edge: 1, other: 3, cut: 5 }
	pieces = List.repeat({ high: 2, edge: 3, other: 1 }, 3)
	{ base, words } = SlotSet.empty(9)
	pending = SlotSet.insert(words, base, 3)
	split = LayeredRank.expand([root, mid, reversed], pieces, pending, base, [], 1, [0, 0, 9])
	split.pending == SlotSet.insert(pending, base, 7)
		and split.seen == [0, 9, 9]
		and split.parent == [root, { ..reversed, edge: 8, other: 7 }, { up: 1, edge: 3, other: 1, outgoing: True, cut: -5 }]
}

## Splitting an inner fold must resume at the saved midpoint after
## opening either endpoint. Both nesting orders restore the same path.
expect {
	root : LayeredRank.Link
	root = { up: 4, edge: 3, other: U32.highest, outgoing: False, cut: 0 }
	link = |edge, up| { ..root, edge, up, cut: -5 }
	piece = |high, edge| { high, edge, other: U32.highest }
	{ base, words } = SlotSet.empty(3)
	pending = SlotSet.insert(words, base, 0)
	seen = [9.U64, 0, 0, 0]
	low = LayeredRank.expand([link(0, 3), link(0, 5), link(1, 6), root], [piece(0, 0), piece(3, 1), piece(3, 2), piece(0, 0)], pending, base, [], 2, seen)
	high = LayeredRank.expand([link(0, 3), link(0, 5), link(0, 5), root], [piece(0, 0), piece(2, 1), piece(3, 2), piece(0, 0)], pending, base, [], 1, seen)
	low == high and low.parent == [link(0, 1), link(1, 2), link(2, 3), root]
		and low.trail == [] and low.seen == [9, 9, 9, 0]
		and low.pending == SlotSet.insert(SlotSet.insert(pending, base, 1), base, 2)
}

## The nearest shared parent wins even when the left climb has
## room for several more ancestors. Leave hidden links and longer
## paths for the marked traversal.
expect {
	link = |up| { up, edge: 0.U64, outgoing: True, cut: 0.F64, other: U32.highest }
	parents = [1.U64, 2, 3, 4, 5, 6, 7, 8, 11, 2, 13].map(link)
	LayeredRank.short_ancestor(parents, 0, 9) == 2
		and LayeredRank.short_ancestor(parents, 9, 0) == 2
		and LayeredRank.short_ancestor(parents, 0, 6) == 6
		and LayeredRank.short_ancestor(parents, 0, 7) == 11
		and LayeredRank.short_ancestor(parents, 7, 0) == 11
		and LayeredRank.short_ancestor(parents, 10, 9) == 11
		and LayeredRank.short_ancestor(parents, 9, 10) == 11
}

# The first width-1 edges of a rectangular mesh need not have
# uniform spans. Verify the same optimum, including the simplex tie
# at height-1 columns, on both sides of a square.
expect {
	[(3.U64, 7.U64), (4, 4), (8, 3), (2, 9), (7, 2), (10, 9)].all(
		|(width, height)| {
			n = width * height
			ids = List.repeat({}, n).map_with_index(|_, i| i)
			right = ids.keep_if(|i| i % width + 1 < width).map(|i| { from: i, to: i + 1 })
			down = ids.take_first(n - width).map(|i| { from: i, to: i + width })
			edges = right.concat(down)
			spans = edges.map_with_index(
				|e, i| if i < width - 1 {
					4 + i % 3
				} else if i < right.len() {
					2
				} else {
					1 + e.from // width % 3
				},
			)
			initial = LayeredRank.initial_ranks(n, edges, spans)
			forest = LayeredRank.tight_forest(n, edges, spans, initial.map(|r| r.to_i64_wrap()))
			expected = LayeredRank.normalize(n, edges, LayeredRank.improve(n, edges, [], spans, forest.ranks, forest.tree))
			LayeredRank.mesh_prefix_ranks(n, edges, spans) == Some(expected) and LayeredGrid.rank({ n, edges, weights: [], spans }) == Ranked(expected) and LayeredRank.rank(n, edges, [], spans) == expected
		},
	)
}

# A different edge order, an extra tight edge or unequal slack can
# change the pivot sequence. A nonunit weight changes the first cut.
expect {
	right = [0.U64, 1, 3, 4, 6, 7].map(|i| { from: i, to: i + 1 })
	down = [0.U64, 1, 2, 3, 4, 5].map(|i| { from: i, to: i + 3 })
	edges = right.concat(down)
	spans = [3.U64, 3]
	weights = List.repeat(1.F64, 6).append(5)
	LayeredRank.mesh_prefix_ranks(9, right.concat(down.rev()), spans) == None
		and LayeredRank.mesh_prefix_ranks(9, edges, [3, 3, 1, 1, 2]) == None
		and LayeredRank.mesh_prefix_ranks(9, edges, [3, 3, 3]) == None
		and LayeredRank.rank(9, edges, weights, spans) != LayeredRank.rank(9, edges, [], spans)
}
