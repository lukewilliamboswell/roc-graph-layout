## First-fit offsets for boxes in ascending order of their lower coordinate.
## Intervals on the node side are closed. Two boxes that just touch there
## still need separate space in the direction away from the node.
LabelStrip :: {}.{
	Span : { low : F64, high : F64, depth : F64 }

	offsets : List(Span), F64 -> List(F64)
	offsets = |boxes, gap| {
		last = boxes.last() ?? return []
		if boxes.all(|b| b.high >= last.low and b.depth + gap > 0) {
			# All the boxes meet at last.low. Each starts where the last
			# one finished, even when depths differ.
			var $end = 0.F64
			var $offsets = List.with_capacity(boxes.len())
			for box in boxes {
				$offsets = $offsets.append($end)
				$end = $end + box.depth + gap
			}
			return $offsets
		}
		equal = boxes.all(|b| b.depth == last.depth)
		ordered = LabelStrip.ordered_ends(boxes)
		if equal and (!ordered or boxes.len() < 16) {
			return LabelStrip.equal_depth(boxes, gap)
		}
		minimum = boxes.fold(last.depth, |smallest, b| smallest.min(b.depth))
		if boxes.len() < 16 {
			return LabelStrip.mixed_depth(boxes, gap)
		}
		LabelStrip.by_gap(boxes, gap, { minimum, ordered, equal })
	}

	# If ends are out of order, group retirements by the first label
	# that can no longer meet each box. A label retiring at step n
	# stays live until packing finishes. Linked indices are one-based.
	retirements : List(Span) -> { first : List(U64), next : List(U64) }
	retirements = |boxes| {
		n = boxes.len()
		var $first = List.repeat(0.U64, n + 1)
		var $next = List.with_capacity(n + 1).append(0.U64)
		for i in 0..<n {
			high = (boxes.get(i) ?? crash "missing label").high
			var $lo = i + 1
			var $hi = n
			while $lo < $hi {
				mid = ($lo + $hi) // 2
				if (boxes.get(mid) ?? crash "missing later label").low <= high {
					$lo = mid + 1
				} else {
					$hi = mid
				}
			}
			$next = $next.append($first.get($lo) ?? 0)
			$first = $first.set($lo, i + 1) ?? []
		}
		{ first: $first, next: $next }
	}

	ordered_ends : List(Span) -> Bool
	ordered_ends = |boxes| {
		var $prev = 0 - F64.infinity
		for b in boxes {
			if b.high < $prev {
				return False
			}
			$prev = b.high
		}
		True
	}

	# Live labels form a list in offset order. Each usable gap is named
	# by its left neighbor. Slot zero is both the origin and the end
	# sentinel. A slot has at most one entry in the gap list.
	Slot : { start : F64, end : F64, prev : U64, next : U64, gap : U64 }
	Free : { slots : List(Slot), gaps : List(U64) }

	close_gap : Free, U64 -> Free
	close_gap = |state, index| {
		var $slots = state.slots
		var $gaps = state.gaps
		left = $slots.get(index) ?? crash "missing gap"
		if left.gap != 0 {
			last = $gaps.last() ?? crash "missing final gap"
			if last != index {
				moved = $slots.get(last) ?? crash "missing gap owner"
				$slots = $slots.set(last, { ..moved, gap: left.gap }) ?? []
				$gaps = $gaps.set(left.gap - 1, last) ?? []
			}
			$gaps = $gaps.drop_last(1)
			$slots = $slots.set(index, { ..left, gap: 0 }) ?? []
		}
		{ slots: $slots, gaps: $gaps }
	}

	# An offset is nonnegative, so the bits of each offset have the
	# same order as the offsets. Store the gaps in a compressed binary
	# trie. A branch tests the highest bit that differs between its
	# leaves, bounding each search and update by 64 steps. Each new
	# offset adds at most one leaf and one branch. Closed leaves stay
	# in place with room = -1. A leaf uses left for the label index.
	Branch : { key : U64, mask : U64, room : F64, left : U64, right : U64, parent : U64 }
	Index : { nodes : List(Branch), root : U64 }

	record : Index, F64, U64, F64 -> Index
	record = |tree, at, owner, room| {
		key = at.to_bits()
		leaf = { key, mask: 0.U64, room, left: owner, right: 0.U64, parent: U64.highest }
		var $nodes = tree.nodes
		if $nodes.is_empty() {
			return { root: 0, nodes: $nodes.append(leaf) }
		}
		var $current = tree.root
		var $replacement = tree.root
		while True {
			node = $nodes.get($current) ?? crash "missing gap branch"
			diff = node.key.bitwise_xor(key)
			# A different prefix splits above this branch. A leaf
			# (mask zero) either matches or splits here.
			if diff >= node.mask * 2 {
				if diff == 0 {
					$nodes = $nodes.set($current, { ..leaf, parent: node.parent }) ?? []
					$replacement = $current
				} else {
					mask = (1.U64).shl_wrap(63 - diff.count_leading_zero_bits())
					fresh = $nodes.len()
					$replacement = fresh + 1
					lower = key < node.key
					$nodes = $nodes.set($current, { ..node, parent: $replacement }) ?? []
					$nodes = $nodes.append({ ..leaf, parent: $replacement }).append({
						key,
						mask,
						room: node.room.max(room),
						parent: node.parent,
						left: if lower {
							fresh
						} else {
							$current
						},
						right: if lower {
							$current
						} else {
							fresh
						},
					})
				}
				break
			}
			$current = if key.bitwise_and(node.mask) == 0 {
				node.left
			} else {
				node.right
			}
		}
		var $parent = ($nodes.get($replacement) ?? crash "missing updated gap").parent
		while $parent != U64.highest {
			node = $nodes.get($parent) ?? crash "missing parent"
			left = if node.left == $current {
				$replacement
			} else {
				node.left
			}
			right = if node.right == $current {
				$replacement
			} else {
				node.right
			}
			lower = $nodes.get(left) ?? crash "missing lower gap"
			upper = $nodes.get(right) ?? crash "missing upper gap"
			largest = lower.room.max(upper.room)
			$nodes = $nodes.set($parent, { ..node, left, right, room: largest }) ?? []
			if largest == node.room {
				return { nodes: $nodes, root: tree.root }
			}
			$current = $parent
			$replacement = $parent
			$parent = node.parent
		}
		{ nodes: $nodes, root: $replacement }
	}

	# Subtracting the gap and offset can round differently from the
	# placement test. Find the greatest depth that passes that exact
	# test by bisecting the finite nonnegative floating-point values.
	capacity : F64, F64, F64 -> F64
	capacity = |at, limit, gap| {
		if at + gap > limit {
			return -1
		}
		var $low = 0.U64
		var $high = F64.infinity.to_bits()
		while $low + 1 < $high {
			mid = ($low + $high) // 2
			if at + F64.from_bits(mid) + gap <= limit {
				$low = mid
			} else {
				$high = mid
			}
		}
		F64.from_bits($low)
	}

	first_fit : Index, F64, U64 -> U64
	first_fit = |tree, depth, tail| {
		var $node = tree.nodes.get(tree.root) ?? crash "missing gap root"
		if $node.room < depth {
			return tail
		}
		while $node.mask != 0 {
			left = tree.nodes.get($node.left) ?? crash "missing lower gap"
			$node = if left.room >= depth {
				left
			} else {
				tree.nodes.get($node.right) ?? crash "missing upper gap"
			}
		}
		$node.left
	}

	# If upper coordinates follow lower coordinates, labels retire in
	# input order. Retiring a label joins the two neighboring gaps.
	# Only the gaps that could fit at least the shallowest label matter.
	by_gap : List(Span), F64, { minimum : F64, ordered : Bool, equal : Bool } -> List(F64)
	by_gap = |boxes, gap, { minimum, ordered, equal }| {
		ends = if ordered {
			{ first: [], next: [] }
		} else {
			LabelStrip.retirements(boxes)
		}
		empty = { start: F64.infinity, end: 0.F64, prev: 0.U64, next: 0.U64, gap: 1.U64 }
		var $slots = List.with_capacity(boxes.len() + 1).append(empty)
		var $gaps = [0.U64]
		var $oldest = 1.U64
		var $tree = { root: 0.U64, nodes: [] }
		var $offsets = List.with_capacity(boxes.len())
		for box in boxes {
			if !ordered {
				$oldest = ends.first.get($offsets.len()) ?? 0
			} else if $slots.len() > 1 and (boxes.get($slots.len() - 2) ?? crash "missing preceding label").high < box.low {
				# Even the last label has cleared. Reset the sentinel
				# instead of retiring an entire group one slot at a time.
				$oldest = $slots.len()
				$slots = $slots.set(0, empty) ?? []
				$gaps = $gaps.drop_last($gaps.len() - 1).set(0, 0) ?? []
				$tree = { root: 0, nodes: [] }
			}
			while $oldest > 0 and $oldest < $slots.len() and (!ordered or (boxes.get($oldest - 1) ?? crash "missing old label").high < box.low) {
				old = $slots.get($oldest) ?? crash "missing old slot"
				if !$tree.nodes.is_empty() and old.gap > 0 and old.next != 0 {
					$tree = LabelStrip.record($tree, old.end, 0, -1)
				}
				state = LabelStrip.close_gap({ slots: $slots, gaps: $gaps }, $oldest)
				$slots = state.slots
				$gaps = state.gaps
				left = $slots.get(old.prev) ?? crash "missing left neighbor"
				right = $slots.get(old.next) ?? crash "missing right neighbor"
				# A zero depth or rounding can leave consecutive labels
				# with the same end. Only the last such label owns a gap,
				# since a box starting there clears all of them.
				join = old.next == 0 or left.end < right.end
				if join and left.gap == 0 {
					$gaps = $gaps.append(old.prev)
				}
				id = if join and left.gap == 0 {
					$gaps.len()
				} else {
					left.gap
				}
				$slots = $slots.set(old.prev, { ..left, next: old.next, gap: id }) ?? []
				# Both updates can address the sentinel.
				after = $slots.get(old.next) ?? crash "missing right neighbor"
				$slots = $slots.set(old.next, { ..after, prev: old.prev }) ?? []
				if join and !$tree.nodes.is_empty() {
					# The gap after the last label is implicit.
					if old.next != 0 {
						$tree = LabelStrip.record($tree, left.end, old.prev, LabelStrip.capacity(left.end, right.start, gap))
					} else if left.gap != 0 {
						$tree = LabelStrip.record($tree, left.end, 0, -1)
					}
				}
				$oldest = if ordered {
					$oldest + 1
				} else {
					ends.next.get($oldest) ?? 0
				}
			}
			# Keep direct scans bounded. When retirement leaves many
			# gaps, index the bounded ones once and update their owners
			# as labels arrive and retire.
			if $gaps.len() > 32 and $tree.nodes.is_empty() {
				if equal {
					return LabelStrip.equal_depth(boxes, gap)
				}
				$tree = { root: 0, nodes: List.with_capacity(2 * $gaps.len()) }
				for index in $gaps {
					before = $slots.get(index) ?? crash "missing gap owner"
					if before.next != 0 {
						after = $slots.get(before.next) ?? crash "missing gap limit"
						$tree = LabelStrip.record($tree, before.end, index, LabelStrip.capacity(before.end, after.start, gap))
					}
				}
			}
			tail = ($slots.first() ?? empty).prev
			var $best = tail
			var $at = ($slots.get($best) ?? empty).end
			if $tree.nodes.is_empty() {
				for index in $gaps {
					before = $slots.get(index) ?? crash "missing gap owner"
					if before.end < $at {
						after = $slots.get(before.next) ?? crash "missing gap limit"
						if before.end + box.depth + gap <= after.start {
							$at = before.end
							$best = index
						}
					}
				}
			} else {
				$best = LabelStrip.first_fit($tree, box.depth, tail)
				if $best != tail {
					$at = ($slots.get($best) ?? empty).end
				}
			}
			end = $at + box.depth + gap
			# A label that adds no width here can still fit exactly
			# at the start of this one, even with no space between them.
			if end > $at and $at + minimum + gap == $at {
				if !$tree.nodes.is_empty() {
					$tree = LabelStrip.record($tree, $at, $best, LabelStrip.capacity($at, $at, gap))
				}
			} else {
				if !$tree.nodes.is_empty() and $best != tail {
					$tree = LabelStrip.record($tree, $at, 0, -1)
				}
				state = LabelStrip.close_gap({ slots: $slots, gaps: $gaps }, $best)
				$slots = state.slots
				$gaps = state.gaps
			}
			i = $slots.len()
			left = $slots.get($best) ?? crash "missing predecessor"
			$slots = $slots.set($best, { ..left, next: i }) ?? []
			right = $slots.get(left.next) ?? crash "missing successor"
			$slots = $slots.set(left.next, { ..right, prev: i }) ?? []
			spare = left.next == 0 or (end < right.end and end + minimum + gap <= right.start)
			if spare {
				$gaps = $gaps.append(i)
				if !$tree.nodes.is_empty() and left.next != 0 {
					$tree = LabelStrip.record($tree, end, i, LabelStrip.capacity(end, right.start, gap))
				}
			}
			$slots = $slots.append({
				start: $at,
				end,
				prev: $best,
				next: left.next,
				gap: if spare {
					$gaps.len()
				} else {
					0
				},
			})
			$offsets = $offsets.append($at)
		}
		$offsets
	}

	# Each leaf records the last occupied coordinate in one lane. The
	# minimum in a subtree tells us whether it has a free lane. Descend
	# left first to find the same offset as a linear scan in O(log n).
	equal_depth : List(Span), F64 -> List(F64)
	equal_depth = |boxes, gap| {
		var $base = 1.U64
		while $base < boxes.len() {
			$base = $base * 2
		}
		var $tree = List.repeat(0 - F64.infinity, 2 * $base)
		var $lanes = [0.F64]
		var $offsets = List.with_capacity(boxes.len())
		for box in boxes {
			var $i = 1.U64
			while $i < $base {
				left = 2 * $i
				$i = if ($tree.get(left) ?? crash "missing left subtree") < box.low {
					left
				} else {
					left + 1
				}
			}
			# At most one new lane per box. Accumulate the offsets in the
			# same order as first fit to keep fractional coordinates exact.
			lane = $i - $base
			if lane == $lanes.len() {
				$lanes = $lanes.append(($lanes.last() ?? 0) + box.depth + gap)
			}
			$offsets = $offsets.append($lanes.get(lane) ?? crash "nonconsecutive lane")
			$tree = $tree.set($i, box.high) ?? []
			while $i > 1 {
				$i = $i // 2
				a = $tree.get(2 * $i) ?? crash "missing left child"
				b = $tree.get(2 * $i + 1) ?? crash "missing right child"
				$tree = $tree.set($i, a.min(b)) ?? []
			}
		}
		$offsets
	}

	# Keep active intervals in offset order. A box can never meet an
	# interval that ended before its lower coordinate. Drop such intervals
	# as we walk the list, so total work is linear plus actual overlaps.
	mixed_depth : List(Span), F64 -> List(F64)
	mixed_depth = |boxes, gap| {
		var $active = List.with_capacity(boxes.len())
		var $count = 0.U64
		var $offsets = List.with_capacity(boxes.len())
		for box in boxes {
			var $offset = 0.F64
			var $kept = 0.U64
			var $insert = 0.U64
			for i in 0..<$count {
				old = $active.get(i) ?? crash "missing active label"
				if old.high >= box.low {
					if $offset < old.end and $offset + box.depth + gap > old.offset {
						$offset = old.end
					}
					if old.offset <= $offset {
						$insert = $kept + 1
					}
					if i != $kept {
						$active = $active.set($kept, old) ?? []
					}
					$kept = $kept + 1
				}
			}
			# Make a slot, then move only the live suffix. All writes are
			# within the prefix just compacted or its one new slot.
			entry = { high: box.high, offset: $offset, end: $offset + box.depth + gap }
			if $kept == $active.len() {
				$active = $active.append(entry)
			}
			var $j = $kept
			while $j > $insert {
				$active = $active.set($j, $active.get($j - 1) ?? crash "missing preceding label") ?? []
				$j = $j - 1
			}
			$active = $active.set($insert, entry) ?? []
			$count = $kept + 1
			$offsets = $offsets.append($offset)
		}
		$offsets
	}
}

