import PrefixCounts
import LayeredRank

## Internal layer construction and crossing reduction for the layered
## family: grouping nodes by rank, splitting long edges into chains of
## unit edges, and ordering each layer by scored sweeps.
##
## Ordering works on one flat, layer-major node list with a node-indexed
## position table and edge-index adjacency. Median sweeps group nodes
## by doubled neighbor positions. Sorting each node's neighbors and
## counting crossings can take O(e log e) per layer pair. Equal keys
## keep their input order.
LayeredOrder :: {}.{

	## `[0, 1, .., n - 1]`.
	indices : U64 -> List(U64)
	indices = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## Stable sort of `items`. The predicate `before(a, b)` says `a`
	## must precede `b`. Ties keep their input order.
	sort_by : List(U64), (U64, U64 -> Bool) -> List(U64)
	sort_by = |items, before| {
		n = items.len()
		if n < 2 {
			return items
		}
		var $sorted = items
		# Most layers and neighbor lists are short. Shift strictly
		# larger items only, keeping equal keys in input order.
		if n <= 8 {
			for i in 1..<n {
				v = $sorted.get(i) ?? 0
				var $j = i
				while $j > 0 and before(v, $sorted.get($j - 1) ?? 0) {
					$sorted = $sorted.set($j, $sorted.get($j - 1) ?? 0) ?? []
					$j = $j - 1
				}
				if $j != i {
					$sorted = $sorted.set($j, v) ?? []
				}
			}
			return $sorted
		}
		var $width = 1
		while $width < n {
			$sorted = LayeredOrder.merge_pass($sorted, $width, before)
			$width = $width * 2
		}
		$sorted
	}

	## One bottom-up merge pass: every pair of adjacent sorted runs of
	## `width` items becomes one sorted run, left run first on ties.
	merge_pass : List(U64), U64, (U64, U64 -> Bool) -> List(U64)
	merge_pass = |src, width, before| {
		n = src.len()
		var $dst = List.with_capacity(n)
		var $lo = 0
		while $lo < n {
			mid = ($lo + width).min(n)
			hi = ($lo + 2 * width).min(n)
			var $i = $lo
			var $j = mid
			while $i < mid or $j < hi {
				take_right = if $i >= mid {
					True
				} else if $j >= hi {
					False
				} else {
					before(src.get($j) ?? 0, src.get($i) ?? 0)
				}
				if take_right {
					$dst = $dst.append(src.get($j) ?? 0)
					$j = $j + 1
				} else {
					$dst = $dst.append(src.get($i) ?? 0)
					$i = $i + 1
				}
			}
			$lo = hi
		}
		$dst
	}

	## Ascending copy of a list of numbers.
	sort_values : List(U64) -> List(U64)
	sort_values = |values| {
		ascending = values.fold_with_index(True, |ok, v, i| ok and (i == 0 or (values.get(i - 1) ?? 0) <= v))
		if ascending {
			values
		} else {
			LayeredOrder.sort_by(values, |a, b| a < b)
		}
	}

	## Node indices grouped by rank: ascending rank, then ascending index.
	group_by_rank : List(U64) -> List(List(U64))
	group_by_rank = |ranks| {
		var $layer_count = 0.U64
		for rank in ranks {
			$layer_count = $layer_count.max(rank + 1)
		}
		# Reuse each rank's count as its next slot. After the last
		# write these slots are the exclusive ends of the layers.
		var $next = List.repeat(0.U64, $layer_count)
		for rank in ranks {
			$next = $next.set(rank, ($next.get(rank) ?? 0) + 1) ?? []
		}
		var $start = 0.U64
		for i in 0..<$layer_count {
			count = $next.get(i) ?? 0
			$next = $next.set(i, $start) ?? []
			$start = $start + count
		}
		var $flat = List.repeat(0.U64, ranks.len())
		for v in 0..<ranks.len() {
			rank = ranks.get(v) ?? 0
			at = $next.get(rank) ?? 0
			$flat = $flat.set(at, v) ?? []
			$next = $next.set(rank, at + 1) ?? []
		}
		$start = 0
		var $layers = List.with_capacity($layer_count)
		for end in $next {
			$layers = $layers.append($flat.sublist({ start: $start, len: end - $start }))
			$start = end
		}
		$layers
	}

	# Only the ranks strictly between the endpoints need extra nodes.
	interior_count : U64, U64 -> U64
	interior_count = |start, end| if end > start {
		end - start - 1
	} else {
		0
	}

	## Split every edge spanning more than one rank into a chain of unit
	## edges through new zero-size nodes numbered after the real ones.
	## Returns the extended ranks, the unit edges, and each edge's chain of
	## node indices from `from` to `to`.
	insert_virtual_chains : List(U64), List({ from : U64, to : U64 }) -> { ranks : List(U64), unit_edges : List({ from : U64, to : U64 }), chains : List(List(U64)) }
	insert_virtual_chains = |real_ranks, edges| {
		# Edges refer only to real nodes. Count the interior nodes before
		# expanding, so even a single long edge needs no growing buffers.
		var $extra = 0.U64
		for edge in edges {
			start = real_ranks.get(edge.from) ?? crash "missing source rank"
			end = real_ranks.get(edge.to) ?? crash "missing destination rank"
			$extra = $extra + LayeredOrder.interior_count(start, end)
		}
		var $nodes = List.with_capacity(2 * edges.len() + $extra)
		if $extra == 0 {
			for edge in edges {
				$nodes = $nodes.append(edge.from).append(edge.to)
			}
			var $short = List.with_capacity(edges.len())
			for i in 0..<edges.len() {
				$short = $short.append($nodes.sublist({ start: 2 * i, len: 2 }))
			}
			return { ranks: real_ranks, unit_edges: edges, chains: $short }
		}
		var $ranks = real_ranks.reserve($extra)
		var $unit_edges = List.with_capacity(edges.len() + $extra)
		for edge in edges {
			start = $ranks.get(edge.from) ?? crash "missing source rank"
			end = $ranks.get(edge.to) ?? crash "missing destination rank"
			$nodes = $nodes.append(edge.from)
			first = $ranks.len()
			var $previous = edge.from
			for i in 0..<LayeredOrder.interior_count(start, end) {
				v = first + i
				$ranks = $ranks.append(start + 1 + i)
				$nodes = $nodes.append(v)
				$unit_edges = $unit_edges.append({ from: $previous, to: v })
				$previous = v
			}
			$unit_edges = $unit_edges.append({ from: $previous, to: edge.to })
			$nodes = $nodes.append(edge.to)
		}
		# Slice only after all writes so the chains share one allocation.
		var $chains = List.with_capacity(edges.len())
		var $cursor = 0.U64
		for edge in edges {
			start = $ranks.get(edge.from) ?? crash "missing source rank"
			end = $ranks.get(edge.to) ?? crash "missing destination rank"
			len = 2 + LayeredOrder.interior_count(start, end)
			$chains = $chains.append($nodes.sublist({ start: $cursor, len }))
			$cursor = $cursor + len
		}
		{ ranks: $ranks, unit_edges: $unit_edges, chains: $chains }
	}

	## The fixed shape of a layering: where each layer starts in the flat
	## node list, each node's layer (the layer count for none), and the
	## table size covering every node and edge end.
	Shape : { starts : List(U64), layer_of : List(U64), size : U64 }

	## A layering's current order: every layer's nodes back to back, and each
	## node's position within its layer. Threaded through the phases as two
	## uniquely owned lists so each update happens in place.
	Order : { flat : List(U64), pos : List(U64) }

	flatten : List(List(U64)), List({ from : U64, to : U64 }) -> { shape : Shape, order : Order }
	flatten = |layers, edges| {
		biggest = layers.fold(0, |acc, layer| layer.fold(acc, |inner, v| inner.max(v + 1)))
		size = edges.fold(biggest, |acc, e| acc.max(e.from + 1).max(e.to + 1))
		none = layers.len()
		var $flat = List.with_capacity(layers.fold(0, |n, layer| n + layer.len()))
		var $starts = List.with_capacity(layers.len() + 1)
		var $layer_of = List.repeat(none, size)
		var $pos = List.repeat(0, size)
		for i in 0..<layers.len() {
			$starts = $starts.append($flat.len())
			layer = layers.get(i) ?? []
			for p in 0..<layer.len() {
				v = layer.get(p) ?? 0
				$flat = $flat.append(v)
				$layer_of = $layer_of.set(v, i) ?? []
				$pos = $pos.set(v, p) ?? []
			}
		}
		$starts = $starts.append($flat.len())
		{ shape: { starts: $starts, layer_of: $layer_of, size }, order: { flat: $flat, pos: $pos } }
	}

	## A fresh copy of layer `i`, so later in-place writes to `flat` never
	## share storage with it.
	copy_layer : Shape, List(U64), U64 -> List(U64)
	copy_layer = |shape, flat, i| {
		start = shape.starts.get(i) ?? 0
		end = shape.starts.get(i + 1) ?? start
		var $out = List.with_capacity(end - start)
		for k in start..<end {
			$out = $out.append(flat.get(k) ?? 0)
		}
		$out
	}

	unflatten : Shape, List(U64) -> List(List(U64))
	unflatten = |shape, flat| LayeredOrder.indices(shape.starts.len() - 1).map(|i| LayeredOrder.copy_layer(shape, flat, i))

	## Crossings between layer `i` and layer `i + 1`: pairs of edges from the
	## upper layer to the lower one whose endpoint orders strictly invert.
	gap_crossings : Shape, Order, LayeredRank.Adjacency, List({ from : U64, to : U64 }), U64 -> U64
	gap_crossings = |shape, current, outgoing, edges, i| {
		start = shape.starts.get(i) ?? 0
		end = shape.starts.get(i + 1) ?? start
		lower_count = (shape.starts.get(i + 2) ?? 0) - end
		if end - start < 2 or lower_count < 2 {
			return 0
		}
		# Fenwick tree over lower positions of edges already seen from
		# strictly earlier upper positions.
		var $tree = PrefixCounts.create(lower_count)
		var $seen = 0
		var $total = 0
		for k in start..<end {
			u = current.flat.get(k) ?? 0
			adjacent = LayeredRank.edges_of(outgoing, u)
			# Query every edge of this source before adding any of them.
			# Reuse the adjacency slice so no list of targets is needed.
			for e in adjacent {
				to = (edges.get(e) ?? { from: 0, to: 0 }).to
				if (shape.layer_of.get(to) ?? 0) == i + 1 {
					b = current.pos.get(to) ?? 0
					$total = $total + $seen - PrefixCounts.before($tree, b + 1).to_u64_wrap()
				}
			}
			for e in adjacent {
				to = (edges.get(e) ?? { from: 0, to: 0 }).to
				if (shape.layer_of.get(to) ?? 0) == i + 1 {
					$tree = PrefixCounts.add($tree, current.pos.get(to) ?? 0, 1)
					$seen = $seen + 1
				}
			}
		}
		$total
	}

	total_flat : Shape, Order, LayeredRank.Adjacency, List({ from : U64, to : U64 }) -> U64
	total_flat = |shape, current, outgoing, edges| {
		layer_count = shape.starts.len() - 1
		if layer_count < 2 {
			0
		} else {
			LayeredOrder.indices(layer_count - 1).fold(0, |acc, i| acc + LayeredOrder.gap_crossings(shape, current, outgoing, edges, i))
		}
	}

	## Total crossings of a complete ordering.
	total_crossings : List(List(U64)), List({ from : U64, to : U64 }) -> U64
	total_crossings = |layers, edges| {
		start = LayeredOrder.flatten(layers, edges)
		LayeredOrder.total_flat(start.shape, start.order, LayeredRank.adjacency(start.shape.size, edges, True), edges)
	}

	## The median of a non-empty list of positions.
	median : List(U64) -> F64
	median = |values| {
		sorted = LayeredOrder.sort_values(values)
		n = sorted.len()
		mid = n // 2
		if n % 2 == 1 {
			(sorted.get(mid) ?? 0).to_f64()
		} else {
			((sorted.get(mid - 1) ?? 0).to_f64() + (sorted.get(mid) ?? 0).to_f64()) / 2
		}
	}

	## Write `layer` (a permutation of layer `i`) into the order.
	write_layer : Shape, List(U64), List(U64), U64, List(U64) -> Order
	write_layer = |shape, flat, pos, i, layer| {
		start = shape.starts.get(i) ?? 0
		var $flat = flat
		var $pos = pos
		for p in 0..<layer.len() {
			v = layer.get(p) ?? 0
			$flat = $flat.set(start + p, v) ?? []
			$pos = $pos.set(v, p) ?? []
		}
		{ flat: $flat, pos: $pos }
	}

	## Median keys are integers or half-integers, bounded by the
	## width of this layer or its neighbor. Assign a bucket to each
	## doubled key. Filling buckets in input order preserves ties.
	median_order : List(F64) -> List(U64)
	median_order = |keys| {
		buckets = keys.map(|key| (key * 2).floor_to_u64_try() ?? crash "finite median index")
		var $next = List.repeat(0, (buckets.max() ?? 0) + 1)
		for b in buckets {
			$next = $next.set(b, ($next.get(b) ?? 0) + 1) ?? []
		}
		var $start = 0
		for b in 0..<$next.len() {
			count = $next.get(b) ?? 0
			$next = $next.set(b, $start) ?? []
			$start = $start + count
		}
		var $moved = List.repeat(0, keys.len())
		for i in 0..<buckets.len() {
			b = buckets.get(i) ?? 0
			at = $next.get(b) ?? 0
			$moved = $moved.set(at, i) ?? []
			$next = $next.set(b, at + 1) ?? []
		}
		$moved
	}

	## One ordering sweep. `Down` reorders every layer but the first by the
	## median position of its neighbors in the layer above, `Up` every layer
	## but the last by the layer below. A node without neighbors keeps its
	## position as its key; equal keys keep their current order.
	##
	## `Median` keys reproduce the reference reading: neighbor positions come
	## from a table indexed up to the largest node of the neighbor layer, so a
	## neighbor elsewhere with a smaller index counts as position 0. `Average`
	## keys are the mean position of the neighbors in the adjacent layer.
	sweep : Shape, Order, LayeredRank.Adjacency, LayeredRank.Adjacency, List({ from : U64, to : U64 }), [Down, Up], [Median, Average] -> Order
	sweep = |shape, initial, outgoing, incoming, edges, direction, method| {
		layer_count = shape.starts.len() - 1
		if layer_count < 2 {
			return initial
		}
		var $flat = initial.flat
		var $pos = initial.pos
		adjacency = if (direction == Down) incoming else outgoing
		for step in 1..<layer_count {
			i = if (direction == Down) step else (layer_count - 1 - step)
			j = if (direction == Down) (i - 1) else (i + 1)
			start = shape.starts.get(i) ?? 0
			end = shape.starts.get(i + 1) ?? start
			if end - start >= 2 {
				var $largest = 0
				if method == Median {
					for k in (shape.starts.get(j) ?? 0)..<(shape.starts.get(j + 1) ?? 0) {
						$largest = $largest.max($flat.get(k) ?? 0)
					}
				}
				var $keys = List.with_capacity(end - start)
				var $ordered = True
				var $last = 0.F64
				for k in start..<end {
					v = $flat.get(k) ?? 0
					neighbors = LayeredOrder.positions_in(shape, $pos, adjacency, edges, v, j, direction == Down, if (method == Median) Some($largest) else None)
					key = match neighbors {
						One(f) => f.to_f64()
						Many([]) => (k - start).to_f64()
						Many([a, b]) => (a.to_f64() + b.to_f64()) / 2
						Many(values) => match method {
							Median => LayeredOrder.median(values)
							Average => values.fold(0.F64, |sum, at| sum + at.to_f64()) / values.len().to_f64()
						}
					}
					$ordered = $ordered and $last <= key
					$last = key
					$keys = $keys.append(key)
				}
				if !$ordered {
					keys = $keys
					moved = if method == Median and keys.len() > 8 {
						LayeredOrder.median_order(keys)
					} else {
						LayeredOrder.sort_by(LayeredOrder.indices(keys.len()), |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0))
					}
					written = LayeredOrder.write_layer(shape, $flat, $pos, i, moved.map(|p| $flat.get(start + p) ?? 0))
					$flat = written.flat
					$pos = written.pos
				}
			}
		}
		{ flat: $flat, pos: $pos }
	}

	## One median sweep over list-of-layers input; see `sweep`.
	sweep_layers : List(List(U64)), List({ from : U64, to : U64 }), [Down, Up] -> List(List(U64))
	sweep_layers = |layers, edges, direction| {
		start = LayeredOrder.flatten(layers, edges)
		outgoing = LayeredRank.adjacency(start.shape.size, edges, True)
		incoming = LayeredRank.adjacency(start.shape.size, edges, False)
		LayeredOrder.unflatten(start.shape, LayeredOrder.sweep(start.shape, start.order, outgoing, incoming, edges, direction, Median).flat)
	}

	## A virtual node has only one neighbor on each side. Keep that
	## position inline and allocate a list only for a second neighbor.
	Positions : [One(U64), Many(List(U64))]
	positions_in : Shape, List(U64), LayeredRank.Adjacency, List({ from : U64, to : U64 }), U64, U64, Bool, [Some(U64), None] -> Positions
	positions_in = |shape, pos, adjacency, edges, v, j, use_from, median_limit| {
		adjacent = LayeredRank.edges_of(adjacency, v)
		var $first = None
		var $values = []
		for e in adjacent {
			edge = edges.get(e) ?? { from: 0, to: 0 }
			u = if (use_from) edge.from else edge.to
			adjacent_layer = (shape.layer_of.get(u) ?? 0) == j
			if adjacent_layer or match median_limit {
				None => False
				Some(limit) => u <= limit
			} {
				at = if (adjacent_layer) (pos.get(u) ?? 0) else 0
				match $first {
					None => {
						$first = Some(at)
					}
					Some(f) => {
						if $values.is_empty() {
							$values = List.with_capacity(adjacent.len()).append(f)
						}
						$values = $values.append(at)
					}
				}
			}
		}
		match $first {
			Some(f) if $values.is_empty() => One(f)
			_ => Many($values)
		}
	}

	sorted_neighbors : Positions -> Positions
	sorted_neighbors = |positions| match positions {
		One(_) => positions
		Many(values) => Many(LayeredOrder.sort_values(values))
	}

	changes : Positions, Positions -> { before : U64, after : U64 }
	changes = |a, b| match (a, b) {
		(One(x), One(y)) => { before: if (x > y) 1 else 0, after: if (x < y) 1 else 0 }
		(One(x), Many(ys)) => LayeredOrder.count_around(ys, x)
		(Many(xs), One(y)) => {
			pairs = LayeredOrder.count_around(xs, y)
			{ before: pairs.after, after: pairs.before }
		}
		(Many(xs), Many(ys)) => LayeredOrder.pair_order(xs, ys)
	}

	## Count entries strictly below and above a position. A hub may
	## move through an entire layer. Search its sorted neighbors
	## instead of scanning them again for every adjacent comparison.
	count_around : List(U64), U64 -> { before : U64, after : U64 }
	count_around = |sorted, key| {
		count = sorted.len()
		if count <= 8 {
			var $below = 0
			var $above = 0
			for item in sorted {
				if item < key {
					$below = $below + 1
				} else if item > key {
					$above = $above + 1
				}
			}
			return { before: $below, after: $above }
		}
		var $low = 0
		var $high = count
		while $low < $high {
			mid = ($low + $high) // 2
			if (sorted.get(mid) ?? 0) < key {
				$low = mid + 1
			} else {
				$high = mid
			}
		}
		below = $low
		$high = count
		while $low < $high {
			mid = ($low + $high) // 2
			if (sorted.get(mid) ?? 0) <= key {
				$low = mid + 1
			} else {
				$high = mid
			}
		}
		{ before: below, after: count - $low }
	}

	## Pairs `(a, b)` from two sorted lists with `a > b` (`before`) and with
	## `a < b` (`after`).
	pair_order : List(U64), List(U64) -> { before : U64, after : U64 }
	pair_order = |us, vs| {
		var $less = 0
		var $at_most = 0
		var $before = 0
		var $after = 0
		count = vs.len()
		# Each right node is new, while repeated swaps can keep
		# the same left node. Charge the work to the right list.
		if us.len() > 4 * count {
			for b in vs {
				pairs = LayeredOrder.count_around(us, b)
				$before = $before + pairs.after
				$after = $after + pairs.before
			}
			return { before: $before, after: $after }
		}
		for a in us {
			while $less < count and (vs.get($less) ?? 0) < a {
				$less = $less + 1
			}
			while $at_most < count and (vs.get($at_most) ?? 0) <= a {
				$at_most = $at_most + 1
			}
			$before = $before + $less
			$after = $after + count - $at_most
		}
		{ before: $before, after: $after }
	}

	## One adjacent-swap pass over every layer, top to bottom: a swap is kept
	## only when it reduces total crossings across the two adjacent gaps.
	transpose : Shape, Order, LayeredRank.Adjacency, LayeredRank.Adjacency, List({ from : U64, to : U64 }) -> Order
	transpose = |shape, initial, outgoing, incoming, edges| {
		layer_count = shape.starts.len() - 1
		var $flat = initial.flat
		var $pos = initial.pos
		for i in 0..<layer_count {
			start = shape.starts.get(i) ?? 0
			end = shape.starts.get(i + 1) ?? start
			if end - start >= 2 {
				# After each comparison only the right node participates
				# again. Its neighbor positions stay valid until we leave
				# this layer, since they belong to the adjacent layers.
				neighbors = |v, pos| {
					up: if (i == 0) Many([]) else LayeredOrder.sorted_neighbors(LayeredOrder.positions_in(shape, pos, incoming, edges, v, i - 1, True, None)),
					down: if (i + 1 >= layer_count) Many([]) else LayeredOrder.sorted_neighbors(LayeredOrder.positions_in(shape, pos, outgoing, edges, v, i + 1, False, None)),
				}
				var $left = neighbors($flat.get(start) ?? 0, $pos)
				for k in (start + 1)..<end {
					b = $flat.get(k) ?? 0
					right = neighbors(b, $pos)
					above = LayeredOrder.changes($left.up, right.up)
					below = LayeredOrder.changes($left.down, right.down)
					if above.after + below.after < above.before + below.before {
						# k and k - 1 are in this layer. The position
						# table covers every node in the flattened order.
						a = $flat.get(k - 1) ?? 0
						$flat = ($flat.set(k - 1, b) ?? []).set(k, a) ?? []
						$pos = ($pos.set(a, k - start) ?? []).set(b, k - start - 1) ?? []
					} else {
						$left = right
					}
				}
			}
		}
		{ flat: $flat, pos: $pos }
	}

	## Orders every layer to reduce edge crossings: rounds of a down then up
	## sweep, each round scored by total crossings. `Median` sweeps key nodes
	## by the median neighbor position and follow each round with an
	## adjacent-swap polish; `Average` sweeps key nodes by the mean neighbor
	## position and do not swap. The best ordering seen is kept; the search
	## stops when a round fails to improve it, at zero crossings, or after
	## `rounds`.
	order : List(List(U64)), List({ from : U64, to : U64 }), U64, [Median, Average] -> List(List(U64))
	order = |layers, edges, rounds, method| {
		if rounds == 0 or layers.len() < 2 or edges.len() < 2 {
			return layers
		}
		start = LayeredOrder.flatten(layers, edges)
		shape = start.shape
		outgoing = LayeredRank.adjacency(shape.size, edges, True)
		var $best_score = LayeredOrder.total_flat(shape, start.order, outgoing, edges)
		if $best_score == 0 {
			return layers
		}
		incoming = LayeredRank.adjacency(shape.size, edges, False)
		var $best = start.order.flat
		var $current = start.order
		var $stalled = False
		var $round = 0
		while $round < rounds and !$stalled and $best_score != 0 {
			down = LayeredOrder.sweep(shape, $current, outgoing, incoming, edges, Down, method)
			up = LayeredOrder.sweep(shape, down, outgoing, incoming, edges, Up, method)
			polished = match method {
				Median => LayeredOrder.transpose(shape, up, outgoing, incoming, edges)
				Average => up
			}
			score = LayeredOrder.total_flat(shape, polished, outgoing, edges)
			if score < $best_score {
				$best = polished.flat
				$best_score = score
			} else {
				$stalled = True
			}
			$current = polished
			$round = $round + 1
		}
		LayeredOrder.unflatten(shape, $best)
	}
}

