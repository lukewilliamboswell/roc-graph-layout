app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import LayeredGrid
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

# Summing edge lengths along every row and column leaves the sum
# of the end ranks minus the sum of the start ranks. Any pairing of
# these ends and starts gives a lower bound via path lengths. Prove
# the bound is attained by checking reachability on tight edges alone.
check_grid : List(U8) -> {}
check_grid = |bytes| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	width = 2 + byte(1) % 9
	height = 2 + byte(2) % 9
	n = width * height
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	var $edges = []
	for v in ids {
		if v % width + 1 < width {
			$edges = $edges.append({ from: v, to: v + 1 })
		}
		if v + width < n {
			$edges = $edges.append({ from: v, to: v + width })
		}
	}
	edges = $edges
	spans = edges.map_with_index(|_, i| 1 + byte(3 + i) % 11)
	ranks = LayeredRank.rank(n, edges, [], spans)
	if ranks.len() != n or ranks.first() != Ok(0) or LayeredGrid.rank(n, edges, [], spans) != Some(ranks) {
		crash "complete grid did not return one rank per node from zero"
	}
	starts = ids.take_first(width).rev().concat(ids.keep_if(|v| v % width == 0))
	ends = ids.keep_if(|v| v % width == width - 1).concat(ids.drop_first(n - width).rev())
	# At most 20 boundary entries, counting both copies of each corner.
	bit = |i| (1.U64).shl_wrap(i.to_u8_wrap())
	var $seen = List.repeat(0.U64, n)
	for i in 0..<starts.len() {
		v = starts.get(i) ?? crash "missing grid start"
		$seen = $seen.set(v, ($seen.get(v) ?? 0).bitwise_or(bit(i))) ?? []
	}
	for i in 0..<edges.len() {
		{ from, to } = edges.get(i) ?? crash "missing grid edge"
		minimum = (ranks.get(from) ?? 0) + (spans.get(i) ?? 1)
		actual = ranks.get(to) ?? 0
		if actual < minimum {
			crash "grid edge violates its minimum span"
		}
		if actual == minimum {
			$seen = $seen.set(to, ($seen.get(to) ?? 0).bitwise_or($seen.get(from) ?? 0)) ?? []
		}
	}
	for i in 0..<ends.len() {
		v = ends.get(i) ?? crash "missing grid end"
		if ($seen.get(v) ?? 0).bitwise_and(bit(i)) == 0 {
			crash "grid ranks miss the tight path lower bound"
		}
	}
	# Renumber by column so recognition starts along the other axis.
	rename = |v| v % width * height + v // width
	permuted = edges.rev().map(|e| { from: rename(e.from), to: rename(e.to) })
	weights = List.repeat(2.F64, edges.len())
	reversed = spans.rev()
	other = LayeredRank.rank(n, permuted, weights, reversed)
	if LayeredGrid.rank(n, permuted, weights, reversed) != Some(other) or other != LayeredRank.rank(n, permuted, weights, reversed) {
		crash "renumbered grid failed recognition or repeated ranking"
	}
	if other.len() != n or !ids.all(|v| other.get(rename(v)) == ranks.get(v)) {
		crash "grid ranks changed under renumbering or uniform weight scaling"
	}
	{}
}

