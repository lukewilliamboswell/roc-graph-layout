app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import LabelStrip

## Check the first free offset independently. A new label must fit at zero
## or at the far edge of an earlier label plus the requested clearance.
reference : List(LabelStrip.Span), F64 -> List(F64)
reference = |spans, gap| {
	var $placed = []
	for span in spans {
		active = $placed.keep_if(|old| old.high >= span.low)
		candidates = [0.F64].concat(active.map(|old| old.end))
		var $best = F64.infinity
		for at in candidates {
			if at < $best and active.all(|old| at >= old.end or at + span.depth + gap <= old.offset) {
				$best = at
			}
		}
		$placed = $placed.append({ high: span.high, offset: $best, end: $best + span.depth + gap })
	}
	$placed.map(|old| old.offset)
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	var $low = 0.F64
	var $spans = []
	for byte in bytes.take_first(32) {
		$low = $low + (byte % 4).to_f64()
		$spans = $spans.append({ low: $low, high: $low + (byte // 4 % 8).to_f64(), depth: (byte // 32).to_f64() / 3 })
	}
	gap = ((bytes.last() ?? 0) % 3).to_f64() / 5
	for spans in [$spans, $spans.map(|s| { ..s, depth: 1.1 })] {
		actual = LabelStrip.offsets(spans, gap)
		if actual != reference(spans, gap) or actual != LabelStrip.offsets(spans, gap) {
			crash "first-fit placement changed for ${Str.inspect(spans)}"
		}
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "graph-layout-label-strip",
	generator: Fuzz.raw_bytes,
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "closed intervals", revision: "1", make: || [4, 33, 8, 9, 10] }),
		Fuzz.example({ name: "coincident spans", revision: "1", make: || [32, 64, 96, 128] }),
		Fuzz.example({ name: "free middle lane", revision: "1", make: || [60, 36, 44, 34, 35] }),
	],
})

expect {
	spans = [
		{ low: 0.F64, high: 10.F64, depth: 2.F64 },
		{ low: 1, high: 2, depth: 2 },
		{ low: 2, high: 10, depth: 2 },
		{ low: 3, high: 4, depth: 2 },
		{ low: 11, high: 15, depth: 2 },
	]
	LabelStrip.offsets(spans, 1) == [0, 3, 6, 3, 0]
		and LabelStrip.offsets(spans, 1) == reference(spans, 1)
}

expect {
	_ = test([255, 8, 26, 27, 9, 66, 0, 0, 0])
	True
}
