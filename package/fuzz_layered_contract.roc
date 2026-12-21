app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Layered
import LayeredPreferences
import LayeredOrder
import Route

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

# Each graph edge joins consecutive nodes, so the unconstrained
# ranks are the shortest feasible extension of all-zero ranks.
# Expand every extreme rule explicitly on these tiny graphs. A
# change after n - 1 synchronous passes proves a positive cycle.
check_rules : List(U8) -> {}
check_rules = |bytes| {
	n = 2 + (byte_at(bytes, 0) % 6).to_u64()
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	edges = ids.drop_last(1).keep_if(|i| byte_at(bytes, i + 1) % 2 == 1).map(|i| { from: i, to: i + 1 })
	rules = List.repeat({}, (bytes.len() - bytes.len().min(7)) // 3).map_with_index(
		|_, i| {
			kind = byte_at(bytes, 7 + 3 * i)
			first = byte_at(bytes, 8 + 3 * i).to_u64() % n
			second = byte_at(bytes, 9 + 3 * i).to_u64() % n
			match kind % 5 {
				0 => FirstLayer(first)
				1 => LastLayer(first)
				2 => SameLayer({ first, second })
				_ => BeforeLayer({ first, second, minimum_span: 1 + kind.to_u64() % 3 })
			}
		},
	)
	links = edges.map(|e| { from: e.from, to: e.to, gap: 1.U64 }).concat(
		rules.join_map(
			|rule| match rule {
				FirstLayer(node) => ids.map(|i| { from: node, to: i, gap: 0 })
				LastLayer(node) => ids.map(|i| { from: i, to: node, gap: 0 })
				SameLayer(p) => [{ from: p.first, to: p.second, gap: 0 }, { from: p.second, to: p.first, gap: 0 }]
				BeforeLayer(p) => [{ from: p.first, to: p.second, gap: p.minimum_span }]
			},
		),
	)
	var $levels = List.repeat(0.U64, n)
	var $changed = False
	for _ in ids {
		previous = $levels
		$levels = previous.map_with_index(
			|base, i| links.fold(
				base,
				|value, link| if link.to == i {
					value.max((previous.get(link.from) ?? 0) + link.gap)
				} else {
					value
				},
			),
		)
		$changed = $levels != previous
	}
	input = { ..Layered.default_input, graph: { nodes: List.repeat({ width: 10, height: 6 }, n), edges }, layer_constraints: rules }
	match Layered.layout(input, { ..Layered.default_settings, routing: Straight }, Layered.default_run) {
		Err([ConflictingLayerConstraints]) if $changed => {}
		Ok(result) if !$changed and result.layers == $levels => {}
		_ => crash "layer constraints disagree with repeated relaxation"
	}
}

# A small transitive closure checks whether each preferred neighbor
# can follow the previous one. A new link lets every predecessor
# of its start reach every successor of its end.
check_links : List(U64), List(LayeredPreferences.Rule), List(LayeredPreferences.Rule) -> List(LayeredPreferences.Rule)
check_links = |ids, hard, links| {
	n = ids.len()
	bit = |i| (1.U64).shl_wrap(i.to_u8_wrap())
	var $reach = ids.map(bit)
	var $accepted = []
	for edge in hard.concat(links) {
		from = bit(edge.before)
		dest = $reach.get(edge.after) ?? crash "missing destination"
		if dest.bitwise_and(from) == 0 {
			$accepted = $accepted.append(edge)
			for i in ids {
				reachable = $reach.get(i) ?? crash "missing source"
				if reachable.bitwise_and(from) != 0 {
					$reach = $reach.set(i, reachable.bitwise_or(dest)) ?? []
				}
			}
		}
	}
	# A disjoint star has more leaves than the chain index can hold.
	# Its edges cannot change which hints the small graph accepts.
	# Compare every accepted link in order, including redundant ones.
	star_edges = List.repeat({}, 65).map_with_index(|_, i| { before: n, after: n + 1 + i })
	if LayeredPreferences.accept(n, hard, links) != $accepted or LayeredPreferences.accept(n + 66, star_edges.concat(hard), links) != star_edges.concat($accepted) {
		crash "preference search differs from transitive closure"
	}
	$accepted
}

