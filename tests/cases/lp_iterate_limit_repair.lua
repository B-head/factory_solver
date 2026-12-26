-- A solve that runs out of iterations with only the primal residual left over
-- the tolerance, and the repair linear_programming.solve tries at that point
-- (see the comment at the iterate limit in solver/linear_programming.lua).
--
-- Two kinds of case:
--
-- 1. A hand-built iterate handed to the solver AT the limit. Where a real solve
--    stalls depends on the last bits of the platform's arithmetic (see 2), so
--    the mechanism itself is pinned on a state that is written out here: three
--    variables, two rows, the dual side exactly optimal, the primal side off
--    by 1e-4.
--
-- 2. A chain-explorer capture, unedited (Space Age, all technologies, seed 83,
--    mode cycle / init scc, 24 hops, target trapdown: one
--    overgrowth-jellynut-soil per second through the Gleba egg / soil loops; 21
--    recipes), generated on 2026-12-25 in a set the solver norms had not been
--    tuned on. Under the default ("legacy") costs, on Linux (Lua 5.4 and
--    LuaJIT), the baseline solve has its dual residual at 1e-18 and its gap at
--    4e-12 by iteration 100 while the relative primal residual stays near 1e-6
--    (tolerance 1e-7) up to the limit of 600; it ended "unfinished" and showed
--    no plan, and now finishes through the repair. On Windows (Lua 5.4.6) the
--    same solve was seen to get under the tolerance by itself at iteration 401.
--    So the case asks only for what must hold everywhere: the solve finishes,
--    with the unremarkable plan it has (65.9 machines, the largest recipe at
--    102).

local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local pre_solve = require "manage/pre_solve"
local pg = require "solver/problem_generator"

local constraints = {
  { type = "item", name = "overgrowth-jellynut-soil", quality = "normal", limit_type = "equal", limit_amount_per_second = 1 },
}

