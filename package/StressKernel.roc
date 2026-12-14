import Geom
import Paths
import EdgeRoutes
import RouteSort

## Shared distance tables and simultaneous stress updates. Constraints and
## component packing belong to the callers.
StressKernel :: {}.{

	# Members of each component in input order occupy [start, stop).
	# Offset holds a walk position, hub code, tree preorder index or
	# interval label index. For a general component it starts the
	# distances to all later members.
	Shape : [Path, Cycle, Hubs, Tree, Corridor, Stream, Interval, General]
	Row : { start : U64, here : U64, stop : U64, offset : U64, shape : Shape }
	# left and right locate junction rows. forward and back give the
	# number of hops to the corresponding exits along this path.
	CorridorPosition : { leader : U64, left : U64, right : U64, forward : F64, back : F64 }
	Runs : List({ fixed : Bool, stop : U64 })
	ExactTable : { runs : Runs, intervals : List(IntervalLabel), corridors : List(CorridorPosition), junction_hops : List(F64), rows : List(Row), members : List(U64), values : List(F64), sparse : Paths.Adjacency, forest : Forest, unit : F64, terms : F64 }

	## `AllPairs` represents all distances within each component.
	## Each node's update visits its component in global source order.
	##
	## `PivotRows` is the k-pivot approximation. It stores the pivots in reverse
	## selection order, one scaled BFS distance row per pivot and each
	## pivot's region size. Ties go to the earlier pivot. The
	## region size adapts the weights so each pivot stands in for the
	## nodes it covers.
	Distances : [
		AllPairs(ExactTable),
		PivotRows(PivotTable),
	]

	# Each row holds only its component. Follow the links in selection
	# order so skipping unreachable pivots preserves the sum exactly.
	PivotRow : { node : U64, values : List(F64), size : F64, next : U64 }
	PivotTable : { rows : List(PivotRow), index : List({ first : U64, slot : U64 }) }

	## Per-node pin slot: a pinned node keeps its pin through every phase.
	PinSlot : [Pin({ x : F64, y : F64 }), Free]

	## The per-hop unit distance: the mean over edges of the endpoint
	## diagonals' average, plus the gap — or the gap alone for an edgeless
	## graph, which has no pairs at graph distance anyway. The mean is
	## computed incrementally so the accumulator stays within the range of
	## the finite inputs however many edges there are, and the final sum
	## saturates at the largest finite value rather than overflowing —
	## finite accepted input must produce finite derived geometry.
	unit_length_of : List({ width : F64, height : F64 }), List({ from : U64, to : U64 }), F64 -> F64
	unit_length_of = |nodes, edges, node_gap| {
		if edges.is_empty() {
			node_gap
		} else {
			mean = edges.fold_with_index(
				0.0,
				|acc, edge, index| {
					a = EdgeRoutes.diagonal(nodes.get(edge.from) ?? { width: 0, height: 0 })
					b = EdgeRoutes.diagonal(nodes.get(edge.to) ?? { width: 0, height: 0 })
					acc + (a / 2 + b / 2 - acc) / (index + 1).to_f64()
				},
			)
			unit = mean + node_gap
			if F64.is_finite(unit) {
				unit
			} else {
				F64.highest
			}
		}
	}

	# For at most 2^64 hops each distance is between 1e-40 and
	# 1e60. With coordinates of magnitude at most 1e40,
	# a squared relative error stays below 1e201, with at most
	# 2^64 weight on each of fewer than 2^128 pairs.
	is_bounded_unit : F64 -> Bool
	is_bounded_unit = |unit| unit >= 1e-40 and unit <= 1e40

	is_bounded_coordinate : F64 -> Bool
	is_bounded_coordinate = |coord| coord.abs() <= 1e40

	# When every non-loop edge has fixed endpoints, every reachable
	# pair stays fixed. Isolated nodes can still move under projection.
	# Keep the real distances outside the bounds above since a
	# nonfinite objective can change convergence.
	fixed_pairs : List({ from : U64, to : U64 }), F64, List(PinSlot) -> Bool
	fixed_pairs = |edges, unit, pin_at| {
		if pin_at.is_empty() or !StressKernel.is_bounded_unit(unit) {
			return False
		}
		fixed = |i| match pin_at.get(i) ?? Free {
			Free => False
			Pin(p) => StressKernel.is_bounded_coordinate(p.x) and StressKernel.is_bounded_coordinate(p.y)
		}
		edges.all(|e| e.from == e.to or (fixed(e.from) and fixed(e.to)))
	}

	## No distances are needed if the objective is constant and finite.
	empty_table : ExactTable
	empty_table = { runs: [], intervals: [], corridors: [], junction_hops: [], rows: [], members: [], values: [], sparse: { offsets: [], neighbors: [] }, forest: empty_forest, unit: 0, terms: 0 }

	# A connected undirected graph with maximum degree two is a
	# path (including one isolated vertex) or a cycle. Parallel
	# edges between two vertices form a two-vertex cycle.
	Component : { shape : Shape, node : U64, hubs : U64, branches : U64, degree_sum : U64, first : U64, second : U64 }

	degree : Paths.Adjacency, U64 -> U64
	degree = |adj, i| (adj.offsets.get(i + 1) ?? 0) - (adj.offsets.get(i) ?? 0)

	classify : Paths.Adjacency, { labels : List(U64), count : U64 }, List(U64) -> List(Component)
	classify = |adj, components, ends| {
		n = components.labels.len()
		var $parts = List.repeat({ shape: Cycle, node: 0.U64, hubs: 0.U64, branches: 0.U64, degree_sum: 0.U64, first: n, second: n }, components.count)
		for i in 0..<n {
			c = components.labels.get(i) ?? crash "missing component"
			part = $parts.get(c) ?? crash "missing component summary"
			d = StressKernel.degree(adj, i)
			shape = if d > 2 or part.shape == General {
				General
			} else if d < 2 {
				Path
			} else {
				part.shape
			}
			node = if d < 2 or shape == Cycle {
				i
			} else {
				part.node
			}
			next = {
				..part,
				shape,
				node,
				branches: if d > 2 {
					part.branches + 1
				} else {
					part.branches
				},
				degree_sum: part.degree_sum + d,
			}
			if d > 1 {
				first = if part.hubs == 0 {
					i
				} else {
					part.first
				}
				$parts = $parts.set(c, { ..next, hubs: part.hubs + 1, first, second: i }) ?? []
			} else {
				$parts = $parts.set(c, next) ?? []
			}
		}
		# A connected component with n-1 edges is a tree. When only
		# one or two nodes have degree above one, every leaf is one
		# hop from its hub, and distinct hubs are neighbors.
		for c in 0..<components.count {
			part = $parts.get(c) ?? crash "missing component summary"
			count = (ends.get(c + 1) ?? 0) - (ends.get(c) ?? 0)
			if part.shape == General and part.degree_sum == 2 * (count - 1) {
				$parts = $parts.set(
					c,
					{
						..part,
						shape: if part.hubs <= 2 {
							Hubs
						} else {
							Tree
						},
					},
				) ?? []
			} else if part.shape == General and count >= 32 and part.degree_sum <= 8 * count {
				# Cache one distance row per junction when they occupy
				# at most a quarter of the component. Cap this at 16 to
				# keep preparation linear. Otherwise the degree bound
				# keeps each fresh search proportional to its row length.
				shape = if part.branches <= (count // 4).min(16) {
					Corridor
				} else {
					Stream
				}
				$parts = $parts.set(c, { ..part, shape }) ?? []
			}
		}
		$parts
	}

	# The low bit selects the hub and the high bit marks a leaf.
	hub_code : Paths.Adjacency, Component, U64 -> U64
	hub_code = |adj, part, i| {
		if i == part.first {
			return 0
		}
		if i == part.second {
			return 1
		}
		slot = adj.offsets.get(i) ?? crash "missing leaf slot"
		if adj.neighbors.get(slot) == Ok(part.first) {
			2
		} else {
			3
		}
	}

	# Distance one counts edges. Distance two counts pairs of
	# neighbors of one hub. Only leaves on opposite sides are
	# three hops apart. An overflowing distance contributes nothing.
	hub_terms : Paths.Adjacency, Component, F64 -> F64
	hub_terms = |adj, part, unit| {
		a = StressKernel.degree(adj, part.first).to_f64()
		b = if part.first == part.second {
			1.F64
		} else {
			StressKernel.degree(adj, part.second).to_f64()
		}
		var $sum = a + b - 1
		if F64.is_finite(2 * unit) {
			$sum = $sum + (a * (a - 1) + b * (b - 1)) / 2
		}
		if F64.is_finite(3 * unit) {
			$sum = $sum + (a - 1) * (b - 1)
		}
		$sum
	}

	walk_hops : Shape, U64, U64 -> U64
	walk_hops = |shape, count, delta| if shape == Cycle {
		delta.min(count - delta)
	} else {
		delta
	}

	# Number each tree in depth-first preorder. A subtree occupies a
	# contiguous range, so for a < b the shallowest node in (a, b]
	# is a child of the lowest common ancestor of a and b.
	Forest : { visits : List(Visit), minima : List(U64), shift : U8, blocks : U64 }
	Visit : { depth : U64, mask : U64, prefix : U64, after : U64 }
	empty_forest : Forest
	empty_forest = { visits: [], minima: [], shift: 0, blocks: 0 }

	# Within a block, mark the positions that can still answer a range
	# minimum ending here. A deeper or equally deep earlier position
	# can never win again. Each bit is added and removed at most once.
	index_forest : List(U64) -> Forest
	index_forest = |depths| {
		if depths.is_empty() {
			return empty_forest
		}
		# Round the bit length up to a power of two so that finding the
		# block of a node is a single shift on each pair query.
		shift = 8 - (63 - depths.len().count_leading_zero_bits()).count_leading_zero_bits()
		width = (1.U64).shl_wrap(shift)
		blocks = (depths.len() + width - 1) / width
		var $visits = List.with_capacity(depths.len())
		var $minima = List.with_capacity(blocks * width)
		var $mask = 0.U64
		for block in 0..<blocks {
			start = block * width
			$mask = 0
			var $low = depths.len()
			stop = (start + width).min(depths.len())
			for i in start..<stop {
				depth = depths.get(i) ?? crash "missing tree depth"
				while $mask != 0 {
					top = 63 - $mask.count_leading_zero_bits()
					if (depths.get(start + top.to_u64()) ?? 0) < depth {
						break
					}
					$mask = $mask - (1.U64).shl_wrap(top)
				}
				$mask = $mask + (1.U64).shl_wrap((i - start).to_u8_wrap())
				$low = $low.min(depth)
				$visits = $visits.append({ depth, mask: $mask, prefix: $low, after: 0 })
			}
			$minima = $minima.append($low)
			# Cross-block queries need only one visit at each endpoint.
			var $suffix = depths.len()
			var $end = stop
			while $end > start {
				$end = $end - 1
				visit = $visits.get($end) ?? crash "missing tree visit"
				$visits = $visits.set($end, { ..visit, after: $suffix }) ?? []
				$suffix = $suffix.min(visit.depth)
			}
		}
		# Store one minimum per power-of-two span of whole blocks.
		# At most width rows of ceil(n / width) entries take linear space.
		var $half = 1.U64
		while 2 * $half <= blocks {
			row = $minima.len() - blocks
			for i in 0..<blocks {
				left = $minima.get(row + i) ?? crash "missing left minimum"
				right = $minima.get(row + (i + $half).min(blocks - 1)) ?? crash "missing right minimum"
				$minima = $minima.append(left.min(right))
			}
			$half = 2 * $half
		}
		{ visits: $visits, minima: $minima, shift, blocks }
	}

	tree_hops : Forest, { a : U64, b : U64 } -> U64
	tree_hops = |forest, { a, b }| {
		start = a.min(b)
		end = a.max(b)
		x = forest.visits.get(start) ?? crash "missing tree source"
		y = forest.visits.get(end) ?? crash "missing tree destination"
		first = start.shr_zf_wrap(forest.shift)
		last = end.shr_zf_wrap(forest.shift)
		var $low = x.after.min(y.prefix)
		if first == last {
			# The earliest surviving position in (start, end] is its minimum.
			mask = y.mask.shr_zf_wrap((start - first.shl_wrap(forest.shift) + 1).to_u8_wrap())
			$low = (forest.visits.get(start + 1 + mask.count_trailing_zero_bits().to_u64()) ?? crash "missing block minimum").depth
		} else if first + 1 < last {
			# Two overlapping spans cover every whole block in between.
			level = 63 - (last - first - 1).count_leading_zero_bits()
			row = level.to_u64() * forest.blocks
			left = forest.minima.get(row + first + 1) ?? crash "missing left span"
			right = forest.minima.get(row + last - (1.U64).shl_wrap(level)) ?? crash "missing right span"
			$low = $low.min(left.min(right))
		}
		x.depth + y.depth - 2 * ($low - 1)
	}

	Workspace : { found : U64, queue : List(U64), visits : List({ source : U64, hops : F64 }) }

	workspace : Paths.Adjacency -> Workspace
	workspace = |adj| {
		n = Paths.node_count_of(adj)
		{ found: 0, queue: List.repeat(0.U64, n), visits: List.repeat({ source: n, hops: 0.F64 }, n) }
	}

	# A pass visits each source once. Use that index as the generation
	# so disconnected components never require clearing a graph-sized
	# array. Mark on enqueue so each node uses at most one queue slot.
	search : Paths.Adjacency, Workspace, U64, U64, U64 -> Workspace
	search = |adj, work, i, count, limit| {
		var $head = 0.U64
		var $tail = 1.U64
		var $queue = work.queue.set(0, i) ?? []
		var $visits = work.visits.set(i, { source: i, hops: 0 }) ?? []
		while $head < $tail and $head < limit and $tail < count {
			node = $queue.get($head) ?? crash "missing queued node"
			$head = $head + 1
			hops = ($visits.get(node) ?? crash "missing queued visit").hops + 1
			var $slot = adj.offsets.get(node) ?? 0
			stop = adj.offsets.get(node + 1) ?? 0
			while $slot < stop {
				j = adj.neighbors.get($slot) ?? crash "adjacency offset outside neighbor table"
				if ($visits.get(j) ?? crash "missing neighbor visit").source != i {
					$visits = $visits.set(j, { source: i, hops }) ?? []
					$queue = $queue.set($tail, j) ?? []
					$tail = $tail + 1
				}
				$slot = $slot + 1
			}
		}
		{ found: $tail, queue: $queue, visits: $visits }
	}

	load_row : ExactTable, Workspace, Row, U64 -> Workspace
	load_row = |data, work, row, i| {
		if row.shape == Stream {
			count = row.stop - row.start
			StressKernel.search(data.sparse, work, i, count, count)
		} else {
			work
		}
	}

	# Removing vertices of degree above two leaves disjoint paths.
	# Label each path by its first member and measure along it from
	# both exits. A path may have two exits to the same junction.
	# A dead end has only the first exit, so repeat it.
	index_corridors : Paths.Adjacency, List(U64), List(Row), U64 -> { corridors : List(CorridorPosition), junction_hops : List(F64) }
	index_corridors = |adj, members, rows, hop_count| {
		if hop_count == 0 {
			return { corridors: [], junction_hops: [] }
		}
		n = rows.len()
		var $junction_hops = List.with_capacity(hop_count)
		var $corridors = List.repeat({ leader: n, left: 0.U64, right: 0.U64, forward: 0.F64, back: 0.F64 }, n)
		var $work = StressKernel.workspace(adj)
		for i in 0..<n {
			row = rows.get(i) ?? crash "missing row"
			if row.shape == Corridor and StressKernel.degree(adj, i) > 2 {
				offset = $junction_hops.len()
				$corridors = $corridors.set(row.here, { leader: row.here, left: offset, right: offset, forward: 0, back: 0 }) ?? []
				count = row.stop - row.start
				$work = StressKernel.search(adj, $work, i, count, count)
				for k in row.start..<row.stop {
					j = members.get(k) ?? crash "missing member"
					$junction_hops = $junction_hops.append(($work.visits.get(j) ?? crash "missing junction distance").hops)
				}
			}
		}
		# Each junction is already marked. From each incident path,
		# reach a leaf or another junction without repeating an internal
		# vertex. The reused queue therefore holds at most n entries.
		# Every internal vertex has exactly one onward edge.
		var $path = $work.queue
		for i in 0..<n {
			row = rows.get(i) ?? crash "missing row"
			if row.shape == Corridor and StressKernel.degree(adj, i) > 2 {
				left = ($corridors.get(row.here) ?? crash "missing junction").left
				for slot in (adj.offsets.get(i) ?? 0)..<(adj.offsets.get(i + 1) ?? 0) {
					first = adj.neighbors.get(slot) ?? crash "missing neighbor"
					leader = (rows.get(first) ?? crash "missing first row").here
					if ($corridors.get(leader) ?? crash "missing path").leader == n {
						var $len = 0.U64
						var $prev = i
						var $v = first
						while StressKernel.degree(adj, $v) <= 2 {
							$path = $path.set($len, (rows.get($v) ?? crash "missing onward row").here) ?? []
							$len = $len + 1
							if StressKernel.degree(adj, $v) == 1 {
								break
							}
							offset = adj.offsets.get($v) ?? crash "missing offsets"
							a = adj.neighbors.get(offset) ?? crash "missing neighbor"
							next = if a != $prev {
								a
							} else {
								adj.neighbors.get(offset + 1) ?? crash "missing onward neighbor"
							}
							$prev = $v
							$v = next
						}
						end = (rows.get($v) ?? crash "missing end row").here
						right = ($corridors.get(end) ?? crash "missing end").left
						for index in 0..<$len {
							k = $path.get(index) ?? crash "missing path index"
							forward = (index + 1).to_f64()
							info = if StressKernel.degree(adj, $v) == 1 {
								{ leader, left, right: left, forward, back: forward }
							} else {
								{ leader, left, right, forward, back: ($len - index).to_f64() }
							}
							$corridors = $corridors.set(k, info) ?? []
						}
					}
				}
			}
		}
		{ corridors: $corridors, junction_hops: $junction_hops }
	}

	# A shortest path either stays on the same run or passes
	# through one of the source’s two exits. Both exit sums are
	# actual walk lengths, even when a walk returns to its start.
	corridor_hops : List(CorridorPosition), List(F64), Row, U64 -> F64
	corridor_hops = |corridors, junction_hops, row, k| {
		a = corridors.get(row.here) ?? crash "missing source corridor"
		b = corridors.get(k) ?? crash "missing target corridor"
		left = a.forward + (junction_hops.get(a.left + (k - row.start)) ?? crash "missing left")
		right = a.back + (junction_hops.get(a.right + (k - row.start)) ?? crash "missing right")
		best = left.min(right)
		if a.leader == b.leader {
			best.min((a.forward - b.forward).abs())
		} else {
			best
		}
	}

	distance : ExactTable, Workspace, Row, U64, U64 -> F64
	distance = |data, work, row, k, j| {
		if row.shape == Stream {
			return (work.visits.get(j) ?? crash "missing streamed distance").hops * data.unit
		}
		if row.shape == Corridor {
			return StressKernel.corridor_hops(data.corridors, data.junction_hops, row, k) * data.unit
		}
		if row.shape == Interval {
			a = data.intervals.get(row.offset) ?? crash "missing first label"
			b = data.intervals.get(j) ?? crash "missing second label"
			return StressKernel.interval_hops(a, b).to_f64() * data.unit
		}
		if row.shape != General {
			other = (data.rows.get(j) ?? crash "missing component position").offset
			if row.shape == Tree {
				return StressKernel.tree_hops(data.forest, { a: row.offset, b: other }).to_f64() * data.unit
			}
			if row.shape == Hubs {
				link = if row.offset % 2 == other % 2 {
					0.U64
				} else {
					1
				}
				return (row.offset / 2 + other / 2 + link).to_f64() * data.unit
			}
			delta = other.max(row.offset) - other.min(row.offset)
			StressKernel.walk_hops(row.shape, row.stop - row.start, delta).to_f64() * data.unit
		} else {
			index = if k < row.here {
				earlier = data.rows.get(j) ?? crash "missing earlier row"
				earlier.offset + (row.here - k - 1)
			} else {
				row.offset + (k - row.here - 1)
			}
			data.values.get(index) ?? crash "missing pair distance"
		}
	}

	# Count pairs within a hop limit in one tree's preorder slice.
	# Process children before parents. A branch stores at slot d how many
	# nodes are at least d levels below its root. The difference between
	# adjacent slots gives the number at exactly one depth.
	tree_terms : List(U64), U64, U64, F64 -> F64
	tree_terms = |depths, base, count, unit| {
		# One hop fits. Test the product itself to match distance rounding.
		var $limit = 1.U64
		var $hi = count
		while $limit + 1 < $hi {
			mid = ($limit + $hi) // 2
			if F64.is_finite(mid.to_f64() * unit) {
				$limit = mid
			} else {
				$hi = mid
			}
		}
		limit = $limit
		empty = { start: count, len: 0.U64 }
		var $stack = List.repeat({ depth: 0.U64, branch: empty }, count)
		var $top = 0.U64
		var $suffix = List.repeat(0.U64, count)
		var $pairs = 0.F64
		for i in 0..<count {
			at = count - 1 - i
			depth = depths.get(base + at) ?? crash "missing tree depth"
			var $merged = empty
			while $top > 0 {
				child = $stack.get($top - 1) ?? crash "missing child"
				if child.depth <= depth {
					break
				}
				$top = $top - 1
				(long, short) = if child.branch.len > $merged.len {
					(child.branch, $merged)
				} else {
					($merged, child.branch)
				}
				# Opposite branches meet through two edges at this node.
				# Count before merging so a pair never uses one child twice.
				for d in 0..<short.len.min(limit - 1) {
					here = $suffix.get(short.start + d) ?? 0
					deeper = if (d + 1 < short.len) $suffix.get(short.start + d + 1) ?? 0 else 0
					beyond = limit - 1 - d
					far = if (beyond < long.len) $suffix.get(long.start + beyond) ?? 0 else 0
					$pairs = $pairs + (here - deeper).to_f64() * (($suffix.get(long.start) ?? 0) - far).to_f64()
				}
				# Each merged slot is discarded forever. Each node adds
				# just one new slot, so all merges together take linear time.
				for d in 0..<short.len {
					sum = ($suffix.get(long.start + d) ?? 0) + ($suffix.get(short.start + d) ?? 0)
					$suffix = $suffix.set(long.start + d, sum) ?? []
				}
				$merged = long
			}
			descendants = if ($merged.len > 0) $suffix.get($merged.start) ?? 0 else 0
			distant = if ($merged.len > limit) $suffix.get($merged.start + limit) ?? 0 else 0
			$pairs = $pairs + (descendants - distant).to_f64()
			# Each child occupies its own subtree's slots. Preorder leaves
			# at least one slot before the retained child for its parent.
			start = if ($merged.len == 0) at else $merged.start - 1
			$suffix = $suffix.set(start, 1 + descendants) ?? []
			$stack = $stack.set($top, { depth, branch: { start, len: $merged.len + 1 } }) ?? []
			$top = $top + 1
		}
		$pairs
	}

	# In a proper interval order every closed neighborhood is a block.
	# BFS from an end then gives successive cliques. Within each clique
	# the previous level loses neighbors and the next level gains them,
	# so sorting by their difference recovers the order up to twins.
	interval_order : Paths.Adjacency, Workspace -> List(U64)
	interval_order = |adj, work| {
		level = |i| (work.visits.get(i) ?? crash "missing level").hops
		var $keys = List.with_capacity(work.found)
		for k in 0..<work.found {
			i = work.queue.get(k) ?? crash "missing BFS member"
			depth = level(i)
			var $key = 0.F64
			for slot in (adj.offsets.get(i) ?? 0)..<(adj.offsets.get(i + 1) ?? 0) {
				j = adj.neighbors.get(slot) ?? crash "missing neighbor"
				$key = $key + (level(j) - depth)
			}
			$keys = $keys.append($key)
		}
		order = RouteSort.by_value($keys).map(|k| work.queue.get(k) ?? crash "missing member")
		RouteSort.by_value(order.map(level)).map(|k| order.get(k) ?? crash "missing rank")
	}

	IntervalLabel : { depth : U64, post : U64 }

	# For a lower level a and higher level b, repeatedly taking the
	# first neighbor reaches the leftmost possible ancestor in a's level.
	# The difference in levels suffices iff that ancestor lies at or
	# before a. Otherwise use one more step in the clique. Postorder
	# gives exactly this comparison.
	interval_hops : IntervalLabel, IntervalLabel -> U64
	interval_hops = |a, b| {
		if a.depth == b.depth {
			return 1
		}
		if a.depth < b.depth {
			b.depth - a.depth + (if (b.post > a.post) 1 else 0)
		} else {
			a.depth - b.depth + (if (a.post > b.post) 1 else 0)
		}
	}

	# When only some lengths overflow, count finite pairs in the same
	# order. A rightmost neighbor never moves left as we advance, and
	# the same holds after any fixed number of hops.
	interval_terms : List(U64), List(IntervalLabel), F64 -> F64
	interval_terms = |order, labels, unit| {
		at = |k| labels.get(order.get(k) ?? crash "missing interval member") ?? crash "missing interval label"
		var $end = 0.U64
		var $total = 0.F64
		for k in 0..<order.len() {
			a = at(k)
			$end = $end.max(k + 1)
			while $end < order.len() and F64.is_finite(StressKernel.interval_hops(a, at($end)).to_f64() * unit) {
				$end = $end + 1
			}
			$total = $total + ($end - k - 1).to_f64()
		}
		$total.min(9007199254740992)
	}

	# Only try the compact index if the explicit pair table would take
	# more words per vertex than the adjacency list and two label words.
	index_intervals : Paths.Adjacency, List(Component), List(U64), F64 -> { parts : List(Component), intervals : List(IntervalLabel), partial_terms : F64 }
	index_intervals = |adj, parts, ends, unit| {
		n = Paths.node_count_of(adj)
		var $work = StressKernel.workspace({ offsets: [], neighbors: [] })
		var $labels = []
		var $out = parts
		var $partial_terms = 0.F64
		var $found = False
		for c in 0..<$out.len() {
			part = $out.get(c) ?? crash "missing component"
			count = (ends.get(c + 1) ?? 0) - (ends.get(c) ?? 0)
			if part.shape == General and part.degree_sum // count + 2 < (count - 1) // 2 {
				if $labels.is_empty() {
					$labels = List.repeat({ depth: 0.U64, post: 0.U64 }, n)
					$work = StressKernel.workspace(adj)
				}
				# The farthest members lie at the ends of the order.
				# On either end the outermost member has minimum degree.
				$work = StressKernel.search(adj, $work, part.first, count, count)
				var $root = $work.queue.get(count - 1) ?? crash "missing farthest vertex"
				depth = ($work.visits.get($root) ?? crash "missing distance").hops
				var $k = count
				while $k > 0 {
					$k = $k - 1
					v = $work.queue.get($k) ?? crash "missing farthest vertex"
					if ($work.visits.get(v) ?? crash "missing distance").hops != depth {
						break
					}
					if StressKernel.degree(adj, v) < StressKernel.degree(adj, $root) {
						$root = v
					}
				}
				$work = StressKernel.search(adj, $work, $root, count, count)
				order = StressKernel.interval_order(adj, $work)
				# Temporarily use post as an inverse map. All nodes in
				# order are source indices, including on a failed attempt.
				for k in 0..<count {
					i = order.get(k) ?? crash "missing interval member"
					d = ($work.visits.get(i) ?? crash "missing level").hops
					$labels = $labels.set(i, { depth: d.to_u64_wrap(), post: k }) ?? []
				}
				# Check the certificate before using it. In a connected
				# valid order every non-root has an earlier neighbor.
				# The first such neighbor is its parent, one level back.
				var $valid = True
				var $children = List.repeat(0.U64, count + 1)
				for k in 0..<count {
					i = order.get(k) ?? crash "missing member"
					var $lo = k
					var $hi = k
					for slot in (adj.offsets.get(i) ?? 0)..<(adj.offsets.get(i + 1) ?? 0) {
						j = adj.neighbors.get(slot) ?? crash "missing interval neighbor"
						pos = ($labels.get(j) ?? crash "missing neighbor rank").post
						$lo = $lo.min(pos)
						$hi = $hi.max(pos)
					}
					if $hi - $lo != StressKernel.degree(adj, i) {
						$valid = False
						break
					}
					if k > 0 {
						$children = $children.set($lo + 1, ($children.get($lo + 1) ?? 0) + 1) ?? []
					}
				}
				if $valid {
					# Parents are nondecreasing, so child ranges begin
					# immediately after the root. Traverse right to left
					# and number in reverse to obtain left-first postorder.
					$children = $children.set(0, 1) ?? []
					for k in 0..<count {
						$children = $children.set(k + 1, ($children.get(k) ?? 0) + ($children.get(k + 1) ?? 0)) ?? []
					}
					var $stack = List.repeat(0.U64, count)
					var $top = 1.U64
					for step in 0..<count {
						$top = $top - 1
						k = $stack.get($top) ?? crash "missing tree rank"
						i = order.get(k) ?? crash "missing tree member"
						item = $labels.get(i) ?? crash "missing label"
						$labels = $labels.set(i, { ..item, post: count - step - 1 }) ?? []
						for child in ($children.get(k) ?? 0)..<($children.get(k + 1) ?? 0) {
							$stack = $stack.set($top, child) ?? []
							$top = $top + 1
						}
					}
					$found = True
					if !F64.is_finite((count - 1).to_f64() * unit) and F64.is_finite(2 * unit) {
						$partial_terms = $partial_terms + StressKernel.interval_terms(order, $labels, unit)
					}
					$out = $out.set(c, { ..part, shape: Interval }) ?? []
				}
			}
		}
		{ parts: $out, intervals: if ($found) $labels else [], partial_terms: $partial_terms }
	}

	## Group members once, preserving source order within each component.
	## Rows stay indexed by source even when components are interleaved.
	exact_table : Paths.Adjacency, F64, { labels : List(U64), count : U64 } -> ExactTable
	exact_table = |raw, unit, components| {
		n = components.labels.len()
		if raw.neighbors.is_empty() or !(unit > 0 and F64.is_finite(unit)) {
			return StressKernel.empty_table
		}
		var $ends = List.repeat(0.U64, components.count + 1)
		for c in components.labels {
			$ends = $ends.set(c + 1, ($ends.get(c + 1) ?? 0) + 1) ?? []
		}
		for c in 0..<components.count {
			$ends = $ends.set(c + 1, ($ends.get(c + 1) ?? 0) + ($ends.get(c) ?? 0)) ?? []
		}
		ends = $ends
		original = StressKernel.classify(raw, components, ends)
		adj = if original.any(|part| part.shape == General or part.shape == Stream or part.shape == Corridor) {
			Paths.distinct_neighbors(raw)
		} else {
			raw
		}
		distinct = if adj.neighbors.len() == raw.neighbors.len() {
			original
		} else {
			StressKernel.classify(adj, components, ends)
		}
		{ parts, intervals, partial_terms } = StressKernel.index_intervals(adj, distinct, ends, unit)
		sparse = if parts.any(|part| part.shape == Stream) {
			adj
		} else {
			{ offsets: [], neighbors: [] }
		}
		var $count_stream = False
		var $hop_count = 0.U64
		var $cursor = List.repeat(0.U64, components.count)
		var $members = List.repeat(0.U64, n)
		var $rows = List.with_capacity(n)
		var $pairs = 0.U64
		var $trees = 0.U64
		for i in 0..<n {
			c = components.labels.get(i) ?? crash "missing component label"
			start = ends.get(c) ?? crash "missing component start"
			stop = ends.get(c + 1) ?? crash "missing component end"
			used = $cursor.get(c) ?? crash "missing component cursor"
			here = start + used
			$cursor = $cursor.set(c, used + 1) ?? []
			$members = $members.set(here, i) ?? []
			part = parts.get(c) ?? crash "missing component description"
			shape = part.shape
			offset = if shape == Interval {
				i
			} else if shape == Hubs {
				StressKernel.hub_code(adj, part, i)
			} else {
				$pairs
			}
			$rows = $rows.append({ start, here, stop, offset, shape })
			if shape == General {
				$pairs = $pairs + (stop - here - 1)
			} else if shape == Tree {
				$trees = $trees + 1
			}
		}

		# Roots and children each enter the stack once. In a tree, a
		# node's only previously visited neighbor is its parent.
		var $partial = []
		var $depths = List.with_capacity($trees)
		var $stack = List.repeat({ node: 0.U64, parent: n, depth: 0.U64 }, $trees)
		var $terms = 0.F64
		for c in 0..<components.count {
			first = parts.get(c) ?? crash "missing walk start"
			if first.shape == Tree {
				base = $depths.len()
				$stack = $stack.set(0, { node: first.node, parent: n, depth: 0 }) ?? []
				var $top = 1.U64
				while $top > 0 {
					$top = $top - 1
					entry = $stack.get($top) ?? crash "missing tree entry"
					row = $rows.get(entry.node) ?? crash "missing tree row"
					$rows = $rows.set(entry.node, { ..row, offset: $depths.len() }) ?? []
					$depths = $depths.append(entry.depth)
					start = adj.offsets.get(entry.node) ?? 0
					stop = adj.offsets.get(entry.node + 1) ?? 0
					for slot in start..<stop {
						node = adj.neighbors.get(slot) ?? crash "missing tree neighbor"
						if node != entry.parent {
							$stack = $stack.set($top, { node, parent: entry.node, depth: entry.depth + 1 }) ?? []
							$top = $top + 1
						}
					}
				}
				count = $depths.len() - base
				if F64.is_finite((count - 1).to_f64() * unit) {
					$terms = $terms + count.to_f64() * (count - 1).to_f64() / 2
				} else if !F64.is_finite(2 * unit) {
					# Only direct neighbors contribute. A tree has count - 1 edges.
					$terms = $terms + (count - 1).to_f64()
				} else {
					$partial = $partial.append({ base, count })
				}
			} else if first.shape == Stream or first.shape == Corridor or first.shape == Interval {
				count = (ends.get(c + 1) ?? 0) - (ends.get(c) ?? 0)
				if first.shape == Corridor {
					$hop_count = $hop_count + first.branches * count
				}
				if F64.is_finite((count - 1).to_f64() * unit) {
					$terms = $terms + count.to_f64() * (count - 1).to_f64() / 2
				} else if !F64.is_finite(2 * unit) {
					# Only immediate neighbors contribute.
					$terms = $terms + (first.degree_sum // 2).to_f64()
				} else if first.shape != Interval {
					$count_stream = True
				}
			} else if first.shape == Hubs {
				$terms = $terms + StressKernel.hub_terms(adj, first, unit)
			} else if first.shape != General {
				count = (ends.get(c + 1) ?? 0) - (ends.get(c) ?? 0)
				var $previous = n
				var $node = first.node
				for step in 0..<count {
					row = $rows.get($node) ?? crash "missing walk row"
					$rows = $rows.set($node, { ..row, offset: step }) ?? []
					# For each positive difference between walk positions,
					# count all pairs at that difference in one operation.
					if step > 0 {
						d = StressKernel.walk_hops(first.shape, count, step).to_f64() * unit
						if F64.is_finite(d) and d > 0 {
							$terms = $terms + (count - step).to_f64()
						}
					}
					if step + 1 < count {
						slot = adj.offsets.get($node) ?? crash "missing walk slot"
						a = adj.neighbors.get(slot) ?? crash "missing walk neighbor"
						next = if a == $previous {
							adj.neighbors.get(slot + 1) ?? crash "missing onward neighbor"
						} else {
							a
						}
						$previous = $node
						$node = next
					}
				}
			}
		}
		{ corridors, junction_hops } = StressKernel.index_corridors(adj, $members, $rows, $hop_count)
		depths = $depths
		# The previous pair traversal added one at a time. In binary64
		# those additions stop changing the total once it reaches 2^53.
		for tree in $partial {
			if $terms < 9007199254740992 {
				$terms = ($terms + StressKernel.tree_terms(depths, tree.base, tree.count, unit)).min(9007199254740992)
			}
		}
		if partial_terms > 0 {
			$terms = ($terms + partial_terms).min(9007199254740992)
		}
		forest = StressKernel.index_forest(depths)
		rows = $rows
		members = $members
		if $pairs == 0 and !$count_stream {
			return { runs: [], intervals, corridors, junction_hops, rows, members, unit, forest, sparse, values: [], terms: $terms }
		}
		bounds = Paths.hop_bounds(adj, components)
		var $work = StressKernel.workspace(adj)
		var $values = List.with_capacity($pairs)
		for i in 0..<n {
			row = rows.get(i) ?? crash "one exact distance row per node"
			count = row.stop - row.start
			count_only = (row.shape == Stream or row.shape == Corridor) and $count_stream and !F64.is_finite((count - 1).to_f64() * unit)
			if (row.shape == General or count_only) and row.here + 1 < row.stop {
				limit = Paths.search_limit(adj, { bounds, labels: components.labels, source: i })
				$work = StressKernel.search(adj, $work, i, count, limit)
				for k in (row.here + 1)..<row.stop {
					j = members.get(k) ?? crash "missing component member"
					visit = $work.visits.get(j) ?? crash "missing distance"
					d = (
						if visit.source == i {
							visit.hops
						} else if limit == 1 {
							2.F64
						} else {
							crash "component member unreachable"
						}
					) * unit
					if !count_only {
						$values = $values.append(d)
					}
					if F64.is_finite(d) and d > 0 {
						$terms = $terms + 1
					}
				}
			}
		}
		{ runs: [], intervals, corridors, junction_hops, rows, members, unit, forest, sparse, values: $values, terms: $terms }
	}

	# Reuse the list when sorting short runs. A long path may have
	# thousands of buckets with only one or two candidates each.
	pivot_order : List(U64) -> List(U64)
	pivot_order = |ids| {
		if ids.len() > 16 {
			order = RouteSort.by_value(ids.map(|id| id.to_f64()))
			return order.map(|i| ids.get(i) ?? crash "missing pivot candidate")
		}
		var $out = ids
		var $i = 1.U64
		while $i < $out.len() {
			node = $out.get($i) ?? crash "missing pivot candidate"
			var $j = $i
			while $j > 0 and ($out.get($j - 1) ?? 0) > node {
				$out = $out.set($j, $out.get($j - 1) ?? 0) ?? []
				$j = $j - 1
			}
			$out = $out.set($j, node) ?? []
			$i = $i + 1
		}
		$out
	}

	# Distances to the nearest pivot only decrease. Visit buckets of
	# candidate nodes from largest to smallest distance, with n standing
	# for unreachable. A stale candidate moves to its new bucket. Charge
	# that move to the search that reduced its distance. A pivot can
	# only move another candidate to a later bucket, so process each tie
	# once in ascending source order.
	pivot_table : Paths.Adjacency, F64, U64 -> PivotTable
	pivot_table = |adj, unit, count| {
		n = Paths.node_count_of(adj)
		var $work = StressKernel.workspace(adj)
		var $heads = List.repeat(n, n)
		var $links = List.repeat(n, n)
		var $nearest = List.repeat(n, n)
		var $region = List.repeat(count, n)
		var $location = Paths.indices_up_to(n).map(|root| { root, slot: 0.U64 })
		var $samples = List.with_capacity(count)
		var $distance = n
		var $ids = Paths.indices_up_to(n)
		while $samples.len() < count and $distance > 0 {
			if $distance < n {
				$ids = $ids.drop_last($ids.len())
				var $id = $heads.get($distance) ?? n
				while $id < n {
					$ids = $ids.append($id)
					$id = $links.get($id) ?? n
				}
				$ids = StressKernel.pivot_order($ids)
			}
			for source in $ids {
				if $samples.len() == count {
					break
				}
				hops = $nearest.get(source) ?? n
				if hops < $distance {
					# Every node is queued once per bucket and each lower
					# distance is an index into the bucket heads.
					$links = $links.set(source, $heads.get(hops) ?? n) ?? []
					$heads = $heads.set(hops, source) ?? []
				} else {
					$work = StressKernel.search(adj, $work, source, n, n)
					var $values = List.repeat(0.F64, $work.found)
					for k in 0..<$work.found {
						node = $work.queue.get(k) ?? crash "missing pivot member"
						# The first search numbers its component once. Later
						# searches visit exactly the same nodes in any order.
						location = if $distance == n {
							entry = { root: source, slot: k }
							$location = $location.set(node, entry) ?? []
							entry
						} else {
							$location.get(node) ?? crash "missing pivot slot"
						}
						d = ($work.visits.get(node) ?? crash "missing pivot distance").hops
						value = d * unit
						$values = $values.set(location.slot, value) ?? []
						old = $nearest.get(node) ?? n
						if d < old.to_f64() {
							$nearest = $nearest.set(node, d.to_u64_wrap()) ?? []
							# Select pivots in hops, but assign regions using
							# scaled distance, preserving ties and overflow.
							if F64.is_finite(value) and (old == n or value < old.to_f64() * unit) {
								$region = $region.set(node, $samples.len()) ?? []
							}
						}
					}
					$samples = $samples.append({ node: source, values: $values })
				}
			}
			$distance = $distance - 1
		}
		# Every unselected node has positive distance or is unreachable.
		# Prepending each row in reverse restores selection order.
		sizes = StressKernel.region_sizes_of($region, count)
		var $first = List.repeat(count, n)
		var $rows = List.with_capacity(count)
		for k in 0..<count {
			i = count - 1 - k
			sample = $samples.get(i) ?? crash "missing pivot"
			root = ($location.get(sample.node) ?? crash "missing pivot component").root
			size = (sizes.get(i) ?? 1).to_f64()
			$rows = $rows.append({ node: sample.node, values: sample.values, size, next: $first.get(root) ?? count })
			$first = $first.set(root, k) ?? []
		}
		first = $first
		index = $location.map(|loc| { first: first.get(loc.root) ?? count, slot: loc.slot })
		{ rows: $rows, index }
	}

	## How many nodes each pivot is closest to. Every pivot covers at least
	## itself (its own distance is zero), so no region is empty.
	region_sizes_of : List(U64), U64 -> List(U64)
	region_sizes_of = |region_of, pivot_count|
		region_of.fold(
			List.repeat(0, pivot_count),
			|acc, r|
				if r < pivot_count {
					acc.set(r, (acc.get(r) ?? 0) + 1) ?? []
				} else {
					acc
				},
		)

	## Deterministic direction for coincident points: a unit vector chosen
	## from a fixed table of the eight 45-degree directions by
	## `(i + j) mod 8`, so two nodes that land on the same point separate
	## along a direction derived from their indices — never a division by
	## the zero distance between them.
	fallback_dir : U64, U64 -> { x : F64, y : F64 }
	fallback_dir = |i, j| {
		s = 0.7071067811865476
		k = (i + j) % 8
		if k == 0 {
			{ x: 1.0, y: 0.0 }
		} else if k == 1 {
			{ x: s, y: s }
		} else if k == 2 {
			{ x: 0.0, y: 1.0 }
		} else if k == 3 {
			{ x: 0.0 - s, y: s }
		} else if k == 4 {
			{ x: 0.0 - 1.0, y: 0.0 }
		} else if k == 5 {
			{ x: 0.0 - s, y: 0.0 - s }
		} else if k == 6 {
			{ x: 0.0, y: 0.0 - 1.0 }
		} else {
			{ x: s, y: 0.0 - s }
		}
	}

	## Where the pair `(i, j)` wants node `i` to sit: `ideal` away from
	## `other` along the current direction from `other` to `at`, with the
	## coincident fallback when that direction is undefined.
	pulled_target : { x : F64, y : F64 }, { x : F64, y : F64 }, F64, U64, U64 -> { x : F64, y : F64 }
	pulled_target = |at, other, ideal, i, j| {
		dx = at.x - other.x
		dy = at.y - other.y
		dist = Geom.hypot(dx, dy)
		dir = if dist > 0 {
			{ x: dx / dist, y: dy / dist }
		} else {
			StressKernel.fallback_dir(i, j)
		}
		{ x: other.x + ideal * dir.x, y: other.y + ideal * dir.y }
	}

	Point : { x : F64, y : F64 }
	Sum : { x : F64, y : F64, weight : F64 }

	position_of : Sum, { at : Point, pin : PinSlot } -> Point
	position_of = |sum, { at, pin }| match pin {
		Pin(fixed) => fixed
		Free => if sum.weight > 0 and F64.is_finite(sum.x / sum.weight) and F64.is_finite(sum.y / sum.weight) {
			{ x: sum.x / sum.weight, y: sum.y / sum.weight }
		} else {
			at
		}
	}

	# In a fixed run the endpoints coincide and neither proposed move
	# affects the next projection. For bounded units every nonzero hop
	# distance d has a finite, nonzero square. Each such pair therefore
	# contributes exactly (0 - d)^2 / d^2 = 1 in the objective.
	with_runs : Distances, (U64 -> PinSlot) -> Distances
	with_runs = |distances, fixed_at| {
		data = match distances {
			AllPairs(table) if StressKernel.is_bounded_unit(table.unit) => table
			_ => return distances
		}
		var $runs = List.with_capacity(data.members.len())
		var $repeat = False
		var $start = 0.U64
		member = |k| data.members.get(k) ?? crash "missing run member"
		while $start < data.members.len() {
			i = member($start)
			limit = (data.rows.get(i) ?? crash "missing run row").stop
			pin = fixed_at(i)
			var $stop = $start + 1
			while $stop < limit and fixed_at(member($stop)) == pin {
				$stop = $stop + 1
			}
			if pin != Free and $stop > $start + 1 {
				$repeat = True
			}
			for _ in $start..<$stop {
				$runs = $runs.append({ fixed: pin != Free, stop: $stop })
			}
			$start = $stop
		}
		if $repeat {
			AllPairs({ ..data, runs: $runs })
		} else distances
	}

	# Adding a block of ones in one operation could round differently.
	# Below 2^53 every unit step is exact up to the next power of two.
	# Include that boundary step to round once at the new spacing.
	# At and above 2^53 one step either stays put or reaches an even
	# significand, after which further additions have no effect.
	add_ones : F64, U64 -> F64
	add_ones = |total, count| {
		var $sum = total
		var $left = count
		while $left > 0 {
			if !($sum < 9007199254740992) {
				return $sum + 1
			}
			integer = $sum.to_u64_wrap()
			if integer.to_f64() == $sum {
				return ($sum + $left.to_f64()).min(9007199254740992)
			}
			next = (1.U64).shl_wrap(64 - integer.count_leading_zero_bits())
			step = $left.min(next - integer)
			$sum = $sum + step.to_f64()
			$left = $left - step
		}
		$sum
	}

	# A free row can traverse every remaining member at once. A
	# fixed row can also skip coincident runs after a free member.
	run_at : ExactTable, List(Point), { fixed : Bool, at : Point, start : U64, stop : U64 } -> { stop : U64, skip : Bool }
	run_at = |data, positions, { fixed, at, start, stop }| {
		if !fixed {
			return { stop, skip: False }
		}
		run = data.runs.get(start) ?? crash "missing run"
		j = data.members.get(start) ?? crash "missing member"
		{ stop: run.stop, skip: run.fixed and positions.get(j) == Ok(at) }
	}

	# Visit each active pair once. When row i starts, earlier rows have
	# already contributed to i in source order. Add the later members
	# in that same order, then finish i. Only old positions affect
	# the pulls. Reuse this traversal for the convergence check so
	# both passes always accumulate the objective in the same order.
	exact_step : List(Point), { data : ExactTable, pin_at : List(PinSlot) } -> { next : List(Point), stress : F64 }
	exact_step = |positions, { data, pin_at }| StressKernel.exact_pass(positions, data, pin_at, True)

	exact_pass : List(Point), ExactTable, List(PinSlot), Bool -> { next : List(Point), stress : F64 }
	exact_pass = |positions, data, pin_at, update| {
		if data.rows.is_empty() {
			return {
				next: positions.map_with_index(
					|p, i| match pin_at.get(i) ?? Free {
						Pin(fixed) => fixed
						Free => p
					},
				),
				stress: 0,
			}
		}
		n = if (update) positions.len() else 0
		zero = { x: 0.F64, y: 0.F64, weight: 0.F64 }
		var $sums = List.repeat(zero, n)
		var $next = List.with_capacity(n)
		var $stress = 0.F64
		var $work = StressKernel.workspace(data.sparse)
		for i in 0..<positions.len() {
			row = data.rows.get(i) ?? crash "missing exact update row"
			at = positions.get(i) ?? crash "missing stress position"
			var $sum = $sums.get(i) ?? zero
			fixed = match data.runs.get(row.here) {
				Ok(run) => run.fixed
				Err(_) => False
			}
			var $loaded = False
			var $start = row.here + 1
			while $start < row.stop {
				chunk = StressKernel.run_at(data, positions, { fixed, at, start: $start, stop: row.stop })
				if chunk.skip {
					$stress = StressKernel.add_ones($stress, chunk.stop - $start)
				} else {
					if !$loaded {
						$loaded = True
						$work = StressKernel.load_row(data, $work, row, i)
					}
					for k in $start..<chunk.stop {
						j = data.members.get(k) ?? crash "missing update member"
						d = StressKernel.distance(data, $work, row, k, j)
						if F64.is_finite(d) and d > 0 {
							other = positions.get(j) ?? crash "missing pair position"
							dx = at.x - other.x
							dy = at.y - other.y
							length = Geom.hypot(dx, dy)
							err = length - d
							$stress = $stress + err * err / (d * d)
							if update {
								w = 1.0 / (d * d)
								# A nonzero difference reverses exactly under negation.
								# Subtract again for zero to preserve its sign.
								{ forward, back } = if length > 0 {
									dir = { x: dx / length, y: dy / length }
									reverse = if dx != 0 and dy != 0 {
										{ x: -dir.x, y: -dir.y }
									} else {
										{ x: (other.x - at.x) / length, y: (other.y - at.y) / length }
									}
									{ forward: dir, back: reverse }
								} else {
									dir = StressKernel.fallback_dir(i, j)
									{ forward: dir, back: dir }
								}
								$sum = { x: $sum.x + w * (other.x + d * forward.x), y: $sum.y + w * (other.y + d * forward.y), weight: $sum.weight + w }
								r = $sums.get(j) ?? crash "missing later sum"
								# Members are source indices into both positions and sums.
								$sums = $sums.set(j, { x: r.x + w * (at.x + d * back.x), y: r.y + w * (at.y + d * back.y), weight: r.weight + w }) ?? []
							}
						}
					}
				}
				$start = chunk.stop
			}
			if update {
				$next = $next.append(StressKernel.position_of($sum, { at, pin: pin_at.get(i) ?? Free }))
			}
		}
		{ next: $next, stress: $stress }
	}

	# Read each pivot once for both the objective and the proposed move.
	# Pinned nodes contribute to the objective even though they stay put.
	pivot_step : List(Point), { data : PivotTable, pin_at : List(PinSlot) } -> { next : List(Point), stress : F64 }
	pivot_step = |positions, { data, pin_at }| {
		var $next = List.with_capacity(positions.len())
		var $stress = 0.F64
		for i in 0..<positions.len() {
			at = positions.get(i) ?? crash "missing pivot update position"
			pin = pin_at.get(i) ?? Free
			local = data.index.get(i) ?? crash "missing pivot index"
			var $pi = local.first
			var $sums = { x: 0.F64, y: 0.F64, weight: 0.F64 }
			while $pi < data.rows.len() {
				row = data.rows.get($pi) ?? crash "missing pivot row"
				d = row.values.get(local.slot) ?? F64.infinity
				if row.node != i and F64.is_finite(d) and d > 0 {
					other = positions.get(row.node) ?? at
					dx = at.x - other.x
					dy = at.y - other.y
					length = Geom.hypot(dx, dy)
					err = length - d
					$stress = $stress + row.size * err * err / (d * d)
					if pin == Free {
						w = row.size / (d * d)
						dir = if length > 0 {
							{ x: dx / length, y: dy / length }
						} else {
							StressKernel.fallback_dir(i, row.node)
						}
						$sums = { x: $sums.x + w * (other.x + d * dir.x), y: $sums.y + w * (other.y + d * dir.y), weight: $sums.weight + w }
					}
				}
				$pi = row.next
			}
			$next = $next.append(StressKernel.position_of($sums, { at, pin }))
		}
		{ next: $next, stress: $stress }
	}

	# Measure convergence after projection. Only the final pass
	# can skip the proposal and compute the objective alone.
	SolveSettings : {
		distances : Distances,
		pin_at : List(PinSlot),
		tolerance : F64,
		terms : F64,
		max_iterations : U64,
		project : List(Point) -> List(Point),
	}

	solve : List(Point), SolveSettings -> { positions : List(Point), iterations : U64, converged : Bool }
	solve = |start, { distances, pin_at, tolerance, terms, max_iterations, project }| {
		floor = tolerance * terms
		# If every point is pinned, the projection receives the same
		# pins on every pass. Return its actual output, including signed
		# zeros, when the starting positions have the same objective.
		if max_iterations > 0 and tolerance > 0 and pin_at.len() == start.len() and pin_at.all(|pin| pin != Free) {
			fixed = pin_at.map(
				|pin| match pin {
					Pin(point) => point
					Free => crash "all nodes are pinned"
				},
			)
			projected = project(fixed)
			if projected == start {
				# Equal finite objectives converge after one step. At most
				# 2^64 hops put every exact distance between 1e-40 and
				# 1e60 under these bounds. An error term stays below 1e200
				# with fewer than 2^128 pairs. Outside this range check the
				# objective once, since an infinite or NaN sum never settles.
				safe = match distances {
					AllPairs(data) => StressKernel.is_bounded_unit(data.unit) and start.all(|p| StressKernel.is_bounded_coordinate(p.x) and StressKernel.is_bounded_coordinate(p.y))
					PivotRows(_) => False
				}
				settled = safe or F64.is_finite(StressKernel.stress_of(start, distances))
				return {
					positions: projected,
					iterations: if settled {
						1
					} else {
						max_iterations
					},
					converged: settled,
				}
			}
		}
		var $positions = start
		var $prev = 0.F64
		var $done = 0.U64
		while $done < max_iterations {
			current = $positions
			pass = match distances {
				AllPairs(data) => StressKernel.exact_step(current, { data, pin_at })
				PivotRows(data) => StressKernel.pivot_step(current, { data, pin_at })
			}
			if $done > 0 and StressKernel.converged({ previous: $prev, current: pass.stress, tolerance, floor }) {
				return { positions: current, iterations: $done, converged: True }
			}
			$positions = project(pass.next)
			$prev = pass.stress
			$done = $done + 1
		}
		{ positions: $positions, iterations: $done, converged: $done > 0 and StressKernel.converged({ previous: $prev, current: StressKernel.stress_of($positions, distances), tolerance, floor }) }
	}

	# The floor is tolerance times the term count. It catches
	# near-zero errors even when the relative improvement stays large.
	converged : { previous : F64, current : F64, tolerance : F64, floor : F64 } -> Bool
	converged = |{ previous, current, tolerance, floor }| current < floor or (previous - current).abs() / previous.max(1e-12) < tolerance

	## The stress of a layout over exactly the pairs the update sums:
	## unordered pairs with finite positive distance in exact mode, and
	## (node, pivot) pairs with the region-adapted weights in pivot mode.
	stress_of : List({ x : F64, y : F64 }), StressKernel.Distances -> F64
	stress_of = |positions, distances| {
		match distances {
			AllPairs(data) => if (data.rows.is_empty()) 0 else StressKernel.exact_pass(positions, data, [], False).stress
			PivotRows(data) => {
				var $sum = 0.F64
				for i in 0..<positions.len() {
					at = positions.get(i) ?? crash "missing stress position"
					local = data.index.get(i) ?? crash "missing pivot index"
					var $pi = local.first
					while $pi < data.rows.len() {
						row = data.rows.get($pi) ?? crash "missing pivot row"
						d = row.values.get(local.slot) ?? F64.infinity
						if row.node != i and F64.is_finite(d) and d > 0 {
							other = positions.get(row.node) ?? at
							err = Geom.hypot(at.x - other.x, at.y - other.y) - d
							$sum = $sum + row.size * err * err / (d * d)
						}
						$pi = row.next
					}
				}
				$sum
			}
		}
	}

	## How many pair terms the stress sums, with pivot terms counted at
	## their region multiplicity — the scale that turns the stress into a
	## mean squared relative pair error. Never below one, so the floor test
	## in `descend` stays meaningful on degenerate inputs.
	stress_terms_of : StressKernel.Distances, U64 -> F64
	stress_terms_of = |distances, node_count| {
		total = match distances {
			AllPairs(data) => data.terms
			PivotRows(data) => {
				var $terms = 0.F64
				for i in 0..<node_count {
					local = data.index.get(i) ?? crash "missing pivot index"
					var $pi = local.first
					while $pi < data.rows.len() {
						row = data.rows.get($pi) ?? crash "missing pivot row"
						d = row.values.get(local.slot) ?? F64.infinity
						if row.node != i and F64.is_finite(d) and d > 0 {
							$terms = $terms + row.size
						}
						$pi = row.next
					}
				}
				$terms
			}
		}
		total.max(1)
	}

	build_distances : Paths.Adjacency, F64, [Exact, Pivots(U64)] -> Distances
	build_distances = |adj, unit, mode| {
		node_count = Paths.node_count_of(adj)
		match mode {
			_ if unit == 0 or adj.neighbors.is_empty() => AllPairs(StressKernel.empty_table)
			Exact => AllPairs(StressKernel.exact_table(adj, unit, Paths.components(adj)))
			Pivots(k) => PivotRows(StressKernel.pivot_table(adj, unit, k.min(node_count)))
		}
	}
}

