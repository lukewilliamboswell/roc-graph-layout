# Native layout performance

## Run the checks

Use the [benchmark commands](benchmarks/README.md) with the same compiler
on both revisions. `blueprint run star -- growth` checks the instruction
growth of each workload on hosts with counters. Inspect time, allocation
calls, cumulative requested bytes and peak live bytes separately. For
example, a program that repeatedly copies one large list can have a small
live set while requesting gigabytes over a run.

On Apple Silicon with Roc `nightly-2026-12-12-a6ebb0e`, roc-star 0.10.0
and `--opt=speed`, all 404 scale cases completed with 1,224 measured samples.
All 1,179 observations shared with `315b9f1` matched. Each case
also returned the same result count and allocation counters on every run.
The growth suites cover 160 workloads and 854 cases. Of their
instruction ceilings, 133 are linear, 25 are n log n and two are quadratic.
The ceilings apply to the listed fixtures and ranges. They do not prove
worst-case complexity.

## Growth checks

The exponent describes the fit across the sizes in the row. A value near
one means doubling size roughly doubles instructions. The remaining
columns use the largest size. The reference is the migration
measurement reported in `e6585f8`. A dash marks a new control.
Instructions are in millions. Memory is in decimal MB. Other builds ran
concurrently, so prefer instructions to elapsed time for comparisons.

