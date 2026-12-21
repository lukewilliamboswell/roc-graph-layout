import Geom
import Rand
import Quadtree
import Paths
import Pack
import EdgeRoutes
import Overlap
import RouteSort

## Internal machinery behind `Graph.Force`: joint validation, derived ideal
## edge lengths, deterministic greedy coarsening for multilevel refinement,
## seeded scatter and prolongation, the Barnes-Hut spring iteration, and
## component packing.
##
## Everything here is deterministic: nodes, edges, levels, and components
## are walked in index order, all randomness flows through one `Rand.State`
## threaded in a fixed order, and every division has a guarded denominator
## so no NaN or infinity escapes.
ForceInternals :: {}.{

	## `[0, 1, .., n - 1]`, the building block for walking a bounded range.
	indices_up_to : U64 -> List(U64)
	indices_up_to = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## Fraction of the spring error `(distance - ideal)` each endpoint moves
	## per iteration, before the temperature cap.
	spring_strength : F64
	spring_strength = 0.5

	## Internal multiplier on the caller's `repulsion * k^2` repulsion
	## scaling. 0.1 is chosen so a single connected pair at default settings
	## settles about 9% above its ideal length ((1 + sqrt(1.4)) / 2 of it),
	## keeping edge lengths near their ideals while still spreading
	## non-adjacent nodes.
	repulsion_strength : F64
	repulsion_strength = 0.1

	## Geometric cooling per refinement iteration: each level's temperature
	## starts at the global scale `k` and shrinks by this factor.
	cooling : F64
	cooling = 0.95

	## Coarsening stops once a level has at most this many nodes.
	coarsest_size : U64
	coarsest_size = 8

	## Prolongation jitter, as a fraction of `k`: children of a merged
	## coarse node start at their parent's position plus this much seeded
	## offset, so they never start exactly coincident.
	prolong_jitter : F64
	prolong_jitter = 0.02

	## Escape jitter, as a fraction of `k`: applied when a node's net force
	## is exactly zero while it coincides with another node, so coincident
	## nodes always separate. Deliberately larger than the default movement
	## tolerance so a separating step is not mistaken for convergence.
	escape_jitter : F64
	escape_jitter = 0.2

	## Joint validation: every independent problem in one pass, in input
	## order — node sizes, then edge endpoints, then each settings field,
	## then pins (a pin can be both missing and invalid; both are reported).
	validation_problems : List({ width : F64, height : F64 }), List({ from : U64, to : U64 }), ForceInternals.Settings -> List(ForcePrepared.Problem)
	validation_problems = |nodes, edges, settings| {
		node_problems = nodes.fold_with_index(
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

		edge_problems = edges.fold_with_index(
			node_problems,
			|problems, edge, index| {
				from_problems = if edge.from >= nodes.len() {
					problems.append(MissingEdgeStart(index, edge.from))
				} else {
					problems
				}

				if edge.to >= nodes.len() {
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
		repulsion_problems = if !F64.is_finite(settings.repulsion) or settings.repulsion <= 0 {
			gap_problems.append(InvalidRepulsion)
		} else {
			gap_problems
		}
		gravity_problems = if !F64.is_finite(settings.gravity) or settings.gravity < 0 {
			repulsion_problems.append(InvalidGravity)
		} else {
			repulsion_problems
		}
		angle_problems = if !F64.is_finite(settings.opening_angle) or settings.opening_angle < 0 {
			gravity_problems.append(InvalidOpeningAngle)
		} else {
			gravity_problems
		}
		tolerance_problems = if !F64.is_finite(settings.tolerance) or settings.tolerance <= 0 {
			angle_problems.append(InvalidTolerance)
		} else {
			angle_problems
		}

		settings.pins.fold_with_index(
			tolerance_problems,
			|problems, pin, index| {
				missing_problems = if pin.node >= nodes.len() {
					problems.append(MissingPin(index))
				} else {
					problems
				}

				if !F64.is_finite(pin.x) or !F64.is_finite(pin.y) {
					missing_problems.append(InvalidPin(index))
				} else {
					missing_problems
				}
			},
		)
	}

	## Per-edge ideal length: the mean of the endpoint diagonals plus the
	## configured gap. Zero-size endpoints contribute nothing, so point
	## nodes get pure `node_gap` spacing.
	ideal_lengths : List({ width : F64, height : F64 }), List({ from : U64, to : U64 }), F64 -> List(F64)
	ideal_lengths = |nodes, edges, node_gap|
		edges.map(
			|edge| {
				from = nodes.get(edge.from) ?? { width: 0, height: 0 }
				to = nodes.get(edge.to) ?? { width: 0, height: 0 }
				ideal = EdgeRoutes.diagonal(from) / 2 + EdgeRoutes.diagonal(to) / 2 + node_gap
				# derived geometry saturates rather than overflowing to
				# infinity: finite accepted input produces finite output
				if F64.is_finite(ideal) {
					ideal
				} else {
					F64.highest
				}
			},
		)

	## The simulation's global length scale `k`: the running mean of the
	## ideal lengths (computed incrementally, so it cannot overflow), or
	## `node_gap` for an edgeless graph, with a floor of 1 so temperatures
	## and thresholds stay meaningful even when every size and gap is zero.
	scale_of : List(F64), F64 -> F64
	scale_of = |ideals, node_gap| {
		raw = if ideals.is_empty() {
			node_gap
		} else {
			ideals.fold_with_index(
				0.0,
				|mean, ideal, index| mean + (ideal - mean) / (index + 1).to_f64(),
			)
		}

		if raw > 0 {
			raw
		} else {
			1
		}
	}

	## Per-node pin lookup from the pin list. A node pinned more than once
	## takes its last pin. Validation has checked every node index.
	pin_map_of : U64, List({ node : U64, x : F64, y : F64 }) -> List([Pin({ x : F64, y : F64 }), Free])
	pin_map_of = |node_count, pins|
		pins.fold(
			List.repeat(Free, node_count),
			|acc, pin| acc.set(pin.node, Pin({ x: pin.x, y: pin.y })) ?? [],
		)

	is_pinned : List([Pin({ x : F64, y : F64 }), Free]), U64 -> Bool
	is_pinned = |pins, index|
		match pins.get(index) ?? Free {
			Pin(_) => True
			Free => False
		}

	## One multilevel graph level: sizes, springs (attraction edges with
	## ideal lengths), pins, and — on coarse levels — `parent_of`, mapping
	## each node of the next finer level to its node here. The finest level
	## carries an empty `parent_of`.
	Level : {
		sizes : List({ width : F64, height : F64 }),
		springs : List({ u : U64, v : U64, ideal : F64 }),
		pins : List([Pin({ x : F64, y : F64 }), Free]),
		parent_of : List(U64),
	}

	## One deterministic coarsening round by greedy matching: walk nodes by
	## index and match each unmatched, unpinned node with its first
	## unmatched, unpinned neighbor in adjacency order; everything else
	## carries over solo. A merged pair becomes the square of equivalent
	## area (side `sqrt(area_a + area_b)`); solo nodes keep their rectangle.
	## Pinned nodes are never merged, so pins map one-to-one through every
	## level. Coarse springs are the fine springs with both endpoints
	## mapped, intra-pair springs dropped, and ideals recomputed from the
	## coarse sizes. Returns `Stop` when the round shrinks the level by
	## less than 10%.
	coarsen_once : ForceInternals.Level, F64 -> [Coarser(ForceInternals.Level), Stop]
	coarsen_once = |level, node_gap| {
		n = level.sizes.len()
		none = U64.highest
		adj = Paths.adjacency(n, level.springs.map(|s| { from: s.u, to: s.v }))

		# Match the first eligible neighbor in input order. All indices
		# come from this level and its validated adjacency. Each pair
		# eliminates exactly one node, so we know whether to keep the
		# level before allocating its parent map.
		var $mates = List.repeat(none, n)
		var $count = n
		for i in 0..<n {
			if ($mates.get(i) ?? none) == none and !ForceInternals.is_pinned(level.pins, i) {
				start = adj.offsets.get(i) ?? 0
				stop = adj.offsets.get(i + 1) ?? 0
				for slot in start..<stop {
					j = adj.neighbors.get(slot) ?? crash "missing matching neighbor"
					if j != i and ($mates.get(j) ?? none) == none and !ForceInternals.is_pinned(level.pins, j) {
						$mates = ($mates.set(i, j) ?? []).set(j, i) ?? []
						$count = $count - 1
						break
					}
				}
			}
		}

		if $count * 10 > n * 9 {
			Stop
		} else {
			# Allocate each parent at its first member. Its mate, if any,
			# is already assigned when the scan reaches the higher index.
			var $members = List.with_capacity($count)
			var $parents = List.repeat(0.U64, n)
			for i in 0..<n {
				mate = $mates.get(i) ?? none
				if i < mate {
					parent = $members.len()
					$members = $members.append({ first: i, second: mate })
					$parents = $parents.set(i, parent) ?? []
					if mate != none {
						$parents = $parents.set(mate, parent) ?? []
					}
				}
			}
			members = $members
			parents = $parents
			sizes = members.map(
				|entry| {
					a = level.sizes.get(entry.first) ?? { width: 0, height: 0 }
					if entry.second == none {
						a
					} else {
						b = level.sizes.get(entry.second) ?? { width: 0, height: 0 }
						side = (a.width * a.height + b.width * b.height).sqrt()
						{ width: side, height: side }
					}
				},
			)
			pins = members.map(
				|entry|
					if entry.second == none {
						level.pins.get(entry.first) ?? Free
					} else {
						Free
					},
			)
			springs = level.springs.fold(
				[],
				|acc, s| {
					cu = parents.get(s.u) ?? 0
					cv = parents.get(s.v) ?? 0
					if cu == cv {
						acc
					} else {
						size_u = sizes.get(cu) ?? { width: 0, height: 0 }
						size_v = sizes.get(cv) ?? { width: 0, height: 0 }
						acc.append({ u: cu, v: cv, ideal: (EdgeRoutes.diagonal(size_u) + EdgeRoutes.diagonal(size_v)) / 2 + node_gap })
					}
				},
			)

			Coarser({ sizes, springs, pins, parent_of: parents })
		}
	}

	## The multilevel hierarchy, finest first, coarsest last. Fuel bounds
	## the recursion; every accepted round shrinks the level by at least
	## 10%, so the chain is logarithmic in practice.
	build_levels : ForceInternals.Level, F64, U64 -> List(ForceInternals.Level)
	build_levels = |level, node_gap, fuel|
		if fuel == 0 or level.sizes.len() <= ForceInternals.coarsest_size {
			[level]
		} else {
			match ForceInternals.coarsen_once(level, node_gap) {
				Stop => [level]
				Coarser(next) => [level].concat(ForceInternals.build_levels(next, node_gap, fuel - 1))
			}
		}

	## Where a fresh component's seeded scatter is centered: the centroid
	## of its pinned positions, or the origin when nothing is pinned.
	pin_anchor : List([Pin({ x : F64, y : F64 }), Free]) -> { x : F64, y : F64 }
	pin_anchor = |pins| {
		total = pins.fold(
			{ x: 0.0, y: 0.0, count: 0.0 },
			|acc, slot|
				match slot {
					Pin(p) => { x: acc.x + p.x, y: acc.y + p.y, count: acc.count + 1 }
					Free => acc
				},
		)
		if total.count > 0 {
			{ x: total.x / total.count, y: total.y / total.count }
		} else {
			{ x: 0, y: 0 }
		}
	}

	## Seeded scatter for the coarsest level: each free node draws two unit
	## doubles, in index order, and lands uniformly in a square of half
	## side `k * sqrt(count)` around the anchor. Pinned nodes sit at their
	## pins and draw nothing.
	scatter : U64, List([Pin({ x : F64, y : F64 }), Free]), F64, { x : F64, y : F64 }, Rand.State -> { positions : List({ x : F64, y : F64 }), rand : Rand.State }
	scatter = |count, pins, k, anchor, rand0| {
		raw_radius = k * count.to_f64().sqrt()
		# derived scale saturates rather than overflowing to infinity
		radius = if F64.is_finite(raw_radius) {
			raw_radius
		} else {
			F64.highest
		}
		ForceInternals.indices_up_to(count).fold(
			{ positions: [], rand: rand0 },
			|st, i|
				match pins.get(i) ?? Free {
					Pin(p) => { positions: st.positions.append({ x: p.x, y: p.y }), rand: st.rand }
					Free => {
						a = Rand.step_unit_f64(st.rand)
						b = Rand.step_unit_f64(a.state)
						{
							positions: st.positions.append({
								x: anchor.x + (a.value - 0.5) * 2 * radius,
								y: anchor.y + (b.value - 0.5) * 2 * radius,
							}),
							rand: b.state,
						}
					}
				},
		)
	}

	## Positions for a finer level from its coarser parents': pinned nodes
	## sit at their pins; every other node starts at its parent's position
	## plus a tiny seeded jitter (two unit doubles, index order) so the two
	## children of a merged pair never start exactly coincident.
	prolong : List({ x : F64, y : F64 }), List(U64), List([Pin({ x : F64, y : F64 }), Free]), F64, Rand.State -> { positions : List({ x : F64, y : F64 }), rand : Rand.State }
	prolong = |coarse_positions, parent_of, pins, k, rand0|
		parent_of.fold_with_index(
			{ positions: [], rand: rand0 },
			|st, cid, i|
				match pins.get(i) ?? Free {
					Pin(p) => { positions: st.positions.append({ x: p.x, y: p.y }), rand: st.rand }
					Free => {
						parent = coarse_positions.get(cid) ?? { x: 0, y: 0 }
						a = Rand.step_unit_f64(st.rand)
						b = Rand.step_unit_f64(a.state)
						jitter = k * ForceInternals.prolong_jitter
						{
							positions: st.positions.append({
								x: parent.x + (a.value - 0.5) * jitter,
								y: parent.y + (b.value - 0.5) * jitter,
							}),
							rand: b.state,
						}
					}
				},
		)

	## Overwrite pinned slots with their pin positions, leaving free nodes
	## where they are — how a hinted start still holds pins exactly.
	apply_pins : List({ x : F64, y : F64 }), List([Pin({ x : F64, y : F64 }), Free]) -> List({ x : F64, y : F64 })
	apply_pins = |positions, pins|
		positions.map_with_index(
			|p, i|
				match pins.get(i) ?? Free {
					Pin(q) => { x: q.x, y: q.y }
					Free => p
				},
		)

	## Replace a non-finite force component with a bounded stand-in: the
	## temperature with the overflowing force's sign, or zero for NaN. The
	## temperature cap then keeps the move finite, so extreme-but-valid
	## inputs cannot leak NaN or infinity into positions.
	sanitize : F64, F64 -> F64
	sanitize = |value, temp|
		if F64.is_finite(value) {
			value
		} else if value > 0 {
			temp
		} else if value < 0 {
			0 - temp
		} else {
			0
		}

	## Stable coordinate sorts group equal points in bounded passes.
	## One pass suffices if all positions lie on a horizontal or vertical line.
	position_order : List({ x : F64, y : F64 }) -> List(U64)
	position_order = |positions| {
		first = positions.first() ?? { x: 0, y: 0 }
		if positions.all(|p| p.y == first.y) {
			return RouteSort.by_value(positions.map(|p| p.x))
		}
		by_y = RouteSort.by_value(positions.map(|p| p.y))
		if positions.all(|p| p.x == first.x) {
			return by_y
		}
		xs = by_y.map(|i| (positions.get(i) ?? crash "position index").x)
		RouteSort.by_value(xs).map(|i| by_y.get(i) ?? crash "coordinate index")
	}

	# Large, scattered queries revisit many of the same cells. Sweep
	# horizontal strips in x order to keep nearby paths in cache. Only
	# the query order changes. Each point still sees the original tree.
	spatial_order : Quadtree.Tree, List({ x : F64, y : F64 }) -> List(U64)
	spatial_order = |tree, positions| {
		if positions.len() < 1024 or tree.cells.len() <= 5 or tree.line != Plane {
			return []
		}
		root = tree.cells.first() ?? return []
		if !(root.half > 0 and root.half.is_finite() and root.center_x.is_finite() and root.center_y.is_finite()) {
			return []
		}
		# Both normalized coordinates span [-1, 1]. A stride of three
		# keeps the end of one strip before the start of the next.
		side = positions.len().to_f64().sqrt()
		keys = positions.map(
			|p| {
				row = (((p.y - root.center_y) / root.half + 1) * side).to_u64_wrap()
				row.to_f64() * 3 + (p.x - root.center_x) / root.half
			},
		)
		RouteSort.by_value(keys)
	}

	# Signed zeros can produce different force bits.
	same_position : { x : F64, y : F64 }, { x : F64, y : F64 } -> Bool
	same_position = |a, b| a.x.to_bits() == b.x.to_bits() and a.y.to_bits() == b.y.to_bits()

	## The tree and opening angle are fixed throughout one iteration. Free
	## nodes at identical coordinates therefore see the same repulsion.
	## Evaluate those queries together, then restore source order before
	## applying springs, gravity and seeded jitter. With no shared
	## leaves, reorder only when it helps cache locality.
	grouped_repulsions : Quadtree.Tree, List({ x : F64, y : F64 }), List([Pin({ x : F64, y : F64 }), Free]), F64 -> List({ x : F64, y : F64 })
	grouped_repulsions = |tree, positions, pins, theta| {
		order = if Quadtree.can_group_queries(tree) {
			ForceInternals.position_order(positions)
		} else {
			ForceInternals.spatial_order(tree, positions)
		}
		# Pairing pays for long walks. Keep the usual cache for small
		# trees, many ties, or wide opening angles.
		long_walks = positions.len() >= 128 and tree.cells.len() >= positions.len() // 4 and theta <= 1
		if tree.line != Plane and long_walks {
			pinned = pins.count_if(
				|pin| match pin {
					Free => False
					Pin(_) => True
				},
			)
			queries = positions.len() - pinned
			if pinned == 0 or (theta == 0 and queries > 1) {
				var $pairs = Quadtree.line_queries(tree, { positions, order, theta }, queries)
				if !$pairs.is_empty() {
					# Pins contribute mass to every sum. Their own slots stay
					# zero, just as for individually evaluated queries below.
					if pinned > 0 {
						for i in 0..<positions.len() {
							if ForceInternals.is_pinned(pins, i) {
								$pairs = $pairs.set(i, { x: 0.F64, y: 0.F64 }) ?? []
							}
						}
					}
					return $pairs
				}
			}
		}
		if order.is_empty() {
			return []
		}
		zero = { x: 0.0, y: 0.0 }
		var $previous = zero
		var $have_previous = False
		var $force = zero
		var $forces = List.repeat(zero, positions.len())
		var $variants = []
		signs = |point| point.x.to_bits().shr_zf_wrap(63) + 2 * point.y.to_bits().shr_zf_wrap(63)
		# The permutation indexes both positions and the output.
		for i in order {
			if !ForceInternals.is_pinned(pins, i) {
				p = positions.get(i) ?? crash "position index"
				if !$have_previous or !ForceInternals.same_position(p, $previous) {
					# Numeric sorting keeps opposite signs of zero interleaved.
					# Cache each of the four bit patterns separately, only
					# when such a tie occurs. A later tie can reuse the slots
					# after checking that both coordinates still match.
					if $have_previous and p == $previous {
						prior = { point: $previous, force: $force }
						if $variants.is_empty() {
							$variants = List.repeat(prior, 4)
						} else {
							$variants = $variants.set(signs($previous), prior) ?? []
						}
						variant = $variants.get(signs(p)) ?? prior
						$force = if ForceInternals.same_position(p, variant.point) {
							variant.force
						} else {
							Quadtree.repulsion_at(tree, p, theta)
						}
					} else {
						$force = Quadtree.repulsion_at(tree, p, theta)
					}
					$previous = p
					$have_previous = True
				}
				$forces = $forces.set(i, $force) ?? []
			}
		}
		$forces
	}

	## Identify exact ties once, only when a free node has no net force.
	## All-equal hints are common when starting a drawing at the origin.
	coincident_nodes : List({ x : F64, y : F64 }) -> List(Bool)
	coincident_nodes = |positions| {
		n = positions.len()
		if n < 2 {
			return List.repeat(False, n)
		}
		first = positions.first() ?? crash "nonempty positions"
		if positions.all(|p| p == first) {
			return List.repeat(True, n)
		}
		point = |i| positions.get(i) ?? crash "position index"
		order = ForceInternals.position_order(positions)
		# The permutation indexes both the positions and the result.
		var $ties = List.repeat(False, n)
		var $previous = order.first() ?? crash "nonempty permutation"
		for k in 1..<n {
			i = order.get(k) ?? crash "permutation index"
			if point(i) == point($previous) {
				$ties = $ties.set($previous, True) ?? []
				$ties = $ties.set(i, True) ?? []
			}
			$previous = i
		}
		$ties
	}

	## Per-component iteration configuration, derived once: the global
	## scale, the combined repulsion factor, gravity, the Barnes-Hut
	## opening angle, and the absolute movement threshold `tolerance * k`.
	Config : { k : F64, repulsion_scale : F64, gravity : F64, theta : F64, threshold : F64 }

	## One synchronous refinement iteration: spring, repulsion (Barnes-Hut),
	## and gravity forces are computed for every node from the same starting
	## positions, then all free nodes move at once, each move capped by the
	## temperature. Pinned nodes are excluded entirely. A free node whose
	## net force is exactly zero while it coincides with another node takes
	## a seeded escape jitter instead. Returns the new positions, the
	## largest single move, and the advanced random state (consumed only by
	## escape jitter, in node index order).
	one_iteration : List({ x : F64, y : F64 }), List({ u : U64, v : U64, ideal : F64 }), List([Pin({ x : F64, y : F64 }), Free]), ForceInternals.Config, F64, Rand.State -> { positions : List({ x : F64, y : F64 }), max_move : F64, rand : Rand.State }
	one_iteration = |positions, springs, pins, cfg, temp, rand0| {
		n = positions.len()
		zero = { x: 0.0, y: 0.0 }
		tree = Quadtree.build(positions)
		total = positions.fold({ x: 0.0, y: 0.0 }, |acc, p| { x: acc.x + p.x, y: acc.y + p.y })
		divisor = if n == 0 {
			1.0
		} else {
			n.to_f64()
		}
		centroid = { x: total.x / divisor, y: total.y / divisor }

		# Spring endpoints are local indices in this level.
		spring_disp = springs.fold(
			List.repeat(zero, n),
			|acc, s| {
				pu = positions.get(s.u) ?? zero
				pv = positions.get(s.v) ?? zero
				dx = pv.x - pu.x
				dy = pv.y - pu.y
				d = Geom.hypot(dx, dy)
				if d > 0 {
					f = ForceInternals.spring_strength * (d - s.ideal) / d
					du = acc.get(s.u) ?? zero
					with_u = acc.set(s.u, { x: du.x + dx * f, y: du.y + dy * f }) ?? []
					dv = with_u.get(s.v) ?? zero
					with_u.set(s.v, { x: dv.x - dx * f, y: dv.y - dy * f }) ?? []
				} else {
					# coincident endpoints: repulsion or escape jitter separates them
					acc
				}
			},
		)

		grouped = ForceInternals.grouped_repulsions(tree, positions, pins, cfg.theta)
		# Reuse each force slot for its output after reading it. The
		# original positions remain available for tie detection.
		have_grouped = !grouped.is_empty()
		var $next = if (have_grouped) grouped else positions
		var $max_move = 0.0
		var $rand = rand0
		var $ties = []
		# A single split does not justify sorting. Consecutive
		# identical positions can still share a query in input order.
		var $previous = zero
		var $previous_force = zero
		var $have_previous = False
		for i in 0..<n {
			if !ForceInternals.is_pinned(pins, i) {
				p = positions.get(i) ?? zero
				rep = if have_grouped {
					$next.get(i) ?? crash "missing grouped force"
				} else {
					if !$have_previous or !ForceInternals.same_position(p, $previous) {
						$previous_force = Quadtree.repulsion_at(tree, p, cfg.theta)
						$previous = p
						$have_previous = True
					}
					$previous_force
				}
				sd = spring_disp.get(i) ?? zero
				fx = ForceInternals.sanitize(sd.x + rep.x * cfg.repulsion_scale + (centroid.x - p.x) * cfg.gravity, temp)
				fy = ForceInternals.sanitize(sd.y + rep.y * cfg.repulsion_scale + (centroid.y - p.y) * cfg.gravity, temp)
				stationary = fx == 0 and fy == 0 and n > 1
				if stationary and $ties.is_empty() {
					$ties = ForceInternals.coincident_nodes(positions)
				}
				pushed = if stationary and ($ties.get(i) ?? False) {
					a = Rand.step_unit_f64($rand)
					b = Rand.step_unit_f64(a.state)
					jitter = cfg.k * ForceInternals.escape_jitter
					{ x: (a.value - 0.5) * jitter, y: (b.value - 0.5) * jitter, rand: b.state }
				} else {
					{ x: fx, y: fy, rand: $rand }
				}
				magnitude = Geom.hypot(pushed.x, pushed.y)
				factor = if magnitude > temp {
					temp / magnitude
				} else {
					1.0
				}
				move_x = pushed.x * factor
				move_y = pushed.y * factor
				$next = $next.set(i, { x: p.x + move_x, y: p.y + move_y }) ?? []
				$max_move = $max_move.max(Geom.hypot(move_x, move_y))
				$rand = pushed.rand
			} else if have_grouped {
				$next = $next.set(i, positions.get(i) ?? zero) ?? []
			}
		}
		{ positions: $next, max_move: $max_move, rand: $rand }
	}

	## Refine one level until the largest move in an iteration drops under
	## the threshold or the budget is spent. The temperature starts at `k`
	## and cools geometrically each iteration. `converged` reports whether
	## the threshold — not the budget — ended the loop.
	refine : List({ x : F64, y : F64 }), List({ u : U64, v : U64, ideal : F64 }), List([Pin({ x : F64, y : F64 }), Free]), ForceInternals.Config, U64, Rand.State -> { positions : List({ x : F64, y : F64 }), temp : F64, iterations : U64, converged : Bool, rand : Rand.State }
	refine = |start, springs, pins, cfg, budget, rand0| {
		# An isolated component may converge on the first step even if the
		# iteration bound is much larger than the graph.
		var $positions = start
		var $temp = cfg.k
		var $iterations = 0.U64
		var $rand = rand0
		while $iterations < budget {
			step = ForceInternals.one_iteration($positions, springs, pins, cfg, $temp, $rand)
			$positions = step.positions
			$temp = $temp * ForceInternals.cooling
			$iterations = $iterations + 1
			$rand = step.rand
			if step.max_move < cfg.threshold {
				return { positions: $positions, temp: $temp, iterations: $iterations, converged: True, rand: $rand }
			}
		}
		{ positions: $positions, temp: $temp, iterations: $iterations, converged: False, rand: $rand }
	}

	pow2 : U64 -> U64
	pow2 = |exponent|
		ForceInternals.indices_up_to(exponent.min(62)).fold(1, |acc, _| acc * 2)

	## The iteration budget for level `index` (0 = finest) of `count`
	## levels: a single level takes the whole cap; otherwise the finest
	## level gets half the cap and each coarser level half of the next
	## finer level's share, never dropping to zero while the cap is
	## positive. Coarse levels are small, so shorting them is cheap; the
	## finest level does the visible polishing.
	level_budget : U64, U64, U64 -> U64
	level_budget = |max_iterations, index, count|
		if count <= 1 {
			max_iterations
		} else if max_iterations == 0 {
			0
		} else {
			(max_iterations / ForceInternals.pow2(index + 1)).max(1)
		}

	## Lay out one connected component: multilevel from a seeded scatter,
	## or a single full-budget refinement from hinted positions (a hinted
	## run refines the previous drawing, so coarsening is skipped).
	simulate_component : {
		sizes : List({ width : F64, height : F64 }),
		springs : List({ u : U64, v : U64, ideal : F64 }),
		pins : List([Pin({ x : F64, y : F64 }), Free]),
		start : [Hinted(List({ x : F64, y : F64 })), Fresh],
		k : F64,
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		theta : F64,
		tolerance : F64,
		max_iterations : U64,
		rand : Rand.State,
	} -> { positions : List({ x : F64, y : F64 }), iterations : U64, converged : Bool, rand : Rand.State }
	simulate_component = |input| {
		cfg = {
			k: input.k,
			repulsion_scale: input.repulsion * ForceInternals.repulsion_strength * input.k * input.k,
			gravity: input.gravity,
			theta: input.theta,
			threshold: input.tolerance * input.k,
		}
		match input.start {
			Hinted(hinted) => {
				start = ForceInternals.apply_pins(hinted, input.pins)
				refined = ForceInternals.refine(start, input.springs, input.pins, cfg, input.max_iterations, input.rand)
				{ positions: refined.positions, iterations: refined.iterations, converged: refined.converged, rand: refined.rand }
			}

			Fresh => {
				finest = { sizes: input.sizes, springs: input.springs, pins: input.pins, parent_of: [] }
				levels = ForceInternals.build_levels(finest, input.node_gap, input.sizes.len())
				level_count = levels.len()
				coarsest = levels.get(level_count - 1) ?? finest
				anchor = ForceInternals.pin_anchor(coarsest.pins)
				scattered = ForceInternals.scatter(coarsest.sizes.len(), coarsest.pins, input.k, anchor, input.rand)

				ForceInternals.indices_up_to(level_count).fold(
					{ positions: scattered.positions, iterations: 0, converged: False, rand: scattered.rand },
					|st, step| {
						index = level_count - 1 - step
						level = levels.get(index) ?? finest
						started = if index == level_count - 1 {
							{ positions: st.positions, rand: st.rand }
						} else {
							coarser_parent_of = (levels.get(index + 1) ?? finest).parent_of
							ForceInternals.prolong(st.positions, coarser_parent_of, level.pins, input.k, st.rand)
						}
						budget = ForceInternals.level_budget(input.max_iterations, index, level_count)
						refined = ForceInternals.refine(started.positions, level.springs, level.pins, cfg, budget, started.rand)
						{
							positions: refined.positions,
							iterations: st.iterations + refined.iterations,
							converged: refined.converged,
							rand: refined.rand,
						}
					},
				)
			}
		}
	}

	ComponentIndex : {
		node_offsets : List(U64),
		members : List(U64),
		spring_offsets : List(U64),
		springs : List({ u : U64, v : U64, ideal : F64 }),
	}

	## Convert counts to half-open ranges. The final offset is the total.
	component_offsets : List(U64) -> List(U64)
	component_offsets = |counts| {
		var $total = 0
		var $offsets = List.with_capacity(counts.len() + 1)
		for count in counts {
			$offsets = $offsets.append($total)
			$total = $total + count
		}
		$offsets.append($total)
	}

	## Group nodes and non-loop springs once, before any seeded runs.
	## Stable insertion preserves the node order that consumes random
	## values and the edge order that accumulates floating-point forces.
	component_index : List(U64), U64, List({ from : U64, to : U64 }), List(F64) -> ComponentIndex
	component_index = |labels, count, edges, ideals| {
		n = labels.len()
		if count <= 1 {
			var $springs = List.with_capacity(edges.len())
			for i in 0..<edges.len() {
				e = edges.get(i) ?? crash "edge index"
				if e.from != e.to {
					$springs = $springs.append({ u: e.from, v: e.to, ideal: ideals.get(i) ?? crash "edge ideal" })
				}
			}
			return { node_offsets: [0, n], members: ForceInternals.indices_up_to(n), spring_offsets: [0, $springs.len()], springs: $springs }
		}

		# The connected-component traversal assigns dense labels in
		# 0..<count. Both endpoints of each edge have the same label.
		var $node_counts = List.repeat(0, count)
		var $local = List.repeat(0, n)
		for i in 0..<n {
			c = labels.get(i) ?? crash "node label"
			next = $node_counts.get(c) ?? crash "component label"
			$local = $local.set(i, next) ?? []
			$node_counts = $node_counts.set(c, next + 1) ?? []
		}
		node_offsets = ForceInternals.component_offsets($node_counts)
		var $members = List.repeat(0, n)
		for i in 0..<n {
			c = labels.get(i) ?? crash "node label"
			at = (node_offsets.get(c) ?? crash "node offset") + ($local.get(i) ?? crash "local index")
			$members = $members.set(at, i) ?? []
		}
		var $counts = List.repeat(0, count)
		for e in edges {
			if e.from != e.to {
				c = labels.get(e.from) ?? crash "source label"
				$counts = $counts.set(c, ($counts.get(c) ?? 0) + 1) ?? []
			}
		}
		spring_offsets = ForceInternals.component_offsets($counts)
		var $next = spring_offsets
		var $springs = List.repeat({ u: 0, v: 0, ideal: 0 }, spring_offsets.last() ?? 0)
		for i in 0..<edges.len() {
			e = edges.get(i) ?? crash "edge index"
			if e.from != e.to {
				c = labels.get(e.from) ?? crash "source label"
				at = $next.get(c) ?? crash "spring offset"
				spring = {
					u: $local.get(e.from) ?? crash "source index",
					v: $local.get(e.to) ?? crash "target index",
					ideal: ideals.get(i) ?? crash "edge ideal",
				}
				$springs = $springs.set(at, spring) ?? []
				$next = $next.set(c, at + 1) ?? []
			}
		}
		{ node_offsets, members: $members, spring_offsets, springs: $springs }
	}

	## Simulate every component in label order, threading one random state
	## through scatter, prolongation, and refinement in that fixed order,
	## and writing each component's local positions back to the global
	## index space. `converged` holds only when every component's finest
	## level stopped by tolerance; `iterations` totals every refinement
	## iteration across all levels and components.
	simulate_all : {
		nodes : List({ width : F64, height : F64 }),
		index : ComponentIndex,
		component_count : U64,
		pin_map : List([Pin({ x : F64, y : F64 }), Free]),
		k : F64,
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		theta : F64,
		tolerance : F64,
		max_iterations : U64,
		hints : [Full(List({ x : F64, y : F64 })), Absent],
		seed : U32,
	} -> { positions : List({ x : F64, y : F64 }), iterations : U64, converged : Bool }
	simulate_all = |input| {
		n = input.nodes.len()
		zero = { x: 0.0, y: 0.0 }
		index = input.index
		var $positions = List.repeat(zero, n)
		var $iterations = 0
		var $converged = True
		var $rand = Rand.seed(input.seed)
		for component in 0..<input.component_count {
			first = index.node_offsets.get(component) ?? crash "component start"
			end = index.node_offsets.get(component + 1) ?? crash "component end"
			members = index.members.sublist({ start: first, len: end - first })
			# A fixed component cannot match, scatter or move. It consumes
			# no randomness and reports the result of comparing a zero move
			# with the threshold. That product can underflow to zero.
			if members.all(|i| ForceInternals.is_pinned(input.pin_map, i)) {
				for i in members {
					match input.pin_map.get(i) ?? Free {
						Pin(p) => {
							$positions = $positions.set(i, p) ?? []
						}
						Free => crash "expected fixed component"
					}
				}
				settled = input.max_iterations > 0 and input.tolerance * input.k > 0
				$iterations = $iterations + (if (settled) 1 else input.max_iterations)
				$converged = $converged and settled
			} else {
				start_spring = index.spring_offsets.get(component) ?? crash "spring start"
				end_spring = index.spring_offsets.get(component + 1) ?? crash "spring end"
				springs = index.springs.sublist({ start: start_spring, len: end_spring - start_spring })
				sizes = members.map(|global| input.nodes.get(global) ?? crash "node size")
				pins = members.map(|global| input.pin_map.get(global) ?? crash "node pin")
				start = match input.hints {
					Full(hinted) => Hinted(members.map(|global| hinted.get(global) ?? crash "node hint"))
					Absent => Fresh
				}
				sim = ForceInternals.simulate_component({
					sizes,
					springs,
					pins,
					start,
					k: input.k,
					node_gap: input.node_gap,
					repulsion: input.repulsion,
					gravity: input.gravity,
					theta: input.theta,
					tolerance: input.tolerance,
					max_iterations: input.max_iterations,
					rand: $rand,
				})
				# Every global node index occurs once in members.
				for i in 0..<members.len() {
					global = members.get(i) ?? crash "member index"
					$positions = $positions.set(global, sim.positions.get(i) ?? crash "component position") ?? []
				}
				$iterations = $iterations + sim.iterations
				$converged = $converged and sim.converged
				$rand = sim.rand
			}
		}
		{ positions: $positions, iterations: $iterations, converged: $converged }
	}

	## Assemble components into one drawing. Each component's tight node
	## box (positions plus half extents) becomes one box; the boxes of
	## components without pins go through the shared shelf packer with
	## `gap = node_gap * 2` and a square target, and each such component is
	## translated to its packed slot. A component holding at least one pin
	## is anchored: it keeps its absolute coordinates exactly, and the
	## packed block of free components is placed to the right of the
	## anchored drawing, top-aligned, a double gap away.
	pack_components : {
		positions : List({ x : F64, y : F64 }),
		nodes : List({ width : F64, height : F64 }),
		labels : List(U64),
		component_count : U64,
		pin_map : List([Pin({ x : F64, y : F64 }), Free]),
		node_gap : F64,
	} -> List({ x : F64, y : F64 })
	pack_components = |input| {
		# Component labels index all component-sized tables below.
		count = input.component_count
		if count == 0 {
			input.positions
		} else {
			huge = F64.infinity
			empty_box = { min_x: huge, min_y: huge, max_x: 0 - huge, max_y: 0 - huge }
			boxes = ForceInternals.indices_up_to(input.positions.len()).fold(
				List.repeat(empty_box, count),
				|acc, i| {
					component = input.labels.get(i) ?? 0
					p = input.positions.get(i) ?? { x: 0, y: 0 }
					size = input.nodes.get(i) ?? { width: 0, height: 0 }
					box = acc.get(component) ?? empty_box
					acc.set(
						component,
						{
							min_x: box.min_x.min(Geom.saturate(p.x - size.width / 2)),
							min_y: box.min_y.min(Geom.saturate(p.y - size.height / 2)),
							max_x: box.max_x.max(Geom.saturate(p.x + size.width / 2)),
							max_y: box.max_y.max(Geom.saturate(p.y + size.height / 2)),
						},
					)
						?? []
				},
			)
			midpoint = |lo, hi| {
				sum = lo + hi
				if sum.is_finite() {
					sum / 2
				} else {
					lo / 2 + hi / 2
				}
			}
			dims = boxes.map(|b| { width: Geom.saturate(b.max_x - b.min_x), height: Geom.saturate(b.max_y - b.min_y) })
			centers = boxes.map(|b| { x: midpoint(b.min_x, b.max_x), y: midpoint(b.min_y, b.max_y) })
			pack_settings = { gap: input.node_gap * 2, target_aspect: 1.0 }

			anchored = ForceInternals.indices_up_to(input.positions.len()).fold(
				List.repeat(False, count),
				|acc, i|
					if ForceInternals.is_pinned(input.pin_map, i) {
						acc.set(input.labels.get(i) ?? 0, True) ?? []
					} else {
						acc
					},
			)
			has_anchor = anchored.fold(False, |acc, flag| acc or flag)

			offsets = if !has_anchor {
				packed = Pack.pack(dims, pack_settings)
				ForceInternals.indices_up_to(count).map(
					|component| {
						slot = packed.positions.get(component) ?? { x: 0, y: 0 }
						center = centers.get(component) ?? { x: 0, y: 0 }
						{ x: Geom.saturate(slot.x - center.x), y: Geom.saturate(slot.y - center.y) }
					},
				)
			} else {
				free_ids = ForceInternals.indices_up_to(count).fold(
					[],
					|acc, component|
						if anchored.get(component) ?? False {
							acc
						} else {
							acc.append(component)
						},
				)
				anchored_box = ForceInternals.indices_up_to(count).fold(
					empty_box,
					|acc, component|
						if anchored.get(component) ?? False {
							box = boxes.get(component) ?? empty_box
							{
								min_x: acc.min_x.min(box.min_x),
								min_y: acc.min_y.min(box.min_y),
								max_x: acc.max_x.max(box.max_x),
								max_y: acc.max_y.max(box.max_y),
							}
						} else {
							acc
						},
				)
				packed = Pack.pack(free_ids.map(|component| dims.get(component) ?? { width: 0, height: 0 }), pack_settings)
				base = { x: Geom.saturate(anchored_box.max_x + Geom.saturate(input.node_gap * 2)), y: anchored_box.min_y }
				free_ids.fold_with_index(
					List.repeat({ x: 0.0, y: 0.0 }, count),
					|acc, component, rank| {
						slot = packed.positions.get(rank) ?? { x: 0, y: 0 }
						center = centers.get(component) ?? { x: 0, y: 0 }
						acc.set(
							component,
							{
								x: Geom.saturate(Geom.saturate(base.x + slot.x) - center.x),
								y: Geom.saturate(Geom.saturate(base.y + slot.y) - center.y),
							},
						)
							?? []
					},
				)
			}

			input.positions.map_with_index(
				|p, i| {
					offset = offsets.get(input.labels.get(i) ?? 0) ?? { x: 0, y: 0 }
					# packed translation saturates so extreme-but-finite
					# drawings stay finite
					{ x: Geom.saturate(p.x + offset.x), y: Geom.saturate(p.y + offset.y) }
				},
			)
		}
	}

	## Per-node outward unit direction for self-loop routing: away from the
	## node's component centroid, or straight up when the node sits exactly
	## on it.
	outward_directions : List({ x : F64, y : F64 }), List(U64), U64 -> List({ x : F64, y : F64 })
	outward_directions = |positions, labels, component_count| {
		sums = positions.fold_with_index(
			List.repeat({ x: 0.0, y: 0.0, count: 0.0 }, component_count),
			|acc, p, i| {
				component = labels.get(i) ?? 0
				entry = acc.get(component) ?? { x: 0.0, y: 0.0, count: 0.0 }
				acc.set(component, { x: entry.x + p.x, y: entry.y + p.y, count: entry.count + 1 }) ?? []
			},
		)
		overflowed = sums.any(|s| !F64.is_finite(s.x) or !F64.is_finite(s.y))
		centroids = if overflowed {
			halves = positions.fold_with_index(
				List.repeat({ x: 0.0, y: 0.0 }, component_count),
				|acc, p, i| {
					component = labels.get(i) ?? 0
					count = (sums.get(component) ?? { x: 0.0, y: 0.0, count: 0.0 }).count
					h = acc.get(component) ?? { x: 0.0, y: 0.0 }
					if count > 0 {
						acc.set(component, { x: h.x + (p.x / 2) / count, y: h.y + (p.y / 2) / count }) ?? []
					} else {
						acc
					}
				},
			)
			sums.map_with_index(
				|s, component|
					if s.count == 0 {
						{ x: 0, y: 0 }
					} else if F64.is_finite(s.x) and F64.is_finite(s.y) {
						{ x: s.x / s.count, y: s.y / s.count }
					} else {
						h = halves.get(component) ?? { x: 0, y: 0 }
						{ x: Geom.saturate(h.x * 2), y: Geom.saturate(h.y * 2) }
					},
			)
		} else {
			sums.map(
				|s|
					if s.count > 0 {
						{ x: s.x / s.count, y: s.y / s.count }
					} else {
						{ x: 0, y: 0 }
					},
			)
		}
		positions.map_with_index(
			|p, i| {
				centroid = centroids.get(labels.get(i) ?? 0) ?? { x: 0, y: 0 }
				raw_dx = p.x - centroid.x
				raw_dy = p.y - centroid.y
				delta = if F64.is_finite(raw_dx) and F64.is_finite(raw_dy) {
					{ x: raw_dx, y: raw_dy }
				} else {
					{ x: Geom.saturate(p.x / 2 - centroid.x / 2), y: Geom.saturate(p.y / 2 - centroid.y / 2) }
				}
				length = Geom.hypot(delta.x, delta.y)
				if length > 0 {
					{ x: delta.x / length, y: delta.y / length }
				} else {
					{ x: 0, y: 0 - 1.0 }
				}
			},
		)
	}

	## Tight box over node extents and every route point (curve controls
	## included), without moving anything — the pinned-run replacement for
	## the shared normalization, which would translate pinned nodes off
	## their pins.
	tight_bounds : List({ x : F64, y : F64 }), List({ width : F64, height : F64 }), List(Geom.Route) -> { x : F64, y : F64, width : F64, height : F64 }
	tight_bounds = |positions, nodes, routes| {
		box0 = match positions.get(0) {
			Ok(p) => {
				node = nodes.get(0) ?? { width: 0, height: 0 }
				{
					min_x: Geom.saturate(p.x - node.width / 2),
					min_y: Geom.saturate(p.y - node.height / 2),
					max_x: Geom.saturate(p.x + node.width / 2),
					max_y: Geom.saturate(p.y + node.height / 2),
				}
			}

			Err(_) => { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
		}

		node_box = positions.fold_with_index(
			box0,
			|acc, p, index| {
				node = nodes.get(index) ?? { width: 0, height: 0 }
				{
					min_x: acc.min_x.min(Geom.saturate(p.x - node.width / 2)),
					min_y: acc.min_y.min(Geom.saturate(p.y - node.height / 2)),
					max_x: acc.max_x.max(Geom.saturate(p.x + node.width / 2)),
					max_y: acc.max_y.max(Geom.saturate(p.y + node.height / 2)),
				}
			},
		)

		extend = |acc, p| {
			min_x: acc.min_x.min(Geom.saturate(p.x)),
			min_y: acc.min_y.min(Geom.saturate(p.y)),
			max_x: acc.max_x.max(Geom.saturate(p.x)),
			max_y: acc.max_y.max(Geom.saturate(p.y)),
		}
		box = routes.fold(
			node_box,
			|acc, route|
				match route {
					Line(from, to) => extend(extend(acc, from), to)
					Polyline(points) => points.fold(acc, extend)
					Curves(segments) =>
						segments.fold(
							acc,
							|inner, seg| extend(extend(extend(extend(inner, seg.from), seg.ctl_a), seg.ctl_b), seg.to),
						)
				},
		)

		{ x: box.min_x, y: box.min_y, width: Geom.saturate(box.max_x - box.min_x), height: Geom.saturate(box.max_y - box.min_y) }
	}

	## Settings shape shared with the public alias; internals take it
	## structurally so they never depend on the witness.
	Settings : {
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		opening_angle : F64,
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	}
}

## A validated force-directed layout: seeded, multilevel, Barnes-Hut
## approximated spring placement for general graphs.
##
## `build` is the only fallible boundary: it checks the input and settings
## jointly (reporting every independent problem) and caches the adjacency
## reading — component labels, per-edge ideal lengths, and the global length
## scale — so `place`, `run`, and every reroll from a different seed are
## total. `place` returns packed center positions only (the public wiring
## inserts overlap removal between placement and routing); `run` adds the
## shared edge routing and normalization.
##
## Determinism: identical spec, settings, seed, and hints produce identical
## bits. All randomness derives from the run seed through one generator
## state, consumed in a fixed order — per component in label order: coarsest
## scatter, then per level prolongation jitter and any escape jitter, all in
## node index order.
##
## Position hints (`RunArgs.hints`) must be index-aligned with the spec and
## either empty or full length with finite coordinates; anything else is
## treated as absent. A full hint list skips the multilevel start entirely
## and refines the hinted drawing with the whole iteration budget.
##
## Pinned nodes are held exactly by exclusion from every update. A drawing
## with pins is anchored to the caller's coordinates: pinned components are
## not repositioned by component packing, and `run` reports the drawing's
## true bounding box instead of translating the drawing to the origin.
ForcePrepared := {
	nodes : List({ width : F64, height : F64 }),
	edges : List({ from : U64, to : U64 }),
	settings : {
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		opening_angle : F64,
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	},
	labels : List(U64),
	component_count : U64,
	index : ForceInternals.ComponentIndex,
	scale : F64,
	pin_map : List([Pin({ x : F64, y : F64 }), Free]),
}.{

	## Sized nodes and the edges between them; a node is its index in
	## `nodes`, an edge its index in `edges`, and every output list aligns
	## to those orders.
	Spec : {
		nodes : List({ width : F64, height : F64 }),
		edges : List({ from : U64, to : U64 }),
	}

	## How the simulation reads the graph. `node_gap` drives the per-edge
	## ideal lengths (mean endpoint diagonal plus the gap); `repulsion`
	## scales how strongly non-adjacent nodes spread; `gravity` pulls each
	## node toward its component's centroid; `opening_angle` is the
	## Barnes-Hut accuracy dial (0 is exact, values near 1 are fast);
	## `max_iterations` bounds total work; `tolerance` is the relative
	## movement threshold that ends refinement early; `pins` holds the
	## listed nodes exactly at the given positions.
	Settings : {
		node_gap : F64,
		repulsion : F64,
		gravity : F64,
		opening_angle : F64,
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	}

	## Invalid sizes, edge endpoints, settings, or pins found while
	## checking input. Pin problems carry the pin's index in the pin list.
	Problem : [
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
	]

	## Per-run inputs that select a particular solve: the random seed, and
	## optional position hints — index-aligned with the spec, either empty
	## or one finite position per node — that make the run refine a
	## previous drawing instead of starting fresh.
	RunArgs : { seed : U32, hints : List({ x : F64, y : F64 }) }

	## Geometry plus each node's connected-component label (assigned 0, 1,
	## 2, .. in order of each component's lowest node index) and how the
	## iteration ended: total refinement iterations used, and whether the
	## final refinement stopped under the movement tolerance rather than at
	## the iteration cap.
	Result : {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		components : List(U64),
		convergence : { iterations : U64, converged : Bool },
	}

	defaults : Settings
	defaults = { node_gap: 24, repulsion: 1.0, gravity: 0.05, opening_angle: 0.9, max_iterations: 300, tolerance: 0.01, pins: [] }

	default_run : RunArgs
	default_run = { seed: 0, hints: [] }

	## Check the spec and settings jointly — every independent problem is
	## reported in one pass — and cache the reusable reading: component
	## labels, per-edge ideal lengths, the global length scale, and the
	## per-node pin lookup.
	build : Spec, Settings -> [Ok(ForcePrepared), Err(List(Problem))]
	build = |spec, settings| {
		problems = ForceInternals.validation_problems(spec.nodes, spec.edges, settings)
		if !problems.is_empty() {
			Err(problems)
		} else {
			ideals = ForceInternals.ideal_lengths(spec.nodes, spec.edges, settings.node_gap)
			components = Paths.components(Paths.adjacency(spec.nodes.len(), spec.edges))

			prepared : ForcePrepared
			prepared = {
				nodes: spec.nodes,
				edges: spec.edges,
				settings,
				labels: components.labels,
				component_count: components.count,
				index: ForceInternals.component_index(components.labels, components.count, spec.edges, ideals),
				scale: ForceInternals.scale_of(ideals, settings.node_gap),
				pin_map: ForceInternals.pin_map_of(spec.nodes.len(), settings.pins),
			}
			Ok(prepared)
		}
	}

	## Placement only — final packed center positions, no routes and no
	## overlap pass (`run` applies the shared overlap removal before
	## routing; callers composing their own pipeline from `place` insert
	## `Overlap.remove` themselves). Components are simulated independently
	## and packed side by side; components holding pins keep their absolute
	## coordinates.
	place : ForcePrepared, RunArgs -> { positions : List({ x : F64, y : F64 }), components : List(U64), convergence : { iterations : U64, converged : Bool } }
	place = |prepared, args| {
		n = prepared.nodes.len()
		hints_ok =
			args.hints.len() == n
				and n > 0
				and args.hints.all(|h| F64.is_finite(h.x) and F64.is_finite(h.y))

		simulated = ForceInternals.simulate_all({
			nodes: prepared.nodes,
			index: prepared.index,
			component_count: prepared.component_count,
			pin_map: prepared.pin_map,
			k: prepared.scale,
			node_gap: prepared.settings.node_gap,
			repulsion: prepared.settings.repulsion,
			gravity: prepared.settings.gravity,
			theta: prepared.settings.opening_angle,
			tolerance: prepared.settings.tolerance,
			max_iterations: prepared.settings.max_iterations,
			hints: if hints_ok {
				Full(args.hints)
			} else {
				Absent
			},
			seed: args.seed,
		})

		# Full finite hints carry the caller's component arrangement — a
		# previous drawing already placed its components — so packing is
		# skipped and the hinted placement is refined in place. Packing
		# exists for fresh seeded scatters, where components would otherwise
		# start on top of each other.
		positions = if hints_ok {
			simulated.positions
		} else {
			ForceInternals.pack_components({
				positions: simulated.positions,
				nodes: prepared.nodes,
				labels: prepared.labels,
				component_count: prepared.component_count,
				pin_map: prepared.pin_map,
				node_gap: prepared.settings.node_gap,
			})
		}

		{
			positions,
			components: prepared.labels,
			convergence: { iterations: simulated.iterations, converged: simulated.converged },
		}
	}

	## Place, remove residual box overlaps with the shared minimal-movement
	## pass, then route every edge with the shared rules (clipped lines,
	## canonical parallel-edge fans, self-loop teardrops pointing away from
	## the component centroid) and normalize the drawing to the origin.
	## When pins exist the drawing is not translated and the overlap pass
	## is skipped — pins hold exactly — and `bounds` reports the drawing's
	## true box instead.
	run : ForcePrepared, RunArgs -> Result
	run = |prepared, args| {
		placed = ForcePrepared.place(prepared, args)
		# The shared overlap pass cleans residual box overlaps from the
		# simulation with minimal movement before routing. Pinned drawings
		# skip it — the pass cannot yet hold a pin exactly — and keep
		# their raw positions.
		positions = if prepared.settings.pins.is_empty() {
			Overlap.remove(placed.positions, prepared.nodes, 0)
		} else {
			placed.positions
		}
		outwards = ForceInternals.outward_directions(positions, prepared.labels, prepared.component_count)
		routes = EdgeRoutes.route_edges(prepared.edges, positions, outwards, prepared.nodes, prepared.settings.node_gap)

		layout_value = if prepared.settings.pins.is_empty() {
			EdgeRoutes.normalize(positions, prepared.nodes, routes)
		} else {
			{
				positions,
				bounds: ForceInternals.tight_bounds(positions, prepared.nodes, routes),
				routes,
			}
		}

		{ layout: layout_value, components: placed.components, convergence: placed.convergence }
	}

	## Check and lay out in one call: exactly `build` followed by `run`.
	layout : Spec, Settings, RunArgs -> [Ok(Result), Err(List(Problem))]
	layout = |spec, settings, args|
		match ForcePrepared.build(spec, settings) {
			Ok(prepared) => Ok(prepared.run(args))
			Err(problems) => Err(problems)
		}
}

## Use `layout_force` to see clusters of connected nodes. Edges pull their
## endpoints together and nodes repel one another. Supply a `Graph.Spec`
## with node sizes and edges, `force_defaults` and `force_default_run`.
##
## To try different seeds or starting positions on the same graph, call
## `prepare_force` once and reuse the result with `place_force` or `run_force`.
ForceLayout := [].{

	## `node_gap` adds space to each edge's target length, the mean of its
	## endpoint diagonals. Increase `repulsion` to spread nodes apart or
	## `gravity` to pull them toward their component's center. Set
	## `opening_angle` to zero for exact repulsion or keep 0.9 for speed.
	##
	## The default run allows 300 iterations and stops early when movement
	## falls below the relative `tolerance`. Use `pins` to fix node centers.
	force_defaults : ForcePrepared.Settings
	force_defaults = ForcePrepared.defaults

	## Start with seed 0 and no hints. To start from a previous layout,
	## set `hints` to one finite center per node in input order. A partial
	## or nonfinite list falls back to the seed. Pins override hints.
	force_default_run : ForcePrepared.RunArgs
	force_default_run = ForcePrepared.default_run

	## Check the graph and settings, then cache connected components and
	## target edge lengths. Prepare again after any graph or settings change.
	prepare_force : ForcePrepared.Spec, ForcePrepared.Settings -> [Ok(ForcePrepared), Err(List(ForcePrepared.Problem))]
	prepare_force = |spec, settings| ForcePrepared.build(spec, settings)

	## Return node centers, component labels and convergence before overlap
	## removal, edge routing or translation to the origin.
	place_force : ForcePrepared, ForcePrepared.RunArgs -> { positions : List({ x : F64, y : F64 }), components : List(U64), convergence : { iterations : U64, converged : Bool } }
	place_force = |prepared, args| ForcePrepared.place(prepared, args)

	## Return the layout, component labels and convergence. With no pins,
	## the layout adjusts overlapping boxes and moves the bounds to the
	## origin. Any pin skips both steps and preserves absolute coordinates.
	run_force : ForcePrepared, ForcePrepared.RunArgs -> ForcePrepared.Result
	run_force = |prepared, args| ForcePrepared.run(prepared, args)

	## Check and lay out the graph in one call, equivalent to `prepare_force`
	## followed by `run_force`. Positions follow node order and routes follow
	## edge order.
	layout_force : ForcePrepared.Spec, ForcePrepared.Settings, ForcePrepared.RunArgs -> [Ok(ForcePrepared.Result), Err(List(ForcePrepared.Problem))]
	layout_force = |spec, settings, args| ForcePrepared.layout(spec, settings, args)
}

## The empty graph has a defined force layout: no positions, no routes,
## zero-size bounds at the origin, an empty component list, and a trivially
## converged zero-iteration record.
expect ForcePrepared.layout({ nodes: [], edges: [] }, ForcePrepared.defaults, ForcePrepared.default_run) == Ok({
	layout: { positions: [], bounds: Geom.empty_bounds, routes: [] },
	components: [],
	convergence: { iterations: 0, converged: True },
})

## A single node normalizes to its half-size center, and the convergence
## record is populated: at least one iteration ran and it converged.
expect {
	spec = { nodes: [{ width: 10, height: 6 }], edges: [] }
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) => {
			p = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			(p.x - 5).abs() < 1e-9
				and (p.y - 3).abs() < 1e-9
				and result.convergence.iterations >= 1
				and result.convergence.converged
				and result.components == [0]
		}
	}
}

## Two connected nodes settle near their ideal length: within 30% after the
## default iteration budget.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }],
	}
	ideal = Geom.hypot(10, 10) + 24
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) => {
			a = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			b = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			distance = Geom.hypot(b.x - a.x, b.y - a.y)
			(distance - ideal).abs() < 0.3 * ideal
				and result.convergence.iterations >= 1
		}
	}
}

