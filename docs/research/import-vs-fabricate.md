# Import, fabricate or dump

When a chain does not balance, the solver can import a material, run more
recipes to make it, or throw something away. Which of these is right is the core
unsolved question of this project. This document records what has been learned,
mostly by finding out what does not work.

See [problem-definition.md](problem-definition.md) for the tiers Vp, Vf and Vc,
and [README.md](README.md#evidence-tags) for the evidence tags.

## Current understanding

1. No price rule computed before solving is known to choose correctly.
2. The right price differs per material by up to two orders of magnitude, and it
   depends on what the rest of the solution does.
3. The useful signal is **how much unconsumable byproduct is forced out per unit
   made**. It can only be read from a solution.
4. Not every import is a failure. Some materials cannot be made by the chosen
   recipes, and importing them is the correct answer.

## Mechanisms that ship

### Target rescue

A weighted objective trades a missed target against violations at a fixed rate,
`target_cost / elastic_cost = 1024`. If meeting one unit of target needs more than
1,024 units of violation, building nothing becomes optimal. The trade is linear,
so the collapse is total.

The fix (`ec0fe6c`) detects a missed target and spends up to two more solves:
measure the smallest reachable miss, then lock it with a budget row and solve
again. It runs before every norm. **Verified** (`M.target_rescue_step`,
`tests/cases/lp_target_rescue.lua`).

**Measured** (2026-06-12, 1,678 problems, soft-gate configuration, re-aggregated):
target losses fell from 30 to 0. With the hard gate they fell from 30 to 2 (not
re-aggregated). In those two the gate had removed an import that was necessary.

Raising `target_cost` instead was considered. The numeric ceiling is around 2^29,
but it stays at 2^20 because the budget row removes the need.

### Second solve for avoidable imports (`legacy` only)

After solving, `legacy` checks each penalized import. If the material's own loop
could produce a surplus of it, the import was avoidable; the material is then
allowed as a cheap loop input and the problem is solved once more (`e7738fa`,
`9edf5cc`). The second answer stands; the two are
not compared. **Verified**
(`tests/cases/lp_two_pass_reclassify.lua`).

**Measured** (2026-06-05, 309 pyanodon problems): total penalized import fell from
1169.9 to 461.7, it fired on 23 problems, and none became worse. The raw data was
not found on 2026-12-22, so these numbers could not be re-checked.

### Seeding a catalyst

A loop that neither gains nor loses its catalyst has a net flow of zero, so a test
for net loss misses it. Reachability then never starts, and the product is
imported instead. `legacy` seeds one catalyst at a time until the loop is
reachable (`4e63af7`). **Verified** (`tests/cases/lp_catalyst_loop_bootstrap.lua`).

## Experiments on price

The question was whether raising the price of imports makes the solver fabricate.
All numbers here are **Measured** (2026-06, re-aggregated 2026-12-22 unless
noted).

**A uniform increase helps some and breaks others.** Over the 891 problems with
imports:

| Import price | Improved | Collapsed |
| --- | --- | --- |
| x2 | 215 | 8 |
| x32 | 495 | 56 |
| x64 | 515 | 73 |
| x128 | 506 | 96 |

There is no multiplier that is safe and sufficient.

**Raising one material pushes the import elsewhere.** The price at which a single
material flips from import to production is well defined, usually between 2 and 128
times. Applying each material's own threshold at once improved only 198 of 831
problems (24%). In 626 (75%) the import moved to a different material, and 7 lost
target.

**Raising every member of a loop together** is no better than raising one. At four
times the price, over 468 loops with imports, total external flow improved in 52
loops and worsened in 136; raising a single member gave 45 and 131. An earlier note
reported an advantage for whole loops, but it counted any change as a success.

**Making dumps cheaper is not a remedy.** At half price the import count falls and
nothing collapses, but in the affected problems the total amount dumped grew by a
median factor of 131.

**Making targets softer is dangerous.** Lowering the target's price to that of a
violation collapsed 250 of 1,626 problems.

**Scaling the amounts** in the equations is the same lever as price: 74 of 75
cases gave the same outcome.

**Setting a cost to zero** in 99 failed problems left the outcome unchanged in 94%
of single-variable trials (not re-aggregated). The failures are not caused by one
misplaced price.

### Why no static rule was found

Several candidates were tested and all failed (these figures were not
re-aggregated):

- *Depth from raw materials, or recipe count.* No useful correlation with the
  required price.
- *Embodied value.* `solver/material_weights.lua` computes how much raw input each
  material represents. As a price it points the wrong way for this purpose, and it
  correlates at 0.77 with quantities already in use. It is not connected to the
  solver.
- *Is the material a natural resource?* It fixed about 12% of the pyanodon cases
  and made one problem numerically unstable. Most stuck loops circulate a
  manufactured intermediate, not a resource.
- *Can the loop export the material?* It identifies avoidable imports and is used
  in the second solve above. It cannot say whether an unavoidable one should be
  called an import or a failure.
- *Piecewise-linear import prices.* 22% to 32% of problems did not converge.

## Observe-price

This is the approach that follows from point 3 (`ab9d986`, `4c3359a`). Solve once,
measure how much byproduct cost each unit of import avoids, raise that import's
price accordingly, and solve again until nothing changes. **Verified** in
`solver/observe_price.lua` and `tests/cases/lp_observe_price.lua`.

**Measured** (2026-06-10, not re-aggregated):

- It takes about three solves on average.
- Weighting the byproduct by cost and using a safety factor of 2 raised the share
  settled by a single adjustment from 83% to 96%.
- A higher price saturates at about four times the needed one. It does not
  substitute for removing the import variable.

It is **not used by any shipped path**. It cannot correct a dump that leaves
through a free port, and on the shared 16-problem set it matched 14
([reference-and-cascade.md](reference-and-cascade.md)). Two later attempts to
improve its verification step had no effect at all.

## Soft gate

The *hard* reachability gate gives an import variable only to materials that
cannot be reached from raw input. The *soft* gate gives one to every intermediate
but charges reachable ones 256 times more. The hard gate sometimes removes a
variable that is needed.

**Measured** (2026-06-15, 1,678 problems, re-aggregated), inside the cascade:

| Extra price on reachable imports | Ties with the reference | Target losses |
| --- | --- | --- |
| none | 1,530 | 0 |
| x256 | 1,522 | 0 |
| x4096 | 1,510 | 1 |

The extra price does not improve quality; it only saves about 5% of the solves.
What matters is that the variable exists. The soft gate is not used by any shipped
path. Code comments that call it "shipped" are out of date.

## Correct imports

**Measured** (2026-06-09, not re-aggregated): 168 of the imports that had been
counted as failures were materials the chosen recipes cannot make at all. Counting
every use of `shortage_source` as a failure is therefore wrong. Classify by
producibility first.

In 75 cases a loop could have made a surplus of the material but was left idle and
the material was imported. Raising the price of that one import ended the import in
all 75 and started production in 73. So imports are not caused by a missing mechanism. The unknown is the price.

## When a strict order is too strict

The definition ranks avoiding a producible import (Vp) infinitely above avoiding a
dump (Vc). In `seed_143` this makes the reference solver run about 130,000
machines to produce CO2 and dump 6.8 million units of a byproduct that nothing can
absorb at that scale. Importing the CO2 would be sensible, but the order forbids
it.

A repair was tried (2026-06-18, `probe_unified_strict.lua`): start from the strict
answer, then allow an import of a producible material only if that reduces the
total violation while recipes keep running. **Measured** on 13 problems: 2
improved, 11 stayed the same, none became worse. It has not been run on the full
corpus, it is slow, and the exchange rate of one import to one dump is a choice
rather than a result.

This repair has no closed definition. It is a procedure that ends in a stable
point.

## Improvement audit

An audit (2026-06-11, `probe_dominance.lua`) asked whether another solution
improves on the shipped one without making anything else worse. 735 problems had
no violation to improve. **Measured** (re-aggregated) on the other 943: 310 had a
real improvement, 597 were proven to have none, and 36 were undecided. Two cautions
apply:

- It was graded under version 1 of the definition.
- Of 1,219 apparent reductions of a dump, 1,157 only moved the dump to another
  variable. Only 58 were real reductions.
