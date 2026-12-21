import LayeredOrder
import LayeredRank

## A permutation of one layer separates its predecessors from its
## successors. For each possible order, keep the least cost of the
## remaining gaps and the next order attaining that cost.
LayeredExact :: {}.{
	Plan : { starts : List(U64), states : U64 }

	# A row of width w has w! orders and p(w) = w * (1 + p(w - 1))
	# nonempty permutation prefixes. Charge those prefixes once per
	# preceding order. Stay within the caller's effort and reserve at
	# most six states per node overall (enough through width four).
	# Wider rows can still fit among narrower ones. A large effort cap
	# alone must never authorize a factorial allocation.
	plan : List(List(U64)), U64, U64 -> [Fit(Plan), TooLarge]
	plan = |layers, n, effort| {
		var $left = effort
		var $states = 0.U64
		var $prev = 1.U64
		var $starts = List.with_capacity(layers.len() + 1)
		for row in layers {
			$starts = $starts.append($states)
			limit = $left // $prev
			var $prefixes = 0.U64
			var $orders = 1.U64
			for k in 1..=row.len() {
				if $prefixes >= limit // k {
					return TooLarge
				}
				$prefixes = k * (1 + $prefixes)
				$orders = $orders * k
			}
			if $orders > 6 * n - $states {
				return TooLarge
			}
			$states = $states + $orders
			$left = $left - $prev * $prefixes
			$prev = $orders
		}
		Fit({ starts: $starts.append($states), states: $states })
	}

	# Decode a lexicographic rank into the existing traversal or
	# inverse-position array. Every admitted factorial fits in U64,
	# so at most 20 live slots are needed. Each division selects a
	# block of (remaining - 1)! consecutive permutations.
	write : List(U64), List(U64), U64, U64, [Nodes(U64), Positions] -> List(U64)
	write = |values, row, orders, rank, mode| {
		var $values = values
		var $mask = (1.U64).shl_wrap(row.len().to_u8_wrap()) - 1
		var $block = orders
		var $rank = rank
		for i in 0..<row.len() {
			$block = $block // (row.len() - i)
			var $bits = $mask
			for _ in 0..<($rank // $block) {
				$bits = $bits.bitwise_and($bits - 1)
			}
			slot = $bits.count_trailing_zero_bits()
			$mask = $mask.bitwise_xor((1.U64).shl_wrap(slot))
			$rank = $rank % $block
			v = row.get(slot.to_u64()) ?? crash "missing permutation slot"
			$values = match mode {
				Nodes(start) => $values.set(start + i, v) ?? []
				Positions => $values.set(v, i) ?? []
			}
		}
		$values
	}

	solve : Plan, List(List(U64)), LayeredOrder.Shape, LayeredRank.Adjacency, List({ from : U64, to : U64 }), U64 -> [Improve(List(U64)), Keep]
	solve = |table, layers, shape, outgoing, edges, incumbent| {
		rows = layers.map(LayeredOrder.sort_values)
		if rows.is_empty() {
			return Keep
		}
		base = |i| table.starts.get(i) ?? crash "missing permutation range"
		node_start = |i| shape.starts.get(i) ?? crash "missing layer start"
		count = |i| base(i + 1) - base(i)
		var $flat = List.repeat(0.U64, node_start(rows.len()))
		var $pos = List.repeat(0.U64, shape.size)
		var $cost = List.repeat(0.U64, table.states)
		var $next = List.repeat(0.U64, table.states)
		var $i = rows.len() - 1
		while $i > 0 {
			$i = $i - 1
			upper = rows.get($i) ?? crash "missing upper layer"
			lower = rows.get($i + 1) ?? crash "missing lower layer"
			for a in 0..<count($i) {
				$flat = write($flat, upper, count($i), a, Nodes(node_start($i)))
				var $best = incumbent
				var $choice = 0.U64
				for b in 0..<count($i + 1) {
					suffix = $cost.get(base($i + 1) + b) ?? crash "missing suffix"
					if suffix < $best {
						$pos = write($pos, lower, count($i + 1), b, Positions)
						gap = LayeredOrder.gap_crossings(shape, { flat: $flat, pos: $pos }, outgoing, edges, $i)
						if gap < $best - suffix {
							$best = gap + suffix
							$choice = b
						}
					}
				}
				$cost = $cost.set(base($i) + a, $best) ?? []
				$next = $next.set(base($i) + a, $choice) ?? []
			}
		}
		# Strict improvements keep the sweep on ties, then the first
		# optimal path in node-index order, as in depth-first search.
		var $minimum = incumbent
		var $rank = 0.U64
		for a in 0..<count(0) {
			value = $cost.get(a) ?? crash "missing first cost"
			if value < $minimum {
				$minimum = value
				$rank = a
			}
		}
		if $minimum == incumbent {
			return Keep
		}
		for i in 0..<rows.len() {
			row = rows.get(i) ?? crash "missing solution layer"
			$flat = write($flat, row, count(i), $rank, Nodes(node_start(i)))
			$rank = $next.get(base(i) + $rank) ?? crash "missing successor"
		}
		Improve($flat)
	}
}