## A triangle's pairwise distances stay within a factor of 2 of the ideal
## edge length — a sanity bound on shape, not a precision claim.
expect {
	spec = {
		nodes: List.repeat({ width: 10, height: 10 }, 3),
		edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }],
	}
	ideal = Geom.hypot(10, 10) + 24
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) =>
			[(0, 1), (1, 2), (2, 0)].all(
				|pair| {
					(i, j) = pair
					a = result.layout.positions.get(i) ?? { x: 0, y: 0 }
					b = result.layout.positions.get(j) ?? { x: 0, y: 0 }
					distance = Geom.hypot(b.x - a.x, b.y - a.y)
					distance > ideal / 2 and distance < ideal * 2
				},
			)
	}
}

## Two disconnected triangles form two components, packed without any
## pairwise node-box overlap across the whole drawing.
expect {
	spec = {
		nodes: List.repeat({ width: 10, height: 10 }, 6),
		edges: [
			{ from: 0, to: 1 },
			{ from: 1, to: 2 },
			{ from: 2, to: 0 },
			{ from: 3, to: 4 },
			{ from: 4, to: 5 },
			{ from: 5, to: 3 },
		],
	}
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) => {
			positions = result.layout.positions
			separated = positions.fold_with_index(
				True,
				|all_ok, a, i|
					all_ok
						and positions.fold_with_index(
							True,
							|pair_ok, b, j|
								pair_ok
									and (i == j
										or (a.x - b.x).abs() * 2 >= 10 + 10
										or (a.y - b.y).abs() * 2 >= 10 + 10),
						),
			)
			result.components == [0, 0, 0, 1, 1, 1] and separated
		}
	}
}

