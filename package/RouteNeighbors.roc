import RouteSort
import SlotSet

## Find enough pairs to keep all nearby parallel spans in order.
## Lines have consecutive indices in increasing coordinate order.
## Several spans may occupy a line. Closed endpoints count as overlap.
RouteNeighbors :: {}.{
	Span : { low : F64, high : F64, line : U64 }
	Pair : { a : U64, b : U64 }

	## For every two lines with spans within gap, the pairs contain
	## an increasing path between them. Each pair itself has such spans.
	pairs : List(Span), { count : U64, gap : F64 } -> List(Pair)
	pairs = |spans, { count, gap }| {
		if count < 2 or spans.len() < 2 {
			return []
		}
		starts = RouteSort.by_value(spans.map(|s| s.low))
		ends = RouteSort.by_value(spans.map(|s| s.high))
		span = |order, i| spans.get(order.get(i) ?? crash "missing event") ?? crash "missing span"
		# Use a sentinel after the last line.
		{ base, words } = SlotSet.empty(count + 1)
		var $forward = SlotSet.insert(words, base, count)
		var $before = List.repeat(count, count + 1)
		var $active = List.repeat(0.U64, count)
		var $pairs = List.with_capacity(spans.len())
		var $i = 0.U64
		var $j = 0.U64
		# Each newly occupied line links to both neighbors. When
		# the line leaves, its neighbors stay linked through it.
		# The resulting constraints hold throughout the solve.
		while $i < spans.len() {
			start = span(starts, $i)
			end = span(ends, $j)
			open = start.low - end.high <= gap
			line = if (open) start.line else end.line
			n = $active.get(line) ?? crash "missing line"
			if open {
				$i = $i + 1
				$active = $active.set(line, n + 1) ?? []
			} else {
				$j = $j + 1
				$active = $active.set(line, n - 1) ?? []
			}
			if (open and n == 0) or (!open and n == 1) {
				next = SlotSet.at_least($forward, base, line + 1)
				prior = $before.get(if (open) next else line) ?? crash "missing predecessor"
				if open {
					if prior < count {
						$pairs = $pairs.append({ a: prior, b: line })
					}
					if next < count {
						$pairs = $pairs.append({ a: line, b: next })
					}
					$before = $before.set(line, prior) ?? []
					$before = $before.set(next, line) ?? []
				} else {
					$before = $before.set(next, prior) ?? []
				}
				$forward = SlotSet.toggle($forward, { base, slot: line })
			}
		}
		$pairs
	}
}

expect {
	spans = [
		{ line: 2, low: 0, high: 12 },
		{ line: 1, low: 0, high: 2 },
		{ line: 0, low: 1, high: 10 },
		{ line: 3, low: 14, high: 15 },
	]
	RouteNeighbors.pairs(spans, { count: 4, gap: 2 }) == [{ a: 1, b: 2 }, { a: 0, b: 1 }, { a: 2, b: 3 }]
}
