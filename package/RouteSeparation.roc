import Paths
import RouteNeighbors

## Move ordered parallel tracks on one axis. A track can request
## space or pass a neighbor's request on to the next track.
RouteSeparation :: {}.{
	Track : { value : F64, low : F64, high : F64, goal : F64, wall : Bool }

	# Largest position before a fixed stop. Round away from the
	# stop if subtracting the gap landed just inside the margin.
	before : F64, { stop : F64, gap : F64 } -> F64
	before = |value, { stop, gap }| {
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

	Coverage : [All, Spans(List(RouteNeighbors.Span))]
	Spacing : { obstacle_gap : F64, edge_gap : F64 }

	# All links participate when every run overlaps. Otherwise
	# the spans identify the links that call for lane spacing.
	solve : List(Track), { pairs : List(RouteNeighbors.Pair), spacing : Spacing, coverage : Coverage } -> List(F64)
	solve = |tracks, { pairs, spacing, coverage }| {
		at = |i| tracks.get(i) ?? crash "missing track"
		links = ordered(pairs, tracks.len())
		increasing = {
			links,
			spacing,
			direction: Increasing,
		}
		decreasing = {
			links,
			spacing,
			direction: Decreasing,
		}
		high = limits(tracks, increasing)
		low = limits(tracks, decreasing)
		right = push(
			tracks,
			{
				network: increasing,
				toward: high,
				opposite: low,
			},
		)
		left = push(
			tracks,
			{
				network: decreasing,
				toward: low,
				opposite: high,
			},
		)
		var $out = List.with_capacity(tracks.len())
		for i in 0..<tracks.len() {
			old = at(i).value
			r = right.get(i) ?? crash "missing lower bound"
			l = left.get(i) ?? crash "missing upper bound"
			# Reserve the terminal requests first. Split a conflict
			# evenly. With the remaining freedom prefer full lane
			# spacing, moving as little as possible.
			preferred = choose(old, { lower: r.preferred, upper: -l.preferred })
			value = choose(preferred, { lower: r.required, upper: -l.required })
			if !value.is_finite() or value < at(i).low or value > at(i).high {
				return []
			}
			$out = $out.append(value)
		}
		# After rounding, accept only a solution of the original constraints.
		first = $out
		var $narrow = False
		placed = |i| first.get(i) ?? crash "missing position"
		interval = |i| room({
			right: right.get(i) ?? crash "missing right",
			left: left.get(i) ?? crash "missing left",
		})
		for link in links {
			a = at(link.a).value
			b = at(link.b).value
			d = placed(link.b) - placed(link.a)
			if d <= 0 or d < (b - a).min(spacing.edge_gap) {
				return []
			}
			if !$narrow and d < spacing.edge_gap {
				$narrow = interval(link.a).low < placed(link.a) or interval(link.b).high > placed(link.b)
			}
		}
		if !$narrow {
			return first
		}
		ranges = right.map_with_index(|_, i| interval(i))
		# A point may hide a parallel pair in the proximity sweep.
		# Keep the ordering links through it, and use a second
		# sweep for runs whose interiors actually overlap.
		near = match coverage {
			All => links
			Spans(spans) => {
				overlaps = RouteNeighbors.overlapping(spans, tracks.len())
				ordered(links.keep_if(|p| !parallel(coverage, p)).concat(overlaps), tracks.len())
			}
		}
		result = spread(
			tracks,
			{
				ranges,
				pairs: near,
				old: first,
				target: spacing.edge_gap,
				coverage,
			},
		)
		for i in 0..<result.len() {
			x = result.get(i) ?? crash "missing track"
			r = ranges.get(i) ?? crash "missing interval"
			if !x.is_finite() or x < r.low or x > r.high {
				return first
			}
		}
		for p in links {
			d = (result.get(p.b) ?? crash "missing position") - (result.get(p.a) ?? crash "missing position")
			if d <= 0 or d < (at(p.b).value - at(p.a).value).min(spacing.edge_gap) {
				return first
			}
		}
		result
	}
}

parallel : RouteSeparation.Coverage, RouteNeighbors.Pair -> Bool
parallel = |coverage, p| match coverage {
	All => True
	Spans(spans) => {
		a = spans.get(p.a) ?? crash "missing span"
		b = spans.get(p.b) ?? crash "missing span"
		a.low.max(b.low) < a.high.min(b.high)
	}
}

# An arrow request and the nearest reachable wall bound
# each position. Conflicting requests fix the midpoint.
Interval : { low : F64, high : F64 }

Request : { required : F64, preferred : F64 }

room : { right : Request, left : Request } -> Interval
room = |{ right: r, left: l }| {
	if r.required > -l.required {
		v = r.required / 2 - l.required / 2
		{ low: v, high: v }
	} else {
		{ low: r.required, high: -l.required }
	}
}

Constraints : { ranges : List(Interval), links : List(Constraint), labels : List(U64) }

Constraint : { a : U64, b : U64, floor : F64, adjust : Bool }

# Each path starts at the lower bound of its first track. Each
# link adds its floor to base or one copy of the proposed gap.
# A path ending above its upper limit gives a new upper bound.
tighten : Constraints, List(F64) -> List(F64)
tighten = |{ ranges, links, labels }, trials| {
	var $paths = ranges.map(|r| { base: r.low, steps: 0.F64 })
	var $bounds = trials
	for p in links {
		id = labels.get(p.a) ?? crash "missing component"
		g = trials.get(id) ?? crash "missing trial gap"
		prev = $paths.get(p.a) ?? crash "missing predecessor"
		next = $paths.get(p.b) ?? crash "missing successor"
		path = if p.adjust and g > p.floor {
			{ base: prev.base, steps: prev.steps + 1 }
		} else { base: prev.base + p.floor, steps: prev.steps }
		value = path.base + path.steps * g
		prior = next.base + next.steps * g
		if value >= prior {
			# Prefer the larger slope on a tie, independently of
			# the order in which incoming links were supplied.
			if value > prior or path.steps > next.steps or (path.steps == next.steps and path.base > next.base) {
				$paths = $paths.set(p.b, path) ?? []
			}
			high = (ranges.get(p.b) ?? crash "missing range").high
			# The product plus base can round down to high even
			# when the trial exceeds the quotient by one ulp.
			if value >= high and path.steps > 0 {
				bound = if (high > path.base) (high - path.base) / path.steps else 0.F64
				if bound < ($bounds.get(id) ?? crash "missing bound") {
					$bounds = $bounds.set(id, bound) ?? []
				}
			}
		}
	}
	$bounds
}

# First use the bounds of the obstructing paths. If the direct
# cuts have not settled in one word's worth of passes, bisect the
# ordered bit patterns of nonnegative finite gaps. In 64 more
# passes even the subnormal range is exhausted.
widest : Constraints, { count : U64, target : F64 } -> List(F64)
widest = |constraints, { count, target }| {
	var $upper = List.repeat(target, count)
	for _ in 0..<64 {
		next = tighten(constraints, $upper)
		if next == $upper {
			return next
		}
		$upper = next
	}
	bisect(constraints, $upper)
}

bisect : Constraints, List(F64) -> List(F64)
bisect = |constraints, upper| {
	bits = |v| (
		if v <= 0 {
			0.F64
		} else {
			v
		}
	).to_bits()
	count = upper.len()
	var $upper = upper
	var $lower = List.repeat(0.F64, count)
	for _ in 0..<64 {
		var $test = List.with_capacity(count)
		var $active = False
		for i in 0..<count {
			low = $lower.get(i) ?? crash "missing lower"
			a = bits(low)
			b = bits($upper.get(i) ?? crash "missing upper")
			if b <= a {
				$test = $test.append(low)
			} else {
				$active = True
				$test = $test.append(F64.from_bits(a + (b - a + 1) // 2))
			}
		}
		if !$active {
			break
		}
		probe = $test
		cuts = tighten(constraints, probe)
		for i in 0..<count {
			a = bits($lower.get(i) ?? crash "missing lower")
			b = bits($upper.get(i) ?? crash "missing upper")
			if b > a {
				x = probe.get(i) ?? crash "missing test"
				if cuts.get(i) == Ok(x) {
					$lower = $lower.set(i, x) ?? []
				} else {
					$upper = $upper.set(i, F64.from_bits(bits(x) - 1)) ?? []
				}
			}
		}
	}
	$lower
}

Placement : { ranges : List(Interval), pairs : List(RouteNeighbors.Pair), old : List(F64), target : F64, coverage : RouteSeparation.Coverage }

spread : List(RouteSeparation.Track), Placement -> List(F64)
spread = |tracks, { ranges, pairs, old, target, coverage }| {
	at = |i| ranges.get(i) ?? crash "missing range"
	value = |i| (tracks.get(i) ?? crash "missing track").value
	links = pairs.map(
		|p| {
			a = at(p.a)
			b = at(p.b)
			adjust = (a.low < a.high or b.low < b.high) and parallel(coverage, p)
			{
				a: p.a,
				b: p.b,
				floor: (value(p.b) - value(p.a)).min(target),
				adjust,
			}
		},
	)
	edges = pairs.map(|p| { from: p.a, to: p.b })
	{ labels, count } = Paths.components(Paths.adjacency(ranges.len(), edges))
	gaps = widest(
		{
			ranges,
			links,
			labels,
		},
		{ count, target },
	)
	gap = |p| if p.adjust {
		id = labels.get(p.a) ?? crash "missing component"
		p.floor.max(gaps.get(id) ?? crash "missing optimum")
	} else p.floor

	# Leave room for successors first. In coordinate order, take
	# the nearest position to the preferred one that still fits.
	var $upper = ranges.map(|r| r.high)
	for i in 0..<links.len() {
		p = links.get(links.len() - 1 - i) ?? crash "missing link"
		from = $upper.get(p.a) ?? crash "missing upper"
		to = $upper.get(p.b) ?? crash "missing upper"
		$upper = $upper.set(p.a, from.min(to - gap(p)).max(at(p.a).low)) ?? []
	}
	var $placed = $upper.map_with_index(|v, i| v.min(old.get(i) ?? crash "missing preference"))
	for p in links {
		x = $placed.get(p.a) ?? crash "missing position"
		y = $placed.get(p.b) ?? crash "missing position"
		v = (x + gap(p)).min(at(p.b).high)
		if v > y {
			$placed = $placed.set(p.b, v) ?? []
		}
	}
	$placed
}

# This rule is monotone in all three coordinates and commutes
# with translation. It therefore preserves every separation bound.
choose : F64, { lower : F64, upper : F64 } -> F64
choose = |old, { lower, upper }| {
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
Limit : { cap : F64, wall : U64 }

Network : { links : List(RouteNeighbors.Pair), spacing : RouteSeparation.Spacing, direction : [Increasing, Decreasing] }

limits : List(RouteSeparation.Track), Network -> List(Limit)
limits = |tracks, { links, spacing, direction }| {
	forward = direction == Increasing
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
		wall = if to.wall == tracks.len() or (from.wall < tracks.len() and value(from.wall) < value(to.wall)) {
			from.wall
		} else to.wall
		gap = (value(b) - value(a)).min(spacing.edge_gap)
		stop = if wall < tracks.len() {
			RouteSeparation.before(value(a), { stop: value(wall), gap: spacing.obstacle_gap })
		} else from.cap
		cap = from.cap.min(to.cap - gap).min(stop).max(value(a))
		$limits = $limits.set(a, { cap, wall }) ?? []
	}
	$limits
}

push : List(RouteSeparation.Track), { network : Network, toward : List(Limit), opposite : List(Limit) } -> List(Request)
push = |tracks, { network, toward, opposite }| {
	{ links, spacing, direction } = network
	forward = direction == Increasing
	sign = if (forward) 1.F64 else -1.F64
	value = |i| sign * (tracks.get(i) ?? crash "missing track").value
	var $out = tracks.map_with_index(
		|t, i| {
			floor = if (forward) t.low else -t.high
			goal = sign * t.goal
			cap = (toward.get(i) ?? crash "missing bound").cap
			start = if (goal > sign * t.value) goal.min(cap) else floor
			low = -(opposite.get(i) ?? crash "missing lower bound").cap
			{ required: start.max(low), preferred: start }
		},
	)
	for k in 0..<links.len() {
		p = links.get(if (forward) k else links.len() - 1 - k) ?? crash "missing link"
		{ a, b } = if (forward) p else { a: p.b, b: p.a }
		before = $out.get(a) ?? crash "missing request"
		after = $out.get(b) ?? crash "missing request"
		cap = (toward.get(b) ?? crash "missing limit").cap
		gap = (value(b) - value(a)).min(spacing.edge_gap)
		required = after.required.max(before.required + gap).min(cap)
		preferred = after.preferred.max(before.preferred + spacing.edge_gap).min(cap)
		$out = $out.set(b, { required, preferred }) ?? []
	}
	$out
}

## Exercise the bounded search directly. Two independent components
## have different optimal gaps. The first branches at track zero.
expect {
	fixed = |x| { low: x, high: x }
	free = { low: 0.F64, high: 12.F64 }
	ranges = [
		fixed(0.F64),
		free,
		free,
		fixed(7),
		fixed(0),
		free,
		fixed(8),
	]
	link = |{ a, b, floor }| {
		a,
		b,
		floor,
		adjust: True,
	}
	links = [
		link({
			a: 0.U64,
			b: 1.U64,
			floor: 1.F64,
		}),
		link({
			a: 0,
			b: 2,
			floor: 1,
		}),
		link({
			a: 1,
			b: 3,
			floor: 1,
		}),
		link({
			a: 2,
			b: 3,
			floor: 5,
		}),
		link({
			a: 4,
			b: 5,
			floor: 1,
		}),
		link({
			a: 5,
			b: 6,
			floor: 1,
		}),
	]
	labels = [
		0.U64,
		0,
		0,
		0,
		1,
		1,
		1,
	]
	constraints = {
		ranges,
		links,
		labels,
	}
	bisect(constraints, [6, 6]) == [2, 4] and widest(constraints, { count: 2, target: 6 }) == [2, 4]
}

## Interleaving requests must balance independently of the order
## of links. The middle track has no request of its own.
expect {
	tracks = [
		0.F64,
		10,
		20,
	].map(
		|x| {
			value: x,
			low: x - 10,
			high: x + 10,
			goal: 10.F64,
			wall: False,
		},
	)
	links = [{ a: 1.U64, b: 2.U64 }, { a: 0, b: 1 }]
	settings = { edge_gap: 6.F64, obstacle_gap: 8.F64 }
	RouteSeparation.solve(
		tracks,
		{
			pairs: links,
			spacing: settings,
			coverage: All,
		},
	) == [4, 10, 16]
		and RouteSeparation.solve(
			tracks,
			{
				pairs: links.rev(),
				spacing: settings,
				coverage: All,
			},
		) == [4, 10, 16]
}

## The first track needs six more units for the arrow. A free chain
## has space for full gaps. If the last track can only move six units,
## the original gaps use the entire remaining opening.
expect {
	for n in 2.U64..<17 {
		links = List.repeat({}, n - 1).map_with_index(|_, i| { a: i, b: i + 1 })
		settings = { edge_gap: 6.F64, obstacle_gap: 8.F64 }
		for step in 2.U64..<7 {
			tracks = List.repeat({}, n).map_with_index(
				|_, i| {
					value = (step * i).to_f64()
					{
						value,
						low: -256.F64,
						high: 256.F64,
						goal: if (i == 0) 6.F64 else value,
						wall: False,
					}
				},
			)
			open = tracks.map_with_index(|_, i| (6 * (i + 1)).to_f64())
			if RouteSeparation.solve(
				tracks,
				{
					pairs: links,
					spacing: settings,
					coverage: All,
				},
			) != open {
				crash "free chain left a narrow gap"
			}
			limited = tracks.map_with_index(|t, i| if (i + 1 == n) { ..t, high: t.value + 6 } else t)
			if RouteSeparation.solve(
				limited,
				{
					pairs: links,
					spacing: settings,
					coverage: All,
				},
			) != tracks.map(|t| t.value + 6) {
				crash "lane spacing took room from the arrow"
			}
		}
	}
	True
}

## At this scale the subtraction rounds to the stop itself.
expect {
	stop = 9007199254740996.F64
	RouteSeparation.before(stop - 8, { stop, gap: 1 }) == stop - 2
		and RouteSeparation.before(-stop - 8, { stop: -stop, gap: 1 }) == -stop - 2
}

## Signed zero and collapsed zero upper bounds terminate immediately
## without bit underflow, including alongside an active component.
expect {
	fixed = |x| { low: x, high: x }
	free = { low: 0.F64, high: 12.F64 }
	constraints = {
		ranges: [fixed(0.F64), fixed(0), fixed(0), free, fixed(8)],
		links: [
			{ a: 0.U64, b: 1.U64, floor: 0.F64, adjust: True },
			{ a: 2, b: 3, floor: 1, adjust: True },
			{ a: 3, b: 4, floor: 1, adjust: True },
		],
		labels: [0.U64, 0, 1, 1, 1],
	}
	bisect(constraints, [-0.0, 0.0]) == [0, 0]
		and bisect(constraints, [-0.0, 6.0]) == [0, 4]
		and bisect(constraints, [0.0, 6.0]) == [0, 4]
}
