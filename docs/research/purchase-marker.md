# The "may be bought" marker

What happens to a plan when the player allows a material that the line set makes
to be brought in from outside as well (`Solution.purchase_allowed`,
`apply_purchase_allowed` in `manage/pre_solve.lua`). The mirror of the "may be
left over" marker of [surplus-vs-machines.md](surplus-vs-machines.md). See
[README.md](README.md#evidence-tags) for the evidence tags.

Everything here is **Measured** on 2026-12-27 with
`tests/research/probe_purchase_marker.lua` (LuaJIT) on explorer problems made for
the held-out test of the `essential` norm: 4,362 of the 4,676 dumps (1,713
pyanodon, 1,394 Space Age, 400 quality, 855 vanilla; the run was cut off by its
time limit in the last set), and every fourth of them for `legacy` (1,176).

## The case it was built for

A pyanodon plan of the maintainer: 25 lines from uranium ore to nuclear samples,
the only target "use 15 ore a second", 20 materials marked as allowed surplus.
The lines from the reactor down run nothing. Past the fuel cell they need antimony oxide and
plastic; a line further down gives part of both back, so the classification reads
them as a loop's makeup and prices them at 65,536 a unit, 64 times a leftover.
Leaving the fuel cells over is cheaper.

| Marked "may be bought" | Marked "may be left over" | Lines that run |
| --- | --- | --- |
| nothing | the 20, or none | 11 |
| antimony oxide, plastic | none | 11 |
| antimony oxide, plastic | the 20 | 19 |
| antimony oxide, plastic | the 20 without the 5 on the main path | 25 |
| nothing | the 20 without the 5 on the main path | 11 |

So the marker is needed and not enough by itself. With no surplus allowed, a
line further down turns one unit into many units of by-product, and stopping
early leaves less over. With a surplus allowed on the main path (plutonium
peroxide, plutonium oxide, Pu-238, industrial solvent, soda ash), the plan stops
at the first of those. The rows are the same at every price tried from 2^-10 to
16. Under `legacy` 13 lines run with or without the five. (Since the surplus
marker costs 2^-10, the fourth row is 24 lines, and two markers on Pu-239 and
phosphorous acid run all 25; `tests/cases/marker_nuc_sample.lua` holds the
present numbers.)

## The price

The price has to say "may", not "must". Two readings of a marker were solved at
each price: *made*, one arbitrary material that the plan makes is marked; and
*makeup*, every import the plan already has is marked.

`essential` (raw input 2^-10, machine 2^-6, wasted surplus 2^10 a unit), 4,240
problems with a made material:

| Price | Buys some | Stops making it | Same machines (1%) | Fewer | More |
| --- | --- | --- | --- | --- | --- |
| 2^-10 (raw) | 2,276 | 1,752 | 1,919 | 2,077 | 244 |
| 2^-4 | 1,466 | 967 | 2,729 | 1,264 | 246 |
| **1** (a marked surplus) | 783 | 420 | 3,405 | 589 | 246 |
| 16 | 679 | 346 | 3,514 | 494 | 232 |

`legacy` (raw input 1), 1,129 problems:

| Price | Buys some | Stops making it |
| --- | --- | --- |
| 1 | 507 | 406 |
| 4 | 348 | 261 |
| **16** | 175 | 91 |
| 64 | 125 | 57 |
| 256 | 95 | 41 |

**Shipped until 2026-12-30:** 1 under `essential`, 16 under `legacy`. At the raw
price a marked material is mostly no longer made; under `legacy` a unit of raw
input itself costs 1, so there the same number has to be higher. Both leave
about nine tenths of the marked lines running.

**Shipped since 2026-12-30:** 2^-10 under `essential` (the first row of its
table), 16 under `legacy`. **Decided** by the maintainer after
[marker-variety.md](marker-variety.md): at 1 the combinations of the two
markers reach 21% of the plans of use on small problems, at 2^-10 they reach
93%, because "buy this" is what most of those plans need a marker to say. The
"may, not must" reading is given up under `essential`: a marked material is
made only where that is cheaper than a raw unit.

## What to expect of a marked plan

- No plan that met its targets stops meeting them, at any price.
- A plan can grow. Of 1,368 `essential` plans whose imports were all marked, 1,018
  keep their machines, 92 shrink and 257 grow, 40 of them more than tenfold: with
  the import no longer dearer than a surplus, it is bought to use a surplus up
  (py seed_172, water: 2.35 machines to 246, surplus 1.15 to 0.15). That is the
  answer to the question the marker asks, so the screen shows both plans and does
  not warn.
- One of the 1,368 (Space Age seed_42, rail ramp) ends without a plan, at every
  price and under `legacy` too: the gap closes, the primal residual wanders
  between 1e-7 and 3e-6 until the iteration limit, and the repair there does not
  get it under the tolerance. The failure is the one described at that repair in
  `solver/linear_programming.lua`, not something the price causes. Open.

## Limits

- The classification is not redone with the marker. What else a loop holds keeps
  its makeup price; it is simply not used while the marked material is cheaper.
- The marker is not audited (no sheet reads `purchase_allowed`).
- A fluid is marked at the temperature a line makes it at. It cannot be
  bought at another temperature.
