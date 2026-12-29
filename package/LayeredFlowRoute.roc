import LayeredFlowImport
import LayeredFlowFixtures
import LayeredFlowGraph
import LayeredFlowLayers
import LayeredFlowLoops
import LayeredFlowOrder
import LayeredFlowPlace
import LayeredFlowRandom
import LayeredFlowScores
import RouteSort
import SlotSet

## Where layers go along the flow and how edges bend, as the input policy's layout
## engine routes them: each gap between layers gets as many vertical lanes
## as its edges need (ordered so lanes cross as little as possible), the gap
## is as wide as its lanes, and every edge runs out of its port, along its
## lane and into its target. Then dummies are joined back into whole edges,
## labels take their places, reversed edges turn back, and each subgraph's
## box takes the size of its contents.
LayeredFlowRoute :: {}.{

	Model : LayeredFlowGraph.Model

	nil : U64
	nil = LayeredFlowGraph.nil

	tolerance : F64
	tolerance = 0.001

	## Graph height and offset from the extent of its layers.
	layer_sizes : Model, U64 -> { model : Model, widths : List(F64) }
	layer_sizes = |m0, g| {
		graph = LayeredFlowGraph.graph(m0, g)
		var $min = F64.infinity
		var $max = 0 - F64.infinity
		var $found = False
		var $widths = []
		for layer in graph.layers {
			var $w = 0.0
			for n in layer {
				node = LayeredFlowGraph.node(m0, n)
				$w = $w.max(node.width + node.margin.left + node.margin.right)
			}
			$widths = $widths.append($w)
			if !layer.is_empty() {
				$found = True
				first = LayeredFlowGraph.node(m0, layer.first() ?? 0)
				last = LayeredFlowGraph.node(m0, layer.last() ?? 0)
				top = first.y - first.margin.top - (if (first.kind == ExternalPort) graph.spacing.ports_surrounding else 0)
				bottom = last.y + last.height + last.margin.bottom + (if (last.kind == ExternalPort) graph.spacing.ports_surrounding else 0)
				$min = $min.min(top)
				$max = $max.max(bottom)
			}
		}
		(lo, hi) = if ($found) ($min, $max) else (0, 0)
		{ model: LayeredFlowGraph.set_graph(m0, g, { ..graph, height: hi - lo, offset_y: graph.offset_y - lo }), widths: $widths }
	}

	## A node's x within its layer: by its alignment, which with no setting
	## leans towards the side its edges leave from.
	place_horizontally : Model, List(U64), F64, F64 -> Model
	place_horizontally = |m0, layer, width, xoffset| {
		var $max_left = 0.0
		var $max_right = 0.0
		for n in layer {
			node = LayeredFlowGraph.node(m0, n)
			$max_left = $max_left.max(node.margin.left)
			$max_right = $max_right.max(node.margin.right)
		}
		var $m = m0
		for n in layer {
			node = LayeredFlowGraph.node($m, n)
			m = $m
			ins_value = node.ports.count_if(|p| !LayeredFlowGraph.port(m, p).incoming.is_empty())
			outs_value = node.ports.count_if(|p| !LayeredFlowGraph.port(m, p).outgoing.is_empty())
			ratio = if (ins_value + outs_value == 0) 0.5 else outs_value.to_f64() / (ins_value + outs_value).to_f64()
			var $x = (width - node.width) * ratio
			if ratio > 0.5 {
				$x = $x - $max_right * 2 * (ratio - 0.5)
			} else if ratio < 0.5 {
				$x = $x + $max_left * 2 * (0.5 - ratio)
			}
			if $x < node.margin.left {
				$x = node.margin.left
			}
			if $x > width - node.margin.right - node.width {
				$x = width - node.margin.right - node.width
			}
			$m = LayeredFlowGraph.set_node($m, n, { ..node, x: xoffset + $x })
		}
		$m
	}

	## Absolute position of a port's anchor within its graph.
	anchor : Model, U64 -> { x : F64, y : F64 }
	anchor = |m, p| {
		port = LayeredFlowGraph.port(m, p)
		node = LayeredFlowGraph.node(m, port.node)
		{ x: node.x + port.x + port.anchor_x, y: node.y + port.y + port.anchor_y }
	}

	is_external_east_west : Model, U64 -> Bool
	is_external_east_west = |m, n| {
		node = LayeredFlowGraph.node(m, n)
		node.kind == ExternalPort and (node.ext_side == East or node.ext_side == West)
	}

	## Route every gap of a graph and place its layers along the flow.
	route : Model, U64, List(F64), LayeredFlowRandom.Random -> { model : Model, random : LayeredFlowRandom.Random }
	route = |m0, g, widths, random0| {
		graph = LayeredFlowGraph.graph(m0, g)
		spacing = graph.spacing
		layers = graph.layers
		var $m = m0
		var $random = random0
		var $x = 0.0
		var $i = 0
		var $going = True
		# Ports already in a segment, shared by every gap: each port is in one.
		var $mapped = List.repeat(False, m0.ports.len())
		while $going {
			# Gap between layer i - 1 (left) and layer i (right).
			left = if ($i == 0) None else Some($i - 1)
			right = if ($i < layers.len()) Some($i) else None
			match left {
				Some(l) => {
					$m = LayeredFlowRoute.place_horizontally($m, layers.get(l) ?? [], widths.get(l) ?? 0, $x)
					$x = $x + (widths.get(l) ?? 0)
				}
				None => {}
			}
			start = if (left == None) $x else $x + spacing.edge_node_between_layers
			left_nodes = match left {
				Some(l) => layers.get(l) ?? []
				None => []
			}
			right_nodes = match right {
				Some(r) => layers.get(r) ?? []
				None => []
			}
			r = LayeredFlowRoute.route_gap($m, left_nodes, right_nodes, start, spacing.edge_edge_between_layers, $random, $mapped)
			$m = r.model
			$mapped = r.mapped
			$random = r.random
			slots = r.slots
			m = $m
			left_external = left == None or left_nodes.all(|n| LayeredFlowRoute.is_external_east_west(m, n))
			right_external = right == None or right_nodes.all(|n| LayeredFlowRoute.is_external_east_west(m, n))
			if slots > 0 {
				var $w = (slots - 1).to_f64() * spacing.edge_edge_between_layers
				if left != None {
					$w = $w + spacing.edge_node_between_layers
				}
				if right != None {
					$w = $w + spacing.edge_node_between_layers
				}
				if $w < spacing.node_node_between_layers and !left_external and !right_external {
					$w = spacing.node_node_between_layers
				}
				$x = $x + $w
			} else if !left_external and !right_external {
				$x = $x + spacing.node_node_between_layers
			}
			if right == None {
				$going = False
			}
			$i = $i + 1
		}
		{ model: LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), width: $x }), random: $random }
	}

	Segment : {
		ports : List(U64),
		incoming : List(F64),
		outgoing : List(F64),
		start : F64,
		end : F64,
		split_partner : U64,
		split_by : U64,
	}

	Dependency : { source : U64, target : U64, weight : I64, critical : Bool, alive : Bool }

	Gap : { segs : List(Segment), deps : List(Dependency), critical_threshold : F64, conflict_threshold : F64 }

	no_segment : Segment
	no_segment = { ports: [], incoming: [], outgoing: [], start: 0, end: 0, split_partner: LayeredFlowRoute.nil, split_by: LayeredFlowRoute.nil }

	no_dep : Dependency
	no_dep = { source: 0, target: 0, weight: 0, critical: False, alive: False }

	## Collect ports in traversal order, then sort their positions once.
	## Stability keeps the first representative of equal coordinates.
	positions : List(F64) -> List(F64)
	positions = |values| {
		if values.len() < 2 or values.all(|x| x == (values.first() ?? 0)) {
			return values.take_first(1)
		}
		var $out = List.with_capacity(values.len())
		for i in RouteSort.by_value(values) {
			value = values.get(i) ?? crash "missing port position"
			if $out.is_empty() or ($out.last() ?? 0) != value {
				$out = $out.append(value)
			}
		}
		$out
	}

	with_extent : Segment -> Segment
	with_extent = |s| {
		all = s.incoming.concat(s.outgoing)
		{ ..s, start: all.fold(F64.infinity, |a, v| a.min(v)), end: all.fold(0 - F64.infinity, |a, v| a.max(v)) }
	}

	seg : Gap, U64 -> Segment
	seg = |gap, i| gap.segs.get(i) ?? LayeredFlowRoute.no_segment

	outs : Gap, U64 -> List(U64)
	outs = |gap, i| LayeredFlowRoute.upto(gap.deps.len()).keep_if(|k| LayeredFlowRoute.dep_from(gap, k, i))

	ins : Gap, U64 -> List(U64)
	ins = |gap, i| LayeredFlowRoute.upto(gap.deps.len()).keep_if(|k| LayeredFlowRoute.dep_to(gap, k, i))

	## Each segment's live dependencies out and in, as offset tables over
	## dependency indices in increasing order, so a segment's are found
	## without scanning every dependency.
	Adjacency : { out_start : List(U64), out_deps : List(U64), in_start : List(U64), in_deps : List(U64) }

	adjacency : U64, List(Dependency) -> Adjacency
	adjacency = |n, deps| {
		var $out_count = List.repeat(0, n + 1)
		var $in_count = List.repeat(0, n + 1)
		for d in deps {
			if d.alive and d.source < n and d.target < n {
				$out_count = $out_count.set(d.source + 1, ($out_count.get(d.source + 1) ?? 0) + 1) ?? []
				$in_count = $in_count.set(d.target + 1, ($in_count.get(d.target + 1) ?? 0) + 1) ?? []
			}
		}
		# Prefix sums give each segment's start.
		var $out_start = List.repeat(0, n + 1)
		var $in_start = List.repeat(0, n + 1)
		for i in 1..=n {
			$out_start = $out_start.set(i, ($out_start.get(i - 1) ?? 0) + ($out_count.get(i) ?? 0)) ?? []
			$in_start = $in_start.set(i, ($in_start.get(i - 1) ?? 0) + ($in_count.get(i) ?? 0)) ?? []
		}
		out_start = $out_start
		in_start = $in_start
		var $out_fill = out_start
		var $in_fill = in_start
		var $out_deps = List.repeat(0, out_start.last() ?? 0)
		var $in_deps = List.repeat(0, in_start.last() ?? 0)
		for k in 0..<deps.len() {
			d = deps.get(k) ?? LayeredFlowRoute.no_dep
			if d.alive and d.source < n and d.target < n {
				o = $out_fill.get(d.source) ?? 0
				$out_deps = $out_deps.set(o, k) ?? []
				$out_fill = $out_fill.set(d.source, o + 1) ?? []
				i = $in_fill.get(d.target) ?? 0
				$in_deps = $in_deps.set(i, k) ?? []
				$in_fill = $in_fill.set(d.target, i + 1) ?? []
			}
		}
		{ out_start, out_deps: $out_deps, in_start, in_deps: $in_deps }
	}

	adjacent_out : Adjacency, U64 -> List(U64)
	adjacent_out = |a, i| {
		start = a.out_start.get(i) ?? 0
		a.out_deps.sublist({ start, len: (a.out_start.get(i + 1) ?? start) - start })
	}

	adjacent_in : Adjacency, U64 -> List(U64)
	adjacent_in = |a, i| {
		start = a.in_start.get(i) ?? 0
		a.in_deps.sublist({ start, len: (a.in_start.get(i + 1) ?? start) - start })
	}

	dep_from : Gap, U64, U64 -> Bool
	dep_from = |gap, k, i| {
		d = gap.deps.get(k) ?? LayeredFlowRoute.no_dep
		d.alive and d.source == i
	}

	dep_to : Gap, U64, U64 -> Bool
	dep_to = |gap, k, i| {
		d = gap.deps.get(k) ?? LayeredFlowRoute.no_dep
		d.alive and d.target == i
	}

	add_dep : Gap, U64, U64, I64, Bool -> Gap
	add_dep = |gap, source, target, weight, critical| { ..gap, deps: gap.deps.append({ source, target, weight, critical, alive: True }) }

	straight : Segment -> Bool
	straight = |s| (s.start - s.end).abs() < LayeredFlowRoute.tolerance

	count_conflicts : Gap, List(F64), List(F64) -> I64
	count_conflicts = |gap, posis1, posis2|
		if posis1.is_empty() or posis2.is_empty() {
			0
		} else {
			var $i1 = 0
			var $i2 = 0
			var $conflicts = 0
			var $critical = False
			var $more = True
			while $more and !$critical {
				p1 = posis1.get($i1) ?? 0
				p2 = posis2.get($i2) ?? 0
				if p1 > p2 - gap.critical_threshold and p1 < p2 + gap.critical_threshold {
					$critical = True
				} else {
					if p1 > p2 - gap.conflict_threshold and p1 < p2 + gap.conflict_threshold {
						$conflicts = $conflicts + 1
					}
					if p1 <= p2 and $i1 + 1 < posis1.len() {
						$i1 = $i1 + 1
					} else if p2 <= p1 and $i2 + 1 < posis2.len() {
						$i2 = $i2 + 1
					} else {
						$more = False
					}
				}
			}
			if ($critical) -1 else $conflicts
		}

	count_crossings : List(F64), F64, F64 -> I64
	count_crossings = |posis, s, e| {
		var $n = 0
		var $going = True
		for p in posis {
			if $going {
				if p > e {
					$going = False
				} else if p >= s {
					$n = $n + 1
				}
			}
		}
		$n
	}

	## The engine's dependency between two lane segments: which must lie left
	## of the other, weighted by the conflicts and crossings it saves.
	create_dependency : Gap, U64, U64 -> (Gap, I64)
	create_dependency = |gap, i, j| {
		a = LayeredFlowRoute.seg(gap, i)
		b = LayeredFlowRoute.seg(gap, j)
		if LayeredFlowRoute.straight(a) or LayeredFlowRoute.straight(b) {
			(gap, 0)
		} else {
			c1 = LayeredFlowRoute.count_conflicts(gap, a.outgoing, b.incoming)
			c2 = LayeredFlowRoute.count_conflicts(gap, b.outgoing, a.incoming)
			if c1 == -1 or c2 == -1 {
				g1 = if (c1 == -1) LayeredFlowRoute.add_dep(gap, j, i, 1, True) else gap
				g2 = if (c2 == -1) LayeredFlowRoute.add_dep(g1, i, j, 1, True) else g1
				(g2, (if (c1 == -1) 1 else 0) + (if (c2 == -1) 1 else 0))
			} else {
				x1 = LayeredFlowRoute.count_crossings(a.outgoing, b.start, b.end) + LayeredFlowRoute.count_crossings(b.incoming, a.start, a.end)
				x2 = LayeredFlowRoute.count_crossings(b.outgoing, a.start, a.end) + LayeredFlowRoute.count_crossings(a.incoming, b.start, b.end)
				d1 = c1 + 16 * x1
				d2 = c2 + 16 * x2
				if d1 < d2 {
					(LayeredFlowRoute.add_dep(gap, i, j, d2 - d1, False), 0)
				} else if d1 > d2 {
					(LayeredFlowRoute.add_dep(gap, j, i, d1 - d2, False), 0)
				} else if d1 > 0 and d2 > 0 {
					(LayeredFlowRoute.add_dep(LayeredFlowRoute.add_dep(gap, i, j, 0, False), j, i, 0, False), 0)
				} else {
					(gap, 0)
				}
			}
		}
	}

	## Only segments whose spans overlap or come within one of the two
	## conflict thresholds can affect one another. Walk those pairs in
	## start order. Disjoint copies no longer compare every pair of lanes.
	dependencies : List(Segment), F64, F64 -> { gap : Gap, critical_count : I64 }
	dependencies = |segs, critical_threshold, conflict_threshold| {
		margin = critical_threshold.max(conflict_threshold)
		active = LayeredFlowRoute.upto(segs.len()).keep_if(|i| !LayeredFlowRoute.straight(segs.get(i) ?? crash "missing lane segment"))
		start = |i| (segs.get(i) ?? crash "missing lane segment").start
		order = RouteSort.by_value(active.map(start)).map(|k| active.get(k) ?? crash "missing active segment")
		var $gap = { segs, deps: [], critical_threshold, conflict_threshold }
		var $critical_count = 0
		for k in 0..<order.len() {
			i = order.get(k) ?? crash "missing lane index"
			end = (segs.get(i) ?? crash "missing lane segment").end
			var $next = k + 1
			while $next < order.len() {
				j = order.get($next) ?? crash "missing lane index"
				# Check both directions of the floating-point comparison used
				# by count_conflicts, including a touching endpoint.
				if start(j) > end + margin and start(j) - margin > end {
					break
				}
				(updated, count) = LayeredFlowRoute.create_dependency($gap, i.min(j), i.max(j))
				$gap = updated
				$critical_count = $critical_count + count
				$next = $next + 1
			}
		}
		# Cycle handling uses the original pair order. Two stable counting
		# passes restore it in linear time, preserving ties within a pair.
		by_second = LayeredFlowRoute.by_endpoint($gap.deps, segs.len(), |d| d.source.max(d.target))
		deps = LayeredFlowRoute.by_endpoint(by_second, segs.len(), |d| d.source.min(d.target))
		{ gap: { ..$gap, deps }, critical_count: $critical_count }
	}

	by_endpoint : List(Dependency), U64, (Dependency -> U64) -> List(Dependency)
	by_endpoint = |deps, count, key| {
		if deps.len() < 2 {
			return deps
		}
		# Every key names an existing segment. Each input fills the next
		# position in its own disjoint range of the output.
		var $next = List.repeat(0, count)
		for d in deps {
			i = key(d)
			$next = $next.set(i, ($next.get(i) ?? 0) + 1) ?? []
		}
		var $offset = 0
		for i in 0..<count {
			size = $next.get(i) ?? 0
			$next = $next.set(i, $offset) ?? []
			$offset = $offset + size
		}
		var $out = List.repeat(LayeredFlowRoute.no_dep, deps.len())
		for d in deps {
			i = key(d)
			index = $next.get(i) ?? crash "missing lane dependency range"
			$out = $out.set(index, d) ?? []
			$next = $next.set(i, index + 1) ?? []
		}
		$out
	}

	## The common case has one port on each side and no identical
	## spans. Emit dependencies directly when already in geometric order.
	ordered_fan : List(Segment), F64, F64 -> [Some(Gap), None]
	ordered_fan = |segs, critical_threshold, conflict_threshold| {
		margin = critical_threshold.max(conflict_threshold)
		var $previous = None
		var $gap = { segs, deps: List.with_capacity(segs.len()), critical_threshold, conflict_threshold }
		for i in 0..<segs.len() {
			s = segs.get(i) ?? crash "missing fan segment"
			if !LayeredFlowRoute.straight(s) {
				if s.incoming.len() != 1 or s.outgoing.len() != 1 or s.start + margin >= s.end or s.end - margin <= s.start {
					return None
				}
				rising = (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0)
				match $previous {
					None => {}
					Some(prev) => {
						if s.start < prev.start or s.end < prev.end or (s.start == prev.start and s.end == prev.end) {
							return None
						}
						if s.start > prev.end {
							if rising == prev.rising and (s.start <= prev.end + margin or s.start - margin <= prev.end) {
								return None
							}
						} else if rising == prev.rising {
							$gap = if rising {
								LayeredFlowRoute.add_dep($gap, prev.index, i, 1, False)
							} else {
								LayeredFlowRoute.add_dep($gap, i, prev.index, 1, False)
							}
						} else {
							return None
						}
					}
				}
				$previous = Some({ start: s.start, end: s.end, rising, index: i })
			}
		}
		Some($gap)
	}

	## A fan can arrive in any port order. Order its spans by start,
	## then end, retaining source order for equal spans. Straight segments
	## have no dependencies.
	fan_order : List(Segment) -> List(U64)
	fan_order = |segs| {
		at = |i| segs.get(i) ?? crash "missing lane segment"
		active = LayeredFlowRoute.upto(segs.len()).keep_if(|i| !LayeredFlowRoute.straight(at(i)))
		ordered = |ids, key| RouteSort.by_value(ids.map(key)).map(|k| ids.get(k) ?? crash "missing active segment")
		ordered(ordered(active, |i| at(i).end), |i| at(i).start)
	}

	## A span has a group of ports at each end. Only use the fan when
	## these groups lie farther apart than both conflict thresholds.
	Fan : { rising : Bool, low_end : F64, high_start : F64 }

	fan_ends : Segment, F64 -> [Some(Fan), None]
	fan_ends = |s, margin| {
		if s.incoming.is_empty() or s.outgoing.is_empty() {
			return None
		}
		f = LayeredFlowRoute.port_ends(s)
		if (f.low_end + margin >= f.high_start or f.high_start - margin <= f.low_end) None else Some(f)
	}

	port_ends : Segment -> Fan
	port_ends = |s| {
		rising = (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0)
		low_end = (if (rising) s.outgoing else s.incoming).last() ?? 0
		high_start = (if (rising) s.incoming else s.outgoing).first() ?? 0
		{ rising, low_end, high_start }
	}

	fan_dependencies : List(Segment), F64, F64 -> [Some(Gap), None]
	fan_dependencies = |segs, critical_threshold, conflict_threshold| {
		match LayeredFlowRoute.fan_runs(segs, critical_threshold, conflict_threshold) {
			Some(gap) => Some(gap)
			_ => None
		}
	}

	fan_runs : List(Segment), F64, F64 -> [Some(Gap), Mixed(List(U64)), None]
	fan_runs = |segs, critical_threshold, conflict_threshold| {
		match LayeredFlowRoute.ordered_fan(segs, critical_threshold, conflict_threshold) {
			Some(gap) => return Some(gap)
			None => {}
		}
		order = LayeredFlowRoute.fan_order(segs)
		# Beyond both thresholds there is no dependency between runs.
		# A FIFO queue preserves the order within each independent run
		# even when their original input indices interleave.
		margin = critical_threshold.max(conflict_threshold)
		at = |k| segs.get(order.get(k) ?? crash "missing lane index") ?? crash "missing lane"
		var $deps = []
		var $first = 0
		while $first < order.len() {
			var $end = at($first).end
			var $next = $first + 1
			while $next < order.len() {
				s = at($next)
				if s.start > $end + margin and s.start - margin > $end {
					break
				}
				$end = $end.max(s.end)
				$next = $next + 1
			}
			if $next > $first + 1 {
				run = order.drop_first($first).take_first($next - $first)
				result = LayeredFlowRoute.fan_run(segs, run, critical_threshold, conflict_threshold)
				match result {
					None if run.len() == order.len() => return Mixed(order)
					None => return None
					Some(gap) if run.len() == order.len() => return Some(gap)
					Some(gap) => {
						$deps = $deps.concat(gap.deps)
					}
				}
			}
			$first = $next
		}
		Some({ segs, deps: $deps, critical_threshold, conflict_threshold })
	}

	# The score tree needs a column per distinct pair of counts.
	# Switch to a record per lane before the table gets wide.
	PortGroups : { classes : List(Band), ids : List(U64), bands : List(Band) }

	add_group : PortGroups, Band -> PortGroups
	add_group = |groups, c| {
		if !groups.bands.is_empty() {
			return { ..groups, bands: groups.bands.append(c) }
		}
		var $id = 0.U64
		while $id < groups.classes.len() and groups.classes.get($id) != Ok(c) {
			$id = $id + 1
		}
		if $id >= 6 {
			bands = groups.ids.map(|i| groups.classes.get(i) ?? crash "missing port counts").append(c)
			return { classes: [], ids: [], bands }
		}
		classes = if ($id < groups.classes.len()) groups.classes else groups.classes.append(c)
		{ classes, ids: groups.ids.append($id), bands: [] }
	}

	# As long as the two ends of the fan stay apart, conflicts can
	# only arise between opposite directions at the same end. If the
	# two penalties for each pair cancel, only crossings affect the
	# result. A critical conflict still needs the full pass.
	end_penalties : Gap, List(U64), Bool -> [Some(List(Penalty)), None]
	end_penalties = |gap, order, upper| {
		groups = order.map(
			|index| {
				s = LayeredFlowRoute.seg(gap, index)
				# Both lists are nonempty and disjoint by fan_ends.
				rising = (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0)
				ports = if rising == upper {
					s.incoming
				} else {
					s.outgoing
				}
				{ index, start: ports.first() ?? crash "first port", end: ports.last() ?? crash "last port" }
			},
		)
		LayeredFlowRoute.penalties(gap, groups, if (upper) Upper else Lower)
	}

	Penalty : { a : U64, b : U64, delta : I64 }

	nearby_penalties : Gap, List(U64), List(U64) -> [Some(List(Penalty)), None]
	nearby_penalties = |gap, low, high| {
		match LayeredFlowRoute.end_penalties(gap, low, False) {
			None => None
			Some(a) => match LayeredFlowRoute.end_penalties(gap, high, True) {
				None => None
				Some(b) => Some(a.concat(b))
			}
		}
	}

	# Store the difference from the two-order prediction in both
	# directions. A change smaller than one crossing (16) can only
	# break a tie. Check larger ones for deleted or reversed edges.
	with_penalties : Gap, List(U64), List(U64), List(Penalty), LayeredFlowRandom.Random -> [Some({ gap : Gap, random : LayeredFlowRandom.Random }), None]
	with_penalties = |gap, order, ranks, pairs, seed| {
		n = order.len()
		var $indices = List.repeat(n, gap.segs.len())
		var $bands = List.with_capacity(n)
		for i in 0..<n {
			k = order.get(i) ?? crash "missing lane"
			$indices = $indices.set(k, i) ?? []
			s = LayeredFlowRoute.seg(gap, k)
			# Allow both crossing counts, the conflict change and
			# the full range of score bounds for every lane.
			if s.incoming.len().max(s.outgoing.len()) > I64.highest.to_u64_wrap() // 256 // n {
				return None
			}
			c = LayeredFlowRoute.signed_ports(s, (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0))
			$bands = $bands.append({ low: 16 * c.low, high: 16 * c.high })
		}
		bands = $bands
		var $reversed = False
		rank = |i| ranks.get(i) ?? i
		var $heads = List.repeat(0.U64, n)
		var $links = List.with_capacity(2 * pairs.len())
		var $limit = 0.I64
		for pair in pairs {
			$limit = $limit.max(pair.delta.abs())
			a = $indices.get(pair.a) ?? crash "missing first lane"
			b = $indices.get(pair.b) ?? crash "missing second lane"
			if pair.delta.abs() >= 16 and !$reversed {
				c = bands.get(a) ?? crash "first band"
				d = bands.get(b) ?? crash "second band"
				w = LayeredFlowScores.pair_weight(c, d, a < b, rank(a) < rank(b))
				$reversed = (w > 0 and w + pair.delta <= 0) or (w < 0 and w + pair.delta >= 0)
			}
			# Offsets are one-based. A zero ends the incident list.
			$links = $links.append({ other: b, delta: pair.delta, next: $heads.get(a) ?? crash "first head" })
			$heads = $heads.set(a, $links.len()) ?? []
			$links = $links.append({ other: a, delta: 0 - pair.delta, next: $heads.get(b) ?? crash "second head" })
			$heads = $heads.set(b, $links.len()) ?? []
		}
		changes = { heads: $heads, links: $links, limit: $limit, reversed: $reversed }
		# If a dependency disappeared, the search must be able to
		# split a range even when the two orders agree.
		ends = if ($reversed and ranks.is_empty()) LayeredFlowRoute.upto(n) else ranks
		# Store exact extrema by signed count for a small number
		# of bands. Searching mixed ranges can otherwise split
		# repeatedly when the far ends are shuffled.
		solved = if !$reversed and !ends.is_empty() {
			groups = bands.fold({ classes: [], ids: List.with_capacity(n), bands: [] }, LayeredFlowRoute.add_group)
			if groups.bands.is_empty() {
				var $base = 1.U64
				var $inverse = List.repeat(0.U64, n)
				for i in 0..<n {
					$inverse = $inverse.set(rank(i), i) ?? []
				}
				while $base < n {
					$base = $base * 2
				}
				data = { order, classes: groups.classes, ids: groups.ids, base: $base, ends: $inverse, ranks: ends }
				LayeredFlowScores.rank_lanes(data, seed, $limit, [], changes)
			} else LayeredFlowScores.varied(order, bands, ends, changes, seed)
		} else LayeredFlowScores.varied(order, bands, ends, changes, seed)
		match solved {
			None => None
			Some(done) => Some({ gap: LayeredFlowRoute.lane_chain(gap.segs, done.lanes, gap.critical_threshold, gap.conflict_threshold), random: done.random })
		}
	}

	# Handle the common acyclic fan first. A mixed-size fan can
	# have real cycles, so its compressed pass must return the
	# exact next random state as well as the lane order.
	lane_dependencies : List(Segment), F64, F64, LayeredFlowRandom.Random -> [Some({ gap : Gap, random : LayeredFlowRandom.Random }), None]
	lane_dependencies = |segs, critical, conflict, seed| {
		order = match LayeredFlowRoute.fan_runs(segs, critical, conflict) {
			Some(gap) => return Some({ gap, random: seed })
			Mixed(sorted) => sorted
			None => return None
		}
		n = order.len()
		if n < 2 {
			return None
		}
		margin = critical.max(conflict)
		at = |i| segs.get(i) ?? crash "missing mixed lane"
		nested = at(order.first() ?? crash "missing first mixed lane").end > at(order.last() ?? crash "missing last mixed lane").end
		var $groups = { classes: [], ids: List.with_capacity(n), bands: [] }
		separated = |x, y| x + margin < y and x < y - margin
		var $last_low = 0 - F64.infinity
		var $last_high = 0 - F64.infinity
		var $first_high = F64.infinity
		var $near_low = False
		var $near_high = False
		var $low_total = 0.I64
		var $ports = 0.U64
		for i in order {
			s = at(i)
			f = match LayeredFlowRoute.fan_ends(s, margin) {
				None => return LayeredFlowRoute.shuffled_lanes(segs, order, critical, conflict, seed)
				Some(pair) => pair
			}
			(before, after) = if nested {
				(s.end, $first_high)
			} else {
				($last_high, f.high_start)
			}
			if before >= after or $last_low >= s.start {
				return LayeredFlowRoute.shuffled_lanes(segs, order, critical, conflict, seed)
			}
			$near_low = $near_low or !separated($last_low, s.start)
			$near_high = $near_high or !separated(before, after)
			$last_low = f.low_end
			$last_high = s.end
			$first_high = $first_high.min(f.high_start)
			if !nested {
				# All crossing counts have a common factor 16. Work in
				# ports. For i < j the net weight from i to j is
				# high(i) + low(j). These are the two groups inside
				# the opposite span, with sign set by port direction.
				group = LayeredFlowRoute.signed_ports(s, f.rising)
				$groups = LayeredFlowRoute.add_group($groups, group)
				$low_total = $low_total + group.low
				$ports = $ports + s.incoming.len() + s.outgoing.len()
			}
		}
		if !separated($last_low, $first_high) {
			return LayeredFlowRoute.shuffled_lanes(segs, order, critical, conflict, seed)
		}
		if $near_low or $near_high {
			gap = { segs, deps: [], critical_threshold: critical, conflict_threshold: conflict }
			low = if ($near_low) order else []
			high = if ($near_high) (if (nested) order.rev() else order) else []
			match LayeredFlowRoute.nearby_penalties(gap, low, high) {
				None => return None
				Some(pairs) if !pairs.is_empty() => return LayeredFlowRoute.with_penalties(gap, order, if (nested) LayeredFlowRoute.upto(n).rev() else [], pairs, seed)
				Some(_) => {}
			}
		}
		if nested {
			# Each inner segment j compares its own incoming count
			# against its outgoing count for every earlier segment.
			# Put it before all previous entries in both orders, after
			# them in both, or on opposite sides for a tie. The two
			# orders now have the same dominance relation as the full
			# pass. Reuse its sink queue for incomparable pairs.
			var $left = []
			var $right = []
			for i in order {
				s = at(i)
				k = ($left.len() + $right.len() + 1).to_f64()
				if s.incoming.len() > s.outgoing.len() {
					$left = $left.append({ index: i, start: 0 - k, end: k })
				} else {
					$right = $right.append({
						index: i,
						start: k,
						end: if s.incoming.len() == s.outgoing.len() {
							k
						} else {
							0 - k
						},
					})
				}
			}
			lanes = LayeredFlowRoute.irregular_lanes($left.rev().concat($right), [])
			return Some({ gap: LayeredFlowRoute.lane_chain(segs, lanes, critical, conflict), random: seed })
		}
		# Leave room for the factor of 16, sums of all incident
		# weights, and the unpropagated shifts in the score tree.
		if $ports > I64.highest.to_u64_wrap() // 64 // n {
			return None
		}
		# Every pair has either a positive edge or a zero edge in
		# both directions. After cycle removal, every pair therefore
		# follows the mark order. Consecutive edges suffice for number.
		groups = $groups
		solved = if groups.bands.is_empty() {
			LayeredFlowRoute.mixed_order(order, groups.classes, groups.ids, $low_total, seed)
		} else {
			LayeredFlowScores.varied(order, groups.bands, [], LayeredFlowScores.no_changes, seed)
		}
		match solved {
			None => None
			Some(done) => Some({ gap: LayeredFlowRoute.lane_chain(segs, done.lanes, critical, conflict), random: done.random })
		}
	}

	Band : LayeredFlowScores.Band

	signed_ports : Segment, Bool -> Band
	signed_ports = |s, rising| {
		a = s.incoming.len().to_i64_wrap()
		b = s.outgoing.len().to_i64_wrap()
		if rising {
			{ high: a, low: b }
		} else {
			{ high: 0 - b, low: 0 - a }
		}
	}

	# Recheck both ends when port groups overlap or their orders
	# differ. Keep the largest end seen in each sweep so a small
	# nested group cannot hide an earlier overlap.
	shuffled_lanes : List(Segment), List(U64), F64, F64, LayeredFlowRandom.Random -> [Some({ gap : Gap, random : LayeredFlowRandom.Random }), None]
	shuffled_lanes = |segs, order, critical, conflict, seed| {
		n = order.len()
		at = |i| segs.get(order.get(i) ?? crash "missing segment index") ?? crash "missing segment"
		margin = critical.max(conflict)
		separated = |x, y| x + margin < y and x < y - margin
		var $groups = { classes: [], ids: List.with_capacity(n), bands: [] }
		var $low = 0 - F64.infinity
		var $near_low = False
		var $near_high = False
		var $overlap = False
		var $max_ports = 0.U64
		var $highs = List.with_capacity(n)
		for k in 0..<n {
			s = at(k)
			if s.incoming.is_empty() or s.outgoing.is_empty() {
				return None
			}
			f = LayeredFlowRoute.port_ends(s)
			$overlap = $overlap or $low >= s.start
			$near_low = $near_low or !separated($low, s.start)
			$low = $low.max(f.low_end)
			$highs = $highs.append(f.high_start)
			$max_ports = $max_ports.max(s.incoming.len()).max(s.outgoing.len())
			c = LayeredFlowRoute.signed_ports(s, f.rising)
			$groups = LayeredFlowRoute.add_group($groups, c)
		}
		# Reserve space for all signed sums, bounds and indices.
		if $max_ports > I64.highest.to_u64_wrap() // 64 // n {
			return None
		}
		# Check both port orders. Interleaved groups need exact
		# corrections even when the two ends overlap in the middle.
		ends = RouteSort.by_value($highs)
		var $ranks = List.repeat(0.U64, n)
		var $last = $low
		for y in 0..<n {
			k = ends.get(y) ?? crash "end order"
			high = $highs.get(k) ?? crash "first upper port"
			$overlap = $overlap or $last >= high or (y == 0 and !separated($last, high))
			$near_high = $near_high or !separated($last, high)
			$ranks = $ranks.set(k, y) ?? []
			$last = $last.max(at(k).end)
		}
		if $overlap {
			gap = { segs, deps: [], critical_threshold: critical, conflict_threshold: conflict }
			match LayeredFlowRoute.interleaved_pairs(gap, order, ends, $ranks) {
				None => return None
				Some(pairs) => return LayeredFlowRoute.with_penalties(gap, order, $ranks, pairs, seed)
			}
		}
		if $near_low or $near_high {
			gap = { segs, deps: [], critical_threshold: critical, conflict_threshold: conflict }
			low = if ($near_low) order else []
			high = if ($near_high) (ends.map(|k| order.get(k) ?? crash "upper port index")) else []
			match LayeredFlowRoute.nearby_penalties(gap, low, high) {
				None => return None
				Some(pairs) if !pairs.is_empty() => return LayeredFlowRoute.with_penalties(gap, order, $ranks, pairs, seed)
				Some(_) => {}
			}
		}
		groups = $groups
		solved = if groups.bands.is_empty() {
			var $base = 1.U64
			while $base < n {
				$base = $base * 2
			}
			data = { order, ends, ranks: $ranks, classes: groups.classes, ids: groups.ids, base: $base }
			LayeredFlowScores.resolve(data, seed)
		} else {
			LayeredFlowScores.varied(order, groups.bands, $ranks, LayeredFlowScores.no_changes, seed)
		}
		match solved {
			None => None
			Some(done) => Some({ gap: LayeredFlowRoute.lane_chain(segs, done.lanes, critical, conflict), random: done.random })
		}
	}

	# The two port orders predict each dependency exactly unless
	# two groups touch or come close. Scan forward at each end,
	# then compare the lower groups with the upper ones. Charge
	# each pair only at its first encounter. Stop at the port
	# budget on dense inputs.
	interleaved_pairs : Gap, List(U64), List(U64), List(U64) -> [Some(List(Penalty)), None]
	interleaved_pairs = |gap, order, ends, ranks| {
		n = order.len()
		at = |i| LayeredFlowRoute.seg(gap, order.get(i) ?? crash "missing lane")
		margin = gap.critical_threshold.max(gap.conflict_threshold)
		# The implicit scorer needs a dependency for every pair.
		# At a common point, the later start lies inside the
		# earlier span. Touching endpoints count as crossings.
		last_start = at(n - 1).start
		var $budget = 0.U64
		groups = order.map(
			|k| {
				s = LayeredFlowRoute.seg(gap, k)
				f = LayeredFlowRoute.port_ends(s)
				{ low_end: f.low_end, high_start: f.high_start, band: LayeredFlowRoute.signed_ports(s, f.rising) }
			},
		)
		group = |i| groups.get(i) ?? crash "missing lane group"
		for k in order {
			s = LayeredFlowRoute.seg(gap, k)
			if s.end < last_start {
				return None
			}
			$budget = $budget + 8 * (s.incoming.len() + s.outgoing.len())
		}
		var $pairs = []
		apart = |x, y| x < y and x + margin <= y and x <= y - margin
		rank = |i| ranks.get(i) ?? crash "missing end rank"
		index = |k| ends.get(k) ?? crash "missing end"
		for pass in [Lower, Upper, Middle] {
			for k in 0..<n {
				i = if (pass == Upper) index(k) else k
				a = at(i)
				left = group(i)
				end = if (pass == Upper) a.end else left.low_end
				first = if (pass == Middle) 0 else k + 1
				for l in first..<n {
					j = if (pass == Lower) l else index(l)
					b = at(j)
					right = group(j)
					if apart(end, if (pass == Lower) b.start else right.high_start) {
						break
					}
					cost = a.incoming.len() + a.outgoing.len() + b.incoming.len() + b.outgoing.len()
					if cost > $budget {
						return None
					}
					$budget = $budget - cost
					new_low = pass == Lower or apart(group(i.min(j)).low_end, at(i.max(j)).start)
					new_high = pass != Middle or (if (rank(i) < rank(j)) apart(a.end, right.high_start) else apart(b.end, left.high_start))
					if new_low and new_high {
						c1 = LayeredFlowRoute.count_conflicts(gap, a.outgoing, b.incoming)
						c2 = LayeredFlowRoute.count_conflicts(gap, b.outgoing, a.incoming)
						if c1 < 0 or c2 < 0 {
							return None
						}
						x1 = LayeredFlowRoute.count_crossings(a.outgoing, b.start, b.end) + LayeredFlowRoute.count_crossings(b.incoming, a.start, a.end)
						x2 = LayeredFlowRoute.count_crossings(b.outgoing, a.start, a.end) + LayeredFlowRoute.count_crossings(a.incoming, b.start, b.end)
						w = LayeredFlowScores.pair_weight(left.band, right.band, i < j, rank(i) < rank(j))
						delta = c2 - c1 + 16 * (x2 - x1 - w)
						if delta != 0 {
							if $pairs.len() >= 4 * n {
								return None
							}
							$pairs = $pairs.append({ a: order.get(i) ?? crash "missing first", b: order.get(j) ?? crash "missing second", delta })
						}
					}
				}
			}
		}
		Some($pairs)
	}

	Score : { best : I64, count : U64, shift : I64 }

	combine_scores : Score, Score, I64 -> Score
	combine_scores = |a, b, shift| {
		best = a.best.max(b.best)
		count = (if (a.best == best) a.count else 0) + (if (b.best == best) b.count else 0)
		{ best: if (count > 0) best + shift else I64.lowest, count, shift }
	}

	# Start scoring only if the positive dependencies contain a cycle.
	# Each leaf belongs to one class. The other slots on its row stay
	# empty. Rows 1 to base - 1 summarize their two child rows.
	score_tree : List(Band), List(U64), List([Pending, Queued, Gone]), U64, U64, I64 -> List(Score)
	score_tree = |classes, ids, state, base, remaining, total| {
		width = classes.len()
		empty = LayeredFlowRoute.no_score
		var $tree = List.repeat(empty, base * 2 * width)
		var $before = 0.I64
		var $after = total
		var $seen = 0.I64
		for k in 0..<ids.len() {
			if state.get(k) != Ok(Gone) {
				id = ids.get(k) ?? crash "missing score class"
				c = classes.get(id) ?? crash "missing score counts"
				$after = $after - c.low
				best = $after + (remaining.to_i64_wrap() - $seen - 1) * c.high - $before - $seen * c.low
				$tree = $tree.set((base + k) * width + id, { best, count: 1, shift: 0 }) ?? []
				$before = $before + c.high
				$seen = $seen + 1
			}
		}
		for k in 1..<base {
			i = (base - k) * width
			for id in 0..<width {
				a = $tree.get(2 * i + id) ?? empty
				b = $tree.get(2 * i + width + id) ?? empty
				$tree = $tree.set(i + id, LayeredFlowRoute.combine_scores(a, b, 0)) ?? []
			}
		}
		$tree
	}

	no_score : Score
	no_score = { best: I64.lowest, count: 0, shift: 0 }

	# Within a class, each position to the left contributes the
	# same signed weight, as does each position to the right.
	# Zero weights do not count in either direction. Queued
	# entries remain live until removed, even if later isolated.
	queue_for : U64, Band, List(Band), List({ first : U64, last : U64 }) -> [Sink, Source, Wait]
	queue_for = |k, c, classes, ends| {
		width = classes.len()
		band = |i| classes.get(i) ?? crash "missing lane class"
		var $has_in = False
		var $has_out = False
		for j in 0..<width {
			other = ends.get(j) ?? crash "missing other class"
			if other.first < other.last {
				if other.first < k {
					diff = band(j).high + c.low
					$has_in = $has_in or diff > 0
					$has_out = $has_out or diff < 0
				}
				if other.last > k + 1 {
					diff = c.high + band(j).low
					$has_in = $has_in or diff < 0
					$has_out = $has_out or diff > 0
				}
			}
		}

		if !$has_out {
			Sink
		} else if !$has_in {
			Source
		} else {
			Wait
		}
	}

	# The two children share the parent's shift. Descend by
	# rank among equal maxima without propagating that shift.
	choose_lane : List(Score), U64, U64, List(U64), U64, LayeredFlowRandom.Random -> [Some({ position : U64, budget : U64, random : LayeredFlowRandom.Random }), None]
	choose_lane = |tree, base, width, order, budget, seed| {
		var $budget = budget
		empty = LayeredFlowRoute.no_score
		index = |i| order.get(i) ?? crash "missing lane in order"
		var $max_score = I64.lowest
		for id in 0..<width {
			$max_score = $max_score.max((tree.get(width + id) ?? empty).best)
		}
		var $winners = []
		for id in 0..<width {
			root = tree.get(width + id) ?? empty
			if root.best == $max_score {
				if root.count > $budget {
					return None
				}
				$budget = $budget - root.count
				for rank in 0..<root.count {
					var $at = 1.U64
					var $r = rank
					while $at < base {
						left = tree.get(2 * $at * width + id) ?? empty
						right = tree.get((2 * $at + 1) * width + id) ?? empty
						left_count = if left.best >= right.best {
							left.count
						} else {
							0
						}
						$at = $at * 2
						if $r >= left_count {
							$r = $r - left_count
							$at = $at + 1
						}
					}
					$winners = $winners.append($at - base)
				}
			}
		}
		winners = $winners
		(next, pick) = LayeredFlowRandom.next_int(seed, winners.len())

		candidate = |j| winners.get(j) ?? crash "missing best score"
		best = if winners.len() == 1 {
			candidate(0)
		} else {
			sorted = RouteSort.by(winners.len(), |a, b| index(candidate(a)) > index(candidate(b)))
			candidate(sorted.get(pick) ?? crash "missing choice")
		}
		Some({ position: best, budget: $budget, random: next })
	}

	# One range maximum per port-count class. A removal changes
	# every earlier score of a class by the same value, and every
	# later score by another value. Store shifts on entire sibling
	# subtrees. The acyclic case costs linear time. The first
	# cycle activates the tree, with logarithmic cost per removal.
	mixed_order : List(U64), List(Band), List(U64), I64, LayeredFlowRandom.Random -> [Some({ lanes : List(U64), random : LayeredFlowRandom.Random }), None]
	mixed_order = |order, classes, ids, total, seed| {
		n = order.len()
		width = classes.len()
		index = |i| order.get(i) ?? crash "missing lane in order"
		band = |i| classes.get(i) ?? crash "missing lane class"
		part = |i| ids.get(i) ?? crash "missing class index"
		var $base = 1.U64
		while $base < n {
			$base = $base * 2
		}
		base = $base
		empty = LayeredFlowRoute.no_score
		var $tree = []
		var $remaining_low = total
		# Rising spans form one strict chain and falling spans
		# another. This leaves at most two new entries per queue.
		# As in detect_cycles, release them in original input order.
		enqueue = |queue, first, k| {
			if queue.len() > first and index(queue.last() ?? n) > index(k) {
				old = queue.last() ?? n
				queue.drop_last(1).append(k).append(old)
			} else {
				queue.append(k)
			}
		}
		# Each class has two cursors that move only inwards. Across
		# the run each cursor examines each position at most once.
		var $ends = List.repeat({ first: n, last: n }, width)
		for k in 0..<n {
			id = part(k)
			old = $ends.get(id) ?? crash "missing class ends"
			$ends = $ends.set(id, { first: old.first.min(k), last: k + 1 }) ?? []
		}
		var $random = seed
		var $state = List.repeat(Pending, n)
		var $sinks = []
		var $sources = []
		var $sink_head = 0.U64
		var $source_head = 0.U64
		var $budget = 4 * n
		for step in 0..<n {
			# Members of one class form a strict chain. Only the
			# first and last active members can enter a queue.
			first_sink = $sinks.len()
			first_source = $sources.len()
			for id in 0..<width {
				root = $ends.get(id) ?? crash "missing live ends"
				if root.first < root.last {
					c = band(id)
					for side in 0..<2 {
						k = if (side == 0) root.first else root.last - 1
						if $state.get(k) == Ok(Pending) {
							match LayeredFlowRoute.queue_for(k, c, classes, $ends) {
								Wait => {}
								Sink => {
									$state = $state.set(k, Queued) ?? []
									$sinks = enqueue($sinks, first_sink, k)
								}
								Source => {
									$state = $state.set(k, Queued) ?? []
									$sources = enqueue($sources, first_source, k)
								}
							}
						}
					}
				}
			}
			i = if $sink_head < $sinks.len() {
				$sink_head = $sink_head + 1
				$sinks.get($sink_head - 1) ?? crash "missing sink"
			} else if $source_head < $sources.len() {
				$source_head = $source_head + 1
				$sources.get($source_head - 1) ?? crash "missing source"
			} else {
				# detect_cycles visits tied maximum scores in reverse
				# input order. Bound the total number of tied entries
				# enumerated across all choices before falling back.
				if $tree.is_empty() {
					$tree = LayeredFlowRoute.score_tree(classes, ids, $state, base, n - step, $remaining_low)
				}
				pick = match LayeredFlowRoute.choose_lane($tree, base, width, order, $budget, $random) {
					Some(choice) => choice
					None => return None
				}
				$random = pick.random
				$budget = pick.budget
				best = pick.position
				$sources = $sources.append(best)
				$source_head = $source_head + 1
				best
			}
			group = part(i)
			removed = band(group)
			$remaining_low = $remaining_low - removed.low
			$state = $state.set(i, Gone) ?? []
			bounds = $ends.get(group) ?? crash "missing removed class"
			var $lo = bounds.first
			var $hi = bounds.last
			while $lo < $hi and (part($lo) != group or $state.get($lo) == Ok(Gone)) {
				$lo = $lo + 1
			}
			while $lo < $hi and (part($hi - 1) != group or $state.get($hi - 1) == Ok(Gone)) {
				$hi = $hi - 1
			}
			$ends = $ends.set(group, { first: $lo, last: $hi }) ?? []
			if !$tree.is_empty() {
				var $at = base + i
				$tree = $tree.set($at * width + part(i), empty) ?? []
				while $at > 1 {
					parent = $at // 2
					for id in 0..<width {
						c = band(id)
						left = 2 * parent * width + id
						right = left + width
						(slot, delta) = if $at % 2 == 0 {
							(right, removed.high + c.low)
						} else {
							(left, 0 - c.high - removed.low)
						}
						other = $tree.get(slot) ?? empty
						if other.count > 0 {
							$tree = $tree.set(slot, { ..other, best: other.best + delta, shift: other.shift + delta }) ?? []
						}
						pos = parent * width + id
						a = $tree.get(left) ?? empty
						b = $tree.get(right) ?? empty
						old = $tree.get(pos) ?? empty
						$tree = $tree.set(pos, LayeredFlowRoute.combine_scores(a, b, old.shift)) ?? []
					}
					$at = parent
				}
			}
		}
		Some({ lanes: $sources.concat($sinks.rev()).map(index), random: $random })
	}

	fan_run : List(Segment), List(U64), F64, F64 -> [Some(Gap), None]
	fan_run = |segs, run, critical_threshold, conflict_threshold| {
		match LayeredFlowRoute.grouped_fan(segs, run, critical_threshold, conflict_threshold) {
			Some(gap) => return Some(gap)
			None => {}
		}
		match LayeredFlowRoute.overlapping_fan(segs, run, critical_threshold, conflict_threshold) {
			Some(gap) => return Some(gap)
			None => {}
		}
		match LayeredFlowRoute.irregular_fan(segs, run, critical_threshold, conflict_threshold) {
			Some(gap) => Some(gap)
			None => LayeredFlowRoute.advancing_fan(segs, run, critical_threshold, conflict_threshold)
		}
	}

	## Two chains advance together. A rising lane points to the next
	## rising lane, a falling one to the previous falling lane. Across
	## chains, overlapping pairs tie except where ports lie close enough
	## to incur unequal penalties. Keep the last opposing neighbour that
	## must leave the sink queue before each lane can join it.
	advancing_fan : List(Segment), List(U64), F64, F64 -> [Some(Gap), None]
	advancing_fan = |segs, order, critical_threshold, conflict_threshold| {
		n = order.len()
		if n < 2 {
			return None
		}
		margin = critical_threshold.max(conflict_threshold)
		index = |k| order.get(k) ?? crash "missing advancing lane"
		at = |k| segs.get(index(k)) ?? crash "missing segment"
		size = at(0).incoming.len()
		var $up = []
		var $down = []
		var $ends = List.with_capacity(n)
		for k in 0..<n {
			s = at(k)
			if s.incoming.len() != size or s.outgoing.len() != size {
				return None
			}
			f = match LayeredFlowRoute.fan_ends(s, margin) {
				Some(ends) => ends
				None => return None
			}
			match $ends.last() {
				Ok(prev) if prev.low_end >= s.start or at(k - 1).end >= f.high_start => return None
				_ => {}
			}
			# Same-direction neighbours must overlap. Even critical
			# conflicts between them point along the chain.
			previous = if f.rising {
				$up.last()
			} else {
				$down.last()
			}
			match previous {
				Ok(i) if at(i).end < s.start => return None
				_ => {}
			}
			if f.rising {
				$up = $up.append(k)
			} else {
				$down = $down.append(k)
			}
			$ends = $ends.append(f)
		}
		if $up.is_empty() or $down.is_empty() {
			return None
		}
		ends = $ends
		fan = |k| ends.get(k) ?? crash "missing fan ends"
		# With several ports, the inner groups must lie entirely in
		# the opposite span. Then both directions cost size crossings.
		if size > 1 and fan(n - 1).low_end > fan(0).high_start {
			return None
		}
		gap = { segs, deps: [], critical_threshold, conflict_threshold }
		up = $up
		down = $down
		initial = LayeredFlowRoute.conflict_waits(up, down, at, fan, critical_threshold, margin)
		waits = if size == 1 {
			initial
		} else {
			LayeredFlowRoute.adjust_waits(gap, order, ends, initial)
		}
		match LayeredFlowRoute.opposed_order(order, up, down, waits) {
			None => None
			Some(lanes) => {
				if at(n - 1).start <= at(0).end {
					Some(LayeredFlowRoute.lane_chain(segs, lanes.map(index), critical_threshold, conflict_threshold))
				} else {
					Some(LayeredFlowRoute.partial_dependencies(gap, order, up, down, lanes))
				}
			}
		}
	}

	# Two moving windows find all pairs where just one end conflicts.
	# A third gives the mandatory order even when both ends conflict.
	# Reflect falling lanes so the final sink in either window always
	# has the greatest position. Keep count_conflicts' operand order.
	conflict_waits : List(U64), List(U64), (U64 -> Segment), (U64 -> Fan), F64, F64 -> List(U64)
	conflict_waits = |up, down, at, fan, critical, margin| {
		n = up.len() + down.len()
		var $waits = List.repeat(n, n)
		for rising in [True, False] {
			chain = if (rising) up else down.rev()
			other = if (rising) down else up.rev()
			opp = |j| other.get(j) ?? crash "missing opposing lane"
			low = |k| if (rising) at(k).start else 0 - at(k).end
			low_end = |k| if (rising) fan(k).low_end else 0 - fan(k).high_start
			high_start = |k| if (rising) fan(k).high_start else 0 - fan(k).low_end
			high = |k| if (rising) at(k).end else 0 - at(k).start
			var $against_first = 0
			var $against_limit = 0
			var $for_first = 0
			var $for_limit = 0
			var $must_first = 0
			var $must_limit = 0
			for i in chain {
				while $against_first < other.len() and low_end(opp($against_first)) + margin <= low(i) {
					$against_first = $against_first + 1
				}
				while $against_limit < other.len() and low(opp($against_limit)) - margin < low_end(i) {
					$against_limit = $against_limit + 1
				}
				while $for_first < other.len() and high(opp($for_first)) <= high_start(i) - margin {
					$for_first = $for_first + 1
				}
				while $for_limit < other.len() and high_start(opp($for_limit)) < high(i) + margin {
					$for_limit = $for_limit + 1
				}
				while $must_first < other.len() and high(opp($must_first)) <= high_start(i) - critical {
					$must_first = $must_first + 1
				}
				while $must_limit < other.len() and high_start(opp($must_limit)) < high(i) + critical {
					$must_limit = $must_limit + 1
				}
				# Ignore the final tied stretch, then include critical
				# arcs. Two opposing critical arcs block both chains.
				end = if $for_limit <= $against_limit {
					$for_limit.min($against_first)
				} else {
					$for_limit
				}
				ordinary = if (end > $for_first) end else 0
				required = if ($must_limit > $must_first) $must_limit else 0
				last = ordinary.max(required)
				if last > 0 {
					$waits = $waits.set(i, other.get(last - 1) ?? crash "missing conflict") ?? []
				}
			}
		}
		$waits
	}

	# A disjoint pair compares the lower group's ports with the
	# upper group's first port. Among lower groups in the conflict
	# window only the first can be partly inside. Score those pairs
	# exactly to distinguish unequal nonzero penalties. Each cursor
	# advances once per group, including for dense windows.
	adjust_waits : Gap, List(U64), List(Fan), List(U64) -> List(U64)
	adjust_waits = |gap, order, ends, waits| {
		n = order.len()
		margin = gap.conflict_threshold
		at = |k| LayeredFlowRoute.seg(gap, order.get(k) ?? crash "missing lane")
		fan = |k| ends.get(k) ?? crash "missing group"
		var $waits = waits
		for high in [False, True] {
			first_port = |i| if (high) fan(i).high_start else at(i).start
			last_port = |i| if (high) at(i).end else fan(i).low_end
			for rising in [False, True] {
				var $first = 0
				for k in 1..<n {
					if fan(k).rising == rising {
						start = first_port(k)
						near = |p| if (high == rising) p > start - margin else p + margin > start
						while $first < k and !near(last_port($first)) {
							$first = $first + 1
						}
						j = $first
						if j < k and fan(j).rising != rising and !near(first_port(j)) {
							a = at(j)
							b = at(k)
							ab = LayeredFlowRoute.count_conflicts(gap, a.outgoing, b.incoming)
							ba = LayeredFlowRoute.count_conflicts(gap, b.outgoing, a.incoming)
							if ab > 0 and ba > 0 and ab != ba {
								(source, target) = if (ab < ba) (j, k) else (k, j)
								old = $waits.get(source) ?? crash "missing source"
								later = if (fan(source).rising) target > old else target < old
								if old == n or later {
									$waits = $waits.set(source, target) ?? []
								}
							}
						}
					}
				}
			}
		}
		$waits
	}

	# Only the current end of either chain can be a sink. A deferred
	# sink goes first. Simultaneous sinks enter in input order, as in
	# detect_cycles. Sources get their own marks and never release
	# neighbours. If both chains are blocked, use full cycle scoring.
	opposed_order : List(U64), List(U64), List(U64), List(U64) -> [Some(List(U64)), None]
	opposed_order = |order, up, down, waits| {
		n = order.len()
		at = |k| order.get(k) ?? crash "missing original index"
		wait = |k| waits.get(k) ?? crash "missing wait"
		var $i = up.len()
		var $j = 0.U64
		var $queued = n
		var $sources = []
		var $sinks = List.with_capacity(n)
		for _ in 0..<n {
			a = if $i == 0 {
				n
			} else {
				up.get($i - 1) ?? crash "missing rising lane"
			}
			b = down.get($j) ?? n
			ready_a = a != n and (wait(a) == n or wait(a) < b)
			ready_b = b != n and (wait(b) == n or a == n or wait(b) > a)
			if !ready_a and !ready_b {
				return None
			}
			rising = ready_a and (!ready_b or $queued == a or ($queued == n and at(a) < at(b)))
			k = if (rising) a else b
			$queued = if ready_a and ready_b {
				if (rising) b else a
			} else {
				n
			}
			if rising {
				$i = $i - 1
			} else {
				$j = $j + 1
			}
			last = if (rising) $i == 0 else $j == down.len()
			connected = (if (rising) up.len() else down.len()) > 1 or wait(k) != n
			if last and connected and !waits.contains(k) {
				$sources = $sources.append(k)
			} else {
				$sinks = $sinks.append(k)
			}
		}
		# At most one source per chain. Any dependency targeting a
		# potential source survives in waits because that end leaves last.
		sources = if $sources.len() == 2 and at($sources.first() ?? n) > at($sources.last() ?? n) {
			$sources.rev()
		} else {
			$sources
		}
		Some(sources.concat($sinks.rev()))
	}

	# Process the cycle pass's final order. On either chain the
	# latest overlapping predecessor gives the strongest lower bound
	# on a lane. The edges of both overlap windows move monotonically.
	partial_dependencies : Gap, List(U64), List(U64), List(U64), List(U64) -> Gap
	partial_dependencies = |gap, order, up, down, lanes| {
		n = order.len()
		index = |k| order.get(k) ?? crash "missing original index"
		at = |k| LayeredFlowRoute.seg(gap, index(k))
		var $i = 0.U64
		var $j = down.len()
		var $first = 0.U64
		var $limit = up.len()
		var $depth = List.repeat(0.U64, n)
		var $result = gap
		for k in lanes {
			var $preceding = n
			var $opposite = n
			if up.get($i) == Ok(k) {
				if $i > 0 {
					$preceding = up.get($i - 1) ?? n
				}
				$i = $i + 1
				while $first < down.len() and at(down.get($first) ?? n).end < at(k).start {
					$first = $first + 1
				}
				candidate = down.get($first.max($j)) ?? n
				if candidate != n and at(candidate).start <= at(k).end {
					$opposite = candidate
				}
			} else {
				$preceding = down.get($j) ?? n
				$j = $j - 1
				while $limit > 0 and at(up.get($limit - 1) ?? n).start > at(k).end {
					$limit = $limit - 1
				}
				stop = $limit.min($i)
				if stop > 0 {
					candidate = up.get(stop - 1) ?? n
					if at(candidate).end >= at(k).start {
						$opposite = candidate
					}
				}
			}
			prior = if ($depth.get($opposite) ?? 0) > ($depth.get($preceding) ?? 0) {
				$opposite
			} else {
				$preceding
			}
			if prior != n {
				$result = LayeredFlowRoute.add_dep($result, index(prior), index(k), 1, False)
			}
			$depth = $depth.set(k, ($depth.get(prior) ?? 0) + 1) ?? []
		}
		$result
	}

	## In a run, the low and high groups both advance. When adjacent
	## spans overlap, crossing the near ends costs at least two crossings,
	## and crossing the far ends costs at most one (a shared port).
	## All other dependencies point along that same chain. Between runs,
	## disjoint spans pointing opposite ways have no conflicting ports.
	grouped_fan : List(Segment), List(U64), F64, F64 -> [Some(Gap), None]
	grouped_fan = |segs, order, critical_threshold, conflict_threshold| {
		margin = critical_threshold.max(conflict_threshold)
		index = |k| order.get(k) ?? crash "missing fan index"
		at = |k| segs.get(index(k)) ?? crash "missing fan segment"
		var $gap = { segs, deps: List.with_capacity(order.len()), critical_threshold, conflict_threshold }
		var $previous = None
		var $first = 0
		while $first < order.len() {
			a = at($first)
			left = match LayeredFlowRoute.fan_ends(a, margin) {
				None => return None
				Some(f) => f
			}
			var $next = $first + 1
			while $next < order.len() {
				b = at($next)
				if a.incoming != b.incoming or a.outgoing != b.outgoing {
					break
				}
				$next = $next + 1
			}
			var $linked = False
			if $next < order.len() {
				b = at($next)
				right = match LayeredFlowRoute.fan_ends(b, margin) {
					None => return None
					Some(f) => f
				}
				if b.start > a.end {
					if left.rising == right.rising and (b.start <= a.end + margin or b.start - margin <= a.end) {
						return None
					}
				} else {
					shared_low = a.start == b.start and left.low_end == a.start and right.low_end == b.start
					shared_high = a.end == b.end and left.high_start == a.end and right.high_start == b.end
					if left.rising != right.rising or (left.low_end >= b.start and !shared_low) or (a.end >= right.high_start and !shared_high) {
						return None
					}
					$linked = True
				}
			}
			# Identical spans have reciprocal zero-weight dependencies.
			# Cycle removal visits each tied group in input order. Sources
			# receive increasing marks, sinks decreasing marks. It drains
			# sinks first, so only a run's first group with a successor
			# is a source. Isolated groups are sinks too.
			source = if left.rising {
				$previous == None and $linked
			} else {
				$previous != None and !$linked
			}
			for offset in 0..<($next - $first) {
				i = index(
					if left.rising == source {
						$first + offset
					} else {
						$next - 1 - offset
					},
				)
				match $previous {
					None => {}
					Some(prev) => {
						$gap = if left.rising {
							LayeredFlowRoute.add_dep($gap, prev, i, 1, False)
						} else {
							LayeredFlowRoute.add_dep($gap, i, prev, 1, False)
						}
					}
				}
				$previous = Some(i)
			}
			if !$linked {
				$previous = None
			}
			$first = $next
		}
		Some($gap)
	}

	Span : { index : U64, start : F64, end : F64 }

	## Opposite directions cost one crossing each. They tie if neither
	## direction has a critical conflict and both have the same ordinary
	## conflicts. Compare whole windows of opposing spans at once. Each
	## cursor advances monotonically, even when the ends are reversed.
	## Keep the exact strict comparisons and operand order of count_conflicts.
	balanced : List(Span), List(Span), Bool, F64, Bool -> Bool
	balanced = |rising, falling, nested, threshold, critical| {
		at = |i| falling.get(i) ?? crash "missing opposing span"
		var $low_first = 0
		var $low_limit = 0
		var $high_first = 0
		var $high_limit = 0
		for r in rising {
			while $low_first < falling.len() and at($low_first).start + threshold <= r.start {
				$low_first = $low_first + 1
			}
			while $low_limit < falling.len() and at($low_limit).start - threshold < r.start {
				$low_limit = $low_limit + 1
			}
			while $high_first < falling.len() and (if (nested) at($high_first).end >= r.end + threshold else at($high_first).end <= r.end - threshold) {
				$high_first = $high_first + 1
			}
			while $high_limit < falling.len() and (if (nested) at($high_limit).end > r.end - threshold else at($high_limit).end < r.end + threshold) {
				$high_limit = $high_limit + 1
			}
			if $low_first != $high_first or $low_limit != $high_limit or (critical and $low_first != $low_limit) {
				return False
			}
		}
		True
	}

	## Every pair overlaps. Strictly nested spans tie in either direction.
	## Otherwise each direction forms a positive chain, and opposing spans
	## tie. The cycle pass keeps one edge per pair, so the order of its
	## marks alone determines the slots. Keep just one chain in that order.
	overlapping_fan : List(Segment), List(U64), F64, F64 -> [Some(Gap), None]
	overlapping_fan = |segs, order, critical_threshold, conflict_threshold| {
		if order.len() < 2 {
			return None
		}
		margin = critical_threshold.max(conflict_threshold)
		at = |i| segs.get(i) ?? crash "missing fan segment"
		first = at(order.first() ?? 0)
		last = at(order.last() ?? 0)
		if first.end < last.start {
			return None
		}
		nested = first.end > last.end
		var $rising = []
		var $falling = []
		var $start = 0 - F64.infinity
		var $end = if (nested) F64.infinity else 0 - F64.infinity
		for i in order {
			s = at(i)
			if s.incoming.len() != 1 or s.outgoing.len() != 1 or s.start + margin > s.end or s.end - margin < s.start {
				return None
			}
			if s.start <= $start or (if (nested) s.end >= $end else s.end <= $end) {
				return None
			}
			$start = s.start
			$end = s.end
			span = { index: i, start: s.start, end: s.end }
			if (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0) {
				$rising = $rising.append(span)
			} else {
				$falling = $falling.append(span)
			}
		}
		if !LayeredFlowRoute.balanced($rising, $falling, nested, critical_threshold, True) or !LayeredFlowRoute.balanced($rising, $falling, nested, conflict_threshold, False) {
			return None
		}
		lanes = if nested {
			# Zero weights make all spans sinks in input order.
			if order.len() == segs.len() {
				LayeredFlowRoute.upto(segs.len()).rev()
			} else {
				RouteSort.by_value(order.map(|i| i.to_f64())).rev().map(|k| order.get(k) ?? crash "missing nested lane")
			}
		} else {
			LayeredFlowRoute.interleave($rising.rev(), $falling)
		}
		Some(LayeredFlowRoute.lane_chain(segs, lanes, critical_threshold, conflict_threshold))
	}

	# Disjoint groups keep their crossing weights if the penalties
	# for each pair match. Charge each comparison for the ports
	# it can visit. A large group can meet many small neighbors.
	balanced_groups : Gap, List(Span), Bool -> Bool
	balanced_groups = |gap, groups, one_way| {
		match LayeredFlowRoute.penalties(gap, groups, if (one_way) Uniform else Balanced) {
			None => False
			Some(_) => True
		}
	}

	penalties : Gap, List(Span), [Uniform, Balanced, Upper, Lower] -> [Some(List(Penalty)), None]
	penalties = |gap, groups, mode| {
		one_way = mode == Uniform
		var $pairs = []
		margin = gap.critical_threshold.max(gap.conflict_threshold)
		var $budget = 0.U64
		if !one_way {
			for group in groups {
				s = LayeredFlowRoute.seg(gap, group.index)
				$budget = $budget + 8 * (s.incoming.len() + s.outgoing.len())
			}
		}
		var $k = 0
		for group in groups {
			b = LayeredFlowRoute.seg(gap, group.index)
			var $previous = $k
			while $previous > 0 {
				$previous = $previous - 1
				prev = groups.get($previous) ?? crash "missing preceding group"
				if prev.end >= group.start {
					return None
				}
				if one_way or (prev.end + margin <= group.start and group.start - margin >= prev.end) {
					break
				}
				a = LayeredFlowRoute.seg(gap, prev.index)
				cost = a.incoming.len() + a.outgoing.len() + b.incoming.len() + b.outgoing.len()
				if cost > $budget {
					return None
				}
				$budget = $budget - cost
				c1 = LayeredFlowRoute.count_conflicts(gap, a.outgoing, b.incoming)
				c2 = LayeredFlowRoute.count_conflicts(gap, b.outgoing, a.incoming)
				if c1 < 0 or c2 < 0 {
					return None
				}
				if c1 != c2 {
					if mode == Balanced {
						return None
					}
					# Charge each pair once. The lower sweep saw it
					# if the outgoing group there incurred any cost.
					a_rises = (a.incoming.first() ?? 0) > (a.outgoing.first() ?? 0)
					if mode == Lower or (if (a_rises) c1 else c2) == 0 {
						$pairs = $pairs.append({ a: prev.index, b: group.index, delta: c2 - c1 })
					}
				}
				if $pairs.len() > 4 * groups.len() {
					return None
				}
			}
			$k = $k + 1
		}
		Some($pairs)
	}

	# For overlapping spans i < j with both ends advancing, one
	# order crosses the high ports of i and low ports of j inside
	# the overlap. The reverse crosses the low ports of i and high
	# ports of j there. Bound these latter counts by using the next
	# start after i and the previous end before j.
	#
	# If any low port of i reaches j, all high ports of i do too.
	# Otherwise i still contributes its end. The same argument holds
	# for j at the other end. A common gap guarantees both inner
	# groups contribute in full. A prefix minimum checks all i < j.
	advancing_groups : List(Segment), List(U64), Bool, Bool -> Bool
	advancing_groups = |segs, order, rising, common| {
		at = |k| segs.get(order.get(k) ?? crash "missing bundle index") ?? crash "missing bundle"
		cap = if (common) I64.highest else 1
		var $least = I64.highest
		for k in 1..<order.len() {
			a = at(k - 1)
			b = at(k)
			(a_low, a_high) = if (rising) (a.outgoing, a.incoming) else (a.incoming, a.outgoing)
			(b_low, b_high) = if (rising) (b.outgoing, b.incoming) else (b.incoming, b.outgoing)
			left = a_high.len().to_i64_wrap() - LayeredFlowRoute.count_crossings(a_low, b.start, b.end)
			right = b_low.len().to_i64_wrap() - LayeredFlowRoute.count_crossings(b_high, a.start, a.end)
			$least = $least.min(left.min(cap))
			if $least + right.min(cap) <= 0 {
				return False
			}
		}
		True
	}

	## Multi-port lanes can share the same ordering as single ports.
	## With advancing spans, check for a strict chain before requiring
	## the whole run to overlap.
	bundle_fan : List(Segment), List(U64), F64, F64 -> [Some(Gap), None]
	bundle_fan = |segs, order, critical_threshold, conflict_threshold| {
		margin = critical_threshold.max(conflict_threshold)
		at = |i| segs.get(i) ?? crash "missing bundle"
		first = at(order.first() ?? return None)
		rising = (first.incoming.first() ?? 0) > (first.outgoing.first() ?? 0)
		var $low = 0 - F64.infinity
		var $high = F64.infinity
		var $previous = None
		var $one_way = True
		var $advancing = True
		var $uniform = True
		var $same_side = True
		larger_side = |s| if s.incoming.len() > s.outgoing.len() {
			Incoming
		} else if s.incoming.len() < s.outgoing.len() {
			Outgoing
		} else {
			Equal
		}
		larger = larger_side(first)
		var $lows = List.with_capacity(order.len())
		var $highs = List.with_capacity(order.len())
		for i in order {
			s = at(i)
			f = match LayeredFlowRoute.fan_ends(s, margin) {
				None => return None
				Some(ends) => ends
			}
			# For a one-way run, exclude conflicts between an
			# earlier low group and a later high group. Any remaining
			# conflicts, even critical ones, agree with the chain.
			if $low + margin >= f.high_start or f.high_start - margin <= $low {
				return None
			}
			$low = $low.max(f.low_end)
			$high = $high.min(f.high_start)
			$lows = $lows.append({ index: i, start: s.start, end: f.low_end })
			$highs = $highs.append({ index: i, start: f.high_start, end: s.end })
			$one_way = $one_way and f.rising == rising
			$uniform = $uniform and s.incoming.len() == first.incoming.len() and s.outgoing.len() == first.outgoing.len()
			$same_side = $same_side and larger_side(s) == larger
			match $previous {
				None => {}
				Some(prev) => {
					$advancing = $advancing and prev.start < s.start and prev.end < s.end and prev.end >= s.start
				}
			}
			if !$same_side and (!$one_way or !$advancing) {
				return None
			}
			$previous = Some({ start: s.start, end: s.end })
		}
		common = $low + margin < $high and $high - margin > $low
		if $one_way and $advancing {
			# Across a common gap, the more expensive order
			# crosses every port in the two inner groups. Its reverse
			# misses at least one port at each extreme. This also
			# holds when neighbouring groups overlap. Uniform counts
			# on each side or equal counts per lane give both orders
			# the same total before subtracting the misses.
			simple = common and ($uniform or ($same_side and larger == Equal))
			if !simple and !LayeredFlowRoute.advancing_groups(segs, order, rising, common) {
				return None
			}
			lanes = if rising {
				order
			} else {
				order.rev()
			}
			return Some(LayeredFlowRoute.lane_chain(segs, lanes, critical_threshold, conflict_threshold))
		}
		if !common {
			return None
		}
		# With opposite directions the crossings can involve ports
		# from different lanes. Require equal counts across all ends.
		if !$one_way and (!$uniform or larger != Equal) {
			return None
		}
		gap = { segs, deps: [], critical_threshold, conflict_threshold }
		highs = $highs
		by_high = RouteSort.by_value(highs.map(|s| s.start)).map(|k| highs.get(k) ?? crash "missing high group")
		if !LayeredFlowRoute.balanced_groups(gap, $lows, $one_way) or !LayeredFlowRoute.balanced_groups(gap, by_high, $one_way) {
			return None
		}
		if larger != Equal {
			# A nested pair crosses either all incoming or all outgoing
			# ports of its inner lane. The larger group determines the
			# order. Advancing pairs already agree with either end.
			ids = if rising == (larger == Outgoing) {
				order
			} else {
				by_high.map(|s| s.index)
			}
			lanes = if rising {
				ids
			} else {
				ids.rev()
			}
			return Some(LayeredFlowRoute.lane_chain(segs, lanes, critical_threshold, conflict_threshold))
		}
		var $up = []
		var $down = []
		for i in order {
			s = at(i)
			if (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0) {
				$up = $up.append({ index: i, start: s.start, end: 0 - s.end })
			} else {
				$down = $down.append({ index: i, start: s.start, end: s.end })
			}
		}
		Some(LayeredFlowRoute.lane_chain(segs, LayeredFlowRoute.irregular_lanes($up, $down), critical_threshold, conflict_threshold))
	}

	## For spans with a common overlap, one port on each end and no
	## opposing conflicts, the positive edges form two partial orders.
	## Each points toward spans that advance at both ends. Every other
	## pair ties. Reproduce the cycle pass's queue order without building
	## those pairs, then keep just the consecutive lanes as above.
	irregular_fan : List(Segment), List(U64), F64, F64 -> [Some(Gap), None]
	irregular_fan = |segs, order, critical_threshold, conflict_threshold| {
		margin = critical_threshold.max(conflict_threshold)
		at = |i| segs.get(i) ?? crash "missing lane segment"
		last = at(order.last() ?? return None)
		# Each opposed pair has one crossing either way. Check
		# adjacent changes of direction in both endpoint orders
		# to exclude pairs where only one direction conflicts.
		near = |a, b| a == b or b - margin < a or b < a + margin
		var $rising = []
		var $falling = []
		var $previous = None
		for i in order {
			s = at(i)
			if s.incoming.len() != 1 or s.outgoing.len() != 1 {
				return LayeredFlowRoute.bundle_fan(segs, order, critical_threshold, conflict_threshold)
			}
			if s.end < last.start or s.start + margin > s.end or s.end - margin < s.start {
				return None
			}
			rising = (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0)
			match $previous {
				Some(p) if rising != p.rising and near(p.value, s.start) => return None
				_ => {}
			}
			$previous = Some({ value: s.start, rising })
			if rising {
				$rising = $rising.append({ index: i, start: s.start, end: 0 - s.end })
			} else {
				$falling = $falling.append({ index: i, start: s.start, end: s.end })
			}
		}
		if !$rising.is_empty() and !$falling.is_empty() {
			$previous = None
			for k in RouteSort.by_value(order.map(|i| at(i).end)) {
				s = at(order.get(k) ?? crash "missing lane index")
				rising = (s.incoming.first() ?? 0) > (s.outgoing.first() ?? 0)
				match $previous {
					Some(p) if rising != p.rising and near(p.value, s.end) => return None
					_ => {}
				}
				$previous = Some({ value: s.end, rising })
			}
		}
		Some(LayeredFlowRoute.lane_chain(segs, LayeredFlowRoute.irregular_lanes($rising, $falling), critical_threshold, conflict_threshold))
	}

	# Rising ends have been negated. Reverse them so both directions
	# point towards earlier spans with lower ends.
	irregular_lanes : List(Span), List(Span) -> List(U64)
	irregular_lanes = |rising, falling| {
		LayeredFlowRoute.sink_order(LayeredFlowRoute.sink_layers(rising.rev(), True).concat(LayeredFlowRoute.sink_layers(falling, False)))
	}

	lane_chain : List(Segment), List(U64), F64, F64 -> Gap
	lane_chain = |segs, lanes, critical_threshold, conflict_threshold| {
		var $gap = { segs, deps: List.with_capacity(lanes.len()), critical_threshold, conflict_threshold }
		for k in 1..<lanes.len() {
			$gap = LayeredFlowRoute.add_dep($gap, lanes.get(k - 1) ?? crash "missing preceding lane", lanes.get(k) ?? crash "missing lane", 1, False)
		}
		$gap
	}

	## The first occupied tail at or above a position. Climb past
	## empty suffixes, then descend through the first nonempty child.
	next_tail : List(U64), U64, U64 -> [Some(U64), None]
	next_tail = |words, base, rank| {
		var $word = base + rank // 64
		var $mask = U64.highest.shl_wrap((rank % 64).to_u8_wrap())
		while True {
			bits = (words.get($word) ?? crash "missing tail word").bitwise_and($mask)
			if bits != 0 {
				var $slot = $word * 64 + bits.count_trailing_zero_bits().to_u64()
				while $word < base {
					$word = $slot + 1
					$slot = $word * 64 + (words.get($word) ?? crash "missing tail leaf").count_trailing_zero_bits().to_u64()
				}
				return Some($slot - base * 64)
			}
			if $word == 0 {
				return None
			}
			# Exclude this child. Two shifts also handle child 63,
			# whose successor can only be found farther up the tree.
			$mask = U64.highest.shl_wrap((($word - 1) % 64).to_u8_wrap()).shl_wrap(1)
			$word = ($word - 1) // 64
		}
	}

	Sink : { index : U64, rank : U64, depth : U64, rising : Bool, source : Bool }

	## In sink-first start order, a lane depends on every earlier
	## lane at a lower or equal end. Stable ranks include equal ends.
	## The depth is the longest chain to a sink. Patience sorting
	## keeps one tail per depth, keyed by end rank in a fixed slot set.
	sink_layers : List(Span), Bool -> List(Sink)
	sink_layers = |points, rising| {
		n = points.len()
		order = RouteSort.by_value(points.map(|p| p.end))
		var $ranks = List.repeat(0.U64, n)
		# Reverse equal spans within equal ends. Their ranks now
		# decrease, so none gets a positive edge to another.
		point = |k| points.get(order.get(k) ?? crash "missing end index") ?? crash "missing lane point"
		var $first = 0
		while $first < n {
			p = point($first)
			var $last = $first + 1
			while $last < n and point($last).start == p.start and point($last).end == p.end {
				$last = $last + 1
			}
			for k in $first..<$last {
				$ranks = $ranks.set(order.get(k) ?? crash "missing end index", $last - 1 - (k - $first)) ?? []
			}
			$first = $last
		}
		ranks = $ranks
		{ base, words } = SlotSet.empty(n)
		var $tails = words
		var $depths = List.repeat(0.U64, n)
		var $count = 0
		for rank in ranks {
			depth = match LayeredFlowRoute.next_tail($tails, base, rank) {
				None => {
					$count = $count + 1
					$count - 1
				}
				Some(slot) => {
					$tails = SlotSet.toggle($tails, { base, slot })
					$depths.get(slot) ?? crash "missing tail depth"
				}
			}
			$tails = SlotSet.toggle($tails, { base, slot: rank })
			$depths = $depths.set(rank, depth) ?? []
		}
		# Sources have no incoming edges. Isolated lanes are sinks.
		var $maximum = 0
		var $layers = List.with_capacity(n)
		for k in 0..<n {
			i = n - 1 - k
			rank = ranks.get(i) ?? crash "missing lane rank"
			depth = $depths.get(rank) ?? crash "missing lane depth"
			index = (points.get(i) ?? crash "missing lane point").index
			$layers = $layers.append({ index, rank, depth, rising, source: depth > 0 and rank >= $maximum })
			$maximum = $maximum.max(rank)
		}
		$layers.rev()
	}

	## FIFO drains sinks one depth at a time. In each depth ranks
	## decrease within a direction. A lane enters the queue when the
	## last of its neighbours one depth earlier leaves it. Those
	## neighbours form a sliding window. Keep its maximum queue
	## position at the front of a decreasing deque.
	sink_order : List(Sink) -> List(U64)
	sink_order = |layers| {
		at = |i| layers.get(i) ?? crash "missing sink"
		n = layers.len()
		indices = RouteSort.by_value(layers.map(|s| s.index.to_f64()))
		sources = indices.keep_if(|i| at(i).source).map(|i| at(i).index)
		order = RouteSort.by_value(layers.map(|s| s.depth.to_f64()))
		by_input = RouteSort.by_value(indices.map(|i| at(i).depth.to_f64())).map(|k| indices.get(k) ?? crash "missing input lane")
		var $sinks = List.with_capacity(n)
		# Both orders are permutations of 0..<n. Every lane enters
		# the deque at most once, while processing the next depth.
		# Slot zero releases the initial sinks. Each queued sink
		# then gets a fresh slot for its newly exposed neighbours.
		var $priority = List.repeat(0.U64, n)
		var $heads = List.repeat(n, n + 1)
		var $links = List.repeat(n, n)
		var $slot = 0
		var $queue = List.repeat({ rank: 0.U64, rising: False, priority: 0.U64 }, n)
		var $previous = 0
		var $first = 0
		while $first < order.len() {
			var $next = $first
			var $parent = $previous
			var $head = 0
			var $tail = 0
			depth = at(order.get($first) ?? crash "missing first sink").depth
			while $next < order.len() {
				i = order.get($next) ?? crash "missing sink position"
				s = at(i)
				if s.depth != depth {
					break
				}
				$next = $next + 1
				if !s.source {
					while $parent < $first {
						j = order.get($parent) ?? crash "missing parent position"
						if j >= i {
							break
						}
						$parent = $parent + 1
						if at(j).rising == s.rising {
							priority = $priority.get(j) ?? crash "missing sink priority"
							while $head < $tail and ($queue.get($tail - 1) ?? crash "empty deque").priority < priority {
								$tail = $tail - 1
							}
							$queue = $queue.set($tail, { rank: at(j).rank, rising: s.rising, priority }) ?? []
							$tail = $tail + 1
						}
					}
					while $head < $tail {
						p = $queue.get($head) ?? crash "missing parent"
						if p.rising == s.rising and p.rank < s.rank {
							break
						}
						$head = $head + 1
					}
					release = if s.depth == 0 {
						0
					} else {
						# Positive depth guarantees a neighbour one depth
						# earlier, by the longest-chain definition.
						($queue.get($head) ?? crash "missing releasing sink").priority
					}
					$priority = $priority.set(i, release) ?? []
				}
			}
			# Prepending in reverse input order preserves ties when
			# several neighbours enter the queue at the same time.
			for k in 0..<($next - $first) {
				i = by_input.get($next - 1 - k) ?? crash "missing sink in input order"
				if !at(i).source {
					release = $priority.get(i) ?? crash "missing release"
					$links = $links.set(i, $heads.get(release) ?? crash "missing release slot") ?? []
					$heads = $heads.set(release, i) ?? []
				}
			}
			limit = $sinks.len() + 1
			while $slot < limit {
				var $i = $heads.get($slot) ?? crash "missing sink slot"
				while $i < n {
					$priority = $priority.set($i, $sinks.len() + 1) ?? []
					$sinks = $sinks.append(at($i).index)
					$i = $links.get($i) ?? crash "missing sink link"
				}
				$slot = $slot + 1
			}
			$previous = $first
			$first = $next
		}
		sources.concat($sinks.rev())
	}

	## The two chains are in sink-first order. The cycle pass drains
	## sinks in a queue, alternating chains until one runs out. A chain
	## of two or more has a source, processed separately in input order.
	interleave : List(Span), List(Span) -> List(U64)
	interleave = |a, b| {
		var $sources = []
		var $sinks = List.with_capacity(a.len() + b.len())
		first = |chain| match chain.first() {
			Ok(s) => s.index
			Err(_) => LayeredFlowRoute.nil
		}
		chains = if (first(a) < first(b)) [a, b] else [b, a]
		for k in 0..<a.len().max(b.len()) {
			for chain in chains {
				match chain.get(k) {
					Ok(s) if k > 0 and k + 1 == chain.len() => {
						$sources = $sources.append(s.index)
					}
					Ok(s) => {
						$sinks = $sinks.append(s.index)
					}
					Err(_) => {}
				}
			}
		}
		sources = if (($sources.first() ?? 0) > ($sources.last() ?? 0)) $sources.rev() else $sources
		sources.concat($sinks.rev())
	}

	## The lanes of one gap: returns how many lanes it needs.
	route_gap : Model, List(U64), List(U64), F64, F64, LayeredFlowRandom.Random, List(Bool) -> { model : Model, slots : U64, random : LayeredFlowRandom.Random, mapped : List(Bool) }
	route_gap = |m0, left_nodes, right_nodes, start_pos, edge_spacing, random0, mapped0| {
		# Hyperedge segments: each output port with the ports it connects.
		var $mapped = mapped0
		var $segments = []
		sources = left_nodes.fold([], |acc, n| acc.concat(LayeredFlowGraph.node(m0, n).ports.keep_if(|p| LayeredFlowGraph.port(m0, p).side == East and !LayeredFlowGraph.port(m0, p).outgoing.is_empty())))
		back_ports = right_nodes.fold([], |acc, n| acc.concat(LayeredFlowGraph.node(m0, n).ports.keep_if(|p| LayeredFlowGraph.port(m0, p).side == West and !LayeredFlowGraph.port(m0, p).outgoing.is_empty())))
		for p in sources.concat(back_ports) {
			if !($mapped.get(p) ?? True) {
				var $s = LayeredFlowRoute.no_segment
				var $todo = [p]
				while !$todo.is_empty() {
					q = $todo.last() ?? p
					$todo = $todo.drop_last(1)
					if !($mapped.get(q) ?? True) {
						$mapped = $mapped.set(q, True) ?? []
						port = LayeredFlowGraph.port(m0, q)
						pos = LayeredFlowRoute.anchor(m0, q).y
						$s = if port.side == East {
							{ ..$s, ports: $s.ports.append(q), incoming: $s.incoming.append(pos) }
						} else {
							{ ..$s, ports: $s.ports.append(q), outgoing: $s.outgoing.append(pos) }
						}
						# Connected ports, depth first in edge order.
						others = port.incoming.map(|e| LayeredFlowGraph.edge(m0, e).source).concat(port.outgoing.map(|e| LayeredFlowGraph.edge(m0, e).target))
						$todo = $todo.concat(others.rev())
					}
				}
				$segments = $segments.append(LayeredFlowRoute.with_extent({ ..$s, incoming: LayeredFlowRoute.positions($s.incoming), outgoing: LayeredFlowRoute.positions($s.outgoing) }))
			}
		}
		segments0 = $segments
		min_diff = |values| {
			sorted = LayeredFlowRoute.positions(values)
			var $best = 1.7976931348623157e308.F64
			for i in 1..<sorted.len() {
				$best = $best.min((sorted.get(i) ?? 0) - (sorted.get(i - 1) ?? 0))
			}
			$best
		}
		critical_threshold = 0.2 * min_diff(segments0.fold([], |a, s| a.concat(s.incoming))).min(min_diff(segments0.fold([], |a, s| a.concat(s.outgoing))))
		var $random = random0
		initial = match LayeredFlowRoute.lane_dependencies(segments0, critical_threshold, 0.5 * edge_spacing, random0) {
			Some(fan) => {
				$random = fan.random
				{ gap: fan.gap, critical_count: 0 }
			}
			None => LayeredFlowRoute.dependencies(segments0, critical_threshold, 0.5 * edge_spacing)
		}
		var $gap = initial.gap
		if initial.critical_count >= 2 {
			(r1, cycle_deps) = LayeredFlowRoute.detect_cycles($gap, True, $random)
			$random = r1
			$gap = LayeredFlowRoute.split_segments($gap, cycle_deps)
		}
		(r2, to_fix) = LayeredFlowRoute.detect_cycles($gap, False, $random)
		$random = r2
		# Cycle detection returned indices into this fixed dependency table.
		for k in to_fix {
			d = $gap.deps.get(k) ?? LayeredFlowRoute.no_dep
			$gap = { ..$gap, deps: if (d.weight == 0) $gap.deps.set(k, { ..d, alive: False }) ?? [] else $gap.deps.set(k, { ..d, source: d.target, target: d.source }) ?? [] }
		}
		gap = $gap
		slots = LayeredFlowRoute.number(gap.segs, gap.deps.keep_if(|d| d.alive))
		var $rank_count = -1.I64
		var $m = m0
		for i in 0..<gap.segs.len() {
			s = LayeredFlowRoute.seg(gap, i)
			if !LayeredFlowRoute.straight(s) {
				slot = slots.get(i) ?? 0
				$rank_count = $rank_count.max(slot)
				# A split partner draws no bends of its own.
				dummy = s.split_partner != LayeredFlowRoute.nil and s.split_by == LayeredFlowRoute.nil
				if !dummy {
					x = start_pos + slot.to_f64() * edge_spacing
					for p in s.ports {
						source_y = LayeredFlowRoute.anchor($m, p).y
						for e in LayeredFlowGraph.port($m, p).outgoing {
							if !LayeredFlowGraph.is_self_loop($m, e) {
								target_y = LayeredFlowRoute.anchor($m, LayeredFlowGraph.edge($m, e).target).y
								if (source_y - target_y).abs() > LayeredFlowRoute.tolerance {
									edge = LayeredFlowGraph.edge($m, e)
									bends = if s.split_partner != LayeredFlowRoute.nil {
										partner = LayeredFlowRoute.seg(gap, s.split_partner)
										split_y = partner.incoming.first() ?? source_y
										partner_x = start_pos + (slots.get(s.split_partner) ?? 0).to_f64() * edge_spacing
										[{ x, y: source_y }, { x, y: split_y }, { x: partner_x, y: split_y }, { x: partner_x, y: target_y }]
									} else {
										[{ x, y: source_y }, { x, y: target_y }]
									}
									$m = LayeredFlowGraph.set_edge($m, e, { ..edge, bends: edge.bends.concat(bends) })
								}
							}
						}
					}
				}
			}
		}
		{ model: $m, slots: ($rank_count + 1).max(0).to_u64_wrap(), random: $random, mapped: $mapped }
	}

	## Split segments in critical cycles, as the engine's segment splitter
	## does: each where a gap between port positions leaves room, the
	## shorter segments first.
	split_segments : Gap, List(U64) -> Gap
	split_segments = |gap0, cycle_deps| {
		if cycle_deps.is_empty() {
			gap0
		} else {
			threshold = gap0.critical_threshold
			coords = LayeredFlowGraph.sort_by(gap0.segs.fold([], |a, s| a.concat(s.incoming).concat(s.outgoing)), |a, b| if (a < b) -1 else if (a > b) 1 else 0)
			var $free = []
			for i in 1..<coords.len() {
				a = coords.get(i - 1) ?? 0
				b = coords.get(i) ?? 0
				if b - a >= 2 * threshold {
					$free = $free.append({ start: a + threshold, end: b - threshold })
				}
			}
			var $gap = gap0
			var $to_split = []
			for k in cycle_deps {
				d = $gap.deps.get(k) ?? LayeredFlowRoute.no_dep
				if !$to_split.contains(d.source) and !$to_split.contains(d.target) {
					src = LayeredFlowRoute.seg($gap, d.source)
					tgt = LayeredFlowRoute.seg($gap, d.target)
					hyper = |s| s.incoming.len() + s.outgoing.len() > 2
					(split, causing) = if (hyper(src) and !hyper(tgt)) (d.target, d.source) else (d.source, d.target)
					$to_split = $to_split.append(split)
					s = LayeredFlowRoute.seg($gap, split)
					segs = $gap.segs
					$gap = { ..$gap, segs: [] }
					$gap = { ..$gap, segs: segs.set(split, { ..s, split_by: causing }) ?? [] }
				}
			}
			gap = $gap
			ordered = LayeredFlowGraph.sort_by(
				$to_split,
				|a, b| {
					la = LayeredFlowRoute.seg(gap, a)
					lb = LayeredFlowRoute.seg(gap, b)
					da = la.end - la.start
					db = lb.end - lb.start
					if (da < db) -1 else if (da > db) 1 else 0
				},
			)
			for i in ordered {
				s = LayeredFlowRoute.seg($gap, i)
				# Free areas the segment spans.
				var $first = -1
				var $last = -1
				var $stop = False
				for k in 0..<$free.len() {
					if !$stop {
						area = $free.get(k) ?? { start: 0, end: 0 }
						if area.start > s.end {
							$stop = True
						} else if area.end >= s.start {
							if $first < 0 {
								$first = k.to_i64_wrap()
							}
							$last = k.to_i64_wrap()
						}
					}
				}
				var $position = (s.start + s.end) / 2
				if $first >= 0 {
					best = LayeredFlowRoute.best_area($gap, i, $free, $first.to_u64_wrap(), $last.to_u64_wrap())
					area = $free.get(best) ?? { start: 0, end: 0 }
					$position = (area.start + area.end) / 2
					# Use the area: keep what lies a threshold away from its centre.
					centre = (area.start + area.end) / 2
					var $replacement = []
					if (area.end - area.start) / 2 >= threshold {
						if area.start <= centre - threshold {
							$replacement = $replacement.append({ start: area.start, end: centre - threshold })
						}
						if centre + threshold <= area.end {
							$replacement = $replacement.append({ start: centre + threshold, end: area.end })
						}
					}
					$free = $free.take_first(best).concat($replacement).concat($free.drop_first(best + 1))
				}
				# Split: the segment keeps its start; a partner takes its end.
				partner_index = $gap.segs.len()
				partner = LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, split_partner: i, outgoing: s.outgoing, incoming: [$position] })
				shortened = LayeredFlowRoute.with_extent({ ..s, outgoing: [$position], split_partner: partner_index })
				segs = $gap.segs
				$gap = { ..$gap, segs: [] }
				$gap = { ..$gap, segs: (segs.set(i, shortened) ?? []).append(partner) }
				# The split segment loses its dependencies.
				$gap = { ..$gap, deps: $gap.deps.map(|d| if (d.alive and (d.source == i or d.target == i)) { ..d, alive: False } else d) }
				causing = shortened.split_by
				$gap = LayeredFlowRoute.add_dep($gap, i, causing, 1, True)
				$gap = LayeredFlowRoute.add_dep($gap, causing, partner_index, 1, True)
				for other in 0..<$gap.segs.len() {
					if other != causing and other != i and other != partner_index {
						(g1, _) = LayeredFlowRoute.create_dependency($gap, other, i)
						(g2, _) = LayeredFlowRoute.create_dependency(g1, other, partner_index)
						$gap = g2
					}
				}
			}
			$gap
		}
	}

	## The free area to split a segment in: fewest crossings, then fewest
	## dependencies, then the largest.
	best_area : Gap, U64, List({ start : F64, end : F64 }), U64, U64 -> U64
	best_area = |gap, i, free, from, to|
		if from >= to {
			from
		} else {
			s = LayeredFlowRoute.seg(gap, i)
			causing = LayeredFlowRoute.seg(gap, s.split_by)
			others = LayeredFlowRoute.ins(gap, i).map(|k| (gap.deps.get(k) ?? LayeredFlowRoute.no_dep).source).concat(LayeredFlowRoute.outs(gap, i).map(|k| (gap.deps.get(k) ?? LayeredFlowRoute.no_dep).target))
			single = |left, right| LayeredFlowRoute.count_crossings(left.outgoing, right.start, right.end) + LayeredFlowRoute.count_crossings(right.incoming, left.start, left.end)
			rate = |area| {
				centre = (area.start + area.end) / 2
				first_part = LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: s.incoming, outgoing: [centre] })
				second_part = LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [centre], outgoing: s.outgoing })
				var $deps = 0
				var $crossings = 0
				for o in others {
					other = LayeredFlowRoute.seg(gap, o)
					for part in [first_part, second_part] {
						a = single(part, other)
						b = single(other, part)
						if a == b {
							if a > 0 {
								$deps = $deps + 2
								$crossings = $crossings + a
							}
						} else {
							$deps = $deps + 1
							$crossings = $crossings + a.min(b)
						}
					}
				}
				{ deps: $deps + 2, crossings: $crossings + single(first_part, causing) + single(causing, second_part) }
			}
			var $best = from
			var $best_rating = rate(free.get(from) ?? { start: 0, end: 0 })
			for k in (from + 1)..=to {
				area = free.get(k) ?? { start: 0, end: 0 }
				r = rate(area)
				best_now = free.get($best) ?? { start: 0, end: 0 }
				best_area_size = best_now.end - best_now.start
				better = r.crossings < $best_rating.crossings or (r.crossings == $best_rating.crossings and (r.deps < $best_rating.deps or (r.deps == $best_rating.deps and area.end - area.start > best_area_size)))
				if better {
					$best = k
					$best_rating = r
				}
			}
			$best
		}

	## The dependencies to turn around (or drop) to make the lane order acyclic,
	## found by the engine's greedy linear ordering. With `critical_only`, only
	## critical dependencies count.
	detect_cycles : Gap, Bool, LayeredFlowRandom.Random -> (LayeredFlowRandom.Random, List(U64))
	detect_cycles = |gap, critical_only, random0| {
		n = gap.segs.len()
		dep = |k| gap.deps.get(k) ?? LayeredFlowRoute.no_dep
		counts = |k| critical_only == False or dep(k).critical
		adj = LayeredFlowRoute.adjacency(n, gap.deps)
		outs_of = |i| LayeredFlowRoute.adjacent_out(adj, i)
		ins_of = |i| LayeredFlowRoute.adjacent_in(adj, i)
		var $mark = List.repeat(0, n).map_with_index(|_, i| -1 - i.to_i64_wrap())
		crit_in0 = List.repeat(0, n).map_with_index(|_, i| ins_of(i).fold(0, |a, k| if (dep(k).critical) a + dep(k).weight else a))
		crit_out0 = List.repeat(0, n).map_with_index(|_, i| outs_of(i).fold(0, |a, k| if (dep(k).critical) a + dep(k).weight else a))
		in_w0 = if (critical_only) crit_in0 else List.repeat(0, n).map_with_index(|_, i| ins_of(i).fold(0, |a, k| a + dep(k).weight))
		out_w0 = if (critical_only) crit_out0 else List.repeat(0, n).map_with_index(|_, i| outs_of(i).fold(0, |a, k| a + dep(k).weight))
		var $sources = []
		var $sinks = []
		for i in 0..<n {
			if (out_w0.get(i) ?? 0) == 0 {
				$sinks = $sinks.append(i)
			} else if (in_w0.get(i) ?? 0) == 0 {
				$sources = $sources.append(i)
			}
		}
		var $unprocessed = List.repeat(True, n)
		var $remaining = n
		mark_base = n.to_i64_wrap()
		var $next_sink = mark_base - 1
		var $next_source = mark_base + 1
		var $random = random0
		# The adjacency tables include only live dependencies whose ends
		# are in 0..<n. All queues and state arrays use those same indices.
		update = |state, node| {
			var $st = state
			for k in outs_of(node) {
				d = dep(k)
				if counts(k) {
					t = d.target
					if ($st.mark.get(t) ?? 0) < 0 and d.weight > 0 {
						iw = ($st.in_w.get(t) ?? 0) - d.weight
						$st = { ..$st, in_w: $st.in_w.set(t, iw) ?? [] }
						if d.critical {
							$st = { ..$st, crit_in: $st.crit_in.set(t, ($st.crit_in.get(t) ?? 0) - d.weight) ?? [] }
						}
						if iw <= 0 and ($st.out_w.get(t) ?? 0) > 0 {
							$st = { ..$st, sources: $st.sources.append(t) }
						}
					}
				}
			}
			for k in ins_of(node) {
				d = dep(k)
				if counts(k) {
					s = d.source
					if ($st.mark.get(s) ?? 0) < 0 and d.weight > 0 {
						ow = ($st.out_w.get(s) ?? 0) - d.weight
						$st = { ..$st, out_w: $st.out_w.set(s, ow) ?? [] }
						if d.critical {
							$st = { ..$st, crit_out: $st.crit_out.set(s, ($st.crit_out.get(s) ?? 0) - d.weight) ?? [] }
						}
						if ow <= 0 and ($st.in_w.get(s) ?? 0) > 0 {
							$st = { ..$st, sinks: $st.sinks.append(s) }
						}
					}
				}
			}
			$st
		}
		var $state = { mark: $mark, in_w: in_w0, out_w: out_w0, crit_in: crit_in0, crit_out: crit_out0, sources: $sources, sinks: $sinks }
		var $guard = 0
		while $remaining > 0 and $guard <= 4 * n + 4 {
			while !$state.sinks.is_empty() {
				s = $state.sinks.first() ?? 0
				$state = { ..$state, sinks: $state.sinks.drop_first(1) }
				if $unprocessed.get(s) ?? False {
					$unprocessed = $unprocessed.set(s, False) ?? []
					$remaining = $remaining - 1
				}
				$state = { ..$state, mark: $state.mark.set(s, $next_sink) ?? [] }
				$next_sink = $next_sink - 1
				$state = update($state, s)
			}
			while !$state.sources.is_empty() {
				s = $state.sources.first() ?? 0
				$state = { ..$state, sources: $state.sources.drop_first(1) }
				if $unprocessed.get(s) ?? False {
					$unprocessed = $unprocessed.set(s, False) ?? []
					$remaining = $remaining - 1
				}
				$state = { ..$state, mark: $state.mark.set(s, $next_source) ?? [] }
				$next_source = $next_source + 1
				$state = update($state, s)
			}
			# Each unprocessed mark is still -1-index. Visiting the indices
			# backwards keeps the same tie order without sorting them again.
			if $remaining == 0 {
				break
			}
			var $max_flow = -2147483648
			var $max_segments = []
			var $stop = False
			for i in 0..<n {
				c = n - 1 - i
				if !$stop and ($unprocessed.get(c) ?? False) {
					if !critical_only and ($state.crit_out.get(c) ?? 0) > 0 and ($state.crit_in.get(c) ?? 0) <= 0 {
						$max_segments = [c]
						$stop = True
					} else {
						flow = ($state.out_w.get(c) ?? 0) - ($state.in_w.get(c) ?? 0)
						if flow >= $max_flow {
							if flow > $max_flow {
								$max_segments = []
								$max_flow = flow
							}
							$max_segments = $max_segments.append(c)
						}
					}
				}
			}
			if !$max_segments.is_empty() {
				(r, pick) = LayeredFlowRandom.next_int($random, $max_segments.len())
				$random = r
				node = $max_segments.get(pick) ?? 0
				if $unprocessed.get(node) ?? False {
					$unprocessed = $unprocessed.set(node, False) ?? []
					$remaining = $remaining - 1
				}
				$state = { ..$state, mark: $state.mark.set(node, $next_source) ?? [] }
				$next_source = $next_source + 1
				$state = update($state, node)
			}
			$guard = $guard + 1
		}
		shift_base = n.to_i64_wrap() + 1
		marks = $state.mark.map(|mk| if (mk < mark_base) mk + shift_base else mk)
		var $result = []
		for i in 0..<n {
			for k in outs_of(i) {
				d = dep(k)
				if counts(k) and (marks.get(i) ?? 0) > (marks.get(d.target) ?? 0) {
					$result = $result.append(k)
				}
			}
		}
		($random, $result)
	}

	upto : U64 -> List(U64)
	upto = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## Hierarchical port dummies move to the graph's border, and the edges to
	## them run straight out at their ports' height.
	external_ports : Model, U64 -> Model
	external_ports = |m0, g| {
		graph = LayeredFlowGraph.graph(m0, g)
		layers = graph.layers
		var $m = m0
		ends = if (layers.len() > 1) [0, layers.len() - 1] else if (layers.len() == 1) [0] else []
		for l in ends {
			for n in layers.get(l) ?? [] {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == ExternalPort {
					x = match node.ext_side {
						East => graph.width + graph.padding.right - graph.offset_x
						West => 0 - graph.offset_x - graph.padding.left
						_ => node.x
					}
					$m = LayeredFlowGraph.set_node($m, n, { ..node, x })
				}
			}
		}
		for l in ends {
			for n in layers.get(l) ?? [] {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == ExternalPort and (node.ext_side == East or node.ext_side == West) {
					for e in LayeredFlowGraph.connected($m, n) {
						edge = LayeredFlowGraph.edge($m, e)
						if !edge.bends.is_empty() {
							var $bends = edge.bends
							if LayeredFlowGraph.port($m, edge.source).node == n {
								first = $bends.first() ?? { x: 0, y: 0 }
								$bends = $bends.set(0, { ..first, y: LayeredFlowRoute.anchor($m, edge.source).y }) ?? []
							}
							if LayeredFlowGraph.port($m, edge.target).node == n {
								last = $bends.last() ?? { x: 0, y: 0 }
								$bends = $bends.set($bends.len() - 1, { ..last, y: LayeredFlowRoute.anchor($m, edge.target).y }) ?? []
							}
							$m = LayeredFlowGraph.set_edge($m, e, { ..edge, bends: $bends })
						}
					}
				}
			}
		}
		$m
	}

	## Join an edge that runs through a dummy back into one edge.
	join_at : Model, U64, Bool -> Model
	join_at = |m0, dummy, add_bend| {
		node = LayeredFlowGraph.node(m0, dummy)
		input = node.ports.find_first(|p| LayeredFlowGraph.port(m0, p).side == West) ?? LayeredFlowRoute.nil
		output = node.ports.find_first(|p| LayeredFlowGraph.port(m0, p).side == East) ?? LayeredFlowRoute.nil
		bend = LayeredFlowRoute.anchor(m0, node.ports.first() ?? input)
		var $m = m0
		var $count = LayeredFlowGraph.port(m0, input).incoming.len()
		while $count > 0 {
			$count = $count - 1
			surviving = LayeredFlowGraph.port($m, input).incoming.first() ?? LayeredFlowRoute.nil
			dropped = LayeredFlowGraph.port($m, output).outgoing.first() ?? LayeredFlowRoute.nil
			if surviving != LayeredFlowRoute.nil and dropped != LayeredFlowRoute.nil {
				dropped_edge = LayeredFlowGraph.edge($m, dropped)
				target = dropped_edge.target
				target_port = LayeredFlowGraph.port($m, target)
				index = target_port.incoming.find_first_index(|x| x == dropped) ?? target_port.incoming.len()
				# The surviving edge takes the dropped edge's place at the target.
				m1 = LayeredFlowGraph.set_target($m, surviving, LayeredFlowRoute.nil)
				m2 = LayeredFlowGraph.set_target(LayeredFlowGraph.set_source(m1, dropped, LayeredFlowRoute.nil), dropped, LayeredFlowRoute.nil)
				tp = LayeredFlowGraph.port(m2, target)
				inserted = tp.incoming.take_first(index).append(surviving).concat(tp.incoming.drop_first(index))
				m3 = LayeredFlowGraph.set_port(m2, target, { ..tp, incoming: inserted })
				se = LayeredFlowGraph.edge(m3, surviving)
				bends = (if (add_bend) se.bends.append(bend) else se.bends).concat(dropped_edge.bends)
				$m = LayeredFlowGraph.set_edge(m3, surviving, { ..se, target, bends, labels: se.labels.concat(dropped_edge.labels) })
			}
		}
		$m
	}

	## Long-edge dummies go, leaving a bend at each.
	join_long_edges : Model, U64 -> Model
	join_long_edges = |m0, g| {
		var $m = m0
		# Only the top level asks for bend points where long edges join.
		unnecessary = LayeredFlowGraph.graph(m0, g).parent == LayeredFlowGraph.nil
		layers = LayeredFlowGraph.graph(m0, g).layers
		var $new_layers = []
		for layer in layers {
			for n in layer {
				if LayeredFlowGraph.node($m, n).kind == LongEdge {
					$m = LayeredFlowRoute.join_at($m, n, unnecessary)
				}
			}
			m = $m
			$new_layers = $new_layers.append(layer.keep_if(|n| LayeredFlowGraph.node(m, n).kind != LongEdge))
		}
		LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), layers: $new_layers })
	}

	## Labels take their dummies' places; the dummies go.
	place_labels : Model, U64, Bool, Bool -> Model
	place_labels = |m0, g, vertical, up| {
		var $m = m0
		spacing = LayeredFlowGraph.graph(m0, g).spacing
		layers = LayeredFlowGraph.graph(m0, g).layers
		var $new_layers = []
		for layer in layers {
			for n in layer {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == Label {
					# The edge the dummy was made from.
					origin_edge = LayeredFlowGraph.incoming($m, n).first() ?? LayeredFlowRoute.nil
					labels = if (up) node.labels.rev() else node.labels
					var $x = node.x
					var $y = node.y
					var $placed = []
					for label in labels {
						if vertical {
							$placed = $placed.append({ x: $x, y: $y + (node.height - label.height) / 2, label })
							$x = $x + label.width + spacing.label_label
						} else {
							$placed = $placed.append({ x: node.x + (node.width - label.width) / 2, y: $y, label })
							$y = $y + label.height + spacing.label_label
						}
					}
					first = $placed.first() ?? { x: node.x, y: node.y, label: { width: 0, height: 0, edge: 0 } }
					if origin_edge != LayeredFlowRoute.nil {
						oe = LayeredFlowGraph.edge($m, origin_edge)
						$m = LayeredFlowGraph.set_edge($m, origin_edge, { ..oe, labels: oe.labels.concat(node.labels), label_x: first.x + first.label.width / 2, label_y: first.y + first.label.height / 2 })
					}
					$m = LayeredFlowRoute.join_at($m, n, False)
				}
			}
			m = $m
			$new_layers = $new_layers.append(layer.keep_if(|n| LayeredFlowGraph.node(m, n).kind != Label))
		}
		LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), layers: $new_layers })
	}

	## Edges turned around for layering turn back.
	restore_reversed : Model, U64 -> Model
	restore_reversed = |m0, g| {
		var $m = m0
		for layer in LayeredFlowGraph.graph(m0, g).layers {
			for n in layer {
				for p in LayeredFlowGraph.node($m, n).ports {
					for e in LayeredFlowGraph.port($m, p).outgoing {
						if LayeredFlowGraph.edge($m, e).reversed {
							$m = LayeredFlowGraph.reverse($m, e)
						}
					}
				}
			}
		}
		$m
	}

	## The graph's size with its padding, at least its minimum; for a
	## subgraph, its box takes that size and its border ports their places.
	resize : Model, U64 -> Model
	resize = |m0, g| {
		graph = LayeredFlowGraph.graph(m0, g)
		actual_w = graph.width + graph.padding.left + graph.padding.right
		actual_h = graph.height + graph.padding.top + graph.padding.bottom
		is_group = graph.parent != LayeredFlowRoute.nil
		min_w = if (is_group) (if (graph.min_width <= 0) 20 else graph.min_width) else 0
		min_h = if (is_group) (if (graph.min_height <= 0) 20 else graph.min_height) else 0
		new_w = actual_w.max(min_w)
		new_h = actual_h.max(min_h)
		nodes = graph.layers.fold([], |acc, l| acc.concat(l))
		var $m = m0
		# Content stays at the top left; east ports follow a wider box.
		if graph.external_ports and new_w > actual_w {
			for n in nodes {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == ExternalPort and node.ext_side == East {
					$m = LayeredFlowGraph.set_node($m, n, { ..node, x: node.x + new_w - actual_w })
				}
			}
		}
		g1 = LayeredFlowGraph.graph($m, g)
		$m = LayeredFlowGraph.set_graph($m, g, { ..g1, width: new_w - g1.padding.left - g1.padding.right, height: new_h - g1.padding.top - g1.padding.bottom, nodes })
		if !is_group {
			$m
		} else {
			g2 = LayeredFlowGraph.graph($m, g)
			for n in nodes {
				node = LayeredFlowGraph.node($m, n)
				match node.origin {
					PortDummy(p) if node.kind == ExternalPort => {
						port = LayeredFlowGraph.port($m, p)
						cy = node.y + node.height / 2 + g2.padding.top + g2.offset_y
						(px, py, dx) = match node.ext_side {
							East => (g2.width + g2.padding.left + g2.padding.right + node.border_offset, cy - port.height / 2, g2.width + g2.padding.right + node.border_offset - g2.offset_x)
							West => (0 - port.width - node.border_offset, cy - port.height / 2, 0 - (g2.padding.left + node.border_offset + g2.offset_x))
							_ => (port.x, port.y, node.x)
						}
						$m = LayeredFlowGraph.set_port($m, p, { ..port, x: px, y: py, side: node.ext_side })
						$m = LayeredFlowGraph.set_node($m, n, { ..LayeredFlowGraph.node($m, n), x: dx })
					}
					_ => {}
				}
			}
			parent = LayeredFlowGraph.node($m, g2.parent)
			if g2.external_ports {
				$m = LayeredFlowGraph.set_node($m, g2.parent, { ..parent, width: new_w, height: new_h, port_constraints: FixedPos })
				$m
			} else {
				# Ports of a box with no edges inside follow it as it grows; the
				# parent's port placement places them afterwards.
				$m = LayeredFlowGraph.set_node($m, g2.parent, { ..parent, width: new_w, height: new_h })
				$m
			}
		}
	}

	## Every step after node placement, for one graph.
	finish : Model, U64, Bool, Bool, LayeredFlowRandom.Random -> { model : Model, random : LayeredFlowRandom.Random }
	finish = |m0, g, vertical, up, random| {
		sized = LayeredFlowRoute.layer_sizes(m0, g)
		routed = LayeredFlowRoute.route(sized.model, g, sized.widths, random)
		m1 = if (LayeredFlowGraph.graph(routed.model, g).external_ports) LayeredFlowRoute.external_ports(routed.model, g) else routed.model
		m2 = LayeredFlowLoops.restore_edges(LayeredFlowRoute.join_long_edges(m1, g), g, vertical)
		m3 = LayeredFlowRoute.place_labels(m2, g, vertical, up)
		m4 = LayeredFlowRoute.restore_reversed(m3, g)
		{ model: LayeredFlowRoute.resize(m4, g), random: routed.random }
	}

	## Lanes by longest path over the dependencies; segments that only end in
	## the gap's right layer are pulled to the last lane.
	number : List(Segment), List(Dependency) -> List(I64)
	number = |segments, deps| {
		n = segments.len()
		adj = LayeredFlowRoute.adjacency(n, deps.map(|d| { ..d, alive: True }))
		outs_of = |i| LayeredFlowRoute.adjacent_out(adj, i).map(|k| deps.get(k) ?? LayeredFlowRoute.no_dep)
		ins_of = |i| LayeredFlowRoute.adjacent_in(adj, i).map(|k| deps.get(k) ?? LayeredFlowRoute.no_dep)
		# As above, adjacency excludes dependencies outside these arrays.
		var $slot = List.repeat(0, n)
		var $in_w = List.repeat(0, n).map_with_index(|_, i| ins_of(i).len().to_i64_wrap())
		var $out_w = List.repeat(0, n).map_with_index(|_, i| outs_of(i).len().to_i64_wrap())
		var $sources = []
		var $rightward = []
		for i in 0..<n {
			s = segments.get(i) ?? LayeredFlowRoute.no_segment
			if ($in_w.get(i) ?? 0) == 0 {
				$sources = $sources.append(i)
			}
			if ($out_w.get(i) ?? 0) == 0 and s.incoming.is_empty() {
				$rightward = $rightward.append(i)
			}
		}
		var $max_rank = -1
		var $head = 0
		while $head < $sources.len() {
			i = $sources.get($head) ?? 0
			$head = $head + 1
			for d in outs_of(i) {
				t = d.target
				$slot = $slot.set(t, ($slot.get(t) ?? 0).max(($slot.get(i) ?? 0) + 1)) ?? []
				$max_rank = $max_rank.max($slot.get(t) ?? 0)
				w = ($in_w.get(t) ?? 0) - 1
				$in_w = $in_w.set(t, w) ?? []
				if w == 0 {
					$sources = $sources.append(t)
				}
			}
		}
		if $max_rank > -1 {
			for i in $rightward {
				$slot = $slot.set(i, $max_rank) ?? []
			}
			var $h = 0
			while $h < $rightward.len() {
				i = $rightward.get($h) ?? 0
				$h = $h + 1
				for d in ins_of(i) {
					s = d.source
					source_seg = segments.get(s) ?? LayeredFlowRoute.no_segment
					if source_seg.incoming.is_empty() {
						$slot = $slot.set(s, ($slot.get(s) ?? 0).min(($slot.get(i) ?? 0) - 1)) ?? []
						w = ($out_w.get(s) ?? 0) - 1
						$out_w = $out_w.set(s, w) ?? []
						if w == 0 {
							$rightward = $rightward.append(s)
						}
					}
				}
			}
		}
		$slot
	}
}

## Test helper: a diagram's working graph with every node 152 by 41, edge
## labels 31.27 by 17 and titles 10 by 17, as Mermaid measured the recorded
## runs these tests take their expected values from.
test_setup : Str -> LayeredFlowImport.Setup
test_setup = |text| {
	fixture = LayeredFlowFixtures.get(text)
	LayeredFlowImport.build_registered(fixture.diagram, fixture.sizes, fixture.registration)
}

## Test helper: the drawing's graph of `text` laid out left to right, with
## a function from the graph's coordinates to the drawing's, which is where
## the engine's recorded coordinates are.
test_routed : Str -> { setup : LayeredFlowImport.Setup, model : LayeredFlowGraph.Model, at : { x : F64, y : F64 } -> { x : F64, y : F64 } }
test_routed = |text| {
	setup = test_setup(text)
	m0 = setup.model
	m1 = LayeredFlowLayers.prepare(m0, 0, LayeredFlowLayers.features(m0, 0, False))
	ordered = LayeredFlowOrder.minimize_traced(m1, 0, True, False, [])
	m3 = LayeredFlowPlace.prepare(ordered.model, 0, False)
	m4 = LayeredFlowPlace.brandes_koepf(m3, 0)
	m = LayeredFlowRoute.finish(m4, 0, False, False, ordered.randoms.get(0) ?? LayeredFlowRandom.from_seed(1)).model
	graph = LayeredFlowGraph.graph(m, 0)
	at = |p| { x: p.x + graph.offset_x + graph.padding.left, y: p.y + graph.offset_y + graph.padding.top }
	{ setup, model: m, at }
}

## Two crossing edges between two layers take separate lanes, and b --> c,
## whose ends both sit in a's edge's critical span, is split across two
## lanes. Recorded: ELK bends a --> d at x 204 and b --> c at x 184 then
## 224, crossing over at y 73.
expect {
	r = test_routed("flowchart LR\n    a --> d\n    b --> c\n    a --> c\n    b --> d\n")
	bends = |i| LayeredFlowGraph.edge(r.model, r.setup.edge_of.get(i) ?? 0).bends.map(r.at)
	bends(0) == [{ x: 204, y: 36 }, { x: 204, y: 110 }]
		and bends(1) == [{ x: 184, y: 110 }, { x: 184, y: 73 }, { x: 224, y: 73 }, { x: 224, y: 36 }]
		and bends(2) == []
		and bends(3) == []
}

## Self-loops sit on the node's north side (above it, left to right), each
## a lane further out, the labelled one leaving room for its label.
## Recorded: ELK draws a's loops at y 57 and 37 above a at y 77, from ports
## at x 75.2 and 100.8, and 49.6 and 126.4, with the label at 70.37, 12.
expect {
	r = test_routed("flowchart LR\n    a --> a\n    a -->|retry| a\n    a --> b\n")
	edge = |i| LayeredFlowGraph.edge(r.model, r.setup.edge_of.get(i) ?? 0)
	close = |p, q| (p.x - q.x).abs() < 0.000001 and (p.y - q.y).abs() < 0.000001
	all_close = |ps, qs| ps.len() == qs.len() and List.map2(ps, qs, close).all(|ok| ok)
	inner = edge(0)
	outer = edge(1)
	at = r.at
	label = at({ x: outer.label_x, y: outer.label_y })
	all_close(inner.bends.map(r.at), [{ x: 75.2, y: 57 }, { x: 100.8, y: 57 }])
		and all_close(outer.bends.map(r.at), [{ x: 49.6, y: 37 }, { x: 126.4, y: 37 }])
		and close(label, { x: 70.365234375 + 35.26953125 / 2, y: 12 + 21 / 2 })
}

