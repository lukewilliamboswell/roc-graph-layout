import RouteSort

## Nearest wall on each side of a sliding segment. The input is
## sorted by column. Spans are closed and include wall clearance.
RouteWalls :: {}.{
	Span : { low : F64, high : F64, wall : Bool }
	Limits : { before : List(U64), after : List(U64) }

	## Missing neighbors use the number of spans as a sentinel.
	limits : List(Span) -> Limits
	limits = |spans| {
		n = spans.len()
		if !spans.any(|s| s.wall) {
			none = List.repeat(n, n)
			return { before: none, after: none }
		}
		# Compress coincident endpoints to the same leaf.
		values = spans.map(|s| s.low).concat(spans.map(|s| s.high))
		order = RouteSort.by_value(values)
		first = order.first() ?? crash "at least one wall"
		var $ranks = List.repeat(0.U64, values.len())
		var $prior = values.get(first) ?? crash "missing endpoint"
		var $rank = 0.U64
		for i in order {
			value = values.get(i) ?? crash "missing endpoint"
			if value != $prior {
				$rank = $rank + 1
				$prior = value
			}
			$ranks = $ranks.set(i, $rank) ?? []
		}
		base = $rank + 1
		ranks = $ranks
		ranges = spans.map_with_index(
			|s, i| {
				lo: base + (ranks.get(i) ?? crash "missing low"),
				hi: base + (ranks.get(i + n) ?? crash "missing high"),
				wall: s.wall,
			},
		)
		{ before: scan(ranges, base, True), after: scan(ranges, base, False) }
	}
}

# Two closed intervals intersect if the wall covers the lower end
# of the track or the wall starts within the track. The interval
# tree answers both questions. Each slot stores the last visit
# (one-based) so the larger answer is always closer.
scan : List({ lo : U64, hi : U64, wall : Bool }), U64, Bool -> List(U64)
scan = |ranges, base, forward| {
	n = ranges.len()
	var $starts = List.repeat(0.U64, 2 * base)
	var $covers = List.repeat(0.U64, 2 * base)
	var $result = List.repeat(n, n)
	index = |step| if (forward) step else n - 1 - step
	for step in 0..<n {
		i = index(step)
		span = ranges.get(i) ?? crash "missing range"
		var $at = span.lo
		var $lo = span.lo
		var $hi = span.hi + 1
		var $nearest = 0.U64
		while $at > 0 {
			if span.wall {
				$starts = $starts.set($at, step + 1) ?? []
			} else {
				$nearest = $nearest.max($covers.get($at) ?? crash "missing cover")
			}
			if $lo < $hi {
				if $lo % 2 == 1 {
					if span.wall {
						$covers = $covers.set($lo, step + 1) ?? []
					} else {
						$nearest = $nearest.max($starts.get($lo) ?? crash "missing start")
					}
					$lo = $lo + 1
				}
				if $hi % 2 == 1 {
					$hi = $hi - 1
					if span.wall {
						$covers = $covers.set($hi, step + 1) ?? []
					} else {
						$nearest = $nearest.max($starts.get($hi) ?? crash "missing start")
					}
				}
			}
			$lo = $lo // 2
			$hi = $hi // 2
			$at = $at // 2
		}
		if $nearest > 0 {
			$result = $result.set(i, index($nearest - 1)) ?? []
		}
	}
	$result
}
