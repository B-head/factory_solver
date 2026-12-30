# Solver research

What has been learned about formulating and solving production chains for this mod:
which ideas work, which do not, and how well each claim is supported. It is written
for people who change the solver. Players do not need it, and it is excluded from
the published mod.

How the shipped code is structured is described in
[CONTRIBUTOR.md](../../CONTRIBUTOR.md). This folder records *why*, and what was tried
on the way.

## Where to start

| If you want to... | Read |
| --- | --- |
| understand the words used here | [glossary.md](glossary.md) |
| know what a correct answer is | [problem-definition.md](problem-definition.md) |
| check whether an idea was already tried | [rejected.md](rejected.md) |
| run or judge an experiment | [measurement.md](measurement.md) |

By topic:

- [interior-point-method.md](interior-point-method.md): convergence, zeros, scaling,
  tie-breaks, warm starts, speed
- [elastic-necessity.md](elastic-necessity.md): when an import or dump cannot be
  avoided
- [placement.md](placement.md): the two "Sparse" norms, and deficit detection
- [import-vs-fabricate.md](import-vs-fabricate.md): prices, target rescue, and the
  core open question
- [surplus-vs-machines.md](surplus-vs-machines.md): what removing an avoidable
  surplus costs in machines, and where
- [purchase-marker.md](purchase-marker.md): what a plan does when the player
  allows a made material to be bought as well, and the price that said "may"
  until 2026-12-30.
- [marker-price.md](marker-price.md): the price of a "may be left over" marker
  on a ladder from 64 machines a unit down to a sixteenth, what each price
  reaches and what it stops
- [marker-variety.md](marker-variety.md): the share of the plans of use that
  some combination of the two markers reaches on small problems (every
  combination solved, every vertex plan enumerated), and why the purchase
  marker went to the price of a raw input
- [rework.md](rework.md): plans that work a surplus into as much or more of
  another on more machines, the dump prices that do not help, and the second
  solve the `essential` norm makes instead
- [norms.md](norms.md): L1, L2, L-infinity and channel merging
- [reference-and-cascade.md](reference-and-cascade.md): the executable definition and
  its approximations
- [other-calculators.md](other-calculators.md): how other tools formulate the
  problem
- [essential-default.md](essential-default.md): what was checked before
  `essential` became the norm of a new solution, and the tie-break defect found
  on the way
- [objective-direction.md](objective-direction.md): reading from the dual
  variables whether a plan's machines are held up by the targets or pushed up by
  the surplus penalty, how far that settles the plans flagged for scale, and
  the ruling and audit rule that came of it

## Main open questions

1. **Import, fabricate or dump?** No rule computed before solving is known to choose
   correctly. ([import-vs-fabricate.md](import-vs-fabricate.md))
2. **Which minimal set of elastics?** Valid choices differ by orders of magnitude in
   physical flow, and nothing prefers one deliberately.
   ([placement.md](placement.md#unsolved-which-minimal-set))
3. **How should a violation be counted**, and are imports and dumps symmetric?
   ([problem-definition.md](problem-definition.md#open-questions))

## Evidence tags

- **Verified**: checked on 2026-12-22 against the code or tests at `0cc7240`. Anyone
  can repeat the check with this repository.
- **Measured**: rests on an experiment. The date is given. "Re-aggregated" means the
  original run logs were found and summed again on 2026-12-22. "Not re-aggregated"
  means the number is copied from notes made at the time. The experiments themselves
  were not run again in either case.
- **Unverified**: could not be checked.

A passage without a tag is explanation or a decision, not a measurement.

The logs and the problem corpus are not in this repository
([measurement.md](measurement.md#the-corpus)), so a **Measured** number cannot be
reproduced exactly from here. Most of the probes that produced them are in
[tests/research/](../../tests/research/README.md).

Unless stated otherwise, problem counts refer to one corpus of random pyanodon
chains. They describe that corpus, not player factories in general.

## Known outdated text elsewhere

Written before some of these results, and not yet corrected:

- `CONTRIBUTOR.md` describes one pipeline with a reachability gate. That is the
  `legacy` norm; six others exist. It also gives the recipe tie-break as 2^-10; the
  value is 2^-6.
- Comments in `solver/create_problem.lua` call the soft gate "shipped", and comments
  in `solver/cascade.lua` call the cascade "shipped". Neither is used by a selectable
  norm.
- Some comments cite probes that were deleted (`probe_vp_rescue`,
  `probe_cascade_ship`, `probe_target_rescue`), or notes that were never in the
  repository (names starting with `project_`).

## Keeping this current

- State the current conclusion. When it changes, rewrite the passage and add the old
  statement to [rejected.md](rejected.md).
- Say how each claim is supported, with a date for measurements.
- Cite commits that are on `main`.
