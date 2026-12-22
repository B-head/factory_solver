# When a penalized import or dump is unavoidable

Some recipe sets cannot balance internally, whatever the machine counts. This
document records what is known about where an elastic is *necessary*, as opposed
to merely used by a solution. [placement.md](placement.md) covers what the solver
does with that knowledge.

Terms are defined in [glossary.md](glossary.md), evidence tags in
[README.md](README.md#evidence-tags).

## The principle

Every structure that cannot balance by itself needs at least one relaxed
boundary somewhere on it.

| Structure | What it needs |
| --- | --- |
| Loop that loses material | An inflow somewhere on the loop |
| Loop that gains material | An outflow somewhere on the loop |
| Parallel path with mismatched ratios | An inflow on the short branch *or* an outflow on the long one; one is enough |

If a legitimate port already reaches the structure, no elastic is needed. If the
only available relaxation is removed, the problem has no solution at all.

This is why removing dump variables by a mirror of the import reachability gate
failed. For a parallel path, the import gate had already removed one of the two
interchangeable relaxations, and the mirror gate removed the other. **Measured**
(2026-06-08, 639 problems, not re-aggregated): 20.8% changed substantially and 76
stopped building anything. The switch still exists as `surplus_sink_gating` and
is off.

## Which structures need one

**The law.** Every necessary elastic sits either in an SCC or on a parallel path.

**Measured** (2026-07-08, 1,677 problems, re-aggregated 2026-12-22): elastics were
removed greedily, smallest flow first, as long as the problem still solved. 3,443
could not be removed: 2,716 in an SCC and 727 on a parallel path. None was
anywhere else. In 35 problems the test stopped at its limit and left another 254
elastics untested, so nothing is claimed about those.

Building the graph correctly was essential. It has to be built from the LP's own
coefficients, with fuel and spent fuel included, with each temperature window as
its own node, and with self-loops added from the recipe lines, because net
coefficients hide them.

**The law works in one direction only.** A necessary elastic has one of these
shapes, but most materials with one of these shapes need no elastic. In the same
data, the elastic was necessary for 19.7% of the tested groups in an SCC and for
5.5% of those on a parallel path only. The "smart" placement went wrong by using
the law backwards.

Three small shapes pin the parallel-path case (`probe_fork_fixture.lua`):

- Two routes from the same material: no elastic needed.
- Two routes meeting again in the same material: no elastic needed.
- Both ends different, at mismatched ratios: an elastic is needed.

An earlier estimate said "about one elastic per loop" (rank correlation 0.631
with the number of SCCs, re-aggregated). The law above replaces it. The number of
independent cycles in the graph is a worse predictor (0.475): its mean is 63.6,
against about 2.2 elastics kept.

## How many an SCC needs

**Measured** (2026-07-12 and 13, 2,555 SCCs, re-aggregated 2026-12-22):

| Fewest elastics needed | 0 | 1 | 2 | 3 | 4 | 5 |
| --- | --- | --- | --- | --- | --- | --- |
| SCCs | 1,286 | 995 | 163 | 35 | 5 | 1 |

The remaining 70 ran out of search budget, so only a lower bound is known. A later
run with a larger budget resolved 57 of them and found a maximum of 6.

- The number of base materials in the SCC is an upper bound. It held for all
  2,440 SCCs compared, but it is very loose for large ones.
- No SCC without an internal parallel path needed two or more.

**Greedy counts are not minimum counts.** Removing elastics one by one, smallest
first, leaves a set that depends on the order. In one case it kept 3 where the
SCC needs 0. Statements based on the greedy count, such as "11% of SCCs need two
or more", describe the greedy procedure and not the SCC.

## The shape of the choice

When an SCC needs two or more, which sets are enough? 181 distinct structures
were classified automatically. **Measured** (2026-07-13, re-aggregated):

| Class | Structures | Description |
| --- | --- | --- |
| I | 66 | The candidates split into blocks, and any one from each block works. |
| V | 52 | Minimal sets have different sizes, so this is not a matroid. |
| III | 14 | Any k members of a subset work. |
| IV | 10 | Every pair works except certain forbidden ones. |
| other | 6 | |
| not fully classified | 33 | Search budget ran out during the test for class V. |

Class II, a single unique answer, was proposed from one hand-worked example that
turned out to be class V. No instance is known. The first shares, taken from ten
hand-worked examples (60% for class I), are superseded by this table.

Class V matters because it rules out every shortcut that assumes a matroid.

**Class I can be recognized without listing every combination.** Take one minimal
set, test single swaps to build blocks, then look for counterexamples. **Measured**
(2026-07-13, 205 SCCs, re-aggregated): of 80 true class I cases, 70 were proven and
10 ran out of budget. Nothing was accepted wrongly. The cost was about a third of
full enumeration. (`10ed5b6`)

**Linear algebra alone is not enough.** The null space of the recipe matrix gives
a valid lower bound on the count. **Measured** (2026-07-12, eight SCCs, not
re-aggregated): the bound was usually too low by two. What it misses comes from
the requirement that machine counts cannot be negative.

## Which questions need an LP

"Is the problem still feasible with this elastic closed?" can often be answered
without an LP. `solver/lpneed.lua` does it in three tiers. **Verified**.

1. **Propagation**: follow fixed ratios through the rows and look for a
   contradiction.
2. **Elimination**: solve what is left if it has at most one free parameter.
3. **Undecided**: two or more free parameters, which needs an LP.

**Measured** (2026-07-11, 14,561 queries during placement, re-aggregated):

| Question | Decided without an LP |
| --- | --- |
| While opening elastics | 64.7% |
| While pruning them | 39.0% |
| One elastic closed, all others open | 90.7% |

- **"Necessary" is easy to prove; "unnecessary" is not.** A contradiction is
  local, whereas feasibility needs a point inside a many-dimensional cone. Only 1%
  to 3% of the "unnecessary" answers were static (not re-aggregated).
- The share depends strongly on how many elastics are already open. An unmerged
  experiment (2026-07-17) saw it move between 13% and 94%. Treat the pooled
  numbers above as averages over very different situations.
- **Every disagreement with the LP was the LP being lenient.** There were 903,
  all of the form "static says infeasible, LP says feasible". In 77 of them the
  recorded LP residual was zero, which looked like a real conflict. Recomputing
  the unrounded residual on 2026-12-22 gave 0.0014 to 0.064 in every case,
  below the reporting threshold but above zero. No wrong verdict is known.

**Necessity comes from sign, not from the equations.** **Measured** (2026-07, not
re-aggregated): ignoring the rule that quantities are non-negative, elimination
never detected infeasibility in 16 of 16 tested cases. Reachability has the same
blind spot, because it ignores ratios: the version that respects "all ingredients
must be present" gave the same result as the plain one on all 1,677 problems.
Ratios are what decide.

## The oracle

The dependable test is a Phase-I LP: add an artificial variable to every row,
minimize their sum, and look at which stay positive. It always has a solution, so
the interior-point method converges, and a positive sum shows infeasibility up to
tolerance. It also points at the rows that fail.

Traps found along the way (figures **Measured** in 2026-07, not re-aggregated):

- A small LP containing only the rows that look relevant is wrong in 5 of 16
  cases. Temperature-window rows are one-sided limits and still bind.
- Testing with everything else open is the form most exposed to numerical dust.
  A first version of one survey had 10.5% false positives for this reason.
- If a verdict changes between runs of the same problem, the test has a bug.
  Feasibility does not depend on order. This is how a real error in the static
  test was found.

## Links to published theory

A literature review (2026-07-17) found names for what already existed, but no new
tool.

- The self-sustaining test used here matches the "mass-maintaining" condition of
  chemical organization theory (Dittrich and Speroni di Fenizio, 2005).
- Folding an escape into its recipe is what metabolic network analysis calls an
  enzyme subset, or full coupling.
- The faithful counterpart of "a loop" is an elementary flux mode.
- Petri-net notions such as siphons and traps concern whether something can ever
  start. They ignore quantities and do not apply to a steady-state rate model.

Moving from graphs to directed hypergraphs would not help. It improves the
treatment of connectivity, and connectivity is not what decides.

Two attempts to extract a compact infeasibility certificate from dual variables
were measured in unmerged commits and closed. For a single SCC the certificate
usually named the whole SCC. For the whole problem it is never smaller than the
set of positive artificials.
