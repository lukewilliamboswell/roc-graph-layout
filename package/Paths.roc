## Internal graph-traversal kit shared by the stress, radial, and force
## layouts: BFS hop distances, connected components, and farthest-point
## pivot sampling. Everything is deterministic, flat, and index-addressed —
## adjacency is compressed once at build time and passed to every traversal.
Paths :: {}.{

	## Compressed adjacency in deterministic edge order, both directions,
	## self-loops skipped: `offsets.len()` equals node count plus one, and
	## the neighbors of node `i` are `neighbors[offsets[i] .. offsets[i + 1]]`.
	## (The slot list is named `neighbors` because `targets` is a reserved
	## word in Roc.)
	Adjacency : { offsets : List(U64), neighbors : List(U64) }

	## `[0, 1, .., n - 1]`, the building block for walking a bounded range.
	indices_up_to : U64 -> List(U64)
	indices_up_to = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## Build compressed adjacency from an edge list in O(n + m). Each kept
	## edge contributes both directions, placed in edge order per endpoint.
	## Self-loops and edges with out-of-range endpoints are skipped
	## defensively so every well-typed input yields a valid structure.
	adjacency : U64, List({ from : U64, to : U64 }) -> Paths.Adjacency
	adjacency = |node_count, edges| {
		# Store each node's degree in its end slot. Replace it with
		# the start of the node's range, then advance it once for
		# each neighbor. The final cursors are the offsets we return.
		var $offsets = List.repeat(0.U64, node_count + 1)
		for edge in edges {
			if edge.from < node_count and edge.to < node_count and edge.from != edge.to {
				a = edge.from + 1
				b = edge.to + 1
				$offsets = $offsets.set(a, ($offsets.get(a) ?? 0) + 1) ?? []
				$offsets = $offsets.set(b, ($offsets.get(b) ?? 0) + 1) ?? []
			}
		}
		var $total = 0.U64
		for i in 1..<(node_count + 1) {
			degree = $offsets.get(i) ?? crash "missing degree"
			$offsets = $offsets.set(i, $total) ?? []
			$total = $total + degree
		}
		var $neighbors = List.repeat(0.U64, $total)
		# Both passes admit the same edges in source order. Every
		# write therefore consumes a slot reserved by the first pass.
		for edge in edges {
			if edge.from < node_count and edge.to < node_count and edge.from != edge.to {
				a = edge.from + 1
				b = edge.to + 1
				from_slot = $offsets.get(a) ?? crash "missing source cursor"
				to_slot = $offsets.get(b) ?? crash "missing destination cursor"
				$neighbors = $neighbors.set(from_slot, edge.to) ?? []
				$neighbors = $neighbors.set(to_slot, edge.from) ?? []
				$offsets = $offsets.set(a, from_slot + 1) ?? []
				$offsets = $offsets.set(b, to_slot + 1) ?? []
			}
		}
		{ offsets: $offsets, neighbors: $neighbors }
	}

	# Parallel edges affect the physical unit, which the caller has
	# already computed. For hop distances a neighbor is needed only
	# once. Avoid allocating another graph when all neighbors differ.
	distinct_neighbors : Paths.Adjacency -> Paths.Adjacency
	distinct_neighbors = |adj| {
		n = Paths.node_count_of(adj)
		var $seen = List.repeat(n, n)
		var $count = 0.U64
		for i in 0..<n {
			start = adj.offsets.get(i) ?? 0
			stop = adj.offsets.get(i + 1) ?? 0
			for k in start..<stop {
				j = adj.neighbors.get(k) ?? crash "missing neighbor"
				if $seen.get(j) != Ok(i) {
					$seen = $seen.set(j, i) ?? []
					$count = $count + 1
				}
			}
		}
		if $count == adj.neighbors.len() {
			return adj
		}
		# Use a fresh generation for each row. All neighbors are
		# valid source indices, so every marker has an allocated slot.
		var $offsets = List.with_capacity(n + 1)
		var $neighbors = List.with_capacity($count)
		for i in 0..<n {
			$offsets = $offsets.append($neighbors.len())
			start = adj.offsets.get(i) ?? 0
			stop = adj.offsets.get(i + 1) ?? 0
			for k in start..<stop {
				j = adj.neighbors.get(k) ?? crash "missing neighbor"
				if $seen.get(j) != Ok(n + 1 + i) {
					$seen = $seen.set(j, n + 1 + i) ?? []
					$neighbors = $neighbors.append(j)
				}
			}
		}
		{ offsets: $offsets.append($neighbors.len()), neighbors: $neighbors }
	}

	# Count every vertex, even when a caller only measures distances
	# between some of them. The index must have distinct neighbors.
	HopBound : { count : U64, minimum : U64 }
	hop_bounds : Adjacency, { labels : List(U64), count : U64 } -> List(HopBound)
	hop_bounds = |adj, parts| {
		n = parts.labels.len()
		var $bounds = List.repeat({ count: 0.U64, minimum: n }, parts.count)
		for i in 0..<n {
			c = parts.labels.get(i) ?? crash "missing component"
			bound = $bounds.get(c) ?? crash "missing component bound"
			degree = (adj.offsets.get(i + 1) ?? 0) - (adj.offsets.get(i) ?? 0)
			$bounds = $bounds.set(c, { count: bound.count + 1, minimum: bound.minimum.min(degree) }) ?? []
		}
		$bounds
	}

	# Two nonadjacent vertices can only have neighbors among the
	# other count-2 vertices. If their degrees sum to more, they
	# share a neighbor. Visiting just the source then suffices:
	# every other member still unseen is exactly two hops away.
	search_limit : Adjacency, { bounds : List(HopBound), labels : List(U64), source : U64 } -> U64
	search_limit = |adj, { bounds, labels, source }| {
		c = labels.get(source) ?? crash "missing component"
		bound = bounds.get(c) ?? crash "missing component bound"
		degree = (adj.offsets.get(source + 1) ?? 0) - (adj.offsets.get(source) ?? 0)
		if degree + bound.minimum >= bound.count - 1 {
			1
		} else {
			bound.count
		}
	}

	## Node count recovered from the offsets list, tolerating an empty list.
	node_count_of : Paths.Adjacency -> U64
	node_count_of = |adj| {
		if adj.offsets.is_empty() {
			0
		} else {
			adj.offsets.len() - 1
		}
	}

	## The neighbors of one node in deterministic edge order.
	neighbors_of : Paths.Adjacency, U64 -> List(U64)
	neighbors_of = |adj, node| {
		start = adj.offsets.get(node) ?? 0
		stop = adj.offsets.get(node + 1) ?? start
		Paths.indices_up_to(stop - start).map(|j| adj.neighbors.get(start + j) ?? 0)
	}

	## Unweighted hop distance from `source` to every node in O(n + m):
	## `F64.infinity` for unreachable nodes, 0 for the source itself. An
	## out-of-range source yields all infinity.
	bfs_distances : Paths.Adjacency, U64 -> List(F64)
	bfs_distances = |adj, source| {
		node_count = Paths.node_count_of(adj)
		var $distances = List.repeat(F64.infinity, node_count)
		if source >= node_count {
			return $distances
		}
		# Mark on enqueue. Every neighbor in the adjacency is a node
		# index and enters the queue at most once.
		var $queue = List.with_capacity(node_count)
		$queue = $queue.append(source)
		$distances = $distances.set(source, 0) ?? []
		var $cursor = 0.U64
		while $cursor < $queue.len() {
			node = $queue.get($cursor) ?? crash "missing queued node"
			$cursor = $cursor + 1
			level = ($distances.get(node) ?? crash "missing queue distance") + 1
			start = adj.offsets.get(node) ?? crash "missing neighbor start"
			end = adj.offsets.get(node + 1) ?? crash "missing neighbor end"
			for i in start..<end {
				neighbor = adj.neighbors.get(i) ?? crash "missing neighbor"
				if $distances.get(neighbor) == Ok(F64.infinity) {
					$distances = $distances.set(neighbor, level) ?? []
					$queue = $queue.append(neighbor)
				}
			}
		}
		$distances
	}

	## Connected components in order of the first node in each component.
	## Mark nodes on enqueue, so one queue of n slots handles every component
	## and each undirected edge is visited twice in total.
	components : Paths.Adjacency -> { labels : List(U64), count : U64 }
	components = |adj| {
		n = Paths.node_count_of(adj)
		var $labels = List.repeat(n, n)
		var $queue = List.with_capacity(n)
		var $cursor = 0.U64
		var $count = 0.U64
		var $root = 0.U64
		while $root < n {
			if $labels.get($root) == Ok(n) {
				$labels = $labels.set($root, $count) ?? []
				$queue = $queue.append($root)
				while $cursor < $queue.len() {
					node = $queue.get($cursor) ?? crash "missing queued node"
					$cursor = $cursor + 1
					var $slot = adj.offsets.get(node) ?? 0
					while $slot < (adj.offsets.get(node + 1) ?? 0) {
						neighbor = adj.neighbors.get($slot) ?? n
						if $labels.get(neighbor) == Ok(n) {
							$labels = $labels.set(neighbor, $count) ?? []
							$queue = $queue.append(neighbor)
						}
						$slot = $slot + 1
					}
				}
				$count = $count + 1
			}
			$root = $root + 1
		}
		{ labels: $labels, count: $count }
	}

	## `min(k, node_count)` pivots by farthest-point sampling in
	## O(k * (n + m)). Pivot 0 is node 0 — the design fixes the start for
	## determinism — and each next pivot is the node maximizing its minimum
	## BFS distance to all chosen pivots, ties broken toward the lowest
	## index. Unreachable (infinite) distances count as farthest, so later
	## pivots reach into disconnected components.
	## Keep each traversal for the solver. Choosing the next pivot needs
	## the unscaled distances even when the drawing has a zero unit length.
	pivot_rows : Paths.Adjacency, U64 -> { nodes : List(U64), hops : List(List(F64)) }
	pivot_rows = |adj, k| {
		n = Paths.node_count_of(adj)
		count = k.min(n)
		var $nodes = List.with_capacity(count)
		var $rows = List.with_capacity(count)
		var $nearest = List.repeat(F64.infinity, n)
		var $source = 0.U64
		for i in 0..<count {
			row = Paths.bfs_distances(adj, $source)
			$nodes = $nodes.append($source)
			$rows = $rows.append(row)
			if i + 1 < count {
				var $best = 0 - 1.F64
				for j in 0..<n {
					d = ($nearest.get(j) ?? F64.infinity).min(row.get(j) ?? F64.infinity)
					$nearest = $nearest.set(j, d) ?? []
					if d > $best {
						$best = d
						$source = j
					}
				}
			}
		}
		{ nodes: $nodes, hops: $rows }
	}
}

