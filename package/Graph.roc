import ForceLayout
import Geom
import Paths
import RadialLayout
import RouteSort
import StressLayout
import Trig

## Pure helpers behind `Graph.Circular`: joint validation, the greedy
## affinity ring ordering with its adjacent-swap crossing polish, and the
## projection of that order onto a circle sized from node extents.
CircularInternals :: {}.{

	## `[0, 1, .., n - 1]`, the building block for walking a bounded range.
	indices_up_to : U64 -> List(U64)
	indices_up_to = |n| List.repeat(0, n).map_with_index(|_, i| i)

	validation_problems : Graph.Spec, Graph.CircularSettings -> List(Graph.Problem)
	validation_problems = |spec, settings| {
		node_problems = spec.nodes.fold_with_index(
			[],
			|problems, node, index| {
				width_problems = if !F64.is_finite(node.width) or node.width < 0 {
					problems.append(InvalidNodeWidth(index))
				} else {
					problems
				}

				if !F64.is_finite(node.height) or node.height < 0 {
					width_problems.append(InvalidNodeHeight(index))
				} else {
					width_problems
				}
			},
		)

		edge_problems = spec.edges.fold_with_index(
			node_problems,
			|problems, edge, index| {
				from_problems = if edge.from >= spec.nodes.len() {
					problems.append(MissingEdgeStart(index, edge.from))
				} else {
					problems
				}

				if edge.to >= spec.nodes.len() {
					from_problems.append(MissingEdgeEnd(index, edge.to))
				} else {
					from_problems
				}
			},
		)

		gap_problems = if !F64.is_finite(settings.node_gap) or settings.node_gap < 0 {
			edge_problems.append(InvalidNodeGap)
		} else {
			edge_problems
		}

		if F64.is_finite(settings.start_angle) {
			gap_problems
		} else {
			gap_problems.append(InvalidStartAngle)
		}
	}

	## Visit nodes by descending degree, breaking ties by source index.
	## Degrees count parallel edges, so the largest bucket index can exceed
	## the node count. Insert in reverse index order to keep each bucket stable.
	degree_order : Paths.Adjacency -> List(U64)
	degree_order = |adj| {
		count = Paths.node_count_of(adj)
		var $heads = List.repeat(count, adj.neighbors.len() + 1)
		var $next = List.repeat(count, count)
		var $node = count
		while $node > 0 {
			$node = $node - 1
			degree = (adj.offsets.get($node + 1) ?? 0) - (adj.offsets.get($node) ?? 0)
			# Every degree fits the neighbor table. Each node has one link.
			$next = $next.set($node, $heads.get(degree) ?? count) ?? []
			$heads = $heads.set(degree, $node) ?? []
		}
		var $order = List.with_capacity(count)
		var $bucket = $heads.len()
		while $bucket > 0 {
			$bucket = $bucket - 1
			$node = $heads.get($bucket) ?? count
			while $node < count {
				$order = $order.append($node)
				$node = $next.get($node) ?? count
			}
		}
		$order
	}

	## From the last seat, prefer the unplaced neighbor with the most
	## parallel edges. A stamp makes each neighbor's count local to one
	## seat, so we visit every edge twice without clearing the whole table.
	## When no neighbor remains, resume the degree order at its last cursor.
	ring_order : Paths.Adjacency -> List(U64)
	ring_order = |adj| {
		count = Paths.node_count_of(adj)
		by_degree = CircularInternals.degree_order(adj)
		var $placed = List.repeat(False, count)
		var $weights = List.repeat({ stamp: count, weight: 0.U64 }, count)
		var $order = List.with_capacity(count)
		var $cursor = 0.U64
		var $pick = count
		while $order.len() < count {
			if $pick == count {
				while $cursor < count and ($placed.get(by_degree.get($cursor) ?? count) ?? True) {
					$cursor = $cursor + 1
				}
				# At least one unplaced node remains in the permutation.
				$pick = by_degree.get($cursor) ?? crash "incomplete degree order"
			}
			node = $pick
			$order = $order.append(node)
			$placed = $placed.set(node, True) ?? []
			$pick = count
			var $best = 0.U64
			for i in (adj.offsets.get(node) ?? 0)..<(adj.offsets.get(node + 1) ?? 0) {
				neighbor = adj.neighbors.get(i) ?? crash "missing adjacent node"
				if !($placed.get(neighbor) ?? True) {
					previous = $weights.get(neighbor) ?? { stamp: count, weight: 0 }
					weight = if previous.stamp == node {
						previous.weight + 1
					} else {
						1
					}
					$weights = $weights.set(neighbor, { stamp: node, weight }) ?? []
					if weight > $best or (weight == $best and neighbor < $pick) {
						$pick = neighbor
						$best = weight
					}
				}
			}
		}
		$order
	}

	## Invert a permutation of node indices. Every seat and node occurs once.
	seats_of : List(U64), U64 -> List(U64)
	seats_of = |sequence, node_count|
		sequence.fold_with_index(
			List.repeat(0, node_count),
			|acc, node, seat| acc.set(node, seat) ?? [],
		)

	## Only pairs of chords with one endpoint at each swapped seat can
	## change their crossing status. For adjacent u, v, the chords u–x
	## and v–y cross in cyclic order u, v, x, y and stop crossing after
	## the swap. The opposite order adds a crossing. Shared endpoints do
	## neither. Measuring from u handles the last-to-first pair too.
	is_improving_swap : Paths.Adjacency, List(U64), U64, U64 -> Bool
	is_improving_swap = |adj, seats, u, v| {
		start = seats.get(u) ?? 0
		distance = |node| ((seats.get(node) ?? 0) + seats.len() - start) % seats.len()
		var $before = 0.U64
		var $after = 0.U64
		var $i = adj.offsets.get(u) ?? 0
		while $i < (adj.offsets.get(u + 1) ?? 0) {
			x = adj.neighbors.get($i) ?? v
			if x != v {
				dx = distance(x)
				var $j = adj.offsets.get(v) ?? 0
				while $j < (adj.offsets.get(v + 1) ?? 0) {
					y = adj.neighbors.get($j) ?? u
					if y != u and x != y {
						if dx < distance(y) {
							$before = $before + 1
						} else {
							$after = $after + 1
						}
					}
					$j = $j + 1
				}
			}
			$i = $i + 1
		}
		$after < $before
	}

	# Omit u from the circle and number the remaining seats from the one
	# immediately after u. The relative order of those seats stays fixed
	# throughout a run of accepted swaps moving u clockwise. Keep repeated
	# seats so every parallel chord contributes its own crossings.
	NeighborKeys : [Dense(List(U64)), Sparse(List(U64))]

	neighbor_keys : Paths.Adjacency, List(U64), U64, U64 -> NeighborKeys
	neighbor_keys = |adj, seats, u, start| {
		first = adj.offsets.get(u) ?? 0
		stop = adj.offsets.get(u + 1) ?? first
		# For a hub, one prefix table replaces both the comparison
		# sort and every binary search. Cap its size by degree so
		# that many small neighborhoods cannot multiply the cost.
		if stop - first >= seats.len() // 8 {
			# Distance lies in 1..<n because adjacency omits loops.
			# After summing, prefix[k] counts keys strictly below k.
			var $prefix = List.repeat(0.U64, seats.len())
			for i in first..<stop {
				node = adj.neighbors.get(i) ?? crash "missing neighbor"
				seat = seats.get(node) ?? crash "missing seat"
				distance = (seat + seats.len() - start) % seats.len()
				$prefix = $prefix.set(distance, ($prefix.get(distance) ?? 0) + 1) ?? []
			}
			var $sum = 0.U64
			for i in 0..<seats.len() {
				$sum = $sum + ($prefix.get(i) ?? 0)
				$prefix = $prefix.set(i, $sum) ?? []
			}
			return Dense($prefix)
		}
		var $keys = List.with_capacity(stop - first)
		var $ordered = True
		var $previous = 0.U64
		for i in first..<stop {
			node = adj.neighbors.get(i) ?? crash "missing neighbor"
			seat = seats.get(node) ?? crash "missing seat"
			# Paths omits loops, so the clockwise distance is positive.
			key = (seat + seats.len() - start) % seats.len() - 1
			$ordered = $ordered and $previous <= key
			$previous = key
			$keys = $keys.append(key)
		}
		if $ordered {
			return Sparse($keys)
		}
		keys = $keys
		Sparse(RouteSort.by(keys.len(), |a, b| (keys.get(a) ?? 0) < (keys.get(b) ?? 0)).map(|i| keys.get(i) ?? 0))
	}

	lower_bound : NeighborKeys, U64 -> U64
	lower_bound = |index, value| {
		keys = match index {
			Dense(prefix) => return prefix.get(value) ?? crash "missing prefix"
			Sparse(values) => values
		}
		var $low = 0.U64
		var $high = keys.len()
		while $low < $high {
			mid = $low + ($high - $low) / 2
			if (keys.get(mid) ?? 0) < value {
				$low = mid + 1
			} else {
				$high = mid
			}
		}
		$low
	}

	# Each move rotates the circle without u by one place. The next
	# neighbor v has key moved. Count the u chords strictly on each
	# side of v–y in cyclic order, excluding both shared endpoints.
	indexed_swap : Paths.Adjacency, List(U64), U64, U64, U64, U64, NeighborKeys -> Bool
	indexed_swap = |adj, seats, u, v, seat, moved, keys| {
		degree = (adj.offsets.get(u + 1) ?? 0) - (adj.offsets.get(u) ?? 0)
		left = CircularInternals.lower_bound(keys, moved)
		right = CircularInternals.lower_bound(keys, moved + 1)
		if right - left == degree {
			return False
		}
		var $before = 0.U64
		var $after = 0.U64
		for j in (adj.offsets.get(v) ?? 0)..<(adj.offsets.get(v + 1) ?? 0) {
			y = adj.neighbors.get(j) ?? crash "missing neighbor"
			if y != u {
				distance = ((seats.get(y) ?? 0) + seats.len() - seat) % seats.len()
				key = (distance - 1 + moved) % (seats.len() - 1)
				low = CircularInternals.lower_bound(keys, key)
				high = CircularInternals.lower_bound(keys, key + 1)
				if moved < key {
					$before = $before + (low - right)
					$after = $after + (degree - high) + left
				} else {
					$before = $before + (degree - right) + low
					$after = $after + (left - high)
				}
			}
		}
		$after < $before
	}

	## Walk cyclic adjacencies in order, accepting only strict improvements.
	## Compare small degrees directly. Index each larger left endpoint
	## once per run. Dense hubs use prefix counts, sparse neighborhoods
	## use sorted keys. Each right endpoint is visited once per sweep,
	## plus the wraparound step. A sweep takes O(n + m log m) in general.
	polish : List(U64), Paths.Adjacency, U64 -> List(U64)
	polish = |sequence, adj, round_cap| {
		count = sequence.len()
		if count < 4 or adj.neighbors.len() < 4 {
			return sequence
		}
		var $seats = CircularInternals.seats_of(sequence, count)
		var $order = sequence
		var $round = 0.U64
		var $improved = True
		while $improved and $round < round_cap {
			$improved = False
			var $seat = 0.U64
			var $first = True
			var $indexed_at = count
			var $keys = Sparse([])
			while $seat < count {
				next = ($seat + 1) % count
				u = $order.get($seat) ?? crash "missing seat"
				v = $order.get(next) ?? crash "missing next seat"
				degree = (adj.offsets.get(u + 1) ?? 0) - (adj.offsets.get(u) ?? 0)
				# One direct comparison against a small right endpoint
				# is cheap, even for a hub. On a second step index it.
				improves = if degree <= 16 or ($first and (adj.offsets.get(v + 1) ?? 0) - (adj.offsets.get(v) ?? 0) <= 8) {
					CircularInternals.is_improving_swap(adj, $seats, u, v)
				} else {
					if $indexed_at == count {
						$indexed_at = $seat
						$keys = CircularInternals.neighbor_keys(adj, $seats, u, $seat)
					}
					CircularInternals.indexed_swap(adj, $seats, u, v, $seat, ($seat - $indexed_at) % (count - 1), $keys)
				}
				if improves {
					# Both arrays remain permutations of 0..<count.
					$order = $order.set($seat, v) ?? []
					$order = $order.set(next, u) ?? []
					$seats = $seats.set(u, next) ?? []
					$seats = $seats.set(v, $seat) ?? []
					$improved = True
				} else {
					$indexed_at = count
					$keys = Sparse([])
				}
				$first = !improves
				$seat = $seat + 1
			}
			$round = $round + 1
		}
		$order
	}

	## The safe footprint of a box on the ring whatever its angle: its
	## diagonal. Zero-size nodes take only the configured gap.
	diagonal : { width : F64, height : F64 } -> F64
	diagonal = |node| Geom.hypot(node.width, node.height)

	## Projects the ring sequence onto a circle: every node takes an arc
	## slot of its diagonal plus `node_gap`, the circumference is the sum of
	## the slots, and the radius follows from it — then grows further if any
	## adjacent pair needs it, because centers sit a chord apart and a chord
	## is shorter than its arc, so arc-length spacing alone can overlap
	## neighbors on small rings. Returns raw (uncentered) positions and each
	## node's angle, both index-aligned to the spec.
	place_on_ring : List(U64),
	List({ width : F64, height : F64 }),
	Graph.CircularSettings -> {
		positions : List({ x : F64, y : F64 }),
		angles : List(F64),
	}
	place_on_ring = |sequence, nodes, settings| {
		slots = sequence.map(
			|node| CircularInternals.diagonal(nodes.get(node) ?? { width: 0, height: 0 }) + settings.node_gap,
		)
		circumference = slots.fold(0, |acc, s| acc + s)
		safe_circumference = if circumference > 0 {
			circumference
		} else {
			1
		}
		arc_radius = circumference / Trig.tau
		seat_count = sequence.len()
		radius = if seat_count < 2 {
			arc_radius
		} else {
			CircularInternals.indices_up_to(seat_count).fold(
				arc_radius,
				|acc, seat| {
					next_seat = if seat + 1 == seat_count {
						0
					} else {
						seat + 1
					}
					slot_a = slots.get(seat) ?? 0
					slot_b = slots.get(next_seat) ?? 0
					required = (slot_a + slot_b) / 2
					half_angle = Trig.tau * (slot_a + slot_b) / (4 * safe_circumference)
					chord_per_radius = 2 * Trig.sin(half_angle)
					if required > 0 and chord_per_radius > 0 {
						acc.max(required / chord_per_radius)
					} else {
						acc
					}
				},
			)
		}
		dir_sign = match settings.winding {
			Clockwise => 1.0
			CounterClockwise => 0 - 1.0
		}

		node_count = nodes.len()
		placed = sequence.fold(
			{
				positions: List.repeat({ x: 0, y: 0 }, node_count),
				angles: List.repeat(settings.start_angle, node_count),
				arc_cursor: 0.0,
			},
			|state, node| {
				slot = CircularInternals.diagonal(nodes.get(node) ?? { width: 0, height: 0 }) + settings.node_gap
				angle = settings.start_angle + dir_sign * Trig.tau * ((state.arc_cursor + slot / 2) / safe_circumference)
				point = { x: radius * Trig.cos(angle), y: radius * Trig.sin(angle) }
				{
					positions: state.positions.set(node, point) ?? [],
					angles: state.angles.set(node, angle) ?? [],
					arc_cursor: state.arc_cursor + slot,
				}
			},
		)

		{ positions: placed.positions, angles: placed.angles }
	}

	## Group undirected edges by their lower endpoint. Building each
	## chain backwards puts its edges in input order. Within that chain
	## the higher endpoint indexes a counter. A row stamp lets the next
	## chain reuse the counters without clearing the entire table.
	parallel_ranks : U64, List({ from : U64, to : U64 }) -> List({ rank : U64, count : U64 })
	parallel_ranks = |count, edges| {
		size = edges.len()
		if size < 2 {
			return List.repeat({ rank: 0, count: 1 }, size)
		}
		# Validation proves both endpoints fit the node tables.
		# Each link holds an edge index or the end marker size.
		var $heads = List.repeat(size, count)
		var $links = List.repeat(size, size)
		var $index = size
		while $index > 0 {
			$index = $index - 1
			edge = edges.get($index) ?? crash "missing edge"
			low = edge.from.min(edge.to)
			$links = $links.set($index, $heads.get(low) ?? size) ?? []
			$heads = $heads.set(low, $index) ?? []
		}
		var $counts = List.repeat({ row: count, value: 0.U64 }, count)
		var $ranks = List.repeat({ rank: 0.U64, count: 1.U64 }, size)
		for low in 0..<count {
			first = $heads.get(low) ?? size
			# A singleton row already has the default rank and count.
			if first < size and $links.get(first) != Ok(size) {
				$index = first
				while $index < size {
					edge = edges.get($index) ?? crash "invalid edge link"
					high = edge.from.max(edge.to)
					previous = $counts.get(high) ?? crash "invalid endpoint"
					rank = if previous.row == low {
						previous.value
					} else {
						0
					}
					$counts = $counts.set(high, { row: low, value: rank + 1 }) ?? []
					$ranks = $ranks.set($index, { rank, count: 1 }) ?? []
					$index = $links.get($index) ?? size
				}
				$index = first
				while $index < size {
					edge = edges.get($index) ?? crash "invalid edge link"
					total = ($counts.get(edge.from.max(edge.to)) ?? crash "invalid endpoint").value
					if total > 1 {
						rank = ($ranks.get($index) ?? crash "missing rank").rank
						$ranks = $ranks.set($index, { rank, count: total }) ?? []
					}
					$index = $links.get($index) ?? size
				}
			}
		}
		$ranks
	}

	## A smooth teardrop beside the node, pointing away from the ring's
	## center: two mirror-symmetric cubic segments that leave the node's
	## boundary along its own angle, round an apex, and close back on the
	## same boundary point — sized from the node's extent and the gap so
	## the loop clears the node deterministically.
	self_loop : { x : F64, y : F64 }, F64, { width : F64, height : F64 }, F64 -> Geom.Route
	self_loop = |center, angle, size, node_gap| {
		d = { x: Trig.cos(angle), y: Trig.sin(angle) }
		t = { x: 0 - Trig.sin(angle), y: Trig.cos(angle) }
		g = (CircularInternals.diagonal(size) + node_gap) / 8
		b = Geom.clip_to_node(center, size, { x: center.x + d.x, y: center.y + d.y })
		apex = { x: b.x + d.x * (4 * g), y: b.y + d.y * (4 * g) }
		Curves([
			{
				from: b,
				ctl_a: { x: b.x + d.x * (2 * g) + t.x * (2 * g), y: b.y + d.y * (2 * g) + t.y * (2 * g) },
				ctl_b: { x: apex.x + t.x * (2 * g), y: apex.y + t.y * (2 * g) },
				to: apex,
			},
			{
				from: apex,
				ctl_a: { x: apex.x - t.x * (2 * g), y: apex.y - t.y * (2 * g) },
				ctl_b: { x: b.x + d.x * (2 * g) - t.x * (2 * g), y: b.y + d.y * (2 * g) - t.y * (2 * g) },
				to: b,
			},
		])
	}

	## One route per edge, in spec order: straight boundary-to-boundary
	## lines, parallel edges bowed apart as cubic curves with deterministic
	## midpoint offsets, and self-loops as teardrop curves outside the ring.
	## Endpoints attach where the straight chord crosses each node's box.
	route_edges : List({ from : U64, to : U64 }), List({ x : F64, y : F64 }), List(F64), List({ width : F64, height : F64 }), F64 -> List(Geom.Route)
	route_edges = |edges, positions, angles, nodes, node_gap| {
		ranks = CircularInternals.parallel_ranks(nodes.len(), edges)
		edges.map_with_index(
			|edge, index| {
				from_point = positions.get(edge.from) ?? { x: 0, y: 0 }
				from_size = nodes.get(edge.from) ?? { width: 0, height: 0 }
				if edge.from == edge.to {
					CircularInternals.self_loop(from_point, angles.get(edge.from) ?? 0, from_size, node_gap)
				} else {
					to_point = positions.get(edge.to) ?? { x: 0, y: 0 }
					to_size = nodes.get(edge.to) ?? { width: 0, height: 0 }
					a = Geom.clip_to_node(from_point, from_size, to_point)
					b = Geom.clip_to_node(to_point, to_size, from_point)
					fan = ranks.get(index) ?? { rank: 0, count: 1 }
					if fan.count == 1 {
						Line(a, b)
					} else {
						# Fan geometry is computed in one canonical direction
						# (lower node index to higher) so that oppositely
						# directed parallel edges take distinct sides rather
						# than reversing both rank sign and normal sign into
						# the same physical bow; only the finished segment's
						# orientation follows the edge's own direction.
						is_reversed = edge.from > edge.to
						ca = if is_reversed {
							b
						} else {
							a
						}
						cb = if is_reversed {
							a
						} else {
							b
						}
						dx = cb.x - ca.x
						dy = cb.y - ca.y
						length = Geom.hypot(dx, dy)
						normal = if length > 0 {
							{ x: 0 - dy / length, y: dx / length }
						} else {
							{ x: 0, y: 0 - 1.0 }
						}
						offset = (fan.rank.to_f64() - (fan.count - 1).to_f64() / 2) * (node_gap / 2)
						# 4/3 makes the cubic pass through the offset midpoint at t = 1/2
						bow = offset * 4 / 3
						ctl_a = { x: ca.x + dx / 3 + normal.x * bow, y: ca.y + dy / 3 + normal.y * bow }
						ctl_b = { x: ca.x + dx * 2 / 3 + normal.x * bow, y: ca.y + dy * 2 / 3 + normal.y * bow }
						if is_reversed {
							Curves([{ from: cb, ctl_a: ctl_b, ctl_b: ctl_a, to: ca }])
						} else {
							Curves([{ from: ca, ctl_a, ctl_b, to: cb }])
						}
					}
				}
			},
		)
	}

	## Translates the finished drawing so the tight box over every node
	## extent and every route point sits with its top-left corner at the
	## origin.
	normalize : List({ x : F64, y : F64 }),
	List({ width : F64, height : F64 }),
	List(Geom.Route) -> {
		positions : List({ x : F64, y : F64 }),
		bounds : { x : F64, y : F64, width : F64, height : F64 },
		routes : List(Geom.Route),
	}
	normalize = |positions, nodes, routes| {
		box0 = match positions.get(0) {
			Ok(p) => {
				node = nodes.get(0) ?? { width: 0, height: 0 }
				{ min_x: p.x - node.width / 2, min_y: p.y - node.height / 2, max_x: p.x + node.width / 2, max_y: p.y + node.height / 2 }
			}

			Err(_) => { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
		}

		node_box = positions.fold_with_index(
			box0,
			|acc, p, index| {
				node = nodes.get(index) ?? { width: 0, height: 0 }
				{
					min_x: acc.min_x.min(p.x - node.width / 2),
					min_y: acc.min_y.min(p.y - node.height / 2),
					max_x: acc.max_x.max(p.x + node.width / 2),
					max_y: acc.max_y.max(p.y + node.height / 2),
				}
			},
		)

		extend = |acc, p| {
			min_x: acc.min_x.min(p.x),
			min_y: acc.min_y.min(p.y),
			max_x: acc.max_x.max(p.x),
			max_y: acc.max_y.max(p.y),
		}
		box = routes.fold(
			node_box,
			|acc, route|
				match route {
					Line(from, to) => extend(extend(acc, from), to)
					Polyline(points) => points.fold(acc, extend)
					# control points bound the curve by the convex-hull property
					Curves(segments) =>
						segments.fold(
							acc,
							|seg_acc, seg| extend(extend(extend(extend(seg_acc, seg.from), seg.ctl_a), seg.ctl_b), seg.to),
						)
				},
		)

		dx = 0 - box.min_x
		dy = 0 - box.min_y
		shift = |p| { x: p.x + dx, y: p.y + dy }

		{
			positions: positions.map(shift),
			bounds: { ..Geom.empty_bounds, width: box.max_x - box.min_x, height: box.max_y - box.min_y },
			routes: routes.map(
				|route| match route {
					Line(from, to) => Line(shift(from), shift(to))
					Polyline(points) => Polyline(points.map(shift))
					Curves(segments) =>
						Curves(
							segments.map(
								|seg| { from: shift(seg.from), ctl_a: shift(seg.ctl_a), ctl_b: shift(seg.ctl_b), to: shift(seg.to) },
							),
						)
				},
			),
		}
	}
}

