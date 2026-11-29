# Performance harness

The harness builds one optimized native Roc executable against a minimally
vendored Zig platform. Explicit measurement markers exclude fixture creation
and reporting. Allocation fields count bytes requested through `roc_alloc`,
`roc_realloc`, and `roc_dealloc`; they are not operating-system RSS.

Run it through Blueprint, which supplies Zig and the script compiler, with the
latest Roc nightly as `roc` on `PATH`:

```sh
blueprint run bench -- smoke
blueprint run bench -- scale --output benchmarks/results/local
blueprint run bench -- compare baseline/samples.jsonl candidate/samples.jsonl
```

`smoke` and `scale` run the cases in `cases/<tier>.jsonl` and write
`samples.jsonl`, `summary.csv` and `summary.md` to `results/<tier>`, or to
the `--output` directory. `compare` also accepts two results directories.

Every sample runs in a fresh process. Generated fixtures provide scale ladders;
the `fixtures` package contains small graphs imported at compile time.

## roc-star workloads

Three apps describe the same costs as `Bench` workloads of the
[roc-star](https://github.com/lukewilliamboswell/roc-star) platform, which
measures instructions, time and allocations at doubling sizes, fits how each
grows, and names the functions that carry the growth:

- `package/bench_layered.roc`: each layered phase (cycle breaking, ranking,
  virtual chains, ordering, crossing count, transposition, compaction,
  placement, routing) and the one-call layout, on chains, trees, grids,
  flowchart DAGs, dense DAGs, wide fans, deep graphs and long spans. It sits
  in `package/` to reach the internal phases.
- `package/bench_flow.roc`: the coordinated flow phases of
  `package/flow_phase_bench.roc`, on its chain and wide graphs.
- `benchmarks/bench_families.roc`: the other families of `cases/scale.jsonl`.

roc-star has no release yet, so these apps use a checkout beside this
repository (`../roc-fuzz`), and CI does not build them. Build without
`--fuzz`, with `--debug`:

```sh
roc build --debug package/bench_layered.roc --output=layered-bench
./layered-bench bench                        # every workload
./layered-bench bench 'rank dag' --agent     # one workload, as Markdown
./layered-bench bench 'rank dag' --sizes=500,1000,2000,4000,8000
```

A case's size is the node count of its graph (the edge count for the flow
and route workloads); each shape fixes how edges, layers and virtual nodes
follow from it. Results go to `.roc-star/bench`.
