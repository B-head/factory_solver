-- Solution.purchase_allowed (manage/pre_solve.lua apply_purchase_allowed): the
-- player's "this material may be bought" marker, driven through the tick pump
-- headless. The mirror of lp_surplus_allowed.lua.
--
-- What the marker is for (docs/research/purchase-marker.md): a line that waits
-- for an input the line set also makes stands still under the essential norm,
-- because bringing such an input in costs 64 times what leaving its other
-- ingredients over does. A marked material can be brought in for
-- pre_solve.purchase_allowance instead. This file pins:
--
--   * the line that stood still runs, on the bought input, and nothing but the
--     marked material's import changes in the build;
--   * under "essential" a marked material is bought, at the price of a raw
--     input, unless making it is cheaper than a raw unit; under "legacy" it is
--     still made where that takes few machines, and bought where it takes many;
--   * a marked target is still made or used, not bought and let out;
--   * taking the marker off gives the default plan back;
--   * the plan is compared with the one without either marker, and more machines
--     are no warning then;
--   * which slot a marker belongs to when fluids come at temperatures, and which
--     materials are offered.
--
-- The share string and the widgets are covered in the game (the smoke fixture
-- purchase_allowed, tests/gui/purchase_allowed.lua).

local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local report = require "manage/report"
local save = require "manage/save"
local tn = require "manage/typed_name"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local ALLOWED = pre_solve.purchase_allowance.essential
local NORMS = { "essential", "legacy" }

local cases = {}

local function key(name) return "item/" .. name .. "/normal" end

---@param name string
---@return TypedName
local function typed(name) return { type = "item", name = name, quality = "normal" } end

---@param name string
---@param low number
---@param high number
---@return TypedName
local function fluid(name, low, high)
    return { type = "fluid", name = name, quality = "normal", minimum_temperature = low, maximum_temperature = high }
end

---@param lines NormalizedProductionLine[]
---@param norm string
---@param target string Item name, 1 per second.
---@param allowed TypedName[]?
---@return table solution A fresh Solution armed for the pump.
local function new_solution(lines, norm, target, allowed)
    return {
        name = "purchase-allowed",
        constraints = { { type = "item", name = target, quality = "normal",
            limit_type = "lower", limit_amount_per_second = 1 } },
        production_lines = {},
        solver_state = "ready",
        solver_norm = norm,
        purchase_allowed = allowed,
        fixture_lines = lines,
    }
end

---Run `fn` with the production-line normalizer (prototype reads) handing back
---`lines`.
---@param lines NormalizedProductionLine[]
---@param fn fun()
local function with_lines(lines, fn)
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return lines end
    local ok, err = pcall(fn)
    pre_solve.to_normalized_production_lines = saved
    if not ok then error(err, 0) end
end

---Call forwerd_solve as the on_tick pump does until the solution settles.
---@param solution table
local function pump(solution)
    with_lines(solution.fixture_lines, function()
        local ticks = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            ticks = ticks + 1
            assert(ticks <= 5000, "pump did not settle after " .. ticks .. " ticks (livelock)")
        end
    end)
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
---@return number
local function bought(solution, name)
    return value(solution, vk.initial_source(key(name))) + value(solution, vk.shortage_source(key(name)))
end

---The maintainer's plutonium plan in small. The target is the ore; `r_mid` works
---its product on, but takes a solvent S of which `r_end` gives only half back,
---so the pair cannot run without S from outside.
---@return NormalizedProductionLine[]
local function solvent_lines()
    return {
        line("r_ore", { item("mid", 1) }, { item("ore", 1) }),
        line("r_mid", { item("rich", 1) }, { item("mid", 1), item("S", 1) }),
        line("r_end", { item("sample", 1), item("S", 0.5) }, { item("rich", 1) }),
    }
end

---T from one P; the line that makes P gives `rate` a second per machine.
---@param rate number
---@return NormalizedProductionLine[]
local function made_lines(rate)
    return {
        line("r_t", { item("T", 1) }, { item("P", 1) }),
        line("r_p", { item("P", rate) }, { item("raw", rate) }),
    }
