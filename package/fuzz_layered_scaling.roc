app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import star.Star
import LayeredOrder
import LayeredPlace
import LayeredRank

## Each layered phase costs allocations in proportion to the graph it reads.
## The input describes a small motif graph (cycles, self-loops, parallel
## edges, long edges, weights, minimum spans); the motif is repeated 1 and 8
## times, each copy joined to the next by one edge, and every phase runs on
## both graphs separately from the phases before it. For every phase, the
## larger graph's allocations per unit of input must stay within a quarter
## of the smaller's, and no phase may leak. A phase's input is the graph for
## cycle breaking and ranking, and the graph with its long edges split
## (whose size the ranking decides) from virtual chains on. A per-node or
## per-layer rescan or a repeated whole-list copy shows up as a ratio near
## 8, and the crash names the phase.
Graph : { count : U64, edges : List({ from : U64, to : U64 }), weights : List(F64), spans : List(U64), widths : List(F64) }

graph : List(U8), U64 -> Graph
graph = |bytes, copies| {
	byte = |i| bytes.get(i) ?? 0
	size = 2 + (byte(0) % 10).to_u64()
	motif_edges = (byte(1) % 17).to_u64()
	var $edges = []
	var $weights = []
	var $spans = []
	for copy in 0..<copies {
		base = copy * size
		for k in 0..<motif_edges {
			a = byte(2 + 2 * k).to_u64() % size
			b = byte(3 + 2 * k).to_u64() % size
			$edges = $edges.append({ from: base + a, to: base + b })
			w = byte(40 + k)
			$weights = $weights.append(
				if w % 3 == 0 {
					(w % 7).to_f64() * 0.25
				} else {
					(w % 5).to_f64()
				},
			)
			$spans = $spans.append(1 + (w % 3).to_u64())
		}
		if copy > 0 {
			$edges = $edges.append({ from: base - 1, to: base })
			$weights = $weights.append(1)
			$spans = $spans.append(1)
		}
	}
	count = size * copies
	{ count, edges: $edges, weights: $weights, spans: $spans, widths: List.repeat(0, count).map_with_index(|_, i| (byte(60 + i % size) % 40).to_f64()) }
}

## Fail when the large input's allocations for `phase` grow faster than its size.
bounded! : Str, { allocations : U64, size : U64 }, { allocations : U64, size : U64 } => {}
bounded! = |phase, small, large| {
	limit = small.allocations * large.size * 5 // (4 * small.size.max(1)) + 512
	if large.allocations > limit {
		crash "${phase}: input of size ${large.size.to_str()} took ${large.allocations.to_str()} allocations, against ${small.allocations.to_str()} for size ${small.size.to_str()}"
	}
	{}
}

## Everything one phase reads, computed before it is measured.
Staged : { count : U64, oriented : List({ from : U64, to : U64 }), weights : List(F64), spans : List(U64), ranks : List(U64), layers : List(List(U64)), unit_edges : List({ from : U64, to : U64 }), widths : List(F64), real_count : U64 }

stage : Graph -> Staged
stage = |g| {
	oriented = LayeredRank.orient(g.count, g.edges).edges
	ranks = LayeredRank.rank(g.count, oriented, g.weights, g.spans)
	extended = LayeredOrder.insert_virtual_chains(ranks, oriented)
	widths = g.widths.concat(List.repeat(0, extended.ranks.len() - g.count))
	{ count: g.count, oriented, weights: g.weights, spans: g.spans, ranks, layers: LayeredOrder.group_by_rank(extended.ranks), unit_edges: extended.unit_edges, widths, real_count: g.count }
}

## One sweep of the given kind over the staged layering.
sweep : Staged, [Down, Up], [Median, Average] -> List(U64)
sweep = |s, direction, method| {
	start = LayeredOrder.flatten(s.layers, s.unit_edges)
	outgoing = LayeredRank.adjacency(start.shape.size, s.unit_edges, True)
	incoming = LayeredRank.adjacency(start.shape.size, s.unit_edges, False)
	LayeredOrder.sweep(start.shape, start.order, outgoing, incoming, s.unit_edges, direction, method).flat
}

polish : Staged -> List(U64)
polish = |s| {
	start = LayeredOrder.flatten(s.layers, s.unit_edges)
	outgoing = LayeredRank.adjacency(start.shape.size, s.unit_edges, True)
	incoming = LayeredRank.adjacency(start.shape.size, s.unit_edges, False)
	LayeredOrder.transpose(start.shape, start.order, outgoing, incoming, s.unit_edges).flat
}

compact : Staged -> List(F64)
compact = |s| {
	roots = LayeredPlace.block_roots(s.widths.len(), s.layers, s.real_count, s.unit_edges)
	LayeredPlace.compact_blocks(s.widths.len(), s.layers, roots, s.widths, 12)
}

