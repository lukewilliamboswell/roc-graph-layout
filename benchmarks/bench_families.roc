app [target] {
	layout: "../package/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Bench
import star.Star
import layout.Graph
import layout.Metrics
import layout.Overlap
import layout.Pack
import layout.RadialLayout
import layout.Route
import layout.StressLayout
import layout.ForceLayout
import layout.Tree
import Generators

## roc-star workloads for the families of `cases/scale.jsonl` other than the
## layered ones (those are in `package/bench_layered.roc`, which can reach
## the layered phases): the same generated fixtures, through the public API,
## at doubling sizes. Not a CI target: roc-star has no release yet.
##
##     roc build --debug benchmarks/bench_families.roc --output=families-bench
##     ./families-bench bench
##     ./families-bench bench 'circular cycle_chords' --agent
##
## The size of every case is the node count (route and metrics: edges).
target = Star.suite([
	Bench.workload({ name: "tree tidy star", sizes: big, setup: |n| Generators.tree("star", n), run: |t| tree_size(Tree.layout(t, Tree.default_settings)) }),
	Bench.workload({ name: "tree tidy chain", sizes: big, setup: |n| Generators.tree("chain", n), run: |t| tree_size(Tree.layout(t, Tree.default_settings)) }),
	Bench.workload({ name: "tree radial chain", sizes: big, setup: |n| Generators.tree("chain", n), run: |t| tree_size(Tree.layout_radial(t, Tree.default_radial_settings)) }),
	Bench.workload({
		name: "circular cycle_chords",
		sizes: big,
		setup: |n| Generators.graph("cycle_chords", n, 0),
		run: |g| match Graph.layout_circular(g, Graph.default_circular_settings) {
			Ok(value) => value.layout.positions.len() + value.order.len()
			Err(problems) => problems.len()
		},
	}),
	Bench.workload({
		name: "radial path",
		sizes: big,
		setup: |n| Generators.graph("path", n, 0),
		run: |g| match RadialLayout.layout_radial(g, RadialLayout.radial_defaults) {
			Ok(value) => value.layout.positions.len() + value.rings.len()
			Err(problems) => problems.len()
		},
	}),
	Bench.workload({
		name: "force star, one iteration",
		sizes: big,
		setup: |n| match ForceLayout.prepare_force(Generators.graph("star", n, 0), { ..ForceLayout.force_defaults, max_iterations: 1 }) {
			Ok(prepared) => prepared
			Err(_) => crash "the benchmark graph does not prepare"
		},
		run: |p| ForceLayout.place_force(p, ForceLayout.force_default_run).positions.len(),
	}),
	Bench.workload({
		name: "stress path, one iteration",
		sizes: big,
		setup: |n| match StressLayout.prepare_stress(Generators.graph("path", n, 0), { ..StressLayout.stress_defaults, mode: Pivots(n.min(16)), max_iterations: 1 }) {
			Ok(prepared) => prepared
			Err(_) => crash "the benchmark graph does not prepare"
		},
		run: |p| StressLayout.place_stress(p, StressLayout.stress_default_run).positions.len(),
	}),
	Bench.workload({ name: "overlap pileup", sizes: small, setup: |n| { positions: Generators.positions("pileup", n), sizes: List.repeat({ width: 24, height: 16 }, n) }, run: |i| Overlap.remove(i.positions, i.sizes, 4).len() }),
	Bench.workload({ name: "pack equal", sizes: big, setup: |n| List.repeat({ width: 24, height: 16 }, n), run: |boxes| Pack.pack(boxes, Pack.default_settings).positions.len() }),
	Bench.workload({ name: "metrics crossings", sizes: small, setup: |n| Generators.routes("all_crossing", n), run: |routes| Metrics.crossings(routes) }),
	route("disjoint"),
	route("shared_port"),
])

big : List(U64)
big = [1000, 2000, 4000, 8000, 16000]

small : List(U64)
small = [125, 250, 500, 1000, 2000]

tree_size = |result| match result {
	Ok(value) => value.layout.positions.len() + value.depths.len()
	Err(problems) => problems.len()
}

## `benchmarks/main.roc`'s route fixtures: `n` edges along a row of nodes,
## or from one node with fixed ports to a column of `n` others.
route = |fixture| Bench.workload({
	name: "route ${fixture}",
	sizes: small,
	setup: |n| {
		shared = fixture == "shared_port"
		positions = List.repeat(0, n + 1).map_with_index(
			|_, i| if !shared {
				{ x: i.to_f64() * 40, y: 0 }
			} else if i == 0 {
				{ x: 0, y: n.to_f64() * 10 }
			} else {
				{ x: 240 + (i % 8).to_f64() * 36, y: i.to_f64() * 20 }
			},
		)
		edges = List.repeat(0, n).map_with_index(|_, i| if (shared) { from: 0, to: i + 1 } else { from: i, to: i + 1 })
		attachments = if shared {
			edges.fold_with_index([], |rules, _, edge| rules.concat([{ edge, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) }, { edge, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) }]))
		} else {
			[]
		}
		{ ..Route.default_input, graph: { nodes: List.repeat({ width: 24, height: 16 }, n + 1), edges }, positions, attachments }
	},
	run: |input| match Route.layout(input, Route.default_settings) {
		Ok(value) => value.layout.routes.len()
		Err(problems) => problems.len()
	},
})
