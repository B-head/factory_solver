# Plan audit rubric

How to decide whether a factory plan is a valid one. Written for a reviewer who has
never played a factory game and has only this file and one audit sheet at a time
(`tests/audit/make_sheets.lua` writes the sheets). The reviewer can be a person or a
language model; the task format for a model is in [JUDGE.md](JUDGE.md).

Every number quoted here is also a constant in [triage.lua](triage.lua), the
mechanical reading of the same rules, or in [audit_lib.lua](audit_lib.lua) (the
declared rates, the classes of section H). Change them together.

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
factory**. Two players can want different plans from the same recipes: one would
rather buy a material than run four thousand machines to make it, another wants
every by-product used up whatever it takes. The mod lets the player say so, with
two **markers** per material (the "Allowances" of a solution):

- *Allowed surplus*: this material may be left over.
- *Allowed purchases*: this material may be bought.

So the audit does not guess which of two reasonable plans a player wants. It asks
three questions:

1. **Is the plan broken?** Wrong whatever the player wants.
2. **Does it follow the declared order,** given the markers that are set?
3. **Can a player who wants another plan get it** by setting markers?

**The declared order** is what the solver promises to do with a material nobody
marked, most important first:

1. **The targets are met, by running recipes.** A plan that does nothing about a
   target material - no running recipe makes it, none uses it - is useless to the
   player who asked for it, whatever the reason and whatever doing it would have
   taken.
2. **Nothing unmarked is bought beyond what the targets need.** Whatever a plan
   buys has to be made somewhere else. Therefore:
   1. *Never buy what the placed recipes can make.* The builder placed the recipes
      that make it. It is about the position of the import, not its amount:
      importing a little of a finished material is worse than importing a lot of
      loop makeup.
   2. *Buy loop makeup only as much as needed* - but do buy it: a losing loop that
      is asked for is meant to RUN on its makeup.
   3. *Never buy more makeup to get rid of a surplus.*

   Raw inputs are not purchases in this sense. The builder left them without a
   maker on purpose; if drawing more raw input removes an import or a surplus, the
   plan should have done it.
3. **Nothing unmarked is left over.** A surplus the placed recipes could have used
   up *with nothing else made worse* (no import grows, no other surplus grows) is
   a defect, on however many machines using it up takes. A surplus at an
   unavoidable-surplus position costs nothing: something has to leave there, and
   how much of which member of its group is a matter of the route, not a book to
   improve.

   *Moving a surplus is not using it up.* A plan can get rid of an avoidable
   surplus by working it over into another leftover, often a larger one at an
   unavoidable-surplus position. That is a different plan, not a better one,
   and the order does not ask for it (the maintainer's decision of 2026-12-27:
   the plan that lets the surplus out where it arises is the one to show). The
   order asks for what can be proved: this surplus lowered and no other book
   raised.
4. **Fewest machines** among the plans that are equal on 1-3.

A step always wins over the steps below it. The order is declared with two rates,
so that it can be checked in numbers: **one unit bought is worth 64 units of
avoidable surplus, and one unit of avoidable surplus is worth 65,536 machines**
(in effect: any number of machines). The sheet does this sum itself and prints
the result (section 3). A material the recipes can make has no rate: it is not
bought when a plan on the sheet shows the targets met without buying one.

**A marker takes one material out of step 2 or step 3.** What is marked is then
weighed against machines only, and is not judged. The sample problems set no
markers, so on an audit sheet every purchase and every surplus is unmarked.

