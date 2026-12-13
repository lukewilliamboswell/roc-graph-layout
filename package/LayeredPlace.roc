import EdgeIndex
import LayeredBalance
import LayeredOrder
import LayeredRank

## Internal coordinate assignment steps for the layered family: the
## vertical alignment and horizontal compaction of one Brandes-Kopf
## candidate. Both reproduce the reference definitions in `Layered` exactly
## while reading each edge a constant number of times per candidate.
LayeredPlace :: {}.{

	## Each node's layer index and position in it; nodes in no layer get
	## the layer count.
	Positions : { layer_of : List(U64), pos : List(U64) }

	positions : U64, List(List(U64)) -> Positions
	positions = |size, layers| {
		var $layer_of = List.repeat(layers.len(), size)
		var $pos = List.repeat(0, size)
		for i in 0..<layers.len() {
			layer = layers.get(i) ?? []
			for p in 0..<layer.len() {
				v = layer.get(p) ?? 0
				if v < size {
					$layer_of = $layer_of.set(v, i) ?? []
					$pos = $pos.set(v, p) ?? []
				}
			}
		}
		{ layer_of: $layer_of, pos: $pos }
	}

	## Edges marked as type-1 conflicts: an ordinary segment between adjacent
	## layers that strictly crosses an inner segment (both ends virtual) of
	## the same layer pair. Alignment never follows a marked segment.
	conflicts : List(List(U64)), Positions, U64, List({ from : U64, to : U64 }), LayeredRank.Adjacency, LayeredRank.Adjacency -> List(Bool)
	conflicts = |layers, at, real_count, edges, outgoing, incoming| {
		var $marked = List.repeat(False, edges.len())
		none = layers.len()
		if layers.len() >= 2 {
			for t in 0..<(layers.len() - 1) {
				upper = layers.get(t) ?? []
				# Segments of this gap: edge, upper position, lower position, inner.
				var $segments = []
				for u in upper {
					up = at.pos.get(u) ?? 0
					for e in LayeredRank.edges_of(outgoing, u) {
						w = (edges.get(e) ?? { from: 0, to: 0 }).to
						if (at.layer_of.get(w) ?? none) == t + 1 {
							$segments = $segments.append({ edge: e, up, lp: at.pos.get(w) ?? 0, inner: u >= real_count and w >= real_count })
						}
					}
					for e in LayeredRank.edges_of(incoming, u) {
						w = (edges.get(e) ?? { from: 0, to: 0 }).from
						if (at.layer_of.get(w) ?? none) == t + 1 {
							$segments = $segments.append({ edge: e, up, lp: at.pos.get(w) ?? 0, inner: u >= real_count and w >= real_count })
						}
					}
				}
				segments = $segments
				count = upper.len()
				# Largest inner lower position strictly left of each upper
				# position, smallest strictly right.
				var $max_at = List.repeat(-1.I64, count)
				var $min_at = List.repeat(-1.I64, count)
				for s in segments {
					if s.inner {
						lp = s.lp.to_i64_wrap()
						current_max = $max_at.get(s.up) ?? -1
						if lp > current_max {
							$max_at = $max_at.set(s.up, lp) ?? []
						}
						current_min = $min_at.get(s.up) ?? -1
						if current_min < 0 or lp < current_min {
							$min_at = $min_at.set(s.up, lp) ?? []
						}
					}
				}
				var $max_before = List.repeat(-1.I64, count)
				var $running_max = -1.I64
				for x in 0..<count {
					$max_before = $max_before.set(x, $running_max) ?? []
					$running_max = $running_max.max($max_at.get(x) ?? -1)
				}
				var $min_after = List.repeat(-1.I64, count)
				var $running_min = -1.I64
				for k in 0..<count {
					x = count - 1 - k
					$min_after = $min_after.set(x, $running_min) ?? []
					here = $min_at.get(x) ?? -1
					if here >= 0 and ($running_min < 0 or here < $running_min) {
						$running_min = here
					}
				}
				max_before = $max_before
				min_after = $min_after
				for s in segments {
					if !s.inner {
						lp = s.lp.to_i64_wrap()
						left = max_before.get(s.up) ?? -1
						right = min_after.get(s.up) ?? -1
						if left > lp or (right >= 0 and right < lp) {
							$marked = $marked.set(s.edge, True) ?? []
						}
					}
				}
			}
		}
		$marked
	}

	# Reflecting the layer order or reversing every row preserves strict
	# crossings. All four alignments use the same marked edges and adjacency.
	Alignment : {
		size : U64,
		edges : List({ from : U64, to : U64 }),
		incoming : LayeredRank.Adjacency,
		outgoing : LayeredRank.Adjacency,
		marked : List(Bool),
	}

	alignment : U64, List(List(U64)), U64, List({ from : U64, to : U64 }) -> Alignment
	alignment = |node_total, layers, real_count, edges| {
		size = edges.fold(node_total, |acc, e| acc.max(e.from + 1).max(e.to + 1))
		outgoing = LayeredRank.adjacency(size, edges, True)
		incoming = LayeredRank.adjacency(size, edges, False)
		marked = if real_count == size {
			# Only segments between two virtual nodes can block alignment.
			[]
		} else {
			LayeredPlace.conflicts(layers, LayeredPlace.positions(size, layers), real_count, edges, outgoing, incoming)
		}
		{ size, edges, incoming, outgoing, marked }
	}

	## One Brandes-Kopf vertical alignment: each node aligns with the median
	## of its neighbors in the layer above when that segment is unmarked and
	## alignment stays left-to-right monotone within the layer. Returns each
	## node's block root (the block's topmost node).
	block_roots : U64, List(List(U64)), U64, List({ from : U64, to : U64 }) -> List(U64)
	block_roots = |node_total, layers, real_count, edges| {
		LayeredPlace.align(node_total, layers, LayeredPlace.alignment(node_total, layers, real_count, edges))
	}

	align : U64, List(List(U64)), Alignment -> List(U64)
	align = |node_total, layers, { size, edges, incoming, outgoing, marked }| {
		at = LayeredPlace.positions(size, layers)
		none = layers.len()
		var $root = List.repeat(0, node_total).map_with_index(|_, i| i)
		var $align = $root
		# Per-node scratch: the node whose neighbor list last saw it, and
		# whether any edge from it to that node is marked.
		var $seen = List.repeat(size, size)
		var $flag = List.repeat(False, size)
		for t in 1..<layers.len().max(1) {
			layer = layers.get(t) ?? []
			var $taken = -1.I64
			for v in layer {
				# Most nodes have only one distinct neighbor on the previous
				# layer. Store it directly until a second neighbor appears.
				var $first = size
				var $neighbors = []
				for side in 0..<2.U64 {
					row = if side == 0 {
						LayeredRank.edges_of(incoming, v)
					} else {
						LayeredRank.edges_of(outgoing, v)
					}
					for e in row {
						edge = edges.get(e) ?? { from: 0, to: 0 }
						u = if edge.to == v {
							edge.from
						} else {
							edge.to
						}
						if (at.layer_of.get(u) ?? none) == t - 1 {
							if ($seen.get(u) ?? size) != v {
								$seen = $seen.set(u, v) ?? []
								$flag = $flag.set(u, False) ?? []
								if $first == size {
									$first = u
								} else {
									if $neighbors.is_empty() {
										$neighbors = $neighbors.append($first)
									}
									$neighbors = $neighbors.append(u)
								}
							}
							if marked.get(e) ?? False {
								$flag = $flag.set(u, True) ?? []
							}
						}
					}
				}
				if $first != size and ($align.get(v) ?? v) == v {
					sorted = LayeredPlace.by_position($neighbors, at.pos)
					d = sorted.len().max(1)
					chosen = LayeredBalance.select_median(
						d,
						True,
						$taken,
						|index| {
							u = sorted.get(index) ?? $first
							{ node: u, position: (at.pos.get(u) ?? 0).to_i64_wrap(), blocked: $flag.get(u) ?? False }
						},
					)
					match chosen {
						None => {}
						Some(choice) => {
							block = $root.get(choice.node) ?? choice.node
							$align = $align.set(choice.node, v) ?? []
							$root = $root.set(v, block) ?? []
							$align = $align.set(v, block) ?? []
							$taken = choice.position
						}
					}
				}
			}
		}
		$root
	}

	## Nodes sorted by ascending position (positions within one layer are
	## distinct, so every correct sort gives the same order).
	by_position : List(U64), List(U64) -> List(U64)
	by_position = |nodes, pos| {
		# Insertion sort for short lists, where it is cheapest and the common
		# already-sorted case is linear; a merge sort for long ones, such as
		# a node fed by a whole wide layer, where insertion sort is quadratic.
		if nodes.len() > 32 {
			return LayeredOrder.sort_by(nodes, |a, b| (pos.get(a) ?? 0) < (pos.get(b) ?? 0))
		}
		var $sorted = nodes
		for i in 1..<nodes.len().max(1) {
			var $j = i
			var $moving = True
			while $moving and $j > 0 {
				a = $sorted.get($j - 1) ?? 0
				b = $sorted.get($j) ?? 0
				if (pos.get(a) ?? 0) > (pos.get(b) ?? 0) {
					$sorted = ($sorted.set($j - 1, b) ?? []).set($j, a) ?? []
					$j = $j - 1
				} else {
					$moving = False
				}
			}
		}
		$sorted
	}

	## Left-compacts one alignment: every block sits as far left as the
	## separation constraints between horizontally adjacent nodes allow —
	## centers at least (width_u + width_v) / 2 + node_gap apart. The
	## constraints between blocks form an acyclic graph, so one pass in
	## topological order reaches the longest-path fixed point the reference
	## relaxation computes; a cyclic constraint set falls back to that
	## bounded relaxation.
	compact_blocks : U64, List(List(U64)), List(U64), List(F64), F64 -> List(F64)
	compact_blocks = |node_total, layers, roots, widths, node_gap| {
		# Each layer contributes one constraint per adjacent pair. Keep the
		# distances in edge order so the same endpoints serve both passes.
		count = layers.fold(0.U64, |n, layer| n + (layer.len().max(1) - 1))
		var $edges = List.with_capacity(count)
		var $gaps = List.with_capacity(count)
		var $loop = False
		for layer in layers {
			for i in 1..<layer.len().max(1) {
				u = layer.get(i - 1) ?? crash "missing left neighbor"
				v = layer.get(i) ?? crash "missing right neighbor"
				left = roots.get(u) ?? u
				right = roots.get(v) ?? v
				$loop = $loop or left == right
				$edges = $edges.append({ from: left, to: right })
				$gaps = $gaps.append(((widths.get(u) ?? 0) + (widths.get(v) ?? 0)) / 2 + node_gap)
			}
		}
		if count == 0 {
			return List.repeat(0.F64, node_total)
		}
		edges = $edges
		gaps = $gaps
		after = LayeredRank.adjacency(node_total, edges, True)
		var $block_x = List.repeat(0.F64, node_total)
		match EdgeIndex.topological_order(node_total, edges, after) {
			Ok(order) if !$loop => {
				for u in order {
					base = $block_x.get(u) ?? 0
					for k in LayeredRank.edges_of(after, u) {
						right = (edges.get(k) ?? crash "missing block edge").to
						pushed = base + (gaps.get(k) ?? crash "missing block separation")
						if right < node_total and pushed > ($block_x.get(right) ?? 0) {
							$block_x = $block_x.set(right, pushed) ?? []
						}
					}
				}
			}
			_ => {
				for _ in 0..<node_total {
					for k in 0..<count {
						edge = edges.get(k) ?? crash "missing block edge"
						pushed = ($block_x.get(edge.from) ?? 0) + (gaps.get(k) ?? crash "missing block separation")
						if edge.to < node_total and pushed > ($block_x.get(edge.to) ?? 0) {
							$block_x = $block_x.set(edge.to, pushed) ?? []
						}
					}
				}
			}
		}
		block_x = $block_x
		List.repeat(0, node_total).map_with_index(|_, v| block_x.get(roots.get(v) ?? v) ?? 0)
	}
}