check_preferences : List(U8) -> {}
check_preferences = |bytes| {
	count = 3 + (byte_at(bytes, 0) % 6).to_u64()
	n = count * 2
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	pairs = ids.take_first(count).map(|i| { before: i, after: i + count })
	hard = match byte_at(bytes, n + 1) % 3 {
		0 => pairs
		1 => ids.drop_first(1).map(|i| { before: byte_at(bytes, n + 1 + i).to_u64() % i, after: i })
		_ => pairs.concat(ids.take_first(count).map(|i| { before: (i + 1) % count, after: i + count }))
	}
	key = |node| byte_at(bytes, node + 1).to_u64() * n + node
	order = ids.sort_with(
		|a, b| if key(a) < key(b) {
			Before
		} else if a == b {
			Same
		} else {
			After
		},
	)
	links = order.drop_first(1).map_with_index(|after, i| { before: order.get(i) ?? crash "missing predecessor", after })
	accepted = check_links(ids, hard, links)
	# Removing a link starts a new path. Hard rules can still cross
	# the break and a later hint must respect any path back through it.
	split = byte_at(bytes, n + 2).to_u64() % (n - 3) + 1
	_ = check_links(ids, hard, links.take_first(split).concat(links.drop_first(split + 1)))
	input = { ..Layered.default_input, graph: { nodes: List.repeat({ width: 10, height: 6 }, n), edges: [] }, order_constraints: hard }
	hints = order.map_with_index(|node, i| { node, x: i.to_f64() * 50, y: 0.F64 })
	draw = Layered.layout(input, { ..Layered.default_settings, routing: Straight }, { hints, stability: PreserveOrder })
	match draw {
		Err(_) => crash "valid order rejected"
		Ok(r) => {
			x = |i| (r.layout.positions.get(i) ?? crash "missing ordered node").x
			for edge in accepted {
				if x(edge.before) >= x(edge.after) {
					crash "hinted order differs from transitive closure"
				}
			}
		}
	}
}

# On one layer, compare every pair in node order. Generate
# touching pins and small perturbations on either side of a tie.
check_pins : List(U8) -> {}
check_pins = |bytes| {
	n = 3 + (byte_at(bytes, 0) % 16).to_u64()
	swap = byte_at(bytes, 1) % 2 == 1
	gap = (byte_at(bytes, 2) % 4).to_f64()
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	width = |i| byte_at(bytes, i + 4).to_f64()
	nodes = ids.map(|i| if (swap) { width: 1.F64, height: width(i) } else { width: width(i), height: 1.F64 })
	var $coords = [byte_at(bytes, 3).to_f64() / 100]
	var $conflict = False
	for i in 1..<n {
		prior = $coords.last() ?? crash "missing pin"
		offset = match byte_at(bytes, n + 3 + i) % 4 {
			1 => -0.01.F64
			2 => 0.01
			_ => 0
		}
		x = prior + (width(i - 1) / 2 + width(i) / 2 + gap) + offset
		for j in 0..<i {
			if x - ($coords.get(j) ?? crash "missing earlier pin") < width(j) / 2 + width(i) / 2 + gap {
				$conflict = True
			}
		}
		$coords = $coords.append(x)
	}
	pins = $coords.map_with_index(|at, node| if (swap) { node, x: 0.F64, y: at } else { node, x: at, y: 0.F64 }).rev()
	input = { ..Layered.default_input, graph: { nodes, edges: [] } }
	settings = { ..Layered.default_settings, pins, node_gap: gap, direction: if (swap) Right else Down }
	match Layered.prepare(input, settings) {
		Ok(_) if !$conflict => {}
		Err([ConflictingPins]) if $conflict => {}
		_ => crash "pin validation differs from all pairs"
	}
}

