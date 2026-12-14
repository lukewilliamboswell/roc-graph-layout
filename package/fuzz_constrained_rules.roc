app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Constrained

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

# Pin an alignment on one axis and use single-coordinate bands on
# the other. Every possible starting position has the same projection.
check_fixed = |graph, members, gap, mode, args| {
	rows = members.map(
		|node| {
			y = node.to_f64() * gap
			Inside({ axis: Y, nodes: [node], low: y, high: y })
		},
	)
	steps = members.drop_first(1).map(|node| Separate({ axis: Y, first: node - 1, second: node, gap }))
	input = { graph, constraints: [Align({ axis: X, nodes: members })].concat(rows).concat(steps) }
	settings = { ..Constrained.default_settings, mode, pins: [{ node: 0, x: 7, y: 0 }], max_iterations: 3 }
	match Constrained.layout(input, settings, args) {
		Ok(r) => {
			expected = members.map(|node| { x: 7.F64, y: node.to_f64() * gap })
			if r.layout.positions != expected or r.convergence != { iterations: 1, converged: True } or !r.unsatisfied.is_empty() {
				crash "fixed projection changed a coordinate or failed to settle"
			}
		}
		Err(_) => crash "fixed projection satisfies all separations"
	}
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	node_count = 2 + (byte_at(bytes, 0) % 6).to_u64()
	gap = 1 + (byte_at(bytes, 1) % 40).to_f64()
	nodes = List.repeat({}, node_count).map_with_index(
		|_, index| {
			width: (1 + byte_at(bytes, 2 + index * 2) % 40).to_f64(),
			height: (1 + byte_at(bytes, 3 + index * 2) % 40).to_f64(),
		},
	)
	edges = List.repeat(0, node_count - 1).map_with_index(|_, i| { from: i, to: i + 1 })
	members = List.repeat(0, node_count).map_with_index(|_, i| i)
	constraints = [
		Inside({ axis: X, nodes: [0], low: 0, high: 0 }),
		Align({ axis: Y, nodes: members }),
	].concat(
		List.repeat(0, node_count - 1).map_with_index(
			|_, i| Separate({ axis: X, first: i, second: i + 1, gap }),
		),
	)
	input = { graph: { nodes, edges }, constraints }
	sample = byte_at(bytes, 4)
	mode = if sample % 2 == 0 {
		Exact
	} else {
		Pivots(1 + (sample % 8).to_u64())
	}
	settings = { ..Constrained.default_settings, mode, max_iterations: 40 }
	args = { ..Constrained.default_run, seed: byte_at(bytes, 2 + node_count * 2).to_u32() }

	check_fixed(input.graph, members, gap, mode, args)
	match Constrained.layout(input, settings, args) {
		Err(_) => crash "bounded feasible constraints failed preparation"
		Ok(result) => {
			first = result.layout.positions.get(0) ?? { x: 1, y: 1 }
			finite = result.layout.positions.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
			aligned = result.layout.positions.all(|p| (p.y - first.y).abs() <= 1e-7)
			separated = result.layout.positions.fold_with_index(
				True,
				|ok, p, i|
					if i == 0 {
						ok
					} else {
						previous = result.layout.positions.get(i - 1) ?? p
						ok and p.x - previous.x >= gap - 1e-7
					},
			)
			if !finite {
				crash "constrained layout returned non-finite geometry"
			} else if first.x.abs() > 1e-7 {
				crash "constrained layout moved a node outside its generated band"
			} else if !aligned {
				crash "constrained layout violated a generated alignment"
			} else if !separated {
				crash "constrained layout violated a generated separation"
			} else if !result.unsatisfied.is_empty() {
				crash "constrained layout reported a satisfied generated rule as unsatisfied"
			} else {
				Fuzz.keep
			}
		}
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "exact path with wide gaps", revision: "1", make: || [2, 39, 8, 16, 12, 6, 4, 32, 18, 9, 42] }),
		Fuzz.example({ name: "aligned path with two pivots", revision: "1", make: || [4, 11, 8, 14, 9, 6, 20, 16, 24, 11, 3, 4, 6, 8, 7] }),
	],
	name: "graph-layout-constrained-rules",
	generator: Fuzz.list(Fuzz.u8, 64),
	test,
	show: |input| Str.inspect(input),
})