| Workload | Size | Exponent | Reference instructions | Current instructions | Requested MB | Peak live MB |
|---|---:|---:|---:|---:|---:|---:|
| circular cycle_chords (families) | 1,000–16,000 | 1.00 | 60.39 | 59.94 | 9.94 | 3.46 |
| circular star (families) | 1,000–16,000 | 1.01 | 35.52 | 35.79 | 5.55 | 1.82 |
| circular double_star (families) | 125–2,000 | 0.98 | — | 5.62 | 0.70 | 0.23 |
| circular parallel_hubs (families) | 125–2,000 | 1.00 | — | 4.41 | 0.88 | 0.32 |
| circular shuffled_hubs (families) | 125–2,000 | 0.96 | — | 5.88 | 0.73 | 0.23 |
| grouped nested star (families) | 50–800 | 1.05 | — | 224.94 | 18.11 | 4.90 |
| grouped model order (families) | 12–192 | 1.00 | — | 308.45 | 32.51 | 8.64 |
| grouped model order default seed (families) | 12–192 | 1.00 | — | 307.94 | 32.49 | 8.64 |
| grouped end labels (families) | 51–801 | 1.01 | — | 99.33 | 12.96 | 3.00 |
| grouped label control (families) | 51–801 | 1.00 | — | 87.65 | 8.19 | 2.15 |
| project ordered rules (families) | 125–2,000 | 0.98 | — | 2.51 | 1.52 | 0.34 |
| project reversed rules (families) | 125–2,000 | 0.98 | — | 2.56 | 1.56 | 0.37 |
| project backward rules (families) | 125–2,000 | 0.98 | — | 2.51 | 1.52 | 0.34 |
| project fractional rules (families) | 125–2,000 | 0.98 | — | 2.51 | 1.52 | 0.34 |
| project inward rules (families) | 125–2,000 | 0.99 | — | 3.72 | 1.79 | 0.51 |
| project cascade rules (families) | 125–2,000 | 0.99 | — | 3.90 | 1.79 | 0.51 |
| constrained exact disconnected, one iteration (families) | 125–2,000 | 0.98 | — | 4.03 | 2.00 | 0.43 |
| constrained exact edgeless, one iteration (families) | 125–2,000 | 0.94 | — | 1.53 | 1.53 | 0.33 |
| constrained exact path, zero iterations (families) | 125–2,000 | 0.99 | — | 2.85 | 1.39 | 0.33 |
| stress disconnected exact placement (families) | 125–2,000 | 1.00 | — | 2.07 | 0.68 | 0.28 |
| stress disconnected exact layout (families) | 125–8,000 | 1.06 | — | 38.56 | 9.34 | 1.58 |
| stress disconnected pivots layout (families) | 125–8,000 | 1.03 | — | 74.98 | 11.54 | 1.74 |
| prepare exact path (families) | 125–100,000 | 0.99 | — | 39.90 | 11.20 | 8.00 |
| prepare exact folded_path (families) | 125–100,000 | 0.99 | — | 39.90 | 11.20 | 8.00 |
| prepare exact cycle (families) | 125–100,000 | 1.00 | — | 43.27 | 11.20 | 8.00 |
| prepare exact star (families) | 125–100,000 | 0.99 | — | 35.70 | 11.20 | 8.00 |
| prepare exact double_star (families) | 125–100,000 | 0.99 | — | 35.71 | 11.20 | 8.00 |
| prepare exact binary (families) | 125–100,000 | 0.99 | — | 47.72 | 18.40 | 12.80 |
| prepare exact comb (families) | 125–100,000 | 0.99 | — | 47.39 | 18.40 | 12.80 |
| prepare exact clique_edges (families) | 496–130,816 | 0.98 | — | 34.11 | 3.21 | 3.18 |
| prepare exact bipartite_edges (families) | 256–65,536 | 0.96 | — | 19.30 | 2.16 | 2.14 |
| prepare exact parallel_cycle_edges (families) | 256–65,536 | 0.95 | — | 14.01 | 1.11 | 1.07 |
| overlap column (families) | 125–2,000 | 0.98 | — | 0.08 | 0.00 | 0.00 |
| constrained binary per reachable pair (families) | 496–130,816 | 0.93 | — | 38.07 | 0.55 | 0.13 |
| constrained path, one iteration (families) | 32–256 | 1.70 | 65.90 | 5.92 | 0.26 | 0.05 |
| constrained path, 16 pivots (families) | 125–2,000 | 0.99 | — | 19.16 | 2.51 | 0.59 |
| compound rows (families) | 125–2,000 | 1.00 | 435.59 | 5.67 | 1.60 | 0.74 |
| overlap pairs (families) | 125–2,000 | 1.02 | — | 3.53 | 1.13 | 0.29 |
| overlap column_pairs (families) | 64–1,024 | 0.93 | — | 0.38 | 0.12 | 0.04 |
| overlap column_groups (families) | 64–1,024 | 1.01 | — | 1.27 | 0.16 | 0.04 |
| overlap column_shuffled (families) | 64–1,024 | 1.03 | — | 3.73 | 0.61 | 0.23 |
| overlap column_chain (families) | 64–1,024 | 1.01 | — | 1.29 | 0.16 | 0.04 |
| overlap mixed_row (families) | 125–2,000 | 0.96 | — | 0.59 | 0.22 | 0.09 |
| overlap mixed_column (families) | 125–2,000 | 0.96 | — | 0.59 | 0.21 | 0.08 |
| metrics mixed endpoints (families) | 1,000–16,000 | 0.82 | 16.63 | 2.17 | 0.03 | 0.03 |
| metrics mixed endpoints spaced (families) | 1,000–16,000 | 0.88 | — | 3.33 | 0.03 | 0.03 |
| metrics orthogonal (families) | 125–16,000 | 1.00 | — | 20.11 | 1.54 | 1.54 |
| metrics orthogonal_clear (families) | 125–16,000 | 0.99 | — | 13.67 | 1.54 | 1.54 |
| metrics diagonal_pairs (families) | 125–2,000 | 1.01 | — | 0.45 | 0.08 | 0.08 |
| metrics diagonal_column (families) | 125–2,000 | 1.01 | — | 0.47 | 0.08 | 0.08 |
| metrics fractional_strip (families) | 125–2,000 | 0.99 | — | 0.10 | 0.00 | 0.00 |
| metrics separation spread (families) | 125–2,000 | 1.00 | — | 0.20 | 0.00 | 0.00 |
| metrics separation pileup (families) | 125–2,000 | 1.00 | — | 0.20 | 0.00 | 0.00 |
| metrics separation mixed_dense (families) | 125–2,000 | 1.00 | — | 0.20 | 0.00 | 0.00 |
| metrics separation mixed_grid (families) | 125–16,000 | 1.05 | — | 11.61 | 0.16 | 0.16 |
| metrics separation mixed_shuffled (families) | 125–16,000 | 1.05 | — | 11.61 | 0.16 | 0.16 |
| metrics stress clique_edges (families) | 496–130,816 | 0.98 | — | 28.92 | 2.13 | 2.12 |
| metrics stress bipartite_edges (families) | 256–65,536 | 0.98 | — | 18.39 | 1.08 | 1.07 |
| metrics stress parallel_cycle_edges (families) | 256–65,536 | 0.98 | — | 30.27 | 1.09 | 1.07 |
| metrics disconnected stress (families) | 1,000–16,000 | 1.02 | 7.02 | 6.54 | 1.12 | 0.83 |
| route shared_port (families) | 125–2,000 | 1.13 | 71,587.97 | 165.89 | 20.48 | 4.73 |
| route shared port without refinement (families) | 125–2,000 | 1.06 | 13,560.41 | 70.99 | 18.68 | 4.73 |
| layers wide (flow) | 50–800 | 0.99 | 44.37 | 15.97 | 1.55 | 0.52 |
| labels wide (flow) | 50–800 | 1.02 | 97.86 | 7.37 | 3.20 | 0.66 |
| layout wide (flow) | 50–800 | 0.99 | 514.75 | 84.32 | 6.96 | 1.68 |
| place and route independent copies (flow) | 8–64 | 1.00 | 162.00 | 152.78 | 14.23 | 3.00 |
| layout grid (layered) | 125–2,000 | 1.02 | 1,644.61 | 146.07 | 22.80 | 4.75 |
| layout dense (layered) | 125–2,000 | 1.08 | 26,159.25 | 5,260.05 | 414.94 | 24.52 |
| layout wide (layered) | 125–2,000 | 1.03 | 70,592.61 | 190.84 | 33.28 | 9.55 |
| layout deep (layered) | 125–2,000 | 1.00 | 978.85 | 601.82 | 65.69 | 5.01 |
| route dag (layered) | 125–2,000 | 1.18 | 275.15 | 249.19 | 29.02 | 2.53 |
| route grid (layered) | 125–2,000 | 1.04 | — | 99.09 | 15.16 | 4.34 |
| route deep (layered) | 125–2,000 | 0.94 | — | 254.76 | 25.19 | 4.35 |
| route dense (layered) | 125–2,000 | 1.07 | — | 2,849.70 | 115.34 | 20.79 |
| route dense without refinement (layered) | 125–2,000 | 1.03 | — | 541.23 | 58.73 | 16.79 |
| route wide (layered) | 125–2,000 | 1.04 | 70,864.90 | 142.55 | 24.11 | 9.11 |
| rank grid (layered) | 125–2,000 | 1.01 | 1,456.94 | 1.20 | 0.12 | 0.09 |
| rank dag (layered) | 125–2,000 | 1.04 | 90.38 | 9.53 | 1.15 | 0.53 |
| rank dense (layered) | 125–2,000 | 1.01 | 49.42 | 3.71 | 0.22 | 0.19 |
| virtual chains chain (layered) | 125–2,000 | 1.02 | — | 0.47 | 0.16 | 0.16 |
| virtual chains longspan (layered) | 32–512 | 1.85 | 9.80 | 3.93 | 2.65 | 2.65 |
| virtual chains per expanded edge (layered) | 255–65,535 | 0.92 | — | 3.93 | 2.65 | 2.65 |
| order dag (layered) | 125–2,000 | 1.17 | 94.85 | 20.34 | 0.68 | 0.24 |
| order dense (layered) | 125–2,000 | 1.09 | 1,278.27 | 314.88 | 8.61 | 3.94 |
| crossings dense (layered) | 125–2,000 | 1.02 | 55.44 | 18.96 | 2.90 | 2.90 |
| crossings one repeated target (layered) | 8–128 | 1.02 | — | 4.37 | 0.79 | 0.79 |
| crossings two repeated targets (layered) | 8–128 | 1.01 | — | 5.87 | 0.86 | 0.79 |
| transpose fan (layered) | 125–2,000 | 1.04 | — | 2.32 | 0.27 | 0.10 |
| transpose fan_control (layered) | 125–2,000 | 0.99 | — | 1.10 | 0.03 | 0.02 |
| adjacency empty (paths) | 1,000–16,000 | 1.04 | — | 0.17 | 0.13 | 0.13 |
| adjacency binary (paths) | 1,000–16,000 | 1.01 | — | 1.10 | 0.38 | 0.38 |
| adjacency star (paths) | 1,000–16,000 | 1.01 | — | 1.10 | 0.38 | 0.38 |
| adjacency mixed (paths) | 1,000–16,000 | 0.99 | — | 2.40 | 0.64 | 0.64 |
| components binary (paths) | 1,000–16,000 | 1.02 | — | 0.78 | 0.26 | 0.26 |
| components star (paths) | 1,000–16,000 | 1.02 | — | 0.78 | 0.26 | 0.26 |
| components mixed (paths) | 1,000–16,000 | 1.02 | — | 1.13 | 0.26 | 0.26 |