# Compare with the direct two-key order, including layers wider
# than the coordinate sort's small input limit. Each layer starts
# in source order. Missing ranks and duplicate coordinates are legal.
check_hint_order : List(U8) -> {}
check_hint_order = |bytes| {
	flag = byte_at(bytes, 0)
	n = if (flag % 8 == 7) 256 + byte_at(bytes, 1).to_u64() else (flag % 24).to_u64()
	ids = List.repeat({}, n).map_with_index(|_, i| i)
	keys = ids.map(
		|i| {
			value = byte_at(bytes, 2 + i % 16).to_f64()
			if (flag >= 128 and i + 1 == n) F64.highest else value - 128
		},
	)
	layers = if flag % 2 == 1 {
		[ids]
	} else LayeredOrder.group_by_rank(ids.map(|i| byte_at(bytes, 2 + i).to_u64() % 4))
	expected = layers.map(
		|layer| layer.sort_with(
			|a, b| {
				x = keys.get(a) ?? crash "missing hint"
				y = keys.get(b) ?? crash "missing hint"
				if x < y or (x == y and a < b) {
					Before
				} else if x > y or (x == y and a > b) {
					After
				} else Same
			},
		),
	)
	if LayeredOrder.by_hint(layers, keys) != expected {
		crash "hinted layer lost coordinate or index order"
	}
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	check_pins(bytes)
	check_hint_order(bytes)
	check_rules(bytes)
	check_preferences(bytes)
	node_count = (byte_at(bytes, 0) % 8).to_u64()
	nodes = List.repeat({}, node_count).map_with_index(
		|_, index| {
			width: (byte_at(bytes, 1 + index * 2) % 48).to_f64(),
			height: (byte_at(bytes, 2 + index * 2) % 48).to_f64(),
		},
	)

	# Edges always point from a lower source index to a higher target index,
	# giving the layer oracle an independently known acyclic input.
	edge_count = if node_count < 2 {
		0
	} else {
		(byte_at(bytes, 17) % 13).to_u64()
	}
	# `.max(1)` changes nothing when this closure runs, but works around
	# https://github.com/roc-lang/roc/issues/12556: optimized builds otherwise
	# assume the divisor is nonzero after the closure, even when it never ran.
	edges = List.repeat({}, edge_count).map_with_index(
		|_, index| {
			from = (byte_at(bytes, 18 + index * 2).to_u64()) % (node_count - 1).max(1)
			span = node_count - from - 1
			{ from, to: from + 1 + (byte_at(bytes, 19 + index * 2).to_u64() % span.max(1)) }
		},
	)
	# Constraint pairs are selected from nodes with identical structural depth:
	# with the generated forward graph this is always safe when the graph has no
	# edges, while a simple first/last relationship is safe for larger DAGs.
	layer_constraints = if node_count == 0 {
		[]
	} else if edge_count == 0 and node_count > 1 {
		[SameLayer({ first: 0, second: 1 }), FirstLayer(0)]
	} else {
		[FirstLayer(0)]
	}
	order_constraints = if edge_count == 0 and node_count > 1 {
		[{ before: 1, after: 0 }]
	} else {
		[]
	}
	non_ranking_edges = if edge_count > 0 and byte_at(bytes, 48) % 2 == 1 {
		[edge_count - 1]
	} else {
		[]
	}
	boundaries = if node_count > 0 and byte_at(bytes, 49) % 2 == 1 {
		[{ node: 0, outline: Ellipse }]
	} else {
		[]
	}
	edge_labels = if edge_count > 0 {
		label_edge = byte_at(bytes, 50).to_u64() % edge_count
		[
			{ edge: label_edge, width: (byte_at(bytes, 51) % 24).to_f64(), height: (byte_at(bytes, 52) % 12).to_f64(), placement: Center },
			{ edge: label_edge, width: (byte_at(bytes, 53) % 12).to_f64(), height: (byte_at(bytes, 54) % 8).to_f64(), placement: Near(To) },
		]
	} else {
		[]
	}
	input = { ..Layered.default_input, graph: { nodes, edges }, boundaries, edge_labels, layer_constraints, order_constraints, non_ranking_edges }
	settings = {
		..Layered.default_settings,
		node_gap: (byte_at(bytes, 45) % 32).to_f64(),
		layer_gap: (byte_at(bytes, 46) % 64).to_f64(),
		routing: if byte_at(bytes, 47) % 5 == 0 {
			Straight
		} else {
			Orthogonal({ ..Route.default_settings, bend_penalty: (byte_at(bytes, 47) % 32).to_f64() })
		},
		ordering: if byte_at(bytes, 44) % 2 == 0 {
			Median
		} else {
			Average
		},
	}

	match Layered.prepare(input, settings) {
		Err(problems) => crash "bounded valid layered input failed preparation: ${Str.join_with(problems.map(Layered.problem_to_str), "; ")}"
		Ok(prepared) => {
			hints = LayeredInternalsForFuzz.positions(node_count).map_with_index(|point, node| { node, x: point.x, y: point.y })
			run_args = if byte_at(bytes, 55) % 2 == 0 {
				Layered.default_run
			} else {
				{ hints, stability: PreserveOrder }
			}
			one_call = Layered.layout(input, settings, run_args)
			result = Layered.layout_prepared(prepared, run_args)
			aligned = result.layout.positions.len() == node_count
				and result.layout.routes.len() == edges.len()
				and result.layers.len() == node_count
				and result.attachments.len() == (
					if settings.routing == Straight {
						0
					} else {
						edges.len()
					}
				)
				and result.label_anchors.len() == edge_labels.len()
				and result.layer_points.len() == edges.len()
			# One finite point per layer strictly between an edge's ends; straight
			# routes pass through exactly those points.
			points_hold = edges.fold_with_index(
				True,
				|ok, edge, index| {
					from_layer = result.layers.get(edge.from) ?? 0
					to_layer = result.layers.get(edge.to) ?? 0
					points = result.layer_points.get(index) ?? []
					expected = if to_layer > from_layer {
						to_layer - from_layer - 1
					} else {
						0
					}
					finite = points.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
					through = match (settings.routing, result.layout.routes.get(index)) {
						(Straight, Ok(Polyline(route_points))) => route_points.drop_first(1).drop_last(1) == points
						(Straight, Ok(Line(_, _))) => points.is_empty()
						(Straight, _) => False
						_ => True
					}
					ok and points.len() == expected and finite and through
				},
			)
			forward = edges.fold_with_index(
				True,
				|ok, edge, index| {
					from_layer = result.layers.get(edge.from) ?? 0
					to_layer = result.layers.get(edge.to) ?? 0
					ok and (non_ranking_edges.contains(index) or from_layer < to_layer)
				},
			)
			constraints_hold = layer_constraints.all(
				|rule| match rule {
					SameLayer(pair) => (result.layers.get(pair.first) ?? 0) == (result.layers.get(pair.second) ?? 0)
					BeforeLayer(item) => (result.layers.get(item.second) ?? 0) >= (result.layers.get(item.first) ?? 0) + item.minimum_span
					FirstLayer(node) => (result.layers.get(node) ?? 0) == (result.layers.fold(result.layers.first() ?? 0, |lowest, rank| lowest.min(rank)))
					LastLayer(node) => (result.layers.get(node) ?? 0) == result.layers.fold(0, |highest, rank| highest.max(rank))
				},
			)
			order_holds = order_constraints.all(
				|rule| (result.layout.positions.get(rule.before) ?? { x: 0, y: 0 }).x <= (result.layout.positions.get(rule.after) ?? { x: 0, y: 0 }).x,
			)
			valid_backward = result.backward_edges.all(|index| index < edges.len())

			if one_call == Ok(result)
				and Layered.layout(input, settings, run_args) == one_call
				and aligned
				and points_hold
				and forward
				and constraints_hold
				and order_holds
				and result.backward_edges.is_empty()
				and valid_backward {
				Fuzz.keep
			} else {
				crash "layered layout violated equivalence, determinism, alignment, or DAG layering"
			}
		}
	}
}

