# Surplus against machines

How many machines the `essential` norm spends on removing an avoidable surplus,
measured by solving every corpus problem at a ladder of prices for that surplus.
See [import-vs-fabricate.md](import-vs-fabricate.md) for the earlier price
experiments and [README.md](README.md#evidence-tags) for the evidence tags.

Everything here is **Measured** on 2026-12-26 at `00aa658` with
`tests/research/probe_surplus_frontier.lua` (LuaJIT, 1,678 pyanodon and 360 Space
Age explorer dumps plus the 16 hand-built factories; 2,052 of the 2,054 problems
finish at every price and are counted).

## Current understanding

1. Single problems have a cliff: a small surplus let out removes most of the
   machines. The cliff sits at a different price in every problem, so no price
   separates the two kinds of plan for the whole corpus.
2. A lower price for the whole solve changes three to eleven plans slightly for
   every plan it shrinks tenfold, and those slight changes are surpluses that
   more raw input would have removed.
3. The trade usually hangs on one material. Letting that material alone out
   recovers most of the saving.
4. The hand-built factories do not constrain the price from above. Fifteen of
   the sixteen have no trade at all.
5. A marker per material ("this may be left over", `Solution.surplus_allowed`)
   recovers the saving where the trade exists, and is not a
   safe thing to set blindly: the marked dump also becomes the outlet for
   surpluses that are not marked.

## The ladder

The price of a waste dump is `2^r` per slot unit (shipped: `r = 10`). A machine
costs `2^-6`, so rung `r` lets a unit of avoidable surplus out rather than spend
more than `2^(r+6)` machines on removing it. An unavoidable-surplus position
keeps its shipped price or the rung's, whichever is lower. Every solve runs
through the shipped pump (`manage/pre_solve.forwerd_solve`); only the price that
reaches `create_problem` is replaced.

Loop makeup has to move with the rung (`--makeup-follows`, a unit of makeup
stays worth 64 units of surplus). With the makeup price left alone, a cheaper
surplus also means "let far more out to buy less makeup": 18 to 30 plans grow
(pyanodon `seed_18` cycle tnetneg h48: 7 machines become 407 and 732 units/s of
surplus appear, to save 0.39 units/s of makeup). With makeup following, none do.

| Machines a unit of surplus is worth | Unchanged | Changed, under 3x | 3x smaller or more | 10x and 10 machines smaller | Hand-built plans changed |
| --- | --- | --- | --- | --- | --- |
| 65,536 (shipped) | 2,052 | 0 | 0 | 0 | 0 |
| 16,384 | 2,003 | 38 | 7 | 4 | 0 |
| 4,096 | 1,934 | 85 | 14 | 18 | 0 |
| 1,024 | 1,829 | 145 | 25 | 53 | 0 |
| 256 | 1,651 | 244 | 69 | 88 | 0 |
| 64 | 1,478 | 348 | 99 | 127 | 1 |

"3x smaller or more" excludes the next column. At 4,096 one further plan grows
by more than 1.1 times.

The hand-built plan that changes at 64 is *Begining*: the 36 machines that work
0.5/s of copper ore through to research become 0.2 machines that mine the ore
and let it out (71.6 machines per unit). 36 is the approved plan, so the price
cannot go below 72 machines per unit. Nothing bounds it from above.

## Cliffs

Of the 88 plans that shrink tenfold at 256 machines per unit (median factor 36,
twelve above 1,000):

- 65 make at least 90% of the reduction (in logarithm) in a single rung.
- The largest step is at 16,384 for 4 of them, at 4,096 for 14, at 1,024 for 35
  and at 256 for 35.
- A unit of surplus let out saves between 195 and several thousand machines
  (median 1,505, upper quartile 6,896).
- The surplus let out is small: median 0.8 units/s, three quarters under 1.8.

The factor by which the 401 changed plans shrink has no gap either: 105 under
1.1, 106 up to 2, 33 up to 3, 69 up to 10, 40 up to 30, 23 up to 100, 7 up to
300, 6 up to 1,000 and 12 above.

Whether the material let out is made from the target's own output or is a
by-product beside it does not separate the cases (makeup price fixed, plans at
least three times smaller at 256: 77 downstream only, 57 by-product only, 23
both).

Examples, shipped plan against the cheaper one:

- pyanodon `seed_53` cycle tnetneg h48 (one machine of `battery-mk01`): 9,363
  machines with no surplus against 8.4 machines that let out 3.8/s of creosote.
  The large plan makes about 620 times the target recipe's battery output with
  another recipe, to use up what the creosote is turned into.
- pyanodon `seed_117` cycle ttrapdown h48 (`crco-alloy` 1/s): 876,340 machines
  against 276.5 that let out 2,500/s of cold clean air.
- pyanodon `seed_26` cycle trecipe_con h24 (one machine of a recipe that makes
  biomass): 4,405 machines against the one target machine, whose whole product
  is let out. This is the *Begining* shape, and the large plan is the one that
  does something.
- pyanodon `seed_150` cycle tnetneg h48: 537,320 machines, 119,330 at 16,384 and
  92,412 at 4,096 and below. The maintainer had judged by eye that only a very
  large plan is plausible here.

## One material

For every plan at least 1.5 times smaller at 256 (219, makeup price fixed), each
material the cheaper plan lets out was priced at 256 alone, the others at the
shipped price (`--places 2`).

| Share of the reduction one material recovers | All 219 | The 87 that shrink tenfold |
| --- | --- | --- |
| 90% or more | 159 | 60 |
| 50% to 90% | 34 | 18 |
| under 50% | 26 | 9 |

In 99 of the 219 the cheaper plan lets out one material only. Where it lets out
several, usually one matters (`seed_144` cycle tnetneg h24: arthropod blood
alone takes 4,747 machines to 5.1, guts or brain alone leave 4,747).

## What the audit says

The plans at 256 under the triage of `tests/audit` (rules as at `00aa658`):
OK 1,779, REVIEW 173, NG 102, against 1,878 / 175 / 1 for the shipped price.
101 of the NG are `improvable_with_raw` (a surplus more raw input removes; these
plans are a median 2.5 times smaller than the shipped ones). REVIEW does not
shrink, it changes kind: `out_of_scale` 65 to 22, `surplus_trade` 2 to 52,
`improvable_at_scale` 0 to 26. All sixteen hand-built plans stay OK.

Used as a reference plan instead, the plan at 256 shows 35 shipped plans the
triage calls OK that are 10 to 237 times larger than it. The trim plan sees most
of them, but its scale test is set to 300 times so that *Begining* (36 times its
trim plan) passes. A reference that leaves all sixteen approved plans alone
could use the ordinary test of 10 times and 10 machines. At 1,024 it would show
16 such plans, at 4,096 four.

## The marker

`Solution.surplus_allowed` (a list of typed names, `manage/pre_solve.lua`
`apply_surplus_allowed`) prices the dump of each named material at 1 a unit, the
price of an unavoidable dump (64 machines), in every build of the solution.
`tests/cases/lp_surplus_allowed.lua` pins it. The player sets it in a dialog
or on a product; the dialog shows the plan next to the one without the marker, because of the plans that grow (below).

Only `legacy` and `essential` act on it. On the small two-recipe pair of the test
the other norms (`l1`, `l2`, `l2_baseline`, `linf`, `batch`, `smart`) return the
same plan with and without the marker, so the UI says that they ignore it.

Measured with `--allow 2`: the materials marked are the ones of which the plan
at 256 lets out more avoidable surplus than the shipped plan, which is what one
extra solve could offer a player. 345 problems have such a material, none of the
hand-built ones. The plan at 256 is at least ten times and ten machines smaller
in 88 of them (the "hint" below; 52 of the 88 have one such material, 17 two,
the rest three to eight).

| All offered materials marked, the 88 | Price 4 | Price 1 (built) | Price 2^-10 |
| --- | --- | --- | --- |
| recovers 90% or more of the reduction | 83 | 82 | 82 |
| 50% to 90% | 3 | 4 | 4 |
| under 50% | 2 | 2 | 2 |
| lets out over 1.5 times the surplus of the plan at 256 | 3 | 4 | 8 |

None of the 88 grows, none stays unfinished, none imports more. The price of a
marked dump hardly matters. The two that recover little have a plan at 256 that
also buys cheaper makeup, which the marker does not touch (`seed_40` up
srnuclear: 3,954 machines to 1,411, the plan at 256 has 7; `seed_36` cycle_scc
cyconly: unchanged). With only the best single material marked: 59 / 19 / 10.

The other 257 problems (smaller trades): 213 recover 90% or more of what there
is to recover. **Eleven plans grow**, by 1.2 to 16.7 times (`seed_49` cycle
trecipe_con h48: 107.5 machines to 1,797 with `mukmoux-food-01` marked, the plan
at 256 has 10.8). In all eleven the unmarked surplus shrinks and the marked one
grows: the barrel surplus of `seed_49` (0.062 a second, still worth 65,536
machines a unit) is turned into 9.5 a second of the marked material. A marker is
an outlet for everything that can be made into the marked material. Price 4
does not help (ten plans grow, nine of them the same).

Under the `legacy` norm the same markers make the plan at least ten times
smaller in 33 of the 88, three times in 7, slightly in 12, leave 30 alone and
make three larger (`seed_148` cycle tnetneg h24: 1.35 machines to 68.5 while the
import halves). In the remaining three the legacy plan without markers runs
nothing and misses its target; with them two meet it (`seed_74` cycle tnetneg
h24 and h48) and one still does not. The legacy plan was already small in most
of the 88.

## The marker on the plans the audit questions (2026-12-27)

The audit passes a plan that is large because it leaves less over, on the
maintainer's ruling that the smaller plan is a marker away
(`tests/audit/README.md`, "The ruling of 2026-12-27"). That was measured on the
500 `essential` plans, of the 9,796 problems of the three corpora, that read
`REVIEW` before the ruling (`tests/research/probe_marker_reach.lua`). On
each, the materials that the smaller plan of the audit sheet lets out in a
larger amount than the shipped plan were marked (the trim plan or the lean
plan, whichever has fewer machines; a median of three materials, one on 144
problems, 25 at most), and the shipped pump solved again. 489 problems have
such a plan; six miss a target and five have no smaller plan.

| Marked plan, as a share of the way down to the smaller plan | Shipped price (1) | Price 2^-10 |
| --- | --- | --- |
| 90% or more | 315 | 445 |
| 50% to 90% | 50 | 20 |
| 1% to 50% | 36 | 5 |
| unchanged | 62 | 0 |
| larger than the unmarked plan | 26 | 19 |

- At the shipped price a marked surplus still costs what 64 machines cost. All
  62 plans the marker leaves alone save fewer than 64 machines per unit of
  surplus the smaller plan lets out (a median near 10; pyanodon `seed_26 cycle_recipe
  vex_sex trecipe_con h48`: 589 machines against 1 to use up 10/s of biomass,
  58.8 a unit), and so do 48 of the 51 `OK` plans that move part of the way.
  The plans that arrive save a median of over 100 a unit. "The price of a marked
  dump hardly matters" above was measured on the 88 plans with a tenfold cliff
  at 256 machines a unit, which are all on the far side of 64.
- With the marker nearly free (2^-10) nothing stays, and 429 marked plans are
  within 10% of the smaller plan (241 at the shipped price).
- The plans that grow are the outlet effect measured above, on a wider set: 26
  at the shipped price (a median of 1.9 times, Space Age `seed_226 cycle_recipe
  vex_sex trecipe_con h24` 41 times), 19 when nearly free. The marked set here
  is everything the smaller plan lets out, so marking "the other surplus as
  well" does not undo it.
- One marked plan imports more than the unmarked one, at either price.

Not decided by this: which price the marker should have. A price of zero makes
the marker say "this may leave in any amount", which is what its name says; the
shipped price says "this may leave when it saves 64 machines a unit", which no
screen tells the player.

## Open

- Which plan is better in a given problem is not decided by any of this. The
  only answers known are the sixteen approved plans and one judgement by eye.
- The marker is not audited (no sheet reads `surplus_allowed`).
- Two problems do not finish at some rung: pyanodon `seed_124` cycle tnetneg h48
  down to 4,096, and `seed_73` cycle ttrapdown h48 from 4,096 down.
- The rework plans (`rework_trade`, an avoidable surplus turned into an
  unavoidable one on more machines) are mostly untouched by this price: 47 of
  the 67 flagged for nothing else are the same plan at 256.
