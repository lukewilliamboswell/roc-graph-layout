# Compare the Mermaid package with a browser

The oracle records how Mermaid parses a diagram, measures its labels
and arranges its nodes and edges. Use those records to locate differences
between the browser and the native Roc implementation. The oracle runs
only during development and CI.

## Canonical browser environment

Use Node.js 22 or later. From the repository root, run
`npm ci --prefix tools/mermaid-oracle` to install the pinned Mermaid and
Puppeteer dependencies.

Measurements and pixel comparisons use Chrome on Linux x64 with the
[Inter font](fonts/Inter-Regular.ttf). Chrome's glyph bounds can differ
across operating systems. The tools check Chrome's version and Linux user
agent before opening a browser context. They launch Chrome with its sandbox
disabled. Run the tools in an isolated environment with trusted inputs.

On Linux x64, Puppeteer can launch the pinned browser directly. On other
hosts, run the browser in a Linux container and keep the native Roc probe
on the host. Publish the debugging port only on loopback.

```sh
docker build --platform linux/amd64 -t roc-mermaid-oracle tools/mermaid-oracle
docker run --platform linux/amd64 --rm -d --name roc-mermaid-oracle -p 127.0.0.1:19222:9222 roc-mermaid-oracle
export MERMAID_ORACLE_BROWSER_URL=http://127.0.0.1:19222
```

Keep that environment variable set while running the comparisons. When
finished, run `docker stop roc-mermaid-oracle` and
`unset MERMAID_ORACLE_BROWSER_URL`.

## Record a case

Add a `.mmd` file under the appropriate directory in
[tests/mermaid](../../tests/mermaid/). Use the `unsupported-` prefix for a
flowchart case that Mermaid accepts and the Roc reader must report as
`Unsupported`.

The following commands write or check the `.oracle.json` files beside
the source files. Check mode needs no running browser.

```sh
node tools/mermaid-oracle/oracle.mjs record tests/mermaid/flowchart
node tools/mermaid-oracle/oracle.mjs check tests/mermaid/flowchart
```

Each cache key includes the source bytes, Mermaid and browser versions,
font, configuration and extractor. `record --force` replaces matching
records too. Inspect differences before committing, especially when
system fallback fonts change. CI records fresh references on Linux.

For flowcharts, regenerate the Roc expectations after reviewing the
reference records.

```sh
node tools/mermaid-oracle/golden.mjs tests/mermaid/flowchart package-mermaid/OracleFlowchart.roc
roc test package-mermaid/OracleFlowchart.roc --main=package-mermaid/main.roc --opt=dev
```

## Differential fuzzing

The [flowchart parser target](../../package-mermaid/fuzz_flowchart_parse.roc)
uses raw bytes. For UTF-8 inputs, the browser and native inspector can
read the same corpus files. Run these commands in `blueprint shell` to
use the nightly compiler for the fuzz target and Roc 0.1.0 for the
corpus inspector.

```sh
roc build --fuzz package-mermaid/fuzz_flowchart_parse.roc --output=fuzz_flowchart_parse
./fuzz_flowchart_parse run .roc-star/corpus/flowchart --time=600 --dictionary=tests/mermaid/fuzz/flowchart.dict
node tools/mermaid-oracle/oracle.mjs corpus .roc-star/corpus/flowchart tests/mermaid/fuzz/corpus-cache
roc-stable build tools/mermaid-oracle/inspect.roc --output=inspect
node tools/mermaid-oracle/triage.mjs ./inspect tests/mermaid/fuzz/corpus-cache .roc-star/corpus/flowchart
```

Reduce each unexplained difference to a named case and record it with
Mermaid. Add a `## fuzz regression:` expectation for the affected rule.

The [scaling target](../../package-mermaid/fuzz_flowchart_scaling.roc)
compares allocation and reallocation calls for one and eight copies of a
generated diagram. It also checks for leaks. Passing this check alone
does not bound execution time or cumulative bytes.

## Deliberate differences from Mermaid

| Source | Mermaid 12.2.0 with the oracle configuration | Roc output | Implementation |
| --- | --- | --- | --- |
| Label containing `>` without `<` | `a -> b` becomes `a - b` | Preserves `>` | `TextMeasure.roc` |
| `#quot;` and similar entities | Literal `&quot;` in SVG | Decodes the entity as HTML labels do | `FlowText.roc` |
| NUL in a label | Replacement character U+FFFD | Removes the NUL | `FlowText.roc` |
| `(-text-)` ellipse | Rendering fails | Measures and draws an ellipse | `FlowSize.roc` and `FlowDrawShape.roc` |