local lines = {
  {
    recipe_typed_name = { type = "recipe", name = "pentapod-egg", quality = "normal" },
    products = {
      { type = "item", name = "pentapod-egg", quality = "normal", amount_per_second = 0.3333333333333333 },
    },
    ingredients = {
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 4 },
      { type = "item", name = "pentapod-egg", quality = "normal", amount_per_second = 0.13333333333333333 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 8, minimum_temperature = 15, maximum_temperature = 100 },
    },
    fuel_ingredient = { type = "item", name = "nutrients", quality = "normal", amount_per_second = 0.25000000000000004 },
    power_per_second = 0,
    pollution_per_second = -0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "biochamber-recycling", quality = "normal" },
    products = {
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 0.5 },
      { type = "item", name = "pentapod-egg", quality = "normal", amount_per_second = 0.1 },
      { type = "item", name = "iron-plate", quality = "normal", amount_per_second = 2 },
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 0.5 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 0.1 },
    },
    ingredients = {
      { type = "item", name = "biochamber", quality = "normal", amount_per_second = 0.4 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "biochamber", quality = "normal" },
    products = {
      { type = "item", name = "biochamber", quality = "normal", amount_per_second = 0.0375 },
    },
    ingredients = {
      { type = "item", name = "iron-plate", quality = "normal", amount_per_second = 0.75 },
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 0.1875 },
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 0.1875 },
      { type = "item", name = "pentapod-egg", quality = "normal", amount_per_second = 0.0375 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 0.0375 },
    },
    power_per_second = 155000,
    pollution_per_second = 0.05,
  },
  {
    recipe_typed_name = { type = "recipe", name = "sulfuric-acid", quality = "normal" },
    products = {
      { type = "fluid", name = "sulfuric-acid", quality = "normal", amount_per_second = 50, minimum_temperature = 25, maximum_temperature = 25 },
    },
    ingredients = {
      { type = "item", name = "iron-plate", quality = "normal", amount_per_second = 1 },
      { type = "item", name = "sulfur", quality = "normal", amount_per_second = 5 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 100, minimum_temperature = 15, maximum_temperature = 100 },
    },
    power_per_second = 217000,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "artificial-yumako-soil-recycling", quality = "normal" },
    products = {
      { type = "item", name = "yumako-seed", quality = "normal", amount_per_second = 0.20000000298023224 },
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 5 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 0.5 },
    },
    ingredients = {
      { type = "item", name = "artificial-yumako-soil", quality = "normal", amount_per_second = 4 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "artificial-yumako-soil", quality = "normal" },
    products = {
      { type = "item", name = "artificial-yumako-soil", quality = "normal", amount_per_second = 2.5 },
    },
    ingredients = {
      { type = "item", name = "yumako-seed", quality = "normal", amount_per_second = 0.5 },
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 12.5 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 1.25 },
    },
    power_per_second = 77500,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "artificial-jellynut-soil-recycling", quality = "normal" },
    products = {
      { type = "item", name = "jellynut-seed", quality = "normal", amount_per_second = 0.20000000298023224 },
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 5 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 0.5 },
    },
    ingredients = {
      { type = "item", name = "artificial-jellynut-soil", quality = "normal", amount_per_second = 4 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "steam-condensation", quality = "normal" },
    products = {
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 90, minimum_temperature = 15, maximum_temperature = 15 },
    },
    ingredients = {
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 1000, minimum_temperature = 15, maximum_temperature = 5000 },
    },
    power_per_second = 217000,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "overgrowth-yumako-soil", quality = "normal" },
    products = {
      { type = "item", name = "overgrowth-yumako-soil", quality = "normal", amount_per_second = 0.075 },
    },
    ingredients = {
      { type = "item", name = "yumako-seed", quality = "normal", amount_per_second = 0.375 },
      { type = "item", name = "spoilage", quality = "normal", amount_per_second = 3.75 },
      { type = "item", name = "biter-egg", quality = "normal", amount_per_second = 0.75 },
      { type = "item", name = "artificial-yumako-soil", quality = "normal", amount_per_second = 0.15 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 7.5, minimum_temperature = 15, maximum_temperature = 100 },
    },
    power_per_second = 155000,
    pollution_per_second = 0.05,
  },
  {
    recipe_typed_name = { type = "recipe", name = "overgrowth-jellynut-soil", quality = "normal" },
    products = {
      { type = "item", name = "overgrowth-jellynut-soil", quality = "normal", amount_per_second = 0.075 },
    },
    ingredients = {
      { type = "item", name = "jellynut-seed", quality = "normal", amount_per_second = 0.375 },
      { type = "item", name = "spoilage", quality = "normal", amount_per_second = 3.75 },
      { type = "item", name = "biter-egg", quality = "normal", amount_per_second = 0.75 },
      { type = "item", name = "artificial-jellynut-soil", quality = "normal", amount_per_second = 0.15 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 7.5, minimum_temperature = 15, maximum_temperature = 100 },
    },
    power_per_second = 155000,
    pollution_per_second = 0.05,
  },
  {
    recipe_typed_name = { type = "recipe", name = "overgrowth-yumako-soil-recycling", quality = "normal" },
    products = {
      { type = "item", name = "artificial-yumako-soil", quality = "normal", amount_per_second = 0.4 },
      { type = "item", name = "yumako-seed", quality = "normal", amount_per_second = 1 },
      { type = "item", name = "biter-egg", quality = "normal", amount_per_second = 2 },
      { type = "item", name = "spoilage", quality = "normal", amount_per_second = 10 },
    },
    ingredients = {
      { type = "item", name = "overgrowth-yumako-soil", quality = "normal", amount_per_second = 0.8 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "acid-neutralisation", quality = "normal" },
    products = {
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 2000, minimum_temperature = 500, maximum_temperature = 500 },
    },
    ingredients = {
      { type = "item", name = "calcite", quality = "normal", amount_per_second = 0.2 },
      { type = "fluid", name = "sulfuric-acid", quality = "normal", amount_per_second = 200, minimum_temperature = 25, maximum_temperature = 25 },
    },
    power_per_second = 217000,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "biter-egg-recycling", quality = "normal" },
    products = {
      { type = "item", name = "biter-egg", quality = "normal", amount_per_second = 0.2 },
    },
    ingredients = {
      { type = "item", name = "biter-egg", quality = "normal", amount_per_second = 0.8 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "power-switch-recycling", quality = "normal" },
    products = {
      { type = "item", name = "iron-plate", quality = "normal", amount_per_second = 5 },
      { type = "item", name = "copper-cable", quality = "normal", amount_per_second = 5 },
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 2 },
    },
    ingredients = {
      { type = "item", name = "power-switch", quality = "normal", amount_per_second = 4 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "processing-unit", quality = "normal" },
    products = {
      { type = "item", name = "processing-unit", quality = "normal", amount_per_second = 0.075 },
    },
    ingredients = {
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 1.5 },
      { type = "item", name = "advanced-circuit", quality = "normal", amount_per_second = 0.15 },
      { type = "fluid", name = "sulfuric-acid", quality = "normal", amount_per_second = 0.375, minimum_temperature = 25, maximum_temperature = 25 },
    },
    power_per_second = 155000,
    pollution_per_second = 0.05,
  },
  {
    recipe_typed_name = { type = "recipe", name = "pentapod-egg-recycling", quality = "normal" },
    products = {
      { type = "item", name = "pentapod-egg", quality = "normal", amount_per_second = 0.13333333333333333 },
    },
    ingredients = {
      { type = "item", name = "pentapod-egg", quality = "normal", amount_per_second = 0.5333333333333333 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "agricultural-tower-recycling", quality = "normal" },
    products = {
      { type = "item", name = "steel-plate", quality = "normal", amount_per_second = 2 },
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 0.6 },
      { type = "item", name = "spoilage", quality = "normal", amount_per_second = 4 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 0.2 },
    },
    ingredients = {
      { type = "item", name = "agricultural-tower", quality = "normal", amount_per_second = 0.8 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
  {
    recipe_typed_name = { type = "recipe", name = "productivity-module-3", quality = "normal" },
    products = {
      { type = "item", name = "productivity-module-3", quality = "normal", amount_per_second = 0.0083333333333333321 },
    },
    ingredients = {
      { type = "item", name = "advanced-circuit", quality = "normal", amount_per_second = 0.041666666666666661 },
      { type = "item", name = "processing-unit", quality = "normal", amount_per_second = 0.041666666666666661 },
      { type = "item", name = "biter-egg", quality = "normal", amount_per_second = 0.0083333333333333321 },
      { type = "item", name = "productivity-module-2", quality = "normal", amount_per_second = 0.03333333333333333 },
    },
    power_per_second = 77500,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "agricultural-tower", quality = "normal" },
    products = {
      { type = "item", name = "agricultural-tower", quality = "normal", amount_per_second = 0.05 },
    },
    ingredients = {
      { type = "item", name = "steel-plate", quality = "normal", amount_per_second = 0.5 },
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 0.15 },
      { type = "item", name = "spoilage", quality = "normal", amount_per_second = 1 },
      { type = "item", name = "landfill", quality = "normal", amount_per_second = 0.05 },
    },
    power_per_second = 77500,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "nutrients-from-spoilage", quality = "normal" },
    products = {
      { type = "item", name = "nutrients", quality = "normal", amount_per_second = 0.375 },
    },
    ingredients = {
      { type = "item", name = "spoilage", quality = "normal", amount_per_second = 3.75 },
    },
    power_per_second = 155000,
    pollution_per_second = 0.05,
  },
  {
    recipe_typed_name = { type = "recipe", name = "beacon-recycling", quality = "normal" },
    products = {
      { type = "item", name = "electronic-circuit", quality = "normal", amount_per_second = 2.6666666666666665 },
      { type = "item", name = "advanced-circuit", quality = "normal", amount_per_second = 2.6666666666666665 },
      { type = "item", name = "steel-plate", quality = "normal", amount_per_second = 1.3333333333333333 },
      { type = "item", name = "copper-cable", quality = "normal", amount_per_second = 1.3333333333333333 },
    },
    ingredients = {
      { type = "item", name = "beacon", quality = "normal", amount_per_second = 0.5333333333333333 },
    },
    power_per_second = 186000,
    pollution_per_second = 0.03333333333333333,
  },
}

