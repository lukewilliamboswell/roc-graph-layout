app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import LayeredFlow
import LayeredFlowImport
import LayeredFlowInput
import LayeredFlowLabels
import LayeredFlowLoops
import LayeredFlowPlace
import LayeredFlowFixtures
import LayeredFlowFuzz

## Benchmark workloads for the coordinated flow layout, phase by phase, on
## the numeric chain and wide graphs of `flow_phase_bench.roc`: no text,
## parser or drawing takes part.
##
##     roc build --opt=speed package/bench_flow.roc --output=flow-bench
##     ./flow-bench bench
##     ./flow-bench bench 'labels wide' --agent
##
## Chain and wide cases count edges. The routing regression counts copies. A `chain` is a path of that
## many edges; `wide` is one node with that many children. Each phase
## workload builds the phases before it in `setup`, so only the named phase
## is measured; `label control` runs the label phase with no labels.
target = Star.suite(
	["chain", "wide"].join_map(
		|kind| [
			phase("construct", kind, |d| LayeredFlowImport.build(d.diagram, d.sizes).model.nodes.len()),
			Bench.workload({ name: "layers ${kind}", max_growth: Linear, cases, setup: |n| LayeredFlowImport.build(diagram(kind, n), sizes_of(n)).model, run: |m| LayeredFlow.layered(m).nodes.len() }),
			Bench.workload({ name: "order ${kind}", max_growth: Linear, cases, setup: |n| LayeredFlow.layered(LayeredFlowImport.build(diagram(kind, n), sizes_of(n)).model), run: |l| LayeredFlow.order(l, False, []).model.nodes.len() }),
			Bench.workload({
				name: "place ${kind}",
				max_growth: Linear,
				cases,
				setup: |n| LayeredFlow.order(LayeredFlow.layered(LayeredFlowImport.build(diagram(kind, n), sizes_of(n)).model), False, []),
				run: |o| LayeredFlow.placed(o.model, o.randoms).nodes.len(),
			}),
			labels(kind, Uniform),
			labels(kind, Absent),
			phase(
				"layout",
				kind,
				|d| {
					result = LayeredFlow.layout_raw(d.diagram, d.sizes)
					result.nodes.len() + result.edges.len()
				},
			),
		],
	).append(labels("wide", Mixed)).append(
		Bench.workload({
			name: "place and route independent copies",
			cases: [8, 16, 32, 64],
			max_growth: Linear,
			setup: |count| {
				match LayeredFlowFuzz.diagram([10, 42], count) {
					None => crash "routing regression must generate a diagram"
					Some(d) => LayeredFlow.order(LayeredFlow.layered(LayeredFlowImport.build(d.diagram, d.sizes).model), False, [])
				}
			},
			run: |ordered| LayeredFlow.placed(ordered.model, ordered.randoms).edges.len(),
		}),
	),
)

cases : List(U64)
cases = [50, 100, 200, 400, 800]

diagram : Str, U64 -> LayeredFlowInput.Input
diagram = |kind, count| {
	direction: Down,
	nodes: List.repeat({ container: Root }, count + 1),
	edges: List.repeat(0, count).map_with_index(|_, i| { from: Node(if (kind == "chain") i else 0), to: Node(i + 1) }),
	groups: [],
	spacing: LayeredFlowFixtures.root_spacing,
	padding: { top: 12, right: 12, bottom: 12, left: 12 },
}

sizes_of : U64 -> LayeredFlowInput.Sizes
sizes_of = |count| { nodes: List.repeat({ width: 51, height: 77 }, count + 1), edge_labels: List.repeat(None, count), group_titles: [] }

phase : Str, Str, ({ diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes } -> U64) -> Target
phase = |name, kind, run| Bench.workload({ name: "${name} ${kind}", max_growth: Linear, cases, setup: |n| { diagram: diagram(kind, n), sizes: sizes_of(n) }, run })

## Endpoint-label margins for every edge, or the same phase with no labels.
labels : Str, [Uniform, Mixed, Absent] -> Target
labels = |kind, mode| Bench.workload({
	max_growth: Linear,
	name: match mode {
		Uniform => "labels ${kind}"
		Mixed => "labels mixed ${kind}"
		Absent => "label control ${kind}"
	},
	cases: if kind == "wide" and mode != Absent {
		cases.concat([1600, 3200])
	} else {
		cases
	},
	setup: |n| {
		ordered = LayeredFlow.order(LayeredFlow.layered(LayeredFlowImport.build(diagram(kind, n), sizes_of(n)).model), False, [])
		model = LayeredFlowPlace.margins(LayeredFlowPlace.place_ports(LayeredFlowLoops.restore(ordered.model, 0), 0), 0)
		labels_for_edges = List.repeat(0, n).map_with_index(
			|_, i| {
				height = if mode == Mixed {
					14 + (i % 2).to_f64()
				} else {
					14
				}
				if mode == Absent {
					{ from: None, to: None }
				} else {
					{ from: Some({ width: 16.328125, height }), to: Some({ width: 28.53125, height: 26 }) }
				}
			},
		)
		{ model, labels: labels_for_edges }
	},
	run: |s| {
		result = LayeredFlowLabels.margins(s.model, 0, s.labels)
		result.nodes.fold(0.0, |sum, node| sum + node.margin.right + node.margin.bottom).to_u64_try() ?? 0
	},
})
