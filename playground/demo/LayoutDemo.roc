import StageGroups
import BranchGroups
import layout.Constrained
import layout.Compound
import layout.Graph
import layout.Layered
import layout.Metrics
import layout.Route
import layout.Tree

## Pure playground inputs and layout calls, independent of the browser UI.
LayoutDemo := [].{
	Point : { x : F64, y : F64 }

	Rect : { x : F64, y : F64, width : F64, height : F64 }

	Node : { width : F64, height : F64 }

	Edge : { from : U64, to : U64 }

	DrawRoute : [Line(Point, Point), Polyline(List(Point)), Curves(List({ from : Point, ctl_a : Point, ctl_b : Point, to : Point }))]

	Doc : { labels : List(Str), graph : { nodes : List(Node), edges : List(Edge) } }

	Mode : [LayeredMode, TreeMode, TreeRadialMode, CircularMode, ForceMode, StressMode, RadialMode, ConstrainedMode, CompoundMode]

	Config : { root : U64, node_gap : F64, layer_gap : F64, ring_gap : F64, start_angle : F64, iterations : U64, tolerance : F64, repulsion : F64, gravity : F64, sweeps : U64, search : Bool, seed : U32, direction : [Down, Up, Left, Right], clockwise : Bool, exact : Bool, orth : Bool, flow : Bool, middle : Bool }

	Drawing : { ordering : Str, rings : List(U64), components : List(U64), labels : List(Str), nodes : List(Node), routes : List(DrawRoute), positions : List(Point), bounds : Rect, groups : List(Rect), result : Str }

	Geometry : { positions : List(Point), routes : List(DrawRoute), bounds : Rect }

	validate : Doc -> List(Str)
	validate = |doc| {
		problems = if (doc.graph.nodes.len() > 1000) ["The playground supports at most 1,000 nodes."] else []
		with_edges = if (doc.graph.edges.len() > 5000) problems.append("The playground supports at most 5,000 edges.") else problems
		if (doc.labels.len() != doc.graph.nodes.len()) with_edges.append("Labels must contain exactly one item per node.") else with_edges
	}

	run_layout : Mode, Doc, Config -> Try(Drawing, List(Str))
	run_layout = |mode, doc, config| {
		problems = validate(doc)
		if (!problems.is_empty()) return Err(problems)
		if (config.iterations > 2000 or config.sweeps > 2000) return Err(["The playground limits layouts to 2,000 iterative steps."])
		match mode {
			LayeredMode => run_layered(doc, config)
			TreeMode => run_tree(doc, config, Bool.False)
			TreeRadialMode => run_tree(doc, config, Bool.True)
			CircularMode | ForceMode | StressMode | RadialMode => run_graph(doc, config, mode)
			ConstrainedMode => run_constrained(doc, config)
			CompoundMode => run_compound(doc, config)
		}
	}

	route_settings = { ..Route.default_settings, obstacle_gap: 8, bend_penalty: 16, shared_path_penalty: 4, edge_gap: 6 }

	make_drawing : Doc, Geometry, List(Rect) -> Drawing
	make_drawing = |doc, layout_, groups| { ordering: "", rings: [], components: [], labels: doc.labels, nodes: doc.graph.nodes, routes: layout_.routes, positions: layout_.positions, bounds: layout_.bounds, groups, result: geometry_str(layout_) }

	layout_error : List(a) -> Try(Drawing, List(Str))
	layout_error = |errors| Err(["Layout rejected the input or settings (${errors.len().to_str()} problem(s))."])

	# Four or more routes on one side often need two turns in the same
	# half of the channel. Leave space for separate lanes in that case.
	wide_fan : Doc -> Bool
	wide_fan = |doc| {
		n = doc.graph.nodes.len()
		var $counts = List.repeat(0.U64, n * 2)
		for edge in doc.graph.edges {
			if edge.from >= n or edge.to >= n {
				return False
			}
			for slot in [edge.from, n + edge.to] {
				count = ($counts.get(slot) ?? 0) + 1
				if count >= 4 {
					return True
				}
				$counts = $counts.set(slot, count) ?? []
			}
		}
		False
	}

	run_layered : Doc, Config -> Try(Drawing, List(Str))
	run_layered = |doc, config| {
		from_side = match config.direction {
			Right => Right
			Left => Left
			Up => Top
			Down => Bottom
		}
		to_side = match config.direction {
			Right => Left
			Left => Right
			Up => Bottom
			Down => Top
		}
		sides = if config.flow and config.orth {
			doc.graph.edges.map_with_index(|_, i| [{ edge: i, endpoint: From, attachment: On(from_side) }, { edge: i, endpoint: To, attachment: On(to_side) }]).join()
		} else []
		input_ = { ..Layered.default_input, graph: doc.graph }
		settings = {
			..Layered.default_settings,
			node_gap: config.node_gap,
			layer_gap: config.layer_gap,
			routing: if config.orth {
				Orthogonal(
					if config.middle and wide_fan(doc) {
						{ ..Route.default_settings, obstacle_gap: (config.layer_gap / 2 - 6).max(8), edge_gap: 12 }
					} else if config.middle {
						{ ..Route.default_settings, obstacle_gap: config.layer_gap / 2 }
					} else Route.default_settings,
				)
			} else {
				Straight
			},
			direction: config.direction,
			max_sweeps: config.sweeps,
		}
		# Centered elbows choose the side of each node without imposing
		# the order of the input edges on the next layer. Place the
		# nodes first so the crossing sweep can reorder siblings.
		placement = if (sides.is_empty()) settings else { ..settings, routing: Straight }
		result = if config.search {
			options = {
				..Layered.default_exact_settings,
				node_gap: placement.node_gap,
				layer_gap: placement.layer_gap,
				routing: placement.routing,
				direction: placement.direction,
			}
			match Layered.layout_exact(input_, options) {
				Ok(value) => { layout: value.layout, layer_points: value.layer_points, ordering: if (value.proven_optimal) "proved" else "limited" }
				Err(errors) => return Err(errors.map(Layered.problem_to_str))
			}
		} else {
			match Layered.layout(input_, placement, Layered.default_run) {
				Ok(value) => { layout: value.layout, layer_points: value.layer_points, ordering: "" }
				Err(errors) => return Err(errors.map(Layered.problem_to_str))
			}
		}
		draw = |geometry| Ok({ ..make_drawing(doc, geometry, []), ordering: result.ordering })
		match settings.routing {
			Orthogonal(options) if !sides.is_empty() => {
				guides = result.layer_points.map_with_index(|points, edge| { edge, points })
				base = { ..Route.default_input, graph: doc.graph, positions: result.layout.positions, attachments: sides }
				routed = match Route.layout({ ..base, guides }, options) {
					Ok(value) => Ok(value)
					Err(_) => Route.layout(base, options)
				}
				match routed {
					Err(errors) => layout_error(errors)
					Ok(value) => draw(value.layout)
				}
			}
			Orthogonal(options) if !config.middle and config.node_gap.min(config.layer_gap) >= 2 * (options.obstacle_gap + 2 * options.edge_gap) => {
				# Leave another lane of space beside boxes when crossing
				# routes have room for a longer approach.
				current = result.layout
				crossings = Metrics.crossings(current.routes)
				if crossings == 0 {
					return draw(current)
				}
				guides = result.layer_points.map_with_index(|points, edge| { edge, points })
				base = { ..Route.default_input, graph: doc.graph, positions: current.positions, guides }
				wider = { ..options, obstacle_gap: options.obstacle_gap + options.edge_gap }
				match Route.layout(base, wider) {
					Ok(value) if Metrics.bends(value.layout.routes) <= Metrics.bends(current.routes) and Metrics.crossings(value.layout.routes) <= crossings => draw(value.layout)
					_ => draw(current)
				}
			}
			_ => draw(result.layout)
		}
	}

	tree_problems : Doc -> List(Str)
	tree_problems = |doc| {
		doc.graph.edges.map_with_index(
			|edge, index| {
				if edge.from >= doc.graph.nodes.len() or edge.to >= doc.graph.nodes.len() {
					["Tree edge ${index.to_str()} refers to a missing node."]
				} else []
			},
		).join()
	}

	## Choose one earlier incoming edge per node. Nodes without one become root
	## children, so any valid playground graph has a deterministic tree reading.
	Hierarchy : { parent : List(U64), last : List(U64), previous : List(U64) }

	tree_edges : Doc -> Hierarchy
	tree_edges = |doc| {
		count = doc.graph.nodes.len()
		var $parent = List.repeat(0.U64, count)
		for edge in doc.graph.edges.rev() {
			if edge.from < edge.to {
				$parent = $parent.set(edge.to, edge.from) ?? crash "Validated tree child disappeared"
			}
		}
		# Zero never appears as a child. Link siblings backwards so that
		# popping a stack visits them in the original node order.
		var $last = List.repeat(0.U64, count)
		var $previous = [0.U64]
		for child in 1..<count {
			p = $parent.get(child) ?? crash "Tree parent disappeared"
			$previous = $previous.append($last.get(p) ?? crash "Validated tree parent disappeared")
			$last = $last.set(p, child) ?? crash "Validated tree parent disappeared"
		}
		{ parent: $parent, last: $last, previous: $previous }
	}

	## Tree numbers output in depth-first order. Restore the playground's node
	## and edge input order before joining positions to labels and sizes.
	tree_geometry : Doc, Hierarchy, Geometry -> Geometry
	tree_geometry = |doc, hierarchy, geometry| {
		var $pending = [0.U64]
		var $inverse = List.repeat(0.U64, doc.graph.nodes.len())
		for index in 0..<doc.graph.nodes.len() {
			node = $pending.get($pending.len() - 1) ?? crash "Validated tree traversal ended early"
			$pending = $pending.drop_last(1)
			$inverse = $inverse.set(node, index) ?? crash "Validated tree node disappeared"
			var $child = hierarchy.last.get(node) ?? crash "Tree child index disappeared"
			while $child != 0 {
				$pending = $pending.append($child)
				$child = hierarchy.previous.get($child) ?? crash "Tree sibling disappeared"
			}
		}
		inverse = $inverse
		positions = inverse.map(|index| geometry.positions.get(index) ?? crash "Tree omitted a node position")
		routes = doc.graph.edges.map(
			|edge| {
				if edge.to != 0 and hierarchy.parent.get(edge.to) == Ok(edge.from) {
					child_index = inverse.get(edge.to) ?? crash "Validated tree endpoint disappeared"
					geometry.routes.get(child_index - 1) ?? crash "Tree omitted a parent route"
				} else {
					from = positions.get(edge.from) ?? crash "Validated tree start disappeared"
					to = positions.get(edge.to) ?? crash "Validated tree end disappeared"
					Line(from, to)
				}
			},
		)
		{ ..geometry, positions, routes }
	}

	tree_spec : Doc, Hierarchy -> Tree.Spec
	tree_spec = |doc, hierarchy| {
		count = doc.graph.nodes.len()
		var $specs = doc.graph.nodes.map(|size| { width: size.width, height: size.height, children: [] })
		for offset in 0..<count {
			index = count - offset - 1
			size = doc.graph.nodes.get(index) ?? crash "Tree node disappeared"
			var $children = []
			var $child = hierarchy.last.get(index) ?? crash "Tree child index disappeared"
			while $child != 0 {
				$children = $children.append($specs.get($child) ?? crash "Tree child disappeared")
				$child = hierarchy.previous.get($child) ?? crash "Tree sibling disappeared"
			}
			$specs = $specs.set(index, { width: size.width, height: size.height, children: $children.rev() }) ?? crash "Tree node disappeared"
		}
		$specs.get(0) ?? crash "Nonempty tree has no root"
	}

	run_tree : Doc, Config, Bool -> Try(Drawing, List(Str))
	run_tree = |doc, config, radial| {
		problems = tree_problems(doc)
		if (!problems.is_empty()) return Err(problems)
		if (doc.graph.nodes.is_empty()) return Ok(make_drawing(doc, { positions: [], routes: [], bounds: { x: 0, y: 0, width: 0, height: 0 } }, []))
		hierarchy = tree_edges(doc)
		spec = tree_spec(doc, hierarchy)
		if radial {
			settings = { sibling_gap: 12, subtree_gap: 24, ring_gap: config.ring_gap, start_angle: config.start_angle, winding: if (config.clockwise) Clockwise else CounterClockwise }
			match Tree.layout_radial(spec, settings) {
				Err(errors) => layout_error(errors)
				Ok(result) => Ok(make_drawing(doc, tree_geometry(doc, hierarchy, result.layout), []))
			}
		} else {
			settings = { sibling_gap: 12, subtree_gap: 24, level_gap: config.layer_gap, direction: config.direction }
			match Tree.layout(spec, settings) {
				Err(errors) => layout_error(errors)
				Ok(result) => Ok(make_drawing(doc, tree_geometry(doc, hierarchy, result.layout), []))
			}
		}
	}

	run_graph : Doc, Config, Mode -> Try(Drawing, List(Str))
	run_graph = |doc, config, mode| match mode {
		CircularMode => {
			settings = { node_gap: config.node_gap, start_angle: config.start_angle, winding: if (config.clockwise) Clockwise else CounterClockwise }
			match Graph.layout_circular(doc.graph, settings) {
				Err(errors) => layout_error(errors)
				Ok(result) => Ok(make_drawing(doc, result.layout, []))
			}
		}
		ForceMode => {
			settings = { node_gap: config.node_gap, repulsion: config.repulsion, gravity: config.gravity, opening_angle: 0.9, max_iterations: config.iterations, tolerance: config.tolerance, pins: [] }
			match Graph.layout_force(doc.graph, settings, { seed: config.seed, hints: [] }) {
				Err(errors) => layout_error(errors)
				Ok(result) => Ok(make_drawing(doc, result.layout, []))
			}
		}
		StressMode => {
			settings = { node_gap: config.node_gap, mode: if (config.exact) Exact else Pivots(8), max_iterations: config.iterations, tolerance: config.tolerance, pins: [] }
			match Graph.layout_stress(doc.graph, settings, { seed: config.seed, hints: [] }) {
				Err(errors) => layout_error(errors)
				Ok(result) => Ok(make_drawing(doc, result.layout, []))
			}
		}
		RadialMode => {
			settings = { root: if (config.root == 0) Auto else Node(config.root - 1), ring_gap: config.ring_gap, node_gap: config.node_gap, start_angle: config.start_angle, winding: if (config.clockwise) Clockwise else CounterClockwise }
			match Graph.layout_radial(doc.graph, settings) {
				Err(errors) => layout_error(errors)
				Ok(result) => {
					drawing = make_drawing(doc, result.layout, [])
					Ok({ ..drawing, rings: result.rings, components: result.components })
				}
			}
		}
		_ => Err(["Unsupported general graph layout."])
	}

	run_constrained : Doc, Config -> Try(Drawing, List(Str))
	run_constrained = |doc, config| {
		constraints = [Align({ axis: Y, nodes: [0, 1] }), Separate({ axis: X, first: 0, second: 1, gap: 140 }), Align({ axis: Y, nodes: [2, 3] }), Separate({ axis: X, first: 2, second: 3, gap: 140 })]
		settings = { mode: Exact, node_gap: config.node_gap, max_iterations: config.iterations, tolerance: config.tolerance, pins: [] }
		match Constrained.layout({ graph: doc.graph, constraints }, settings, { seed: config.seed, hints: [] }) {
			Err(errors) => layout_error(errors)
			Ok(result) => Ok(make_drawing(doc, result.layout, []))
		}
	}

	compound_group = |children, algorithm| Group({ children, algorithm, insets: Compound.uniform_insets(24), header: None, min_width: 0, min_height: 0 })

	run_compound : Doc, Config -> Try(Drawing, List(Str))
	run_compound = |doc, config| {
		grouped = match BranchGroups.input(doc.graph, config.node_gap, config.layer_gap) {
			Some(tree) => Some(tree)
			None => StageGroups.input(doc.graph, config.node_gap, config.layer_gap)
		}
		match grouped {
			Some(branches) => return match Compound.layout(branches, { ..Compound.default_run, seed: config.seed }) {
				Err(errors) => layout_error(errors)
				Ok(result) => Ok(make_drawing(doc, result.layout, result.groups.drop_first(1).map(|box| box.rect)))
			}
			None => {}
		}
		# Only the unedited deployment has these groups and named connections.
		cloud = doc.labels == ["Customer", "CDN", "Gateway", "API", "Worker", "Postgres", "Redis", "Queue"]
			and doc.graph.nodes == List.repeat({ width: 104, height: 36 }, 8)
			and doc.graph.edges == [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 4 }, { from: 3, to: 5 }, { from: 3, to: 6 }, { from: 3, to: 7 }, { from: 7, to: 4 }]
		root = if cloud {
			edge = compound_group([Node(2), Node(1)], Columns({ gap: config.node_gap }))
			application = compound_group([Node(3), Node(7), Node(4)], Columns({ gap: config.node_gap }))
			data = compound_group([Node(5), Node(6)], Columns({ gap: config.node_gap }))
			compound_group([Node(0), Nested(edge), Nested(application), Nested(data)], Rows({ gap: config.layer_gap }))
		} else {
			compound_group(doc.graph.nodes.map_with_index(|_, index| Node(index)), Rows({ gap: config.node_gap }))
		}
		# Gateway, API and Postgres share the upper track. Leave room
		# below it on the API for the Worker bypass and Redis branch.
		upper = 1.F64 / 3
		lower = 2.F64 / 3
		attachments = if cloud {
			ports = |edge, a, from_offset, b, to_offset| [
				{ edge, endpoint: From, attachment: Fixed({ side: a, offset: from_offset }) },
				{ edge, endpoint: To, attachment: Fixed({ side: b, offset: to_offset }) },
			]
			[
				ports(0, Right, 0.5, Left, 0.5),
				ports(1, Top, 0.5, Bottom, 0.5),
				ports(2, Right, upper, Left, upper),
				ports(3, Left, lower, Left, 0.5),
				ports(4, Right, upper, Left, upper),
				ports(5, Right, lower, Left, 0.5),
				ports(6, Bottom, 0.5, Top, 0.5),
				ports(7, Bottom, 0.5, Top, 0.5),
			].join()
		} else {
			doc.graph.edges.map_with_index(
				|e, i| {
					# Adjacent nodes keep facing ports. Alternate longer spans
					# above and below the row, with wider arcs outside shorter ones.
					span = e.from.max(e.to) - e.from.min(e.to)
					if span < 2 {
						[]
					} else {
						side = if (span % 2 == 0) Bottom else Top
						frac = (span.to_f64() - 1) / (2 * span.to_f64())
						offset = if (e.from < e.to) frac else 1 - frac
						[{ edge: i, endpoint: From, attachment: Fixed({ side, offset: 1 - offset }) }, { edge: i, endpoint: To, attachment: Fixed({ side, offset }) }]
					}
				},
			).join()
		}
		group_attachments = if cloud {
			# Align each boundary crossing with the port inside the group.
			height = 36.F64
			inset = 24.F64
			span = |rows| 2 * inset + rows * height + (rows - 1) * config.node_gap
			portal = |edge, group, side, row, offset| {
				y = inset + row * (height + config.node_gap) + height * offset
				{ edge, group, attachment: Fixed({ side, offset: y / span(if (group == 2) 3 else 2) }) }
			}
			[
				portal(0, 1, Left, 1, 0.5),
				portal(2, 1, Right, 0, upper),
				portal(2, 2, Left, 0, upper),
				portal(4, 2, Right, 0, upper),
				portal(4, 3, Left, 0, upper),
				portal(5, 2, Right, 0, lower),
				portal(5, 3, Left, 1, 0.5),
			]
		} else []
		input_ = { ..Compound.default_input, graph: doc.graph, root, attachments, group_attachments, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: if (cloud) 18 else 12, edge_gap: if (cloud) Route.default_settings.edge_gap else 16 }) }
		match Compound.layout(input_, { ..Compound.default_run, seed: config.seed }) {
			Err(errors) => layout_error(errors)
			Ok(result) => Ok(make_drawing(doc, result.layout, result.groups.drop_first(1).map(|box| box.rect)))
		}
	}

	geometry_str : Geometry -> Str
	geometry_str = |layout_| {
		positions = Str.join_with(layout_.positions.map(|point| "{ x: ${point.x.to_str()}, y: ${point.y.to_str()} }"), ", ")
		bounds = layout_.bounds
		\\{
		\\    positions: [${positions}],
		\\    bounds: { x: ${bounds.x.to_str()}, y: ${bounds.y.to_str()}, width: ${bounds.width.to_str()}, height: ${bounds.height.to_str()} },
		\\}
	}

}