---Drive the real pump (manage/pre_solve.forwerd_solve) on the fixture and
---record the last solver call that did work.
---@param iterate_limit integer? Overrides the limit the pump passes to the solver.
---@return table solution
---@return { state: string, iteration: integer?, limit: integer }? last
local function pump(iterate_limit)
    local solution = {
        name = "limit-repair", constraints = constraints, production_lines = {},
        solver_state = "ready", solver_norm = "legacy",
    }
    local last = nil
    local saved_solve, saved_lines = lp.solve, pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return lines end
    lp.solve = function(problem, state, iteration, raw, tolerance, limit)
        limit = iterate_limit or limit
        local out_state, out_iteration, out_raw = saved_solve(problem, state, iteration, raw, tolerance, limit)
        last = { state = out_state, iteration = out_iteration, limit = limit }
        return out_state, out_iteration, out_raw
    end
    local force_data = { research_bonuses = nil }
    local ok, err = pcall(function()
        local ticks = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve(force_data, solution)
            ticks = ticks + 1
            assert(ticks <= 5000, "the pump did not settle (livelock)")
        end
    end)
    lp.solve, pre_solve.to_normalized_production_lines = saved_solve, saved_lines
    if not ok then error(err, 0) end
    return solution, last
end

local cases = {}

local TOLERANCE, LIMIT = 1e-7, 600

---min a + b + 10·z  subject to  a + z = 2,  a - b = 0,  all >= 0.
---Optimum: a = b = 2, z = 0, with duals y = (2, -1) and reduced cost 8 on z.
---@return Problem
local function tiny_problem()
    local p = pg.new("limit-repair-tiny")
    p:add_objective("a", 1, true)
    p:add_objective("b", 1, true)
    p:add_objective("z", 10, false)
    p:add_equivalence_constraint("r1", 2)
    p:add_equivalence_constraint("r2", 0)
    p:add_subject_term("a", "r1", 1)
    p:add_subject_term("z", "r1", 1)
    p:add_subject_term("a", "r2", 1)
    p:add_subject_term("b", "r2", -1)
    return p
