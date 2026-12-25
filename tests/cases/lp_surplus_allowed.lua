-- Solution.surplus_allowed (manage/pre_solve.lua apply_surplus_allowed): the
-- player's "this material may be left over" marker, driven through the tick
-- pump headless.
--
-- What the marker is for (docs/research/surplus-vs-machines.md): the essential
-- norm prices an avoidable surplus at 65,536 machines a unit, so a plan grows
-- by any factor to use a by-product up. A marked material's dump costs
-- pre_solve.surplus_allowance.cost instead (1 a unit, sixty-four machines), the
-- price of a dump the line set cannot avoid. This file pins:
--
--   * the default plan is scaled up to use the by-product, the marked plan lets
--     it out, and only the marked material's dump price differs;
--   * a marked material is still used where that takes few machines;
--   * taking the marker off gives the default plan back (the marker never
--     writes into the classification kept on the solution);
--   * the marker works on a norm without a classification ("legacy");
--   * the known cost of the marker: an UNMARKED surplus is turned into the
--     marked one when that is cheaper than letting it out, which can make the
--     plan larger than the default one.
--
-- forwerd_solve is headless-safe except for the production-line normalizer
-- (prototype reads), so the pump stubs pre_solve.to_normalized_production_lines
-- to hand back the fixture lines (as lp_essential_state_machine.lua does).

local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local ELASTIC = create_problem.elastic_cost
local ALLOWED = pre_solve.surplus_allowance.cost

local cases = {}

local function key(name) return "item/" .. name .. "/normal" end

---@param name string
---@return TypedName
local function typed(name) return { type = "item", name = name, quality = "normal" } end

---@param lines NormalizedProductionLine[]
---@param norm string
---@param allowed TypedName[]?
---@return table solution A fresh Solution making one T a second, armed for the pump.
local function new_solution(lines, norm, allowed)
    return {
        name = "surplus-allowed",
        constraints = { { type = "item", name = "T", quality = "normal",
            limit_type = "equal", limit_amount_per_second = 1 } },
        production_lines = {},
        solver_state = "ready",
        solver_norm = norm,
        surplus_allowed = allowed,
        fixture_lines = lines,
    }
end

