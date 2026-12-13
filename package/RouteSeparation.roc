import RouteNeighbors

## Move ordered parallel tracks on one axis. A track can request
## space or pass a neighbor's request on to the next track.
RouteSeparation :: {}.{
	Track : { value : F64, low : F64, high : F64, goal : F64, wall : Bool }

	# Largest position before a fixed stop. Round away from the
	# stop if subtracting the gap landed just inside the margin.
	before : F64, F64, F64 -> F64
	before = |value, stop, gap| {
		to = stop - gap
		if to <= value or stop - value <= gap {
			value
		} else if stop - to >= gap {
			to
		} else {
			prior = if to > 0 {
				F64.from_bits(to.to_bits() - 1)
			} else if to < 0 {
				F64.from_bits(to.to_bits() + 1)
			} else -F64.from_bits(1)
			if (stop - prior >= gap) value.max(prior) else value
		}
	}

	solve : List(Track), List(RouteNeighbors.Pair), { obstacle_gap : F64, edge_gap : F64 } -> List(F64)
	solve = |tracks, pairs, spacing| {
		at = |i| tracks.get(i) ?? crash "missing track"
		links = ordered(pairs, tracks.len())
		args = { links, spacing }
		right = push(tracks, args, True)
		left = push(tracks, args, False)
		var $out = List.with_capacity(tracks.len())
		for i in 0..<tracks.len() {
			old = at(i).value
			r = right.get(i) ?? crash "missing lower bound"
			l = left.get(i) ?? crash "missing upper bound"
			# Reserve the terminal requests first. Split a conflict
			# evenly. With the remaining freedom prefer full lane
			# spacing, moving as little as possible.
			value = choose(choose(old, r.preferred, -l.preferred), r.required, -l.required)
			if !value.is_finite() or value < at(i).low or value > at(i).high {
				return []
			}
			$out = $out.append(value)
		}
		# After rounding, accept only a solution of the original constraints.
		result = $out
		placed = |i| result.get(i) ?? crash "missing position"
		for link in links {
			a = at(link.a).value
			b = at(link.b).value
			d = placed(link.b) - placed(link.a)
			if d <= 0 or d < (b - a).min(spacing.edge_gap) {
				return []
			}
		}
		result
	}
}

# This rule is monotone in all three coordinates and commutes
# with translation. It therefore preserves every separation bound.
choose : F64, F64, F64 -> F64
choose = |old, lower, upper| {
	if (lower <= upper) old.max(lower).min(upper) else lower / 2 + upper / 2
}

# Bucket by the first endpoint. Every link points to a higher
# index, so both forward and reverse scans are topological.
ordered : List(RouteNeighbors.Pair), U64 -> List(RouteNeighbors.Pair)
ordered = |pairs, count| {
	# Count by source, then consume each bucket from the end. All
	# endpoints are track indices and each link fills one reserved slot.
	var $ends = List.repeat(0.U64, count)
	for p in pairs {
		n = $ends.get(p.a) ?? crash "missing bucket"
		$ends = $ends.set(p.a, n + 1) ?? []
	}
	var $end = 0.U64
	for i in 0..<count {
		$end = $end + ($ends.get(i) ?? crash "missing count")
		$ends = $ends.set(i, $end) ?? []
	}
	var $out = List.repeat({ a: 0.U64, b: 0.U64 }, pairs.len())
	for p in pairs {
		slot = ($ends.get(p.a) ?? crash "missing bucket end") - 1
		$ends = $ends.set(p.a, slot) ?? []
		$out = $out.set(slot, p) ?? []
	}
	$out
}

