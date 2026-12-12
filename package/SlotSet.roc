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

	# Call only when the root word is nonzero. A set summary bit
	# always leads to another nonempty word.
	first_slot : List(U64), U64 -> U64
	first_slot = |words, base| {
		var $word = 0.U64
		while $word < base {
			bits = words.get($word) ?? crash "missing slot summary"
			$word = 64 * $word + 1 + bits.count_trailing_zero_bits().to_u64()
		}
		($word - base) * 64 + (words.get($word) ?? crash "missing slot leaf").count_trailing_zero_bits().to_u64()
	}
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
