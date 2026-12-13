import RouteSort

## Order turns between two parallel faces. Return indices in the
## supplied list, or prove that avoiding shared segments and extra
## crossings requires more than two bends on at least one path.
RouteDependencies :: {}.{
	Direction : [Increasing, Decreasing]
	Turn : { edge : U64, low : F64, high : F64, direction : Direction }

	# Turns are sorted by low row. On each face the ports are distinct.
	# before maps an edge to the edge starting at its destination row.
	# index maps each remaining edge to its turn. A missing predecessor
	# or one in the emitted prefix has an index outside the list.
	order : List(Turn), List(U64), List(U64) -> [Ordered(List(U64)), Cycle]
	order = |turns, before, index| {
		n = turns.len()
		{ tree, ports, ranks } = ranges(turns)
		var $tree = tree
		# Leave ancestors live until they finish. Discovering one again
		# proves a cycle. Each step pushes or emits a turn.
		var $state = List.repeat(Unseen, n)
		var $stack = List.with_capacity(n)
		var $order = List.with_capacity(n)
		for root in 0..<n {
			if $state.get(root) == Ok(Unseen) {
				$state = $state.set(root, Active) ?? []
				$stack = $stack.append(root)
				while !$stack.is_empty() {
					i = $stack.last() ?? crash "missing active turn"
					edge = (turns.get(i) ?? crash "missing active turn").edge
					predecessor = before.get(edge) ?? crash "missing port dependency"
					shared = index.get(predecessor) ?? crash "missing shared index"
					prior = if shared < n and $state.get(shared) != Ok(Done) {
						shared
					} else if !$tree.is_empty() {
						start = ranks.get(i) ?? crash "missing start"
						finish = ranks.get(n + i) ?? crash "missing finish"
						rank = blocker($tree, start, finish)
						if (rank == 0) n else (ports.get(rank - 1) ?? crash "missing destination") - n
					} else n
					if prior < n {
						if $state.get(prior) == Ok(Active) {
							return Cycle
						}
						$state = $state.set(prior, Active) ?? []
						$stack = $stack.append(prior)
					} else {
						$stack = $stack.drop_last(1)
						$state = $state.set(i, Done) ?? []
						$order = $order.append(i)
						if !$tree.is_empty() {
							$tree = remove($tree, ranks.get(i) ?? crash "missing start")
						}
					}
				}
			}
		}
		Ordered($order)
	}
}

# A finished turn can no longer block another turn. Stop as
# soon as the extrema seen from the parent are unchanged.
remove : List(Extent), U64 -> List(Extent)
remove = |tree, start| {
	var $tree = tree
	var $slot = tree.len() // 2 + start
	$tree = $tree.set($slot, empty) ?? []
	while $slot > 1 {
		$slot = $slot // 2
		joined = union($tree.get(2 * $slot) ?? empty, $tree.get(2 * $slot + 1) ?? empty)
		if $tree.get($slot) == Ok(joined) {
			break
		}
		$tree = $tree.set($slot, joined) ?? []
	}
	$tree
}

# Indices in the sorted list of ports. A nonempty leaf identifies the
# destination of the turn starting there. Only unfinished turns are live.
Extent : { low : U64, high : U64 }

empty : Extent
empty = { low: U64.highest, high: 0 }

union : Extent, Extent -> Extent
union = |a, b| { low: a.low.min(b.low), high: a.high.max(b.high) }

# Query just the starts strictly between a turn's two ports. A turn
# reaching beyond the destination in the same direction must go first,
# or the paths will cross twice.
blocker : List(Extent), U64, U64 -> U64
blocker = |tree, start, finish| {
	base = tree.len() // 2
	increasing = start < finish
	var $lo = base + start.min(finish) + 1
	var $hi = base + start.max(finish)
	while $lo < $hi {
		var $reach = empty
		if $lo % 2 == 1 {
			$reach = tree.get($lo) ?? crash "missing lower range"
			$lo = $lo + 1
		}
		if $hi % 2 == 1 {
			$hi = $hi - 1
			$reach = union($reach, tree.get($hi) ?? crash "missing upper range")
		}
		if increasing and $reach.high > finish {
			return $reach.high
		}
		if !increasing and $reach.low < finish {
			return $reach.low
		}
		$lo = $lo // 2
		$hi = $hi // 2
	}
	0
}

