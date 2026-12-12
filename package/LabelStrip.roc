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
			$offsets
		} else if boxes.all(|b| b.depth == last.depth) {
			LabelStrip.equal_depth(boxes, gap)
		} else {
			LabelStrip.mixed_depth(boxes, gap)
		}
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
