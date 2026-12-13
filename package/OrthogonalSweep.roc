import Geom
import PrefixCounts
import RouteSort

## Shared geometry for counting crossings and checking a single path.
OrthogonalSweep :: {}.{
	Segment : { route : U64, a : Geom.Point, b : Geom.Point }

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
		match OrthogonalSweep.ordered_sweep(segments, { horizontal, vertical }) {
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
			lo = OrthogonalSweep.row_limit(rows, s.a.y.min(s.b.y), True)
			hi = OrthogonalSweep.row_limit(rows, s.a.y.max(s.b.y), False)
			$total = $total + (PrefixCounts.before($active, hi) - PrefixCounts.before($active, lo)).to_u64_wrap()
		}
		$total
	}

	# A strictly alternating path that never reverses on one axis
	# cannot cross itself. Its perpendicular legs have distinct
	# coordinates and each parallel leg joins consecutive ones.
	monotone_axes : List(Geom.Point) -> { x : Bool, y : Bool }
	monotone_axes = |points| {
		var $increasing_x = True
		var $decreasing_x = True
		var $increasing_y = True
		var $decreasing_y = True
		var $previous = False
		for i in 1..<points.len() {
			a = points.get(i - 1) ?? crash "missing segment start"
			b = points.get(i) ?? crash "missing segment end"
			vertical = a.x == b.x
			if (i > 1 and vertical == $previous) or vertical == (a.y == b.y) {
				return { x: False, y: False }
			}
			$previous = vertical
			$increasing_x = $increasing_x and a.x <= b.x
			$decreasing_x = $decreasing_x and a.x >= b.x
			$increasing_y = $increasing_y and a.y <= b.y
			$decreasing_y = $decreasing_y and a.y >= b.y
		}
		{ x: $increasing_x or $decreasing_x, y: $increasing_y or $decreasing_y }
	}

	# Sort the nonempty intervals on each line by start. At a start,
	# two earlier intervals still open would make three overlapping
	# legs. At least two of those must be nonadjacent in the path.
	# One earlier interval is allowed only if it is a neighbor.
	overlap = |segments, vertical| {
		var $intervals = []
		for i in 0..<segments.len() {
			s = segments.get(i) ?? crash "missing path segment"
			if (s.a.x == s.b.x) == vertical and s.a != s.b {
				lo = if vertical {
					s.a.y.min(s.b.y)
				} else {
					s.a.x.min(s.b.x)
				}
				hi = if vertical {
					s.a.y.max(s.b.y)
				} else {
					s.a.x.max(s.b.x)
				}
				line = if vertical {
					s.a.x
				} else {
					s.a.y
				}
				$intervals = $intervals.append({ line, lo, hi, i })
			}
		}
		intervals = $intervals
		at = |i| intervals.get(i) ?? crash "missing interval"
		order = RouteSort.by(
			intervals.len(),
			|i, j| {
				a = at(i)
				b = at(j)
				a.line < b.line or (a.line == b.line and a.lo < b.lo)
			},
		)
		var $last = { line: 0.F64, hi: 0.F64, lo: 0.F64, i: 0.U64 }
		var $second = 0 - F64.highest
		for index in order {
			x = at(index)
			if $last.line != x.line or $last.hi <= x.lo or $last.hi == $last.lo {
				$last = x
				$second = 0 - F64.highest
			} else {
				if $second > x.lo or (x.i + 1 != $last.i and $last.i + 1 != x.i) {
					return True
				}
				$second = $last.hi.min(x.hi)
				if x.hi > $last.hi {
					$last = x
				}
			}
		}
		False
	}

	simple : List(Geom.Point) -> Bool
	simple = |points| {
		if points.len() < 4 {
			return True
		}
		axes = OrthogonalSweep.monotone_axes(points)
		if axes.x or axes.y {
			return True
		}
		segments = points.drop_last(1).map_with_index(|a, i| { route: 0.U64, a, b: points.get(i + 1) ?? crash "missing end" })
		!OrthogonalSweep.overlap(segments, False) and !OrthogonalSweep.overlap(segments, True)
			and OrthogonalSweep.sweep(segments, 0, segments.len()) == 0
	}
}

## The last leg stops on the first row. That contact is allowed.
## Extending the return across the first row creates a proper crossing.
expect {
	p = Geom.point
	loop = [p(0, 0), p(6, 0), p(6, 6), p(3, 6)]
	touch = loop.append(p(3, 0))
	cross = loop.append(p(3, -1))
	OrthogonalSweep.simple(touch) and OrthogonalSweep.simple(touch.rev())
		and !OrthogonalSweep.simple(cross) and !OrthogonalSweep.simple(cross.rev())
}

## Neighbors may retrace one another, but a third leg cannot share
## the same open interval with both. A zero-length leg adds no interval.
expect {
	p = Geom.point
	turn = [p(2, 0), p(9, 0), p(4, 0)]
	OrthogonalSweep.simple(turn.append(p(4, 0)))
		and !OrthogonalSweep.simple(turn.append(p(7, 0)))
		and !OrthogonalSweep.simple(turn.append(p(7, 0)).rev())
}
