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
import LayeredFlowRandom

## Place and route each inner graph before its parent. Every bend and
## graph size must be finite.

Input : { model : LayeredFlowGraph.Model, randoms : List(LayeredFlowRandom.Random) }

input : { diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes } -> Input
input = |d| {
	r = LayeredFlow.order(LayeredFlow.layered(LayeredFlowImport.build(d.diagram, d.sizes).model), False, [])
	{ model: r.model, randoms: r.randoms }
}

phase : Input -> LayeredFlowGraph.Model
phase = |x| LayeredFlow.placed(x.model, x.randoms)

check : { diagram : LayeredFlowInput.Input, sizes : LayeredFlowInput.Sizes }, Input, LayeredFlowGraph.Model -> Try({}, Str)
check = |_, _, m| {
	if !m.edges.all(|e| e.bends.all(|b| F64.is_finite(b.x) and F64.is_finite(b.y))) {
		return Err("routing: a bend is not finite")
	}
	if !m.graphs.all(|g| F64.is_finite(g.width) and F64.is_finite(g.height) and g.width >= 0 and g.height >= 0) {
		return Err("routing: a graph's size is not finite")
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
				crash "routing: ${LayeredFlowFuzz.copies.to_str()} copies took ${allocation_calls(large_cost.stats).to_str()} allocations, against ${allocation_calls(small_cost.stats).to_str()} for ${LayeredFlowFuzz.base_copies.to_str()}"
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
				crash "routing: the same input gave different results"
			}
			match check(d, x, result) {
				Ok({}) => Fuzz.keep
				Err(problem) => crash problem
			}
		}
	}

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "separate lane bundles", revision: "1", make: || [10, 42] }),
	],
	name: "graph-layout-flow-routing",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| LayeredFlowFuzz.text(bytes, 1),
})

## fuzz regression: two independent lane bundles grew quadratically when
## repeated. The named example also runs the allocation check natively.
expect {
	_ = test([10, 42])
	True
}

## Exercise a generated mix of statements and sizes.
expect {
	_ = test([0].concat("abcdefghijklmnopqrstuvwxyz0123456789".to_utf8()))
	True
}

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs
