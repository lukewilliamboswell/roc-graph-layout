import layout.Compound
import layout.Metrics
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
		var $widths = List.repeat(0.F64, n)
		# Prepend children in reverse input order.
		for e in graph.edges.rev() {
			if e.from >= n or e.to >= n or $parent.get(e.to) != Ok(n) {
				return None
			}
			$parent = $parent.set(e.to, e.from) ?? []
			$next = $next.set(e.to, $first.get(e.from) ?? n) ?? []
			$first = $first.set(e.from, e.to) ?? []
			$degree = $degree.set(e.from, ($degree.get(e.from) ?? 0) + 1) ?? []
			size = graph.nodes.get(e.to) ?? crash "missing child"
			$widths = $widths.set(e.from, ($widths.get(e.from) ?? 0) + size.width) ?? []
		}
		root_node = $parent.find_first_index(|p| p == n) ?? n
		if root_node == n {
			return None
		}
		branches = $degree.get(root_node) ?? 0
		inset = 24.F64
		clearance = (level_gap / 2).min(12)
		# When the branches are chains, equal columns keep the middle
		# child directly below the root even if the node widths differ.
		var $column = 0.F64
		if branches > 1 and branches % 2 == 1 {
			for i in 0..<n {
				if i != root_node {
					if ($degree.get(i) ?? 0) > 1 {
						$column = 0
						break
					}
					width = (graph.nodes.get(i) ?? crash "missing node").width
					$column = $column.max(width + 2 * inset)
				}
			}
		}
		tree = |children, gap, min_width| Group({ children, algorithm: TreeTidy({ sibling_gap: gap, subtree_gap: gap, level_gap, direction: Down }), insets: Compound.uniform_insets(inset), header: None, min_width, min_height: 0 })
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
			$children = $children.append(Nested(tree($members.map(|node| Node(node)), node_gap, $column)))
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
			# Let the outer branches leave horizontally. Below the
			# root, the parent is centered over its children. Require
			# space for the turn beyond the parent's side.
			count = $degree.get(e.from) ?? 0
			source = if count >= 3 and (k == 1 or k == count) and {
				parent = graph.nodes.get(e.from) ?? crash "missing parent"
				child = graph.nodes.get(e.to) ?? crash "missing child"
				gap = if (e.from == root_node) node_gap + 2 * inset else node_gap
				span = ($widths.get(e.from) ?? 0) + (count - 1).to_f64() * gap
				span - child.width >= parent.width + 2 * clearance
			} {
				{ side: if (k == 1) Left else Right, offset: 0.5 }
			} else {
				{ side: Bottom, offset: k.to_f64() / (count + 1).to_f64() }
			}
			$attachments = $attachments.append({ edge: $index, endpoint: From, attachment: Fixed(source) }).append({ edge: $index, endpoint: To, attachment: Fixed({ side: Top, offset: 0.5 }) })
			if e.from == root_node {
				$portals = $portals.append({ edge: $index, group: k, attachment: On(Top) })
			}
			$index = $index + 1
		}
		Some({ ..Compound.default_input, graph, root: tree($children, node_gap, 0), attachments: $attachments, group_attachments: $portals, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: clearance }) })
	}
}

# Unequal outer branches need only one turn each and the middle
# branch can run straight through the top of its group.
expect {
	graph = {
		nodes: [{ width: 54, height: 34 }, { width: 80, height: 40 }, { width: 36, height: 28 }, { width: 54, height: 24 }],
		edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 0, to: 3 }],
	}
	match BranchGroups.input(graph, 56, 32) {
		None => False
		Some(input) => match Compound.layout(input, Compound.default_run) {
			Err(_) => False
			Ok(result) => match result.layout.routes {
				[Polyline([a, b, ..]), Polyline([c, .., d]), Polyline([e, f, ..])] => {
					left = a.y == b.y and a.x > b.x
					right = e.y == f.y and e.x < f.x
					left and right and c.x == d.x and Metrics.bends(result.layout.routes) == 2
				}
				_ => False
			}
		}
	}
}

# A wide parent leaves 10 units on the left and 19 on the right.
# Only the right turn has the required 12 units of clearance.
expect {
	graph = {
		nodes: [54.F64, 80, 64, 54, 36, 36].map(|width| { width, height: 24 }),
		edges: [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 1, to: 4 }, { from: 1, to: 5 }],
	}
	match BranchGroups.input(graph, 14, 24) {
		None => False
		Some(input) => match Compound.layout(input, Compound.default_run) {
			Err(_) => False
			Ok(result) => match result.layout.routes {
				[_, _, Polyline([a, b, ..]), _, Polyline([c, d, ..])] => a.x == b.x and c.y == d.y
				_ => False
			}
		}
	}
}
