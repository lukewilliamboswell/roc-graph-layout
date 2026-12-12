# Performance hypotheses to investigate

## Placement and routing of independent subgraphs

The generated input `LayeredFlowFuzz.diagram([10, 42], n)` repeats one
diagram 8, 16 and 32 times. Roc 0.1.0 on Apple Silicon ran each phase
with roc-star 0.10.0 and `--opt=speed --debug` on 12 December 2026.
The phase controls measure placement with no routing, and root routing
after placement and child routing. Each control starts from an ordered
model. The combined test runs both phases on every graph.

| Phase | Version | Time (ms) | Instructions (millions) | Allocation calls | Requested (MiB) | Peak live (KiB) |
|---|---|---:|---:|---:|---:|---:|
| Placement | Before | 1.08 / 2.61 / 6.23 | 11.61 / 25.68 / 62.29 | 6,436 / 12.7k / 25.3k | 4.4 / 16.5 / 63.6 | 263 / 524 / 1,024 |
| Placement | After | 1.66 / 3.42 / 8.44 | 11.21 / 22.18 / 44.92 | 7,298 / 14.5k / 28.8k | 0.85 / 1.7 / 3.4 | 304 / 606 / 1,229 |
| Root routing | Before | 0.617 / 1.91 / 5.96 | 6.78 / 18.90 / 60.70 | 2,775 / 5,333 / 10.4k | 0.51 / 1.1 / 2.3 | 236 / 472 / 943 |
| Root routing | After | 0.518 / 1.12 / 2.81 | 4.22 / 8.16 / 16.76 | 2,781 / 5,339 / 10.4k | 0.52 / 1.1 / 2.4 | 236 / 472 / 943 |
| Combined | Before | 2.12 / 5.51 / 13.69 | 21.93 / 51.71 / 136.54 | 12.7k / 25.1k / 49.8k | 4.8 / 16.7 / 62.0 | 327 / 651 / 1,331 |
| Combined | After | 2.59 / 5.19 / 10.80 | 19.35 / 38.38 / 77.49 | 13.6k / 26.9k / 53.3k | 1.5 / 3.0 / 6.3 | 368 / 733 / 1,434 |

The placement profile confirmed repeated allocation of diagram-sized
arrays for each subgraph. Small subgraphs now use local node, port and
edge indices. This costs more allocation calls and peak memory, but the
requested bytes grow with the subgraph sizes. Timings varied by 19% in
the placement run. The measurements support a reduction in requested
bytes and instructions, with no reliable placement speedup.

Routing now compares only segments that can affect each other. Dense
overlapping spans can still require all pairs. A fourth rung at 64 copies
took 155.02 million instructions and requested 13.5 MiB. The four-point
fit classified instructions and allocation calls as linear, elapsed time
as n log n and requested bytes as n^1.10. These data cover this input
family only.

On `nightly-2026-12-12-a6ebb0e` the four sizes requested 1.8, 4.2,
10.7 and 30.5 MiB. Instruction counts remained linear, but requested
bytes grew faster. Keep the compiler version with every comparison.

Repeat the combined test at all four sizes with the committed workload.

```sh
roc build --opt=speed --debug package/bench_flow.roc --output=flow-bench
./flow-bench bench 'place and route independent copies' --agent
```

## November 18 benchmark startup migration (2026-11-19)

Hosted Linux completed all 38 DEV fuzz campaigns, then the first benchmark
smoke process (`tree_tidy one_call generated star 100 0`) exited with SIGSEGV.
This failure must not be attributed to graph complexity without a startup control.
`benchmarks/probe_host.roc` separates argument entry (`entry`) from a zero-work
measurement (`measure`); both execute natively on macOS, and the latter records
zero allocation calls, reallocations and requested bytes.

Two independent host defects were corrected first: an uninitialized backing
element count (its new Zig regression failed before the fix), and compiling
Linux host objects for GNU while linking a musl runtime. Neither correction
removed the Linux crash, so both were refuted as its explanation. Cross-built
x64 DEV/LLVM disassembly also passes the string-return output pointer in the
expected C ABI registers; no hosted-return compiler bug was established.

The pinned compiler's [platform contract](https://github.com/roc-lang/roc/blob/a520eed/docs/langref/modules.md)
requires PIE executables and self-relocating Linux startup. Both cross-built
controls are ELF static PIE. Our vendored template still selected ordinary
`crt1.o`; the current upstream template and published basic-cli 0.28.1 select
musl's relocating `rcrt1.o`. The benchmark manifest now selects `rcrt1.o` with
matching verified musl runtimes for both declared Linux architectures. Exact
input hashes, source release and licenses are in `benchmarks/platform/PROVENANCE.md`.
PIE/ASLR remains enabled; this is an enduring compiler-contract migration.

The corrected x64 DEV/LLVM and ARM64 DEV controls cross-build. Native confirmation
belongs to the ordinary Linux `blueprint run check`, retaining all smoke cases
and telemetry assertions. No benchmark is skipped and no backend is substituted.

## November 18 migration: flow layering allocation finding (2026-11-19)

The November 18 regular compiler and roc-fuzz 0.6.2 find a native DEV cost
failure for `fuzz_layered_phase_layering` with bytes `[10, 10, 3, 8]`.
The original 8-to-32-copy bound is `large <= 8 * small + 8192`.
The measurements below use that bound; the temporary release allowance is
recorded separately below.
The first failing seeded run measured 28,159 `roc_alloc` and 1,312
`roc_realloc` calls versus 536,552 and 8,165. The old counter included both;
the migration preserves that sum (29,471 versus 544,717 calls).
A guarded sorting fast path now fixes this witness: layers with complete authored
order, or previous-layer source keys consistent with authored order, use the same
stable merge ordering without constructing a transitive relation table. The general
stateful comparator remains for mixed or conflicting orders. Skipping already-set
relation flags is also retained; it avoids a no-op copy without changing bits.

Controlled native measurements of the same diagram at three sizes, with
preparation measured separately and a zero-work `nodes.len()` control:

| Backend | Copies | roc_alloc calls | roc_realloc calls | Requested bytes | Peak live bytes |
|---|---:|---:|---:|---:|---:|
| SPEED | 8 | 6,104 | 1,312 | 1,051,034 | 445,552 |
| SPEED | 16 | 12,840 | 3,210 | 3,937,091 | 792,520 |
| SPEED | 32 | 26,898 | 8,163 | 26,696,038 | 1,785,424 |
| DEV | 8 | 28,156 | 1,311 | 3,320,617 | 434,416 |
| DEV | 16 | 106,843 | 3,211 | 14,399,835 | 945,664 |
| DEV | 32 | 536,549 | 8,164 | 83,429,173 | 2,161,912 |

Peak live bytes include memory live at region entry. Requested bytes are
cumulative traffic. The zero-work control records zero allocations and requested
bytes at all three sizes. SPEED whole-process measurements, including startup and
reporting, span 24–40 ms (three runs per size); they do not establish phase
throughput. The complete models at all three sizes were saved for exact comparisons.

Phase attribution narrows DEV allocation calls to `sort_by_model_order`:
21,704 of 28,159 calls at 8 copies and 94,009 of 106,846 calls at 16 copies.
Instrumenting every subphase at 32 copies exceeds roc-fuzz's region capacity;
that instrumented observation is invalid and is not used as evidence.
Replacing the immutable phase handoff chain by a local variable was refuted as a
fix: counts and model bytes are identical. Skipping unchanged relation-bit writes and batching row unions also leaves the
original counts and model bytes identical, including a clean `--no-cache` build.
Those experiments were removed. This does not establish a compiler root cause.

