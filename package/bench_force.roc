app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Bench
import star.Star
import star.Target
import Quadtree

## Isolate construction of the index from the cost of querying it.
## Compare with a complete step using the same regularly spaced hints.
target = Star.suite([
	line("row", |i| { x: i, y: 0 }),
	line("reverse", |i| { x: 32 - i, y: 8 }),
	line("column", |i| { x: 4, y: i * 0.375 }),
])

line : Str, (F64 -> { x : F64, y : F64 }) -> Target
line = |name, position| Bench.workload({
	name: "quadtree ${name}",
	max_growth: Linear,
	cases: [2000.U64, 4000, 8000, 16000, 32000, 64000],
	setup: |n| List.repeat(0.U64, n).map_with_index(|_, i| position(i.to_f64())),
	run: |points| Quadtree.build(points).cells.len(),
})