## Lanes come from the longest path over the dependencies.
expect LayeredFlowRoute.number(
	[LayeredFlowRoute.no_segment, LayeredFlowRoute.no_segment, LayeredFlowRoute.no_segment].map(|s| { ..s, incoming: [0] }),
	[{ source: 0, target: 1, weight: 1, critical: False, alive: True }, { source: 1, target: 2, weight: 1, critical: False, alive: True }],
)
	== [0, 1, 2]

## Oracle regression: multiline-flow reserves a 497.484375px title on the
## internal flow axis. Actual pinned ELK keeps the raw frame 507.484375px
## tall, then Mermaid trims only the painted frame; D stays at y569.484375.
## Dimensions below are the renderer's measured inputs, not output boxes.
expect {
	source = "flowchart TD\nsubgraph services [A long group title that needs to wrap without colliding with the nodes inside]\nA[First service with a particularly long explanatory label]\nB[Second service<br>With an explicit break]\nC[Third service]\nA -->|A long relationship label explaining why this transition happens| B\nA --> C\nB --> A\nend\nC --> D([Completed])\n"
	fixture = LayeredFlowFixtures.get(source)
	diagram = { ..fixture.diagram, groups: fixture.diagram.groups.map(|group| { ..group, min_width: 0, min_height: 507.484375, padding: { top: 44.021484375, right: 24, bottom: 24, left: 24 } }) }
	setup = LayeredFlowImport.build(
		diagram,
		{
			nodes: [
				{ width: 152, height: 71.79999542236328 },
				{ width: 152, height: 71.79999542236328 },
				{ width: 152, height: 41 },
				{ width: 170.2289276123047, height: 41 },
			],
			edge_labels: [Some({ width: 195.5, height: 51.79999923706055 }), None, None, None],
			group_titles: [{ width: 497.484375, height: 15.021484375 }],
		},
	)
	var $m = setup.model
	for g in [1, 0] {
		$m = LayeredFlowLayers.prepare($m, g, LayeredFlowLayers.features($m, g, True))
	}
	ordered = LayeredFlowOrder.minimize_traced($m, 0, True, False, [])
	$m = ordered.model
	for g in [1, 0] {
		prepared = LayeredFlowPlace.prepare($m, g, True)
		positioned = LayeredFlowPlace.brandes_koepf(prepared, g)
		$m = LayeredFlowRoute.finish(positioned, g, True, False, ordered.randoms.get(g) ?? LayeredFlowRandom.from_seed(1)).model
	}
	group = LayeredFlowGraph.node($m, setup.group_node.get(0) ?? 0)
	d = LayeredFlowGraph.node($m, setup.node_of.get(3) ?? 0)
	root = LayeredFlowGraph.graph($m, 0)
	group.width == 507.484375 and group.height == 479 and group.margin.top == 9.2421875 and d.x + root.offset_x + root.padding.left == 569.484375
}