## A validated and precomputed circular layout.
##
## `Circular` has no per-run arguments — its ordering criteria determine the
## drawing uniquely — so `build` computes the complete result once, and
## `run` only returns it.
CircularPrepared := { result : Graph.Result }.{
	round_cap : U64
	round_cap = 4

	build : Graph.Spec, Graph.CircularSettings -> [Ok(CircularPrepared), Err(List(Graph.Problem))]
	build = |spec, settings| {
		problems = CircularInternals.validation_problems(spec, settings)

		if !problems.is_empty() {
			Err(problems)
		} else {
			node_count = spec.nodes.len()
			adj = Paths.adjacency(node_count, spec.edges)
			sequence = CircularInternals.ring_order(adj)
			polished = CircularInternals.polish(sequence, adj, CircularPrepared.round_cap)
			ring = CircularInternals.place_on_ring(polished, spec.nodes, settings)
			routes = CircularInternals.route_edges(spec.edges, ring.positions, ring.angles, spec.nodes, settings.node_gap)
			normalized = CircularInternals.normalize(ring.positions, spec.nodes, routes)

			prepared : CircularPrepared
			prepared = {
				result: {
					layout: normalized,
					order: CircularInternals.seats_of(polished, node_count),
				},
			}
			Ok(prepared)
		}
	}

	run : CircularPrepared -> Graph.Result
	run = |prepared| prepared.result

	layout : Graph.Spec, Graph.CircularSettings -> [Ok(Graph.Result), Err(List(Graph.Problem))]
	layout = |spec, settings|
		match CircularPrepared.build(spec, settings) {
			Ok(prepared) => Ok(prepared.run())
			Err(problems) => Err(problems)
		}
}

