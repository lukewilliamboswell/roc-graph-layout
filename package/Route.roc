import RouteEnds
import EdgeIndex
import RouteApproach
import RouteChannel
import OrthogonalSweep
import EdgeRoutes
import Geom
import RouteGrid
import RouteIndex
import RouteLanes
import RoutePorts
import RouteSort
import RouteStaircase
import RouteUncross

## Internal implementation for the placement-independent orthogonal router.
RouteInternals :: {}.{
	Rank : { rank : U64, count : U64 }
	Fans : { from : Rank, to : Rank }
	Terminal : { point : Geom.Point, outward : Geom.Point, side : Route.Side }
	Bounds : { min_x : F64, min_y : F64, max_x : F64, max_y : F64 }
	Portal : { group : U64, point : Geom.Point, outward : Geom.Point, side : Route.Side, offset : F64, leaving : Bool }
	View : { from : U64, to : U64, endpoints : Bool, leg : [Whole, Between(Geom.Point, Geom.Point)] }
	Prior : { segments : RouteIndex.Segments, excluded : U64 }
	Context : {
		tracks : List([Track(Geom.Route), SearchPath]),
		input : Route.Input,
		settings : Route.Settings,
		from_terminals : List(Terminal),
		to_terminals : List(Terminal),
		ancestry : GroupIndex,
		waypoints : List(List(Geom.Point)),
		guides : List(List(Geom.Point)),
		portals : List(List(Portal)),
		crosses_boundary : List(Bool),
		node_boxes : List(Bounds),
		group_boxes : List(Bounds),
		obstacles : RouteIndex.Boxes,
		visibility : RouteIndex.Boxes,
		outlines : Outlines,
		mode : RouteIndex.Strategy,
	}

	finite_point : { x : F64, y : F64 } -> Bool
	finite_point = |p| F64.is_finite(p.x) and F64.is_finite(p.y)

	problems : Route.Input, Route.Settings -> List(Route.Problem)
	problems = |input, settings| {
		# Repeated rules are found by sorting, not by comparing every pair.
		attachment_at = |i| input.attachments.get(i) ?? { edge: 0, endpoint: From, attachment: Automatic }
		repeated_attachment = RouteInternals.repeated(
			input.attachments.len(),
			|a, b| (attachment_at(a)).edge < (attachment_at(b)).edge or ((attachment_at(a)).edge == (attachment_at(b)).edge and RouteInternals.endpoint_index((attachment_at(a)).endpoint) < RouteInternals.endpoint_index((attachment_at(b)).endpoint)),
			|a, b| (attachment_at(a)).edge == (attachment_at(b)).edge and (attachment_at(a)).endpoint == (attachment_at(b)).endpoint,
		)
		membership_node = |i| (input.memberships.get(i) ?? { node: 0, group: 0 }).node
		repeated_membership = RouteInternals.repeated(input.memberships.len(), |a, b| membership_node(a) < membership_node(b), |a, b| membership_node(a) == membership_node(b))
		boundary_node = |i| (input.boundaries.get(i) ?? { node: 0, outline: Rectangle }).node
		repeated_boundary = RouteInternals.repeated(input.boundaries.len(), |a, b| boundary_node(a) < boundary_node(b), |a, b| boundary_node(a) == boundary_node(b))
		group_rule_at = |i| input.group_attachments.get(i) ?? { edge: 0, group: 0, attachment: Automatic }
		repeated_group_attachment = RouteInternals.repeated(
			input.group_attachments.len(),
			|a, b| (group_rule_at(a)).edge < (group_rule_at(b)).edge or ((group_rule_at(a)).edge == (group_rule_at(b)).edge and (group_rule_at(a)).group < (group_rule_at(b)).group),
			|a, b| (group_rule_at(a)).edge == (group_rule_at(b)).edge and (group_rule_at(a)).group == (group_rule_at(b)).group,
		)
		waypoint_edge = |i| (input.waypoints.get(i) ?? { edge: 0, points: [] }).edge
		repeated_waypoints = RouteInternals.repeated(input.waypoints.len(), |a, b| waypoint_edge(a) < waypoint_edge(b), |a, b| waypoint_edge(a) == waypoint_edge(b))
		guide_edge = |i| (input.guides.get(i) ?? { edge: 0, points: [] }).edge
		repeated_guides = RouteInternals.repeated(input.guides.len(), |a, b| guide_edge(a) < guide_edge(b), |a, b| guide_edge(a) == guide_edge(b))
		p0 = input.graph.nodes.fold_with_index(
			[],
			|acc, n, i| {
				a = if F64.is_finite(n.width) and n.width >= 0 {
					acc
				} else {
					acc.append(InvalidNodeWidth(i))
				}
				if F64.is_finite(n.height) and n.height >= 0 {
					a
				} else {
					a.append(InvalidNodeHeight(i))
				}
			},
		)
		p1 = input.positions.fold_with_index(
			p0,
			|acc, p, i| if RouteInternals.finite_point(p) {
				acc
			} else {
				acc.append(InvalidPosition(i))
			},
		)
		p2 = if input.positions.len() == input.graph.nodes.len() {
			p1
		} else {
			p1.append(PositionCountMismatch)
		}
		p3 = input.graph.edges.fold_with_index(
			p2,
			|acc, e, i| {
				a = if e.from < input.graph.nodes.len() {
					acc
				} else {
					acc.append(InvalidEdgeFrom(i))
				}
				if e.to < input.graph.nodes.len() {
					a
				} else {
					a.append(InvalidEdgeTo(i))
				}
			},
		)
		p4 = input.attachments.fold_with_index(
			p3,
			|acc, rule, i| {
				a = if rule.edge < input.graph.edges.len() {
					acc
				} else {
					acc.append(InvalidAttachmentEdge(i))
				}
				valid_fixed = match rule.attachment {
					Fixed(payload) => F64.is_finite(payload.offset) and payload.offset >= 0 and payload.offset <= 1
					_ => True
				}
				b = if valid_fixed {
					a
				} else {
					a.append(InvalidAttachmentOffset(i))
				}
				duplicate = repeated_attachment.get(i) ?? False
				if duplicate {
					b.append(DuplicateAttachment(i))
				} else {
					b
				}
			},
		)
		p5 = input.groups.fold_with_index(
			p4,
			|acc, group, i| {
				r = group.rect
				a = if F64.is_finite(r.x) and F64.is_finite(r.y) and F64.is_finite(r.width) and F64.is_finite(r.height) and r.width >= 0 and r.height >= 0 {
					acc
				} else {
					acc.append(InvalidGroupRect(i))
				}
				match group.parent {
					Root => a
					Parent(parent) if parent < i => a
					Parent(_) => a.append(InvalidGroupParent(i))
				}
			},
		)
		p5b = input.memberships.fold_with_index(
			p5,
			|acc, membership, i| {
				a = if membership.node < input.graph.nodes.len() {
					acc
				} else {
					acc.append(InvalidMembershipNode(i))
				}
				b = if membership.group < input.groups.len() {
					a
				} else {
					a.append(InvalidMembershipGroup(i))
				}
				duplicate = repeated_membership.get(i) ?? False
				if duplicate {
					b.append(DuplicateMembership(i))
				} else {
					b
				}
			},
		)
		p5c = input.boundaries.fold_with_index(
			p5b,
			|acc, rule, i| {
				a = if rule.node < input.graph.nodes.len() {
					acc
				} else {
					acc.append(InvalidBoundaryNode(i))
				}
				duplicate = repeated_boundary.get(i) ?? False
				if duplicate {
					a.append(DuplicateBoundary(i))
				} else {
					a
				}
			},
		)
		group_index = if input.group_attachments.is_empty() and input.waypoints.is_empty() {
			{ members: [], starts: [], sizes: [] }
		} else {
			RouteInternals.index_groups(input)
		}
		p5d = input.group_attachments.fold_with_index(
			p5c,
			|acc, rule, i| {
				edge_valid = rule.edge < input.graph.edges.len()
				group_valid = rule.group < input.groups.len()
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
				valid_fixed = match rule.attachment {
					Fixed(payload) => F64.is_finite(payload.offset) and payload.offset >= 0 and payload.offset <= 1
					_ => True
				}
				c = if valid_fixed {
					b
				} else {
					b.append(InvalidGroupAttachmentOffset(i))
				}
				duplicate = repeated_group_attachment.get(i) ?? False
				d = if duplicate {
					c.append(DuplicateGroupAttachment(i))
				} else {
					c
				}
				if edge_valid and group_valid {
					edge = input.graph.edges.get(rule.edge) ?? { from: 0, to: 0 }
					from_inside = RouteInternals.node_in_group(edge.from, rule.group, input, group_index)
					to_inside = RouteInternals.node_in_group(edge.to, rule.group, input, group_index)
					if from_inside != to_inside {
						d
					} else {
						d.append(GroupAttachmentNotBoundary(i))
					}
				} else {
					d
				}
			},
		)
		p6 = input.edge_labels.fold_with_index(
			p5d,
			|acc, label, i| {
				a = if label.edge < input.graph.edges.len() {
					acc
				} else {
					acc.append(InvalidLabelEdge(i))
				}
				b = if F64.is_finite(label.width) and label.width >= 0 {
					a
				} else {
					a.append(InvalidLabelWidth(i))
				}
				c = if F64.is_finite(label.height) and label.height >= 0 {
					b
				} else {
					b.append(InvalidLabelHeight(i))
				}
				c
			},
		)
		obstacles = RouteInternals.waypoint_index(input, settings, group_index)
		p6a = input.waypoints.fold_with_index(
			p6,
			|acc, rule, i| {
				a = if rule.edge < input.graph.edges.len() {
					acc
				} else {
					acc.append(InvalidWaypointEdge(i))
				}
				finite = rule.points.all(RouteInternals.finite_point)
				b = if finite {
					a
				} else {
					a.append(InvalidWaypoint(i))
				}
				duplicate = repeated_waypoints.get(i) ?? False
				c = if duplicate {
					b.append(DuplicateWaypoints(i))
				} else {
					b
				}
				blocked = if rule.edge < input.graph.edges.len() and finite {
					edge = input.graph.edges.get(rule.edge) ?? crash "missing waypoint edge"
					skip = |id| if id < input.positions.len() {
						id == edge.from or id == edge.to
					} else {
						group = id - input.positions.len()
						RouteInternals.node_in_group(edge.from, group, input, group_index) or RouteInternals.node_in_group(edge.to, group, input, group_index)
					}
					rule.points.any(|point| RouteInternals.waypoint_blocked(obstacles, point, skip))
				} else {
					False
				}
				if blocked {
					c.append(BlockedWaypoint(i))
				} else {
					c
				}
			},
		)
		p6g = input.guides.fold_with_index(
			p6a,
			|acc, rule, i| {
				a = if rule.edge < input.graph.edges.len() {
					acc
				} else {
					acc.append(InvalidGuideEdge(i))
				}
				b = if rule.points.all(|point| RouteInternals.finite_point(point)) {
					a
				} else {
					a.append(InvalidGuide(i))
				}
				duplicate = repeated_guides.get(i) ?? False
				if duplicate {
					b.append(DuplicateGuides(i))
				} else {
					b
				}
			},
		)
		flags = RouteInternals.shared_flags(input)
		p6b = input.shared_ends.fold_with_index(
			p6g,
			|acc, rule, i| {
				a = if rule.edges.len() >= 2 {
					acc
				} else {
					acc.append(SharedEndNeedsEdges(i))
				}
				valid_edges = rule.edges.keep_if(|edge| edge < input.graph.edges.len())
				b = if valid_edges.len() == rule.edges.len() {
					a
				} else {
					a.append(InvalidSharedEndEdge(i))
				}
				flag = flags.get(i) ?? crash "missing shared end flags"
				c = if flag.duplicate {
					b.append(DuplicateSharedEndEdge(i))
				} else {
					b
				}
				valid_attachment = match rule.attachment {
					Fixed(payload) => F64.is_finite(payload.offset) and payload.offset >= 0 and payload.offset <= 1
					_ => True
				}
				c2 = if valid_attachment {
					c
				} else {
					c.append(InvalidSharedEndAttachmentOffset(i))
				}
				common = match valid_edges.first() {
					Ok(edge_index) => {
						edge = input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
						Ok(
							match rule.endpoint {
								From => edge.from
								To => edge.to
							},
						)
					}
					Err(_) => Err(NoSharedEnd)
				}
				same_end = valid_edges.all(
					|edge_index| {
						edge = input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
						node = match rule.endpoint {
							From => edge.from
							To => edge.to
						}
						common == Ok(node)
					},
				)
				d = if same_end {
					c2
				} else {
					c2.append(SharedEndMismatch(i))
				}
				e = if !flag.attached {
					d
				} else {
					d.append(SharedEndMemberAttachment(i))
				}
				if flag.overlaps {
					e.append(SharedEndOverlap(i))
				} else {
					e
				}
			},
		)
		p7 = if F64.is_finite(settings.obstacle_gap) and settings.obstacle_gap >= 0 {
			p6b
		} else {
			p6b.append(InvalidObstacleGap)
		}
		p8 = if F64.is_finite(settings.bend_penalty) and settings.bend_penalty >= 0 {
			p7
		} else {
			p7.append(InvalidBendPenalty)
		}
		p9 = if F64.is_finite(settings.shared_path_penalty) and settings.shared_path_penalty >= 0 {
			p8
		} else {
			p8.append(InvalidSharedPathPenalty)
		}
		if F64.is_finite(settings.edge_gap) and settings.edge_gap >= 0 {
			p9
		} else {
			p9.append(InvalidEdgeGap)
		}
	}

	attachment_rule : U64, Route.Endpoint, List(Route.AttachmentRule) -> Route.Attachment
	attachment_rule = |edge, endpoint, rules| match rules.find_first(|rule| rule.edge == edge and rule.endpoint == endpoint) {
		Ok(rule) => rule.attachment
		Err(_) => Automatic
	}

	# Number a group's subtree consecutively. Parents precede
	# children in valid inputs, so one backwards pass finds their
	# sizes and a forward pass assigns the intervals.
	GroupIndex : { members : List(U64), starts : List(U64), sizes : List(U64) }
	index_groups : Route.Input -> GroupIndex
	index_groups = |input| {
		groups = input.groups
		empty = { members: [], starts: [], sizes: [] }
		if groups.is_empty() {
			return empty
		}
		members = RouteInternals.first_in_slot(input.graph.nodes.len(), input.memberships, |m| m.node).map(
			|i| match input.memberships.get(i) {
				Ok(m) => m.group
				Err(_) => RouteInternals.no_edge
			},
		)
		n = groups.len()
		var $sizes = List.repeat(1.U64, n)
		for k in 0..<n {
			i = n - 1 - k
			match (groups.get(i) ?? crash "missing group").parent {
				Root => {}
				Parent(parent) => {
					if parent >= i {
						return { ..empty, members }
					}
					size = ($sizes.get(parent) ?? 0) + ($sizes.get(i) ?? 0)
					$sizes = $sizes.set(parent, size) ?? []
				}
			}
		}
		# The extra slot is the cursor for top-level groups.
		var $next = List.repeat(0.U64, n + 1)
		var $starts = List.with_capacity(n)
		for i in 0..<n {
			parent = match (groups.get(i) ?? crash "missing group").parent {
				Root => n
				Parent(p) => p
			}
			first = $next.get(parent) ?? 0
			$starts = $starts.append(first)
			$next = $next.set(parent, first + ($sizes.get(i) ?? 0)) ?? []
			$next = $next.set(i, first + 1) ?? []
		}
		{ members, starts: $starts, sizes: $sizes }
	}

	node_in_group : U64, U64, Route.Input, GroupIndex -> Bool
	node_in_group = |node, group, input, index| {
		if node < index.members.len() and !index.starts.is_empty() {
			return RouteInternals.contains_node(index, group, node)
		}
		# Even invalid nodes can have memberships. Keep reporting
		# independent problems when a parent cycle makes indexing unsafe.
		match input.memberships.find_first(|m| m.node == node) {
			Err(_) => False
			Ok(m) => {
				var $at = m.group
				for _ in 0..<(input.groups.len() + 1) {
					if $at == group {
						return True
					}
					match input.groups.get($at) {
						Ok(g) => match g.parent {
							Root => return False
							Parent(p) => {
								$at = p
							}
						}
						Err(_) => return False
					}
				}
				False
			}
		}
	}

	# Keep the last rule to name each edge. Seeing it again in
	# that rule is a duplicate. Seeing it later is an overlap.
	SharedFlags : { duplicate : Bool, overlaps : Bool, attached : Bool }
	shared_flags : Route.Input -> List(SharedFlags)
	shared_flags = |input| {
		if input.shared_ends.is_empty() {
			return []
		}
		count = input.graph.edges.len()
		var $last = List.repeat(RouteInternals.no_edge, count)
		var $ends = List.repeat(False, 2 * count)
		for a in input.attachments {
			if a.edge < count {
				$ends = $ends.set(2 * a.edge + RouteInternals.endpoint_index(a.endpoint), True) ?? []
			}
		}
		var $flags = List.with_capacity(input.shared_ends.len())
		var $invalid = []
		for rule in input.shared_ends {
			index = $flags.len()
			side = RouteInternals.endpoint_index(rule.endpoint)
			var $duplicate = False
			var $overlaps = False
			var $attached = False
			for edge in rule.edges {
				if edge < count {
					previous = $last.get(edge) ?? RouteInternals.no_edge
					$duplicate = $duplicate or previous == index
					$overlaps = $overlaps or previous < index
					$attached = $attached or ($ends.get(2 * edge + side) ?? False)
					$last = $last.set(edge, index) ?? []
				} else {
					$invalid = $invalid.append({ edge, index })
				}
			}
			$flags = $flags.append({ duplicate: $duplicate, overlaps: $overlaps, attached: $attached })
		}
		# Invalid references count too. Stable sorting keeps rule
		# order without allocating by an unchecked edge index.
		bad = $invalid
		at = |i| bad.get(i) ?? crash "missing invalid edge"
		order = RouteSort.by(bad.len(), |a, b| at(a).edge < at(b).edge)
		var $prev = None
		for pos in order {
			item = at(pos)
			match $prev {
				Some(p) if p.edge == item.edge => {
					f = $flags.get(item.index) ?? crash "missing rule"
					$flags = $flags.set(item.index, { ..f, duplicate: f.duplicate or p.index == item.index, overlaps: f.overlaps or p.index < item.index }) ?? []
				}
				_ => {}
			}
			$prev = Some(item)
		}
		$flags
	}

	boundary_outline = |node, rules| match rules.find_first(|rule| rule.node == node) {
		Ok(rule) => rule.outline
		Err(_) => Rectangle
	}

	fixed_point : { x : F64, y : F64 }, { width : F64, height : F64 }, Route.Side, F64, Route.Outline -> { point : { x : F64, y : F64 }, outward : { x : F64, y : F64 }, side : Route.Side }
	fixed_point = |center, size, side, offset, node_outline| {
		x_radius = size.width / 2
		y_radius = size.height / 2
		along = offset * 2 - 1
		curve = (1 - along * along).max(0).sqrt()
		match (node_outline, side) {
			(Rectangle, Top) => { point: { x: center.x - x_radius + size.width * offset, y: center.y - y_radius }, outward: { x: 0, y: 0 - 1.0 }, side }
			(Rectangle, Right) => { point: { x: center.x + x_radius, y: center.y - y_radius + size.height * offset }, outward: { x: 1, y: 0 }, side }
			(Rectangle, Bottom) => { point: { x: center.x - x_radius + size.width * offset, y: center.y + y_radius }, outward: { x: 0, y: 1 }, side }
			(Rectangle, Left) => { point: { x: center.x - x_radius, y: center.y - y_radius + size.height * offset }, outward: { x: 0 - 1.0, y: 0 }, side }
			(Ellipse, Top) => { point: { x: center.x + x_radius * along, y: center.y - y_radius * curve }, outward: { x: 0, y: 0 - 1.0 }, side }
			(Ellipse, Right) => { point: { x: center.x + x_radius * curve, y: center.y + y_radius * along }, outward: { x: 1, y: 0 }, side }
			(Ellipse, Bottom) => { point: { x: center.x + x_radius * along, y: center.y + y_radius * curve }, outward: { x: 0, y: 1 }, side }
			(Ellipse, Left) => { point: { x: center.x - x_radius * curve, y: center.y + y_radius * along }, outward: { x: 0 - 1.0, y: 0 }, side }
		}
	}

	clip_ellipse = |center, size, toward| {
		dx = toward.x - center.x
		dy = toward.y - center.y
		rx = size.width / 2
		ry = size.height / 2
		if dx == 0 and dy == 0 or rx == 0 or ry == 0 {
			center
		} else {
			scale = 1 / ((dx / rx) * (dx / rx) + (dy / ry) * (dy / ry)).sqrt()
			{ x: center.x + dx * scale, y: center.y + dy * scale }
		}
	}

	terminal_for : Route.Endpoint, { from : U64, to : U64 }, Route.Input, Route.Attachment, Route.Outline -> { point : { x : F64, y : F64 }, outward : { x : F64, y : F64 }, side : Route.Side }
	terminal_for = |endpoint, edge, input, rule, node_outline| {
		node = match endpoint {
			From => edge.from
			To => edge.to
		}
		center = input.positions.get(node) ?? { x: 0, y: 0 }
		size = input.graph.nodes.get(node) ?? { width: 0, height: 0 }
		match rule {
			Fixed(payload) => RouteInternals.fixed_point(center, size, payload.side, payload.offset, node_outline)
			On(side) => RouteInternals.fixed_point(center, size, side, 0.5, node_outline)
			Automatic => {
				other_index = match endpoint {
					From => edge.to
					To => edge.from
				}
				other = input.positions.get(other_index) ?? center
				point = match node_outline {
					Rectangle => Geom.clip_to_node(center, size, other)
					Ellipse => RouteInternals.clip_ellipse(center, size, other)
				}
				dx = point.x - center.x
				dy = point.y - center.y
				outward = if dx.abs() >= dy.abs() {
					{
						x: if dx < 0 {
							0 - 1.0
						} else {
							1.0
						},
						y: 0,
					}
				} else {
					{
						x: 0,
						y: if dy < 0 {
							0 - 1.0
						} else {
							1.0
						},
					}
				}
				side = if outward.x < 0 {
					Left
				} else if outward.x > 0 {
					Right
				} else if outward.y < 0 {
					Top
				} else {
					Bottom
				}
				{ point, outward, side }
			}
		}
	}

	terminal : U64, Route.Endpoint, { from : U64, to : U64 }, Route.Input -> { point : { x : F64, y : F64 }, outward : { x : F64, y : F64 }, side : Route.Side }
	terminal = |edge_index, endpoint, edge, input| {
		node = match endpoint {
			From => edge.from
			To => edge.to
		}
		RouteInternals.terminal_for(endpoint, edge, input, RouteInternals.attachment_rule(edge_index, endpoint, input.attachments), RouteInternals.boundary_outline(node, input.boundaries))
	}

	escape_point = |selected, node, input, gap| {
		center = input.positions.get(node) ?? selected.point
		size = input.graph.nodes.get(node) ?? { width: 0, height: 0 }
		match selected.side {
			Top => { x: selected.point.x, y: center.y - size.height / 2 - gap }
			Right => { x: center.x + size.width / 2 + gap, y: selected.point.y }
			Bottom => { x: selected.point.x, y: center.y + size.height / 2 + gap }
			Left => { x: center.x - size.width / 2 - gap, y: selected.point.y }
		}
	}

	portal_side = |rule, toward, input| match rule.attachment {
		Fixed(payload) => payload.side
		On(side) => side
		Automatic => {
			rect = (input.groups.get(rule.group) ?? crash "missing crossed group").rect
			center = { x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 }
			point = Geom.clip_to_node(center, { width: rect.width, height: rect.height }, toward)
			dx = point.x - center.x
			dy = point.y - center.y
			if dx.abs() >= dy.abs() {
				if (dx < 0) Left else Right
			} else if (dy < 0) Top else Bottom
		}
	}

	coordinate_on = |point, side| match side {
		Top | Bottom => point.x
		Left | Right => point.y
	}

	edge_order_key = |edge, side, input| {
		to = input.positions.get(edge.to) ?? { x: 0, y: 0 }
		from = input.positions.get(edge.from) ?? { x: 0, y: 0 }
		{ primary: RouteInternals.coordinate_on(to, side), secondary: RouteInternals.coordinate_on(from, side) }
	}

	port_order = |a, b| if a.primary < b.primary {
		Before
	} else if a.primary > b.primary {
		After
	} else if a.secondary < b.secondary {
		Before
	} else if a.secondary > b.secondary {
		After
	} else if a.edge < b.edge {
		Before
	} else if a.edge > b.edge {
		After
	} else if a.role < b.role {
		Before
	} else if a.role > b.role {
		After
	} else {
		Same
	}

	flex_offset_at = |count, rank, length, gap| {
		if length <= 0 {
			0.5
		} else if count <= 1 {
			0.5
		} else {
			margin = gap.min(length / (count + 1).to_f64())
			available = (length - margin * 2).max(0)
			actual_gap = gap.min(available / (count - 1).to_f64())
			start = (length - actual_gap * (count - 1).to_f64()) / 2
			(start + actual_gap * rank.to_f64()) / length
		}
	}

	side_index = |side| match side {
		Top => 0.U64
		Right => 1.U64
		Bottom => 2.U64
		Left => 3.U64
	}

	## Where an end that shares its exact attachment with others begins its
	## body. A few such ends leave together through one throat and part where
	## their routes turn, which draws no sideways step; a larger bundle steps
	## sideways into evenly spaced lanes just outside the node, so its routes
	## do not all run along one another.
	fan_point = |point, selected, fan, gap| if fan.count <= 4 {
		point
	} else {
		track = (fan.rank.to_f64() - (fan.count - 1).to_f64() / 2) * gap
		if selected.outward.x == 0 {
			{ x: point.x + track, y: point.y }
		} else {
			{ x: point.x, y: point.y + track }
		}
	}

	# Escape coordinates depend on the chosen side, not the offset of
	# each port along that side. All turns in a bundle share this space.
	channel_space : Context, { from : U64, to : U64 }, Bool, Geom.Point, Geom.Point -> RouteChannel.Space
	channel_space = |ctx, edge, horizontal, ap, bp| {
		from = ctx.input.positions.get(edge.from) ?? crash "missing source position"
		to = ctx.input.positions.get(edge.to) ?? crash "missing destination position"
		start = if (horizontal) ap.x else ap.y
		end = if (horizontal) bp.x else bp.y
		first = if (horizontal) from.y else from.x
		last = if (horizontal) to.y else to.x
		range = { low: start.min(end), high: start.max(end) }
		left = if (start < end) first else last
		right = if (start < end) last else first
		point = |u, v| if (horizontal) { x: u, y: v } else { x: v, y: u }
		window = RouteIndex.segment_extent(point(start, first), point(end, last))
		skip = RouteInternals.skips(ctx, { from: edge.from, to: edge.to, endpoints: True, leg: Whole })
		var $blocked = []
		for id in RouteInternals.window_boxes(ctx, window) {
			if !skip(id) {
				box = ctx.obstacles.boxes.get(id) ?? crash "missing channel obstacle"
				x = { low: box.min_x, high: box.max_x }
				y = { low: box.min_y, high: box.max_y }
				(along, across) = if (horizontal) (x, y) else (y, x)
				match RouteChannel.project(range, left, right, along, across) {
					Free => {}
					Blocked(interval) => {
						$blocked = $blocked.append(interval)
					}
				}
			}
		}
		RouteChannel.widest(range, $blocked)
	}

	# Opposite port normals admit two turns when the escapes face
	# each other and four when they pass each other. Keep general
	# path search for mandatory stops, group crossings and shared ports.
	channel_ends = |ctx, i, rank, edge, fan| {
		input = ctx.input
		if rank.count < 2 or edge.from == edge.to or fan.from.count > 1 or fan.to.count > 1 or !(ctx.portals.get(i) ?? []).is_empty() or !(ctx.waypoints.get(i) ?? []).is_empty() {
			return Separate
		}
		a = ctx.from_terminals.get(i) ?? crash "missing source"
		b = ctx.to_terminals.get(i) ?? crash "missing destination"
		if a.outward.x + b.outward.x != 0 or a.outward.y + b.outward.y != 0 {
			return Separate
		}
		horizontal = a.outward.x != 0
		ap = RouteInternals.escape_point(a, edge.from, input, ctx.settings.obstacle_gap)
		bp = RouteInternals.escape_point(b, edge.to, input, ctx.settings.obstacle_gap)
		along = (bp.x - ap.x) * a.outward.x + (bp.y - ap.y) * a.outward.y
		if !along.is_finite() or along == 0 {
			return Separate
		}
		ends = { horizontal, a, b, ap, bp }
		if (along > 0) Facing(ends) else Folded(ends)
	}

	# Visit edges by source. Index by destination and axis so each
	# channel is solved once, including across refinement sweeps.
	with_channels : Context, List(Rank), List(Fans) -> Context
	with_channels = |ctx, ranks, fans| {
		input = ctx.input
		edges = input.graph.edges
		gap = ctx.settings.edge_gap
		if gap == 0 or !ranks.any(|r| r.count > 1) {
			return ctx
		}
		n = input.graph.nodes.len()
		rows = EdgeIndex.build(n, edges, True)
		empty = { mid: 0.F64, width: 0.F64 }
		var $tracks = List.repeat(SearchPath, edges.len())
		var $last = List.repeat({ source: n, space: empty }, 2 * n)
		for i in rows.items {
			rank = ranks.get(i) ?? crash "missing track rank"
			edge = edges.get(i) ?? crash "missing edge"
			fan = fans.get(i) ?? crash "missing fan rank"
			body = { from: edge.from, to: edge.to, endpoints: True, leg: Whole }
			match RouteInternals.channel_ends(ctx, i, rank, edge, fan) {
				Separate => {}
				Folded(ends) => {
					track = RouteInternals.folded_path(ctx, body, ends, rank)
					$tracks = $tracks.set(i, track) ?? []
				}
				Facing(ends) => {
					key = 2 * edge.to + (if (ends.horizontal) 0 else 1)
					prior = $last.get(key) ?? crash "missing channel slot"
					space = if prior.source == edge.from {
						prior.space
					} else {
						value = RouteInternals.channel_space(ctx, edge, ends.horizontal, ends.ap, ends.bp)
						$last = $last.set(key, { source: edge.from, space: value }) ?? []
						value
					}
					track = RouteInternals.parallel_path(ctx, space, body, ends, rank)
					$tracks = $tracks.set(i, track) ?? []
				}
			}
		}
		{ ..ctx, tracks: $tracks }
	}

	# When the escapes pass each other, the path has to turn back.
	# Place the return segments in the opening between the boxes,
	# in reverse port order. The port nearest that opening needs the
	# shortest outward leg. At the other end this order reverses.
	folded_path = |ctx, body, ends, parallel| {
		{ a, b, ap, bp, horizontal } = ends
		span = |id| {
			box = ctx.node_boxes.get(id) ?? crash "missing channel box"
			if (horizontal) (box.min_y, box.max_y) else (box.min_x, box.max_x)
		}
		(a_min, a_max) = span(body.from)
		(b_min, b_max) = span(body.to)
		forward = a_max < b_min
		(low, high) = if (forward) (a_max, b_min) else (b_max, a_min)
		width = high - low
		if width <= 0 or !width.is_finite() {
			return SearchPath
		}
		track = RouteChannel.track(width, ctx.settings.edge_gap, parallel)
		turn = low / 2 + high / 2 - track.offset
		extend = |point, normal, distance| {
			x: point.x + normal.x * distance,
			y: point.y + normal.y * distance,
		}
		x = extend(ap, a.outward, if (forward) track.after else track.before)
		y = extend(bp, b.outward, if (forward) track.before else track.after)
		bend = |point| if (horizontal) { ..point, y: turn } else { ..point, x: turn }
		path = [ap, x, bend(x), bend(y), y, bp]
		if turn >= low and turn <= high and RouteInternals.finite_point(x) and RouteInternals.finite_point(y) and RouteInternals.view_visible(ctx, body, path) {
			Track(Polyline(RouteInternals.simplify([a.point, x, bend(x), bend(y), y, b.point])))
		} else SearchPath
	}

	# Spread the middle segments of a bundle across the free channel.
	# For a rightward, downward edge the top port must turn last.
	# Reflecting either axis reverses that order, reflecting both keeps it.
	parallel_path = |ctx, space, body, ends, parallel| {
		{ a, b, ap, bp, horizontal } = ends
		if space.width <= 0 {
			return SearchPath
		}
		along = if (horizontal) bp.x - ap.x else bp.y - ap.y
		across = if (horizontal) bp.y - ap.y else bp.x - ap.x
		if across == 0 {
			return SearchPath
		}
		offset = RouteChannel.track(space.width, ctx.settings.edge_gap, parallel).offset
		turn = if (along > 0) == (across > 0) {
			space.mid - offset
		} else space.mid + offset
		x = if (horizontal) { ..ap, x: turn } else { ..ap, y: turn }
		y = if (horizontal) { ..bp, x: turn } else { ..bp, y: turn }
		skip = RouteInternals.skips(ctx, body)
		open = |p, q| !RouteInternals.segment_blocked(ctx, body, p, q, skip)
		if open(ap, x) and open(x, y) and open(y, bp) {
			Track(Polyline(RouteInternals.simplify([a.point, ap, x, y, bp, b.point])))
		} else SearchPath
	}

	## Try the middle of the channel between facing ports. A single
	## turn at either escape gives one end only the obstacle gap.
	channel_path = |a, b, ap, af, bf, bp| {
		if a.outward.x != 0 and a.outward.x == 0 - b.outward.x and af.y != bf.y {
			middle = af.x / 2 + bf.x / 2
			if (middle - af.x) * a.outward.x > 0 and (middle - bf.x) * b.outward.x > 0 {
				[a.point, ap, af, { x: middle, y: af.y }, { x: middle, y: bf.y }, bf, bp, b.point]
			} else {
				[]
			}
		} else if a.outward.x == 0 and b.outward.x == 0 and a.outward.y != 0 and b.outward.y != 0 {
			middle = (af.y + bf.y) / 2
			if (middle - af.y) * a.outward.y >= 0 and (middle - bf.y) * b.outward.y >= 0 and af.x != bf.x {
				[a.point, ap, af, { x: af.x, y: middle }, { x: bf.x, y: middle }, bf, bp, b.point]
			} else {
				[]
			}
		} else {
			[]
		}
	}

	portal_stops = |portal, gap, input| {
		group = input.groups.get(portal.group) ?? { rect: Geom.empty_bounds, parent: Root }
		usable_gap = if group.rect.width == 0 or group.rect.height == 0 {
			0
		} else {
			gap
		}
		inside = { x: portal.point.x - portal.outward.x * usable_gap, y: portal.point.y - portal.outward.y * usable_gap }
		outside = { x: portal.point.x + portal.outward.x * usable_gap, y: portal.point.y + portal.outward.y * usable_gap }
		if portal.leaving {
			{ approach: inside, departure: outside }
		} else {
			{ approach: outside, departure: inside }
		}
	}

	reverse_portals = |portals| portals.fold(
		[],
		|acc, portal| [
			{
				..portal,
				leaving: if portal.leaving {
					False
				} else {
					True
				},
			},
		].concat(acc),
	)

	simplify : List({ x : F64, y : F64 }) -> List({ x : F64, y : F64 })
	simplify = |points| points.fold(
		[],
		|acc, p| if acc.is_empty() {
			[p]
		} else {
			last = acc.get(acc.len() - 1) ?? { x: F64.nan, y: F64.nan }
			if p == last {
				acc
			} else if acc.len() >= 2 {
				before = acc.get(acc.len() - 2) ?? last
				if (before.x == last.x and last.x == p.x) or (before.y == last.y and last.y == p.y) {
					(acc.drop_last(1)).append(p)
				} else {
					acc.append(p)
				}
			} else {
				acc.append(p)
			}
		},
	)

	# Sort both lists together. Stable coordinate order puts a
	# preserved point first among all occurrences of the same point.
	protected_points : List(Geom.Point), List(Geom.Point) -> List(Bool)
	protected_points = |points, preserved| {
		all = preserved.concat(points)
		at = |i| all.get(i) ?? crash "missing point in coordinate order"
		by_y = RouteSort.by_value(all.map(|p| p.y))
		order = RouteSort.by_value(by_y.map(|i| at(i).x))
		var $protected = List.repeat(False, points.len())
		var $last = { x: F64.nan, y: F64.nan }
		for k in order {
			i = by_y.get(k) ?? crash "missing sorted point"
			if i < preserved.len() {
				$last = at(i)
			} else if at(i) == $last {
				$protected = $protected.set(i - preserved.len(), True) ?? []
			}
		}
		$protected
	}

	simplify_preserving = |points, preserved| {
		var $protected = []
		var $queries = 0.U64
		var $out = List.with_capacity(points.len())
		for i in 0..<points.len() {
			p = points.get(i) ?? crash "missing point"
			if $out.last() != Ok(p) {
				if $out.len() >= 2 {
					last = $out.last() ?? crash "missing last point"
					before = $out.get($out.len() - 2) ?? crash "missing penultimate point"
					if (before.x == last.x and last.x == p.x) or (before.y == last.y and last.y == p.y) {
						# Keep a few direct checks for paths that turn at nearly
						# every stop. Only collinear points need a lookup.
						$queries = $queries + 1
						if $queries == 8 and preserved.len() > 32 {
							$protected = RouteInternals.protected_points(points, preserved)
						}
						# The last value equals the previous input, even after duplicates.
						if !($protected.get(i - 1) ?? preserved.contains(last)) {
							$out = $out.drop_last(1)
						}
					}
				}
				$out = $out.append(p)
			}
		}
		$out
	}

	reverse_points = |points| points.fold([], |acc, point| [point].concat(acc))

	join_shared = |branch, trunk, endpoint| {
		branch_points = RouteInternals.route_points(branch)
		trunk_points = RouteInternals.route_points(trunk)
		Polyline(
			match endpoint {
				To => RouteInternals.simplify(branch_points.concat(trunk_points.drop_first(1)))
				From => RouteInternals.simplify(RouteInternals.reverse_points(trunk_points).concat(branch_points.drop_first(1)))
			},
		)
	}

	segment_hits : { x : F64, y : F64 }, { x : F64, y : F64 }, { min_x : F64, min_y : F64, max_x : F64, max_y : F64 } -> Bool
	segment_hits = |a, b, box| if a.x == b.x {
		a.x > box.min_x and a.x < box.max_x and a.y.min(b.y) < box.max_y and a.y.max(b.y) > box.min_y
	} else if a.y == b.y {
		a.y > box.min_y and a.y < box.max_y and a.x.min(b.x) < box.max_x and a.x.max(b.x) > box.min_x
	} else {
		False
	}

	node_bounds : Route.Input, Route.Settings -> List(Bounds)
	node_bounds = |input, settings| input.positions.map_with_index(
		|p, node| {
			n = input.graph.nodes.get(node) ?? { width: 0, height: 0 }
			{ min_x: p.x - n.width / 2 - settings.obstacle_gap, min_y: p.y - n.height / 2 - settings.obstacle_gap, max_x: p.x + n.width / 2 + settings.obstacle_gap, max_y: p.y + n.height / 2 + settings.obstacle_gap }
		},
	)

	group_bounds : Route.Input, Route.Settings -> List(Bounds)
	group_bounds = |input, settings| input.groups.map(|group| { min_x: group.rect.x - settings.obstacle_gap, min_y: group.rect.y - settings.obstacle_gap, max_x: group.rect.x + group.rect.width + settings.obstacle_gap, max_y: group.rect.y + group.rect.height + settings.obstacle_gap })

	# Reuse one obstacle index across all waypoint rules.
	WaypointTree : { nodes : RouteIndex.Boxes, boxes : List(Bounds), outer : List(Bounds), deepest : List(U64) }
	WaypointIndex : [Empty, Indexed(RouteIndex.Boxes), Nested(WaypointTree)]
	waypoint_index : Route.Input, Route.Settings, GroupIndex -> WaypointIndex
	waypoint_index = |input, settings, ancestry| {
		if input.waypoints.is_empty() or !F64.is_finite(settings.obstacle_gap) or settings.obstacle_gap < 0 {
			return Empty
		}
		boxes = RouteInternals.node_bounds(input, settings).concat(RouteInternals.group_bounds(input, settings))
		if boxes.is_empty() {
			return Empty
		}
		# An inverted or NaN interval cannot block a finite point.
		# Keep its slot so other problems still name the right node.
		items = boxes.map(
			|b| if b.min_x < b.max_x and b.min_y < b.max_y {
				b
			} else {
				{ min_x: 0, max_x: 0, min_y: 0, max_y: 0 }
			},
		)
		combined = RouteIndex.boxes(items)
		if ancestry.starts.len() <= 8 or !ancestry.sizes.any(|size| size > 1) or !RouteInternals.crowded(combined) {
			return Indexed(combined)
		}
		# Each valid group has a unique preorder number. Store leaves
		# in this order so interleaved branches become contiguous.
		n = ancestry.starts.len()
		var $deepest = List.repeat(RouteInternals.no_edge, n * 2)
		for group in 0..<n {
			first = ancestry.starts.get(group) ?? crash "missing group"
			$deepest = $deepest.set(n + first, group) ?? []
		}
		# If all groups in a range belong to one chain, membership
		# in its deepest group implies membership in every ancestor.
		# Sibling branches have no such representative.
		var $at = n
		while $at > 1 {
			$at = $at - 1
			a = $deepest.get(2 * $at) ?? RouteInternals.no_edge
			b = $deepest.get(2 * $at + 1) ?? RouteInternals.no_edge
			if a < n and b < n {
				if RouteInternals.contains_group(ancestry, a, b) {
					$deepest = $deepest.set($at, b) ?? []
				} else if RouteInternals.contains_group(ancestry, b, a) {
					$deepest = $deepest.set($at, a) ?? []
				}
			}
		}
		deepest = $deepest
		count = input.positions.len()
		groups = deepest.drop_first(n).map(|id| items.get(count + id) ?? crash "missing group box")
		Nested({ nodes: RouteIndex.boxes(items.take_first(count)), boxes: groups, outer: RouteIndex.ranges_for(groups), deepest })
	}

	waypoint_blocked : WaypointIndex, Geom.Point, (U64 -> Bool) -> Bool
	waypoint_blocked = |index, point, skip| match index {
		Empty => False
		Indexed(boxes) => RouteIndex.point_blocked(boxes, point, skip)
		Nested(tree) => {
			if RouteIndex.point_blocked(tree.nodes, point, skip) {
				return True
			}
			n = tree.boxes.len()
			var $at = 1.U64
			while $at != 0 {
				box = RouteIndex.bound_at(tree.boxes, tree.outer, $at)
				id = tree.deepest.get($at) ?? crash "missing group range"
				if RouteIndex.segment_hits(point, point, box) and (id >= n or !skip(tree.nodes.boxes.len() + id)) {
					if $at >= n {
						return True
					}
					$at = $at * 2
				} else {
					$at = RouteInternals.after_subtree($at)
				}
			}
			False
		}
	}

	simple_path : List(Geom.Point) -> Bool
	simple_path = |points| {
		if points.len() > 24 {
			return OrthogonalSweep.simple(points)
		}
		at = |i| points.get(i) ?? crash "path segment outside points"
		if points.len() < 4 {
			return True
		}
		for i in 0..<(points.len() - 3) {
			a = at(i)
			b = at(i + 1)
			for j in (i + 2)..<(points.len() - 1) {
				c = at(j)
				d = at(j + 1)
				if RouteInternals.proper_crossing(a, b, c, d) or RouteInternals.shared_length(a, b, c, d) > 0 {
					return False
				}
			}
		}
		True
	}

	overlaps_box : { x : F64, y : F64 }, F64, F64, { min_x : F64, min_y : F64, max_x : F64, max_y : F64 }, F64 -> Bool
	overlaps_box = |p, width, height, box, gap| p.x + width / 2 + gap > box.min_x and p.x - width / 2 - gap < box.max_x and p.y + height / 2 + gap > box.min_y and p.y - height / 2 - gap < box.max_y

	route_points : Geom.Route -> List({ x : F64, y : F64 })
	route_points = |route|
		match route {
			Line(a, b) => [a, b]
			Polyline(ps) => ps
			Curves(ss) => {
				var $out = List.with_capacity(ss.len() * 4)
				for s in ss {
					$out = $out.append(s.from).append(s.ctl_a).append(s.ctl_b).append(s.to)
				}
				$out
			}
		}

	point_along = |points, remaining, index, fuel| if fuel == 0 {
		points.last() ?? { x: 0, y: 0 }
	} else {
		a = points.get(index) ?? { x: 0, y: 0 }
		match points.get(index + 1) {
			Err(_) => a
			Ok(b) => {
				length = (b.x - a.x).abs() + (b.y - a.y).abs()
				if remaining <= length {
					ratio = if length == 0 {
						0
					} else {
						remaining / length
					}
					{ x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio }
				} else {
					RouteInternals.point_along(points, remaining - length, index + 1, fuel - 1)
				}
			}
		}
	}

	anchor_for : Geom.Route, Route.LabelPlacement -> { x : F64, y : F64 }
	anchor_for = |route, placement| {
		ps = RouteInternals.route_points(route)
		if ps.is_empty() {
			{ x: 0, y: 0 }
		} else {
			total = ps.fold_with_index(
				0,
				|length, a, i| match ps.get(i + 1) {
					Ok(b) => length + (b.x - a.x).abs() + (b.y - a.y).abs()
					Err(_) => length
				},
			)
			fraction = match placement {
				Center => 0.5
				Near(From) => 0.15
				Near(To) => 0.85
			}
			RouteInternals.point_along(ps, total * fraction, 0, ps.len() + 1)
		}
	}

	anchor_fraction = |route, fraction| {
		points = RouteInternals.route_points(route)
		total = points.fold_with_index(
			0,
			|length, a, i| match points.get(i + 1) {
				Ok(b) => length + (b.x - a.x).abs() + (b.y - a.y).abs()
				Err(_) => length
			},
		)
		RouteInternals.point_along(points, total * fraction, 0, points.len() + 1)
	}

	label_candidates = |route, placement, _width, _height, _settings| {
		fractions = match placement {
			Near(From) => [0.15, 0.22, 0.30, 0.38, 0.46]
			Near(To) => [0.85, 0.78, 0.70, 0.62, 0.54]
			Center => [0.50, 0.42, 0.58, 0.34, 0.66]
		}
		fractions.map(|fraction| RouteInternals.anchor_fraction(route, fraction))
	}

	segment_crossings = |a, b, rect| if a.x == b.x {
		[rect.y, rect.y + rect.height].keep_if(|y| y >= a.y.min(b.y) and y <= a.y.max(b.y) and a.x >= rect.x and a.x <= rect.x + rect.width).map(|y| { x: a.x, y })
	} else if a.y == b.y {
		[rect.x, rect.x + rect.width].keep_if(|x| x >= a.x.min(b.x) and x <= a.x.max(b.x) and a.y >= rect.y and a.y <= rect.y + rect.height).map(|x| { x, y: a.y })
	} else {
		[]
	}

	crossing_at = |group, rect, point| {
		side = if point.y == rect.y {
			Top
		} else if point.x == rect.x + rect.width {
			Right
		} else if point.y == rect.y + rect.height {
			Bottom
		} else {
			Left
		}
		offset = match side {
			Top => if rect.width == 0 {
				0
			} else {
				(point.x - rect.x) / rect.width
			}
			Bottom => if rect.width == 0 {
				0
			} else {
				(point.x - rect.x) / rect.width
			}
			Left => if rect.height == 0 {
				0
			} else {
				(point.y - rect.y) / rect.height
			}
			Right => if rect.height == 0 {
				0
			} else {
				(point.y - rect.y) / rect.height
			}
		}
		{ group, point, side, offset }
	}

	# Spread a 13-bit rank into every fourth bit for Morton order.
	# Four such ranks make a 52-bit key, exact in RouteSort.by_value.
	spread_bits : U64 -> U64
	spread_bits = |rank| {
		a = rank.bitwise_or(rank.shl_wrap(24)).bitwise_and(0x000000FF000000FF)
		b = a.bitwise_or(a.shl_wrap(12)).bitwise_and(0x000F000F000F000F)
		c = b.bitwise_or(b.shl_wrap(6)).bitwise_and(0x0303030303030303)
		c.bitwise_or(c.shl_wrap(3)).bitwise_and(0x1111111111111111)
	}

	add_outline_ranks : List(U64), List(F64), List(U64) -> List(U64)
	add_outline_ranks = |keys, values, order| {
		n = values.len()
		bucket = n.to_f64() / 8192
		var $prior = 0.F64
		var $rank = 0.U64
		var $out = keys
		for i in 0..<n {
			id = order.get(i) ?? crash "missing group order"
			x = values.get(id) ?? crash "missing coordinate"
			if i == 0 or x != $prior {
				$rank = RouteInternals.spread_bits((i.to_f64() / bucket).to_u64_wrap().min(8191))
				$prior = x
			}
			# The order permutes 0..<n and keys has exactly n entries.
			$out = $out.set(id, ($out.get(id) ?? 0).shl_wrap(1).bitwise_or($rank)) ?? []
		}
		$out
	}

	# If no group spans the next eight starts, this order alone
	# already keeps all but a bounded number of groups apart.
	separated : List(Route.Group), List(U64), List(F64), Bool -> Bool
	separated = |groups, order, starts, horizontal| {
		var $i = 8.U64
		while $i < order.len() {
			at = order.get($i - 8) ?? crash "missing start"
			r = (groups.get(at) ?? crash "missing group").rect
			extent = if (horizontal) r.width else r.height
			next = order.get($i) ?? crash "missing later start"
			if (starts.get(at) ?? crash "missing start") + extent >= (starts.get(next) ?? crash "missing later start") {
				return False
			}
			$i = $i + 1
		}
		True
	}

	# Keep an outside-in chain intact. Allow one break so that two
	# chains share only the subtrees that straddle the break.
	nested_runs : List(Route.Group) -> Bool
	nested_runs = |groups| {
		var $previous = (groups.first() ?? crash "missing group").rect
		var $split = False
		for g in groups {
			r = g.rect
			if r.x < $previous.x or r.y < $previous.y or r.x + r.width > $previous.x + $previous.width or r.y + r.height > $previous.y + $previous.height {
				if $split {
					return False
				}
				$split = True
			}
			$previous = r
		}
		True
	}

	outline_order : List(Route.Group) -> List(U64)
	outline_order = |groups| {
		if RouteInternals.nested_runs(groups) {
			return groups.map_with_index(|_, i| i)
		}
		left = groups.map(|g| g.rect.x)
		across = RouteSort.by_value(left)
		if RouteInternals.separated(groups, across, left, True) {
			return across
		}
		top = groups.map(|g| g.rect.y)
		down = RouteSort.by_value(top)
		if RouteInternals.separated(groups, down, top, False) {
			return down
		}
		# Centers alone can interleave tall rectangles on either side
		# of a route or concentric rectangles of different sizes.
		# Cluster by all four boundaries. Ties share the earliest rank,
		# and the stable sort uses the input index for equal keys.
		right = groups.map(|g| g.rect.x + g.rect.width)
		bottom = groups.map(|g| g.rect.y + g.rect.height)
		min_x = RouteInternals.add_outline_ranks(List.repeat(0, groups.len()), left, across)
		max_x = RouteInternals.add_outline_ranks(min_x, right, RouteSort.by_value(right))
		min_y = RouteInternals.add_outline_ranks(max_x, top, down)
		max_y = RouteInternals.add_outline_ranks(min_y, bottom, RouteSort.by_value(bottom))
		RouteSort.by_value(max_y.map(|key| key.to_f64()))
	}

	# The outer rectangle bounds a set of groups. A route cannot
	# cross any of their outlines if it misses this rectangle or
	# stays strictly inside their intersection. Swapping each pair
	# of bounds lets the same range builder compute intersections.
	Outlines : { ids : List(U64), boxes : List(Bounds), outer : List(Bounds), inner : List(Bounds) }
	outline_index : List(Route.Group), U64 -> Outlines
	outline_index = |groups, edges| {
		if groups.len() <= 8 or edges < 2 {
			return { ids: [], boxes: [], outer: [], inner: [] }
		}
		ids = RouteInternals.outline_order(groups)
		boxes = ids.map(
			|i| {
				r = (groups.get(i) ?? crash "missing group").rect
				{ min_x: r.x, min_y: r.y, max_x: r.x + r.width, max_y: r.y + r.height }
			},
		)
		inner = RouteIndex.ranges_for(boxes.map(|b| { min_x: b.max_x, min_y: b.max_y, max_x: b.min_x, max_y: b.min_y }))
		{ ids, boxes, outer: RouteIndex.ranges_for(boxes), inner }
	}

	# In heap order, climb past right children to reach the next sibling.
	after_subtree : U64 -> U64
	after_subtree = |at| {
		var $next = at
		while $next % 2 == 1 {
			$next = $next // 2
		}
		if $next == 0 {
			0
		} else {
			$next + 1
		}
	}

	# A segment misses every padded group in a subtree if it misses
	# their union bound. If either end of the view lies strictly inside
	# their common interior, the view skips every group in the subtree.
	# Expand the bounds in the same order as group_bounds. Subtracting
	# the gap from a query point instead can round differently.
	group_blocked : Outlines, U64, F64, Geom.Point, Geom.Point, Geom.Point, Geom.Point, (U64 -> Bool) -> Bool
	group_blocked = |index, offset, gap, start, finish, a, b, skip| {
		n = index.ids.len()
		var $at = 1.U64
		while $at != 0 {
			box = RouteIndex.bound_at(index.boxes, index.outer, $at)
			padded = { min_x: box.min_x - gap, max_x: box.max_x + gap, min_y: box.min_y - gap, max_y: box.max_y + gap }
			var $descend = False
			if RouteIndex.segment_hits(a, b, padded) {
				if $at < n {
					inner = index.inner.get($at) ?? crash "missing intersection"
					inside = |p| p.x > inner.max_x - gap and p.x < inner.min_x + gap and p.y > inner.max_y - gap and p.y < inner.min_y + gap
					$descend = !inside(start) and !inside(finish)
				} else if !skip(offset + (index.ids.get($at - n) ?? crash "missing group id")) {
					return True
				}
			}
			$at = if $descend {
				$at * 2
			} else {
				RouteInternals.after_subtree($at)
			}
		}
		False
	}

	crossing_groups : Outlines, Bounds -> List(U64)
	crossing_groups = |index, area| {
		n = index.ids.len()
		var $matches = []
		var $at = 1.U64
		while $at != 0 {
			box = RouteIndex.bound_at(index.boxes, index.outer, $at)
			var $descend = False
			if RouteIndex.overlaps(box, area) {
				if $at < n {
					inside = index.inner.get($at) ?? crash "missing intersection"
					if !(area.min_x > inside.max_x and area.min_y > inside.max_y and area.max_x < inside.min_x and area.max_y < inside.min_y) {
						$descend = True
					}
				} else if !(area.min_x > box.min_x and area.min_y > box.min_y and area.max_x < box.max_x and area.max_y < box.max_y) {
					# A leaf can also contain the entire route.
					$matches = $matches.append(index.ids.get($at - n) ?? crash "missing group id")
				}
			}
			$at = if $descend {
				$at * 2
			} else {
				RouteInternals.after_subtree($at)
			}
		}
		matches = $matches
		if matches.len() < 2 {
			return matches
		}
		id = |i| matches.get(i) ?? crash "missing candidate"
		RouteSort.by(matches.len(), |i, j| id(i) < id(j)).map(id)
	}

	route_crossings = |route, groups, index| {
		points = RouteInternals.route_points(route)
		if points.len() < 2 or groups.is_empty() {
			return []
		}
		visit = |acc, group_index| {
			group = groups.get(group_index) ?? crash "missing group"
			start = acc.len()
			points.fold_with_index(
				acc,
				|found, a, i| match points.get(i + 1) {
					Ok(b) => RouteInternals.segment_crossings(a, b, group.rect).fold(
						found,
						|crossings, point| if crossings.drop_first(start).any(|crossing| crossing.point == point) {
							crossings
						} else {
							crossings.append(RouteInternals.crossing_at(group_index, group.rect, point))
						},
					)
					Err(_) => found
				},
			)
		}
		if index.ids.is_empty() {
			groups.fold_with_index([], |acc, _, i| visit(acc, i))
		} else {
			p = points.first() ?? crash "nonempty route"
			area = points.fold(RouteIndex.segment_extent(p, p), |acc, pt| RouteIndex.enclose(acc, RouteIndex.segment_extent(pt, pt)))
			RouteInternals.crossing_groups(index, area).fold([], visit)
		}
	}

	proper_crossing = |a, b, c, d| if a.x == b.x and c.y == d.y {
		c.x.min(d.x) < a.x and a.x < c.x.max(d.x) and a.y.min(b.y) < c.y and c.y < a.y.max(b.y)
	} else if a.y == b.y and c.x == d.x {
		a.x.min(b.x) < c.x and c.x < a.x.max(b.x) and c.y.min(d.y) < a.y and a.y < c.y.max(d.y)
	} else {
		False
	}

	shared_length = |a, b, c, d| if a.y == b.y and c.y == d.y and a.y == c.y {
		(a.x.max(b.x).min(c.x.max(d.x)) - a.x.min(b.x).max(c.x.min(d.x))).max(0)
	} else if a.x == b.x and c.x == d.x and a.x == c.x {
		(a.y.max(b.y).min(c.y.max(d.y)) - a.y.min(b.y).max(c.y.min(d.y))).max(0)
	} else {
		0
	}

	stats_better = |a, b| if a.crossings < b.crossings {
		True
	} else if a.crossings > b.crossings {
		False
	} else if a.shared < b.shared {
		True
	} else if a.shared > b.shared {
		False
	} else if a.bends < b.bends {
		True
	} else if a.bends > b.bends {
		False
	} else {
		a.length < b.length
	}

	no_edge : U64
	no_edge = U64.highest

	endpoint_index = |endpoint| match endpoint {
		From => 0.U64
		To => 1.U64
	}

	## For each slot, the position of the first item that `slot_of` assigns to
	## it, or `no_edge`. Items assigned to no slot below `slots` are skipped.
	first_in_slot : U64, List(a), (a -> U64) -> List(U64)
	first_in_slot = |slots, items, slot_of| {
		var $first = List.repeat(RouteInternals.no_edge, slots)
		var $position = 0
		for item in items {
			slot = slot_of(item)
			if slot < slots and ($first.get(slot) ?? 0) == RouteInternals.no_edge {
				$first = $first.set(slot, $position) ?? []
			}
			$position = $position + 1
		}
		$first
	}

	## Item positions grouped by slot, each group in item order: slot `s` owns
	## `entries[offsets[s]..offsets[s + 1]]`.
	slot_lists : U64, List(a), (a -> U64) -> { offsets : List(U64), entries : List(U64) }
	slot_lists = |slots, items, slot_of| {
		item_slots = items.map(slot_of)
		var $counts = List.repeat(0, slots + 1)
		for slot in item_slots {
			if slot < slots {
				$counts = $counts.set(slot, ($counts.get(slot) ?? 0) + 1) ?? []
			}
		}
		var $offsets = List.with_capacity(slots + 1)
		var $total = 0
		for slot in 0..<(slots + 1) {
			$offsets = $offsets.append($total)
			$total = $total + ($counts.get(slot) ?? 0)
		}
		offsets = $offsets
		var $cursor = offsets
		var $entries = List.repeat(0, $total)
		var $position = 0
		for slot in item_slots {
			if slot < slots {
				at = $cursor.get(slot) ?? 0
				$entries = $entries.set(at, $position) ?? []
				$cursor = $cursor.set(slot, at + 1) ?? []
			}
			$position = $position + 1
		}
		{ offsets, entries: $entries }
	}

	## True for each item when an earlier item has the same key.
	repeated : U64, (U64, U64 -> Bool), (U64, U64 -> Bool) -> List(Bool)
	repeated = |count, key_before, same_key| RoutePorts.ranks(count, key_before, same_key, |a, b| a < b).map(|entry| entry.rank > 0)

	## Every edge end's selected attachment, from the first attachment and
	## boundary rule that apply to it.
	terminals : Route.Input -> { from : List(Terminal), to : List(Terminal) }
	terminals = |input| {
		edge_count = input.graph.edges.len()
		node_count = input.graph.nodes.len()
		rules = RouteInternals.first_in_slot(
			edge_count * 2,
			input.attachments,
			|rule| if rule.edge < edge_count {
				rule.edge * 2 + RouteInternals.endpoint_index(rule.endpoint)
			} else {
				RouteInternals.no_edge
			},
		)
		outlines = RouteInternals.first_in_slot(node_count, input.boundaries, |rule| rule.node)
		attachment_at = |slot| match input.attachments.get(rules.get(slot) ?? RouteInternals.no_edge) {
			Ok(rule) => rule.attachment
			Err(_) => Automatic
		}
		outline_of = |node| match input.boundaries.get(outlines.get(node) ?? RouteInternals.no_edge) {
			Ok(rule) => rule.outline
			Err(_) => Rectangle
		}
		{
			from: input.graph.edges.map_with_index(|edge, i| RouteInternals.terminal_for(From, edge, input, attachment_at(i * 2), outline_of(edge.from))),
			to: input.graph.edges.map_with_index(|edge, i| RouteInternals.terminal_for(To, edge, input, attachment_at(i * 2 + 1), outline_of(edge.to))),
		}
	}

	# A valid node belongs to its innermost group and that group's
	# ancestors. The subtree intervals also work for interleaved siblings.
	contains_node : GroupIndex, U64, U64 -> Bool
	contains_node = |index, group, node| {
		member = index.members.get(node) ?? RouteInternals.no_edge
		RouteInternals.contains_group(index, group, member)
	}

	contains_group : GroupIndex, U64, U64 -> Bool
	contains_group = |index, group, member| {
		first = index.starts.get(group) ?? crash "unknown group"
		start = index.starts.get(member) ?? RouteInternals.no_edge
		start >= first and start < first + (index.sizes.get(group) ?? 0)
	}

	# Visit only boundaries actually crossed, stopping at the
	# first common ancestor. Parent indices strictly decrease.
	exited_groups : List(Route.Group), GroupIndex, U64, U64 -> List(U64)
	exited_groups = |groups, index, node, other| {
		var $at = index.members.get(node) ?? RouteInternals.no_edge
		var $path = []
		while $at < groups.len() and !RouteInternals.contains_node(index, $at, other) {
			$path = $path.append($at)
			$at = match (groups.get($at) ?? crash "missing group").parent {
				Root => RouteInternals.no_edge
				Parent(p) => p
			}
		}
		$path
	}

	# Port selection and routing use the same guide at each end. A loop,
	# waypoint or boundary crossing takes precedence in route_one. Validation
	# guarantees each guide belongs to one edge and each index is in range.
	guide_table : Route.Input, GroupIndex -> List(List(Geom.Point))
	guide_table = |input, ancestry| {
		if !input.guides.any(|rule| !rule.points.is_empty()) {
			return []
		}
		var $table = List.repeat([], input.graph.edges.len())
		for rule in input.guides {
			edge = input.graph.edges.get(rule.edge) ?? crash "missing guided edge"
			if edge.from != edge.to and ancestry.members.get(edge.from) == ancestry.members.get(edge.to) {
				$table = $table.set(rule.edge, rule.points) ?? []
			}
		}
		for rule in input.waypoints {
			if !rule.points.is_empty() {
				$table = $table.set(rule.edge, []) ?? []
			}
		}
		$table
	}

	normal_distance = |a, b, side| match side {
		Top | Bottom => (a.y - b.y).abs()
		Left | Right => (a.x - b.x).abs()
	}

	## Flexible node attachments become fixed ones. The ends on one node side
	## are spread evenly along it in order of the nearest guide, or the
	## opposite end if unguided. A guide can also select an automatic side.
	## On those sides, compare directions to keep an outer bypass outside
	## its nearer neighbours. When destinations line up, turn toward
	## the nearer ones first. Edge order resolves remaining ties. An edge
	## that is alone on two facing sides whose spans overlap gets one shared
	## coordinate at both ends, so it is drawn as a straight line.
	resolve_node_attachments : Route.Input, List(List(Geom.Point)), { from : List(Terminal), to : List(Terminal) } -> List(Route.AttachmentRule)
	resolve_node_attachments = |input, guides, selected| {
		edge_count = input.graph.edges.len()
		rules = RouteInternals.first_in_slot(
			edge_count * 2,
			input.attachments,
			|rule| if rule.edge < edge_count {
				rule.edge * 2 + RouteInternals.endpoint_index(rule.endpoint)
			} else {
				RouteInternals.no_edge
			},
		)
		nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
		var $uses = List.with_capacity(edge_count * 2)
		var $aimed = List.repeat(False, if (guides.is_empty()) 0 else input.graph.nodes.len() * 4)
		for use_index in 0..<(edge_count * 2) {
			edge_index = use_index // 2
			edge = input.graph.edges.get(edge_index) ?? crash "missing edge"
			leaving = use_index % 2 == 0
			(node, other, base) = if leaving {
				(edge.from, edge.to, selected.from.get(edge_index) ?? nowhere)
			} else {
				(edge.to, edge.from, selected.to.get(edge_index) ?? nowhere)
			}
			far = input.positions.get(other) ?? nowhere.point
			points = guides.get(edge_index) ?? []
			guide = if leaving {
				points.first()
			} else points.last()
			toward = guide ?? far
			center = input.positions.get(node) ?? nowhere.point
			side = match guide {
				Ok(point) if point != center => {
					attachment = match input.attachments.get(rules.get(use_index) ?? RouteInternals.no_edge) {
						Ok(rule) => rule.attachment
						Err(_) => Automatic
					}
					if attachment == Automatic {
						dx = point.x - center.x
						dy = point.y - center.y
						facing = if dx.abs() >= dy.abs() {
							if (dx < 0) Left else Right
						} else if (dy < 0) Top else Bottom
						$aimed = $aimed.set(node * 4 + RouteInternals.side_index(facing), True) ?? []
						facing
					} else base.side
				}
				_ => base.side
			}
			slot = node * 4 + RouteInternals.side_index(side)
			$uses = $uses.append({ node, side, slot, toward })
		}
		uses = $uses
		aimed = $aimed
		nothing = { node: 0, side: Top, slot: 0, toward: nowhere.point }
		at = |i| uses.get(i) ?? nothing
		along = uses.map(
			|use| {
				if aimed.get(use.slot) ?? False {
					center = input.positions.get(use.node) ?? nowhere.point
					dx = Geom.saturate(use.toward.x - center.x)
					dy = Geom.saturate(use.toward.y - center.y)
					# Compare slopes without dividing by a vanishing normal.
					# A side selected by the guide has the larger component.
					d = dx.abs().max(dy.abs())
					if d == 0 {
						0
					} else RouteInternals.coordinate_on({ x: dx / d, y: dy / d }, use.side)
				} else RouteInternals.coordinate_on(use.toward, use.side)
			},
		)
		key = |i| along.get(i) ?? 0
		# When the far ends line up, the shorter path needs the port
		# closest to them. Mirror the order across the node center.
		tie = |a, b| {
			p = at(a)
			q = at(b)
			if p.toward == q.toward or (aimed.get(p.slot) ?? False) {
				return a < b
			}
			center = input.positions.get(p.node) ?? nowhere.point
			origin = RouteInternals.coordinate_on(center, p.side)
			da = RouteInternals.normal_distance(center, p.toward, p.side)
			db = RouteInternals.normal_distance(center, q.toward, p.side)
			if da == db or key(a) == origin {
				a < b
			} else if key(a) < origin {
				da < db
			} else {
				da > db
			}
		}
		places = RoutePorts.endpoint_ranks(
			uses.len(),
			|a, b| (at(a)).slot < (at(b)).slot,
			|a, b| (at(a)).slot == (at(b)).slot,
			|a, b| key(a) < key(b) or (key(a) == key(b) and tie(a, b)),
		)
		flexible = |use_index| match input.attachments.get(rules.get(use_index) ?? RouteInternals.no_edge) {
			Ok(found) => match found.attachment {
				Fixed(_) => False
				_ => True
			}
			Err(_) => True
		}
		alone = |use_index| (places.get(use_index) ?? { rank: 0, count: 2 }).count == 1 and flexible(use_index)

		## The span of a node side along its own axis.
		span = |node, side| {
			center = input.positions.get(node) ?? { x: 0, y: 0 }
			size = input.graph.nodes.get(node) ?? { width: 0, height: 0 }
			match side {
				Top | Bottom => { lo: center.x - size.width / 2, length: size.width }
				Left | Right => { lo: center.y - size.height / 2, length: size.height }
			}
		}
		when_facing = |p, q| {
			pc = input.positions.get(p.node) ?? { x: 0, y: 0 }
			qc = input.positions.get(q.node) ?? { x: 0, y: 0 }
			match (p.side, q.side) {
				(Bottom, Top) => qc.y > pc.y
				(Top, Bottom) => qc.y < pc.y
				(Right, Left) => qc.x > pc.x
				(Left, Right) => qc.x < pc.x
				_ => False
			}
		}

		## Both ends' offsets when the edge can be straight.
		straight = |use_index| {
			partner = if use_index % 2 == 0 {
				use_index + 1
			} else {
				use_index - 1
			}
			mine = at(use_index)
			theirs = at(partner)
			facing = when_facing(mine, theirs)
			if mine.node != theirs.node and facing and alone(use_index) and alone(partner) {
				a = span(mine.node, mine.side)
				b = span(theirs.node, theirs.side)
				lo = a.lo.max(b.lo)
				hi = (a.lo + a.length).min(b.lo + b.length)
				if hi > lo and a.length > 0 {
					Ok(((lo + hi) / 2 - a.lo) / a.length)
				} else {
					Err(NotStraight)
				}
			} else {
				Err(NotStraight)
			}
		}
		uses.map_with_index(
			|use, use_index| {
				rule = match input.attachments.get(rules.get(use_index) ?? RouteInternals.no_edge) {
					Ok(found) => found.attachment
					Err(_) => Automatic
				}
				place = places.get(use_index) ?? { rank: 0, count: 1 }
				offset = match rule {
					Fixed(payload) => payload.offset
					_ => match straight(use_index) {
						Ok(aligned) => aligned
						Err(_) => (place.rank + 1).to_f64() / (place.count + 1).to_f64()
					}
				}
				endpoint = if use_index % 2 == 0 {
					From
				} else {
					To
				}
				{ edge: use_index // 2, endpoint, attachment: Fixed({ side: use.side, offset }) }
			},
		)
	}

	## Resolve each crossing once. Keep portals in traversal order
	## and spread flexible crossings along the same side in port order.
	resolve_portals : Route.Input, Route.Settings, GroupIndex, { from : List(Terminal), to : List(Terminal) } -> List(List(Portal))
	resolve_portals = |input, settings, ancestry, selected| {
		if input.groups.is_empty() {
			return List.repeat([], input.graph.edges.len())
		}
		# Rules for earlier edges may still occupy a slot. Check the
		# edge as well as the group to reuse the table without clearing it.
		var $authored = List.repeat(RouteInternals.no_edge, input.groups.len())
		by_edge = RouteInternals.slot_lists(input.graph.edges.len(), input.group_attachments, |rule| rule.edge)
		var $uses = []
		for edge_index in 0..<input.graph.edges.len() {
			edge = input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
			for slot in (by_edge.offsets.get(edge_index) ?? 0)..<(by_edge.offsets.get(edge_index + 1) ?? 0) {
				i = by_edge.entries.get(slot) ?? crash "missing rule index"
				rule = input.group_attachments.get(i) ?? crash "missing group rule"
				$authored = $authored.set(rule.group, i) ?? []
			}
			out = RouteInternals.exited_groups(input.groups, ancestry, edge.from, edge.to)
			inside = RouteInternals.exited_groups(input.groups, ancestry, edge.to, edge.from)
			for group in out.concat(inside.rev()) {
				rule = match input.group_attachments.get($authored.get(group) ?? RouteInternals.no_edge) {
					Ok(given) if given.edge == edge_index => given
					_ => { edge: edge_index, group, attachment: Automatic }
				}
				toward = input.positions.get(edge.to) ?? { x: 0, y: 0 }
				side = RouteInternals.portal_side(rule, toward, input)
				key = RouteInternals.edge_order_key(edge, side, input)
				$uses = $uses.append({ edge: edge_index, role: group, group, side, primary: key.primary, secondary: key.secondary, authored: rule.attachment })
			}
		}
		uses = $uses
		nothing = { edge: 0, role: 0, group: 0, side: Top, primary: 0, secondary: 0, authored: Automatic }
		at = |i| uses.get(i) ?? nothing
		places = RoutePorts.ranks(
			uses.len(),
			|a, b| (at(a)).group < (at(b)).group or ((at(a)).group == (at(b)).group and RouteInternals.side_index((at(a)).side) < RouteInternals.side_index((at(b)).side)),
			|a, b| (at(a)).group == (at(b)).group and (at(a)).side == (at(b)).side,
			|a, b| RouteInternals.port_order(at(a), at(b)) == Before,
		)
		edges = input.graph.edges
		groups = input.groups
		resolve = |use, place| {
			edge = edges.get(use.edge) ?? crash "missing crossing edge"
			group = use.group
			leaving = RouteInternals.contains_node(ancestry, group, edge.from)
			rect = (groups.get(group) ?? crash "missing crossed group").rect
			(start, length) = match use.side {
				Top | Bottom => (rect.x, rect.width)
				Left | Right => (rect.y, rect.height)
			}
			# A lone crossing can line up with the enclosed port. Keep
			# the coordinate itself. Reconstructing it from a rounded
			# offset can introduce two extra turns just inside the group.
			match use.authored {
				On(side) if place.count == 1 and length > 0 => {
					inside = if (leaving) selected.from else selected.to
					port = inside.get(use.edge) ?? crash "missing inner port"
					along = RouteInternals.coordinate_on(port.point, side) - start
					if port.side == side and along >= settings.edge_gap and along <= length - settings.edge_gap {
						point = match side {
							Top => { x: port.point.x, y: rect.y }
							Bottom => { x: port.point.x, y: rect.y + rect.height }
							Left => { x: rect.x, y: port.point.y }
							Right => { x: rect.x + rect.width, y: port.point.y }
						}
						return { group, point, outward: port.outward, side, offset: along / length, leaving }
					}
				}
				_ => {}
			}
			offset = match use.authored {
				Fixed(payload) => payload.offset
				_ => RouteInternals.flex_offset_at(place.count, place.rank, length, settings.edge_gap)
			}
			center = Geom.point(rect.x + rect.width / 2, rect.y + rect.height / 2)
			size = { width: rect.width, height: rect.height }
			{ point, side, outward } = RouteInternals.fixed_point(center, size, use.side, offset, Rectangle)
			actual = if (length == 0) 0 else (RouteInternals.coordinate_on(point, side) - start) / length
			{ group, point, outward, side, offset: actual, leaving }
		}
		# Uses were appended by edge, from the source group out to
		# the common ancestor, then down to the target group.
		var $by_edge = List.with_capacity(edges.len())
		var $next = 0.U64
		for edge in 0..<edges.len() {
			var $portals = []
			while $next < uses.len() {
				use = uses.get($next) ?? crash "missing crossing"
				if use.edge != edge {
					break
				}
				place = places.get($next) ?? crash "missing crossing rank"
				$portals = $portals.append(resolve(use, place))
				$next = $next + 1
			}
			$by_edge = $by_edge.append($portals)
		}
		$by_edge
	}

	## For every edge end, its place among the ends that share its exact
	## attachment point, ordered by their opposite endpoints.
	endpoint_fan_table : Route.Input, { from : List(Terminal), to : List(Terminal) } -> List(Fans)
	endpoint_fan_table = |input, selected| {
		nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
		uses = List.repeat(0, input.graph.edges.len() * 2).map_with_index(
			|_, use_index| {
				edge_index = use_index // 2
				role = use_index % 2
				edge = input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
				selected_end = if role == 0 {
					selected.from.get(edge_index) ?? nowhere
				} else {
					selected.to.get(edge_index) ?? nowhere
				}
				key = RouteInternals.edge_order_key(edge, selected_end.side, input)
				{
					edge: edge_index,
					role,
					node: if role == 0 {
						edge.from
					} else {
						edge.to
					},
					point: selected_end.point,
					side: RouteInternals.side_index(selected_end.side),
					primary: key.primary,
					secondary: key.secondary,
				}
			},
		)
		nothing = { edge: 0, role: 0, node: 0, point: { x: 0, y: 0 }, side: 0, primary: 0, secondary: 0 }
		at = |i| uses.get(i) ?? nothing
		group_before = |a, b| {
			ua = at(a)
			ub = at(b)
			if ua.node != ub.node {
				ua.node < ub.node
			} else if ua.side != ub.side {
				ua.side < ub.side
			} else if ua.role != ub.role {
				ua.role < ub.role
			} else if ua.point.x != ub.point.x {
				ua.point.x < ub.point.x
			} else {
				ua.point.y < ub.point.y
			}
		}
		same_group = |a, b| {
			ua = at(a)
			ub = at(b)
			ua.node == ub.node and ua.side == ub.side and ua.role == ub.role and ua.point == ub.point
		}
		places = RoutePorts.endpoint_ranks(uses.len(), group_before, same_group, |a, b| RouteInternals.port_order(at(a), at(b)) == Before)
		input.graph.edges.map_with_index(|_, i| { from: places.get(i * 2) ?? { rank: 0, count: 1 }, to: places.get(i * 2 + 1) ?? { rank: 0, count: 1 } })
	}

	# A sparse grid can keep groups and nodes together. A missing
	# grid means too many cells were covered to store it compactly.
	crowded : RouteIndex.Boxes -> Bool
	crowded = |index| {
		var $previous = 0.U64
		for end in index.offsets {
			if end - $previous > 16 {
				return True
			}
			$previous = end
		}
		index.offsets.is_empty()
	}

	## Everything routing reads about the resolved input, computed once.
	context : Route.Input, Route.Settings, GroupIndex -> Context
	context = |input, settings, ancestry| RouteInternals.context_with_guides(input, settings, ancestry, RouteInternals.guide_table(input, ancestry))

	context_with_guides : Route.Input, Route.Settings, GroupIndex, List(List(Geom.Point)) -> Context
	context_with_guides = |input, settings, ancestry, guides| {
		selected = RouteInternals.terminals(input)
		node_boxes = RouteInternals.node_bounds(input, settings)
		group_boxes = RouteInternals.group_bounds(input, settings)
		obstacles = RouteIndex.boxes(node_boxes.concat(group_boxes))
		# The outline tree handles group visibility separately, so overlapping
		# groups cannot crowd the node grid. Keep the combined index for
		# searches, whose coordinate order depends on its cells.
		edge_count = input.graph.edges.len()
		outlines = RouteInternals.outline_index(input.groups, edge_count + input.shared_ends.len())
		visibility = if outlines.ids.is_empty() or !RouteInternals.crowded(obstacles) {
			obstacles
		} else {
			RouteIndex.boxes(node_boxes)
		}
		waypoint_rules = RouteInternals.first_in_slot(edge_count, input.waypoints, |rule| rule.edge)
		{
			input,
			settings,
			tracks: [],
			from_terminals: selected.from,
			to_terminals: selected.to,
			ancestry,
			waypoints: waypoint_rules.map(
				|position| match input.waypoints.get(position) {
					Ok(rule) => rule.points
					Err(_) => []
				},
			),
			guides,
			portals: RouteInternals.resolve_portals(input, settings, ancestry, selected),
			crosses_boundary: input.graph.edges.map(|edge| ancestry.members.get(edge.from) != ancestry.members.get(edge.to)),
			node_boxes,
			group_boxes,
			obstacles,
			visibility,
			outlines,
			mode: RouteIndex.strategy(node_boxes, input.positions, input.graph.edges),
		}
	}

	## Whether `group` contains either end of an edge between `from` and `to`.
	owns_end = |ancestry, group, from, to| RouteInternals.contains_node(ancestry, group, from) or RouteInternals.contains_node(ancestry, group, to)

	## The obstacles one edge must avoid: every node box except, when
	## `endpoints` is false, its own two, and every group box that contains
	## neither end (by membership or by position). Box ids below the node count are nodes; the rest groups.
	skips : Context, View -> (U64 -> Bool)
	skips = |ctx, view| {
		# This predicate runs inside the obstacle traversal. Capture only
		# the two tables it reads, leaving the rest of the context outside.
		groups = ctx.group_boxes
		ancestry = ctx.ancestry
		node_count = ctx.node_boxes.len()
		from_center = ctx.input.positions.get(view.from) ?? { x: 0, y: 0 }
		to_center = ctx.input.positions.get(view.to) ?? { x: 0, y: 0 }
		inside = |point, box| point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y
		|id| if id < node_count {
			!view.endpoints and (id == view.from or id == view.to)
		} else {
			box = groups.get(id - node_count) ?? { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
			match view.leg {
				# A group that holds an end, by membership or merely by
				# position, cannot be avoided by this edge.
				Whole => RouteInternals.owns_end(ancestry, id - node_count, view.from, view.to) or inside(from_center, box) or inside(to_center, box)
				# Between group portals only the groups holding this leg's own
				# ends may be crossed, so a route never re-enters a group it
				# has left.
				Between(start, finish) => inside(start, box) or inside(finish, box)
			}
		}
	}

	## The same obstacles as an ordered list: other nodes in node order, the
	## kept groups, then (with `endpoints`) the edge's own nodes.
	view_boxes : Context, View -> List(Bounds)
	view_boxes = |ctx, view| {
		node_count = ctx.node_boxes.len()
		nothing = { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
		var $boxes = List.with_capacity(node_count + ctx.group_boxes.len())
		for node in 0..<node_count {
			if node != view.from and node != view.to {
				$boxes = $boxes.append(ctx.node_boxes.get(node) ?? nothing)
			}
		}
		for group in 0..<ctx.group_boxes.len() {
			if !RouteInternals.owns_end(ctx.ancestry, group, view.from, view.to) {
				$boxes = $boxes.append(ctx.group_boxes.get(group) ?? nothing)
			}
		}
		if view.endpoints {
			low = view.from.min(view.to)
			high = view.from.max(view.to)
			$boxes = $boxes.append(ctx.node_boxes.get(low) ?? nothing)
			if high != low {
				$boxes = $boxes.append(ctx.node_boxes.get(high) ?? nothing)
			}
		}
		$boxes
	}

	segment_blocked : Context, View, Geom.Point, Geom.Point, (U64 -> Bool) -> Bool
	segment_blocked = |ctx, view, a, b, skip| {
		if RouteIndex.segment_blocked(ctx.visibility, a, b, skip) {
			return True
		}
		if ctx.visibility.boxes.len() == ctx.obstacles.boxes.len() {
			return False
		}
		(start, finish) = match view.leg {
			Whole => (ctx.input.positions.get(view.from) ?? crash "missing start", ctx.input.positions.get(view.to) ?? crash "missing finish")
			Between(p, q) => (p, q)
		}
		gap = ctx.settings.obstacle_gap
		offset = ctx.node_boxes.len()
		RouteInternals.group_blocked(ctx.outlines, offset, gap, start, finish, a, b, skip)
	}

	## Whether every segment of `points` is axis-aligned and clear of the
	## view's obstacles.
	view_visible : Context, View, List(Geom.Point) -> Bool
	view_visible = |ctx, view, points| {
		skip = RouteInternals.skips(ctx, view)
		points.fold_with_index(
			True,
			|clear, a, i| match points.get(i + 1) {
				Ok(b) => clear and (a.x == b.x or a.y == b.y) and !RouteInternals.segment_blocked(ctx, view, a, b, skip)
				Err(_) => clear
			},
		)
	}

	## Whether every segment of `points` stays clear of every node box other
	## than the edge's own two.
	clear_path : Context, List(Geom.Point), U64, U64 -> Bool
	clear_path = |ctx, points, from, to| {
		obstacle_index = ctx.visibility
		node_count = ctx.node_boxes.len()
		skip = |id| id >= node_count or id == from or id == to
		points.fold_with_index(
			True,
			|ok, a, i| match points.get(i + 1) {
				Ok(b) => ok and !RouteIndex.segment_blocked(obstacle_index, a, b, skip)
				Err(_) => ok
			},
		)
	}

	# Reuse the heap of subtree bounds already built for visibility.
	# If the query covers too many boxes, a scan in the required order
	# is cheaper than collecting and sorting every candidate.
	sparse_matches : List(Bounds), List(Bounds), (Bounds -> Bool) -> [Found(List(U64)), Dense]
	sparse_matches = |boxes, ranges, accepts| {
		n = boxes.len()
		limit = (n // 8).max(16)
		var $at = 1.U64
		var $matches = []
		while $at != 0 {
			matched = accepts(RouteIndex.bound_at(boxes, ranges, $at))
			if matched and $at < n {
				$at = $at * 2
			} else {
				if matched {
					if $matches.len() >= limit {
						return Dense
					}
					$matches = $matches.append($at - n)
				}
				$at = RouteInternals.after_subtree($at)
			}
		}
		Found($matches)
	}

	# A portal leg stays inside each rectangle containing both ends.
	# Keep the source order for the inset calculations, even on ties.
	enclosing_groups : Outlines, List(Route.Group), Geom.Point, Geom.Point -> List(Geom.Rect)
	enclosing_groups = |index, groups, p, q| {
		holds = |box| p.x >= box.min_x and p.x <= box.max_x and p.y >= box.min_y and p.y <= box.max_y and q.x >= box.min_x and q.x <= box.max_x and q.y >= box.min_y and q.y <= box.max_y
		if !index.ids.is_empty() {
			match RouteInternals.sparse_matches(index.boxes, index.outer, holds) {
				Found(candidates) => {
					ids = candidates.map(|slot| index.ids.get(slot) ?? crash "missing group id")
					rect = |id| (groups.get(id) ?? crash "missing group").rect
					if ids.len() < 2 {
						return ids.map(rect)
					}
					id_at = |i| ids.get(i) ?? crash "missing group index"
					return RouteSort.by(ids.len(), |a, b| id_at(a) < id_at(b)).map(|i| rect(id_at(i)))
				}
				Dense => {}
			}
		}
		var $found = []
		for g in groups {
			r = g.rect
			if holds({ min_x: r.x, min_y: r.y, max_x: r.x + r.width, max_y: r.y + r.height }) {
				$found = $found.append(r)
			}
		}
		$found
	}

	# Search coordinates break ties by first appearance. Refining
	# a crowded grid must preserve the original cell and box order.
	search_boxes : RouteIndex.Boxes, Bounds -> List(U64)
	search_boxes = |index, window| {
		found = RouteIndex.boxes_meeting(index, window)
		grid = index.grid
		if found.len() < 2 or (grid.columns == index.lookup.columns and grid.rows == index.lookup.rows) {
			return found
		}
		RouteInternals.search_order(index, window, found)
	}

	search_order : RouteIndex.Boxes, Bounds, List(U64) -> List(U64)
	search_order = |index, window, found| {
		grid = index.grid
		x = RouteIndex.column_of(grid, window.min_x)
		y = RouteIndex.row_of(grid, window.min_y)
		cells = found.map(
			|id| {
				b = index.boxes.get(id) ?? crash "missing obstacle"
				y.max(RouteIndex.row_of(grid, b.min_y)) * grid.columns + x.max(RouteIndex.column_of(grid, b.min_x))
			},
		)
		cell = |i| cells.get(i) ?? crash "missing obstacle cell"
		id = |i| found.get(i) ?? crash "missing obstacle index"
		RouteSort.by(found.len(), |a, b| cell(a) < cell(b) or (cell(a) == cell(b) and id(a) < id(b))).map(id)
	}

	# If long groups crowd the grid, use the node index and the
	# spatial order of group outlines. A traversal in input order
	# could still visit every box for shuffled rows. Restore the
	# original grid's order before choosing the search coordinates.
	window_boxes : Context, Bounds -> List(U64)
	window_boxes = |ctx, window| {
		index = ctx.obstacles
		outlines = ctx.outlines
		if !index.offsets.is_empty() or outlines.ids.is_empty() or !(window.min_x <= window.max_x and window.min_y <= window.max_y) {
			return RouteInternals.search_boxes(index, window)
		}
		gap = ctx.settings.obstacle_gap
		meets = |b| b.min_x - gap <= window.max_x and window.min_x <= b.max_x + gap and b.min_y - gap <= window.max_y and window.min_y <= b.max_y + gap
		match RouteInternals.sparse_matches(outlines.boxes, outlines.outer, meets) {
			Dense => RouteIndex.boxes_meeting(index, window)
			Found(slots) => {
				nodes = RouteIndex.boxes_meeting(ctx.visibility, window)
				offset = ctx.node_boxes.len()
				if slots.len() + nodes.len() > (index.boxes.len() // 8).max(16) {
					return RouteIndex.boxes_meeting(index, window)
				}
				ids = slots.map(|slot| offset + (outlines.ids.get(slot) ?? crash "missing group id"))
				RouteInternals.search_order(index, window, nodes.concat(ids))
			}
		}
	}

	# Test a centered detour before collecting and ordering every
	# obstacle and shared segment. The slots between the first and
	# last cells include every matching obstacle. Extra cells and
	# repeated slots only raise the bound on the expansion count.
	indexed_detour : RouteIndex.Boxes, (U64 -> Bool), Geom.Point, Geom.Point, F64, Prior, Bounds, U64 -> List(Geom.Point)
	indexed_detour = |index, skip, start, finish, bend, prior, window, budget| {
		if index.offsets.is_empty() or (start.x != finish.x and start.y != finish.y) or !(window.min_x <= window.max_x and window.min_y <= window.max_y) {
			return []
		}
		grid = index.lookup
		first_cell = RouteIndex.row_of(grid, window.min_y) * grid.columns + RouteIndex.column_of(grid, window.min_x)
		last_cell = RouteIndex.row_of(grid, window.max_y) * grid.columns + RouteIndex.column_of(grid, window.max_x)
		first = index.offsets.get(first_cell) ?? crash "missing first cell"
		end = index.offsets.get(last_cell + 1) ?? crash "missing grid sentinel"
		if first == end {
			return []
		}
		id_at = |i| index.entries.get(first + i) ?? crash "missing obstacle slot"
		box_at = |i| index.boxes.get(id_at(i)) ?? crash "missing obstacle"
		inside = |point, box| point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y
		kept = |i, box| RouteIndex.overlaps(box, window) and !skip(id_at(i)) and !inside(start, box) and !inside(finish, box)
		path = RouteGrid.detour_in(start, finish, end - first, box_at, kept, bend, [], window, budget)
		if path.is_empty() {
			return []
		}
		# The first turn and the finish are opposite corners. If no
		# track touches this rectangle, sharing cannot raise the cost
		# of the winning path. Other paths can only cost more or tie.
		turn = path.get(1) ?? crash "missing detour corner"
		band = RouteIndex.segment_extent(turn, finish)
		if RouteIndex.any_meeting(prior.segments, { query: band, excluded: prior.excluded, crossings_only: False }, |_| True) {
			[]
		} else path
	}

	# Account for the last nonzero segment between a port and the
	# search window. A sideways fan can turn after leaving the node.
	leg_axis : Geom.Point, Geom.Point -> [Free, Horizontal, Vertical]
	leg_axis = |a, b| if a.x != b.x {
		Horizontal
	} else if a.y != b.y {
		Vertical
	} else Free

	Search : { start : Geom.Point, finish : Geom.Point, ends : RouteGrid.Ends, scope : [Local, Widen] }

	# The grid ignores a box containing an endpoint. For a node,
	# distinguish its actual extent from its requested margin.
	# Clip only faces between the endpoint and the node. Both
	# endpoints can lie in different margins of the same box.
	search_box : Context, { id : U64, start : Geom.Point, finish : Geom.Point } -> Bounds
	search_box = |ctx, { id, start, finish }| {
		box = ctx.obstacles.boxes.get(id) ?? crash "missing search obstacle"
		inside = |p| box.min_x < p.x and p.x < box.max_x and box.min_y < p.y and p.y < box.max_y
		if id >= ctx.node_boxes.len() or !(inside(start) or inside(finish)) {
			return box
		}
		center = ctx.input.positions.get(id) ?? crash "missing node position"
		size = ctx.input.graph.nodes.get(id) ?? crash "missing node size"
		clip = |b, p| if inside(p) {
			{
				min_x: if (p.x <= center.x - size.width / 2) b.min_x.max(p.x) else b.min_x,
				max_x: if (p.x >= center.x + size.width / 2) b.max_x.min(p.x) else b.max_x,
				min_y: if (p.y <= center.y - size.height / 2) b.min_y.max(p.y) else b.min_y,
				max_y: if (p.y >= center.y + size.height / 2) b.max_y.min(p.y) else b.max_y,
			}
		} else b
		clip(clip(box, start), finish)
	}

	## Find a clear orthogonal path near the two ends, or return an empty
	## list, together with the area inspected. Try a wider window and
	## then the whole drawing. Each attempt has its own expansion limit.
	search_path : Context, View, Prior, Search -> { points : List(Geom.Point), window : Bounds }
	search_path = |ctx, view, prior, { start, finish, ends, scope }| {
		skip = RouteInternals.skips(ctx, view)
		span = (finish.x - start.x).abs().max((finish.y - start.y).abs())
		# A long leg can cross a narrow corridor. Cap only the extra
		# padding from its length, so distant obstacles do not supply
		# grid lines for every local move. The final window still spans
		# the drawing when the local searches cannot find a path.
		reach = ctx.settings.obstacle_gap * 4 + 48 + (span / 8).min(1024)
		# Between group portals, a leg whose ends both lie in a group stays in it.
		enclosing = match view.leg {
			Whole => []
			Between(p, q) => RouteInternals.enclosing_groups(ctx.outlines, ctx.input.groups, p, q)
		}
		attempt = |margin, budget| {
			open = { min_x: start.x.min(finish.x) - margin, min_y: start.y.min(finish.y) - margin, max_x: start.x.max(finish.x) + margin, max_y: start.y.max(finish.y) + margin }
			inset : F64
			inset = 0.5
			window = enclosing.fold(
				open,
				|w, rect| {
					# Keep off the outline itself, which would count as crossing it.
					dx = inset.min(rect.width / 4)
					dy = inset.min(rect.height / 4)
					{ min_x: w.min_x.max(rect.x + dx), min_y: w.min_y.max(rect.y + dy), max_x: w.max_x.min(rect.x + rect.width - dx), max_y: w.max_y.min(rect.y + rect.height - dy) }
				},
			)
			nothing = { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
			detour = RouteInternals.indexed_detour(ctx.obstacles, skip, start, finish, ctx.settings.bend_penalty, prior, window, budget)
			if !detour.is_empty() and RouteInternals.view_visible(ctx, view, detour) {
				return { points: detour, window }
			}
			boxes = RouteInternals.window_boxes(ctx, window).keep_if(|id| !skip(id)).map(|id| RouteInternals.search_box(ctx, { id, start, finish }))
			shared = RouteIndex.segments_meeting(prior.segments, window, prior.excluded).map(|id| prior.segments.touch.get(id) ?? nothing)
			{ points: RouteGrid.between({ start, finish, boxes, bend_penalty: ctx.settings.bend_penalty, shared_penalty: ctx.settings.shared_path_penalty, shared, limits: window, budget, ends }), window }
		}
		near = attempt(reach, 4000)
		if !near.points.is_empty() or scope == Local {
			near
		} else {
			wider = attempt(reach * 4, 16000)
			if !wider.points.is_empty() {
				wider
			} else {
				extent = ctx.obstacles.grid
				whole = (extent.cell_width * extent.columns.to_f64()).max(extent.cell_height * extent.rows.to_f64()) + span + reach
				# On a small drawing the whole drawing can fit inside
				# the wider window. Retain dependencies from both.
				last = attempt(whole, 60000)
				{ ..last, window: RouteIndex.enclose(wider.window, last.window) }
			}
		}
	}

	# The direct candidates all start and end with the same two legs.
	# Count contacts on those legs once. Keep them in the sum in path
	# order so fractional penalties still give the same tie breaks.
	EndHits : { horizontal : Bool, first : U64, second : U64, penultimate : U64, last : U64, direct_hits : [Scan, Cached(RouteIndex.DirectHits)] }

	hits : Geom.Point, Geom.Point, Prior, Route.Settings -> U64
	hits = |a, b, prior, settings| if settings.shared_path_penalty == 0 {
		0
	} else {
		RouteIndex.touching(prior.segments, a, b, prior.excluded)
	}

	## Length plus bend and shared-segment penalties of a candidate path.
	path_cost : List(Geom.Point), Prior, Route.Settings, [None, Ends(EndHits)] -> F64
	path_cost = |points, prior, settings, cached| points.fold_with_index(
		0,
		|cost, a, i| match points.get(i + 1) {
			Ok(b) => {
				length = (b.x - a.x).abs() + (b.y - a.y).abs()
				bend = if i == 0 {
					0
				} else {
					p = points.get(i - 1) ?? a
					# The common legs include zero-length fan steps.
					# Count them along the port normal in either orientation.
					straight = match cached {
						Ends(h) if h.horizontal => (p.y == a.y) == (a.y == b.y)
						_ => (p.x == a.x) == (a.x == b.x)
					}
					if straight {
						0
					} else {
						settings.bend_penalty
					}
				}
				shared = match cached {
					Ends(h) if i == 0 => h.first
					Ends(h) if i == 1 => h.second
					Ends(h) if i + 3 == points.len() => h.penultimate
					Ends(h) if i + 2 == points.len() => h.last
					# Between the two common legs at either end, the channel
					# takes three steps and an elbow takes two.
					Ends(h) => match h.direct_hits {
						Scan => RouteInternals.hits(a, b, prior, settings)
						Cached(counts) if points.len() == 8 => match i {
							2 => counts.enter
							3 => counts.middle
							_ => counts.leave
						}
						Cached(counts) if i == 2 => if (a.x == b.x) counts.from_x else counts.from_y
						Cached(counts) => if (a.x == b.x) counts.to_x else counts.to_y
					}
					None => RouteInternals.hits(a, b, prior, settings)
				}
				cost + length + bend + shared.to_f64() * settings.shared_path_penalty
			}
			Err(_) => cost
		},
	)

	route_leg : Context, View, Geom.Point, Geom.Point, Prior -> List(Geom.Point)
	route_leg = |ctx, view, start, finish, prior| match RouteInternals.plan_leg(ctx, view, start, finish, prior) {
		Elbow(turn) => [start, turn, finish]
		Detour(found) => found.points
	}

	# Each elbow fits the rectangle between the stops. A detour may
	# also depend on tracks anywhere in the windows it searched.
	plan_leg : Context, View, Geom.Point, Geom.Point, Prior -> [Elbow(Geom.Point), Detour({ points : List(Geom.Point), window : Bounds })]
	plan_leg = |ctx, view, start, finish, prior| {
		settings = ctx.settings
		hv = { x: finish.x, y: start.y }
		vh = { x: start.x, y: finish.y }
		skip = RouteInternals.skips(ctx, view)
		clear = |turn| !RouteInternals.segment_blocked(ctx, view, start, turn, skip) and !RouteInternals.segment_blocked(ctx, view, turn, finish, skip)
		# On a straight leg the two elbows trace the same segment.
		# A blocked endpoint already blocks that segment.
		aligned = start.x == finish.x or start.y == finish.y
		hv_clear = if aligned {
			!RouteInternals.segment_blocked(ctx, view, start, finish, skip)
		} else clear(hv)
		vh_clear = if (aligned) hv_clear else clear(vh)
		if hv_clear and vh_clear {
			# Keep path_cost's addition order, even with fractional penalties.
			# A zero-length leg can touch tracks. Like path_cost, treat it
			# as vertical when deciding whether to charge for a bend.
			dx = (finish.x - start.x).abs()
			dy = (finish.y - start.y).abs()
			penalty = settings.shared_path_penalty
			bend = if start.x == finish.x {
				0
			} else {
				settings.bend_penalty
			}
			cost = |first, second, a, b| first + a.to_f64() * penalty + second + bend + b.to_f64() * penalty
			total = |turn, first, second| cost(first, second, RouteInternals.hits(start, turn, prior, settings), RouteInternals.hits(turn, finish, prior, settings))
			if aligned {
				# Both choices traverse the same track, but the zero-length
				# piece and the addition order still determine ties.
				along = RouteInternals.hits(start, finish, prior, settings)
				at_start = RouteInternals.hits(start, start, prior, settings)
				at_finish = RouteInternals.hits(finish, finish, prior, settings)
				horizontal = if start.x == finish.x {
					cost(dx, dy, at_start, along) <= cost(dy, dx, along, at_finish)
				} else {
					cost(dx, dy, along, at_finish) <= cost(dy, dx, at_start, along)
				}
				return Elbow(if (horizontal) hv else vh)
			}
			counts = if penalty != 0 {
				RouteIndex.direct_hits(prior.segments, { from: start, to: finish, excluded: prior.excluded })
			} else {
				Scan
			}
			horizontal = match counts {
				Cached(h) => cost(dx, dy, h.from_y, h.to_x) <= cost(dy, dx, h.from_x, h.to_y)
				Scan => total(hv, dx, dy) <= total(vh, dy, dx)
			}
			if horizontal {
				Elbow(hv)
			} else {
				Elbow(vh)
			}
		} else if hv_clear {
			Elbow(hv)
		} else if vh_clear {
			Elbow(vh)
		} else {
			searched = RouteInternals.search_path(ctx, view, prior, { start, finish, ends: RouteGrid.free, scope: Widen })
			if searched.points.is_empty() {
				# Keep the direct elbow when the search finds no clear path.
				return Detour({ ..searched, points: [start, hv, finish] })
			}
			Detour(searched)
		}
	}

	guided_path_valid = |ctx, points, edge, a, b| {
		orthogonal = points.fold_with_index(
			True,
			|ok, point, i| match points.get(i + 1) {
				Ok(next) => ok and point != next and (point.x == next.x or point.y == next.y)
				Err(_) => ok
			},
		)
		from_next = points.get(1) ?? a.point
		to_previous = if points.len() < 2 {
			b.point
		} else {
			points.get(points.len() - 2) ?? b.point
		}
		leaves_from = (from_next.x - a.point.x) * a.outward.x + (from_next.y - a.point.y) * a.outward.y > 0
		enters_to = (to_previous.x - b.point.x) * b.outward.x + (to_previous.y - b.point.y) * b.outward.y > 0
		orthogonal and leaves_from and enters_to and RouteInternals.simple_path(points) and RouteInternals.clear_path(ctx, points, edge.from, edge.to)
	}

	terminal_path_valid = |ctx, points, edge, a, b| {
		input = ctx.input
		settings = ctx.settings
		from_escape = RouteInternals.escape_point(a, edge.from, input, settings.obstacle_gap)
		to_escape = RouteInternals.escape_point(b, edge.to, input, settings.obstacle_gap)
		from_next = points.get(1) ?? a.point
		to_previous = if points.len() < 2 {
			b.point
		} else {
			points.get(points.len() - 2) ?? b.point
		}
		from_required = (from_escape.x - a.point.x).abs() + (from_escape.y - a.point.y).abs()
		to_required = (to_escape.x - b.point.x).abs() + (to_escape.y - b.point.y).abs()
		from_advance = (from_next.x - a.point.x) * a.outward.x + (from_next.y - a.point.y) * a.outward.y
		to_advance = (to_previous.x - b.point.x) * b.outward.x + (to_previous.y - b.point.y) * b.outward.y
		from_straight = (a.outward.x == 0 and from_next.x == a.point.x) or (a.outward.y == 0 and from_next.y == a.point.y)
		to_straight = (b.outward.x == 0 and to_previous.x == b.point.x) or (b.outward.y == 0 and to_previous.y == b.point.y)
		orthogonal = points.fold_with_index(
			True,
			|ok, point, i| match points.get(i + 1) {
				Ok(next) => ok and (point.x == next.x or point.y == next.y)
				Err(_) => ok
			},
		)
		nothing = { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
		incident = [ctx.node_boxes.get(edge.from) ?? nothing, ctx.node_boxes.get(edge.to) ?? nothing]
		body_clear = points.fold_with_index(
			True,
			|ok, point, i| match points.get(i + 1) {
				Ok(next) if i > 0 and i + 2 < points.len() => ok and incident.all(|box| RouteInternals.segment_hits(point, next, box) == False)
				_ => ok
			},
		)
		# Lane moves and jog removal can extend the first or last
		# segment. Their interior checks stop at the adjacent bends.
		# Check the part of each stem beyond its required escape.
		view = { from: edge.from, to: edge.to, endpoints: True, leg: Whole }
		skip = RouteInternals.skips(ctx, view)
		points.first() == Ok(a.point) and points.last() == Ok(b.point) and orthogonal and from_straight and to_straight and from_advance >= from_required and to_advance >= to_required and body_clear and RouteInternals.simple_path(points)
			and (from_next == from_escape or !RouteInternals.segment_blocked(ctx, view, from_escape, from_next, skip))
			and (to_previous == to_escape or !RouteInternals.segment_blocked(ctx, view, to_escape, to_previous, skip))
	}

	route_through = |ctx, view, start, finish, waypoints, prior| {
		var $points = List.with_capacity(2 * waypoints.len() + 3).append(start)
		var $window = RouteIndex.segment_extent(start, finish)
		var $current = start
		for i in 0..=waypoints.len() {
			stop = waypoints.get(i) ?? finish
			match RouteInternals.plan_leg(ctx, view, $current, stop, prior) {
				Elbow(turn) => {
					$window = RouteIndex.enclose($window, RouteIndex.segment_extent($current, stop))
					$points = $points.append(turn).append(stop)
				}
				Detour(found) => {
					$window = RouteIndex.enclose($window, found.window)
					$points = $points.concat(found.points.drop_first(1))
				}
			}
			$current = stop
		}
		{ points: $points, window: $window }
	}

	port_loop : Terminal, Geom.Point, Geom.Point, F64 -> List(Geom.Point)
	port_loop = |port, stem, outer, delta| {
		shift = |p| { x: p.x - port.outward.y * delta, y: p.y + port.outward.x * delta }
		path = [port.point, outer, shift(outer), shift(stem), stem]
		if stem == port.point {
			path
		} else {
			path.append(port.point)
		}
	}

	# A direct route can depend only on the segments inside a known
	# rectangle. A search depends on every window it inspected.
	Choice : { route : Geom.Route, region : [All, Local(Bounds), Search(Bounds), NoPath] }

	untracked : Geom.Route -> Choice
	untracked = |route| { route, region: All }

	route_one : Context, U64, { from : U64, to : U64 }, Rank, Fans, Prior, Bool, [Initial, Refine(Geom.Route)] -> Choice
	route_one = |ctx, index, edge, parallel, endpoint_fan, prior, use_guides, previous| {
		input = ctx.input
		settings = ctx.settings
		nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
		a = ctx.from_terminals.get(index) ?? nowhere
		b = ctx.to_terminals.get(index) ?? nowhere
		portals = ctx.portals.get(index) ?? []
		waypoints = ctx.waypoints.get(index) ?? []
		guides = if use_guides {
			ctx.guides.get(index) ?? []
		} else {
			[]
		}
		body = { from: edge.from, to: edge.to, endpoints: True, leg: Whole }
		if edge.from == edge.to and waypoints.is_empty() {
			# A rectangular exterior loop; bound ports still determine its first and last point.
			d = settings.obstacle_gap + settings.edge_gap * (parallel.rank + 1).to_f64()
			base_ap = RouteInternals.escape_point(a, edge.from, input, settings.obstacle_gap)
			base_bp = RouteInternals.escape_point(b, edge.to, input, settings.obstacle_gap)
			if a.point == b.point and a.side == b.side {
				# Both ends must travel along the same normal. Close a rectangle
				# outside the escape point, trying both sides of that shared stem.
				loop_on = |stem, width, delta| {
					outer = { x: stem.x + a.outward.x * width, y: stem.y + a.outward.y * width }
					RouteInternals.port_loop(a, stem, outer, delta)
				}
				# Include the stem in the clearance check. If a neighbour blocks
				# the full loop, try successively smaller loops at the escape.
				view = { ..body, endpoints: False }
				var $width = d.max(1)
				# Alternate sides and nest further loops around the earlier
				# ones. The larger loop turns back closer to the attachment.
				extension = settings.edge_gap / (parallel.rank + 1).to_f64()
				for attempt in 0..<16 {
					stem = if attempt == 0 {
						{ x: base_ap.x + a.outward.x * extension, y: base_ap.y + a.outward.y * extension }
					} else {
						base_ap
					}
					delta = if parallel.rank % 2 == 0 {
						$width
					} else {
						0 - $width
					}
					first = loop_on(stem, $width, delta)
					if RouteInternals.view_visible(ctx, view, first) {
						return RouteInternals.untracked(Polyline(first))
					}
					second = loop_on(stem, $width, 0 - delta)
					if RouteInternals.view_visible(ctx, view, second) {
						return RouteInternals.untracked(Polyline(second))
					}
					$width = $width / 2
				}
				return RouteInternals.untracked(Polyline(loop_on(base_ap, $width, $width)))
			}
			# A free lane can lie beyond another node. Check the two
			# extensions before routing between them, so a search cannot
			# start inside an obstacle or on the far side of one.
			skip = RouteInternals.skips(ctx, body)
			extension = settings.edge_gap * (parallel.rank + 1).to_f64()
			extend = |base, outward| {
				tip = { x: base.x + outward.x * extension, y: base.y + outward.y * extension }
				if RouteInternals.segment_blocked(ctx, body, base, tip, skip) {
					base
				} else {
					tip
				}
			}
			ap = extend(base_ap, a.outward)
			bp = extend(base_bp, b.outward)
			node = input.graph.nodes.get(edge.from) ?? { width: 0, height: 0 }
			center = input.positions.get(edge.from) ?? a.point
			above = center.y - node.height / 2 - d - settings.edge_gap
			below = center.y + node.height / 2 + d + settings.edge_gap
			# Going through one shared exterior lane keeps every segment
			# axis-aligned even when both unbound endpoints coincide. The lane
			# runs above the node unless only the one below is clear.
			loop = |lane| [a.point, ap, { x: ap.x, y: lane }, { x: bp.x, y: lane }, bp, b.point]
			clear = |path| RouteInternals.view_visible(ctx, body, path.drop_first(1).drop_last(1))
			chosen = if clear(loop(above)) {
				loop(above)
			} else if clear(loop(below)) {
				loop(below)
			} else {
				# Find a way round the node and its neighbours.
				ends = { entry: RouteInternals.leg_axis(a.point, ap), exit: RouteInternals.leg_axis(bp, b.point) }
				searched = RouteInternals.search_path(ctx, body, prior, { start: ap, finish: bp, ends, scope: Widen }).points
				if searched.is_empty() {
					loop(above)
				} else {
					[a.point].concat(searched).append(b.point)
				}
			}
			RouteInternals.untracked(Polyline(RouteInternals.simplify(chosen)))
		} else if portals.is_empty() and !waypoints.is_empty() {
			ap = RouteInternals.escape_point(a, edge.from, input, settings.obstacle_gap)
			bp = RouteInternals.escape_point(b, edge.to, input, settings.obstacle_gap)
			# A turn on the port normal would otherwise retrace the entire
			# outward leg. Use the requested point as the far corner.
			if edge.from == edge.to and a.point == b.point and a.side == b.side {
				match waypoints {
					[turn] => {
						dx = turn.x - ap.x
						dy = turn.y - ap.y
						if dx * a.outward.y == dy * a.outward.x and dx * a.outward.x + dy * a.outward.y > 0 {
							width = (settings.obstacle_gap + settings.edge_gap).max(1)
							for delta in [width, 0 - width] {
								path = RouteInternals.port_loop(a, ap, turn, delta)
								if RouteInternals.view_visible(ctx, { ..body, endpoints: False }, path) {
									return RouteInternals.untracked(Polyline(path))
								}
							}
						}
					}
					_ => {}
				}
			}
			af = RouteInternals.fan_point(ap, a, endpoint_fan.from, settings.edge_gap)
			bf = RouteInternals.fan_point(bp, b, endpoint_fan.to, settings.edge_gap)
			through = RouteInternals.route_through(ctx, body, af, bf, waypoints, prior)
			{ route: Polyline(RouteInternals.simplify_preserving([a.point, ap, af].concat(through.points.drop_first(1)).concat([bf, bp, b.point]), waypoints)), region: Search(through.window) }
		} else if portals.is_empty() and !guides.is_empty() {
			ap = RouteInternals.escape_point(a, edge.from, input, settings.obstacle_gap)
			bp = RouteInternals.escape_point(b, edge.to, input, settings.obstacle_gap)
			af = RouteInternals.fan_point(ap, a, endpoint_fan.from, settings.edge_gap)
			bf = RouteInternals.fan_point(bp, b, endpoint_fan.to, settings.edge_gap)
			through = RouteInternals.route_through(ctx, body, af, bf, guides, prior)
			candidate = RouteInternals.simplify([a.point, ap, af].concat(through.points.drop_first(1)).concat([bf, bp, b.point]))
			if RouteInternals.guided_path_valid(ctx, candidate, edge, a, b) and RouteInternals.terminal_path_valid(ctx, candidate, edge, a, b) {
				{ route: Polyline(candidate), region: Search(through.window) }
			} else {
				RouteInternals.route_one(ctx, index, edge, parallel, endpoint_fan, prior, False, previous)
			}
		} else if portals.is_empty() {
			match ctx.tracks.get(index) {
				Ok(Track(route)) => return RouteInternals.untracked(route)
				_ => {}
			}
			ap = RouteInternals.escape_point(a, edge.from, input, settings.obstacle_gap)
			bp = RouteInternals.escape_point(b, edge.to, input, settings.obstacle_gap)
			af = RouteInternals.fan_point(ap, a, endpoint_fan.from, settings.edge_gap)
			bf = RouteInternals.fan_point(bp, b, endpoint_fan.to, settings.edge_gap)
			# With identical x coordinates both elbow choices only
			# repeat an endpoint and there is no Z candidate. Compare
			# bits so either elbow keeps the same sign on zero.
			if af.x.to_bits() == bf.x.to_bits() and RouteInternals.view_visible(ctx, body, [ap, af, bf, bp]) {
				return RouteInternals.untracked(Polyline(RouteInternals.simplify([a.point, ap, af, bf, bp, b.point])))
			}
			hv = [a.point, ap, af, { x: bf.x, y: af.y }, bf, bp, b.point]
			vh = [a.point, ap, af, { x: af.x, y: bf.y }, bf, bp, b.point]
			# A large fan needs room to split into lanes. Forcing a
			# midpoint here can put the whole bundle on one track,
			# even when zero spacing hides the sideways fan step.
			z = if a.outward.x != 0 and (endpoint_fan.from.count > 4 or endpoint_fan.to.count > 4) {
				[]
			} else {
				RouteInternals.channel_path(a, b, ap, af, bf, bp)
			}
			horizontal = !z.is_empty() and a.outward.x != 0
			# Check the common fan steps only once. A zero-length step
			# lies on the adjacent segment, which is checked below.
			skip = RouteInternals.skips(ctx, body)
			common_clear = (ap == af or !RouteInternals.segment_blocked(ctx, body, ap, af, skip)) and (bp == bf or !RouteInternals.segment_blocked(ctx, body, bf, bp, skip))
			clear = |candidate| common_clear and RouteInternals.view_visible(ctx, body, candidate.drop_first(2).drop_last(2))
			# Candidates in order of preference; a later one must be strictly
			# cheaper to replace an earlier one.
			paths = if (z.is_empty()) [hv, vh] else [z, hv, vh]
			candidates = paths.keep_if(clear)
			chosen = match candidates.first() {
				Ok(only) if candidates.len() == 1 => only
				Ok(first) => {
					direct_hits = if settings.shared_path_penalty != 0 and af.x != bf.x and af.y != bf.y {
						RouteIndex.channel_hits(prior.segments, { from: af, to: bf, excluded: prior.excluded }, horizontal)
					} else {
						Scan
					}
					cached = Ends({
						horizontal,
						direct_hits,
						first: RouteInternals.hits(a.point, ap, prior, settings),
						second: RouteInternals.hits(ap, af, prior, settings),
						penultimate: RouteInternals.hits(bf, bp, prior, settings),
						last: RouteInternals.hits(bp, b.point, prior, settings),
					})
					candidates.drop_first(1).fold(
						{ path: first, cost: RouteInternals.path_cost(first, prior, settings, cached) },
						|best, candidate| {
							cost = RouteInternals.path_cost(candidate, prior, settings, cached)
							if cost < best.cost {
								{ path: candidate, cost }
							} else {
								best
							}
						},
					).path
				}
				Err(_) => {
					# Only widen the search when we still need a clear route.
					# A failed local improvement must not replace a clear detour
					# with the unchecked elbow used as a last resort.
					scope = match previous {
						Refine(old) if RouteInternals.view_visible(ctx, { ..body, endpoints: False }, RouteInternals.route_points(old)) => Local
						_ => Widen
					}
					ends = {
						entry: RouteInternals.leg_axis(if (ap == af) a.point else ap, af),
						exit: RouteInternals.leg_axis(bf, if (bp == bf) b.point else bp),
					}
					attempt = RouteInternals.search_path(ctx, body, prior, { start: af, finish: bf, ends, scope })
					blocked = attempt.points.is_empty() or (ctx.input.groups.is_empty() and !RouteInternals.view_visible(ctx, body, attempt.points))
					route = if attempt.points.is_empty() {
						match previous {
							Refine(old) => old
							Initial => Polyline(RouteInternals.simplify(hv))
						}
					} else {
						Polyline(RouteInternals.simplify([a.point, ap, af].concat(attempt.points.drop_first(1)).concat([bf, bp, b.point])))
					}
					# A failed guide can depend on segments beyond
					# the windows visited by the fallback search.
					return match previous {
						Refine(old) if blocked => RouteInternals.untracked(old)
						Initial if blocked => { route, region: NoPath }
						Refine(_) if use_guides => { route, region: Search(attempt.window) }
						_ => RouteInternals.untracked(route)
					}
				}
			}
			route = Polyline(RouteInternals.simplify(chosen))
			if !use_guides {
				# Falling back after trying a guide also depends on the
				# segments encountered on the way to the guide.
				RouteInternals.untracked(route)
			} else {
				# Any retained direct candidate and every alternative use
				# only these legs. Their visibility depends on fixed boxes.
				corners = RouteIndex.segment_extent(af, bf)
				middle = (af.y + bf.y) / 2
				channel = { ..corners, min_y: corners.min_y.min(middle), max_y: corners.max_y.max(middle) }
				ends = RouteIndex.enclose(RouteIndex.segment_extent(a.point, b.point), RouteIndex.segment_extent(ap, bp))
				area = RouteIndex.enclose(ends, channel)
				{ route, region: Local(area) }
			}
		} else {
			ap = RouteInternals.escape_point(a, edge.from, input, settings.obstacle_gap)
			bp = RouteInternals.escape_point(b, edge.to, input, settings.obstacle_gap)
			# A sideways fan step could leave the group the route must cross
			# through its portal, so a route with portals starts at its escape.
			af = ap
			bf = bp
			through = portals.fold(
				{ points: [a.point, ap, af], current: af },
				|state, portal| {
					stops = RouteInternals.portal_stops(portal, settings.obstacle_gap, input)
					leg = RouteInternals.route_leg(ctx, { ..body, leg: Between(state.current, stops.approach) }, state.current, stops.approach, prior)
					{ points: state.points.concat(leg.drop_first(1)).concat([portal.point, stops.departure]), current: stops.departure }
				},
			)
			last_leg = RouteInternals.route_leg(ctx, { ..body, leg: Between(through.current, bf) }, through.current, bf, prior)
			RouteInternals.untracked(Polyline(RouteInternals.simplify_preserving(through.points.concat(last_leg.drop_first(1)).concat([bp, b.point]), portals.map(|portal| portal.point))))
		}
	}

	## A label box around `p`, grown by `gap` on every side.
	label_reach : Geom.Point, F64, F64, F64 -> Bounds
	label_reach = |p, width, height, gap| { min_x: p.x - width / 2 - gap, min_y: p.y - height / 2 - gap, max_x: p.x + width / 2 + gap, max_y: p.y + height / 2 + gap }

	## Whether a label at `p` keeps clear of every node, every label placed
	## before it, and every route other than its own.
	label_clear = |p, label, gap, placed, placed_index, nodes, routes| {
		reach = RouteInternals.label_reach(p, label.width, label.height, gap)
		nothing = { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
		nodes_clear = RouteIndex.boxes_meeting(nodes, reach).all(|id| RouteInternals.overlaps_box(p, label.width, label.height, nodes.boxes.get(id) ?? nothing, gap) == False)
		labels_clear = RouteIndex.segments_meeting(placed_index, reach, RouteInternals.no_edge).all(
			|id| {
				old = placed.get(placed_index.owners.get(id) ?? 0) ?? { point: p, width: 0, height: 0 }
				RouteInternals.overlaps_box(p, label.width, label.height, { min_x: old.point.x - old.width / 2, min_y: old.point.y - old.height / 2, max_x: old.point.x + old.width / 2, max_y: old.point.y + old.height / 2 }, gap) == False
			},
		)
		routes_clear = RouteIndex.segments_meeting(routes, reach, label.edge).all(
			|id| RouteInternals.segment_hits(routes.starts.get(id) ?? p, routes.ends.get(id) ?? p, { min_x: p.x - label.width / 2 - gap, min_y: p.y - label.height / 2 - gap, max_x: p.x + label.width / 2 + gap, max_y: p.y + label.height / 2 + gap }) == False,
		)
		nodes_clear and labels_clear and routes_clear
	}

	shared_geometry : Context, Route.SharedEndRule, Prior -> { junction : Geom.Point, trunk : Geom.Route, branches : List(Geom.Route) }
	shared_geometry = |ctx, rule, prior| {
		input = ctx.input
		settings = ctx.settings
		nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
		first_index = rule.edges.first() ?? 0
		first_edge = input.graph.edges.get(first_index) ?? { from: 0, to: 0 }
		common_node = match rule.endpoint {
			From => first_edge.from
			To => first_edge.to
		}
		common_center = input.positions.get(common_node) ?? { x: 0, y: 0 }
		common_size = input.graph.nodes.get(common_node) ?? { width: 0, height: 0 }
		opposite_centers = rule.edges.map(
			|edge_index| {
				edge = input.graph.edges.get(edge_index) ?? first_edge
				node = match rule.endpoint {
					From => edge.to
					To => edge.from
				}
				input.positions.get(node) ?? common_center
			},
		)
		count = opposite_centers.len().to_f64()
		centroid = opposite_centers.fold({ x: 0, y: 0 }, |sum, point| { x: sum.x + point.x / count, y: sum.y + point.y / count })
		automatic_side = if (centroid.x - common_center.x).abs() >= (centroid.y - common_center.y).abs() {
			if centroid.x < common_center.x {
				Left
			} else {
				Right
			}
		} else if centroid.y < common_center.y {
			Top
		} else {
			Bottom
		}
		common_outline = RouteInternals.boundary_outline(common_node, input.boundaries)
		common_terminal = match rule.attachment {
			Automatic => RouteInternals.fixed_point(common_center, common_size, automatic_side, 0.5, common_outline)
			On(side) => RouteInternals.fixed_point(common_center, common_size, side, 0.5, common_outline)
			Fixed(payload) => RouteInternals.fixed_point(common_center, common_size, payload.side, payload.offset, common_outline)
		}
		clearance = settings.obstacle_gap + settings.edge_gap
		junction = if common_terminal.outward.x != 0 {
			desired = (common_terminal.point.x + centroid.x) / 2
			{
				x: if common_terminal.outward.x > 0 {
					desired.max(common_terminal.point.x + clearance)
				} else {
					desired.min(common_terminal.point.x - clearance)
				},
				y: common_terminal.point.y,
			}
		} else {
			desired = (common_terminal.point.y + centroid.y) / 2
			{
				x: common_terminal.point.x,
				y: if common_terminal.outward.y > 0 {
					desired.max(common_terminal.point.y + clearance)
				} else {
					desired.min(common_terminal.point.y - clearance)
				},
			}
		}
		common_ancestor = |group| RouteInternals.contains_node(ctx.ancestry, group, common_node)
		common_portals = (ctx.portals.get(first_index) ?? []).keep_if(|portal| common_ancestor(portal.group))
		ordered_common = match rule.endpoint {
			From => RouteInternals.reverse_portals(common_portals)
			To => common_portals
		}
		trunk_view = { from: first_edge.from, to: first_edge.to, endpoints: False, leg: Whole }
		trunk_forward = ordered_common.fold(
			{ points: [junction], current: junction },
			|state, portal| {
				stops = RouteInternals.portal_stops(portal, settings.obstacle_gap, input)
				leg = RouteInternals.route_leg(ctx, { ..trunk_view, leg: Between(state.current, stops.approach) }, state.current, stops.approach, prior)
				{ points: state.points.concat(leg.drop_first(1)).concat([portal.point, stops.departure]), current: stops.departure }
			},
		)
		approach = { x: common_terminal.point.x + common_terminal.outward.x * settings.obstacle_gap, y: common_terminal.point.y + common_terminal.outward.y * settings.obstacle_gap }
		last = RouteInternals.route_leg(ctx, { ..trunk_view, leg: Between(trunk_forward.current, approach) }, trunk_forward.current, approach, prior)
		trunk_points = RouteInternals.simplify_preserving(trunk_forward.points.concat(last.drop_first(1)).append(common_terminal.point), ordered_common.map(|portal| portal.point))
		# At zero clearance keep a one-unit stem so the first segment
		# still leaves the port perpendicular to its side.
		branch_gap = if (settings.obstacle_gap == 0) 1 else settings.obstacle_gap
		branches = rule.edges.map(
			|edge_index| {
				edge = input.graph.edges.get(edge_index) ?? first_edge
				(node, selected) = match rule.endpoint {
					From => (edge.to, ctx.to_terminals.get(edge_index) ?? nowhere)
					To => (edge.from, ctx.from_terminals.get(edge_index) ?? nowhere)
				}
				# Start the search outside the branch node. Starting at the
				# port lets an elbow run along the face of its own box.
				escape = RouteInternals.escape_point(selected, node, input, branch_gap)
				forward_portals = (ctx.portals.get(edge_index) ?? []).keep_if(|portal| common_ancestor(portal.group) == False)
				portals = match rule.endpoint {
					From => RouteInternals.reverse_portals(forward_portals)
					To => forward_portals
				}
				# Keep the end boxes as obstacles beyond the escape. Otherwise
				# a port facing away can turn straight back through its node.
				branch_view = { from: edge.from, to: edge.to, endpoints: True, leg: Whole }
				through = portals.fold(
					{ points: [selected.point, escape], current: escape },
					|state, portal| {
						stops = RouteInternals.portal_stops(portal, settings.obstacle_gap, input)
						leg = RouteInternals.route_leg(ctx, { ..branch_view, leg: Between(state.current, stops.approach) }, state.current, stops.approach, prior)
						{ points: state.points.concat(leg.drop_first(1)).concat([portal.point, stops.departure]), current: stops.departure }
					},
				)
				final = RouteInternals.route_leg(ctx, { ..branch_view, leg: Between(through.current, junction) }, through.current, junction, prior)
				points = RouteInternals.simplify_preserving(through.points.concat(final.drop_first(1)), portals.map(|portal| portal.point))
				if rule.endpoint == From {
					Polyline(RouteInternals.reverse_points(points))
				} else {
					Polyline(points)
				}
			},
		)
		{ junction, trunk: Polyline(trunk_points), branches }
	}

	## A route's crossings with, and length shared with, every other route,
	## together with its own bends and length.
	route_stats : Geom.Route, RouteIndex.Segments, U64, Route.Settings -> { crossings : U64, shared : F64, bends : U64, length : F64 }
	route_stats = |route, others, excluded, settings| {
		points = RouteInternals.route_points(route)
		own = points.fold_with_index(
			{ bends: 0.U64, length: 0.0.F64 },
			|state, a, i| match points.get(i + 1) {
				Ok(b) => {
					bend = if i == 0 {
						0.U64
					} else {
						before = points.get(i - 1) ?? a
						if (before.x == a.x) == (a.x == b.x) {
							0.U64
						} else {
							1.U64
						}
					}
					{ bends: state.bends + bend, length: state.length + (b.x - a.x).abs() + (b.y - a.y).abs() }
				}
				Err(_) => state
			},
		)
		score = RouteIndex.score(others, points, excluded) ?? RouteInternals.ordered_score(points, others, excluded)
		{
			crossings: score.crossings,
			shared: if settings.shared_path_penalty == 0 {
				0
			} else {
				score.shared
			},
			bends: if settings.bend_penalty == 0 {
				0
			} else {
				own.bends
			},
			length: own.length,
		}
	}

	ordered_score : List(Geom.Point), RouteIndex.Segments, U64 -> RouteIndex.Score
	ordered_score = |points, others, excluded| {
		# Shared lengths are summed in the order of the other route, this
		# route's segment, then the other route's segment.
		var $crossings = 0.U64
		var $overlaps = []
		for i in 0..<points.len().max(1) - 1 {
			a = points.get(i) ?? { x: 0, y: 0 }
			b = points.get(i + 1) ?? a
			for id in RouteIndex.segments_meeting(others, RouteIndex.segment_extent(a, b), excluded) {
				c = others.starts.get(id) ?? a
				d = others.ends.get(id) ?? a
				if RouteInternals.proper_crossing(a, b, c, d) {
					$crossings = $crossings + 1
				}
				length = RouteInternals.shared_length(a, b, c, d)
				if length > 0 {
					$overlaps = $overlaps.append({ route: others.owners.get(id) ?? 0, own: i, other: others.positions.get(id) ?? 0, length })
				}
			}
		}
		overlaps = $overlaps
		nothing = { route: 0, own: 0, other: 0, length: 0.0 }
		order = RouteSort.by(
			overlaps.len(),
			|x, y| {
				p = overlaps.get(x) ?? nothing
				q = overlaps.get(y) ?? nothing
				p.route < q.route or (p.route == q.route and (p.own < q.own or (p.own == q.own and p.other < q.other)))
			},
		)
		shared = order.fold(0.0, |sum, k| sum + (overlaps.get(k) ?? nothing).length)
		{ crossings: $crossings, shared }
	}

	# All shared lengths are nonnegative. A single positive contribution
	# proves the route needs another look. Only score competing paths.
	has_conflict : Geom.Route, RouteIndex.Segments, U64, Route.Settings -> Bool
	has_conflict = |route, others, excluded, settings| {
		points = RouteInternals.route_points(route)
		for i in 1..<points.len().max(1) {
			a = points.get(i - 1) ?? crash "has_conflict needs the previous point"
			b = points.get(i) ?? crash "has_conflict needs the current point"
			found = RouteIndex.any_meeting(
				others,
				{ query: RouteIndex.segment_extent(a, b), excluded, crossings_only: settings.shared_path_penalty == 0 },
				|id| {
					c = others.starts.get(id) ?? a
					d = others.ends.get(id) ?? a
					RouteInternals.proper_crossing(a, b, c, d) or (settings.shared_path_penalty != 0 and RouteInternals.shared_length(a, b, c, d) > 0)
				},
			)
			if found {
				return True
			}
		}
		False
	}

	# Every move can affect the old cells as well as the new ones.
	# Use exactly the same padding and cell boundaries as set_route.
	mark_changed : List(U64), RouteIndex.Grid, List(Geom.Point), U64 -> List(U64)
	mark_changed = |versions, grid, points, version| {
		var $versions = versions
		for i in 1..<points.len().max(1) {
			box = RouteIndex.touch_box(points.get(i - 1) ?? crash "missing start", points.get(i) ?? crash "missing end")
			c0 = RouteIndex.column_of(grid, box.min_x)
			c1 = RouteIndex.column_of(grid, box.max_x)
			for row in RouteIndex.row_of(grid, box.min_y)..=RouteIndex.row_of(grid, box.max_y) {
				for col in c0..=c1 {
					$versions = $versions.set(row * grid.columns + col, version) ?? []
				}
			}
		}
		$versions
	}

	# Direct routes use one rectangle for the endpoints, fan, elbows
	# and optional channel. If no segment in this rectangle changed,
	# repeating the choice and comparing its score gives the same answer.
	unchanged : List(U64), RouteIndex.Grid, Bounds, U64 -> Bool
	unchanged = |versions, grid, box, version| {
		c0 = RouteIndex.column_of(grid, box.min_x)
		c1 = RouteIndex.column_of(grid, box.max_x)
		r0 = RouteIndex.row_of(grid, box.min_y)
		r1 = RouteIndex.row_of(grid, box.max_y)
		# Checking a large rectangle can cost more than routing again.
		if (c1 - c0 + 1) * (r1 - r0 + 1) > 128 {
			return False
		}
		for row in r0..=r1 {
			for col in c0..=c1 {
				if (versions.get(row * grid.columns + col) ?? crash "missing cell") > version {
					return False
				}
			}
		}
		True
	}

	# An accepted detour can change whether the next search may
	# widen. Recheck it. Otherwise remember the search windows and,
	# for a rejected alternative, both routes scored against the index.
	checked_region : Choice, Geom.Route, Bool -> [All, Local(Bounds)]
	checked_region = |choice, old, accepted| match choice.region {
		Local(box) => Local(box)
		Search(window) if !accepted => {
			if choice.route == old {
				Local(window)
			} else {
				extend = |area, route| RouteInternals.route_points(route).fold(area, |acc, point| RouteIndex.enclose(acc, RouteIndex.segment_extent(point, point)))
				Local(extend(extend(window, old), choice.route))
			}
		}
		_ => All
	}

	## Visit edges in alternating order and keep only strict improvements.
	## Revisit crossings, shared legs and group portals when another move
	## could have changed the choice of path.
	refine_routes : Context, List(Rank), List(Fans), List(Geom.Route), RouteIndex.Segments -> { routes : List(Geom.Route), segments : RouteIndex.Segments, conflict : Bool }
	refine_routes = |ctx, ranks, fan_table, routes, segments| {
		edge_count = ctx.input.graph.edges.len()
		var $routes = routes
		var $segments = segments
		var $sweep = 0
		var $conflict = False
		tracking = match segments.mode {
			Cells(_) => ctx.settings.max_sweeps > 1
			Hierarchy => False
		}
		var $versions = if tracking {
			List.repeat(0.U64, segments.heads.len())
		} else {
			[]
		}
		var $checked = if tracking {
			List.repeat(All, edge_count)
		} else {
			[]
		}
		var $version = 0.U64
		var $fuel = ctx.settings.max_sweeps
		while $fuel > 0 {
			# Each edge is visited once per sweep. Tracking accepted moves
			# lets the route list stay unique while updating it.
			var $changed = False
			for k in 0..<edge_count {
				edge_index = if $sweep % 2 == 0 {
					k
				} else {
					edge_count - 1 - k
				}
				skip = $sweep > 0 and tracking and (
					match (ctx.mode, $checked.get(edge_index)) {
						(Cells(grid), Ok(Local(region))) => RouteInternals.unchanged($versions, grid, region.box, region.version)
						_ => False
					}
				)
				edge = ctx.input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
				old = $routes.get(edge_index) ?? Polyline([])
				# A clear parallel track depends only on ports and obstacles.
				# Other routes cannot change it. A discarded soft guide can
				# become usable again, so keep those edges in the sweep.
				fixed_track = match ctx.tracks.get(edge_index) {
					Ok(Track(_)) => (ctx.guides.get(edge_index) ?? []).is_empty()
					_ => False
				}
				affected = !fixed_track and !skip and (!(ctx.portals.get(edge_index) ?? []).is_empty() or RouteInternals.has_conflict(old, $segments, edge_index, ctx.settings))
				if affected {
					$conflict = True
					choice = RouteInternals.route_one(ctx, edge_index, edge, ranks.get(edge_index) ?? { rank: 0, count: 1 }, fan_table.get(edge_index) ?? { from: { rank: 0.U64, count: 1.U64 }, to: { rank: 0.U64, count: 1.U64 } }, { segments: $segments, excluded: edge_index }, True, Refine(old))
					candidate = choice.route
					var $accepted = False
					# The same path has the same score against this index.
					if candidate != old {
						old_stats = RouteInternals.route_stats(old, $segments, edge_index, ctx.settings)
						candidate_stats = RouteInternals.route_stats(candidate, $segments, edge_index, ctx.settings)
						if RouteInternals.stats_better(candidate_stats, old_stats) {
							$accepted = True
							$changed = True
							match ctx.mode {
								Cells(grid) if tracking and $fuel > 1 => {
									$version = $version + 1
									$versions = RouteInternals.mark_changed($versions, grid, RouteInternals.route_points(old), $version)
									$versions = RouteInternals.mark_changed($versions, grid, RouteInternals.route_points(candidate), $version)
								}
								_ => {}
							}
							$routes = $routes.set(edge_index, candidate) ?? []
							$segments = RouteIndex.set_route($segments, edge_index, RouteInternals.route_points(candidate))
						}
					}
					if tracking and $fuel > 1 {
						checked = match RouteInternals.checked_region(choice, old, $accepted) {
							Local(box) => Local({ box, version: $version })
							All => All
						}
						$checked = $checked.set(edge_index, checked) ?? []
					}
				}
			}
			if !$changed {
				$fuel = 0
			} else {
				$fuel = $fuel - 1
				$sweep = $sweep + 1
			}
		}
		{ routes: $routes, segments: $segments, conflict: $conflict }
	}

	## Every segment of every route, in route order.
	segment_records : List(Geom.Route) -> List(RouteLanes.Segment)
	segment_records = |routes| {
		var $found = []
		var $edge = 0
		for route in routes {
			points = RouteInternals.route_points(route)
			for index in 0..<points.len().max(1) - 1 {
				a = points.get(index) ?? { x: 0, y: 0 }
				b = points.get(index + 1) ?? a
				horizontal = a.y == b.y
				coord = if horizontal {
					a.y
				} else {
					a.x
				}
				low = if horizontal {
					a.x.min(b.x)
				} else {
					a.y.min(b.y)
				}
				high = if horizontal {
					a.x.max(b.x)
				} else {
					a.y.max(b.y)
				}
				# The first and last segments leave and enter the nodes. Lane
				# separation may move any segment between them; the moved route
				# must still keep its terminal escapes.
				$found = $found.append({ edge: $edge, index, horizontal, coord, low, high, movable: index > 0 and index + 2 < points.len() and high > low })
			}
			$edge = $edge + 1
		}
		$found
	}

	nudge_one = |ctx, route, edge_index, edge, owned, coords| {
		points = RouteInternals.route_points(route)
		# Lane coordinates are aligned with the route's segments. Most
		# routes have nothing to move and need no second visibility check.
		if points.len() < 4 or owned.fold_with_index(True, |same, segment, i| same and (coords.get(i) ?? segment.coord) == segment.coord) {
			return route
		}
		# Only interior vertices have two incident segments. Treating the
		# last point as its own successor invents a vertical segment and
		# prevents lane separation on every vertical approach.
		repeated_axis = points.fold_with_index(
			False,
			|found, a, i| if i == 0 or i + 1 == points.len() {
				found
			} else {
				before = points.get(i - 1) ?? a
				after = points.get(i + 1) ?? a
				found or ((before.x == a.x) == (a.x == after.x))
			},
		)
		if repeated_axis {
			route
		} else {
			moved = points.map_with_index(
				|point, i| if i == 0 or i + 1 == points.len() {
					point
				} else {
					before = owned.get(i - 1) ?? { edge: edge_index, index: i - 1, horizontal: True, coord: point.y, low: point.x, high: point.x, movable: False }
					after = owned.get(i) ?? before
					before_coord = coords.get(i - 1) ?? before.coord
					after_coord = coords.get(i) ?? after.coord
					if before.horizontal {
						{ x: after_coord, y: before_coord }
					} else {
						{ x: before_coord, y: after_coord }
					}
				},
			)
			nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
			a = ctx.from_terminals.get(edge_index) ?? nowhere
			b = ctx.to_terminals.get(edge_index) ?? nowhere
			valid = |candidate| RouteInternals.view_visible(ctx, { from: edge.from, to: edge.to, endpoints: True, leg: Whole }, candidate.drop_first(1).drop_last(1)) and RouteInternals.terminal_path_valid(ctx, candidate, edge, a, b)
			if valid(moved) {
				Polyline(RouteInternals.simplify(moved))
			} else {
				# Move the segments one at a time, keeping each move that stays
				# clear and keeps the terminal escapes.
				var $current = points
				for i in 0..<owned.len() {
					segment = owned.get(i) ?? { edge: edge_index, index: i, horizontal: True, coord: 0, low: 0, high: 0, movable: False }
					lane = coords.get(i) ?? segment.coord
					if segment.movable and lane != segment.coord and i + 1 < points.len() {
						shift = |point| if segment.horizontal {
							{ x: point.x, y: lane }
						} else {
							{ x: lane, y: point.y }
						}
						candidate = ($current.set(i, shift($current.get(i) ?? { x: 0, y: 0 })) ?? []).set(i + 1, shift($current.get(i + 1) ?? { x: 0, y: 0 })) ?? []
						if valid(candidate) {
							$current = candidate
						}
					}
				}
				if $current == points {
					route
				} else {
					Polyline(RouteInternals.simplify($current))
				}
			}
		}
	}

	## Remove short jogs: where a short segment joins two parallel ones, move
	## one of those onto the other's line, if the route stays clear and keeps
	## its terminal escapes. The route's ends never move.
	straighten : Context, Geom.Route, U64, { from : U64, to : U64 }, RouteIndex.Segments -> Geom.Route
	straighten = |ctx, route, edge_index, edge, others| {
		points = RouteInternals.route_points(route)
		# Moving either side of a jog needs a fifth point to keep
		# both endpoints fixed.
		if points.len() < 5 {
			return route
		}
		nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
		a = ctx.from_terminals.get(edge_index) ?? nowhere
		b = ctx.to_terminals.get(edge_index) ?? nowhere
		body = { from: edge.from, to: edge.to, endpoints: True, leg: Whole }
		limit = ctx.settings.edge_gap * 3
		if limit == 0 or !RouteInternals.has_jog(points, limit) {
			return route
		}
		if RouteStaircase.eligible(points) and RouteInternals.view_visible(ctx, body, points.drop_first(1).drop_last(1)) and RouteInternals.terminal_path_valid(ctx, points, edge, a, b) {
			# The two terminal runs can only extend. Check the
			# replacement segments beyond the required port escapes.
			skip = RouteInternals.skips(ctx, body)
			from_escape = RouteInternals.escape_point(a, edge.from, ctx.input, ctx.settings.obstacle_gap)
			to_escape = RouteInternals.escape_point(b, edge.to, ctx.input, ctx.settings.obstacle_gap)
			original_crowded = RouteInternals.crowds(points, others, edge_index, ctx.settings.edge_gap)
			clear = |start, corner, end| {
				first = if (start == a.point) from_escape else start
				last = if (end == b.point) to_escape else end
				!RouteInternals.segment_blocked(ctx, body, first, corner, skip)
					and !RouteInternals.segment_blocked(ctx, body, corner, last, skip)
					and (original_crowded or !RouteInternals.crowds([start, corner, end], others, edge_index, ctx.settings.edge_gap))
			}
			return Polyline(RouteStaircase.reduce(points, limit, clear))
		}
		RouteInternals.straighten_general(ctx, points, edge_index, edge, others, a, b)
	}

	# Only interior legs can be removed. Avoid checking visibility
	# and earlier routes when no candidate is short enough.
	has_jog = |points, limit| {
		for i in 1..<(points.len() - 2) {
			p = points.get(i) ?? crash "missing jog start"
			q = points.get(i + 1) ?? crash "missing jog end"
			length = (q.x - p.x).abs() + (q.y - p.y).abs()
			if length > 0 and length < limit {
				return True
			}
		}
		False
	}

	# A local edit on a general path can cross a distant segment
	# or double back. Check the whole candidate before accepting it.
	straighten_general = |ctx, points, edge_index, edge, others, a, b| {
		body = { from: edge.from, to: edge.to, endpoints: True, leg: Whole }
		limit = ctx.settings.edge_gap * 3
		acceptable = |candidate| RouteInternals.view_visible(ctx, body, candidate.drop_first(1).drop_last(1)) and RouteInternals.terminal_path_valid(ctx, candidate, edge, a, b) and (RouteInternals.crowds(points, others, edge_index, ctx.settings.edge_gap) or !RouteInternals.crowds(candidate, others, edge_index, ctx.settings.edge_gap))
		var $points = points
		var $changed = True
		var $fuel = $points.len()
		while $changed and $fuel > 0 {
			$changed = False
			$fuel = $fuel - 1
			pts = $points
			n = pts.len()
			var $i = 1
			while !$changed and $i + 2 < n {
				i = $i
				p0 = pts.get(i - 1) ?? { x: 0, y: 0 }
				p1 = pts.get(i) ?? p0
				p2 = pts.get(i + 1) ?? p1
				p3 = pts.get(i + 2) ?? p2
				jog = (p2.x - p1.x).abs() + (p2.y - p1.y).abs()
				across_x = p0.y == p1.y and p2.y == p3.y and p1.x == p2.x and p0.x != p1.x and p2.x != p3.x
				across_y = p0.x == p1.x and p2.x == p3.x and p1.y == p2.y and p0.y != p1.y and p2.y != p3.y
				if jog > 0 and jog < limit and (across_x or across_y) {
					# Move the following segment onto the preceding one's line.
					later = if i + 3 < n {
						moved = if across_x {
							{ x: p3.x, y: p1.y }
						} else {
							{ x: p1.x, y: p3.y }
						}
						[pts.take_first(i + 1).append(moved).concat(pts.drop_first(i + 3))]
					} else {
						[]
					}
					# Or move the preceding segment onto the following one's line.
					earlier = if i >= 2 {
						moved = if across_x {
							{ x: p0.x, y: p2.y }
						} else {
							{ x: p2.x, y: p0.y }
						}
						[pts.take_first(i - 1).append(moved).concat(pts.drop_first(i + 1))]
					} else {
						[]
					}
					match later.concat(earlier).find_first(acceptable) {
						Ok(candidate) => {
							$points = RouteInternals.simplify(candidate)
							$changed = True
						}
						Err(_) => {}
					}
				}
				$i = $i + 1
			}
		}
		Polyline($points)
	}

	# Local edges can still pile up at a common pair of ports. A grid
	# query would walk the whole cell for each lane, even for segments
	# that only touch at their ends. Reindex once if any chain is long.
	crowded_cell : RouteIndex.Segments -> Bool
	crowded_cell = |index| {
		limit = 128.U64
		if index.links.len() < limit {
			return False
		}
		for head in index.heads {
			var $slot = head
			var $length = 0.U64
			while $slot != RouteIndex.no_link {
				$length = $length + 1
				if $length == limit {
					return True
				}
				$slot = (index.links.get($slot) ?? crash "missing grid entry").next
			}
		}
		False
	}

	# A previous edge may already have taken this lane after reflecting
	# its own offset. Test just the proposed interior segment.
	lane_occupied : Geom.Route, RouteIndex.Segments, U64 -> Bool
	lane_occupied = |route, others, excluded| match RouteInternals.route_points(route) {
		[_, a, b, _] => RouteInternals.occupied(a, b, others, excluded)
		_ => False
	}

	occupied : Geom.Point, Geom.Point, RouteIndex.Segments, U64 -> Bool
	occupied = |a, b, others, excluded| {
		query = RouteIndex.segment_extent(a, b)
		overlaps = |id| {
			c = others.starts.get(id) ?? a
			d = others.ends.get(id) ?? a
			RouteInternals.shared_length(a, b, c, d) > 0
		}
		if others.mode != Hierarchy {
			return RouteIndex.any_meeting(others, { query, excluded, crossings_only: False }, overlaps)
		}
		# Perpendicular legs can meet either endpoint without
		# occupying the lane. Stop at the first shared span.
		horizontal = a.y == b.y
		perpendicular = if horizontal {
			Vertical
		} else {
			Horizontal
		}
		lane = RouteIndex.along(query, horizontal)
		for head in others.heads {
			var $at = head
			while $at != RouteIndex.no_link {
				node = others.trees.get($at) ?? crash "missing segment tree"
				$at = node.next
				outer = RouteIndex.along(node.outer, horizontal)
				if node.live > 0 and node.axis != perpendicular and outer.min_x < lane.max_x and lane.min_x < outer.max_x and outer.min_y <= lane.min_y and lane.min_y <= outer.max_y {
					if node.size > 1 {
						$at = node.first
					} else if (others.owners.get(node.first) ?? excluded) != excluded and overlaps(node.first) {
						return True
					}
				}
			}
		}
		False
	}

	# Check only the moved edge. Stop once its crossing budget is exceeded.
	crossings_up_to : Geom.Route, RouteIndex.Segments, U64, U64 -> U64
	crossings_up_to = |route, others, excluded, budget| {
		points = RouteInternals.route_points(route)
		var $total = 0.U64
		for i in 1..<points.len().max(1) {
			a = points.get(i - 1) ?? crash "missing start"
			b = points.get(i) ?? crash "missing end"
			query = RouteIndex.segment_extent(a, b)
			match others.mode {
				Cells(_) => {
					$total = RouteIndex.fold_meeting(
						others,
						{ query, excluded, crossings_only: True },
						$total,
						|count, id| {
							c = others.starts.get(id) ?? a
							d = others.ends.get(id) ?? a
							if RouteInternals.proper_crossing(a, b, c, d) {
								count + 1
							} else count
						},
						|count| count > budget,
					)
				}
				Hierarchy if a.y != b.y and a.x != b.x => {}
				Hierarchy => {
					own = others.routes.get(excluded) ?? { first: 0, count: 0 }
					# An interior intersection with every segment in a
					# perpendicular bundle counts all its live leaves.
					# Inner bounds can be inverted and still give this
					# test, since each side checks one extreme separately.
					parallel = if a.y == b.y {
						Horizontal
					} else {
						Vertical
					}
					for head in others.heads {
						var $at = head
						while $at != RouteIndex.no_link {
							node = others.trees.get($at) ?? crash "missing segment tree"
							$at = node.next
							if node.live > 0 and node.axis != parallel and RouteIndex.strict_overlap(query, node.outer) {
								if node.axis != Mixed and RouteIndex.strict_overlap(query, node.inner) {
									$total = $total + node.live
									# At most own.count can be subtracted below.
									if $total > budget and $total - budget > own.count {
										return budget + 1
									}
								} else if node.size > 1 {
									$at = node.first
								}
							}
						}
					}
					# The subtree counts include this edge's previous route.
					for k in 0..<own.count {
						c = others.starts.get(own.first + k) ?? a
						d = others.ends.get(own.first + k) ?? a
						if RouteInternals.proper_crossing(a, b, c, d) {
							$total = $total - 1
						}
					}
				}
			}
			if $total > budget {
				break
			}
		}
		$total
	}

	# Move only the middle track of a two-turn path between a
	# portal and a facing node. The interior path and the portal
	# stay fixed, even when the interior has several bends.
	nudge_portal : Context, Geom.Route, U64, { from : U64, to : U64 }, List(F64) -> Geom.Route
	nudge_portal = |ctx, route, index, edge, lanes| {
		portal = match ctx.portals.get(index) {
			Ok([p]) => p
			_ => return route
		}
		points = RouteInternals.route_points(route)
		# Caller guarantees at least four segments. Read the exterior
		# path from the portal to the free terminal in either direction.
		at = |k| points.get(if (portal.leaving) points.len() - 4 + k else 3 - k) ?? crash "missing portal leg"
		port = at(0)
		a = at(1)
		b = at(2)
		end = at(3)
		middle = if (portal.leaving) points.len() - 3 else 1
		if port != portal.point {
			return route
		}
		horizontal = portal.outward.x != 0
		along = |p| if (horizontal) p.x else p.y
		lane = lanes.get(middle) ?? along(a)
		if lane == along(a) or !lane.is_finite() or along(a) != along(b) {
			return route
		}
		ports = if (portal.leaving) ctx.to_terminals else ctx.from_terminals
		port_end = ports.get(index) ?? crash "missing terminal"
		stops = RouteInternals.portal_stops(portal, ctx.settings.obstacle_gap, ctx.input)
		start = if (portal.leaving) stops.departure else stops.approach
		node = if (portal.leaving) edge.to else edge.from
		finish = RouteInternals.escape_point(port_end, node, ctx.input, ctx.settings.obstacle_gap)
		direction = along(portal.outward)
		if end != port_end.point or direction != 0 - along(port_end.outward) {
			return route
		}
		# The new turns must be strictly between both escape points.
		if (lane - along(start)) * direction <= 0 or (lane - along(finish)) * direction >= 0 {
			return route
		}
		x = if (horizontal) { x: lane, y: a.y } else { x: a.x, y: lane }
		y = if (horizontal) { x: lane, y: b.y } else { x: b.x, y: lane }
		view = { from: edge.from, to: edge.to, endpoints: True, leg: Between(start, finish) }
		if !RouteInternals.view_visible(ctx, view, [start, x, y, finish]) {
			return route
		}
		(first, second) = if (portal.leaving) (x, y) else (y, x)
		Polyline((points.set(middle, first) ?? []).set(middle + 1, second) ?? [])
	}

	# A longer approach can create a shared track even when the
	# new middle segment is unoccupied. Check only the extension.
	extension_occupied : Geom.Route, Geom.Route, RouteIndex.Segments, U64 -> Bool
	extension_occupied = |before, after, others, index| match (before, after) {
		(Polyline([start, a, b, _]), Polyline([_, x, y, _])) => {
			extends_first = if (start.y == a.y) (x.x > a.x) == (a.x > start.x) else (x.y > a.y) == (a.y > start.y)
			if extends_first {
				RouteInternals.occupied(a, x, others, index)
			} else RouteInternals.occupied(b, y, others, index)
		}
		_ => False
	}

	# A pair of overlapping turns with inverted ends already encodes
	# a crossing. Separate them only within the common opening, where
	# the two turns will consume that crossing themselves.
	crossing_limit = |budget, window, route| match (window, route) {
		(Ok({ low, high }), Polyline([_, a, b, _])) if low < high => {
			x = if (a.x == b.x) a.x else a.y
			if (low < x and x < high) budget + 1 else budget
		}
		_ => budget
	}

	## Spread overlapping tracks. For a single movable segment, try both
	## directions and reject any move that adds an avoidable crossing.
	## Later moves see the accepted geometry of earlier edges.
	nudge_all : Context, List(Geom.Route), RouteIndex.Segments -> { routes : List(Geom.Route), others : RouteIndex.Segments, ties : RouteLanes.Ties }
	nudge_all = |ctx, routes, index| {
		segments = RouteInternals.segment_records(routes)
		{ coords, ties, windows } = RouteLanes.route_lanes(segments, ctx.input.graph, ctx.settings.edge_gap, ctx.settings.obstacle_gap)
		var $others = index
		var $moved = False
		var $checked = False
		var $out = List.with_capacity(routes.len())
		var $start = 0.U64
		for edge_index in 0..<routes.len() {
			route = routes.get(edge_index) ?? crash "missing route"
			count = RouteInternals.route_points(route).len().max(1) - 1
			edge = ctx.input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
			crosses_group_boundary = ctx.crosses_boundary.get(edge_index) ?? False
			part = { start: $start, len: count }
			$start = $start + count
			var $chosen = route
			if (ctx.waypoints.get(edge_index) ?? []).is_empty() and (!crosses_group_boundary or count >= 4) {
				owned = segments.sublist(part)
				lanes = coords.sublist(part)
				candidate = if crosses_group_boundary {
					RouteInternals.nudge_portal(ctx, route, edge_index, edge, lanes)
				} else RouteInternals.nudge_one(ctx, route, edge_index, edge, owned, lanes)
				# A two-bend route moves just its middle segment. An order
				# that is safe at one end can cross a neighbor at the other.
				if (count == 3 or crosses_group_boundary) and candidate != route {
					if !$checked {
						$checked = True
						if RouteInternals.crowded_cell($others) {
							# The prefix includes all accepted moves so far.
							$others = $out.concat(routes.drop_first(edge_index)).fold_with_index(RouteIndex.segments(routes.len()), |acc, r, i| RouteIndex.set_route(acc, i, RouteInternals.route_points(r)))
						}
					}
					# Compare just the three segments that could move. Interior
					# segments are unchanged and can cross the same edge many times.
					(before, after) = if crosses_group_boundary {
						portal = (ctx.portals.get(edge_index) ?? []).first() ?? crash "missing portal"
						exterior = |r| {
							points = RouteInternals.route_points(r)
							Polyline(if (portal.leaving) points.drop_first(count - 3) else points.take_first(4))
						}
						(exterior(route), exterior(candidate))
					} else (route, candidate)
					budget = RouteInternals.crossings_up_to(before, $others, edge_index, U64.highest)
					window = windows.get(edge_index)
					limit = RouteInternals.crossing_limit(budget, window, after)
					clear = RouteInternals.crossings_up_to(after, $others, edge_index, limit) <= limit
						and !RouteInternals.lane_occupied(after, $others, edge_index)
						and !(crosses_group_boundary and RouteInternals.extension_occupied(before, after, $others, edge_index))
					if clear {
						$chosen = candidate
					} else if !crosses_group_boundary {
						middle = owned.get(1) ?? crash "missing middle segment"
						at = lanes.get(1) ?? middle.coord
						opposite = middle.coord - (at - middle.coord)
						if F64.is_finite(opposite) {
							alternate = RouteInternals.nudge_one(ctx, route, edge_index, edge, owned, lanes.set(1, opposite) ?? [])
							# A blocked reflection keeps the original route. Its
							# shared lane needs no further occupancy check.
							other_limit = RouteInternals.crossing_limit(budget, window, alternate)
							if alternate != route and RouteInternals.crossings_up_to(alternate, $others, edge_index, other_limit) <= other_limit and !RouteInternals.lane_occupied(alternate, $others, edge_index) {
								$chosen = alternate
							}
						}
					}
				} else {
					$chosen = candidate
				}
			}
			if $chosen != route {
				$moved = True
				$others = RouteIndex.set_route($others, edge_index, RouteInternals.route_points($chosen))
			}
			$out = $out.append($chosen)
		}
		{ routes: $out, others: $others, ties: if ($moved) { x: True, y: True } else ties }
	}

	nudge_routes = |routes, input, settings| {
		ctx = RouteInternals.context(input, settings, RouteInternals.index_groups(input))
		others = routes.fold_with_index(RouteIndex.empty(ctx.mode, routes.len()), |acc, route, edge| RouteIndex.set_route(acc, edge, RouteInternals.route_points(route)))
		RouteInternals.nudge_all(ctx, routes, others).routes
	}

	# Detect one obstacle-free strip containing only straight paths and
	# two-bend paths. A shared port, a detour or a fixed stop needs the
	# general solver. Straight paths cross every turn that spans them.
	open_channel : Context, List(Geom.Route) -> [Placed(List(Geom.Route)), General]
	open_channel = |ctx, routes| {
		input = ctx.input
		if routes.len() < 2 or ctx.settings.edge_gap == 0 or !input.groups.is_empty() or !input.waypoints.is_empty() or !input.shared_ends.is_empty() or ctx.guides.any(|ps| !ps.is_empty()) {
			return General
		}
		(a, b, d) = match routes.first() {
			Ok(Polyline([p, q, .., r])) => (p, q, r)
			Ok(Polyline([p, q])) | Ok(Line(p, q)) => (p, q, q)
			_ => return General
		}
		horizontal = a.y == b.y
		along = |p| if (horizontal) p.x else p.y
		across = |p| if (horizontal) p.y else p.x
		left = along(a).min(along(d))
		right = along(a).max(along(d))
		opening = { low: left + ctx.settings.obstacle_gap, high: right - ctx.settings.obstacle_gap }
		if !(left < opening.low and opening.low < opening.high and opening.high < right) {
			return General
		}
		var $near = List.with_capacity(routes.len())
		var $far = List.with_capacity(routes.len())
		var $turns = []
		for i in 0..<routes.len() {
			(start, finish) = match routes.get(i) {
				Ok(Polyline([s, u, v, f])) if across(s) == across(u) and across(v) == across(f) and along(u) == along(v) and along(u) > left and along(u) < right and across(s) != across(f) => (s, f)
				Ok(Polyline([s, f])) | Ok(Line(s, f)) if across(s) == across(f) => (s, f)
				_ => return General
			}
			(p, q) = if (along(start) < along(finish)) (start, finish) else (finish, start)
			if along(p) != left or along(q) != right {
				return General
			}
			u = across(p)
			v = across(q)
			$near = $near.append(u)
			$far = $far.append(v)
			if u != v {
				$turns = $turns.append(RouteChannel.turn(i, u, v))
			}
		}
		if $turns.len() < 2 {
			return General
		}
		for box in ctx.node_boxes {
			enters = if (horizontal) box.max_x > opening.low and box.min_x < opening.high else box.max_y > opening.low and box.min_y < opening.high
			if enters {
				return General
			}
		}
		match RouteChannel.predecessors($near, $far) {
			General => General
			Ordered(before) => {
				# A label centered on a track reaches half its extent
				# toward the next parallel track. Keep the usual clearance
				# beyond the box when the opening is wide enough.
				spacing = input.edge_labels.fold(
					ctx.settings.edge_gap,
					|gap, label| {
						extent = if (horizontal) label.width else label.height
						gap.max(extent / 2 + ctx.settings.obstacle_gap)
					},
				)
				RouteChannel.place($turns, before, routes, horizontal, opening, spacing)
			}
		}
	}

	## Lane separation followed by jog removal.
	tidy : Context, List(Geom.Route), RouteIndex.Segments -> { routes : List(Geom.Route), ties : RouteLanes.Ties }
	tidy = |ctx, routes, index| {
		match RouteInternals.open_channel(ctx, routes) {
			Placed(placed) => return { routes: placed, ties: { x: False, y: False } }
			General => {}
		}
		{ routes: nudged, others, ties } = RouteInternals.nudge_all(ctx, routes, index)
		if nudged.all(|route| RouteInternals.route_points(route).len() < 5) {
			return { routes: nudged, ties }
		}
		# A changed lane or a straightened detour can introduce
		# a new coincidence on either axis.
		straightened = nudged.map_with_index(
			|route, edge_index| {
				edge = ctx.input.graph.edges.get(edge_index) ?? { from: 0, to: 0 }
				if (ctx.waypoints.get(edge_index) ?? []).is_empty() and !(ctx.crosses_boundary.get(edge_index) ?? False) {
					RouteInternals.straighten(ctx, route, edge_index, edge, others)
				} else {
					route
				}
			},
		)
		{ routes: straightened, ties: { x: True, y: True } }
	}

	## Whether a segment of `points` runs along, or within `gap` of, a segment
	## of another route.
	crowds : List(Geom.Point), RouteIndex.Segments, U64, F64 -> Bool
	crowds = |points, others, excluded, gap| points.fold_with_index(
		False,
		|found, a, i| match points.get(i + 1) {
			Ok(b) if !found => {
				reach = { min_x: a.x.min(b.x) - gap, min_y: a.y.min(b.y) - gap, max_x: a.x.max(b.x) + gap, max_y: a.y.max(b.y) + gap }
				RouteIndex.any_meeting(
					others,
					{ query: reach, excluded, crossings_only: False },
					|id| {
						c = others.starts.get(id) ?? a
						d = others.ends.get(id) ?? a
						if a.y == b.y and c.y == d.y and a.x != b.x {
							(a.y - c.y).abs() < gap and a.x.max(b.x).min(c.x.max(d.x)) - a.x.min(b.x).max(c.x.min(d.x)) > 0
						} else if a.x == b.x and c.x == d.x and a.y != b.y {
							(a.x - c.x).abs() < gap and a.y.max(b.y).min(c.y.max(d.y)) - a.y.min(b.y).max(c.y.min(d.y)) > 0
						} else {
							False
						}
					},
				)
			}
			_ => found
		},
	)

	## Routes for every edge in edge order, each avoiding those before it.
	initial_routes : Context, List(Rank), List(Fans) -> { blocked : Bool, routes : List(Geom.Route), segments : RouteIndex.Segments }
	initial_routes = |ctx, ranks, fan_table| {
		edge_count = ctx.input.graph.edges.len()
		var $routes = List.with_capacity(edge_count)
		var $segments = RouteIndex.empty(ctx.mode, edge_count)
		var $blocked = False
		for edge_index in 0..<edge_count {
			edge = ctx.input.graph.edges.get(edge_index) ?? crash "missing edge"
			rank = ranks.get(edge_index) ?? { rank: 0, count: 1 }
			fan = fan_table.get(edge_index) ?? { from: { rank: 0.U64, count: 1.U64 }, to: { rank: 0.U64, count: 1.U64 } }
			prior = { segments: $segments, excluded: RouteInternals.no_edge }
			choice = RouteInternals.route_one(ctx, edge_index, edge, rank, fan, prior, True, Initial)
			route = choice.route
			if choice.region == NoPath {
				$blocked = True
			}
			$routes = $routes.append(route)
			$segments = RouteIndex.set_route($segments, edge_index, RouteInternals.route_points(route))
		}
		{ blocked: $blocked, routes: $routes, segments: $segments }
	}

	## Fix flexible attachments, then build the routing context.
	prepare : Route.Input, Route.Settings -> Context
	prepare = |original, settings| {
		ancestry = RouteInternals.index_groups(original)
		selected = RouteInternals.terminals(original)
		guides = RouteInternals.guide_table(original, ancestry)
		nodes = { ..original, attachments: RouteInternals.resolve_node_attachments(original, guides, selected) }
		RouteInternals.context_with_guides(nodes, settings, ancestry, guides)
	}

	## The length from `low` to `high`, rounded up where needed so that
	## `low + length` is not less than `high`.
	covering_span : F64, F64 -> F64
	covering_span = |low, high| {
		var $span = Geom.saturate(high - low)
		var $fuel = 8
		while $fuel > 0 and low + $span < high and $span < F64.highest {
			$span = Geom.saturate($span + ($span.abs() * 0.0000000000000003).max(0.000000000000001))
			$fuel = $fuel - 1
		}
		$span
	}

	# Flexible ports to the same neighbour follow input order. With fixed
	# ports, use the actual order at the lower-indexed node instead. Both
	# directions of a bundle must agree on which end determines that order.
	track_ranks : Context, List(Route.AttachmentRule) -> List(Rank)
	track_ranks = |ctx, rules| {
		edges = ctx.input.graph.edges
		has_fixed = rules.any(
			|rule| match rule.attachment {
				Fixed(_) => True
				_ => False
			},
		)
		ranks = EdgeRoutes.parallel_ranks(ctx.input.graph.nodes.len(), edges)
		if !has_fixed or !ranks.any(|r| r.count > 1) {
			return ranks
		}
		keys = edges.map_with_index(
			|edge, i| {
				low = edge.from.min(edge.to)
				high = edge.from.max(edge.to)
				ports = if low == edge.from {
					ctx.from_terminals
				} else {
					ctx.to_terminals
				}
				t = ports.get(i) ?? crash "track_ranks needs one terminal per edge"
				along = if low == high {
					0
				} else {
					RouteInternals.coordinate_on(t.point, t.side)
				}
				{ low, high, along }
			},
		)
		key = |i| keys.get(i) ?? crash "track_ranks received an invalid edge index"
		RoutePorts.ranks(
			keys.len(),
			|i, j| (key(i)).low < (key(j)).low or ((key(i)).low == (key(j)).low and (key(i)).high < (key(j)).high),
			|i, j| (key(i)).low == (key(j)).low and (key(i)).high == (key(j)).high,
			|i, j| (key(i)).along < (key(j)).along or ((key(i)).along == (key(j)).along and i < j),
		)
	}

	compute : Route.Input, Route.Settings -> Route.Result
	compute = |original, settings| {
		prepared = RouteInternals.prepare(original, settings)
		input = prepared.input
		ranks = RouteInternals.track_ranks(prepared, original.attachments)
		fan_table = RouteInternals.endpoint_fan_table(input, { from: prepared.from_terminals, to: prepared.to_terminals })
		primary = RouteInternals.with_channels(prepared, ranks, fan_table)
		first = RouteInternals.initial_routes(primary, ranks, fan_table)
		# Overlapping clearance boxes can leave an escape inside a
		# neighbor. Retry the drawing once so parallel edges still
		# agree on the usable channel and the lane order.
		(ctx, initial) = if first.blocked and settings.obstacle_gap > 0 and input.groups.is_empty() and input.shared_ends.is_empty() and input.waypoints.is_empty() {
			options = { ..settings, obstacle_gap: settings.obstacle_gap / 2 }
			retry = RouteInternals.with_channels(RouteInternals.context_with_guides(input, options, primary.ancestry, primary.guides), ranks, fan_table)
			(retry, RouteInternals.initial_routes(retry, ranks, fan_table))
		} else (primary, first)
		refined = RouteInternals.refine_routes(ctx, ranks, fan_table, initial.routes, initial.segments)
		independent_routes = refined.routes
		shared = input.shared_ends.map(|rule| RouteInternals.shared_geometry(ctx, rule, { segments: refined.segments, excluded: RouteInternals.no_edge }))
		shared_branches = input.shared_ends.fold_with_index(
			independent_routes,
			|routes, rule, shared_index| {
				geometry = shared.get(shared_index) ?? { junction: { x: 0, y: 0 }, trunk: Polyline([]), branches: [] }
				rule.edges.fold_with_index(routes, |updated, edge, branch_index| updated.set(edge, geometry.branches.get(branch_index) ?? Polyline([])) ?? [])
			},
		)
		branch_indexed = input.shared_ends.fold(refined.segments, |index, rule| rule.edges.fold(index, |acc, edge| RouteIndex.set_route(acc, edge, RouteInternals.route_points(shared_branches.get(edge) ?? Polyline([])))))
		{ routes: settled, ties } = RouteInternals.tidy(ctx, shared_branches, branch_indexed)
		# Shared trunks, group crossings and mandatory waypoints have
		# additional fixed coordinates outside the individual polylines.
		can_space = input.groups.is_empty() and input.shared_ends.is_empty() and input.waypoints.is_empty() and settings.edge_gap > 0
		raw_routes = if can_space {
			scene = { positions: input.positions, nodes: input.graph.nodes, spacing: { obstacle_gap: settings.obstacle_gap, edge_gap: settings.edge_gap } }
			spaced = RouteApproach.space(settled, { positions: scene.positions, nodes: scene.nodes, spacing: scene.spacing, ties })
			if refined.conflict {
				ordered = RouteUncross.place(spaced, scene)
				fixed = if (original.attachments.is_empty()) [] else RouteInternals.first_in_slot(2 * input.graph.edges.len(), original.attachments, |r| r.edge * 2 + RouteInternals.endpoint_index(r.endpoint))
				faces = if (original.boundaries.is_empty()) [] else RouteInternals.first_in_slot(input.graph.nodes.len(), original.boundaries, |b| b.node)
				flexible = |tip, node| {
					match original.attachments.get(fixed.get(tip) ?? RouteInternals.no_edge) {
						Ok({ edge: _, endpoint: _, attachment: Fixed(_) }) => return False
						_ => {}
					}
					match original.boundaries.get(faces.get(node) ?? RouteInternals.no_edge) {
						Ok({ node: _, outline: Ellipse }) => False
						_ => True
					}
				}
				RouteEnds.separate(ordered, { edges: input.graph.edges, positions: scene.positions, nodes: scene.nodes, gap: settings.edge_gap, obstacles: primary.obstacles }, flexible)
			} else spaced
		} else settled
		label_routes = input.shared_ends.fold_with_index(
			raw_routes,
			|routes, rule, shared_index| {
				geometry = shared.get(shared_index) ?? { junction: { x: 0, y: 0 }, trunk: Polyline([]), branches: [] }
				rule.edges.fold(routes, |updated, edge| updated.set(edge, RouteInternals.join_shared(updated.get(edge) ?? Polyline([]), geometry.trunk, rule.endpoint)) ?? [])
			},
		)
		raw_labels = if input.edge_labels.is_empty() {
			[]
		} else {
			node_faces = RouteIndex.boxes(
				input.positions.map_with_index(
					|center, i| {
						n = input.graph.nodes.get(i) ?? { width: 0, height: 0 }
						{ min_x: center.x - n.width / 2, min_y: center.y - n.height / 2, max_x: center.x + n.width / 2, max_y: center.y + n.height / 2 }
					},
				),
			)
			route_segments = label_routes.fold_with_index(RouteIndex.empty(ctx.mode, label_routes.len()), |acc, route, edge| RouteIndex.set_route(acc, edge, RouteInternals.route_points(route)))
			var $placed = []
			var $placed_index = RouteIndex.empty(ctx.mode, input.edge_labels.len())
			for label in input.edge_labels {
				route = label_routes.get(label.edge) ?? Polyline([])
				base = RouteInternals.anchor_for(route, label.placement)
				candidates = RouteInternals.label_candidates(route, label.placement, label.width, label.height, settings)
				placed = $placed
				placed_index = $placed_index
				# If the margin does not fit, still protect the measured boxes.
				clear = |margin| candidates.find_first(|p| RouteInternals.label_clear(p, label, margin, placed, placed_index, node_faces, route_segments))
				point = match clear(settings.obstacle_gap) {
					Ok(p) => p
					Err(_) if settings.obstacle_gap > 0 => clear(0) ?? base
					Err(_) => base
				}
				$placed_index = RouteIndex.set_route($placed_index, $placed.len(), [{ x: point.x - label.width / 2, y: point.y - label.height / 2 }, { x: point.x + label.width / 2, y: point.y + label.height / 2 }])
				$placed = $placed.append({ point, width: label.width, height: label.height })
			}
			$placed.map(|entry| entry.point)
		}
		first_box = match input.positions.get(0) {
			Ok(p) => {
				n = input.graph.nodes.get(0) ?? { width: 0, height: 0 }
				{ min_x: p.x - n.width / 2, min_y: p.y - n.height / 2, max_x: p.x + n.width / 2, max_y: p.y + n.height / 2 }
			}
			Err(_) => { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
		}
		node_box = input.positions.fold_with_index(
			first_box,
			|box, p, i| {
				n = input.graph.nodes.get(i) ?? { width: 0, height: 0 }
				{ min_x: box.min_x.min(p.x - n.width / 2), min_y: box.min_y.min(p.y - n.height / 2), max_x: box.max_x.max(p.x + n.width / 2), max_y: box.max_y.max(p.y + n.height / 2) }
			},
		)
		route_box = raw_routes.concat(shared.map(|item| item.trunk)).fold(node_box, |box, route| RouteInternals.route_points(route).fold(box, |b, p| { min_x: b.min_x.min(p.x), min_y: b.min_y.min(p.y), max_x: b.max_x.max(p.x), max_y: b.max_y.max(p.y) }))
		box = input.edge_labels.fold_with_index(
			route_box,
			|b, label, i| {
				p = raw_labels.get(i) ?? { x: 0, y: 0 }
				{ min_x: b.min_x.min(p.x - label.width / 2), min_y: b.min_y.min(p.y - label.height / 2), max_x: b.max_x.max(p.x + label.width / 2), max_y: b.max_y.max(p.y + label.height / 2) }
			},
		)
		nowhere = { point: { x: 0, y: 0 }, outward: { x: 0, y: 0 }, side: Top }
		independent_attachments = input.graph.edges.map_with_index(
			|_, i| {
				from = ctx.from_terminals.get(i) ?? nowhere
				to = ctx.to_terminals.get(i) ?? nowhere
				ps = match raw_routes.get(i) {
					Ok(Polyline(points)) if can_space and refined.conflict => points
					_ => []
				}
				{ from: { point: ps.first() ?? from.point, side: from.side }, to: { point: ps.last() ?? to.point, side: to.side } }
			},
		)
		attachments = input.shared_ends.fold_with_index(
			independent_attachments,
			|all, rule, shared_index| {
				geometry = shared.get(shared_index) ?? { junction: { x: 0, y: 0 }, trunk: Polyline([]), branches: [] }
				trunk_points = RouteInternals.route_points(geometry.trunk)
				common_point = trunk_points.last() ?? geometry.junction
				before_common = trunk_points.drop_last(1).last() ?? geometry.junction
				selected_side = if before_common.x < common_point.x {
					Left
				} else if before_common.x > common_point.x {
					Right
				} else if before_common.y < common_point.y {
					Top
				} else {
					Bottom
				}
				rule.edges.fold(
					all,
					|updated, edge_index| {
						old = updated.get(edge_index) ?? { from: { point: common_point, side: selected_side }, to: { point: common_point, side: selected_side } }
						next = match rule.endpoint {
							From => { ..old, from: { point: common_point, side: selected_side } }
							To => { ..old, to: { point: common_point, side: selected_side } }
						}
						updated.set(edge_index, next) ?? []
					},
				)
			},
		)
		outlines = ctx.outlines
		group_crossings = if input.groups.is_empty() {
			raw_routes.map(|_| [])
		} else {
			raw_routes.map_with_index(
				|route, edge_index| {
					portals = ctx.portals.get(edge_index) ?? []
					RouteInternals.route_crossings(route, input.groups, outlines).map(
						|crossing| match portals.find_first(|portal| portal.group == crossing.group and portal.point == crossing.point) {
							Ok(portal) => { group: portal.group, point: portal.point, side: portal.side, offset: portal.offset }
							Err(_) => crossing
						},
					)
				},
			)
		}
		groups = input.groups.map(|group| group.rect)
		shared_routes = input.shared_ends.map_with_index(
			|rule, i| {
				geometry = shared.get(i) ?? { junction: { x: 0, y: 0 }, trunk: Polyline([]), branches: [] }
				{ edges: rule.edges, endpoint: rule.endpoint, junction: geometry.junction, trunk: geometry.trunk, group_crossings: RouteInternals.route_crossings(geometry.trunk, input.groups, outlines) }
			},
		)
		{ layout: { positions: input.positions, routes: raw_routes, bounds: { x: box.min_x, y: box.min_y, width: RouteInternals.covering_span(box.min_x, box.max_x), height: RouteInternals.covering_span(box.min_y, box.max_y) } }, groups, label_anchors: raw_labels, attachments, group_crossings, shared_routes }
	}
}

## Connect nodes whose sizes and centers you already know. The router keeps
## the centers in place and returns horizontal and vertical edge segments
## in input order. Bounds use your coordinate system and may start at a
## negative x or y. Label anchors follow the order of the label requests.
##
## Use `Automatic` to let the router choose a port, `On` to choose a side,
## or `Fixed` to choose a side and an offset from 0 to 1. The offset runs
## left to right on horizontal sides and top to bottom on vertical sides.
## An elliptical node uses its ellipse for attachment and its bounding
## rectangle for clearance.
##
## The router spreads flexible ports along each side. Facing ports can
## share a coordinate for a straight connection. Where space permits,
## parallel edges turn in separate lanes. When two approaches overlap
## on the same line, a flexible port can move along its rectangular
## side to expose the crossing. A loop that starts and ends
## at the same port shares its short exit segment on the return trip.
##
## Use waypoints for positions the route must visit in order. Use guides
## for preferred positions the router may discard to avoid obstacles,
## reversals or self-intersections. The first and last guides help choose
## automatic sides and order flexible ports, even if the route later
## needs a detour. Use `On` to keep a side or `Fixed` to keep an exact port.
##
## A route entering or leaving a group passes through a port on its
## boundary. A group attachment selects that port. A lone crossing
## on a side chosen with `On` can line up
## with the node port inside it. Use `Fixed` to set the crossing exactly.
## The router reduces the gap between ports on a short side.
##
## Clearance is a goal. Overlapping boxes, fixed ports, mandatory waypoints
## or the search limit can leave a route that touches or crosses an obstacle.
## The router still returns geometry when it cannot find a clear path.
##
## Use a shared end to join several edges at one junction. Each member's
## route stops there. Draw the common section once using `shared_routes`.
## Specify the common port on the shared end and omit it from the members.
Route :: {}.{
	Side : [Top, Right, Bottom, Left]
	Endpoint : [From, To]
	Attachment : [Automatic, On(Side), Fixed({ side : Side, offset : F64 })]
	AttachmentRule : { edge : U64, endpoint : Endpoint, attachment : Attachment }
	Outline : [Rectangle, Ellipse]
	BoundaryRule : { node : U64, outline : Outline }
	Group : { rect : Geom.Rect, parent : [Root, Parent(U64)] }
	Membership : { node : U64, group : U64 }
	GroupAttachmentRule : { edge : U64, group : U64, attachment : Attachment }
	LabelPlacement : [Center, Near(Endpoint)]
	EdgeLabel : { edge : U64, width : F64, height : F64, placement : LabelPlacement }
	SharedEndRule : { edges : List(U64), endpoint : Endpoint, attachment : Attachment }
	WaypointRule : { edge : U64, points : List(Geom.Point) }
	GuideRule : { edge : U64, points : List(Geom.Point) }

	## Supply a `graph` of sized nodes and edges and one center in `positions`
	## per node, in node order. Start from `default_input` and add rules as
	## needed. Node, edge and group indices start at zero.
	Input : { graph : { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }, positions : List({ x : F64, y : F64 }), groups : List(Group), memberships : List(Membership), attachments : List(AttachmentRule), group_attachments : List(GroupAttachmentRule), boundaries : List(BoundaryRule), edge_labels : List(EdgeLabel), shared_ends : List(SharedEndRule), waypoints : List(WaypointRule), guides : List(GuideRule) }

	## `obstacle_gap` sets the desired clearance around every node and group
	## box. Between facing sides the router tries a turn halfway across
	## the gap so both ends have room. Obstacles and shared lanes can
	## move that turn closer to one end. If the path starts or ends in
	## a neighboring node’s margin, the search reduces that margin to
	## keep the node clear. If a search cannot clear the boxes,
	## drawings without groups, shared ends or waypoints get
	## one more routing attempt at half the requested clearance.
	##
	## `edge_gap` sets the desired spacing for parallel lanes, flexible
	## group ports and bundles leaving one fixed point. Between facing
	## ports, parallel tracks can move together into an opening. A narrow
	## opening can reduce the spacing. Without groups, shared ends or
	## waypoints, the router also tries to leave one lane beyond the
	## obstacle gap before the first and last turns. A box or a
	## parallel lane can limit how far a turn moves even when the
	## rest of the path is clear.
	## Increase `bend_penalty` to favor fewer turns. A detour between
	## ports counts the turns where it joins the port segments.
	## Increase `shared_path_penalty` to discourage shared paths.
	## Zero disables the corresponding penalty.
	##
	## `max_sweeps` limits passes that reconsider one path at a time.
	## A replacement must reduce crossings or, on a tie, improve shared
	## length, bend count or total length, in that order. A zero penalty
	## skips the corresponding comparison. If a pass finds a conflict,
	## the router can also slide two turns together to remove a pair
	## of crossings. This needs a positive `edge_gap` and a drawing
	## without groups, shared ends or waypoints. Set `max_sweeps` to zero
	## to skip both steps. Lane spacing and straightening still run.
	Settings : { obstacle_gap : F64, bend_penalty : F64, shared_path_penalty : F64, edge_gap : F64, max_sweeps : U64 }
	SelectedAttachment : { point : Geom.Point, side : Side }
	EdgeAttachments : { from : SelectedAttachment, to : SelectedAttachment }
	GroupCrossing : { group : U64, point : Geom.Point, side : Side, offset : F64 }
	SharedRoute : { edges : List(U64), endpoint : Endpoint, junction : Geom.Point, trunk : Geom.Route, group_crossings : List(GroupCrossing) }

	## `layout.routes`, `attachments` and `group_crossings` follow edge order.
	## `label_anchors` follows `edge_labels` and `shared_routes` follows
	## `shared_ends`. Each shared route reports its own group crossings.
	Result : { layout : { positions : List(Geom.Point), routes : List(Geom.Route), bounds : Geom.Rect }, groups : List(Geom.Rect), label_anchors : List(Geom.Point), attachments : List(EdgeAttachments), group_crossings : List(List(GroupCrossing)), shared_routes : List(SharedRoute) }
	Problem := [InvalidNodeWidth(U64), InvalidNodeHeight(U64), PositionCountMismatch, InvalidPosition(U64), InvalidEdgeFrom(U64), InvalidEdgeTo(U64), InvalidAttachmentEdge(U64), InvalidAttachmentOffset(U64), DuplicateAttachment(U64), InvalidGroupRect(U64), InvalidGroupParent(U64), InvalidMembershipNode(U64), InvalidMembershipGroup(U64), DuplicateMembership(U64), InvalidBoundaryNode(U64), DuplicateBoundary(U64), InvalidGroupAttachmentEdge(U64), InvalidGroupAttachmentGroup(U64), InvalidGroupAttachmentOffset(U64), DuplicateGroupAttachment(U64), GroupAttachmentNotBoundary(U64), InvalidLabelEdge(U64), InvalidLabelWidth(U64), InvalidLabelHeight(U64), InvalidWaypointEdge(U64), InvalidWaypoint(U64), DuplicateWaypoints(U64), BlockedWaypoint(U64), InvalidGuideEdge(U64), InvalidGuide(U64), DuplicateGuides(U64), SharedEndNeedsEdges(U64), InvalidSharedEndEdge(U64), DuplicateSharedEndEdge(U64), InvalidSharedEndAttachmentOffset(U64), SharedEndMismatch(U64), SharedEndMemberAttachment(U64), SharedEndOverlap(U64), InvalidObstacleGap, InvalidBendPenalty, InvalidSharedPathPenalty, InvalidEdgeGap].{
		is_eq : _

		## Turn one typed problem into a short explanation for a person reading a
		## log or error message. Numbers identify positions in the corresponding
		## input list and start at zero.
		to_str : Problem -> Str
		to_str = |problem| match problem {
			InvalidNodeWidth(node) => "Node ${node.to_str()} has a width that is negative or not a finite number."
			InvalidNodeHeight(node) => "Node ${node.to_str()} has a height that is negative or not a finite number."
			PositionCountMismatch => "The positions list must contain exactly one position for every node."
			InvalidPosition(node) => "Node ${node.to_str()} has a position whose x or y value is not finite."
			InvalidEdgeFrom(edge) => "Edge ${edge.to_str()} refers to a source node that does not exist."
			InvalidEdgeTo(edge) => "Edge ${edge.to_str()} refers to a target node that does not exist."
			InvalidAttachmentEdge(rule) => "Attachment rule ${rule.to_str()} refers to an edge that does not exist."
			InvalidAttachmentOffset(rule) => "Attachment rule ${rule.to_str()} has an offset outside the range from 0 to 1."
			DuplicateAttachment(rule) => "Attachment rule ${rule.to_str()} repeats a rule for the same end of an edge."
			InvalidGroupRect(group) => "Group ${group.to_str()} has a negative size or a coordinate that is not finite."
			InvalidGroupParent(group) => "Group ${group.to_str()} must refer to an earlier group as its parent."
			InvalidMembershipNode(membership) => "Membership ${membership.to_str()} refers to a node that does not exist."
			InvalidMembershipGroup(membership) => "Membership ${membership.to_str()} refers to a group that does not exist."
			DuplicateMembership(membership) => "Membership ${membership.to_str()} assigns a node that was already assigned to a group."
			InvalidBoundaryNode(rule) => "Boundary rule ${rule.to_str()} refers to a node that does not exist."
			DuplicateBoundary(rule) => "Boundary rule ${rule.to_str()} repeats a rule for the same node."
			InvalidGroupAttachmentEdge(rule) => "Group attachment ${rule.to_str()} refers to an edge that does not exist."
			InvalidGroupAttachmentGroup(rule) => "Group attachment ${rule.to_str()} refers to a group that does not exist."
			InvalidGroupAttachmentOffset(rule) => "Group attachment ${rule.to_str()} has an offset outside the range from 0 to 1."
			DuplicateGroupAttachment(rule) => "Group attachment ${rule.to_str()} repeats a rule for the same edge and group."
			GroupAttachmentNotBoundary(rule) => "Group attachment ${rule.to_str()} must name a group containing exactly one end of its edge."
			InvalidLabelEdge(label) => "Edge label ${label.to_str()} refers to an edge that does not exist."
			InvalidLabelWidth(label) => "Edge label ${label.to_str()} has a width that is negative or not finite."
			InvalidLabelHeight(label) => "Edge label ${label.to_str()} has a height that is negative or not finite."
			InvalidWaypointEdge(rule) => "Waypoint rule ${rule.to_str()} refers to an edge that does not exist."
			InvalidWaypoint(rule) => "Waypoint rule ${rule.to_str()} contains a point whose x or y value is not finite."
			DuplicateWaypoints(rule) => "Waypoint rule ${rule.to_str()} repeats a rule for the same edge."
			BlockedWaypoint(rule) => "Waypoint rule ${rule.to_str()} contains a point inside an unrelated obstacle."
			InvalidGuideEdge(rule) => "Guide rule ${rule.to_str()} refers to an edge that does not exist."
			InvalidGuide(rule) => "Guide rule ${rule.to_str()} contains a point whose x or y value is not finite."
			DuplicateGuides(rule) => "Guide rule ${rule.to_str()} repeats a rule for the same edge."
			SharedEndNeedsEdges(rule) => "Shared end ${rule.to_str()} must contain at least two edges."
			InvalidSharedEndEdge(rule) => "Shared end ${rule.to_str()} refers to an edge that does not exist."
			DuplicateSharedEndEdge(rule) => "Shared end ${rule.to_str()} repeats an edge."
			SharedEndMismatch(rule) => "Every edge in shared end ${rule.to_str()} must have the same node at the selected end."
			InvalidSharedEndAttachmentOffset(rule) => "Shared end ${rule.to_str()} has an attachment offset outside the range from 0 to 1."
			SharedEndMemberAttachment(rule) => "Shared end ${rule.to_str()} conflicts with a member edge attachment at the common node; set the attachment on the shared end only."
			SharedEndOverlap(rule) => "Shared end ${rule.to_str()} contains an edge already used by an earlier shared end."
			InvalidObstacleGap => "The obstacle gap must be a finite number that is zero or greater."
			InvalidBendPenalty => "The bend penalty must be a finite number that is zero or greater."
			InvalidSharedPathPenalty => "The shared-path penalty must be a finite number that is zero or greater."
			InvalidEdgeGap => "The edge gap must be a finite number that is zero or greater."
		}
	}

	## An empty graph with no routing rules. Set `graph` and `positions`
	## to route edges between existing node centers.
	default_input : Input
	default_input = { graph: { nodes: [], edges: [] }, positions: [], groups: [], memberships: [], attachments: [], group_attachments: [], boundaries: [], edge_labels: [], shared_ends: [], waypoints: [], guides: [] }

	## Aim for 8 units of clearance and 6 units between lanes. Allow up to
	## four passes to improve the initial routes.
	default_settings : Settings
	default_settings = { obstacle_gap: 8, bend_penalty: 16, shared_path_penalty: 4, edge_gap: 6, max_sweeps: 4 }

	## Check the graph, positions, routing rules and settings without
	## computing any routes. An empty list means `layout` accepts the input.
	## Otherwise the list contains the same problems in the same order.
	validate : Input, Settings -> List(Problem)
	validate = |input, settings| RouteInternals.problems(input, settings)

	## Check the input and route all edges without moving any node.
	## For left-to-right connections, use `On(Right)` at `From` and
	## `On(Left)` at `To` in `attachments` to request horizontal approaches.
	layout : Input, Settings -> [Ok(Result), Err(List(Problem))]
	layout = |input, settings| {
		problems = Route.validate(input, settings)
		if problems.is_empty() {
			Ok(RouteInternals.compute(input, settings))
		} else {
			Err(problems)
		}
	}
}

expect {
	problem : Route.Problem
	problem = InvalidEdgeTo(3)
	problem.to_str() == "Edge 3 refers to a target node that does not exist."
}

expect Route.layout(Route.default_input, Route.default_settings) == Ok({ layout: { positions: [], routes: [], bounds: Geom.empty_bounds }, groups: [], label_anchors: [], attachments: [], group_crossings: [], shared_routes: [] })

## Placement-independent routing preserves the caller's coordinate frame.
expect {
	positions = [Geom.point(0 - 40, 0 - 20), Geom.point(40, 20)]
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions }
	match Route.layout(input, Route.default_settings) {
		Ok(result) => result.layout.positions == positions and result.layout.bounds.x < 0 and result.layout.bounds.y < 0
		Err(_) => False
	}
}

## Ordered waypoint geometry survives routing and simplification.
expect {
	guide = Geom.point(30, 40)
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions: [Geom.point(0, 0), Geom.point(60, 80)], waypoints: [{ edge: 0, points: [guide] }] }
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.layout.routes.first() {
			Ok(Polyline(points)) => points.contains(guide)
			_ => False
		}
		Err(_) => False
	}
}

expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 1, height: 1 }], edges: [] }, positions: [Geom.point(0, 0)], waypoints: [{ edge: 2, points: [Geom.point(F64.nan, 0)] }, { edge: 2, points: [] }] }
	Route.layout(input, Route.default_settings) == Err([InvalidWaypointEdge(0), InvalidWaypoint(0), InvalidWaypointEdge(1), DuplicateWaypoints(1)])
}

## Soft guides are validated independently from exact waypoints.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 1, height: 1 }], edges: [] }, positions: [Geom.point(0, 0)], guides: [{ edge: 2, points: [Geom.point(F64.nan, 0)] }, { edge: 2, points: [] }] }
	Route.layout(input, Route.default_settings) == Err([InvalidGuideEdge(0), InvalidGuide(0), InvalidGuideEdge(1), DuplicateGuides(1)])
}

## A guide that doubles back is a preference, not an exact geometric
## obligation: the final route remains a simple forward path.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 20, height: 20 }, { width: 20, height: 20 }], edges: [{ from: 0, to: 1 }] },
		positions: [Geom.point(0, 0), Geom.point(120, 0)],
		attachments: [
			{ edge: 0, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) },
			{ edge: 0, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) },
		],
		guides: [{ edge: 0, points: [Geom.point(90, 0), Geom.point(30, 0)] }],
	}
	match Route.layout(input, Route.default_settings) {
		Err(_) => False
		Ok(result) => {
			points = RouteInternals.route_points(result.layout.routes.first() ?? Polyline([]))
			points.fold_with_index(
				True,
				|forward, point, i| match points.get(i + 1) {
					Ok(next) => forward and next.x >= point.x
					Err(_) => forward
				},
			)
		}
	}
}

## Side-only endpoint attachments are flexible ports. Edges sharing one node
## receive stable, distinct positions ordered by their opposite endpoints.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 40 }, 4), edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }] },
		positions: [{ x: 0, y: 30 }, { x: 100, y: 0 }, { x: 100, y: 30 }, { x: 100, y: 60 }],
		attachments: [{ edge: 0, endpoint: From, attachment: On(Right) }, { edge: 1, endpoint: From, attachment: On(Right) }, { edge: 2, endpoint: From, attachment: On(Right) }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => {
			zero = { x: 0, y: 0 }
			a = (result.attachments.get(0) ?? { from: { point: zero, side: Top }, to: { point: zero, side: Top } }).from
			b = (result.attachments.get(1) ?? { from: { point: zero, side: Top }, to: { point: zero, side: Top } }).from
			c = (result.attachments.get(2) ?? { from: { point: zero, side: Top }, to: { point: zero, side: Top } }).from
			a.side == Right and b.side == Right and c.side == Right and a.point.y < b.point.y and b.point.y < c.point.y and b.point.y - a.point.y >= Route.default_settings.edge_gap
		}
		Err(_) => False
	}
}

## Facing ports have eight units of clearance on each side. Fit
## three turns into a narrow or exact opening in either direction.
## When the clearance boxes touch, leave the bundle to path search.
expect {
	check = |distance, sign| {
		input = {
			..Route.default_input,
			graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges: List.repeat({ from: 0, to: 1 }, 3) },
			positions: [Geom.point(0, 0), Geom.point(distance * sign, 30)],
		}
		ctx = RouteInternals.prepare(input, Route.default_settings)
		ranks = RouteInternals.track_ranks(ctx, input.attachments)
		fans = RouteInternals.endpoint_fan_table(ctx.input, { from: ctx.from_terminals, to: ctx.to_terminals })
		tracks = RouteInternals.with_channels(ctx, ranks, fans).tracks
		match tracks {
			[SearchPath, SearchPath, SearchPath] => distance == 36
			[Track(Polyline([_, a, _, _])), Track(Polyline([_, b, _, _])), Track(Polyline([_, c, _, _]))] => {
				distance > 36 and a.x == sign * (distance - 18) and b.x == sign * distance / 2 and c.x == sign * 18
			}
			_ => False
		}
	}
	[1.F64, -1].all(|sign| check(36, sign) and check(44, sign) and check(48, sign))
}

## At a quarter unit of separation, each track needs just one extra
## quarter unit of outward travel. The later approach pass has room
## to lengthen one leg per route to leave space for an arrow.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges: List.repeat({ from: 0, to: 1 }, 2) },
		positions: [Geom.point(0, 0), Geom.point(8, 36.25)],
		attachments: [0.U64, 1].map(
			|edge| [
				{ edge, endpoint: From, attachment: On(Right) },
				{ edge, endpoint: To, attachment: On(Left) },
			],
		).join(),
	}
	ctx = RouteInternals.prepare(input, Route.default_settings)
	ranks = RouteInternals.track_ranks(ctx, input.attachments)
	fans = RouteInternals.endpoint_fan_table(ctx.input, { from: ctx.from_terminals, to: ctx.to_terminals })
	tracks = RouteInternals.with_channels(ctx, ranks, fans).tracks
	outward = |route| match route {
		Polyline([start, a, _, _, b, end]) => a.x - start.x + (end.x - b.x)
		_ => crash "expected four bends"
	}
	match (tracks, Route.layout(input, Route.default_settings)) {
		([Track(a), Track(b)], Ok(result)) => outward(a) == 16.25 and outward(b) == 16.25 and result.layout.routes.map(outward) == [22, 22]
		_ => False
	}
}

## These ports extend past each other. The perpendicular opening is
## eight units wide, so three return tracks fit four units apart.
## Shuffle their port order, reflect either axis and reverse one edge.
expect {
	check = |horizontal, along, across| {
		point = |x, y| if (horizontal) Geom.point(x * along, y * across) else Geom.point(y * across, x * along)
		side = |sign| if (horizontal) (if (sign > 0) Right else Left) else (if (sign > 0) Bottom else Top)
		edges = [{ from: 0.U64, to: 1.U64 }, { from: 1, to: 0 }, { from: 0, to: 1 }]
		attachments = [0.75.F64, 0.25, 0.5].map_with_index(
			|offset, edge| {
				sign = if (edge == 1) 0 - along else along
				at = if (across > 0) offset else 1 - offset
				[
					{ edge, endpoint: From, attachment: Fixed({ side: side(sign), offset: at }) },
					{ edge, endpoint: To, attachment: Fixed({ side: side(0 - sign), offset: at }) },
				]
			},
		).join()
		input = {
			..Route.default_input,
			graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges },
			positions: [point(0, 0), point(8, 44)],
			attachments,
		}
		match Route.layout(input, Route.default_settings) {
			Err(_) => False
			Ok(result) => result.layout.routes == [
				Polyline([point(10, 5), point(18, 5), point(18, 18), point(-18, 18), point(-18, 49), point(-2, 49)]),
				Polyline([point(-2, 39), point(-10, 39), point(-10, 26), point(26, 26), point(26, -5), point(10, -5)]),
				Polyline([point(10, 0), point(22, 0), point(22, 22), point(-14, 22), point(-14, 44), point(-2, 44)]),
			]
		}
	}
	signs = [1.F64, -1]
	[True, False].all(|horizontal| signs.all(|along| signs.all(|across| check(horizontal, along, across))))
}

