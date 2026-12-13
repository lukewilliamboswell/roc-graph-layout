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
			lower = right.get(i) ?? crash "missing lower bound"
			upper = -(left.get(i) ?? crash "missing upper bound")
			# Keep the closest feasible position. If requests conflict,
			# split their overlap equally. Both rules are monotone in
			# all three coordinates and commute with translation.
			value = if lower <= upper {
				old.max(lower).min(upper)
			} else lower / 2 + upper / 2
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

# Bucket by the first endpoint. Every link points to a higher
# index, so both forward and reverse scans are topological.
ordered : List(RouteNeighbors.Pair), U64 -> List(RouteNeighbors.Pair)
ordered = |pairs, count| {
	var $head = List.repeat(pairs.len(), count)
	var $next = List.with_capacity(pairs.len())
	for p in pairs {
		$next = $next.append($head.get(p.a) ?? crash "missing bucket")
		$head = $head.set(p.a, $next.len() - 1) ?? []
	}
	var $out = List.with_capacity(pairs.len())
	for first in $head {
		var $i = first
		while $i < pairs.len() {
			$out = $out.append(pairs.get($i) ?? crash "missing constraint")
			$i = $next.get($i) ?? crash "missing link"
		}
	}
	$out
}

# Reflect the axis to use the same solve in both directions.
# First compute the farthest feasible position of every track.
# The nearest reachable wall protects a box even if a track hides it.
# Then push requests forward only as far as that bound permits.
push : List(RouteSeparation.Track), { links : List(RouteNeighbors.Pair), spacing : { obstacle_gap : F64, edge_gap : F64 } }, Bool -> List(F64)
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
			if goal > value(i) {
				goal.min((limits.get(i) ?? crash "missing bound").cap)
			} else floor
		},
	)
	for k in 0..<links.len() {
		{ a, b } = link(k)
		before = $out.get(a) ?? crash "missing request"
		after = $out.get(b) ?? crash "missing request"
		gap = (value(b) - value(a)).min(spacing.edge_gap)
		$out = $out.set(b, after.max(before + gap).min((limits.get(b) ?? crash "missing limit").cap)) ?? []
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

# At this scale the subtraction rounds to the stop itself.
expect {
	stop = 9007199254740996.F64
	RouteSeparation.before(stop - 8, stop, 1) == stop - 2
		and RouteSeparation.before(-stop - 8, -stop, 1) == -stop - 2
}
