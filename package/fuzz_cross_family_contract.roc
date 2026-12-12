app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Geom
import Graph
import RadialLayout

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

Layout : {
	positions : List(Geom.Point),
	bounds : Geom.Rect,
	routes : List(Geom.Route),
}

## The generators produce small, finite drawings. Allow roundoff from
## translating both the clipped ends and their nodes to the drawing origin.
epsilon : F64
epsilon = 0.00000001

is_inside : Geom.Rect, Geom.Point -> Bool
is_inside = |box, p|
	F64.is_finite(p.x) and F64.is_finite(p.y)
		and p.x >= box.x - epsilon and p.x <= box.x + box.width + epsilon
		and p.y >= box.y - epsilon and p.y <= box.y + box.height + epsilon

## Identify the node an endpoint touches independently of the clipping
## calculation. For a zero-size node the center is its entire boundary.
is_attached : Geom.Point, Geom.Point, { width : F64, height : F64 } -> Bool
is_attached = |point, center, size| {
	dx = (point.x - center.x).abs() - size.width / 2
	dy = (point.y - center.y).abs() - size.height / 2
	dx <= epsilon and dy <= epsilon and (dx.abs() <= epsilon or dy.abs() <= epsilon)
}

has_geometry : Graph.Input, Layout -> Bool
has_geometry = |spec, layout| {
	box = layout.bounds
	if layout.positions.len() != spec.nodes.len() or layout.routes.len() != spec.edges.len() {
		return False
	}
	if ![box.x, box.y, box.width, box.height].all(F64.is_finite) or box.width < 0 or box.height < 0 {
		return False
	}
	position = |i| layout.positions.get(i) ?? crash "missing position for validated node"
	size = |i| spec.nodes.get(i) ?? crash "missing size for validated node"
	for i in 0..<spec.nodes.len() {
		p = position(i)
		s = size(i)
		if !is_inside(box, Geom.point(p.x - s.width / 2, p.y - s.height / 2)) or !is_inside(box, Geom.point(p.x + s.width / 2, p.y + s.height / 2)) {
			return False
		}
	}
	for i in 0..<spec.edges.len() {
		edge = spec.edges.get(i) ?? crash "missing source edge"
		route = layout.routes.get(i) ?? crash "missing source route"
		(from, to) = match route {
			Line(a, b) => (a, b)
			Polyline(points) => {
				if points.len() < 2 or !points.all(|p| is_inside(box, p)) {
					return False
				}
				(points.first() ?? crash "empty polyline", points.last() ?? crash "empty polyline")
			}
			Curves(segments) => {
				first = segments.first() ?? crash "empty curve route"
				var $last = first.from
				for segment in segments {
					if segment.from != $last or ![segment.ctl_a, segment.ctl_b, segment.to].all(|p| is_inside(box, p)) {
						return False
					}
					$last = segment.to
				}
				(first.from, $last)
			}
		}
		if !is_inside(box, from) or !is_inside(box, to) {
			return False
		}
		a = position(edge.from)
		b = position(edge.to)
		# A line between coincident centers has no direction to clip.
		coincident = edge.from != edge.to and a == b and from == a and to == b
		if !coincident and (!is_attached(from, a, size(edge.from)) or !is_attached(to, b, size(edge.to))) {
			return False
		}
	}
	True
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	# Include connected inputs above the eight-node coarsening threshold.
	n = (byte_at(bytes, 0) % 13).to_u64()
	m = (byte_at(bytes, 1) % 17).to_u64()
	nodes = List.repeat({}, n).map_with_index(
		|_, i| {
			width: (byte_at(bytes, 2 + i * 2) % 65).to_f64(),
			height: (byte_at(bytes, 3 + i * 2) % 65).to_f64(),
		},
	)
	denom = n.max(1)
	edge_start = 2 + n * 2
	edges0 = List.repeat({}, m).map_with_index(
		|_, i| {
			from: byte_at(bytes, edge_start + i * 2).to_u64() % denom,
			to: byte_at(bytes, edge_start + i * 2 + 1).to_u64() % denom,
		},
	)
	edges = if n == 0 {
		[]
	} else {
		edges0
	}
	spec = { nodes, edges }
	seed = byte_at(bytes, edge_start + m * 2).to_u32()

	force = Graph.layout_force(spec, { ..Graph.default_force_settings, max_iterations: 24 }, { ..Graph.default_force_run, seed })
	stress = Graph.layout_stress(spec, { ..Graph.default_stress_settings, max_iterations: 24 }, { ..Graph.default_stress_run, seed })
	circular = Graph.layout_circular(spec, Graph.default_circular_settings)
	radial = RadialLayout.layout_radial(spec, RadialLayout.radial_defaults)

	match (force, stress, circular, radial) {
		(Ok(f), Ok(s), Ok(c), Ok(r)) => {
			if f.components.len() != n or f.components != s.components or f.components != r.components {
				crash "general graph component labels disagree"
			}
			if c.order.len() != n or r.rings.len() != n {
				crash "circular or radial layout lost node alignment"
			}
			for (name, layout) in [("force", f.layout), ("stress", s.layout), ("circular", c.layout), ("radial", r.layout)] {
				if !has_geometry(spec, layout) {
					crash "${name} layout lost bounds, route continuity or endpoint alignment"
				}
			}
		}
		_ => crash "a valid general graph failed to lay out"
	}
	deterministic = force == Graph.layout_force(spec, { ..Graph.default_force_settings, max_iterations: 24 }, { ..Graph.default_force_run, seed })
		and stress == Graph.layout_stress(spec, { ..Graph.default_stress_settings, max_iterations: 24 }, { ..Graph.default_stress_run, seed })
		and circular == Graph.layout_circular(spec, Graph.default_circular_settings)
		and radial == RadialLayout.layout_radial(spec, RadialLayout.radial_defaults)

	if deterministic {
		Fuzz.keep
	} else {
		crash "a general graph layout changed when repeated"
	}
}

# Three nodes, one isolated. The other two have opposite parallel edges
# and a self-loop. Unequal node extents reveal swapped endpoints.
mixed : List(U8)
mixed = [3, 3, 40, 16, 0, 0, 9, 25, 0, 2, 2, 0, 2, 2, 42]

## The star shrinks by just one pair, so its coarsening stops.
## The cycle forms six pairs and exercises refinement from a smaller graph.
large_connected = |star| {
	var $bytes = [
		12.U8,
		if star {
			11
		} else {
			12
		},
	]
	for _ in 0..<12 {
		$bytes = $bytes.append(12).append(8)
	}
	for i in 1.U8..<12 {
		$bytes = $bytes.append(
			if star {
				0
			} else {
				i - 1
			},
		).append(i)
	}
	if star {
		$bytes
	} else {
		$bytes.append(11).append(0)
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "twelve node star", revision: "1", make: || large_connected(True) }),
		Fuzz.example({ name: "twelve node cycle", revision: "1", make: || large_connected(False) }),
		Fuzz.example({ name: "opposite edges and loop", revision: "1", make: || mixed }),
		Fuzz.example({ name: "point nodes", revision: "1", make: || [2, 1, 0, 0, 0, 0, 1, 0] }),
	],
	name: "graph-layout-cross-family-contract",
	generator: Fuzz.list(Fuzz.u8, 96),
	test,
	show: |input| Str.inspect(input),
})

## Check a self-loop, both directions of a parallel edge and an isolate
## with the same input across all four families.
expect {
	_ = test(mixed)
	True
}

## A reversed route has the right length and bounds but the wrong ends.
expect {
	spec = {
		nodes: List.repeat({ width: 10, height: 10 }, 2),
		edges: [{ from: 0, to: 1 }],
	}
	a = Geom.point(10, 5)
	b = Geom.point(20, 5)
	layout = {
		positions: [Geom.point(5, 5), Geom.point(25, 5)],
		routes: [Line(a, b)],
		bounds: { x: 0, y: 0, width: 30, height: 10 },
	}
	has_geometry(spec, layout) and !has_geometry(spec, { ..layout, routes: [Line(b, a)] })
}
