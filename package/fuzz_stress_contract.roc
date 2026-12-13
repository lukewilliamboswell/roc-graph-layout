app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import StressLayout
import StressKernel
import Paths

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

finite_point = |p| F64.is_finite(p.x) and F64.is_finite(p.y)

# Compare every exact distance against an independent traversal.
# Include units for which only the shortest distances stay finite.
check_distances = |graph, unit| {
	n = graph.nodes.len()
	adj = Paths.adjacency(n, graph.edges)
	# Derive each neighbor list directly from the original edges.
	# The BFS reference below also depends on this index.
	for i in 0..<n {
		var $neighbors = []
		for edge in graph.edges {
			if edge.from != edge.to {
				if edge.from == i {
					$neighbors = $neighbors.append(edge.to)
				} else if edge.to == i {
					$neighbors = $neighbors.append(edge.from)
				}
			}
		}
		if Paths.neighbors_of(adj, i) != $neighbors {
			crash "neighbor order differs from edge order"
		}
	}
	table = StressKernel.exact_table(adj, unit, Paths.components(adj))
	var $terms = 0.F64
	var $work = StressKernel.workspace(table.sparse)
	for i in 0..<n {
		d = Paths.bfs_distances(adj, i)
		for j in (i + 1)..<n {
			if F64.is_finite((d.get(j) ?? F64.infinity) * unit) {
				$terms = $terms + 1
			}
		}
		if !table.rows.is_empty() {
			row = table.rows.get(i) ?? crash "missing exact row"
			$work = StressKernel.load_row(table, $work, row, i)
			for k in row.start..<row.stop {
				j = table.members.get(k) ?? crash "missing exact member"
				if k == row.here {
					if i != j {
						crash "exact row lost its source"
					}
				} else if StressKernel.distance(table, $work, row, k, j) != (d.get(j) ?? F64.infinity) * unit {
					crash "exact distance differs from breadth-first search"
				}
			}
		}
	}
	if table.terms != $terms {
		crash "wrong number of contributing pairs"
	}
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	# Exercise spans crossing block boundaries and arbitrary forests
	# without running the full iterative solver on every larger tree.
	if byte_at(bytes, 1) >= 224 {
		count = 16 + (byte_at(bytes, 0) % 64).to_u64()
		links = Paths.indices_up_to(count - 1).map(
			|i| { from: byte_at(bytes, i + 2).to_u64() % (i + 1), to: i + 1 },
		)
		if byte_at(bytes, 1) >= 248 {
			extra = Paths.indices_up_to(1 + byte_at(bytes, 2).to_u64() % 10).map(
				|i| { from: i, to: (i + 2 + byte_at(bytes, i + 3).to_u64()) % count },
			)
			graph = { nodes: List.repeat({}, count), edges: links.concat(extra) }
			check_distances(graph, 0.1)
			check_distances(graph, F64.highest / 3)
		}
		forest = links.keep_if(|e| byte_at(bytes, e.to + 2) % 13 != 12)
		tree_graph = { nodes: List.repeat({}, count), edges: forest }
		check_distances(tree_graph, 0.1)
		# Vary the last hop distance whose product stays finite.
		limit = 2 + (byte_at(bytes, 3) % 21).to_f64()
		check_distances(tree_graph, F64.highest / limit)
	}
	# Shuffle a proper interval order. Its rightmost neighbors
	# never move left. An additional long edge tests rejection.
	if byte_at(bytes, 1) >= 208 and byte_at(bytes, 1) < 224 {
		node = |i| (i * 31 + byte_at(bytes, 2).to_u64()) % 53
		var $right = 0.U64
		var $edges = []
		for i in 0.U64..<53 {
			$right = $right.max(i + 5 + byte_at(bytes, 3 + i).to_u64() % 8).min(52)
			for j in (i + 1)..<($right + 1) {
				$edges = $edges.append({ from: node(j), to: node(i) })
			}
		}
		if byte_at(bytes, 1) % 2 == 1 {
			$edges = $edges.append({ from: node(0), to: node(52) })
		}
		wide = { nodes: List.repeat({}, 53), edges: $edges }
		check_distances(wide, 0.25)
		check_distances(wide, F64.highest / (2 + (byte_at(bytes, 0) % 10).to_f64()))
	}
	# Compare both sides of the two-hop threshold, sometimes
	# repeating edges to make raw degrees misleading.
	if byte_at(bytes, 1) >= 160 and byte_at(bytes, 1) < 192 {
		count = 4 + (byte_at(bytes, 0) % 21).to_u64()
		edges_dense = Paths.indices_up_to(count).join_map(|i| Paths.indices_up_to(i).keep_if(|j| byte_at(bytes, i * (i - 1) // 2 + j + 2) % 4 != 1).map(|j| { from: i, to: j }))
		duplicates = edges_dense.keep_if(|e| e.to % 2 == 0).map(|e| { from: e.to, to: e.from })
		check_distances({ nodes: List.repeat({}, count), edges: edges_dense.concat(duplicates) }, 0.25)
	}
	node_count = 1 + (byte_at(bytes, 0) % 7).to_u64()
	edge_count = (byte_at(bytes, 1) % 13).to_u64()
	nodes = List.repeat({}, node_count).map_with_index(
		|_, i| {
			width: (1 + byte_at(bytes, 2 + i * 2) % 40).to_f64(),
			height: (1 + byte_at(bytes, 3 + i * 2) % 40).to_f64(),
		},
	)
	edge_base = 2 + node_count * 2
	random_edges = List.repeat({}, edge_count).map_with_index(
		|_, i| {
			from: byte_at(bytes, edge_base + i * 2).to_u64() % node_count,
			to: byte_at(bytes, edge_base + i * 2 + 1).to_u64() % node_count,
		},
	)
	# Alternate between one connected path, interleaved even and odd
	# components, and arbitrary graphs that may have isolated nodes.
	mixed = match byte_at(bytes, 0) / 96 {
		0 => List.repeat(0, node_count - 1).map_with_index(|_, i| { from: i, to: i + 1 }).concat(random_edges)
		1 => {
			chains = List.repeat(0, node_count.max(2) - 2).map_with_index(|_, i| { from: i, to: i + 2 })
			chains.concat(random_edges.keep_if(|edge| edge.from % 2 == edge.to % 2))
		}
		_ => random_edges
	}
	# A folded order puts distant source indices next to each other.
	p = |i| if i % 2 == 0 {
		i / 2
	} else {
		node_count - 1 - i / 2
	}
	edges = match byte_at(bytes, 1) / 32 {
		2 => Paths.indices_up_to(node_count - 1).map(|i| { from: p(i), to: p(i + 1) })
		4 => Paths.indices_up_to(node_count).map(|i| { from: p(i), to: p((i + 1) % node_count) })
		6 => Paths.indices_up_to(node_count - 1).map(
			|i| {
				hub = if i == 0 {
					0
				} else {
					byte_at(bytes, edge_base + i).to_u64() % 2
				}
				{ from: p(hub), to: p(i + 1) }
			},
		)
		7 => Paths.indices_up_to(node_count - 1).map(|i| { from: p(byte_at(bytes, edge_base + i).to_u64() % (i + 1)), to: p(i + 1) })
		_ => mixed
	}
	args_base = edge_base + edge_count * 2
	pin = {
		node: byte_at(bytes, args_base).to_u64() % node_count,
		x: byte_at(bytes, args_base + 1).to_f64() - 128,
		y: byte_at(bytes, args_base + 2).to_f64() - 128,
	}
	hints = List.repeat({}, node_count).map_with_index(
		|_, i| {
			x: byte_at(bytes, args_base + 3 + i * 2).to_f64(),
			y: byte_at(bytes, args_base + 4 + i * 2).to_f64(),
		},
	)
	args = { seed: byte_at(bytes, args_base + 3 + node_count * 2).to_u32(), hints }
	spec = { nodes, edges }
	check_distances(
		spec,
		if byte_at(bytes, 0) % 2 == 0 {
			F64.highest
		} else {
			0.1
		},
	)
	base_settings = { ..StressLayout.stress_defaults, max_iterations: 24, pins: [pin] }
	exact_settings = { ..base_settings, mode: Exact }
	pivot_settings = { ..base_settings, mode: Pivots(1 + byte_at(bytes, args_base + 4 + node_count * 2).to_u64() % node_count) }
	hint_settings = { ..exact_settings, max_iterations: 0 }

	match (StressLayout.prepare_stress(spec, exact_settings), StressLayout.prepare_stress(spec, pivot_settings), StressLayout.prepare_stress(spec, hint_settings)) {
		(Ok(exact), Ok(pivot), Ok(hint_prepared)) => {
			exact_result = StressLayout.run_stress(exact, args)
			repeated = StressLayout.run_stress(exact, args)
			pivot_result = StressLayout.run_stress(pivot, args)
			hinted = StressLayout.place_stress(hint_prepared, args)
			one_call = StressLayout.layout_stress(spec, exact_settings, args)
			pinned = exact_result.layout.positions.get(pin.node) ?? { x: pin.x + 1, y: pin.y + 1 }
			hints_honored = hinted.positions.fold_with_index(
				True,
				|ok, position, i| {
					expected = if i == pin.node {
						{ x: pin.x, y: pin.y }
					} else {
						hints.get(i) ?? position
					}
					ok and position == expected
				},
			)
			aligned = exact_result.layout.positions.len() == node_count
				and exact_result.components.len() == node_count
				and exact_result.layout.routes.len() == edges.len()
				and pivot_result.layout.positions.len() == node_count
				and pivot_result.components == exact_result.components
			finite = exact_result.layout.positions.all(finite_point)
				and pivot_result.layout.positions.all(finite_point)
				and F64.is_finite(exact_result.layout.bounds.x)
				and F64.is_finite(exact_result.layout.bounds.y)
				and F64.is_finite(exact_result.layout.bounds.width)
				and F64.is_finite(exact_result.layout.bounds.height)
			if !aligned {
				crash "stress output lost source alignment or exact/pivot components differ"
			} else if !finite {
				crash "stress layout returned non-finite geometry"
			} else if pinned.x != pin.x or pinned.y != pin.y {
				crash "stress layout moved a pinned node"
			} else if !hints_honored {
				crash "zero-iteration stress placement did not honor full finite hints"
			} else if exact_result != repeated or one_call != Ok(exact_result) {
				crash "stress layout is nondeterministic or differs from prepared layout"
			} else {
				Fuzz.keep
			}
		}
		_ => crash "bounded valid stress input failed preparation"
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "shuffled interval order", revision: "1", make: || [1, 208, 4, 2, 3, 7] }),
		Fuzz.example({ name: "interval order with an outside chord", revision: "1", make: || [2, 209, 9] }),
		Fuzz.example({ name: "tree with shortcuts", revision: "1", make: || [32, 248, 7, 1, 0, 3, 4, 1, 6, 4] }),
		Fuzz.example({ name: "dense with repeated neighbors", revision: "1", make: || [8, 162, 0, 0, 1, 1, 2, 3, 1, 0] }),
		Fuzz.example({ name: "branching tree", revision: "1", make: || [6, 224, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2] }),
		Fuzz.example({ name: "folded path", revision: "1", make: || [6, 64] }),
		Fuzz.example({ name: "cycle", revision: "1", make: || [5, 128] }),
		Fuzz.example({ name: "two hubs", revision: "1", make: || [6, 192, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1] }),
		Fuzz.example({ name: "interleaved components", revision: "1", make: || [132, 0] }),
		Fuzz.example({ name: "isolated nodes", revision: "1", make: || [202, 0] }),
	],
	name: "graph-layout-stress-contract",
	generator: Fuzz.list(Fuzz.u8, 96),
	test,
	show: |input| Str.inspect(input),
})
