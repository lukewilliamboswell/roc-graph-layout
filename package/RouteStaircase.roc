import Geom

## A staircase has alternating horizontal and vertical legs. Each
## coordinate runs in one direction. Joining two parallel legs can
## only extend the neighboring legs, so the path stays simple.
RouteStaircase :: {}.{
	eligible : List(Geom.Point) -> Bool
	eligible = |points| {
		first = points.first() ?? return False
		last = points.last() ?? return False
		var $prior = first
		var $horizontal = False
		for i in 1..<points.len() {
			p = points.get(i) ?? crash "missing point"
			horizontal = $prior.y == p.y
			if (p.x == $prior.x) == horizontal or (i > 1 and horizontal == $horizontal) {
				return False
			}
			if horizontal {
				if (p.x > $prior.x) != (last.x > first.x) {
					return False
				}
			} else if (p.y > $prior.y) != (last.y > first.y) {
				return False
			}
			$prior = p
			$horizontal = horizontal
		}
		True
	}

	# Scan a prefix and a suffix separated by the space freed by
	# previous edits. Try the later leg first, as in the general
	# scan. Each shortcut consumes two bends. Only windows of five
	# points touching the edit can change their answer.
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
						$path = $path.set(i + 2, p0) ?? []
						$path = $path.set(i + 3, corner) ?? []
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
						$path = $path.set(i + 2, corner) ?? []
						$changed = True
					}
				}
			}
			if $changed {
				$right = $right + 2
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
