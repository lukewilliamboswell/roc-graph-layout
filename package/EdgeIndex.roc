## Stable source-indexed adjacency shared by ranking and layout phases.
## Offset tables avoid nested growing lists and preserve input edge order.
EdgeIndex :: {}.{
	Table : { offsets : List(U64), items : List(U64) }

	## Table of `edges` grouped by source (`by_from`) or target. Edges
	## with an endpoint outside `0 ..< node_count` are left out.
	build : U64, List({ from : U64, to : U64 }), Bool -> Table
	build = |node_count, edges, by_from| {
		var $offsets = List.repeat(0, node_count + 1)
		for e in edges {
			key = if by_from {
				e.from
			} else {
				e.to
			}
			if key < node_count and e.from < node_count and e.to < node_count {
				$offsets = $offsets.set(key + 1, ($offsets.get(key + 1) ?? 0) + 1) ?? []
			}
		}
		# Each row cursor starts at the preceding row's end.
		# Advancing the cursors in edge order produces the final
		# end offsets directly, including empty rows.
		var $total = 0.U64
		for i in 1..<(node_count + 1) {
			degree = $offsets.get(i) ?? 0
			$offsets = $offsets.set(i, $total) ?? []
			$total = $total + degree
		}
		var $items = List.repeat(0.U64, $total)
		for i in 0..<edges.len() {
			e = edges.get(i) ?? { from: 0, to: 0 }
			key = if by_from {
				e.from
			} else {
				e.to
			}
			if key < node_count and e.from < node_count and e.to < node_count {
				at = $offsets.get(key + 1) ?? crash "missing edge row"
				$items = $items.set(at, i) ?? []
				$offsets = $offsets.set(key + 1, at + 1) ?? []
			}
		}
		{ offsets: $offsets, items: $items }
	}

	## The edge indices of node `v` in an adjacency table.
	items : Table, U64 -> List(U64)
	items = |adj, v| {
		start = adj.offsets.get(v) ?? 0
		end = adj.offsets.get(v + 1) ?? start
		adj.items.sublist({ start, len: end - start })
	}

	## Kahn's topological order of the non-loop edges, or `Err(Cyclic)`.
	topological_order : U64, List({ from : U64, to : U64 }), Table -> [Ok(List(U64)), Err([Cyclic])]
	topological_order = |node_count, edges, outgoing| {
		var $indegree = List.repeat(0, node_count)
		for e in edges {
			if e.from != e.to and e.to < node_count and e.from < node_count {
				$indegree = $indegree.set(e.to, ($indegree.get(e.to) ?? 0) + 1) ?? []
			}
		}
		var $order = List.with_capacity(node_count)
		for v in 0..<node_count {
			if ($indegree.get(v) ?? 0) == 0 {
				$order = $order.append(v)
			}
		}
		var $head = 0
		while $head < $order.len() {
			u = $order.get($head) ?? 0
			$head = $head + 1
			first = outgoing.offsets.get(u) ?? 0
			end = outgoing.offsets.get(u + 1) ?? first
			for slot in first..<end {
				i = outgoing.items.get(slot) ?? crash "missing outgoing edge"
				e = edges.get(i) ?? { from: 0, to: 0 }
				if e.from != e.to {
					left = ($indegree.get(e.to) ?? 1) - 1
					$indegree = $indegree.set(e.to, left) ?? []
					if left == 0 {
						$order = $order.append(e.to)
					}
				}
			}
		}
		if $order.len() == node_count {
			Ok($order)
		} else {
			Err(Cyclic)
		}
	}

}

## The two directions keep input order independently. Repeated
## edges and loops each receive a slot. Invalid endpoints do not.
expect {
	edges = [{ from: 2, to: 0 }, { from: 2, to: 3 }, { from: 1, to: 1 }, { from: 3, to: 2 }, { from: 0, to: 2 }, { from: 2, to: 0 }]
	EdgeIndex.build(3, edges, True) == { offsets: [0, 1, 2, 4], items: [4, 2, 0, 5] }
		and EdgeIndex.build(3, edges, False) == { offsets: [0, 2, 3, 4], items: [0, 5, 2, 4] }
		and EdgeIndex.build(0, edges, True) == { offsets: [0], items: [] }
}
