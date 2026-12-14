app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Layered

# Enumerate all positions of each node on its row. With at most three
# nodes per row, the complete product has at most 216 orders.
orders : U64 -> List(List(F64))
orders = |width| match width {
	1 => [[0]]
	2 => [[0, 1], [1, 0]]
	3 => [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
	_ => crash "unexpected layer width"
}

# Compare each pair once. Strict inversions exclude edges sharing a
# node, and count every copy of a parallel edge against other edges.
score : List(F64), List({ from : U64, to : U64 }), U64 -> U64
score = |positions, edges, first_width| {
	x = |node| positions.get(node) ?? crash "missing node position"
	var $total = 0.U64
	for i in 0..<edges.len() {
		a = edges.get(i) ?? crash "missing first edge"
		for j in 0..<i {
			b = edges.get(j) ?? crash "missing second edge"
			if (a.from < first_width) == (b.from < first_width) and (x(a.from) - x(b.from)) * (x(a.to) - x(b.to)) < 0 {
				$total = $total + 1
			}
		}
	}
	$total
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	shape = (bytes.first() ?? 0).to_u64()
	a = 1 + shape % 3
	b = 1 + shape // 3 % 3
	c = 1 + shape // 9 % 3
	layers = List.repeat(0.U64, a).concat(List.repeat(1, b)).concat(List.repeat(2, c))
	edges = bytes.drop_first(2).map(
		|byte| {
			code = byte.to_u64() % 18
			source = code // 3 % 3
			destination = code % 3
			if code < 9 {
				{ from: source % a, to: a + destination % b }
			} else {
				{ from: a + source % b, to: a + b + destination % c }
			}
		},
	)
	# Only the rules assign layers. This includes isolated nodes and
	# gaps with no edges, without adding edges to the crossing score.
	rules = layers.drop_first(1).map_with_index(
		|layer, i| if layer == (layers.get(i) ?? crash "missing layer") {
			SameLayer({ first: i, second: i + 1 })
		} else {
			BeforeLayer({ first: i, second: i + 1, minimum_span: 1 })
		},
	)
	input = {
		..Layered.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 6 }, layers.len()), edges },
		non_ranking_edges: edges.map_with_index(|_, i| i),
		layer_constraints: rules,
	}
	var $minimum = U64.highest
	for first in orders(a) {
		for second in orders(b) {
			for third in orders(c) {
				$minimum = $minimum.min(score(first.concat(second).concat(third), edges, a))
			}
		}
	}
	# A full prefix search needs at most 15 + 6 * 15 + 36 * 15 choices.
	limit = (bytes.get(1) ?? 0).to_u64()
	full = limit % 2 == 0
	settings = { ..Layered.default_exact_settings, routing: Straight, effort_cap: if (full) 645 else limit // 2 }
	result = match Layered.layout_exact(input, settings) {
		Ok(value) => value
		Err(_) => crash "valid layered graph rejected"
	}
	match Layered.prepare_exact(input, settings) {
		Err(_) => crash "valid layered graph rejected in preparation"
		Ok(prepared) => {
			if result != Layered.layout_exact_prepared(prepared) or Ok(result) != Layered.layout_exact(input, settings) {
				crash "exact layout differs between runs"
			}
		}
	}
	positions = result.layout.positions
	if result.layers != layers or positions.len() != layers.len() or result.layout.routes.len() != edges.len() or result.layer_points != List.repeat([], edges.len()) or !result.backward_edges.is_empty() {
		crash "exact layout lost a node, layer or edge"
	}
	for i in 0..<positions.len() {
		p = positions.get(i) ?? crash "missing node"
		if !p.x.is_finite() or !p.y.is_finite() {
			crash "non-finite node position"
		}
		for j in 0..<i {
			q = positions.get(j) ?? crash "missing prior node"
			if layers.get(i) == layers.get(j) and (p.x == q.x or p.y != q.y) {
				crash "node positions do not define a strict layer ordering"
			}
		}
	}
	inside = |p, node| {
		center = positions.get(node) ?? crash "missing endpoint"
		(p.x - center.x).abs() <= 5.000001 and (p.y - center.y).abs() <= 3.000001
	}
	for i in 0..<edges.len() {
		edge = edges.get(i) ?? crash "missing edge"
		match result.layout.routes.get(i) {
			Ok(Line(start, end)) if inside(start, edge.from) and inside(end, edge.to) => {}
			_ => crash "route does not match its edge"
		}
	}
	actual = score(positions.map(|p| p.x), edges, a)
	if actual < $minimum or (result.proven_optimal and actual != $minimum) or (full and !result.proven_optimal) {
		crash "exact crossing score disagrees with exhaustive enumeration"
	}
	if !full {
		sweep = match Layered.layout(input, { ..Layered.default_settings, routing: Straight }, Layered.default_run) {
			Ok(value) => value
			Err(_) => crash "sweep rejected graph"
		}
		if actual > score(sweep.layout.positions.map(|p| p.x), edges, a) or (settings.effort_cap == 0 and sweep.layout != result.layout) {
			crash "capped ordering lost the sweep result"
		}
	}
	Fuzz.keep
}

parallel : List(U8)
parallel = [13, 0, 0, 1, 3, 4, 0, 1, 3, 4, 9, 10, 12, 13]

mixed : List(U8)
mixed = [26, 0, 1, 3, 5, 7, 8, 9, 10, 11, 12, 13, 14, 17]

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "parallel ties across two gaps", revision: "1", make: || parallel }),
		Fuzz.example({ name: "three interacting orders", revision: "1", make: || mixed }),
		Fuzz.example({ name: "early stop with a crossing", revision: "1", make: || mixed.set(1, 7) ?? [] }),
	],
	name: "graph-layout-layered-exact",
	generator: Fuzz.list(Fuzz.u8, 20),
	test,
	show: |bytes| Str.inspect(bytes),
})

expect {
	for shape in 0.U64..<27 {
		_ = test(mixed.set(0, shape.to_u8_wrap()) ?? [])
	}
	for bytes in [[], parallel, mixed.set(1, 1) ?? [], mixed.set(1, 7) ?? []] {
		_ = test(bytes)
	}
	True
}