## Interleaved components can tie at several distances. Chosen nodes
## agree with a dense scan, while each stored row covers just one path.
expect {
	edges = Paths.indices_up_to(72).map(|i| { from: i, to: i + 24 })
	adj = Paths.adjacency(97, edges)
	[1.U64, 17, 24, 25, 47, 49, 75, 97].all(
		|count| {
			table = StressKernel.pivot_table(adj, 1, count)
			expected = Paths.pivot_rows(adj, count)
			table.rows.rev().map(|row| row.node) == expected.nodes and
				table.rows.all(|row| row.values.len() == (if (row.node == 96) 1 else 4))
		},
	)
}

## The nearest pivot wins a tie by selection order. Unreachable rows
## contribute nothing, including when the scaled distance overflows.
expect {
	edges = Paths.indices_up_to(6).map(|i| { from: i, to: i + 2 })
	adj = Paths.adjacency(9, edges)
	normal = StressKernel.pivot_table(adj, 0.1, 4)
	large = StressKernel.pivot_table(adj, F64.highest, 4)
	root = normal.index.get(0) ?? crash "missing first pivot"
	first = normal.rows.get(root.first) ?? crash "missing first row"
	last = normal.rows.get(first.next) ?? crash "missing second row"
	normal.rows.rev().map(|row| (row.node, row.size)) == [(0, 2), (1, 4), (8, 1), (6, 2)] and
		large.rows.rev().map(|row| (row.node, row.size)) == [(0, 2), (1, 2), (8, 1), (6, 2)] and
			first.node == 0 and last.node == 6 and last.next == normal.rows.len() and
				StressKernel.stress_terms_of(PivotRows(large), 9) == 6
}

