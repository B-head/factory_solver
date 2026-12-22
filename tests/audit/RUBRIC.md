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
  the builder's own choice: nothing marks a material as "raw" except that the
  builder placed no recipe that makes it. Drawing it needs no justification, in any
  amount.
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
parts separately, and rebuilds everything from the machine counts alone. So:

- Target material that is brought in **and used by running recipes** is loop
  makeup like any other import at a loop-makeup position (rule R5 judges how much).
- Target material that the solver "brought in" while **no running recipe makes it
  or uses it** is nothing at all: the import exists only on the solver's own books.
  The sheet shows such a target as NOT MET and marks the line (rule R2).

## 2. What makes a plan good

A plan is good when it is **useful to the player who is going to build the
factory**. That is the whole standard. A plan that looks tidy on paper and is of no
use in the game is a bad plan; nobody's taste comes into it. In practice, in the
order things matter:

1. **The plan does what was asked.** The targets are met, by running recipes. A
   plan that does nothing about a target material - no running recipe makes it,
   none uses it - is useless to the player who asked for it, whatever the reason
   and whatever doing it would have taken.
2. **The plan does not send work to another factory.** Whatever a plan imports has
   to be made somewhere else, unless the player happens to have an endless supply
   of it - and nothing says so. Therefore:
   1. *Never import what the placed recipes can make.* The builder placed the
      recipes that make it; "could make it, outsourced it" is the defeat. It is
      about the position of the import, not its amount: importing a little of a
      finished material is worse than importing a lot of loop makeup.
   2. *Import loop makeup only as much as needed* - but do import it: a losing loop
      that is asked for is meant to RUN on its makeup.
   3. *Never buy more makeup to get rid of a surplus.*
3. **Raw inputs are there to be used.** The builder left them without a maker on
   purpose. If drawing more raw input removes an import or a surplus, the plan
   should have done it.
4. **A surplus is tolerated.** Factory games are forgiving about letting things
   out. What is not tolerated is a surplus the placed recipes could have used up
   *at no cost elsewhere* (no import grows, no other surplus grows): that is plain
   waste. An unavoidable surplus costs nothing.
5. **Fewest machines** among the plans that are equal on 1-4.

**The exception: a plan nobody would build.** A plan can do everything above and
still be useless as a blueprint: 16,000 machines to avoid buying one material.
Whether that is a good answer depends on the player. One wants a factory to build
and would rather import; another finds it valuable to learn what the clean factory
would take. The sheet cannot decide that. So when two plans for the same problem
differ by orders of magnitude in machines, **neither faults the other: both are
REVIEW**. Section 4 says what "orders of magnitude" is in numbers.

Things that follow and surprise people:

- **Smaller is not better.** A 0.25-machine plan that buys its intermediate loses to
  a 19-machine plan that makes it (case 2 below).
- **More machines is not better either.** Same targets, same books, fewer machines
  wins.
- **A plan with no surplus can be the worse plan.** Buying loop makeup to burn a
  by-product (case 13) breaks 2.3: the surplus should have been let out.
- A plan may ship nothing at all (some problems only pin a recipe in the middle of
  a loop). That alone is not a defect.
- Imports of different materials are compared by count in the solver's units (1
  item, 10 of a fluid, 100 kJ of heat = 1 unit), and only between plans that import
  at loop-makeup positions alone. The sheet prints these totals. The count is
  crude - a shotgun counts like a plank (cases 12 and 21) - which is one reason
  the lopsided comparisons end in REVIEW and not in a verdict.

## 3. Reading the sheet

- **A. TARGETS** - one line per target, already classified (recipe / PRODUCTION /
  INPUT BUDGET), with what the plan does and MET / NOT MET (short) / EXCEEDED /
  NOT FILLED. A production line says how much the placed recipes make and, apart,
  how much of the target material itself is brought in. A missed target that the
  plan does nothing about carries the words `NO RUNNING RECIPE MAKES OR USES THIS
  MATERIAL`. When placed recipes also use the target material, the line ends with
  its `structure:` label (the same labels as in section C).
- **B. SUMMARY** - machines, how many intermediates balance, and two totals in
  solver units: the **import total** (all imported intermediates) and the
  **avoidable surplus total** (exports outside the unavoidable-surplus positions).
- **C. BOOKS THAT DO NOT BALANCE** - every imported or exported intermediate, with
  amounts, who makes and uses it, and a `structure:` label:
  - Imports: `MAKEABLE FROM RAW INPUTS` and `MAKEABLE ONCE A LOOP IS FED` both mean
    **no plan is ever forced to import this** (an *avoidable import*).
    `LOOP MAKEUP POSITION` means importing here can be legitimate.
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
    MACHINES`. Under a `CAN BE IMPROVED` headline come: a `targets:` line if the
    tightened plan meets a target the audited plan misses; one line per import or
    export it lowers, with a tag (`[LOOP MAKEUP]`, `[MAKEABLE]`, `[MAKEABLE ONCE
    FED]` on imports; `[CONSUMABLE]`, `[UNAVOIDABLE]`, with `TARGET MATERIAL`
    added when it is a material a target asks for, on exports) and the change
    (`gone`, or a percentage); and a `machines:` line.
  - **STRICT** and **SPARING** never import an avoidable material. When one of
    them meets the targets it proves the placed recipes can do without such
    imports, and shows what that costs. They differ in what loop makeup is worth:
    STRICT buys makeup freely to use a surplus up; SPARING buys as little makeup as
    it can and lets the surplus out (the order of section 2). Where they differ,
    SPARING is the one closer to section 2.
  - **LAX** may import or dump anything at one flat price, so it cheats wherever
    cheating is cheap. It is useful to show that a target is reachable and as a
    scale comparison. **LAX being smaller is never by itself a reason to fault the
    audited plan.**
  - A reference printed as `SAME PLAN` is the audited plan again. It proves
    nothing - and it excuses nothing: the reference plans come from the same kind
    of solver and can make the same mistake (cases 5 and 16).
  - A reference printed as `A DIFFERENT PLAN` gives three things:
    - `machines N (the audited plan: M; <who> is larger, xK the machines and D
      more)` - which of the two plans is larger, by what factor and by how many
      machines. `the same size` when they print alike; `by D machines` when the
      smaller one runs nothing.
    - `import total: X (the audited plan: Y; difference D) | avoidable surplus
      total: ... (...; difference E)`. The differences are reference minus
      audited: a negative D is import the reference saves, a positive E is surplus
      it adds. When it saves import and adds surplus, the line ends with `surplus
      added per unit of import saved: R` (R = E / -D).
    - its imported and exported intermediates, each with a tag.
  - A reference is **clean** when it is printed as `A DIFFERENT PLAN`, its targets
    line shows no target short / over / unfilled, and every one of its imported
    intermediates is tagged `[LOOP MAKEUP]` (or it imports none). "Supplied partly
    by importing the target material itself" on a targets line is not a missed
    target. STRICT and SPARING are clean whenever they meet the targets. LAX often
    is not.

## 4. Decision procedure

Go through R1-R8 in order and collect findings. The verdict is the worst finding:
**NG** if any finding is NG, else **REVIEW** if any is REVIEW, else **OK**.

- NG: by section 2 the plan is of no use, or a plainly better one is on the sheet.
- REVIEW: section 2 does not decide - usually because the better plan on paper is
  one nobody would build, or the trade is a matter of balance.
- OK: nothing found. An OK plan can have imports, surpluses, idle recipes and an
  odd shape.

**Scale.** Wherever two machine counts are compared, the sheet prints which plan is
larger, `xK the machines and D more`. The larger plan is

- **out of scale** when K is at least 10 **and** D is at least 10;
- **far out of scale** when K is at least 300 **and** D is at least 300.

Both halves are needed: 0.1 machines against 80 is x800 but only 80 more, and an
80-machine factory is something a player builds. When the smaller plan runs
nothing the sheet prints only `by D machines` (or `D more`), and D alone decides.
The second, far larger test is used wherever the smaller plan gets small by
importing a material the recipes can make: making it is what the placed recipes
are for, and an approved plan does so on 76 times the machines (case 1).

"Any clean reference" means any of STRICT, SPARING, LAX that is clean; one is
enough.

**R1 - solver state.** The header says `solver state: finished` (or `given` for a
plan supplied as numbers). Anything else: NG `not_converged`.

**R2 - a target is not met** (NOT MET, EXCEEDED or NOT FILLED in section A).
- The line of a missed target says `NO RUNNING RECIPE MAKES OR USES THIS
  MATERIAL`: NG `target_missed`. Always. No reference plan is needed to prove it,
  and none excuses it - not three references printed as `SAME PLAN`, not a
  reference that needs more makeup than the missing amount, not one that is out
  of scale. (The classic form: nothing runs at all, because the solver "met" the
  target on its own books by importing the material and handing it straight out.)
- Else TIGHTEN meets a target the audited plan misses (its block has a `targets:`
  line), or any clean reference meets every target: NG `target_missed`.
- Else: REVIEW `target_not_met`. Nothing on the sheet shows how to meet it.

**R3 - TIGHTEN.**
- `CAN BE IMPROVED ...`: the improvement is *material* when some listed import or
  export is gone or cut by at least 20%, or the block has a `targets:` line.
  - not material: no finding.
  - material: read the block's `machines:` line. The proof is *too large* when the
    tightened plan is out of scale next to the audited one. One exception: when
    the improvement is about what the factory was asked to make - the block has a
    `targets:` line, or a line that is gone or cut by at least 20% is an import
    tagged `[MAKEABLE]` or `[MAKEABLE ONCE FED]`, or an export tagged `TARGET
    MATERIAL` - it is too large only when far out of scale.
    - too large: REVIEW `improvable_at_scale`.
    - else, headline `WITHOUT MAKING ANYTHING WORSE`: NG `improvable`.
    - else, headline `BY DRAWING MORE RAW INPUT`: NG `improvable_with_raw` (raw
      inputs are there to be used; the plan pays an import or a surplus it need
      not).
- `SAME BOOKS ON FEWER MACHINES` with at least 5% fewer machines:
  NG `wasted_machines`. Under 5%: no finding.
- `NO IMPROVEMENT` or not available: no finding.

**R4 - avoidable imports** (an IMPORT in section C labelled `MAKEABLE FROM RAW
INPUTS` or `MAKEABLE ONCE A LOOP IS FED`; traces do not count):
- some clean reference is not far out of scale next to the audited plan (it is
  smaller, the same size, or larger by less than x300 or by less than 300
  machines): NG `outsourced`.
- clean references exist, but every one is far out of scale: REVIEW
  `import_vs_scale`. Making the material takes a factory nobody would build.
- no clean reference: REVIEW `import_trade` (the import may be what saves a
  target).

**R5 - more loop makeup than needed.** Only when the targets are met, R3 gave no
NG, the audited plan has no avoidable import, and its `import total` (section B)
is above 0. Take every clean reference whose import total is at most half the
audited plan's, and sort it into one of three:
- *out of scale*: the reference is out of scale next to the audited plan.
- *dear*: not out of scale, but its line says `surplus added per unit of import
  saved: R` with R above 10.
- *leaner*: neither (R is 10 or less, or no R is printed because it adds no
  surplus).

Then:
- some reference is leaner: NG `makeup_excess`. The audited plan buys at least
  twice the makeup it needs. Letting surplus out instead is the right trade
  (section 2: 2.3 and 4), up to 10 units of surplus for each unit of makeup.
- else some reference is dear: REVIEW `makeup_vs_surplus`.
- else some reference is out of scale: REVIEW `makeup_vs_scale`.
- no such reference: no finding.

**R6 - an avoidable surplus that a clean reference does without.** Only when the
targets are met, R3 gave no NG, R5 found nothing, the audited plan has no
avoidable import, and its `avoidable surplus total` (section B) is above 0. A
clean reference that is not far out of scale, has an import total no larger than
the audited plan's (D <= 0) and an avoidable surplus total of at most half the
audited plan's: REVIEW `surplus_trade`. On paper the reference is the better plan
(it uses up what the recipes can use and buys nothing for it), but it gets there
by letting more out at `[UNAVOIDABLE]` positions, usually on more machines, and
the cases measured so far do not show which of the two a player wants. Never NG.
A reference that removes the surplus by importing more (D > 0) is no finding:
that is the trade section 2 forbids.

**R7 - scale of the audited plan.** For each of STRICT, SPARING and LAX that is `A
DIFFERENT PLAN` meeting every target:
- the reference is clean and the audited plan is out of scale next to it:
  REVIEW `out_of_scale`.
- the reference is not clean and the audited plan is far out of scale next to it:
  REVIEW `scale_vs_import`.

One finding is enough: take the first that applies, in the order STRICT, SPARING,
LAX.

**R8 - anything else.** If the sheet contradicts itself, or the plan does something
a builder would plainly call wrong that no rule above names: REVIEW `other`, and
say what. Never NG on your own authority, and do not use `other` for a recipe set
that merely looks strange.

## 5. What is not a defect

- Idle recipes; intermediates listed as "untouched".
- Any raw input, in any amount. Any pure output.
- An import at a `LOOP MAKEUP POSITION`, unless R3 or R5 says otherwise - also
  when it is the target material itself and running recipes use it.
- An export at an `UNAVOIDABLE-SURPLUS POSITION`, unless R3 says otherwise.
- A `CONSUMABLE` export when TIGHTEN says `NO IMPROVEMENT` (at these targets it
  cannot be used up without raising something else), unless R6 says otherwise.
- A reference having fewer machines, when none of the rules above applies.
- Traces.
- A target on a raw input (input budget); a filled "up to" cap.
- A plan that ships nothing; fractional or tiny machine counts; a very large plan
  that no reference undercuts.

## 6. Casebook

Twenty-three plans with their verdicts. Cases 1-4 are hand-built factories whose
plans the maintainer pins as regression baselines, and known regressions of them.
Case 15 is such a baseline spoiled on purpose. The rest are from the random sample
problems (cases 21 and 23 are another solver's plans). All are decided by the
rules above, and the numbers are the ones the sheets print.

**Case 1 - quality loop, approved (OK).** Target: up to 0.5/s of epic circuits.
19.1 machines, all seven recipes running. One import: normal `electronic-circuit`
74.17/s, `LOOP MAKEUP POSITION`. TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING:
`SAME PLAN`. LAX: a different plan, "machines 0.25 (the audited plan: 19.1; the
audited plan is larger, x76.4 the machines and 18.85 more)", importing epic copper
cable and epic iron plate, both `[MAKEABLE ONCE FED]`. Verdict OK: the loop loses
material and is fed at a makeup position. R7: LAX is not clean, and x76.4 with
18.85 more is not far out of scale: no finding.

**Case 2 - the same problem, the cheat (NG `outsourced`).** 0.25 machines, one
recipe running. Imports: `copper-cable [epic]` 0.75/s and `iron-plate [epic]`
0.25/s, both `MAKEABLE ONCE A LOOP IS FED`. STRICT and SPARING: a different plan,
targets all met, "machines 19.1 (the audited plan: 0.25; this plan is larger,
x76.4 the machines and 18.85 more)", "import total: 74.17 units/s (the audited
plan: 1 units/s; difference +73.17)". R4: a clean reference that is not far out of
scale: NG. The audited import total being 74 times smaller changes nothing:
position beats amount, and the clean reference is the proof that the recipes can
make the material.

**Case 3 - a pinned intermediate, approved (OK), and its regression (NG
`improvable`).** Target: at least 0.5/s of `copper-ore`, which placed recipes also
use. The approved plan's line reads "placed recipes make 0.5/s. MET | ... 0.5/s is
used inside the factory, 0/s leaves it"; 36 machines, down to research; nothing in
section C. OK. The regression runs only the miner: 0.2 machines, "0/s is used
inside the factory, 0.5/s leaves it", one `CONSUMABLE` export. TIGHTEN: `CAN BE
IMPROVED WITHOUT MAKING ANYTHING WORSE`, "export of copper-ore [CONSUMABLE, TARGET
MATERIAL]: 0.5/s -> 0/s (gone)", "machines: 0.2 -> 36 (x180.0 the machines and
35.8 more)". R3: material (gone). The tightened plan is out of scale (x180.0 and
35.8 more), but the line that is gone is tagged `TARGET MATERIAL`, so only far out
of scale would be too large, and it is not: NG. A target on an intermediate does
not make it a product.

**Case 4 - a recycling factory, approved (OK).** An input budget of 55/s of scrap.
Seven exports (`iron-plate` 4.16/s, `ice` 2.575/s, ...), all `CONSUMABLE`;
avoidable surplus total 10.17 units/s. TIGHTEN: `NO IMPROVEMENT`. STRICT and
SPARING: `SAME PLAN`. LAX: a different plan that imports three `[MAKEABLE]`
materials (not clean). Verdict OK: the label says some plan could use the exports
up, TIGHTEN says this one cannot without raising something else, and no clean
reference does without them (R6).

**Case 5 - nothing runs (NG `target_missed`).** Target: exactly 1/s of
`biter-egg`: "placed recipes make 0/s. NOT MET (short) by 1/s | NO RUNNING RECIPE
MAKES OR USES THIS MATERIAL (the plan does nothing about this target) | ...
structure: LOOP MAKEUP POSITION". 0 machines. TIGHTEN: `NO IMPROVEMENT`. STRICT:
targets all met, "machines 150.0 (the audited plan: 0; this plan is larger, by
150.0 machines)", importing `productivity-module-3` 3/s `[LOOP MAKEUP]`. SPARING
and LAX: `SAME PLAN`. R2: the marker is there: NG. That STRICT needs 150 machines
and three modules per egg does not soften it, and neither do the two references
that do nothing as well: a plan that does nothing about its target is of no use.

**Case 6 - the target is the makeup (OK).** Target: exactly 1/s of
`carbonic-asteroid-chunk`: "placed recipes make 0.6/s, and 0.4/s of this same
material is brought in ... MET | placed recipes also use this material: 1/s is
used inside the factory, 0/s leaves it | structure: LOOP MAKEUP POSITION". 3.5
machines. The reprocessing loop runs, TIGHTEN finds no improvement, all three
references are `SAME PLAN`. No rule fires: this is the losing loop running on its
makeup, and the makeup happens to be the target material.

**Case 7 - the target bought instead of made (NG `makeup_excess`).** Target:
exactly 1/s of `nutrients`: "placed recipes make 0.2978/s, and 0.7022/s ... is
brought in ... MET", `LOOP MAKEUP POSITION`; the 1/s is used inside the factory.
Import total 0.7022 units/s. STRICT and SPARING: targets all met, "machines 0.2227
(the audited plan: 0.129; this plan is larger, x1.73 the machines and 0.09363
more)", "import total: 0.03511 units/s (the audited plan: 0.7022 units/s;
difference -0.6671) | avoidable surplus total: ... difference 0", importing
`raw-fish` `[LOOP MAKEUP]`. R5: clean, at most half the import total, not out of
scale, no surplus added: leaner. NG. The bought target material is makeup like any
other, and the plan buys twenty times what the loop needs.

**Case 8 - an avoidable import at equal size (NG `outsourced`).** Target: one
machine of `fish-breeding`. The plan imports `raw-fish` 1.179/s, labelled
`MAKEABLE FROM RAW INPUTS`. STRICT meets the target on "machines 5.848 (the
audited plan: 5.848; the same size)" by importing `biter-egg` at a makeup position
instead; SPARING imports nothing and lets 2.358/s of landfill out on 7.42
machines. Either is a clean reference that is not far out of scale. R4: NG. No
saving in machines is needed for this finding.

**Case 9 - a makeup import that raw inputs replace (NG `improvable_with_raw`).**
Target: one machine of `heat-pipe`. 51.75 machines; one import,
`metallic-asteroid-chunk` 2.884/s at a makeup position. TIGHTEN: `CAN BE IMPROVED
BY DRAWING MORE RAW INPUT`: "import of metallic-asteroid-chunk [LOOP MAKEUP]:
2.884/s -> 0/s (gone)", "machines: 51.75 -> 26.79 (x0.52)", drawing more
`heat-interface`, a raw input. R3: material (gone), and the tightened plan is the
smaller one: NG.

**Case 10 - a small surplus that need not exist (NG `improvable`).** A thruster
platform; `ice` 0.1036/s leaves (not a trace). TIGHTEN: `WITHOUT MAKING ANYTHING
WORSE`: "export of ice [CONSUMABLE]: 0.1036/s -> 0/s (gone)", "import of
oxide-asteroid-chunk [LOOP MAKEUP]: 0.7665/s -> 0.752/s (-1.9%)", "machines: 20.4
-> 20.36 (x1.00)". The export is gone, so the improvement is material: NG. (The
-1.9% alone would not be.) A surplus is tolerated, but not one that costs nothing
to avoid.

**Case 11 - traces only (OK).** Section C lists two `UNAVOIDABLE-SURPLUS` seed
exports and ends with "traces ...: export of yumako 0.00235/s (0.3% of its
flow)". TIGHTEN: `NO IMPROVEMENT`. The references run "machines 10.23 (the audited
plan: 10.25; the audited plan is larger, x1.00 the machines and 0.0141 more)".
Nothing else. OK.

**Case 12 - out of scale (REVIEW `out_of_scale`).** Target: one machine of
`wooden-chest`. 267.1 machines: the plan imports `combat-shotgun` 0.6/s at a makeup
position, recycles it for wood and runs 167 machines of `submachine-gun` to absorb
the by-products. STRICT: targets all met, "machines 1.063 (the audited plan:
267.1; the audited plan is larger, x251.4 the machines and 266.1 more)", importing
`wood` 1.5/s `[LOOP MAKEUP]` ("difference +0.9"). SPARING: `SAME PLAN`. LAX: 19.65
machines, not clean. R5 does not apply (1.5 is not half of 0.6). R7: STRICT is
clean and the audited plan is out of scale next to it: REVIEW. (Next to LAX it is
x13.6, not far out of scale.) Counted in units the audited plan buys less makeup;
whether 0.6 shotguns a second and 266 more machines beat 1.5 planks a second is
not for the sheet to say. Case 21 is the other side of this pair.

**Case 13 - makeup bought to burn a by-product (NG `makeup_excess`).** Target:
exactly 1/s of `ore-aluminium`, MET. 8.546 machines; four imports, all at makeup
positions (water, syngas, methanol, tailings); import total 11.46 units/s, no
surplus. TIGHTEN: `BY DRAWING MORE RAW INPUT`, but its only change is "import of
tailings@10..100 [LOOP MAKEUP]: 1.667/s -> 1.602/s (-3.9%)": not material, no
finding. STRICT: import total 11.38 (difference -0.07341): not half. SPARING:
targets all met, "machines 4.138 (the audited plan: 8.546; the audited plan is
larger, x2.07 the machines and 4.409 more)", "import total: 0.1538 units/s (the
audited plan: 11.46 units/s; difference -11.3) | avoidable surplus total: 0.3316
units/s (the audited plan: 0 units/s; difference +0.3316) | surplus added per unit
of import saved: 0.02934". R5: clean, at most half, not out of scale, R far under
10: leaner. NG. The audited plan buys 11.3 units/s of makeup so as not to let 0.33
units/s of biomass out.

**Case 14 - less makeup for somewhat more surplus (NG `makeup_excess`).** Target:
one machine of `productivity-module`, MET. 1.759 machines; one import,
`productivity-module-3` 0.04815/s at a makeup position; three `CONSUMABLE`
exports, avoidable surplus total 0.1602. TIGHTEN: `NO IMPROVEMENT`. STRICT: `SAME
PLAN`. SPARING: targets all met, "machines 2.792 (the audited plan: 1.759; this
plan is larger, x1.59 the machines and 1.032 more)", "import total: 0 units/s
(...; difference -0.04815) | avoidable surplus total: 0.2917 units/s (...;
difference +0.1315) | surplus added per unit of import saved: 2.731". LAX imports
a `[MAKEABLE]` material: not clean. R5: SPARING's 0 is at most half of 0.04815, it
is not out of scale, and 2.731 is not above 10: leaner. NG. More surplus than the
makeup saved is still the right trade: the surplus is tolerated, the module has
to be made in another factory.

**Case 15 - a cap overshot (NG `target_missed`, `improvable`).** Target: up to
0.5/s of `advanced-circuit` (a cap the plan should fill): "placed recipes make
1/s. EXCEEDED". 20.24 machines. TIGHTEN: `CAN BE IMPROVED WITHOUT MAKING ANYTHING
WORSE`, "targets: all met (the audited plan misses a target this one meets)", two
seed exports -50.0%, "machines: 20.24 -> 10.12 (x0.50)". R2: no marker (the
recipes do make the material), but TIGHTEN meets the target: NG `target_missed`.
R3: material, and the tightened plan is smaller: NG `improvable`.

**Case 16 - nothing runs and no reference shows a way (NG `target_missed`).**
Target: exactly 1/s of `xyhiphoe`: "placed recipes make 0/s. NOT MET (short) by
1/s | NO RUNNING RECIPE MAKES OR USES THIS MATERIAL ... structure: LOOP MAKEUP
POSITION". 0 machines. TIGHTEN: `NO IMPROVEMENT`. STRICT, SPARING and LAX: all
`SAME PLAN`. R2: the marker is there: NG. The references prove nothing here: they
"meet" the target the same way, on their own books.

**Case 17 - avoidable imports with no proof they can be avoided (REVIEW
`import_trade`).** Target: exactly 1/s of `arsenic`, MET, 40.03 machines. Six
imports; five are `MAKEABLE ONCE A LOOP IS FED`. TIGHTEN: `NO IMPROVEMENT`. STRICT
and SPARING: "targets: T1 short | machines 0" - without those imports they give
the target up, so they are not clean. LAX meets the target but imports the same
materials: not clean. R4: no clean reference: REVIEW, not NG. The imports may be
what saves the target.

**Case 18 - the books kept at an enormous scale (REVIEW `scale_vs_import`).**
Target: one machine of `biomass-bhoddos-mk03`, MET. 170173.1 machines, no import,
five exports. TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING: `SAME PLAN`. LAX:
targets all met, "machines 15.84 (the audited plan: 170173.1; the audited plan is
larger, x10741 the machines and 170157.3 more)", importing `bhoddos-mk03`
0.3333/s `[MAKEABLE]`. R7: LAX is not clean and the audited plan is far out of
scale next to it: REVIEW. The plan imports nothing it could make, and nobody
would build it; which of the two a player wants is the player's call.

**Case 19 - a surplus that a reference moves to an unavoidable position (REVIEW
`surplus_trade`).** Target: exactly 1/s of `bio-sample`, MET. 71.87 machines, no
import; one export, `alien-sample-02` 0.0881/s, labelled `CONSUMABLE ONCE A
SURPLUS LEAVES DOWNSTREAM`; avoidable surplus total 0.0881. TIGHTEN: `NO
IMPROVEMENT`. STRICT and SPARING: targets all met, "machines 96.81 (the audited
plan: 71.87; this plan is larger, x1.35 the machines and 24.94 more)", "import
total: 0 units/s (the audited plan: 0 units/s; difference 0) | avoidable surplus
total: 0 units/s (the audited plan: 0.0881 units/s; difference -0.0881)",
exporting `zungror-mk03` 0.0881/s `[UNAVOIDABLE]`. LAX: `SAME PLAN`. R6: clean,
not far out of scale, D = 0, and 0 is at most half of 0.0881: REVIEW. The
reference works the surplus off into a material that has to leave anyway, on a
third more machines; the audited plan lets it out where it arises.

**Case 20 - less makeup at a steep price in surplus (REVIEW
`makeup_vs_surplus`).** Target: exactly 1/s of `quantum-processor`, MET, at a
makeup position and used inside. 0.1 machines; two imports at makeup positions
(`fluoroketone-cold` 1/s, `railgun-turret` 0.03/s); import total 0.13 units/s, no
surplus. TIGHTEN: `NO IMPROVEMENT`. STRICT and LAX: `SAME PLAN`. SPARING: targets
all met, "machines 0.2167 (the audited plan: 0.1; this plan is larger, x2.17 the
machines and 0.1167 more)", "import total: 0.04 units/s (the audited plan: 0.13
units/s; difference -0.09) | avoidable surplus total: 1.8 units/s (the audited
plan: 0 units/s; difference +1.8) | surplus added per unit of import saved: 20".
R5: clean, at most half, not out of scale, but 20 is above 10: dear, and no other
reference qualifies: REVIEW. Saving 1/s of coolant by letting a quantum processor
a second out is not plainly the better plan.

**Case 21 - less makeup only at a scale nobody builds (REVIEW
`makeup_vs_scale`).** The problem of case 12, another solver's plan: 1.063
machines, importing `wood` 1.5/s at a makeup position. TIGHTEN: `NO IMPROVEMENT`.
STRICT: `SAME PLAN`. SPARING: targets all met, "machines 267.1 (the audited plan:
1.063; this plan is larger, x251.4 the machines and 266.1 more)", "import total:
0.6 units/s (the audited plan: 1.5 units/s; difference -0.9)", importing
`combat-shotgun` `[LOOP MAKEUP]`. LAX: 19.65 machines, importing a `[MAKEABLE]`
material: not clean. R5: SPARING is clean with at most half the import total, but
it is out of scale: REVIEW, not NG. Each plan of this pair is REVIEW when it is
the audited one.

**Case 22 - making the import takes a factory nobody would build (REVIEW
`import_vs_scale`).** Target: exactly 1/s of `iron-oxide`, MET. 26.3 machines.
Imports: `ash` 199.9/s and `creosote` 0.0372/s, both `MAKEABLE FROM RAW INPUTS`.
TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING: targets all met, "machines 16766.4
(the audited plan: 26.3; this plan is larger, x637.6 the machines and 16740.1
more)", no import, avoidable surplus total 4499.0 units/s. LAX: `SAME PLAN`. R4:
clean references exist and every one is far out of scale: REVIEW, not NG. (The
same recipe set asked for 1/s of `ash` gives a plan of 0.1315 machines that buys
the ash, against 83.83 machines: x637.6 again, but only 83.7 more - not far out
of scale, so that plan is NG `outsourced`. Eighty machines get built.)

**Case 23 - a proof that is too large (REVIEW `improvable_at_scale`).** Target:
exactly 1/s of `fawogae`: "placed recipes make 0/s, and 1/s of this same material
is brought in ... MET | ... 1/s is used inside the factory", `LOOP MAKEUP
POSITION`. 18.99 machines. TIGHTEN: `CAN BE IMPROVED BY DRAWING MORE RAW INPUT`:
"import of fawogae [LOOP MAKEUP]: 1/s -> 0.7492/s (-25.1%)", "machines: 18.99 ->
330.8 (x17.4 the machines and 311.8 more)". R3: material (-25.1%); the lowered
line is loop makeup, not a makeable import or a target export, so out of scale is
already too large, and x17.4 with 311.8 more is out of scale: REVIEW. R5: no
reference has half the import total: no finding. (R2 does not apply: the target is
met, and running recipes use the material.)

## 7. Verdict format

One JSON object per sheet; see [JUDGE.md](JUDGE.md).

Finding types, all of them: `not_converged`, `target_missed`, `improvable`,
`improvable_with_raw`, `wasted_machines`, `outsourced`, `makeup_excess` (NG);
`target_not_met`, `improvable_at_scale`, `import_vs_scale`, `import_trade`,
`makeup_vs_surplus`, `makeup_vs_scale`, `surplus_trade`, `out_of_scale`,
`scale_vs_import`, `other` (REVIEW).
