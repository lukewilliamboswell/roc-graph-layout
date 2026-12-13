## Exact minimum-span ranking on directed rectangular grids with a
## common positive edge weight. Return the least optimal ranks if
## the boundary paths also certify the cost of any shortcuts.
LayeredGrid :: {}.{
	Edge : { from : U64, to : U64 }
	Grid : { width : U64, order : List(U64), spans : List(U64) }

	rank : { n : U64, edges : List(Edge), weights : List(F64), spans : List(U64) } -> [Ranked(List(U64)), Unproven]
	rank = |{ n, edges, weights, spans }| {
		m = edges.len()
		# Limit the reduction to three incoming and three outgoing
		# edges at each vertex. Every w by h rectangle needs positive
		# supply at w+h-3 boundary vertices and at least two units at
		# its source. Even summed across components, 3n-m missing
		# incoming slots must cover at least 2 sqrt(n)-2 units.
		if n < 4 or m < n or m >= 3 * n or spans.is_empty() {
			return Unproven
		}
		capacity = (3 * n - m + 2).to_u128()
		if capacity * capacity < 4 * n.to_u128() {
			return Unproven
		}
		unit = weights.first() ?? 1
		if unit <= 0 or (weights.len() < m and unit != 1) or !weights.all(|w| w == unit) {
			return Unproven
		}
		{ nodes, augmented } = match LayeredGrid.neighbours({ n, edges, levels: [] }) {
			Indexed(table) => { nodes: table, augmented: False }
			Shortcuts(table, other) => {
				levels = LayeredGrid.depths({ table, other, edges })
				if levels.is_empty() {
					return Unproven
				}
				match LayeredGrid.neighbours({ n, edges, levels }) {
					Indexed(core) => { nodes: core, augmented: True }
					_ => return Unproven
				}
			}
			Invalid => return Unproven
		}
		grids = LayeredGrid.rectangles({ nodes, edges, spans })
		if grids.is_empty() or (augmented and !LayeredGrid.is_certified({ n, grids, edges })) {
			return Unproven
		}
		var $ranks = List.repeat(0.U64, n)
		for grid in grids {
			match LayeredGrid.minimum(grid) {
				Unproven => return Unproven
				Ranked(levels) => {
					for v in 0..<grid.order.len() {
						index = grid.order.get(v) ?? crash "missing grid index"
						$ranks = $ranks.set(index, levels.get(v) ?? crash "missing grid rank") ?? []
					}
				}
			}
		}
		# The lower bound ignores extra constraints. It certifies the
		# original graph only when every one of them holds.
		if augmented {
			for i in 0..<m {
				e = edges.get(i) ?? crash "missing grid edge"
				a = $ranks.get(e.from) ?? crash "missing source rank"
				b = $ranks.get(e.to) ?? crash "missing target rank"
				if b < a or b - a < (spans.get(i) ?? 1) {
					return Unproven
				}
			}
		}
		Ranked($ranks)
	}

	# With unit edge lengths, the longest-path depth increases by
	# one per row or column step. Skipping more than one level
	# identifies a shortcut without depending on the input order.
	depths : { table : List(Node), other : List(U64), edges : List(Edge) } -> List(U64)
	depths = |{ table, other, edges }| {
		n = table.len()
		end = edges.len()
		target = |i| (edges.get(i) ?? { from: n, to: n }).to
		first = |i| if i < end and (table.get(target(i)) ?? { a: end, b: end, parents: 0 }).parents == 1 {
			1.U64
		} else 0
		var $queue = List.with_capacity(n)
		for i in 0..<n {
			node = table.get(i) ?? crash "missing grid vertex"
			if node.parents == 0 {
				# Each source must have exactly two neighbours at
				# depth one. Both must have a single incoming edge.
				if first(node.a) + first(node.b) + first(other.get(i) ?? end) != 2 {
					return []
				}
				$queue = $queue.append(i)
			}
		}
		# (w-2)(h-2) >= 0 gives at least (3wh-4)/2 core edges
		# per rectangle. At least one shortcut makes this strict.
		if 2 * end + 4 * $queue.len() <= 3 * n {
			return []
		}
		var $depth = List.repeat(0.U64, n)
		var $pending = table.map(|v| v.parents)
		var $at = 0.U64
		while $at < $queue.len() {
			v = $queue.get($at) ?? crash "missing queued vertex"
			$at = $at + 1
			next = ($depth.get(v) ?? 0) + 1
			node = table.get(v) ?? crash "missing grid vertex"
			for slot in 0..<3.U64 {
				edge = if (slot == 0) node.a else if (slot == 1) node.b else other.get(v) ?? end
				if edge == end {
					break
				}
				to = target(edge)
				$depth = $depth.set(to, next.max($depth.get(to) ?? 0)) ?? []
				parents = ($pending.get(to) ?? 0) - 1
				$pending = $pending.set(to, parents) ?? []
				if parents == 0 {
					$queue = $queue.append(to)
				}
			}
		}
		if ($queue.len() == n) $depth else []
	}

	Node : { parents : U64, a : U64, b : U64 }

	# First index the whole graph. A third outgoing slot costs
	# nothing on an ordinary grid. If a degree exceeds two, use
	# the levels from that index to keep only single-step edges
	# on the next pass. Those must form complete rectangles.
	neighbours : { n : U64, edges : List(Edge), levels : List(U64) } -> [Indexed(List(Node)), Shortcuts(List(Node), List(U64)), Invalid]
	neighbours = |{ n, edges, levels }| {
		end = edges.len()
		var $nodes = List.repeat({ parents: 0.U64, a: end, b: end }, n)
		var $other = []
		for i in 0..<end {
			edge = edges.get(i) ?? crash "missing grid edge"
			if edge.from >= n or edge.to >= n or edge.from == edge.to {
				return Invalid
			}
			if levels.is_empty() or levels.get(edge.to) == Ok((levels.get(edge.from) ?? 0) + 1) {
				src = $nodes.get(edge.from) ?? crash "missing grid source"
				dst = $nodes.get(edge.to) ?? crash "missing grid target"
				if src.b != end or dst.parents >= 2 {
					if !levels.is_empty() or end == n or dst.parents == 3 {
						return Invalid
					}
					if $other.is_empty() {
						$other = List.repeat(end, n)
					}
					if src.b != end {
						if $other.get(edge.from) != Ok(end) {
							return Invalid
						}
						$other = $other.set(edge.from, src.b) ?? []
					}
				}
				$nodes = $nodes.set(edge.from, { parents: src.parents, a: i, b: src.a }) ?? []
				$nodes = $nodes.set(edge.to, { ..dst, parents: dst.parents + 1 }) ?? []
			}
		}
		if ($other.is_empty()) Indexed($nodes) else Shortcuts($nodes, $other)
	}

	# Recover each rectangle regardless of vertex or edge order.
	# The two sides leaving its source have one incoming edge per
	# vertex. Follow one side, then each vertex's non-row successor
	# must give the corresponding vertex of the next row. Check
	# that every unit step is accounted for and every vertex occurs once.
	rectangles : { nodes : List(Node), edges : List(Edge), spans : List(U64) } -> List(Grid)
	rectangles = |{ nodes, edges, spans }| {
		n = nodes.len()
		end = edges.len()
		target = |i| (edges.get(i) ?? { from: n, to: n }).to
		parents = |v| (nodes.get(v) ?? { parents: 0, a: end, b: end }).parents
		# A vertex with one parent can belong to just one side,
		# so measuring all sides takes linear work in total.
		along = |v| {
			node = nodes.get(v) ?? crash "missing boundary"
			if (parents(target(node.a)) == 1) target(node.a) else target(node.b)
		}
		side = |start| {
			var $length = 1.U64
			var $v = start
			while $length < n and parents($v) == 1 {
				$length = $length + 1
				$v = along($v)
			}
			$length
		}
		var $seen = List.repeat(False, n)
		var $remaining = n
		var $grids = []
		for root in 0..<n {
			if parents(root) == 0 {
				source = nodes.get(root) ?? crash "missing root"
				if source.b == end or parents(target(source.a)) != 1 or parents(target(source.b)) != 1 {
					return []
				}
				# Transposing a rectangle preserves the least optimum.
				first = target(source.a).min(target(source.b))
				width = side(first)
				height = side(target(source.a).max(target(source.b)))
				if width < 2 or height < 2 or height > $remaining // width {
					return []
				}
				size = width * height
				$remaining = $remaining - size
				var $order = List.with_capacity(size).append(root)
				var $next = first
				for _ in 1..<width {
					$order = $order.append($next)
					$next = along($next)
				}
				# Horizontal edges precede vertical ones, each in
				# row-major order. The row checks prove the bounds.
				down = size - height
				var $spans = List.repeat(0.U64, down + size - width)
				for y in 0..<height {
					for x in 0..<width {
						pos = y * width + x
						v = $order.get(pos) ?? crash "incomplete grid row"
						if $seen.get(v) != Ok(False) {
							return []
						}
						$seen = $seen.set(v, True) ?? []
						node = nodes.get(v) ?? crash "missing vertex"
						var $south = node.a
						if x + 1 < width {
							east = $order.get(pos + 1) ?? crash "missing east neighbour"
							edge = if target(node.a) == east {
								$south = node.b
								node.a
							} else if target(node.b) == east {
								node.b
							} else {
								return []
							}
							$spans = $spans.set(pos - y, spans.get(edge) ?? 1) ?? []
						} else if node.b != end {
							return []
						}
						if ($south != end) != (y + 1 < height) {
							return []
						}
						if $south != end {
							$order = $order.append(target($south))
							$spans = $spans.set(down + pos, spans.get($south) ?? 1) ?? []
						}
					}
				}
				$grids = $grids.append({ width, order: $order, spans: $spans })
			}
		}
		if ($remaining == 0) $grids else []
	}

	# A vertex contributes (outdegree - indegree) units of supply.
	# Decompose that supply into positive multiples of the same
	# tight boundary paths used by the plain grid. Summing path
	# lengths with those multiplicities gives exactly the objective
	# including every shortcut. Each optimum must still make every
	# paired path tight, so the least optimum stays the same.
	is_certified : { n : U64, grids : List(Grid), edges : List(Edge) } -> Bool
	is_certified = |{ n, grids, edges }| {
		var $supply = List.repeat(0.I64, n)
		for e in edges {
			$supply = $supply.set(e.from, ($supply.get(e.from) ?? 0) + 1) ?? []
			$supply = $supply.set(e.to, ($supply.get(e.to) ?? 0) - 1) ?? []
		}
		for grid in grids {
			width = grid.width
			size = grid.order.len()
			height = size // width
			node = |i| grid.order.get(i) ?? crash "missing boundary vertex"
			root = node(0)
			sink = node(size - 1)
			# The outermost pairs each join a vertex to itself.
			# Other pairs have a unique start or end, except paths
			# from the first corner to the last. These take the
			# residual supply once all other amounts are known.
			var $corners = False
			for i in 1..<(width + height - 1) {
				a = node(if (i < width) width - 1 - i else (i - width) * width)
				b = node(if (i < height) (i + 1) * width - 1 else size - 1 - (i - height))
				if a == root and b == sink {
					$corners = True
				} else {
					count = if (a == root) 0 - ($supply.get(b) ?? 0) else $supply.get(a) ?? 0
					if count <= 0 {
						return False
					}
					$supply = $supply.set(a, ($supply.get(a) ?? 0) - count) ?? []
					$supply = $supply.set(b, ($supply.get(b) ?? 0) + count) ?? []
				}
			}
			if $corners {
				rest = $supply.get(root) ?? 0
				if rest <= 0 or ($supply.get(sink) ?? 0) + rest != 0 {
					return False
				}
				$supply = $supply.set(root, 0) ?? []
				$supply = $supply.set(sink, 0) ?? []
			}
		}
		$supply.all(|v| v == 0)
	}

	# In a complete grid with one weight, interior coefficients cancel.
	# Pair the starts on the upper and left sides with the ends on the
	# right and lower sides, walking both from top right to bottom left.
	# Count top left and bottom right twice, once for each incident
	# side. Summing the longest distances d(A,B) between paired starts
	# and ends gives a lower bound. Equality makes every pair tight.
	#
	# Walk the starts outwards from the top left at zero. Moving
	# from P to A, tightness at A's end B forces the increase to be
	# at least d(P,B) - d(A,B), which covers the span from P to A.
	# Use exactly this increase and take longest paths to interiors.
	# This is the pointwise least solution if it attains the bound.
	#
	# Negated boundary distances have the Monge property. Paths
	# between out-of-order pairs intersect and can exchange tails.
	# Thus A's advantage over P cannot decrease for ends farther
	# toward A's side. At B the two starts tie by construction, so
	# no other start gives a larger rank there. Check every pair
	# for equality before accepting the result.
	minimum : Grid -> [Ranked(List(U64)), Unproven]
	minimum = |{ width, order, spans }| {
		height = order.len() // width
		n = width * height
		down = n - height
		# A paired path moves at most twice the shorter dimension.
		# Accumulating boundary increases and then extending one path
		# uses at most 4n spans, even for a very narrow rectangle.
		limit = U64.highest // (4 * n)
		if spans.any(|span| span > limit) {
			return Unproven
		}
		lengths = LayeredGrid.distances({ width, height, spans })
		length = |i| lengths.get(i) ?? crash "missing boundary distance"
		var $levels = List.with_capacity(n).append(0.U64)
		for x in 1..<width {
			i = 2 * (width - 1 - x)
			$levels = $levels.append(($levels.last() ?? 0) + length(i + 1) - length(i))
		}
		for y in 1..<height {
			i = 2 * (width + y)
			$levels = $levels.append(($levels.get(y * width - width) ?? 0) + length(i - 1) - length(i))
			for x in 1..<width {
				v = y * width + x
				left = ($levels.last() ?? 0) + (spans.get(v - y - 1) ?? 1)
				above = ($levels.get(v - width) ?? 0) + (spans.get(down + v - width) ?? 1)
				$levels = $levels.append(left.max(above))
			}
		}
		levels = $levels
		for i in 0..<(width + height) {
			source = if (i < width) width - 1 - i else (i - width) * width
			target = if (i < height) (i + 1) * width - 1 else n - 1 - (i - height)
			if levels.get(target) != Ok((levels.get(source) ?? 0) + length(2 * i)) {
				return Unproven
			}
		}
		Ranked(levels)
	}

	# Even slots hold distances for paired endpoints. Odd slots start
	# one boundary vertex closer to the top-left corner. Ordered
	# paths can share vertices but need never cross. At a crossing,
	# replacing the excursion by the equal or longer segment on the
	# separating path restores order. Find a middle path, then limit
	# subsequent searches to the two strips on its sides.
	# At each depth the strips cover the grid once except where
	# their boundaries coincide. Paired paths take width*(height-1)
	# vertical and height*(width-1) horizontal steps in total.
	# Adjacent queries add at most one step per path. Thus even
	# counting shared boundaries gives O(n log(width+height)) work,
	# and the retained paths and all scratch tables use O(n) space.
	distances : { width : U64, height : U64, spans : List(U64) } -> List(U64)
	distances = |{ width, height, spans }| {
		n = width * height
		down = n - height
		count = 2 * (width + height) - 1
		var $lengths = List.repeat(0.U64, count)
		var $row = List.repeat(0.U64, width)
		var $up = List.repeat(False, n)
		var $trace = List.with_capacity(3 * n)
		var $work = [{ start: 0.U64, end: count, east: { base: 0.U64, end: 0.U64 }, west: { base: 0.U64, start: height } }]
		while !$work.is_empty() {
			{ start, end, east, west } = $work.last() ?? crash "missing grid strip"
			$work = $work.drop_last(1)
			i = (start + end) // 2
			source = if (i < 2 * (width - 1)) (i + 1) // 2 else i // 2
			target = if (i < 2 * (width - 1)) i // 2 else (i + 1) // 2
			x0 = if (source < width) width - 1 - source else 0
			y0 = if (source < width) 0 else source - width
			x1 = if (target < height) width - 1 else width - 1 - (target - height)
			y1 = if (target < height) target else height - 1
			var $previous = 0.U64
			for y in y0..=y1 {
				first = if y >= west.start {
					x0.max(($trace.get(west.base - y) ?? crash "west path").low)
				} else x0
				last = if y < east.end {
					x1.min(($trace.get(east.base - y) ?? crash "east path").high)
				} else x1
				var $distance = 0.U64
				for x in first..=last {
					v = y * width + x
					left = if (x == first) 0 else $distance + (spans.get(v - y - 1) ?? 1)
					above = if (y == y0 or x > $previous) 0 else ($row.get(x) ?? 0) + (spans.get(down + v - width) ?? 1)
					$distance = left.max(above)
					$row = $row.set(x, $distance) ?? []
					$up = $up.set(v, x == first or (x <= $previous and y > y0 and above >= left)) ?? []
				}
				$previous = last
			}
			$lengths = $lengths.set(i, $row.get(x1) ?? 0) ?? []
			if end - start > 1 {
				base = $trace.len() + y1
				var $x = x1
				for k in 0..=(y1 - y0) {
					y = y1 - k
					high = $x
					while $x > x0 and !($up.get(y * width + $x) ?? False) {
						$x = $x - 1
					}
					$trace = $trace.append({ low: $x, high })
				}
				if start < i {
					$work = $work.append({ start, end: i, east, west: { base, start: y0 } })
				}
				if i + 1 < end {
					$work = $work.append({ start: i + 1, end, east: { base, end: y1 + 1 }, west })
				}
			}
		}
		$lengths
	}

}