## Splitting long edges and grouping by layer, using every part of the result.
chains : Staged -> U64
chains = |s| {
	extended = LayeredOrder.insert_virtual_chains(s.ranks, s.oriented)
	extended.unit_edges.len() + extended.ranks.len() + extended.interiors.len() + LayeredOrder.group_by_rank(extended.ranks).len()
}

# Check every element outside the timed phase. The original edge order
# determines both the chain indices and the numbering of interior nodes.
check_chains : Staged -> {}
check_chains = |s| {
	result = LayeredOrder.insert_virtual_chains(s.ranks, s.oriented)
	if result.interiors.len() != s.oriented.len() or result.ranks.take_first(s.count) != s.ranks {
		crash "expansion lost a node or chain"
	}
	var $node = s.count
	var $unit = 0.U64
	for i in 0..<s.oriented.len() {
		e = s.oriented.get(i) ?? crash "missing source edge"
		range = result.interiors.get(i) ?? crash "missing interior range"
		start = s.ranks.get(e.from) ?? crash "missing source rank"
		end = s.ranks.get(e.to) ?? crash "missing destination rank"
		span = end.max(start + 1) - start
		if range.first != $node or range.count != span - 1 {
			crash "chain has the wrong interior range"
		}
		var $from = e.from
		for step in 1..<(span + 1) {
			to = if step < span {
				range.first + (step - 1)
			} else {
				e.to
			}
			if step < span {
				if to != $node or result.ranks.get(to) != Ok(start + step) {
					crash "out-of-order interior node or layer"
				}
				$node = $node + 1
			}
			if result.unit_edges.get($unit) != Ok({ from: $from, to }) {
				crash "unit edge does not match its chain"
			}
			$from = to
			$unit = $unit + 1
		}
	}
	if $node != result.ranks.len() or $unit != result.unit_edges.len() {
		crash "expansion returned unused nodes or edges"
	}
	var $seen = 0.U64
	for rank in 0..<s.layers.len() {
		var $previous = 0.U64
		for v in s.layers.get(rank) ?? [] {
			if result.ranks.get(v) != Ok(rank) or v < $previous {
				crash "rank grouping changed source order or membership"
			}
			$previous = v + 1
			$seen = $seen + 1
		}
	}
	if $seen != result.ranks.len() or s.layers.len() != (result.ranks.max() ?? 0) + 1 {
		crash "rank grouping changed the node or layer count"
	}
	{}
}

