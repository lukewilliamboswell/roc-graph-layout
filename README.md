# roc-graph-layout

Give a Roc program node sizes and connections. Get deterministic node
centers, edge routes and drawing bounds for your renderer. Choose a layout
for a hierarchy, directed flow, network, nested groups or spatial constraints.

[Playground](https://lukewilliamboswell.github.io/roc-graph-layout/playground/) ·
[Guide](https://lukewilliamboswell.github.io/roc-graph-layout/) ·
[API reference](https://lukewilliamboswell.github.io/roc-graph-layout/docs/) ·
[Releases](https://github.com/lukewilliamboswell/roc-graph-layout/releases)

## Example

Copy the layout package URL from the release notes into your app header
under `layout` and import `layout.Layered`. This fragment places two boxes
on successive layers.

```roc
nodes = [{ width: 90, height: 40 }, { width: 90, height: 40 }]
edges = [{ from: 0, to: 1 }]
input = { ..Layered.default_input, graph: { nodes, edges } }
result = Layered.layout(
	input,
	Layered.default_settings,
	Layered.default_run,
)
```

On `Ok(value)`, `value.layout.positions` follows node order and
`value.layout.routes` follows edge order. On `Err(problems)`, inspect the
list of input and settings problems.

## Mermaid diagrams

The [Mermaid example](examples/mermaid_svg/main.roc) uses the separate
`mermaid` package to turn text into SVG. It reads flowcharts, sequence,
entity relationship, class and state diagrams.

## Example gallery

[![A build pipeline with seven stages](examples/build_pipeline/output.svg)](examples/build_pipeline/main.roc)

With Roc 0.1.0 (or the latest Roc nightly), run
`roc examples/build_pipeline/main.roc` from the repository root to regenerate
this drawing. See the [complete example](examples/build_pipeline/main.roc) or
[browse the gallery](examples/README.md).

Edit a graph in the [playground](https://lukewilliamboswell.github.io/roc-graph-layout/playground/)
or [review generated routes](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#routing/v1/1).
Share a flagged seed to reproduce the drawing. You can also
[build a standalone copy](playground/README.md).

## Development

Run `blueprint run check` before submitting changes.
[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [License](LICENSE) ·
[Inter font license](package-mermaid/FontInter-OFL.txt)
