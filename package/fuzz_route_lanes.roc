app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import star.Star
import Metrics
import Route
import LayeredFlowRandom
import LayeredFlowRoute
import RouteLanes
import RouteSort

## Mix overlapping spans, touching ends, ties, directions and fixed
## segments. Repeat on shared and independent lines to test allocation
## growth and leaks as well as the geometry.
segments : List(U8), U64, Bool -> List(RouteLanes.Segment)
segments = |bytes, copies, shared_lines| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	count = byte(0) % 24
	var $out = []
	for copy in 0..<copies {
		line_shift = if shared_lines {
			0
		} else {
			copy.to_f64() * 1000
		}
		for k in 0..<count {
			low = (byte(10 + 3 * k) % 9).to_f64() * 5
			span = (byte(11 + 3 * k) % 4).to_f64() * 5
			flags = byte(12 + 3 * k)
			$out = $out.append({
				edge: copy * count + k / 3,
				index: k % 3,
				horizontal: flags % 2 == 0,
				coord: (flags / 2 % 3).to_f64() * 10 + line_shift,
				low,
				high: low + span,
				movable: flags / 6 % 4 != 0 and span > 0,
			})
		}
	}
	$out
}

# Independently find connected components by visiting every pair.
# The most occupied cut gives a lower bound on the number of tracks.
# Check every conflict and require the whole component to fit in
# the centered strip for that lower bound. Inputs use exact eighths.
valid : List(RouteLanes.Segment), F64 -> Bool
valid = |all, gap| {
	coords = RouteLanes.lanes(all, gap)
	if coords.len() != all.len() or !same_bits(coords, RouteLanes.lanes(all, gap)) {
		return False
	}
	coord = |i| coords.get(i) ?? crash "missing lane"
	at = |i| all.get(i) ?? crash "missing segment"
	var $seen = List.repeat(False, all.len())
	for start in 0..<all.len() {
		first = at(start)
		if !first.movable {
			if first.coord.to_bits() != coord(start).to_bits() {
				return False
			}
		} else if !($seen.get(start) ?? True) {
			var $queue = [start]
			$seen = $seen.set(start, True) ?? []
			var $next = 0.U64
			var $depth = 0.U64
			var $radius = 0.F64
			while $next < $queue.len() {
				i = $queue.get($next) ?? crash "missing component member"
				$next = $next + 1
				a = at(i)
				$radius = $radius.max((coord(i) - a.coord).abs())
				var $active = 0.U64
				for j in 0..<all.len() {
					b = at(j)
					if b.movable and a.horizontal == b.horizontal and a.coord == b.coord and a.low < b.high and b.low < a.high {
						if i != j and (coord(i) - coord(j)).abs() < gap {
							return False
						}
						if b.low <= a.low {
							$active = $active + 1
						}
						if !($seen.get(j) ?? True) {
							$seen = $seen.set(j, True) ?? []
							$queue = $queue.append(j)
						}
					}
				}
				$depth = $depth.max($active)
			}
			if $depth == 0 or 2 * $radius != ($depth - 1).to_f64() * gap {
				return False
			}
			# A narrow strip alone still permits extra tracks between
			# the ones used by the busiest cut.
			if gap > 0 {
				for i in $queue {
					slot = (coord(i) - first.coord + $radius) / gap
					if slot != slot.to_u64_wrap().to_f64() {
						return False
					}
				}
			}
		}
	}
	True
}

same_bits : List(F64), List(F64) -> Bool
same_bits = |a, b| a.len() == b.len() and a.map_with_index(|x, i| { x, i }).all(|item| item.x.to_bits() == (b.get(item.i) ?? F64.nan).to_bits())