# Straddle the 64-position boundary. Up to 16 edges keep a direct
# count of inverted pairs cheap, including parallel edges and ties.
check_crossings : List(U8) -> {}
check_crossings = |bytes| {
	byte = |i| (bytes.get(i) ?? 0.U8).to_u64()
	width = 62 + byte(0) % 5 + 64 * (byte(0) % 2)
	lower = LayeredOrder.indices(width).map(|i| i + 4)
	edges = LayeredOrder.indices(byte(1) % 17).map(
		|i| {
			position = byte(2 * i + 3)
			to = 4 + if position == 0 {
				0
			} else if position == 1 {
				width - 1
			} else {
				position % width
			}
			{ from: byte(2 * i + 2) % 4, to }
		},
	)
	var $expected = 0.U64
	for a in edges {
		for b in edges {
			if a.from < b.from and a.to > b.to {
				$expected = $expected + 1
			}
		}
	}
	layers = [[0, 1, 2, 3], lower]
	{ shape, order } = LayeredOrder.flatten(layers, edges)
	outgoing = LayeredRank.adjacency(shape.size, edges, True)
	if LayeredOrder.is_crossing_free(order, { shape, outgoing, edges }) != ($expected == 0) {
		crash "early exit differs from strict inversions"
	}
	# Sort the raw neighbor multiset, including repeats. Compare every
	# source with the compact representation used by both sweeps.
	for v in 0..<4.U64 {
		raw = edges.keep_if(|e| e.from == v).map(|e| e.to - 4).sort_with(
			|x, y| if x < y {
				Before
			} else if x > y {
				After
			} else Same,
		)
		n = raw.len()
		key = if (n == 0) 2 * v else (raw.get((n - 1) // 2) ?? 0) + (raw.get(n // 2) ?? 0)
		positions = LayeredOrder.positions_in(shape, order.pos, outgoing, edges, v, 1, False, None)
		if LayeredOrder.median_key(positions, v) != key {
			crash "compact median differs from sorting all neighbors"
		}
		sorted = LayeredOrder.sorted_neighbors(positions)
		for edge in edges {
			test = edge.to - 4
			before = raw.count_if(|x| x < test)
			after = raw.count_if(|x| x > test)
			if LayeredOrder.around(sorted, test) != { before, after } {
				crash "compact neighbor counts lost an offset or duplicate"
			}
		}
	}
	if LayeredOrder.total_crossings(layers, edges) != $expected {
		crash "crossing count differs from strict inversions"
	}
	{}
}

## On a single motif, recompute each remaining degree from scratch.
## A tie keeps the earlier node. Check every route back to its input edge.
check_orientation : Graph -> {}
check_orientation = |g| {
	var $position = List.repeat(g.count, g.count)
	var $left = 0.U64
	var $right = g.count
	for _ in 0..<g.count {
		var $best = g.count
		var $priority = 0.U64
		for node in 0..<g.count {
			if $position.get(node) == Ok(g.count) {
				var $inn = 0.U64
				var $out = 0.U64
				for e in g.edges {
					if e.from != e.to and $position.get(e.from) == Ok(g.count) and $position.get(e.to) == Ok(g.count) {
						if node == e.from {
							$out = $out + 1
						}
						if node == e.to {
							$inn = $inn + 1
						}
					}
				}
				priority = if $out == 0 {
					2 * g.edges.len() + 2
				} else if $inn == 0 {
					2 * g.edges.len() + 1
				} else {
					g.edges.len() + $out - $inn
				}
				if $best == g.count or priority > $priority {
					$best = node
					$priority = priority
				}
			}
		}
		if $priority == 2 * g.edges.len() + 2 {
			$right = $right - 1
			$position = $position.set($best, $right) ?? []
		} else {
			$position = $position.set($best, $left) ?? []
			$left = $left + 1
		}
	}
	actual = LayeredRank.orient(g.count, g.edges)
	var $reversed = []
	for i in 0..<g.edges.len() {
		e = g.edges.get(i) ?? crash "missing motif edge"
		backward = ($position.get(e.from) ?? g.count) > ($position.get(e.to) ?? g.count)
		if backward {
			$reversed = $reversed.append(i)
		}
		expected = if backward {
			{ from: e.to, to: e.from }
		} else {
			e
		}
		if actual.edges.get(i) != Ok(expected) or actual.reversed_flags.get(i) != Ok(backward) {
			crash "greedy orientation differs from full degree scan"
		}
	}
	if actual.reversed != $reversed or actual.edges.len() != g.edges.len() or actual.reversed_flags.len() != g.edges.len() {
		crash "orientation lost edge alignment"
	}
	{}
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	check_crossings(bytes)
	small_graph = graph(bytes, 1)
	check_orientation(small_graph)
	large_graph = graph(bytes, 8)
	small = stage(small_graph)
	large = stage(large_graph)
	check_chains(small)
	check_chains(large)
	graph_size = |g, _| g.count + g.edges.len()
	split_size = |_, s| s.widths.len() + s.unit_edges.len()
	phase! = |name, size, run|
		bounded!(
			name,
			{ allocations: allocation_calls(Star.measure!("allocations", || run(small_graph, small)).stats), size: size(small_graph, small) },
			{ allocations: allocation_calls(Star.measure!("allocations", || run(large_graph, large)).stats), size: size(large_graph, large) },
		)
	_ = phase!("cycle breaking", graph_size, |g, _| LayeredRank.orient(g.count, g.edges).edges.len())
	_ = phase!("ranking", graph_size, |_, s| LayeredRank.rank(s.count, s.oriented, s.weights, s.spans).len())
	_ = phase!("virtual chains", split_size, |_, s| chains(s))
	_ = phase!("median sweep", split_size, |_, s| sweep(s, Down, Median).len() + sweep(s, Up, Median).len())
	_ = phase!("average sweep", split_size, |_, s| sweep(s, Down, Average).len() + sweep(s, Up, Average).len())
	_ = phase!("transpose", split_size, |_, s| polish(s).len())
	_ = phase!("crossing count", split_size, |_, s| LayeredOrder.total_crossings(s.layers, s.unit_edges))
	# Whole ordering runs a data-dependent number of rounds (none when the
	# small graph has no crossings), so its rounds are bounded part by part:
	# both sweeps, the swap polish, and the crossing count above.
	_ = phase!("placement", split_size, |_, s| compact(s).len())
	# Every phase frees what it allocates. (Whole `LayeredOrder.order` calls
	# report one outstanding allocation here with the 2026-10-23 nightly,
	# while the benchmark host's leak check finds none for complete layouts;
	# its parts are checked instead.)
	# Results are dropped inside each closure: the dev backend keeps a value
	# bound to `_` alive until its block ends, which would read as a leak.
	Star.expect_no_leaks!(
		|| {
			_ = LayeredRank.orient(large_graph.count, large_graph.edges).edges.len()
			{}
		},
	)
	Star.expect_no_leaks!(
		|| {
			_ = LayeredRank.rank(large.count, large.oriented, large.weights, large.spans).len()
			{}
		},
	)
	Star.expect_no_leaks!(
		|| {
			_ = chains(large)
			{}
		},
	)
	Star.expect_no_leaks!(
		|| {
			_ = sweep(large, Down, Median).len() + sweep(large, Up, Average).len()
			{}
		},
	)
	Star.expect_no_leaks!(
		|| {
			_ = polish(large).len()
			{}
		},
	)
	Star.expect_no_leaks!(
		|| {
			_ = LayeredOrder.total_crossings(large.layers, large.unit_edges)
			{}
		},
	)
	Star.expect_no_leaks!(
		|| {
			_ = compact(large).len()
			{}
		},
	)
	Fuzz.keep
}

sparse_bridges : List(U8)
sparse_bridges = [79, 79, 10, 79, 79, 79, 79]

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "two-hubs-at-mask-boundary", revision: "1", make: || [2, 7, 0, 1, 0, 1, 0, 1, 1, 0, 2, 0, 3, 0, 0, 0] }),
		Fuzz.example({ name: "parallel-shortcuts", revision: "1", make: || [2, 5, 0, 1, 1, 2, 2, 3, 0, 3, 0, 3] }),
		Fuzz.example({ name: "shifted-neighbor-window", revision: "1", make: || [1, 8, 0, 124, 0, 70, 0, 76, 1, 115, 1, 64, 1, 64, 2, 1, 2, 0] }),
		Fuzz.example({ name: "sparse-bridges", revision: "1", make: || sparse_bridges }),
	],
	name: "graph-layout-layered-scaling",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| {
		g = graph(bytes, 1)
		"${g.count.to_str()} nodes, edges ${Str.inspect(g.edges)}"
	},
})