## A triangle yields symmetric neighbor lists in edge order.
expect {
	adj = Paths.adjacency(3, [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }])
	adj.offsets == [0, 2, 4, 6]
		and adj.neighbors == [1, 2, 0, 2, 1, 0]
}

## Self-loops are skipped; parallel edges appear twice per endpoint.
expect {
	adj = Paths.adjacency(2, [{ from: 0, to: 0 }, { from: 0, to: 1 }, { from: 0, to: 1 }])
	adj.offsets == [0, 2, 4]
		and adj.neighbors == [1, 1, 0, 0]
}

## Edges with out-of-range endpoints are skipped defensively.
expect {
	adj = Paths.adjacency(2, [{ from: 0, to: 5 }, { from: 7, to: 1 }, { from: 1, to: 0 }])
	adj.offsets == [0, 1, 2]
		and adj.neighbors == [1, 0]
}

## The empty graph builds a valid, empty adjacency.
expect {
	adj = Paths.adjacency(0, [])
	adj.offsets == [0]
		and adj.neighbors == []
		and Paths.bfs_distances(adj, 0) == []
		and Paths.components(adj) == { labels: [], count: 0 }
		and Paths.pivot_rows(adj, 3).nodes == []
}

## BFS on a path graph counts hops from the source.
expect {
	adj = Paths.adjacency(4, [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }])
	Paths.bfs_distances(adj, 0) == [0, 1, 2, 3]
}

