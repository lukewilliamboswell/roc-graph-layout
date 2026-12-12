import Geom
import Paths
import EdgeRoutes

## Shared distance tables and simultaneous stress updates. Constraints and
## component packing belong to the callers.
StressKernel :: {}.{

	## The distance structure a built witness carries, so repeated runs
	## never recompute BFS work.
	##
	## `AllPairs` is a flat row-major `n * n` table of scaled distances:
	## entry `i * n + j` is the hop count from `i` to `j` times the unit
	## length, `0` on the diagonal, and `F64.infinity` between components.
	## Exact mode is meant for at most a few thousand nodes, where the
	## table is affordable and every pair constrains the drawing.
	##
	## `PivotRows` is the k-pivot approximation: the pivot node indices in
	## selection order, one scaled BFS distance row per pivot and each
	## pivot's region size. Ties go to the earlier pivot. The
	## region size adapts the weights so each pivot stands in for the
	## nodes it covers.
	Distances : [
		AllPairs(List(F64)),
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

	## The flat row-major all-pairs table for `AllPairs`, in O(n * (n + m)).
	all_pairs_distances : Paths.Adjacency, F64 -> List(F64)
	all_pairs_distances = |adj, unit| {
		n = Paths.node_count_of(adj)
		var $flat = List.with_capacity(n * n)
		for source in 0..<n {
			for hop in Paths.bfs_distances(adj, source) {
				$flat = $flat.append(
					if F64.is_finite(hop) {
						hop * unit
					} else {
						F64.infinity
					},
				)
			}
		}
		$flat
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
		n = positions.len()
		all = Paths.indices_up_to(n)
		positions.map_with_index(
			|at, i|
				match pin_at.get(i) ?? Free {
					Pin(pin) => pin
					Free => {
						sums = match distances {
							AllPairs(flat) =>
								all.fold(
									{ x: 0.0, y: 0.0, weight: 0.0 },
									|acc, j| {
										d = flat.get(i * n + j) ?? F64.infinity
										if j == i or !F64.is_finite(d) or d <= 0 {
											acc
										} else {
											w = 1.0 / (d * d)
											other = positions.get(j) ?? at
											t = StressKernel.pulled_target(at, other, d, i, j)
											{ x: acc.x + w * t.x, y: acc.y + w * t.y, weight: acc.weight + w }
										}
									},
								)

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
		n = positions.len()
		all = Paths.indices_up_to(n)
		match distances {
			AllPairs(flat) =>
				positions.fold_with_index(
					0.0,
					|acc, at, i|
						all.fold(
							acc,
							|inner, j|
								if j <= i {
									inner
								} else {
									d = flat.get(i * n + j) ?? F64.infinity
									if !F64.is_finite(d) or d <= 0 {
										inner
									} else {
										other = positions.get(j) ?? at
										err = Geom.hypot(at.x - other.x, at.y - other.y) - d
										inner + err * err / (d * d)
									}
								},
						),
				)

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
		all = Paths.indices_up_to(node_count)

		zero : F64
		zero = 0.0

		total = match distances {
			AllPairs(flat) =>
				all.fold(
					zero,
					|acc, i|
						all.fold(
							acc,
							|inner, j| {
								d = flat.get(i * node_count + j) ?? F64.infinity
								if j <= i or !F64.is_finite(d) or d <= 0 {
									inner
								} else {
									inner + 1
								}
							},
						),
				)

			PivotRows(data) =>
				all.fold(
					zero,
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
			Exact => AllPairs(StressKernel.all_pairs_distances(adj, unit))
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