end

---The state a stalled solve is in: dual feasible, complementary to 1e-11, and
---A·x = b missed by `off` on `a`. `z` is the dual-certified zero (reduced cost
---8 against a value of `z_value`).
---@param off number
---@param z_value number
---@return PackedVariables
local function stalled_iterate(off, z_value)
    return {
        x = { a = 2 + off, b = 2, z = z_value },
        y = { r1 = 2, r2 = -1 },
        s = { a = 1e-12, b = 1e-12, z = 8 },
    }
end

table.insert(cases, {
    name = "at the limit, a dual-optimal iterate with a primal residual is purified and finishes",
    run = function()
        local state, iteration, vars = lp.solve(tiny_problem(), "calculating", LIMIT,
            stalled_iterate(1e-4, 1e-12), TOLERANCE, LIMIT)
        harness.assert_eq(state, "finished", "solver_state")
        harness.assert_eq(iteration, LIMIT, "iteration")
        harness.assert_near(vars.x.a, 2, 1e-9, "a re-balanced onto a + z = 2")
        harness.assert_near(vars.x.b, 2, 1e-9, "b re-balanced onto a - b = 0")
        harness.assert_eq(vars.x.z, 0, "the certified zero is exactly 0")
    end,
})

table.insert(cases, {
    name = "before the limit the same iterate is not touched: the solve goes on",
    run = function()
        local state, iteration = lp.solve(tiny_problem(), "calculating", LIMIT - 1,
            stalled_iterate(1e-4, 1e-12), TOLERANCE, LIMIT)
        harness.assert_eq(state, "calculating", "solver_state")
        harness.assert_eq(iteration, LIMIT, "iteration")
    end,
})

table.insert(cases, {
    name = "at the limit, an iterate that is not dual-optimal ends unfinished",
    run = function()
        local vars = stalled_iterate(1e-4, 1e-12)
        vars.y.r1 = 1.5 -- dual residual 0.5 on a and on z
        local state, _, out = lp.solve(tiny_problem(), "calculating", LIMIT, vars, TOLERANCE, LIMIT)
        harness.assert_eq(state, "unfinished", "solver_state")
        harness.assert_eq(out, nil, "no variables are handed back")
    end,
})

table.insert(cases, {
    name = "at the limit, an iterate the purification cannot repair ends unfinished",
    run = function()
        -- With z already at 0 there is no certified zero to snap, so the
        -- purification has nothing to re-project around and returns the
        -- iterate as it is: the residual stays, and so does the verdict.
        local state, _, out = lp.solve(tiny_problem(), "calculating", LIMIT,
            stalled_iterate(1e-4, 0), TOLERANCE, LIMIT)
        harness.assert_eq(state, "unfinished", "solver_state")
        harness.assert_eq(out, nil, "no variables are handed back")
    end,
})

table.insert(cases, {
    name = "explorer capture that stalls on the primal residual finishes (repaired at the limit where it stalls)",
    run = function()
        local solution = pump()
        harness.assert_eq(solution.solver_state, "finished", "solver_state")

        local machines, target = 0, 0
        for key, primal in pairs(solution.problem.primals) do
            if primal.kind == "recipe" then
                machines = machines + (solution.raw_variables.x[key] or 0)
            end
        end
        for _, line in ipairs(lines) do
            if line.recipe_typed_name.name == "overgrowth-jellynut-soil" then
                local key = "recipe/overgrowth-jellynut-soil/normal"
                for _, product in ipairs(line.products) do
                    if product.name == "overgrowth-jellynut-soil" then
                        target = target + product.amount_per_second * (solution.raw_variables.x[key] or 0)
                    end
                end
            end
        end
        harness.assert_near(target, 1, 1e-6, "the target is made at the requested rate")
        harness.assert_near(machines, 65.9333, 1e-3, "machines in the plan")
    end,
})

table.insert(cases, {
    name = "explorer capture cut off after ten iterations still ends unfinished",
    run = function()
        -- Ten iterations in, the gap is far over the tolerance. The repair is
        -- for a stalled primal residual only and must not turn this into a plan.
        local solution, last = pump(10)
        harness.assert_eq(solution.solver_state, "unfinished", "solver_state")
        harness.assert_eq(last and last.iteration, 10, "stopped at the limit")
        harness.assert_eq(solution.raw_variables, nil, "no variables are handed back")
    end,
})

return cases
