## Stable sorting for geometry. Arbitrary comparisons use merge sort.
## Numeric coordinates can use their range or the bits of each value.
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
		if count > run {
			# Skip complete ordered runs. An inversion between two runs
			# is handled by the merge, even if both runs are ordered.
			var $next = 1.U64
			while $next < count and !less($next, $next - 1) {
				$next = $next + 1
			}
			if $next == count {
				return $a
			}
			$start = $next / run * run
		}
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
					var $copy = $lo
					while $copy < hi {
						$b = $b.set($copy, $a.get($copy) ?? 0) ?? []
						$copy = $copy + 1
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

	# Map a non-NaN value to a key ordered as an unsigned integer.
	# Both signs of zero map to the same key, so ties stay stable.
	key : F64 -> U64
	key = |x| {
		sign = 9223372036854775808.U64
		bits = x.to_bits()
		if bits < sign {
			sign + bits
		} else {
			sign - (bits - sign)
		}
	}

	## Sort numeric coordinates in source order on ties. For large inputs
	## put each coordinate into a bucket in increasing coordinate order.
	## Clusters can produce many inversions within a bucket, so limit
	## insertion work and switch to at most eight stable byte passes.
	by_value : List(F64) -> List(U64)
	by_value = |keys| {
		n = keys.len()
		if n < 256 {
			return RouteSort.by(n, |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0))
		}
		var $previous = keys.first() ?? 0
		var $ascending = True
		var $descending = True
		for i in 1..<n {
			x = keys.get(i) ?? 0
			$ascending = $ascending and $previous <= x
			$descending = $descending and $previous > x
			if !$ascending and !$descending {
				break
			}
			$previous = x
		}
		if $ascending {
			return List.repeat(0, n).map_with_index(|_, i| i)
		}
		if $descending {
			return List.repeat(0, n).map_with_index(|_, i| n - 1 - i)
		}
		var $low = F64.highest
		var $high = 0 - F64.highest
		for x in keys {
			$low = $low.min(x)
			$high = $high.max(x)
		}
		span = $high - $low
		if span > 0 and F64.is_finite(span) {
			match RouteSort.buckets(keys, $low, span) {
				Sorted(order) => return order
				Clustered => {}
			}
		}
		RouteSort.radix(keys)
	}

	buckets : List(F64), F64, F64 -> [Sorted(List(U64)), Clustered]
	buckets = |keys, low, span| {
		n = keys.len()
		bucket = |x| ((x - low) / span * n.to_f64()).to_u64_wrap().min(n)
		var $ends = List.repeat(0.U64, n + 1)
		for x in keys {
			b = bucket(x)
			$ends = $ends.set(b, ($ends.get(b) ?? 0) + 1) ?? []
		}
		var $at = 0.U64
		for b in 0..<(n + 1) {
			count = $ends.get(b) ?? 0
			$ends = $ends.set(b, $at) ?? []
			$at = $at + count
		}
		# Counts reserve exactly enough slots for each bucket. A
		# preceding bucket can only contain smaller values. An
		# unfilled slot holds the sentinel n.
		var $order = List.repeat(n, n)
		var $moves = 0.U64
		for i in 0..<n {
			x = keys.get(i) ?? crash "missing coordinate"
			b = bucket(x)
			end = $ends.get(b) ?? crash "missing bucket"
			$ends = $ends.set(b, end + 1) ?? []
			var $j = end
			while $j > 0 {
				prior = $order.get($j - 1) ?? n
				if prior == n or (keys.get(prior) ?? crash "missing earlier coordinate") <= x {
					break
				}
				$moves = $moves + 1
				if $moves > 4 * n {
					return Clustered
				}
				$order = $order.set($j, prior) ?? []
				$j = $j - 1
			}
			$order = $order.set($j, i) ?? []
		}
		Sorted($order)
	}

	radix : List(F64) -> List(U64)
	radix = |keys| {
		n = keys.len()
		base = RouteSort.key(keys.first() ?? 0)
		var $changed = 0.U64
		var $codes = List.with_capacity(n)
		for x in keys {
			code = RouteSort.key(x)
			$changed = $changed.bitwise_or(code.bitwise_xor(base))
			$codes = $codes.append(code)
		}
		codes = $codes
		var $order = List.repeat(0, n).map_with_index(|_, i| i)
		var $next = List.repeat(0.U64, n)
		while $changed != 0 {
			shift = $changed.count_trailing_zero_bits().to_u8_wrap()
			$changed = $changed.bitwise_and((255.U64).shl_wrap(shift).bitwise_xor(U64.highest))
			var $slots = List.repeat(0.U64, 256)
			for code in codes {
				byte = code.shr_zf_wrap(shift).bitwise_and(255)
				$slots = $slots.set(byte, ($slots.get(byte) ?? 0) + 1) ?? []
			}
			var $total = 0.U64
			for b in 0..<256 {
				count = $slots.get(b) ?? 0
				$slots = $slots.set(b, $total) ?? []
				$total = $total + count
			}
			# Each bucket gets exactly the number of slots counted
			# above. Both index lists are permutations of 0..<n.
			for i in $order {
				byte = (codes.get(i) ?? 0).shr_zf_wrap(shift).bitwise_and(255)
				slot = $slots.get(byte) ?? 0
				$next = $next.set(slot, i) ?? []
				$slots = $slots.set(byte, slot + 1) ?? []
			}
			sorted = $next
			$next = $order
			$order = sorted
		}
		$order
	}
}

expect RouteSort.by_value([3, 1, 2, 1]) == [1, 3, 2, 0]

expect RouteSort.by_value([]) == []

expect RouteSort.by(5, |a, b| a > b) == [4, 3, 2, 1, 0]

expect RouteSort.by_value([0, 1, 2, 3, 4, 5, 6, 7, 3, 8]) == [0, 1, 2, 3, 8, 4, 5, 6, 7, 9]

## Equal keys stay in input order across several runs and a short tail.
expect {
	indices = List.repeat(0, 35).map_with_index(|_, i| i)
	RouteSort.by(35, |a, b| a % 3 < b % 3) == [0.U64, 1, 2].join_map(|k| indices.keep_if(|i| i % 3 == k))
		and RouteSort.by(35, |a, b| a > b) == indices.rev()
		and RouteSort.by(35, |_, _| False) == indices
}

# Interleave equal keys, signed zeros and extreme ranges. A single
# distant coordinate puts the whole reversed run into one bucket.
expect {
	ids = List.repeat(0, 513).map_with_index(|_, i| i)
	reversed = ids.map(|i| 0 - i.to_f64())
	cluster = reversed.append(1.0e100)
	mixed = ids.map(|i| ([0.0.F64, -0.0, 3.5, -3.5, F64.highest, 0 - F64.highest, F64.from_bits(1)].get(i % 7) ?? 0))
	shuffled = ids.map(|i| ((157 * i) % 513).to_f64())
	[cluster, mixed, shuffled, reversed, shuffled.map(|_| 1.F64)].all(
		|keys| {
			reference = RouteSort.by(keys.len(), |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0))
			RouteSort.by_value(keys) == reference and RouteSort.radix(keys) == reference
		},
	)
}
