app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import LayeredRank
import NetworkSimplex

# Each branch leaves a chain and rejoins it at least three layers later.
# Include ties, adjacent floating-point weights and reversed producer order.
check_branches : List(U8) -> {}
check_branches = |bytes| {
	length = 4 + ((bytes.first() ?? 0) % 8).to_u64()
	count = 1 + ((bytes.get(1) ?? 0) % 7).to_u64()
	var $edges = List.repeat(0, length - 1).map_with_index(|_, i| { from: i, to: i + 1 })
	var $weights = List.repeat(1.F64, length - 1)
	for i in 0..<count {
		b = bytes.get(2 + i * 2) ?? 0
		c = bytes.get(3 + i * 2) ?? 0
		start = b.to_u64() % (length - 3)
		end = start + 3 + c.to_u64() % (length - start - 3)
		$edges = $edges.append({ from: start, to: length + i }).append({ from: length + i, to: end })
		enter = (b % 10 + 1).to_f64() / 10
		exit = match c % 4 {
			0 => enter
			1 => F64.from_bits(enter.to_bits() + 1)
			2 => F64.from_bits(enter.to_bits() - 1)
			_ => (c % 10 + 1).to_f64() / 10
		}
		$weights = $weights.append(enter).append(exit)
	}
	n = length + count
	edges = if count % 2 == 0 {
		$edges.rev()
	} else {
		$edges
	}
	weights = if count % 2 == 0 {
		$weights.rev()
	} else {
		$weights
	}
	init = LayeredRank.initial_ranks(n, edges, [])
	forest = LayeredRank.tight_forest(n, edges, [], init.map(|r| r.to_i64_wrap()))
	reference = NetworkSimplex.refine(n, edges, weights, [], forest.ranks, forest.tree, { effort_cap: 8 + 4 * (n + edges.len()), cut_tolerance: 0, order: ByIndex })
	if LayeredRank.rank(n, edges, weights, []) != LayeredRank.normalize(n, edges, reference) {
		crash "independent branch ranks disagree with full cut recomputation"
	}
	{}
}

## Exercise tied cuts, parallel edges, isolated nodes and both vertex
## orders. Compare the unnormalized ranks too, so a wrong side shift
## cannot disappear when a component is moved back to zero.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	check_branches(bytes)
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
	budget = (mode % 7).to_u64() * edges.len()
	if LayeredRank.incremental(n, edges, weights, spans, forest.ranks, forest.tree, cap, budget) != expected {
		crash "crossing index budget changed the result"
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
		Fuzz.example({ name: "branch weights one bit apart", revision: "1", make: || [7, 3, 1, 1, 3, 2, 5, 4, 6, 7] }),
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
