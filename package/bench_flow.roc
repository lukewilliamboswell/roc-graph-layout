app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import LayeredFlow
import LabelStrip
import LayeredFlowImport
import LayeredFlowInput
import LayeredFlowRandom
import LayeredFlowRoute
import LayeredFlowLayers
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
	).concat([
		label_order("ordered"),
		label_order("reverse"),
		label_order("ties"),
		label_order("shuffled"),
		label_order("outlier"),
		label_order("equal"),
		label_gaps("blocked"),
		label_gaps("clear"),
		label_gaps("equal"),
		label_gaps("varied"),
		placement_index("dense"),
		placement_index("reverse"),
		placement_index("sparse"),
		placement_index("scattered"),
		placement_index("blocked"),
		labels("wide", Mixed),
	]).concat(["wide", "incoming", "reverse", "parallel"].map(port_order)).concat(
		["ordered", "reverse", "ties", "mixed", "ports", "disjoint", "nested", "shuffled", "opposed", "alternating", "crossing", "irregular", "interleaved", "clusters", "islands", "crowded", "bundles", "conflict", "branches"].map(lane_order),
	).concat(
		["mixed", "reverse", "partial", "partial reverse", "balanced"].map(advancing_groups),
	).concat(
		["partial", "touch", "unequal", "unbalanced", "critical", "dense", "dense bundles"].map(advancing_lanes),
	).concat(
		["bands", "opposing", "asymmetric", "separate", "staggered", "reversed", "shuffle branches", "shuffle bands", "shuffle opposing", "shuffle separate", "shuffle staggered"].map(mixed_lanes),
	).concat(
		["cycle", "interleaved", "acyclic"].map(tied_lanes),
	).concat(
		["equal", "asymmetric", "many", "separate", "shuffle equal", "shuffle asymmetric", "shuffle many", "shuffle separate"].map(varied_lanes),
	).concat(
		["bands", "shuffle bands", "varied", "shuffle varied", "nested", "unequal", "shuffle unequal", "nested unequal", "same direction", "separated"].map(close_lanes),
	).concat(["both", "shuffle", "lower", "upper", "wide", "reverse", "separated"].map(sparse_lanes)).concat(["ordered", "reverse", "ties", "equal", "mixed"].map(port_positions)).append(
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
	edges: List.repeat(0, count).map_with_index(
		|_, i| match kind {
			"chain" => { from: Node(i), to: Node(i + 1) }
			"incoming" => { from: Node(i + 1), to: Node(0) }
			"reverse" => { from: Node(count - i), to: Node(0) }
			"parallel" => { from: Node(0), to: Node(1) }
			_ => { from: Node(0), to: Node(i + 1) }
		},
	),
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

# Let every second label expire. A deeper label cannot fit in
# any of the holes. The clear control frees one contiguous span.
label_order : Str -> Target
label_order = |kind| Bench.workload({
	name: "label order ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384, 32768],
	setup: |n| List.repeat(0, n).map_with_index(
		|_, i| {
			key = match kind {
				"reverse" => (n - i).to_f64()
				"ties" => ((n - i) // 4).to_f64()
				"shuffled" => ((157 * i) % n).to_f64()
				"outlier" if i == 0 => 1e30
				"outlier" => (n - i).to_f64()
				"equal" => 0
				_ => i.to_f64()
			}
			{ key, index: i }
		},
	),
	run: |keys| (LayeredFlowLabels.sort(keys).get(keys.len() // 2) ?? crash "empty order").index,
})

label_gaps : Str -> Target
label_gaps = |name| Bench.workload({
	name: "label gaps ${name}",
	max_growth: Linear,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192, 16384, 32768],
	setup: |n| List.repeat(0, n).map_with_index(
		|_, i| {
			initial = i < n // 2
			{
				low: if initial {
					0.F64
				} else {
					1
				},
				high: if initial and (name == "clear" or i % 2 == 0) {
					0.F64
				} else {
					2
				},
				depth: if initial or name == "equal" {
					1.F64
				} else if name == "varied" {
					2.F64 + i.to_f64() / 8192
				} else {
					2
				},
			}
		},
	),
	run: |boxes| LabelStrip.offsets(boxes, 0.5).last() ?? 0.F64,
})

# The blocked case concentrates the initial hash positions in
# one eighth of the old table. The other cases keep the same count.
placement_ids : Str, U64 -> List(U64)
placement_ids = |kind, n| {
	if kind == "blocked" {
		var $ids = List.with_capacity(n)
		for id in 0..<(16 * n) {
			if id.times_wrap(11400714819323198485) % (2 * n + 1) < n // 4 {
				$ids = $ids.append(id)
				if $ids.len() == n {
					break
				}
			}
		}
		return $ids
	}
	List.repeat(0, n).map_with_index(
		|_, i| if kind == "dense" {
			n + i
		} else if kind == "reverse" {
			n - 1 - i
		} else if kind == "sparse" {
			257 * i
		} else {
			16 * i
		},
	)
}

placement_index : Str -> Target
placement_index = |name| Bench.workload({
	name: "placement index ${name}",
	max_growth: Linear,
	cases: [128.U64, 256, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| placement_ids(name, n),
	run: |ids| {
		map = LayeredFlowPlace.inverse(ids)
		ids.fold(0.U64, |sum, id| sum + LayeredFlowPlace.local_index(map, id))
	},
})

expect [128.U64, 256, 512, 1024, 2048, 4096, 8192, 16384].all(|n| placement_ids("blocked", n).len() == n)

# Import and assign layers once. Only model ordering runs under counters.
port_order : Str -> Target
port_order = |kind| Bench.workload({
	name: "port order ${kind}",
	cases: [128.U64, 256, 512, 1024, 2048, 4096, 8192, 16384],
	max_growth: Linear,
	setup: |n| {
		model = LayeredFlowImport.build(diagram(kind, n), sizes_of(n)).model
		LayeredFlowLayers.prepare(model, 0, { ..LayeredFlowLayers.features(model, 0, True), model_order: False })
	},
	run: |model| LayeredFlowLayers.sort_by_model_order(model, 0).nodes.len(),
})

# A single segment with many ports isolates collecting unique coordinates.
port_positions : Str -> Target
port_positions = |kind| Bench.workload({
	name: "port positions ${kind}",
	max_growth: Linear,
	cases: [8192.U64, 16384, 32768, 65536],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = match kind {
				"reverse" => n - 1 - i
				"ties" => i // 2
				"mixed" => (137 * i) % n
				"equal" => 0
				_ => i
			}
			x.to_f64()
		},
	),
	run: |values| LayeredFlowRoute.positions(values).len(),
})

# Measure the same dependency choice the router makes before assigning lanes.
lane_order : Str -> Target
lane_order = |kind| Bench.workload({
	name: "lane dependencies ${kind}",
	max_growth: Linear,
	cases: if kind == "ordered" or kind == "reverse" or kind == "ties" {
		[64.U64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384]
	} else {
		[64.U64, 128, 256, 512, 1024, 2048]
	},
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			# Repeat a permutation of the far ends in separate
			# regions. Dependencies cannot cross between them.
			width = match kind {
				"clusters" => (n // 2).max(1)
				"islands" => 32
				_ => n
			}
			x = match kind {
				"reverse" => n - 1 - i
				"ties" => i // 2
				"mixed" if i % 2 == 1 => i + 3 * n
				"shuffled" | "alternating" | "crossing" | "irregular" | "interleaved" | "clusters" | "islands" | "crowded" | "bundles" | "conflict" | "branches" => (157 * i) % n
				"disjoint" => i * 20
				_ => i
			}
			separate = kind == "clusters" or kind == "islands"
			offset = if separate {
				(x // width) * (16 * width)
			} else {
				0
			}
			a = if kind == "bundles" {
				(8 * x).to_f64()
			} else if separate {
				(offset + 4 * (x % width)).to_f64()
			} else {
				(4 * x).to_f64()
			}
			b = if kind == "bundles" {
				(16 * n + 8 * ((53 * x) % n)).to_f64()
			} else if kind == "irregular" or kind == "branches" or kind == "interleaved" or separate {
				(offset + 8 * width + 4 * ((53 * x) % width)).to_f64()
			} else if kind == "disjoint" {
				a + 20
			} else if kind == "nested" or kind == "shuffled" or kind == "opposed" or kind == "alternating" {
				(12 * n).to_f64() - a
			} else {
				a + (8 * n).to_f64()
			}
			alternating = kind == "opposed" or kind == "alternating" or kind == "crossing" or kind == "interleaved" or separate
			segment = if kind == "branches" {
				{ ..LayeredFlowRoute.no_segment, incoming: [b - 1, b], outgoing: [a] }
			} else if kind == "crowded" {
				{ ..LayeredFlowRoute.no_segment, incoming: [b - 5, b], outgoing: [a, a + 5] }
			} else if (kind == "conflict" or kind == "bundles") and x % 2 == 1 {
				{ ..LayeredFlowRoute.no_segment, incoming: [a, a + 1], outgoing: [b - 1, b] }
			} else if (kind == "mixed" and i % 2 == 1) or (alternating and x % 2 == 1) {
				{ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] }
			} else if kind == "ports" or kind == "bundles" or kind == "conflict" {
				{ ..LayeredFlowRoute.no_segment, incoming: [b - 1, b], outgoing: [a, a + 1] }
			} else {
				{ ..LayeredFlowRoute.no_segment, incoming: [b], outgoing: [a] }
			}
			LayeredFlowRoute.with_extent(segment)
		},
	),
	run: |segments| match LayeredFlowRoute.fan_dependencies(segments, 0.2, 4) {
		Some(gap) => gap.deps.len()
		None => LayeredFlowRoute.dependencies(segments, 0.2, 4).gap.deps.len()
	},
})

