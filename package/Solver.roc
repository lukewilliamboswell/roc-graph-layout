import EdgeIndex

## Project ordered separation constraints by merging rigid blocks. A block
## starts at its first member. Following the links visits only that block,
## so adding one variable to a chain never has to scan all variables.
Solver :: {}.{

	## A separation rule between two variables addressed by index:
	## `position[right] - position[left] >= gap` must hold in the result.
	Constraint : { left : U64, right : U64, gap : F64 }

	Block : { tail : U64, weight : F64, weighted : F64 }
	Member : { block : U64, offset : F64, next : U64 }

	## A singleton keeps its exact position, including when multiplication
	## followed by division would round to another value.
	position_of : Block, Member, F64 -> F64
	position_of = |block, member, desired| {
		if block.tail == member.block {
			desired
		} else {
			block.weighted / block.weight + member.offset
		}
	}

	## Project in deterministic constraint order, rechecking after merges.
	## A merged block stays rigid, so a conflicting or redundant requirement
	## inside a block may still need a correction by the caller.
	## Skip invalid indices and self-pairs. Callers supply positive weights.
	project : List({ position : F64, weight : F64 }), List(Constraint) -> List(F64)
	project = |variables, constraints| {
		count = variables.len()
		desired = variables.map(|v| v.position)
		# Already satisfied variables pass through without any block storage.
		if !constraints.any(|c| c.left < count and c.right < count and c.left != c.right and (desired.get(c.right) ?? 0) - (desired.get(c.left) ?? 0) < c.gap) {
			return desired
		}
		constraint_order = |a, b| {
			a_key = desired.get(a.left) ?? 0
			b_key = desired.get(b.left) ?? 0
			if a_key < b_key {
				Before
			} else if a_key > b_key {
				After
			} else if a.left < b.left {
				Before
			} else if a.left > b.left {
				After
			} else if a.right < b.right {
				Before
			} else if a.right > b.right {
				After
			} else if a.gap > b.gap {
				Before
			} else if a.gap < b.gap {
				After
			} else {
				Same
			}
		}
		# A strictly decreasing run can be reversed without changing
		# ties. Use the ordinary sort once the order is mixed.
		var $ascending = True
		var $descending = True
		for i in 1..<constraints.len() {
			previous = constraints.get(i - 1) ?? crash "previous constraint"
			current = constraints.get(i) ?? crash "current constraint"
			if constraint_order(previous, current) == After {
				$ascending = False
			} else {
				$descending = False
			}
		}
		ordered = if $ascending {
			constraints
		} else if $descending {
			constraints.rev()
		} else {
			constraints.sort_with(constraint_order)
		}
		# Only a requirement entering the absorbed block from the survivor
		# can widen the shift. Keep source order within each incoming list.
		incoming = EdgeIndex.build(count, ordered.map(|c| { from: c.left, to: c.right }), False)
		var $blocks = variables.map_with_index(|v, i| { tail: i, weight: v.weight, weighted: v.position * v.weight })
		var $members = variables.map_with_index(|_, i| { block: i, offset: 0.F64, next: count })
		# Every productive sweep reduces the number of blocks. All indices
		# below come from a checked endpoint or a link between live members.
		for _ in 0..<count {
			var $changed = False
			for rule in ordered {
				if rule.left < count and rule.right < count and rule.left != rule.right {
					a = $members.get(rule.left) ?? crash "missing left member"
					b = $members.get(rule.right) ?? crash "missing right member"
					if a.block != b.block {
						keep = $blocks.get(a.block) ?? crash "missing left block"
						gone = $blocks.get(b.block) ?? crash "missing right block"
						left = Solver.position_of(keep, a, desired.get(rule.left) ?? 0)
						right = Solver.position_of(gone, b, desired.get(rule.right) ?? 0)
						if right - left < rule.gap {
							$changed = True
							var $delta = a.offset + rule.gap - b.offset
							var $i = b.block
							while $i < count {
								member = $members.get($i) ?? crash "missing member"
								start = incoming.offsets.get($i) ?? 0
								stop = incoming.offsets.get($i + 1) ?? start
								for slot in start..<stop {
									index = incoming.items.get(slot) ?? crash "missing incoming constraint"
									edge = ordered.get(index) ?? crash "missing constraint"
									source = $members.get(edge.left) ?? crash "missing constraint source"
									if source.block == a.block {
										$delta = $delta.max(source.offset + edge.gap - member.offset)
									}
								}
								$i = member.next
							}
							# Shift each offset in the original merge order to preserve
							# rounding, then splice the two member lists in constant time.
							$i = b.block
							while $i < count {
								member = $members.get($i) ?? crash "missing member"
								$members = $members.set($i, { ..member, block: a.block, offset: member.offset + $delta }) ?? []
								$i = member.next
							}
							last = $members.get(keep.tail) ?? crash "missing block tail"
							$members = $members.set(keep.tail, { ..last, next: b.block }) ?? []
							$blocks = $blocks.set(a.block, { tail: gone.tail, weight: keep.weight + gone.weight, weighted: keep.weighted + gone.weighted - $delta * gone.weight }) ?? []
						}
					}
				}
			}
			if !$changed {
				break
			}
		}
		blocks = $blocks
		$members.map_with_index(|member, i| Solver.position_of(blocks.get(member.block) ?? crash "missing final block", member, desired.get(i) ?? 0))
	}
}

