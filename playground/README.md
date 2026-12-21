# Layout playground

[Open the playground](https://lukewilliamboswell.github.io/roc-graph-layout/playground/)
or [review generated routes](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#routing/v1/1).

Explore nine editable graphs and seven diagrams from the [examples](../examples).
The browser runs [the layout engine](demo/main.roc) against the local package
through roc-signals 0.10.1. Edit [presets.json](presets.json) to change the
starting graphs.

## Review routing by seed

Choose **Routing stress test**. Each batch shows 256 graphs. Use **Larger
graphs** to compare two at a time, or choose **Through nodes** to find edges that enter
another node's interior. The other filters highlight crossings, shared
tracks and final approaches of 12 units or less. Some graphs need crossings.

Open a card to inspect paths and zoom in. Select **Flag** on any card
and **Copy flags** to collect its replay code with the others. Flags stay
in this browser when local storage is available. A code such as
`#case/v1/23` restores the graph and original settings. If you change
them, include the edits in your report. Include the commit when comparing
drawings across versions. Use `#routing/v1/23` to start a batch at seed 23.

In **Layered flow**, switch **Layer order** from **Sweeps** to
**Crossing search**. Try [seed 83](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/83)
and [seed 107](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/107).
The search checks whether rearranging nodes within their layers can
reduce crossings. Its proof covers the order between layers. The counter
above the drawing measures the final paths, which can leave those gaps.

For automated checks, run the [native routing tests](../benchmarks/README.md#stress-test-routing).
Their seeds drive the fuzzer independently of the browser generator.

## Build the playground

Run `blueprint run site` from the repository root to build the guides,
playground and API references together. Use `blueprint run serve` for
a local preview. The site build uses Roc 0.1.0 for the playground's
startup frame and WebAssembly module and nightly for the API references.
The startup frame requires a native roc-signals runner. Use x86-64 Linux
or macOS for this build.

To build just the playground, put Roc 0.1.0 on your path as `roc`.
From the repository root, run

```sh
cd playground
(cd demo && roc signals.roc build)
python3 pack.py
```

Open `dist/index.html` directly for a self-contained copy. To preview the
hosted version, run `python3 -m http.server 8000 --directory site` from
`playground/` and visit [the local playground](http://localhost:8000/playground/).

Rebuild the engine after changing Roc code. For changes to the interface,
presets or example SVGs, rerun only `python3 pack.py`.

## Check seed replay

After `blueprint run site`, run the same browser checks as Pages from the
repository root. They use the node editor's locked Playwright version.

```sh
(cd examples/node_editor && npm ci && npx playwright install chromium)
PLAYGROUND_SITE_ROOT=dist/site node playground/test_routing.mjs
```

Omit `PLAYGROUND_SITE_ROOT` to check a playground-only build. The full
site check follows both links from the guide. Both runs check graph
editing and validation in the standalone and hosted copies,
navigation during rendering, flags, seed wraparound, graph replay at
different window sizes, and all 16 examples. It prints the crossing,
shared track and bend totals for seeds 1–512 and fails if any total
increases beyond its limit. It also checks how many drawings each filter
flags, including approaches of 12 units or less after the last bend.

If the worker stops while filling the grid, the test reports the first
unfinished seed and the engine error. Open the seed in the playground
to replay it with the same graph, direction and spacing.

Every route in seeds 1–512 must stay clear of unrelated node interiors and
avoid junctions (points where a route starts, ends, or turns on another edge;
two corners meeting at one point count once). The test parses every rendered
SVG path, verifies that crossing and bend counts match the engine, tracks
parallel segments running together for at least 2 units at gaps below 3 and 6
units, and counts pairs of edges that cross more than once using edge indices
so parallel edges stay distinguishable. Individual caps guard each notable
seed so an improvement elsewhere cannot mask a regression.

| Seeds | What to inspect |
| --- | --- |
| [7](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/7), [22](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/22), [416](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/416) | Arrow approach clearance (`13.5` units on seed 7, `14` on seed 22) and tight corner clearance (`2.5` units between edges 0 and 5 on seed 416). |
| [1180](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/1180), 534, 1302, 1494, 2373, 3570 | Neighboring tracks shifting so every arrow keeps more than 12 units after its last bend. |
| [257](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/257), [1131](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/1131), [1322](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/1322), [2816](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/2816), [3534](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/3534) | Distinct tracks across reversed ports, nested detours (`A -> J` outside `B -> J`), flexible port separation (seed 3534), and coupled channel turns (seed 2816) with zero shared segments. |
| [261](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/261), [471](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/471) | Crowded-lane spacing (at most one pair under 6 units on seed 261) and repeated crossings (edge 5 crossing edges 0 and 4 twice each on seed 471; no third crossing or new double-crossing pair allowed). |
| 1302, 2862, 3351, 3975 | **Crossing search** reducing crossings from 2 to 1 compared with **Sweeps** without introducing double crossings between sibling edges. |
| 575, 662, 3445, 3653, 3751 | **Centered elbows** under both layer orders: [test_routing.mjs](test_routing.mjs) searches integer positions of each penultimate segment with fixed ports, bend count, and path length, flagging any strictly clearer placement (two crossings remain on 662). |
