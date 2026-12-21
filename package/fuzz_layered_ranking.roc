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

# Generate edges in topological order so one pass suffices for the
# independent tight-path check below. A shortcut of span one or two
# adds no constraint. A long one must change at least one rank.
grid_input : List(U8), [Plain, Corner, Diagonals], [Rectangle, Square, Binding] -> { width : U64, height : U64, edges : List({ from : U64, to : U64 }), spans : List(U64) }
grid_input = |bytes, kind, variant| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	width = 2 + byte(1) % 9
	height = if (variant == Rectangle) 2 + byte(2) % 9 else width
	n = width * height
	var $edges = []
	for v in 0..<n {
		if v % width + 1 < width {
			$edges = $edges.append({ from: v, to: v + 1 })
		}
		if v + width < n {
			$edges = $edges.append({ from: v, to: v + width })
		}
		if kind == Corner and v == 0 {
			$edges = $edges.append({ from: v, to: n - 1 })
		} else if kind == Diagonals and v % width + 1 < width and v + width < n {
			$edges = $edges.append({ from: v, to: v + width + 1 })
		}
	}
	edges = $edges
	spans = edges.map_with_index(
		|e, i| {
			if e.to - e.from <= width {
				1 + byte(3 + i) % 11
			} else if variant == Binding and e.from == 0 {
				12 * n
			} else {
				1 + byte(3 + i) % 2
			}
		},
	)
	{ width, height, edges, spans }
}

check_grid : List(U8), [Plain, Corner, Diagonals], [Rectangle, Square, Binding] -> {}
check_grid = |bytes, kind, variant| {
	{ width, height, edges, spans } = grid_input(bytes, kind, variant)
	n = width * height
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	ranks = LayeredRank.rank(n, edges, [], spans)
	if ranks.len() != n or ranks.first() != Ok(0) or ranks != LayeredRank.rank(n, edges, [], spans) {
		crash "grid ranks are missing or inconsistent"
	}
	var $balance = List.repeat(0.I64, n)
	for i in 0..<edges.len() {
		e = edges.get(i) ?? crash "missing grid edge"
		$balance = $balance.set(e.from, ($balance.get(e.from) ?? 0) + 1) ?? []
		$balance = $balance.set(e.to, ($balance.get(e.to) ?? 0) - 1) ?? []
		if (ranks.get(e.from) ?? 0) + (spans.get(i) ?? 1) > (ranks.get(e.to) ?? 0) {
			crash "grid edge violates its minimum span"
		}
	}
	recognized = LayeredGrid.rank({ n, edges, weights: [], spans })
	if kind != Plain and variant != Square {
		# A longer shortcut or an imbalance between boundary sides can
		# change the optimum. Compare with direct simplex refinement.
		init = LayeredRank.initial_ranks(n, edges, spans)
		forest = LayeredRank.tight_forest(n, edges, spans, init.map(|r| r.to_i64_wrap()))
		expected = NetworkSimplex.refine(n, edges, [], spans, forest.ranks, forest.tree, { effort_cap: 8 + 4 * (n + edges.len()), cut_tolerance: 0, order: ByIndex })
		total = |levels| edges.fold(0.U64, |sum, e| sum + (levels.get(e.to) ?? 0) - (levels.get(e.from) ?? 0))
		if total(ranks) > total(LayeredRank.normalize(n, edges, expected)) {
			crash "grid with shortcuts exceeded the simplex cost"
		}
		if recognized == Unproven {
			return {}
		}
	}
	if recognized != Ranked(ranks) {
		crash "complete grid failed recognition"
	}
	# In the sum of all edge spans, interior ranks cancel. The
	# remaining coefficients are the net degrees on the boundary.
	# A tight path for each unit of demand proves the lower bound.
	balance = $balance
	units = |v| List.repeat(v, (balance.get(v) ?? 0).abs().to_u64_wrap())
	top = ids.take_first(width).rev()
	left = ids.drop_first(width).keep_if(|v| v % width == 0)
	right = ids.drop_last(width).keep_if(|v| v % width + 1 == width)
	bottom = ids.drop_first(n - width).rev()
	starts = top.concat(left).join_map(units)
	ends = right.concat(bottom).join_map(units)
	# At most 35 units on a 10 by 10 grid with every diagonal.
	if starts.len() != ends.len() or starts.len() > 35 {
		crash "unexpected grid boundary demand"
	}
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
	if LayeredGrid.rank({ n, edges: permuted, weights, spans: reversed }) != Ranked(other) or other != LayeredRank.rank(n, permuted, weights, reversed) {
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
		check_grid(bytes, Plain, Rectangle)
		mode = (bytes.first() ?? 0) // 16
		kind = if (mode % 2 == 0) Corner else Diagonals
		variant = match mode // 2 % 4 {
			0 => Rectangle
			1 => Binding
			_ => Square
		}
		check_grid(bytes, kind, variant)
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
		if unit <= 0 or !weights.all(|w| w == unit) or LayeredGrid.rank({ n, edges, weights, spans }) != Ranked(ranks) {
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

diagonal_tie : List(U8)
diagonal_tie = [16, 0, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1]

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "square with a corner shortcut", revision: "1", make: || [64, 4, 0, 2, 7, 4, 1, 9] }),
		Fuzz.example({ name: "square with a diagonal in each cell", revision: "1", make: || [80, 4, 0, 2, 7, 4, 1, 9] }),
		Fuzz.example({ name: "diagonals change the best corner rank", revision: "1", make: || diagonal_tie }),
		Fuzz.example({ name: "binding diagonal", revision: "1", make: || [48, 4, 0, 2, 7, 4, 1, 9] }),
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
			bytes = [16, width.to_u8_wrap(), height.to_u8_wrap()].concat(data)
			check_grid(bytes, Plain, Rectangle)
			for kind in [Corner, Diagonals] {
				if width == height {
					check_grid(bytes, kind, Square)
					check_grid(bytes, kind, Binding)
				} else if width == 0 or height == 0 {
					check_grid(bytes, kind, Rectangle)
				}
			}
		}
	}
	True
}

# On a 2 by 4 grid, edges 0 to 1 and 4 to 6 require two layers.
# The plain grid's least optimum costs 23 with the diagonals.
# Raising the last corner to rank 6 lowers that to 22. Tight paths
# from [0,0,0,2,2,4,4] to [3,3,5,5,7,7,7] prove optimality.
expect {
	{ edges, spans, .. } = grid_input(diagonal_tie, Diagonals, Rectangle)
	plain = edges.keep_if(|e| e.to - e.from <= 2)
	LayeredGrid.rank({ n: 8, edges: plain, weights: [], spans: [2, 1, 1, 1, 1, 1, 1, 2, 1, 1] }) == Ranked([0, 2, 1, 3, 2, 4, 4, 5])
		and LayeredGrid.rank({ n: 8, edges, weights: [], spans }) == Unproven
		and LayeredRank.rank(8, edges, [], spans) == [0, 2, 2, 3, 3, 4, 5, 6]
}