**The number of machines is never a defect by itself.** A plan can take ten
thousand machines where a handful would meet the target by buying one material
or by letting one by-product out. Under the order that plan is right, and it is
the plan to show first: with it on the screen the player sees what the small
plan gives up, and one marker gets the small plan. (The maintainer's ruling of
2026-12-27, in translation: "if the front end lets me name what may be left
over, I would rather have the plan with no surplus on ten times the machines.")
That is why question 3 exists: **the large plan is only acceptable if the marker
really works.** Where the sheet shows a smaller plan and the markers that ask
for it do not lead there, not even with everything marked that the smaller plan
lets out or buys, the plan is in order but the player is stuck with it: REVIEW.

Things that follow and surprise people:

- **Smaller is not better.** A 0.25-machine plan that buys its intermediate loses to
  a 19-machine plan that makes it (case 2 below).
- **More machines is not better either.** Same targets, same books, fewer machines
  wins.
- **A plan with no surplus can be the worse plan.** Buying loop makeup to burn a
  by-product (case 12) breaks 2.3: the surplus should have been let out.
- **A plan tens of thousands of times the size can be the right one** (cases 17
  and 19), and the small plan next to it the wrong one.
- A plan may ship nothing at all (some problems only pin a recipe in the middle of
  a loop). That alone is not a defect.
- Purchases of different materials are compared by count in the solver's units (1
  item, 10 of a fluid, 100 kJ of heat = 1 unit), and only between plans that buy
  at loop-makeup positions alone. The sheet prints these totals. The count is
  crude - a shotgun counts like a plank - but it is the count the solver itself
  minimises, so it is the one the order is declared in.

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
  - **TRIM** and **LEAN** are two smaller plans made from the audited one. TRIM
    is the audited plan with machines switched off: no recipe runs on more
    machines than the audited plan gives it, the targets stay met, no import
    grows; what leaves the factory is free. LEAN is the fewest machines that
    meet the targets on the audited plan's imports, with any placed recipe
    running; what leaves the factory is free. Their headlines say whether such
    a plan exists (`THE TARGETS ARE MET ON FEWER MACHINES`, `A SMALLER PLAN ON
    THE SAME IMPORTS`) or not (`NOTHING TO SWITCH OFF`, `NO SMALLER PLAN`, `not
    computed`, `not available`), and the lines under them say what the smaller
    plan lets out and gives up.

    **A TRIM or LEAN plan on fewer machines is never a finding.** Both get small
    by letting out what the audited plan uses up, and the order puts that below
    any number of machines. They are there as *other plans a player might
    want*: section H takes the smallest of them and asks whether markers lead
    to it.
  - **STRICT** and **SPARING** never import an avoidable material. When one of
    them meets the targets it proves the placed recipes can do without such
    imports, and shows what that costs. They differ in what loop makeup is worth:
    STRICT buys makeup freely to use a surplus up; SPARING buys as little makeup as
    it can and lets the surplus out (the order of section 2). Where they differ,
    SPARING is the one closer to section 2.
  - **LAX** may import or dump anything at one flat price, so it cheats wherever
    cheating is cheap. It shows that a target is reachable, and it is one more
    plan a player might want (section H). **LAX being smaller is never by itself
    a reason to fault the audited plan.**
  - A reference printed as `SAME PLAN` is the audited plan again. It proves
    nothing - and it excuses nothing: the reference plans come from the same kind
    of solver and can make the same mistake (cases 5 and 15).
  - A reference printed as `A DIFFERENT PLAN` gives:
    - a `targets:` line and `machines N (the audited plan: M; <who> is larger, xK
      the machines and D more)`. The machines are context: no rule weighs them.
    - `import total: X (the audited plan: Y; difference D; xK the audited total)
      | avoidable surplus total: ... (...; difference E; xK the audited total)`.
      The differences are reference minus audited: a negative D is import the
      reference saves, a positive E is surplus it adds. `xK the audited total` is
      the reference's total as a factor of the audited plan's (`x0.80` is four
      fifths); it is left out where either total is 0. A difference prints as
      `0` only when the two totals are the same.
    - when the reference saves import: `by the declared rates (1 unit bought = 64
      units of avoidable surplus, 1 unit of avoidable surplus = 65536 machines),
      buying less this way is: WORTH IT` or `NOT WORTH IT`. This is the sum of
      section 2 done for you: the import saved, against the surplus and the
      machines the reference adds. Rule R5 reads it, on clean references only.
    - its imported and exported intermediates, each with a tag.
    - Other lines (`next to LEAN`, `every surplus, the unavoidable-surplus
      positions included`, `surplus added per unit of import saved`, and the
      ratios under TRIM) are context. No rule reads them.
  - A reference is **clean** when it is printed as `A DIFFERENT PLAN`, its targets
    line shows no target short / over / unfilled, and every one of its imported
    intermediates is tagged `[LOOP MAKEUP]` (or it imports none). "Supplied partly
    by importing the target material itself" on a targets line is not a missed
    target. STRICT and SPARING are clean whenever they meet the targets. LAX often
    is not.
- **H. STEERING WITH MARKERS** - the answer to question 3, measured. The sheet
  takes the plans of section G that meet the targets on at least 5% fewer
  machines than the audited plan (TRIM, LEAN, STRICT, SPARING, LAX; under 5%
  the rounding up of fractional machines hides the difference, and nobody
  steers for it), picks the smallest that has
  something to mark, reads off its books which materials a player would have to
  mark to ask for it (what it lets out in a larger amount than the audited
  plan: "may be left over"; what it buys in a larger amount: "may be bought"),
  sets those markers, and runs the audited plan's own solver again. It prints:
  - `smallest other plan: <NAME>, N machines (audited: M)`;
  - `markers that ask for it, read off its books: may be left over: ...; may be
    bought: ...`;
  - `the <solver> solver with these markers: N machines -> <WORD>`, where the
    word is `ARRIVES` (at least nine tenths of the way down to the other plan,
    or past it), `STOPS SHORT` (smaller than before, but less than that),
    `UNCHANGED` (within 1% of the audited plan's machines) or `LARGER` (more
    than 1% above them); or `NO PLAN (solver state: ...)` when the solver with
    the markers gives no finished plan that meets the targets;
  - under `LARGER`, one more line: `of what is NOT marked: left over X instead of
    Y, bought X instead of Y -> LESS of it (the markers were used to clear it)`
    or `-> NOT LESS of either`. A solver that is allowed to let one material
    out may use that to clear another surplus or purchase, on more machines:
    that is the order at work, and the line says whether it happened;
  - when that first try is `STOPS SHORT`, `UNCHANGED` or `LARGER ... NOT LESS`,
    and the other plan lets out or buys anything the first try did not mark:
    `SECOND TRY, with all that the <NAME> plan lets out or buys marked: added,
    may be left over: ...; may be bought: ...`, and `the <solver> solver with all
    of these markers: N machines -> <WORD>`, the same words. What both plans let
    out is not marked in the first try, and the solver may spend its new freedom
    on clearing it; the second try takes that way out. No second try is printed
    when there is nothing further to mark;
  - `other smaller plans, with their own markers: ...` - the same measurement for
    the other smaller plans. Context only.

  In place of all this the section can say `no other plan of section G runs
  at least 5% fewer machines: nothing to steer toward`, `a smaller plan exists,
  but it differs in no book a marker could name: nothing to mark`, or `not
  measured (...)` (the audited plan is not the finished, target-meeting plan of a solver
  that reads the markers: another solver's plan, a plan given as numbers, a
  spoiled plan).

