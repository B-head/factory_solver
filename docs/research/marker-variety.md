# The plans the marker combinations reach

How many of the plans a player could want can be had by setting the two markers
("may be left over", `Solution.surplus_allowed`; "may be bought",
`Solution.purchase_allowed`) in some combination, and what the price of the
purchase marker does to that number. It ends in a decision:
[What was decided](#what-was-decided). The markers are described in
[surplus-vs-machines.md](surplus-vs-machines.md),
[purchase-marker.md](purchase-marker.md) and [marker-price.md](marker-price.md).
See [README.md](README.md#evidence-tags) for the evidence tags.

Everything here is **Measured** on 2026-12-30 (`essential` norm, `main` 6fe6035)
with `tests/research/probe_marker_variety.lua` (LuaJIT),
`tests/research/marker_variety_pareto.py` and
`tests/research/marker_variety_tables.py`, and with
`tests/audit/marker_reach.lua` for the large problems.

## Why it was asked

The maintainer proposed another goal for the research: not one good plan, but
as many kinds of plan as possible within reach of the markers. A count alone
rewards useless plans, so what was measured is a share: of the plans that are
of use, how many does some combination of markers give?

## What was measured

- **Place.** An intermediate that can carry a marker: "may be bought" where the
  plain build (every hatch open) has a `|shortage_source|`, "may be left over"
  where it has a `|surplus_sink|`. A problem with n places has 2^n combinations.
- **Problems.** The 7,758 explorer problems of the two held-out sets. 517 have
  2 to 12 places; 444 of those are distinct LPs (339 vanilla, 50 Space Age, 36
  pyanodon, 14 quality, 5 Space Age with quality). Every combination of every
  one was solved through the shipped pump: 618,824 solves at the shipped
  prices, about 11 ms each.
- **Kind of plan.** The set of recipes that run, the set of materials bought and
  the set of materials left over (a fluid at any temperature is one material).
- **All plans there are.** Every vertex of the plain LP with the targets met
  exactly, enumerated exactly (cdd, rational arithmetic).
- **Useful.** A vertex plan is useful when no feasible plan is at most as large
  on every axis and smaller on one (an LP per vertex, HiGHS). The axes decide
  what that means:

| Axes | What is an axis | Useful kinds (444 problems) |
| --- | --- | --- |
| `fine` | each raw input, each import, each surplus, machines | 5,596 |
| **`mid`** | each import, each surplus, and one axis of effort (machines / 64 + raw input / 1,024, the rate `essential` itself uses) | 4,318 |
| `c4` | the totals of raw input, import, surplus, machines | 1,989 |
| `c3` | the totals of import, surplus, machines | 1,686 |

`mid` is the headline: its useful plans are exactly the ones some set of
per-material prices on imports and surpluses could pick, which is all a
per-material marker can ever do. The totals do not fit the markers. They
compare "leave A over" with "leave B over" by amount, so 258 of the 919 kinds
the shipped markers reach count as useless under `c3`, although a player chose
them by marking.

A solved plan is matched to the vertex nearest to it on the recipes' machines
(the matched kind was the nearest one in every case; distances up to 4e-3).

## At the price of 1

With "may be bought" at 1 a unit (sixty-four machines) and "may be left over"
at 2^-10:

- No combination fails: every one of the 618,824 ends with a plan that meets
  its targets and sits on a vertex.
- 275 of the 444 problems give the same plan whatever is marked.
- 919 kinds are reached, 2.07 a problem (18 at most). 909 of them are useful
  under `mid`: **21%** of the 4,318. Under `c3` it is 39%, under `fine` 16%.
- A reached kind needs few marks: none 444, one 317, two 127, three 31, never
  more.
- Of the 3,409 useful kinds not reached, 3,191 buy a set of materials that no
  reached plan buys, 93 leave another set over and 125 have the books of a
  reached plan with other recipes.
- The 10 reached kinds that are not useful are the recipe tie-break at work
  (basic oil processing chosen over advanced at 0.5% more cost).

The number is decided by what the purchase marker means. At 1 a unit it buys
only what takes more than sixty-four machines a unit to make, and in small
problems nearly nothing does.

A vanilla problem of four recipes that builds cargo wagons (seed 9) shows it.
Its eight useful kinds are the eight subsets of {iron gear wheel, iron plate,
steel plate} to buy. At 1 every combination gives the plan that makes all
three. At 2^-10 each of the eight is reached, by marking exactly the materials
it buys.

## Other prices of the purchase marker

| Bought / left over, a unit | Kinds reached | Useful (`mid`) reached | Share | Problems that never change | Problems with every useful kind reached |
| --- | --- | --- | --- | --- | --- |
| 1 / 2^-10 | 919 | 909 | 21.1% | 275 | |
| **2^-10** / 2^-10 | 4,046 | 4,031 | 93.4% | 10 | 364 |
| 2^-20 / 2^-20 | 4,125 | 4,100 | 95.0% | | 378 |
| any of the three | 4,178 | 4,153 | 96.2% | | 388 |

- At 2^-10 a reached kind needs one mark (1,420), two (1,536), three (585),
  four (57) or five (4): 98% within three.
- **49 of the 919 kinds are lost at 2^-10**, 48 of them in Space Age problems:
  an asteroid loop that runs and buys only what it falls short of. At 1 the
  marker says "buy the shortfall"; at 2^-10 it says "buy this", and the loop
  stops. The two readings together would reach 96%.
- Below 2^-10 little is left to gain (79 kinds for both markers at 2^-20), and
  275 combinations then land between two vertices.
- Of the 287 useful kinds still out of reach at 2^-10, 156 have the books of a
  reached plan with other recipes.

The ladder, on the 328 problems with at most 10 places:

| Price of a bought unit | Share reached | Problems that never change | Kinds of the price-1 row lost |
| --- | --- | --- | --- |
| 1 | 22.1% | 226 | 0 |
| 2^-2 | 28.1% | 133 | 2 |
| 2^-4 | 39.5% | 67 | 4 |
| 2^-6 (one machine) | 86.3% | 30 | 17 |
| 2^-8 | 93.9% | 9 | 21 |
| 2^-10 (a raw input) | 94.5% | 9 | 21 |
| 2^-20 | 95.5% | 8 | 21 |

The step is where a bought unit costs about one machine. Just there the answer
hangs on whether a recipe takes a little more or less than a machine a unit,
which means nothing to a player; 2^-10 is past it and is a price the solver
already has.

## Large problems

No enumeration is possible there (problems with 12 places have 55 kinds on
average and up to 454). What can be asked is what the audit asks: do the
markers that point at a smaller plan arrive at it
(`tests/audit/marker_reach.lua --price 0.0009765625`, all 7,758 problems)? Of
the 5,198 with another plan at least 5% smaller that takes marks, 1,807 mark a
purchase:

| The marked plan | Bought at 1 | Bought at 2^-10 |
| --- | --- | --- |
| arrives (90% of the way or more) | 1,674 | 1,730 |
| goes part of the way | 42 | 33 |
| is unchanged | 46 | 4 |
| is larger than without the markers | 45 | 39 |
| no plan | 0 | 1 |

58 arrive that did not, 2 no longer do. One of the two runs 9% more machines
(4.65 to 5.05, against 7.15 unmarked) and is the only marked plan that grows by
more than 1% with the price. The other ends `singular`: a quality problem of
8.76 million machines unmarked, whose flat-price reference solve itself fails
in 5 of 8 repeats; where that finishes, the marked solve at 2^-10 failed 3
times of 3. The 3,391 sets with "may be left over" alone are identical, as
they must be.

The maintainer's plan "Nuc Sample" (25 lines, five marker sets, six prices from
1 to 2^-10): the same lines run at every price (11, 11, 19, 24, 25). The set
that runs all 25 goes from 149.2 machines to 159.9 below 1: with the bought
plastic cheap, the lower lines run an eighth harder and use up two unmarked
leftovers the price-1 plan kept.

Earlier evidence ([purchase-marker.md](purchase-marker.md)): with one made
material marked on 4,240 problems, 783 buy some at 1 and 2,276 at 2^-10; the
plans that grow are 246 and 244.

## What was decided

**Decided** (maintainer, 2026-12-30): the `essential` norm prices a marked
purchase at 2^-10, the price of a raw input and of a marked surplus. The marker
now says "take this from outside": the lines that make a marked material run
only where that is cheaper than a raw unit, or where something else needs them.
`tests/cases/lp_purchase_allowed.lua` pins both sides on a toy,
`tests/cases/marker_nuc_sample.lua` the maintainer's plan (25 lines on 159.9
machines with the four markers).

## What this does not decide

- The `legacy` norm keeps 16. It prices a raw input at 1, and nothing here was
  measured under it.
- The 49 kinds that only "buy the shortfall" reaches. A marker with two steps
  ("buy the shortfall" / "buy") would keep them; it needs a screen and a save
  format and was not built.
- Whether the share is the right goal. It is measurable and it tells settings
  apart, but "useful" here includes the trivial plans (buy every ingredient,
  run one recipe), the problems are small and three quarters of them vanilla,
  and the axes, the rate of effort and the kinds are choices of this
  measurement.
- Free combinations on large problems. There the markers were set one way a
  problem, toward the audit's smallest other plan.
