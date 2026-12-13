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
		var $constraints = constraints(turns)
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
					} else {
						(rest, required) = next($constraints, i, $state)
						$constraints = rest
						required
					}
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
					}
				}
			}
		}
		Ordered($order)
	}
}

Constraints : [SharedOnly, Explicit(Lists), Indexed({ tree : List(Extent), ranks : List(U64), ports : List(U64) })]

# The current turn is finished as soon as its last prerequisite
# has been emitted. A returned index of n means it can go next.
next : Constraints, U64, List([Unseen, Active, Done]) -> (Constraints, U64)
next = |remaining, i, state| {
	n = state.len()
	match remaining {
		SharedOnly => (SharedOnly, n)
		Indexed({ tree, ranks, ports }) => {
			start = ranks.get(i) ?? crash "missing start"
			finish = ranks.get(n + i) ?? crash "missing finish"
			rank = blocker(tree, start, finish)
			if rank == 0 {
				(Indexed({ tree: remove(tree, start), ranks, ports }), n)
			} else {
				(Indexed({ tree, ranks, ports }), (ports.get(rank - 1) ?? crash "missing destination") - n)
			}
		}
		Explicit({ first, links }) => {
			var $j = first.get(i) ?? crash "missing head"
			while $j < links.len() {
				node = links.get($j) ?? crash "missing link"
				if state.get(node.prior) != Ok(Done) {
					heads = first.set(i, node.next) ?? []
					return (Explicit({ first: heads, links }), node.prior)
				}
				$j = node.next
			}
			(Explicit({ first, links }), n)
		}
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

Link : { prior : U64, next : U64 }

Lists : { first : List(U64), links : List(Link) }

Pair : { owner : U64, prior : U64 }

Active : { end : F64, id : U64 }

# Each direction is sorted by low row. Keep the active spans in
# decreasing order of their high rows. At insertion every displaced
# span has exactly one endpoint inside this turn. Its other endpoint
# is earlier, so the direction decides which turn must go first.
# Limit the work and storage to one pair per input turn on average.
pairs : List(RouteDependencies.Turn) -> [Sparse(List(Pair)), Dense]
pairs = |turns| {
	n = turns.len()
	var $pairs = []
	for direction in [Increasing, Decreasing] {
		var $active = []
		for i in 0..<n {
			turn = turns.get(i) ?? crash "missing turn"
			if turn.direction == direction {
				while !$active.is_empty() and ($active.last() ?? crash "missing top").end <= turn.low {
					$active = $active.drop_last(1)
				}
				var $at = $active.len()
				entry = { end: turn.high, id: i }
				$active = $active.append(entry)
				while $at > 0 {
					other = $active.get($at - 1) ?? crash "missing active turn"
					if other.end >= turn.high {
						break
					}
					if $pairs.len() == n {
						return Dense
					}
					if $pairs.is_empty() {
						$pairs = List.with_capacity(n)
					}
					link = if (direction == Increasing) { owner: other.id, prior: i } else { owner: i, prior: other.id }
					$pairs = $pairs.append(link)
					$active = $active.set($at, other) ?? []
					$at = $at - 1
				}
				if $at + 1 < $active.len() {
					$active = $active.set($at, entry) ?? []
				}
			}
		}
	}
	Sparse($pairs)
}

# A change of representation must preserve the visitation order.
# blocker visits the lowest tree level first, breaking ties by
# the furthest destination in the direction of travel. Bucket by
# destination and then by level to reproduce that order in two passes.
adjacency : List(Pair), List(U64) -> Lists
adjacency = |items, ranks| {
	n = ranks.len() // 2
	base = ranks.len() + 1
	var $heads = List.repeat(items.len(), base)
	var $next = List.with_capacity(items.len())
	for item in items {
		end = ranks.get(n + item.prior) ?? crash "missing end"
		dest = ranks.get(n + item.owner) ?? crash "missing exit"
		key = if (end > dest) base - end else end
		$next = $next.append($heads.get(key) ?? crash "missing key")
		$heads = $heads.set(key, $next.len() - 1) ?? []
	}
	# The highest bit where two leaf indices differ gives the last
	# level before their paths join. A start can be grouped only until
	# it joins one of the two excluded boundary leaves. Count leading
	# zeros to put the highest levels first, then reverse on insertion.
	var $level = List.repeat(items.len(), 64)
	for head in $heads {
		var $i = head
		while $i < items.len() {
			item = items.get($i) ?? crash "missing pair"
			leaf = base + (ranks.get(item.prior) ?? crash "missing leaf")
			a = base + (ranks.get(item.owner) ?? crash "missing lower bound")
			b = base + (ranks.get(item.owner + n) ?? crash "missing upper bound")
			bucket = leaf.bitwise_xor(a).min(leaf.bitwise_xor(b)).count_leading_zero_bits().to_u64()
			rest = $next.get($i) ?? crash "missing next"
			$next = $next.set($i, $level.get(bucket) ?? crash "missing bucket") ?? []
			$level = $level.set(bucket, $i) ?? []
			$i = rest
		}
	}
	var $first = List.repeat(items.len(), n)
	var $links = List.with_capacity(items.len())
	for head in $level {
		var $i = head
		while $i < items.len() {
			item = items.get($i) ?? crash "missing pair"
			$links = $links.append({ prior: item.prior, next: $first.get(item.owner) ?? crash "missing owner" })
			$first = $first.set(item.owner, $links.len() - 1) ?? []
			$i = $next.get($i) ?? crash "missing next"
		}
	}
	{ first: $first, links: $links }
}

# Shared rows are checked separately. Only a choice between two
# prerequisites needs port ranks to break a tie.
constraints : List(RouteDependencies.Turn) -> Constraints
constraints = |turns| {
	n = turns.len()
	match pairs(turns) {
		Sparse([]) => SharedOnly
		Sparse(items) => {
			var $first = List.repeat(items.len(), n)
			for i in 0..<items.len() {
				owner = (items.get(i) ?? crash "missing pair").owner
				if $first.get(owner) != Ok(items.len()) {
					return Explicit(adjacency(items, endpoints(turns).ranks))
				}
				$first = $first.set(owner, i) ?? []
			}
			links = items.map(|item| { prior: item.prior, next: items.len() })
			Explicit({ first: $first, links })
		}
		Dense => indexed(turns)
	}
}

endpoints : List(RouteDependencies.Turn) -> { ports : List(U64), ranks : List(U64) }
endpoints = |turns| {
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
	{ ports, ranks: $ranks }
}

indexed : List(RouteDependencies.Turn) -> Constraints
indexed = |turns| {
	n = turns.len()
	{ ports, ranks } = endpoints(turns)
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
	Indexed({ tree: $tree, ranks, ports })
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
	constraints(turns) == SharedOnly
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
	constraints(turns) != SharedOnly
		and RouteDependencies.order(turns, [3, 3, 3], [0, 1, 2, 3]) == Ordered([2, 0, 1])
		and constraints(prefix.append({ ..last, direction: Decreasing })) == SharedOnly
}

## A cycle can consist entirely of shared port rows.
expect {
	turns = [
		{ edge: 0, low: 0, high: 2, direction: Increasing },
		{ edge: 1, low: 0, high: 2, direction: Decreasing },
	]
	constraints(turns) == SharedOnly
		and RouteDependencies.order(turns, [1, 0], [0, 1, 2]) == Cycle
}

## A single turn depends on all the others, which nest. Compare the
## complete predecessor sequence across tree heights in both directions.
expect {
	for n in [3.U64, 4, 7, 8, 9, 31, 32, 33, 128, 257] {
		for direction in [Increasing, Decreasing] {
			size = n.to_f64()
			turns = List.repeat({}, n).map_with_index(
				|_, i| {
					x = i.to_f64()
					if direction == Increasing {
						{ edge: i, low: x, high: if (i == 0) size else 2 * size - x, direction }
					} else {
						{ edge: i, low: if (i + 1 == n) size else x, high: if (i + 1 == n) 2 * size else 2 * size - 1 - x, direction }
					}
				},
			)
			owner = if (direction == Increasing) 0 else n - 1
			var $list = constraints(turns)
			match $list {
				Explicit(_) => {}
				_ => crash "a star fits the pair budget"
			}
			var $tree = indexed(turns)
			var $state = List.repeat(Unseen, n)
			for i in 0..<n {
				(list, a) = next($list, owner, $state)
				(tree, b) = next($tree, owner, $state)
				if a != b or (a == n) != (i + 1 == n) {
					crash "inconsistent predecessor order"
				}
				$list = list
				if b < n {
					(after, prior) = next(tree, b, $state)
					if prior != n {
						crash "nested turns are independent"
					}
					$tree = after
					$state = $state.set(b, Done) ?? []
				}
			}
		}
	}
	True
}

## Three mutually alternating spans have three dependencies.
## Four have six, exceeding the linear storage budget.
expect {
	turns = List.repeat({}, 4).map_with_index(
		|_, i| { edge: i, low: i.to_f64(), high: i.to_f64() + 4, direction: Increasing },
	)
	match (constraints(turns.drop_last(1)), constraints(turns)) {
		(Explicit(graph), Indexed(_)) => graph.links.len() == 3
		_ => False
	}
}
