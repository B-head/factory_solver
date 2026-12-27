-- Solution.surplus_allowed (manage/pre_solve.lua apply_surplus_allowed): the
-- player's "this material may be left over" marker, driven through the tick
-- pump headless.
--
-- What the marker is for (docs/research/surplus-vs-machines.md): the essential
-- norm prices an avoidable surplus at 65,536 machines a unit, so a plan grows
-- by any factor to use a by-product up. A marked material's dump costs
-- pre_solve.surplus_allowance[norm] instead (under "essential" the price of a
-- raw input, a sixteenth of a machine a unit; docs/research/marker-price.md).
-- This file pins:
--
--   * the default plan is scaled up to use the by-product, the marked plan lets
--     it out, and only the marked material's dump price differs;
--   * a marked material is still used where that saves machines, and not where
--     it only costs them;
--   * taking the marker off gives the default plan back (the marker never
--     writes into the classification kept on the solution);
--   * the marker works on a norm without a classification ("legacy");
--   * the known cost of the marker: an UNMARKED surplus is turned into the
--     marked one when that is cheaper than letting it out, which can make the
--     plan larger than the default one;
--   * the plan without the marker is solved next to the marked one once that has
--     settled (Solution.surplus_baseline), across a save and a load too, and
--     what the comparison makes of the pair (manage/report.lua compare_with_surplus_baseline).
--
-- forwerd_solve is headless-safe except for the production-line normalizer
-- (prototype reads), so the pump stubs pre_solve.to_normalized_production_lines
-- to hand back the fixture lines (as lp_essential_state_machine.lua does).

local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"
local report = require "manage/report"
local save = require "manage/save"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local ELASTIC = create_problem.elastic_cost
local ALLOWED = pre_solve.surplus_allowance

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

        -- Marked, the same unit weighs a sixteenth of a machine: r_t alone
        -- makes the target.
        local marked = new_solution(byproduct_lines(1000), "essential", { typed("J") })
        pump(marked)
        harness.assert_eq(dump_price(marked, "J"), ALLOWED.essential, "marked dump price of J")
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
    name = "surplus allowed: a marked material is still used where that saves machines",
    run = function()
        -- One machine of r_j turns a unit of J into the T that a machine of r_t
        -- would make: using the J up is the smaller plan at any dump price, so
        -- the marker changes nothing here.
        local marked = new_solution(byproduct_lines(1), "essential", { typed("J") })
        pump(marked)
        harness.assert_eq(dump_price(marked, "J"), ALLOWED.essential, "marked dump price of J")
        harness.assert_near(value(marked, "recipe/r_j/normal"), 0.5, 1e-4, "the by-product is used")
        harness.assert_near(dumped(marked, "J"), 0, 1e-5, "nothing is let out")
    end,
})

