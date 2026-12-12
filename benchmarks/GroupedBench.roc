import layout.Layered
import pf.Measure
import GeometryHash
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
					GeometryHash.layout(Measure.finish!(result.nodes.len() + result.layout.routes.len() + result.groups.len()), result.layout)
				}
			}
		} else {
			_ = Measure.start!({})
			result = Layered.layout_grouped(input, settings, args)
			match result {
				Ok(value) => GeometryHash.layout(Measure.finish!(value.nodes.len() + value.layout.routes.len() + value.groups.len() + value.end_label_placements.len()), value.layout)
				Err(_) => crash "valid layout benchmark input was rejected"
			}
		}
	}
}
