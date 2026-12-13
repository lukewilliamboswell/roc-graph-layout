import RouteSort
import SlotSet

## Find the minimum width in whole gaps for ordered closed spans. Overlapping
## spans keep their input order. Disjoint spans may reuse a track.
RouteTracks :: {}.{
	# Both lists have one entry per span in the same order. The upper
	# endpoint of each span must be at least its lower endpoint.
	# Count from both sides, then center each turn in its feasible range.
	Placement : { count : U64, half_steps : List(U64) }

	compact : List(F64), List(F64) -> Placement
	compact = |lows, highs| {
		size = lows.len()
		# Stable ties put starts before ends, so closed spans that touch
		# still overlap in the half-open intervals of event positions.
		events = RouteSort.by_value(lows.concat(highs))
		var $position = List.repeat(0.U64, events.len())
		for i in 0..<events.len() {
			$position = $position.set(events.get(i) ?? crash "missing channel event", i) ?? []
		}
		left = sweep($position, Forward)
		# A chain through every turn leaves no slack.
		if left.count == size {
			return { count: size, half_steps: left.ranks.map(|rank| 2 * rank) }
		}
		right = sweep($position, Backward)
		half_steps = left.ranks.map_with_index(
			|early, i| {
				from_end = right.ranks.get(size - 1 - i) ?? crash "missing reverse rank"
				early + (left.count - 1 - from_end)
			},
		)
		{ count: left.count, half_steps }
	}
}

# With a fixed order, the depth of a turn is one plus the greatest
# depth it overlaps. Store the maximum at each row as runs of equal
# depth, indexed by their exclusive ends. Each turn replaces all runs
# it covers. At most two new boundaries are added per turn.
sweep : List(U64), [Forward, Backward] -> { count : U64, ranks : List(U64) }
sweep = |position, direction| {
	n = position.len()
	size = n // 2
	# The last run always extends beyond the final event.
	{ base, words } = SlotSet.empty(n + 1)
	var $ends = SlotSet.toggle(words, { base, slot: n })
	var $depths = List.repeat(0.U64, n + 1)
	var $count = 0.U64
	var $ranks = List.with_capacity(size)
	for j in 0..<size {
		i = if (direction == Forward) j else size - 1 - j
		low = position.get(i) ?? crash "missing start"
		high = position.get(i + size) ?? crash "missing end"
		# Neither event has been used yet. Preserve the fragment
		# before low and leave the end beyond high intact.
		var $end = SlotSet.at_least($ends, base, low)
		var $rank = $depths.get($end) ?? crash "missing depth"
		if low > 0 {
			$ends = SlotSet.toggle($ends, { base, slot: low })
			$depths = $depths.set(low, $rank) ?? []
		}
		while $end < high {
			$ends = SlotSet.toggle($ends, { base, slot: $end })
			$end = SlotSet.at_least($ends, base, $end + 1)
			$rank = $rank.max($depths.get($end) ?? crash "missing depth")
		}
		$ends = SlotSet.toggle($ends, { base, slot: high })
		$depths = $depths.set(high, $rank + 1) ?? []
		$count = $count.max($rank + 1)
		$ranks = $ranks.append($rank)
	}
	{ count: $count, ranks: $ranks }
}

## The third span can share either outside track. Place it halfway
## between them. Contacts at endpoints still require a full step.
expect RouteTracks.compact([0, 1, 3], [1, 2, 4]) == { count: 2, half_steps: [0, 2, 1] }

expect RouteTracks.compact([], []) == { count: 0, half_steps: [] }

## Three coincident points form a chain. A separate pair can shift
## half a gap in either direction without touching that chain.
expect RouteTracks.compact([0, 1, 0, 2, 0], [0, 2, 0, 2, 0]) == { count: 3, half_steps: [0, 1, 2, 3, 4] }

## An enclosing span absorbs smaller runs across a summary boundary.
expect {
	rows = List.repeat({}, 2050).map_with_index(|_, i| i.to_f64())
	result = RouteTracks.compact(rows.append(-1), rows.append(2050))
	result.count == 2 and result.half_steps == List.repeat(0.U64, 2050).append(2)
}