## A pinned node stays exactly at its pin across a full run: excluded from
## every update, never repositioned by packing, and never translated by
## normalization.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }],
	}
	settings = { ..ForcePrepared.defaults, pins: [{ node: 0, x: 100, y: 200 }] }
	match ForcePrepared.layout(spec, settings, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) => {
			pinned = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			free = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			pinned == { x: 100, y: 200 }
				and F64.is_finite(free.x)
				and F64.is_finite(free.y)
				and Geom.hypot(free.x - pinned.x, free.y - pinned.y) > 0
		}
	}
}

## Identical spec, settings, and run arguments produce identical results,
## bit for bit.
expect {
	spec = {
		nodes: List.repeat({ width: 12, height: 8 }, 6),
		edges: [
			{ from: 0, to: 1 },
			{ from: 1, to: 2 },
			{ from: 2, to: 0 },
			{ from: 3, to: 4 },
			{ from: 4, to: 5 },
			{ from: 5, to: 3 },
		],
	}
	ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run)
		== ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run)
}

## Different seeds produce different positions: distinct, equally valid
## equilibria.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }],
	}
	first = ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run)
	second = ForcePrepared.layout(spec, ForcePrepared.defaults, { seed: 1, hints: [] })
	match (first, second) {
		(Ok(a), Ok(b)) => a.layout.positions != b.layout.positions
		_ => False
	}
}

