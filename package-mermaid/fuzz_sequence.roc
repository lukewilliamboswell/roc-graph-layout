app [target] {
	font: "https://github.com/lukewilliamboswell/roc-font/releases/download/0.1.2/3JcFLxX7P572R7BwYN1rNMm8kZh6HQnrVQL1oXetMmMX.tar.zst",
	layout: "../package/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import Drawing
import DiagramView
import Sequence
import SequenceDraw
import Svg
import Theme

target = Fuzz.target_with({ examples: [Fuzz.example({ name: "message", revision: "1", make: || "sequenceDiagram\nparticipant A\nparticipant B\nA->>B: hello\n".to_utf8() })], name: "sequence contract", generator: Fuzz.raw_bytes, test: verify, show: |bytes| Str.inspect(Str.from_utf8_lossy(bytes)) })

## Mutations shorter than the required header describe messages, notes and
## activations. Longer inputs exercise the parser directly.
conversation : List(U8) -> Str
conversation = |bytes| {
	var $lines = ["sequenceDiagram", "actor A as Reader", "participant B as Service"]
	for byte in bytes {
		line = match byte % 5 {
			0 => "A->>B: request ${byte.to_str()}"
			1 => "B-->>A: response"
			2 => "A->>A: retry"
			3 => "Note over A,B: wrap: a note with several words"
			_ => "A->>+B: request\nB-->>-A: reply"
		}
		$lines = $lines.append(line)
	}
	Str.join_with($lines, "\n")
}

## Each participant gets a column and each event a row. Every generated
## conversation must parse and draw deterministically.
verify : List(U8) -> Fuzz.Outcome
verify = |bytes| {
	generated = bytes.len() < "sequenceDiagram".count_utf8_bytes()
	source = if generated {
		conversation(bytes)
	} else {
		match Str.from_utf8(bytes) {
			Err(_) => return Fuzz.reject
			Ok(text) => text
		}
	}
	match Sequence.parse(source) {
		Err([]) => crash "Sequence.parse rejected input without a problem"
		Err(problems) if generated => crash "Sequence.parse rejected a generated conversation ${Str.inspect(problems)}"
		Err(_) => Fuzz.reject
		Ok(d) => {
			themes = [
				Theme.Options.{},
				Theme.Options.{ font_size: 28, max_label_width: 100, line_height: 1.8 },
				Theme.Options.{ font_size: 128, max_label_width: 800 },
				Theme.Options.{ font_size: 64, line_height: 0.1, padding: 0, wrapping: Wrap, max_label_width: 80, corners: Square },
				Theme.Options.{ wrapping: NoWrap, corners: Rounded, corner_radius: 40 },
				Theme.Options.{ padding: 0, line_width: 0, corner_radius: 0 },
				Theme.Options.{ max_label_width: 500 },
				Theme.Options.{ shadow: Shadow({ dx: -80, dy: 120, opacity: 0.3 }), line_width: 20 },
			]
			theme = themes.get(bytes.len() % themes.len()) ?? Theme.Options.{}
			if !Theme.validate(theme).is_empty() {
				crash "fuzz theme must be valid"
			}
			geometry = SequenceDraw.layout(d, theme)
			if geometry.centers.len() != d.participants.len() or geometry.rows.len() != d.events.len() {
				crash "sequence source alignment"
			}
			picture = SequenceDraw.draw(d, theme)
			if !Drawing.is_finite(picture) {
				crash "sequence finite output"
			}
			if !SequenceDraw.contains(DiagramView.finish(picture, theme), theme) {
				crash "sequence exported bounds"
			}
			if picture != SequenceDraw.draw(d, theme) {
				crash "sequence determinism"
			}
			match Sequence.draw(source, theme) {
				Err(_) => crash "parsed sequence failed to draw"
				Ok(other) => if other != DiagramView.finish(picture, theme) {
					crash "sequence one-call equivalence"
				}
			}
			match Sequence.draw(source, Theme.Options.{ font_size: F64.nan, padding: -1, line_width: F64.infinity }) {
				Ok(_) => crash "invalid sequence theme accepted"
				Err(problems) => if problems.len() < 3 {
					crash "sequence theme problems not aggregated"
				}
			}
			svg = Svg.document(picture, "Inter")
			if !svg.starts_with("<svg ") or !svg.ends_with("</svg>\n") {
				crash "sequence SVG document"
			}
			Fuzz.keep
		}
	}
}

## The generated request and reply occupy one event row each.
expect {
	bytes = [0, 1, 2, 3, 4]
	diagram = Sequence.parse(conversation(bytes))?
	_ = verify(bytes)
	diagram.events.len() == 6 and diagram.participants.len() == 2
}