## General-graph layouts for data whose meaning comes from connectivity: any
## sized graph, no structure claimed beyond nodes and edges. Four readings of
## the same input:
##
## - `layout_circular` — all nodes on one ring, neighbors seated together.
## - `layout_force` — organic clusters from a seeded physical simulation
##   (one-call form here; the `ForceLayout` module has the reusable
##   prepare/place/run surface, position hints, and pins).
## - `layout_stress` — drawn distances tracking graph distances (one-call
##   form here; the reusable surface is in `StressLayout`).
## - `layout_radial` — concentric rings by depth from a root (one-call
##   form here; the reusable surface is in `RadialLayout`).
##
## For repeated circular layouts of unchanged input, call `prepare_circular`
## once and pass the result to `layout_circular_prepared`.
Graph := [].{

	## The shared input every layout family consumes: sized nodes and the
	## edges between them. A node is identified by its index in `nodes` and
	## an edge by its index in `edges`; every output list aligns to those
	## orders.
	Spec : {
		nodes : List({ width : F64, height : F64 }),
		edges : List({ from : U64, to : U64 }),
	}

	## General-graph input is the shared spec itself.
	Input : Spec

	## Space between neighbors on the ring, where the first node sits
	## (radians), and which way around the ring the order runs. The radius
	## is derived from node extents and the gap, not configured.
	CircularSettings : {
		node_gap : F64,
		start_angle : F64,
		winding : [Clockwise, CounterClockwise],
	}

	## Invalid sizes, spacing, or edge endpoints found while checking input.
	Problem : [
		InvalidNodeWidth(U64),
		InvalidNodeHeight(U64),
		MissingEdgeStart(U64, U64),
		MissingEdgeEnd(U64, U64),
		InvalidNodeGap,
		InvalidStartAngle,
	]

	## Geometry plus each node's seat around the ring, counted from the
	## start angle in winding order.
	Result : {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		order : List(U64),
	}

	## The empty graph. Replace by record update.
	default_spec : Spec
	default_spec = { nodes: [], edges: [] }

	## General-graph input defaults to the empty spec.
	default_input : Input
	default_input = Graph.default_spec

	## Circular settings that produce a readable ring in common cases: the
	## first node sits at twelve o'clock and seats follow clockwise.
	default_circular_settings : CircularSettings
	default_circular_settings = { node_gap: 24, start_angle: 0 - Trig.tau / 4, winding: Clockwise }

	## Check the input and settings, then cache the layout they determine.
	prepare_circular : Input, CircularSettings -> [Ok(CircularPrepared), Err(List(Problem))]
	prepare_circular = |input, settings| CircularPrepared.build(input, settings)

	## Return the previously computed circular layout. This operation cannot
	## fail.
	layout_circular_prepared : CircularPrepared -> Result
	layout_circular_prepared = |prepared| prepared.run()

	## Check and lay out input in one call, read as a ring: every node on
	## one circle, neighbors seated together, crossings reduced.
	layout_circular : Input, CircularSettings -> [Ok(Result), Err(List(Problem))]
	layout_circular = |input, settings| CircularPrepared.layout(input, settings)

	## Force settings that produce a readable organic drawing in common
	## cases; see the `ForceLayout` module for what each dial changes.
	default_force_settings : {
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		opening_angle : F64,
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	}
	default_force_settings = ForceLayout.force_defaults

	## The default force run arguments: the fixed seed and no position hints.
	default_force_run : { seed : U32, hints : List({ x : F64, y : F64 }) }
	default_force_run = ForceLayout.force_default_run

	## Check and lay out input in one call, read organically: connected
	## nodes pull together, everything else pushes apart, and clusters
	## emerge from the balance. The seed selects among equally valid
	## drawings. For repeated layouts, position hints, or pinned nodes, use
	## the `ForceLayout` module's prepare/place/run surface.
	layout_force : Input,
	{
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		opening_angle : F64,
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	},
	{ seed : U32, hints : List({ x : F64, y : F64 }) } -> [
		Ok(
			{
				layout : {
					positions : List({ x : F64, y : F64 }),
					bounds : { x : F64, y : F64, width : F64, height : F64 },
					routes : List(Geom.Route),
				},
				components : List(U64),
				convergence : { iterations : U64, converged : Bool },
			},
		),
		Err(
			List(
				[
					InvalidNodeWidth(U64),
					InvalidNodeHeight(U64),
					MissingEdgeStart(U64, U64),
					MissingEdgeEnd(U64, U64),
					InvalidNodeGap,
					InvalidRepulsion,
					InvalidGravity,
					InvalidOpeningAngle,
					InvalidTolerance,
					MissingPin(U64),
					InvalidPin(U64),
				],
			),
		),
	]
	layout_force = |input, settings, run_args| ForceLayout.layout_force(input, settings, run_args)

	## The default `Exact` mode uses distances between every pair of nodes
	## in each connected component. Trees and simple cycles need linear
	## space for these distances. Other components can need one entry per
	## pair. To reduce work on large components, use `Pivots(k)` to measure
	## distances from at most `k` representative nodes.
	default_stress_settings : {
		node_gap : F64,
		mode : [Exact, Pivots(U64)],
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	}
	default_stress_settings = StressLayout.stress_defaults

	## The default stress run arguments: the fixed seed and no position
	## hints.
	default_stress_run : { seed : U32, hints : List({ x : F64, y : F64 }) }
	default_stress_run = StressLayout.stress_default_run

	## Check and lay out input in one call, read metrically: how far apart
	## two nodes are drawn tracks how far apart they are in the graph. For
	## repeated layouts, position hints, or pinned nodes, use the
	## `StressLayout` module's prepare/place/run surface.
	layout_stress : Input,
	{
		node_gap : F64,
		mode : [Exact, Pivots(U64)],
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	},
	{ seed : U32, hints : List({ x : F64, y : F64 }) } -> [
		Ok(
			{
				layout : {
					positions : List({ x : F64, y : F64 }),
					bounds : { x : F64, y : F64, width : F64, height : F64 },
					routes : List(Geom.Route),
				},
				components : List(U64),
				convergence : { iterations : U64, converged : Bool },
			},
		),
		Err(
			List(
				[
					InvalidNodeWidth(U64),
					InvalidNodeHeight(U64),
					MissingEdgeStart(U64, U64),
					MissingEdgeEnd(U64, U64),
					InvalidNodeGap,
					InvalidPivotCount,
					InvalidTolerance,
					MissingPin(U64),
					InvalidPin(U64),
				],
			),
		),
	]
	layout_stress = |input, settings, run_args| StressLayout.layout_stress(input, settings, run_args)

	## Radial settings that produce a readable ringed drawing in common
	## cases; see the `RadialLayout` module for what each dial changes.
	default_radial_settings : {
		root : [Auto, Node(U64)],
		ring_gap : F64,
		node_gap : F64,
		start_angle : F64,
		winding : [Clockwise, CounterClockwise],
	}
	default_radial_settings = RadialLayout.radial_defaults

	## Check and lay out input in one call, read as centrality: concentric
	## rings by depth from a root, everything oriented around one thing.
	## For the reusable prepare/run surface, use the `RadialLayout` module.
	layout_radial : Input,
	{
		root : [Auto, Node(U64)],
		ring_gap : F64,
		node_gap : F64,
		start_angle : F64,
		winding : [Clockwise, CounterClockwise],
	} -> [
		Ok(
			{
				layout : {
					positions : List({ x : F64, y : F64 }),
					bounds : { x : F64, y : F64, width : F64, height : F64 },
					routes : List(Geom.Route),
				},
				rings : List(U64),
				components : List(U64),
			},
		),
		Err(
			List(
				[
					InvalidNodeWidth(U64),
					InvalidNodeHeight(U64),
					MissingEdgeStart(U64, U64),
					MissingEdgeEnd(U64, U64),
					InvalidRingGap,
					InvalidNodeGap,
					InvalidStartAngle,
					InvalidRoot(U64),
				],
			),
		),
	]
	layout_radial = |input, settings| RadialLayout.layout_radial(input, settings)
}