Sizes count nodes in the layered suite and nodes per layer for the two
transpose fixtures. In the family suite, routing and crossing counts use edges.
Overlap removal uses boxes. Coordinated flows count edges or repeated copies.
The rows marked per expanded edge and per reachable pair use those
counts as the size. The repeated-target rows count pairs of layers.
All preparation and scoring rows ending in `_edges` count input edges.
All other preparation rows count nodes.
Use the workload name before the parentheses to select it in the
corresponding benchmark executable.

## Ranking and ordering

The grid ranking control isolates a graph whose edges already meet their
minimum spans. Returning those ranks avoids unnecessary exchanges. For
integer weights, the DAG workload updates cuts along the exchange cycle.
At 2,000 nodes its candidate index raised peak live memory from 0.31 to
0.53 MB. Wide cuts can exhaust the index budget and require scans.
Fractional or very large weights retain the original summation order.

For long edges, compare the number of source nodes with the number of
unit edges produced by splitting. The long-span fixture produces
quadratically many unit edges. The separate `virtual chains per expanded
edge` workload checks linear growth against that output size. Reserving
the whole expansion once and sharing slices between layers cut allocation
calls from 1,564 to seven at 1,024 nodes. Against `f3d1140`, instructions
fell from 37.18 million to 16.08 million, time from 2.11 ms to 875 µs,
requested memory from 20.0 to 10.1 MiB and peak live memory from 12.2 to
10.1 MiB. On a plain chain of 2,000 nodes, calls fell from 2,007 to five.

Run the `sparse-bridges` example in `fuzz_layered_scaling.roc` to check
a graph where connecting copies changes the ranking work. One copy
already meets all minimum spans. With bridges, different sources need
different starting ranks. Walking each connected component in both
directions tests whether all spans can still be met exactly. Isolated
nodes need no traversal. In the optimized build, 2 through 64 joined
copies all took 18 allocations. Keep the development build in the checks
too. Its allocation counts depend on the compiler.

For layers up to 64 nodes wide, two bit masks track the first two
edges to each position. A counter covers further edges to one hub.
The two-target control requires the general counter. Both defer
counting edges from the current source until all its queries finish,
so edges leaving the same node never count as crossings.

Direct adjacency offsets, the narrow counter and shared median buckets
reduced dense ordering at 2,000 nodes from 24.30 to 15.65 ms. Against
`da19da0`, instructions fell from 428.26 to 311.85 million, allocation
calls from 91,894 to 31,983 and requested memory from 26.75 to 8.61 MB.
Peak live memory fell from 3.99 to 3.94 MB. Counting crossings alone
took seven allocations, down from 2,006.