## Compare the sweep with all pairs, including input order and ties.
## The same spans arrive sorted, reversed and interleaved. Touching ends,
## straight segments and closely spaced ports exercise both thresholds.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({
		..LayeredFlowRoute.no_segment,
		incoming: [a],
		outgoing: [b],
	})
	spans = [
		segment(-10, 5),
		segment(0, 0),
		segment(1, 6),
		segment(6, 1),
		segment(1, 45),
		segment(12, 5),
		segment(12, 19),
		segment(17, 20),
		segment(20.25, 21),
		segment(70, 80),
	]
	orders = [[], spans, spans.rev(), spans.drop_first(4).concat(spans.take_first(4)), List.repeat(segment(1, 6), 8)]
	orders.all(
		|segs| [(0, 0), (0.25, 0.5), (0.5, 0.25), (1, 6)].all(
			|(critical_threshold, conflict_threshold)| {
				var $gap = { segs, deps: [], critical_threshold, conflict_threshold }
				var $critical_count = 0
				for i in 0..<segs.len() {
					for j in (i + 1)..<segs.len() {
						(updated, count) = LayeredFlowRoute.create_dependency($gap, i, j)
						$gap = updated
						$critical_count = $critical_count + count
					}
				}
				LayeredFlowRoute.dependencies(segs, critical_threshold, conflict_threshold) == { gap: $gap, critical_count: $critical_count }
			},
		),
	)
}

