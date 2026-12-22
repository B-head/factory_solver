# Problem definition

What the solver is supposed to compute. The executable form is
`tests/research/reference_solver.lua`; if this text and that file disagree, the
file is right and this text needs fixing.

## The definition (version 3)

The user chooses the recipes and the target rates. The solver returns how many
machines each recipe needs in a steady state. Choosing recipes is not the
solver's job, and fractional machines are allowed.

The answer is the lexicographic optimum of five quantities. An earlier quantity
is never traded for a later one.

| Tier | Quantity | In words |
| --- | --- | --- |
| **T** | target violation | Meet the targets whenever the recipes can. |
| **Vp** | imports of producible intermediates | Do not buy what the chosen recipes could make. |
| **Vf** | imports of non-producible intermediates | Buying these is legitimate, but buy as little as needed. |
| **Vc** | dumps of consumable materials | Consume what can be consumed without importing more for it. |
| **M** | sum of machine counts | Among everything still tied, build the smallest factory. |

Raw input, final output, and dumps of non-consumable materials carry no penalty.

**Verified**: `solve_reference` runs these stages in this order. Each stage is a
linear program, and the optimum of every earlier stage is locked by a budget row
`sum <= optimum * (1 + 1e-3) + 1e-5`.

### Producibility and consumability

Both are greatest fixed points, and each is the mirror of the other. The solver
starts by assuming that every material qualifies and removes the ones that fail.
There are three phases: test each material alone, then test all survivors
together and demote the worst violator one at a time, then try to promote the
demoted ones back. **Verified** (`M.producible_set`, `M.consumable_set`).

Two simpler versions were tried and give wrong answers:

- Testing each material alone calls every member of a mass-losing loop
  producible, because each one borrows from the others.
- Demoting all violators at once also demotes innocent materials downstream.

### Decisions behind the definition

These are decisions by the maintainer, not measurements.

- **An unrealistic scale is information, not a defect.** If the target really
  needs millions of machines, the solver should say so (2026-06-11).
- **A chosen recipe may run; it is not required to.** There is no separate
  "must run" demand (2026-06-11).
- **Importing something the recipes can make is a failure of the solver.** The
  legitimacy of an import depends on its position in the recipe graph, not on
  its amount (2026-06-11).
- **A pure mass-losing loop should run on imported makeup**, not collapse to an
  empty factory that imports the product (2026-06-11).
- Recipes that the user wants to run as much as possible, such as pollution
  absorbers, are out of scope.

## How it got here

| Version | Rule | Why it changed |
| --- | --- | --- |
| 1 | Imports and dumps of intermediates are equally bad | It prefers importing the target directly whenever the chain drags along more than one unit of byproduct per unit of product. |
| 2 | Imports split by producibility; dumps are free | The machine tier then prefers not running a consumer, because consuming costs machines. |
| 3 | Dumps of consumable materials are penalized, below makeup imports | Current. |

The rank of Vc matters. **Measured** (2026-06-11): with Vc at the same rank as
Vp, a mass-losing loop's own operating dumps make running the loop
unacceptable, and `seed_24` returns to importing the product into an idle
factory. Below Vf, the rule means exactly "consume what you can without buying
extra imports for it".

## Practicality belongs to this layer

A practical solution is one that helps the user build a factory. A linear
program can be solved stably and exactly and still return something useless, such
as a target that is imported while no recipe runs. When that happens, the fault
is in how the user's request was turned into an LP: `manage/pre_solve.lua` and
`solver/create_problem.lua`. It is not in the interior-point method, and showing
a warning in the UI does not make the answer more useful.

Example, **Verified** by `tests/cases/lp_masslosing_cycle_import.lua`: a
three-recipe pyanodon ash loop used to return "build nothing". The cause was that
the deficit test looked at a whole loop at once instead of at each material.
Testing per material (`e0dd9e3`) turned the same request into a factory that runs
all three recipes on imported loop inputs.

## Cost is the only lever, and only in three places

Constraints belong to the user, so changing the answer means changing costs.
Adding a source or sink is lowering its cost from infinity; removing one is
raising it to infinity. When a cost experiment fails, the finding is "that
particular cost change did not work", not "costs cannot solve this".

A cost can steer the answer only on

1. a source,
2. a sink, or
3. a variable tied to a user constraint.

A uniform cost on every recipe cannot choose between routes. It is used only as
an infinitesimal tie-break that removes pointless circulation; see
[interior-point-method.md](interior-point-method.md).

## The practical optimum is a set, not a point

**Measured** (2026-06-19, `probe_amount_*.lua`, one problem read in detail):
changing only the unit prices at the boundary changed which recipes run inside
the factory, although nothing about what the recipes can do had changed. The
route is therefore a function of boundary prices, and those prices are a
modelling choice that nothing physical fixes.

Two consequences:

- The reference solver and the cascade each return *one representative*. Distance
  to the reference is not a measure of quality. It is also circular, because the
  reference minimizes the very quantities it is scored on.
- "Several valid answers" does not mean "any answer". A solution that imports a
  finished intermediate and leaves the chosen recipes idle stays impractical at
  any price.

Problems that need no violation at all do not have this freedom: L1, L2 and
L-infinity return the same solution on them. **Measured** (2026-06-19, few
problems).

## Open questions

- **Units.** A violation has no natural unit; the tiers add item counts and
  scaled fluid amounts together. This is an implementation choice, not a finding.
- **Symmetry of imports and dumps.** They look symmetric, but no argument
  settles whether they should be treated that way.
- **Strictness of Vp over Vc.** A strict order sometimes dumps a byproduct in
  huge quantities to avoid one small import. See the justification experiment in
  [import-vs-fabricate.md](import-vs-fabricate.md).
- **A static rule for import versus fabricate.** None is known. The right choice
  seems to depend on whether fabricating forces a dump that nothing can consume.
