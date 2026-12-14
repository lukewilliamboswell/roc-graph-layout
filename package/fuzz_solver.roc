app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Solver

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	n = ((bytes.first() ?? 0) % 16).to_u64()
	vars = List.repeat(0, n).map_with_index(
		|_, i| {
			b = (bytes.get(i + 1) ?? 0).to_f64()
			{ position: b / 17, weight: 1 + b / 19 }
		},
	)
	rules = bytes.take_first(64).map_with_index(
		|b, i| {
			left: b.to_u64() % (n + 1),
			right: (bytes.get(i + 1) ?? 0).to_u64() % (n + 1),
			gap: b.to_f64() / 13 - 3,
		},
	)
	result = Solver.project(vars, rules)
	# Exercise both schedules even on small inputs that usually finish
	# within the initial scan budget.
	for budget in [0.U64, rules.len(), U64.highest] {
		candidate = Solver.project_with_budget(vars, rules, budget)
		if candidate.map(|x| x.to_bits()) != result.map(|x| x.to_bits()) {
			crash "rechecking incident rules changed the projection"
		}
	}
	# Changing the producer order must not change which blocks merge.
	reversed = rules.map_with_index(|rule, i| rules.get(rules.len() - i - 1) ?? rule)
	if result != Solver.project(vars, reversed) {
		crash "projection changed with rule order"
	}
	# Out-of-range requirements and self-pairs have no effect.
	valid = rules.keep_if(|r| r.left < n and r.right < n and r.left != r.right)
	if result != Solver.project(vars, valid) {
		crash "ignored requirements affected projection"
	}
	if result.len() != n or !result.all(F64.is_finite) or result != Solver.project(vars, rules) {
		crash "invalid or unstable projection"
	}
	# A fractional self-pair cannot move any variable. It forces the
	# member-by-member arithmetic for comparison with exact shifts.
	check = |variables, constraints| {
		original = Solver.project(variables, constraints)
		control = Solver.project(variables, constraints.append({ left: 0, right: 0, gap: 0.1 }))
		if original.map(|x| x.to_bits()) != control.map(|x| x.to_bits()) {
			crash "projection changed bits with a redundant self-pair"
		}
		{}
	}
	check(vars, rules.map_with_index(|r, i| { ..r, gap: (bytes.get(i) ?? 0).to_f64() / 8 - 3 }))
	tied = vars.map(|v| { ..v, position: 0 })
	indices = List.repeat(0, n).map_with_index(|_, i| i).drop_first(1)
	gap = 0.1 + (bytes.get(1) ?? 0).to_f64() / 13
	check(tied, indices.map(|i| { left: i, right: i - 1, gap }))
	check(tied, indices.map(|i| { left: i - 1, right: i, gap }))
	check(tied, indices.map(|i| { left: i, right: 0, gap: i.to_f64() / 2 }))
	# Force varied gaps through the independent member-by-member path.
	amount = |i| (1 + (bytes.get(i) ?? 0).to_f64()) / 100
	check(tied, indices.map(|i| { left: i, right: i - 1, gap: amount(i) }))
	check(tied, indices.map(|i| { left: i, right: 0, gap: amount(i) }))
	check(vars, indices.map(|i| { left: i - 1, right: i, gap: amount(i) }))
	# Reverse the node numbering within adjacent pairs. The desired
	# positions put each rule back in the original merge order.
	node = |i| if i.bitwise_xor(1) < n {
		i.bitwise_xor(1)
	} else i
	ordered = vars.map_with_index(|v, i| { ..v, position: node(i).to_f64() / 100 })
	check(ordered, indices.map(|i| { left: node(i), right: node(i - 1), gap: amount(i) }))
	check(ordered, indices.map(|i| { left: node(i), right: node(0), gap: amount(i) }))
	# Increasing desired positions force even the smallest gap to
	# join. Longer mixed sequences exhaust the direct replay budget.
	if bytes.len() >= 4 {
		moving = List.repeat({}, 38 + n).map_with_index(|_, i| { position: 6 * i.to_f64(), weight: 1 + amount(i) })
		check(moving, moving.map_with_index(|_, i| { left: i, right: 0.U64, gap: amount(i % bytes.len()) }).drop_first(1))
		# Vary the length and scale of runs between ordinary gaps.
		# An almost cancelled sum can still depend on the final run.
		small = if (bytes.get(0) ?? 0) % 2 == 0 {
			1.0e-20
		} else 1.0e-100
		check(
			moving,
			moving.map_with_index(
				|_, i| {
					j = i % bytes.len()
					factor = if (bytes.get(j) ?? 0) < 128 {
						small
					} else 1
					{ left: i, right: 0.U64, gap: amount(j) * factor }
				},
			).drop_first(1),
		)
		# Spread the exponents beyond a single integer grid. The
		# final position can absorb a shift even when the shift
		# itself depends on a tiny step.
		check(
			moving,
			moving.map_with_index(
				|_, i| {
					r = (bytes.get(i % bytes.len()) ?? 0).to_u64()
					exp = (769 + r).shl_wrap(52)
					{ left: i, right: 0.U64, gap: F64.from_bits(exp.plus_wrap(i % 17).minus_wrap(8)) }
				},
			).drop_first(1),
		)
		# Small changes between almost equal gaps need more precision
		# than the larger changes between powers of two.
		check(
			moving,
			moving.map_with_index(
				|_, i| {
					r = (bytes.get(i % bytes.len()) ?? 0).to_u64()
					distance = F64.from_bits(((1016 + r % 9).shl_wrap(52)).plus_wrap((r // 9) % 9).minus_wrap(4))
					{ left: i, right: 0.U64, gap: distance }
				},
			).drop_first(1),
		)
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "graph-layout-solver",
	generator: Fuzz.list(Fuzz.u8, 64),
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "mixed exponents at a hub", revision: "1", make: || [15, 254, 214, 42, 21, 207, 112, 105, 254, 5, 11, 120, 6] }),
		Fuzz.example({ name: "widely separated gap sizes", revision: "1", make: || [7, 98, 24, 3, 182, 205, 146, 4, 111, 55, 195] }),
		Fuzz.example({ name: "nearly equal powers of two", revision: "1", make: || [0, 45, 12, 41, 8, 29, 18, 36, 4, 23, 69, 54, 67] }),
		Fuzz.example({ name: "mixed shifts at every leaf", revision: "1", make: || [6, 8, 99, 17, 219, 11, 12, 58, 249, 101, 5] }),
		Fuzz.example({ name: "reordered leaves", revision: "1", make: || [14, 40, 25, 90, 15, 35, 24, 42] }),
		Fuzz.example({ name: "varying gaps at a hub", revision: "1", make: || [12, 121, 130, 119, 154, 139, 220, 185, 211, 199, 251, 250] }),
		Fuzz.example({ name: "fractional chain", revision: "1", make: || [15, 0, 8, 2, 5, 0, 3] }),
		Fuzz.example({ name: "overlapping merge boundaries", revision: "1", make: || [10, 9, 8, 6, 5, 3, 4, 7, 2, 1, 0, 55, 53, 74, 82, 48] }),
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
		Fuzz.example({ name: "repeated edges", revision: "1", make: || [4, 1, 2, 1, 2, 2, 1, 6, 7, 1] }),
	],
})