---Call forwerd_solve as the on_tick pump does until the solution settles.
---@param solution table
local function pump(solution)
    local force_data = { research_bonuses = nil }
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return solution.fixture_lines end
    local ok, err = pcall(function()
        local ticks = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve(force_data, solution)
            ticks = ticks + 1
            assert(ticks <= 5000, "pump did not settle after " .. ticks .. " ticks (livelock)")
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then error(err, 0) end
    harness.assert_eq(solution.solver_state, "finished", "solver_state")
end

---@param solution table
---@param name string Variable key.
---@return number
local function value(solution, name)
    return assert(solution.raw_variables, "expected packed variables").x[name] or 0
end

---@param solution table
---@param name string Item name.
---@return number cost Cost of the item's dump escape.
local function dump_price(solution, name)
    local variable = vk.surplus_sink(key(name))
    return assert(solution.problem.primals[variable], "no variable " .. variable).cost
end

---@param solution table
---@param name string Item name.
---@return number
local function dumped(solution, name)
    return value(solution, vk.surplus_sink(key(name)))
end

---One T comes with one by-product J. The only recipe that uses J turns it into
---T, `per_unit` machines for a unit a second.
---@param per_unit number Machines of r_j that use up one J a second.
---@return NormalizedProductionLine[]
local function byproduct_lines(per_unit)
    return {
        line("r_t", { item("T", 1), item("J", 1) }, { item("raw", 1) }),
        line("r_j", { item("T", 1 / per_unit) }, { item("J", 1 / per_unit) }),
    }
end

table.insert(cases, {
    name = "surplus allowed: the default plan is scaled up to use a by-product, the marked plan lets it out",
    run = function()
        -- Using the J up takes 500 machines next to half a machine of r_t.
        -- Unmarked, a unit of J let out weighs 65,536 machines: the 500 run.
        local plain = new_solution(byproduct_lines(1000), "essential")
        pump(plain)
        harness.assert_eq(dump_price(plain, "J"), ELASTIC, "unmarked dump price of J")
        harness.assert_near(value(plain, "recipe/r_j/normal"), 500, 0.05, "the slow recipe runs")
        harness.assert_near(dumped(plain, "J"), 0, 1e-5, "nothing is let out")

        -- Marked, the same unit weighs 64 machines: r_t alone makes the target.
        local marked = new_solution(byproduct_lines(1000), "essential", { typed("J") })
        pump(marked)
        harness.assert_eq(dump_price(marked, "J"), ALLOWED, "marked dump price of J")
        for name, primal in pairs(plain.problem.primals) do
            if name ~= vk.surplus_sink(key("J")) then
                harness.assert_eq(marked.problem.primals[name].cost, primal.cost, "no other price moves: " .. name)
            end
        end
        harness.assert_near(value(marked, "recipe/r_t/normal"), 1, 1e-4, "the target is made directly")
        harness.assert_near(value(marked, "recipe/r_j/normal"), 0, 1e-2, "the slow recipe stays off")
        harness.assert_near(dumped(marked, "J"), 1, 1e-4, "the by-product is let out")
    end,
})

table.insert(cases, {
    name = "surplus allowed: a marked material is still used where that takes few machines",
    run = function()
        -- One machine of r_j uses a unit of J: cheaper than the 64 the marked
        -- dump weighs, so the marker changes nothing here.
        local marked = new_solution(byproduct_lines(1), "essential", { typed("J") })
        pump(marked)
        harness.assert_eq(dump_price(marked, "J"), ALLOWED, "marked dump price of J")
        harness.assert_near(value(marked, "recipe/r_j/normal"), 0.5, 1e-4, "the by-product is used")
        harness.assert_near(dumped(marked, "J"), 0, 1e-5, "nothing is let out")
    end,
})

table.insert(cases, {
    name = "surplus allowed: taking the marker off gives the default plan back",
    run = function()
        local solution = new_solution(byproduct_lines(1000), "essential", { typed("J") })
        pump(solution)
        harness.assert_near(dumped(solution, "J"), 1, 1e-4, "marked: the by-product is let out")

        -- The classification stays on the solution across the edit; the
        -- marker's price must not have been written into it.
        solution.surplus_allowed = nil
        solution.solver_state = "ready"
        pump(solution)
        harness.assert_eq(dump_price(solution, "J"), ELASTIC, "dump price of J after the marker is gone")
        harness.assert_near(value(solution, "recipe/r_j/normal"), 500, 0.05, "the slow recipe runs again")
        harness.assert_near(dumped(solution, "J"), 0, 1e-5, "nothing is let out")
    end,
})

table.insert(cases, {
    name = "surplus allowed: an empty list is no marker",
    run = function()
        local solution = new_solution(byproduct_lines(1000), "essential", {})
        pump(solution)
        harness.assert_eq(dump_price(solution, "J"), ELASTIC, "dump price of J")
        harness.assert_near(dumped(solution, "J"), 0, 1e-5, "nothing is let out")
    end,
})

table.insert(cases, {
    name = "surplus allowed: the marker prices the dump on the legacy norm too",
    run = function()
        local plain = new_solution(byproduct_lines(1000), "legacy")
        pump(plain)
        local marked = new_solution(byproduct_lines(1000), "legacy", { typed("J") })
        pump(marked)
        harness.assert_eq(dump_price(marked, "J"), ALLOWED, "marked dump price of J")
        harness.assert_true(dump_price(plain, "J") > ALLOWED, "the unmarked dump costs more")
        harness.assert_near(value(marked, "recipe/r_t/normal"), 1, 1e-4, "the target is made directly")
        harness.assert_near(dumped(marked, "J"), 1, 1e-4, "the by-product is let out")
    end,
})

table.insert(cases, {
    name = "surplus allowed: an unmarked surplus is turned into the marked one (the plan can grow)",
    run = function()
        -- T comes with one B. B can be turned into J at 100 machines a unit,
        -- and J into T at a million machines a unit, so both are surpluses the
        -- set could use up, at a price nobody pays: the default plan lets the B
        -- out (65,536 machines' worth) with one machine running.
        local function lines()
            return {
                line("r_t", { item("T", 1), item("B", 1) }, { item("raw", 1) }),
                line("r_b", { item("J", 0.01) }, { item("B", 0.01) }),
                line("r_j", { item("T", 1e-6) }, { item("J", 1e-6) }),
            }
        end
        local plain = new_solution(lines(), "essential")
        pump(plain)
        harness.assert_eq(dump_price(plain, "B"), ELASTIC, "unmarked dump price of B")
        harness.assert_eq(dump_price(plain, "J"), ELASTIC, "unmarked dump price of J")
        harness.assert_near(dumped(plain, "B"), 1, 1e-3, "default: the B is let out")
        harness.assert_near(value(plain, "recipe/r_b/normal"), 0, 1e-2, "default: nothing turns B into J")

        -- With J marked, 100 machines turn the B into a surplus that weighs
        -- 64: the plan is a hundred times larger than the default one. The
        -- marker says "J may be left over"; it does not say "B may".
        local marked = new_solution(lines(), "essential", { typed("J") })
        pump(marked)
        harness.assert_eq(dump_price(marked, "B"), ELASTIC, "B stays unmarked")
        harness.assert_near(value(marked, "recipe/r_b/normal"), 100, 0.05, "marked: 100 machines turn B into J")
        harness.assert_near(dumped(marked, "B"), 0, 1e-4, "marked: no B is let out")
        harness.assert_near(dumped(marked, "J"), 1, 1e-3, "marked: the J is let out instead")
    end,
})

return cases
