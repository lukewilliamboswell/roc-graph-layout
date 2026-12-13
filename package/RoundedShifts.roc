# Sum each suffix of the shifts at a hub, including every rounding
# step. Work in units of a power of two so intermediate sums use the
# same grid as F64. If any shift needs a finer grid, decline the job.
RoundedShifts :: {}.{
	# On one interval of integer inputs x, represent a whole sequence
	# of additions by a staircase. Its value at zero (extrapolating
	# the interval) is h. Within one period of 2q it rises by q at
	# thresholds a and b. These can coincide when ties round to even.
	# The next interval begins at end.
	apply = |s, x| {
		m = s.q * 2
		r = x.bitwise_and(m - 1)
		s.h + (x - r) + (
			if r >= s.a {
				s.q
			} else 0
		) + (
			if r >= s.b {
				s.q
			} else 0
		)
	}
	# First input whose image is at least y. Invert a composition by
	# passing this threshold through its two parts in reverse order.
	lower = |s, y| {
		d = y - 1 - s.h
		d.bitwise_and(0 - 2 * s.q) + (
			if d.bitwise_and(s.q) == 0 {
				s.a
			} else s.b
		)
	}
	# Round x + d to spacing q. A half step belongs to the even
	# neighbor, so alternating thresholds include or exclude the tie.
	single = |d, q, end| {
		if q == 1 {
			return { h: d, q, a: 1, b: 2, end }
		}
		h = (
			d + q / 2 - 1 + (
				if d.bitwise_and(q) != 0 {
					1
				} else 0
			)
		).bitwise_and(0 - q)
		half = h - d + q / 2
		if h.bitwise_and(q) == 0 {
			{ h, q, a: half + 1, b: half + q, end }
		} else {
			{ h, q, a: half, b: half + q + 1, end }
		}
	}
	# The coarser grid determines the period. Both translations commute
	# with adding 2q. Within that period, passing through the coarser
	# rounding leaves at most two jumps, each a multiple of q.
	join = |left, right, end| {
		q = left.q.max(right.q)
		h = RoundedShifts.apply(right, left.h)
		a = RoundedShifts.lower(left, RoundedShifts.lower(right, h + 1))
		b = RoundedShifts.lower(left, RoundedShifts.lower(right, h + q + 1))
		{ h, q, a, b, end }
	}

	sums : List(F64), F64 -> [Some(List(F64)), None]
	sums = |gaps, bound| {
		n = gaps.len()
		power = bound.to_bits().shr_zf_wrap(52)
		if n == 0 or n >= 1099511627776 or power < 60 or power > 2044 {
			return None
		}
		# The exponent bias is 1023. Multiplying by 2^(59 + 1023 - power)
		# puts the largest gap in [2^59, 2^60). If a shift needs
		# finer units, try again with 51 extra bits. Both the scale
		# and its reciprocal must be normal floating-point numbers.
		narrow = RoundedShifts.evaluate(gaps, F64.from_bits((2105 - power).shl_wrap(52)), 256.I64, |v| v.to_i64_wrap())
		match narrow {
			Some(_) => narrow
			None if power >= 111 => RoundedShifts.evaluate(gaps, F64.from_bits((2156 - power).shl_wrap(52)), (1.I128).shl_wrap(59), |v| v.to_i128_wrap())
			None => None
		}
	}

	evaluate = |gaps, scale, coarse, integer| {
		n = gaps.len()
		width = 9007199254740992
		limit = coarse * width * 2
		# Up to twice this bound, the coarsest spacing is
		# 2^8 units for I64 or 2^59 for I128.
		bound = limit / 4
		var $prefix = 0
		var $low = 0
		var $high = 0
		var $bits = integer(0.F64)
		var $items = List.with_capacity(n)
		for gap in gaps {
			v = gap * scale
			if !(v.abs() <= bound.to_f64() and integer(v).to_f64() == v and v / scale == gap) {
				return None
			}
			d = integer(v)
			# The prefix range bounds every contiguous sum. Reserve
			# half the bound for rounding errors. At most 2^40 steps
			# each contribute at most half the coarsest spacing.
			$prefix = $prefix + d
			$low = $low.min($prefix)
			$high = $high.max($prefix)
			if $high - $low > bound + bound / 2 {
				return None
			}
			$items = $items.append({ value: d, index: $items.len() })
			$bits = $bits.bitwise_or(d)
		}
		# Multiples of the coarsest step always add exactly.
		if $bits.bitwise_and(coarse - 1) == 0 {
			var $totals = List.repeat(0.F64, n)
			var $total = 0.F64
			for j in 0..<n {
				i = n - j - 1
				$total = $total + (gaps.get(i) ?? 0)
				$totals = $totals.set(i, $total) ?? []
			}
			return Some($totals)
		}
		# Each stack entry covers a run of shifts. Keep its suffixes
		# ordered by value and its translation intervals ordered by end.
		# The first run never receives earlier sums and needs no map.
		unit = $bits.bitwise_and(0 - $bits)

		var $maps = List.with_capacity(512)
		var $next = List.with_capacity(512)
		var $scratch = List.with_capacity(n)
		var $starts = List.with_capacity(48)
		for ix in 0..<n {
			source = $items.get(ix) ?? crash "input"
			$starts = $starts.append($maps.len())
			d = source.value
			# Outside ±2^53 the spacing doubles at each power of
			# two. Collapse the exact middle into one interval.
			var $q = coarse
			while $q > unit {
				$maps = $maps.append(RoundedShifts.single(d, $q, 0 - ($q / 2) * width - d))
				$q = $q / 2
			}
			while $q <= coarse {
				end = if $q == coarse {
					limit
				} else $q * width - d
				$maps = $maps.append(
					RoundedShifts.single(
						d,
						if $q == unit {
							1
						} else $q,
						end,
					),
				)
				$q = $q * 2
			}
			# Merge adjacent runs like carries in binary addition.
			# At the end, consume the remaining powers of two in
			# increasing order. Each merge visits both runs once.
			hi = ix + 1
			var $size = 1.U64
			while $starts.len() >= 2 and (hi == n or hi % (2 * $size) == 0) {
				second = $starts.last() ?? crash "second"
				$starts = $starts.drop_last(1)
				first = $starts.last() ?? crash "first"
				mid = hi - $size
				prior = if hi == n {
					mid.bitwise_and((0.U64).minus_wrap(mid))
				} else $size
				lo = mid - prior
				# Each left suffix must also traverse the right run.
				# Rounded addition is monotone, so a single forward
				# scan suffices to transform and merge both lists.
				var $it = second
				var $j = mid
				for i in lo..<mid {
					item = $items.get(i) ?? crash "item"
					while ($maps.get($it) ?? crash "missing step").end <= item.value {
						$it = $it + 1
					}
					v = RoundedShifts.apply($maps.get($it) ?? crash "missing step", item.value)
					while $j < hi and ($items.get($j) ?? crash "item").value < v {
						$scratch = $scratch.append($items.get($j) ?? crash "item")
						$j = $j + 1
					}
					$scratch = $scratch.append({ ..item, value: v })
				}
				for j in $j..<hi {
					$scratch = $scratch.append($items.get(j) ?? crash "item")
				}

				# Both runs contain exactly hi - lo items together.
				for j in lo..<hi {
					$items = $items.set(j, $scratch.get(j - lo) ?? crash "output") ?? []
				}
				$scratch = $scratch.drop_last($scratch.len())
				# Split at each left boundary and each right boundary
				# pulled back through the left map. Adjacent intervals
				# with identical translations share one entry.
				if lo != 0 {
					var $x = first
					var $y = second
					var $start = 0 - limit
					var $last = { q: 0, a: 0, b: 0, h: 0, end: 0 }
					while $x < second {
						left = $maps.get($x) ?? crash "left"
						right = $maps.get($y) ?? crash "right"
						cut = if right.end == limit {
							limit
						} else RoundedShifts.lower(left, right.end)
						end = left.end.min(cut)
						if end > $start {
							s = RoundedShifts.join(left, right, end)
							if $last.q != s.q or $last.h != s.h or $last.a != s.a or $last.b != s.b {
								if $last.q != 0 {
									$next = $next.append($last)
								}
							}
							$last = s
							$start = end
						}
						if left.end <= cut {
							$x = $x + 1
						}
						if cut < left.end {
							$y = $y + 1
						}
					}

					$maps = $maps.drop_last($maps.len() - first)
					for step in $next {
						$maps = $maps.append(step)
					}
					$maps = $maps.append($last)
					$next = $next.drop_last($next.len())
				} else {
					$maps = $maps.drop_last($maps.len())
				}
				$size = hi - lo
			}
		}
		# Merging permutes the original indices exactly once.
		var $out = List.repeat(0.F64, n)
		for item in $items {
			$out = $out.set(item.index, item.value.to_f64() / scale) ?? []
		}
		Some($out)
	}
}