## Output stages

For a flowchart discrepancy, supply the recorded outputs of the earlier
stages to isolate the stage under test.

```sh
roc build package-mermaid/measure_sizes.roc --output=measure_sizes
node tools/mermaid-oracle/measure_compare.mjs ./measure_sizes tests/mermaid/flowchart tests/mermaid/measure

roc build package-mermaid/layout_dump.roc --output=layout_dump
node tools/mermaid-oracle/score.mjs --bin ./layout_dump --cases tests/mermaid/layout tests/mermaid/flowchart

roc build package-mermaid/draw_svg.roc --output=draw_svg
node tools/mermaid-oracle/visual.mjs ./draw_svg tests/mermaid/flowchart dist/mermaid-visual
```

`measure_compare.mjs` compares text boxes, line breaks and node sizes.
`score.mjs` compares placement, layer order, crossings and bounds against
Mermaid's ELK layout. `visual.mjs` writes side-by-side images, differences
and `scores.json` for drawings based on the same geometry.

After reviewing intentional sizing changes, regenerate the sizing tests.

```sh
node tools/mermaid-oracle/golden_sizes.mjs package-mermaid/OracleSizes.roc tests/mermaid/flowchart tests/mermaid/measure
roc test package-mermaid/OracleSizes.roc --main=package-mermaid/main.roc --opt=dev
```

## End to end

Compare complete flowchart drawings with the public `Mermaid.svg` operation.

```sh
roc build --opt=speed package-mermaid/mermaid_svg.roc --output=mermaid_svg
node tools/mermaid-oracle/e2e.mjs ./mermaid_svg dist/mermaid-e2e
```

The default cases come from `tests/mermaid/flowchart` and
`tests/mermaid/layout`. Add `--only name1,name2` to focus on named cases.
The report counts unsupported and rejected cases separately.

The score is the fraction of inked pixels without a match within one CSS
pixel. A lower score means closer agreement. If shifting the drawing by
up to four pixels improves the score substantially, check the view box
and placement. If the drawing stage alone matches but the complete drawing
differs, inspect sizing and layout.

## Other tools

- `measure_probe.mjs` inspects Chrome text measurements.
- `font_subset.mjs` builds the metrics-only copy of Inter for roc-font.
- `lexer_table.mjs` prints the compiled flowchart lexer, including
  lookaheads rewritten by Jison.
- `unicode_text_ranges.mjs` and `html_entities.mjs` generate character
  ranges and HTML entities for the parser.

## Closing the loop for every family

Use the native [probe](../../package-mermaid/oracle_dump.roc) to exercise
the production parser, layout and public SVG paths. Run from the repository
root after checking the reference files. These commands write results
under `dist/mermaid-oracle-results`.

```sh
mkdir -p dist
roc build --opt=speed --specialize=no package-mermaid/oracle_dump.roc --output=dist/mermaid-oracle-dump
node --test tools/mermaid-oracle/validate.test.mjs tools/mermaid-oracle/boundaries.test.mjs
ORACLE_DUMP="$PWD/dist/mermaid-oracle-dump" node --test tools/mermaid-oracle/validate.integration.test.mjs
node tools/mermaid-oracle/validate.mjs ./dist/mermaid-oracle-dump dist/mermaid-oracle-results
```

Open `report.json` and compare the default, reference and sized profiles.
The sized profile substitutes measured input dimensions while computing
its own positions, paths and group bounds. A difference confined to the
default profile can point to theme or measurement choices.

| Check | Requirement |
| --- | --- |
| Coverage | At least one accepted, rendered comparison per selected family |
| Source | Matching acceptance and semantics, with explicit unsupported cases |
| Geometry | Finite output, aligned endpoints and complete use of supplied sizes |
| Sized layout | Node and group boxes within one CSS pixel of the reference |
| Sized flowcharts | Same layers, ranks and ordering, with no additional crossings |
| Other families | Matching rendered text tokens, at most 5% unmatched ink and view dimensions within one CSS pixel |

The validator also rejects missing or stale records and failed probes.
Use `--families=sequence,entity,class,state` to narrow a local run. Use
`--report-only` only for diagnosis because it suppresses a failing exit.
CI retains the report, both SVGs and difference images even after a failure.
