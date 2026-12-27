# A surplus worked into a larger one

Why some `essential` plans run more machines and still leave as much or more
over than a smaller plan does, what was tried against it, and the second solve
the norm now makes. See [surplus-vs-machines.md](surplus-vs-machines.md) for the
price of an avoidable surplus, [import-vs-fabricate.md](import-vs-fabricate.md)
for the earlier price experiments and [README.md](README.md#evidence-tags) for
the evidence tags.

Everything here is **Measured** on 2026-12-27 at `a893dc3` with
`tests/research/probe_rework.lua` (LuaJIT) on the 9,796 problems the audit keeps
(1,678 pyanodon and 360 Space Age explorer dumps, 7,758 unseen ones) and the 16
hand-built factories. 9,790 problems finish under every variant; the other six
are quality problems with a target nothing can make, the same under each.

## Current understanding

1. The dump-side classification makes this happen by definition. A surplus is
   *avoidable* exactly when some combination of the recipes turns it into
   dumps at unavoidable-surplus positions. With an unavoidable dump at 1 and
   any other at 1,024 per slot unit, the norm never leaves an avoidable surplus
   where it is: it works it into up to 1,024 units elsewhere, on up to 65,536
   machines per unit.
2. Where the surplus at the end is as large as the one it replaced, or larger,
   that plan is larger and leaves more over. The audit had 54 such plans
   `REVIEW`; 46 are this conversion, 4 only print as "same total" (0.1% to 0.4%
   less), and 4 are a different case (below).
3. No price for the unavoidable dump separates the conversions worth making
   from the others. Every rung between the two tiers shrinks some plans and
   grows about as many.
4. A second solve does. Where the finished plan lets something out at an
   unavoidable position, the same build is solved once more with every dump at
   the waste tier, and the smaller plan stands when it leaves no more over.
   169 plans change, every one to fewer machines, none to a surplus in all or
   an import that is larger by 1%.
5. The audit's `surplus_trade` rule and its rule for "a smaller plan does
   without one of the surpluses" disagree on these problems: for 28 of the 169
   both the converted and the unconverted plan read `REVIEW`. Which of the two
   is the better plan is the maintainer's call (see [The audit](#the-audit)).

## The mechanism

pyanodon `seed_88` cycle_recipe vex_sex trecipe_con h24: the pinned recipe
`biomass-chitin` makes 1.667/s of biomass. The norm's plan runs 1,956 machines
to use the biomass up and lets out 53.33/s of hydrogen chloride at an
unavoidable position (5.333 units). The plan that lets the biomass out runs
1.476 machines and leaves 1.667 units over. At the norm's prices the first
costs 1,956 / 64 + 5.333 = 35.9 and the second 1,707.

Only 1,144 of the 9,790 plans let anything out at an unavoidable position as
their sheets count it (1,161 by the solver's own variables, above 1e-6 units).
In the other 8,646 the cheap price buys nothing, and the plan at one flat dump
price has the same machine count (checked on all of them).

## Prices that were tried

Each row is one solve of every problem through the shipped pump with the
unavoidable dump at another price, against the shipped plan. "Tenfold" also
asks for ten machines of difference.

| Unavoidable dump | Fewer machines (1% or more) | Tenfold fewer | More machines (1% or more) | Tenfold more | Less left over in all (1% or more) |
| --- | --- | --- | --- | --- | --- |
| 1 (shipped) | 0 | 0 | 0 | 0 | 0 |
| 4 | 6 | 2 | 38 | 1 | 52 |
| 16 | 17 | 5 | 84 | 2 | 103 |
| 64 | 44 | 5 | 94 | 5 | 137 |
| 256 | 78 | 11 | 109 | 12 | 185 |
| 1,024 (flat: no dump-side classes) | 176 | 27 | 117 | 12 | 254 |
| 1 up to the amount the smallest plan lets out there, 1,024 beyond | 164 | 26 | 78 | 9 | 203 |

The plans that grow are the other side of the cheap price: with it gone, a
surplus that no plan avoids is fought with machines. pyanodon `seed_9`
both_recipe goes from 3.27 machines to 2,696 to let out 1.4/s of biomass instead
of 1.667/s; `seed_65` cycle_recipe ttrapdown h48 from 68,132 machines to 7.08
million to let out no cages instead of 753/s. At the flat price one plan leaves
5% more over (pyanodon-new `seed_213` cycle_recipe ttrapdown h48) and six import
more.

At 256, 23 of the 54 are still the larger plan. The allowance in the last row
(an extra row and an excess variable at the waste tier, the allowance read off a
solve with every dump nearly free) fixes one problem more than the flat price
does and was dropped.

Of the 54 at the flat price: 46 shrink, 4 stay, and 4 grow to a plan with no
surplus at all (pyanodon `seed_25` 620 machines to 1,988, `seed_26` 4,404 to
5,328, pyanodon-new `seed_160` cycle_recipe trecipe_con h48 19,202 to 27,189,
`seed_200` both 26.3 to 505). In those four the shipped plan is the smaller one,
and the plan the audit holds against it is smaller still.

## The second solve

`pick` in `tests/research/rework_variants.lua`, built into the norm as
`EssentialState.flat` (`manage/pre_solve.lua` `M.essential_plan_step`):

1. Solve as before. If the finished plan lets nothing out at an unavoidable
   position (under 1e-6 units), it stands.
2. Otherwise hold it aside and solve the same configuration (reopened hatches
   and paper-target variant as settled) with every dump at the waste tier.
3. The second plan stands when it runs fewer machines by more than 1% and lets
   out, brings in and misses no more (a relative 1e-4 plus 1e-6). Otherwise the
   first plan is put back as it was, with no third solve.

The 1% is the only width that was measured.

| | Shipped | Flat price | Second solve |
| --- | --- | --- | --- |
| Plans with fewer machines (1% or more) | 0 | 176 | 169 |
| Plans with more machines (1% or more) | 0 | 117 | 0 |
| Plans that leave less over in all (1% or more) | 0 | 254 | 126 |
| Plans that leave more over in all (1% or more) | 0 | 1 | 0 |
| Plans that import more (1% or more) | 0 | 6 | 0 |
| Pump ticks, all problems | 364,359 | 363,828 | 405,057 |
| Hand-built factories changed | 0 | 0 | 0 |

Of the 169: 65 run half the machines or fewer and 26 are tenfold smaller; the
median ratio is 0.68, and their machines sum to 0.41 million instead of 12.79
million. 167 let less out at unavoidable positions and 165 of those more
elsewhere; in two only the machines change. 43 leave the same in all (within
1%), so there the second plan differs in where the surplus sits and in size
alone: pyanodon-new `seed_209` up_recipe ttrapdown h96 lets out 5.64 units of
propene and 0.05 of propene canisters on 125 machines instead of 5.69 units of
canisters on 18,810. 162 of the 169 are pyanodon problems. The largest is
pyanodon-new `seed_401` cycle_scc ttrapdown h24: 12.2 million machines and 2.74
million units left over become 162 thousand and 48.9 thousand.

The extra ticks (11%) are the 1,161 second solves, of which 169 stand and 992
are dropped for the plan held aside (median per problem 28 to 29, 99th
percentile 162 to 190; measured on the norm as built, `--variants
shipped,built`). "Import more" counts 1% or more: two of the 169 import 0.1%
more by their sheets, under 1e-5 units, which is the noise of two solves.

The earlier rejection of the flat price (the comment on the prices in
`manage/pre_solve.lua`, 2,054 problems) stands: as the price of every solve it
grows 117 plans. The second solve takes its plan only where it is the smaller
one.

## The audit

Sheets were made for the candidates on the 1,144 problems and the hand-built
factories; the other sheets are those of the shipped plan (`rules_2026-12-27b`,
essential 9,714 `OK` / 82 `REVIEW` / 0 `NG`).

| | Shipped | Flat price | Second solve |
| --- | --- | --- | --- |
| Rules as they are | 9,714 / 82 / 0 | 9,661 / 135 / 0 | 9,688 / 108 / 0 |
| With `triage.TOTAL_WEIGHED` | 9,714 / 82 / 0 | 9,737 / 59 / 0 | 9,761 / 35 / 0 |
| Of the 54, `OK` with the switch | 0 | 49 | 46 |
| `OK` to `REVIEW` with the switch | 0 | 27 | 0 |
| Hand-built factories | 16 `OK` | 16 `OK`, same machines | 16 `OK`, same machines |

Under the rules as they are, the second solve moves 19 sheets to `OK` and 45
from `OK` to `REVIEW`, all `surplus_trade`; 28 more are `REVIEW` before and
after. `surplus_trade` (R6, from the ruling of 2026-12-22 that a surplus moved
to an unavoidable position is a question) fires on the smaller plan because a
reference makes the conversion; the rule of 2026-12-27 fires on the converted
plan because a smaller plan does without the surplus and the total is no less.
pyanodon `seed_52` cycle_recipe vin_sin trecipe_con h24: the shipped plan (131.9
machines, 70.71 units left over) is `REVIEW`, and so is the second plan (12.2
machines, 13.56 units), because a reference on 28.86 machines holds the
avoidable surplus at 1.301 units instead of 4.014.

`triage.TOTAL_WEIGHED` (a research switch, off while this was measured) is the
narrower reading of R6 that removes the contradiction: no `surplus_trade`
against a reference that runs more machines and lets out as much in all or
more. It changes no verdict of the shipped plans. It narrows a ruling, so it
was put to the maintainer, who chose the second solve with the narrowed rule
(2026-12-27). The switch is gone and the reading is R6 itself
(`tests/audit/README.md`, "The decision of 2026-12-27 on moved surpluses").

With the switch the second solve leaves 35 `REVIEW`: `out_of_scale` 12,
`import_trade` 7, `target_not_met` 6, `rework_trade` 6, `surplus_trade` 2,
`scale_vs_surplus` 1, `makeup_vs_surplus` 1. Eight of the 54 are among them: the
four that only print as the same total, and the four where the flat-price plan
is the larger one.

It would also move three of the four calibration cases written for R6 (c107,
c109, c110, all `legacy` plans) to `OK`.

## As built

The norm with the second solve built in (622e6e1) was audited on all 9,796
problems and the 16 hand-built factories. Every plan is the one the probe-side
rule gave: 169 changed against the shipped plans, 9,643 the same to 1e-6 in
machines, surplus and import. 9,688 / 108 / 0 under the rules as they are,
9,761 / 35 / 0 with the switch. The record is in `tests/audit/README.md`.

## Not known

- Whether a plan better than both exists on these problems. Only the two were
  compared.
- Other widths than 1% for "fewer machines".
- What a reviewer model makes of sheets under the switch: none has read one.
