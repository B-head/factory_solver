# Which way the objective pushes a recipe

Whether a plan with an extreme machine count can be read as "the objective is
pushing these machines down and the targets hold them up" (so the count is what
the problem costs) rather than "the objective is pushing them up" (so the count
is the objective's own doing). The maintainer's idea of 2026-12-26, put to the
plans the audit ([../../tests/audit/README.md](../../tests/audit/README.md))
marks REVIEW for their scale. See [surplus-vs-machines.md](surplus-vs-machines.md)
for the surplus price ladder this builds on and
[README.md](README.md#evidence-tags) for the evidence tags.

Everything here is **Measured** on 2026-12-26 at `486cff2` with
`tests/research/probe_direction.lua` (LuaJIT) on the 9,796 explorer problems of
the three corpora, the `essential` norm, verdicts of the audit as corrected that
day (9,179 OK, 617 REVIEW, 0 NG).

## Current understanding

1. The direction can be read off the solver's dual variables, and the reading
   agrees with what happens when machines are switched off: correlation 0.90
   over the REVIEW plans, 0.83 over the OK plans.
2. The reading alone is not a proof. A plan whose running recipes are all pulled
   by the targets can still shrink tenfold when a surplus is cheap, because the
   surplus penalty holds a different route out. One more solve with a cheap
   surplus shows it; the dual variables of the shipped solve do not.
3. Of 392 REVIEW plans flagged for scale, 57 do not shrink at all when the push
   of the surplus penalty is taken away, 204 shrink tenfold, 131 are in between.
4. Where a plan does not shrink, every smaller reference plan pays with imports
   (more loop makeup, or a material the recipes can make). The direction says
   the count is real; it does not say whether importing more is the better plan.

## The reading

The machine term of the objective always points down, so the direction of a
recipe is not in its own cost. A recipe that runs in an optimal plan breaks even
at the shadow prices `y` (one per material row):

    own cost + ingredients worth something + by-products nobody wants
  = products worth something + gluts taken away

The right-hand side is what pushes the recipe up, in three parts: the dual of a
target row its product counts towards (`target`), a product with a positive
price (`demand`), an ingredient with a negative price (`disposal`: the plan
pays to be rid of it, the alternative being a priced surplus). A target material
in glut counts as `target`: a consumption target, or a production target met at
a makeup position, asks for it to be taken away.

`demand` is passed on. A product is wanted for whatever pushes its users, in
proportion to what each uses, so a recipe's share is followed down the chain
until it ends at a target or at a disposal. `pushed` is that share (0 = all of
it ends at targets, 1 = all at disposals); per plan it is weighted by machines.

Two things a reader of the code needs:

- The shipped pump folds a row whose only escape is a column singleton into the
  recipe on it (`solver/substitution.lua`) and returns no dual for it. The dual
  is the escape's price over its coefficient.
- A decomposition of the reduced cost by cost class says nothing: for a running
  recipe it returns the recipe's own cost. The chain above is an attribution,
  not a derivative.

## Against the experiments

Two ways of taking the push away:

- TRIM, the audit's own reference: the audited plan with machines switched off,
  no recipe running more, imports not raised, surplus free.
- The pump again with the price of an avoidable surplus at 2^0, 2^-6 and 2^-12
  (shipped 2^10; a machine costs 2^-6, so 64 machines, one machine and 1/64 of a
  machine per unit of surplus), keeping a result only when it meets the targets
  and imports no more. Unlike TRIM it may move to other recipes.

`pushed` against the share of machines TRIM removes, 610 REVIEW plans with a
usable TRIM:

| `pushed` \ removed | 0 | < 0.1 | < 0.5 | < 0.9 | >= 0.9 |
| --- | --- | --- | --- | --- | --- |
| 0 (under 1%) | 54 | 0 | 0 | 0 | 0 |
| < 0.1 | 7 | 25 | 2 | 1 | 0 |
| < 0.5 | 3 | 17 | 99 | 0 | 1 |
| < 0.9 | 1 | 6 | 53 | 124 | 3 |
| >= 0.9 | 3 | 1 | 4 | 23 | 183 |

Over the 9,179 OK plans: `pushed` under 1% in 3,197, and TRIM removes under 1%
of the machines in 3,163 of those.

Where the reading fails, on the 392 plans with a scale finding (`G` = the
smallest of TRIM and the three re-solves):

| | does not shrink (under 1.1x) | shrinks | shrinks tenfold (10x and 10 machines) |
| --- | --- | --- | --- |
| `pushed` under 1% | 34 | 7 | 8 |
| `pushed` 1% or more | 23 | 124 | 196 |

- The 15 plans in the first row that shrink are route switches: no running
  recipe takes a glut away, TRIM has nothing to switch off, and a cheap surplus
  moves the plan to recipes that are idle now. space-age-new `seed_221
  both_recipe h12`: 78.5 machines (75 of `concrete-recycling`), 78.5 at 2^0,
  1.4 machines and 1.5 units/s of surplus at 2^-6. Of the 335 plans that shrink,
  33 show less than half of it in TRIM.
- The 23 in the second row that do not shrink were not all looked at. The one
  that was is a loop: inside a loop a material the targets need can carry a
  negative price (pyanodon-new `seed_222 cycle_recipe ttrapdown h24`: 1.51e6
  `moondrop-mk03-breeder`, `pushed` 0.94, no experiment removes one of them).
  This error withholds an OK, it does not give a wrong one.

## The plans flagged for scale

| finding | does not shrink | shrinks | shrinks tenfold | all |
| --- | --- | --- | --- | --- |
| `out_of_scale` (a clean reference is 10x smaller) | 21 | 62 | 147 | 230 |
| `scale_vs_import` (a reference importing a makeable material is 300x smaller) | 36 | 69 | 35 | 140 |
| `scale_vs_surplus` (TRIM is 300x smaller) | 0 | 0 | 22 | 22 |
| all | 57 | 131 | 204 | 392 |

In all 57 plans that do not shrink the smaller reference imports: more loop
makeup in the 21, a makeable material in the 36.

The mixed plans split on whether `G` is itself still out of scale next to the
reference the finding names (same factor as the finding):

| finding | `G` still out of scale (held up by not importing) | `G` in scale (the surplus penalty alone) |
| --- | --- | --- |
| `out_of_scale` | 59 | 171 |
| `scale_vs_import` | 77 | 63 |

A rule "the finding is excused when `G` is still out of scale next to the
reference and the audited plan is not out of scale next to `G`" covers 120
plans with no other finding (49 `out_of_scale`, 71 `scale_vs_import`); asking
for "does not shrink" instead covers 56 (20 and 36). In the 49, the machines
spent per unit/s of makeup not bought run from 2.9 to 41,900, median 843.

The example the maintainer ruled on (2026-12-22, "possible in theory, not
realistic": pyanodon `seed_131 cycle_recipe ttrapdown h48`, 16,766 machines
against 26.3 with `ash` and `creosote` imported) is one of the 71: `pushed`
0.0003, 16,762 machines in every experiment.

Among the OK plans 771 shrink tenfold (512 already in TRIM). The audit lets
those pass below 300x on purpose (using a by-product up is what placed recipes
are for), so "not out of scale next to `G`" is stricter than what an OK asks.

## Open

- Whether such a plan is OK is the maintainer's call (asked 2026-12-26). The
  direction settles that the count is not the surplus penalty's doing, not that
  importing more would be worse.
- A rule would need the re-solve as a reference plan that does not depend on the
  audited norm: fewest machines with the audited imports capped and surplus
  free (TRIM without its per-recipe caps). Not built.
- `G` stops at 1/64 of a machine per unit of surplus, and the re-solves still
  price raw input (2^-10 per unit).

## Reproduce

```
luajit tests/research/probe_direction.lua --out out.jsonl --corpus <label> --dir <dumps> --rungs 0,-6,-12
```

One JSON line per problem: the plan's machines, imports and avoidable surplus,
`pushed` and `local` (the share before following the chain), the busiest recipes
with their forces in units of the recipe's own cost, TRIM, and one record per
re-solve.