## Both endpoints act as pivots. Their moves use the old positions.
## A pin suppresses its move but keeps its share of the objective.
expect {
	adj = Paths.adjacency(2, [{ from: 0, to: 1 }])
	data = StressKernel.pivot_table(adj, 8, 2)
	points = [Geom.point(0, 0), Geom.point(2, 0)]
	free = StressKernel.pivot_step(points, { data, pin_at: [Free, Free] })
	fixed = StressKernel.pivot_step(points, { data, pin_at: [Pin(Geom.point(-0.0, 0)), Free] })
	free.next == [Geom.point(-6, 0), Geom.point(8, 0)] and fixed.next == [Geom.point(0, 0), Geom.point(8, 0)]
		and free.stress == 1.125 and fixed.stress == free.stress
		and fixed.stress.to_bits() == StressKernel.stress_of(points, PivotRows(data)).to_bits()
}

## All pins are fixed, but a nonfinite objective cannot converge.
## Keep the sign of the pinned zero even when the initial zero differs.
expect {
	adj = Paths.adjacency(2, [{ from: 0, to: 1 }])
	points = [Geom.point(0, 0), Geom.point(2, 0)]
	run = |unit, limit| StressKernel.solve(
		points,
		{
			distances: StressKernel.build_distances(adj, unit, Exact),
			pin_at: [Pin(Geom.point(-0.0, 0)), Pin(Geom.point(2, 0))],
			tolerance: 0.001,
			terms: 1,
			max_iterations: limit,
			project: |ps| ps,
		},
	)
	fixed = run(8, 5)
	large = run(F64.highest, 5)
	skipped = run(8, 0)
	fixed.converged and fixed.iterations == 1 and (fixed.positions.get(0) ?? crash "missing pin").x.to_bits() == (-0.0.F64).to_bits()
		and !large.converged and large.iterations == 5
		and !skipped.converged and skipped.iterations == 0
		and (skipped.positions.get(0) ?? crash "missing start").x.to_bits() == (0.F64).to_bits()
}

