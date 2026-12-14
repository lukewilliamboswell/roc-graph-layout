import layout.Geom
import layout.Metrics
import layout.Route

## The two benchmark drivers use the same geometry. Size counts edges
## unless the case varies the stops on a single route.
RouteCases := [].{

	## Validate rows of waypoints inside groups or individual rules on a fan.
	validation : Str, U64 -> Route.Input
	validation = |kind, n| {
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		if kind == "waypoints_deep" or kind == "waypoints_split" {
			scene = RouteCases.group_rows(kind, n)
			return { ..scene, waypoints: ids.map(|edge| { edge, points: [Geom.point(32, edge.to_f64() * 128)] }) }
		}
		nodes = List.repeat({ width: 12, height: 8 }, n + 1)
		positions = nodes.map_with_index(|_, i| Geom.point(64 * i.to_f64(), 0))
		edges = ids.map(|i| { from: 0, to: i + 1 })
		base = { ..Route.default_input, graph: { nodes, edges }, positions }
		match kind {
			"plain" => base
			"waypoints" | "blocked" => {
				waypoints = ids.map(
					|edge| {
						x = if kind == "blocked" and n > 1 {
							((edge + 1) % n + 1).to_f64() * 64
						} else {
							edge.to_f64() * 64 + 32
						}
						{ edge, points: [Geom.point(x, 0)] }
					},
				)
				{ ..base, waypoints }
			}
			"groups" | "nested" => {
				nested = kind == "nested"
				groups = ids.map(
					|i| {
						rect: { x: 64 * i.to_f64() + 48, y: -16, width: 32, height: 32 },
						parent: if nested and i > 0 {
							Parent(i - 1)
						} else {
							Root
						},
					},
				)
				memberships = ids.map(
					|i| {
						node: i + 1,
						group: if nested {
							n - 1
						} else {
							i
						},
					},
				)
				group_attachments = ids.map(|edge| { edge, group: edge, attachment: Automatic })
				{ ..base, groups, memberships, group_attachments }
			}
			"fan" | "pairs" | "attachments" => {
				shared_ends = if kind == "pairs" {
					ids.take_first(n // 2).map(|i| { edges: [2 * i, 2 * i + 1], endpoint: From, attachment: Automatic })
				} else if n >= 2 {
					[{ edges: ids, endpoint: From, attachment: Automatic }]
				} else {
					[]
				}
				attachments = if kind == "attachments" {
					ids.map(|edge| { edge, endpoint: To, attachment: Automatic })
				} else {
					[]
				}
				{ ..base, shared_ends, attachments }
			}
			_ => crash "unknown routing rule fixture"
		}
	}

	# A distant node keeps the group rectangles in a single cell,
	# isolating the effect of nesting from the cost of indexing boxes.
	depth : Str, U64 -> Route.Input
	depth = |kind, n| {
		many = kind == "depth_members"
		sparse = kind == "depth_sparse" or kind == "depth_roots" or many
		count = if many {
			n + 1
		} else if sparse {
			3
		} else {
			2
		}
		nodes = List.repeat({ width: 12.F64, height: 8.F64 }, count)
		positions = nodes.map_with_index(
			|_, i| {
				x: if sparse and i + 1 == count {
					1_000_000_000.F64
				} else {
					i.to_f64() * 64
				},
				y: 0.F64,
			},
		)
		edges = if many or kind == "depth_empty" {
			[]
		} else {
			[{ from: 0.U64, to: 1.U64 }]
		}
		groups = List.repeat({}, n).map_with_index(
			|_, i| {
				rect: {
					x: -32.F64,
					y: -24.F64,
					width: if many {
						64 * n.to_f64()
					} else {
						128.F64
					},
					height: 48.F64,
				},
				parent: if i == 0 or kind == "depth_roots" {
					Root
				} else {
					Parent(i - 1)
				},
			},
		)
		memberships = List.repeat(
			{},
			if many {
				n
			} else {
				2
			},
		).map_with_index(|_, node| { node, group: n - 1 })
		{ ..Route.default_input, graph: { nodes, edges }, positions, groups, memberships }
	}

	# Every edge has its own row. Compare no groups, shared
	# ancestors and a different group on each row. The rotated
	# and shuffled cases keep the same one crossing per edge.
	group_rows : Str, U64 -> Route.Input
	group_rows = |kind, n| {
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		# A port on the far side forces a detour around the source
		# and another around its group. The distant groups cover many
		# grid cells, but never enter a local search window.
		if kind == "groups_portal" or kind == "groups_portal_far" or kind == "groups_portal_clear" {
			base = RouteCases.group_rows("groups_crossed", n)
			groups = if kind == "groups_portal" {
				base.groups
			} else {
				base.groups.concat(base.groups.map(|g| { ..g, rect: { ..g.rect, x: 1_000_000, width: 1_000_000 } }))
			}
			group_attachments = if kind == "groups_portal_clear" {
				[]
			} else {
				ids.map(|edge| { edge, group: edge, attachment: On(Left) })
			}
			return { ..base, groups, group_attachments }
		}
		# Membership is independent of geometry. Move the group's
		# boundary farther from its member on each successive row.
		if kind == "groups_portal_span" {
			base = RouteCases.group_rows("groups_crossed", n)
			groups = base.groups.map_with_index(
				|group, i| {
					jitter = |salt| ((i * 1503591 + salt) % 65537).to_f64() / 65537
					r = group.rect
					{ ..group, rect: { ..r, x: r.x - jitter(1) - i.to_f64() - 100, width: r.width + jitter(5) + jitter(1) } }
				},
			)
			return { ..base, groups }
		}
		rotate = kind == "groups_wide"
		crossed = rotate or kind == "groups_crossed" or kind == "groups_shuffled"
		separate = crossed or kind == "groups_siblings" or kind == "groups_outside"
		# A single distant box breaks the common intersection fast path.
		extra = kind == "groups_extra"
		distant = kind == "groups_distant"
		split = kind == "groups_split" or kind == "waypoints_split"
		m = if split {
			(n + 1) // 2
		} else {
			n
		}
		nodes = List.repeat(
			{ width: 12.F64, height: 8.F64 },
			2 * n + if extra {
				1
			} else {
				0
			},
		)
		positions = nodes.map_with_index(
			|_, i| {
				if i == 2 * n {
					return Geom.point(n.to_f64() + 400, 0)
				}
				x = (i % 2).to_f64() * 64
				y = (i // 2).to_f64() * 128
				if rotate {
					Geom.point(y, x)
				} else {
					Geom.point(x, y)
				}
			},
		)
		graph = { nodes, edges: ids.map(|i| { from: 2 * i, to: 2 * i + 1 }) }
		if kind == "groups_plain" {
			return { ..Route.default_input, graph, positions }
		}
		# Rows run between two banks of tall rectangles. Alternating
		# left and right boxes prevent a vertical range from skipping
		# both sides. Concentric groups alternate between surrounding
		# the rows and stopping to their left, with equal centers.
		if kind == "groups_banks" or kind == "groups_concentric" or kind == "groups_offset" {
			banks = kind == "groups_banks"
			groups = ids.map(
				|i| {
					wide = i % 2 == 0
					center = if (kind == "groups_concentric") 0.F64 else i.to_f64() * 128
					width = if (banks or !wide) 96.F64 else 640
					x = if banks {
						if (wide) 140.F64 else -160
					} else {
						-144 - width / 2
					}
					{ rect: { x, y: center - n.to_f64() * 128 - 32, width, height: n.to_f64() * 256 + 64 }, parent: Root }
				},
			)
			return { ..Route.default_input, graph, positions, groups }
		}
		row = |i| if kind == "groups_shuffled" {
			i * 37 % n
		} else {
			i
		}
		groups = ids.map(
			|i| {
				# The two routing chains may overlap. For validation,
				# keep each waypoint outside the other chain even
				# when there are more groups than units between rows.
				inset = if kind == "waypoints_split" {
					8 * (m - i % m).to_f64() / m.to_f64()
				} else if kind == "groups_deep" or kind == "waypoints_deep" or split or distant or extra {
					(m - i % m).to_f64()
				} else {
					0
				}
				x = if kind == "groups_outside" {
					160.F64
				} else {
					0 - 32 - inset
				}
				y = if separate {
					row(i).to_f64() * 128 - 24
				} else {
					(i // m * m).to_f64() * 128 - 24 - inset
				}
				width = if crossed {
					64.F64
				} else {
					128 + 2 * inset
				}
				height = if separate {
					48.F64
				} else {
					128 * m.to_f64() + 2 * inset
				}
				rect = if rotate {
					{ x: y, y: x, width: height, height: width }
				} else {
					{ x, y, width, height }
				}
				parent = if separate or i % m == 0 {
					Root
				} else {
					Parent(i - 1)
				}
				{ rect, parent }
			},
		)
		memberships = if kind == "groups_outside" {
			[]
		} else if crossed {
			ids.map(|i| { node: 2 * row(i), group: i })
		} else {
			nodes.take_first(2 * n).map_with_index(
				|_, node| {
					node,
					group: if separate {
						node // 2
					} else {
						((node // 2 // m + 1) * m).min(n) - 1
					},
				},
			)
		}
		{
			..Route.default_input,
			graph,
			positions,
			groups: if distant {
				groups.append({ rect: { x: n.to_f64() + 400, y: 0, width: 60, height: 24 }, parent: Root })
			} else {
				groups
			},
			memberships,
		}
	}

	check_groups : Str, Route.Input, Route.Result -> {}
	check_groups = |kind, input, result| {
		detour = kind == "groups_portal" or kind == "groups_portal_far"
		crossed = detour or kind == "groups_portal_clear" or kind == "groups_crossed" or kind == "groups_wide" or kind == "groups_shuffled"
		if result.group_crossings.len() != input.graph.edges.len() {
			crash "missing group crossing results"
		}
		for i in 0..<result.group_crossings.len() {
			found = result.group_crossings.get(i) ?? crash "missing group crossings"
			if kind == "groups_portal_span" {
				rect = (input.groups.get(i) ?? crash "missing group").rect
				y = i.to_f64() * 128
				x = rect.x + rect.width
				if found.len() != 2 or !found.all(|hit| hit.group == i and hit.side == Right and hit.point.x == x) or (found.first() ?? crash "missing entry").point.y != y - 12 or (found.last() ?? crash "missing exit").point.y != y {
					crash "incorrect group detour"
				}
			} else if crossed {
				c = found.first() ?? crash "missing boundary crossing"
				row = if kind == "groups_shuffled" {
					c.group * 37 % input.groups.len()
				} else {
					c.group
				}
				at = i.to_f64() * 128
				point = if kind == "groups_wide" {
					Geom.point(at, 32)
				} else if detour {
					Geom.point(-32, at)
				} else {
					Geom.point(32, at)
				}
				if found.len() != 1 or row != i or c.point != point {
					crash "incorrect group crossing"
				}
			} else if !found.is_empty() {
				crash "unexpected group crossing"
			}
		}
	}

	## One edge with n intermediate stops. The final point shares the
	## last stop’s row so the route can always enter from the left.
	stops : Str, U64 -> Route.Input
	stops = |fixture, n| {
		row = fixture.ends_with("_row")
		y = |i| if row {
			0.F64
		} else {
			(i % 2).to_f64() * 32
		}
		points = List.repeat({}, n).map_with_index(|_, i| Geom.point((i + 1).to_f64() * 32, y(i + 1)))
		graph = { nodes: List.repeat({ width: 8.F64, height: 8.F64 }, 2), edges: [{ from: 0.U64, to: 1.U64 }] }
		positions = [Geom.point(0, 0), Geom.point((n + 1).to_f64() * 32, y(n))]
		rules = [{ edge: 0.U64, points }]
		if fixture.starts_with("guide_") {
			{ ..Route.default_input, graph, positions, guides: rules }
		} else {
			{ ..Route.default_input, graph, positions, waypoints: rules }
		}
	}

	## Suppress lane assignment and repeated sweeps to isolate the path.
	stop_settings : Route.Settings
	stop_settings = { ..Route.default_settings, edge_gap: 0, max_sweeps: 0 }

	check_stops = |fixture, n, routes| {
		count = match routes.first() {
			Ok(Polyline(ps)) => ps.len()
			Ok(Line(_, _)) => 2.U64
			_ => crash "expected one orthogonal route"
		}
		expected = match fixture {
			"guide_row" => 2.U64
			"waypoints_row" => n + 2
			_ => 2 * n + 2
		}
		if count != expected {
			crash "expected ${expected.to_str()} points in ${fixture}, got ${count.to_str()}"
		}
		count
	}

	## Vary source widths to put the first elbow at different distances
	## from the target. The control gives each source its own target.
	fan : Str, U64 -> Route.Input
	fan = |kind, n| {
		separate = match kind {
			"shared" => False
			"separate" => True
			_ => crash "unknown fan fixture"
		}
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		height = if (separate) 40.F64 else (n + 1).to_f64() * 6
		sources = ids.map(|i| { width: 40.F64 + ((i * 137) % 29).to_f64(), height: 20.F64 })
		destinations = List.repeat({ width: 64.F64, height }, if (separate) n else 1)
		edges = ids.map(|i| { from: i, to: if (separate) n + i else n })
		y = |i| 60 * (i + 1).to_f64() + height
		positions = ids.map(|i| Geom.point(160, y(i))).concat(
			if separate {
				ids.map(|i| Geom.point(0, y(i) - 35))
			} else {
				[Geom.point(0, 0)]
			},
		)
		attachments = ids.join_map(
			|edge| [
				{ edge, endpoint: From, attachment: On(Left) },
				{ edge, endpoint: To, attachment: On(Right) },
			],
		)
		{ ..Route.default_input, graph: { nodes: sources.concat(destinations), edges }, positions, attachments }
	}

	fan_settings : Route.Settings
	fan_settings = { ..Route.default_settings, max_sweeps: 0 }

	check_fan : Route.Input, List(Geom.Route) -> {}
	check_fan = |input, routes| {
		if routes.len() != input.graph.edges.len() {
			crash "missing fan route"
		}
		var $previous = 0 - F64.highest
		for i in 0..<routes.len() {
			source = input.positions.get(i) ?? crash "missing source"
			size = input.graph.nodes.get(i) ?? crash "missing source box"
			edge = input.graph.edges.get(i) ?? crash "missing edge"
			target = input.positions.get(edge.to) ?? crash "missing target"
			box = input.graph.nodes.get(edge.to) ?? crash "missing target box"
			match routes.get(i) {
				Ok(Polyline([a, b, c, d])) => {
					if a != Geom.point(source.x - size.width / 2, source.y) or d.x != target.x + box.width / 2 or (d.y - target.y).abs() > box.height / 2 or d.y <= $previous {
						crash "fan port order or attachment changed"
					}
					if a.y != b.y or b.x != c.x or c.y != d.y or b.x >= a.x or c.x <= d.x {
						crash "expected two orthogonal bends"
					}
					$previous = d.y
				}
				_ => crash "expected a two-bend fan route"
			}
		}
	}

	## Rotate each drawing to exercise the other axis. In the narrow
	## channel, alternate which port row the two turns of a pair share.
	elbows : Str, U64 -> Route.Input
	elbows = |kind, n| {
		rotated = kind.ends_with("_rotated")
		mixed = kind == "mixed" or kind == "mixed_rotated"
		pairs = kind == "corners" or kind == "apart"
		distance = if (pairs) 100.F64 else if (mixed) 92 else 50000
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		last = n.to_f64() * 40
		positions = ids.join_map(
			|i| {
				(x, target) = if kind == "linked_triples" {
					# One enclosing turn joins otherwise independent triples.
					base = (i // 3).to_f64() * 160
					if (i + 1 == n) (-40.F64, 2 * last) else match i % 3 {
						0 => (base, base + 120)
						1 => (base + 40, base + 80)
						_ => (base + 80, base)
					}
				} else if kind == "blocked" or kind == "offset" {
					# The second turn must follow every inner turn. Moving
					# the last start off a shared row unblocks the merge.
					if n < 4 {
						crash "a blocked channel requires at least four turns"
					}
					row = i.to_f64() * 40
					if (i == 0) (0.F64, 2 * last) else if (i == 1) (40.F64, last) else if i + 1 == n {
						(last + (if (kind == "blocked") 40 else 20), 0.F64)
					} else (row, 2 * last - 40 - row)
				} else if mixed {
					base = (i // 2).to_f64() * 120
					if (i + 1 == n) (-40.F64, 2 * last) else match i % 4 {
						0 => (base + 80, base)
						1 => (base + 40, base + 80)
						2 => (base, base + 80)
						_ => (base + 40, base)
					}
				} else {
					row = i.to_f64() * 40
					end = match kind {
						"nested" | "nested_rotated" => last * 2 - row
						"corners" => row + 40
						"apart" => row + 34
						"shifted" | "shifted_rotated" => last + row
						"separate" | "separate_rotated" => row + 20
						"exchange" | "exchange_rotated" => if (i % 2 == 0) row + 40 else row - 40
						# In each triple the first turn encloses the other two.
						# The middle path has to follow both other turns.
						"aligned" | "aligned_rotated" => match i % 3 {
							0 => row + 100
							1 => row + 40
							_ => row - 80
						}
						_ => crash "unknown elbow fixture"
					}
					(row, end)
				}
				if rotated {
					[Geom.point(0, x), Geom.point(distance, target)]
				} else {
					# Stagger the pairs so the whole drawing does not
					# fit within a single channel between parallel faces.
					y = if (pairs) (i // 2).to_f64() * 240 else 0
					[Geom.point(x, y), Geom.point(target, y + distance)]
				}
			},
		)
		nodes = List.repeat({ width: 12, height: 12 }, positions.len())
		edges = ids.map(|i| { from: 2 * i, to: 2 * i + 1 })
		start = if rotated {
			Right
		} else {
			Bottom
		}
		finish = if rotated {
			Left
		} else {
			Top
		}
		attachments = ids.join_map(
			|edge| [
				{ edge, endpoint: From, attachment: Fixed({ side: start, offset: 0.5 }) },
				{ edge, endpoint: To, attachment: Fixed({ side: finish, offset: 0.5 }) },
			],
		)
		{ ..Route.default_input, graph: { nodes, edges }, positions, attachments }
	}

	elbow_settings : Route.Settings
	elbow_settings = { ..Route.default_settings, max_sweeps: 0, shared_path_penalty: 0 }

	## Check the fixed ports and every segment after stopping the timer.
	check_elbows : Str, Route.Input, List(Geom.Route) -> {}
	check_elbows = |kind, input, routes| {
		if routes.len() != input.graph.edges.len() {
			crash "missing elbow route"
		}
		# Nested spans reverse every pair of ports. Shifted and separate
		# spans preserve every pair. A shared track can hide a crossing.
		n = routes.len()
		exchanged = kind.starts_with("exchange")
		mixed = kind.starts_with("mixed")
		expected = if exchanged {
			# Each swap needs one crossing and one extra pair of bends.
			if Metrics.bends(routes) != 2 * n + 2 * (n // 2) {
				crash "swapped ports need one dogleg per pair"
			}
			n // 2
		} else if mixed and n > 0 {
			# The last turn encloses all others. Each complete pair
			# contributes one more inverted pair of ports.
			n - 1 + (n - 1) // 2
		} else if kind == "blocked" or kind == "offset" {
			# Only the second turn and each of the inner turns
			# keep their relative order on the two faces.
			n * (n - 1) // 2 - (n - 3)
		} else if kind == "linked_triples" and n > 0 {
			inner = n - 1
			inner + 3 * (inner // 3) + (if (inner % 3 == 2) 1 else 0)
		} else if kind.starts_with("aligned") {
			# All pairs within a triple are inverted. The last group
			# contributes one crossing if it contains two turns.
			3 * (n // 3) + (if (n % 3 == 2) 1 else 0)
		} else if kind.starts_with("nested") and n > 1 {
			n * (n - 1) // 2
		} else 0
		if Metrics.crossings(routes) != expected {
			crash "elbow crossings disagree with the fixed port order"
		}
		port = |i, offset| {
			center = input.positions.get(i) ?? crash "missing elbow endpoint"
			if kind.ends_with("_rotated") {
				Geom.point(center.x + offset, center.y)
			} else {
				Geom.point(center.x, center.y + offset)
			}
		}
		var $previous = F64.highest
		for i in 0..<routes.len() {
			points = match routes.get(i) {
				Ok(Polyline(ps)) if ps.len() == 4 or (exchanged and ps.len() == 6) => ps
				_ => crash "expected an elbow at each end of the middle span"
			}
			if kind == "corners" and n >= 4 {
				track = (points.get(1) ?? crash "missing middle segment").y
				if i % 2 == 1 and $previous - track != RouteCases.elbow_settings.edge_gap {
					crash "touching corners need separate tracks"
				}
				$previous = track
			}
			if mixed or kind.starts_with("shifted") {
				turn = points.get(1) ?? crash "missing turn"
				track = if (kind.ends_with("_rotated")) turn.x else turn.y
				if mixed {
					if i % 2 == 1 and i + 1 < n and (track - $previous).abs() < RouteCases.elbow_settings.edge_gap {
						crash "paired turns lost the requested gap"
					}
				} else if track >= $previous {
					crash "overlapping spans require strictly ordered tracks"
				}
				$previous = track
			}
			if points.first() != Ok(port(2 * i, 6)) or points.last() != Ok(port(2 * i + 1, -6)) {
				crash "elbow left its fixed ports"
			}
			for j in 1..<points.len() {
				a = points.get(j - 1) ?? crash "missing segment start"
				b = points.get(j) ?? crash "missing segment end"
				if a.x != b.x and a.y != b.y {
					crash "diagonal elbow segment"
				}
			}
		}
		{}
	}

	## Each edge enters or leaves a separate group. Move the enclosed
	## node away from the center and compare a chosen side with an
	## explicit crossing at the same coordinate.
	aligned : Str, U64 -> Route.Input
	aligned = |kind, n| {
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		nodes = List.repeat({ width: 40, height: 20 }, n * 2)
		positions = ids.join_map(|i| [{ x: i.to_f64() * 200 + 20, y: 0 }, { x: i.to_f64() * 200 + (if (kind == "portal_align_center") 60 else 80), y: 150 }])
		edges = ids.map(
			|i| if kind == "portal_align_reverse" {
				{ from: i * 2 + 1, to: i * 2 }
			} else {
				{ from: i * 2, to: i * 2 + 1 }
			},
		)
		groups = ids.map(|i| { parent: Root, rect: { x: i.to_f64() * 200, y: 100, width: 120, height: 100 } })
		memberships = ids.map(|i| { node: i * 2 + 1, group: i })
		attachments = ids.map(|edge| { edge, endpoint: if (kind == "portal_align_reverse") From else To, attachment: Fixed({ side: Top, offset: 0.5 }) })
		group_attachments = ids.map(|edge| { edge, group: edge, attachment: if (kind == "portal_align_fixed") Fixed({ side: Top, offset: 2.F64 / 3 }) else On(Top) })
		{ ..Route.default_input, graph: { nodes, edges }, positions, groups, memberships, attachments, group_attachments }
	}

	check_aligned : Str, Route.Input, Route.Result -> {}
	check_aligned = |kind, input, result| {
		if result.group_crossings.len() != input.graph.edges.len() {
			crash "missing group crossings"
		}
		for i in 0..<result.group_crossings.len() {
			found = result.group_crossings.get(i) ?? crash "missing group crossings"
			node = input.positions.get(2 * i + 1) ?? crash "missing inside node"
			port = found.first() ?? crash "missing group crossing"
			if found.len() != 1 or port.group != i or port.point != Geom.point(node.x, 100) {
				crash "misaligned group crossing"
			}
			ends = result.attachments.get(i) ?? crash "missing attachment"
			inner = if (kind == "portal_align_reverse") ends.from else ends.to
			if inner.point != Geom.point(node.x, 140) {
				crash "misaligned inner port"
			}
		}
	}

	# Count complete pairs plus a possible unpaired rise. The
	# cancellation case changes its last step to keep the ports
	# on different rows even when every earlier pair cancels.
	staircase_row : Str, U64, U64 -> F64
	staircase_row = |fixture, n, i| match fixture {
		"guided_staircase_short" | "guided_staircase_neighbor" => 4 * i.to_f64()
		"guided_staircase_long" | "guided_staircase_long_neighbor" => 20 * i.to_f64()
		"guided_staircase_zigzag" | "guided_staircase_zigzag_long" | "guided_staircase_narrow" | "guided_staircase_narrow_long" => {
			pair = if (fixture.ends_with("_long")) 20.F64 else 2
			pair * ((i // 2).to_f64() + 2 * (i % 2).to_f64())
		}
		"guided_staircase_cancel" => {
			if i == n and i > 0 {
				if (i % 2 == 0) -4.F64 else 8
			} else 4 * (i % 2).to_f64()
		}
		_ => crash "unknown guided staircase"
	}

	# Interior runs can be shorter than the jog limit even
	# when neither vertical step is short. Keep the two port
	# approaches long so the first and last turns stay clear.
	staircase_x : Str, U64 -> F64
	staircase_x = |fixture, i| {
		pitch = if (fixture.starts_with("guided_staircase_narrow")) 8.F64 else 40
		40 + pitch * i.to_f64()
	}

	staircase_end : Str, U64 -> F64
	staircase_end = |fixture, n| if (n == 0) 40.F64 else RouteCases.staircase_x(fixture, n - 1) + 40

	## Size counts steps on one path. The optional second edge stays
	## clear so adding it changes only which segments must be checked.
	staircase : Str, U64 -> Route.Input
	staircase = |fixture, n| {
		row = |i| RouteCases.staircase_row(fixture, n, i)
		end = Geom.point(RouteCases.staircase_end(fixture, n), row(n))
		var $points = List.with_capacity(2 * n)
		for i in 0..<n {
			x = RouteCases.staircase_x(fixture, i)
			$points = $points.append(Geom.point(x, row(i))).append(Geom.point(x, row(i + 1)))
		}
		neighbor = fixture.ends_with("_neighbor")
		positions = if (neighbor) [Geom.point(0, 0), end, Geom.point(0, -50), Geom.point(120, -50)] else [Geom.point(0, 0), end]
		edges = if (neighbor) [{ from: 0.U64, to: 1.U64 }, { from: 2, to: 3 }] else [{ from: 0.U64, to: 1.U64 }]
		{
			..Route.default_input,
			graph: { nodes: List.repeat({ width: 10, height: 10 }, positions.len()), edges },
			positions,
			# Keep the ports centered even when the two faces overlap.
			attachments: [{ edge: 0, endpoint: From, attachment: Fixed({ side: Right, offset: 0.5 }) }, { edge: 0, endpoint: To, attachment: Fixed({ side: Left, offset: 0.5 }) }],
			guides: [{ edge: 0, points: $points }],
		}
	}

	## Long runs and zero spacing retain every guide. Short runs
	## can merge but the path must still move forward between its ports.
	check_staircase : Str, U64, Route.Settings, List(Geom.Route) -> {}
	check_staircase = |fixture, n, settings, routes| {
		neighbor = fixture.ends_with("_neighbor")
		if neighbor {
			if routes.len() != 2 or routes.get(1) != Ok(Polyline([Geom.point(5, -50), Geom.point(115, -50)])) {
				crash "changed staircase neighbor"
			}
		} else if routes.len() != 1 {
			crash "unexpected staircase route count"
		}
		points = match routes.first() {
			Ok(Polyline(ps)) => ps
			_ => crash "missing guided staircase"
		}
		row = |i| RouteCases.staircase_row(fixture, n, i)
		end = Geom.point(RouteCases.staircase_end(fixture, n) - 5, row(n))
		if points.first() != Ok(Geom.point(5, 0)) or points.last() != Ok(end) {
			crash "guided staircase moved a port"
		}
		limit = settings.edge_gap * 3
		merge = n > 1 and row(1).min((row(2) - row(1)).abs()).min(RouteCases.staircase_x(fixture, 1) - 40) < limit
		original = 2 * n + 2
		if merge and fixture.starts_with("guided_staircase_narrow") {
			# The final cancellation can leave one extra point on a
			# forward run. Check the geometry without assuming parity.
			if points.len() >= original {
				crash "short horizontal jogs survived"
			}
			var $forward = False
			var $splits = 0.U64
			for i in 1..<points.len() {
				a = points.get(i - 1) ?? crash "missing turn"
				b = points.get(i) ?? crash "missing turn"
				if a.x < b.x and a.y == b.y {
					if $forward {
						$splits = $splits + 1
					}
					$forward = True
				} else if $forward and a.x == b.x and a.y != b.y {
					$forward = False
				} else {
					crash "invalid narrow staircase"
				}
			}
			if !$forward or $splits > 1 {
				crash "unexpected split or terminal direction"
			}
			return {}
		}
		if (merge and points.len() >= original) or (!merge and points.len() != original) or points.len() % 2 != 0 {
			crash "unexpected guided staircase bend count"
		}
		if merge and fixture == "guided_staircase_cancel" {
			x = 40 * n.to_f64()
			if points != [Geom.point(5, 0), Geom.point(x, 0), Geom.point(x, end.y), end] {
				crash "opposite steps should cancel up to the final column"
			}
			return {}
		}
		for i in 1..<points.len() {
			a = points.get(i - 1) ?? crash "missing step"
			b = points.get(i) ?? crash "missing step"
			if i % 2 == 1 {
				if a.x >= b.x or a.y != b.y {
					crash "expected a forward staircase run"
				}
			} else {
				if a.x != b.x or a.y == b.y {
					crash "expected a vertical staircase step"
				}
				step = i // 2
				if !merge and b != Geom.point(RouteCases.staircase_x(fixture, step - 1), row(step)) {
					crash "moved a staircase guide"
				}
				if merge and (b.y < a.y or (points.len() > 4 and b.y - a.y < limit)) {
					crash "left a removable staircase step"
				}
			}
		}
	}

	# Interleave independent groups of three turns in the same columns.
	# The guides choose the reverse of the crossing-free order.
	joint_turns : U64 -> Route.Input
	joint_turns = |edge_count| {
		# The smoke run overrides the sizes. Its final channel
		# may have only one or two of the three turns.
		n = edge_count // 3 + (if (edge_count % 3 == 0) 0 else 1)
		ids = List.repeat({}, n).map_with_index(|_, i| i)
		positions = ids.join_map(
			|i| {
				y = i.to_f64() * 160
				[Geom.point(-10, y), Geom.point(110, y + 60)]
			},
		)
		edge_ids = List.repeat({}, edge_count).map_with_index(|_, i| i)
		edges = edge_ids.map(
			|i| {
				from = 2 * (i // 3)
				{ from, to: from + 1 }
			},
		)
		attachments = edge_ids.join_map(
			|edge| {
				offset = (edge % 3 + 1).to_f64() / 4
				[
					{ edge, endpoint: From, attachment: Fixed({ side: Right, offset }) },
					{ edge, endpoint: To, attachment: Fixed({ side: Left, offset }) },
				]
			},
		)
		guides = edges.map_with_index(
			|_, edge| {
				x = 30 + (edge % 3).to_f64() * 20
				y = (edge // 3).to_f64() * 160 + (edge % 3).to_f64() * 10
				{ edge, points: [Geom.point(x, y - 10), Geom.point(x, y + 50)] }
			},
		)
		{ ..Route.default_input, positions, graph: { nodes: List.repeat({ width: 20, height: 40 }, 2 * n), edges }, attachments, guides }
	}

	check_joint : U64, Route.Settings, List(Geom.Route) -> {}
	check_joint = |n, settings, routes| {
		if routes.len() != n {
			crash "missing joint turn"
		}
		var $previous = 0.F64
		for i in 0..<n {
			base = (i // 3).to_f64() * 160 + (i % 3).to_f64() * 10
			offset = 20 * (i % 3).to_f64()
			x = match routes.get(i) {
				Ok(Polyline([_, bend, _, _])) => bend.x
				_ => crash "expected a single turn column"
			}
			if settings.max_sweeps == 0 {
				if x != 30 + offset {
					crash "lost the original guide order"
				}
			} else {
				if i % 3 != 0 and $previous - x < settings.edge_gap {
					crash "turns crossed or lost separation"
				}
				if i // 3 < n // 3 and x != 70 - offset {
					crash "a full triple lost its original spread"
				}
			}
			$previous = x
			expected = Polyline([Geom.point(0, base - 10), Geom.point(x, base - 10), Geom.point(x, base + 50), Geom.point(100, base + 50)])
			if routes.get(i) != Ok(expected) {
				crash "unexpected joint turn at edge ${i.to_str()}"
			}
		}
	}

	# Two turns share a column. Inverting their port order forces
	# one crossing when the tracks separate. The control starts
	# the turns on distinct tracks.
	paired_turns : Str, U64 -> Route.Input
	paired_turns = |fixture, count| {
		n = count // 2 + count % 2
		positions = List.repeat({}, n).map_with_index(
			|_, i| {
				y = i.to_f64() * 200
				[Geom.point(-10, y), Geom.point(110, y)]
			},
		).join_map(|pair| pair)
		edges = List.repeat({}, count).map_with_index(
			|_, i| {
				from = 2 * (i // 2)
				{ from, to: from + 1 }
			},
		)
		offset = |i| if (i % 2 == 0) 0.25.F64 else 0.75
		attachments = edges.map_with_index(
			|_, edge| [
				{ edge, endpoint: From, attachment: Fixed({ side: Right, offset: offset(edge) }) },
				{ edge, endpoint: To, attachment: Fixed({ side: Left, offset: 0.75 - offset(edge) / 2 }) },
			],
		).join_map(|pair| pair)
		guides = edges.map_with_index(
			|_, edge| {
				x = if (fixture == "guided_separate") 47 + 6 * (edge % 2).to_f64() else 50
				y = (edge // 2).to_f64() * 200
				step = (offset(edge) - 0.5) * 80
				{ edge, points: [Geom.point(x, y + step), Geom.point(x, y - step / 2)] }
			},
		)
		{ ..Route.default_input, positions, graph: { nodes: List.repeat({ width: 20, height: 80 }, 2 * n), edges }, attachments, guides }
	}

	check_pairs : U64, List(Geom.Route) -> {}
	check_pairs = |n, routes| {
		if routes.len() != n {
			crash "missing guided turn"
		}
		var $previous = 0.F64
		for i in 0..<n {
			y = (i // 2).to_f64() * 200
			step = if (i % 2 == 0) -20.F64 else 20
			x = match routes.get(i) {
				Ok(Polyline([_, a, _, _])) => a.x
				_ => crash "expected two bends"
			}
			if x < 14 or x > 86 or (i % 2 == 1 and (x - $previous).abs() < 6) {
				crash "lost approach or shared turn"
			}
			expected = Polyline([Geom.point(0, y + step), Geom.point(x, y + step), Geom.point(x, y - step / 2), Geom.point(100, y - step / 2)])
			if routes.get(i) != Ok(expected) {
				crash "inverted pair changed ports"
			}
			$previous = x
		}
	}

	## One horizontal edge per row. Wide boxes exceed the grid storage
	## limit even though the label in each gap meets no box.
	label_rows : Str, U64 -> Route.Input
	label_rows = |kind, n| {
		width = if (kind == "label_rows_short") 32.F64 else 128 * n.to_f64()
		nodes = List.repeat({ width, height: 16.F64 }, 2 * n)
		positions = nodes.map_with_index(
			|_, i| {
				row = i // 2
				at = if kind == "label_rows_reverse" {
					n - 1 - row
				} else if kind == "label_rows_shuffled" {
					(row * 3863) % n
				} else row
				{ x: if (i % 2 == 0) 0.F64 else width + 96, y: 128 * at.to_f64() }
			},
		)
		edges = List.repeat({}, n).map_with_index(|_, i| { from: 2 * i, to: 2 * i + 1 })
		labels = if (kind == "label_rows_plain") [] else edges.map_with_index(|_, edge| { edge, width: 24.F64, height: 10.F64, placement: Center })
		{ ..Route.default_input, graph: { nodes, edges }, positions, edge_labels: labels }
	}

	check_label_rows : Route.Input, Route.Result -> {}
	check_label_rows = |input, value| {
		if value.label_anchors.len() != input.edge_labels.len() or value.layout.routes.len() != input.graph.edges.len() {
			crash "missing label row"
		}
		for i in 0..<input.graph.edges.len() {
			a = input.positions.get(2 * i) ?? crash "missing row start"
			b = input.positions.get(2 * i + 1) ?? crash "missing row end"
			center = (a.x + b.x) / 2
			match value.layout.routes.get(i) {
				Ok(Polyline([p, q])) if p == Geom.point(center - 48, a.y) and q == Geom.point(center + 48, a.y) => {}
				_ => crash "wrong row endpoints"
			}
			if !input.edge_labels.is_empty() and value.label_anchors.get(i) != Ok(Geom.point(center, a.y)) {
				crash "label moved out of its row"
			}
		}
	}

	# Each group has two approaches on the same row. Pin both ports
	# or offset the second start to isolate port assignment.
	opposing : Str, U64 -> Route.Input
	opposing = |kind, n| {
		nodes = List.repeat({ width: 54.F64, height: 40.F64 }, n * 4)
		positions = nodes.map_with_index(
			|_, i| {
				y = (i // 4).to_f64() * 240
				match i % 4 {
					0 => { x: 136.F64, y }
					1 => { x: 222.F64, y: if (kind == "opposing_apart") y - 10 else y }
					2 => { x: 220.5, y: y + 66 }
					_ => { x: 134.5, y: y + 66 }
				}
			},
		)
		edges = List.repeat({}, n * 2).map_with_index(|_, i| { from: (i // 2) * 4 + i % 2, to: (i // 2) * 4 + i % 2 + 2 })
		attachments = if kind == "opposing_fixed" {
			edges.map_with_index(|_, edge| { edge, endpoint: From, attachment: Fixed({ side: if (edge % 2 == 0) Right else Left, offset: 0.5 }) })
		} else []
		{ ..Route.default_input, graph: { nodes, edges }, positions, attachments }
	}

	check_opposing : Str, Route.Input, Route.Result -> {}
	check_opposing = |kind, input, result| {
		for i in 0..<input.graph.edges.len() {
			e = input.graph.edges.get(i) ?? crash "missing edge"
			center = input.positions.get(e.from) ?? crash "missing source"
			port = (result.attachments.get(i) ?? crash "missing port").from.point
			y = if (kind == "opposing_free" and i % 2 == 0) center.y + 6 else center.y
			match result.layout.routes.get(i) {
				Ok(Polyline([a, b, _, _])) if a == port and a.y == y and b.y == y => {}
				_ => crash "unexpected facing approach"
			}
		}
	}

	make : Str, U64 -> Route.Input
	make = |fixture, n| {
		if fixture.starts_with("opposing_") {
			return RouteCases.opposing(fixture, n)
		}
		if fixture.starts_with("label_rows_") {
			return RouteCases.label_rows(fixture, n)
		}
		if fixture == "guided_inverted" or fixture == "guided_separate" {
			return RouteCases.paired_turns(fixture, n)
		}
		if fixture == "guided_triples" {
			return RouteCases.joint_turns(n)
		}
		if fixture.starts_with("portal_align_") {
			return RouteCases.aligned(fixture, n)
		}
		if fixture.starts_with("groups_") {
			return RouteCases.group_rows(fixture, n)
		}
		if fixture.starts_with("depth_") {
			return RouteCases.depth(fixture, n)
		}
		if fixture.starts_with("guided_staircase_") {
			return RouteCases.staircase(fixture, n)
		}
		if fixture.starts_with("jog_") {
			ids = List.repeat(0, n).map_with_index(|_, i| i)
			nodes = List.repeat({ width: 0, height: 7 }, 3 * n)
			edges = ids.map(|i| { from: 3 * i + 2, to: 3 * i })
			row = if fixture == "jog_clear" {
				-35.F64
			} else {
				53.F64
			}
			positions = ids.join_map(
				|i| {
					x = i.to_f64() * 120
					[Geom.point(x, 53), Geom.point(x + 16, row), Geom.point(x + 16, 90)]
				},
			)
			guides = if fixture == "jog_unguided" {
				[]
			} else {
				ids.map(|edge| { edge, points: [Geom.point(edge.to_f64() * 120 - 30, 0)] })
			}
			ends = ids.join_map(|edge| [{ edge, endpoint: From, attachment: On(Right) }, { edge, endpoint: To, attachment: On(Right) }])
			return { ..Route.default_input, graph: { nodes, edges }, positions, guides, attachments: ends }
		}
		if fixture == "loop_blocked" or fixture == "loop_clear" {
			distance = if fixture == "loop_blocked" {
				31.F64
			} else {
				60.F64
			}
			ids = List.repeat(0, n).map_with_index(|_, i| i)
			nodes = List.repeat({ width: 10, height: 10 }, 2 * n)
			positions = ids.join_map(|i| [Geom.point(0, i.to_f64() * 100), Geom.point(distance, i.to_f64() * 100)])
			edges = ids.map(|i| { from: 2 * i, to: 2 * i })
			ends = ids.join_map(
				|edge| [
					{ edge, endpoint: From, attachment: Fixed({ side: Right, offset: 0.25 }) },
					{ edge, endpoint: To, attachment: Fixed({ side: Right, offset: 0.75 }) },
				],
			)
			return { ..Route.default_input, graph: { nodes, edges }, positions, attachments: ends }
		}
		if fixture == "parallel_return" {
			# The ports point past each other. A return segment must cross
			# the eight-unit opening between the two clearance boxes.
			edges = List.repeat({ from: 0.U64, to: 1.U64 }, n)
			return {
				..Route.default_input,
				graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges },
				positions: [Geom.point(0, 0), Geom.point(8, 44)],
				attachments: edges.map_with_index(
					|_, edge| [
						{ edge, endpoint: From, attachment: On(Right) },
						{ edge, endpoint: To, attachment: On(Left) },
					],
				).join(),
			}
		}
		if fixture == "parallel_bundle" or fixture == "parallel_reflected" or fixture == "parallel_narrow" {
			# Only the narrow opening requires reduced spacing at every size.
			end = match fixture {
				"parallel_reflected" => Geom.point(1000, -2000)
				"parallel_narrow" => Geom.point(44, 30)
				_ => Geom.point(2000, 1000)
			}
			return {
				..Route.default_input,
				graph: { nodes: List.repeat({ width: 20, height: 20 }, 2), edges: List.repeat({ from: 0, to: 1 }, n) },
				positions: [Geom.point(0, 0), end],
			}
		}
		if fixture == "parallel_walls" {
			# Each group of three must turn between two staggered walls.
			nodes = List.repeat({ width: 20, height: 20 }, 4 * ((n + 2) // 3))
			row = [Geom.point(0, 0), Geom.point(200, 100), Geom.point(80, 0), Geom.point(30, 100)]
			positions = nodes.map_with_index(
				|_, i| {
					p = row.get(i % 4) ?? crash "missing wall fixture position"
					{ ..p, y: p.y + (i // 4).to_f64() * 200 }
				},
			)
			edges = List.repeat({}, n).map_with_index(|_, i| { from: 4 * (i // 3), to: 4 * (i // 3) + 1 })
			return { ..Route.default_input, graph: { nodes, edges }, positions }
		}
		shared = fixture == "shared_port"
		loops = fixture == "loop_ports"
		tracks = fixture == "parallel_tracks"
		count = if loops {
			n
		} else if tracks {
			2 * ((n + 2) // 3)
		} else {
			n + 1
		}
		size = if loops or tracks {
			{ width: 20, height: 20 }
		} else {
			{ width: 24, height: 16 }
		}
		nodes = List.repeat(size, count)
		positions = nodes.map_with_index(
			|_, i| if tracks {
				{ x: (i % 2).to_f64() * 200, y: (i // 2).to_f64() * 200 + (i % 2).to_f64() * 100 }
			} else if shared {
				if i == 0 {
					{ x: 0, y: n.to_f64() * 10 }
				} else {
					{ x: 240 + (i % 8).to_f64() * 36, y: i.to_f64() * 20 }
				}
			} else {
				{ x: i.to_f64() * 40, y: 0 }
			},
		)
		edges = List.repeat(0, n).map_with_index(
			|_, i| if loops {
				{ from: i, to: i }
			} else if tracks {
				from = 2 * (i // 3)
				{ from, to: from + 1 }
			} else if shared {
				{ from: 0, to: i + 1 }
			} else {
				{ from: i, to: i + 1 }
			},
		)
		attachments = if shared or loops {
			List.repeat(0, n * 2).map_with_index(
				|_, i| {
					side = if loops {
						Top
					} else if i % 2 == 0 {
						Right
					} else {
						Left
					}
					{
						edge: i // 2,
						endpoint: if i % 2 == 0 {
							From
						} else {
							To
						},
						attachment: Fixed({ side, offset: 0.5 }),
					}
				},
			)
		} else {
			[]
		}
		{ ..Route.default_input, graph: { nodes, edges }, positions, attachments }
	}

	## Removing a bend must leave both terminal segments clear. Check
	## the whole polyline against the third node in its own drawing.
	check_jogs : Route.Input, List(Geom.Route) -> {}
	check_jogs = |input, routes| {
		gap = Route.default_settings.obstacle_gap
		if routes.len() != input.graph.edges.len() {
			crash "missing guided route"
		}
		for i in 0..<routes.len() {
			points = match routes.get(i) {
				Ok(Polyline(ps)) if ps.len() >= 2 => ps
				_ => crash "missing path around neighbor"
			}
			center = input.positions.get(3 * i + 1) ?? crash "missing neighbor"
			for j in 1..<points.len() {
				a = points.get(j - 1) ?? crash "missing segment start"
				b = points.get(j) ?? crash "missing segment end"
				if a.x.min(b.x) < center.x + gap and a.x.max(b.x) > center.x - gap and a.y.min(b.y) < center.y + 3.5 + gap and a.y.max(b.y) > center.y - 3.5 - gap {
					crash "simplified path entered the neighboring box"
				}
			}
		}
		{}
	}

	## Every loop should turn before the neighboring box. Its first
	## and last points lie on two fixed ports, five units apart.
	check_loops : Route.Input, List(Geom.Route) -> {}
	check_loops = |input, routes| {
		if routes.len() != input.graph.edges.len() {
			crash "missing loop"
		}
		for i in 0..<routes.len() {
			points = match routes.get(i) {
				Ok(Polyline(ps)) => ps
				_ => crash "expected a loop"
			}
			neighbor = input.positions.get(2 * i + 1) ?? crash "missing neighbor"
			right = neighbor.x - 5 - Route.default_settings.obstacle_gap
			if points.len() < 4 or points.first() != Ok(Geom.point(5, neighbor.y - 2.5)) or points.last() != Ok(Geom.point(5, neighbor.y + 2.5)) or !points.all(|point| point.x <= right) {
				crash "loop left its fixed ports or crossed the gap"
			}
		}
		{}
	}

	## The dense fixture puts one 24 by 16 node on each successive layer.
	## Check the finished paths independently of the router's spatial index.
	## The two aggregate limits apply to this fixture only.
	check_dense : Route.Input, List(Geom.Route) -> {}
	check_dense = |input, routes| {
		edges = input.graph.edges
		centers = input.positions
		if routes.len() != edges.len() or !input.graph.nodes.all(|node| node == { width: 24, height: 16 }) {
			crash "unexpected dense fixture or route count"
		}
		for i in 1..<centers.len().max(1) {
			a = centers.get(i - 1) ?? crash "missing previous layer"
			b = centers.get(i) ?? crash "missing layer"
			if a.y >= b.y {
				crash "dense clearance checks require centers in layer order"
			}
		}
		for i in 0..<routes.len() {
			edge = edges.get(i) ?? crash "missing dense edge"
			points = match routes.get(i) {
				Ok(Polyline(ps)) if ps.len() >= 2 => ps
				_ => crash "expected a polyline for dense edge ${i.to_str()}"
			}
			for k in 1..<points.len() {
				a = points.get(k - 1) ?? crash "missing segment start"
				b = points.get(k) ?? crash "missing segment end"
				if !RouteCases.clear_segment(centers, edge, a, b) {
					crash "invalid dense edge ${i.to_str()} at segment ${k.to_str()}"
				}
			}
		}
		bends = Metrics.bends(routes)
		crossings = Metrics.crossings(routes)
		# Independent counts from the reference drawings. The 250-node
		# case needs an extra pair of turns around a blocked connection.
		(max_bends, max_crossings) = match centers.len() {
			125 => (1928, 6767)
			250 => (3930, 14290)
			500 => (7928, 29647)
			1000 => (15926, 59708)
			1250 => (19928, 74944)
			1500 => (23928, 89929)
			2000 => (31926, 120540)
			_ => (2 * edges.len() + 2, 8 * edges.len())
		}
		if bends > max_bends or crossings > max_crossings {
			crash "dense drawing has ${bends.to_str()} bends and ${crossings.to_str()} crossings on ${edges.len().to_str()} edges"
		}
		{}
	}

	clear_segment : List(Geom.Point), { from : U64, to : U64 }, Geom.Point, Geom.Point -> Bool
	clear_segment = |centers, edge, a, b| {
		if a == b or (a.x != b.x and a.y != b.y) or !F64.is_finite(a.x) or !F64.is_finite(a.y) or !F64.is_finite(b.x) or !F64.is_finite(b.y) {
			return False
		}
		# Expand the segment by half a node plus eight units of clearance.
		# A center on the boundary is allowed. Skip all earlier layers.
		top = a.y.min(b.y) - 16
		bottom = a.y.max(b.y) + 16
		var $lo = 0.U64
		var $hi = centers.len()
		while $lo < $hi {
			mid = ($lo + $hi) / 2
			center = centers.get(mid) ?? crash "midpoint outside layer range"
			if center.y <= top {
				$lo = mid + 1
			} else {
				$hi = mid
			}
		}
		while $lo < centers.len() {
			center = centers.get($lo) ?? crash "missing layer center"
			if center.y >= bottom {
				break
			}
			if $lo != edge.from and $lo != edge.to and center.x > a.x.min(b.x) - 20 and center.x < a.x.max(b.x) + 20 {
				return False
			}
			$lo = $lo + 1
		}
		True
	}
}

expect {
	centers = [Geom.point(0, -40), Geom.point(0, 0), Geom.point(0, 40)]
	edge = { from: 0.U64, to: 2.U64 }
	vertical = |x| RouteCases.clear_segment(centers, edge, Geom.point(x, -40), Geom.point(x, 40))
	horizontal = |y| RouteCases.clear_segment(centers, edge, Geom.point(-24, y), Geom.point(24, y))
	vertical(20) and !vertical(19) and horizontal(16) and !horizontal(15) and horizontal(-40)
}

expect {
	for name in ["loop_blocked", "loop_clear"] {
		input = RouteCases.make(name, 3)
		match Route.layout(input, Route.default_settings) {
			Ok(value) => RouteCases.check_loops(input, value.layout.routes)
			Err(_) => crash "invalid loop fixture"
		}
	}
	True
}

expect {
	for kind in ["corners", "apart", "nested", "shifted", "separate", "nested_rotated", "shifted_rotated", "separate_rotated", "mixed", "mixed_rotated", "linked_triples", "blocked", "offset"] {
		input = RouteCases.elbows(kind, 16)
		match Route.layout(input, RouteCases.elbow_settings) {
			Ok(value) => RouteCases.check_elbows(kind, input, value.layout.routes)
			Err(_) => crash "invalid elbow fixture"
		}
	}
	True
}

expect {
	rows = |fixture| [0.U64, 1, 2, 3, 4].map(|i| RouteCases.staircase_row(fixture, 4, i))
	rows("guided_staircase_zigzag") == [0, 4, 2, 6, 4]
		and rows("guided_staircase_zigzag_long") == [0, 40, 20, 60, 40]
		and rows("guided_staircase_cancel") == [0, 4, 0, 4, -4]
}

expect {
	for n in [0.U64, 1, 2, 3, 5, 6, 15, 16, 17, 32, 64] {
		for fixture in ["guided_staircase_short", "guided_staircase_long", "guided_staircase_neighbor", "guided_staircase_long_neighbor", "guided_staircase_zigzag", "guided_staircase_zigzag_long", "guided_staircase_narrow", "guided_staircase_narrow_long", "guided_staircase_cancel"] {
			input = RouteCases.make(fixture, n)
			for settings in [Route.default_settings, { ..Route.default_settings, edge_gap: 0 }] {
				match Route.layout(input, settings) {
					Ok(value) => RouteCases.check_staircase(fixture, n, settings, value.layout.routes)
					Err(_) => crash "invalid guided staircase"
				}
			}
		}
	}
	True
}

expect {
	for name in ["jog_blocked", "jog_clear", "jog_unguided"] {
		input = RouteCases.make(name, 3)
		match Route.layout(input, Route.default_settings) {
			Ok(value) => RouteCases.check_jogs(input, value.layout.routes)
			Err(_) => crash "invalid guide fixture"
		}
	}
	True
}

expect {
	for kind in ["portal_align_flex", "portal_align_center", "portal_align_fixed", "portal_align_reverse"] {
		input = RouteCases.make(kind, 5)
		match Route.layout(input, Route.default_settings) {
			Ok(value) => RouteCases.check_aligned(kind, input, value)
			Err(_) => crash "invalid group port fixture"
		}
	}
	True
}

expect {
	for n in [0.U64, 1, 2, 3, 6, 7, 8, 24] {
		for settings in [Route.default_settings, { ..Route.default_settings, max_sweeps: 0 }] {
			match Route.layout(RouteCases.make("guided_triples", n), settings) {
				Ok(result) => RouteCases.check_joint(n, settings, result.layout.routes)
				Err(_) => crash "valid interleaved triples rejected"
			}
		}
	}
	True
}

expect {
	for fixture in ["guided_inverted", "guided_separate"] {
		for n in [0.U64, 1, 2, 5, 16] {
			match Route.layout(RouteCases.make(fixture, n), { ..Route.default_settings, max_sweeps: 0 }) {
				Ok(value) => {
					RouteCases.check_pairs(n, value.layout.routes)
					if Metrics.crossings(value.layout.routes) != n // 2 {
						crash "one crossing per inverted pair"
					}
				}
				Err(_) => crash "invalid inverted pair"
			}
		}
	}
	True
}

expect {
	for kind in ["label_rows_long", "label_rows_reverse", "label_rows_shuffled", "label_rows_plain", "label_rows_short"] {
		for n in [0.U64, 1, 16, 128] {
			input = RouteCases.make(kind, n)
			match Route.layout(input, Route.default_settings) {
				Ok(value) => RouteCases.check_label_rows(input, value)
				Err(_) => crash "invalid labelled row"
			}
		}
	}
	True
}

expect {
	for name in ["opposing_free", "opposing_fixed", "opposing_apart"] {
		for n in [0.U64, 1, 2, 8, 32] {
			input = RouteCases.make(name, n)
			match Route.layout(input, Route.default_settings) {
				Ok(result) => RouteCases.check_opposing(name, input, result)
				Err(_) => crash "valid opposing ports rejected"
			}
		}
	}
	True
}
