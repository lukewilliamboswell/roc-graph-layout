app [target] {
	font: "https://github.com/lukewilliamboswell/roc-font/releases/download/0.3.0/2ofTgesjS6payq9QQBJF3azSxoDW4EEjmvLVYDC8xJN8.tar.zst",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Star
import Flowchart
import FlowGeometry
import FlowSize
import TextMeasure

## The sizing contract on arbitrary text. Text that reads as a flowchart is
## sized; the sizes line up with the diagram's nodes, edges and groups, every
## length is finite and not negative, and sizing twice gives the same result.
## The same text is also measured as a single label, repeated 2 and 16
## times: the longer label must not cost more than about 8 times the
## allocations of the shorter (both are usually long enough to wrap, so like
## is compared with like), and measuring must free what it allocates.
test! : List(U8) => Fuzz.Outcome
test! = |bytes|
	match Str.from_utf8(bytes) {
		Err(_) => Fuzz.reject
		Ok(text) => {
			match Flowchart.parse(text) {
				Ok(diagram) => {
					sizes = FlowSize.sizes(diagram, FlowSize.mermaid)
					if sizes != FlowSize.sizes(diagram, FlowSize.mermaid) {
						crash "sizing the same diagram twice gave different results"
					}
					if sizes.nodes.len() != diagram.nodes.len() or sizes.edge_labels.len() != diagram.edges.len() or sizes.group_titles.len() != diagram.groups.len() {
						crash "sizes are not aligned with the diagram"
					}
					if !sizes.nodes.all(|n| valid(n.width) and valid(n.height) and block_ok(n.label)) {
						crash "a node size is not finite and non-negative"
					}
					if !sizes.group_titles.all(block_ok) {
						crash "a group title size is not finite and non-negative"
					}
					edges_ok = sizes.edge_labels.all(
						|label|
							match label {
								None => True
								Some(b) => block_ok(b)
							},
					)
					if !edges_ok {
						crash "an edge label size is not finite and non-negative"
					}
				}
				Err(_) => {}
			}
			label = label_text(text, 2)
			long = label_text(text, 16)
			style = { font: FlowSize.mermaid.font, size: 14.0, line_height: 1.1, wrap: Width(120.0), align: Middle }
			# Scaling is measured with every word wrapped onto lines of its own, so
			# both sizes pay the same per-line cost: at 120 px the small label can
			# fit on one line while the large one wraps, which is linear growth but
			# with a steeper constant than the bound allows.
			narrow = { ..style, wrap: Width(1.0) }
			small_cost = Star.measure!("allocations", || TextMeasure.block(label, narrow))
			large_cost = Star.measure!("allocations", || TextMeasure.block(long, narrow))
			# Results are dropped inside each closure: the dev backend keeps a value
			# bound to `_` alive until its block ends, which would read as a leak.
			Star.expect_no_leaks!(
				|| {
					_ = TextMeasure.block(long, style)
					{}
				},
			)
			if allocation_calls(large_cost.stats) > 10 * allocation_calls(small_cost.stats) + 256 {
				crash "measuring 8 times the text took ${allocation_calls(large_cost.stats).to_str()} allocations, against ${allocation_calls(small_cost.stats).to_str()} for one copy"
			}
			if !block_ok(TextMeasure.block(long, { ..style, wrap: NoWrap, align: Start })) {
				crash "a label size is not finite and non-negative"
			}
			Fuzz.keep
		}
	}

## Up to 64 bytes' worth of the text, repeated.
label_text : Str, U64 -> Str
label_text = |text, copies| {
	piece = Str.from_utf8_lossy(text.to_utf8().take_first(64))
	Str.join_with(List.repeat(piece, copies), " ")
}

valid : F64 -> Bool
valid = |value| F64.is_finite(value) and value >= 0.0

block_ok : FlowGeometry.TextBlock -> Bool
block_ok = |b| valid(b.width) and valid(b.height) and (b.width == 0.0 or b.height > 0.0)

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "group-and-multiline-label", revision: "1", make: || "flowchart TD\nsubgraph g [Order]\nA[Start<br/>review] -->|approved| B[Done]\nend\n".to_utf8() }),
	],
	name: "mermaid-flowchart-sizes",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| Str.inspect(Str.from_utf8_lossy(bytes)),
})

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs
