import RouteSort

## Internal spatial indices for the router. Fixed obstacle boxes use
## a uniform grid or a hierarchy when boxes cover many cells. A
## projection bounds the possible matches in ordered rows or columns.
## Dynamic segments use grid cells for local connections or a hierarchy
## of bounds for drawings dominated by long connections.
RouteIndex :: {}.{
	Point : { x : F64, y : F64 }
	Bounds : { min_x : F64, min_y : F64, max_x : F64, max_y : F64 }
	Grid : { min_x : F64, min_y : F64, cell_width : F64, cell_height : F64, columns : U64, rows : U64 }

	## About `target` cells over the closed extent of `boxes`.
	grid_for : List(Bounds), U64 -> Grid
	grid_for = |boxes_value, target| {
		extent = boxes_value.fold(
			{ min_x: F64.infinity, min_y: F64.infinity, max_x: 0 - F64.infinity, max_y: 0 - F64.infinity },
			|acc, box| { min_x: acc.min_x.min(box.min_x), min_y: acc.min_y.min(box.min_y), max_x: acc.max_x.max(box.max_x), max_y: acc.max_y.max(box.max_y) },
		)
		usable = F64.is_finite(extent.min_x) and F64.is_finite(extent.min_y) and F64.is_finite(extent.max_x) and F64.is_finite(extent.max_y)
		width = if usable {
			extent.max_x - extent.min_x
		} else {
			0
		}
		height = if usable {
			extent.max_y - extent.min_y
		} else {
			0
		}
		count = target.max(1).min(1_048_576).to_f64()
		# Roughly square cells, at most `count` of them, at most 1024 per side.
		side = if width > 0 and height > 0 and F64.is_finite(width * height) {
			(width * height / count).sqrt()
		} else {
			0
		}
		columns = RouteIndex.cells_along(width, side, count)
		rows = RouteIndex.cells_along(height, side, count)
		{
			min_x: if usable {
				extent.min_x
			} else {
				0
			},
			min_y: if usable {
				extent.min_y
			} else {
				0
			},
			cell_width: if columns > 1 {
				width / columns.to_f64()
			} else {
				1
			},
			cell_height: if rows > 1 {
				height / rows.to_f64()
			} else {
				1
			},
			columns,
			rows,
		}
	}

	cells_along : F64, F64, F64 -> U64
	cells_along = |length, side, count| if !(length > 0) or !F64.is_finite(length) {
		1
	} else if side > 0 and F64.is_finite(side) {
		((length / side).floor_to_u64_try() ?? 1).max(1).min(1024)
	} else {
		(count.floor_to_u64_try() ?? 1).max(1).min(1024)
	}

	## The cell coordinate holding `value`, clamped into the grid. Monotone in
	## `value`, which is what makes clamping safe.
	cell_of : F64, F64, F64, U64 -> U64
	cell_of = |value, origin, size, count| {
		t = (value - origin) / size
		if !(t > 0) {
			0
		} else if t >= count.to_f64() {
			count - 1
		} else {
			(t.floor_to_u64_try() ?? 0).min(count - 1)
		}
	}

	column_of : Grid, F64 -> U64
	column_of = |grid, x| RouteIndex.cell_of(x, grid.min_x, grid.cell_width, grid.columns)

	row_of : Grid, F64 -> U64
	row_of = |grid, y| RouteIndex.cell_of(y, grid.min_y, grid.cell_height, grid.rows)

	overlaps : Bounds, Bounds -> Bool
	overlaps = |a, b| a.min_x <= b.max_x and b.min_x <= a.max_x and a.min_y <= b.max_y and b.min_y <= a.max_y

	## Whether `cell` is where the overlap of `query` and `box` is reported.
	reported_here : Grid, U64, U64, Bounds, U64, U64 -> Bool
	reported_here = |grid, c0, r0, box, column, row| {
		# The overlap begins where the later of query and box begins.
		# Both occupy this cell, so no conversion is needed on the
		# first column or row of the query.
		(column == c0 or RouteIndex.column_of(grid, box.min_x) == column) and (row == r0 or RouteIndex.row_of(grid, box.min_y) == row)
	}

	segment_extent : Point, Point -> Bounds
	segment_extent = |a, b| { min_x: a.x.min(b.x), min_y: a.y.min(b.y), max_x: a.x.max(b.x), max_y: a.y.max(b.y) }

	## Whether segment `a`-`b` passes through the open interior of `box`. Only
	## axis-aligned segments (or single points) can.
	segment_hits : Point, Point, Bounds -> Bool
	segment_hits = |a, b, box| if a.x == b.x {
		a.x > box.min_x and a.x < box.max_x and a.y.min(b.y) < box.max_y and a.y.max(b.y) > box.min_y
	} else if a.y == b.y {
		a.y > box.min_y and a.y < box.max_y and a.x.min(b.x) < box.max_x and a.x.max(b.x) > box.min_x
	} else {
		False
	}

	# ---- Fixed boxes ----

	Projection : [None, Along({ rows : Bool, origin : F64, width : F64, left : U64, right : U64 })]

	Boxes : { grid : Grid, lookup : Grid, projection : Projection, offsets : List(U64), entries : List(U64), boxes : List(Bounds), ranges : List(Bounds), leaves : List(U64) }

	# A long leg through empty space can pass hundreds of occupied cells.
	# Store the union of each pair of children in a binary heap. Internal
	# nodes occupy 1..<n, leaves n..<2*n read the original boxes directly.
	bound_at : List(Bounds), List(Bounds), U64 -> Bounds
	bound_at = |items, ranges, at| RouteIndex.ordered_bound(items, ranges, [], at)

	# An empty permutation keeps the original order.
	leaf_id : List(U64), U64 -> U64
	leaf_id = |leaves, slot| if leaves.is_empty() {
		slot
	} else {
		leaves.get(slot) ?? crash "missing obstacle ID"
	}

	ordered_bound : List(Bounds), List(Bounds), List(U64), U64 -> Bounds
	ordered_bound = |items, ranges, leaves, at| if at < items.len() {
		ranges.get(at) ?? crash "missing obstacle range"
	} else {
		items.get(RouteIndex.leaf_id(leaves, at - items.len())) ?? crash "missing obstacle"
	}

	ranges_for : List(Bounds) -> List(Bounds)
	ranges_for = |items| RouteIndex.ordered_ranges(items, [])

	ordered_ranges : List(Bounds), List(U64) -> List(Bounds)
	ordered_ranges = |items, leaves| {
		var $ranges = List.repeat({ min_x: 0.F64, min_y: 0.F64, max_x: 0.F64, max_y: 0.F64 }, items.len())
		var $at = items.len()
		while $at > 1 {
			$at = $at - 1
			a = RouteIndex.ordered_bound(items, $ranges, leaves, 2 * $at)
			b = RouteIndex.ordered_bound(items, $ranges, leaves, 2 * $at + 1)
			$ranges = $ranges.set($at, RouteIndex.enclose(a, b)) ?? []
		}
		$ranges
	}

	enclose : Bounds, Bounds -> Bounds
	enclose = |a, b| { min_x: a.min_x.min(b.min_x), min_y: a.min_y.min(b.min_y), max_x: a.max_x.max(b.max_x), max_y: a.max_y.max(b.max_y) }

	# Interleave the column and row bits to put nearby cells in Morton
	# order. Each coordinate contributes its 16 most significant bits.
	spread_bits : U64 -> U64
	spread_bits = |x| {
		a = x.bitwise_or(x.shl_wrap(8)).bitwise_and(0x00ff00ff)
		b = a.bitwise_or(a.shl_wrap(4)).bitwise_and(0x0f0f0f0f)
		c = b.bitwise_or(b.shl_wrap(2)).bitwise_and(0x33333333)
		c.bitwise_or(c.shl_wrap(1)).bitwise_and(0x55555555)
	}

	# Project the ordered leaves onto n equal strips. For each leaf i
	# covering strips [a,b], record how far its rank can differ from
	# a strip it touches. If it meets a query in [u,v], then
	# u <= b <= i + left and i - right <= a <= v.
	# The resulting slice is conservative even when boxes overlap.
	make_projection : List(Bounds), List(U64), Bounds, Bool -> Projection
	make_projection = |items, leaves, bounds, rows| {
		n = items.len()
		origin = if (rows) bounds.min_y else bounds.min_x
		width = ((if (rows) bounds.max_y else bounds.max_x) - origin) / n.to_f64()
		if !(width > 0) or !width.is_finite() {
			return None
		}
		depth = 64 - n.count_leading_zero_bits().to_u64()
		var $left = 0.U64
		var $right = 0.U64
		for i in 0..<n {
			box = items.get(RouteIndex.leaf_id(leaves, i)) ?? crash "missing ordered box"
			a = RouteIndex.cell_of(if (rows) box.min_y else box.min_x, origin, width, n)
			b = RouteIndex.cell_of(if (rows) box.max_y else box.max_x, origin, width, n)
			if b > i {
				$left = $left.max(b - i)
			}
			if i > a {
				$right = $right.max(i - a)
			}
			# Even a point query would exceed a root-to-leaf walk.
			if $left + $right >= depth {
				return None
			}
		}
		Along({ rows, origin, width, left: $left, right: $right })
	}

	leaf_slice : Projection, Bounds, U64 -> [Tree, Slice(U64, U64)]
	leaf_slice = |projection, query, n| match projection {
		None => Tree
		Along({ rows, origin, width, left, right }) => {
			u = RouteIndex.cell_of(if (rows) query.min_y else query.min_x, origin, width, n)
			v = RouteIndex.cell_of(if (rows) query.max_y else query.max_x, origin, width, n)
			start = u.max(left) - left
			stop = (v + right + 1).min(n)
			if stop >= start and stop - start <= 64 - n.count_leading_zero_bits().to_u64() {
				Slice(start, stop)
			} else Tree
		}
	}

	boxes : List(Bounds) -> Boxes
	boxes = |items| {
		original = RouteIndex.grid_for(items, items.len())
		grid = RouteIndex.stretch(original, items.len())
		cells = grid.columns * grid.rows
		spans = items.map(|box| { c0: RouteIndex.column_of(grid, box.min_x), c1: RouteIndex.column_of(grid, box.max_x), r0: RouteIndex.row_of(grid, box.min_y), r1: RouteIndex.row_of(grid, box.max_y) })
		# Bound grid storage even when every group spans every cell.
		# Empty offsets select the hierarchy and its ordered leaves.
		var $visits = 0.U64
		var $counts = List.repeat(0, cells)
		for span in spans {
			$visits = $visits + (span.c1 + 1 - span.c0) * (span.r1 + 1 - span.r0)
			if $visits > 8 * items.len() {
				# A wide row can cover the entire width of the grid.
				# Keep nearby rows or columns together even when the
				# source order interleaves them.
				rows = spans.fold(0.U64, |sum, s| sum + s.r1 - s.r0)
				cols = spans.fold(0.U64, |sum, s| sum + s.c1 - s.c0)
				leaves = RouteSort.by_value(items.map(|b| if (rows <= cols) b.min_y else b.min_x))
				ranges = RouteIndex.ordered_ranges(items, leaves)
				projection = RouteIndex.make_projection(items, leaves, ranges.get(1) ?? crash "missing bounds", rows <= cols)
				return { grid: original, lookup: original, offsets: [], entries: [], boxes: items, ranges, leaves, projection }
			}
			for row in span.r0..=span.r1 {
				for column in span.c0..=span.c1 {
					cell = row * grid.columns + column
					$counts = $counts.set(cell, ($counts.get(cell) ?? 0) + 1) ?? []
				}
			}
		}
		var $offsets = List.with_capacity(cells + 1)
		var $total = 0
		for cell in 0..<cells {
			$offsets = $offsets.append($total)
			$total = $total + ($counts.get(cell) ?? 0)
		}
		$offsets = $offsets.append($total)
		offsets = $offsets
		var $cursor = offsets
		var $entries = List.repeat(0, $total)
		for index in 0..<spans.len() {
			span = spans.get(index) ?? { c0: 0, c1: 0, r0: 0, r1: 0 }
			for row in span.r0..=span.r1 {
				for column in span.c0..=span.c1 {
					cell = row * grid.columns + column
					slot = $cursor.get(cell) ?? 0
					$entries = $entries.set(slot, index) ?? []
					$cursor = $cursor.set(cell, slot + 1) ?? []
				}
			}
		}
		# The tree can group nearby cells without changing the grid order
		# used for routing ties. Retain original box IDs for exclusions.
		long = grid.columns > 8 or grid.rows > 8
		leaves = if long and grid.columns > 1 and grid.rows > 1 {
			RouteSort.by_value(
				spans.map(
					|span| {
						x = RouteIndex.spread_bits(span.c0 * 65536 // grid.columns)
						y = RouteIndex.spread_bits(span.r0 * 65536 // grid.rows)
						(x + 2 * y).to_f64()
					},
				),
			)
		} else {
			[]
		}
		{
			grid: original,
			lookup: grid,
			projection: None,
			offsets,
			entries: $entries,
			boxes: items,
			leaves,
			ranges: if long {
				RouteIndex.ordered_ranges(items, leaves)
			} else {
				[]
			},
		}
	}

	# The ordered slice and the hierarchy both return source IDs.
	# A dense window uses the linear scan instead of sorting its hits.
	window_hits : Boxes, Bounds, U64 -> [Sparse(List(U64)), Dense]
	window_hits = |index, query, limit| {
		n = index.boxes.len()
		var $found = []
		match RouteIndex.leaf_slice(index.projection, query, n) {
			Tree => {}
			Slice(start, stop) => {
				for i in start..<stop {
					id = RouteIndex.leaf_id(index.leaves, i)
					if RouteIndex.overlaps(query, index.boxes.get(id) ?? crash "missing box") {
						$found = $found.append(id)
					}
				}
				return if ($found.len() <= limit) Sparse($found) else Dense
			}
		}
		var $at = 1.U64
		while $at != 0 {
			box = RouteIndex.ordered_bound(index.boxes, index.ranges, index.leaves, $at)
			hit = RouteIndex.overlaps(query, box)
			if hit and $at < n {
				$at = 2 * $at
			} else {
				if hit {
					$found = $found.append(RouteIndex.leaf_id(index.leaves, $at - n))
					if $found.len() > limit {
						return Dense
					}
				}
				$at = RouteIndex.sibling($at)
			}
		}
		Sparse($found)
	}

	## Every box whose closed extent meets the closed `query`, once
	## each. Search ties require first shared cell, then source ID.
	boxes_meeting : Boxes, Bounds -> List(U64)
	boxes_meeting = |index, query| {
		grid = index.lookup
		c0 = RouteIndex.column_of(grid, query.min_x)
		r0 = RouteIndex.row_of(grid, query.min_y)
		if index.offsets.is_empty() {
			# Query the same hierarchy as segment_blocked. Order
			# sparse results by first shared cell, then source ID.
			# A dense query can use the linear grid scan below.
			n = index.boxes.len()
			if n == 0 {
				return []
			}
			# Two stable numeric sorts need exact cell and ID keys.
			# Grid IDs fit in 20 bits. Fall back to integer links
			# when a source ID could exceed the 53-bit precision.
			limit = if (n <= 9_007_199_254_740_992) n // 8 else 0
			match RouteIndex.window_hits(index, query, limit) {
				Dense => {}
				Sparse(hits) => {
					if hits.len() < 2 {
						return hits
					}
					ids = RouteSort.by_value(hits.map(|id| id.to_f64())).map(|i| hits.get(i) ?? crash "missing hit")
					cells = ids.map(
						|id| {
							b = index.boxes.get(id) ?? crash "missing matched box"
							column = c0.max(RouteIndex.column_of(grid, b.min_x))
							row = r0.max(RouteIndex.row_of(grid, b.min_y))
							(row * grid.columns + column).to_f64()
						},
					)
					return RouteSort.by_value(cells).map(|i| ids.get(i) ?? crash "missing obstacle ID")
				}
			}
			var $found = []
			var $heads = List.repeat(n, grid.columns * grid.rows)
			var $next = List.repeat(n, n)
			for k in 0..<n {
				id = n - 1 - k
				box = index.boxes.get(id) ?? crash "missing box"
				if RouteIndex.overlaps(query, box) {
					column = c0.max(RouteIndex.column_of(grid, box.min_x))
					row = r0.max(RouteIndex.row_of(grid, box.min_y))
					cell = row * grid.columns + column
					$next = $next.set(id, $heads.get(cell) ?? n) ?? []
					$heads = $heads.set(cell, id) ?? []
				}
			}
			for first in $heads {
				var $id = first
				while $id < n {
					$found = $found.append($id)
					$id = $next.get($id) ?? n
				}
			}
			return $found
		}
		c1 = RouteIndex.column_of(grid, query.max_x)
		r1 = RouteIndex.row_of(grid, query.max_y)
		var $found = []
		for row in r0..=r1 {
			for column in c0..=c1 {
				cell = row * grid.columns + column
				for slot in (index.offsets.get(cell) ?? 0)..<(index.offsets.get(cell + 1) ?? 0) {
					id = index.entries.get(slot) ?? 0
					box = index.boxes.get(id) ?? query
					if RouteIndex.overlaps(query, box) and RouteIndex.reported_here(grid, c0, r0, box, column, row) {
						$found = $found.append(id)
					}
				}
			}
		}
		$found
	}

	# Skip a subtree. Climb past right children, then visit
	# the next sibling, or stop at the root.
	sibling : U64 -> U64
	sibling = |node| {
		var $at = node
		while $at % 2 == 1 {
			$at = $at // 2
		}
		if ($at > 0) $at + 1 else 0
	}

	range_blocked : Boxes, Point, Point, (U64 -> Bool), U64 -> Try(Bool, [UseGrid])
	range_blocked = |index, a, b, skip, span| {
		items = index.boxes
		var $at = 1.U64
		var $fuel = span * 2
		while $at != 0 and $fuel > 0 {
			$fuel = $fuel - 1
			box = RouteIndex.ordered_bound(items, index.ranges, index.leaves, $at)
			hit = RouteIndex.segment_hits(a, b, box)
			if hit and $at < items.len() {
				$at = $at * 2
			} else {
				if hit and !skip(RouteIndex.leaf_id(index.leaves, $at - items.len())) {
					return Ok(True)
				}
				$at = RouteIndex.sibling($at)
			}
		}
		if $at == 0 {
			return Ok(False)
		}
		Err(UseGrid)
	}

	## Whether segment `a`-`b` enters any box `skip` does not exclude.
	## Matches `boxes.any(|box| segment_hits(a, b, box))` over the kept boxes.
	segment_blocked : Boxes, Point, Point, (U64 -> Bool) -> Bool
	segment_blocked = |index, a, b, skip| {
		if index.offsets.is_empty() {
			match RouteIndex.leaf_slice(index.projection, RouteIndex.segment_extent(a, b), index.boxes.len()) {
				Tree => {}
				Slice(start, stop) => {
					for i in start..<stop {
						id = RouteIndex.leaf_id(index.leaves, i)
						if RouteIndex.segment_hits(a, b, index.boxes.get(id) ?? crash "missing box") and !skip(id) {
							return True
						}
					}
					return False
				}
			}
			# The hierarchy has at most 2n - 1 nodes.
			return RouteIndex.range_blocked(index, a, b, skip, index.boxes.len()) ?? crash "incomplete range query"
		}
		grid = index.lookup
		query = RouteIndex.segment_extent(a, b)
		c0 = RouteIndex.column_of(grid, query.min_x)
		c1 = RouteIndex.column_of(grid, query.max_x)
		r0 = RouteIndex.row_of(grid, query.min_y)
		r1 = RouteIndex.row_of(grid, query.max_y)
		# Use the grid directly for short legs. For long ones, try
		# pruning whole ranges first. If the bounds overlap too much,
		# cap the search by the grid distance and resume on the grid.
		span = (c1 - c0).max(r1 - r0)
		if span >= 8 {
			match RouteIndex.range_blocked(index, a, b, skip, span) {
				Ok(blocked) => return blocked
				Err(_) => {}
			}
		}
		var $hit = False
		var $row = r0
		while !$hit and $row <= r1 {
			var $column = c0
			while !$hit and $column <= c1 {
				cell = $row * grid.columns + $column
				var $slot = index.offsets.get(cell) ?? 0
				end = index.offsets.get(cell + 1) ?? 0
				while !$hit and $slot < end {
					id = index.entries.get($slot) ?? 0
					if RouteIndex.segment_hits(a, b, index.boxes.get(id) ?? query) and !skip(id) {
						$hit = True
					}
					$slot = $slot + 1
				}
				$column = $column + 1
			}
			$row = $row + 1
		}
		$hit
	}

	## Whether `point` lies strictly inside any box `skip` does not exclude.
	point_blocked : Boxes, Point, (U64 -> Bool) -> Bool
	point_blocked = |index, point, skip| {
		if index.offsets.is_empty() {
			return RouteIndex.segment_blocked(index, point, point, skip)
		}
		grid = index.lookup
		cell = RouteIndex.row_of(grid, point.y) * grid.columns + RouteIndex.column_of(grid, point.x)
		var $hit = False
		var $slot = index.offsets.get(cell) ?? 0
		end = index.offsets.get(cell + 1) ?? 0
		while !$hit and $slot < end {
			id = index.entries.get($slot) ?? 0
			box = index.boxes.get(id) ?? { min_x: 0, min_y: 0, max_x: 0, max_y: 0 }
			if !skip(id) and point.x > box.min_x and point.x < box.max_x and point.y > box.min_y and point.y < box.max_y {
				$hit = True
			}
			$slot = $slot + 1
		}
		$hit
	}

	# ---- Route segments ----

	# Routes often share a long run at the same position in the path.
	# Group those segments together, so a query at a busy port can count
	# an entire subtree in one step. Long routes share the last bucket.
	#
	# Each bucket is a stack of complete binary trees. Pushing a leaf
	# merges equal-sized neighbours, like carrying in binary. That costs
	# fewer than two nodes per segment over all insertions. Inside a tree,
	# next skips the whole subtree, so even a full scan needs no stack.
	Tree : {
		outer : Bounds,
		axis : [Horizontal, Vertical, Mixed],
		# Sum of exact integer lengths, or -1 after deletion or for fractional lengths.
		total : F64,
		inner : Bounds,
		size : U64,
		live : U64,
		parent : U64,
		next : U64,
		first : U64,
	}

	Strategy : [Cells(Grid), Hierarchy]

	# Use spare cells on the long axis of a narrow drawing. Keep
	# the original grid for search bounds and tie order.
	stretch : Grid, U64 -> Grid
	stretch = |grid, target| {
		cells = target.min(1_048_576)
		if grid.rows == 1024 and cells // grid.columns > grid.rows {
			rows = cells // grid.columns
			height = grid.cell_height * grid.rows.to_f64() / rows.to_f64()
			if F64.is_finite(height) and height >= 0.000001 {
				return { ..grid, rows, cell_height: height }
			}
		}
		if grid.columns == 1024 and cells // grid.rows > grid.columns {
			columns = cells // grid.rows
			width = grid.cell_width * grid.columns.to_f64() / columns.to_f64()
			if F64.is_finite(width) and width >= 0.000001 {
				return { ..grid, columns, cell_width: width }
			}
		}
		grid
	}

	# Neighbouring edges in the input can be far apart in the drawing.
	# Cells give direct lookup for short local connections. Bound their
	# estimated storage by the total horizontal and vertical cell spans.
	strategy : List(Bounds), List(Point), List({ from : U64, to : U64 }) -> Strategy
	strategy = |obstacles, positions, edges| {
		target = (positions.len() + edges.len()) * 2
		grid = RouteIndex.grid_for(obstacles, target)
		finer = RouteIndex.stretch(grid, target)
		if (grid.rows != finer.rows or grid.columns != finer.columns) and RouteIndex.fits(finer, positions, edges) {
			return Cells(finer)
		}
		if RouteIndex.fits(grid, positions, edges) {
			return Cells(grid)
		}
		# Wide drawings may still have short connections across rows,
		# or tall drawings across columns. Try strips along the local
		# axis before switching to the hierarchy.
		bands = positions.len().max(1).min(262144)
		columns = 4.U64
		width = grid.cell_width * grid.columns.to_f64()
		height = grid.cell_height * grid.rows.to_f64()
		for rows in [True, False] {
			w = if rows {
				columns
			} else {
				bands
			}
			h = if rows {
				bands
			} else {
				columns
			}
			other = { ..grid, columns: w, rows: h, cell_width: width / w.to_f64(), cell_height: height / h.to_f64() }
			if RouteIndex.fits(other, positions, edges) and RouteIndex.distributed(other, positions, rows) {
				return Cells(other)
			}
		}
		Hierarchy
	}

	# A short average span alone also describes a single crowded
	# strip, as in a collinear star. Keep the hierarchy for those.
	distributed : Grid, List(Point), Bool -> Bool
	distributed = |grid, positions, rows| {
		var $counts = List.repeat(
			0.U64,
			if rows {
				grid.rows
			} else {
				grid.columns
			},
		)
		for p in positions {
			band = if rows {
				RouteIndex.row_of(grid, p.y)
			} else {
				RouteIndex.column_of(grid, p.x)
			}
			count = $counts.get(band) ?? crash "missing strip"
			if count >= 32 {
				return False
			}
			$counts = $counts.set(band, count + 1) ?? []
		}
		True
	}

	fits : Grid, List(Point), List({ from : U64, to : U64 }) -> Bool
	fits = |grid, positions, edges| {
		var $span = 0.U64
		for edge in edges {
			a = positions.get(edge.from) ?? crash "missing source"
			b = positions.get(edge.to) ?? crash "missing target"
			box = RouteIndex.segment_extent(a, b)
			width = RouteIndex.column_of(grid, box.max_x) - RouteIndex.column_of(grid, box.min_x)
			height = RouteIndex.row_of(grid, box.max_y) - RouteIndex.row_of(grid, box.min_y)
			$span = $span + width + height
			if $span > edges.len() * 8 {
				return False
			}
		}
		True
	}

	Segments : {
		mode : Strategy,
		links : List({ id : U64, next : U64, after : U64 }),
		heads : List(U64),
		trees : List(Tree),
		leaves : List(U64),
		touch : List(Bounds),
		starts : List(Point),
		ends : List(Point),
		owners : List(U64),
		positions : List(U64),
		alive : List(Bool),
		routes : List({ first : U64, count : U64 }),
	}

	no_link : U64
	no_link = U64.highest

	segments : U64 -> Segments
	segments = |edges| RouteIndex.empty(Hierarchy, edges)

	empty : Strategy, U64 -> Segments
	empty = |mode, edges| {
		mode,
		links: [],
		heads: List.repeat(
			RouteIndex.no_link,
			match mode {
				Hierarchy => 11
				Cells(grid) => grid.columns * grid.rows
			},
		),
		trees: [],
		leaves: [],
		touch: [],
		starts: [],
		ends: [],
		owners: [],
		positions: [],
		alive: [],
		routes: List.repeat({ first: 0, count: 0 }, edges),
	}

	touch_box : Point, Point -> Bounds
	touch_box = |c, d| RouteIndex.margin(RouteIndex.segment_extent(c, d))

	# Treat a vertical query as a horizontal one by exchanging axes.
	along : Bounds, Bool -> Bounds
	along = |box, horizontal| if horizontal {
		box
	} else {
		{ min_x: box.min_y, max_x: box.max_y, min_y: box.min_x, max_y: box.max_x }
	}

	Score : { crossings : U64, shared : F64 }

	# Sum nonnegative integer lengths while every subtotal stays in the
	# exact range of F64. Otherwise keep the original ordered summation.
	# The strict upper bound also rejects an overflowing sum rounded to 2^53.
	exact_length : F64 -> F64
	exact_length = |length| if length < 9007199254740992 and (length.floor_to_u64_try() ?? 0).to_f64() == length {
		length
	} else {
		-1
	}

	score : Segments, List(Point), U64 -> Try(Score, [OrderedSum])
	score = |index, points, excluded| {
		if index.mode != Hierarchy {
			return Err(OrderedSum)
		}
		var $crossings = 0.U64
		var $shared = 0.F64
		own = index.routes.get(excluded) ?? { first: 0, count: 0 }
		for i in 1..<points.len().max(1) {
			a = points.get(i - 1) ?? crash "missing start"
			b = points.get(i) ?? crash "missing end"
			horizontal = a.y == b.y
			if !horizontal and a.x != b.x {
				return Err(OrderedSum)
			}
			line = RouteIndex.along(RouteIndex.segment_extent(a, b), horizontal)
			y = line.min_y
			lo = line.min_x
			hi = line.max_x
			for head in index.heads {
				var $at = head
				while $at != RouteIndex.no_link {
					node = index.trees.get($at) ?? crash "missing segment tree"
					$at = node.next
					outer = RouteIndex.along(node.outer, horizontal)
					if node.live > 0 and outer.min_x < hi and outer.max_x > lo and outer.min_y <= y and y <= outer.max_y {
						inner = RouteIndex.along(node.inner, horizontal)
						if node.axis == Mixed {
							if node.size == 1 {
								return Err(OrderedSum)
							}
							$at = node.first
						} else if (node.axis == Horizontal) == horizontal {
							if outer.min_y != outer.max_y {
								$at = node.first
							} else if node.size == 1 {
								length = RouteIndex.exact_length(hi.min(outer.max_x) - lo.max(outer.min_x))
								if length < 0 {
									return Err(OrderedSum)
								}
								$shared = $shared + length
							} else if inner.min_x <= lo and hi <= inner.max_x {
								# Every segment contains the query.
								length = RouteIndex.exact_length(hi - lo)
								if length < 0 {
									return Err(OrderedSum)
								}
								$shared = $shared + node.live.to_f64() * length
							} else if lo <= outer.min_x and outer.max_x <= hi and node.total >= 0 {
								# The query contains every segment.
								$shared = $shared + node.total
							} else {
								$at = node.first
							}
						} else if outer.min_y < y and y < outer.max_y {
							if lo < outer.min_x and outer.max_x < hi and inner.min_y < y and y < inner.max_y {
								$crossings = $crossings + node.live
							} else if node.size > 1 {
								$at = node.first
							}
						}
					}
				}
			}
			if $shared >= 9007199254740992 {
				return Err(OrderedSum)
			}
			# Every excluded segment is live, and already included above.
			for k in 0..<own.count {
				c = index.starts.get(own.first + k) ?? a
				d = index.ends.get(own.first + k) ?? a
				other = RouteIndex.along(RouteIndex.segment_extent(c, d), horizontal)
				if other.min_y == y and other.max_y == y {
					$shared = $shared - (hi.min(other.max_x) - lo.max(other.min_x)).max(0)
				} else if other.min_x == other.max_x and lo < other.min_x and other.min_x < hi and other.min_y < y and y < other.max_y {
					$crossings = $crossings - 1
				}
			}
		}
		Ok({ crossings: $crossings, shared: $shared })
	}

	margin : Bounds -> Bounds
	margin = |box| { min_x: box.min_x - 0.000001, min_y: box.min_y - 0.000001, max_x: box.max_x + 0.000001, max_y: box.max_y + 0.000001 }

	# Outer bounds give the weakest hit test among descendants, inner
	# bounds the strongest. Inner bounds may be inverted. A segment that
	# spans both extremes still touches every box in the subtree.
	merge : Tree, Tree, U64 -> Tree
	merge = |a, b, first| {
		outer: RouteIndex.enclose(a.outer, b.outer),
		inner: { min_x: a.inner.min_x.max(b.inner.min_x), min_y: a.inner.min_y.max(b.inner.min_y), max_x: a.inner.max_x.min(b.inner.max_x), max_y: a.inner.max_y.min(b.inner.max_y) },
		size: a.size + b.size,
		axis: if a.axis == b.axis {
			a.axis
		} else {
			Mixed
		},
		total: if a.total < 0 or b.total < 0 {
			-1
		} else {
			a.total + b.total
		},
		live: a.live + b.live,
		parent: RouteIndex.no_link,
		next: b.next,
		first,
	}

	## Add `points` as the route of `edge`, replacing any route it had.
	set_route : Segments, U64, List(Point) -> Segments
	set_route = |index, edge, points| {
		{ mode, links, heads, trees, leaves, touch, starts, ends, owners, positions, alive, routes } = index
		var $links = links
		previous = routes.get(edge) ?? { first: 0, count: 0 }
		var $alive = alive
		var $trees = trees
		# Removing leaves only weakens the bounds. Repair the counts up
		# to each root so whole-subtree queries still give exact totals.
		for k in 0..<previous.count {
			id = previous.first + k
			$alive = $alive.set(id, False) ?? []
			var $at = leaves.get(id) ?? RouteIndex.no_link
			while $at != RouteIndex.no_link {
				node = $trees.get($at) ?? crash "missing segment ancestor"
				$trees = $trees.set($at, { ..node, live: node.live - 1, total: -1 }) ?? []
				$at = node.parent
			}
		}
		first = starts.len()
		var $heads = heads
		var $leaves = leaves
		var $touch = touch
		var $starts = starts
		var $ends = ends
		var $owners = owners
		var $positions = positions
		var $previous_point = Err(NoPoint)
		# A three-leg route may turn near either endpoint. Mixing the
		# two in the same tree makes each subtree span the whole fan.
		# Reserve three buckets for each case, then five for longer
		# paths. Further legs share the last bucket, so the largest
		# possible index is 6 + 4 = 10.
		base = match points {
			[a, b, c, d] => if (a.x - b.x).abs() + (a.y - b.y).abs() > (d.x - c.x).abs() + (d.y - c.y).abs() {
				3.U64
			} else {
				0
			}
			_ if points.len() > 4 => 6
			_ => 0
		}
		var $position = 0
		for d in points {
			match $previous_point {
				Ok(c) => {
					id = $starts.len()
					box = RouteIndex.segment_extent(c, d)
					$touch = $touch.append(RouteIndex.margin(box))
					$starts = $starts.append(c)
					$ends = $ends.append(d)
					$owners = $owners.append(edge)
					$positions = $positions.append($position)
					$alive = $alive.append(True)
					bucket = base + $position.min(4)
					$position = $position + 1
					match mode {
						Cells(grid) => {
							grown = RouteIndex.margin(box)
							for row in RouteIndex.row_of(grid, grown.min_y)..=RouteIndex.row_of(grid, grown.max_y) {
								for col in RouteIndex.column_of(grid, grown.min_x)..=RouteIndex.column_of(grid, grown.max_x) {
									cell = row * grid.columns + col
									next = $heads.get(cell) ?? RouteIndex.no_link
									$heads = $heads.set(cell, $links.len()) ?? []
									# An insertion adds a contiguous run to each
									# cell. Every id in this insertion is >= first.
									after = match $links.get(next) {
										Ok(previous_link) if previous_link.id >= first => previous_link.after
										_ => next
									}
									$links = $links.append({ id, next, after })
								}
							}
						}
						Hierarchy => {
							axis = if c.y == d.y {
								Horizontal
							} else if c.x == d.x {
								Vertical
							} else {
								Mixed
							}
							total = RouteIndex.exact_length((d.x - c.x).abs() + (d.y - c.y).abs())
							$leaves = $leaves.append($trees.len())
							var $root = { axis, total, outer: box, inner: box, first: id, size: 1.U64, live: 1.U64, next: $heads.get(bucket) ?? RouteIndex.no_link, parent: RouteIndex.no_link }
							while $root.next != RouteIndex.no_link {
								right = $trees.get($root.next) ?? crash "missing segment tree"
								if right.size != $root.size {
									break
								}
								# Each existing root index is in trees. The new parent
								# immediately follows the new left child.
								left = $trees.len()
								$trees = $trees.set($root.next, { ..right, parent: left + 1 }) ?? []
								$trees = $trees.append({ ..$root, parent: left + 1 })
								$root = RouteIndex.merge($root, right, left)
							}
							$heads = $heads.set(bucket, $trees.len()) ?? []
							$trees = $trees.append($root)
						}
					}
				}
				Err(_) => {}
			}
			$previous_point = Ok(d)
		}
		count = $starts.len() - first
		{
			mode,
			links: $links,
			heads: $heads,
			trees: $trees,
			leaves: $leaves,
			touch: $touch,
			starts: $starts,
			ends: $ends,
			owners: $owners,
			positions: $positions,
			alive: $alive,
			routes: routes.set(edge, { first, count }) ?? [],
		}
	}

	strict_overlap : Bounds, Bounds -> Bool
	strict_overlap = |a, b| a.min_x < b.max_x and b.min_x < a.max_x and a.min_y < b.max_y and b.min_y < a.max_y

	## Report each live segment meeting the closed query once, excluding one edge.
	segments_meeting : Segments, Bounds, U64 -> List(U64)
	segments_meeting = |index, query, excluded| RouteIndex.fold_meeting(index, { query, excluded, crossings_only: False }, [], |ids, id| ids.append(id), |_| False)

	Filter : { query : Bounds, excluded : U64, crossings_only : Bool }

	any_meeting : Segments, Filter, (U64 -> Bool) -> Bool
	any_meeting = |index, filter, test| RouteIndex.fold_meeting(index, filter, False, |_, id| test(id), |found| found)

	fold_meeting : Segments, Filter, a, (a, U64 -> a), (a -> Bool) -> a
	fold_meeting = |index, { query, excluded, crossings_only }, initial, visit, done| {
		var $found = initial
		match index.mode {
			Cells(grid) => {
				c0 = RouteIndex.column_of(grid, query.min_x)
				r0 = RouteIndex.row_of(grid, query.min_y)
				c1 = RouteIndex.column_of(grid, query.max_x)
				for row in r0..=RouteIndex.row_of(grid, query.max_y) {
					for column in c0..=c1 {
						var $slot = index.heads.get(row * grid.columns + column) ?? RouteIndex.no_link
						while $slot != RouteIndex.no_link {
							link = index.links.get($slot) ?? crash "missing segment link"
							id = link.id
							own = (index.owners.get(id) ?? excluded) == excluded
							$slot = if (own) link.after else link.next
							box = index.touch.get(id) ?? query
							if !own and RouteIndex.overlaps(query, box) {
								if (index.alive.get(id) ?? False) and RouteIndex.reported_here(grid, c0, r0, box, column, row) {
									$found = visit($found, id)
									if done($found) {
										return $found
									}
								}
							}
						}
					}
				}
				return $found
			}
			Hierarchy => {}
		}
		# A proper crossing lies strictly inside both legs. Skip parallel
		# bundles and use unpadded bounds to reject entire subtrees
		# that only meet at a busy port. The visitor checks each survivor.
		parallel = if query.min_y == query.max_y {
			Horizontal
		} else {
			Vertical
		}
		for head in index.heads {
			var $at = head
			while $at != RouteIndex.no_link {
				node = index.trees.get($at) ?? crash "missing segment tree"
				$at = node.next
				meets = if crossings_only {
					node.axis != parallel and RouteIndex.strict_overlap(query, node.outer)
				} else {
					RouteIndex.overlaps(query, RouteIndex.margin(node.outer))
				}
				if node.live > 0 and meets {
					if node.size > 1 {
						$at = node.first
					} else if (index.owners.get(node.first) ?? excluded) != excluded {
						$found = visit($found, node.first)
						if done($found) {
							return $found
						}
					}
				}
			}
		}
		$found
	}

	DirectHits : { from_x : U64, from_y : U64, to_x : U64, to_y : U64, enter : U64, middle : U64, leave : U64 }

	# Both elbows between two corners use the four sides of one
	# rectangle. Whenever a box overlaps the rectangle strictly, it
	# touches a side iff it spans that side's fixed coordinate. A
	# three-leg channel also uses the middle row and half of each
	# vertical side. Keep separate counts to preserve the cost order.
	direct_hits : Segments, { from : Point, to : Point, excluded : U64 } -> [Scan, Cached(DirectHits)]
	direct_hits = |index, query| RouteIndex.channel_hits(index, query, False)

	# For a left-right channel swap axes inside the cells only. The
	# grid and the four outer sides remain in drawing coordinates.
	channel_hits : Segments, { from : Point, to : Point, excluded : U64 }, Bool -> [Scan, Cached(DirectHits)]
	channel_hits = |index, { from, to, excluded }, horizontal| match index.mode {
		Hierarchy => Scan
		Cells(grid) => {
			rect = RouteIndex.segment_extent(from, to)
			mid = if horizontal {
				from.x / 2 + to.x / 2
			} else {
				(from.y + to.y) / 2
			}
			axis = RouteIndex.along(rect, !horizontal)
			if !(mid >= axis.min_y and mid <= axis.max_y) {
				return Scan
			}
			width = RouteIndex.column_of(grid, rect.max_x) - RouteIndex.column_of(grid, rect.min_x)
			height = RouteIndex.row_of(grid, rect.max_y) - RouteIndex.row_of(grid, rect.min_y)
			# For large rectangles, separate scans along the sides avoid the interior.
			if width > 1 and height > 1 {
				return Scan
			}
			a = if horizontal {
				{ x: from.y, y: from.x }
			} else from
			b = if horizontal {
				{ x: to.y, y: to.x }
			} else to
			result = RouteIndex.cell_hits(index, { grid, from: a, to: b, excluded, rect, sides: True, horizontal })
			hits = result.direct_hits
			Cached(
				if horizontal {
					{ ..hits, from_x: hits.from_y, from_y: hits.from_x, to_x: hits.to_y, to_y: hits.to_x }
				} else hits,
			)
		}
	}

	cell_hits : Segments, { grid : Grid, from : Point, to : Point, excluded : U64, rect : Bounds, sides : Bool, horizontal : Bool } -> { total : U64, direct_hits : DirectHits }
	cell_hits = |index, { grid, from, to, excluded, rect, sides, horizontal }| {
		var $hits = 0.U64
		var $from_x = 0.U64
		var $from_y = 0.U64
		var $to_x = 0.U64
		var $to_y = 0.U64
		var $enter = 0.U64
		var $leave = 0.U64
		var $middle = 0.U64
		mid = if horizontal {
			from.y / 2 + to.y / 2
		} else {
			(from.y + to.y) / 2
		}
		c0 = RouteIndex.column_of(grid, rect.min_x)
		r0 = RouteIndex.row_of(grid, rect.min_y)
		c1 = RouteIndex.column_of(grid, rect.max_x)
		for row in r0..=RouteIndex.row_of(grid, rect.max_y) {
			for column in c0..=c1 {
				var $slot = index.heads.get(row * grid.columns + column) ?? RouteIndex.no_link
				while $slot != RouteIndex.no_link {
					link = index.links.get($slot) ?? crash "missing segment link"
					id = link.id
					own = (index.owners.get(id) ?? excluded) == excluded
					$slot = if (own) link.after else link.next
					box = index.touch.get(id) ?? crash "missing segment bounds"
					if rect.min_x < box.max_x and box.min_x < rect.max_x and rect.min_y < box.max_y and box.min_y < rect.max_y {
						if !own and (index.alive.get(id) ?? False) and RouteIndex.reported_here(grid, c0, r0, box, column, row) {
							$hits = $hits + 1
							if sides {
								bounds = RouteIndex.along(box, !horizontal)
								if from.x > bounds.min_x and from.x < bounds.max_x {
									$from_x = $from_x + 1
									if from.y.min(mid) < bounds.max_y and bounds.min_y < from.y.max(mid) {
										$enter = $enter + 1
									}
								}
								if from.y > bounds.min_y and from.y < bounds.max_y {
									$from_y = $from_y + 1
								}
								if to.x > bounds.min_x and to.x < bounds.max_x {
									$to_x = $to_x + 1
									if to.y.min(mid) < bounds.max_y and bounds.min_y < to.y.max(mid) {
										$leave = $leave + 1
									}
								}
								if mid > bounds.min_y and mid < bounds.max_y {
									$middle = $middle + 1
								}
								if to.y > bounds.min_y and to.y < bounds.max_y {
									$to_y = $to_y + 1
								}
							}
						}
					}
				}
			}
		}
		{ total: $hits, direct_hits: { from_x: $from_x, from_y: $from_y, to_x: $to_x, to_y: $to_y, enter: $enter, middle: $middle, leave: $leave } }
	}

	## Count live segments touched by this leg.
	touching : Segments, Point, Point, U64 -> U64
	touching = |index, a, b, excluded| {
		if a.x != b.x and a.y != b.y {
			return 0
		}
		rect = RouteIndex.segment_extent(a, b)
		match index.mode {
			Cells(grid) => {
				# For an axis-aligned leg, strict overlap on both axes is
				# exactly segment_hits, including when both ends coincide.
				return RouteIndex.cell_hits(index, { grid, from: a, to: b, excluded, rect, sides: False, horizontal: False }).total
			}
			Hierarchy => {}
		}
		var $hits = 0.U64
		for head in index.heads {
			var $at = head
			while $at != RouteIndex.no_link {
				node = index.trees.get($at) ?? crash "missing segment tree"
				$at = node.next
				if node.live > 0 and RouteIndex.strict_overlap(rect, RouteIndex.margin(node.outer)) {
					if node.size == 1 or RouteIndex.strict_overlap(rect, RouteIndex.margin(node.inner)) {
						$hits = $hits + node.live
					} else {
						$at = node.first
					}
				}
			}
		}
		route = index.routes.get(excluded) ?? { first: 0, count: 0 }
		for k in 0..<route.count {
			box = index.touch.get(route.first + k) ?? crash "missing excluded segment"
			if RouteIndex.strict_overlap(rect, box) {
				$hits = $hits - 1
			}
		}
		$hits
	}

	## The touching box of every live segment of routes other than `excluded`.
	touch_boxes : Segments, U64 -> List(Bounds)
	touch_boxes = |index, excluded| {
		var $boxes = []
		for id in 0..<index.touch.len() {
			if (index.alive.get(id) ?? False) and (index.owners.get(id) ?? excluded) != excluded {
				$boxes = $boxes.append(index.touch.get(id) ?? { min_x: 0, min_y: 0, max_x: 0, max_y: 0 })
			}
		}
		$boxes
	}
}

## Alternating sides of a long chain stays local along one axis. A fan
## along one line must not collapse into a single crowded strip.
expect {
	nodes = List.repeat(0, 100).map_with_index(|_, i| i)
	mode = |positions, edges| RouteIndex.strategy(positions.map(|p| RouteIndex.segment_extent(p, p)), positions, edges)
	chain = nodes.drop_first(1).map(|i| { from: i - 1, to: i })
	fan = nodes.drop_first(1).map(|i| { from: 0, to: i })
	alternating = nodes.map(|i| { x: (i % 2).to_f64() * 1000, y: i.to_f64() })
	collinear = nodes.map(|i| { x: i.to_f64(), y: 0.F64 })
	match (mode(alternating, chain), mode(alternating.map(|p| { x: p.y, y: p.x }), chain), mode(collinear, fan)) {
		(Cells(a), Cells(b), Hierarchy) => a.rows == 100 and b.columns == 100
		_ => False
	}
}

## A crowded port can have many touches and no proper crossing. The
## adjacent turn may still cross a leg even inside the touch margin.
expect {
	origin = { x: 0.F64, y: 0.F64 }
	hub = { x: 8.F64, y: 0.F64 }
	near = [origin, hub, { x: 8, y: 10 }, { x: 100, y: 10 }]
	far = [origin, { x: 92, y: 0 }, { x: 92, y: -10 }, { x: 100, y: -10 }]
	initial = RouteIndex.set_route(RouteIndex.segments(3), 0, near)
	index = RouteIndex.set_route(initial, 1, far)
	leg = |y| RouteIndex.segment_extent({ x: 100, y }, { x: 0, y })
	crosses = |segments, query| RouteIndex.any_meeting(segments, { query, excluded: 2, crossings_only: True }, |_| True)
	replaced = RouteIndex.set_route(index, 0, far)
	touches = RouteIndex.touching(index, origin, hub, 2) == 3 and RouteIndex.touching(index, origin, hub, 0) == 1
	both_turns = crosses(index, leg(0.0000001)) and crosses(index, leg(-0.0000001))
	touches and both_turns and !crosses(index, leg(0)) and !crosses(replaced, leg(0.0000001))
}

## Large overlapping boxes have a bounded index. A window reports
## each box once in the same order as the grid would.
expect {
	wide = { min_x: 0.F64, min_y: 0.F64, max_x: 100.F64, max_y: 100.F64 }
	items = [{ ..wide, min_y: 80 }, { ..wide, min_x: 75 }].concat(List.repeat(wide, 64))
	index = RouteIndex.boxes(items)
	middle = { x: 50.F64, y: 50.F64 }
	top = { x: 50.F64, y: 0.F64 }
	index.offsets.is_empty()
		and RouteIndex.boxes_meeting(index, wide) == List.repeat({}, 64).map_with_index(|_, i| i + 2).concat([1, 0])
		and RouteIndex.point_blocked(index, middle, |id| id != 65)
		and !RouteIndex.point_blocked(index, top, |_| False)
		and !RouteIndex.segment_blocked(index, middle, top, |id| id >= 2)
}

## Distribute spare cells along the long axis. Keep cells at least
## as wide as the margin used to index a touching route segment.
expect {
	grid = { min_x: 0.F64, min_y: 0.F64, rows: 2.U64, columns: 1024.U64, cell_height: 16.F64, cell_width: 16.F64 }
	wide = RouteIndex.stretch(grid, 8192)
	thin = { ..grid, cell_width: 0.000001 }
	wide.columns == 4096 and wide.cell_width == 4 and wide.rows == grid.rows
		and RouteIndex.stretch(thin, 8192) == thin
		and RouteIndex.stretch(grid, 1024) == grid
}

