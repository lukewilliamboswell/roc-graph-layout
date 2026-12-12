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
import LayeredFlowPlace

## The placement phase (port placement, margins, label placement and
## Brandes and Koepf's node placement, per graph): positions are finite
## and nodes keep their order down each layer without overlapping.

Input : LayeredFlowGraph.Model

input : { diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes } -> Input
input = |d| LayeredFlow.order(LayeredFlow.layered(LayeredFlowImport.build(d.diagram, d.sizes).model), False, []).model

phase : Input -> LayeredFlowGraph.Model
phase = |m0| {
	var $m = m0
	for g in LayeredFlow.bottom_up(m0) {
		$m = LayeredFlowPlace.prepare($m, g, LayeredFlow.vertical(LayeredFlowGraph.graph($m, g).direction))
		$m = LayeredFlowPlace.brandes_koepf($m, g)
	}
	$m
}

check : { diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes }, Input, LayeredFlowGraph.Model -> Try({}, Str)
check = |_, _, m| {
	if !m.nodes.all(|n| F64.is_finite(n.x) and F64.is_finite(n.y)) {
		return Err("placement: a position is not finite")
	}
	for g in 0..<m.graphs.len() {
		for layer in LayeredFlowGraph.graph(m, g).layers {
			for i in 1..<layer.len() {
				a = LayeredFlowGraph.node(m, layer.get(i - 1) ?? 0)
				b = LayeredFlowGraph.node(m, layer.get(i) ?? 0)
				if a.y + a.height + a.margin.bottom > b.y - b.margin.top + 0.001 {
					return Err("placement: two nodes of a layer overlap")
				}
			}
		}
	}
	Ok({})
}

within : Input, Input, U64, U64 -> Bool
within = |_, _, small, large| LayeredFlowFuzz.within_bound(small, large)

## Cost: `LayeredFlowFuzz.copies` copies of the statements must not cost
## more than `LayeredFlowFuzz.allowed_growth` times the allocations of
## `LayeredFlowFuzz.base_copies` copies (plus a constant), and the phase must
## free everything it allocates.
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
			if !within(small_input, large_input, allocation_calls(small_cost.stats), allocation_calls(large_cost.stats)) {
				crash "placement: ${LayeredFlowFuzz.copies.to_str()} copies took ${allocation_calls(large_cost.stats).to_str()} allocations, against ${allocation_calls(small_cost.stats).to_str()} for ${LayeredFlowFuzz.base_copies.to_str()}"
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
				crash "placement: the same input gave different results"
			}
			match check(d, x, result) {
				Ok({}) => Fuzz.keep
				Err(problem) => crash problem
			}
		}
	}

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "unequal branches of a sideways diamond", revision: "1", make: || [7, 4, 3, 0, 2, 16, 20, 10, 14, 20, 22, 16, 12, 24, 8, 12, 4, 28, 8, 16, 10, 6] }),
	],
	name: "graph-layout-flow-placement",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| LayeredFlowFuzz.text(bytes, 1),
})

expect {
	_ = test([0].concat("abcdefghijklmnopqrstuvwxyz0123456789".to_utf8()))
	True
}

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs
