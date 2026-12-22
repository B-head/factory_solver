-- The essential-set norm's STATE MACHINE (manage/pre_solve.lua forwerd_solve +
-- essential_gate + essential_step), driven end-to-end headless. The classifier
-- itself is pinned in essential_set.lua; what this file pins is the tick-pump
-- orchestration around it:
--
--   * the classification runs BEFORE any LP iteration, spread over ticks, and the
--     build that follows prices each escape by its class;
--   * the classification is keyed by the line set's structure -- a target edit
--     re-uses it, a line edit redoes it, an edit in the middle of a job either
--     carries the job on or replaces it;
--   * switching the norm away drops a job in flight and keeps a finished
--     classification;
--   * the job is plain data on the solution (it has to survive a save, and every
--     multiplayer client has to hold the same one);
--   * a budget that runs out leaves the unclassified rows on the flat tier;
--   * a derived import is priced above target relaxation: where fabrication is
--     affordable the set fabricates, and where it is not the baseline gives the
--     target up and the lexicographic target rescue brings it back with the import.
--
-- forwerd_solve is headless-safe except for the production-line normalizer
-- (prototype reads), so the pump helper stubs
-- pre_solve.to_normalized_production_lines to hand back the fixture lines.

local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"
local essential_set = require "solver/essential_set"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local ELASTIC = create_problem.elastic_cost
-- manage/pre_solve.lua: ESSENTIAL_DERIVED_K = 2^12 on the elastic tier.
local DERIVED = ELASTIC * 2 ^ 12
local SOURCE = 1

local function key(name) return "item/" .. name .. "/normal" end

local function target(amount)
    return { { type = "item", name = "T", quality = "normal",
        limit_type = "equal", limit_amount_per_second = amount } }
end

