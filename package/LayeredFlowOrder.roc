import PrefixCounts
import LayeredFlowImport
import LayeredFlowFixtures
import LayeredFlowGraph
import LayeredFlowLayers
import LayeredFlowRandom

## The order of nodes within layers, chosen as the layered solver
## chooses it: layer sweeps placing each node at the barycenter of its
## neighbours' ports (with a little random jitter to break ties), sweeping
## into subgraphs as it passes them, counting crossings after each sweep and
## keeping the best of several tries. The first two tries start from the
## order the diagram declared; the rest start from a random first layer.
## The random numbers are drawn from the same generator, seeded the same
## way, in the same order, so ties come out according to the deterministic ordering policy.
LayeredFlowOrder :: {}.{

	Model : LayeredFlowGraph.Model

	nil : U64
	nil = LayeredFlowGraph.nil

	Random : LayeredFlowRandom.Random

	Distributor : [NodeRelative, LayerTotal]

	## A saved order: nodes per layer and each node's ports.
	Snapshot : { layers : List(List(U64)), ports : List({ node : U64, ports : List(U64) }) }

	Holder : {
		graph : U64,
		parent : U64,
		bottom_up : Bool,
		children : List(U64),
		external_ports : Bool,
		distributor : Distributor,
		order : List(List(U64)),
		currently_best : [None, Some(Snapshot)],
		best : [None, Some(Snapshot)],
		random : Random,
	}

	State : {
		model : Model,
		holders : List(Holder),

		## Graph index to holder index.
		holder_of : List(U64),
		minimizer_random : Random,
		random_seed : I64,
		changed : List(U64),
		first_try : Bool,
		second_try : Bool,
		model_order : Bool,

		## The graph the run starts from: the drawing, or a subgraph laid out
		## on its own.
		root : U64,

		## Barycenter state per node.
		summed : List(F64),
		degree : List(I64),
		bary : List([None, Some(F64)]),
		visited : List(Bool),

		## Port ranks and barycenters per port (one table per graph in the
		## engine; ports never share graphs, so one table serves).
		port_ranks : List(F64),
		port_bary : List(F64),
		node_pos : List(U64),

		## Positions used by the crossing counter.
		cross_pos : List(I64),

		## A record of each sweep, count and random draw, kept only when
		## tracing, for comparison with the engine.
		tracing : Bool,
		trace : List(Str),
		names : List(Str),
	}

	## Order every graph's layers. Graphs must have been layered.
	minimize : Model, Bool -> Model
	minimize = |m, model_order| LayeredFlowOrder.minimize_traced(m, 0, model_order, False, []).model

	## Like `minimize`, also returning a record of the work when `tracing`.
	## `names` names nodes in the record.
	minimize_traced : Model, U64, Bool, Bool, List(Str) -> { model : Model, trace : List(Str), randoms : List(Random) }
	minimize_traced = |m, root, model_order, tracing, names| LayeredFlowOrder.minimize_seeded(m, root, model_order, tracing, names, 1)

	minimize_seeded : Model, U64, Bool, Bool, List(Str), I64 -> { model : Model, trace : List(Str), randoms : List(Random) }
	minimize_seeded = |m, root, model_order, tracing, names, seed_arg| {
		root_graph = LayeredFlowGraph.graph(m, root)
		empty = root_graph.layers.all(|l| l.is_empty())
		if empty {
			{ model: m, trace: [], randoms: List.repeat(LayeredFlowRandom.from_seed(seed_arg), m.graphs.len()) }
		} else {
			LayeredFlowOrder.run(m, root, model_order, tracing, names, seed_arg)
		}
	}

	note : State, Str -> State
	note = |s, text| if (s.tracing) { ..s, trace: s.trace.append(text) } else s

	run : Model, U64, Bool, Bool, List(Str), I64 -> { model : Model, trace : List(Str), randoms : List(Random) }
	run = |m, root, model_order, tracing, names, seed_arg| {
		port_count = m.ports.len()
		node_count = m.nodes.len()
		root_random = LayeredFlowRandom.from_seed(seed_arg)
		(r1, seed) = LayeredFlowRandom.next_long(root_random)
		# Graph, node and port indices come from this fixed model.
		# Their tables stay index-aligned during every sweep. Retaining
		# the old list on a failed write would force copies on success.
		var $s = {
			model: m,
			holders: [],
			holder_of: List.repeat(LayeredFlowOrder.nil, m.graphs.len()),
			minimizer_random: r1,
			random_seed: seed,
			changed: [],
			first_try: False,
			second_try: False,
			model_order,
			root,
			summed: List.repeat(0, node_count),
			degree: List.repeat(0, node_count),
			bary: List.repeat(None, node_count),
			visited: List.repeat(False, node_count),
			port_ranks: List.repeat(0, port_count),
			port_bary: List.repeat(0, port_count),
			node_pos: List.repeat(0, node_count),
			cross_pos: List.repeat(0, port_count),
			tracing,
			trace: [],
			names,
		}
		# Holders breadth first from the drawing; the drawing's own random
		# generator is the minimizer's.
		var $graphs = [root]
		var $i = 0
		var $sweep_on = []
		var $paths = []
		while $i < $graphs.len() {
			g = $graphs.get($i) ?? 0
			$i = $i + 1
			order = LayeredFlowGraph.graph($s.model, g).layers
			random0 = if (g == root) $s.minimizer_random else LayeredFlowRandom.from_seed(seed_arg)
			(random1, relative) = LayeredFlowRandom.next_bool(random0)
			$s = LayeredFlowOrder.note($s, "rand 1 ${if (relative) "1" else "0"}")
			s = $s
			children = order.fold([], |acc, layer| acc.concat(layer.keep_if(|n| LayeredFlowGraph.node(s.model, n).nested != LayeredFlowOrder.nil).map(|n| LayeredFlowGraph.node(s.model, n).nested)))
			parent = if (g == root) LayeredFlowOrder.nil else LayeredFlowGraph.graph($s.model, g).parent
			(independent, paths) = if g == root {
				(True, $paths)
			} else {
				LayeredFlowOrder.bottom_up({ model: $s.model, graph: g, order }, $paths)
			}
			$paths = paths
			holder_value = {
				graph: g,
				parent,
				bottom_up: independent,
				children,
				external_ports: LayeredFlowGraph.graph($s.model, g).external_ports,
				distributor: if (relative) NodeRelative else LayerTotal,
				order,
				currently_best: None,
				best: None,
				random: random1,
			}
			if g == root {
				$s = { ..$s, minimizer_random: random1 }
			}
			$s = { ..$s, holder_of: $s.holder_of.set(g, $s.holders.len()) ?? [], holders: $s.holders.append(holder_value) }
			$graphs = $graphs.concat(children)
			# Initial node positions are indices within layers.
			for layer in order {
				for k in 0..<layer.len() {
					n = layer.get(k) ?? 0
					$s = { ..$s, node_pos: $s.node_pos.set(n, k) ?? [] }
				}
			}
			if holder_value.bottom_up {
				$sweep_on = $sweep_on.append(g)
			}
		}
		for g in $sweep_on.rev() {
			h = LayeredFlowOrder.holder($s, g)
			if !h.order.is_empty() {
				$s = LayeredFlowOrder.compare_randomized($s, g)
				if h.parent != LayeredFlowOrder.nil {
					$s = LayeredFlowOrder.port_order_on_parent($s, g)
				}
			}
		}
		final = $s
		randoms = List.repeat(0, m.graphs.len()).map_with_index(|_, g| LayeredFlowOrder.graph_random(final, g))
		{ model: LayeredFlowOrder.transfer(final), trace: final.trace, randoms }
	}

	holder : State, U64 -> Holder
	holder = |s, g|
		s.holders.get(s.holder_of.get(g) ?? 0) ?? {
			graph: g,
			parent: LayeredFlowOrder.nil,
			bottom_up: True,
			children: [],
			external_ports: False,
			distributor: LayerTotal,
			order: [],
			currently_best: None,
			best: None,
			random: LayeredFlowRandom.from_seed(1),
		}

	set_holder : State, U64, Holder -> State
	set_holder = |s, g, h| {
		k = s.holder_of.get(g) ?? LayeredFlowOrder.nil
		if (k < s.holders.len()) { ..s, holders: s.holders.set(k, h) ?? [] } else s
	}

	Paths : { graph : U64, edges : I64, hier : I64, random : I64 }

	## Whether a subgraph is ordered on its own before its parent (the engine's
	## "bottom up" decision) rather than swept into from the parent.
	bottom_up : { model : Model, graph : U64, order : List(List(U64)) }, List(Paths) -> (Bool, List(Paths))
	bottom_up = |{ model: m, graph: g, order }, paths| {
		parent = LayeredFlowGraph.graph(m, g).parent
		if parent == LayeredFlowOrder.nil {
			(True, paths)
		} else {
			pnode = LayeredFlowGraph.node(m, parent)
			east = pnode.ports.count_if(|p| LayeredFlowGraph.port(m, p).side == East)
			west = pnode.ports.count_if(|p| LayeredFlowGraph.port(m, p).side == West)
			if pnode.port_constraints == FixedOrder or pnode.port_constraints == FixedPos or (east < 2 and west < 2) {
				(True, paths)
			} else {
				# Paths from nodes the engine would place at random versus paths from
				# the subgraph's border.
				# Reuse a single node-indexed table across subgraphs. A graph
				# stamp makes stale entries read as zero without clearing the
				# entire model for every subgraph.
				zero = { graph: g, edges: 0, hier: 0, random: 0 }
				var $info = if paths.is_empty() {
					List.repeat(zero, m.nodes.len())
				} else paths
				get = |table, n| {
					entry = table.get(n) ?? zero
					if (entry.graph == g) entry else zero
				}
				var $to_random = 0.I64
				var $to_hier = 0
				has_connected = |n, side| LayeredFlowGraph.ports_on(m, n, side).any(|p| LayeredFlowGraph.degree(LayeredFlowGraph.port(m, p)) > 0)
				for layer in order {
					for n in layer {
						node = LayeredFlowGraph.node(m, n)
						var $cur = get($info, n)
						if node.kind == ExternalPort {
							$cur = { ..$cur, hier: 1 }
							origin_side = match node.origin {
								PortDummy(p) => LayeredFlowGraph.port(m, p).side
								_ => Undefined
							}
							if origin_side == East {
								$to_hier = $to_hier + $cur.edges
							}
						} else if !has_connected(n, West) {
							$cur = { ..$cur, random: 1 }
						} else if !has_connected(n, East) {
							$to_random = $to_random + $cur.edges
						}
						# Layer nodes are indices in the fixed model.
						$info = $info.set(n, $cur) ?? []
						for e in LayeredFlowGraph.outgoing(m, n) {
							$to_random = $to_random + $cur.random
							$to_hier = $to_hier + $cur.hier
							t = LayeredFlowGraph.target_node(m, e)
							if t < $info.len() {
								ti = get($info, t)
								$info = $info.set(t, { ..ti, hier: ti.hier + $cur.hier, random: ti.random + $cur.random, edges: ti.edges + $cur.edges + 1 }) ?? []
							}
						}
					}
				}
				all = $to_random + $to_hier
				decision = if all == 0 {
					True
				} else {
					normalized = ($to_random.to_f64() - $to_hier.to_f64()) / all.to_f64()
					normalized >= 0.1.F64
				}
				(decision, $info)
			}
		}
	}

	snapshot : State, U64 -> Snapshot
	snapshot = |s, g| {
		h = LayeredFlowOrder.holder(s, g)
		{
			layers: h.order,
			ports: h.order.fold([], |acc, layer| acc.concat(layer.map(|n| { node: n, ports: LayeredFlowGraph.node(s.model, n).ports }))),
		}
	}

	set_currently_best : State -> State
	set_currently_best = |s0| {
		var $s = s0
		for g in s0.changed {
			snap = LayeredFlowOrder.snapshot($s, g)
			$s = LayeredFlowOrder.set_holder($s, g, { ..LayeredFlowOrder.holder($s, g), currently_best: Some(snap) })
		}
		$s
	}

	save_best : State -> State
	save_best = |s0| {
		var $s = s0
		for g in s0.changed {
			h = LayeredFlowOrder.holder($s, g)
			$s = LayeredFlowOrder.set_holder($s, g, { ..h, best: h.currently_best })
		}
		$s
	}

	mark_changed : State, U64 -> State
	mark_changed = |s, g| if (s.changed.contains(g)) s else { ..s, changed: s.changed.append(g) }

	compare_randomized : State, U64 -> State
	compare_randomized = |s0, g| {
		var $s = { ..s0, minimizer_random: LayeredFlowRandom.from_seed(s0.random_seed), changed: [] }
		# Only the drawing considers the diagram's order.
		$s = if (g == $s.root and $s.model_order) { ..$s, first_try: True } else $s
		var $best = 2147483647
		var $i = 0
		var $done = False
		while $i < 7 and !$done {
			(s1, crossings) = LayeredFlowOrder.minimize_with_counter($s, g)
			$s = s1
			if crossings < $best {
				$best = crossings
				$s = LayeredFlowOrder.save_best($s)
				if $best == 0 {
					$done = True
				}
			}
			$i = $i + 1
		}
		$s
	}

	minimize_with_counter : State, U64 -> (State, I64)
	minimize_with_counter = |s0, g| {
		(r1, forward0) = LayeredFlowRandom.next_bool(s0.minimizer_random)
		var $s = LayeredFlowOrder.note({ ..s0, minimizer_random: r1 }, "rand 1 ${if (forward0) "1" else "0"}")
		(s_init, initial) = LayeredFlowOrder.count_current($s, g)
		$s = s_init
		if initial == 0 and $s.first_try {
			(LayeredFlowOrder.note($s, "try -> 0"), 0)
		} else {
			var $forward = forward0
			# The engine's "first try" and "second try" flags share one key, so
			# only the first try keeps the declared order; the second already
			# starts at random.
			if !$s.first_try or !$s.model_order or g != $s.root {
				$s = LayeredFlowOrder.set_first_layer_order($s, g, $forward)
			} else {
				$forward = True
			}
			$s = LayeredFlowOrder.sweep($s, g, $forward, True)
			$s = { ..$s, first_try: False }
			(s_c, c0) = LayeredFlowOrder.count_current($s, g)
			$s = s_c
			var $crossings = c0
			var $old = $crossings
			var $result = None
			var $guard = 0
			while $result == None and $guard < 1000 {
				$s = LayeredFlowOrder.set_currently_best($s)
				if $crossings == 0 {
					$result = Some(0)
				} else {
					$forward = !$forward
					$old = $crossings
					$s = LayeredFlowOrder.sweep($s, g, $forward, False)
					(s_n, cn) = LayeredFlowOrder.count_current($s, g)
					$s = s_n
					$crossings = cn
					if !($old > $crossings) {
						$result = Some($old)
					}
				}
				$guard = $guard + 1
			}
			value = match $result {
				Some(v) => v
				None => $old
			}
			(LayeredFlowOrder.note($s, "try -> ${value.to_str()}"), value)
		}
	}

	## Crossings in a graph and the subgraphs swept into from it.
	count_current : State, U64 -> (State, I64)
	count_current = |s0, g| {
		h = LayeredFlowOrder.holder(s0, g)
		var $s = s0
		(positions, count) = LayeredFlowOrder.count_all($s.model, $s.cross_pos, h.order)
		$s = { ..$s, cross_pos: positions }
		var $total = count
		for c in h.children {
			if !LayeredFlowOrder.holder($s, c).bottom_up {
				(s1, v) = LayeredFlowOrder.count_current($s, c)
				$s = s1
				$total = $total + v
			}
		}
		(LayeredFlowOrder.note($s, "count ${$total.to_str()}"), $total)
	}

	describe_order : State, U64, Bool, Bool -> State
	describe_order = |s, g, forward, first_sweep|
		if !s.tracing {
			s
		} else {
			h = LayeredFlowOrder.holder(s, g)
			graph_name = if (h.parent == LayeredFlowOrder.nil) "root" else s.names.get(h.parent) ?? "?"
			head = "sweep ${graph_name} forward=${if (forward) "true" else "false"} first=${if (first_sweep) "true" else "false"}"
			lines = h.order.map_with_index(|layer, i| "   L${i.to_str()}: ${Str.join_with(layer.map(|n| s.names.get(n) ?? "?"), " ")}")
			{ ..s, trace: s.trace.append(head).concat(lines) }
		}

	# ---------------------------------------------------------------- sweeps

	sweep : State, U64, Bool, Bool -> State
	sweep = |s0, g, forward, first_sweep| {
		var $s = s0
		len = LayeredFlowOrder.holder($s, g).order.len()
		first = if (forward) 0 else len - 1
		$s = LayeredFlowOrder.distribute_while_sweeping($s, g, first, forward)
		$s = LayeredFlowOrder.sweep_in_hierarchical($s, g, first, forward, first_sweep)
		var $i = if (forward) 1 else len.to_i64_wrap() - 2
		while (if (forward) $i < len.to_i64_wrap() else $i >= 0) {
			li = $i.to_u64_wrap()
			randomize_first = first_sweep and !(g == $s.root and $s.model_order and $s.first_try)
			$s = LayeredFlowOrder.minimize_layer($s, g, li, forward, randomize_first)
			$s = LayeredFlowOrder.distribute_while_sweeping($s, g, li, forward)
			$s = LayeredFlowOrder.sweep_in_hierarchical($s, g, li, forward, first_sweep)
			$i = if (forward) $i + 1 else $i - 1
		}
		LayeredFlowOrder.describe_order(LayeredFlowOrder.mark_changed($s, g), g, forward, first_sweep)
	}

	sweep_in_hierarchical : State, U64, U64, Bool, Bool -> State
	sweep_in_hierarchical = |s0, g, l, forward, first_sweep| {
		var $s = s0
		layer = (LayeredFlowOrder.holder($s, g).order.get(l)) ?? []
		for n in layer {
			nested = LayeredFlowGraph.node($s.model, n).nested
			if nested != LayeredFlowOrder.nil and !LayeredFlowOrder.holder($s, nested).bottom_up {
				$s = LayeredFlowOrder.sweep_in_node($s, n, nested, forward, first_sweep)
			}
		}
		$s
	}

	sweep_in_node : State, U64, U64, Bool, Bool -> State
	sweep_in_node = |s0, n, nested, forward, first_sweep| {
		var $s = s0
		h = LayeredFlowOrder.holder($s, nested)
		len = h.order.len()
		if len == 0 {
			$s
		} else {
			start = if (forward) 0 else len - 1
			start_layer = h.order.get(start) ?? []
			first_node = start_layer.first() ?? LayeredFlowOrder.nil
			if LayeredFlowGraph.node($s.model, first_node).kind == ExternalPort {
				side = if (forward) West else East
				sorted = LayeredFlowOrder.dummies_by_port_positions($s.model, n, side)
				# Clear the holder's order first so `h` holds the only reference.
				$s = LayeredFlowOrder.set_holder($s, nested, { ..h, order: [] })
				$s = LayeredFlowOrder.set_holder($s, nested, { ..h, order: h.order.set(start, sorted) ?? [] })
			} else {
				$s = LayeredFlowOrder.set_first_layer_order($s, nested, forward)
			}
			$s = LayeredFlowOrder.sweep($s, nested, forward, first_sweep)
			order = LayeredFlowOrder.holder($s, nested).order
			LayeredFlowOrder.ports_by_dummy_positions($s, order, n, forward)
		}
	}

	## The hierarchical port dummies inside a subgraph, in the order of the
	## subgraph's ports on one side (east and north top down, west and south
	## bottom up).
	dummies_by_port_positions : Model, U64, LayeredFlowGraph.Side -> List(U64)
	dummies_by_port_positions = |m, n, side| {
		on_side = LayeredFlowGraph.ports_on(m, n, side)
		ordered = match side {
			East | North => on_side
			_ => on_side.rev()
		}
		ordered.keep_if(|p| LayeredFlowGraph.port(m, p).inside_connections).map(|p| LayeredFlowGraph.port(m, p).dummy)
	}

	## Order a subgraph's ports on one side like the dummies standing in for
	## them in the subgraph's last (or first) layer.
	ports_by_dummy_positions : State, List(List(U64)), U64, Bool -> State
	ports_by_dummy_positions = |s, order, parent, right_most| {
		if order.is_empty() {
			return s
		}
		end = if (right_most) order.len() - 1 else 0
		last_layer = order.get(end) ?? []
		start = if (right_most) 0 else last_layer.len().to_i64_wrap() - 1
		first = last_layer.get(start.to_u64_wrap()) ?? LayeredFlowOrder.nil
		if LayeredFlowGraph.node(s.model, first).kind != ExternalPort {
			s
		} else {
			pnode = LayeredFlowGraph.node(s.model, parent)
			side = if (right_most) East else West
			var $j = start
			var $ports = pnode.ports
			for i in 0..<pnode.ports.len() {
				p = pnode.ports.get(i) ?? 0
				port = LayeredFlowGraph.port(s.model, p)
				if port.side == side and port.inside_connections {
					d = last_layer.get($j.to_u64_wrap()) ?? LayeredFlowOrder.nil
					origin = match LayeredFlowGraph.node(s.model, d).origin {
						PortDummy(q) => q
						_ => p
					}
					$ports = $ports.set(i, origin) ?? []
					$j = if (right_most) $j + 1 else $j - 1
				}
			}
			if pnode.ports == $ports {
				s
			} else {
				LayeredFlowOrder.set_ordered_node(s, parent, { ..pnode, ports: $ports })
			}
		}
	}

	## After a subgraph is ordered on its own, its parent's box takes the port
	## order its dummies ended up in, on both sides, and keeps it.
	port_order_on_parent : State, U64 -> State
	port_order_on_parent = |s0, g| {
		h = LayeredFlowOrder.holder(s0, g)
		if !h.external_ports {
			s0
		} else {
			match h.best {
				Some(best) => {
					s1 = LayeredFlowOrder.ports_by_dummy_positions(s0, best.layers, h.parent, True)
					s2 = LayeredFlowOrder.ports_by_dummy_positions(s1, best.layers, h.parent, False)
					pnode = LayeredFlowGraph.node(s2.model, h.parent)
					LayeredFlowOrder.set_ordered_node(s2, h.parent, { ..pnode, port_constraints: FixedOrder })
				}
				None => s0
			}
		}
	}

	# ---------------------------------------------------------------- barycenters

	set_first_layer_order : State, U64, Bool -> State
	set_first_layer_order = |s0, g, forward| {
		h = LayeredFlowOrder.holder(s0, g)
		len = h.order.len()
		start = if (forward) 0 else (if (len == 0) 0 else len - 1)
		nodes = h.order.get(start) ?? []
		# Random barycenters, drawn with the graph's own generator.
		var $s = s0
		var $random = LayeredFlowOrder.graph_random(s0, g)
		for n in nodes {
			(r, d) = LayeredFlowRandom.next_double($random)
			$random = r
			$s = LayeredFlowOrder.note($s, "rand 26")
			$s = { ..$s, bary: $s.bary.set(n, Some(d)) ?? [], summed: $s.summed.set(n, d) ?? [], degree: $s.degree.set(n, 1) ?? [] }
		}
		$s = LayeredFlowOrder.set_graph_random($s, g, $random)
		sorted = LayeredFlowOrder.sort_by_bary($s, nodes)
		h2 = LayeredFlowOrder.holder($s, g)
		cleared = LayeredFlowOrder.set_holder($s, g, { ..h2, order: [] })
		LayeredFlowOrder.set_holder(cleared, g, { ..h2, order: h2.order.set(start, sorted) ?? [] })
	}

	set_graph_random : State, U64, Random -> State
	set_graph_random = |s, g, random| {
		s1 = LayeredFlowOrder.set_holder(s, g, { ..LayeredFlowOrder.holder(s, g), random })
		# The drawing's generator is the minimizer's.
		if (g == s1.root) { ..s1, minimizer_random: random } else s1
	}

	graph_random : State, U64 -> Random
	graph_random = |s, g| if (g == s.root) s.minimizer_random else LayeredFlowOrder.holder(s, g).random

	sort_by_bary : State, List(U64) -> List(U64)
	sort_by_bary = |s, nodes|
		LayeredFlowGraph.sort_by(
			nodes,
			|a, b|
				match (s.bary.get(a) ?? None, s.bary.get(b) ?? None) {
					(Some(x), Some(y)) => if (x < y) -1 else if (x > y) 1 else 0
					(Some(_), None) => -1
					(None, Some(_)) => 1
					(None, None) => 0
				},
		)

	## One layer of a sweep: barycenters from the fixed neighbouring layer.
	minimize_layer : State, U64, U64, Bool, Bool -> State
	minimize_layer = |s0, g, l, forward, first_sweep| {
		h = LayeredFlowOrder.holder(s0, g)
		fixed_index = if (forward) l - 1 else l + 1
		s1 = LayeredFlowOrder.calculate_port_ranks(s0, h.distributor, h.order.get(fixed_index) ?? [], forward)
		nodes = h.order.get(l) ?? []
		first_node = nodes.first() ?? LayeredFlowOrder.nil
		pre_ordered = !first_sweep or LayeredFlowGraph.node(s1.model, first_node).kind == ExternalPort
		s2 = LayeredFlowOrder.calculate_barycenters(s1, g, nodes, forward)
		s3 = LayeredFlowOrder.fill_unknown(s2, g, nodes, pre_ordered)
		sorted = if (nodes.len() > 1) LayeredFlowOrder.sort_by_bary(s3, nodes) else nodes
		h3 = LayeredFlowOrder.holder(s3, g)
		cleared = LayeredFlowOrder.set_holder(s3, g, { ..h3, order: [] })
		LayeredFlowOrder.set_holder(cleared, g, { ..h3, order: h3.order.set(l, sorted) ?? [] })
	}

	calculate_barycenters : State, U64, List(U64), Bool -> State
	calculate_barycenters = |s0, g, nodes, forward| {
		var $s = s0
		for n in nodes {
			$s = { ..$s, visited: $s.visited.set(n, False) ?? [] }
		}
		# Mark before descending so the recursive call receives the
		# only reference to the visited table.
		for n in nodes {
			if !($s.visited.get(n) ?? True) {
				$s = { ..$s, visited: $s.visited.set(n, True) ?? [] }
				$s = LayeredFlowOrder.calculate_barycenter($s, g, n, forward)
			}
		}
		$s
	}

	## The fixed ports a free port is connected to: sources of its incoming
	## edges sweeping forward, targets of its outgoing edges sweeping back.
	fixed_ports : Model, U64, Bool -> List(U64)
	fixed_ports = |m, p, forward| {
		port = LayeredFlowGraph.port(m, p)
		if forward {
			port.incoming.map(|e| LayeredFlowGraph.edge(m, e).source)
		} else {
			port.outgoing.map(|e| LayeredFlowGraph.edge(m, e).target)
		}
	}

	calculate_barycenter : State, U64, U64, Bool -> State
	calculate_barycenter = |s0, g, n, forward| {
		var $s = s0
		var $degree = 0
		var $summed = 0.0
		layer = LayeredFlowGraph.node($s.model, n).layer
		for p in LayeredFlowGraph.node($s.model, n).ports {
			for fp in LayeredFlowOrder.fixed_ports($s.model, p, forward) {
				fixed_node = LayeredFlowGraph.port($s.model, fp).node
				if LayeredFlowGraph.node($s.model, fixed_node).layer == layer {
					if fixed_node != n {
						if !($s.visited.get(fixed_node) ?? True) {
							$s = { ..$s, visited: $s.visited.set(fixed_node, True) ?? [] }
							$s = LayeredFlowOrder.calculate_barycenter($s, g, fixed_node, forward)
						}
						$degree = $degree + ($s.degree.get(fixed_node) ?? 0)
						$summed = $summed + ($s.summed.get(fixed_node) ?? 0)
					}
				} else {
					$summed = $summed + ($s.port_ranks.get(fp) ?? 0)
					$degree = $degree + 1
				}
			}
		}
		if $degree > 0 {
			(r, f) = LayeredFlowRandom.next_float(LayeredFlowOrder.graph_random($s, g))
			$s = LayeredFlowOrder.set_graph_random($s, g, r)
			$summed = $summed + (f * 0.07000000029802322 - 0.03500000014901161)
			$s = { ..$s, bary: $s.bary.set(n, Some($summed / $degree.to_f64())) ?? [] }
		} else {
			$s = { ..$s, bary: $s.bary.set(n, None) ?? [] }
		}
		{ ..$s, summed: $s.summed.set(n, $summed) ?? [], degree: $s.degree.set(n, $degree) ?? [] }
	}

	fill_unknown : State, U64, List(U64), Bool -> State
	fill_unknown = |s0, g, nodes, pre_ordered| {
		var $s = s0
		if pre_ordered {
			var $last = -1.0
			# Reuse the next known position across a run of unknowns.
			var $j = 0.U64
			for k in 0..<nodes.len() {
				n = nodes.get(k) ?? 0
				value = match $s.bary.get(n) ?? None {
					Some(v) => v
					None => {
						var $next = $last + 1
						var $searching = True
						$j = $j.max(k + 1)
						while $searching and $j < nodes.len() {
							match $s.bary.get(nodes.get($j) ?? 0) ?? None {
								Some(x) => {
									$next = x
									$searching = False
								}
								None => {
									$j = $j + 1
								}
							}
						}
						v = ($last + $next) / 2
						$s = { ..$s, bary: $s.bary.set(n, Some(v)) ?? [], summed: $s.summed.set(n, v) ?? [], degree: $s.degree.set(n, 1) ?? [] }
						v
					}
				}
				$last = value
			}
			$s
		} else {
			s = $s
			max_bary = nodes.fold(
				0.0,
				|acc, n|
					match s.bary.get(n) ?? None {
						Some(v) => acc.max(v)
						None => acc
					},
			) + 2
			for n in nodes {
				if ($s.bary.get(n) ?? None) == None {
					(r, f) = LayeredFlowRandom.next_float(LayeredFlowOrder.graph_random($s, g))
					$s = LayeredFlowOrder.set_graph_random($s, g, r)
					v = f * max_bary - 1
					$s = { ..$s, bary: $s.bary.set(n, Some(v)) ?? [], summed: $s.summed.set(n, v) ?? [], degree: $s.degree.set(n, 1) ?? [] }
				}
			}
			$s
		}
	}

	# ---------------------------------------------------------------- ports

	## Port ranks of a layer: outgoing ports when sweeping forward, incoming
	## when sweeping back.
	calculate_port_ranks : State, Distributor, List(U64), Bool -> State
	calculate_port_ranks = |s0, distributor, layer, outputs| {
		var $s = s0
		var $consumed = 0.0
		for n in layer {
			ports = LayeredFlowGraph.node($s.model, n).ports
			if outputs {
				s = $s
				outs = ports.keep_if(|p| !LayeredFlowGraph.port(s.model, p).outgoing.is_empty())
				match distributor {
					NodeRelative => {
						incr = 1.0 / (outs.len().to_f64() + 1)
						var $pos = $consumed + incr
						for p in outs {
							$s = { ..$s, port_ranks: $s.port_ranks.set(p, $pos) ?? [] }
							$pos = $pos + incr
						}
						$consumed = $consumed + 1
					}
					LayerTotal => {
						var $pos = 0.0
						for p in outs {
							$pos = $pos + 1
							$s = { ..$s, port_ranks: $s.port_ranks.set(p, $consumed + $pos) ?? [] }
						}
						$consumed = $consumed + $pos
					}
				}
			} else {
				s = $s
				ins = ports.keep_if(|p| !LayeredFlowGraph.port(s.model, p).incoming.is_empty())
				north = ins.count_if(|p| LayeredFlowGraph.port(s.model, p).side == North)
				match distributor {
					NodeRelative => {
						incr = 1.0 / (ins.len().to_f64() + 1)
						var $north_pos = $consumed + north.to_f64() * incr
						var $rest_pos = $consumed + 1 - incr
						for p in ins {
							if LayeredFlowGraph.port($s.model, p).side == North {
								$s = { ..$s, port_ranks: $s.port_ranks.set(p, $north_pos) ?? [] }
								$north_pos = $north_pos - incr
							} else {
								$s = { ..$s, port_ranks: $s.port_ranks.set(p, $rest_pos) ?? [] }
								$rest_pos = $rest_pos - incr
							}
						}
						$consumed = $consumed + 1
					}
					LayerTotal => {
						var $north_pos = $consumed + north.to_f64()
						var $rest_pos = $consumed + ins.len().to_f64()
						for p in ins {
							if LayeredFlowGraph.port($s.model, p).side == North {
								$s = { ..$s, port_ranks: $s.port_ranks.set(p, $north_pos) ?? [] }
								$north_pos = $north_pos - 1
							} else {
								$s = { ..$s, port_ranks: $s.port_ranks.set(p, $rest_pos) ?? [] }
								$rest_pos = $rest_pos - 1
							}
						}
						$consumed = $consumed + ins.len().to_f64()
					}
				}
			}
		}
		$s
	}

	distribute_while_sweeping : State, U64, U64, Bool -> State
	distribute_while_sweeping = |s0, g, l, forward| {
		h = LayeredFlowOrder.holder(s0, g)
		free_layer = h.order.get(l) ?? []
		var $s = s0
		for k in 0..<free_layer.len() {
			n = free_layer.get(k) ?? 0
			$s = { ..$s, node_pos: $s.node_pos.set(n, k) ?? [] }
		}
		side = if (forward) West else East
		not_first = if (forward) l != 0 else l + 1 != h.order.len()
		if not_first {
			fixed_layer = h.order.get(if (forward) l - 1 else l + 1) ?? []
			$s = LayeredFlowOrder.calculate_port_ranks($s, h.distributor, fixed_layer, forward)
			for n in free_layer {
				$s = LayeredFlowOrder.distribute_ports($s, n, side)
			}
			$s = LayeredFlowOrder.calculate_port_ranks($s, h.distributor, free_layer, !forward)
			for n in fixed_layer {
				if LayeredFlowGraph.node($s.model, n).nested == LayeredFlowOrder.nil {
					$s = LayeredFlowOrder.distribute_ports($s, n, LayeredFlowGraph.opposed(side))
				}
			}
			$s
		} else {
			for n in free_layer {
				$s = LayeredFlowOrder.distribute_ports($s, n, side)
			}
			$s
		}
	}

	distribute_ports : State, U64, LayeredFlowGraph.Side -> State
	distribute_ports = |s0, n, side| {
		node = LayeredFlowGraph.node(s0.model, n)
		if node.port_constraints == FixedOrder or node.port_constraints == FixedPos {
			s0
		} else {
			s1 = LayeredFlowOrder.port_barycenters(s0, n, LayeredFlowGraph.ports_on(s0.model, n, side))
			s2 = LayeredFlowOrder.port_barycenters(s1, n, LayeredFlowGraph.ports_on(s1.model, n, South))
			s3 = LayeredFlowOrder.port_barycenters(s2, n, LayeredFlowGraph.ports_on(s2.model, n, North))
			LayeredFlowOrder.sort_ports(s3, n)
		}
	}

	port_barycenters : State, U64, List(U64) -> State
	port_barycenters = |s0, n, ports| {
		var $s = s0
		var $min = 0.0
		var $max = 0.0
		var $in_layer = []
		layer = LayeredFlowGraph.node(s0.model, n).layer
		for p in ports {
			port = LayeredFlowGraph.port($s.model, p)
			var $sum = 0.0
			var $is_in_layer = False
			for e in port.outgoing {
				if !$is_in_layer {
					t = LayeredFlowGraph.edge($s.model, e).target
					if LayeredFlowGraph.node($s.model, LayeredFlowGraph.port($s.model, t).node).layer == layer {
						$is_in_layer = True
					} else {
						$sum = $sum + ($s.port_ranks.get(t) ?? 0)
					}
				}
			}
			for e in port.incoming {
				if !$is_in_layer {
					src = LayeredFlowGraph.edge($s.model, e).source
					if LayeredFlowGraph.node($s.model, LayeredFlowGraph.port($s.model, src).node).layer == layer {
						$is_in_layer = True
					} else {
						$sum = $sum - ($s.port_ranks.get(src) ?? 0)
					}
				}
			}
			if $is_in_layer {
				$in_layer = $in_layer.append(p)
			} else {
				deg = LayeredFlowGraph.degree(port)
				if deg > 0 {
					b = $sum / deg.to_f64()
					$s = { ..$s, port_bary: $s.port_bary.set(p, b) ?? [] }
					$min = $min.min(b)
					$max = $max.max(b)
				}
			}
		}
		if $in_layer.is_empty() {
			$s
		} else {
			# Ports with edges within the layer go to the end facing their
			# other ends.
			node_index = ($s.node_pos.get(n) ?? 0) + 1
			layer_nodes = LayeredFlowGraph.graph($s.model, LayeredFlowGraph.node($s.model, n).graph).layers.get(layer) ?? []
			layer_size = layer_nodes.len() + 1
			for p in $in_layer {
				port = LayeredFlowGraph.port($s.model, p)
				s = $s
				ends = port.incoming.map(|e| LayeredFlowGraph.edge(s.model, e).source).concat(port.outgoing.map(|e| LayeredFlowGraph.edge(s.model, e).target))
				var $sum = 0
				var $count = 0.U64
				for q in ends {
					qn = LayeredFlowGraph.port($s.model, q).node
					if LayeredFlowGraph.node($s.model, qn).layer == layer {
						$sum = $sum + ($s.node_pos.get(qn) ?? 0) + 1
						$count = $count + 1
					}
				}
				b = if ($count > 0) $sum.to_f64() / $count.to_f64() else 0
				value = match port.side {
					East => if (b < node_index.to_f64()) $min - b else $max + (layer_size.to_f64() - b)
					West => if (b < node_index.to_f64()) $max + b else $min - (layer_size.to_f64() - b)
					_ => $s.port_bary.get(p) ?? 0
				}
				$s = { ..$s, port_bary: $s.port_bary.set(p, value) ?? [] }
			}
			$s
		}
	}

	sort_ports : State, U64 -> State
	sort_ports = |s, n| {
		node = LayeredFlowGraph.node(s.model, n)
		sorted = LayeredFlowGraph.sort_by(
			node.ports,
			|a, b| {
				pa = LayeredFlowGraph.port(s.model, a)
				pb = LayeredFlowGraph.port(s.model, b)
				sa = LayeredFlowGraph.side_index(pa.side)
				sb = LayeredFlowGraph.side_index(pb.side)
				if sa != sb {
					if (sa < sb) -1 else 1
				} else {
					ba = s.port_bary.get(a) ?? 0
					bb = s.port_bary.get(b) ?? 0
					if ba == 0 and bb == 0 {
						0
					} else if ba == 0 {
						-1
					} else if bb == 0 {
						1
					} else if ba < bb {
						-1
					} else if ba > bb {
						1
					} else {
						0
					}
				}
			},
		)
		if sorted == node.ports {
			s
		} else {
			LayeredFlowOrder.set_ordered_node(s, n, { ..node, ports: sorted })
		}
	}

	# Release the model's reference before writing a changed port order.
	set_ordered_node : State, U64, LayeredFlowGraph.Node -> State
	set_ordered_node = |s, n, node| {
		var $nodes = s.model.nodes
		rest = { ..s, model: { ..s.model, nodes: [] } }
		if n < $nodes.len() {
			$nodes = $nodes.set(n, node) ?? []
		}
		{ ..rest, model: { ..rest.model, nodes: $nodes } }
	}

	# ---------------------------------------------------------------- crossings

	## All crossings of a graph's current order: between each pair of
	## neighbouring layers, plus edges within the first and last layers.
	count_all : Model, List(I64), List(List(U64)) -> (List(I64), I64)
	count_all = |model, cross_pos, order|
		if order.is_empty() {
			(cross_pos, 0)
		} else {
			var $pos = cross_pos
			first = order.first() ?? []
			last = order.last() ?? []
			(p1, c1) = LayeredFlowOrder.in_layer_crossings(model, $pos, first, West)
			(p2, c2) = LayeredFlowOrder.in_layer_crossings(model, p1, last, East)
			$pos = p2
			var $total = c1 + c2
			for l in 0..<(order.len() - 1) {
				(p3, c3) = LayeredFlowOrder.between_layers(model, $pos, order.get(l) ?? [], order.get(l + 1) ?? [])
				$pos = p3
				$total = $total + c3
			}
			# Reset just this graph's ports. The next graph must see a
			# zero table without copying all the other graphs' entries.
			for layer in order {
				for n in layer {
					for p in LayeredFlowGraph.node(model, n).ports {
						$pos = $pos.set(p, 0) ?? []
					}
				}
			}
			($pos, $total)
		}

	## Ports of a node on one side, in the order the counter lists them.
	side_ports : Model, U64, LayeredFlowGraph.Side, Bool -> List(U64)
	side_ports = |m, n, side, top_down| {
		view = LayeredFlowGraph.ports_on(m, n, side)
		if side == East {
			if (top_down) view else view.rev()
		} else if top_down {
			view.rev()
		} else {
			view
		}
	}

	between_layers : Model, List(I64), List(U64), List(U64) -> (List(I64), I64)
	between_layers = |m, pos0, left, right| {
		var $pos = pos0
		var $ports = []
		for n in left {
			for p in LayeredFlowOrder.side_ports(m, n, East, True) {
				$pos = $pos.set(p, $ports.len().to_i64_wrap()) ?? []
				$ports = $ports.append(p)
			}
		}
		var $k = right.len()
		while $k > 0 {
			$k = $k - 1
			n = right.get($k) ?? 0
			for p in LayeredFlowOrder.side_ports(m, n, West, False) {
				$pos = $pos.set(p, $ports.len().to_i64_wrap()) ?? []
				$ports = $ports.append(p)
			}
		}
		positions = $pos
		(positions, LayeredFlowOrder.count_on_ports(m, positions, $ports))
	}

	## Crossings on a sequence of ports: an edge from a port to a later port
	## crosses every edge already open at a position before its end.
	count_on_ports : Model, List(I64), List(U64) -> I64
	count_on_ports = |m, pos, ports| {
		size = ports.len()
		var $tree = PrefixCounts.create(size)
		var $per_index = List.repeat(0, size)
		var $crossings = 0
		position_of = |p| pos.get(p) ?? 0
		for p in ports {
			idx = position_of(p).max(0).to_u64_wrap()
			# Remove all open edges ending here.
			count_here = $per_index.get(idx) ?? 0
			if count_here > 0 {
				$per_index = $per_index.set(idx, 0) ?? []
				$tree = PrefixCounts.add($tree, idx, 0 - count_here)
			}
			port = LayeredFlowGraph.port(m, p)
			var $ends = []
			for e in port.incoming.concat(port.outgoing) {
				edge = LayeredFlowGraph.edge(m, e)
				other = if (edge.source == p) edge.target else edge.source
				end = position_of(other)
				if end > position_of(p) {
					sum = PrefixCounts.before($tree, end.to_u64_wrap())
					$crossings = $crossings + sum
					$ends = $ends.append(end)
				}
			}
			# The engine pushes ends on a stack and adds them in reverse; adding
			# is order-independent.
			for end in $ends {
				ei = end.to_u64_wrap()
				if ei < size {
					$per_index = $per_index.set(ei, ($per_index.get(ei) ?? 0) + 1) ?? []
					$tree = PrefixCounts.add($tree, ei, 1)
				}
			}
		}
		$crossings
	}

	in_layer_crossings : Model, List(I64), List(U64), LayeredFlowGraph.Side -> (List(I64), I64)
	in_layer_crossings = |m, pos0, nodes, side| {
		var $pos = pos0
		var $ports = []
		for n in nodes {
			for p in LayeredFlowOrder.side_ports(m, n, side, True) {
				$pos = $pos.set(p, $ports.len().to_i64_wrap()) ?? []
				$ports = $ports.append(p)
			}
		}
		positions = $pos
		size = $ports.len()
		var $open = List.repeat(0, size)
		var $open_total = 0
		var $crossings = 0
		position_of = |p| positions.get(p) ?? 0
		same_layer = |e| LayeredFlowGraph.node(m, LayeredFlowGraph.source_node(m, e)).layer == LayeredFlowGraph.node(m, LayeredFlowGraph.target_node(m, e)).layer
		for p in $ports {
			idx = position_of(p).max(0).to_u64_wrap()
			$open_total = $open_total - ($open.get(idx) ?? 0)
			$open = $open.set(idx, 0) ?? []
			port = LayeredFlowGraph.port(m, p)
			var $between = 0
			var $ends = []
			for e in port.incoming.concat(port.outgoing) {
				if same_layer(e) {
					edge = LayeredFlowGraph.edge(m, e)
					other = if (edge.source == p) edge.target else edge.source
					end = position_of(other)
					if end > position_of(p) {
						var $sum = 0
						for k in 0..<end.to_u64_wrap() {
							$sum = $sum + ($open.get(k) ?? 0)
						}
						$crossings = $crossings + $sum
						$ends = $ends.append(end)
					}
				} else {
					$between = $between + 1
				}
			}
			$crossings = $crossings + $open_total * $between
			for end in $ends {
				ei = end.to_u64_wrap()
				if ei < size {
					$open = $open.set(ei, ($open.get(ei) ?? 0) + 1) ?? []
					$open_total = $open_total + 1
				}
			}
		}
		(positions, $crossings)
	}

	# ---------------------------------------------------------------- result

	## Write the best order of each graph back to the graph: layers and port
	## lists; nodes then keep their port order.
	transfer : State -> Model
	transfer = |s| {
		var $m = s.model
		for h in s.holders {
			match h.best {
				Some(best) => {
					graph = LayeredFlowGraph.graph($m, h.graph)
					$m = LayeredFlowGraph.set_graph($m, h.graph, { ..graph, layers: best.layers })
					for entry in best.ports {
						node = LayeredFlowGraph.node($m, entry.node)
						constraints = if (node.port_constraints == FixedOrder or node.port_constraints == FixedPos) node.port_constraints else FixedOrder
						$m = LayeredFlowGraph.set_node($m, entry.node, { ..node, ports: entry.ports, port_constraints: constraints })
					}
				}
				None => {}
			}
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

## Test helper: the drawing's graph of `text`, layered, and the diagram
## index of each node of each layer.
test_layered : Str -> { setup : LayeredFlowImport.Setup, model : LayeredFlowGraph.Model }
test_layered = |text| {
	setup = test_setup(text)
	m = setup.model
	{ setup, model: LayeredFlowLayers.prepare(m, 0, LayeredFlowLayers.features(m, 0, False)) }
}

test_ids : LayeredFlowImport.Setup, LayeredFlowGraph.Model -> List(List(U64))
test_ids = |setup, m| LayeredFlowGraph.graph(m, 0).layers.map(|layer| layer.map(|n| setup.node_of.find_first_index(|x| x == n) ?? 99))

## Ordering moves y below x to keep q --> y clear of r's edges. Recorded:
## ELK places r, q at y 93, 177.5 and z, x, y at y 12, 93, 174.
expect {
	r = test_layered("flowchart LR\n    r --> z\n    r --> y\n    r --> x\n    q --> y\n")
	ordered = LayeredFlowOrder.minimize(r.model, True)
	test_ids(r.setup, ordered) == [[0, 4], [1, 3, 2]]
}

## The random tie-breaks come from a generator seeded as the engine seeds
## it, so the same graph is ordered the same way, draw for draw.
expect {
	r = test_layered("flowchart LR\n    a --> b\n    a --> c\n    d --> b\n    d --> c\n    e --> b\n")
	first = LayeredFlowOrder.minimize_traced(r.model, 0, True, True, [])
	second = LayeredFlowOrder.minimize_traced(r.model, 0, True, True, [])
	first.trace == second.trace and first.trace.any(|line| line.starts_with("rand")) and first.model == second.model
}

## Ordering keeps every layer's nodes; it only reorders them.
expect {
	r = test_layered("flowchart LR\n    a --> b --> c\n    a --> c\n    d --> b\n    d --> e --> c\n")
	before = test_ids(r.setup, r.model)
	after = test_ids(r.setup, LayeredFlowOrder.minimize(r.model, True))
	before.len() == after.len() and List.map2(before, after, |x, y| x.len() == y.len() and x.all(|n| y.contains(n))).all(|ok| ok)
}

## A previous subgraph's path counts cannot influence the next decision,
## even when a destination has two incoming edges from the same port.
expect {
	parent = { ..LayeredFlowGraph.blank_node, ports: [0, 1] }
	source = { ..LayeredFlowGraph.blank_node, graph: 1, ports: [2] }
	target = { ..LayeredFlowGraph.blank_node, graph: 1, ports: [3] }
	east = { ..LayeredFlowGraph.blank_port, side: East, node: 0 }
	model = {
		graphs: [LayeredFlowGraph.blank_graph, { ..LayeredFlowGraph.blank_graph, parent: 0 }],
		nodes: [parent, source, target],
		ports: [east, east, { ..east, node: 1, outgoing: [0, 1] }, { ..LayeredFlowGraph.blank_port, side: West, node: 2, incoming: [0, 1] }],
		edges: List.repeat({ ..LayeredFlowGraph.blank_edge, source: 2, target: 3 }, 2),
		loops: [],
	}
	stale = List.repeat({ graph: 0, edges: 9, hier: 10, random: 0 }, 3)
	(decision, counts) = LayeredFlowOrder.bottom_up({ model, graph: 1, order: [[1], [2]] }, stale)
	decision and counts.get(2) == Ok({ graph: 1, edges: 2, hier: 0, random: 2 })
}
