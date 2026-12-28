import LayeredBalance
import LayeredFlowImport
import LayeredFlowFixtures
import LayeredFlowGraph
import LayeredFlowLayers
import LayeredFlowLoops
import LayeredFlowOrder

## Where nodes go across the flow, as the layered solver places them:
## ports spread along their nodes' sides, each label moved to the middle
## layer its edge spans, then Brandes and Köpf's method: four alignments of
## nodes into blocks along straight edges (up or down, left or right),
## each compacted, then balanced by taking the mean of the two middle
## positions of each node.
LayeredFlowPlace :: {}.{

	Model : LayeredFlowGraph.Model

	nil : U64
	nil = LayeredFlowGraph.nil

	label_port_vertical : LayeredFlowGraph.Spacing -> F64
	label_port_vertical = |spacing| spacing.port_port / 10

	## Place ports, set margins, place labels: everything before Brandes and
	## Köpf.
	prepare : Model, U64, Bool -> Model
	prepare = |m0, g, vertical| LayeredFlowPlace.prepare_with_margins(m0, g, vertical, |model, _| model)

	prepare_with_margins : Model, U64, Bool, (Model, U64 -> Model) -> Model
	prepare_with_margins = |m0, g, vertical, apply| {
		m1 = LayeredFlowPlace.place_ports(LayeredFlowLoops.restore(m0, g), g)
		m2 = LayeredFlowLoops.route(apply(LayeredFlowPlace.margins(m1, g), g), g)
		m3 = LayeredFlowPlace.switch_label_dummies(m2, g)
		m4 = LayeredFlowPlace.inline_labels(m3, g)
		_ = vertical
		m4
	}

	# ---------------------------------------------------------------- ports

	## Spread the ports of each ordinary node along its east and west sides:
	## one port in the middle, several evenly between the side's ends.
	place_ports : Model, U64 -> Model
	place_ports = |m0, g| {
		var $m = m0
		spacing = LayeredFlowGraph.graph(m0, g).spacing
		extend = spacing.port_port / 10
		for layer in LayeredFlowGraph.graph(m0, g).layers {
			for n in layer {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == Normal and node.port_constraints != FixedPos {
					for side in [East, West] {
						m = $m
						on_side = node.ports.keep_if(|p| LayeredFlowGraph.port(m, p).side == side)
						# West ports are placed from the bottom of the list.
						ordered = if (side == West) on_side.rev() else on_side
						count = ordered.len()
						rect_y = 0 - extend
						rect_h = node.height + 2 * extend
						available = rect_h - 2 * spacing.ports_surrounding
						x = if (side == East) node.width else 0
						for k in 0..<count {
							p = ordered.get(k) ?? 0
							# A lone port sits in the middle, or just inside the surrounding
							# margin when the side is too short for it.
							y = if count == 1 and available < 0 {
								rect_y + spacing.ports_surrounding
							} else if count == 1 {
								node.height / 2
							} else {
								rect_y + spacing.ports_surrounding + (k + 1).to_f64() * available / (count + 1).to_f64()
							}
							$m = LayeredFlowGraph.set_port($m, p, { ..LayeredFlowGraph.port($m, p), x, y: LayeredFlowPlace.keep_on(node, y, node.height) })
						}
					}
					# North and south ports (self-loops only), clockwise.
					for side in [North, South] {
						m = $m
						on_side = node.ports.keep_if(|p| LayeredFlowGraph.port(m, p).side == side)
						ordered = if (side == South) on_side.rev() else on_side
						count = ordered.len()
						available = node.width - 2 * spacing.ports_surrounding
						y = if (side == South) node.height else 0
						for k in 0..<count {
							p = ordered.get(k) ?? 0
							x = if (count == 1 and available < 0) spacing.ports_surrounding else spacing.ports_surrounding + (k + 1).to_f64() * available / (count + 1).to_f64()
							$m = LayeredFlowGraph.set_port($m, p, { ..LayeredFlowGraph.port($m, p), x: LayeredFlowPlace.keep_on(node, x, node.width), y })
						}
					}
				}
			}
		}
		$m
	}

	## The engine lets ports on a side too short for them run past its
	## ends; a diagram node's ports are kept on the side instead, so every
	## edge meets its node. Only sides shorter than the ports' margins differ.
	keep_on : LayeredFlowGraph.Node, F64, F64 -> F64
	keep_on = |node, value, length|
		match node.origin {
			DiagramNode(_) => value.max(0).min(length)
			_ => value
		}

	## How far ports reach out of each node.
	margins : Model, U64 -> Model
	margins = |m0, g| {
		var $m = m0
		for layer in LayeredFlowGraph.graph(m0, g).layers {
			for n in layer {
				node = LayeredFlowGraph.node($m, n)
				var $left = 0.0
				var $right = 0.0
				var $top = 0.0
				var $bottom = 0.0
				for p in node.ports {
					port = LayeredFlowGraph.port($m, p)
					$left = $left.max(0 - port.x)
					$right = $right.max(port.x + port.width - node.width)
					$top = $top.max(0 - port.y)
					$bottom = $bottom.max(port.y + port.height - node.height)
				}
				# A title is centred across its physical container. ELK's
				# internal title minimum can enlarge the flow axis instead, so
				# its ink may overhang the other axis. Reserve those margins
				# before node placement, just as for ports outside a node.
				inside = if node.nested != LayeredFlowGraph.nil {
					node.nested
				} else {
					node.inner
				}
				if inside != LayeredFlowGraph.nil {
					inner = LayeredFlowGraph.graph($m, inside)
					label_width = match inner.direction {
						Down | Up => inner.title_height
						_ => inner.title_width
					}
					vertical = match LayeredFlowGraph.graph($m, g).direction {
						Down | Up => True
						_ => False
					}
					box_width = if vertical {
						node.height
					} else {
						node.width
					}
					overhang = ((label_width - box_width) / 2).max(0)
					if vertical {
						$top = $top.max(overhang)
						$bottom = $bottom.max(overhang)
					} else {
						$left = $left.max(overhang)
						$right = $right.max(overhang)
					}
				}
				$m = LayeredFlowGraph.set_node($m, n, { ..node, margin: { top: $top, right: $right, bottom: $bottom, left: $left } })
			}
		}
		$m
	}

	# ---------------------------------------------------------------- labels

	## Move each label to the middle layer of the long edge it sits on,
	## swapping places with the long-edge dummy there.
	switch_label_dummies : Model, U64 -> Model
	switch_label_dummies = |m0, g| {
		var $m = m0
		labels = LayeredFlowGraph.graph(m0, g).layers.fold([], |acc, l| acc.concat(l.keep_if(|n| LayeredFlowGraph.node(m0, n).kind == Label)))
		for label in labels {
			# Long-edge dummies before and after the label.
			var $left = []
			var $cur = label
			var $going = True
			var $steps = 0
			while $going and $steps < $m.nodes.len() {
				ins = LayeredFlowGraph.incoming($m, $cur)
				match ins.first() {
					Ok(e) => {
						s = LayeredFlowGraph.source_node($m, e)
						if LayeredFlowGraph.node($m, s).kind == LongEdge {
							$left = [s].concat($left)
							$cur = s
						} else {
							$going = False
						}
					}
					Err(_) => {
						$going = False
					}
				}
				$steps = $steps + 1
			}
			var $right = []
			$cur = label
			$going = True
			$steps = 0
			while $going and $steps < $m.nodes.len() {
				outs = LayeredFlowGraph.outgoing($m, $cur)
				match outs.first() {
					Ok(e) => {
						t = LayeredFlowGraph.target_node($m, e)
						if LayeredFlowGraph.node($m, t).kind == LongEdge {
							$right = $right.append(t)
							$cur = t
						} else {
							$going = False
						}
					}
					Err(_) => {
						$going = False
					}
				}
				$steps = $steps + 1
			}
			total = $left.len() + 1 + $right.len()
			target = (total - 1) / 2
			if target != $left.len() {
				other = if (target < $left.len()) $left.get(target) ?? label else $right.get(target - $left.len() - 1) ?? label
				$m = LayeredFlowPlace.swap_nodes($m, g, label, other)
			}
		}
		$m
	}

	## Swap two dummies' places in their layers, reconnecting their edges.
	swap_nodes : Model, U64, U64, U64 -> Model
	swap_nodes = |m0, g, a, b| {
		na = LayeredFlowGraph.node(m0, a)
		nb = LayeredFlowGraph.node(m0, b)
		graph = LayeredFlowGraph.graph(m0, g)
		layers = graph.layers
		la = layers.get(na.layer) ?? []
		lb = layers.get(nb.layer) ?? []
		ia = la.find_first_index(|x| x == a) ?? 0
		ib = lb.find_first_index(|x| x == b) ?? 0
		m_clear = LayeredFlowGraph.set_graph(m0, g, { ..graph, layers: [] })
		layers1 = if na.layer < layers.len() {
			next_la = if (ia < la.len()) la.set(ia, b) ?? [] else la
			layers.set(na.layer, next_la) ?? []
		} else {
			layers
		}
		lb1 = layers1.get(nb.layer) ?? []
		layers2 = if nb.layer < layers1.len() {
			next_lb = if (ib < lb1.len()) lb1.set(ib, a) ?? [] else lb1
			layers1.set(nb.layer, next_lb) ?? []
		} else {
			layers1
		}
		m1 = LayeredFlowGraph.set_graph(m_clear, g, { ..graph, layers: layers2 })
		m2 = LayeredFlowGraph.set_node(LayeredFlowGraph.set_node(m1, a, { ..na, layer: nb.layer }), b, { ..nb, layer: na.layer })
		in_port = |m, n| (LayeredFlowGraph.node(m, n).ports.find_first(|p| !LayeredFlowGraph.port(m, p).incoming.is_empty())) ?? LayeredFlowPlace.nil
		out_port = |m, n| (LayeredFlowGraph.node(m, n).ports.find_first(|p| !LayeredFlowGraph.port(m, p).outgoing.is_empty())) ?? LayeredFlowPlace.nil
		ia_port = in_port(m2, a)
		oa_port = out_port(m2, a)
		ib_port = in_port(m2, b)
		ob_port = out_port(m2, b)
		in_a = LayeredFlowGraph.port(m2, ia_port).incoming
		out_a = LayeredFlowGraph.port(m2, oa_port).outgoing
		in_b = LayeredFlowGraph.port(m2, ib_port).incoming
		out_b = LayeredFlowGraph.port(m2, ob_port).outgoing
		var $m = m2
		for e in in_b {
			$m = LayeredFlowGraph.set_target($m, e, ia_port)
		}
		for e in out_b {
			$m = LayeredFlowGraph.set_source($m, e, oa_port)
		}
		for e in in_a {
			$m = LayeredFlowGraph.set_target($m, e, ib_port)
		}
		for e in out_a {
			$m = LayeredFlowGraph.set_source($m, e, ob_port)
		}
		$m
	}

	## Labels sit inline on their edges: the dummy loses the room kept for a
	## label beside the edge, and its ports move to its middle.
	inline_labels : Model, U64 -> Model
	inline_labels = |m0, g| {
		var $m = m0
		spacing = LayeredFlowGraph.graph(m0, g).spacing
		for layer in LayeredFlowGraph.graph(m0, g).layers {
			for n in layer {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == Label {
					thickness = 1.0
					port_y_value = LayeredFlowPlace.ceil(node.height - spacing.edge_label - thickness) / 2
					$m = LayeredFlowGraph.set_node($m, n, { ..node, height: node.height - spacing.edge_label - thickness })
					for p in node.ports {
						$m = LayeredFlowGraph.set_port($m, p, { ..LayeredFlowGraph.port($m, p), y: port_y_value })
					}
				}
			}
		}
		$m
	}

	ceil : F64 -> F64
	ceil = |v| 0 - LayeredFlowGraph.floor(0 - v)

	# ---------------------------------------------------------------- Brandes & Köpf

	## Spacing between two neighbours in a layer, by their kinds.
	vertical_spacing : LayeredFlowGraph.Spacing, LayeredFlowGraph.Kind, LayeredFlowGraph.Kind -> F64
	vertical_spacing = |s, a, b| {
		rank = |k|
			match k {
				Normal => 0
				LongEdge => 1
				ExternalPort => 2
				Label => 3
			}
		lo = rank(a).min(rank(b))
		hi = rank(a).max(rank(b))
		match (lo, hi) {
			(0, 0) => s.node_node
			(0, 1) => s.edge_node
			(0, 2) => s.edge_node
			(0, 3) => s.node_node
			(1, 1) => s.edge_edge
			(1, 2) => s.edge_edge
			(1, 3) => s.edge_node
			(2, 2) => s.port_port
			(2, 3) => LayeredFlowPlace.label_port_vertical(s)
			_ => s.edge_edge
		}
	}

	Layout : {
		root : List(U64),
		align : List(U64),
		inner : List(F64),
		block_size : List(F64),
		sink : List(U64),
		shift : List(F64),
		y : List(F64),
		placed : List(Bool),
		down : Bool,
		right : Bool,
		su : List(Bool),
		od : List(Bool),
	}

	Info : {
		## Per node (global index): layer, index in layer.
		layer : List(U64),
		index : List(U64),
		left : List(List({ node : U64, edge : U64 })),
		right : List(List({ node : U64, edge : U64 })),
		layers : List(List(U64)),
		marked : List(Bool),
	}

	neighbours : Model, U64, List(U64), Bool -> List({ node : U64, edge : U64 })
	neighbours = |m, n, index, left| {
		node = LayeredFlowGraph.node(m, n)
		var $pairs = []
		var $ordered = True
		var $last = 0
		# Visit in port order so ties retain their original order. A
		# self-loop always has both ends in the same layer.
		for p in node.ports {
			port = LayeredFlowGraph.port(m, p)
			edges = if (left) port.incoming else port.outgoing
			for e in edges {
				other = if (left) LayeredFlowGraph.source_node(m, e) else LayeredFlowGraph.target_node(m, e)
				if LayeredFlowGraph.node(m, other).layer != node.layer {
					position = index.get(other) ?? 0
					$ordered = $ordered and position >= $last
					$last = position
					$pairs = $pairs.append({ node: other, edge: e })
				}
			}
		}
		if $ordered {
			return $pairs
		}
		LayeredFlowGraph.sort_by(
			$pairs,
			|a, b| {
				ia = index.get(a.node) ?? 0
				ib = index.get(b.node) ?? 0
				if (ia < ib) -1 else if (ia > ib) 1 else 0
			},
		)
	}

	info : Model, U64 -> Info
	info = |m, g| {
		layers = LayeredFlowGraph.graph(m, g).layers
		var $layer = List.repeat(0, m.nodes.len())
		var $index = List.repeat(0, m.nodes.len())
		for l in 0..<layers.len() {
			layer = layers.get(l) ?? []
			for k in 0..<layer.len() {
				n = layer.get(k) ?? 0
				$layer = $layer.set(n, l) ?? []
				$index = $index.set(n, k) ?? []
			}
		}
		index = $index
		var $left = List.repeat([], m.nodes.len())
		var $right = List.repeat([], m.nodes.len())
		for layer in layers {
			for n in layer {
				$left = $left.set(n, LayeredFlowPlace.neighbours(m, n, index, True)) ?? []
				$right = $right.set(n, LayeredFlowPlace.neighbours(m, n, index, False)) ?? []
			}
		}
		base = { layer: $layer, index, left: $left, right: $right, layers, marked: List.repeat(False, m.edges.len()) }
		{ ..base, marked: LayeredFlowPlace.mark_conflicts(m, base) }
	}

	## Inner segments: between two long-edge dummies in neighbouring layers.
	incident_to_inner : Model, Info, U64, U64, U64 -> Bool
	incident_to_inner = |m, ni, n, layer1, layer2|
		if LayeredFlowGraph.node(m, n).kind == LongEdge {
			LayeredFlowGraph.incoming(m, n).any(
				|e| {
					s = LayeredFlowGraph.source_node(m, e)
					LayeredFlowGraph.node(m, s).kind == LongEdge and (ni.layer.get(s) ?? 0) == layer2 and (ni.layer.get(n) ?? 0) == layer1
				},
			)
		} else {
			False
		}

	## Mark edges crossing an inner segment (type 1 conflicts).
	mark_conflicts : Model, Info -> List(Bool)
	mark_conflicts = |m, ni| {
		count = ni.layers.len()
		var $marked = List.repeat(False, m.edges.len())
		if count >= 3 {
			for i in 1..<(count - 1) {
				# The engine walks layer i + 1 by the size of layer i + 1 while
				# reading nodes of layer i + 1.
				layer = ni.layers.get(i + 1) ?? []
				size_i = (ni.layers.get(i) ?? []).len()
				var $k0 = 0
				var $l = 0
				for l1 in 0..<layer.len() {
					v = layer.get(l1) ?? 0
					inner = LayeredFlowPlace.incident_to_inner(m, ni, v, i + 1, i)
					if l1 == layer.len() - 1 or inner {
						k1 = if inner {
							first = (ni.left.get(v) ?? []).first() ?? { node: 0, edge: 0 }
							ni.index.get(first.node) ?? 0
						} else {
							size_i - 1
						}
						while $l <= l1 {
							vl = layer.get($l) ?? 0
							if !LayeredFlowPlace.incident_to_inner(m, ni, vl, i + 1, i) {
								for u in ni.left.get(vl) ?? [] {
									k = ni.index.get(u.node) ?? 0
									if k < $k0 or k > k1 {
										$marked = $marked.set(u.edge, True) ?? []
									}
								}
							}
							$l = $l + 1
						}
						$k0 = k1
					}
				}
			}
		}
		$marked
	}

	## Port offset of an edge's ports, for blocks.
	port_y : Model, U64 -> F64
	port_y = |m, p| {
		port = LayeredFlowGraph.port(m, p)
		port.y + port.anchor_y
	}

	## The edge connecting two nodes, as the engine finds it.
	edge_between : Model, U64, U64 -> U64
	edge_between = |m, a, b|
		match LayeredFlowGraph.connected(m, a).find_first(|e| LayeredFlowGraph.target_node(m, e) == b or LayeredFlowGraph.source_node(m, e) == b) {
			Ok(e) => e
			Err(_) => LayeredFlowPlace.nil
		}

	new_layout : U64, Bool, Bool -> Layout
	new_layout = |size, down, right| {
		root: List.repeat(0, size).map_with_index(|_, i| i),
		align: List.repeat(0, size).map_with_index(|_, i| i),
		inner: List.repeat(0, size),
		block_size: List.repeat(0, size),
		sink: List.repeat(0, size).map_with_index(|_, i| i),
		shift: List.repeat(if (down) F64.infinity else 0 - F64.infinity, size),
		y: List.repeat(0, size),
		placed: List.repeat(False, size),
		down,
		right,
		su: List.repeat(False, size),
		od: List.repeat(True, size),
	}

	vertical_alignment : Model, Info, Layout -> Layout
	vertical_alignment = |m, ni, bal0| {
		var $align = bal0.align
		var $root = bal0.root
		var $od = bal0.od
		base = { ..bal0, align: [], root: [], od: [] }
		layers = if (base.right) ni.layers else ni.layers.rev()
		for layer in layers {
			nodes = if (base.down) layer else layer.rev()
			var $r = if (base.down) -1 else 2147483647
			for v in nodes {
				neighbors = if (base.right) ni.left.get(v) ?? [] else ni.right.get(v) ?? []
				d = neighbors.len()
				if d > 0 {
					if ($align.get(v) ?? v) == v {
						chosen = LayeredBalance.select_median(
							d,
							base.down,
							$r,
							|index| {
								pair = neighbors.get(index) ?? { node: 0, edge: 0 }
								{ node: pair.node, position: (ni.index.get(pair.node) ?? 0).to_i64_wrap(), blocked: ni.marked.get(pair.edge) ?? False }
							},
						)
						match chosen {
							None => {}
							Some(choice) => {
								root_u = $root.get(choice.node) ?? choice.node
								$align = $align.set(choice.node, v) ?? []
								$root = $root.set(v, root_u) ?? []
								$align = $align.set(v, root_u) ?? []
								od_root = $od.get(root_u) ?? True
								$od = $od.set(root_u, od_root and LayeredFlowGraph.node(m, v).kind == LongEdge) ?? []
								$r = choice.position
							}
						}
					}
				}
			}
		}
		{ ..base, align: $align, root: $root, od: $od }
	}

	inside_block_shift : Model, Info, Layout -> Layout
	inside_block_shift = |m, ni, bal0| {
		var $inner = bal0.inner
		var $block_size = bal0.block_size
		base = { ..bal0, inner: [], block_size: [] }
		# Roots in layer order, as the engine's blocks map keeps them.
		var $roots = []
		var $seen = List.repeat(False, base.root.len())
		for layer in ni.layers {
			for n in layer {
				r = base.root.get(n) ?? n
				if $seen.get(r) == Ok(False) {
					$seen = $seen.set(r, True) ?? []
					$roots = $roots.append(r)
				}
			}
		}
		for root in $roots {
			rn = LayeredFlowGraph.node(m, root)
			var $above = rn.margin.top
			var $below = rn.height + rn.margin.bottom
			$inner = $inner.set(root, 0) ?? []
			var $current = root
			var $guard = 0
			while (base.align.get($current) ?? root) != root and $guard < m.nodes.len() {
				next = base.align.get($current) ?? root
				e = LayeredFlowPlace.edge_between(m, $current, next)
				edge = LayeredFlowGraph.edge(m, e)
				diff = if base.right {
					LayeredFlowPlace.port_y(m, edge.source) - LayeredFlowPlace.port_y(m, edge.target)
				} else {
					LayeredFlowPlace.port_y(m, edge.target) - LayeredFlowPlace.port_y(m, edge.source)
				}
				next_shift = ($inner.get($current) ?? 0) + diff
				$inner = $inner.set(next, next_shift) ?? []
				nn = LayeredFlowGraph.node(m, next)
				$above = $above.max(nn.margin.top - next_shift)
				$below = $below.max(next_shift + nn.height + nn.margin.bottom)
				$current = next
				$guard = $guard + 1
			}
			$current = root
			var $going = True
			$guard = 0
			while $going and $guard <= m.nodes.len() {
				$inner = $inner.set($current, ($inner.get($current) ?? 0) + $above) ?? []
				$current = base.align.get($current) ?? root
				if $current == root {
					$going = False
				}
				$guard = $guard + 1
			}
			$block_size = $block_size.set(root, $above + $below) ?? []
		}
		{ ..base, inner: $inner, block_size: $block_size }
	}

	Compaction : {
		bal : Layout,

		## Class graph: per sink node, outgoing (target, separation) and indegree.
		class_of : List(U64),
		classes : List({ node : U64, out : List({ target : U64, sep : F64 }), indegree : U64, shift : [None, Some(F64)] }),
		finished : List(Bool),
		queue : List({ free : U64, is_root : Bool }),
	}

	class_index : Compaction, U64 -> (Compaction, U64)
	class_index = |c, sink| {
		existing = c.class_of.get(sink) ?? LayeredFlowGraph.nil
		if existing != LayeredFlowGraph.nil {
			(c, existing)
		} else {
			# Sinks are node indices. Allocate this inverse map only
			# when the first constraint crosses two classes.
			indices = if (c.class_of.is_empty()) List.repeat(LayeredFlowGraph.nil, c.finished.len()) else c.class_of
			i = c.classes.len()
			({ ..c, class_of: indices.set(sink, i) ?? [], classes: c.classes.append({ node: sink, out: [], indegree: 0, shift: None }) }, i)
		}
	}

	horizontal_compaction : Model, U64, Info, Layout -> Layout
	horizontal_compaction = |m, g, ni, bal0| {
		size = m.nodes.len()
		down = bal0.down
		inf = if (down) F64.infinity else 0 - F64.infinity
		layers = if (bal0.right) ni.layers else ni.layers.rev()
		spacing = LayeredFlowGraph.graph(m, g).spacing
		var $c = { bal: bal0, class_of: [], classes: [], finished: List.repeat(False, size), queue: [] }
		for layer in layers {
			nodes = if (down) layer else layer.rev()
			for v in nodes {
				if ($c.bal.root.get(v) ?? v) == v {
					$c = LayeredFlowPlace.place_block({ model: m, spacing, info: ni, root: v }, $c)
				}
			}
		}
		# Place classes.
		var $classes = $c.classes
		$c = { ..$c, classes: [] }
		var $queue = []
		for k in 0..<$classes.len() {
			if (($classes.get(k) ?? { node: 0, out: [], indegree: 0, shift: None }).indegree) == 0 {
				$queue = $queue.append(k)
			}
		}
		var $head = 0
		while $head < $queue.len() {
			k = $queue.get($head) ?? 0
			$head = $head + 1
			cls = $classes.get(k) ?? { node: 0, out: [], indegree: 0, shift: None }
			shift = match cls.shift {
				Some(s) => s
				None => 0
			}
			$classes = $classes.set(k, { ..cls, shift: Some(shift) }) ?? []
			for e in cls.out {
				t = $classes.get(e.target) ?? cls
				new_shift = match t.shift {
					None => shift + e.sep
					Some(old) => if (down) old.min(shift + e.sep) else old.max(shift + e.sep)
				}
				left = t.indegree - 1
				$classes = $classes.set(e.target, { ..t, shift: Some(new_shift), indegree: left }) ?? []
				if left == 0 {
					$queue = $queue.append(e.target)
				}
			}
		}
		bal = $c.bal
		var $shift = bal.shift
		var $y = bal.y
		bal_base = { ..bal, shift: [], y: [] }
		$c = { ..$c, bal: bal_base }
		for cls in $classes {
			match cls.shift {
				Some(s) => {
					$shift = $shift.set(cls.node, s) ?? []
				}
				None => {}
			}
		}
		for layer in layers {
			for v in layer {
				r = bal_base.root.get(v) ?? v
				base = $y.get(r) ?? 0
				value = if v == r {
					sink_shift = $shift.get(bal_base.sink.get(v) ?? v) ?? inf
					if ((down and sink_shift < F64.infinity) or (!down and sink_shift > 0 - F64.infinity)) base + sink_shift else base
				} else {
					base
				}
				$y = $y.set(v, value) ?? []
			}
		}
		LayeredFlowPlace.post_process(m, ni, { ..$c, bal: { ..bal_base, shift: $shift, y: $y } })
	}

	place_block : { model : Model, spacing : LayeredFlowGraph.Spacing, info : Info, root : U64 }, Compaction -> Compaction
	place_block = |{ model: m, spacing: spacing_of, info: ni, root }, c0| {
		if c0.bal.placed.get(root) ?? True {
			return c0
		}
		down = c0.bal.down
		initial_threshold = if down {
			0 - F64.infinity
		} else {
			F64.infinity
		}
		# Each root is an index in the node-aligned placement arrays.
		var $c = { ..c0, bal: { ..c0.bal, placed: c0.bal.placed.set(root, True) ?? [], y: c0.bal.y.set(root, 0) ?? [] } }
		var $root = root
		var $current = root
		var $initial = True
		var $thresh = initial_threshold
		var $guard = 0
		var $going = True
		var $stack = []
		# Explicit continuations preserve the recursive depth-first order without
		# retaining node-sized compaction tables in native stack frames.
		while $going or !$stack.is_empty() {
			if !$going {
				frame = $stack.last() ?? crash "pending compaction continuation"
				$stack = $stack.drop_last(1)
				$root = frame.root
				$current = frame.current
				$initial = frame.initial
				$thresh = frame.threshold
				$guard = frame.guard
				$going = True
			}
			index = ni.index.get($current) ?? 0
			layer = ni.layers.get(ni.layer.get($current) ?? 0) ?? []
			has_neighbor = if down {
				index > 0
			} else {
				index + 1 < layer.len()
			}
			neighbor = if has_neighbor {
				layer.get(
					if down {
						index - 1
					} else {
						index + 1
					},
				) ?? 0
			} else {
				$current
			}
			neighbor_root = $c.bal.root.get(neighbor) ?? neighbor
			if has_neighbor and !($c.bal.placed.get(neighbor_root) ?? True) {
				$stack = $stack.append({ root: $root, current: $current, initial: $initial, threshold: $thresh, guard: $guard })
				$root = neighbor_root
				$current = neighbor_root
				$initial = True
				$thresh = initial_threshold
				$guard = 0
				$c = { ..$c, bal: { ..$c.bal, placed: $c.bal.placed.set(neighbor_root, True) ?? [], y: $c.bal.y.set(neighbor_root, 0) ?? [] } }
			} else {
				if has_neighbor {
					(c1, t) = LayeredFlowPlace.threshold(m, $c, $thresh, $root, $current)
					$c = c1
					$thresh = t
					if ($c.bal.sink.get($root) ?? $root) == $root {
						$c = { ..$c, bal: { ..$c.bal, sink: $c.bal.sink.set($root, $c.bal.sink.get(neighbor_root) ?? neighbor_root) ?? [] } }
					}
					bal = $c.bal
					cur = LayeredFlowGraph.node(m, $current)
					nb = LayeredFlowGraph.node(m, neighbor)
					y_of = |x| bal.y.get(x) ?? 0
					inner_of = |x| bal.inner.get(x) ?? 0
					if (bal.sink.get($root) ?? $root) == (bal.sink.get(neighbor_root) ?? neighbor_root) {
						spacing = LayeredFlowPlace.vertical_spacing(spacing_of, cur.kind, nb.kind)
						current_pos = y_of($root)
						new_value = if down {
							pos = y_of(neighbor_root) + inner_of(neighbor) + nb.height + nb.margin.bottom + spacing + cur.margin.top - inner_of($current)
							if ($initial) pos.max($thresh) else current_pos.max(pos.max($thresh))
						} else {
							pos = y_of(neighbor_root) + inner_of(neighbor) - nb.margin.top - spacing - cur.margin.bottom - cur.height - inner_of($current)
							if ($initial) pos.min($thresh) else current_pos.min(pos.min($thresh))
						}
						$initial = False
						$c = { ..$c, bal: { ..bal, y: bal.y.set($root, new_value) ?? [] } }
					} else {
						spacing = spacing_of.node_node
						required = if down {
							y_of($root) + inner_of($current) - cur.margin.top - y_of(neighbor_root) - inner_of(neighbor) - nb.height - nb.margin.bottom - spacing
						} else {
							y_of($root) + inner_of($current) + cur.height + cur.margin.bottom + spacing - (y_of(neighbor_root) + inner_of(neighbor) - nb.margin.top)
						}
						(c2, si) = LayeredFlowPlace.class_index($c, bal.sink.get($root) ?? $root)
						(c3, ti) = LayeredFlowPlace.class_index(c2, bal.sink.get(neighbor_root) ?? neighbor_root)
						source_cls = c3.classes.get(si) ?? { node: 0, out: [], indegree: 0, shift: None }
						# Release the stored reference before extending this class's edge list.
						cleared = c3.classes.set(si, { ..source_cls, out: [] }) ?? []
						c4 = { ..c3, classes: cleared.set(si, { ..source_cls, out: source_cls.out.append({ target: ti, sep: required }) }) ?? [] }
						target_cls = c4.classes.get(ti) ?? crash "missing target class"
						$c = { ..c4, classes: c4.classes.set(ti, { ..target_cls, indegree: target_cls.indegree + 1 }) ?? [] }
					}
				} else {
					(c1, t) = LayeredFlowPlace.threshold(m, $c, $thresh, $root, $current)
					$c = c1
					$thresh = t
				}
				$current = $c.bal.align.get($current) ?? $root
				$guard = $guard + 1
				if $current == $root or $guard > m.nodes.len() {
					$c = { ..$c, finished: $c.finished.set($root, True) ?? [] }
					$going = False
				}
			}
		}
		$c
	}

	## The simple threshold strategy: a block's first and last node look for
	## an edge to an already placed block and straighten it if they can.
	threshold : Model, Compaction, F64, U64, U64 -> (Compaction, F64)
	threshold = |m, c, old, root, current| {
		is_root = root == current
		is_last = (c.bal.align.get(current) ?? root) == root
		if !(is_root or is_last) {
			(c, old)
		} else {
			var $c = c
			var $t = old
			if is_root {
				(c1, b) = LayeredFlowPlace.bound(m, $c, root, True)
				$c = c1
				$t = b
			}
			if !F64.is_finite($t) and is_last {
				(c2, b2) = LayeredFlowPlace.bound(m, $c, current, False)
				$c = c2
				$t = b2
			}
			($c, $t)
		}
	}

	## Pick the edge a block end straightens: returns (has edges, edge).
	pick_edge : Model, Compaction, U64, Bool -> { has_edges : Bool, edge : U64 }
	pick_edge = |m, c, free, is_root| {
		free_root = c.bal.root.get(free) ?? free
		if c.bal.su.get(free_root) ?? False {
			return { has_edges: False, edge: LayeredFlowPlace.nil }
		}
		incoming = is_root == c.bal.right
		only_dummies = c.bal.od.get(free_root) ?? True
		node = LayeredFlowGraph.node(m, free)
		var $has = False
		# The adjacency lists already give the endpoint on this side.
		# Stop at the first usable edge, preserving port and edge order.
		for p in node.ports {
			port = LayeredFlowGraph.port(m, p)
			edges = if (incoming) port.incoming else port.outgoing
			for e in edges {
				other = if (incoming) LayeredFlowGraph.source_node(m, e) else LayeredFlowGraph.target_node(m, e)
				if only_dummies or LayeredFlowGraph.node(m, other).layer != node.layer {
					$has = True
					if c.finished.get(c.bal.root.get(other) ?? other) ?? False {
						return { has_edges: True, edge: e }
					}
				}
			}
		}
		{ has_edges: $has, edge: LayeredFlowPlace.nil }
	}

	bound : Model, Compaction, U64, Bool -> (Compaction, F64)
	bound = |m, c, block_node, is_root| {
		invalid = if (c.bal.down) 0 - F64.infinity else F64.infinity
		pick = LayeredFlowPlace.pick_edge(m, c, block_node, is_root)
		if pick.edge == LayeredFlowPlace.nil and pick.has_edges {
			({ ..c, queue: c.queue.append({ free: block_node, is_root }) }, invalid)
		} else if pick.edge != LayeredFlowPlace.nil {
			edge = LayeredFlowGraph.edge(m, pick.edge)
			left = edge.source
			right = edge.target
			(root_port, other_port) = if is_root {
				if (c.bal.right) (right, left) else (left, right)
			} else if !c.bal.right {
				(right, left)
			} else {
				(left, right)
			}
			bal = c.bal
			other_node = LayeredFlowGraph.port(m, other_port).node
			root_node = LayeredFlowGraph.port(m, root_port).node
			t = (bal.y.get(bal.root.get(other_node) ?? other_node) ?? 0)
				+ (bal.inner.get(other_node) ?? 0)
				+ LayeredFlowPlace.port_y(m, other_port)
				- (bal.inner.get(root_node) ?? 0)
				- LayeredFlowPlace.port_y(m, root_port)
			ln = LayeredFlowGraph.port(m, left).node
			rn = LayeredFlowGraph.port(m, right).node
			# Both ports belong to nodes in this model.
			su1 = bal.su.set(bal.root.get(ln) ?? ln, True) ?? []
			su2 = su1.set(bal.root.get(rn) ?? rn, True) ?? []
			({ ..c, bal: { ..bal, su: su2 } }, t)
		} else {
			(c, invalid)
		}
	}

	post_process : Model, Info, Compaction -> Layout
	post_process = |m, ni, c0| {
		var $c = c0
		var $stack = []
		var $head = 0
		while $head < $c.queue.len() {
			pp = $c.queue.get($head) ?? { free: 0, is_root: False }
			$head = $head + 1
			pick = LayeredFlowPlace.pick_edge(m, $c, pp.free, pp.is_root)
			if pick.edge != LayeredFlowPlace.nil {
				(bal, moved) = LayeredFlowPlace.straighten(m, ni, $c.bal, pp.free, pick.edge)
				$c = { ..$c, bal }
				if !moved {
					$stack = $stack.append({ free: pp.free, edge: pick.edge })
				}
			}
		}
		var $k = $stack.len()
		while $k > 0 {
			$k = $k - 1
			item = $stack.get($k) ?? { free: 0, edge: 0 }
			(bal, _) = LayeredFlowPlace.straighten(m, ni, $c.bal, item.free, item.edge)
			$c = { ..$c, bal }
		}
		$c.bal
	}

	straighten : Model, Info, Layout, U64, U64 -> (Layout, Bool)
	straighten = |m, ni, bal, free, e| {
		edge = LayeredFlowGraph.edge(m, e)
		free_is_source = LayeredFlowGraph.port(m, edge.source).node == free
		fix = if (free_is_source) edge.target else edge.source
		block = if (free_is_source) edge.source else edge.target
		pos = |p| {
			n = LayeredFlowGraph.port(m, p).node
			(bal.y.get(n) ?? 0) + (bal.inner.get(n) ?? 0) + LayeredFlowPlace.port_y(m, p)
		}
		delta = pos(block) - pos(fix)
		block_node = LayeredFlowGraph.port(m, block).node
		if delta > 0 and delta < 1.7976931348623157e308 {
			available = LayeredFlowPlace.space_above(m, ni, bal, block_node, delta)
			(LayeredFlowPlace.shift_block(bal, block_node, 0 - available), available > 0)
		} else if delta < 0 and 0 - delta < 1.7976931348623157e308 {
			available = LayeredFlowPlace.space_below(m, ni, bal, block_node, 0 - delta)
			(LayeredFlowPlace.shift_block(bal, block_node, available), available > 0)
		} else {
			(bal, False)
		}
	}

	shift_block : Layout, U64, F64 -> Layout
	shift_block = |bal, start, delta| {
		var $y = bal.y
		var $current = start
		var $going = True
		var $guard = 0
		while $going and $guard <= $y.len() {
			# Alignment links always refer to nodes in this layout.
			$y = $y.set($current, ($y.get($current) ?? 0) + delta) ?? []
			$current = bal.align.get($current) ?? start
			if $current == start {
				$going = False
			}
			$guard = $guard + 1
		}
		{ ..bal, y: $y }
	}

	min_y : Model, Layout, U64 -> F64
	min_y = |m, bal, n| (bal.y.get(bal.root.get(n) ?? n) ?? 0) + (bal.inner.get(n) ?? 0) - LayeredFlowGraph.node(m, n).margin.top

	max_y : Model, Layout, U64 -> F64
	max_y = |m, bal, n| {
		node = LayeredFlowGraph.node(m, n)
		(bal.y.get(bal.root.get(n) ?? n) ?? 0) + (bal.inner.get(n) ?? 0) + node.height + node.margin.bottom
	}

	space_above : Model, Info, Layout, U64, F64 -> F64
	space_above = |m, ni, bal, block_root, delta| {
		var $available = delta
		var $current = block_root
		var $going = True
		var $guard = 0
		while $going and $guard <= m.nodes.len() {
			$current = bal.align.get($current) ?? block_root
			index = ni.index.get($current) ?? 0
			if index > 0 {
				layer = ni.layers.get(ni.layer.get($current) ?? 0) ?? []
				neighbor = layer.get(index - 1) ?? 0
				spacing = LayeredFlowPlace.vertical_spacing(LayeredFlowGraph.graph(m, LayeredFlowGraph.node(m, $current).graph).spacing, LayeredFlowGraph.node(m, $current).kind, LayeredFlowGraph.node(m, neighbor).kind)
				$available = $available.min(LayeredFlowPlace.min_y(m, bal, $current) - (LayeredFlowPlace.max_y(m, bal, neighbor) + spacing))
			}
			if $current == block_root {
				$going = False
			}
			$guard = $guard + 1
		}
		$available
	}

	space_below : Model, Info, Layout, U64, F64 -> F64
	space_below = |m, ni, bal, block_root, delta| {
		var $available = delta
		var $current = block_root
		var $going = True
		var $guard = 0
		while $going and $guard <= m.nodes.len() {
			$current = bal.align.get($current) ?? block_root
			index = ni.index.get($current) ?? 0
			layer = ni.layers.get(ni.layer.get($current) ?? 0) ?? []
			if index + 1 < layer.len() {
				neighbor = layer.get(index + 1) ?? 0
				spacing = LayeredFlowPlace.vertical_spacing(LayeredFlowGraph.graph(m, LayeredFlowGraph.node(m, $current).graph).spacing, LayeredFlowGraph.node(m, $current).kind, LayeredFlowGraph.node(m, neighbor).kind)
				$available = $available.min(LayeredFlowPlace.min_y(m, bal, neighbor) - (LayeredFlowPlace.max_y(m, bal, $current) + spacing))
			}
			if $current == block_root {
				$going = False
			}
			$guard = $guard + 1
		}
		$available
	}

	layout_size : Info, Layout -> F64
	layout_size = |ni, bal| {
		var $min = F64.infinity
		var $max = 0 - F64.infinity
		for layer in ni.layers {
			for n in layer {
				y = bal.y.get(n) ?? 0
				$min = $min.min(y)
				$max = $max.max(y + (bal.block_size.get(bal.root.get(n) ?? n) ?? 0))
			}
		}
		$max - $min
	}

	feasible : Model, Info, List(F64) -> Bool
	feasible = |m, ni, ys| {
		var $ok = True
		for layer in ni.layers {
			var $pos = 0 - F64.infinity
			for n in layer {
				if $ok {
					node = LayeredFlowGraph.node(m, n)
					y = ys.get(n) ?? 0
					top = y - node.margin.top
					bottom = y + node.height + node.margin.bottom
					if top > $pos and bottom > $pos {
						$pos = y + node.height + node.margin.bottom
					} else {
						$ok = False
					}
				}
			}
		}
		$ok
	}

	## Number a subgraph's ports and edges in traversal order. Storage
	## depends on the size of the subgraph, even for widely scattered IDs.
	Inverse : [
		Dense({ base : U64, shift : U8, locals : List(U64) }),
		Packed({ base : U64, groups : List(Group), locals : List(U64) }),
		Sparse({ sources : List(U64), shift : U8, slots : List(Slot) }),
	]
	Group : { mask : U64, offset : U64 }
	Slot : { mask : U64, index : U64 }

	# Each group stores the IDs present among 64 consecutive values.
	# Count the preceding IDs to find a local index in the packed table.
	packed_index : List(Group), U64 -> U64
	packed_index = |groups, delta| {
		group = groups.get(delta // 64) ?? return LayeredFlowPlace.nil
		bit = (1.U64).shl_wrap((delta % 64).to_u8_wrap())
		if group.mask.bitwise_and(bit) == 0 {
			LayeredFlowPlace.nil
		} else {
			group.offset + group.mask.bitwise_and(bit - 1).count_one_bits().to_u64()
		}
	}

	inverse : List(U64) -> Inverse
	inverse = |sources| {
		n = sources.len()
		first = sources.first() ?? return Dense({ base: 0, shift: 0, locals: [] })
		var $low = first
		var $changed = 0.U64
		var $high = $low
		for id in sources {
			$changed = $changed.bitwise_or(first.bitwise_xor(id))
			$low = $low.min(id)
			$high = $high.max(id)
		}
		# Most subgraphs use a contiguous range in the original model.
		# Limit the range so a sparse group never copies a model-sized table.
		# IDs interleaved with siblings may share low bits. Drop them
		# before sizing the table and check them on each lookup.
		span = $high - $low
		shift = if $changed == 0 {
			0.U8
		} else {
			$changed.count_trailing_zero_bits().to_u8_wrap()
		}
		width = span.shr_zf_wrap(shift)
		if width < 2 * n {
			var $locals = List.repeat(LayeredFlowPlace.nil, width + 1)
			for i in 0..<n {
				id = sources.get(i) ?? crash "missing source"
				$locals = $locals.set((id - $low).shr_zf_wrap(shift), i) ?? []
			}
			return Dense({ base: $low, shift, locals: $locals })
		}
		if span // 64 < n {
			var $groups = List.repeat({ mask: 0.U64, offset: 0.U64 }, span // 64 + 1)
			for id in sources {
				delta = id - $low
				slot = delta // 64
				group = $groups.get(slot) ?? crash "missing placement group"
				mask = group.mask.bitwise_or((1.U64).shl_wrap((delta % 64).to_u8_wrap()))
				$groups = $groups.set(slot, { ..group, mask }) ?? []
			}
			var $offset = 0.U64
			for i in 0..<$groups.len() {
				group = $groups.get(i) ?? crash "missing placement group"
				$groups = $groups.set(i, { ..group, offset: $offset }) ?? []
				$offset = $offset + group.mask.count_one_bits().to_u64()
			}
			var $locals = List.repeat(LayeredFlowPlace.nil, $offset)
			for i in 0..<n {
				id = sources.get(i) ?? crash "missing source"
				# Every source has a bit in the groups above.
				slot = LayeredFlowPlace.packed_index($groups, id - $low)
				$locals = $locals.set(slot, i) ?? []
			}
			return Packed({ base: $low, groups: $groups, locals: $locals })
		}
		LayeredFlowPlace.sparse_inverse(sources, shift)
	}

	# A leaf has mask zero and stores a local index. A branch stores
	# the first of two adjacent slots and a bit to choose between them.
	find_slot : List(Slot), U64, U64, U8 -> U64
	find_slot = |slots, n, source, shift| {
		# Skip bits that cannot distinguish the sources.
		var $slot = source.shr_zf_wrap(shift) % n
		for _ in 0..<65 {
			entry = slots.get($slot) ?? crash "missing placement slot"
			if entry.mask == 0 {
				return $slot
			}
			$slot = if source.bitwise_and(entry.mask) == 0 {
				entry.index
			} else {
				entry.index + 1
			}
		}
		crash "placement branch repeats a bit"
	}

	sparse_inverse : List(U64), U8 -> Inverse
	sparse_inverse = |sources, shift| {
		n = sources.len()
		var $slots = List.with_capacity(2 * n)
		for _ in 0..<n {
			$slots = $slots.append({ mask: 0.U64, index: LayeredFlowPlace.nil })
		}
		for i in 0..<n {
			source = sources.get(i) ?? crash "missing placement index"
			slot = LayeredFlowPlace.find_slot($slots, n, source, shift)
			leaf = $slots.get(slot) ?? crash "missing placement leaf"
			fresh = { mask: 0.U64, index: i }
			if leaf.index == LayeredFlowPlace.nil or sources.get(leaf.index) == Ok(source) {
				$slots = $slots.set(slot, fresh) ?? []
			} else {
				# Split this leaf at a bit where the keys differ. Both keys
				# agree on every bit tested along the ancestor path, so no
				# branch repeats a bit and a lookup tests at most 64 bits.
				previous = sources.get(leaf.index) ?? crash "missing source index"
				difference = source.bitwise_xor(previous)
				mask = (1.U64).shl_wrap((63 - difference.count_leading_zero_bits()).to_u8_wrap())
				$slots = $slots.set(slot, { mask, index: $slots.len() }) ?? []
				$slots = if source.bitwise_and(mask) == 0 {
					$slots.append(fresh).append(leaf)
				} else {
					$slots.append(leaf).append(fresh)
				}
			}
		}
		Sparse({ sources, shift, slots: $slots })
	}

	local_index : Inverse, U64 -> U64
	local_index = |index, source| match index {
		Dense({ base, shift, locals }) => if source < base or source.bitwise_xor(base).bitwise_and((1.U64).shl_wrap(shift) - 1) != 0 {
			LayeredFlowPlace.nil
		} else {
			locals.get((source - base).shr_zf_wrap(shift)) ?? LayeredFlowPlace.nil
		}
		Packed({ base, groups, locals }) => if source < base {
			LayeredFlowPlace.nil
		} else {
			locals.get(LayeredFlowPlace.packed_index(groups, source - base)) ?? LayeredFlowPlace.nil
		}
		Sparse(table) => {
			slot = LayeredFlowPlace.find_slot(table.slots, table.sources.len(), source, table.shift)
			entry = table.slots.get(slot) ?? crash "missing leaf"
			if table.sources.get(entry.index) == Ok(source) {
				entry.index
			} else {
				LayeredFlowPlace.nil
			}
		}
	}

	## The four alignments need only the nodes, ports and edges of this
	## graph. Number them in traversal order and keep the original ordering
	## of ports and incident edges. A graph with a connection outside its
	## layers must use the full model to preserve that connection.
	local_model : Model, U64 -> [Some({ model : Model, sources : List(U64) }), None]
	local_model = |m, g| {
		graph = LayeredFlowGraph.graph(m, g)
		var $node_count = 0.U64
		var $port_count = 0.U64
		for layer in graph.layers {
			$node_count = $node_count + layer.len()
			for n in layer {
				$port_count = $port_count + LayeredFlowGraph.node(m, n).ports.len()
			}
		}
		var $sources = List.with_capacity($node_count)
		var $nodes = List.with_capacity($node_count)
		var $port_sources = List.with_capacity($port_count)
		var $owners = List.with_capacity($port_count)
		var $layers = List.with_capacity(graph.layers.len())
		var $edge_sources = List.with_capacity($port_count)
		for layer in graph.layers {
			var $layer = List.with_capacity(layer.len())
			for source in layer {
				n = $nodes.len()
				node = LayeredFlowGraph.node(m, source)
				var $ids = List.with_capacity(node.ports.len())
				for p in node.ports {
					port = LayeredFlowGraph.port(m, p)
					$port_sources = $port_sources.append(p)
					$ids = $ids.append($owners.len())
					$owners = $owners.append(n)
					for e in port.outgoing {
						$edge_sources = $edge_sources.append(e)
					}
				}
				$sources = $sources.append(source)
				$nodes = $nodes.append({ ..node, ports: $ids, graph: 0 })
				$layer = $layer.append(n)
			}
			$layers = $layers.append($layer)
		}
		port_map = LayeredFlowPlace.inverse($port_sources)
		edge_map = LayeredFlowPlace.inverse($edge_sources)
		var $edges = List.with_capacity($edge_sources.len())
		for e in $edge_sources {
			edge = LayeredFlowGraph.edge(m, e)
			source = LayeredFlowPlace.local_index(port_map, edge.source)
			target = LayeredFlowPlace.local_index(port_map, edge.target)
			if source == LayeredFlowPlace.nil or target == LayeredFlowPlace.nil {
				return None
			}
			$edges = $edges.append({ ..edge, source, target })
		}
		var $remapped = List.with_capacity($port_count)
		for i in 0..<$port_count {
			port = LayeredFlowGraph.port(m, $port_sources.get(i) ?? crash "missing source port")
			node = $owners.get(i) ?? crash "missing port owner"
			incoming = port.incoming.map(|e| LayeredFlowPlace.local_index(edge_map, e))
			if incoming.contains(LayeredFlowPlace.nil) {
				return None
			}
			outgoing = port.outgoing.map(|e| LayeredFlowPlace.local_index(edge_map, e))
			$remapped = $remapped.append({ ..port, node, incoming, outgoing })
		}
		local = { ..graph, layers: $layers, nodes: [] }
		Some({ model: { nodes: $nodes, graphs: [local], ports: $remapped, edges: $edges, loops: [] }, sources: $sources })
	}

	## Brandes and Köpf sets the transverse coordinate of each layered node.
	## Avoid a second model for a single graph or a graph that already
	## covers at least half the diagram. At most two can meet that cutoff.
	brandes_koepf : Model, U64 -> Model
	brandes_koepf = |m0, g| {
		size = LayeredFlowGraph.graph(m0, g).layers.fold(0.U64, |n, layer| n + layer.len())
		if size == 0 {
			return m0
		}
		if size * 2 >= m0.nodes.len() {
			return LayeredFlowPlace.place_graph(m0, g)
		}
		match LayeredFlowPlace.local_model(m0, g) {
			None => LayeredFlowPlace.place_graph(m0, g)
			Some(local) => {
				placed = LayeredFlowPlace.place_graph(local.model, 0)
				var $m = m0
				for i in 0..<local.sources.len() {
					source = local.sources.get(i) ?? crash "missing node index"
					y = LayeredFlowGraph.node(placed, i).y
					$m = LayeredFlowGraph.set_node($m, source, { ..LayeredFlowGraph.node($m, source), y })
				}
				$m
			}
		}
	}

	place_graph : Model, U64 -> Model
	place_graph = |m0, g| {
		ni = LayeredFlowPlace.info(m0, g)
		size = m0.nodes.len()
		kinds = [{ down: True, right: True }, { down: False, right: True }, { down: True, right: False }, { down: False, right: False }]
		aligned = kinds.map(
			|k| {
				bal = LayeredFlowPlace.vertical_alignment(m0, ni, LayeredFlowPlace.new_layout(size, k.down, k.right))
				LayeredFlowPlace.inside_block_shift(m0, ni, bal)
			},
		)
		layouts = aligned.map(|bal| LayeredFlowPlace.horizontal_compaction(m0, g, ni, bal))
		# Positions per layout: block position plus inner shift.
		positions = layouts.map(|bal| List.repeat(0, size).map_with_index(|_, n| (bal.y.get(n) ?? 0) + (bal.inner.get(n) ?? 0)))
		widths = layouts.map(|bal| LayeredFlowPlace.layout_size(ni, bal))
		var $min_layout = 0
		for i in 0..<widths.len() {
			if (widths.get($min_layout) ?? 0) > (widths.get(i) ?? 0) {
				$min_layout = i
			}
		}
		all_nodes = ni.layers.fold([], |acc, l| acc.concat(l))
		extent = |ys| {
			var $lo = 2147483647.0
			var $hi = -2147483648.0
			for n in all_nodes {
				y = ys.get(n) ?? 0
				$lo = $lo.min(y)
				$hi = $hi.max(y + LayeredFlowGraph.node(m0, n).height)
			}
			{ lo: $lo, hi: $hi }
		}
		extents = positions.map(extent)
		base = extents.get($min_layout) ?? { lo: 0, hi: 0 }
		shifts = extents.map_with_index(|e, i| if ((kinds.get(i) ?? { down: True, right: True }).down) base.lo - e.lo else base.hi - e.hi)
		shifted = |i, n| ((positions.get(i) ?? []).get(n) ?? 0) + (shifts.get(i) ?? 0)
		var $balanced = List.repeat(0, size)
		for n in all_nodes {
			value = LayeredBalance.middle_mean(shifted(0, n), shifted(1, n), shifted(2, n), shifted(3, n))
			$balanced = $balanced.set(n, value) ?? []
		}
		chosen = if LayeredFlowPlace.feasible(m0, ni, $balanced) {
			$balanced
		} else {
			# The narrowest feasible alignment, else the first.
			var $best = None
			for i in 0..<positions.len() {
				ys = positions.get(i) ?? []
				if LayeredFlowPlace.feasible(m0, ni, ys) {
					w = widths.get(i) ?? 0
					$best = match $best {
						None => Some({ ys, w })
						Some(b) => if (b.w > w) Some({ ys, w }) else Some(b)
					}
				}
			}
			match $best {
				Some(b) => b.ys
				None => positions.first() ?? []
			}
		}
		var $m = m0
		for n in all_nodes {
			$m = LayeredFlowGraph.set_node($m, n, { ..LayeredFlowGraph.node($m, n), y: chosen.get(n) ?? 0 })
		}
		$m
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

## Test helper: the drawing's graph of `text`, layered, ordered and with
## nodes placed across the flow.
test_placed : Str -> { setup : LayeredFlowImport.Setup, model : LayeredFlowGraph.Model }
test_placed = |text| {
	setup = test_setup(text)
	m0 = setup.model
	m1 = LayeredFlowLayers.prepare(m0, 0, LayeredFlowLayers.features(m0, 0, False))
	m2 = LayeredFlowOrder.minimize(m1, True)
	m3 = LayeredFlowPlace.prepare(m2, 0, False)
	{ setup, model: LayeredFlowPlace.brandes_koepf(m3, 0) }
}

## Balanced placement of a diamond: the fan's middle node lines up with both
## ends, the others 81 either side. Recorded: ELK places a, b, c, d, e at
## y 93, 12, 93, 174, 93.
expect {
	r = test_placed("flowchart LR\n    a --> b\n    a --> c\n    a --> d\n    b --> e\n    c --> e\n    d --> e\n")
	y = |i| LayeredFlowGraph.node(r.model, r.setup.node_of.get(i) ?? 0).y
	y(1) - y(0) == -81 and y(2) == y(0) and y(3) - y(0) == 81 and y(4) == y(0)
}

## Ports spread evenly along a side between its margins. Recorded: ELK
## puts a's two ports 17 and 24 below its top (a node 41 high).
expect {
	r = test_placed("flowchart LR\n    a --> d\n    b --> c\n    a --> c\n    b --> d\n")
	m = r.model
	a = LayeredFlowGraph.node(m, r.setup.node_of.get(0) ?? 0)
	ys = a.ports.map(|p| LayeredFlowGraph.port(m, p).y)
	LayeredFlowGraph.sort_by(ys, |p, q| if (p < q) -1 else if (p > q) 1 else 0) == [17, 24]
}

## A lone port on a side too short for the ports' margins sits just inside
## the margin rather than in the middle. Recorded: ELK puts the port of an
## empty subgraph (a box of no size) 10 along its side.
expect {
	r = test_placed("flowchart TD\n    a --> e\n    subgraph e [E]\n    end\n")
	m = r.model
	e = LayeredFlowGraph.node(m, r.setup.group_node.get(0) ?? 0)
	e.ports.map(|p| LayeredFlowGraph.port(m, p).y) == [10]
}

## Oracle regression: multiline-flow's 497.484375px title overhangs the
## actual 479px ELK container by 9.2421875px on each side. Those margins
## belong to placement, before balancing and root bounds are computed.
expect
	[Down, Up, Right, Left].all(
		|direction| {
			vertical = match direction {
				Down | Up => True
				_ => False
			}
			node = {
				..LayeredFlowGraph.blank_node,
				nested: 1,
				width: if vertical {
					507.484375
				} else {
					479
				},
				height: if vertical {
					479
				} else {
					507.484375
				},
			}
			outer = { ..LayeredFlowGraph.blank_graph, direction, layers: [[0]], nodes: [0] }
			inner = { ..LayeredFlowGraph.blank_graph, direction: Down, parent: 0, title_width: 15.021484375, title_height: 497.484375 }
			m = { graphs: [outer, inner], nodes: [node], ports: [], edges: [], loops: [] }
			margin = LayeredFlowGraph.node(LayeredFlowPlace.margins(m, 0), 0).margin
			if vertical {
				margin == { top: 9.2421875, bottom: 9.2421875, left: 0, right: 0 }
			} else {
				margin == { top: 0, bottom: 0, left: 9.2421875, right: 9.2421875 }
			}
		},
	)

## An unpainted note-group title has no width and reserves no ink margin.
expect {
	node = { ..LayeredFlowGraph.blank_node, nested: 1, width: 100, height: 100 }
	outer = { ..LayeredFlowGraph.blank_graph, direction: Down, layers: [[0]], nodes: [0] }
	inner = { ..LayeredFlowGraph.blank_graph, direction: Down, parent: 0, title_width: 20, title_height: 0 }
	m = { graphs: [outer, inner], nodes: [node], ports: [], edges: [], loops: [] }
	LayeredFlowGraph.node(LayeredFlowPlace.margins(m, 0), 0).margin == LayeredFlowGraph.no_box
}

## The local alignment uses the same port order as the full diagram.
## Unrelated nodes and geometry survive the scatter back to source indices.
expect {
	setup = test_setup("flowchart LR\n    a --> b\n    a --> c\n    a --> d\n    b --> e\n    c --> e\n    d --> e\n")
	layered = LayeredFlowLayers.prepare(setup.model, 0, LayeredFlowLayers.features(setup.model, 0, False))
	ordered = LayeredFlowOrder.minimize(layered, True)
	m = LayeredFlowPlace.prepare(ordered, 0, False)
	siblings = List.repeat({ ..LayeredFlowGraph.blank_node, graph: 1, y: 173 }, m.nodes.len() + 1)
	input = { ..m, nodes: m.nodes.concat(siblings), graphs: m.graphs.append(LayeredFlowGraph.blank_graph) }
	match LayeredFlowPlace.local_model(input, 0) {
		None => False
		Some(local) =>
			local.model.nodes.len() == m.nodes.len()
				and LayeredFlowPlace.brandes_koepf(input, 0) == LayeredFlowPlace.place_graph(input, 0)
	}
}

## Equal destinations keep port order in both sorted and unsorted inputs.
## Neither a loop nor another edge in the source layer is a neighbour.
expect {
	source = { ..LayeredFlowGraph.blank_node, layer: 0, ports: [0, 1] }
	target = { ..LayeredFlowGraph.blank_node, layer: 1 }
	port = |n| { ..LayeredFlowGraph.blank_port, node: n }
	edge = |p, q| { ..LayeredFlowGraph.blank_edge, source: p, target: q }
	model = {
		graphs: [LayeredFlowGraph.blank_graph],
		nodes: [source, target, target, { ..LayeredFlowGraph.blank_node, layer: 0 }],
		ports: [{ ..port(0), outgoing: [3, 2, 1] }, { ..port(0), outgoing: [0, 4] }, port(1), port(2), port(3)],
		edges: [edge(1, 3), edge(0, 2), edge(0, 4), edge(0, 0), edge(1, 2)],
		loops: [],
	}
	a = { node: 1, edge: 1 }
	b = { node: 2, edge: 0 }
	c = { node: 1, edge: 4 }
	LayeredFlowPlace.neighbours(model, 0, [0, 0, 0, 1], False) == [a, b, c] and LayeredFlowPlace.neighbours(model, 0, [0, 1, 0, 1], False) == [b, a, c]
}

# Repeated IDs keep the last local index. Missing edge and port IDs
# signal a connection outside the layers, even just past a packed group.
expect {
	check = |sources, queries, expected| {
		index = LayeredFlowPlace.inverse(sources)
		queries.map(|id| LayeredFlowPlace.local_index(index, id)) == expected
	}
	absent = LayeredFlowPlace.nil
	check([], [0], [absent])
		and check([10, 12, 10], [9, 10, 11, 12, 13], [absent, 2, absent, 1, absent])
		and check([65, 33, 17, 49], [16, 17, 18, 33, 48, 49, 65, 81], [absent, 2, absent, 1, absent, 3, 0, absent])
		and check([75, 11, 74, 139, 75], [10, 11, 73, 74, 75, 76, 138, 139, 140, 300], [absent, 1, absent, 2, 4, absent, absent, 3, absent, absent])
		and check([5, 300, 900, 5], [4, 5, 300, 301, 900], [absent, 3, 1, absent, 2])
}

# Nearly all sparse IDs land in one initial bucket. Splitting leaves
# must preserve the original traversal order and reject misses.
expect {
	ids = List.repeat(0, 128).map_with_index(|_, i| i)
	sources = ids.map(
		|i| if i == 0 {
			1
		} else {
			((i * 59) % 128).shl_wrap(39)
		},
	)
	index = LayeredFlowPlace.inverse(sources)
	sources.map(|id| LayeredFlowPlace.local_index(index, id)) == ids
		and LayeredFlowPlace.local_index(index, (128.U64).shl_wrap(39)) == LayeredFlowPlace.nil
}
