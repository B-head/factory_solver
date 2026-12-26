# Making `essential` the norm of a new solution

Since 0.8.3 a new solution is solved by the `essential` norm
(`save.default_solver_norm`). This page records what was checked before the
switch, what was changed on the way, and what is still open. The norm itself is
described in [CONTRIBUTOR.md](../../CONTRIBUTOR.md) and above its constants in
`manage/pre_solve.lua`.

All numbers on this page are **Measured** on 2026-12-26 unless a passage says
otherwise. The problem sets are not in this repository
([measurement.md](measurement.md#the-corpus)).

## What the switch covers

- A solution made with "New solution", and an import that names no norm (Factory
  Planner, Helmod and YAFC strings, and native strings written before the
  setting existed), get `essential`.
- A solution that already exists keeps its norm. Released 0.8.x saves carry
  `legacy` on every solution that was not switched by hand, so a solution that
  was never touched cannot be told from one whose owner chose `legacy`.
  Converting them would also change plans that people have already built.
- A solution with no norm at all (a save older than the setting) is still read
  as `legacy`.

## Plans

`tests/audit` triage, plans OK / to be looked at / defective:

| Problems | `essential` | `legacy` |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,864 / 174 / 0 | 1,391 / 123 / 524 |
| Second explorer set, 3,623 | 3,417 / 205 / 1 | 2,676 / 180 / 767 |
| Third explorer set, 4,135 | 3,885 / 248 / 2 | 3,123 / 233 / 779 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

The prices of the norm were tuned on the first row only. The second set was
generated to test them and was then used to fix two convergence defects
([interior-point-method.md](interior-point-method.md#stalls-on-the-primal-residual));
the third was generated after that with other seeds. Every `essential` solve of
the 9,796 explorer problems finishes; 6 `legacy` solves do not (Linux, LuaJIT).

The `essential` column is the tree with the tie-break change described below.
It was produced by auditing again the 1,410 plans which that change moved at
all, and carrying the verdicts of the other plans over from the audit of the
tree before it.

### The three defective plans left

All three were read, and the solve was stepped through.

- **Two are errors of the audit.** In one, every reference plan imports 0.1/s of
  a material in a loop that loses 0.1% per pass; the audit's rule "under 1% of a
  material's flow is a trace" hides that import in the reference and then
  charges the audited plan for it. In the other the plan imports steam at a
  loop-makeup position and relabels it over a bridge; the audit rebuilds bridge
  flows from the recipe rates alone and books the import on the consuming
  temperature range, where it would be a defect. The one defective plan of the
  second set is the first error again.
- **One was real**, and is the tie-break defect below.

So no plan that the audit calls defective under `essential` has been confirmed
as one. The audit's two rules were left as they were for this change, and were
corrected right after it
([tests/audit/README.md](../../tests/audit/README.md), "The correction of
2026-12-26"). With them corrected, and every sheet generated again:

| Problems | `essential` | `legacy` |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,864 / 174 / 0 | 1,391 / 123 / 524 |
| Second explorer set, 3,623 | 3,426 / 197 / 0 | 2,679 / 170 / 774 |
| Third explorer set, 4,135 | 3,889 / 246 / 0 | 3,123 / 228 / 784 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

No `essential` plan reads defective. The same correction makes 12 more
`legacy` plans defective: 11 import materials the recipes can make once a loop
is fed, where a reference plan imports loop makeup only (steam among it; that
steam had read as a makeable import too, so the audit could only ask), and one
imports a material that the trace rule had hidden. One `essential` plan newly reads "to be looked
at" (see "Open", the steam that is heated to be let out).

## The bridges' tie-break chose plans

A temperature bridge costs nothing, plus a key-hash tie-break that gives several
bridges for one fluid a canonical routing. Its width is a fraction of
`recipe_epsilon` and grew with it from 2^-14 to 2^-10 per unit bridged. In the
`essential` build a raw unit costs 2^-10 as well, and a machine 2^-6. A bridge
carries a whole fluid flow, so on a large flow the tie-break outweighed both.
One pyanodon plan ran 1,854 heat exchangers of one kind where 927 of another do
the same (20,373 machines against 19,154, more raw steam, the same imports and
surplus). It was the true optimum of its LP: solving it again cold and at
tighter tolerances gave the same plan, and scaling the bridge costs down gave
the other.

Narrowing the tie-break alone has a side effect. An import of one fluid can
often be taken at several temperatures at the same price, and the wide tie-break
was what separated them: the purification only snaps a variable whose reduced
cost clears about 2^-12. On the older corpus, the number of import rows over
all plans:

| Bridge tie-break width | Import rows | Plans with more rows than at 2^-10 |
| --- | --- | --- |
| 2^-10 (as before) | 1,180 | |
| 2^-14 | 1,238 | 52 |
| 2^-20 | 1,333 | 135 |
| 0 | 1,334 | 135 |

The extra rows are one import split over two temperatures of the same fluid. So
the import prices now carry a relative key-hash spread of their own, with the
bridges at 2^-20:

| Import spread | Import rows | Plans differing by 1% of machines from the plan with no tie-break |
| --- | --- | --- |
| 2^-20 | 1,111 | 3 (one by 5.7%) |
| 2^-22 (chosen) | 1,187 | 2 (1.6% and 1.1%) |
| 2^-24 | 1,191 | 1 |

At the makeup price 2^-22 is up to one machine per unit imported. 2^-20 merges
more rows than the old build did, and starts to choose machines itself.

Against the build before, over the 9,796 problems: every solve still finishes;
114 plans use at least 1% fewer machines (43 at least 10% fewer) and 28 at least
1% more (9 at least 10% more); the import total of no plan changes. The plans
with more machines draw less raw input or let out less surplus, which is what
the prices ask for. The largest is a plan that grows from 1,628 to 15,347
machines to remove a surplus of 0.32/s that the wide tie-break had made too
dear to remove. That is the known scale effect of the surplus price (see the
comment above the constants in `manage/pre_solve.lua`), not a new one. Audit
verdicts that changed: five "to be looked at" became OK, the defective plan
above became "to be looked at" (its scale against its import remains), and the
1,628-machine plan became "to be looked at" (out of scale).

The other norms keep the default width. Whether the tie-break chooses plans
there as well was not measured; their raw inputs and imports are priced
higher, which makes it less likely but does not rule it out.

## A save in the middle of a solve

Everything a solve keeps between ticks is in `storage`. Two checks:

- Headless (`tests/cases/lp_essential_state_machine.lua`): whole solutions are
  copied without metatables and handed to `save.resetup_force_data_metatable`
  before every tick, through every stage of the cycle (classification job,
  first solve, target rescue, the reopened solve, both outcomes of a paper
  target). The end state, the tick count and every value are identical to the
  undisturbed solve.
- In Factorio 2.0.77 (`tests/smoke_rcon.ps1`, save/load phase): seven solutions
  held at one stage each and one left in flight are saved by the engine, a
  second server loads the save, and all eight end on the plan of an undisturbed
  solve, bit for bit.

`game.server_save` writes nothing on a headless server with nobody connected,
however many ticks follow. The launcher uses the save the server writes when it
quits.

## Cost

Ticks until a solve finishes, all 9,796 problems (LuaJIT; a tick is one call of
the pump):

| | Median | 90% | 99% | Most |
| --- | --- | --- | --- | --- |
| `essential` | 28 | 57 | 161 | 1,079 |
| `legacy` | 25 | 47 | 132 | 1,301 |

The classification takes a median of 2 of those ticks, 22 at 99%, and 560 at
most. Time, on every twentieth problem (491) with stock Lua 5.4.6 in one
process on a shared cloud machine: 67.6 s in all for `essential` against 61.6 s;
the heaviest single tick of a problem is 6.0 ms at the median against 3.1 ms,
and 39 ms against 50 ms at 99%. The game runs a modified Lua 5.2 on other
hardware, so these compare the two norms and are not predictions of frame time.

## Open

- `essential` heats steam in order to let it out. On pyanodon `seed_264
  cycle_recipe tnetneg h24` (second set) 671/s of steam made at 150 degrees has
  to leave. The plan runs 3.4 machines of `steam-heating` on 0.67/s of fuel
  rods to bring it to 500 degrees first, and lets it out there; the audit's
  trim plan lets it out as it is made. The unavoidable-surplus group of that
  problem is `steam@15..500` and `steam@500`. The norm gives the cheap surplus
  price to the members of a group, and `create_problem` gives a consumer's
  range (`steam@15..500`) no surplus escape, so steam can leave at that price
  only as `steam@500`, and at 150 degrees it pays the price of an avoidable
  surplus. This reading comes from the code and the audit sheet (`REVIEW
  rework_trade` since the audit's correction); no solve was run to test it,
  and how many plans it shapes was not counted.
- The bridges' tie-break under the other norms.
- Six `essential` plans of the third set that miss a target of a rare rocket
  part with no machine running. The audit sheets say why: the target is
  `rocket-part [rare]`, and no placed recipe makes or uses it (the placed
  `rocket-part` recipe makes the normal one), so no plan can meet it. The
  problems come out of the chain explorer like that; it was not looked into.