# Independently relax every edge from each boundary source without
# using the separators. The sum of these distances is a lower bound.
expect {
	[(2.U64, 2.U64), (2, 129), (127, 2), (8, 11), (17, 9), (14, 14)].all(
		|(width, height)| {
			n = width * height
			ids = List.repeat({}, n).map_with_index(|_, i| i)
			right = ids.keep_if(|i| i % width + 1 < width).map(|i| { from: i, to: i + 1 })
			down = ids.take_first(n - width).map(|i| { from: i, to: i + width })
			edges = right.concat(down)
			starts = ids.take_first(width).rev().concat(ids.keep_if(|i| i % width == 0))
			ends = ids.keep_if(|i| i % width + 1 == width).concat(ids.rev().take_first(width))
			spans = edges.map_with_index(|e, i| 1 + (e.to * 53 + i * i) % 37)
			levels = match LayeredGrid.rank({ n, edges, weights: [], spans }) {
				Unproven => return False
				Ranked(ranks) => ranks
			}
			if levels.len() != n or levels.first() != Ok(0) {
				return False
			}
			rank = |v| levels.get(v) ?? crash "missing vertex"
			for i in 0..<edges.len() {
				e = edges.get(i) ?? crash "missing edge"
				if rank(e.from) + (spans.get(i) ?? 1) > rank(e.to) {
					return False
				}
			}
			for i in 0..<starts.len() {
				a = starts.get(i) ?? crash "missing start"
				b = ends.get(i) ?? crash "missing end"
				var $dist = List.repeat(0.U64, n)
				for v in a..=b {
					if v % width >= a % width and v % width <= b % width {
						d = $dist.get(v) ?? 0
						if v % width < b % width {
							length = d + (spans.get(v - v // width) ?? 1)
							$dist = $dist.set(v + 1, length.max($dist.get(v + 1) ?? 0)) ?? []
						}
						if v // width < b // width {
							length = d + (spans.get(right.len() + v) ?? 1)
							$dist = $dist.set(v + width, length.max($dist.get(v + width) ?? 0)) ?? []
						}
					}
				}
				if rank(a) + ($dist.get(b) ?? 0) != rank(b) {
					return False
				}
			}
			# Reversing indices also reverses the chosen axes.
			flipped = edges.map(|e| { from: n - 1 - e.from, to: n - 1 - e.to })
			LayeredGrid.rank({ n, edges: flipped.rev(), weights: List.repeat(0.1, edges.len()), spans: spans.rev() }) == Ranked(levels.rev())
		},
	)
}

# Interleaved components use independent rank origins. Omitted
# minimum spans and weights still refer to original edge indices.
expect {
	edges = [{ from: 0.U64, to: 2.U64 }, { from: 0, to: 4 }, { from: 2, to: 6 }, { from: 4, to: 6 }]
	both = edges.concat(edges.map(|e| { from: e.from + 1, to: e.to + 1 }))
	LayeredGrid.rank({ n: 8, edges: both, weights: [1], spans: [5, 2, 4, 3, 1, 9] }) == Ranked([0, 0, 5, 1, 2, 9, 9, 10])
}

# A degree check alone cannot rule out a missing cell, a duplicated
# edge or a connection between different rows.
expect {
	ids = List.repeat({}, 16).map_with_index(|_, i| i)
	right = ids.keep_if(|i| i % 4 < 3).map(|i| { from: i, to: i + 1 })
	down = ids.take_first(12).map(|i| { from: i, to: i + 4 })
	grid = right.concat(down)
	replace = |e| grid.set(4, e) ?? crash "missing test cell"
	[
		ids.take_first(15).map(|i| { from: i, to: i + 1 }).append({ from: 0, to: 15 }),
		grid.drop_last(1),
		replace({ from: 5, to: 5 }),
		replace({ from: 5, to: 9 }),
		replace({ from: 5, to: 10 }),
		replace({ from: 6, to: 5 }),
		replace({ from: 5, to: 16 }),
		replace({ from: 5, to: 10 }).set(7, { from: 9, to: 6 }) ?? crash "missing lower cell",
	].all(|edges| LayeredGrid.rank({ n: 16, edges, weights: [], spans: [2] }) == Unproven)
		and LayeredGrid.rank({ n: 16, edges: grid, weights: [0.5], spans: [2] }) == Unproven
		and LayeredGrid.rank({ n: 16, edges: grid, weights: List.repeat(0, grid.len()), spans: [2] }) == Unproven
		and LayeredGrid.rank({ n: 16, edges: grid, weights: [], spans: [U64.highest] }) == Unproven
}

# Two long edges through the middle change the cost by exactly
# the corner-to-corner span. A single one leaves an unmatched
# demand at the middle vertex. An extra constraint can also make
# a certified minimum infeasible.
expect {
	ids = List.repeat({}, 9).map_with_index(|_, i| i)
	across = ids.keep_if(|v| v % 3 < 2).map(|v| { from: v, to: v + 1 })
	down = ids.take_first(6).map(|v| { from: v, to: v + 3 })
	core = across.concat(down)
	first = { from: 0, to: 4 }
	last = { from: 4, to: 8 }
	extra = [first, last].concat(core)
	bare = LayeredGrid.rank({ n: 9, edges: core, weights: [], spans: [2] })
	bare != Unproven and LayeredGrid.rank({ n: 9, edges: extra, weights: [], spans: [1, 1, 2] }) == bare
		and LayeredGrid.rank({ n: 9, edges: extra.rev(), weights: [], spans: List.repeat(1, 11).append(2) }) == bare
		and LayeredGrid.rank({ n: 9, edges: core.append(first), weights: [], spans: [2] }) == Unproven
		and LayeredGrid.rank({ n: 9, edges: extra, weights: [], spans: [12, 1, 2] }) == Unproven
		and LayeredGrid.rank({ n: 9, edges: extra, weights: [], spans: [U64.highest, 1, 2] }) == Unproven
		and LayeredGrid.rank({ n: 9, edges: core.append({ from: 8, to: 0 }), weights: [], spans: [2] }) == Unproven
}
