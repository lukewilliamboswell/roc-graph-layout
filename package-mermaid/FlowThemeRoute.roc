import Flowchart
import FlowGeometry

## Route returns to decisions and clip rounded attachments.
FlowThemeRoute :: {}.{

	# A retry can crowd the arrow entering its own action. Give the
	# outermost unlabelled return on either side a clear track back to
	# the tip of the decision. Check at most two tracks per drawing.
	outside_returns : Flowchart.Diagram, FlowGeometry.Sizes, FlowGeometry.Geometry -> FlowGeometry.Geometry
	outside_returns = |diagram, sizes, geometry| {
		if !diagram.groups.is_empty() or !diagram.nodes.any(|node| node.shape == Diamond) {
			return geometry
		}
		vertical = diagram.direction == Down or diagram.direction == Up
		along = |p| if (vertical) p.y else p.x
		across = |p| if (vertical) p.x else p.y
		point = |u, v| if (vertical) { x: v, y: u } else { x: u, y: v }
		centre = |r| { x: r.x + r.width / 2, y: r.y + r.height / 2 }
		half = |r| if (vertical) r.width / 2 else r.height / 2
		# Only an action with one incoming edge can be a retry here.
		var $incoming = List.repeat(None, diagram.nodes.len())
		for i in 0..<diagram.edges.len() {
			edge = diagram.edges.get(i) ?? crash "missing edge"
			match edge.to {
				Node(n) => {
					entry = match $incoming.get(n) {
						Ok(None) => One(i)
						_ => Many
					}
					$incoming = $incoming.set(n, entry) ?? crash "missing target"
				}
				Group(_) => {}
			}
		}
		var $out = geometry
		for sign in [1.F64, -1] {
			var $best = 0 - F64.highest
			var $choice = None
			for i in 0..<diagram.edges.len() {
				edge = diagram.edges.get(i) ?? crash "missing edge"
				match (edge.from, edge.to) {
					(Node(a), Node(b)) if edge.label.is_empty() and edge.start == None and edge.end == Arrow and edge.line != Invisible => {
						match ($incoming.get(a), diagram.nodes.get(a), diagram.nodes.get(b)) {
							(Ok(One(j)), Ok(action), Ok(decision)) if action.shape == Rectangle and decision.shape == Diamond => {
								forward = diagram.edges.get(j) ?? crash "missing forward edge"
								r = geometry.nodes.get(a) ?? crash "missing action"
								d = geometry.nodes.get(b) ?? crash "missing decision"
								offset = sign * (across(centre(r)) - across(centre(d)))
								score = sign * across(centre(r)) + half(r)
								if forward.from == Node(b) and forward.line != Invisible and offset >= 0 and (offset > 0 or sign > 0) and score > $best {
									$best = score
									$choice = Some({ i, a, b, r, d })
								}
							}
							_ => {}
						}
					}
					_ => {}
				}
			}
			match $choice {
				None => {}
				Some({ i, a, b, r, d }) => {
					start = |rect| point(along(centre(rect)), across(centre(rect)) + sign * half(rect))
					p = start(r)
					q = start(d)
					track = (sign * across(p)).max(sign * across(q)) + 32
					turn = point(along(p), sign * track)
					points = [p, turn, point(along(q), sign * track), q]
					span = if vertical {
						r.height / 2 + d.height / 2
					} else {
						r.width / 2 + d.width / 2
					}
					if (along(p) - along(q)).abs() >= span + 12 and FlowThemeRoute.clear_return($out, sizes, points, i, a, b) {
						view = $out.bounds
						left = view.x.min(turn.x - 12)
						top = view.y.min(turn.y - 12)
						width = (view.x + view.width).max(turn.x + 12) - left
						height = (view.y + view.height).max(turn.y + 12) - top
						edges = $out.edges.set(i, { points, label: None }) ?? crash "missing return"
						$out = { ..$out, edges, bounds: { x: left, y: top, width, height } }
					}
				}
			}
		}
		$out
	}

	clear_return : FlowGeometry.Geometry, FlowGeometry.Sizes, List(FlowGeometry.Point), U64, U64, U64 -> Bool
	clear_return = |geometry, sizes, points, own, a, b| {
		for k in 1..<points.len() {
			p = points.get(k - 1) ?? crash "missing point"
			q = points.get(k) ?? crash "missing point"
			box = { x1: p.x.min(q.x) - 12, x2: p.x.max(q.x) + 12, y1: p.y.min(q.y) - 12, y2: p.y.max(q.y) + 12 }
			hits = |x, y, w, h| x < box.x2 and x + w > box.x1 and y < box.y2 and y + h > box.y1
			for n in 0..<geometry.nodes.len() {
				r = geometry.nodes.get(n) ?? crash "missing box"
				if n != a and n != b and hits(r.x, r.y, r.width, r.height) {
					return False
				}
			}
			for index in 0..<geometry.edges.len() {
				if index != own {
					route = geometry.edges.get(index) ?? crash "missing route"
					match (route.label, sizes.edge_labels.get(index)) {
						(Some(c), Ok(Some(l))) if hits(c.x - l.width / 2 - 2, c.y - l.height / 2 - 2, l.width + 4, l.height + 4) => return False
						_ => {}
					}
					for j in 1..<route.points.len().max(1) {
						u = route.points.get(j - 1) ?? crash "missing point"
						v = route.points.get(j) ?? crash "missing point"
						if hits(u.x.min(v.x), u.y.min(v.y), (u.x - v.x).abs(), (u.y - v.y).abs()) {
							return False
						}
					}
				}
			}
		}
		True
	}

	## Project rounded-node attachments onto their actual custom-radius border.
	## Only a route's terminal coordinate along its existing axis changes; its
	## other points, node positions and edge-label positions remain unchanged.
	clip : Flowchart.Diagram, FlowGeometry.Geometry, F64 -> FlowGeometry.Geometry
	clip = |diagram, geometry, radius| {
		if radius <= 0 or !diagram.nodes.any(|node| node.shape == Rounded) {
			geometry
		} else {
			{
				..geometry,
				edges: geometry.edges.map_with_index(
					|route, i| {
						match diagram.edges.get(i) {
							Err(_) => route
							Ok(edge) => {
								start = FlowThemeRoute.at_node(edge.from, diagram, geometry, route.points, radius)
								points = FlowThemeRoute.at_node(edge.to, diagram, geometry, start.rev(), radius).rev()
								{ ..route, points }
							}
						}
					},
				),
			}
		}
	}

	at_node : Flowchart.Endpoint, Flowchart.Diagram, FlowGeometry.Geometry, List(FlowGeometry.Point), F64 -> List(FlowGeometry.Point)
	at_node = |endpoint, diagram, geometry, points, radius| match endpoint {
		Group(_) => points
		Node(i) => match (diagram.nodes.get(i), geometry.nodes.get(i)) {
			(Ok(node), Ok(rect)) if node.shape == Rounded => FlowThemeRoute.terminal(points, rect, radius)
			_ => points
		}
	}

	terminal : List(FlowGeometry.Point), FlowGeometry.Rect, F64 -> List(FlowGeometry.Point)
	terminal = |points, rect, radius| match points.first() {
		Err(_) => points
		Ok(first) => match points.find_first(|candidate| (candidate.x - first.x).abs() > 0.000001 or (candidate.y - first.y).abs() > 0.000001) {
			Err(_) => points
			Ok(next) => {
				projected = FlowThemeRoute.project_point(rect, radius, first, next)
				if projected == first {
					points
				} else {
					# first() proved that zero is an in-bounds index.
					points.set(0, projected) ?? []
				}
			}
		}
	}

	project_point : FlowGeometry.Rect, F64, FlowGeometry.Point, FlowGeometry.Point -> FlowGeometry.Point
	project_point = |rect, given_radius, first, next| {
		radius = given_radius.min(rect.width / 2).min(rect.height / 2)
		if radius <= 0 or FlowThemeRoute.on_outline(first, rect, radius) {
			return first
		}
		if (next.x - first.x).abs() <= 0.000001 and (next.y - first.y).abs() <= 0.000001 {
			return first
		}
		if (next.y - first.y).abs() <= 0.000001 {
			if first.y < rect.y or first.y > rect.y + rect.height {
				return first
			}
			across = (radius - (first.y - rect.y).min(rect.y + rect.height - first.y)).max(0).min(radius)
			depth = radius - (radius * radius - across * across).max(0).sqrt()
			{ x: if (first.x <= rect.x + rect.width / 2) rect.x + depth else rect.x + rect.width - depth, y: first.y }
		} else if (next.x - first.x).abs() <= 0.000001 {
			if first.x < rect.x or first.x > rect.x + rect.width {
				return first
			}
			across = (radius - (first.x - rect.x).min(rect.x + rect.width - first.x)).max(0).min(radius)
			depth = radius - (radius * radius - across * across).max(0).sqrt()
			{ x: first.x, y: if (first.y <= rect.y + rect.height / 2) rect.y + depth else rect.y + rect.height - depth }
		} else {
			# Layout supplies orthogonal terminal segments. For malformed
			# geometry neither independent coordinate change is justified.
			first
		}
	}

	## Equation of the border, used independently by geometry tests. Straight
	## sides and quarter circles share the distance to the inner rectangle.
	on_outline : FlowGeometry.Point, FlowGeometry.Rect, F64 -> Bool
	on_outline = |point, rect, given_radius| {
		radius = given_radius.min(rect.width / 2).min(rect.height / 2)
		dx = (point.x - (rect.x + rect.width / 2)).abs() - (rect.width / 2 - radius)
		dy = (point.y - (rect.y + rect.height / 2)).abs() - (rect.height / 2 - radius)
		distance = (dx.max(0) * dx.max(0) + dy.max(0) * dy.max(0)).sqrt() + dx.max(dy).min(0) - radius
		distance.abs() < 0.00001
	}
}