# Deterministic finite previous positions for the solve-only stability input.
LayeredInternalsForFuzz :: {}.{
	positions = |count| List.repeat({}, count).map_with_index(|_, i| { x: (count - i).to_f64(), y: i.to_f64() })
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "tied coordinates beside an outlier", revision: "1", make: || [135, 255, 21, 21, 2, 17] }),
		Fuzz.example({ name: "rounded gap across a zero width pin", revision: "1", make: || [0, 0, 0, 11, 6, 0, 10] }),
		Fuzz.example({ name: "hint closes three chains", revision: "1", make: || [0, 5, 1, 3, 0, 2, 4] }),
		Fuzz.example({ name: "reverse layer rules with both extremes", revision: "1", make: || [2, 0, 0, 0, 0, 0, 0, 1, 3, 0, 4, 2, 3, 2, 1, 2, 3, 0, 1, 0, 0, 0] }),
		Fuzz.example({ name: "cycle through equal layers", revision: "1", make: || [1, 1, 0, 0, 0, 0, 0, 2, 1, 2, 3, 2, 0] }),
		Fuzz.example({ name: "ordered pair on the first layer", revision: "1", make: || [2, 20, 12, 24, 8] }),
		Fuzz.example({ name: "three layers with a straight shortcut", revision: "1", make: || [3, 16, 8, 24, 12, 20, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 1, 0, 0, 1] }),
	],
	name: "graph-layout-layered-contract",
	generator: Fuzz.list(Fuzz.u8, 64),
	test,
	show: |input| Str.inspect(input),
})