# Give opposite directions different counts at the two ends.
# Both strides permute each power-of-two ladder. The first
# changes source order. The second changes only the far ends.
mixed_lanes : Str -> Target
mixed_lanes = |kind| Bench.workload({
	name: "lane dependencies mixed ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = 157 * i % n
			a = (8 * x).to_f64()
			y = if kind.starts_with("shuffle ") {
				53 * x % n
			} else if kind == "reversed" {
				n - 1 - x
			} else {
				x
			}
			b = (16 * n + 8 * y).to_f64()
			rising = if kind == "shuffle branches" {
				False
			} else if kind == "separate" or kind == "shuffle separate" {
				x >= n // 2
			} else {
				x % 2 == 1
			}
			(left, right) = match kind {
				"bands" | "shuffle bands" => (x % 2 == 1, x % 2 == 1)
				"asymmetric" => (False, True)
				"staggered" | "shuffle staggered" | "shuffle branches" => (x % 2 == 1, x % 2 == 0)
				_ => (x % 3 == 1, x % 3 == 1)
			}
			low = if left {
				[a, a + 1]
			} else {
				[a]
			}
			high = if right {
				[b - 1, b]
			} else {
				[b]
			}
			LayeredFlowRoute.with_extent(
				if rising {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				},
			)
		},
	),
	run: |segs| match LayeredFlowRoute.lane_dependencies(segs, 0.2, 4, LayeredFlowRandom.from_seed(1)) {
		Some(done) => done.gap.deps.len()
		None => crash "mixed port benchmark fell back to pair scoring"
	},
})

