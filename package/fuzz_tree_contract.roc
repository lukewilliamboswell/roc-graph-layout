app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Tree

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

node : List(U8), U64, List(Tree.Input) -> Tree.Input
node = |bytes, index, children| Tree.Spec.{
	width: (byte_at(bytes, index * 2) % 40).to_f64(),
	height: (byte_at(bytes, index * 2 + 1) % 40).to_f64(),
	children,
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	# Depth-first order is root, left child and its leaves, right child and its leaves.
	spec = node(
		bytes,
		0,
		[
			node(bytes, 1, [node(bytes, 2, []), node(bytes, 3, [])]),
			node(bytes, 4, [node(bytes, 5, []), node(bytes, 6, [])]),
		],
	)
	direction = match byte_at(bytes, 14) % 4 {
		0 => Down
		1 => Up
		2 => Left
		_ => Right
	}
	settings = {
		..Tree.default_settings,
		sibling_gap: (byte_at(bytes, 15) % 24).to_f64(),
		subtree_gap: (byte_at(bytes, 16) % 32).to_f64(),
		level_gap: (byte_at(bytes, 17) % 48).to_f64(),
		direction,
	}
	radial_settings = {
		..Tree.default_radial_settings,
		sibling_gap: settings.sibling_gap,
		subtree_gap: settings.subtree_gap,
		ring_gap: (byte_at(bytes, 18) % 48).to_f64(),
		start_angle: (byte_at(bytes, 19).to_f64() - 128) / 16,
		winding: if byte_at(bytes, 20) % 2 == 0 {
			Clockwise
		} else {
			CounterClockwise
		},
	}
	expected_depths = [0, 1, 2, 2, 1, 2, 2]

	match (Tree.prepare(spec, settings), Tree.prepare_radial(spec, radial_settings)) {
		(Ok(prepared), Ok(radial_prepared)) => {
			tidy = Tree.layout_prepared(prepared)
			radial = Tree.layout_radial_prepared(radial_prepared)
			tidy_ok = Tree.layout(spec, settings) == Ok(tidy)
				and Tree.layout(spec, settings) == Tree.layout(spec, settings)
				and tidy.depths == expected_depths
				and tidy.layout.positions.len() == 7
				and tidy.layout.routes.len() == 6
			radial_ok = Tree.layout_radial(spec, radial_settings) == Ok(radial)
				and Tree.layout_radial(spec, radial_settings) == Tree.layout_radial(spec, radial_settings)
				and radial.depths == expected_depths
				and radial.layout.positions.len() == 7
				and radial.layout.routes.len() == 6

			if tidy_ok and radial_ok {
				Fuzz.keep
			} else {
				crash "tree layout violated depth, alignment, equivalence, or determinism"
			}
		}
		_ => crash "bounded valid tree input failed preparation"
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "leftward tree with counterclockwise rings", revision: "1", make: || [16, 8, 21, 6, 8, 30, 2, 10, 17, 6, 14, 3, 22, 17, 2, 7, 14, 9, 12, 160, 1] }),
		Fuzz.example({ name: "point leaves with zero gaps", revision: "1", make: || [22, 18, 16, 12, 0, 0, 0, 0, 8, 24] }),
	],
	name: "graph-layout-tree-contract",
	generator: Fuzz.list(Fuzz.u8, 32),
	test,
	show: |input| Str.inspect(input),
})
