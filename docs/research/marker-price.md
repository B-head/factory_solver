# The price of a "may be left over" marker

A material the player marks "may be left over" (`Solution.surplus_allowed`) cost
1 a slot unit when it left, which is what 64 machines cost
(`surplus_allowance` in `manage/pre_solve.lua`). This page measures what other
prices do. "Shipped" below means that price of 1. **Since 2026-12-28 the
`essential` norm ships 2^-10**, the last row of the ladder; see
[What was decided](#what-was-decided). The marker itself is described in
[surplus-vs-machines.md](surplus-vs-machines.md), its mirror in
[purchase-marker.md](purchase-marker.md). See
[README.md](README.md#evidence-tags) for the evidence tags.

Everything here is **Measured** on 2026-12-28 with
`tests/research/probe_marker_price.lua` (LuaJIT, `essential` norm, `main`
e45f1b0) on all 9,796 explorer problems of the audit and the 16 hand-built
factories. No solve failed. Only the price of the surplus marker was changed;
the purchase marker kept its shipped price of 1.

## Why it was asked

`tests/audit/marker_reach.lua` set, on each problem, the markers that ask for
the smallest other plan of the audit (TRIM, LEAN, STRICT, SPARING or LAX; see
"The markers, measured" in `tests/audit/README.md`). Of 6,959 problems with such
a plan the marked plan arrived for 3,261 and did not move for 2,858. Nearly all
of those needed "may be left over" only, and 2,839 of them save fewer than 64
machines per unit they would let out: the solver was following its prices.

## The ladder

The same markers at six prices. "Arrives" is 90% of the way down to the other
plan or more, by machines; "larger" is more machines than without the markers.

| Price a unit | In machines | Arrives | 50 to 90% | Under 50% | Unchanged | Larger |
| --- | --- | --- | --- | --- | --- | --- |
| 1 (shipped) | 64 | 3,261 | 374 | 221 | 2,858 | 245 |
| 2^-2 | 16 | 3,774 | 452 | 268 | 2,253 | 212 |
| 2^-4 | 4 | 4,401 | 551 | 258 | 1,559 | 190 |
| 2^-6 | 1 | 5,223 | 518 | 197 | 843 | 178 |
| 2^-8 | 1/4 | 5,888 | 351 | 120 | 425 | 175 |
| 2^-10 | 1/16 | 6,368 | 207 | 63 | 148 | 173 |

- **There is no step.** Every factor of four takes 280 to 720 plans out of
  "unchanged". No price separates plans that should move from
  plans that should not, which is what
  [surplus-vs-machines.md](surplus-vs-machines.md) found for the dump price of
  the whole solve.
- **The 2,143 problems that need "may be bought" only are the control**: the
  same at every price (1,989 arrive).
- **Fewer plans grow at a lower price, not more**: 245 at the shipped price, 173
  at 2^-10. Set against the plan the same markers give at the shipped price, 22
  plans run more machines at 2^-10 (8 of them twice as many or more) and 3,648
  run fewer.
- No marked solve ended without a plan or missed a target at any price.

By how much smaller the other plan is, for the 4,816 problems that need a
surplus marker (unchanged / arrives):

| The other plan is | Problems | Price 1 | 2^-6 | 2^-10 |
| --- | --- | --- | --- | --- |
| ten times and ten machines smaller | 906 | 310 / 456 | 5 / 849 | 3 / 886 |
| half the machines or fewer | 1,630 | 909 / 437 | 98 / 1,231 | 1 / 1,525 |
| 10% to 50% fewer machines | 1,655 | 1,103 / 291 | 408 / 882 | 26 / 1,483 |
| under 10% fewer machines | 625 | 486 / 88 | 282 / 272 | 68 / 485 |

At one machine a unit (2^-6) the tenfold plans are reached; a plan of half the
size is still left alone in 98 problems.

## What a lower price costs

A marker only makes leaving a material cheaper. It never makes a line run, and
where the only reason a line runs is to use a marked material up, a cheaper
marker stops it. Three views of that.

**Every leftover of the unmarked plan marked** (4,450 problems whose plan lets
something out): a player who says of each leftover on the screen that it is
fine, without asking for another plan.

| Price | Same plan | Smaller | Half or less | Larger | Fewer lines run | More lines run | Leaves twice as much or more |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 3,883 | 474 | 116 | 93 | 278 | 281 | 92 |
| 2^-2 | 3,643 | 715 | 164 | 92 | 356 | 418 | 123 |
| 2^-4 | 3,484 | 880 | 183 | 86 | 428 | 504 | 176 |
| 2^-6 | 3,372 | 993 | 191 | 85 | 479 | 560 | 228 |
| 2^-8 | 3,324 | 1,042 | 193 | 84 | 488 | 584 | 252 |
| 2^-10 | 3,310 | 1,058 | 193 | 82 | 492 | 607 | 269 |

The marker changes 13% of these plans at the shipped price and 26% at 2^-10.
The plans that shrink save a median of 282 machines per extra unit left over at
the shipped price and 21 at 2^-10; a tenth of them save under 1.4 at 2^-10. 42
plans at 2^-10 (6 at the shipped price) leave twice as much over for less than
a tenth fewer machines.

**The maintainer's plan** (`tests/fixtures/nuc_sample.lua`, 25 lines, "use 15
uranium ore a second"). Lines that run / machines:

| "May be bought" | "May be left over" | Price 1 | 2^-2 and below |
| --- | --- | --- | --- |
| none | none, the 20, or the 15 off the main path | 11 / 45.5 | 11 / 45.5 |
| antimony oxide, plastic | none | 11 / 45.5 | 11 / 45.5 |
| antimony oxide, plastic | the 20 | 19 / 78.0 | 19 / 78.0 |
| antimony oxide, plastic | the 15 off the main path | 25 / 149.2 | 24 / 81.6 |
| antimony oxide, plastic | `pu-239`, `phosphorous-acid` | 25 / 149.2 | 25 / 149.2 |

One cell changes. With the 15 markers, the shipped price runs
`plutonium-shuffle-2` on 64 machines so that 3.2 fewer units a second of
`pu-239` and `pu-240` are left over (21 machines a unit); from 2^-2 down that
line stops and the two are left, as their markers allow. Adding one more marker
to the four that are enough stops lines at any price for `plutonium-oxide` and
`plutonium-peroxide` (main path), and from 2^-2 down also for `pu-238` (22
lines) and `pu-240` (24).

**A hand-built factory** ("Oil Processing 1": crude oil and coal budgets, all
of it worked up into plastic, 83.9 machines). The audit's LEAN plan lets heavy
oil, light oil and petroleum gas out and runs 41.9 machines. With the three
marked the plan is unchanged down to 2^-4, stops heavy-oil cracking at 2^-6
(67.6 machines), and at 2^-10 stops cracking and plastic altogether (41.9). The
markers were read off the LEAN plan, not set by a player who wants plastic; it
shows what marking the main product's feed does once the marker is cheap.

## Checks

- Lua 5.4 against LuaJIT on 71 problems of two corpora, 528 marked plans at the
  six prices: the same lines run and the machines agree to 1e-5.
- The headless suite with the shipped constant set to 2^-10: 373 of 374. The
  one failure is the pinned Nuc Sample count above (25 becomes 24).
- The shipped-price row equals the result of `marker_reach.lua` on every class.

## What was decided

**Decided** (maintainer, 2026-12-28): the `essential` norm prices a marked
surplus at 2^-10, the price of a raw input. The ladder has no step, so the
choice was what the marker is meant to say: "leave this over when using it up
is dear" (64 machines a unit, under which 41% of the requests above change
nothing) or "do not run machines to use this up" (2^-10, under which 2% change
nothing and a marker on the main path stops what is below it). The second is
what the marker's tooltip says. `tests/cases/lp_surplus_allowed.lua` pins both
sides on a toy, `tests/cases/marker_nuc_sample.lua` the maintainer's plan (24
lines on 81.6 machines with the 15 markers).

## What this does not decide

- The `legacy` norm. It keeps the price of 1. It prices a raw input at 1, so a
  marked surplus at 2^-10 would be far cheaper there than a raw input. Not
  measured.
- Whether the screen tells a player which material to mark, or that a marker
  on the main path of a use-up target stops the lines below it.
