import layout.Layered

## Shared by the native telemetry runner and the roc-star workloads.
GroupedCases :: {}.{
	Graph : { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }
	Case : { input : Layered.GroupedInput, settings : Layered.GroupedSettings, args : Layered.GroupedRunArgs }
	make : Graph, Str, Str, U64 -> Case
	make = |graph, fixture, operation, seed| {
		members = List.repeat(0, graph.nodes.len()).map_with_index(|_, i| Node(i))
		half = graph.nodes.len() / 2
		child = Layered.group({ ..Layered.default_group_options, children: members.take_first(half), padding: { top: 12, right: 12, bottom: 12, left: 12 } })
		root = Layered.group({ ..Layered.default_group_options, children: [Nested(child)].concat(members.drop_first(half)) })
		witness = fixture == "model_order"
		witness_groups = if witness {
			List.repeat(0, graph.nodes.len() / 3).map_with_index(
				|_, copy| {
					inside = List.repeat(0, 3).map_with_index(|_, i| copy * 3 + i).keep_if(|i| i % 2 == 1).map(|i| Node(i))
					inner = Layered.group({ ..Layered.default_group_options, children: inside, padding: { top: 12, right: 12, bottom: 12, left: 12 } })
					Nested(Layered.group({ ..Layered.default_group_options, children: [Nested(inner)], padding: { top: 12, right: 12, bottom: 12, left: 12 } }))
				},
			)
		} else {
			[]
		}
		# Only complete triples have a nested group. Keep any trailing
		# nodes at the root when the requested size ends mid-triple.
		complete = graph.nodes.len() - graph.nodes.len() % 3
		witness_root = Layered.group({ ..Layered.default_group_options, children: List.repeat(0, graph.nodes.len()).map_with_index(|_, i| i).keep_if(|i| i % 2 == 0 or i >= complete).map(|i| Node(i)).concat(witness_groups) })
		input = {
			..Layered.default_grouped_input,
			nodes: graph.nodes,
			edges: graph.edges.map(|edge| { from: Node(edge.from), to: Node(edge.to) }),
			end_labels: if operation == "end_labels" or operation == "mixed_labels" {
				graph.edges.map_with_index(
					|_, edge| {
						edge,
						endpoint: From,
						width: 16.328125,
						height: if operation == "mixed_labels" {
							14 + (edge % 2).to_f64()
						} else {
							14
						},
					},
				)
			} else {
				[]
			},
			root: if operation == "end_labels" or operation == "mixed_labels" or operation == "no_labels" {
				Layered.group({ ..Layered.default_group_options, children: members })
			} else if witness {
				witness_root
			} else {
				root
			},
			edge_labels: if witness {
				List.repeat(0, graph.edges.len()).map_with_index(|_, i| i).keep_if(|i| i % 3 == 0).map(|edge| { edge, width: ([10.0, 10.0, 3.0, 8.0].get((21 + edge % 10) % 4) ?? 10), height: 17 })
			} else {
				[]
			},
		}
		settings = if witness {
			{ ..Layered.default_grouped_settings, direction: Right }
		} else {
			Layered.default_grouped_settings
		}
		args = { ..Layered.default_grouped_run, seed: seed.to_u32_wrap() }
		{ input, settings, args }
	}
}
