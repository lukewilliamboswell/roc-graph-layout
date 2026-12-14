import Geom
import PrefixCounts
import RouteChannel
import RouteIndex
import RouteSort

## Two turns exchanging rows cannot separate on two tracks. A third
## track fits only if neither a box nor another route occupies the
## change of column. Test both directions together after projection.
RouteStrip :: {}.{
	contacts : List(RouteIndex.Bounds), U64, List(Geom.Route) -> List(I64)
	contacts = |areas, n, routes| {
		var $rects = areas
		for path in routes {
			match path {
				Polyline(ps) => {
					for i in 1..<ps.len().max(1) {
						p = ps.get(i - 1) ?? crash "missing start"
						q = ps.get(i) ?? crash "missing end"
						$rects = $rects.append(RouteIndex.segment_extent(p, q))
					}
				}
				_ => return []
			}
		}
		occupancy($rects, n)
	}

	Pair : { a : U64, b : U64 }

	separate : List(Geom.Route), List(Pair), Scene -> List(Geom.Route)
	separate = |routes, pairs, scene| {
		if pairs.is_empty() {
			return routes
		}
		route = |i| routes.get(i) ?? crash "missing edge"
		var $requests = []
		for pair in pairs {
			match request(route(pair.a), route(pair.b), pair, scene.spacing) {
				None => {}
				Some(q) => {
					$requests = $requests.append(q)
				}
			}
		}
		if $requests.is_empty() {
			return routes
		}

		# Each rectangle covers both old turns, all three new tracks
		# and every changed part of the approaches. Include the other
		# requests so simultaneous moves cannot touch one another.
		var $rects = $requests.map(|q| q.area)
		for i in 0..<scene.positions.len() {
			p = scene.positions.get(i) ?? crash "missing center"
			node = scene.nodes.get(i) ?? crash "missing node"
			w = node.width / 2
			h = node.height / 2
			$rects = $rects.append({ min_x: p.x - w, max_x: p.x + w, min_y: p.y - h, max_y: p.y + h })
		}
		counts = RouteStrip.contacts($rects, $requests.len(), routes)
		var $out = routes
		for i in 0..<$requests.len() {
			# The request itself and the three legs of each original
			# route intersect this rectangle by construction.
			if counts.get(i) == Ok(7) {
				q = $requests.get(i) ?? crash "missing request"
				{ a, b } = q.pair
				turns = [RouteChannel.turn(0, q.enter, q.exit), RouteChannel.turn(1, q.exit, q.enter)]
				match RouteChannel.predecessors([q.enter, q.exit], [q.exit, q.enter]) {
					General => {}
					Ordered(ports) => {
						match RouteChannel.place(turns, ports, [route(a), route(b)], q.horizontal, q.opening, scene.spacing.edge_gap) {
							Placed([first, second]) => {
								$out = $out.set(a, first) ?? []
								$out = $out.set(b, second) ?? []
							}
							_ => {}
						}
					}
				}
			}
		}
		$out
	}
}

Spacing : { edge_gap : F64, obstacle_gap : F64 }

Scene : { positions : List(Geom.Point), nodes : List({ width : F64, height : F64 }), spacing : Spacing }

Request : { area : RouteIndex.Bounds, pair : RouteStrip.Pair, opening : RouteChannel.Interval, horizontal : Bool, enter : F64, exit : F64 }

request : Geom.Route, Geom.Route, RouteStrip.Pair, Spacing -> [None, Some(Request)]
request = |first, second, pair, { edge_gap, obstacle_gap }| {
	(a, b, c, d, e, f, g, h) = match (first, second) {
		(Polyline([ax, bx, cx, dx]), Polyline([ex, fx, gx, hx])) => (ax, bx, cx, dx, ex, fx, gx, hx)
		_ => return None
	}
	horizontal = a.y == b.y
	x = |p| if (horizontal) p.x else p.y
	y = |p| if (horizontal) p.y else p.x
	# Only a complete two-bend turn can supply the three contacts
	# counted below. Check the ports again after both axes settle.
	leg = |start, u, v, end| y(start) == y(u) and x(u) == x(v) and y(v) == y(end) and x(start).min(x(end)) < x(u) and x(u) < x(start).max(x(end))
	if !leg(a, b, c, d) or !leg(e, f, g, h) {
		return None
	}
	(p, q) = if (x(a) < x(d)) (a, d) else (d, a)
	(r, s) = if (x(e) < x(h)) (e, h) else (h, e)
	if y(p) != y(s) or y(q) != y(r) or y(p) == y(q) {
		return None
	}
	left = x(p).max(x(r))
	right = x(q).min(x(s))
	if left >= x(b).min(x(f)) or right <= x(b).max(x(f)) {
		return None
	}
	approach = obstacle_gap + edge_gap
	opening = { low: left + approach, high: right - approach }
	center = opening.low / 2 + opening.high / 2
	low = center - edge_gap
	high = center + edge_gap
	mid = y(p) / 2 + y(q) / 2
	# Rounding can collapse a track or erase the empty row.
	fits = opening.high - opening.low >= 2 * edge_gap and low - left >= approach and right - high >= approach
	columns = center - low >= edge_gap and high - center >= edge_gap
	rows = (mid - y(p)).abs() >= edge_gap and (mid - y(q)).abs() >= edge_gap
	if !fits or !columns or !rows {
		return None
	}
	margin = obstacle_gap.max(edge_gap)
	u = low.min(x(b)).min(x(f)) - margin
	v = high.max(x(b)).max(x(f)) + margin
	lo = y(p).min(y(q)) - margin
	hi = y(p).max(y(q)) + margin
	if !u.is_finite() or !v.is_finite() or !lo.is_finite() or !hi.is_finite() {
		return None
	}
	area = if horizontal {
		{ min_x: u, min_y: lo, max_x: v, max_y: hi }
	} else {
		{ min_x: lo, min_y: u, max_x: hi, max_y: v }
	}
	Some({ area, pair, opening, horizontal, enter: y(p), exit: y(q) })
}