expect {
	rect = { x: 10, y: 20, width: 160, height: 100 }
	paths = [
		[{ x: 22, y: 20 }, { x: 22, y: 0 }],
		[{ x: 158, y: 120 }, { x: 158, y: 140 }],
		[{ x: 10, y: 32 }, { x: 0, y: 32 }],
		[{ x: 170, y: 108 }, { x: 190, y: 108 }],
	]
	paths.all(
		|points| {
			clipped = FlowThemeRoute.terminal(points, rect, 50)
			first = clipped.first() ?? { x: 0, y: 0 }
			original = points.first() ?? { x: 0, y: 0 }
			next = points.get(1) ?? original
			FlowThemeRoute.on_outline(first, rect, 50) and clipped.get(1) == points.get(1)
				and (if (original.x == next.x) first.x == original.x else first.y == original.y)
		},
	)
}

expect {
	rect = { x: 0, y: 0, width: 100, height: 40 }
	points = [{ x: 50, y: 0 }, { x: 50, y: -20 }]
	FlowThemeRoute.terminal(points, rect, 20) == points
		and FlowThemeRoute.terminal([], rect, 20) == []
		and FlowThemeRoute.terminal([{ x: 0, y: 0 }], rect, 20) == [{ x: 0, y: 0 }]
}
