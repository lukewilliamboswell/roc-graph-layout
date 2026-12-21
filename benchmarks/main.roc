#!/usr/bin/env roc
app [main!] {
	fixtures: "fixtures/main.roc",
	layout: "../package/main.roc",
	pf: platform "platform/main.roc",
}

import pf.Measure
import GeometryHash
import CompoundCases
import pf.Stdout
import layout.Compound
import layout.Constrained
import layout.ForceLayout
import layout.Graph
import layout.Layered
import layout.Metrics
import layout.Overlap
import layout.Pack
import layout.RadialLayout
import layout.Route
import layout.StressLayout
import layout.Tree
import fixtures.Embedded
import Generators
import GroupedBench
import RouteCases

arg_at = |args, index, fallback| args.get(index) ?? fallback

parse_u64 = |text, fallback| match U64.from_str(text) {
	Ok(value) => value
	Err(_) => fallback
}

graph_for = |source, fixture, n, seed| if source == "embedded" {
	Embedded.get(fixture)
} else {
	Generators.graph(fixture, n, seed)
}

run_case! = |family, operation, source, fixture, n, seed| {
	graph = graph_for(source, fixture, n, seed)
	if family == "tree_tidy" {
		tree = Generators.tree(fixture, n)
		_ = Measure.start!()
		result = Tree.layout(tree, Tree.default_settings)
		match result {
			Ok(value) => GeometryHash.layout(Measure.finish!(List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.depths)), value.layout)
			Err(_) => crash "valid layout benchmark input was rejected"
		}
	} else if family == "tree_radial" {
		tree = Generators.tree(fixture, n)
		_ = Measure.start!()
		result = Tree.layout_radial(tree, Tree.default_radial_settings)
		match result {
			Ok(value) => GeometryHash.layout(Measure.finish!(List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.depths)), value.layout)
			Err(_) => crash "valid layout benchmark input was rejected"
		}
	} else if family == "layered_grouped" {
		GroupedBench.run!(graph, fixture, operation, seed)
	} else if family == "layered" {
		input = { ..Layered.default_input, graph }
		if fixture == "label_span" {
			labeled = Generators.label_span(graph, n, operation)
			settings = { ..Layered.default_settings, routing: Straight, node_gap: 0 }
			_ = Measure.start!()
			match Layered.layout(labeled, settings, Layered.default_run) {
				Ok(result) => GeometryHash.points(Measure.finish!(result.label_anchors.len()), result.label_anchors)
				Err(_) => crash "invalid label input"
			}
		} else if fixture == "order_span" {
			invalid = { ..input, order_constraints: [{ before: 0, after: 1 }] }
			_ = Measure.start!()
			Measure.finish!(Generators.reject_order(invalid, operation == "reject_exact"))
		} else if operation == "unguided" {
			# Reuse the straight layout's positions without its layer guides.
			placed = match Layered.layout(input, { ..Layered.default_settings, routing: Straight }, Layered.default_run) {
				Ok(result) => result.layout.positions
				Err(_) => crash "invalid unguided placement"
			}
			route_input = { ..Route.default_input, graph, positions: placed }
			_ = Measure.start!()
			match Route.layout(route_input, Route.default_settings) {
				Ok(result) => {
					measured = GeometryHash.layout(Measure.finish!(result.layout.routes.len()), result.layout)
					if fixture == "dense" and source == "generated" {
						RouteCases.check_dense(route_input, result.layout.routes)
					}
					measured
				}
				Err(_) => crash "invalid unguided route input"
			}
		} else if operation.starts_with("hints_") {
			s = Generators.hinted_layout(graph, operation)
			_ = Measure.start!()
			result = Layered.layout_prepared(s.prepared, s.args)
			GeometryHash.layout(Measure.finish!(result.layout.positions.len() + result.layout.routes.len() + result.layers.len()), result.layout)
		} else if operation == "exact_gap" or operation == "exact_gap_control" {
			effort_cap = if operation == "exact_gap" {
				Generators.exact_effort(fixture, graph.nodes.len())
			} else {
				0
			}
			settings = { ..Layered.default_exact_settings, effort_cap, routing: Straight }
			_ = Measure.start!()
			match Layered.prepare_exact(input, settings) {
				Ok(_) => Measure.finish!(1)
				Err(_) => crash "invalid exact gap input"
			}
		} else if operation.starts_with("prepare_") {
			s = Generators.preparation(graph, operation)
			_ = Measure.start!()
			match Layered.prepare(s.input, s.settings) {
				Ok(_) => Measure.finish!(1)
				Err(_) => crash "invalid chain metadata"
			}
		} else if operation == "prepared_layout" {
			match Layered.prepare(input, Layered.default_settings) {
				Err(_) => crash "valid benchmark input failed preparation"
				Ok(prepared) => {
					_ = Measure.start!()
					result = Layered.layout_prepared(prepared, Layered.default_run)
					GeometryHash.layout(Measure.finish!(result.layout.positions.len() + result.layout.routes.len() + result.layers.len()), result.layout)
				}
			}
		} else {
			# `straight` skips orthogonal routing, `sweepless` routes without
			# improvement sweeps, and `average` orders by average neighbor position
			# without routing.
			settings = if operation == "straight" {
				{ ..Layered.default_settings, routing: Straight }
			} else if operation == "sweepless" {
				{ ..Layered.default_settings, routing: Orthogonal({ ..Route.default_settings, max_sweeps: 0 }) }
			} else if operation == "average" {
				{ ..Layered.default_settings, routing: Straight, ordering: Average }
			} else {
				Layered.default_settings
			}
			_ = Measure.start!()
			result = Layered.layout(input, settings, Layered.default_run)
			match result {
				Ok(value) => GeometryHash.layout(Measure.finish!(value.layout.positions.len() + value.layout.routes.len() + value.layers.len()), value.layout)
				Err(_) => crash "valid layout benchmark input was rejected"
			}
		}
	} else if family == "circular" {
		_ = Measure.start!()
		result = Graph.layout_circular(graph, Graph.default_circular_settings)
		match result {
			Ok(value) => GeometryHash.layout(Measure.finish!(List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.order)), value.layout)
			Err(_) => crash "valid layout benchmark input was rejected"
		}
	} else if family == "force" {
		hinted = operation.starts_with("hinted_")
		args = {
			seed: seed.to_u32_wrap(),
			hints: if hinted {
				Generators.force_hints(graph.nodes.len(), operation)
			} else {
				[]
			},
		}
		settings = {
			..ForceLayout.force_defaults,
			pins: Generators.force_pins(args.hints, operation),
			opening_angle: if operation.ends_with("_exact") {
				0
			} else {
				ForceLayout.force_defaults.opening_angle
			},
			max_iterations: if operation == "hinted_zero" or operation == "place_zero" {
				0
			} else if operation == "hinted_budget" {
				n
			} else {
				1
			},
		}
		if operation == "place_prepared" or operation == "place_zero" or operation == "prepare_and_place" or hinted {
			if operation == "prepare_and_place" {
				_ = Measure.start!()
			}
			match ForceLayout.prepare_force(graph, settings) {
				Err(_) => crash "invalid force benchmark input"
				Ok(prepared) => {
					if operation != "prepare_and_place" {
						_ = Measure.start!()
					}
					result = ForceLayout.place_force(prepared, args)
					GeometryHash.points(Measure.finish!(result.positions.len() + result.components.len() + result.convergence.iterations), result.positions)
				}
			}
		} else {
			_ = Measure.start!()
			result = ForceLayout.layout_force(graph, settings, { ..ForceLayout.force_default_run, seed: seed.to_u32_wrap() })
			match result {
				Ok(value) => GeometryHash.layout(Measure.finish!(List.len(value.layout.positions) + List.len(value.layout.routes) + value.convergence.iterations), value.layout)
				Err(_) => crash "valid layout benchmark input was rejected"
			}
		}
	} else if family == "stress" {
		settings = Generators.stress_settings(operation, n)
		if operation.starts_with("prepare_") {
			_ = Measure.start!()
			match StressLayout.prepare_stress(graph, settings) {
				Ok(_) => Measure.finish!(1)
				Err(_) => crash "invalid stress preparation"
			}
		} else if operation == "exact_placement" or operation == "exact_five" {
			_ = Measure.start!()
			match StressLayout.prepare_stress(graph, settings) {
				Ok(prepared) => {
					result = StressLayout.place_stress(prepared, StressLayout.stress_default_run)
					GeometryHash.points(Measure.finish!(result.positions.len()), result.positions)
				}
				Err(_) => crash "invalid stress input"
			}
		} else if operation == "place_prepared" or operation == "exact_pinned" {
			match StressLayout.prepare_stress(graph, settings) {
				Err(_) => crash "valid benchmark input failed preparation"
				Ok(prepared) => {
					_ = Measure.start!()
					result = StressLayout.place_stress(prepared, { ..StressLayout.stress_default_run, seed: seed.to_u32_wrap() })
					sample = Measure.finish!(result.positions.len() + result.components.len() + result.convergence.iterations)
					if operation == "exact_pinned" {
						if result.convergence != { iterations: 1, converged: True } or result.positions.len() != n {
							crash "fixed layout did not settle in one step"
						}
						for pin in settings.pins {
							if result.positions.get(pin.node) != Ok({ x: pin.x, y: pin.y }) {
								crash "a pinned node moved"
							}
						}
					}
					GeometryHash.points(sample, result.positions)
				}
			}
		} else {
			_ = Measure.start!()
			result = StressLayout.layout_stress(graph, settings, { ..StressLayout.stress_default_run, seed: seed.to_u32_wrap() })
			match result {
				Ok(value) => GeometryHash.layout(Measure.finish!(List.len(value.layout.positions) + List.len(value.layout.routes) + value.convergence.iterations), value.layout)
				Err(_) => crash "valid layout benchmark input was rejected"
			}
		}
	} else if family == "radial" {
		_ = Measure.start!()
		result = RadialLayout.layout_radial(graph, RadialLayout.radial_defaults)
		match result {
			Ok(value) => GeometryHash.layout(Measure.finish!(List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.rings)), value.layout)
			Err(_) => crash "valid layout benchmark input was rejected"
		}
	} else if family == "constrained" and operation == "validate" {
		sample = Generators.validation(n, fixture)
		_ = Measure.start!()
		Measure.finish!(Generators.validate(sample))
	} else if family == "constrained" and operation == "project" {
		example = Generators.projection(n, fixture)
		settings = { ..Constrained.default_settings, mode: Pivots(1), max_iterations: 0 }
		_ = Measure.start!()
		result = Constrained.layout(example.input, settings, example.args)
		match result {
			Ok(value) if value.unsatisfied.is_empty() => GeometryHash.layout(Measure.finish!(value.layout.positions.len()), value.layout)
			_ => crash "invalid rule projection"
		}
	} else if family == "constrained" and operation.starts_with("prepare_pinned_") {
		base = Generators.stress_settings(operation, n)
		settings = { ..Constrained.default_settings, pins: base.pins, mode: base.mode, max_iterations: base.max_iterations }
		_ = Measure.start!()
		match Constrained.prepare({ graph, constraints: [] }, settings) {
			Ok(_) => Measure.finish!(1)
			Err(_) => crash "invalid constrained preparation"
		}
	} else if family == "constrained" {
		if operation.starts_with("fixed_") {
			s = Generators.fixed_path(graph, operation)
			_ = Measure.start!()
			value = Constrained.layout(s.input, s.settings, Constrained.default_run)
			return match value {
				Ok(r) => {
					measured = GeometryHash.layout(Measure.finish!(r.layout.positions.len() + r.unsatisfied.len()), r.layout)
					if !r.unsatisfied.is_empty() or r.layout.positions.len() != n {
						crash "fixed path lost a rule or node"
					}
					if operation.starts_with("fixed_isolated") {
						if r.convergence != { iterations: 1, converged: True } {
							crash "fixed component did not converge"
						}
						for i in 1..<n {
							if r.layout.positions.get(i) != Ok({ x: i.to_f64(), y: 3 }) {
								crash "fixed component moved"
							}
						}
					} else if operation != "fixed_except_one" and (r.convergence != { iterations: 1, converged: True } or !r.layout.positions.all(|p| p.x == 7 and p.y == 3)) {
						crash "fixed coordinates moved"
					}
					measured
				}
				Err(_) => crash "invalid fixed path"
			}
		}
		if operation.starts_with("align_") or operation.starts_with("gap_") {
			s = Generators.path_rules(graph, operation)
			_ = Measure.start!()
			value = Constrained.layout(s.input, s.settings, Constrained.default_run)
			return match value {
				Ok(placed) => GeometryHash.layout(Measure.finish!(placed.layout.positions.len() + placed.unsatisfied.len()), placed.layout)
				Err(_) => crash "invalid path rules"
			}
		}
		input = { graph, constraints: [] }
		settings = {
			..Constrained.default_settings,
			mode: if (operation == "pivots") Pivots(16) else Exact,
			max_iterations: if operation == "zero" {
				0
			} else {
				1
			},
		}
		_ = Measure.start!()
		result = Constrained.layout(input, settings, { ..Constrained.default_run, seed: seed.to_u32_wrap() })
		match result {
			Ok(value) => GeometryHash.layout(Measure.finish!(value.layout.positions.len() + value.layout.routes.len() + value.convergence.iterations), value.layout)
			Err(_) => crash "valid layout benchmark input was rejected"
		}
	} else if family == "overlap" {
		input = Generators.overlap(fixture, n)
		_ = Measure.start!()
		result = Overlap.remove(input.positions, input.sizes, input.gap)
		GeometryHash.points(Measure.finish!(result.len()), result)
	} else if family == "pack" {
		boxes = Generators.boxes(fixture, n)
		_ = Measure.start!()
		result = Pack.pack(boxes, Pack.default_settings)
		GeometryHash.points(Measure.finish!(result.positions.len() + result.bounds.width.to_u64_wrap()), result.positions)
	} else if family == "compound" {
		input = CompoundCases.make(fixture, n)
		_ = Measure.start!()
		result = Compound.layout(input, Compound.default_run)
		match result {
			Ok(value) => {
				sample = Measure.finish!(value.layout.positions.len() + value.groups.len())
				if CompoundCases.counts_groups(fixture) {
					# A chain can have no nodes. Include the outer and inner
					# boxes in preorder so every level contributes to the hash.
					rect_points = |r| [{ x: r.x, y: r.y }, { x: r.width, y: r.height }]
					boxes = value.groups.join_map(|g| rect_points(g.rect).concat(rect_points(g.content)))
					GeometryHash.layout(sample, { ..value.layout, positions: value.layout.positions.concat(boxes) })
				} else {
					GeometryHash.layout(sample, value.layout)
				}
			}
			Err(_) => crash "valid layout benchmark input was rejected"
		}
	} else if family == "metrics_separation" {
		boxes = Generators.separation(fixture, n)
		_ = Measure.start!()
		Measure.finish!(Metrics.separation_violations(boxes.positions, boxes.sizes, 0))
	} else if family == "metrics_stress" {
		positions = if operation == "partial" {
			Generators.partial_positions(n)
		} else if fixture.ends_with("_edges") {
			Generators.positions("grid", graph.nodes.len())
		} else {
			Generators.positions(fixture, n)
		}
		_ = Measure.start!()
		score = Metrics.stress(graph, positions, 40)
		Measure.finish!(score.to_u64_wrap())
	} else if family == "route" and operation == "fan" {
		input = RouteCases.fan(fixture, n)
		_ = Measure.start!()
		match Route.layout(input, RouteCases.fan_settings) {
			Ok(value) => {
				measured = Measure.finish!(value.layout.routes.len())
				RouteCases.check_fan(input, value.layout.routes)
				GeometryHash.layout(measured, value.layout)
			}
			Err(_) => crash "invalid fan fixture"
		}
	} else if family == "route" and operation == "elbow" {
		input = RouteCases.elbows(fixture, n)
		_ = Measure.start!()
		match Route.layout(input, RouteCases.elbow_settings) {
			Ok(value) => {
				measured = Measure.finish!(value.layout.routes.len())
				RouteCases.check_elbows(fixture, input, value.layout.routes)
				GeometryHash.layout(measured, value.layout)
			}
			Err(_) => crash "invalid elbow fixture"
		}
	} else if family == "route" and operation == "stops" {
		input = RouteCases.stops(fixture, n)
		_ = Measure.start!()
		match Route.layout(input, RouteCases.stop_settings) {
			Ok(value) => {
				measured = Measure.finish!(value.layout.routes.len())
				_ = RouteCases.check_stops(fixture, n, value.layout.routes)
				GeometryHash.layout(measured, value.layout)
			}
			Err(_) => crash "valid stops rejected"
		}
	} else if family == "route" and operation == "validate" {
		input = RouteCases.validation(fixture, n)
		_ = Measure.start!()
		problems = Route.validate(input, Route.default_settings)
		measured = Measure.finish!(problems.len())
		expected = if fixture == "blocked" and n > 1 {
			n
		} else {
			0.U64
		}
		if problems.len() != expected {
			crash "unexpected routing validation result"
		}
		measured
	} else if family == "route" {
		input = RouteCases.make(fixture, n)
		settings = match operation {
			"no_refinement" => { ..Route.default_settings, max_sweeps: 0 }
			"no_penalty" => { ..Route.default_settings, shared_path_penalty: 0 }
			"no_gap" => { ..Route.default_settings, edge_gap: 0 }
			"run" => Route.default_settings
			_ => crash "unknown routing operation"
		}
		_ = Measure.start!()
		match Route.layout(input, settings) {
			Ok(value) => {
				measured = GeometryHash.layout(Measure.finish!(value.layout.routes.len() + value.layout.positions.len()), value.layout)
				if fixture.starts_with("opposing_") {
					RouteCases.check_opposing(fixture, input, value)
				}
				if fixture.starts_with("label_rows_") {
					RouteCases.check_label_rows(input, value)
				}
				if fixture.starts_with("groups_") {
					RouteCases.check_groups(fixture, input, value)
				} else if fixture == "loop_blocked" or fixture == "loop_clear" {
					RouteCases.check_loops(input, value.layout.routes)
				} else if fixture.starts_with("portal_align_") {
					RouteCases.check_aligned(fixture, input, value)
				} else if fixture.starts_with("jog_") {
					RouteCases.check_jogs(input, value.layout.routes)
				} else if fixture == "guided_inverted" or fixture == "guided_separate" {
					RouteCases.check_pairs(n, value.layout.routes)
				} else if fixture == "guided_triples" {
					RouteCases.check_joint(n, settings, value.layout.routes)
				} else if fixture.starts_with("guided_staircase_") {
					RouteCases.check_staircase(fixture, n, settings, value.layout.routes)
				}
				measured
			}
			Err(_) => crash "invalid route benchmark input"
		}
	} else if family == "metrics_bends" or family == "metrics_crossings" {
		routes = Generators.routes(fixture, n)
		_ = Measure.start!()
		value = if family == "metrics_bends" {
			Metrics.bends(routes)
		} else {
			Metrics.crossings(routes)
		}
		Measure.finish!(value)
	} else {
		crash "unknown benchmark family: ${family}"
	}
}

