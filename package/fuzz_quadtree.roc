app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Quadtree

## Compare force bits with an uncompressed four-way tree. Probe
## exact and approximate queries on the line and away from it.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	# Exercise complete trees often enough to vary angles, scales
	# and traversal order without losing the adjacent uneven sizes.
	count = if (byte(4) % 8 >= 6) (64.U64).shl_wrap((byte(0) % 3).to_u8_wrap()) else byte(0)
	step = [0.F64, 0.375, 0.5, 1, 27, 0.1, 1e-20, 1e14].get(byte(1) % 8) ?? crash "missing step"
	offset = byte(2).to_f64() - 128
	point = |v| if byte(3) % 2 == 0 {
		{ x: v, y: 8.F64 }
	} else {
		{ x: 8.F64, y: v }
	}
	points = List.repeat(0.U64, count).map_with_index(
		|_, i| {
			# Rotate insertion order independently of the query order.
			slot = if (byte(3) % 4 >= 2) (i + 3) % count else i
			index = if (byte(4) % 2 == 0) slot else count - 1 - slot
			delta = if (byte(5) > 0 and index == byte(5)) 0.001.F64 else 0
			point(offset + step * index.to_f64() + delta)
		},
	)
	tree = Quadtree.build(points)
	full = Quadtree.build_tree(points, False)
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	if tree.line != Plane and count >= 2 {
		# Vary the query permutation independently of insertion order.
		# The result must still be in the original point order.
		order = if (byte(6) % 2 == 0) [] else points.map_with_index(|_, i| count - 1 - i)
		theta = (byte(7) % 33).to_f64() / 32
		forces = Quadtree.line_repulsions(
			tree,
			{
				positions: points,
				order,
				theta,
			},
		)
		if forces.map(bits) != points.map(|p| bits(Quadtree.repulsion_at(full, p, theta))) {
			crash "batched line forces disagree with individual queries"
		}
	}
	for query in [point(offset), point(offset + byte(6).to_f64() * step), { x: 3.F64, y: 1.25.F64 }] {
		for theta in [0.F64, 0.9, byte(7).to_f64() / 32] {
			if bits(Quadtree.repulsion_at(tree, query, theta)) != bits(Quadtree.repulsion_at(full, query, theta)) {
				crash "compressed quadtree changed the force"
			}
		}
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "graph-layout-quadtree",
	generator: Fuzz.list(Fuzz.u8, 8),
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "exact complete column", revision: "1", make: || [128, 1, 78, 1, 1, 0, 1, 0] }),
		Fuzz.example({ name: "mirrored row", revision: "1", make: || [128, 3, 128, 0, 0, 0, 0, 29] }),
		Fuzz.example({ name: "mirrored column in reverse order", revision: "1", make: || [130, 1, 78, 1, 0, 0, 1, 32] }),
		Fuzz.example({ name: "uneven halves", revision: "1", make: || [129, 1, 8] }),
		Fuzz.example({ name: "exact rotated row", revision: "1", make: || [129, 1, 8, 2, 0, 0, 0, 0] }),
		Fuzz.example({ name: "reversed column", revision: "1", make: || [191, 3, 125, 1, 1] }),
		Fuzz.example({ name: "off-grid interior point", revision: "1", make: || [128, 4, 24, 0, 0, 64] }),
	],
})