table.insert(cases, {
    name = "surplus allowed: a marked material is not used up where that only costs machines",
    run = function()
        -- Two machines of r_j for a unit of J: using it up takes 1.5 machines
        -- where r_t alone takes 1. Unmarked, the J is used up all the same.
        -- Marked, half a machine is more than the marked dump and the raw
        -- input weigh together (3/16 of a machine), and r_j stays off. Under
        -- the price of before 2026-12-28 (sixty-four machines a unit) it ran.
        local plain = new_solution(byproduct_lines(2), "essential")
        pump(plain)
        harness.assert_near(value(plain, "recipe/r_j/normal"), 1, 1e-4, "unmarked: the by-product is used")
        local marked = new_solution(byproduct_lines(2), "essential", { typed("J") })
        pump(marked)
        harness.assert_near(value(marked, "recipe/r_j/normal"), 0, 1e-2, "marked: the recipe stays off")
        harness.assert_near(dumped(marked, "J"), 1, 1e-4, "marked: the by-product is let out")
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
        harness.assert_eq(dump_price(marked, "J"), ALLOWED.legacy, "marked dump price of J")
        harness.assert_true(dump_price(plain, "J") > ALLOWED.legacy, "the unmarked dump costs more")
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

---Drive the baseline of a settled solution to its end, as on_tick does.
---@param solution table
---@return table baseline
local function pump_baseline(solution)
    local baseline = assert(pre_solve.surplus_baseline_need(solution), "a settled marked solution wants a baseline")
    baseline.fixture_lines = solution.fixture_lines
    harness.assert_true(not pre_solve.settle_surplus_baseline(baseline), "not settled before it is solved")
    pump(baseline)
    harness.assert_true(pre_solve.settle_surplus_baseline(baseline), "settled")
    return baseline
end

table.insert(cases, {
    name = "surplus allowed: the baseline is the plan without the marker, stripped to its counts",
    run = function()
        for _, norm in ipairs({ "essential", "legacy" }) do
            local plain = new_solution(byproduct_lines(1000), norm)
            pump(plain)
            harness.assert_eq(pre_solve.surplus_baseline_need(plain), nil, "no marker, no baseline")

            local marked = new_solution(byproduct_lines(1000), norm, { typed("J") })
            pump(marked)
            local baseline = pump_baseline(marked)
            harness.assert_eq(marked.surplus_baseline, baseline, "kept on the solution")
            harness.assert_eq(pre_solve.surplus_baseline_need(marked), nil, "solved once")
            for name, count in pairs(plain.quantity_of_machines_required) do
                harness.assert_near(baseline.quantity_of_machines_required[name], count, 1e-3 * (1 + count),
                    norm .. ": same count as the unmarked solution: " .. name)
            end
            harness.assert_eq(baseline.problem, nil, "no Problem kept")
            harness.assert_eq(baseline.raw_variables, nil, "no packed variables kept")
            harness.assert_eq(baseline.essential, nil, "no classification kept")

            -- The marked plan itself is untouched by the second solve.
            harness.assert_near(dumped(marked, "J"), 1, 1e-3, norm .. ": the marked plan still lets J out")
        end
    end,
})

table.insert(cases, {
    name = "surplus allowed: honors_surplus_allowed names exactly the norms the marker changes the plan of",
    run = function()
        for _, norm in ipairs({ "l1", "l2", "l2_baseline", "linf", "legacy", "batch", "smart", "essential" }) do
            local marked = new_solution(byproduct_lines(1000), norm, { typed("J") })
            pump(marked)
            local let_out = dumped(marked, "J") > 0.5
            harness.assert_eq(pre_solve.honors_surplus_allowed(marked), let_out, norm .. ": the marked J is let out")
            harness.assert_eq(pre_solve.surplus_baseline_need(marked) ~= nil, let_out, norm .. ": a baseline to compare with")
            if not let_out then
                harness.assert_eq(report.compare_with_surplus_baseline({}, marked).status, "unsupported", norm .. ": and it is said so")
            end
        end
    end,
})

table.insert(cases, {
    name = "surplus allowed: the next solve of the solution drops the baseline, a frozen solution has none",
    run = function()
        local solution = new_solution(byproduct_lines(1000), "essential", { typed("J") })
        pump(solution)
        pump_baseline(solution)
        solution.constraints[1].limit_amount_per_second = 2
        solution.solver_state = "ready"
        pump(solution)
        harness.assert_eq(solution.surplus_baseline, nil, "stale baseline dropped")
        local baseline = pump_baseline(solution)
        harness.assert_near(baseline.quantity_of_machines_required["recipe/r_j/normal"], 1000, 0.1, "solved for the new target")

        solution.surplus_baseline = nil
        solution.solver_state = "freeze"
        harness.assert_eq(pre_solve.surplus_baseline_need(solution), nil, "frozen: no baseline")
        harness.assert_eq(report.compare_with_surplus_baseline({}, solution), nil, "frozen: no comparison")
    end,
})

table.insert(cases, {
    name = "surplus allowed: save.set_surplus_allowed adds, removes and never leaves an empty list",
    run = function()
        local solution = { solver_state = "finished" }
        local steam = { type = "fluid", name = "steam", quality = "normal", minimum_temperature = 165, maximum_temperature = 165 }
        local hot = { type = "fluid", name = "steam", quality = "normal", minimum_temperature = 500, maximum_temperature = 500 }
        save.set_surplus_allowed(solution, typed("J"), false)
        harness.assert_eq(solution.surplus_allowed, nil, "removing from nothing")
        harness.assert_eq(solution.solver_state, "finished", "no change, no solve")
        save.set_surplus_allowed(solution, typed("J"), true)
        save.set_surplus_allowed(solution, typed("J"), true)
        save.set_surplus_allowed(solution, steam, true)
        harness.assert_eq(#solution.surplus_allowed, 2, "each material once")
        harness.assert_true(solution.surplus_allowed[2] ~= steam, "a copy is stored")
        harness.assert_eq(solution.solver_state, "ready", "a change re-arms the solve")
        harness.assert_true(save.is_surplus_allowed(solution, steam), "steam at 165 is allowed")
        harness.assert_true(not save.is_surplus_allowed(solution, hot), "steam at 500 is another row")
        save.set_surplus_allowed(solution, typed("J"), false)
        save.set_surplus_allowed(solution, steam, false)
        harness.assert_eq(solution.surplus_allowed, nil, "the last one leaves nil")
    end,
})

table.insert(cases, {
    name = "surplus allowed: a save and a load before every tick of the baseline solve change nothing",
    run = function()
        ---Plain data only, sharing nothing with the original.
        local function copy(v)
            if type(v) ~= "table" then
                local kind = type(v)
                assert(kind == "number" or kind == "string" or kind == "boolean", kind .. " in a saved solution")
                return v
            end
            local out = {}
            for k, child in pairs(v) do out[k] = copy(child) end
            return out
        end

        for _, norm in ipairs({ "legacy", "essential" }) do
            local whole = new_solution(byproduct_lines(1000), norm, { typed("J") })
            pump(whole)
            local expected = pump_baseline(whole).quantity_of_machines_required

            local solution = new_solution(byproduct_lines(1000), norm, { typed("J") })
            pump(solution)
            local lines = solution.fixture_lines
            local saved = pre_solve.to_normalized_production_lines
            pre_solve.to_normalized_production_lines = function() return lines end
            local ok, err = pcall(function()
                local ticks = 0
                while true do
                    -- on_load's part: the metatables of the solution and of its baseline.
                    solution = copy(solution)
                    ---@type table
                    local force_data = { solutions = { [solution.name] = solution } }
                    save.resetup_force_data_metatable(force_data)
                    local baseline = pre_solve.surplus_baseline_need(solution)
                    if not baseline then break end
                    pre_solve.forwerd_solve(force_data, baseline)
                    pre_solve.settle_surplus_baseline(baseline)
                    ticks = ticks + 1
                    assert(ticks <= 5000, "livelock")
                end
                harness.assert_true(ticks > 10, "saved while the baseline was in flight, " .. norm)
            end)
            pre_solve.to_normalized_production_lines = saved
            if not ok then error(err, 0) end

            harness.assert_eq(solution.surplus_baseline.solver_state, "finished", "solver_state, " .. norm)
            for name, count in pairs(expected) do
                harness.assert_eq(solution.surplus_baseline.quantity_of_machines_required[name], count,
                    name .. " is bit-identical, " .. norm)
            end
        end
    end,
})

table.insert(cases, {
    name = "surplus allowed: the comparison lists what changed, the marked material first",
    run = function()
        -- The report's own totals read prototypes; hand it the figures instead.
        local solution = { solver_state = "finished", surplus_allowed = { typed("J") } }
        local baseline = { solver_state = "calculating" }
        local books = {
            [baseline] = { machines = 10, power = 100, J = 0, T = 5, same = 3, ore = -10, gone = 2, residue = 2e-6 },
            [solution] = { machines = 4, power = 120, J = 1, T = 2, same = 3.001, ore = -4, gone = 0, residue = 5e-5 },
        }
        local saved = { report.get_total_amounts, report.get_total_machines, report.get_total_power }
        report.get_total_amounts = function(_, s)
            local items = {}
            for name, amount in pairs(books[s]) do
                if name ~= "machines" and name ~= "power" then
                    items[key(name)] = { typed_name = typed(name), amount_per_second = amount, gross_per_second = math.max(1, math.abs(amount)) }
                end
            end
            return items, {}, {}
        end
        report.get_total_machines = function(s) return books[s].machines end
        report.get_total_power = function(_, s) return books[s].power end
        local ok, err = pcall(function()
            harness.assert_eq(report.compare_with_surplus_baseline({}, solution).status, "calculating", "no baseline yet")
            solution.surplus_baseline = baseline
            harness.assert_eq(report.compare_with_surplus_baseline({}, solution).status, "calculating", "baseline in flight")
            baseline.solver_state = "singular"
            harness.assert_eq(report.compare_with_surplus_baseline({}, solution).status, "failed", "baseline without a plan")
            baseline.solver_state = "finished"

            local comparison = assert(report.compare_with_surplus_baseline({}, solution))
            harness.assert_eq(comparison.status, "ready", "status")
            harness.assert_eq(comparison.is_larger, false, "fewer machines")
            local names = {}
            for i, flow in ipairs(comparison.products) do names[i] = flow.typed_name.name end
            harness.assert_eq(table.concat(names, " "), "J gone T", "marked first, then by size of the change; 'same' and the solver's residue left out")
            harness.assert_eq(#comparison.ingredients, 1, "one ingredient changed")
            harness.assert_eq(comparison.ingredients[1].before, 10, "an ingredient reads as a positive amount")
            harness.assert_eq(comparison.ingredients[1].after, 4, "after")

            books[solution].machines = 10.5
            harness.assert_eq(report.compare_with_surplus_baseline({}, solution).is_larger, true, "more machines")
        end)
        report.get_total_amounts, report.get_total_machines, report.get_total_power = saved[1], saved[2], saved[3]
        if not ok then error(err, 0) end
    end,
})

return cases
