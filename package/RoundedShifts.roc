# Sum each suffix of the shifts at a hub, including every rounding
# step. Work in units of a power of two so intermediate sums use the
# same grid as F64. If two scales are far apart, check whether the
# smaller steps can affect the larger sums before separating them.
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
		if gaps.is_empty() or gaps.len() >= 1099511627776 or !(bound > 0) {
			return None
		}
		match RoundedShifts.grid(gaps, bound) {
			Some(values) => Some(values)
			None => RoundedShifts.separated(gaps, bound)
		}
	}

	# Return one shift per leaf that gives exactly the original position
	# when added to base. These shifts need not agree at any other base.
	offsets_at : List(F64), F64, F64 -> [Some(List(F64)), None]
	offsets_at = |gaps, bound, base| {
		match RoundedShifts.sums(gaps, bound) {
			Some(values) => return Some(values)
			None => {}
		}
		power = bound.to_bits().shr_zf_wrap(52)
		if gaps.is_empty() or gaps.len() >= 1099511627776 or !(bound > 0) or power > 2044 or !F64.is_finite(base) {
			return None
		}
		normalized = power.max(123)
		# With power at least 123 both scales and their reciprocals
		# are finite powers of two, even for subnormal input.
		narrow = RoundedShifts.narrow_scale(bound, normalized)
		match RoundedShifts.enclose(gaps, base, narrow, RoundedShifts.grid64) {
			Some(values) => Some(values)
			None => RoundedShifts.enclose(gaps, base, F64.from_bits((2168 - normalized).shl_wrap(52)), RoundedShifts.grid128)
		}
	}

	# Round every shift down or up to the nearest multiple of the
	# grid unit. At and above 2^52 units all F64 steps already fit.
	enclose = |gaps, base, scale, run| {
		directed = |up| {
			steps = gaps.map(
				|gap| {
					x = gap * scale
					if !(x.abs() < 4503599627370496) {
						gap
					} else {
						# Compare in the original units. Scaling can lose a
						# tiny step entirely, even when the scaled value
						# looks like a grid point at zero.
						t = x.to_i64_wrap().to_f64()
						v = t / scale
						if up and v < gap {
							(t + 1) / scale
						} else if !up and v > gap {
							(t - 1) / scale
						} else v
					}
				},
			)
			run(steps, scale)
		}
		low = match directed(False) {
			None => return None
			Some(values) => values
		}
		high = match directed(True) {
			None => return None
			Some(values) => values
		}
		# Rounded addition is monotone at every step, including the
		# final addition to base. Replay only ambiguous suffixes, with
		# a shared linear budget before falling back to the general path.
		var $budget = 128 * gaps.len()
		var $trace = []
		var $out = List.with_capacity(gaps.len())
		for i in 0..<gaps.len() {
			lo = low.get(i) ?? crash "missing lower shift"
			hi = high.get(i) ?? crash "missing upper shift"
			if (base + lo).to_bits() == (base + hi).to_bits() {
				$out = $out.append(lo)
			} else {
				# Remember the first ambiguous path. As soon as another
				# reaches the same rounded sum, all its remaining steps
				# and its final result are identical.
				var $sum = 0.F64
				recording = $trace.is_empty()
				start = gaps.len() - $trace.len()
				if recording {
					$trace = List.with_capacity(gaps.len() - i)
				}
				for j in i..<gaps.len() {
					if $budget == 0 {
						return None
					}
					$budget = $budget - 1
					$sum = $sum + (gaps.get(j) ?? 0)
					if recording {
						$trace = $trace.append($sum)
					} else if $sum.to_bits() == ($trace.get(j - start) ?? crash "missing step").to_bits() {
						$sum = $trace.last() ?? crash "missing sum"
						break
					}
				}
				$out = $out.append($sum)
			}
		}
		Some($out)
	}

	# Subtract the biased exponent from 1023 + 1023 + 61 to
	# put the bound in [2^61, 2^62). Leave headroom for
	# composing shifts. The wider grid starts at 2^122.
	narrow_scale : F64, U64 -> F64
	narrow_scale = |bound, power| {
		scale = F64.from_bits((2107 - power).shl_wrap(52))
		if bound * scale <= (11.I64 * (1.I64).shl_wrap(58)).to_f64() {
			scale
		} else scale / 2
	}

	grid64 : List(F64), F64 -> [Some(List(F64)), None]
	grid64 = |steps, scale| RoundedShifts.evaluate(steps, scale, 512.I64, |v| v.to_i64_wrap())

	grid128 : List(F64), F64 -> [Some(List(F64)), None]
	grid128 = |steps, scale| RoundedShifts.evaluate(steps, scale, (1.I128).shl_wrap(71), |v| v.to_i128_wrap())

	grid : List(F64), F64 -> [Some(List(F64)), None]
	grid = |gaps, bound| {
		power = bound.to_bits().shr_zf_wrap(52)
		if power > 2044 or bound == 0 {
			return None
		}
		# One multiplication normalizes even the smallest subnormal
		# (its biased exponent becomes 141). Sums remain multiples of
		# the smallest input unit, so scaling back is exact.
		if power < 123 {
			factor = F64.from_bits((1023.U64 + 192).shl_wrap(52))
			match RoundedShifts.grid(gaps.map(|x| x * factor), bound * factor) {
				Some(values) => return Some(values.map(|x| x / factor))
				None => return None
			}
		}
		narrow = RoundedShifts.grid64(gaps, RoundedShifts.narrow_scale(bound, power))
		match narrow {
			Some(_) => narrow
			None => RoundedShifts.grid128(gaps, F64.from_bits((2168 - power).shl_wrap(52)))
		}
	}

	# Either every negative sum survives a run of small shifts
	# unchanged and every other sum rejoins the next large step,
	# or the caller must use the general solver.
	separated : List(F64), F64 -> [Some(List(F64)), None]
	separated = |gaps, bound| {
		tolerance = F64.from_bits((1023.U64 - 55).shl_wrap(52))
		cutoff = bound * tolerance
		var $coarse = List.with_capacity(gaps.len())
		var $top = 0.F64
		var $second = 0 - F64.infinity
		var $lo = 0.F64
		var $hi = 0.F64

		for d in gaps {
			# A new suffix starts at zero. Keep the greatest
			# partial sum and an upper bound on all smaller sums.
			if $top < 0 {
				$second = $top
				$top = 0
			} else if $top > 0 {
				$second = $second.max(0)
			}
			if d.abs() < cutoff {
				# Even at a power of two, half the distance to the
				# closer neighbor is at least 2^-54 of the magnitude.
				# Use a strict, smaller test on the closest negative
				# sum. The only sums left to track start at zero.
				if $top != 0 or !(d.abs() < (0 - $second) * tolerance) {
					return None
				}
				$lo = $lo.min(0) + d
				$hi = $hi.max(0) + d
			} else {
				# The remaining sums started at zero or inside the
				# small shifts. Monotonicity lets us check just its ends.
				if $lo + d != d or $hi + d != d {
					return None
				}
				$coarse = $coarse.append(d)
				$top = $top + d
				$second = $second + d
				$lo = 0
				$hi = 0
			}
		}
		if $coarse.is_empty() or $coarse.len() == gaps.len() {
			return None
		}
		var $end = gaps.len()
		while $end > 0 and (gaps.get($end - 1) ?? 0).abs() < cutoff {
			$end = $end - 1
		}
		match RoundedShifts.grid($coarse, bound) {
			None => None
			Some(values) => {
				# No large step follows the last run. Its total still
				# matters for sums that reached exactly zero. Bound
				# direct work and give longer tails their own scale.
				trailing = gaps.drop_first($end)
				tail = if trailing.len() <= 32 {
					trailing.map_with_index(|_, i| trailing.drop_first(i).fold(0.F64, |sum, x| sum + x))
				} else {
					maximum = trailing.fold(0.F64, |v, x| v.max(x.abs()))
					match RoundedShifts.grid(trailing, maximum) {
						Some(xs) => xs
						None => return None
					}
				}
				total = tail.first() ?? 0
				var $out = List.with_capacity(gaps.len())
				var $i = 0.U64
				# Each omitted start has the same answer as the next
				# retained start. Advance only at a retained step.
				for k in 0..<$end {
					v = values.get($i) ?? crash "missing shift"
					$out = $out.append(if (v == 0) total else v)
					if (gaps.get(k) ?? 0).abs() >= cutoff {
						$i = $i + 1
					}
				}
				Some($out.concat(tail))
			}
		}
	}

	evaluate = |gaps, scale, coarse, integer| {
		n = gaps.len()
		width = 9007199254740992
		# Let R be the first magnitude that needs a coarser step.
		# The sentinel at 5R/4 exceeds every internal boundary
		# (at most R/2 + 11R/16). Subtracting a translation of
		# magnitude 11R/16 still leaves R/16 before 2R, enough
		# for rounding in lower and join. For I64, 2R is 2^63.
		limit = coarse * width / 4 * 5
		bound = coarse * width / 16 * 11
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
			# The prefix range bounds every contiguous sum. At most
			# 2^40 steps each add at most half the coarsest spacing
			# in rounding error, less than R/8192 in total.
			$prefix = $prefix + d
			$low = $low.min($prefix)
			$high = $high.max($prefix)
			if $high - $low > bound {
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
		common = $bits.bitwise_and(0 - $bits)

		var $maps = List.with_capacity(512)
		var $next = List.with_capacity(512)
		var $scratch = List.with_capacity(n)
		var $starts = List.with_capacity(48)
		var $least = 0.F64
		var $most = 0.F64
		for ix in 0..<n {
			source = $items.get(ix) ?? crash "input"
			$starts = $starts.append($maps.len())
			d = source.value
			# For |x + d| below half the leading power of two in
			# |d|, x and d have opposite signs and their magnitudes
			# differ by less than a factor of two. The subtraction
			# is exact. Extend the exact interval to that boundary
			# even when a distant shift uses much finer units.
			exp = d.to_f64().abs().to_bits().shr_zf_wrap(52)
			unit = if exp > 1077 {
				common.max(integer(F64.from_bits((exp - 54).shl_wrap(52))))
			} else common
			# Addition is monotone. Track the extreme incoming sums,
			# including zero for the new suffix. Extrapolate the
			# outermost intervals instead of storing unreachable ones.
			low = integer($least)
			high = integer($most)
			$least = ($least + d.to_f64()).min(0)
			$most = ($most + d.to_f64()).max(0)
			var $q = coarse
			while $q > unit and 0 - ($q / 2) * width - d <= low {
				$q = $q / 2
			}
			var $down = $q > unit
			while $q <= coarse {
				end = if $down {
					0 - ($q / 2) * width - d
				} else if $q == coarse {
					limit
				} else $q * width - d
				if end > low {
					$maps = $maps.append(
						RoundedShifts.single(
							d,
							if $q == unit {
								1
							} else $q,
							if end > high {
								limit
							} else end,
						),
					)
					if end > high {
						break
					}
				}
				if $down {
					$q = $q / 2
					$down = $q > unit
				} else {
					$q = $q * 2
				}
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

## A small run followed by a large step can be absorbed. After
## cancellation a trailing run must survive on each zero sum.
expect {
	tiny = 1.0e-100
	steps = [1.F64, -1, tiny, tiny, 1, -1, tiny]
	match RoundedShifts.sums(steps, 1) {
		Some(values) => values == [tiny, -1, tiny, tiny, tiny, -1, tiny]
		None => False
	}
}

## A positive partial sum or a nearby negative one needs more
## information than the bounds on a run starting at zero.
expect {
	tiny = 1.0e-100
	RoundedShifts.sums([1, tiny, -1], 1) == None and RoundedShifts.sums([-1.0e-16, 1.0e-100, 1.0e-19, 1], 1) == None
}

## Compare each suffix at both ends of the narrow grid, in the
## subnormal range, and across the boundary of exact cancellation.
expect {
	ids = List.repeat({}, 257).map_with_index(|_, i| i)
	[1.F64, 1.0e-300, F64.from_bits(1)].all(
		|scale| {
			gap = |i| (
				if i % 9 == 0 {
					5.5.F64
				} else if i % 11 == 0 {
					0.01.F64
				} else (i.times_wrap(11400714819323198485) % 523 + 1).to_f64() / 100
			) * scale
			steps = ids.map(|i| gap(i + 1) - gap(i))
			match RoundedShifts.sums(steps, 5.5 * scale) {
				None => False
				Some(values) => values.map(|v| v.to_bits()) == ids.map(|i| steps.drop_first(i).fold(0.F64, |s, d| s + d).to_bits())
			}
		},
	)
}

## A long final run gets its own grid. Its first sum matters
## for earlier shifts that cancelled but leaves minus one intact.
expect {
	tail = List.repeat({}, 129).map_with_index(
		|_, i| if i % 2 == 0 {
			1.0e-80
		} else -1.0e-80,
	)
	steps = [1.F64, -1].concat(tail)
	match RoundedShifts.sums(steps, 1) {
		Some(values) => values.map(|v| v.to_bits()) == steps.map_with_index(|_, i| steps.drop_first(i).fold(0.F64, |sum, x| sum + x).to_bits())
		None => False
	}
}

## Scaling can erase the last step. With a zero base, cancellation
## makes that step observable so the ambiguous suffix must be replayed.
expect {
	tiny = F64.from_bits(1)
	[1.0e100, 1.0e-280].all(
		|large| [tiny, 0 - tiny].all(
			|step| {
				gaps = [large, step, 0 - large, step]
				match RoundedShifts.offsets_at(gaps, large, 0) {
					None => False
					Some(values) => values.map(|v| v.to_bits()) == [step, 0 - large, 0 - large, step].map(|v| v.to_bits())
				}
			},
		),
	)
}

## Distinct tiny sums after cancellation exhaust both replay budgets.
## A larger base hides their differences and needs no replay.
expect {
	steps = [1.F64, 1.0e-100, -1].concat(List.repeat(1.0e-100, 320))
	RoundedShifts.offsets_at(steps, 1, 0) == None and match RoundedShifts.offsets_at(steps, 1, 4) {
		None => False
		Some(values) => values.map(|v| 4 + v) == [4.F64, 3, 3].concat(List.repeat(4, 320))
	}
}
