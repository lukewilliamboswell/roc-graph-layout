import RouteSort
import Geom

## Internal Barnes-Hut far-field aggregation for force layouts.
##
## Pairwise repulsion is O(n^2) per iteration. A region quadtree over the
## point positions lets distant clusters act as single point masses, with an
## opening angle controlling how much detail to retain. For well-spread
## points and a fixed positive angle, a full pass typically costs
## O(n log n) plus O(m) for the springs.
##
## Cells live in a flat list. Each split appends its children together,
## so a single index locates them all. A leaf has no children.
##
## Invariants used by the traversal:
##
## - Cell 0 is the root. Its square covers every inserted point.
## - Consecutive children are north-west, north-east, south-west,
##   south-east. For a single row or column we omit the two quadrants
##   outside that line, preserving the order of additions.
## - `mass` is the number of points inside the cell's square and
##   `(com_x, com_y)` is their center of mass — exact for a mass-1 leaf,
##   the running mean otherwise.
## - Points are inserted in caller index order, and every structural choice
##   (quadrant selection, child creation order) is a pure function of the
##   input, so identical input builds an identical tree, bit for bit.
## - Splitting stops at a hard depth cap: points that would split deeper
##   (coincident or nearly so) accumulate in one leaf as aggregated mass,
##   so insertion always terminates.
Quadtree :: {}.{

	## Sentinel for an unsplit leaf.
	no_index : U64
	no_index = U64.highest

	## Hard bound on tree depth. Two points only fail to separate above
	## this depth when they are within 2^-47 of the bounding side apart —
	## effectively coincident — and then they share one aggregated leaf
	## instead of splitting forever.
	depth_cap : U64
	depth_cap = 48

	## One quadtree cell over the square centered at `(center_x, center_y)`
	## with half side length `half`. `mass` counts contained points (as F64,
	## since it scales force contributions), `(com_x, com_y)` is their
	## center of mass and `first_child` locates the children of an
	## internal node.
	Cell : {
		center_x : F64,
		center_y : F64,
		half : F64,
		mass : F64,
		com_x : F64,
		com_y : F64,
		first_child : U64,
	}

	## A built quadtree: the flat cell store. Empty input builds an empty
	## cell list; otherwise cell 0 is the root. An axis-aligned line
	## needs only two children per split. Store columns with axes
	## swapped so north precedes south just as west precedes east.
	Tree : {
		cells : List(Cell),
		line : [Row, Column, Plane],
		spacing : [Uniform(F64), General],
	}

	## A cell containing no points, covering the given square.
	empty_cell : { x : F64, y : F64 }, F64 -> Cell
	empty_cell = |center, half| {
		center_x: center.x,
		center_y: center.y,
		half,
		mass: 0,
		com_x: 0,
		com_y: 0,
		first_child: Quadtree.no_index,
	}

	## Which quadrant of `cell` the point falls in. Boundary points (exactly
	## on a center line) go east/south — a fixed, deterministic convention.
	quadrant_of : Cell, { x : F64, y : F64 } -> U64
	quadrant_of = |cell, { x, y }| {
		qx = if x >= cell.center_x {
			1
		} else {
			0
		}
		qy = if y >= cell.center_y {
			2
		} else {
			0
		}
		qx + qy
	}

	## The empty child cell for quadrant `q` of `cell`: half the side,
	## centered in that quarter of the parent square.
	child_cell : Cell, U64 -> Cell
	child_cell = |cell, q| {
		h = cell.half / 2
		cx = if q == 1 or q == 3 {
			cell.center_x + h
		} else {
			cell.center_x - h
		}
		cy = if q >= 2 {
			cell.center_y + h
		} else {
			cell.center_y - h
		}
		Quadtree.empty_cell({ x: cx, y: cy }, h)
	}

	## Fold one more point into a cell's aggregate mass and center of mass.
	absorb : Cell, { x : F64, y : F64 } -> Cell
	absorb = |cell, { x, y }| {
		new_mass = cell.mass + 1
		{
			..cell,
			mass: new_mass,
			com_x: (cell.com_x * cell.mass + x) / new_mass,
			com_y: (cell.com_y * cell.mass + y) / new_mass,
		}
	}

	## Descend to a leaf, folding the point into each ancestor on
	## the way down. Above the depth cap, all residents of an unsplit
	## leaf coincide exactly with its center of mass. On an increasing
	## line, next_x bounds the remaining coordinates from below. Negative
	## infinity leaves every cell available for future insertions.
	insert : List(Cell), { x : F64, y : F64, depth_limit : U64, count : U64, next_x : F64, line : [Row, Column, Plane] } -> List(Cell)
	insert = |store, { x, y, depth_limit, count, line, next_x }| {
		width = if (line == Plane) 4.U64 else 2
		child_index = |c, px, py| match line {
			Row | Column => if (px >= c.center_x) 1.U64 else 0
			Plane => Quadtree.quadrant_of(c, { x: px, y: py })
		}
		var $cells = store
		var $idx = 0.U64
		var $depth = 0.U64
		var $upper = F64.infinity
		while True {
			cell = $cells.get($idx) ?? crash "missing quadtree cell"
			if cell.mass == 0 {
				return $cells.set($idx, { ..cell, mass: 1, com_x: x, com_y: y }) ?? []
			}
			updated = Quadtree.absorb(cell, { x, y })
			if $depth == depth_limit {
				return $cells.set($idx, updated) ?? []
			}
			base = if cell.first_child == Quadtree.no_index {
				# Repeated positions would create a chain of cells with
				# identical aggregates and one occupied child. The parent
				# already adds this contribution in quadrant order. Keep
				# one leaf until another position arrives or the running
				# mean rounds away from the exact position.
				if $depth > 0 and cell.com_x == x and cell.com_y == y and updated.com_x == x and updated.com_y == y {
					return $cells.set($idx, updated) ?? []
				}
				index = $cells.len()
				# Estimate storage once after the first n/16 splits. A
				# row usually splits once per distinct point, with two
				# slots per split. Uniform scatter fills more children.
				# When few points split, retain the usual list growth.
				if count >= 1024 and index == 1 + (count // 16) * width {
					seen = ($cells.first() ?? crash "missing root").mass
					if seen <= count.to_f64() / 8 {
						per_point = if line != Plane {
							if (seen <= (count // 16).to_f64() * 1.5) 2.U64 else 1
						} else 3
						$cells = $cells.reserve(per_point * count - index)
					}
				}
				resident = child_index(cell, cell.com_x, cell.com_y)
				offset = if (line != Plane and y >= cell.center_y) 2.U64 else 0
				# On an increasing line the first future point bounds all
				# remaining ones. Once they lie beyond this cell, remove
				# splits that would have just one occupied child. Those
				# splits have identical sums, and the narrowest width
				# decides when to use their common aggregate.
				if line != Plane and $depth > 0 and next_x >= $upper and resident == child_index(cell, x, y) {
					var $split = cell
					while (cell.com_x >= $split.center_x) == (x >= $split.center_x) {
						q = Quadtree.quadrant_of($split, { x, y })
						$split = Quadtree.child_cell($split, q)
						$depth = $depth + 1
						if $depth == depth_limit {
							return $cells.set($idx, updated) ?? []
						}
					}
					$cells = $cells.set($idx, { ..updated, half: $split.half, center_x: $split.center_x, center_y: $split.center_y, first_child: index }) ?? []
					side = if (y >= $split.center_y) 2.U64 else 0
					for q in 0..<2 {
						child = Quadtree.child_cell($split, side + q)
						$cells = $cells.append(
							if (q == 1) == (x >= $split.center_x) {
								{ ..child, mass: 1, com_x: x, com_y: y }
							} else {
								{ ..child, mass: cell.mass, com_x: cell.com_x, com_y: cell.com_y }
							},
						)
					}
					return $cells
				}
				for q in 0..<width {
					child = Quadtree.child_cell(cell, offset + q)
					$cells = $cells.append(
						if q == resident {
							{ ..child, mass: cell.mass, com_x: cell.com_x, com_y: cell.com_y }
						} else {
							child
						},
					)
				}
				index
			} else {
				cell.first_child
			}
			# Every visited index is the root or a child already appended.
			$cells = $cells.set($idx, { ..updated, first_child: base }) ?? []
			# Every future point following this path must also take
			# this left branch. The latest such bound is sufficient.
			if x < cell.center_x {
				$upper = cell.center_x
			}
			$idx = base + child_index(cell, x, y)
			$depth = $depth + 1
		}
	}

	## Build a quadtree over the points, inserted in list order (part of
	## the determinism contract). The root square is the bounding square of
	## the points' extent; a zero-extent input (all points coincident, or a
	## single point) is padded to side length 1 so quadrants are well
	## defined. Empty input builds an empty tree.
	build : List({ x : F64, y : F64 }) -> Tree
	build = |points| Quadtree.build_tree(points, True)

	# A common coordinate can drift as mass accumulates. Check
	# every possible prefix length before omitting any quadrants.
	# If any prefix drifts, use the full tree to preserve that force.
	stable_mean : F64, U64 -> Bool
	stable_mean = |v, n| {
		if v == 0 {
			return True
		}
		for i in 1.U64..<n {
			if (v * i.to_f64() + v) / (i + 1).to_f64() != v {
				return False
			}
		}
		True
	}

	# A remote outlier can place thousands of distinct points in one
	# depth-limited leaf. If every root quadrant follows just one path
	# to that depth, each cell on the path has the same mass and running
	# mean. The root can use its immediate children for every angle.
	# Test the corners of each occupied box against the actual rounded
	# splits. A small diameter alone cannot rule out a split.
	single_path_quadrants : Cell, List({ x : F64, y : F64 }) -> Bool
	single_path_quadrants = |root, points| {
		huge = F64.highest
		empty = { lx: huge, ly: huge, hx: -huge, hy: -huge }
		var $boxes = List.repeat(empty, 4)
		# The width of a leaf is a quick rejection test only.
		width = root.half / ((1.U64).shl_wrap((Quadtree.depth_cap - 1).to_u8_wrap())).to_f64()
		for p in points {
			q = Quadtree.quadrant_of(root, p)
			box = $boxes.get(q) ?? crash "missing quadrant"
			next = { lx: box.lx.min(p.x), ly: box.ly.min(p.y), hx: box.hx.max(p.x), hy: box.hy.max(p.y) }
			if next.hx - next.lx > width or next.hy - next.ly > width {
				return False
			}
			# A quadrant is in 0..3.
			$boxes = $boxes.set(q, next) ?? []
		}
		for i in 0..<4 {
			b = $boxes.get(i) ?? crash "missing box"
			if b.lx < b.hx or b.ly < b.hy {
				var $cell = Quadtree.child_cell(root, i)
				for _ in 1..<Quadtree.depth_cap {
					q = Quadtree.quadrant_of($cell, { x: b.lx, y: b.ly })
					if q != Quadtree.quadrant_of($cell, { x: b.hx, y: b.hy }) {
						return False
					}
					$cell = Quadtree.child_cell($cell, q)
				}
			}
		}
		True
	}

	# A cell in a regularly spaced row or column receives a contiguous
	# run, even in reverse order. Its prefix means equal the midpoints
	# of the prefixes when all intermediate sums are exact.
	grid_step : List({ x : F64, y : F64 }), Cell, [Row, Column, Plane] -> [Regular(F64), UseInsertion]
	grid_step = |points, root, line| {
		count = points.len()
		project = |p| if (line == Row) p.x else p.y
		first = project(points.first() ?? crash "missing first point")
		last = project(points.last() ?? crash "missing last point")
		size = count.to_f64()
		stride = (last - first) / (size - 1)
		step = stride.abs()
		if !(step > 0 and step.is_finite()) {
			return UseInsertion
		}
		# On a common binary grid, require every possible prefix sum
		# to fit within 52 bits. This leaves a bit for half-grid means.
		# Sequential updates then recover the exact sum and midpoint.
		bound = first.abs().max(last.abs()) * size
		integer : F64 -> Bool
		integer = |x| x.to_i64_wrap().to_f64() == x
		limit = 4503599627370496.F64
		if !(bound < limit) {
			return UseInsertion
		}
		var $scale = 1.F64
		while !(integer(first * $scale) and integer(step * $scale)) {
			$scale = $scale * 2
			if $scale > limit or bound * $scale >= limit {
				return UseInsertion
			}
		}
		for i in 0..<count {
			point = points.get(i) ?? crash "missing line point"
			fixed = if (line == Row) point.y else point.x
			if fixed.to_bits() != root.center_y.to_bits() or project(point).to_bits() != (first + stride * i.to_f64()).to_bits() {
				return UseInsertion
			}
		}
		Regular(step)
	}

	# Split once per cell instead of walking from the root for every
	# insertion. On the scaled grid n*(n-1)/2 < 2^52, so the balanced
	# splits reach single points well before the depth limit of 48.
	regular_line : Cell, { count : U64, step : F64 } -> List(Cell)
	regular_line = |root, { count, step }| {
		size = count.to_f64()
		# Both children of every split are occupied. Each of the
		# count - 1 internal cells contributes exactly two slots.
		var $cells = List.with_capacity(2 * count - 1).append({ ..root, mass: size, com_x: root.center_x, com_y: root.center_y })
		var $index = 0.U64
		while $index < $cells.len() {
			cell = $cells.get($index) ?? crash "missing line cell"
			if cell.mass > 1 {
				leftmost = cell.com_x - (cell.mass - 1) * step / 2
				middle = (cell.mass / 2).to_u64_wrap().to_f64()
				# Use the actual rounded split, including ties going
				# right. Fall back if it does not bracket the boundary.
				left_count = if (leftmost + middle * step < cell.center_x) middle + 1 else middle
				right_count = cell.mass - left_count
				right_start = leftmost + left_count * step
				if left_count < 1 or right_count < 1 or left_count > right_count + 1 or right_start - step >= cell.center_x or right_start < cell.center_x {
					return []
				}
				side = if (root.center_y >= cell.center_y) 2.U64 else 0
				left = Quadtree.child_cell(cell, side)
				right = Quadtree.child_cell(cell, side + 1)
				$cells = $cells.set($index, { ..cell, first_child: $cells.len() }) ?? []
				$cells = $cells.append({ ..left, mass: left_count, com_x: cell.com_x - right_count * step / 2, com_y: root.center_y })
				$cells = $cells.append({ ..right, mass: right_count, com_x: cell.com_x + left_count * step / 2, com_y: root.center_y })
			}
			$index = $index + 1
		}
		$cells
	}

	build_tree : List({ x : F64, y : F64 }), Bool -> Tree
	build_tree = |points, compress| {
		if points.is_empty() {
			{ cells: [], line: Plane, spacing: General }
		} else {
			first = points.get(0) ?? { x: 0, y: 0 }
			seed = { min_x: first.x, max_x: first.x, min_y: first.y, max_y: first.y }
			bounds = points.fold(
				seed,
				|acc, p| {
					min_x: acc.min_x.min(p.x),
					max_x: acc.max_x.max(p.x),
					min_y: acc.min_y.min(p.y),
					max_y: acc.max_y.max(p.y),
				},
			)
			extent = (bounds.max_x - bounds.min_x).max(bounds.max_y - bounds.min_y)
			side = if extent > 0 {
				extent
			} else {
				1
			}
			root = Quadtree.empty_cell(
				{ x: (bounds.min_x + bounds.max_x) / 2, y: (bounds.min_y + bounds.max_y) / 2 },
				side / 2,
			)
			# For identical positions every deeper split repeats the same
			# mass and center. Keep the first split to preserve the order
			# of additions, including the sign of zero.
			depth_limit = if extent == 0 or (compress and points.len() >= 64 and root.half.is_finite() and Quadtree.single_path_quadrants(root, points)) {
				1
			} else {
				Quadtree.depth_cap
			}
			count = points.len()
			line = if compress and extent > 0 and bounds.min_y == bounds.max_y and Quadtree.stable_mean(first.y, count) {
				Row
			} else if compress and extent > 0 and bounds.min_x == bounds.max_x and Quadtree.stable_mean(first.x, count) {
				Column
			} else Plane
			line_root = if (line == Column) { ..root, center_x: root.center_y, center_y: root.center_x } else root
			check_line = line != Plane and count >= 64 and extent.is_finite()
			if check_line and depth_limit == Quadtree.depth_cap {
				match Quadtree.grid_step(points, line_root, line) {
					Regular(step) => {
						regular = Quadtree.regular_line(line_root, { count, step })
						if !regular.is_empty() {
							return { cells: regular, line, spacing: Uniform(step) }
						}
					}
					UseInsertion => {}
				}
			}
			ordered = if check_line {
				var $prev = -F64.infinity
				var $ok = True
				for p in points {
					v = if (line == Column) p.y else p.x
					if v < $prev {
						$ok = False
						break
					}
					$prev = v
				}
				$ok
			} else False
			cells = points.fold_with_index(
				[line_root],
				|acc, p, i| {
					point = if (line == Column) { x: p.y, y: p.x } else p
					next_x = if ordered {
						match points.get(i + 1) {
							Ok(np) => if (line == Column) np.y else np.x
							Err(_) => F64.infinity
						}
					} else -F64.infinity
					Quadtree.insert(acc, { x: point.x, y: point.y, depth_limit, count, line, next_x })
				},
			)
			{ cells, line, spacing: General }
		}
	}

	## Repeated positions share a leaf. A shared leaf can also contain
	## distinct positions at the depth limit, so the caller must check
	## coordinates before reusing a result. With at most one split the
	## query already takes constant work.
	can_group_queries : Tree -> Bool
	can_group_queries = |tree|
		tree.cells.len() > (if (tree.line == Plane) 5 else 3) and tree.cells.any(|c| c.first_child == Quadtree.no_index and c.mass > 1)

	# The larger component, when nonzero and finite, divides by
	# itself exactly in Geom.hypot. Only the smaller one needs a divide.
	distance : F64, F64 -> F64
	distance = |dx, dy| {
		ax = dx.abs()
		ay = dy.abs()
		major = ax.max(ay)
		if major == 0 {
			return 0
		}
		minor = ax.min(ay)
		ratio = minor / major
		value = major * (1 + ratio * ratio).sqrt()
		# A length cannot be negative. This ordered comparison also
		# saturates infinity and NaN when coordinate differences overflow.
		if (value < F64.highest) value else F64.highest
	}

	# The opening test is side / distance < theta. A coincident
	# internal cell must always open, even when theta is large.
	use_mass : Cell, F64, F64 -> Bool
	use_mass = |cell, dist, theta|
		cell.first_child == Quadtree.no_index or (dist > 0 and cell.half * 2 < theta * dist)

	# Visit siblings in quadrant order. Recurse only when a cell
	# opens. Each group has its own sum starting at positive zero,
	# preserving the grouping of floating-point additions. Recursion
	# cannot go deeper than the tree's depth cap.
	children_force : { cells : List(Cell), query : { x : F64, y : F64 }, theta : F64, width : U64 }, U64 -> { x : F64, y : F64 }
	children_force = |ctx, start| {
		{ cells, query, theta, width } = ctx
		var $x = 0.F64
		var $y = 0.F64
		for i in 0..<4 {
			if i >= width {
				break
			}
			cell = cells.get(start + i) ?? crash "missing quadtree cell"
			if cell.mass > 0 {
				dx = query.x - cell.com_x
				dy = query.y - cell.com_y
				dist = Quadtree.distance(dx, dy)
				if Quadtree.use_mass(cell, dist, theta) {
					if dist > 0 {
						scale = cell.mass / (dist * dist)
						$x = $x + dx * scale
						$y = $y + dy * scale
					}
				} else {
					sub = Quadtree.children_force(ctx, cell.first_child)
					$x = $x + sub.x
					$y = $y + sub.y
				}
			}
		}
		{ x: $x, y: $y }
	}

	# At an opening angle of zero, internal cells never contribute
	# directly. Descend before computing any distances. Keep a fresh
	# sum at every split so leaves still add in the same groups.
	exact_children : { cells : List(Cell), query : { x : F64, y : F64 } }, U64 -> { x : F64, y : F64 }
	exact_children = |ctx, start| {
		var $x = 0.F64
		var $y = 0.F64
		for i in 0..<4 {
			cell = ctx.cells.get(start + i) ?? crash "missing quadtree cell"
			if cell.first_child != Quadtree.no_index {
				sub = Quadtree.exact_children(ctx, cell.first_child)
				$x = $x + sub.x
				$y = $y + sub.y
			} else if cell.mass > 0 {
				dx = ctx.query.x - cell.com_x
				dy = ctx.query.y - cell.com_y
				dist = Quadtree.distance(dx, dy)
				if dist > 0 {
					scale = cell.mass / (dist * dist)
					$x = $x + dx * scale
					$y = $y + dy * scale
				}
			}
		}
		{ x: $x, y: $y }
	}

	# The rounded sum alone can hide a small displacement. FastTwoSum
	# recovers the exact residual by subtracting the larger operand.
	reflected : F64, F64, F64 -> Bool
	reflected = |a, b, sum| a + b == sum and (if (a.abs() >= b.abs()) sum - a == b else sum - b == a)

	# A line has only two children per split. Pair each left child
	# with the opposite right child, down to the same depth cap as
	# line_force. Equal widths and reflected centers give both queries
	# the same opening decision. Ignore the centers of empty cells.
	mirrored_cells : List(Cell), U64, U64, F64 -> Bool
	mirrored_cells = |cells, i, j, sum| {
		a = cells.get(i) ?? crash "missing left cell"
		b = cells.get(j) ?? crash "missing right cell"
		if a.mass != b.mass or a.half != b.half {
			return False
		}
		if a.mass == 0 {
			return True
		}
		if !Quadtree.reflected(a.com_x, b.com_x, sum) {
			return False
		}
		left = a.first_child
		right = b.first_child
		if left == Quadtree.no_index or right == Quadtree.no_index {
			return left == right
		}
		Quadtree.mirrored_cells(cells, left, right + 1, sum) and Quadtree.mirrored_cells(cells, left + 1, right, sum)
	}

	# Symmetric points alone do not suffice. The running means can
	# round differently and ties at a split always go to the right.
	mirrored_line : List(Cell), Cell, U64, (U64 -> F64) -> Bool
	mirrored_line = |cells, root, n, value| {
		sum = 2 * root.com_x
		if n % 2 != 0 or !sum.is_finite() or root.first_child == Quadtree.no_index {
			return False
		}
		for i in 0..<(n // 2) {
			if !Quadtree.reflected(value(i), value(n - 1 - i), sum) {
				return False
			}
		}
		Quadtree.mirrored_cells(cells, root.first_child, root.first_child + 1, sum)
	}

	# On the line only x varies. As in children_force, keep each
	# pair's sum separate and start at positive zero.
	line_force : List(Cell), F64, F64, U64 -> { x : F64, y : F64 }
	line_force = |cells, query, theta, start| {
		var $x = 0.F64
		var $y = 0.F64
		for k in 0..<2 {
			cell = cells.get(start + k) ?? crash "missing cell"
			if cell.mass > 0 {
				delta = query - cell.com_x
				dist = delta.abs().min(F64.highest)
				if Quadtree.use_mass(cell, dist, theta) {
					if dist > 0 {
						scale = cell.mass / (dist * dist)
						$x = $x + delta * scale
						# At tiny separations scale can overflow. Keep
						# the zero product for the same nonfinite result.
						$y = $y + 0 * scale
					}
				} else {
					sub = Quadtree.line_force(cells, query, theta, cell.first_child)
					$x = $x + sub.x
					$y = $y + sub.y
				}
			}
		}
		{ x: $x, y: $y }
	}

	# Two queries on a row or column often open the same cells. Read
	# each shared cell once, switching to the single-query walk as soon
	# as only one query needs its children. Each force still adds its
	# own terms in child order, starting fresh at every split. Keep the
	# zero products because a tiny distance can overflow the scale.
	ForcePair : { ax : F64, ay : F64, bx : F64, by : F64 }

	line_pair : List(Cell), F64, F64, F64, U64 -> ForcePair
	line_pair = |cells, a, b, theta, start| {
		var $ax = 0.F64
		var $ay = 0.F64
		var $bx = 0.F64
		var $by = 0.F64
		for i in 0..<2 {
			cell = cells.get(start + i) ?? crash "missing quadtree cell"
			if cell.mass > 0 {
				da = a - cell.com_x
				db = b - cell.com_x
				ra = da.abs().min(F64.highest)
				rb = db.abs().min(F64.highest)
				take_a = Quadtree.use_mass(cell, ra, theta)
				take_b = Quadtree.use_mass(cell, rb, theta)
				if !take_a and !take_b {
					sub = Quadtree.line_pair(cells, a, b, theta, cell.first_child)
					$ax = $ax + sub.ax
					$ay = $ay + sub.ay
					$bx = $bx + sub.bx
					$by = $by + sub.by
				} else {
					if take_a {
						if ra > 0 {
							scale = cell.mass / (ra * ra)
							$ax = $ax + da * scale
							$ay = $ay + 0 * scale
						}
					} else {
						sub = Quadtree.line_force(cells, a, theta, cell.first_child)
						$ax = $ax + sub.x
						$ay = $ay + sub.y
					}
					if take_b {
						if rb > 0 {
							scale = cell.mass / (rb * rb)
							$bx = $bx + db * scale
							$by = $by + 0 * scale
						}
					} else {
						sub = Quadtree.line_force(cells, b, theta, cell.first_child)
						$bx = $bx + sub.x
						$by = $by + sub.y
					}
				}
			}
		}
		{ ax: $ax, ay: $ay, bx: $bx, by: $by }
	}

	# A complete binary tree over a uniform grid has one translated
	# subtree shape per level. Index its force by the displacement
	# from the center of mass in half steps. For every even mass,
	# those displacements are odd. The grid check makes all half steps
	# exact and keeps every nonzero squared distance finite and positive.
	# Store only positive displacements that open the cell. More distant
	# queries take its mass directly.
	complete_line : Tree,
	{
		positions : List(Geom.Point),
		step : F64,
		theta : F64,
	} -> List(Geom.Point)
	complete_line = |tree, { positions, step, theta }| {
		n = positions.len()
		half_step = step / 2
		var $previous = List.with_capacity(n)
		var $current = List.with_capacity(n)
		var $mass = 2.U64
		while $mass <= n {
			# The builder appends siblings in breadth-first order.
			cell = tree.cells.get(n // $mass - 1) ?? crash "missing level"
			h = $mass // 2
			children = $previous
			contribution = |units| {
				if units == 0 {
					return 0.F64
				}
				match children.get(units // 2) {
					Ok(value) => value
					Err(_) => {
						delta = units.to_f64() * half_step
						delta * (h.to_f64() / (delta * delta))
					}
				}
			}
			# With 2h consecutive points the farthest possible query
			# lies 2(n - h) - 1 half steps away. The two child centers
			# lie h half steps to either side of the parent center.
			for i in 0..<(n - h) {
				d = 2 * i + 1
				if Quadtree.use_mass(cell, d.to_f64() * half_step, theta) {
					break
				}
				left = contribution(d + h)
				right = if (d >= h) contribution(d - h) else 0 - contribution(h - d)
				$current = $current.append(left + right)
			}
			$previous = $current
			$current = children.drop_last(children.len())
			$mass = $mass * 2
		}
		# With theta <= 1 every inserted point opens the root.
		# Reflection preserves cancellation at positive zero.
		first = positions.first() ?? crash "missing first point"
		last = positions.last() ?? crash "missing last point"
		row = tree.line == Row
		ascending = if (row) first.x < last.x else first.y < last.y
		xy = |f| if (row) { x: f, y: 0.F64 } else { x: 0.F64, y: f }
		var $out = List.repeat({ x: 0.F64, y: 0.F64 }, n)
		for i in 0..<(n // 2) {
			value = $previous.get(i) ?? crash "missing root force"
			right = if (ascending) value else 0 - value
			# Write each pair of positions once, from the center out.
			$out = $out.set(n // 2 + i, xy(right)) ?? []
			$out = $out.set(n // 2 - 1 - i, xy(0 - right)) ?? []
		}
		$out
	}

	# On an exact grid the leaves have one translation-invariant force.
	# A split is determined by its two child shapes, with the right one
	# translated by the number of leaves in the left one. Preserve the
	# grouping of floating point additions by sharing only equal shapes.
	# At a level with k cells each subtree has O(n/k) split boundaries.
	# Each boundary crosses at most one point as the grid offset varies
	# over one step. The grid bound makes the dyadic splits exact. Thus
	# O(min(k, n/k)) shapes per level give O(sqrt(n)) shapes in total.
	Join : { left : U64, right : U64, shift : U64, base : U64 }

	joins : List(Cell), U64 -> { nodes : List(Join), size : U64 }
	joins = |cells, n| {
		# Leaves have index zero. The regular builder stores siblings
		# consecutively in breadth-first order. Every level above the
		# deepest internal nodes consists entirely of internal nodes.
		var $width = 1.U64
		while 2 * $width < n {
			$width = 2 * $width
		}
		var $shapes = List.repeat(0.U64, 2 * $width - 1)
		var $nodes = []
		var $size = 0.U64
		while $width > 0 {
			first = $width - 1
			var $keys = List.with_capacity($width)
			for i in first..<(first + $width) {
				child = (cells.get(i) ?? crash "missing parent").first_child
				if child == Quadtree.no_index {
					$keys = $keys.append(0.U64)
				} else {
					# The last level of leaves needs no entries.
					left = $shapes.get(child) ?? 0
					right = $shapes.get(child + 1) ?? 0
					# Both IDs are below n. The grid check bounds
					# n*(n-1)/2 below 2^52, so this key fits U64.
					$keys = $keys.append(1 + left * n + right)
				}
			}
			keys = $keys
			at = |i| keys.get(i) ?? crash "missing key"
			order = RouteSort.by($width, |i, j| at(i) < at(j))
			var $previous = 0.U64
			for i in order {
				key = at(i)
				if key > 0 {
					if key != $previous {
						parent = cells.get(first + i) ?? crash "missing join"
						shift = (cells.get(parent.first_child) ?? crash "missing child").mass.to_u64_wrap()
						$nodes = $nodes.append({ left: (key - 1) // n, right: (key - 1) % n, shift, base: $size })
						$size = $size + (shift + 3) // 4
						$previous = key
					}
					$shapes = $shapes.set(first + i, $nodes.len()) ?? []
				}
			}
			$width = $width // 2
		}
		{ nodes: $nodes, size: $size }
	}

	# Four consecutive displacements share the same two child
	# shapes. A delayed run crosses at most two of these groups.
	Four : { a : F64, b : F64, c : F64, d : F64 }

	shifted : Four, Four, U64 -> Four
	shifted = |older, newer, delay| match delay {
		1 => { a: older.d, b: newer.a, c: newer.b, d: newer.c }
		2 => { a: older.c, b: older.d, c: newer.a, d: newer.b }
		3 => { a: older.b, b: older.c, c: older.d, d: newer.a }
		_ => older
	}

	# Sweep the displacement of the query from the leftmost leaf.
	# At displacement d, the right child contributes its value from
	# d - shift. Save those values in a circular buffer for each join.
	# By d = 0 all delays on a path sum to at most n - 1, so every
	# root result uses only real leaves. The grid check ensures exact
	# differences, positive squares and finite contributions.
	# Each of the O(sqrt(n)) shapes takes one addition per displacement.
	# Delays on each level cover disjoint runs. Rounding them up to
	# groups of four keeps the space per level linear.
	exact_line : Tree, { positions : List(Geom.Point), step : F64, queries : U64 } -> List(Geom.Point)
	exact_line = |tree, { positions, step, queries }| {
		n = positions.len()
		{ nodes, size } = Quadtree.joins(tree.cells, n)
		# Sweeping every displacement costs (2n - 1) additions per
		# shape. A separate walk visits both children of n - 1 joins
		# per free query. Avoid the sweep when most points are pinned.
		if queries <= nodes.len() {
			return []
		}
		zero = { a: 0.F64, b: 0.F64, c: 0.F64, d: 0.F64 }
		var $history = List.repeat(zero, size)
		var $sum = List.repeat(zero, nodes.len() + 1)
		var $out = List.with_capacity(n)
		row = tree.line == Row
		leaf = |i| {
			delta = (i.to_f64() - (n - 1).to_f64()) * step
			if (delta == 0) 0.F64 else delta * (1 / (delta * delta))
		}
		# Visit 2n - 1 displacements and discard any padding in the
		# last group. A shift of 4k + r takes r values from k + 1
		# groups ago, then 4 - r values from k groups ago.
		for i in 0..<((2 * n + 2) // 4) {
			j = 4 * i
			$sum = $sum.set(0, { a: leaf(j), b: leaf(j + 1), c: leaf(j + 2), d: leaf(j + 3) }) ?? []
			var $index = 1.U64
			for node in nodes {
				depth = (node.shift + 3) // 4
				slot = node.base + i % depth
				left = $sum.get(node.left) ?? crash "missing left sum"
				current = $sum.get(node.right) ?? crash "missing right sum"
				older = $history.get(slot) ?? crash "missing older sum"
				newer = if depth == 1 {
					current
				} else {
					next = if (slot + 1 == node.base + depth) node.base else slot + 1
					$history.get(next) ?? crash "missing newer sum"
				}
				right = Quadtree.shifted(older, newer, node.shift % 4)
				$history = $history.set(slot, current) ?? []
				$sum = $sum.set($index, { a: left.a + right.a, b: left.b + right.b, c: left.c + right.c, d: left.d + right.d }) ?? []
				$index = $index + 1
			}
			if j + 3 >= n - 1 {
				all = $sum.last() ?? crash "missing root sums"
				for t in 0.U64..<4 {
					if j + t >= n - 1 and j + t < 2 * n - 1 {
						x = match t {
							0 => all.a
							1 => all.b
							2 => all.c
							_ => all.d
						}
						$out = $out.append(if (row) { x, y: 0.F64 } else { x: 0.F64, y: x })
					}
				}
			}
		}
		first = positions.first() ?? crash "missing first point"
		last = positions.last() ?? crash "missing last point"
		if (if (row) first.x < last.x else first.y < last.y) $out else $out.rev()
	}

	# Insertion order can change rounded centers of mass. At angle
	# zero only single-point leaves contribute, so a permutation of
	# a regular grid uses the same splits and the same sums. Check
	# the spacing in coordinate order and undo only that permutation.
	permuted_line : Tree, List(Geom.Point), U64 -> List(Geom.Point)
	permuted_line = |tree, positions, queries| {
		n = positions.len()
		# A regular grid splits every non-leaf into two occupied
		# children. Reject other sizes before sorting any coordinates.
		if n < 64 or tree.cells.len() != 2 * n - 1 {
			return []
		}
		root = tree.cells.first() ?? crash "missing root"
		order = RouteSort.by_value(positions.map(|p| if (tree.line == Row) p.x else p.y))
		sorted = order.map(|i| positions.get(i) ?? crash "missing point")
		match Quadtree.grid_step(sorted, root, tree.line) {
			UseInsertion => []
			Regular(step) => {
				cells = Quadtree.regular_line(root, { count: n, step })
				if cells.is_empty() {
					return []
				}
				grid = { ..tree, cells, spacing: Uniform(step) }
				values = Quadtree.grid_repulsions(grid, sorted, step, queries)
				if values.is_empty() {
					return []
				}
				var $out = List.repeat({ x: 0.F64, y: 0.F64 }, n)
				# Each original index occurs exactly once in the sort.
				for i in 0..<n {
					$out = $out.set(order.get(i) ?? crash "missing point rank", values.get(i) ?? crash "missing grid value") ?? []
				}
				$out
			}
		}
	}

	grid_repulsions : Tree, List(Geom.Point), F64, U64 -> List(Geom.Point)
	grid_repulsions = |tree, positions, step, queries| {
		n = positions.len()
		if n.bitwise_and(n - 1) != 0 {
			return Quadtree.exact_line(tree, { positions, step, queries })
		}
		# A complete grid processes fewer than n pairs of child
		# contributions per level. Separate walks visit n-1 per query.
		# The level count exceeds the query count iff 2^queries < n.
		if queries < 64 and (1.U64).shl_wrap(queries.to_u8_wrap()) < n {
			return []
		}
		Quadtree.complete_line(tree, { positions, step, theta: 0 })
	}

	# Pair consecutive runs of identical coordinates. The quadtree
	# stores columns transposed, so exchange the axes at both ends.
	# Pass a permutation of all indices or [] for input order. Return
	# [] if a root contribution requires individual queries.
	line_repulsions : Tree,
	{
		positions : List(Geom.Point),
		order : List(U64),
		theta : F64,
	} -> List(Geom.Point)
	line_repulsions = |tree, args| Quadtree.line_queries(tree, args, args.positions.len())

	line_queries : Tree, { positions : List(Geom.Point), order : List(U64), theta : F64 }, U64 -> List(Geom.Point)
	line_queries = |tree, { positions, order, theta }, queries| {
		root = tree.cells.first() ?? crash "missing root"
		n = positions.len()
		takes_root = |q| Quadtree.use_mass(root, (q - root.com_x).abs().min(F64.highest), theta)
		row = tree.line == Row
		id = |i| if (order.is_empty()) i else order.get(i) ?? crash "missing point index"
		value = |i| {
			p = positions.get(id(i)) ?? crash "missing point"
			if (row) p.x else p.y
		}
		match tree.spacing {
			Uniform(step) if theta == 0 => return Quadtree.grid_repulsions(tree, positions, step, queries)
			Uniform(step) if theta <= 1 and n.bitwise_and(n - 1) == 0 => {
				# Each split of an even count has equal halves. A power
				# of two therefore gives a complete tree. Use the input
				# order directly regardless of the requested query order.
				return Quadtree.complete_line(
					tree,
					{
						positions,
						step,
						theta,
					},
				)
			}
			General if theta == 0 and order.is_empty() and queries > 1 => {
				forces = Quadtree.permuted_line(tree, positions, queries)
				if !forces.is_empty() {
					return forces
				}
			}
			_ => {}
		}
		if queries < n {
			return []
		}
		mirrored = Quadtree.mirrored_line(tree.cells, root, n, value)
		limit = if (mirrored) n // 2 else n
		run_end = |i, x| {
			var $j = i + 1
			while $j < limit and value($j) == x {
				$j = $j + 1
			}
			$j
		}
		xy = |x, y| if (row) { x, y } else { x: y, y: x }
		var $forces = List.repeat({ x: 0.F64, y: 0.F64 }, n)
		var $i = 0.U64
		while $i < limit {
			a = value($i)
			middle = run_end($i, a)
			b = if (middle < limit) value(middle) else a
			next = if (middle < limit) run_end(middle, b) else limit
			# A direct root contribution can distinguish signed zeros.
			# Only the child sums can safely share a numeric tie.
			if takes_root(a) or takes_root(b) {
				return []
			}
			pair = Quadtree.line_pair(tree.cells, a, b, theta, root.first_child)
			# The optional permutation covers every output slot once.
			for k in $i..<next {
				f = if (k < middle) xy(pair.ax, pair.ay) else xy(pair.bx, pair.by)
				$forces = $forces.set(id(k), f) ?? []
				if mirrored {
					other = id(n - 1 - k)
					# Every split adds two terms starting at +0. Reversing
					# those terms preserves the rounded sum. Subtract from
					# +0 to preserve exact cancellations and signed zeros.
					opposite = if f.x.is_finite() and f.y.is_finite() {
						{ x: 0 - f.x, y: 0 - f.y }
					} else {
						Quadtree.repulsion_at(tree, positions.get(other) ?? crash "missing reflected point", theta)
					}
					$forces = $forces.set(other, opposite) ?? []
				}
			}
			$i = next
		}
		$forces
	}

	## Approximate the total inverse-distance repulsion of every inserted
	## point on `query` (pointing away from the points), with opening angle
	## `theta`. Theta 0 never approximates — every leaf is visited, giving
	## the exact pairwise sum. Larger theta trades accuracy for speed;
	## values near 1 are typical for force layouts. A query coinciding with
	## an inserted point skips that point's (and its exactly-coincident
	## cellmates') contribution.
	repulsion_at : Tree, { x : F64, y : F64 }, F64 -> { x : F64, y : F64 }
	repulsion_at = |tree, query, theta| {
		if tree.line == Column {
			force = Quadtree.repulsion_xy(tree, { x: query.y, y: query.x }, theta)
			{ x: force.y, y: force.x }
		} else Quadtree.repulsion_xy(tree, query, theta)
	}

	repulsion_xy : Tree, { x : F64, y : F64 }, F64 -> { x : F64, y : F64 }
	repulsion_xy = |tree, query, theta| {
		root = tree.cells.first() ?? return { x: 0, y: 0 }
		dx = query.x - root.com_x
		dy = query.y - root.com_y
		dist = Quadtree.distance(dx, dy)
		if !Quadtree.use_mass(root, dist, theta) {
			if theta == 0 and tree.line == Plane {
				Quadtree.exact_children({ cells: tree.cells, query }, root.first_child)
			} else if tree.line != Plane and root.com_y == query.y {
				Quadtree.line_force(tree.cells, query.x, theta, root.first_child)
			} else {
				width = if (tree.line == Plane) 4.U64 else 2
				Quadtree.children_force({ cells: tree.cells, query, theta, width }, root.first_child)
			}
		} else if dist == 0 {
			{ x: 0, y: 0 }
		} else {
			# A root contribution has no siblings. Adding zero here would
			# lose the sign of a negative zero.
			scale = root.mass / (dist * dist)
			{ x: dx * scale, y: dy * scale }
		}
	}
}

## Brute-force reference used by the expects below: the exact pairwise sum
## of (query - p) / |query - p|^2, skipping coincident points.
brute_repulsion : List({ x : F64, y : F64 }), { x : F64, y : F64 } -> { x : F64, y : F64 }
brute_repulsion = |points, query|
	points.fold(
		{ x: 0, y: 0 },
		|acc, p| {
			dx = query.x - p.x
			dy = query.y - p.y
			d = Geom.hypot(dx, dy)
			if d == 0 {
				acc
			} else {
				{ x: acc.x + dx / (d * d), y: acc.y + dy / (d * d) }
			}
		},
	)

six_irregular_points : List({ x : F64, y : F64 })
six_irregular_points = [
	{ x: 0.0, y: 0.0 },
	{ x: 3.5, y: 1.25 },
	{ x: 0 - 2.0, y: 4.75 },
	{ x: 1.5, y: 0 - 3.0 },
	{ x: 6.25, y: 5.5 },
	{ x: 0 - 4.5, y: 0 - 1.5 },
]

## Exactness: with theta 0 the walk never approximates, so the tree result
## matches the brute-force pairwise sum at every input point to within
## summation-order rounding.
expect {
	tree = Quadtree.build(six_irregular_points)
	six_irregular_points.fold(
		True,
		|ok, q| {
			approx = Quadtree.repulsion_at(tree, q, 0)
			exact = brute_repulsion(six_irregular_points, q)
			ok and (approx.x - exact.x).abs() < 1e-9 and (approx.y - exact.y).abs() < 1e-9
		},
	)
}

## The exact walk must keep the grouping of additions, including
## repeated points, deep splits and queries outside the root.
expect {
	points = six_irregular_points.concat(six_irregular_points).append({ x: 1e-12, y: 1e-12 })
	tree = Quadtree.build(points)
	root = tree.cells.first() ?? crash "missing root"
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	tree.line == Plane and points.append({ x: 22, y: -11 }).all(
		|query| {
			full = Quadtree.children_force({ cells: tree.cells, query, theta: 0, width: 4 }, root.first_child)
			bits(Quadtree.repulsion_at(tree, query, 0)) == bits(full)
		},
	)
}

## Symmetry: with two points, the force at each is equal in magnitude and
## opposite in direction.
expect {
	points = [{ x: 0.0, y: 0.0 }, { x: 2.0, y: 1.0 }]
	tree = Quadtree.build(points)
	f0 = Quadtree.repulsion_at(tree, { x: 0.0, y: 0.0 }, 0.5)
	f1 = Quadtree.repulsion_at(tree, { x: 2.0, y: 1.0 }, 0.5)
	(f0.x + f1.x).abs() < 1e-12 and (f0.y + f1.y).abs() < 1e-12 and (Geom.hypot(f0.x, f0.y) - Geom.hypot(f1.x, f1.y)).abs() < 1e-12
}

## The horizontal forces at the midpoint cancel by subtree. Adding all
## four leaves to a single running sum would leave a rounding error.
expect {
	points = [-3.F64, -2, 2, 3].map(|x| { x, y: 0.F64 })
	f = Quadtree.repulsion_at(Quadtree.build(points), { x: 0, y: 0 }, 0)
	f.x.to_bits() == 0 and f.y.to_bits() == 0
}

## A single point preserves the sign of the query's zero component.
expect {
	tree = Quadtree.build([{ x: 0, y: 0 }])
	f = Quadtree.repulsion_at(tree, { x: -0.F64, y: 2 }, 0.9)
	f.x.to_bits() == (-0.F64).to_bits() and f.y == 0.5
}

## At the shared position the two coincident points exert no force.
## A query elsewhere sees their aggregated mass.
expect {
	tree = Quadtree.build([{ x: 1.0, y: 1.0 }, { x: 1.0, y: 1.0 }])
	at_self = Quadtree.repulsion_at(tree, { x: 1.0, y: 1.0 }, 0.9)
	away = Quadtree.repulsion_at(tree, { x: 3.0, y: 1.0 }, 0.9)
	at_self == { x: 0, y: 0 }
		and F64.is_finite(away.x)
		and F64.is_finite(away.y)
		and (away.x - 1.0).abs() < 1e-12
		and away.y.abs() < 1e-12
}

## Approximation sanity: on two well-separated clusters, theta 0.9 stays
## within 15% relative error of the brute-force sum.
expect {
	points = [
		{ x: 0.0, y: 0.0 },
		{ x: 1.0, y: 0.2 },
		{ x: 0.3, y: 1.1 },
		{ x: 1.2, y: 1.4 },
		{ x: 0.6, y: 0.5 },
		{ x: 1.6, y: 0.9 },
		{ x: 60.0, y: 58.0 },
		{ x: 61.2, y: 58.5 },
		{ x: 60.4, y: 59.3 },
		{ x: 61.5, y: 60.1 },
		{ x: 60.9, y: 58.9 },
		{ x: 59.8, y: 59.7 },
	]
	tree = Quadtree.build(points)
	q = { x: 0.0, y: 0.0 }
	approx = Quadtree.repulsion_at(tree, q, 0.9)
	exact = brute_repulsion(points, q)
	err = Geom.hypot(approx.x - exact.x, approx.y - exact.y)
	err < 0.15 * Geom.hypot(exact.x, exact.y)
}

## Determinism: building twice from the same input yields identical flat
## cell stores, bit for bit.
expect {
	a = Quadtree.build(six_irregular_points)
	b = Quadtree.build(six_irregular_points)
	a.cells == b.cells
}

## Empty and single-point trees exert no force: nothing to repel, and a
## lone point's self-contribution is skipped.
expect Quadtree.repulsion_at(Quadtree.build([]), { x: 1.0, y: 2.0 }, 0.5) == { x: 0, y: 0 }
expect Quadtree.repulsion_at(Quadtree.build([{ x: 5.0, y: 5.0 }]), { x: 5.0, y: 5.0 }, 0.5) == { x: 0, y: 0 }

## A single-point tree still repels a distinct query point with the exact
## inverse-distance kernel: unit distance gives a unit push away.
expect {
	tree = Quadtree.build([{ x: 5.0, y: 5.0 }])
	f = Quadtree.repulsion_at(tree, { x: 6.0, y: 5.0 }, 0.5)
	(f.x - 1.0).abs() < 1e-12 and f.y.abs() < 1e-12
}

## A coincident cloud occupies one branch regardless of the point count.
## An exact query still sees the full mass.
expect {
	tree = Quadtree.build(List.repeat({ x: 3.F64, y: 4.F64 }, 256))
	tree.cells.len() == 5 and Quadtree.repulsion_at(tree, { x: 3, y: 6 }, 0) == { x: 0, y: 128 }
}

## A distant point does not force coincident residents into a long chain
## of single-child cells. The last root quadrant still sees their full mass.
expect {
	near = { x: 0.F64, y: 0.F64 }
	far = { x: 1.F64, y: 1.F64 }
	tree = Quadtree.build([near, near, far])
	tree.cells.len() == 5
		and Quadtree.repulsion_at(tree, far, 0) == brute_repulsion([near, near, far], far)
}

## Splitting a repeated position later moves its entire mass into the
## resident quadrant. Compare both insertion orders at the same queries.
expect {
	a = { x: 0.F64, y: 0.F64 }
	b = { x: 1.F64, y: 0.F64 }
	c = { x: 8.F64, y: 0.F64 }
	early = Quadtree.build([a, b, a, c, a])
	late = Quadtree.build([a, a, a, b, c])
	late.cells.len() == 7 and Quadtree.repulsion_at(late, b, 0).x == 3 - 1.F64 / 7 and
		[0.F64, 0.9, 2].all(
			|theta| [a, b, c].all(
				|p| Quadtree.repulsion_at(early, p, theta) == Quadtree.repulsion_at(late, p, theta),
			),
		)
}

## The storage estimate preserves insertion order even when a run of
## ties fills the first few cells or every subsequent point splits.
expect {
	points = List.repeat({}, 2049).map_with_index(|_, i| { x: (i // 2).to_f64(), y: 2.F64 })
	tree = Quadtree.build(points)
	root = tree.cells.first() ?? crash "missing root"
	same = points.fold([Quadtree.empty_cell({ x: root.center_x, y: root.center_y }, root.half)], |acc, p| Quadtree.insert(acc, { x: p.x, y: p.y, depth_limit: Quadtree.depth_cap, count: 0, line: Row, next_x: -F64.infinity }))
	tree.cells == same
}

## Distinct positions too close to separate still reach the depth bound.
## The last root quadrant remains reachable after all the deeper splits.
expect {
	a = { x: 0.F64, y: 0.F64 }
	b = { x: 1.0e-20, y: 0.F64 }
	c = { x: 1.F64, y: 1.F64 }
	tree = Quadtree.build([a, a, b, c])
	tree.cells.len() == 1 + 4 * Quadtree.depth_cap and Quadtree.repulsion_at(tree, c, 0) == Quadtree.repulsion_at(Quadtree.build([a, a, a, c]), c, 0)
}

## A query on a single row or column skips the two empty quadrants.
## Check the sum bits against the full traversal, also from off the
## line and when a tiny displacement rounds its squared distance to zero.
expect {
	values = [0.F64, -0, 1e-200, 2, 2, 3, 5, 9, 12, 15, 16]
	row = values.map(|x| { x, y: 0.F64 })
	column = values.map(|y| { x: 8.F64, y })
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[row, column, row.rev(), column.rev()].all(
		|points| {
			tree = Quadtree.build(points)
			full = Quadtree.build_tree(points, False)
			tree.line != Plane and tree.cells.len() * 2 == full.cells.len() + 1 and points.append({ x: 1, y: 1 }).all(
				|q| {
					[0.F64, 0.9, 2].all(|theta| bits(Quadtree.repulsion_at(tree, q, theta)) == bits(Quadtree.repulsion_at(full, q, theta)))
				},
			)
		},
	)
}

## The third update of a running mean of 0.1 rounds away from 0.1.
## Retain that displacement even though all points lie on a row.
expect {
	points = [0.F64, 1, 2].map(|x| { x, y: 0.1 })
	Quadtree.build(points).line == Plane
}

## Compare both axes at ordinary, tiny and overflowing distances.
expect {
	values = [0.F64, -0, 1e-200, 3, -4, 1e200, F64.highest, F64.infinity]
	values.all(|x| values.all(|y| Quadtree.distance(x, y).to_bits() == Geom.hypot(x, y).to_bits()))
}

## Child squares still cover the row when the occupied half changes.
expect {
	tree = Quadtree.build([{ x: 0.F64, y: 5.F64 }, { x: 1, y: 5 }, { x: 8, y: 5 }])
	tree.line == Row and tree.cells.all(|cell| (cell.center_y - 5).abs() <= cell.half)
}

## The cloud and the distant point each follow one branch to the
## depth cap. Query the same trees with and without compression.
expect {
	cloud = List.repeat({}, 96).map_with_index(|_, i| { x: i.to_f64(), y: (i % 7).to_f64() })
	points = cloud.append({ x: 1e25, y: 1e25 })
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[points, points.rev(), points.map(|p| { x: p.x, y: 0 }), points.map(|p| { x: 0, y: p.x })].all(
		|ps| {
			tree = Quadtree.build(ps)
			full = Quadtree.build_tree(ps, False)
			tree.cells.len() <= 5 and full.cells.len() > 5 and [0.F64, 0.9, 4].all(|theta|
				[{ x: 0.F64, y: 0.F64 }, { x: 43, y: 1 }, { x: 1e25, y: 1e25 }].all(|p| bits(Quadtree.repulsion_at(tree, p, theta)) == bits(Quadtree.repulsion_at(full, p, theta))))
		},
	)
}

## Even neighbors closer than a leaf width can straddle a split.
expect {
	ps = List.repeat({ x: -0.5.F64, y: -1.F64 }, 64).concat([{ x: -0.5000000000000001, y: -1 }, { x: -1, y: 1 }, { x: 1, y: 1 }])
	Quadtree.build(ps).cells == Quadtree.build_tree(ps, False).cells
}

## Nearby pairs on a sorted line can branch many levels below their
## neighbors. Compress the completed paths without changing the opening
## decision or any query, including those between the input points.
expect {
	row = List.repeat({}, 128).map_with_index(|_, i| { x: (i // 2).to_f64() + (i % 2).to_f64() * 1e-8, y: 8.F64 })
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[row, row.map(|p| { x: p.y, y: p.x })].all(
		|points| {
			tree = Quadtree.build(points)
			full = Quadtree.build_tree(points, False)
			tree.cells.len() < 3 * points.len() and [0.F64, 0.9, 1, 4].all(|theta|
				[{ x: 0.F64, y: 8.F64 }, { x: 26.000000003, y: 8 }, { x: 8, y: 26.000000002 }, { x: 8, y: 63 }].all(|p| bits(Quadtree.repulsion_at(tree, p, theta)) == bits(Quadtree.repulsion_at(full, p, theta))))
		},
	)
}

## A line split can put a point exactly on a cell boundary. Retain
## the same force bits as sequential insertion on both axes, with
## uneven halves and reversed input. Check off-axis queries as well.
expect {
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[64.U64, 65, 127, 130].all(
		|count| {
			row = List.repeat(0.U64, count).map_with_index(|_, i| { x: i.to_f64() * 0.375 - 24, y: 7.F64 })
			column = row.rev().map(|p| { x: p.y, y: p.x })
			[row, column].all(
				|points| {
					tree = Quadtree.build(points)
					full = Quadtree.build_tree(points, False)
					tree.cells.len() == 2 * count - 1 and tree.spacing == Uniform(0.375) and
						[0.F64, 0.3, 0.9, 4].all(
							|theta| {
								[{ x: -24.F64, y: 7.F64 }, { x: 7, y: 0 }, { x: -0.875, y: 0.125 }].all(|query|
									bits(Quadtree.repulsion_at(tree, query, theta)) == bits(Quadtree.repulsion_at(full, query, theta)))
							},
						)
				},
			)
		},
	)
}

## Near misses and unsafe running sums stay on the insertion path.
expect {
	row = |start, stride| List.repeat(0.U64, 128).map_with_index(|_, i| { x: start + i.to_f64() * stride, y: 0.F64 })
	perturbed = row(0, 1).set(64, { x: 64.001, y: 0 }) ?? []
	[perturbed, row(1e15, 1), row(0, 0.1), row(0, 0)].all(
		|points| {
			Quadtree.build(points).spacing == General
		},
	)
}

## The low bit disappears in the sum. Both operand orders must detect it.
expect {
	next = F64.from_bits((1.F64).to_bits() + 1)
	next + 3 == 4 and !Quadtree.reflected(next, 3, 4) and !Quadtree.reflected(3, next, 4)
}

## Matching query pairs do not guarantee a mirrored tree. Ties at
## the splitting coordinate all enter the right child.
expect {
	check = |xs| {
		points = xs.map(|x| { x, y: 0.F64 })
		tree = Quadtree.build(points)
		root = tree.cells.first() ?? crash "missing root"
		Quadtree.mirrored_line(tree.cells, root, xs.len(), |i| xs.get(i) ?? crash "missing point")
	}
	check([-3.F64, -1, 1, 3]) and !check([-3.F64, 0, 0, 3])
}

## The mass test is strict. For n = 128 the cells of mass 32
## have width 31.75 steps. At a displacement of 63.5 steps their
## opening decision changes immediately above theta = 0.5.
expect {
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	check = |points, step| {
		tree = Quadtree.build(points)
		full = Quadtree.build_tree(points, False)
		tree.spacing == Uniform(step) and [0.F64, 0.5, F64.from_bits((0.5.F64).to_bits() + 1), 0.9, 1].all(
			|theta| {
				got = Quadtree.line_repulsions(
					tree,
					{
						positions: points,
						order: [],
						theta,
					},
				)
				got.map(bits) == points.map(|p| bits(Quadtree.repulsion_at(full, p, theta)))
			},
		)
	}
	ids = List.repeat(0.U64, 128).map_with_index(|_, i| i.to_f64())
	tiny = 1.F64 / 4503599627370496
	check(ids.map(|i| { x: i * tiny, y: 0.F64 }), tiny)
		and check(ids.map(|i| { x: 8.F64, y: 8192 - i * 0.375 }), 0.375)
}

## Moving an uneven subtree by a grid interval must preserve its
## exact summation order. Compare with direct insertion and the
## four-child walk on both sides of a complete level.
expect {
	bits = |p| (p.x.to_bits(), p.y.to_bits())
	[127.U64, 129, 192, 250].all(
		|n| {
			ids = List.repeat(0.U64, n).map_with_index(|_, i| n - i - 1)
			points = ids.map(|i| { x: 8.F64, y: -32 + i.to_f64() * 0.375 })
			tree = Quadtree.build(points)
			full = Quadtree.build_tree(points, False)
			forces = Quadtree.line_repulsions(tree, { positions: points, order: ids, theta: 0 })
			tree.spacing == Uniform(0.375)
				and forces.map(bits) == points.map(|p| bits(Quadtree.repulsion_at(full, p, 0)))
		},
	)
}
