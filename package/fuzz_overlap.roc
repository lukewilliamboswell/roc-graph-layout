app [target] { star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst" }

import star.Fuzz
import Overlap

byte_at = |bytes, i| bytes.get(i) ?? 0

# Put the top members of every pair first, then their partners. Adjacent
# pairs are far enough apart to have independent, exact solutions. Some
# move five units along x, the rest move three and a half along y.
check_pairs : List(U8) -> {}
check_pairs = |bytes| {
	count = 9 + (byte_at(bytes, 0) % 8).to_u64()
	indices = List.repeat(0, 2 * count).map_with_index(|_, i| i)
	make = |i, resolved| {
		pair = i % count
		upper = i < count
		row = (count - pair).to_f64() * 64
		kind = byte_at(bytes, pair + 1) % 3
		x = if upper or kind == 0 {
			0.F64
		} else {
			6
		}
		y = if upper {
			row
		} else if kind == 1 {
			row + 1
		} else {
			row + 10
		}
		if !resolved {
			{ x, y }
		} else if kind == 1 {
			{
				x: if upper {
					-5
				} else {
					11
				},
				y,
			}
		} else {
			{
				x,
				y: if upper {
					y - 3.5
				} else {
					y + 3.5
				},
			}
		}
	}
	sizes = indices.map(
		|i| {
			width: if i < count {
				12.F64
			} else {
				18
			},
			height: 16.F64,
		},
	)
	actual = Overlap.remove(indices.map(|i| make(i, False)), sizes, 1)
	if actual != indices.map(|i| make(i, True)) {
		crash "isolated pairs moved along the wrong axis or changed order"
	}
	{}
}

# A column with four boxes per group exercises both a chain of
# consecutive merges and the original solver in shuffled source order.
# Each group must move exactly as it does on its own.
check_groups : List(U8) -> {}
check_groups = |bytes| {
	order = match byte_at(bytes, 0) % 3 {
		0 => [0.U64, 1, 2, 3]
		1 => [3.U64, 2, 1, 0]
		_ => [2.U64, 0, 3, 1]
	}
	var $points = []
	var $sizes = []
	var $expected = []
	for group in 0.U64..<5 {
		points = order.map(|i| { x: (i % 2).to_f64() * 3, y: group.to_f64() * 192 + i.to_f64() * 7 })
		sizes = order.map(|i| { width: 24.F64, height: 14 + (byte_at(bytes, 1 + group * 4 + i) % 6).to_f64() })
		$points = $points.concat(points)
		$sizes = $sizes.concat(sizes)
		$expected = $expected.concat(Overlap.remove(points, sizes, 1))
	}
	if Overlap.remove($points, $sizes, 1) != $expected {
		crash "separate groups in a column changed each other's projection"
	}
	{}
}

# Each row pushes its boxes apart by the same amount. After that
# move each column has only eight boxes, small enough to compare
# with the full solver in the same source order.
check_columns : List(U8) -> {}
check_columns = |bytes| {
	stride = 1 + 2 * (byte_at(bytes, 1) % 8).to_u64()
	height = 12.F64 + (byte_at(bytes, 2) % 30).to_f64() / 10
	points = List.repeat({}, 16).map_with_index(
		|_, i| {
			j = i * stride % 16
			{ x: (j % 2).to_f64() * 18, y: (j // 2).to_f64() * height }
		},
	)
	# At most 6.9 units of vertical overlap between rows keeps
	# the horizontal move of seven units confined to each row.
	mixed = byte_at(bytes, 0) % 2 == 0
	size_at = |p| {
		row = (p.y / height + 0.5).to_u64_wrap()
		{
			width: 24.F64,
			height: if mixed {
				14.F64 + (byte_at(bytes, 3 + row) % 40).to_f64() / 10
			} else {
				16
			},
		}
	}
	moved = Overlap.remove(points, points.map(size_at), 1)
	for x in [0.F64, 18] {
		column = points.keep_if(|p| p.x == x)
		expected = Overlap.remove(column, column.map(size_at), 1)
		dx = if x == 0 {
			-3.5.F64
		} else {
			3.5.F64
		}
		actual = moved.keep_if(|p| p.x == x + dx)
		if actual.map(|p| p.y.to_bits()) != expected.map(|p| p.y.to_bits()) {
			crash "projected column changed a vertical coordinate or source order"
		}
	}
	{}
}

# Compare independently projected groups with their packed layout.
# Vary both axes and include tied centers and fractional coordinates.
check_packed : List(U8) -> {}
check_packed = |bytes| {
	var $points = []
	var $expected = []
	size = { width: 24.F64, height: 16.F64 }
	for group in 0.U64..<6 {
		points = [0.U64, 1, 2, 3].map(
			|i| {
				byte = byte_at(bytes, group * 4 + i)
				{ x: (group % 2).to_f64() * 120 + (byte % 23).to_f64(), y: (group / 2).to_f64() * 112 + (byte % 47).to_f64() / 3 }
			},
		)
		$points = $points.concat(points)
		$expected = $expected.concat(Overlap.remove(points, List.repeat(size, 4), 0))
	}
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	if bits(Overlap.remove($points, List.repeat(size, $points.len()), 0)) != bits($expected) {
		crash "packed groups changed each other's projection"
	}
	{}
}

# Two piles alternate in source order. Only the longer dimension varies
# in each pile, so the exact centers form equally spaced rows or columns.
check_piles : List(U8) -> {}
check_piles = |bytes| {
	n = 16 + (byte_at(bytes, 0) % 16).to_u64()
	ids = List.repeat(0, 2 * n).map_with_index(|_, i| i)
	points = ids.map(|i| { x: (i % 2).to_f64() * 1024, y: 0.F64 })
	sizes = ids.map(
		|i| {
			long = 20.F64 + (byte_at(bytes, i + 1) % 10).to_f64()
			if i % 2 == 0 {
				{ width: 12.F64, height: long }
			} else {
				{ width: long, height: 12.F64 }
			}
		},
	)
	expected = points.map_with_index(
		|p, i| {
			shift = ((i // 2).to_f64() - (n - 1).to_f64() / 2) * 13
			if i % 2 == 0 {
				{ ..p, x: p.x + shift }
			} else {
				{ ..p, y: p.y + shift }
			}
		},
	)
	if Overlap.remove(points, sizes, 1) != expected {
		crash "piled boxes lost their axis, spacing or source order"
	}
	{}
}

# Adding a distant box leaves a pile unchanged and takes the
# mixed-size input through the ordinary pairwise solver. Compare
# exact bits, including the final correction on the vertical axis.
check_mixed_pile : List(U8) -> {}
check_mixed_pile = |bytes| {
	n = 16 + (byte_at(bytes, 0) % 16).to_u64()
	points = List.repeat({ x: -3.73.F64, y: 1.6.F64 }, n)
	gap = if byte_at(bytes, 1) % 2 == 0 {
		1.F64
	} else {
		0.1
	}
	sizes = points.map_with_index(
		|_, i| {
			code = byte_at(bytes, 2 + i)
			v = ((i + code.to_u64()) % 7).to_f64()
			match byte_at(bytes, 1) % 6 {
				2 | 3 => { width: 200, height: 1 + code.to_f64() / 10 }
				4 | 5 => { width: 1 + code.to_f64() / 10, height: 200 }
				_ => { width: 12 + v, height: 18 - v }
			}
		},
	)
	isolated = Overlap.remove(points.append({ x: 4096, y: 4096 }), sizes.append({ width: 1, height: 1 }), gap)
	bits = |ps| ps.map(|p| (p.x.to_bits(), p.y.to_bits()))
	if bits(Overlap.remove(points, sizes, gap)) != bits(isolated.take_first(n)) {
		crash "a distant box changed the projection of a mixed pile"
	}
	{}
}

test = |bytes| {
	check_columns(bytes)
	check_mixed_pile(bytes)
	check_piles(bytes)
	check_packed(bytes)
	check_pairs(bytes)
	check_groups(bytes)
	n = (byte_at(bytes, 0) % 9).to_u64()
	gap = (byte_at(bytes, 1) % 9).to_f64()
	positions = List.repeat({}, n).map_with_index(
		|_, i| {
			x: (byte_at(bytes, 2 + i * 4) % 41).to_f64() - 20,
			y: (byte_at(bytes, 3 + i * 4) % 41).to_f64() - 20,
		},
	)
	sizes = List.repeat({}, n).map_with_index(
		|_, i| {
			width: (byte_at(bytes, 4 + i * 4) % 13).to_f64(),
			height: (byte_at(bytes, 5 + i * 4) % 13).to_f64(),
		},
	)
	result = Overlap.remove(positions, sizes, gap)
	input_clean = positions.fold_with_index(
		True,
		|outer, a, i|
			positions.fold_with_index(
				outer,
				|ok, b, j| if j <= i {
					ok
				} else {
					sa = sizes.get(i) ?? { width: 0, height: 0 }
					sb = sizes.get(j) ?? { width: 0, height: 0 }
					clear_x = (b.x - a.x).abs() >= (sa.width + sb.width) / 2 + gap
					clear_y = (b.y - a.y).abs() >= (sa.height + sb.height) / 2 + gap
					ok and (clear_x or clear_y)
				},
			),
	)
	clean = result.fold_with_index(
		True,
		|outer, a, i|
			result.fold_with_index(
				outer,
				|ok, b, j| if j <= i {
					ok
				} else {
					sa = sizes.get(i) ?? { width: 0, height: 0 }
					sb = sizes.get(j) ?? { width: 0, height: 0 }
					clear_x = (b.x - a.x).abs() >= (sa.width + sb.width) / 2 + gap - 0.000000001
					clear_y = (b.y - a.y).abs() >= (sa.height + sb.height) / 2 + gap - 0.000000001
					ok and (clear_x or clear_y)
				},
			),
	)
	stable = Overlap.remove(result, sizes, gap) == result
	deterministic = Overlap.remove(positions, sizes, gap) == result
	unchanged = if input_clean {
		result.map(|p| (p.x.to_bits(), p.y.to_bits())) == positions.map(|p| (p.x.to_bits(), p.y.to_bits()))
	} else {
		True
	}
	# Permute a grid and vary box sizes. Every pair must still be
	# separated, with the exact original bits in source order.
	grid = positions.map_with_index(
		|_, i| {
			cell = (i * 5 + (byte_at(bytes, 1) % 9).to_u64()) % 9
			{ x: (cell % 3).to_f64() * (12 + gap), y: (cell // 3).to_f64() * (12 + gap) }
		},
	)
	if Overlap.remove(grid, sizes, gap) != grid {
		crash "overlap removal moved a shuffled grid"
	}
	if result.len() != positions.len() {
		crash "overlap removal violated index alignment"
	} else if !clean {
		crash "overlap removal left overlapping boxes"
	} else if !stable {
		crash "overlap removal was not idempotent"
	} else if !deterministic {
		crash "overlap removal was not deterministic"
	} else if !unchanged {
		crash "overlap removal moved an already-separated placement"
	} else {
		Fuzz.keep
	}
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "shuffled rows of unequal heights", revision: "1", make: || [4, 3, 19, 0, 39, 20, 17, 31, 2, 3, 38] }),
		Fuzz.example({ name: "shuffled rows with decimal spacing", revision: "1", make: || [3, 6, 1] }),
		Fuzz.example({ name: "rounded heights and gap", revision: "1", make: || [15, 3, 7, 61, 4, 66, 100, 3] }),
		Fuzz.example({ name: "mixed axes at one center", revision: "1", make: || [11, 1] }),
		Fuzz.example({ name: "alternating horizontal and vertical piles", revision: "1", make: || [15, 1, 9, 2, 8] }),
		Fuzz.example({ name: "packed groups", revision: "1", make: || [0, 10, 25, 15, 65, 8, 130, 81] }),
		Fuzz.example({ name: "shuffled column groups", revision: "1", make: || [2, 3, 2, 0, 1, 5, 1, 4, 2] }),
		Fuzz.example({ name: "vertical pairs", revision: "1", make: || [7] }),
		Fuzz.example({ name: "mixed pair directions", revision: "1", make: || [0, 0, 1, 2, 1, 2, 0, 0, 2, 1] }),
	],
	name: "graph-layout-overlap",
	generator: Fuzz.list(Fuzz.u8, 40),
	test,
	show: |input| Str.inspect(input),
})
