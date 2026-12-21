# Graph layout design

Use this guide when changing an algorithm or its public contract.
The [layout guide](docs/choosing-a-layout.adoc) explains which operation to
call. The [benchmark guide](benchmarks/README.md) explains how to check
the [cost targets](#performance-model) below.

## Scope and boundary

The layout package accepts sizes because spacing depends on the actual
edges of boxes. Two adjacent boxes of widths 40 and 100 need at least 70
units between their centers even before adding a gap. A single spacing
constant cannot account for different sizes.

Callers supply measured node and label boxes. The package computes their
positions, routes and bounds. A renderer can use the same geometry for
a canvas, SVG or print. The layout package has no platform dependency
and performs no effects.

The Mermaid package owns source parsing, diagram semantics, text measurement,
theme choices and SVG generation. It passes measured geometry to the layout
package. Sequence diagrams keep their own timing and lifeline rules. The
[independent browser comparisons](tools/mermaid-oracle/README.md) separate
errors in reading, measurement, placement and drawing.

## Requirements

Choose an API from the structure the caller can provide. A hierarchy
supplies child order directly. A general network needs an edge list.
A directed flow can attach weights and minimum spans to individual edges.
Only inputs that consume these facts should have fields for them.

Make the defaults useful on diagrams of a few hundred nodes. Compare
quality with [metrics](#placement-independent-passes) and inspect actual
drawings. A change that removes one crossing at the cost of moving every
node can make an edited diagram harder to follow.

Preserve output bits across patch releases. Document changes to geometry
when releasing a new minor version. An incompatible public API change
requires a new minor version within 0.x or a new major version. See the
[release checks](CONTRIBUTING.md#release-versions).

## Design principles

Give an algorithm a public name when it offers a different use of the input,
a material tradeoff between cost and quality, or a geometric guarantee
unavailable through settings. Keep alternative heuristics private if they
make the same promise to callers.

Split algorithms into pure phases with explicit inputs and outputs.
Test each phase in isolation and reuse it when the same postconditions
hold elsewhere. Shared calculations must preserve each family's ordering,
validation and cost constraints.

## Data model

Node and edge identities are zero-based source indices. They survive
internal reordering, component packing and routing. Preserve the original
indices in problems as well as outputs. An editor that stores stable IDs
maps them to indices before calling the package.

### Geometry, units, and conventions

Sizes, distances and coordinates are `F64` values in one caller-chosen
unit. Positions are centers. Rectangles use an origin, width and height.
Positive x goes right and positive y goes down. Angles use radians. A
pinned drawing can have a nonzero origin, including negative coordinates.

`Geom.Route` distinguishes a line, a polyline and a chain of cubic curves.
Each route runs from the original source to the original target, even when
a layout reversed an edge internally. Bounds must account for the geometry
returned to callers.

### Ports and edge labels

An `Automatic` attachment lets the router choose a side and position.
`On(side)` fixes the side. `Fixed` also fixes a fractional offset between
0 and 1. An ellipse boundary changes where a path meets the node, while
its full box remains an obstacle. Label anchors follow the input label
list, so an edge can have more than one label.

In an open channel, allow half a label's extent plus the obstacle gap
between its center and the next track when space permits. Check candidate
anchors against nodes, other routes and labels already placed. If none
fits with the requested margin, check the same positions with just the
measured label box before falling back to the preferred anchor.

## Configuration

Where preparation is reusable, `prepare` checks the input and settings
together and returns all independent problems. Successful preparation
yields an opaque value tied to that exact input and those settings.
Rebuild after any edit, including changes to sizes, pins or references.

Keep choices such as seeds and starting positions in run arguments when
they affect only that solve. For example, `Layered.prepare` records the
layering and ordering. `Layered.layout_prepared` can then apply sparse hints
to the same input. `Layered.layout` must produce the same result as those
two operations together, including preparation errors. Other families
can expose a single operation when there is no useful work to retain.

For `PreserveOrder`, start with a position for every real node, including
isolated nodes. Interpolate only the internal points of a long edge.
Process preferred orders in sequence and reject a preference if its end
already reaches its start. On a required chain, reaching one node reaches
all later nodes. Track the earliest reachable position on each chain and
propagate it across links between chains. With k chains this needs at
most k − 1 rounds because a return to a chain can only reach a later
position. Use the general search if more than 64 chains participate or
the index would require more than eight entries per node on average.

Each layer contributes at most one preferred path. When the paths
are disjoint, activate the required ancestors of both endpoints at
the start of each path. Only the new endpoint needs activation on
later steps. If all required edges go backward in the concatenated
order, start a new run at every break as well as every rejected
preference. No edge can lead from an earlier run back into this one.

For mixed directions, label each vertex with its path's first node.
Unhinted vertices share a separate label. If every required edge
stays within one label, a search cannot enter a later path. Reuse the
64 sample bits at each path boundary. The later vertices still have
empty masks. If any edge crosses labels, keep the samples across paths.

For a proposed order `a → b`, search forward from `b` and backward
from `a`. Alternate one link at a time so a large fan on one side
cannot delay a short proof on the other. Meeting at any vertex gives
a return path. Exhausting either side rules one out. The search can
ignore positions outside the interval from `b` to `a` because positions
never decrease along an accepted link. A cached path can prove a
conflict. A missing cache entry proves nothing.

This uses the two search directions described by Haeupler et al. in
[Incremental Cycle Detection, Topological Ordering, and Strong Component Maintenance](https://arxiv.org/pdf/1105.2397#page=6).
Their compatible search pairs arcs according to a total order. Here
positions can tie and each side follows its own queue. The paper's
amortized bound needs the compatibility condition and does not follow
from alternating directions alone.

## Spec classes and their algorithms

### The tree class

`Tree.Input` is a root with nested children, so cycles cannot occur.
Number nodes depth first, parent before children. `Tree.layout` preserves
sibling order, centers parents over their children and gives a common
level to nodes at the same depth. Merging the facing contours of adjacent
subtrees accounts for different box widths. Reuse unchanged contour tails
and store pending shifts separately so a chain stays linear in depth.

`Tree.layout_radial` places generations on rings. The ordered hierarchy
determines sibling order around a ring, and node extents affect spacing.

### The layered class

`Layered.layout` assigns ranks, orders nodes in each layer, places them
and routes edges. These phases optimize different parts of the drawing.

1. Break cycles internally while preserving acyclic input. Report edges
   drawn against the flow in `backward_edges`. On cyclic input, take a sink
   from the right or a source from the left, in that order of preference.
   When neither exists, take the node with the most outgoing edges minus
   incoming edges from the left. The lowest input index breaks ties.
   A bit index tracks the active choices. Only neighbors of the removed
   node need an update.
2. Assign integer layers to reduce weighted edge span subject to the rank
   constraints. Apply layer rules to those ranks. If a single pass in
   declaration order satisfies every rule and edge, keep the result.
   Otherwise group nodes required to share a layer, including all first
   nodes and all last nodes. Propagate minimum spans between groups in
   dependency order. A cycle of positive spans means the rules conflict.
   Non-ranking edges still need routes. Check order rules against
   the resulting layers before expanding any long edges.
3. Insert intermediate points on long edges so neighboring layers can be
   compared directly. A centered edge label can widen a point into a
   reserved box.
4. Sweep through layers in alternating directions. Median ordering uses
   adjacent swaps to remove crossings. Skip swaps when every target
   is at or beyond the furthest target of earlier sources in the same
   gap. Edges sharing a source or target create no strict inversions.
   Average ordering keeps ties in their current order and skips swaps.
5. Balance alignments across the flow while respecting box sizes and gaps.
   Keep `layer_points` in source-to-target order. Straight connections
   pass through these points. The orthogonal router treats them as guides.
   Repeated labels near the same end of a straight route share one anchor.

#### Spacing aligned blocks

Nodes aligned on one vertical line share a horizontal coordinate.
For adjacent blocks A and B, each layer requires
`x(B) - x(A) >= (width(a) + width(b)) / 2 + node_gap`.
When those neighbors repeat, the largest gap implies all the others.
Keep the strongest consecutive bound per source block. Process a
block when all its predecessors have contributed their lower bounds.
This computes longest paths on the acyclic constraint graph. For a
cycle, replay the original constraints in layer order for the bounded
relaxation. Merging bounds can change an intermediate iterate.

See [Eiglsperger, Siebenhaller and Kaufmann](https://jgaa.info/index.php/jgaa/article/download/paper111/2849/2656#page=6)
for compaction graphs and sparse treatment of long edges. Here the
constraint graph can shrink while the ordering and returned geometry
still use every intermediate layer point.

#### Checking pins on one layer

Visit pins in layout order. A new pin must leave room for both
half-widths and the requested gap. Keep the original subtraction
and additions for each comparison. For example, widths 6, 0 and 10
at 0.11, 3.11 and 8.11 pass both adjacent checks at gap zero. The
distance across the middle pin rounds to just under eight.

After checking a pin, discard earlier pins no wider than it. Every
future pin has at least as much clearance from those earlier pins.
The remaining half-widths decrease. Start a new band when a half-width
is at most half the first one in the current band. Check from nearest
to farthest. Once the nearest separation fits the widest member of a
band, skip the rest of that band. The same test with the widest pin
on the layer can end the search.

Each pin enters and leaves the stack at most once. There are O(nB)
comparisons for n pins and B active bands. The exponent range of F64
bounds B. To see why a band needs only a bounded number of checks,
let H be its largest positive half-width, b the new half-width, g the
gap and u = 2⁻⁵³. Centers in the band are at least max(H, g) / 2 apart.
If adding H to b rounds back to b, all members have the same threshold.
Otherwise ub ≤ 2H. Accounting for rounding two additions and one
subtraction, a separation that fits a member but fails the widest
test lies between (1 − 4u)(b + g) and (1 + 4u)(b + g + H). The range
is narrower than 18H + g. Only a constant number of centers can lie
there. Subnormal sums and differences are exact. A zero half-width
forms a band of one.

#### Ranking directed grids

For directed rectangular grids with equal positive edge weights,
[LayeredGrid](package/LayeredGrid.roc) can certify the minimum sum of
edge spans. Sum the rank differences across each row and down each
column. The interior terms cancel. Pair the remaining starts and ends
in boundary order. Each pair contributes at least the longest path
between its endpoints. A tight path for every pair proves optimality.

The construction uses the [Monge property of planar boundary distances](https://jeffe.cs.illinois.edu/teaching/comptop/2020/notes/15-shortest-paths.html#monge-arrays-and-smawk).
Negate the minimum spans to read longest paths as shortest paths in
an acyclic graph. Paths connecting out-of-order pairs must intersect
and can exchange tails. Find the middle path first and search only
the strip on each side for the remaining pairs. For a grid of width
`w` and height `h`, this takes O(wh log(w + h)) time and O(wh) space.

Extra edges change both the constraints and the cost. For a graph
with at most three incoming and three outgoing edges per vertex,
compute longest-path depths with unit spans. Keep the edges that
advance one level and check that they form complete rectangles.
For every original edge, add one unit of supply at its start and
subtract one at its end. Try to reproduce this supply by assigning
a positive count to each nontrivial boundary pair. When the counts
match, the original cost is exactly the sum of the paired rank
differences times their counts. Tightness of every pair still proves
the minimum, provided the ranks satisfy every omitted edge as well.
Checking only the omitted constraints can accept a suboptimal result.

Use the general ranker if recognition, integer bounds or the final
certificate fails. This result concerns ranks before layer rules.
It gives no crossing guarantee.

### Minimizing crossings at fixed ranks

`Layered.layout_exact` counts pairs of edges whose endpoints switch
order between adjacent layers. A long edge occupies a slot in each
intermediate layer. Parallel copies contribute separately. Edges that
share an endpoint in a gap cannot form a strict inversion there.

For a given order of one layer, the best order of all later layers
is independent of the earlier layers. Treat each permutation as a
vertex in a layered graph, as in [Kostitsyna et al., Theorem 3](https://arxiv.org/pdf/1509.00442#page=5).
Here layers can have different widths and the cost between two orders
is the inversion count for the actual edges in their gap. Work backward
from zero cost at the last layer. For each order, store the minimum of
the gap cost plus the next order's cost and remember the winning successor.
Keep the sweep on a tie, then prefer the first optimum in node-index order.

With fixed maximum width, this uses linear work in the number of layers
and edges. The constant can grow factorially with width. Before allocating
the table, count the nonempty permutation prefixes of a row of width
`w` using `p(0) = 0` and `p(w) = w * (1 + p(w - 1))`. Charge this many
choices for each preceding order. If that exceeds the effort cap or
the table needs more than six states per expanded node overall, use
depth-first branch and bound. Six states per node accommodate every
row through width four because `4! / 4 = 6`. This keeps auxiliary space
linear even with a very large effort cap.

Both searches start from four median sweeps. An order with zero
crossings proves the minimum immediately. Check `proven_optimal` before
claiming an optimum. Hard ordering rules applied afterward can invalidate
the proof. Alignment, pins and routing share one implementation with
`Layered.layout`. Count the final routes separately.

### The graph class

`Graph.layout_circular` orders nodes by adjacency and improves the order by
swapping neighboring seats when doing so removes chord crossings. Maintain
the inverse seat map and incident edges so a trial swap can use local
crossing changes. When two hubs meet, index the neighbors of the moving
hub in cyclic order and reuse that index as it advances.

`Graph.layout_radial` uses breadth-first distance from a root to assign
rings. Each component has its own center. The size of each ring depends
on the boxes it must fit as well as the gap from the previous ring.

`Graph.layout_force` balances attraction along edges with repulsion between
nodes. A quadtree lets distant regions act as single masses. The opening
angle controls when that approximation applies. Matching nodes into
coarser graphs lets the solver find a broad arrangement before refining
individual positions. A full set of finite hints can supply the start.

On a row or column, two reflected queries can share one
[Barnes–Hut traversal](https://www.nature.com/articles/324446a0).
First check that paired coordinates sum to twice the root mean, with
zero rounding error. Subtract the operand of larger magnitude from
the rounded sum and compare with the other operand, as in
[FastTwoSum](https://www.tuhh.de/ti3/paper/rump/OgRuOi05.pdf#page=2).
Repeat the check for the stored centers of mass in opposite subtrees.
A split can put ties on one side, and running means can round differently.

Matching masses, widths and reflected centers at every split give
identical opening decisions and opposite displacements. Each split
adds two terms starting at positive zero. Reversing the two terms
preserves their rounded sum. Subtract each finite result from positive
zero to get its partner, including exact cancellations. Query nonfinite
results separately. The check costs one pass over the points and cells.
Spring forces and position updates still follow input order.

For evenly spaced points in order, the tree builder checks that
coordinates and running sums fit on a common binary grid. Each split
must divide the points into two runs whose sizes differ by at most
one. When the count is a power of two, every split gives equal halves.
At each level, moving a subtree and its query by the same number of
grid steps preserves every displacement. The force therefore depends
only on the level and the signed distance to the center of mass.

[Quadtree](package/Quadtree.roc) builds a table for one level at a
time, starting just above the leaves. Measure distance in half steps.
For a cell with 2h points and a query at distance d to its right,
the left and right child displacements are d + h and d − h. Add their
forces in that order. Store positive distances only, using reflection
for negative distances. Stop when the opening test first accepts the
whole mass. The test then accepts all greater distances.

With a fixed opening angle in (0, 1], the number of entries per level
is proportional to the width of one cell. The widths double, giving
O(n) total work. At angle zero the table needs up to n entries at
each of log₂ n levels, giving O(n log n) work. Two buffers suffice in
both cases. These bounds cover the repulsion queries on that grid.
For unequal splits at angle zero, reuse only subtrees with the same
ordered child shapes. Two such subtrees have the same sum at a given
displacement from their first leaf. Compute each shape once per
displacement, from −(n − 1) to n − 1. If the left subtree has h
points, the right subtree contributes its sum from h steps earlier.
A circular buffer stores those delayed values. Adding the two children
in order preserves the rounding of the original tree walk.

At a level with k cells there are at most k shapes. A cell also has
O(n/k) possible split boundaries over all deeper levels. As its origin
moves by one grid step, each boundary passes at most one point. This
gives O(min(k, n/k)) shapes on that level and O(√n) over the whole
tree. The exact queries take O(n√n) time. The buffers hold at most n
values per level, O(n log n) in total. The exact grid check limits the
tree to 27 levels. Other positions and uneven splits at positive angles
still use individual or paired walks.

At angle zero only leaves contribute. An exact grid in arbitrary
input order can use the same sums once its sorted coordinates pass
the spacing and split checks. Restore the original indices after
the sweep. Pinned points still contribute mass. When there are
fewer free queries than reusable shapes, evaluate those queries
individually. At positive angles, insertion order can affect rounded
centers of mass, so sorting the coordinates can change a result.

`Graph.layout_stress` reduces weighted error between drawn distances and
scaled graph distances. The simultaneous update reads the same previous
positions for every node. In exact mode a node's position along a path
or cycle determines its distance to any other node in that component.
For other trees, use the depth of each endpoint and their lowest
common ancestor to compute the number of hops. A preorder index with
range minima gives constant-time queries in linear space. Preparing a
tree or simple cycle takes linear time. If some tree distances overflow,
find the last hop count whose product stays finite. Walk the preorder
backwards, counting pairs that meet at each parent. Merge the shorter
depth counts into the longer ones and reuse the longer list for the
parent. Each depth slot is created once and discarded at most once.
Parallel edges contribute to the distance unit. Count distinct neighbors
when finding hop distances. In a component of size n, two nonadjacent
nodes have only n − 2 possible neighbors between them. If their degrees
sum to at least n − 1, they must have a common neighbor. A source whose
degree plus the component minimum meets this bound only needs to visit
its immediate neighbors.

For other connected components with at least 32 nodes and at most
eight distinct neighbors per node on average, keep the adjacency index.
Call a node with more than two distinct neighbors a junction. If at most
16 nodes and at most a quarter of the component are junctions, store
one row of hop distances per junction. Removing the junctions leaves
paths. A shortest route either stays on one path or reaches a junction
at one of its ends. Take the minimum over the available choices.

With more junctions, visit each source once per pass with a reusable
breadth-first queue.
A source index marks the current traversal, so no pass clears a
graph-sized array between components. Each row takes linear time in
its component size. This keeps working space linear and each exact
step within O(n + P). Only the queue version repeats the searches.
Count all pairs directly when the longest possible distance is finite.
When only one hop fits, count distinct links. Otherwise count finite
distances in a separate pass.

For other components, compare the space for a table of unordered
pairs with the adjacency entries and two words per node. When the
table costs more, try a proper interval order. In this order each
node and its neighbors occupy consecutive positions. Search from
a farthest vertex of minimum degree, then sort each level by the
number of neighbors in the next level minus those in the previous
level. Verify every neighborhood against the proposed order. The
first and last positions must span exactly the distinct neighbors
and the node itself. A failed check leaves the pair table in use.

For a verified order, use the [distance tree of He and colleagues](https://arxiv.org/pdf/2005.07644#page=12).
Make the earliest neighbor of each node its parent. Each level is
a clique and successive nodes have nondecreasing parent positions.
Record depth and postorder, visiting children from left to right.
For nodes at different depths, climb from the deeper one to the
shallower level. The earliest reachable ancestor lies to the right
of the shallower node exactly when the deeper node comes later in
postorder. In that case add one hop to the difference in depths.
Distinct nodes in the same level need one hop.

The two numbers per node give constant-time distances in the original
input order. When only some distances fit, keep a cursor at the first
unreachable position for each start in interval order. Because the
rightmost neighbor never moves left, neither does the cursor.

Each exact step accounts for each unordered pair once when computing
both endpoint updates and the current error. Keep each node's sums
in source order.
Check the error again after the last update.

When every edge between distinct nodes has both endpoints fixed, each
reachable pair stays fixed. Pins can establish this directly. For
aligned nodes, intersect their permitted intervals on each axis.
If the right group's lower bound minus the left group's upper bound
meets each separation, clamping each group's mean to its interval
suffices. A point interval on both axes then fixes every member.
Skip the distance table if the coordinate
and unit bounds guarantee a finite objective. A free isolated node can
still follow its constraints. For extreme values, evaluate the objective
because overflow can prevent convergence.

For a partially fixed component, index consecutive runs of vertices
fixed at the same point. Include a band of zero width on each axis
only when no separation can change the projection. When both endpoints
stay fixed and coincide, their proposed movements cannot affect the
result. For bounded distance units each pair adds exactly one to the
error. Add a run of ones up to the next power of two at a time so
rounding occurs at the same boundaries as for individual additions.
On a path with one free endpoint and all other vertices fixed together,
the free endpoint still needs its entire row. Each remaining row skips
its fixed suffix. With all vertices free the pair count stays quadratic.

Pivot mode stores rows from selected nodes and adjusts their weights to
represent nearby nodes. Reuse the distance tables across runs with
different seeds.

### The constrained class

`Constrained.layout` alternates stress reduction with projection onto the
rules. Reuse the distance tables and updates from graph stress. The default
`Exact` uses every reachable pair. With `Pivots(k)`, distance preparation takes
O(k(n + m)) time and the distance terms take O(kn) per step. These bounds
exclude rule analysis and projection. With a zero iteration limit, skip
distance preparation and project the initial positions. Solve separations,
alignment, containment and pins together on each axis. Solving each kind
in sequence can undo an earlier correction.
Disconnected components may share rules, so packing them independently
could invalidate a result. Report conflicts found during preparation
and compare the final positions with the original rules to populate
`unsatisfied`.

Report a contradictory separation by its original rule index, even after
merging aligned nodes. A positive cycle can raise the lower bounds of
every variable downstream. Only a rule on the cycle explains that
contradiction. Check mutually reachable groups independently. For a
conflict with a pin or band, report the first rule that empties an
interval in input order. A later change to either endpoint can require
revisiting a rule in the next pass.

### Nested groups

In `Compound.layout`, each group chooses its own algorithm. Complete child
boxes first, including insets, headers and minimum sizes. Their parent
can then place them as units. Every graph node belongs to exactly one
group. Group indices use root-first preorder. Orthogonal routing can
reserve space on busy group boundaries before arranging the parent.

In `Layered.layout_grouped`, cross-boundary edges can influence a child's
ranking and ordering. `Together` keeps that child in the coordinated flow.
`Separate(direction)` completes the child flow first and gives its measured
box to the parent. Numeric fixtures exercise these phases independently
of Mermaid syntax and font measurement.

## Placement-independent passes

- `Pack` arranges component boxes on shelves, largest extent first, breaking
  ties by input index. The target aspect ratio controls shelf width.
- `Overlap` separates overlapping boxes while limiting movement. Check
  separation, relative order and stability when applied again.
- `Route` keeps node positions fixed. It chooses paths around obstacles,
  improves interacting paths with bounded sweeps and separates shared
  segments into lanes. Exact waypoints constrain the path. A soft guide
  can be dropped to avoid a collision, reversal or self-intersection.
  Check each pair of nonadjacent legs on a short path. On long paths,
  use the same sweep as the crossing metric and check for overlapping
  legs on each line. A path that alternates axes and never turns back
  on one axis needs only a single scan. During refinement, repeat a
  choice if another route changed in any region it inspected.
- `Metrics` measures crossings, bends, stress, area, aspect ratio,
  separation violations and displacement. Crossing counts use chords for
  curves. Compare the same inputs and measurement conventions across runs.

### Choosing and spacing orthogonal routes

A crossing count cannot detect two connectors drawn on top of one
another. Test path choice, track order and spacing separately. This
division follows Wybrow, Marriott and Stuckey’s
[Orthogonal Connector Routing](https://users.monash.edu/~mwybrow/papers/wybrow-gd-2009.pdf).
Their optimality result concerns a single connector and a cost that
increases with length and bends. Here the router also considers prior
edges, soft guides and a bounded search region. A sweep can improve the
drawing without finding a global minimum.

- **Path choice.** [RouteGrid](package/RouteGrid.roc) searches visible
  moves on obstacle coordinates. The grid is implicit, but the number
  of intersections can still be quadratic. Compare search changes
  against a full search on small inputs. The
  [one-bend visibility graph](https://users.monash.edu/~mwybrow/papers/marriott-diagrams-2014.pdf)
  reduces equivalent paths for the length and bend objective. Moving
  a path around a box can also change which previous routes it crosses,
  so equivalence needs a separate check for that cost.
- **Order.** [Edge Routing with Ordered Bundles](https://www.sciencedirect.com/science/article/pii/S0925772115001133)
  distinguishes crossings forced by the chosen paths from crossings
  introduced by their order on a shared section. For a single channel
  between two boxes, read the ports on each face along the same axis.
  Each pair that changes order must cross inside the channel if the
  paths stay separate and cannot leave it. Increasing the gap cannot
  repair that inversion. Order parallel edges at the lower-indexed
  node so reversing an edge keeps its track. Test reflections too.
- **Spacing.** Hegemann and Wolff express spacing as inequalities
  between ordered segments in
  [A Simple Pipeline for Orthogonal Graph Drawing](https://arxiv.org/pdf/2309.01671#page=8).
  For equally spaced turns in a single opening of width `w`, the
  inequalities reduce to `(k - 1) * gap <= w` for `k` tracks.
  For two or more tracks, use the smaller of the requested gap and
  `w / (k - 1)`. Summing the inequalities proves the upper bound,
  and equal spacing attains it. For example, three turns in eight
  units of space can use a gap of four even if the request was six.
  With no positive opening, use the general path search.
  [RouteChannel](package/RouteChannel.roc) projects the clearance boxes
  onto the turn axis and finds the widest uninterrupted interval. Centering
  the bundle there maximizes the smaller side margin at the chosen gap.

The bound applies to a single opening with a fixed order. It says
nothing about the shortest approach to a port or a different path
around a node. Keep those measurements separate.

#### Which port choices remain open?

[Drawing layered graphs with port constraints](https://doi.org/10.1016/j.jvlc.2013.11.005)
describes how to tighten port constraints as layout progresses.
For a node attachment, `Automatic` leaves the side open, `On` fixes
the side and `Fixed` also fixes the offset. Once port placement has
chosen a point, the channel solver must keep it. To distinguish a poor
port choice from a poor path, replay a small drawing with those points
fixed before enumerating the other permitted assignments.

For example, two ports on the same row face each other across a gap
of width `w`. Their edges turn away from that row. If the straight
approaches need lengths `a` and `b` and the turns need separation
`g`, they fit on the row exactly when `a + b + g <= w`. This checks
only the approaches. The turns must also clear obstacles and satisfy
the order imposed by the rest of each path. Count shared approaches
even if no crossing is visible.

#### When can a port slide remove a shared approach?

Keep the sides and turn columns fixed. Read the row from left to right.
Suppose the order is left port, right edge's turn, left edge's turn,
right port. Both edges leave the row in the same direction. Each turn
lies inside the other approach, so the shared line hides a crossing.

To separate the rows by a gap `g`, the port displacements must satisfy
`|d1 - d2| >= g`. The triangle inequality gives `|d1| + |d2| >= g`.
Sliding one flexible port and its turn by one gap toward the next
bend attains this bound. The approach keeps its length, the next leg
shortens by one gap and the crossing becomes visible. This minimum
applies only to the two offsets with the rest of the drawing fixed.

[RouteEnds](package/RouteEnds.roc) checks consecutive ports in row
order and repeats the calculation with the axes exchanged. It keeps
fixed offsets and elliptical boundaries unchanged. Both turns must
extend beyond two gaps and the new port must clear the corners by one
gap. Source order breaks ties between feasible ends. A batched contact
count rejects the move if another segment or proposed move touches
the swept rectangle and its extra gap. The new approach must also
clear padded obstacles. The router can leave a shared line when these
checks fail, even if changing sides or moving more edges would help.

### What one routing sweep can improve

Hold all but one path fixed. Count proper crossings and shared length
once per unordered pair of paths, then count bends and length once per
path. Compare those four totals in that order, skipping disabled costs.
Only pairs involving the changed path can differ. Comparing the two
paths against the same index with their own edge excluded therefore
gives the same decision as comparing the whole drawing in exact
arithmetic. This explains why a route with more bends can win.

Test this before spacing. Draw parallel horizontal lines between aligned
ports. Give the first line a detour past the last line and back. It
crosses each of the other lines twice. One sweep can recover the straight
line, which has zero crossings and the shortest possible length. The
[sweep test](package/Route.roc) checks the updated segment index too.

The sweep considers one candidate at a time. Two paths may need to
change together, or a better detour may lie outside the search window.
A pass with no change certifies neither a minimum nor even the best
single replacement among all possible paths. Check the final geometry
again after lane spacing and straightening.

Count pairs of edges that cross more than once. Two successive
crossings can enclose a region called a lens. The swap and reroute
operations in [Simple Topological Drawings of k-Planar Graphs](https://par.nsf.gov/servlets/purl/10253548#page=3)
explain how to remove a lens when the curves can move freely.
Orthogonal connectors must also clear the boxes and meet fixed ports.

### When an overlap hides a crossing

Trace two paths from left to right through the same opening. If the
upper path leaves below the other one, they must meet. Counting only
proper crossings gives a shared track a misleading score of zero.
[Edge Routing with Ordered Bundles](https://arxiv.org/pdf/1209.4227#page=10)
distinguishes crossings forced by the paths from those we can avoid
by choosing a different order.

For two isolated, monotone, two-bend paths on four distinct rows,
either order of their vertical tracks gives exactly one crossing
when the port order reverses. Between the tracks, the first path’s
exit runs alongside the second path’s entry. [RouteLanes](package/RouteLanes.roc)
chooses the order with more space between those legs, keeping the
existing order on a tie. The lane sweep already identifies each pair.
Recording the limits of their common opening takes constant work per
pair and at most one entry per edge.

Only the first edge to move can reveal that crossing, and only if its
turn stays strictly inside the common opening. The second edge then sees
the crossing in the index. The ordinary obstacle and occupancy checks
still apply. The argument does not cover larger bundles or paths that
leave the opening.

If the first turn exits on the row where the second enters, the
horizontal legs can overlap instead. Exchanging the columns separates
those legs. It leaves one crossing if the two outer rows lie on the
same side of the shared row, zero otherwise. Require the requested
gap between those rows and check the exchange against the same spacing
constraints as a double crossing. On each axis, consider these contacts
only if there are no double crossing candidates. A blocked contact can
otherwise prevent an independent exchange. This priority can leave
contacts unresolved.

#### When a third turn stands between two shared legs

A sweep reports enough neighboring tracks to preserve order. It can
report the two outer tracks before or after the middle track enters
the sweep. Reflecting a drawing can change the reported pairs.
For each track, record its nearest reported neighbor to the right.
If that neighbor and both outer tracks cross a common interior
row, the outer pair cannot swap independently. Exclude that pair
from exchange selection and grouping. On a common strip this leaves
exactly the consecutive pairs. When all nonempty spans share an
interior row, link consecutive tracks directly in column order.
Elsewhere the test can miss a blocking track. The final spacing check still uses all the walls
and constraints.

For a group with a common interior row and room to pass one another,
read each turn from left to right. Retain the order within each slope.
Turns with opposite slopes and four distinct rows must cross once in
either order. On a shared row, the turn entering from the left must
precede the turn exiting to the right. This is the same
[channel constraint](#ordering-turns-across-an-open-channel) used
when choosing the original tracks.

Link successive turns of each slope. Sort the endpoints by row to
add one more link per shared row. Require at most one entry and one
exit on each row, and at least the requested gap between distinct
rows. A topological order satisfies every link. A cycle rules out an
order under these restrictions. Adding bends or changing the order
within a slope can change that answer.

For example, if A exits where C enters and B must stay before C,
the order A, B, C must become B, C, A. Swapping A and C alone
would reverse B and C. For a proposed order, advance the earliest
available column by the required gap at each turn and apply its
lower bound. If that column exceeds the upper bound, no later
placement can help. Otherwise the full spacing solver still checks
walls and neighboring tracks. Finding the order uses linear work
and space after sorting the endpoints.

### Removing two crossings together

[RouteUncross](package/RouteUncross.roc) handles a lens between two
neighboring turns. Read each path from left to right. Suppose their
vertical legs are A then B, and their four rows alternate in the
order A, B, A, B. If each inner horizontal leg extends past the
other vertical leg, each cuts the other path once. Put B to the left of A and
both crossings disappear. Each path trades length between its two
horizontal legs, keeping its ports, total length and bend count.
Reflect the rows for the opposite slope and exchange axes for
horizontal tracks.

When both paths turn back to the same side, check for nested spans
instead. If both ends of the shorter span cross the longer one,
exchange the two track coordinates. The longer span belongs outside.
For tracks separated by `d`, one path gains `2d` and the other loses
`2d`. This preserves their combined length and the existing gap.
Keep both coordinates fixed during spacing and check the entire
outer span against walls, including the parts beyond the inner span.

#### Ordering several turns together

A turn can cross two neighbors twice each. Exchanging one pair
cannot repair the whole order. As in
[Edge Routing with Ordered Bundles](https://arxiv.org/pdf/1209.4227#page=10),
separate the order of paths from their positions. Here the bends
must remain orthogonal and each approach has a minimum length.

Read each turn from left to right. Look for a common opening where
all the turns go the same way, their vertical spans share an interior
row and every column lies inside every horizontal range. Both sets of
endpoints must agree on a strict order. For downward turns the upper
port must turn farther right. Each inversion on distinct columns
costs two crossings. Reflect vertically for upward turns. Check that
the outer rows of each exchange are at least one edge gap apart.
Checking consecutive port ranks suffices because the distance between
the two outer rows only increases for more distant ranks.

Find connected turns that share a face using a [sweep of overlapping
spans](package/RouteNeighbors.roc). A sweep that includes nearby
disjoint lines can hide an exchange. Check the conditions above on
the whole component. The [small reference](package/fuzz_route_quality.roc)
enumerates every assignment of three or four tracks in eight orientations.

Keep wall clearance independent of track order. Pad each wall at both
ends. The [wall index](package/RouteWalls.roc) finds the nearest wall
on each side of each track. A wall can cover the lower endpoint of
the track or start inside the track's span. A segment tree records
the last wall satisfying either condition during a sweep from each
direction. A box that faces just one turn limits only that turn.

Start with port order. If two consecutive ranks cannot exchange
columns under their wall and approach bounds, preserve their original
order. Keep chains of such pairs together. At each prefix where the
old and new orders contain the same tracks, start a new block.
This lets a free turn pass two neighbors that cannot pass each other.

Link consecutive slots inside each block explicitly. A nearby line
can otherwise hide a required link. External links enter the first
slot and leave the last. If a path between members runs through an
outside track, the resulting cycle rules out the proposed order.

#### Required and preferred gaps

Use the distinction between required and preferred constraints in
[Constraint Hierarchies](https://constraints.cs.washington.edu/theory/hierarchies-92.html).
The order stays fixed during both solves. First request the full
edge gap between reordered turns. Preserve each neighboring distance
up to the clearance margin, even when the spans only come close.

If that fails, keep the order and sweep the closed spans in the
proposed order. Each neighboring pair keeps its old separation up to
the requested edge gap. For omitted pairs, summing the distances
along the ordered path gives at least the old separation by the
triangle inequality. Capping each term still preserves the capped
total. An existing close run can grow longer.

Disjoint vertical spans can still bring their horizontal legs too
close together. Sweep upward and downward turns separately to
protect the order of nearby legs. When disjoint turns go in
opposite directions, the two closest horizontal legs both extend
left or both extend right. Their endpoints can pass each other
without starting an overlap. The other endpoints are too far away
if both vertical spans are at least one gap long. For short turns
check both low ends and both high ends separately. Include fixed
tracks and detours in both directional sweeps.

For example, take an opening eleven units wide with two five-unit
approaches. Tracks at five and six can trade places. Requiring two
units between them leaves no solution. Keeping the original one
unit removes both crossings. The [small reference](package/fuzz_route_quality.roc)
enumerates integer positions and checks both feasibility and the
preferred gap. Rounding both positions down preserves every integer
bound on their difference.

Propagate upper limits backwards through the graph. Visit tracks
in topological order. For a channel with several turns prefer the
coordinates of its assigned slots. For an isolated pair keep each
turn as close to its old coordinate as the interval allows. Recheck
distances after rounding. Equal coordinates need a separate sweep because
an order alone cannot distinguish touching from crossing. Keep
the original placement on that axis if two blocks need the same
track, a cycle forms or the constraints fail.

The preference applies to the whole axis. This solves spacing for
one proposed order. It can miss a feasible subset of swaps or a
path around another box. Each neighbor sweep emits at most two
links per span. Storage is linear. For n spans with d distinct
endpoint coordinates, the wall index takes O(n log(d + 1)) time
after sorting. It runs only when the drawing has walls and the
overlap sweep finds a possible exchange. The [playground test](playground/test_routing.mjs)
counts crossings by edge index so parallel edges remain distinguishable.

### Separating segments on one line

Four return paths can approach the same line from alternating sides.
Suppose their turns span 0–30, 20–50, 40–70 and 60–90. Both inner
turns have one earlier and one later neighbor. Centering each turn
among its neighbors leaves those two on top of each other from 40 to
50. Two alternating tracks separate all four.

[RouteLanes](package/RouteLanes.roc) solves
[interval partitioning](https://www.cs.princeton.edu/~wayne/kleinberg-tardos/pearson/04GreedyAlgorithms-2x2.pdf#page=3)
for movable segments on each line. Process starts in coordinate order.
Each end releases a track once. Reuse the earliest released track,
including one that ends exactly at the next start. Open a new track
only when every track is occupied. At that cut the new segment and
all active segments need different tracks, proving the count minimal.
Center each connected group independently. A common overlap lets us
assign one track per segment in input order. Otherwise the sweep takes
linear time and space after ordering the endpoints.

The minimum holds for the original spans with free track order.
[The lane test](package/fuzz_route_lanes.roc) checks pairwise separation
and the width implied by the busiest cut. Fixed ports, obstacles and
crossings can prevent a proposed move. Measure the finished drawing
separately. A strip with prescribed port order has additional constraints.

### Ordering turns across an open channel

When all paths cross the same empty strip between two parallel faces,
[RouteChannel](package/RouteChannel.roc) can place their turns together.
Read each path from left to right, rotating the drawing if needed.
Require distinct ports on each face and straight or two-bend paths.
A straight path already crosses exactly the turns that span its row.

Project each vertical segment onto the vertical axis. Group the closed
intervals that overlap, including through a chain of neighbors. Separate
groups can reuse the same tracks. Within each group, start with a distinct
track for each turn. This can use more tracks than the maximum number of
intervals across any cut, the
[channel density](https://people.csail.mit.edu/rivest/pubs/RF88.pdf#page=2).
In a crowded group the actual spacing can fall below the requested gap.

For turns that advance toward larger row coordinates, put the one with
the larger starting coordinate further left. For turns toward smaller
coordinates, put the one with the smaller ending coordinate further left.
These orders prevent two paths whose endpoints keep their order from
crossing twice. Turns in opposite directions with overlapping interiors
have reversed endpoints and cross once on distinct tracks.

When a left port and a right port share a row, the path from the left
must turn before the path to the right. This is the
[vertical constraint in channel routing](https://publications.csail.mit.edu/lcs/pubs/pdf/MIT-LCS-TR-291.pdf#page=92)
with the axes exchanged. Merge the two orders by taking a ready turn
from the head of either list. Two cursors visit each turn once after
the coordinate sorts. If both heads are blocked, keep the turns already
placed and check which of the remaining dependencies are necessary.
If those dependencies form a cycle, split turns across tracks as
described below. Use the general router if rounding merges tracks,
moves one outside the opening or leaves no usable intermediate row.

A successful assignment gives exactly one crossing per inverted port
pair and no shared segments. The proof fixes the ports and confines the
paths to this strip. It leaves the choice of node order, detours and
routing through multiple layers to other phases.

#### What a blocked order tells us

Consider two paths exchanging rows, one going from 0 to 2 and the
other from 2 to 0. Whichever turns first must exit on the row the
other still occupies. Equal tracks share the vertical segment.
Widening the strip cannot help. This is the two-terminal conflict
in [Rivest and Fiduccia](https://people.csail.mit.edu/rivest/pubs/RF88.pdf#page=2).
With room for an intermediate row, adapt [Deutsch’s dogleg](https://my.ece.utah.edu/~kalla/phy_des/doglegcr-1.pdf)
to meet the crossing bound. Move the first path from
0 to 1, the second from 2 to 0, then the first from 1 to 2 on three
successive tracks. The paths cross once. The first path gains two
bends, the minimum possible increase for horizontal approaches at
both ends. This construction assumes the intermediate row is clear.

#### Finding a clear strip inside a drawing

[RouteUncross](package/RouteUncross.roc) collects neighboring turns
whose two rows are reversed, including turns on the same track.
[RouteStrip](package/RouteStrip.roc) checks the ports again after
both axes settle. Each path must have two bends and run across the
opening. Keep the requested approaches at both ends and fit three
tracks a gap apart. Halfway between the rows, leave at least one
gap to either side. If rounding reduces a clearance, keep the paths.

Enclose the old and new tracks and the changed parts of the approaches
in one rectangle. Expand it by the larger of the edge and obstacle
gaps. Each request must intersect itself and all six original legs.
Any further contact with a box, segment or another request vetoes the
move. This also prevents simultaneous moves from interfering. The
rectangle can reject a usable opening, for example when an unrelated
segment occupies an unchanged corner.

For a bounded number of requests, count contacts directly. For
larger batches, sweep the rectangle endpoints from left to right.
At the right side count all starts in the vertical range.
Subtract the ends strictly before
the left side. Process starts first on ties so touching counts.
Prefix sums over the request endpoints count vertical intersections
without listing pairs. For r rectangles and c requests, this takes
O(r log(c + 1)) work after the coordinate sorts and O(r) space.
Only then pass a clear pair to [RouteChannel](package/RouteChannel.roc)
for the three-track construction.

#### When a different order suffices

The two sorted lists can also introduce a cycle. Take A from 0 to 3,
B from 1 to 2 and C from 2 to 0. The shared rows require A before C
and C before B. The increasing list puts B before A even though their
spans nest. In track order A, C, B, all three pairs cross exactly once
with no overlap. A blocked merge alone cannot prove a detour necessary.

The [channel test](package/fuzz_route_quality.roc) checks all six orders
for three turns. If a path turns before another, compare its exit row
with the other's entrance row. Equality gives a shared segment. Each
of those rows strictly inside the other path's vertical span contributes
one crossing. Require one crossing for reversed ports and zero otherwise.
Disjoint spans on one track can always be separated without affecting
this test. Only the tests enumerate orders.

#### Finding the required order

Suppose a path goes from row `a` to row `b`, with `a < b`. Before
placing it, look for any unplaced path from `c` to `d` with either
`c = b` or `a < c < b < d`. The first would share the exit row.
The second would cross twice. Reverse the inequalities for `a > b`.
These are the only ways a pair can share a segment or cross twice on
distinct tracks. Otherwise the order of the ports determines whether
the pair crosses once or never.

Either head chosen by the merge satisfies these conditions. A path
that would cross it twice would have come earlier in the same list.
This explains why the merge can keep its prefix. At a blocked pair of
heads, follow the required predecessors in depth-first order. A turn
with no predecessor left can go next. Finding an ancestor proves a
cycle of necessary constraints. With two bends per turning path and
fixed ports, no track order can then meet both requirements.

[RouteDependencies](package/RouteDependencies.roc) checks shared rows
directly using the port index. Turns sharing a row belong to the same
component, so one edge-to-turn mapping suffices for the drawing.
A double crossing needs two turns in the same direction whose
endpoints alternate. Sweep each direction in order of lower endpoints.
Keep active spans in decreasing order of upper endpoint. Remove spans
that end at or before the next start.

Insert a new span by shifting smaller upper endpoints to the right.
Every shift identifies one dependency. The shifted span starts earlier
and ends strictly inside the new span. Conversely, every pair with
alternating endpoints causes just such a shift. If the spans only
nest, touch or stay separate, there are no shifts.

For `k` turns left by the merge, reserve space for at most `k` such
pairs. If they fit, the sweep and traversal take O(k) time and space.
Each turn enters and leaves the active list once, and each stored pair
is visited at most once during traversal. No sorting is needed when
each turn has at most one such predecessor.

The number of pairs can be quadratic. On the first shift beyond the
storage budget, discard the list and index starts by row in a segment
tree. Store the minimum and maximum destination ranks in each range.
After checking the shared row, query the open span for a destination
beyond the exit. Keep a turn in the index until it takes a track.
Each query discovers a turn, finishes one or proves a cycle. This
takes O(k log k) time and O(k) space.

#### Keeping the same order with either representation

The tree visits levels from the leaves up and breaks ties by the
furthest destination in the direction of travel. Where a turn has
several predecessors, the list must visit them in this same order.
Number the leaves as in the tree. At level `h`, dividing a leaf
index by `2^h` and rounding down gives its ancestor. A candidate
belongs to the highest level where it still has a different ancestor
from both excluded endpoints. For one endpoint this is the highest
bit where its leaf index differs from the candidate's. Use the
smaller of the two bit positions.

Two bucket passes, first by destination rank and then by level,
reproduce this order in linear time. There are only `2k` endpoint
ranks and at most 64 bit positions. Whether the pairs fit in memory
therefore has no effect on which path gets the first track.

#### Breaking a cycle with one extra track

Reconsider the whole group, including the prefix, so the extra track
fits inside the opening. Consider two orders, one with all decreasing
turns first and its mirror. Read the rows in reverse for the mirror,
then apply the same ordering rules within each direction.
Only a shared row where an increasing path starts and a decreasing
path finishes can block the first order.

On one new track before all the turns, move each such start halfway
toward the next larger port row on either face. Include straight paths
when finding that neighbor. The moves occupy disjoint intervals, pass
no other port and preserve the order of starts. Each moved path can now
finish in its original position in the increasing list. The same crossing
argument applies, and each split adds two bends without adding length.
For the mirror order, move decreasing starts toward smaller rows.

Among the two representable orders, choose fewer splits, then greater
minimum clearance to the adjacent rows. Break a tie by moving increasing
starts. This takes linear time and space after sorting the ports. It
achieves the crossing bound but need not minimize bends across all
possible ways to split turns.

#### Spacing ordered turns

An enclosing turn can meet many disjoint turns. The inner turns can
share one track. To find the widest uniform gap, use the
[separation constraints of Hegemann and Wolff](https://arxiv.org/pdf/2309.01671#page=8).
Wherever two closed spans meet, keep the left turn at least one gap
before the right one. A chain of `h` turns needs at least `h - 1` gaps.

When all decreasing turns precede all increasing turns, two stacks
give the longest chain without listing the pairs. Sweep toward larger
rows. Count tracks from the left for decreasing turns and from the
right for increasing turns. Pop completed spans from each stack until
its top still covers the current row. A new turn goes one track deeper
than its own stack's top. Every active turn on that side meets the new
one, so the newest active turn has the greatest depth.

An initial move reserves the first track only for decreasing turns
that meet it. These are exactly the turns covering its starting row,
since the move stops before the next port. One cursor over those rows
suffices. Each move lies inside the span of the decreasing turn ending
there. That turn already separates the move from any increasing turn
that meets it.

Every chain can switch from decreasing to increasing at most once.
At the switch the two depths add. Their maximum sum over the sweep
is both necessary and sufficient. Placing each turn at its depth from
its own side preserves every required gap. Each span enters and leaves
a stack at most once, so the sweep takes linear time and space after
sorting.

Use the two stacks for split turns and for crowded two-bend groups
that allow one direction to go entirely first. A row common to every
turn already forces distinct tracks.

When the directions must interleave, [RouteTracks](package/RouteTracks.roc)
solves the same constraints in the chosen turn order. Give each turn
the earliest position allowed by the turns before it. In units of one
gap, this is zero for an independent turn or one plus the greatest
position of any earlier turn it meets. A chain ending at that turn
requires at least this much room, so the greatest position over all
turns gives the minimum width in gaps.

Keep the greatest depth at each row as runs of constant depth. Sort
endpoints together, putting starts before ends on ties so a shared
endpoint counts as an overlap. Read the maximum over the runs a turn
covers, then replace that range with the new depth. Each turn adds
at most two boundaries and each boundary can be erased only once.
[SlotSet](package/SlotSet.roc) finds the next boundary in at most
eleven levels of 64-bit words. Each pass takes linear time and space
after sorting, even when every pair of turns overlaps.

Read the order backwards to find the latest positions within that
width. The average of the earliest and latest positions preserves
every separation inequality, since both assignments satisfy it.
This centers turns with room to move. The largest uniform gap is
the opening width divided by the required number of gaps, capped
at the requested spacing. The bound fixes the order of overlapping
spans. Another order can change both the bound and the number of
close pairs.

#### Facing ports that extend past each other

For facing ports the interval sweep assumes approaches through the face
centers. If the ports extend past each other, the path must turn back.
Use the perpendicular opening between the clearance boxes when there
is one. A path that starts and ends along the same axis and reverses
direction between the boxes needs at least four bends.

With compatible port order, put the return segments in reverse order
across the opening. The port nearest the opening takes the shortest
outward run. Each successive run on that face must extend at least
one gap farther to stay separated. The order reverses at the other
face. For `k` tracks at gap `g`, the two extensions of each path add
up to `(k - 1) * g`. These lengths attain the lower bounds on both faces.
This argument assumes the paths fit without meeting other obstacles.

Check each actual port against the obstacles. Fall back to path search
when it cannot use its track. An unobstructed track depends only on
the boxes and ports, so another edge cannot change its selection.
Keep checking edges with soft guides because a later sweep can recover a
guide. Check general lane separation separately. It can still move a
segment after refinement. For example, two tracks in a quarter-unit
opening with eight units of clearance on each side need 16.25 units
of outward travel per route. With a requested gap of six, the final
approach pass can extend one leg to fourteen units, bringing the sum
to 22. Test the minimum before that pass and the allowed extension
afterwards.

Use a rectangle to test whether two paths are interchangeable. Place
the ports at opposite corners and allow either departure axis. Both
paths around the perimeter have one bend and the same length. A short
vertical connector crossing only the top side makes their crossing
costs different. A search that keeps only one representative must
preserve the cheaper choice for either placement of that connector.
Compare the cost with the reference search, and check the final drawing
separately after spacing.

An endpoint can lie inside the margin of another node. Clip the
facing sides of that margin to the endpoint while retaining the node
box. This keeps the box in the visibility search. An endpoint inside
the actual node still prevents a clear path.

### Counting bends at the ports

For a detour, the search state is a point and an arrival axis.
If a port segment precedes the detour, start on its axis. Charge
the turn into the following segment **before** adding a goal state
to the queue. Otherwise the first goal removed from the queue can
cost more than another arrival after joining the ports. Manhattan
distance remains a lower bound because turn and contact costs are
nonnegative. The [reference Dijkstra search](package/fuzz_route_search.roc)
charges these costs on separate source and sink edges. It checks all
nine combinations of free, horizontal and vertical ends.

The [minimum-turn argument for connector routing](https://users.monash.edu/~mwybrow/papers/wybrow-gd-2009.pdf#page=7)
also gives a way to save expansions without changing the queue order.
Once a complete path has cost `C`, consider a partial path of cost
`g`. If its current line misses the goal or its axis differs from the
required exit axis, completing it costs at least one more turn.
Skip it only when `g + bend_penalty > C`. The comparison keeps ties.
Adding just one unavoidable charge remains a lower bound even when
each addition rounds separately. The origin may leave freely and a
goal has already paid its last turn, so exclude both from this test.

### Deferring distant moves

[Partial expansion](https://tzin.bgu.ac.il/~felner/2014/EPEAJAIR.pdf)
reduces the number of successors a search puts on its queue. Here
each direction gives an ordered sequence of visible moves. Scan up
to the expansion budget in each direction and at least as far as
the goal's projection when visible. Beyond that projection, travel,
contact count and Manhattan distance to the goal cannot decrease.
The first deferred estimate bounds the entire remaining sequence.

Keep the smallest deferred queue estimate and the smallest cost
including any unavoidable turn. These minima can come from different
moves. If the second bound exceeds the cost of a known path, no
deferred move needs an expansion. Otherwise, when the next queue entry
reaches the first bound, even on a tie, restart once with all visible
moves and the original budget. Until then no deferred move could have
won the queue comparison. This preserves the path and budget outcome
of the full search. The limit controls the cost of generating moves.
It provides no worst-case linear bound.

### Room for the first and last turns

[RouteApproach](package/RouteApproach.roc) uses a restricted version of
[constrained nudging](https://arxiv.org/pdf/2309.01671#page=7).
Keep ports and node sides fixed. First move equal coordinates together and
preserve their strict order on each axis. An orthogonal intersection
depends only on those comparisons, so a move cannot add a crossing,
create a junction or merge bends. Independent segments that happen
to line up can constrain one another even far apart.

Aim for one lane beyond the obstacle clearance. Pin a line when two
approaches would move it in opposite directions. Between adjacent
lines keep the target separation or their existing distance, whichever
is smaller. Each line now requests space in at most one interval.
For two requests sharing an interval, divide spare room equally up to
the smaller request and give the other request any remaining room it
can use. This maximizes the smaller allocation first. Check the gap
after rounding. The two sweeps use linear space and linear work after
sorting the coordinates. Fixed waypoints, group crossings and shared
trunks require additional anchors, so those drawings skip this pass.

#### When a distant line blocks an approach

An arrow may need a longer final segment even when two unrelated
boxes already have enough space between them. In Routing v1 seed 22,
the first route can extend its final segment from 8 to 14 units.
Keeping every line in order would prevent this move.

After separating touching corners, apply
[separation constraints](https://arxiv.org/pdf/2309.01671#page=8)
to the turns that still need room. Use the larger of `edge_gap`
and `obstacle_gap` to decide which spans are near enough to
interact on the other axis. Farther apart, even coincident lines
already have the requested clearance. Sort spans by start, then
stably by coordinate. On each coordinate, merge connected spans into
one track. A distant box no longer pins the whole coordinate.

Keep ports, walls and reversals fixed. Every path through a movable
track enters and leaves on opposite sides, so one leg gains the
length the other loses. Each turn keeps the sum of the two gaps to
its own incident ports. Between nearby tracks keep `edge_gap` and
against a wall also keep `obstacle_gap`. In each case, a smaller
existing distance becomes the lower bound. A track with conflicting
requests has no preference of its own.

Try each goal up to the nearest adjacent wall that overlaps the
expanded span. If every adjacent gap keeps the larger of the two
clearances or its original size, all the constraints hold. Otherwise
build only the constraints needed to preserve nearby gaps.

[RouteNeighbors](package/RouteNeighbors.roc) sweeps perpendicular to
the movement. Represent each parallel segment and box side by its full
span. Include the ends of perpendicular segments as points. A span
stays active while the next start is at most one target gap beyond
its end. Track the number of active spans on each line.

When a line becomes active, link it to its immediate neighbors in
coordinate order. Every active pair is then connected by an increasing
path. When a line leaves, the constraints through it still hold, so
there is no need to link its neighbors again. Each span adds at most
two constraints. For a target gap `g` and successive original distances
`a` and `b`, the two lower bounds sum to at least the direct bound,
since `min(g, a) + min(g, b) >= min(g, a + b)`.

The same argument would fail if just the final link to a wall
carried a larger bound. For example, a segment at 13 can hide a wall
at 14 from a turn at 2. With an edge gap of 2 and a wall gap of 8,
the turn must stop at 6. In reverse order, pass the closest reachable
wall to each predecessor. This includes every wall with a nearby
span. A chain of spans can also reach a more distant wall and
conservatively limit movement.

#### Moving a chain of tracks

[RouteSeparation](package/RouteSeparation.roc) buckets the links
by their lower endpoint. A reverse scan computes each track's
farthest feasible position to the right. Each successor limits it
by the successor's own bound less their required gap. A forward
scan propagates requests up to those limits. For example, if tracks
at 8 and 14 need six units between them, a request to move the first
to 14 also moves the second to 20. A port limiting the second to
16 stops the first at 10. Reflect the axis to compute the requests
to the left using the same links.

The constraint graph follows [Hegemann and Wolff](https://arxiv.org/pdf/2309.01671#page=8).
Their constrained nudging method uses a linear program. Here we
choose a priority for the two requests that can compete for space.
In each direction, propagate the arrow request twice in the same scan.
The required position uses the smaller of the original gap and
`edge_gap`. The preferred position uses the full `edge_gap`. Both
stop at the same feasible limit. For example, suppose two tracks
start at 0 and 3 and the first needs to move to 6. Place the second
at 12 if possible. If it must stop at 9, keep the first at 6.

Use one rule to combine two directional bounds. Keep the candidate
if it lies between them, otherwise take the nearer bound. When the
bounds conflict, take their midpoint. Apply this rule to the original
position with the preferred bounds, then to the result with the
required bounds. The second application reserves room for the arrow.

Both sets of bounds respect the minimum gaps. Propagation adds at
least the minimum on each link, and the reverse scan ensures that
even the cap leaves that minimum. The combining rule is nondecreasing
in all three arguments and shifts by the same amount when they shift
together. If all three inputs at the next track increase by at least
the minimum gap, so does the result. This holds for both applications
in real arithmetic. Check the result after rounding before applying
the move. The rule does not minimize the number of short approaches
or close pairs in the drawing.

At each perpendicular segment, both ends keep their order relative
to every parallel segment they could meet. This preserves crossings
and contacts. Use the resulting geometry for the other axis.

Coordinate sorting uses a bounded number of passes over fixed-width
keys. [SlotSet](package/SlotSet.roc) finds the next active line in at
most eleven levels for U64 indices. The sweep uses linear time and
space under those assumptions. The quality fuzzer enumerates every
nearby pair on small inputs. It checks for an increasing path and
compares the positions from the two sets of constraints.

#### Maximizing the smallest lane gap

When a request needs propagation and lanes remain crowded, keep the
required bounds from the two directions. A conflict fixes that track
at the midpoint. Within these bounds, maximize the smallest gap up to
`edge_gap` independently in each connected component of the constraints.
Only parallel runs with positive overlap and at least one movable
track participate in this objective. A point or a nearby corner still
constrains order. Sweep again using strict interior overlap because
a point on an intervening line can hide two parallel runs.

For example, fix tracks at 0 and 12 with three more at 1, 2 and 3.
The first interior track must reach 2. Reserve six units for the
last gap. The three remaining gaps share six units, so none can
guarantee a common minimum above two. Positions 2, 4 and 6 attain it.

For a proposed gap `g`, each participating link adds the larger of
`g` and its required distance. Every other link adds its required
distance. Visit tracks in order, placing each as early as its lower
bound and incoming links allow. If any position exceeds its upper
bound, no placement can fit. Otherwise these positions prove feasibility.

This is a [parametric path problem](https://www.cs.ucr.edu/~neal/publication/Tarjan91Faster.pdf#page=2).
Negating the lengths turns each maximum into a choice between a fixed
cost and a cost of `-g`. Here all links point forward. Keep the path
that sets each earliest position as `base + steps * g`. A path that
exceeds a limit `h` proves `g <= (h - base) / steps`. This bound holds
even if a different path determines the next trial. Start at the
requested gap and reduce it to the tightest bound in each component.
The first feasible upper bound is optimal in real arithmetic.

After 64 scans, any unresolved search uses at most 64 bisections on
the ordered bit patterns of nonnegative finite gaps. Each scan uses
linear time and space. At the chosen gap, scan backwards for the last
feasible positions. Scan forwards to keep each track as near as possible
to its preferred position given earlier choices. If rounding violates
a required bound, retain the original feasible placement. The result
applies to that axis and those tracks. Other paths or a different order
can admit wider spacing.

#### Separating corners that meet at a point

Two paths can turn at the same point without sharing any length.
Neither a crossing count nor a search for overlapping tracks detects
the apparent junction. Moving the whole line keeps the contact.

Consider horizontal spans on a row without a port or box side. Sort
them from left to right. Join spans into components using closed
intervals. A chain can separate when consecutive spans meet only at
their endpoints, each path goes through the row without turning back,
and the vertical legs extend in opposite directions at each contact.
Leave other components in place.

At the contact, the span whose leg continues toward smaller coordinates
must take the lower coordinate. The opposite order would overlap the
vertical legs. Since each path enters and leaves on opposite sides,
this order continues along the chain. Moving each span between its
outer endpoints lengthens one leg by exactly the amount the other
shortens. The number of bends stays the same.

Keep the clearance to the nearest box side and the full approach
distance to the nearest route line, or their existing distances if
smaller. Check both bounds even when a wall hides a port. Adjacent
free rows divide the available space using the same rounded calculation
from both sides. Within that interval, fit the largest uniform gap
up to the requested spacing and center the chain as close as possible
to the original row. If two positions round together, leave the chain
in place.

Distinct rows stay in strict order. A vertical segment passing through
the row still passes through it. A vertical segment ending on the row
must belong to a span there, so the component check accounts for that
endpoint. Thus the only contacts removed are the ones between
consecutive spans. The same argument applies to columns. The
implementation moves columns first and uses their new positions
when ordering the rows.

The lane sweep records which axes can have touching spans. Changing
lanes or straightening a detour invalidates that information. Each
point participates in at most one row and one column. Each intervening
wall is visited at most once from each side. The extra work and space
are linear after coordinate sorting.

### Straightening a monotone path

When a path alternates horizontal and vertical legs and never reverses
either coordinate, a shortcut can only extend the two surviving legs.
It preserves the port directions and cannot introduce a self-crossing.
A zigzag can also use local checks. Take a path that advances to
the right and steps up and down, with horizontal legs at both ports.
A shortcut combines two horizontal runs and two vertical steps.
The horizontal distances add. The vertical steps may retrace each
other, but their column stays strictly between its neighbors. The
same argument works after reflection or rotation.

Check the original path against boxes and port escapes, then check
only the replacement segments. If the original path kept the requested
distance from other edges, preserve that clearance on each edit.

[RouteStaircase](package/RouteStaircase.roc) stores the scanned prefix
and the remaining suffix in one array. Each edit removes at least
two bends. Reconsider the windows of five points touching each edit.
When a short horizontal run joins opposite steps of equal height,
the full scan leaves a point splitting the resulting horizontal run.
Moving just half that run would introduce a diagonal. Record the split
until the next edit, then reconsider its neighbors too. Restore the
point if the scan finishes first.

At the first split, compact the array once. Keep two sets of links
by index, one for the surviving points and one for the windows still
to check in path order. Each edit adds at most six nearby windows
and three at the previous split. Even when two distant peaks take
turns cancelling steps, the intervening windows stay out of the queue.
Since each edit removes at least two bends, the scan uses linear
space and makes a linear number of local queries. Query cost depends
on nearby geometry and the spatial index. Paths that reverse on both
axes still need a full check for distant intersections.

## Determinism and numerics

The same version, input, settings and run arguments must produce identical
bits. Use source indices as final tie-breakers. Keep iteration order stable
and derive all randomness from the run seed, including perturbations for
coincident positions. A fixed default seed makes reruns reproducible.

Give iterative work a hard cap alongside any convergence test. Reject
non-finite inputs during preparation. Guard divisions by zero and avoid
overflow in intermediate calculations. For example, `Geom.hypot` scales
its inputs before squaring them. Verify finite output and deterministic
behavior in built binaries as well as module tests.

## Performance model

These budgets guide implementation and review. Check each on native
optimized builds before claiming it holds. Let n count nodes, m edges,
k pivots, C generated separation constraints, c component boxes and
P unordered pairs of nodes that can reach each other.

| Phase | Cost target |
| --- | --- |
| Validation and adjacency construction | O(n + m), plus algorithm-specific preparation |
| Tree placement and radial projection | O(n) |
| Applying layer rules to initial ranks | O(n + m + number of rules) |
| Layered ranking, ordering and coordinates | Near-linear per sweep in the expanded graph, with capped sweeps |
| Force iteration | Target O((n + m) log n) with approximation. At angle zero allow O(n² + m), or O(n√n + m) on an exact regular line. |
| Stress iteration | O(nk) with k pivots, O(n + P) with exact distances |
| Overlap removal | O((n + C) log n) |
| Component packing | O(c log c) |
| Orthogonal routing | One interval sweep per directed bundle and axis, O(k log k) for k unresolved channel turns, plus visibility searches and bounded refinement for other paths |

Target O(n + m) working memory for sparse phases, including O(n) for the
quadtree. Account separately for exact force buffers, intermediate layer points, generated
constraints, routing structures, returned geometry and stress distance
tables. For example, a long edge can cross many layers, and storing all
pair distances can take quadratic space. Doubling nodes in a dense graph
can quadruple the edge count before any layout work starts.

Scale targets are 100,000 nodes for trees, 10,000 for layered drawings
and 10,000 to 100,000 for force and pivot stress layouts. Run
`blueprint run bench -- scale` and `blueprint run star -- growth` to check
those targets against the recorded fixtures (see
[the benchmark guide](benchmarks/README.md)).

## Degenerate inputs and the failure posture

Check empty graphs, isolated nodes, coincident positions, zero-size boxes,
loops, parallel edges and disconnected components wherever the input type
allows them. Test each routing choice separately. For example, a straight
self-loop in a flat layered drawing is a zero-length line at the center.
Orthogonal routing gives the loop an exterior path.

A valid pin is exact. Report conflicting layer and gap requirements at
preparation. After successful preparation, a layout must always return a
result. A capped search or an unsatisfied constraint belongs in the result
where the caller can inspect it.

## Package and module layout

The [layout entrypoint](package/main.roc) and
[Mermaid entrypoint](package-mermaid/main.roc) list the public modules.
Only a module's namesake type exposes associated items to importers. Keep
solvers and phase helpers private. Inspect the generated reference for
both packages after a public change, including the actual imports needed
to use each operation.