## The empty graph has a defined circular layout: no positions, no routes,
## zero-size bounds at the origin.
expect Graph.layout_circular(Graph.default_input, Graph.default_circular_settings) == Ok({
	layout: { positions: [], bounds: Geom.empty_bounds, routes: [] },
	order: [],
})

## A single node sits centered on itself at the origin.
expect {
	spec = { ..Graph.default_spec, nodes: [{ width: 10, height: 6 }] }
	match Graph.layout_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) => {
			p = result.layout.positions.get(0) ?? Geom.point(0, 0)
			(p.x - 5).abs() < 1e-9 and (p.y - 3).abs() < 1e-9 and result.order == [0]
		}
	}
}

## Affinity ordering recovers a cycle: every edge of a six-cycle joins two
## nodes seated next to each other on the ring.
expect {
	nodes = List.repeat({ width: 10, height: 10 }, 6)
	edges = [
		{ from: 0, to: 1 },
		{ from: 1, to: 2 },
		{ from: 2, to: 3 },
		{ from: 3, to: 4 },
		{ from: 4, to: 5 },
		{ from: 5, to: 0 },
	]
	match Graph.layout_circular({ nodes, edges }, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) =>
			edges.all(
				|edge| {
					a = result.order.get(edge.from) ?? 0
					b = result.order.get(edge.to) ?? 0
					gap = (a + 6 - b) % 6
					gap == 1 or gap == 5
				},
			)
	}
}