## A disconnected node is at infinite distance.
expect {
	adj = Paths.adjacency(3, [{ from: 0, to: 1 }])
	distances = Paths.bfs_distances(adj, 0)
	distances.get(0) == Ok(0)
		and distances.get(1) == Ok(1)
		and distances.get(2) == Ok(F64.infinity)
}

## An out-of-range source yields all infinity.
expect {
	adj = Paths.adjacency(2, [{ from: 0, to: 1 }])
	Paths.bfs_distances(adj, 9) == [F64.infinity, F64.infinity]
}

## BFS is deterministic: the same adjacency gives the same distances.
expect {
	adj = Paths.adjacency(4, [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }])
	Paths.bfs_distances(adj, 2) == Paths.bfs_distances(adj, 2)
}

## Two triangles and an isolated node form three components, labeled in
## order of each component's lowest node index.
expect {
	edges = [
		{ from: 0, to: 1 },
		{ from: 1, to: 2 },
		{ from: 2, to: 0 },
		{ from: 4, to: 5 },
		{ from: 5, to: 6 },
		{ from: 6, to: 4 },
	]
	adj = Paths.adjacency(7, edges)
	Paths.components(adj) == { labels: [0, 0, 0, 1, 2, 2, 2], count: 3 }
}

## Farthest-point sampling on a path graph picks the far end second.
expect {
	adj = Paths.adjacency(5, [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }])
	Paths.pivot_rows(adj, 2).nodes == [0, 4]
}