## Coincident interior channel segments receive stable lanes while route ends
## remain anchored. Horizontal and vertical channel passes use edge_gap.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 0, height: 0 }, 4), edges: [{ from: 0, to: 1 }, { from: 2, to: 3 }] },
		positions: [{ x: 0, y: 0 }, { x: 50, y: 100 }, { x: 0, y: 10 }, { x: 50, y: 90 }],
		attachments: [
			{ edge: 0, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) },
			{ edge: 0, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) },
			{ edge: 1, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) },
			{ edge: 1, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) },
		],
	}
	routes = [
		Polyline([{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 10, y: 20 }, { x: 20, y: 20 }, { x: 20, y: 60 }, { x: 40, y: 60 }, { x: 40, y: 100 }, { x: 50, y: 100 }]),
		Polyline([{ x: 0, y: 10 }, { x: 15, y: 10 }, { x: 15, y: 20 }, { x: 20, y: 20 }, { x: 20, y: 60 }, { x: 35, y: 60 }, { x: 35, y: 90 }, { x: 50, y: 90 }]),
	]
	nudged = RouteInternals.nudge_routes(routes, input, Route.default_settings)
	first = RouteInternals.route_points(nudged.get(0) ?? Polyline([]))
	second = RouteInternals.route_points(nudged.get(1) ?? Polyline([]))
	(first.get(3) ?? { x: 0, y: 0 }).x + Route.default_settings.edge_gap == (second.get(3) ?? { x: 0, y: 0 }).x
		and first.first() == Ok({ x: 0, y: 0 })
		and first.last() == Ok({ x: 50, y: 100 })
		and second.first() == Ok({ x: 0, y: 10 })
		and second.last() == Ok({ x: 50, y: 90 })
}

