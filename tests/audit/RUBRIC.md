# Plan audit rubric

How to decide whether a factory plan is a valid one. Written for a reviewer who has
never played a factory game and has only this file and one audit sheet at a time
(`tests/audit/make_sheets.lua` writes the sheets). The reviewer can be a person or a
language model; the task format for a model is in [JUDGE.md](JUDGE.md).

Every threshold quoted here is also a constant in [triage.lua](triage.lua), the
mechanical reading of the same rules. Change them together.

## 1. The game in one page

A factory is a set of **machines**, each running one **recipe** all the time. A
recipe turns ingredients into products at a fixed rate per machine. A **plan** says
how many machines run each recipe. Counts are fractions ("2.5 machines" means two
and a half machines' worth of work; the builder rounds up), and everything is in
steady state, per second.

The builder chose which recipes are **placed**. The solver that wrote the plan only
chose the machine counts. A placed recipe at 0 machines ("idle") is normal: the
builder offered a way of making something and the plan did not need it. The recipe
set can look odd (the sample problems are generated at random: "recycle spidertrons
to get fish" is a legal recipe set). **Judge the plan against its recipe set, never
the recipe set itself.**

From the recipe set alone, every material has a position:

- **Raw input**: a placed recipe uses it, none makes it. It comes from outside by
  design (ore, water, or whatever the builder decided to bring in). Drawing it needs
  no justification, in any amount.
- **Pure output**: a placed recipe makes it, none uses it. A product or a
  by-product. Leaving the factory is its only possible fate.
- **Intermediate**: placed recipes both make it and use it. The builder placed both
  ends, so the books are expected to balance: made as fast as used.

When an intermediate does not balance:

- **Import**: used faster than made. The difference is bought from outside.
- **Export** (surplus): made faster than used. The difference leaves the factory.

**Loops.** Recipes can feed themselves: recycling, quality upcycling, breeding,
catalysts, barrels. Two facts follow from a recipe set and are computed exactly in
section F of the sheet:

- A loop that loses material cannot run on its own; something has to top it up. If
  no raw input can, an intermediate has to be imported. That import is legitimate.
  The materials that can carry it are the **loop-makeup positions**, and they come
  in groups: a plan that uses a group must import at least one member of it.
- A loop that gains material, or a by-product without enough users, has to let
  something out: an **unavoidable surplus**, also in groups.
- A loop that only passes its material round (a coolant circuit; barrels filled
  and emptied) carries both labels, because nothing can make or use up a net
  amount of it - but it runs with no import and no surplus as long as nothing is
  taken out of it or fed into it. An import there is makeup only for what is lost
  or taken out. TIGHTEN (section G) shows when such an import is not needed.

**Targets** are what the builder asked for:

- *recipe target*: run exactly N machines of this recipe.
- *production target*: supply this much of a material. If placed recipes also use
  the material, the target pins how much of it flows through the factory, and the
  plan is expected to use it with those recipes. What leaves is a surplus like any
  other; a target does not make a material a product.
- *input budget*: a target on a raw input. "Feed the factory this much."
- A target is "exactly", "at least", or "up to" (a cap the plan should fill).

The solver counts a production target as supplied by the recipes that make the
material **plus any of that same material it imports**. The sheet shows the two
parts separately, because they are not the same thing (rules R2 and R3).

## 2. What makes a plan good

The author of the solver defines its job as three levels, in strict priority. A
lower level never buys anything on a higher one.

1. **Targets are met**, by running recipes.
2. **The books balance as far as the recipes allow.** Inside this level, in order:
   1. *Never import what the placed recipes can make.* "Could make it, outsourced
      it" is the defeat the definition was written against. It is about the
      position of the import, not its amount: importing a little of a finished
      material is worse than importing a lot of loop makeup. Leaving a target
      unmade that the recipes can make is the same defeat.
   2. *Import loop makeup only as much as needed* - but do import it: a losing loop
      that is asked for is meant to RUN on its makeup, not to be replaced by buying
      its product and building nothing.
   3. *Do not let out what the placed recipes could use* ("could consume it,
      trashed it") - but **never buy extra imports to use it up**. Raw inputs and
      machines may be spent on it.
   4. Unavoidable surplus costs nothing.
3. **Fewest machines** among the plans that are equal on 1 and 2.

Raw inputs are free at every level.

Things that follow and surprise people:

- **Smaller is not better.** A 0.25-machine plan that buys its intermediate loses to
  a 19-machine plan that makes it (case 2 below).
- **More machines is not better either.** Machines are level 3: same targets, same
  books, fewer machines wins.
- **A plan with no surplus can be the worse plan.** Buying loop makeup to burn a
  by-product (case 13) breaks 2.3: the surplus should have been let out.
- A plan may ship nothing at all (some problems only pin a recipe in the middle of
  a loop). That alone is not a defect.
- Imports of different materials are compared by count in the solver's units (1
  item, 10 of a fluid, 100 kJ of heat = 1 unit), and only between plans that import
  at loop-makeup positions alone. The sheet prints these totals.

## 3. Reading the sheet

- **A. TARGETS** - one line per target, already classified (recipe / PRODUCTION /
  INPUT BUDGET), with what the plan does and MET / NOT MET (short) / EXCEEDED /
  NOT FILLED. A production line says how much the placed recipes make and, apart,
  how much of the target material itself is brought in. When placed recipes also
  use the target material, the line ends with its `structure:` label (the same
  labels as in section C).
- **B. SUMMARY** - machines, how many intermediates balance, and two totals in
  solver units: the **import total** (all imported intermediates) and the
  **avoidable surplus total** (exports outside the unavoidable-surplus positions).
- **C. BOOKS THAT DO NOT BALANCE** - every imported or exported intermediate, with
  amounts, who makes and uses it, and a `structure:` label:
  - Imports: `MAKEABLE FROM RAW INPUTS` and `MAKEABLE ONCE A LOOP IS FED` both mean
    **no plan is ever forced to import this** (an *avoidable import*).
    `LOOP MAKEUP POSITION` means importing here can be legitimate. The label's
    `structure: LOOP MAKEUP POSITION (...)` form on a target line means the same.
  - Exports: `UNAVOIDABLE-SURPLUS POSITION` is legitimate. `CONSUMABLE` and
    `CONSUMABLE ONCE A SURPLUS LEAVES DOWNSTREAM` mean some plan could use it up -
    **not** that this plan can at these targets without paying elsewhere. Only
    TIGHTEN (below) answers that.
  - `traces`: imbalances too small to count - under 1% of the material's own
    flow, or numerical residue of the solver (under a millionth of the plan's
    largest flow, within the solver's tolerance, or on a material only idle
    recipes touch). **Never a finding**, whatever its label would be.
- **D. RECIPES** - machines and flows per recipe; idle recipes listed after.
- **E. FACTORY BOUNDARY** - raw inputs and pure outputs. No justification needed.
- **F. STRUCTURE** - the loop-makeup and unavoidable-surplus groups.
- **G. REFERENCE PLANS** - other plans for the same problem, computed by fixed
  recipes. They are evidence, not the answer:
  - **TIGHTEN** is a proof by construction. It may only use the audited plan's own
    imports and surpluses, none larger, with the targets at least as well met. Its
    headline is one of: `NO IMPROVEMENT`; `CAN BE IMPROVED WITHOUT MAKING ANYTHING
    WORSE`; `CAN BE IMPROVED BY DRAWING MORE RAW INPUT`; `SAME BOOKS ON FEWER
    MACHINES`. A plan TIGHTEN improves is beaten on its own terms, whatever one
    thinks imports, surpluses and machines are worth against each other.
  - **STRICT** and **SPARING** never import an avoidable material. When one of
    them meets the targets it proves the placed recipes can do without such
    imports, and shows what that costs. They differ in what loop makeup is worth:
    STRICT buys makeup freely to use a surplus up; SPARING buys as little makeup as
    it can and lets the surplus out (the order of section 2). Where they differ,
    SPARING is the one closer to the definition.
  - **LAX** may import or dump anything at one flat price, so it cheats wherever
    cheating is cheap. It is useful to show that a target is reachable and as a
    scale comparison. **LAX being smaller is never by itself a reason to fault the
    audited plan.**
  - A reference printed as `SAME PLAN` is the audited plan again and proves nothing.
  - A reference printed as `A DIFFERENT PLAN` gives its machines, and one line
    `import total: X (the audited plan: Y; difference D) | avoidable surplus
    total: ... (...; difference E)`. The differences are reference minus audited:
    a negative D is import the reference saves, a positive E is surplus it adds.
  - A reference is **clean** when it is printed as `A DIFFERENT PLAN`, its targets
    line shows no target short / over / unfilled, and every one of its imported
    intermediates is tagged `[LOOP MAKEUP]` (or it imports none). STRICT and
    SPARING are clean whenever they meet the targets. LAX often is not.

## 4. Decision procedure

Go through R1-R8 in order and collect findings. The verdict is the worst finding:
**NG** if any finding is NG, else **REVIEW** if any is REVIEW, else **OK**.

- NG: by the definition in section 2 the plan is defective, and the sheet shows it.
- REVIEW: the definition does not decide, or deciding takes the author's eye.
- OK: nothing found. An OK plan can have imports, surpluses, idle recipes and an
  odd shape.

"1000x" below always means: more than 1000 times the audited machine count, taking
the audited count as 1 when it is under 1. "Any clean reference" means any of
STRICT, SPARING, LAX that is clean; one is enough.

**R1 - solver state.** The header says `solver state: finished` (or `given` for a
plan supplied as numbers). Anything else: NG `not_converged`.

**R2 - a target is not met** (NOT MET, EXCEEDED or NOT FILLED in section A). A plan
in which nothing runs while a production target is asked is the classic form: the
solver "met" the target on paper by importing the material and built nothing.
- TIGHTEN meets a target the audited plan misses: NG `target_missed`.
- Else no clean reference meets every target: REVIEW `target_not_met`.
- Else (a clean reference meets every target):
  - some missed target is **not** a production target labelled `LOOP MAKEUP
    POSITION` (it is a recipe target, an input budget, a pure product, or
    `MAKEABLE ...`): NG `target_missed`. The recipes can make it.
  - every missed target is labelled `LOOP MAKEUP POSITION`: look at the clean
    reference's `import total` line, which reads "(the audited plan: Y, plus the
    Z units/s of target it does not supply; difference D)". D <= 0 for some clean
    reference - running the loop takes no more makeup than the missing amount
    itself: NG `target_missed`. D > 0 for all of them: REVIEW `target_vs_makeup`.

**R3 - the target material itself is imported, at a loop-makeup position** (a
PRODUCTION line says "N/s of this same material is brought in from outside" and
ends with `structure: LOOP MAKEUP POSITION`; an INPUT BUDGET never counts, a trace
never counts, and a target labelled `MAKEABLE ...` is an avoidable import for R5).
This is how a losing loop is meant to run, so it is a finding only if a clean
reference imports at most half as much of the target material (its targets line
says "all met", or "supplied partly by importing the target material itself" with
at most half the amount):
- that reference also has an import total of at most half the audited plan's, is
  not 1000x larger, and adds no more surplus than the import it saves (E <= -D):
  NG `paper_target`.
- otherwise: REVIEW `paper_target_trade`.

**R4 - TIGHTEN.**
- `CAN BE IMPROVED ...`: the improvement is *material* when some listed import or
  export is gone or cut by at least 20%, or a missed target becomes met.
  - not material: no finding.
  - material, and the tightened plan is 1000x larger: REVIEW `improvable_at_scale`.
  - material, headline `WITHOUT MAKING ANYTHING WORSE`: NG `improvable`.
  - material, headline `BY DRAWING MORE RAW INPUT`: NG `improvable_with_raw`
    (raw inputs are free; the plan pays an import or a surplus it need not).
- `SAME BOOKS ON FEWER MACHINES` with at least 5% fewer machines:
  NG `wasted_machines`. Under 5%: no finding.
- `NO IMPROVEMENT` or not available: no finding.

**R5 - avoidable imports** (an IMPORT in section C labelled `MAKEABLE FROM RAW
INPUTS` or `MAKEABLE ONCE A LOOP IS FED`; traces do not count):
- a clean reference is not 1000x larger: NG `outsourced`.
- clean references exist, but every one is 1000x larger: REVIEW `import_vs_scale`.
- no clean reference: REVIEW `import_trade` (the import may be what saves a
  target).

**R6 - far more loop makeup than needed.** Only when the targets are met, R3 and R4
found nothing and the audited plan has no avoidable import. A clean reference that
is not 1000x larger has an import total of at most half the audited plan's:
- and it adds no more avoidable surplus than the import it saves (E <= -D):
  NG `makeup_excess`. The audited plan buys makeup it does not need - usually to
  burn a by-product, which section 2 forbids.
- but it adds more surplus than that (E > -D): REVIEW `makeup_vs_surplus`. The
  definition still prefers the reference; how lopsided a trade the author accepts
  is not settled.
If one clean reference gives NG and another REVIEW, it is NG.

**R6b - an avoidable surplus that a clean reference does without.** Only when the
targets are met, R3, R4 and R6 found nothing, the audited plan has no avoidable
import, and its `avoidable surplus total` (section B) is above 0. A clean
reference that is `A DIFFERENT PLAN`, is not 1000x larger, has an import total no
larger than the audited plan's (D <= 0) and an avoidable surplus total of at most
half the audited plan's: REVIEW `surplus_trade`. By section 2 the reference is the
better plan (it uses up what the recipes can use and buys nothing for it), but it
gets there by letting more out at `[UNAVOIDABLE]` positions, usually on more
machines, and how far the author follows that is not settled. Never NG. A
reference that removes the surplus by importing more (D > 0) is no finding: that
is the trade section 2 forbids.

**R7 - scale.** For each of STRICT, SPARING and LAX that is `A DIFFERENT PLAN`
meeting every target, with the audited plan at least 10 machines larger:
- the reference is clean and the audited plan has at least 10 times its machines:
  REVIEW `out_of_scale`.
- the reference is not clean and the audited plan has at least 1000 times its
  machines: REVIEW `scale_vs_import`.

**R8 - anything else.** If the sheet contradicts itself, or the plan does something
a builder would plainly call wrong that no rule above names: REVIEW `other`, and
say what. Never NG on your own authority, and do not use `other` for a recipe set
that merely looks strange.

## 5. What is not a defect

- Idle recipes; intermediates listed as "untouched".
- Any raw input, in any amount. Any pure output.
- An import at a `LOOP MAKEUP POSITION`, unless R3, R4 or R6 says otherwise.
- An export at an `UNAVOIDABLE-SURPLUS POSITION`, unless R4 says otherwise.
- A `CONSUMABLE` export when TIGHTEN says `NO IMPROVEMENT` (at these targets it
  cannot be used up without raising something else), unless R6b says otherwise.
- A reference having fewer machines, when none of the rules above applies.
- Traces.
- A target on a raw input (input budget); a filled "up to" cap.
- A plan that ships nothing; fractional or tiny machine counts; a very large plan
  that no reference undercuts.

## 6. Casebook

Nineteen plans with their verdicts. Cases 1-4 are hand-built factories whose plans
the author approved, and known regressions of them; the rest are from the random
sample problems, decided by the rules above. The numbers are the ones the sheets
print.

**Case 1 - quality loop, approved (OK).** Target: up to 0.5/s of epic circuits.
19.1 machines, all seven recipes running. One import: normal `electronic-circuit`
74.17/s, `LOOP MAKEUP POSITION`. TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING:
`SAME PLAN`. LAX: a different plan on 0.25 machines that imports epic copper cable
and epic iron plate, both `[MAKEABLE ONCE FED]`. Verdict OK: the loop loses
material and is fed at a makeup position; LAX is 76 times smaller only because it
buys the intermediates, which is not clean and far from the 1000x of R7.

**Case 2 - the same problem, the cheat (NG `outsourced`).** 0.25 machines, one
recipe running. Imports: `copper-cable [epic]` 0.75/s and `iron-plate [epic]`
0.25/s, both `MAKEABLE ONCE A LOOP IS FED`. STRICT and SPARING: a different plan,
targets all met, 19.1 machines (not 1000x larger), "import total: 74.17 units/s
(the audited plan: 1 units/s; difference +73.17)". R5: NG. The audited import total
being 74 times smaller changes nothing: position beats amount, and the clean
reference is the proof that the recipes can make the material.

**Case 3 - a pinned intermediate, approved (OK), and its regression (NG
`improvable`).** Target: at least 0.5/s of `copper-ore`, which placed recipes also
use. The approved plan's line reads "placed recipes make 0.5/s. MET | ... 0.5/s is
used inside the factory, 0/s leaves it"; 36 machines, down to research; nothing in
section C. OK. The regression runs only the miner: 0.2 machines, "0/s is used
inside the factory, 0.5/s leaves it", one `CONSUMABLE` export. TIGHTEN: `CAN BE
IMPROVED WITHOUT MAKING ANYTHING WORSE`, "export of copper-ore: 0.5/s -> 0/s
(gone)", machines 0.2 -> 36. Material, and 36 is not 1000x (the audited count is
taken as 1): NG. A target on an intermediate does not make it a product.

**Case 4 - a recycling factory, approved (OK).** An input budget of 55/s of scrap.
Seven exports (`iron-plate` 4.16/s, `ice` 2.575/s, ...), all `CONSUMABLE`;
avoidable surplus total 10.17 units/s. TIGHTEN: `NO IMPROVEMENT`. STRICT and
SPARING: `SAME PLAN`. LAX: a different plan that imports three `[MAKEABLE]`
materials (not clean). Verdict OK: the label says some plan could use the exports
up, TIGHTEN says this one cannot without raising something else.

**Case 5 - nothing runs, the target is loop makeup (REVIEW `target_vs_makeup`).**
Target: exactly 1/s of `biter-egg`: "placed recipes make 0/s. NOT MET (short) by
1/s ... structure: LOOP MAKEUP POSITION". 0 machines. TIGHTEN: `NO IMPROVEMENT`.
STRICT: targets all met on 150 machines, importing `productivity-module-3` 3/s
`[LOOP MAKEUP]`: "import total: 3 units/s (the audited plan: 0 units/s, plus the 1
units/s of target it does not supply; difference +2)". SPARING and LAX: `SAME
PLAN`. R2: a clean reference meets the target, the missed target is at a makeup
position, and D = +2 > 0: REVIEW. Making the egg here means recycling three
modules per egg. Had D been 0 or less, it would be NG `target_missed`.

**Case 6 - the target is the makeup (OK).** Target: exactly 1/s of
`carbonic-asteroid-chunk`: "placed recipes make 0.6/s, and 0.4/s of this same
material is brought in ... MET ... structure: LOOP MAKEUP POSITION". The
reprocessing loop runs, TIGHTEN finds no improvement, all three references are
`SAME PLAN`. R3 finds no better reference: no finding. This is the losing loop
running on its makeup.

**Case 7 - the target bought instead of made (NG `paper_target`).** Target:
exactly 1/s of `nutrients`: "placed recipes make 0.2978/s, and 0.7022/s ... is
brought in", `LOOP MAKEUP POSITION`. Import total 0.7022 units/s. STRICT and
SPARING: targets "all met" (no target import), 0.2227 machines against 0.129,
"import total: 0.03511 units/s (the audited plan: 0.7022 units/s; difference
-0.6671) | avoidable surplus total: ... difference 0", importing `raw-fish`
`[LOOP MAKEUP]`. Clean; at most half the target import; at most half the total;
E = 0 <= 0.6671: NG.

**Case 8 - an avoidable import at equal size (NG `outsourced`).** Target: one
machine of `fish-breeding`. The plan imports `raw-fish` 1.179/s, labelled
`MAKEABLE FROM RAW INPUTS`. STRICT meets the target on the same 5.848 machines by
importing `biter-egg` at a makeup position instead; SPARING imports nothing and
lets 2.358/s of landfill out on 7.42 machines. Either is a clean reference that is
not 1000x larger. R5: NG. No saving in machines is needed for this finding.

**Case 9 - a makeup import that raw inputs replace (NG `improvable_with_raw`).**
Target: one machine of `heat-pipe`. 51.75 machines; one import,
`metallic-asteroid-chunk` 2.884/s at a makeup position. TIGHTEN: `CAN BE IMPROVED
BY DRAWING MORE RAW INPUT`: "import of metallic-asteroid-chunk: 2.884/s -> 0/s
(gone)", machines 51.75 -> 26.79, drawing more `heat-interface`, a raw input.
R4: material (gone), not 1000x: NG.

**Case 10 - a small surplus that need not exist (NG `improvable`).** A thruster
platform; `ice` 0.1036/s leaves (not a trace). TIGHTEN: `WITHOUT MAKING ANYTHING
WORSE`: "export of ice: 0.1036/s -> 0/s (gone)", one import -1.9%, machines 20.4
-> 20.36. The export is gone, so the improvement is material: NG. (The -1.9%
alone would not be.)

**Case 11 - traces only (OK).** Section C lists two `UNAVOIDABLE-SURPLUS` seed
exports and ends with "traces ...: export of yumako 0.00235/s (0.3% of its
flow)". TIGHTEN: `NO IMPROVEMENT`. The references differ by 0.02 machines of
10.25. Nothing else. OK.

**Case 12 - out of scale (REVIEW `out_of_scale`).** Target: one machine of
`wooden-chest`. 267.1 machines: the plan imports `combat-shotgun` 0.6/s at a makeup
position, recycles it for wood and runs 167 machines of `submachine-gun` to absorb
the by-products. STRICT: targets all met on 1.063 machines, importing `wood` 1.5/s
`[LOOP MAKEUP]` ("difference +0.9"). SPARING: `SAME PLAN`. LAX: 19.65 machines,
not clean. By section 2 the audited plan is the better one (0.6 units/s of makeup
against 1.5), so no NG; R6 does not apply (1.5 is not half of 0.6); R7: STRICT is
clean, the audited plan has 251 times its machines: REVIEW.

**Case 13 - makeup bought to burn a by-product (NG `makeup_excess`).** Target:
exactly 1/s of `ore-aluminium`, MET. 8.546 machines; four imports, all at makeup
positions (water, syngas, methanol, tailings); import total 11.46 units/s, no
surplus. TIGHTEN: `BY DRAWING MORE RAW INPUT`, but its only change is one import
-3.9%: not material, no finding. STRICT: import total 11.38 (difference -0.07341):
not half. SPARING: targets all met on 4.138 machines, "import total: 0.1538
units/s (the audited plan: 11.46 units/s; difference -11.3) | avoidable surplus
total: 0.3316 units/s (the audited plan: 0 units/s; difference +0.3316)". R6:
clean, not 1000x, 0.1538 is at most half of 11.46, and E = 0.3316 <= 11.3: NG.
The audited plan buys 11.3 units/s of makeup so as not to let 0.33 units/s of
biomass out. The author voted this exact pattern wrong.

**Case 14 - less makeup, but more surplus than the makeup saved (REVIEW
`makeup_vs_surplus`).** Target: one machine of `productivity-module`, MET. 1.759
machines; one import, `productivity-module-3` 0.04815/s at a makeup position;
three `CONSUMABLE` exports, avoidable surplus total 0.1602. TIGHTEN: `NO
IMPROVEMENT`. STRICT: `SAME PLAN`. SPARING: targets all met on 2.792 machines,
"import total: 0 units/s (...; difference -0.04815) | avoidable surplus total:
0.2917 units/s (...; difference +0.1315)". LAX imports a `[MAKEABLE]` material: not
clean. R6: SPARING's 0 is at most half of 0.04815, but E = 0.1315 > 0.04815:
REVIEW, not NG.

**Case 15 - a makeable target left unmade (NG `target_missed`).** Target: exactly
1/s of `sodium-alginate`: "placed recipes make 0/s. NOT MET (short) by 1/s ...
structure: MAKEABLE ONCE A LOOP IS FED". 0 machines. TIGHTEN: `NO IMPROVEMENT`.
STRICT and SPARING: targets all met on 5 machines, importing `water` 100/s
`[LOOP MAKEUP]` ("difference +9"). R2: a clean reference meets the target and the
missed target is not at a loop-makeup position: NG. The +9 does not matter here -
it only matters for a target labelled `LOOP MAKEUP POSITION` (case 5).

**Case 16 - a target nobody shows how to make (REVIEW `target_not_met`).** Target:
exactly 1/s of `xyhiphoe`, `LOOP MAKEUP POSITION`: "placed recipes make 0/s. NOT
MET (short) by 1/s". 0 machines. TIGHTEN: `NO IMPROVEMENT`. STRICT, SPARING and
LAX: all `SAME PLAN`. R2: no clean reference meets the target: REVIEW.

**Case 17 - avoidable imports with no proof they can be avoided (REVIEW
`import_trade`).** Target: exactly 1/s of `arsenic`, MET, 40.03 machines. Six
imports; five are `MAKEABLE ONCE A LOOP IS FED`. TIGHTEN: `NO IMPROVEMENT`. STRICT
and SPARING: "targets: T1 short | machines 0" - without those imports they give
the target up, so they are not clean. LAX meets the target but imports the same
materials: not clean. R5: no clean reference: REVIEW, not NG. The imports may be
what saves the target.

**Case 18 - the books kept at an enormous scale (REVIEW `scale_vs_import`).**
Target: one machine of `biomass-bhoddos-mk03`, MET. 170173.1 machines, no import,
five exports. TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING: `SAME PLAN`. LAX:
targets all met on 15.84 machines by importing `bhoddos-mk03` 0.3333/s
`[MAKEABLE]`: not clean, and the audited plan has 10741 times its machines. R7:
REVIEW. By section 2 the audited plan is the right one; whether anyone would build
it is the author's call.

**Case 19 - a surplus that a reference moves to an unavoidable position (REVIEW
`surplus_trade`).** Target: exactly 1/s of `bio-sample`, MET. 71.87 machines, no
import; one export, `alien-sample-02` 0.0881/s, labelled `CONSUMABLE ONCE A
SURPLUS LEAVES DOWNSTREAM`; avoidable surplus total 0.0881. TIGHTEN: `NO
IMPROVEMENT`. STRICT and SPARING: targets all met on 96.81 machines, "import
total: 0 units/s (the audited plan: 0 units/s; difference 0) | avoidable surplus
total: 0 units/s (the audited plan: 0.0881 units/s; difference -0.0881)",
exporting `zungror-mk03` 0.0881/s `[UNAVOIDABLE]`. LAX: `SAME PLAN`. R6b: clean,
not 1000x, D = 0, and 0 is at most half of 0.0881: REVIEW. The reference works the
surplus off into a material that has to leave anyway, on a third more machines;
the audited plan lets it out where it arises.

## 7. Verdict format

One JSON object per sheet; see [JUDGE.md](JUDGE.md).

Finding types, all of them: `not_converged`, `target_missed`, `paper_target`,
`improvable`, `improvable_with_raw`, `wasted_machines`, `outsourced`,
`makeup_excess` (NG); `target_vs_makeup`, `target_not_met`, `paper_target_trade`,
`improvable_at_scale`, `import_vs_scale`, `import_trade`, `makeup_vs_surplus`,
`surplus_trade`, `out_of_scale`, `scale_vs_import`, `other` (REVIEW).
