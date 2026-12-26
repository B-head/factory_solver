# Rejected ideas and withdrawn conclusions

Check this list before starting an experiment. The first table holds ideas that were
tried and dropped. The second holds statements that were once written down as
findings and turned out to be wrong; they may still appear in commit messages and
code comments.

A rejected idea is not proven impossible. It means that this form of it was tested
and did not help.

## Ideas that were tried and dropped

### Prices and imports

| Idea | Why it was dropped | Details |
| --- | --- | --- |
| One higher price for all imports | Improves some problems and collapses others at every multiplier | [import](import-vs-fabricate.md#experiments-on-price) |
| Each material at its own threshold price | In 75% of problems the import moves to another material | same |
| Raising every import of a loop together | No better than raising one | same |
| Cheaper dumps | Fewer imports, but the dumped amount grows by a median factor of 131 | same |
| Weaker target price | 250 of 1,626 problems build nothing | same |
| Price by embodied raw value | Points the wrong way for this purpose | same |
| Marking natural resources as importable | Fixes about 12% of cases; most stuck loops circulate made goods | same |
| Piecewise-linear import price | 22% to 32% do not converge | same |
| Soft gate in shipped paths | The extra price does not improve quality | [import](import-vs-fabricate.md#soft-gate) |
| Observe-price in shipped paths | Cannot see dumps through free ports; matched 14 of 16 shared problems | [import](import-vs-fabricate.md#observe-price) |
| Raising `target_cost` | Unnecessary once the target is locked by a constraint | [import](import-vs-fabricate.md#target-rescue) |
| One lower price for an avoidable surplus (`essential`) | Per plan shrunk tenfold, 3 to 11 others change slightly; at 256 machines per unit the audit's NG goes from 1 to 102 | [surplus](surplus-vs-machines.md#the-ladder) |
| One price for an unavoidable dump between the two tiers (`essential`; 4, 16, 64, 256) | Each shrinks some plans and grows about as many (at 256: 78 and 109); 23 of the 54 plans it was meant for stay | [rework](rework.md#prices-that-were-tried) |
| No dump-side classes: every dump at the waste tier (`essential`) | As the price of every solve it grows 117 of 9,790 plans, 12 tenfold; kept only as a second solve whose plan stands when it is the smaller one | [rework](rework.md#the-second-solve) |
| The cheap unavoidable dump only up to the amount the smallest plan lets out | Fixes one problem more than the flat price and still grows 78 plans | [rework](rework.md#prices-that-were-tried) |
| Removing dump variables by reachability | Together with the import gate it removes both alternatives | [necessity](elastic-necessity.md#the-principle) |

### Placement

| Idea | Why it was dropped | Details |
| --- | --- | --- |
| Restricting L2 to plausible groups to reduce activity | 99.35% of the activity is already there | [placement](placement.md#what-restriction-does-not-do) |
| Opening many groups at once | Physical flow grew up to 430 times | same |
| Reading the minimal set from one Phase-I solve | The cheapest expression of a problem is not the necessary one | same |
| A size guard for `batch` | Violates the definition; size is information | [placement](placement.md#the-definition) |
| Norm `candidates` (all plausible groups) | Behaves like the base L2; removed | [placement](placement.md#what-restriction-does-not-do) |
| Seeding from the SCC census | 4.36 times as many solves | [placement](placement.md#unsolved-which-minimal-set) |
| Pruning with priced witnesses | A small price fails under amplification | same |

### Numerics

| Idea | Why it was dropped | Details |
| --- | --- | --- |
| Column scaling | Does not change the step | [IPM](interior-point-method.md#scaling) |
| Scale-normalized tie-break | Reproducibility cost more in quality | same |
| Folding recipes into each other | Removes about 6% of rows; made one problem singular | [IPM](interior-point-method.md#row-reduction) |
| Memoized factorization | No gain inside Factorio | [IPM](interior-point-method.md#speed) |
| Warm starts between stages | Slower, and changes verdicts | [IPM](interior-point-method.md#warm-starts) |
| Negative recipe cost | Meant to stabilize the solution; removing it changed nothing in the test suite (`d01e927`) | |
| Tolerance 1e-5 in the reference | Machine totals off by up to 692 times | [reference](reference-and-cascade.md#the-reference-solver) |

### Cascade and approximations

| Idea | Why it was dropped | Details |
| --- | --- | --- |
| Locking a partly classified set | Pushes the import onto the missed material | [cascade](reference-and-cascade.md#what-it-taught) |
| Caching classification by recipe set | Every edit misses | same |
| A smaller recipe cost instead of the polish stage | Fixes at most 36 of 481 | same |
| Cutting off small flows | Loses 7 to 35 ties | same |
| Lazy classification | The remaining errors are in another tier | [cascade](reference-and-cascade.md#lighter-approximations) |
| The cascade as default | Replaced by the selectable norms on 2026-06-20 | [cascade](reference-and-cascade.md#the-cascade) |

### Theory

| Idea | Why it was dropped | Details |
| --- | --- | --- |
| Hypergraph reachability | Same result as graphs on all 1,677 problems | [necessity](elastic-necessity.md#which-questions-need-an-lp) |
| Petri-net siphons and traps | They ignore quantities | [necessity](elastic-necessity.md#links-to-published-theory) |
| Certificates from dual variables | Usually name the whole loop (unmerged) | same |
| Infeasibility by elimination alone | Never detected it in 16 of 16 cases | [necessity](elastic-necessity.md#which-questions-need-an-lp) |

## Conclusions that were withdrawn

| Former statement | What is true |
| --- | --- |
| "Loops require an interior-point method." | A simplex method solves them too. |
| "A recipe cost breaks scale invariance." | The deviation is solver tolerance, not the optimum. |
| "Warm starts will win once verdicts are stable." | Measured: no gain. |
| "Every use of `shortage_source` is a failure." | It is correct for materials the recipes cannot make. |
| "Raising a whole loop is what unlocks fabrication." | The test counted any change as success. By total external flow it is neutral. |
| "About one elastic per loop." | Elastics follow SCCs *and* parallel paths, and an SCC may need zero or several. |
| "11% of SCCs need two or more elastics." | That is the count of a greedy procedure, not the minimum. |
| "Class II structures exist." | The only example was class V. |
| "60% of multi-elastic SCCs are class I." | This came from ten examples; see the [full table](elastic-necessity.md#the-shape-of-the-choice). |
| "`smart` follows the necessity law." | It uses a necessary condition as if it were sufficient. |
| "The static test disagrees with the LP in 77 cases." | In all 77 the LP had accepted a small violation. |
| "The size of a jump shows circulating flow." | It was true of one problem only. |
| "A method closed 94% of the gap." | The gap was distance to the reference. |
| "Fewer machines, so the reference is more efficient." | It dumped a consumable material, which the definition ranks as worse. |
| "Version 0.6.0 does not converge on the fusion problem." | It does, with the exact constraint. |
| "The shared quality problems regressed to importing everything." | Test recipes had corrupted the generated recycling recipes, so the measurement was invalid. |
| "0.2 machines is the minimum for the shared problem *Begining*." | That answer threw away mined ore the chain could use. The baseline is 36. |
| "Judging fixes by the change in the objective." | Circular: the objective is what was being changed. |
| "factory_solver is the only one that solves quality recycling automatically." | Helmod's Matrix solver solves it as well; see [other calculators](other-calculators.md#observations). |