# Stable ties place all starts before all ends at the same coordinate.
# Test closed intersections, including points and coincident segments.
events : List(RouteIndex.Bounds), Bool -> List(U64)
events = |boxes, horizontal| {
	starts = boxes.map(|b| if (horizontal) b.min_x else b.min_y)
	ends = boxes.map(|b| if (horizontal) b.max_x else b.max_y)
	RouteSort.by_value(starts.concat(ends))
}

# Count intersections without enumerating pairs. At each request's
# right side count rectangles that have started, subtract those
# already finished at its left side. For both counts take only the
# intervals whose bottom is at most its top and whose top is at
# least its bottom.
occupancy : List(RouteIndex.Bounds), U64 -> List(I64)
occupancy = |boxes, n| {
	# With few requests it costs less to scan the boxes directly
	# than to sort every endpoint twice. Cap the number of scans
	# independently of the drawing size. Both count closed contacts.
	if n <= 32 {
		return boxes.take_first(n).map(|area| boxes.fold(0.I64, |count, b| if (RouteIndex.overlaps(area, b)) count + 1 else count))
	}
	m = boxes.len()
	var $rank = List.repeat(0.U64, 2 * m)
	var $i = 0.U64
	# Only query endpoints need separate ranks. A low end
	# counts strictly earlier ends. A high end includes every
	# start through its own rank. Split before the low end
	# and after the high end to implement both cuts.
	for endpoint in events(boxes, False) {
		if endpoint < n {
			$i = $i + 1
		}
		$rank = $rank.set(endpoint, $i) ?? []
		if endpoint >= m and endpoint < m + n {
			$i = $i + 1
		}
	}
	ranks = $rank
	rank = |index| ranks.get(index) ?? crash "missing endpoint"
	var $open_low = PrefixCounts.create(2 * n + 1)
	var $open_high = PrefixCounts.create(2 * n + 1)
	var $closed_low = PrefixCounts.create(2 * n + 1)
	var $closed_high = PrefixCounts.create(2 * n + 1)
	var $counts = List.repeat(0.I64, n)
	for endpoint in events(boxes, True) {
		starts = endpoint < m
		i = if (starts) endpoint else endpoint - m
		lo = rank(i)
		hi = rank(i + m)
		if starts {
			if i < n {
				count = PrefixCounts.before($closed_low, hi + 1) - PrefixCounts.before($closed_high, lo)
				$counts = $counts.set(i, count) ?? []
			}
			$open_low = PrefixCounts.add($open_low, lo, 1)
			$open_high = PrefixCounts.add($open_high, hi, 1)
		} else {
			if i < n {
				count = PrefixCounts.before($open_low, hi + 1) - PrefixCounts.before($open_high, lo)
				$counts = $counts.set(i, count - ($counts.get(i) ?? 0)) ?? []
			}
			$closed_low = PrefixCounts.add($closed_low, lo, 1)
			$closed_high = PrefixCounts.add($closed_high, hi, 1)
		}
	}
	$counts
}

## Compare the sweep with a direct count for all integer rectangles in
## a three by three grid, including point and line rectangles.
expect {
	var $boxes = []
	for i in 0.U64..<3 {
		for j in 0.U64..<3 {
			for k in i..<3 {
				for l in j..<3 {
					$boxes = $boxes.append({ min_x: i.to_f64(), min_y: j.to_f64(), max_x: k.to_f64(), max_y: l.to_f64() })
				}
			}
		}
	}
	boxes = $boxes
	count = |b| boxes.fold(0.I64, |total, r| if (RouteIndex.overlaps(b, r)) total + 1 else total)
	for rects in [boxes, boxes.rev()] {
		counts = rects.map(count)
		for n in 1..=rects.len() {
			if occupancy(rects, n) != counts.take_first(n) {
				crash "wrong count at a strip boundary"
			}
		}
	}
	True
}