The `transpose fan` case moves a hub past each neighbor. Looking up
each position in the sorted list of neighbors avoids rescanning that
list for each swap. At widths of 500, 1,000 and 2,000, the pass fell
from 5.23, 18.47 and 69.11 million instructions to 0.60, 1.23 and 2.54
million. For a DAG, compare the number of rounds as well as the number
of edges after splitting. The smallest case stopped after two rounds.
The larger cases ran four.

## Preparation and position hints

Use the `prepare chain` cases to isolate validation of one rule at a
time. At 2,000 nodes, attaching both ends of every edge requested
385 MB when duplicate checks scanned earlier declarations. Indexing
the endpoints reduced that to 1.38 MB and preserved which declaration
gets the diagnostic.

The `hints chain reflow` case supplies a position for every node. At
2,000 nodes, looking up the last valid hint by node cut requests from
198 MB to under 6 MB, while peak live memory rose from 0.39 to 0.47 MB.
The wide cases test preserving a preferred order and resolving a conflict
with a required order. Many conflicting rules can still cause repeated
searches and moves.

## Routing quality and cost

The wide layout routes many long legs. Bounding boxes let the router skip
empty ranges, and shared-length scores can combine whole subtrees when
the sum is exact. The grid control exposed a cost when short legs arrived
in diagonal order. Short routes use spatial cells to keep nearby edges
together. For a tall or wide drawing, strips can keep nearby connections
together along one axis. Shared endpoint segments need one contact check
across the candidate routes. Compare the two shared-port rows to separate
refinement from route construction. Both can grow faster than linearly.

On dense drawings, different routes between the same two corners
can inspect the same cells. Count contacts for both elbows and the
three-leg channel in one scan when the rectangle is small. At 2,000
nodes this reduced the default route search from 3.78 to 2.85 billion
instructions and from 517 to 440 ms. Both builds made 807,089 calls,
requested 115.34 MB and peaked at 20.79 MB. With no refinement the
cost fell from 688 to 540 million instructions. With no penalty for
shared paths, both builds used about 604 million instructions.

The `sorted-shared-port` example in `fuzz_route_ports.roc` repeats a
group of 29 ends. On Roc 0.1.0 with `--opt=dev`, copying ordered runs
at each merge level accounted for 15,314 allocations at 64 groups.
Returning the original order after one scan cut total ranking allocations
from 19,393 to 1,990. The optimized nightly build also benefits.

| Ordered groups | Time (µs) | Instructions | Allocation calls | Requested bytes | Peak live bytes |
|---|---:|---:|---:|---:|---:|
| 16 | 2.33 | 43,737 | 3 | 18,592 | 11,160 |
| 32 | 4.71 | 86,377 | 3 | 37,152 | 22,296 |
| 64 | 8.96 | 171,657 | 3 | 74,272 | 44,568 |

At 64 groups the previous optimized build took 19 µs and 375,773
instructions. Reversing the ends within each group still took about
1.28 million instructions in both builds.

The `route dense` and `unguided-dense` checks include a 1,000-node
drawing where one long connection dominates the cost. Its first path
clears the boxes. Each of four improvement passes used to visit another
80,000 states before proposing an elbow through node 959. Keeping the
clear route when a local search fails reduced the cost from 77.25 to
3.28 billion instructions. Capping the extra search margin from leg
length at 1,024 units reduced it to 1.91 billion. The first route can
still search the whole drawing if necessary. Compare with 1,250 nodes,
where the initial search also had a long detour.

All 77 reference drawings, including thirteen dense sizes, retained the same
point coordinates in source order. The scale check measures the router
first, then checks clearances, bends and crossings. At 1,000 nodes its
limits are 15,926 bends and 59,708 proper crossings across 7,964 edges.
The search windows are a heuristic. Other drawings can choose different
paths or require a wider search.

The scale harness measured the following medians on `da19da0`. At 1,000 nodes the
same harness at `59c6ed5` took 5,847 ms, requested 726.08 MB and peaked
at 86.55 MB. All 621 observations shared with that run matched.

| Unguided nodes | Time (ms) | Allocation calls | Requested MB | Peak live MB |
|---|---:|---:|---:|---:|
| 125 | 89.28 | 32,016 | 6.78 | 0.96 |
| 250 | 194.21 | 66,914 | 17.42 | 2.35 |
| 500 | 398.34 | 136,751 | 28.69 | 4.65 |
| 1,000 | 882.96 | 276,633 | 60.09 | 9.63 |
| 1,250 | 932.62 | 348,268 | 74.41 | 10.56 |
| 1,500 | 1123.25 | 417,519 | 89.57 | 14.63 |
| 2,000 | 1502.48 | 557,564 | 115.34 | 18.85 |

The parallel-track fixture puts three edges between each pair of nodes.
At 30, 60 and 120 edges the original routes crossed 20, 40 and 80 times.
Ordering the turns removed every crossing while keeping two bends per
edge. At 120 edges, allocation calls fell from 3,110 to 844 and requested
bytes from 745,449 to 589,417. Peak live bytes rose from 127,792 to
130,672. The disjoint control stayed at 559 allocation calls and 295,817
requested bytes. The same-port loop control now has four turns per edge.
Its previous zero bends came from collapsed loops.

