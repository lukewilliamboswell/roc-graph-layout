# Native layout performance

## Run the checks

Use the [benchmark commands](benchmarks/README.md) with the same compiler
on both revisions. `blueprint run star -- growth` checks the instruction
growth of each workload on hosts with counters. Inspect time, allocation
calls, cumulative requested bytes and peak live bytes separately. For
example, a program that repeatedly copies one large list can have a small
live set while requesting gigabytes over a run.

On Apple Silicon with Roc `nightly-2026-12-12-a6ebb0e`, roc-star 0.10.0
and `--opt=speed`, all 142 scale cases completed, including 438 measured
samples. The growth suites cover 79 workloads and 389 cases. Of their
instruction ceilings, 48 are linear, 29 are n log n and two are quadratic.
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
| project ordered rules (families) | 125–2,000 | 0.97 | — | 3.56 | 2.01 | 0.45 |
| project reversed rules (families) | 125–2,000 | 0.98 | — | 3.66 | 2.10 | 0.50 |
| constrained path, one iteration (families) | 32–256 | 1.83 | 65.90 | 14.74 | 1.86 | 0.57 |
| constrained path, 16 pivots (families) | 125–2,000 | 0.99 | — | 18.22 | 2.82 | 0.59 |
| compound rows (families) | 125–2,000 | 1.00 | 435.59 | 5.65 | 1.60 | 0.74 |
| metrics disconnected stress (families) | 1,000–16,000 | 1.02 | 7.02 | 6.98 | 2.76 | 0.86 |
| route shared_port (families) | 125–2,000 | 1.14 | 71,587.97 | 261.07 | 20.55 | 4.73 |
| route shared port without refinement (families) | 125–2,000 | 1.06 | 13,560.41 | 82.45 | 18.75 | 4.73 |
| layers wide (flow) | 50–800 | 0.99 | 44.37 | 15.96 | 1.55 | 0.52 |
| labels wide (flow) | 50–800 | 1.02 | 97.86 | 7.37 | 3.20 | 0.66 |
| layout wide (flow) | 50–800 | 0.99 | 514.75 | 84.12 | 6.97 | 1.68 |
| place and route independent copies (flow) | 8–64 | 1.00 | 162.00 | 152.77 | 14.23 | 3.00 |
| layout grid (layered) | 125–2,000 | 1.03 | 1,644.61 | 228.19 | 23.31 | 4.78 |
| layout dense (layered) | 125–2,000 | 1.20 | 26,159.25 | 18,796.69 | 704.62 | 68.04 |
| layout wide (layered) | 125–2,000 | 1.03 | 70,592.61 | 199.16 | 33.96 | 9.58 |
| route dag (layered) | 125–2,000 | 1.15 | 275.15 | 318.07 | 29.78 | 2.53 |
| route grid (layered) | 125–2,000 | 1.04 | — | 183.47 | 15.16 | 4.34 |
| route wide (layered) | 125–2,000 | 1.03 | 70,864.90 | 153.54 | 24.21 | 9.11 |
| rank grid (layered) | 125–2,000 | 1.01 | 1,456.94 | 1.21 | 0.12 | 0.09 |
| rank dag (layered) | 125–2,000 | 1.04 | 90.38 | 9.55 | 1.15 | 0.53 |
| virtual chains longspan (layered) | 32–512 | 1.87 | 9.80 | 9.67 | 4.85 | 2.84 |

Sizes count nodes except for route fixtures in the family suite, which
count edges, and coordinated flows, which count edges or repeated copies.
Use the workload name before the parentheses to select it in the
corresponding benchmark executable.

## Ranking and routing

The grid ranking control isolates a graph whose edges already meet their
minimum spans. Returning those ranks avoids unnecessary exchanges. For
integer weights, the DAG workload updates cuts along the exchange cycle.
At 2,000 nodes its candidate index raised peak live memory from 0.31 to
0.53 MB. Wide cuts can exhaust the index budget and require scans.
Fractional or very large weights retain the original summation order.

For long edges, compare the number of source nodes with the number of
unit edges produced by splitting. The long-span fixture produces
quadratically many unit edges. The separate `virtual chains per expanded
edge` workload checks linear growth against that output size.

The wide layout routes many long legs. Bounding boxes let the router skip
empty ranges, and shared-length scores can combine whole subtrees when
the sum is exact. The grid control exposed a cost when short legs arrived
in diagonal order. Short routes use spatial cells to keep nearby edges
together. The DAG control still uses more instructions than the reference.
Compare the two shared-port rows to separate refinement from route
construction. Both can grow faster than linearly.