## The first and last tracks do not overlap, but each overlaps the
## middle one. Keep the three turns in order outside a fixed group.
expect {
	ids = [0.U64, 1, 2]
	p = Geom.point
	ys = [49.F64, 102, 150]
	y = |i| ys.get(i) ?? crash "missing ordinate"
	[False, True].all(
		|reverse| {
			input = {
				..Route.default_input,
				graph: {
					nodes: List.repeat({ width: 36.F64, height: 24.F64 }, 3).append({ width: 54, height: 40 }),
					edges: ids.map(|i| if (reverse) { from: 3, to: i } else { from: i, to: 3 }),
				},
				positions: ys.map(|h| p(50, h)).append(p(277, 157.5)),
				groups: [{ rect: { x: 0, y: 0, width: 112, height: 194 }, parent: Root }],
				memberships: ids.map(|node| { node, group: 0 }),
				attachments: ids.join_map(
					|edge| [
						{ edge, endpoint: if (reverse) To else From, attachment: Fixed({ side: Right, offset: 0.5 }) },
						{ edge, endpoint: if (reverse) From else To, attachment: Fixed({ side: Left, offset: (edge + 1).to_f64() / 4 }) },
					],
				),
				group_attachments: ids.map(|edge| { edge, group: 0, attachment: Fixed({ side: Right, offset: y(edge) / 194 }) }),
			}
			match Route.layout(input, { ..Route.default_settings, obstacle_gap: 30 }) {
				Err(_) => False
				Ok(result) => {
					var $last = 226.F64
					var $ok = True
					for i in ids {
						points = RouteInternals.route_points(result.layout.routes.get(i) ?? Polyline([]))
						match (if (reverse) RouteInternals.reverse_points(points) else points, result.group_crossings.get(i)) {
							([v, port, a, b, end], Ok([crossing])) => {
								preserved = v == p(68, y(i)) and port == p(112, y(i)) and crossing.point == port and crossing.side == Right
								attached = a.y == port.y and b.y == end.y and end == p(250, 147.5 + i.to_f64() * 10)
								$ok = $ok and preserved and attached and a.x == b.x and a.x >= 142 and a.x + 6 <= $last
								$last = a.x
							}
							_ => {
								$ok = False
							}
						}
					}
					$ok
				}
			}
		},
	)
}

## Leave the portal and both escapes clear, and check obstacles
## along the new track. The interior jog stays in place.
expect {
	p = Geom.point
	edge = { from: 0.U64, to: 1.U64 }
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 20 }, 3), edges: [edge] },
		positions: [p(40, 50), p(150, 250), p(100, 150)],
		groups: [{ rect: { x: 0, y: 0, width: 100, height: 100 }, parent: Root }],
		memberships: [{ node: 0, group: 0 }],
		attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Bottom, offset: 0.5 }) }, { edge: 0, endpoint: To, attachment: Fixed({ side: Top, offset: 0.5 }) }],
		group_attachments: [{ edge: 0, group: 0, attachment: Fixed({ side: Bottom, offset: 0.5 }) }],
	}
	ctx = RouteInternals.prepare(input, Route.default_settings)
	path = |y| Polyline([p(40, 60), p(40, 80), p(50, 80), p(50, 100), p(50, y), p(150, y), p(150, 240)])
	others = RouteIndex.set_route(RouteIndex.segments(2), 1, [p(150, 172), p(150, 178)])
	try_lane = |lane| RouteInternals.nudge_portal(ctx, path(200), 0, edge, [40, 80, 50, 50, lane, 150])
	exterior = |y| Polyline(RouteInternals.route_points(path(y)).drop_first(3))
	try_lane(180) == path(180) and try_lane(150) == path(200) and try_lane(104) == path(200) and try_lane(236) == path(200)
		and RouteInternals.extension_occupied(exterior(200), exterior(170), others, 0)
		and !RouteInternals.extension_occupied(exterior(200), exterior(180), others, 0)
}

## A crowded grid of identical elbows must keep both fixed endpoints.
## Horizontal legs ending on a new lane do not occupy it or cross it.
expect {
	n = 128.U64
	p = Geom.point
	edges = List.repeat({ from: 0.U64, to: 1.U64 }, n)
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 0, height: 0 }, 2), edges },
		positions: [p(0, 0), p(2000, 1000)],
		attachments: edges.map_with_index(|_, edge| [{ edge, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) }, { edge, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) }]).join(),
	}
	elbow = |x| Polyline([p(0, 0), p(x, 0), p(x, 1000), p(2000, 1000)])
	routes = List.repeat(elbow(1000), n)
	expected = edges.map_with_index(|_, i| elbow(1000 + (i.to_f64() - 63.5) * 6))
	RouteInternals.nudge_routes(routes, input, Route.default_settings) == expected
}

## The crossing count includes only live segments of other edges.
## The four horizontal lines share an inverted inner y range.
expect {
	p = Geom.point
	lines = [1.F64, 2, 3, 4].fold_with_index(RouteIndex.segments(5), |acc, y, i| RouteIndex.set_route(acc, i, [p(0, y), p(10, y)]))
	replaced = RouteIndex.set_route(lines, 2, [p(5, 0), p(5, 2.5)])
	others = RouteIndex.set_route(replaced, 4, [p(8, 0), p(8, 5)])
	route = Polyline([p(0, 0), p(5, 0), p(5, 5), p(10, 5)])
	RouteInternals.crossings_up_to(route, others, 1, U64.highest) == 2
		and RouteInternals.crossings_up_to(route, others, 1, 0) > 0
		and RouteInternals.lane_occupied(route, others, 1)
		and !RouteInternals.lane_occupied(route, others, 2)
}

## Fractional overlaps occupy a lane. A collinear segment touching
## just its endpoint, a perpendicular crossing and a dead span do not.
expect {
	p = Geom.point
	route = Polyline([p(0, 0), p(0, 5), p(10, 5), p(10, 10)])
	ends = RouteIndex.set_route(RouteIndex.segments(3), 0, [p(-10, 5), p(0, 5)])
	cross = RouteIndex.set_route(ends, 1, [p(2, 0), p(2, 10)])
	partial = RouteIndex.set_route(cross, 2, [p(9.75, 5), p(11, 5)])
	moved = RouteIndex.set_route(partial, 2, [p(9.75, 6), p(11, 6)])
	RouteInternals.lane_occupied(route, partial, 0)
		and !RouteInternals.lane_occupied(route, partial, 2)
		and !RouteInternals.lane_occupied(route, moved, 1)
}

## Source order would move the first track left across the second
## route. Reflecting the lane offsets separates both without a crossing.
expect {
	p = Geom.point
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 0, height: 0 }, 4), edges: [{ from: 0, to: 1 }, { from: 2, to: 3 }] },
		positions: [p(0, 0), p(100, 50), p(0, 10), p(100, 60)],
		attachments: [0.U64, 1].map(|edge| [{ edge, endpoint: From, attachment: On(Right) }, { edge, endpoint: To, attachment: On(Left) }]).join(),
	}
	routes = [Polyline([p(0, 0), p(50, 0), p(50, 50), p(100, 50)]), Polyline([p(0, 10), p(50, 10), p(50, 60), p(100, 60)])]
	RouteInternals.nudge_routes(routes, input, Route.default_settings) == [Polyline([p(0, 0), p(53, 0), p(53, 50), p(100, 50)]), Polyline([p(0, 10), p(47, 10), p(47, 60), p(100, 60)])]
}

## Every containment boundary receives an implicit Automatic portal. The
## route crosses it once and perpendicularly even without an authored rule.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] },
		positions: [{ x: 20, y: 30 }, { x: 140, y: 30 }],
		groups: [{ rect: { x: 0, y: 0, width: 60, height: 60 }, parent: Root }],
		memberships: [{ node: 0, group: 0 }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.group_crossings.first() {
			Ok([crossing]) => crossing.group == 0 and crossing.side == Right and crossing.offset >= 0 and crossing.offset <= 1
			_ => False
		}
		Err(_) => False
	}
}

## Shared ends return one trunk while their source-aligned branch routes meet
## at exactly one junction. The default remains opt-in and empty.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 12, height: 12 }, { width: 12, height: 12 }, { width: 16, height: 12 }], edges: [{ from: 0, to: 2 }, { from: 1, to: 2 }] },
		positions: [{ x: 0, y: 80 }, { x: 80, y: 80 }, { x: 40, y: 0 }],
		shared_ends: [{ edges: [0, 1], endpoint: To, attachment: On(Bottom) }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.shared_routes.first() {
			Ok(shared) => {
				branch_ends = result.layout.routes.map(|route| RouteInternals.route_points(route).last())
				trunk = RouteInternals.route_points(shared.trunk)
				to_point = match result.attachments.get(0) {
					Ok(ends) => Ok(ends.to.point)
					Err(_) => Err(NoAttachment)
				}
				final_approach = match (trunk.drop_last(1).last(), trunk.last(), result.attachments.get(0)) {
					(Ok(before), Ok(at_node), Ok(ends)) => before.x == at_node.x and before.y > at_node.y and ends.to.side == Bottom
					_ => False
				}
				branch_ends == [Ok(shared.junction), Ok(shared.junction)] and trunk.first() == Ok(shared.junction) and trunk.last() == to_point and final_approach
			}
			Err(_) => False
		}
		Err(_) => False
	}
}

## A shared end owns its common attachment. Invalid shared offsets and
## ambiguous member-edge rules are reported together in shared-rule order.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 2 }, { from: 1, to: 2 }] },
		positions: [{ x: 0, y: 40 }, { x: 40, y: 40 }, { x: 20, y: 0 }],
		attachments: [{ edge: 0, endpoint: To, attachment: On(Bottom) }],
		shared_ends: [{ edges: [0, 1], endpoint: To, attachment: Fixed({ side: Bottom, offset: 2 }) }],
	}
	Route.layout(input, Route.default_settings) == Err([InvalidSharedEndAttachmentOffset(0), SharedEndMemberAttachment(0)])
}

## Labels on an ordinary association remain near that edge when separate
## inheritance edges use a shared trunk. Normal candidates expand locally
## before the final exterior fallback, and label order remains input-aligned.
expect {
	input = {
		..Route.default_input,
		graph: {
			nodes: [{ width: 120, height: 48 }, { width: 120, height: 48 }, { width: 120, height: 48 }, { width: 120, height: 48 }, { width: 112, height: 64 }],
			edges: [{ from: 1, to: 0 }, { from: 2, to: 0 }, { from: 3, to: 0 }, { from: 4, to: 1 }],
		},
		positions: [{ x: 220, y: 40 }, { x: 140, y: 240 }, { x: 280, y: 240 }, { x: 420, y: 240 }, { x: 0, y: 240 }],
		edge_labels: [{ edge: 3, width: 54, height: 18, placement: Center }, { edge: 3, width: 18, height: 18, placement: Near(From) }, { edge: 3, width: 26, height: 18, placement: Near(To) }],
		shared_ends: [{ edges: [0, 1, 2], endpoint: To, attachment: On(Bottom) }],
	}
	match Route.layout(input, Route.default_settings) {
		Err(_) => False
		Ok(result) => {
			association_from = result.layout.positions.get(4) ?? { x: 0, y: 0 }
			association_to = result.layout.positions.get(1) ?? { x: 0, y: 0 }
			edge_y = (association_from.y + association_to.y) / 2
			near_edge = result.label_anchors.all(|anchor| (anchor.y - edge_y).abs() <= 120)
			association = result.layout.routes.get(3) ?? Polyline([])
			local = input.edge_labels.fold_with_index(
				True,
				|ok, label, i| {
					anchor = result.label_anchors.get(i) ?? { x: F64.infinity, y: F64.infinity }
					desired = RouteInternals.anchor_for(association, label.placement)
					ok and (anchor.x - desired.x).abs() + (anchor.y - desired.y).abs() <= 120
				},
			)
			inside = result.label_anchors.fold_with_index(
				True,
				|ok, anchor, i| {
					label = input.edge_labels.get(i) ?? { edge: 0, width: 0, height: 0, placement: Center }
					ok and anchor.x - label.width / 2 >= 0 and anchor.y - label.height / 2 >= 0 and anchor.x + label.width / 2 <= result.layout.bounds.width and anchor.y + label.height / 2 <= result.layout.bounds.height
				},
			)
			result.label_anchors.len() == 3 and near_edge and local and inside
		}
	}
}

expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions: [{ x: 0, y: 0 }, { x: 40, y: 20 }], attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) }], edge_labels: [{ edge: 0, width: 8, height: 4, placement: Center }] }
	match Route.layout(input, Route.default_settings) {
		Ok(result) => result.layout.routes.len() == 1 and result.label_anchors.len() == 1
		Err(_) => False
	}
}

## Nested group attachments are applied in ancestry order even when their
## sparse rules arrive in the opposite order. Each selected portal is retained
## as a route point and reported with its side and normalized offset.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] },
		positions: [{ x: 30, y: 40 }, { x: 150, y: 40 }, { x: 85, y: 50 }],
		groups: [{ rect: { x: 0, y: 0, width: 100, height: 100 }, parent: Root }, { rect: { x: 10, y: 10, width: 60, height: 60 }, parent: Parent(0) }],
		memberships: [{ node: 0, group: 1 }],
		group_attachments: [{ edge: 0, group: 0, attachment: Fixed({ side: Right, offset: 0.75 }) }, { edge: 0, group: 1, attachment: Fixed({ side: Right, offset: 0.25 }) }],
	}
	match Route.layout(input, Route.default_settings) {
		Err(_) => False
		Ok(result) => match result.layout.routes.first() {
			Ok(Polyline(points)) => {
				outer = result.groups.get(0) ?? Geom.empty_bounds
				inner = result.groups.get(1) ?? Geom.empty_bounds
				inner_portal = { x: inner.x + inner.width, y: inner.y + inner.height * 0.25 }
				outer_portal = { x: outer.x + outer.width, y: outer.y + outer.height * 0.75 }
				inner_index = points.find_first_index(|point| point == inner_portal)
				outer_index = points.find_first_index(|point| point == outer_portal)
				inner_crossing = (result.group_crossings.first() ?? []).find_first(|crossing| crossing.group == 1 and crossing.point == inner_portal)
				outer_crossing = (result.group_crossings.first() ?? []).find_first(|crossing| crossing.group == 0 and crossing.point == outer_portal)
				blocker = result.layout.positions.get(2) ?? { x: 0, y: 0 }
				blocker_box = { min_x: blocker.x - 5 - Route.default_settings.obstacle_gap, min_y: blocker.y - 5 - Route.default_settings.obstacle_gap, max_x: blocker.x + 5 + Route.default_settings.obstacle_gap, max_y: blocker.y + 5 + Route.default_settings.obstacle_gap }
				clear = points.fold_with_index(
					True,
					|ok, point, i| match points.get(i + 1) {
						Ok(next) => ok and RouteInternals.segment_hits(point, next, blocker_box) == False
						Err(_) => ok
					},
				)
				crosses_perpendicularly = |index, portal| if index == 0 or index + 1 >= points.len() {
					False
				} else {
					before = points.get(index - 1) ?? portal
					after = points.get(index + 1) ?? portal
					before.y == portal.y and after.y == portal.y and before.x < portal.x and after.x > portal.x
				}
				match (inner_index, outer_index, inner_crossing, outer_crossing) {
					(Ok(a), Ok(b), Ok(ic), Ok(oc)) => clear and a < b and crosses_perpendicularly(a, inner_portal) and crosses_perpendicularly(b, outer_portal) and ic.side == Right and ic.offset == 0.25 and oc.side == Right and oc.offset == 0.75
					_ => False
				}
			}
			_ => False
		}
	}
}

## All independent group-attachment problems are reported in sparse-rule
## order, including a valid group that does not separate the edge endpoints.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 1, height: 1 }, { width: 1, height: 1 }], edges: [{ from: 0, to: 1 }] },
		positions: [{ x: 0, y: 0 }, { x: 1, y: 1 }],
		groups: [{ rect: { x: 0, y: 0, width: 10, height: 10 }, parent: Root }],
		memberships: [{ node: 0, group: 0 }, { node: 1, group: 0 }],
		group_attachments: [{ edge: 9, group: 9, attachment: Fixed({ side: Top, offset: 2 }) }, { edge: 0, group: 0, attachment: Automatic }, { edge: 0, group: 0, attachment: On(Left) }],
	}
	Route.layout(input, Route.default_settings) == Err([InvalidGroupAttachmentEdge(0), InvalidGroupAttachmentGroup(0), InvalidGroupAttachmentOffset(0), GroupAttachmentNotBoundary(1), DuplicateGroupAttachment(2), GroupAttachmentNotBoundary(2)])
}

## A degenerate group boundary still has a finite, defined portal. An offset
## along a zero-length side is reported as zero.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 0, height: 0 }, { width: 0, height: 0 }], edges: [{ from: 0, to: 1 }] },
		positions: [{ x: 0, y: 0 }, { x: 20, y: 20 }],
		groups: [{ rect: { x: 5, y: 5, width: 0, height: 10 }, parent: Root }],
		memberships: [{ node: 0, group: 0 }],
		group_attachments: [{ edge: 0, group: 0, attachment: Fixed({ side: Top, offset: 0.7 }) }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match (result.group_crossings.first() ?? []).find_first(|crossing| crossing.group == 0) {
			Ok(crossing) => crossing.side == Top and crossing.offset == 0 and F64.is_finite(crossing.point.x) and F64.is_finite(crossing.point.y)
			Err(_) => False
		}
		Err(_) => False
	}
}

expect {
	bad = { ..Route.default_input, graph: { nodes: [{ width: 0 - 1.0, height: F64.nan }], edges: [{ from: 0, to: 2 }] }, positions: [] }
	Route.layout(bad, { ..Route.default_settings, obstacle_gap: 0 - 1.0 }) == Err([InvalidNodeWidth(0), InvalidNodeHeight(0), PositionCountMismatch, InvalidEdgeTo(0), InvalidObstacleGap])
}

## A large bend penalty selects the equally clear candidate with fewer bends.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions: [{ x: 0, y: 0 }, { x: 40, y: 20 }] }
	match (Route.layout(input, { ..Route.default_settings, bend_penalty: 0 }), Route.layout(input, { ..Route.default_settings, bend_penalty: 1000 })) {
		(Ok(a), Ok(b)) => a.layout.routes.len() == b.layout.routes.len()
		_ => False
	}
}

## Two labels on crossing routes are placed in distinct clear boxes.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 8, height: 8 }, { width: 8, height: 8 }, { width: 8, height: 8 }, { width: 8, height: 8 }], edges: [{ from: 0, to: 1 }, { from: 2, to: 3 }] }, positions: [{ x: 0, y: 0 }, { x: 60, y: 60 }, { x: 0, y: 60 }, { x: 60, y: 0 }], edge_labels: [{ edge: 0, width: 20, height: 10, placement: Center }, { edge: 1, width: 20, height: 10, placement: Center }] }
	match Route.layout(input, Route.default_settings) {
		Ok(result) =>
			match (result.label_anchors, result.layout.routes) {
				([a, b], [first, second]) => {
					clear = |anchor, route| {
						box = RouteInternals.label_reach(anchor, 20, 10, 0)
						points = RouteInternals.route_points(route)
						points.drop_last(1).map2(points.drop_first(1), |p, q| RouteInternals.segment_hits(p, q, box)).all(|hit| !hit)
					}
					((a.x - b.x).abs() >= 20 or (a.y - b.y).abs() >= 10) and clear(a, second) and clear(b, first)
				}
				_ => False
			}
		Err(_) => False
	}
}

## Several labels may describe one edge. Their anchors remain aligned with
## label input order, and endpoint roles choose opposite parts of the route.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions: [{ x: 0, y: 0 }, { x: 200, y: 0 }], edge_labels: [{ edge: 0, width: 12, height: 6, placement: Near(From) }, { edge: 0, width: 24, height: 8, placement: Center }, { edge: 0, width: 12, height: 6, placement: Near(To) }] }
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match (result.label_anchors.get(0), result.label_anchors.get(1), result.label_anchors.get(2)) {
			(Ok(from_label), Ok(center_label), Ok(to_label)) => from_label.x < center_label.x and center_label.x < to_label.x
			_ => False
		}
		Err(_) => False
	}
}

## Ellipse attachments follow the curved boundary for automatic and fixed
## endpoints while keeping a cardinal departure side for orthogonal routing.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 20, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions: [{ x: 0, y: 0 }, { x: 40, y: 20 }], boundaries: [{ node: 0, outline: Ellipse }], attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Right, offset: 0.75 }) }] }
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.attachments.first() {
			Ok(ends) => {
				local_x = ends.from.point.x - (result.layout.positions.first() ?? Geom.point(0, 0)).x
				local_y = ends.from.point.y - (result.layout.positions.first() ?? Geom.point(0, 0)).y
				(local_x * local_x) / 100 + (local_y * local_y) / 25 > 0.999999 and (local_x * local_x) / 100 + (local_y * local_y) / 25 < 1.000001 and ends.from.side == Right
			}
			Err(_) => False
		}
		Err(_) => False
	}
}

## The center of the bottom face has a clear path to both turns.
## A fixed port nearer the right corner needs a different escape.
expect {
	ports = |edge, offset| [
		{ edge, endpoint: From, attachment: Fixed({ side: Bottom, offset }) },
		{ edge, endpoint: To, attachment: Fixed({ side: Top, offset }) },
	]
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 40, height: 40 }, { width: 40, height: 40 }, { width: 6, height: 8 }], edges: List.repeat({ from: 0, to: 1 }, 2) },
		positions: [Geom.point(0, 0), Geom.point(80, 160), Geom.point(15, 50)],
		attachments: ports(0, 0.875).concat(ports(1, 0.125)),
	}
	settings = { ..Route.default_settings, max_sweeps: 0 }
	match Route.layout(input, settings) {
		Ok(result) => {
			ctx = RouteInternals.context(input, settings, RouteInternals.index_groups(input))
			result.layout.routes.all(|r| RouteInternals.clear_path(ctx, RouteInternals.route_points(r), 0, 1))
		}
		Err(_) => False
	}
}

## A neighbor leaves only four units between the two clearance zones.
## Use that space to separate the turns without reversing their order.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 48, height: 28 }, { width: 80, height: 40 }, { width: 64, height: 34 }], edges: List.repeat({ from: 0, to: 2 }, 2) },
		positions: [{ x: 24, y: 69 }, { x: 108, y: 69 }, { x: 150, y: 133 }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.layout.routes {
			[Polyline([_, a, _, _]), Polyline([_, b, _, _])] => b.x >= 56 and a.x > b.x and a.x <= 60
			_ => False
		}
		Err(_) => False
	}
}

## Two walls leave an opening to one side of the midpoint. Three turns
## fit between their clearance boxes at 48 and 62. Equal turns would
## merge tracks even if the drawing had no crossings.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 20 }, 4), edges: List.repeat({ from: 0, to: 1 }, 3) },
		positions: [Geom.point(0, 0), Geom.point(200, 100), Geom.point(80, 0), Geom.point(30, 100)],
	}
	settings = Route.default_settings
	match Route.layout(input, settings) {
		Err(_) => False
		Ok(result) => match result.layout.routes {
			[Polyline([_, a, _, _]), Polyline([_, b, _, _]), Polyline([_, c, _, _])] => [a.x, b.x, c.x] == [61, 55, 49] and Route.layout(input, { ..settings, max_sweeps: 0 }) == Ok(result)
			_ => False
		}
	}
}

## A wider node beside the destination blocks the first centered track.
## All three leftward routes must move together to preserve their spacing.
## The wall ends at 388. With eight units of clearance and two six-unit
## gaps the last turn can reach 408, leaving 12 units to the port at 420.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 48, height: 34 }, { width: 80, height: 40 }, { width: 48, height: 24 }], edges: List.repeat({ from: 0, to: 2 }, 3) },
		positions: [{ x: 444, y: 78 }, { x: 348, y: 78 }, { x: 348, y: 139 }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.layout.routes {
			[Polyline([_, a, _, _]), Polyline([_, b, _, _]), Polyline([_, c, _, _])] => [a.x, b.x, c.x] == [396, 402, 408]
			_ => False
		}
		Err(_) => False
	}
}

## Parallel edges bound to the same visible ports keep a complete terminal
## escape before their lanes separate. In particular, post-routing lane
## refinement cannot move either route back onto a node boundary.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 160, height: 64 }, { width: 220, height: 88 }], edges: [{ from: 0, to: 1 }, { from: 0, to: 1 }] },
		positions: [{ x: 245, y: 80 }, { x: 180, y: 338 }],
		attachments: [
			{ edge: 0, endpoint: From, attachment: Fixed({ side: Bottom, offset: 0.5 }) },
			{ edge: 0, endpoint: To, attachment: Fixed({ side: Top, offset: 0.5 }) },
			{ edge: 1, endpoint: From, attachment: Fixed({ side: Bottom, offset: 0.5 }) },
			{ edge: 1, endpoint: To, attachment: Fixed({ side: Top, offset: 0.5 }) },
		],
	}
	match Route.layout(input, Route.default_settings) {
		Err(_) => False
		Ok(result) => result.layout.routes.fold_with_index(
			True,
			|ok, route, i| {
				edge = input.graph.edges.get(i) ?? { from: 0, to: 1 }
				a = RouteInternals.terminal(i, From, edge, input)
				b = RouteInternals.terminal(i, To, edge, input)
				RouteInternals.terminal_path_valid(RouteInternals.context(input, Route.default_settings, RouteInternals.index_groups(input)), RouteInternals.route_points(route), edge, a, b) and ok
			},
		)
	}
}

## Side-only and automatic ellipse attachments use the same declared outline.
expect {
	base = { ..Route.default_input, graph: { nodes: [{ width: 20, height: 10 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 1 }] }, positions: [{ x: 0, y: 0 }, { x: 40, y: 20 }], boundaries: [{ node: 0, outline: Ellipse }] }
	edge = base.graph.edges.first() ?? { from: 0, to: 1 }
	automatic = RouteInternals.terminal(0, From, edge, base)
	on_top = RouteInternals.terminal(0, From, edge, { ..base, attachments: [{ edge: 0, endpoint: From, attachment: On(Top) }] })
	automatic_value = (automatic.point.x * automatic.point.x) / 100 + (automatic.point.y * automatic.point.y) / 25
	automatic_value > 0.999999 and automatic_value < 1.000001 and on_top.point == { x: 0, y: 0 - 5.0 } and on_top.side == Top
}

## Boundary problems are aggregated and identify positions in the sparse
## rule list, including a repeated rule for an otherwise valid node.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }], edges: [] }, positions: [{ x: 0, y: 0 }], boundaries: [{ node: 4, outline: Ellipse }, { node: 0, outline: Ellipse }, { node: 0, outline: Rectangle }] }
	Route.layout(input, Route.default_settings) == Err([InvalidBoundaryNode(0), DuplicateBoundary(2)])
}

## A valid corridor that needs more than one dogleg is found around an
## unrelated node, and every returned segment remains axis-aligned and clear.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 30, height: 30 }, { width: 10, height: 10 }], edges: [{ from: 0, to: 2 }] }, positions: [{ x: 0, y: 0 }, { x: 50, y: 0 }, { x: 100, y: 0 }] }
	match Route.layout(input, Route.default_settings) {
		Err(_) => False
		Ok(result) => match (result.layout.routes.first(), result.layout.positions.get(1)) {
			(Ok(Polyline(points)), Ok(center)) => {
				box = { min_x: center.x - 15 - Route.default_settings.obstacle_gap, min_y: center.y - 15 - Route.default_settings.obstacle_gap, max_x: center.x + 15 + Route.default_settings.obstacle_gap, max_y: center.y + 15 + Route.default_settings.obstacle_gap }
				points.fold_with_index(
					True,
					|clear, a, i| match points.get(i + 1) {
						Ok(b) => clear and (a.x == b.x or a.y == b.y) and RouteInternals.segment_hits(a, b, box) == False
						Err(_) => clear
					},
				)
			}
			_ => False
		}
	}
}

## A tall wall needs a wider search for the initial connection. Refining
## a clear detour keeps it when the local window has no way through.
## A blocked connection still gets the wider search.
expect {
	edge = { from: 0.U64, to: 2.U64 }
	input = { ..Route.default_input, graph: { nodes: [{ width: 10, height: 10 }, { width: 30, height: 400 }, { width: 10, height: 10 }], edges: [edge] }, positions: [Geom.point(0, 0), Geom.point(50, 0), Geom.point(100, 0)] }
	ctx = RouteInternals.prepare(input, Route.default_settings)
	rank = { rank: 0.U64, count: 1.U64 }
	prior = { segments: RouteIndex.segments(1), excluded: 0.U64 }
	route = |previous| RouteInternals.route_one(ctx, 0, edge, rank, { from: rank, to: rank }, prior, True, previous).route
	initial = route(Initial)
	blocked = Polyline([Geom.point(5, 0), Geom.point(95, 0)])
	detour = Polyline([Geom.point(5, 0), Geom.point(20, 0), Geom.point(20, 220), Geom.point(80, 220), Geom.point(80, 0), Geom.point(95, 0)])
	initial != blocked and RouteInternals.clear_path(ctx, RouteInternals.route_points(initial), 0, 2)
		and route(Refine(blocked)) == initial and route(Refine(detour)) == detour
}

## fuzz regression: repeated self-loops on zero-size nodes at coincident
## positions still consist entirely of horizontal and vertical segments.
expect {
	input = { ..Route.default_input, graph: { nodes: [{ width: 7, height: 7 }, { width: 7, height: 7 }, { width: 7, height: 7 }, { width: 7, height: 7 }, { width: 7, height: 7 }, { width: 7, height: 7 }, { width: 7, height: 7 }], edges: [{ from: 5, to: 5 }, { from: 0, to: 0 }, { from: 0, to: 0 }, { from: 0, to: 0 }] }, positions: [{ x: 53, y: 53 }, { x: 53, y: 53 }, { x: 53, y: 53 }, { x: 53, y: 53 }, { x: 53, y: 53 }, { x: 53, y: 53 }, { x: 53, y: 53 }] }
	match Route.layout(input, Route.default_settings) {
		Ok(result) => result.layout.routes.all(
			|route| match route {
				Polyline(points) => points.fold_with_index(
					True,
					|ok, a, i| match points.get(i + 1) {
						Ok(b) => ok and (a.x == b.x or a.y == b.y)
						Err(_) => ok
					},
				)
				_ => False
			},
		)
		Err(_) => False
	}
}

## Refinement must consider exactly the routes that the full score would
## flag. A shared endpoint is harmless. A shared length counts only when
## the caller penalizes it. Exclude the route under consideration.
expect {
	index = RouteIndex.set_route(RouteIndex.segments(2), 0, [Geom.point(-10, 0), Geom.point(10, 0)])
	paths = [
		Polyline([Geom.point(0, -8), Geom.point(0, 8)]),
		Polyline([Geom.point(0, 0), Geom.point(0, 8)]),
		Polyline([Geom.point(0, 0), Geom.point(0.25, 0)]),
		Polyline([Geom.point(-2, -2), Geom.point(2, -2), Geom.point(2, 2)]),
		Polyline([Geom.point(10, 0), Geom.point(12, 0)]),
	]
	paths.all(
		|route| [0.U64, 1].all(
			|excluded| [0.F64, 4].all(
				|penalty| {
					settings = { ..Route.default_settings, shared_path_penalty: penalty }
					score = RouteInternals.route_stats(route, index, excluded, settings)
					RouteInternals.has_conflict(route, index, excluded, settings) == (score.crossings > 0 or score.shared > 0)
				},
			),
		),
	)
}

expect {
	input = { ..Route.default_input, graph: { nodes: [], edges: [{ from: 1, to: 2 }] } }
	settings = { ..Route.default_settings, obstacle_gap: -1 }
	problems = Route.validate(input, settings)
	problems == [InvalidEdgeFrom(0), InvalidEdgeTo(0), InvalidObstacleGap]
		and Route.layout(input, settings) == Err(problems)
		and Route.validate(Route.default_input, Route.default_settings).is_empty()
}