Use the [routing quality tests](package/fuzz_route_quality.roc)
to check the drawing itself. Run the fixed regressions first, then vary
the gaps, port order and obstacles with coverage instrumentation.
The 12 named scenes include a single detour and a zigzag past four
walls. For two to four separated walls, an independent calculation
tries each clear row at every wall and keeps the cheapest way to reach
it. The route must match the minimum length plus turn penalties, also
when the drawing is reflected or the obstacles arrive in reverse order.
That optimum applies only to these wall fixtures.

```sh
roc test package/fuzz_route_quality.roc
mkdir -p .roc-star/corpus/fuzz_route_quality
roc build --fuzz package/fuzz_route_quality.roc --output=.roc-star/route-quality
.roc-star/route-quality run .roc-star/corpus/fuzz_route_quality --seed=9 --runs=3000
```

When a route looks wrong, reduce it to the boxes and connections that
still trigger the problem. Check a measurable property such as clearance
or the number of bends in both orientations. Keep a failing input as a
named example and a regression test. For larger drawings,
`blueprint run check` tests the paths in the build pipeline, cloud deployment and UML
component examples before comparing the SVGs. The
[Routing quality workflow](.github/workflows/fuzz.yml) runs six campaigns
on the default branch on Mondays and on request. It saves reports and
reproducers.

## Grouped flows and labels

The public grouped cases include import, ordering, placement and export.
For each series below, the first row uses the code at `ac2884f`. Each
cell gives medians in increasing size order. The nested star has 100,
300 and 1,000 nodes. The mixed-order graph has 24, 48 and 96.

| Layout | Time (ms) | Allocation calls | Requested MB | Peak extra MB |
|---|---:|---:|---:|---:|
| Nested star, reference | 8.81 / 64.40 / 272.31 | 14,059 / 40,799 / 134,431 | 3.52 / 18.85 / 151.83 | 0.52 / 1.74 / 5.63 |
| Nested star | 9.08 / 57.35 / 258.26 | 13,455 / 38,995 / 128,427 | 2.14 / 6.94 / 22.29 | 0.52 / 1.72 / 5.58 |
| Mixed order, reference | 23.49 / 45.65 / 130.13 | 25,430 / 50,315 / 99,864 | 6.51 / 19.36 / 62.87 | 0.90 / 1.98 / 4.15 |
| Mixed order | 23.15 / 45.01 / 129.06 | 24,651 / 48,760 / 96,757 | 3.50 / 7.44 / 15.42 | 0.90 / 1.97 / 4.14 |

On the largest nested star, indexing segments and adding group ports in
batches cut import requests from 25.60 to 5.08 MB. Reusing ordering
tables cut that phase from 101.83 to 2.21 MB. The lower traffic had a
much smaller effect on elapsed time and peak memory.

For mixed order, skipping the unused endpoint table saved only 56 KB
at 96 nodes. The remaining copies depended on the seed. Updating changed
port orders after releasing the previous node table brought the default
seed to 15.42 MB too. The zero-work control requested no bytes. The scale
runner checks requested bytes per node separately from instruction growth.

Use the label-free control before attributing high costs to endpoint
labels. On the wide fixture at 200, 400 and 800 edges, the isolated label
phase went from 1.47, 4.26 and 13.13 MB requested to 0.78, 1.66 and
3.02 MB. Equal-depth boxes use the first available lane. With unequal
depths the work can still depend on the number of overlapping spans.

In the public grouped layout, small nodes can place several ports at
one coordinate. A prepared star with 200, 400 and 800 edges requested
4.90, 16.69 and 61.40 MB. Retaining only necessary dependencies in an
ordered fan reduced that to 1.32, 2.66 and 5.51 MB. All 15 complete
native layout comparisons matched. Identical spans, arbitrary crossing
orders and mixed port groups can still require pairwise work.

The layering fuzz target compares eight copies with 32 and checks
`large <= 8 * small + 8192` allocation and reallocation calls.
Use `package/measure_flow_layering.roc` to isolate preparation, a control
and layer assignment. Keep the compiler and optimization mode with these
results.

On Roc 0.1.0 with the development backend, the dense mixed-order example
at 8, 16 and 32 copies requested 1.89, 6.83 and 29.19 MB when node
comparisons maintained the transitive relation table. Keeping the merge
order and comparing the two nodes directly reduced requests to 1.12,
2.35 and 5.25 MB. Allocation calls fell from 17,952, 55,478 and 203,549
to 11,452, 22,720 and 45,211. The zero-work control allocated nothing.
The retained guard passed on both compilers. A native comparison against
the stateful ordering matched on 20,000 inputs. Port ordering still uses
the relation table.

## Force layout

The disconnected fixture contains short paths. The hinted control uses
zero iterations and skips packing. It still requested 32.34 MB for
2,000 nodes when each component rebuilt a node-sized lookup and scanned
every edge. Preparation now groups nodes and springs once in source
order. The table compares medians at 500, 1,000 and 2,000 nodes with
the implementation at `f30d260`.

