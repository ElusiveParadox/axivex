# Dataflow evaluation (Phase II item D) — decision: do not implement

Question asked by the plan: does a second dataflow add meaningful educational or performance value for AXIVEX, or would it only add files?

## What was considered

| dataflow | what stays in the PE | what moves | what it would require in this design |
|---|---|---|---|
| output-stationary (implemented) | C[i][j] accumulator | A east, B south | nothing extra: no partial-sum routing, results read from the PEs |
| weight-stationary | one weight per PE | activations and partial sums | a weight-load phase per tile, partial-sum registers/routing between PEs, results emerging at one array edge, tiling over K when K exceeds the array rows |
| input-stationary | one activation per PE | weights and partial sums | same class of changes mirrored |

## Reasoning (qualitative; nothing below was simulated or synthesised)

* Weight-stationary pays off when one weight tile is reused for many activation vectors. AXIVEX jobs are single small matrix products with no
  weight reuse across jobs, so every job would pay the weight-load phase and the extra partial-sum registers.
* The measurements in `reports/benchmarks/p2_performance.md` show the limiting resource is the host write port (one element per cycle), not the array.
  A different dataflow changes the inside of the array and cannot relieve that limit.
* It would add a second controller/scheduler and a second verification matrix (every config, every scenario) for a result that the existing evidence
  already predicts will not move the bottleneck.

## Decision

Keep output-stationary as the single verified dataflow. Revisit only if (a) the write port is widened so that the array becomes the bottleneck, and
(b) a use case with weight reuse (e.g. one weight set against many activation matrices) is added. In that case the first experiment should be a
cycle model in the Digital Twin before any RTL.