# Reflect the axis to use the same solve in both directions.
# First compute the farthest feasible position of every track.
# The nearest reachable wall protects a box even if a track hides it.
# Then push requests forward only as far as that bound permits.
push : List(RouteSeparation.Track), { links : List(RouteNeighbors.Pair), spacing : { obstacle_gap : F64, edge_gap : F64 } }, Bool -> List({ required : F64, preferred : F64 })
push = |tracks, { links, spacing }, forward| {
	sign = if (forward) 1.F64 else -1.F64
	at = |i| tracks.get(i) ?? crash "missing track"
	value = |i| sign * at(i).value
	link = |k| {
		p = links.get(if (forward) k else links.len() - 1 - k) ?? crash "missing link"
		if (forward) p else { a: p.b, b: p.a }
	}
	var $limits = tracks.map_with_index(
		|t, i| {
			cap = if (forward) t.high else -t.low
			{ cap, wall: if (t.wall) i else tracks.len() }
		},
	)
	for k in 0..<links.len() {
		{ a, b } = link(links.len() - 1 - k)
		from = $limits.get(a) ?? crash "missing track bound"
		to = $limits.get(b) ?? crash "missing neighbor bound"
		wall = if (to.wall == tracks.len() or (from.wall < tracks.len() and value(from.wall) < value(to.wall))) from.wall else to.wall
		gap = (value(b) - value(a)).min(spacing.edge_gap)
		stop = if wall < tracks.len() {
			RouteSeparation.before(value(a), value(wall), spacing.obstacle_gap)
		} else from.cap
		cap = from.cap.min(to.cap - gap).min(stop).max(value(a))
		$limits = $limits.set(a, { cap, wall }) ?? []
	}
	limits = $limits
	var $out = tracks.map_with_index(
		|t, i| {
			floor = if (forward) t.low else -t.high
			goal = sign * t.goal
			start = if goal > value(i) {
				goal.min((limits.get(i) ?? crash "missing bound").cap)
			} else floor
			{ required: start, preferred: start }
		},
	)
	for k in 0..<links.len() {
		{ a, b } = link(k)
		before = $out.get(a) ?? crash "missing request"
		after = $out.get(b) ?? crash "missing request"
		cap = (limits.get(b) ?? crash "missing limit").cap
		gap = (value(b) - value(a)).min(spacing.edge_gap)
		required = after.required.max(before.required + gap).min(cap)
		preferred = after.preferred.max(before.preferred + spacing.edge_gap).min(cap)
		$out = $out.set(b, { required, preferred }) ?? []
	}
	$out
}

# Interleaving requests must balance independently of the order
# of links. The middle track has no request of its own.
expect {
	tracks = [0.F64, 10, 20].map(|x| { value: x, low: x - 10, high: x + 10, goal: 10.F64, wall: False })
	links = [{ a: 1.U64, b: 2.U64 }, { a: 0, b: 1 }]
	settings = { edge_gap: 6.F64, obstacle_gap: 8.F64 }
	RouteSeparation.solve(tracks, links, settings) == [4, 10, 16]
		and RouteSeparation.solve(tracks, links.rev(), settings) == [4, 10, 16]
}

# The first track needs six more units for the arrow. A free chain
# has space for full gaps. If the last track can only move six units,
# the original gaps use the entire remaining opening.
expect {
	for n in 2.U64..<17 {
		links = List.repeat({}, n - 1).map_with_index(|_, i| { a: i, b: i + 1 })
		settings = { edge_gap: 6.F64, obstacle_gap: 8.F64 }
		for step in 2.U64..<7 {
			tracks = List.repeat({}, n).map_with_index(
				|_, i| {
					value = (step * i).to_f64()
					{ value, low: -256.F64, high: 256.F64, goal: if (i == 0) 6.F64 else value, wall: False }
				},
			)
			open = tracks.map_with_index(|_, i| (6 * (i + 1)).to_f64())
			if RouteSeparation.solve(tracks, links, settings) != open {
				crash "free chain left a narrow gap"
			}
			limited = tracks.map_with_index(|t, i| if (i + 1 == n) { ..t, high: t.value + 6 } else t)
			if RouteSeparation.solve(limited, links, settings) != tracks.map(|t| t.value + 6) {
				crash "lane spacing took room from the arrow"
			}
		}
	}
	True
}

# At this scale the subtraction rounds to the stop itself.
expect {
	stop = 9007199254740996.F64
	RouteSeparation.before(stop - 8, stop, 1) == stop - 2
		and RouteSeparation.before(-stop - 8, -stop, 1) == -stop - 2
}
