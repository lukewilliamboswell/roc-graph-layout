import Drawing
import Flowchart
import FlowDrawEdge
import Theme

## State transitions use a concave barb. Notes use alternating two-pixel
## dashes and gaps without a marker.
StateDrawEdge :: {}.{
	# A short side can leave less than the barb's half-width between
	# ports. Move an outer run toward its own bend, keeping the center
	# line, label track and the straight part of the outline fixed.
	spread : List(Drawing.Point), Drawing.Rect, F64 -> List(Drawing.Point)
	spread = |points, box, radius| {
		if points.len() < 3 {
			return points
		}
		a = points.get(0) ?? crash "first point"
		b = points.get(1) ?? crash "first bend"
		c = points.get(2) ?? crash "second segment"
		horizontal = a.y == b.y and b.x == c.x and (a.x == box.x or a.x == box.x + box.width)
		vertical = a.x == b.x and b.y == c.y and (a.y == box.y or a.y == box.y + box.height)
		if !horizontal and !vertical {
			return points
		}
		half = if (horizontal) box.height / 2 else box.width / 2
		center = (if (horizontal) box.y else box.x) + half
		delta = (if (horizontal) a.y else a.x) - center
		beyond = (if (horizontal) c.y else c.x) - center
		if delta == 0 or delta.abs() >= 8 or (delta > 0) != (beyond > 0) {
			return points
		}
		# Keep the following bend on its original side and leave at
		# least one pixel before the rounded portion of the outline.
		distance = (half - radius - 1).min(beyond.abs() - 2).min(delta.abs() * 4)
		if distance <= delta.abs() {
			return points
		}
		at = if (delta > 0) center + distance else center - distance
		shift = |p| if horizontal {
			{ ..p, y: at }
		} else {
			{ ..p, x: at }
		}
		(points.set(0, shift(a)) ?? []).set(1, shift(b)) ?? []
	}

	draw : Flowchart.Edge, List(Drawing.Point), List(FlowDrawEdge.Hop), Theme.Options -> List(Drawing.Item)
	draw = |edge, route, hops, options| {
		if route.len() < 2 {
			return []
		}
		n = route.len()
		end = route.last() ?? crash "nonempty route"
		before = route.get(n - 2) ?? end
		direction = FlowDrawEdge.direction(before, end)
		# Leave 5.5 pixels of clearance. The barb extends two pixels
		# beyond its reference point.
		shifted = if edge.end == Arrow {
			route.set(n - 1, { x: end.x - direction.x * 5.5, y: end.y - direction.y * 5.5 }) ?? []
		} else route
		pieces = FlowDrawEdge.pieces(shifted, hops)
		total = pieces.fold(0.0, |length, piece| length + FlowDrawEdge.length(piece))
		pattern = if edge.line == Dotted and total <= 500000 {
			[2.0, 2.0]
		} else [total, 0]
		path = FlowDrawEdge.trace(pieces, FlowDrawEdge.dashes(total, pattern))
		line = Shape({ path, paint: { fill: NoFill, stroke: Stroke({ color: options.line, width: options.line_width }) } })
		if edge.end != Arrow {
			return [line]
		}
		match FlowDrawEdge.ends(pieces) {
			Err(_) => [line]
			Ok(at) => {
				place = |along, across| { x: at.end.x + at.end_dir.x * along - at.end_dir.y * across, y: at.end.y + at.end_dir.y * along + at.end_dir.x * across }
				barb = Drawing.polygon([place(2, 0), place(-6, 7), place(-4, 0), place(-6, -7)])
				[line, Shape({ path: barb, paint: { fill: Fill(options.line), stroke: NoStroke } })]
			}
		}
	}
}

expect {
	result = StateDrawEdge.draw({ id: "", from: Node(0), to: Node(1), label: "", line: Solid, start: None, end: Arrow, length: 1, classes: [], styles: [] }, [{ x: 0, y: 0 }, { x: 0, y: 50 }], [], Theme.Options.{})
	match result.last()? {
		Shape(shape) => shape.path == Drawing.polygon([{ x: 0, y: 46.5 }, { x: -7, y: 38.5 }, { x: 0, y: 40.5 }, { x: 7, y: 38.5 }])
		_ => False
	}
}

## A returning arrow has room between two outgoing lines on a short side.
expect {
	box = { x: 0, y: 0, width: 136, height: 33 }
	line = [{ x: 136, y: 13.65 }, { x: 166, y: 13.65 }, { x: 166, y: -32 }, { x: 210, y: -32 }]
	shifted = StateDrawEdge.spread(line, box, 5)
	shifted == [{ x: 136, y: 6 }, { x: 166, y: 6 }, { x: 166, y: -32 }, { x: 210, y: -32 }]
		and StateDrawEdge.spread(line.take_first(2), box, 5) == line.take_first(2)
}
