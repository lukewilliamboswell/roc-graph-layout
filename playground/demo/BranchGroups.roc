import layout.Compound
import layout.Route

## A rooted tree has a natural partition. Keep the root visible and put
## each branch in its own box. The order comes from the graph's edges.
BranchGroups := [].{
	Graph : { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }

	input : Graph, F64, F64 -> [Some(Compound.Input), None]
	input = |graph, node_gap, level_gap| {
		n = graph.nodes.len()
		if n < 3 or graph.edges.len() != n - 1 {
			return None
		}
		var $parent = List.repeat(n, n)
		var $first = List.repeat(n, n)
		var $next = List.repeat(n, n)
		var $degree = List.repeat(0.U64, n)
		# Prepend children in reverse input order.
		for e in graph.edges.rev() {
			if e.from >= n or e.to >= n or $parent.get(e.to) != Ok(n) {
				return None
			}
			$parent = $parent.set(e.to, e.from) ?? []
			$next = $next.set(e.to, $first.get(e.from) ?? n) ?? []
			$first = $first.set(e.from, e.to) ?? []
			$degree = $degree.set(e.from, ($degree.get(e.from) ?? 0) + 1) ?? []
		}
		root_node = $parent.find_first_index(|p| p == n) ?? n
		if root_node == n {
			return None
		}
		tree = |children, gap| Group({ children, algorithm: TreeTidy({ sibling_gap: gap, subtree_gap: gap, level_gap, direction: Down }), insets: Compound.uniform_insets(24), header: None, min_width: 0, min_height: 0 })
		var $children = [Node(root_node)]
		var $branch = $first.get(root_node) ?? n
		var $seen = 1.U64
		while $branch < n {
			var $members = [$branch]
			var $at = 0.U64
			while $at < $members.len() {
				v = $members.get($at) ?? crash "missing branch member"
				var $child = $first.get(v) ?? n
				while $child < n {
					$members = $members.append($child)
					$child = $next.get($child) ?? n
				}
				$at = $at + 1
			}
			$seen = $seen + $members.len()
			$children = $children.append(Nested(tree($members.map(|node| Node(node)), node_gap)))
			$branch = $next.get($branch) ?? n
		}
		if $seen != n {
			return None
		}
		var $used = List.repeat(0.U64, n)
		var $attachments = []
		var $portals = []
		var $index = 0.U64
		for e in graph.edges {
			k = ($used.get(e.from) ?? 0) + 1
			$used = $used.set(e.from, k) ?? []
			offset = k.to_f64() / (($degree.get(e.from) ?? 0) + 1).to_f64()
			$attachments = $attachments.append({ edge: $index, endpoint: From, attachment: Fixed({ side: Bottom, offset }) }).append({ edge: $index, endpoint: To, attachment: Fixed({ side: Top, offset: 0.5 }) })
			if e.from == root_node {
				$portals = $portals.append({ edge: $index, group: k, attachment: On(Top) })
			}
			$index = $index + 1
		}
		Some({ ..Compound.default_input, graph, root: tree($children, node_gap), attachments: $attachments, group_attachments: $portals, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: (level_gap / 2).min(12) }) })
	}
}