## A binary tree with repeated edges has six distinct links and
## seven two-hop pairs. Only the links fit at the largest scale.
expect {
	edges = Paths.indices_up_to(6).map(|i| { from: i // 2, to: i + 1 })
	adj = Paths.adjacency(7, edges.concat(edges))
	StressKernel.exact_table(adj, F64.highest, Paths.components(adj)).terms == 6
		and StressKernel.exact_table(adj, F64.highest / 2, Paths.components(adj)).terms == 13
}

## A parallel edge leaves the first component's hop distances
## unchanged. Both paths retain source order and need no pair table.
expect {
	adj = Paths.adjacency(6, [{ from: 4, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 0 }, { from: 2, to: 0 }, { from: 5, to: 5 }])
	table = StressKernel.exact_table(adj, 2, Paths.components(adj))
	points = [Geom.point(0, 0), Geom.point(5, 3), Geom.point(2, 0), Geom.point(5, 5), Geom.point(4, 0), Geom.point(-1, 3)]
	table.members == [0, 2, 4, 1, 3, 5] and table.values.is_empty()
		and StressKernel.stress_of(points, AllPairs(table)) == 0
		and StressKernel.stress_of(List.repeat(Geom.point(0, 0), 6), AllPairs(table)) == 4
		and StressKernel.exact_step(points, { data: table, pin_at: List.repeat(Free, 6) }).next == points
}

## Zero and overflowing distances never contribute to the convergence floor.
expect {
	adj = Paths.adjacency(3, [{ from: 0, to: 1 }, { from: 1, to: 2 }])
	StressKernel.stress_terms_of(StressKernel.build_distances(adj, F64.highest, Exact), 3) == 2
		and StressKernel.stress_terms_of(StressKernel.build_distances(adj, 0, Exact), 3) == 1
}

## A permuted path, a cycle, and a tree with two hubs share one
## compact table. Pair order follows source indices in every component.
expect {
	adj = Paths.adjacency(
		14,
		[
			{ from: 3, to: 0 },
			{ from: 6, to: 3 },
			{ from: 0, to: 9 },
			{ from: 1, to: 7 },
			{ from: 7, to: 4 },
			{ from: 4, to: 10 },
			{ from: 10, to: 1 },
			{ from: 2, to: 8 },
			{ from: 5, to: 8 },
			{ from: 8, to: 11 },
			{ from: 11, to: 12 },
			{ from: 11, to: 13 },
		],
	)
	comps = Paths.components(adj)
	table = StressKernel.exact_table(adj, 2, comps)
	# At the largest unit only immediate neighbors still contribute.
	large = StressKernel.exact_table(adj, F64.highest, comps)
	table.values.is_empty() and table.terms == 27 and large.terms == 12
		and table.rows.fold_with_index(
			True,
			|ok, row, i| {
				d = Paths.bfs_distances(adj, i)
				ok and table.members.fold_with_index(
					True,
					|same, j, k| {
						if k == row.here {
							same and i == j
						} else if k >= row.start and k < row.stop {
							same and StressKernel.distance(table, StressKernel.workspace(table.sparse), row, k, j) == 2 * (d.get(j) ?? F64.infinity)
						} else {
							same and d.get(j) == Ok(F64.infinity)
						}
					},
				)
			},
		)
}

## Even and odd labels form separate branching trees. The two tours
## span several blocks and share one block at the component boundary.
## Compare both directions of every pair against an independent BFS.
expect {
	edges = Paths.indices_up_to(142).map(|i| { from: 2 * (i / 4) + i % 2, to: i + 2 })
	adj = Paths.adjacency(144, edges)
	comps = Paths.components(adj)
	normal = StressKernel.exact_table(adj, 0.1, comps)
	overflow = StressKernel.exact_table(adj, F64.highest, comps)
	normal.values.is_empty() and normal.terms == 72 * 71 and overflow.terms == 142
		and normal.rows.fold_with_index(
			True,
			|ok, row, i| {
				d = Paths.bfs_distances(adj, i)
				ok and normal.members.fold_with_index(
					True,
					|same, j, k| {
						if k < row.start or k >= row.stop or k == row.here {
							same
						} else {
							same and StressKernel.distance(normal, StressKernel.workspace(normal.sparse), row, k, j) == (d.get(j) ?? F64.infinity) * 0.1
						}
					},
				)
			},
		)
}

## A cycle with a shortcut and a tree with a shortcut occupy alternate
## source slots. Cached junction rows and streamed rows share the same
## source order even with repeated links and a scale that leaves
## only the short distances finite.
expect {
	ids = Paths.indices_up_to(32)
	ring = ids.map(|i| { from: 2 * i, to: 2 * ((i + 1) % 32) }).append({ from: 0, to: 32 })
	tree = Paths.indices_up_to(31).map(|i| { from: 2 * (i // 2) + 1, to: 2 * (i + 1) + 1 }).append({ from: 3, to: 5 })
	links = ring.concat(tree)
	adj = Paths.adjacency(64, links.concat(links.map(|e| { from: e.to, to: e.from })))
	comps = Paths.components(adj)
	points = Paths.indices_up_to(64).map(|i| Geom.point(i.to_f64(), 0))
	data = StressKernel.exact_table(adj, 0.1, comps)
	var $work = StressKernel.workspace(data.sparse)
	var $same = True
	var $short = 0.F64
	for i in 0..<64 {
		row = data.rows.get(i) ?? crash "missing row"
		$work = StressKernel.load_row(data, $work, row, i)
		d = Paths.bfs_distances(adj, i)
		for k in row.start..<row.stop {
			j = data.members.get(k) ?? crash "missing member"
			hops = d.get(j) ?? F64.infinity
			if k != row.here {
				$same = $same and StressKernel.distance(data, $work, row, k, j) == hops * 0.1
			}
			if k > row.here and hops <= 2 {
				$short = $short + 1
			}
		}
	}
	$same and data.values.is_empty() and data.terms == 32 * 31
		and data.sparse.neighbors.len() == 130 and data.junction_hops.len() == 64
		and StressKernel.exact_table(adj, F64.highest, comps).terms == 65
		and StressKernel.exact_table(adj, F64.highest / 2, comps).terms == $short
		and StressKernel.exact_step(points, { data, pin_at: [] }).stress.to_bits() == StressKernel.stress_of(points, AllPairs(data)).to_bits()
}

## A cycle with a tail has one junction. Starting partway around
## the cycle can make it shorter to return through that junction.
## The tail has a single exit, regardless of edge direction or order.
expect {
	ring = Paths.indices_up_to(40).map(|i| { from: i, to: (i + 1) % 40 })
	tail = Paths.indices_up_to(24).map(|i| { from: 39 + i, to: 40 + i })
	links = ring.concat(tail)
	[links, links.rev().map(|e| { from: e.to, to: e.from })].all(
		|edges| {
			adj = Paths.adjacency(64, edges)
			table = StressKernel.exact_table(adj, 0.25, Paths.components(adj))
			work = StressKernel.workspace(table.sparse)
			var $same = True
			for i in 0..<64 {
				row = table.rows.get(i) ?? crash "missing row"
				d = Paths.bfs_distances(adj, i)
				for j in 0..<64 {
					if i != j {
						$same = $same and StressKernel.distance(table, work, row, j, j) == (d.get(j) ?? F64.infinity) * 0.25
					}
				}
			}
			$same and table.junction_hops.len() == 64 and table.values.is_empty() and table.sparse.offsets.is_empty()
		},
	)
}

## A single extra link above the sparse limit switches to stored rows.
## Duplicating existing links leaves the choice and geometry unchanged.
expect {
	links = Paths.indices_up_to(32).join_map(|i| [1.U64, 2, 3, 4].map(|step| { from: i, to: (i + step) % 32 }))
	build = |edges| {
		adj = Paths.adjacency(32, edges)
		StressKernel.exact_table(adj, 1, Paths.components(adj))
	}
	sparse = build(links.concat(links))
	dense = build(links.append({ from: 0, to: 5 }))
	points = Paths.indices_up_to(32).map(|i| Geom.point(i.to_f64(), 0))
	sparse.values.is_empty() and sparse.sparse.neighbors.len() == 256
		and dense.values.len() == 496 and dense.sparse.offsets.is_empty()
		and StressKernel.exact_step(points, { data: sparse, pin_at: [] }) == StressKernel.exact_step(points, { data: build(links), pin_at: [] })
}

## A tree, a triangle with a pendant edge and an isolated vertex
## are interleaved. Only the four-node cyclic component needs rows
## of explicit distances. Its entries remain in source order.
expect {
	adj = Paths.adjacency(
		12,
		[
			{ from: 0, to: 2 },
			{ from: 0, to: 4 },
			{ from: 2, to: 6 },
			{ from: 2, to: 8 },
			{ from: 4, to: 10 },
			{ from: 4, to: 11 },
			{ from: 1, to: 3 },
			{ from: 3, to: 5 },
			{ from: 5, to: 1 },
			{ from: 5, to: 7 },
		],
	)
	data = StressKernel.exact_table(adj, 1, Paths.components(adj))
	data.values == [1, 1, 2, 1, 2, 1] and data.terms == 27
		and data.forest.visits.len() == 7
}

## Match an independent row-by-row update, including a pin, coincident
## nodes, a signed zero, an isolated node and interleaved components.
expect {
	adj = Paths.adjacency(7, [{ from: 2, to: 0 }, { from: 0, to: 4 }, { from: 4, to: 6 }, { from: 1, to: 3 }])
	data = StressKernel.exact_table(adj, 3.25, Paths.components(adj))
	points = [Geom.point(-0.0, 0), Geom.point(1, 2), Geom.point(0, 0), Geom.point(2, 3), Geom.point(2, 0), Geom.point(-0.0, 4), Geom.point(-5, 8)]
	pins = [Free, Free, Pin(Geom.point(-0.0, -3)), Free, Free, Free, Free]
	reference = points.map_with_index(
		|at, i| {
			row = data.rows.get(i) ?? crash "missing row"
			var $sum = { x: 0.F64, y: 0.F64, weight: 0.F64 }
			for k in row.start..<row.stop {
				if k != row.here {
					j = data.members.get(k) ?? crash "missing member"
					d = StressKernel.distance(data, StressKernel.workspace(data.sparse), row, k, j)
					t = StressKernel.pulled_target(at, points.get(j) ?? crash "missing point", d, i, j)
					w = 1.0 / (d * d)
					$sum = { x: $sum.x + w * t.x, y: $sum.y + w * t.y, weight: $sum.weight + w }
				}
			}
			StressKernel.position_of($sum, { at, pin: pins.get(i) ?? Free })
		},
	)
	actual = StressKernel.exact_step(points, { data, pin_at: pins })
	bits = |pt| (pt.x.to_bits(), pt.y.to_bits())
	actual.next.map(bits) == reference.map(bits) and actual.stress.to_bits() == StressKernel.stress_of(points, AllPairs(data)).to_bits()
}

## The endpoints of two triangles joined by one bridge are three
## hops apart. Repeating edges in both directions must not raise their
## distinct degree enough to trigger the two-hop shortcut.
expect {
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }, { from: 2, to: 3 }, { from: 3, to: 4 }, { from: 4, to: 5 }, { from: 5, to: 3 }]
	adj = Paths.adjacency(6, edges.concat(edges.map(|e| { from: e.to, to: e.from })))
	table = StressKernel.exact_table(adj, 1, Paths.components(adj))
	table.values == [1, 1, 2, 3, 3, 1, 2, 3, 3, 1, 2, 2, 1, 1, 1] and table.terms == 15
		and StressKernel.exact_table(adj, F64.highest, Paths.components(adj)).terms == 7
}

## In K(2,3) the minimum degree is two. A degree sum of four for
## five vertices is just enough to guarantee a common neighbor.
expect {
	edges = Paths.indices_up_to(2).join_map(|i| Paths.indices_up_to(3).map(|j| { from: i, to: j + 2 }))
	adj = Paths.adjacency(5, edges)
	table = StressKernel.exact_table(adj, 1, Paths.components(adj))
	table.values == [2, 1, 1, 1, 1, 1, 1, 2, 2, 2]
}

## The smaller branch can be either child. Count pairs across different
## branches, ancestors and leaves with unrelated trees on both sides.
expect {
	depths = [0, 1, 0, 1, 2, 3, 2, 1, 2, 1, 0, 1]
	# Edges of the middle tree connect 0 to 1, 5 and 7, 1 to 2 and 4,
	# 2 to 3, and 5 to 6. Use an independent pair enumeration.
	forest = StressKernel.index_forest(depths)
	var $same = True
	for hops in 1..<9.U64 {
		unit = F64.highest / hops.to_f64()
		var $expected = 0.F64
		for a in 2..<10.U64 {
			for b in (a + 1)..<10.U64 {
				if F64.is_finite(StressKernel.tree_hops(forest, { a, b }).to_f64() * unit) {
					$expected = $expected + 1
				}
			}
		}
		$same = $same and StressKernel.tree_terms(depths, 2, 8, unit) == $expected
	}
	$same
}

## A free endpoint or an unsafe scale still needs the actual objective.
expect {
	edges = [{ from: 0, to: 1 }, { from: 2, to: 2 }]
	pin = Pin(Geom.point(0, 1))
	StressKernel.fixed_pairs(edges, 1, [pin, pin, Free])
		and !StressKernel.fixed_pairs(edges, 1, [pin, Free, pin])
		and !StressKernel.fixed_pairs(edges, F64.highest, [pin, pin, Free])
		and !StressKernel.fixed_pairs(edges, 1, [pin, Pin(Geom.point(F64.highest, 0)), Free])
}

## Two shuffled, interleaved proper interval graphs with different
## widths. Compare every ordered pair with BFS, including duplicates,
## reversed arcs and a gap where only the first two hops contribute.
expect {
	indices = Paths.indices_up_to(64)
	node = |i, parity| 2 * ((i * 31 + 19) % 64) + parity
	edges = indices.join_map(
		|i| {
			width = 7 + i % 2
			Paths.indices_up_to((8.U64).min(63 - i)).join_map(
				|j| {
					link = { from: node(i, 0), to: node(i + j + 1, 0) }
					if j < width {
						[link, { from: node(i + j + 1, 1), to: node(i, 1) }]
					} else {
						[link]
					}
				},
			)
		},
	)
	adj = Paths.adjacency(129, edges.rev().concat(edges))
	comps = Paths.components(adj)
	table = StressKernel.exact_table(adj, 0.25, comps)
	limit = F64.highest / 2
	large = StressKernel.exact_table(adj, limit, comps)
	work = StressKernel.workspace(table.sparse)
	var $same = True
	var $terms = 0.F64
	for i in 0..<128 {
		row = table.rows.get(i) ?? crash "missing row"
		d = Paths.bfs_distances(adj, i)
		$same = $same and row.shape == Interval
		for k in row.start..<row.stop {
			if k != row.here {
				j = table.members.get(k) ?? crash "missing member"
				hops = d.get(j) ?? F64.infinity
				$same = $same and StressKernel.distance(table, work, row, k, j) == 0.25 * hops
				if i < j and F64.is_finite(limit * hops) {
					$terms = $terms + 1
				}
			}
		}
	}
	$same and table.values.is_empty() and table.terms == 64 * 63 and large.terms == $terms
}

## A non-integral prefix can round at several powers of two. Compare
## with one addition per pair, including the points where an increment
## rounds forward or disappears.
expect {
	for initial in [0.F64, F64.from_bits(1), 0.1, 0.625, F64.from_bits((1.F64).to_bits() - 1), 8.25, 2251799813685247.5, 9007199254740991, 9007199254740994, F64.infinity] {
		var $total = initial
		for count in 0.U64..<100 {
			if StressKernel.add_ones(initial, count).to_bits() != $total.to_bits() {
				crash "unit terms changed the rounding of the objective"
			}
			$total = $total + 1
		}
	}
	StressKernel.add_ones(0, U64.highest) == 9007199254740992
}

## A moving point interrupts a run of coincident pins. The fixed pairs
## still count in the objective on both sides of the moving point.
## A free point at the same location still needs its coincident pull.
expect {
	ids = Paths.indices_up_to(12)
	edges = ids.drop_first(2).map(|i| { from: i - 2, to: i })
	adj = Paths.adjacency(12, edges)
	pair = |unit| StressKernel.exact_table(adj, unit, Paths.components(adj))
	table = pair(0.1)
	same = Geom.point(7, 3)
	pins = ids.map(|i| if (i == 0 or i == 6 or i == 9) Free else Pin(same))
	pinned = |i| pins.get(i) ?? Free
	match (StressKernel.with_runs(AllPairs(table), pinned), StressKernel.with_runs(AllPairs(pair(F64.highest)), pinned)) {
		(AllPairs(data), AllPairs(overflow)) => {
			if data.runs.is_empty() or !overflow.runs.is_empty() {
				crash "only bounded units admit unit errors"
			}
			for x in [7.F64, 0.625, 1e30] {
				points = ids.map(|i| if (i == 6 or i == 9) Geom.point(x, 3) else same)
				plain = StressKernel.exact_step(points, { data: table, pin_at: pins })
				fast = StressKernel.exact_step(points, { data, pin_at: pins })
				bits = |p| [p.x.to_bits(), p.y.to_bits()]
				if plain.next.map(bits) != fast.next.map(bits) or plain.stress.to_bits() != fast.stress.to_bits() or StressKernel.stress_of(points, AllPairs(data)).to_bits() != plain.stress.to_bits() {
					crash "skipping fixed pulls changed the update"
				}
			}
			True
		}
		_ => False
	}
}