main! = |args| {
	family = arg_at(args, 1, "tree_tidy")
	operation = arg_at(args, 2, "one_call")
	source = arg_at(args, 3, "generated")
	fixture = arg_at(args, 4, "chain")
	n = parse_u64(arg_at(args, 5, "1"), 1)
	seed = parse_u64(arg_at(args, 6, "0"), 0)
	telemetry = run_case!(family, operation, source, fixture, n, seed)
	m = if family == "metrics_separation" or (family == "constrained" and (operation == "project" or operation == "validate")) {
		0
	} else if family == "compound" {
		CompoundCases.make(fixture, n).graph.edges.len()
	} else if family == "route" and operation == "stops" {
		1
	} else if family == "route" and fixture.starts_with("depth_") {
		if fixture == "depth_members" or fixture == "depth_empty" {
			0
		} else {
			1
		}
	} else if family == "route" and fixture.starts_with("guided_staircase_") {
		if (fixture.ends_with("_neighbor")) 2 else 1
	} else if family == "route" {
		n
	} else if family == "tree_tidy" or family == "tree_radial" {
		if n > 0 {
			n - 1
		} else {
			0
		}
	} else {
		(graph_for(source, fixture, n, seed)).edges.len()
	}
	line = Str.join_with(
		[
			telemetry,
			\\,"family":"${family}","operation":"${operation}","fixture":"${fixture}","n":${n.to_str()},"m":${m.to_str()}}
		],
		"",
	)
	Stdout.line!(line)
}