| Disconnected placement | Time (µs) | Allocation calls | Requested MB | Peak live MB |
|---|---:|---:|---:|---:|
| Hinted, reference | 153 / 547 / 2,023 | 1,253 / 2,503 / 5,003 | 2.08 / 8.17 / 32.34 | 0.02 / 0.04 / 0.08 |
| Hinted | 16 / 31 / 63 | 501 / 1,001 / 2,001 | 0.05 / 0.10 / 0.19 | 0.01 / 0.02 / 0.03 |
| One iteration, reference | 340 / 948 / 2,788 | 3,416 / 6,804 / 13,615 | 2.54 / 9.07 / 34.17 | 0.03 / 0.06 / 0.11 |
| One iteration | 174 / 352 / 717 | 2,414 / 4,802 / 9,613 | 0.49 / 0.97 / 1.96 | 0.03 / 0.06 / 0.11 |
| Including preparation | 187 / 380 / 782 | 2,447 / 4,839 / 9,654 | 0.58 / 1.16 / 2.38 | 0.04 / 0.09 / 0.18 |

Coincident hints test the seeded jitter that separates stationary nodes.
The first stationary node triggers a single check for repeated positions.
Identical positions take one scan. Mixed positions may need sorting.
A connected star still uses a spatial tree to approximate repulsion.
Setting the opening angle to zero requests exact pairwise forces.

## Graph indexing and exact distances

Measure adjacency construction separately from finding components.
At 16,000 nodes, indexing a binary tree took 142 µs and 39 allocations
on `da19da0`. Using the final offsets as write cursors removed the
temporary edge and cursor lists. The same case took 59 µs and two
allocations. Instructions fell from 1.98 to 1.05 million, requested
memory from 1.9 MiB to 375 KiB and peak memory from 836 to 375 KiB.
The mixed fixture adds loops and repeats each edge. Check that each
node's neighbors still follow the original edge order.

For exact preparation at 512 nodes, compare the following cases with
`7d1e28b`. The complete and bipartite graphs have enough distinct
neighbors to prove that every pair is at most two hops apart. The
cycle has as many edges as the bipartite graph, but each node has only
two distinct neighbors. Removing duplicates for distance queries lets
it use the cycle index. All edges still contribute to the physical unit.

| Input | Time (ms) | Instructions (millions) | Allocation calls | Requested MiB | Peak live MiB |
|---|---:|---:|---:|---:|---:|
| Complete, reference | 85.40 | 1,900 | 14 | 3.1 | 3.0 |
| Complete | 2.22 | 35.63 | 16 | 3.1 | 3.0 |
| Bipartite, reference | 44.20 | 959.88 | 14 | 2.1 | 2.0 |
| Bipartite | 1.26 | 20.36 | 16 | 2.1 | 2.0 |
| Parallel cycle, reference | 47.69 | 959.90 | 14 | 2.1 | 2.0 |
| Parallel cycle | 0.98 | 14.47 | 15 | 1.1 | 1.0 |

These cases take linear work in the input edge count. For a sparse
component with several cycles and few neighbors per node, preparation
can still search from every source. A tree with one extra edge exposed
the tradeoff. Storing a tree index plus distances from one endpoint of
that edge cut preparation to 83 µs at 2,000 nodes. Five exact iterations
including preparation rose from 87 to 124 ms. Keep that solve control
when evaluating alternatives to the full table.

## Constraints and overlap

Exact stress visits every reachable pair on each iteration. Preparing
trees and simple cycles needs linear space. At 2,000 nodes, preparing
a path fell from 278.63 million instructions to 914 thousand. Time fell
from 16.46 ms to 69 µs, allocation calls from 41 to 39, requested memory
from 15.7 MiB to 455 KiB and peak live memory from 15.4 MiB to 161 KiB.

The folded path interleaves the two ends in source order. It costs
about as much as the ordered path. Adding a chord to the cycle, however,
requires the general pair table and took 279 million instructions at
the same size. Choose `Pivots(k)` to limit the number of rows. Nodes
without a reachable pivot receive no stress pull. At zero iterations
both modes skip distance preparation.

On a binary tree of 2,000 nodes, indexing the preorder depths reduced
preparation from 278.74 million instructions to 1.17 million and from
14.49 ms to 79 µs. Allocations rose from 42 to 43. Requested memory
fell from 15.7 MiB to 596 KiB and peak live memory from 15.5 MiB to
255 KiB. A comb took 76 µs. Adding one edge between the root's children
forced the general table and took 14.43 ms.

Fitting only the first five sizes from 125 to 2,000 nodes classified
both tree preparations as n log n. Keep those sizes and run through
100,000 nodes before judging the trend. The longer series fits linear
growth and uses about 13 MB of live memory at its largest size.

A range query costs more than a lookup in a dense table. With the tree
index alone, five exact iterations on a 1,000-node binary tree took
59 ms. Computing both endpoint updates and the error in the same pass
reduced this to 26 ms. One sum per node keeps additions in source order.
The optimized and reference solves matched on 30,000 generated graphs,
including coordinate bits and convergence results for both stress and
constrained layouts.

