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
   waste. A surplus at an unavoidable-surplus position costs nothing: something
   has to leave there, and how much of which member of its group is a matter of
   the route, not a book to improve.
5. **Fewest machines** among the plans that are equal on 1-4.

**The exception: a plan nobody would build.** A plan can do everything above and
still be useless as a blueprint: thousands of machines to keep one by-product
from leaving the factory. Whether that is a good answer depends on the player.
One wants a factory to build and would rather let the by-product out; another
finds it valuable to learn what the clean factory would take. The sheet cannot
decide that. So when two plans for the same problem differ by orders of magnitude
in machines, **neither faults the other: both are REVIEW**. Section 4 says what
"orders of magnitude" is in numbers.

**The exception to the exception: the size is what not importing costs.** 16,000
machines to avoid buying one material is a different thing. If *every* plan that
brings in no more than this one is about that large, the recipes simply take that
many machines, and the only smaller plans are the ones that send the work to
another factory (2). Then the large plan is the answer to what was asked, and it
is **OK** - even where some players would rather import. The maintainer's ruling:
when only unrealistic plans are possible, the plan is not at fault for being one.
The LEAN reference plan (section 3) shows whether this is the case, and rule R7
says how to read it.

Things that follow and surprise people:

- **Smaller is not better.** A 0.25-machine plan that buys its intermediate loses to
  a 19-machine plan that makes it (case 2 below).
- **More machines is not better either.** Same targets, same books, fewer machines
  wins.
- **A plan with no surplus can be the worse plan.** Buying loop makeup to burn a
  by-product (case 13) breaks 2.3: the surplus should have been let out.
