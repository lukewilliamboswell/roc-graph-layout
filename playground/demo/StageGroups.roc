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
			$counts = $counts.set(level, ($counts.get(level) ?? 0) + 1) ?? []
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
		# Between a split and a join, keep each independent branch
		# together across columns. A shortcut touching a group uses the bottom
		# port, so preserve the given order in that case.
		siblings = StageGroups.branches(graph.edges, ranks, counts)
		var $placed = List.repeat(0.U64, n)
		for v in siblings.order {
			level = ranks.get(v) ?? 0
			previous = $last.get(level) ?? n
			if previous == n {
				$first = $first.set(level, v) ?? []
			}
			else {
				$next = $next.set(previous, v) ?? []
			}
			$last = $last.set(level, v) ?? []
			count = $placed.get(level) ?? 0
			size = (graph.nodes.get(v) ?? crash "node").height
			start = ($height.get(level) ?? 0) + (if (count == 0) 0.0 else node_gap)
			$center = $center.set(v, start + size / 2) ?? []
			$height = $height.set(level, start + size) ?? []
			$slot = $slot.set(v, count) ?? []
			$placed = $placed.set(level, count + 1) ?? []
		}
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
				degree = if (endpoint == From) siblings.outgoing.get(v) ?? 0 else siblings.incoming.get(v) ?? 0
				offset = if (shortcut or (group != 0 and degree < 2)) 0.5 else ((slot.get(other) ?? 0) + 1).to_f64() / (opposite + 1).to_f64()
				# Project the port back from the boundary. Rounding the two
				# fractions independently can introduce a tiny extra elbow.
				aligned = if group > 0 {
					height = (graph.nodes.get(v) ?? crash "missing node").height
					length = 2 * inset + ($height.get(level) ?? 0)
					top = inset + ($center.get(v) ?? 0) - height / 2
					desired = top + offset * height
					fraction = desired / length
					portion = if shortcut {
						0.5
					} else if fraction * length == desired {
						fraction
					} else {
						# Use one common subpixel position when the exact center
						# cannot round-trip through the group offset.
						steps = 16777216.F64
						(fraction * steps + 0.5).to_u64_wrap().to_f64() / steps
					}
					$portals = $portals.append({ edge: i, group, attachment: Fixed({ side, offset: portion }) })
					if shortcut or height <= 0 {
						offset
					} else {
						at = (portion * length - top) / height
						if (at > 0 and at < 1) at else offset
					}
				} else {
					offset
				}
				$attachments = $attachments.append({ edge: i, endpoint, attachment: Fixed({ side, offset: aligned }) })
			}
		}
		Some({ ..Compound.default_input, graph, root, group_attachments: $portals, attachments: $attachments, routing: Orthogonal({ ..Route.default_settings, obstacle_gap: clearance }) })
	}

	branches : List({ from : U64, to : U64 }), List(U64), List(U64) -> { order : List(U64), incoming : List(U64), outgoing : List(U64) }
	branches = |edges, ranks, counts| {
		n = ranks.len()
		none = 2 * edges.len()
		var $heads = List.repeat(none, n)
		var $links = List.with_capacity(none)
		var $incoming = List.repeat(0.U64, n)
		var $outgoing = List.repeat(0.U64, n)
		var $skip = False
		# Prepend in reverse so traversal follows input edge order.
		for k in 0..<edges.len() {
			e = edges.get(edges.len() - 1 - k) ?? crash "dependency"
			from = ranks.get(e.from) ?? crash "missing producer"
			to = ranks.get(e.to) ?? crash "missing consumer"
			if to != from + 1 {
				$skip = $skip or (counts.get(from) ?? 0) > 1 or (counts.get(to) ?? 0) > 1
			} else if (counts.get(from) ?? 0) > 1 and (counts.get(to) ?? 0) > 1 {
				$incoming = $incoming.set(e.to, ($incoming.get(e.to) ?? 0) + 1) ?? []
				$outgoing = $outgoing.set(e.from, ($outgoing.get(e.from) ?? 0) + 1) ?? []
				for side in 0..<2.U64 {
					(v, other) = if (side == 0) (e.from, e.to) else (e.to, e.from)
					$links = $links.append({ node: other, next: $heads.get(v) ?? none })
					$heads = $heads.set(v, $links.len() - 1) ?? []
				}
			}
		}
		var $seen = List.repeat(False, n)
		var $order = List.with_capacity(n)
		for v in 0..<n {
			if !($seen.get(v) ?? False) {
				var $read = $order.len()
				$order = $order.append(v)
				$seen = $seen.set(v, True) ?? []
				while !$skip and $read < $order.len() {
					node = $order.get($read) ?? crash "missing branch node"
					$read = $read + 1
					var $at = $heads.get(node) ?? none
					while $at < none {
						link = $links.get($at) ?? crash "missing link"
						if !($seen.get(link.node) ?? False) {
							$seen = $seen.set(link.node, True) ?? []
							$order = $order.append(link.node)
						}
						$at = link.next
					}
				}
			}
		}
		{ order: $order, incoming: $incoming, outgoing: $outgoing }
	}
}

expect {
	ranks = [0, 1, 1, 2, 2, 2, 3]
	counts = [1, 2, 3, 1]
	edges = [{ from: 0, to: 1 }, { from: 0, to: 2 }, { from: 1, to: 3 }, { from: 2, to: 4 }, { from: 1, to: 5 }, { from: 3, to: 6 }, { from: 4, to: 6 }, { from: 5, to: 6 }, { from: 0, to: 6 }]
	branches = StageGroups.branches(edges, ranks, counts)
	shortcut = StageGroups.branches(edges.append({ from: 2, to: 6 }), ranks, counts)
	branches.order == [0, 1, 3, 5, 2, 4, 6] and branches.outgoing.get(1) == Ok(2) and shortcut.order == [0, 1, 2, 3, 4, 5, 6]
}