## A crossing ordinary segment is marked; a parallel one is not.
expect {
	# Layers [[0, 4], [5, 1]] with 4 -> 5 inner (both >= real_count 4) and
	# 0 -> 1 crossing it.
	layers = [[0, 4], [5, 1]]
	edges = [{ from: 0, to: 1 }, { from: 4, to: 5 }]
	at = LayeredPlace.positions(6, layers)
	marks = LayeredPlace.conflicts(layers, at, 4, edges, LayeredRank.adjacency(6, edges, True), LayeredRank.adjacency(6, edges, False))
	marks == [True, False]
}

expect LayeredPlace.by_position([3, 1, 2], [0, 2, 1, 0]) == [3, 2, 1]

## Mirroring either axis keeps the same conflicts. The inner segments
## cross ordinary edges in both directions and share one endpoint.
expect {
	layers = [[0, 4, 1], [5, 2], [3, 6]]
	edges = [{ from: 0, to: 2 }, { from: 4, to: 5 }, { from: 2, to: 1 }, { from: 6, to: 5 }, { from: 3, to: 2 }]
	index = LayeredPlace.alignment(7, layers, 4, edges)
	mirror = layers.map(|row| row.rev())
	index.marked == [True, False, False, False, True]
		and [layers, layers.rev(), mirror, mirror.rev()].all(
			|view| LayeredPlace.alignment(7, view, 4, edges).marked == index.marked
				and LayeredPlace.align(7, view, index) == LayeredPlace.block_roots(7, view, 4, edges),
		)
}