| Binary tree, five iterations | Time (ms) | Instructions (millions) | Allocation calls | Requested MiB | Peak live KiB |
|---|---:|---:|---:|---:|---:|
| Pair table (`f3d1140`) | 36.58 | 681.84 | 181 | 5.74 | 4,121 |
| Tree index (`8b67391`) | 59.04 | 1,106.02 | 182 | 1.98 | 258 |
| Tree index and combined step | 26.06 | 463.24 | 187 | 2.09 | 247 |

Compare the one-call constrained layouts on `f3d1140` at 1,000 nodes with
the same inputs on `e422cc6`. Each row uses one iteration unless specified. The
disconnected graph has paths of four nodes. Isolated nodes need no pairs.

| Input | Time (µs) | Instructions (millions) | Allocation calls | Requested MB | Peak live MB |
|---|---:|---:|---:|---:|---:|
| Path, reference | 13,186 | 217.90 | 2,108 | 25.15 | 8.18 |
| Path | 10,142 | 143.90 | 106 | 1.10 | 0.22 |
| Disconnected, reference | 4,598 | 88.11 | 2,107 | 25.09 | 8.18 |
| Disconnected | 191 | 2.14 | 105 | 1.05 | 0.22 |
| Isolated, reference | 4,436 | 87.04 | 2,093 | 24.91 | 8.18 |
| Isolated | 64 | 0.72 | 84 | 0.80 | 0.18 |
| Path, zero iterations, reference | 7,412 | 123.75 | 2,086 | 24.88 | 8.16 |
| Path, zero iterations | 136 | 1.40 | 55 | 0.68 | 0.16 |

At 250, 500 and 1,000 nodes, preparing and placing disconnected paths
with graph stress took 0.31, 0.61 and 1.25 million instructions. This
control stops before overlap removal. Compare it with a full layout
before attributing growth to distance calculations.

The controls below run just the projection solver at 2,000 variables.
The reference uses `e422cc6`. The backward chain adds the same gap
repeatedly. Computing that sequence once preserves rounding even at
a gap of 0.1. In the star every rule points at the center. In the
cascade the last merge forces the preceding links to move.

| Projection | Time (µs) | Instructions (millions) | Allocation calls | Requested KiB | Peak live KiB |
|---|---:|---:|---:|---:|---:|
| Forward, reference | 45 | 0.69 | 8 | 203.2 | 140.7 |
| Forward | 8 | 0.13 | 2 | 31.3 | 31.3 |
| Backward, reference | 5,240 | 114.52 | 8 | 203.2 | 140.7 |
| Backward | 8 | 0.13 | 2 | 31.3 | 31.3 |
| Star, reference | 10,950 | 144.49 | 8 | 203.2 | 140.7 |
| Star | 68 | 1.31 | 11 | 297.0 | 218.8 |
| Cascade, reference | 11,770 | 232.49 | 8 | 203.2 | 140.7 |
| Cascade | 73 | 1.50 | 11 | 297.0 | 218.8 |

The second index costs memory, but lets a merge scan the smaller set
of incident rules when offsets are exact. Varying fractional gaps may
still require individual additions to preserve rounding. Overlapping
ranges of active rules can cause repeated scans.

Ordered grids and columns of 250, 500 and 1,000 separated boxes needed
zero allocations. A shuffled placement can use a sorted sweep to prove
separation. If the largest dimensions cannot certify clearance, compare
the mixed row and column with pairs that need movement. The first pass
looks along the longer axis. Each box searches far enough to find
neighbors up to its own size. The larger of two boxes owns the comparison.

At 2,000 mixed-height boxes in one column the scan cut peak live memory
from 115 MiB to 78 KiB. Isolated pairs in a column can move independently
when their projected ranges stay apart. At 1,024 boxes that control fell
from 248 million instructions to 386 thousand. For groups of four at
the same size, proving that the projected ranges stay separate reduced
the cost from 388 million to 1.27 million instructions. Shuffling the
input brings sorting back into the cost. When projected ranges overlap
and the ordered pass cannot establish the result, the general solver
can still need quadratic storage for constraints. Equal boxes piled at one
center have a separate linear projection when rounding permits.

For disconnected paths of four nodes, compare the full stress layout
with the placement control. The full layout clears overlaps after packing.
Across 8,000 nodes, the old vertical pass generated rules for distant
boxes in the same column. Small groups of equal boxes now use a bound
on how far any group member can move. That bound lets the pass skip
distant rules. Groups of more than four nearby boxes, mixed sizes and
uncertain clearances can still require the general solver.

On this nightly, grouping the solver inputs in a record also changed
peak memory for disconnected paths. At 8,000 nodes the scale harness
measured 1.82 MB in exact mode and 1.98 MB with 16 pivots, down from
2.39 MB and 3.19 MB on `74bfa0d`. Allocation counts and total bytes
requested stayed the same across all 360 cases.

These measurements isolate overlap removal after one iteration with 16
pivots. The reference is the same placement before the change in
`f8192e1`. The extra index raises allocation counts but reduces both
the total bytes requested and the peak live memory.

| Nodes | Time (ms) | Instructions (millions) | Allocation calls | Requested MiB | Peak live MiB |
|---|---:|---:|---:|---:|---:|
| 1,000, reference | 2.69 | 22.88 | 73 | 3.3 | 1.5 |
| 1,000 | 0.28 | 2.55 | 90 | 0.67 | 0.18 |
| 8,000, reference | 69.11 | 597.75 | 81 | 60.4 | 29.0 |
| 8,000 | 3.39 | 25.65 | 105 | 5.5 | 1.5 |

