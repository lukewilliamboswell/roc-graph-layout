app [main] {
	layout: "../../package/main.roc",
	pf: platform "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.11.0/5AhS5bAmYak6AUMZuL31ggVCWPXkoM3oTAp6dJ38k3kH.tar.zst",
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

Context : Engine.In(Engine.Root, Engine.Posts(Answer))

view : Engine.Outbox(Context, Answer) -> Engine.Elem(Context)
view = |box| Html.div(
	"engine",
	[
		Engine.watch(
			Engine.const({}),
			|_| [ports.graph.ask({})],
			box.on_result(
				|_, res| match res {
					Ok(q) => [solve(q)]
					Err(e) => [{ id: 0, result: Err([Str.inspect(e)]) }]
				},
			),
		),
	],
)

main : Engine.Program
main = Engine.program_startup(
	{},
	Engine.entries({ fallback: Some("/") }, [{ path: "/", route: 0.U8 }]),
	|_route| Engine.outbox(
		Engine.on_post(|answer| [Engine.command(ports.render.send(answer))], Engine.ignore({})),
		view,
	),
).with_ports(Port.registrations(ports))