## Equal nodes sit equidistant from the ring's center.
expect {
	nodes = List.repeat({ width: 8, height: 8 }, 5)
	edges = [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }]
	match Graph.layout_circular({ nodes, edges }, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) => {
			count = result.layout.positions.len().to_f64()
			center_x = result.layout.positions.fold(0, |acc, p| acc + p.x) / count
			center_y = result.layout.positions.fold(0, |acc, p| acc + p.y) / count
			first = result.layout.positions.get(0) ?? Geom.point(0, 0)
			first_r = ((first.x - center_x) * (first.x - center_x) + (first.y - center_y) * (first.y - center_y)).sqrt()
			result.layout.positions.all(
				|p| {
					r = ((p.x - center_x) * (p.x - center_x) + (p.y - center_y) * (p.y - center_y)).sqrt()
					(r - first_r).abs() < 1e-9
				},
			)
		}
	}
}

## A self-loop routes as a smooth closed teardrop beside its node: exactly
## two cubic segments of finite points that start and end at the same point
## on the node's boundary.
expect {
	spec = { nodes: [{ width: 10, height: 10 }], edges: [{ from: 0, to: 0 }] }
	match Graph.layout_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) =>
			match result.layout.routes.get(0) {
				Ok(Curves(segments)) => {
					zero = Geom.point(0, 0)
					fallback = { from: zero, ctl_a: zero, ctl_b: zero, to: zero }
					first = segments.get(0) ?? fallback
					last = segments.get(1) ?? fallback
					finite = segments.all(
						|seg| [seg.from, seg.ctl_a, seg.ctl_b, seg.to].all(
							|p| F64.is_finite(p.x) and F64.is_finite(p.y),
						),
					)
					center = result.layout.positions.get(0) ?? zero
					dx = (first.from.x - center.x).abs()
					dy = (first.from.y - center.y).abs()
					on_boundary =
						((dx - 5).abs() < 1e-9 and dy <= 5 + 1e-9)
							or ((dy - 5).abs() < 1e-9 and dx <= 5 + 1e-9)
					segments.len() == 2 and finite and last.to == first.from and on_boundary
				}

				_ => False
			}
	}
}

