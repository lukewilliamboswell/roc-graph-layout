import Geom
import Paths
import Rand
import Solver
import EdgeRoutes
import EdgeIndex
import SeparationGraph
import StressKernel

## Validate and project the rules after each stress update.
ConstrainedInternals :: {}.{

	## The rule structures projection consumes every iteration, assembled at
	## build time from the same per-axis analysis the feasibility check runs,
	## so the solve never re-reads the constraint list.
	Rules : {
		pin_at : List(StressKernel.PinSlot),
		axis_x : ConstrainedInternals.AxisRules,
		axis_y : ConstrainedInternals.AxisRules,
	}

	## One axis's unified projection data, over alignment-merged variables so
	## every rule kind is satisfied by one minimal-movement projection.
	## An empty `root_of` means the axis is unrestricted. Otherwise
	## `root_of` maps each node to its merged variable (itself when
	## unaligned); `member_count` holds each variable's member count at its
	## root index (zero elsewhere). For alignment alone, both
	## `intervals` and `constraints` are empty. Otherwise `intervals`
	## holds each variable's band-and-pin interval at its root index
	## (open elsewhere). When the intervals alone guarantee all gaps,
	## `constraints` is empty. Otherwise it holds the axis's separations
	## followed by each variable's interval bounds, encoded as edges through
	## one extra anchor variable at index `node_count`. The anchor is held at
	## coordinate 0 with weight 1e18 — effectively immovable against member
	## weights, so interval bounds hold to double precision — and
	## `project_axis` appends it before calling the solver.
	AxisRules : {
		root_of : List(U64),
		member_count : List(F64),
		intervals : List({ lo : F64, hi : F64 }),
		constraints : List({ left : U64, right : U64, gap : F64 }),
	}

	## What one axis's rule analysis produces: the representative of each
	## alignment group, the merged separations (constraint order, intra-group
	## entries dropped after the fused check), each merged variable's
	## band-and-pin interval, and every rule conflict the analysis can prove.
	## `build` rejects input whose `problems` is non-empty and assembles the
	## run-time projection from the rest via `axis_rules_of`, so build and
	## run share one analysis and the run projects onto exactly the intervals
	## and separations the feasibility check proved consistent.
	AxisAnalysis : {
		root_of : List(U64),
		separations : List({ index : U64, left : U64, right : U64, gap : F64 }),
		intervals : List({ lo : F64, hi : F64 }),
		problems : List(Constrained.Problem),
	}

	validation_problems : Constrained.Input, Constrained.Settings -> List(Constrained.Problem)
	validation_problems = |input, settings| {
		node_count = input.graph.nodes.len()

		node_problems = input.graph.nodes.fold_with_index(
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

		edge_problems = input.graph.edges.fold_with_index(
			node_problems,
			|problems, edge, index| {
				from_problems = if edge.from >= node_count {
					problems.append(MissingEdgeStart(index, edge.from))
				} else {
					problems
				}

				if edge.to >= node_count {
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

		mode_problems = match settings.mode {
			Pivots(0) => gap_problems.append(InvalidPivotCount)
			_ => gap_problems
		}
		tolerance_problems = if F64.is_finite(settings.tolerance) and settings.tolerance > 0 {
			mode_problems
		} else {
			mode_problems.append(InvalidTolerance)
		}

		# Both pin problems carry the pin's index in the pins list, and one
		# pin can raise both independently.
		pin_problems = settings.pins.fold_with_index(
			tolerance_problems,
			|problems, pin, index| {
				reference_problems = if pin.node >= node_count {
					problems.append(MissingPin(index))
				} else {
					problems
				}

				if F64.is_finite(pin.x) and F64.is_finite(pin.y) {
					reference_problems
				} else {
					reference_problems.append(InvalidPin(index))
				}
			},
		)

		# Constraint problems carry the constraint's index in the constraints
		# list; one constraint can raise several independently.
		input.constraints.fold_with_index(
			pin_problems,
			|problems, constraint, index|
				match constraint {
					Separate(rule) => {
						first_problems = if rule.first >= node_count {
							problems.append(MissingConstraintNode(index, rule.first))
						} else {
							problems
						}
						second_problems = if rule.second >= node_count {
							first_problems.append(MissingConstraintNode(index, rule.second))
						} else {
							first_problems
						}

						if F64.is_finite(rule.gap) {
							second_problems
						} else {
							second_problems.append(InvalidConstraintGap(index))
						}
					}

					Align(rule) =>
						rule.nodes.fold(
							problems,
							|acc, node|
								if node >= node_count {
									acc.append(MissingConstraintNode(index, node))
								} else {
									acc
								},
						)

					Inside(rule) => {
						member_problems = rule.nodes.fold(
							problems,
							|acc, node|
								if node >= node_count {
									acc.append(MissingConstraintNode(index, node))
								} else {
									acc
								},
						)

						if F64.is_finite(rule.low) and F64.is_finite(rule.high) and rule.low <= rule.high {
							member_problems
						} else {
							member_problems.append(InvalidConstraintBand(index))
						}
					}
				},
		)
	}

	## True when two axis tags name the same axis.
	same_axis : [X, Y], [X, Y] -> Bool
	same_axis = |a, b|
		match (a, b) {
			(X, X) => True
			(Y, Y) => True
			_ => False
		}

	# Union by size bounds the tree depth even when every rule names
	# a new first member. Halve the path on each lookup. A parent is
	# always the index of a validated member or of its own ancestor.
	find_root : List(U64), U64 -> { parents : List(U64), root : U64 }
	find_root = |parents, node| {
		var $parents = parents
		var $v = node
		while True {
			parent = $parents.get($v) ?? crash "missing alignment parent"
			if parent == $v {
				break
			}
			next = $parents.get(parent) ?? crash "missing alignment ancestor"
			if parent != next {
				$parents = $parents.set($v, next) ?? []
			}
			$v = next
		}
		{ parents: $parents, root: $v }
	}

	# The solver breaks ties by variable index. Keep the representative
	# of the first member's group even if the other tree is larger.
	# Resolve every node once before reading bands, pins or separations.
	align_roots : List(Constrained.Constraint), U64, [X, Y] -> List(U64)
	align_roots = |constraints, node_count, axis| {
		var $parents = Paths.indices_up_to(node_count)
		var $groups = List.with_capacity(node_count)
		for node in 0..<node_count {
			$groups = $groups.append({ size: 1.U64, representative: node })
		}
		for constraint in constraints {
			match constraint {
				Align(rule) if ConstrainedInternals.same_axis(rule.axis, axis) and rule.nodes.len() > 1 => {
					first = ConstrainedInternals.find_root($parents, rule.nodes.get(0) ?? crash "empty alignment")
					$parents = first.parents
					var $root = first.root
					for i in 1..<rule.nodes.len() {
						member = ConstrainedInternals.find_root($parents, rule.nodes.get(i) ?? crash "missing member")
						$parents = member.parents
						if member.root != $root {
							a = $groups.get($root) ?? crash "missing alignment group"
							b = $groups.get(member.root) ?? crash "missing member group"
							if a.size >= b.size {
								$parents = $parents.set(member.root, $root) ?? []
							} else {
								$parents = $parents.set($root, member.root) ?? []
								$root = member.root
							}
							$groups = $groups.set($root, { size: a.size + b.size, representative: a.representative }) ?? []
						}
					}
				}
				_ => {}
			}
		}
		var $roots = List.with_capacity(node_count)
		for node in 0..<node_count {
			found = ConstrainedInternals.find_root($parents, node)
			$parents = found.parents
			group = $groups.get(found.root) ?? crash "missing final alignment group"
			$roots = $roots.append(group.representative)
		}
		$roots
	}

	## The axis's separations with both endpoints replaced by their merged
	## variables, each carrying its constraint index for problem reports.
	merged_separations : List(Constrained.Constraint), List(U64), [X, Y] -> List({ index : U64, left : U64, right : U64, gap : F64 })
	merged_separations = |constraints, root_of, axis| {
		constraints.fold_with_index(
			[],
			|acc, constraint, index|
				match constraint {
					Separate(rule) =>
						if ConstrainedInternals.same_axis(rule.axis, axis) {
							acc.append({
								index,
								left: root_of.get(rule.first) ?? crash "missing alignment representative",
								right: root_of.get(rule.second) ?? crash "missing alignment representative",
								gap: rule.gap,
							})
						} else {
							acc
						}

					Align(_) => acc
					Inside(_) => acc
				},
		)
	}

	## Separations whose endpoints alignment fused into one merged variable:
	## a positive gap between a variable and itself is unsatisfiable.
	fused_separation_problems : List({ index : U64, left : U64, right : U64, gap : F64 }) -> List(Constrained.Problem)
	fused_separation_problems = |separations|
		separations.fold(
			[],
			|acc, sep|
				if sep.left == sep.right and sep.gap > 0 {
					acc.append(UnsatisfiableSeparation(sep.index))
				} else {
					acc
				},
		)

	## Each merged variable's feasible interval on one axis, with the
	## problem for whatever emptied an intersection. Bands intersect first:
	## `ConflictingInside` names the band whose intersection emptied. Pins
	## then intersect as one-point intervals: `ConflictingPin` names the pin
	## that lies outside its variable's interval or disagrees with an
	## earlier pin in the same merged variable. A node pinned more than once
	## keeps only its last pin — the documented pin semantics — so
	## overridden pins do not participate.
	rule_intervals : List(Constrained.Constraint), List({ node : U64, x : F64, y : F64 }), List(U64), [X, Y] -> { intervals : List({ lo : F64, hi : F64 }), problems : List(Constrained.Problem) }
	rule_intervals = |constraints, pins, root_of, axis| {
		node_count = root_of.len()
		open = { lo: 0.0 - F64.infinity, hi: F64.infinity }

		banded = constraints.fold_with_index(
			{ intervals: List.repeat(open, node_count), problems: [] },
			|acc, constraint, index|
				match constraint {
					Inside(rule) =>
						if ConstrainedInternals.same_axis(rule.axis, axis) {
							rule.nodes.fold(
								acc,
								|inner, member| {
									root = root_of.get(member) ?? crash "missing alignment representative"
									current = inner.intervals.get(root) ?? open
									next = { lo: current.lo.max(rule.low), hi: current.hi.min(rule.high) }
									problems = if current.lo <= current.hi and next.lo > next.hi {
										inner.problems.append(ConflictingInside(index))
									} else {
										inner.problems
									}
									{ intervals: inner.intervals.set(root, next) ?? [], problems }
								},
							)
						} else {
							acc
						}

					Separate(_) => acc
					Align(_) => acc
				},
		)

		if pins.is_empty() {
			return banded
		}
		last_pin = pins.fold_with_index(
			List.repeat(NoPin, node_count),
			|acc, pin, index| acc.set(pin.node, LastPin(index)) ?? [],
		)

		pins.fold_with_index(
			banded,
			|acc, pin, index| {
				effective = match last_pin.get(pin.node) ?? NoPin {
					LastPin(winner) => winner == index
					NoPin => False
				}
				if effective == False {
					acc
				} else {
					coordinate = match axis {
						X => pin.x
						Y => pin.y
					}
					root = root_of.get(pin.node) ?? crash "missing alignment representative"
					current = acc.intervals.get(root) ?? open
					next = { lo: current.lo.max(coordinate), hi: current.hi.min(coordinate) }
					problems = if current.lo <= current.hi and next.lo > next.hi {
						acc.problems.append(ConflictingPin(index))
					} else {
						acc.problems
					}
					{ intervals: acc.intervals.set(root, next) ?? [], problems }
				}
			},
		)
	}

	# On an acyclic graph each lower bound reaches all successors in
	# one forward pass. Each upper bound reaches all predecessors in
	# one backward pass. No intermediate interval can be narrower
	# than its final value, regardless of the caller's rule order.
	compatible_bounds : List({ lo : F64, hi : F64 }), List({ index : U64, left : U64, right : U64, gap : F64 }), EdgeIndex.Table, List(U64) -> Bool
	compatible_bounds = |intervals, edges, outgoing, order| {
		var $bounds = intervals
		for forward in [True, False] {
			for step in 0..<order.len() {
				i = if forward {
					step
				} else {
					order.len() - 1 - step
				}
				node = order.get(i) ?? crash "missing variable"
				start = outgoing.offsets.get(node) ?? 0
				end = outgoing.offsets.get(node + 1) ?? start
				for slot in start..<end {
					index = outgoing.items.get(slot) ?? crash "missing separation index"
					e = edges.get(index) ?? crash "missing separation"
					left = $bounds.get(e.left) ?? crash "missing left bound"
					right = $bounds.get(e.right) ?? crash "missing right bound"
					if forward {
						lo = left.lo + e.gap
						if lo > right.hi {
							return False
						}
						if lo > right.lo {
							$bounds = $bounds.set(e.right, { ..right, lo }) ?? []
						}
					} else {
						hi = right.hi - e.gap
						if hi < left.lo {
							return False
						}
						if hi < left.hi {
							$bounds = $bounds.set(e.left, { ..left, hi }) ?? []
						}
					}
				}
			}
		}
		True
	}

	## One axis's full rule analysis, shared by build and run. Its `problems`
	## are every conflict the analysis can prove, in a fixed order:
	## separations fused by alignment, positive separation cycles, emptied
	## band-and-pin intervals, then separations propagated against those
	## intervals (the propagation runs only when the earlier steps found
	## nothing, so its reports are not noise from an already-reported
	## conflict). The analysis is sound — every reported conflict is real, up
	## to F64 rounding at extreme magnitudes — but not complete; whatever it
	## cannot prove is reported per run in the result's `unsatisfied` list.
	## Runs only on input whose references and values already validated.
	axis_analysis : List(Constrained.Constraint), List({ node : U64, x : F64, y : F64 }), U64, [X, Y] -> ConstrainedInternals.AxisAnalysis
	axis_analysis = |constraints, pins, node_count, axis| {
		var $aligned = False
		# Pins alone cannot conflict. With no other rule on this axis
		# apply_rules writes each winning pin directly.
		var $restricted = False
		for constraint in constraints {
			match constraint {
				Align(rule) if ConstrainedInternals.same_axis(rule.axis, axis) and rule.nodes.len() > 1 => {
					$aligned = True
				}
				Inside(rule) if ConstrainedInternals.same_axis(rule.axis, axis) => {
					$restricted = True
				}
				Separate(rule) if ConstrainedInternals.same_axis(rule.axis, axis) => {
					$restricted = True
				}
				_ => {}
			}
		}
		if !$aligned and !$restricted {
			return { root_of: [], separations: [], intervals: [], problems: [] }
		}
		root_of = if $aligned {
			ConstrainedInternals.align_roots(constraints, node_count, axis)
		} else {
			Paths.indices_up_to(node_count)
		}
		# Alignment alone needs only the representatives. With no
		# bounds or gaps there is nothing to intersect or propagate.
		if !$restricted and pins.is_empty() {
			return { root_of, separations: [], intervals: [], problems: [] }
		}
		separations = ConstrainedInternals.merged_separations(constraints, root_of, axis)
		edges = separations.fold(
			[],
			|acc, sep|
				if sep.left == sep.right {
					acc
				} else {
					acc.append(sep)
				},
		)

		fused = ConstrainedInternals.fused_separation_problems(separations)
		ruled = ConstrainedInternals.rule_intervals(constraints, pins, root_of, axis)
		problems = if edges.is_empty() {
			fused.concat(ruled.problems)
		} else {
			links = edges.map(|e| { from: e.left, to: e.right })
			outgoing = EdgeIndex.build(node_count, links, True)
			topology = EdgeIndex.topological_order(node_count, links, outgoing)
			cycles = match topology {
				Ok(_) => []
				Err(Cyclic) if edges.any(|r| r.gap > 0) => SeparationGraph.conflicts(node_count, edges, outgoing, EdgeIndex.build(node_count, links, False)).map(|i| UnsatisfiableSeparation(i))
				Err(Cyclic) => []
			}
			direct = fused.concat(cycles).concat(ruled.problems)
			if !direct.is_empty() {
				direct
			} else if !ruled.intervals.any(|b| b.lo > 0.0 - F64.infinity or b.hi < F64.infinity) {
				[]
			} else {
				# If the proof fails, use input order to report the same
				# first conflicting separation as on a cyclic graph.
				match topology {
					Ok(order) if ConstrainedInternals.compatible_bounds(ruled.intervals, edges, outgoing, order) => []
					_ => match SeparationGraph.first_empty(ruled.intervals, edges, outgoing, EdgeIndex.build(node_count, links, False)) {
						None => []
						Some(index) => [UnsatisfiableSeparation(index)]
					}
				}
			}
		}
		{ root_of, separations: edges, intervals: ruled.intervals, problems }
	}

	# Every reachable pair has endpoints incident to non-loop edges.
	# If the intervals alone enforce every separation, a point interval
	# fixes the corresponding alignment group. Isolated nodes can move.
	fixed_endpoints : AxisRules, List({ from : U64, to : U64 }) -> Bool
	fixed_endpoints = |axis, edges| {
		if axis.intervals.is_empty() or !axis.constraints.is_empty() {
			return False
		}
		fixed = |root| {
			band = axis.intervals.get(root) ?? crash "missing alignment interval"
			band.lo == band.hi and StressKernel.is_bounded_coordinate(band.lo)
		}
		incident = |node| fixed(axis.root_of.get(node) ?? crash "missing alignment root")
		axis.root_of.all(fixed) or edges.all(|edge| edge.from == edge.to or (incident(edge.from) and incident(edge.to)))
	}

	## The run-time projection data for one axis, from the axis's analysis:
	## resolved roots and member counts of the alignment merge, then the
	## unified constraint list — the merged separations in constraint order
	## (intra-group ones already dropped: the analysis rejected positive
	## intra-group gaps, and non-positive ones are vacuous), followed by
	## anchor edges in variable-index order, a finite lower bound `lo` as
	## `anchor -> variable, gap: lo` and a finite upper bound `hi` as
	## `variable -> anchor, gap: 0 - hi`. The solver enforces
	## `position[right] - position[left] >= gap` and the anchor sits at 0,
	## so those edges read `variable >= lo` and `variable <= hi`. The
	## two-cycles they form through the anchor are feasible whenever
	## `lo <= hi` — which the analysis guaranteed — and the block-merge
	## solver handles them: a violated bound merges the variable into the
	## anchor block at exactly its bound.
	axis_rules_of : ConstrainedInternals.AxisAnalysis, U64 -> ConstrainedInternals.AxisRules
	axis_rules_of = |analysis, node_count| {
		root_of = analysis.root_of
		if root_of.is_empty() {
			return { root_of, member_count: [], intervals: [], constraints: [] }
		}
		member_count = root_of.fold(
			List.repeat(0.0, node_count),
			|acc, root| acc.set(root, (acc.get(root) ?? 0) + 1) ?? [],
		)
		# The smallest possible gap uses the left upper bound and
		# the right lower bound. Subtract in the same order as the
		# solver to match its rounding. If every gap already holds,
		# clamping the group means suffices without an anchor.
		bounds = |root| analysis.intervals.get(root) ?? crash "missing interval"
		if analysis.separations.all(|rule| bounds(rule.right).lo - bounds(rule.left).hi >= rule.gap) {
			return { root_of, member_count, intervals: analysis.intervals, constraints: [] }
		}
		separations = analysis.separations.map(|sep| { left: sep.left, right: sep.right, gap: sep.gap })
		anchor = node_count
		constraints = analysis.intervals.fold_with_index(
			separations,
			|acc, interval, i| {
				with_lo = if F64.is_finite(interval.lo) {
					acc.append({ left: anchor, right: i, gap: interval.lo })
				} else {
					acc
				}
				if F64.is_finite(interval.hi) {
					with_lo.append({ left: i, right: anchor, gap: 0.0 - interval.hi })
				} else {
					with_lo
				}
			},
		)
		{ root_of, member_count, intervals: analysis.intervals, constraints }
	}

	## One node's coordinate on one axis.
	axis_coordinate : List({ x : F64, y : F64 }), U64, [X, Y] -> F64
	axis_coordinate = |positions, node, axis| {
		p = positions.get(node) ?? { x: 0, y: 0 }
		match axis {
			X => p.x
			Y => p.y
		}
	}

	## The indices of constraints the finished drawing violates beyond a
	## 1e-9 tolerance, checked directly against the returned positions: a
	## separation's gap shortfall, an alignment's coordinate spread, or a
	## coordinate escaping its band. Empty when the drawing satisfies every
	## rule.
	unsatisfied_of : List(Constrained.Constraint), List({ x : F64, y : F64 }) -> List(U64)
	unsatisfied_of = |constraints, positions|
		constraints.fold_with_index(
			[],
			|acc, constraint, index|
				match constraint {
					Separate(rule) => {
						first = ConstrainedInternals.axis_coordinate(positions, rule.first, rule.axis)
						second = ConstrainedInternals.axis_coordinate(positions, rule.second, rule.axis)
						if second - first >= rule.gap - 1e-9 {
							acc
						} else {
							acc.append(index)
						}
					}

					Align(rule) => {
						spread = rule.nodes.fold(
							{ started: False, low: 0.0, high: 0.0 },
							|state, member| {
								v = ConstrainedInternals.axis_coordinate(positions, member, rule.axis)
								if state.started {
									{ started: True, low: state.low.min(v), high: state.high.max(v) }
								} else {
									{ started: True, low: v, high: v }
								}
							},
						)
						if spread.started and spread.high - spread.low > 1e-9 {
							acc.append(index)
						} else {
							acc
						}
					}

					Inside(rule) => {
						escaped = rule.nodes.fold(
							False,
							|state, member| {
								v = ConstrainedInternals.axis_coordinate(positions, member, rule.axis)
								state or v < rule.low - 1e-9 or v > rule.high + 1e-9
							},
						)
						if escaped {
							acc.append(index)
						} else {
							acc
						}
					}
				},
		)

	## Seeded initial scatter: two unit doubles per node in index order,
	## scaled by the unit length times the square root of the node count, so
	## the drawing starts spread near its final scale. Disconnected
	## components are not split apart afterwards — constraints may span them
	## — so their relative placement comes from this scatter (or the run's
	## hints) and whatever the rules impose.
	scatter : U64, U32, F64 -> List({ x : F64, y : F64 })
	scatter = |node_count, seed, unit| {
		raw_scale = unit * node_count.to_f64().sqrt()
		# A saturated unit times the node-count factor can overflow even
		# though the unit itself is finite; keep the scatter finite too.
		scale = if F64.is_finite(raw_scale) {
			raw_scale
		} else {
			F64.highest
		}
		Paths.indices_up_to(node_count).fold(
			{ state: Rand.seed(seed), points: [] },
			|acc, _i| {
				sx = Rand.step_unit_f64(acc.state)
				sy = Rand.step_unit_f64(sx.state)
				{
					state: sy.state,
					points: acc.points.append({ x: sx.value * scale, y: sy.value * scale }),
				}
			},
		).points
	}

	## Project one axis of the drawing onto all of its rules at once.
	## Return an empty list for an unrestricted axis so the caller can
	## use the original coordinates without an intermediate list.
	##
	## Each merged variable's desired position is the mean of its members'
	## current coordinates, projected into the variable's own band-and-pin
	## interval, and its weight is its member count — so an alignment group
	## moves as one point with the mass of its members, and a variable
	## nothing constrains passes through bit-exactly. The appended anchor
	## variable (coordinate 0, weight 1e18) turns the interval bounds into
	## ordinary separations, so separations, alignments, bands, and pin
	## coordinates are satisfied simultaneously — no later step can disturb
	## an earlier one, which a sequential projection would allow. Every
	## member then takes its variable's projected coordinate, so aligned
	## nodes share it bit-exactly.
	##
	## When a separation can bind, the desired-position clamp and the
	## anchor edges work together. The clamp conditions the objective so every
	## desired point already satisfies its own bounds; without it, a
	## separation violated at the desired point can fuse its endpoints into
	## one rigid block before a member's bound is checked, and the
	## block-merge solver never splits a block to fix an intra-block bound.
	## The anchor edges then enforce the bounds inside the solve itself;
	## without them, a separation could push a variable back out of its band
	## — the exact sequential-projection bug this projection replaces.
	##
	## Pinned coordinates participate as one-point intervals; the caller
	## re-asserts pins exactly afterward, which cannot break another rule
	## because the pin's coordinate was already inside the projection (the
	## anchor holds the variable within ~1e-18 relative error of the pin).
	project_axis : List({ x : F64, y : F64 }), [X, Y], ConstrainedInternals.AxisRules -> List(F64)
	project_axis = |positions, axis, axis_rules| {
		if axis_rules.root_of.is_empty() {
			return []
		}
		node_count = positions.len()
		open = { lo: 0.0 - F64.infinity, hi: F64.infinity }
		sums = positions.fold_with_index(
			List.repeat(0.0, node_count),
			|acc, p, i| {
				coord = match axis {
					X => p.x
					Y => p.y
				}
				root = axis_rules.root_of.get(i) ?? crash "missing alignment group"
				acc.set(root, (acc.get(root) ?? 0) + coord) ?? []
			},
		)
		# Each referenced root has at least one member. Preserve
		# the general projection's sum order and interval clamp.
		if axis_rules.constraints.is_empty() {
			return axis_rules.root_of.map(
				|root| {
					count = axis_rules.member_count.get(root) ?? crash "missing group size"
					mean = (sums.get(root) ?? crash "missing group sum") / count
					if axis_rules.intervals.is_empty() {
						mean
					} else {
						band = axis_rules.intervals.get(root) ?? crash "missing alignment interval"
						mean.max(band.lo).min(band.hi)
					}
				},
			)
		}
		variables = Paths.indices_up_to(node_count).map(
			|i| {
				count = axis_rules.member_count.get(i) ?? 0
				if count > 0 {
					interval = axis_rules.intervals.get(i) ?? open
					mean = (sums.get(i) ?? 0) / count
					{ position: mean.max(interval.lo).min(interval.hi), weight: count }
				} else {
					# A non-root index is referenced by no constraint; this
					# entry only keeps the solver's lists index-aligned.
					{ position: 0.0, weight: 1.0 }
				}
			},
		)
		projected = Solver.project(variables.append({ position: 0.0, weight: 1e18 }), axis_rules.constraints)
		axis_rules.root_of.map(|root| projected.get(root) ?? crash "missing projected coordinate")
	}

	## The full projection: each axis through the unified `project_axis`,
	## then pins re-asserted bit-exactly — the drawing leaving here satisfies
	## every rule simultaneously (to the documented epsilons) whenever the
	## rules are feasible.
	apply_rules : List({ x : F64, y : F64 }), ConstrainedInternals.Rules -> List({ x : F64, y : F64 })
	apply_rules = |positions, rules| {
		if rules.pin_at.is_empty() and rules.axis_x.root_of.is_empty() and rules.axis_y.root_of.is_empty() {
			return positions.map(|p| { x: 0.0 + p.x, y: 0.0 + p.y })
		}
		xs = ConstrainedInternals.project_axis(positions, X, rules.axis_x)
		ys = ConstrainedInternals.project_axis(positions, Y, rules.axis_y)
		# An unrestricted axis has no projected coordinates. Match
		# its singleton sums even when a hint is negative zero.
		positions.map_with_index(
			|p, i|
				match rules.pin_at.get(i) ?? Free {
					Pin(pin) => pin
					Free => { x: xs.get(i) ?? (0.0 + p.x), y: ys.get(i) ?? (0.0 + p.y) }
				},
		)
	}

	## Per-node outward direction for self-loop routing: the unit vector
	## from the drawing's centroid toward the node, pointing up for a node
	## at the centroid itself.
	outward_directions : List({ x : F64, y : F64 }) -> List({ x : F64, y : F64 })
	outward_directions = |positions| {
		count = positions.len().to_f64()
		if count == 0 {
			[]
		} else {
			sum = positions.fold({ x: 0.0, y: 0.0 }, |acc, p| { x: acc.x + p.x, y: acc.y + p.y })
			cx = sum.x / count
			cy = sum.y / count
			positions.map(
				|p| {
					dx = p.x - cx
					dy = p.y - cy
					d = Geom.hypot(dx, dy)
					if d > 0 {
						{ x: dx / d, y: dy / d }
					} else {
						{ x: 0.0, y: 0.0 - 1.0 }
					}
				},
			)
		}
	}
}

## A validated constrained layout: stress optimization — drawn distances
## tracking graph distances — subject to the input's rules, solved by
## alternating one stress-descent step with a projection of the drawing onto
## the feasible region every iteration.
##
## `build` validates the graph, the settings, and every constraint jointly —
## reporting every independent problem and rejecting every rule conflict its
## per-axis feasibility analysis can prove — and precomputes what repeated
## runs reuse: the scaled graph distances and the per-axis
## rule structures. `run` then only solves: initialization comes from full-length
## finite position hints (index-aligned; a partial or non-finite hint list is
## treated as absent) or a seeded scatter, with pins overriding either, and
## the start is projected onto the rules before the first step, so even a
## zero-iteration run is feasible.
##
## Pins hold exactly: pinned nodes never move, and a drawing with pins — or
## with containment bands, whose `[low, high]` limits are absolute
## coordinates — keeps its absolute coordinates instead of being translated
## to the origin (its bounds record where it actually sits).
##
## Disconnected input is not split into separately packed components,
## because constraints may span components: their relative placement comes
## from the seeded start (or hints) and whatever the rules impose.
ConstrainedPrepared := {
	nodes : List({ width : F64, height : F64 }),
	edges : List({ from : U64, to : U64 }),
	constraints : List(Constrained.Constraint),
	unit_length : F64,
	distances : StressKernel.Distances,
	stress_terms : F64,
	rules : ConstrainedInternals.Rules,
	anchored : Bool,
	node_gap : F64,
	max_iterations : U64,
	tolerance : F64,
}.{

	## Check the input and settings jointly — reporting every independent
	## problem — then, on validated input, reject every rule conflict the
	## per-axis feasibility analysis can prove, and finally precompute the
	## scaled distance table and the per-axis rule structures the solve
	## reuses across runs.
	build : Constrained.Input, Constrained.Settings -> [Ok(ConstrainedPrepared), Err(List(Constrained.Problem))]
	build = |input, settings| {
		problems = ConstrainedInternals.validation_problems(input, settings)
		if !problems.is_empty() {
			Err(problems)
		} else {
			node_count = input.graph.nodes.len()
			# The per-axis analysis both proves feasibility and carries the
			# structures the run-time projection is assembled from, so build
			# and run agree on exactly one reading of the rules. It runs only
			# on input whose references and values already validated.
			analysis_x = ConstrainedInternals.axis_analysis(input.constraints, settings.pins, node_count, X)
			analysis_y = ConstrainedInternals.axis_analysis(input.constraints, settings.pins, node_count, Y)
			conflicts = analysis_x.problems.concat(analysis_y.problems)
			if !conflicts.is_empty() {
				Err(conflicts)
			} else {
				nodes = input.graph.nodes
				edges = input.graph.edges
				unit = StressKernel.unit_length_of(nodes, edges, settings.node_gap)
				# Both projection and stress treat missing pin slots as free.
				pin_at = if settings.pins.is_empty() {
					[]
				} else {
					settings.pins.fold(
						List.repeat(Free, node_count),
						|acc, pin| acc.set(pin.node, Pin({ x: pin.x, y: pin.y })) ?? [],
					)
				}
				rules = {
					pin_at,
					axis_x: ConstrainedInternals.axis_rules_of(analysis_x, node_count),
					axis_y: ConstrainedInternals.axis_rules_of(analysis_y, node_count),
				}
				# Projection discards every stress pull when both endpoints
				# are fixed. A constant finite objective converges in one
				# iteration even when the graph has many reachable pairs.
				skip_distances =
					settings.max_iterations == 0
						or StressKernel.fixed_pairs(edges, unit, pin_at)
						or (StressKernel.is_bounded_unit(unit)
							and ConstrainedInternals.fixed_endpoints(rules.axis_x, edges)
							and ConstrainedInternals.fixed_endpoints(rules.axis_y, edges))
				distances = if skip_distances {
					AllPairs(StressKernel.empty_table)
				} else {
					table = StressKernel.build_distances(Paths.adjacency(node_count, edges), unit, settings.mode)
					# When intervals enforce every gap, each point interval
					# clamps its group independently of the proposed move.
					clamped = !rules.axis_x.intervals.is_empty() and !rules.axis_y.intervals.is_empty() and rules.axis_x.constraints.is_empty() and rules.axis_y.constraints.is_empty()
					if clamped or !pin_at.is_empty() {
						bounds = |axis, i| axis.intervals.get(axis.root_of.get(i) ?? crash "missing alignment root") ?? crash "missing interval"
						StressKernel.with_runs(
							table,
							|i| match pin_at.get(i) ?? Free {
								Free if clamped => {
									x = bounds(rules.axis_x, i)
									y = bounds(rules.axis_y, i)
									if x.lo == x.hi and y.lo == y.hi {
										Pin({ x: x.lo, y: y.lo })
									} else Free
								}
								pin => pin
							},
						)
					} else table
				}

				has_band = input.constraints.fold(
					False,
					|acc, constraint|
						match constraint {
							Inside(_) => True
							Separate(_) => acc
							Align(_) => acc
						},
				)
				anchored = !settings.pins.is_empty() or has_band

				prepared : ConstrainedPrepared
				prepared = {
					nodes,
					edges,
					constraints: input.constraints,
					unit_length: unit,
					distances,
					stress_terms: StressKernel.stress_terms_of(distances, node_count),
					rules,
					anchored,
					node_gap: settings.node_gap,
					max_iterations: settings.max_iterations,
					tolerance: settings.tolerance,
				}
				Ok(prepared)
			}
		}
	}

	## The full drawing: initialize, alternate descent and projection, then
	## shared edge routing (self-loops point away from the drawing's
	## centroid) and normalization to the origin — unless pins or containment
	## bands are present, in which case the drawing keeps its absolute
	## coordinates and the bounds record where it sits.
	run : ConstrainedPrepared, Constrained.RunArgs -> Constrained.Result
	run = |prepared, args| {
		node_count = prepared.nodes.len()
		hints_usable =
			args.hints.len() == node_count
				and args.hints.all(|h| F64.is_finite(h.x) and F64.is_finite(h.y))
		base = if hints_usable {
			args.hints
		} else {
			ConstrainedInternals.scatter(node_count, args.seed, prepared.unit_length)
		}

		# Projecting the start (pins included) keeps even a zero-iteration
		# run inside the feasible region.
		start = ConstrainedInternals.apply_rules(base, prepared.rules)
		solved = StressKernel.solve(
			start,
			{
				distances: prepared.distances,
				pin_at: prepared.rules.pin_at,
				tolerance: prepared.tolerance,
				terms: prepared.stress_terms,
				max_iterations: prepared.max_iterations,
				project: |points| ConstrainedInternals.apply_rules(points, prepared.rules),
			},
		)

		outwards = if prepared.edges.any(|e| e.from == e.to) {
			ConstrainedInternals.outward_directions(solved.positions)
		} else {
			[]
		}
		routes = EdgeRoutes.route_edges(prepared.edges, solved.positions, outwards, prepared.nodes, prepared.node_gap)
		normalized = EdgeRoutes.normalize(solved.positions, prepared.nodes, routes)

		layout_value = if prepared.anchored {
			# Normalizing would move the pins and the banded coordinates;
			# keep the raw coordinates and recover the tight box's corner
			# from the shift normalize applied.
			first_raw = solved.positions.get(0) ?? { x: 0, y: 0 }
			first_norm = normalized.positions.get(0) ?? { x: 0, y: 0 }
			{
				positions: solved.positions,
				bounds: {
					x: first_raw.x - first_norm.x,
					y: first_raw.y - first_norm.y,
					width: normalized.bounds.width,
					height: normalized.bounds.height,
				},
				routes,
			}
		} else {
			normalized
		}

		{
			layout: layout_value,
			convergence: { iterations: solved.iterations, converged: solved.converged },
			unsatisfied: ConstrainedInternals.unsatisfied_of(prepared.constraints, layout_value.positions),
		}
	}

	## Check and lay out in one call: exactly `build` followed by `run`.
	layout : Constrained.Input, Constrained.Settings, Constrained.RunArgs -> [Ok(Constrained.Result), Err(List(Constrained.Problem))]
	layout = |input, settings, args|
		match ConstrainedPrepared.build(input, settings) {
			Ok(prepared) => Ok(prepared.run(args))
			Err(problems) => Err(problems)
		}
}

## Use `layout` when nodes need to line up, stay apart or fit within
## coordinate ranges. Each rule applies to node centers along one axis.
## The layout also tries to keep distances proportional to the number
## of edges on a shortest path through the graph.
##
## `prepare` rejects conflicts it can establish before layout. Check
## `unsatisfied` on the returned result for remaining violations, even
## when the layout converged.
Constrained := [].{

	## `Separate` requires the second center's coordinate minus the first's
	## to be at least `gap`. To leave 10 units between two boxes 40 units
	## wide, use `axis: X` and `gap: 50`. A negative gap allows the centers
	## to reverse order by up to that distance.
	##
	## `Align` gives all listed centers the same coordinate. `Inside` limits
	## the coordinate to the inclusive range from `low` to `high`. These
	## bounds apply to the center even when a box extends beyond them.
	Constraint : [
		Separate({ axis : [X, Y], first : U64, second : U64, gap : F64 }),
		Align({ axis : [X, Y], nodes : List(U64) }),
		Inside({ axis : [X, Y], nodes : List(U64), low : F64, high : F64 }),
	]

	## Supply sized nodes, edges and rules. Edges and rules refer to nodes
	## by zero-based index in `graph.nodes`. The order of `constraints`
	## determines the indices in `unsatisfied`.
	Input : {
		graph : {
			nodes : List({ width : F64, height : F64 }),
			edges : List({ from : U64, to : U64 }),
		},
		constraints : List(Constrained.Constraint),
	}

	## `node_gap` sets the per-hop unit distance: the mean over edges of the
	## endpoint diagonals' average plus the gap (the gap alone if edgeless).
	## Iteration stops when the relative stress change of a step drops below
	## `tolerance`, when the stress itself becomes negligible (a mean
	## squared relative pair error below `tolerance`), or at
	## `max_iterations`. Pinned nodes keep exactly the given position; a
	## node pinned twice keeps the last pin in the list.
	##
	## When nodes can move, the default `Exact` accounts for every pair in
	## each connected component on every iteration. Components with at most
	## eight distinct neighbors per node on average use linear space
	## for distances. Some recompute distances on each pass to save
	## memory. Denser components can store one distance per pair.
	## For a large component, choose `Pivots(k)` with a
	## positive count to store distances to at most `k` representative nodes.
	## A component with no representative receives no distance-based pull.
	## Setting `max_iterations` to zero skips the distance table and still
	## applies the constraints and pins.
	Settings : {
		mode : [Exact, Pivots(U64)],
		node_gap : F64,
		max_iterations : U64,
		tolerance : F64,
		pins : List({ node : U64, x : F64, y : F64 }),
	}

	## Invalid sizes, edge endpoints, spacing, pivot count, tolerance, pins, or
	## constraints found while checking input. `MissingPin` and `InvalidPin`
	## carry the pin's index in the pins list. The constraint problems carry
	## the constraint's index in the constraints list:
	## `MissingConstraintNode` adds the missing node index, an
	## `InvalidConstraintGap` is a non-finite separation gap, and an
	## `InvalidConstraintBand` is a band without finite `low <= high`.
	##
	## On otherwise valid input, `prepare` also reports every rule conflict
	## its feasibility analysis can prove. `UnsatisfiableSeparation` is a
	## separation no positions can satisfy together with the alignments and
	## the other rules on its axis — a positive gap inside one aligned
	## group, a member of a positive-total cycle of separations, or a
	## separation that empties a variable's band-and-pin interval.
	## For cycles, the report names one participating rule per group of
	## mutually reachable variables with a proven contradiction. Each axis
	## reports those rules in input order.
	## `ConflictingInside` is a band whose intersection with the other bands
	## on its (alignment-merged) nodes is empty. `ConflictingPin` — indexed
	## into the pins list — is a pin outside its node's band interval, or
	## one of two disagreeing pins inside one aligned group.
	Problem : [
		InvalidNodeWidth(U64),
		InvalidNodeHeight(U64),
		MissingEdgeStart(U64, U64),
		MissingEdgeEnd(U64, U64),
		InvalidNodeGap,
		InvalidPivotCount,
		InvalidTolerance,
		MissingPin(U64),
		InvalidPin(U64),
		MissingConstraintNode(U64, U64),
		InvalidConstraintGap(U64),
		InvalidConstraintBand(U64),
		UnsatisfiableSeparation(U64),
		ConflictingInside(U64),
		ConflictingPin(U64),
	]

	## To start from a previous layout, set `hints` to one finite center per
	## node in input order. An empty, partial or nonfinite list
	## falls back to the seed. Pins and rules apply to either starting point.
	RunArgs : { seed : U32, hints : List({ x : F64, y : F64 }) }

	## `layout.positions` follows node order and `layout.routes` follows edge
	## order. Pins and `Inside` rules preserve absolute coordinates. Otherwise
	## the layout moves the bounds to the origin. For horizontal and vertical
	## segments, pass the same graph and `layout.positions` to `Route.layout`.
	##
	## `convergence` reports how many iterations ran and whether the distance
	## error settled. `unsatisfied` lists the zero-based indices of rules
	## violated at the returned positions. A gap shortfall, alignment spread
	## or distance outside a band counts when it exceeds `1e-9`.
	Result : {
		layout : {
			positions : List({ x : F64, y : F64 }),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
			routes : List(Geom.Route),
		},
		convergence : { iterations : U64, converged : Bool },
		unsatisfied : List(U64),
	}

	## An empty graph with no constraints.
	default_input : Input
	default_input = { graph: { nodes: [], edges: [] }, constraints: [] }

	## Use `Exact` distances, a node gap of 24 units, at most 200 iterations,
	## a tolerance of 0.0001 and no pins.
	default_settings : Settings
	default_settings = { mode: Exact, node_gap: 24, max_iterations: 200, tolerance: 0.0001, pins: [] }

	## Start with seed 0 and no hints.
	default_run : RunArgs
	default_run = { seed: 0, hints: [] }

	## Check the graph, settings and rules together. Reuse the result to
	## try different seeds or starting positions. Prepare again after any
	## change to the graph, rules or settings.
	prepare : Input, Settings -> [Ok(ConstrainedPrepared), Err(List(Problem))]
	prepare = |input, settings| ConstrainedPrepared.build(input, settings)

	## Lay out a prepared graph without repeating validation. Check
	## `unsatisfied` to see which rules still need attention.
	layout_prepared : ConstrainedPrepared, RunArgs -> Result
	layout_prepared = |prepared, args| prepared.run(args)

	## Check and lay out the graph in one call, equivalent to `prepare`
	## followed by `layout_prepared`.
	layout : Input, Settings, RunArgs -> [Ok(Result), Err(List(Problem))]
	layout = |input, settings, args| ConstrainedPrepared.layout(input, settings, args)
}

## A separation wider than stress would choose is enforced: on a four-node
## path, the last node ends at least 200 beyond the first on the x axis, and
## the alternating solve still converges.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 4),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }],
		},
		constraints: [Separate({ axis: X, first: 0, second: 3, gap: 200 })],
	}
	settings = { ..Constrained.default_settings, max_iterations: 1000 }
	match Constrained.layout(input, settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			p3 = result.layout.positions.get(3) ?? { x: 0, y: 0 }
			p3.x - p0.x >= 200 - 1e-9
				and result.convergence.converged
				and result.unsatisfied == []
		}
	}
}

