# A fixed set of integer slots. A nonempty set always exposes its
# lowest member first. Every summary word covers 64 words below it,
# so eleven words suffice for a path to any U64 slot.
SlotSet :: {}.{
	empty : U64 -> { base : U64, words : List(U64) }
	empty = |count| {
		leaves = if count == 0 {
			0.U64
		} else {
			(count - 1) // 64 + 1
		}
		var $base = 0.U64
		var $width = 1.U64
		while $width < leaves {
			$base = $base + $width
			$width = $width * 64
		}
		{ base: $base, words: List.repeat(0.U64, $base + leaves) }
	}

	# A rule can be scheduled from both ends. Keep duplicate insertions
	# from cancelling the first one.
	insert : List(U64), U64, U64 -> List(U64)
	insert = |words, base, slot| {
		bits = words.get(base + slot // 64) ?? crash "missing slot word"
		if bits.bitwise_and((1.U64).shl_wrap((slot % 64).to_u8_wrap())) == 0 {
			SlotSet.toggle(words, { base, slot })
		} else {
			words
		}
	}

	# Each summary bit means that a descendant word is nonempty.
	# A change can stop at the first word that stays nonempty.
	toggle : List(U64), { base : U64, slot : U64 } -> List(U64)
	toggle = |words, { base, slot }| {
		var $words = words
		var $word = base + slot // 64
		var $bit = slot % 64
		while True {
			old = $words.get($word) ?? crash "missing slot word"
			new = old.bitwise_xor((1.U64).shl_wrap($bit.to_u8_wrap()))
			$words = $words.set($word, new) ?? []
			if $word == 0 or (old != 0 and new != 0) {
				break
			}
			$bit = ($word - 1) % 64
			$word = ($word - 1) // 64
		}
		$words
	}

	# The caller keeps an occupied slot at or above the query, usually
	# a sentinel. Search the current leaf, then later siblings at each
	# level. Descend once into the first available subtree.
	at_least : List(U64), U64, U64 -> U64
	at_least = |words, base, slot| {
		var $word = base + slot // 64
		leaf = words.get($word) ?? crash "missing slot leaf"
		var $bits = leaf.bitwise_and(U64.highest.shl_wrap((slot % 64).to_u8_wrap()))
		while $bits == 0 {
			if $word == 0 {
				crash "no occupied slot at or above the query"
			}
			# Shift in two steps so the last child leaves a zero mask.
			later = U64.highest.shl_wrap((($word - 1) % 64).to_u8_wrap()).shl_wrap(1)
			$word = ($word - 1) // 64
			$bits = (words.get($word) ?? crash "missing slot summary").bitwise_and(later)
		}
		first_below(words, base, $word, $bits)
	}

	# Call only when the root word is nonzero.
	first_slot : List(U64), U64 -> U64
	first_slot = |words, base| first_below(words, base, 0, words.first() ?? crash "missing slot root")
}

# Each set summary bit leads to a nonempty word.
first_below : List(U64), U64, U64, U64 -> U64
first_below = |words, base, root, bits| {
	var $word = root
	var $bits = bits
	while $word < base {
		$word = 64 * $word + 1 + $bits.count_trailing_zero_bits().to_u64()
		$bits = words.get($word) ?? crash "missing slot child"
	}
	($word - base) * 64 + $bits.count_trailing_zero_bits().to_u64()
}

## Emptying one word promotes the next word even across a
## second summary level. Emptying the last one clears the root.
expect {
	{ base, words } = SlotSet.empty(4097)
	var $set = words
	for slot in [4096.U64, 64, 63, 4095, 0] {
		$set = SlotSet.toggle($set, { base, slot })
	}
	var $order = []
	for _ in 0..<5 {
		slot = SlotSet.first_slot($set, base)
		$order = $order.append(slot)
		$set = SlotSet.toggle($set, { base, slot })
	}
	$order == [0, 63, 64, 4095, 4096] and $set.first() == Ok(0)
}

## A small set stores its slots directly in the root word.
expect {
	{ base, words } = SlotSet.empty(64)
	set = SlotSet.insert(SlotSet.insert(words, base, 0), base, 63)
	SlotSet.at_least(set, base, 0) == 0 and SlotSet.at_least(set, base, 1) == 63 and SlotSet.at_least(set, base, 63) == 63
}

## Check every lower bound against a sorted list, including exact hits,
## gaps between words and the partially filled final word.
expect {
	occupied = [0.U64, 3, 4, 63, 64, 126, 191, 192, 259]
	{ base, words } = SlotSet.empty(260)
	set = occupied.fold(words, |acc, slot| SlotSet.insert(acc, base, slot))
	List.repeat({}, 260).map_with_index(
		|_, i| Ok(SlotSet.at_least(set, base, i)) == occupied.find_first(|slot| slot >= i),
	).all(|same| same)
}

## A last child can have earlier occupied siblings. Crossing two such
## summaries must reach the sentinel even after a nearer slot is removed.
expect {
	{ base, words } = SlotSet.empty(262145)
	var $set = words
	for slot in [0.U64, 258048, 262080, 262143, 262144] {
		$set = SlotSet.insert($set, base, slot)
	}
	before = SlotSet.at_least($set, base, 262081)
	$set = SlotSet.toggle($set, { base, slot: 262143 })
	before == 262143
		and SlotSet.at_least($set, base, 1) == 258048
		and SlotSet.at_least($set, base, 258049) == 262080
		and SlotSet.at_least($set, base, 262081) == 262144
		and SlotSet.at_least($set, base, 262144) == 262144
}
