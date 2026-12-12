import Geom
import Paths
import EdgeRoutes

## Shared distance tables and simultaneous stress updates. Constraints and
## component packing belong to the callers.
StressKernel :: {}.{

	# Members of each component in input order occupy [start, stop).
	# The node at here owns one distance to each later member.
	Row : { start : U64, here : U64, stop : U64, offset : U64 }
	ExactTable : { rows : List(Row), members : List(U64), values : List(F64), terms : F64 }

	## `AllPairs` stores one scaled distance per reachable unordered pair.
	## Each node's update visits its component in global source order.
	##
	## `PivotRows` is the k-pivot approximation: the pivot node indices in
	## selection order, one scaled BFS distance row per pivot and each
	## pivot's region size. Ties go to the earlier pivot. The
	## region size adapts the weights so each pivot stands in for the
	## nodes it covers.
	Distances : [
		AllPairs(ExactTable),
		PivotRows(
			{
				pivot_nodes : List(U64),
				rows : List(List(F64)),
				region_sizes : List(U64),
			},
		),
	]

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

	## Hop counts scaled to drawing units. Infinite hops stay exactly
	## infinite — never multiplied, so a zero unit length cannot produce NaN.
	scale_row : List(F64), F64 -> List(F64)
	scale_row = |hops, unit|
		hops.map(
			|h|
				if F64.is_finite(h) {
					h * unit
				} else {
					F64.infinity
				},
		)

	## No distances contribute when there are no iterations or no pairs.
	empty_table : ExactTable
	empty_table = { rows: [], members: [], values: [], terms: 0 }

	## Group members once, preserving source order within each component.
	## Rows stay indexed by source even when components are interleaved.
	exact_table : Paths.Adjacency, F64, { labels : List(U64), count : U64 } -> ExactTable
	exact_table = |adj, unit, components| {
		n = components.labels.len()
		if adj.neighbors.is_empty() or unit == 0 {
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
		var $cursor = List.repeat(0.U64, components.count)
		var $members = List.repeat(0.U64, n)
		var $rows = List.with_capacity(n)
		var $pairs = 0.U64
		for i in 0..<n {
			c = components.labels.get(i) ?? crash "missing component label"
			start = ends.get(c) ?? crash "missing component start"
			stop = ends.get(c + 1) ?? crash "missing component end"
			used = $cursor.get(c) ?? crash "missing component cursor"
			here = start + used
			$cursor = $cursor.set(c, used + 1) ?? []
			$members = $members.set(here, i) ?? []
			$rows = $rows.append({ start, here, stop, offset: $pairs })
			$pairs = $pairs + (stop - here - 1)
		}
		rows = $rows
		members = $members
		# Mark on enqueue. The source doubles as a generation number so
		# a short traversal never has to clear a graph-sized array.
		var $visits = List.repeat({ source: n, hops: 0.F64 }, n)
		var $queue = List.repeat(0.U64, n)
		var $values = List.with_capacity($pairs)
		var $terms = 0.F64
		for i in 0..<n {
			row = rows.get(i) ?? crash "one exact distance row per node"
			if row.here + 1 < row.stop {
				var $head = 0.U64
				var $tail = 1.U64
				$queue = $queue.set(0, i) ?? []
				$visits = $visits.set(i, { source: i, hops: 0 }) ?? []
				while $head < $tail {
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
				for k in (row.here + 1)..<row.stop {
					j = members.get(k) ?? crash "missing component member"
					d = ($visits.get(j) ?? crash "missing distance").hops * unit
					$values = $values.append(d)
					if F64.is_finite(d) and d > 0 {
						$terms = $terms + 1
					}
				}
			}
		}
		{ rows, members, values: $values, terms: $terms }
	}

	## Each node's closest pivot (as an index into `rows`), ties toward the
	## earlier pivot; `rows.len()` when no pivot is reachable from the node.
	closest_pivots : List(List(F64)), U64 -> List(U64)
	closest_pivots = |rows, node_count|
		Paths.indices_up_to(node_count).map(
			|i|
				rows.fold_with_index(
					{ best: rows.len(), dist: F64.infinity },
					|acc, row, pi| {
						d = row.get(i) ?? F64.infinity
						if d < acc.dist {
							{ best: pi, dist: d }
						} else {
							acc
						}
					},
				).best,
		)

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

	## One majorization step with the simultaneous update: every new
	## position is a weighted average of pulled targets computed from the
	## old positions only, then all are applied at once, so the result is
	## independent of node order. Pairs without a finite positive distance
	## are skipped; a node with no participating pair (or a non-finite
	## candidate from extreme magnitudes) keeps its old position; pinned
	## nodes keep their pin.
	##
	## Exact weights are `1 / d^2`. Pivot weights are `|region| / d^2` —
	## each pivot stands in for every node it is closest to, so its pull
	## is scaled by the size of that region — and a node that is itself a
	## pivot skips its own zero-distance term.
	update_step : List({ x : F64, y : F64 }), StressKernel.Distances, List(StressKernel.PinSlot) -> List({ x : F64, y : F64 })
	update_step = |positions, distances, pin_at| {
		positions.map_with_index(
			|at, i|
				match pin_at.get(i) ?? Free {
					Pin(pin) => pin
					Free => {
						sums = match distances {
							AllPairs(data) => {
								var $sum = { x: 0.F64, y: 0.F64, weight: 0.F64 }
								if !data.rows.is_empty() {
									row = data.rows.get(i) ?? crash "missing exact update row"
									for k in row.start..<row.stop {
										if k != row.here {
											j = data.members.get(k) ?? crash "missing update member"
											index = if k < row.here {
												earlier = data.rows.get(j) ?? crash "missing earlier row"
												earlier.offset + (row.here - k - 1)
											} else {
												row.offset + (k - row.here - 1)
											}
											d = data.values.get(index) ?? crash "missing pair distance"
											if F64.is_finite(d) and d > 0 {
												w = 1.0 / (d * d)
												other = positions.get(j) ?? at
												t = StressKernel.pulled_target(at, other, d, i, j)
												$sum = { x: $sum.x + w * t.x, y: $sum.y + w * t.y, weight: $sum.weight + w }
											}
										}
									}
								}
								$sum
							}

							PivotRows(data) =>
								data.pivot_nodes.fold_with_index(
									{ x: 0.0, y: 0.0, weight: 0.0 },
									|acc, p_node, pi| {
										d = (data.rows.get(pi) ?? []).get(i) ?? F64.infinity
										if p_node == i or !F64.is_finite(d) or d <= 0 {
											acc
										} else {
											w = (data.region_sizes.get(pi) ?? 1).to_f64() / (d * d)
											other = positions.get(p_node) ?? at
											t = StressKernel.pulled_target(at, other, d, i, p_node)
											{ x: acc.x + w * t.x, y: acc.y + w * t.y, weight: acc.weight + w }
										}
									},
								)
						}

						if sums.weight > 0 and F64.is_finite(sums.x / sums.weight) and F64.is_finite(sums.y / sums.weight) {
							{ x: sums.x / sums.weight, y: sums.y / sums.weight }
						} else {
							at
						}
					}
				},
		)
	}

	## The stress of a layout over exactly the pairs the update sums:
	## unordered pairs with finite positive distance in exact mode, and
	## (node, pivot) pairs with the region-adapted weights in pivot mode.
	stress_of : List({ x : F64, y : F64 }), StressKernel.Distances -> F64
	stress_of = |positions, distances| {
		match distances {
			AllPairs(data) => {
				var $sum = 0.F64
				for i in 0..<data.rows.len() {
					row = data.rows.get(i) ?? crash "missing exact stress row"
					at = positions.get(i) ?? crash "missing stress position"
					for k in (row.here + 1)..<row.stop {
						d = data.values.get(row.offset + (k - row.here - 1)) ?? crash "missing stress distance"
						if F64.is_finite(d) and d > 0 {
							j = data.members.get(k) ?? crash "missing stress member"
							other = positions.get(j) ?? at
							err = Geom.hypot(at.x - other.x, at.y - other.y) - d
							$sum = $sum + err * err / (d * d)
						}
					}
				}
				$sum
			}

			PivotRows(data) =>
				positions.fold_with_index(
					0.0,
					|acc, at, i|
						data.pivot_nodes.fold_with_index(
							acc,
							|inner, p_node, pi| {
								d = (data.rows.get(pi) ?? []).get(i) ?? F64.infinity
								if p_node == i or !F64.is_finite(d) or d <= 0 {
									inner
								} else {
									other = positions.get(p_node) ?? at
									err = Geom.hypot(at.x - other.x, at.y - other.y) - d
									inner + (data.region_sizes.get(pi) ?? 1).to_f64() * err * err / (d * d)
								}
							},
						),
				)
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
			PivotRows(data) =>
				Paths.indices_up_to(node_count).fold(
					0.F64,
					|acc, i|
						data.pivot_nodes.fold_with_index(
							acc,
							|inner, p_node, pi| {
								d = (data.rows.get(pi) ?? []).get(i) ?? F64.infinity
								if p_node == i or !F64.is_finite(d) or d <= 0 {
									inner
								} else {
									inner + (data.region_sizes.get(pi) ?? 1).to_f64()
								}
							},
						),
				)
		}
		total.max(1)
	}

	build_distances : Paths.Adjacency, F64, [Exact, Pivots(U64)] -> Distances
	build_distances = |adj, unit, mode| {
		node_count = Paths.node_count_of(adj)
		match mode {
			Exact if unit == 0 or adj.neighbors.is_empty() => AllPairs(StressKernel.empty_table)
			Exact => AllPairs(StressKernel.exact_table(adj, unit, Paths.components(adj)))
			Pivots(k) => {
				sample = Paths.pivot_rows(adj, k)
				pivot_nodes = sample.nodes
				rows = sample.hops.map(|row| StressKernel.scale_row(row, unit))
				region_of = StressKernel.closest_pivots(rows, node_count)
				region_sizes = StressKernel.region_sizes_of(region_of, pivot_nodes.len())
				PivotRows({ pivot_nodes, rows, region_sizes })
			}
		}
	}
}

## Interleaved components keep source order. The distances are for
## (0, 2), (0, 4), (1, 3) and (2, 4), with no row entries for node 5.
expect {
	adj = Paths.adjacency(6, [{ from: 4, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 0 }, { from: 2, to: 0 }, { from: 5, to: 5 }])
	table = StressKernel.exact_table(adj, 2, Paths.components(adj))
	points = [Geom.point(0, 0), Geom.point(5, 3), Geom.point(2, 0), Geom.point(5, 5), Geom.point(4, 0), Geom.point(-1, 3)]
	table.members == [0, 2, 4, 1, 3, 5] and table.values == [2, 4, 2, 2]
		and StressKernel.stress_of(points, AllPairs(table)) == 0
		and StressKernel.stress_of(List.repeat(Geom.point(0, 0), 6), AllPairs(table)) == 4
		and StressKernel.update_step(points, AllPairs(table), List.repeat(Free, 6)) == points
}

## Zero and overflowing distances never contribute to the convergence floor.
expect {
	adj = Paths.adjacency(3, [{ from: 0, to: 1 }, { from: 1, to: 2 }])
	StressKernel.stress_terms_of(StressKernel.build_distances(adj, F64.highest, Exact), 3) == 2
		and StressKernel.stress_terms_of(StressKernel.build_distances(adj, 0, Exact), 3) == 1
}
