import layout.Constrained
import layout.Geom
import layout.Layered
import layout.StressLayout
import layout.Tree

Generators := [].{
	# These distinct endpoint pairs all fall in slot zero of the
	# original ring index. Generate them by joining complementary
	# residues so the fixture itself need not scan every pair.
	colliding_pairs : U64 -> List({ from : U64, to : U64 })
	colliding_pairs = |n| {
		capacity = 2 * n + 1
		span = 2 * n
		var $heads = List.repeat(span, capacity)
		var $next = List.repeat(span, span)
		for k in 0..<span {
			slot = (span + k).times_wrap(14029467366897019727) % capacity
			$next = $next.set(k, $heads.get(slot) ?? span) ?? []
			$heads = $heads.set(slot, k) ?? []
		}
		var $edges = List.with_capacity(n)
		for from in 0..<span {
			a = from.times_wrap(11400714819323198485)
			# Remainder needed with and without overflow in the sum.
			for slot in [(capacity - a % capacity) % capacity, (18_446_744_073_709_551_615.U64 - a).plus_wrap(1) % capacity] {
				var $k = $heads.get(slot) ?? span
				while $k < span {
					to = span + $k
					if a.plus_wrap(to.times_wrap(14029467366897019727)) % capacity == 0 {
						$edges = $edges.append({ from, to })
						if $edges.len() == n {
							return $edges
						}
					}
					$k = $next.get($k) ?? span
				}
				if a == 0 {
					break
				}
			}
		}
		$edges
	}

	indices : U64 -> List(U64)
	indices = |n| List.repeat(0, n).map_with_index(|_, i| i)

	Graph : { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }

	graph : Str, U64, U64 -> Graph
	graph = |name, n, seed| {
		if name == "label_span" {
			return { nodes: List.repeat({ width: 1, height: 2 }, 2), edges: [{ from: 0, to: 1 }] }
		}
		if name == "order_span" {
			return Generators.branches(n // 2)
		}
		if name == "exact_gap_repeated" {
			# Each gap is a complete two-by-two graph. All orders
			# have one crossing per gap, so proving the bound matters.
			if n < 4 or n % 2 != 0 {
				crash "repeated gaps require at least two complete pairs of nodes"
			}
			return {
				nodes: List.repeat({ width: 24, height: 16 }, n),
				edges: Generators.indices(4 * (n // 2 - 1)).map(
					|i| {
						start = i // 4 * 2
						{ from: start + i % 2, to: start + 2 + i // 2 % 2 }
					},
				),
			}
		}
		# A complete two-by-two gap always has a crossing. Grow its
		# multiplicity, precede it with a chain or add isolated nodes.
		if name.starts_with("exact_gap_") {
			if n < 4 {
				crash "need at least four nodes or edges"
			}
			deep = name == "exact_gap_deep"
			parallel = name == "exact_gap_parallel"
			k = if deep {
				n - 4
			} else {
				0
			}
			count = if parallel {
				n
			} else {
				4
			}
			gap = Generators.indices(count).map(|i| { from: k + i % 2, to: k + 2 + i // 2 % 2 })
			edges = if k == 0 {
				gap
			} else {
				Generators.indices(k).map(|i| { from: i, to: i + 1 }).append({ from: k - 1, to: k + 1 }).concat(gap)
			}
			return {
				nodes: List.repeat(
					{ width: 24, height: 16 },
					if parallel {
						4
					} else {
						n
					},
				),
				edges,
			}
		}
		# Size counts input edges for dense graphs. The two square
		# cases have the same node and edge counts but different
		# numbers of distinct neighbors.
		if name == "clique_edges" {
			count = (((1 + 8 * n.to_f64()).sqrt() + 1) / 2).to_u64_wrap()
			if count * (count - 1) // 2 != n {
				crash "clique edge count must be triangular"
			}
			edges = Generators.indices(count).join_map(|i| Generators.indices(i).map(|j| { from: i, to: j }))
			return { nodes: List.repeat({ width: 24, height: 16 }, count), edges }
		}
		if name == "bipartite_edges" or name == "parallel_cycle_edges" {
			half = n.to_f64().sqrt().to_u64_wrap()
			if half * half != n or half % 2 != 0 or half == 0 {
				crash "expected the square of a positive even number"
			}
			count = 2 * half
			edges = if name == "bipartite_edges" {
				Generators.indices(half).join_map(|i| Generators.indices(half).map(|j| { from: i, to: j + half }))
			} else {
				Generators.indices(count).join_map(|i| List.repeat({ from: i, to: (i + 1) % count }, half // 2))
			}
			return { nodes: List.repeat({ width: 24, height: 16 }, count), edges }
		}
		# The size of this fixture counts unit edges after splitting.
		# A chain of h nodes contributes h-1. Each of h other nodes
		# lies on a path between the same endpoints, adding h-1 more.
		if name == "longspan" {
			h = (n.to_f64() + 1).sqrt().to_u64_wrap()
			if h < 3 or h * h - 1 != n {
				crash "longspan requires a unit-edge count one below a square"
			}
			return Generators.branches(h)
		}
		nodes = if name == "model_order" {
			Generators.indices(n).map(|i| { width: ([10.0, 3.0, 8.0].get(i % 3) ?? 10), height: ([10.0, 3.0, 8.0].get(i % 3) ?? 10) })
		} else {
			List.repeat({ width: 24, height: 16 }, n)
		}
		edges = if n < 2 or name == "edgeless" {
			[]
		} else if name == "model_order" {
			# Independent three-node, ten-edge copies of the layering witness.
			# The size ladder uses multiples of three, so all endpoints exist.
			bytes = [10.U64, 10, 3, 8]
			Generators.indices((n / 3) * 10).map(
				|i| {
					base = (i / 10) * 3
					{ from: base + (bytes.get((3 + 2 * (i % 10)) % 4) ?? 0) % 3, to: base + (bytes.get((4 + 2 * (i % 10)) % 4) ?? 0) % 3 }
				},
			)
		} else if name == "incoming_ports" {
			Generators.indices(n - 1).map(|i| { from: i + 1, to: 0 })
		} else if name == "reversed_ports" {
			Generators.indices(n - 1).map(|i| { from: n - 1 - i, to: 0 })
		} else if name == "parallel_ports" {
			List.repeat({ from: 0, to: 1 }, n - 1)
		} else if name == "star" {
			Generators.indices(n - 1).map(|i| { from: 0, to: i + 1 })
		} else if name == "binary" or name == "binary_chord" {
			links = Generators.indices(n - 1).map(|i| { from: i // 2, to: i + 1 })
			if name == "binary_chord" and n >= 3 {
				links.append({ from: 1, to: 2 })
			} else {
				links
			}
		} else if name == "comb" {
			half = n // 2
			Generators.indices(n - 1).map(
				|i| {
					child = i + 1
					{
						from: if child < half {
							i
						} else {
							child - half
						},
						to: child,
					}
				},
			)
		} else if name == "collision_hubs" {
			Generators.colliding_pairs(n // 4)
		} else if name == "double_star" or name == "reverse_hubs" or name == "shuffled_hubs" or name == "parallel_hubs" {
			# Keep the same degrees at the two hubs, changing only how
			# many distinct neighbors each hub has.
			[{ from: 0, to: 1 }].concat(
				Generators.indices(n - 2).map(
					|i| {
						hub = i % 2
						{
							from: hub,
							to: if name == "parallel_hubs" {
								2 + hub
							} else if name == "reverse_hubs" {
								n - 1 - i
							} else if name == "shuffled_hubs" {
								# 101 and n - 2 are coprime on the measured ladder.
								2 + (101 * i) % (n - 2)
							} else {
								2 + i
							},
						}
					},
				),
			)
		} else if name == "path_isolate" {
			Generators.indices(n - 2).map(|i| { from: i + 1, to: i + 2 })
		} else if name == "folded_path" {
			node = |i| if i % 2 == 0 {
				i // 2
			} else {
				n - 1 - i // 2
			}
			Generators.indices(n - 1).map(|i| { from: node(i), to: node(i + 1) })
		} else if name == "cycle" or name == "cycle_chord" or name == "cycle_shortcuts" {
			ring = Generators.indices(n).map(|i| { from: i, to: (i + 1) % n })
			if name == "cycle" or n < 4 {
				ring
			} else {
				count = if name == "cycle_chord" {
					1
				} else {
					(n // 2).min(8)
				}
				ring.concat(Generators.indices(count).map(|i| { from: i, to: i + n // 2 }))
			}
		} else if name == "cycle_chords" {
			Generators.indices(n).map(|i| { from: i, to: (i + 1) % n }).concat(
				Generators.indices(n).map(|i| { from: i, to: (i + n / 2 + seed % n) % n }),
			)
		} else if name == "disconnected_interleaved" {
			# Consecutive nodes belong to different paths. Distribute
			# any leftover vertices across the first paths.
			step = (n // 4).max(1)
			Generators.indices(n - step).map(|i| { from: i, to: i + step })
		} else if name == "disconnected" {
			Generators.indices(n - 1).keep_if(|i| i % 4 != 3).map(|i| { from: i, to: i + 1 })
		} else if name == "fan" or name == "fan_control" {
			# One hub joins every node on the next layer. Move it from
			# the beginning to the end without changing the degrees.
			half = n // 2
			hub = if name == "fan" {
				0
			} else {
				half - 1
			}
			Generators.indices(half).map(|i| { from: i, to: half }).concat(Generators.indices(n - half - 1).map(|i| { from: hub, to: half + 1 + i }))
		} else if name == "bands" {
			half = n / 2
			Generators.indices(half).map(|i| { from: i, to: half + (half - i - 1) })
		} else if name == "dag" or name == "dag_reversed" or name == "dag_cycles" {
			# A flowchart-like acyclic graph: every node after the first hangs
			# from a nearby earlier node, and every third node also joins from
			# a second, farther one, so edges span several layers.
			forward = Generators.indices(n - 1).fold(
				[],
				|acc, k| {
					i = k + 1
					h = Generators.mix(i, seed)
					parent = i - 1 - h % i.min(4)
					first = acc.append({ from: parent, to: i })
					if i % 3 == 0 and i > 4 {
						other = i - 2 - (h // 7) % (i - 1).min(12)
						if other == parent {
							first
						} else {
							first.append({ from: other, to: i })
						}
					} else {
						first
					}
				},
			)
			if name == "dag_reversed" {
				# The same graph with node indices reversed, so every edge runs
				# from a higher index to a lower one.
				forward.map(|e| { from: n - 1 - e.from, to: n - 1 - e.to })
			} else if name == "dag_cycles" {
				# Every tenth node also points back to an ancestor, closing cycles.
				forward.concat(Generators.indices(n / 10).keep_if(|k| k > 0).map(|k| { from: k * 10, to: k * 10 - 1 - Generators.mix(k, seed) % 6 }))
			} else {
				forward
			}
		} else if name == "deep" {
			# A chain with a skip edge every node: long edges and many layers.
			Generators.indices(n - 1).map(|i| { from: i, to: i + 1 }).concat(Generators.indices(n).keep_if(|i| i + 5 < n).map(|i| { from: i, to: i + 5 }))
		} else if name == "grid_pair" or name == "grid_interleaved" {
			# Preserve the edge order, changing only the node indices.
			half = n // 2
			component = Generators.graph("grid_dag", half, seed)
			id = |v, copy| if name == "grid_interleaved" {
				v * 2 + copy
			} else {
				v + copy * half
			}
			[0.U64, 1].join_map(|copy| component.edges.map(|edge| { from: id(edge.from, copy), to: id(edge.to, copy) }))
		} else if name == "grid_serpentine" or name == "grid_shuffled" {
			# Keep the edge list in the same order as the row-major
			# control. Only the node indices change.
			grid = Generators.graph("grid_dag", n, seed)
			width = n.to_f64().sqrt().to_u64_wrap().max(1)
			number = |i| if name == "grid_shuffled" {
				# The prime stride permutes every size except multiples of 257.
				step = if (n % 257 == 0) n - 1 else 257
				(i * step + 29) % n
			} else if i // width % 2 == 1 {
				(i // width * width + width).min(n) - 1 - i % width
			} else i
			grid.edges.map(|e| { from: number(e.from), to: number(e.to) })
		} else if name == "grid_dag" or name == "grid_corner" or name == "grid_diagonals" {
			# The scale cases are square. A partial last row is valid too.
			width = n.to_f64().sqrt().to_u64_wrap().max(1)
			ids = Generators.indices(n)
			right = ids.keep_if(|i| i % width + 1 < width and i + 1 < n).map(|i| { from: i, to: i + 1 })
			down = ids.keep_if(|i| i + width < n).map(|i| { from: i, to: i + width })
			links = right.concat(down)
			if name == "grid_corner" and width > 1 {
				links.append({ from: 0, to: n - 1 })
			} else if name == "grid_diagonals" {
				links.concat(ids.keep_if(|i| i % width + 1 < width and i + width + 1 < n).map(|i| { from: i, to: i + width + 1 }))
			} else links
		} else if name == "two_layers" {
			Generators.indices(n // 2).map(|i| { from: i, to: i + n // 2 })
		} else if name == "wide" {
			# One root fanning out to every other node, which all join one sink.
			Generators.indices(n - 2).map(|i| { from: 0, to: i + 1 }).concat(Generators.indices(n - 2).map(|i| { from: i + 1, to: n - 1 }))
		} else if name == "dense_shuffled" {
			# Interleave the two halves and reverse the edges.
			renumber = |i| if (i % 2 == 0) i // 2 else n - 1 - i // 2
			Generators.graph("dense", n, seed).edges.rev().map(|edge| { from: renumber(edge.to), to: renumber(edge.from) })
		} else if name == "dense" {
			# Every node points at its next eight successors.
			Generators.indices(n).fold(
				[],
				|acc, i| Generators.indices(8).fold(
					acc,
					|inner, d| if i + d + 1 < n {
						inner.append({ from: i, to: i + d + 1 })
					} else {
						inner
					},
				),
			)
		} else {
			Generators.indices(n - 1).map(|i| { from: i, to: i + 1 })
		}
		{ nodes, edges }
	}

	branches : U64 -> Graph
	branches = |h| {
		if h < 3 {
			crash "need at least three layers"
		}
		chain = Generators.indices(h - 1).map(|i| { from: i, to: i + 1 })
		sides = Generators.indices(h).join_map(|i| [{ from: 0, to: h + i }, { from: h + i, to: h - 1 }])
		{ nodes: List.repeat({ width: 24, height: 16 }, 2 * h), edges: chain.concat(sides) }
	}

	# The same route grows with the label count. A single label
	# isolates the cost of placing the intervening layers.
	label_span : Graph, U64, Str -> Layered.Input
	label_span = |g, n, mode| {
		placement = match mode {
			"labels_to" | "labels_single" => Near(To)
			"labels_from" => Near(From)
			"labels_center" => Center
			_ => crash "unknown label placement"
		}
		count = if (mode == "labels_single") 1 else n
		edge_labels = List.repeat({ edge: 0, width: 5, height: 1, placement }, count)
		{ ..Layered.default_input, graph: g, min_spans: [{ edge: 0, span: n }], edge_labels }
	}

	# Reject an order rule between the first two layers before
	# constructing any of the long branches' intermediate points.
	reject_order : Layered.Input, Bool -> U64
	reject_order = |input, exact| {
		if exact {
			match Layered.prepare_exact(input, Layered.default_exact_settings) {
				Err([OrderConstraintAcrossLayers(0)]) => 1.U64
				_ => crash "expected a cross-layer order problem"
			}
		} else {
			match Layered.prepare(input, { ..Layered.default_settings, routing: Straight, node_gap: 0 }) {
				Err([OrderConstraintAcrossLayers(0)]) => 1.U64
				_ => crash "expected a cross-layer order problem"
			}
		}
	}

	## A deterministic pseudo-random value for fixture index `i`.
	mix : U64, U64 -> U64
	mix = |i, seed| {
		x = ((i + 1) * 2654435761 + seed * 40503) % 4_294_967_296
		(x.bitwise_xor(x.shr_zf_wrap(13))) % 1_000_003
	}

	tree : Str, U64 -> Tree.Input
	tree = |name, n| {
		if n <= 1 {
			{ width: 24, height: 16, children: [] }
		} else if name == "star" {
			{ width: 24, height: 16, children: List.repeat({ width: 24, height: 16, children: [] }, n - 1) }
		} else {
			# Build from the leaf upward so the fixture itself does not consume
			# one native stack frame per node before measurement begins.
			Generators.indices(n - 1).fold(
				{ width: 24, height: 16, children: [] },
				|child, _| { width: 24, height: 16, children: [child] },
			)
		}
	}

	## Equal boxes, monotone extents in both directions, and interleaved runs.
	boxes : Str, U64 -> List({ width : F64, height : F64 })
	boxes = |name, n| {
		if name == "equal" {
			return List.repeat({ width: 24, height: 16 }, n)
		}
		Generators.indices(n).map(
			|i| {
				width = match name {
					"ordered" => n - i
					"reverse" => i + 1
					"alternating" => if i % 2 == 0 {
						n - i
					} else {
						i + 1
					}
					_ => crash "unknown packing fixture"
				}
				{ width: width.to_f64(), height: 1 }
			},
		)
	}

	## Use straight routing for preparation controls. For the chain
	## cases edges and all nodes except the last have matching indices.
	preparation = |g, operation| {
		ids = Generators.indices(g.edges.len())
		base = { ..Layered.default_input, graph: g }
		straight = { ..Layered.default_settings, routing: Straight }
		match operation {
			"prepare_pins_equal" | "prepare_pins_wide" | "prepare_pins_decreasing" => {
				# Pin one layer in node order. With a very wide first
				# node, clearance for that node tells us little about
				# the small neighbors farther along the row.
				n = g.nodes.len()
				nodes = g.nodes.map_with_index(
					|_, i| {
						width = if i == 0 and operation != "prepare_pins_equal" {
							n.to_f64() * 8
						} else if operation == "prepare_pins_decreasing" {
							2 - i.to_f64() / n.to_f64()
						} else 2
						{ width, height: 1.F64 }
					},
				)
				pins = Generators.indices(n).map(
					|node| { node, x: if (node == 0) 0.F64 else n.to_f64() * 4 + node.to_f64() * 2, y: 0.F64 },
				)
				{ input: { ..base, graph: { ..g, nodes } }, settings: { ..straight, node_gap: 0, pins } }
			}
			"prepare_forward" | "prepare_reverse" | "prepare_same" | "prepare_extremes" => {
				n = g.nodes.len()
				# Empty graphs have no endpoints. Leave one fewer
				# link than nodes in each chain of rules.
				links = Generators.indices(n - n.min(1))
				layer_constraints = match operation {
					"prepare_extremes" => Generators.indices(n).map(
						|i| if i % 2 == 0 {
							FirstLayer(i)
						} else {
							LastLayer(i)
						},
					)
					"prepare_same" => links.map(|i| SameLayer({ first: i, second: i + 1 }))
					_ => {
						rules = links.map(|i| BeforeLayer({ first: i, second: i + 1, minimum_span: 1 }))
						if operation == "prepare_forward" {
							rules
						} else {
							rules.rev()
						}
					}
				}
				{ input: { ..base, layer_constraints }, settings: straight }
			}
			"prepare_plain" => { input: base, settings: straight }
			"prepare_pair_first" | "prepare_pair_mixed" => {
				half = ids.len() // 2
				selected = ids.take_first(half).keep_if(
					|i| if operation == "prepare_pair_first" {
						i == 0
					} else {
						i % 7 == 0
					},
				)
				min_spans = selected.concat(selected.map(|i| i + half)).map(|edge| { edge, span: 2 })
				{ input: { ..base, min_spans }, settings: straight }
			}
			"prepare_grid_first" | "prepare_grid_mixed" => {
				selected = if operation == "prepare_grid_first" {
					ids.take_first(1)
				} else {
					ids.keep_if(|i| i % 7 == 0)
				}
				min_spans = selected.map(|edge| { edge, span: 2 })
				{ input: { ..base, min_spans }, settings: straight }
			}
			"prepare_grid_half" | "prepare_grid_alternating" | "prepare_grid_tenths" | "prepare_grid_tiny" => {
				edge_weights = ids.map(
					|edge| {
						weight = match operation {
							"prepare_grid_tiny" => 1.0e-299.F64
							"prepare_grid_tenths" => 0.1
							"prepare_grid_alternating" if edge % 2 == 1 => 1
							_ => 0.5
						}
						{ edge, weight }
					},
				)
				min_spans = ids.take_first(1).map(|edge| { edge, span: 2 })
				{ input: { ..base, min_spans, edge_weights }, settings: straight }
			}
			"prepare_tenths" | "prepare_mixed_tenths" => {
				edge_weights = ids.map(
					|edge| {
						edge,
						weight: if operation == "prepare_tenths" {
							0.1
						} else {
							(edge % 10 + 1).to_f64() / 10
						},
					},
				)
				{ input: { ..base, edge_weights }, settings: straight }
			}
			"prepare_pins" => { input: base, settings: { ..straight, pins: ids.map(|node| { node, x: 0, y: node.to_f64() * 100 }) } }
			"prepare_boundaries" => { input: { ..base, boundaries: ids.map(|node| { node, outline: Rectangle }) }, settings: straight }
			"prepare_attachments" => { input: { ..base, attachments: ids.join_map(|edge| [{ edge, endpoint: From, attachment: Automatic }, { edge, endpoint: To, attachment: Automatic }]) }, settings: straight }
			"prepare_nonranking" => { input: { ..base, non_ranking_edges: ids }, settings: straight }
			_ => crash "unknown chain metadata"
		}
	}

	## Compare the same prepared layout with and without hints. In the
	## wide graph, the hard rule opposes the reversed order of hints.
	hinted_layout = |g, operation| {
		n = g.nodes.len()
		rules = if n < 4 {
			[]
		} else {
			match operation {
				"hints_shared_hub" | "hints_separate_hubs" => {
					count = (n - 2) // 3
					ids = Generators.indices(count)
					hub = |i| if (operation == "hints_shared_hub") count + 1 else count + 1 + i
					ids.map(|i| { before: i + 1, after: hub(i) }).concat(ids.map(|i| { before: hub(i), after: 2 * count + 1 + i }))
				}
				"hints_hard" => [{ before: 1, after: n - 2 }]
				"hints_join" => Generators.indices(n - 3).map(|i| { before: i + 1, after: n - 2 })
				"hints_fan" => Generators.indices(n - 3).map(|i| { before: 1, after: i + 2 })
				"hints_shuffled_pairs" => Generators.indices(n // 2).map(|i| { before: 2 * i, after: 2 * i + 1 })
				"hints_pairs" => Generators.indices((n - 2) // 2).map(|i| { before: i + 1, after: n - 2 - i })
				"hints_aligned_tree" | "hints_opposed_tree" | "hints_shuffled_tree" => Generators.indices(n - 3).map(|i| { before: i // 2 + 1, after: i + 2 })
				"hints_shuffled_chains" | "hints_skip" | "hints_shuffled_three" | "hints_shuffled_five" | "hints_shuffled_twelve" | "hints_shuffled_thirty_two" | "hints_shuffled_sixty_four" => {
					# Interleave the chains in source order between root and sink.
					stride = match operation {
						"hints_shuffled_three" => 3.U64
						"hints_shuffled_five" => 5
						"hints_shuffled_twelve" => 12
						"hints_shuffled_thirty_two" => 32
						"hints_shuffled_sixty_four" => 64
						_ => 2
					}
					Generators.indices((n - 2).max(stride) - stride).map(|i| { before: i + 1, after: i + 1 + stride })
				}
				"hints_diamond" => Generators.indices((n - 4) // 3).join_map(
					|i| {
						a = 3 * i + 1
						[{ before: a, after: a + 1 }, { before: a, after: a + 2 }, { before: a + 1, after: a + 3 }, { before: a + 2, after: a + 3 }]
					},
				)
				"hints_zigzag" | "hints_opposed" | "hints_aligned" => Generators.indices(n - 3).map(|i| { before: i + 1, after: i + 2 })
				_ => []
			}
		}
		input = { ..Layered.default_input, graph: g, order_constraints: rules }
		settings = { ..Layered.default_settings, routing: Straight }
		reverse = operation != "hints_reflow" and operation != "hints_aligned" and operation != "hints_aligned_tree"
		hints = if operation == "hints_none" {
			[]
		} else {
			Generators.indices(n).map(
				|node| {
					x = if (operation == "hints_shared_hub" or operation == "hints_separate_hubs") and n >= 4 and node > 0 and node + 1 < n {
						# Alternate sinks and sources, then place the hubs.
						count = (n - 2) // 3
						i = node - 1
						if i < count {
							2 * i + 2
						} else if i < 2 * count {
							count + i + 1
						} else {
							2 * (i - 2 * count) + 1
						}
					} else if operation == "hints_tied" {
						0
					} else if operation == "hints_shuffled_pairs" {
						(node % (n // 2).max(1)).times_wrap(11400714819323198485)
					} else if operation.starts_with("hints_shuffled_") {
						node.times_wrap(11400714819323198485)
					} else if operation == "hints_zigzag" or operation == "hints_diamond" {
						if node < n // 2 {
							2 * node + 1
						} else {
							2 * (n - node)
						}
					} else if reverse {
						n - node
					} else {
						node
					}
					{ node, x: x.to_f64() * 60, y: node.to_f64() * 110 }
				},
			)
		}
		stability = if operation == "hints_none" or operation == "hints_reflow" {
			Reflow
		} else {
			PreserveOrder
		}
		match Layered.prepare(input, settings) {
			Ok(prepared) => { prepared, args: { hints, stability } }
			Err(_) => crash "invalid hinted layout"
		}
	}

	# Both coordinates are fixed either by bands or by alignment
	# with a pinned member. Leave one node free in the control.
	fixed_path = |g, operation| {
		n = g.nodes.len()
		ids = Generators.indices(n)
		aligned = operation == "fixed_aligned"
		constraints : List(Constrained.Constraint)
		constraints = if operation.starts_with("fixed_isolated") {
			# No edge reaches the free node. Distinct x coordinates
			# prevent coincident positions from hiding pair work.
			covered = ids.drop_first(1)
			covered.map(|i| Inside({ axis: X, nodes: [i], low: i.to_f64(), high: i.to_f64() })).append(Inside({ axis: Y, nodes: covered, low: 3, high: 3 }))
		} else if aligned {
			[Align({ axis: X, nodes: ids }), Align({ axis: Y, nodes: ids })]
		} else {
			[
				Inside({ axis: X, nodes: ids, low: 7, high: 7 }),
				Inside({ axis: Y, nodes: if (operation == "fixed_except_one") ids.drop_first(1) else ids, low: 3, high: 3 }),
			]
		}
		pins = if (aligned and n > 0) [{ node: 0, x: 7.F64, y: 3.F64 }] else []
		mode = if (operation == "fixed_pivots" or operation == "fixed_isolated_pivots") Pivots(n) else Exact
		{ input: { graph: g, constraints }, settings: { ..Constrained.default_settings, mode, pins, max_iterations: 1 } }
	}

	## Align the same path in three orders, or propagate a gap
	## from one pinned endpoint through the whole path.
	path_rules = |g, operation| {
		n = g.nodes.len()
		steps = Generators.indices(n).drop_first(1)
		constraints = steps.map(
			|j| match operation {
				"align_forward" => Align({ axis: Y, nodes: [j - 1, j] })
				"align_reverse" => Align({ axis: Y, nodes: [j, j - 1] })
				"align_hub" => Align({ axis: Y, nodes: [j, 0] })
				"gap_first_reverse" => Separate({ axis: X, first: n - 1 - j, second: n - j, gap: 1 })
				"gap_first" | "gap_last" | "gap_unpinned" => Separate({ axis: X, first: j - 1, second: j, gap: 1 })
				_ => crash "unknown path rule order"
			},
		)
		pins = match operation {
			"gap_first" | "gap_first_reverse" => [{ node: 0, x: 0, y: 0 }]
			"gap_last" => [{ node: n - 1, x: 0, y: 0 }]
			_ => []
		}
		{ input: { graph: g, constraints }, settings: { ..Constrained.default_settings, pins, max_iterations: 0 } }
	}

	stress_settings = |operation, n| {
		defaults = StressLayout.stress_defaults
		match operation {
			"exact_pinned" | "prepare_pinned_exact" | "prepare_pinned_pivots" => {
				pins = Generators.indices(n).map(|i| { node: i, x: (i * 173 % 709).to_f64(), y: (i * 101 % 1301).to_f64() })
				mode = if (operation == "prepare_pinned_pivots") Pivots(n) else Exact
				{ ..defaults, mode, pins, max_iterations: 5 }
			}
			"prepare_two_hops" => { ..defaults, mode: Exact, node_gap: F64.highest / 2, max_iterations: 1 }
			"prepare_fifty_hops" => { ..defaults, mode: Exact, node_gap: F64.highest / 50, max_iterations: 1 }
			"prepare_extreme" => { ..defaults, mode: Exact, node_gap: F64.highest, max_iterations: 1 }
			_ => {
				..defaults,
				mode: Generators.stress_mode(operation, n),
				max_iterations: if operation == "exact_five" {
					5
				} else {
					1
				},
			}
		}
	}

	stress_mode : Str, U64 -> [Exact, Pivots(U64)]
	stress_mode = |operation, n| match operation {
		"exact_placement" | "exact_five" | "exact" | "prepare_exact" => Exact
		"pivots_every" => Pivots(n)
		"pivots_half" => Pivots(n // 2)
		_ => Pivots(n.min(16))
	}

	force_pins = |hints, operation| if operation == "hinted_root_exact" {
		hints.take_first(1).map(|p| { node: 0.U64, x: p.x, y: p.y })
	} else if operation == "hinted_pinned" {
		hints.map_with_index(|p, node| { node, x: p.x, y: p.y })
	} else []

	## Repeated positions can be adjacent in the input or a half-list apart.
	## Signed cases alternate the sign of zero at each return to a position.
	force_hints = |n, operation| {
		if operation == "hinted_plane" or operation == "hinted_plane_exact" or operation == "hinted_pinned" or operation.starts_with("hinted_cloud") {
			return Generators.indices(n).map(
				|i| {
					row = operation == "hinted_cloud_row"
					if i == 0 and operation.starts_with("hinted_cloud") {
						Geom.point(1e25, if (row) 0 else 1e25)
					} else {
						Geom.point((i * 77177 % n).to_f64(), if (row) 0 else ((i * 874407 + i * i) % n).to_f64())
					}
				},
			)
		}
		width = n.to_f64().sqrt().to_u64_wrap().max(1)
		Generators.indices(n).map(
			|i| Geom.point(
				match operation {
					"hinted_pairs" => (i % (n // 2).max(1)).to_f64()
					"hinted_neighbors" => (i // 2).to_f64()
					"hinted_close_pairs" => (i // 2).to_f64() + (i % 2).to_f64() * 1e-8
					"hinted_repeated" | "hinted_repeated_exact" | "hinted_signed" | "hinted_signed_exact" => (i % width).to_f64()
					"hinted_permuted_exact" => (i * 77177 % n).to_f64()
					"hinted_root_exact" | "hinted_distinct" | "hinted_distinct_exact" | "hinted_complete" | "hinted_complete_exact" => i.to_f64()
					"hinted_outlier" if i + 1 == n => 1
					_ => 0
				},
				if operation.starts_with("hinted_signed") and i // width % 2 == 0 {
					F64.from_bits(9223372036854775808)
				} else 0,
			),
		)
	}

	# Every source is pinned. A stricter gap at the hub can affect all
	# outgoing rules. With the widest gap first it only changes once.
	hub_validation = |n, shape| {
		half = n // 2
		ids = Generators.indices(half)
		left = ids.map(
			|i| {
				gap = if shape == "hub_descending" {
					half - i
				} else {
					i + 1
				}
				Separate({ axis: X, first: i, second: half, gap: gap.to_f64() })
			},
		)
		right = ids.drop_first(1).map(|i| Separate({ axis: X, first: half, second: half + i, gap: 1 }))
		constraints = if shape == "hub_early" {
			right.concat(left)
		} else {
			left.concat(right)
		}
		pins = ids.map(|node| { node, x: 0.F64, y: 0.F64 }).append({ node: 2 * half - 1, x: 0, y: 0 })
		input = { graph: { nodes: List.repeat({ width: 12, height: 8 }, n), edges: [] }, constraints }
		settings = { ..Constrained.default_settings, max_iterations: 0, pins }
		{ input, settings, shape }
	}

	# With a chord, each pair of steps cancels and only the
	# closing edge can make the cycle infeasible. Without the
	# chord, each pair gains one unit.
	zigzag_validation = |n, shape| {
		links = shape == "zigzag_links" or shape == "zigzag_shuffled_links"
		chord = links or shape == "zigzag_chord" or shape == "zigzag_tight_chord" or shape == "zigzag_parallel"
		ids = Generators.indices(n - 1).map(
			|i| if (shape == "zigzag_shuffle" or shape == "zigzag_shuffled_links") and n % 2 == 0 {
				# Odd moduli keep the stride coprime.
				(32 * i) % (n - 1)
			} else {
				n - 2 - i
			},
		)
		gap = |i| if i % 2 == 0 {
			if (chord) 1.F64 else 2
		} else {
			-1.F64
		}
		chain = ids.map(|i| Separate({ axis: X, first: i, second: i + 1, gap: gap(i) }))
		constraints = if chord {
			path = if shape == "zigzag_parallel" {
				ids.join_map(
					|i| {
						step = Separate({ axis: X, first: i, second: i + 1, gap: gap(i) })
						if i % 2 == 0 {
							[Separate({ axis: X, first: i, second: i + 1, gap: 0.5.F64 }), step]
						} else [step]
					},
				)
			} else chain
			crossed = path.append(Separate({ axis: X, first: 0, second: n - 2, gap: -1.F64 }))
			rows = if links {
				crossed.concat(Generators.indices(n - 1).map(|j| Separate({ axis: X, first: j + 1, second: (j + 1) // 2, gap: -3.F64 })))
			} else crossed
			close = (n % 2).to_f64() - (if (shape == "zigzag_tight_chord") 1 else 0)
			rows.append(Separate({ axis: X, first: n - 1, second: 0, gap: close }))
		} else if shape == "zigzag_returns" or shape == "zigzag_shuffle" {
			chain.concat(ids.map(|i| Separate({ axis: X, first: i + 1, second: i // 2, gap: 0.F64 - n.to_f64() })))
		} else if shape == "zigzag_tight" or shape == "zigzag_slack" {
			chain.concat(
				ids.map(
					|i| Separate({
						axis: X,
						first: i + 1,
						second: i,
						gap: if shape == "zigzag_tight" {
							0 - gap(i)
						} else {
							-3
						},
					}),
				),
			)
		} else {
			close = if shape == "zigzag_conflict" {
				(n % 2).to_f64() - (n // 2).to_f64()
			} else {
				0.F64 - n.to_f64()
			}
			last = Separate({ axis: X, first: n - 1, second: 0, gap: close })
			if shape == "zigzag_ring" {
				chain.append(last)
			} else {
				chain.append(last).append(last)
			}
		}
		input = { graph: { nodes: List.repeat({ width: 12, height: 8 }, n), edges: [] }, constraints }
		{ input, settings: { ..Constrained.default_settings, max_iterations: 0 }, shape }
	}

	# A closing gap creates a ring. In the tail case only the first two
	# nodes participate. Interleave odd and even edges to make propagation
	# between pinned endpoints take many input-order passes.
	validation = |size, shape| {
		if shape.starts_with("zigzag_") {
			return Generators.zigzag_validation(size.max(2), shape)
		}
		if shape.starts_with("hub_") {
			return Generators.hub_validation(size.max(4), shape)
		}
		n = size.max(2)
		paired = shape == "tight" or shape == "loose" or shape == "forward"
		duplicate = shape == "repeat" or shape == "back"
		pinned = shape == "conflict" or shape == "fits"
		gap = if shape == "zero" {
			0.F64
		} else if shape == "fraction" {
			0.1
		} else {
			1
		}
		chain = Generators.indices(n - 1).map(
			|i| {
				a = if pinned {
					if i < n // 2 {
						2 * i
					} else {
						2 * (i - n // 2) + 1
					}
				} else if shape == "reverse" or shape == "back" or (paired and shape != "forward") {
					n - 2 - i
				} else {
					i
				}
				Separate({ axis: X, first: a, second: a + 1, gap })
			},
		)
		constraints = if shape == "path" or pinned {
			chain
		} else if paired {
			back = if shape == "loose" {
				-2.F64
			} else {
				-1.F64
			}
			chain.concat(Generators.indices(n - 1).map(|i| Separate({ axis: X, first: i + 1, second: i, gap: back })))
		} else if shape == "tail" {
			[Separate({ axis: X, first: 1, second: 0, gap })].concat(chain)
		} else {
			close = if duplicate or shape == "signed" or shape == "fraction" {
				(2 - n.to_f64()) * gap
			} else {
				gap
			}
			closing = Separate({ axis: X, first: n - 1, second: 0, gap: close })
			if duplicate {
				chain.append(closing).append(closing)
			} else {
				chain.append(closing)
			}
		}
		pins = if pinned {
			[
				{ node: 0, x: 0, y: 0 },
				{
					node: n - 1,
					x: if shape == "fits" {
						n.to_f64()
					} else {
						0
					},
					y: 0,
				},
			]
		} else {
			[]
		}
		input = { graph: { nodes: List.repeat({ width: 12, height: 8 }, n), edges: [] }, constraints }
		settings = { ..Constrained.default_settings, max_iterations: 0, pins }
		{ input, settings, shape }
	}

	validate = |sample| {
		shape = sample.shape
		closing = shape == "zigzag_chord" or shape == "zigzag_links" or shape == "zigzag_shuffled_links" or shape == "zigzag_parallel"
		valid = (shape.starts_with("zigzag_") and shape != "zigzag_conflict" and !closing) or shape == "path" or shape == "fits" or shape == "zero" or shape == "forward" or shape == "tight" or shape == "loose"
		match Constrained.prepare(sample.input, sample.settings) {
			Ok(_) if valid => 0.U64
			Err([UnsatisfiableSeparation(index)]) if !valid => {
				if (shape == "tail" and index != 1) or (closing and index + 1 != sample.input.constraints.len()) {
					crash "diagnostic outside cycle"
				}
				index + 1
			}
			_ => crash "unexpected separation validation result"
		}
	}

	## Reverse the order of the rules separately from their direction.
	## In the cascade the last rule invalidates the preceding gaps.
	projection = |n, shape| {
		ids = Generators.indices(n)
		span = if shape == "cascade_dual" {
			(n // 2).max(1)
		} else {
			n.max(1)
		}
		# Swap adjacent indices or reverse all leaves. Each permutation
		# is its own inverse, so hints recover the original rule order.
		node = |i| match shape {
			"inward_zigzag" | "backward_zigzag" if i % 2 == 0 and i + 1 < n => i + 1
			"inward_zigzag" | "backward_zigzag" if i % 2 == 1 => i - 1
			"inward_reverse" if i > 0 => n - i
			_ => i
		}
		chain = ids.drop_first(1).keep_if(|j| j % span != 0).map(
			|j| {
				(first, second) = if shape == "reverse" {
					(n - j - 1, n - j)
				} else if shape.starts_with("backward") or shape == "fractional" {
					(j, j - 1)
				} else if shape.starts_with("inward") {
					(j, 0)
				} else {
					(j - 1, j)
				}
				gap = if shape.ends_with("aligned") or shape.ends_with("zigzag") or shape == "inward_reverse" {
					0.1.F64
				} else if shape == "inward_turns" or shape.ends_with("varied") {
					0.1.F64 + (j % 3).to_f64() / 10
				} else if shape == "inward_tail" or shape == "inward_tail_control" {
					if j == 1 {
						1.F64
					} else {
						(j.min(n - 2) - 1).to_f64() * 1.0e-100
					}
				} else if shape.starts_with("inward_tail_") {
					# The last two gaps agree so the base cancels. Compare
					# one scale with a single transition and repeated changes.
					k = j.min(n - 2)
					small = (shape == "inward_tail_two" and k > n // 2) or (shape == "inward_tail_runs" and k % 7 < 4)
					value = (k.times_wrap(11400714819323198485) % 523 + 1).to_f64() / 100
					if (j == 1) 1.F64 else value * (if (small) 1.0e-200 else 1.0e-100)
				} else if shape == "inward_rising" {
					j.to_f64() / 10
				} else if shape == "inward_falling" {
					(n - j).to_f64() / 10
				} else if shape == "inward_extreme" or shape == "inward_mixed" or shape == "inward_micro" {
					# Compare uniformly tiny gaps with runs of four
					# small and three ordinary gaps in the same order.
					x = (j.times_wrap(11400714819323198485) % 523 + 1).to_f64() / 100
					if shape == "inward_micro" {
						x * 1.0e-300
					} else if j % 7 < 4 {
						x * (if (shape == "inward_mixed") 1.0e-20 else 1.0e-100)
					} else x
				} else if shape == "inward_range" or shape == "inward_band" or shape == "inward_scatter" {
					state = (j + 1).times_wrap(6364136223846793005).plus_wrap(1442695040888963407)
					r = state.shr_zf_wrap(11)
					width = if shape == "inward_band" {
						61.U64
					} else 117
					exp = 1024 - width + r % width
					if shape == "inward_scatter" {
						F64.from_bits(exp.shl_wrap(52).bitwise_or(state.bitwise_and(4503599627370495)))
					}
					else F64.from_bits((exp.shl_wrap(52)).plus_wrap(r % 17).minus_wrap(8))
				} else if shape == "inward_ulps" {
					r = j.times_wrap(6364136223846793005).plus_wrap(1442695040888963407).shr_zf_wrap(11)
					F64.from_bits(((1016 + r % 9).shl_wrap(52)).plus_wrap(r % 9).minus_wrap(4))
				} else if shape == "inward_binary" {
					(j.times_wrap(11400714819323198485) % 523 + 1).to_f64() / 8192
				} else if shape == "inward_fine" {
					(j.times_wrap(11400714819323198485) % 91243 + 1).to_f64() / 17852
				} else if shape == "backward_irregular" or shape == "inward_irregular" or shape == "inward_decimals" {
					(j.times_wrap(11400714819323198485) % 523 + 1).to_f64() / 100
				} else if shape.ends_with("fractional") {
					0.1.F64
				} else if shape == "cascade_tail" {
					if j + 2 == n {
						n.to_f64()
					} else {
						1
					}
				} else if shape.starts_with("cascade") and (j + 1) % span == 0 {
					span.to_f64()
				} else {
					1
				}
				Separate({ axis: X, first: node(first), second: node(second), gap })
			},
		)
		# A slack rule at either end keeps the whole range in a naive scan.
		constraints = if shape == "cascade_head" and n >= 2 {
			chain.append(Separate({ axis: X, first: 0, second: n - 1, gap: 2 }))
		} else {
			chain
		}
		# Separate the starting positions so even small gaps move
		# the center. Tied positions can leave most leaves untouched.
		move_all = match shape {
			"inward_aligned" | "inward_reverse" | "inward_zigzag" | "inward_turns" => True
			"inward_decimals" | "inward_binary" | "inward_fine" | "inward_ulps" | "inward_extreme" | "inward_mixed" | "inward_micro" | "inward_range" | "inward_band" | "inward_scatter" => True
			_ => False
		}
		hints = ids.map(
			|i| Geom.point(
				if shape.starts_with("inward_tail") {
					# Move the final base one unit to hide the tiny offsets in the control.
					if i == 0 {
						0 - n.to_f64() * 4
					}
					else if i + 1 == n {
						n.to_f64() * 2 + (if (shape == "inward_tail_control") 4 else 3)
					}
					else 2
				} else if move_all {
					node(i).to_f64() * 6
				} else if shape == "backward_aligned" or shape == "backward_zigzag" {
					node(i).to_f64() / 100
				} else if shape == "cascade_head" and i == 0 {
					0 - n.to_f64()
				} else if shape == "cascade_tail" and i + 1 == n {
					n.to_f64() * 4
				} else if shape.starts_with("cascade") {
					i.to_f64()
				} else {
					0
				},
				0,
			),
		)
		input = { graph: { nodes: List.repeat({ width: 24.F64, height: 16.F64 }, n), edges: [] }, constraints }
		{ input, args: { seed: 0.U32, hints } }
	}

	exact_effort : Str, U64 -> U64
	exact_effort = |name, n| if (name == "exact_gap_repeated") 100_000 else n + 8

	# The number of positioned pairs grows linearly with graph size.
	partial_positions = |n| Generators.positions("grid", n.to_f64().sqrt().to_u64_wrap())

	positions : Str, U64 -> List({ x : F64, y : F64 })
	positions = |name, n| Generators.indices(n).map(
		|i| if name == "column" {
			Geom.point(0, i.to_f64() * 20)
		} else if name == "grid" {
			Geom.point((i % 32).to_f64() * 30, (i // 32).to_f64() * 20)
		} else if name == "pileup" {
			Geom.point(0, 0)
		} else {
			Geom.point((i % 100).to_f64() * 40, (i / 100).to_f64() * 30)
		},
	)

	## Use the same varying sizes for a crowded grid and a drawing
	## where every pair overlaps. The spread and pileup use equal boxes.
	separation = |name, n| {
		ids = Generators.indices(n)
		centers = ids.map(
			|i| if name == "spread" {
				Geom.point(i.to_f64() * 32, 0)
			} else if name == "pileup" {
				Geom.point(0, 0)
			} else if name == "decimal_clusters" or name == "decimal_touch" {
				# Two crowded groups. At a spacing of 17.1 the width
				# of each box decides which cross-group pairs overlap.
				dx = if name == "decimal_clusters" {
					24.1.F64
				} else {
					17.1
				}
				Geom.point((i % 2).to_f64() * dx, 0)
			} else if name == "decimal_bands" {
				# Interleave four overlapping clouds. Every center
				# is distinct and adjacent clouds overlap only in x.
				u = i.to_f64() / n.to_f64()
				Geom.point((i % 2).to_f64() * 14 + u, (i % 4 // 2).to_f64() * 22 + u)
			} else if name == "decimal_grid" {
				Geom.point((i % 32).to_f64() * 10.1, (i // 32).to_f64() * 8.1)
			} else if name == "mixed_dense" {
				Geom.point((i % 5).to_f64(), (i % 7).to_f64())
			} else if name == "mixed_grid" or name == "mixed_shuffled" {
				# Fold the two ends together to break row-major order.
				j = if name == "mixed_grid" {
					i
				} else if i % 2 == 0 {
					i // 2
				} else {
					n - 1 - i // 2
				}
				Geom.point((j % 32).to_f64() * 10, (j // 32).to_f64() * 8)
			} else {
				crash "unknown separation fixture"
			},
		)
		sizes = if name == "spread" or name == "pileup" {
			List.repeat({ width: 24.F64, height: 16.F64 }, n)
		} else if name.starts_with("decimal_") {
			ids.map(|i| { width: 16.1 + (i % 3).to_f64(), height: 12.1 + (i % 5).to_f64() })
		} else {
			ids.map(|i| { width: 16 + (i % 3).to_f64(), height: 12 + (i % 5).to_f64() })
		}
		{ positions: centers, sizes }
	}

	## Alternate box sizes so the largest extent alone cannot prove
	## clearance. Each close pair resolves on one of the two axes.
	overlap = |name, n| {
		if name.starts_with("pile_") {
			ids = Generators.indices(n)
			centers = ids.map(
				|i| Geom.point(
					match name {
						"pile_two" | "pile_unordered_two" => (i % 2).to_f64() * 16384
						"pile_many" => (i // 8).to_f64() * 64
						_ => 0
					},
					0,
				),
			)
			sizes = ids.map(
				|i| match name {
					"pile_width" => { width: 24 + (i % 7).to_f64(), height: 12.F64 }
					"pile_decimal_height" => { width: 200, height: 1 + (i % 137).to_f64() / 10 }
					"pile_saw" | "pile_decimal_gap" => { width: 200, height: 1 + (i % 137).to_f64() }
					"pile_irregular" => { width: 200, height: 1 + ((37 * i) % 137).to_f64() }
					"pile_outlier" | "pile_outlier_first" => {
						tall = if name == "pile_outlier" {
							i + 1 == n
						} else {
							i == 0
						}
						{
							width: 1_000_000,
							height: if tall {
								100_000
							} else {
								12
							},
						}
					}
					"pile_mixed_nine" => { width: 12 + (i % 9).to_f64(), height: 20 - (i % 9).to_f64() }
					"pile_mixed_fifteen" => { width: 12 + (i % 15).to_f64(), height: 26 - (i % 15).to_f64() }
					"pile_mixed" => { width: 12 + (i % 7).to_f64(), height: 18 - (i % 7).to_f64() }
					"pile_alternating" => if i % 2 == 0 {
						{ width: 12, height: 18 }
					} else {
						{ width: 24, height: 12 }
					}
					"pile_height" => { width: 12, height: 24 + (i % 7).to_f64() }
					"pile_unordered" | "pile_unordered_two" => { width: 24, height: 12 + (i % 7).to_f64() }
					"pile_square" => { width: 12 + (i % 7).to_f64(), height: 12 + (i % 7).to_f64() }
					"pile_wider" => { width: 13 + (i % 7).to_f64(), height: 12 + (i % 7).to_f64() }
					"pile_horizontal" => { width: 12 + (i % 7).to_f64(), height: 24 }
					"pile_ascending" => { width: 24, height: 12 + i.to_f64() / n.to_f64() }
					"pile_fractional" => { width: 24, height: 12 + ((157 * i) % n).to_f64() / (n.to_f64() + 1) }
					"pile_ordered" => { width: 24, height: 12 + (n - i).to_f64() / n.to_f64() }
					"pile_many" | "pile_two" | "pile_fixed" => { width: 24, height: 12 }
					_ => crash "unknown pile fixture"
				},
			)
			{
				positions: centers,
				sizes,
				gap: if name == "pile_decimal_gap" {
					0.1.F64
				} else {
					1
				},
			}
		} else if name.starts_with("bands_") {
			# Keep each group far from the next. Fractional spacing
			# forces the solver to account for rounding at the cuts.
			count = match name {
				"bands_four" => 4.U64
				"bands_sixteen" => 16
				"bands_long" | "bands_long_four" | "bands_long_loose" => n.max(1)
				_ => 8
			}
			ids = Generators.indices(n).map(
				|i| match name {
					"bands_shuffled" => i * 157 % n
					"bands_reversed" => n - 1 - i
					_ => i
				},
			)
			columns = if (name == "bands_long_four") 4.U64 else 3
			step = if (name == "bands_long_loose") 13.1.F64 else 10.1
			centers = ids.map(|i| Geom.point((i % columns).to_f64() * 15, (i // count).to_f64() * 512 + (i % count).to_f64() * step))
			sizes = ids.map(
				|i| {
					width: 24.F64,
					height: if name == "bands_mixed" {
						14.F64 + (i % 3).to_f64() * 2
					} else {
						16
					},
				},
			)
			{ positions: centers, sizes, gap: 1.F64 }
		} else if name.starts_with("columns_") {
			# Each row moves into separate columns before the vertical pass.
			# The wider case holds four full rows and one half row.
			cols = match name {
				"columns_three" => 3.U64
				"columns_four" => 4
				"columns_five" => 5
				"columns_six" => 6
				"columns_seven" => 7
				"columns_shuffled_wide" => 8
				"columns_nine" => 9
				"columns_ten" => 10
				"columns_sixteen" => 16
				"columns_seventeen" => 17
				"columns_thirty_two" => 32
				"columns_wider" => (n * 2 // 9).max(1)
				_ => 2
			}
			dx = if name == "columns_apart" or name == "columns_shuffled_apart" {
				32.F64
			} else {
				18
			}
			dy = match name {
				"columns_mixed" | "columns_shuffled_mixed" | "columns_shuffled_wide" | "columns_shuffled_variable" | "columns_shuffled_apart" => 14.F64
				"columns_decimal" | "columns_shuffled_decimal" => 12.1
				_ => 12
			}
			ids = if name.starts_with("columns_shuffled") {
				Generators.indices(n).map(|i| i * 157 % n)
			} else {
				Generators.indices(n)
			}
			centers = ids.map(
				|i| {
					row = i // cols
					col = if name == "columns_alternating" and row % 2 == 1 {
						cols - 1 - i % cols
					} else {
						i % cols
					}
					shift = if name == "columns_staggered" {
						(row % 2).to_f64()
					} else {
						0
					}
					Geom.point(col.to_f64() * dx + shift, row.to_f64() * dy)
				},
			)
			sizes = ids.map(
				|i| {
					width: 24.F64,
					height: match name {
						"columns_mixed" | "columns_shuffled_mixed" | "columns_shuffled_wide" | "columns_shuffled_apart" => 14.F64 + ((i // cols) % 3).to_f64() * 2
						"columns_shuffled_decimal" => 14.1.F64 + ((i // cols) % 3).to_f64() * 2
						"columns_shuffled_variable" => 14.F64 + (i // cols).to_f64() / n.to_f64()
						_ => 16
					},
				},
			)
			{ positions: centers, sizes, gap: 1.F64 }
		} else if name == "column_groups" or name == "column_chain" or name == "column_shuffled" {
			# The ladder uses powers of two. The odd stride permutes every box.
			ids = if name == "column_shuffled" {
				Generators.indices(n).map(|i| i * 157 % n)
			} else {
				Generators.indices(n)
			}
			centers = ids.map(
				|i| {
					y = if name != "column_chain" {
						(i / 4).to_f64() * 160 + (i % 4).to_f64() * 7
					} else {
						i.to_f64() * 10
					}
					Geom.point((i % 2).to_f64() * 3, y)
				},
			)
			sizes = ids.map(|i| { width: 24.F64, height: 14 + (i % 3).to_f64() * 2 })
			{ positions: centers, sizes, gap: 1.F64 }
		} else if name.ends_with("_outlier") or name.ends_with("_moved") or name == "grid_fraction" {
			# The last point stretches one axis without moving the
			# other boxes. In the moved case just one pair overlaps.
			column = name.starts_with("column_")
			ids = Generators.indices(n)
			centers = ids.map(
				|i| {
					if name == "grid_fraction" {
						Geom.point(
							(i % 2).to_f64() * 64,
							if i == 2 {
								8
							} else {
								(i // 2).to_f64() * 64
							},
						)
					} else {
						along = if i == 0 and name.ends_with("_moved") {
							4.F64
						} else {
							i.to_f64() * 17
						}
						across = if i + 1 == n {
							n.to_f64() * 64
						} else {
							0.F64
						}
						if column {
							Geom.point(across, along)
						} else {
							Geom.point(along, across)
						}
					}
				},
			)
			sizes = ids.map(
				|i| {
					extent = 12 + (i % 2).to_f64() * 6
					if column {
						{ width: 16, height: extent }
					} else {
						{
							width: extent,
							height: if name == "grid_fraction" {
								16.2
							} else {
								16
							},
						}
					}
				},
			)
			{ positions: centers, sizes, gap: 1.F64 }
		} else if name.starts_with("pairs") or name == "column_pairs" or name == "mixed_row" or name == "mixed_column" {
			ids = if name == "pairs_reverse" {
				Generators.indices(n).map(|i| n - 1 - i)
			} else if name == "pairs_shuffled" {
				Generators.indices(n).map(|i| i * 157 % n)
			} else {
				Generators.indices(n)
			}
			centers = ids.map(
				|i| if name.starts_with("pairs") {
					Geom.point(
						(i / 2).to_f64() * 64 + (i % 2).to_f64() * 6,
						if i % 2 == 0 or name == "pairs_horizontal" {
							0
						} else if i % 4 == 1 and name != "pairs_vertical" {
							1
						} else {
							10
						},
					)
				} else if name == "column_pairs" {
					Geom.point(0, (i / 2).to_f64() * 64 + (i % 2).to_f64() * 10)
				} else if name == "mixed_row" {
					Geom.point(i.to_f64() * 17, 0)
				} else {
					Geom.point(0, i.to_f64() * 17)
				},
			)
			sizes = ids.map(
				|i| {
					extent = 12 + (i % 2).to_f64() * 6
					if name == "mixed_column" {
						{ width: 16, height: extent }
					} else {
						{ width: extent, height: 16 }
					}
				},
			)
			{ positions: centers, sizes, gap: 1.F64 }
		} else {
			{ positions: Generators.positions(name, n), sizes: List.repeat({ width: 24, height: 16 }, n), gap: 4.F64 }
		}
	}

	routes : Str, U64 -> List(Geom.Route)
	routes = |name, n| Generators.indices(n).map(
		|i| if name == "all_crossing" {
			Line(Geom.point(0, i.to_f64()), Geom.point(1000, (n - i).to_f64()))
		} else if name == "chords" or name == "diameters" or name == "boundary" {
			# Rational parametrization of two opposite semicircles.
			point = |j| {
				t = (j % n).to_f64() / n.to_f64() * 2 - 1
				sign = if j < n {
					1.F64
				} else {
					-1.F64
				}
				Geom.point(sign * (1 - t * t) / (1 + t * t), sign * 2 * t / (1 + t * t))
			}
			match name {
				"boundary" => Line(point(2 * i), point(2 * i + 1))
				"chords" => Line(point(i), point(n + (i * 37) % n))
				_ => Line(point(i), point(n + i))
			}
		} else if name.starts_with("staggered_") {
			# The two port columns move inwards by up to two units.
			# Their vertical order stays fixed until the common strip.
			j = if name.ends_with("_shuffled") {
				(i * 37) % n
			} else {
				i
			}
			k = if name.ends_with("_reversed") {
				n - 1 - j
			} else {
				(j * 17) % n
			}
			if name.starts_with("staggered_shared") or name.starts_with("staggered_vertical") or name == "staggered_fanin" or name == "staggered_fanout" {
				# Reuse a port four times on either or both sides.
				u = if name == "staggered_fanin" {
					j
				} else {
					j // 4
				}
				v = if name == "staggered_fanout" {
					k
				} else {
					k // 4
				}
				offset = |port| if name.ends_with("_aligned") {
					0.F64
				} else {
					(port % 3).to_f64()
				}
				point = |x, y| if name.starts_with("staggered_vertical") {
					Geom.point(y, x)
				} else {
					Geom.point(x, y)
				}
				Line(point(offset(u), u.to_f64() * 4), point(6 * n.to_f64() - offset(v), v.to_f64() * 4))
			} else {
				dx = if name == "staggered_aligned" {
					0.F64
				} else {
					(j % 3).to_f64()
				}
				Line(Geom.point(dx, j.to_f64() * 4), Geom.point(6 * n.to_f64() - dx, k.to_f64() * 4))
			}
		} else if name == "diagonal_five" or name == "diagonal_sixteen" or name == "diagonal_vertical" or name == "diagonal_many" {
			# Vary the lengths of parallel lines independently so endpoint
			# rows can change order outside the common strip. Every pair
			# with different slopes crosses strictly within that strip.
			j = (37 * i) % n
			k = match name {
				"diagonal_five" => 5.U64
				"diagonal_many" => n
				_ => 16
			}
			slope = (1 + j % k).to_f64()
			a = if name == "diagonal_many" {
				(4 + j % 4).to_f64()
			} else {
				(256 + j % 17).to_f64()
			}
			b = if name == "diagonal_many" {
				(7 - j % 4).to_f64()
			} else {
				(274 - j % 19).to_f64()
			}
			h = ((j // k) % 127).to_f64()
			p = Geom.point(0 - a, h - a * slope)
			q = Geom.point(b, h + b * slope)
			if name == "diagonal_vertical" {
				Line(Geom.point(p.y, p.x), Geom.point(q.y, q.x))
			} else if i % 2 == 0 {
				Line(p, q)
			} else {
				Line(q, p)
			}
		} else if name == "diagonal_sparse" {
			x = i.to_f64() * 4
			Line(Geom.point(x, 0), Geom.point(x + 2, 2))
		} else if name == "diagonal_pairs" or name == "diagonal_column" {
			j = if name == "diagonal_pairs" {
				i
			} else {
				n - i - 1
			}
			left = (j / 2).to_f64() * 8
			first = if j % 2 == 0 {
				0.F64
			} else {
				4
			}
			if name == "diagonal_pairs" {
				Line(Geom.point(left, first), Geom.point(left + 4, 4 - first))
			} else {
				Line(Geom.point(first + 0.25, left + 0.25), Geom.point(4.25 - first, left + 4.25))
			}
		} else if name.starts_with("diagonal_") {
			# Each rising line crosses every falling line inside both
			# segments. The parallel controls have equally wide boxes.
			j = match name {
				"diagonal_ordered" => i
				"diagonal_reversed" => n - 1 - i
				_ => (i * 37) % n
			}
			x = j.to_f64()
			w = 4 * n.to_f64()
			if name == "diagonal_collinear" {
				Line(Geom.point(x, x), Geom.point(x + w, x + w))
			} else if name == "diagonal_parallel" or j % 2 == 0 {
				Line(Geom.point(x, 2 * x), Geom.point(x + w, 2 * x + w))
			} else {
				Line(Geom.point(x, w), Geom.point(x + w, 0))
			}
		} else if name == "fractional_strip" {
			Line(Geom.point(0, (i + 1).to_f64()), Geom.point(n.to_f64() + 0.5, (n - i).to_f64()))
		} else if name == "mixed" {
			Line(Geom.point(0, (i % 37).to_f64()), Geom.point(1000, ((17 * i) % 101).to_f64()))
		} else if name == "mixed_spaced" {
			Line(Geom.point(0, (i % 37).to_f64() * 1000 - 20), Geom.point(1000, ((17 * i) % 101).to_f64() * 1000 + 40))
		} else if name == "orthogonal" or name == "orthogonal_clear" {
			k = (i + 1).to_f64()
			end = if name == "orthogonal" {
				(n + 1).to_f64()
			} else {
				0
			}
			Polyline([Geom.point(0, k), Geom.point(k, k), Geom.point(k, end)])
		} else {
			Line(Geom.point(0, i.to_f64() * 2), Geom.point(1000, i.to_f64() * 2))
		},
	)
}

expect {
	signed = Generators.force_hints(16, "hinted_signed_exact")
	signed == Generators.force_hints(16, "hinted_repeated_exact")
		and signed.take_first(4).all(|p| p.y.to_bits() == 9223372036854775808)
		and signed.drop_first(4).take_first(4).all(|p| p.y.to_bits() == 0)
}

expect {
	edges = Generators.graph("disconnected_interleaved", 12, 0).edges
	edges.len() == 9 and edges.all(|e| e.from + 3 == e.to and e.to < 12)
}

expect {
	snake = Generators.graph("grid_serpentine", 16, 0)
	shuffled = Generators.graph("grid_shuffled", 16, 0)
	snake.edges.get(3) == Ok({ from: 7, to: 6 })
		and snake.edges.get(12) == Ok({ from: 0, to: 7 })
		and shuffled.edges.get(0) == Ok({ from: 13, to: 14 })
		and shuffled.edges.get(12) == Ok({ from: 13, to: 1 })
}

expect Generators.graph("grid_dag", 16, 0).edges.len() == 24

expect Generators.graph("grid_dag", 17, 0).edges.all(|e| e.from < e.to and e.to < 17)

expect {
	g = Generators.graph("longspan", 15, 0)
	match Layered.layout({ ..Layered.default_input, graph: g }, { ..Layered.default_settings, routing: Straight }, Layered.default_run) {
		Ok(result) => g.nodes.len() == 8 and g.edges.fold(0, |count, edge| count + ((result.layers.get(edge.to) ?? 0) - (result.layers.get(edge.from) ?? 0))) == 15
		Err(_) => False
	}
}

expect {
	complete = Generators.graph("clique_edges", 496, 0)
	bipartite = Generators.graph("bipartite_edges", 256, 0)
	parallel = Generators.graph("parallel_cycle_edges", 256, 0)
	complete.nodes.len() == 32 and complete.edges.len() == 496
		and bipartite.nodes.len() == 32 and bipartite.edges.len() == 256
		and parallel.nodes.len() == 32 and parallel.edges.len() == 256
}

expect {
	[8.U64, 512, 1024, 2048, 4096, 8192].all(
		|n| {
			count = n // 4
			edges = Generators.colliding_pairs(count)
			edges.len() == count and edges.all(|e| e.from < e.to and e.to < n and e.from.times_wrap(11400714819323198485).plus_wrap(e.to.times_wrap(14029467366897019727)) % (2 * count + 1) == 0)
		},
	)
}

expect {
	n = 125.U64
	ring = Generators.graph("cycle", n, 0).edges
	links = Generators.graph("binary", n, 0).edges
	Generators.graph("binary_chord", n, 0).edges == links.append({ from: 1, to: 2 })
		and Generators.graph("cycle_chord", n, 0).edges == ring.append({ from: 0, to: 62 })
		and Generators.graph("cycle_shortcuts", n, 0).edges == ring.concat(Generators.indices(8).map(|i| { from: i, to: i + 62 }))
}

expect ["cycle_chord", "cycle_shortcuts", "binary_chord"].all(
	|shape| [0.U64, 1, 2, 3, 4, 8, 16].all(|n| Generators.graph(shape, n, 0).edges.all(|e| e.from < n and e.to < n and e.from != e.to)),
)
