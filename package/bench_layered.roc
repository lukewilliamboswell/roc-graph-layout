app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import Layered
import LayeredOrder
import LayeredPlace
import LayeredPreferences
import LayeredRank
import Route
import RouteGrid
import RouteLanes
import RouteSort

## Benchmark workloads for the layered family: what each phase of the
## pipeline costs and how that cost grows, on graphs of several shapes.
##
##     roc build --opt=speed package/bench_layered.roc --output=layered-bench
##     ./layered-bench bench
##     ./layered-bench bench 'rank grid' --agent
##     ./layered-bench --list-targets
##
## Lane ranks count segments. Most other cases count nodes. The virtual chain workload also
## reports growth against the number of edges after splitting. A chain can
## span many layers, so that count can grow quadratically in the input size.
## Phase workloads build their inputs in `setup`. Layout workloads measure
## the one-call API with default settings, including orthogonal routing.
target = Star.suite([
	layout("chain", doubling),
	hint_order(Ordered),
	hint_order(Reverse),
	hint_order(Tied),
	hint_order(Shuffled),
	hint_order(Clustered),
	layout("tree", doubling),
	layout("grid", large),
	layout("dag", large),
	layout("dense", doubling.append(4000)),
	layout("wide", doubling),
	layout("deep", large),
	prepare("dag", large),
	place("dag", doubling),
	route("dag", large.append(32000)),
	route("dag without refinement", large.append(32000)),
	grid_search("staggered"),
	grid_search("nested"),
	grid_search("tracks"),
	grid_search("elbow"),
	grid_search("high bend"),
	grid_search("wall"),
	grid_search("zero budget"),
	coordinates("shuffled"),
	coordinates("reverse"),
	coordinates("cluster"),
	coordinates("equal"),
	lane_ranks("touching"),
	lane_ranks("forward"),
	lane_ranks("reverse"),
	lane_ranks("bundle"),
	lane_ranks("mixed"),
	lane_ranks("lines"),
	lane_ranks("pairs"),
	route("grid", large),
	route("deep", large),
	# Both long detours exercise the search window and its retry policy.
	route("dense", [125, 250, 500, 1000, 1250, 1500, 2000]),
	route("dense without refinement", doubling),
	guided_dense(4),
	guided_dense(0),
	prepare("wide", doubling),
	place("wide", doubling),
	route("wide", large),
	orient("dag", orientation_sizes),
	orient("dag_cycles", orientation_sizes),
	orient("ring", orientation_sizes),
	orient("triangles", orientation_sizes),
	orient("symmetric", orientation_sizes),
	orient("parallel", orientation_sizes),
	rank("tree", doubling),
	rank("grid", large),
	rank("grid corner", large),
	rank("grid diagonals", large),
	span_grid("grid", "tail", large),
	span_grid("grid", "first", grid_sizes),
	span_grid("grid", "row", [256, 512, 1024, 2048, 4096]),
	span_grid("grid", "mixed", grid_sizes),
	span_grid("grid corner", "first", grid_sizes),
	span_grid("grid corner", "mixed", grid_sizes),
	span_grid("grid diagonals", "first", grid_sizes),
	span_grid("grid diagonals", "mixed", grid_sizes),
	paired_grid("contiguous", "first"),
	paired_grid("interleaved", "first"),
	paired_grid("contiguous", "mixed"),
	paired_grid("interleaved", "mixed"),
	renumbered_grid("serpentine", "first"),
	renumbered_grid("serpentine", "mixed"),
	renumbered_grid("shuffled", "first"),
	renumbered_grid("shuffled", "mixed"),
	weighted_rank("grid corner", "tenths"),
	weighted_grid("half"),
	weighted_grid("alternating"),
	weighted_grid("tenths"),
	weighted_grid("tiny"),
	rank("dag", large),
	weighted_rank("dag", "tenths"),
	weighted_rank("dag", "mixed tenths"),
	rank("dense", doubling),
	rank("deep", doubling),
	rank("longspan", large),
	weighted_rank("longspan", "tenths"),
	weighted_rank("longspan", "mixed tenths"),
	chains("chain", doubling, False),
	chains("longspan", small, False),
	chains("longspan", small, True),
	place("chain", large),
	Bench.workload({
		name: "place longspan per expanded edge",
		max_growth: Linear,
		cases: small,
		measure: Bench.input(|s| { unit_edges: s.count }),
		setup: |n| {
			g = graph("longspan", n)
			{ count: stage(g).unit_edges.len(), value: prepared(g, straight) }
		},
		run: |s| summary(Ok(Layered.layout_prepared(s.value, Layered.default_run))),
	}),
	order("chain", doubling),
	order("grid", doubling),
	# The smallest DAG stops after two rounds. Keep it in the
	# one-round control and compare full rounds at larger sizes.
	order("dag", [250, 500, 1000, 2000, 4000, 8000, 16000]),
	order("dense", [250, 500, 1000, 2000, 4000]),
	one_round("dag"),
	one_round("dense"),
	order("wide", doubling),
	hub_preferences(Shared),
	hub_preferences(Split),
	hub_preferences(Chain),
	preferences(BinaryForward),
	preferences(BinaryShuffled),
	preferences(FiveShuffled),
	layer_paths(Forward),
	layer_paths(Backward),
	layer_paths(Paired),
	layer_paths(Shuffled),
	pair_order("one"),
	pair_order("two"),
	pair_order("parallel"),
	pair_order("average"),
	crossings("grid", doubling),
	crossings("dense", doubling),
	repeated_targets(False),
	repeated_targets(True),
	transpose("chain", doubling),
	transpose("wide", doubling),
	transpose("fan", doubling),
	transpose("fan_control", doubling),
	compact("dag", doubling),
	compact("wide", doubling),
	compact("longspan", [64, 128, 256, 512, 1024]),
])