## Hinting a run with a previous run's positions refines it in place: the
## drawing stays near the hint and settles quickly.
expect {
	spec = {
		nodes: List.repeat({ width: 10, height: 10 }, 3),
		edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 0 }],
	}
	k = Geom.hypot(10, 10) + 24
	match ForcePrepared.build(spec, ForcePrepared.defaults) {
		Err(_) => False
		Ok(prepared) => {
			first = prepared.run(ForcePrepared.default_run)
			second = prepared.run({ seed: 0, hints: first.layout.positions })
			moved = first.layout.positions.fold_with_index(
				0.0,
				|acc, p, i| {
					q = second.layout.positions.get(i) ?? { x: 0, y: 0 }
					acc.max(Geom.hypot(q.x - p.x, q.y - p.y))
				},
			)
			moved < 0.25 * k
				and second.convergence.converged
				and second.convergence.iterations <= 50
		}
	}
}

## `build` reports every independent problem in one result, across nodes,
## edges, each settings field, and pins — a pin can be both missing and
## invalid.
expect {
	spec = {
		nodes: [{ width: 0 - 1.0, height: 5 }],
		edges: [{ from: 0, to: 3 }],
	}
	settings = {
		node_gap: 0 - 1.0,
		repulsion: 0.0,
		gravity: 0 - 1.0,
		opening_angle: F64.infinity,
		max_iterations: 300,
		tolerance: 0.0,
		pins: [{ node: 9, x: 0, y: 0 }, { node: 0, x: F64.infinity, y: 0 }],
	}
	match ForcePrepared.build(spec, settings) {
		Ok(_) => False
		Err(problems) => problems == [
			InvalidNodeWidth(0),
			MissingEdgeEnd(0, 3),
			InvalidNodeGap,
			InvalidRepulsion,
			InvalidGravity,
			InvalidOpeningAngle,
			InvalidTolerance,
			MissingPin(0),
			InvalidPin(1),
		]
	}
}