# A shorter dependency list must assign exactly the same lanes
# as full pairwise scoring and preserve the next random choice.
check_port_groups : List(U8) -> {}
check_port_groups = |bytes| {
	byte = |i| (bytes.get(i) ?? 0).to_u64()
	n = 3 + byte(0) % 10
	mode = byte(1) % 16
	# A stable permutation keeps the upper ports distinct even on
	# repeated input bytes. Reuse up to six signed port counts.
	ends = if mode >= 14 {
		RouteSort.by(n, |a, b| byte(42 + a) < byte(42 + b))
	} else {
		[]
	}

	segs = LayeredFlowRoute.upto(n).map(
		|i| {
			stride = if mode == 0 {
				4.U64
			} else {
				8.U64
			}
			a = if mode == 9 {
				i.to_f64() / 8
			} else if mode >= 7 and mode < 12 {
				(2 * i).to_f64()
			} else {
				(stride * i).to_f64()
			}
			j = if mode == 13 {
				n - 1 - i
			} else if mode >= 14 {
				ends.get(i) ?? crash "missing far end"
			} else if mode == 0 or mode >= 5 {
				i
			} else {
				(i + byte(2 + i)) % n
			}
			b = if mode == 5 or mode == 6 {
				a + (4 * n).to_f64() + (if (mode == 5) 4 else 0)
			} else {
				(stride * (2 * n + j)).to_f64()
			}
			width = if mode == 0 {
				5.F64
			} else {
				1.F64
			}
			kind = byte(2 + i) % 6
			low = if mode >= 14 {
				List.repeat({}, 1 + kind % 3).map_with_index(|_, k| a + k.to_f64())
			} else if mode >= 12 {
				List.repeat({}, 1 + byte(2 + i) % 3).map_with_index(|_, k| a + k.to_f64())
			} else if mode == 2 or (mode >= 5 and mode != 8 and mode != 11) {
				[a]
			} else {
				[a, a + width]
			}
			high = if mode >= 14 {
				List.repeat({}, 1 + byte(26 + kind) % 3).map_with_index(|_, k| b - k.to_f64()).rev()
			} else if mode >= 12 {
				List.repeat({}, 1 + byte(26 + i) % 3).map_with_index(|_, k| b - k.to_f64()).rev()
			} else if mode == 3 or (mode >= 5 and mode != 8 and mode != 11) {
				[b]
			} else {
				[b - width, b]
			}
			opposed = mode == 1 or (mode >= 4 and mode != 14)
			LayeredFlowRoute.with_extent(
				if opposed and (
					if mode == 15 {
						kind % 2 == 1
					} else {
						byte(14 + i) % 2 == 1
					}
				) {
					{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
				} else {
					{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
				},
			)
		},
	)
	threshold = if mode >= 10 and mode < 12 {
		n.to_f64() / 3
	} else if mode == 4 {
		8.F64
	} else {
		4.F64
	}
	seed = LayeredFlowRandom.from_seed(byte(41).to_i64_wrap() - 127)
	check_dependencies(segs, threshold, seed, mode >= 14)
	if byte(1) % 4 == 3 {
		# Vary both counts independently, keeping neighboring port
		# groups farther apart than the conflict distance.
		count = 7 + byte(0) % 12
		far = if byte(1) % 8 == 7 {
			RouteSort.by(count, |i, j| byte(74 + i) < byte(74 + j))
		} else {
			LayeredFlowRoute.upto(count)
		}
		varied = RouteSort.by(count, |i, j| byte(56 + i) < byte(56 + j)).map(
			|i| {
				low = LayeredFlowRoute.upto(1 + byte(2 + i) % 11).map(|k| (16 * i + k).to_f64())
				j = far.get(i) ?? crash "missing end"
				high = LayeredFlowRoute.upto(1 + byte(20 + i) % 11).map(|k| (32 * count + 16 * j - k).to_f64()).rev()
				LayeredFlowRoute.with_extent(
					if byte(38 + i) % 2 == 1 {
						{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
					} else {
						{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
					},
				)
			},
		)
		check_dependencies(varied, 4, seed, True)
	}
	if byte(1) % 8 == 5 {
		# Groups cross the next start by one unit. In the reversed
		# order, even the two ends of the last lane interleave.
		family = byte(1) // 8 % 4
		far = RouteSort.by(n, |i, j| byte(32 + i) < byte(32 + j))
		interleaved = RouteSort.by(n, |i, j| byte(16 + i) < byte(16 + j)).map(
			|i| {
				j = if (family == 0) n - 1 - i else far.get(i) ?? crash "missing far end"
				a = (32 * i).to_f64()
				b = (32 * n + 32 * j).to_f64()
				low = if family == 3 {
					LayeredFlowRoute.upto(21).map(|k| a - 29 * (i % 2).to_f64() + k.to_f64() * 0.125)
				} else if family == 2 {
					[a, a + 1]
				} else [a, a + 33]
				high = if (family == 3) [b, b + 1] else [b, b + 33]
				LayeredFlowRoute.with_extent(
					if (i + byte(2 + i)) % 2 == 0 {
						{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
					} else {
						{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
					},
				)
			},
		)
		check_dependencies(interleaved, 4, seed, True)
	}
	if byte(1) % 8 == 2 {
		# Disjoint groups can be close enough to incur penalties.
		# Preserve the relative positions within each pair when
		# shuffling, then vary the counts at one end to break ties.
		pairs = 2 + byte(0) % 8
		family = byte(1) // 16 % 4
		shuffled = RouteSort.by(pairs, |i, j| byte(56 + i) < byte(56 + j))
		nearby = RouteSort.by(2 * pairs, |i, j| byte(32 + i) < byte(32 + j)).map(
			|i| {
				x = i // 2
				y = if family == 1 {
					shuffled.get(x) ?? crash "missing group"
				} else {
					x
				}
				p = 1 + byte(2 + if (family == 2) x else i) % 5
				q = if byte(1) % 16 == 10 {
					1 + byte(60 + i) % 5
				} else {
					p
				}
				base = 32 * x + 5 * (i % 2)
				offset = 32 * y + 5 * (i % 2)
				low = LayeredFlowRoute.upto(p).map(|k| (base + k).to_f64())
				high = if family == 2 {
					LayeredFlowRoute.upto(q).map(|k| (64 * pairs - offset - k).to_f64()).rev()
				} else {
					LayeredFlowRoute.upto(q).map(|k| (32 * pairs + offset + k).to_f64())
				}
				rising = if family == 3 {
					byte(20 + x) % 2 == 1
				} else {
					i % 2 == 1
				}
				LayeredFlowRoute.with_extent(
					if rising {
						{ ..LayeredFlowRoute.no_segment, incoming: high, outgoing: low }
					} else {
						{ ..LayeredFlowRoute.no_segment, incoming: low, outgoing: high }
					},
				)
			},
		)
		check_dependencies(nearby, 4, seed, True)
	}
	if byte(1) % 8 == 0 {
		# Three runs form a weighted cycle. Within each run all
		# active members tie, including after a random removal.
		block = 2 + byte(0) % 6
		count = 3 * block
		tied = RouteSort.by(count, |i, j| byte(2 + i) < byte(2 + j)).map(
			|i| {
				a = (8 * i).to_f64()
				b = (16 * count + 8 * ((i // block) * block + block - 1 - i % block)).to_f64()
				LayeredFlowRoute.with_extent(
					if i // block == 1 {
						{ ..LayeredFlowRoute.no_segment, incoming: [b - 1, b], outgoing: [a, a + 1] }
					} else {
						{ ..LayeredFlowRoute.no_segment, incoming: [a], outgoing: [b] }
					},
				)
			},
		)
		check_dependencies(tied, 4, seed, True)
	}
	{}
}

check_dependencies : List(LayeredFlowRoute.Segment), F64, LayeredFlowRandom.Random, Bool -> {}
check_dependencies = |segs, threshold, seed, require_order| {
	match LayeredFlowRoute.lane_dependencies(segs, 0.2, threshold, seed) {
		None if require_order => crash "eligible port groups fell back to pair scoring"
		None => {}
		Some(done) => {
			full = LayeredFlowRoute.dependencies(segs, 0.2, threshold).gap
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
			expected = LayeredFlowRoute.number(segs, $deps.keep_if(|d| d.alive))
			if LayeredFlowRoute.detect_cycles(full, True, seed) != (seed, []) or random != done.random or LayeredFlowRoute.detect_cycles(done.gap, False, random) != (random, []) or LayeredFlowRoute.number(segs, done.gap.deps) != expected {
				crash "condensed dependencies changed a lane or the random state"
			}
			{}
		}
	}
}

test! : List(U8) => Fuzz.Outcome
test! = |bytes| {
	check_port_groups(bytes)
	if (bytes.first() ?? 0) % 8 == 4 {
		check_fan((bytes.get(1) ?? 0).to_u64(), (bytes.get(2) ?? 0).to_f64() / 4)
	}
	gap = (bytes.get(1) ?? 0).to_f64() / 8
	small = segments(bytes, 1, False)
	if !valid(small, gap) {
		crash "overlapping spans need separate tracks in a minimum-width strip"
	}
	stacked = segments(bytes, 3, True)
	if !valid(stacked, gap) {
		crash "overlapping spans need separate tracks in a minimum-width strip on a crowded line"
	}
	small_cost = allocation_calls(Star.measure!("allocations", || RouteLanes.lanes(small, gap)).stats)
	apart = segments(bytes, 8, False)
	together = segments(bytes, 8, True)
	apart_cost = allocation_calls(Star.measure!("allocations", || RouteLanes.lanes(apart, gap)).stats)
	together_cost = allocation_calls(Star.measure!("allocations", || RouteLanes.lanes(together, gap)).stats)
	# Results are dropped inside each closure: the dev backend keeps a value
	# bound to `_` alive until its block ends, which would read as a leak.
	Star.expect_no_leaks!(
		|| {
			_ = RouteLanes.lanes(together, gap)
			{}
		},
	)
	if apart_cost > small_cost * 10 + 256 or together_cost > small_cost * 10 + 256 {
		crash "8 copies took ${apart_cost.to_str()} (apart) and ${together_cost.to_str()} (together) allocations, against ${small_cost.to_str()} for one"
	}
	Fuzz.keep
}

target = Fuzz.target_with!({
	examples: [
		Fuzz.example({ name: "four intervals sharing two tracks", revision: "1", make: || [4, 48].concat(List.repeat(0, 8)).concat([0, 2, 6, 1, 2, 6, 2, 2, 6, 3, 2, 6]) }),
		Fuzz.example({ name: "ports interleaved across the middle", revision: "1", make: || [7, 5] }),
		Fuzz.example({ name: "shuffled neighboring port groups", revision: "1", make: || [9, 13].concat(List.repeat(0, 48).map_with_index(|_, i| (i * 7 % 11).to_u8_wrap())) }),
		Fuzz.example({ name: "more than sixteen nearby ports", revision: "1", make: || [6, 29] }),
		Fuzz.example({ name: "distinct port counts with shuffled ends", revision: "1", make: || [7, 7].concat(List.repeat(0, 90).map_with_index(|_, i| (i * 7 % 97).to_u8_wrap())) }),
		Fuzz.example({ name: "distinct port counts in both directions", revision: "1", make: || [5, 3].concat(List.repeat(0, 72).map_with_index(|_, i| (i * 13 % 79).to_u8_wrap())) }),
		Fuzz.example({ name: "interleaved tied cycle choices", revision: "1", make: || [3, 8, 5, 14, 9, 2, 13, 1, 8, 6, 7, 0, 3, 10, 12, 4, 11] }),
		Fuzz.example({ name: "mixed directions with shuffled far ends", revision: "1", make: || [8, 15, 0, 1, 2, 3, 4, 5, 0, 3, 2, 1, 2].concat(List.repeat(0, 13)).concat([2, 1, 0, 0, 1, 2]).concat(List.repeat(0, 10)).concat([3, 7, 2, 9, 1, 5, 0, 6, 4, 10, 8]) }),
		Fuzz.example({ name: "opposing mixed port counts", revision: "1", make: || [5, 12, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 1] }),
		Fuzz.example({ name: "crowded groups on both sides", revision: "1", make: || [5, 0] }),
		Fuzz.example({ name: "opposing multi-port lanes", revision: "1", make: || [3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 1] }),
		Fuzz.example({ name: "nested branches", revision: "1", make: || [2, 2, 4, 2, 0, 3, 1] }),
		Fuzz.example({ name: "overlapping and touching horizontal spans", revision: "1", make: || [5, 12].concat(List.repeat(0, 8)).concat([0, 3, 6, 1, 3, 6, 0, 3, 0, 0, 3, 6, 4, 1, 6]) }),
		Fuzz.example({ name: "coincident vertical spans with zero gap", revision: "1", make: || [4].concat(List.repeat(0, 9)).concat([2, 3, 7, 2, 3, 7, 2, 3, 7, 2, 0, 7]) }),
		Fuzz.example({ name: "wide fan with staggered branch faces", revision: "1", make: || [4, 0, 0] }),
	],
	name: "graph-layout-route-lanes",
	generator: Fuzz.raw_bytes,
	test!,
	show: |bytes| Str.inspect(segments(bytes, 1, False)),
})

expect {
	List.repeat(0, 96).map_with_index(|_, i| i).all(
		|seed| {
			bytes = List.repeat(0, 96).map_with_index(|_, i| ((i * 29 + seed * 113 + (i * seed) % 19) % 256).to_u8_wrap())
			gap = (seed % 7).to_f64()
			one = segments(bytes, 1, False)
			crowded = segments(bytes, 3, True)
			valid(one, gap) and valid(crowded, gap)
		},
	)
}

# The previous counter included both allocation and reallocation calls.
# Keep the existing growth bounds on that same quantity.
allocation_calls : Star.Stats -> U64
allocation_calls = |stats| stats.allocs + stats.reallocs

# Interleave coincident endpoints and both signs of zero on a busy line.
expect {
	[128.U64, 193].all(
		|n| {
			line = List.repeat(0, n).map_with_index(
				|_, edge| {
					low = ((37 * edge) % 43).to_f64()
					{
						edge,
						index: 0.U64,
						horizontal: True,
						coord: if edge % 2 == 0 {
							-0.F64
						} else {
							0.F64
						},
						low,
						high: low + (edge % 7 + 1).to_f64(),
						movable: True,
					}
				},
			)
			valid(line, 0.25)
		},
	)
}

## Two extra crossings reverse the dependency predicted from
## disjoint groups. Both input orders must keep the exact lanes.
expect {
	segment = |incoming, outgoing| LayeredFlowRoute.with_extent({ ..LayeredFlowRoute.no_segment, incoming, outgoing })
	a = segment([50, 55], [0, 6, 10])
	b = segment([5], [56, 58])
	seed = LayeredFlowRandom.from_seed(1)
	check_dependencies([a, b], 1, seed, True)
	check_dependencies([b, a], 1, seed, True)
	True
}

# The offset branch faces in the layered playground gave three
# slightly different tracks on each side of the straight approach.
check_fan : U64, F64 -> {}
check_fan = |variant, clearance| {
	nodes = [(64.F64, 40.F64), (54, 34), (80, 40), (54, 28), (48, 28), (54, 34), (64, 24), (64, 34), (36, 24), (80, 24)].map(|(width, height)| { width, height })
	edges = [(1.U64, 0.U64), (2, 1), (3, 0), (4, 0), (5, 0), (6, 5), (7, 0), (8, 0), (9, 0)].map(|(from, to)| { from, to })
	positions = [(32.F64, 152.F64), (170.5, 20), (310.5, 20), (170.5, 65), (170.5, 107), (170.5, 152), (310.5, 152), (170.5, 200), (170.5, 243), (170.5, 281)].map(|(x, y)| { x, y })
	vertical = variant % 2 == 1
	sign = if (variant // 2 % 2 == 1) -1.F64 else 1
	reverse = variant // 4 % 2 == 1
	(first, last) = match variant % 4 {
		0 => (Left, Right)
		1 => (Top, Bottom)
		2 => (Right, Left)
		_ => (Bottom, Top)
	}
	graph = {
		nodes: if (vertical) nodes.map(|n| { width: n.height, height: n.width }) else nodes,
		edges: if (reverse) edges.map(|e| { from: e.to, to: e.from }) else edges,
	}
	centers = positions.map(
		|p| {
			x = sign * (if (p.x > 32) p.x + clearance else p.x)
			if (vertical) { x: p.y, y: x } else { x, y: p.y }
		},
	)
	attachments = edges.map_with_index(|_, edge| [{ edge, endpoint: From, attachment: On(if (reverse) last else first) }, { edge, endpoint: To, attachment: On(if (reverse) first else last) }]).join()
	input = { ..Route.default_input, graph, positions: centers, attachments }
	settings = { ..Route.default_settings, edge_gap: 12, obstacle_gap: 24 }
	result = match Route.layout(input, settings) {
		Ok(out) => out
		Err(e) => crash "wide fan rejected ${Str.inspect(e)}"
	}
	routes = result.layout.routes
	if Metrics.crossings(routes) != 0 or Metrics.bends(routes) != 12 or routes.len() != edges.len() {
		crash "wide fan crossed or detoured ${Str.inspect({ variant, clearance, routes })}"
	}
	along = |p| if (vertical) p.y else p.x
	for i in 0..<routes.len() {
		ends = result.attachments.get(i) ?? crash "missing branch ports"
		match routes.get(i) {
			Ok(Polyline([a, b, c, d])) if a == ends.from.point and d == ends.to.point and along(b) == along(c) and (along(a) - along(b)).abs() >= settings.obstacle_gap and (along(c) - along(d)).abs() >= settings.obstacle_gap => {}
			Ok(Polyline([a, b])) | Ok(Line(a, b)) if a == ends.from.point and b == ends.to.point => {}
			_ => crash "fan lost a port or terminal clearance ${Str.inspect({ variant, clearance, routes })}"
		}
	}
}

## fuzz regression: playground seed 20 had four avoidable crossings
## despite every two-bend track having a different coordinate.
expect {
	for i in 0.U64..<8 {
		check_fan(i, 0)
		check_fan(i, 63.75)
	}
	True
}

# The forward, reverse and shuffled benchmark inputs have the same
# depth. Changing the order must keep all 31 tracks within 60 units
# of the center line when adjacent tracks are four units apart.
expect {
	line = |stride| List.repeat(0, 64).map_with_index(
		|_, edge| {
			low = ((stride * edge) % 64).to_f64()
			{ edge, index: 0.U64, horizontal: True, coord: 0.F64, low, high: low + 31, movable: True }
		},
	)
	[line(1), line(1).rev(), line(157)].all(
		|spans| valid(spans, 4) and RouteLanes.lanes(spans, 4).all(|x| x.abs() <= 60),
	)
}