## Parallel edges fan apart: two edges over the same pair take different
## cubic bows, offset to opposite sides.
expect
	CircularInternals.parallel_ranks(
		4,
		[
			{ from: 0, to: 1 },
			{ from: 2, to: 3 },
			{ from: 1, to: 0 },
			{ from: 0, to: 1 },
			{ from: 3, to: 2 },
		],
	)
		== [
			{ rank: 0, count: 3 },
			{ rank: 0, count: 2 },
			{ rank: 1, count: 3 },
			{ rank: 2, count: 3 },
			{ rank: 1, count: 2 },
		]

expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }, { from: 0, to: 1 }],
	}
	match Graph.layout_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) =>
			match (result.layout.routes.get(0), result.layout.routes.get(1)) {
				(Ok(Curves(a)), Ok(Curves(b))) => a != b
				_ => False
			}
	}
}

## Oppositely directed parallel edges also fan to distinct sides: reversing
## one edge's direction must not fold its bow onto the other's, so the
## second route is not merely the first traversed backwards.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }, { from: 1, to: 0 }],
	}
	match Graph.layout_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) =>
			match (result.layout.routes.get(0), result.layout.routes.get(1)) {
				(Ok(Curves([seg_a])), Ok(Curves([seg_b]))) => {
					backwards = { from: seg_a.to, ctl_a: seg_a.ctl_b, ctl_b: seg_a.ctl_a, to: seg_a.from }
					seg_b != backwards and seg_b.from == seg_a.to and seg_b.to == seg_a.from
				}

				_ => False
			}
	}
}