## Ordered and interleaved ends must pick the same first fit as an
## offset scan. Several labels retire at the same coordinate, and
## smaller labels fill gaps that an earlier, deeper label skipped.
expect {
	ids = List.repeat(0, 160).map_with_index(|_, i| i)
	ordered = ids.map(|i| { low: (i // 2).to_f64(), high: (i // 2).to_f64() + 18, depth: (1 + (i * 5) % 7).to_f64() / 3 })
	varied = ordered.map_with_index(|b, i| { ..b, high: b.low + (i * 19 % 31).to_f64() })
	disjoint = ordered.map_with_index(
		|b, i| {
			low = (i // 16).to_f64()
			{ ..b, low, high: low + 0.5 }
		},
	)
	[ordered, varied, disjoint].all(
		|boxes| {
			offsets = LabelStrip.offsets(boxes, 0.2)
			offsets.map(|x| x.to_bits()) == LabelStrip.mixed_depth(boxes, 0.2).map(|x| x.to_bits())
		},
	)
}

## Equal depths with touching intervals reuse a lane only after
## the earlier interval has completely cleared the next one.
expect {
	spans = List.repeat(0, 128).map_with_index(|_, i| { low: i.to_f64(), high: i.to_f64() + 17, depth: 0.3 })
	LabelStrip.offsets(spans, 0.1) == LabelStrip.equal_depth(spans, 0.1)
}

## Interleaved retirements open more than 32 holes. Deeper labels
## skip them, smaller labels split them, then the holes coalesce.
expect {
	spans = List.repeat(0, 288).map_with_index(
		|_, i| {
			initial = i < 144
			low = if initial {
				0.F64
			} else {
				1 + ((i - 144) // 48).to_f64()
			}
			high = if initial and i % 2 == 0 {
				0.F64
			} else {
				2 + low
			}
			depth = if initial {
				0.7.F64
			} else if i % 3 == 0 {
				1.2
			} else {
				(i % 5 + 1).to_f64() / 10
			}
			{ low, high, depth }
		},
	)
	LabelStrip.offsets(spans, 0.1).map(|x| x.to_bits()) == LabelStrip.mixed_depth(spans, 0.1).map(|x| x.to_bits())
}

## fuzz regression: a label whose depth rounds to zero at a large
## offset can still fit against the start of an occupied interval.
expect {
	spans = List.repeat(0, 160).map_with_index(
		|_, i| {
			low = if i < 100 {
				0.F64
			} else {
				1
			}
			high = if i < 100 and i % 2 == 0 {
				0.F64
			} else {
				2
			}
			depth = match i % 5 {
				0 => 0.3.F64
				1 => 0
				2 => 1e30
				3 => 1e-20
				_ => 1
			}
			{ low, high, depth }
		},
	)
	LabelStrip.offsets(spans, 0).map(|x| x.to_bits()) == LabelStrip.mixed_depth(spans, 0).map(|x| x.to_bits())
}

## The largest fitting depth and the adjacent larger value must
## fall on opposite sides of the original floating-point test.
expect {
	at = 1.2.F64
	gap = 0.1.F64
	limit = 1.6.F64
	last = LabelStrip.capacity(at, limit, gap)
	at + last + gap <= limit and at + F64.from_bits(last.to_bits() + 1) + gap > limit
}
