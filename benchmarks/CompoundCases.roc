import layout.Compound
import layout.Graph
import layout.Tree

## Vary the group structure, edge order and routing independently.
## Size counts groups in the depth and branch cases and nodes elsewhere.
CompoundCases := [].{
	deep_combs : List(Str)
	deep_combs = ["deep_tree", "deep_reverse", "deep_layered", "deep_circular", "deep_edgeless", "deep_star", "deep_decimal"]

	counts_groups : Str -> Bool
	counts_groups = |kind| match kind {
		"deep" | "comb" | "reverse" | "fraction" | "empty" | "branches" => True
		_ => CompoundCases.deep_combs.contains(kind)
	}

	# The deep chain contains just one node. The comb adds one
	# node at each level, either before or after the nested group.
	group_case : Str, List(U64) -> Compound.Input
	group_case = |kind, ids| {
		Group(base) = Compound.default_group
		insets = if (kind == "fraction") Compound.uniform_insets(0.1) else base.insets
		group = |children| Group({ ..base, children, insets })
		root = if kind == "branches" {
			# Each sibling owns exactly one edge. Only the local tree
			# needs to see it when checking and placing the group.
			algorithm = TreeTidy(Tree.default_settings)
			group(ids.map(|i| Nested(Group({ ..base, children: [Node(2 * i), Node(2 * i + 1)], algorithm }))))
		} else {
			leaf = group(if (kind == "empty") [] else [Node(0)])
			algorithm = match kind {
				"deep_tree" | "deep_reverse" | "deep_star" => TreeTidy(Tree.default_settings)
				"deep_layered" => LayeredSweep(Compound.default_layered)
				"deep_circular" | "deep_edgeless" => GraphCircular(Graph.default_circular_settings)
				_ => base.algorithm
			}
			ids.drop_first(1).fold(
				leaf,
				|child, i| {
					children = match kind {
						"empty" | "deep" => [Nested(child)]
						"reverse" | "deep_reverse" => [Nested(child), Node(i)]
						_ => [Node(i), Nested(child)]
					}
					padding = if kind == "deep_decimal" {
						Compound.uniform_insets((i % 73 + 1).to_f64() / 10)
					} else insets
					Group({ ..base, children, algorithm, insets: padding })
				},
			)
		}
		count = match kind {
			"empty" => 0
			"deep" => 1
			"branches" => 2 * ids.len()
			_ => ids.len()
		}
		nodes = List.repeat({ width: 24, height: 16 }, count)
		# Compare adjacent levels with a star whose edges all start
		# at the deepest node. The circular control has no edges.
		edges = match kind {
			"branches" => ids.map(|i| { from: 2 * i, to: 2 * i + 1 })
			"deep_star" => ids.drop_first(1).map(|i| { from: 0, to: i })
			"deep_edgeless" => []
			_ => if CompoundCases.deep_combs.contains(kind) {
				ids.drop_first(1).map(|i| { from: i, to: i - 1 })
			} else []
		}
		{ ..Compound.default_input, root, graph: { nodes, edges }, routing: Straight }
	}

	make : Str, U64 -> Compound.Input
	make = |kind, n| {
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		if CompoundCases.counts_groups(kind) {
			if n == 0 {
				crash "need at least one compound group"
			}
			return CompoundCases.group_case(kind, ids)
		}
		nodes = List.repeat({ width: 24, height: 16 }, n)
		group = |children, algorithm| Group({ children, algorithm, insets: Compound.uniform_insets(16), header: None, min_width: 0, min_height: 0 })
		rows = Rows({ gap: if (kind == "equal") 4 else 20 })
		algorithm = match kind {
			"tree" | "tree_reverse" | "tree_binary" | "chain" => TreeTidy(Tree.default_settings)
			"radial" => TreeRadial(Tree.default_radial_settings)
			_ => rows
		}
		nested = kind == "nested" or kind == "nested_edges" or kind == "nested_ports" or kind == "one_edge"
		children = ids.map(
			|i| if nested {
				Nested(group([Node(i)], rows))
			} else {
				Node(i)
			},
		)
		edges = if (kind == "equal") [] else ids.drop_first(1).map(
			|i| match kind {
				"tree" | "radial" => { from: 0, to: i }
				"tree_reverse" => { from: n - 1, to: n - 1 - i }
				"tree_binary" => { from: (i - 1) // 2, to: i }
				_ => { from: i - 1, to: i }
			},
		)
		routing = if (kind == "nested_edges" or kind == "nested_ports" or kind == "one_edge" or kind == "flat_edges") Compound.default_routing else Straight
		group_attachments = if kind == "nested_ports" {
			edges.map_with_index(|_, i| [{ edge: i, group: i + 1, attachment: On(Right) }, { edge: i, group: i + 2, attachment: On(Left) }]).join()
		} else []
		attachments = if kind == "attached" or kind == "attached_reverse" {
			edges.map_with_index(|_, i| { edge: if (kind == "attached") i else n - 2 - i, endpoint: To, attachment: On(Left) })
		} else []
		{ ..Compound.default_input, attachments, graph: { nodes, edges: if (kind == "one_edge") edges.take_first(1) else edges }, root: group(children, algorithm), routing, group_attachments }
	}

}

expect {
	["deep", "comb", "reverse", "fraction", "empty", "branches"].all(
		|kind| {
			input = CompoundCases.make(kind, 4)
			match Compound.layout(input, Compound.default_run) {
				Err(_) => False
				Ok(value) => {
					nodes = match kind {
						"deep" => 1.U64
						"empty" => 0
						"branches" => 8
						_ => 4
					}
					value.layout.positions.len() == nodes
						and value.groups.len() == (if (kind == "branches") 5 else 4)
						and value.layout.routes.len() == (if (kind == "branches") 4 else 0)
				}
			}
		},
	)
}

expect {
	CompoundCases.deep_combs.all(
		|kind| {
			input = CompoundCases.make(kind, 4)
			Group(root) = input.root
			shape = match (root.algorithm, root.children) {
				(TreeTidy(_), [Node(3), Nested(_)]) => kind == "deep_tree" or kind == "deep_star"
				(TreeTidy(_), [Nested(_), Node(3)]) => kind == "deep_reverse"
				(LayeredSweep(_), [Node(3), Nested(_)]) => kind == "deep_layered"
				(GraphCircular(_), [Node(3), Nested(_)]) => kind == "deep_circular" or kind == "deep_edgeless"
				(Rows(_), [Node(3), Nested(_)]) => kind == "deep_decimal" and root.insets == Compound.uniform_insets(0.4)
				_ => False
			}
			edges = match kind {
				"deep_star" => [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }]
				"deep_edgeless" => []
				_ => [{ from: 1, to: 0 }, { from: 2, to: 1 }, { from: 3, to: 2 }]
			}
			match Compound.layout(input, Compound.default_run) {
				Err(_) => False
				Ok(value) => shape and CompoundCases.counts_groups(kind)
					and input.graph.edges == edges
					and value.layout.positions.len() == 4
					and value.groups.len() == 4
					and value.layout.routes.len() == edges.len()
			}
		},
	)
}
