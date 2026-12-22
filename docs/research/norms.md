# Violation norms

When imports and dumps cannot all be avoided, how should the remaining violation
be measured? The choice of norm decides what the factory looks like. Evidence tags
are explained in [README.md](README.md#evidence-tags).

## What each norm does

| Setting | UI label | Shape of the answer |
| --- | --- | --- |
| `legacy` (default) | Legacy | L1 with a hard reachability gate and seeded loops |
| `l1` | Concentrated (L1) | Few, large imports and dumps |
| `l2` | Balanced (L2) | Many small ones, then merged per material |
| `l2_baseline` | Balanced, no fold (L2) | The same without merging |
| `linf` | Leveled (L∞) | The largest one is as small as possible |
| `batch`, `smart` | Sparse | L2 on a restricted set; see [placement.md](placement.md) |

They are one family. All minimize the breach of the same balances; only the
measure differs. If a problem needs no breach, they give the same answer.

None is "the correct one". The problem definition fixes tiers, not a norm
([problem-definition.md](problem-definition.md#the-practical-optimum-is-a-set-not-a-point)).
Each has a typical fault: L1 may import a finished intermediate outright, while L2
asks the user to supply a little of everything.

## L2

### Three conditions

**Verified** in `create_problem.shape_l2` and `manage/pre_solve.lua`. L2 builds the
chain only when all three hold:

1. Only `shortage_source` and `surplus_sink` are quadratic.
2. Raw input and final output are free. If they keep a cost, importing an
   intermediate becomes cheaper than buying raw input.
3. The recipe cost is very small compared with the quadratic term.

The constants are a quadratic coefficient of 2^11, a linear floor of 2^-8 and a
recipe cost of 2^-10. The first and last were raised together, which leaves the
optimum in place and lets the solver return exact zeros
([interior-point-method.md](interior-point-method.md#dust-why-zero-is-not-zero)).

### Two stages

A single weighted objective let the machine count buy violations. A user reported
an import of 0.055/s of a product that the chain could make entirely: at about
100,000 machines per unit, saving machines outweighed the penalty.

The fix (`543e3ee`) first minimizes violations with an almost-zero recipe cost,
then locks each group's result and minimizes machines. **Verified**. **Measured**
(2026-07-08, 1,678 problems, not re-aggregated): all converged, and violations fell
by more than 10% in 297 problems, at about twice the solve cost.

An *External source* recipe added by the user still has its ordinary cost under L2,
while real raw ports are free. It is therefore rarely chosen. This is known and not
fixed.

### Merging channels (mode compression)

L2 spreads one shortage over every temperature variant of a fluid. Those rows are
an artifact of equal prices. After the L2 solve, channels of the same base material
*and* the same direction are merged into the one with the largest flow, and the
problem is solved once more (`3629594`, `solver/mode_compress.lua`). **Verified**.

**Measured** (2026-07-07, 1,676 problems, re-aggregated 2026-12-22):

| Variant | Made worse | Channels removed, mean | Solves, mean |
| --- | --- | --- | --- |
| Same material and direction (shipped) | 72 (4.3%) | 6.5 | 2.9 |
| Same material, either direction | 130 (7.8%) | about 20 | 3.0 |
| Clusters found by perturbing every channel | 103 (6%) | about 11 | about 47 |

"Made worse" means worse on the tiers of the problem definition. The shipped
version has no check that undoes a bad merge; it only falls back if the solve does
not converge. A stepwise version with such a check was measured but not shipped,
because its thresholds have not been validated.

**What merging does not do.** It works on one material at a time. L2 also spreads
imports along a chain, taking a little of A, of B made from A, and of C made from
B. Merging leaves that alone.

L2 also runs recipes that L1 does not. **Measured** (2026-07-05, re-aggregated): in
69.7% of problems L2 ran some conversion recipe that L1 left idle. Their share of
machines has a mean of 22.9% and a median of 2.8%.

### Predicting concentration

If the quadratic term is removed from one channel, does the flow gather there
without disturbing the factory?

- **Which channels join is predictable** for temperature variants. A simple rule
  reached precision 0.995 and recall 0.920 over 17,364 candidate pairs.
  **Measured** (2026-07-04, re-aggregated; it holds on two separate halves of the
  corpus).
- **Whether the factory survives is much harder.** Being in a loop is not a useful
  sign. The best cheap forecast reached an AUC of about 0.85 (2026-06-21, not
  re-aggregated).
- The two are linked: strong concentration tends to come with strong disruption
  (rank correlation 0.816). A forecast of the first is not a promise of safety.
- The size of the jump says little about whether the flow is merely circulating.
  A conclusion to the contrary came from one problem and is withdrawn.

None of this is used by the shipped code, because merging by name needs no
prediction.

## L-infinity

Two stages, **Verified** in `create_problem.shape_minmax`: find the lowest possible
peak, then take the cheapest solution under that peak. Both start cold.

- In the first stage recipe costs must be almost zero. With normal costs the solver
  minimizes machines and reports a peak that is not minimal, even though it
  converged correctly.
- Only the peak itself is meaningful. The distribution below it is not.

**Measured** (2026-06-19, 138 problems of the loop-only type, not re-aggregated): 51
needed no import, 43 had a peak that no redistribution could lower, and 44 had a
peak that L1 had concentrated unnecessarily.

**The livelock** (`494ad97`). The first shipped version could loop forever, because
one restart path forgot the locked target. The probe that had validated it
contained a hand-written copy of the state machine, and that copy was correct. The
lesson is to drive the real state machine in tests, as
`tests/cases/lp_linf_state_machine.lua` now does.

## What not to conclude

- **Machine count does not rank norms.** Importing a finished product needs almost
  no machines. A formation with more machines may be the better factory.
- **Closeness to the reference does not rank norms** either. The reference is one
  representative, and it is an L1-style one. An early result that 94% of a gap was
  closed by one method measured this distance and is not used.

## Norms on the shared set

`manage/smoke_rcon.lua` runs `l1`, `l2`, `linf` and `legacy` on the 16 shared
problems and pins where each is *expected* to differ from the baseline. On
Factorio 2.0 data the pinned count is 4 for L1, 5 for L2, 7 for L-infinity and
none for `legacy`; on 2.1 data it is 3, 4, 6 and none. **Verified** by reading the
fixtures; the in-game test was not run for this document.