## Circular, radial and packing controls

For circular placement, two adjacent hubs expose the cost of comparing
every neighbor of one hub with every neighbor of the other. Indexing the
moving hub's neighbors in cyclic order reduced the cost at 2,000 nodes
from 27.16 to 5.61 million instructions and from 1.59 ms to 412 µs.
That took one extra allocation and 8,008 more requested bytes. Peak
live memory stayed at 228,023 bytes. The single-star control rose from
4.31 to 4.37 million instructions. Compare the shuffled and parallel
cases to check how the index handles ties and unsorted neighbors.

For radial placement, compare disconnected components with a single path.
Both use a shared queue and write ring depths directly into the result.
The native 30,000-node path requested 19,088,103 bytes.

For packing, reverse and alternating extents at 250, 500 and 1,000 boxes
requested 26,032, 52,032 and 104,032 bytes in four allocations. Equal
boxes requested 20,024, 40,024 and 80,024 in three. Recheck all three
orders after a compiler change.

## Counting crossings and measuring stress

For box clearance, compare separated boxes with a pile at one point.
Both take a scan with no allocations when the bounds prove that no
pairs or all pairs overlap. For a mixed grid of 2,000 boxes, checking
nearby cells reduced the cost from 6.52 to 1.43 million instructions
and from 486 to 87 µs. Allocation calls fell from 19 to two, requested
memory from 422 to 20 KiB and peak memory from 172 to 20 KiB. The
cell table has at most four entries per box. After 24 candidate checks
per box on average the algorithm falls back to the sweep. Coordinates
outside the exact grid may still require pairwise comparisons.

For lines between two columns, repeating the same ports lets a small
table count crossings by endpoint order. At 16,000 edges this reduced
mixed endpoints from 15.42 to 2.17 million instructions and from 938 to
125 µs. Calls fell from nine to two, requested memory from 1.3 MiB to
30 KiB and peak memory from 750 to 30 KiB. Multiplying port spacing
by 1,000 took 174 µs with the same memory. Sparse, irregular endpoints
can still require sorting.

For ordered orthogonal segments, the horizontal rows reaching a vertical
leg form a contiguous interval. Moving the interval ends as each leg
arrives reduced the 2,000-route fan from 3.23 to 2.39 million instructions
and from 270 to 181 µs. Allocation calls fell from 13 to three, requested
memory from 406 to 188 KiB and peak memory from 297 to 188 KiB.
Shuffling the fan kept the general sweep at 4.5 million instructions.

For sparse diagonals, compare small groups that cross with an entire
strip whose endpoints reverse order. At 2,000 segments, pruning distant
pairs reduced the first case from 70.08 million to 457 thousand
instructions and from 3.57 ms to 26 µs. Both runs made two allocations
and peaked at 78 KiB. The strip can use endpoint order even on a
fractional grid when the arithmetic is exact. Arbitrary segments with
overlapping bounds can still require all pairwise tests. Preserve the
rounded orientation signs when testing nearly collinear segments.

Stress scoring reuses traversal buffers and visits reachable nodes.
When the number of edges exceeds the node count, scoring checks the
same distinct-degree bound as exact distance preparation. The reference
for the following 512-node scores is `315b9f1`. The scores include
indexing and summation in source order. The binary tree and disconnected
controls skip the extra index. Their allocation counts and byte totals
stayed the same, with slightly more instructions.

| Score | Time (ms) | Instructions (millions) | Allocation calls | Requested MiB | Peak live MiB |
|---|---:|---:|---:|---:|---:|
| Complete, reference | 152.18 | 2,030 | 8 | 2.0 | 2.0 |
| Complete | 1.94 | 26.55 | 10 | 2.0 | 2.0 |
| Bipartite, reference | 78.95 | 1,030 | 8 | 1.0 | 1.0 |
| Bipartite | 1.34 | 17.22 | 10 | 1.0 | 1.0 |
| Parallel cycle, reference | 88.73 | 1,030 | 8 | 1.0 | 1.0 |
| Parallel cycle | 1.99 | 30.26 | 12 | 1.0 | 1.0 |

The sum still includes every reachable pair with positions. A connected
path therefore requires quadratic work in its node count. Check the
score against a full traversal when a path crosses unpositioned nodes.

## Reporting costs

Report generation runs outside the timed layout. With Roc 0.1.0,
grouping 512 samples by case before computing medians cut summary
generation from 27.03 to 1.29 ms for groups of three cases per series.
Requested memory fell from 194 to 4.7 MiB. A single series and cases
in reverse order showed similar gains. Comparing two files uses the
last successful sample in each case. The same 512-case comparison fell
from 11.62 to 3.48 ms, with peak live memory rising from 2.2 to 2.3 MiB.

## Separating host startup from a layout failure

If a Linux benchmark crashes before printing its first sample, run
`benchmarks/probe_host.roc` in `entry` and `measure` modes. The first
checks argument handling. The second must report zero allocations,
reallocations and requested bytes. Linux static PIE builds need musl's
relocating `rcrt1.o`. Check the target and runtime hashes against
[the platform manifest](benchmarks/platform/PROVENANCE.md).