## 4. Decision procedure

Go through R1-R7 in order and collect findings. The verdict is the worst finding:
**NG** if any finding is NG, else **REVIEW** if any is REVIEW, else **OK**.

- NG: the plan is broken (question 1) or off the declared order (question 2),
  and a plan on the sheet proves it.
- REVIEW: the plan is in order, but the sheet shows a smaller plan that the
  markers do not lead to (question 3, rule R6). Also a target that no plan on
  the sheet meets (R2), and `other` (R7).
- OK: nothing found. An OK plan can have imports, surpluses, idle recipes, an
  odd shape, and any number of machines.

**No rule weighs the number of machines against a purchase or a surplus.** Where
the sheet prints `xK the machines and D more`, that is context. The one place
machines count is the last step of the order: the same books on fewer machines
(R3).

"Any clean reference" means any of STRICT, SPARING, LAX that is clean; one is
enough.

### Question 1: is the plan broken?

**R1 - solver state.** The header says `solver state: finished` (or `given` for a
plan supplied as numbers). Anything else: NG `not_converged`.

**R2 - a target is not met** (NOT MET, EXCEEDED or NOT FILLED in section A).
- The line of a missed target says `NO RUNNING RECIPE MAKES OR USES THIS
  MATERIAL`: NG `target_missed`. Always. No reference plan is needed to prove it,
  and none excuses it - not three references printed as `SAME PLAN`, not a
  reference that needs more makeup than the missing amount, not one on a
  thousand times the machines. (The classic form: nothing runs at all, because
  the solver "met" the target on its own books by importing the material and
  handing it straight out.)
- Else TIGHTEN meets a target the audited plan misses (its block has a `targets:`
  line), or any of STRICT, SPARING, LAX is `A DIFFERENT PLAN` whose targets line
  shows every target met: NG `target_missed`. The reference need not be clean
  here: targets come before purchases in the order, so a plan that buys a
  makeable material and meets the targets is a witness too (case 23).
- Else *every* line of section A says `no placed recipe makes or uses it` (for
  a recipe target: the asked recipe is not among the placed ones). That is not
  the line of the first bullet. There the placed recipes could make or use the
  material and none of them runs; here no recipe of the problem touches a
  target at all, so no plan can meet one and the fault is in the problem, not
  in the plan. The right plan for such a problem does nothing:
  - section B says `0 running`, and section C lists no import and no export
    (traces aside): OK, no finding from this rule (case 22);
  - anything runs, is bought or leaves the factory: NG `runs_without_target`.
    It serves no target (case 24).

  `targets` of the `read` block is `"no_recipe"` for both, and
  `untouched_target` is `false`.
- Else: REVIEW `target_unreachable`. Nothing on the sheet shows how to meet it.
  A problem with one target no placed recipe touches and another target
  besides belongs here too, whatever the plan does.

**R3 - TIGHTEN.**
- `CAN BE IMPROVED ...`: the improvement is *material* when some listed import or
  export is gone or cut by at least 20%, or the block has a `targets:` line. An
  export tagged `[UNAVOIDABLE]` without `TARGET MATERIAL` does not count,
  whatever its change: a surplus at an unavoidable-surplus position costs
  nothing (section 2), so letting less of it out proves no defect.
  - not material: no finding.
  - material, headline `BY DRAWING MORE RAW INPUT`: NG `improvable_with_raw` (raw
    inputs are there to be used; the plan pays an import or a surplus it need
    not).
  - material, headline `WITHOUT MAKING ANYTHING WORSE`: NG `improvable`. (This one
    is question 2: a book of the order can be lowered and no other grows.)

  The block's `machines:` line is not weighed: the tightened plan may be the
  smaller one or two hundred times the size (case 3).