end

table.insert(cases, {
    name = "purchase allowed: a line that waits for a bought input runs once buying it is allowed",
    run = function()
        local plain = new_solution(solvent_lines(), "essential", "ore")
        pump(plain)
        harness.assert_near(value(plain, "recipe/r_mid/normal"), 0, 1e-4, "default: the line stands still")
        harness.assert_near(value(plain, vk.surplus_sink(key("mid"))), 1, 1e-3, "default: its other ingredient is left over")

        local marked = new_solution(solvent_lines(), "essential", "ore", { typed("S") })
        pump(marked)
        harness.assert_near(value(marked, "recipe/r_mid/normal"), 1, 1e-3, "marked: it runs")
        harness.assert_near(value(marked, "recipe/r_end/normal"), 1, 1e-3, "marked: and so does the next one")
        harness.assert_near(bought(marked, "S"), 0.5, 1e-3, "marked: what the pair does not give back is bought")

        local import = vk.initial_source(key("S"))
        harness.assert_eq(marked.problem.primals[import].cost, ALLOWED, "price of the marked import")
        harness.assert_eq(marked.problem.primals[vk.shortage_source(key("S"))], nil, "in place of the penalised one")
        for name, primal in pairs(marked.problem.primals) do
            if name ~= import then
                harness.assert_eq(assert(plain.problem.primals[name], "only in the marked build: " .. name).cost, primal.cost,
                    "no other price moves: " .. name)
            end
        end
    end,
})

table.insert(cases, {
    name = "purchase allowed: essential buys a marked material unless making it beats a raw input, legacy makes it where that takes few machines",
    run = function()
        -- "essential": a marked import costs what a raw input does (2^-10). Making
        -- P takes a raw unit and a machine a unit besides, so P is bought.
        local bought_instead = new_solution(made_lines(1), "essential", "T", { typed("P") })
        pump(bought_instead)
        harness.assert_near(value(bought_instead, "recipe/r_p/normal"), 0, 1e-3, "essential: the line that makes P stops")
        harness.assert_near(bought(bought_instead, "P"), 1, 1e-3, "essential: P is bought")

        -- Two P from one raw unit, a thousand a second per machine: half a raw
        -- unit and a thousandth of a machine a unit are cheaper than the import.
        local cheaper = {
            line("r_t", { item("T", 1) }, { item("P", 1) }),
            line("r_p", { item("P", 1000) }, { item("raw", 500) }),
        }
        local made = new_solution(cheaper, "essential", "T", { typed("P") })
        pump(made)
        harness.assert_near(value(made, "recipe/r_p/normal"), 0.001, 1e-5, "essential: P is made where that beats a raw unit")
        harness.assert_near(bought(made, "P"), 0, 1e-4, "essential: none is bought")

        -- "legacy": one raw unit and one machine a unit are cheaper than a marked
        -- import (16 there, with raw input at 1).
        local cheap = new_solution(made_lines(1), "legacy", "T", { typed("P") })
        pump(cheap)
        harness.assert_near(value(cheap, "recipe/r_p/normal"), 1, 1e-3, "legacy: P is made")
        harness.assert_near(bought(cheap, "P"), 0, 1e-4, "legacy: none is bought")

        for _, norm in ipairs(NORMS) do
            -- Ten thousand machines a unit: without the marker they run, since the
            -- recipes can make P and neither norm lets it in. With it P is bought.
            local plain = new_solution(made_lines(0.0001), norm, "T")
            pump(plain)
            harness.assert_near(value(plain, "recipe/r_p/normal"), 10000, 10, norm .. ": default: P is made whatever it takes")
            local dear = new_solution(made_lines(0.0001), norm, "T", { typed("P") })
            pump(dear)
            harness.assert_near(value(dear, "recipe/r_p/normal"), 0, 0.5, norm .. ": marked: the slow line stops")
            harness.assert_near(bought(dear, "P"), 1, 1e-3, norm .. ": marked: P is bought")
        end
    end,
})

table.insert(cases, {
    name = "purchase allowed: a marked target is not bought and let out again",
    run = function()
        -- P is both the target and an ingredient. Its |limit| row counts an
        -- import as delivery, so buying it would meet the target with nothing
        -- running at all.
        local solution = new_solution(made_lines(0.001), "essential", "P", { typed("P") })
        pump(solution)
        local running = value(solution, "recipe/r_p/normal") * 0.001 + value(solution, "recipe/r_t/normal")
        harness.assert_true(running > 0.99, "the target is made or used by a line: " .. running)
    end,
})

table.insert(cases, {
    name = "purchase allowed: taking the marker off gives the default plan back, an empty list is no marker",
    run = function()
        local solution = new_solution(made_lines(0.001), "essential", "T", { typed("P") })
        pump(solution)
        harness.assert_near(bought(solution, "P"), 1, 1e-3, "marked: P is bought")
        for _, list in ipairs({ false, {} }) do
            -- The classification stays on the solution across the edit; the
            -- hatch the marker opened must not have been opened in it.
            solution.purchase_allowed = list or nil
            solution.solver_state = "ready"
            pump(solution)
            harness.assert_near(value(solution, "recipe/r_p/normal"), 1000, 1, "P is made again")
            harness.assert_eq(solution.problem.primals[vk.initial_source(key("P"))], nil, "no import of P")
        end
    end,
})

table.insert(cases, {
    name = "purchase allowed: a norm that does not act on the markers solves the same problem with it",
    run = function()
        for _, norm in ipairs({ "l1", "l2", "l2_baseline", "linf", "batch", "smart" }) do
            local plain = new_solution(made_lines(0.5), norm, "T")
            pump(plain)
            local marked = new_solution(made_lines(0.5), norm, "T", { typed("P") })
            pump(marked)
            for name, count in pairs(plain.quantity_of_machines_required) do
                harness.assert_eq(marked.quantity_of_machines_required[name], count, norm .. ": " .. name)
            end
            harness.assert_eq(pre_solve.surplus_baseline_need(marked), nil, norm .. ": nothing to compare with")
            harness.assert_eq(report.compare_with_surplus_baseline({}, marked).status, "unsupported", norm .. ": and it is said so")
        end
    end,
})