## Alternate between two rows. A query down a column can skip either
## endpoint by its original ID even when the hierarchy stores rows together.
expect {
	ids = List.repeat({}, 256).map_with_index(|_, i| i)
	boxes = ids.map(
		|i| {
			x = (i // 2).to_f64() * 10
			y = (i % 2).to_f64() * 1000
			{ min_x: x - 1, max_x: x + 1, min_y: y - 1, max_y: y + 1 }
		},
	)
	index = RouteIndex.boxes(boxes)
	a = { x: 90.F64, y: 0.F64 }
	b = { x: 90.F64, y: 1000.F64 }
	index.leaves != ids and index.leaves.len() == ids.len()
		and RouteIndex.segment_blocked(index, a, b, |i| i == 18)
		and RouteIndex.segment_blocked(index, a, b, |i| i == 19)
		and !RouteIndex.segment_blocked(index, a, b, |i| i == 18 or i == 19)
		and RouteIndex.range_blocked(index, { x: 0, y: 500 }, { x: 1270, y: 500 }, |_| False, 32) == Ok(False)
}

## A replacement leaves a dead run behind another edge. Excluding
## either owner must still find every segment of the other edge once.
expect {
	p = |x, y| { x, y }
	grid = { min_x: 0.F64, min_y: 0.F64, cell_width: 50.F64, cell_height: 50.F64, rows: 2.U64, columns: 2.U64 }
	path = |y| [p(10, y), p(60, y), p(60, y + 10), p(20, y + 10)]
	first = RouteIndex.set_route(RouteIndex.empty(Cells(grid), 2), 0, path(2))
	both = RouteIndex.set_route(first, 1, path(22))
	index = RouteIndex.set_route(both, 0, path(42))
	all = RouteIndex.segment_extent(p(0, 0), p(99, 99))
	hits = |edge| RouteIndex.segments_meeting(index, all, edge)
	hits(0) == [5, 3, 4] and hits(1) == [6, 7, 8]
}

## The left-right channel uses the middle column. Compare its three
## contact counts and both alternative elbows with individual queries.
expect {
	p = |x, y| { x, y }
	grid = { min_x: 0.F64, min_y: 0.F64, cell_width: 50.F64, cell_height: 50.F64, rows: 2.U64, columns: 2.U64 }
	segments = RouteIndex.set_route(RouteIndex.empty(Cells(grid), 2), 0, [p(9, 1), p(9, 30), p(50, 30), p(50, 60), p(29, 60), p(29, 12)])
	a = p(5, 5)
	b = p(41, 47)
	check = |from, to| match RouteIndex.channel_hits(segments, { from, to, excluded: 1 }, True) {
		Scan => False
		Cached(h) => {
			hits = |u, v| RouteIndex.touching(segments, u, v, 1)
			first = p(23, from.y)
			last = p(23, to.y)
			h.enter == hits(from, first) and h.middle == hits(first, last) and h.leave == hits(last, to)
				and h.from_x == hits(from, p(from.x, to.y)) and h.to_y == hits(p(from.x, to.y), to)
				and h.from_y == hits(from, p(to.x, from.y)) and h.to_x == hits(p(to.x, from.y), to)
		}
	}
	check(a, b) and check(b, a)
}

## Disjoint rows and columns can each overflow a two-dimensional grid.
## Shuffling the boxes changes their source IDs. A window touching
## two cells must still report the first cell's IDs in source order,
## even when the bounds hierarchy visits the second cell first.
expect {
	[True, False].all(
		|horizontal| {
			span = |lo, hi| if horizontal {
				{ min_x: 0.F64, max_x: 258.F64, min_y: lo, max_y: hi }
			} else {
				{ min_y: 0.F64, max_y: 258.F64, min_x: lo, max_x: hi }
			}
			items = List.repeat({}, 129).map_with_index(
				|_, i| {
					y = (2 * ((79 * i) % 129)).to_f64()
					span(y, y + 1)
				},
			)
			index = RouteIndex.boxes(items)
			index.offsets.is_empty()
				and RouteIndex.leaf_slice(index.projection, span(19.5, 19.5), items.len()) != Tree
				and RouteIndex.leaf_slice(index.projection, span(19, 44), items.len()) == Tree
				and RouteIndex.boxes_meeting(index, span(19, 44)) == [23, 54, 103, 10, 28, 41, 46, 59, 72, 77, 90, 108, 121, 126]
				and RouteIndex.boxes_meeting(index, span(19.5, 19.5)).is_empty()
		},
	)
}

## Each row extends into the next two. At the shared boundary
## a closed query sees all three boxes in source order. Only the
## middle box blocks a point, and the caller may exclude its ID.
expect {
	items = List.repeat({}, 256).map_with_index(
		|_, i| {
			y = (255 - i).to_f64() - 128
			{ min_x: -100.F64, max_x: 156.F64, min_y: y, max_y: y + 2 }
		},
	)
	index = RouteIndex.boxes(items)
	p = { x: 0.F64, y: 0.F64 }
	q = RouteIndex.segment_extent(p, p)
	RouteIndex.leaf_slice(index.projection, q, items.len()) != Tree
		and RouteIndex.boxes_meeting(index, q) == [127, 128, 129]
		and RouteIndex.point_blocked(index, p, |_| False)
		and !RouteIndex.point_blocked(index, p, |id| id == 128)
		and RouteIndex.segment_blocked(index, p, { x: 0, y: 1 }, |id| id == 128)
}
