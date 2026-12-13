app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import EdgeRoutes
import Paths

## Compare graph indexing with traversal on an already indexed graph.
## Each size counts nodes. The mixed case includes one self-loop at
## each node and two copies of every tree edge.
target = Star.suite(
	[
		index("empty"),
		index("binary"),
		index("star"),
		index("mixed"),
		traverse("binary"),
		traverse("star"),
		traverse("mixed"),
	].concat(["path", "reverse", "star", "star reverse", "binary", "parallel", "last duplicate", "disordered", "loops"].map(route_edges)),
)

sizes : List(U64)
sizes = [1000, 2000, 4000, 8000, 16000]

edges : Str, U64 -> List({ from : U64, to : U64 })
edges = |shape, n| {
	if shape == "empty" {
		return []
	}
	tree = Paths.indices_up_to(n - 1).map(
		|i| {
			from: if shape == "star" {
				0
			} else {
				i // 2
			},
			to: i + 1,
		},
	)
	if shape == "mixed" {
		tree.concat(Paths.indices_up_to(n).map(|i| { from: i, to: i })).concat(tree)
	} else {
		tree
	}
}

index : Str -> Target
index = |shape| Bench.workload({
	name: "adjacency ${shape}",
	max_growth: Linear,
	cases: sizes,
	setup: |n| { n, edges: edges(shape, n) },
	run: |input| {
		adj = Paths.adjacency(input.n, input.edges)
		adj.offsets.len() + adj.neighbors.len()
	},
})

traverse : Str -> Target
traverse = |shape| Bench.workload({
	name: "components ${shape}",
	max_growth: Linear,
	cases: sizes,
	setup: |n| Paths.adjacency(n, edges(shape, n)),
	run: |adj| Paths.components(adj).count,
})

## Ordered pairs can skip the fan index. A reversed duplicate at the
## end forces a full scan before falling back to the general case.
route_edges : Str -> Target
route_edges = |shape| Bench.workload({
	name: "edge routes ${shape}",
	cases: [1000.U64, 2000, 4000, 8000, 16000, 32000, 64000],
	max_growth: Linear,
	setup: |n| {
		nodes = List.repeat({ width: 24.F64, height: 16.F64 }, n)
		positions = nodes.map_with_index(|_, i| { x: i.to_f64(), y: 0.F64 })
		links =
			nodes.drop_first(1).map_with_index(
				|_, i| {
					k = if shape == "disordered" {
						i * 337 % (n - 1)
					} else {
						i
					}
					match shape {
						"reverse" => { from: n - 1 - i, to: n - 2 - i }
						"star" => { from: 0, to: i + 1 }
						"star reverse" => { from: n - 1 - i, to: 0 }
						"binary" => { from: i // 2, to: i + 1 }
						"parallel" => { from: 0, to: 1 }
						"last duplicate" if i + 2 == n => { from: 1, to: 0 }
						"loops" => { from: i, to: i }
						_ => { from: k, to: k + 1 }
					}
				},
			)
		{ nodes, positions, edges: links }
	},
	run: |s| EdgeRoutes.route_edges(s.edges, s.positions, [], s.nodes, 10).len(),
})