## Transitive fan dependencies preserve lane numbers and leave the random
## sequence untouched, even with a straight edge or touching spans.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] })
	upper = [segment(30, 0), segment(31, 10), segment(32, 20)]
	lower = [segment(33, 45), segment(34, 55), segment(35, 65)]
	tied = [segment(30, 0), segment(30, 10), segment(30, 20), segment(34, 45), segment(34, 55), segment(34, 65)]
	runs = [upper, upper.rev(), lower, lower.rev(), tied, [segment(0, 20), segment(31, 2)], [segment(1, 2)], [segment(0, 30), segment(10, 30), segment(20, 30)], [segment(30, 0), segment(35, 0)], upper.concat(lower), upper.append(segment(32.5, 32.5)).concat(lower), [segment(0, 10), segment(10, 20), segment(20, 30)]]
	seed = LayeredFlowRandom.from_seed(1)
	runs.all(
		|segs| match LayeredFlowRoute.fan_dependencies(segs, 1, 4) {
			None => False
			Some(fan) => {
				full = LayeredFlowRoute.dependencies(segs, 1, 4).gap
				LayeredFlowRoute.detect_cycles(full, True, seed) == (seed, []) and LayeredFlowRoute.detect_cycles(full, False, seed) == (seed, []) and LayeredFlowRoute.number(segs, fan.deps) == LayeredFlowRoute.number(segs, full.deps)
			}
		},
	) and [[segment(0, 30), segment(10, 40), segment(15, 18)], [segment(1, 2), segment(2, 3)]].all(|segs| LayeredFlowRoute.fan_dependencies(segs, 1, 4) == None)
}