## The one-shot layout is exactly build followed by run.
expect {
	spec = {
		nodes: [{ width: 8, height: 4 }, { width: 8, height: 4 }],
		edges: [{ from: 0, to: 1 }],
	}
	match ForcePrepared.build(spec, ForcePrepared.defaults) {
		Err(_) => False
		Ok(prepared) =>
			ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run)
				== Ok(prepared.run(ForcePrepared.default_run))
	}
}

## A twelve-node cycle exercises the multilevel path (coarsening, seeded
## coarsest placement, prolongation): every position is finite and every
## edge settles within a factor of 3 of its ideal length.
expect {
	nodes = List.repeat({ width: 10, height: 10 }, 12)
	edges = List.repeat(0, 12).map_with_index(|_, i| { from: i, to: (i + 1) % 12 })
	ideal = Geom.hypot(10, 10) + 24
	match ForcePrepared.layout({ nodes, edges }, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) => {
			finite = result.layout.positions.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
			lengths_ok = edges.all(
				|edge| {
					a = result.layout.positions.get(edge.from) ?? { x: 0, y: 0 }
					b = result.layout.positions.get(edge.to) ?? { x: 0, y: 0 }
					distance = Geom.hypot(b.x - a.x, b.y - a.y)
					distance > ideal / 3 and distance < ideal * 3
				},
			)
			finite and lengths_ok
		}
	}
}

