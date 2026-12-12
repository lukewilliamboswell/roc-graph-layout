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
}