## Adjacent nodes clear each other by at least their required distance even
## on tiny rings, where equal arc spacing alone would overlap them: centers
## sit a chord apart, and the radius grows until the chord suffices.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [],
	}
	settings = { ..Graph.default_circular_settings, node_gap: 0 }
	match Graph.layout_circular(spec, settings) {
		Err(_) => False
		Ok(result) => {
			a = result.layout.positions.get(0) ?? Geom.point(0, 0)
			b = result.layout.positions.get(1) ?? Geom.point(0, 0)
			distance = Geom.hypot(b.x - a.x, b.y - a.y)
			distance + 1e-9 >= Geom.hypot(10, 10)
		}
	}
}

## Extreme finite sizes stay finite: the diagonal is computed without
## squaring the raw dimensions, so near-maximum nodes do not overflow the
## geometry to infinity.
expect {
	spec = {
		nodes: [{ width: 1.0e300, height: 1.0e300 }, { width: 1.0e300, height: 1.0e300 }],
		edges: [{ from: 0, to: 1 }],
	}
	match Graph.layout_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) =>
			result.layout.positions.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
				and F64.is_finite(result.layout.bounds.width)
				and F64.is_finite(result.layout.bounds.height)
	}
}

## A chord's endpoints attach to the node boundaries, not the centers: each
## endpoint sits exactly on its own node's box, at the half-extent on the
## exit axis and within the half-extent on the other.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }],
	}
	match Graph.layout_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(result) => {
			on_boundary = |p, c| {
				dx = (p.x - c.x).abs()
				dy = (p.y - c.y).abs()
				((dx - 5).abs() < 1e-9 and dy <= 5 + 1e-9)
					or ((dy - 5).abs() < 1e-9 and dx <= 5 + 1e-9)
			}
			c0 = result.layout.positions.get(0) ?? Geom.point(0, 0)
			c1 = result.layout.positions.get(1) ?? Geom.point(0, 0)
			match result.layout.routes.get(0) {
				Ok(Line(a, b)) => on_boundary(a, c0) and on_boundary(b, c1)
				_ => False
			}
		}
	}
}

## Circular `build` reports every independent problem it finds, across both
## the input and the settings.
expect {
	spec = {
		nodes: [{ width: -1, height: 3 }],
		edges: [{ from: 0, to: 2 }],
	}
	settings = { ..Graph.default_circular_settings, node_gap: -4, start_angle: F64.infinity }

	match Graph.prepare_circular(spec, settings) {
		Ok(_) => False
		Err(problems) => problems == [
			InvalidNodeWidth(0),
			MissingEdgeEnd(0, 2),
			InvalidNodeGap,
			InvalidStartAngle,
		]
	}
}

## The one-shot circular API is exactly build followed by run.
expect {
	spec = {
		nodes: [{ width: 8, height: 4 }, { width: 8, height: 4 }],
		edges: [{ from: 0, to: 1 }],
	}
	match Graph.prepare_circular(spec, Graph.default_circular_settings) {
		Err(_) => False
		Ok(prepared) => Graph.layout_circular(spec, Graph.default_circular_settings) == Ok(prepared.run())
	}
}