## The separation also holds when hints start the nodes in violating order:
## projection pulls the drawing into the feasible region regardless of the
## start.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 4),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }],
		},
		constraints: [Separate({ axis: X, first: 0, second: 3, gap: 200 })],
	}
	args = {
		seed: 0,
		hints: [{ x: 230, y: 0 }, { x: 150, y: 10 }, { x: 80, y: 20 }, { x: 0, y: 30 }],
	}
	match Constrained.layout(input, Constrained.default_settings, args) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			p3 = result.layout.positions.get(3) ?? { x: 0, y: 0 }
			p3.x - p0.x >= 200 - 1e-9 and result.unsatisfied == []
		}
	}
}

## Aligned nodes share a coordinate: the three listed nodes end on one
## horizontal line.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 4),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }],
		},
		constraints: [Align({ axis: Y, nodes: [0, 1, 2] })],
	}
	match Constrained.layout(input, Constrained.default_settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p2 = result.layout.positions.get(2) ?? { x: 0, y: 0 }
			(p0.y - p1.y).abs() <= 1e-9
				and (p1.y - p2.y).abs() <= 1e-9
				and result.unsatisfied == []
		}
	}
}

## A band is honored in absolute coordinates: the listed node's x stays
## within [40, 60], and the drawing is not translated away from the band.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [Inside({ axis: X, nodes: [1], low: 40, high: 60 })],
	}
	match Constrained.layout(input, Constrained.default_settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p1.x >= 40 - 1e-9 and p1.x <= 60 + 1e-9 and result.unsatisfied == []
		}
	}
}

## All three rule kinds hold simultaneously on a five-node path: the
## separation, the alignment, and the band are each satisfied in the same
## drawing.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 5),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }],
		},
		constraints: [
			Separate({ axis: X, first: 0, second: 4, gap: 300 }),
			Align({ axis: Y, nodes: [0, 1, 2] }),
			Inside({ axis: X, nodes: [2], low: 100, high: 140 }),
		],
	}
	match Constrained.layout(input, Constrained.default_settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p2 = result.layout.positions.get(2) ?? { x: 0, y: 0 }
			p4 = result.layout.positions.get(4) ?? { x: 0, y: 0 }
			p4.x - p0.x >= 300 - 1e-9
				and (p0.y - p1.y).abs() <= 1e-9
				and (p1.y - p2.y).abs() <= 1e-9
				and p2.x >= 100 - 1e-9
				and p2.x <= 140 + 1e-9
				and result.unsatisfied == []
		}
	}
}

## Pins hold bit-exactly with constraints active: the pinned node keeps its
## pin, and the separation against it still holds (to within the solver's
## near-immovable pin weight).
expect {
	input = {
		graph: {
			nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [Separate({ axis: X, first: 0, second: 1, gap: 50 })],
	}
	settings = { ..Constrained.default_settings, pins: [{ node: 0, x: 5, y: 7 }] }
	match Constrained.layout(input, settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			result.layout.positions.get(0) == Ok({ x: 5, y: 7 })
				and p1.x - 5 >= 50 - 1e-6
				and result.unsatisfied == []
		}
	}
}

## Prepare reports every independent problem in one result: a missing
## constraint node, a non-finite separation gap, an inverted band, and a
## missing pin together.
expect {
	input = {
		graph: { nodes: [{ width: 4, height: 4 }], edges: [] },
		constraints: [
			Separate({ axis: X, first: 0, second: 9, gap: F64.infinity }),
			Inside({ axis: Y, nodes: [0], low: 5, high: 1 }),
		],
	}
	settings = { ..Constrained.default_settings, pins: [{ node: 3, x: 1, y: 2 }] }
	match Constrained.prepare(input, settings) {
		Ok(_) => False
		Err(problems) => problems == [
			MissingPin(0),
			MissingConstraintNode(0, 9),
			InvalidConstraintGap(0),
			InvalidConstraintBand(1),
		]
	}
}

## Identical input, settings, and run arguments produce identical output,
## bit for bit.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 5),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }],
		},
		constraints: [
			Separate({ axis: X, first: 0, second: 4, gap: 300 }),
			Align({ axis: Y, nodes: [0, 1, 2] }),
			Inside({ axis: X, nodes: [2], low: 100, high: 140 }),
		],
	}
	Constrained.layout(input, Constrained.default_settings, Constrained.default_run) == Constrained.layout(input, Constrained.default_settings, Constrained.default_run)
}

