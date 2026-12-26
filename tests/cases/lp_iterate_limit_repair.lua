-- A solve that runs out of iterations with only the primal residual left over
-- the tolerance, and the repair linear_programming.solve tries at that point.
--
-- The fixture is a chain-explorer capture, unedited (Space Age, all technologies,
-- seed 83, mode cycle / init scc, 24 hops, target trapdown: one
-- overgrowth-jellynut-soil per second through the Gleba egg / soil loops; 21
-- recipes). It was generated on 2026-12-25 as part of a set the solver norms
-- had not been tuned on. Under the default ("legacy") costs the baseline solve
-- has its dual residual at 1e-18 and its gap at 4e-12 by iteration 100, while
-- the relative primal residual stays near 1e-6 (tolerance 1e-7) up to the limit
-- of 600: the solution ended "unfinished" and showed no plan. The plan is
-- unremarkable -- 65.9 machines, the largest recipe at 102.
--
-- At the limit the solver now runs the zero purification a finished solve gets;
-- its re-projection brings the residual to 4e-8 and the solve finishes.
-- See the comment at the iterate limit in solver/linear_programming.lua.

local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local pre_solve = require "manage/pre_solve"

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

table.insert(cases, {
    name = "a solve stalled on the primal residual alone is repaired at the iterate limit",
    run = function()
        local solution, last = pump()
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        -- The fixture is only worth keeping while it takes this path: a solve
        -- that finishes before the limit would pass without testing anything.
        harness.assert_eq(last and last.iteration, last and last.limit, "finished AT the limit")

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
    name = "an iterate that is not optimal yet is not repaired: the limit still ends unfinished",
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