expect LayeredOrder.sort_by([5, 3, 9, 1, 3], |a, b| a < b) == [1, 3, 3, 5, 9]
expect LayeredOrder.sort_values([4, 1, 4, 0, 2, 7, 1]) == [0, 1, 1, 2, 4, 4, 7]
expect LayeredOrder.sort_values([]) == []

## Stability: equal keys keep their input order.
expect {
	keys = [2, 1, 2, 1, 0]
	LayeredOrder.sort_by([0, 1, 2, 3, 4], |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0)) == [4, 1, 3, 0, 2]
}

expect LayeredOrder.group_by_rank([1, 0, 1, 2, 0]) == [[1, 4], [0, 2], [3]]
expect LayeredOrder.group_by_rank([]) == []

expect LayeredOrder.insert_virtual_chains([0, 2], [{ from: 0, to: 1 }]) == { ranks: [0, 2, 1], unit_edges: [{ from: 0, to: 2 }, { from: 2, to: 1 }], chains: [[0, 2, 1]] }

## Missing ranks keep their empty layers. Indices within a layer stay
## in source order even if ranks arrive in descending order.
expect LayeredOrder.group_by_rank([4, 4, 2, 2, 1]) == [[], [4], [2, 3], [], [0, 1]]

## Parallel edges have separate interior nodes. Short and backward
## edges between them keep their original endpoints.
expect {
	edges = [{ from: 0, to: 2 }, { from: 1, to: 2 }, { from: 2, to: 0 }, { from: 0, to: 2 }]
	result = LayeredOrder.insert_virtual_chains([0, 2, 3], edges)
	result.ranks == [0, 2, 3, 1, 2, 1, 2]
		and result.chains == [[0, 3, 4, 2], [1, 2], [2, 0], [0, 5, 6, 2]]
		and result.unit_edges == [
			{ from: 0, to: 3 },
			{ from: 3, to: 4 },
			{ from: 4, to: 2 },
			{ from: 1, to: 2 },
			{ from: 2, to: 0 },
			{ from: 0, to: 5 },
			{ from: 5, to: 6 },
			{ from: 6, to: 2 },
		]
}

expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 1 }, { from: 0, to: 1 }]
	LayeredOrder.insert_virtual_chains([0, 1], edges) == { ranks: [0, 1], unit_edges: edges, chains: [[0, 1], [1, 1], [0, 1]] }
}

## Crossings count strict inversions only: a shared endpoint never crosses.
expect LayeredOrder.total_crossings([[0, 1], [2, 3]], [{ from: 0, to: 3 }, { from: 1, to: 2 }]) == 1
expect LayeredOrder.total_crossings([[0, 1], [2, 3]], [{ from: 0, to: 3 }, { from: 1, to: 2 }, { from: 1, to: 3 }, { from: 0, to: 3 }]) == 2
expect LayeredOrder.total_crossings([[0, 1, 2], [3]], [{ from: 0, to: 3 }, { from: 2, to: 3 }]) == 0

expect LayeredOrder.pair_order([1, 3], [0, 2, 3]) == { before: 3, after: 2 }

## Average sweeps key by the mean neighbor position: node 4's neighbors sit
## at positions 0 and 2 (mean 1), node 3's at position 1 (mean 1), so equal
## keys keep their order; node 5 (mean 2) goes last.
expect LayeredOrder.order([[0, 1, 2], [5, 4, 3]], [{ from: 0, to: 4 }, { from: 2, to: 4 }, { from: 1, to: 3 }, { from: 2, to: 5 }], 4, Average) == [[0, 1, 2], [4, 3, 5]]