# Turns arrive in increasing order of their low row. In a family
# of nested or disjoint spans the innermost active turn ends first.
# A shared endpoint is handled separately by the port dependency.
laminar : List(RouteDependencies.Turn), RouteDependencies.Direction -> Bool
laminar = |turns, direction| {
	var $ends = []
	for turn in turns {
		if turn.direction == direction {
			while !$ends.is_empty() {
				end = $ends.last() ?? crash "missing active turn"
				if end > turn.low {
					if end < turn.high {
						return False
					}
					break
				}
				$ends = $ends.drop_last(1)
			}
			$ends = $ends.append(turn.high)
		}
	}
	True
}

# Without alternating endpoints, shared rows are the only
# dependencies. Otherwise index starts by row, looking for a
# destination beyond the current turn in its direction.
ranges : List(RouteDependencies.Turn) -> { tree : List(Extent), ranks : List(U64), ports : List(U64) }
ranges = |turns| {
	if laminar(turns, Increasing) and laminar(turns, Decreasing) {
		return { tree: [], ranks: [], ports: [] }
	}
	n = turns.len()
	starts = turns.map(|t| if (t.direction == Increasing) t.low else t.high)
	finishes = turns.map(|t| if (t.direction == Increasing) t.high else t.low)
	rows = starts.concat(finishes)
	ports = RouteSort.by_value(rows)
	# One-based ranks leave zero for an empty leaf. Stable ties put
	# the start immediately before a finish on the same row.
	var $ranks = List.repeat(0.U64, ports.len())
	for i in 0..<ports.len() {
		port = ports.get(i) ?? crash "missing port"
		$ranks = $ranks.set(port, i + 1) ?? []
	}
	ranks = $ranks
	base = ports.len() + 1
	# Leaves occupy base through 2 * base - 1. Every parent
	# below base has both children inside the preallocated tree.
	var $tree = List.repeat(empty, 2 * base)
	for i in 0..<n {
		start = ranks.get(i) ?? crash "missing start"
		finish = ranks.get(i + n) ?? crash "missing finish"
		$tree = $tree.set(base + start, { low: finish, high: finish }) ?? []
	}
	for i in 1..<base {
		parent = base - i
		$tree = $tree.set(parent, union($tree.get(2 * parent) ?? empty, $tree.get(2 * parent + 1) ?? empty)) ?? []
	}
	{ tree: $tree, ranks, ports }
}

## Nested and touching spans need only the shared rows. Edge IDs,
## turn positions and the final order are all different here.
expect {
	turns = [
		{ edge: 0, low: 0, high: 5, direction: Increasing },
		{ edge: 3, low: 0, high: 4, direction: Decreasing },
		{ edge: 1, low: 1, high: 3, direction: Increasing },
		{ edge: 2, low: 3, high: 4, direction: Increasing },
	]
	ranges(turns).tree.is_empty()
		and RouteDependencies.order(turns, [4, 2, 3, 0], [0, 2, 3, 1, 4]) == Ordered([0, 1, 3, 2])
}

## An expired inner span can hide a crossing with an outer span.
## The last two turns have opposite directions in the control.
expect {
	prefix = [
		{ edge: 0, low: 0, high: 4, direction: Increasing },
		{ edge: 1, low: 1, high: 2, direction: Increasing },
	]
	last = { edge: 2, low: 3, high: 5, direction: Increasing }
	turns = prefix.append(last)
	!ranges(turns).tree.is_empty()
		and RouteDependencies.order(turns, [3, 3, 3], [0, 1, 2, 3]) == Ordered([2, 0, 1])
		and ranges(prefix.append({ ..last, direction: Decreasing })).tree.is_empty()
}

## A cycle can consist entirely of shared port rows.
expect {
	turns = [
		{ edge: 0, low: 0, high: 2, direction: Increasing },
		{ edge: 1, low: 0, high: 2, direction: Decreasing },
	]
	ranges(turns).tree.is_empty()
		and RouteDependencies.order(turns, [1, 0], [0, 1, 2]) == Cycle
}
