# Layout playground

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

For automated checks, run the [native routing tests](../benchmarks/README.md#stress-test-routing).
Their seeds drive the fuzzer independently of the browser generator.

## Build the playground

Use Roc 0.1.0 and Python 3.8 or later. From the repository root, run

```sh
cd playground
(cd demo && roc signals.roc build)
python3 pack.py
```

Open `dist/index.html` directly for a self-contained copy. To preview the
hosted version, run `python3 -m http.server 8000 --directory site` from
`playground/` and visit [the local playground](http://localhost:8000/playground/).
For GitHub Pages, copy `site/playground/` with its assets into the site root.
Relative URLs keep the app working under the project path.

Rebuild the engine after changing Roc code. For changes to the interface,
presets or example SVGs, rerun only `python3 pack.py`.

## Check seed replay

With Playwright and Chromium installed, run `node playground/test_routing.mjs`
from the repository root. The test checks standalone and hosted copies,
navigation during rendering, flags, seed wraparound, graph replay at
different window sizes, and all 16 examples. It prints the crossing,
shared track and bend totals for seeds 1–512 and fails if any total
increases beyond its limit. It also checks how many drawings each filter
flags, including approaches of 12 units or less after the last bend.

If the worker stops while filling the grid, the test reports the first
unfinished seed and the engine error. Open the seed in the playground
to replay it with the same graph, direction and spacing.

Every route in the batch must clear the interior of unrelated nodes.
Individual cases also check for arrowhead clearance, shared segments,
ambiguous junctions and nearly coincident turns. Seeds 83 and 107 allow
crossings inside both segments. A route that ends or turns on another
line still fails.

## Legacy app

[app.roc](app.roc) targets roc-signals 0.2.0-rc3 and has a separate
[layout adapter](LayoutDemo.roc) and [browser test](test_site.mjs).
The commands above build the current playground.

From the repository root, use a Roc compiler that supports the platform
in [app.roc](app.roc). The native commands below target x86-64 Linux.

```sh
roc check playground/app.roc
roc test playground/app.roc --opt=interpreter
roc build playground/app.roc --target=x64musl --opt=size --output=playground-native
./playground-native playground/specs/initial.scm
./playground-native playground/specs/edits.scm
```

For the browser, build with `--opt=size` and verify that the browser can
load the module. A dev build can fail Wasm validation.

```sh
roc build playground/app.roc --opt=size --output=playground.wasm
```

[The mount page](playground.html) needs the matching
`signals.mjs`, `wasm_memory_views.mjs` and `controlled_input_policy.mjs`
from the roc-signals examples archive. See the [browser test](test_site.mjs)
for the expected interactions.