## Self-loops and parallel edges route safely: the loop is a finite closed
## teardrop and the parallel pair fans into distinct curves.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 0 }, { from: 0, to: 1 }, { from: 1, to: 0 }],
	}
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) =>
			match (result.layout.routes.get(0), result.layout.routes.get(1), result.layout.routes.get(2)) {
				(Ok(Curves(loop_segments)), Ok(Curves(a)), Ok(Curves(b))) => {
					finite_loop = loop_segments.all(
						|seg| [seg.from, seg.ctl_a, seg.ctl_b, seg.to].all(
							|p| F64.is_finite(p.x) and F64.is_finite(p.y),
						),
					)
					finite_loop and a != b
				}

				_ => False
			}
	}
}

## `place` returns packed centers without routing, holds pins exactly, and
## agrees with `run` on positions when no pins force an anchored drawing.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }],
	}
	settings = { ..ForcePrepared.defaults, pins: [{ node: 0, x: 50, y: 60 }] }
	match ForcePrepared.build(spec, settings) {
		Err(_) => False
		Ok(prepared) => {
			placed = prepared.place(ForcePrepared.default_run)
			ran = prepared.run(ForcePrepared.default_run)
			(placed.positions.get(0) ?? { x: 0, y: 0 }) == { x: 50, y: 60 }
				and placed.positions == ran.layout.positions
				and placed.convergence == ran.convergence
		}
	}
}

