import RouteSort

## Internal port spreading for the router: where several route ends share a
## node side, a group side or an exact attachment, each needs its place
## among them. Items are grouped by a caller-supplied relation and ranked
## within their group by a caller-supplied order, with one sort of all
## items instead of a scan of every item per item.
RoutePorts :: {}.{

	## For `count` items, each item's rank within its group and the group's
	## size. `group_before` orders groups and `same_group` decides membership;
	## both must agree. `before` orders items within one group and must tell
	## any two distinct members apart.
	ranks : U64, (U64, U64 -> Bool), (U64, U64 -> Bool), (U64, U64 -> Bool) -> List({ rank : U64, count : U64 })
	ranks = |count, group_before, same_group, before| RoutePorts.rank_with(count, group_before, same_group, before, RouteSort.by)

	## Consecutive pairs are the source and destination of one edge.
	endpoint_ranks = |count, group_before, same_group, before| RoutePorts.rank_with(count, group_before, same_group, before, RoutePorts.endpoint_order)

	# Two ordered streams can be merged directly, even when their
	# interleaving is unsorted. Both comparisons use original indices.
	endpoint_order : U64, (U64, U64 -> Bool) -> List(U64)
	endpoint_order = |count, less| {
		for i in 2..<count {
			if less(i, i - 2) {
				return RouteSort.by(count, less)
			}
		}
		var $from = 0.U64
		var $to = 1.U64
		var $order = List.with_capacity(count)
		while $order.len() < count {
			if $to < count and ($from >= count or less($to, $from)) {
				$order = $order.append($to)
				$to = $to + 2
			} else {
				$order = $order.append($from)
				$from = $from + 2
			}
		}
		$order
	}

	rank_with = |count, group_before, same_group, before, sort| {
		order = sort(count, |a, b| group_before(a, b) or (!group_before(b, a) and before(a, b)))
		var $result = List.repeat({ rank: 0, count: 1 }, count)
		var $start = 0
		while $start < count {
			first = order.get($start) ?? 0
			var $end = $start + 1
			while $end < count and same_group(first, order.get($end) ?? 0) {
				$end = $end + 1
			}
			size = $end - $start
			for k in $start..<$end {
				$result = $result.set(order.get(k) ?? 0, { rank: k - $start, count: size }) ?? []
			}
			$start = $end
		}
		$result
	}

	## Lexicographic order on floating keys, treating `a == b` as a tie.
	float_before : F64, F64 -> [Before, Tie, After]
	float_before = |a, b| if a < b {
		Before
	} else if a > b {
		After
	} else {
		Tie
	}
}

expect {
	# Two groups by parity, ranked by descending value within each.
	values = [5, 2, 9, 4, 7]
	group = |i| (values.get(i) ?? 0) % 2
	value = |i| values.get(i) ?? 0
	RoutePorts.ranks(5, |a, b| group(a) < group(b), |a, b| group(a) == group(b), |a, b| value(a) > value(b)) == [{ rank: 2, count: 3 }, { rank: 1, count: 2 }, { rank: 0, count: 3 }, { rank: 0, count: 2 }, { rank: 1, count: 3 }]
}

## Compare the merged ranks with a full sort. Cover both orientations,
## interleaved groups, ties and a late inversion in either stream.
expect {
	[
		[],
		[1.U64, 0],
		[0, 1, 0, 1, 0, 1, 0, 1],
		[1, 0, 1, 0, 1, 0, 1, 0],
		[0, 1, 1, 1, 2, 2, 2, 2],
		[0, 0, 1, 1, 2, 2, 0, 3],
		[0, 0, 1, 1, 2, 2, 3, 0],
	].all(
		|keys| {
			key = |i| keys.get(i) ?? crash "missing test key"
			group_before = |a, b| key(a) < key(b)
			same = |a, b| key(a) == key(b)
			before = |a, b| a < b
			RoutePorts.endpoint_ranks(keys.len(), group_before, same, before) == RoutePorts.ranks(keys.len(), group_before, same, before)
		},
	)
}