## Routing quality and cost

The parallel-track fixture puts three edges between each pair of nodes.
At 30, 60 and 120 edges the original routes crossed 20, 40 and 80 times.
Ordering the turns removed every crossing while keeping two bends per
edge. At 120 edges, allocation calls fell from 3,110 to 844 and requested
bytes from 745,449 to 589,417. Peak live bytes rose from 127,792 to
130,672. The disjoint control stayed at 559 allocation calls and 295,817
requested bytes. The same-port loop control now has four turns per edge.
Its previous zero bends came from collapsed loops.

The dedicated quality target checks geometry separately from throughput.
The scale cases count routes, so a faster run cannot establish that the
result still clears boxes or keeps tracks separate.

## Grouped flows and labels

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

## Constraints and overlap

The exact constrained solver computes a distance for every pair.
On paths of 64, 128 and 256 nodes, the one-call test made 8,621, 33,517
and 132,461 allocations. The prepared control made 78 at every size.
This isolated the cost to preparation. Traversing adjacency ranges directly
cut the one-call counts to 236, 364 and 620. All 36 saved path and
disconnected results matched. For a bounded distance table choose
`Pivots(k)`. Nodes without a reachable pivot receive no stress pull.

The following controls isolate rule projection from distance preparation.
Each cell gives medians at 250, 500 and 1,000 variables. The reverse
control changes only rule order. The clear control requires no merges.

| Projection | Time (µs) | Allocation calls | Requested bytes | Peak live bytes |
|---|---:|---:|---:|---:|
| Ordered chain, reference | 395 / 1,604 / 7,221 | 1,004 / 2,004 / 4,004 | 2,018,040 / 8,036,040 / 32,072,040 | 22,040 / 44,040 / 88,040 |
| Ordered chain | 22 / 34 / 61 | 8 / 8 / 8 | 26,056 / 52,056 / 104,056 | 28,032 / 56,032 / 112,032 |
| Reversed chain | 27 / 47 / 89 | 10 / 10 / 10 | 38,024 / 76,024 / 152,024 | 28,032 / 56,032 / 112,032 |
| Clear | 11 / 10 / 12 | 1 / 1 / 1 | 2,008 / 4,008 / 8,008 | 12,000 / 24,000 / 48,000 |

Indexing incoming constraints and linking block members removes repeated
global scans on these chains. Absorbing a large block many times can
still revisit members. Cyclic rules may need repeated relaxation.

Ordered grids and columns of separated boxes at the same sizes needed
zero allocations. A shuffled placement can use a sorted sweep to prove
separation. When the largest box dimensions cannot certify clearance,
general overlap removal can still examine every pair. Equal boxes piled
at one center have a separate linear projection when rounding permits.

## Circular, radial and packing controls

For circular placement, compare the cycle with chords against the star.
An adjacent swap only changes crossings between edges incident to the
two seats. The cost can still depend on the product of their degrees.

For radial placement, compare disconnected components with a single path.
Both use a shared queue and write ring depths directly into the result.
The native 30,000-node path requested 19,088,103 bytes.

For packing, reverse and alternating extents at 250, 500 and 1,000 boxes
requested 26,032, 52,032 and 104,032 bytes in four allocations. Equal
boxes requested 20,024, 40,024 and 80,024 in three. Recheck all three
orders after a compiler change.

## Counting crossings and measuring stress

The parallel control took almost as long as the all-crossing case.
Testing each pair dominated both. Straight edges between two columns
with small integer coordinates now use endpoint order. Ordered or strictly
reversed inputs take a linear scan. Mixed endpoints take O(n log n).
At 1,000 edges the counts stayed at 499,500 for reversed endpoints,
239,950 for mixed endpoints and zero for parallel edges. General segments
still need pairwise tests.

Stress now reuses traversal buffers and visits reachable nodes. The
disconnected control shows that this removes the repeated initialization
cost. A connected path still needs work for every pair of vertices.

## Separating host startup from a layout failure

If a Linux benchmark crashes before printing its first sample, run
`benchmarks/probe_host.roc` in `entry` and `measure` modes. The first
checks argument handling. The second must report zero allocations,
reallocations and requested bytes. Linux static PIE builds need musl's
relocating `rcrt1.o`. Check the target and runtime hashes against
[the platform manifest](benchmarks/platform/PROVENANCE.md).
