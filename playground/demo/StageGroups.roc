import layout.Compound
import layout.Layered
import layout.Route
import BranchGroups

## Collect parallel work at the same dependency depth. A link that
## skips work can travel below the intervening stages.
StageGroups := [].{
	input : BranchGroups.Graph, F64, F64 -> [Some(Compound.Input), None]
	input = |graph, node_gap, layer_gap| {
		n = graph.nodes.len()
		if n < 3 or graph.edges.is_empty() {
			return None
		}
		var $ranks = List.repeat(0.U64, n)
		# The editor accepts arbitrary graphs. Only use this grouping
		# when dependencies already follow their producers in the list.
		var $first = List.repeat(n, n)
		var $last = List.repeat(n, n)
		var $next = List.repeat(n, n)
		var $heads = List.repeat(graph.edges.len(), n)
		var $links = List.repeat(graph.edges.len(), graph.edges.len())
		for i in 0..<graph.edges.len() {
			e = graph.edges.get(i) ?? crash "missing dependency"
			if e.from >= e.to or e.to >= n {
				return None
			}
			$links = $links.set(i, $heads.get(e.from) ?? graph.edges.len()) ?? []
			$heads = $heads.set(e.from, i) ?? []
		}
		var $max = 0.U64
		var $slot = List.repeat(0.U64, n)
		var $height = List.repeat(0.0.F64, n)
		var $center = List.repeat(0.0.F64, n)
		var $counts = List.repeat(0.U64, n)
		for v in 0..<n {
			level = $ranks.get(v) ?? 0
			$max = $max.max(level)
			previous = $last.get(level) ?? n
			if previous == n {
				$first = $first.set(level, v) ?? []
			}
			else {
				$next = $next.set(previous, v) ?? []
			}
			$last = $last.set(level, v) ?? []
			count = $counts.get(level) ?? 0
			size = (graph.nodes.get(v) ?? crash "node").height
			start = ($height.get(level) ?? 0) + (if (count == 0) 0.0 else node_gap)
			$center = $center.set(v, start + size / 2) ?? []
			$height = $height.set(level, start + size) ?? []
			$slot = $slot.set(v, count) ?? []
			$counts = $counts.set(level, count + 1) ?? []
			var $edge = $heads.get(v) ?? graph.edges.len()
			while $edge < graph.edges.len() {
				to = (graph.edges.get($edge) ?? crash "dependency").to
				$ranks = $ranks.set(to, ($ranks.get(to) ?? 0).max(level + 1)) ?? []
				$edge = $links.get($edge) ?? graph.edges.len()
			}
		}
		if ($counts.get(0) ?? 0) != 1 or $max + 1 == n {
			return None
		}
		counts = $counts
		ranks = $ranks
		slot = $slot
		var $group_of = List.repeat(0.U64, n)
		var $group_count = 0.U64
		var $children = []
		# Keep the bend clearance smaller than the distance from a
		# node to the boundary. A turn must not coincide with its port.
		inset = 32.F64
		clearance = (layer_gap / 2).min(inset - 2)
		Group(base) = Compound.default_group
		for level in 0..<($max + 1) {
			var $v = $first.get(level) ?? n
			if ($counts.get(level) ?? 0) == 1 {
				$children = $children.append(Node($v))
			} else {
				$group_count = $group_count + 1
				var $col = []
				while $v < n {
					$group_of = $group_of.set($v, $group_count) ?? []
					$col = $col.append(Node($v))
					$v = $next.get($v) ?? n
				}
				$children = $children.append(Nested(Group({ ..base, children: $col, algorithm: Columns({ gap: node_gap }), insets: Compound.uniform_insets(inset) })))
			}
		}
		settings = { ..Layered.default_settings, direction: Right, layer_gap, node_gap, routing: Straight }
		root = Group({ ..base, children: $children, algorithm: LayeredSweep({ ..Compound.default_layered, settings }) })
		group_of = $group_of
		var $portals = []
		var $attachments = []
		for i in 0..<graph.edges.len() {
			e = graph.edges.get(i) ?? crash "dependency"
			shortcut = (ranks.get(e.to) ?? 0) > (ranks.get(e.from) ?? 0) + 1
			for endpoint in [From, To] {
				v = if (endpoint == From) e.from else e.to
				other = if (endpoint == From) e.to else e.from
				level = ranks.get(v) ?? 0
				side = if (shortcut) Bottom else if (endpoint == From) Right else Left
				group = group_of.get(v) ?? 0
				if shortcut and ($last.get(level) ?? n) != v {
					return None
				}
				opposite = counts.get(ranks.get(other) ?? n) ?? 0
				offset = if (shortcut or group != 0) 0.5 else ((slot.get(other) ?? 0) + 1).to_f64() / (opposite + 1).to_f64()
				$attachments = $attachments.append({ edge: i, endpoint, attachment: Fixed({ side, offset }) })
				if group > 0 {
					portion = if (shortcut) 0.5 else (inset + ($center.get(v) ?? 0)) / (2 * inset + ($height.get(level) ?? 0))
					$portals = $portals.append({ edge: i, group, attachment: Fixed({ side, offset: portion }) })
				}
			}
		}
		Some({ ..Compound.default_input, graph, root, group_attachments: $portals, attachments: $attachments, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: clearance }) })
	}
}