table.insert(cases, {
    name = "purchase allowed: the baseline goes without both markers, and more machines are no warning",
    run = function()
        for _, norm in ipairs(NORMS) do
            local plain = new_solution(solvent_lines(), norm, "ore")
            pump(plain)
            local marked = new_solution(solvent_lines(), norm, "ore", { typed("S") })
            marked.surplus_allowed = { typed("rich") }
            pump(marked)
            local baseline = assert(pre_solve.surplus_baseline_need(marked), "a marked solution wants a baseline")
            harness.assert_eq(baseline.purchase_allowed, nil, "without the purchase")
            harness.assert_eq(baseline.surplus_allowed, nil, "without the surplus")
            baseline.fixture_lines = marked.fixture_lines
            pump(baseline)
            harness.assert_true(pre_solve.settle_surplus_baseline(baseline), "settled")
            for name, count in pairs(plain.quantity_of_machines_required) do
                harness.assert_near(baseline.quantity_of_machines_required[name], count, 1e-3 * (1 + count),
                    norm .. ": same count as the unmarked solution: " .. name)
            end
        end

        -- The report's own totals read prototypes; hand it the figures instead.
        local solution = { solver_state = "finished", purchase_allowed = { typed("S") },
            surplus_baseline = { solver_state = "finished" } }
        local books = {
            [solution] = { machines = 30, S = -5, other = -2 },
            [solution.surplus_baseline] = { machines = 10, S = 0, other = -1 },
        }
        local saved = { report.get_total_amounts, report.get_total_machines, report.get_total_power }
        report.get_total_amounts = function(_, s)
            local items = {}
            for _, name in ipairs({ "S", "other" }) do
                items[key(name)] = { typed_name = typed(name), amount_per_second = books[s][name], gross_per_second = 10 }
            end
            return items, {}, {}
        end
        report.get_total_machines = function(s) return books[s].machines end
        report.get_total_power = function() return 0 end
        local ok, err = pcall(function()
            local comparison = assert(report.compare_with_surplus_baseline({}, solution))
            harness.assert_eq(comparison.status, "ready", "status")
            harness.assert_eq(comparison.is_larger, false, "lines that stood still run: no warning")
            harness.assert_eq(#comparison.ingredients, 2, "both ingredients changed")
            harness.assert_eq(comparison.ingredients[1].typed_name.name, "S", "the marked one first")
            harness.assert_true(comparison.ingredients[1].is_allowed, "and marked as such")
            harness.assert_true(not comparison.ingredients[2].is_allowed, "the other one is not")
        end)
        report.get_total_amounts, report.get_total_machines, report.get_total_power = saved[1], saved[2], saved[3]
        if not ok then error(err, 0) end
    end,
})

table.insert(cases, {
    name = "purchase allowed: an ingredient slot shows the marker of every temperature it accepts",
    run = function()
        local solution = { solver_state = "finished" }
        local warm, hot = fluid("steam", 165, 165), fluid("steam", 500, 500)
        save.set_purchase_allowed(solution, warm, true)
        save.set_purchase_allowed(solution, warm, true)
        harness.assert_eq(#solution.purchase_allowed, 1, "each material once")
        harness.assert_eq(solution.solver_state, "ready", "a change re-arms the solve")
        harness.assert_true(save.is_purchase_allowed(solution, warm), "the row itself")
        harness.assert_true(save.is_purchase_allowed(solution, fluid("steam", 15, 1000)), "a slot that accepts it")
        harness.assert_true(save.is_purchase_allowed(solution, { type = "fluid", name = "steam", quality = "normal" }), "a slot without a range")
        harness.assert_true(not save.is_purchase_allowed(solution, fluid("steam", 200, 1000)), "a slot that does not")
        harness.assert_true(not save.is_purchase_allowed(solution, hot), "another row")
        harness.assert_true(not save.is_purchase_allowed(solution, fluid("water", 15, 1000)), "another fluid")
        save.set_purchase_allowed(solution, warm, false)
        harness.assert_eq(solution.purchase_allowed, nil, "the last one leaves nil")
        harness.assert_true(not tn.accepts_typed_name(typed("S"), { type = "item", name = "S", quality = "rare" }), "quality tells items apart")
    end,
})

---@param typed_name TypedName
---@param amount number
---@return NormalizedAmount
local function flow(typed_name, amount)
    return {
        type = typed_name.type, name = typed_name.name, quality = typed_name.quality, amount_per_second = amount,
        minimum_temperature = typed_name.minimum_temperature, maximum_temperature = typed_name.maximum_temperature,
    }
end

table.insert(cases, {
    name = "purchase allowed: a fluid marked at the temperature it is made at reaches every line that accepts it",
    run = function()
        local lines = {
            line("r_t", { item("T", 1) }, { flow(fluid("acid", 10, 100), 10) }),
            line("r_acid", { flow(fluid("acid", 25, 25), 0.001) }, { item("raw", 1) }),
        }
        local solution = new_solution(lines, "essential", "T", { fluid("acid", 25, 25) })
        pump(solution)
        harness.assert_near(value(solution, "recipe/r_t/normal"), 1, 1e-3, "the target is made")
        harness.assert_near(value(solution, "recipe/r_acid/normal"), 0, 0.05, "not by ten thousand acid machines")

        with_lines(lines, function()
            local names = {}
            for _, typed_name in ipairs(report.get_buyable_materials({}, solution)) do
                names[#names + 1] = tn.typed_name_to_variable_name(typed_name)
            end
            harness.assert_eq(table.concat(names, " "), "fluid/acid@[25,25]", "offered: what a line makes and a line takes")
        end)
    end,
})

return cases
