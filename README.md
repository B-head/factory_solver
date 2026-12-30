The Factorio calculator. Calculate the quantities of machines and ingredients required in a factory to hit your target production rate.

A powerful solver based on interior-point methods for linear programming allows factories with complex recipe chains and loops to be calculated without extra hassle.

## Features

- Calculates the required quantities automatically for every recipe in a
  chain.
- Supports recipe chains with loops, including quality recycling cascades
  and byproduct-heavy chains (e.g. Fulgora recycling).
- Folds modules, beacons, quality tiers, and force productivity research
  bonuses into the calculation.
- Calculates the total power used / generated and pollution emitted.
- Treats generators, boilers, mining, pumping, labs, fusion reactors,
  thrusters, agricultural towers, and item spoilage as virtual recipes.
- Accepts upper, lower, or equal bound constraints on machines and
  ingredients.
- Supports Factorio 2.1 / Space Age (quality tiers).
- Splits per-fluid recipes by temperature and bridges them automatically.
- Includes a Build assistant that works as a build to-do list: every machine
  and beacon to place, with a pipette to grab each one and a Done/TODO column
  to check off as you go.
- Lets you name materials that may be left over, or bought although the factory
  makes them, to steer or unstick loop solutions.

Warning: Multiplayer games have not been tested. Note that solution data may be lost if the mod is used in multiplayer.

## How to use

The editor and each dialog guide you through this in-game; the steps below are for reference.

1. Click the blue '+' button to create a new solution.
2. Choose a target material whose production rate you want to set.
3. Choose a recipe that produces it as a product or uses it as an ingredient.
4. Click on a material button in the "Products" or "Ingredients" column to add a recipe.
5. Click on a button in the "Machine" column to set the machine, fuel, and modules to be used.
6. Adjust the constraints to set the target production rate.

The number in the "Required" column is the quantity of machines required for each recipe. Use this as a guide to build your factory!

Note: Constraints can be added by right-clicking material or recipe buttons.

## Migrating from Factory Planner, Helmod, or YAFC

Existing Factory Planner, Helmod, or YAFC factories can be brought over without
rebuilding them by hand:

1. In Factory Planner, Helmod, or YAFC, export the factory / page to a shared
   string.
2. In Factory solver, click the import button in the solution list toolbar
   and paste the string. The source format is detected automatically.
3. Pick which factories to bring in and confirm.

A symmetric export back to Factory Planner, Helmod, or YAFC is also available
from the export button next to it, in case you want to round-trip a solution.

Note: shared-string import / export between Factory solver, Factory Planner,
Helmod, and YAFC is best-effort. The calculators do not share the same
feature set, so some adjustments may be needed after an import; warnings in
the chat log point out what was dropped or coerced. (For YAFC specifically:
real recipes round-trip cleanly, and Factory solver's virtual recipes for
reactors, generators, boilers, spoilage, and pumping map onto YAFC's equivalent
"Mechanics" recipes; the remaining virtual recipes — mining, rocket launches,
agriculture, fusion, thrusters, research — have no YAFC counterpart and are
dropped from the exported page with a warning.)

## Enabling quality modules

Qualities above normal start locked, so quality modules have no effect on the calculation until you unlock them in the solver:

1. Click the "Research bonuses" button to open the dialog.
2. Under "Unlocked qualities", check each quality you have researched.
3. Click "Confirm" to apply.

The solver then expands recipes into the quality cascade, and quality modules shift production toward the higher tiers.

## Allowances

By default the solver expects a factory to use up what it makes and to make what
its production lines can make. Two lists per solution loosen that, material by
material:

- **Allowed surplus:** the material may be left over, instead of adding machines
  to use it up.
- **Allowed purchases:** the material may be brought in from outside although a
  production line makes it. The "Structural (essential set)" solver then buys
  it, at the price of a raw material, unless making it is cheaper still; the
  "Legacy" solver still makes it where that takes few machines.

Choose the materials in the dialog behind the "Allowances" button under the
solution list, or with Control + Right-click on a product (surplus) or an
ingredient (purchase) in the production table or the results. The dialog compares
the plan with the one the factory would have without the lists.

You normally don't need these. They help when a chain with a cycle (loop) stands
still because it waits for an input it cannot make enough of, or grows large only
to work up a by-product. An ingredient that no production line makes is always
bought, and a product that no production line takes always leaves the factory, so
neither has to be allowed.

Only the "Legacy" and "Structural (essential set)" solvers take the allowances
into account.

### Solutions from older versions

Up to version 0.8.2 an "External source" and an "External sink" recipe for every
material did this job. When you load a save or import a shared string that uses
them, they are converted, and a chat message says how many solutions were:

- The material of a source becomes an allowed purchase, and that of a sink an
  allowed surplus, where the factory both makes and uses it.
- A limit on a source or sink becomes a limit on its material. A material's limit
  counts everything the factory makes and buys of it, so the amount goes up by
  what the old plan made and used besides.
- A shared string carries no plan to read that from. There a cap on a material the
  factory both makes and uses is dropped, unless it is the only limit; the other
  limits keep their number.

## Why does the UI look like Factory Planner?

I originally developed this LP solver as an [additional feature of Factory Planner](https://github.com/ClaudeMetz/FactoryPlanner/pull/25). However, it was not merged, so I built another mod from scratch around it.