# Exercise the full cycle pass as a test oracle. Condensing the
# dependencies must preserve every input lane and the random state.
same_lanes : List(LayeredFlowRoute.Segment) -> Bool
same_lanes = |segs| {
	seed = LayeredFlowRandom.from_seed(1)
	match LayeredFlowRoute.fan_dependencies(segs, 1, 4) {
		None => False
		Some(fan) => {
			full = LayeredFlowRoute.dependencies(segs, 1, 4).gap
			(random, removed) = LayeredFlowRoute.detect_cycles(full, False, seed)
			kept = LayeredFlowRoute.upto(full.deps.len()).keep_if(|i| !removed.contains(i)).map(|i| full.deps.get(i) ?? LayeredFlowRoute.no_dep)
			random == seed and fan.deps.len() < segs.len()
				and LayeredFlowRoute.detect_cycles(full, True, seed) == (seed, [])
				and removed.all(|i| (full.deps.get(i) ?? crash "missing dependency").weight == 0)
				and LayeredFlowRoute.number(segs, fan.deps) == LayeredFlowRoute.number(segs, kept)
		}
	}
}

## Strict nesting leaves all lane pairs tied. Opposing runs with a
## common overlap feed both directions into the same sink queue.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] })
	nested = [segment(20, 30), segment(50, 0), segment(10, 40), segment(8, 8)]
	crossing = [segment(30, 0), segment(2, 32), segment(36, 6), segment(34, 4), segment(8, 38), segment(40, 10)]
	runs = [
		[segment(0, 20), segment(30, 10)],
		[segment(0, 30), segment(10, 20)],
		nested,
		nested.rev(),
		crossing,
		crossing.rev(),
		crossing.take_first(3),
		crossing.drop_first(1),
		crossing.append(segment(42, 12)).append(segment(44, 14)),
	]
	runs.all(same_lanes)
}