---A lossy barrel loop feeding the target, with one material of every class.
---  r_fill: empty + milk -> full          r_use: full -> 0.9 empty + T + 2 slime + husk
---  r_milk: grass -> milk                 r_h:   husk -> mulch
---  r_s:    slime -> goo                  r_g:   goo -> 1.1 slime
---Import side: barrels cannot be made, only kept in circulation, and the loop
---loses a tenth of them -- { empty, full } is the one atom, the legitimate place
---to import. milk / husk / slime / goo are derived (the set makes them).
---Dump side: slime only ever turns into more slime, so { slime } and { goo } are
---atoms and their dump is unavoidable; everything else can be worked off.
---`barrel_source` adds a line that makes barrels from a raw input, which removes
---the import-side atom.
---@param barrel_source boolean?
local function barrel_lines(barrel_source)
    local lines = {
        line("r_milk", { item("milk", 1) }, { item("grass", 1) }),
        line("r_fill", { item("full", 1) }, { item("empty", 1), item("milk", 1) }),
        line("r_use", { item("empty", 0.9), item("T", 1), item("slime", 2), item("husk", 1) },
            { item("full", 1) }),
        line("r_s", { item("goo", 1) }, { item("slime", 1) }),
        line("r_g", { item("slime", 1.1) }, { item("goo", 1) }),
        line("r_h", { item("mulch", 1) }, { item("husk", 1) }),
    }
    if barrel_source then
        lines[#lines + 1] = line("r_barrel", { item("empty", 1) }, { item("steel", 1) })
    end
    return lines
end

---One unit of A is made with `j` units of the by-product J, and the only
---consumer of J needs an A of its own: making A always leaves at least j J to
---dump. Both are derived (A comes from the raw input; J could be worked off if
---A were free), so the dump is waste on the flat tier and an import of A is a
---derived import.
---@param j number
local function byproduct_lines(j)
    return {
        line("r_t", { item("T", 1) }, { item("A", 1) }),
        line("r_a", { item("A", 1), item("J", j) }, { item("raw", 1) }),
        line("r_x", { item("W", 1) }, { item("J", 1), item("A", 1) }),
    }
end

---@param lines NormalizedProductionLine[]
---@param constraints Constraint[]
---@return table solution A fresh Solution on the essential norm, armed for the pump.
local function new_solution(lines, constraints)
    return {
        name = "essential-pump",
        constraints = constraints,
        production_lines = {},
        solver_state = "ready",
        solver_norm = "essential",
        fixture_lines = lines,
    }
end

---Run `fn` with the classification knobs replaced, restoring them afterwards.
---@param tuning { work_per_tick: number?, budget: number? }
---@param fn fun()
local function with_tuning(tuning, fn)
    local knobs = pre_solve.essential_tuning
    local saved = { work_per_tick = knobs.work_per_tick, budget = knobs.budget }
    for name, value in pairs(tuning) do knobs[name] = value end
    local ok, err = pcall(fn)
    knobs.work_per_tick, knobs.budget = saved.work_per_tick, saved.budget
    if not ok then error(err, 0) end
end

---@class EssentialPumpRecord
---@field ticks integer forwerd_solve calls made.
---@field job_ticks integer Calls that advanced a classification job.
---@field jobs integer Distinct classification jobs seen in flight.
---@field seen table<table, true>? The jobs counted so far (pump's own bookkeeping).

---@param solution table
---@return boolean
local function job_in_flight(solution)
    return solution.essential ~= nil and solution.essential.job ~= nil
end

---Call forwerd_solve as the on_tick pump does, one call per tick, with the
---normalizer stubbed to the solution's fixture lines. Stops when the solution
---settles, after `limit` ticks, or when `stop(solution)` says so (checked after
---each tick).
---@param solution table
---@param record EssentialPumpRecord? Accumulates across calls.
---@param stop (fun(solution: table): boolean)|integer|nil A predicate, or a tick count to run.
---@return EssentialPumpRecord
local function pump(solution, record, stop)
    record = record or { ticks = 0, job_ticks = 0, jobs = 0 }
    local seen = record.seen or {}
    record.seen = seen
    local force_data = { research_bonuses = nil }
    local limit = type(stop) == "number" and stop or 5000
    local predicate = type(stop) == "function" and stop or nil
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return solution.fixture_lines end
    local ok, err = pcall(function()
        local ticks = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            if solution.solver_state == "calculating" and job_in_flight(solution) then
                record.job_ticks = record.job_ticks + 1
            end
            pre_solve.forwerd_solve(force_data, solution)
            ticks = ticks + 1
            record.ticks = record.ticks + 1
            local job = solution.essential and solution.essential.job
            if job and not seen[job] then
                seen[job] = true
                record.jobs = record.jobs + 1
            end
            if type(stop) == "number" then
                if ticks >= limit then break end
            else
                assert(ticks <= limit, "essential pump did not settle after " .. ticks .. " ticks (livelock)")
            end
            if predicate and predicate(solution) then break end
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then error(err, 0) end
    return record
end

---@param solution table
---@param name string Variable key.
---@return number
local function value(solution, name)
    return assert(solution.raw_variables, "expected packed variables").x[name] or 0
end

---@param solution table
---@param name string Variable key.
---@return number
local function cost(solution, name)
    return assert(solution.problem.primals[name], "no variable " .. name).cost
end

---Assert the cost of the import and dump escapes of each named material.
---@param solution table
---@param expected table<string, { [1]: number, [2]: number }> item name -> { shortage cost, surplus cost }
local function assert_prices(solution, expected)
    for name, pair in pairs(expected) do
        harness.assert_eq(cost(solution, vk.shortage_source(key(name))), pair[1], "import price of " .. name)
        harness.assert_eq(cost(solution, vk.surplus_sink(key(name))), pair[2], "dump price of " .. name)
    end
end

---A copy that shares nothing with the original, refusing anything a save could
---not hold (functions, userdata, metatables).
local function plain_copy(v, path)
    local kind = type(v)
    if kind == "table" then
        assert(getmetatable(v) == nil, "metatable at " .. path)
        local out = {}
        for k, child in pairs(v) do
            local key_kind = type(k)
            assert(key_kind == "string" or key_kind == "number", "key of type " .. key_kind .. " at " .. path)
            out[k] = plain_copy(child, path .. "." .. tostring(k))
        end
        return out
    end
    assert(kind == "number" or kind == "string" or kind == "boolean", kind .. " at " .. path)
    return v
end

---@param a any
---@param b any
---@return boolean
local function same(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local BARREL_PRICES = {
    empty = { SOURCE, ELASTIC }, full = { SOURCE, ELASTIC },
    milk = { DERIVED, ELASTIC }, husk = { DERIVED, ELASTIC },
    slime = { DERIVED, SOURCE }, goo = { DERIVED, SOURCE },
}

---The barrel fixture's settled plan at `rate` T/s.
---@param solution table
---@param rate number
local function assert_barrel_plan(solution, rate)
    harness.assert_eq(solution.solver_state, "finished", "solver_state")
    harness.assert_near(value(solution, "recipe/r_use/normal"), rate, 1e-4 * rate, "the target recipe runs")
    harness.assert_near(value(solution, vk.elastic_limit(key("T"))), 0, 1e-6, "the target is met")
    -- A tenth of the barrels is lost each round and nothing makes barrels: that
    -- much is imported, somewhere in the atom, and nothing else is.
    harness.assert_near(
        value(solution, vk.shortage_source(key("empty"))) + value(solution, vk.shortage_source(key("full"))),
        0.1 * rate, 1e-4 * rate, "barrel make-up import")
    for _, name in ipairs({ "milk", "husk", "slime", "goo" }) do
        harness.assert_near(value(solution, vk.shortage_source(key(name))), 0, 1e-5, "no import of " .. name)
    end
    -- The slime is dumped as it comes (unavoidable); the husk is worked off.
    harness.assert_near(value(solution, vk.surplus_sink(key("slime"))) + value(solution, vk.surplus_sink(key("goo"))),
        2 * rate, 1e-3 * rate, "slime dump")
    harness.assert_near(value(solution, vk.surplus_sink(key("husk"))), 0, 1e-5, "no husk dump")
    harness.assert_near(value(solution, "recipe/r_h/normal"), rate, 1e-4 * rate, "the husk is worked off")
end

local cases = {}

table.insert(cases, {
    name = "essential pump: the classification runs first, over several ticks, then prices the build",
    run = function()
        with_tuning({ work_per_tick = 64 }, function()
            local solution = new_solution(barrel_lines(), target(1))

            -- Tick 1: the build is only read for its structure; a job starts and
            -- owns the "calculating" state. No LP iteration has happened.
            local record = pump(solution, nil, 1)
            harness.assert_eq(solution.solver_state, "calculating", "state after the first tick")
            harness.assert_true(job_in_flight(solution), "a classification job is in flight")
            harness.assert_eq(solution.solver_iteration, nil, "no LP iteration yet")
            harness.assert_eq(solution.raw_variables, nil, "no LP variables yet")

            -- The job spans ticks at this slice size and never touches the LP.
            pump(solution, record, function(s) return not job_in_flight(s) end)
            harness.assert_true(record.job_ticks >= 3,
                "the job should span several ticks, took " .. record.job_ticks)
            harness.assert_eq(solution.solver_state, "ready", "a finished job re-arms the build")
            harness.assert_eq(solution.solver_iteration, nil, "still no LP iteration")
            harness.assert_eq(solution.raw_variables, nil, "still no LP variables")
            local es = solution.essential
            harness.assert_true(es.sides.import.complete and es.sides.dump.complete, "both sides classified")
            harness.assert_eq(table.concat(es.sides.import.essential, " "),
                key("empty") .. " " .. key("full"), "import-side essential set")
            harness.assert_eq(table.concat(es.sides.dump.essential, " "),
                key("goo") .. " " .. key("slime"), "dump-side essential set")

            -- The next tick builds the priced problem and starts the LP.
            pump(solution, record, 1)
            harness.assert_eq(solution.solver_state, "calculating", "the LP is running")
            harness.assert_eq(solution.solver_iteration, 1, "first LP iteration")
            harness.assert_true(not job_in_flight(solution), "no job during the solve")
            assert_prices(solution, BARREL_PRICES)

            pump(solution, record)
            harness.assert_eq(record.jobs, 1, "one classification for the whole solve")
            assert_barrel_plan(solution, 1)
            assert_prices(solution, BARREL_PRICES)
            -- The source-tier import needed no target rescue.
            harness.assert_eq(solution.target_rescue and solution.target_rescue.budget, nil, "no rescue fired")
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: a target edit re-uses the classification, a line edit redoes it",
    run = function()
        local solution = new_solution(barrel_lines(), target(1))
        local first = pump(solution)
        harness.assert_eq(first.jobs, 1, "first solve classifies")
        assert_barrel_plan(solution, 1)
        local structure = solution.essential.structure

        -- A target amount is not part of the structure.
        solution.constraints[1].limit_amount_per_second = 3
        solution.solver_state = "ready"
        local second = pump(solution)
        harness.assert_eq(second.jobs, 0, "no new job after a target edit")
        harness.assert_eq(second.job_ticks, 0, "no classification tick after a target edit")
        harness.assert_true(solution.essential.structure == structure, "the classification is the same one")
        assert_barrel_plan(solution, 3)

        -- A new line that makes barrels from a raw input removes the atom: the
        -- classification is redone and an import of barrels is now a derived one.
        solution.fixture_lines = barrel_lines(true)
        solution.solver_state = "ready"
        local third = pump(solution)
        harness.assert_eq(third.jobs, 1, "a line edit starts a new job")
        harness.assert_true(solution.essential.structure ~= structure, "the classification was replaced")
        harness.assert_eq(#solution.essential.sides.import.essential, 0, "no import-side atom any more")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        assert_prices(solution, {
            empty = { DERIVED, ELASTIC }, full = { DERIVED, ELASTIC },
            milk = { DERIVED, ELASTIC }, husk = { DERIVED, ELASTIC },
            slime = { DERIVED, SOURCE }, goo = { DERIVED, SOURCE },
        })
        harness.assert_near(value(solution, "recipe/r_barrel/normal"), 0.3, 1e-4, "barrels are made")
        harness.assert_near(
            value(solution, vk.shortage_source(key("empty"))) + value(solution, vk.shortage_source(key("full"))),
            0, 1e-5, "no barrel import")

        -- Taking the line away again brings the first structure back, but the
        -- one classification held is the replaced one: it is redone.
        solution.fixture_lines = barrel_lines()
        solution.solver_state = "ready"
        local fourth = pump(solution)
        harness.assert_eq(fourth.jobs, 1, "the classification follows the line set")
        assert_barrel_plan(solution, 3)
    end,
})

table.insert(cases, {
    name = "essential pump: an edit during the classification carries the job on or replaces it",
    run = function()
        with_tuning({ work_per_tick = 64 }, function()
            local solution = new_solution(barrel_lines(), target(1))
            local record = pump(solution, nil, 3)
            harness.assert_true(job_in_flight(solution), "still classifying after three ticks")
            local job = solution.essential.job
            local work = job.work
            harness.assert_true(work > 0, "the job has done work")

            -- A target edit re-arms "ready" (manage/save.lua does that for every
            -- edit). The rebuild finds the same structure and hands the state
            -- back to the SAME job, progress intact.
            solution.constraints[1].limit_amount_per_second = 2
            solution.solver_state = "ready"
            pump(solution, record, 1)
            harness.assert_eq(solution.solver_state, "calculating", "the job owns the state again")
            harness.assert_true(solution.essential.job == job, "same job after a target edit")
            harness.assert_eq(job.work, work, "the rebuild tick neither lost nor did classification work")
            pump(solution, record, 1)
            harness.assert_true(solution.essential.job == nil or job.work > work, "the job carries on")

            -- A line edit in the middle replaces the job.
            if not job_in_flight(solution) then
                -- (Not reached at this slice size; keep the scenario honest if the
                -- classifier ever gets cheaper.)
                error("the fixture classified too fast for the mid-job line edit")
            end
            solution.fixture_lines = barrel_lines(true)
            solution.solver_state = "ready"
            pump(solution, record, 1)
            harness.assert_true(job_in_flight(solution), "a new job is in flight")
            harness.assert_true(solution.essential.job ~= job, "the old job was replaced")
            harness.assert_eq(solution.essential.job.work,
                essential_set.begin(solution.essential.structure).work,
                "the new job has only been set up, nothing carried over")

            pump(solution, record)
            harness.assert_eq(record.jobs, 2, "two jobs in all")
            harness.assert_eq(solution.solver_state, "finished", "solver_state")
            harness.assert_eq(#solution.essential.sides.import.essential, 0, "classified the edited line set")
            harness.assert_near(value(solution, "recipe/r_use/normal"), 2, 2e-4, "solved the edited target")
            harness.assert_near(value(solution, "recipe/r_barrel/normal"), 0.2, 1e-4, "barrels are made")
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: leaving the norm drops a job in flight and keeps a finished classification",
    run = function()
        with_tuning({ work_per_tick = 64 }, function()
            local solution = new_solution(barrel_lines(), target(1))
            local record = pump(solution, nil, 3)
            harness.assert_true(job_in_flight(solution), "still classifying after three ticks")

            -- manage/save.lua update_solver_norm: set the norm, re-arm "ready".
            solution.solver_norm = "l1"
            solution.solver_state = "ready"
            pump(solution, record, 1)
            harness.assert_eq(solution.essential, nil, "the job in flight is dropped with the norm")
            pump(solution, record)
            harness.assert_eq(solution.solver_state, "finished", "the other norm solves as usual")
            harness.assert_eq(solution.essential, nil, "and leaves no classification behind")

            -- Back on the norm: classify (from scratch) and solve.
            solution.solver_norm = "essential"
            solution.solver_state = "ready"
            local back = pump(solution)
            harness.assert_eq(back.jobs, 1, "the classification starts over")
            assert_barrel_plan(solution, 1)
            local structure = solution.essential.structure

            -- A FINISHED classification outlives a visit to another norm.
            solution.solver_norm = "legacy"
            solution.solver_state = "ready"
            pump(solution)
            harness.assert_eq(solution.solver_state, "finished", "legacy solves as usual")
            harness.assert_true(solution.essential ~= nil and solution.essential.structure == structure,
                "the finished classification is kept")
            solution.solver_norm = "essential"
            solution.solver_state = "ready"
            local again = pump(solution)
            harness.assert_eq(again.jobs, 0, "and re-used on the way back")
            assert_barrel_plan(solution, 1)
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: the job is plain data and resumes from a copy with the same answer",
    run = function()
        with_tuning({ work_per_tick = 64 }, function()
            local whole = new_solution(barrel_lines(), target(1))
            pump(whole)
            assert_barrel_plan(whole, 1)

            -- The same run, with the classification state replaced by a copy
            -- that shares nothing with it before every tick: what a save / load
            -- between any two ticks, or another client's copy of the state, holds.
            local copied = new_solution(barrel_lines(), target(1))
            local record = { ticks = 0, job_ticks = 0, jobs = 0 }
            local copies = 0
            while copied.solver_state == "ready" or copied.solver_state == "calculating" do
                if copied.essential then
                    copied.essential = plain_copy(copied.essential, "solution.essential")
                    copies = copies + 1
                end
                pump(copied, record, 1)
                assert(record.ticks <= 5000, "livelock")
            end
            harness.assert_true(copies > 5, "the state was copied while a job was in flight")
            harness.assert_eq(record.job_ticks, pump(new_solution(barrel_lines(), target(1))).job_ticks,
                "the copied run classifies in the same number of ticks")
            harness.assert_true(same(copied.essential, whole.essential),
                "the copied run ends on the same classification state")
            assert_barrel_plan(copied, 1)
            assert_prices(copied, BARREL_PRICES)
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: a budget that runs out leaves the unclassified rows on the flat tier",
    run = function()
        with_tuning({ budget = 0 }, function()
            local solution = new_solution(barrel_lines(), target(1))
            local record = pump(solution)
            harness.assert_eq(record.jobs, 1, "the job still runs (and gives up)")
            local sides = solution.essential.sides
            harness.assert_true(not sides.import.complete and not sides.dump.complete, "neither side finished")
            harness.assert_eq(#sides.import.unknown, 6, "every row is unclassified on the import side")
            harness.assert_eq(#sides.dump.unknown, 6, "every row is unclassified on the dump side")
            -- Not known to be essential: no source-tier invitation. Not known to
            -- be derived: no defeat price. The flat tier of the plain build.
            local flat = { ELASTIC, ELASTIC }
            assert_prices(solution, { empty = flat, full = flat, milk = flat, husk = flat, slime = flat, goo = flat })
            harness.assert_eq(solution.solver_state, "finished", "the plain build still solves")
            harness.assert_near(value(solution, "recipe/r_use/normal"), 1, 1e-4, "the target recipe runs")

            -- The verdict is kept like any other: no retry on the next solve.
            solution.constraints[1].limit_amount_per_second = 2
            solution.solver_state = "ready"
            harness.assert_eq(pump(solution).jobs, 0, "an exhausted classification is not retried on a target edit")
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: a derived import loses to fabrication where the flat tier would take it",
    run = function()
        -- Making one A leaves three J to dump: 3 x elastic_cost of waste against
        -- one elastic_cost for importing A outright. The flat tier imports.
        with_tuning({ budget = 0 }, function()
            local flat = new_solution(byproduct_lines(3), target(1))
            pump(flat)
            harness.assert_eq(flat.solver_state, "finished", "flat solver_state")
            harness.assert_near(value(flat, vk.shortage_source(key("A"))), 1, 1e-4,
                "the flat tier imports the derived material")
            harness.assert_near(value(flat, "recipe/r_a/normal"), 0, 1e-5, "and does not make it")
        end)

        -- Classified, A is derived: its import costs more than any plan that
        -- fabricates it, so the set makes A and dumps the by-product as waste.
        local solution = new_solution(byproduct_lines(3), target(1))
        pump(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        assert_prices(solution, { A = { DERIVED, ELASTIC }, J = { DERIVED, ELASTIC } })
        harness.assert_near(value(solution, "recipe/r_a/normal"), 1, 1e-4, "A is made")
        harness.assert_near(value(solution, vk.shortage_source(key("A"))), 0, 1e-6, "no derived import")
        harness.assert_near(value(solution, vk.surplus_sink(key("J"))), 3, 1e-3, "the by-product is dumped")
        harness.assert_near(value(solution, vk.elastic_limit(key("T"))), 0, 1e-6, "the target is met")
        harness.assert_eq(solution.target_rescue and solution.target_rescue.budget, nil, "no rescue fired")
    end,
})

table.insert(cases, {
    name = "essential pump: a derived import that saves a target comes in through the target rescue",
    run = function()
        -- Now one A leaves 50000 J: fabrication costs 50000 x elastic_cost, far
        -- more than the derived import (2^12 x elastic_cost), which in turn costs
        -- more than giving the target up (target_cost = 2^10 x elastic_cost). So
        -- the baseline gives the target up, and the lexicographic rescue -- targets
        -- first -- brings it back with the cheapest means left: the import.
        harness.assert_true(DERIVED > create_problem.target_cost,
            "a derived import has to cost more than target relaxation")
        local solution = new_solution(byproduct_lines(50000), target(1))
        local record = pump(solution)
        harness.assert_eq(record.jobs, 1, "the rescue's rebuilds re-use the classification")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        local rescue = solution.target_rescue
        harness.assert_true(rescue ~= nil and rescue.phase == "done" and rescue.budget ~= nil,
            "the target rescue fired and settled")
        harness.assert_true(value(solution, vk.elastic_limit(key("T"))) <= 2e-6,
            "the target is met within the rescued budget")
        harness.assert_near(value(solution, vk.shortage_source(key("A"))), 1, 1e-4,
            "the derived import saves the target")
        harness.assert_near(value(solution, "recipe/r_a/normal"), 0, 1e-5, "the ruinous fabrication stays off")
        assert_prices(solution, { A = { DERIVED, ELASTIC }, J = { DERIVED, ELASTIC } })
    end,
})

return cases