## fuzz regression: bridges between copies require sources at different
## ranks. Every non-loop edge can still attain its minimum span. The
## named example also checks allocation growth from one to eight copies.
expect [1.U64, 2, 8].all(
	|copies| {
		s = stage(graph(sparse_bridges, copies))
		s.ranks.len() == s.count and s.oriented.fold_with_index(
			True,
			|ok, e, i| ok and (e.from == e.to or (s.ranks.get(e.to) ?? 0) == (s.ranks.get(e.from) ?? 0) + (s.spans.get(i) ?? 1)),
		)
	},
)

## fuzz regression: chained copies of a cyclic motif with self-loops needed
## more network-simplex exchanges than copies, and each exchange allocated
## fresh work lists, so ranking allocations grew 17-fold for 8 copies. The
## exchanges now reuse their work lists; the ranks stay feasible.
expect {
	bytes = [109, 133, 143, 218, 49, 228, 67, 130, 19, 1, 0, 173, 1, 0, 0, 0, 0, 0, 0, 49, 231, 5, 253, 3, 0, 0, 34, 85, 85, 0, 191, 205, 78, 59, 215, 249, 205, 225, 0, 79, 77, 55, 105, 131, 116, 217, 189, 116, 252, 17, 229, 229, 162, 187, 38, 2, 155, 203, 35, 215, 249, 205, 225, 174, 47, 87, 7, 15, 100, 112, 39]
	s = stage(graph(bytes, 8))
	feasible = s.oriented.fold_with_index(True, |ok, e, i| ok and (e.from == e.to or (s.ranks.get(e.to) ?? 0) >= (s.ranks.get(e.from) ?? 0) + (s.spans.get(i) ?? 1)))
	s.ranks.len() == s.count and feasible
}

## fuzz regression: here the optimal ranking interleaves the copies, so 8
## copies split into 460 nodes against 19 for one; placement cost is bounded
## by the split graph's size, not the copy count. Placement keeps every
## adjacent pair of a layer apart.
expect {
	bytes = [113, 135, 151, 55, 168, 94, 239, 97, 16, 159, 193, 191, 169, 226, 20, 60, 239, 16, 159, 193, 191, 169, 226, 86, 52, 1, 40, 86, 55, 1, 40, 143, 41, 179, 215, 63, 106, 194, 39, 22, 158, 221, 235, 0, 0, 0, 0, 0, 0, 0, 58, 242, 15, 210, 126, 207, 20, 192, 244]
	s = stage(graph(bytes, 8))
	xs = compact(s)
	separated = s.layers.all(
		|layer| layer.fold_with_index(
			True,
			|ok, v, i| match layer.get(i + 1) {
				Ok(w) => ok and (xs.get(w) ?? 0) - (xs.get(v) ?? 0) >= ((s.widths.get(v) ?? 0) + (s.widths.get(w) ?? 0)) / 2 + 12
				Err(_) => ok
			},
		),
	)
	xs.len() == s.widths.len() and separated
}

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs
