import RoundedShifts
import EdgeIndex
import Geom
import Layered
import Graph
import Tree
import Constrained
import Route
import CompoundRouting
import RouteIndex
import RouteSort

## Recursive composition of layout groups. A group owns nodes directly or
## owns completed child groups; child boxes are laid out before their parent.
Compound := [
	Group(
		{
			children : List([Node(U64), Nested(Compound)]),
			algorithm : Compound.Algorithm,
			insets : Compound.Insets,
			header : Compound.Header,
			min_width : F64,
			min_height : F64,
		},
	),
].{

	## A layout family selected for one group. Rows and Columns expose only the
	## gap between adjacent completed children. Other variants reuse their
	## family's settings. Force, stress, and constrained pins identify global
	## nodes and use coordinates local to this group. Constrained rules likewise
	## identify global nodes; the group applies each rule to the direct child
	## containing that node. Put a rule in the lowest group that owns all of its
	## referenced nodes. Layered rules name global nodes or root-preorder groups
	## and arrange the distinct direct children containing those targets.
	## `same_layers` places siblings on one flow layer; `sibling_order` gives
	## their visible order within that layer. Non-ranking edges, edge weights,
	## and minimum spans use global graph edge indices, like every other edge
	## reference in `Input`; they shape this group's layers where their edge
	## joins two of its children, and non-ranking edges remain routed without
	## influencing layer assignment. Centered edge labels on such edges get
	## room in the group's layers, as in `Layered.layout`.
	Algorithm : [
		Rows({ gap : F64 }),
		Columns({ gap : F64 }),
		LayeredSweep(Compound.LayeredOptions),
		LayeredExact(Compound.ExactLayeredOptions),
		GraphCircular(Graph.CircularSettings),
		GraphForce({ settings : { node_gap : F64, repulsion : F64, gravity : F64, opening_angle : F64, max_iterations : U64, tolerance : F64 }, pins : List({ node : U64, x : F64, y : F64 }) }),
		GraphStress({ settings : { node_gap : F64, mode : [Exact, Pivots(U64)], max_iterations : U64, tolerance : F64 }, pins : List({ node : U64, x : F64, y : F64 }) }),
		GraphRadial({ root : [Auto, Node(U64)], ring_gap : F64, node_gap : F64, start_angle : F64, winding : [Clockwise, CounterClockwise] }),
		TreeTidy(Tree.Settings),
		TreeRadial(Tree.RadialSettings),
		ConstrainedStress({ settings : { node_gap : F64, max_iterations : U64, tolerance : F64 }, constraints : List(Constrained.Constraint), pins : List({ node : U64, x : F64, y : F64 }) }),
	]

	## Routing for the complete drawing. Straight connects node boundaries
	## directly. Orthogonal accepts the same visible spacing and path preferences
	## as `Route.layout` and additionally reserves parent-layout corridor space
	## from cross-group edge demand. Every crossed group boundary receives one
	## perpendicular portal; sparse group attachments override its side or exact
	## position.
	Routing : [Straight, Orthogonal(Route.Settings)]

	## A caller-visible item used by a layered group rule. Nodes use global graph
	## indices. Groups use the root-first preorder shared with `Result.groups`.
	Target : [Node(U64), Group(U64)]

	## Inputs specific to readable layered placement. Start with
	## `default_layered` and replace only the settings or authored rules the
	## diagram needs.
	LayeredOptions : { settings : Layered.Settings, edge_weights : List({ edge : U64, weight : F64 }), min_spans : List({ edge : U64, span : U64 }), same_layers : List({ first : Compound.Target, second : Compound.Target }), sibling_order : List({ before : Compound.Target, after : Compound.Target }), non_ranking_edges : List(U64) }

	## Inputs specific to bounded exact layered placement. Its fields have the
	## same meaning as `LayeredOptions`; `settings` additionally caps search work.
	ExactLayeredOptions : { settings : Layered.ExactSettings, edge_weights : List({ edge : U64, weight : F64 }), min_spans : List({ edge : U64, span : U64 }), same_layers : List({ first : Compound.Target, second : Compound.Target }), sibling_order : List({ before : Compound.Target, after : Compound.Target }), non_ranking_edges : List(U64) }

	## Empty space reserved between a group's outer boundary and its contents.
	## Use `uniform_insets` for ordinary boxes, or change individual sides when
	## a diagram needs asymmetric space.
	Insets : { top : F64, right : F64, bottom : F64, left : F64 }

	## An optional geometric band reserved at the top of a group. Orthogonal
	## routes avoid this rectangle, so callers can safely draw a measured title
	## or other header content there. The top inset separates the bottom of this
	## band from the group's children.
	Header : [None, Reserve({ height : F64 })]

	## The complete graph, recursive ownership tree, routing choice, and optional
	## edge attachment/label data. Every graph node must occur exactly once in
	## `root`. Boundary rules use global node indices. Group attachments use the
	## same root-first preorder as `Result.groups`; group 0 is the drawing's outer
	## boundary and cannot be an attachment target. Routing applies after every
	## group has placed its children, and group attachments require Orthogonal.
	Input : {
		graph : {
			nodes : List({ width : F64, height : F64 }),
			edges : List({ from : U64, to : U64 }),
		},
		attachments : List(Route.AttachmentRule),
		group_attachments : List(Route.GroupAttachmentRule),
		boundaries : List(Route.BoundaryRule),
		edge_labels : List(Route.EdgeLabel),
		root : Compound,
		routing : Routing,
	}

	## The seed selects deterministic variants for force/stress groups. Hints
	## are global-node aligned; a full finite list seeds child proxy placement.
	RunArgs : { seed : U32, hints : List({ x : F64, y : F64 }) }

	## All independently detectable input, group, algorithm, constraint, and
	## routing problems. Group indices use root-first preorder; pin and
	## constraint indices refer to their algorithm payload lists.
	Problem : [
		InvalidNodeWidth(U64),
		InvalidNodeHeight(U64),
		MissingEdgeStart(U64, U64),
		MissingEdgeEnd(U64, U64),
		MissingMember(U64),
		DuplicateMember(U64),
		MissingGroupNode(U64, U64),
		InvalidInset(U64, Route.Side),
		InvalidHeaderHeight(U64),
		InvalidRootGroupAttachment(U64),
		InvalidGroupAttachmentEdge(U64),
		InvalidGroupAttachmentGroup(U64),
		InvalidGroupAttachmentOffset(U64),
		DuplicateGroupAttachment(U64),
		GroupAttachmentNotBoundary(U64),
		GroupAttachmentNeedsOrthogonal(U64),
		HeaderAttachmentConflict(U64, U64),
		InvalidMinimumWidth(U64),
		InvalidMinimumHeight(U64),
		InvalidGap(U64),
		MissingPin(U64, U64),
		InvalidPin(U64, U64),
		MissingConstraintNode(U64, U64, U64),
		MissingLayerTarget(U64, U64, Target),
		LayerTargetsNotSiblings(U64, U64),
		MissingNonRankingEdge(U64, U64, U64),
		NonRankingEdgeNotBetweenSiblings(U64, U64, U64),
		InvalidGroupAlgorithm(U64),
		InvalidTreeTopology(U64),
		RouteProblem(Route.Problem),
	]

	## The outer rectangle, child-content rectangle, and optional reserved header
	## for one group. Group geometry is returned in root-first preorder.
	GroupGeometry : { rect : Geom.Rect, content : Geom.Rect, header : [None, Some(Geom.Rect)] }

	## Index-aligned node and edge geometry plus root-first group geometry. The
	## root outer rectangle equals `layout.bounds` and contains every child group,
	## route, and label box; its content rectangle excludes its insets and header.
	Result : {
		layout : {
			positions : List({ x : F64, y : F64 }),
			routes : List(Geom.Route),
			bounds : { x : F64, y : F64, width : F64, height : F64 },
		},

		## Root-first preorder, so parent containment can be checked in one pass.
		groups : List(GroupGeometry),
		label_anchors : List({ x : F64, y : F64 }),
		attachments : List(Route.EdgeAttachments),
		group_crossings : List(List(Route.GroupCrossing)),
	}

	## Build equal insets on all four sides.
	uniform_insets : F64 -> Insets
	uniform_insets = |amount| { top: amount, right: amount, bottom: amount, left: amount }

	## Sixteen layout units on every side.
	default_insets : Insets
	default_insets = Compound.uniform_insets(16)

	## An empty row group with 24 units between children, 16-unit insets, and no
	## reserved header.
	## Replace its fields by record update when building each recursive group.
	default_group : Compound
	default_group = Group({
		children: [],
		algorithm: Rows({ gap: 24 }),
		insets: Compound.default_insets,
		header: None,
		min_width: 0,
		min_height: 0,
	})

	## Ordinary readable layered settings with empty optional rule lists. Use as
	## `LayeredSweep({ ..Compound.default_layered, settings: ... })`.
	default_layered : LayeredOptions
	default_layered = { settings: Layered.default_settings, edge_weights: [], min_spans: [], same_layers: [], sibling_order: [], non_ranking_edges: [] }

	## Ordinary bounded exact settings with empty optional rule lists. Use this
	## for small groups where ordering quality matters more than layout cost.
	default_exact_layered : ExactLayeredOptions
	default_exact_layered = { settings: Layered.default_exact_settings, edge_weights: [], min_spans: [], same_layers: [], sibling_order: [], non_ranking_edges: [] }

	## Default deterministic orthogonal routing. Replace or record-update it on
	## `Input` when the whole drawing needs different routing.
	default_routing : Routing
	default_routing = Orthogonal(Route.default_settings)

	## Empty graph and group with default orthogonal routing.
	default_input : Input
	default_input = { graph: { nodes: [], edges: [] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root: Compound.default_group, routing: Compound.default_routing }

	## Fixed seed and no position hints.
	default_run : RunArgs
	default_run = { seed: 0, hints: [] }

	## Validate the complete recursive input and lay out every group bottom-up.
	## Every global node must occur exactly once. Output positions and routes
	## retain global node and edge order; group geometry uses root preorder.
	layout : Input, RunArgs -> [Ok(Result), Err(List(Problem))]
	layout = |input, args| {
		walked = CompoundInternals.walk(input)
		problems = CompoundInternals.problems(input, walked)
		if problems.is_empty() {
			Ok(CompoundInternals.place(input, args, walked))
		} else {
			Err(problems)
		}
	}
}

CompoundInternals :: {}.{
	zero_count : U64
	zero_count = 0

	# A group's parent always has a smaller preorder index. Moving the
	# larger endpoint up until both coincide visits exactly the boundaries
	# the edge crosses. Validation gives every node one immediate owner.
	routing_loads : Input, List(Frame) -> List(U64)
	routing_loads = |input, frames| {
		var $owners = List.repeat(0.U64, input.graph.nodes.len())
		for index in 0..<frames.len() {
			Group(group) = (frames.get(index) ?? crash "missing group").value
			for child in group.children {
				match child {
					Node(node) => {
						$owners = $owners.set(node, index) ?? []
					}
					Nested(_) => {}
				}
			}
		}
		var $loads = List.repeat(0.U64, frames.len())
		for edge in input.graph.edges {
			var $a = $owners.get(edge.from) ?? crash "missing start"
			var $b = $owners.get(edge.to) ?? crash "missing end"
			while $a != $b {
				index = $a.max($b)
				$loads = $loads.set(index, ($loads.get(index) ?? 0) + 1) ?? []
				$a = $a.min($b)
				$b = (frames.get(index) ?? crash "missing parent").parent
			}
		}
		$loads
	}

	reserve_algorithm_corridor : Compound.Algorithm, F64 -> Compound.Algorithm
	reserve_algorithm_corridor = |algorithm, amount| if amount == 0 {
		algorithm
	} else {
		match algorithm {
			Rows(payload) => Rows({ gap: payload.gap + amount })
			Columns(payload) => Columns({ gap: payload.gap + amount })
			LayeredSweep(payload) => LayeredSweep({ ..payload, settings: { ..payload.settings, layer_gap: payload.settings.layer_gap + amount } })
			LayeredExact(payload) => LayeredExact({ ..payload, settings: { ..payload.settings, layer_gap: payload.settings.layer_gap + amount } })
			GraphCircular(settings) => GraphCircular({ ..settings, node_gap: settings.node_gap + amount })
			GraphForce(payload) => GraphForce({ ..payload, settings: { ..payload.settings, node_gap: payload.settings.node_gap + amount } })
			GraphStress(payload) => GraphStress({ ..payload, settings: { ..payload.settings, node_gap: payload.settings.node_gap + amount } })
			GraphRadial(payload) => GraphRadial({ ..payload, node_gap: payload.node_gap + amount })
			TreeTidy(settings) => TreeTidy({ ..settings, sibling_gap: settings.sibling_gap + amount, subtree_gap: settings.subtree_gap + amount, level_gap: settings.level_gap + amount })
			TreeRadial(settings) => TreeRadial({ ..settings, sibling_gap: settings.sibling_gap + amount, subtree_gap: settings.subtree_gap + amount, ring_gap: settings.ring_gap + amount })
			ConstrainedStress(payload) => ConstrainedStress({ ..payload, settings: { ..payload.settings, node_gap: payload.settings.node_gap + amount } })
		}
	}

	reserve_routing : Compound, U64, U64, Route.Settings -> Compound
	reserve_routing = |group_value, own_load, max_child_load, settings| {
		Group(group) = group_value
		corridor : F64
		corridor = if max_child_load == CompoundInternals.zero_count {
			0
		} else {
			settings.obstacle_gap + max_child_load.to_f64() * settings.edge_gap
		}
		capacity : F64
		capacity = if own_load == CompoundInternals.zero_count {
			0
		} else {
			(own_load + 1).to_f64() * settings.edge_gap
		}
		Group({
			..group,
			algorithm: CompoundInternals.reserve_algorithm_corridor(group.algorithm, corridor),
			min_width: group.min_width.max(capacity),
			min_height: group.min_height.max(capacity),
		})
	}

	problems : Input, Walk -> List(Problem)
	problems = |input, walked| {
		node_count = input.graph.nodes.len()
		node_problems = input.graph.nodes.map_with_index(
			|node, i| {
				width_problem = if F64.is_finite(node.width) and node.width >= 0 {
					[]
				} else {
					[InvalidNodeWidth(i)]
				}
				height_problem = if F64.is_finite(node.height) and node.height >= 0 {
					[]
				} else {
					[InvalidNodeHeight(i)]
				}
				List.concat(width_problem, height_problem)
			},
		).join()
		edge_problems = input.graph.edges.map_with_index(
			|edge, i| {
				start = if edge.from < node_count {
					[]
				} else {
					[MissingEdgeStart(i, edge.from)]
				}
				end = if edge.to < node_count {
					[]
				} else {
					[MissingEdgeEnd(i, edge.to)]
				}
				List.concat(start, end)
			},
		).join()
		root_attachment_problems = input.group_attachments.fold_with_index(
			[],
			|acc, rule, i| if rule.group == 0 {
				acc.append(InvalidRootGroupAttachment(i))
			} else {
				acc
			},
		)
		infos = if input.group_attachments.is_empty() and input.attachments.is_empty() {
			[]
		} else {
			walked.groups.map_with_index(
				|frame, index| {
					Group(group) = frame.value
					{
						index,
						members: walked.members.sublist({ start: frame.start, len: frame.end - frame.start }),
						header: group.header != None,
						top_inset: group.insets.top,
					}
				},
			)
		}
		# A stable sort keeps the first occurrence, including for invalid
		# references. Collect the diagnostics in the original rule order.
		rule_at = |i| input.group_attachments.get(i) ?? crash "missing attachment"
		order = RouteSort.by(
			input.group_attachments.len(),
			|i, j| {
				a = rule_at(i)
				b = rule_at(j)
				a.edge < b.edge or (a.edge == b.edge and a.group < b.group)
			},
		)
		var $duplicates = List.repeat(False, order.len())
		var $previous = None
		for i in order {
			rule = rule_at(i)
			key = Some((rule.edge, rule.group))
			if $previous == key {
				$duplicates = $duplicates.set(i, True) ?? []
			}
			$previous = key
		}
		duplicates = $duplicates
		group_attachment_problems = input.group_attachments.fold_with_index(
			[],
			|acc, rule, i| {
				edge_valid = rule.edge < input.graph.edges.len()
				group_valid = rule.group < infos.len()
				a = if edge_valid {
					acc
				} else {
					acc.append(InvalidGroupAttachmentEdge(i))
				}
				b = if group_valid {
					a
				} else {
					a.append(InvalidGroupAttachmentGroup(i))
				}
				c = match rule.attachment {
					Fixed(payload) if !F64.is_finite(payload.offset) or payload.offset < 0 or payload.offset > 1 => b.append(InvalidGroupAttachmentOffset(i))
					_ => b
				}
				d = if duplicates.get(i) ?? False {
					c.append(DuplicateGroupAttachment(i))
				} else {
					c
				}
				if edge_valid and group_valid and rule.group > 0 {
					edge = input.graph.edges.get(rule.edge) ?? { from: 0, to: 0 }
					members = (infos.get(rule.group) ?? { index: 0, members: [], header: False, top_inset: 0 }).members
					if members.contains(edge.from) != members.contains(edge.to) {
						d
					} else {
						d.append(GroupAttachmentNotBoundary(i))
					}
				} else {
					d
				}
			},
		)
		group_attachment_routing_problems = match input.routing {
			Straight => input.group_attachments.map_with_index(|_, i| GroupAttachmentNeedsOrthogonal(i))
			Orthogonal(_) => []
		}
		membership = CompoundInternals.membership_problems(walked.members, node_count)
		route_settings = match input.routing {
			Straight => Route.default_settings
			Orthogonal(settings) => settings
		}
		header_attachment_problems = match input.routing {
			Straight => []
			Orthogonal(settings) => infos.fold(
				[],
				|acc, info| if info.header and info.top_inset < settings.obstacle_gap {
					input.attachments.fold_with_index(
						acc,
						|found, rule, i| {
							node = match input.graph.edges.get(rule.edge) {
								Ok(edge) => match rule.endpoint {
									From => edge.from
									To => edge.to
								}
								Err(_) => node_count
							}
							top = match rule.attachment {
								On(Top) | Fixed({ side: Top, .. }) => True
								_ => False
							}
							if top and info.members.contains(node) {
								found.append(HeaderAttachmentConflict(i, info.index))
							} else {
								found
							}
						},
					)
				} else {
					acc
				},
			)
		}
		route_problem = Route.validate({ graph: input.graph, positions: List.repeat({ x: 0, y: 0 }, node_count), groups: [], memberships: [], attachments: input.attachments, boundaries: input.boundaries, group_attachments: [], edge_labels: input.edge_labels, shared_ends: [], waypoints: [], guides: [] }, route_settings).keep_oks(
			|problem| match problem {
				InvalidNodeWidth(_) | InvalidNodeHeight(_) | PositionCountMismatch | InvalidPosition(_) | InvalidEdgeFrom(_) | InvalidEdgeTo(_) => Err({})
				_ => Ok(RouteProblem(problem))
			},
		)
		[node_problems, edge_problems, walked.problems, membership, root_attachment_problems, group_attachment_problems, group_attachment_routing_problems, header_attachment_problems, route_problem].join()
	}

	membership_problems : List(U64), U64 -> List(Problem)
	membership_problems = |members, node_count| {
		var $counts = List.repeat(CompoundInternals.zero_count, node_count)
		for node in members {
			# walk already reports references outside the graph.
			if node < node_count {
				count = $counts.get(node) ?? 0
				$counts = $counts.set(node, count + 1) ?? []
			}
		}
		$counts.fold_with_index(
			[],
			|acc, count, node| match count {
				0 => acc.append(MissingMember(node))
				1 => acc
				_ => acc.append(DuplicateMember(node))
			},
		)
	}

	# Group and member ranges are contiguous in preorder. Diagnostics
	# for settings precede the children. Algorithm checks follow them.
	Frame : { value : Compound, parent : U64, start : U64, end : U64, next : U64 }
	Walk : { groups : List(Frame), members : List(U64), problems : List(Problem), splits : Splits }

	walk : Input -> Walk
	walk = |input| {
		count = input.graph.nodes.len()
		var $groups = [{ value: input.root, parent: 0.U64, start: 0.U64, end: 0.U64, next: 0.U64 }]
		var $members = []
		var $issues = CompoundInternals.group_settings(input.root, 0)
		var $splits = Unbuilt
		var $scratch = []
		var $stack = [(0.U64, 0.U64)]
		while !$stack.is_empty() {
			(index, i) = $stack.last() ?? crash "group traversal"
			$stack = $stack.drop_last(1)
			frame = $groups.get(index) ?? crash "missing group"
			Group(spec) = frame.value
			match spec.children.get(i) {
				Ok(child) => {
					$stack = $stack.append((index, i + 1))
					match child {
						Nested(value) => {
							child_index = $groups.len()
							$groups = $groups.append({ value, parent: index, start: $members.len(), end: 0, next: 0 })
							$issues = $issues.concat(CompoundInternals.group_settings(value, child_index))
							$stack = $stack.append((child_index, 0))
						}
						Node(node) => {
							$members = $members.append(node)
							if node >= count {
								$issues = $issues.append(MissingGroupNode(index, node))
							}
						}
					}
				}
				Err(_) => {
					# Each cursor points at a group we already entered.
					next = $groups.len()
					$groups = $groups.set(index, { ..frame, end: $members.len(), next }) ?? []
					match spec.algorithm {
						Rows(_) | Columns(_) => {}
						_ => {
							if index != 0 and $splits == Unbuilt {
								$splits = CompoundInternals.split_index(input)
							}
							local = CompoundInternals.project_children(index, $groups, $members, input.graph, $splits, $scratch, False)
							$issues = $issues.concat(CompoundInternals.algorithm_problems(frame.value, count, input.graph.edges, index, next, local))
							$scratch = local.owners.by_node
						}
					}
				}
			}
		}
		{ groups: $groups, members: $members, problems: $issues, splits: $splits }
	}

	group_settings : Compound, U64 -> List(Problem)
	group_settings = |group_value, group_index| {
		Group(group) = group_value
		inset_problem = |amount, side| if F64.is_finite(amount) and amount >= 0 {
			[]
		} else {
			[InvalidInset(group_index, side)]
		}
		header_problems = match group.header {
			None => []
			Reserve({ height }) if F64.is_finite(height) and height >= 0 => []
			Reserve(_) => [InvalidHeaderHeight(group_index)]
		}
		[
			inset_problem(group.insets.top, Top),
			inset_problem(group.insets.right, Right),
			inset_problem(group.insets.bottom, Bottom),
			inset_problem(group.insets.left, Left),
			header_problems,
			if F64.is_finite(group.min_width) and group.min_width >= 0 {
				[]
			} else {
				[InvalidMinimumWidth(group_index)]
			},
			if F64.is_finite(group.min_height) and group.min_height >= 0 {
				[]
			} else {
				[InvalidMinimumHeight(group_index)]
			},
			if match group.algorithm {
				Rows(payload) | Columns(payload) => F64.is_finite(payload.gap) and payload.gap >= 0
				_ => True
			} {
				[]
			} else {
				[InvalidGap(group_index)]
			},
		].join()
	}

	algorithm_problems : Compound, U64, List({ from : U64, to : U64 }), U64, U64, Projection -> List(Problem)
	algorithm_problems = |group_value, node_count, edges, group_index, group_end, projection| {
		Group(group) = group_value
		{ owners, indexed_local_edges } = projection
		pins = match group.algorithm {
			GraphForce(payload) => payload.pins
			GraphStress(payload) => payload.pins
			ConstrainedStress(payload) => payload.pins
			_ => []
		}
		constraints = match group.algorithm {
			ConstrainedStress(payload) => payload.constraints
			_ => []
		}
		pin_problems = pins.map_with_index(
			|pin, i|
				if pin.node >= node_count or CompoundInternals.child_of(owners, pin.node) == None {
					[MissingPin(group_index, i)]
				} else if !F64.is_finite(pin.x) or !F64.is_finite(pin.y) {
					[InvalidPin(group_index, i)]
				} else {
					[]
				},
		).join()
		constraint_problems = constraints.map_with_index(
			|constraint, i| {
				CompoundInternals.constraint_nodes(constraint).map(
					|node| if node < node_count and CompoundInternals.child_of(owners, node) != None {
						[]
					} else {
						[MissingConstraintNode(group_index, i, node)]
					},
				).join()
			},
		).join()
		local_edges = indexed_local_edges.map(|edge| { from: edge.from, to: edge.to })
		layer_rules = match group.algorithm {
			LayeredSweep(payload) => { same_layers: payload.same_layers, sibling_order: payload.sibling_order, non_ranking_edges: payload.non_ranking_edges, edge_weights: payload.edge_weights, min_spans: payload.min_spans }
			LayeredExact(payload) => { same_layers: payload.same_layers, sibling_order: payload.sibling_order, non_ranking_edges: payload.non_ranking_edges, edge_weights: payload.edge_weights, min_spans: payload.min_spans }
			_ => { same_layers: [], sibling_order: [], non_ranking_edges: [], edge_weights: [], min_spans: [] }
		}
		target_rule_problems = layer_rules.same_layers.map_with_index(
			|rule, i| CompoundInternals.target_pair_problems(owners, group_index, group_end, i, rule.first, rule.second),
		).join().concat(
			layer_rules.sibling_order.map_with_index(
				|rule, i| CompoundInternals.target_pair_problems(owners, group_index, group_end, i, rule.before, rule.after),
			).join(),
		)
		non_ranking_problems = layer_rules.non_ranking_edges.map_with_index(
			|edge, i| if edge >= edges.len() {
				[MissingNonRankingEdge(group_index, i, edge)]
			} else if !indexed_local_edges.any(|local| local.edge == edge) {
				[NonRankingEdgeNotBetweenSiblings(group_index, i, edge)]
			} else {
				[]
			},
		).join()
		tree_problem = match group.algorithm {
			TreeTidy(_) | TreeRadial(_) if CompoundInternals.tree_order(group.children.len(), local_edges) == None => [InvalidTreeTopology(group_index)]
			_ => []
		}
		local_constraints = constraints.keep_oks(|constraint| CompoundInternals.local_constraint(constraint, owners))
		projected = CompoundInternals.project_layer_rules(owners, group_index, indexed_local_edges, edges.len(), layer_rules, [])
		algorithm_check = CompoundInternals.algorithm_positions(group.algorithm, List.repeat({ width: 0, height: 0 }, group.children.len()), local_edges, [], [], local_constraints, projected, 0)
		algorithm_problem = if algorithm_check.valid {
			[]
		} else {
			[InvalidGroupAlgorithm(group_index)]
		}
		[pin_problems, constraint_problems, target_rule_problems, non_ranking_problems, tree_problem, algorithm_problem].join()
	}

	place : Input, RunArgs, Walk -> Result
	place = |input, args, walked| {
		loads = match input.routing {
			Orthogonal(_) if !input.graph.edges.is_empty() => CompoundInternals.routing_loads(input, walked.groups)
			_ => []
		}
		placed = CompoundInternals.place_groups(input, args, walked, loads)
		Group(root_spec) = input.root
		positions = placed.positions
		straight = || CompoundRouting.straight_routes(input.graph.edges, input.graph.nodes, positions, input.attachments)
		routed = match input.routing {
			Orthogonal(settings) if !input.graph.edges.is_empty() => {
				route_group_rects = placed.groups.drop_first(1).map(|geometry| geometry.rect)
				boxes = route_group_rects.map(|rect| { min_x: rect.x, min_y: rect.y, max_x: rect.x + rect.width, max_y: rect.y + rect.height })
				ranges = RouteIndex.ranges_for(boxes)
				route_groups = route_group_rects.map_with_index(
					|rect, i| {
						box = boxes.get(i) ?? crash "missing group bounds"
						parent = match CompoundInternals.containing_group(boxes, ranges, box, i) {
							Some(j) => Parent(j)
							None => Root
						}
						{ rect, parent }
					},
				)
				memberships = positions.fold_with_index(
					[],
					|acc, point, node| {
						query = { min_x: point.x, max_x: point.x, min_y: point.y, max_y: point.y }
						match CompoundInternals.containing_group(boxes, ranges, query, boxes.len()) {
							Some(group) => acc.append({ node, group })
							None => acc
						}
					},
				)
				route_gap = settings.obstacle_gap
				header_obstacles = placed.groups.keep_oks(
					|geometry| match geometry.header {
						Some(rect) => Ok({ x: rect.x + route_gap.min(rect.width / 2), y: rect.y + route_gap.min(rect.height / 2), width: (rect.width - route_gap * 2).max(0), height: (rect.height - route_gap * 2).max(0) })
						None => Err({})
					},
				)
				route_nodes = input.graph.nodes.concat(header_obstacles.map(|rect| { width: rect.width, height: rect.height }))
				route_positions = positions.concat(header_obstacles.map(|rect| { x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 }))
				route_graph = { nodes: route_nodes, edges: input.graph.edges }
				route_group_attachments = input.group_attachments.keep_oks(
					|rule| if rule.group == 0 {
						Err({})
					} else {
						Ok({ ..rule, group: rule.group - 1 })
					},
				)
				match Route.layout({ graph: route_graph, positions: route_positions, groups: route_groups, memberships, attachments: input.attachments, boundaries: input.boundaries, group_attachments: route_group_attachments, edge_labels: input.edge_labels, shared_ends: [], waypoints: [], guides: [] }, settings) {
					Ok(result) => { positions: result.layout.positions.drop_last(header_obstacles.len()), routes: result.layout.routes, bounds: result.layout.bounds, label_anchors: result.label_anchors, attachments: result.attachments, group_crossings: result.group_crossings }
					Err(_) => { positions, routes: straight(), bounds: placed.rect, label_anchors: [], attachments: [], group_crossings: List.repeat([], input.graph.edges.len()) }
				}
			}
			_ => {
				straight_routes = straight()
				{ positions, routes: straight_routes, bounds: placed.rect, label_anchors: input.edge_labels.map(|label| CompoundRouting.route_anchor(straight_routes.get(label.edge) ?? Polyline([]), label.placement)), attachments: [], group_crossings: List.repeat([], input.graph.edges.len()) }
			}
		}
		shift = match (positions.first(), routed.positions.first()) {
			(Ok(before), Ok(after)) => { x: after.x - before.x, y: after.y - before.y }
			_ => { x: 0, y: 0 }
		}
		placed_groups = placed.groups.map(|geometry| CompoundInternals.move_group_geometry(geometry, shift))
		stitched_routes = routed.routes
		raw_label_anchors = routed.label_anchors
		header_height = match root_spec.header {
			None => 0
			Reserve(payload) => payload.height
		}
		root_content = match placed.groups.first() {
			Ok(geometry) => geometry.content
			Err(_) => placed.rect
		}
		extent = CompoundRouting.drawing_extent(root_content, shift, input.graph.nodes, routed.positions, stitched_routes, input.edge_labels, raw_label_anchors)
		normalize = { x: root_spec.insets.left - extent.x, y: root_spec.insets.top + header_height - extent.y }
		root_width = Geom.saturate(extent.width + root_spec.insets.left + root_spec.insets.right)
		root_height = Geom.saturate(extent.height + root_spec.insets.top + header_height + root_spec.insets.bottom)
		move_point = |point| { x: Geom.saturate(point.x + normalize.x), y: Geom.saturate(point.y + normalize.y) }
		positions_final = routed.positions.map(move_point)
		routes_final = stitched_routes.map(|route| CompoundRouting.move_route(route, normalize))
		attachments_final = routed.attachments.map(|ends| { from: { ..ends.from, point: move_point(ends.from.point) }, to: { ..ends.to, point: move_point(ends.to.point) } })
		group_crossings_final = routed.group_crossings.map(|crossings| crossings.map(|crossing| { ..crossing, point: move_point(crossing.point) }))
		groups = placed_groups.map_with_index(
			|geometry, i| if i == 0 {
				{
					rect: { x: 0, y: 0, width: root_width, height: root_height },
					content: { x: root_spec.insets.left, y: root_spec.insets.top + header_height, width: extent.width, height: extent.height },
					header: match root_spec.header {
						None => None
						Reserve(_) => Some({ x: 0, y: 0, width: root_width, height: header_height })
					},
				}
			} else {
				CompoundInternals.move_group_geometry(geometry, normalize)
			},
		)
		label_anchors = raw_label_anchors.map(move_point)
		{ layout: { positions: positions_final, routes: routes_final, bounds: { x: 0, y: 0, width: root_width, height: root_height } }, groups, label_anchors, attachments: attachments_final, group_crossings: group_crossings_final }
	}

	# Groups can touch or overlap. Keep the last enclosing box in
	# preorder, even when the index visits candidates in a different order.
	containing_group : List(RouteIndex.Bounds), List(RouteIndex.Bounds), RouteIndex.Bounds, U64 -> [Some(U64), None]
	containing_group = |boxes, ranges, query, limit| {
		if limit == 0 {
			return None
		}
		var $at = 1.U64
		var $best = None
		while $at != 0 {
			box = RouteIndex.bound_at(boxes, ranges, $at)
			contains = box.min_x <= query.min_x and box.min_y <= query.min_y and box.max_x >= query.max_x and box.max_y >= query.max_y
			if contains and $at < boxes.len() {
				$at = $at * 2
			} else {
				if contains and $at - boxes.len() < limit {
					i = $at - boxes.len()
					$best = match $best {
						Some(j) => Some(j.max(i))
						None => Some(i)
					}
				}
				while $at % 2 == 1 {
					$at = $at // 2
				}
				if $at > 0 {
					$at = $at + 1
				}
			}
		}
		$best
	}

	proxy_positions_for = |group_value, proxy_nodes, input, args, group_index, projection| {
		Group(group) = group_value
		sizes = input.graph.nodes
		edges = input.graph.edges
		labels = match group.algorithm {
			LayeredSweep(_) | LayeredExact(_) => input.edge_labels
			_ => []
		}
		hints = args.hints
		seed = args.seed
		match group.algorithm {
			Rows(payload) => CompoundInternals.linear_positions(proxy_nodes, payload.gap, False)
			Columns(payload) => CompoundInternals.linear_positions(proxy_nodes, payload.gap, True)
			_ => {
				{ owners, indexed_local_edges } = projection
				local_hints = if hints.len() != sizes.len() {
					[]
				} else {
					match group.algorithm {
						TreeTidy(_) | TreeRadial(_) | GraphCircular(_) | GraphRadial(_) | LayeredExact(_) => []
						_ => owners.partitions.map(|members| CompoundInternals.member_hint(members, hints))
					}
				}
				pins = match group.algorithm {
					GraphForce(payload) => payload.pins
					GraphStress(payload) => payload.pins
					ConstrainedStress(payload) => payload.pins
					_ => []
				}
				constraints = match group.algorithm {
					ConstrainedStress(payload) => payload.constraints
					_ => []
				}
				local_pins = pins.keep_oks(
					|pin| match CompoundInternals.child_of(owners, pin.node) {
						Some(node) => Ok({ node, x: pin.x, y: pin.y })
						None => Err({})
					},
				)
				local_constraints = constraints.keep_oks(|constraint| CompoundInternals.local_constraint(constraint, owners))
				layer_rules = match group.algorithm {
					LayeredSweep(payload) => { same_layers: payload.same_layers, sibling_order: payload.sibling_order, non_ranking_edges: payload.non_ranking_edges, edge_weights: payload.edge_weights, min_spans: payload.min_spans }
					LayeredExact(payload) => { same_layers: payload.same_layers, sibling_order: payload.sibling_order, non_ranking_edges: payload.non_ranking_edges, edge_weights: payload.edge_weights, min_spans: payload.min_spans }
					_ => { same_layers: [], sibling_order: [], non_ranking_edges: [], edge_weights: [], min_spans: [] }
				}
				local_edges = indexed_local_edges.map(|edge| { from: edge.from, to: edge.to })
				projected = CompoundInternals.project_layer_rules(owners, group_index, indexed_local_edges, edges.len(), layer_rules, labels)
				usable_hints = if hints.len() == sizes.len() and local_hints.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y)) {
					local_hints
				} else {
					[]
				}
				CompoundInternals.algorithm_positions(group.algorithm, proxy_nodes, local_edges, usable_hints, local_pins, local_constraints, projected, seed).positions
			}
		}
	}

	local_geometry = |group_value, proxy_nodes, proxy_positions| {
		Group(group) = group_value
		content_width = proxy_nodes.map_with_index(|item, i| (proxy_positions.get(i) ?? { x: 0, y: 0 }).x + item.width / 2).fold(0, |a, b| a.max(b))
		content_height = proxy_nodes.map_with_index(|item, i| (proxy_positions.get(i) ?? { x: 0, y: 0 }).y + item.height / 2).fold(0, |a, b| a.max(b))
		header_height = match group.header {
			None => 0
			Reserve(payload) => payload.height
		}
		natural_width = content_width + group.insets.left + group.insets.right
		natural_height = content_height + group.insets.top + header_height + group.insets.bottom
		width = Geom.saturate(natural_width.max(group.min_width))
		height = Geom.saturate(natural_height.max(group.min_height))
		center_dx = (width - natural_width).max(0) / 2
		center_dy = (height - natural_height).max(0) / 2
		root_rect = { x: 0, y: 0, width, height }
		content = { x: group.insets.left, y: group.insets.top + header_height, width: Geom.saturate(width - group.insets.left - group.insets.right), height: Geom.saturate(height - group.insets.top - header_height - group.insets.bottom) }
		header = match group.header {
			None => None
			Reserve(_) => Some({ x: 0, y: 0, width, height: header_height })
		}
		root_geometry = { rect: root_rect, content, header }
		{ geometry: root_geometry, center: { x: center_dx, y: center_dy }, header_height }
	}

	# Each child moves first into its parent's content, then by the
	# centering adjustment. Preserve that rounding order on both axes.
	Shift : { amount : F64, total : F64, unit : U64, repeats : U64, after : U64 }

	# Spacing of the largest power-of-two grid containing this offset,
	# expressed as an exponent. Zero lies on every grid.
	unit_of : F64 -> U64
	unit_of = |value| {
		bits = value.to_bits()
		if bits == 0 {
			U64.highest
		} else if value > 0 and F64.is_finite(value) {
			bits.shr_zf_wrap(52).max(1) + bits.count_trailing_zero_bits().to_u64().min(52)
		} else {
			0
		}
	}

	append_shift : List(Shift), U64, F64 -> List(Shift)
	append_shift = |steps, parent, amount| {
		prev = steps.get(parent) ?? crash "missing ancestor offset"
		if amount.to_bits() == 0 and prev.amount > 0 {
			return steps.append(prev)
		}
		total = prev.total + amount
		common = prev.unit.min(CompoundInternals.unit_of(amount))
		unit = if (total.to_bits().shr_zf_wrap(52) <= common and F64.is_finite(total)) common else 0
		same = prev.amount == amount and amount > 0
		steps.append({
			amount,
			total,
			unit,
			repeats: if (same) prev.repeats + 1 else 1,
			after: if (same) prev.after else parent,
		})
	}

	make_paths = |frames, translations| {
		identity = { amount: 0.F64, total: 0.F64, unit: U64.highest, repeats: 0.U64, after: 0.U64 }
		var $x = List.with_capacity(frames.len() * 2).append(identity).append(identity)
		var $y = List.with_capacity(frames.len() * 2).append(identity).append(identity)
		for i in 1..<frames.len() {
			parent = (frames.get(i) ?? crash "missing frame").parent * 2 + 1
			shift = translations.get(i) ?? crash "missing translation"
			$x = CompoundInternals.append_shift($x, parent, shift.center.x)
			$y = CompoundInternals.append_shift($y, parent, shift.center.y)
			$x = CompoundInternals.append_shift($x, i * 2, shift.delta.x)
			$y = CompoundInternals.append_shift($y, i * 2, shift.delta.y)
		}
		{ x: $x, y: $y }
	}

	# Equal positive shifts advance by a fixed number of representable
	# values while the exponent stays constant. On a half-way tie the
	# first addition rounds to even, so the following strides agree.
	repeat_shift : F64, F64, U64 -> F64
	repeat_shift = |start, amount, count| {
		var $value = start
		var $left = count
		while $left > 0 {
			before = $value
			$value = Geom.saturate(before + amount)
			$left = $left - 1
			if $left == 0 or $value == before {
				break
			}
			bits = $value.to_bits()
			exp = bits.shr_zf_wrap(52)
			if before >= 0 and before.to_bits().shr_zf_wrap(52) == exp {
				next = Geom.saturate($value + amount)
				if next == $value {
					break
				}
				if next.to_bits().shr_zf_wrap(52) == exp {
					stride = next.to_bits() - bits
					end = bits.bitwise_or(4503599627370495)
					jump = ((end - bits) // stride).min($left)
					$value = F64.from_bits(bits + jump * stride)
					$left = $left - jump
				}
			}
		}
		$value
	}

	translate : List(Shift), U64, F64 -> F64
	translate = |steps, owner, start| {
		var $i = owner * 2 + 1
		var $value = start
		while $i > 1 {
			step = steps.get($i) ?? crash "missing shift"
			# Positive partial sums never exceed the final sum. If the
			# spacing there divides every operand, any order is exact.
			if step.unit > 0 {
				total = $value + step.total
				common = step.unit.min(CompoundInternals.unit_of($value))
				if total.to_bits().shr_zf_wrap(52).max(1) <= common and F64.is_finite(total) {
					return total
				}
			}
			$value = if step.repeats > 1 {
				CompoundInternals.repeat_shift($value, step.amount, step.repeats)
			} else {
				Geom.saturate($value + step.amount)
			}
			$i = step.after
		}
		$value
	}

	# The three result sets each follow the same path through a stack
	# of nested groups. Translate them together when walking all those
	# paths independently would repeat a long chain of rounded shifts.
	Batch : { origins : List(F64), contents : List(F64), nodes : List(F64) }
	empty_batch : Batch
	empty_batch = { origins: [], contents: [], nodes: [] }

	batch = |steps, frames, translations, groups, local, horizontal| {
		n = frames.len()
		if n < 32 {
			return CompoundInternals.empty_batch
		}
		# Short paths, identical shifts and exact sums already have
		# constant-cost shortcuts.
		var $cursor = n * 2 - 1
		for _ in 0..<16.U64 {
			if $cursor <= 1 {
				return CompoundInternals.empty_batch
			}
			step = steps.get($cursor) ?? crash "missing path"
			if step.unit > 0 {
				return CompoundInternals.empty_batch
			}
			$cursor = step.after
		}
		axis = |p| if (horizontal) p.x else p.y
		var $gaps = List.with_capacity(n * 2)
		var $origins = List.with_capacity(n)
		var $contents = List.with_capacity(n)
		for k in 0..<n {
			i = n - 1 - k
			g = groups.get(i) ?? crash "missing group"
			at = $gaps.len()
			$origins = $origins.append({ at, value: 0.F64 })
			$contents = $contents.append({ at, value: if (horizontal) g.content.x else g.content.y })
			if i > 0 {
				if (frames.get(i) ?? crash "missing frame").parent != i - 1 {
					return CompoundInternals.empty_batch
				}
				shift = translations.get(i) ?? crash "missing translation"
				for gap in [axis(shift.delta), axis(shift.center)] {
					if !(gap >= 0 and F64.is_finite(gap)) {
						return CompoundInternals.empty_batch
					}
					if gap > 0 {
						$gaps = $gaps.append(gap)
					}
				}
			}
		}
		origins = $origins
		gaps = $gaps
		# A node's input index need not follow the order of the groups.
		order = RouteSort.by_value(local.map(|item| (n - 1 - item.owner).to_f64()))
		node_starts = order.map(
			|id| {
				item = local.get(id) ?? crash "missing node"
				at = (origins.get(n - 1 - item.owner) ?? crash "missing owner").at
				{ at, value: axis(item.point) }
			},
		)
		values = RoundedShifts.ordered(gaps, node_starts)
		var $nodes = List.repeat(0.F64, values.len())
		for i in 0..<values.len() {
			id = order.get(i) ?? crash "missing node index"
			$nodes = $nodes.set(id, values.get(i) ?? crash "missing translation") ?? []
		}
		{ origins: RoundedShifts.ordered(gaps, origins).rev(), contents: RoundedShifts.ordered(gaps, $contents).rev(), nodes: $nodes }
	}

	# Allocate one record per group. The reverse pass needs only
	# child sizes. The forward pass shares each path to the root.
	place_groups : Input, RunArgs, Walk, List(U64) -> { positions : List({ x : F64, y : F64 }), groups : List(Compound.GroupGeometry), rect : { x : F64, y : F64, width : F64, height : F64 } }
	place_groups = |input, args, walked, loads| {
		count = walked.groups.len()
		sizes = input.graph.nodes
		zero = { x: 0.F64, y: 0.F64 }
		empty = { x: 0.F64, y: 0.F64, width: 0.F64, height: 0.F64 }
		var $groups = List.repeat({ rect: empty, content: empty, header: None }, count)
		var $translations = List.repeat({ delta: zero, center: zero }, count)
		var $local = List.repeat({ owner: 0.U64, point: zero }, sizes.len())
		var $scratch = []
		for offset in 0..<count {
			index = count - 1 - offset
			frame = walked.groups.get(index) ?? crash "missing group"
			Group(spec) = frame.value
			var $next = index + 1
			var $max_load = 0.U64
			var $boxes = List.with_capacity(spec.children.len())
			for child in spec.children {
				match child {
					Node(node) => {
						size = sizes.get(node) ?? crash "missing node size"
						$boxes = $boxes.append({ width: size.width, height: size.height, id: node, nested: False })
					}
					Nested(_) => {
						rect = ($groups.get($next) ?? crash "missing child geometry").rect
						$boxes = $boxes.append({ width: rect.width, height: rect.height, id: $next, nested: True })
						$max_load = $max_load.max(loads.get($next) ?? 0)
						$next = (walked.groups.get($next) ?? crash "missing child").next
					}
				}
			}
			value = match input.routing {
				Orthogonal(settings) if !loads.is_empty() => CompoundInternals.reserve_routing(frame.value, loads.get(index) ?? 0, $max_load, settings)
				_ => frame.value
			}
			boxes = $boxes
			proxy = boxes.map(|box| { width: box.width, height: box.height })
			projection = CompoundInternals.project_children(index, walked.groups, walked.members, input.graph, walked.splits, $scratch, args.hints.len() == sizes.len())
			points = CompoundInternals.proxy_positions_for(value, proxy, input, args, index, projection)
			$scratch = projection.owners.by_node
			{ geometry, center, header_height } = CompoundInternals.local_geometry(value, proxy, points)
			$groups = $groups.set(index, geometry) ?? []
			# Walk assigned each group a distinct slot. Validation
			# proved that every node occurs in exactly one group.
			for i in 0..<boxes.len() {
				box = boxes.get(i) ?? crash "missing box"
				x = box.width / 2
				y = box.height / 2
				point = points.get(i) ?? { x, y }
				dx = point.x - x + spec.insets.left
				dy = point.y - y + spec.insets.top + header_height
				if box.nested {
					$translations = $translations.set(box.id, { delta: { x: dx, y: dy }, center }) ?? []
				} else {
					p = { x: Geom.saturate(x + dx + center.x), y: Geom.saturate(y + dy + center.y) }
					$local = $local.set(box.id, { owner: index, point: p }) ?? []
				}
			}
		}
		paths = CompoundInternals.make_paths(walked.groups, $translations)
		xs = CompoundInternals.batch(paths.x, walked.groups, $translations, $groups, $local, True)
		ys = CompoundInternals.batch(paths.y, walked.groups, $translations, $groups, $local, False)
		coord = |values, steps, i, owner, value| match values.get(i) {
			Ok(x) => Geom.saturate(x)
			Err(_) => CompoundInternals.translate(steps, owner, value)
		}
		positions = $local.map_with_index(
			|item, i| {
				x: coord(xs.nodes, paths.x, i, item.owner, item.point.x),
				y: coord(ys.nodes, paths.y, i, item.owner, item.point.y),
			},
		)
		groups = $groups.map_with_index(
			|geometry, i| {
				move = |rect, x, y| {
					..rect,
					x: coord(x, paths.x, i, i, rect.x),
					y: coord(y, paths.y, i, i, rect.y),
				}
				{
					rect: move(geometry.rect, xs.origins, ys.origins),
					content: move(geometry.content, xs.contents, ys.contents),
					header: match geometry.header {
						None => None
						Some(rect) => Some(move(rect, xs.origins, ys.origins))
					},
				}
			},
		)
		{ positions, groups, rect: (groups.first() ?? crash "missing root").rect }
	}

	move_group_geometry = |geometry, delta| {
		move_rect = |rect| { x: Geom.saturate(rect.x + delta.x), y: Geom.saturate(rect.y + delta.y), width: rect.width, height: rect.height }
		{
			rect: move_rect(geometry.rect),
			content: move_rect(geometry.content),
			header: match geometry.header {
				None => None
				Some(rect) => Some(move_rect(rect))
			},
		}
	}

	algorithm_positions = |algorithm, nodes, edges, hints, pins, constraints, layered, seed| {
		fallback = |vertical| CompoundInternals.linear_positions(nodes, 24, vertical)
		layered_hints = hints.map_with_index(|point, node| { node, x: point.x, y: point.y })
		match algorithm {
			Rows(payload) => { positions: CompoundInternals.linear_positions(nodes, payload.gap, False), valid: True }
			Columns(payload) => { positions: CompoundInternals.linear_positions(nodes, payload.gap, True), valid: True }
			LayeredSweep(payload) =>
				match Layered.layout({ ..Layered.default_input, graph: { nodes, edges }, edge_weights: layered.edge_weights, min_spans: layered.min_spans, edge_labels: layered.edge_labels, layer_constraints: layered.layer_constraints, order_constraints: layered.order_constraints, non_ranking_edges: layered.non_ranking_edges }, { ..payload.settings, routing: Straight }, { ..Layered.default_run, hints: layered_hints }) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			LayeredExact(payload) =>
				match Layered.layout_exact({ ..Layered.default_input, graph: { nodes, edges }, edge_weights: layered.edge_weights, min_spans: layered.min_spans, edge_labels: layered.edge_labels, layer_constraints: layered.layer_constraints, order_constraints: layered.order_constraints, non_ranking_edges: layered.non_ranking_edges }, { ..payload.settings, routing: Straight }) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			GraphCircular(settings) =>
				match Graph.layout_circular({ nodes, edges }, settings) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			GraphForce(payload) => {
				settings = { node_gap: payload.settings.node_gap, repulsion: payload.settings.repulsion, gravity: payload.settings.gravity, opening_angle: payload.settings.opening_angle, max_iterations: payload.settings.max_iterations, tolerance: payload.settings.tolerance, pins }
				match Graph.layout_force({ nodes, edges }, settings, { seed, hints }) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			}
			GraphStress(payload) => {
				settings = { node_gap: payload.settings.node_gap, mode: payload.settings.mode, max_iterations: payload.settings.max_iterations, tolerance: payload.settings.tolerance, pins }
				match Graph.layout_stress({ nodes, edges }, settings, { seed, hints }) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			}
			GraphRadial(settings) =>
				match Graph.layout_radial({ nodes, edges }, settings) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			TreeTidy(_) | TreeRadial(_) => match CompoundInternals.tree_order(nodes.len(), edges) {
				None => { positions: fallback(False), valid: False }
				Some(tree) => {
					spec = CompoundInternals.tree_from(tree, nodes)
					laid = match algorithm {
						TreeTidy(settings) => Tree.layout(spec, settings)
						TreeRadial(settings) => Tree.layout_radial(spec, settings)
						_ => crash "expected tree algorithm"
					}
					match laid {
						Ok(result) => {
							# The traversal visits each child exactly once.
							positions = tree.order.fold_with_index(
								List.repeat({ x: 0, y: 0 }, nodes.len()),
								|points, node, i| points.set(node, result.layout.positions.get(i) ?? crash "missing tree position") ?? [],
							)
							{ positions, valid: True }
						}
						Err(_) => { positions: fallback(False), valid: False }
					}
				}
			}
			ConstrainedStress(payload) => {
				settings = { mode: Exact, node_gap: payload.settings.node_gap, max_iterations: payload.settings.max_iterations, tolerance: payload.settings.tolerance, pins }
				match Constrained.layout({ graph: { nodes, edges }, constraints }, settings, { seed, hints }) {
					Ok(result) => { positions: result.layout.positions, valid: True }
					Err(_) => { positions: fallback(False), valid: False }
				}
			}
		}
	}

	linear_positions : List({ width : F64, height : F64 }), F64, Bool -> List({ x : F64, y : F64 })
	linear_positions = |nodes, gap, vertical| nodes.fold(
		{ cursor: 0, positions: [] },
		|state, node| {
			position = if vertical {
				{ x: node.width / 2, y: state.cursor + node.height / 2 }
			} else {
				{ x: state.cursor + node.width / 2, y: node.height / 2 }
			}
			next = state.cursor + (
				if vertical {
					node.height
				} else {
					node.width
				}
			) + gap
			{ cursor: next, positions: state.positions.append(position) }
		},
	).positions

	# Each edge can join different children in exactly one group. Process
	# it at the later endpoint in preorder, while that group is open.
	Branch : { group : U64, child : U64 }
	Splits : [Unbuilt, Invalid, Indexed({ rows : EdgeIndex.Table, links : List({ group : U64, from : U64, to : U64 }), positions : List(U64) })]

	split_index : Input -> Splits
	split_index = |input| {
		edges = input.graph.edges
		count = input.graph.nodes.len()
		outgoing = EdgeIndex.build(count, edges, True)
		incoming = EdgeIndex.build(count, edges, False)
		# A self link denotes an open group. Its child is the branch
		# currently being visited. A closed group points to its parent.
		root : Branch
		root = { group: 0.U64, child: 0.U64 }
		var $parents = [root]
		var $owners = List.repeat(root, count)
		var $positions = List.repeat(count, count)
		var $seen = 0.U64
		var $links = List.repeat({ group: U64.highest, from: 0.U64, to: 0.U64 }, edges.len())
		var $stack = [(input.root, 0.U64, 0.U64)]
		while !$stack.is_empty() {
			(value, index, i) = $stack.last() ?? crash "missing open group"
			$stack = $stack.drop_last(1)
			Group(spec) = value
			match spec.children.get(i) {
				Ok(item) => {
					$stack = $stack.append((value, index, i + 1))
					at = { group: index, child: i }
					$parents = $parents.set(index, at) ?? []
					match item {
						Nested(nested) => {
							child = $parents.len()
							$parents = $parents.append({ group: child, child: 0 })
							$stack = $stack.append((nested, child, 0))
						}
						Node(v) => {
							# Duplicate and missing references need the local
							# first-occurrence rule to report all problems.
							if v >= count or ($positions.get(v) ?? 0) != count {
								return Invalid
							}
							$positions = $positions.set(v, $seen) ?? []
							$seen = $seen + 1
							$owners = $owners.set(v, at) ?? []
							for source in [True, False] {
								row = if (source) outgoing else incoming
								for edge in EdgeIndex.items(row, v) {
									e = edges.get(edge) ?? crash "missing incident edge"
									u = if (source) e.to else e.from
									if u != v and ($positions.get(u) ?? count) != count {
										# The first open ancestor contains both endpoints.
										# Compress closed links to its immediate child.
										start = $owners.get(u) ?? crash "missing earlier child"
										var $left = start
										var $right = $parents.get(start.group) ?? crash "missing owner"
										while $right.group != $left.group {
											$left = $right
											$right = $parents.get($left.group) ?? crash "missing ancestor"
										}
										var $cursor = start.group
										while $cursor != $left.group {
											parent = $parents.get($cursor) ?? crash "missing parent"
											$parents = $parents.set($cursor, $left) ?? []
											$cursor = parent.group
										}
										$owners = $owners.set(u, $left) ?? []
										from = if (source) $right.child else $left.child
										to = if (source) $left.child else $right.child
										$links = $links.set(edge, { group: $left.group, from, to }) ?? []
									}
								}
							}
						}
					}
				}
				Err(_) => {
					if !$stack.is_empty() {
						(_, parent, next) = $stack.last() ?? crash "missing parent"
						$parents = $parents.set(index, { group: parent, child: next - 1 }) ?? []
					}
				}
			}
		}
		# Bucketing in input order preserves parallel edges and tree
		# sibling order. Missing endpoints and loops have no group.
		links = $links
		rows = EdgeIndex.build($parents.len(), links.map(|x| { from: x.group, to: x.group }), True)
		Indexed({ rows, links, positions: $positions })
	}

	# Reuse a single node table for every group in a pass. The group
	# index distinguishes live entries from previous groups' children.
	Owners : { group : U64, by_node : List(Branch), by_group : List(U64), partitions : List(List(U64)), ranges : List({ end : U64, next : U64 }), start : U64, positions : List(U64) }
	Projection : { owners : Owners, indexed_local_edges : List({ edge : U64, from : U64, to : U64 }) }

	project_children = |index, frames, members, graph, splits, scratch, hinted| {
		frame = frames.get(index) ?? crash "missing group"
		Group(spec) = frame.value
		match spec.algorithm {
			Rows(_) | Columns(_) => return { owners: { group: index, by_node: scratch, by_group: [], partitions: [], ranges: [], start: 0, positions: [] }, indexed_local_edges: [] }
			_ => {}
		}
		# A group without local rules only needs the edges. A position
		# hint or target can also require the original member ranges.
		match splits {
			Indexed(table) => {
				indexed_local_edges = EdgeIndex.items(table.rows, index).map(
					|edge| {
						link = table.links.get(edge) ?? crash "missing group link"
						{ edge, from: link.from, to: link.to }
					},
				)
				needs_targets = match spec.algorithm {
					GraphForce(p) => !p.pins.is_empty()
					GraphStress(p) => !p.pins.is_empty()
					ConstrainedStress(p) => !p.pins.is_empty() or !p.constraints.is_empty()
					LayeredSweep(p) => !p.same_layers.is_empty() or !p.sibling_order.is_empty()
					LayeredExact(p) => !p.same_layers.is_empty() or !p.sibling_order.is_empty()
					_ => False
				}
				needs_members = hinted and match spec.algorithm {
					GraphForce(_) | GraphStress(_) | ConstrainedStress(_) | LayeredSweep(_) => True
					_ => False
				}
				if !needs_members and !needs_targets {
					return { owners: { group: index, by_node: scratch, by_group: [], partitions: [], ranges: [], start: 0, positions: [] }, indexed_local_edges }
				}
				# Immediate children occupy consecutive intervals of both
				# preorder lists. Empty groups can have equal end positions.
				var $ranges = List.with_capacity(spec.children.len())
				var $parts = []
				var $child_group = index + 1
				var $end = frame.start
				for child in spec.children {
					before = $end
					match child {
						Node(_) => {
							$end = $end + 1
						}
						Nested(_) => {
							entry = frames.get($child_group) ?? crash "missing child"
							$child_group = entry.next
							$end = entry.end
						}
					}
					$ranges = $ranges.append({ end: $end, next: $child_group })
					if needs_members {
						$parts = $parts.append(members.sublist({ start: before, len: $end - before }))
					}
				}
				return { owners: { group: index, by_node: scratch, by_group: [], partitions: $parts, ranges: $ranges, start: frame.start, positions: table.positions }, indexed_local_edges }
			}
			_ => {}
		}
		count = graph.nodes.len()
		var $by_node = if (scratch.is_empty()) List.repeat({ group: U64.highest, child: 0.U64 }, count) else scratch
		var $partitions = []
		var $by_group = []
		var $next = index + 1

		for child in spec.children {
			i = $partitions.len()
			nodes = match child {
				Node(node) => [node]
				Nested(_) => {
					item = frames.get($next) ?? crash "missing child"
					$by_group = $by_group.concat(List.repeat(i, item.next - $next))
					$next = item.next
					members.sublist({ start: item.start, len: item.end - item.start })
				}
			}
			for node in nodes {
				# Keep the first occurrence while reporting duplicate members.
				match $by_node.get(node) {
					Ok(old) if old.group != index => {
						$by_node = $by_node.set(node, { group: index, child: i }) ?? []
					}
					_ => {}
				}
			}
			$partitions = $partitions.append(nodes)
		}
		owners = { group: index, by_node: $by_node, by_group: $by_group, partitions: $partitions, ranges: [], start: 0, positions: [] }
		# The root of a flat input and malformed memberships use
		# the original edge order directly.
		var $edges = []
		for edge in 0..<graph.edges.len() {
			item = graph.edges.get(edge) ?? crash "missing edge"
			match (CompoundInternals.child_of(owners, item.from), CompoundInternals.child_of(owners, item.to)) {
				(Some(from), Some(to)) if from != to => {
					$edges = $edges.append({ edge, from, to })
				}
				_ => {}
			}
		}
		{ owners, indexed_local_edges: $edges }
	}

	child_of : Owners, U64 -> [Some(U64), None]
	child_of = |owners, node| {
		if !owners.ranges.is_empty() {
			i = owners.positions.get(node) ?? U64.highest
			if i < owners.start {
				return None
			}
			return CompoundInternals.in_range(owners.ranges, i, False)
		}
		match owners.by_node.get(node) {
			Ok(owner) => if (owner.group == owners.group) Some(owner.child) else None
			# Preserve independent diagnostics when both a member and an edge
			# refer to the same missing node.
			Err(_) => match owners.partitions.find_first_index(|members| members.contains(node)) {
				Ok(i) => Some(i)
				Err(_) => None
			}
		}
	}

	in_range = |ranges, key, group| {
		var $lo = 0.U64
		var $hi = ranges.len()
		while $lo < $hi {
			mid = $lo + ($hi - $lo) // 2
			item = ranges.get(mid) ?? crash "missing child interval"
			end = if (group) item.next else item.end
			if key < end {
				$hi = mid
			} else {
				$lo = mid + 1
			}
		}
		if ($lo < ranges.len()) Some($lo) else None
	}

	target_owner = |owners, group_index, target| match target {
		Node(node) => CompoundInternals.child_of(owners, node)
		Group(index) if index > group_index and !owners.ranges.is_empty() => CompoundInternals.in_range(owners.ranges, index, True)
		Group(index) if index > group_index => match owners.by_group.get(index - group_index - 1) {
			Ok(i) => Some(i)
			Err(_) => None
		}
		Group(_) => None
	}

	target_pair_problems = |owners, group_index, group_end, item, first, second| {
		first_owner = CompoundInternals.target_owner(owners, group_index, first)
		second_owner = CompoundInternals.target_owner(owners, group_index, second)
		first_valid = match first {
			Node(_) => first_owner != None
			Group(index) => index < group_end and first_owner != None
		}
		second_valid = match second {
			Node(_) => second_owner != None
			Group(index) => index < group_end and second_owner != None
		}
		missing = [
			if first_valid {
				[]
			} else {
				[MissingLayerTarget(group_index, item, first)]
			},
			if second_valid {
				[]
			} else {
				[MissingLayerTarget(group_index, item, second)]
			},
		].join()
		if !missing.is_empty() {
			missing
		} else if first_owner == second_owner {
			[LayerTargetsNotSiblings(group_index, item)]
		} else {
			[]
		}
	}

	## Layer rules in the group's own terms: targets become child indices and
	## global edge indices become indices into the group's edges. A weight or
	## span on an edge outside the graph keeps an out-of-range index, so the
	## layered check reports it; one on an edge laid out by another group is
	## left to that group.
	project_layer_rules : Owners, U64, List({ edge : U64, from : U64, to : U64 }), U64, { same_layers : List({ first : Compound.Target, second : Compound.Target }), sibling_order : List({ before : Compound.Target, after : Compound.Target }), non_ranking_edges : List(U64), edge_weights : List({ edge : U64, weight : F64 }), min_spans : List({ edge : U64, span : U64 }) }, List(Route.EdgeLabel) -> { layer_constraints : List(Layered.LayerConstraint), order_constraints : List({ before : U64, after : U64 }), non_ranking_edges : List(U64), edge_weights : List({ edge : U64, weight : F64 }), min_spans : List({ edge : U64, span : U64 }), edge_labels : List(Route.EdgeLabel) }
	project_layer_rules = |owners, group_index, indexed_edges, edge_count, rules, labels| {
		owner = |target| CompoundInternals.target_owner(owners, group_index, target)
		none = indexed_edges.len() + edge_count
		# indexed_edges carries source indices from the global edge list.
		local_of = if rules.edge_weights.is_empty() and rules.min_spans.is_empty() and labels.is_empty() {
			[]
		} else {
			indexed_edges.fold_with_index(List.repeat(none, edge_count), |table, local, i| table.set(local.edge, i) ?? [])
		}
		local_edge : U64 -> [Some(U64), None]
		local_edge = |edge| if edge >= edge_count {
			Some(indexed_edges.len() + edge)
		} else {
			index = local_of.get(edge) ?? none
			if index == none {
				None
			} else {
				Some(index)
			}
		}
		edge_weights = rules.edge_weights.keep_oks(
			|item| match local_edge(item.edge) {
				Some(edge) => Ok({ edge, weight: item.weight })
				None => Err({})
			},
		)
		min_spans = rules.min_spans.keep_oks(
			|item| match local_edge(item.edge) {
				Some(edge) => Ok({ edge, span: item.span })
				None => Err({})
			},
		)
		edge_labels = labels.keep_oks(
			|label| if label.edge >= edge_count {
				Err({})
			} else {
				match local_edge(label.edge) {
					Some(edge) => Ok({ ..label, edge })
					None => Err({})
				}
			},
		)
		layer_constraints = rules.same_layers.keep_oks(
			|rule| match (owner(rule.first), owner(rule.second)) {
				(Some(first), Some(second)) if first != second => Ok(SameLayer({ first, second }))
				_ => Err({})
			},
		)
		order_constraints = rules.sibling_order.keep_oks(
			|rule| match (owner(rule.before), owner(rule.after)) {
				(Some(before), Some(after)) if before != after => Ok({ before, after })
				_ => Err({})
			},
		)
		non_ranking_edges = rules.non_ranking_edges.keep_oks(
			|edge| indexed_edges.fold_with_index(
				Err({}),
				|found, local, i| if local.edge == edge {
					Ok(i)
				} else {
					found
				},
			),
		)
		{ layer_constraints, order_constraints, non_ranking_edges, edge_weights, min_spans, edge_labels }
	}

	constraint_nodes : Constrained.Constraint -> List(U64)
	constraint_nodes = |constraint| match constraint {
		Separate(payload) => [payload.first, payload.second]
		Align(payload) => payload.nodes
		Inside(payload) => payload.nodes
	}

	local_constraint : Constrained.Constraint, Owners -> Try(Constrained.Constraint, {})
	local_constraint = |constraint, owners| match constraint {
		Separate(payload) => match (CompoundInternals.child_of(owners, payload.first), CompoundInternals.child_of(owners, payload.second)) {
			(Some(first), Some(second)) => Ok(Separate({ ..payload, first, second }))
			_ => Err({})
		}
		Align(payload) => {
			nodes = payload.nodes.keep_oks(
				|node| match CompoundInternals.child_of(owners, node) {
					Some(owner) => Ok(owner)
					None => Err({})
				},
			)
			if nodes.len() == payload.nodes.len() {
				Ok(Align({ nodes, axis: payload.axis }))
			} else {
				Err({})
			}
		}
		Inside(payload) => {
			nodes = payload.nodes.keep_oks(
				|node| match CompoundInternals.child_of(owners, node) {
					Some(owner) => Ok(owner)
					None => Err({})
				},
			)
			if nodes.len() == payload.nodes.len() {
				Ok(Inside({ ..payload, nodes }))
			} else {
				Err({})
			}
		}
	}

	TreeOrder : { order : List(U64), counts : List(U64) }

	tree_order : U64, List({ from : U64, to : U64 }) -> [Some(TreeOrder), None]
	tree_order = |count, edges| {
		if count == 0 or edges.len() != count - 1 {
			return None
		}
		# The absent link is count. An unassigned child has no parent yet.
		var $first = List.repeat(count, count)
		var $next = List.repeat(None, count)
		var $counts = List.repeat(0.U64, count)
		for edge in edges {
			if edge.from >= count or edge.to >= count or ($next.get(edge.to) ?? None) != None {
				return None
			}
			$next = $next.set(edge.to, Some($first.get(edge.from) ?? count)) ?? []
			$first = $first.set(edge.from, edge.to) ?? []
			$counts = $counts.set(edge.from, ($counts.get(edge.from) ?? 0) + 1) ?? []
		}
		# With count - 1 distinct children there is exactly one root. No
		# cycle can be reached from it, but a separate cycle may remain.
		root = $next.find_first_index(|link| link == None) ?? crash "missing root"
		var $stack = [root]
		var $order = List.with_capacity(count)
		while !$stack.is_empty() {
			node = $stack.last() ?? crash "missing node"
			$stack = $stack.drop_last(1)
			$order = $order.append(node)
			# Push in reverse edge order so the first child is visited first.
			var $child = $first.get(node) ?? count
			while $child < count {
				$stack = $stack.append($child)
				$child = match $next.get($child) {
					Ok(Some(next)) => next
					_ => count
				}
			}
		}
		if $order.len() == count {
			Some({ order: $order, counts: $counts })
		} else {
			None
		}
	}

	tree_from : TreeOrder, List({ width : F64, height : F64 }) -> Tree.Spec
	tree_from = |tree, nodes| {
		specs = tree.order.fold_rev(
			[],
			|node, stack| {
				size = nodes.get(node) ?? crash "missing child size"
				count = tree.counts.get(node) ?? 0
				children = stack.take_last(count).rev()
				stack.drop_last(count).append({ width: size.width, height: size.height, children })
			},
		)
		specs.first() ?? crash "missing tree"
	}

	member_hint : List(U64), List({ x : F64, y : F64 }) -> { x : F64, y : F64 }
	member_hint = |members, hints| {
		points = members.keep_oks(|node| hints.get(node))
		if points.is_empty() {
			{ x: 0, y: 0 }
		} else {
			count = points.len().to_f64()
			{ x: points.map(|p| p.x).sum() / count, y: points.map(|p| p.y).sum() / count }
		}
	}
}

## Empty recursive input is total.
expect match Compound.layout(Compound.default_input, Compound.default_run) {
	Ok(result) => List.is_empty(result.layout.positions) and List.is_empty(result.layout.routes) and result.layout.bounds == { x: 0, y: 0, width: 32, height: 32 } and result.groups == [{ rect: { x: 0, y: 0, width: 32, height: 32 }, content: { x: 16, y: 16, width: 0, height: 0 }, header: None }] and List.is_empty(result.label_anchors) and List.is_empty(result.attachments) and List.is_empty(result.group_crossings)
	Err(_) => False
}

## Insets and header height are independent geometric inputs, so all invalid
## sides are reported together instead of silently repaired.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, insets: { top: 0 - 1.0, right: F64.infinity, bottom: 3, left: 0 - 2.0 }, header: Reserve({ height: 0 - 4.0 }) })
	match Compound.layout({ ..Compound.default_input, root }, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				InvalidInset(0, Top) => True
				_ => False
			},
		) and List.any(
			problems,
			|problem| match problem {
				InvalidInset(0, Right) => True
				_ => False
			},
		) and List.any(
			problems,
			|problem| match problem {
				InvalidInset(0, Left) => True
				_ => False
			},
		) and List.any(
			problems,
			|problem| match problem {
				InvalidHeaderHeight(0) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Layered groups accept caller-visible node and group targets. Rules are
## projected to direct children, while a decorative reverse relationship can
## still be routed without creating a ranking cycle.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	child = |node| Group({ ..base, children: [Node(node)], insets: Compound.uniform_insets(2) })
	algorithm = LayeredSweep({ ..Compound.default_layered, same_layers: [{ first: Group(1), second: Group(2) }], sibling_order: [{ before: Node(0), after: Node(1) }], non_ranking_edges: [2] })
	root = Group({ ..base, children: [Nested(child(0)), Nested(child(1)), Nested(child(2))], algorithm })
	input = { ..Compound.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 2 }, { from: 1, to: 2 }, { from: 2, to: 0 }] }, root, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => {
			first = result.layout.positions.get(0) ?? { x: 0, y: 1 }
			second = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			first.y == second.y and first.x < second.x and result.layout.routes.len() == 3
		}
		Err(_) => False
	}
}

## Invalid authored rules are aggregated and identify their containing group
## and source-list position instead of being silently dropped.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	algorithm = LayeredSweep({ ..Compound.default_layered, same_layers: [{ first: Node(0), second: Group(9) }], non_ranking_edges: [4] })
	root = Group({ ..base, children: [Node(0)], algorithm })
	input = { ..Compound.default_input, graph: { nodes: [{ width: 1, height: 1 }], edges: [] }, root, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				MissingLayerTarget(0, 0, Group(9)) => True
				_ => False
			},
		) and List.any(
			problems,
			|problem| match problem {
				MissingNonRankingEdge(0, 0, 4) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Straight routing honors each label's semantic position along its edge.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0), Node(1)], algorithm: Rows({ gap: 80 }) })
	input = { ..Compound.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }, root, routing: Straight, edge_labels: [{ edge: 0, width: 0, height: 0, placement: Near(From) }, { edge: 0, width: 0, height: 0, placement: Near(To) }] }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match (result.label_anchors.get(0), result.label_anchors.get(1)) {
			(Ok(a), Ok(b)) => a.x < b.x
			_ => False
		}
		Err(_) => False
	}
}

## Route growth rebuilds the root's content and header from the final bounds.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0)], insets: { top: 3, right: 5, bottom: 7, left: 11 }, header: Reserve({ height: 13 }) })
	input = { ..Compound.default_input, graph: { nodes: [{ width: 10, height: 10 }], edges: [{ from: 0, to: 0 }] }, root }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match result.groups.first() {
			Ok(geometry) => geometry.rect == result.layout.bounds and geometry.content == { x: 11, y: 16, width: geometry.rect.width - 16, height: geometry.rect.height - 23 } and geometry.header == Some({ x: 0, y: 0, width: geometry.rect.width, height: 13 })
			Err(_) => False
		}
		Err(_) => False
	}
}

## A fixed top departure cannot silently cross a reserved header when the
## configured top inset is smaller than the router's clearance.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0), Node(1)], header: Reserve({ height: 12 }), insets: { ..Compound.default_insets, top: 0 } })
	input = { ..Compound.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }, root, attachments: [{ edge: 0, endpoint: From, attachment: On(Top) }] }
	match Compound.layout(input, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				HeaderAttachmentConflict(0, 0) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Asymmetric insets, a reserved header, and minimum dimensions all remain
## visible in the returned group geometry, including for an empty group.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, insets: { top: 2, right: 7, bottom: 11, left: 5 }, header: Reserve({ height: 13 }), min_width: 40, min_height: 50 })
	match Compound.layout({ ..Compound.default_input, root }, Compound.default_run) {
		Ok(result) => match result.groups.first() {
			Ok(geometry) => geometry.rect == { x: 0, y: 0, width: 40, height: 50 } and geometry.content == { x: 5, y: 15, width: 28, height: 24 } and geometry.header == Some({ x: 0, y: 0, width: 40, height: 13 })
			Err(_) => False
		}
		Err(_) => False
	}
}

## Routing settings are validated through the shared Route vocabulary instead
## of being collapsed into one opaque metadata problem.
expect {
	input = { ..Compound.default_input, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: 0 - 1.0 }) }
	match Compound.layout(input, Compound.default_run) {
		Err([RouteProblem(InvalidObstacleGap)]) => True
		_ => False
	}
}

## Row and column spacing belongs to the algorithms that consume it.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, algorithm: Rows({ gap: 0 - 1.0 }) })
	match Compound.layout({ ..Compound.default_input, root }, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				InvalidGap(0) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Report invalid references in preorder, then membership errors in source
## order. Multiple extra occurrences produce a single duplicate problem.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	child = Group({ ..base, children: [Node(2), Node(99), Node(2)] })
	root = Group({ ..base, children: [Node(2), Nested(child), Node(0), Node(0)] })
	input = { ..Compound.default_input, graph: { nodes: List.repeat({ width: 2, height: 2 }, 3), edges: [] }, root, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: 0 - 1.0 }) }
	match Compound.layout(input, Compound.default_run) {
		Err([MissingGroupNode(1, 99), DuplicateMember(0), MissingMember(1), DuplicateMember(2), RouteProblem(InvalidObstacleGap)]) => True
		_ => False
	}
}

## Reordering siblings changes their placement while preserving source indices.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	nodes = [{ width: 10, height: 8 }, { width: 4, height: 6 }, { width: 2, height: 12 }]
	root = Group({ ..base, children: [Node(2), Node(0), Node(1)], insets: Compound.uniform_insets(0), algorithm: Columns({ gap: 1 }) })
	input = { ..Compound.default_input, graph: { nodes, edges: [] }, root }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => result.layout.positions == [{ x: 5, y: 17 }, { x: 2, y: 25 }, { x: 1, y: 6 }] and result.layout.bounds == { x: 0, y: 0, width: 10, height: 28 }
		Err(_) => False
	}
}

## Constraint references use global node identities and report the exact
## group, constraint, and missing node.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0)], algorithm: ConstrainedStress({ settings: { node_gap: 1, max_iterations: 10, tolerance: 0.001 }, constraints: [Align({ axis: X, nodes: [0, 1] })], pins: [] }) })
	input = { ..Compound.default_input, graph: { nodes: [{ width: 1, height: 1 }], edges: [] }, root, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				MissingConstraintNode(0, 0, 1) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## A sibling group that is not part of an edge's containment path is an
## obstacle. The final route may touch its boundary but does not enter it.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	left = Group({ ..base, insets: Compound.uniform_insets(4), children: [Node(0)] })
	middle = Group({ ..base, insets: Compound.uniform_insets(20), children: [Node(1)] })
	right = Group({ ..base, insets: Compound.uniform_insets(4), children: [Node(2)] })
	root = Group({ ..base, insets: Compound.uniform_insets(4), children: [Nested(left), Nested(middle), Nested(right)], algorithm: Rows({ gap: 8 }) })
	input = { graph: { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 2 }] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root, routing: Orthogonal(Route.default_settings) }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match (result.groups.get(2), result.layout.routes.get(0)) {
			(Ok(geometry), Ok(route)) => {
				rect = geometry.rect
				box = { min_x: rect.x, min_y: rect.y, max_x: rect.x + rect.width, max_y: rect.y + rect.height }
				points = CompoundRouting.route_points(route)
				points.fold_with_index(
					True,
					|clear, point, i| match points.get(i + 1) {
						Ok(next) => clear and !CompoundRouting.segment_hits_box(point, next, box)
						Err(_) => clear
					},
				)
			}
			_ => False
		}
		Err(_) => False
	}
}

## Route growth expands the root without moving a child outside it, and every
## output uses the same normalized coordinate system.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	left = Group({ ..base, insets: Compound.uniform_insets(4), children: [Node(0)] })
	middle = Group({ ..base, insets: Compound.uniform_insets(20), children: [Node(1)] })
	right = Group({ ..base, insets: Compound.uniform_insets(4), children: [Node(2)] })
	root = Group({ ..base, insets: Compound.uniform_insets(4), children: [Nested(left), Nested(middle), Nested(right)], algorithm: Rows({ gap: 8 }) })
	input = { graph: { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 2 }] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root, routing: Orthogonal(Route.default_settings) }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match result.groups.first() {
			Ok(outer) => result.groups.drop_first(1).all(|child| child.rect.x >= outer.rect.x and child.rect.y >= outer.rect.y and child.rect.x + child.rect.width <= outer.rect.x + outer.rect.width and child.rect.y + child.rect.height <= outer.rect.y + outer.rect.height) and outer.rect == result.layout.bounds
			Err(_) => False
		}
		Err(_) => False
	}
}

## Domain constraints exist only on constrained stress. Their node references
## use global identities and are projected onto this group's direct children.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	band = Inside({ axis: X, nodes: [0], low: 0, high: 10 })
	constrained = Group({ ..base, children: [Node(0)], algorithm: ConstrainedStress({ settings: { node_gap: 1, max_iterations: 10, tolerance: 0.001 }, constraints: [band], pins: [] }) })
	input = { graph: { nodes: [{ width: 1, height: 1 }], edges: [] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root: constrained, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Ok(_) => True
		Err(_) => False
	}
}

## Cross-boundary routes report deterministic crossings on the nested box.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	child = Group({ ..base, insets: Compound.uniform_insets(2), children: [Node(0)] })
	root = Group({ ..base, children: [Nested(child), Node(1)] })
	input = { graph: { nodes: List.repeat({ width: 2, height: 2 }, 2), edges: [{ from: 0, to: 1 }] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root, routing: Orthogonal(Route.default_settings) }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match (result.groups.get(1), result.group_crossings.get(0)) {
			(Ok(geometry), Ok(crossings)) => {
				rect = geometry.rect
				crossings.any(|crossing| crossing.group == 0 and (crossing.point.x == rect.x or crossing.point.x == rect.x + rect.width or crossing.point.y == rect.y or crossing.point.y == rect.y + rect.height))
			}
			_ => False
		}
		Err(_) => False
	}
}

## Compound group attachments use root-first group indices and constrain the
## selected crossing without exposing the router's root-excluded indexing.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	child = Group({ ..base, children: [Node(0)] })
	root = Group({ ..base, children: [Nested(child), Node(1)], algorithm: Rows({ gap: 40 }) })
	input = { ..Compound.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }, root, group_attachments: [{ edge: 0, group: 1, attachment: Fixed({ side: Right, offset: 0.25 }) }] }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match (result.groups.get(1), result.group_crossings.first()) {
			(Ok(geometry), Ok(crossings)) => crossings.any(|crossing| crossing.group == 0 and crossing.side == Right and crossing.point.y == geometry.rect.y + geometry.rect.height * 0.25)
			_ => False
		}
		Err(_) => False
	}
}

## Straight routes reject group attachments instead of silently ignoring them.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	child = Group({ ..base, children: [Node(0)] })
	root = Group({ ..base, children: [Nested(child), Node(1)] })
	input = { ..Compound.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }, root, routing: Straight, group_attachments: [{ edge: 0, group: 1, attachment: On(Right) }] }
	match Compound.layout(input, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				GroupAttachmentNeedsOrthogonal(0) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Sparse node boundaries are forwarded to the shared router.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0), Node(1)], algorithm: Rows({ gap: 40 }) })
	input = { ..Compound.default_input, graph: { nodes: [{ width: 20, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, root, boundaries: [{ node: 0, outline: Ellipse }] }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match result.attachments.first() {
			Ok(ends) => {
				center = result.layout.positions.first() ?? { x: 0, y: 0 }
				dx = ends.from.point.x - center.x
				dy = ends.from.point.y - center.y
				((dx * dx) / 100 + (dy * dy) / 25 - 1).abs() < 0.000001
			}
			Err(_) => False
		}
		Err(_) => False
	}
}

## Port-order violations retain global node and edge identities.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0), Node(1), Node(2)] })
	input = {
		graph: { nodes: List.repeat({ width: 2, height: 2 }, 3), edges: [{ from: 0, to: 2 }, { from: 0, to: 1 }] },
		attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Top, offset: 0 }) }, { edge: 1, endpoint: From, attachment: Fixed({ side: Top, offset: 1 }) }],
		group_attachments: [],
		boundaries: [],
		edge_labels: [],
		root,
		routing: Straight,
	}
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => {
			from = result.layout.positions.get(0) ?? { x: 0, y: 0 }
			first_uses_port = match result.layout.routes.get(0) {
				Ok(Line(start, _)) => start == { x: from.x - 1, y: from.y - 1 }
				_ => False
			}
			first_uses_port
		}
		Err(_) => False
	}
}

## A selected family is part of the contract: invalid family settings are
## rejected rather than quietly replaced by row packing.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0)], algorithm: GraphCircular({ ..Graph.default_circular_settings, node_gap: -1 }) })
	input = { graph: { nodes: [{ width: 1, height: 1 }], edges: [] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				InvalidGroupAlgorithm(0) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Tree families require the projected direct-child graph to be exactly one
## rooted tree; arbitrary graphs are not reinterpreted as fabricated trees.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0), Node(1)], algorithm: TreeTidy(Tree.default_settings) })
	input = { graph: { nodes: List.repeat({ width: 1, height: 1 }, 2), edges: [] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Err(problems) => List.any(
			problems,
			|problem| match problem {
				InvalidTreeTopology(0) => True
				_ => False
			},
		)
		Ok(_) => False
	}
}

## Stop at the shared ancestor. The loop stays inside its owner and the
## two edges between the same groups each need their own crossing.
expect {
	Group(base) = Compound.default_group
	inner = Group({ ..base, children: [Node(2)] })
	left = Group({ ..base, children: [Node(0), Nested(inner)] })
	right = Group({ ..base, children: [Node(1)] })
	root = Group({ ..base, children: [Nested(left), Nested(right)] })
	edges = [{ from: 2, to: 0 }, { from: 1, to: 2 }, { from: 2, to: 1 }, { from: 2, to: 2 }]
	graph = { nodes: List.repeat({ width: 4, height: 4 }, 3), edges }
	input = { ..Compound.default_input, root, graph }
	CompoundInternals.routing_loads(input, CompoundInternals.walk(input).groups) == [0, 2, 3, 2]
}

## Report only subsequent uses of a boundary, in source order.
expect {
	Group(base) = Compound.default_group
	root = Group({ ..base, children: [Nested(Group({ ..base, children: [Node(0)] })), Node(1)] })
	graph = { nodes: List.repeat({ width: 4, height: 4 }, 2), edges: [{ from: 0, to: 1 }, { from: 1, to: 0 }] }
	a = { edge: 1, group: 1, attachment: On(Right) }
	b = { ..a, edge: 0 }
	match Compound.layout({ ..Compound.default_input, graph, root, group_attachments: [a, b, a, b] }, Compound.default_run) {
		Err(problems) => problems == [DuplicateGroupAttachment(2), DuplicateGroupAttachment(3)]
		Ok(_) => False
	}
}

## Tree siblings follow edge order even when their indices run backwards.
expect {
	edges = [{ from: 2, to: 3 }, { from: 2, to: 0 }, { from: 3, to: 1 }]
	CompoundInternals.tree_order(4, edges) == Some({ order: [2, 3, 1, 0], counts: [0, 0, 2, 1] })
}

## One root and one parent per other child still allow a disconnected cycle.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	graph = { nodes: List.repeat({ width: 1, height: 1 }, 4), edges: [{ from: 2, to: 3 }, { from: 1, to: 0 }, { from: 3, to: 2 }] }
	[TreeTidy(Tree.default_settings), TreeRadial(Tree.default_radial_settings)].all(
		|algorithm| {
			root = Group({ ..base, children: [Node(0), Node(1), Node(2), Node(3)], algorithm })
			match Compound.layout({ ..Compound.default_input, graph, root }, Compound.default_run) {
				Err(problems) => problems == [InvalidTreeTopology(0), InvalidGroupAlgorithm(0)]
				Ok(_) => False
			}
		},
	)
}

## Nested groups are returned root-first and all global result lists align.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	child = Group({ ..base, insets: Compound.uniform_insets(2), children: [Node(1)] })
	root = Group({ ..base, insets: Compound.uniform_insets(3), children: [Node(0), Nested(child)] })
	input = { graph: { nodes: [{ width: 4, height: 4 }, { width: 6, height: 2 }], edges: [{ from: 0, to: 1 }] }, attachments: [], group_attachments: [], boundaries: [], edge_labels: [], root, routing: Orthogonal(Route.default_settings) }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => result.layout.positions.len() == 2 and result.layout.routes.len() == 1 and result.groups.len() == 2 and match result.groups.get(0) {
			Ok(geometry) => geometry.rect == result.layout.bounds
			Err(_) => False
		}
		Err(_) => False
	}
}

## A centered edge label inside a layered group gets room in the group's
## layers, as it would in `Layered.layout`: its edge spans two layers.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	root = Group({ ..base, children: [Node(0), Node(1)], algorithm: LayeredSweep(Compound.default_layered) })
	graph = { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }
	plain = { ..Compound.default_input, graph, root, routing: Straight }
	labelled = { ..plain, edge_labels: [{ edge: 0, width: 30, height: 12, placement: Center }] }
	gap = |input| match Compound.layout(input, Compound.default_run) {
		Ok(result) => (result.layout.positions.get(1) ?? { x: 0, y: 0 }).y - (result.layout.positions.get(0) ?? { x: 0, y: 0 }).y
		Err(_) => 0
	}
	gap(labelled) > gap(plain) and gap(plain) > 0
}

## Group edge weights and minimum spans use global edge indices: a span on
## global edge 1, which joins this group's children, separates them by three
## layers, while one on a missing edge is reported.
expect {
	base = match Compound.default_group {
		Group(spec) => spec
	}
	inner = Group({ ..base, children: [Node(1), Node(2)], algorithm: LayeredSweep({ ..Compound.default_layered, min_spans: [{ edge: 1, span: 3 }] }) })
	root = Group({ ..base, children: [Node(0), Nested(inner)] })
	graph = { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }] }
	input = { ..Compound.default_input, graph, root, routing: Straight }
	spaced = match Compound.layout(input, Compound.default_run) {
		Ok(result) => (result.layout.positions.get(2) ?? { x: 0, y: 0 }).y - (result.layout.positions.get(1) ?? { x: 0, y: 0 }).y > 3 * 10 + 2 * Layered.default_settings.layer_gap
		Err(_) => False
	}
	broken = Group({ ..base, children: [Node(0), Nested(Group({ ..base, children: [Node(1), Node(2)], algorithm: LayeredSweep({ ..Compound.default_layered, min_spans: [{ edge: 7, span: 2 }] }) }))] })
	reported = match Compound.layout({ ..input, root: broken }, Compound.default_run) {
		Err(problems) => problems.contains(InvalidGroupAlgorithm(1))
		Ok(_) => False
	}
	spaced and reported
}

## A row inside each column retains every rounded shift, including when
## the common decimal inset cannot be represented exactly.
expect {
	Group(spec) = Compound.default_group
	group = |child, i| Group({
		..spec,
		children: [child],
		insets: Compound.uniform_insets(0.1),
		algorithm: if (i % 2 == 0) Rows({ gap: 0 }) else Columns({ gap: 0 }),
	})
	levels = List.repeat({}, 256)
	root = levels.fold_with_index(group(Node(0), 0.U64), |child, _, i| group(Nested(child), i))
	input = { ..Compound.default_input, root, graph: { nodes: [{ width: 16, height: 8 }], edges: [] }, routing: Straight }
	shifted = |initial| levels.fold(initial, |p, _| p + 0.1.F64).to_bits()
	match Compound.layout(input, Compound.default_run) {
		Err(_) => False
		Ok(result) => match (result.groups.last(), result.layout.positions.first()) {
			(Ok(leaf), Ok(node)) =>
				result.groups.len() == 257 and leaf.rect.x.to_bits() == shifted(0) and leaf.content.y.to_bits() == shifted(0.1) and node.x.to_bits() == shifted(8.1) and node.y.to_bits() == shifted(4.1)
			_ => False
		}
	}
}

## Skipping equal shifts gives the same bits at ties, exponent changes,
## the normal boundary and saturation.
expect {
	tiny = F64.from_bits(1)
	half = F64.from_bits((970.U64).shl_wrap(52))
	[
		(0.F64, 0.1),
		(1, half),
		(F64.from_bits((1.F64).to_bits() + 1), half * 3),
		(F64.from_bits((2.F64).to_bits() - 7), half * 5),
		(F64.from_bits(4503599627370488), tiny),
		(F64.highest / 8, F64.highest / 16),
	].all(
		|(initial, amount)| {
			expected = List.repeat({}, 129).fold(initial, |x, _| Geom.saturate(x + amount))
			CompoundInternals.repeat_shift(initial, amount, 129).to_bits() == expected.to_bits()
		},
	)
}

## Visit settings, child problems and algorithm diagnostics in traversal
## order even when multiple levels are invalid.
expect {
	Group(spec) = Compound.default_group
	bad = Group({ ..spec, min_height: -1, children: [Node(4), Node(5)], algorithm: TreeTidy(Tree.default_settings) })
	root = Group({ ..spec, min_width: -1, children: [Node(2), Nested(bad), Node(3)] })
	input = { ..Compound.default_input, root, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Ok(_) => False
		Err(issues) => issues == [InvalidMinimumWidth(0), MissingGroupNode(0, 2), InvalidMinimumHeight(1), MissingGroupNode(1, 4), MissingGroupNode(1, 5), InvalidTreeTopology(1), InvalidGroupAlgorithm(1), MissingGroupNode(0, 3)]
	}
}

## An edge can leave a small tree, and siblings follow edge input order
## even when the node list has the opposite order.
expect {
	Group(spec) = Compound.default_group
	branch = Group({ ..spec, children: [Node(2), Node(1), Node(0)], algorithm: TreeTidy(Tree.default_settings) })
	root = Group({ ..spec, children: [Nested(branch), Node(3), Node(4), Node(5), Node(6), Node(7)] })
	edges = [{ from: 2, to: 0 }, { from: 2, to: 3 }, { from: 2, to: 1 }, { from: 4, to: 1 }]
	input = { ..Compound.default_input, root, graph: { nodes: List.repeat({ width: 10, height: 10 }, 8), edges }, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Ok(result) => match (result.layout.positions.get(0), result.layout.positions.get(1)) {
			(Ok(a), Ok(b)) => a.x < b.x and a.y == b.y
			_ => False
		}
		Err(_) => False
	}
}

## Multiple edges can leave the same subtree after its parent closes.
## The direct branch changes each time, even when the node is cached.
expect {
	Group(base) = Compound.default_group
	g = |children| Group({ ..base, children })
	root = g([Nested(g([Nested(g([Node(2), Node(3)])), Node(1)])), Nested(g([])), Node(0), Nested(g([Node(4)]))])
	edges = [{ from: 2, to: 4 }, { from: 1, to: 2 }, { from: 2, to: 0 }, { from: 3, to: 2 }, { from: 0, to: 2 }, { from: 0, to: 0 }, { from: 4, to: 3 }, { from: 2, to: 0 }]
	input = { ..Compound.default_input, root, graph: { nodes: List.repeat({ width: 1, height: 1 }, 5), edges } }
	match CompoundInternals.split_index(input) {
		Indexed(table) => {
			link = |i| table.links.get(i)
			EdgeIndex.items(table.rows, 0) == [0, 2, 4, 6, 7] and EdgeIndex.items(table.rows, 1) == [1] and EdgeIndex.items(table.rows, 2) == [3] and
				link(0) == Ok({ group: 0, from: 0, to: 3 }) and link(1) == Ok({ group: 1, from: 1, to: 0 }) and link(2) == Ok({ group: 0, from: 0, to: 2 }) and link(3) == Ok({ group: 2, from: 1, to: 0 }) and link(4) == Ok({ group: 0, from: 2, to: 0 }) and link(6) == Ok({ group: 0, from: 3, to: 0 })
		}
		_ => False
	}
}

## Empty child intervals contain groups but no members. Group and
## node references still select the same immediate child after them.
expect {
	Group(base) = Compound.default_group
	layer = LayeredSweep({ ..Compound.default_layered, sibling_order: [{ before: Group(1), after: Node(1) }] })
	root = Group({ ..base, algorithm: layer, children: [Nested(Group(base)), Nested(Group({ ..base, algorithm: layer, children: [Node(0), Nested(Group(base))] })), Node(1)] })
	input = { ..Compound.default_input, root, graph: { nodes: List.repeat({ width: 1, height: 1 }, 2), edges: [] } }
	walked = CompoundInternals.walk(input)
	owners = CompoundInternals.project_children(0, walked.groups, walked.members, input.graph, walked.splits, [], False).owners
	[Group(0), Group(1), Group(2), Group(3), Group(4), Node(0), Node(1), Node(2)].map(|target| CompoundInternals.target_owner(owners, 0, target)) == [None, Some(0), Some(1), Some(1), None, Some(1), Some(2), None]
}

## Each inner group moves by the enclosing group's inset and header.
## Preserve every rounding even when successive insets differ.
expect {
	Group(base) = Compound.default_group
	insets = List.repeat({}, 73).map_with_index(|_, i| (i + 1).to_f64() / 10)
	root = insets.fold(Group({ ..base, children: [Node(0)] }), |child, gap| Group({ ..base, children: [Nested(child)], insets: Compound.uniform_insets(gap), header: Reserve({ height: 2 }) }))
	input = { ..Compound.default_input, root, graph: { nodes: [{ width: 16, height: 8 }], edges: [] }, routing: Straight }
	match Compound.layout(input, Compound.default_run) {
		Err(_) => False
		Ok(o) => {
			move = |x, y| insets.fold({ x, y }, |p, g| { x: p.x + g, y: p.y + (g + 2) })
			origin = move(0.F64, 0.F64)
			match (o.groups.last(), o.layout.positions.first()) {
				(Ok(leaf), Ok(node)) => leaf.rect.x == origin.x and leaf.rect.y == origin.y and node == move(24, 20)
				_ => False
			}
		}
	}
}

## Nodes can appear in the opposite order to their containing groups.
expect {
	Group(base) = Compound.default_group
	ids = List.repeat({}, 64).map_with_index(|_, i| i)
	pairs = ids.drop_first(1).map(|i| { from: i, to: i - 1 })
	run = |flip| {
		id = |i| if (flip) 63 - i else i
		root = ids.drop_first(1).fold(Group({ ..base, children: [Node(id(0))] }), |child, i| Group({ ..base, children: [Node(id(i)), Nested(child)], algorithm: GraphCircular(Graph.default_circular_settings) }))
		input = { ..Compound.default_input, root, graph: { nodes: List.repeat({ width: 24, height: 16 }, 64), edges: pairs.map(|pair| { from: id(pair.from), to: id(pair.to) }) }, routing: Straight }
		Compound.layout(input, Compound.default_run)
	}
	match (run(False), run(True)) {
		(Ok(a), Ok(b)) => a.groups.len() == 64 and a.groups == b.groups and a.layout.positions == b.layout.positions.rev() and a.layout.routes == b.layout.routes
		_ => False
	}
}