# Rectangular meshes have long cuts. Vary the embedding and edge
# order. Compare ranks before removing the offset of each component.
check_mesh : List(U8) -> {}
check_mesh = |bytes| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	width = 8 + byte(1) % 3
	n = width * (8 + byte(2) % 3)
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % width + 1 < width).map(|i| { from: i, to: i + 1 })
	down = ids.drop_last(width).map(|i| { from: i, to: i + width })
	all = right.concat(down)
	ordered = if byte(3) % 2 == 0 {
		all
	} else {
		all.rev()
	}
	edges = if byte(4) % 2 == 0 {
		ordered
	} else {
		ordered.keep_if(|e| byte(7 + e.from) % 7 != 1)
	}
	spans = edges.map_with_index(
		|_, i| if byte(5) % 2 == 0 {
			if i % 7 == 0 {
				2.U64
			} else {
				1
			}
		} else {
			1 + byte(7 + i) % 3
		},
	)
	weights = if byte(6) % 2 == 0 {
		[]
	} else if byte(6) % 4 == 3 {
		edges.map_with_index(|_, i| (1 + byte(7 + i) % 5).to_f64())
	} else {
		edges.map_with_index(|_, i| (1 + byte(7 + i) % 10).to_f64() / 10)
	}
	init = LayeredRank.initial_ranks(n, edges, spans)
	forest = LayeredRank.tight_forest(n, edges, spans, init.map(|r| r.to_i64_wrap()))
	cap = 8 + 4 * (n + edges.len())
	expected = NetworkSimplex.refine(n, edges, weights, spans, forest.ranks, forest.tree, { effort_cap: cap, cut_tolerance: 0, order: ByIndex })
	if LayeredRank.improve(n, edges, weights, spans, forest.ranks, forest.tree) != expected {
		crash "mesh rank refinement disagrees with full cut recomputation"
	}
	# The same tie must win even if refinement stops before
	# a compressed run is split again.
	limit = 1 + byte(7) % n
	partial = NetworkSimplex.refine(n, edges, weights, spans, forest.ranks, forest.tree, { effort_cap: limit, cut_tolerance: 0, order: ByIndex })
	if LayeredRank.incremental(n, edges, weights, spans, forest.ranks, forest.tree, limit, 1) != partial {
		crash "partial mesh refinement changed an intermediate rank"
	}
	{}
}

## Exercise tied cuts, parallel edges, isolated nodes and both vertex
## orders. Compare the unnormalized ranks too, so a wrong side shift
## cannot disappear when a component is moved back to zero.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	check_branches(bytes)
	if (bytes.first() ?? 0) % 16 == 0 {
		check_mesh(bytes)
		check_grid(bytes)
	}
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
	if ranks.len() != n or ranks != LayeredRank.rank(n, edges, weights, spans) {
		crash "ranks are missing or inconsistent"
	}
	# A complete grid can choose a different optimum or beat a capped
	# refinement. All other inputs must keep the simplex tie exactly.
	reference = LayeredRank.normalize(n, edges, expected)
	if ranks != reference {
		unit = weights.first() ?? 0
		if unit <= 0 or !weights.all(|w| w == unit) or LayeredGrid.rank(n, edges, weights, spans) != Some(ranks) {
			crash "ranks disagree with full cut recomputation"
		}
		total = |levels| edges.fold(0.U64, |sum, e| sum + (levels.get(e.to) ?? 0) - (levels.get(e.from) ?? 0))
		if total(ranks) > total(reference) {
			crash "grid rank cost exceeds simplex cost"
		}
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
		Fuzz.example({ name: "two rows with irregular spans", revision: "1", make: || [16, 8, 0, 3, 7, 4, 1, 9, 11, 15] }),
		Fuzz.example({ name: "every seventh grid edge spans two layers", revision: "1", make: || [16, 2, 2] }),
		Fuzz.example({ name: "weighted grid with an early stop", revision: "1", make: || [48, 2, 1, 1, 0, 1, 3, 17, 2, 1, 4, 5, 9] }),
		Fuzz.example({ name: "reversed mesh with missing edges", revision: "1", make: || [32, 1, 2, 1, 1, 1, 1, 1, 5, 3, 2, 8, 4, 3, 5, 1] }),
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

expect {
	for width in 0..<9.U64 {
		for height in 0..<9.U64 {
			data = List.repeat({}, 125).map_with_index(|_, i| (17 * i + i * i + width * height).to_u8_wrap())
			check_grid([16, width.to_u8_wrap(), height.to_u8_wrap()].concat(data))
		}
	}
	True
}
