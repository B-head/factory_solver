# Other production calculators

How five other calculators formulate the problem. This helped in deciding which
design choices are normal and which are specific to factory_solver.

**When this was checked.** The designs were read from source code around 2026-05-26,
and mechanical fidelity was compared on 2026-06-02 by a quick survey. Nothing was
re-checked for this document. All of these projects are actively developed, so
verify before relying on any detail. Everything about other projects here is
therefore **Unverified** as of today. The factory_solver column describes commit
`0cc7240`.

## Overview

| | Game and platform | Method | Unit of solving |
| --- | --- | --- | --- |
| factory_solver | Factorio mod, Lua | Own interior-point LP | One solution |
| [yafc-ce](https://github.com/Yafc-CE/yafc-ce) | Desktop, C# | OR-Tools GLOP (simplex) | One page |
| [Kirk McDonald](https://github.com/KirkMcDonald/kirkmcdonald.github.io) | Web, JavaScript | Own simplex on exact fractions | Whole plan |
| [marci07iq](https://github.com/marci07iq/factory-calculator) | Web, TypeScript (Satisfactory) | JavaScript simplex library | One tab |
| [FactorioLab](https://github.com/factoriolab/factoriolab) | Web, TypeScript, several games | GLPK simplex | One page |
| [Helmod](https://github.com/Helfima/helmod) 2.2.6 | Factorio mod, Lua | Elimination by default, own simplex on request | One block, nested |

## How each states the problem

**factory_solver.** Every material balances. Targets and violations are soft, at
prices separated by factors of about 1,000. Seven norms are available; the default
is `legacy`. Prices cannot be edited.

**yafc-ce.** Each link between recipes is a row with a lower and an upper bound.
There are no costs by default. Only if the problem is infeasible are slack variables
added, and the loops involved are reported to the user.

**Kirk McDonald.** Cost sits only on raw resources, ordered by a priority list that
the user can edit. The parts of the plan without loops are expanded first by simple
division, and the simplex method handles the rest. If a loop loses material, a source
of last resort is added at the highest cost.

**marci07iq.** The user declares inputs, intermediates and outputs in three columns.
Everything not declared must balance to exactly zero. The objective is sink points, a
game mechanic with no counterpart in Factorio. An infeasible plan gives a message
without a diagnosis.

**FactorioLab.** It uses eight or nine kinds of variables. Items that cannot be made
cost 1e9, and recycling recipes cost 1,000 times more than normal. A reachability
check that looks one step deep removes simple impossible loops. The user can edit the
costs and is expected to choose suitable recipes.

**Helmod.** The default method is one pass of elimination, which is not an LP. The
user can switch a block to "Matrix solver", a simplex method. Raw inputs then get a
provisional cost of 10,000 times the order in which they are found.

## Observations

**A source of last resort is common.** Four of the six have one: factory_solver
(`shortage_source`), Kirk McDonald, FactorioLab and Helmod's simplex. The other two
report the problem as infeasible.

**Everyone separates modules from the solver.** Speed and productivity effects are
applied before solving. marci07iq does not model them.

**Machine physics is not what sets factory_solver apart.** Temperatures, fuels and
beacon effects are modelled by several of the others.

**Loops.** Solving loops of any depth without user action was found only in
factory_solver. That does not mean others cannot solve them: Helmod's Matrix solver
does solve quality recycling. The earlier claim that factory_solver is "the only one
that can" is withdrawn.

**Quality of the answer.** In one Fulgora science example, Helmod's plan used 2.25
times as much scrap. In another example, both gave comparable results. The cause is
not known. No comparison with yafc-ce was made, so nothing is claimed about it.

## What this suggested for factory_solver

- Keep prices per class of variable, not per item. The projects with an order of
  importance apply it to classes or raw resources.
- Do not penalize a class of recipes, as a fixed factor on recycling does. It also
  hurts factories that need recycling.
- Showing the user which material is short is something other tools do well.
