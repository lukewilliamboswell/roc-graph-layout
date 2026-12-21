import Geom
import OrthogonalSweep

## Shorten alternating orthogonal paths whose forward runs can
## only grow. No shortcut can cross a distant part of such a path.
RouteStaircase :: {}.{
	eligible : List(Geom.Point) -> Bool
	eligible = |points| {
		if points.len() < 5 {
			return False
		}
		axes = OrthogonalSweep.monotone_axes(points)
		if axes.x and axes.y {
			return True
		}
		# With both terminals on the forward axis, combining
		# consecutive runs preserves their direction and leaves
		# the transverse steps on strictly ordered lines.
		first = points.get(0) ?? crash "missing first point"
		next = points.get(1) ?? crash "missing first run"
		points.len() % 2 == 0 and (if (first.y == next.y) axes.x else axes.y)
	}

	# Prefer moving the later leg. Either move reads five points.
	# An absent neighbor means an endpoint or a split in that run.
	choose = |a, b, c, d, before, after, clear| {
		horizontal = a.y == b.y
		match after {
			Some(e) => {
				corner = if horizontal {
					Geom.point(d.x, b.y)
				} else {
					Geom.point(b.x, d.y)
				}
				if clear(a, corner, e) {
					return Later(corner, e)
				}
			}
			None => {}
		}
		match before {
			Some(e) => {
				corner = if horizontal {
					Geom.point(a.x, c.y)
				} else {
					Geom.point(c.x, a.y)
				}
				if clear(e, corner, d) {
					return Earlier(corner, e)
				}
			}
			None => {}
		}
		Skip
	}

	# Scan a prefix and a suffix separated by the space freed by
	# previous edits. Try the later leg first, as in the general
	# scan. Each shortcut consumes at least two bends. Switch to linked
	# windows only when a split can invalidate a distant window.
	reduce : List(Geom.Point), F64, (Geom.Point, Geom.Point, Geom.Point -> Bool) -> List(Geom.Point)
	reduce = |points, limit, clear| {
		n = points.len()
		var $path = points
		var $left = 0.U64
		var $right = 0.U64
		while $right + 3 < n {
			i = $right
			a = $path.get(i) ?? crash "missing start"
			b = $path.get(i + 1) ?? crash "missing jog"
			c = $path.get(i + 2) ?? crash "missing jog"
			d = $path.get(i + 3) ?? crash "missing end"
			var $changed = False
			if (c.x - b.x).abs() + (c.y - b.y).abs() < limit {
				before = if ($left == 0) None else Some($path.get($left - 1) ?? crash "predecessor")
				after = if (i + 4 == n) None else Some($path.get(i + 4) ?? crash "successor")
				match RouteStaircase.choose(a, b, c, d, before, after, clear) {
					Skip => {}
					Later(corner, end) => {
						if corner == a {
							return RouteStaircase.linked(RouteStaircase.compact($path, $left, $right), limit, clear)
						} else if corner == end {
							$path = $path.set(i + 4, a) ?? []
							$right = $right + 4
						} else {
							$path = $path.set(i + 2, a) ?? []
							$path = $path.set(i + 3, corner) ?? []
							$right = $right + 2
						}
						$changed = True
					}
					Earlier(corner, start) => {
						if corner == d {
							return RouteStaircase.linked(RouteStaircase.compact($path, $left, $right), limit, clear)
						} else if corner == start {
							$left = $left - 1
							$right = $right + 3
						} else {
							$path = $path.set(i + 2, corner) ?? []
							$right = $right + 2
						}
						$changed = True
					}
				}
			}
			if $changed {
				for _ in 0..<$left.min(4) {
					$left = $left - 1
					$right = $right - 1
					p = $path.get($left) ?? crash "missing prefix"
					$path = $path.set($right, p) ?? []
				}
			} else {
				if $left != $right {
					$path = $path.set($left, a) ?? []
				}
				$left = $left + 1
				$right = $right + 1
			}
		}
		RouteStaircase.compact($path, $left, $right)
	}

	compact = |path, left, right| if (left == right) path else path.take_first(left).concat(path.drop_first(right))

	linked_choice = |path, i, a, old, limit, clear| {
		b = path.get(a.next) ?? return Skip
		c = path.get(b.next) ?? return Skip
		d = path.get(c.next) ?? return Skip
		jog = (c.p.x - b.p.x).abs() + (c.p.y - b.p.y).abs()
		if jog >= limit or old == a.next {
			return Skip
		}
		before = if (a.prev == path.len() or old == i) None else Some((path.get(a.prev) ?? crash "predecessor").p)
		after = if (d.next == path.len() or old == b.next) None else Some((path.get(d.next) ?? crash "successor").p)
		match RouteStaircase.choose(a.p, b.p, c.p, d.p, before, after, clear) {
			Skip => Skip
			Later(corner, _) => Edit(i, d.next, corner, True)
			Earlier(corner, _) => Edit(a.prev, c.next, corner, False)
		}
	}

	# Keep surviving bends in source order. A second chain visits
	# only windows still to check, in the same order as a full scan.
	# An edit removes at least two points and queues at most six
	# local starts and three around the previous split. The total
	# number of window checks stays linear even when two peaks
	# take turns cancelling steps from the inside out.
	linked : List(Geom.Point), F64, (Geom.Point, Geom.Point, Geom.Point -> Bool) -> List(Geom.Point)
	linked = |points, limit, clear| {
		n = points.len()
		var $mark = points.first() ?? crash "missing start"
		var $path = points.map_with_index(|p, i| { p, prev: if (i == 0) n else i - 1, next: i + 1, todo: i + 1 })
		var $head = 0.U64
		var $split = n
		var $len = n
		while $head < n {
			i = $head
			a = $path.get(i) ?? crash "start"
			$head = a.todo
			old = $split
			match RouteStaircase.linked_choice($path, i, a, old, limit, clear) {
				Skip => {}
				Edit(left, right, corner, later) => {
					start = $path.get(left) ?? crash "first"
					finish = $path.get(right) ?? crash "last"
					# When two opposite steps cancel, three runs join. A
					# reversal onto the step before the jog leaves a redundant
					# point until the next edit. Preserve its exact coordinates.
					at_start = corner == start.p
					at_end = corner == finish.p
					lo = if (at_start) start.prev else left
					hi = if (at_end) finish.next else right
					$split = n
					if (later and at_start) or (!later and at_end) {
						$split = lo
						$mark = if (later) start.p else finish.p
					}
					# Replace all pending starts through hi in one pass.
					# Since i was first, all remaining starts follow it.
					while $head <= hi and $head < n {
						next = $path.get($head) ?? crash "pending"
						$head = next.todo
					}
					l = $path.get(lo) ?? crash "left"
					r = $path.get(hi) ?? crash "right"
					if at_start or at_end {
						$len = $len - 4
						$path = $path.set(lo, { ..l, next: hi }) ?? []
						$path = $path.set(hi, { ..r, prev: lo }) ?? []
					} else {
						$len = $len - 2
						$path = $path.set(l.next, { prev: lo, p: corner, next: hi, todo: hi }) ?? []
						$path = $path.set(hi, { ..r, prev: l.next }) ?? []
					}
					# A window reads its predecessor and four successors.
					# Recheck starts from three places before the left
					# endpoint through the right endpoint, inclusive.
					var $first = lo
					for _ in 0..<3 {
						v = $path.get($first) ?? crash "prefix"
						if v.prev == n {
							break
						}
						$first = v.prev
					}
					var $k = hi
					while True {
						v = $path.get($k) ?? crash "window"
						$path = $path.set($k, { ..v, todo: $head }) ?? []
						$head = $k
						if $k == $first {
							break
						}
						$k = v.prev
					}
					# Dropping a previous split can unblock only the three
					# windows starting there or one or two places earlier.
					# A split farther ahead is still queued from its creation.
					if old < lo {
						$k = old
						for _ in 0..<3 {
							v = $path.get($k) ?? break
							if $k < $head {
								$path = $path.set($k, { ..v, todo: $head }) ?? []
								$head = $k
							}
							$k = v.prev
						}
					}
				}
			}
		}
		var $out = List.with_capacity($len + 1)
		var $i = 0.U64
		while $i < n {
			v = $path.get($i) ?? crash "bend"
			$out = $out.append(v.p)
			if $i == $split {
				$out = $out.append($mark)
			}
			$i = v.next
		}
		$out
	}
}

