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

Every route in the batch must clear the interior of unrelated nodes.
The test reads each card's SVG paths and compares the crossing and bend
counts with the engine's results. It counts short approaches per arrow
as well as per drawing. A crossing lies strictly inside both segments.
A point where a route ends or turns on another line looks like a junction.
The test reports the seed, both zero-based edge indices and the coordinates
of each such contact. Two corners meeting at one point count once.

Check how often the same two edges cross. Use edge indices because
parallel edges can share both endpoints. On [seed 471](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/471),
edge 5 crosses edges 0 and 4 twice each. The test counts two pairs.
It reports the seed, edge indices and crossing coordinates if another
pair starts crossing twice or any pair crosses a third time.

On [seed 1322](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/1322),
follow C to F and D to G. The paths exchange rows. With only two
bends each they would share a segment. D to G changes columns halfway
down so both paths stay distinct. The drawing has one crossing and
22 bends in either layer order.

On [seed 3534](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/3534),
follow the two arrows into F and G. The paths cross once between
the boxes. One arrow enters six units below the other. Moving its
port along the same side separates the paths without another bend.
Switch layer orders to compare the same crossing in both drawings.

On [seed 2816](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/2816),
follow the three vertical turns between D, E and the next layer.
The middle turn must move with its neighbor to clear a shared row.
Both layer orders leave six units between adjacent columns. The
drawing has six crossings and no shared segments.

On [seed 1131](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/1131),
trace the two edges through the crossing. Their ports reverse order
across the opening. Putting both turns on one line would hide the
crossing and make the edges harder to follow. Check the shared segment
count alongside the crossing count when comparing drawings.

On [seed 257](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/257),
follow the two paths around the right edge of the drawing. The
longer detour from A to J stays outside the one from B to J.
Exchanging their positions would introduce two extra crossings.

To see how ordering affects finished paths, try **Crossing search** on
seeds 1302, 2862, 3351 and 3975. Each drawing has two crossings
with **Sweeps** and one with **Crossing search**. Check both orderings.
Two edges that share a node can cross twice if their turns are in
the wrong order. The test rejects that extra pair of crossings.

For **Centered elbows**, compare seeds 575, 662, 3445, 3653 and 3751
under both layer orders. The [browser test](test_routing.mjs) tries
every whole-number position of one penultimate segment in a small
drawing. It keeps ports, bend count and path length fixed. The three
changed segments must finish clear of other segments, respect the
box clearance for that layer gap and preserve existing parallel
spacing up to 12 units. The test reports a better placement if it
finds one, including any close runs that grow longer. Two crossings
remain on 662. This search cannot rule out improvements that move
several segments or use fractional coordinates.

To check crowded lanes, the test counts parallel segments on different
edges that run alongside each other for at least two units. It reports
gaps below three and six units. The larger count includes the smaller
one. Each of the 13 reported seeds also has an individual limit so an
improvement elsewhere cannot hide a regression. Replay the seed from
the failure message and inspect the two edge indices it names.
On [seed 261](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/261),
edges 3 and 4 have room to move apart. Only one pair of segments in
the drawing should remain less than six units apart.

The first 512 drawings must have no junctions between different edges.
On [seed 7](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/7),
the first arrow has 13.5 units after its bend. The next box limits
how far the bend can move. On [seed 22](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/22),
the first arrow has 14 units of space after its last bend. A box on a
distant row must leave this approach free.
Use [seed 416](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/416)
to inspect two corners on edges 0 and 5 with only 2.5 units of room
between them. Individual cases also check arrowhead clearance and gaps
between parallel segments. Seeds 83 and 107 run with both layer orders.

Use [seed 1180](https://lukewilliamboswell.github.io/roc-graph-layout/playground/#case/v1/1180)
to see a neighboring track move to make room for an arrow. The test
also checks seeds 534, 1302, 1494, 2373 and 3570. Every arrow in these
six drawings has more than 12 units after the last bend.
