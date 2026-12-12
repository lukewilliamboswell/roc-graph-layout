#!/usr/bin/env roc
app [main!] {
	fixtures: "fixtures/main.roc",
	layout: "../package/main.roc",
	pf: platform "platform/main.roc",
}

import pf.Measure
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
		_ = Measure.start!({})
		result = Tree.layout(tree, Tree.default_settings)
		observation = match result {
			Ok(value) => List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.depths)
			Err(problems) => List.len(problems)
		}
		Measure.finish!(observation)
	} else if family == "tree_radial" {
		tree = Generators.tree(fixture, n)
		_ = Measure.start!({})
		result = Tree.layout_radial(tree, Tree.default_radial_settings)
		observation = match result {
			Ok(value) => List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.depths)
			Err(problems) => List.len(problems)
		}
		Measure.finish!(observation)
	} else if family == "layered_grouped" {
		GroupedBench.run!(graph, fixture, operation, seed)
	} else if family == "layered" {
		input = { ..Layered.default_input, graph }
		if operation == "unguided" {
			# Reuse the straight layout's positions without its layer guides.
			placed = match Layered.layout(input, { ..Layered.default_settings, routing: Straight }, Layered.default_run) {
				Ok(result) => result.layout.positions
				Err(_) => crash "invalid unguided placement"
			}
			route_input = { ..Route.default_input, graph, positions: placed }
			_ = Measure.start!({})
			match Route.layout(route_input, Route.default_settings) {
				Ok(result) => {
					measured = Measure.finish!(result.layout.routes.len())
					if fixture == "dense" and source == "generated" {
						RouteCases.check_dense(route_input, result.layout.routes)
					}
					measured
				}
				Err(_) => crash "invalid unguided route input"
			}
		} else if operation.starts_with("hints_") {
			s = Generators.hinted_layout(graph, operation)
			_ = Measure.start!({})
			result = Layered.layout_prepared(s.prepared, s.args)
			Measure.finish!(result.layout.positions.len() + result.layout.routes.len() + result.layers.len())
		} else if operation.starts_with("prepare_") {
			s = Generators.chain_metadata(graph, operation)
			_ = Measure.start!({})
			match Layered.prepare(s.input, s.settings) {
				Ok(_) => Measure.finish!(1)
				Err(_) => crash "invalid chain metadata"
			}
		} else if operation == "prepared_layout" {
			match Layered.prepare(input, Layered.default_settings) {
				Err(problems) => {
					_ = Measure.start!({})
					Measure.finish!(List.len(problems))
				}
				Ok(prepared) => {
					_ = Measure.start!({})
					result = Layered.layout_prepared(prepared, Layered.default_run)
					Measure.finish!(result.layout.positions.len() + result.layout.routes.len() + result.layers.len())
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
			_ = Measure.start!({})
			result = Layered.layout(input, settings, Layered.default_run)
			observation = match result {
				Ok(value) => value.layout.positions.len() + value.layout.routes.len() + value.layers.len()
				Err(problems) => List.len(problems)
			}
			Measure.finish!(observation)
		}
	} else if family == "circular" {
		_ = Measure.start!({})
		result = Graph.layout_circular(graph, Graph.default_circular_settings)
		observation = match result {
			Ok(value) => List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.order)
			Err(problems) => List.len(problems)
		}
		Measure.finish!(observation)
	} else if family == "force" {
		hinted = operation == "hinted_zero" or operation == "hinted_one"
		args = {
			seed: seed.to_u32_wrap(),
			hints: if hinted {
				List.repeat({ x: 0, y: 0 }, graph.nodes.len())
			} else {
				[]
			},
		}
		settings = {
			..ForceLayout.force_defaults,
			max_iterations: if operation == "hinted_zero" or operation == "place_zero" {
				0
			} else {
				1
			},
		}
		if operation == "place_prepared" or operation == "place_zero" or operation == "prepare_and_place" or hinted {
			if operation == "prepare_and_place" {
				_ = Measure.start!({})
			}
			match ForceLayout.prepare_force(graph, settings) {
				Err(_) => crash "invalid force benchmark input"
				Ok(prepared) => {
					if operation != "prepare_and_place" {
						_ = Measure.start!({})
					}
					result = ForceLayout.place_force(prepared, args)
					Measure.finish!(result.positions.len() + result.components.len() + result.convergence.iterations)
				}
			}
		} else {
			_ = Measure.start!({})
			result = ForceLayout.layout_force(graph, settings, { ..ForceLayout.force_default_run, seed: seed.to_u32_wrap() })
			observation = match result {
				Ok(value) => List.len(value.layout.positions) + List.len(value.layout.routes) + value.convergence.iterations
				Err(problems) => List.len(problems)
			}
			Measure.finish!(observation)
		}
	} else if family == "stress" {
		pivot_count : U64
		pivot_count = n.min(16)
		settings = {
			..StressLayout.stress_defaults,
			mode: if operation == "exact_placement" or operation == "exact" or operation == "prepare_exact" {
				Exact
			} else {
				Pivots(pivot_count)
			},
			max_iterations: 1,
		}
		if operation == "prepare_exact" {
			_ = Measure.start!({})
			match StressLayout.prepare_stress(graph, settings) {
				Ok(_) => Measure.finish!(1)
				Err(_) => crash "invalid exact stress input"
			}
		} else if operation == "exact_placement" {
			_ = Measure.start!({})
			match StressLayout.prepare_stress(graph, settings) {
				Ok(prepared) => Measure.finish!(StressLayout.place_stress(prepared, StressLayout.stress_default_run).positions.len())
				Err(_) => crash "invalid stress input"
			}
		} else if operation == "place_prepared" {
			match StressLayout.prepare_stress(graph, settings) {
				Err(problems) => {
					_ = Measure.start!({})
					Measure.finish!(List.len(problems))
				}
				Ok(prepared) => {
					_ = Measure.start!({})
					result = StressLayout.place_stress(prepared, { ..StressLayout.stress_default_run, seed: seed.to_u32_wrap() })
					Measure.finish!(result.positions.len() + result.components.len() + result.convergence.iterations)
				}
			}
		} else {
			_ = Measure.start!({})
			result = StressLayout.layout_stress(graph, settings, { ..StressLayout.stress_default_run, seed: seed.to_u32_wrap() })
			observation = match result {
				Ok(value) => List.len(value.layout.positions) + List.len(value.layout.routes) + value.convergence.iterations
				Err(problems) => List.len(problems)
			}
			Measure.finish!(observation)
		}
	} else if family == "radial" {
		_ = Measure.start!({})
		result = RadialLayout.layout_radial(graph, RadialLayout.radial_defaults)
		observation = match result {
			Ok(value) => List.len(value.layout.positions) + List.len(value.layout.routes) + List.len(value.rings)
			Err(problems) => List.len(problems)
		}
		Measure.finish!(observation)
	} else if family == "constrained" and operation == "project" {
		example = Generators.projection(n, fixture)
		settings = { ..Constrained.default_settings, mode: Pivots(1), max_iterations: 0 }
		_ = Measure.start!({})
		result = Constrained.layout(example.input, settings, example.args)
		observation = match result {
			Ok(value) if value.unsatisfied.is_empty() => value.layout.positions.len()
			_ => crash "invalid rule projection"
		}
		Measure.finish!(observation)
	} else if family == "constrained" {
		if operation.starts_with("align_") or operation.starts_with("gap_") {
			s = Generators.path_rules(graph, operation)
			_ = Measure.start!({})
			value = Constrained.layout(s.input, s.settings, Constrained.default_run)
			return Measure.finish!(
				match value {
					Ok(placed) => placed.layout.positions.len() + placed.unsatisfied.len()
					Err(_) => crash "invalid path rules"
				},
			)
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
		_ = Measure.start!({})
		result = Constrained.layout(input, settings, { ..Constrained.default_run, seed: seed.to_u32_wrap() })
		observation = match result {
			Ok(value) => value.layout.positions.len() + value.layout.routes.len() + value.convergence.iterations
			Err(problems) => List.len(problems)
		}
		Measure.finish!(observation)
	} else if family == "overlap" {
		input = Generators.overlap(fixture, n)
		_ = Measure.start!({})
		result = Overlap.remove(input.positions, input.sizes, input.gap)
		Measure.finish!(result.len())
	} else if family == "pack" {
		boxes = Generators.boxes(fixture, n)
		_ = Measure.start!({})
		result = Pack.pack(boxes, Pack.default_settings)
		Measure.finish!(result.positions.len() + result.bounds.width.to_u64_wrap())
	} else if family == "compound" {
		boxes = List.repeat({ width: 24, height: 16 }, n)
		children = List.repeat(0, n).map_with_index(|_, i| Node(i))
		root = Group({ children, algorithm: Rows({ gap: 4 }), insets: Compound.uniform_insets(16), header: None, min_width: 0, min_height: 0 })
		input = { ..Compound.default_input, graph: { nodes: boxes, edges: [] }, root }
		_ = Measure.start!({})
		result = Compound.layout(input, Compound.default_run)
		observation = match result {
			Ok(value) => value.layout.positions.len() + value.groups.len()
			Err(problems) => problems.len()
		}
		Measure.finish!(observation)
	} else if family == "metrics_separation" {
		boxes = Generators.separation(fixture, n)
		_ = Measure.start!({})
		Measure.finish!(Metrics.separation_violations(boxes.positions, boxes.sizes, 0))
	} else if family == "metrics_stress" {
		positions = if fixture.ends_with("_edges") {
			Generators.positions("grid", graph.nodes.len())
		} else {
			Generators.positions(fixture, n)
		}
		_ = Measure.start!({})
		score = Metrics.stress(graph, positions, 40)
		Measure.finish!(score.to_u64_wrap())
	} else if family == "route" {
		input = RouteCases.make(fixture, n)
		settings = match operation {
			"no_refinement" => { ..Route.default_settings, max_sweeps: 0 }
			"no_penalty" => { ..Route.default_settings, shared_path_penalty: 0 }
			"no_gap" => { ..Route.default_settings, edge_gap: 0 }
			"run" => Route.default_settings
			_ => crash "unknown routing operation"
		}
		_ = Measure.start!({})
		match Route.layout(input, settings) {
			Ok(value) => {
				measured = Measure.finish!(value.layout.routes.len() + value.layout.positions.len())
				if fixture == "loop_blocked" or fixture == "loop_clear" {
					RouteCases.check_loops(input, value.layout.routes)
				} else if fixture.starts_with("jog_") {
					RouteCases.check_jogs(input, value.layout.routes)
				}
				measured
			}
			Err(_) => crash "invalid route benchmark input"
		}
	} else {
		routes = Generators.routes(fixture, n)
		_ = Measure.start!({})
		value = if family == "metrics_bends" {
			Metrics.bends(routes)
		} else {
			Metrics.crossings(routes)
		}
		Measure.finish!(value)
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
	m = if family == "metrics_separation" or (family == "constrained" and operation == "project") {
		0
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
			\\,"family":"${family}","operation":"${operation}","fixture":"${fixture}","n":${n.to_str()},"m":${m.to_str()},"digest":${Str.count_utf8_bytes(telemetry).to_str()}}
		],
		"",
	)
	Stdout.line!(line)
}
