# Native layout performance

## Run the checks

Use the [benchmark commands](benchmarks/README.md) with the same compiler
on both revisions. `blueprint run star -- growth` checks the instruction
growth of each workload on hosts with counters. Inspect time, allocation
calls, cumulative requested bytes and peak live bytes separately. For
example, a program that repeatedly copies one large list can have a small
live set while requesting gigabytes over a run.

On Apple Silicon with Roc `nightly-2026-12-13-baadc6a`, roc-star 0.10.0
and `--opt=speed`, all 2,634 scale cases passed on `fd857c7`. The 7,914
samples agreed on results, allocation counters and 1,783 geometry
fingerprints across repetitions.

All 7,359 observations shared with `d22037b` matched. Of the 1,658
shared fingerprints, 88 changed in routing and layered layouts. To
isolate the [zigzag optimization](#straightening-a-zigzag), compare
with its immediate parent, `4521b94`. All 584 routing and layered
cases in that comparison kept their fingerprints, including those 88.

All 717 growth checks passed across 4,786 cases. The instruction limits
cover 707 linear, eight n log n and two quadratic workloads.
The ceilings apply to the listed fixtures and ranges. They do not prove
worst-case complexity. A separate [grid alignment check](benchmarks/README.md#check-grid-alignment)
now passes all seven mixed-span patterns on complete rectangles.
Shuffled tree searches in isolation also exceeded the linear limit.

The first five `constrained gap_first` sizes gave different fits
on repeated runs, including n log n. The extended series keeps those
sizes and adds five more through 64,000. Compare the seeded start with
ordered hints on the same path to separate the cost of merging blocks
from the cost of checking already satisfied rules.

Two other six-size series also exceeded their linear limits in short runs.
Full layout with shuffled tree hints fit n log n through 8,192 nodes.
Ordered lane dependencies varied from about 162,300 to 181,300 instructions
at size 2,048. Both checks keep the original sizes and limits and add three
doublings, through 65,536 nodes and 16,384 lanes respectively. The extended
instruction exponents were 1.04 and 0.98. Elapsed time for shuffled hints
still fit n log n.

Six n log n limits cover force runs on stars and two cover isolated
preference searches on shuffled trees. The two quadratic
cases measure an exact stress step on a connected path and splitting
long edges into unit edges. Compare the corresponding
costs per reachable pair and per expanded edge. Both are linear in
the amount of work produced.

## Reading benchmark cases

Scanning all previous IDs for each row made duplicate detection quadratic.
The [case reader](scripts/src/BenchCases.roc) now indexes decoded bytes in a
prefix tree. Each byte visits at most 256 siblings. The number of entries
is bounded by the total byte count plus the root. A terminal flag lets a
shorter ID end at a prefix of another ID.

On Apple Silicon with Roc 0.1.0 and `--opt=speed`, the [shared-prefix
workload](benchmarks/bench_cases.roc) measured the following medians.

| Rows | Scan | Prefix tree | Scan instructions | Prefix tree instructions |
| ---: | ---: | ---: | ---: | ---: |
| 2,048 | 19.24 ms | 12.91 ms | 280.01 M | 158.07 M |
| 4,096 | 60.26 ms | 25.82 ms | 928.04 M | 316.02 M |
| 8,192 | 214.38 ms | 51.88 ms | 3.57 G | 631.90 M |

At 8,192 rows both versions used about 434,200 allocations, requested
115.1 MiB and peaked at 6.4 MiB. The short-ID control fell from 112.72 ms
to 51.08 ms. Both workloads passed the linear limit over five sizes on
0.1.0 and nightly. The stable runner read identical records for all 17
smoke cases and 2,547 scale cases before and after the change.

## Repeated layers and partial stress scores

These medians use five optimized runs on Apple Silicon with
`nightly-2026-12-13-baadc6a`. The comparison starts at `6764924`.
The 40 new scale cases also repeated their observations and allocation
counters in four native runs each.

| Work | Million instructions | ms | Allocation calls | Requested KiB | Peak KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Prove the optimum on 14 two-node layers, depth-first | 43.06 | 2.684 | 77 | 22 | 5.3 |
| Same proof, sharing suffixes | 0.20 | 0.013 | 50 | 15 | 5.9 |
| Score 128 positions on a 16,384-node path, repeated searches | 121.21 | 6.72 | 8 | 1,025 | 769 |
| Same path, indexed distances | 6.21 | 0.35 | 10 | 1,536 | 1,280 |
| Same sizes on a binary tree, repeated searches | 121.21 | 6.99 | 8 | 1,025 | 769 |
| Same tree, indexed distances | 8.21 | 0.47 | 14 | 2,688 | 2,048 |

At 16, 20, 24 and 28 nodes, proving one unavoidable crossing per
gap took 0.80, 2.83, 10.89 and 43.06 million instructions. Zero effort
took only 0.21 million at 28. Sharing the optimum after each layer
order reduced the series to 0.12, 0.15, 0.17 and 0.20 million. The
search and zero-effort control both fit n^1.01 through 4,096 nodes.
Both skip a redundant sweep when no hard order applies. The deep
control at 16,384 nodes used 52 million instructions, down from 79
million, while peak memory rose from 2,960 to 3,472 KiB.

Centering unequal nodes on the same layer also applies to exact
placement. Measuring placement alone at 4,096 nodes, this correction
increased instructions from 36 to 42 million and time from 2.18 to
2.55 ms. Peak memory fell from 896 to 704 KiB. Both fits were n^1.02.

With √n positions, repeated searches grew as n^1.49 from 256 through
16,384 nodes. The path, folded path and binary tree now fit linear
growth. The folded path still uses unpositioned intermediate nodes.
The fully positioned disconnected control retained its allocation
counts. Dense graphs and cyclic components can still require repeated
searches. A fully positioned tree still has quadratically many pairs.

## Growth checks

The exponent is the instruction `exponent` in `bench.json`. A value near
one means doubling size roughly doubles instructions. The remaining
columns use the largest size. The reference is the migration
measurement reported in `e6585f8`. A dash means the reference has no
matching workload at that size.
Instructions are in millions. Memory is in decimal MB. Other builds ran
concurrently, so prefer instructions to elapsed time for comparisons.

| Workload | Size | Exponent | Reference instructions | Current instructions | Requested MB | Peak live MB |
|---|---:|---:|---:|---:|---:|---:|
| circular cycle_chords (families) | 1,000–16,000 | 1.00 | 60.39 | 30.18 | 6.42 | 3.46 |
| circular star (families) | 1,000–16,000 | 1.03 | 35.52 | 16.49 | 3.73 | 1.41 |
| circular double_star (families) | 125–2,000 | 0.97 | — | 2.89 | 0.48 | 0.18 |
| circular parallel_hubs (families) | 125–2,000 | 0.99 | — | 2.80 | 0.66 | 0.32 |
| circular shuffled_hubs (families) | 125–2,000 | 0.97 | — | 2.89 | 0.48 | 0.18 |
| circular reverse_hubs (families) | 125–2,000 | 0.99 | — | 3.05 | 0.53 | 0.18 |
| circular collision_hubs (families) | 512–8,192 | 1.02 | — | 7.17 | 1.32 | 0.44 |
| radial collision_hubs (families) | 512–8,192 | 1.01 | — | 32.51 | 5.03 | 0.99 |
| grouped nested star (families) | 50–800 | 1.00 | — | 176.92 | 17.90 | 4.92 |
| grouped model order (families) | 12–192 | 1.00 | — | 283.78 | 31.97 | 8.71 |
| grouped model order default seed (families) | 12–192 | 1.00 | — | 283.01 | 31.93 | 8.71 |
| grouped mixed labels (families) | 51–801 | 1.00 | — | 87.62 | 10.15 | 2.80 |
| grouped end labels (families) | 51–801 | 1.00 | — | 87.18 | 10.10 | 2.80 |
| grouped label control (families) | 51–801 | 1.00 | — | 79.30 | 7.85 | 2.14 |
| grouped incoming ports (families) | 65–1,025 | 1.00 | — | 104.73 | 10.66 | 2.92 |
| grouped reversed ports (families) | 65–1,025 | 1.00 | — | 104.06 | 10.66 | 2.92 |
| grouped parallel ports (families) | 65–1,025 | 1.00 | — | 109.71 | 11.10 | 2.75 |
| hints wide reflow (families) | 125–2,000 | 1.00 | — | 13.58 | 3.36 | 0.48 |
| hints wide reverse (families) | 125–2,000 | 0.99 | — | 13.83 | 3.54 | 0.48 |
| hints wide hard (families) | 125–2,000 | 0.99 | — | 15.82 | 4.15 | 0.61 |
| hints wide aligned (families) | 125–2,000 | 1.00 | — | 14.05 | 3.62 | 0.48 |
| hints wide opposed (families) | 125–2,000 | 1.00 | — | 14.81 | 3.96 | 0.46 |
| hints wide pairs (families) | 125–8,000 | 1.03 | — | 85.22 | 17.87 | 2.50 |
| hints wide join (families) | 125–2,000 | 1.00 | — | 15.79 | 4.48 | 0.61 |
| hints wide fan (families) | 125–2,000 | 1.00 | — | 16.14 | 4.23 | 0.61 |
| hints wide skip (families) | 125–2,000 | 1.00 | — | 16.57 | 4.28 | 0.61 |
| hints wide zigzag (families) | 256–8,192 | 1.04 | — | 82.78 | 18.92 | 2.56 |
| hints wide diamond (families) | 256–8,192 | 1.01 | — | 88.13 | 20.28 | 2.56 |
| hints wide shuffled_chains (families) | 256–8,192 | 1.04 | — | 85.20 | 19.05 | 2.56 |
| hints wide shuffled_three (families) | 256–65,536 | 1.03 | — | 712.16 | 158.90 | 19.92 |
| hints wide shuffled_five (families) | 256–65,536 | 1.03 | — | 766.49 | 161.93 | 20.46 |
| hints wide shuffled_twelve (families) | 256–65,536 | 1.03 | — | 737.99 | 160.55 | 20.46 |
| hints wide shuffled_thirty_two (families) | 256–65,536 | 1.03 | — | 753.65 | 160.57 | 20.46 |
| hints wide shuffled_sixty_four (families) | 256–65,536 | 1.04 | — | 770.81 | 164.59 | 20.46 |
| hints edgeless reverse (families) | 125–2,000 | 0.96 | — | 4.65 | 3.05 | 0.42 |
| hints wide aligned_tree (families) | 256–65,536 | 1.03 | — | 521.11 | 127.03 | 15.73 |
| hints wide opposed_tree (families) | 256–65,536 | 1.03 | — | 633.58 | 150.18 | 20.46 |
| hints wide shuffled_tree (families) | 256–65,536 | 1.04 | — | 791.11 | 166.16 | 20.46 |
| exact gap parallel (families) | 128–16,384 | 0.97 | — | 39.22 | 5.30 | 1.33 |
| exact gap parallel zero effort (families) | 128–16,384 | 0.97 | — | 32.95 | 5.30 | 1.33 |
| exact gap deep (families) | 128–16,384 | 1.00 | — | 80.79 | 12.11 | 3.42 |
| exact gap deep zero effort (families) | 128–16,384 | 1.01 | — | 68.51 | 9.75 | 3.16 |
| exact gap wide (families) | 128–16,384 | 0.98 | — | 33.66 | 7.47 | 1.57 |
| exact gap wide zero effort (families) | 128–16,384 | 0.98 | — | 27.46 | 6.29 | 1.57 |
| layer rules plain (families) | 125–8,000 | 0.98 | — | 2.23 | 0.64 | 0.26 |
| layer rules forward (families) | 125–8,000 | 1.00 | — | 4.30 | 1.15 | 0.51 |
| layer rules reverse (families) | 125–8,000 | 1.00 | — | 7.69 | 1.98 | 0.64 |
| layer rules same (families) | 125–8,000 | 0.99 | — | 2.56 | 0.64 | 0.26 |
| layer rules extremes (families) | 125–8,000 | 0.98 | — | 2.55 | 0.64 | 0.26 |
| validate separations path (families) | 250–8,000 | 1.01 | — | 3.42 | 2.59 | 0.96 |
| validate separations zero (families) | 250–8,000 | 1.00 | — | 3.00 | 2.59 | 0.96 |
| validate separations cycle (families) | 250–8,000 | 1.01 | — | 6.48 | 3.12 | 1.22 |
| validate separations reverse (families) | 250–8,000 | 1.01 | — | 6.48 | 3.12 | 1.22 |
| validate separations tail (families) | 250–8,000 | 1.00 | — | 6.21 | 3.06 | 1.21 |
| validate separations signed (families) | 250–8,000 | 1.00 | — | 7.43 | 3.12 | 1.22 |
| validate separations zigzag_ring (families) | 250–8,000 | 1.01 | — | 7.84 | 3.38 | 1.22 |
| validate separations zigzag_repeat (families) | 250–8,000 | 1.01 | — | 10.05 | 4.22 | 1.72 |
| validate separations zigzag_conflict (families) | 250–8,000 | 1.01 | — | 9.78 | 3.97 | 1.72 |
| validate separations zigzag_tight (families) | 250–8,000 | 1.00 | — | 13.32 | 6.37 | 2.63 |
| validate separations zigzag_slack (families) | 250–8,000 | 1.00 | — | 13.31 | 6.37 | 2.63 |
| validate separations zigzag_returns (families) | 250–8,000 | 1.00 | — | 14.55 | 6.43 | 2.63 |
| validate separations zigzag_shuffle (families) | 250–8,000 | 1.00 | — | 14.54 | 6.43 | 2.63 |
| validate separations zigzag_chord (families) | 250–8,000 | 1.02 | — | 22.19 | 5.87 | 2.15 |
| validate separations zigzag_tight_chord (families) | 250–8,000 | 1.01 | — | 11.17 | 4.29 | 1.72 |
| validate separations zigzag_links (families) | 250–8,000 | 1.02 | — | 30.12 | 8.54 | 3.49 |
| validate separations zigzag_shuffled_links (families) | 250–8,000 | 1.02 | — | 29.97 | 8.54 | 3.49 |
| validate separations zigzag_parallel (families) | 250–8,000 | 1.03 | — | 27.57 | 7.83 | 3.01 |
| validate separations repeat (families) | 250–8,000 | 1.01 | — | 9.78 | 3.97 | 1.72 |
| validate separations back (families) | 250–8,000 | 1.01 | — | 9.79 | 3.97 | 1.72 |
| validate separations forward (families) | 250–8,000 | 1.00 | — | 13.32 | 6.37 | 2.63 |
| validate separations tight (families) | 250–8,000 | 1.00 | — | 13.31 | 6.37 | 2.63 |
| validate separations loose (families) | 250–8,000 | 1.00 | — | 13.31 | 6.37 | 2.63 |
| validate separations fraction (families) | 250–8,000 | 1.00 | — | 8.09 | 3.12 | 1.22 |
| validate separations fits (families) | 250–8,000 | 1.04 | — | 5.86 | 3.42 | 1.02 |
| validate separations conflict (families) | 250–8,000 | 1.02 | — | 12.92 | 2.85 | 1.02 |
| validate separations hub_descending (families) | 250–8,000 | 1.01 | — | 7.94 | 2.98 | 1.15 |
| validate separations hub_rising (families) | 250–8,000 | 1.01 | — | 9.15 | 2.98 | 1.15 |
| validate separations hub_early (families) | 250–8,000 | 1.01 | — | 6.55 | 2.98 | 1.15 |
| project ordered rules (families) | 125–2,000 | 0.99 | — | 1.44 | 0.92 | 0.23 |
| project reversed rules (families) | 125–2,000 | 0.99 | — | 1.49 | 0.97 | 0.24 |
| project backward rules (families) | 125–64,000 | 1.00 | — | 46.47 | 27.28 | 7.64 |
| project fractional rules (families) | 125–64,000 | 1.00 | — | 46.45 | 27.28 | 7.64 |
| project inward rules (families) | 125–64,000 | 1.00 | — | 47.29 | 28.31 | 7.64 |
| project forward_varied rules (families) | 125–64,000 | 1.00 | — | 46.46 | 27.28 | 7.64 |
| project backward_varied rules (families) | 125–64,000 | 1.00 | — | 53.37 | 28.31 | 7.68 |
| project backward_irregular rules (families) | 125–64,000 | 1.07 | — | 163.44 | 29.33 | 8.70 |
| project inward_fractional rules (families) | 125–64,000 | 1.00 | — | 47.30 | 28.31 | 7.64 |
| project inward_varied rules (families) | 125–64,000 | 1.00 | — | 46.48 | 28.31 | 7.64 |
| project backward_aligned rules (families) | 125–64,000 | 1.00 | — | 46.27 | 27.28 | 7.64 |
| project backward_zigzag rules (families) | 125–64,000 | 1.00 | — | 46.59 | 27.35 | 7.64 |
| project inward_aligned rules (families) | 125–64,000 | 1.00 | — | 47.11 | 28.31 | 7.64 |
| project inward_zigzag rules (families) | 125–64,000 | 1.00 | — | 47.66 | 28.37 | 7.64 |
| project inward_reverse rules (families) | 125–64,000 | 1.00 | — | 47.68 | 28.37 | 7.64 |
| project inward_turns rules (families) | 125–64,000 | 1.00 | — | 54.57 | 28.82 | 7.68 |
| project inward_binary rules (families) | 125–64,000 | 1.00 | — | 52.53 | 29.84 | 8.19 |
| project inward_decimals rules (families) | 125–64,000 | 1.05 | — | 360.84 | 31.41 | 9.49 |
| project inward_fine rules (families) | 125–64,000 | 1.06 | — | 301.53 | 31.02 | 9.31 |
| project inward_ulps rules (families) | 125–64,000 | 1.03 | — | 290.99 | 30.91 | 9.26 |
| project inward_micro rules (families) | 125–64,000 | 1.03 | — | 356.23 | 32.08 | 10.06 |
| project inward_mixed rules (families) | 125–64,000 | 1.05 | — | 221.80 | 33.94 | 9.22 |
| project inward_extreme rules (families) | 125–64,000 | 1.05 | — | 220.77 | 33.94 | 9.22 |
| project inward_band rules (families) | 125–64,000 | 1.02 | — | 2,633.45 | 34.31 | 11.54 |
| project inward_range rules (families) | 125–64,000 | 1.04 | — | 714.79 | 39.17 | 10.28 |
| project inward_scatter rules (families) | 125–64,000 | 1.05 | — | 797.09 | 40.57 | 10.57 |
| project inward_tail rules (families) | 125–64,000 | 1.04 | — | 100.40 | 33.94 | 9.22 |
| project inward_tail_control rules (families) | 125–64,000 | 1.04 | — | 100.33 | 33.94 | 9.22 |
| project inward_tail_one rules (families) | 125–64,000 | 1.04 | — | 360.88 | 35.66 | 9.54 |
| project inward_tail_two rules (families) | 125–64,000 | 1.05 | — | 362.43 | 39.59 | 9.22 |
| project inward_tail_runs rules (families) | 125–64,000 | 1.04 | — | 216.77 | 38.11 | 9.22 |
| project inward_rising rules (families) | 125–64,000 | 1.04 | — | 91.59 | 29.84 | 8.70 |
| project inward_falling rules (families) | 125–64,000 | 1.00 | — | 46.07 | 28.31 | 7.64 |
| project inward_irregular rules (families) | 125–64,000 | 1.00 | — | 46.10 | 28.31 | 7.64 |
| project cascade rules (families) | 250–8,000 | 1.01 | — | 10.45 | 4.58 | 1.54 |
| project cascade_head rules (families) | 250–8,000 | 1.02 | — | 27.11 | 5.15 | 1.73 |
| project cascade_tail rules (families) | 250–8,000 | 1.03 | — | 22.07 | 4.77 | 1.54 |
| project cascade_dual rules (families) | 250–8,000 | 1.02 | — | 19.12 | 4.77 | 1.54 |
| constrained exact disconnected, one iteration (families) | 125–2,000 | 1.00 | — | 2.28 | 0.62 | 0.22 |
| constrained exact edgeless, one iteration (families) | 125–2,000 | 0.94 | — | 0.36 | 0.26 | 0.09 |
| constrained exact path, zero iterations (families) | 125–2,000 | 1.00 | — | 0.86 | 0.38 | 0.24 |
| constrained align_forward (families) | 125–64,000 | 1.00 | — | 45.03 | 15.99 | 7.17 |
| constrained align_reverse (families) | 125–64,000 | 1.00 | — | 45.44 | 15.99 | 7.17 |
| constrained align_hub (families) | 125–64,000 | 1.00 | — | 44.98 | 15.99 | 7.17 |
| constrained gap_first (families) | 125–64,000 | 1.02 | — | 170.30 | 55.57 | 18.67 |
| constrained gap_first_reverse (families) | 125–64,000 | 1.02 | — | 170.07 | 55.57 | 18.67 |
| constrained gap_last (families) | 125–64,000 | 1.02 | — | 170.70 | 55.57 | 18.67 |
| constrained gap_unpinned (families) | 125–64,000 | 1.02 | — | 156.94 | 48.92 | 15.60 |
| constrained align_hub ordered hints (families) | 125–64,000 | 0.99 | — | 41.02 | 11.78 | 7.17 |
| constrained gap_first_reverse ordered hints (families) | 125–64,000 | 1.01 | — | 74.45 | 38.55 | 9.73 |
| constrained gap_last ordered hints (families) | 125–64,000 | 1.01 | — | 75.07 | 38.55 | 9.73 |
| constrained gap_unpinned ordered hints (families) | 125–64,000 | 1.01 | — | 62.96 | 31.89 | 7.64 |
| stress disconnected exact placement (families) | 125–2,000 | 0.99 | — | 2.30 | 0.69 | 0.28 |
| stress disconnected exact layout (families) | 125–8,000 | 0.99 | — | 18.83 | 5.62 | 1.10 |
| stress disconnected pivots layout (families) | 125–64,000 | 1.03 | — | 160.92 | 58.94 | 14.13 |
| stress disconnected pivots_half layout (families) | 125–8,000 | 0.99 | — | 21.13 | 5.76 | 1.31 |
| stress disconnected pivots_every layout (families) | 125–8,000 | 0.99 | — | 29.41 | 7.24 | 1.70 |
| stress disconnected_interleaved exact layout (families) | 125–8,000 | 1.00 | — | 21.54 | 6.05 | 1.10 |
| stress disconnected_interleaved pivots layout (families) | 125–64,000 | 1.02 | — | 183.27 | 63.38 | 14.15 |
| stress disconnected_interleaved pivots_half layout (families) | 125–8,000 | 0.98 | — | 23.96 | 6.21 | 1.31 |
| stress disconnected_interleaved pivots_every layout (families) | 125–8,000 | 0.99 | — | 31.71 | 7.70 | 1.70 |
| prepare exact path (families) | 125–100,000 | 0.99 | — | 41.10 | 11.20 | 8.00 |
| prepare exact folded_path (families) | 125–100,000 | 0.99 | — | 41.10 | 11.20 | 8.00 |
| prepare exact cycle (families) | 125–100,000 | 1.00 | — | 44.43 | 11.20 | 8.00 |
| prepare exact cycle_chord (families) | 125–100,000 | 1.00 | — | 72.90 | 20.00 | 16.00 |
| prepare exact cycle_shortcuts (families) | 125–100,000 | 0.99 | — | 182.10 | 31.20 | 27.20 |
| prepare exact star (families) | 125–100,000 | 0.99 | — | 36.91 | 11.20 | 8.00 |
| prepare exact double_star (families) | 125–100,000 | 0.99 | — | 36.91 | 11.20 | 8.00 |
| stress path prepare_pinned_pivots (families) | 256–16,384 | 1.00 | — | 6.25 | 1.05 | 0.92 |
| stress dense prepare_pinned_exact (families) | 256–16,384 | 1.00 | — | 36.37 | 2.88 | 2.75 |
| constrained path prepare_pinned_pivots (families) | 256–16,384 | 1.00 | — | 3.94 | 0.39 | 0.39 |
| constrained dense prepare_pinned_exact (families) | 256–16,384 | 1.01 | — | 23.64 | 0.39 | 0.39 |
| stress binary prepare_two_hops (families) | 256–16,384 | 0.99 | — | 10.22 | 3.54 | 2.10 |
| stress comb prepare_fifty_hops (families) | 256–16,384 | 0.99 | — | 9.95 | 3.54 | 2.10 |
| stress path fully pinned (families) | 128–4,096 | 1.01 | — | 0.82 | 0.50 | 0.15 |
| prepare exact binary (families) | 125–100,000 | 0.99 | — | 48.74 | 18.40 | 12.80 |
| prepare exact binary extreme gap (families) | 256–8,192 | 1.00 | — | 4.05 | 1.51 | 1.05 |
| prepare exact binary_chord (families) | 125–100,000 | 0.99 | — | 40.71 | 12.00 | 8.00 |
| prepare exact comb (families) | 125–100,000 | 0.99 | — | 48.39 | 18.40 | 12.80 |
| prepare exact clique_edges (families) | 496–130,816 | 0.97 | — | 35.12 | 3.21 | 3.18 |
| prepare exact bipartite_edges (families) | 256–65,536 | 0.95 | — | 19.98 | 2.16 | 2.14 |
| prepare exact parallel_cycle_edges (families) | 256–65,536 | 0.95 | — | 14.22 | 1.11 | 1.07 |
| stress cycle_chord per reachable pair (families) | 7,750–499,500 | 0.98 | — | 114.99 | 0.35 | 0.19 |
| stress cycle_shortcuts per reachable pair (families) | 7,750–499,500 | 0.97 | — | 116.09 | 0.47 | 0.30 |
| stress binary_chord per reachable pair (families) | 7,750–499,500 | 0.99 | — | 189.89 | 0.32 | 0.18 |
| stress cycle five steps per reachable pair (families) | 7,750–499,500 | 0.99 | — | 337.39 | 0.43 | 0.14 |
| stress cycle_chord five steps per reachable pair (families) | 7,750–499,500 | 0.99 | — | 381.27 | 0.51 | 0.19 |
| stress cycle_shortcuts five steps per reachable pair (families) | 7,750–499,500 | 0.99 | — | 382.27 | 0.63 | 0.30 |
| stress binary_chord five steps per reachable pair (families) | 7,750–499,500 | 0.99 | — | 604.59 | 0.58 | 0.18 |
| overlap column (families) | 125–2,000 | 0.98 | — | 0.09 | 0.00 | 0.00 |
| constrained binary per reachable pair (families) | 496–130,816 | 0.97 | — | 42.32 | 0.19 | 0.07 |
| constrained path, one iteration (families) | 32–256 | 1.87 | 65.90 | 6.47 | 0.07 | 0.03 |
| constrained path, 16 pivots (families) | 125–2,000 | 0.99 | — | 9.84 | 0.97 | 0.46 |
| compound rows (families) | 125–2,000 | 0.97 | 435.59 | 2.27 | 0.50 | 0.24 |
| compound plain (families) | 125–8,000 | 0.99 | — | 16.81 | 2.92 | 0.91 |
| compound attached (families) | 125–8,000 | 1.00 | — | 52.28 | 3.63 | 0.91 |
| compound attached_reverse (families) | 125–8,000 | 1.07 | — | 100.68 | 3.69 | 0.91 |
| compound nested (families) | 125–8,000 | 0.99 | — | 80.95 | 20.23 | 7.79 |
| compound nested_edges (families) | 125–8,000 | 1.01 | — | 4,771.40 | 672.62 | 41.43 |
| compound nested_ports (families) | 125–8,000 | 1.01 | — | 742.68 | 83.93 | 21.71 |
| compound one_edge (families) | 125–8,000 | 0.97 | — | 167.64 | 27.37 | 8.86 |
| compound flat_edges (families) | 125–8,000 | 1.01 | — | 178.80 | 21.47 | 6.48 |
| compound tree (families) | 125–8,000 | 1.01 | — | 85.49 | 34.35 | 7.02 |
| compound tree_reverse (families) | 125–8,000 | 1.01 | — | 85.65 | 34.35 | 7.02 |
| compound tree_binary (families) | 125–8,000 | 1.00 | — | 126.22 | 26.85 | 5.55 |
| compound radial (families) | 125–8,000 | 1.01 | — | 88.79 | 34.35 | 7.02 |
| compound chain (families) | 125–8,000 | 1.00 | — | 91.19 | 21.88 | 3.98 |
| compound deep (families) | 32–512 | 1.01 | — | 4.07 | 1.25 | 0.48 |
| compound comb (families) | 32–512 | 1.01 | — | 4.68 | 1.33 | 0.49 |
| compound reverse (families) | 32–512 | 1.01 | — | 4.68 | 1.33 | 0.49 |
| compound fraction (families) | 32–512 | 1.07 | — | 6.82 | 1.33 | 0.49 |
| compound empty (families) | 32–512 | 1.01 | — | 4.06 | 1.25 | 0.48 |
| compound branches (families) | 32–512 | 1.00 | — | 24.71 | 3.17 | 0.53 |
| compound deep_tree (families) | 32–1,024 | 1.01 | — | 46.82 | 7.24 | 1.54 |
| compound deep_reverse (families) | 32–1,024 | 1.01 | — | 46.86 | 7.24 | 1.53 |
| compound deep_layered (families) | 32–1,024 | 1.01 | — | 65.40 | 6.67 | 1.54 |
| compound deep_circular (families) | 32–1,024 | 1.03 | — | 39.18 | 5.53 | 1.54 |
| compound deep_edgeless (families) | 32–1,024 | 1.03 | — | 33.57 | 4.97 | 1.50 |
| compound deep_star (families) | 32–1,024 | 1.01 | — | 46.83 | 7.24 | 1.54 |
| compound deep_decimal (families) | 32–1,024 | 1.05 | — | 17.76 | 3.12 | 1.04 |
| force star, zero iterations (families) | 4,000–64,000 | 0.93 | — | 21.35 | 14.96 | 6.14 |
| force star, one iteration (families) | 4,000–64,000 | 1.11 | — | 435.30 | 32.41 | 18.16 |
| force edgeless hinted_one (families) | 500–8,000 | 1.00 | — | 30.71 | 1.86 | 0.13 |
| force edgeless hinted_budget (families) | 500–8,000 | 1.00 | — | 30.71 | 1.86 | 0.13 |
| force star hinted_pairs (families) | 2,000–16,000 | 1.09 | — | 31.42 | 4.46 | 3.58 |
| force star hinted_neighbors (families) | 2,000–16,000 | 1.10 | — | 29.43 | 3.69 | 2.69 |
| force star hinted_distinct (families) | 2,000–16,000 | 1.10 | — | 44.68 | 4.07 | 3.46 |
| force star hinted_repeated (families) | 2,000–64,000 | 1.03 | — | 56.15 | 9.32 | 7.20 |
| force star hinted_repeated_exact (families) | 2,000–64,000 | 1.03 | — | 60.54 | 9.32 | 7.20 |
| force star hinted_signed (families) | 2,000–64,000 | 1.02 | — | 60.26 | 9.32 | 7.20 |
| force star hinted_signed_exact (families) | 2,000–64,000 | 1.03 | — | 69.06 | 9.32 | 7.20 |
| force star hinted_cloud (families) | 2,000–64,000 | 1.00 | — | 41.76 | 7.68 | 6.66 |
| force star hinted_cloud_row (families) | 2,000–64,000 | 0.99 | — | 35.43 | 7.68 | 6.66 |
| force star hinted_pinned (families) | 2,000–64,000 | 1.02 | — | 2.85 | 1.02 | 1.02 |
| force star hinted_close_pairs (families) | 2,000–64,000 | 1.09 | — | 211.50 | 16.49 | 13.82 |
| force star hinted_outlier (families) | 2,000–16,000 | 1.00 | — | 6.64 | 1.92 | 1.66 |
| overlap pairs (families) | 125–8,000 | 0.99 | — | 4.14 | 1.19 | 0.33 |
| overlap pairs_reverse (families) | 125–8,000 | 0.98 | — | 3.85 | 1.06 | 0.33 |
| overlap pairs_shuffled (families) | 125–8,000 | 0.93 | — | 8.53 | 1.54 | 0.33 |
| overlap pairs_horizontal (families) | 125–8,000 | 0.99 | — | 3.95 | 0.96 | 0.32 |
| overlap pairs_vertical (families) | 125–8,000 | 0.99 | — | 4.15 | 0.96 | 0.24 |
| overlap column_pairs (families) | 64–1,024 | 0.97 | — | 0.32 | 0.05 | 0.02 |
| overlap column_groups (families) | 64–1,024 | 0.99 | — | 1.36 | 0.07 | 0.03 |
| overlap column_shuffled (families) | 64–1,024 | 0.97 | — | 2.49 | 0.53 | 0.23 |
| overlap column_chain (families) | 64–1,024 | 0.99 | — | 1.45 | 0.07 | 0.03 |
| overlap columns_adjacent (families) | 512–16,384 | 1.00 | — | 55.36 | 12.93 | 5.20 |
| overlap columns_apart (families) | 512–16,384 | 0.99 | — | 40.96 | 11.14 | 4.80 |
| overlap columns_four (families) | 512–16,384 | 1.00 | — | 51.74 | 13.22 | 5.06 |
| overlap columns_shuffled (families) | 512–16,384 | 1.04 | — | 67.67 | 13.84 | 5.20 |
| overlap columns_mixed (families) | 512–16,384 | 1.00 | — | 55.28 | 12.93 | 5.20 |
| overlap columns_alternating (families) | 512–16,384 | 1.00 | — | 55.40 | 12.93 | 5.20 |
| overlap columns_decimal (families) | 512–16,384 | 1.00 | — | 55.38 | 12.93 | 5.20 |
| overlap columns_staggered (families) | 512–16,384 | 1.00 | — | 61.94 | 17.80 | 9.60 |
| overlap columns_shuffled_mixed (families) | 512–16,384 | 1.04 | — | 78.97 | 13.84 | 5.20 |
| overlap columns_shuffled_wide (families) | 512–16,384 | 1.02 | — | 93.19 | 19.31 | 5.20 |
| overlap columns_shuffled_variable (families) | 512–16,384 | 1.04 | — | 77.60 | 14.37 | 5.20 |
| overlap columns_shuffled_decimal (families) | 512–16,384 | 1.04 | — | 78.24 | 13.84 | 5.20 |
| overlap columns_shuffled_apart (families) | 512–16,384 | 1.03 | — | 76.80 | 12.32 | 4.93 |
| overlap columns_three (families) | 512–16,384 | 1.01 | — | 48.04 | 12.80 | 5.06 |
| overlap columns_five (families) | 512–16,384 | 1.01 | — | 51.31 | 12.84 | 5.06 |
| overlap columns_six (families) | 512–16,384 | 1.01 | — | 47.65 | 13.48 | 5.06 |
| overlap columns_seven (families) | 512–16,384 | 1.01 | — | 47.07 | 13.49 | 5.06 |
| overlap columns_nine (families) | 512–16,384 | 0.98 | — | 46.08 | 13.49 | 5.06 |
| overlap columns_ten (families) | 512–16,384 | 1.00 | — | 45.81 | 13.50 | 5.06 |
| overlap columns_sixteen (families) | 264–16,392 | 1.00 | — | 47.89 | 13.57 | 5.06 |
| overlap columns_seventeen (families) | 264–16,392 | 0.99 | — | 45.83 | 13.56 | 5.06 |
| overlap columns_thirty_two (families) | 272–16,400 | 1.00 | — | 47.85 | 13.58 | 5.07 |
| overlap columns_wider (families) | 288–18,432 | 1.01 | — | 49.70 | 12.79 | 2.97 |
| overlap bands_four (families) | 128–16,384 | 1.01 | — | 25.14 | 7.19 | 3.44 |
| overlap bands_eight (families) | 128–16,384 | 1.00 | — | 60.90 | 15.50 | 4.21 |
| overlap bands_mixed (families) | 128–16,384 | 1.01 | — | 46.08 | 8.62 | 4.21 |
| overlap bands_shuffled (families) | 128–16,384 | 0.98 | — | 68.59 | 17.91 | 5.24 |
| overlap bands_reversed (families) | 128–16,384 | 1.01 | — | 82.15 | 25.90 | 5.24 |
| overlap bands_sixteen (families) | 128–16,384 | 1.00 | — | 93.83 | 22.12 | 7.10 |
| overlap bands_long (families) | 128–16,384 | 1.00 | — | 44.02 | 10.92 | 4.80 |
| overlap bands_long_four (families) | 128–16,384 | 1.00 | — | 49.42 | 10.50 | 4.80 |
| overlap bands_long_loose (families) | 128–16,384 | 0.99 | — | 44.88 | 10.58 | 4.49 |
| overlap mixed_row (families) | 125–2,000 | 0.98 | — | 0.47 | 0.06 | 0.05 |
| overlap mixed_column (families) | 125–2,000 | 0.98 | — | 0.47 | 0.06 | 0.05 |
| overlap row_outlier (families) | 125–8,000 | 1.00 | — | 4.79 | 0.51 | 0.19 |
| overlap column_outlier (families) | 125–8,000 | 1.00 | — | 4.79 | 0.51 | 0.19 |
| overlap row_moved (families) | 125–8,000 | 1.00 | — | 6.66 | 1.04 | 0.32 |
| overlap column_moved (families) | 125–8,000 | 1.00 | — | 11.25 | 0.83 | 0.26 |
| overlap grid_fraction (families) | 125–8,000 | 0.99 | — | 8.56 | 1.02 | 0.26 |
| overlap pile_fixed (families) | 64–16,384 | 0.99 | — | 1.61 | 0.26 | 0.26 |
| overlap pile_width (families) | 64–16,384 | 0.99 | — | 1.61 | 0.26 | 0.26 |
| overlap pile_height (families) | 64–16,384 | 0.99 | — | 1.54 | 0.26 | 0.26 |
| overlap pile_saw (families) | 512–16,384 | 1.00 | — | 17.70 | 1.97 | 1.57 |
| overlap pile_decimal_height (families) | 64–16,384 | 0.94 | — | 25.81 | 2.10 | 1.57 |
| overlap pile_decimal_gap (families) | 64–16,384 | 0.94 | — | 30.27 | 2.10 | 1.57 |
| overlap pile_irregular (families) | 512–16,384 | 0.69 | — | 21.06 | 2.07 | 1.57 |
| overlap pile_outlier (families) | 512–16,384 | 0.97 | — | 20.96 | 2.01 | 1.57 |
| overlap pile_outlier_first (families) | 512–16,384 | 0.99 | — | 1.61 | 0.26 | 0.26 |
| overlap pile_mixed (families) | 64–16,384 | 1.00 | — | 56.92 | 15.15 | 3.64 |
| overlap pile_mixed_nine (families) | 128–4,096 | 1.00 | — | 16.29 | 4.22 | 0.94 |
| overlap pile_mixed_fifteen (families) | 128–4,096 | 1.01 | — | 19.88 | 5.17 | 1.14 |
| overlap pile_alternating (families) | 64–16,384 | 0.97 | — | 11.16 | 1.31 | 0.92 |
| overlap pile_ordered (families) | 64–16,384 | 0.99 | — | 1.61 | 0.26 | 0.26 |
| overlap pile_unordered (families) | 64–16,384 | 1.00 | — | 20.24 | 0.66 | 0.39 |
| overlap pile_ascending (families) | 64–16,384 | 1.00 | — | 21.54 | 0.66 | 0.39 |
| overlap pile_fractional (families) | 64–16,384 | 1.02 | — | 21.44 | 0.66 | 0.39 |
| overlap pile_unordered_two (families) | 64–16,384 | 0.99 | — | 46.73 | 3.94 | 0.85 |
| overlap pile_horizontal (families) | 64–16,384 | 1.01 | — | 32.72 | 4.31 | 1.14 |
| overlap pile_square (families) | 64–16,384 | 1.01 | — | 30.45 | 3.65 | 1.14 |
| overlap pile_wider (families) | 64–16,384 | 1.00 | — | 20.41 | 0.66 | 0.39 |
| overlap pile_two (families) | 64–16,384 | 0.99 | — | 40.70 | 4.34 | 0.79 |
| overlap pile_many (families) | 64–16,384 | 0.99 | — | 32.41 | 8.61 | 4.21 |
| metrics mixed endpoints (families) | 1,000–16,000 | 0.82 | 16.63 | 2.17 | 0.03 | 0.03 |
| metrics mixed endpoints spaced (families) | 1,000–16,000 | 0.88 | — | 3.33 | 0.03 | 0.03 |
| metrics orthogonal (families) | 125–16,000 | 1.00 | — | 19.97 | 1.54 | 1.54 |
| metrics orthogonal_clear (families) | 125–16,000 | 0.99 | — | 13.61 | 1.54 | 1.54 |
| metrics diameters (families) | 125–8,000 | 0.99 | — | 14.34 | 1.92 | 1.09 |
| metrics chords (families) | 125–8,000 | 0.99 | — | 14.26 | 1.92 | 1.09 |
| metrics boundary (families) | 125–8,000 | 1.00 | — | 14.49 | 1.92 | 1.09 |
| metrics diagonal_pairs (families) | 125–16,000 | 0.99 | — | 3.63 | 0.64 | 0.64 |
| metrics diagonal_column (families) | 125–16,000 | 0.99 | — | 3.78 | 0.64 | 0.64 |
| metrics diagonal_bundles (families) | 125–16,000 | 0.99 | — | 10.75 | 1.41 | 1.41 |
| metrics diagonal_five (families) | 125–16,000 | 0.99 | — | 25.46 | 2.31 | 1.41 |
| metrics diagonal_sixteen (families) | 125–16,000 | 0.99 | — | 25.38 | 2.32 | 1.41 |
| metrics diagonal_many (families) | 125–16,000 | 0.96 | — | 22.67 | 2.56 | 1.41 |
| metrics diagonal_vertical (families) | 125–16,000 | 1.03 | — | 29.96 | 3.86 | 2.05 |
| metrics diagonal_ordered (families) | 125–16,000 | 0.99 | — | 11.20 | 1.47 | 1.47 |
| metrics diagonal_reversed (families) | 125–16,000 | 0.99 | — | 10.80 | 1.47 | 1.47 |
| metrics diagonal_parallel (families) | 125–16,000 | 0.99 | — | 3.09 | 0.64 | 0.64 |
| metrics diagonal_collinear (families) | 125–16,000 | 0.99 | — | 3.09 | 0.64 | 0.64 |
| metrics diagonal_sparse (families) | 125–16,000 | 0.99 | — | 3.15 | 0.64 | 0.64 |
| metrics staggered_ports (families) | 125–16,000 | 0.98 | — | 20.04 | 2.18 | 1.28 |
| metrics staggered_shuffled (families) | 125–16,000 | 0.98 | — | 22.78 | 2.05 | 1.28 |
| metrics staggered_reversed (families) | 125–16,000 | 0.88 | — | 9.71 | 1.92 | 1.15 |
| metrics staggered_aligned (families) | 125–16,000 | 1.05 | — | 8.40 | 1.41 | 0.77 |
| metrics staggered_fanin (families) | 125–16,000 | 0.98 | — | 20.24 | 2.08 | 1.28 |
| metrics staggered_fanout (families) | 125–16,000 | 0.97 | — | 23.48 | 2.56 | 1.28 |
| metrics staggered_shared (families) | 125–16,000 | 0.97 | — | 23.60 | 2.46 | 1.28 |
| metrics staggered_shared_shuffled (families) | 125–16,000 | 0.97 | — | 26.05 | 2.34 | 1.28 |
| metrics staggered_shared_reversed (families) | 125–16,000 | 0.84 | — | 14.80 | 2.08 | 1.15 |
| metrics staggered_shared_aligned (families) | 125–16,000 | 1.05 | — | 9.65 | 1.44 | 0.77 |
| metrics staggered_vertical (families) | 125–16,000 | 0.98 | — | 24.07 | 3.10 | 1.92 |
| metrics staggered_vertical_aligned (families) | 125–16,000 | 0.98 | — | 21.85 | 2.72 | 1.79 |
| metrics fractional_strip (families) | 125–2,000 | 0.99 | — | 0.10 | 0.00 | 0.00 |
| metrics separation spread (families) | 125–2,000 | 1.00 | — | 0.21 | 0.00 | 0.00 |
| metrics separation pileup (families) | 125–2,000 | 1.00 | — | 0.21 | 0.00 | 0.00 |
| metrics separation mixed_dense (families) | 125–2,000 | 1.00 | — | 0.21 | 0.00 | 0.00 |
| metrics separation mixed_grid (families) | 125–16,000 | 1.04 | — | 12.35 | 0.16 | 0.16 |
| metrics separation mixed_shuffled (families) | 125–16,000 | 1.04 | — | 12.35 | 0.16 | 0.16 |
| metrics separation decimal_clusters (families) | 125–16,000 | 0.98 | — | 1.90 | 0.38 | 0.38 |
| metrics separation decimal_touch (families) | 125–16,000 | 0.98 | — | 3.99 | 0.39 | 0.38 |
| metrics separation decimal_bands (families) | 125–16,000 | 0.98 | — | 1.91 | 0.38 | 0.38 |
| metrics separation decimal_grid (families) | 125–16,000 | 1.05 | — | 11.32 | 0.16 | 0.16 |
| metrics stress clique_edges (families) | 496–130,816 | 0.98 | — | 28.92 | 2.13 | 2.12 |
| metrics stress bipartite_edges (families) | 256–65,536 | 0.98 | — | 18.31 | 1.08 | 1.07 |
| metrics stress parallel_cycle_edges (families) | 256–65,536 | 0.98 | — | 30.27 | 1.09 | 1.07 |
| metrics disconnected stress (families) | 1,000–16,000 | 1.02 | 7.02 | 6.55 | 1.12 | 0.83 |
| route fan shared (families) | 16–1,024 | 0.97 | — | 44.08 | 6.29 | 2.33 |
| route fan separate (families) | 16–1,024 | 1.00 | — | 38.38 | 4.07 | 1.32 |
| route elbow nested (families) | 500–8,000 | 1.00 | — | 429.74 | 51.00 | 19.20 |
| route elbow shifted (families) | 500–8,000 | 1.02 | — | 477.56 | 67.19 | 35.37 |
| route elbow separate (families) | 500–8,000 | 1.00 | — | 278.32 | 33.73 | 12.73 |
| route elbow nested_rotated (families) | 500–8,000 | 1.00 | — | 430.19 | 51.00 | 19.20 |
| route elbow shifted_rotated (families) | 500–8,000 | 1.02 | — | 476.92 | 67.19 | 35.37 |
| route elbow separate_rotated (families) | 500–8,000 | 1.01 | — | 287.30 | 33.73 | 12.73 |
| route stops guide_steps (families) | 125–16,000 | 0.99 | — | 104.41 | 18.81 | 8.26 |
| route stops guide_row (families) | 125–16,000 | 0.97 | — | 54.58 | 2.06 | 1.54 |
| route stops waypoints_steps (families) | 125–16,000 | 0.99 | — | 110.04 | 17.92 | 8.14 |
| route stops waypoints_row (families) | 125–16,000 | 0.99 | — | 95.13 | 14.26 | 4.32 |
| route validation plain (families) | 125–16,000 | 0.92 | — | 1.14 | 0.00 | 0.00 |
| route validation waypoints (families) | 125–16,000 | 1.00 | — | 94.67 | 2.70 | 1.42 |
| route validation blocked (families) | 125–16,000 | 1.00 | — | 95.03 | 3.49 | 1.77 |
| route validation waypoints_deep (families) | 125–16,000 | 1.00 | — | 221.65 | 14.06 | 5.45 |
| route validation waypoints_split (families) | 125–16,000 | 1.00 | — | 252.69 | 14.06 | 5.45 |
| route validation groups (families) | 125–16,000 | 1.00 | — | 111.18 | 1.82 | 0.53 |
| route validation nested (families) | 125–16,000 | 1.00 | — | 111.35 | 1.82 | 0.53 |
| route validation fan (families) | 125–16,000 | 0.93 | — | 1.86 | 0.16 | 0.16 |
| route validation pairs (families) | 125–16,000 | 0.98 | — | 8.12 | 0.18 | 0.18 |
| route validation attachments (families) | 125–16,000 | 1.00 | — | 74.81 | 0.82 | 0.38 |
| route groups_plain (families) | 125–16,000 | 1.00 | — | 317.87 | 39.62 | 13.82 |
| route groups_shared (families) | 125–16,000 | 1.00 | — | 454.40 | 49.13 | 18.56 |
| route groups_deep (families) | 125–16,000 | 1.00 | — | 448.69 | 49.13 | 18.56 |
| route groups_extra (families) | 125–16,000 | 1.01 | — | 480.91 | 49.21 | 18.44 |
| route groups_distant (families) | 125–16,000 | 1.03 | — | 601.55 | 49.13 | 18.56 |
| route groups_split (families) | 125–16,000 | 1.01 | — | 578.46 | 49.14 | 18.56 |
| route groups_siblings (families) | 125–16,000 | 1.01 | — | 469.36 | 48.40 | 18.08 |
| route groups_outside (families) | 125–16,000 | 1.01 | — | 359.28 | 48.06 | 18.29 |
| route groups_crossed (families) | 125–16,000 | 1.01 | — | 718.02 | 82.72 | 25.12 |
| route groups_wide (families) | 125–16,000 | 1.01 | — | 715.33 | 82.22 | 25.13 |
| route groups_shuffled (families) | 125–16,000 | 1.01 | — | 880.94 | 82.84 | 25.12 |
| route groups_banks (families) | 125–16,000 | 0.99 | — | 492.76 | 49.86 | 18.56 |
| route groups_concentric (families) | 125–16,000 | 1.01 | — | 502.98 | 49.86 | 18.56 |
| route groups_portal (families) | 125–2,000 | 1.01 | — | 754.27 | 136.78 | 7.91 |
| route groups_portal_far (families) | 125–2,000 | 1.00 | — | 767.27 | 138.36 | 8.40 |
| route groups_portal_clear (families) | 125–2,000 | 1.02 | — | 107.61 | 11.97 | 3.63 |
| route groups_portal_span (families) | 500–16,000 | 0.84 | — | 2,313.02 | 324.34 | 65.06 |
| route groups_offset (families) | 125–16,000 | 1.01 | — | 503.97 | 49.86 | 18.56 |
| route depth_roots (families) | 64–8,192 | 0.88 | — | 11.31 | 2.05 | 1.11 |
| route depth_sparse (families) | 64–8,192 | 0.88 | — | 10.50 | 2.05 | 1.11 |
| route depth_empty (families) | 64–8,192 | 0.86 | — | 3.31 | 1.64 | 0.98 |
| route depth_deep (families) | 64–8,192 | 0.90 | — | 10.23 | 1.84 | 0.98 |
| route depth_members (families) | 64–8,192 | 1.01 | — | 36.51 | 4.47 | 2.82 |
| route shared_port (families) | 125–8,000 | 1.02 | — | 608.66 | 55.37 | 18.33 |
| route shared port without refinement (families) | 125–8,000 | 0.99 | — | 334.02 | 48.13 | 18.34 |
| route shared port without penalty (families) | 125–8,000 | 1.02 | — | 473.63 | 52.07 | 18.39 |
| route shared port without gap (families) | 125–8,000 | 1.02 | — | 488.92 | 49.43 | 18.29 |
| route parallel_tracks (families) | 30–120 | 0.96 | 2.99 | 2.64 | 0.42 | 0.14 |
| route loop_ports (families) | 30–120 | 0.98 | 8.90 | 6.97 | 0.66 | 0.20 |
| route loop_blocked (families) | 125–1,000 | 1.01 | — | 31.40 | 3.69 | 1.26 |
| route loop_clear (families) | 125–1,000 | 1.01 | — | 31.55 | 3.69 | 1.26 |
| route portal_align_flex (families) | 125–2,000 | 1.01 | — | 113.91 | 13.63 | 4.16 |
| route portal_align_reverse (families) | 125–2,000 | 1.01 | — | 114.01 | 13.66 | 4.16 |
| route portal_align_center (families) | 125–2,000 | 1.01 | — | 113.81 | 13.63 | 4.16 |
| route portal_align_fixed (families) | 125–2,000 | 1.01 | — | 113.92 | 13.63 | 4.16 |
| route jog_blocked (families) | 32–256 | 0.99 | — | 17.11 | 1.56 | 0.48 |
| route jog_clear (families) | 32–256 | 0.99 | — | 19.92 | 1.62 | 0.49 |
| route jog_unguided (families) | 32–256 | 1.00 | — | 31.85 | 4.82 | 0.47 |
| layers wide (flow) | 50–800 | 0.99 | 44.37 | 16.03 | 1.51 | 0.52 |
| labels wide (flow) | 50–3,200 | 1.01 | — | 18.23 | 4.86 | 1.82 |
| layout wide (flow) | 50–800 | 0.99 | 514.75 | 75.90 | 6.62 | 1.68 |
| label order ordered (flow) | 512–32,768 | 1.00 | — | 0.52 | 0.00 | 0.00 |
| label order reverse (flow) | 512–32,768 | 0.97 | — | 0.75 | 0.52 | 0.52 |
| label order ties (flow) | 512–32,768 | 0.98 | — | 1.42 | 0.52 | 0.52 |
| label order shuffled (flow) | 512–32,768 | 1.03 | — | 4.52 | 1.31 | 0.79 |
| label order outlier (flow) | 512–32,768 | 0.97 | — | 0.75 | 0.52 | 0.52 |
| label order equal (flow) | 512–32,768 | 1.00 | — | 0.52 | 0.00 | 0.00 |
| label gaps blocked (flow) | 256–32,768 | 1.00 | — | 20.64 | 3.35 | 2.69 |
| label gaps clear (flow) | 256–32,768 | 0.99 | — | 8.65 | 1.57 | 1.57 |
| label gaps equal (flow) | 256–32,768 | 1.01 | — | 5.88 | 1.32 | 0.79 |
| label gaps varied (flow) | 256–32,768 | 1.00 | — | 20.60 | 3.35 | 2.69 |
| placement index dense (flow) | 128–16,384 | 0.99 | — | 0.80 | 0.13 | 0.13 |
| placement index reverse (flow) | 128–16,384 | 0.99 | — | 0.80 | 0.13 | 0.13 |
| placement index sparse (flow) | 128–16,384 | 0.99 | — | 1.37 | 0.52 | 0.52 |
| placement index scattered (flow) | 128–16,384 | 0.99 | — | 0.80 | 0.13 | 0.13 |
| placement index blocked (flow) | 128–16,384 | 0.99 | — | 1.60 | 0.16 | 0.16 |
| labels mixed wide (flow) | 50–3,200 | 1.01 | — | 19.02 | 4.97 | 1.82 |
| port order wide (flow) | 128–16,384 | 1.02 | — | 109.52 | 11.40 | 10.22 |
| port order incoming (flow) | 128–16,384 | 1.02 | — | 119.58 | 11.54 | 10.22 |
| port order reverse (flow) | 128–16,384 | 1.00 | — | 104.25 | 11.60 | 10.29 |
| port order parallel (flow) | 128–16,384 | 1.01 | — | 110.03 | 11.47 | 10.29 |
| lane dependencies ordered (flow) | 64–16,384 | 0.98 | — | 1.29 | 0.52 | 0.52 |
| lane dependencies reverse (flow) | 64–16,384 | 0.98 | — | 25.44 | 2.49 | 0.66 |
| lane dependencies ties (flow) | 64–16,384 | 1.00 | — | 20.09 | 2.49 | 0.66 |
| lane dependencies mixed (flow) | 64–2,048 | 0.99 | — | 3.57 | 0.36 | 0.15 |
| lane dependencies ports (flow) | 64–2,048 | 1.00 | — | 3.27 | 0.31 | 0.08 |
| lane dependencies disjoint (flow) | 64–2,048 | 0.99 | — | 0.14 | 0.07 | 0.07 |
| lane dependencies nested (flow) | 64–2,048 | 0.89 | — | 1.94 | 0.65 | 0.13 |
| lane dependencies shuffled (flow) | 64–2,048 | 0.92 | — | 2.10 | 0.63 | 0.13 |
| lane dependencies opposed (flow) | 64–2,048 | 0.91 | — | 2.58 | 0.62 | 0.10 |
| lane dependencies alternating (flow) | 64–2,048 | 0.93 | — | 2.74 | 0.60 | 0.10 |
| lane dependencies crossing (flow) | 64–2,048 | 0.96 | — | 2.81 | 0.61 | 0.12 |
| lane dependencies irregular (flow) | 64–2,048 | 0.97 | — | 4.63 | 1.11 | 0.32 |
| lane dependencies interleaved (flow) | 64–2,048 | 0.96 | — | 5.39 | 1.17 | 0.28 |
| lane dependencies clusters (flow) | 64–2,048 | 0.93 | — | 5.47 | 1.20 | 0.18 |
| lane dependencies islands (flow) | 64–2,048 | 1.00 | — | 6.65 | 1.49 | 0.13 |
| lane dependencies crowded (flow) | 64–2,048 | 0.98 | — | 2.32 | 0.46 | 0.11 |
| lane dependencies bundles (flow) | 64–2,048 | 0.97 | — | 6.72 | 1.31 | 0.28 |
| lane dependencies conflict (flow) | 64–2,048 | 0.98 | — | 7.35 | 1.36 | 0.28 |
| lane dependencies branches (flow) | 64–2,048 | 0.99 | — | 3.48 | 0.56 | 0.18 |
| lane dependencies advancing mixed (flow) | 256–16,384 | 1.00 | — | 25.40 | 3.67 | 0.92 |
| lane dependencies advancing reverse (flow) | 256–16,384 | 1.00 | — | 25.55 | 3.80 | 0.92 |
| lane dependencies advancing partial (flow) | 256–16,384 | 1.00 | — | 25.41 | 3.67 | 0.92 |
| lane dependencies advancing partial reverse (flow) | 256–16,384 | 1.00 | — | 25.61 | 3.80 | 0.92 |
| lane dependencies advancing balanced (flow) | 256–16,384 | 1.00 | — | 17.75 | 3.67 | 0.92 |
| lane dependencies partial (flow) | 64–16,384 | 1.00 | — | 84.64 | 5.36 | 1.48 |
| lane dependencies touch (flow) | 64–16,384 | 1.00 | — | 84.64 | 5.36 | 1.48 |
| lane dependencies unequal (flow) | 64–16,384 | 0.99 | — | 65.67 | 5.91 | 0.93 |
| lane dependencies unbalanced (flow) | 64–16,384 | 1.00 | — | 88.35 | 6.05 | 1.44 |
| lane dependencies critical (flow) | 64–16,384 | 1.00 | — | 62.37 | 5.91 | 0.93 |
| lane dependencies dense (flow) | 64–16,384 | 0.99 | — | 64.74 | 5.91 | 0.93 |
| lane dependencies dense bundles (flow) | 64–16,384 | 1.03 | — | 122.62 | 6.05 | 1.44 |
| lane dependencies mixed bands (flow) | 512–16,384 | 1.06 | — | 111.57 | 6.98 | 2.04 |
| lane dependencies mixed opposing (flow) | 512–16,384 | 1.07 | — | 192.20 | 8.95 | 3.69 |
| lane dependencies mixed asymmetric (flow) | 512–16,384 | 1.00 | — | 34.20 | 4.94 | 0.92 |
| lane dependencies mixed separate (flow) | 512–16,384 | 1.07 | — | 203.27 | 9.44 | 3.69 |
| lane dependencies mixed staggered (flow) | 512–16,384 | 1.00 | — | 38.97 | 4.94 | 0.92 |
| lane dependencies mixed reversed (flow) | 512–16,384 | 1.00 | — | 34.94 | 10.46 | 2.46 |
| lane dependencies mixed shuffle branches (flow) | 512–16,384 | 1.09 | — | 207.41 | 12.32 | 5.52 |
| lane dependencies mixed shuffle bands (flow) | 512–16,384 | 1.06 | — | 176.86 | 12.95 | 6.18 |
| lane dependencies mixed shuffle opposing (flow) | 512–16,384 | 1.08 | — | 235.62 | 17.51 | 9.45 |
| lane dependencies mixed shuffle separate (flow) | 512–16,384 | 1.07 | — | 232.00 | 17.56 | 9.45 |
| lane dependencies mixed shuffle staggered (flow) | 512–16,384 | 1.07 | — | 193.25 | 11.50 | 4.74 |
| lane dependencies tied cycle (flow) | 384–24,576 | 1.01 | — | 78.48 | 11.86 | 3.15 |
| lane dependencies tied interleaved (flow) | 384–24,576 | 1.02 | — | 87.67 | 12.06 | 3.18 |
| lane dependencies tied acyclic (flow) | 384–24,576 | 1.01 | — | 66.75 | 15.70 | 3.58 |
| lane dependencies varied equal (flow) | 512–16,384 | 1.06 | — | 206.91 | 14.79 | 7.06 |
| lane dependencies varied asymmetric (flow) | 512–16,384 | 1.06 | — | 198.00 | 15.04 | 7.06 |
| lane dependencies varied many (flow) | 512–16,384 | 1.06 | — | 201.63 | 15.60 | 7.50 |
| lane dependencies varied separate (flow) | 512–16,384 | 1.06 | — | 198.13 | 14.97 | 7.06 |
| lane dependencies varied shuffle equal (flow) | 512–16,384 | 1.02 | — | 373.64 | 17.09 | 8.50 |
| lane dependencies varied shuffle asymmetric (flow) | 512–16,384 | 1.06 | — | 352.97 | 16.94 | 8.50 |
| lane dependencies varied shuffle many (flow) | 512–16,384 | 1.06 | — | 357.04 | 17.49 | 8.94 |
| lane dependencies varied shuffle separate (flow) | 512–16,384 | 1.05 | — | 347.17 | 16.93 | 8.50 |
| lane dependencies close bands (flow) | 512–16,384 | 1.07 | — | 292.05 | 11.70 | 5.26 |
| lane dependencies close shuffle bands (flow) | 512–16,384 | 1.06 | — | 281.34 | 24.45 | 13.12 |
| lane dependencies close varied (flow) | 512–16,384 | 1.06 | — | 224.48 | 15.57 | 7.06 |
| lane dependencies close shuffle varied (flow) | 512–16,384 | 1.01 | — | 391.23 | 18.01 | 8.50 |
| lane dependencies close nested (flow) | 512–16,384 | 1.00 | — | 53.49 | 11.38 | 2.46 |
| lane dependencies close unequal (flow) | 512–16,384 | 1.05 | — | 218.66 | 18.69 | 8.42 |
| lane dependencies close shuffle unequal (flow) | 512–16,384 | 1.06 | — | 377.06 | 21.60 | 9.86 |
| lane dependencies close nested unequal (flow) | 512–16,384 | 1.05 | — | 304.29 | 22.42 | 9.85 |
| lane dependencies close same direction (flow) | 512–16,384 | 1.06 | — | 225.82 | 16.05 | 7.06 |
| lane dependencies close separated (flow) | 512–16,384 | 1.06 | — | 206.90 | 14.79 | 7.06 |
| lane dependencies sparse both (flow) | 128–16,384 | 1.03 | — | 203.31 | 16.42 | 6.09 |
| lane dependencies sparse shuffle (flow) | 128–16,384 | 1.04 | — | 289.60 | 19.84 | 9.09 |
| lane dependencies sparse lower (flow) | 128–16,384 | 1.03 | — | 199.05 | 18.90 | 7.67 |
| lane dependencies sparse upper (flow) | 128–16,384 | 1.03 | — | 211.29 | 19.81 | 7.67 |
| lane dependencies sparse wide (flow) | 128–16,384 | 1.05 | — | 188.53 | 19.71 | 8.70 |
| lane dependencies sparse reverse (flow) | 128–16,384 | 1.03 | — | 180.39 | 15.31 | 6.09 |
| lane dependencies sparse separated (flow) | 128–16,384 | 1.00 | — | 49.66 | 11.07 | 2.28 |
| port positions ordered (flow) | 8,192–65,536 | 1.00 | — | 2.04 | 2.10 | 2.10 |
| port positions reverse (flow) | 8,192–65,536 | 1.00 | — | 2.18 | 2.10 | 2.10 |
| port positions ties (flow) | 8,192–65,536 | 1.00 | — | 1.94 | 2.10 | 2.10 |
| port positions equal (flow) | 8,192–65,536 | 1.00 | — | 0.39 | 0.00 | 0.00 |
| port positions mixed (flow) | 8,192–65,536 | 1.00 | — | 8.79 | 1.57 | 1.57 |
| place and route independent copies (flow) | 8–64 | 1.00 | 162.00 | 139.69 | 14.28 | 3.07 |
| layout grid (layered) | 125–16,000 | 1.03 | — | 1,115.00 | 143.46 | 40.88 |
| layout dag (layered) | 125–16,000 | 1.02 | — | 1,783.32 | 180.55 | 28.35 |
| layout dense (layered) | 125–4,000 | 1.06 | — | 7,787.39 | 404.58 | 70.75 |
| layout wide (layered) | 125–2,000 | 1.06 | 70,592.61 | 177.07 | 26.53 | 9.26 |
| layout deep (layered) | 125–16,000 | 1.04 | — | 3,360.80 | 247.57 | 43.07 |
| prepare dag (layered) | 125–16,000 | 1.06 | — | 164.61 | 13.67 | 4.84 |
| route dag (layered) | 125–16,000 | 1.06 | — | 1,476.46 | 170.26 | 22.18 |
| route dag without refinement (layered) | 125–16,000 | 1.02 | — | 827.18 | 112.23 | 22.19 |
| search staggered (layered) | 125–2,000 | 0.84 | — | 3.16 | 1.00 | 0.43 |
| search nested (layered) | 125–2,000 | 0.87 | — | 4.54 | 1.20 | 0.65 |
| search tracks (layered) | 125–2,000 | 0.91 | — | 7.11 | 1.84 | 0.91 |
| search zero budget (layered) | 125–2,000 | 1.02 | — | 3.01 | 0.95 | 0.43 |
| coordinates shuffled (layered) | 512–32,768 | 1.01 | — | 3.88 | 0.52 | 0.52 |
| coordinates reverse (layered) | 512–32,768 | 0.94 | — | 0.50 | 0.79 | 0.79 |
| coordinates cluster (layered) | 512–32,768 | 0.97 | — | 22.81 | 1.85 | 1.05 |
| coordinates equal (layered) | 512–32,768 | 0.93 | — | 0.43 | 0.79 | 0.79 |
| lane ranks touching (layered) | 512–16,384 | 1.00 | — | 5.30 | 0.52 | 0.52 |
| lane ranks forward (layered) | 512–16,384 | 1.00 | — | 7.83 | 0.52 | 0.52 |
| lane ranks reverse (layered) | 512–16,384 | 1.00 | — | 7.86 | 0.52 | 0.52 |
| lane ranks bundle (layered) | 512–16,384 | 1.00 | — | 2.81 | 0.52 | 0.52 |
| lane ranks mixed (layered) | 512–16,384 | 1.03 | — | 14.83 | 1.84 | 1.05 |
| lane ranks lines (layered) | 512–16,384 | 1.02 | — | 2.84 | 0.52 | 0.39 |
| lane ranks pairs (layered) | 512–16,384 | 1.00 | — | 3.40 | 0.52 | 0.52 |
| route grid (layered) | 125–16,000 | 1.04 | — | 884.11 | 115.86 | 38.70 |
| route deep (layered) | 125–16,000 | 1.07 | — | 2,001.68 | 135.28 | 38.43 |
| route dense (layered) | 125–2,000 | 1.05 | — | 3,054.12 | 110.97 | 21.21 |
| route dense without refinement (layered) | 125–2,000 | 1.05 | — | 1,054.87 | 69.41 | 23.37 |
| route dense guided (layered) | 125–2,000 | 1.06 | — | 3,131.50 | 135.09 | 33.35 |
| route dense guided without refinement (layered) | 125–2,000 | 1.07 | — | 1,107.08 | 93.06 | 33.76 |
| route wide (layered) | 125–16,000 | 1.06 | — | 1,351.76 | 175.95 | 71.29 |
| orient dag (layered) | 125–8,000 | 1.00 | — | 1.45 | 0.35 | 0.34 |
| orient dag_cycles (layered) | 125–8,000 | 1.00 | — | 6.09 | 0.97 | 0.58 |
| orient ring (layered) | 125–8,000 | 1.01 | — | 5.13 | 0.84 | 0.52 |
| orient triangles (layered) | 125–8,000 | 1.01 | — | 5.25 | 0.93 | 0.52 |
| orient symmetric (layered) | 125–8,000 | 1.01 | — | 8.09 | 1.32 | 0.65 |
| orient parallel (layered) | 125–8,000 | 1.01 | — | 13.67 | 2.48 | 1.54 |
| rank grid (layered) | 125–16,000 | 1.02 | — | 6.81 | 0.89 | 0.76 |
| rank grid corner (layered) | 125–16,000 | 1.02 | — | 12.99 | 1.14 | 0.76 |
| rank grid diagonals (layered) | 125–16,000 | 1.03 | — | 20.52 | 1.27 | 0.89 |
| rank grid tail span (layered) | 125–16,000 | 1.02 | — | 9.91 | 1.14 | 0.76 |
| rank grid first span (layered) | 256–4,096 | 1.06 | — | 12.31 | 1.77 | 0.98 |
| rank grid half first span (layered) | 256–16,384 | 1.03 | — | 48.87 | 7.09 | 3.94 |
| rank grid alternating first span (layered) | 256–16,384 | 1.02 | — | 48.97 | 7.09 | 3.94 |
| rank grid tenths first span (layered) | 256–16,384 | 1.03 | — | 54.79 | 6.97 | 3.95 |
| rank grid tiny first span (layered) | 256–16,384 | 1.02 | — | 54.83 | 6.97 | 3.95 |
| rank grid row span (layered) | 256–4,096 | 1.00 | — | 0.44 | 0.03 | 0.03 |
| rank grid mixed span (layered) | 256–4,096 | 1.10 | — | 12.38 | 1.77 | 0.98 |
| rank grid corner first span (layered) | 256–4,096 | 1.05 | — | 19.88 | 2.26 | 0.98 |
| rank grid corner mixed span (layered) | 256–4,096 | 1.07 | — | 19.95 | 2.26 | 0.98 |
| rank grid diagonals first span (layered) | 256–4,096 | 1.06 | — | 16.99 | 2.60 | 1.46 |
| rank grid diagonals mixed span (layered) | 256–4,096 | 1.09 | — | 16.48 | 2.60 | 1.46 |
| rank grid pair contiguous first span (layered) | 512–8,192 | 1.07 | — | 44.51 | 4.10 | 1.95 |
| rank grid pair interleaved first span (layered) | 512–8,192 | 1.07 | — | 44.79 | 4.10 | 1.95 |
| rank grid pair contiguous mixed span (layered) | 512–8,192 | 1.11 | — | 48.44 | 4.20 | 1.95 |
| rank grid pair interleaved mixed span (layered) | 512–8,192 | 1.11 | — | 48.70 | 4.20 | 1.95 |
| rank grid serpentine first span (layered) | 256–4,096 | 1.04 | — | 18.44 | 2.29 | 0.98 |
| rank grid serpentine mixed span (layered) | 256–4,096 | 1.06 | — | 18.50 | 2.29 | 0.98 |
| rank grid shuffled first span (layered) | 256–4,096 | 1.03 | — | 17.34 | 1.99 | 0.98 |
| rank grid shuffled mixed span (layered) | 256–4,096 | 1.06 | — | 17.45 | 1.99 | 0.98 |
| rank grid corner tenths (layered) | 125–16,000 | 1.02 | — | 13.02 | 1.14 | 0.76 |
| rank dag (layered) | 125–16,000 | 1.00 | — | 27.01 | 5.98 | 3.79 |
| rank dag tenths (layered) | 125–16,000 | 1.01 | — | 29.15 | 5.99 | 3.79 |
| rank dag mixed tenths (layered) | 125–16,000 | 1.02 | — | 33.89 | 9.01 | 6.82 |
| rank dense (layered) | 125–2,000 | 1.01 | 49.42 | 2.58 | 0.21 | 0.19 |
| rank longspan (layered) | 125–16,000 | 1.00 | — | 7.56 | 1.02 | 0.70 |
| rank longspan tenths (layered) | 125–16,000 | 1.00 | — | 8.00 | 1.02 | 0.70 |
| rank longspan mixed tenths (layered) | 125–16,000 | 1.00 | — | 8.44 | 1.15 | 0.77 |
| place chain (layered) | 125–16,000 | 1.00 | — | 37.33 | 4.99 | 2.30 |
| place longspan per expanded edge (layered) | 255–65,535 | 0.98 | — | 310.38 | 61.95 | 10.51 |
| virtual chains chain (layered) | 125–2,000 | 1.00 | — | 0.30 | 0.11 | 0.11 |
| virtual chains longspan (layered) | 32–512 | 1.91 | 9.80 | 3.67 | 2.11 | 2.11 |
| virtual chains per expanded edge (layered) | 255–65,535 | 0.95 | — | 3.67 | 2.11 | 2.11 |
| order dag (layered) | 250–16,000 | 1.01 | — | 122.19 | 2.73 | 1.90 |
| order dense (layered) | 250–4,000 | 1.00 | — | 469.80 | 10.78 | 7.89 |
| order dag one round (layered) | 125–4,000 | 1.01 | — | 10.08 | 0.51 | 0.47 |
| order dense one round (layered) | 125–4,000 | 1.01 | — | 144.11 | 7.99 | 7.89 |
| order preferences shared hub (layered) | 256–32,768 | 1.00 | — | 56.84 | 19.66 | 11.80 |
| order preferences separate hubs (layered) | 256–32,768 | 1.00 | — | 36.99 | 19.66 | 11.80 |
| order preferences shared hub chain (layered) | 256–32,768 | 0.99 | — | 61.80 | 21.76 | 13.89 |
| order preferences binary forward (layered) | 256–65,536 | 0.98 | — | 3.64 | 2.62 | 2.10 |
| order preferences binary shuffled (layered) | 256–65,536 | 1.09 | — | 91.20 | 19.40 | 12.58 |
| order preferences five shuffled (layered) | 256–65,536 | 1.11 | — | 78.52 | 19.40 | 12.58 |
| order neighbors one (layered) | 512–16,384 | 1.01 | — | 26.67 | 3.15 | 2.36 |
| order neighbors two (layered) | 512–16,384 | 1.02 | — | 37.84 | 3.41 | 2.62 |
| order neighbors parallel (layered) | 512–16,384 | 1.02 | — | 37.60 | 3.41 | 2.62 |
| order neighbors average (layered) | 512–16,384 | 1.05 | — | 39.69 | 7.08 | 2.62 |
| crossings dense (layered) | 125–2,000 | 1.02 | 55.44 | 13.62 | 2.44 | 2.44 |
| crossings one repeated target (layered) | 8–128 | 1.01 | — | 3.10 | 0.66 | 0.66 |
| crossings two repeated targets (layered) | 8–128 | 1.01 | — | 4.63 | 0.73 | 0.66 |
| transpose fan (layered) | 125–2,000 | 1.03 | — | 1.93 | 0.13 | 0.10 |
| transpose fan_control (layered) | 125–2,000 | 0.99 | — | 1.23 | 0.03 | 0.02 |
| adjacency empty (paths) | 1,000–16,000 | 1.04 | — | 0.17 | 0.13 | 0.13 |
| adjacency binary (paths) | 1,000–16,000 | 1.01 | — | 1.10 | 0.38 | 0.38 |
| adjacency star (paths) | 1,000–16,000 | 1.01 | — | 1.10 | 0.38 | 0.38 |
| adjacency mixed (paths) | 1,000–16,000 | 0.99 | — | 2.39 | 0.64 | 0.64 |
| components binary (paths) | 1,000–16,000 | 1.02 | — | 0.78 | 0.26 | 0.26 |
| components star (paths) | 1,000–16,000 | 1.02 | — | 0.78 | 0.26 | 0.26 |
| components mixed (paths) | 1,000–16,000 | 1.02 | — | 1.13 | 0.26 | 0.26 |
| edge routes path (paths) | 1,000–64,000 | 0.96 | — | 7.79 | 2.56 | 2.56 |
| edge routes reverse (paths) | 1,000–64,000 | 0.96 | — | 7.66 | 2.56 | 2.56 |
| edge routes star (paths) | 1,000–64,000 | 0.96 | — | 7.79 | 2.56 | 2.56 |
| edge routes star reverse (paths) | 1,000–64,000 | 0.96 | — | 7.66 | 2.56 | 2.56 |
| edge routes binary (paths) | 1,000–64,000 | 0.96 | — | 7.79 | 2.56 | 2.56 |
| edge routes parallel (paths) | 1,000–64,000 | 0.99 | — | 37.03 | 9.73 | 8.19 |
| edge routes last duplicate (paths) | 1,000–64,000 | 0.96 | — | 9.11 | 5.12 | 3.58 |
| edge routes disordered (paths) | 1,000–64,000 | 0.96 | — | 9.11 | 5.12 | 3.58 |
| edge routes loops (paths) | 1,000–64,000 | 0.99 | — | 30.21 | 11.26 | 11.26 |

Most layered workloads count nodes. The two `exact gap parallel`
workloads count edges. The transpose fixtures count nodes
per layer, `lane ranks` counts segments, `coordinates` counts sort
keys and `search` counts obstacle boxes. In `search tracks` there are as many prior segments as boxes.
In the family suite, routing and crossing counts use edges. Overlap
removal uses boxes. Coordinated flows count edges or repeated copies.
The exceptions are `label gaps` for labels, `placement index` for IDs,
`label order` for labels, `port positions` for coordinates and `lane dependencies` for segments.
The rows marked per expanded edge and per reachable pair use those
counts as the size. The repeated-target rows count pairs of layers.
All preparation and scoring rows ending in `_edges` count input edges.
All other preparation rows count nodes.
Use the workload name before the parentheses to select it in the
corresponding benchmark executable.

## Ranking and ordering

Compare `orient dag` with `orient dag_cycles`. An acyclic input needs only
a topological check. For a cycle, the priority index groups vertices by
degree difference, then by input index. Removing a vertex changes only
its neighbors' entries. A high-degree node needs space only for the
scores it can reach. The parallel star exercises this compact index.

At 2,000 nodes, cycle breaking on the DAG with back edges fell from
8.96 to 1.44 million instructions against `6877bb6`. Time fell from 702
to 100 µs, calls from 902 to 18, requested memory from 616 to 237 KiB
and peak live memory from 261 to 141 KiB. Building the chain adjacency
index alone fell from 259 to 115 thousand instructions. The row cursors
become the final offsets, saving one allocation.

On a grid, paths of edges already at their minimum span can prove that
a shortcut cannot shorten. Stop searching after a linear number of edge
visits. At 45 × 45 nodes with one corner shortcut this reduced 461 million
instructions to 1.56 million and 24.87 ms to 82 µs. Calls fell from 77
to seven, requests from 1.84 MB to 145 kB and peak memory from 1.26 MB
to 97 kB. With a diagonal in each cell the cost fell from 489 million
to 2.55 million instructions. The plain grid stayed below 900 thousand.
With one loose edge, increasing the span of a tight incoming edge can
cost at least as much as shortening that loose edge would save. Requiring
a span of two on the last grid edge fell from 460 million instructions
to 1.19 million and 26.22 ms to 74 µs. Calls fell from 76 to seven,
requests from 1.74 MB to 145 kB and peak memory from 1.14 MB to 97 kB.

When all horizontal edges across the first row need more space, the
solver can move several columns together. This works for rectangular
meshes with unit weights and the same unused distance in each column
below the first row. This linear shortcut checks edge order before
combining the moves.

At 4,096 nodes, `rank grid row span` exceeded its linear limit on
`e0bd736`. Combining the moves reduced instructions from 13.54 million
to 438 thousand, time from 1.32 ms to 27 µs and calls from 31 to two.
Requests fell from 1.7 MiB to 32.5 KiB and peak memory from 955 to
32.5 KiB. The baseline used three samples and the new run used five.
The first-edge and mixed controls stayed near 13 million instructions.
All 10,000 comparisons with the previous solver matched.

The [grid alignment check](benchmarks/README.md#check-grid-alignment)
varies which edges need two layers. On a complete rectangle with one
positive weight, use [boundary paths](design.md#the-layered-class) to
minimize total span. Check each rectangular component independently.
Shuffling node IDs or permuting the edges does not change the bound.

On Roc `nightly-2026-12-13-baadc6a` with speed optimization, all seven
mixed patterns and all seven first-span controls passed their linear
instruction limits over eight sizes each. The mixed exponents ranged
from 1.015 to 1.039. The worst-case time bound still includes a log
factor. The table compares medians at width 353 with `70ac560`.
Memory figures use decimal MB.

| Doubled spans | Million instructions | Time (ms) | Calls | Requested | Peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| Every seventh | 4,013 → 159 | 332.73 → 8.72 | 37 → 16 | 54.14 → 14.22 | 30.10 → 10.10 |
| First only | 371 → 125 | 29.23 → 6.96 | 31 → 16 | 54.13 → 14.22 | 30.10 → 10.10 |

The old solver made 874,041 tree exchanges at width 353. Only 221
changed a rank. Changing the order of edges moved the expensive
pattern to another width. Of 63 tested widths through 447, the new
ranks matched at 18, chose different ties at 44 and reduced total
span from 561,766 to 561,536 at width 444. Check all ranks and each minimum
span in the benchmark tests. The fuzz target proves the bound independently by following
only tight edges from each boundary start.

Recognition costs an extra scan on some rejected inputs. At 65,536
nodes a chain with a shortcut from first to last rose from 39.98 to
41.02 million instructions and 1.92 to 2.02 ms. It took nine calls
instead of seven and requested 5.83 MB instead of 4.19 MB. Peak
memory stayed the same. Check both successors of the source before
following either side. Traversing the full chain first took 48.6
million instructions.

The same bound covers some extra edges. Compute the balance at each
vertex from **all** edges and check the [boundary pairs](design.md#the-layered-class)
again. A redundant constraint can change the cost. In the 2 by 4
[fuzz regression](package/fuzz_layered_ranking.roc), the plain ranks
would cost 23 with the added edges. The general ranker finds 22.

At width 353 with every seventh span doubled, compare the same nightly
against `b357634`. Figures are medians of three runs. Memory uses
decimal MB. Seven of the 14 mixed ladders with extra edges exceeded
the linear instruction limit before the change. All 42 ladders across
the three shapes and both span patterns now pass.

| Grid | Million instructions | Time (ms) | Calls | Requested | Peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| Plain | 165 → 147 | 8.85 → 7.28 | 16 | 14.22 | 10.10 |
| Corner shortcut | 4,237 → 180 | 343.29 → 9.17 | 42 → 22 | 69.09 → 22.19 | 30.10 → 10.10 |
| Diagonal in each cell | 4,442 → 199 | 356.89 → 10.43 | 38 → 22 | 78.13 → 22.19 | 45.14 → 10.10 |

Measure preparation separately. With every seventh minimum doubled,
the corner case fell from 396 to 43 ms. On diagonals, after the ranking
change alone, setting `max_sweeps` to zero took 23 ms instead of 1,107.
That control isolates the work of ordering layers.

| Preparation at width 353 with diagonals | Time (ms) | Calls | Requested (MB) | Peak (MB) |
| --- | ---: | ---: | ---: | ---: |
| Before either change | 2,319 | 864,403 | 216.64 | 74.56 |
| Boundary paths | 1,107 | 432,636 | 139.47 | 70.33 |
| Boundary paths without sweeps | 23 | 38 | 84.76 | 39.52 |
| Boundary paths and compact neighbor positions | 112 | 2,050 | 125.69 | 70.33 |

A linear scan can skip adjacent swaps when the median sweeps have
already removed all crossings. With just the first span doubled, the
scan alone reduced preparation from 987 to 675 ms and calls from
413,618 to 206,835. It saved no calls with mixed spans. Storing
nearby positions in a single word reduced the first-span case further
to 50 ms and 753 calls. At widths 87, 129, 178, 248 and 353 the
mixed case took 5.9, 13.3, 24.5, 51.7 and 112.5 ms. The plain grid
control took 40 ms at width 353, down from 55 ms after ranking alone.

For partial refinement, check the exchange order against recomputing
the cuts in full. Even a run of exchanges that leaves every rank
unchanged can alter the next cut.

Compare `order neighbors two` with `order neighbors one` and
`order neighbors parallel` to isolate the cost of a second neighbor.
Keep both positions inline even for parallel edges and positions above
63. At 16,384 nodes per layer, two neighbors fell from 68.96 million
instructions at `e8fb518` to 37.52 million and 3.36 to 1.85 ms.
Calls fell from about 65,300 to 16 and requests from 4.7 to 3.3 MiB.
Peak memory stayed at 2.5 MiB. The single-neighbor control rose from
25.68 to 26.61 million instructions.

The grid ranking control isolates a graph whose edges already meet their
minimum spans. Returning those ranks avoids unnecessary exchanges. For
integer weights, the DAG workload updates cuts along the exchange cycle.
At 2,000 nodes its candidate index raised peak live memory from 0.31 to
0.53 MB. Wide cuts can exhaust the index budget and require scans.
For fractional weights, the sign of a cut determines whether the solver
can exchange an edge. Scaled integer sums identify cuts whose sign is
certain. When rounding could affect that decision, the solver adds the
crossing weights in input order. Extreme totals use the general solver.

Against `ce32fec`, ranking a 2,048-node DAG with weight 0.1 on every edge
fell from 1.49 billion to 8.79 million instructions and from 99.06 ms to
676 µs. Calls rose from 69 to 86, requested memory from 756 KiB to 1 MiB
and peak memory from 307 to 540 KiB. Cycling the weights from 0.1 to 1
reduced 797 million instructions to 9.19 million and 48.56 ms to 722 µs.
That case used 87 calls, 1.4 MiB requested and 917 KiB peak. The unit
weight control took 8.33 million instructions on both revisions.

In a graph with a central path, some branches can move independently.
Each such branch leaves the path and rejoins it several layers later.
When the tight edges form the initial tree and each branch has a single
exit, only the incoming and outgoing weights determine its rank. Equal
weights leave the branch in its initial layer.

At 4,000 nodes the mixed-weight long-span case fell from 546 to 2.24
million instructions and 38.71 ms to 153 µs against `dd675f8`. Allocation
calls fell from 109 to eight, requests from 3.2 MiB to 281 KiB and
peak memory from 1.9 MiB to 172 KiB. With weight 0.1 throughout, time
fell from 10.32 ms to 144 µs. These figures cover ranking only.

### Checking mixed pin widths

At 8,000 pins the [width bands](design.md#checking-pins-on-one-layer)
gave the following five-run medians against `f9b714f` with optimized
nightly `baadc6a`. One wide pin kept the backward scan running long
after every smaller pin would fit. Discarding smaller pins alone
cannot help when the remaining widths decrease.

| Input | Million instructions | Time (ms) | Allocation calls | Requested | Peak live |
| --- | ---: | ---: | ---: | ---: | ---: |
| Equal | 3.33 → 3.39 | 0.349 → 0.274 | 31 → 16 | 1.4 MiB → 953 KiB | 631 → 375 KiB |
| Wide first | 387.35 → 4.25 | 32.69 → 0.346 | 31 → 16 | 1.4 MiB → 953 KiB | 631 → 375 KiB |
| Wide first, decreasing | 387.29 → 4.38 | 30.83 → 0.369 | 31 → 32 | 1.4 → 1.7 MiB | 631 → 836 KiB |

For decreasing widths, 4,096, 8,192 and 16,384 pins took 6.52, 25.37
and 101.03 ms before the change and 0.27, 0.47 and 0.87 ms after it.
The extra band index costs one word per retained pin. A separate
100,000-input check matched all pairwise comparisons, including
subnormal widths, reversed pin declarations and nearly equal gaps.

### Validating and labeling long edges

Two costs can be avoided before considering the size of the returned
paths. Check cross-layer order rules as soon as the ranks are known.
On 512 nodes with long branches, rejecting an invalid rule before
expansion cut preparation from 3.33 to 0.054 ms and exact preparation
from 0.670 to 0.061 ms. Allocation calls fell from 292 to 24 and
37 to 28 respectively. Requests fell from 6.13 and 3.14 MiB to
132 KiB each. Both peaks fell below 60 KiB from 4.51 and 3.01 MiB.

For a straight route, keep the first label index for each end of
each long edge. The other labels use that anchor in constant time.
With 4,096 labels on an edge spanning 4,096 layers, time fell from
37.31 to 0.46 ms near the target and 21.89 to 0.45 ms near the source.
The one-label control took 0.40 ms and centered labels took 0.45 ms.
The cache added one allocation and 24 requested bytes. Peak live
memory held at 416 KiB. These medians compare optimized native builds
with `3ca1254`. All 32,512 anchor coordinates across 512 layouts
matched bit for bit.

For long edges, compare the number of source nodes with the number of
unit edges produced by splitting. The long-span fixture produces
quadratically many unit edges. The separate `virtual chains per expanded
edge` workload checks linear growth against that output size. The
placement check uses the same denominator. Neither bound implies linear
work in the original input size.

Compare placement with expansion alone. Against `fbf6e1d`, storing the
first waypoint and count for each edge cut expansion at 1,024 nodes
from 15.56 to 14.62 million instructions and seven calls to six. Requests
and peak memory both fell from 10.06 to 8.03 MiB. Time rose from
0.79 to 1.01 ms. Placement also shares adjacency and crossing results
across the four alignments. A column with one node per layer needs no
horizontal alignment.

| Placement | Million instructions | Time (ms) | Calls | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chain, 4,096 nodes | 33.36 → 9.49 | 2.74 → 0.67 | 16,486 → 8,207 | 4.64 → 1.22 | 0.60 → 0.56 |
| DAG, 4,096 nodes | 82.61 → 55.14 | 5.68 → 4.14 | 70,077 → 35,857 | 13.38 → 7.65 | 0.97 → 1.10 |
| Long spans, 512 nodes | 417 → 310 | 32.88 → 24.48 | 16,082 → 6,035 | 113.2 → 59.1 | 9.88 → 10.03 |

Run the `sparse-bridges` example in `fuzz_layered_scaling.roc` to check
a graph where connecting copies changes the ranking work. One copy
already meets all minimum spans. With bridges, different sources need
different starting ranks. Walking each connected component in both
directions tests whether all spans can still be met exactly. Isolated
nodes need no traversal. In the optimized build, 2 through 64 joined
copies all took 18 allocations. Keep the development build in the checks
too. Its allocation counts depend on the compiler.

Check the number of completed rounds before attributing growth to
ordering. The 125-node DAG stops after two rounds. At 250 through
16,000 nodes it uses all four. Each fixed round count from one to four
showed linear growth. The one-round controls include the small inputs.

For layers up to 64 nodes wide, two bit masks track the first two
edges to each position. A counter covers further edges to one hub.
The two-target control requires the general counter. Both defer
counting edges from the current source until all its queries finish,
so edges leaving the same node never count as crossings.

A sweep stores distinct neighbor positions in a 64-bit mask relative
to the smallest position. A duplicate or a wider span needs a list
so parallel edges keep their weight. Only use the mask when summing
the prefix in any order is exact in `F64`.
Against `4ffb324`, 2,000-node dense ordering fell from 312 to 233 million
instructions and from 16.36 to 13.51 ms. Calls fell from 31,983 to 31
and requested memory from 8.21 to 6.02 MiB. Peak live memory stayed
at 3.76 MiB. The one-round controls hold the sweep count constant.

The `transpose fan` case moves a hub past each neighbor. Looking up
each position in the sorted list of neighbors avoids rescanning that
list for each swap. At widths of 500, 1,000 and 2,000, the pass fell
from 5.23, 18.47 and 69.11 million instructions to 0.60, 1.23 and 2.54
million. For a DAG, compare the number of rounds as well as the number
of edges after splitting. The smallest case stopped after two rounds.
The larger cases ran four.

### Exact ordering

A complete two-by-two gap always crosses. Repeat the edges, put a
chain before the gap or add isolated nodes to its first layer. Even
with just eight choices beyond the node count, copying permutations
and scoring every pair of edges made these cases grow faster than
the input. A zero-effort control isolated the cost of search. Sorting
repeated positions still affected that control, so the sweep now
counts occurrences when the range fits in a table the size of the row.

The search removes and restores nodes in index order, scoring each
completed gap with the sweep’s crossing counter. At 1,024 edges or
nodes, native comparisons against `e4b387c` gave these results.

| Gap | Instructions (millions) | Time (ms) | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Parallel | 26.66 → 2.52 | 1.87 → 0.154 | 315 → 136 | 1.0 MiB → 327 KiB | 92 → 82 KiB |
| Deep | 52.18 → 4.89 | 4.31 → 0.488 | 5,211 → 77 | 51.0 MiB → 740 KiB | 18.3 MiB → 209 KiB |
| Wide | 7.41 → 2.11 | 0.624 → 0.106 | 2,149 → 77 | 11.0 MiB → 458 KiB | 10.5 MiB → 97 KiB |

The deep control rose from 3.93 to 4.10 million instructions. All
10,000 comparisons with the recursive search returned the same order
and proof status. The number of possible permutations is still
factorial. The budget limits choices, and each completed gap can
require another pass over its edges.

### Ordering previous positions

Isolate a single layer before placement with the `hint order` workloads.
On Apple Silicon, optimized Roc nightly `baadc6a` measured n log n
instructions for `List.sort_with` on shuffled coordinates. The same
sort was linear on ascending, descending and equal coordinates.
The following measurements compare against `1ab14d5` with roc-star
0.10.0. Both memory columns use KiB.

| Coordinates | Nodes | Instructions (M) | Time (µs) | Allocations | Requested | Peak live |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Shuffled | 16,384 | 8.91 → 2.20 | 865 → 170 | 3 → 4 | 256 → 384 | 256 → 384 |
| Shuffled | 32,768 | 19.11 → 4.46 | 1,940 → 414 | 3 → 4 | 512 → 768 | 512 → 768 |
| Shuffled | 65,536 | 40.15 → 8.93 | 4,140 → 804 | 3 → 4 | 1,024 → 1,536 | 1,024 → 1,536 |
| Ascending | 65,536 | 1.21 → 0.92 | 67.7 → 44.1 | 3 → 1 | 1,024 → 0.04 | 1,024 → 0.04 |
| Descending | 65,536 | 1.55 → 1.31 | 81.8 → 66.3 | 3 → 2 | 1,024 → 512 | 1,024 → 512 |
| Equal | 65,536 | 1.40 → 0.92 | 90.0 → 41.0 | 3 → 1 | 1,024 → 0.04 | 1,024 → 0.04 |

[LayeredOrder](package/LayeredOrder.roc) receives each layer in node
index order. Leave nondecreasing layers alone and reverse only strictly
decreasing layers. For the rest, [RouteSort](package/RouteSort.roc)
orders numeric keys stably. It limits insertion work within buckets
and falls back to at most eight byte passes. The extra key array costs
space on shuffled layers. The [layered fuzz target](package/fuzz_layered_contract.roc)
compares every result with sorting by coordinate then node index.

## Preparation and position hints

In a shared hub, every proposed reversal from sink to source conflicts
with a hard path. Let the opposite search take a turn after at most 16
links, even partway through a long list of neighbors. Against `6c39a3a`,
256, 1,024 and 4,096 pairs fell from 1.05, 13.00 and 190.04 million
instructions to 0.43, 1.88 and 7.14 million. The largest fell from
18.74 ms to 478 µs. Interleaving rules that link consecutive pairs cut
20.59 ms to 510 µs for that case. With separate hubs the cost stayed
near 4.68 million instructions and 0.33 ms. The shared and separate
cases each used 18 calls, 2.3 MiB requested and 1.4 MiB peak.

A forest can defer untouched branches when each hard edge discovers
a new node. Two shuffled binary trees totaling 262,144 nodes fell from
684.67 to 453.76 million instructions. Calls rose from 20 to 21 and
requests from 72 to 74 MiB. Peak memory fell from 50 to 48 MiB.
Single binary and five-way trees used 3% and 2% more instructions.
All 100,314 comparisons on each compiler accepted the same rules.

Compare the `layer rules` workloads on an edgeless graph. Reversing a
chain of minimum spans used to force a complete scan and copy of the
ranks for each additional layer. A single pass still handles rules that
arrive in dependency order. For other orders, group equal layers and
visit each dependency once. At 2,000 nodes against `d5d7d42`, the
reversed chain fell from 125.69 to 1.79 million instructions and from
7.08 ms to 163 µs. Allocation calls fell from 2,010 to 23 and requests
from 30.8 MiB to 485 KiB. Peak live memory rose from 125 to 156 KiB.
The forward chain took 1.03 million instructions, up from 1.02 million,
with the same 12 allocations. Checking the minimum and maximum once for
all first and last rules cut 13.20 million instructions to 557 thousand.

Use the `prepare chain` cases to isolate validation of one rule at a
time. At 2,000 nodes, attaching both ends of every edge requested
385 MB when duplicate checks scanned earlier declarations. Indexing
the endpoints reduced that to 1.38 MB and preserved which declaration
gets the diagnostic.

The `hints chain reflow` case supplies a position for every node. At
2,000 nodes, looking up the last valid hint by node cut requests from
198 MB to under 6 MB, while peak live memory rose from 0.39 to 0.47 MB.
For wide layers, compare hints in the required order with hints in
reverse order. With interleaved hints, a depth-first traversal identifies
required chains. For two chains, keep the earliest reachable position
on the opposite chain. For three to 64 chains, index links between
chains by position. A new preference can then check for a cycle by
propagating positions instead of visiting every intermediate node.
If the index would exceed eight entries per node on average or the
chain count exceeds 64, search from both ends. This general search
can still revisit many vertices.

If every required edge follows one preferred path, accept the path.
If every edge runs against it, start a new run whenever the next
vertex points back into the current run. No earlier run can reach
this one. A mix of directions needs the general cycle check.

At 65,536 nodes, compare the isolated tree searches with `1de4ea6`.
Times are in milliseconds and memory in MiB.

| Preference | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Forward | 98.64 → 3.90 | 5.80 → 0.23 | 18 → 2 | 16.5 → 2.5 | 11.5 → 2.0 |
| Reverse | 75.25 → 6.16 | 4.76 → 0.32 | 20 → 3 | 17.5 → 3.0 | 12.5 → 3.0 |
| Shuffled | 158.74 → 150.16 | 28.51 → 26.74 | 20 → 21 | 17.5 → 18.0 | 12.5 → 12.5 |

Forward and reverse passed the linear check, including full layouts.
At `e0c8bc1`, the shuffled binary tree fit n log n in isolation and a
five-way tree fit a power of 1.14. The accepted rules matched the
earlier search on 130,320 inputs.

Once a simple path of preferences leaves a vertex, no later preference
uses it. Bypass a sink with up to eight incoming edges. With one parent,
redirect up to five outgoing edges to that parent. Keep larger lists
intact so a long path cannot repeatedly move a large fan of links.
Store the visit marks next to positions.

At 65,536 nodes, compare with `13a532a`. Both searches still fit n log n
in isolation. All 145,320 sets of accepted rules matched the previous
search. Full layouts passed all 23 preference checks.

| Shuffled tree | Instructions (millions) | Time (ms) | Calls | Requested (MiB) | Peak (MiB) |
|---|---:|---:|---:|---:|---:|
| Binary | 135.41 → 110.59 | 43.85 → 35.99 | 21 → 20 | 18 | 12.5 |
| Five children per parent | 102.94 → 91.33 | 23.43 → 19.73 | 21 → 20 | 18 | 12.5 |

For a tree with preferences along one path, keep each untouched subtree
out of the search until the first preference reaches it. Add its
ancestors first, inheriting positions and reachability marks. Retain
parents with pending children. The accepted rules matched across
115,329 native comparisons.

| Shuffled tree | Nodes | Instructions (millions) | Time (ms) |
|---|---:|---:|---:|
| Binary | 65,536 | 111.61 → 100.20 | 19.44 → 18.15 |
| Binary | 131,072 | 291.06 → 263.76 | 62.22 → 63.20 |
| Binary | 262,144 | 587.59 → 534.89 | 160.44 → 155.64 |
| Five children per parent | 65,536 | 92.67 → 89.93 | 14.60 → 15.33 |
| Five children per parent | 131,072 | 221.78 → 183.38 | 40.65 → 33.58 |
| Five children per parent | 262,144 | 537.34 → 375.02 | 135.25 → 94.40 |

At the largest size the forward control stayed at 15.60 million
instructions and two calls. Both shuffled cases made 21 calls,
up from 20. Requests rose from 72 to 74 MiB and peak memory fell
from 50 to 48 MiB. Both meet the n log n limit. Binary trees still
cost over five times as many instructions for four times the nodes.

A reverse search can stop at a predecessor that already reaches
a sampled node on the same path. At 524,288 nodes this reduced the
binary tree from 1.37 to 1.05 billion instructions and 575 to 415 ms.
The five-way tree fell from 888 to 776 million and 307 to 251 ms.
Both kept 21 calls, 148 MiB requested and 96 MiB peak live. The
forward control stayed near 30.7 million instructions. At 65,536
nodes the binary case rose from 17.46 to 19.03 ms. The isolated
searches still fit n log n through 524,288 nodes. All 115,329
comparisons preserved the accepted rules.

Moving a large block partway into the available gap leaves room for
later insertions. At 524,288 nodes, the shuffled binary tree fell
from 1.06 to 1.02 billion instructions and 531 to 427 ms against
`b6f7c5f`. The five-way tree fell from 777 to 760 million and 283 to
268 ms. Allocation counts and bytes stayed the same. At 4,096 nodes,
instructions rose by 5% and 3% respectively. The forward control stayed
near 30.7 million instructions at 524,288 nodes. Both shuffled workloads
still fit n log n. Both compilers preserved the accepted rules in
115,320 generated comparisons and 36 tree cases each.

Skip branches with no remaining outgoing edges. When all hard rules
start at the same node, each new preference can be checked directly.
On a 65,536-node star this cut instructions from 42.51 to 2.69 million,
time from 3.17 to 0.21 ms, calls from 19 to three, requests from 17.5
to 5.4 MiB and peak memory from 12 to 4.9 MiB.

With interleaved runs at 524,288 nodes, the shuffled binary tree fell
from 1,035 to 965 million instructions and the five-way tree from
764 to 635 million. Elapsed times fell from 555–638 to 482–485 ms
and from 334–400 to 211–225 ms respectively. Both still took n log n
work, with 21 calls, 148 MiB requested and 96 MiB peak. The forward
control fell from 30.7 to 29.6 million instructions. At 4,096 nodes
the binary case rose from 6.42 to 6.62 million. Both compilers matched
115,356 native comparisons each.

At 524,288 nodes, visiting a directed forest through parent and sibling
links reduced the shuffled binary search from 990–993 to 838–840 million
instructions. The five-way tree fell from 642–644 to 510–513 million.
Both searches still fit n log n. Calls fell from 21 to 14, requests from
148 to 104 MiB and peak space from 96 to 88 MiB. Five-way timings
overlapped in repeat runs. The forward control stayed at 29.6 million
instructions. Each compiler reproduced 80,000 sets of accepted rules.

#### Alternating search directions

Compare one link in each direction with the 16-link batches and
two-to-one schedule on `400a696`. With Roc 0.1.0, roc-star 0.10.0 and
`--opt=speed`, all three hub checks passed the linear instruction limit
from 256 through 32,768 pairs. Large adjacency lists accounted for
much of the difference. The control gives each pair a separate hub.

| At 32,768 pairs | Instructions, millions | Median ms | Calls | Requested MiB | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Shared hub | 69.62 → 55.89 | 4.33 → 3.21 | 18 | 18.8 | 12 |
| Shared hub with chain | 81.56 → 69.46 | 5.16 → 3.95 | 20 | 23 | 14 |
| Separate hubs | 45.34 → 45.76 | 3.05 → 3.10 | 18 | 18.8 | 12 |

All 23 full layouts with hints passed their linear instruction checks.
On the isolated shuffled trees the effect was mixed. Extending the
series through 524,288 nodes gave 1.13 → 1.12 billion instructions
and 438 → 426 ms for binary, 881 → 874 million and 238 → 234 ms for
five-way. Both used 14 calls, 104 MiB requested and 88 MiB peak.
At 131,072 nodes binary rose from 239 to 256 million and 41 to 43 ms.
The forward control stayed near 43 million instructions at 524,288.
Keep both n log n limits. Alternating links bounds the wait for the
opposite search. Later hints can still revisit the same vertices.

#### Indexing chains

Store prefix maxima in a Fenwick tree for each indexed chain pair.
Give each node a level. Every accepted rule leads to an equal or
higher level, so a path back to the proposed predecessor cannot
go above its level. Skip a search if the proposed successor is
already higher. Otherwise, after accepting the rule, raise the
reachable parts of each chain through the predecessor’s old level.
Allocate at most two level slots per node on average. After 32
writes per node on average, finish the current update and discard
the levels. The crossing index alone still checks each rule.

When the hard rules form one directed tree, keep branches together
in discovery order. Isolated nodes are fine. For several trees, use
queue order. Discovery order on 8,000 nodes in disconnected pairs
took 1.11 billion instructions instead of 96.78 million. A general
search remembers up to 64 meeting points. Increase the minimum search
length by 32 steps per point already recorded.

Time the search separately from the full layout. On 65,536 nodes
with shuffled preferences, the following compares against `12dee33`.
Time is in milliseconds and memory in MiB.

| Hard rules | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| 5 chains | 79.34 → 61.23 | 6.34 → 4.66 | 35 → 37 | 13.5 → 14.0 | 8.3 → 8.8 |
| 32 chains | 100.92 → 63.97 | 10.42 → 5.13 | 34 → 36 | 12.4 → 12.9 | 7.4 → 7.9 |
| 64 chains | 288.26 → 78.10 | 19.76 → 6.72 | 36 → 38 | 16.0 → 16.5 | 10.1 → 10.6 |
| Binary tree | 197.86 → 158.83 | 37.91 → 30.09 | 22 → 20 | 18.0 → 17.5 | 12.5 → 12.5 |

All three chain searches met the linear instruction limit across
nine sizes from 256 to 65,536. The tree still fit n log n in isolation.
The reversed tree control cost 3.5% more instructions at 16,384 nodes.
Native comparisons matched the accepted rules on 100,320 inputs.

For the full layout, compute each four-way median from its four
values, traverse blocks without making lists for every member and
clip straight lines directly between their endpoints. At 8,192 nodes
with five shuffled chains, calls fell from about 213,500 to 388,
requests from 38.8 to 23.2 MiB and time from 12.36 to 8.92 ms. Peak
memory stayed at 2.4 MiB. With 64 chains, calls fell to 391 and
time from 15.86 to 10.46 ms. Native comparisons matched on 50,000
layouts and 100,320 sets of ordering rules.

Time preparation separately. At 32,768 nodes without required orders
it took 3.49 ms and 41.73 million instructions. Three and 64 chains
each took about 4 ms and 47 million instructions. All three passed
the linear check from 1,024 through 32,768 nodes.

Check isolated nodes separately. They need initial positions even
when no edge visits them. At 16,000 nodes, honoring their reverse order
took 27 µs against 23 µs for ignoring it. Both made four calls.
Requested and peak memory each stayed at 375 KiB. Initializing each
real node once also cut the star control from 156 to 27 µs.

Use all nine sizes for the shuffled pair of chains in the instruction
check, as for the other chain counts. On `34e6fa2` the six sizes up to
8,192 nodes fit n log n once and passed the linear budget in isolation.
Across nine sizes the fit was n^1.04 for instructions and n^1.02 for
requested bytes. Time still fit n log n. At 65,536 nodes the layout
took 110.63 ms and 701.44 million instructions, made 308 allocations,
requested 147.7 MiB and peaked at 19.5 MiB.

At 8,192 nodes the interleaved chain took 53.15 ms against `e044539`.
Indexing the chain reduced this to 14.08 ms. Calls changed from 213,496
to 213,490, requests from 40.44 to 40.04 MB and peak memory stayed at
2.56 MB. The shuffled pair of chains fell from 47.05 to 14.95 ms. For
a shuffled binary tree, moving past the other endpoint instead of tying
its position cut the cost further, from 235 to 227 million instructions.
Spread positions across the available range. With consecutive integers,
moving past one target can tie the next one. This raised paired hints
to 77.47 million instructions at 2,000 nodes. Wider spacing brought
that down to 45.66 million and reduced time from 6.58 to 5.01 ms.
Both used 52,500 calls, requested 9.5 MiB and peaked at 610 KiB.
Check the full paired ladder through 8,000 nodes after changing this step.

At 1,024 nodes, making every middle node precede the last one on its
layer took 12.66 ms against `0365252`. Limiting the searches and visiting
predecessors in rule order with a stack reduced that to 1.34 ms.
Instructions fell from 153 to 21.5 million, calls from 28,043 to 27,042,
requested memory from 13.37 to 5.30 MB and peak memory from 319 to 311 kB.
The control with reversed hints alone took 1.25 and 1.22 ms.

## Routing quality and cost

In `search high bend` the elbow takes 24 units of travel and one
300-unit turn. With a budget of 64 expansions, `a045ee3` returned no
path at 125, 250, 500, 1,000 and 2,000 boxes. Lowering the turn price
to ten let the search finish at every size. Charging unavoidable turns
in the queue priority solved the example but added six crossings across
4,096 default drawings. Instead, use the [turn bound](design.md#counting-bends-at-the-ports)
only to exclude moves that cannot match a known path. All 4,096 native
drawings matched byte for byte.

Compare the same searches at 2,000 boxes. Times are in milliseconds
and memory in KiB. The high bend row compares an exhausted search
with one that returns the elbow.

| Search | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Elbow | 3.62 → 3.42 | 0.33 → 0.34 | 102 → 98 | 1,152 → 1,094 | 481 → 451 |
| High bend | 4.51 → 4.32 | 0.36 → 0.39 | 80 → 113 | 981 → 1,433 | 422 → 600 |
| Wall | 5.06 → 4.28 | 0.40 → 0.38 | 112 → 105 | 1,404 → 1,229 | 600 → 516 |
| Zero budget | 3.02 → 3.02 | 0.29 → 0.31 | 35 | 924 | 422 |

When [deferring moves](design.md#deferring-distant-moves), checking
only the earliest queue estimate forced a retry at 2,000 boxes in the
high bend case. It took 79.54 million instructions and 15.4 MiB peak.
The second bound excludes those moves using the known elbow cost.
All seven search series passed their linear instruction budgets.

Compare `parallel_bundle` with refinement disabled to isolate conflict
checks. On `6b20abb`, at 30, 60, 120, 240 and 300 edges, the default
grew as n^1.53. At 300 edges, disabling the shared path penalty left
24.85 million instructions unchanged. Disabling refinement reduced that
to 6.46 million. The conflict checks visited the same crowded grid cells
even when the selected tracks could never change.

The [channel sweep](design.md#choosing-and-spacing-orthogonal-routes)
and skipping those checks passed the linear limit on all five sizes,
including the reflected case. At 300 edges the default took 6.20 million
instructions and 0.41 ms, down from 1.91 ms. Calls rose from 1,366 to
1,371 and peak space from 334 to 348 KiB. Requested space stayed near
1.1 MiB. Routes that can change still pay for conflict checks.

At 120 edges, `parallel_walls` took 2.40 million instructions and 157 µs,
down from 61.56 million and 3.13 ms. Allocation calls fell from 36,700 to
1,290, requested space from 9.2 MiB to 477 KiB and peak from 164 to
157 KiB. The open control took 143 µs, down from 192 µs. Calls rose
from 1,081 to 1,125. Each bundle queries its obstacle window once per
direction and axis. Overlapping windows can still revisit many boxes.

In 4,096 native v1 drawings the interval sweep preserved 459 crossings,
31 shared tracks and 54,853 bends. Approaches of at most 12 units rose
from 3,315 to 3,324. A wider separation between tracks can leave less
room for the last turn. Compare seeds 131, 191 and 329.

[Spacing the first and last turns](design.md#room-for-the-first-and-last-turns)
preserved the crossing, shared track and bend counts of every native
drawing. Approaches of 12 units or less fell from 3,324 to 2,367.
The count fell in 688 drawings and rose in none. Total length rose
from 4,899,384 to 4,900,158 units. None of the 4,096 drawings had a
route through an unrelated node.

Charging for bends at the joins to fixed port segments reduced
crossings from 459 to 437, bends from 54,853 to 54,847 and short
approaches from 2,367 to 2,336 on those same 4,096 drawings. Seed
1201 gained a crossing. Shared tracks rose from 31 to 32, with
increases on 1654, 2859 and 3534. The first run sent routes through
nodes on 1572 and 1611. Their starts lay inside the clearance margins
of other nodes. Clipping the margins before search restored zero
routes through unrelated nodes. The change optimizes one path in
its search window. Lane separation can still change the final drawing.

Using the largest feasible uniform gap in every positive opening cut
shared tracks from 32 to 25 and crossings from 437 to 433 on the same
4,096 drawings. No drawing gained either. Bends and total length stayed
the same. Short final approaches rose from 2,336 to 2,342 across the
same 1,186 affected drawings. Check seed 354 for the tradeoff. The
shared track disappears but one more approach is 12 units or shorter.

For parallel edges, measure port ordering with `parallel_bundle`,
`parallel_reflected` and `parallel_narrow`. The last has only eight
units available for all the turns. On the reflected case, one five-run
sample exceeded the linear instruction budget and a 15-run repeat passed.
The order of the endpoints explains why a full comparison sort still
did extra work. Sources and destinations each arrive in order, but
their interleaving alternates between nodes.

The table shows the medians of 15 optimized native runs for 300 edges
in the narrow opening. Check 30, 60, 120 and 240 edges as controls.

| Work done | Million instructions | ms | Allocations | Requested KiB | Peak KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sort both ends together (`c729985`) | 6.47 | 0.38 | 1,375 | 1,135 | 333 |
| Skip ordering a fan with one opposite node | 6.43 | 0.38 | 1,369 | 1,117 | 333 |
| Also merge ordered source and destination ports | 4.67 | 0.28 | 1,365 | 1,088 | 333 |

At 300 edges the reflected case fell from 6.21 to 4.41 million
instructions. Disabling refinement on the wide bundle still showed
the improvement, from 6.12 to 4.32 million. The merge uses linear
work only when each stream is ordered. An inversion in either stream
falls back to the full sort. The 4,096 native drawings were byte
identical before and after the two ordering changes.

When opposing ports extend past each other, the bundle can return
through the opening between the boxes. The `parallel_return` case
uses an eight-unit opening. At 30, 60, 120, 240 and 300 edges, general
search and refinement took 37, 299, 1,009, 3,896 and 5,638 million
instructions. Disabling refinement left superlinear growth in the
first routes. Computing four ordered turns per edge brought the same
series down to 1.22, 2.31, 4.53, 9.15 and 11.42 million.

These are medians of nine optimized native runs at 300 edges.

| Return path | Million instructions | ms | Allocations | Requested KiB | Peak KiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Search and refine | 5,638 | 412.80 | 243,796 | 549,318 | 887 |
| Search only | 665 | 43.30 | 40,695 | 67,963 | 748 |
| Ordered turns and refinement | 11.42 | 0.76 | 2,601 | 1,682 | 529 |
| Ordered turns only | 11.33 | 0.74 | 2,599 | 1,668 | 529 |

At 4,800 edges, ordered turns with refinement took 185 million
instructions, 13.68 ms, 39,289 allocations, 23,815 KiB requested
and 8,310 KiB peak. The fitted instruction exponent was 1.01. The
two-turn control stayed at 4.67 million instructions for 300 edges.
Across 4,096 Routing v1 drawings, crossings fell from 433 to 415 and
shared segments from 25 to 21, with 54,847 bends in both runs. Total
length rose by 97 units across the corpus. Two drawings gained parallel
runs less than six units apart, and one gained a short approach.

Against `fbdbca2`, all 65 routing workloads stayed within their linear
instruction limits across 428 cases. The extra pass costs most on
`loop_blocked`. Across 125 to 1,000 edges the instruction exponent was
1.009. At 1,000 edges, instructions rose from 31.61 to 33.51 million
and time from 2.43 to 2.48 ms. Calls rose from 5,161 to 5,166 and
requests from 3,600 to 4,163 KiB. Peak memory stayed at 1,229 KiB.
At 8,000 edges, `shared_port` took 60.58 ms instead of 59.30 ms
and requested 57.0 MiB instead of 52.8 MiB. The 300-edge parallel
bundle stayed at 6.24 million instructions with unchanged allocations.

Use the [playground replay test](playground/README.md#check-seed-replay)
to compare the same 512 graphs across builds. The v1 generator fixes
the graph, node sizes, direction and settings for each seed. From
`1f17bb3` to `780faaa`, crossings fell from 453 to 50, shared tracks
from 80 to three and bends from 7,050 to 6,845. Total path length rose
from 584,719 to 589,136 units. There were still crossings in 26 drawings,
including 14 layered DAGs.

Inspect seeds 3, 7, 9, 20 and 23 for bypasses and edges converging
on one face. Together these went from 16 crossings to zero and 88
bends to 83. In seed 163 a return path competes with an incoming edge.
Ordering the turns next to the shared node also works when one path
continues through more turns. Sorting only paths with two bends left
two crossings in that drawing.

When several edges approach one side, put nearer aligned destinations
first and share the gap between turns from both directions. Keep the
existing tracks when there is too little room. Seeds 2,285 and 2,816
catch cases where forcing new spacing adds crossings or shared tracks.
Seed 363 still has two crossings.

Use seeds 39, 51, 146, 203 and 402 to separate two effects. The router
orders exterior turns while keeping fixed group crossings in place.
Across 4,096 native replays against `fbf6e1d`, this cut crossings from
930 to 736 and shared tracks from 623 to 272. No drawing gained either.
The 56,110 bends and total length of 4,914,263 units stayed the same.

The playground also keeps independent branches together between stages
and assigns separate ports to their edges. This cut crossings to 487,
shared tracks to 48 and bends to 55,882. Total length fell to 4,897,270
units. No stage drawing had a crossing or a shared track. Seven drawings
gained bends and 13 gained tight turns. Count tight turns separately
from drawings with a short final approach.

On 256 grouped triples the router spent 139.74 million instructions
against 127.03 million before, taking 13.21 ms against 10.30 ms. Calls
rose from 147,200 to 148,700, requests from 15.4 to 16.9 MiB and peak
memory from 1.2 to 1.9 MiB. Plain fans also rose from 37.06 to 49.28
million instructions and 2.70 to 4.82 ms. The fixed group crossing
control stayed near 30.6 million instructions.

Compare `route fan shared` with `route fan separate` to isolate the
cost of fitting turns at a shared destination. At 1,024 incoming edges,
instructions rose from 43.45 to 43.86 million against `8af6053`.
Forcing new spacing on wide fans took 61.69 million. Time rose from
3.12 to 3.90 ms during concurrent builds. Calls stayed at 11,436,
requests rose from 6.24 to 6.29 MB and peak memory stayed at 2.33 MB.

For the cost of including longer paths, compare `219eb59` and
`77e3a51`. In the 2,000-node dense guided case, instructions rose
from 3.12 to 3.14 billion and calls from 577,832 to 595,311.
Requested memory rose from 133.2 to 134.8 MB and peak live memory
stayed at 33.3 MB. Elapsed time rose from 567 to 651 ms during
concurrent builds. Without guides the same size took 503 and 489 ms,
with 2.77 billion instructions and 643,272 calls in both runs.

For a merge between facing ports, check both straight approaches.
With 74 units between layers, each default path into `build` now turns
37 units from the box in all four directions. The two horizontal
approaches previously ended with just eight units. The pipeline
still has 16 bends and zero crossings. The two incoming edges use
separate ports. The route quality target varies clearance, spread
and direction and checks both default and explicit settings.

### Removing a pair of crossings

Compare [the turn order step](design.md#removing-two-crossings-together)
with `2978cd0` on Routing v1 seeds 1 through 4,096. Each changed
drawing lost exactly two crossings. Checking every pair of segments
found no new contacts or box hits. The ports, lengths and bend counts
stayed the same. All 2,048 sparse controls matched byte for byte.

| Ordering | Crossings | Drawings with crossings | Pairs crossing twice |
| --- | ---: | ---: | ---: |
| Sweeps | 415 → 381 | 215 → 204 | 59 → 42 |
| Crossing search | 357 → 321 | 177 → 166 | 61 → 43 |

The layer order alone cannot predict the final crossing count.
With Crossing search, seeds 1302, 2862, 3351 and 3975 each dropped
from three crossings to one. On 939 and 3050, Sweeps now has four
crossings and Crossing search has five.

Run [the channel benchmarks](package/bench_channel.roc) at six sizes
from 256 to 8,192 pairs. In the ordered control, the sweep runs but
no pair needs a swap. All four workloads passed the linear instruction
limit. These are native Roc 0.1.0 medians at 8,192 pairs.

| Turns | Million instructions | ms | Calls | Requested MiB | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ordered | 58.93 | 4.91 | 18 | 17.6 | 8.6 |
| Staggered | 124.43 | 10.14 | 8,221 | 24.1 | 10.1 |
| Reversed | 124.36 | 10.18 | 8,221 | 24.1 | 10.1 |
| Equal coordinates | 106.75 | 8.24 | 8,220 | 21.6 | 8.4 |

On `route shared_port`, instructions rose from 151, 308 and 643
million to 178, 363 and 732 million at 2,000, 4,000 and 8,000 edges.
At 8,000 edges, time rose from 61.19 to 69.07 ms and requested
memory from 68.7 to 90.4 MiB. Reserving space for tracks avoided
another 11 MiB of requests. Calls held near 188,000 and peak memory
at 17.5 MiB. Without refinement the control stayed near 370 million
instructions and 61.9 MiB requested. A shared segment alone can
trigger the sweep even when no turns can exchange places.

### Straightening a long guided path

Give one edge alternating horizontal and vertical steps. Short steps
trigger repeated shortcuts. Long steps and zero gap disable them.
On Apple silicon with Roc 0.1.0 and speed optimization, the short
case grew faster than quadratically. These are the reduced native
workloads with centered side ports.

| Steps | Scan | Instructions | Time | Allocations | Requested | Peak live |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 128 | Restart | 86.29 M | 7.61 ms | 3,869 | 3.9 MiB | 70.8 KiB |
| 256 | Restart | 487.26 M | 40.81 ms | 8,396 | 15.9 MiB | 129.6 KiB |
| 512 | Restart | 3.12 G | 263.80 ms | 18.6 k | 66.4 MiB | 272.9 KiB |
| 128 | Local | 1.88 M | 0.109 ms | 252 | 203.6 KiB | 70.7 KiB |
| 256 | Local | 3.63 M | 0.208 ms | 364 | 396.0 KiB | 125.1 KiB |
| 512 | Local | 7.34 M | 0.431 ms | 584 | 874.6 KiB | 271.3 KiB |

Skipping the edge's own segments removed the excess growth on both
controls. The short case still used 575.54 million instructions and
requested 66.4 MiB at 512 steps. Restarting the scan and rebuilding
the path after every edit accounted for the remaining quadratic cost.
The [local scan](design.md#straightening-a-monotone-path) reuses
the space freed by each edit.

Adding a disjoint second edge exposed the index cost again. Each
grid cell now stores one extra word per link to skip a whole run of
segments from the excluded edge. All five guided staircase workloads
met the linear instruction budget from 16 to 512 steps. A dense cell
can still contain many other edges.

### Straightening a zigzag

Alternate rises of four with drops of two along a single guided edge.
This changes one coordinate's direction without adding obstacles.
With Roc 0.1.0 and speed optimization on Apple silicon, the native
instruction count on `4521b94` grew as n^1.95. Both the long-step and
zero-gap controls grew linearly. The full scan after each edit was
still the problem on these paths.

| Steps | Scan | Instructions | Time | Allocations | Requested | Peak live |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 128 | Restart | 53.06 M | 3.45 ms | 5,668 | 4.8 MiB | 73.6 KiB |
| 256 | Restart | 206.55 M | 13.59 ms | 12.3 k | 19.4 MiB | 134.8 KiB |
| 512 | Restart | 825.07 M | 54.98 ms | 26.5 k | 80.6 MiB | 283.0 KiB |
| 128 | Local | 1.92 M | 0.106 ms | 264 | 198.1 KiB | 70.8 KiB |
| 256 | Local | 3.71 M | 0.204 ms | 388 | 384.7 KiB | 125.1 KiB |
| 512 | Local | 7.50 M | 0.424 ms | 631 | 851.8 KiB | 271.4 KiB |

With equal and opposite steps the same change reduced the 512-step
case from 464.79 to 7.42 million instructions and from 30.97 to
0.427 ms. Checking for a short interior leg before validating the
path kept the long-step control at 5.53 million instructions.

With only eight units between steps the forward run can itself
trigger a shortcut. The [local scan](design.md#straightening-a-monotone-path)
preserves the order of edits even when two steps cancel. These
optimized Roc 0.1.0 measurements compare with `3ca1254`. The
zero-gap control held at 4.84 million instructions at 512 steps.

| Steps | Instructions before → after | Time (ms) | Allocations | Requested | Peak live |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 128 | 54.27 → 1.93 M | 3.73 → 0.123 | 5,743 → 266 | 4.8 MiB → 198 KiB | 73.5 → 70.7 KiB |
| 256 | 211.08 → 3.72 M | 14.11 → 0.223 | 12,500 → 393 | 19.6 MiB → 384 KiB | 134.8 → 125.1 KiB |
| 512 | 841.41 → 7.52 M | 56.97 → 0.468 | 27,000 → 640 | 81.4 MiB → 851 KiB | 282.9 → 271.3 KiB |

### Alternating cancellations

Two peaks can take turns losing a pair of opposite steps. Restarting
at the previous split scanned the unchanged space between them after
each edit. The [linked scan](design.md#straightening-a-monotone-path)
keeps the order of a full restart with linear work for a constant-time
clearance test. Use the three `straighten` workloads in
[bench_channel](package/bench_channel.roc) to isolate that work.
The test accepts only complete cancellations. Size counts steps up
one peak. The measurements compare optimized Roc 0.1.0 with `ca7fec7`
on Apple Silicon.

| Peaks | Size | Instructions (M) | Time (µs) | Allocations | Requested (KiB) | Peak live (KiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Two | 128 | 5.01 → 0.224 | 227 → 21.6 | 3 → 2 | 16.1 → 40.1 | 16.1 → 40.1 |
| Two | 256 | 19.82 → 0.385 | 871 → 31.8 | 3 → 2 | 32.1 → 80.1 | 32.1 → 80.1 |
| Two | 512 | 78.64 → 0.771 | 3,500 → 61.3 | 3 → 2 | 64.1 → 160.1 | 64.1 → 160.1 |
| Two distant | 512 | 208.94 → 0.923 | 10,160 → 83.0 | 3 → 2 | 176.1 → 272.1 | 128.1 → 272.1 |
| One | 512 | 0.516 → 0.360 | 27.0 → 32.1 | 4 → 2 | 216.0 → 224.1 | 152.0 → 224.1 |

Links cost memory and the single peak control took longer. Paths
that never split keep the array scan. A native comparison against
full restarts matched every coordinate on 100,000 generated paths
with each of Roc 0.1.0 and nightly `baadc6a`.

### Separating reversed port pairs

Compare [two turns on one track](design.md#when-an-overlap-hides-a-crossing)
with guides six units apart. Each pair reverses port order. The
two outputs must have a crossing, unchanged ports and two bends per
edge. The table compares optimized nightly `baadc6a` with `ca7fec7`
using roc-star 0.10.0 on Apple Silicon. Times are medians of nine
runs per size. The control also varied in elapsed time.

| Guides | Edges | Instructions (M) | Time (ms) | Allocations (thousands) | Requested (MiB) | Peak live (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Together | 512 | 35.48 → 35.27 | 4.72 → 4.86 | 13.7 → 10.7 | 2.8 → 3.6 | 0.73 → 0.97 |
| Together | 1,024 | 71.74 → 71.75 | 11.27 → 10.49 | 27.3 → 21.2 | 5.6 → 6.9 | 1.5 → 1.9 |
| Together | 2,048 | 145.36 → 145.71 | 22.28 → 21.10 | 57.5 → 45.3 | 11.0 → 13.6 | 2.9 → 4.1 |
| Apart | 2,048 | 107.87 → 107.75 | 17.87 → 15.78 | 35.0 | 9.2 | 2.6 |

On 4,096 Routing v1 seeds, each layer order lost eight shared segments
and gained six proper crossings. Each new crossing replaces a shared
segment between the same edges. On 16,384 additional seeds per order,
Sweeps lost 34 shared segments and gained 23 crossings. Crossing
search lost 31 and gained 21. All 2,048 sparse controls matched.
There were no extra bends or repeated crossings. In each order the
final approach on one edge of seed 9271 shortened from 14 to 11.5
units. Reserving extra space before separating the turns left that
short approach in place and retained more overlaps.

### Moving turns beside different walls

Keep the ordered and trapped controls through 65,536 pairs.
The six original sizes through 8,192 sometimes fit n log n after
a jump at 4,096. With the next three doublings, instructions rose
from 33.87 to 248.02 million for ordered pairs and from 49.56 to
406.03 million for trapped pairs. Both met the original linear limit.

Compare [joint ordering](design.md#ordering-several-turns-together)
with `1881bbf` on Routing v1. Each layer order lost 18 crossings
over 4,096 seeds and 46 more over 16,384 additional seeds. The
2,048 sparse controls matched byte for byte. No drawing gained a
crossing or bend. Total route lengths matched within 0.000001 units.
Of the 22 pairs crossing repeatedly under Sweeps, 13 remain.
Under Crossing search the count fell from 23 to 14.

Use Centered elbows on seeds 575, 662, 3445, 3653 and 3751 to test
the [one-turn reference](playground/test_routing.mjs). It tries
integer positions with the drawing's actual obstacle and edge gaps.
Across the first 4,096 drawings no new close parallel pairs appeared.
Fifteen close runs per ordering grew longer, including one at a gap
of 4.67 units that grew from 24 to 42 on 3445.

The [channel suite](package/bench_channel.roc) met all 43 linear
instruction budgets on Apple Silicon with optimized nightly `baadc6a`.
These five-run medians include concurrent builds. Compare instruction
counts before using the timings. The new wall lookup visits a tree
whose height depends on the number of distinct endpoint coordinates.
The measured budgets do not establish a linear worst-case bound.

| Case | Instructions before → after | Time after | Allocations | Requested | Peak live |
| --- | ---: | ---: | ---: | ---: | ---: |
| 8,192 ordered pairs | 56.74 → 34.21 M | 4.09 ms | 19 | 15.8 MiB | 7.8 MiB |
| 8,192 trapped pairs | 158.90 → 50.11 M | 9.22 ms | 40 | 20.4 MiB | 8.5 MiB |
| 8,192 staggered pairs | 111.82 → 126.75 M | 14.13 ms | 8,254 | 32.3 MiB | 13.7 MiB |
| 8,192 tight pairs | 186.84 → 260.06 M | 29.77 ms | ≈16,500 | 64.8 MiB | 20.6 MiB |
| 4,096 reversed turns | 31.06 → 34.37 M | 3.29 ms | 4,178 | 8.6 MiB | 3.0 MiB |
| 4,096 turns beside a wall | 40.74 → 68.55 M | 6.97 ms | 128 | 15.7 MiB | 4.1 MiB |

For the ascending wall control, 4,096, 8,192 and 16,384 spans used
3.15, 6.18 and 12.59 million instructions. The largest run requested
2.9 MiB and peaked at 1.1 MiB with 13 allocations. Descending spans
used 12.67 million instructions at that size. Coincident spans used
3.29 million. The tighter cases pay for a second sweep to recover
the actual neighboring tracks after reordering.

### Ordering turns beside a branch

Use Routing v1 seed 471 to check [joint ordering](design.md#ordering-several-turns-together)
against a nearby box. The three A–B paths need columns at least six
units apart. The first turn needs x ≥ 83 to keep a 14-unit approach.
The last then needs x ≥ 95. The default layer gap of 24 puts C’s
clearance boundary at x = 85. The crossing-free permutation of the
three original columns enters that clearance. At a layer gap of
34 the boundary is at 95. The three turns fit at 83, 89 and 95.

Across 52 even layer gaps from 18 through 120, gaps 34 and 36
lost two crossings each against `99be629`. All other drawings
matched. Grouping by consecutive columns missed independent groups
on different rows. Requiring every nearby track to stay in order
also blocked the exchange beside C. The A–C branch turns away and
only its left approach is close to the group.

Across 4,096 seeds, each layer ordering lost two crossings on
1984, 2460, 2474, 2938, 3649 and 3882. Sweeps went from 353 to
341 crossings and Crossing search from 293 to 281. In a separate
16,384 drawings per ordering, each lost another 48 crossings.
No drawing gained a crossing. Changed drawings retained their
endpoints, bend counts and total path lengths within 0.000001 units.
All kept eight units clear of unrelated nodes. The 2,048 sparse
controls matched byte for byte.

All 40 [channel workloads](package/bench_channel.roc) passed the
linear instruction limit with optimized nightly `baadc6a` on Apple
Silicon. These five-run medians include concurrent builds. In
`joint reversed` every pair of turns starts in the wrong order.

| Turns | Instructions | Time | Allocations | Requested | Peak live |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,024 | 7.44 M | 0.663 ms | 1,076 | 1.8 MiB | 672.1 KiB |
| 2,048 | 15.66 M | 1.42 ms | 2,102 | 3.6 MiB | 1.3 MiB |
| 4,096 | 31.04 M | 2.73 ms | 4,151 | 7.1 MiB | 2.6 MiB |

At 4,096 turns the ordered control used 15.48 million instructions.
The previous router stopped on the first conflicting pair in the
reversed case. It left all crossings in place. For 8,192 isolated
exchanges, building components unconditionally raised instruction
counts from 99.96 to 127.52 million. Skipping the traversal for
disjoint pairs and computing each gap once brought this to
112.77 million, still 12.8% above the original.

For the public API, compare `route guided_triples` with its
zero-sweep control at 24 through 768 edges. The scale harness
showed a timing jump at 384. Instruction counts in roc-star
grew linearly in both runs through 768, reaching 69.67 and
39.68 million respectively. The scale cases check each turn
after timing so the cheaper control must retain its guide order.

### Exchanging turns in tight openings

For two sliding turns, compare the solver with enumeration in 48
integer corridors. Nineteen fit the requested spacing and five can
keep only the previous gap. The remaining 24 cannot exchange turns.
Asking for the full gap everywhere missed those five cases. Using
only the minimum distances reduced a six-unit gap to five on seed
1583 with Crossing search. Solving first with the preferred distances
keeps that gap and matches all 48 reference answers.

On 375 the first turn of A to D moves from 112.5 to 124.5. It clears
both crossings with A to K and keeps the old gap of six. A gap of
twelve with A to K fixed would leave 32 units to C where 38 are
required. Seeds 1202, 2101 and 3688 also lose two crossings each.
Both orderings change only these four drawings compared with
`2be02d8`. All 2,048 sparse controls match byte for byte.

Compare the three native workloads at 8,192 pairs on Apple silicon
with Roc 0.1.0 and speed optimization. All met the linear instruction
budget from 256 through 8,192. Timings include concurrent builds.

| Opening | Instructions | Time | Allocations | Requested | Peak live |
| --- | ---: | ---: | ---: | ---: | ---: |
| Staggered, before | 127.08 M | 10.46 ms | 8,221 | 24.1 MiB | 10.1 MiB |
| Staggered, preferred spacing fits | 102.70 M | 8.80 ms | 8,221 | 24.1 MiB | 10.5 MiB |
| Tight, original spacing fits | 171.07 M | 14.12 ms | 16.4 k | 37.9 MiB | 12.9 MiB |
| Trapped, neither fits | 138.80 M | 17.99 ms | 47 | 35.8 MiB | 12.9 MiB |

Both tight and trapped openings need the second sweep. Trapped
openings leave the original paths in place and avoid rebuilding
the output. Their median time had 12% relative deviation.

### Ordering nested detours

Do the repeated crossings at a shared node come from port order?
Of the 42 pairs on `0936a73` with Sweeps, 29 already had the same
order at the ports and the first transverse legs. Three left different
faces. The other ten pairs turned back to the same side. Each longer
detour ran six units inside its shorter neighbor. Exchanging their
tracks removed 20 crossings in each ordering, leaving 361 with Sweeps
and 301 with Crossing search. The same ten seeds changed in both
runs. The 2,048 sparse controls matched byte for byte.

Compare `nested ordered` and `nested reversed` at six sizes from
256 to 8,192 pairs. Both passed the linear instruction budget.
The earlier solver treated these tracks as fixed and returned
immediately. At 8,192 reversed pairs that took 0.69 ms and left
every crossing in place. Checking the order now takes 4.81 ms for
already ordered pairs. Exchanging all pairs takes 11.79 ms and
132.51 million instructions, with 16,400 allocations, 24.6 MiB
requested and 10.1 MiB peak live.

Preserving a smaller gap also for turns that continue across the
opening left an extra close pair on 939 with Sweeps and 1583 with
Crossing search. It cleared no additional crossings. Only nested
detours exchange the existing coordinates.

### Separating path choice from approach spacing

Compare the playground's second attempt at wider clearance with the
first layout alone. On `80f779e`, 2,326 of the first 4,096 Routing v1
drawings use layered flow with default orthogonal routing. The retry
changed 27 of them. Every change tied on crossings and bends. The
number of final approaches of 12 units or less fell from 1,731 to
1,707. On seed 83 the last short approach disappeared. On seed 1494
two parallel legs came within three units of each other. The retry
accepts an equal score without testing either of these effects.

A small reference experiment used the separation constraints in
[Hegemann and Wolff, Fig. 4](https://arxiv.org/pdf/2309.01671#page=7).
Start with the first layout alone. In each axis, group equal coordinates
and pin ports and box sides as in [RouteApproach](package/RouteApproach.roc).
Compare two lines only when their spans on the other axis overlap or
lie within one requested approach length (14 units here). Include
points at segment ends. Split spare space between competing requests
as in `divide` and limit each move by all its pairs. Update the horizontal
coordinates before computing the vertical constraints.

This left 1,524 short approaches. Against the retry, 190 drawings
improved and 12 regressed. Total length grew by 1,001 units. A separate
check compared every pair of segments on different edges before and
after the moves. Intersections, their endpoint contacts and segment
directions stayed the same. No route entered an unrelated box. The
experiment used quadratic pair enumeration outside the package. A
sweep can omit a pair if the remaining constraints imply its lower
bound. Omitting a pair can change the division of spare space.

### Measuring the nearby span sweep

Hold the playground's final paths fixed on `4ab0564` to isolate
spacing. The all-pairs experiment then reduces short approaches from
1,707 to 1,510 on the same 2,326 drawings. It increases total route
length by 1,001 units on 59 drawings. Pinning lines where a path
doubles back leaves 1,538 short approaches without lengthening paths.
All 12 earlier regressions occurred when dropping the playground's
second path choice at the same time.

The [sweep](design.md#when-a-distant-line-blocks-an-approach) also
leaves 1,538. It improves 167 drawings and worsens none on this
measure. Seventeen drawings have different coordinates from the
length-preserving reference. For example, three parallel lines
at 0, 16 and 17 can request 7, 16 and 10 with a gap of 10.
The last two must stay put. The first can move to 6. Dividing the
space between 0 and 17 directly would cap the move at 3.5, even
though the third line cannot use its share.

Across all 4,096 Routing v1 drawings, 466 changed and short approaches
fell from 2,336 to 2,167. Check each changed path against the original
for fixed endpoints, length within 0.0000001 units, segment directions,
crossings and contacts. Check unrelated boxes separately. All checks
passed on optimized Roc 0.1.0. The 2,048 sparse drawings were unchanged.
Chromium measured 315 short approaches on 143 of the first 512 cards
in both versions of the playground.

On Apple Silicon with Roc `nightly-2026-12-13-baadc6a` and roc-star
0.10.0, all 22 channel and spacing series passed the linear instruction
check over six sizes. These measurements use five samples per size.

| Workload | Instructions (M) | Time (ms) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Separate, 8,192 pairs on `4ab0564` | 20.31 | 1.07 | 5 | 6.9 | 4.4 |
| Separate, always sweep | 96.88 | 7.44 | 37 | 21.1 | 11.9 |
| Separate, check spans first | 22.83 | 1.26 | 5 | 8.1 | 5.0 |
| Remote, 8,192 pairs | 102.89 | 8.62 | 16,423 | 23.5 | 11.9 |
| Dense, 32,768 spans | 8.57 | 0.51 | 10 | 3.0 | 1.5 |
| Staggered, 32,768 spans | 11.28 | 0.85 | 10 | 2.8 | 1.3 |
| Apart, 32,768 spans | 16.56 | 0.93 | 10 | 3.0 | 1.5 |

The separate control still pays for recording the transverse span
of each mark. Moving the walls away forces the sweep and rebuilding
the moved polylines. At 2,048, 4,096 and 8,192 pairs this requests
6.0, 11.8 and 23.5 MiB. The last three series isolate the active set
and neighbor constraints. Even with all spans active, each insertion
emits at most two pairs.

### Measuring different clearances for lanes, walls and ports

Use the same optimized binaries and inputs as above, rebuilding the
driver with [different lower bounds](design.md#when-a-distant-line-blocks-an-approach).
Against `e1a5ca2`, 795 of 4,096 drawings changed. Short approaches
fell from 2,167 to 1,888. There were 218 improved drawings and no
regressions on this measure. The same checks on endpoints, directions,
lengths, contacts, crossings and unrelated nodes passed. All 2,048
sparse drawings matched byte for byte. On the 2,326 layered orthogonal
drawings, the sweep left 1,262 short approaches. A quadratic comparison
using the same three gaps on the previous output left 1,263. The two
methods differed on 34 seeds. Neither guarantees an optimum across
all turns.

On seed 7 the first arrow now gets 13.5 units after its last turn,
up from 8. Removing the playground's second route choice still adds
one short approach on each of seeds 534, 1180, 1302, 1494, 2373 and
3570. The same edges cross on different segments on 83 and 1494.
Keep path selection separate from spacing when comparing results.

An unconditional sweep sorts even when each limiting pair already
occupies adjacent lines. Checking those lines first gave byte-identical
output on both sets of drawings. Compare 8,192 pairs on the same
hardware and nightly as above.

| Workload | Instructions (M) | Time (ms) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Separate on `e1a5ca2` | 22.83 | 1.26 | 5 | 8.1 | 5.0 |
| Separate, always sweep | 107.46 | 7.66 | 16.4k | 23.0 | 11.9 |
| Separate, check adjacent lines | 59.74 | 4.58 | 16.4k | 15.8 | 7.4 |
| Touching, always sweep | 126.09 | 8.67 | 16.4k | 29.0 | 14.7 |
| Touching, check adjacent lines | 73.98 | 5.22 | 16.4k | 21.6 | 11.0 |
| Remote, check adjacent lines | 109.15 | 7.77 | 16.4k | 23.0 | 11.9 |

The separate case now moves both paths on each line by 2.5 units
and rebuilds both polylines. Previously it left them in place.
All 22 series stayed within the linear instruction limit over six
sizes. At 2,048, 4,096 and 8,192 separate pairs the medians were
13.94, 29.12 and 59.74 million instructions, requesting 4.1, 7.9
and 15.8 MiB. Elapsed time grew faster at 0.97, 2.22 and 4.58 ms.
The instruction bound does not guarantee linear wall time.

### Maximizing the smallest lane gap

Compare the [path bounds](design.md#maximizing-the-smallest-lane-gap)
against `ee7e49d`. Pin the ends of a chain with gaps `i, j, k, 6 + e`.
Vary each of the first three from 1 through 6 and the extra space
from 1 through 16. Move the first interior track at least one unit
to the right and keep six at the far end. A gap `g` up to six fits
when `max(i + 1, g) + max(j, g) + max(k, g) <= i + j + k + e`.
The [independent check](package/fuzz_route_quality.roc) solves this
inequality for one, two and three growing gaps. The first placement
missed the optimum on 828 of 3,456 chains by up to two units.
The path bounds reached it within 0.000001 units in all cases,
including their reflections with links in reverse order.

In the optimized native replay, 17 of 4,096 drawings changed.
Parallel pairs closer than three units over at least two units of
overlap fell from 445 to 438. Pairs closer than six fell from 4,364
to 4,348. No drawing gained a pair at either threshold. On seed 261
the gap between edges 3 and 4 grew from four to six. The 1,728 short
approaches, endpoints, lengths, bends and intersecting segment pairs
held steady. All 2,048 sparse drawings matched byte for byte.

Giving nearby corners the same spacing objective as overlapping runs
saved eleven pairs below six units but added one each on seeds 1575
and 3396. On 1575 two vertical runs end 2.4 units apart in height.
Moving them apart horizontally increased the overlap of the horizontal
legs from 0.5 to six. Keeping the order constraint and restricting
the objective to positive overlap avoided both regressions.

Roc 0.1.0 with speed optimization on Apple Silicon passed all 28
linear instruction checks in roc-star 0.10.0 at six sizes. Compare
five samples per size. The limited opening fits two units per gap.
The full opening fits six and skips the optimization. The disjoint
control repeats the limited case every five tracks.

| Tracks | Instructions (M) | Time (ms) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Limited, 32,000 on `ee7e49d` | 28.88 | 3.65 | 7 | 2.9 | 2.0 |
| Limited, 8,000 | 10.11 | 1.24 | 20 | 1.9 | 0.85 |
| Limited, 16,000 | 20.47 | 2.29 | 20 | 3.8 | 1.7 |
| Limited, 32,000 | 40.85 | 4.60 | 20 | 7.6 | 3.4 |
| Full, 32,000 on `ee7e49d` | 28.88 | 3.41 | 7 | 2.9 | 2.0 |
| Full, 32,000 | 19.54 | 2.45 | 7 | 2.9 | 2.4 |
| Disjoint, 32,000 on `ee7e49d` | 24.59 | 3.02 | 7 | 2.8 | 1.9 |
| Disjoint, 32,000 | 35.48 | 3.83 | 20 | 7.2 | 3.0 |

### Keeping room for arrows and lanes

Compare [two spacing requests per track](design.md#moving-a-chain-of-tracks)
with `b19333f` on the same optimized Roc 0.1.0 driver. Count parallel
segments on different edges with at least two units of overlap.
The six-unit count includes pairs below three units.

| Routing v1, 4,096 drawings | Below 3 | Below 6 | Short approaches |
| --- | ---: | ---: | ---: |
| Before | 460 | 4,396 | 1,728 |
| Share space from both initial positions | 446 | 4,378 | 1,728 |
| Reserve room for arrows first | 445 | 4,364 | 1,728 |

Requiring full gaps throughout the chain saved 41 close pairs but
cost five drawings an approach. Keeping separate bounds changed
243 drawings. No drawing gained a short approach or a pair below
three units. Seeds 2981, 3380, 3407 and 3748 each gained one pair
below six units. Extending a segment can increase its overlap with
a parallel segment. Endpoints, bend counts and intersecting segment
pairs held steady. Each route kept its length within 0.0000001 units.
All 2,048 sparse drawings matched byte for byte.

All 25 roc-star channel workloads passed the linear instruction
limit at six sizes with five samples per size on Apple Silicon.
Skip axes without a request or a possible tie and reuse unchanged
polylines. The staircase moves every interior point on one long
polyline. Doubling its length doubled allocator traffic, ruling out
a full copy for every update at these sizes.

| Workload | Instructions (M) | Time (ms) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Staircase, 2,048 steps | 7.66 | 0.45 | 2,068 | 1.3 | 0.82 |
| Staircase, 4,096 steps | 15.24 | 0.88 | 4,117 | 2.4 | 1.6 |
| Staircase, 8,192 steps | 30.39 | 1.76 | 8,215 | 4.9 | 3.3 |
| Touching, 8,192 pairs | 206.98 | 18.40 | 8,241 | 28.0 | 14.3 |
| Separate, 8,192 pairs | 98.31 | 7.81 | 16.4k | 17.2 | 11.1 |
| Remote, 8,192 pairs | 188.48 | 16.77 | 16.4k | 26.7 | 13.3 |
| Open, 32,768 tracks | 29.22 | 3.62 | 7 | 3.0 | 2.0 |
| Pinned, 32,768 tracks | 32.33 | 4.36 | 7 | 3.0 | 2.0 |

Compared with the [previous measurements](#moving-nearby-tracks-together),
the second bound costs 0.5 MiB of peak space on the open chain.
At 8,192 touching pairs, sharing unchanged polylines roughly halved
the number of allocations. The separate control made the same number
of allocations and took 0.90 ms longer.

### Moving nearby tracks together

Compare [track propagation](design.md#moving-a-chain-of-tracks)
against `bf05dbd` using Roc 0.1.0 with speed optimization and
roc-star 0.10.0 on Apple Silicon. In 4,096 Routing v1 drawings, short
approaches fell from 1,888 to 1,728. Of the 528 drawings that changed,
151 improved on this measure and none regressed. The 2,326 layered
orthogonal drawings went from 1,262 to 1,115. No route changed its
endpoints or length beyond 0.0000001 units. Crossing and bend counts
held steady. All 2,048 sparse drawings matched byte for byte.

The playground now uses the first orthogonal layout. With the extra
attempt removed from both builds, even the intersecting segment pairs
stayed the same. Against the previous playground, crossings moved to
different segments on seeds 83 and 1494. Seeds 83, 226, 561, 820,
1077, 1752, 2099 and 4013 gained parallel pairs less than six units
apart over at least two units of overlap. The total fell by two.
Chromium found 259 short approaches across 115 of the first 512
drawings in both builds of the playground. No routes shared a track,
formed a false junction or entered an unrelated node.

Pinning every nearby tie left two drawings with additional short
approaches. Connecting the spans that can move together removed both
regressions. Using the sum of the gaps to decide which spans interact
also left two regressions. The larger individual clearance suffices
when spans are already separated on the transverse axis.

All 24 workloads passed their linear instruction limits across six
sizes. Compare five samples per size on the isolated solver and on
the full spacing pass. The control pins the last track, making the
first request infeasible. Both chains arrive in reverse link order.

| Workload | Instructions (M) | Time (ms) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Open, 8,192 tracks | 7.03 | 0.90 | 8 | 0.69 | 0.38 |
| Open, 16,384 tracks | 14.05 | 1.62 | 8 | 1.4 | 0.75 |
| Open, 32,768 tracks | 28.09 | 3.17 | 8 | 2.8 | 1.5 |
| Pinned, 32,768 tracks | 31.21 | 4.28 | 8 | 2.8 | 1.5 |
| Separate, 8,192 pairs on `bf05dbd` | 68.06 | 5.83 | 16.4k | 15.8 | 7.4 |
| Separate, check goals first | 97.37 | 6.91 | 16.4k | 20.3 | 11.1 |
| Remote, 8,192 pairs on `bf05dbd` | 115.32 | 9.30 | 16.4k | 23.0 | 11.9 |
| Remote, propagate | 188.27 | 17.17 | 16.4k | 29.3 | 13.3 |
| Touching, 8,192 pairs on `bf05dbd` | 82.23 | 6.14 | 16.4k | 21.6 | 11.0 |
| Touching, propagate | 209.73 | 19.24 | 16.4k | 31.1 | 14.3 |

The full pass pays for sorting spans within a row and propagating
limits in both directions. Checking whether goals already fit avoids
the sweep on separate pairs. It cannot skip the sweep when a request
might need to move another track.

### Separating corners that touch

Measure the [ordered chains](design.md#separating-corners-that-meet-at-a-point)
with `route-elbow-corners`. In `apart`, the spans stop short of one
another. In `aligned`, each triple reverses port order in one open
channel, so the channel solver assigns its tracks directly.
Compare optimized native layouts against `4855919` at five sizes from
256 to 4,096 edges. Alternate which binary runs first and take the
median of seven trials after one warmup per binary and size.

| 4,096 edges | Time (ms) | Allocation calls | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Corners | 44.05 → 45.03 | 20,547 → 24,651 | 14.386 → 17.954 | 5.694 → 5.726 |
| Apart | 44.02 → 44.03 | 20,547 → 20,547 | 14.386 → 14.386 | 5.694 → 5.726 |
| Aligned | 50.41 → 50.49 | 32,835 → 32,835 | 16.097 → 16.097 | 6.528 → 6.528 |

Both controls kept identical geometry at every size. The extra
allocation traffic on touching corners includes rebuilding the moved
polylines. At 1,024, 2,048 and 4,096 edges the additional requested
memory was 0.88, 1.77 and 3.57 MiB.

Sorting both axes unconditionally cost 40.68 million instructions on
8,192 separate pairs. Reusing the lane sweep to rule out contact
reduced that to 20.31 million. Touching pairs took 36.02 million.
All 18 series in `bench_channel` passed the roc-star 0.10.0 linear
instruction check on Apple Silicon with Roc `nightly-2026-12-13-baadc6a`.
This check isolates channel ordering and spacing. It does not bound
the cost of finding paths around obstacles.

Native replay with Roc 0.1.0 changed one of 4,096 Routing v1 drawings
and none of 2,048 sparse drawings. In seed 416, moving one span from
y = 77.5 to y = 80 removed a false junction and kept the eight-unit
box clearance, one crossing, 20 bends and total length of 1,596.25.
Chromium found no false junctions in the first 512 cards of either
playground build. The 332 short approaches in those cards remain.

### Ordering a single open channel

Compare joint placement with the general lane pass on `7606ea6`.
On Apple Silicon with Roc `nightly-2026-12-13-baadc6a` and roc-star
0.10.0, all three optimized series passed the linear instruction
check from 16 through 1,024 edges. Each size had five samples.
The separate control has no overlapping middle spans.

| 1,024 edges | Instructions (M) | Time (ms) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Nested | 45.90 → 31.93 | 3.41 → 2.30 | 18,600 → 8,368 | 6.2 → 5.4 | 2.3 → 2.3 |
| Shifted | 50.26 → 31.25 | 3.66 → 2.20 | 18,600 → 8,368 | 8.7 → 5.4 | 4.3 → 2.3 |
| Separate | 33.60 → 32.74 | 2.34 → 2.43 | 7,332 → 8,357 | 4.3 → 4.0 | 1.5 → 1.4 |

The shifted spans cost 9.64, 15.52 and 31.25 million instructions at
256, 512 and 1,024 edges. The benefit comes from placing interacting
turns together. On separate spans the ordering work adds allocations
and the largest control took 0.09 ms longer. Check crossings against
port order and test shared segments separately. Route coordinates can
change even when the bend count and total length stay fixed.

Run `roc test package/fuzz_route_quality.roc --opt=dev` to distinguish
[a blocked order from an impossible assignment](design.md#what-a-blocked-order-tells-us).
The test ranks port rows on both faces together and checks all 278
arrangements of three two-bend paths with distinct ports on each face.
Sixteen need extra bends. A native enumeration of 4,952,503 arrangements
with two through six turns checked every pair independently. Of these,
4,483,874 admitted two bends per turn. The other 468,629 used
[doglegs](design.md#breaking-a-cycle-with-one-extra-track). To check
[spacing](design.md#spacing-ordered-turns), the test builds every
pairwise constraint from the final spans and finds the longest chain.
This quadratic check runs only on small test inputs.

A replay of 2,048 sparse two-layer drawings checked all 10,688 paths
against their original ports. Splitting turns on `ccc7e41` removed the
last 77 shared segment pairs. Visible crossings rose from 1,018 to 1,088,
exactly one per inverted pair. Each of the 71 exchanged pairs added two
bends without increasing path length.

Reusing tracks changed 240 sparse drawings relative to `ccc7e41`.
The smallest gap between turns whose spans meet increased in 234
drawings and stayed the same in the rest. Parallel pairs less than
three units apart for at least two units fell from 603 to 441.
Sixty-five drawings had fewer close pairs and 19 had more. For
example, drawing 904 gained two close pairs even though its smallest
gap doubled from 1.33 to 2.67 units. Approaches of at most 12 units
rose from 1,879 to 1,885. Ports, crossings, bends and total length
stayed fixed. All 4,096 default Routing v1 drawings matched byte
for byte.

Three sparse drawings needed interleaved directions to gain space.
In drawings 584, 901 and 1718 the smallest gaps grew from 1.14 to
1.33, 2.4 to 4 and 1.33 to 2 units respectively. Placing turns at
their earliest feasible positions left 444 close pairs across the
corpus, including two new ones in drawing 584. Centering each turn
between its earliest and latest positions avoided both new pairs.

The [channel workloads](package/bench_channel.roc) measure ordering and
placement after fixing the ports. On Apple Silicon with Roc nightly
`2026-12-13-baadc6a`, all thirteen series passed the linear instruction
check from 384 to 12,288 turns. The measured range can hide a logarithmic
factor in the [dependency search](design.md#finding-the-required-order).

| Largest input | Time | Instructions (M) | Allocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Separate triples | 1.64 ms | 28.82 | 36,900 | 3.9 | 1.9 |
| Triples joined by one enclosing span | 1.68 ms | 26.43 | 12,300 | 5.2 | 2.4 |
| Dense control with no blocked pair | 591 µs | 9.89 | 12,300 | 2.6 | 1.5 |
| Exchanged pairs | 1.10 ms | 18.86 | 18,400 | 3.3 | 2.0 |
| Chain of touching spans | 890 µs | 14.01 | 12,300 | 3.6 | 2.0 |
| Interleaved spans | 2.46 ms | 33.48 | 12,300 | 5.1 | 2.4 |
| Cycle through all turns | 1.18 ms | 19.28 | 12,300 | 4.4 | 2.4 |
| Joined exchanges | 1.13 ms | 17.81 | 12,300 | 4.2 | 2.9 |
| Mirrored exchanges | 1.28 ms | 19.71 | 12,300 | 4.5 | 2.9 |
| Enclosed disjoint spans | 945 µs | 14.81 | 12,300 | 2.7 | 2.0 |
| Enclosed pairs with mixed directions | 1.60 ms | 23.81 | 12,300 | 4.5 | 2.3 |
| Blocked by every inner turn | 1.43 ms | 24.29 | 12,300 | 5.8 | 2.4 |
| Offset control for the blocked turn | 906 µs | 14.78 | 12,300 | 2.6 | 1.8 |

In `channel connected`, each direction has only disjoint or nested
spans. Following the shared rows directly avoids the range index.
On `a63a9ea` the largest input took 2.27 ms and 33.92 million
instructions with 12,300 allocations, 7.1 MiB requested and 2.5 MiB
peak. Separate triples took 2.18 ms and 61,500 allocations. Reusing
an edge index across those components saves allocations at the cost
of 0.1 MiB of peak memory. A native comparison against `a63a9ea`
reproduced all 4,952,503 small arrangements and all 6,144 replayed
drawings.

In `channel blocked`, one turn requires all `n - 3` inner turns.
On `5232ba0` each query began with the same range. At most two
tree nodes per level can supply a predecessor, so the first `h`
levels can cover at most `2 * (2^h - 1)` starts. Each successful
query removed a different turn. At least half the queries therefore
visited a logarithmic number of levels. In `channel offset`, moving
one port half a unit off its shared row lets the merge finish.
Both inputs have the same port order, crossing count and bend count.

Recording each alternating pair during the sweep makes the blocked
case linear. The same turn requires all but three turns and the list
fits the budget of one pair per turn on average. At 12,288 turns,
time fell from 2.35 to 1.43 ms and instructions from 31.54 to 24.29
million. Requests rose from 4.9 to 5.8 MiB. The offset control took
906 µs. The cycle case has at most one such prerequisite per turn.
Skipping the sort in this case reduced time from 1.35 to 1.18 ms.

The interleaved case has quadratically many pairs. The sweep stops
on the first pair over budget and builds the range index. At 12,288
turns this raised time from 2.39 to 2.46 ms, instructions from 31.99
to 33.48 million and requests from 4.9 to 5.1 MiB. All three cases
retained 12,300 allocations and 2.4 MiB peak.

For the public call, compare the baseline and candidate at 500,
1,000, 2,000, 4,000 and 8,000 edges. The table gives the median of
three samples after one warmup at 8,000 edges. All 200 runs reproduced
the same geometry for each input. Check the fixed ports, crossings and
bends after timing.

| Elbow fixture | Time on `a63a9ea` | Time | Allocations | Reallocations | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `aligned` | 111.43 ms | 102.93 ms | 64,065 | 16,132 | 31.33 | 13.08 |
| `linked_triples` | 86.40 ms | 85.62 ms | 48,075 | 16,132 | 30.88 | 13.39 |
| `blocked` | 88.47 ms | 88.46 ms | 48,097 | 16,164 | 44.44 | 18.81 |
| `offset` | 87.83 ms | 87.60 ms | 48,078 | 16,148 | 42.40 | 18.44 |
| `separate` | 85.87 ms | 85.37 ms | 48,067 | 16,132 | 30.33 | 12.84 |

On `aligned`, allocations fell from 77,394 and requests from 32.57 MiB.
Peak memory rose from 13.02 MiB. On `linked_triples`, requests fell
from 32.10 MiB and peak memory from 13.75 MiB, with little change in
elapsed time. For `blocked`, the public call still took about 88 ms
and requested 0.39 MiB more than the baseline.

In `channel mixed`, 12,288 inner turns and one enclosing turn need
only two gaps. The fixed order now fits the requested six units
instead of dividing 64 units among 12,288 gaps. On `ece48ca` the
same input took 921 µs, 14.93 million instructions, 12,300 allocations,
2.6 MiB requested and 1.8 MiB peak. The dense control bypasses
compaction and took 565 µs before the change.

The public `route-elbow-mixed` fixture alternates ties between high
and low rows. After timing, check every port, the crossing count and
the requested gap within each pair. Rotating the input gave identical
allocation counters and took 85.18 ms at 8,000 edges. The separate
control took 85.85 ms at that size. Times are medians of three
optimized runs after one warmup.

| Mixed edges | Time | Allocations | Reallocations | Requested (MiB) | Peak (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 4.20 ms | 3,088 | 1,086 | 2.05 | 0.75 |
| 1,000 | 9.59 ms | 6,088 | 2,100 | 4.29 | 1.62 |
| 2,000 | 20.41 ms | 12,088 | 4,111 | 8.38 | 3.26 |
| 4,000 | 41.98 ms | 24,088 | 8,123 | 16.64 | 6.67 |
| 8,000 | 85.04 ms | 48,088 | 16,134 | 32.87 | 13.54 |

On `ccc7e41`, joined and mirrored exchanges took 1.42 and 1.52 ms.
Enclosed disjoint spans took 866 µs with 2.3 MiB requested and
1.5 MiB peak. A chain of touching spans still needs a separate track
per turn. The sweep added 1.2 MiB of requests on that control.
An isolated exchanged pair always needs exactly three tracks.
Recognizing this directly saves a sweep per pair and reduces allocations
from 24,600 to 18,400 at the largest size.

Mutual predecessors prove a cycle immediately. Building the range
index for exchanged pairs instead cost 48.84 million instructions
and 6.4 MiB of requests. The dense control shows the extra cost of
checking port rows. It took 539 µs and 8.54 million instructions on
`2ed91ca` with the same allocation totals.

For the full public call, compare `route-elbow-exchange` and its rotated
case with `route-elbow-separate`. All ten elbow series repeated their
geometry and allocation counters at five sizes over 200 native runs.
The separate control initially took 96.60 ms at 8,000 edges while other
work was running. The table uses an isolated repeat of the three series,
with one warmup and the median of three optimized runs at each size.

| Exchanged edges | Time on `2ed91ca` | Time with doglegs | Allocations | Reallocations | Requested (MiB) | Peak (MiB) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 500 | 8.13 ms | 4.82 ms | 3,318 | 1,084 | 1.94 | 0.74 |
| 1,000 | 17.14 ms | 9.81 ms | 6,568 | 2,098 | 4.04 | 1.57 |
| 2,000 | 36.13 ms | 20.70 ms | 13,068 | 4,109 | 7.89 | 3.16 |
| 4,000 | 73.75 ms | 42.40 ms | 26,068 | 8,121 | 15.66 | 6.47 |
| 8,000 | 148.53 ms | 86.26 ms | 52,068 | 16,132 | 30.91 | 13.14 |

At 8,000 edges the general router previously needed 64,087 allocations,
32,159 reallocations, 46.37 MiB requested and 19.23 MiB peak. Rotating
the drawing gave the same allocation counters and reduced time from
151.40 to 86.78 ms. The separate control retained its geometry and
allocation counts, taking 85.45 ms against 85.75 ms.

### Obstacle and lane indices

Compare the six `route elbow` workloads through 8,000 edges. They
interleave source and destination IDs in two rows or columns. Grouping
the obstacles in input order can make almost every pair of bounds span
the channel. Storing the visibility tree in spatial order leaves the
original IDs available for exclusions and the grid order for ties.
At 8,000 nested spans, the public call fell from 2.78 billion to
424 million instructions and 183 to 32 ms. Calls fell from 160,200
to 144,200. Requests rose from 48.4 to 48.6 MiB and peak from 18.4
to 18.5 MiB. Disjoint spans fell from 282 to 275 million instructions.

On the rotated, shifted case, removing the final lane pass left
239 million instructions. A blocked reflection can leave a connector
in place. Skip the occupancy query in that case and stop other queries
at the first shared span. At 8,000 edges this cut 3.98 billion to
321 million instructions and 631 to 27 ms. Both versions made 104,200
calls, requested 45.6 MiB and peaked at 18.5 MiB. All 48 native
comparisons matched. Trying a midpoint on both axes brings the rotated
case to 471 million instructions, 37 ms, 144,200 calls, 64 MiB requested
and a 33.9 MiB peak. The two orientations now have almost identical
costs.

For 2,000 coincident elbows in the lane pass alone, switching from
crowded grid cells to a hierarchy and counting crossings in groups
cut 7.91 billion to 50.69 million instructions and 452 to 4.56 ms.
Calls rose from 10,200 to 10,300, requests from 6.7 to 17 MiB and
peak memory from 3.1 to 7.7 MiB. The comparison covered 66 bundles
with identical or staggered ends and integer or fractional gaps.

Check for overlapping runs as well as crossings. Only interior vertices
have two segments to compare when checking for repeated axes. Including
the final point prevented lane separation on vertical approaches.
Skip the visibility check when every lane coordinate stays put. At 120
edges, `route parallel_tracks` fell from 3.18 to 2.18 million instructions,
230 to 169 µs, 1,210 to 603 allocations and 400 to 365 KiB requested.
Peak memory rose from 115 to 135 KiB. At 30, 60 and 120 edges the parallel,
disjoint and loop controls passed the linear instruction check.

Moving a two-bend route in source order can increase crossings. At
125 nodes, separating lanes unconditionally produced 6,821 crossings,
above the dense fixture's limit of 6,767. Check the proposed track
against the current segment index. If occupied or worse, try the same
offset on the other side. Update the index after each accepted move.
All seven dense sizes through 2,000 nodes meet their original limits.

When the unordered endpoint pairs are strictly increasing or decreasing,
every pair is unique. On the 64,000-node path, skipping the parallel
edge index cut instructions from 8.85 to 7.47 million, time from 568
to 393 µs and calls from five to one. Requests fell from 4.9 to 2.4 MiB
and peak memory from 3.4 to 2.4 MiB. A star fell from 677 to 388 µs.
The late duplicate and parallel controls stayed at 8.85 and 36.83
million instructions. All 25,000 generated drawings matched by bits.

Use `route validation plain` as a control for the cost of checking a
fan. At 2,000 edges the control took 7 µs without allocating. With one
clear waypoint per edge, building the obstacles for every rule cost
22.34 ms and 310 million instructions at `7ab59d8`. Reusing one index
cut that to 548 µs and 8.10 million instructions. Calls fell from
28,000 to 11 and requests from 393 MiB to 311 KiB. Peak memory rose
from 116 to 162 KiB. A table of shared ends cut the disjoint pairs case
from 89.94 million instructions to 920 thousand. All eight validation
cases passed through 16,000 edges. Malformed parent chains require a
bounded walk so invalid groups can still report independent problems.

The `route depth_roots` and `route depth_sparse` cases keep the grid
small around the groups. Only the second nests the groups. Removing
the distant node makes each group cover most of the grid. With 1,024
nested groups, even the case without an edge took 100 million
instructions at `e90830c`. The router now switches to a hierarchy of
bounds if cell entries would exceed eight times the box count. It
uses subtree intervals to check membership and walks only the group
boundaries an edge crosses. With one edge inside the innermost group,
instructions fell from 204 million to 1.34 million and time from
11.29 ms to 95 µs. Calls fell from 3,165 to 1,096, requests from
12.2 MiB to 227 KiB and peak memory from 8 MiB to 120 KiB. All five
cases passed through 8,192 groups.

When both edge and group counts grow, reporting crossings can cost
more than routing. At 1,024 edges and 1,024 distant groups, skipping
the report in a control run cut 454 million instructions to 22 million.
For nested groups the same control still needed 402 million. The
router was checking obstacles that contained every endpoint.

For each range of groups, a route can skip all outlines if its bounds
miss the range or stay strictly inside every group. Keep groups that
touch the route and report crossings in input order. In a crowded
grid, check nodes separately and skip a range of groups when an
endpoint lies inside their common padded interior.
A portal leg uses its own endpoints. Searches retain the full index.
The following native comparisons use 1,024 independent edges
and the same number of groups. The control has no groups.

| Groups | Instructions (millions) | Time (ms) | Calls | Requested MiB | Peak MiB |
|---|---:|---:|---:|---:|---:|
| None | 20.27 → 20.99 | 1.62 → 1.79 | 5,267 → 5,267 | 2.5 → 2.6 | 0.80 → 0.88 |
| Nested | 849.86 → 28.96 | 48.20 → 2.79 | 1.05 million → 5,291 | 26.8 → 3.2 | 0.91 → 1.1 |
| Distant | 454.40 → 23.22 | 22.53 → 2.24 | 1.05 million → 5,284 | 26.7 → 3.0 | 0.95 → 1.0 |
| One boundary per edge | 885.62 → 48.61 | 44.55 → 4.41 | 2.13 million → 35,000 | 53.0 → 5.4 | 1.2 → 1.3 |

One unrelated node used to defeat the shared interior check for
every edge. At 1,024 rows the new range check reduced 405 million
instructions to 30 million and 27.11 ms to 2.82 ms against `e4b387c`.
Calls rose from 5,283 to 5,289, requests from 2.9 to 3.1 MiB and peak
memory from 967 KiB to 1.1 MiB. Adding a distant group instead took
3.15 ms, down from 27.21 ms. With no groups, instructions rose from
20.99 to 21.26 million.

Waypoint validation checks membership separately. If a range forms
a single chain and the edge belongs to its deepest group, no ancestor
in the range can block the waypoint. For 1,024 waypoints inside
nested groups, instructions fell from 110 to 14 million and time from
8.52 to 1.27 ms. Calls rose from 18 to 27, requests from 571 to 847 KiB
and peak memory from 249 to 309 KiB. The ungrouped control rose from
6.06 to 6.39 million instructions.

At 16,000 edges, limiting the long axis to 1,024 cells crowded
unrelated rows together. Using spare cells along that axis reduced
the single-boundary case from 1.13 billion instructions to 764 million.
Peak memory rose from 18.1 to 20.2 MiB. Searches still visit boxes
in the original grid order to preserve tie breaks.

An edge leaving a group on the side away from its target needs a
detour. Each leg must stay within every group containing both ends.
When wide groups crowd the grid, search node boxes and group outlines
separately. Restore the original cell and box order before selecting
coordinates. A dense query still uses a full scan.

At 500, 1,000 and 2,000 edges with distant groups, instructions fell
from 330 million, 836 million and 3.30 billion at `1de4ea6` to 183,
366 and 732 million. At 2,000 edges, time fell from 294 to 41 ms and
requests from 2,565 to 140 MiB. Calls rose from 676,387 to 688,387.
Peak memory stayed at 6.97 MiB. With automatic exits, instructions
rose from 132.88 to 133.01 million with unchanged allocation counts
and sizes. All 10,000 drawings and 300,000 spatial queries matched.

Moving each group farther from its member admits more rows into the
search window. For a centered obstacle, two bends and twice the distance
to its nearer side give a lower bound on the detour. Skip the grid when
a direct detour attains this bound and preserves the search tie, budget
and rounding. All 50,000 individual detours and 16 complete layouts
matched the earlier search bit for bit.

Check the obstacle cells before building a list of nearby obstacles and
shared tracks. Count duplicate entries against the expansion budget.
A prior track touching the detour rectangle sends the leg back to the
ordinary search. Of 70,000 scenes, 51,395 used the shortcut. Each path
matched the full grid search bit for bit. All 56 complete layouts matched.

At 16,000 rows compare with `13a532a`. The span case starts 100 units
farther from the group than the second case. The fixed offset often
needs the full search because the cost crosses a power of two.
Times are in milliseconds and memory in MiB.

| Group offset | Instructions (billions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Widening span | 4.18 → 2.33 | 331 → 252 | 1,724,824 → 834,089 | 901 → 369 | 53.40 |
| Widening from zero | 4.14 → 2.28 | 327 → 258 | 1,702,366 → 814,650 | 888 → 360 | 53.41 |
| Fixed at 1,000 | 8.33 → 8.41 | 524 → 568 | 5,560,049 → 5,310,910 | 1,603 → 1,564 | 51.92 |

All three passed the linear instruction limit from 500 to 16,000 rows.
The second fit lay between linear and n log n. Padding stops growing
at 1,024 units. Above that threshold, 12,000, 20,000 and 28,000 rows
took 1.85, 3.04 and 3.89 billion instructions. Removing padding can
change which path the router chooses.

For crossing reports, sorting outlines by center can interleave
unrelated groups. Keep nested runs or a well-separated row or column
order when available. Otherwise, rank the four rectangle boundaries
separately and interleave the bits of their ranks. Groups with the same
center but different extents can then occupy separate ranges. A search
can still visit every outline if all ranges intersect the route.

With 2,048 groups and 2,048 edges, compare against `12dee33`. The
ordered control uses the same boxes as the alternating case. Peak
memory stayed at 2.30 MiB.

| Group arrangement | Instructions (millions) | Time (ms) | Calls | Requested MiB |
|---|---:|---:|---:|---:|
| Alternating sides | 1,561.44 → 49.71 | 130.27 → 5.36 | 10,421 → 10,432 | 6.05 → 6.24 |
| Concentric | 3,267.20 → 49.44 | 205.29 → 5.46 | 2,130,101 → 10,432 | 148.11 → 6.24 |
| Ordered | 48.75 → 49.24 | 5.39 → 5.53 | 10,421 → 10,432 | 6.05 → 6.28 |

Native comparisons matched 10,000 layouts. On 100,000 additional
scenes, crossing lists and three visibility queries per scene
matched independent scans.

Compare `lane ranks lines` with `lane ranks pairs`. Sort coordinates
once and then separate horizontal from vertical segments in source
order on ties. The two separate sorts at `525624e` crossed the threshold
for numeric buckets at different sizes. On 16,384 distinct lines, one
sort reduced 3.47 million instructions to 2.84 million and 251 µs to
204 µs. Calls fell from ten to four and requests from 768 to 512 KiB.
Peak memory stayed at 384 KiB. On pairs the cost fell from 3.75 to 3.40
million instructions. The forward and reverse single-line controls used
4% more instructions and the mixed control used 2% more. All three
requested 256 KiB less.

[Interval partitioning](design.md#separating-segments-on-one-line)
keeps overlapping turns on separate tracks even when neighboring
segments span different intervals. Compare the lane proposal with
`06a8cbd` at 16,384 segments using optimized nightly `baadc6a`. All
seven workloads passed the linear growth check at six sizes from
512 to 16,384. The ordered cases with overlaps now store one track
index per segment. Shuffled endpoints need fewer temporary lists.
These workloads measure proposals before obstacle checks.

| Spans | Million instructions | Time (µs) | Calls | Requested (KiB) | Peak (KiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Touching | 4.94 → 1.86 | 377 → 135 | 3 | 512 | 512 |
| Forward | 7.21 → 8.37 | 536 → 841 | 3 → 4 | 512 → 640 | 512 |
| Reverse | 7.23 → 8.52 | 536 → 852 | 3 → 4 | 512 → 640 | 512 |
| Separate lines | 2.88 → 2.93 | 200 → 201 | 4 | 512 | 384 |
| Pairs | 3.28 → 3.83 | 229 → 325 | 3 | 512 | 512 |
| Common overlap | 2.71 → 2.97 | 188 → 234 | 3 | 512 | 512 |

Shuffled spans used 12.69 million instructions, down from 14.59
million. Time rose from 929 µs to 1.14 ms. Calls fell from 12 to 10,
requests from 1.8 to 1.4 MiB and peak memory from 1 MiB to 768 KiB.

Compare the four `search` workloads to isolate the cost of building the
routing grid. The path stays fixed. A box or a previous segment can cross
every grid line even when the boxes are disjoint. Storing a separate
entry for each crossing made construction quadratic. Adjacent lines now
share candidate lists when the sum of the spans is large. A final check
at the actual coordinate excludes candidates on the wrong line.

At 2,000 boxes against `e38e600`, the path search took the following
resources. Requested and peak memory use MiB. The zero-budget control
does no expansion. The measurements include the shared queue and the
single stable sort per axis in `92ce1f3`.

| Search | Instructions (millions) | Time (ms) | Allocation calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Staggered, reference | 4.99 | 0.43 | 165 | 1.5 | 0.43 |
| Staggered | 3.51 | 0.32 | 86 | 1.1 | 0.41 |
| Nested, reference | 184.27 | 10.06 | 167 | 32.1 | 30.9 |
| Nested | 5.63 | 0.44 | 87 | 1.3 | 0.62 |
| Long tracks, reference | 631.12 | 97.04 | 184 | 124.0 | 122.5 |
| Long tracks | 8.17 | 0.70 | 107 | 1.9 | 0.87 |
| Zero budget, reference | 4.80 | 0.43 | 94 | 1.5 | 0.43 |
| Zero budget | 3.36 | 0.32 | 37 | 1.0 | 0.41 |

The limit applies to storage for crossing lists. A search can still
expand many states or visit many candidates. The paths matched bit for
bit in 50,000 native comparisons, including signed zeros and limited
expansion budgets.

Use `coordinates cluster` to check the fallback when one outlier puts
almost every coordinate into the same bucket. Insertion stops after
four moves per item on average. Stable passes over the differing bytes
then finish the ordering. Using byte passes on every input raised the
cost of 8,000 random coordinates from 189 to 211 µs. Trying buckets
first brought that to 82 µs, 985 thousand instructions and two
allocations. Requested memory fell from 250 to 125 KiB and peak memory
from 188 to 125 KiB. The sorted control took 13 µs.

Compare `route dag` with `route dag without refinement`. The extra
sweep at 8,000 and 16,000 nodes repeated searches even when no other
route had changed nearby. A search that keeps the same path depends
on the cells in every window it tried. If it rejected another path,
the scores also depend on both paths, including the parts outside
those windows. Recheck accepted detours because the next search may
have a different limit.

At 16,000 nodes, detour reuse cut routing from 2.25 to 1.60 billion
instructions and from 240 to 185 ms between `e5ac5ad` and `bb38c3f`.
Allocation calls fell from 612,400 to 425,700 and requests from 271 to
182 MiB. Peak memory stayed at 18.3 MiB. With refinement off, the control
took 873 and 870 million instructions. At `ba38587`, routing and layout
passed the linear limit through 16,000 nodes with fitted instruction
exponents of 1.06. A passing fit over these sizes can still be
consistent with n log n growth.

The wide layout routes many long legs. Bounding boxes let the router skip
empty ranges, and shared-length scores can combine whole subtrees when
the sum is exact. The grid control exposed a cost when short legs arrived
in diagonal order. Short routes use spatial cells to keep nearby edges
together. For a tall or wide drawing, strips can keep nearby connections
together along one axis. Shared endpoint segments need one contact check
across the candidate routes. When shared paths are free, testing closed
bounds visited every segment that touched the port. Strict overlap
tests skip these contacts. The index groups legs by direction and
turn location so that one bundle need not visit every other leg.

At 2,000 shared-port edges with zero penalty, the index cut instructions
from 1.78 billion to 91 million and time from 313 to 12 ms against
`6877bb6`. Both runs made 33,400 allocation calls, requested 18.8 MiB
and peaked at 4.5 MiB. The default case fell from 161 to 115 million
instructions. Without refinement the change was 71 to 62 million.
Overlapping bounding boxes can still require many comparisons.

For direct paths, refinement now checks which cells have changed
since it compared the candidates. A move marks both the old and new
cells. A detour may leave the rectangle between its endpoints.
Track its search windows as well. At 2,000 dense nodes against `4ffb324`, the
cost fell from 2.92 to 2.27 billion instructions and from 422 to 309 ms.
Calls fell from 807,089 to 629,808 and requested memory from 110.0 to
97.3 MiB. The cell index raised peak memory from 19.83 to 20.62 MiB.
Disabling refinement changed the instruction count by less than 1%.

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

### Guides and waypoints

For each leg between stops, both elbows fit in the rectangle between
its ends. A search can go farther. Keep the union of all the rectangles
and search windows. If a guide fails and the router tries a different
path, repeat the choice on the next pass. When both elbows are clear,
count contacts on the four sides together and add penalties in path
order. Aligned endpoints can still produce a zero-length leg that
touches another track.

At 250, 500 and 1,000 dense nodes, guided routing fell from 505 million,
1.03 billion and 2.11 billion instructions to 339 million, 685 million
and 1.41 billion. At 1,000 nodes time fell from 234 to 162 ms, calls
from 821,500 to 337,000 and requests from 114 to 77 MiB. Peak memory
stayed at 10.2 MiB. Disabling improvement passes reduced the saving to
61 million instructions. Without guides, the control stayed near 1.20
billion. The choices matched the previous router on 25,000 inputs.

For a single long path, compare alternating steps with a straight
row. Check nonadjacent legs for proper crossings and shared lengths.
If horizontal and vertical legs alternate and the path never turns
back along one axis, no two legs can cross. Otherwise use the same
sweep as the crossing metric and check each line for overlapping
intervals. A guide can be dropped after a crossing. Mandatory stops
must remain, even if the route visits the same point several times.
When many collinear points need checking, sort stops and route points
together to mark all the visits.

| Stops on one edge | 500 | 1,000 | 2,000 |
|---|---:|---:|---:|
| Alternating guides, pairwise checks (million instructions) | 54.74 | 209.66 | 819.64 |
| Alternating guides, monotone check | 4.50 | 9.01 | 17.76 |
| Collinear waypoints, repeated lookup | 3.08 | 7.93 | 22.86 |
| Collinear waypoints, indexed lookup | 2.45 | 4.98 | 10.00 |

At 2,000 alternating guides, time fell from 61.03 to 1.35 ms with
299 calls, 4.2 MiB requested and 596 KiB peak on both runs. Collinear
guides stayed at 4.83 million instructions. At 2,000 collinear
waypoints, time fell from 2.02 ms to 693 µs and calls from 263 to
257. Requests rose from 2.1 to 2.5 MiB and peak memory from 325 to
440 KiB. Alternating waypoints stayed near 10.4 million instructions.
The sweep and point lookup matched direct checks on 100,000 walks.

### Dense routing without guides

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

In `route-loop-blocked`, the first turn would land inside the next
node's clearance box. Testing the approach before choosing a lane cut
instructions from 69.93 to 33.03 million at 1,000 loops against
`d9f319e`. Time fell from 4.65 to 3.10 ms, allocation calls from 77,200
to 10,200 and requested memory from 9.1 to 4.0 MiB. Peak memory stayed
at 1.1 MiB. Moving the neighbor away in `route-loop-clear` showed the
cost of the check. Instructions rose from 32.50 to 33.21 million with
the same allocation counts.

A route that follows a guide can lose clearance when the router
removes a bend. Check both terminal segments after a lane move or a
simplification. Against `7aa9bee`, 256 blocked paths fell from 19.02
to 17.12 million instructions, from 1.85 to 1.27 ms and from 8,704 to
8,192 allocation calls. Requested memory stayed at 2.2 MiB and peak
memory at 411 KiB. Moving the obstacle away raised instructions from
19.73 to 19.87 million with unchanged allocation counts. The unguided
control uses the same boxes and ports.

Use the [routing quality tests](package/fuzz_route_quality.roc)
to check the drawing itself. Run the fixed regressions first, then vary
the gaps, port order and obstacles with coverage instrumentation.
One of the 22 scenes sends two edges into the same box. With facing
ports and an obstacle gap of half the distance between layers, check
that both routes turn midway across the gap. Each needs two bends,
no crossings and equal straight runs at the start and end. Test all
four flow directions. Short final runs can leave too little space
for an arrowhead even when the bend and crossing counts agree.

Another scene uses a guide that crosses an earlier leg.
Move the turn past the corner to check a clear path. In both cases,
replacing guides with waypoints must preserve every stop. The loop
scenes include opposite ports with a nearby node. Check the straight
runs leaving and returning to the ports as well as the detour between
the first and last turns. Other scenes
include a single detour and a zigzag past four walls. For two to four
separated walls, an independent calculation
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

## Compound layout

Project edges through a table of direct children. Visit the tree in
edge order and scatter positions back to the original node indices.
A single root and distinct edge destinations can still leave a
disconnected cycle. Check that the walk reaches every child.

For each orthogonal edge, walk from its two owners to their common
ancestor to count boundary crossings. Use bounding boxes to skip
groups that cannot enclose a node or another group. When groups
overlap, keep the last enclosing group in preorder. Index straight
attachments by edge and endpoint.

Compare with `4552804` at 1,000 nodes. The one-edge control separates
containment work from the cost of routing many edges. All 1,664 native
comparisons produced identical complete results.

| Shape | Instructions (millions) | Time (ms) | Calls (thousands) | Requested (MiB) | Peak (MiB) |
|---|---:|---:|---:|---:|---:|
| Star | 121.06 → 12.40 | 6.71 → 1.05 | 20.3 → 10.4 | 69.0 → 4.4 | 0.66 |
| Chain | 132.41 → 13.41 | 7.66 → 0.95 | 34.2 → 18.3 | 83.3 → 2.9 | 15.5 → 0.42 |
| One edge between groups | 58.15 → 28.97 | 3.72 → 2.17 | 48.5 → 38.6 | 4.3 → 5.9 | 1.2 |
| Automatic boundary crossings | 679.02 → 599.23 | 41.99 → 44.90 | 486.8 → 476.9 | 112.4 → 83.5 | 4.4 |
| Explicit boundary crossings | 215.22 → 98.28 | 15.70 → 11.86 | 81.3 → 71.3 | 41.8 → 13.0 | 2.0 |

At 4,000 nodes, reversed attachment rules for straight edges fell
from 245.58 to 55.44 million instructions and 17.52 to 3.68 ms.
Requests rose from 3.5 to 3.7 MiB. Peak memory held at 1.4 MiB.
Without attachments the same row rose from 14.62 to 15.64 million
instructions. These cases vary width. Overlapping bounds can still
force a search through every group.

### Group depth and boundary crossings

Check each group once on entry and once after its children. Compute
sizes from the leaves up and place children from the root down.
A path shares its offsets with its descendants. Combine shifts when
the sum is exact, or skip repeated shifts while preserving the result
of each rounded addition. Irregular fractional offsets can still
require a separate addition per ancestor on branching paths.

Compare with `36b00b9` at 512 groups. The chain has one node at the
bottom. The comb adds a node at every level. The flat index uses more
heap memory on a chain while avoiding recursive placement. Peak live
bytes exclude stack space. All 559 native comparisons matched.

| Shape | Instructions (millions) | Time (ms) | Calls | Requested (MiB) | Peak (KiB) |
|---|---:|---:|---:|---:|---:|
| Chain | 165.58 → 3.96 | 10.61 → 0.28 | 272,400 → 3,109 | 52.5 → 1.2 | 156 → 468 |
| Comb | 255.40 → 4.56 | 17.13 → 0.32 | 406,300 → 3,115 | 236.4 → 1.3 | 1,126 → 480 |
| Comb with 0.1 insets | 255.66 → 6.69 | 17.60 → 0.81 | 406,300 → 3,115 | 236.4 → 1.3 | 1,126 → 480 |
| Independent trees | 48.48 → 25.55 | 2.57 → 1.55 | 51,800 → 41,000 | 23.3 → 3.2 | 324 → 505 |

When a nested layout uses edges, assign each edge to the first group
where its ends belong to different children. Keep the edges in input
order within each group. This avoids scanning the whole graph at each
level. A tree with a node at each of 1,024 levels fell from 264.12 to
46.54 million instructions with this change alone.

The circular control without edges still took 89.94 million instructions.
The remaining cost came from adding each offset to every descendant.
On a chain, advance ordered coordinates together while their spacing
stays constant. At a power of two or a tie, preserve the rounding of
the individual addition. A negative shift or a start that overtakes an
earlier coordinate can still require walking the path separately.

Compare with `b6f7c5f` at 1,024 groups using straight routes. All 1,117
native comparisons matched, including validation problems. The index
increased peak memory on the tree workloads by about half a MiB.

| Shape | Instructions (millions) | Time (ms) | Calls (thousands) | Requested (MiB) | Peak (MiB) |
|---|---:|---:|---:|---:|---:|
| Rows with integer insets | 9.94 → 10.23 | 0.65 → 0.64 | 7.2 | 2.6 | 0.94 |
| Tree | 264.12 → 46.79 | 16.16 → 2.61 | 92.1 → 68.6 | 67.3 → 6.9 | 0.95 → 1.5 |
| Tree with reversed children | 251.67 → 46.82 | 15.93 → 2.68 | 91.6 → 68.6 | 66.8 → 6.9 | 0.95 → 1.5 |
| Star from the innermost node | 271.93 → 46.80 | 17.50 → 2.61 | 83.9 → 68.6 | 93.8 → 6.9 | 0.95 → 1.5 |
| Layered | 368.04 → 151.08 | 22.49 → 8.34 | 310.0 → 286.5 | 72.5 → 12.1 | 0.95 → 1.5 |
| Circular without edges | 196.06 → 33.57 | 17.62 → 2.47 | 41.0 → 34.9 | 11.5 → 4.7 | 0.95 → 1.4 |
| Circular | 313.44 → 39.18 | 24.50 → 2.76 | 68.6 → 46.1 | 65.4 → 5.3 | 0.95 → 1.5 |
| Rows with varying insets | 88.64 → 17.79 | 17.66 → 1.14 | 7.2 → 9.3 | 2.6 → 3.0 | 0.94 → 0.99 |

An edge entering a group can turn twice near an off-center node.
When the caller chooses a side with `On` and only one edge uses it,
the router can align the crossing with the inner port. At 2,000
incoming edges on separate groups, instructions fell from 121.20 to
111.34 million against `486191d`. Calls fell from 62,200 to 58,200,
requests from 14.8 to 13.1 MiB and peak memory from 4.8 to 4.1 MiB.
Time rose from 12.79 to 17.28 ms. The fixed control also took longer,
12.39 to 14.61 ms, with instructions steady around 111 million.

## Grouped flows and labels

The `placement index` workloads measure the translation of external
port and edge IDs into local indices. At 2,048 IDs, clustered starting
slots drove the old lookup to 31.58 million instructions and 10.76 ms.
With the range index the same build and lookups took 164 thousand
instructions and 10 µs. Two allocations requested 20 KiB instead of
one requesting 64 KiB. Peak live memory fell by the same amount.
Dense IDs took 4.42 µs. Widely spaced IDs can need a tree. A stride
of 257 raised time from 4.75 to 5.88 µs with 64 KiB in both runs.

The public grouped cases include import, ordering, placement and export.
Indexing paths and scanning incident ports avoids repeated scans during
placement. On the 800-node nested star against `6877bb6`, instructions
fell from 225 to 178 million, time from 22.24 to 18.27 ms and calls
from 111,500 to 94,200. Requested memory fell from 17.3 to 16.8 MiB.
Peak memory stayed at 4.7 MiB. The model-order case at 192 nodes
used 8.3 MiB at peak, up from 8.2 MiB.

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

At 32,768 labels, reversing groups of equal keys while preserving ties
reduced 22.65 million instructions to 1.37 million and 1.17 ms to 84 µs.
Calls fell from two to one and both requested and peak memory fell
from 1 MiB to 512 KiB. On shuffled labels numeric sorting cut 22.65
million instructions to 4.52 million. Peak memory fell to 768 KiB
while requests rose to 1.25 MiB. Ordered labels need no allocation.

Compare `labels mixed wide` with `labels wide` and `label control wide`.
At 3,200 edges, reserving the port cells and packing only live labels
cut the mixed case from 157 to 17 million instructions and from 18.38
to 1.52 ms against `88a33cf`. Calls fell from 35,200 to 12,800,
requested memory from 11.3 to 4.7 MiB and peak memory from 2.5 to
1.7 MiB. Without labels the phase still took 42 thousand instructions
and no allocations.

Fragmentation matters even when the number of live labels stays low.
The `label gaps blocked` case retires every second label and then
requests taller labels. An index of the available depths skips gaps
that cannot fit a label. At 8,192 labels this cut 170.62 million
instructions to 5.46 million and 9.24 ms to 1.07 ms against `e38e600`.
Calls rose from 15 to 16, requests from 569 to 761 KiB and peak live
memory from 546 to 724 KiB. At 256 labels time rose from 13 to 28 µs.
Freeing one contiguous space took 97 µs at 8,192 labels.

When all depths match, a bit set identifies the first free lane.
At 8,192 labels the new index and retirement order cut the cost from
3.23 to 1.46 million instructions and from 835 to 96 µs. Allocation
calls fell from 18 to six, requested memory from 393 to 322 KiB and
peak memory from 306 to 194 KiB. Irregular retirements can increase
requests. The random control went from 249 to 322 KiB.

In the public grouped layout, small nodes can place several ports at
one coordinate. A prepared star with 200, 400 and 800 edges requested
4.90, 16.69 and 61.40 MB. Retaining only necessary dependencies in an
ordered fan reduced that to 1.32, 2.66 and 5.51 MB. All 15 complete
native layout comparisons matched.

Check incoming fans against the outgoing star. With 128 to 1,024
incoming edges, the public layout took 12.96, 25.77, 51.20 and 103.31
million instructions under roc-star. The native harness had a larger jump
in time at 1,024. Substituting Zig's multithreaded allocator in an isolated
build removed the jump. Across 120 pairs of samples the allocation counts
and sizes matched exactly. The regular harness keeps the debug allocator
to check for leaks.

Measure port order separately from lane assignment. At 1,024 incoming
edges in reverse order, storing transitive comparisons requested 1.84 GB
against `0365252`. Merging port indices directly reduced requests to
726 kB, calls from 49,716 to 1,043 and peak memory from 1.18 MB to
644 kB. Time fell from 74.16 ms to 527 µs. Mixed orders can still take
n log n comparisons. On one segment with 4,096 shuffled coordinates,
sorting once reduced requests from 99.88 MB to 98 kB.

Compare ordered, reversed and tied fans with nested and opposing runs.
In a fan the adjacent dependencies can determine every lane. When
all spans overlap and opposite directions tie, the order in which
the cycle pass consumes the ends of each chain determines the lanes.
At 512 nested spans, keeping only this order cut instructions from
87.87 million to 519,000 and time from 9.94 ms to 53 µs. Calls fell
from 41 to 24, requests from 37.17 MB to 146 kB and peak memory from
26.83 MB to 27 kB.

When the far ends arrive in irregular order, use the longest chain to
each sink to reproduce the order in which the queue releases lanes.
Separate independent regions first. At 512 segments this cut 83.89
million instructions to 1.10 million and 6.52 ms to 89 µs. Calls rose
from 45 to 50, requests fell from 31.3 MiB to 256 KiB and peak memory
from 21.4 MiB to 74 KiB. Ordered spans still took 41,000 instructions
and one allocation. At 524,288 irregular segments the cost was about
2,224 instructions per segment. Elapsed time grew faster, with an
exponent of 1.17 over the largest five sizes.

For multiple ports compare `crowded`, `bundles`, `conflict` and
`branches`. A single lane order suffices when all endpoints advance
together, or when opposing lanes have equal conflict costs. For nested
branches the side with more ports determines the order. At 512 crowded
segments against `d5d7d42`, this cut 86.45 million instructions to
528 thousand and 5.85 ms to 50 µs. Calls fell from 40 to 13, requests
from 17.8 MiB to 112 KiB and peak memory from 12.8 MiB to 28 KiB.
With balanced conflicts the cost fell from 95.38 to 1.57 million
instructions. Calls rose from 41 to 67 but requests fell from 31.5 MiB
to 315 KiB.

For lanes going in one direction, overlapping branches with unequal
port counts can still force a single order. Compare the smallest
advantage among earlier lanes with the next group’s cost. Use the
full scorer whenever the bound leaves a tie or a conflict could
reverse the order. At 1,024 lanes, `advancing mixed` fell from 364
to 1.61 million instructions and from 26.02 ms to 163 µs. Calls fell
from 50 to 13, requests from 70.9 MiB to 224 KiB and peak memory from
51.2 MiB to 56 KiB. The balanced control rose from 1.12 to 1.14
million instructions with unchanged allocation counts and sizes.

For opposing lanes with advancing endpoints, compare `partial`,
`touch`, `unequal`, `unbalanced`, `critical`, `dense` and
`dense bundles`. The dense cases increase the conflict distance with
the lane count. Moving windows track which opposing lanes affect the
order. At 512 lanes, partial overlaps fell from 4.37 ms to 268 µs
against `7ab59d8`. Calls rose from 40 to 42, requests fell from
18.9 MiB to 173 KiB and peak memory fell from 13.8 MiB to 50 KiB.
Dense bundles fell from 7.29 ms to 276 µs and from 47 calls to 37.
The seven instruction checks passed through 16,384 lanes.

For mixed port counts compare the six `lane dependencies mixed`
workloads with ordered or reversed ends. At 512 opposing lanes against
`c3e019e`, instructions fell from 84.75 to 4.38 million and time from
6.20 ms to 262 µs. Calls rose from 47 to 481. Requests fell from
29.7 MiB to 261 KiB and peak memory from 19.8 MiB to 111 KiB.
Reversing the far ends fell from 93.28 to 1.03 million instructions.

The five `mixed shuffle` cases permute the far ends by a stride of 53.
At 512 opposing lanes, including cycle removal, instructions fell from
383 million at `7757b91` to 5.08 million and time from 39.69 ms to
476 µs. Calls fell from 2,349 to 750, requests from 38.5 MiB to
523 KiB and peak memory from 22.6 MiB to 261 KiB. All eleven cases
passed through 16,384 lanes.

For well-separated port groups, prefix sums give the exact score at
each end. With more than six combinations of direction and port counts,
store the extreme counts in each range. Split a range when its extreme
comes from the wrong side of a shuffled end. Bounds on the remaining
scores limit which candidates need a fresh score. The pass allows 128
inspections per lane in total, including range splits, ties and stale
entries. If the budget runs out, it restarts with the original seed.
The bounded pass uses O(n log n) time and O(n) space.

Compare the eight `lane dependencies varied` cases with the earlier
six-combination controls. At 512 lanes with different counts at the
two ends, instructions fell from 308 million at `173c7ae` to 4.68
million and time from 31.40 ms to 405 µs. Calls fell from 2,785 to
258, requests from 22.5 MiB to 451 KiB and peak memory from 13.6 MiB
to 215 KiB. With shuffled ends and equal counts on each lane, the cost
fell from 386 to 11.21 million instructions and 40.70 to 1.22 ms.
Calls fell from 2,787 to 386, requests from 37.5 MiB to 513 KiB and
peak memory from 21.8 MiB to 259 KiB. The ordered and shuffled controls
rose from 6.49 to 6.64 and 6.08 to 6.28 million instructions. All eight
checks passed through 16,384 lanes.

For nearby groups, compare the conflict penalties in both directions.
Equal penalties cancel. A smaller difference than the weight of one
crossing can break a tie but cannot reverse a strict preference. Keep
only the pairs with different penalties and update each neighbor as
its partner leaves. When port groups overlap, use their two start
orders to predict crossings. Scan neighboring groups at both ends and
across the middle. Correct each affected pair exactly once. If a
correction cancels or reverses a dependency, split any search range
that relied on it. Critical conflicts, a missing common span or an
exhausted search budget can still require full pair scoring.

At 512 lanes, the `close unequal` case fell from 307.53 million
instructions at `a321100` to 5.60 million and from 30.36 ms to 477 µs.
Calls fell from 2,831 to 251, requests from 22.5 MiB to 558 KiB and
peak memory from 13.6 MiB to 259 KiB. In `close shuffle varied`, the
penalties cancel. Instructions fell from 384.91 to 11.75 million and
time from 38.21 to 1.25 ms. Calls fell from 2,654 to 405, requests
from 37.5 MiB to 542 KiB and peak memory from 21.8 MiB to 259 KiB.
The separated control rose from 4.91 to 5.14 million instructions
with unchanged allocation counts and bytes. All ten checks passed
through 16,384 lanes.

Compare the seven `lane dependencies sparse` cases with `12dee33`.
At 1,024 lanes the following measurements include the fallback to
materializing every dependency when the fast path declines the input.

| Port groups | Instructions (millions) | Time (ms) | Calls | Requested MiB | Peak MiB |
|---|---:|---:|---:|---:|---:|
| Overlap at both ends | 397.86 → 11.99 | 27.96 → 1.01 | 52 → 3,126 | 125.3 → 1.1 | 86.4 → 0.46 |
| Shuffled ends | 408.81 → 16.89 | 31.09 → 1.48 | 49 → 2,243 | 132.9 → 1.3 | 94.0 → 0.64 |
| Wide groups | 906.01 → 10.38 | 61.54 → 0.90 | 62 → 3,131 | 71.0 → 1.2 | 51.2 → 0.51 |
| Separated | 3.02 → 3.04 | 0.27 → 0.28 | 71 → 71 | 0.63 → 0.63 | 0.13 → 0.13 |

The sparse pass makes more small allocations. At 16,384 shuffled
lanes, tracking all port counts together split 897,042 search ranges.
Keeping separate extrema for up to six distinct pairs of signed
counts reduced instructions from 780 to 288 million. All seven
ladders passed through 16,384 lanes. The lane fuzz target compares
both lane numbers and the next random state with pairwise scoring.
A separate native run generated 200,640 inputs. The fast pass handled
185,494 of them and matched the pair scorer on both results each time.

In `lane dependencies tied interleaved`, many candidates tie on every
draw. Balanced lanes with nested ends can share a score if they agree
against every other group. For up to eight such groups, count the live
members by input index to reproduce the same seeded choices even when
the groups interleave. At 1,536 lanes, instructions fell from 3.16 billion
at `7a965ee` to 4.67 million and time from 801 ms to 487 µs. Calls fell
from 6,260 to 69, requests from 302.1 MiB to 696 KiB and peak memory
from 172.8 MiB to 187 KiB. The acyclic control stayed near 4.1 million
instructions. All three checks passed through 24,576 lanes.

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

The [force index workloads](package/bench_force.roc) isolate construction
from force queries. At 64,000 evenly spaced points in a row, building
the tree by splitting contiguous runs took 8.38 million instructions
and 0.47 ms, down from 47.12 million and 4.50 ms with insertion.
Calls fell from 20 to 2, requested space from 8.4 to 6.8 MiB and peak
space from 7.5 to 6.8 MiB. Reversed rows and columns also passed the
linear limit at six sizes from 2,000 to 64,000. Irregular spacing and
inexact prefix sums still require insertion. The [force comparison](package/fuzz_quadtree.roc)
checks batched force bits against individual queries and compares
individual queries with uncompressed insertion.

On an evenly spaced row, [checking reflection](design.md#the-graph-class)
lets the solver visit the tree for half the points. Compare one step
with `0e29450` using optimized nightly `baadc6a` and roc-star 0.10.0.
The last three columns were unchanged.

| Starting positions | Nodes | Million instructions | Time (ms) | Calls | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Row | 16,000 | 36.72 → 23.96 | 2.13 → 1.40 | 9 | 3.5 | 3.3 |
| Row | 32,000 | 77.65 → 50.02 | 4.42 → 2.86 | 9 | 7.1 | 6.6 |
| Row | 64,000 | 163.76 → 104.24 | 9.28 → 5.96 | 9 | 14.2 | 13.2 |
| Close pairs | 64,000 | 214.16 → 215.10 | 16.73 → 16.73 | 27 | 15.7 | 13.2 |
| Seeded star | 64,000 | 436.80 → 436.69 | 53.59 → 53.46 | 72 | 30.9 | 17.3 |

With opening angle zero the same 2,000 distinct points went from
216.08 to 108.73 million instructions and 9.71 to 4.66 ms. Both runs
made nine calls, requested 453.3 KiB and peaked at 421.9 KiB. Halving
the queries leaves quadratic work at angle zero and the usual n log n
estimate for well-spread points at a fixed positive angle.

When every split gives two equal halves, [one force table per level](design.md#the-graph-class)
can replace the walks. The new `force-hints-complete` series tests
the default angle through 65,536 points. The `-exact` series tests angle
zero through 8,192. Each has six sizes. The first met its linear limit
and the second met its n log n limit. Compare these five-run medians
against `8e2783f` with optimized nightly `baadc6a`.

| Opening angle | Points | Million instructions | Time (ms) | Calls | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Zero | 2,048 | 114.17 → 3.24 | 4.67 → 0.24 | 9 → 11 | 0.45 → 0.48 | 0.42 → 0.44 |
| Zero | 4,096 | 453.49 → 6.64 | 18.45 → 0.50 | 9 → 11 | 0.91 → 0.97 | 0.84 → 0.88 |
| Zero | 8,192 | 1,810 → 13.96 | 73.34 → 1.06 | 9 → 11 | 1.8 → 1.9 | 1.7 → 1.8 |
| Default | 65,536 | 107.05 → 43.12 | 6.07 → 3.15 | 9 → 11 | 14.5 → 15.5 | 13.5 → 14.0 |
| Default, uneven splits | 64,000 | 104.25 → 101.15 | 5.94 → 5.78 | 9 | 14.2 | 13.2 |
| Default, seeded star | 64,000 | 436.71 → 436.95 | 52.88 → 53.41 | 72 | 30.9 | 17.3 |

Two buffers hold consecutive levels. All 18 geometry hashes for the
two new series and the uneven row matched. Each case repeated its
allocation counts, requested bytes and peak space over four runs.
At angle zero, an uneven row or an arbitrary cloud of distinct points
can still take quadratic work.

Compare the following single steps on 64,000-node stars with `6c39a3a`.
A fixed component needs no simulation. A point far outside a cloud can
force its neighbors down the same branch until subdivision stops. Check
the actual rounded splits before collapsing that branch. For ordered
rows and columns, collapse a path only when later points can no longer
enter it. Retain the narrowest opening test.

| Start | Million instructions | Time (ms) | Calls | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| All fixed | 58.0 → 2.72 | 7.81 → 0.26 | 30 → 1 | 22.0 → 0.98 | 17.1 → 0.98 |
| Cloud and one distant point | 552 → 41.25 | 43.49 → 3.59 | 47 → 12 | 15.2 → 7.3 | 8.3 → 6.3 |
| Ordered near neighbors | 368 → 210.77 | 39.41 → 18.48 | 30 → 27 | 220.8 → 15.7 | 168.5 → 13.2 |
| Seeded | 433.97 → 433.34 | 53.66 → 57.75 | 71 → 72 | 30.9 | 17.3 |

The ordered pairs still take n log n work. Each compiler reproduced
10,000 placement fingerprints and 110,000 direct force queries.

In the plane, exact force evaluation descends to the children before
measuring distance to their parent. At 4,000 nodes this cut instructions
from 1.77 to 1.34 billion and time from 125.65 to 100.22 ms against
`fbf6e1d`. The 25 calls, 1.4 MiB requested and 1.1 MiB peak stayed
the same. The approximate control fell from 19.93 to 18.87 million
instructions and 2.59 to 2.36 ms. On a seeded 64,000-node star,
instructions fell from 457.73 to 433.66 million and time from 56.05
to 53.44 ms. Calls held at 71, requests at 30.9 MiB and peak memory
at 17.3 MiB. Both compilers matched all 8,000 comparisons each.

Positive and negative zero compare equal, so a sorted run can still
alternate between different force queries. Cache each sign combination
separately to preserve the result bits. At 64,000 nodes the exact
signed case fell from 1.34 billion to 66.94 million instructions and
from 60.01 to 5.01 ms against `486191d`. Calls rose from 24 to 25.
Requests held at 9.0 MiB and peak memory at 6.9 MiB. With positive
zero throughout, instructions rose from 57.54 to 58.39 million.
Estimating quadtree space after the first splits reduced requests for
distinct positions from 52.4 to 24.0 MiB and peak memory from 38 to
20 MiB. All 6,000 native comparisons per compiler matched.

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

With one isolated node per component, force refinement ends after one
step in each component. Compare a limit of one with a limit equal to
the number of nodes. Allocating a list as long as the limit in every
component made the second case quadratic. At 4,000 nodes, stopping on
convergence cut 319 million instructions to 13.2 million and 29.86 ms
to 701 µs against `ce32fec`. Calls fell from 36,001 to 28,001, requested
memory from 385 MB to 928 kB and peak memory from 160 to 64 kB.

Use paired starting positions on a star to check for unnecessary
subdivision. If residents coincide and the running center of mass
remains exact, a cell can carry the whole mass until a distinct point
arrives. At 16,000 nodes, paired hints fell from 274 to 100 million
instructions and 32.56 to 9.08 ms. Calls fell from 34 to 27, requests
from 190 to 8 MB and peak memory from 142 to 5.6 MB. Compare adjacent
and interleaved pairs with distinct starting positions on the same line.

Coincident hints test the seeded jitter that separates stationary nodes.
The first stationary node triggers a single check for repeated positions.
Identical positions take one scan. Mixed positions may need sorting.
On a connected star, compare zero and one iteration. Stopping the
matching scan at the first eligible neighbor cuts the zero-iteration
cost from 17.27 to 5.25 million instructions at 16,000 nodes. Storing
child cells together also reduces the cost of building and querying
the spatial tree. Against `6877bb6`, one iteration at that size fell
from 214 to 114 million instructions and from 50.21 to 17.29 ms.
Allocation calls fell from 43,600 to 68, requested memory from 14.7
to 9.9 MiB and peak memory from 7.4 to 5.4 MiB. Repulsion still grew
roughly as n log n from 32,000 through 128,000 nodes.

Group the four children of a cell in one loop. Recurse only when
opening a child and keep the same order of floating-point additions
in each group. For points on the same row or column, the nonzero
component already gives the distance. At 32,000 horizontal points
the query phase fell from 199 to 139 million instructions and 16.08
to 7.56 ms without allocating. Building the tree stayed near
23.4 million instructions.

Batch nearby force queries while preserving the order of additions
for each point. At 16,000, 32,000 and 64,000 nodes, one star iteration
took 12.19, 26.08 and 56.46 ms, down from 15.03, 32.58 and 72.86 ms.
At the largest size the extra ordering raised instructions from 448
to 462 million, calls from 70 to 73 and requests from 38.8 to 40.3 MiB.
Peak stayed at 21.4 MiB. The zero-iteration control stayed near
20 million instructions.

On a row or column, skip empty quadrants only when the running
centers of mass remain exactly on that line. With 16,000 distinct
hints, instructions fell from 81.02 to 57.23 million and time from
5.37 to 4.08 ms. Both versions made 28 calls, requested 13.2 MiB
and peaked at 9.5 MiB. Native comparisons matched on 50,000 trees
and 2,000 placements. The traversal still takes about n log n work.

Storing just the two possible children of a split saves space as well.
At 64,000 distinct positions in one row, one force step fell from
252.92 to 233.49 million instructions and 17.80 to 16.98 ms against
`b6f7c5f`. Calls fell from 27 to 26, requests from 24.0 to 15.7 MiB
and peak memory from 20.0 to 13.2 MiB. On a seeded star in two
dimensions, building the tree cost 8% more instructions. The full
step stayed near 457 million instructions, 71 calls, 30.9 MiB
requested and 17.3 MiB peak. Time fell from 64.91 to 62.09 ms.
Both compilers matched 6,000 native comparisons each.

On an unpinned row or column, two consecutive queries can share a
tree walk while accumulating each sum in its original order. At 64,000
distinct positions on a row, this cut instructions from 233.51 to
196.33 million and time from 16.81 to 13.08 ms. On a column the same
step fell from 235.13 to 197.22 million and 16.59 to 12.99 ms. Both
kept 26 calls, 15.7 MiB requested and 13.2 MiB peak. With pairs at
the same position, instructions fell by about 10% while elapsed time
changed by less than 1%. The seeded two-dimensional star rose from
456.94 to 457.55 million instructions. Both compilers matched all
6,000 native comparisons each.

Setting the opening angle to zero requests exact pairwise forces.
With *n* nodes sharing ⌊√*n*⌋ positions, repeating the traversal for
each node took roughly *n*√*n* work. Free nodes at identical positions
can share a traversal within one iteration. At 16,000 nodes this cut
399 million instructions to 15.47 million and 27.73 ms to 1.21 ms.
Calls rose from 19 to 23, requests from 1.9 to 2.5 MiB and peak
memory from 1.6 to 2.0 MiB. The paired control fell from 99.63 to
59.94 million instructions. Distinct positions rose from 108.22 to
108.80 million. With distinct positions, exact forces can still take
quadratic time.

## Graph indexing and exact distances

### Proper interval components

Compare `3ca1254` with the [distance index](package/StressKernel.roc)
using optimized nightly `baadc6a`. Connect each node to its next
eight successors. At 2,048 nodes, exact preparation fell from
1.16 billion to 9.84 million instructions and 56.20 to 0.92 ms.
Allocation calls rose from 16 to 23. Requests fell from 16.5 MiB
to 672 KiB and peak memory from 16.4 MiB to 432 KiB. Shuffling
the same graph took 0.92 ms. Limiting distances to two finite hops
took 1.03 ms. The pinned control skips the index entirely.

At 1,000 nodes, preparation and one step fell from 18.62 to 7.10 ms.
Five steps fell from 31.10 to 22.98 ms. Each step still visits all
reachable pairs. Adding a link from the first node to the last breaks
the interval order. Preparation then used the pair table and rose
from 57.59 to 60.13 ms, with peak memory unchanged at 16.4 MiB.

### Pinned and partially finite distances

Measure preparation separately from repeated solves. If every reachable
pair has fixed endpoints and the objective stays finite, the result needs
no distance table. With only pins on an axis, write them directly when
projecting. The following compares preparation at 1,024 nodes with
`6c39a3a`. The path requests a pivot at every node. The exact graph
connects each node to its next five neighbors around a ring, omitting
the last one-hop link.

| Pinned input | Million instructions | Time (ms) | Calls | Requested (MiB) | Peak (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Path | 105.61 → 0.38 | 5.80 → 0.030 | 1,170 → 6 | 8.37 → 0.063 | 8.16 → 0.055 |
| Exact | 201.59 → 1.39 | 11.51 → 0.111 | 16 → 6 | 4.20 → 0.125 | 4.16 → 0.117 |
| Constrained path | 105.86 → 0.23 | 5.85 → 0.020 | 1,205 → 1 | 8.87 → 0.023 | 8.24 → 0.023 |
| Constrained exact | 201.89 → 0.88 | 11.18 → 0.081 | 53 → 1 | 4.71 → 0.023 | 4.21 → 0.023 |

Removing the pins left the two stress cases near 105.58 and 201.54
million instructions. With zero iterations both already skipped the
distance table. Each compiler matched positions and convergence on
6,000 inputs for both layouts.

If only some tree distances overflow, count pairs by merging depth
counts at their common ancestor. On a binary tree with 2,048 nodes
and only two finite hops, instructions fell from 159.17 to 1.36 million
and time from 8.64 to 0.10 ms. Calls rose from 15 to 18 and requests
from 0.36 to 0.42 MiB. Peak memory held at 0.25 MiB. With a one-hop
limit or a gap of two units the cost stayed near 1.08 million
instructions. Both compilers matched the previous counts on 20,000
forests each.

When every position is fixed, repeated solves can return the coordinates
without evaluating pairs. At 128, 256, 512 and 1,024 nodes on a path,
the exact solve took 5, 9, 18 and 35 thousand instructions against
1.79, 7.11, 28.38 and 113.39 million on `fbf6e1d`. The largest case
fell from 7.06 ms to 2.4 µs and four calls to one. Requests fell from
81,952 to 16,392 bytes and peak memory from 57,368 to 16,392 bytes.
With free positions, exact work still includes all pairs. The same
size took 99.21 million instructions against 97.11 million previously.

Test tree preparation at the largest finite gap as well as at two
units. At 1,024 nodes the extreme case dropped from 39.58 million to
379,000 instructions and 2.12 ms to 23 µs. The control went from 377,000
to 379,000 instructions. The extreme case still made 11 calls, requested
139,432 bytes and peaked at 106,544 bytes.

Combining the objective and the next pivot update saved work on an
8,000-node path with 16 pivots and five steps. Instructions fell from
76.05 to 53.63 million and time from 4.88 to 4.37 ms. Calls held at five,
requests at 640,040 bytes and peak memory at 256,016 bytes. When one
pivot suffices and the solver stops early, the extra proposal doubled
calls from one to two and both requests and peak memory from 128,008
to 256,016 bytes. Time rose from 112 to 122 µs. All 24,000 comparison
cases matched on each compiler.

### Disconnected stress layouts

Store each pivot row in its own component and visit candidates in
decreasing order of distance to the nearest pivot. Preserve source
order within a tie. On paths of four nodes at 2,000 nodes total,
using every node as a pivot fell from 1.17 billion to 7.10 million
instructions and from 240.70 to 0.64 ms against `486191d`. Calls fell
from 4,117 to 2,134, requests from 62.4 to 1.7 MiB and peak memory
from 30.8 MiB to 367 KiB. The exact control stayed near 4.35 million
instructions. All 15,030 comparisons per compiler matched. A connected
graph with every node selected still stores every pair.

With 16 pivots the same paths exposed a second cost in overlap
removal. For a small group, its mean vertical position bounds how far its nodes
can move vertically. This keeps separate groups independent on the
32,000 and 64,000 node fixtures. At 64,000 nodes instructions fell
from 23.22 billion to 157.56 million and time from 2.33 s to 20.41 ms.
Calls fell from 447 to 211, requests from 4 GiB to 56.2 MiB and peak
memory from 881.4 to 13.6 MiB. The slower run completed two samples.
The 16,000 node control stayed near 39 million instructions.

### Index construction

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

For sparse components with shortcuts, compare storing all distances,
repeating a breadth-first search per source and storing distances only
from junctions. A junction has more than two distinct neighbors. Keep
its distances if the component has at most 16 junctions and they make
up at most a quarter of its nodes. Otherwise repeat the searches.
A cycle with one shortcut took 20.11, 80.00 and 318.96 million
instructions to prepare with the full table at 500, 1,000 and 2,000
nodes. Storing two junction rows took 0.36, 0.75 and 1.40 million.

| Preparation at 2,000 nodes | Full table or tree and cycle index | Repeated searches | With junction index where applicable |
|---|---:|---:|---:|
| Cycle | 53 µs | 56 µs | 58 µs |
| Cycle with one shortcut | 15.10 ms | 54 µs | 93 µs |
| Cycle with eight shortcuts | 15.21 ms | 54 µs | 198 µs |
| Binary tree | 72 µs | 74 µs | 80 µs |
| Binary tree with the root’s children joined | 14.21 ms | 55 µs | 61 µs |

At 2,000 nodes with one shortcut, the index raised preparation from
12 to 16 calls, 235 to 391 KiB requested and 203 to 313 KiB peak.
With eight shortcuts it requested 610 KiB and peaked at 532 KiB.
Both preparations passed the linear check through 100,000 nodes.

At 1,000 nodes with one shortcut, preparation and five iterations took
25.33 ms with a full table, 39.68 ms with repeated searches and 25.03 ms
with the index. Peak memory was 3.9, 1.9 and 1.9 MiB respectively.
Compared with repeated searches, instructions fell from 684 to 406
million, calls from 351 to 343 and requests from 10.4 to 10.3 MiB.
With eight shortcuts the same run fell from 40.97 to 25.07 ms.
The simple cycle, tree and other controls used 3–8% more instructions.
Each exact step still visits every reachable pair. The placement
checks count pairs. On 8,192 generated inputs, all 45,551,856 ordered
distances and 583,226 positions matched the reference bit for bit.

## When constraints fix every coordinate

Intersect all bounds and pins within each alignment group. If both
axis intervals for every group reduce to single coordinates, check
the separations by subtracting those coordinates in the same order
as the solver. The objective stays constant when every check passes.
[Constrained](package/Constrained.roc) can skip the distance rows when
the coordinate and unit bounds also guarantee finite stress. Outside
those bounds the convergence test still needs the objective.

These optimized Roc 0.1.0 measurements on Apple Silicon compare
roc-star 0.10.0 runs against `1ab14d5`. Size counts nodes in a path.
The first three rows fix every node with two zero-width bands.
The pivot case requests one pivot per node. The alignment case fixes
both coordinates through one pin. The last row leaves one coordinate
free. Its exact iteration still visits every pair in the component.

| Rules | Size | Instructions (M) | Time (µs) | Allocations | Requested | Peak live |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bands | 256 | 8.05 → 0.37 | 345 → 26 | 80 → 70 | 250 → 221 KiB | 71 → 59 KiB |
| Bands | 512 | 31.35 → 0.72 | 1,320 → 52 | 86 → 76 | 538 → 482 KiB | 150 → 126 KiB |
| Bands | 1,024 | 123.88 → 1.52 | 5,230 → 116 | 92 → 82 | 1.1 → 1.0 MiB | 317 → 269 KiB |
| Bands with pivots | 1,024 | 369.22 → 1.52 | 52,840 → 121 | 2,272 → 82 | 17.3 → 1.0 MiB | 8.3 MiB → 269 KiB |
| Alignment | 1,024 | 123.66 → 1.29 | 5,270 → 119 | 73 → 63 | 850 → 737 KiB | 205 → 156 KiB |
| One free coordinate | 1,024 | 123.91 → 124.54 | 5,630 → 5,320 | 92 | 1.1 MiB | 317 KiB |

Native comparisons on 20,000 inputs per compiler preserved every
coordinate bit, convergence result and unsatisfied rule on Roc 0.1.0
and nightly `baadc6a`.

## Constraints and overlap

When an axis has only alignments, each group takes its members’ mean.
The open axis keeps the input coordinates. At 64,000 nodes with ordered
hints, skipping solver inputs cut instructions from 52.12 to 40.30
million, time from 4.14 to 3.00 ms and calls from 24 to 11. Requests
fell from 22 to 11.2 MiB and peak memory from 7.3 to 6.8 MiB.
The ordered and seeded controls passed three isolated linear checks
and the extended run through 256,000 nodes. All 100,000 generated
layouts matched by bits.

Compare `constrained gap_unpinned` with its ordered hints control to
isolate the cost of repairing scattered positions. For mixed rule order,
sort by the left position first. Break ties by endpoint indices and then
by decreasing gap. Once shifts within tied runs exceed the number of
rules, stable numeric passes on the same keys bound the remaining work.

At 16,000 nodes, this reduced instructions from 45.97 to 38.16 million
and time from 4.80 to 3.55 ms. Allocation calls rose from 96 to 98.
Requests stayed near 13.2 MiB and peak memory near 4.2 MiB. Instructions
fit a power of 1.05, while elapsed time still fit n log n. At 2,000
nodes, ordered hints took 1.87 million instructions in both builds.
The solver alone took 134 thousand instructions on ordered rules, up
from 128 thousand. All 100,000 generated projections matched the previous
positions bit for bit.

The path rule controls run zero iterations. Aligning each node with the
first one used to build a chain of parents. Joining the smaller tree
to the larger one and shortening lookup paths keeps the caller's tie
order through a separate representative. For gaps on a directed acyclic
graph, a forward and a backward pass can prove the bounds compatible.
If a bound conflicts, only rules touching a changed endpoint need to
run again. Visiting those rules in input order keeps the first error
stable. At 2,000 nodes, alternating even and odd rules between two
incompatible pins took 2.38 ms against `0365252` and 479 µs with the
pending rules indexed. Calls rose from 19 to 23, requests from 812 to
845 kB and peak memory from 374 to 391 kB.

At a hub, a stronger lower bound affects all outgoing gaps. Repeated
changes in the same sweep need only reschedule the part of that row
already visited since the previous change. At 4,000 nodes, supplying
the strongest bound last took 5.66 ms against `b56dfc4` and 778 µs
with a cursor per row. The strongest bound first took 756 µs. Calls
rose from 23 to 24, requests from 1.80 to 1.87 MB and peak memory from
871 to 935 kB. Paths need no cursor tables.

For a cycle, first group variables that can reach one another. Positive
gaps in a group with no negative gaps prove a contradiction. For a
single ring, sum the gaps exactly. This avoids losing a small positive
gap when two large gaps cancel. On the 2,000-node ring with unit gaps,
time fell from 14.37 ms to 406 µs. Calls rose from 13 to 26, requests
from 620 to 800 kB and peak memory from 430 to 480 kB. The tail case
checks that the reported rule belongs to the cycle. A separate run
checked source indices and acceptance on ten shapes from 8,000 to
64,000 nodes. At 64,000 the cycle took 6.64 ms and the tail took 6.57 ms.

For groups with several signed cycles, sweep the nonnegative gaps in
dependency order when possible. Follow the last updated bound back to
a cycle and check its sum before reporting it. Repeating one return rule
at 2,000 nodes took 16.94 ms with repeated full scans and 395 µs with
the ordered sweep. Calls rose from 27 to 39, requests from 816 kB to
1.20 MB and peak memory from 496 to 720 kB. General signed graphs can
still need one sweep per variable.

To test overlapping signed paths, reverse the order of a chain of
alternating +1 and −1 gaps. Add a shortcut, then close the chain with
a conflicting rule. After the first sweep, queue outgoing rules only
when their source changes. Reuse open predecessor paths until a rule
replaces a predecessor. At 4,096 variables the queue alone still took
154 million instructions. Reusing paths brought that down to 12 million.

Compare 8,192 variables with `4f29679`. Times are in ms and memory
is in MiB. On both compilers, all 100,000 generated comparisons gave
the same decision and source index. Repeated changes to predecessors
can still invalidate the saved paths on every sweep.

| Closing rule | Million instructions | Time | Calls | Requested | Peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| Conflict | 853.14 → 22.22 | 51.08 → 1.58 | 111 → 119 | 5.1 → 5.7 | 2.1 |
| With extra return paths | 1,490 → 29.95 | 72.85 → 2.10 | 95 → 103 | 7.5 → 8.3 | 3.4 |
| With shuffled steps | 1,490 → 29.73 | 150.66 → 2.20 | 95 → 103 | 7.5 → 8.3 | 3.4 |
| Feasible control | 11.42 → 11.25 | 0.91 → 0.89 | 84 | 4.1 | 1.7 |

Use alternating positive and negative gaps to test signed cycles.
Cycles sharing vertices can be checked independently when no edge
belongs to two cycles. For overlapping paths, two sweeps can propose a
solution. Check every gap, including the sign of any rounding residual,
before accepting it. At 4,096 variables with tight bidirectional rules
this cut 20.07 ms to 714 µs. Calls fell from 36 to 32, requests from
4.00 to 3.48 MB and peak memory from 2.29 to 1.86 MB. The single ring
control took 486 and 489 µs. At 8,000 variables the tight case fell
from 1.28 billion instructions to 13.30 million.

The alignment cases retain the 16,000-node step that can make a short
series look like n log n growth. Run through 64,000 nodes to check
the later trend. Forward, reverse and hub orders all fit an instruction
exponent of 1.03.

At 2,000 nodes, the following measurements compare with `4ffb324`.
The last pin forces upper bounds to travel against the rule order.

| Rules | Instructions (millions) | Time (ms) | Calls | Requested MiB | Peak KiB |
|---|---:|---:|---:|---:|---:|
| Align each node with the first, reference | 35.44 | 3.55 | 57 | 1.30 | 327 |
| Align each node with the first | 2.75 | 0.22 | 41 | 0.93 | 264 |
| Pin the last node, reference | 230.94 | 23.63 | 107 | 2.40 | 616 |
| Pin the last node | 6.95 | 0.60 | 102 | 2.20 | 616 |

Exact stress visits every reachable pair on each iteration. Preparing
trees and simple cycles needs linear space. At 2,000 nodes, preparing
a path fell from 278.63 million instructions to 914 thousand. Time fell
from 16.46 ms to 69 µs, allocation calls from 41 to 39, requested memory
from 15.7 MiB to 455 KiB and peak live memory from 15.4 MiB to 161 KiB.

The folded path interleaves the two ends in source order. It costs
about as much as the ordered path. Choose `Pivots(k)` to limit the number of rows. Nodes
without a reachable pivot receive no stress pull. At zero iterations
both modes skip distance preparation.

On a binary tree of 2,000 nodes, indexing the preorder depths reduced
preparation from 278.74 million instructions to 1.17 million and from
14.49 ms to 79 µs. Allocations rose from 42 to 43. Requested memory
fell from 15.7 MiB to 596 KiB and peak live memory from 15.5 MiB to
255 KiB. A comb took 76 µs.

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
still require individual additions to preserve rounding. If the solver revisits
long ranges, it switches to a list of rules touching each changed block.
A later rule can still run in the same sweep. The next sweep revisits
all remaining rules at the boundary in their original order.

For varying positive gaps, each offset on a backward chain is the
sum of a suffix in merge order. Group partially summed offsets by
floating-point exponent. While spacing stays constant, one integer
shift moves the whole group. On a tie, correct the entries that
joined since the last tie. Recompute each crossing of a power of two
with ordinary floating-point addition. Each pass is linear in the
number of gaps. The number of passes depends on the exponents visited.
If the gaps repeat with period eight or less, accumulate each phase
once instead.

When all rules point to one center, record its shifts and apply them
to leaves after checking the last rule. If the merged gaps differ by
at most a factor of two, their differences are exact. Otherwise use
the suffix sums for shifts of one sign. For mixed signs, try a short
repeating sequence once the budget for direct addition runs out.

At 4,000 nodes, compare with `1de4ea6`. Times are in milliseconds,
requested memory in MiB and peak live memory in KiB.

| Gaps | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Backward, repeating | 428.37 → 3.45 | 24.54 → 0.24 | 59 → 54 | 2.3 → 1.9 | 750 → 466 |
| Backward, irregular | 428.38 → 10.77 | 24.82 → 1.01 | 59 → 55 | 2.3 → 2.0 | 750 → 500 |
| Inward, constant 0.1 | 564.28 → 3.10 | 32.70 → 0.21 | 59 → 54 | 2.3 → 1.9 | 750 → 466 |
| Inward, rising | 564.28 → 9.79 | 34.07 → 0.58 | 59 → 56 | 2.3 → 2.0 | 750 → 500 |
| Inward, irregular | 32.16 → 3.00 | 1.92 → 0.21 | 59 → 54 | 2.3 → 1.9 | 750 → 466 |
| Backward, constant 0.1 | 2.89 → 3.05 | 0.20 → 0.21 | 52 → 52 | 1.9 → 1.9 | 466 → 466 |

At 64,000 nodes with irregular inward gaps the check for exact
differences cut 2.84 billion instructions to 45.69 million. The fit
alone missed a jump between 16,000 and 32,000. Check individual
sizes too. Direct sums matched on 50,000 inputs. All 150,000
projections matched the earlier solver bit for bit.

Rising inward gaps sat near the linear limit and exceeded it in
the full run at `e9ae182`. Scan the unfinished sums by index. When
every gap in a positive suffix is a multiple of the spacing at its
total, every partial sum is exact. Finish those suffixes in a single
backward pass. Keep adding left to right for the others.

Compare three runs at 64,000 nodes. Each cell gives millions of
instructions and milliseconds. Allocation calls, requested MiB and
peak live MiB stayed the same across all three runs.

| Gaps | Original | Index only | Index and exact sums | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|---:|
| Inward, rising | 233.28 / 12.19 | 144.37 / 10.15 | 91.62 / 6.22 | 64 | 28.5 | 8.3 |
| Backward, irregular | 247.17 / 21.48 | 153.65 / 16.33 | 163.18 / 16.86 | 63 | 28.0 | 8.3 |
| Inward, falling | 45.21 / 3.17 | 45.23 / 3.22 | 45.23 / 3.34 | 62 | 27.0 | 7.3 |

The extra pass helped rising gaps and cost some time on irregular
backward chains. Across ten sizes from 125 to 64,000 nodes, instruction
counts fit powers of 1.05 and 1.07 respectively. A native comparison
matched all 3,772,500 suffix sums across 50,000 sequences bit for bit.

When indices change direction, mark every node once to check for
repeated leaves or a cycle. Otherwise the index order proves that
each node is new. At 4,000 nodes, compare with `e0c8bc1`. Times are
in milliseconds, requests in MiB and peak memory in KiB.

| Merge order | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Inward, ascending | 3.08 → 3.07 | 0.260 → 0.215 | 54 | 1.9 | 466 |
| Inward, reversed | 564.64 → 3.10 | 63.04 → 0.240 | 61 → 55 | 2.4 → 1.9 | 750 → 466 |
| Inward, adjacent pairs swapped | 564.39 → 3.10 | 73.22 → 0.232 | 61 → 55 | 2.4 → 1.9 | 750 → 466 |
| Inward, repeating shifts | 564.71 → 3.56 | 47.05 → 0.257 | 61 → 55 | 2.4 → 2.0 | 750 → 466 |
| Backward, ascending | 3.05 → 3.01 | 0.247 → 0.216 | 52 | 1.9 | 466 |
| Backward, adjacent pairs swapped | 428.41 → 3.02 | 50.41 → 0.238 | 59 → 53 | 2.3 → 1.9 | 750 → 466 |

All six passed the linear check through 64,000 nodes. Native comparisons
matched all 106,668 results bit for bit.

With irregular gaps, start the leaves six units apart to make every
leaf join. Replaying the remaining shifts for each leaf grew as a power
of 1.98 through 4,000 nodes. Instead, combine neighboring runs of shifts.
Between powers of two, each rounded translation repeats at a spacing
of two units in the last place. Store the two rounding thresholds and
the translation. Merge a run’s ordered suffix sums with its neighbor’s
in one scan. Each round does linear work, with at most logarithmically
many rounds and linear space. The measured fit can look linear even
when the bound is n log n.

At 4,000 nodes, compare with `13a532a`. Times are in milliseconds,
requests in MiB and peak memory in KiB.

| Inward gaps | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Hundredths | 564.56 → 37.27 | 32.95 → 2.80 | 61 → 66 | 2.4 | 750 → 712 |
| Finer steps | 564.57 → 27.60 | 32.66 → 2.11 | 61 → 63 | 2.4 → 2.2 | 750 → 627 |
| Exact binary fractions | 5.08 → 3.45 | 0.319 → 0.246 | 61 → 56 | 2.4 → 2.0 | 750 → 469 |

All three passed the linear instruction check through 64,000 nodes.
To isolate precision, choose gaps within four floating-point steps
of powers of two. The gaps can differ by tiny amounts even when
other steps move a leaf much farther. Trying 128-bit integers when
the 64-bit grid is too coarse reduced the cost at 4,000 nodes from
564.62 million instructions to 77.65 million and 40.58 to 7.21 ms.

A single small shift can still force every sum onto a finer grid.
Normalize tiny gaps by a power of two. When shifts of very different
sizes alternate, check whether each small run leaves negative sums
unchanged and whether every other sum rounds to the same value
after the next large shift. Keep the last run for any sums that
cancelled exactly. Within each step, track the smallest and largest
possible input. Omit intervals outside those bounds and combine
intervals where cancellation makes subtraction exact.

Compare with `16d0df5` at 4,000 nodes. Each row uses the same
hundredths. In the two mixed rows only four gaps out of seven shrink.
Time is in milliseconds, requests in MiB and peak memory in KiB.

| Gap multiplier | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| All × 10⁻³⁰⁰ | 564.60 → 21.27 | 33.48 → 1.64 | 61 → 61 | 2.4 → 2.2 | 750 → 603 |
| Mixed × 10⁻²⁰ | 564.62 → 13.47 | 33.72 → 0.97 | 63 → 65 | 2.6 → 2.3 | 750 → 549 |
| Mixed × 10⁻¹⁰⁰ | 564.61 → 13.46 | 33.32 → 0.96 | 63 → 65 | 2.6 → 2.3 | 750 → 549 |
| Unchanged | 36.80 → 21.62 | 2.54 → 1.61 | 66 → 60 | 2.4 → 2.1 | 712 → 572 |

All three scaled cases fit a power of 1.98 through 4,000 nodes before
the change. The mixed cases now fit 1.05 through 64,000 and uniformly
small gaps fit 1.03. At 4,000 nodes, the first mixed case still took
108 million instructions after separating the runs. A finer 64-bit
grid brought it to 21 million. Dropping unreachable intervals and
combining exact ones brought it to 13 million.

For mixed shifts spanning 117 exponents, a single grid often lacks
enough precision. Round each shift both down and up to grid points.
Rounded addition is monotone, so when both paths give the same bits
after adding the center position, that position is exact. Replay
ambiguous sums in their original order, stopping when they reach a
previously computed sum at the same step. Limit replay to 128 steps
per gap across each grid. If both grids run out of work or the scale
is unsafe, the general solver can still take quadratic time.

At 4,000 nodes, compare with `02c40b1`. Time is in milliseconds,
requests in MiB and peak memory in KiB.

| Gaps | Instructions (millions) | Time | Calls | Requested | Peak |
|---|---:|---:|---:|---:|---:|
| Near powers of two | 564.61 → 42.60 | 33.08 → 3.07 | 64 → 72 | 2.6 → 2.6 | 750 → 634 |
| Varying significands | 564.60 → 46.16 | 33.01 → 3.59 | 64 → 74 | 2.6 → 2.7 | 750 → 664 |

Both cases grew as a power of 1.98 through 4,000 nodes before the
change. From 4,000 through 64,000 the fitted exponents were 1.02 and
1.03. The 61-exponent and decimal controls still used 161.64 and
21.58 million instructions at 4,000 nodes. Both Roc 0.1.0 and nightly
matched direct addition on all 11,414,188 positions in 93,200 sequences
and the previous solver on 17,142 weighted projections.

After cancellation a suffix can contain only tiny shifts. Sum shifts
of one sign with the ordered queue. Retry mixed signs on a grid sized
for the suffix. At 4,000 nodes this reduced the cost from 865.43 to
5.75 million instructions and 52.46 to 0.43 ms. Calls fell from 94
to 62, requests from 4.0 to 2.3 MiB and peak live memory from 909 to
531 KiB. Moving the last hint one unit farther out gave a control
that already scaled linearly. Its time fell from 19.30 to 0.42 ms.
Both fitted exponents were 1.04 through 64,000 nodes. Mixed signs
outside the local grid can still require the quadratic solver.

After cancellation, split the remaining steps again when the smaller
scale lies at least 55 binary exponents below the current bound.
At 4,000 variables, switching once from 10⁻¹⁰⁰ to 10⁻²⁰⁰ cut 1.17
billion instructions to 18.67 million and 77.95 to 1.31 ms against
`4f29679`. Calls fell from 71 to 26, requests from 4.3 MiB to 862 KiB
and peak memory from 1 MiB to 228 KiB. Repeated switches fell from
80.19 to 0.71 ms. The single-scale control took 1.32 ms, up from 1.31.
The repeated switches exceeded the linear limit from 500 to 4,000
but met it over the full range from 125 to 64,000. Both compilers
matched 7,970,200 offsets and 15,001 projected inputs each.

Compare a cascade with a satisfied rule at either end and a pair of
independent cascades. At 4,000 variables the first extra rule raised the
reference time from 174 µs to 21.49 ms. After switching to the boundary
lists it took 616 µs. Against `ce32fec`, calls rose from 10 to 13,
requests from 640 to 737 kB and peak memory from 656 to 689 kB. With a
satisfied rule at the end, time fell from 10.54 ms to 476 µs. Two
independent chains fell from 8.07 ms to 402 µs. The single cascade
still used nine allocations and took 175 µs.

Ordered grids and columns of 250, 500 and 1,000 separated boxes needed
zero allocations. A shuffled placement can use a sorted sweep to prove
separation. If the largest dimensions cannot certify clearance, compare
the mixed row and column with pairs that need movement. The first pass
looks along the longer axis. Each box searches far enough to find
neighbors up to its own size. The larger of two boxes owns the comparison.

When each box meets at most one neighbor, project the pairs directly.
At 2,000 boxes in mixed pairs this cut 3.12 million instructions to 918 thousand
and 167 to 42 µs against `88a33cf`. Calls fell from 64 to 30, requested
memory from 1 MiB to 261 KiB and peak live memory from 287 to 94 KiB.

One distant center can make the longest axis the worst one to scan.
Compare `column_outlier` with `column_moved`. Only the second case has
an overlap. At 1,000 centers the clear column with an outlier fell from
50.99 million instructions to 570 thousand and from 2.22 ms to 27 µs.
The scan can switch axes and project only the affected centers. With
one pair to move, instructions fell from 260.62 million to 1.11 million
and time from 14.97 ms to 78 µs. Calls fell from 46 to nine, requests
from 65.4 MiB to 102 KiB and peak memory from 34.5 MiB to 31 KiB.
Without the outlier, a clear column took 11 µs, up from 10 µs.

At 2,000 mixed-height boxes in one column the scan cut peak live memory
from 115 MiB to 78 KiB. Isolated pairs in a column can move independently
when their projected ranges stay apart. At 1,024 boxes that control fell
from 248 million instructions to 386 thousand. For groups of four at
the same size, proving that the projected ranges stay separate reduced
the cost from 388 million to 1.27 million instructions. Shuffling the
input brings sorting back into the cost.

For bands of eight boxes spaced 10.1 units apart, use a bound on
movement and rounding to check each cut. Limit comparisons across
the bands and verify that their final positions stay separate. At
1,024 boxes this cut 432.24 million instructions to 3.74 million and
30.37 ms to 298 µs. Calls fell from 159 to 81, requests from 141.5 MiB
to 949 KiB and peak memory from 31.4 MiB to 248 KiB. Four-box bands
stayed at 1.43 million instructions. Uncertain cuts or large groups
can still require quadratic storage for constraints.

To test one long band, cycle through three columns with 10.1 units
between rows. Skip boxes with no vertical rule between them. When
the origin moves, shift each member separately to preserve rounding.
Limit the number of visits and use the general solver if the scan
cannot prove clearance. Both compilers matched 46,000 drawings each.

Compare 1,024 boxes against `4f29679`. Times are in ms and memory
is in MiB. The last row splits the input into bands of 16 boxes.

| Band | Million instructions | Time | Calls | Requested | Peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| Three columns | 419.13 → 2.55 | 29.34 → 0.19 | 169 → 53 | 142.4 → 0.82 | 31.4 → 0.32 |
| Four columns | 349.15 → 3.08 | 25.57 → 0.27 | 167 → 57 | 118.4 → 0.81 | 27.2 → 0.32 |
| Rows 13.1 units apart | 432.06 → 2.79 | 32.98 → 0.24 | 167 → 57 | 142.2 → 0.81 | 31.4 → 0.30 |
| Separate bands | 5.77 → 5.75 | 0.45 → 0.46 | 87 | 1.6 | 0.42 |

For coincident boxes, the solver can project the pile directly if
all pairs move along one axis and their sizes along
that axis never increase. It checks rounding and whether separately
projected piles could interact before accepting the result.

At 512 boxes with fixed width and varying height, avoiding all pairs
cut 91.87 million instructions to 51 thousand and 6.83 ms to 2.75 µs
against `ce32fec`. Allocations fell from 79 to one, requested memory
from 17.8 MiB to 8 KiB and peak memory from 8.8 MiB to 8 KiB. Two
separate piles fell from 2.64 ms to 61 µs. A single uniform pile
took 3.29 µs, up from 2.92 µs.

When sizes arrive out of order, track the merged offsets and the largest
remaining box. Discard offsets that cannot affect the next merge. For 512
boxes with seven repeating heights, this cut 74 million instructions to
640 thousand and 4.61 ms to 69 µs. Calls fell from 84 to four, requests
from 17.7 MiB to 20 KiB and peak memory from 8.8 MiB to 12 KiB. The
uniform control still requested 8 KiB in one allocation.

Compare `pile_saw` with `pile_irregular` for 137 repeating heights
in two orders. Compare `pile_outlier` with `pile_outlier_first` to
move the tallest box between the ends. For 512 boxes the sawtooth
case fell from 74.11 million instructions to 566 thousand and from
4.27 ms to 135 µs against `7ab59d8`. Calls fell from 90 to 20,
requests from 17.7 MiB to 61 KiB and peak memory from 8.8 MiB to
48 KiB. One tall box at the end took 647 thousand instructions and
175 calls, up from 84 calls. At the front it took 51 thousand
instructions and one call.

At 16,384 boxes, the sawtooth case exposed repeated searches for
the occupied edge before each new member. After the first merge in
a row, reuse the maximum from the ranges skipped while looking for
the next target. Stop searching once the largest possible gap fits.
In an isolated comparison with `02769f3`, instructions fell from 19.94
to 17.80 million and time from 3.74 to 2.94 ms. Both runs made 20 calls, requested
1.9 MiB and peaked at 1.5 MiB. The irregular order fell from 23.09 to
21.20 million instructions. The tall box at the front stayed at 1.61
million.

All seven controls passed their instruction limits through 16,384
boxes. For the sawtooth case, roc-star fit a power of 1.07 for
instructions and 1.21 for time in isolation. In the full run it
measured 17.70 million instructions and classified time as n log n.
The range index uses linear space and at most
n log n work when it resolves the pile. All 300,000 generated cases
matched the previous coordinates bit for bit.

For decimal heights or gaps, use the largest center and width in a
range to bound how far the next box must move. Check individual boxes
where rounding could change the winning rule. At 512 boxes with decimal
heights against `c3e019e`, instructions fell from 70.35 million to
864 thousand and time from 4.13 ms to 103 µs. Calls fell from 92 to 18,
requests from 17.8 MiB to 65 KiB and peak memory from 8.8 MiB to 48 KiB.
With a gap of 0.1 the cost fell from 70.37 million to 862 thousand
instructions. Both checks passed through 16,384 boxes.

For piles that move on both axes, compare `pile_mixed` and
`pile_alternating`. The first cycles through seven sizes. The second
alternates tall and wide boxes. With few distinct sizes, queues can
identify which box merges next without storing every pair. At 512
boxes against `d5d7d42`, seven sizes fell from 58.89 to 1.46 million
instructions and 4.38 ms to 91 µs. Calls fell from 129 to 67, requests
from 9.9 MiB to 344 KiB and peak memory from 4.7 MiB to 113 KiB.
Alternating boxes fell from 46.8 million instructions to 343 thousand.
Both passed the instruction limit through 16,384 boxes.

Compare `pile_mixed_nine` with `pile_mixed_fifteen` through 4,096 boxes.
Per axis, the queues allow 128 probes per box and the table uses at most
32 bytes per box. At 512 boxes with nine sizes against `c3e019e`,
instructions fell from 58.22 to 1.64 million and time from 4.01 ms to
98 µs. Calls fell from 134 to 69, requests from 9.8 MiB to 354 KiB and
peak memory from 4.7 MiB to 116 KiB.

After a horizontal move, compare the nearest columns and their widest
boxes to rule out interactions. Independent columns can then be solved
one at a time in stable input order. At 512 adjacent boxes, instructions
fell from 49.85 million at `7757b91` to 1.71 million and time from
2.75 ms to 123 µs. Calls fell from 149 to 74, requests from 12.4 MiB to
528 KiB and peak memory from 5.9 MiB to 215 KiB. With shuffled inputs,
the same change reduced 80.54 million instructions to 1.78 million.

Shifting alternate rows by one unit links neighboring columns. For
equal boxes in row order, a running maximum can skip earlier rules
when one block absorbs the rows. At 512 boxes this reduced 78.76 million
instructions to 1.85 million and 4.85 ms to 139 µs. Calls fell from 149
to 73, requests from 14.1 MiB to 523 KiB and peak memory from 6.8 MiB
to 215 KiB. All eight column checks passed through 16,384 boxes.

For unequal heights in shuffled order, bound the next possible overlap
using the tallest box. Evaluate surviving pairs with their own heights
to preserve rounding. At 512 boxes, the shuffled mixed case fell from
80.72 million instructions at `173c7ae` to 2.17 million and 5.90 ms to
161 µs. Calls fell from 166 to 87, requests from 12.5 MiB to 556 KiB
and peak memory from 5.9 MiB to 215 KiB. The ordered case stayed at
1.71 million instructions. Equal heights in shuffled order rose from
1.78 to 1.85 million.

A partial final row can link otherwise independent columns. For equal
boxes on aligned rows, share the offsets of the complete rows and
replay the last merges in source order. Each merge can change only
the links at its two ends. Revisit those links in the same order
as a full pass. At 1,032 boxes in 17 columns the cost fell from
51.51 to 2.99 million instructions and from 3.14 ms to 215 µs. Calls
fell from 275 to 100, requests from 8.8 MiB to 816 KiB and peak memory
from 3.0 MiB to 242 KiB. With 16 columns, instructions fell 3% but
calls rose from 83 to 99.

At 512 boxes in three columns, instructions fell from 44.90 million
to 1.47 million and time from 2.66 ms to 118 µs. Calls fell from 250
to 71, requests from 8.3 MiB to 433 KiB and peak memory from 3.6 MiB
to 154 KiB. The two-column control stayed at 1.71 million instructions.
The variable-width check reaches 4,096 columns and 18,432 boxes.
More complex merges and exhausted budgets can still lead to pairwise
work.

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

In a radial layout, each node outside the center has an inward neighbor.
One outward pass fixes the median order for every ring. A further pass
would use the same keys. Rotate each deeper ring to center the range of
angular differences to its inward neighbors. A lone outer node with one
inward neighbor then continues the same ray.

Across 1,024 generated trees, total crossings fell from 12,229 to 1,856.
818 trees improved and 11 worsened. On 1,024 graphs with extra links,
crossings fell from 44,727 to 42,619. 550 improved and 357 worsened.
The comparison used 5 to 44 nodes, varied dimensions, both windings
and automatic or explicit roots. All component assignments, hop counts
and radii were preserved. Use the incident example to check both roots.

At 12,000 nodes, roc-star measured 66.55 to 21.93 million instructions
and 3.98 to 1.60 ms for a binary tree. Allocation calls fell from
108,800 to 12,300 and requests from 12.6 to 5 MiB. Repeated copies
of the incident graph fell from 69.06 to 33.78 million instructions
and 4.35 to 2.55 ms. Both graphs and the path and star controls passed
the linear instruction limit from 1,200 to 12,000 nodes.

For circular placement, two adjacent hubs expose the cost of comparing
every neighbor of one hub with every neighbor of the other. Indexing the
moving hub's neighbors in cyclic order reduced the cost at 2,000 nodes
from 27.16 to 5.61 million instructions and from 1.59 ms to 412 µs.
That took one extra allocation and 8,008 more requested bytes. Peak
live memory stayed at 228,023 bytes. The single-star control rose from
4.31 to 4.37 million instructions. Compare the shuffled and parallel
cases to check how the index handles ties and unsorted neighbors.

The shuffled two-hub case at 2,000 nodes fell from 5.78 to 2.80
million instructions and from 444 to 225 µs against `88a33cf`.
Indexing dense neighborhoods by endpoint cut calls from 4,026 to 21,
requested memory from 717 to 486 KiB and peak memory from 223 to
172 KiB. Sparse neighborhoods can still require sorting.

The collision controls use distinct pairs whose old hash keys all
select slot zero. Circular, radial, force, stress, constrained and
orthogonal layouts now share one endpoint index. At 2,048 edges over
8,192 nodes, grouping alone fell from 60.01 million instructions to
226 thousand and from 3.32 ms to 17 µs against `92ce1f3`. Calls fell
from six to four. Requested and peak memory rose from 164 to 176 KiB.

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
pairs or all pairs overlap. A small cell table checks nearby boxes
first. Its size is bounded by four entries per box and the pass stops
after 24 candidate checks per box on average. On a fractional grid,
slightly wider cells keep close pairs in the same or adjacent cells
despite rounding. At 2,000 boxes this cut 2.55 million instructions
to 1.39 million and 121 to 87 µs. Calls stayed at two and requests
and peak memory both fell from 46.9 to 19.6 KiB. The exact grid rose
from 1.43 to 1.51 million instructions.

Crowded groups of unequal boxes can still be counted together when
the nearest or most distant centers settle every comparison. Split
ambiguous groups by coordinate or size. Compare the two decimal
clusters with `decimal_touch`, where the widths decide whether each
cross-group pair is too close. At 2,000 boxes this case fell from
59.40 million instructions at `173c7ae` to 494 thousand and 2.32 ms
to 28 µs. Calls rose from three to six, requests fell from 62.5 to
49.2 KiB and peak memory stayed at 46.9 KiB. All four decimal cases
passed through 16,000 boxes. Mixed sizes with rounded coordinates can
still require pairwise work if the bounds stay ambiguous.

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

For one chord per route, test whether the endpoints form a convex
polygon with enough separation to trust orientation signs. Count chords
whose ends alternate around the boundary. Closing all chords at a vertex
before counting excludes shared endpoints. At 2,000 diameters the cost
fell from 127.49 to 3.34 million instructions and 7.59 ms to 256 µs.
Calls rose from six to 13, requests from 141 to 469 KiB and peak memory
from 125 to 266 KiB. The parallel control still needs no allocation.
The perimeter sweep uses linear space and takes at most n log n time.

For sparse diagonals, compare small groups that cross with an entire
strip whose endpoints reverse order. At 2,000 segments, pruning distant
pairs reduced the first case from 70.08 million to 457 thousand
instructions and from 3.57 ms to 26 µs. Both runs made two allocations
and peaked at 78 KiB. The strip can use endpoint order even on a
fractional grid when the arithmetic is exact. Arbitrary segments with
overlapping bounds can still require all pairwise tests. Preserve the
rounded orientation signs when testing nearly collinear segments.

For overlapping diagonals on an exact grid, group parallel segments
by direction. With up to four directions, projecting each pair of
groups onto two axes lets the horizontal and vertical sweep count
crossings. At 2,000 shuffled segments this cut 69.42 million instructions
to 1.30 million and 4.35 ms to 108 µs. Calls fell from ten to five,
requests from 391 to 172 KiB and peak memory from 266 to 172 KiB.
The sparse control stayed near 23 µs.

With more directions, look for a strip that all segments cross.
Compare adjacent lines outside the strip until the shorter one ends.
Check the neighbors that meet when it drops out, too. If these checks
establish that all crossings lie inside, count reversals between the
two sides. Ambiguous projections or exterior crossings can still
require pairwise tests.

At 500, 1,000 and 2,000 lines in 16 directions this reduced 5.64,
21.59 and 84.07 million instructions to 0.75, 1.52 and 2.97 million.
At 2,000 lines, time fell from 5.08 ms to 176 µs, calls from 20 to
16, requests from 610 to 297 KiB and peak memory from 266 to 172 KiB.
The four-direction and disjoint controls stayed at 3.32 million and
618 thousand instructions. Counts matched pairwise tests on 100,000
generated inputs.

When node widths stagger the ports, first check that the lines keep
their vertical order up to the strip they all cross. If so, count
pairs that reverse order across that strip. At 2,000 lines this cut
91.22 million instructions to 2.34 million and 6.15 ms to 135 µs.
Calls fell from 25 to 13, requests from 663 to 266 KiB and peak
memory from 344 to 156 KiB. Aligned ports stayed near 54 µs.

When several lines share a port, verify every line against the
midpoints between neighboring ports. Order tied starts by the far
ends so that the lines sharing a start contribute no crossings.
At 2,000 shuffled lines this reduced 108.68 million instructions to
3.14 million and 14.07 ms to 202 µs. Calls fell from 28 to 16,
requests from 710 to 286 KiB and peak memory from 344 to 156 KiB.
With distinct starts and finishes the extra checks cost 4% more
instructions. The aligned horizontal control stayed at 1.09 million.
For vertical lines with aligned ports the same count fell from
75.84 to 2.57 million instructions.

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
