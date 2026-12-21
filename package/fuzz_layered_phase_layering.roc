app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Star
import LayeredFlowFuzz
import LayeredFlowInput
import LayeredFlow
import LayeredFlowGraph
import LayeredFlowImport

## The layering phase (cycle breaking, label nodes, network simplex
## layering, long-edge splitting and port sorting): every node of a graph
## lies in exactly one of its layers, and every edge between two nodes of
## one graph runs between neighbouring layers or within one.

Input : LayeredFlowGraph.Model

input : { diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes } -> Input
input = |d| LayeredFlowImport.build(d.diagram, d.sizes).model

phase : Input -> LayeredFlowGraph.Model
phase = |m| LayeredFlow.layered(m)

check : { diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes }, Input, LayeredFlowGraph.Model -> Try({}, Str)
check = |_, _, m| {
	var $seen = List.repeat(0, m.nodes.len())
	for g in 0..<m.graphs.len() {
		layers = LayeredFlowGraph.graph(m, g).layers
		for l in 0..<layers.len() {
			for n in layers.get(l) ?? [] {
				$seen = $seen.set(n, ($seen.get(n) ?? 0) + 1) ?? $seen
				node = LayeredFlowGraph.node(m, n)
				if node.graph != g or node.layer != l {
					return Err("layering: a node's layer does not list it")
				}
			}
		}
	}
	if $seen.any(|c| c > 1) {
		return Err("layering: a node is in two layers")
	}
	for e in 0..<m.edges.len() {
		edge = LayeredFlowGraph.edge(m, e)
		if edge.source != LayeredFlowGraph.nil and edge.target != LayeredFlowGraph.nil {
			s = LayeredFlowGraph.node(m, LayeredFlowGraph.port(m, edge.source).node)
			t = LayeredFlowGraph.node(m, LayeredFlowGraph.port(m, edge.target).node)
			if s.graph == t.graph and s.layer != LayeredFlowGraph.nil and t.layer != LayeredFlowGraph.nil and t.layer > s.layer + 1 {
				return Err("layering: an edge skips a layer")
			}
		}
	}
	Ok({})
}

## Four times as many copies must stay within the shared growth bound.
## The phase must free everything it allocates.
test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	outcome = test(bytes)
	match (LayeredFlowFuzz.diagram(bytes, LayeredFlowFuzz.base_copies), LayeredFlowFuzz.diagram(bytes, LayeredFlowFuzz.copies)) {
		(Some(small), Some(large)) => {
			small_input = input(small)
			large_input = input(large)
			small_cost = Star.measure!("allocations", || phase(small_input))
			large_cost = Star.measure!("allocations", || phase(large_input))
			# Results are dropped inside each closure: the dev backend keeps a value
			# bound to `_` alive until its block ends, which would read as a leak.
			Star.expect_no_leaks!(
				|| {
					_ = phase(large_input)
					{}
				},
			)
			if !LayeredFlowFuzz.within_bound(allocation_calls(small_cost.stats), allocation_calls(large_cost.stats)) {
				crash "layering: ${LayeredFlowFuzz.copies.to_str()} copies took ${allocation_calls(large_cost.stats).to_str()} allocations, against ${allocation_calls(small_cost.stats).to_str()} for ${LayeredFlowFuzz.base_copies.to_str()}"
			}
		}
		_ => {}
	}
	outcome
}

test : List(U8) -> Fuzz.Outcome
test = |bytes|
	match LayeredFlowFuzz.diagram(bytes, 1) {
		None => Fuzz.reject
		Some(d) => {
			x = input(d)
			result = phase(x)
			if result != phase(x) {
				crash "layering: the same input gave different results"
			}
			match check(d, x, result) {
				Ok({}) => Fuzz.keep
				Err(problem) => crash problem
			}
		}
	}

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "previous-layer-sources", revision: "1", make: || [10, 10, 3, 8] }),
		Fuzz.example({ name: "mixed-layer-order", revision: "1", make: || [43, 10, 10] }),
		Fuzz.example({ name: "mixed-layer-order-dense", revision: "1", make: || [254, 197, 254, 10] }),
	],
	name: "graph-layout-flow-layering",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| LayeredFlowFuzz.text(bytes, 1),
})

expect {
	_ = test([0].concat("abcdefghijklmnopqrstuvwxyz0123456789".to_utf8()))
	True
}

# Both allocations and reallocations count toward the shared growth bound.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs

## fuzz regression: dense virtual layers keep source-index alignment and
## deterministic geometry. The named example also checks allocation growth.
expect match test([10, 10, 3, 8]) {
	Keep => True
	Reject => False
}

## fuzz regression: mixed real and virtual cyclic layers stay deterministic.
expect match test([43, 10, 10]) {
	Keep => True
	Reject => False
}

## fuzz regression: dense cyclic layers preserve source-index alignment.
expect match test([254, 197, 254, 10]) {
	Keep => True
	Reject => False
}
