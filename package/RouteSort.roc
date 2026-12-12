## Internal deterministic sorting for the router. A bottom-up merge sort
## whose cost is `n log n` for every input order, including sorted,
## reverse-sorted and equal-key inputs.
RouteSort :: {}.{

	## The positions `0..<count` ordered by `less`; positions that neither
	## precedes keep their own order.
	by : U64, (U64, U64 -> Bool) -> List(U64)
	by = |count, less| {
		# Two buffers, written in place and swapped after every pass.
		var $a = List.repeat(0, count).map_with_index(|_, i| i)
		# The path finder sorts many short lists of obstacle edges.
		# Prepare short stable runs in place, moving only inversions.
		run = 8.U64
		var $start = 0
		while $start < count {
			stop = ($start + run).min(count)
			for i in ($start + 1)..<stop {
				var $at = i
				while $at > $start and less(i, $a.get($at - 1) ?? 0) {
					$a = $a.set($at, $a.get($at - 1) ?? 0) ?? []
					$at = $at - 1
				}
				if $at < i {
					$a = $a.set($at, i) ?? []
				}
			}
			$start = stop
		}
		if count <= run {
			return $a
		}
		var $b = List.repeat(0, count)
		var $width = run
		while $width < count {
			var $lo = 0
			while $lo < count {
				mid = ($lo + $width).min(count)
				hi = ($lo + 2 * $width).min(count)
				if mid == hi or !less($a.get(mid) ?? 0, $a.get(mid - 1) ?? 0) {
					for k in $lo..<hi {
						$b = $b.set(k, $a.get(k) ?? 0) ?? []
					}
				} else {
					var $i = $lo
					var $j = mid
					var $k = $lo
					while $i < mid or $j < hi {
						take_left = if $j >= hi {
							True
						} else if $i >= mid {
							False
						} else {
							!less($a.get($j) ?? 0, $a.get($i) ?? 0)
						}
						if take_left {
							$b = $b.set($k, $a.get($i) ?? 0) ?? []
							$i = $i + 1
						} else {
							$b = $b.set($k, $a.get($j) ?? 0) ?? []
							$j = $j + 1
						}
						$k = $k + 1
					}
				}
				$lo = hi
			}
			merged = $b
			$b = $a
			$a = merged
			$width = $width * 2
		}
		$a
	}

	## The positions of `keys` in ascending order of key.
	by_value : List(F64) -> List(U64)
	by_value = |keys| RouteSort.by(keys.len(), |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0))
}

expect RouteSort.by_value([3, 1, 2, 1]) == [1, 3, 2, 0]

expect RouteSort.by_value([]) == []

expect RouteSort.by(5, |a, b| a > b) == [4, 3, 2, 1, 0]

## Equal keys stay in input order across several runs and a short tail.
expect {
	indices = List.repeat(0, 35).map_with_index(|_, i| i)
	RouteSort.by(35, |a, b| a % 3 < b % 3) == [0.U64, 1, 2].join_map(|k| indices.keep_if(|i| i % 3 == k))
		and RouteSort.by(35, |a, b| a > b) == indices.rev()
		and RouteSort.by(35, |_, _| False) == indices
}