## Requesting more pivots than nodes returns one pivot per node, and zero
## pivots returns none.
expect {
	adj = Paths.adjacency(3, [{ from: 0, to: 1 }, { from: 1, to: 2 }])
	Paths.pivot_rows(adj, 10).nodes.len() == 3
		and Paths.pivot_rows(adj, 0).nodes == []
}

## On a disconnected graph the second pivot lands in the unreachable
## component, because infinite min-distance counts as farthest.
expect {
	adj = Paths.adjacency(4, [{ from: 0, to: 1 }, { from: 2, to: 3 }])
	Paths.pivot_rows(adj, 2).nodes == [0, 2]
}

## Pivot selection is deterministic, with ties toward the lowest index.
expect {
	adj = Paths.adjacency(3, [{ from: 0, to: 1 }, { from: 0, to: 2 }])
	Paths.pivot_rows(adj, 2).nodes == Paths.pivot_rows(adj, 2).nodes
		and Paths.pivot_rows(adj, 2).nodes == [0, 1]
}

## Skipping a node already in the queue preserves component numbering.
expect {
	adj = Paths.adjacency(8, [{ from: 6, to: 2 }, { from: 2, to: 0 }, { from: 0, to: 6 }, { from: 1, to: 7 }, { from: 7, to: 1 }])
	Paths.components(adj) == { labels: [0, 1, 0, 2, 3, 4, 0, 1], count: 5 }
}

## Reverse endpoints, duplicates and skipped edges must leave the
## same neighbor order at each endpoint, including empty ranges.
expect {
	edges = [{ from: 3, to: 0 }, { from: 3, to: 5 }, { from: 0, to: 0 }, { from: 2, to: 3 }, { from: 4, to: 0 }, { from: 0, to: 3 }, { from: 9, to: 2 }]
	Paths.adjacency(5, edges) == { offsets: [0, 3, 3, 4, 7, 8], neighbors: [3, 4, 3, 3, 0, 2, 0, 0] }
		and Paths.adjacency(0, edges) == { offsets: [0], neighbors: [] }
}
