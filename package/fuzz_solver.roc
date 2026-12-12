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
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "graph-layout-solver",
	generator: Fuzz.list(Fuzz.u8, 64),
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
		Fuzz.example({ name: "repeated edges", revision: "1", make: || [4, 1, 2, 1, 2, 2, 1, 6, 7, 1] }),
	],
})