## Cancelling steps join three forward runs. Either choice of
## corner must preserve the two endpoints, even for short stems.
expect {
	p = Geom.point
	steps = [p(0, 0), p(8, 0), p(8, 4), p(26, 4), p(26, 0), p(34, 0)]
	direct = [p(0, 0), p(34, 0)]
	RouteStaircase.eligible(steps)
		and RouteStaircase.reduce(steps, 18, |_, turn, end| turn == end) == direct
		and RouteStaircase.reduce(steps, 18, |start, turn, _| start == turn) == direct
}

## A zigzag can cancel two opposite steps across a short run.
## A transverse terminal still needs a separate escape check.
expect {
	p = Geom.point
	RouteStaircase.eligible([p(0, 0), p(30, 0), p(30, 20), p(34, 20), p(34, 0), p(64, 0)])
		and !RouteStaircase.eligible([p(0, 0), p(30, 0), p(30, 4), p(60, 4), p(60, 0)])
}

## Each peak cancels its inner pair first. Removing the second
## pair releases the first peak's split and makes it eligible
## again. Only the last split stays in the result.
expect {
	p = Geom.point
	peak = |x| [p(x, 0), p(x, 16), p(x + 1, 16), p(x + 1, 32), p(x + 2, 32), p(x + 2, 16), p(x + 3, 16), p(x + 3, 0)]
	points = [p(0, 0)].concat(peak(16)).concat(peak(35)).append(p(54, 0))
	RouteStaircase.reduce(points, 8, |a, b, c| a == b or b == c) == [p(0, 0), p(35, 0), p(54, 0)]
}