## Different seeds are different, equally valid solves: an unconstrained
## pair lands differently.
expect {
	input = {
		graph: {
			nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }],
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Err(_) => False
		Ok(prepared) => {
			a = Constrained.layout_prepared(prepared, { seed: 0, hints: [] })
			b = Constrained.layout_prepared(prepared, { seed: 99, hints: [] })
			a.layout.positions != b.layout.positions
		}
	}
}

## The one-shot layout is exactly prepare followed by layout_prepared.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 5),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }],
		},
		constraints: [
			Separate({ axis: X, first: 0, second: 4, gap: 300 }),
			Align({ axis: Y, nodes: [0, 1, 2] }),
		],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Err(_) => False
		Ok(prepared) =>
			Constrained.layout(input, Constrained.default_settings, Constrained.default_run) == Ok(Constrained.layout_prepared(prepared, Constrained.default_run))
	}
}

## The empty graph with no constraints has a defined layout: no positions,
## no routes, zero-size bounds at the origin.
expect {
	match Constrained.layout(Constrained.default_input, Constrained.default_settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) =>
			result.layout.positions == []
				and result.layout.routes == []
				and result.layout.bounds == { x: 0, y: 0, width: 0, height: 0 }
				and result.unsatisfied == []
	}
}

## With no constraints the solve behaves like plain stress: a path of three
## equal nodes settles with drawn distances within 15% of the
## graph-theoretic ideal.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [],
	}
	settings = { ..Constrained.default_settings, tolerance: 1e-7, max_iterations: 2000 }
	match Constrained.layout(input, settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			unit = Geom.hypot(10, 10) + 24
			p0 = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p2 = result.layout.positions.get(2) ?? { x: 0, y: 0 }
			d01 = Geom.hypot(p1.x - p0.x, p1.y - p0.y)
			d12 = Geom.hypot(p2.x - p1.x, p2.y - p1.y)
			d02 = Geom.hypot(p2.x - p0.x, p2.y - p0.y)
			(d01 - unit).abs() < unit * 0.15
				and (d12 - unit).abs() < unit * 0.15
				and (d02 - 2 * unit).abs() < 2 * unit * 0.15
		}
	}
}

