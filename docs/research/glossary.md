# Glossary

The vocabulary the research documents use. Several of these words were used
loosely in older notes, commit messages and code comments; where that matters,
the old usage is listed so that old text can still be read.

## Boundary variables

Every material balance is an equation: produced = consumed. Variables that let
material cross the boundary of the modelled factory come in two families.

| Family | Variables | Meaning | Price |
| --- | --- | --- | --- |
| **escape** | `initial_source`, `final_sink` | A legitimate port. Raw input comes in, final product goes out. | at most `source_cost`, about 1 |
| **elastic** | `shortage_source`, `surplus_sink`, the target's `elastic`, the upper limit's `headroom` | A constraint is allowed to be broken, at a penalty. | `elastic_cost` 2^10 or `target_cost` 2^20 |

The two families are disjoint, and price is what separates them. **Verified**
(`solver/create_problem.lua`).

Reading old text:

- Code comments and older notes often call both families "escape hatches".
  Most older uses of "escape" mean *elastic* in the sense above.
- "Cheat" was used for a flow through `shortage_source`. The word is avoided
  here: such a flow can be the correct answer (see
  [problem-definition.md](problem-definition.md)).
- `|basic_source|` is the former name of `|initial_source|` (renamed in
  `a74e658`).

**import** is a flow into an intermediate from outside, whichever variable
carries it. **dump** is a flow of a consumable material out of the factory,
whichever variable carries it. Judging by the variable's name instead of by the
material's role has produced wrong measurements more than once; see
[measurement.md](measurement.md).

## Materials and recipes

- **intermediate**: a material that some chosen recipe produces and some chosen
  recipe consumes.
- **producible**: the chosen recipes can make a net amount of the material
  without importing that same material.
- **consumable**: the chosen recipes can absorb a net amount of the material
  without dumping that same material.
- **multi-output recipe** / **multi-input recipe**: a recipe with more than one
  product, or more than one ingredient.
- **parallel path**: two routes through the recipe graph whose two ends are both
  *different* materials. Example: a recipe makes X and Y at a fixed ratio, and
  another recipe eats X and Y at a different fixed ratio. Two routes that start
  from the same material, or that meet again in the same material, do not
  unconditionally need an elastic. The second kind is called a *re-merging*
  parallel path.
- **bridge**: a zero-recipe conversion that relabels a fluid's temperature range.
- **base material** (`material_base`): a material with its temperature window
  removed. Quality is kept.
- **SCC**: strongly connected component of the material graph; in practice, a
  recipe loop.

Retired words: *fork* (now parallel path), *junction* and *coprod* (multi-output
recipe), *cocons* (multi-input recipe), *diamond* (re-merging parallel path).

## Sets of elastics

Used when asking which elastics a problem needs in order to be feasible.

- **ground set**: the candidate elastics being switched on and off.
- **upward-closed family**: if a set of open elastics is enough, every larger
  set is also enough.
- **minimal element**: a sufficient set from which nothing can be removed. There
  are usually several, and they can have different sizes.
- **minimum cardinality** (`min_keep`): the size of the smallest sufficient set.
- **block**: a group of elastics that can stand in for one another.
- **transversal**: a choice of exactly one member from each block.

"Base" and "basis" are not used for these sets, because they collide with
`material_base`.

## Solver configurations

| Name | What it is | Status at `0cc7240` |
| --- | --- | --- |
| **legacy** | Hard reachability gate, deficit seeding, catalyst closure and a second diagnosing solve. Also called *hardgate*. | Default norm |
| **l1**, **l2**, **l2_baseline**, **linf** | One baseline problem, with the violation measured by a different norm. See [norms.md](norms.md). | Selectable |
| **batch**, **smart** | Sparse elastic placement: "Sparse (Phase-I)" and "Sparse (static)" in the UI. See [placement.md](placement.md). | Selectable |
| **cascade** | Staged approximation of the reference solver. See [reference-and-cascade.md](reference-and-cascade.md). | Retired, not in the UI, still reachable by fixtures |
| **observer** | Soft gate plus observe-price. See [import-vs-fabricate.md](import-vs-fabricate.md). | Not used by any shipped path |
| **reference** (`ref`) | `tests/research/reference_solver.lua`, the executable problem definition. | Research only |

Suffixes on *cascade* in old notes name how it classified materials: `oracle`
reads the reference solver's sets, `mini` recomputes them, `approx` tests each
flowing material on its own.

**polish** is the last cascade stage, which only minimizes machines.