## The pair equilibrium is seed-independent: across several seeds, two
## connected nodes always settle within 30% of their ideal length, and the
## run always converges.
expect {
	spec = {
		nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
		edges: [{ from: 0, to: 1 }],
	}
	ideal = Geom.hypot(10, 10) + 24
	[0, 1, 2, 3, 4].all(
		|seed|
			match ForcePrepared.layout(spec, ForcePrepared.defaults, { seed, hints: [] }) {
				Err(_) => False
				Ok(result) => {
					a = result.layout.positions.get(0) ?? { x: 0, y: 0 }
					b = result.layout.positions.get(1) ?? { x: 0, y: 0 }
					distance = Geom.hypot(b.x - a.x, b.y - a.y)
					(distance - ideal).abs() < 0.3 * ideal and result.convergence.converged
				}
			},
	)
}

## Isolated nodes each form their own component and pack apart: two point
## components sit at distinct positions.
expect {
	spec = { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [] }
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) => {
			a = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			b = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			result.components == [0, 1]
				and ((a.x - b.x).abs() * 2 >= 20 or (a.y - b.y).abs() * 2 >= 20)
		}
	}
}

## `run` removes residual box overlaps before routing: even a zero-iteration
## placement (raw packed scatter) comes back with no two node boxes
## strictly overlapping.
expect {
	spec = {
		nodes: List.repeat({ width: 40, height: 40 }, 6),
		edges: [
			{ from: 0, to: 1 },
			{ from: 0, to: 2 },
			{ from: 0, to: 3 },
			{ from: 0, to: 4 },
			{ from: 0, to: 5 },
		],
	}
	settings = { ..ForcePrepared.defaults, max_iterations: 0 }
	match ForcePrepared.build(spec, settings) {
		Err(_) => False
		Ok(prepared) => {
			result = prepared.run(ForcePrepared.default_run)
			positions = result.layout.positions
			sizes = spec.nodes
			no_overlap = positions.fold_with_index(
				True,
				|acc, p, i|
					positions.fold_with_index(
						acc,
						|inner, q, j|
							if j <= i {
								inner
							} else {
								a = sizes.get(i) ?? { width: 0, height: 0 }
								b = sizes.get(j) ?? { width: 0, height: 0 }
								dx = (p.x - q.x).abs()
								dy = (p.y - q.y).abs()
								overlap_x = dx + 1e-9 < (a.width + b.width) / 2
								overlap_y = dy + 1e-9 < (a.height + b.height) / 2
								inner and !(overlap_x and overlap_y)
							},
					),
			)
			no_overlap
		}
	}
}

## Near-maximum finite sizes still produce fully finite geometry: the
## diagonal, ideal lengths, and scatter scale all saturate instead of
## overflowing.
expect {
	spec = {
		nodes: [{ width: 1.7e308, height: 1.7e308 }, { width: 1.7e308, height: 1.7e308 }],
		edges: [{ from: 0, to: 1 }],
	}
	match ForcePrepared.layout(spec, ForcePrepared.defaults, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) =>
			result.layout.positions.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
				and F64.is_finite(result.layout.bounds.width)
				and F64.is_finite(result.layout.bounds.height)
	}
}

## Grouped repulsion agrees bit for bit with querying each free node
## in isolation. Pinned nodes contribute mass but need no result. Tiny
## offsets can share an aggregate leaf without sharing a query.
expect {
	a = { x: 0.F64, y: 0.F64 }
	b = { x: 1.F64, y: 2.F64 }
	points = [b, a, { x: 1.0e-20, y: 0 }, b, { x: -0.0, y: 0 }, { x: 8, y: 1 }, a, b]
	pins = [Pin(b), Free, Free, Free, Free, Free, Free, Free]
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[points, points.map(|p| { x: p.x, y: 0 }), points.map(|p| { x: 0, y: p.x })].all(
		|positions| {
			tree = Quadtree.build(positions)
			[0.F64, 0.9, 2].all(
				|theta| {
					actual = ForceInternals.grouped_repulsions(tree, positions, pins, theta)
					expected = positions.map_with_index(
						|p, i| if i == 0 {
							a
						} else {
							Quadtree.repulsion_at(tree, p, theta)
						},
					)
					actual.map(bits) == expected.map(bits)
				},
			)
		},
	)
}

