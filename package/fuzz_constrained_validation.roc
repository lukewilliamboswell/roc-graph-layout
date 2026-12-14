app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Constrained

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

axis_value = |positions, node, axis| {
	p = positions.get(node) ?? { x: 0, y: 0 }
	match axis {
		X => p.x
		Y => p.y
	}
}

violated = |positions, constraint|
	match constraint {
		Separate(rule) => axis_value(positions, rule.second, rule.axis) - axis_value(positions, rule.first, rule.axis) < rule.gap - 1e-9
		Align(rule) => {
			values = rule.nodes.map(|node| axis_value(positions, node, rule.axis))
			first = values.get(0) ?? 0
			values.any(|value| (value - first).abs() > 1e-9)
		}
		Inside(rule) => rule.nodes.any(
			|node| {
				value = axis_value(positions, node, rule.axis)
				value < rule.low - 1e-9 or value > rule.high + 1e-9
			},
		)
	}

# Independent maximum path closure over small signed integer graphs.
# A positive diagonal proves a cycle. Every reported edge must have
# a return path that more than cancels its gap.
check_cycles : List(U8), U64 -> {}
check_cycles = |bytes, count| {
	rules = List.repeat(0, bytes.len() / 3).map_with_index(
		|_, i| {
			left = byte_at(bytes, i * 3).to_u64() % count
			right = (left + 1 + byte_at(bytes, i * 3 + 1).to_u64() % (count - 1)) % count
			{ left, right, gap: (byte_at(bytes, i * 3 + 2) % 11).to_f64() - 5 }
		},
	)
	var $best = List.repeat(0.F64 - F64.infinity, count * count)
	for edge in rules {
		at = edge.left * count + edge.right
		$best = $best.set(at, ($best.get(at) ?? crash "missing edge").max(edge.gap)) ?? []
	}
	for k in 0..<count {
		for i in 0..<count {
			for j in 0..<count {
				path = ($best.get(i * count + k) ?? crash "missing prefix") + ($best.get(k * count + j) ?? crash "missing suffix")
				at = i * count + j
				if path > ($best.get(at) ?? crash "missing path") {
					$best = $best.set(at, path) ?? []
				}
			}
		}
	}
	best = $best
	ids = List.repeat(0, count).map_with_index(|_, i| i)
	positive = ids.any(|i| (best.get(i * count + i) ?? 0) > 0)
	input = {
		graph: { nodes: List.repeat({ width: 1, height: 1 }, count), edges: [] },
		constraints: rules.map(|r| Separate({ axis: X, first: r.left, second: r.right, gap: r.gap })),
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Ok(_) if !positive => {}
		Err(problems) if positive and !problems.is_empty() => {
			for p in problems {
				match p {
					UnsatisfiableSeparation(i) => {
						r = rules.get(i) ?? crash "missing reported edge"
						if (best.get(r.right * count + r.left) ?? crash "missing return") + r.gap <= 0 {
							crash "reported rule has no positive return path"
						}
					}
					_ => crash "unexpected separation diagnostic"
				}
			}
		}
		_ => crash "separation validation disagrees with path closure"
	}
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	count = 2 + (byte_at(bytes, 0) % 5).to_u64()
	check_cycles(bytes, count)
	gap = 1 + (byte_at(bytes, 1) % 30).to_f64()
	nodes = List.repeat({ width: 10, height: 10 }, count)
	edges = List.repeat(0, count - 1).map_with_index(|_, i| { from: i, to: i + 1 })
	chain = List.repeat(0, count - 1).map_with_index(|_, i| Separate({ axis: X, first: i, second: i + 1, gap }))
	members = List.repeat(0, count).map_with_index(|_, i| i)
	feasible = [Inside({ axis: X, nodes: [0], low: 0, high: 0 }), Align({ axis: Y, nodes: members })].concat(chain)
	infeasible = if byte_at(bytes, 2) % 2 == 0 {
		[Separate({ axis: X, first: 0, second: 1, gap }), Separate({ axis: X, first: 1, second: 0, gap })]
	} else {
		[Align({ axis: X, nodes: [0, 1] }), Separate({ axis: X, first: 0, second: 1, gap })]
	}
	sample = byte_at(bytes, 4)
	mode = if sample % 2 == 0 {
		Exact
	} else {
		Pivots(1 + (sample % 8).to_u64())
	}
	settings = { ..Constrained.default_settings, mode, max_iterations: 32 }
	args = { ..Constrained.default_run, seed: byte_at(bytes, 3).to_u32() }

	match Constrained.prepare({ graph: { nodes, edges }, constraints: infeasible }, settings) {
		Ok(_) => crash "deliberately infeasible constraints prepared successfully"
		Err(problems) if problems.is_empty() => crash "infeasible constraints returned no validation problem"
		Err(_) => {}
	}

	input = { graph: { nodes, edges }, constraints: feasible }
	match Constrained.prepare(input, settings) {
		Err(_) => crash "bounded feasible constraints failed preparation"
		Ok(prepared) => {
			result = Constrained.layout_prepared(prepared, args)
			expected = feasible.fold_with_index(
				[],
				|acc, rule, i| if violated(result.layout.positions, rule) {
					acc.append(i)
				} else {
					acc
				},
			)
			if result.layout.positions.len() != count or result.layout.routes.len() != edges.len() or result != Constrained.layout_prepared(prepared, args) {
				crash "constrained result lost source alignment or determinism"
			} else if result.unsatisfied != expected {
				crash "constrained unsatisfied indices disagree with independent rule checks"
			} else if Constrained.layout(input, settings, args) != Ok(result) {
				crash "constrained one-call layout differs from prepared layout"
			} else {
				Fuzz.keep
			}
		}
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "signed cycle with outgoing tail", revision: "1", make: || [3, 0, 4, 4, 3, 7, 4, 0, 8, 0, 0, 9] }),
		Fuzz.example({ name: "opposing separations", revision: "1", make: || [4, 19, 0, 11, 0] }),
		Fuzz.example({ name: "separation inside an alignment", revision: "1", make: || [2, 7, 1, 17, 1] }),
	],
	name: "graph-layout-constrained-validation",
	generator: Fuzz.list(Fuzz.u8, 32),
	test,
	show: |input| Str.inspect(input),
})