## A single column has no separation constraints, even with empty ranks.
expect LayeredPlace.compact_blocks(3, [[0], [], [1], [2]], [0, 0, 2], [10, 20, 10], 5) == [0, 0, 0]

## Cyclic block orders use the bounded relaxation in layer order.
expect LayeredPlace.compact_blocks(2, [[0, 1], [1, 0]], [0, 1], [10, 20], 5) == [80, 60]

## Compaction keeps adjacent centers apart by half widths plus the gap.
expect LayeredPlace.compact_blocks(3, [[0, 1, 2]], [0, 1, 2], [10, 20, 10], 5) == [0, 20, 40]

## A long neighbor list sorts the same way as by insertion: here a reversed
## layer of forty nodes.
expect {
	nodes = List.repeat(0, 40).map_with_index(|_, i| i)
	pos = nodes.map(|i| 39 - i)
	LayeredPlace.by_position(nodes, pos) == nodes.rev()
}

## A shuffled long list comes out in strictly ascending position.
expect {
	nodes = List.repeat(0, 101).map_with_index(|_, i| i)
	pos = nodes.map(|i| (i * 37) % 101)
	sorted = LayeredPlace.by_position(nodes, pos)
	sorted.len() == 101 and sorted.map(|v| pos.get(v) ?? 0) == nodes
}

## Duplicate links in either direction contribute one neighbor.
## The middle of the three distinct neighbors is node 1.
expect {
	links = [{ from: 2, to: 3 }, { from: 3, to: 2 }, { from: 2, to: 3 }]
	more = [{ from: 3, to: 0 }, { from: 1, to: 3 }]
	layers = [[0, 1, 2], [3]]
	LayeredPlace.block_roots(4, layers, 4, links) == [0, 1, 2, 2]
		and LayeredPlace.block_roots(4, layers, 4, links.concat(more)) == [0, 1, 2, 1]
}
