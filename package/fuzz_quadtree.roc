app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Quadtree

## Compare force bits with an uncompressed four-way tree. Probe
## exact and approximate queries on the line and away from it.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	count = byte(0)
	step = [0.F64, 0.375, 0.5, 1, 27, 0.1, 1e-20, 1e14].get(byte(1) % 8) ?? crash "missing step"
	offset = byte(2).to_f64() - 128
	point = |v| if byte(3) % 2 == 0 {
		{ x: v, y: 8.F64 }
	} else {
		{ x: 8.F64, y: v }
	}
	points = List.repeat(0.U64, count).map_with_index(
		|_, i| {
			index = if (byte(4) % 2 == 0) i else count - 1 - i
			delta = if (byte(5) > 0 and index == byte(5)) 0.001.F64 else 0
			point(offset + step * index.to_f64() + delta)
		},
	)
	tree = Quadtree.build(points)
	full = Quadtree.build_tree(points, False)
	bits = |p| (p.x.to_bits(), p.y.to_bits())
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
		Fuzz.example({ name: "uneven halves", revision: "1", make: || [129, 1, 8] }),
		Fuzz.example({ name: "reversed column", revision: "1", make: || [191, 3, 125, 1, 1] }),
		Fuzz.example({ name: "off-grid interior point", revision: "1", make: || [128, 4, 24, 0, 0, 64] }),
	],
})
