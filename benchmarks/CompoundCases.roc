import layout.Compound
import layout.Tree

## Vary the group structure, edge order and routing independently.
## Each nested row has one group per node.
CompoundCases := [].{
	make : Str, U64 -> Compound.Input
	make = |kind, n| {
		ids = List.repeat({}, n).map_with_index(|_, i| i)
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