- `SAME BOOKS ON FEWER MACHINES` with at least 5% fewer machines:
  NG `wasted_machines`. Under 5%: no finding.
- `NO IMPROVEMENT` or not available: no finding.

### Question 2: does the plan follow the order?

**R4 - a makeable material is bought** (an IMPORT in section C labelled `MAKEABLE
FROM RAW INPUTS` or `MAKEABLE ONCE A LOOP IS FED`; traces do not count):
- some reference is clean: NG `outsourced`. The recipes meet the targets without
  buying it, on however many machines (cases 2, 8 and 17).
- no clean reference: no finding. As far as the sheet shows, the purchase is
  what the targets need (case 18).

**R5 - more loop makeup than needed.** Only when the targets are met, R3 gave
neither `improvable` nor `improvable_with_raw`, the audited plan has no avoidable
import (R4 did not apply), and its `import
total` (section B) is above 0. Look at every clean reference whose `import
total` line says `x0.80 the audited total` or less, or whose import total is 0:
- the line under it says `buying less this way is: WORTH IT`, for at least one
  such reference: NG `makeup_excess`. The audited plan buys makeup that the
  order says to do without - the surplus and the machines the reference adds
  are worth less than the makeup it saves (cases 7, 12, 13 and 16).
- every such reference says `NOT WORTH IT`, or there is none: no finding.

A reference that buys more than four fifths of what the audited plan buys is not
a finding, whatever its line says: two solves of the same plan differ by as much.
A reference that is not clean is never a witness here, also when its line says
`WORTH IT`: it buys less makeup because it buys a makeable material instead.

**A reference that lets less out is not a finding** - clean or not, smaller or
larger, also when its avoidable surplus total is 0 and the audited plan's is
not. It buys more, or it lets something else out instead (look at its exports
and its `every surplus` line: usually more in all, at an unavoidable-surplus
position), or the difference is in the traces. Moving a surplus is not using it
up (section 2). Whether the audited plan could have let less out *with nothing
else made worse* is what TIGHTEN answers (R3), and whether a player who
prefers the reference can get it is what section H answers (R6). Do not use
`other` (R7) for it.

### Question 3: can the player steer it?

**R6 - steering (section H).** Only when R1-R5 gave no NG: a plan that is broken
or off the order is to be fixed, not steered. If the section has a `SECOND TRY`
and the line `the <solver> solver with all of these markers: ...` ends `ARRIVES`:
no finding, the player can get the smaller plan. With any other word there, or
without a second try, only the first try counts. Read the line `the <solver>
solver with these markers: ...`:
- `-> ARRIVES`: no finding. The player who wants the smaller plan gets it.
- `-> STOPS SHORT`: REVIEW `marker_short`.
- `-> UNCHANGED`: REVIEW `marker_unmoved`.
- `-> LARGER`: read the line under it. It ends `LESS of it (the markers were
  used to clear it)`: no finding. It ends `NOT LESS of either`: REVIEW
  `marker_larger`.
- `NO PLAN (...)`: REVIEW `marker_breaks`. Setting a marker must never cost the
  player the plan; it is REVIEW and not NG because the audited plan, without
  the marker, is in order.
- the section says `nothing to steer toward`, `nothing to mark` or `not
  measured`: no finding.

Only the smallest other plan decides; the line `other smaller plans, with their
own markers` is context. These findings are not about the audited plan, which
has passed questions 1 and 2. They say that the sheet shows a plan a player may
want and that the markers which ask for it do not give it - usually because
using the marked material up costs fewer machines than the marker's price, so
the solver keeps using it.

### Anything else

**R7 - other.** If the sheet contradicts itself, or the plan does something a
builder would plainly call wrong that no rule above names: REVIEW `other`, and
say what. Never NG on your own authority, and do not use `other` for a recipe set
that merely looks strange, or for a plan that is merely large.

## 5. What is not a defect

- Idle recipes; intermediates listed as "untouched".
- Any raw input, in any amount. Any pure output.
- An import at a `LOOP MAKEUP POSITION`, unless R3 or R5 says otherwise - also
  when it is the target material itself and running recipes use it.
- An import of a makeable material when no reference is clean (R4).
- An export at an `UNAVOIDABLE-SURPLUS POSITION` - also one that TIGHTEN could
  lower, unless the material is a target material (R3).
- A `CONSUMABLE` export when TIGHTEN says `NO IMPROVEMENT` (at these targets it
  cannot be used up without raising something else).
- **Any number of machines.** A plan thousands of times the size of a reference,
  of TRIM or of LEAN. A reference, a TRIM plan or a LEAN plan on fewer machines.
- A reference that lets less out, or one that buys less than the audited plan
  but more than four fifths of it, or one whose line says `NOT WORTH IT`.
- Traces.
- A target on a raw input (input budget); a filled "up to" cap.
- A plan that ships nothing; fractional or tiny machine counts.