# More than six signed combinations of port counts no longer fit
# in the small score table. Repeat each case with shuffled ends.
varied_lanes : Str -> Target
varied_lanes = |kind| Bench.workload({
	name: "lane dependencies varied ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = 157 * i % n
			p = 1 + x % 5
			q = match kind {
				"equal" | "shuffle equal" => p
				"many" | "shuffle many" => 1 + (x // 5) % 11
				_ => 1 + (x // 5) % 5
			}
			y = if kind.starts_with("shuffle ") {
				53 * x % n
			} else {
				x
			}
			low = LayeredFlowRoute.upto(p).map(|k| (16 * x + k).to_f64())
			high = LayeredFlowRoute.upto(q).map(|k| (32 * n + 16 * y - k).to_f64()).rev()
			rising = if kind == "separate" or kind == "shuffle separate" {
				x >= n // 2
			} else {
				x % 2 == 1
			}
			LayeredFlowRoute.with_extent(
				if rising {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				},
			)
		},
	),
	run: |segs| match LayeredFlowRoute.lane_dependencies(segs, 0.2, 4, LayeredFlowRandom.from_seed(1)) {
		Some(done) => done.gap.deps.len()
		None => crash "varied port benchmark fell back to pair scoring"
	},
})

# Extend one port past its neighbor at either end or both.
# The wide pairs stay disjoint but incur a penalty larger than
# one crossing. The separated control has neither effect.
sparse_lanes : Str -> Target
sparse_lanes = |kind| Bench.workload({
	name: "lane dependencies sparse ${kind}",
	max_growth: Linear,
	cases: [128.U64, 256, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = 157 * i % n
			j = if kind == "shuffle" {
				53 * x % n
			} else if kind == "reverse" {
				n - x - 1
			} else x
			a = (32 * x).to_f64()
			b = (32 * n + 32 * j).to_f64()
			low = if kind == "wide" {
				LayeredFlowRoute.upto(21).map(|k| a - 29 * (x % 2).to_f64() + k.to_f64() * 0.125)
			} else if kind == "upper" or kind == "separated" {
				[a, a + 1]
			} else [a, a + 33]
			high = if kind == "lower" or kind == "separated" or kind == "wide" {
				[b, b + 1]
			} else [b, b + 33]
			LayeredFlowRoute.with_extent(
				if x % 2 == 0 {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				},
			)
		},
	),
	run: |segs| match LayeredFlowRoute.lane_dependencies(segs, 0.05, 4, LayeredFlowRandom.from_seed(1)) {
		Some(done) => done.gap.deps.len()
		None => crash "interleaved groups fell back to pair scoring"
	},
})

