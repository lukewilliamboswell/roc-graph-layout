import LayeredFlowImport
import LayeredFlowFixtures
import LayeredFlowGraph
import LayeredFlowLoops
import LayeredFlowSimplex

## The first half of laying out one graph, as the layered solver does
## it: edges closing a cycle are turned around (found depth first), edge
## labels become nodes of their own, nodes get layers by network simplex,
## hierarchical port dummies go to separate first and last layers, edges
## spanning several layers get one dummy node per layer, every port gets a
## side, and nodes and ports are put in the order the diagram declared them.
LayeredFlowLayers :: {}.{

	Model : LayeredFlowGraph.Model

	nil : U64
	nil = LayeredFlowGraph.nil

	## Which optional steps a graph runs, from what it contains.
	Features : { self_loops : Bool, center_labels : Bool, external_ports : Bool, non_free_ports : Bool, model_order : Bool, vertical : Bool }

	features : Model, U64, Bool -> Features
	features = |m, g, vertical| {
		graph = LayeredFlowGraph.graph(m, g)
		nodes = graph.nodes
		edges_of = |n| LayeredFlowGraph.outgoing(m, n)
		{
			self_loops: nodes.any(|n| edges_of(n).any(|e| LayeredFlowGraph.is_self_loop(m, e))),
			center_labels: nodes.any(|n| edges_of(n).any(|e| !LayeredFlowGraph.edge(m, e).labels.is_empty())),
			external_ports: graph.external_ports,
			non_free_ports: nodes.any(|n| LayeredFlowGraph.node(m, n).port_constraints != FreePorts),
			model_order: graph.model_order_nodes,
			vertical,
		}
	}

	## Run every step up to (not including) ordering nodes within layers.
	prepare : Model, U64, Features -> Model
	prepare = |m0, g, f| {
		m1 = LayeredFlowLayers.constraint_reverser(m0, g)
		m2 = LayeredFlowLayers.break_cycles(m1, g)
		m3 = if (f.center_labels) LayeredFlowLayers.insert_label_dummies(m2, g, f.vertical) else m2
		looped = if (f.self_loops) LayeredFlowLoops.hide(m3, g) else m3
		hidden = LayeredFlowLayers.hide_separate(looped, g)
		m4 = LayeredFlowLayers.layer(hidden, g)
		m5 = LayeredFlowLayers.restore_constraints(m4, g)
		m6 = LayeredFlowLayers.split_long_edges(m5, g)
		m7 = LayeredFlowLayers.port_sides(m6, g)
		m8 = if (f.non_free_ports) LayeredFlowLayers.inverted_ports(m7, g) else m7
		m9 = LayeredFlowLayers.sort_port_lists(m8, g)
		if (f.model_order) LayeredFlowLayers.sort_by_model_order(m9, g) else m9
	}

	layer_of : Model, U64 -> U64
	layer_of = |m, n| LayeredFlowGraph.node(m, n).layer

	## Put a node at the end of a layer, taking it out of its old one.
	set_layer : Model, U64, U64 -> Model
	set_layer = |m, n, l| {
		node = LayeredFlowGraph.node(m, n)
		g = node.graph
		graph = LayeredFlowGraph.graph(m, g)
		m0 = LayeredFlowGraph.set_graph(m, g, { ..graph, layers: [] })
		removed = if node.layer < graph.layers.len() {
			graph.layers.set(node.layer, LayeredFlowGraph.without(graph.layers.get(node.layer) ?? [], n)) ?? []
		} else {
			graph.layers
		}
		added = if l < removed.len() {
			removed.set(l, (removed.get(l) ?? []).append(n)) ?? []
		} else {
			removed
		}
		m1 = LayeredFlowGraph.set_graph(m0, g, { ..graph, layers: added })
		LayeredFlowGraph.set_node(m1, n, { ..node, layer: l })
	}

	## Renumber the nodes' layer fields after layers were added or removed.
	renumber : Model, U64 -> Model
	renumber = |m, g| {
		var $m = m
		layers = LayeredFlowGraph.graph(m, g).layers
		for l in 0..<layers.len() {
			for n in layers.get(l) ?? [] {
				$m = LayeredFlowGraph.set_node($m, n, { ..LayeredFlowGraph.node($m, n), layer: l })
			}
		}
		$m
	}

	# ---------------------------------------------------------------- reversal

	constraint_reverser : Model, U64 -> Model
	constraint_reverser = |m0, g| {
		var $m = m0
		nodes = LayeredFlowGraph.graph(m0, g).nodes
		var $remaining = []
		for n in nodes {
			lc = LayeredFlowGraph.node($m, n).layer_constraint
			match lc {
				First | FirstSeparate => {
					$m = LayeredFlowLayers.reverse_edges($m, n, lc, False, True)
				}
				Last | LastSeparate => {
					$m = LayeredFlowLayers.reverse_edges($m, n, lc, True, False)
				}
				Free => {
					$remaining = $remaining.append(n)
				}
			}
		}
		for n in $remaining {
			node = LayeredFlowGraph.node($m, n)
			if node.port_constraints != FreePorts and !node.ports.is_empty() {
				m = $m
				all_reversed = node.ports.all(
					|p| {
						port = LayeredFlowGraph.port(m, p)
						flow = LayeredFlowGraph.net_flow(port)
						inverted = (port.side == East and flow > 0) or (port.side == West and flow < 0)
						inverted
							and port.outgoing.all(
								|e|
									match LayeredFlowGraph.node(m, LayeredFlowGraph.target_node(m, e)).layer_constraint {
										Last | LastSeparate => False
										_ => True
									},
							)
							and port.incoming.all(
								|e|
									match LayeredFlowGraph.node(m, LayeredFlowGraph.source_node(m, e)).layer_constraint {
										First | FirstSeparate => False
										_ => True
									},
							)
					},
				)
				if all_reversed {
					$m = LayeredFlowLayers.reverse_edges($m, n, Free, True, True)
				}
			}
		}
		$m
	}

	## Turn around a node's outgoing (`outs`) and incoming (`ins`) edges where
	## allowed.
	reverse_edges : Model, U64, LayeredFlowGraph.LayerConstraint, Bool, Bool -> Model
	reverse_edges = |m0, n, lc, outs, ins| {
		var $m = m0
		for p in LayeredFlowGraph.node(m0, n).ports {
			if outs {
				for e in LayeredFlowGraph.port($m, p).outgoing {
					edge = LayeredFlowGraph.edge($m, e)
					target = LayeredFlowGraph.node($m, LayeredFlowGraph.port($m, edge.target).node)
					ok = !edge.reversed and !(lc == Last and target.kind == Label) and target.layer_constraint != LastSeparate
					if ok {
						$m = LayeredFlowGraph.reverse($m, e)
					}
				}
			}
			if ins {
				for e in LayeredFlowGraph.port($m, p).incoming {
					edge = LayeredFlowGraph.edge($m, e)
					source = LayeredFlowGraph.node($m, LayeredFlowGraph.port($m, edge.source).node)
					ok = !edge.reversed and !(lc == First and source.kind == Label) and source.layer_constraint != FirstSeparate
					if ok {
						$m = LayeredFlowGraph.reverse($m, e)
					}
				}
			}
		}
		$m
	}

	## Depth-first cycle breaking: walks from nodes without incoming edges, in
	## node order, then from any node not reached, following outgoing edges in
	## port order; an edge to a node on the current walk is turned around.
	break_cycles : Model, U64 -> Model
	break_cycles = |m0, g| {
		nodes = LayeredFlowGraph.graph(m0, g).nodes
		count = nodes.len()
		# Index larger graphs once. Keep a small subgraph independent of
		# the total diagram size when its node indices are sparse.
		slots = if m0.nodes.len() <= count * 4 {
			nodes.fold_with_index(List.repeat(count, m0.nodes.len()), |table, node, i| table.set(node, i) ?? [])
		} else {
			[]
		}
		slot = |n| if slots.is_empty() {
			nodes.find_first_index(|x| x == n) ?? count
		} else {
			slots.get(n) ?? count
		}
		sources = nodes.keep_if(|n| LayeredFlowGraph.incoming(m0, n).is_empty())
		var $visited = List.repeat(False, count)
		var $active = List.repeat(False, count)
		var $reverse = []
		starts = sources.concat(nodes)
		for start in starts {
			if !($visited.get(slot(start)) ?? True) {
				$visited = $visited.set(slot(start), True) ?? []
				$active = $active.set(slot(start), True) ?? []
				var $stack = [{ node: start, edges: LayeredFlowGraph.outgoing(m0, start), next: 0 }]
				while !$stack.is_empty() {
					top = $stack.last() ?? { node: start, edges: [], next: 0 }
					if top.next >= top.edges.len() {
						$active = $active.set(slot(top.node), False) ?? []
						$stack = $stack.drop_last(1)
					} else {
						$stack = $stack.set($stack.len() - 1, { ..top, next: top.next + 1 }) ?? []
						e = top.edges.get(top.next) ?? 0
						if !LayeredFlowGraph.is_self_loop(m0, e) {
							t = LayeredFlowGraph.target_node(m0, e)
							if $active.get(slot(t)) ?? False {
								$reverse = $reverse.append(e)
							} else if !($visited.get(slot(t)) ?? True) {
								$visited = $visited.set(slot(t), True) ?? []
								$active = $active.set(slot(t), True) ?? []
								$stack = $stack.append({ node: t, edges: LayeredFlowGraph.outgoing(m0, t), next: 0 })
							}
						}
					}
				}
			}
		}
		var $m = m0
		for e in $reverse {
			$m = LayeredFlowGraph.reverse($m, e)
		}
		if $reverse.is_empty() {
			$m
		} else {
			LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), cyclic: True })
		}
	}

	# ---------------------------------------------------------------- labels

	## Split an edge at a new dummy node: the edge now ends at the dummy, and
	## a copy runs from the dummy to the old end. Returns the new edge.
	split_edge : Model, U64, U64 -> (Model, U64)
	split_edge = |m0, e, dummy| {
		edge = LayeredFlowGraph.edge(m0, e)
		old_target = edge.target
		thickness = edge.thickness.max(0)
		port_y = LayeredFlowGraph.floor(thickness)
		d0 = LayeredFlowGraph.node(m0, dummy)
		m1 = LayeredFlowGraph.set_node(m0, dummy, { ..d0, height: thickness })
		(m2, input) = LayeredFlowGraph.add_port(m1, dummy, West)
		m3 = LayeredFlowGraph.set_port(m2, input, { ..LayeredFlowGraph.port(m2, input), y: LayeredFlowGraph.floor(port_y / 2) })
		(m4, output) = LayeredFlowGraph.add_port(m3, dummy, East)
		m5 = LayeredFlowGraph.set_port(m4, output, { ..LayeredFlowGraph.port(m4, output), y: LayeredFlowGraph.floor(port_y / 2) })
		m6 = LayeredFlowGraph.set_target(m5, e, input)
		(m7, new_edge) = LayeredFlowGraph.add_edge(m6, { ..LayeredFlowGraph.edge(m6, e), source: output, target: old_target, labels: [], bends: [] })
		# The dummy remembers which ports the whole edge runs between.
		source_node = LayeredFlowGraph.node(m7, LayeredFlowGraph.port(m7, LayeredFlowGraph.edge(m7, e).source).node)
		target_node = LayeredFlowGraph.node(m7, LayeredFlowGraph.port(m7, old_target).node)
		d = LayeredFlowGraph.node(m7, dummy)
		ends = if source_node.kind == LongEdge {
			{ source: source_node.long_edge_source, target: source_node.long_edge_target, labels: source_node.has_label_dummies }
		} else if source_node.kind == Label {
			{ source: source_node.long_edge_source, target: source_node.long_edge_target, labels: True }
		} else if target_node.kind == Label {
			{ source: target_node.long_edge_source, target: target_node.long_edge_target, labels: True }
		} else {
			{ source: LayeredFlowGraph.edge(m7, e).source, target: old_target, labels: d.has_label_dummies }
		}
		(LayeredFlowGraph.set_node(m7, dummy, { ..d, long_edge_source: ends.source, long_edge_target: ends.target, has_label_dummies: ends.labels }), new_edge)
	}

	## Each labelled edge gets a node in its middle that carries its label.
	insert_label_dummies : Model, U64, Bool -> Model
	insert_label_dummies = |m0, g, vertical| {
		var $m = m0
		var $new = []
		spacing = LayeredFlowGraph.graph(m0, g).spacing
		for n in LayeredFlowGraph.graph(m0, g).nodes {
			for e in LayeredFlowGraph.outgoing($m, n) {
				edge = LayeredFlowGraph.edge($m, e)
				if !LayeredFlowGraph.is_self_loop($m, e) and !edge.labels.is_empty() {
					thickness = edge.thickness.max(0)
					(m1, dummy) = LayeredFlowGraph.add_loose_node($m, { ..LayeredFlowGraph.blank_node, graph: g, kind: Label, origin: EdgeDummy(edge.origin), port_constraints: FixedPos, long_edge_source: edge.source, long_edge_target: edge.target })
					(m2, _) = LayeredFlowLayers.split_edge(m1, e, dummy)
					d = LayeredFlowGraph.node(m2, dummy)
					var $w = d.width
					var $h = d.height
					for label in edge.labels {
						if vertical {
							$w = $w + label.width + spacing.label_label
							$h = $h.max(label.height)
						} else {
							$w = $w.max(label.width)
							$h = $h + label.height + spacing.label_label
						}
					}
					(fw, fh) = if vertical {
						($w - spacing.label_label, $h + spacing.edge_label + thickness)
					} else {
						($w, $h + spacing.edge_label - spacing.label_label + thickness)
					}
					m3 = LayeredFlowGraph.set_node(m2, dummy, { ..d, width: fw, height: fh, labels: edge.labels })
					$m = LayeredFlowGraph.set_edge(m3, e, { ..LayeredFlowGraph.edge(m3, e), labels: [] })
					$new = $new.append(dummy)
				}
			}
		}
		graph = LayeredFlowGraph.graph($m, g)
		LayeredFlowGraph.set_graph($m, g, { ..graph, nodes: graph.nodes.concat($new) })
	}

	# ---------------------------------------------------------------- layering

	## Take nodes in separate first or last layers out of the graph while
	## layering: their edges keep only the end inside the graph.
	hide_separate : Model, U64 -> Model
	hide_separate = |m0, g| {
		graph = LayeredFlowGraph.graph(m0, g)
		var $m = m0
		var $kept = []
		var $hidden = []
		# Use graph-local indices for small groups and direct node
		# indices otherwise. Allocate only when a free node is touched.
		local = graph.nodes.len() <= 32 and graph.nodes.len() * 4 < m0.nodes.len()
		size = if local {
			graph.nodes.len()
		} else {
			m0.nodes.len()
		}
		var $connections = []
		for n in graph.nodes {
			node = LayeredFlowGraph.node($m, n)
			match node.layer_constraint {
				FirstSeparate | LastSeparate => {
					$hidden = $hidden.append(n)
					for e in LayeredFlowGraph.connected($m, n) {
						edge = LayeredFlowGraph.edge($m, e)
						outgoing = LayeredFlowGraph.port($m, edge.source).node == n
						opposite_port = if (outgoing) edge.target else edge.source
						$m = if (outgoing) LayeredFlowGraph.set_target($m, e, LayeredFlowLayers.nil) else LayeredFlowGraph.set_source($m, e, LayeredFlowLayers.nil)
						$m = LayeredFlowGraph.set_edge($m, e, { ..LayeredFlowGraph.edge($m, e), original_opposite: opposite_port })
						opposite = LayeredFlowGraph.port($m, opposite_port).node
						on = LayeredFlowGraph.node($m, opposite)
						if on.layer_constraint == Free {
							bit : U64
							bit = if (node.layer_constraint == FirstSeparate) 1 else 2
							if $connections.is_empty() {
								$connections = List.repeat({ value: 0.U64, remaining: 0.U64 }, size)
							}
							i = if local {
								graph.nodes.find_first_index(|id| id == opposite) ?? crash "free node in graph"
							} else {
								opposite
							}
							old = $connections.get(i) ?? crash "free node index"
							# Count remaining ends after the first detachment.
							# Subsequent detachments each remove exactly one.
							remaining = if old.value == 0 {
								m = $m
								on.ports.fold(0.U64, |deg, p| deg + LayeredFlowGraph.degree(LayeredFlowGraph.port(m, p)))
							} else {
								old.remaining - 1
							}
							value = old.value.bitwise_or(bit)
							$connections = $connections.set(i, { value, remaining }) ?? []
							if remaining == 0 {
								if value == 1 {
									$m = LayeredFlowGraph.set_node($m, opposite, { ..on, layer_constraint: First })
								} else if value == 2 {
									$m = LayeredFlowGraph.set_node($m, opposite, { ..on, layer_constraint: Last })
								}
							}
						}
					}
				}
				_ => {
					$kept = $kept.append(n)
				}
			}
		}
		LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), nodes: $kept, hidden: $hidden })
	}

	## Layers by network simplex, component by component.
	layer : Model, U64 -> Model
	layer = |m0, g| {
		nodes = LayeredFlowGraph.graph(m0, g).nodes
		if nodes.is_empty() {
			m0
		} else {
			count = nodes.len()
			# For small groups, bounded local searches avoid building two
			# tables the size of the entire diagram for each group.
			local = count <= 32 and count * 4 < m0.nodes.len()
			var $slots = List.repeat(
				count,
				if local {
					0
				} else {
					m0.nodes.len()
				},
			)
			for i in 0..<count {
				n = nodes.get(i) ?? 0
				if n < $slots.len() {
					$slots = $slots.set(n, i) ?? []
				}
			}
			slots = $slots
			slot = |n| if local {
				nodes.find_first_index(|x| x == n) ?? count
			} else {
				slots.get(n) ?? count
			}
			# Connected components, depth first in port order.
			var $visited = List.repeat(False, count)
			var $components = []
			for n in nodes {
				if !($visited.get(slot(n)) ?? True) {
					var $component = []
					$visited = $visited.set(slot(n), True) ?? []
					var $stack = [{ node: n, edges: LayeredFlowLayers.port_edges(m0, n), next: 0 }]
					$component = $component.append(n)
					while !$stack.is_empty() {
						top = $stack.last() ?? { node: n, edges: [], next: 0 }
						if top.next >= top.edges.len() {
							$stack = $stack.drop_last(1)
						} else {
							$stack = $stack.set($stack.len() - 1, { ..top, next: top.next + 1 }) ?? []
							pe = top.edges.get(top.next) ?? { port: 0, edge: 0 }
							edge = LayeredFlowGraph.edge(m0, pe.edge)
							opposite_port = if (edge.source == pe.port) edge.target else edge.source
							o = LayeredFlowGraph.port(m0, opposite_port).node
							if !($visited.get(slot(o)) ?? True) {
								$visited = $visited.set(slot(o), True) ?? []
								$component = $component.append(o)
								$stack = $stack.append({ node: o, edges: LayeredFlowLayers.port_edges(m0, o), next: 0 })
							}
						}
					}
					$components = if ($components.is_empty()) [$component] else if (($components.first() ?? []).len() < $component.len()) [$component].concat($components) else $components.append($component)
				}
			}
			var $m = m0
			var $previous = []
			iteration_factor = 7 * 4
			# Each node's place in its component, by node index.
			var $component_slots = List.repeat(0, slots.len())
			for component in $components {
				for i in 0..<component.len() {
					n = component.get(i) ?? 0
					if n < $component_slots.len() {
						$component_slots = $component_slots.set(n, i) ?? []
					}
				}
			}
			component_slots = $component_slots

			# Nodes join the end of their layer in the order the solutions
			# list them; the layers are built once at the end.
			var $placed = []
			var $sizes = LayeredFlowGraph.graph(m0, g).layers.map(|l| l.len())
			for component in $components {
				# The walk follows edges in both directions, so every
				# edge we emit has both endpoints in this component.
				cslot = |n| if local {
					component.find_first_index(|x| x == n) ?? crash "component index"
				} else {
					component_slots.get(n) ?? 0
				}
				var $edges = []
				for n in component {
					for e in LayeredFlowGraph.outgoing($m, n) {
						if !LayeredFlowGraph.is_self_loop($m, e) {
							$edges = $edges.append({ source: cslot(n), target: cslot(LayeredFlowGraph.target_node($m, e)), weight: 1, delta: 1 })
						}
					}
				}
				limit = iteration_factor * (component.len().to_f64().sqrt().floor_to_u64_try() ?? 0)
				solution = LayeredFlowSimplex.solve({ node_count: component.len(), edges: $edges, iteration_limit: limit, balance: True, previous: $previous })
				for i in solution.order {
					n = component.get(i) ?? 0
					l = (solution.layers.get(i) ?? 0).max(0).to_u64_wrap()
					while $sizes.len() <= l {
						$sizes = $sizes.append(0)
					}
					$sizes = $sizes.set(l, ($sizes.get(l) ?? 0) + 1) ?? []
					$placed = $placed.append({ node: n, layer: l })
					$m = LayeredFlowGraph.set_node($m, n, { ..LayeredFlowGraph.node($m, n), layer: l })
				}
				if $components.len() > 1 {
					$previous = $sizes
				}
			}
			# Bucket by layer, keeping the order within each.
			by_layer = LayeredFlowGraph.sort_by($placed, |a, b| if (a.layer < b.layer) -1 else if (a.layer > b.layer) 1 else 0)
			old = LayeredFlowGraph.graph($m, g).layers
			var $layers = []
			var $k = 0
			for l in 0..<$sizes.len() {
				var $layer = old.get(l) ?? []
				while $k < by_layer.len() and (by_layer.get($k) ?? { node: 0, layer: 0 }).layer == l {
					$layer = $layer.append((by_layer.get($k) ?? { node: 0, layer: 0 }).node)
					$k = $k + 1
				}
				$layers = $layers.append($layer)
			}
			LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), nodes: [], layers: $layers })
		}
	}

	## A node's edges by port: each port's incoming then outgoing edges.
	port_edges : Model, U64 -> List({ port : U64, edge : U64 })
	port_edges = |m, n|
		LayeredFlowGraph.node(m, n).ports.fold(
			[],
			|acc, p| {
				port = LayeredFlowGraph.port(m, p)
				acc.concat(port.incoming.map(|e| { port: p, edge: e })).concat(port.outgoing.map(|e| { port: p, edge: e }))
			},
		)

	## Move first and last nodes to the first and last layers, and put the
	## hidden separate nodes back in layers of their own.
	restore_constraints : Model, U64 -> Model
	restore_constraints = |m0, g| {
		var $m = m0
		layers0 = LayeredFlowGraph.graph(m0, g).layers
		if !layers0.is_empty() {
			last = layers0.len() - 1
			# Two extra layers for labels: index len and len + 1.
			first_label = layers0.len()
			last_label = layers0.len() + 1
			graph = LayeredFlowGraph.graph($m, g)
			$m = LayeredFlowGraph.set_graph($m, g, { ..graph, layers: graph.layers.append([]).append([]) })
			for l in 0..<layers0.len() {
				for n in layers0.get(l) ?? [] {
					match LayeredFlowGraph.node($m, n).layer_constraint {
						First => {
							$m = LayeredFlowLayers.set_layer($m, n, 0)
							for e in LayeredFlowGraph.incoming($m, n) {
								s = LayeredFlowGraph.source_node($m, e)
								if LayeredFlowGraph.node($m, s).kind == Label {
									$m = LayeredFlowLayers.set_layer($m, s, first_label)
								}
							}
						}
						Last => {
							$m = LayeredFlowLayers.set_layer($m, n, last)
							for e in LayeredFlowGraph.outgoing($m, n) {
								t = LayeredFlowGraph.target_node($m, e)
								if LayeredFlowGraph.node($m, t).kind == Label {
									$m = LayeredFlowLayers.set_layer($m, t, last_label)
								}
							}
						}
						_ => {}
					}
				}
			}
			after = LayeredFlowGraph.graph($m, g).layers
			first_extra = after.get(first_label) ?? []
			last_extra = after.get(last_label) ?? []
			main = after.take_first(layers0.len()).keep_if(|l| !l.is_empty())
			ordered = (if (first_extra.is_empty()) [] else [first_extra]).concat(main).concat(if (last_extra.is_empty()) [] else [last_extra])
			$m = LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), layers: ordered })
			$m = LayeredFlowLayers.renumber($m, g)
		}
		hidden = LayeredFlowGraph.graph($m, g).hidden
		if !hidden.is_empty() {
			m = $m
			firsts = hidden.keep_if(|n| LayeredFlowGraph.node(m, n).layer_constraint == FirstSeparate)
			lasts = hidden.keep_if(|n| LayeredFlowGraph.node(m, n).layer_constraint == LastSeparate)
			graph = LayeredFlowGraph.graph($m, g)
			layers = (if (firsts.is_empty()) [] else [firsts]).concat(graph.layers).concat(if (lasts.is_empty()) [] else [lasts])
			$m = LayeredFlowGraph.set_graph($m, g, { ..graph, layers, hidden: [] })
			$m = LayeredFlowLayers.renumber($m, g)
			for n in hidden {
				for e in LayeredFlowGraph.connected($m, n) {
					edge = LayeredFlowGraph.edge($m, e)
					if edge.source == LayeredFlowLayers.nil or edge.target == LayeredFlowLayers.nil {
						$m = if (edge.target == LayeredFlowLayers.nil) LayeredFlowGraph.set_target($m, e, edge.original_opposite) else LayeredFlowGraph.set_source($m, e, edge.original_opposite)
					}
				}
			}
		}
		$m
	}

	## Each edge spanning more than one layer gets a dummy node in each layer
	## between its ends.
	split_long_edges : Model, U64 -> Model
	split_long_edges = |m0, g| {
		layers = LayeredFlowGraph.graph(m0, g).layers
		layer_count = layers.len()
		if layer_count <= 2 {
			m0
		} else {
			var $m = m0
			# Dummies join the end of their layer in the order they are made;
			# the layers are rebuilt once at the end rather than per dummy.
			var $new_layers = []
			var $added = []
			for l in 0..<layer_count {
				current = (layers.get(l) ?? []).concat($added)
				$new_layers = $new_layers.append(current)
				$added = []
				if l + 1 < layer_count {
					for n in current {
						for p in LayeredFlowGraph.node($m, n).ports {
							for e in LayeredFlowGraph.port($m, p).outgoing {
								target_layer = LayeredFlowLayers.layer_of($m, LayeredFlowGraph.target_node($m, e))
								if target_layer != l and target_layer != l + 1 {
									edge = LayeredFlowGraph.edge($m, e)
									(m1, dummy) = LayeredFlowGraph.add_loose_node($m, { ..LayeredFlowGraph.blank_node, graph: g, kind: LongEdge, origin: EdgeDummy(edge.origin), port_constraints: FixedPos, layer: l + 1 })
									(m2, _) = LayeredFlowLayers.split_edge(m1, e, dummy)
									$m = m2
									$added = $added.append(dummy)
								}
							}
						}
					}
				}
			}
			LayeredFlowGraph.set_graph($m, g, { ..LayeredFlowGraph.graph($m, g), layers: $new_layers })
		}
	}

	# ---------------------------------------------------------------- ports

	## Ports of nodes free to choose take the side their edges flow through.
	port_sides : Model, U64 -> Model
	port_sides = |m0, g| {
		var $m = m0
		for l in LayeredFlowGraph.graph(m0, g).layers {
			for n in l {
				node = LayeredFlowGraph.node($m, n)
				fixed = node.port_constraints != FreePorts
				for p in node.ports {
					port = LayeredFlowGraph.port($m, p)
					if !fixed or port.side == Undefined {
						side = if port.dummy != LayeredFlowLayers.nil {
							LayeredFlowGraph.node($m, port.dummy).ext_side
						} else if LayeredFlowGraph.net_flow(port) < 0 {
							East
						} else {
							West
						}
						$m = LayeredFlowGraph.set_port($m, p, { ..port, side })
					}
				}
				if !fixed {
					$m = LayeredFlowGraph.set_node($m, n, { ..LayeredFlowGraph.node($m, n), port_constraints: FixedSide })
				}
			}
		}
		$m
	}

	## Edges entering a node's east side or leaving its west side get a
	## dummy in the next or previous layer, so every edge runs east.
	inverted_ports : Model, U64 -> Model
	inverted_ports = |m0, g| {
		var $m = m0
		layers = LayeredFlowGraph.graph(m0, g).layers
		var $unassigned = []
		for l in 0..<layers.len() {
			for d in $unassigned {
				$m = LayeredFlowLayers.set_layer($m, d, l - 1)
			}
			$unassigned = []
			for n in layers.get(l) ?? [] {
				node = LayeredFlowGraph.node($m, n)
				if node.kind == Normal and node.port_constraints != FreePorts {
					for p in node.ports {
						port = LayeredFlowGraph.port($m, p)
						if port.side == East and !port.incoming.is_empty() {
							for e in port.incoming {
								if LayeredFlowGraph.source_node($m, e) != n {
									r = LayeredFlowLayers.inverted_dummy($m, g, e, p, True)
									$m = r.model
									$unassigned = $unassigned.append(r.dummy)
								}
							}
						}
					}
					for p in LayeredFlowGraph.node($m, n).ports {
						port = LayeredFlowGraph.port($m, p)
						if port.side == West and !port.outgoing.is_empty() {
							for e in port.outgoing {
								if LayeredFlowGraph.target_node($m, e) != n {
									r = LayeredFlowLayers.inverted_dummy($m, g, e, p, False)
									$m = r.model
									$unassigned = $unassigned.append(r.dummy)
								}
							}
						}
					}
				}
			}
		}
		last = if (layers.is_empty()) LayeredFlowLayers.nil else layers.len() - 1
		for d in $unassigned {
			$m = LayeredFlowLayers.set_layer($m, d, last)
		}
		$m
	}

	inverted_dummy : Model, U64, U64, U64, Bool -> { model : Model, dummy : U64 }
	inverted_dummy = |m0, g, e, odd_port, east| {
		edge = LayeredFlowGraph.edge(m0, e)
		(m1, dummy) = LayeredFlowGraph.add_loose_node(m0, { ..LayeredFlowGraph.blank_node, graph: g, kind: LongEdge, origin: EdgeDummy(edge.origin), port_constraints: FixedPos })
		(m2, input) = LayeredFlowGraph.add_port(m1, dummy, West)
		(m3, output) = LayeredFlowGraph.add_port(m2, dummy, East)
		original_target = edge.target
		m4 = LayeredFlowGraph.set_target(m3, e, input)
		(m5, _) = LayeredFlowGraph.add_edge(m4, { ..LayeredFlowGraph.edge(m4, e), source: output, target: if (east) odd_port else original_target, labels: [], bends: [] })
		source_port = LayeredFlowGraph.edge(m5, e).source
		source_node = LayeredFlowGraph.node(m5, LayeredFlowGraph.port(m5, source_port).node)
		target_port = if (east) odd_port else original_target
		target_node = LayeredFlowGraph.node(m5, LayeredFlowGraph.port(m5, target_port).node)
		d = LayeredFlowGraph.node(m5, dummy)
		m6 = LayeredFlowGraph.set_node(
			m5,
			dummy,
			{
				..d,
				long_edge_source: if (source_node.kind == LongEdge) source_node.long_edge_source else source_port,
				long_edge_target: if (target_node.kind == LongEdge) target_node.long_edge_target else target_port,
			},
		)
		{ model: m6, dummy }
	}

	## Ports in side order (east before west), as the engine sorts them before
	## ordering: nodes with a fixed order also sort each side by position.
	sort_port_lists : Model, U64 -> Model
	sort_port_lists = |m0, g| {
		var $m = m0
		for l in LayeredFlowGraph.graph(m0, g).layers {
			for n in l {
				node = LayeredFlowGraph.node($m, n)
				m = $m
				side_of = |p| LayeredFlowGraph.side_index(LayeredFlowGraph.port(m, p).side).to_i64_wrap()
				by_side = |a, b| side_of(a) - side_of(b)
				sorted = match node.port_constraints {
					FixedOrder | FixedPos =>
						LayeredFlowGraph.sort_by(
							node.ports,
							|a, b| {
								d = by_side(a, b)
								if d != 0 {
									d
								} else {
									pa = LayeredFlowGraph.port(m, a)
									pb = LayeredFlowGraph.port(m, b)
									cmp = |x, y| if (x < y) -1 else if (x > y) 1 else 0
									match pa.side {
										North => cmp(pa.x, pb.x)
										East => cmp(pa.y, pb.y)
										South => cmp(pb.x, pa.x)
										West => cmp(pb.y, pa.y)
										Undefined => 0
									}
								}
							},
						)
					FixedSide => LayeredFlowLayers.reverse_west_and_south(LayeredFlowGraph.sort_by(node.ports, by_side), |p| LayeredFlowGraph.port(m, p).side)
					FreePorts => node.ports
				}
				$m = LayeredFlowGraph.set_node($m, n, { ..node, ports: sorted })
			}
		}
		$m
	}

	## The engine's reversal of the west and south sides, including its quirk
	## of leaving the last port of a run in place.
	reverse_west_and_south : List(U64), (U64 -> LayeredFlowGraph.Side) -> List(U64)
	reverse_west_and_south = |ports, side_of|
		if ports.len() <= 1 {
			ports
		} else {
			south = LayeredFlowLayers.side_range(ports, side_of, South)
			after_south = LayeredFlowLayers.reverse_range(ports, south.low, south.high)
			west = LayeredFlowLayers.side_range(after_south, side_of, West)
			LayeredFlowLayers.reverse_range(after_south, west.low, west.high)
		}

	side_range : List(U64), (U64 -> LayeredFlowGraph.Side), LayeredFlowGraph.Side -> { low : U64, high : U64 }
	side_range = |ports, side_of, side| {
		ord = |p| LayeredFlowGraph.side_index(side_of(p))
		lb = LayeredFlowGraph.side_index(side)
		hb = lb + 1
		var $low = 0
		var $current = ord(ports.first() ?? 0)
		while $low < ports.len() - 1 and $current < lb {
			$low = $low + 1
			$current = ord(ports.get($low) ?? 0)
		}
		var $high = $low
		while $high < ports.len() - 1 and $current < hb {
			$high = $high + 1
			$current = ord(ports.get($high) ?? 0)
		}
		{ low: $low, high: $high }
	}

	reverse_range : List(U64), U64, U64 -> List(U64)
	reverse_range = |ports, low, high|
		if high > ports.len() or low >= high or high - low <= 2 {
			ports
		} else {
			n = (high - low) / 2
			var $out = ports
			for i in 0..<n {
				a = $out.get(low + i) ?? 0
				b = $out.get(high - i - 1) ?? 0
				$out = $out.set(low + i, b) ?? []
				$out = $out.set(high - i - 1, a) ?? []
			}
			$out
		}

	# ---------------------------------------------------------------- model order

	## The node an edge leaving `p` finally reaches, past dummies.
	long_edge_target_node : Model, U64 -> U64
	long_edge_target_node = |m, p| {
		var $edge = LayeredFlowGraph.port(m, p).outgoing.first() ?? LayeredFlowLayers.nil
		var $result = LayeredFlowLayers.nil
		var $going = $edge != LayeredFlowLayers.nil
		var $steps = 0
		while $going and $steps < m.nodes.len() + 1 {
			n = LayeredFlowGraph.target_node(m, $edge)
			node = LayeredFlowGraph.node(m, n)
			if node.long_edge_target != LayeredFlowLayers.nil {
				$result = LayeredFlowGraph.port(m, node.long_edge_target).node
				$going = False
			} else if node.kind != Normal {
				outs = LayeredFlowGraph.outgoing(m, n)
				if outs.is_empty() {
					$going = False
				} else {
					$edge = outs.first() ?? LayeredFlowLayers.nil
				}
			} else {
				$result = n
				$going = False
			}
			$steps = $steps + 1
		}
		$result
	}

	model_order_of_edge : Model, U64 -> I64
	model_order_of_edge = |m, e|
		match LayeredFlowGraph.edge(m, e).model_order {
			Some(o) => o
			None => 0
		}

	## Test oracle for node and port order. For each index, keep the items
	## known to come before it in `bigger` and after it in `smaller`. The
	## bit rows include transitive relations. The engine also checks whether
	## a comparison has seen an item before.
	Relations : { words : U64, bigger : List(U64), smaller : List(U64), has_bigger : List(Bool), has_smaller : List(Bool) }

	relations : U64 -> Relations
	relations = |k| {
		words = (k + 63) / 64
		{ words, bigger: List.repeat(0, k * words), smaller: List.repeat(0, k * words), has_bigger: List.repeat(False, k), has_smaller: List.repeat(False, k) }
	}

	bit_set : List(U64), U64, U64, U64 -> Bool
	bit_set = |rows, words, row, x| ((rows.get(row * words + x / 64) ?? 0).shr_zf_wrap((x % 64).to_u8_wrap()).bitwise_and(1)) == 1

	## Add `x` to a row. Rows are sized for every item, so the index is in
	## range.
	bit_add : List(U64), U64, U64, U64 -> List(U64)
	bit_add = |rows, words, row, x| {
		i = row * words + x / 64
		if i < rows.len() {
			rows.set(i, (rows.get(i) ?? 0).bitwise_or((1.U64).shl_wrap((x % 64).to_u8_wrap()))) ?? []
		} else {
			rows
		}
	}

	## Add every item of row `from` to row `to`.
	bit_union : List(U64), U64, U64, U64 -> List(U64)
	bit_union = |rows0, words, to, from| {
		var $rows = rows0
		for w in 0..<words {
			source = $rows.get(from * words + w) ?? 0
			if source != 0 {
				i = to * words + w
				if i < $rows.len() {
					$rows = $rows.set(i, ($rows.get(i) ?? 0).bitwise_or(source)) ?? []
				}
			}
		}
		$rows
	}

	bit_members : List(U64), U64, U64 -> List(U64)
	bit_members = |rows, words, row| {
		var $out = []
		for w in 0..<words {
			var $word = rows.get(row * words + w) ?? 0
			var $b = 0
			while $word != 0 {
				if $word.bitwise_and(1) == 1 {
					$out = $out.append(w * 64 + $b)
				}
				$word = $word.shr_zf_wrap(1)
				$b = $b + 1
			}
		}
		$out
	}

	set_flag : List(Bool), U64 -> List(Bool)
	set_flag = |flags, i| if i < flags.len() and !(flags.get(i) ?? True) {
		flags.set(i, True) ?? []
	} else {
		flags
	}

	## The comparison prologue shared by both comparators: answers from what
	## is already known, registering both items.
	known : Relations, U64, U64 -> (Relations, [Known(I64), Unknown])
	known = |r0, a, b| {
		w = r0.words
		var $r = r0
		var $answer = Unknown
		if !($r.has_bigger.get(a) ?? True) {
			$r = { ..$r, has_bigger: LayeredFlowLayers.set_flag($r.has_bigger, a) }
		} else if LayeredFlowLayers.bit_set($r.bigger, w, a, b) {
			$answer = Known(1)
		}
		if $answer == Unknown {
			if !($r.has_bigger.get(b) ?? True) {
				$r = { ..$r, has_bigger: LayeredFlowLayers.set_flag($r.has_bigger, b) }
			} else if LayeredFlowLayers.bit_set($r.bigger, w, b, a) {
				$answer = Known(-1)
			}
		}
		if $answer == Unknown {
			if !($r.has_smaller.get(a) ?? True) {
				$r = { ..$r, has_smaller: LayeredFlowLayers.set_flag($r.has_smaller, a) }
			} else if LayeredFlowLayers.bit_set($r.smaller, w, a, b) {
				$answer = Known(-1)
			}
		}
		if $answer == Unknown {
			if !($r.has_smaller.get(b) ?? True) {
				$r = { ..$r, has_smaller: LayeredFlowLayers.set_flag($r.has_smaller, b) }
			} else if ($r.has_bigger.get(b) ?? False) and LayeredFlowLayers.bit_set($r.bigger, w, b, a) {
				# The engine checks `bigger` here, not `smaller`.
				$answer = Known(1)
			}
		}
		($r, $answer)
	}

	## Record that `big` comes after `small`, closing transitively.
	record : Relations, U64, U64 -> Relations
	record = |r, big, small| {
		w = r.words
		small_bigger = LayeredFlowLayers.bit_members(r.bigger, w, small)
		big_smaller = LayeredFlowLayers.bit_members(r.smaller, w, big)
		var $bigger = LayeredFlowLayers.bit_add(r.bigger, w, big, small)
		var $smaller = LayeredFlowLayers.bit_add(r.smaller, w, small, big)
		var $has_bigger = LayeredFlowLayers.set_flag(r.has_bigger, big)
		var $has_smaller = LayeredFlowLayers.set_flag(r.has_smaller, small)
		for very_small in small_bigger {
			$bigger = LayeredFlowLayers.bit_add($bigger, w, big, very_small)
			$smaller = LayeredFlowLayers.bit_add($smaller, w, very_small, big)
			$smaller = LayeredFlowLayers.bit_union($smaller, w, very_small, big)
			$has_smaller = LayeredFlowLayers.set_flag($has_smaller, very_small)
		}
		for very_big in big_smaller {
			$smaller = LayeredFlowLayers.bit_add($smaller, w, small, very_big)
			$bigger = LayeredFlowLayers.bit_add($bigger, w, very_big, small)
			$bigger = LayeredFlowLayers.bit_union($bigger, w, very_big, small)
			$has_bigger = LayeredFlowLayers.set_flag($has_bigger, very_big)
		}
		{ words: w, bigger: $bigger, smaller: $smaller, has_bigger: $has_bigger, has_smaller: $has_smaller }
	}

	cmp_i64 : I64, I64 -> I64
	cmp_i64 = |a, b| if (a < b) -1 else if (a > b) 1 else 0

	## Which of two nodes of the previous layer comes first in it.
	Previous : { layer : U64, layer_of : List(U64), position : List(U64) }

	first_in_previous : Previous, U64, U64 -> [First(U64), Neither]
	first_in_previous = |prev, a, b| {
		in_prev = |x| (prev.layer_of.get(x) ?? LayeredFlowLayers.nil) == prev.layer
		pa = prev.position.get(a) ?? 0
		pb = prev.position.get(b) ?? 0
		if in_prev(a) and in_prev(b) {
			First(if (pa <= pb) a else b)
		} else if in_prev(a) {
			First(a)
		} else if in_prev(b) {
			First(b)
		} else {
			Neither
		}
	}

	## Sort each layer's nodes, and each node's ports, by the order the
	## diagram declared them, as the engine does with model order on.
	sort_by_model_order : Model, U64 -> Model
	sort_by_model_order = |m0, g| {
		var $m = m0
		layers = LayeredFlowGraph.graph(m0, g).layers
		# Each node's layer and place in it, and each port's place on its
		# node, kept current as layers and port lists are sorted.
		var $layer_of = List.repeat(LayeredFlowLayers.nil, m0.nodes.len())
		var $position = List.repeat(0, m0.nodes.len())
		var $port_position = List.repeat(0, m0.ports.len())
		var $orders = List.repeat(None, m0.nodes.len())
		for l in 0..<layers.len() {
			members = layers.get(l) ?? []
			for i in 0..<members.len() {
				n = members.get(i) ?? 0
				if n < $layer_of.len() {
					$layer_of = $layer_of.set(n, l) ?? []
					$position = $position.set(n, i) ?? []
				}
				ports = LayeredFlowGraph.node(m0, n).ports
				for j in 0..<ports.len() {
					p = ports.get(j) ?? 0
					if p < $port_position.len() {
						$port_position = $port_position.set(p, j) ?? []
					}
				}
			}
		}
		for l in 0..<layers.len() {
			prev = { layer: if (l == 0) 0 else l - 1, layer_of: $layer_of, position: $position }
			for n in LayeredFlowGraph.graph($m, g).layers.get(l) ?? [] {
				node = LayeredFlowGraph.node($m, n)
				if node.port_constraints != FixedOrder and node.port_constraints != FixedPos {
					# Targets of outgoing ports and the least edge model order to each.
					for p in node.ports {
						if !LayeredFlowGraph.port($m, p).outgoing.is_empty() {
							t = LayeredFlowLayers.long_edge_target_node($m, p)
							$m = LayeredFlowGraph.set_port($m, p, { ..LayeredFlowGraph.port($m, p), long_edge_target_node: t })
							if t != LayeredFlowLayers.nil {
								first = LayeredFlowGraph.port($m, p).outgoing.first() ?? 0
								if !LayeredFlowGraph.edge($m, first).reversed {
									value = LayeredFlowLayers.model_order_of_edge($m, first)
									# A resolved target indexes the model's nodes.
									least = match $orders.get(t) ?? None {
										Some(old) => value.min(old)
										None => value
									}
									$orders = $orders.set(t, Some(least)) ?? []
								}
							}
						}
					}
					mm = $m
					orders = $orders
					items = node.ports
					# Read all minima before clearing the touched targets, since
					# parallel edges can share one target.
					target_order = items.map(|p| orders.get(LayeredFlowGraph.port(mm, p).long_edge_target_node) ?? None)
					for p in items {
						t = LayeredFlowGraph.port(mm, p).long_edge_target_node
						if t < $orders.len() {
							$orders = $orders.set(t, None) ?? []
						}
					}
					new_ports = LayeredFlowLayers.sort_ports(mm, prev, items, target_order)
					$m = LayeredFlowGraph.set_node($m, n, { ..LayeredFlowGraph.node($m, n), ports: new_ports })
					for j in 0..<new_ports.len() {
						p = new_ports.get(j) ?? 0
						if p < $port_position.len() {
							$port_position = $port_position.set(p, j) ?? []
						}
					}
				}
			}
			mm = $m
			items = LayeredFlowGraph.graph(mm, g).layers.get(l) ?? []
			port_position = $port_position
			# What each node's comparison needs: its last incoming port fed
			# from another layer, and the model order of its first incoming
			# edge.
			info = items.map(
				|n| {
					node = LayeredFlowGraph.node(mm, n)
					var $sp = LayeredFlowLayers.nil
					for p in node.ports {
						match LayeredFlowGraph.port(mm, p).incoming.first() {
							Ok(e) => {
								s = LayeredFlowGraph.edge(mm, e).source
								if LayeredFlowGraph.node(mm, LayeredFlowGraph.port(mm, s).node).layer != l {
									$sp = s
								}
							}
							Err(_) => {}
						}
					}
					from_edges = match node.ports.find_first(|p| !LayeredFlowGraph.port(mm, p).incoming.is_empty()) {
						Ok(p) =>
							match LayeredFlowGraph.port(mm, p).incoming.first() {
								Ok(e) => LayeredFlowLayers.model_order_of_edge(mm, e)
								Err(_) => 2147483647
							}
						Err(_) => 2147483647
					}
					{ source_port: $sp, from_edges, model_order: node.model_order }
				},
			)
			sorted_index = LayeredFlowLayers.sort_node_indices(mm, prev, port_position, info)
			sorted_nodes = sorted_index.map(|i| items.get(i) ?? 0)
			for i in 0..<sorted_nodes.len() {
				n = sorted_nodes.get(i) ?? 0
				if n < $position.len() {
					$position = $position.set(n, i) ?? []
				}
			}
			graph = LayeredFlowGraph.graph($m, g)
			# Clear the graph's layers in the model first, so `graph` holds the
			# only reference and the update below need not copy every layer.
			$m = LayeredFlowGraph.set_graph($m, g, { ..graph, layers: [] })
			$m = LayeredFlowGraph.set_graph($m, g, { ..graph, layers: graph.layers.set(l, sorted_nodes) ?? [] })
		}
		$m
	}

	upto : U64 -> List(U64)
	upto = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## Increasing target orders agree with every outgoing comparison on
	## one side. Repeated orders are safe within one target if its edges
	## are authored and any reversed edges come last.
	ordered_outputs : Model, List(U64), List([None, Some(I64)]) -> Bool
	ordered_outputs = |m, items, orders| {
		if items.len() <= 1 {
			return True
		}
		side = LayeredFlowGraph.port(m, items.first() ?? crash "nonempty port list").side
		var $previous = None
		for i in 0..<items.len() {
			port = LayeredFlowGraph.port(m, items.get(i) ?? crash "port index from this list")
			if !port.incoming.is_empty() or port.outgoing.is_empty() or port.side != side {
				return False
			}
			match orders.get(i) ?? None {
				None => return False
				Some(value) => {
					match $previous {
						Some(last) if last > value => return False
						Some(last) if last == value => {
							before = LayeredFlowGraph.port(m, items.get(i - 1) ?? crash "preceding port")
							if port.long_edge_target_node == LayeredFlowLayers.nil or port.long_edge_target_node != before.long_edge_target_node {
								return False
							}
							a = LayeredFlowGraph.edge(m, before.outgoing.first() ?? crash "outgoing port")
							b = LayeredFlowGraph.edge(m, port.outgoing.first() ?? crash "outgoing port")
							if a.model_order == None or b.model_order == None or (a.reversed and !b.reversed) {
								return False
							}
						}
						_ => {}
					}
					$previous = Some(value)
				}
			}
		}
		True
	}

	# As for general_node_indices, the merge preserves every comparison,
	# including ties taken from the left. The side indices are distinct.
	# Neither sort needs to store the transitive closure of the decisions.
	sort_ports : Model, Previous, List(U64), List([None, Some(I64)]) -> List(U64)
	sort_ports = |m, previous, items, target_order| {
		if LayeredFlowLayers.ordered_outputs(m, items, target_order) {
			return items
		}
		match LayeredFlowLayers.input_order(m, previous, items) {
			Ordered(ports) => ports
			General => {
				sorted = LayeredFlowGraph.sort_by(LayeredFlowLayers.upto(items.len()), |i, j| LayeredFlowLayers.port_order(m, previous, items, target_order, i, j))
				sorted.map(|i| items.get(i) ?? crash "port index from this list")
			}
		}
	}

	# For inputs on one side fed by the previous layer, source position
	# decreases, then edge order increases. Fixed-side reversal can leave
	# the last port in place. Check both ends for that port and keep ties
	# stable by reversing only a strictly descending run.
	input_order : Model, Previous, List(U64) -> [Ordered(List(U64)), General]
	input_order = |m, previous, items| {
		side = LayeredFlowGraph.port(m, items.first() ?? crash "nonempty port list").side
		var $forward = True
		var $reverse = True
		for i in 0..<items.len() {
			port = LayeredFlowGraph.port(m, items.get(i) ?? crash "port index from this list")
			if port.side != side or port.incoming.is_empty() {
				return General
			}
			source = LayeredFlowGraph.source_node(m, port.incoming.first() ?? crash "incoming port")
			if (previous.layer_of.get(source) ?? LayeredFlowLayers.nil) != previous.layer {
				return General
			}
			if i > 0 {
				in_order = LayeredFlowLayers.port_order(m, previous, items, [], i - 1, i) <= 0
				if i + 1 == items.len() {
					if $forward and in_order {
						return Ordered(items)
					}
					if $reverse and !in_order {
						return Ordered(items.rev())
					}
					first_before_last = LayeredFlowLayers.port_order(m, previous, items, [], 0, i) <= 0
					if $forward and !first_before_last {
						return Ordered(items.drop_first(i).concat(items.take_first(i)))
					}
					if $reverse and first_before_last {
						return Ordered(items.take_first(i).rev().append(items.get(i) ?? crash "port index from this list"))
					}
				}
				$forward = $forward and in_order
				$reverse = $reverse and !in_order
				if !$forward and !$reverse {
					return General
				}
			}
		}
		General
	}

	port_order : Model, Previous, List(U64), List([None, Some(I64)]), U64, U64 -> I64
	port_order = |m, previous, items, target_order, i1, i2| {
		a = LayeredFlowGraph.port(m, items.get(i1) ?? crash "first port index")
		b = LayeredFlowGraph.port(m, items.get(i2) ?? crash "second port index")
		if a.side != b.side {
			LayeredFlowLayers.cmp_i64(LayeredFlowGraph.side_index(a.side).to_i64_wrap(), LayeredFlowGraph.side_index(b.side).to_i64_wrap())
		} else {
			by_incoming = if !a.incoming.is_empty() and !b.incoming.is_empty() {
				ea = a.incoming.first() ?? 0
				eb = b.incoming.first() ?? 0
				na = LayeredFlowGraph.source_node(m, ea)
				nb = LayeredFlowGraph.source_node(m, eb)
				if na == nb {
					oa = LayeredFlowLayers.model_order_of_edge(m, ea)
					ob = LayeredFlowLayers.model_order_of_edge(m, eb)
					Decided(LayeredFlowLayers.cmp_i64(oa, ob))
				} else {
					match LayeredFlowLayers.first_in_previous(previous, na, nb) {
						First(x) => if (x == na) Decided(1) else Decided(-1)
						Neither => Undecided
					}
				}
			} else {
				Undecided
			}
			match by_incoming {
				Decided(result) => result
				Undecided =>
					if !a.outgoing.is_empty() and !b.outgoing.is_empty() {
						ta = a.long_edge_target_node
						tb = b.long_edge_target_node
						fa = a.outgoing.first() ?? 0
						fb = b.outgoing.first() ?? 0
						ea = LayeredFlowGraph.edge(m, fa)
						# The engine reads p1's edge for both orders.
						base_a = LayeredFlowLayers.model_order_of_edge(m, fa)
						base_b = if (LayeredFlowGraph.edge(m, fb).model_order != None) base_a else 0
						if ta != LayeredFlowLayers.nil and ta == tb {
							eb = LayeredFlowGraph.edge(m, fb)
							if ea.reversed and !eb.reversed {
								1
							} else if !ea.reversed and eb.reversed {
								-1
							} else {
								LayeredFlowLayers.cmp_i64(base_a, base_b)
							}
						} else {
							oa = match target_order.get(i1) ?? None {
								Some(o) => o
								None => base_a
							}
							ob = match target_order.get(i2) ?? None {
								Some(o) => o
								None => base_b
							}
							LayeredFlowLayers.cmp_i64(oa, ob)
						}
					} else if !a.incoming.is_empty() and !b.outgoing.is_empty() {
						1
					} else if !a.outgoing.is_empty() and !b.incoming.is_empty() {
						-1
					} else {
						match (a.model_order, b.model_order) {
							(Some(oa), Some(ob)) => LayeredFlowLayers.cmp_i64(oa, ob)
							_ => -1
						}
					}
			}
		}
	}

	NodeInfo : { source_port : U64, from_edges : I64, model_order : [None, Some(I64)] }

	## Return indices into the input layer, preserving equal keys.
	sort_node_indices : Model, Previous, List(U64), List(NodeInfo) -> List(U64)
	sort_node_indices = |mm, prev, port_position, info| {
		if info.all(|item| item.model_order != None) {
			# With every item authored, node_order reads only this numeric
			# order. The stable sort therefore needs no relation bookkeeping.
			keys = info.map(
				|item| match item.model_order {
					Some(value) => value
					None => crash "all layer items have authored order"
				},
			)
			indices = LayeredFlowLayers.upto(info.len())
			monotonic = keys.fold_with_index(True, |ordered, value, i| ordered and (i == 0 or (keys.get(i - 1) ?? value) <= value))
			if monotonic {
				indices
			} else {
				LayeredFlowGraph.sort_by(indices, |i, j| LayeredFlowLayers.cmp_i64(keys.get(i) ?? (crash "one authored key per layer item"), keys.get(j) ?? (crash "one authored key per layer item")))
			}
		} else {
			match LayeredFlowLayers.previous_source_keys(mm, prev, port_position, info) {
				Usable(keys) => {
					candidate = LayeredFlowGraph.sort_by(
						LayeredFlowLayers.upto(info.len()),
						|i, j| {
							a = keys.get(i) ?? (crash "one source key per layer item")
							b = keys.get(j) ?? (crash "one source key per layer item")
							if a.node < b.node or (a.node == b.node and a.port < b.port) {
								-1
							}
							else if a.node > b.node or (a.node == b.node and a.port > b.port) {
								1
							}
							else {
								0
							}
						},
					)
					if LayeredFlowLayers.authored_agrees(info, candidate) {
						candidate
					} else {
						LayeredFlowLayers.general_node_indices(mm, prev, port_position, info)
					}
				}
				General => LayeredFlowLayers.general_node_indices(mm, prev, port_position, info)
			}
		}
	}

	# Keep the engine's exact merge order even for nontransitive
	# preferences. Insertion preserves the order of the existing prefix.
	# Merging takes the chosen front before its peer and preserves both
	# runs. The last-left/first-right probe either concatenates the runs
	# or puts first-right before last-left. If both reach the front, the
	# same ordered pair gives the same answer. Ties always take the left.
	#
	# The output therefore respects every comparison made. Their
	# transitive closure can only repeat those choices, so we need no
	# relation table. The stateful comparator remains the test oracle.
	general_node_indices : Model, Previous, List(U64), List(NodeInfo) -> List(U64)
	general_node_indices = |m, previous, ports, info| {
		LayeredFlowGraph.sort_by(LayeredFlowLayers.upto(info.len()), |i, j| LayeredFlowLayers.node_order(m, previous, ports, info, i, j))
	}

	## Numeric authored comparisons must agree strictly with the candidate.
	## Duplicate authored orders keep the general mixed-order comparison.
	authored_agrees : List(NodeInfo), List(U64) -> Bool
	authored_agrees = |info, candidate| {
		var $last = None
		for i in candidate {
			match (info.get(i) ?? crash "one info per layer item").model_order {
				None => {}
				Some(value) => {
					match $last {
						None => {}
						Some(previous) => {
							if value <= previous {
								return False
							}
						}
					}
					$last = Some(value)
				}
			}
		}
		True
	}

	## When every item is fed by the previous layer,
	## node_order always decides by source-node position, then source-port
	## position. Those keys form a total preorder, so the same stable merge sort
	## needs no transitive relation table when authored orders agree with it.
	## Equal source keys retain source item order.
	previous_source_keys : Model, Previous, List(U64), List(NodeInfo) -> [Usable(List({ node : U64, port : U64 })), General]
	previous_source_keys = |m, previous, port_position, info| {
		var $keys = List.with_capacity(info.len())
		for item in info {
			if item.source_port >= m.ports.len() {
				return General
			}
			source_node = LayeredFlowGraph.port(m, item.source_port).node
			if previous.layer_of.get(source_node) != Ok(previous.layer) {
				return General
			}
			match (previous.position.get(source_node), port_position.get(item.source_port)) {
				(Ok(node), Ok(port)) => {
					$keys = $keys.append({ node, port })
				}
				_ => return General
			}
		}
		Usable($keys)
	}

	node_order : Model, Previous, List(U64), List(NodeInfo), U64, U64 -> I64
	node_order = |m, previous, port_position, info, i1, i2| {
		blank = { source_port: LayeredFlowLayers.nil, from_edges: 2147483647, model_order: None }
		a = info.get(i1) ?? blank
		b = info.get(i2) ?? blank
		both_ordered = a.model_order != None and b.model_order != None
		if !both_ordered {
			sp1 = a.source_port
			sp2 = b.source_port
			by_source = if sp1 != LayeredFlowLayers.nil and sp2 != LayeredFlowLayers.nil {
				s1 = LayeredFlowGraph.port(m, sp1).node
				s2 = LayeredFlowGraph.port(m, sp2).node
				if s1 == s2 {
					# Whichever port comes first on the shared source.
					if (port_position.get(sp1) ?? 0) <= (port_position.get(sp2) ?? 0) {
						Decided(-1)
					} else {
						Decided(1)
					}
				} else {
					match LayeredFlowLayers.first_in_previous(previous, s1, s2) {
						First(x) => if (x == s1) Decided(-1) else Decided(1)
						Neither => Undecided
					}
				}
			} else {
				Undecided
			}
			match by_source {
				Decided(result) => result
				Undecided => LayeredFlowLayers.cmp_i64(a.from_edges, b.from_edges)
			}
		} else {
			oa = match a.model_order {
				Some(o) => o
				None => 0
			}
			ob = match b.model_order {
				Some(o) => o
				None => 0
			}
			LayeredFlowLayers.cmp_i64(oa, ob)
		}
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

## Test helper: the drawing's graph of `text`, layered.
test_layered : Str -> { setup : LayeredFlowImport.Setup, model : LayeredFlowGraph.Model }
test_layered = |text| {
	setup = test_setup(text)
	m = setup.model
	{ setup, model: LayeredFlowLayers.prepare(m, 0, LayeredFlowLayers.features(m, 0, False)) }
}

## A cycle's back edge is turned around, and an edge spanning two layers is
## split by a dummy in the layer between. Recorded: ELK puts a, b, c at
## x 12, 204, 396 (layers 0, 1, 2) and routes both a --> c and c --> a
## through layer 1, beside b.
expect {
	r = test_layered("flowchart LR\n    a --> b --> c\n    a --> c\n    c --> a\n")
	m = r.model
	layer = |i| LayeredFlowGraph.node(m, r.setup.node_of.get(i) ?? 0).layer
	middle = LayeredFlowGraph.graph(m, 0).layers.get(1) ?? []
	back = LayeredFlowGraph.edge(m, r.setup.edge_of.get(3) ?? 0)
	layer(0) == 0
		and layer(1) == 1
		and layer(2) == 2
		and middle.len() == 3
		and middle.count_if(|n| LayeredFlowGraph.node(m, n).kind == LongEdge) == 2
		and back.reversed
}

## After layering, every edge runs from one layer to the next.
expect {
	r = test_layered("flowchart LR\n    a --> b --> c --> d\n    a --> d\n    d --> b\n    a -->|go| c\n")
	m = r.model
	m.edges.all(
		|e|
			if e.source == LayeredFlowGraph.nil or e.target == LayeredFlowGraph.nil {
				True
			} else {
				s = LayeredFlowGraph.node(m, LayeredFlowGraph.port(m, e.source).node).layer
				t = LayeredFlowGraph.node(m, LayeredFlowGraph.port(m, e.target).node).layer
				t == s + 1
			},
	)
}

## A labelled edge gets a label node in its middle layer.
expect {
	r = test_layered("flowchart LR\n    a -->|go| b\n")
	m = r.model
	layers = LayeredFlowGraph.graph(m, 0).layers
	layers.len() == 3 and (layers.get(1) ?? []).all(|n| LayeredFlowGraph.node(m, n).kind == Label)
}

## The declared order decides a layer's starting order: r's edges to z, y
## and x were declared in that order.
expect {
	r = test_layered("flowchart LR\n    r --> z\n    r --> y\n    r --> x\n    q --> y\n")
	ids = (LayeredFlowGraph.graph(r.model, 0).layers.get(1) ?? []).map(|n| r.setup.node_of.find_first_index(|x| x == n) ?? 99)
	ids == [1, 2, 3]
}

source_key_model : LayeredFlowGraph.Model
source_key_model = {
	graphs: [],
	nodes: List.repeat(LayeredFlowGraph.blank_node, 3),
	ports: List.repeat(LayeredFlowGraph.blank_port, 12).map_with_index(|port, i| { ..port, node: i / 4 }),
	edges: [],
	loops: [],
}

source_key_previous : LayeredFlowLayers.Previous
source_key_previous = { layer: 4, layer_of: [4, 4, 4], position: [2, 0, 1] }

source_key_ports : List(U64)
source_key_ports = [3, 2, 1, 0, 3, 2, 1, 0, 3, 2, 1, 0]

source_key_case : List(U64) -> Bool
source_key_case = |ports| {
	info = ports.map_with_index(|port, i| { source_port: port, from_edges: i.to_i64_wrap(), model_order: None })
	node_order_case(info)
}

# Keep the stateful merge as a reference for both kinds of model order.
reference_indices : U64, (U64, U64 -> I64) -> List(U64)
reference_indices = |n, compare| {
	(reference, _) = LayeredFlowGraph.merge_sort(
		LayeredFlowLayers.upto(n),
		LayeredFlowLayers.relations(n),
		|state, i, j| {
			(r, prior) = LayeredFlowLayers.known(state, i, j)
			match prior {
				Known(value) => (r, value)
				Unknown => {
					value = compare(i, j)
					if value > 0 {
						(LayeredFlowLayers.record(r, i, j), value)
					} else {
						(LayeredFlowLayers.record(r, j, i), value)
					}
				}
			}
		},
	)
	reference
}

node_order_case : List(LayeredFlowLayers.NodeInfo) -> Bool
node_order_case = |info| {
	reference = reference_indices(info.len(), |i, j| LayeredFlowLayers.node_order(source_key_model, source_key_previous, source_key_ports, info, i, j))
	LayeredFlowLayers.sort_node_indices(source_key_model, source_key_previous, source_key_ports, info) == reference
}

port_order_case : LayeredFlowGraph.Model, List(U64) -> Bool
port_order_case = |m, items| {
	orders = items.map(
		|p| {
			port = LayeredFlowGraph.port(m, p)
			if port.outgoing.is_empty() {
				None
			} else {
				Some(port.long_edge_target_node.to_i64_wrap())
			}
		},
	)
	indices = reference_indices(items.len(), |i, j| LayeredFlowLayers.port_order(m, source_key_previous, items, orders, i, j))
	LayeredFlowLayers.sort_ports(m, source_key_previous, items, orders) == indices.map(|i| items.get(i) ?? crash "test port index")
}

## Compare port identities with the stateful merge, including the last
## port left in place by fixed-side reversal, tied parallel edges and
## a mix of incoming, outgoing, authored and reversed edges.
expect [0.U64, 1, 6, 7, 17, 65].all(
	|n| {
		ids = LayeredFlowLayers.upto(n)
		items = ids.map(|i| source_key_model.ports.len() + i)
		edges = ids.map(|i| { ..LayeredFlowGraph.blank_edge, source: 0, model_order: Some(i.to_i64_wrap()) })
		inputs = ids.map(|i| { ..LayeredFlowGraph.blank_port, side: West, incoming: [i] })
		outputs = ids.map(|i| { ..LayeredFlowGraph.blank_port, side: East, outgoing: [i], long_edge_target_node: i / 3 })
		input = { ..source_key_model, edges, ports: source_key_model.ports.concat(inputs) }
		output = { ..source_key_model, edges, ports: source_key_model.ports.concat(outputs) }
		mixed = {
			..source_key_model,
			edges: edges.map_with_index(
				|edge, i| {
					..edge,
					source: i % 12,
					reversed: i % 3 == 1,
					model_order: if i % 4 == 0 {
						None
					} else {
						edge.model_order
					},
				},
			),
			ports: source_key_model.ports.concat(
				ids.map(
					|i| if i % 5 == 0 {
						inputs.get(i) ?? LayeredFlowGraph.blank_port
					} else {
						outputs.get(i) ?? LayeredFlowGraph.blank_port
					},
				),
			),
		}
		tied = { ..input, edges: edges.map(|edge| { ..edge, model_order: Some(0) }) }
		[items, items.rev(), LayeredFlowLayers.reverse_west_and_south(items, |_| West), LayeredFlowLayers.reverse_west_and_south(items.rev(), |_| West)].all(
			|order| port_order_case(input, order) and port_order_case(tied, order) and port_order_case(output, order) and port_order_case(mixed, order),
		)
	},
)

## The fast path preserves the stateful comparator's stable source order,
## including equal keys, reversed producers and both merge-sort branches.
expect [0.U64, 1, 6, 7, 16, 64].all(
	|n| {
		ports = List.repeat(0, n).map_with_index(|_, i| i % 12)
		source_key_case(ports)
			and source_key_case(ports.rev())
			and source_key_case(List.repeat(3, n))
			and source_key_case(ports.map(|p| (p * 7 + 5) % 12))
	},
)

## A missing source and a source outside the previous layer
## retain the general comparison. Missing lookup data never becomes index zero.
expect {
	item = { source_port: 0, from_edges: 0, model_order: None }
	LayeredFlowLayers.previous_source_keys(source_key_model, source_key_previous, source_key_ports, [{ ..item, source_port: LayeredFlowGraph.nil }]) == General
		and LayeredFlowLayers.previous_source_keys(source_key_model, { ..source_key_previous, layer: 3 }, source_key_ports, [item]) == General
		and LayeredFlowLayers.previous_source_keys(source_key_model, { ..source_key_previous, position: [] }, source_key_ports, [item]) == General
		and LayeredFlowLayers.previous_source_keys(source_key_model, source_key_previous, [], [item]) == General
}

## Fully authored layers preserve equal-key stability and negative orders;
## mixed layers continue to use the general comparison.
expect [0.U64, 1, 6, 7, 16, 64].all(
	|n| {
		info = List.repeat(0, n).map_with_index(|_, i| { source_port: i % 12, from_edges: i.to_i64_wrap(), model_order: Some((i % 5).to_i64_wrap() - 2) })
		node_order_case(info) and node_order_case(info.rev()) and node_order_case(info.map(|item| { ..item, model_order: Some(0) }))
			and node_order_case(
				info.map_with_index(
					|item, i| {
						..item,
						model_order: if i % 2 == 0 {
							None
						} else {
							item.model_order
						},
					},
				),
			)
	},
)

## Mixing source and authored preferences creates cycles. With A and C
## authored, A precedes B and B precedes C by edge order, but C precedes
## A by authored order. Include ties, missing sources and both run orders.
expect {
	cycle = [
		{ source_port: LayeredFlowGraph.nil, from_edges: 0, model_order: Some(2) },
		{ source_port: LayeredFlowGraph.nil, from_edges: 1, model_order: None },
		{ source_port: LayeredFlowGraph.nil, from_edges: 2, model_order: Some(0) },
	]
	[3.U64, 6, 7, 8, 13, 31, 65].all(
		|n| {
			items = List.repeat({}, n).map_with_index(|_, i| cycle.get(i % 3) ?? crash "cycle item")
			node_order_case(items) and node_order_case(items.rev())
		},
	)
}

## Several separate nodes can share one neighbor. A node with only
## first (or last) connections follows them. A mixed or still-connected
## neighbor stays free. Exercise both direct and group-local lookups.
expect [6.U64, 80].all(
	|count| {
		graph = { ..LayeredFlowGraph.blank_graph, nodes: [0, 1, 2, 3, 4, 5] }
		blank = { ..LayeredFlowGraph.blank_node, graph: 0 }
		nodes = List.repeat(blank, count).map_with_index(
			|n, i| if i == 0 {
				{ ..n, layer_constraint: FirstSeparate }
			} else if i == 1 {
				{ ..n, layer_constraint: LastSeparate }
			} else {
				n
			},
		)
		var $m = { graphs: [graph], nodes, ports: [], edges: [], loops: [] }
		for (source, target) in [(0, 2), (0, 2), (3, 1), (0, 4), (4, 1), (0, 5), (5, 5)] {
			(a, p) = LayeredFlowGraph.add_port($m, source, East)
			(b, q) = LayeredFlowGraph.add_port(a, target, West)
			(c, _) = LayeredFlowGraph.add_edge(b, { ..LayeredFlowGraph.blank_edge, source: p, target: q })
			$m = c
		}
		after = LayeredFlowLayers.hide_separate($m, 0)
		after.nodes.take_first(6).map(|node| node.layer_constraint) == [FirstSeparate, LastSeparate, First, Last, Free, Free]
	},
)

## Reversing south and west ports stops at each side's boundary instead
## of mixing south and west ports, while keeping the last west port in place.
expect {
	sides_four = [North, North, East, East, South, South, South, West, West, West, West]
	ports_four = LayeredFlowLayers.upto(sides_four.len())
	reversed_four = LayeredFlowLayers.reverse_west_and_south(ports_four, |p| sides_four.get(p) ?? Undefined)

	sides_pairs = [North, East, South, South, West, West]
	ports_pairs = LayeredFlowLayers.upto(sides_pairs.len())
	reversed_pairs = LayeredFlowLayers.reverse_west_and_south(ports_pairs, |p| sides_pairs.get(p) ?? Undefined)

	reversed_four == [0, 1, 2, 3, 6, 5, 4, 9, 8, 7, 10] and reversed_pairs == [0, 1, 2, 3, 4, 5]
}