The exact input passes against pre-upgrade source `4155b8b` with the October 23
compiler and roc-fuzz 0.4.3. It fails against the current source with the November
18 compiler and that same old fuzz host, measuring the same 29,471 versus 544,717
allocation-plus-reallocation calls. This rules out the new measurement platform
as the cause. `package/measure_flow_layering.roc` preserves the three-size
optimized/DEV reproduction with separate preparation and zero-work controls. Local raw reports, exact snapshots, controls and the
standalone investigation app are retained under `/tmp/graph-flow-*` and
`/tmp/graph-fuzz-validate2/`; these are diagnostics, not a committed baseline.


The final phase measurements after the guarded sort (same native compiler,
three sizes, complete captures) are:

| Backend | Witness | Copies | roc_alloc | roc_realloc | Requested bytes | Peak live bytes |
|---|---|---:|---:|---:|---:|---:|
| SPEED | copies | 8 | 4,131 | 1,037 | 663,002 | 445,552 |
| SPEED | copies | 16 | 8,196 | 2,047 | 1,014,123 | 792,520 |
| SPEED | copies | 32 | 16,319 | 4,056 | 2,521,238 | 1,785,424 |
| SPEED | mixed | 8 | 3,827 | 844 | 441,651 | 306,008 |
| SPEED | mixed | 16 | 7,728 | 1,924 | 1,896,966 | 741,528 |
| SPEED | mixed | 32 | 15,335 | 4,200 | 6,411,427 | 1,573,056 |
| DEV | copies | 8 | 10,945 | 1,036 | 1,266,377 | 434,416 |
| DEV | copies | 16 | 21,743 | 2,048 | 2,631,123 | 945,664 |
| DEV | copies | 32 | 43,321 | 4,057 | 5,868,141 | 2,161,912 |
| DEV | mixed | 8 | 13,182 | 844 | 1,447,387 | 314,672 |
| DEV | mixed | 16 | 44,098 | 1,922 | 5,489,557 | 629,712 |
| DEV | mixed | 32 | 154,816 | 4,199 | 21,230,459 | 1,520,504 |