## Already-feasible input passes through unchanged — no variable moves.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 20, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }],
) == [0, 20]

## Two equal-weight variables both at 0 needing a gap of 10 split the
## movement equally: -5 and +5.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 0, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }],
) == [0 - 5, 5]

## Unequal weights share movement inversely: weight 3 and weight 1, both at
## 0 with gap 8, minimize 3a^2 + b^2 under b - a = 8 at a = -2, b = 6 — the
## heavy variable moves 2, the light one 6, and the weighted average holds.
expect Solver.project(
	[{ position: 0, weight: 3 }, { position: 0, weight: 1 }],
	[{ left: 0, right: 1, gap: 8 }],
) == [0 - 2, 6]

## A chain of three at 0 with two gaps of 10 spreads symmetrically about
## the middle variable: -10, 0, +10.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 0, weight: 1 }, { position: 0, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }, { left: 1, right: 2, gap: 10 }],
) == [0 - 10, 0, 10]

## A merge can newly violate an earlier constraint: with desired 0, 100, 1,
## constraint (0,1) starts satisfied, but merging 1 with 2 pulls 1 down to
## (100 + 1 - 10) / 2 = 45.5. Both constraints hold in the optimum
## 0, 45.5, 55.5 — and (0,1) survives because 45.5 - 0 >= 10.
expect Solver.project(
	[{ position: 0, weight: 1 }, { position: 100, weight: 1 }, { position: 1, weight: 1 }],
	[{ left: 0, right: 1, gap: 10 }, { left: 1, right: 2, gap: 10 }],
) == [0, 45.5, 55.5]

## Order preservation property: after projection every constraint holds,
## so each left variable sits strictly below its right one.
expect {
	constraints = [
		{ left: 0, right: 1, gap: 2 },
		{ left: 1, right: 2, gap: 2 },
		{ left: 0, right: 3, gap: 1 },
	]
	result = Solver.project(
		[
			{ position: 5, weight: 1 },
			{ position: 3, weight: 2 },
			{ position: 4, weight: 1 },
			{ position: 3.5, weight: 1 },
		],
		constraints,
	)
	constraints.fold(
		True,
		|ok, c| {
			left_pos = result.get(c.left) ?? 0
			right_pos = result.get(c.right) ?? 0
			ok and right_pos - left_pos >= c.gap and left_pos < right_pos
		},
	)
}

## Determinism: identical input produces identical output, bit for bit.
expect {
	variables = [{ position: 9, weight: 2 }, { position: 1, weight: 1 }, { position: 4, weight: 3 }]
	constraints = [{ left: 0, right: 1, gap: 3 }, { left: 1, right: 2, gap: 3 }]
	Solver.project(variables, constraints) == Solver.project(variables, constraints)
}

## Constraints already in canonical order take the fast path, while the same
## constraints in another order are sorted and produce the identical result.
expect {
	variables = [{ position: 0, weight: 1 }, { position: 0, weight: 1 }, { position: 0, weight: 1 }]
	ordered = [
		{ left: 0, right: 1, gap: 4 },
		{ left: 0, right: 2, gap: 8 },
		{ left: 1, right: 2, gap: 4 },
	]
	shuffled = [ordered.get(2)?, ordered.get(0)?, ordered.get(1)?]
	Solver.project(variables, ordered) == Solver.project(variables, shuffled) and Solver.project(variables, ordered) == Solver.project(variables, ordered.rev())
}

## Empty variables are defined: constraints referencing nothing are skipped
## and the result is empty.
expect Solver.project([], [{ left: 0, right: 1, gap: 5 }]) == []

## Empty constraints move nothing.
expect Solver.project([{ position: 7, weight: 2 }], []) == [7]

## Out-of-range constraint indices are skipped defensively, leaving valid
## variables untouched.
expect Solver.project(
	[{ position: 1, weight: 1 }, { position: 2, weight: 1 }],
	[{ left: 0, right: 9, gap: 4 }],
) == [1, 2]

## Two already merged pairs must use the widest requirement crossing
## both blocks, even when a shorter one triggered their merge.
expect {
	vars = List.repeat({ position: 0.F64, weight: 1.F64 }, 4)
	rules = [{ left: 0, right: 1, gap: 2.F64 }, { left: 2, right: 3, gap: 3 }, { left: 3, right: 0, gap: 5 }, { left: 3, right: 1, gap: 10 }]
	result = Solver.project(vars, rules)
	result.len() == 4 and rules.all(|r| (result.get(r.right) ?? 0) - (result.get(r.left) ?? 0) >= r.gap)
}
