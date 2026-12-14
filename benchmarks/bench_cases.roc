app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	tools: "../scripts/src/main.roc",
}

import star.Bench
import star.Star
import star.Target
import tools.BenchCases

## Measure the case reader independently of the layouts it schedules.
## Shared prefixes force a late mismatch when comparing whole IDs.
target = Star.suite([manifest(Short), manifest(SharedPrefix)])

manifest : [Short, SharedPrefix] -> Target
manifest = |kind| Bench.workload({
	name: match kind {
		Short => "manifest short IDs"
		SharedPrefix => "manifest shared prefixes"
	},
	max_growth: Linear,
	cases: [
		512.U64,
		1024,
		2048,
		4096,
		8192,
	],
	setup: |n| {
		prefix = match kind {
			Short => ""
			SharedPrefix => "force-hints-complete-exact-"
		}
		lines = List.repeat({}, n).map_with_index(|_, i| Str.replace_each(BenchCases.example, "tree-smoke", "${prefix}${i.to_str()}"))
		Str.join_with(lines, "\n")
	},
	run: |text| match BenchCases.parse("cases.jsonl", text) {
		Ok(cases) => cases.len()
		Err(_) => crash "invalid generated case"
	},
})