The second witness, `[43, 10, 10]`, still takes 14,026 allocation-plus-reallocation
calls at 8 copies and 159,015 at 32 in DEV, exceeding the unchanged bound
`8 * 14,026 + 8192 = 120,400`. Its optimized allocation-call growth is near linear;
requested bytes are still superlinear. This is the open compiler-cost finding
[roc-lang/roc#13214](https://github.com/roc-lang/roc/issues/13214), not an accepted baseline or a claimed allocation fix. The measure app includes both witnesses and zero-work controls;
its DEV controls allocate zero bytes (they release one temporary closure).

All 71 deterministic native full-model comparisons, including empty, ascending,
reverse, equal-key and scrambled producer inputs, are byte-identical to the
original stateful sort. The original and mixed witnesses also retain exact
full-model snapshots at all three sizes. Comparator tests retain the general
implementation as an oracle for both fast paths, including duplicate authored
orders and missing source metadata. The two witnesses are permanent fuzz examples;
the geometry and leak assertions remain unchanged. The target-specific temporary
allocation allowance below is the only growth-limit change.

The public grouped-flow benchmark retains practical 24-, 48- and 96-node
`model_order` rungs plus a zero-work control in `benchmarks/cases/scale.jsonl`.
Those public one-call costs include preparation, ordering, placement and routing,
so they must not be presented as isolated layering measurements.

Native optimized public one-call measurements after the fix (three fresh-process
samples per size, November 18 compiler, same host) are:

| Nodes | Median elapsed | roc_alloc | roc_realloc | Requested bytes | Peak live bytes |
|---:|---:|---:|---:|---:|---:|
| 24 | 42.31 ms | 24,010 | 4,052 | 7,805,579 | 876,424 |
| 48 | 78.80 ms | 47,517 | 7,878 | 25,247,608 | 1,923,784 |
| 96 | 469.36 ms | 94,293 | 15,423 | 87,805,059 | 4,133,896 |

All 18 public samples completed. The three zero-work sizes record zero allocation
calls and requested bytes. Runtime samples were collected alongside other compiler
checks, so use their timing only as a practical completion check, not a controlled
speedup comparison. Cumulative requested bytes in the complete layout remain
superlinear; the phase fix does not claim to remove all package scaling costs.



## Temporary release allowance for roc-lang/roc#13214 (2026-11-19)

TODO: https://github.com/roc-lang/roc/issues/13214 — restore the layering
fuzz target's `within` implementation to `LayeredFlowFuzz.within_bound`, the
original `8 * small + 8192` limit, once the upstream allocation fix passes the
retained inputs and the seeded campaign. Keep the regression cases and native
scale controls when removing this workaround.

At the user's request, `package/fuzz_layered_phase_layering.roc` temporarily
allows `13 * small + 8192` combined allocation/reallocation calls for its
8-versus-32-copy comparison. The shared bound and all other fuzz targets stay
at their original limits. This target uses the allowance for both DEV and LLVM
builds; it is a release tolerance, not a new linear-cost claim or a compiler fix.
Geometry, deterministic output, source alignment, leak checks, the 200-input
budget, fixed seed and fresh-corpus policy are unchanged. No baseline is accepted.

The 12x trial passes the first two retained examples, then fails at execution
128 of the fresh seed-1 campaign on bytes `[254, 197, 254, 10]`: 190,689 calls
at 32 copies against 14,841 at 8 copies. The old limit is 126,920; 12x allows
186,284 and still fails; 13x allows 201,125. The new case is retained as
`mixed-layer-order-dense` with a permanent geometry/determinism expect. Both
13x trials complete 200 inputs, including the final fresh corpus with all three
retained examples. Hosted validation must also pass before a compatible release
is published.

Reversion must run all three retained examples and the fresh 200-input seed-1
campaign with the original bound. Recheck DEV and optimized native measurements
at the three preserved sizes, exact model output, and the comparator regressions
before removing the related guarded-sort/unchanged-write workarounds. Their
implementation sites also carry issue-linked TODOs.


## Mermaid theme and messy-label baseline (2026-10-28)

Native optimized measurements on macOS arm64 with
`nightly-2026-10-26-3c0fffe`, using the vendored allocation-counting platform.
`package-mermaid/measure_diagrams.roc` constructs a chain with extra forward
dependencies and long node/edge labels before starting measurement. Each row
below is one fresh process, so timings are indicative rather than a statistical
comparison. Requested bytes are cumulative allocator traffic, not RSS.

| Path | Nodes | Time | Allocation calls | Requested bytes | Peak extra bytes |
|---|---:|---:|---:|---:|---:|
| zero work | 12 | 0.001 ms | 0 | 0 | 0 |
| parse only | 12 | 2.12 ms | 245 | 104,266 | 26,651 |
| recorded Mermaid sizing/drawing | 12 | 61.38 ms | 51,030 | 4,409,847 | 137,445 |
| recorded Mermaid sizing/drawing | 24 | 313.56 ms | 154,459 | 13,343,005 | 301,333 |
| recorded Mermaid sizing/drawing | 48 | 1,316.80 ms | 519,581 | 45,320,230 | 631,037 |
| themed sizing/drawing | 12 | 44.66 ms | 51,178 | 4,365,735 | 137,735 |
| themed sizing/drawing | 24 | 321.50 ms | 159,770 | 13,618,745 | 301,923 |
| themed sizing/drawing | 48 | 1,884.92 ms | 538,160 | 46,285,978 | 632,227 |

The themed path changes wrapping and line spacing, so it intentionally changes
geometry and is not a performance optimization. The recorded comparison path
retains its original defaults. A repeated 12-node recorded-path control in the
second executable measured 61.56 ms with identical allocator traffic.

The controls narrow the superlinear growth to work after parsing; they do not
identify a particular layout, text-measurement or drawing phase as its cause.
No speedup claim is made. Keep these three practical sizes when investigating
the new path; existing scale ladders in `benchmarks/cases/scale.jsonl` remain
unchanged. Further phase-level controls are needed before changing a hot loop.

Reproduce with `roc build --opt=speed package-mermaid/measure_diagrams.roc
--output=/tmp/measure-diagrams`, then run `/tmp/measure-diagrams draw 12`,
`themed 12`, `parse 12`, or `zero 12`; repeat the drawing paths at 24 and 48.
These measurements precede the final per-shape padding and rounded-attachment
corrections and do not measure the public SVG serialization/view-bounds pass.

These are investigation leads, not established root causes. Each hypothesis is
backed by allocation telemetry from the performance harness and points to code
whose behavior could explain the observation. Confirm or reject a hypothesis
with a focused benchmark before changing the implementation.

The measurements below were taken on macOS arm64 from commit `713c912`, using
the pinned 2026-08-13 Roc nightly, an optimized (`--opt=speed`) benchmark
binary, and one fresh process per sample. Times are useful for scale trends but
will vary by machine. Allocation counts and requested-byte growth are the more
important signals here.

## Routing-quality pipeline control (2026-08-14)

Native optimized `route run generated disjoint` measurements after flexible
portal assignment, bounded joint sweeps, and lane nudging:

| edges | elapsed | allocation calls | requested bytes | peak extra bytes |
|---:|---:|---:|---:|---:|
| 100 | 7.0 ms | 717 | 2.62 MB | 30.8 KB |
| 300 | 31.5 ms | 2,117 | 31.4 MB | 83.6 KB |
| 1,000 | 233.9 ms | 7,017 | 371.3 MB | 279.6 KB |

The disjoint control confirmed bounded live memory and roughly linear
allocation-call growth, but cumulative requested bytes remain superlinear.
Replacing per-endpoint side-bucket reconstruction with flat node-side count and
rank tables reduced the 1,000-edge control from 9,015 to 7,017 allocation calls
and from 250.8 ms to 233.9 ms; it did not materially change requested bytes.
That narrows the remaining traffic to repeated route/segment list construction,
including the current lane peer scans, rather than portal counting. A future
phase-level control should isolate nudging from visibility routing before naming
the dominant source.

## Reproducing the measurements

Put the Roc nightly under investigation on `PATH` as `roc` (the measurements
above used `nightly-2026-08-13-2fdd90e`), build the harness by running its
smoke suite, then invoke the cached binary directly:

```sh
blueprint run bench -- smoke --output benchmarks/results/investigate-smoke
export BENCH=benchmarks/.cache/layout-bench
```

Every direct invocation prints one JSON object. The fields used below are:

- `elapsed_ns`: time between the explicit measurement markers;
- `alloc_calls` and `realloc_calls`: calls through the Roc allocation boundary;
- `bytes_requested`: total bytes requested, including repeated allocation and
  reallocation of storage that is later released; and
- `peak_extra_bytes`: maximum additional live bytes during the measured region.

Run every size in a fresh process, as these loops do. Repeat a ladder when
comparing elapsed time. Allocation telemetry should be deterministic for an
identical binary and input. Do not interpret `bytes_requested` as RSS.

Some ladders below are intentionally not yet in `benchmarks/cases/scale.jsonl`.
That is not because they are unimportant: their current growth makes the
larger rungs too slow or memory-intensive for a routine scale run. Direct
commands document bounded reproductions while the hypotheses are open.

Follow-up: after improving an affected implementation, add successively larger
rungs to `scale.jsonl`. Start with sizes that complete reliably under the case
timeout, retain at least three sizes so the empirical exponent is meaningful,
and extend toward the committed targets only as each preceding rung becomes
practical. A timeout should stop later cases in the same series rather than
making normal benchmark runs unusable.

## H1: Force refinement loses unique ownership of node-sized lists

**Status (2026-08-14): narrowed and mitigated.** Focused rewrites of the
spring accumulator and position construction did not materially change
requested bytes, refuting those two suspected call sites. The dominant alias
was in `Quadtree.insert_at`: `List.set(...) ?? cells` retained the pre-update
flat cell store through recursive insertion and forced repeated copies. Using
an unreachable empty fallback preserved geometry while reducing the 3,000-node
star from 2,395,816,472 to 148,846,040 requested bytes (93.8%).

A phase benchmark then showed quadtree construction itself requested only
1,229,192 bytes at 3,000 nodes and 4,506,984 at 10,000. The remaining quadratic
traffic came from component position write-back: `acc.set(...) ?? acc` copied
the global position list for every member. Its index is proven in bounds, so an
unreachable empty fallback removes that alias. Together the fixes reduce the
3,000-node star to 4,822,040 requested bytes and about 14 ms, and the 10,000-node
star to 17,145,952 bytes. Allocation remained deterministic and the native
smoke suite passed. This confirms the general ownership mechanism, but narrows
it away from the originally suspected spring and iteration-position folds.

**Hypothesis.** A force refinement iteration repeatedly copies one or more
node-sized lists. In particular, the position fold both captures the original
`positions` list and threads `st.positions`, while the spring fold performs two
`List.set` operations per edge. One of these patterns may prevent unique
in-place updates.

**Observation.** One iteration on star graphs kept allocation-call growth close
to linear but made requested bytes approximately quadratic. At 3,000 nodes it
requested about 2.28 GB while peak extra storage was only about 2.4 MB. Stress
layout on a path is a useful control: at 10,000 nodes it made 22 allocation
calls and requested about 2.1 MB.

**Reproduce.** `place_prepared` excludes force preparation, and the harness
sets `max_iterations` to 1:

```sh
for n in 100 300 1000 3000; do
  "$BENCH" force place_prepared generated star "$n" 1
done

for n in 100 300 1000 3000 10000; do
  "$BENCH" stress place_prepared generated path "$n" 1
done
```

**Evidence that would support it.** Force `bytes_requested` grows near `n^2`
while `alloc_calls` and `peak_extra_bytes` remain near-linear. A microbenchmark
of position integration or spring accumulation should localize which list is
copied. Refute it if isolated folds request only linear bytes and another phase
accounts for the growth.

Relevant code: `package/ForceLayout.roc`, especially `one_iteration`,
`spring_disp`, the position fold, and `coincides`.

## H2. Separating equal boxes at one center

The general solver creates one constraint per overlapping pair. For equal
boxes at one center its merge order reduces to a growing prefix and one
more box. `Overlap.remove` now repeats those additions in order without
constructing the pairs. It falls back to the general solver for mixed
inputs and whenever rounding invalidates a merge or a clearance check.

The vertical control used 320, 640 and 1,000 boxes on Apple Silicon with
Roc 0.1.0 and `--opt=speed`. The empty control took 0–14 µs with no
allocations. At this scale the new timings are near the measurement floor.

| Measurement | Before | After |
|---|---:|---:|
| Time (µs) | 24,506 / 191,107 / 989,486 | 5 / 7 / 9 |
| Calls including reallocations | 357 / 680 / 1,043 | 1 / 1 / 1 |
| Requested bytes | 3,541,848 / 13,607,408 / 48,621,896 | 5,128 / 10,248 / 16,008 |
| Peak live bytes | 1,308,997 / 5,127,724 / 20,298,754 | 33,869 / 58,100 / 95,306 |

The native comparison against the original solver matched all 2,592
cases, including ties, fractional sizes and large translations. Use
`overlap-pileup` in the scale suite for repeated measurements and the
`overlap pileup` roc-star workload to check linear growth.

## H3: Pack copies the growing placement list

**Status (2026-08-14): refuted and resolved.** The placement accumulator keeps
unique ownership; after the actual fix, a 10,000-box run performs only three
allocation calls. The triangular allocation count came from sorting instead:
equal boxes are mapped in ascending source-index order, which already matches
Pack's deterministic comparator, and the built-in first-pivot quicksort took
its quadratic worst case. A linear sortedness check now bypasses sorting for
canonical input while retaining it for arbitrary box orders. At 3,000 boxes
this reduced the native case from 21.2 seconds, 4,501,502 allocation calls, and
736,516,720 requested bytes to 0.13 ms, 3 allocation calls, and 508,664 bytes.
The new 10,000-box case completes in 0.31 ms with 1,576,120 requested bytes.

**Hypothesis.** `state.placements.append(...)` inside the record-valued fold is
not retaining unique ownership, causing a copy of the growing placement list
for each box.

**Observation.** At 1,000 equal boxes, Pack made about 500,502 allocation calls,
requested about 76 MB, and took 282 ms. The allocation count is strikingly
close to a triangular `n^2 / 2` pattern.

**Reproduce.** The 3,000-box case may take several seconds:

```sh
for n in 100 300 1000 3000; do
  "$BENCH" pack run generated equal "$n" 0
done
```

`compound` provides a useful comparison because its row-placement path does
not exhibit the same growth at smoke scale:

```sh
for n in 100 300 1000; do
  "$BENCH" compound run generated equal "$n" 0
done
```

**Evidence that would support it.** Allocation calls remain close to a
triangular sequence, and an isolated accumulator reproduces it. Refute it if
sorting or index-aligned result construction, rather than `append`, accounts
for the calls.

Relevant code: the `placed` fold in `package/Pack.roc`.

## H4: Deep tree contours cause quadratic memory traffic

**Status (2026-08-14): confirmed and resolved.** Two depth-proportional copies
compounded on chains. Every unary ancestor rebuilt both child contour lists,
and the downward pass recursed from inside a one-item child fold that retained
the prior growing output accumulators. Contours are now persistent spines:
unary parents prepend one entry while sharing the child tail, and multi-child
parents apply a lazy shift instead of mapping every depth. Unary flattening has
a direct tail path. Validation and bottom-up placement also use explicit flat
work lists, removing the separate native-stack failure on deep inputs; the
benchmark chain fixture is built leaf-first for the same reason. At 320 nodes,
tidy requested bytes fell from 7,796,608 to 204,856. Growth remains linear
through 10,000 nodes (6,955,368 bytes), and both tidy and radial layouts now
complete the 100,000-node chain target natively in under 1.1 seconds with
83–88 MB requested. Star geometry and the existing tree fuzz contract pass.

**Hypothesis.** Tidy placement materializes a contour proportional to subtree
depth at every ancestor. A chain therefore retains and reconstructs contours
of lengths `1 + 2 + ... + n`; radial tree layout inherits the same placement
phase. The recursive representation may present a separate stack-depth risk at
the committed 100,000-node scale.

**Observation.** On tidy chains, doubling from 80 to 160 to 320 nodes increased
requested bytes from about 0.52 MB to 1.95 MB to 7.44 MB. Radial tree chains
showed nearly identical requested-byte growth. Tidy stars, in contrast, showed
linear allocation counts and requested bytes through 10,000 nodes.

**Reproduce.** Keep the chain ladder modest until recursion and allocation
growth are addressed:

```sh
for n in 20 40 80 160 320; do
  "$BENCH" tree_tidy one_call generated chain "$n" 0
done

for n in 20 40 80 160 320; do
  "$BENCH" tree_radial one_call generated chain "$n" 0
done

for n in 100 300 1000 3000 10000; do
  "$BENCH" tree_tidy one_call generated star "$n" 0
done
```

**Evidence that would support it.** Chain `bytes_requested` grows about 4x per
doubling while the star control remains linear. Heap or call-site profiling
should point to contour `map`/`concat` construction. A threaded-contour
prototype should make the chain nearly linear before attempting 100,000 nodes.

Relevant code: subtree placement and contour merging in `package/Tree.roc`.

## H5: Layer transpose repeatedly rebuilds quadratic crossing data

**Status (2026-08-14): confirmed and mitigated.** Transpose polishing counted
every edge pair in both neighboring gaps before and after every candidate
swap. It now computes the exact before/after delta using only the two swapped
nodes' incident edges and constructs the swapped layer only when that delta is
an improvement. The reversed fixture exposed a second independent cost: its
median scores are reverse-sorted, which is the quadratic case for Roc's
first-pivot `List.sort_with`. Median sweeps now retain ascending scores, reverse
descending scores, and call the general sort only for unordered scores.

On the pinned native compiler, the 800-node case fell from 1.86 seconds and
340,843,007 requested bytes immediately before this change to 1.17 seconds and
53,880,543 bytes. All layered and layered fuzz tests, plus the native smoke
suite, pass. Other layered phases still make the overall bands ladder grow
quadratically; this change specifically removes the repeated full crossing
rebuild identified by H5. A bounded 200/400/800/1,000-node ladder replaces the
premature 10,000-node rung in the scale suite.

**Hypothesis.** `crossings_between` constructs full position and edge-pair
lists and performs a pair scan. `transpose_layer` invokes it before and after
each adjacent swap for both neighboring layer gaps, multiplying both work and
temporary allocation.

**Observation.** On reversed two-layer bands, doubling from 200 to 400 to 800
nodes increased requested bytes from about 10.4 MB to 40.6 MB to 170.7 MB.
Runtime increased from about 66 ms to 331 ms to 1.76 seconds.

**Reproduce.** The 800-node case takes around two seconds on the reference
machine:

```sh
for n in 50 100 200 400 800; do
  "$BENCH" layered one_call generated bands "$n" 0
done
```

**Evidence that would support it.** Requested bytes grow approximately
quadratically and profiles show repeated allocation in `crossings_between`
during transpose polishing. An incremental swap-delta implementation should
remove repeated full pair-list construction.

Relevant code: `crossings_between`, `transpose_layer`, and ordering sweeps in
`package/Layered.roc`.

## H6 and H7. Circular swaps and disconnected radial layouts

Roc 0.1.0 on Apple Silicon, 12 December 2026. The table gives the median
of three native `--opt=speed` runs at 250, 500 and 1,000 nodes. Each series
uses the same generated inputs, seed zero and the same measurement host.
Reading just the input length took zero measured microseconds and made no
allocations at all three sizes. Other work on the machine can affect timing.

| Fixture | Version | Time (µs) | Allocations + reallocations | Requested bytes | Peak live bytes |
|---|---|---:|---:|---:|---:|
| circular cycle_chords | Before | 12403 / 44130 / 186996 | 2776 / 5526 / 11026 | 261651 / 522901 / 1045401 | 66064 / 132064 / 264064 |
| circular cycle_chords | After | 1873 / 4050 / 7209 | 791 / 1544 / 3048 | 189211 / 389141 / 804793 | 66064 / 132064 / 264064 |
| circular star | Before | 4984 / 13912 / 39484 | 1534 / 3036 / 6040 | 1129221 / 4258179 / 13590895 | 46218 / 92468 / 180976 |
| circular star | After | 2007 / 3756 / 7442 | 539 / 1042 / 2046 | 105133 / 217363 / 452815 | 36523 / 73023 / 146023 |
| radial disconnected | Before | 8279 / 15367 / 34459 | 6185 / 12321 / 24579 | 2094645 / 7691427 / 29523429 | 36296 / 72424 / 145688 |
| radial disconnected | After | 1142 / 2139 / 4257 | 1132 / 2198 / 4331 | 145103 / 287943 / 591445 | 32447 / 64871 / 129621 |
| radial path | Before | 6299 / 14860 / 22641 | 2121 / 4126 / 8132 | 241597 / 498899 / 1030223 | 58184 / 117912 / 240312 |
| radial path | After | 191 / 286 / 474 | 566 / 1071 / 2077 | 143723 / 304775 / 643599 | 58184 / 117912 / 240312 |

On the cycle with chords, doubling the size roughly quadrupled time while
requested bytes doubled. The previous swap test scanned every edge for
every incident chord. For adjacent seats only pairs with one endpoint
at each seat can change crossings. The new test visits those pairs and
uses cyclic distances to handle the last seat. Its cost still depends on
the product of the two degrees. The star also exposed repeated neighbor
counts and copying during adjacency construction. The greedy order now
counts each parallel copy once per endpoint in a flat adjacency table.

A path ruled out ring depth as the cause of quadratic allocation on
disconnected inputs. Each component allocated whole-graph queues,
distances, seen flags and sweep tables. Components now share a queue,
and radial discovery writes ring depths directly into the output table.
Ordered adjacency preserves sibling order, and a single fraction table
serves every sweep. The native 30,000-node path requested 19,088,103 bytes.

The packing control refuted the suspected quadratic sort allocation on
this compiler. Reverse and alternating extents both requested 26,032,
52,032 and 104,032 bytes in four allocations at the same sizes. Equal
boxes requested 20,024, 40,024 and 80,024 in three. These inputs stay in
the scale suite to detect compiler changes.

Reproduce with the native benchmark executable described above.

```sh
for n in 250 500 1000; do
  "$BENCH" circular one_call generated cycle_chords "$n" 0
  "$BENCH" circular one_call generated star "$n" 0
  "$BENCH" radial one_call generated disconnected "$n" 0
  "$BENCH" radial one_call generated path "$n" 0
  "$BENCH" pack run generated reverse "$n" 0
done
```

## H8. Counting crossings and measuring stress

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

These are medians of three fresh processes on Apple Silicon with
`nightly-2026-12-12-a6ebb0e` and `--opt=speed`. Other jobs ran concurrently.
Crossing fixtures have 250, 500 and 1,000 edges. Stress fixtures have
64, 128 and 256 nodes. The scale suite includes both sets.

| Input | Revision | Time (ns) | Allocation calls | Requested bytes | Peak live bytes |
|---|---|---:|---:|---:|---:|
| all_crossing | Before | 988,000 / 2,121,000 / 5,069,000 | 251 / 501 / 1,001 | 39,480 / 92,696 / 209,912 | 21,584 / 45,984 / 98,384 |
| all_crossing | After | 13,000 / 14,000 / 18,000 | 1 / 1 / 1 | 4,008 / 8,008 / 16,008 | 14,024 / 28,024 / 56,024 |
| disconnected | Before | 466,000 / 1,325,000 / 3,274,000 | 835 / 1,667 / 3,331 | 353,832 / 1,362,984 / 5,347,368 | 10,152 / 20,136 / 40,104 |
| disconnected | After | 65,000 / 76,000 / 122,000 | 12 / 12 / 12 | 10,216 / 20,344 / 40,584 | 6,720 / 13,376 / 26,688 |
| mixed | Before | 983,000 / 2,308,000 / 5,748,000 | 251 / 501 / 1,001 | 39,480 / 92,696 / 209,912 | 21,584 / 45,984 / 98,384 |
| mixed | After | 64,000 / 94,000 / 159,000 | 9 / 9 / 9 | 22,904 / 44,904 / 88,904 | 22,056 / 44,056 / 88,056 |
| parallel | Before | 925,000 / 2,268,000 / 4,780,000 | 251 / 501 / 1,001 | 39,480 / 92,696 / 209,912 | 21,584 / 45,984 / 98,384 |
| parallel | After | 13,000 / 14,000 / 15,000 | 1 / 1 / 1 | 4,008 / 8,008 / 16,008 | 14,024 / 28,024 / 56,024 |
| path | Before | 1,265,000 / 5,703,000 / 32,842,000 | 7,585 / 29,505 / 116,353 | 2,558,712 / 18,601,464 / 141,470,712 | 9,008 / 17,712 / 35,120 |
| path | After | 128,000 / 249,000 / 775,000 | 12 / 12 / 12 | 10,336 / 20,592 / 41,088 | 7,200 / 14,368 / 28,704 |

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

## H9: Layered layout is superlinear in every phase, and routing dominates

**Status (2026-10-24): confirmed; layered phases resolved, routing open.**
Measured on Linux x86_64 with nightly `2026-10-23-18478ff`, native
`--opt=speed`, one fresh process per sample. Fixture `dag` (new in
`benchmarks/Generators.roc`) is a flowchart-like DAG: every node hangs from
one of the four previous nodes, every third node also joins from one up to
twelve back, so edges span several layers (n nodes, about 1.3 n edges).

**Hypothesis.** Ranking (`grow_weighted_forest`, `improve_weighted_ranks`)
rescans every edge per step. **Confirmed but narrowed**: ranking was cubic,
yet at the sizes callers reported (Mermaid flowcharts of 20–160 nodes) the
orthogonal router accounted for about 99% of `Layered.layout`.

**Phase-level control.** A scratch copy of the package exposed a probe that
runs the pipeline up to a named phase; each phase's cost is the difference of
cumulative prefixes. Before (cumulative elapsed, `dag`):

| n | orient | +rank | +chains¹ | +order | +place | +finish² | +route (0 sweeps) | +route (4 sweeps) |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 80 | 0.6 ms | 3.4 ms | 3.8 ms | 9.4 ms | 16 ms | 40 ms | 1.0–1.6 s | 3.2–4.6 s |
| 160 | 4.6 ms | 31 ms | 39 ms | 56 ms | 68 ms | 171 ms | 7.2–11 s | 21–39 s |
| 320 | 24 ms | 229 ms | 259 ms | 314 ms | 357 ms | 802 ms | — | — |
| 640 | 155 ms | 3.4 s | 3.2 s | 3.7 s | 4.4 s | 8.6 s | — | — |

¹ includes `constrain_ranks`. ² `finish` re-runs preparation, then the second
ordering, coordinates, routes through chains, and hint projection.

After (same probe; ranking, orientation and chains are now negligible):

| n | +rank | +chains | +order | +place | +finish | +route (0 sweeps) |
|---:|---:|---:|---:|---:|---:|---:|
| 160 | 1.2 ms | 1.0 ms | 15 ms | 25 ms | 74 ms | 10.9 s |
| 640 | 3.7 ms | 3.8 ms | 89 ms | 131 ms | 361 ms | — |
| 1,280 | 8.6 ms | 8.2 ms | 205 ms | 305 ms | 815 ms | — |
| 2,560 | 19 ms | 19 ms | 406 ms | 647 ms | 1.75 s | — |

Root causes, each fixed with identical result bits:

- *Cycle breaking* (`orient_edges`) recomputed every vertex's degrees by
  scanning all edges for each of n steps: O(n²·m). Acyclic input (checked by
  Kahn's algorithm) provably keeps every edge; cyclic input uses heaps with
  lazy deletion for the first sink, first source and best score.
- *Ranking*: longest-path initialisation ran n Bellman-Ford passes; tight-tree
  growth rescanned all edges and remapped all ranks per added node; every
  network-simplex pivot recomputed each tree edge's side by n-pass label
  propagation and its cut value by a full edge scan, O(n·m) per tree edge.
  Now: topological longest path; Prim-like growth with two heaps keyed by
  slack plus a lazy tree offset; per pivot one postorder numbering (O(1)
  side tests), subtree sums of net node inflow for all cut values, one edge
  scan for the entering edge. Cut values are exact for whole weights; a
  fractional cut value within the rounding bound of zero is recomputed in
  the reference summation order. `normalize_ranks` used n propagation passes.
- `constrain_ranks` ran `(n + rules + 1)(n + 1)` relaxation passes even with no
  rules (and materialised that index list): now stops at the fixed point.
- `group_by_rank` filtered all nodes once per layer; virtual chains and the
  ordering phase's crossing count, sweeps and transpose scanned every edge per
  node or per layer and built node-sized tables per layer. Ordering now works
  on a flat layer-major list with edge-index adjacency (Fenwick-tree crossing
  counts, two-pointer swap deltas, a stable merge sort instead of first-pivot
  quicksort).
- Brandes-Köpf: conflict marking compared all segment pairs, neighbour lookup
  scanned all edges per node, conflict lookup scanned the conflict list, and
  compaction ran n relaxation passes over all constraints: O(n²). Now prefix
  maxima mark conflicts, adjacency finds neighbours, conflicts are per-edge
  flags, and compaction is one topological pass (the same fixed point).
- `enforce_precedences` ran `len²` empty passes per layer with no rules, and
  `run` repeated the preparation's ordering when no hints or rules apply.

Bit identity was checked natively against the original package on 3,400
random graphs (cycles, self-loops, parallel edges, integer and fractional
weights, minimum spans, centred and end labels, all four directions, with and
without routing sweeps) plus the examples (`tests/examples.json`); all
identical.

**Harness caveat.** The benchmark host uses Zig's `DebugAllocator`, which
page-faults on most allocations. For `straight` `dag` at 10,000 nodes,
`perf stat` shows 0.46 s user and 4.2 s system time of 4.75 s elapsed; for
`dense` at 1,000 nodes 0.50 s user of 6.07 s. Elapsed time in this harness is
therefore dominated by allocation count; compare `alloc_calls` and user time
before reading elapsed time as computation.

**Remaining.** The orthogonal router (`Route.layout`) is superlinear and is
about 99% of `Layered.layout` with default routing: `dag` 160 nodes, routing
with `max_sweeps: 0` takes 10.8 s of 10.9 s. Reproduce with
`"$BENCH" layered sweepless generated dag 160 0` against
`"$BENCH" layered straight generated dag 160 0` (the `layered-dag-routed`
scale series uses default sweeps at 20/40/80 nodes). `Settings.routing:
Straight` skips it. The layered phases still allocate about 80 times per
node (small per-node lists), which this harness magnifies.

**Guards.** `package/fuzz_layered_scaling.roc` builds a motif graph from the
fuzz bytes, repeats it 1 and 8 times, and bounds each phase's allocations per
unit of input (cycle breaking, ranking, chain splitting, median and average
sweeps, swap polish, crossing count, placement), plus `expect_no_leaks!` per
phase. It found two things: network-simplex exchanges allocated fresh work
lists, so ranking allocations followed the exchange count (now allocation-free
per exchange; the exchange count itself is the reference sequence's and is
input-dependent), and ranking can interleave copies so that the split graph
grows faster than the copy count (bounds now use the split graph's size).
With the 2026-10-23 nightly, `expect_no_leaks!` reports one outstanding
allocation for a whole `LayeredOrder.order` call although its sweeps, polish
and count each pass, and the benchmark host's exit-time leak check finds no
leak for complete layouts; the target checks the parts.

Ladders after the change (elapsed in this harness):

| series | sizes | elapsed |
|---|---|---|
| `layered straight dag` | 1,000 / 3,000 / 10,000 | 0.38 / 1.33 / 4.75 s |
| `layered straight dense` | 300 / 1,000 | 1.65 / 6.26 s |
| `layered one_call bands` | 200 / 400 / 800 / 1,000 | 60 / 52 / 157 / 203 ms (was 49 / 185 / 996 / 1,649 ms) |

## H10: The orthogonal router searched the whole grid for blocked legs

**Status: root cause confirmed and resolved in two stages; two adversarial
fixtures remain quadratic.** Measured natively (`--opt=speed`, nightly
2026-10-23-18478ff, x86_64 Linux, one process per sample, machine under
heavy load from other jobs, so trust allocation counts and bytes more than
milliseconds).

**Hypothesis.** After Layered's ranking, ordering and placement became
near-linear, routing dominated: a 160-node flowchart DAG spent ~7.2 s of
7.3 s in `Route.layout`, even with `max_sweeps: 0`.

**Phase controls** (a scratch-only `bench_phase` hook runs validation,
attachment resolution, parallel/fan ranks, initial routing, refinement and
lane nudging separately) showed that validation, resolution and nudging
were negligible and initial routing was everything. Requested bytes were
modest (49 MB at 160 nodes), so this was algorithmic CPU, not repeated
copies.

**Root cause (confirmed).** The fallback grid search for an L-blocked leg
(13 searches at 80 nodes, 20 at 160, 129 at 1,280 in the Layered DAG) was a
Dijkstra search over the whole Hanan grid (every obstacle edge line, ~5k to
~360k points) that: picked the next state by scanning every state; relaxed
moves by scanning every grid point with a visibility test against every
obstacle; and recounted every earlier route segment for every move. Each
search was roughly O(V^2 · B). `unique_values` and the point filter were
also quadratic and cubic in the obstacle count.

Secondary superlinear terms, each confirmed by reading and removed:
attachment-rule, boundary, membership, waypoint and guide lookups by
`find_first` per edge (O(E·rules)); the endpoint fan table (O(E^2));
group-portal buckets sorted once per use; per-edge obstacle lists rebuilt
from every node (O(E·N)); `path_cost` and refinement statistics rescanning
every earlier route (O(E·S)); lane nudging comparing every segment with
every segment and sorting per segment (O(S^2 log S)); duplicate-rule
validation comparing every pair of rules (Layered passes one guide per
edge). Hypothesis refuted: `EdgeRoutes.parallel_ranks`' record-threaded fold
did not copy its tables on this nightly (allocation calls stayed linear in
the fuzz control); it is now written with flat loops anyway.

**Stage 1 (bit-identical).** Exact replacements: the grid search now walks
only the visible runs of each expanded point with a binary heap and a
sparse state table, keeping the original first-appearance tie-break; flat
lookup tables; a uniform-grid index for obstacles and one for route
segments (with exact canonical-cell dedup so counts and float sums stay
identical); Fenwick-tree lane ranking; sort-based duplicate detection.
Results were compared bit for bit (FNV hash over every output float) on a
1,913-case corpus: 1,400 random inputs (groups, portals, shared ends,
labels, guides, waypoints, ellipses, seven settings variants), 352 router
inputs taken from Layered drawings, 33 full Layered drawings, 112 direct
fixtures and 16 larger Layered inputs (80 to 160 nodes). Identical on the
dev and `--opt=speed` native backends, and on 337 cases under the
interpreter. The 160-node DAG fell from 7.6 s to 94 ms. Remaining cost was
the exact exhaustive Dijkstra itself (2 million expanded states at 1,280
nodes) and refinement re-running it each sweep.

**Stage 2 (behaviour changes).** The search is now A* (Manhattan
heuristic) inside a window around the leg, widened twice before the whole
drawing, with an expansion budget per attempt; obstacles holding a leg's
end are ignored. Route DAG 1,280 nodes: 3.4 s → 0.22 s; deep 1,280:
timeout → 0.52 s; dag_cycles 1,280: 61 s → 0.33 s; requested bytes fell
by 50 to 250 times.

**Still open.** Two adversarial fixtures stay quadratic in both stages:
`shared_port` (every edge on one fixed port; refinement statistics and
lane counts are pairwise inside the bundle, ~1.2 to 2.5 times stage 1 under
load) and `wide` (one hub with every node on one side). `grid` (random
spans across a grid of nodes, every leg blocked) is dominated by windowed
searches and refinement re-routing. Refinement still re-routes every edge
with any crossing or overlap each sweep, so very crossing-heavy inputs pay
up to `max_sweeps` times the initial cost.

**Reproduce.** The scratch harness (`scratchpad/route/bench-*`) adds
`route` and `phase` modes over the Layered fixtures; the committed harness
can reproduce the Layered ladder with:

```sh
for n in 320 640 1280; do "$BENCH" layered one_call generated dag "$n" 0; done
```

Phase-level guards are now fuzz targets with allocation-growth bounds:
`fuzz_route_search` (A* against the exhaustive reference), `fuzz_route_index`,
`fuzz_route_lanes`, `fuzz_route_ports` and the whole-router scaling property
in `fuzz_route`.

Compiler observation: on the 2026-10-23 nightly a native build that divides
by `n` inside a callback that never runs may assume `n != 0` and fold
`n == 0` away (roc-lang/roc#12556); the fuzz and corpus generators guard
their divisors with `.max(1)`.

## Many edges sharing a fixed port

On Apple Silicon with `nightly-2026-12-12-a6ebb0e` and `--opt=speed`,
routing 100, 300 and 600 edges from one port produced these medians
over three processes. Other builds ran concurrently. The disjoint and
zero-sweep controls separate ordinary routing from refinement.

| Sweeps | Revision | Time (ms) | Allocation calls | Requested bytes | Peak live bytes |
|---|---|---:|---:|---:|---:|
| 0 | Before | 7.51 / 53.21 / 187.28 | 1,557 / 4,356 / 8,518 | 1,763,693 / 12,697,773 / 47,634,577 | 146,740 / 505,220 / 1,837,048 |
| 0 | After | 3.19 / 16.11 / 70.53 | 1,141 / 3,078 / 5,968 | 1,131,453 / 6,977,437 / 23,374,801 | 146,740 / 505,220 / 1,837,048 |
| 4 | Before | 95.20 / 524.71 / 1,701.51 | 6,129 / 18,216 / 36,223 | 15,256,189 / 160,312,309 / 637,557,521 | 151,052 / 527,436 / 1,874,736 |
| 4 | After | 7.54 / 62.64 / 312.42 | 2,064 / 5,947 / 11,798 | 1,731,245 / 14,115,525 / 52,911,937 | 146,900 / 515,116 / 1,850,128 |

Counting touches directly in the spatial index cuts traffic even without
refinement. With refinement enabled the router checks for any conflict
before collecting lengths and sorting them. Only a different candidate
needs both scores. All 36 comparisons matched every route point. At
600 disjoint edges both revisions requested 1,633,969 bytes in 2,479
allocations and peaked at 431,264 live bytes.

Refinement explains much of the cost, but the zero-sweep control also
grows faster than linearly. Across 125 to 2,000 edges the fitted instruction
exponents were 2.56 with refinement and 2.46 without it. Compare
`route shared_port` and `route shared port without refinement` in
`benchmarks/bench_families.roc`.

## Investigation discipline

For each hypothesis:

1. Save the complete JSONL baseline, compiler version, revision, OS, and
   architecture.
2. Add the smallest fixture or phase-level benchmark that distinguishes the
   suspected mechanism from neighboring phases.
3. Compare at least three sizes and judge the growth slope, not one elapsed
   time.
4. Check result observations and existing tests so a faster implementation
   does not change deterministic geometry or index alignment.
5. Record whether the hypothesis was confirmed, narrowed, or rejected before
   turning it into an implementation task.
6. After a fix, retain a bounded ladder as a regression benchmark and run
   `blueprint run bench -- compare BASELINE/samples.jsonl CANDIDATE/samples.jsonl`
   on compatible environments.
7. Promote the direct diagnostic ladder into `benchmarks/cases/scale.jsonl`
   once its bounded rungs run reliably; then grow it toward the stated scale
   target in later changes.

## Mermaid framing oracle correction (2026-10-28)

The oracle exposed a correctness error in final framing: every path was padded
by four stroke widths, even when its joins were straight, smooth, or right
angles. A 4px shadow plus that maximum envelope enlarged normal state views by
4px and shifted styled flowchart comparisons. The correction computes actual
miter extents from adjacent segment tangents, with the SVG miter-limit fallback.
It retains conservative cubic control hulls and includes explicit thick strokes.
This is a framing correction, not a layout optimization.

Native optimized phase controls (`package-mermaid/measure_framing.roc`, compiler
2026-10-26-3c0fffe, arm64 macOS; three runs per size, median elapsed):

| Rectangles | Before ms | After ms | Alloc calls (both) | Requested bytes (both) | Peak live bytes (both) |
|---:|---:|---:|---:|---:|---:|
| 100 | 1.806 | 2.220 | 403 | 17,552 | 46,760 |
| 300 | 5.203 | 6.524 | 1,203 | 51,152 | 131,720 |
| 1,000 | 17.393 | 18.954 | 4,003 | 168,752 | 439,160 |

Zero-work controls at all three sizes exclude parsing, text measurement and
layout, and confirm those phases cannot explain this observation. Allocator
traffic and peak live bytes are unchanged; additional tangent arithmetic costs
CPU time. The hypothesized excessive final envelope was confirmed separately
from performance. Raw telemetry is in `/tmp/mermaid-framing-{before,after}.json`
for this session; commands above reproduce the measurements without fixtures.

## SVG vertical glyph bounds (2026-10-28)

The remaining state pixel discrepancy was traced to source font data, not a
fixture offset: Inter glyph `g` has y_min=-442 at2048units/em, so at14px its
3.021484375px descent exceeds the rounded logical descent3. The reference
measures17.021484375px for Checking/Changes; legacy TextMeasure used17.
`block_svg` unions raw vertical glyph extents with logical metrics in the same
shaping pass, including all lines when spacing is small. Existing `block` and
`block_advance` preserve their original observations and allocator traffic.

Native optimized ClassTextBench before/after (compilerOct26, arm64macOS,
labels generated before measurement, elapsed single observations in ms):

| Labels | Old block before/after | Advance before/after | SVG mode | Calls (all modes) | Requested B (all) | Peak live B (all) |
|---:|---:|---:|---:|---:|---:|---:|
|100|28.168/30.739|26.951/30.291|29.571|15,200|2,562,660|5,758|
|300|81.943/92.871|83.292/88.142|88.922|45,600|7,743,860|10,623|
|1000|289.265/295.930|277.614/300.652|292.303|152,000|25,878,060|27,423|

Zero controls allocate/request0, at1/1/2µs. SVG mode observes height as well
as width; elapsed values are not a speedup claim. The one-line benchmark is
unchanged by the subsequent all-row envelope regression. Raw session data:
`/tmp/mermaid-vertical-{before,after}.json`. The confirmed cause and the additive
mode preserve legacy Linux-style glyph-bound expectations. These particular
vertical measurements were taken with macOS Chrome. After selecting Linux x64
as the canonical oracle, state callers use the rounded Linux metrics instead;
the unrounded mode remains a diagnostic control. Class and ER callers include
horizontal glyph overhangs, and class headers include Skia's synthetic-bold
stroke in their measured bounds. These are Mermaid text-measurement policies;
the extracted core geometry and its benchmark controls are unchanged.

The canonical-Linux correction also retains the ordinary text hot path's
observations and allocator traffic. Optimized `ClassTextBench` controls on
Oct26, macOS arm64 compare the existing pre-bold SVG-envelope binary with
commit `410e129`. Each zero/block/advance/svg operation has a warm-up and three
interleaved before/after samples at 100/300/1000 labels (72 saved samples).
Every paired observation, allocation-call count, cumulative requested-byte
count and peak live-byte count is identical. The zero controls allocate and
request nothing during measurement. These controls isolate the added metrics
field; they do not measure the additional bold-title work itself.

| Labels | Block median ms before/after | Calls | Requested bytes | Peak live bytes |
|---:|---:|---:|---:|---:|
|100|27.529/27.530|15,200|2,562,660|5,758|
|300|84.683/83.118|45,600|7,743,860|10,623|
|1000|272.139/269.568|152,000|25,878,060|27,423|

No speedup is claimed. The suspected incidental cost to regular measurement
was refuted by these controls; the font-bound difference itself is confirmed
by the independent native Linux-oracle comparison. Raw measurements retain
both binary hashes in `benchmarks/measurements/mermaid-linux-text-bounds.jsonl`.

## Coordinated flow extraction baseline — 2026-10-28

Investigation status: the geometric phases now live in the core package. This is
an extraction baseline, before consolidating the flat and coordinated solvers;
it is not a claim that the inherited coordinated solver meets every scale target.

The native optimized before/after controls use compiler
`nightly-2026-10-26-3c0fffe`, macOS arm64. The before checkout is `1640711`.
Both programs receive the same numeric wide/chain topology, node dimensions,
spacing and endpoint-label dimensions. The before harness adapts those facts to
the old source-shaped input without invoking its parser. Build the new harness
with `roc build --opt=speed package/flow_phase_bench.roc`; it exposes zero,
construction, layering, ordering, placement/routing, endpoint labels, an absent
label control, and complete raw layout. Preceding phases run outside each
measurement. There are three interleaved samples per version, phase, shape and
size, at 100, 300 and 1000 edges: 288 observations retained in
`benchmarks/measurements/flow-extraction.jsonl`.

The hypothesis that extraction adds allocator traffic was refuted by these
controls: allocation calls, reallocation calls, cumulative requested bytes and
result observations match exactly for every measured case. Zero controls report
zero measured work. Median elapsed time varies in both directions; the complete
wide layout medians are 12.487/13.239 ms, 104.294/102.614 ms and
1109.132/1049.562 ms (before/after). These are local observations, not a speedup
claim.

Complete-layout peak-extra bytes increase slightly while absolute peak live
bytes fall. These are different measurements, not contradictory results: the
input already live when measurement starts is smaller at the geometric boundary.
For 1000-edge wide layout, start live bytes are 368240/88064 and absolute peaks
are 34658024/34441904; peak-extra bytes are therefore 34289784/34353840.
For the 1000-edge chain, absolute peaks are 2581158/2365038. Other isolated
phase peak-extra measurements match. Cumulative requested bytes are allocator
traffic, not resident memory.

The inherited solver still has superlinear work. Wide raw layout requests
2584800, 18364568 and 155005316 bytes at the three rungs; endpoint-label packing
medians are 10.348/9.820, 125.779/124.528 and 1355.129/1371.435 ms. Phase and
absent-label controls separate this from extraction overhead. No particular
ownership fallback or ranking heuristic has yet been established as its cause.
Use this baseline when sharing or optimizing ranking, placement and port data.

Correctness evidence at this checkpoint: 391 native default/reference/sized
profiles across all five diagram families have byte-identical observed JSON and
SVG against the saved renderer. The independent oracle comparison passes all
143 cases with unchanged gates. Subsequent geometric changes must repeat that
comparison; these observations do not validate future changes automatically.


## Shared directed-flow kernels and explicit compaction stack — 2026-10-28

The extraction baseline above is now followed by shared stable adjacency,
weighted network-simplex refinement, median selection/balancing and prefix
crossing counts. Coordinated compaction uses explicit continuations rather than
retaining its node-sized state through native recursion. Port-aware and flat
adapters retain their different structural contracts and deterministic traversal
policies.

The native optimized controls repeat the same eight phases, wide/chain inputs,
100/300/1000-edge rungs and three interleaved samples against `1640711`.
`benchmarks/measurements/flow-shared-kernels.jsonl` retains all 288 samples.
The compiler is Oct 26 on macOS arm64. Other compiler processes were active,
so elapsed measurements are recorded but do not support a throughput claim.
Every before/after observation agrees; zero and absent-label controls allocate
and request zero bytes. Construction, ordering and endpoint-label allocator
traffic is unchanged. Shared ranking and placement account for the additional
traffic; these controls narrow the change to those phases, without attributing
it to a particular ownership fallback.

For complete wide layout at 100/300/1000 edges, allocation calls change from
11227/48189/336391 to 11255/48499/337401, and requested bytes change from
2584800/18364568/155005316 to 2613747/18580995/157126443. The largest-rung
increase in cumulative traffic is 1.37%. Absolute peak live bytes remain below
the old source engine: 535100/4232948/34441888 versus
556836/4297884/34658024. Placement-only absolute peaks agree at all three
rungs. Complete chain layout has fewer allocation calls at each rung, slightly
more requested bytes, and lower absolute peaks. The distinction between peak
extra bytes and absolute live peaks from the extraction baseline still applies.

This refactor removes duplicated mathematics and native compaction recursion;
it does not resolve the inherited wide-layout superlinear traffic. Keep the
phase controls and investigate that separately before increasing scale claims.


The public grouped consumer separately completes star and chain graphs at
100/300/1000 nodes, with zero-work, one-call and prepared-layout controls:
54 retained samples in `benchmarks/measurements/layered-grouped.jsonl` after
one warmup each. Every result observes `2*n+1` source-aligned nodes, edges and
groups; zero controls observe zero. `benchmarks/GroupedBench.roc` is shared by
the focused optimized runner and the regular benchmark dispatcher. The three
practical rungs are retained in `benchmarks/cases/scale.jsonl`, with small
star/chain controls in smoke. These fixtures intentionally include boundary-
crossing edges; they are not equivalent to flat wide/chain phase fixtures.
