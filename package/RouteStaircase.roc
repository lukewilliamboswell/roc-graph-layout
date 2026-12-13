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
		# A complete reversal onto the preceding step leaves a
		# redundant point on a straight run until the next edit.
		# Keep that split in logical path coordinates, outside the gap.
		var $split = n
		var $mark = points.first() ?? crash "missing start"
		while $right + 3 < n {
			i = $right
			p0 = $path.get(i) ?? crash "missing start"
			p1 = $path.get(i + 1) ?? crash "missing jog"
			p2 = $path.get(i + 2) ?? crash "missing jog"
			p3 = $path.get(i + 3) ?? crash "missing end"
			jog = (p2.x - p1.x).abs() + (p2.y - p1.y).abs()
			var $changed = False
			# Neither half of a split run can be the jog. Moving
			# just one half sideways would make a diagonal.
			old = $split
			if jog < limit and old != $left + 1 {
				horizontal = p0.y == p1.y
				if i + 4 < n and old != $left + 2 {
					p4 = $path.get(i + 4) ?? crash "missing successor"
					corner = if horizontal {
						Geom.point(p3.x, p1.y)
					} else {
						Geom.point(p1.x, p3.y)
					}
					if clear(p0, corner, p4) {
						$split = n
						if corner == p0 {
							$split = $left - 1
							$mark = p0
							$right = $right + 4
						} else if corner == p4 {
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
				if !$changed and $left > 0 and old != $left {
					before = $path.get($left - 1) ?? crash "missing predecessor"
					corner = if horizontal {
						Geom.point(p0.x, p2.y)
					} else {
						Geom.point(p2.x, p0.y)
					}
					if clear(before, corner, p3) {
						$split = n
						if corner == p3 {
							$split = $left - 1
							$mark = p3
							$right = $right + 4
						} else if corner == before {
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
				# The previous split disappears on simplification.
				resume = $left.min(old)
				for _ in 0..<($left - resume + resume.min(4)) {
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
		result = $path.take_first($left).concat($path.drop_first($right))
		if $split == n {
			result
		} else {
			result.take_first($split + 1).append($mark).concat(result.drop_first($split + 1))
		}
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
