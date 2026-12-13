import Geom
import OrthogonalSweep

## Shorten alternating orthogonal paths whose forward runs can
## only grow. No shortcut can cross a distant part of such a path.
RouteStaircase :: {}.{
	eligible : List(Geom.Point), F64 -> Bool
	eligible = |points, limit| {
		if points.len() < 5 {
			return False
		}
		axes = OrthogonalSweep.monotone_axes(points)
		if axes.x and axes.y {
			return True
		}
		# A zigzag may reverse on the transverse axis. Both
		# terminals must face along the forward axis, and no
		# interior forward run may itself qualify as a short jog.
		# Merging runs preserves these conditions.
		if (!axes.x and !axes.y) or points.len() % 2 != 0 {
			return False
		}
		at = |i| points.get(i) ?? crash "missing run"
		if (at(0).y == at(1).y) != axes.x {
			return False
		}
		for run in 1..<(points.len() // 2 - 1) {
			a = at(2 * run)
			b = at(2 * run + 1)
			if (b.x - a.x).abs() + (b.y - a.y).abs() < limit {
				return False
			}
		}
		True
	}

	# Scan a prefix and a suffix separated by the space freed by
	# previous edits. Try the later leg first, as in the general
	# scan. Each shortcut consumes at least two bends. Only windows
	# of five points touching the edit can change their answer.
	reduce : List(Geom.Point), F64, (Geom.Point, Geom.Point, Geom.Point -> Bool) -> List(Geom.Point)
	reduce = |points, limit, clear| {
		n = points.len()
		var $path = points
		var $left = 0.U64
		var $right = 0.U64
		while $right + 3 < n {
			i = $right
			p0 = $path.get(i) ?? crash "missing start"
			p1 = $path.get(i + 1) ?? crash "missing jog"
			p2 = $path.get(i + 2) ?? crash "missing jog"
			p3 = $path.get(i + 3) ?? crash "missing end"
			jog = (p2.x - p1.x).abs() + (p2.y - p1.y).abs()
			var $changed = False
			if jog < limit {
				horizontal = p0.y == p1.y
				if i + 4 < n {
					p4 = $path.get(i + 4) ?? crash "missing successor"
					corner = if horizontal {
						Geom.point(p3.x, p1.y)
					} else {
						Geom.point(p1.x, p3.y)
					}
					if clear(p0, corner, p4) {
						if corner == p4 {
							# Opposite steps cancel. The next forward
							# run joins this one, removing two more bends.
							$path = $path.set(i + 4, p0) ?? []
							$right = $right + 4
						} else {
							$path = $path.set(i + 2, p0) ?? []
							$path = $path.set(i + 3, corner) ?? []
							$right = $right + 2
						}
						$changed = True
					}
				}
				if !$changed and $left > 0 {
					before = $path.get($left - 1) ?? crash "missing predecessor"
					corner = if horizontal {
						Geom.point(p0.x, p2.y)
					} else {
						Geom.point(p2.x, p0.y)
					}
					if clear(before, corner, p3) {
						if corner == before {
							# Join the preceding run to p3. Its end
							# is the last point of the prefix.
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
					$path = $path.set($left, p0) ?? []
				}
				$left = $left + 1
				$right = $right + 1
			}
		}
		if $left == $right {
			return $path
		}
		$path.take_first($left).concat($path.drop_first($right))
	}
}

## Cancelling steps join three forward runs. Either choice of
## corner must preserve the two endpoints, even for short stems.
expect {
	p = Geom.point
	steps = [p(0, 0), p(8, 0), p(8, 4), p(26, 4), p(26, 0), p(34, 0)]
	direct = [p(0, 0), p(34, 0)]
	RouteStaircase.eligible(steps, 18)
		and RouteStaircase.reduce(steps, 18, |_, turn, end| turn == end) == direct
		and RouteStaircase.reduce(steps, 18, |start, turn, _| start == turn) == direct
}

## A short forward run lets the scan move one of the two
## opposite legs onto the other. That requires the general scan.
expect {
	p = Geom.point
	!RouteStaircase.eligible([p(0, 0), p(30, 0), p(30, 20), p(34, 20), p(34, 0), p(64, 0)], 18)
		and !RouteStaircase.eligible([p(0, 0), p(30, 0), p(30, 4), p(60, 4), p(60, 0)], 18)
}
