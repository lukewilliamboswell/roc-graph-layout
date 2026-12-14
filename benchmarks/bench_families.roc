app [target] {
	layout: "../package/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Bench
import star.Star
import star.Target
import layout.Compound
import layout.Constrained
import layout.Graph
import layout.Layered
import layout.Metrics
import layout.Overlap
import layout.Pack
import layout.RadialLayout
import layout.Route
import layout.StressLayout
import layout.ForceLayout
import layout.Tree
import Generators
import GeometryHash
import GroupedCases
import RouteCases
import CompoundCases

## Measure public layouts on generated inputs. Size counts nodes for graph
## layouts, steps for guided staircases, edges for other routes and
## crossings, and boxes for packing.
## The constrained binary solve and exact stress placements on graphs
## with shortcuts count reachable pairs. Dense distance preparation
## counts edges, as doubling nodes quadruples the input.
##
##     roc build --opt=speed benchmarks/bench_families.roc --output=families-bench
##     ./families-bench bench --list
##     ./families-bench bench 'circular cycle_chords' --agent
target = Star.suite([
	Bench.workload({ name: "tree tidy star", max_growth: Linear, cases: big, setup: |n| Generators.tree("star", n), run: |t| tree_size(Tree.layout(t, Tree.default_settings)) }),
	Bench.workload({ name: "tree tidy chain", max_growth: Linear, cases: big, setup: |n| Generators.tree("chain", n), run: |t| tree_size(Tree.layout(t, Tree.default_settings)) }),
	Bench.workload({ name: "tree radial chain", max_growth: Linear, cases: big, setup: |n| Generators.tree("chain", n), run: |t| tree_size(Tree.layout_radial(t, Tree.default_radial_settings)) }),
	circular("cycle_chords"),
	circular("star"),
	circular("double_star"),
	circular("parallel_hubs"),
	circular("shuffled_hubs"),
	circular("reverse_hubs"),
	circular("collision_hubs"),
	radial("path"),
	radial("star"),
	radial("disconnected"),
	radial("collision_hubs"),
	grouped("nested star", "star", "one_call", [50, 100, 200, 400, 800], 1),
	grouped("model order", "model_order", "one_call", [12, 24, 48, 96, 192], 1),
	grouped("model order default seed", "model_order", "one_call", [12, 24, 48, 96, 192], 0),
	grouped("mixed labels", "star", "mixed_labels", [51, 101, 201, 401, 801], 0),
	grouped("end labels", "star", "end_labels", [51, 101, 201, 401, 801], 0),
	grouped("label control", "star", "no_labels", [51, 101, 201, 401, 801], 0),
	grouped("incoming ports", "incoming_ports", "no_labels", [65, 129, 257, 513, 1025], 0),
	grouped("reversed ports", "reversed_ports", "no_labels", [65, 129, 257, 513, 1025], 0),
	grouped("parallel ports", "parallel_ports", "no_labels", [65, 129, 257, 513, 1025], 0),
	layout_hints("chain", "none"),
	layout_hints("chain", "reflow"),
	layout_hints("wide", "reflow"),
	layout_hints("wide", "reverse"),
	layout_hints("wide", "hard"),
	layout_hints("wide", "aligned"),
	layout_hints("wide", "opposed"),
	layout_hints("wide", "pairs"),
	layout_hints("wide", "join"),
	layout_hints("wide", "fan"),
	layout_hints("wide", "skip"),
	layout_hints("wide", "zigzag"),
	layout_hints("wide", "diamond"),
	layout_hints("wide", "shuffled_chains"),
	layout_hints("wide", "shuffled_three"),
	layout_hints("wide", "shuffled_five"),
	layout_hints("wide", "shuffled_twelve"),
	layout_hints("wide", "shuffled_thirty_two"),
	layout_hints("wide", "shuffled_sixty_four"),
	layout_hints("edgeless", "reverse"),
	layout_hints("edgeless", "tied"),
	layout_hints("edgeless", "shuffled_positions"),
	layout_hints("wide", "aligned_tree"),
	layout_hints("wide", "opposed_tree"),
	layout_hints("wide", "shuffled_tree"),
	exact_gap("parallel", True),
	exact_gap("parallel", False),
	exact_gap("deep", True),
	exact_gap("deep", False),
	exact_gap("wide", True),
	exact_gap("wide", False),
	exact_gap("repeated", True),
	exact_gap("repeated", False),
	Bench.workload({
		name: "exact repeated placement",
		max_growth: Linear,
		cases: [64.U64, 256, 1024, 4096],
		setup: |n| {
			graph = Generators.graph("exact_gap_repeated", n, 0)
			match Layered.prepare_exact({ ..Layered.default_input, graph }, { ..Layered.default_exact_settings, routing: Straight }) {
				Ok(prepared) => prepared
				Err(_) => crash "invalid repeated layers"
			}
		},
		run: |prepared| {
			result = Layered.layout_exact_prepared(prepared)
			if !result.proven_optimal {
				crash "missing crossing proof"
			}
			result.layout.positions.len() + result.layout.routes.len()
		},
	}),
	partial_stress("path"),
	partial_stress("folded_path"),
	partial_stress("binary"),
	label_span("labels_from"),
	label_span("labels_to"),
	label_span("labels_center"),
	label_span("labels_single"),
	reject_order(False),
	reject_order(True),
	layer_rules("pins_equal"),
	layer_rules("pins_wide"),
	layer_rules("pins_decreasing"),
	layer_rules("plain"),
	layer_rules("forward"),
	layer_rules("reverse"),
	layer_rules("same"),
	layer_rules("extremes"),
	metadata("plain"),
	metadata("pins"),
	metadata("boundaries"),
	metadata("attachments"),
	metadata("nonranking"),
	validation("path"),
	validation("zero"),
	validation("cycle"),
	validation("reverse"),
	validation("tail"),
	validation("signed"),
	validation("zigzag_ring"),
	validation("zigzag_repeat"),
	validation("zigzag_conflict"),
	validation("zigzag_tight"),
	validation("zigzag_slack"),
	validation("zigzag_returns"),
	validation("zigzag_shuffle"),
	validation("zigzag_chord"),
	validation("zigzag_tight_chord"),
	validation("zigzag_links"),
	validation("zigzag_shuffled_links"),
	validation("zigzag_parallel"),
	validation("repeat"),
	validation("back"),
	validation("forward"),
	validation("tight"),
	validation("loose"),
	validation("fraction"),
	validation("fits"),
	validation("conflict"),
	validation("hub_descending"),
	validation("hub_rising"),
	validation("hub_early"),
	projection("ordered"),
	projection("reverse"),
	projection("backward"),
	projection("fractional"),
	projection("inward"),
	projection("forward_varied"),
	projection("backward_varied"),
	projection("backward_irregular"),
	projection("inward_fractional"),
	projection("inward_varied"),
	projection("backward_aligned"),
	projection("backward_zigzag"),
	projection("inward_aligned"),
	projection("inward_zigzag"),
	projection("inward_reverse"),
	projection("inward_turns"),
	projection("inward_binary"),
	projection("inward_decimals"),
	projection("inward_fine"),
	projection("inward_ulps"),
	projection("inward_micro"),
	projection("inward_mixed"),
	projection("inward_extreme"),
	projection("inward_band"),
	projection("inward_range"),
	projection("inward_scatter"),
	projection("inward_tail"),
	projection("inward_tail_control"),
	projection("inward_tail_one"),
	projection("inward_tail_two"),
	projection("inward_tail_runs"),
	projection("inward_rising"),
	projection("inward_falling"),
	projection("inward_irregular"),
	projection("cascade"),
	projection("cascade_head"),
	projection("cascade_tail"),
	projection("cascade_dual"),
	exact("disconnected", 1),
	exact("edgeless", 1),
	exact("path", 0),
	path_rules("align_forward", False),
	path_rules("align_reverse", False),
	path_rules("align_hub", False),
	path_rules("gap_first", False),
	path_rules("gap_first_reverse", False),
	path_rules("gap_last", False),
	path_rules("gap_unpinned", False),
	path_rules("align_hub", True),
	path_rules("gap_first_reverse", True),
	path_rules("gap_last", True),
	path_rules("gap_unpinned", True),
	Bench.workload({
		name: "stress disconnected exact placement",
		max_growth: Linear,
		cases: small,
		setup: |n| Generators.graph("disconnected", n, 0),
		run: |graph| match StressLayout.prepare_stress(graph, { ..StressLayout.stress_defaults, max_iterations: 1 }) {
			Ok(p) => StressLayout.place_stress(p, StressLayout.stress_default_run).positions.len()
			Err(_) => crash "invalid disconnected stress input"
		},
	}),
	disconnected_stress("disconnected", "exact"),
	disconnected_stress("disconnected", "pivots"),
	disconnected_stress("disconnected", "pivots_half"),
	disconnected_stress("disconnected", "pivots_every"),
	disconnected_stress("disconnected_interleaved", "exact"),
	disconnected_stress("disconnected_interleaved", "pivots"),
	disconnected_stress("disconnected_interleaved", "pivots_half"),
	disconnected_stress("disconnected_interleaved", "pivots_every"),
	Bench.workload({
		name: "stress path fully pinned",
		max_growth: Linear,
		cases: [128.U64, 256, 512, 1024, 2048, 4096],
		setup: |n| match StressLayout.prepare_stress(Generators.graph("path", n, 0), Generators.stress_settings("exact_pinned", n)) {
			Ok(p) => p
			Err(_) => crash "invalid pinned path"
		},
		run: |p| StressLayout.place_stress(p, StressLayout.stress_default_run).positions.len(),
	}),
	Bench.workload({
		name: "prepare exact binary extreme gap",
		max_growth: Linear,
		cases: [256.U64, 512, 1024, 2048, 4096, 8192],
		setup: |n| { graph: Generators.graph("binary", n, 0), settings: Generators.stress_settings("prepare_extreme", n) },
		run: |s| match StressLayout.prepare_stress(s.graph, s.settings) {
			Ok(_) => 1
			Err(_) => crash "invalid extreme gap"
		},
	}),
	prepare_distances("stress", "dense", "prepare_pinned_exact"),
	prepare_distances("stress", "path", "prepare_pinned_pivots"),
	prepare_distances("constrained", "dense", "prepare_pinned_exact"),
	prepare_distances("constrained", "path", "prepare_pinned_pivots"),
	prepare_distances("stress", "binary", "prepare_two_hops"),
	prepare_distances("stress", "comb", "prepare_fifty_hops"),
	prepare_exact("path"),
	prepare_exact("folded_path"),
	prepare_exact("cycle"),
	prepare_exact("cycle_chord"),
	prepare_exact("cycle_shortcuts"),
	prepare_exact("star"),
	prepare_exact("double_star"),
	prepare_exact("binary"),
	prepare_exact("binary_chord"),
	prepare_exact("dense"),
	prepare_exact("dense_shuffled"),
	place_exact("dense", 1),
	prepare_exact("comb"),
	prepare_exact("clique_edges"),
	prepare_exact("bipartite_edges"),
	prepare_exact("parallel_cycle_edges"),
	place_exact("cycle_chord", 1),
	place_exact("cycle_shortcuts", 1),
	place_exact("binary_chord", 1),
	place_exact("cycle", 5),
	place_exact("cycle_chord", 5),
	place_exact("cycle_shortcuts", 5),
	place_exact("binary_chord", 5),
	separated("column"),
	separated("grid"),
	Bench.workload({
		name: "constrained binary per reachable pair",
		max_growth: Linear,
		measure: Bench.input(|s| { pairs: s.graph.nodes.len() * (s.graph.nodes.len() - 1) // 2 }),
		cases: [32.U64, 64, 128, 256, 512],
		setup: |n| { graph: Generators.graph("binary", n, 0), constraints: [] },
		run: |input| match Constrained.layout(input, { ..Constrained.default_settings, max_iterations: 1 }, Constrained.default_run) {
			Ok(value) => value.layout.positions.len()
			Err(_) => crash "invalid constrained benchmark input"
		},
	}),
	fixed_path("fixed_bands"),
	fixed_path("fixed_isolated"),
	fixed_path("fixed_isolated_pivots"),
	fixed_path("fixed_except_one"),
	fixed_path("fixed_pivots"),
	fixed_path("fixed_aligned"),
	Bench.workload({
		name: "constrained path, one iteration",
		max_growth: Quadratic,
		cases: [32.U64, 64, 128, 256],
		setup: |n| { graph: Generators.graph("path", n, 0), constraints: [] },
		run: |input| match Constrained.layout(input, { ..Constrained.default_settings, max_iterations: 1 }, Constrained.default_run) {
			Ok(value) => value.layout.positions.len()
			Err(_) => crash "invalid constrained benchmark input"
		},
	}),
	Bench.workload({
		name: "constrained path, 16 pivots",
		max_growth: Linear,
		cases: small,
		setup: |n| { graph: Generators.graph("path", n, 0), constraints: [] },
		run: |input| match Constrained.layout(input, { ..Constrained.default_settings, mode: Pivots(16), max_iterations: 1 }, Constrained.default_run) {
			Ok(value) => value.layout.positions.len()
			Err(_) => crash "invalid constrained benchmark input"
		},
	}),
	Bench.workload({
		name: "compound rows",
		max_growth: Linear,
		cases: small,
		setup: |n| CompoundCases.make("equal", n),
		run: |input| match Compound.layout(input, Compound.default_run) {
			Ok(value) => value.layout.positions.len() + value.groups.len()
			Err(_) => crash "invalid compound benchmark input"
		},
	}),
	compound_case("plain"),
	compound_case("attached"),
	compound_case("attached_reverse"),
	compound_case("nested"),
	compound_case("nested_edges"),
	compound_case("nested_ports"),
	compound_case("one_edge"),
	compound_case("flat_edges"),
	compound_case("tree"),
	compound_case("tree_reverse"),
	compound_case("tree_binary"),
	compound_case("radial"),
	compound_case("chain"),
	compound_case("deep"),
	compound_case("comb"),
	compound_case("reverse"),
	compound_case("fraction"),
	compound_case("empty"),
	compound_case("branches"),
	compound_case("deep_tree"),
	compound_case("deep_reverse"),
	compound_case("deep_layered"),
	compound_case("deep_circular"),
	compound_case("deep_edgeless"),
	compound_case("deep_star"),
	compound_case("deep_decimal"),
	force_case("disconnected", "disconnected", False, 1),
	Bench.workload({
		name: "force disconnected including preparation",
		max_growth: Linear,
		cases: small,
		setup: |n| Generators.graph("disconnected", n, 0),
		run: |g| match ForceLayout.prepare_force(g, { ..ForceLayout.force_defaults, max_iterations: 1 }) {
			Ok(p) => ForceLayout.place_force(p, ForceLayout.force_default_run).positions.len()
			Err(_) => crash "invalid disconnected force input"
		},
	}),
	force_case("disconnected hinted", "disconnected", True, 0),
	force_case("paired hinted", "bands", True, 0),
	force_case("coincident hints", "star", True, 1),
	force_case("star, zero iterations", "star", False, 0),
	force_case("star, one iteration", "star", False, 1),
	force_hints("edgeless", "hinted_one"),
	force_hints("edgeless", "hinted_budget"),
	force_hints("star", "hinted_pairs"),
	force_hints("star", "hinted_neighbors"),
	force_hints("star", "hinted_close_pairs"),
	force_hints("star", "hinted_distinct"),
	force_hints("star", "hinted_distinct_exact"),
	force_hints("star", "hinted_root_exact"),
	force_hints("star", "hinted_permuted_exact"),
	force_hints("star", "hinted_complete"),
	force_hints("star", "hinted_complete_exact"),
	force_hints("star", "hinted_repeated"),
	force_hints("star", "hinted_repeated_exact"),
	force_hints("star", "hinted_signed"),
	force_hints("star", "hinted_signed_exact"),
	force_hints("star", "hinted_outlier"),
	force_hints("star", "hinted_cloud"),
	force_hints("star", "hinted_cloud_row"),
	force_hints("star", "hinted_pinned"),
	Bench.workload({
		name: "stress path, one iteration",
		max_growth: Linear,
		cases: big,
		setup: |n| match StressLayout.prepare_stress(Generators.graph("path", n, 0), { ..StressLayout.stress_defaults, mode: Pivots(n.min(16)), max_iterations: 1 }) {
			Ok(prepared) => prepared
			Err(_) => crash "the benchmark graph does not prepare"
		},
		run: |p| StressLayout.place_stress(p, StressLayout.stress_default_run).positions.len(),
	}),
	mixed_overlap("pairs"),
	mixed_overlap("pairs_reverse"),
	mixed_overlap("pairs_shuffled"),
	mixed_overlap("pairs_horizontal"),
	mixed_overlap("pairs_vertical"),

	mixed_overlap("column_pairs"),
	mixed_overlap("column_groups"),
	mixed_overlap("column_shuffled"),
	mixed_overlap("column_chain"),
	mixed_overlap("columns_adjacent"),
	mixed_overlap("columns_apart"),
	mixed_overlap("columns_four"),
	mixed_overlap("columns_shuffled"),
	mixed_overlap("columns_mixed"),
	mixed_overlap("columns_alternating"),
	mixed_overlap("columns_decimal"),
	mixed_overlap("columns_staggered"),
	mixed_overlap("columns_shuffled_mixed"),
	mixed_overlap("columns_shuffled_wide"),
	mixed_overlap("columns_shuffled_variable"),
	mixed_overlap("columns_shuffled_decimal"),
	mixed_overlap("columns_shuffled_apart"),
	mixed_overlap("columns_three"),
	mixed_overlap("columns_five"),
	mixed_overlap("columns_six"),
	mixed_overlap("columns_seven"),
	mixed_overlap("columns_nine"),
	mixed_overlap("columns_ten"),
	mixed_overlap("columns_sixteen"),
	mixed_overlap("columns_seventeen"),
	mixed_overlap("columns_thirty_two"),
	mixed_overlap("columns_wider"),
	mixed_overlap("bands_four"),
	mixed_overlap("bands_eight"),
	mixed_overlap("bands_mixed"),
	mixed_overlap("bands_shuffled"),
	mixed_overlap("bands_reversed"),
	mixed_overlap("bands_sixteen"),
	mixed_overlap("bands_long"),
	mixed_overlap("bands_long_four"),
	mixed_overlap("bands_long_loose"),
	mixed_overlap("mixed_row"),
	mixed_overlap("mixed_column"),
	mixed_overlap("row_outlier"),
	mixed_overlap("column_outlier"),
	mixed_overlap("row_moved"),
	mixed_overlap("column_moved"),
	mixed_overlap("grid_fraction"),
	mixed_overlap("pile_fixed"),
	mixed_overlap("pile_width"),
	mixed_overlap("pile_height"),
	mixed_overlap("pile_saw"),
	mixed_overlap("pile_decimal_height"),
	mixed_overlap("pile_decimal_gap"),
	mixed_overlap("pile_irregular"),
	mixed_overlap("pile_outlier"),
	mixed_overlap("pile_outlier_first"),
	mixed_overlap("pile_mixed"),
	mixed_overlap("pile_mixed_nine"),
	mixed_overlap("pile_mixed_fifteen"),
	mixed_overlap("pile_alternating"),
	mixed_overlap("pile_ordered"),
	mixed_overlap("pile_unordered"),
	mixed_overlap("pile_ascending"),
	mixed_overlap("pile_fractional"),
	mixed_overlap("pile_unordered_two"),
	mixed_overlap("pile_horizontal"),
	mixed_overlap("pile_square"),
	mixed_overlap("pile_wider"),
	mixed_overlap("pile_two"),
	mixed_overlap("pile_many"),
	Bench.workload({ name: "overlap pileup", cases: small, setup: |n| { positions: Generators.positions("pileup", n), sizes: List.repeat({ width: 24, height: 16 }, n) }, run: |i| Overlap.remove(i.positions, i.sizes, 4).len(), max_growth: Linear }),
	pack("equal"),
	pack("ordered"),
	pack("reverse"),
	pack("alternating"),
	Bench.workload({ name: "metrics bends", max_growth: Linear, cases: big, setup: |n| Generators.routes("parallel", n), run: |routes| Metrics.bends(routes) }),
	Bench.workload({
		name: "metrics crossings",
		cases: big,
		setup: |n| Generators.routes("all_crossing", n),
		run: Metrics.crossings,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "metrics mixed endpoints",
		cases: big,
		setup: |n| Generators.routes("mixed", n),
		run: Metrics.crossings,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "metrics mixed endpoints spaced",
		cases: big,
		setup: |n| Generators.routes("mixed_spaced", n),
		run: Metrics.crossings,
		max_growth: Linear,
	}),
	crossing_case("orthogonal"),
	crossing_case("orthogonal_clear"),
	crossing_case("diameters"),
	crossing_case("chords"),
	crossing_case("boundary"),
	crossing_case("diagonal_pairs"),
	crossing_case("diagonal_column"),
	crossing_case("diagonal_bundles"),
	crossing_case("diagonal_five"),
	crossing_case("diagonal_sixteen"),
	crossing_case("diagonal_many"),
	crossing_case("diagonal_vertical"),
	crossing_case("diagonal_ordered"),
	crossing_case("diagonal_reversed"),
	crossing_case("diagonal_parallel"),
	crossing_case("diagonal_collinear"),
	crossing_case("diagonal_sparse"),
	crossing_case("staggered_ports"),
	crossing_case("staggered_shuffled"),
	crossing_case("staggered_reversed"),
	crossing_case("staggered_aligned"),
	crossing_case("staggered_fanin"),
	crossing_case("staggered_fanout"),
	crossing_case("staggered_shared"),
	crossing_case("staggered_shared_shuffled"),
	crossing_case("staggered_shared_reversed"),
	crossing_case("staggered_shared_aligned"),
	crossing_case("staggered_vertical"),
	crossing_case("staggered_vertical_aligned"),
	crossing_case("fractional_strip"),
	separation("spread"),
	separation("pileup"),
	separation("mixed_dense"),
	separation("mixed_grid"),
	separation("mixed_shuffled"),
	separation("decimal_clusters"),
	separation("decimal_touch"),
	separation("decimal_bands"),
	separation("decimal_grid"),
	score_dense("clique_edges"),
	score_dense("bipartite_edges"),
	score_dense("parallel_cycle_edges"),
	Bench.workload({
		name: "metrics disconnected stress",
		cases: big,
		setup: |n| { graph: Generators.graph("disconnected", n, 0), positions: Generators.positions("disconnected", n) },
		run: |input| Metrics.stress(input.graph, input.positions, 40),
		max_growth: Linear,
	}),
	fan("shared"),
	fan("separate"),
	elbow("nested"),
	elbow("shifted"),
	elbow("separate"),
	elbow("nested_rotated"),
	elbow("shifted_rotated"),
	elbow("separate_rotated"),
	stops("guide_steps"),
	stops("guide_row"),
	stops("waypoints_steps"),
	stops("waypoints_row"),
	route_validation("plain"),
	route_validation("waypoints"),
	route_validation("blocked"),
	route_validation("waypoints_deep"),
	route_validation("waypoints_split"),
	route_validation("groups"),
	route_validation("nested"),
	route_validation("fan"),
	route_validation("pairs"),
	route_validation("attachments"),
	route("groups_plain", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_shared", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_deep", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_extra", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_distant", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_split", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_siblings", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_outside", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_crossed", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_wide", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_shuffled", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_banks", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_concentric", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_portal", [125, 250, 500, 1000, 2000]),
	route("groups_portal_far", [125, 250, 500, 1000, 2000]),
	route("groups_portal_clear", [125, 250, 500, 1000, 2000]),
	route("groups_portal_span", [500, 1000, 2000, 4000, 8000, 16000]),
	route("groups_offset", [125, 250, 500, 1000, 2000, 4000, 8000, 16000]),
	route("depth_roots", [64, 128, 256, 512, 1024, 2048, 4096, 8192]),
	route("depth_sparse", [64, 128, 256, 512, 1024, 2048, 4096, 8192]),
	route("depth_empty", [64, 128, 256, 512, 1024, 2048, 4096, 8192]),
	route("depth_deep", [64, 128, 256, 512, 1024, 2048, 4096, 8192]),
	route("depth_members", [64, 128, 256, 512, 1024, 2048, 4096, 8192]),
	route("disjoint", small),
	shared_port("shared_port", Route.default_settings),
	shared_port("shared port without refinement", { ..Route.default_settings, max_sweeps: 0 }),
	shared_port("shared port without penalty", { ..Route.default_settings, shared_path_penalty: 0 }),
	shared_port("shared port without gap", { ..Route.default_settings, edge_gap: 0 }),
	route("parallel_tracks", [30, 60, 120]),
	route("parallel_walls", [30, 60, 120, 240, 300]),
	route("parallel_bundle", [30, 60, 120, 240, 300]),
	route("parallel_narrow", [30, 60, 120, 240, 300]),
	route("parallel_return", [30, 60, 120, 240, 300, 600, 1200, 2400, 4800]),
	route_with("parallel return without refinement", "parallel_return", [30, 60, 120, 240, 300, 600, 1200, 2400, 4800], { ..Route.default_settings, max_sweeps: 0 }),
	route("parallel_reflected", [30, 60, 120, 240, 300]),
	route_with("parallel bundle without refinement", "parallel_bundle", [30, 60, 120, 240, 300], { ..Route.default_settings, max_sweeps: 0 }),
	route("loop_ports", [30, 60, 120]),
	route("loop_blocked", [125, 250, 500, 1000]),
	route("loop_clear", [125, 250, 500, 1000]),
	route("portal_align_flex", [125, 250, 500, 1000, 2000]),
	route("portal_align_reverse", [125, 250, 500, 1000, 2000]),
	route("portal_align_center", [125, 250, 500, 1000, 2000]),
	route("portal_align_fixed", [125, 250, 500, 1000, 2000]),
	route_with("guided_inverted", "guided_inverted", [32, 64, 128, 256, 512, 1024, 2048], { ..Route.default_settings, max_sweeps: 0 }),
	route_with("guided_separate", "guided_separate", [32, 64, 128, 256, 512, 1024, 2048], { ..Route.default_settings, max_sweeps: 0 }),
	route("opposing_free", [16, 32, 64, 128, 256, 512]),
	route("opposing_fixed", [16, 32, 64, 128, 256, 512]),
	route("opposing_apart", [16, 32, 64, 128, 256, 512]),
	route("label_rows_long", [128, 256, 512, 1024, 2048, 4096]),
	route("label_rows_reverse", [128, 256, 512, 1024, 2048, 4096]),
	route("label_rows_shuffled", [128, 256, 512, 1024, 2048, 4096]),
	route("label_rows_plain", [128, 256, 512, 1024, 2048, 4096]),
	route("label_rows_short", [128, 256, 512, 1024, 2048, 4096]),
	route("guided_triples", [24, 48, 96, 192, 384, 768]),
	route_with("guided_triples without refinement", "guided_triples", [24, 48, 96, 192, 384, 768], { ..Route.default_settings, max_sweeps: 0 }),
	route("guided_staircase_short", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_long", [16, 32, 64, 128, 256, 512]),
	route_with("guided_staircase_short without gap", "guided_staircase_short", [16, 32, 64, 128, 256, 512], { ..Route.default_settings, edge_gap: 0 }),
	route("guided_staircase_neighbor", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_long_neighbor", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_zigzag", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_zigzag_long", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_narrow", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_narrow_long", [16, 32, 64, 128, 256, 512]),
	route("guided_staircase_cancel", [16, 32, 64, 128, 256, 512]),
	route("jog_blocked", [32, 64, 128, 256]),
	route("jog_clear", [32, 64, 128, 256]),
	route("jog_unguided", [32, 64, 128, 256]),
])

## Measure the public grouped API, including import and export. The phase
## benchmarks in the flow suite start from internal models.
grouped : Str, Str, Str, List(U64), U64 -> Target
grouped = |name, fixture, operation, cases, seed| Bench.workload({
	name: "grouped ${name}",
	max_growth: Linear,
	cases,
	setup: |n| GroupedCases.make(Generators.graph(fixture, n, seed), fixture, operation, seed),
	run: |s| match Layered.layout_grouped(s.input, s.settings, s.args) {
		Ok(value) => value.nodes.len() + value.layout.routes.len() + value.groups.len() + value.end_label_placements.len()
		Err(_) => crash "invalid grouped benchmark input"
	},
})

dense_graph = |shape, n| {
	size = if shape == "clique_edges" {
		n * (n - 1) // 2
	} else {
		(n // 2) * (n // 2)
	}
	Generators.graph(shape, size, 0)
}

partial_stress : Str -> Target
partial_stress = |kind| Bench.workload({
	name: "metrics partial ${kind}",
	max_growth: Linear,
	cases: [256.U64, 1024, 4096, 16384],
	setup: |n| { graph: Generators.graph(kind, n, 0), positions: Generators.partial_positions(n) },
	run: |s| Metrics.stress(s.graph, s.positions, 40),
})

score_dense : Str -> Target
score_dense = |shape| Bench.workload({
	name: "metrics stress ${shape}",
	measure: Bench.input(|s| { edges: s.graph.edges.len() }),
	max_growth: Linear,
	cases: [32.U64, 64, 128, 256, 512],
	setup: |n| { graph: dense_graph(shape, n), positions: Generators.positions("grid", n) },
	run: |s| Metrics.stress(s.graph, s.positions, 40),
})

# Keep preparation inside the measurement. Repeated placement alone
# cannot detect a distance table built before the first iteration.
prepare_distances : Str, Str, Str -> Target
prepare_distances = |family, shape, operation| Bench.workload({
	name: "${family} ${shape} ${operation}",
	max_growth: Linear,
	cases: [256.U64, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| { graph: Generators.graph(shape, n, 0), settings: Generators.stress_settings(operation, n) },
	run: |s| {
		if family == "constrained" {
			settings = { ..Constrained.default_settings, pins: s.settings.pins, mode: s.settings.mode, max_iterations: s.settings.max_iterations }
			match Constrained.prepare({ graph: s.graph, constraints: [] }, settings) {
				Ok(_) => 1
				Err(_) => crash "invalid constrained preparation"
			}
		} else {
			match StressLayout.prepare_stress(s.graph, s.settings) {
				Ok(_) => 1
				Err(_) => crash "invalid stress preparation"
			}
		}
	},
})

prepare_exact : Str -> Target
prepare_exact = |shape| Bench.workload({
	name: "prepare exact ${shape}",
	max_growth: Linear,
	measure: if shape.ends_with("_edges") {
		Bench.input(|g| { edges: g.edges.len() })
	} else {
		Bench.input(|g| { nodes: g.nodes.len() })
	},
	cases: if shape.ends_with("_edges") {
		[32.U64, 64, 128, 256, 512]
	} else {
		[125.U64, 250, 500, 1000, 2000, 4000, 8000, 16000, 32000, 64000, 100000]
	},
	setup: |n| if shape.ends_with("_edges") {
		dense_graph(shape, n)
	} else {
		Generators.graph(shape, n, 0)
	},
	run: |graph| match StressLayout.prepare_stress(graph, { ..StressLayout.stress_defaults, max_iterations: 1 }) {
		Ok(_) => 1
		Err(_) => crash "invalid exact stress input"
	},
})

# These graphs are connected. Each exact step visits every
# unordered pair, including pairs joined by a shortcut.
place_exact : Str, U64 -> Target
place_exact = |shape, steps| Bench.workload({
	name: if steps == 1 {
		"stress ${shape} per reachable pair"
	} else {
		"stress ${shape} five steps per reachable pair"
	},
	max_growth: Linear,
	measure: Bench.input(|g| { pairs: g.nodes.len() * (g.nodes.len() - 1) // 2 }),
	cases: [125.U64, 250, 500, 1000],
	setup: |n| Generators.graph(shape, n, 0),
	run: |graph| match StressLayout.prepare_stress(graph, { ..StressLayout.stress_defaults, max_iterations: steps }) {
		Ok(p) => StressLayout.place_stress(p, StressLayout.stress_default_run).positions.len()
		Err(_) => crash "invalid exact stress input"
	},
})

disconnected_stress : Str, Str -> Target
disconnected_stress = |shape, mode| Bench.workload({
	name: "stress ${shape} ${mode} layout",
	max_growth: Linear,
	cases: if mode == "pivots" {
		small.concat([4000, 8000, 16000, 32000, 64000])
	} else {
		small.concat([4000, 8000])
	},
	setup: |n| Generators.graph(shape, n, 0),
	run: |graph| {
		settings = {
			..StressLayout.stress_defaults,
			mode: Generators.stress_mode(mode, graph.nodes.len()),
			max_iterations: 1,
		}
		match StressLayout.layout_stress(graph, settings, StressLayout.stress_default_run) {
			Ok(value) => value.layout.positions.len() + value.layout.routes.len() + value.convergence.iterations
			Err(_) => crash "invalid disconnected stress layout"
		}
	},
})

exact : Str, U64 -> Target
exact = |shape, iterations| Bench.workload({
	name: if iterations == 0 {
		"constrained exact ${shape}, zero iterations"
	} else {
		"constrained exact ${shape}, one iteration"
	},
	max_growth: Linear,
	cases: small,
	setup: |n| { graph: Generators.graph(shape, n, 0), constraints: [] },
	run: |input| match Constrained.layout(input, { ..Constrained.default_settings, max_iterations: iterations }, Constrained.default_run) {
		Ok(value) => value.layout.positions.len()
		Err(_) => crash "invalid constrained input"
	},
})

## Ordered hints satisfy the gaps before projection. Compare with a
## seeded start to distinguish propagation from position sorting.
path_rules : Str, Bool -> Target
path_rules = |operation, ordered| Bench.workload({
	name: if ordered {
		"constrained ${operation} ordered hints"
	} else {
		"constrained ${operation}"
	},
	max_growth: Linear,
	# A short range can hide the change in cost around 16,000 nodes.
	cases: small.concat([4000, 8000, 16000, 32000, 64000]),
	setup: |n| {
		s = Generators.path_rules(Generators.graph("path", n, 0), operation)
		offset = if operation == "gap_last" {
			(n - 1).to_f64()
		} else {
			0.F64
		}
		hints = if ordered {
			Generators.indices(n).map(|i| { x: i.to_f64() - offset, y: 0.F64 })
		} else {
			[]
		}
		{ input: s.input, settings: s.settings, args: { ..Constrained.default_run, hints } }
	},
	run: |s| match Constrained.layout(s.input, s.settings, s.args) {
		Ok(value) => value.layout.positions.len() + value.unsatisfied.len()
		Err(_) => crash "invalid path rules"
	},
})

validation : Str -> Target
validation = |shape| Bench.workload({
	name: "validate separations ${shape}",
	max_growth: Linear,
	cases: [250.U64, 500, 1000, 2000, 4000, 8000],
	setup: |n| Generators.validation(n, shape),
	run: Generators.validate,
})

compound_case : Str -> Target
compound_case = |kind| Bench.workload({
	name: "compound ${kind}",
	max_growth: Linear,
	cases: if CompoundCases.deep_combs.contains(kind) {
		[32, 64, 128, 256, 512, 1024]
	} else if CompoundCases.counts_groups(kind) {
		[32, 64, 128, 256, 512]
	} else {
		small.concat([4000, 8000])
	},
	setup: |n| CompoundCases.make(kind, n),
	run: |input| match Compound.layout(input, Compound.default_run) {
		Ok(value) => value.layout.positions.len() + value.groups.len() + value.layout.routes.len()
		Err(_) => crash "invalid compound benchmark input"
	},
})

projection : Str -> Target
projection = |shape| Bench.workload({
	name: if shape == "reverse" {
		"project reversed rules"
	} else {
		"project ${shape} rules"
	},
	max_growth: Linear,
	cases: if shape.starts_with("cascade") {
		[250, 500, 1000, 2000, 4000, 8000]
	} else if shape.starts_with("inward") or shape.starts_with("backward") or shape == "forward_varied" or shape == "fractional" {
		small.concat([4000, 8000, 16000, 32000, 64000])
	} else {
		small
	},
	setup: |n| Generators.projection(n, shape),
	run: |s| match Constrained.layout(s.input, { ..Constrained.default_settings, mode: Pivots(1), max_iterations: 0 }, s.args) {
		Ok(value) if value.unsatisfied.is_empty() => value.layout.positions.len()
		_ => crash "invalid rule projection"
	},
})

crossing_case : Str -> Target
crossing_case = |shape| Bench.workload({
	name: "metrics ${shape}",
	max_growth: Linear,
	cases: if shape == "diameters" or shape == "chords" or shape == "boundary" {
		[125, 250, 500, 1000, 2000, 4000, 8000]
	} else if shape.starts_with("orthogonal") or shape.starts_with("diagonal_") or shape.starts_with("staggered_") {
		[125, 250, 500, 1000, 2000, 4000, 8000, 16000]
	} else {
		small
	},
	setup: |n| Generators.routes(shape, n),
	run: Metrics.crossings,
})

mixed_overlap : Str -> Target
mixed_overlap = |shape| Bench.workload({
	name: "overlap ${shape}",
	max_growth: Linear,
	cases: if shape == "columns_sixteen" or shape == "columns_seventeen" {
		[264, 520, 1032, 2056, 4104, 8200, 16392]
	} else if shape == "columns_thirty_two" {
		[272, 528, 1040, 2064, 4112, 8208, 16400]
	} else if shape == "columns_wider" {
		[288, 576, 1152, 2304, 4608, 9216, 18432]
	} else if shape.starts_with("bands_") {
		[128, 256, 512, 1024, 2048, 4096, 8192, 16384]
	} else if shape.starts_with("columns_") or shape == "pile_saw" or shape == "pile_irregular" or shape.starts_with("pile_outlier") {
		[512, 1024, 2048, 4096, 8192, 16384]
	} else if shape.ends_with("_outlier") or shape.ends_with("_moved") or shape == "grid_fraction" or shape.starts_with("pairs") {
		[125, 250, 500, 1000, 2000, 4000, 8000]
	} else if shape.starts_with("pile_mixed_") {
		[128, 256, 512, 1024, 2048, 4096]
	} else if shape.starts_with("pile_") {
		[64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384]
	} else if shape.starts_with("column_") {
		[64, 128, 256, 512, 1024]
	} else {
		small
	},
	setup: |n| Generators.overlap(shape, n),
	run: |s| Overlap.remove(s.positions, s.sizes, s.gap).len(),
})

separation : Str -> Target
separation = |shape| Bench.workload({
	name: "metrics separation ${shape}",
	max_growth: Linear,
	cases: if shape == "mixed_grid" or shape == "mixed_shuffled" or shape.starts_with("decimal_") {
		[125, 250, 500, 1000, 2000, 4000, 8000, 16000]
	} else {
		small
	},
	setup: |n| Generators.separation(shape, n),
	run: |s| Metrics.separation_violations(s.positions, s.sizes, 0),
})

expect {
	count = |name| {
		s = Generators.separation(name, 96)
		Metrics.separation_violations(s.positions, s.sizes, 0)
	}
	# Three rows of 32 boxes. Each adjacent pair of rows adds
	# 32 vertical contacts and 31 diagonal contacts in each direction.
	count("mixed_grid") == 3 * 31 + 2 * (32 + 2 * 31)
		and count("mixed_shuffled") == count("mixed_grid")
		and count("decimal_grid") == count("mixed_grid")
		and count("decimal_clusters") == 2 * (48 * 47 // 2)
		and count("decimal_bands") == count("decimal_clusters")
		# Widths repeat in thirds in each group. Three of the
		# nine combinations require strictly more than 17.1.
		and count("decimal_touch") == count("decimal_clusters") + 3 * 16 * 16
		and count("mixed_dense") == 96 * 95 // 2
		and count("pileup") == 96 * 95 // 2
		and count("spread") == 0
}

expect Metrics.crossings(Generators.routes("diameters", 64)) == 2016

expect Metrics.crossings(Generators.routes("boundary", 64)) == 0

expect Metrics.crossings(Generators.routes("chords", 64)) == 1044

expect Metrics.crossings(Generators.routes("diagonal_pairs", 33)) == 16

expect Metrics.crossings(Generators.routes("diagonal_column", 33)) == 16

## Of 528 pairs, only lines of equal slope miss one another.
## Five directions have groups of 7, 7, 7, 6 and 6. Sixteen have
## one group of three and fifteen groups of two.
expect Metrics.crossings(Generators.routes("diagonal_five", 33)) == 528 - 3 * 21 - 2 * 15
	and Metrics.crossings(Generators.routes("diagonal_sixteen", 33)) == 528 - 3 - 15
	and Metrics.crossings(Generators.routes("diagonal_vertical", 33)) == 528 - 3 - 15
	and Metrics.crossings(Generators.routes("diagonal_many", 33)) == 528

expect ["diagonal_bundles", "diagonal_ordered", "diagonal_reversed"].all(|shape| Metrics.crossings(Generators.routes(shape, 33)) == 17 * 16)

expect ["diagonal_parallel", "diagonal_collinear", "diagonal_sparse"].all(|shape| Metrics.crossings(Generators.routes(shape, 33)) == 0)

expect ["staggered_ports", "staggered_shuffled", "staggered_aligned"].all(|shape| Metrics.crossings(Generators.routes(shape, 32)) == 192)

expect Metrics.crossings(Generators.routes("staggered_reversed", 32)) == 496

expect ["staggered_fanin", "staggered_fanout"].all(|shape| Metrics.crossings(Generators.routes(shape, 32)) == 176)

expect ["staggered_shared", "staggered_shared_shuffled", "staggered_shared_aligned", "staggered_vertical", "staggered_vertical_aligned"].all(|shape| Metrics.crossings(Generators.routes(shape, 32)) == 160)

expect Metrics.crossings(Generators.routes("staggered_shared_reversed", 32)) == 448

expect Metrics.crossings(Generators.routes("fractional_strip", 32)) == 496

expect Metrics.crossings(Generators.routes("mixed_spaced", 512)) == Metrics.crossings(Generators.routes("mixed", 512))

expect Metrics.crossings(Generators.routes("orthogonal", 32)) == 496

expect Metrics.crossings(Generators.routes("orthogonal_clear", 32)) == 0

separated : Str -> Target
separated = |shape| Bench.workload({
	name: "overlap ${shape}",
	max_growth: Linear,
	cases: small,
	setup: |n| { positions: Generators.positions(shape, n), sizes: List.repeat({ width: 24, height: 16 }, n) },
	run: |s| Overlap.remove(s.positions, s.sizes, 1).len(),
})

big : List(U64)
big = [1000, 2000, 4000, 8000, 16000]

small : List(U64)
small = [125, 250, 500, 1000, 2000]

tree_size = |result| match result {
	Ok(value) => value.layout.positions.len() + value.depths.len()
	Err(_) => crash "invalid benchmark input"
}

fan : Str -> Target
fan = |fixture| Bench.workload({
	name: "route fan ${fixture}",
	max_growth: Linear,
	cases: [16, 32, 64, 128, 256, 512, 1024],
	setup: |n| RouteCases.fan(fixture, n),
	run: |input| routed_count(input, RouteCases.fan_settings),
})

elbow : Str -> Target
elbow = |fixture| Bench.workload({
	name: "route elbow ${fixture}",
	max_growth: Linear,
	cases: [500, 1000, 2000, 4000, 8000],
	setup: |n| RouteCases.elbows(fixture, n),
	run: |input| routed_count(input, RouteCases.elbow_settings),
})

stops : Str -> Target
stops = |fixture| Bench.workload({
	name: "route stops ${fixture}",
	max_growth: Linear,
	cases: [125, 250, 500, 1000, 2000, 4000, 8000, 16000],
	setup: |n| RouteCases.stops(fixture, n),
	run: |input| match Route.layout(input, RouteCases.stop_settings) {
		Ok(value) => value.layout.routes.len()
		Err(_) => crash "valid stops rejected"
	},
})

expect ["guide_steps", "guide_row", "waypoints_steps", "waypoints_row"].all(
	|kind| [8.U64, 125, 256].all(
		|n| match Route.layout(RouteCases.stops(kind, n), RouteCases.stop_settings) {
			Ok(value) => RouteCases.check_stops(kind, n, value.layout.routes) >= 2
			Err(_) => False
		},
	),
)

route_validation : Str -> Target
route_validation = |kind| Bench.workload({
	name: "route validation ${kind}",
	max_growth: Linear,
	cases: [125, 250, 500, 1000, 2000, 4000, 8000, 16000],
	setup: |n| RouteCases.validation(kind, n),
	run: |input| {
		problems = Route.validate(input, Route.default_settings)
		expected = if kind == "blocked" and input.graph.edges.len() > 1 {
			input.graph.edges.len()
		} else {
			0.U64
		}
		if problems.len() != expected {
			crash "unexpected routing validation result"
		}
		problems.len()
	},
})

route = |fixture, cases| route_with(fixture, fixture, cases, Route.default_settings)

route_with : Str, Str, List(U64), Route.Settings -> Target
route_with = |name, fixture, cases, settings| Bench.workload({
	name: "route ${name}",
	cases,
	setup: |n| RouteCases.make(fixture, n),
	run: |input| routed_count(input, settings),
	max_growth: Linear,
})

shared_port : Str, Route.Settings -> Target
shared_port = |name, settings| Bench.workload({
	name: "route ${name}",
	max_growth: Linear,
	cases: [125.U64, 250, 500, 1000, 2000, 4000, 8000],
	setup: |n| RouteCases.make("shared_port", n),
	run: |input| routed_count(input, settings),
})

routed_count : Route.Input, Route.Settings -> U64
routed_count = |input, settings| match Route.layout(input, settings) {
	Ok(value) => value.layout.routes.len()
	Err(_) => crash "invalid route benchmark input"
}

pack = |fixture| Bench.workload({
	name: "pack ${fixture}",
	cases: big,
	setup: |n| Generators.boxes(fixture, n),
	run: |boxes| Pack.pack(boxes, Pack.default_settings).positions.len(),
	max_growth: Linear,
})

circular = |fixture| Bench.workload({
	name: "circular ${fixture}",
	cases: if fixture == "collision_hubs" {
		[512, 1024, 2048, 4096, 8192]
	} else if fixture == "double_star" or fixture.ends_with("_hubs") {
		small
	} else {
		big
	},
	setup: |n| Generators.graph(fixture, n, 0),
	run: |g| match Graph.layout_circular(g, Graph.default_circular_settings) {
		Ok(value) => value.layout.positions.len() + value.order.len()
		Err(_) => crash "invalid circular benchmark input"
	},
	max_growth: Linear,
})

radial = |fixture| Bench.workload({
	name: "radial ${fixture}",
	cases: if fixture == "collision_hubs" {
		[512, 1024, 2048, 4096, 8192]
	} else {
		big
	},
	setup: |n| Generators.graph(fixture, n, 0),
	run: |g| match RadialLayout.layout_radial(g, RadialLayout.radial_defaults) {
		Ok(value) => value.layout.positions.len() + value.rings.len()
		Err(_) => crash "invalid radial benchmark input"
	},
	max_growth: Linear,
})

## The smoke size and arbitrary CLI overrides may leave a partial group.
expect [1.U64, 2, 3, 4, 7, 8, 9].all(
	|n| {
		s = GroupedCases.make(Generators.graph("model_order", n, 1), "model_order", "one_call", 1)
		match Layered.prepare_grouped(s.input, s.settings) {
			Ok(_) => True
			Err(_) => False
		}
	},
)

## Hints bypass packing and initialization. Zero iterations isolate
## component assembly from repulsion and the spring simulation.
force_case : Str, Str, Bool, U64 -> Target
force_case = |name, fixture, hinted, iterations| Bench.workload({
	name: "force ${name}",
	max_growth: if (fixture == "star" and !hinted and iterations > 0) NLogN else Linear,
	cases: if fixture == "star" and !hinted {
		[4000, 8000, 16000, 32000, 64000]
	} else {
		small
	},
	setup: |n| {
		g = Generators.graph(fixture, n, 0)
		hints = if hinted {
			List.repeat({ x: 0, y: 0 }, n)
		} else {
			[]
		}
		match ForceLayout.prepare_force(g, { ..ForceLayout.force_defaults, max_iterations: iterations }) {
			Ok(prepared) => { prepared, hints }
			Err(_) => crash "invalid force input"
		}
	},
	run: |s| ForceLayout.place_force(s.prepared, { ..ForceLayout.force_default_run, hints: s.hints }).positions.len(),
})

long_force_series = |operation| operation.starts_with("hinted_repeated") or operation.starts_with("hinted_signed") or operation.starts_with("hinted_cloud") or operation == "hinted_pinned"

uneven_grid = |operation| operation == "hinted_distinct_exact" or operation == "hinted_root_exact" or operation == "hinted_permuted_exact"

force_hints : Str, Str -> Target
force_hints = |fixture, operation| Bench.workload({
	name: "force ${fixture} ${operation}",
	max_growth: if uneven_grid(operation) {
		Power(1.5)
	} else if fixture == "edgeless" or operation == "hinted_outlier" or operation == "hinted_complete" or long_force_series(operation) {
		Linear
	} else {
		NLogN
	},
	cases: if fixture == "edgeless" {
		[500, 1000, 2000, 4000, 8000]
	} else if operation == "hinted_complete" {
		[2048, 4096, 8192, 16384, 32768, 65536]
	} else if uneven_grid(operation) {
		[250, 500, 1000, 2000, 4000, 8000, 16000]
	} else if operation == "hinted_complete_exact" {
		[256, 512, 1024, 2048, 4096, 8192]
	} else if long_force_series(operation) or operation == "hinted_close_pairs" or operation == "hinted_distinct" {
		[2000, 4000, 8000, 16000, 32000, 64000]
	} else {
		[2000, 4000, 8000, 16000]
	},
	setup: |n| {
		g = Generators.graph(fixture, n, 0)
		iterations = if operation == "hinted_budget" {
			n
		} else {
			1.U64
		}
		angle = if operation.ends_with("_exact") {
			0
		} else {
			ForceLayout.force_defaults.opening_angle
		}
		hints = Generators.force_hints(n, operation)
		pins = Generators.force_pins(hints, operation)
		match ForceLayout.prepare_force(g, { ..ForceLayout.force_defaults, max_iterations: iterations, opening_angle: angle, pins }) {
			Ok(prepared) => { prepared, hints }
			Err(_) => crash "invalid force input"
		}
	},
	run: |s| {
		result = ForceLayout.place_force(s.prepared, { ..ForceLayout.force_default_run, hints: s.hints })
		result.positions.len() + result.convergence.iterations
	},
})

## An edgeless graph isolates layer relationships from edge ranking.
label_span : Str -> Target
label_span = |mode| Bench.workload({
	name: "long edge ${mode}",
	max_growth: Linear,
	cases: [128.U64, 256, 512, 1024, 2048, 4096],
	setup: |n| Generators.label_span(Generators.graph("label_span", n, 0), n, mode),
	run: |input| match Layered.layout(input, { ..Layered.default_settings, routing: Straight, node_gap: 0 }, Layered.default_run) {
		Ok(result) => result.label_anchors.len()
		Err(_) => crash "invalid long edge labels"
	},
})

reject_order : Bool -> Target
reject_order = |use_exact| Bench.workload({
	name: if (use_exact) "long edge reject exact" else "long edge reject order",
	max_growth: Linear,
	cases: [128.U64, 256, 512, 1024, 2048, 4096],
	setup: |n| { ..Layered.default_input, graph: Generators.graph("order_span", n, 0), order_constraints: [{ before: 0, after: 1 }] },
	run: |input| Generators.reject_order(input, use_exact),
})

layer_rules : Str -> Target
layer_rules = |name| Bench.workload({
	name: "layer rules ${name}",
	max_growth: Linear,
	cases: small.concat([4000, 8000]),
	setup: |n| Generators.preparation(Generators.graph("edgeless", n, 0), "prepare_${name}"),
	run: |s| match Layered.prepare(s.input, s.settings) {
		Ok(_) => 1
		Err(_) => crash "valid layer relationships rejected"
	},
})

metadata : Str -> Target
metadata = |name| Bench.workload({
	name: "prepare chain ${name}",
	max_growth: Linear,
	cases: small,
	setup: |n| Generators.preparation(Generators.graph("chain", n, 0), "prepare_${name}"),
	run: |s| match Layered.prepare(s.input, s.settings) {
		Ok(_) => 1
		Err(_) => crash "invalid chain metadata"
	},
})

layout_hints : Str, Str -> Target
layout_hints = |fixture, mode| Bench.workload({
	name: "hints ${fixture} ${mode}",
	max_growth: Linear,
	cases: if mode == "pairs" {
		small.concat([4000, 8000])
	} else if mode == "aligned_tree" or mode == "opposed_tree" or mode.starts_with("shuffled_") {
		[256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
	} else if mode == "zigzag" or mode == "diamond" {
		[256, 512, 1024, 2048, 4096, 8192]
	} else {
		small
	},
	setup: |n| Generators.hinted_layout(Generators.graph(fixture, n, 0), "hints_${mode}"),
	run: |s| Layered.layout_prepared(s.prepared, s.args).layout.positions.len(),
})

## Both piles contain the same number of boxes. Varying the longer
## dimension keeps the centers fixed, but changing the preferred axis
## must change the sample fingerprint.
expect {
	fingerprint = |shape| {
		s = Generators.overlap(shape, 32)
		GeometryHash.points("", Overlap.remove(s.positions, s.sizes, s.gap))
	}
	fingerprint("pile_width") == fingerprint("pile_fixed")
		and fingerprint("pile_height") != fingerprint("pile_fixed")
}

expect ["groups_plain", "groups_shared", "groups_deep", "groups_extra", "groups_distant", "groups_split", "groups_siblings", "groups_outside", "groups_crossed", "groups_wide", "groups_shuffled", "groups_banks", "groups_concentric", "groups_offset", "groups_portal", "groups_portal_far", "groups_portal_clear", "groups_portal_span"].all(
	|kind| {
		input = RouteCases.make(kind, 32)
		match Route.layout(input, Route.default_settings) {
			Ok(value) => {
				RouteCases.check_groups(kind, input, value)
				True
			}
			Err(_) => False
		}
	},
)

# With the search off, preparation still ranks and scores the same input.
exact_gap : Str, Bool -> Target
exact_gap = |kind, search| Bench.workload({
	name: if search {
		"exact gap ${kind}"
	} else {
		"exact gap ${kind} zero effort"
	},
	max_growth: Linear,
	cases: if (kind == "repeated") [8.U64, 12, 16, 20, 24, 28, 32, 64, 128, 256, 512, 1024, 2048, 4096] else [128.U64, 256, 512, 1024, 2048, 4096, 8192, 16384],
	setup: |n| {
		graph = Generators.graph("exact_gap_${kind}", n, 0)
		effort_cap = if search {
			Generators.exact_effort("exact_gap_${kind}", graph.nodes.len())
		} else {
			0
		}
		{ input: { ..Layered.default_input, graph }, settings: { ..Layered.default_exact_settings, effort_cap, routing: Straight } }
	},
	run: |s| match Layered.prepare_exact(s.input, s.settings) {
		Ok(_) => 1
		Err(_) => crash "invalid exact gap input"
	},
})

expect ["waypoints_deep", "waypoints_split"].all(|kind| [31.U64, 256].all(|size| Route.validate(RouteCases.validation(kind, size), Route.default_settings).is_empty()))

expect ["parallel", "deep", "wide"].all(
	|kind| {
		graph = Generators.graph("exact_gap_${kind}", 32, 0)
		input = { ..Layered.default_input, graph }
		settings = { ..Layered.default_exact_settings, routing: Straight, effort_cap: graph.nodes.len() + 8 }
		match Layered.layout_exact(input, settings) {
			Err(_) => False
			Ok(result) => result.layout.positions.len() == graph.nodes.len() and result.layout.routes.len() == graph.edges.len() and result.proven_optimal == (kind != "wide")
		}
	},
)

## All nodes are isolated. Every hint should still affect the layer.
expect {
	s = Generators.hinted_layout(Generators.graph("edgeless", 8, 0), "hints_reverse")
	points = Layered.layout_prepared(s.prepared, s.args).layout.positions
	points.len() == 8 and points.drop_first(1).fold_with_index(True, |ok, p, i| ok and p.x < (points.get(i) ?? crash "missing position").x)
}

fixed_path : Str -> Target
fixed_path = |operation| Bench.workload({
	name: "constrained path ${operation}",
	max_growth: Linear,
	cases: [125, 250, 500, 1000, 2000, 4000, 8000],
	setup: |n| Generators.fixed_path(Generators.graph(if (operation.starts_with("fixed_isolated")) "path_isolate" else "path", n, 0), operation),
	run: |s| match Constrained.layout(s.input, s.settings, Constrained.default_run) {
		Ok(r) => r.layout.positions.len()
		Err(_) => crash "invalid fixed path"
	},
})

expect {
	graph = Generators.graph("path", 8, 0)
	["fixed_bands", "fixed_pivots", "fixed_aligned", "fixed_except_one"].all(
		|operation| {
			s = Generators.fixed_path(graph, operation)
			match Constrained.layout(s.input, s.settings, Constrained.default_run) {
				Ok(r) => r.unsatisfied.is_empty() and r.layout.positions.all(|p| p.x == 7)
					and (r.layout.positions.all(|p| p.y == 3) == (operation != "fixed_except_one"))
				Err(_) => False
			}
		},
	)
}
