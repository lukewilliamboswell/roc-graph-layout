app [main] {
	layout: "../../package/main.roc",
	pf: platform "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.10.1/J6Dq7kXvGEmY7EeG4fTz5A2Zz5PNmZn2yk6qaTrqUtVY.tar.zst",
}
import pf.Engine
import pf.Html
import pf.Port
import layout.Metrics
import LayoutDemo

Request : { id : U32, doc : LayoutDemo.Doc, config : LayoutDemo.Config, mode : LayoutDemo.Mode }

Answer : { id : U32, result : Try({ drawing : LayoutDemo.Drawing, crossings : U64, bends : U64 }, List(Str)) }

Ports : { graph : Port.Subscription({}, Request), render : Port.Command(Answer) }

ports : Ports
ports = { graph: Port.subscription({ name: "roc-graph-layout.org/graph", delivery: Latest }), render: Port.command({ name: "roc-graph-layout.org/render" }) }

solve : Request -> Answer
solve = |q| {
	result = match LayoutDemo.run_layout(q.mode, q.doc, q.config) {
		Err(es) => Err(es)
		Ok(d) => Ok({ drawing: d, crossings: Metrics.crossings(d.routes), bends: Metrics.bends(d.routes) })
	}
	{ id: q.id, result }
}

Out : Engine.Outbox(Answer)

view : Engine.State(Engine.In(Engine.Root, Out), Out) -> Engine.Elem(Engine.In(Engine.Root, Out))
view = |st| Html.div(
	"engine",
	[
		Engine.watch(
			Engine.const({}),
			|_| [ports.graph.ask({})],
			st.on_result(
				|box, _, res| match res {
					Ok(q) => box.post(solve(q))
					Err(e) => box.post({ id: 0, result: Err([Str.inspect(e)]) })
				},
			),
		),
		Engine.on_post(st.signal(), |answer| [Engine.command(ports.render.send(answer))], Engine.ignore({})),
	],
)

main : Engine.Program
main = Engine.program_startup({}, Engine.entries({ fallback: Some("/") }, [{ path: "/", route: 0.U8 }]), |_route| Engine.state(Engine.outbox({}), view)).with_ports(Port.registrations(ports))