## The convergence record is populated: a zero iteration cap reports zero
## iterations and no convergence, while an ample cap reports the steps used
## and convergence.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [],
	}
	capped = { ..Constrained.default_settings, max_iterations: 0 }
	match (Constrained.prepare(input, capped), Constrained.prepare(input, Constrained.default_settings)) {
		(Ok(stopped), Ok(free)) => {
			none = Constrained.layout_prepared(stopped, Constrained.default_run)
			full = Constrained.layout_prepared(free, Constrained.default_run)
			none.convergence == { iterations: 0, converged: False }
				and full.convergence.converged
				and full.convergence.iterations >= 1
				and full.convergence.iterations <= 200
		}

		_ => False
	}
}

## Contradictory separations are rejected at prepare: a two-cycle of
## positive x gaps admits no positions, and the report names a separation on
## the cycle.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 2),
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [
			Separate({ axis: X, first: 0, second: 1, gap: 10 }),
			Separate({ axis: X, first: 1, second: 0, gap: 10 }),
		],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [UnsatisfiableSeparation(1)]
	}
}

## A three-cycle of positive separations is likewise rejected.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [
			Separate({ axis: X, first: 0, second: 1, gap: 10 }),
			Separate({ axis: X, first: 1, second: 2, gap: 10 }),
			Separate({ axis: X, first: 2, second: 0, gap: 10 }),
		],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [UnsatisfiableSeparation(2)]
	}
}

## A positive separation between two nodes an alignment fuses onto one
## coordinate is unsatisfiable, and the report names the separation.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 2),
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [
			Align({ axis: X, nodes: [0, 1] }),
			Separate({ axis: X, first: 0, second: 1, gap: 5 }),
		],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [UnsatisfiableSeparation(1)]
	}
}

## Two disjoint containment bands on one node and axis have an empty
## intersection; the report names the band that emptied it.
expect {
	input = {
		graph: { nodes: [{ width: 10, height: 10 }], edges: [] },
		constraints: [
			Inside({ axis: X, nodes: [0], low: 0, high: 10 }),
			Inside({ axis: X, nodes: [0], low: 20, high: 30 }),
		],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [ConflictingInside(1)]
	}
}

## A pin outside its node's containment band is a conflict reported at
## prepare — not silently resolved in the pin's favor.
expect {
	input = {
		graph: { nodes: [{ width: 10, height: 10 }], edges: [] },
		constraints: [Inside({ axis: X, nodes: [0], low: 0, high: 10 })],
	}
	settings = { ..Constrained.default_settings, pins: [{ node: 0, x: 100, y: 0 }] }
	match Constrained.prepare(input, settings) {
		Ok(_) => False
		Err(problems) => problems == [ConflictingPin(0)]
	}
}

## Disagreeing pins on two nodes an alignment fuses are a conflict reported
## at prepare — no pin silently outranks the other.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 2),
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [Align({ axis: X, nodes: [0, 1] })],
	}
	settings = { ..Constrained.default_settings, pins: [{ node: 0, x: 0, y: 0 }, { node: 1, x: 50, y: 0 }] }
	match Constrained.prepare(input, settings) {
		Ok(_) => False
		Err(problems) => problems == [ConflictingPin(1)]
	}
}

## A satisfiable chain of separations — no positive cycle — still prepares,
## the drawing honors both gaps, and no rule is left unsatisfied.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [
			Separate({ axis: X, first: 0, second: 1, gap: 30 }),
			Separate({ axis: X, first: 1, second: 2, gap: 30 }),
		],
	}
	match Constrained.layout(input, Constrained.default_settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p2 = result.layout.positions.get(2) ?? { x: 0, y: 0 }
			p1.x - p0.x >= 30 - 1e-9
				and p2.x - p1.x >= 30 - 1e-9
				and result.unsatisfied == []
		}
	}
}

## Huge but finite node sizes stay finite end to end: the derived unit
## saturates instead of overflowing, and every position and bound in the
## result is finite.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 1.0e308, height: 1.0e308 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [],
	}
	args = { seed: 0, hints: [{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 20, y: 0 }] }
	match Constrained.layout(input, Constrained.default_settings, args) {
		Err(_) => False
		Ok(result) => {
			bounds = result.layout.bounds
			result.layout.positions.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
				and F64.is_finite(bounds.x)
				and F64.is_finite(bounds.y)
				and F64.is_finite(bounds.width)
				and F64.is_finite(bounds.height)
		}
	}
}

## fuzz regression: two 1x1 nodes on an edge, node 0 held at x = 0 by a
## one-point band, both nodes aligned on y, and an x separation of 1. The
## old sequential projection let the band clamp move node 0 after the
## separation solve had already satisfied the pair, breaking the separation
## in the returned drawing. The unified per-axis projection satisfies all
## three rules at once: the separation holds, the y coordinates agree, node
## 0 sits at its band (coordinates are absolute — the band anchors the
## drawing), and nothing is left unsatisfied.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 1, height: 1 }, 2),
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [
			Inside({ axis: X, nodes: [0], low: 0, high: 0 }),
			Align({ axis: Y, nodes: [0, 1] }),
			Separate({ axis: X, first: 0, second: 1, gap: 1 }),
		],
	}
	match Constrained.layout(input, Constrained.default_settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 1, y: 1 }
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p1.x - p0.x >= 1 - 1e-9
				and (p0.y - p1.y).abs() <= 1e-9
				and p0.x.abs() <= 1e-9
				and result.unsatisfied == []
		}
	}
}