- **Working a leftover up is not automatically good.** A plan can draw raw input
  and run machines only to turn a by-product into another material that leaves
  the factory just the same (fuel oil put into cans made from raw plate, case
  24). That is one surplus replaced by another, and which of the two leftovers a
  player would rather have is not on the sheet: REVIEW, unless the work plainly
  pays (rule R8 says when).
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
  - A fluid is named with its temperature: `steam@500` is steam made at 500
    degrees, `steam@15..2000` is what a recipe that takes any steam from 15 to
    2000 degrees uses. They are one fluid, and `relabelled as` / `relabelled
    from` in a "made by" or "used by" line says so. A relabelling costs
    nothing, so the same shortage could be written under either name. The
    sheet books it where no plan could avoid it: a shortage at a name the
    recipes can only make once a loop is fed is booked at the loop-makeup name
    it is relabelled from, where there is one, and a surplus at the
    unavoidable-surplus name it is relabelled as. A name the recipes can make
    from raw inputs keeps its shortage. So the `structure:` label of the line
    is the one to judge by: "IMPORT steam@500 ... used by: relabelled as
    steam@15..2000 ... LOOP MAKEUP POSITION" is loop makeup, brought in for
    the recipes that take `steam@15..2000`.
  - `traces`: imbalances too small to count - under 1% of the material's own
    flow and also under 0.1% of the largest target (a loop that passes a
    material round makes its flow as large as it likes, so the share alone
    does not make an amount small), or numerical residue of the solver (under a millionth of the plan's largest flow, within the
    solver's tolerance, or on a material only idle recipes touch). **Never a
    finding**, whatever its label would be.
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
  - **TRIM** is the audited plan with machines switched off: no recipe runs on
    more machines than the audited plan gives it, the targets stay met, no import
    grows and no target material leaves in a larger amount. What else leaves the
    factory is free. Its headline is one of: `NOTHING TO SWITCH OFF`; `THE TARGETS
    ARE MET ON FEWER MACHINES`; `not computed` (the audited plan misses a target);
    `not available`. Under `FEWER MACHINES` come six lines, all of them about the
    machines that were switched off - the work the targets do not need:
    - `machines: A -> B (-P%); the audited plan runs xK the machines and D more`.
    - `raw inputs it saves`: the raw inputs that work drew, `in all N units/s`.
    - `surpluses of the audited plan it does without`: what that work let out -
      exports of the audited plan that are `gone` or smaller (a percentage) in
      the trim plan, each with a tag.
    - `surpluses it lets out instead`: what that work used up, and now leaves
      (`new`, or a percentage).
    - `pure outputs it gives up`: the products and by-products of that work.
    - `avoidable surplus total: X (the audited plan: Y; difference D)`. D is trim
      minus audited: a positive D is avoidable surplus the work was taking off.
      Two ratios follow when they exist: `raw input saved per unit of avoidable
      surplus added: R` (the raw input the work draws for each unit it takes off
      the avoidable surplus) and `pure output given up per unit of surplus done
      without: R` (how much of what the work makes is a product instead of
      another leftover).

    A trim plan on fewer machines is **not** a better plan by that alone. The
    approved factories all run machines the targets do not strictly need, to
    work a by-product up or recycle it away (cases 3 and 4). TRIM is evidence
    for rules R7 and R8 and for nothing else.
  - **LEAN** is the floor: the fewest machines that meet the targets on the
    audited plan's imports. Any placed recipe may run, on any number of machines;
    no intermediate is imported in a larger amount than in the audited plan; raw
    inputs and whatever leaves the factory are free (a target material may leave
    too, unless the audited plan itself brings that material in). Every plan that
    meets the targets without importing more than the audited plan is at least
    this large. Its headline is one of: `NO SMALLER PLAN` (the audited plan is
    itself at the floor); `A SMALLER PLAN ON THE SAME IMPORTS`; `not computed`
    (the audited plan misses a target); `not available`. Under `A SMALLER PLAN`
    come a `machines:` line like TRIM's (`A -> B (-P%); the audited plan runs xK
    the machines and D more`), the lean plan's avoidable surplus and raw input
    totals, and its busiest recipes.

    LEAN is not a plan to build and a lean plan on fewer machines is **not** a
    finding: it lets everything out that the audited plan works up, as TRIM
    does, and runs other recipes besides. An approved plan runs 180 times its
    lean plan (case 3). It is evidence for the excuse of rule R7 and for nothing
    else.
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
      When LEAN's headline is `A SMALLER PLAN ON THE SAME IMPORTS`, a second
      line follows: `next to LEAN (L machines): <who> is larger, xK the machines
      and D more` (or `the same size`) - the same comparison, between this
      reference and the lean plan.
    - `import total: X (the audited plan: Y; difference D; xK the audited total)
      | avoidable surplus total: ... (...; difference E; xK the audited total)`.
      The differences are reference minus audited: a negative D is import the
      reference saves, a positive E is surplus it adds. `xK the audited total` is
      the reference's total as a factor of the audited plan's (`x0.50` is half);
      it is left out where either total is 0. A difference prints as `0` only
      when the two totals are the same; a small one is printed and counts like
      any other. When the reference saves import and adds surplus, the line
      ends with `surplus added per unit of import saved: R` (R = E / -D).
    - its imported and exported intermediates, each with a tag.
  - A reference is **clean** when it is printed as `A DIFFERENT PLAN`, its targets
    line shows no target short / over / unfilled, and every one of its imported
    intermediates is tagged `[LOOP MAKEUP]` (or it imports none). "Supplied partly
    by importing the target material itself" on a targets line is not a missed
    target. STRICT and SPARING are clean whenever they meet the targets. LAX often
    is not.

## 4. Decision procedure

Go through R1-R9 in order and collect findings. The verdict is the worst finding:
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
  export is gone or cut by at least 20%, or the block has a `targets:` line. An
  export tagged `[UNAVOIDABLE]` without `TARGET MATERIAL` does not count,
  whatever its change: a surplus at an unavoidable-surplus position costs
  nothing (section 2), so letting less of it out proves no defect.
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
audited plan's (its line says `x0.50 the audited total` or less, or its import
total is 0), and sort it into one of three:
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
the audited plan's (its `import total` line says `difference 0` or a negative
difference) and an avoidable surplus total of at most half the audited plan's
(`x0.50 the audited total` or less, or 0): REVIEW `surplus_trade`. On paper the
reference is the better plan (it uses up what the recipes can use and buys
nothing for it), but it gets there by letting more out at `[UNAVOIDABLE]`
positions, usually on more machines, and the cases measured so far do not show
which of the two a player wants. Never NG. A reference that removes the surplus
by importing more (a positive difference, however small) is no finding: that is
the trade section 2 forbids.

**R7 - scale of the audited plan.** For each of STRICT, SPARING and LAX that is `A
DIFFERENT PLAN` meeting every target:
- the reference is clean and the audited plan is out of scale next to it:
  REVIEW `out_of_scale`.
- the reference is not clean and the audited plan is far out of scale next to it:
  REVIEW `scale_vs_import`.

*The excuse: the size is what not importing costs.* A reference that would give
one of these two findings gives none when both of these hold:

1. *The audited plan is at the floor.* LEAN's headline is `NO SMALLER PLAN`; or
   it is `A SMALLER PLAN ON THE SAME IMPORTS` and its `machines:` line does not
   show the audited plan out of scale next to the lean plan (K under 10, or D
   under 10).
2. *The floor is itself that far above the reference.* Under `NO SMALLER PLAN`
   this is the finding itself: the audited plan is the floor. Under `A SMALLER
   PLAN`, the reference's `next to LEAN` line says `LEAN is larger` by what the
   finding asks of the audited plan: out of scale (x10 and 10 more) for a clean
   reference, far out of scale (x300 and 300 more) for one that is not clean.

No plan that brings in no more than the audited one is smaller than LEAN. So
when 1 and 2 hold, the reference is small only because it brings more in - a
material the recipes can make, or more loop makeup - and the audited plan is as
small, within the factor this rubric lets pass everywhere, as its imports allow.
That is section 2's "what not importing costs": no finding from this reference.
Go on to the next reference; another one may still give a finding.

With LEAN `not computed` or `not available` there is no excuse. Where 1 fails,
the audited plan is far larger than its own imports require (it keeps a surplus
in, or uses up a product that could leave), and where 2 fails the difference
between it and the reference is partly that: the finding stands.

Then TRIM, when the targets are met and its headline is `THE TARGETS ARE MET ON
FEWER MACHINES`:
- its `machines:` line shows the audited plan far out of scale next to the trim
  plan: REVIEW `scale_vs_surplus`. The plan runs hundreds of times the machines
  its targets need, to keep something from leaving the factory. Only *far* out
  of scale counts here: the trim plan gets small by letting out what the audited
  plan works up, and an approved plan runs 36 times its trim plan (case 3).

One finding is enough: take the first that applies, in the order STRICT, SPARING,
LAX, TRIM. An excused reference does not apply.

**R8 - work the targets do not need** (TRIM). Only when the targets are met and R3
gave no NG. The finding needs all of 1-3 and neither excuse:

1. TRIM's headline is `THE TARGETS ARE MET ON FEWER MACHINES`, and its `machines:`
   line shows at least 5% fewer machines (-5.0% or beyond).
2. `raw inputs it saves` is not `(none)`.
3. Under `surpluses of the audited plan it does without`, some entry is `gone` or
   cut by at least 20%.

The excuses, both read off the `avoidable surplus total` line:

- *cheap*: the difference is positive, and the line says `raw input saved per
  unit of avoidable surplus added: R` with R at most 1. The work takes more off
  the avoidable surplus than the raw input it draws.
- *product*: the difference is positive, and the line says `pure output given up
  per unit of surplus done without: R` with R at least 0.2. A good part of what
  the work makes is a product, not another leftover.

1-3 hold and neither excuse does: REVIEW `rework_trade`. The audited plan draws
raw input and runs machines to turn something that leaves the factory into
something else that leaves it. Never NG: the smaller plan is not plainly the
better one (the player may want the leftover in its worked-up form), and a
difference of 0 or below only means the work does not even lower the total.
Work that draws no raw input - recycling a surplus away, as the approved scrap
factories do - never comes under this rule (condition 2).

**R9 - anything else.** If the sheet contradicts itself, or the plan does something
a builder would plainly call wrong that no rule above names: REVIEW `other`, and
say what. Never NG on your own authority, and do not use `other` for a recipe set
that merely looks strange.

## 5. What is not a defect

- Idle recipes; intermediates listed as "untouched".
- Any raw input, in any amount. Any pure output.
- An import at a `LOOP MAKEUP POSITION`, unless R3 or R5 says otherwise - also
  when it is the target material itself and running recipes use it.
- An export at an `UNAVOIDABLE-SURPLUS POSITION` - also one that TIGHTEN could
  lower, unless the material is a target material (R3).
- A `CONSUMABLE` export when TIGHTEN says `NO IMPROVEMENT` (at these targets it
  cannot be used up without raising something else), unless R6 says otherwise.
- A reference having fewer machines, when none of the rules above applies. A
  TRIM plan on fewer machines when neither R7 nor R8 applies: work that draws no
  raw input, work that pays, work that makes a product.
- Traces.
- A target on a raw input (input budget); a filled "up to" cap.
- A plan that ships nothing; fractional or tiny machine counts; a very large plan
  that no reference undercuts.
- A very large plan that a reference undercuts only by importing more, when the
  excuse of R7 holds. A LEAN plan on fewer machines, by itself.

## 6. Casebook

Thirty-one plans with their verdicts. Cases 1-4 are hand-built factories whose
plans the maintainer pins as regression baselines, and known regressions of them.
Cases 10 and 11 are other solvers' plans for two more of those factories, and
case 15 is a baseline spoiled on purpose. The rest are from the random sample
problems (cases 21, 23, 29, 30 and 31 are another solver's plans). All are decided by the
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
plan: 1 units/s; difference +73.17; x74.2 the audited total)". R4: a clean
reference that is not far out of scale: NG. The audited import total being 74 times smaller changes nothing:
position beats amount, and the clean reference is the proof that the recipes can
make the material.

**Case 3 - a pinned intermediate, approved (OK), and its regression (NG
`improvable`).** Target: at least 0.5/s of `copper-ore`, which placed recipes also
use. The approved plan's line reads "placed recipes make 0.5/s. MET | ... 0.5/s is
used inside the factory, 0/s leaves it"; 36 machines, down to research; nothing in
section C. TRIM: `THE TARGETS ARE MET ON FEWER MACHINES`, "machines: 36 -> 1
(-97.2%); the audited plan runs x36.0 the machines and 35 more", "raw inputs it
saves: (none)": one machine meets the target when the plate is let out and the
research given up. No finding - x36.0 is not far out of scale (R7), and the work
draws no raw input (R8). LEAN: "machines: 36 -> 0.2001 (-99.4%); the audited plan
runs x180.0 the machines and 35.8 more" (the miner alone, the ore let out): no
finding either, LEAN never gives one. OK. The regression runs only the miner: 0.2 machines, "0/s is used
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
materials (not clean). TRIM: "machines: 48.61 -> 22 (-54.7%); the audited plan
runs x2.21 the machines and 26.61 more", "raw inputs it saves: (none)",
"avoidable surplus total: 22 units/s (the audited plan: 10.17 units/s; difference
+11.83)": the recyclers alone fill the budget, and everything behind them works
their output up. Verdict OK: the label says some plan could use the exports up,
TIGHTEN says this one cannot without raising something else, and no clean
reference does without them (R6). The work TRIM switches off draws no raw input,
so R8 has nothing to say about it, and x2.21 is no matter of scale.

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
difference -0.6671; x0.05 the audited total) | avoidable surplus total: ...
difference 0; x1.00 the audited total)", importing `raw-fish` `[LOOP MAKEUP]`.
R5: clean, at most half the import total (x0.05), not out of scale, no surplus
added: leaner. NG. The bought target material is makeup like any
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
flow)". TIGHTEN: `NO IMPROVEMENT`. TRIM: `NOTHING TO SWITCH OFF`. The references
run "machines 10.23 (the audited plan: 10.25; the audited plan is larger, x1.00
the machines and 0.0141 more)". Nothing else. OK.

**Case 12 - out of scale (REVIEW `out_of_scale`).** Target: one machine of
`wooden-chest`. 267.1 machines: the plan imports `combat-shotgun` 0.6/s at a makeup
position, recycles it for wood and runs 167 machines of `submachine-gun` to absorb
the by-products. STRICT: targets all met, "machines 1.063 (the audited plan:
267.1; the audited plan is larger, x251.4 the machines and 266.1 more)", importing
`wood` 1.5/s `[LOOP MAKEUP]` ("difference +0.9; x2.50 the audited total").
SPARING: `SAME PLAN`. LAX: 19.65 machines, not clean. TRIM: "machines: 267.1 ->
1.813 (-99.3%); the audited plan runs x147.4 the machines and 265.3 more". R5
does not apply (x2.50 is not half). R7: STRICT is clean and the audited plan is
out of scale next to it. No excuse: LEAN says `A SMALLER PLAN ON THE SAME
IMPORTS`, "machines: 267.1 -> 1.813 (-99.3%); the audited plan runs x147.4 the
machines and 265.3 more" - on its own imports the plan could be 147 times
smaller, so its size is not what the makeup it saves costs. REVIEW. (Next to LAX
it is x13.6 and next to TRIM x147.4, neither far out of scale; one finding is
enough anyway.) Counted in units the audited plan buys less makeup;
whether 0.6 shotguns a second and 266 more machines beat 1.5 planks a second is
not for the sheet to say. Case 21 is the other side of this pair.

**Case 13 - makeup bought to burn a by-product (NG `makeup_excess`).** Target:
exactly 1/s of `ore-aluminium`, MET. 8.546 machines; four imports, all at makeup
positions (water, syngas, methanol, tailings); import total 11.46 units/s, no
surplus. TIGHTEN: `NO IMPROVEMENT`. STRICT: import total 11.38 ("difference
-0.07341; x0.99 the audited total"): not half. SPARING: targets all met,
"machines 4.138 (the audited plan: 8.546; the audited plan is larger, x2.07 the
machines and 4.409 more)", "import total: 0.1538 units/s (the audited plan: 11.46
units/s; difference -11.3; x0.013 the audited total) | avoidable surplus total:
0.3316 units/s (the audited plan: 0 units/s; difference +0.3316) | surplus added
per unit of import saved: 0.02934". R5: clean, at most half (x0.013), not out of
scale, R far under 10: leaner. NG. The audited plan buys 11.3 units/s of makeup so as not to let 0.33
units/s of biomass out.

**Case 14 - less makeup for somewhat more surplus (NG `makeup_excess`).** Target:
one machine of `productivity-module`, MET. 1.759 machines; one import,
`productivity-module-3` 0.04815/s at a makeup position; three `CONSUMABLE`
exports, avoidable surplus total 0.1602. TIGHTEN: `NO IMPROVEMENT`. STRICT: `SAME
PLAN`. SPARING: targets all met, "machines 2.792 (the audited plan: 1.759; this
plan is larger, x1.59 the machines and 1.032 more)", "import total: 0 units/s
(...; difference -0.04815) | avoidable surplus total: 0.2917 units/s (...;
difference +0.1315; x1.82 the audited total) | surplus added per unit of import
saved: 2.731". LAX imports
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
R3: material by its `targets:` line (the two seed exports are `[UNAVOIDABLE]`
and would not count on their own), and the tightened plan is smaller: NG
`improvable`.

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

**Case 18 - an enormous plan that is what not importing costs (OK).** Target: one
machine of `biomass-bhoddos-mk03`, MET. 170173.1 machines, no import, five
exports. TIGHTEN: `not available` (no finding). STRICT and SPARING: `SAME PLAN`.
LAX: targets all met, "machines 15.84 (the audited plan: 170173.1; the audited
plan is larger, x10741 the machines and 170157.3 more)", importing `bhoddos-mk03`
0.3333/s `[MAKEABLE]`. R7: LAX is not clean and the audited plan is far out of
scale next to it - but the excuse holds. LEAN: `A SMALLER PLAN ON THE SAME
IMPORTS`, "machines: 170173.1 -> 39944.2 (-76.5%); the audited plan runs x4.26
the machines and 130228.9 more": not out of scale next to the floor (1). LAX's
line "next to LEAN (39944.2 machines): LEAN is larger, x2521 the machines and
39928.4 more": the floor is itself far out of scale next to LAX (2). No finding.
(TRIM switches off a fifth of the machines, x1.25; R8 finds nothing, because that
work makes products: "pure output given up per unit of surplus done without:
17.06".) Nobody would build this - but no plan that makes the `bhoddos-mk03`
instead of buying it takes under 39944 machines, so the size belongs to the
recipes, not to the plan. Before the ruling of 2026-12-26 this was REVIEW
`scale_vs_import`.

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
units/s; difference -0.09; x0.31 the audited total) | avoidable surplus total:
1.8 units/s (the audited plan: 0 units/s; difference +1.8) | surplus added per
unit of import saved: 20". R5: clean, at most half (x0.31), not out of scale, but
20 is above 10: dear, and no other
reference qualifies: REVIEW. Saving 1/s of coolant by letting a quantum processor
a second out is not plainly the better plan.

**Case 21 - less makeup only at a scale nobody builds (REVIEW
`makeup_vs_scale`).** The problem of case 12, another solver's plan: 1.063
machines, importing `wood` 1.5/s at a makeup position. TIGHTEN: `NO IMPROVEMENT`.
STRICT: `SAME PLAN`. SPARING: targets all met, "machines 267.1 (the audited plan:
1.063; this plan is larger, x251.4 the machines and 266.1 more)", "import total:
0.6 units/s (the audited plan: 1.5 units/s; difference -0.9; x0.40 the audited
total)", importing `combat-shotgun` `[LOOP MAKEUP]`. LAX: 19.65 machines,
importing a `[MAKEABLE]` material: not clean. R5: SPARING is clean with at most
half the import total (x0.40), but it is out of scale: REVIEW, not NG. Each plan of this pair is REVIEW when it is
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

**Case 24 - a leftover canned in raw plate (REVIEW `rework_trade`).** Target: one
machine of `stripped-distillate-to-fuel-oil`, MET. 11.82 machines, no import; one
export, `fuel-oil-canister` 4.808/s at an `UNAVOIDABLE-SURPLUS POSITION`;
avoidable surplus total 0. TIGHTEN: `NO IMPROVEMENT`. TRIM: `THE TARGETS ARE MET
ON FEWER MACHINES`, "machines: 11.82 -> 5.089 (-56.9%); the audited plan runs
x2.32 the machines and 6.731 more", "raw inputs it saves: plastic-bar 9.615/s ->
0/s; steel-plate 4.808/s -> 0/s; ... | in all 14.43 units/s", "surpluses of the
audited plan it does without: fuel-oil-canister 4.808/s -> 0/s (gone)
[UNAVOIDABLE]", "surpluses it lets out instead: fuel-oil@10 0/s -> 62.5/s (new)
[UNAVOIDABLE]", "pure outputs it gives up: (none)", "avoidable surplus total: 0
units/s (the audited plan: 0 units/s; difference 0) | pure output given up per
unit of surplus done without: 0". STRICT and SPARING are that 5.089-machine plan
(clean, x2.32: no matter of scale); LAX: `SAME PLAN`. R8: 1 (-56.9%), 2 and 3
(gone) hold. Cheap: the difference is 0, not positive. Product: 0 is under 0.2.
REVIEW. The fuel oil has to leave either way; the plan draws 14.43 units/s of
plastic and steel and runs 6.7 machines to let it out in cans. Not NG: a player
may want it canned.

**Case 25 - a leftover worked up at twice its amount in raw input (REVIEW
`rework_trade`).** Target: one machine of `chemical-plant-mk03`, MET. 10461.7
machines, no import; four `CONSUMABLE` exports (`filtration-media` 4785.0/s,
`iron-oxide` 2400.0/s, ...); avoidable surplus total 8178.5 units/s. TIGHTEN: `NO
IMPROVEMENT`. STRICT and SPARING: `SAME PLAN`. LAX: 56.07 machines, importing
three `[MAKEABLE]` materials - not clean, and x186.6 is not far out of scale (R7:
no finding). TRIM: "machines: 10461.7 -> 7590.7 (-27.4%); the audited plan runs
x1.38 the machines and 2871.0 more", "raw inputs it saves: pure-sand 28800.0/s ->
90/s; glass 5810.0/s -> 68/s; ... | in all 39238.2 units/s", "surpluses of the
audited plan it does without: filtration-media 4785.0/s -> 0/s (gone)
[CONSUMABLE]", "surpluses it lets out instead: gravel 0/s -> 23925.0/s (new)
[CONSUMABLE]", "pure outputs it gives up: (none)", "avoidable surplus total:
27318.5 units/s (the audited plan: 8178.5 units/s; difference +19140.0) | raw
input saved per unit of avoidable surplus added: 2.05 | pure output given up per
unit of surplus done without: 0". R8: 1-3 hold. Cheap: the difference is
positive, but 2.05 is above 1. Product: 0. REVIEW. The work does shrink the
leftover (23925 gravel a second become 4785 filtration media), but it draws two
units of raw input for every unit it takes off, and what it makes leaves the
factory as well.

**Case 26 - the same kind of work, cheap (OK).** Target: one machine of
`engine-unit`, MET. 1.378 machines, no import; three `CONSUMABLE` exports
(`iron-gear-wheel` 0.0825/s, `processing-unit` 0.075/s, `storage-tank`
0.0075/s); avoidable surplus total 0.165. TIGHTEN: `NO IMPROVEMENT`. STRICT and
SPARING: `SAME PLAN`. LAX is larger and not clean. TRIM: "machines: 1.378 ->
1.085 (-21.2%); the audited plan runs x1.27 the machines and 0.2926 more", "raw
inputs it saves: ... | in all 0.03375 units/s", "surpluses of the audited plan it
does without: processing-unit 0.075/s -> 0.03749/s (-50.0%) [CONSUMABLE]; ...",
"avoidable surplus total: 0.2886 units/s (the audited plan: 0.165 units/s;
difference +0.1236) | raw input saved per unit of avoidable surplus added: 0.2732
| pure output given up per unit of surplus done without: 0". R8: 1-3 hold, and
the cheap excuse holds (the difference is positive and 0.2732 is at most 1): no
finding. OK. A little raw input drawn to use a surplus up is what placed recipes
are for.

**Case 27 - the work makes a product (OK).** Target: one machine of
`express-splitter`, MET. 74.52 machines, no import; four `CONSUMABLE` exports
(`heavy-oil` 57.05/s, `iron-gear-wheel` 16.88/s, ...); avoidable surplus total
31.67. TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING: `SAME PLAN`. LAX imports
the `[MAKEABLE]` `express-splitter` itself: not clean, x5.45. TRIM: "machines:
74.52 -> 55.01 (-26.2%); the audited plan runs x1.35 the machines and 19.51
more", "raw inputs it saves: ... | in all 18.83 units/s", "surpluses of the
audited plan it does without: heavy-oil@25 57.05/s -> 0/s (gone) [CONSUMABLE] |
in all 5.705 units/s", "pure outputs it gives up: light-oil@25 26.79/s ->
9.231/s; plastic-bar ...; artillery-turret 0.04688/s -> 0/s | in all 3.142
units/s", "avoidable surplus total: 48.81 units/s (the audited plan: 31.67
units/s; difference +17.14) | raw input saved per unit of avoidable surplus
added: 1.098 | pure output given up per unit of surplus done without: 0.5506".
R8: 1-3 hold. Cheap fails narrowly (1.098 is above 1). Product holds (the
difference is positive and 0.5506 is at least 0.2): no finding. OK. The work
turns coal, ice and gas that would otherwise leave into light oil, plastic and
turrets; the heavy oil is what that leaves over.

**Case 28 - thousands of machines to keep one by-product in (REVIEW
`scale_vs_surplus`).** Target: one machine of `biomass-used-dingrit-mk04`, MET.
6183.0 machines; nothing in section C. TIGHTEN: `NO IMPROVEMENT`. STRICT and
SPARING: targets all met, "machines 4404.5 (the audited plan: 6183.0; the audited
plan is larger, x1.40 the machines and 1778.5 more)", clean. LAX: `SAME PLAN`.
TRIM: "machines: 6183.0 -> 1 (-100.0%); the audited plan runs x6183 the machines
and 6182.0 more", "raw inputs it saves: ... | in all 623.3 units/s", "surpluses
of the audited plan it does without: (none)", "surpluses it lets out instead:
biomass 0/s -> 10/s (new) [CONSUMABLE]", "pure outputs it gives up: ... | in all
49.37 units/s", "avoidable surplus total: 10 units/s (the audited plan: 0
units/s; difference +10) | raw input saved per unit of avoidable surplus added:
62.33". R7: next to STRICT the plan is not out of scale; next to TRIM it is far
out of scale (x6183 and 6182.0 more): REVIEW. R8: condition 3 fails (the line
`surpluses of the audited plan it does without` says none): no finding. The books
are perfect, and every machine but the one asked for is there to use up the 10/s
of biomass that one gives off. Whether to build that or let the biomass out is
the player's call.

**Case 29 - a surplus that costs nothing, removed on six times the machines
(OK).** Target: one machine of `personal-roboport-mk2-equipment`, MET. 24.05
machines, no import; one export, `soil` 0.2346/s at an `UNAVOIDABLE-SURPLUS
POSITION`; avoidable surplus total 0. TIGHTEN: `CAN BE IMPROVED BY DRAWING MORE
RAW INPUT`: "export of soil [UNAVOIDABLE]: 0.2346/s -> 0/s (gone)", "machines:
24.05 -> 135.8 (x5.64 the machines and 111.7 more)", "raw inputs it draws more
of: copper-ore 0/s -> 89.17/s; ...". TRIM: `NOTHING TO SWITCH OFF`. STRICT and
SPARING: "machines 14.16 (the audited plan: 24.05; the audited plan is larger,
x1.70 the machines and 9.889 more)", clean, exporting "soil 0.8024/s
[UNAVOIDABLE]". LAX: 135.8 machines, nothing imported or exported. R3: the only
lowered line is an export tagged `[UNAVOIDABLE]`, and soil is not a target
material, so it does not count: not material, no finding. (Had it counted, x5.64
would not have been out of scale and the verdict NG `improvable_with_raw` - for
a plan that already lets out less soil than the strict plan does.) R7: x1.70 is
not out of scale. OK. Something has to leave at that position; how much is a
matter of route, and 89 ore a second through 112 more machines is not a better
one.

**Case 30 - the product used up on a thousand times the machines (REVIEW
`out_of_scale`).** Target: exactly 1/s of `charcoal-briquette`, "placed recipes
make 1/s. MET | ... 1/s is used inside the factory, 0/s leaves it". 3362.7
machines, 2400 of them `ulric-infusion-equipment`; one import, `limestone` 0.5/s
at a makeup position; no export. TIGHTEN: `NO IMPROVEMENT`. TRIM: `NOTHING TO
SWITCH OFF`. STRICT, SPARING and LAX are one plan: targets all met, "machines
2.733 (the audited plan: 3362.7; the audited plan is larger, x1230 the machines
and 3360.0 more)", "import total: 0.5 units/s (the audited plan: 0.5 units/s;
difference 0 ...)", exporting `charcoal-briquette 1/s [CONSUMABLE, TARGET
MATERIAL]`. R7: clean, out of scale. The excuse fails on 1: LEAN says `A SMALLER
PLAN ON THE SAME IMPORTS`, "machines: 3362.7 -> 2.734 (-99.9%); the audited plan
runs x1230 the machines and 3360.0 more". The references import nothing more;
they make the briquettes and let them leave, where the audited plan runs 3360
machines to use them up. REVIEW. (TRIM cannot show this: it never lets a target
material out in a larger amount. LEAN can.)

**Case 31 - at the floor, but the floor is not that far above the reference
(REVIEW `out_of_scale`).** Target: exactly 1/s of `filled-comb`, a loop-makeup
position, made and used inside. 426.9 machines, no import, one `CONSUMABLE`
export of 0.7931/s. STRICT: "T1 supplied partly by importing the target material
itself (1/s) | machines 30.23 (the audited plan: 426.9; the audited plan is
larger, x14.1 the machines and 396.7 more)", importing `filled-comb` 1/s `[LOOP
MAKEUP]`: clean, and the audited plan is out of scale next to it. LEAN: `A
SMALLER PLAN ON THE SAME IMPORTS`, "machines: 426.9 -> 280.3 (-34.3%); the
audited plan runs x1.52 the machines and 146.6 more": at the floor (1). STRICT's
line "next to LEAN (280.3 machines): LEAN is larger, x9.27 the machines and 250.1
more": under x10, so 2 fails. Of the x14.1 between the audited plan and STRICT,
x9.27 is what making the comb costs and x1.52 is the plan's own; neither alone
is out of scale, together they are. REVIEW.

## 7. Verdict format

One JSON object per sheet; see [JUDGE.md](JUDGE.md).

Finding types, all of them: `not_converged`, `target_missed`, `improvable`,
`improvable_with_raw`, `wasted_machines`, `outsourced`, `makeup_excess` (NG);
`target_not_met`, `improvable_at_scale`, `import_vs_scale`, `import_trade`,
`makeup_vs_surplus`, `makeup_vs_scale`, `surplus_trade`, `out_of_scale`,
`scale_vs_import`, `scale_vs_surplus`, `rework_trade`, `other` (REVIEW).
