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
		if minimum + gap == 0 or boxes.len() < 16 {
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
		var $offsets = List.with_capacity(boxes.len())
		for box in boxes {
			if !ordered {
				$oldest = ends.first.get($offsets.len()) ?? 0
			}
			while $oldest > 0 and $oldest < $slots.len() and (!ordered or (boxes.get($oldest - 1) ?? crash "missing old label").high < box.low) {
				old = $slots.get($oldest) ?? crash "missing old slot"
				state = LabelStrip.close_gap({ slots: $slots, gaps: $gaps }, $oldest)
				$slots = state.slots
				$gaps = state.gaps
				left = $slots.get(old.prev) ?? crash "missing left neighbor"
				if left.gap == 0 {
					$gaps = $gaps.append(old.prev)
				}
				id = if left.gap == 0 {
					$gaps.len()
				} else {
					left.gap
				}
				$slots = $slots.set(old.prev, { ..left, next: old.next, gap: id }) ?? []
				right = $slots.get(old.next) ?? crash "missing right neighbor"
				$slots = $slots.set(old.next, { ..right, prev: old.prev }) ?? []
				$oldest = if ordered {
					$oldest + 1
				} else {
					ends.next.get($oldest) ?? 0
				}
			}
			# Fragmented equal-depth strips have a logarithmic fallback.
			if equal and $gaps.len() > 32 {
				return LabelStrip.equal_depth(boxes, gap)
			}
			# The unbounded gap after the last label always fits.
			var $best = ($slots.first() ?? empty).prev
			var $at = ($slots.get($best) ?? empty).end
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
			state = LabelStrip.close_gap({ slots: $slots, gaps: $gaps }, $best)
			$slots = state.slots
			$gaps = state.gaps
			i = $slots.len()
			left = $slots.get($best) ?? crash "missing predecessor"
			$slots = $slots.set($best, { ..left, next: i }) ?? []
			right = $slots.get(left.next) ?? crash "missing successor"
			$slots = $slots.set(left.next, { ..right, prev: i }) ?? []
			end = $at + box.depth + gap
			# If addition rounds a positive label to zero width, the
			# reference scan handles the resulting coincident offsets.
			if end == $at {
				return if equal {
					LabelStrip.equal_depth(boxes, gap)
				} else {
					LabelStrip.mixed_depth(boxes, gap)
				}
			}
			spare = end + minimum + gap <= right.start
			if spare {
				$gaps = $gaps.append(i)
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
	[ordered, varied].all(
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