## 6. Casebook

Twenty-three plans with their verdicts. Cases 1-4 are hand-built factories whose
plans the maintainer pins as regression baselines, and known regressions of them.
Cases 10 and 11 are other solvers' plans for two more of those factories, case
14 is a baseline spoiled on purpose, and cases 20 and 21 are two more pinned
baselines. The rest are from the random sample problems (case 19 is another
solver's plan, case 23 a spoiled one). All are decided by the rules above, and
the numbers are the ones the sheets print.

**Case 1 - quality loop, approved (OK).** Target: up to 0.5/s of epic circuits.
19.1 machines, all seven recipes running. One import: normal `electronic-circuit`
74.17/s, `LOOP MAKEUP POSITION`. TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING:
`SAME PLAN`. LAX: a different plan, "machines 0.25 (the audited plan: 19.1; the
audited plan is larger, x76.4 the machines and 18.85 more)", importing epic copper
cable and epic iron plate, both `[MAKEABLE ONCE FED]`. The loop loses material
and is fed at a makeup position; LAX is not clean, so it shows nothing about the
makeup (R5). Section H: "smallest other plan: LAX, 0.25 machines (audited:
19.1)", "may be bought: copper-cable [epic], iron-plate [epic]", "the legacy
solver with these markers: 0.25 machines -> ARRIVES". R6: no finding - the
player who would rather buy the two materials can say so and gets that plan.
Verdict OK.

**Case 2 - the same problem, the cheat (NG `outsourced`).** 0.25 machines, one
recipe running. Imports: `copper-cable [epic]` 0.75/s and `iron-plate [epic]`
0.25/s, both `MAKEABLE ONCE A LOOP IS FED`. STRICT and SPARING: a different plan,
targets all met, "machines 19.1 (the audited plan: 0.25; this plan is larger,
x76.4 the machines and 18.85 more)", "import total: 74.17 units/s (the audited
plan: 1 units/s; difference +73.17; x74.2 the audited total)". R4: a makeable material is
bought and a clean reference meets the target: NG. The audited import total being 74 times smaller changes nothing:
position beats amount, and the clean reference is the proof that the recipes can
make the material.

