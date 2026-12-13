import PrefixCounts
import LayeredRank

## Internal layer construction and crossing reduction for the layered
## family: grouping nodes by rank, splitting long edges into chains of
## unit edges, and ordering each layer by scored sweeps.
##
## Ordering works on one flat, layer-major node list with a node-indexed
## position table and edge-index adjacency. Median sweeps group nodes
## by doubled neighbor positions. A nonempty bit mask gives small,
## distinct neighbor sets in order. Sorting larger neighbor sets and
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
			return values
		}
		if values.len() < 32 {
			return LayeredOrder.sort_by(values, |a, b| a < b)
		}

		# Parallel edges can repeat a handful of positions thousands of
		# times. Bound the histogram by the number of neighbors even
		# when they occupy a small window far along a wide layer.
		var $low = U64.highest
		var $high = 0.U64
		for v in values {
			$low = $low.min(v)
			$high = $high.max(v)
		}
		if $high - $low < values.len() {
			var $counts = List.repeat(0.U64, $high - $low + 1)
			for v in values {
				at = v - $low
				$counts = $counts.set(at, ($counts.get(at) ?? crash "missing position") + 1) ?? []
			}
			var $out = List.with_capacity(values.len())
			for i in 0..<$counts.len() {
				for _ in 0..<($counts.get(i) ?? crash "missing count") {
					$out = $out.append(i + $low)
				}
			}
			return $out
		}
		LayeredOrder.sort_by(values, |a, b| a < b)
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

	# Once the order is final, all layers can share its backing list.
	unflatten : Shape, List(U64) -> List(List(U64))
	unflatten = |shape, flat| {
		var $layers = List.with_capacity(shape.starts.len() - 1)
		var $start = 0.U64
		for end in shape.starts.drop_first(1) {
			$layers = $layers.append(flat.sublist({ start: $start, len: end - $start }))
			$start = end
		}
		$layers
	}

	# Each mask records one edge per lower position. Two masks cover
	# ordinary grids. Count further edges to a single hub separately,
	# as when a real node shares a layer with many split edges.
	# Query a snapshot per source so siblings never cross. If another
	# hub needs a third edge, recount the gap with the Fenwick tree.
	narrow_crossings : Order,
	{
		shape : Shape,
		outgoing : LayeredRank.Adjacency,
		edges : List({ from : U64, to : U64 }),
		start : U64,
		end : U64,
		lower : U64,
	} -> [Count(U64), MultipleHubs]
	narrow_crossings = |current, { shape, outgoing, edges, start, end, lower }| {
		var $seen = 0.U64
		var $twice = 0.U64
		var $hub = 0.U64
		var $extra = 0.U64
		var $total = 0.U64
		for k in start..<end {
			u = current.flat.get(k) ?? 0
			first = outgoing.offsets.get(u) ?? 0
			stop = outgoing.offsets.get(u + 1) ?? first
			seen = $seen
			twice = $twice
			hub = $hub
			extra = $extra
			for slot in first..<stop {
				e = outgoing.items.get(slot) ?? crash "missing adjacent edge"
				to = (edges.get(e) ?? crash "missing edge").to
				if (shape.layer_of.get(to) ?? 0) == lower {
					b = current.pos.get(to) ?? 0
					# Shift by b and then one to handle bit 63.
					$total = $total + seen.shr_zf_wrap(b.to_u8_wrap()).shr_zf_wrap(1).count_one_bits().to_u64()
					if twice != 0 {
						$total = $total + twice.shr_zf_wrap(b.to_u8_wrap()).shr_zf_wrap(1).count_one_bits().to_u64()
					}
					if b < hub {
						$total = $total + extra
					}
					bit = (1.U64).shl_wrap(b.to_u8_wrap())
					if $seen.bitwise_and(bit) == 0 {
						$seen = $seen.bitwise_or(bit)
					} else if $twice.bitwise_and(bit) == 0 {
						$twice = $twice.bitwise_or(bit)
					} else {
						if $extra != 0 and $hub != b {
							return MultipleHubs
						}
						$hub = b
						$extra = $extra + 1
					}
				}
			}
		}
		Count($total)
	}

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
		if lower_count <= 64 {
			match LayeredOrder.narrow_crossings(current, { shape, outgoing, edges, start, end, lower: i + 1 }) {
				Count(count) => return count
				MultipleHubs => {}
			}
		}
		# Fenwick tree over lower positions of edges already seen from
		# strictly earlier upper positions.
		var $tree = PrefixCounts.create(lower_count)
		var $seen = 0
		var $total = 0
		for k in start..<end {
			u = current.flat.get(k) ?? 0
			first = outgoing.offsets.get(u) ?? 0
			stop = outgoing.offsets.get(u + 1) ?? first
			# Query every edge of this source before adding any of them.
			# Read offsets directly to avoid slicing for each source.
			for slot in first..<stop {
				e = outgoing.items.get(slot) ?? crash "missing adjacent edge"
				to = (edges.get(e) ?? crash "missing adjacent edge").to
				if (shape.layer_of.get(to) ?? 0) == i + 1 {
					b = current.pos.get(to) ?? 0
					$total = $total + $seen - PrefixCounts.before($tree, b + 1).to_u64_wrap()
				}
			}
			for slot in first..<stop {
				e = outgoing.items.get(slot) ?? crash "missing adjacent edge"
				to = (edges.get(e) ?? crash "missing adjacent edge").to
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
			var $total = 0.U64
			for i in 0..<(layer_count - 1) {
				$total = $total + LayeredOrder.gap_crossings(shape, current, outgoing, edges, i)
			}
			$total
		}
	}

	## Total crossings of a complete ordering.
	total_crossings : List(List(U64)), List({ from : U64, to : U64 }) -> U64
	total_crossings = |layers, edges| {
		start = LayeredOrder.flatten(layers, edges)
		LayeredOrder.total_flat(start.shape, start.order, LayeredRank.adjacency(start.shape.size, edges, True), edges)
	}

	# Double the median to keep half-integer keys exact.
	median_key : Positions, U64 -> U64
	median_key = |positions, fallback| match positions {
		One(f) => 2 * f
		Pair(x, y) => x + y
		Mask(bits) => {
			# Remove positions below the lower median. The next
			# one or two set bits determine the doubled key.
			var $rest = bits
			count = bits.count_one_bits().to_u64()
			for _ in 0..<((count - 1) // 2) {
				$rest = $rest.bitwise_and($rest - 1)
			}
			low = $rest.count_trailing_zero_bits().to_u64()
			if count % 2 == 0 {
				low + $rest.bitwise_and($rest - 1).count_trailing_zero_bits().to_u64()
			} else {
				2 * low
			}
		}
		Many([]) => 2 * fallback
		Many([a, b]) => a + b
		Many(values) => {
			sorted = LayeredOrder.sort_values(values)
			n = sorted.len()
			(sorted.get((n - 1) // 2) ?? 0) + (sorted.get(n // 2) ?? 0)
		}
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
		# Reuse one entry per node in the widest layer. A position in
		# either adjacent layer is less than width, so its doubled
		# median fits the table of bucket heads.
		var $width = 0.U64
		if method == Median {
			for layer in 0..<layer_count {
				$width = $width.max((shape.starts.get(layer + 1) ?? 0) - (shape.starts.get(layer) ?? 0))
			}
		}
		width = $width
		var $heads = List.repeat(width, 2 * width)
		var $links = List.repeat({ node: 0.U64, next: width }, width)
		for step in 1..<layer_count {
			i = if (direction == Down) step else (layer_count - 1 - step)
			j = if (direction == Down) (i - 1) else (i + 1)
			start = shape.starts.get(i) ?? 0
			end = shape.starts.get(i + 1) ?? start
			if end - start >= 2 {
				if method == Median {
					var $limit = 0.U64
					for k in (shape.starts.get(j) ?? 0)..<(shape.starts.get(j + 1) ?? 0) {
						$limit = $limit.max($flat.get(k) ?? 0)
					}
					# Prepend nodes in reverse order, so each bucket is stable.
					var $largest = 0.U64
					var $at = end
					while $at > start {
						$at = $at - 1
						v = $flat.get($at) ?? 0
						neighbors = LayeredOrder.positions_in(shape, $pos, adjacency, edges, v, j, direction == Down, Some($limit))
						key = LayeredOrder.median_key(neighbors, $at - start)
						$largest = $largest.max(key)
						$links = $links.set($at - start, { node: v, next: $heads.get(key) ?? width }) ?? []
						$heads = $heads.set(key, $at - start) ?? []
					}
					# Each link names a distinct original slot. Only moved
					# entries need new flat and inverse positions.
					var $p = 0.U64
					for key in 0..<($largest + 1) {
						var $entry = $heads.get(key) ?? width
						if $entry != width {
							$heads = $heads.set(key, width) ?? []
							while $entry != width {
								link = $links.get($entry) ?? crash "missing bucket member"
								if $entry != $p {
									$flat = $flat.set(start + $p, link.node) ?? []
									$pos = $pos.set(link.node, $p) ?? []
								}
								$entry = link.next
								$p = $p + 1
							}
						}
					}
				} else {
					var $ordered = True
					var $keys = List.with_capacity(end - start)
					var $last = 0.F64
					for k in start..<end {
						v = $flat.get(k) ?? 0
						neighbors = LayeredOrder.positions_in(shape, $pos, adjacency, edges, v, j, direction == Down, None)
						key = match neighbors {
							One(f) => f.to_f64()
							Pair(x, y) => (x.to_f64() + y.to_f64()) / 2
							Mask(bits) => {
								var $sum = 0.U64
								var $rest = bits
								while $rest != 0 {
									$sum = $sum + $rest.count_trailing_zero_bits().to_u64()
									$rest = $rest.bitwise_and($rest - 1)
								}
								$sum.to_f64() / bits.count_one_bits().to_u64().to_f64()
							}
							Many([]) => (k - start).to_f64()
							Many(values) => values.fold(0.F64, |sum, at| sum + at.to_f64()) / values.len().to_f64()
						}
						$ordered = $ordered and $last <= key
						$last = key
						$keys = $keys.append(key)
					}
					if !$ordered {
						keys = $keys
						moved = LayeredOrder.sort_by(LayeredOrder.indices(keys.len()), |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0))
						nodes = moved.map(|p| $flat.get(start + p) ?? 0)
						for p in 0..<nodes.len() {
							v = nodes.get(p) ?? 0
							$flat = $flat.set(start + p, v) ?? []
							$pos = $pos.set(v, p) ?? []
						}
					}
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

	## Keep one or two positions inline, including repeated neighbors.
	## Larger sets of distinct positions in the first 64 slots fit one
	## word. Otherwise retain the entire list, including duplicates.
	Positions : [One(U64), Pair(U64, U64), Mask(U64), Many(List(U64))]
	positions_in : Shape, List(U64), LayeredRank.Adjacency, List({ from : U64, to : U64 }), U64, U64, Bool, [Some(U64), None] -> Positions
	positions_in = |shape, pos, adjacency, edges, v, j, use_from, median_limit| {
		first_edge = adjacency.offsets.get(v) ?? 0
		stop = adjacency.offsets.get(v + 1) ?? first_edge
		if stop - first_edge <= 2 {
			# Two neighbors are common in grids. Both positions
			# fit inline even in a wide layer or on parallel edges.
			position = |slot| {
				e = adjacency.items.get(slot) ?? crash "missing neighbor edge"
				edge = edges.get(e) ?? crash "missing neighbor edge"
				u = if (use_from) edge.from else edge.to
				if (shape.layer_of.get(u) ?? 0) == j {
					Some(pos.get(u) ?? 0)
				} else {
					match median_limit {
						Some(limit) if u <= limit => Some(0)
						_ => None
					}
				}
			}
			if stop == first_edge {
				return Many([])
			}
			if stop == first_edge + 1 {
				return match position(first_edge) {
					Some(x) => One(x)
					None => Many([])
				}
			}
			return match (position(first_edge), position(first_edge + 1)) {
				(Some(x), Some(y)) => Pair(x, y)
				(Some(x), None) | (None, Some(x)) => One(x)
				(None, None) => Many([])
			}
		}
		var $mask = 0.U64
		var $values = []
		for slot in first_edge..<stop {
			e = adjacency.items.get(slot) ?? crash "missing neighbor edge"
			edge = edges.get(e) ?? crash "missing neighbor edge"
			u = if (use_from) edge.from else edge.to
			adjacent_layer = (shape.layer_of.get(u) ?? 0) == j
			if adjacent_layer or match median_limit {
				None => False
				Some(limit) => u <= limit
			} {
				at = if (adjacent_layer) (pos.get(u) ?? 0) else 0
				bit = (1.U64).shl_wrap(at.to_u8_wrap())
				if $values.is_empty() and at < 64 and $mask.bitwise_and(bit) == 0 {
					$mask = $mask.bitwise_or(bit)
				} else {
					if $values.is_empty() {
						# Decode the prefix once, preserving its multiplicities.
						# Its sum is at most 0 + ... + 63 and stays exact
						# in any order in the average sweep.
						$values = List.with_capacity(stop - first_edge)
						while $mask != 0 {
							$values = $values.append($mask.count_trailing_zero_bits().to_u64())
							$mask = $mask.bitwise_and($mask - 1)
						}
					}
					$values = $values.append(at)
				}
			}
		}
		if $mask == 0 {
			Many($values)
		} else {
			Mask($mask)
		}
	}

	sorted_neighbors : Positions -> Positions
	sorted_neighbors = |positions| match positions {
		One(_) | Pair(_, _) => positions
		Mask(_) => positions
		Many(values) => Many(LayeredOrder.sort_values(values))
	}

	# Strict comparisons exclude the key itself, including at bit 63.
	around_mask : U64, U64 -> { before : U64, after : U64 }
	around_mask = |bits, key| {
		if key >= 64 {
			{ before: bits.count_one_bits().to_u64(), after: 0 }
		} else {
			less = (1.U64).shl_wrap(key.to_u8_wrap()) - 1
			{ before: bits.bitwise_and(less).count_one_bits().to_u64(), after: bits.shr_zf_wrap(key.to_u8_wrap()).shr_zf_wrap(1).count_one_bits().to_u64() }
		}
	}

	mask_pairs : U64, [Mask(U64), Many(List(U64))] -> { before : U64, after : U64 }
	mask_pairs = |bits, other| {
		var $before = 0.U64
		var $after = 0.U64
		var $rest = bits
		while $rest != 0 {
			bit = $rest.count_trailing_zero_bits().to_u64()
			pairs = match other {
				Mask(mask) => LayeredOrder.around_mask(mask, bit)
				Many(xs) => LayeredOrder.count_around(xs, bit)
			}
			$before = $before + pairs.before
			$after = $after + pairs.after
			$rest = $rest.bitwise_and($rest - 1)
		}
		{ before: $before, after: $after }
	}

	around : Positions, U64 -> { before : U64, after : U64 }
	around = |positions, key| match positions {
		One(y) => { before: if (key > y) 1 else 0, after: if (key < y) 1 else 0 }
		Pair(x, y) => {
			before: (if (key > x) 1 else 0) + (if (key > y) 1 else 0),
			after: (if (key < x) 1 else 0) + (if (key < y) 1 else 0),
		}
		Mask(bits) => LayeredOrder.around_mask(bits, key)
		Many(xs) => LayeredOrder.count_around(xs, key)
	}

	two_around : Positions, U64, U64 -> { before : U64, after : U64 }
	two_around = |positions, x, y| {
		left = LayeredOrder.around(positions, x)
		right = LayeredOrder.around(positions, y)
		{ before: left.before + right.before, after: left.after + right.after }
	}

	changes : Positions, Positions -> { before : U64, after : U64 }
	changes = |a, b| match (a, b) {
		(One(x), One(y)) => { before: if (x > y) 1 else 0, after: if (x < y) 1 else 0 }
		(One(x), _) => LayeredOrder.around(b, x)
		(_, One(y)) => {
			pairs = LayeredOrder.around(a, y)
			{ before: pairs.after, after: pairs.before }
		}
		(Pair(x, y), _) => LayeredOrder.two_around(b, x, y)
		(_, Pair(x, y)) => {
			pairs = LayeredOrder.two_around(a, x, y)
			{ before: pairs.after, after: pairs.before }
		}
		(Mask(xs), Mask(ys)) => LayeredOrder.mask_pairs(xs, Mask(ys))
		(Mask(xs), Many(ys)) => LayeredOrder.mask_pairs(xs, Many(ys))
		(Many(xs), Mask(ys)) => {
			pairs = LayeredOrder.mask_pairs(ys, Many(xs))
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
expect {
	top = U64.highest
	low = top - 1
	values = List.repeat([top, low], 32).join_map(|pair| pair)
	LayeredOrder.sort_values(values) == List.repeat(low, 32).concat(List.repeat(top, 32))
}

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

## Doubled medians keep ties in source order, including half positions.
expect {
	upper = LayeredOrder.indices(4)
	lower = LayeredOrder.indices(9).map(|i| i + 4)
	edges = [4.U64, 1, 4, 6, 2, 1, 6, 0, 4].map_with_index(|key, i| [{ from: key // 2, to: i + 4 }, { from: (key + 1) // 2, to: i + 4 }]).join()
	LayeredOrder.sweep_layers([upper, lower], edges, Down) == [upper, [11, 5, 9, 8, 4, 6, 12, 7, 10]]
}

## The mask and list representations agree on medians and crossing
## deltas. Equal positions never count, including at the word boundary.
expect {
	ends = (1.U64).shl_wrap(63).bitwise_or(1)
	middle = ends.bitwise_or(8)
	other = [0.U64, 3, 3, 64]
	LayeredOrder.median_key(Mask(ends), 1) == 63
		and LayeredOrder.median_key(Mask(middle), 1) == 6
		and LayeredOrder.changes(Mask(ends), Mask(middle)) == LayeredOrder.pair_order([0, 63], [0, 3, 63])
		and LayeredOrder.changes(Mask(middle), Many(other)) == LayeredOrder.pair_order([0, 3, 63], other)
		and LayeredOrder.changes(Many(other), Mask(middle)) == LayeredOrder.pair_order(other, [0, 3, 63])
		and LayeredOrder.changes(One(63), Mask(middle)) == { before: 2, after: 0 }
		and LayeredOrder.changes(Mask(middle), One(64)) == { before: 0, after: 3 }
}

## The second copy of position 63 and a position beyond the mask
## both force a list without losing earlier entries or changing ties.
expect {
	upper = LayeredOrder.indices(65)
	edges = [63.U64, 0, 63].map(|from| { from, to: 65.U64 }).concat([{ from: 63, to: 66 }, { from: 0, to: 66 }, { from: 64, to: 66 }, { from: 45, to: 67 }])
	LayeredOrder.sweep_layers([upper, [66, 65, 67]], edges, Down) == [upper, [67, 66, 65]]
}

## Bit 63 and repeated endpoints count strictly smaller targets from
## later sources. A second hub and a wider layer use the general counter.
expect {
	lower = LayeredOrder.indices(64).map(|i| i + 4)
	upper = [0.U64, 1, 2, 3]
	edges = List.repeat({ from: 0.U64, to: 67.U64 }, 3).concat([{ from: 0, to: 4 }, { from: 1, to: 67 }, { from: 1, to: 4 }, { from: 2, to: 5 }])
	LayeredOrder.total_crossings([upper, lower], edges) == 7
		and LayeredOrder.total_crossings([upper, lower], edges.append({ from: 3, to: 4 })) == 12
		and LayeredOrder.total_crossings([upper, lower.append(68)], edges) == 7
}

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

## Paired neighbors retain both copies of a parallel edge, on either
## side of a swap and beyond the first 64 positions of a wide layer.
expect {
	samples : List({ values : List(U64), positions : LayeredOrder.Positions })
	samples = [
		{ values: [], positions: Many([]) },
		{ values: [64], positions: One(64) },
		{ values: [0, 63], positions: Mask(9223372036854775809) },
		{ values: [63, 64], positions: Pair(64, 63) },
		{ values: [71, 71], positions: Pair(71, 71) },
		{ values: [0, 64, 64, 71, 72], positions: Many([0, 64, 64, 71, 72]) },
	]
	samples.all(|a| samples.all(|b| LayeredOrder.changes(a.positions, b.positions) == LayeredOrder.pair_order(a.values, b.values))) and LayeredOrder.median_key(Pair(71, 71), 5) == 142
}
