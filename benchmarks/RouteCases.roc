import layout.Geom
import layout.Metrics
import layout.Route

## The two benchmark drivers use the same geometry. Size counts edges.
RouteCases := [].{
	make : Str, U64 -> Route.Input
	make = |fixture, n| {
		shared = fixture == "shared_port"
		loops = fixture == "loop_ports"
		tracks = fixture == "parallel_tracks"
		count = if loops {
			n
		} else if tracks {
			2 * ((n + 2) // 3)
		} else {
			n + 1
		}
		size = if loops or tracks {
			{ width: 20, height: 20 }
		} else {
			{ width: 24, height: 16 }
		}
		nodes = List.repeat(size, count)
		positions = nodes.map_with_index(
			|_, i| if tracks {
				{ x: (i % 2).to_f64() * 200, y: (i // 2).to_f64() * 200 + (i % 2).to_f64() * 100 }
			} else if shared {
				if i == 0 {
					{ x: 0, y: n.to_f64() * 10 }
				} else {
					{ x: 240 + (i % 8).to_f64() * 36, y: i.to_f64() * 20 }
				}
			} else {
				{ x: i.to_f64() * 40, y: 0 }
			},
		)
		edges = List.repeat(0, n).map_with_index(
			|_, i| if loops {
				{ from: i, to: i }
			} else if tracks {
				from = 2 * (i // 3)
				{ from, to: from + 1 }
			} else if shared {
				{ from: 0, to: i + 1 }
			} else {
				{ from: i, to: i + 1 }
			},
		)
		attachments = if shared or loops {
			List.repeat(0, n * 2).map_with_index(
				|_, i| {
					side = if loops {
						Top
					} else if i % 2 == 0 {
						Right
					} else {
						Left
					}
					{
						edge: i // 2,
						endpoint: if i % 2 == 0 {
							From
						} else {
							To
						},
						attachment: Fixed({ side, offset: 0.5 }),
					}
				},
			)
		} else {
			[]
		}
		{ ..Route.default_input, graph: { nodes, edges }, positions, attachments }
	}

	## The dense fixture puts one 24 by 16 node on each successive layer.
	## Check the finished paths independently of the router's spatial index.
	## The two aggregate limits apply to this fixture only.
	check_dense : Route.Input, List(Geom.Route) -> {}
	check_dense = |input, routes| {
		edges = input.graph.edges
		centers = input.positions
		if routes.len() != edges.len() or !input.graph.nodes.all(|node| node == { width: 24, height: 16 }) {
			crash "unexpected dense fixture or route count"
		}
		for i in 1..<centers.len().max(1) {
			a = centers.get(i - 1) ?? crash "missing previous layer"
			b = centers.get(i) ?? crash "missing layer"
			if a.y >= b.y {
				crash "dense clearance checks require centers in layer order"
			}
		}
		for i in 0..<routes.len() {
			edge = edges.get(i) ?? crash "missing dense edge"
			points = match routes.get(i) {
				Ok(Polyline(ps)) if ps.len() >= 2 => ps
				_ => crash "expected a polyline for dense edge ${i.to_str()}"
			}
			for k in 1..<points.len() {
				a = points.get(k - 1) ?? crash "missing segment start"
				b = points.get(k) ?? crash "missing segment end"
				if !RouteCases.clear_segment(centers, edge, a, b) {
					crash "invalid dense edge ${i.to_str()} at segment ${k.to_str()}"
				}
			}
		}
		bends = Metrics.bends(routes)
		crossings = Metrics.crossings(routes)
		# Independent counts from the reference drawings. The 250-node
		# case needs an extra pair of turns around a blocked connection.
		(max_bends, max_crossings) = match centers.len() {
			125 => (1928, 6767)
			250 => (3930, 14290)
			500 => (7928, 29647)
			1000 => (15926, 59708)
			1250 => (19928, 74944)
			1500 => (23928, 89929)
			2000 => (31926, 120540)
			_ => (2 * edges.len() + 2, 8 * edges.len())
		}
		if bends > max_bends or crossings > max_crossings {
			crash "dense drawing has ${bends.to_str()} bends and ${crossings.to_str()} crossings on ${edges.len().to_str()} edges"
		}
		{}
	}

	clear_segment : List(Geom.Point), { from : U64, to : U64 }, Geom.Point, Geom.Point -> Bool
	clear_segment = |centers, edge, a, b| {
		if a == b or (a.x != b.x and a.y != b.y) or !F64.is_finite(a.x) or !F64.is_finite(a.y) or !F64.is_finite(b.x) or !F64.is_finite(b.y) {
			return False
		}
		# Expand the segment by half a node plus eight units of clearance.
		# A center on the boundary is allowed. Skip all earlier layers.
		top = a.y.min(b.y) - 16
		bottom = a.y.max(b.y) + 16
		var $lo = 0.U64
		var $hi = centers.len()
		while $lo < $hi {
			mid = ($lo + $hi) / 2
			center = centers.get(mid) ?? crash "midpoint outside layer range"
			if center.y <= top {
				$lo = mid + 1
			} else {
				$hi = mid
			}
		}
		while $lo < centers.len() {
			center = centers.get($lo) ?? crash "missing layer center"
			if center.y >= bottom {
				break
			}
			if $lo != edge.from and $lo != edge.to and center.x > a.x.min(b.x) - 20 and center.x < a.x.max(b.x) + 20 {
				return False
			}
			$lo = $lo + 1
		}
		True
	}
}

expect {
	centers = [Geom.point(0, -40), Geom.point(0, 0), Geom.point(0, 40)]
	edge = { from: 0.U64, to: 2.U64 }
	vertical = |x| RouteCases.clear_segment(centers, edge, Geom.point(x, -40), Geom.point(x, 40))
	horizontal = |y| RouteCases.clear_segment(centers, edge, Geom.point(-24, y), Geom.point(24, y))
	vertical(20) and !vertical(19) and horizontal(16) and !horizontal(15) and horizontal(-40)
}
