app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import Paths

## Compare graph indexing with traversal on an already indexed graph.
## Each size counts nodes. The mixed case includes one self-loop at
## each node and two copies of every tree edge.
target = Star.suite([
	index("empty"),
	index("binary"),
	index("star"),
	index("mixed"),
	traverse("binary"),
	traverse("star"),
	traverse("mixed"),
])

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