## Identical input and settings produce identical circular output.
expect {
	spec = {
		nodes: List.repeat({ width: 12, height: 8 }, 7),
		edges: [
			{ from: 0, to: 1 },
			{ from: 0, to: 2 },
			{ from: 1, to: 3 },
			{ from: 2, to: 4 },
			{ from: 4, to: 5 },
			{ from: 5, to: 6 },
			{ from: 6, to: 0 },
		],
	}
	Graph.layout_circular(spec, Graph.default_circular_settings) == Graph.layout_circular(spec, Graph.default_circular_settings)
}

## The one-call force layout is exactly the ForceLayout module's: same
## validation, same geometry, bit for bit.
expect {
	spec = {
		nodes: List.repeat({ width: 20, height: 20 }, 4),
		edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 0 }],
	}
	Graph.layout_force(spec, Graph.default_force_settings, Graph.default_force_run)
		== ForceLayout.layout_force(spec, ForceLayout.force_defaults, ForceLayout.force_default_run)
}

## The one-call stress layout is exactly the StressLayout module's.
expect {
	spec = {
		nodes: List.repeat({ width: 20, height: 20 }, 3),
		edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
	}
	Graph.layout_stress(spec, Graph.default_stress_settings, Graph.default_stress_run)
		== StressLayout.layout_stress(spec, StressLayout.stress_defaults, StressLayout.stress_default_run)
}

## Force and stress one-shots report aggregated problems through Graph.
expect {
	bad = { nodes: [{ width: 0 - 1.0, height: 2 }], edges: [{ from: 0, to: 5 }] }
	force_err = match Graph.layout_force(bad, Graph.default_force_settings, Graph.default_force_run) {
		Err(problems) => problems.len() >= 2
		Ok(_) => False
	}
	stress_err = match Graph.layout_stress(bad, Graph.default_stress_settings, Graph.default_stress_run) {
		Err(problems) => problems.len() >= 2
		Ok(_) => False
	}
	force_err and stress_err
}

## The one-call radial layout is exactly the RadialLayout module's.
expect {
	spec = {
		nodes: List.repeat({ width: 20, height: 20 }, 5),
		edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }, { from: 0, to: 4 }],
	}
	Graph.layout_radial(spec, Graph.default_radial_settings)
		== RadialLayout.layout_radial(spec, RadialLayout.radial_defaults)
}

## Parallel copies determine affinity, self-loops do not. On exhaustion,
## resume at the highest remaining degree, then take isolates by index.
expect {
	adj = Paths.adjacency(7, [{ from: 1, to: 2 }, { from: 1, to: 3 }, { from: 3, to: 1 }, { from: 5, to: 4 }, { from: 6, to: 6 }])
	CircularInternals.ring_order(adj) == [1, 3, 2, 4, 5, 0, 6]
}

## The wraparound swap removes a crossing. A shared endpoint never
## contributes, even if the pair also has parallel edges.
expect {
	seats = [0.U64, 1, 2, 3]
	crossing = Paths.adjacency(4, [{ from: 3, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }])
	shared = Paths.adjacency(4, [{ from: 3, to: 1 }, { from: 0, to: 1 }, { from: 1, to: 0 }])
	CircularInternals.is_improving_swap(crossing, seats, 3, 0)
		and !CircularInternals.is_improving_swap(shared, seats, 3, 0)
		and !CircularInternals.is_improving_swap(crossing, [3, 1, 2, 0], 0, 3)
}

## Move a hub across every seat, up to the wraparound comparison. Keep
## duplicate chords and endpoints shared with both neighbors. Every
## indexed comparison must agree with testing each chord pair directly.
expect {
	count = 12.U64
	hub = [8.U64, 2, 4, 2, 4, 11, 9, 4, 3, 2, 7, 4, 6, 8, 1, 2, 10, 4, 8, 8].map(|i| { from: 0.U64, to: i })
	rim = CircularInternals.indices_up_to(count - 1).map(|i| { from: i + 1, to: (i + 5) % (count - 1) + 1 })
	adj = Paths.adjacency(count, hub.concat(rim))
	initial = CircularInternals.indices_up_to(count)
	keys = CircularInternals.neighbor_keys(adj, initial, 0, 0)
	initial.all(
		|seat| {
			seats = initial.map(
				|i| if i == 0 {
					seat
				} else if i <= seat {
					i - 1
				} else {
					i
				},
			)
			next = seat % (count - 1) + 1
			CircularInternals.indexed_swap(adj, seats, 0, next, seat, seat % (count - 1), keys)
				== CircularInternals.is_improving_swap(adj, seats, 0, next)
		},
	)
}

## Opposite directions share a counter, but two rows can use the
## same upper endpoint without sharing counts. Include a loop and
## a singleton row between repeated pairs.
expect {
	edges = [{ from: 0, to: 4 }, { from: 4, to: 2 }, { from: 1, to: 4 }, { from: 4, to: 0 }, { from: 2, to: 2 }, { from: 2, to: 4 }]
	CircularInternals.parallel_ranks(5, edges) == [
		{ rank: 0, count: 2 },
		{ rank: 0, count: 2 },
		{ rank: 0, count: 1 },
		{ rank: 1, count: 2 },
		{ rank: 0, count: 1 },
		{ rank: 1, count: 2 },
	]
}

## Both index representations count each parallel chord. The first
## seat follows the hub across the wraparound and the last key can
## reach the final prefix slot.
expect {
	check = |n| {
		edges = [1.U64, n - 2, 0, 1, 0].map(|to| { from: n - 1, to })
		adj = Paths.adjacency(n, edges)
		keys = CircularInternals.neighbor_keys(adj, CircularInternals.indices_up_to(n), n - 1, n - 1)
		[0.U64, 1, 2, n - 2, n - 1].map(|k| CircularInternals.lower_bound(keys, k)) == [0, 2, 4, 4, 5]
	}
	check(20.U64) and check(200.U64)
}