# Unequal port counts can give opposing lanes different penalties.
# The separated control moves neighboring groups beyond the threshold.
close_lanes : Str -> Target
close_lanes = |kind| Bench.workload({
	name: "lane dependencies close ${kind}",
	max_growth: Linear,
	cases: [512.U64, 1024, 2048, 4096, 8192, 16384],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = 157 * i % n
			p = if kind.ends_with("bands") {
				1 + x % 3
			} else if kind.starts_with("nested") {
				1 + (x // 2) % 5
			} else {
				1 + x % 5
			}
			q = if kind.ends_with("unequal") {
				1 + (x // 5) % 5
			} else {
				p
			}
			stride = if kind == "separated" {
				10.U64
			} else {
				5
			}
			group = if kind.starts_with("shuffle ") {
				53 * (x // 2) % (n // 2)
			} else {
				x // 2
			}
			a = 32 * (x // 2) + stride * (x % 2)
			b = 32 * n + 32 * group + stride * (x % 2)
			low = LayeredFlowRoute.upto(p).map(|k| (a + k).to_f64())
			high = if kind.starts_with("nested") {
				LayeredFlowRoute.upto(q).map(|k| (64 * n - b - k).to_f64()).rev()
			} else {
				LayeredFlowRoute.upto(q).map(|k| (b + k).to_f64())
			}
			rising = if kind == "same direction" {
				x % 4 < 2
			} else {
				x % 2 == 1
			}
			LayeredFlowRoute.with_extent(
				if rising {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				},
			)
		},
	),
	run: |segs| match LayeredFlowRoute.lane_dependencies(segs, 0.2, 4, LayeredFlowRandom.from_seed(1)) {
		Some(done) => done.gap.deps.len()
		None => crash "nearby groups fell back to pair scoring"
	},
})

# Each third nests its far ends. The middle third has two
# ports at both ends. Opposing directions form a cycle whose
# tied choices span one or more thirds of the source list.
tied_lanes : Str -> Target
tied_lanes = |kind| Bench.workload({
	name: "lane dependencies tied ${kind}",
	max_growth: Linear,
	cases: [384.U64, 768, 1536, 3072, 6144, 12288, 24576],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = if kind == "interleaved" {
				157 * i % n
			} else {
				i
			}
			block = n // 3
			y = (x // block) * block + block - 1 - x % block
			mid = x // block == 1
			a = (8 * x).to_f64()
			b = (16 * n + 8 * y).to_f64()
			low = if mid {
				[a, a + 1]
			} else {
				[a]
			}
			high = if mid {
				[b - 1, b]
			} else {
				[b]
			}
			LayeredFlowRoute.with_extent(
				if mid or kind == "acyclic" {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				},
			)
		},
	),
	run: |segs| match LayeredFlowRoute.lane_dependencies(segs, 0.2, 4, LayeredFlowRandom.from_seed(1)) {
		Some(done) => done.gap.deps.len()
		None => crash "tied port benchmark fell back to pair scoring"
	},
})

# Alternate the direction of adjacent lanes and then permute the input.
# With a growing conflict distance each lane can have many neighbours.
advancing_lanes : Str -> Target
advancing_lanes = |kind| Bench.workload({
	name: "lane dependencies ${kind}",
	max_growth: Linear,
	cases: [64.U64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = (157 * i) % n
			a = match kind {
				"critical" => x.to_f64() / 8
				"partial" | "touch" => (8 * x).to_f64()
				_ => (2 * x).to_f64()
			}
			b = match kind {
				"partial" => a + (4 * n).to_f64() + 4
				"touch" => a + (4 * n).to_f64()
				_ => (16 * n + 8 * x).to_f64()
			}
			bundle = kind == "unbalanced" or kind == "dense bundles"
			low = if bundle {
				[a, a + 1]
			} else {
				[a]
			}
			high = if bundle {
				[b - 1, b]
			} else {
				[b]
			}
			LayeredFlowRoute.with_extent(
				if x % 2 == 1 {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				},
			)
		},
	),
	run: |segs| {
		distance = if kind.starts_with("dense") {
			segs.len().to_f64() / 3
		} else {
			4
		}
		match LayeredFlowRoute.fan_dependencies(segs, 0.2, distance) {
			Some(gap) => gap.deps.len()
			None => LayeredFlowRoute.dependencies(segs, 0.2, distance).gap.deps.len()
		}
	},
})

# Both ends advance, but the neighboring port groups overlap.
# The balanced control keeps two ports at each end.
advancing_groups : Str -> Target
advancing_groups = |kind| Bench.workload({
	name: "lane dependencies advancing ${kind}",
	max_growth: Linear,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| LayeredFlowRoute.upto(n).map(
		|i| {
			x = 157 * i % n
			a = (4 * x).to_f64()
			b = (if (kind.starts_with("partial")) (2 * n + 4 * x) else (16 * n + 4 * x)).to_f64()
			low = [a, a + 5]
			high = if kind == "balanced" {
				[b - 5, b]
			} else if x % 2 == 0 {
				[b]
			} else {
				[b - 5, b - 1, b]
			}
			LayeredFlowRoute.with_extent(
				if kind.ends_with("reverse") {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				},
			)
		},
	),
	run: |segs| match LayeredFlowRoute.lane_dependencies(segs, 0.2, 4, LayeredFlowRandom.from_seed(1)) {
		Some(done) => done.gap.deps.len()
		None => crash "advancing lanes required pair scoring"
	},
})
