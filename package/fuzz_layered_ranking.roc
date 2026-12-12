app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import LayeredRank
import NetworkSimplex

## Exercise tied cuts, parallel edges, isolated nodes and both vertex
## orders. Compare the unnormalized ranks too, so a wrong side shift
## cannot disappear when a component is moved back to zero.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	n = ((bytes.get(0) ?? 0) % 24).to_u64()
	mode = bytes.get(1) ?? 0
	var $edges = []
	var $weights = []
	var $spans = []
	if n >= 2 {
		for j in 0..<(bytes.len() // 2) {
			pair = bytes.get(2 * j) ?? 0
			data = bytes.get(2 * j + 1) ?? 0
			left = pair.to_u64() % (n - 1)
			right = left + 1 + data.to_u64() % (n - left - 1)
			e = if mode % 2 == 0 {
				{ from: left, to: right }
			} else {
				{ from: right, to: left }
			}
			$edges = $edges.append(e)
			w = (data % 9).to_f64()
			$weights = $weights.append(
				if mode % 8 == 0 {
					w / 3
				} else if mode % 4 == 1 {
					1
				} else {
					w
				},
			)
			$spans = $spans.append((pair % 4).to_u64() + 1)
		}
	}
	edges = $edges
	weights = $weights
	spans = $spans
	init = LayeredRank.initial_ranks(n, edges, spans)
	forest = LayeredRank.tight_forest(n, edges, spans, init.map(|r| r.to_i64_wrap()))
	cap = 8 + 4 * (n + edges.len())
	expected = NetworkSimplex.refine(n, edges, weights, spans, forest.ranks, forest.tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex })
	actual = LayeredRank.improve(n, edges, weights, spans, forest.ranks, forest.tree)
	if actual != expected {
		crash "rank refinement disagrees with full cut recomputation"
	}
	# Force both immediate and mid-solve fallback to cut traversal.
	if mode % 8 != 0 {
		budget = (mode % 7).to_u64() * edges.len()
		if LayeredRank.incremental(n, edges, weights, spans, forest.ranks, forest.tree, cap, budget) != expected {
			crash "crossing index budget changed the result"
		}
	}
	ranks = LayeredRank.rank(n, edges, weights, spans)
	if ranks.len() != n or ranks != LayeredRank.normalize(n, edges, expected) or ranks != LayeredRank.rank(n, edges, weights, spans) {
		crash "ranks are missing, misaligned, or inconsistent"
	}
	for i in 0..<edges.len() {
		e = edges.get(i) ?? crash "edge index"
		if (ranks.get(e.from) ?? 0) + (spans.get(i) ?? 1) > (ranks.get(e.to) ?? 0) {
			crash "minimum span violated"
		}
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "fractional weights on parallel edges", revision: "1", make: || [6, 8, 0, 5, 0, 10, 1, 2, 2, 1, 4, 3] }),
		Fuzz.example({ name: "reverse edges with no cut index budget", revision: "1", make: || [5, 7, 0, 1, 1, 3, 2, 4, 0, 3, 2, 2] }),
	],
	name: "graph-layout-layered-ranking",
	generator: Fuzz.list(Fuzz.u8, 128),
	test,
	show: |input| Str.inspect(input),
})

expect match test([9, 7, 2, 3, 0, 9, 6, 3, 4, 1, 0, 2, 4, 11, 8, 31, 2, 5]) {
	Keep => True
	Reject => False
}