## Doubled median buckets keep equal keys in their original order.
expect LayeredOrder.median_order([2, 0.5, 2, 3, 1, 0.5, 3, 0, 2]) == [7, 1, 5, 4, 0, 2, 8, 3, 6]

## A repeated endpoint contributes no crossing in either direction.
expect {
	xs = [0.U64, 0, 1, 2, 3, 3, 3, 4, 4, 6, 9]
	LayeredOrder.changes(Many(xs), One(3)) == { before: 4, after: 4 }
		and LayeredOrder.changes(One(0), Many(xs)) == { before: 0, after: 9 }
		and LayeredOrder.changes(Many(xs), One(9)) == { before: 0, after: 10 }
		and LayeredOrder.pair_order(xs, [0, 4]) == { before: 11, after: 7 }
}

## A hub can move through the entire upper layer in a single pass.
## Keep the neighbor order and inverse positions aligned after every swap.
expect {
	upper = LayeredOrder.indices(16)
	lower = upper.map(|v| v + 16)
	edges = upper.map(|v| { from: v, to: 16 }).concat(lower.drop_first(1).map(|v| { from: 0, to: v }))
	initial = LayeredOrder.flatten([upper, lower], edges)
	outgoing = LayeredRank.adjacency(32, edges, True)
	incoming = LayeredRank.adjacency(32, edges, False)
	moved = LayeredOrder.transpose(initial.shape, initial.order, outgoing, incoming, edges)
	expected = LayeredOrder.flatten([upper.drop_first(1).append(0), lower], edges)
	moved == expected.order
}
