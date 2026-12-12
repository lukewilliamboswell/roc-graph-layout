import layout.Layered
import pf.Measure
import GroupedCases

GroupedBench :: {}.{
	run! : GroupedCases.Graph, Str, Str, U64 => Str
	run! = |graph, fixture, operation, seed| {
		{ input, settings, args } = GroupedCases.make(graph, fixture, operation, seed)
		if operation == "zero" {
			_ = Measure.start!({})
			Measure.finish!(0)
		} else if operation == "prepared_layout" {
			match Layered.prepare_grouped(input, settings) {
				Err(_) => crash "valid grouped benchmark input was rejected"
				Ok(prepared) => {
					_ = Measure.start!({})
					result = Layered.layout_grouped_prepared(prepared, args)
					Measure.finish!(result.nodes.len() + result.layout.routes.len() + result.groups.len())
				}
			}
		} else {
			_ = Measure.start!({})
			result = Layered.layout_grouped(input, settings, args)
			observation = match result {
				Ok(value) => value.nodes.len() + value.layout.routes.len() + value.groups.len() + value.end_label_placements.len()
				Err(_) => crash "valid grouped benchmark input was rejected"
			}
			Measure.finish!(observation)
		}
	}
}