## fuzz regression: partially nested spans can have several sinks
## and sources at once. Equal endpoints and equal spans both matter
## when the cycle pass releases the next group of sinks.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] })
	partial = [segment(0, 30), segment(10, 40), segment(15, 20)]
	mixed = [segment(172, 12), segment(180, 24), segment(8, 184), segment(180, 20), segment(172, 4), segment(180, 16), segment(0, 184)]
	tied = mixed.concat(mixed.take_first(3)).append(segment(172, 20))
	runs = [
		partial,
		partial.rev(),
		mixed,
		mixed.rev(),
		tied,
		tied.rev(),
		mixed.append(segment(190, 190)),
		mixed.take_first(2).concat(partial.map(|s| segment(s.start + 200, s.end + 200))).concat(mixed.drop_first(2)),
		mixed.append(segment(200, 201)),
	]
	runs.all(same_lanes)
}

## Compare overlapping groups, nested branches of different sizes
## and opposing groups with matching conflict costs to the full pass.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	crowded = [segment([35, 40], [0, 5]), segment([39, 44], [4, 9]), segment([43, 48], [8, 13])]
	nested = [segment([39, 40], [0]), segment([29, 30], [4]), segment([34, 35, 36], [8, 9])]
	bundles = [segment([49, 50], [0, 1]), segment([8, 9], [33, 34]), segment([41, 42], [16, 17])]
	opposing = [segment([39, 40], [0, 1]), segment([4, 5], [43, 44]), segment([47, 48], [8, 9])]
	mixed = [segment([40], [0, 5]), segment([39, 43, 44], [4, 9]), segment([48], [8, 13]), segment([47, 51, 52], [12, 17])]
	[crowded, nested, bundles, opposing, mixed].all(
		|run| {
			reverse = run.map(|s| segment(s.outgoing, s.incoming))
			[run, run.rev(), reverse, reverse.rev()].all(same_lanes)
		},
	)
}

## Overlapping port groups can agree on lane order even when
## distant spans touch at critical ports. Checking neighbours
## alone would miss a reversed preference across the middle lane.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	partial = LayeredFlowRoute.upto(12).map(
		|i| {
			a = (4 * i).to_f64()
			b = a + 24
			segment(if (i % 2 == 0) [b] else [b - 5, b - 1, b], [a, a + 5])
		},
	)
	reverse = partial.rev().map(|s| segment(s.outgoing, s.incoming))
	cycle = [segment([40], [0, 10, 11, 12]), segment([43, 44, 45], [4, 5, 6]), segment([39, 41, 43, 46], [8])]
	LayeredFlowRoute.dependencies(partial, 1, 4).critical_count >= 2
		and same_lanes(partial) and same_lanes(reverse)
		and LayeredFlowRoute.fan_dependencies(cycle, 1, 4) == None
}

## Partial overlaps and touching spans can reuse a lane. The critical
## edges between touching same-direction spans need no split.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] })
	run = |length| [segment(length, 0), segment(8, 8 + length), segment(16 + length, 16), segment(24, 24 + length), segment(32 + length, 32), segment(40, 40 + length), segment(48 + length, 48)]
	touch = run(32)
	far = run(20).map(|s| segment((s.incoming.first() ?? 0) + 100, (s.outgoing.first() ?? 0) + 100))
	interleaved = touch.take_first(2).concat(far.take_first(3)).append(segment(12, 12)).concat(touch.drop_first(2)).concat(far.drop_first(3))
	LayeredFlowRoute.dependencies(touch, 1, 4).critical_count >= 2
		and same_lanes(interleaved)
		and [touch, run(28), run(20)].all(
			|segs| {
				mixed = [4, 1, 6, 2, 0, 3, 5].map(|i| segs.get(i) ?? crash "missing span")
				[segs, segs.rev(), mixed, mixed.rev()].all(same_lanes)
			},
		)
}

## Unequal opposing penalties order the two chains, including
## one-sided critical conflicts and groups partly inside a window.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	unequal = [segment([40], [0]), segment([2], [48]), segment([56], [4]), segment([6], [64]), segment([72], [8])]
	critical = [segment([40], [0]), segment([0.5], [48]), segment([56], [1]), segment([1.5], [64])]
	partial = [segment([40, 41], [0, 1]), segment([4, 5], [43, 44]), segment([46, 47], [8, 9]), segment([12, 13], [49, 50])]
	[unequal, critical, partial].all(
		|segs| {
			reverse = segs.map(|s| segment(s.outgoing, s.incoming))
			[segs, segs.rev(), reverse, reverse.rev()].all(same_lanes)
		},
	)
}

## The first chain points from the first span to the third, but
## the unequal costs through the middle span force the reverse.
## Preserve full scoring and its random choice for that cycle.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] })
	cycle = [segment(40, 0), segment(2, 46), segment(48, 8)]
	seed = LayeredFlowRandom.from_seed(1)
	(random, _) = LayeredFlowRoute.detect_cycles(LayeredFlowRoute.dependencies(cycle, 1, 4).gap, False, seed)
	random != seed and LayeredFlowRoute.fan_dependencies(cycle, 1, 4) == None
}

## A one-sided conflict forces a single order. Opposing critical
## conflicts and mixed branch sizes need a different pass.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	a = segment([39, 40], [0, 1])
	same_lanes([a, segment([4, 5], [49, 50])])
		and LayeredFlowRoute.fan_dependencies([a, segment([4, 5], [43, 44])], 3.5, 4) == None
		and LayeredFlowRoute.fan_dependencies([a, segment([29, 30], [8])], 1, 4) == None
}

## The second and fourth segments tie for the best cycle break.
## Reverse the input and vary the seed to exercise both choices.
## A nested fan also has zero-weight ties, but needs no draws.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	cycle = [segment([0], [80]), segment([10], [90]), segment([100, 101, 102], [20, 21, 22]), segment([30], [110])]
	nested = [segment([0], [110]), segment([100, 101, 102], [10]), segment([20], [90, 91]), segment([80], [30]), segment([33], [33])]
	# Ten different signed port counts exceed the width of the
	# score tree and force a cycle in both input orders.
	mixed = |stride| LayeredFlowRoute.upto(10).map(
		|i| {
			low = LayeredFlowRoute.upto(1 + i % 5).map(|j| (16 * i + j).to_f64())
			high = LayeredFlowRoute.upto(1 + i % 5).map(|j| (320 + 16 * ((stride * i) % 10) - j).to_f64()).rev()
			if (i % 2 == 1) segment(high, low) else segment(low, high)
		},
	)
	varied = mixed(1)
	shuffled = mixed(3)
	# Nearby groups now incur equal penalties in both directions.
	nearby = LayeredFlowRoute.upto(10).map(
		|i| {
			low = LayeredFlowRoute.upto(1 + i % 5).map(|j| (5 * i + j).to_f64())
			high = low.map(|x| x + 100)
			if (i % 2 == 1) segment(high, low) else segment(low, high)
		},
	)
	# At the upper end alone, give each lane a second pattern
	# of sizes. A penalty can break an otherwise exact tie.
	unequal = LayeredFlowRoute.upto(10).map(
		|i| {
			low = LayeredFlowRoute.upto(1 + i % 5).map(|j| (5 * i + j).to_f64())
			high = LayeredFlowRoute.upto(1 + (i + 1) % 5).map(|j| (100 + 5 * i + j).to_f64())
			if (i % 2 == 1) segment(high, low) else segment(low, high)
		},
	)
	[(cycle, True), (cycle.rev(), True), (nested, False), (nested.rev(), False), (varied, True), (varied.rev(), True), (shuffled, True), (shuffled.rev(), True), (nearby, True), (nearby.rev(), True), (unequal, True), (unequal.rev(), True)].all(
		|(segs, draws)| {
			full = LayeredFlowRoute.dependencies(segs, 1, 4).gap
			[1, 4096, -9].all(
				|value| {
					seed = LayeredFlowRandom.from_seed(value)
					match LayeredFlowRoute.lane_dependencies(segs, 1, 4, seed) {
						None => False
						Some(done) => {
							(random, removed) = LayeredFlowRoute.detect_cycles(full, False, seed)
							var $deps = full.deps
							for k in removed {
								d = $deps.get(k) ?? crash "missing reversed dependency"
								fixed = if d.weight == 0 {
									{ ..d, alive: False }
								} else {
									{ ..d, source: d.target, target: d.source }
								}
								$deps = $deps.set(k, fixed) ?? []
							}
							(random != seed) == draws and random == done.random
								and LayeredFlowRoute.detect_cycles(done.gap, False, done.random) == (done.random, [])
								and LayeredFlowRoute.number(segs, done.gap.deps) == LayeredFlowRoute.number(segs, $deps.keep_if(|d| d.alive))
						}
					}
				},
			)
		},
	)
}

## A close pair of port groups can add a critical dependency.
## Keep the pair scorer in charge of splitting those segments.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	close = [segment([39, 40], [0, 1]), segment([4, 5], [43, 44])]
	LayeredFlowRoute.lane_dependencies(close, 3.5, 4, LayeredFlowRandom.from_seed(1)) == None
}

## The successor of the final occupied bit in one summary word
## can live in the next word or be absent.
expect {
	{ base, words } = SlotSet.empty(4097)
	occupied = SlotSet.insert(SlotSet.insert(words, base, 63), base, 4096)
	LayeredFlowRoute.next_tail(occupied, base, 63) == Some(63)
		and LayeredFlowRoute.next_tail(occupied, base, 64) == Some(4096)
		and LayeredFlowRoute.next_tail(occupied, base, 4095) == Some(4096)
		and LayeredFlowRoute.next_tail(SlotSet.toggle(occupied, { base, slot: 4096 }), base, 64) == None
}

## fuzz regression: a narrow inner span can have conflicts across
## both ends. The full pass also handles critical and unbalanced ties.
expect {
	segment = |a, b| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] })
	LayeredFlowRoute.fan_dependencies([segment(100, 0), segment(46, 54)], 0.2, 11) == None
		and LayeredFlowRoute.fan_dependencies([segment(50, 0), segment(0.5, 50.5)], 1, 4) == None
		and LayeredFlowRoute.fan_dependencies([segment(50, 0), segment(2, 40)], 1, 4) == None
}

## Equal spans at either end or inside a run must keep the cycle
## pass's tie order, including when several runs arrive interleaved.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	a = segment([30], [0])
	b = segment([40], [10])
	c = segment([50], [20])
	d = segment([60, 61], [90, 91])
	e = segment([70, 71], [100, 101])
	f = segment([80, 81], [110, 111])
	mixed = [c, e, b, a, f, c, d, b, a, d, f, e]
	runs = [[a, a], [f, f], [a, a, b, b, c, c], [f, e, f, d, e, d], mixed, mixed.rev(), mixed.append(segment([42], [42]))]
	runs.all(same_lanes) and LayeredFlowRoute.fan_dependencies([a, a], 31, 4) == None
		and LayeredFlowRoute.fan_dependencies([d, segment([60, 62], [95, 96])], 1, 4) == None
}

## Grouping ports sorts distinct coordinates while retaining the first
## bit pattern at a tied position.
expect {
	zero = F64.from_bits(9223372036854775808)
	LayeredFlowRoute.positions([]) == [] and LayeredFlowRoute.positions([2, 2, 2]) == [2]
		and LayeredFlowRoute.positions([3, zero, 1, -1, 0, 1, 3]).map(|v| v.to_bits()) == [-1, zero, 1, 3].map(|v| v.to_bits())
}
