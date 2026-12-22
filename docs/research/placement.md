# Sparse elastic placement

The L2 norm opens an elastic on every intermediate and spreads the violation
over all of them. "Sparse" placement first decides *where* an elastic is allowed,
then solves with only those. It ships as two norms: `batch`, shown as "Sparse
(Phase-I)", and `smart`, shown as "Sparse (static)".

The theory of where elastics are necessary is in
[elastic-necessity.md](elastic-necessity.md). Evidence tags are explained in
[README.md](README.md#evidence-tags).

## The definition

Decided by the maintainer on 2026-07-10:

> An elastic belongs on a group only if, without an elastic somewhere in that
> group, the problem is infeasible or has only the trivial zero answer.

An elastic anywhere else is a bug, whatever numeric advantage it brings. Two
things follow.

- **Physical size is not an argument.** If the necessary set concentrates a large
  import on one material, that is information the user can act on. An earlier guard
  that opened more elastics to shrink such flows was itself a violation of the
  definition. It was removed from `batch`.
- **A minimal set is required, not the smallest set.** Several minimal sets
  usually exist.

A *group* is one base material: all its temperature variants, imports and dumps
together.

## How `batch` works

**Verified** in `manage/pre_solve.lua` and `solver/placement.lua`.

1. Solve the ordinary all-open L2 problem. Its recipe rates provide lower bounds
   that keep recipes running, so "build nothing" cannot pass as feasible.
2. Solve a Phase-I problem with every elastic closed. Open the one group with the
   largest artificial flow. Repeat until feasible, at most 24 times.
3. Prune: close each opened group in turn, and keep it closed if the problem stays
   feasible.
4. Solve the L2 problem with only the surviving groups open.

Details that each fixed a real failure (`565d3a9`):

| Detail | What went wrong without it |
| --- | --- |
| The target budget is part of every build | Placement reduced production instead of opening an elastic. |
| Recipes keep at least their base rate | The empty factory was accepted. |
| "Feasible" is judged relative to the base violation | Absolute thresholds fail when a problem's scale is far from 1. |
| Phase-I rows are scaled individually | Coefficients range from 0.005 to 2e9 within one problem. |
| Three times the usual iteration limit | Large problems stopped early and looked infeasible. |

### Static answers replace half of the pruning solves

`solver/lpneed.lua` answers some of the step 3 questions without an LP
(`0cc7240`). **Measured** (2026-07-14, 1,475 problems, re-aggregated 2026-12-22
for the query counts):

- Pruning solves fell from 6,543 to 3,347, or 48.8%.
- In 14,561 queries the static test never said "feasible" where the LP said
  "infeasible", which is the only dangerous direction.
- No final set failed a separate feasibility check.
- 86.5% of the final sets were identical. The rest kept slightly more, because
  the static test is exact and the LP forgives small residuals.

Using the static contradiction to choose *which group to open* as well would cut
total solves by 36.8%. It is not shipped, because it changes which minimal set is
found, and there is no agreed rule for judging that change.

## `smart`

`smart` places elastics by structure alone: one per SCC and one per multi-output
recipe. A guard accepts the result unless physical flow exceeds 1.5 times the
base solve; otherwise it widens the set.

**It does not satisfy the definition.** The necessity law says that a necessary
elastic has one of these shapes, not that these shapes need an elastic. In a
nuclear example it opened nine groups where two were necessary. Treat it as a
fast heuristic with a safety net.

## Family placement on `l1`, `l2_baseline` and `linf`

These norms open elastics on every member of each SCC and on every output of
each recipe with two or more outputs (`apply_law5a`, `a918abb`). **Verified**.
`l2` is not restricted this way.

The history looks contradictory. As a *generator for pruning*, this rule was
measured to be more expensive than its rivals, and that line of work was closed on
2026-07-11. As a *restriction* that keeps elastics off materials that never need
one, the same rule was shipped on the same day. Both statements are true.

## What restriction does not do

**It does not reduce activity by itself.** **Measured** (2026-07-10, not
re-aggregated): 99.35% of the elastics that L2 uses are already on a
structurally plausible group, so restricting L2 to those groups changes almost
nothing.

**Opening whole batches is fast but uncontrolled.** **Measured** (2026-07-10, not
re-aggregated): opening every group with a positive artificial at once took 2.16
solves and cut active groups from 18.7 to 7.8. The physical flow, however, grew up
to 430 times. This was replaced by opening one group at a time.

**One Phase-I solve cannot name the minimal set.** The cheapest way to express an
infeasibility and the elastics that are needed are different questions.
Perturbing the costs did not help. A proof per member is unavoidable, so the only
room for improvement is a smaller starting set.

## Unsolved: which minimal set?

Different minimal sets can differ in physical flow by three to four orders of
magnitude, and nothing chooses between them deliberately. **Measured** (2026-07-10,
1,146 problems, not re-aggregated): two methods that both met the definition were
compared; each was much worse than the other on about 200 problems.

What is known:

- Minimizing physical flow is not the goal. The minimum is often a concentrated
  import of a finished intermediate.
- Two candidate directions are open: a structural preference, such as producible
  against non-producible and import against dump, or showing the alternatives to
  the user.
- Whether imports and dumps should open together is also undecided. In one example
  all five surviving groups used only one of their two directions.

Closed directions, not to be reopened without a new reason: refining the
generators, pruning with priced witnesses, and seeding from the SCC census. The
census costs 4.36 times as many solves as it saves (`83452ad`, **Measured**
2026-07-14). It describes the alternatives well, though, so it may serve a UI that
shows them.

One lesson carries over: **do not express a priority as a small price.** A small
price times an amplified flow exceeds any larger price eventually. Write the
priority as a constraint.

## Deficit detection for `legacy`

The default norm does not use placement. It decides up front which loop materials
may be imported cheaply (`find_deficit_materials`). Four corrections made it
usable, all **Verified** in the code history:

| Commit | Change |
| --- | --- |
| `ae2521e` | A loop that can sustain itself gets no import. |
| `e6815f2` | The deficit is compared with production, not consumption. |
| `e0dd9e3` | A material with a producer outside the loop is not a deficit, and each material is judged separately. |
| `4e63af7` | A catalyst that is neither gained nor lost gets the smallest seed that starts its loop. |

These are heuristics for `legacy`; the other norms leave them off.
