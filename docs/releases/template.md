# roc-graph-layout <version>

<!--
Copy this file to docs/releases/<version>.md and remove these comments.
Lead with what callers see. For a routing fix, describe the input and how
the resulting path changes. Include migration steps for any breaking API
change. The release script adds the tested compiler versions, API links,
and archive verification instructions.
-->

## Use this release

Add the package URLs you need to your app header:

```roc
layout: "{package-url}",
mermaid: "{mermaid-url}",
```

Import `layout.Layered` for directed flows. This example places two boxes on
successive layers and computes the route between them:

```roc
nodes = [{ width: 90, height: 40 }, { width: 90, height: 40 }]
edges = [{ from: 0, to: 1 }]
input = { ..Layered.default_input, graph: { nodes, edges } }
result = Layered.layout(input, Layered.default_settings, Layered.default_run)
```
