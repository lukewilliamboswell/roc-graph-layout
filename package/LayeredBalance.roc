## Shared Brandes-Kopf decisions. Graph adapters retain their own port,
## conflict and compaction data; median selection and four-pass balancing
## use the same implementation for flat and coordinated flow.
LayeredBalance :: {}.{
	Candidate : { node : U64, position : I64, blocked : Bool }
	select_median : U64, Bool, I64, (U64 -> Candidate) -> [None, Some(Candidate)]
	select_median = |count, increasing, cutoff, candidate| {
		if count == 0 {
			return None
		}
		low = (count - 1) // 2
		high = count // 2
		choose = |index| {
			value = candidate(index)
			past = if increasing {
				cutoff < value.position
			} else {
				cutoff > value.position
			}
			if past and !value.blocked {
				Some(value)
			} else {
				None
			}
		}
		first = choose(
			if increasing {
				low
			} else {
				high
			},
		)
		if first == None and low != high {
			choose(
				if increasing {
					high
				} else {
					low
				},
			)
		} else {
			first
		}
	}

	# An adjacent exchange preserves the input order of equal values,
	# including signed zero. Insert each candidate in that order.
	ordered : F64, F64 -> { lo : F64, hi : F64 }
	ordered = |a, b| if a > b {
		{ lo: b, hi: a }
	} else {
		{ lo: a, hi: b }
	}

	middle_mean : F64, F64, F64, F64 -> F64
	middle_mean = |a, b, c, d| {
		pair = LayeredBalance.ordered(a, b)
		tail = LayeredBalance.ordered(pair.hi, c)
		head = LayeredBalance.ordered(pair.lo, tail.lo)
		right = LayeredBalance.ordered(tail.hi, d)
		middle = LayeredBalance.ordered(head.hi, right.lo)
		left = LayeredBalance.ordered(head.lo, middle.lo)
		(left.hi + middle.hi) / 2
	}
}

expect LayeredBalance.middle_mean(40, 10, 30, 20) == 25

expect {
	select = |index| { node: index + 4, position: index.to_i64_wrap(), blocked: index == 1 }
	LayeredBalance.select_median(4, True, -1, select) == Some({ node: 6, position: 2, blocked: False })
		and LayeredBalance.select_median(4, False, 4, select) == Some({ node: 6, position: 2, blocked: False })
		and LayeredBalance.select_median(4, True, 2, select) == None
		and LayeredBalance.select_median(0, True, -1, select) == None
}

## Stable order preserves the signs of the middle two zeros.
expect {
	negative = F64.from_bits(0x8000000000000000)
	LayeredBalance.middle_mean(0, negative, negative, negative).to_bits() == negative.to_bits()
		and LayeredBalance.middle_mean(negative, 0, negative, negative).to_bits() == 0
		and LayeredBalance.middle_mean(1, negative, negative, -1).to_bits() == negative.to_bits()
}

## Try the nearer median first and then the other one when blocked.
expect {
	at = |i| { node: i, position: i.to_i64_wrap(), blocked: False }
	one = |i| { node: i, position: i.to_i64_wrap(), blocked: i == 2 }
	LayeredBalance.select_median(4, True, -1, at) == Some(at(1))
		and LayeredBalance.select_median(4, False, 4, at) == Some(at(2))
		and LayeredBalance.select_median(4, False, 4, one) == Some(at(1))
		and LayeredBalance.select_median(5, True, -1, one) == None
}
