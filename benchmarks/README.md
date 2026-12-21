# Measure layout performance

Run these commands from the repository root with Roc 0.1.0 (or the latest Roc
nightly) on your path. Blueprint supplies Zig and the compiler for the scripts.
Use [roc-star workloads](#roc-star-workloads) to isolate a phase and
the native harness to compare revisions on the same fixtures.

## Compare two revisions

`blueprint run bench -- smoke` builds with `--opt=dev`. It checks that
the cases run and repeat their observations and allocation counts.
For timings, use `scale`, which builds with `--opt=speed`. Run the first
command on the baseline and the other two after your change, keeping the
same machine and compiler.

```sh
blueprint run bench -- scale --output benchmarks/results/before
blueprint run bench -- scale --output benchmarks/results/after
blueprint run bench -- compare benchmarks/results/before benchmarks/results/after
```

Each invocation builds a private executable. Use separate output directories
for simultaneous runs and keep the machine idle when comparing times.
Each sample in [the scale list](cases/scale.jsonl) runs in a fresh process.
Measurement excludes fixture creation and reporting. Inspect
`samples.jsonl` for failures and timeouts. A failed sample can skip later
sizes in its series. The command fails if any sample fails.

Both tiers check that all repeats agree on the result count and allocation
counters. For placement cases, `geometry_hash` fingerprints the returned
positions in source order. For full layouts it also includes bounds, route
types, bend points and curve handles. The harness computes this value after
timing stops and rejects nonfinite coordinates. A changed fingerprint
fails a repeat and appears in comparisons between revisions. A matching
fingerprint alone cannot establish that a route clears every obstacle.

The scale tier also compares median bytes requested per unit
of input, such as a node or route. It fails when a larger case exceeds
twice the smallest case's rate. Only the grouped zero-work controls skip
this comparison. A repeated copy can exceed this limit even when
instruction growth stays within budget.
`compare` uses the last successful sample of each shared case, so review
the medians in `summary.csv` or `summary.md` as well.

Use paired fixtures to distinguish phases. For example, compare
`grouped-labels` against `grouped-control` to see what endpoint labels
add. Compare `constrained-ordered` and `constrained-reverse` for the same
separations in opposite orders. Both start with tied positions and zero
stress iterations, so projection has to do the work. The
`constrained-pivots` ladder uses 16 representatives and one iteration.

| Question | Cases to compare |
| --- | --- |
| Does rule order change the cost of alignment? | Compare `constrained-align-forward` and `constrained-align-reverse` with `constrained-align-hub`. All three align every node on the path. The hub always names node zero second. |
| How far does one pin move a bound? | Compare `constrained-gap-first` with `constrained-gap-first-reverse`, `constrained-gap-last` and `constrained-gap-unpinned`. The gaps are identical. The first two apply them in opposite orders. |
| How much work does one force iteration add? | `force-star-zero` and `force-star` start with the same prepared star and seed. Only the second runs the simulation. |
| Does a large iteration limit cost anything after convergence? | Compare `force-isolated-one` with `force-isolated-budget`. Every node has its own component. Each converges in one iteration. |
| How much do long chains of occupied cells cost? | Compare `force-hints-close-pairs` with `force-hints-neighbors`. Paired points are separated by 1e-8 in the first case and coincide in the second. `force-hints-cloud` and `force-hints-cloud-row` put one point far from the others. `force-hints-pinned` fixes the entire star. |
| Do repeated starting positions add unnecessary tree levels? | Compare `force-hints-distinct`, `force-hints-pairs` and `force-hints-neighbors`. The two paired cases change insertion order. In `force-hints-outlier` all but one starting position coincide. |
| Can equally spaced points share force calculations? | Compare `force-hints-complete` with `force-hints-distinct`. In the first series every split has two equal halves. The second series includes uneven splits. Compare `force-hints-complete-exact` and `force-hints-distinct-exact` to repeat both tests at opening angle zero. |
| Does sharing survive a pin or a permutation? | Use `force-hints-distinct-exact` as the control. In `force-hints-root-exact` the star center stays at the first point. In `force-hints-permuted-exact` the same coordinates arrive in a different order. Both use one exact step. |
| Does the sign of zero affect repeated force queries? | Compare `force-hints-signed` with `force-hints-repeated`, then compare both `-exact` cases. Each return to a position alternates the sign of the y coordinate in the signed cases. |
| Do coincident nodes repeat the same force calculation? | In `force-hints-repeated`, *n* nodes share ⌊√*n*⌋ positions. Compare `force-hints-repeated-exact`, which sets the opening angle to zero and visits every occupied leaf. |
| Does a shortcut slow down grid ranking? | Compare `prepare-grid-corner-mixed` and `prepare-grid-diagonals-mixed` with their `-first` controls. One adds a link between opposite corners. The other adds a diagonal in every cell. |
| Does a shared hub slow down hint processing? | In `hints-wide-shared-hub`, all sources must precede one hub, which must precede all sinks. Hints put each sink before its source. In `hints-wide-separate-hubs` each pair has its own hub. The `order preferences` benchmarks isolate the search. |
| How does a repeating minimum span affect ranking? | Compare `prepare-grid-first` with `prepare-grid-mixed`. One doubles the span of the first edge and the other doubles every seventh span starting at the first. Grid widths have remainder three modulo seven so the pattern stays aligned. |
| Do fractional weights slow grid ranking? | Compare `prepare-grid-half`, `-alternating`, `-tenths` and `-tiny`. The first edge always spans two layers. The weights are 0.5, alternating 0.5 and 1, 0.1, or 10⁻²⁹⁹. The `rank grid` workloads isolate ranking. |
| How much does exact search add? | Compare `exact-gap-parallel`, `exact-gap-deep` and `exact-gap-wide` with their `-control` cases. The control spends no effort on permutations. The search gets eight choices beyond the node count. Size counts edges for parallel and nodes for deep and wide. |
| Does search share work across layers? | In `exact-gap-repeated` every two-node layer connects to both nodes in the next. Each gap forces one crossing. Compare 100,000 choices with `exact-gap-repeated-control` at zero. The separate roc-star workload `exact repeated placement` checks that the minimum was proved and measures placement after preparation. |
| Does stress scoring traverse unpositioned nodes repeatedly? | Compare `metrics-stress-partial-path`, `metrics-stress-partial-folded-path` and `metrics-stress-partial-binary`. Only the first √n nodes have positions. Reachable pairs with positions grow linearly. The folded path puts unpositioned nodes between them. |
| Does each label scan the same long edge? | Compare `layered-labels-from` and `layered-labels-to` with `layered-labels-center` and `layered-labels-single`. Size counts both layers crossed and labels, except for the single-label control. |
| When can an invalid order rule stop preparation? | `layered-reject-order` and `layered-reject-exact` place the two endpoints of an order rule on different layers. Size counts input nodes. Expanding the long branches before reporting the error would take quadratic space. |
| Does one wide pin force a scan of every earlier pin? | Compare `layer-pins-equal` with `layer-pins-wide`. Both pin a row of nodes at the same positions. Only the first width changes. In `layer-pins-decreasing`, later widths decrease so no earlier pin can be discarded just because of its width. |
| Does layer rule order change preparation time? | Compare `layer-rules-forward` and `layer-rules-reverse` on the same edgeless graph. Use `layer-rules-plain` for no rules, `layer-rules-same` for one shared layer and `layer-rules-extremes` for repeated first and last rules. |
| Do fractional edge weights slow down ranking? | Compare `layered-dag-tenths` with `layered-dag-mixed-tenths`. The first uses 0.1 everywhere. The second cycles from 0.1 to 1 by tenths. |
| Can removing a bend send an edge through a node? | `route-jog-blocked` checks every segment against the nearby node. Compare with `route-jog-clear`, which moves that node, and `route-jog-unguided`, which removes the guide. |
| Does a loop turn before its neighbor? | `route-loop-blocked` places another node across the approach to a lane. `route-loop-clear` moves it farther away. The scale check verifies both ports and the clearance after it stops timing. |
| What does one more group cost? | `route-depth-roots` and `route-depth-sparse` use independent or nested groups in a small part of the grid. `route-depth-deep` removes the distant node. `route-depth-empty` removes the edge too. In `route-depth-members`, each group contains all but one node. Size counts groups. |
| How many groups must a route check? | In `route-groups-plain`, each edge occupies a separate row. Compare `-shared` and `-deep` for nested groups, `-siblings` for one group per row, and `-outside` for groups far from the routes. |
| What if only some groups contain both ends? | Start with `route-groups-deep`. Add one unrelated node with `-extra`, a separate group with `-distant`, or split the rows between two chains with `-split`. |
| Can the router skip unrelated group outlines? | In `route-groups-banks`, tall boxes alternate between the two sides of each route. In `-concentric`, every other box surrounds all routes. The `-offset` case shifts the boxes along the rows. All three require zero boundary crossings. |
| Do distant groups slow down a detour? | In `route-groups-portal`, each edge leaves its source group on the side away from its target. The `-far` case adds distant groups wide enough to crowd the grid. The `-clear` control keeps those groups but lets the router choose the exit. |
| What if each group is farther from its member? | In `route-groups-portal-span` the distance grows by about one unit per row. Check both crossings against the right boundary. Compare the fixed distance in `route-groups-portal`. |
| Do waypoints inside groups stay clear? | `route-validate-waypoints-deep` places one waypoint per edge inside a chain of groups. The `-split` case separates two chains so neither blocks the other’s waypoints. |
| Does depth make a group copy its descendants? | Size counts groups. Compare `compound-empty` and `compound-deep` for a chain with zero or one node. Add a node per level with `compound-comb`, change the child order with `compound-reverse`, or use 0.1 insets with `compound-fraction`. The `compound-branches` control puts one tree edge in each of several independent groups. |
| Does each level rescan all edges? | Compare `compound-deep-tree` with `compound-deep-reverse` for opposite child orders and `compound-deep-star` for edges from the innermost node. Switch to `compound-deep-layered` or `compound-deep-circular` for the same chain of edges. Size counts groups from 32 to 1,024, each with one node. |
| Do rounded offsets add work at every level? | Compare `compound-deep-circular` with `compound-deep-edgeless` to remove the edges while keeping the circular layout. Use `compound-deep-decimal` for rows with insets from 0.1 to 7.3. All three use straight routing. |
| Where does an edge cross a group? | In `route-portal-align-flex`, each edge enters a separate group above an off-center node. Compare `-reverse` for outgoing edges, `-center` for centered nodes and `-fixed` for explicit crossings. Size counts edges. |
| How much does grouping add? | Start with a path in a row. Compare `compound-plain` with `compound-nested` for straight edges, then `compound-flat-edges` with `compound-nested-edges` for orthogonal routing. Each nested node has its own box. Use `compound-one-edge` to isolate box lookup. |
| Do ports change the cost? | Compare `compound-attached` and `compound-attached-reverse` with `compound-plain` for straight routes. Compare `compound-nested-ports` with `compound-nested-edges` for explicit and automatic group crossings. |
| Does building the tree depend on node order? | Compare `compound-tree` and `compound-tree-reverse` for opposite numbering of a star. Use `compound-radial` for the same star on rings, `compound-tree-binary` for branching and `compound-chain` for depth. |
| Does each edge cross the expected boundary? | `route-groups-crossed` puts just the source inside a group. The `-wide` case rotates the drawing. The `-shuffled` case reorders groups. All three check the group and crossing point for every edge. |
| Can a port move along its side? | Compare `route-opposing-free` with `fixed` to pin both ports or `apart` to offset one start. Size counts pairs of edges. |
| Do wide boxes slow label placement? | Compare `route-label-rows-long` with `plain` to remove labels or `short` to fit boxes in the grid. The `reverse` and `shuffled` orders keep the same geometry. |
| Does checking routing rules repeat work? | Compare `route-validate-plain` with `waypoints` and `blocked` for obstacle checks, `groups` and `nested` for ancestry, or `fan`, `pairs` and `attachments` for shared ends. All use the same fan. Only `blocked` expects a problem for each edge. |
| What does one long route cost? | In `route-stops-guide-steps` and `route-stops-waypoints-steps`, the stops alternate between two rows. The `-row` cases put them on one line. Only the waypoints must remain in the output. Size counts stops along one edge. |
| What does separating two turns cost? | Compare `route-guided-inverted` with `route-guided-separate`. Each pair has reversed port order. Both turns start on column 50 in the first series and on columns 47 and 53 in the control. Check for one crossing per pair and a six-unit gap. |
| Does removing short jogs repeatedly copy a long path? | Size counts steps along one guided edge. In `route-guided-staircase-short`, each rise is four units. The `-long` control uses 20 units. Compare `-short-no-gap` to keep the short rises with spacing disabled. The `-neighbor` and `-long-neighbor` cases add a second edge that must stay straight. |
| Can a short horizontal run join opposite steps? | `route-guided-staircase-narrow` and `-narrow-long` reduce the space between vertical steps from 40 units to eight. Compare the corresponding `-zigzag` and `-zigzag-long` cases. |
| What if the steps reverse direction? | In `route-guided-staircase-zigzag` the vertical steps alternate between +4 and −2. The `-zigzag-long` control uses +40 and −20 to keep every bend. In `-cancel`, steps alternate between +4 and −4 until the last step, which doubles in magnitude so the endpoints stay on different rows. All turns before the final column should disappear. |
| How much does sharing a target cost? | Compare `route-fan-shared` and `route-fan-separate` through 1,024 edges. Source widths vary in both. The shared target has six units between ports. Each route must keep its source, enter the correct target and turn twice. |
| Does input order make long connections slow? | Compare `route-elbow-nested` and `route-elbow-shifted` with `route-elbow-separate`. Each source comes immediately before its target. The middle segments nest, overlap in source order or stay apart. Add `-rotated` to exchange axes. Both refinement and the penalty for shared paths are off. |
| Can a blocked order hide crossings? | Use `route-elbow-aligned` and `route-elbow-aligned-rotated`. Each complete triple reverses the port order. After timing, the harness checks for three crossings per triple and verifies both ends of each path. |
| What does a blocked merge cost? | In `route-elbow-linked-triples`, one turn encloses triples whose dependencies all come from shared rows. In `route-elbow-blocked`, one turn depends on every inner turn. Moving the last start off its shared row in `route-elbow-offset` lets the merge finish with the same crossing and bend counts. |
| Can interleaved turns share tracks? | Use `route-elbow-mixed` and `route-elbow-mixed-rotated`. One long turn encloses pairs that share alternating high and low rows. Check that each pair keeps the full requested gap in a 64-unit opening. |
| Can two bends look like one junction? | In `route-elbow-corners`, each pair of middle segments meets at one endpoint before spacing. Each pair must finish six units apart. Moving one port in `route-elbow-apart` removes the contact before spacing. |
| Can swapped ports share an opening without overlapping? | Use `route-elbow-exchange` and `route-elbow-exchange-rotated`. Each exchanged pair needs one crossing and six bends in total. Compare with `route-elbow-separate` at the same sizes. |
| How expensive is sharing a port? | Compare `route-shared-port` with its `-no-refinement`, `-no-penalty` and `-no-gap` variants. Each changes one setting on the same set of edges. |
| Do two adjacent hubs slow down circular layout? | Compare `circular-double-star` with `circular-reverse-hubs`, `circular-shuffled-hubs` and `circular-parallel-hubs`. Hub degrees stay the same as leaf order and the number of distinct neighbors change. |
| Does exact preparation depend on node order? | `stress-prepare-path` and `stress-prepare-folded-path` number the same path differently. Compare them with cycles, stars and double stars. These stop before the first iteration. |
| Where does a contradictory gap occur? | Compare `constrained-validate-path` with `constrained-validate-cycle` and `constrained-validate-tail`. The tail begins with the only two rules on the cycle. Validation records the offending rule index plus one, or zero for success. |
| Does rule order affect validation? | Compare `constrained-validate-repeat` with `constrained-validate-back`. Both close a cycle twice. Compare feasible two-way gaps in `forward`, `tight` and `loose`, then compare the same pinned chain in `fits` and `conflict`. |
| Can signed gaps force repeated passes? | In `constrained-validate-zigzag-ring`, gaps alternate between +2 and −1. The `repeat` case duplicates the closing rule. The `conflict` case tightens it enough to make the cycle impossible. Compare `returns` with `shuffle` to change the order of overlapping return paths. |
| How much does a conflicting return path cost? | In `constrained-validate-zigzag-chord`, gaps alternate between +1 and −1. The final rule makes the cycle impossible. Compare `-tight-chord` for a feasible cycle, `-parallel` for duplicate endpoints and `-links` and `-shuffled-links` for extra return paths. |
| Does a change at a hub revisit every outgoing rule? | Compare `constrained-validate-hub-rising` and `constrained-validate-hub-descending`. The first tightens the lower bound for each incoming gap. The second sets the strongest bound first. The early case checks the outgoing rules first. |
| How much does a shortcut cost? | Compare `stress-prepare-cycle-chord`, `stress-prepare-cycle-shortcuts` and `stress-prepare-binary-chord` with the simple cycle and binary tree. The cycle gains one or eight shortcuts. The tree gains a link between the root’s children. Compare `-exact` with `-exact-five` for one and five iterations. Growth checks count nodes for preparation and reachable pairs for placement. |
| Can exact preparation skip a graph search? | Compare `stress-prepare-clique-edges`, `stress-prepare-bipartite-edges` and `stress-prepare-parallel-cycle-edges`. Size counts input edges. The last two fixtures have the same node and edge counts, but the cycle repeats each edge. |
| Does scoring a drawing repeat searches? | The `metrics-stress-clique-edges`, `metrics-stress-bipartite-edges` and `metrics-stress-parallel-cycle-edges` cases score the same graphs on a grid. Compare them with `metrics-stress-path`, where distant neighbors still need a search. |
| Can exact distances avoid a pair table? | `stress-prepare-dense` joins each node to its next eight successors. `stress-prepare-dense-shuffled` renumbers the nodes and reverses the edges. Both graphs have a proper interval order. Size counts nodes. |
| How do deep and branching trees compare? | `stress-prepare-comb` has a long spine with a leaf at each step. `stress-prepare-binary` has many short branches. `constrained-binary` also runs one exact iteration. |
| How much work does splitting long edges add? | Compare `prepare-chain-plain` with `prepare-longspan`. The latter counts unit edges after splitting. A chain of *h* nodes and *h* extra paths between its endpoints produce *h*² − 1 unit edges from 2*h* nodes. Compare `prepare-longspan-tenths` and `prepare-longspan-mixed-tenths` at the same expanded size. Use `layered-longspan-straight` to include placement and check the resulting routes. |
| What does visiting every force pair cost? | Compare `force-hints-plane-exact` with `force-hints-plane` at the same size. Both run one step on the same points. Setting the opening angle to zero requires the exact walk. |
| Does preparation still build unused distance tables? | Both `stress-prepare-pinned-path` and `constrained-prepare-pinned-path` request one pivot per node. Their `-dense` counterparts use exact distances. Compare with `stress-path-pinned`, which measures only placement. It checks convergence and every pin. |
| What happens when only some distances fit? | In `stress-prepare-binary-extreme` only adjacent pairs have finite distances. Compare with `stress-prepare-binary-two-hops` and `stress-prepare-comb-fifty-hops` to exercise shallow and deep branches with different limits. |
| How does grouping handle colliding endpoint keys? | `circular-collision-hubs` and `radial-collision-hubs` put every pair in the same initial slot of a multiplicative hash table. Each graph has four nodes per edge. |
| Does counting close pairs depend on how many there are? | In `metrics-separation-spread` no boxes overlap. Every pair overlaps in `metrics-separation-pileup` and `metrics-separation-mixed-dense`. In the mixed grid, horizontal, vertical and diagonal neighbors overlap. `metrics-separation-mixed-shuffled` changes position order. |
| Does rounding change the cost of checking clearance? | Compare `metrics-separation-decimal-grid` with the mixed grid. In `-decimal-clusters` and `-decimal-bands` half the boxes form each of two crowded groups. In `-decimal-touch` the widths decide which pairs across groups are too close. |
| Does a disconnected graph cost more to prepare or place? | `force-once` includes preparation. `force-disconnected` starts from prepared data. `force-hinted` skips packing and runs zero iterations. |
| Do exact distances cost time for unreachable pairs? | Compare `constrained-disconnected` with `constrained-edgeless`. The `constrained-path-zero` control has one component and skips the distance table. |
| Does each pivot store unreachable nodes? | Compare `stress-disconnected-pivots-half-layout` and `stress-disconnected-pivots-every-layout` with the fixed 16 pivots. The `stress-disconnected-interleaved-` series mixes nodes from different paths in the input. Compare multiples of four to keep the same component sizes. |
| Does clearing overlaps dominate disconnected layouts? | `stress-disconnected-exact` stops after preparation and placement. `stress-disconnected-exact-layout` includes overlap removal and routing. `stress-disconnected-pivots-layout` runs the same layout with 16 pivots. |
| Which projection rules cause repeated merges? | `constrained-backward` reverses the direction of every gap. `constrained-fractional` also changes the gap to 0.1. In `constrained-inward` every rule points to the same node. In `constrained-cascade` the last gap forces earlier nodes to move. |
| Do different gaps change the cost of merging a chain? | Compare `constrained-forward-varied` and `constrained-backward-varied`. Each repeats three fractional gaps. In `constrained-backward-irregular`, the gaps vary by hundredths in shuffled order. |
| What if many rules move the same node? | Start with `constrained-inward-fractional` for a gap of 0.1. Use `-varied` or `-irregular` for the same sequences as the chains. Compare `-rising` and `-falling` for gaps that change by a tenth at each step. |
| Can cancellation expose small shifts? | In `constrained-inward-tail` one ordinary gap precedes gaps around 10⁻¹⁰⁰. The last hint in `-control` moves one unit farther out so the small shifts round away. |
| What if the remaining shifts have different scales? | Compare `constrained-inward-tail-one` with `-two` and `-runs`. The first uses one scale throughout the tail. The others switch between 10⁻¹⁰⁰ and 10⁻²⁰⁰ once or repeatedly. |
| Does numbering affect projection? | Start with `constrained-inward-aligned` or `constrained-backward-aligned`. The `-zigzag` cases swap adjacent indices and their position hints. In `constrained-inward-reverse` the leaves run in reverse order. Each gap stays at 0.1. |
| Do repeated changes of direction matter? | Compare `constrained-inward-turns` with `constrained-inward-aligned`. Both start six units apart so each leaf joins the center. In the first case three different gaps repeat, shifting earlier leaves in both directions. |
| Can every leaf move with irregular gaps? | In `constrained-inward-decimals`, gaps vary by hundredths and the starting positions are six units apart. The `-binary` control divides the same integers by 8,192 so addition is exact. The `-fine` case uses more distinct gaps. Compare `-irregular` with tied positions, where many leaves stay put. |
| Do nearly equal gaps need more precision? | In `constrained-inward-ulps` each gap lies within four floating-point steps of a power of two. Compare `-decimals` to see the cost of switching to wider integers. |
| What happens when gap sizes differ sharply? | Compare `constrained-inward-decimals` with `-micro`, which multiplies every gap by 10⁻³⁰⁰. In `-mixed` and `-extreme`, four gaps in every seven shrink by factors of 10²⁰ and 10¹⁰⁰ respectively. Check each size for a jump when a new gap needs more precision. Compare `-band` (61 exponents) with `-range` (117 exponents near powers of two) and `-scatter` (117 exponents with varying significands). |
| Does the solver keep revisiting satisfied rules? | `constrained-cascade-head` and `constrained-cascade-tail` add a satisfied rule at either end of the scan. `constrained-cascade-dual` puts two independent chains in the same solve. |
| Can columns be separated independently? | Compare `overlap-columns-adjacent` with `overlap-columns-apart` to isolate horizontal movement. The `-four` case adds two columns. The `-staggered` case shifts alternate rows one unit, linking neighboring columns. |
| Does row order or size affect the vertical pass? | Compare `overlap-columns-shuffled` and `overlap-columns-alternating` with `overlap-columns-adjacent`. Use `-mixed` for three box heights and `-decimal` for fractional row spacing. |
| How does a shuffled column handle different heights? | Compare `overlap-columns-shuffled-mixed` with `-shuffled-variable` for a different height in every row. Use `-shuffled-decimal` for fractional spacing, `-shuffled-wide` for eight columns and `-shuffled-apart` to skip horizontal movement. |
| Can a partial final row link columns? | Compare `overlap-columns-three`, `-five`, `-six`, `-seven`, `-nine` and `-ten` with `overlap-columns-four`. Each ladder uses powers of two, so only the four-column control ends with a full row. |
| Does the width of a partial row matter? | Compare `overlap-columns-sixteen`, `-seventeen` and `-thirty-two`. In `-wider`, the number of columns grows with the input and the last of five rows is half full. |
| Can widely separated bands move independently? | Compare `overlap-bands-four`, `-eight` and `-sixteen` at the same box count. The `-mixed`, `-shuffled` and `-reversed` cases vary heights or input order within the eight-box test. |
| What if every box belongs to the same band? | Compare `overlap-bands-long` with `-long-four` and `-long-loose`. The first cycles through three columns. The second adds a fourth column. The third increases vertical spacing from 10.1 to 13.1 units. |
| Do piled boxes need a rule for every pair? | Compare `overlap-pile-fixed` with `overlap-pile-width` and `overlap-pile-height`. Compare `overlap-pile-ordered`, `-ascending`, `-unordered` and `-fractional` to vary the dimension along which boxes move. The horizontal and square cases exercise the choice of axis. |
| Does floating-point rounding change the cost? | Compare `overlap-pile-saw` with `overlap-pile-decimal-height` and `overlap-pile-decimal-gap`. Each repeats 137 heights. Only the height step or the requested gap changes to 0.1. |
| How many sizes can share a center? | Compare `overlap-pile-mixed`, `overlap-pile-mixed-nine` and `overlap-pile-mixed-fifteen` at the same box count. Wider boxes are shorter, so separating the pile requires both axes. |
| Does ranking depend on the order of grid nodes? | Use `prepare-grid-serpentine-first` for alternating row directions and `prepare-grid-shuffled-first` for scrambled indices. Repeat with `-mixed` to spread the longer edges across the grid. |
| Do gaps in vertex numbering change ranking cost? | Compare `prepare-grid-pair-first` with `prepare-grid-interleaved-first`. Both grids have a longer first edge. The `-mixed` cases lengthen every seventh edge in each grid. Only the node indices change between each pair. |
| Which input rules make preparation expensive? | Compare `prepare-chain-plain` with `prepare-chain-pins`, `prepare-chain-boundaries`, `prepare-chain-attachments` and `prepare-chain-nonranking`. |
| How much does ordering the hints cost? | Compare `hints-edgeless-shuffled-positions`, `hints-edgeless-tied` and `hints-edgeless-reverse`. With no edges or hard rules, each node gets its order from the previous positions. Equal positions keep the lower node index first. |
| Can any coordinate move? | On the same path, compare `constrained-fixed-bands` and `constrained-fixed-pivots` with `constrained-fixed-aligned`. Two bands of zero width or one pin with two alignments fix every position. In `constrained-fixed-except-one`, the first node can still move vertically. The other nodes coincide. Compare with the unconstrained path to measure the work saved on fixed pairs. |
| Does a free isolated node trigger pair work? | In `constrained-fixed-isolated` the first node has no neighbors. Every other node has a different fixed x coordinate and the same fixed y coordinate. Compare `constrained-fixed-isolated-pivots` to request one pivot per node. Both should converge in one step. |
| Does preserving a previous drawing cost more? | Compare `hints-chain-none` with `hints-chain-reflow`. Compare `hints-wide-aligned` and `hints-wide-opposed` for a whole chain of required precedences. The join and fan cases share one endpoint. The skip case orders every other node. The zigzag and diamond cases interleave hints for the two halves of the layer. The diamond rules split and rejoin. The shuffled cases use the same hints for two chains and for a binary tree. |
| What changes with two layers of hints? | In `hints-two-layers-shuffled-pairs`, each node in the first layer has one edge to its counterpart in the second. Both layers use the same shuffled hints and required orders on consecutive pairs. Compare the isolated `order two layers` workloads with `order sixteen layers shuffled trees`. |
| Can a tree keep the preferred order? | In `hints-wide-aligned-tree`, all hard rules follow the preferred order. In `hints-wide-opposed-tree`, all run against it. Compare `hints-wide-shuffled-tree` for a mixture. |
| How does the number of required chains affect ordering? | Compare `hints-wide-shuffled-three` through `hints-wide-shuffled-sixty-four` at equal node counts. In `hints-edgeless-reverse`, only the hints determine the order of the isolated nodes. |
| Does input order affect a grouped layout? | `grouped-incoming-ports` and `grouped-reversed-ports` feed the same node in opposite orders. `grouped-parallel-ports` also repeats the source. Compare with the `grouped-control` outgoing star. |
| Does the router depend on layer guides? | `unguided-dense` and `unguided-deep` route between the positions from a straight layout. The dense cases at 1,000 and 1,250 nodes exercise long detours. |
| Does overlap removal spend time on distant boxes? | Compare `overlap-mixed-row` and `overlap-mixed-column` with `overlap-pairs` and `overlap-column-pairs`. Only the last two need movement. |
| Does the order of the pairs matter? | `overlap-pairs-reverse` and `overlap-pairs-shuffled` change the input order. Use `overlap-pairs-horizontal` and `overlap-pairs-vertical` to exercise just one direction. |
| Can one distant box distort the sweep? | Compare `overlap-row-outlier` and `overlap-column-outlier` with `overlap-row-moved` and `overlap-column-moved`. Only the first pair needs to move in the latter two. `overlap-grid-fraction` uses a fractional height. |
| What if moving one pair affects its neighbors? | `overlap-column-groups` places boxes in groups of four. `overlap-column-shuffled` changes only the input order. In `overlap-column-chain` each box is close to the next. |
| How many chords actually cross? | In `metrics-crossings-diameters` every pair crosses. The `chords` case permutes the far ends. The `boundary` case connects consecutive points on the same circle and has no crossings. |
| Does counting crossings depend on how many occur? | Every pair of paths crosses once in `metrics-crossings-orthogonal`. Reversing the vertical legs in `metrics-crossings-orthogonal-clear` removes every crossing. |
| Does the space between ports matter? | `metrics-crossings-mixed-spaced` multiplies the port spacing in `metrics-crossings-mixed` by 1,000 and shifts each column. The crossing counts must agree. |
| Can the counter skip distant diagonal segments? | `metrics-crossings-diagonal-pairs` puts pairs side by side. `metrics-crossings-diagonal-column` stacks pairs in reverse order on fractional coordinates. In `metrics-crossings-fractional-strip` every pair crosses. |
| What if all diagonal bounds overlap? | In `metrics-crossings-diagonal-bundles`, every rising line crosses every falling line. Compare `-ordered` and `-reversed` for input order, `-parallel` and `-collinear` for zero crossings, and `-sparse` for disjoint bounds. |
| Does each new direction require another sweep? | Compare `metrics-crossings-diagonal-five` and `-sixteen` with `-many`, where every line has a different slope. The `-vertical` case turns the strip sideways. Every pair with different slopes crosses inside the strip. |
| Do different node widths change the crossing count? | Compare `metrics-crossings-staggered-ports` and `-shuffled` with `-aligned`. They have the same endpoint order. In `-reversed` every pair crosses. |
| Do shared ports count as crossings? | In `metrics-crossings-staggered-fanin` four lines share a finish. Compare `-fanout` for shared starts and `-shared` for both. The `-shared-reversed` case reverses the far ends. The `-vertical` case exchanges axes. Ties at either end contribute zero. |

After timing each dense unguided sample, the harness checks that all
routes use horizontal and vertical segments and leave eight units of
space around unrelated nodes. It also checks the total bends and
crossings against the reference drawing for that size. If a check fails,
inspect the reported edge or totals and run the
[routing quality tests](../package/fuzz_route_quality.roc) (see
[Check routing quality](../docs/contributing.adoc#check-routing-quality)).

The native harness uses Zig's debug allocator to detect leaks. Its
bookkeeping can cause abrupt increases in elapsed time as a graph grows.
Check the same shapes with `blueprint run star -- growth` before attributing
a timing jump to layout work. Compare instruction counts there, and compare
allocator counters within the same harness.

Compare at least three increasing sizes and include a control that isolates
the suspected phase. Track edges and intermediate points alongside the
node count. Read four measurements separately.

| Measurement | What it tells you |
| --- | --- |
| `elapsed_ns` | Time inside the measurement markers |
| `alloc_calls` and `realloc_calls` | How often the program asks the allocator for space |
| `bytes_requested` | Cumulative requested bytes, including repeated copies |
| `peak_extra_bytes` | Maximum increase in live bytes above the starting level |

For example, if doubling the size doubles allocation calls and quadruples
requested bytes, look for a growing list copied per update. If only time
quadruples, check for repeated scans. Confirm either explanation with an
isolated workload. The allocator counters exclude memory outside the Roc
allocator. See the [platform provenance](platform/PROVENANCE.md) for native
build inputs.

## Stress test routing

Run `blueprint run star -- routing` to exercise six native routing
targets with coverage instrumentation. The default runs 3,000 attempts
per target with seed 9. Use `blueprint run star -- routing 42 10000`
to change the seed and attempts per target. Each target starts with a
fresh corpus. Keep the report and any reproducer from
`.roc-star/routing/42-10000/` before repeating that run.

The targets check detours, ports, lanes, obstacle indexing, search and
route geometry. The [search oracle](../package/fuzz_route_search.roc)
compares A* with a separate Dijkstra search on small grids. It checks
the cost of joining both port segments as well as the path between
them. A valid path can still be hard to read. For examples of checks on bends,
approach lengths, and crossings, see the
[routing quality tests](../package/fuzz_route_quality.roc) and
[Check routing quality](../docs/contributing.adoc#check-routing-quality).

## roc-star workloads

The targets use the published [roc-star 0.10.0 platform](https://github.com/lukewilliamboswell/roc-star/releases/tag/0.10.0).
Run `blueprint run star` for a smoke check. Use `blueprint run star -- growth`
to measure all benchmark suites at their declared sizes. It runs each case
three to five times with a 120-second timeout and saves a `bench.json`
per suite in `.roc-star/growth/`. The command checks the growth limits
declared by the workloads when instruction counters are available.
The Benchmarks workflow runs on Mondays at 04:23 UTC and on request
on the default branch. It uploads the reports alongside the scale
results. Check the job summary for unjudged limits. Rerun the growth
command on a host with instruction counters to check those workloads.

Compare `route parallel_tracks` with `route parallel_walls` to measure
the cost of routing three edges through an opening. Both grow by adding
independent groups. In `route parallel_bundle` all edges use the same
two nodes. The channel has room for the requested spacing at every
declared size. In `route parallel_narrow`, the same edges share an
eight-unit opening. In `route parallel_return`, the ports extend past
each other and the same opening runs perpendicular to the ports. Each
edge needs four bends. Compare with `route parallel return without refinement`
to separate the cost of the first routes from the cost of later sweeps.

For dense routing, compare `route dense` with `route dense guided`.
Both start from the same node positions. Only the second supplies the
intermediate points at each layer. The `without refinement` variants
stop before the passes that improve interacting routes. To include
preparation and placement, compare `layered-dense-routed` with
`layered-dense-sweepless` in the scale suite.

For layer ordering, the repeated-target controls count pairs of 64-node
layers. They vary how many destinations receive more than two edges.

To investigate one workload, build its target with optimization and
debug symbols. Coverage instrumentation
changes comparison costs, so omit `--fuzz`.

```sh
roc build --opt=speed --debug package/bench_layered.roc --output=layered-bench
./layered-bench bench --list
./layered-bench bench 'rank dag' --sizes=125,250,500,1000 --agent
```

| Target | Cases |
| --- | --- |
| [Case reader](bench_cases.roc) | Parse 512 to 8,192 cases with short IDs or a long common prefix. Setup generates the JSON lines before measurement. Both workloads check for linear instruction growth. |
| [Channel ordering](../package/bench_channel.roc) | Compare `blocked` with `offset` to isolate the cost of listing prerequisites. In `interleaved` there are too many pairs to list, so the solver uses a range index. Compare isolated exchanges with `joined` and `mirrored`, where one turn spans all exchanges. The inner turns in `enclosed` fit on one track. In `mixed` they need two tracks and the directions must interleave. Use `dense` when no two turns can share a track. |
| [Cancelling steps](../package/bench_channel.roc) | Compare `straighten alternating peaks` with `straighten one peak`. Only complete cancellations are allowed. Use `straighten distant peaks` to check that edits leave the unchanged middle run alone. Size counts steps up each peak. |
| [Approach spacing](../package/bench_channel.roc) | Compare `approach touching` with `approach separate`. A wall leaves 2.5 units for each pair. Use `aligned` and `reverse` to put all pairs on a single row in opposite input orders. The `long` case has contacts even though every approach already has enough room. Use `staircase` to detect repeated copies of one polyline when all its interior points move. |
| [Local channels](../package/RouteStrip.roc) | Compare `strip exchange` and `strip stacked` for openings arranged along a row or column. A third edge blocks each move in `strip blocked`. In `strip apart` the rows do not exchange. |
| [Double crossings](../package/bench_channel.roc) | Compare `uncross ordered` with `uncross staggered`. Each opening has two turns. Only the second case needs a swap. Use `uncross reverse` to reverse the input order and `uncross equal coordinates` to repeat the same two columns on separate rows. |
| [Tight openings](../package/bench_channel.roc) | Two fourteen-unit approaches leave three units in `uncross tight` and two in `uncross trapped`. Both start with a three-unit gap and request six. Only the first can exchange turns without reducing the original gap. |
| [Joint turn order](../package/bench_channel.roc) | Compare one channel in reverse, shuffled and correct order. In `joint blocked` a box prevents the first track from moving to the far end. Use `route-guided-triples` to repeat independent groups of three through the public API. Its zero-sweep control keeps the guide order. |
| [Mixed turns](../package/bench_channel.roc) | In `mixed turns shared`, three turns must change order to free a shared row. The `blocked` case leaves 39 units when 40 are needed. The `separate` control moves one port off the shared row. Size counts groups of three turns. |
| [Nested detours](../package/bench_channel.roc) | Both paths turn back to the same side. In `nested ordered` the longer span already lies outside. In `nested reversed` each pair must exchange coordinates and keep the six-unit gap. |
| [Track movement](../package/bench_channel.roc) | In `push open` one request moves the whole chain six units. In `push pinned` a wall at the far end stops every move. Both supply the links in reverse order. |
| [Minimum lane gap](../package/bench_channel.roc) | Compare `spacing limited` with `spacing full`. The first allows two units per gap and the second allows six. Both reserve six units at the far end. Use `spacing disjoint` to measure the cost of many independent five-track openings. |
| [Nearby spans](../package/bench_channel.roc) | Compare `approach separate` with `approach remote`. In the first case the adjacent wall caps the move at 2.5 units. Moving the wall away from the spans frees the full six units. To isolate the sweep, run `neighbors dense` with every line active, `neighbors staggered` with two overlapping spans per line, and `neighbors apart` with one active line at a time. |
| [Hint order](../package/bench_layered.roc) | Compare `hint order shuffled` with `ascending`, `descending` and `equal` before placement. In `clustered` one large outlier forces the other coordinates into the same bucket. |
| [Force index](../package/bench_force.roc) | Build a quadtree for an evenly spaced row, a reversed row or a column. Compare with `force-hints-distinct` to include the cost of querying the tree. |
| [Graph paths](../package/bench_paths.roc) | Building the adjacency index and finding components in a prepared index, including parallel edges, self-loops and a graph with no edges. The `edge routes` cases measure routing with fixed node positions. Compare `path` and `reverse` with `last duplicate`, which repeats the first link in reverse at the end. |
| [Layered](../package/bench_layered.roc) | One-call layouts and separate ranking, ordering, placement and routing phases by node count. Lane ranks count segments. |
| [Coordinated flows](../package/bench_flow.roc) | Chains, wide flows and port ordering by edge count, collection of distinct port coordinates by port count and lane dependencies by segment count |
| [Layout families](bench_families.roc) | Public operations on generated fixtures, including nested groups, model order, end labels, tree depth, ring order, solver iterations, packing, overlap and routing |
| [Flow layering](../package/measure_flow_layering.roc) | Fixed examples with separate preparation, control and layering measurements. Run this target with `check`. |

To isolate the cost of admitting layer preferences, compare a forward
binary tree with two shuffled trees. Inspect the fitted instruction
exponent as well as the growth verdict at the larger sizes.

```sh
./layered-bench bench 'order preferences binary forward' \
  'order preferences binary shuffled' 'order preferences five shuffled' \
  --sizes=65536,131072,262144 --min-runs=3 --max-runs=3 --no-cpu \
  --output=.roc-star/preference-audit
```

Compare `grouped end labels` and `grouped mixed labels` with
`grouped label control` at the same node count. The mixed case alternates
label heights. To measure packing alone, compare `label gaps blocked`
with `label gaps clear`. The same number of labels retire in one batch,
leaving either many small gaps or one contiguous space.

Compare `label order ordered`, `label order reverse` and `label order ties`
to separate sorting from packing. The shuffled and outlier cases vary the
distribution of coordinates.

For grid ranking compare `rank grid` with `rank grid corner` and `rank grid
diagonals`. The corner case adds one long edge. The diagonals cross every
cell. All three grids have the same minimum ranks. The `tenths` control
assigns fractional weights to the corner case.

Compare `placement index blocked` with `placement index dense` and
`placement index sparse` to measure the cost of mapping port and edge
indices into a subgraph. The blocked case clusters the keys of a
multiplicative hash in a small part of the table.

Use `lane ranks lines` for segments on separate lines and `lane ranks
pairs` for two per line. On one line, compare `touching` with `forward`
and `reverse` to isolate the effect of overlap. The `mixed` case changes
their input order and `bundle` gives every segment a common overlap.
With at least 31 segments, `forward`, `reverse` and `mixed` each need
31 tracks. Check that count against the busiest cut in the
[lane tests](../package/fuzz_route_lanes.roc).

Use `lane dependencies irregular` for flow edges that reach the opposite
layer in a different order. The `interleaved` case reverses every other
edge. Compare `clusters` with `islands` to split the drawing into two
independent groups or many groups of 32.

Use `lane dependencies advancing mixed` for overlapping branches at
both ends of a lane. Compare `balanced` for two ports per end and
`partial` for lanes without a shared span. The `reverse` and
`partial reverse` cases exchange the incoming and outgoing ports.

Use `lane dependencies mixed opposing` to vary port counts while
alternating direction. Compare `mixed separate` to group the directions
and `mixed reversed` to nest the spans. The `mixed bands`, `mixed
asymmetric` and `mixed staggered` cases change which ends have two
ports. Each check fails if ordering falls back to scoring every pair.

Use `lane dependencies mixed shuffle opposing` to permute the far ends
by a stride of 53. Compare `shuffle separate`, `shuffle bands`,
`shuffle staggered` and `shuffle branches` to vary the directions and
port counts with the same permutation.

In `lane dependencies varied equal`, each lane has the same port count
at both ends, ranging from one to five. Compare `varied asymmetric` for
independent counts and `varied many` for up to eleven ports at the far
end. The `varied separate` case groups lanes by direction. Add `shuffle`
after `varied` in each name to permute the far ends by a stride of 53.

Compare `lane dependencies close varied` with `close separated` to
bring neighboring ports within the conflict distance. Each pair pays
the same penalty in both directions. Use `close shuffle varied` to
reorder the pairs at one end. The two `bands` cases use up to three
ports per end. The `nested` case reverses the far end. In
`same direction` both neighbors travel together. The three `unequal`
cases vary the number of ports at one end to break ties.

Use `lane dependencies sparse both` for neighbors whose ports
overlap by one unit at both ends. Compare `lower` and `upper` for
overlap at just one end, `shuffle` and `reverse` for changes to the
far order and `separated` for a control without overlap. The `wide`
case puts 21 ports close to the next group, so a penalty can outweigh
one crossing. Each check fails if the solver scores all pairs.

In `lane dependencies tied cycle`, each third of the lanes ends in
reverse order. The middle third has two ports at each end. Compare
`tied interleaved` to change the input order and `tied acyclic` to
remove the cycle. These checks also fail on a return to pair scoring.

The `search` workloads add distant boxes without changing the intended
path. Compare `search staggered`
with `search nested` to vary how many grid lines cross each box. In
`search tracks`, previous segments cross most vertical lines. The
zero-budget control builds the index without expanding any states.
Compare `search elbow` with `search high bend` to increase the cost of
the one unavoidable turn. The `search wall` case requires a detour.
Each nonzero budget must still produce a path.

Use `grouped nested star` to measure edges that cross a group boundary.
The `grouped model order` case repeats a three-node graph with nested
groups and edge labels. Compare it with `grouped model order default seed`
to see how different ordering choices affect allocation.

For long edges, use `rank longspan`, `rank longspan tenths` and
`rank longspan mixed tenths` to measure ranking by node count before
splitting. Compare `virtual chains longspan` with `virtual chains per
expanded edge` to see how the amount of generated work changes.
Use `compact longspan per expanded edge` to isolate spacing between
aligned blocks, then `place longspan per expanded edge` for placement.

Compare `orient dag` and `orient dag_cycles` to isolate cycle breaking.
Rings and disjoint triangles test ties. A star with repeated edges
exercises the index for high degrees. The scale case `prepare-dag-cycles`
also includes ranking and the rest of preparation.

Use `order dag one round` and `order dense one round` to hold the number
of sweeps constant. The four-round cases can stop early. The path rule
workloads with ordered hints start at a feasible drawing. Compare them
with the seeded starts to see how much time goes to projection. Use
`constrained gap_unpinned` and `constrained gap_unpinned ordered hints`
to measure this cost without a fixed endpoint.

Use `transpose fan` to exercise a hub that moves across an entire layer
through adjacent swaps. In `transpose fan_control` the hub starts at the
other end. Size counts nodes per layer for these two workloads.

Use `order neighbors one` to reverse a layer. Compare `order neighbors
two` with `order neighbors parallel` to add a second neighbor or a
second edge to the same neighbor. The `average` case orders the same
two neighbors by mean position and skips adjacent swaps. Size counts
nodes in each layer.

The first four targets support `bench`. Phase workloads build
earlier phases in `setup`. Read `.roc-star/bench/bench.json` for case
measurements and profiles. `--agent` compares medians with the preceding
run in the same output directory. If hardware counters are unavailable,
use wall time and allocator measurements. Growth fits describe the sampled
sizes and shapes. They do not prove a bound on other inputs.

### Check grid alignment

Run `roc test package/bench_layered.roc --opt=dev` to check the
mixed-span rankings at widths 24, 38, 59, 87, 129, 178, 248, 353 and 444.
The test checks each minimum span, the total span and a fingerprint
of all ranks in node order. It runs outside the timed benchmark.

Doubling every seventh minimum span gives seven different patterns
as the grid width changes. To see whether the linear limit holds for
each one, use the layered benchmark built above. Compare a plain grid,
the same grid with an edge joining opposite corners and a grid with a
diagonal in each cell. The first-span control changes just one edge.
The loop runs all seven comparisons and returns a failure if any
command fails. Check for unjudged limits on machines without
instruction counters.

```sh
failed=0
for remainder in 0 1 2 3 4 5 6; do
  sizes=
  for base in 21 35 56 84 126 175 245 350; do
    width=$((base + remainder))
    sizes="${sizes:+$sizes,}$((width * width))"
  done
  ./layered-bench bench 'rank grid mixed span' 'rank grid first span' \
    'rank grid corner mixed span' 'rank grid corner first span' \
    'rank grid diagonals mixed span' 'rank grid diagonals first span' \
    --sizes="$sizes" --min-runs=3 --max-runs=3 --no-cpu --no-allocs \
    --output=".roc-star/grid-$remainder" || failed=1
done
test "$failed" -eq 0
```