## Check every tie and each side of zero. The inverse gives the
## first integer input whose output reaches the requested height.
expect {
	[1.I64, 2, 4, 8, 16].all(
		|p| [1.I64, 2, 4, 8, 16].all(
			|q| {
				left = RoundedShifts.single(-7, p, 1024)
				right = RoundedShifts.single(5, q, 1024)
				both = RoundedShifts.join(left, right, 1024)
				ids = List.repeat({}, 129).map_with_index(|_, i| i.to_i64_wrap() - 64)
				ids.all(
					|x| {
						y = RoundedShifts.apply(both, x)
						first = RoundedShifts.lower(both, x)
						y == RoundedShifts.apply(right, RoundedShifts.apply(left, x)) and RoundedShifts.apply(both, first) >= x and RoundedShifts.apply(both, first - 1) < x
					},
				)
			},
		),
	)
}

## A tiny step can disappear during scaling. Reject it even if
## the scaled zero looks like an integer. Reject unsafe ranges too.
expect RoundedShifts.sums([F64.from_bits(1), 1.F64], 1.0e100) == None and RoundedShifts.sums([1.F64, 1, 1, 1], 1) == None

## Irregular shifts cross powers of two in both directions. Keep
## exactly the bits from adding each suffix in its original order.
expect {
	ids = List.repeat({}, 257).map_with_index(|_, i| i)
	[100.F64, 8192].all(
		|divisor| {
			gap = |i| (i.times_wrap(11400714819323198485) % 523 + 1).to_f64() / divisor
			deltas = ids.map(|i| gap(i + 1) - gap(i))
			match RoundedShifts.sums(deltas, 523 / divisor) {
				None => False
				Some(values) => values.map(|v| v.to_bits()) == ids.map(|i| deltas.drop_first(i).fold(0.F64, |s, d| s + d).to_bits())
			}
		},
	)
}

## An increment of 2^-80 disappears when added to one, but
## survives when added after one and minus one cancel.
expect {
	tiny = F64.from_bits((943.U64).shl_wrap(52))
	steps = [1.F64, tiny, -1, tiny]
	match RoundedShifts.sums(steps, 1) {
		None => False
		Some(sums) => sums == [tiny, -1, -1, tiny]
	}
}
