import Geom
import Paths
import PrefixCounts
import RouteSort
import RouteIndex

## Geometry and graph traversals shared by the public metrics.
MetricsInternals :: {}.{

	## `[0, 1, .., n - 1]`, the shared building block for walking a bounded
	## range of indices without a loop construct.
	indices_up_to : U64 -> List(U64)
	indices_up_to = |n| List.repeat(0, n).map_with_index(|_, i| i)

	## Consecutive point pairs of a polyline as straight segments. A list
	## with fewer than two points yields no segments.
	polyline_segments : List({ x : F64, y : F64 }) -> List({ a : { x : F64, y : F64 }, b : { x : F64, y : F64 } })
	polyline_segments = |pts|
		pts.fold_with_index(
			[],
			|acc, p, i| {
				if i == 0 {
					acc
				} else {
					prev = pts.get(i - 1) ?? p
					acc.append({ a: prev, b: p })
				}
			},
		)

	Segment : { route : U64, a : Geom.Point, b : Geom.Point }

	# Keep every route contiguous and identify it by source index.
	# A cubic contributes its chord. A repeated point contributes no length.
	flatten : List(Geom.Route) -> List(Segment)
	flatten = |routes| {
		count = routes.fold(
			0.U64,
			|n, route| match route {
				Line(_, _) => n + 1
				Polyline(pts) => n + (pts.len().max(1) - 1)
				Curves(segs) => n + segs.len()
			},
		)
		var $out = List.with_capacity(count)
		var $index = 0.U64
		for route in routes {
			match route {
				Line(a, b) => {
					$out = $out.append({ route: $index, a, b })
				}
				Polyline(pts) => {
					for i in 1..<pts.len().max(1) {
						a = pts.get(i - 1) ?? crash "polyline segment needs a preceding point"
						b = pts.get(i) ?? crash "polyline segment needs its end point"
						$out = $out.append({ route: $index, a, b })
					}
				}
				Curves(segs) => {
					for s in segs {
						$out = $out.append({ route: $index, a: s.from, b: s.to })
					}
				}
			}
			$index = $index + 1
		}
		$out
	}

	## Twice the signed area of the triangle `a`, `b`, `c` — positive when
	## `c` lies to one side of the directed line `a -> b`, negative on the
	## other, zero when collinear.
	orient : { x : F64, y : F64 }, { x : F64, y : F64 }, { x : F64, y : F64 } -> F64
	orient = |a, b, c| (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)

	## Whether segment `p1 -> p2` and segment `p3 -> p4` cross at a single
	## interior point of both. Strict orientation signs on both sides mean
	## collinear overlaps and any touching at an endpoint (including
	## segments sharing an endpoint exactly) are excluded.
	proper_crossing : { x : F64, y : F64 }, { x : F64, y : F64 }, { x : F64, y : F64 }, { x : F64, y : F64 } -> Bool
	proper_crossing = |p1, p2, p3, p4| {
		d1 = MetricsInternals.orient(p3, p4, p1)
		d2 = MetricsInternals.orient(p3, p4, p2)
		d3 = MetricsInternals.orient(p1, p2, p3)
		d4 = MetricsInternals.orient(p1, p2, p4)
		((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) and ((d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0))
	}

	## Whether the incoming and outgoing directions
	## differ enough to read as a bend: the cross-product magnitude exceeds
	## `1e-9` scaled by both lengths, or the directions reverse (negative
	## dot product, which the cross test alone cannot see). A zero-length
	## direction never turns.
	turns : { x : F64, y : F64 }, { x : F64, y : F64 } -> Bool
	turns = |din, dout| {
		cross = din.x * dout.y - din.y * dout.x
		dot = din.x * dout.x + din.y * dout.y
		len_in = Geom.hypot(din.x, din.y)
		len_out = Geom.hypot(dout.x, dout.y)
		cross.abs() > 1.0e-9 * len_in * len_out or dot < 0
	}

	## Bends within one route: none for a line; for a polyline, interior
	## vertices where consecutive segment directions turn; for a curve
	## chain, joints where the incoming tangent (`to - ctl_b`) and the next
	## segment's outgoing tangent (`ctl_a - from`) turn.
	route_bends : Geom.Route -> U64
	route_bends = |route| {
		dirs = match route {
			Line(_, _) => []
			Polyline(pts) =>
				MetricsInternals.polyline_segments(pts).map(
					|s| {
						d = { x: s.b.x - s.a.x, y: s.b.y - s.a.y }
						{ start_dir: d, end_dir: d }
					},
				)
			Curves(segs) =>
				segs.map(
					|s| {
						start_dir: { x: s.ctl_a.x - s.from.x, y: s.ctl_a.y - s.from.y },
						end_dir: { x: s.to.x - s.ctl_b.x, y: s.to.y - s.ctl_b.y },
					},
				)
		}

		dirs.fold_with_index(
			0,
			|count, d, i| {
				if i == 0 {
					count
				} else {
					prev = dirs.get(i - 1) ?? d
					if MetricsInternals.turns(prev.end_dir, d.start_dir) {
						count + 1
					} else {
						count
					}
				}
			},
		)
	}

	# Integer endpoints can share a small range even in large drawings.
	# Count multiplicities at each (left, right) pair if the whole table
	# costs linear space. Sparse, irregular coordinates use the sorted sweep.
	Endpoint : { left : F64, right : F64 }
	strip_histogram : List(Geom.Route), Endpoint -> [Count(U64), General]
	strip_histogram = |routes, first| {
		var $low = first
		var $high = first
		for route in routes {
			match route {
				Line(a, b) => {
					$low = { left: $low.left.min(a.y), right: $low.right.min(b.y) }
					$high = { left: $high.left.max(a.y), right: $high.right.max(b.y) }
				}
				_ => crash "strip requires straight edges"
			}
		}
		low = $low
		high = $high
		# Each coordinate has magnitude below 2^25. The integer ranges
		# and their product fit in U64 even before the capacity check.
		left = (high.left - low.left).to_u64_wrap()
		right = (high.right - low.right).to_u64_wrap()
		if left == 0 or right == 0 {
			return Count(0)
		}

		# Regularly spaced ports need one slot per step, even when the
		# physical gap is large. The common divisor can only decrease.
		var $dx = 1.U64
		var $dy = 1.U64
		if (left + 1) * (right + 1) > 4 * routes.len() {
			step = |{ stride, offset }| {
				var $a = offset
				var $b = stride
				while $b > 0 {
					rest = $a % $b
					$a = $b
					$b = rest
				}
				$a
			}
			$dx = left
			$dy = right
			for route in routes {
				match route {
					Line(a, b) => {
						$dx = step({ stride: $dx, offset: (a.y - low.left).to_u64_wrap() })
						$dy = step({ stride: $dy, offset: (b.y - low.right).to_u64_wrap() })
					}
					_ => crash "strip requires straight edges"
				}
				if (left // $dx + 1) * (right // $dy + 1) > 4 * routes.len() {
					return General
				}
			}
		}
		rows = left // $dx + 1
		columns = right // $dy + 1
		var $cells = List.repeat(0.U64, rows * columns)
		for route in routes {
			end = match route {
				Line(a, b) => { left: a.y, right: b.y }
				_ => crash "strip requires straight edges"
			}
			row = (end.left - low.left).to_u64_wrap() // $dx
			column = (end.right - low.right).to_u64_wrap() // $dy
			# Subtracting the minima makes both indices zero-based.
			i = row * columns + column
			$cells = $cells.set(i, ($cells.get(i) ?? 0) + 1) ?? []
		}
		# Sweep left ends upwards and right ends downwards. Only earlier
		# rows with a strictly higher right end cross the current lines.
		var $seen = List.repeat(0.U64, columns)
		var $total = 0.U64
		for row in 0..<rows {
			var $above = 0.U64
			var $j = columns
			while $j > 0 {
				$j = $j - 1
				count = $cells.get(row * columns + $j) ?? 0
				earlier = $seen.get($j) ?? 0
				$total = $total + count * $above
				$above = $above + earlier
				$seen = $seen.set($j, earlier + count) ?? []
			}
		}
		Count($total)
	}

	# For straight edges between two columns, a crossing is an inversion
	# in endpoint order. Use this shortcut only where the original signed
	# area tests are exact. Each difference used in those tests has
	# at most 26 significant bits and each product at most 52.
	strip_crossings : List(Geom.Route) -> [Count(U64), General]
	strip_crossings = |routes| {
		is_exact = |v| v.abs() < 33554432 and (v.abs().floor_to_u64_try() ?? 0).to_f64() == v.abs()
		(x0, x1, first) = match routes.first() {
			Ok(Line(a, b)) if a.x != b.x and is_exact(a.y) and is_exact(b.y) => (a.x, b.x, { left: a.y, right: b.y })
			_ => return General
		}
		# Only the common x difference enters the two products.
		# Scaling by 256 also admits fractional column widths.
		span = (x1 - x0).abs()
		if span == 0 or (!is_exact(span) and !is_exact(span * 256) and !(is_exact(x0) and is_exact(x1))) {
			return General
		}
		var $ordered = True
		var $reversed = True
		var $prev = first
		for route in routes.drop_first(1) {
			match route {
				Line(a, b) if a.x == x0 and b.x == x1 and is_exact(a.y) and is_exact(b.y) => {
					$ordered = $ordered and a.y >= $prev.left and b.y >= $prev.right
					$reversed = $reversed and a.y > $prev.left and b.y < $prev.right
					$prev = { left: a.y, right: b.y }
				}
				_ => return General
			}
		}
		n = routes.len()
		if $ordered {
			return Count(0)
		}
		if $reversed {
			return Count(n * (n - 1) // 2)
		}
		match MetricsInternals.strip_histogram(routes, first) {
			Count(total) => return Count(total)
			General => {}
		}
		ends = routes.map(
			|r| match r {
				Line(a, b) => { left: a.y, right: b.y }
				_ => crash "strip requires straight edges"
			},
		)
		at = |i| ends.get(i) ?? crash "strip_crossings uses indices from RouteSort.by"
		# Equal starts enter the sweep in increasing end order. Equal ends
		# share a rank, so neither kind of contact adds a crossing.
		starts = RouteSort.by(
			n,
			|i, j| {
				a = at(i)
				b = at(j)
				a.left < b.left or (a.left == b.left and a.right < b.right)
			},
		)
		finishes = RouteSort.by(n, |i, j| at(i).right < at(j).right)
		Count(MetricsInternals.inversions(starts, finishes, |i| at(i).right))
	}

	inversions : List(U64), List(U64), (U64 -> F64) -> U64
	inversions = |starts, finishes, height| {
		n = starts.len()
		var $ranks = List.repeat(0.U64, n)
		var $rank = 0.U64
		var $previous = 0.F64
		for i in finishes {
			y = height(i)
			if y != $previous {
				$rank = $rank + 1
			}
			$previous = y
			$ranks = $ranks.set(i, $rank) ?? []
		}
		var $counts = PrefixCounts.create($rank + 1)
		var $seen = 0.U64
		var $total = 0.U64
		for i in starts {
			rank = $ranks.get(i) ?? crash "strip_crossings has a rank for every endpoint"
			$total = $total + ($seen - PrefixCounts.before($counts, rank + 1).to_u64_wrap())
			$counts = PrefixCounts.add($counts, rank, 1)
			$seen = $seen + 1
		}
		$total
	}

	# Keep the orientation test for extreme coordinates. In this range
	# distinct F64s differ by at least 1e-137. For perpendicular segments,
	# the sign comes from one product, which cannot underflow or overflow.
	safe_axis : F64 -> Bool
	safe_axis = |v| v == 0 or (v.abs() >= 1.0e-120 and v.abs() <= 1.0e150)

	# Rows are ordered by y, with one slot per horizontal segment. Find
	# the end of the prefix below y, optionally including exact ties.
	row_limit : List(F64), F64, Bool -> U64
	row_limit = |rows, y, inclusive| {
		var $lo = 0.U64
		var $hi = rows.len()
		while $lo < $hi {
			mid = ($lo + $hi) // 2
			row = rows.get(mid) ?? crash "row_limit checks a row inside its search interval"
			if row < y or (inclusive and row == y) {
				$lo = mid + 1
			} else {
				$hi = mid
			}
		}
		$lo
	}

	# If row starts and ends both follow height order, the rows
	# spanning a column form one contiguous interval. Intersect that
	# interval with the heights strictly inside the vertical segment.
	# Four cursors suffice when both vertical extents follow x order.
	ordered_sweep : List(Segment), { horizontal : List(U64), vertical : List(U64) } -> [Count(U64), General]
	ordered_sweep = |segments, { horizontal, vertical }| {
		at = |i| segments.get(i) ?? crash "segment index from sweep"
		ascending = |indices, project| {
			first = project(at(indices.first() ?? crash "nonempty orientation"))
			last = project(at(indices.last() ?? crash "nonempty orientation"))
			ordered = if first.key > last.key or first.lo > last.lo or first.hi > last.hi {
				indices.rev()
			} else {
				indices
			}
			var $prev = project(at(ordered.first() ?? crash "nonempty orientation"))
			for i in ordered {
				next = project(at(i))
				if next.key < $prev.key or next.lo < $prev.lo or next.hi < $prev.hi {
					return []
				}
				$prev = next
			}
			ordered
		}
		rows = ascending(horizontal, |s| { key: s.a.y, lo: s.a.x.min(s.b.x), hi: s.a.x.max(s.b.x) })
		if rows.is_empty() {
			return General
		}
		columns = ascending(vertical, |s| { key: s.a.x, lo: s.a.y.min(s.b.y), hi: s.a.y.max(s.b.y) })
		if columns.is_empty() {
			return General
		}
		row = |i| at(rows.get(i) ?? crash "row cursor within the sweep")
		var $open = 0.U64
		var $closed = 0.U64
		var $below = 0.U64
		var $through = 0.U64
		var $total = 0.U64
		for i in columns {
			s = at(i)
			while $open < rows.len() {
				h = row($open)
				if h.a.x.min(h.b.x) >= s.a.x {
					break
				}
				$open = $open + 1
			}
			while $closed < $open {
				h = row($closed)
				if h.a.x.max(h.b.x) > s.a.x {
					break
				}
				$closed = $closed + 1
			}
			while $below < rows.len() and row($below).a.y <= s.a.y.min(s.b.y) {
				$below = $below + 1
			}
			while $through < rows.len() and row($through).a.y < s.a.y.max(s.b.y) {
				$through = $through + 1
			}
			start = $below.max($closed)
			stop = $through.min($open)
			if start < stop {
				$total = $total + (stop - start)
			}
		}
		Count($total)
	}

	# Count horizontal/vertical pairs in a range of segments. Before
	# querying a column, open only rows starting strictly to its left
	# and close every row ending at or before it. Exclude ties on y too.
	sweep : List(Segment), U64, U64 -> U64
	sweep = |segments, start, stop| {
		at = |i| segments.get(i) ?? crash "sweep uses a range of segment indices"
		var $row_count = 0.U64
		for i in start..<stop {
			s = at(i)
			if s.a.x != s.b.x {
				$row_count = $row_count + 1
			}
		}
		if $row_count == 0 or $row_count == stop - start {
			return 0
		}
		var $horizontal = List.with_capacity($row_count)
		var $vertical = List.with_capacity(stop - start - $row_count)
		for i in start..<stop {
			s = at(i)
			if s.a.x != s.b.x {
				$horizontal = $horizontal.append(i)
			} else if s.a.y != s.b.y {
				$vertical = $vertical.append(i)
			}
		}
		if $vertical.is_empty() {
			return 0
		}

		horizontal = $horizontal
		vertical = $vertical
		match MetricsInternals.ordered_sweep(segments, { horizontal, vertical }) {
			Count(total) => return total
			General => {}
		}
		# If every row spans every column and vice versa, no order
		# is needed. Strict bounds exclude contacts at either end.
		spans = |lines, points, axis| {
			var $lo = 0 - F64.highest
			var $hi = F64.highest
			for i in lines {
				s = at(i)
				a = axis(s.a)
				b = axis(s.b)
				$lo = $lo.max(a.min(b))
				$hi = $hi.min(a.max(b))
				if $lo >= $hi {
					return False
				}
			}
			for i in points {
				p = axis(at(i).a)
				if p <= $lo or p >= $hi {
					return False
				}
			}
			True
		}
		if spans(horizontal, vertical, |p| p.x) and spans(vertical, horizontal, |p| p.y) {
			return horizontal.len() * vertical.len()
		}
		segment_at = |i| at(horizontal.get(i) ?? crash "row order indexes horizontal segments")
		order = RouteSort.by(horizontal.len(), |i, j| segment_at(i).a.y < segment_at(j).a.y)
		row_at = |i| segment_at(order.get(i) ?? crash "events index sorted horizontal segments")
		rows = order.map(|i| segment_at(i).a.y)
		start_x = |i| {
			s = row_at(i)
			s.a.x.min(s.b.x)
		}
		end_x = |i| {
			s = row_at(i)
			s.a.x.max(s.b.x)
		}
		column_at = |i| at(vertical.get(i) ?? crash "column order indexes vertical segments")
		starts = RouteSort.by(horizontal.len(), |i, j| start_x(i) < start_x(j))
		ends = RouteSort.by(horizontal.len(), |i, j| end_x(i) < end_x(j))
		columns = RouteSort.by(vertical.len(), |i, j| column_at(i).a.x < column_at(j).a.x)
		var $active = PrefixCounts.create(horizontal.len())
		var $opened = 0.U64
		var $closed = 0.U64
		var $total = 0.U64
		for i in columns {
			s = column_at(i)
			x = s.a.x
			while $opened < starts.len() {
				row = starts.get($opened) ?? crash "start index within sorted rows"
				if start_x(row) >= x {
					break
				}
				$active = PrefixCounts.add($active, row, 1)
				$opened = $opened + 1
			}
			while $closed < ends.len() {
				row = ends.get($closed) ?? crash "end index within sorted rows"
				if end_x(row) > x {
					break
				}
				$active = PrefixCounts.add($active, row, -1)
				$closed = $closed + 1
			}
			lo = MetricsInternals.row_limit(rows, s.a.y.min(s.b.y), True)
			hi = MetricsInternals.row_limit(rows, s.a.y.max(s.b.y), False)
			$total = $total + (PrefixCounts.before($active, hi) - PrefixCounts.before($active, lo)).to_u64_wrap()
		}
		$total
	}

	# A route can cross itself. Deduct exactly those pairs, using the
	# same sweep for long routes so that one long path stays O(n log n).
	orthogonal_crossings : List(Segment) -> [General, Count(U64)]
	orthogonal_crossings = |segments| {
		for s in segments {
			if s.a.x != s.b.x and s.a.y != s.b.y {
				return General
			}
			if !MetricsInternals.safe_axis(s.a.x) or !MetricsInternals.safe_axis(s.a.y)
				or !MetricsInternals.safe_axis(s.b.x) or !MetricsInternals.safe_axis(s.b.y)
				{
					return General
				}
		}
		all = MetricsInternals.sweep(segments, 0, segments.len())
		if all == 0 {
			return Count(0)
		}
		at = |i| segments.get(i) ?? crash "segments of the same route form a contiguous run"
		var $own = 0.U64
		var $start = 0.U64
		while $start < segments.len() {
			route = at($start).route
			var $stop = $start + 1
			while $stop < segments.len() and at($stop).route == route {
				$stop = $stop + 1
			}
			if $stop - $start > 16 {
				$own = $own + MetricsInternals.sweep(segments, $start, $stop)
			} else {
				for i in $start..<$stop {
					a = at(i)
					for j in (i + 1)..<$stop {
						b = at(j)
						if MetricsInternals.proper_crossing(a.a, a.b, b.a, b.b) {
							$own = $own + 1
						}
					}
				}
			}
			$start = $stop
		}
		Count(all - $own)
	}

	# A segment can straddle the line only if its endpoints' enclosing
	# box does. Orientation is monotone along either coordinate for a
	# fixed line, even when rounded. Take the extrema at opposite corners
	# using the same arithmetic as the final intersection test.
	straddles : Segment, RouteIndex.Bounds -> Bool
	straddles = |s, box| {
		x0 = if s.b.y >= s.a.y {
			box.max_x
		} else {
			box.min_x
		}
		x1 = if s.b.y >= s.a.y {
			box.min_x
		} else {
			box.max_x
		}
		y0 = if s.b.x >= s.a.x {
			box.min_y
		} else {
			box.max_y
		}
		y1 = if s.b.x >= s.a.x {
			box.max_y
		} else {
			box.min_y
		}
		MetricsInternals.orient(s.a, s.b, { x: x0, y: y0 }) < 0 and MetricsInternals.orient(s.a, s.b, { x: x1, y: y1 }) > 0
	}

	# A run in either direction already gives the ranks and needs no
	# permutation. Equal starts can be visited in either order.
	start_order : List(Segment), (Segment -> F64) -> [Ascending, Descending, Sorted(List(U64))]
	start_order = |segments, low| {
		var $previous = low(segments.first() ?? crash "start_order needs a nonempty list")
		var $up = True
		var $down = True
		for s in segments {
			x = low(s)
			$up = $up and $previous <= x
			$down = $down and $previous >= x
			if !$up and !$down {
				return Sorted(RouteSort.by_value(segments.map(low)))
			}
			$previous = x
		}
		if $up {
			Ascending
		} else {
			Descending
		}
	}

	# One chord per route. Split the distinct vertices about the line
	# from the lexicographic minimum to the maximum. Each side is
	# monotone in x, so testing the turns verifies a simple convex ring.
	convex_crossings : List(Segment), F64 -> [General, Count(U64)]
	convex_crossings = |segments, span| {
		var $points = List.with_capacity(2 * segments.len())
		var $previous = 0.U64
		for s in segments {
			if !$points.is_empty() and s.route == $previous {
				return General
			}
			$points = $points.append(s.a).append(s.b)
			$previous = s.route
		}
		points = $points
		at = |i| points.get(i) ?? crash "missing chord end"
		by_y = RouteSort.by_value(points.map(|p| p.y))
		order = RouteSort.by_value(by_y.map(|i| at(i).x)).map(|k| by_y.get(k) ?? crash "missing endpoint index")
		left = at(order.first() ?? crash "missing first endpoint")
		right = at(order.last() ?? crash "missing last endpoint")
		# Each product is at most span squared. Leave ample room for
		# rounding in the differences, products and subtraction. On
		# a strictly convex polygon a minimum-area triangle occurs at
		# three consecutive vertices. For any fixed chord the nearest
		# vertex on either side is adjacent to one of its ends.
		margin = span * span * 1.0e-13
		var $lower = List.with_capacity(order.len())
		var $upper = List.with_capacity(order.len())
		for i in order {
			p = at(i)
			if (p.x == left.x and p.y == left.y) or (p.x == right.x and p.y == right.y) {
				$lower = $lower.append(i)
			} else {
				side = MetricsInternals.orient(left, right, p)
				if side < 0 - margin {
					$lower = $lower.append(i)
				} else if side > margin {
					$upper = $upper.append(i)
				} else {
					return General
				}
			}
		}
		ring = $lower.concat($upper.rev())
		var $ranks = List.repeat(0.U64, ring.len())
		var $first = 0.U64
		var $prev = left
		var $last = left
		var $distinct = 0.U64
		var $second = left
		var $index = 0.U64
		for i in ring {
			p = at(i)
			if $distinct == 0 or p.x != $last.x or p.y != $last.y {
				if $distinct >= 2 and MetricsInternals.orient($prev, $last, p) <= margin {
					return General
				}
				if $distinct == 1 {
					$second = p
				}
				$prev = $last
				$last = p
				$first = $index
				$distinct = $distinct + 1
			}
			$ranks = $ranks.set(i, $first) ?? []
			$index = $index + 1
		}
		if $distinct < 4 {
			return Count(0)
		}
		if MetricsInternals.orient($prev, $last, left) <= margin or MetricsInternals.orient($last, left, $second) <= margin {
			return General
		}
		Count(MetricsInternals.count_chords(ring, $ranks))
	}

	# At each vertex remove all closing chords before counting.
	# Each remaining chord opened after a closing chord crosses it.
	# Opening chords last excludes every shared endpoint and loop.
	count_chords : List(U64), List(U64) -> U64
	count_chords = |ring, ranks| {
		rank = |i| ranks.get(i) ?? crash "missing endpoint rank"
		id = |i| ring.get(i) ?? crash "missing ring index"
		other = |i| rank(id(i).bitwise_xor(1))
		var $open = PrefixCounts.create(ring.len())
		var $active = 0.U64
		var $total = 0.U64
		var $start = 0.U64
		while $start < ring.len() {
			var $end = $start
			while $end < ring.len() and rank(id($end)) == $start {
				peer = other($end)
				if peer < $start {
					$open = PrefixCounts.add($open, peer, -1)
					$active = $active - 1
				}
				$end = $end + 1
			}
			var $begins = 0.U64
			for k in $start..<$end {
				peer = other(k)
				if peer < $start {
					$total = $total + ($active - PrefixCounts.before($open, peer + 1).to_u64_wrap())
				} else if peer > $start {
					$begins = $begins + 1
				}
			}
			if $begins > 0 {
				$open = PrefixCounts.add($open, $start, $begins.to_i64_wrap())
				$active = $active + $begins
			}
			$start = $end
		}
		$total
	}

	# On the exact grid, split into parallel families. For each pair,
	# the signed areas relative to their two lines give independent
	# coordinates. Each line of the first family has constant y and
	# each of the second constant x. The areas are exact by the same
	# bound as the crossing test, so touching endpoints remain ties.
	# Limit this to four directions (at most six sweeps).
	bundle_crossings : List(Segment) -> [General, Count(U64)]
	bundle_crossings = |segments| {
		var $directions = List.with_capacity(4)
		for s in segments {
			if s.a.x != s.b.x or s.a.y != s.b.y {
				dx = s.b.x - s.a.x
				dy = s.b.y - s.a.y
				var $known = False
				for d in $directions {
					if dx * (d.b.y - d.a.y) == dy * (d.b.x - d.a.x) {
						$known = True
						break
					}
				}
				if !$known {
					if $directions.len() == 4 {
						return General
					}
					$directions = $directions.append(s)
				}
			}
		}
		directions = $directions
		var $total = 0.U64
		for i in 0..<directions.len() {
			h = directions.get(i) ?? crash "missing horizontal direction"
			for j in (i + 1)..<directions.len() {
				v = directions.get(j) ?? crash "missing vertical direction"
				project = |p| { x: MetricsInternals.orient(v.a, v.b, p), y: MetricsInternals.orient(h.a, h.b, p) }
				var $pair = List.with_capacity(segments.len())
				for s in segments {
					a = project(s.a)
					b = project(s.b)
					if (a.x == b.x) != (a.y == b.y) {
						$pair = $pair.append({ route: s.route, a, b })
					}
				}
				match MetricsInternals.orthogonal_crossings($pair) {
					Count(n) => {
						$total = $total + n
					}
					General => return General
				}
			}
		}
		Count($total)
	}

	forward : Segment -> Segment
	forward = |s| {
		if s.a.x < s.b.x {
			s
		} else {
			{ route: s.route, a: s.b, b: s.a }
		}
	}

	# Rows can still determine the crossing count when different node
	# widths stagger the ports. Trim each line to the common strip.
	# Lines from adjacent ports must stay on opposite sides of
	# the midpoint between their port heights throughout the
	# trimmed part. Checking the inner edge suffices by linearity.
	staggered_crossings : List(Segment), F64, F64 -> [General, Count(U64)]
	staggered_crossings = |segments, left, right| {
		if left >= right {
			return General
		}
		at = |i| MetricsInternals.forward(segments.get(i) ?? crash "missing strip segment")
		separated = |order, x, endpoint| {
			var $prior = at(order.first() ?? crash "nonempty strip")
			var $shared = False
			var $start = 0.U64
			var $k = 1.U64
			var $below = { x, y: 0.F64 }
			for i in order.drop_first(1) {
				s = at(i)
				a = endpoint($prior)
				b = endpoint(s)
				if a.y == b.y {
					# A shared port adds a line to this group. Check
					# its lower boundary now and its upper one when
					# we reach a line from the next port.
					if a.x != b.x or ($start > 0 and MetricsInternals.orient(s.a, s.b, $below) >= 0) {
						return General
					}
					$shared = True
				} else {
					# Midpoints add at most one significant bit to the
					# differences, so the products still fit in 53 bits.
					p = { x, y: (a.y + b.y) * 0.5 }
					if MetricsInternals.orient($prior.a, $prior.b, p) <= 0 or MetricsInternals.orient(s.a, s.b, p) >= 0 {
						return General
					}
					# Check all earlier lines in the group against
					# the same midpoint. Each is visited only once.
					for j in $start..<$k - 1 {
						other = at(order.get(j) ?? crash "missing line at port")
						if MetricsInternals.orient(other.a, other.b, p) <= 0 {
							return General
						}
					}
					$start = $k
					$below = p
				}
				$prior = s
				$k = $k + 1
			}
			if $shared {
				Shared
			} else {
				Distinct
			}
		}
		by_start = RouteSort.by_value(segments.map(|s| MetricsInternals.forward(s).a.y))
		ports = separated(by_start, left, |s| s.a)
		if ports == General {
			return General
		}
		finishes = RouteSort.by_value(segments.map(|s| MetricsInternals.forward(s).b.y))
		if separated(finishes, right, |s| s.b) == General {
			return General
		}
		# Lines sharing the same port cannot cross each other.
		# Keep equal starts in finish order. Equal finishes
		# already share a rank in the inversion count.
		starts = if ports == Shared {
			order = RouteSort.by_value(finishes.map(|i| at(i).a.y))
			order.map(|j| finishes.get(j) ?? crash "missing ordered port")
		} else {
			by_start
		}
		Count(MetricsInternals.inversions(starts, finishes, |i| at(i).b.y))
	}

	# Order the segments where they enter a common strip. As we move
	# outwards from the strip, the shorter tails end first. Check every
	# pair that can become neighbors where the shorter tail ends. If
	# they have stayed in order there, they were in order throughout
	# their overlap by linearity. Each tail enters and leaves once.
	ordered_tails : List(Segment), List(U64), List(F64), F64, Bool -> Bool
	ordered_tails = |segments, order, heights, x, left| {
		endpoint = |s| if left {
			s.a
		} else {
			s.b
		}
		at = |i| MetricsInternals.forward(segments.get(i) ?? crash "missing tail")
		height = |i| heights.get(i) ?? crash "missing projected height"
		var $stack = List.with_capacity(order.len())
		for i in order {
			s = at(i)
			p = endpoint(s)
			y = height(i)
			while !$stack.is_empty() {
				j = $stack.last() ?? crash "nonempty stack"
				t = at(j)
				q = endpoint(t)
				pop = if left {
					q.x >= p.x
				} else {
					q.x <= p.x
				}
				(shorter, longer) = if pop {
					(t, s)
				} else {
					(s, t)
				}
				tip = endpoint(shorter)
				side = MetricsInternals.orient(longer.a, longer.b, tip)
				if y == height(j) {
					# Division may round distinct heights to a tie. Accept
					# only an exact endpoint contact or collinear lines.
					other = if left {
						shorter.b
					} else {
						shorter.a
					}
					if side != 0 or (tip.x != x and MetricsInternals.orient(longer.a, longer.b, other) != 0) {
						return False
					}
				} else if (pop and side > 0) or (!pop and side < 0) {
					return False
				}
				if !pop {
					break
				}
				$stack = $stack.drop_last(1)
			}
			$stack = $stack.append(i)
		}
		True
	}

	# Different lengths can move the ports outside their endpoint
	# rows even when all crossings lie in the common strip.
	trimmed_crossings : List(Segment), F64, F64 -> [General, Count(U64)]
	trimmed_crossings = |segments, left, right| {
		if left >= right {
			return General
		}
		# On the exact grid each product has at most 51 significant
		# bits. Only the final division can round, so unequal results
		# give the true order. Check ties before counting inversions.
		heights = |x| segments.map(|s| (s.a.y * (s.b.x - x) + s.b.y * (x - s.a.x)) / (s.b.x - s.a.x))
		ends = heights(right)
		finishes = RouteSort.by_value(ends)
		if !MetricsInternals.ordered_tails(segments, finishes, ends, right, False) {
			return General
		}
		begins = heights(left)
		# Break ties at entry by exit order. Touches at either
		# boundary then contribute no inversion.
		order = RouteSort.by_value(finishes.map(|i| begins.get(i) ?? crash "missing left height"))
		starts = order.map(|j| finishes.get(j) ?? crash "missing end")
		if !MetricsInternals.ordered_tails(segments, starts, begins, left, True) {
			return General
		}
		Count(MetricsInternals.inversions(starts, finishes, |i| ends.get(i) ?? crash "missing right height"))
	}

	dense_crossings : List(Segment), RouteIndex.Bounds, F64 -> [General, Count(U64)]
	dense_crossings = |segments, shared, span| {
		match MetricsInternals.bundle_crossings(segments) {
			Count(total) => return Count(total)
			General => {}
		}
		# The remaining counts assume one segment per route.
		var $previous = (segments.first() ?? crash "nonempty strip").route
		for s in segments.drop_first(1) {
			if s.route == $previous {
				return General
			}
			$previous = s.route
		}
		match MetricsInternals.staggered_crossings(segments, shared.min_x, shared.max_x) {
			Count(total) => return Count(total)
			General => {}
		}
		match MetricsInternals.trimmed_crossings(segments, shared.min_x, shared.max_x) {
			Count(total) => return Count(total)
			General => {}
		}
		# Ports on rows instead of columns obey the same test.
		# Swapping axes reverses both orientation signs exactly.
		if shared.min_y < shared.max_y {
			swap = |p| { x: p.y, y: p.x }
			across = segments.map(|s| { route: s.route, a: swap(s.a), b: swap(s.b) })
			match MetricsInternals.staggered_crossings(across, shared.min_y, shared.max_y) {
				Count(total) => return Count(total)
				General => {}
			}
			match MetricsInternals.trimmed_crossings(across, shared.min_y, shared.max_y) {
				Count(total) => return Count(total)
				General => {}
			}
		}
		MetricsInternals.convex_crossings(segments, span)
	}

	diagonal_crossings : List(Segment) -> [General, Count(U64)]
	diagonal_crossings = |segments| {
		# On a 1/256-unit grid with scaled magnitudes below 2^25, the
		# differences have at most 26 bits and both area products at
		# most 52. We can also reject disjoint boxes in this case.
		exact_grid = |v| {
			units = v.abs() * 256
			units < 33554432 and (units.floor_to_u64_try() ?? 0).to_f64() == units
		}
		var $exact = True
		var $shared = { min_x: 0 - F64.highest, min_y: 0 - F64.highest, max_x: F64.highest, max_y: F64.highest }
		var $extent = { min_x: F64.highest, min_y: F64.highest, max_x: 0 - F64.highest, max_y: 0 - F64.highest }
		for s in segments {
			if !MetricsInternals.safe_axis(s.a.x) or !MetricsInternals.safe_axis(s.a.y)
				or !MetricsInternals.safe_axis(s.b.x) or !MetricsInternals.safe_axis(s.b.y) {
				return General
			}
			$exact = $exact and exact_grid(s.a.x) and exact_grid(s.a.y) and exact_grid(s.b.x) and exact_grid(s.b.y)
			box = RouteIndex.segment_extent(s.a, s.b)
			$extent = RouteIndex.enclose($extent, box)
			$shared = { min_x: $shared.min_x.max(box.min_x), min_y: $shared.min_y.max(box.min_y), max_x: $shared.max_x.min(box.max_x), max_y: $shared.max_y.min(box.max_y) }
		}
		span = ($extent.max_x - $extent.min_x).max($extent.max_y - $extent.min_y)
		if !$exact {
			match MetricsInternals.convex_crossings(segments, span) {
				Count(total) => return Count(total)
				General => {}
			}
		}
		# No two boxes can be pruned if they all cover a common area.
		if $exact and $shared.min_x < $shared.max_x and $shared.min_y < $shared.max_y {
			return MetricsInternals.dense_crossings(segments, $shared, span)
		}
		by_x = $extent.max_x - $extent.min_x >= $extent.max_y - $extent.min_y
		low = |s| if by_x {
			s.a.x.min(s.b.x)
		} else {
			s.a.y.min(s.b.y)
		}
		high = |s| if by_x {
			s.a.x.max(s.b.x)
		} else {
			s.a.y.max(s.b.y)
		}
		order = MetricsInternals.start_order(segments, low)
		at = |i| {
			index = match order {
				Ascending => i
				Descending => segments.len() - 1 - i
				Sorted(ranks) => ranks.get(i) ?? crash "missing segment rank"
			}
			segments.get(index) ?? crash "missing ordered segment"
		}
		# With little overlap on the longer axis, the sorted starts
		# suffice. Bound the trial before building the full range tree.
		if $exact {
			var $count = 0.U64
			var $fuel = 8 * segments.len()
			var $i = 0.U64
			while $i < segments.len() and $fuel > 0 {
				s = at($i)
				stop = high(s)
				var $j = $i + 1
				while $j < segments.len() {
					t = at($j)
					if low(t) > stop {
						break
					}
					if s.route != t.route and MetricsInternals.proper_crossing(s.a, s.b, t.a, t.b) {
						$count = $count + 1
					}
					$j = $j + 1
				}
				$fuel = $fuel - ($j - $i - 1).min($fuel)
				$i = $i + 1
			}
			if $i == segments.len() {
				return Count($count)
			}
			match MetricsInternals.dense_crossings(segments, $shared, span) {
				Count(total) => return Count(total)
				General => {}
			}
		}
		Count(MetricsInternals.range_crossings(segments.len(), at, $exact))
	}

	pair_crossings : List(Segment) -> U64
	pair_crossings = |segments| {
		var $total = 0.U64
		for i in 0..<segments.len() {
			s = segments.get(i) ?? crash "missing segment"
			var $j = i + 1
			while $j < segments.len() {
				t = segments.get($j) ?? crash "missing later segment"
				if s.route != t.route and MetricsInternals.proper_crossing(s.a, s.b, t.a, t.b) {
					$total = $total + 1
				}
				$j = $j + 1
			}
		}
		$total
	}

	# Index eight adjacent segments together. Each internal node
	# encloses two children. The tree uses linear space even if
	# every segment intersects every other segment.
	range_crossings : U64, (U64 -> Segment), Bool -> U64
	range_crossings = |n, at, exact| {
		width = 8.U64
		groups = (n + width - 1) // width
		var $boxes = List.with_capacity(groups)
		for g in 0..<groups {
			first = at(g * width)
			var $box = RouteIndex.segment_extent(first.a, first.b)
			for i in (g * width + 1)..<((g + 1) * width).min(n) {
				s = at(i)
				$box = RouteIndex.enclose($box, RouteIndex.segment_extent(s.a, s.b))
			}
			$boxes = $boxes.append($box)
		}
		boxes = $boxes
		ranges = RouteIndex.ranges_for(boxes)
		var $total = 0.U64
		for i in 0..<n {
			s = at(i)
			bounds = RouteIndex.segment_extent(s.a, s.b)
			# Start with the tail of this leaf, then only visit later
			# leaves in the traversal. Every pair is tested at most once.
			first = groups + i // width
			var $node = first
			while $node != 0 {
				box = RouteIndex.bound_at(boxes, ranges, $node)
				hit = $node == first or if exact {
					box.max_x > bounds.min_x and box.max_y > bounds.min_y and box.min_x < bounds.max_x and box.min_y < bounds.max_y
				} else {
					MetricsInternals.straddles(s, box)
				}
				if hit and $node < groups {
					$node = $node * 2
				} else {
					if hit {
						start = ($node - groups) * width
						var $j = if $node == first {
							i + 1
						} else {
							start
						}
						stop = (start + width).min(n)
						while $j < stop {
							t = at($j)
							if s.route != t.route and MetricsInternals.proper_crossing(s.a, s.b, t.a, t.b) {
								$total = $total + 1
							}
							$j = $j + 1
						}
					}
					# Skip the entire subtree by climbing past right children.
					while $node % 2 == 1 {
						$node = $node // 2
					}
					if $node > 0 {
						$node = $node + 1
					}
				}
			}
		}
		$total
	}

	# Thread the positioned nodes of each component in source order so the
	# sum visits precisely the same pairs, in the same floating-point order.
	successors : { labels : List(U64), count : U64 }, U64 -> List(U64)
	successors = |components, count| {
		var $heads = List.repeat(count, components.count)
		var $next = List.repeat(count, count)
		for offset in 0..<count {
			i = count - 1 - offset
			label = components.labels.get(i) ?? crash "successors needs one label per node"
			$next = $next.set(i, $heads.get(label) ?? count) ?? []
			$heads = $heads.set(label, i) ?? []
		}
		$next
	}
}

# An interval ends before every start at the same coordinate.
# Its stop rank is the number of starts strictly below its end.
# Two intervals overlap iff each starts before the other's stop.
BoxCount :: {}.{
	Point : { x : F64, y : F64 }
	Size : { width : F64, height : F64 }
	Span : { lo : F64, hi : F64 }
	Rank : { start : U64, stop : U64 }
	Axis : { starts : List(U64), ends : List(U64), ranks : List(Rank) }

	# Uniform sizes use the centers for both orders. Compare differences
	# directly to the common required distance, even on a fractional grid.
	# For mixed sizes, compare explicit ends only when arithmetic is exact.
	axis : List(Span), F64 -> Axis
	axis = |spans, distance| {
		n = spans.len()
		at = |i| spans.get(i) ?? crash "one interval per box"
		# Process points before other intervals that open at the same
		# coordinate. Points query the active set without joining it.
		starts = RouteSort.by(
			n,
			|i, j| {
				a = at(i)
				b = at(j)
				a.lo < b.lo or (a.lo == b.lo and a.hi == a.lo and b.hi != b.lo)
			},
		)
		ends = if distance > 0 {
			starts
		} else {
			RouteSort.by(n, |i, j| at(i).hi < at(j).hi)
		}
		var $ranks = List.repeat({ start: 0.U64, stop: 0.U64 }, n)
		for j in 0..<n {
			i = starts.get(j) ?? crash "one start per box"
			$ranks = $ranks.set(i, { start: j, stop: 0 }) ?? []
		}
		var $limit = 0.U64
		for i in ends {
			hi = at(i).hi
			while $limit < n {
				j = starts.get($limit) ?? crash "start within the sweep"
				if at(j).lo - hi >= distance {
					break
				}
				$limit = $limit + 1
			}
			prev = $ranks.get(i) ?? crash "every end has a start"
			$ranks = $ranks.set(i, { ..prev, stop: $limit }) ?? []
		}
		{ starts, ends, ranks: $ranks }
	}

	count : Axis, List(Rank) -> U64
	count = |x, y| {
		n = y.len()
		var $opens = PrefixCounts.create(n)
		var $closes = PrefixCounts.create(n + 1)
		var $points = List.repeat(0.I64, n)
		var $end = 0.U64
		var $total = 0.U64
		for i in x.starts {
			r = x.ranks.get(i) ?? crash "every box has an x rank"
			while $end < n {
				j = x.ends.get($end) ?? crash "end within the sweep"
				p = x.ranks.get(j) ?? crash "every box has an x rank"
				if p.stop > r.start {
					break
				}
				$end = $end + 1
				if p.start < p.stop {
					s = y.get(j) ?? crash "every box has a y rank"
					$opens = PrefixCounts.add($opens, s.start, -1)
					$closes = PrefixCounts.add($closes, s.stop, -1)
					if s.stop <= s.start {
						$points = $points.set(s.stop, ($points.get(s.stop) ?? 0) - 1) ?? []
					}
				}
			}
			q = y.get(i) ?? crash "every box has a y rank"
			# Count active intervals opening below the top and subtract
			# those closing at or below the bottom. A point at another
			# point's height would contribute -1, so restore that tie.
			point = q.stop <= q.start
			ties = if point {
				$points.get(q.stop) ?? 0
			} else {
				0
			}
			$total = $total + (PrefixCounts.before($opens, q.stop) + ties - PrefixCounts.before($closes, q.start + 1)).to_u64_wrap()
			if r.start < r.stop {
				$opens = PrefixCounts.add($opens, q.start, 1)
				$closes = PrefixCounts.add($closes, q.stop, 1)
				if point {
					$points = $points.set(q.stop, ties + 1) ?? []
				}
			}
		}
		$total
	}

	# Express every input in units of 1/256 with at most 49 bits.
	# Halving the sum and forming endpoints then fit in the 53-bit
	# significand, as do the original center differences and size sums.
	exact : F64 -> Bool
	exact = |v| {
		k = v.abs() * 256
		k < 562949953421312 and (k.floor_to_u64_try() ?? 0).to_f64() == k
	}

	# For sparse rounded inputs, only compare nearby centers on
	# the axis with the largest spread in box widths.
	# An empty order requests all pairs in source order for short
	# inputs and coordinates that cannot be sorted.
	pairs : List(Point), List(Size), F64, U64, List(U64), Bool, F64 -> U64
	pairs = |positions, sizes, gap, n, order, horizontal, limit| {
		var $count = 0.U64
		for row in 0..<n {
			i = order.get(row) ?? row
			pi = positions.get(i) ?? crash "aligned prefix"
			si = sizes.get(i) ?? crash "aligned prefix"
			for k in (row + 1)..<n {
				j = order.get(k) ?? k
				pj = positions.get(j) ?? crash "aligned prefix"
				if !order.is_empty() and (
					if horizontal {
						pj.x - pi.x
					} else {
						pj.y - pi.y
					}
				) >= limit {
					break
				}
				sj = sizes.get(j) ?? crash "aligned prefix"
				if (pi.x - pj.x).abs() < (si.width + sj.width) / 2 + gap and (pi.y - pj.y).abs() < (si.height + sj.height) / 2 + gap {
					$count = $count + 1
				}
			}
		}
		$count
	}

	# The caller has proved mx and my are strictly positive. On the
	# exact grid, use integer units of 1/256. Otherwise widen cells
	# by 1/16. A violating pair is then less than 16/17 of a cell
	# apart before rounding. Below 2^40 cells, rounding the span,
	# subtraction and division together perturb each index by less
	# than 1/1024 before flooring. Thus adjacent cells still suffice.
	cells : { positions : List(Point), sizes : List(Size), gap : F64, n : U64, low : Point, high : Point, mx : F64, my : F64, on_grid : Bool } -> [Count(U64), General]
	cells = |{ positions, sizes, gap, n, low, high, mx, my, on_grid }| {
		if !on_grid and (mx < 1e-100 or my < 1e-100 or mx > 1e100 or my > 1e100 or (high.x - low.x) / mx >= 1_099_511_627_776 or (high.y - low.y) / my >= 1_099_511_627_776) {
			return General
		}
		cell_index = |delta, limit| if on_grid {
			(delta * 256).to_u64_wrap() // (limit * 256).to_u64_wrap()
		} else {
			(delta / (limit * 1.0625)).to_u64_wrap()
		}
		columns = cell_index(high.x - low.x, mx) + 1
		rows = cell_index(high.y - low.y, my) + 1
		if rows > 4 * n // columns or (!on_grid and rows * columns < n // 24) {
			return General
		}
		# A head points to the newest box in its cell. Earlier boxes
		# form a chain of decreasing indices ending at n.
		var $heads = List.repeat(n, rows * columns)
		var $next = List.with_capacity(n)
		var $budget = 24 * n
		var $count = 0.U64
		for i in 0..<n {
			p = positions.get(i) ?? crash "aligned prefix"
			s = sizes.get(i) ?? crash "aligned prefix"
			x = cell_index(p.x - low.x, mx)
			y = cell_index(p.y - low.y, my)
			for row in (y.max(1) - 1)..<(y + 2).min(rows) {
				for col in (x.max(1) - 1)..<(x + 2).min(columns) {
					var $j = $heads.get(row * columns + col) ?? n
					while $j < i {
						if $budget == 0 {
							return General
						}
						$budget = $budget - 1
						q = positions.get($j) ?? crash "earlier center"
						t = sizes.get($j) ?? crash "earlier size"
						if (p.x - q.x).abs() < (s.width + t.width) / 2 + gap and (p.y - q.y).abs() < (s.height + t.height) / 2 + gap {
							$count = $count + 1
						}
						$j = $next.get($j) ?? n
					}
				}
			}
			# Bounds include p, hence x < columns and y < rows.
			cell = y * columns + x
			$next = $next.append($heads.get(cell) ?? n)
			$heads = $heads.set(cell, i) ?? []
		}
		Count($count)
	}

	# For rounded coordinates the original test can disagree with
	# comparing precomputed box edges. Bound each operand separately.
	# All distances and thresholds then round as in the pair test.
	Group : { start : U64, end : U64, low : Point, high : Point, small : Size, large : Size, child : U64 }

	group : List(Point), List(Size), List(U64), U64, U64 -> Group
	group = |positions, sizes, order, start, end| {
		first = order.get(start) ?? crash "empty box group"
		var $low = positions.get(first) ?? crash "missing center"
		var $high = $low
		var $small = sizes.get(first) ?? crash "missing size"
		var $large = $small
		for k in (start + 1)..<end {
			i = order.get(k) ?? crash "missing box"
			p = positions.get(i) ?? crash "missing center"
			s = sizes.get(i) ?? crash "missing size"
			$low = { x: $low.x.min(p.x), y: $low.y.min(p.y) }
			$high = { x: $high.x.max(p.x), y: $high.y.max(p.y) }
			$small = { width: $small.width.min(s.width), height: $small.height.min(s.height) }
			$large = { width: $large.width.max(s.width), height: $large.height.max(s.height) }
		}
		{ start, end, low: $low, high: $high, small: $small, large: $large, child: 0 }
	}

	partition : List(Point), List(Size), List(U64), Group, Bool, Bool -> { order : List(U64), cut : U64 }
	partition = |positions, sizes, ids, a, all_x, all_y| {
		var $order = ids
		# Split on the coordinate or size contributing most to
		# the uncertainty. The split affects cost alone.
		w = (a.large.width - a.small.width) / 2
		h = (a.large.height - a.small.height) / 2
		x = a.high.x - a.low.x
		y = a.high.y - a.low.y
		horizontal = all_y or (!all_x and x.max(w) >= y.max(h))
		by_size = if horizontal {
			w > x
		} else {
			h > y
		}
		mid = if horizontal {
			if by_size {
				a.small.width / 2 + a.large.width / 2
			} else {
				a.low.x / 2 + a.high.x / 2
			}
		} else if by_size {
			a.small.height / 2 + a.large.height / 2
		} else {
			a.low.y / 2 + a.high.y / 2
		}
		var $at = a.start
		for k in a.start..<a.end {
			idx = $order.get(k) ?? crash "missing box"
			value = if by_size {
				s = sizes.get(idx) ?? crash "missing size"
				if horizontal {
					s.width
				} else {
					s.height
				}
			} else {
				p = positions.get(idx) ?? crash "missing center"
				if horizontal {
					p.x
				} else {
					p.y
				}
			}
			if value <= mid {
				if k != $at {
					other = $order.get($at) ?? crash "missing box"
					$order = $order.set(k, other) ?? []
					$order = $order.set($at, idx) ?? []
				}
				$at = $at + 1
			}
		}
		# Even coincident centers or a midpoint rounding to
		# the high end must produce two nonempty ranges.
		cut = if $at == a.start or $at == a.end {
			a.start + (a.end - a.start) // 2
		} else {
			$at
		}
		{ order: $order, cut }
	}

	# Only split an ambiguous group. Cache both children for all
	# subsequent comparisons. A split partitions one contiguous range,
	# so the tree needs at most two records per box.
	grouped : List(Point), List(Size), F64, List(U64), Group -> U64
	grouped = |positions, sizes, gap, ids, root| {
		var $order = ids
		var $groups = List.with_capacity(8).append(root)
		var $stack = List.with_capacity(16).append((0.U64, 0.U64))
		var $count = 0.U64
		while !$stack.is_empty() {
			(u, v) = $stack.last() ?? crash "missing box comparison"
			$stack = $stack.drop_last(1)
			left = $groups.get(u) ?? crash "missing group"
			right = $groups.get(v) ?? crash "missing group"
			swap = left.end - left.start < right.end - right.start
			(a, b, i, j) = if swap {
				(right, left, v, u)
			} else {
				(left, right, u, v)
			}
			near_x = (a.low.x - b.high.x).max(b.low.x - a.high.x).max(0)
			near_y = (a.low.y - b.high.y).max(b.low.y - a.high.y).max(0)
			if near_x < (a.large.width + b.large.width) / 2 + gap and near_y < (a.large.height + b.large.height) / 2 + gap {
				far_x = (a.high.x - b.low.x).max(b.high.x - a.low.x)
				far_y = (a.high.y - b.low.y).max(b.high.y - a.low.y)
				all_x = far_x < (a.small.width + b.small.width) / 2 + gap
				all_y = far_y < (a.small.height + b.small.height) / 2 + gap
				len = a.end - a.start
				if all_x and all_y {
					$count = $count + (
						if i == j {
							(len // 2) * (len - 1 + len % 2)
						} else {
							len * (b.end - b.start)
						}
					)
				} else if len <= 12 {
					for k in a.start..<a.end {
						m = $order.get(k) ?? crash "missing box"
						p = positions.get(m) ?? crash "missing center"
						s = sizes.get(m) ?? crash "missing size"
						start = if i == j {
							k + 1
						} else {
							b.start
						}
						for l in start..<b.end {
							t = $order.get(l) ?? crash "missing box"
							q = positions.get(t) ?? crash "missing center"
							h = sizes.get(t) ?? crash "missing size"
							if (p.x - q.x).abs() < (s.width + h.width) / 2 + gap and (p.y - q.y).abs() < (s.height + h.height) / 2 + gap {
								$count = $count + 1
							}
						}
					}
				} else {
					var $child = a.child
					if $child == 0 {
						split = BoxCount.partition(positions, sizes, $order, a, all_x, all_y)
						$order = split.order
						cut = split.cut
						$child = $groups.len()
						$groups = $groups.set(i, { ..a, child: $child }) ?? []
						$groups = $groups.append(BoxCount.group(positions, sizes, $order, a.start, cut))
						$groups = $groups.append(BoxCount.group(positions, sizes, $order, cut, a.end))
					}
					c = $child
					if i == j {
						$stack = $stack.append((c, c)).append((c + 1, c + 1)).append((c, c + 1))
					} else {
						$stack = $stack.append((c, j)).append((c + 1, j))
					}
				}
			}
		}
		$count
	}

	sweep : List(Point), List(Size), F64, U64 -> [Count(U64), General]
	sweep = |positions, sizes, gap, n| {
		if !F64.is_finite(gap) {
			return General
		}
		s0 = sizes.get(0) ?? crash "nonempty prefix"
		var $same = True
		var $grid = BoxCount.exact(gap)
		var $low = { x: F64.highest, y: F64.highest }
		var $high = { x: 0 - F64.highest, y: 0 - F64.highest }
		var $min = s0
		var $max = s0
		var $step_x = F64.highest
		var $step_y = F64.highest
		for i in 0..<n {
			p = positions.get(i) ?? crash "aligned prefix"
			s = sizes.get(i) ?? crash "aligned prefix"
			if !F64.is_finite(p.x) or !F64.is_finite(p.y) or !F64.is_finite(s.width) or !F64.is_finite(s.height) {
				return General
			}
			$same = $same and s == s0
			$grid = $grid and BoxCount.exact(p.x) and BoxCount.exact(p.y) and BoxCount.exact(s.width) and BoxCount.exact(s.height)
			if i > 0 {
				$step_x = $step_x.min((p.x - $high.x).max($low.x - p.x))
				$step_y = $step_y.min((p.y - $high.y).max($low.y - p.y))
			}
			$low = { x: $low.x.min(p.x), y: $low.y.min(p.y) }
			$high = { x: $high.x.max(p.x), y: $high.y.max(p.y) }
			$min = { width: $min.width.min(s.width), height: $min.height.min(s.height) }
			$max = { width: $max.width.max(s.width), height: $max.height.max(s.height) }
		}
		# A lower bound on every gap can certify separation. Conversely,
		# compare the whole extent with the smallest required distance.
		dx = ($min.width + $min.width) / 2 + gap
		dy = ($min.height + $min.height) / 2 + gap
		mx = ($max.width + $max.width) / 2 + gap
		my = ($max.height + $max.height) / 2 + gap
		if mx <= 0 or my <= 0 or $step_x >= mx or $step_y >= my {
			return Count(0)
		}
		if $high.x - $low.x < dx and $high.y - $low.y < dy {
			return Count((n // 2) * (n - 1 + n % 2))
		}
		if $grid or !$same {
			match BoxCount.cells({ positions, sizes, gap, n, low: $low, high: $high, mx, my, on_grid: $grid }) {
				Count(total) => return Count(total)
				General => {}
			}
		}
		same = $same
		if !same and (!$grid or dx < 0 or dy < 0) {
			horizontal = ($high.x - $low.x) / mx >= ($high.y - $low.y) / my
			key = |i| {
				p = positions.get(i) ?? crash "aligned prefix"
				if horizontal {
					p.x
				} else {
					p.y
				}
			}
			limit = if horizontal {
				mx
			} else {
				my
			}
			ids = MetricsInternals.indices_up_to(n)
			range = if horizontal {
				$high.x - $low.x
			} else {
				$high.y - $low.y
			}
			if range >= 2 * limit or n <= 64 {
				order = RouteSort.by_value(ids.map(key))
				# If the 64th neighbor is already too far away, the
				# direct scan has a fixed bound on candidates per box.
				var $sparse = True
				for k in 64..<n.max(64) {
					if key(order.get(k) ?? crash "missing neighbor") - key(order.get(k - 64) ?? crash "missing box") < limit {
						$sparse = False
						break
					}
				}
				if $sparse {
					return Count(BoxCount.pairs(positions, sizes, gap, n, order, horizontal, limit))
				}
			}
			root = { start: 0.U64, end: n, low: $low, high: $high, small: $min, large: $max, child: 0.U64 }
			return Count(BoxCount.grouped(positions, sizes, gap, ids, root))
		}
		spans = |horizontal| {
			var $out = List.with_capacity(n)
			for i in 0..<n {
				p = positions.get(i) ?? crash "aligned prefix"
				center = if horizontal {
					p.x
				} else {
					p.y
				}
				half = if same {
					0.F64
				} else {
					s = sizes.get(i) ?? crash "aligned prefix"
					(
						if horizontal {
							s.width
						} else {
							s.height
						}
					) / 2 + gap / 2
				}
				$out = $out.append({ lo: center - half, hi: center + half })
			}
			$out
		}
		x = BoxCount.axis(
			spans(True),
			if same {
				dx
			} else {
				0
			},
		)
		y = BoxCount.axis(
			spans(False),
			if same {
				dy
			} else {
				0
			},
		)
		Count(BoxCount.count(x, y.ranks))
	}
}

## Compare layouts using the same geometry measurements. Use crossings and
## bends to compare routes, displacement to track motion after a graph edit,
## and stress to compare drawing distances with paths through the graph.
Metrics :: {}.{

	## Area of the layout bounds — the amount of page the drawing claims.
	## Smaller is denser. Constant time.
	area : { x : F64, y : F64, width : F64, height : F64 } -> F64
	area = |bounds| bounds.width * bounds.height

	## Count intersections strictly inside two segments on different routes.
	## Touching endpoints and overlapping segments do not count. Each cubic
	## segment is approximated by the straight line between its endpoints.
	##
	## After reading the routes, counting n horizontal and vertical segments
	## takes O(n log n) time when each nonzero coordinate has magnitude
	## from 1e-120 to 1e150.
	## Straight lines from one column to another with integer coordinates
	## smaller than 2^25 in magnitude also take O(n log n) time at most.
	## On those lines, counting takes linear time if each end uses a
	## fixed set of regularly spaced ports.
	## For one segment per route, when all distinct endpoints form a
	## strictly convex polygon and the turns are clear of rounding
	## error, counting by perimeter order takes at most O(n log n).
	## Segments in up to four directions also take at most O(n log n)
	## on a 1/256-unit grid with coordinates below 131072 in magnitude.
	## Opposite directions count as one.
	## On the same grid, with one segment per route, the count can
	## use the order along the two sides of a shared horizontal or
	## vertical strip. This takes at most O(n log n) when the order
	## is clear and no segments cross outside the strip.
	## Other drawings use segment bounds to skip distant groups.
	## Storage is linear. Overlapping bounds, nearly collinear routes
	## and extreme coordinates can still require quadratic time.
	crossings : List(Geom.Route) -> U64
	crossings = |routes| {
		if routes.len() < 2 {
			return 0
		}
		match MetricsInternals.strip_crossings(routes) {
			Count(total) => return total
			General => {}
		}
		segments = MetricsInternals.flatten(routes)
		if segments.len() > 16 {
			match MetricsInternals.orthogonal_crossings(segments) {
				Count(total) => return total
				General => {}
			}
			match MetricsInternals.diagonal_crossings(segments) {
				Count(total) => return total
				General => {}
			}
		}
		MetricsInternals.pair_crossings(segments)
	}

	## How many corners the reader's eye must follow along the edges.
	## Lines have none; a polyline bends at each interior vertex where the
	## incoming and outgoing directions differ; a curve chain bends at each
	## joint where the incoming tangent (`to - ctl_b`) and outgoing tangent
	## (`ctl_a - from`) differ — smooth chains with matching tangents add
	## nothing. Directions differ when the cross-product magnitude exceeds
	## `1e-9` relative to both segment lengths, or when they reverse
	## outright. Linear in the total number of route pieces.
	bends : List(Geom.Route) -> U64
	bends = |routes| routes.fold(0, |total, route| total + MetricsInternals.route_bends(route))

	## The drawing's shape as width over height — near 1 is roughly square,
	## large is a wide banner, small is a tall column. Degenerate rule,
	## chosen to stay finite: a zero-height bounds with zero width (a point
	## or empty layout) reports 1, and a zero-height bounds with positive
	## width (a fully flat layout) reports its width, which still grows the
	## flatter and wider the drawing gets. Constant time.
	aspect_ratio : { x : F64, y : F64, width : F64, height : F64 } -> F64
	aspect_ratio = |bounds| {
		if bounds.height > 0 {
			bounds.width / bounds.height
		} else if bounds.width == 0 {
			1
		} else {
			bounds.width
		}
	}

	## Count pairs of nodes closer than the required clearance. Expand each
	## centered box by `gap / 2` on every side and count strict overlaps on
	## both axes. Touching is allowed. Match positions and sizes by index
	## and ignore indices present in only one list.
	##
	## For finite inputs, counting takes O(n log n) time for equal sizes.
	## This bound also holds for varying sizes when all coordinates, sizes
	## and the gap are multiples of 1/256 with magnitudes below 2^41 and
	## sizes and gap are nonnegative. For other mixed sizes, nearby
	## boxes are checked in small cells when possible. Crowded groups
	## are counted together when their bounds decide every pair. In the
	## worst case, ambiguous groups can still take O(n²) time.
	separation_violations : List({ x : F64, y : F64 }), List({ width : F64, height : F64 }), F64 -> U64
	separation_violations = |positions, sizes, gap| {
		n = positions.len().min(sizes.len())

		if n >= 16 {
			match BoxCount.sweep(positions, sizes, gap, n) {
				Count(v) => return v
				General => {}
			}
		}
		BoxCount.pairs(positions, sizes, gap, n, [], True, F64.infinity)
	}

	## How far the drawing moved between two layouts of the same nodes —
	## the stability measure (F7): small numbers mean a reader's mental map
	## survives a re-layout. Distances are between index-aligned position
	## pairs; indices present in only one list are ignored, and no pairs at
	## all reports `{ mean: 0, max: 0 }`. Linear in the number of pairs.
	displacement : List({ x : F64, y : F64 }), List({ x : F64, y : F64 }) -> { mean : F64, max : F64 }
	displacement = |before, after| {
		n = before.len().min(after.len())

		totals = MetricsInternals.indices_up_to(n).fold(
			{ sum: 0.0, max: 0.0 },
			|acc, i| {
				a = before.get(i) ?? { x: 0, y: 0 }
				b = after.get(i) ?? { x: 0, y: 0 }
				d = Geom.hypot(b.x - a.x, b.y - a.y)
				{ sum: acc.sum + d, max: acc.max.max(d) }
			},
		)

		if n == 0 {
			{ mean: 0, max: 0 }
		} else {
			{ mean: totals.sum / n.to_f64(), max: totals.max }
		}
	}

	## Sum squared relative distance errors over reachable node pairs.
	## A pair's ideal distance is the shortest undirected hop count times
	## `unit`. A score of zero means every measured pair has its ideal length.
	## Missing positions, invalid edge references and nonpositive or nonfinite
	## ideal lengths contribute nothing. Paths can pass through unpositioned
	## nodes. The traversal uses linear space. Dense components can skip
	## deeper searches when all remaining distances must be two hops.
	## Worst-case time for a component with n nodes and m edges is
	## O(n * (n + m)).
	stress : { nodes : List({ width : F64, height : F64 }), edges : List({ from : U64, to : U64 }) }, List({ x : F64, y : F64 }), F64 -> F64
	stress = |graph, positions, unit| {
		n = graph.nodes.len()
		count = n.min(positions.len())
		if count < 2 or unit <= 0 or !F64.is_finite(unit) {
			return 0
		}
		# Sparse inputs pay little for rescanning edges. With more
		# edges than nodes, remove repeats and check whether one
		# expansion from a source proves every remaining distance.
		raw = Paths.adjacency(n, graph.edges)
		index = raw.neighbors.len() > 2 * n
		adj = if index {
			Paths.distinct_neighbors(raw)
		} else {
			raw
		}
		components = Paths.components(adj)
		next = MetricsInternals.successors(components, count)
		labels = if index {
			components.labels
		} else {
			[]
		}
		bounds = if index {
			Paths.hop_bounds(adj, components)
		} else {
			[]
		}
		# The source index marks entries visited in this search. Each node
		# enters the queue at most once, so every write is in bounds.
		var $visits = List.repeat({ source: n, hops: 0.U64 }, n)
		var $queue = List.repeat(0.U64, n)
		var $sum = 0.F64
		for source in 0..<count {
			var $target = next.get(source) ?? count
			if $target < count {
				$queue = $queue.set(0, source) ?? []
				$visits = $visits.set(source, { source, hops: 0 }) ?? []
				var $head = 0.U64
				var $tail = 1.U64
				limit = if index {
					Paths.search_limit(adj, { bounds, labels, source })
				} else {
					n
				}
				while $head < $tail and $head < limit {
					u = $queue.get($head) ?? crash "stress queue is shorter than its tail"
					$head = $head + 1
					hops = ($visits.get(u) ?? crash "stress queue contains an invalid node").hops + 1
					var $slot = adj.offsets.get(u) ?? 0
					stop = adj.offsets.get(u + 1) ?? 0
					while $slot < stop {
						v = adj.neighbors.get($slot) ?? crash "stress adjacency offset exceeds its table"
						$slot = $slot + 1
						if ($visits.get(v) ?? crash "stress adjacency contains an invalid node").source != source {
							$visits = $visits.set(v, { source, hops }) ?? []
							$queue = $queue.set($tail, v) ?? []
							$tail = $tail + 1
						}
					}
				}
				a = positions.get(source) ?? crash "stress source is outside the positioned prefix"
				while $target < count {
					visit = $visits.get($target) ?? crash "stress target exceeds node count"
					hops = if visit.source == source {
						visit.hops
					} else if limit == 1 {
						2
					} else {
						crash "unreachable component member"
					}
					ideal = hops.to_f64() * unit
					if F64.is_finite(ideal) and ideal > 0 {
						b = positions.get($target) ?? crash "stress target is outside the positioned prefix"
						drawn = Geom.hypot(b.x - a.x, b.y - a.y)
						relative = (drawn - ideal) / ideal
						$sum = Geom.saturate($sum + relative * relative)
					}
					$target = next.get($target) ?? count
				}
			}
		}
		$sum
	}
}

## Area multiplies the normalized bounding-box extents.
expect Metrics.area({ x: 0, y: 0, width: 8, height: 5 }) == 40

## Two lines that cross transversally count one crossing.
expect Metrics.crossings([Line({ x: 0, y: 0 }, { x: 10, y: 10 }), Line({ x: 0, y: 10 }, { x: 10, y: 0 })]) == 1

## Two parallel lines never cross.
expect Metrics.crossings([Line({ x: 0, y: 0 }, { x: 10, y: 0 }), Line({ x: 0, y: 5 }, { x: 10, y: 5 })]) == 0

## Routes sharing an attachment point touch, not cross.
expect Metrics.crossings([Line({ x: 0, y: 0 }, { x: 10, y: 10 }), Line({ x: 10, y: 10 }, { x: 20, y: 0 })]) == 0

## Two polylines forming an X cross exactly once.
expect
	Metrics.crossings([
		Polyline([{ x: 0, y: 0 }, { x: 4, y: 4 }, { x: 10, y: 10 }]),
		Polyline([{ x: 0, y: 10 }, { x: 6, y: 4 }, { x: 10, y: 0 }]),
	])
		== 1

## Curve routes are scored by their chords, which here cross once.
expect
	Metrics.crossings([
		Curves([{ from: { x: 0, y: 0 }, ctl_a: { x: 3, y: 0 }, ctl_b: { x: 7, y: 10 }, to: { x: 10, y: 10 } }]),
		Curves([{ from: { x: 0, y: 10 }, ctl_a: { x: 3, y: 10 }, ctl_b: { x: 7, y: 0 }, to: { x: 10, y: 0 } }]),
	])
		== 1

## Coincident rows and columns count with multiplicity. The other
## segments only touch one endpoint, overlap, or have zero length.
expect {
	row = Line({ x: -2, y: 0 }, { x: 2, y: 0 })
	column = Line({ x: -0.0, y: 2 }, { x: 0, y: -2 })
	routes = List.repeat(row, 10).concat(List.repeat(column, 4)).concat([
		Line({ x: -2, y: -1 }, { x: -2, y: 1 }),
		Line({ x: 2, y: 1 }, { x: 2, y: -1 }),
		Line({ x: -1, y: -2 }, { x: 1, y: -2 }),
		Line({ x: 1, y: 2 }, { x: -1, y: 2 }),
		Line({ x: 0, y: 0 }, { x: 0, y: 0 }),
		Polyline([]),
		Polyline([{ x: 0, y: 0 }]),
	])
	Metrics.crossings(routes) == 40 and Metrics.crossings(routes.rev()) == 40
}

## Only the crossing with the other route counts. Exercise both a
## short path and a path long enough to need its own sweep.
expect {
	p = Geom.point
	path = [p(0, 0), p(4, 0), p(4, 4), p(2, 4), p(2, -2)]
	other = Line(p(1, -1), p(1, 1))
	padding = List.repeat(Line(p(8, 0), p(8, 1)), 16)
	Metrics.crossings(padding.concat([Polyline(path), other])) == 1
		and Metrics.crossings([Polyline(path.concat(List.repeat(p(2, -2), 16))), other]) == 1
}

## A single chain of cubic chords can cross itself many times.
expect {
	p = Geom.point
	chords = List.repeat({}, 18).map_with_index(
		|_, i| {
			k = (i // 2 + 1).to_f64()
			if i % 2 == 0 {
				{ from: p(0, k), to: p(10, k), ctl_a: p(1, 1), ctl_b: p(2, 2) }
			} else {
				{ from: p(k, 0), to: p(k, 10), ctl_a: p(1, 1), ctl_b: p(2, 2) }
			}
		},
	)
	Metrics.crossings([Curves(chords), Line(p(10, 0.5), p(0, 0.5))]) == 9
}

## At very small scales the original orientation products round to
## zero. Keep this behavior when the input is large enough to sort.
expect {
	p = Geom.point
	tiny = 1.0e-200.F64
	h = Line(p(0 - tiny, 0), p(tiny, 0))
	v = Line(p(0, 0 - tiny), p(0, tiny))
	Metrics.crossings(List.repeat(h, 20).append(v)) == 0
}

## A single diagonal crosses every horizontal row.
expect {
	p = Geom.point
	rows = List.repeat(Line(p(0, 1), p(3, 1)), 20)
	Metrics.crossings(rows.append(Line(p(0, 0), p(2, 2)))) == 20
}

## The sorted scan must not count two visits to the same point or
## two crossing segments from a single path.
expect {
	p = Geom.point
	path = Polyline([p(0, 0), p(4, 4), p(0, 4), p(4, 0)])
	others = List.repeat(Line(p(4, 0), p(8, 4)), 16)
	Metrics.crossings(others.append(path)) == 0
}

## Adjacent diagonal pairs in descending order. The final unpaired
## segment touches its neighbors only at the boundary.
expect {
	p = Geom.point
	routes = List.repeat({}, 39).map_with_index(
		|_, i| {
			y = (i // 2).to_f64() * 4 + 0.25
			if i % 2 == 0 {
				Line(p(0, y), p(4, y + 4))
			} else {
				Line(p(4, y), p(0, y + 4))
			}
		},
	)
	Metrics.crossings(routes) == 19 and Metrics.crossings(routes.rev()) == 19
}

## These nearly collinear segments have disjoint extents, but their
## rounded orientation signs can disagree with exact arithmetic. The
## range test must preserve the same signs as a single pair comparison.
expect {
	p = Geom.point
	a = Line(p(13, 7.571112416723811), p(7, 4.07675283977436))
	b = Line(p(27, 15.72461809627253), p(33, 19.218977673221982))
	routes = List.repeat(a, 10).concat(List.repeat(b, 13))
	Metrics.crossings(routes) == 130 * Metrics.crossings([a, b])
}

## Overlapping projections can exhaust the sorted scan. Every pair
## crosses within each group, and none cross between the groups.
expect {
	p = Geom.point
	routes = List.repeat({}, 99).map_with_index(
		|_, i| {
			k = (i % 33).to_f64()
			y = (i // 33).to_f64() * 40
			Polyline([p(0, y + k), p(200, y + 32 - k)])
		},
	)
	Metrics.crossings(routes) == 3 * 33 * 16
}

## Four directions with mixed spans, repeated points and a path that
## crosses itself. Compare the projected sweeps with strict pair tests.
expect {
	p = Geom.point
	lines = List.repeat({}, 44).map_with_index(
		|_, i| {
			y = ((i * 37) % 11).to_f64() - 5
			match i % 4 {
				0 => Line(p(-8, y - 4), p(8, y + 4))
				1 => Line(p(8, y - 4), p(-8, y + 4))
				2 => Line(p(y, -4), p(y, 4))
				_ => Line(p(-4, y), p(4, y))
			}
		},
	)
	path = Polyline([p(-8, -4), p(8, 4), p(8, 4), p(-8, 4), p(8, -4)])
	routes = lines.append(path)
	expected = MetricsInternals.pair_crossings(MetricsInternals.flatten(routes))
	Metrics.crossings(routes) == expected and Metrics.crossings(routes.rev()) == expected
}

## Every ascending line meets every descending line. A final short
## segment touches the first line and misses the others.
expect {
	p = Geom.point
	lines = List.repeat({}, 48).map_with_index(
		|_, i| {
			x = ((i * 37) % 48).to_f64() / 256
			if i % 2 == 0 {
				Line(p(x, 2 * x), p(1 + x, 1 + 2 * x))
			} else {
				Line(p(x, 1), p(1 + x, 0))
			}
		},
	)
	contact = Line(p(0.5, 0.5), p(1, 0))
	Metrics.crossings(lines) == 24 * 24 and Metrics.crossings(lines.append(contact)) == 24 * 24
}

## Staggered ports can leave the row order intact or let two
## lines cross before the common strip. Include reversed routes.
expect {
	for offset in [2.F64, 48] {
		lines = List.repeat({}, 37).map_with_index(
			|_, i| {
				x = (i % 3).to_f64() * offset
				a = Geom.point(x, i.to_f64() * 4)
				b = Geom.point(222 - x, ((i * 17) % 37).to_f64() * 4)
				if i % 2 == 0 {
					Line(a, b)
				} else {
					Line(b, a)
				}
			},
		)
		expected = MetricsInternals.pair_crossings(MetricsInternals.flatten(lines))
		if Metrics.crossings(lines) != expected or Metrics.crossings(lines.rev()) != expected {
			crash "staggered crossing count changed"
		}
	}
	True
}

## Several lines can share a staggered port at either end. Exclude
## those contacts from inversions, including repeated lines, both
## orientations and interleaved input order.
expect {
	lines = List.repeat({}, 64).map_with_index(
		|_, i| {
			j = (i * 37) % 64
			u = j // 4
			v = ((j * 17) % 64) // 4
			a = Geom.point((u % 3).to_f64(), u.to_f64() * 4)
			b = Geom.point(384 - (v % 3).to_f64(), v.to_f64() * 4)
			if i % 2 == 0 {
				Line(a, b)
			} else {
				Line(b, a)
			}
		},
	)
	routes = lines.concat(lines)
	vertical = routes.map(
		|r| match r {
			Line(a, b) => Line(Geom.point(a.y, a.x), Geom.point(b.y, b.x))
			_ => r
		},
	)
	segments = MetricsInternals.flatten(routes)
	expected = MetricsInternals.pair_crossings(segments)
	MetricsInternals.staggered_crossings(segments, 2, 382) == Count(expected)
		and Metrics.crossings(routes.rev()) == expected and Metrics.crossings(vertical) == expected
}

## Many directions cross inside a common strip. The endpoints need
## not stay in their original rows. Reversing or transposing preserves
## every crossing, and repeated segments remain separate routes.
expect {
	lines = List.repeat({}, 55).map_with_index(
		|_, i| {
			j = (37 * i) % 55
			slope = (1 + j % 11).to_f64()
			left = (16 + j % 5).to_f64()
			right = (16 + j % 7).to_f64()
			h = (j // 11).to_f64()
			a = Geom.point(0 - left, h - left * slope)
			b = Geom.point(right, h + right * slope)
			if i % 2 == 0 {
				Line(a, b)
			} else {
				Line(b, a)
			}
		},
	)
	routes = lines.concat(lines)
	transposed = routes.map(
		|r| match r {
			Line(a, b) => Line(Geom.point(a.y, a.x), Geom.point(b.y, b.x))
			_ => crash "expected a line"
		},
	)
	segments = MetricsInternals.flatten(routes)
	expected = MetricsInternals.pair_crossings(segments)
	expected == 55 * 10 * 10 and MetricsInternals.trimmed_crossings(segments, -16, 16) == Count(expected)
		and Metrics.crossings(routes.rev()) == expected and Metrics.crossings(transposed) == expected
}

## Two longer tails can cross after a shorter intervening one ends.
## A line that starts at the strip boundary can also hide a crossing
## exactly on it. Both require the general test.
expect {
	p = Geom.point
	check = |routes, left| {
		segments = MetricsInternals.flatten(routes)
		MetricsInternals.pair_crossings(segments) == 1
			and MetricsInternals.trimmed_crossings(segments, left, 4) == General
	}
	check([Line(p(-4, 4), p(4, -4)), Line(p(-1, 1.5), p(4, 1.5)), Line(p(-4, 0), p(4, 6))], -1)
		and check([Line(p(-4, -4), p(4, 4)), Line(p(0, 0), p(4, 0)), Line(p(-4, 4), p(4, -4))], 0)
}

## Heights at x=0 differ by less than one rounding step. Only
## verified contacts can share a rank in the inversion count.
expect {
	p = Geom.point
	line = |x| Line(p(-1, 131070), p(x, 131070 + 1.F64 / 256))
	contact = Line(p(0, 0), p(129999, 1))
	a = line(130000)
	b = line(129999)
	ambiguous = MetricsInternals.flatten([a, b, contact])
	repeated = MetricsInternals.flatten([a, a, contact])
	MetricsInternals.trimmed_crossings(ambiguous, 0, 129999) == General
		and MetricsInternals.trimmed_crossings(repeated, 0, 129999) == Count(0)
}

## Contacts on each edge of the common strip add no crossing.
expect {
	p = Geom.point
	lines = [Line(p(-1, -1), p(5, 5)), Line(p(0, 0), p(4, 0)), Line(p(0, 4), p(4, 0)), Line(p(0, 4), p(4, 4))]
	segments = MetricsInternals.flatten(lines)
	MetricsInternals.pair_crossings(segments) == 1 and MetricsInternals.trimmed_crossings(segments, 0, 4) == Count(1)
}

## Every line at a shared port must stay inside its row until
## the common strip. Equal heights alone do not identify a port.
expect {
	check = |lines| MetricsInternals.staggered_crossings(MetricsInternals.flatten(lines), 2, 10) == General
	low = Line(Geom.point(0, 0), Geom.point(10, 0))
	high = Line(Geom.point(2, 4), Geom.point(10, 4))
	check([Line(Geom.point(0, 0), Geom.point(10, 30)), low, high])
		and check([high, Line(Geom.point(0, 8), Geom.point(10, 8)), Line(Geom.point(0, 8), Geom.point(10, -30))])
		and check([low, Line(Geom.point(1, 0), Geom.point(10, 1)), high])
}

## No routes means no crossings.
expect Metrics.crossings([]) == 0

## A polyline through collinear points has no bends.
expect Metrics.bends([Polyline([{ x: 0, y: 0 }, { x: 5, y: 0 }, { x: 10, y: 0 }])]) == 0

## A right-angle polyline bends once.
expect Metrics.bends([Polyline([{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 10, y: 10 }])]) == 1

## A smooth curve chain with matching tangents at the joint has no bends.
expect
	Metrics.bends([
		Curves([
			{ from: { x: 0, y: 0 }, ctl_a: { x: 3, y: 2 }, ctl_b: { x: 7, y: 0 }, to: { x: 10, y: 0 } },
			{ from: { x: 10, y: 0 }, ctl_a: { x: 13, y: 0 }, ctl_b: { x: 17, y: 2 }, to: { x: 20, y: 0 } },
		]),
	])
		== 0

## A single line has no bends, and no routes have none.
expect Metrics.bends([Line({ x: 0, y: 0 }, { x: 9, y: 9 })]) == 0
expect Metrics.bends([]) == 0

## Aspect ratio is width over height for a positive-height bounds.
expect Metrics.aspect_ratio({ x: 0, y: 0, width: 8, height: 4 }) == 2

## A zero-size bounds is treated as square: ratio 1.
expect Metrics.aspect_ratio({ x: 0, y: 0, width: 0, height: 0 }) == 1

## A flat zero-height bounds reports its width instead of infinity.
expect Metrics.aspect_ratio({ x: 0, y: 0, width: 7, height: 0 }) == 7

## Boxes overlapping on both axes violate separation once per pair.
expect
	Metrics.separation_violations(
		[{ x: 0, y: 0 }, { x: 5, y: 0 }],
		[{ width: 10, height: 10 }, { width: 10, height: 10 }],
		0,
	)
		== 1

## Boxes that exactly touch are allowed.
expect
	Metrics.separation_violations(
		[{ x: 0, y: 0 }, { x: 10, y: 0 }],
		[{ width: 10, height: 10 }, { width: 10, height: 10 }],
		0,
	)
		== 0

## Boxes that clear each other but not the required gap still violate.
expect
	Metrics.separation_violations(
		[{ x: 0, y: 0 }, { x: 12, y: 0 }],
		[{ width: 10, height: 10 }, { width: 10, height: 10 }],
		4,
	)
		== 1

## Each square encloses two points and two perpendicular line boxes.
## The lines overlap each other. The points overlap only the square.
## Adjacent squares touch. Ignore the extra position or size.
expect {
	points = List.repeat({}, 20).map_with_index(|_, i| Geom.point((i // 5).to_f64() * 10, 0))
	sizes = List.repeat({}, 4).join_map(
		|_| [
			{ width: 10.F64, height: 10.F64 },
			{ width: 0, height: 0 },
			{ width: 0, height: 0 },
			{ width: 6, height: 0 },
			{ width: 0, height: 6 },
		],
	)
	Metrics.separation_violations(points.append(Geom.point(0, 0)), sizes, 0) == 20
		and Metrics.separation_violations(points.rev(), sizes.rev().append({ width: 100, height: 100 }), 0) == 20
}

## Exactly eight adjacent pairs round to less than a tenth apart.
expect {
	points = List.repeat({}, 16).map_with_index(|_, i| Geom.point(i.to_f64() * 0.1, 0))
	Metrics.separation_violations(points, List.repeat({ width: 0.1, height: 1 }, 16), 0) == 8
}

## No nodes means no separation violations.
expect Metrics.separation_violations([], [], 5) == 0

## A single node moved along a 3-4-5 triangle displaces by exactly 5.
expect Metrics.displacement([{ x: 0, y: 0 }], [{ x: 3, y: 4 }]) == { mean: 5, max: 5 }

## One moved and one still node average half the single displacement.
expect Metrics.displacement([{ x: 0, y: 0 }, { x: 1, y: 1 }], [{ x: 3, y: 4 }, { x: 1, y: 1 }]) == { mean: 2.5, max: 5 }

## No position pairs means no displacement.
expect Metrics.displacement([], []) == { mean: 0, max: 0 }

## A path graph drawn at exactly its ideal spacing has zero stress.
expect
	Metrics.stress(
		{
			nodes: [{ width: 1, height: 1 }, { width: 1, height: 1 }, { width: 1, height: 1 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		[{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 20, y: 0 }],
		10,
	)
		== 0

## The same path compressed to half its ideal spacing has positive stress.
expect
	Metrics.stress(
		{
			nodes: [{ width: 1, height: 1 }, { width: 1, height: 1 }, { width: 1, height: 1 }],
			edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }],
		},
		[{ x: 0, y: 0 }, { x: 5, y: 0 }, { x: 10, y: 0 }],
		10,
	)
		> 0

## Unreachable pairs contribute nothing: an isolated third node leaves an
## ideally spaced pair at zero stress.
expect
	Metrics.stress(
		{
			nodes: [{ width: 1, height: 1 }, { width: 1, height: 1 }, { width: 1, height: 1 }],
			edges: [{ from: 0, to: 1 }],
		},
		[{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 100, y: 100 }],
		10,
	)
		== 0

## An empty graph and a single node both score zero stress.
expect Metrics.stress({ nodes: [], edges: [] }, [], 10) == 0
expect Metrics.stress({ nodes: [{ width: 2, height: 2 }], edges: [] }, [{ x: 3, y: 4 }], 10) == 0

## Metrics are deterministic: the same nontrivial input scores the same bits.
expect {
	routes = [
		Polyline([{ x: 0, y: 0 }, { x: 4, y: 4 }, { x: 10, y: 10 }]),
		Polyline([{ x: 0, y: 10 }, { x: 6, y: 4 }, { x: 10, y: 0 }]),
		Line({ x: 2, y: 9 }, { x: 9, y: 2 }),
	]
	graph = {
		nodes: [{ width: 1, height: 1 }, { width: 1, height: 1 }, { width: 1, height: 1 }, { width: 1, height: 1 }],
		edges: [{ from: 0, to: 1 }, { from: 1, to: 2 }, { from: 2, to: 3 }, { from: 3, to: 0 }],
	}
	positions = [{ x: 0, y: 0 }, { x: 7, y: 1 }, { x: 8, y: 9 }, { x: 1, y: 8 }]
	Metrics.crossings(routes) == Metrics.crossings(routes)
		and Metrics.bends(routes) == Metrics.bends(routes)
		and Metrics.stress(graph, positions, 10) == Metrics.stress(graph, positions, 10)
}

## Two-column routes agree with the general segment test for repeated
## endpoints, reversed columns, ties and arbitrary input order.
expect {
	for n in 0..<40 {
		lines = List.repeat({}, n).map_with_index(
			|_, i| {
				a: Geom.point(
					if n % 2 == 0 {
						11
					} else {
						11.5
					},
					((7 * i + n) % 9).to_f64(),
				),
				b: Geom.point(-3, ((3 * i + n) % 11).to_f64()),
			},
		)
		fast = Metrics.crossings(lines.map(|s| Line(s.a, s.b)))
		reference = Metrics.crossings(lines.map(|s| Polyline([s.a, s.b])))
		if fast != reference {
			crash "crossing count changed at ${n.to_str()} lines"
		}
	}
	True
}

## A missing position can still connect two measured nodes. Ignore loops,
## duplicate links and out-of-range endpoints when computing hop distances.
expect {
	graph = {
		nodes: List.repeat({ width: 4, height: 2 }, 5),
		edges: [
			{ from: 0, to: 4 },
			{ from: 4, to: 2 },
			{ from: 1, to: 3 },
			{ from: 0, to: 0 },
			{ from: 4, to: 0 },
			{ from: 0, to: 5 },
		],
	}
	points = [Geom.point(0, 0), Geom.point(0, 1), Geom.point(10, 0), Geom.point(20, 1)]
	Metrics.stress(graph, points, 10) == 1.25
}

## Overflow in the squared relative error saturates at a finite score.
expect {
	graph = { nodes: List.repeat({ width: 0, height: 0 }, 2), edges: [{ from: 0, to: 1 }] }
	Metrics.stress(graph, [Geom.point(0, 0), Geom.point(1.0e200, 0)], 1) == F64.highest
}

## Each rising line crosses both falling lines. Lines sharing either
## port add no crossing to that count.
expect {
	p = Geom.point
	a = Line(p(0, -500), p(10, 20))
	b = Line(p(0, 200), p(10, -80))
	c = Line(p(0, -500), p(10, -80))
	d = Line(p(0, 200), p(10, 20))
	Metrics.crossings([a, c, b, d, b, a]) == 4 and Metrics.crossings([b, b, c, d, a, a]) == 4
}

## Slanted rows of boxes at the edge of the exact grid reach adjacent
## cells. Only consecutive boxes violate the two-unit clearance.
expect {
	positions = List.repeat({}, 16).map_with_index(|_, i| Geom.point(-2199023255551 + i.to_f64(), 2199023255551 - i.to_f64()))
	sizes = List.repeat({ width: 1.75, height: 1.75 }, 16)
	Metrics.separation_violations(positions, sizes, 0.25) == 15 and Metrics.separation_violations(positions.rev(), sizes, 0.25) == 15
}

## Crowded cells exhaust the comparison budget. The two clusters
## touch at their boundaries, so only pairs in the same cluster count.
expect {
	positions = List.repeat(Geom.point(-1, 0), 60).concat(List.repeat(Geom.point(1, 0), 60))
	Metrics.separation_violations(positions, List.repeat({ width: 2, height: 2 }, 120), 0) == 60 * 59
}

## Neither endpoint can reach the other directly. Five repeated
## edges to the same neighbor cannot turn a three-hop path into two.
## The intermediate vertices have no positions.
expect {
	nodes = List.repeat({ width: 1.F64, height: 1.F64 }, 4)
	edges = List.repeat({ from: 0.U64, to: 2.U64 }, 5).concat([{ from: 2, to: 3 }, { from: 3, to: 1 }])
	Metrics.stress({ nodes, edges }, [Geom.point(0, 0), Geom.point(6, 0)], 1) == 1
}
