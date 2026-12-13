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
	pairs = |spans, { count, gap }| sweep(spans, { count, relation: Within(gap) })

	## A shared endpoint or a point alone contributes no parallel length.
	overlapping : List(Span), U64 -> List(Pair)
	overlapping = |spans, count| sweep(spans.keep_if(|s| s.high > s.low), { count, relation: Interior })

	sweep : List(Span), { count : U64, relation : [Within(F64), Interior] } -> List(Pair)
	sweep = |spans, { count, relation }| {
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
			open = match relation {
				Within(gap) => start.low - end.high <= gap
				Interior => start.low < end.high
			}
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

## Nearby spans remain connected through intervening lines.
expect {
	spans = [
		{ line: 2, low: 0, high: 12 },
		{ line: 1, low: 0, high: 2 },
		{ line: 0, low: 1, high: 10 },
		{ line: 3, low: 14, high: 15 },
	]
	RouteNeighbors.pairs(spans, { count: 4, gap: 2 }) == [{ a: 1, b: 2 }, { a: 0, b: 1 }, { a: 2, b: 3 }]
}

## A point can hide two parallel runs from the proximity sweep.
## Only the runs contribute to the spacing objective.
expect {
	spans = [
		{ line: 0.U64, low: 0.F64, high: 10.F64 },
		{ line: 1, low: 1, high: 1 },
		{ line: 2, low: 2, high: 9 },
		{ line: 3, low: 10, high: 12 },
	]
	links = RouteNeighbors.pairs(spans, { count: 4, gap: 2 })
	!links.contains({ a: 0, b: 2 }) and RouteNeighbors.overlapping(spans, 4) == [{ a: 0, b: 2 }]
}