## A pin, a band on another node, and a separation chaining them hold
## simultaneously: node 0 keeps its pin bit-exactly, node 1 stays inside
## its band, the separation between them holds, and nothing is left
## unsatisfied.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 2),
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [
			Inside({ axis: X, nodes: [1], low: 80, high: 90 }),
			Separate({ axis: X, first: 0, second: 1, gap: 60 }),
		],
	}
	settings = { ..Constrained.default_settings, pins: [{ node: 0, x: 0, y: 0 }] }
	match Constrained.layout(input, settings, Constrained.default_run) {
		Err(_) => False
		Ok(result) => {
			p0 = result.layout.positions.get(0) ?? { x: 1, y: 1 }
			p1 = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			p0 == { x: 0, y: 0 }
				and p1.x >= 80 - 1e-9
				and p1.x <= 90 + 1e-9
				and p1.x - p0.x >= 60 - 1e-9
				and result.unsatisfied == []
		}
	}
}

## Ordering stress on the fuzz shape with a band on the RIGHT node too:
## node 0 held at x = 0, node 1 banded to [0, 5], and a separation
## demanding x1 - x0 >= 10 — infeasible. The build-time tightening pass
## proves it (the separation raises node 1's lower bound past its band's
## upper bound), so prepare rejects it naming the separation; were the
## bounded analysis unable to prove this one, the run's `unsatisfied` would
## have to list the separation instead.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 1, height: 1 }, 2),
			edges: [{ from: 0, to: 1 }],
		},
		constraints: [
			Inside({ axis: X, nodes: [0], low: 0, high: 0 }),
			Inside({ axis: X, nodes: [1], low: 0, high: 5 }),
			Separate({ axis: X, first: 0, second: 1, gap: 10 }),
		],
	}
	match Constrained.prepare(input, Constrained.default_settings) {
		Ok(_) => False
		Err(problems) => problems == [UnsatisfiableSeparation(2)]
	}
}

## A pivot count of zero is independent of spacing and tolerance problems.
expect {
	settings = { ..Constrained.default_settings, mode: Pivots(0), node_gap: -1, tolerance: 0 }
	match Constrained.prepare(Constrained.default_input, settings) {
		Ok(_) => False
		Err(problems) => problems == [InvalidNodeGap, InvalidPivotCount, InvalidTolerance]
	}
}

## A positive pivot budget may exceed the number of nodes, even on empty input.
expect {
	settings = { ..Constrained.default_settings, mode: Pivots(16) }
	Constrained.layout(Constrained.default_input, settings, Constrained.default_run) == Constrained.layout(Constrained.default_input, Constrained.default_settings, Constrained.default_run)
}

## A pin and a rule can span components that a single pivot cannot reach.
expect {
	input = {
		graph: { nodes: List.repeat({ width: 12, height: 10 }, 3), edges: [{ from: 1, to: 0 }, { from: 2, to: 2 }] },
		constraints: [Align({ axis: Y, nodes: [0, 2] })],
	}
	settings = { ..Constrained.default_settings, mode: Pivots(1), pins: [{ node: 2, x: 40, y: 14 }] }
	args = Constrained.default_run
	match Constrained.prepare(input, settings) {
		Err(_) => False
		Ok(prepared) => {
			result = Constrained.layout_prepared(prepared, args)
			result.layout.positions.len() == 3 and result.layout.routes.len() == 2
				and result.layout.positions.get(2) == Ok({ x: 40, y: 14 })
				and result.unsatisfied.is_empty()
				and Constrained.layout_prepared(prepared, args) == result
				and Constrained.layout(input, settings, args) == Ok(result)
		}
	}
}

## The first member's group keeps its representative when it joins a
## larger group. Repeated members and rules on the other axis do nothing.
expect {
	rules = [
		Align({ axis: Y, nodes: [0, 1, 2] }),
		Align({ axis: Y, nodes: [3, 1] }),
		Align({ axis: Y, nodes: [4, 0, 4, 1] }),
		Align({ axis: Y, nodes: [5, 0] }),
		Align({ axis: X, nodes: [0, 6] }),
		Align({ axis: Y, nodes: [] }),
	]
	ConstrainedInternals.align_roots(rules, 7, Y) == [5, 5, 5, 5, 5, 5, 6]
		and ConstrainedInternals.align_roots(rules, 7, X) == [0, 1, 2, 3, 4, 5, 0]
}

## Bounds propagate in both directions. When the chain cannot fit,
## the third separation in input order first empties an interval.
expect {
	chain = [
		Separate({ axis: X, first: 2, second: 3, gap: 2 }),
		Separate({ axis: X, first: 1, second: 2, gap: 2 }),
		Separate({ axis: X, first: 0, second: 1, gap: 2 }),
	]
	forward = chain.map_with_index(|_, i| chain.get(2 - i) ?? crash "missing link")
	check = |rules, end| ConstrainedInternals.axis_analysis(rules, [{ node: 0, x: 0, y: 0 }, { node: 3, x: end, y: 0 }], 4, X).problems
	check(chain, 6).is_empty() and check(forward, 6).is_empty()
		and check(chain, 5) == [UnsatisfiableSeparation(2)]
		and check(forward, 5) == [UnsatisfiableSeparation(2)]
}

## No axis rules still gives the same bits as summing singleton groups.
expect {
	open = ConstrainedInternals.axis_rules_of(ConstrainedInternals.axis_analysis([], [], 1, X), 1)
	neg_zero = (0.F64 - 1.0) * 0.0
	pts = ConstrainedInternals.apply_rules([{ x: neg_zero, y: neg_zero }], { pin_at: [Free], axis_x: open, axis_y: open })
	pts.map(|p| (p.x.to_bits(), p.y.to_bits())) == [(0, 0)] and ConstrainedInternals.project_axis(pts, X, open).is_empty()
}

## Alignment alone uses the same node-order sum as the bounded
## projection. The other axis and singleton groups keep their bits
## apart from a negative zero, which the singleton sum clears.
expect {
	align = Align({ axis: Y, nodes: [2.U64, 1, 0] })
	axis = |constraints, which| ConstrainedInternals.axis_rules_of(ConstrainedInternals.axis_analysis(constraints, [], 4, which), 4)
	y = axis([align], Y)
	bounded = axis([align, Inside({ axis: Y, nodes: [1], low: 0.F64 - 20, high: 20.F64 })], Y)
	neg_zero = (0.F64 - 1.0) * 0.0
	points = [{ x: neg_zero, y: 1e30 }, { x: 1.F64, y: 0.F64 - 1e30 }, { x: 2, y: 9 }, { x: 3, y: neg_zero }]
	project = |rules| ConstrainedInternals.apply_rules(points, { pin_at: [], axis_x: axis([align], X), axis_y: rules }).map(|p| (p.x.to_bits(), p.y.to_bits()))
	got = project(y)
	y.intervals.is_empty() and y.constraints.is_empty() and got == project(bounded)
		and got == [(0, (3.F64).to_bits()), ((1.F64).to_bits(), (3.F64).to_bits()), ((2.F64).to_bits(), (3.F64).to_bits()), ((3.F64).to_bits(), 0)]
}

## Only the first two rules form a cycle. Its outgoing tail cannot
## explain a contradiction, even if every step increases a bound.
expect {
	rules = [
		Separate({ axis: X, first: 1, second: 0, gap: 2 }),
		Separate({ axis: X, first: 0, second: 1, gap: 0 }),
		Separate({ axis: X, first: 1, second: 2, gap: 1 }),
		Separate({ axis: X, first: 2, second: 3, gap: 1 }),
	]
	ConstrainedInternals.axis_analysis(rules, [], 4, X).problems == [UnsatisfiableSeparation(0)]
}

## Report independent contradictions in source order. Alignments can
## close a cycle, and a negative return gap can make another one legal.
expect {
	rules = [
		Separate({ axis: X, first: 4, second: 5, gap: F64.highest }),
		Separate({ axis: X, first: 5, second: 4, gap: F64.highest }),
		Align({ axis: X, nodes: [1, 2] }),
		Separate({ axis: X, first: 0, second: 1, gap: 6 }),
		Separate({ axis: X, first: 2, second: 0, gap: -5 }),
		Separate({ axis: X, first: 2, second: 3, gap: 1 }),
		Separate({ axis: X, first: 3, second: 2, gap: -1 }),
	]
	ConstrainedInternals.axis_analysis(rules, [], 6, X).problems == [UnsatisfiableSeparation(1), UnsatisfiableSeparation(4)]
}

## The signed sum is positive even though the small gap disappears
## when added to the first gap in floating point.
expect {
	check = |gap| {
		rules = [
			Separate({ axis: X, first: 0, second: 1, gap: F64.highest }),
			Separate({ axis: X, first: 1, second: 2, gap }),
			Separate({ axis: X, first: 2, second: 0, gap: 0 - F64.highest }),
		]
		ConstrainedInternals.axis_analysis(rules, [], 3, X).problems
	}
	check(1e-200) == [UnsatisfiableSeparation(2)] and check(0) == [] and check(-1) == []
}

