app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Graph
import ForceLayout
import Geom

byte_at : List(U8), U64 -> U8
byte_at = |bytes, index| bytes.get(index) ?? 0

finite_route : Geom.Route -> Bool
finite_route = |route|
	match route {
		Line(from, to) =>
			F64.is_finite(from.x) and F64.is_finite(from.y) and F64.is_finite(to.x) and F64.is_finite(to.y)
		Polyline(points) => points.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
		Curves(segments) =>
			segments.all(
				|s|
					F64.is_finite(s.from.x)
						and F64.is_finite(s.from.y)
						and F64.is_finite(s.ctl_a.x)
						and F64.is_finite(s.ctl_a.y)
						and F64.is_finite(s.ctl_b.x)
						and F64.is_finite(s.ctl_b.y)
						and F64.is_finite(s.to.x)
						and F64.is_finite(s.to.y),
			)
	}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	node_count = (byte_at(bytes, 0) % 9).to_u64()
	edge_count = (byte_at(bytes, 1) % 17).to_u64()

	nodes = List.repeat({}, node_count).map_with_index(
		|_, index| {
			raw_width = (byte_at(bytes, 2 + index * 2) % 80).to_f64()
			raw_height = (byte_at(bytes, 3 + index * 2) % 80).to_f64()
			{
				width: if byte_at(bytes, 2 + index * 2) % 17 == 0 {
					0 - raw_width
				} else {
					raw_width
				},
				height: if byte_at(bytes, 3 + index * 2) % 19 == 0 {
					0 - raw_height
				} else {
					raw_height
				},
			}
		},
	)
	edge_base = 2 + node_count * 2
	edges = List.repeat({}, edge_count).map_with_index(
		|_, index| {
			from: (byte_at(bytes, edge_base + index * 2) % 12).to_u64(),
			to: (byte_at(bytes, edge_base + index * 2 + 1) % 12).to_u64(),
		},
	)

	gap = (byte_at(bytes, edge_base + edge_count * 2) % 64).to_f64()
	settings = {
		..Graph.default_force_settings,
		node_gap: if gap > 48 {
			0 - gap
		} else {
			gap
		},
		max_iterations: (byte_at(bytes, edge_base + edge_count * 2 + 1) % 40).to_u64(),
	}
	# The generator uses finite dimensions and a single fallible setting.
	# Count both invalid ends of an edge, even if neither names a node.
	var $expected = []
	for (i, node) in nodes.map_with_index(|node, i| (i, node)) {
		if node.width < 0 {
			$expected = $expected.append(InvalidNodeWidth(i))
		}
		if node.height < 0 {
			$expected = $expected.append(InvalidNodeHeight(i))
		}
	}
	for (i, edge) in edges.map_with_index(|edge, i| (i, edge)) {
		if edge.from >= node_count {
			$expected = $expected.append(MissingEdgeStart(i, edge.from))
		}
		if edge.to >= node_count {
			$expected = $expected.append(MissingEdgeEnd(i, edge.to))
		}
	}
	if settings.node_gap < 0 {
		$expected = $expected.append(InvalidNodeGap)
	}

	input = { nodes, edges }
	preparation = ForceLayout.prepare_force(input, settings)
	one_call = Graph.layout_force(input, settings, Graph.default_force_run)
	match (preparation, one_call) {
		(Err(problems), Err(other)) => {
			if $expected.is_empty() or problems != $expected or problems != other {
				crash "force validation returned the wrong problems or source indices"
			}
			Fuzz.keep
		}
		(Ok(prepared), Ok(result)) => {
			if !$expected.is_empty() {
				crash "force accepted an invalid graph or gap"
			}
			if ForceLayout.run_force(prepared, Graph.default_force_run) != result {
				crash "prepared force layout disagrees with one-call layout"
			}
			b = result.layout.bounds
			finite = result.layout.positions.all(|p| F64.is_finite(p.x) and F64.is_finite(p.y))
				and result.layout.routes.all(finite_route)
				and F64.is_finite(b.x)
				and F64.is_finite(b.y)
				and F64.is_finite(b.width)
				and F64.is_finite(b.height)
			aligned = result.layout.positions.len() == nodes.len()
				and result.layout.routes.len() == edges.len()
				and result.components.len() == nodes.len()
			if finite and aligned {
				Fuzz.keep
			} else {
				crash "force layout violated totality or index alignment"
			}
		}
		_ => crash "force preparation and layout disagree on validity"
	}
}

invalid = [1, 1, 17, 19, 2, 3, 49]

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "two bad dimensions, both ends and gap", revision: "1", make: || invalid }),
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
	],
	name: "graph-layout-validation-totality",
	generator: Fuzz.list(Fuzz.u8, 96),
	test,
	show: |input| Str.inspect(input),
})

## Report all five independent problems together in source order.
expect {
	_ = test(invalid)
	True
}