## All four sign combinations of zero compare equal. A large opening
## angle accepts the root and keeps the sign of the orthogonal force.
expect {
	minus = F64.from_bits(9223372036854775808)
	ties = [{ x: 0.F64, y: 0.F64 }, { x: minus, y: 0 }, { x: 0, y: minus }, { x: minus, y: minus }]
	points = List.repeat(ties, 3).join().concat([{ x: 1, y: 0 }, { x: 2, y: 0 }, { x: 1, y: minus }, { x: 1, y: 0 }])
	tree = Quadtree.build(points)
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[0.F64, 0.9, 32].all(
		|theta| {
			actual = ForceInternals.grouped_repulsions(tree, points, List.repeat(Free, points.len()), theta)
			actual.map(bits) == points.map(|p| bits(Quadtree.repulsion_at(tree, p, theta)))
		},
	)
}

## A node participates in jitter if any other node has its exact position,
## including signed zero. Repeated x or y alone does not qualify.
expect {
	origin = { x: 0.0, y: 0.0 }
	other = { x: 1.0, y: 2.0 }
	ForceInternals.coincident_nodes([]) == [] and
		ForceInternals.coincident_nodes([origin]) == [False] and
			ForceInternals.coincident_nodes([origin, origin, origin]) == [True, True, True] and
				ForceInternals.coincident_nodes([other, origin, { x: 0, y: 2 }, other, { x: -0.0, y: 0 }, { x: 1, y: 0 }, other]) == [True, True, False, True, True, False, True]
}

## Interleaved components retain input order for nodes and springs.
## Loops contribute to the global length scale but never to spring forces.
expect {
	edges = [{ from: 3, to: 1 }, { from: 0, to: 2 }, { from: 4, to: 4 }, { from: 1, to: 3 }, { from: 2, to: 0 }]
	index = ForceInternals.component_index([0, 1, 0, 1, 2], 3, edges, [4, 7, 9, 12, 14])
	index.members == [0, 2, 1, 3, 4] and index.node_offsets == [0, 2, 4, 5] and
		index.spring_offsets == [0, 2, 4, 4] and index.springs == [{ u: 0, v: 1, ideal: 7 }, { u: 1, v: 0, ideal: 14 }, { u: 1, v: 0, ideal: 4 }, { u: 0, v: 1, ideal: 12 }]
}

## Greedy matching skips pins and already matched neighbors, keeps the
## first eligible one in spring order, and assigns parents in node order.
expect {
	level = {
		sizes: List.repeat({ width: 6, height: 8 }, 6),
		springs: [
			{ u: 0, v: 1, ideal: 10 },
			{ u: 4, v: 0, ideal: 10 },
			{ u: 0, v: 2, ideal: 10 },
			{ u: 2, v: 4, ideal: 10 },
			{ u: 3, v: 2, ideal: 10 },
		],
		pins: [Free, Pin({ x: 3, y: 4 }), Free, Free, Free, Free],
		parent_of: [],
	}
	match ForceInternals.coarsen_once(level, 2) {
		Stop => False
		Coarser(coarse) => coarse.parent_of == [0, 1, 2, 2, 0, 3]
			and coarse.pins == [Free, Pin({ x: 3, y: 4 }), Free, Free]
			and coarse.springs.map(|s| (s.u, s.v)) == [(0, 1), (0, 2), (2, 0)]
	}
}

## Each isolated component stops after one step regardless of the cap.
expect {
	spec = { nodes: List.repeat({ width: 12, height: 8 }, 3), edges: [] }
	hints = [{ x: 0, y: 0 }, { x: 2, y: 9 }, { x: 1, y: 4 }]
	match ForcePrepared.build(spec, { ..ForcePrepared.defaults, max_iterations: U64.highest }) {
		Err(_) => False
		Ok(prepared) => {
			result = ForcePrepared.place(prepared, { seed: 3, hints })
			result.positions == hints and result.convergence == { iterations: 3, converged: True }
		}
	}
}

## Spatially batched queries restore the original node order, including
## pinned nodes that contribute mass but need no force of their own.
expect {
	points = ForceInternals.indices_up_to(1024).map(
		|i| {
			x: ((i * 97) % 1024).to_f64(),
			y: ((i * 59) % 101).to_f64(),
		},
	)
	pins = points.map_with_index(|p, i| if (i % 17 == 0) Pin(p) else Free)
	tree = Quadtree.build(points)
	actual = ForceInternals.grouped_repulsions(tree, points, pins, 0.9)
	expected = points.map_with_index(
		|p, i| if i % 17 == 0 {
			{ x: 0, y: 0 }
		} else {
			Quadtree.repulsion_at(tree, p, 0.9)
		},
	)
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	!Quadtree.can_group_queries(tree) and actual.map(bits) == expected.map(bits)
}

## Exact force batches may include pins. Compare both grid shapes
## and a shuffled column with insertion in caller order. The pinned
## slots are zero, but every free query still sees their mass.
expect {
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[128.U64, 129, 130, 131, 132].all(
		|n| {
			ids = ForceInternals.indices_up_to(n)
			ordered = ids.map(|i| { x: i.to_f64() * 0.375, y: -8.F64 })
			shuffled = ids.map(|i| { x: 8.F64, y: ((i * (n - 1)) % n).to_f64() * 0.375 })
			[ordered, shuffled].all(
				|points| {
					pins = points.map_with_index(|p, i| if (i % 2 == 0) Pin(p) else Free)
					tree = Quadtree.build(points)
					actual = ForceInternals.grouped_repulsions(tree, points, pins, 0)
					full = Quadtree.build_tree(points, False)
					expected = points.map_with_index(|p, i| if (i % 2 == 0) { x: 0.F64, y: 0.F64 } else Quadtree.repulsion_at(full, p, 0))
					few = points.map_with_index(|p, i| if (i < 2) Free else Pin(p))
					actual.map(bits) == expected.map(bits) and ForceInternals.grouped_repulsions(tree, points, few, 0).is_empty()
				},
			)
		},
	)
}

## Paired traversals must preserve both force components bit for bit.
## Exercise an odd final run, reversed columns, opposite zero signs,
## interleaved duplicates and displacements too small to square.
expect {
	minus = F64.from_bits(9223372036854775808)
	ids = ForceInternals.indices_up_to(129)
	check = |positions| {
		tree = Quadtree.build(positions)
		pins = List.repeat(Free, positions.len())
		bits = |p| (p.x.to_bits(), p.y.to_bits())
		[0.F64, 0.9, 1].all(
			|theta| {
				got = ForceInternals.grouped_repulsions(tree, positions, pins, theta)
				got.map(bits) == positions.map(|p| bits(Quadtree.repulsion_at(tree, p, theta)))
			},
		)
	}
	row = ids.map(|i| { x: i.to_f64(), y: 0.F64 })
	column = ids.map(|i| { x: 8.F64, y: i.to_f64() * 1e-200 })
	ties = row.concat(ids.map(|i| { x: if (i == 0) minus else i.to_f64(), y: minus }))
	even = row.drop_last(1)
	odd_half = ForceInternals.indices_up_to(130).map(|i| { x: 4.F64, y: i.to_f64() * 0.375 })
	tiny = even.map(|p| { x: p.x * F64.from_bits(1), y: 0.F64 })
	[row, column.rev(), ties, even, even.rev(), odd_half.rev(), even.concat(even), tiny].all(check)
}

## The component is fixed. Duplicate pins use the last position.
## With no move, only a positive threshold and budget allow convergence.
expect {
	nodes = List.repeat({ width: 0.F64, height: 0.F64 }, 2)
	spec = { nodes, edges: [{ from: 0, to: 1 }] }
	pins = [{ node: 0, x: 10, y: 12 }, { node: 1, x: 4, y: 8 }, { node: 0, x: 3, y: 6 }]
	check = |limit, gap, expected| {
		settings = { ..ForcePrepared.defaults, pins, max_iterations: limit, node_gap: gap, tolerance: 1e-200 }
		match ForcePrepared.build(spec, settings) {
			Err(_) => False
			Ok(prepared) => {
				result = ForcePrepared.place(prepared, ForcePrepared.default_run)
				result.positions == [{ x: 3, y: 6 }, { x: 4, y: 8 }] and result.convergence == expected
			}
		}
	}
	check(0, 1, { iterations: 0, converged: False }) and check(7, 1, { iterations: 1, converged: True }) and check(7, 1e-200, { iterations: 7, converged: False })
}

## Extreme finite coordinates near the F64 limit still produce finite
## positions, routes, outward directions, and bounds without NaN or Inf.
expect {
	extreme = 1.0e308
	spec = {
		nodes: List.repeat({ width: 10, height: 10 }, 4),
		edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 0, to: 0 }],
	}
	settings = {
		..ForcePrepared.defaults,
		max_iterations: 0,
		pins: [
			{ node: 0, x: extreme, y: extreme },
			{ node: 1, x: extreme, y: 0 - extreme },
			{ node: 2, x: 0 - extreme, y: extreme },
		],
	}
	point_finite = |p| F64.is_finite(p.x) and F64.is_finite(p.y)
	route_finite = |r|
		match r {
			Line(a, b) => point_finite(a) and point_finite(b)
			Polyline(ps) => ps.all(point_finite)
			Curves(ss) => ss.all(|s| point_finite(s.from) and point_finite(s.ctl_a) and point_finite(s.ctl_b) and point_finite(s.to))
		}
	free_packed = ForceInternals.pack_components({
		positions: [{ x: extreme, y: extreme }, { x: 0 - extreme, y: 0 - extreme }],
		nodes: List.repeat({ width: 10, height: 10 }, 2),
		labels: [0, 1],
		component_count: 2,
		pin_map: [Free, Free],
		node_gap: 24,
	})
	outwards = ForceInternals.outward_directions(
		[{ x: extreme, y: extreme }, { x: extreme, y: extreme }, { x: 0 - extreme, y: 0 - extreme }],
		[0, 0, 0],
		1,
	)
	match ForcePrepared.layout(spec, settings, ForcePrepared.default_run) {
		Err(_) => False
		Ok(result) =>
			result.layout.positions.all(point_finite)
				and result.layout.routes.all(route_finite)
				and F64.is_finite(result.layout.bounds.x)
				and F64.is_finite(result.layout.bounds.y)
				and F64.is_finite(result.layout.bounds.width)
				and F64.is_finite(result.layout.bounds.height)
				and free_packed.all(point_finite)
				and outwards.all(point_finite)
	}
}