orientation_sizes : List(U64)
orientation_sizes = [125, 250, 500, 1000, 2000, 4000, 8000]

grid_sizes : List(U64)
grid_sizes = [256, 512, 1024, 2048, 4096, 7569, 16641, 31684, 61504, 124609]

doubling : List(U64)
doubling = [125, 250, 500, 1000, 2000]

# Use the same inputs to compare routing alone with the full layout.
# Short series can end just as the number of ordering rounds changes.
large : List(U64)
large = doubling.concat([4000, 8000, 16000])

## For shapes whose split graph grows as the square of the node count.
small : List(U64)
small = [32, 64, 128, 256, 512]

Edge : { from : U64, to : U64 }

Graph : { count : U64, edges : List(Edge) }

indices : U64 -> List(U64)
indices = |n| List.repeat(0, n).map_with_index(|_, i| i)

## A deterministic pseudo-random value for index `i`.
mix : U64 -> U64
mix = |i| {
	x = ((i + 1) * 2654435761) % 4_294_967_296
	(x.bitwise_xor(x.shr_zf_wrap(13))) % 1_000_003
}

## A graph of about `n` nodes:
##
## - `chain`: a path; n layers of one node.
## - `tree`: a complete binary tree; log n layers.
## - `grid`: a k x k grid (k = floor(sqrt n)) with right and down edges;
##   2k layers, 2n edges, many crossings to reduce.
## - `dag`: flowchart-like, each node hangs from a nearby earlier node and
##   every third from a second, farther one; about 1.3n edges.
## - `dense`: each node points at its next eight successors; 8n edges, n
##   layers, edges spanning up to eight layers.
## - `wide`: one root fanning out to every node, all joining one sink; three
##   layers, the middle one n wide.
## - `deep`: a chain with a skip edge of five; long edges and n layers.
## - `dag_cycles`: `dag` with every tenth node pointing back to an ancestor.
## - `ring` and `triangles`: one cycle or many disjoint three-cycles.
## - `symmetric`: a path with an edge in each direction.
## - `parallel`: a star with two returning edges per leaf.
## - `longspan`: a chain of n/2 nodes and n/2 side nodes, each fed by the
##   chain's head and feeding its tail, so its edges span ~n/2 layers and the
##   split graph has ~n^2/4 virtual nodes.
graph : Str, U64 -> Graph
graph = |name, n| {
	if name == "ring" {
		{ count: n, edges: indices(n).map(|i| { from: i, to: (i + 1) % n }) }
	} else if name == "triangles" {
		{
			count: n,
			edges: indices(n // 3 * 3).map(
				|i| {
					from: i,
					to: if i % 3 == 2 {
						i - 2
					} else {
						i + 1
					},
				},
			),
		}
	} else if name == "symmetric" {
		{ count: n, edges: indices(n - 1).join_map(|i| [{ from: i, to: i + 1 }, { from: i + 1, to: i }]) }
	} else if name == "parallel" {
		{ count: n, edges: indices(n - 1).join_map(|i| [{ from: 0, to: i + 1 }, { from: i + 1, to: 0 }, { from: i + 1, to: 0 }]) }
	} else if name == "chain" {
		{ count: n, edges: indices(n - 1).map(|i| { from: i, to: i + 1 }) }
	} else if name == "tree" {
		{ count: n, edges: indices(n - 1).map(|i| { from: i // 2, to: i + 1 }) }
	} else if name == "grid" or name == "grid corner" or name == "grid diagonals" {
		k = indices(n + 1).keep_if(|r| r * r <= n).len() - 1
		right = indices(k * k).keep_if(|v| v % k + 1 < k).map(|v| { from: v, to: v + 1 })
		down = indices(k * k).keep_if(|v| v + k < k * k).map(|v| { from: v, to: v + k })
		edges = right.concat(down)
		if name == "grid corner" and k > 1 {
			{ count: k * k, edges: edges.append({ from: 0, to: k * k - 1 }) }
		} else if name == "grid diagonals" {
			diagonals = indices(k * k - k).keep_if(|v| v % k + 1 < k).map(|v| { from: v, to: v + k + 1 })
			{ count: k * k, edges: edges.concat(diagonals) }
		} else {
			{ count: k * k, edges }
		}
	} else if name == "dense" {
		{ count: n, edges: indices(n).join_map(|i| indices(8).keep_if(|d| i + d + 1 < n).map(|d| { from: i, to: i + d + 1 })) }
	} else if name == "wide" {
		{ count: n, edges: indices(n - 2).map(|i| { from: 0, to: i + 1 }).concat(indices(n - 2).map(|i| { from: i + 1, to: n - 1 })) }
	} else if name == "deep" {
		{ count: n, edges: indices(n - 1).map(|i| { from: i, to: i + 1 }).concat(indices(n).keep_if(|i| i + 5 < n).map(|i| { from: i, to: i + 5 })) }
	} else if name == "longspan" {
		half = n // 2
		side = indices(n - half).join_map(|j| [{ from: 0, to: half + j }, { from: half + j, to: half - 1 }])
		{ count: n, edges: indices(half - 1).map(|i| { from: i, to: i + 1 }).concat(side) }
	} else {
		forward = indices(n - 1).join_map(
			|k| {
				i = k + 1
				h = mix(i)
				parent = i - 1 - h % i.min(4)
				other = if i > 4 {
					i - 2 - (h // 7) % (i - 1).min(12)
				} else {
					parent
				}
				if i % 3 == 0 and other != parent {
					[{ from: parent, to: i }, { from: other, to: i }]
				} else {
					[{ from: parent, to: i }]
				}
			},
		)
		back = if name == "dag_cycles" {
			indices(n / 10).keep_if(|k| k > 0).map(|k| { from: k * 10, to: k * 10 - 1 - mix(k) % 6 })
		} else {
			[]
		}
		{ count: n, edges: forward.concat(back) }
	}
}

input : Graph -> Layered.Input
input = |g| { ..Layered.default_input, graph: { nodes: List.repeat({ width: 24, height: 16 }, g.count), edges: g.edges } }

summary : [Ok(Layered.Result), Err(List(Layered.Problem))] -> U64
summary = |result| match result {
	Ok(value) => value.layout.positions.len() + value.layout.routes.len() + value.layers.len()
	Err(_) => crash "invalid benchmark input"
}

straight : Layered.Settings
straight = { ..Layered.default_settings, routing: Straight }

prepared = |g, settings| match Layered.prepare(input(g), settings) {
	Ok(value) => value
	Err(_) => crash "the benchmark graph does not prepare"
}

## Everything one phase reads, computed before it is measured: the
## acyclic orientation, the ranks, and the graph with its long edges split.
Staged : { count : U64, oriented : List(Edge), ranks : List(U64), layers : List(List(U64)), unit_edges : List(Edge), widths : List(F64) }

stage : Graph -> Staged
stage = |g| {
	oriented = LayeredRank.orient(g.count, g.edges).edges
	ranks = LayeredRank.rank(g.count, oriented, [], [])
	extended = LayeredOrder.insert_virtual_chains(ranks, oriented)
	widths = List.repeat(24, g.count).concat(List.repeat(0, extended.ranks.len() - g.count))
	{ count: g.count, oriented, ranks, layers: LayeredOrder.group_by_rank(extended.ranks), unit_edges: extended.unit_edges, widths }
}

## The one-call public layout: every phase, orthogonal routing.
layout : Str, List(U64) -> Target
layout = |shape, cases| Bench.workload({ name: "layout ${shape}", max_growth: Linear, cases, setup: |n| input(graph(shape, n)), run: |i| summary(Layered.layout(i, Layered.default_settings, Layered.default_run)) })

## Validation, cycle breaking, ranking, virtual chains and layer ordering.
prepare : Str, List(U64) -> Target
prepare = |shape, cases| Bench.workload({
	name: "prepare ${shape}",
	max_growth: Linear,
	cases,
	setup: |n| input(graph(shape, n)),
	run: |i| match Layered.prepare(i, straight) {
		Ok(_) => 1
		Err(_) => crash "invalid benchmark input"
	},
})

## Coordinate assignment and straight routes from a prepared layering.
place : Str, List(U64) -> Target
place = |shape, cases| Bench.workload({ name: "place ${shape}", max_growth: Linear, cases, setup: |n| prepared(graph(shape, n), straight), run: |p| summary(Ok(Layered.layout_prepared(p, Layered.default_run))) })

## Orthogonal edge routing alone, around the positions a straight layered
## layout chose.
route : Str, List(U64) -> Target
route = |shape, cases| Bench.workload({
	name: "route ${shape}",
	max_growth: Linear,
	cases,
	setup: |n| {
		g = graph(
			if shape == "dense without refinement" {
				"dense"
			} else if shape == "dag without refinement" {
				"dag"
			} else {
				shape
			},
			n,
		)
		placed = Layered.layout_prepared(prepared(g, straight), Layered.default_run)
		{ ..Route.default_input, graph: input(g).graph, positions: placed.layout.positions }
	},
	run: |i| match Route.layout(
		i,
		if shape.ends_with(" without refinement") {
			{ ..Route.default_settings, max_sweeps: 0 }
		} else {
			Route.default_settings
		},
	) {
		Ok(value) => value.layout.routes.len()
		Err(_) => crash "invalid benchmark input"
	},
})

## Give the router the same intermediate points as the full layered
## drawing. Compare with the same positions without guides and with
## refinement disabled.
guided_dense : U64 -> Target
guided_dense = |sweeps| Bench.workload({
	name: if sweeps == 0 {
		"route dense guided without refinement"
	} else {
		"route dense guided"
	},
	max_growth: Linear,
	cases: doubling,
	setup: |n| {
		g = graph("dense", n)
		placed = Layered.layout_prepared(prepared(g, straight), Layered.default_run)
		guides = placed.layer_points.map_with_index(|points, edge| { edge, points })
		{ ..Route.default_input, graph: input(g).graph, positions: placed.layout.positions, guides }
	},
	run: |i| match Route.layout(i, { ..Route.default_settings, max_sweeps: sweeps }) {
		Ok(value) => value.layout.routes.len()
		Err(_) => crash "invalid guided route input"
	},
})

orient : Str, List(U64) -> Target
orient = |shape, cases| Bench.workload({ name: "orient ${shape}", max_growth: Linear, cases, setup: |n| graph(shape, n), run: |g| LayeredRank.orient(g.count, g.edges).reversed.len() })

rank : Str, List(U64) -> Target
rank = |shape, cases| Bench.workload({
	name: "rank ${shape}",
	max_growth: Linear,
	cases,
	setup: |n| {
		g = graph(shape, n)
		{ count: g.count, oriented: LayeredRank.orient(g.count, g.edges).edges }
	},
	run: |s| LayeredRank.rank(s.count, s.oriented, [], []).len(),
})

## Right edges precede down edges. The first row contains width - 1
## edges. The scale suite also fixes the alignment of every seventh
## edge by choosing widths with the same remainder modulo seven.
span_grid : Str, Str, List(U64) -> Target
span_grid = |shape, kind, cases| Bench.workload({
	name: "rank ${shape} ${kind} span",
	max_growth: Linear,
	cases,
	setup: |n| grid_input(shape, kind, n),
	run: |s| LayeredRank.rank(s.g.count, s.g.edges, [], s.spans).last() ?? 0,
})

grid_input : Str, Str, U64 -> { g : Graph, spans : List(U64) }
grid_input = |shape, kind, n| {
	g = graph(shape, n)
	width = g.count.to_f64().sqrt().to_u64_wrap()
	spans = g.edges.map_with_index(
		|_, i| {
			long = match kind {
				"tail" => i + 1 == g.edges.len()
				"first" => i == 0
				"row" => i + 1 < width
				"mixed" => i % 7 == 0
				_ => crash "unknown grid span pattern"
			}
			if long {
				2.U64
			} else {
				1
			}
		},
	)
	{ g, spans }
}

# In these squares the added edges preserve the boundary certificate.
# Check every rank, including translations that leave the cost unchanged.
expect {
	[3.U64, 4, 7, 10, 17, 24, 38, 59, 87].all(
		|width| {
			n = width * width
			["first", "mixed"].all(
				|kind| {
					base = grid_input("grid", kind, n)
					ranks = LayeredRank.rank(n, base.g.edges, [], base.spans)
					["grid corner", "grid diagonals"].all(
						|shape| {
							other = grid_input(shape, kind, n)
							LayeredRank.rank(n, other.g.edges, [], other.spans) == ranks
						},
					)
				},
			)
		},
	)
}

# Keep the edge order and spans of two disconnected grids fixed.
# Only the distance between neighbouring node indices changes.
paired_grid : Str, Str -> Target
paired_grid = |numbering, kind| Bench.workload({
	name: "rank grid pair ${numbering} ${kind} span",
	max_growth: Linear,
	cases: [512, 1024, 2048, 4096, 8192],
	setup: |n| {
		{ g, spans } = grid_input("grid", kind, n // 2)
		index = |v, copy| match numbering {
			"contiguous" => v + copy * g.count
			"interleaved" => v * 2 + copy
			_ => crash "unknown grid pair numbering"
		}
		edges = [0.U64, 1].join_map(
			|copy| g.edges.map(|e| { from: index(e.from, copy), to: index(e.to, copy) }),
		)
		{ count: 2 * g.count, edges, spans: spans.concat(spans) }
	},
	run: |s| LayeredRank.rank(s.count, s.edges, [], s.spans).last() ?? 0,
})

# Both numberings keep the same vertices, edge order and minimum
# spans. The multiplier 257 is coprime to every size in the series.
renumbered_grid : Str, Str -> Target
renumbered_grid = |numbering, kind| Bench.workload({
	name: "rank grid ${numbering} ${kind} span",
	max_growth: Linear,
	cases: [256, 529, 1024, 2025, 4096],
	setup: |n| {
		{ g, spans } = grid_input("grid", kind, n)
		width = g.count.to_f64().sqrt().to_u64_wrap()
		index = |v| match numbering {
			"serpentine" if v // width % 2 == 1 => v // width * width + width - 1 - v % width
			"serpentine" => v
			"shuffled" => (257 * v + 29) % g.count
			_ => crash "unknown grid numbering"
		}
		edges = g.edges.map(|e| { from: index(e.from), to: index(e.to) })
		{ count: g.count, edges, spans }
	},
	run: |s| LayeredRank.rank(s.count, s.edges, [], s.spans).last() ?? 0,
})

# Check the entire ranking outside the timed region. The bottom-right
# rank alone can stay unchanged even when thousands of other ranks move.
# The expected costs have matching lower bounds from tight paths between
# opposite sides. The fingerprint also fixes which ties the solver chose.
expect {
	[
		(24, 1556, 0xA7D35DA43ED4F6FC),
		(38, 3982, 0xB883BDE7316411CA),
		(59, 9721, 0x9FF9B5E649F45E1B),
		(87, 21293, 0xEB7430A4D51677E3),
		(129, 47051, 0x1B478802380A7CC6),
		(178, 89842, 0xACCDB28CCC1D9AE9),
		(248, 174772, 0xE4218078DC1A7024),
		(353, 354667, 0xD98429A027F2D3D0),
		(444, 561536, 0x6A7FF40071725E02),
	].all(
		|(width, cost, fingerprint)| {
			{ g, spans } = grid_input("grid", "mixed", width * width)
			ranks = LayeredRank.rank(g.count, g.edges, [], spans)
			if ranks.len() != g.count or ranks.first() != Ok(0) {
				return False
			}
			var $total = 0.U64
			for i in 0..<g.edges.len() {
				edge = g.edges.get(i) ?? crash "grid edge"
				a = ranks.get(edge.from) ?? crash "grid source"
				b = ranks.get(edge.to) ?? crash "grid target"
				if b < a + (spans.get(i) ?? crash "grid span") {
					return False
				}
				$total = $total + (b - a)
			}
			observed = ranks.fold(
				0.U64,
				|hash, level| {
					x = hash.bitwise_xor(level).times_wrap(0x9E3779B185EBCA87)
					x.bitwise_xor(x.shr_zf_wrap(31))
				},
			)
			$total == cost and observed == fingerprint
		},
	)
}

## Keep the first edge long. Halves sum exactly, but a cut
## with tenths can require checking every crossing in edge order.
weighted_grid : Str -> Target
weighted_grid = |kind| Bench.workload({
	name: "rank grid ${kind} first span",
	max_growth: Linear,
	cases: [256, 1024, 4096, 16384],
	setup: |n| {
		{ g, spans } = grid_input("grid", "first", n)
		weights = g.edges.map_with_index(
			|_, i| match kind {
				"half" => 0.5.F64
				"alternating" => if (i % 2 == 0) 0.5 else 1
				"tenths" => 0.1
				"tiny" => 1.0e-299
				_ => crash "unknown grid weights"
			},
		)
		{ g, weights, spans }
	},
	run: |s| LayeredRank.rank(s.g.count, s.g.edges, s.weights, s.spans).last() ?? 0,
})

## A tenth cannot be represented exactly in binary. Hold the DAG
## fixed and vary how its edge weights accumulate across a cut.
weighted_rank : Str, Str -> Target
weighted_rank = |shape, kind| Bench.workload({
	name: "rank ${shape} ${kind}",
	max_growth: Linear,
	cases: large,
	setup: |n| {
		g = graph(shape, n)
		weights = g.edges.map_with_index(
			|_, i| if kind == "tenths" {
				0.1.F64
			} else {
				(i % 10 + 1).to_f64() / 10
			},
		)
		{ count: g.count, edges: g.edges, weights }
	},
	run: |s| LayeredRank.rank(s.count, s.edges, s.weights, []).len(),
})

## Keep the source-size limit and independently check that emitting the
## expanded edges costs at most linear work in their actual count.
chains : Str, List(U64), Bool -> Target
chains = |shape, cases, expanded| Bench.workload({
	name: if (expanded) "virtual chains per expanded edge" else "virtual chains ${shape}",
	measure: if expanded {
		Bench.input(|s| { unit_edges: s.unit_edges.len() })
	} else {
		Bench.input(|s| { nodes: s.count, unit_edges: s.unit_edges.len() })
	},
	max_growth: if (expanded or shape == "chain") Linear else Quadratic,
	cases,
	setup: |n| stage(graph(shape, n)),
	run: |s| {
		extended = LayeredOrder.insert_virtual_chains(s.ranks, s.oriented)
		extended.unit_edges.len() + LayeredOrder.group_by_rank(extended.ranks).len()
	},
})

## The whole crossing reduction, as `Layered` runs it: up to four rounds of
## median sweeps, each polished by transposition and scored.

one_round : Str -> Target
one_round = |shape| Bench.workload({
	name: "order ${shape} one round",
	max_growth: Linear,
	cases: [125.U64, 250, 500, 1000, 2000, 4000],
	setup: |n| stage(graph(shape, n)),
	run: |s| LayeredOrder.order(s.layers, s.unit_edges, 1, Median).len(),
})

order : Str, List(U64) -> Target
order = |shape, cases| Bench.workload({ name: "order ${shape}", max_growth: Linear, cases, setup: |n| stage(graph(shape, n)), run: |s| LayeredOrder.order(s.layers, s.unit_edges, 4, Median).len() })

# Each sink prefers to come before its own source. The hard path
# through a hub prevents that. Chain also links consecutive pairs.
HubCase : [Shared, Split, Chain]

hub_input = |kind, n| {
	ids = indices(n)
	hub = |i| if (kind == Split) n + i else n
	hard = ids.map(|i| { before: i, after: hub(i) }).concat(ids.map(|i| { before: hub(i), after: 2 * n + i }))
	preferred = ids.join_map(
		|i| {
			e = { before: 2 * n + i, after: i }
			if kind == Chain and i + 1 < n {
				[e, { before: i, after: 2 * n + i + 1 }]
			} else [e]
		},
	)
	{ n: 3 * n, hard, preferred }
}

hub_preferences : HubCase -> Target
hub_preferences = |kind| Bench.workload({
	name: match kind {
		Shared => "order preferences shared hub"
		Split => "order preferences separate hubs"
		Chain => "order preferences shared hub chain"
	},
	max_growth: Linear,
	cases: [256, 512, 1024, 2048, 4096, 8192, 16384, 32768],
	setup: |n| hub_input(kind, n),
	run: |s| LayeredPreferences.accept(s.n, s.hard, s.preferred).len(),
})

expect [Shared, Split, Chain].all(
	|kind| {
		s = hub_input(kind, 32)
		LayeredPreferences.accept(s.n, s.hard, s.preferred) == s.hard.concat(s.preferred.keep_if(|e| e.before < 32))
	},
)

## Isolate the preference search from layout. As in a wide flow,
## the first and last nodes lie outside the ordered layer.
PreferenceCase : [BinaryForward, BinaryShuffled, FiveShuffled]

preference_input : PreferenceCase, U64 -> { hard : List(LayeredPreferences.Rule), preferred : List(LayeredPreferences.Rule) }
preference_input = |kind, n| {
	arity = if kind == FiveShuffled {
		5.U64
	} else 2
	nodes = indices(n).drop_first(1).drop_last(1)
	hard = nodes.drop_first(1).map(|child| { before: (child - 2) // arity + 1, after: child })
	key = |i| i.times_wrap(11400714819323198485)
	path = if kind == BinaryForward {
		nodes
	} else {
		LayeredOrder.sort_by(nodes, |a, b| key(a) < key(b))
	}
	preferred = path.drop_first(1).map_with_index(|after, i| { before: path.get(i) ?? crash "previous hint", after })
	{ hard, preferred }
}

preferences : PreferenceCase -> Target
preferences = |kind| Bench.workload({
	name: match kind {
		BinaryForward => "order preferences binary forward"
		BinaryShuffled => "order preferences binary shuffled"
		FiveShuffled => "order preferences five shuffled"
	},
	max_growth: if kind == BinaryForward {
		Linear
	} else NLogN,
	cases: [256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
	setup: |n| { n, rules: preference_input(kind, n) },
	run: |s| LayeredPreferences.accept(s.n, s.rules.hard, s.rules.preferred).len(),
})

# The forward case accepts all rules. A count alone would miss a
# shuffled search rejecting the wrong rule, so check both endpoints
# of every accepted rule in order outside the timed measurement.
expect {
	n = 65536.U64
	control = preference_input(BinaryForward, n)
	LayeredPreferences.accept(n, control.hard, control.preferred) == control.hard.concat(control.preferred)
		and [
			(BinaryShuffled, 119961, 0x452733ACD6C70D5F),
			(FiveShuffled, 125409, 0x3CD33FCF7C7E032B),
		].all(
			|(kind, count, fingerprint)| {
				{ hard, preferred } = preference_input(kind, n)
				accepted = LayeredPreferences.accept(n, hard, preferred)
				observed = accepted.fold(
					0.U64,
					|hash, rule| {
						x = hash.bitwise_xor(rule.before).times_wrap(0x9E3779B185EBCA87)
						x.bitwise_xor(rule.after).times_wrap(0x9E3779B185EBCA87)
					},
				)
				accepted.len() == count and observed == fingerprint
			},
		)
}

# Restart the preferred path on each layer. The two orders of
# binary trees give simple controls. With shuffled pairs the short
# runs vary with the permutation. Measure the large runs here and
# retain the smaller sizes in the full layout scale cases.
layer_paths : [Forward, Backward, Paired, Shuffled] -> Target
layer_paths = |kind| Bench.workload({
	name: match kind {
		Forward => "order two layers forward"
		Backward => "order two layers backward"
		Paired => "order two layers shuffled pairs"
		Shuffled => "order sixteen layers shuffled trees"
	},
	max_growth: if (kind == Shuffled) NLogN else Linear,
	cases: match kind {
		Paired => [16384.U64, 32768, 65536, 131072, 262144, 524288]
		Shuffled => [1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288]
		_ => [1024, 2048, 4096, 8192, 16384, 32768, 65536]
	},
	setup: |n| {
		count = if (kind == Shuffled) 16.U64 else 2
		width = n // count
		key = |i| i.times_wrap(11400714819323198485)
		path = match kind {
			Forward => indices(width)
			Backward => indices(width).rev()
			_ => LayeredOrder.sort_by(indices(width), |a, b| key(a) < key(b))
		}
		var $hard = []
		var $preferred = []
		for layer in 0..<count {
			base = layer * width
			for j in 1..<width.max(1) {
				if kind != Paired or j % 2 == 1 {
					parent = if (kind == Paired) j - 1 else (j - 1) // 2
					$hard = $hard.append({ before: base + parent, after: base + j })
				}
				$preferred = $preferred.append({ before: base + (path.get(j - 1) ?? crash "missing earlier hint"), after: base + (path.get(j) ?? crash "missing later hint") })
			}
		}
		{ n, hard: $hard, preferred: $preferred }
	},
	run: |s| LayeredPreferences.accept(s.n, s.hard, s.preferred).len(),
})

# Reverse the layer, then add a second neighbor or repeat the
# first. Size counts nodes per layer, including positions above 63.
pair_order : Str -> Target
pair_order = |kind| Bench.workload({
	name: "order neighbors ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384],
	setup: |n| {
		top = LayeredOrder.indices(n)
		lower = top.map(|i| n + i)
		first = top.map(|i| { from: i, to: 2 * n - 1 - i })
		other = top.map(|i| { from: i, to: n + (n - i) % n })
		edges = match kind {
			"one" => first
			"parallel" => first.concat(first)
			_ => first.concat(other)
		}
		{ layers: [top, lower], edges }
	},
	run: |s| LayeredOrder.order(
		s.layers,
		s.edges,
		1,
		if kind == "average" {
			Average
		} else {
			Median
		},
	).len(),
})

crossings : Str, List(U64) -> Target
crossings = |shape, cases| Bench.workload({ name: "crossings ${shape}", max_growth: Linear, cases, setup: |n| stage(graph(shape, n)), run: |s| LayeredOrder.total_crossings(s.layers, s.unit_edges) })

## Each pair of layers reverses the 64 destinations, then repeats
## either one or two of them. Size counts independent layer pairs.
repeated_targets : Bool -> Target
repeated_targets = |two| Bench.workload({
	name: if two {
		"crossings two repeated targets"
	} else {
		"crossings one repeated target"
	},
	max_growth: Linear,
	cases: [8.U64, 16, 32, 64, 128],
	setup: |n| {
		layers = indices(2 * n).map(|layer| indices(64).map(|k| 64 * layer + k))
		edges = indices(n).join_map(
			|pair| {
				base = pair * 128
				indices(64).join_map(
					|k| [
						{ from: base + k, to: base + 127 - k },
						{
							from: base + k,
							to: base + 64 + (
								if two {
									k % 2
								} else {
									0
								}
							),
						},
					],
				)
			},
		)
		{ layers, edges }
	},
	run: |s| LayeredOrder.total_crossings(s.layers, s.edges),
})

## One adjacent-swap pass over every layer.
transpose : Str, List(U64) -> Target
transpose = |shape, cases| Bench.workload({
	name: "transpose ${shape}",
	max_growth: Linear,
	cases,
	setup: |n| {
		# The first hub moves across the layer. Putting it last gives
		# the same degrees without the repeated swaps. Size is per layer.
		s = if shape == "fan" or shape == "fan_control" {
			upper = indices(n)
			lower = upper.map(|i| i + n)
			fan = upper.map(|i| { from: i, to: n })
			hub = if shape == "fan" {
				0
			} else {
				n - 1
			}
			rest = lower.drop_first(1).map(|v| { from: hub, to: v })
			{ layers: [upper, lower], unit_edges: fan.concat(rest) }
		} else {
			g = stage(graph(shape, n))
			{ layers: g.layers, unit_edges: g.unit_edges }
		}
		start = LayeredOrder.flatten(s.layers, s.unit_edges)
		{ start, outgoing: LayeredRank.adjacency(start.shape.size, s.unit_edges, True), incoming: LayeredRank.adjacency(start.shape.size, s.unit_edges, False), unit_edges: s.unit_edges }
	},
	run: |t| LayeredOrder.transpose(t.start.shape, t.start.order, t.outgoing, t.incoming, t.unit_edges).flat.len(),
})

## Horizontal compaction of the vertical alignment blocks.
compact : Str, List(U64) -> Target
compact = |shape, cases| Bench.workload({
	name: if (shape == "longspan") "compact longspan per expanded edge" else "compact ${shape}",
	max_growth: Linear,
	measure: if shape == "longspan" {
		Bench.input(|c| { unit_edges: c.s.unit_edges.len() })
	} else {
		Bench.input(|c| { nodes: c.s.count })
	},
	cases,
	setup: |n| {
		s = stage(graph(shape, n))
		{ s, roots: LayeredPlace.block_roots(s.widths.len(), s.layers, s.count, s.unit_edges) }
	},
	run: |c| LayeredPlace.compact_blocks(c.s.widths.len(), c.s.layers, c.roots, c.s.widths, 24).len(),
})

expect graph("grid", 16).edges.len() == 24
expect graph("dense", 10).edges.len() == 8 * 10 - 36
expect graph("longspan", 8) == { count: 8, edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 0, to: 4 }, { from: 4, to: 3 }, { from: 0, to: 5 }, { from: 5, to: 3 }, { from: 0, to: 6 }, { from: 6, to: 3 }, { from: 0, to: 7 }, { from: 7, to: 3 }] }

# Hold the path fixed. Nested boxes and long previous segments
# cross many grid lines. A zero expansion budget isolates setup.
grid_search : Str -> Target
grid_search = |kind| Bench.workload({
	name: "search ${kind}",
	max_growth: Linear,
	cases: doubling,
	setup: |n| {
		ids = List.repeat(0, n).map_with_index(|_, i| i.to_f64())
		boxes = ids.map(
			|i| {
				x = 10 + i * 2
				y = 1 + i * 2
				{
					min_x: x,
					max_x: if kind == "nested" {
						10 + 4 * n.to_f64() - i * 2
					} else {
						x + 1
					},
					min_y: y,
					max_y: y + 1,
				}
			},
		)
		tracks = if kind == "tracks" {
			ids.map(|i| { min_x: 1.F64, max_x: 4 * n.to_f64() + 20, min_y: 2 * i + 0.25, max_y: 2 * i + 0.5 })
		} else {
			[]
		}
		{
			boxes: if kind == "wall" {
				boxes.append({ min_x: -26, max_x: -22, min_y: -6, max_y: 9 })
			} else boxes,
			tracks,
			finish: { x: -16.F64, y: if (kind == "elbow" or kind == "high bend") -8.F64 else 0 },
			bend: if (kind == "high bend") 300.F64 else 10,
			budget: if kind == "zero budget" {
				0.U64
			} else {
				64.U64
			},
		}
	},
	run: |s| {
		path = RouteGrid.between({ start: { x: -32, y: 0 }, finish: s.finish, boxes: s.boxes, bend_penalty: s.bend, shared_penalty: 2, shared: s.tracks, limits: { min_x: -64, max_x: 10000, min_y: -64, max_y: 10000 }, budget: s.budget, ends: RouteGrid.free })
		if path.is_empty() != (s.budget == 0) {
			crash "unexpected grid search result"
		}
		path.len()
	},
})

# One outlier collapses the descending coordinates into one bucket.
# Equal keys exercise the stable, already ordered path.
coordinates : Str -> Target
coordinates = |kind| Bench.workload({
	name: "coordinates ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384, 32768],
	setup: |n| List.repeat(0, n).map_with_index(
		|_, i| {
			if kind == "shuffled" {
				((157 * i) % n).to_f64()
			}
			else if kind == "equal" {
				0.F64
			}
			else if kind == "cluster" and i + 1 == n {
				1.0e100
			}
			else {
				0 - i.to_f64()
			}
		},
	),
	run: |keys| RouteSort.by_value(keys).get(keys.len() // 2) ?? 0,
})

# Assign tracks on one busy line, or distribute the same
# segments over different lines to isolate the grouping cost.
lane_ranks : Str -> Target
lane_ranks = |kind| Bench.workload({
	name: "lane ranks ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384],
	setup: |n| List.repeat(0, n).map_with_index(
		|_, i| {
			scrambled = ((157 * i) % n).to_f64()
			low = match kind {
				"reverse" => (n - i).to_f64()
				"bundle" | "mixed" => scrambled
				_ => i.to_f64()
			}
			high = if kind == "bundle" {
				2 * n.to_f64() - low
			} else if kind == "touching" {
				low + 1
			} else {
				low + 31
			}
			{
				edge: i,
				index: 0,
				horizontal: kind != "lines" or i % 3 == 0,
				coord: if kind == "pairs" {
					(i // 2).to_f64()
				} else if kind == "lines" {
					scrambled
				} else {
					0
				},
				low,
				high,
				movable: True,
			}
		},
	),
	run: |segments| (RouteLanes.lanes(segments, 4).get(segments.len() // 2) ?? 0).to_bits(),
})

# Measure ordering before placement. One large outlier forces the
# descending run into one bucket without making the layer monotone.
hint_order : [Ordered, Reverse, Tied, Shuffled, Clustered] -> Target
hint_order = |mode| Bench.workload({
	name: match mode {
		Ordered => "hint order ascending"
		Reverse => "hint order descending"
		Tied => "hint order equal"
		Shuffled => "hint order shuffled"
		Clustered => "hint order clustered"
	},
	max_growth: Linear,
	cases: [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
	setup: |n| {
		ids = LayeredOrder.indices(n)
		keys = ids.map(
			|i| match mode {
				Ordered => i.to_f64()
				Reverse => (n - i).to_f64()
				Tied => 0.F64
				Shuffled => i.times_wrap(11400714819323198485).to_f64()
				Clustered => if (i + 1 == n) F64.highest else (n - i).to_f64()
			},
		)
		{ layers: [ids], keys }
	},
	run: |s| (LayeredOrder.by_hint(s.layers, s.keys).first() ?? []).first() ?? 0,
})