**Case 3 - a pinned intermediate, approved (OK), and its regression (NG
`improvable`).** Target: at least 0.5/s of `copper-ore`, which placed recipes also
use. The approved plan's line reads "placed recipes make 0.5/s. MET | ... 0.5/s is
used inside the factory, 0/s leaves it"; 36 machines, down to research; nothing in
section C. TRIM: `THE TARGETS ARE MET ON FEWER MACHINES`, "machines: 36 -> 1
(-97.2%); the audited plan runs x36.0 the machines and 35 more", "raw inputs it
saves: (none)": one machine meets the target when the plate is let out and the
research given up. LEAN: "machines: 36 -> 0.2001 (-99.4%); the audited plan
runs x180.0 the machines and 35.8 more" (the miner alone, the ore let out). No
finding from either: a smaller plan is never one. Section H: "smallest other
plan: LEAN, 0.2001 machines (audited: 36)", "may be left over: copper-cable,
copper-ore, iron-ore", "0.2 machines -> ARRIVES": no finding. OK. The regression runs only the miner: 0.2 machines, "0/s is used
inside the factory, 0.5/s leaves it", one `CONSUMABLE` export. TIGHTEN: `CAN BE
IMPROVED WITHOUT MAKING ANYTHING WORSE`, "export of copper-ore [CONSUMABLE, TARGET
MATERIAL]: 0.5/s -> 0/s (gone)", "machines: 0.2 -> 36 (x180.0 the machines and
35.8 more)". R3: material (gone); that the tightened plan runs 180 times the
machines is not weighed: NG. A target on an intermediate does
not make it a product.

**Case 4 - a recycling factory, approved (OK).** An input budget of 55/s of scrap.
Seven exports (`iron-plate` 4.16/s, `ice` 2.575/s, ...), all `CONSUMABLE`;
avoidable surplus total 10.17 units/s. TIGHTEN: `NO IMPROVEMENT`. STRICT and
SPARING: `SAME PLAN`. LAX: a different plan that imports three `[MAKEABLE]`
materials (not clean). TRIM: "machines: 48.61 -> 22 (-54.7%); the audited plan
runs x2.21 the machines and 26.61 more", "raw inputs it saves: (none)",
"avoidable surplus total: 22 units/s (the audited plan: 10.17 units/s; difference
+11.83)": the recyclers alone fill the budget, and everything behind them works
their output up. The label says some plan could use the exports up, and
TIGHTEN says this one cannot without raising something else. Section H:
"smallest other plan: TRIM, 22 machines (audited: 48.61)", eight materials to
mark as "may be left over", "22 machines -> ARRIVES": the player who wants the
recyclers alone can have them. Verdict OK.

**Case 5 - nothing runs (NG `target_missed`).** Target: exactly 1/s of
`biter-egg`: "placed recipes make 0/s. NOT MET (short) by 1/s | NO RUNNING RECIPE
MAKES OR USES THIS MATERIAL (the plan does nothing about this target) | ...
structure: LOOP MAKEUP POSITION". 0 machines. TIGHTEN: `NO IMPROVEMENT`. STRICT:
targets all met, "machines 150.0 (the audited plan: 0; this plan is larger, by
150.0 machines)", importing `productivity-module-3` 3/s `[LOOP MAKEUP]`. SPARING
and LAX: `SAME PLAN`. R2: the words are there: NG. That STRICT needs 150 machines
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
R5: clean, `x0.80` or less of the import total (x0.05), and the line under it
says `WORTH IT` (no surplus added): NG. The bought target material is makeup like any
other, and the plan buys twenty times what the loop needs.

**Case 8 - an avoidable import at equal size (NG `outsourced`).** Target: one
machine of `fish-breeding`. The plan imports `raw-fish` 1.179/s, labelled
`MAKEABLE FROM RAW INPUTS`. STRICT meets the target on "machines 5.848 (the
audited plan: 5.848; the same size)" by importing `biter-egg` at a makeup position
instead; SPARING imports nothing and lets 2.358/s of landfill out on 7.42
machines. Either is a clean reference. R4: NG. No
saving in machines is needed for this finding.

**Case 9 - a makeup import that raw inputs replace (NG `improvable_with_raw`).**
Target: one machine of `heat-pipe`. 51.75 machines; one import,
`metallic-asteroid-chunk` 2.884/s at a makeup position. TIGHTEN: `CAN BE IMPROVED
BY DRAWING MORE RAW INPUT`: "import of metallic-asteroid-chunk [LOOP MAKEUP]:
2.884/s -> 0/s (gone)", "machines: 51.75 -> 26.79 (x0.52)", drawing more
`heat-interface`, a raw input. R3: material (gone): NG.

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

**Case 12 - makeup bought to burn a by-product (NG `makeup_excess`).** Target:
exactly 1/s of `ore-aluminium`, MET. 8.546 machines; four imports, all at makeup
positions (water, syngas, methanol, tailings); import total 11.46 units/s, no
surplus. TIGHTEN: `NO IMPROVEMENT`. STRICT: import total 11.38 ("difference
-0.07341; x0.99 the audited total"): not `x0.80` or less. SPARING: targets all met,
"machines 4.138 (the audited plan: 8.546; the audited plan is larger, x2.07 the
machines and 4.409 more)", "import total: 0.1538 units/s (the audited plan: 11.46
units/s; difference -11.3; x0.013 the audited total) | avoidable surplus total:
0.3316 units/s (the audited plan: 0 units/s; difference +0.3316) | surplus added
per unit of import saved: 0.02934". R5: clean, `x0.80` or less (x0.013), and
the line under it says `WORTH IT`: NG. The audited plan buys 11.3 units/s of
makeup so as not to let 0.33 units/s of biomass out.

**Case 13 - less makeup for somewhat more surplus (NG `makeup_excess`).** Target:
one machine of `productivity-module`, MET. 1.759 machines; one import,
`productivity-module-3` 0.04815/s at a makeup position; three `CONSUMABLE`
exports, avoidable surplus total 0.1602. TIGHTEN: `NO IMPROVEMENT`. STRICT: `SAME
PLAN`. SPARING: targets all met, "machines 2.792 (the audited plan: 1.759; this
plan is larger, x1.59 the machines and 1.032 more)", "import total: 0 units/s
(...; difference -0.04815) | avoidable surplus total: 0.2917 units/s (...;
difference +0.1315; x1.82 the audited total) | surplus added per unit of import
saved: 2.731". LAX imports
a `[MAKEABLE]` material: not clean. R5: SPARING's import total is 0, and the line under
it says `WORTH IT` (2.7 units of surplus per unit of makeup, against a declared
rate of 64): NG. More surplus than the makeup saved is still the right trade:
the module has to be made in another factory.

**Case 14 - a cap overshot (NG `target_missed`, `improvable`).** Target: up to
0.5/s of `advanced-circuit` (a cap the plan should fill): "placed recipes make
1/s. EXCEEDED". 20.24 machines. TIGHTEN: `CAN BE IMPROVED WITHOUT MAKING ANYTHING
WORSE`, "targets: all met (the audited plan misses a target this one meets)", two
seed exports -50.0%, "machines: 20.24 -> 10.12 (x0.50)". R2: no marker (the
recipes do make the material), but TIGHTEN meets the target: NG `target_missed`.
R3: material by its `targets:` line (the two seed exports are `[UNAVOIDABLE]`
and would not count on their own): NG `improvable`.

**Case 15 - nothing runs and no reference shows a way (NG `target_missed`).**
Target: exactly 1/s of `xyhiphoe`: "placed recipes make 0/s. NOT MET (short) by
1/s | NO RUNNING RECIPE MAKES OR USES THIS MATERIAL ... structure: LOOP MAKEUP
POSITION". 0 machines. TIGHTEN: `NO IMPROVEMENT`. STRICT, SPARING and LAX: all
`SAME PLAN`. R2: the words are there: NG. The references prove nothing here: they
"meet" the target the same way, on their own books.

**Case 16 - less makeup on thirty-seven times the machines (NG
`makeup_excess`).** Target: exactly 1/s of `warm-stone-brick`: "placed recipes
make 0.5/s, and 0.5/s of this same material is brought in ... MET", `LOOP MAKEUP
POSITION`. 1.35 machines; import total 0.5 units/s, avoidable surplus total 0.375
units/s. TIGHTEN: `NO IMPROVEMENT`. STRICT buys more (`x2.00 the audited
total`). SPARING: targets all met, "machines 50.16 (the audited plan: 1.35; this
plan is larger, x37.2 the machines and 48.81 more)", "import total: 0 units/s
(the audited plan: 0.5 units/s; difference -0.5) | avoidable surplus total: 1.55
units/s (...; difference +1.175; x4.13 the audited total)", and under it "by the
declared rates ..., buying less this way is: WORTH IT". R5: SPARING is clean,
its import total is 0, and the line says `WORTH IT`: NG. The 49 machines more
are not weighed. A player who would rather buy half the bricks marks the
material; unmarked, the plan is the one that makes them. (Section H: `nothing
to steer toward`.)

**Case 17 - a makeable material bought, and doing without takes 65,000 machines
(NG `outsourced`).** Target: exactly 1/s of `charcoal-briquette`, MET. 1.534
machines. One import: `active-carbon` 0.5006/s, `MAKEABLE FROM RAW INPUTS`.
TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING: targets all met, "machines 65432.7
(the audited plan: 1.534; this plan is larger, x42649 the machines and 65431.2
more)", "imported intermediates: (none)". LAX: `SAME PLAN`. R4: a makeable
material is bought and a clean reference meets the target: NG. That the
reference is a factory nobody would build by choice does not make the purchase
right: nothing on the sheet says the player has active carbon to spare, and one
marker ("may be bought") says so if they do.

**Case 18 - purchases the target needs, and markers that make the plan larger
in order (OK).** Target: exactly 1/s of `guar-mk03`, MET. A million machines
("machines: 1e+06"). One import: `guar-mk02` 2113.4/s, `MAKEABLE FROM RAW
INPUTS`; three `CONSUMABLE` exports, avoidable surplus total 11161.0 units/s.
TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING: "targets: T1 short | machines 0" -
without the import they give the target up, so they are not clean. LAX meets
the target and imports makeable materials: not clean. R4: no clean reference:
no finding; the purchase may be what saves the target. R5 does not apply (an
avoidable import). Section H: "smallest other plan: TRIM, 530812.0 machines
(audited: 1e+06)", five materials to mark as "may be left over", "the legacy
solver with these markers: 3.46e+06 machines -> LARGER", and under it "of what
is NOT marked: left over 17.94 units/s instead of 11161.0 units/s, bought 0
units/s instead of 2113.4 units/s -> LESS of it (the markers were used to clear
it)". R6: no finding. Allowed to let five materials out, the solver stopped
buying the makeable one; that takes more machines, and purchases come before
machines. OK.

**Case 19 - seventy-five thousand machines to leave less over (OK).** Target:
exactly one machine of `rocket-silo`, MET. "machines: 74665.4 in total over 16
placed recipes".
Nothing imported; `copper-plate` 27.78/s leaves, avoidable surplus total 27.78
units/s. TIGHTEN: `NO IMPROVEMENT`. TRIM and LEAN: "machines: 74665.4 -> 159.9
(-99.8%); the audited plan runs x467.0 the machines and 74505.5 more". STRICT
and SPARING: a different plan on 270.8 machines, "import total: 0 units/s (...;
difference 0) | avoidable surplus total: 53.62 units/s (the audited plan: 27.78
units/s; difference +25.84; x1.93 the audited total)". LAX imports 16.67 units/s
of a makeable material: not clean. No rule fires: nothing is bought, TIGHTEN
finds no book to lower, and the plans on a fraction of the machines all let
more out. Less left over comes before fewer machines. (This plan was given as
numbers, so section H says `not measured`; on a sheet where it is measured, R6
would ask whether the markers lead to the 159.9-machine plan.)

**Case 20 - the markers stop half way (REVIEW `marker_short`).** A hand-built
oil refinery whose plan the maintainer pins. Targets: two input budgets, crude
oil and coal, both MET. 83.91 machines, all six recipes running, nothing
imported, nothing left over. TIGHTEN: `NO IMPROVEMENT`. TRIM: `NOTHING TO SWITCH
OFF`. LEAN: "machines: 83.91 -> 41.87 (-50.1%)" - the refineries alone, the
three oil fractions let out. STRICT, SPARING, LAX: `SAME PLAN`. R1-R5: nothing.
Section H: "smallest other plan: LEAN, 41.87 machines (audited: 83.91)",
"may be left over: heavy-oil@25, light-oil@25, petroleum-gas@25", "the legacy
solver with these markers: 67.57 machines -> STOPS SHORT". R6: REVIEW. The plan
is the right one for a player who marks nothing. A player who marks the three
fractions gets a plan on 67.57 machines, not the refineries alone: whether
that is what the marker should do is the open question, and it is a question
about the marker, not about this plan.

**Case 21 - the marker changes nothing (REVIEW `marker_unmoved`).** A hand-built
nuclear plant whose plan the maintainer pins. Target: exactly one machine of the
reactor, MET. 11.91 machines (heat exchangers and turbines behind the reactor),
nothing imported, nothing left over. TIGHTEN: `NO IMPROVEMENT`. TRIM and LEAN:
"machines: 11.91 -> 1 (-91.6%)" - the reactor alone, the heat let out. R1-R5:
nothing. Section H: "smallest other plan: TRIM, 1 machines (audited: 11.91)",
"may be left over: <heat>", "the legacy solver with these markers: 11.91
machines -> UNCHANGED". R6: REVIEW. Running the turbines costs the solver less
than letting the marked heat out, so it goes on using the heat. Nobody may want
the reactor without its turbines; the sheet cannot know, and the finding only
says that the marker would not get it.

**Case 22 - a target no recipe touches, and nothing runs (OK).** The one
target: "material rocket-part [rare]: exactly 1/s asked, but no placed recipe
makes or uses it. NOT MET (short)". "machines: 0 in total over 25 placed
recipes (0 running, 25 idle)", section C "(none ...)"; TRIM and LEAN are `not
computed`, STRICT, SPARING and LAX `SAME PLAN`. R2: the line does not say `NO
RUNNING RECIPE MAKES OR USES THIS MATERIAL` - no placed recipe could (the
placed recipe makes rocket parts of normal quality only). No plan can meet
this target with these recipes: the defect is in the problem, and doing
nothing is the right plan for it. OK; `targets` is `"no_recipe"`.

**Case 23 - a missed target that a buying plan meets (NG `target_missed`).**
The plan of case 18 with half of every machine. Target: "placed recipes make
0.5/s. NOT MET (short) by 0.5/s". TIGHTEN: `NO IMPROVEMENT`. STRICT and SPARING:
"targets: T1 short". LAX: "targets: all met | machines 1.29e+06", importing
makeable materials. R2: LAX is `A DIFFERENT PLAN` that meets every target: NG.
LAX is not clean, and for R4 it would prove nothing; but targets come before
purchases, so a plan that buys and meets the target shows the target can be
met.

**Case 24 - a target no recipe touches, and a machine runs (NG
`runs_without_target`, `improvable`).** The plan of case 22 with one machine of
rocket fuel switched on. The target line is the same. "machines: 1 in total
over 25 placed recipes (1 running, 24 idle)", "C1 EXPORT rocket-fuel 0.04275/s
leaves the factory". R2: no placed recipe makes or uses the target and
something runs: NG `runs_without_target`. TIGHTEN: `CAN BE IMPROVED WITHOUT
MAKING ANYTHING WORSE` (the rocket fuel is gone): NG `improvable` as well (R3).

**Case 25 - the markers arrive on the second try (OK).** Target: exactly one
machine of `big-electric-pole`, MET. 11.89 machines, nothing imported;
`iron-gear-wheel` 3.229/s and `electronic-circuit` 0.5/s leave, both
`CONSUMABLE`. TIGHTEN: `NO IMPROVEMENT`. TRIM: "machines: 11.89 -> 5 (-58.0%)",
three materials let out instead. LAX imports makeable materials: not clean.
R1-R5: nothing. Section H: "smallest other plan: TRIM, 5 machines (audited:
11.89)", "may be left over: advanced-circuit, copper-cable,
electronic-circuit", "the essential solver with these markers: 6.531 machines
-> STOPS SHORT". Then "SECOND TRY, with all that the TRIM plan lets out or buys
marked: added, may be left over: iron-gear-wheel", "the essential solver with
all of these markers: 5 machines -> ARRIVES". Both plans let the gear wheels
out, so the first try did not mark them, and the solver ran a beacon to leave
fewer of them. R6: the second try ends `ARRIVES`: no finding. OK; `steering` is
`"arrives"`.

## 7. Verdict format

One JSON object per sheet; see [JUDGE.md](JUDGE.md).

Finding types, all of them: `not_converged`, `target_missed`, `improvable`,
`improvable_with_raw`, `wasted_machines`, `runs_without_target`, `outsourced`,
`makeup_excess` (NG);
`target_unreachable`, `marker_short`, `marker_unmoved`, `marker_larger`,
`marker_breaks`, `other` (REVIEW).
