import LabelStrip
import RouteSort
import Geom
import LayeredFlowGraph
import LayeredFlowPlace
import LayeredFlow

## Geometric endpoint-label packing. Measured label rectangles extend node
## margins before balancing and routing, rather than becoming extra layers.
LayeredFlowLabels :: {}.{
	LabelSize : { width : F64, height : F64 }
	Ends : { from : [None, Some(LabelSize)], to : [None, Some(LabelSize)] }
	Part : { edge : U64, from : Bool, along : F64, cross : F64 }
	Cell : { port : LayeredFlowGraph.Port, along : F64, cross : F64, thickness : F64, parts : List(Part) }
	PlacedCell : { cell : Cell, box : Geom.Rect }
	Placement : { point : Geom.Point, port : Geom.Point }
	EndPlacements : { from : [None, Some(Placement)], to : [None, Some(Placement)] }

	## ELK EndLabelPreprocessor: gather each port's padded head/tail labels,
	## select their smart side, then union their rectangles into node margins.
	## Internal model coordinates always read left to right. Only dimensions,
	## never oracle positions, participate in this production phase.
	margins : LayeredFlowGraph.Model, U64, List(Ends) -> LayeredFlowGraph.Model
	margins = |model, g, labels| {
		vertical = LayeredFlow.vertical(LayeredFlowGraph.graph(model, g).direction)
		if labels.all(|ends| ends.from == None and ends.to == None) {
			return model
		}
		var $model = model
		spacing = LayeredFlowGraph.graph(model, g).spacing
		for layer in LayeredFlowGraph.graph(model, g).layers {
			for index in layer {
				node = LayeredFlowGraph.node($model, index)
				if node.kind == Normal {
					var $margin = node.margin
					for placed in LayeredFlowLabels.node_cells($model, node, labels, vertical, spacing.edge_label, spacing.label_label * 2) {
						box = placed.box
						$margin = { top: $margin.top.max(-box.y), left: $margin.left.max(-box.x), right: $margin.right.max(box.x + box.width - node.width), bottom: $margin.bottom.max(box.y + box.height - node.height) }
					}
					$model = LayeredFlowGraph.set_node($model, index, { ..node, margin: $margin })
				}
			}
		}
		$model
	}

	node_cells : LayeredFlowGraph.Model, LayeredFlowGraph.Node, List(Ends), Bool, F64, F64 -> List(PlacedCell)
	node_cells = |model, node, labels, vertical, edge_label, label_label| {
		var $cells = List.with_capacity(node.ports.len())
		for p in node.ports {
			port = LayeredFlowGraph.port(model, p)
			var $along = 0.0
			var $cross = 0.0
			var $thickness = 0.0
			var $parts = List.with_capacity(port.outgoing.len() + port.incoming.len())
			for k in 0..<(port.outgoing.len() + port.incoming.len()) {
				e = if k < port.outgoing.len() {
					port.outgoing.get(k) ?? crash "missing outgoing edge"
				} else {
					port.incoming.get(k - port.outgoing.len()) ?? crash "missing incoming edge"
				}
				edge = LayeredFlowGraph.edge(model, e)
				ends = labels.get(edge.origin) ?? { from: None, to: None }
				is_from = (edge.source == p) != edge.reversed
				maybe_size = if is_from {
					ends.from
				} else {
					ends.to
				}
				match maybe_size {
					None => {}
					Some(size) => {
						$along = $along.max(
							if vertical {
								size.height
							} else {
								size.width
							},
						)
						$cross = $cross + (
							if vertical {
								size.width
							} else {
								size.height
							}
						)
						$thickness = $thickness.max(edge.thickness)
						$parts = $parts.append({
							edge: edge.origin,
							from: is_from,
							along: if vertical {
								size.height
							} else {
								size.width
							},
							cross: if vertical {
								size.width
							} else {
								size.height
							},
						})
					}
				}
			}
			if $along > 0 or $cross > 0 {
				$cells = $cells.append({ port, along: $along, cross: $cross, thickness: $thickness, parts: $parts })
			}
		}
		if $cells.is_empty() {
			return []
		}
		var $placed = List.with_capacity($cells.len())
		for side in [North, East, South, West] {
			first = $placed.len()
			pair = $cells.count_if(|cell| cell.port.side == side) == 2
			for cell in $cells {
				if cell.port.side == side {
					c = $placed.len() - first
					above = pair and (
						if side == North or side == East {
							c == 0
						} else {
							c == 1
						}
					)
					gap = cell.thickness + edge_label
					anchor_x = cell.port.x + cell.port.anchor_x
					anchor_y = cell.port.y + cell.port.anchor_y
					cross_low = if above {
						anchor_y - gap - cell.cross
					} else {
						anchor_y + gap
					}
					along_low = if above {
						anchor_x - gap - cell.along
					} else {
						anchor_x + gap
					}
					box = match side {
						East => { x: node.width + node.margin.right + edge_label, y: cross_low, width: cell.along, height: cell.cross }
						West => { x: -node.margin.left - edge_label - cell.along, y: cross_low, width: cell.along, height: cell.cross }
						North => { x: along_low, y: -node.margin.top - edge_label - cell.cross, width: cell.along, height: cell.cross }
						South => { x: along_low, y: node.height + node.margin.bottom + edge_label, width: cell.along, height: cell.cross }
						Undefined => { x: 0, y: 0, width: 0, height: 0 }
					}
					$placed = $placed.append({ cell, box })
				}
			}
		}
		if $placed.len() < 2 {
			$placed
		} else {
			LayeredFlowLabels.strip($placed, node, edge_label, label_label, vertical)
		}
	}

	Key : { key : F64, index : U64 }

	## Keep the port order at equal coordinates. Most port lists already
	## follow the side in ascending order.
	sort : List(Key) -> List(Key)
	sort = |keys| {
		first = keys.first() ?? return keys
		var $ordered = True
		var $reverse = True
		var $ties = False
		var $previous = first.key
		for i in 1..<keys.len() {
			entry = keys.get(i) ?? crash "missing label key"
			$ordered = $ordered and entry.key >= $previous
			$reverse = $reverse and entry.key <= $previous
			if !$ordered and !$reverse {
				break
			}
			$ties = $ties or entry.key == $previous
			$previous = entry.key
		}
		if $ordered {
			return keys
		}
		if $reverse {
			if !$ties {
				return keys.rev()
			}
			# Reverse runs without reversing ties within each run.
			var $sorted = List.with_capacity(keys.len())
			var $end = keys.len()
			while $end > 0 {
				var $start = $end - 1
				last = keys.get($start) ?? crash "missing descending key"
				while $start > 0 and (keys.get($start - 1) ?? crash "missing earlier key").key == last.key {
					$start = $start - 1
				}
				for i in $start..<$end {
					$sorted = $sorted.append(keys.get(i) ?? crash "missing tied key")
				}
				$end = $start
			}
			return $sorted
		}
		# Coordinate sorting preserves the order of ties, including
		# both signs of zero. Carry the cell index through unchanged.
		RouteSort.by_value(keys.map(|entry| entry.key)).map(|i| keys.get(i) ?? crash "missing label key")
	}

	## Pack each side independently, then put the cells back in port order.
	strip : List(PlacedCell), LayeredFlowGraph.Node, F64, F64, Bool -> List(PlacedCell)
	strip = |cells, node, edge_label, gap, vertical| {
		var $result = cells
		for side in (
			if vertical {
				[East, West]
			} else {
				[North, South]
			}
		) {
			var $keys = List.with_capacity(cells.count_if(|entry| entry.cell.port.side == side))
			for index in 0..<cells.len() {
				cell = cells.get(index) ?? crash "missing label cell"
				if cell.cell.port.side == side {
					$keys = $keys.append({
						key: if vertical {
							cell.box.y
						} else {
							cell.box.x
						},
						index,
					})
				}
			}
			order = LayeredFlowLabels.sort($keys)
			if order.len() > 1 {
				boxes = order.map(
					|key| {
						box = (cells.get(key.index) ?? crash "missing label cell").box
						if vertical {
							{ low: key.key, high: key.key + box.height, depth: box.width }
						} else {
							{ low: key.key, high: key.key + box.width, depth: box.height }
						}
					},
				)
				offsets = LabelStrip.offsets(boxes, gap)
				for i in 0..<order.len() {
					key = order.get(i) ?? crash "missing cell key"
					current = cells.get(key.index) ?? crash "missing label cell"
					depth = (boxes.get(i) ?? crash "missing label box").depth
					offset = offsets.get(i) ?? crash "missing strip offset"
					box = match side {
						East => { ..current.box, x: node.width + node.margin.right + edge_label + offset }
						West => { ..current.box, x: -node.margin.left - edge_label - depth - offset }
						North => { ..current.box, y: -node.margin.top - edge_label - depth - offset }
						South => { ..current.box, y: node.height + node.margin.bottom + edge_label + offset }
						Undefined => current.box
					}
					$result = $result.set(key.index, { ..current, box }) ?? []
				}
			}
		}
		$result
	}

	placements : LayeredFlowGraph.Model, List(Ends) -> List(EndPlacements)
	placements = |placed, labels| {
		if labels.all(|ends| ends.from == None and ends.to == None) {
			return List.repeat({ from: None, to: None }, labels.len())
		}
		# Reconstruct the same local cells from port-only margins; the placed
		# model already includes the expanded margins and must not add them twice.
		var $port_model = placed
		for g in LayeredFlow.bottom_up(placed) {
			$port_model = LayeredFlowPlace.margins($port_model, g)
		}
		model = $port_model
		bases = LayeredFlow.origins(model)
		places = LayeredFlow.placements(model, bases)
		var $result = List.repeat({ from: None, to: None }, labels.len())
		for node in model.nodes {
			if node.kind == Normal {
				spacing = LayeredFlowGraph.graph(model, node.graph).spacing
				vertical = LayeredFlow.vertical(LayeredFlowGraph.graph(model, node.graph).direction)
				base = bases.get(node.graph) ?? { x: 0, y: 0 }
				place = places.get(node.graph) ?? { direction: Right, dx: 0, dy: 0 }
				world = |point| LayeredFlow.place_point(place, { x: base.x + node.x + point.x, y: base.y + node.y + point.y })
				for cell in LayeredFlowLabels.node_cells(model, node, labels, vertical, spacing.edge_label, spacing.label_label * 2) {
					var $cross = 0.0
					for part in cell.cell.parts {
						along = if cell.cell.port.side == West {
							cell.box.width - part.along / 2
						} else {
							part.along / 2
						}
						point = world({ x: cell.box.x + along, y: cell.box.y + $cross + part.cross / 2 })
						port = world({ x: cell.cell.port.x + cell.cell.port.anchor_x, y: cell.cell.port.y + cell.cell.port.anchor_y })
						value = Some({ point, port })
						current = $result.get(part.edge) ?? crash "source-aligned label edge"
						$result = $result.set(
							part.edge,
							if part.from {
								{ ..current, from: value }
							} else {
								{ ..current, to: value }
							},
						) ?? []
						$cross = $cross + part.cross
					}
				}
			}
		}
		$result
	}
}

## Descending keys can reverse directly only when no pair ties.
expect {
	keys = [{ key: 3.F64, index: 0.U64 }, { key: 2, index: 1 }, { key: 2, index: 2 }, { key: 1, index: 3 }]
	LayeredFlowLabels.sort(keys).map(|k| k.index) == [3, 1, 2, 0]
		and LayeredFlowLabels.sort(keys.drop_first(2)).map(|k| k.index) == [3, 2]
}

## A distant coordinate sends a descending group with ties through
## the clustered-coordinate path. Each tied pair retains port order.
expect {
	keys = List.repeat(0, 512).map_with_index(
		|_, i| { key: ((511 - i) // 2).to_f64(), index: i },
	).append({ key: 1e30, index: 512 })
	order = LayeredFlowLabels.sort(keys)
	order.map_with_index(
		|entry, i| if i == 512 {
			entry.index == i
		} else {
			entry.index == 510 - 2 * (i // 2) + i % 2
		},
	).all(|ordered| ordered)
}