## A detour crosses each intervening line twice. Returning to the
## straight track removes every crossing and attains the distance
## between ports. Check the sweep before lane spacing can move a turn.
expect {
	p = Geom.point
	check = |rows| {
		ids = List.repeat({}, rows).map_with_index(|_, i| i)
		input = {
			..Route.default_input,
			graph: {
				nodes: List.repeat({ width: 10, height: 10 }, rows * 2),
				edges: ids.map(|i| { from: 2 * i, to: 2 * i + 1 }),
			},
			positions: ids.join_map(|i| [p(0, 40 * i.to_f64()), p(100, 40 * i.to_f64())]),
		}
		ctx = RouteInternals.prepare(input, Route.default_settings)
		ranks = RouteInternals.track_ranks(ctx, input.attachments)
		fans = RouteInternals.endpoint_fan_table(ctx.input, { from: ctx.from_terminals, to: ctx.to_terminals })
		straight = ids.map(|i| [p(5, 40 * i.to_f64()), p(95, 40 * i.to_f64())])
		y = 40 * rows.to_f64()
		detour = [p(5, 0), p(25, 0), p(25, y), p(75, y), p(75, 0), p(95, 0)]
		lines = straight.set(0, detour) ?? crash "missing first track"
		segments = lines.fold_with_index(RouteIndex.empty(ctx.mode, rows), |index, points, i| RouteIndex.set_route(index, i, points))
		sweep = |limit| {
			options = { ..Route.default_settings, max_sweeps: limit }
			RouteInternals.refine_routes({ ..ctx, settings: options }, ranks, fans, lines.map(|points| Polyline(points)), segments)
		}
		before = sweep(0)
		RouteInternals.route_stats(Polyline(detour), before.segments, 0, ctx.settings).crossings == 2 * (rows - 1)
			and [1.U64, 2, 4].all(
				|limit| {
					after = sweep(limit)
					after.routes.map(RouteInternals.route_points) == straight
						and ids.all(|i| RouteInternals.route_stats(after.routes.get(i) ?? crash "missing route", after.segments, i, ctx.settings).crossings == 0)
				},
			)
	}
	[2.U64, 3, 8].all(check)
}

## A later sweep must notice changes along either path it compared,
## even outside the search area. Keeping the identical path needs no
## score comparison. Taking a new detour requires a fresh search.
expect {
	window = RouteIndex.segment_extent(Geom.point(10, 10), Geom.point(20, 20))
	old = Polyline([Geom.point(5, 10), Geom.point(20, 10)])
	choice = { route: Polyline([Geom.point(10, 10), Geom.point(10, 25)]), region: Search(window) }
	RouteInternals.checked_region(choice, old, False) == Local(RouteIndex.segment_extent(Geom.point(5, 10), Geom.point(20, 25)))
		and RouteInternals.checked_region(choice, choice.route, False) == Local(window)
		and RouteInternals.checked_region(choice, old, True) == All
		and RouteInternals.checked_region(RouteInternals.untracked(old), old, False) == All
}

## A moved segment invalidates its old and new cells. A segment
## on a cell boundary also touches the cell to the left.
expect {
	grid = { min_x: 0.F64, min_y: 0.F64, cell_width: 10.F64, cell_height: 10.F64, columns: 4.U64, rows: 4.U64 }
	old = [Geom.point(10, 2), Geom.point(10, 28)]
	new = [Geom.point(25, 2), Geom.point(25, 28)]
	removed = RouteInternals.mark_changed(List.repeat(0.U64, 16), grid, old, 2)
	changed = RouteInternals.mark_changed(removed, grid, new, 2)
	current = |x, version| RouteInternals.unchanged(changed, grid, RouteIndex.segment_extent(Geom.point(x, 11), Geom.point(x, 19)), version)
	!current(9, 1) and !current(10, 1) and !current(25, 1) and current(35, 1) and current(10, 2)
}

## Repeated invalid edges still participate in duplicate and overlap checks.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 10, height: 10 }], edges: [{ from: 0, to: 0 }] },
		positions: [Geom.point(0, 0)],
		attachments: [{ edge: 0, endpoint: From, attachment: Automatic }],
		shared_ends: [
			{ edges: [U64.highest, 0, U64.highest], endpoint: To, attachment: Automatic },
			{ edges: [9, U64.highest, 9], endpoint: From, attachment: Automatic },
			{ edges: [0, 0], endpoint: From, attachment: Automatic },
		],
	}
	Route.validate(input, Route.default_settings) == [
		InvalidSharedEndEdge(0),
		DuplicateSharedEndEdge(0),
		InvalidSharedEndEdge(1),
		DuplicateSharedEndEdge(1),
		SharedEndOverlap(1),
		DuplicateSharedEndEdge(2),
		SharedEndMemberAttachment(2),
		SharedEndOverlap(2),
	]
}

## Sibling groups can be interleaved in input order. Only ancestors of
## either endpoint are exempt from the waypoint clearance check.
expect {
	rect = { x: 0.F64, y: 0.F64, width: 10.F64, height: 10.F64 }
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] },
		positions: [Geom.point(0, 0), Geom.point(100, 0)],
		groups: [
			{ rect, parent: Root },
			{ rect: { ..rect, x: 50 }, parent: Root },
			{ rect, parent: Parent(0) },
			{ rect: { ..rect, x: 50 }, parent: Parent(1) },
			{ rect, parent: Parent(2) },
		],
		memberships: [{ node: 0, group: 4 }],
		group_attachments: [{ edge: 0, group: 0, attachment: Automatic }],
	}
	clear = { ..input, waypoints: [{ edge: 0, points: [Geom.point(5, 5)] }] }
	blocked = { ..input, waypoints: [{ edge: 0, points: [Geom.point(55, 5)] }] }
	cycle = { ..clear, groups: [{ rect, parent: Parent(0) }], memberships: [{ node: 0, group: 0 }] }
	Route.validate(clear, Route.default_settings) == [] and Route.validate(blocked, Route.default_settings) == [BlockedWaypoint(0)] and Route.validate(cycle, Route.default_settings) == [InvalidGroupParent(0)]
}

## A tall drawing puts several obstacles in one original cell. A
## finer lookup visits them in position order. Route searches still
## see source order within that cell, even for a clipped window.
expect {
	boxes = List.repeat({}, 2048).map_with_index(
		|_, i| {
			y = (2047 - i).to_f64() * 16
			{ min_x: 0.F64, max_x: 1.F64, min_y: y, max_y: y + 1 }
		},
	)
	index = RouteIndex.boxes(boxes)
	first = { min_x: 0.F64, max_x: 1.F64, min_y: 0.F64, max_y: 49.F64 }
	clipped = { ..first, min_y: 16.F64 }
	index.lookup.rows == 2048 and index.grid.rows == 1024
		and RouteIndex.boxes_meeting(index, first) == [2047, 2046, 2045, 2044]
		and RouteInternals.search_boxes(index, first) == [2046, 2047, 2044, 2045]
		and RouteInternals.search_boxes(index, clipped) == [2046, 2044, 2045]
}

## A wall can occupy several cells. Check its detour against the
## full grid with a shared track on the other side. A track on the
## chosen side requires a search unless it belongs to this edge.
expect {
	p = Geom.point
	start = p(0, 0)
	finish = p(120, 0)
	wall = { min_x: 20.F64, max_x: 100.F64, min_y: -12.F64, max_y: 12.F64 }
	window = { min_x: -100.F64, max_x: 220.F64, min_y: -100.F64, max_y: 100.F64 }
	far = List.repeat({}, 25).map_with_index(
		|_, i| {
			x = i.to_f64() * 4
			{ min_x: x, max_x: x + 1, min_y: 64.F64, max_y: 80.F64 }
		},
	)
	boxes = [wall, { ..wall, min_x: -2, max_x: 2, min_y: -24, max_y: 24 }].concat(far)
	index = RouteIndex.boxes(boxes)
	track = |y| RouteIndex.set_route(RouteIndex.segments(2), 0, [p(10, y), p(110, y)])
	other = track(12)
	chosen = track(-12)
	via = |segments, excluded, skip| RouteInternals.indexed_detour(index, skip, start, finish, 16, { segments, excluded }, window, 4000)
	full = RouteGrid.search({ start, finish, boxes, bend_penalty: 16, shared_penalty: 4, shared: other.touch, limits: window, budget: 4000, ends: RouteGrid.free }, Full)
	index.entries.len() > boxes.len()
		and full == [start, p(0, -12), p(120, -12), finish]
		and via(other, 1, |_| False) == full
		and via(chosen, 1, |_| False).is_empty()
		and via(chosen, 0, |_| False) == full
		and via(other, 1, |i| i == 0).is_empty()
}

## Long, unrelated groups can crowd the grid. Preserve the original
## order of nodes and groups, including exact contact and dense windows.
expect {
	rows = List.repeat({}, 128).map_with_index(
		|_, i| {
			y = ((i * 37) % 128).to_f64() * 128 - 24
			{ rect: { x: -32.F64, y, width: 64.F64, height: 48.F64 }, parent: Root }
		},
	)
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 12, height: 8 }, 4), edges: [{ from: 0, to: 1 }, { from: 2, to: 3 }] },
		positions: [Geom.point(0, 0), Geom.point(64, 0), Geom.point(0, 128), Geom.point(64, 128)],
		groups: rows.concat(rows.map(|g| { ..g, rect: { ..g.rect, x: 1_000_000, width: 1_000_000 } })),
	}
	ctx = RouteInternals.context(input, Route.default_settings, RouteInternals.index_groups(input))
	first = { min_x: -42.F64, max_x: 100.F64, min_y: -32.F64, max_y: 32.F64 }
	windows = [
		first,
		{ ..first, max_y: 160 },
		{ ..first, min_y: 96, max_y: 96, min_x: 40, max_x: 40 },
		{ ..first, max_x: 999_992 },
		{ ..first, max_x: 2_000_100, max_y: 17_000 },
	]
	ctx.obstacles.offsets.is_empty()
		and RouteInternals.window_boxes(ctx, first) == [0, 1, 4]
		and windows.all(|w| RouteInternals.window_boxes(ctx, w) == RouteIndex.boxes_meeting(ctx.obstacles, w))
}

## A portal leg includes groups touching both ends. Both narrow
## and broad searches return enclosing rectangles in input order.
expect {
	widths = [40.F64, 60, 90, 40, 20, 120, 100, 20, 50, 20, 40, 50, 100, 10, 20, 60, 40, 20, 30, 80]
	groups = widths.map(|w| { rect: { x: 0 - w, y: -15.F64, width: w * 2, height: 30.F64 }, parent: Root })
	index = RouteInternals.outline_index(groups, 2)
	[100.F64, 10, 121].all(
		|x| {
			found = RouteInternals.enclosing_groups(index, groups, Geom.point(0 - x, -15), Geom.point(x, 15))
			found == groups.keep_if(|g| g.rect.width >= x * 2).map(|g| g.rect)
		},
	)
}

## An indexed search keeps crossings in group order, with a repeated
## point appearing once per group. Touching a boundary still counts.
expect {
	groups = List.repeat({}, 19).map_with_index(
		|_, i| {
			x = ((i * 7) % 19).to_f64() * 10
			{ rect: { x, y: 0.F64, width: 10.F64, height: 10.F64 }, parent: Root }
		},
	)
	route = Polyline([Geom.point(80, 5), Geom.point(100, 5), Geom.point(80, 5)])
	found = RouteInternals.route_crossings(route, groups, RouteInternals.outline_index(groups, 2))
	reference = RouteInternals.route_crossings(route, groups, RouteInternals.outline_index(groups, 1))
	found == reference and found.len() == 6
}

## Interleave concentric groups containing the whole segment,
## groups missing it, and groups it crosses. Report the crossings
## in source order, including ties.
expect {
	half_widths = [100.F64, 10, 50, 10, 100, 50, 100, 20, 60, 100, 50, 60, 10]
	groups = half_widths.map(|w| { rect: { x: 0 - w, y: -15.F64, width: w * 2, height: 30.F64 }, parent: Root })
	route = Line(Geom.point(30, 0), Geom.point(75, 0))
	index = RouteInternals.outline_index(groups, 2)
	found = RouteInternals.route_crossings(route, groups, index)
	reference = RouteInternals.route_crossings(route, groups, RouteInternals.outline_index(groups, 1))
	expected = [2.U64, 5, 8, 10, 11]
	area = RouteIndex.segment_extent(Geom.point(30, 0), Geom.point(75, 0))
	RouteInternals.crossing_groups(index, area) == expected
		and found == reference and found.map(|crossing| crossing.group) == expected
}

## Nested groups may contain an end by membership or by position.
## Portal legs use their own endpoints. Exactly touching the padded
## boundary does not put an endpoint inside.
expect {
	groups = List.repeat({}, 19).map_with_index(
		|_, i| {
			rect: { x: 0.F64, y: 0.F64, width: 40.F64, height: 40.F64 },
			parent: if i == 0 {
				Root
			} else {
				Parent(i - 1)
			},
		},
	).append({ rect: { x: 60, y: 0, width: 10, height: 40 }, parent: Root })
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 2, height: 2 }, 3), edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }] },
		positions: [Geom.point(-20, 5), Geom.point(100, 5), Geom.point(-1, 5)],
		groups,
		memberships: [{ node: 0, group: 18 }],
	}
	ctx = RouteInternals.context(input, { ..Route.default_settings, obstacle_gap: 2 }, RouteInternals.index_groups(input))
	whole = { from: 0.U64, to: 1.U64, leg: Whole, endpoints: True }
	between = |x| { ..whole, leg: Between(Geom.point(x, 20), Geom.point(100, 20)) }
	clear = |view, x| RouteInternals.view_visible(ctx, view, [Geom.point(-10, 20), Geom.point(x, 20)])
	ctx.visibility.boxes.len() == 3 and clear(whole, 58) and !clear(whole, 59)
		and clear({ ..whole, from: 2 }, 58) and clear(between(-1), 58) and !clear(between(-2), 58)
}

## Two chains interleaved in source order share space. Each waypoint
## must clear groups outside its edge's ancestry, even when an endpoint
## sits inside a group it does not belong to.
expect {
	groups = List.repeat({}, 21).map_with_index(
		|_, i| {
			rect: { x: (i % 2).to_f64() * 20, y: 0.F64, width: 40.F64, height: 40.F64 },
			parent: if i < 2 {
				Root
			} else {
				Parent(i - 2)
			},
		},
	)
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 2, height: 2 }, 3), edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 2 }] },
		positions: [Geom.point(10, 5), Geom.point(50, 5), Geom.point(30, 5)],
		groups,
		memberships: [{ node: 0, group: 20 }, { node: 1, group: 19 }],
		waypoints: [
			{ edge: 0, points: [Geom.point(30, 25)] },
			{ edge: 1, points: [Geom.point(10, 25), Geom.point(30, 25)] },
			{ edge: 2, points: [Geom.point(50, 25)] },
		],
	}
	settings = { ..Route.default_settings, obstacle_gap: 2 }
	match RouteInternals.waypoint_index(input, settings, RouteInternals.index_groups(input)) {
		Nested(_) => Route.validate(input, settings) == [BlockedWaypoint(1)]
		_ => False
	}
}

## A vertical leg through an earlier horizontal leg crosses the route.
## A guide may yield to a simpler path. A waypoint must remain.
expect {
	p = Geom.point
	stops = [p(40, 0), p(40, 60), p(20, 60), p(20, -40), p(80, -40), p(80, 0)]
	input = { ..Route.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 2), edges: [{ from: 0, to: 1 }] }, positions: [p(0, 0), p(100, 0)] }
	draw = |i| match Route.layout(i, Route.default_settings) {
		Ok(result) => RouteInternals.route_points(result.layout.routes.first() ?? crash "missing route")
		Err(_) => crash "valid stops rejected"
	}
	rules = [{ edge: 0.U64, points: stops }]
	path = [p(5, 0)].concat(stops).append(p(95, 0))
	draw({ ..input, guides: rules }) == draw(input) and draw({ ..input, waypoints: rules }) == path
		and !RouteInternals.simple_path(path) and !RouteInternals.simple_path(path.rev())
}

## Compare each elbow with the full cost in path order. Include
## fractional penalties and zero-length legs that touch another route.
expect {
	p = Geom.point
	grid = { min_x: 0.F64, min_y: 0.F64, cell_width: 100.F64, cell_height: 100.F64, rows: 1.U64, columns: 1.U64 }
	others = RouteIndex.set_route(RouteIndex.empty(Cells(grid), 2), 0, [p(5, 5), p(25, 5), p(25, 20)])
	prior = { segments: others, excluded: 1.U64 }
	settings = { ..Route.default_settings, shared_path_penalty: 0.7, bend_penalty: 0.1 }
	input = { ..Route.default_input, graph: { nodes: List.repeat({ width: 2, height: 2 }, 2), edges: [] }, positions: [p(-100, 0), p(100, 0)] }
	ctx = RouteInternals.prepare(input, settings)
	view = { from: 0.U64, to: 1.U64, endpoints: True, leg: Whole }
	stops = [p(5, 5), p(25, 5), p(5, 20), p(25, 20)]
	stops.all(
		|a| stops.all(
			|b| {
				hv = [a, p(b.x, a.y), b]
				vh = [a, p(a.x, b.y), b]
				cost = |path| RouteInternals.path_cost(path, prior, settings, None)
				RouteInternals.route_leg(ctx, view, a, b, prior) == (if (cost(hv) <= cost(vh)) hv else vh)
			},
		),
	)
}

## A detour between two stops may read segments well outside the
## rectangle between the route's endpoints. Keep that search window.
expect {
	p = Geom.point
	input = { ..Route.default_input, graph: { nodes: List.repeat({ width: 10, height: 10 }, 3), edges: [{ from: 0, to: 2 }] }, positions: [p(0, 0), p(100, 0), p(200, 0)] }
	ctx = RouteInternals.prepare(input, Route.default_settings)
	prior = { segments: RouteIndex.segments(1), excluded: 0.U64 }
	view = { from: 0.U64, to: 2.U64, endpoints: True, leg: Whole }
	through = RouteInternals.route_through(ctx, view, p(20, 0), p(180, 0), [p(50, 0), p(150, 0)], prior)
	through.window.min_y < 0 and through.window.max_y > 0 and through.window.min_x <= 20 and through.window.max_x >= 180
}

## A protected coordinate may occur more than once in a path. Preserve
## every visit, even when the waypoint and the visit differ in zero sign.
expect {
	p = Geom.point
	row = List.repeat({}, 65).map_with_index(|_, i| p(i.to_f64(), 0))
	stops = row.keep_if(|q| q.x.to_u64_wrap() % 2 == 0).map(|q| p(q.x, -0.F64)).rev()
	path = row.concat(row.rev())
	expected = stops.rev().concat(stops.drop_first(1))
	RouteInternals.simplify_preserving(path, stops) == expected
}

## A branch root can sit off center in its group. Enter above that
## node without taking a second pair of turns just inside the box.
expect {
	base = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 40, height: 20 }, 2), edges: [{ from: 0, to: 1 }] },
		positions: [{ x: 20, y: 0 }, { x: 80, y: 150 }],
		groups: [{ rect: { x: 0, y: 100, width: 120, height: 100 }, parent: Root }],
		memberships: [{ node: 1, group: 0 }],
		attachments: [{ edge: 0, endpoint: To, attachment: Fixed({ side: Top, offset: 0.5 }) }],
	}
	[On(Top), Fixed({ side: Top, offset: 0.5 })].all(
		|attachment| {
			input = { ..base, group_attachments: [{ edge: 0, group: 0, attachment }] }
			match Route.layout(input, Route.default_settings) {
				Ok(value) => {
					end = value.attachments.first() ?? crash "one attachment"
					crossing = (value.group_crossings.first() ?? []).first() ?? crash "one crossing"
					leg = RouteInternals.route_points(value.layout.routes.first() ?? crash "one edge")
					if attachment == On(Top) {
						crossing.point.x == end.to.point.x and leg.len() <= 5
					} else {
						crossing.point.x == end.to.point.x - 20
					}
				}
				Err(_) => False
			}
		},
	)
}

## fuzz regression: multiplying 83 / 131 by 131 rounds below 83.
## The branch can cross the boundary and reach the root in one run.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 40, height: 20 }, 2), edges: [{ from: 0, to: 1 }] },
		positions: [Geom.point(20, 0), Geom.point(83, 117)],
		groups: [{ rect: { x: 0, y: 91, width: 131, height: 64 }, parent: Root }],
		memberships: [{ node: 1, group: 0 }],
		attachments: [{ edge: 0, endpoint: From, attachment: On(Bottom) }, { edge: 0, endpoint: To, attachment: On(Top) }],
		group_attachments: [{ edge: 0, group: 0, attachment: On(Top) }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match (result.group_crossings, result.layout.routes) {
			([[crossing]], [route]) => crossing.point == Geom.point(83, 91) and RouteInternals.route_points(route).all(|p| p.y < 91 or p.x == 83)
			_ => False
		}
		Err(_) => False
	}
}

## A bypass around the right of the middle layer must leave the rightmost
## port even though its destination is left of the ordinary straight edge.
expect {
	p = Geom.point
	nodes = [{ width: 54, height: 40 }, { width: 48, height: 28 }, { width: 80, height: 34 }, { width: 36, height: 28 }]
	edges = [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 3 }, { from: 0, to: 3 }, { from: 1, to: 3 }]
	attachments = edges.map_with_index(|_, edge| [{ edge, endpoint: From, attachment: On(Bottom) }, { edge, endpoint: To, attachment: On(Top) }]).join()
	input = {
		..Route.default_input,
		graph: { nodes, edges },
		positions: [p(108, 18.5), p(24, 127.5), p(108, 127.5), p(105, 232)],
		attachments,
		guides: [{ edge: 4, points: [p(168, 111.25)] }],
	}
	match Route.layout(input, { ..Route.default_settings, obstacle_gap: 30, edge_gap: 12 }) {
		Ok(result) => {
			bypass = result.attachments.get(4) ?? crash "missing bypass"
			bypass.from.side == Bottom and bypass.from.point.x > 108
				and result.layout.routes.get(1) == Ok(Polyline([p(108, 38.5), p(108, 110.5)]))
		}
		Err(_) => False
	}
}

## A long route approaches from the right, outside the short route.
## The last guide is lower but forms a shallower angle to the port.
expect {
	p = Geom.point
	input = {
		..Route.default_input,
		graph: {
			nodes: [{ width: 36, height: 24 }, { width: 54, height: 24 }, { width: 80, height: 28 }],
			edges: [{ from: 0, to: 2 }, { from: 1, to: 2 }],
		},
		positions: [p(231.5, 69), p(184.5, 253), p(150.5, 14)],
		guides: [{ edge: 1, points: [p(272.5, 216.25), p(272.5, 151.5), p(272.5, 86.75)] }],
	}
	match Route.layout(input, Route.default_settings) {
		Ok(result) => match result.attachments {
			[near, far] => near.to.side == Right and far.to.side == Right and far.to.point.y < near.to.point.y
			_ => False
		}
		Err(_) => False
	}
}

## A fixed port keeps its authored position. With an exact waypoint the
## guide cannot choose the automatic side at the other end either.
expect {
	p = Geom.point
	base = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges: [{ from: 0, to: 1 }] },
		positions: [p(0, 0), p(0, 120)],
		attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Bottom, offset: 0.25 }) }],
		guides: [{ edge: 0, points: [p(100, 60)] }],
	}
	port = |input| match Route.layout(input, Route.default_settings) {
		Ok(result) => result.attachments.first() ?? crash "missing edge"
		Err(_) => crash "valid edge rejected"
	}
	stop = [{ edge: 0.U64, points: [p(0, 60)] }]
	(port(base)).from == { side: Bottom, point: p(-5, 10) }
		and (port(base)).to.side == Right
		and (port({ ..base, waypoints: stop })).to.side == Top
}

## Two destinations in the same row get the same primary port key.
## The elbow toward the nearer one goes above the longer route when
## the row is above the source, and below it when the row is below.
expect {
	check = |y, reversed| {
		near = { from: 0.U64, to: 1.U64 }
		far = { from: 0.U64, to: 2.U64 }
		input = {
			..Route.default_input,
			graph: { nodes: List.repeat({ width: 36, height: 42 }, 3), edges: if (reversed) [far, near] else [near, far] },
			positions: [Geom.point(0, 0), Geom.point(140, y), Geom.point(260, y)],
		}
		match Route.layout(input, Route.default_settings) {
			Ok(value) => match value.attachments {
				[a, b] => {
					(first, last) = if (reversed) (b, a) else (a, b)
					first.from.side == Right and last.from.side == Right and (first.from.point.y - last.from.point.y) * y > 0
				}
				_ => False
			}
			Err(_) => False
		}
	}
	[False, True].all(|reversed| check(80, reversed) and check(-80, reversed))
}

## A 14-unit passage cannot accommodate two 8-unit margins. The
## incoming edge must turn between the boxes instead of inside its
## neighbor, even with no improvement sweeps.
expect {
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 80, height: 40 }, { width: 80, height: 28 }, { width: 54, height: 34 }], edges: [{ from: 0, to: 1 }] },
		positions: [{ x: 155, y: 17 }, { x: 40, y: 89 }, { x: 121, y: 89 }],
		attachments: [{ edge: 0, endpoint: From, attachment: On(Left) }, { edge: 0, endpoint: To, attachment: On(Right) }],
	}
	match Route.layout(input, { ..Route.default_settings, max_sweeps: 0 }) {
		Ok(value) => match value.layout.routes {
			[Polyline([start, a, b, end])] => start.x == 115 and end.x == 80 and a.x == b.x and b.x > 80 and b.x < 94
			_ => False
		}
		Err(_) => False
	}
}

## The three blockers exclude both elbows and the centered track.
## Between escape points either two-bend detour has length 150.
## Only the vertical departure and arrival also join both ports
## without adding a bend. Check both orientations of the drawing.
expect {
	[False, True].all(
		|transpose| {
			p = |x, y| if transpose {
				Geom.point(y, x)
			} else Geom.point(x, y)
			box = |w, h| if transpose {
				{ width: h, height: w }
			} else { width: w, height: h }
			input = {
				..Route.default_input,
				graph: { nodes: [box(10, 10), box(10, 10), box(3, 8), box(3, 8), box(3, 8)], edges: [{ from: 0, to: 1 }] },
				positions: [p(0, -6), p(100, 56), p(67.5, 0), p(32.5, 50), p(7.5, 25)],
				attachments: [
					{
						edge: 0,
						endpoint: From,
						attachment: On(
							if transpose {
								Right
							} else Bottom,
						),
					},
					{
						edge: 0,
						endpoint: To,
						attachment: On(
							if transpose {
								Left
							} else Top,
						),
					},
				],
			}
			match Route.layout(input, { ..Route.default_settings, obstacle_gap: 1 }) {
				Ok(result) => match result.layout.routes {
					[Polyline([start, first, last, finish])] => {
						y = if transpose {
							first.x
						} else first.y
						start == p(0, -1) and finish == p(100, 51) and first == p(0, y) and last == p(100, y) and y >= 5 and y <= 45 and (y <= 20 or y >= 30)
					}
					_ => False
				}
				Err(_) => False
			}
		},
	)
}

## An escape point inside a neighboring margin can still avoid
## the actual node. Keep the obstacle when the requested gap cannot fit.
expect {
	p = Geom.point
	input = {
		..Route.default_input,
		graph: { nodes: [{ width: 54, height: 24 }, { width: 36, height: 34 }, { width: 64, height: 28 }], edges: [{ from: 0, to: 1 }] },
		positions: [p(534, 284), p(596, 389), p(613, 286)],
		attachments: [{ edge: 0, endpoint: From, attachment: On(Right) }, { edge: 0, endpoint: To, attachment: On(Top) }],
		groups: [{ rect: { x: 400, y: 200, width: 300, height: 300 }, parent: Root }],
		memberships: [0.U64, 1, 2].map(|node| { node, group: 0 }),
	}
	match Route.layout(input, { ..Route.default_settings, obstacle_gap: 12 }) {
		Ok(result) => match result.layout.routes {
			[Polyline(path)] => path.first() == Ok(p(561, 284)) and path.last() == Ok(p(596, 372)) and RouteGrid.path_visible(path, [{ min_x: 581, max_x: 645, min_y: 272, max_y: 300 }])
			_ => False
		}
		Err(_) => False
	}
}

## Four return paths approach one shared line from alternating sides.
## Each middle turn overlaps two neighbors. Two tracks suffice without
## crossing, moving any port or changing the number of bends.
expect {
	p = Geom.point
	ids = [0.U64, 1, 2, 3]
	x = |i| if (i % 2 == 0) 0.F64 else 200
	y = |i| 20 * i.to_f64()
	input = {
		..Route.default_input,
		graph: { nodes: List.repeat({ width: 0, height: 0 }, 8), edges: ids.map(|i| { from: 2 * i, to: 2 * i + 1 }) },
		positions: ids.join_map(|i| [p(x(i), y(i)), p(x(i), y(i) + 30)]),
		attachments: ids.join_map(
			|edge| {
				side = if (edge % 2 == 0) Right else Left
				attachment = Fixed({ side, offset: 0.5 })
				[{ edge, endpoint: From, attachment }, { edge, endpoint: To, attachment }]
			},
		),
	}
	paths = |offset| ids.map(
		|i| {
			lane = if (i % 2 == 0) 100 - offset else 100 + offset
			Polyline([p(x(i), y(i)), p(lane, y(i)), p(lane, y(i) + 30), p(x(i), y(i) + 30)])
		},
	)
	RouteInternals.nudge_routes(paths(0), input, Route.default_settings) == paths(Route.default_settings.edge_gap / 2)
}

## Reflect and transpose staircases, zigzags and cancelling steps.
## Compare the complete route against restarting at the first bend,
## both with and without a nearby box and a neighboring edge.
expect {
	check = |flags, bits, shape| {
		swap = flags % 2 == 1
		sx = if (flags % 4 < 2) 1.F64 else -1.F64
		sy = if (flags % 8 < 4) 1.F64 else -1.F64
		p = |x, y| if (swap) Geom.point(sy * y, sx * x) else Geom.point(sx * x, sy * y)
		east = if swap {
			if (sx > 0) Bottom else Top
		} else if (sx > 0) Right else Left
		west = if swap {
			if (sx > 0) Top else Bottom
		} else if (sx > 0) Left else Right
		var $ps = [p(0, 0)]
		var $x = 0.F64
		var $y = 0.F64
		var $bits = bits
		for i in 0..<6 {
			$x = $x + match shape {
				Narrow | Retrace if i > 0 => 8
				Staircase if i >= 2 and $bits % 4 >= 2 => 8
				_ => 32
			}
			$ps = $ps.append(p($x, $y))
			step = if (i == 0) 12.F64 else if ($bits % 2 == 0) 4 else 24
			$y = $y + match shape {
				Staircase => step
				Zigzag => if (i % 2 == 0) step else -step / 2
				Cancel => if (i % 2 == 0) 12 else -12
				Narrow => if (i % 2 == 0) 22 else -20
				Retrace => if (i % 2 == 0) 20 else -20
			}
			$ps = $ps.append(p($x, $y))
			$bits = $bits // 2
		}
		ps = $ps.append(p($x + 32, $y))
		box = if (flags % 16 < 8) p(48, 0) else p(48, -48)
		edge = { from: 0.U64, to: 1.U64 }
		input = {
			..Route.default_input,
			graph: { nodes: [{ width: 10, height: 10 }, { width: 10, height: 10 }, { width: 4, height: 4 }], edges: [edge] },
			positions: [p(-5, 0), p($x + 37, $y), box],
			attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: east, offset: 0.5 }) }, { edge: 0, endpoint: To, attachment: Fixed({ side: west, offset: 0.5 }) }],
		}
		ctx = RouteInternals.prepare(input, Route.default_settings)
		a = ctx.from_terminals.first() ?? crash "missing start"
		b = ctx.to_terminals.first() ?? crash "missing end"
		row = if (flags < 16) -48.F64 else -2
		others = RouteIndex.set_route(RouteIndex.segments(2), 1, [p(42, row), p(52, row)])
		expected = RouteInternals.straighten_general(ctx, ps, 0, edge, others, a, b)
		actual = RouteInternals.straighten(ctx, Polyline(ps), 0, edge, others)
		# A box can obstruct the narrow staircase itself. In
		# the clear control every shape must take a shortcut.
		blocked = (shape == Narrow or shape == Retrace) and (flags < 8 or flags >= 16)
		RouteStaircase.eligible(ps) and expected == actual and (blocked or actual != Polyline(ps))
	}
	for flags in 0.U64..<32 {
		for bits in [0.U64, 1, 5, 11, 20, 26, 31] {
			for shape in [Staircase, Zigzag, Cancel, Narrow, Retrace] {
				if !check(flags, bits, shape) {
					crash "different shortcut at ${Str.inspect({ flags, bits, shape })}"
				}
			}
		}
	}
	True
}

## The port and the turn move together. Edge order breaks ties
## only between flexible ports. A fixed port stays at its offset.
expect {
	nodes = List.repeat({ width: 54.F64, height: 40.F64 }, 4)
	positions = [Geom.point(136, 0), Geom.point(222, 0), Geom.point(220.5, 66), Geom.point(134.5, 66)]
	input = { ..Route.default_input, graph: { nodes, edges: [{ from: 0, to: 2 }, { from: 1, to: 3 }] }, positions }
	for pinned in 0.U64..=2 {
		rules = [Right, Left].map_with_index(
			|side, edge| {
				attachment = if (edge < pinned) Fixed({ side, offset: 0.5 }) else On(side)
				{ edge, endpoint: From, attachment }
			},
		)
		match Route.layout({ ..input, attachments: rules }, Route.default_settings) {
			Ok(result) => {
				for i in 0.U64..<2 {
					port = (result.attachments.get(i) ?? crash "missing attachment").from
					row = if (i == pinned) 6.F64 else 0.F64
					side = if (i == 0) Right else Left
					match result.layout.routes.get(i) {
						Ok(Polyline([p, q, _, _])) if port.point == p and port.side == side and p.y == row and q.y == row => {}
						_ => crash "misplaced terminal"
					}
				}
			}
			Err(_) => crash "valid port rules rejected"
		}
	}
	True
}