## Returning over a chain with a small amount of slack is feasible.
## Two return rules to the start can still expose a positive cycle.
expect {
	chain = [
		Separate({ axis: X, first: 2, second: 3, gap: 1 }),
		Separate({ axis: X, first: 1, second: 2, gap: 1 }),
		Separate({ axis: X, first: 0, second: 1, gap: 1 }),
		Separate({ axis: X, first: 2, second: 1, gap: -2 }),
		Separate({ axis: X, first: 3, second: 0, gap: -3 }),
	]
	tighter = chain.append(Separate({ axis: X, first: 3, second: 0, gap: -2 }))
	ConstrainedInternals.axis_analysis(chain, [], 4, X).problems == []
		and ConstrainedInternals.axis_analysis(tighter, [], 4, X).problems == [UnsatisfiableSeparation(5)]
}

## A node with many outgoing rules tightens twice. If its first outgoing
## gap has already run, the next pass must carry the stronger bound on
## to the pin. Reversing every arrow exercises the upper bounds too.
expect {
	check = |forward| {
		rule = |a, b, gap| Separate({
			axis: X,
			first: if forward {
				a
			} else {
				b
			},
			second: if forward {
				b
			} else {
				a
			},
			gap,
		})
		rules = [
			rule(0, 2, 1),
			rule(2, 3, 1),
			rule(1, 2, 4),
			rule(2, 5, 1),
			rule(3, 4, 1),
		]
		last = if forward {
			5.F64
		} else {
			-5.F64
		}
		pins = [{ node: 0, x: 0, y: 0 }, { node: 1, x: 0, y: 0 }, { node: 4, x: last, y: 0 }]
		ConstrainedInternals.axis_analysis(rules, pins, 6, X).problems
	}
	check(True) == [UnsatisfiableSeparation(1)] and check(False) == [UnsatisfiableSeparation(1)]
}

## With every connected pair fixed, an isolated node still follows its rules.
expect {
	input = {
		graph: { nodes: List.repeat({ width: 1, height: 1 }, 3), edges: [{ from: 0, to: 1 }] },
		constraints: [Inside({ axis: X, nodes: [2], low: 9, high: 12 })],
	}
	pins = [{ node: 0, x: 2, y: 4 }, { node: 1, x: 6, y: 8 }]
	args = { ..Constrained.default_run, hints: List.repeat({ x: 0, y: 1 }, 3) }
	settings = { ..Constrained.default_settings, pins, mode: Pivots(3) }
	match Constrained.layout(input, settings, args) {
		Err(_) => False
		Ok(r) => r.convergence == { iterations: 1, converged: True } and r.unsatisfied == []
			and r.layout.positions == [{ x: 2, y: 4 }, { x: 6, y: 8 }, { x: 9, y: 1 }]
	}
}

## One pin fixes an alignment group. Intersecting bands fix the
## other node. Both axes stay fixed even after the gap check.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 10, height: 10 }, 3),
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		constraints: [
			Align({ axis: X, nodes: [0, 1] }),
			Align({ axis: Y, nodes: [0, 1, 2] }),
			Inside({ axis: X, nodes: [2], low: 15, high: 20 }),
			Inside({ axis: X, nodes: [2], low: 20, high: 30 }),
			Separate({ axis: X, first: 1, second: 2, gap: 15 }),
		],
	}
	for mode in [Exact, Pivots(3)] {
		settings = { ..Constrained.default_settings, mode, pins: [{ node: 0, x: 5, y: -0.F64 }] }
		match Constrained.prepare(input, settings) {
			Ok(prepared) => {
				match prepared.distances {
					AllPairs(data) if data.rows.is_empty() => {}
					_ => crash "fixed coordinates need no distance rows"
				}
				result = Constrained.layout_prepared(prepared, Constrained.default_run)
				if result.layout.positions.map(|p| p.x) != [5, 5, 20] or !result.layout.positions.all(|p| p.y == 0) or result.convergence != { iterations: 1, converged: True } or !result.unsatisfied.is_empty() {
					crash "fixed layout moved or failed to settle"
				}
			}
			Err(_) => crash "fixed coordinates are feasible"
		}
	}
	True
}

## A free coordinate can still move. An extreme fixed coordinate
## can make the objective nonfinite and change convergence.
expect {
	rules = |hi| [Inside({ axis: X, nodes: [0, 1], low: 2, high: hi })]
	fixed = |constraints| {
		axis = ConstrainedInternals.axis_analysis(constraints, [], 2, X)
		ConstrainedInternals.fixed_endpoints(ConstrainedInternals.axis_rules_of(axis, 2), [{ from: 0, to: 1 }])
	}
	fixed(rules(2)) and !fixed(rules(3)) and !fixed([])
		and !fixed([Inside({ axis: X, nodes: [0, 1], low: F64.highest, high: F64.highest })])
		and !fixed([Inside({ axis: X, nodes: [0], low: 2, high: 2 })])
}

## At 2^54 adding or subtracting one rounds back to the same
## coordinate. The solver checks the difference first, so its
## separation test still fails and the projection must run in full.
expect {
	x = 18014398509481984.F64
	axis = ConstrainedInternals.axis_analysis(
		[
			Inside({ axis: X, nodes: [0, 1], low: x, high: x }),
			Separate({ axis: X, first: 0, second: 1, gap: 1 }),
		],
		[],
		2,
		X,
	)
	axis.problems.is_empty() and !ConstrainedInternals.fixed_endpoints(ConstrainedInternals.axis_rules_of(axis, 2), [{ from: 0, to: 1 }])
}

## A partially clamped component still pulls the free node. Compare
## the coordinate bands with explicit pins through several iterations.
expect {
	ids = Paths.indices_up_to(9)
	graph = { nodes: List.repeat({ width: 4.F64, height: 3.F64 }, 9), edges: ids.drop_first(1).map(|i| { from: i - 1, to: i }) }
	fixed = ids.keep_if(|i| i != 3)
	rules = [Inside({ axis: X, nodes: fixed, low: 7.F64, high: 7.F64 }), Inside({ axis: Y, nodes: fixed, low: 3.F64, high: 3.F64 })]
	pins = fixed.map(|node| { node, x: 7.F64, y: 3.F64 })
	settings = { ..Constrained.default_settings, max_iterations: 4 }
	args = { ..Constrained.default_run, hints: List.repeat({ x: 7.F64, y: 3.F64 }, 9) }
	match (Constrained.prepare({ graph, constraints: rules }, settings), Constrained.layout({ graph, constraints: [] }, { ..settings, pins }, args)) {
		(Ok(prepared), Ok(reference)) => {
			actual = prepared.run(args)
			match prepared.distances {
				AllPairs(data) => !data.runs.is_empty() and actual.convergence == reference.convergence and actual.layout.positions == reference.layout.positions and actual.unsatisfied.is_empty()
				_ => False
			}
		}
		_ => False
	}
}

## Two paths stay fixed through bands and alignment. A loop has
## no distinct partner, so its node only needs its own projection.
expect {
	input = {
		graph: {
			nodes: List.repeat({ width: 1, height: 1 }, 5),
			edges: [{ from: 0, to: 2 }, { from: 3, to: 1 }, { from: 4, to: 4 }],
		},
		constraints: [
			Align({ axis: X, nodes: [0, 3] }),
			Inside({ axis: X, nodes: [3], low: 1, high: 1 }),
			Inside({ axis: X, nodes: [1, 2], low: 4, high: 4 }),
			Inside({ axis: Y, nodes: [0, 1, 2, 3], low: 8, high: 8 }),
			Inside({ axis: X, nodes: [4], low: 9, high: 12 }),
			Separate({ axis: X, first: 1, second: 4, gap: 5 }),
		],
	}
	args = { ..Constrained.default_run, hints: List.repeat({ x: 0, y: 1 }, 5) }
	for mode in [Exact, Pivots(5)] {
		settings = { ..Constrained.default_settings, mode }
		match Constrained.prepare(input, settings) {
			Ok(prepared) => {
				match prepared.distances {
					AllPairs(data) if data.rows.is_empty() => {}
					_ => crash "a loop needs no distance rows"
				}
				r = Constrained.layout_prepared(prepared, args)
				if r.layout.positions != [{ x: 1, y: 8 }, { x: 4, y: 8 }, { x: 4, y: 8 }, { x: 1, y: 8 }, { x: 9, y: 1 }] or r.convergence != { iterations: 1, converged: True } or !r.unsatisfied.is_empty() {
					crash "isolated projection changed"
				}
			}
			Err(_) => crash "independent bands are feasible"
		}
	}
	True
}

## An isolated variable can still force a separation through the
## anchor. The gap must hold throughout its band on either side.
expect {
	edges = [{ from: 0.U64, to: 1.U64 }]
	proved = |low, high, first, second| {
		rules = [
			Inside({ axis: X, nodes: [0, 1], low: 5.F64, high: 5.F64 }),
			Inside({ axis: X, nodes: [2], low, high }),
			Separate({ axis: X, first, second, gap: 1.F64 }),
		]
		axis = ConstrainedInternals.axis_analysis(rules, [], 3, X)
		axis.problems.is_empty() and ConstrainedInternals.fixed_endpoints(ConstrainedInternals.axis_rules_of(axis, 3), edges)
	}
	proved(0, 4, 2, 1) and !proved(0, 5, 2, 1)
		and proved(6, 9, 1, 2) and !proved(5, 9, 1, 2)
}
