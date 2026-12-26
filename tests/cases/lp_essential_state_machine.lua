-- The essential-set norm's STATE MACHINE (manage/pre_solve.lua forwerd_solve +
-- essential_gate + essential_step + essential_plan_step), driven end-to-end
-- headless. The classifier itself is pinned in essential_set.lua; what this file
-- pins is the tick-pump orchestration around it:
--
--   * the classification runs BEFORE any LP iteration, spread over ticks, and the
--     build that follows shapes each escape by its class;
--   * the classification is keyed by the line set's structure -- a target edit
--     re-uses it, a line edit redoes it, an edit in the middle of a job either
--     carries the job on or replaces it;
--   * switching the norm away drops a job in flight and keeps a finished
--     classification;
--   * the job is plain data on the solution (it has to survive a save, and every
--     multiplayer client has to hold the same one);
--   * a budget that runs out leaves the unclassified rows a makeup-priced hatch;
--   * the prices: a raw input is drawn before anything else is left unbalanced,
--     and makeup is not bought to remove a surplus;
--   * a derived import has no hatch at all -- the set fabricates, whatever the
--     waste -- unless the targets cannot be met without one, and then the solve
--     is repeated with those hatches back in;
--   * a target met on paper only (its material brought in and let out again) is
--     re-solved both ways -- made, or used -- and the better plan stands;
--   * a plan that lets something out at an unavoidable position is held
--     against the plan at one flat dump price, and the smaller one stands when
--     it leaves no more over -- otherwise the first plan is put back as it was;
--   * the tie-breaks: the import prices are spread by a key hash, and the
--     temperature bridges' own tie-break is too narrow to choose the machines.
--
-- forwerd_solve is headless-safe except for the production-line normalizer
-- (prototype reads), so the pump helper stubs
-- pre_solve.to_normalized_production_lines to hand back the fixture lines.

local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local save = require "manage/save"
local create_problem = require "solver/create_problem"
local essential_set = require "solver/essential_set"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local ELASTIC = create_problem.elastic_cost
-- manage/pre_solve.lua: ESSENTIAL_MAKEUP_K = 2^6 and ESSENTIAL_DERIVED_K = 2^16
-- on the elastic tier, ESSENTIAL_RAW_COST = 2^-10, an unavoidable dump at the
-- old source tier.
local MAKEUP = ELASTIC * 2 ^ 6
local DERIVED = ELASTIC * 2 ^ 16
local SOURCE = 1
local RAW = 2 ^ -10
-- manage/pre_solve.lua: ESSENTIAL_IMPORT_JITTER, the relative width of the
-- import prices' tie-break.
local IMPORT_SPREAD = 2 ^ -22
-- "This material has no import hatch" in an assert_prices table.
local NO_HATCH = false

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

---A lossy two-step loop { B, C } with the target on C, and a second lossy
---loop { D, E } whose D the only consumer of C needs `d` of per C.
---  r_1: 3 B -> C                r_2: C + d D -> 0.1 B + W
---  r_3: D -> E                  r_4: E -> 0.5 D
---Every intermediate is a loop-makeup position (nothing makes B, C, D or E from
---a raw input), so each can be brought in at the makeup price. For a target of
---one C a second the cheapest way to satisfy the |limit| row is then to bring
---one C in and let it out again (one makeup unit plus one waste dump) -- no
---recipe runs. The two honest plans cost more:
---  make   bring in 3 B and let r_1 make the C (3 makeup units; the C is let out,
---         because using it up in r_2 would need D);
---  use    bring in the C and use it up in r_2, which needs d D (1 + d units).
---So `d` decides which one is the better plan.
---@param d number
local function paper_lines(d)
    return {
        line("r_1", { item("C", 1) }, { item("B", 3) }),
        line("r_2", { item("B", 0.1), item("W", 1) }, { item("C", 1), item("D", d) }),
        line("r_3", { item("E", 1) }, { item("D", 1) }),
        line("r_4", { item("D", 0.5) }, { item("E", 1) }),
    }
end

---The target recipe leaves one by-product B per T. One recipe works B off, into
---`s` units of S per B on `m` machines per B a second, and S only ever turns
---into more S:
---  r_t: raw -> T + B              r_b: B -> s S
---  r_s: S -> goo                  r_g: goo -> 1.1 S
---So { S } and { goo } are the dump-side atoms (their dump is unavoidable, at
---the old source tier) and a dump of B is waste: at the norm's prices B is
---worked into S whenever that costs less than 1024 a unit, i.e. always in
---these fixtures. `s` and `m` decide what the plan at one flat dump price does.
---@param s number
---@param m number
local function rework_lines(s, m)
    return {
        line("r_t", { item("T", 1), item("B", 1) }, { item("raw", 1) }),
        line("r_b", { item("S", s / m) }, { item("B", 1 / m) }),
        line("r_s", { item("goo", 1) }, { item("S", 1) }),
        line("r_g", { item("S", 1.1) }, { item("goo", 1) }),
    }
end

---@param name string
---@param amount number
---@param limit_type string?
---@return Constraint
local function constraint(name, amount, limit_type)
    return { type = "item", name = name, quality = "normal",
        limit_type = limit_type or "equal", limit_amount_per_second = amount }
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

---Assert the cost of the import and dump escapes of each named material
---(NO_HATCH as the import price: the build has no import hatch for it). An
---import price is given as its tier; the build spreads it by the material's
---key hash.
---@param solution table
---@param expected table<string, { [1]: number|false, [2]: number }> item name -> { shortage cost, surplus cost }
local function assert_prices(solution, expected)
    for name, pair in pairs(expected) do
        if pair[1] == NO_HATCH then
            harness.assert_eq(solution.problem.primals[vk.shortage_source(key(name))], nil, "no import hatch for " .. name)
        else
            local spread = 1 + IMPORT_SPREAD * create_problem.key_unit_hash(key(name))
            harness.assert_eq(cost(solution, vk.shortage_source(key(name))), pair[1] * spread, "import price of " .. name)
        end
        harness.assert_eq(cost(solution, vk.surplus_sink(key(name))), pair[2], "dump price of " .. name)
    end
end

---@param solution table
---@return number builds Problems built while the pump ran (the caller pumps to completion).
local function pump_counting_builds(solution)
    local builds, last = 0, solution.problem
    pump(solution, nil, function(s)
        if s.problem ~= last then
            last = s.problem
            builds = builds + 1
        end
        return false
    end)
    return builds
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
    empty = { MAKEUP, ELASTIC }, full = { MAKEUP, ELASTIC },
    milk = { NO_HATCH, ELASTIC }, husk = { NO_HATCH, ELASTIC },
    slime = { NO_HATCH, SOURCE }, goo = { NO_HATCH, SOURCE },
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

            -- Tick 1: a plain build is only read for its structure; a job starts
            -- and owns the "calculating" state. No LP iteration has happened.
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

            -- The next tick builds the shaped problem and starts the LP.
            pump(solution, record, 1)
            harness.assert_eq(solution.solver_state, "calculating", "the LP is running")
            harness.assert_eq(solution.solver_iteration, 1, "first LP iteration")
            harness.assert_true(not job_in_flight(solution), "no job during the solve")
            assert_prices(solution, BARREL_PRICES)

            pump(solution, record)
            harness.assert_eq(record.jobs, 1, "one classification for the whole solve")
            assert_barrel_plan(solution, 1)
            assert_prices(solution, BARREL_PRICES)
            harness.assert_eq(cost(solution, vk.initial_source(key("grass"))), RAW, "price of a raw input")
            -- A tenth of a makeup unit per target unit is far from giving the
            -- target up: no rescue, no second solve.
            harness.assert_eq(solution.target_rescue and solution.target_rescue.budget, nil, "no rescue fired")
            harness.assert_eq(es.open, nil, "the derived hatches stayed out")
            harness.assert_eq(es.paper, nil, "no paper target")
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
        -- classification is redone and barrels lose their import hatch.
        solution.fixture_lines = barrel_lines(true)
        solution.solver_state = "ready"
        local third = pump(solution)
        harness.assert_eq(third.jobs, 1, "a line edit starts a new job")
        harness.assert_true(solution.essential.structure ~= structure, "the classification was replaced")
        harness.assert_eq(#solution.essential.sides.import.essential, 0, "no import-side atom any more")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        assert_prices(solution, {
            empty = { NO_HATCH, ELASTIC }, full = { NO_HATCH, ELASTIC },
            milk = { NO_HATCH, ELASTIC }, husk = { NO_HATCH, ELASTIC },
            slime = { NO_HATCH, SOURCE }, goo = { NO_HATCH, SOURCE },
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
    name = "essential pump: a budget that runs out leaves the unclassified rows a makeup-priced hatch",
    run = function()
        with_tuning({ budget = 0 }, function()
            local solution = new_solution(barrel_lines(), target(1))
            local record = pump(solution)
            harness.assert_eq(record.jobs, 1, "the job still runs (and gives up)")
            local sides = solution.essential.sides
            harness.assert_true(not sides.import.complete and not sides.dump.complete, "neither side finished")
            harness.assert_eq(#sides.import.unknown, 6, "every row is unclassified on the import side")
            harness.assert_eq(#sides.dump.unknown, 6, "every row is unclassified on the dump side")
            -- Not known to be derived: the hatch stays. Not known to be a makeup
            -- position either, but that is what an import that stays costs. Not
            -- known to be unavoidable: a dump is waste.
            local unknown = { MAKEUP, ELASTIC }
            assert_prices(solution, {
                empty = unknown, full = unknown, milk = unknown, husk = unknown, slime = unknown, goo = unknown,
            })
            harness.assert_eq(solution.solver_state, "finished", "the build still solves")
            harness.assert_near(value(solution, "recipe/r_use/normal"), 1, 1e-4, "the target recipe runs")
            harness.assert_near(value(solution, "recipe/r_milk/normal"), value(solution, "recipe/r_fill/normal"), 1e-4,
                "what a raw input makes is still made")
            harness.assert_near(value(solution, vk.shortage_source(key("milk"))), 0, 1e-6, "not bought")

            -- The verdict is kept like any other: no retry on the next solve.
            solution.constraints[1].limit_amount_per_second = 2
            solution.solver_state = "ready"
            harness.assert_eq(pump(solution).jobs, 0, "an exhausted classification is not retried on a target edit")
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: a raw input is drawn before an unavoidable surplus is let out",
    run = function()
        -- Two ways to T: r_a draws one raw and leaves one S, which only ever
        -- turns into more S (an unavoidable-surplus position: letting it out
        -- costs the old source tier, 1 a unit); r_b draws five raw and leaves
        -- nothing. With a raw input priced like that dump (the first version of
        -- this norm) r_a won, 2 against 5. A raw input is what the user put the
        -- recipes there to draw: r_b, and no surplus.
        local solution = new_solution({
            line("r_a", { item("T", 1), item("S", 1) }, { item("raw", 1) }),
            line("r_b", { item("T", 1) }, { item("raw", 5) }),
            line("r_s", { item("G", 1) }, { item("S", 1) }),
            line("r_g", { item("S", 1.1) }, { item("G", 1) }),
        }, target(1))
        pump(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        assert_prices(solution, { S = { NO_HATCH, SOURCE }, G = { NO_HATCH, SOURCE } })
        harness.assert_near(value(solution, "recipe/r_b/normal"), 1, 1e-4, "the clean recipe makes the target")
        harness.assert_near(value(solution, "recipe/r_a/normal"), 0, 1e-5, "the recipe with the by-product stays off")
        harness.assert_near(value(solution, vk.initial_source(key("raw"))), 5, 5e-4, "raw input drawn")
        harness.assert_near(value(solution, vk.surplus_sink(key("S"))), 0, 1e-5, "nothing is let out")
    end,
})

table.insert(cases, {
    name = "essential pump: makeup is not bought to remove a surplus",
    run = function()
        -- T comes with one J. The only recipe that uses J up needs one M, and M
        -- sits in a loop that loses half of it ({ M, N } is a makeup position).
        -- Priced like a raw input (the first version) the M was bought to make
        -- the J disappear. A surplus is something a factory can live with; a
        -- supply that another factory has to deliver is not: the J is let out.
        local solution = new_solution({
            line("r_t", { item("T", 1), item("J", 1) }, { item("raw", 1) }),
            line("r_j", { item("W", 1) }, { item("J", 1), item("M", 1) }),
            line("r_m1", { item("N", 1) }, { item("M", 1) }),
            line("r_m2", { item("M", 0.5) }, { item("N", 1) }),
        }, target(1))
        pump(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        assert_prices(solution, { M = { MAKEUP, ELASTIC }, N = { MAKEUP, ELASTIC }, J = { NO_HATCH, ELASTIC } })
        harness.assert_near(value(solution, "recipe/r_t/normal"), 1, 1e-4, "the target is made")
        harness.assert_near(value(solution, vk.surplus_sink(key("J"))), 1, 1e-4, "the by-product is let out")
        harness.assert_near(value(solution, vk.shortage_source(key("M"))) + value(solution, vk.shortage_source(key("N"))),
            0, 1e-6, "no makeup is bought")
        harness.assert_near(value(solution, "recipe/r_j/normal"), 0, 1e-5, "the recipe that needs it stays off")
    end,
})

table.insert(cases, {
    name = "essential pump: a derived material has no import hatch -- the set fabricates, whatever the waste",
    run = function()
        -- Making one A leaves three J to let out. A is derived (a raw input
        -- makes it): there is no hatch to bring it in through.
        local solution = new_solution(byproduct_lines(3), target(1))
        pump(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        assert_prices(solution, { A = { NO_HATCH, ELASTIC }, J = { NO_HATCH, ELASTIC } })
        harness.assert_near(value(solution, "recipe/r_a/normal"), 1, 1e-4, "A is made")
        harness.assert_near(value(solution, vk.surplus_sink(key("J"))), 3, 1e-3, "the by-product is let out")
        harness.assert_near(value(solution, vk.elastic_limit(key("T"))), 0, 1e-6, "the target is met")
        harness.assert_eq(solution.target_rescue and solution.target_rescue.budget, nil, "no rescue fired")

        -- Now one A leaves 50000 J: more waste than the target is worth at the
        -- baseline's prices, so the baseline gives the target up -- and the
        -- lexicographic rescue, targets first, brings it back by the only means
        -- the build has. The hatches stay out: the target CAN be met without.
        solution = new_solution(byproduct_lines(50000), target(1))
        local record = pump(solution)
        harness.assert_eq(record.jobs, 1, "the rescue's rebuilds re-use the classification")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        local rescue = solution.target_rescue
        harness.assert_true(rescue ~= nil and rescue.phase == "done" and rescue.budget ~= nil,
            "the target rescue fired and settled")
        harness.assert_true(value(solution, vk.elastic_limit(key("T"))) <= 2e-6,
            "the target is met within the rescued budget")
        harness.assert_near(value(solution, "recipe/r_a/normal"), 1, 1e-4, "A is still made")
        harness.assert_near(value(solution, vk.surplus_sink(key("J"))), 50000, 1, "at the price of the waste")
        harness.assert_eq(solution.essential.open, nil, "the derived hatches stayed out")
        assert_prices(solution, { A = { NO_HATCH, ELASTIC }, J = { NO_HATCH, ELASTIC } })
    end,
})

table.insert(cases, {
    name = "essential pump: the derived hatches come back only when the targets cannot be met without them",
    run = function()
        -- T = 1 needs one A, one A needs one raw, and the user capped the raw
        -- input at half of that. Closed, the build can make half the target and
        -- no rescue can do better. So the solve is repeated with the derived
        -- hatches back in, priced above giving the target up -- the rescue of
        -- THAT build buys the half A that is missing.
        local solution = new_solution({
            line("r_t", { item("T", 1) }, { item("A", 1) }),
            line("r_a", { item("A", 1) }, { item("raw", 1) }),
        }, { constraint("T", 1), constraint("raw", 0.5, "upper") })
        local record = pump(solution)
        harness.assert_eq(record.jobs, 1, "one classification for the whole cycle")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        harness.assert_eq(solution.essential.open, true, "the derived hatches were reopened")
        assert_prices(solution, { A = { DERIVED, ELASTIC } })
        harness.assert_true(DERIVED > create_problem.target_cost,
            "a reopened hatch has to cost more than target relaxation")
        local rescue = solution.target_rescue
        harness.assert_true(rescue ~= nil and rescue.phase == "done" and rescue.budget ~= nil,
            "the reopened build's own rescue fired and settled")
        harness.assert_true(value(solution, vk.elastic_limit(key("T"))) <= 2e-6, "the target is met")
        harness.assert_near(value(solution, "recipe/r_a/normal"), 0.5, 1e-4, "the capped raw input is used up")
        harness.assert_near(value(solution, vk.initial_source(key("raw"))), 0.5, 1e-4, "and not exceeded")
        harness.assert_near(value(solution, vk.shortage_source(key("A"))), 0.5, 1e-4,
            "the derived import covers exactly what is missing")

        -- The decision belongs to these targets. With the cap lifted the next
        -- solve starts closed again and needs nothing else.
        solution.constraints[2].limit_amount_per_second = 2
        solution.constraints[1].limit_amount_per_second = 2
        solution.solver_state = "ready"
        local again = pump(solution)
        harness.assert_eq(again.jobs, 0, "a target edit re-uses the classification")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        harness.assert_eq(solution.essential.open, nil, "closed again")
        assert_prices(solution, { A = { NO_HATCH, ELASTIC } })
        harness.assert_near(value(solution, "recipe/r_a/normal"), 2, 2e-4, "A is made")
        harness.assert_near(value(solution, "recipe/r_t/normal"), 2, 2e-4, "the target is made")
    end,
})

table.insert(cases, {
    name = "essential pump: a paper target is re-solved both ways and \"use\" stands when it is the better plan",
    run = function()
        -- d = 0.2: using the C up needs a fifth of a D -- 1.2 makeup units
        -- against the 3 of making it.
        local solution = new_solution(paper_lines(0.2), { constraint("C", 1) })
        local builds = pump_counting_builds(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        local paper = solution.essential.paper
        harness.assert_true(paper ~= nil, "the baseline met the target on paper")
        harness.assert_eq(paper.phase, "done", "the variants settled")
        harness.assert_true(paper.keys[key("C")] == true, "the paper target is C")
        harness.assert_true(paper.make ~= nil and paper.use ~= nil, "both variants were solved")
        harness.assert_near(paper.make.miss, 0, 2e-6, "\"make\" meets the target")
        harness.assert_near(paper.use.miss, 0, 2e-6, "\"use\" meets the target")
        harness.assert_true(paper.use.cost < paper.make.cost, "\"use\" is the cheaper plan")
        -- What no single solve offers: each honest plan costs more than the
        -- paper one (one makeup unit and one waste dump), which is why the
        -- baseline chose that.
        harness.assert_true(paper.use.cost > MAKEUP + ELASTIC, "and costs more than the paper plan did")
        harness.assert_eq(paper.mode, "use", "\"use\" stands")
        -- classify, baseline, "make", "use": the winner stands as solved.
        harness.assert_eq(builds, 4, "builds")

        harness.assert_eq(solution.problem.primals[vk.surplus_sink(key("C"))], nil, "the build has no dump for C")
        -- (r_2 hands back a little B, which r_1 turns into a thirtieth of the C.)
        harness.assert_near(value(solution, vk.shortage_source(key("C"))) + value(solution, "recipe/r_1/normal"),
            1, 1e-3, "the C is brought in")
        harness.assert_true(value(solution, vk.shortage_source(key("C"))) > 0.9, "nearly all of it")
        harness.assert_near(value(solution, "recipe/r_2/normal"), 1, 1e-3, "and used up")
        harness.assert_near(value(solution, vk.shortage_source(key("D"))) + value(solution, vk.shortage_source(key("E"))),
            0.2, 1e-3, "with the D that takes")
        harness.assert_near(value(solution, vk.elastic_limit(key("C"))), 0, 2e-6, "the target is met")
        harness.assert_eq(next(create_problem.diagnose_paper_targets(
                solution.raw_variables.x, solution.problem.primals, solution.constraints, solution.fixture_lines, 5e-4, 1e-6)),
            nil, "and no longer on paper")
    end,
})

table.insert(cases, {
    name = "essential pump: \"make\" stands when it is the better plan, and the decision is redone for new targets",
    run = function()
        -- d = 10: using the C up would need ten D -- 11 makeup units against 3.
        local solution = new_solution(paper_lines(10), { constraint("C", 1) })
        local builds = pump_counting_builds(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        local paper = solution.essential.paper
        harness.assert_true(paper ~= nil and paper.phase == "done", "the variants settled")
        harness.assert_true(paper.make.cost < paper.use.cost, "\"make\" is the cheaper plan")
        harness.assert_eq(paper.mode, "make", "\"make\" stands")
        -- classify, baseline, "make", "use", and "make" once more to stand.
        harness.assert_eq(builds, 5, "builds")

        harness.assert_eq(solution.problem.primals[vk.shortage_source(key("C"))], nil, "the build has no import hatch for C")
        harness.assert_near(value(solution, "recipe/r_1/normal"), 1, 1e-3, "the C is made")
        harness.assert_near(value(solution, vk.shortage_source(key("B"))), 3, 3e-3, "from the B that takes")
        harness.assert_near(value(solution, vk.surplus_sink(key("C"))), 1, 1e-3, "and leaves the factory")
        harness.assert_near(value(solution, "recipe/r_2/normal"), 0, 1e-5, "the dear consumer stays off")
        harness.assert_near(value(solution, vk.elastic_limit(key("C"))), 0, 2e-6, "the target is met")

        -- The same line set at another target: the classification is re-used,
        -- the paper decision is not -- it is taken again from a closed baseline.
        solution.constraints[1].limit_amount_per_second = 2
        solution.solver_state = "ready"
        local record = pump(solution, nil, 1)
        harness.assert_eq(solution.essential.paper, nil, "a target edit drops the paper decision")
        pump(solution, record)
        harness.assert_eq(record.jobs, 0, "no new classification")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        paper = solution.essential.paper
        harness.assert_true(paper ~= nil and paper.phase == "done" and paper.mode == "make", "decided again")
        harness.assert_near(value(solution, "recipe/r_1/normal"), 2, 2e-3, "the edited target is made")
    end,
})

table.insert(cases, {
    name = "essential pump: the solve cycle is plain data and resumes from a copy with the same answer",
    run = function()
        -- The whole cycle of the dearest case (classification, baseline,
        -- both variants, the settling solve), with solution.essential replaced
        -- by a copy that shares nothing with it before every tick.
        local whole = new_solution(paper_lines(10), { constraint("C", 1) })
        pump(whole)
        local copied = new_solution(paper_lines(10), { constraint("C", 1) })
        local record = { ticks = 0, job_ticks = 0, jobs = 0 }
        local with_paper = 0
        while copied.solver_state == "ready" or copied.solver_state == "calculating" do
            if copied.essential then
                copied.essential = plain_copy(copied.essential, "solution.essential")
                if copied.essential.paper then with_paper = with_paper + 1 end
            end
            pump(copied, record, 1)
            assert(record.ticks <= 5000, "livelock")
        end
        harness.assert_true(with_paper > 10, "the state was copied while the variants were in flight")
        harness.assert_eq(copied.solver_state, "finished", "solver_state")
        harness.assert_true(same(copied.essential, whole.essential), "the copied run ends on the same state")
        for name, x in pairs(whole.raw_variables.x) do
            harness.assert_eq(copied.raw_variables.x[name], x, name .. " is bit-identical")
        end
    end,
})

---What a save and a load leave of a whole Solution: a copy that shares nothing
---with it and has lost every metatable (a save keeps plain data only, and
---refuses anything else), with the metatables put back the way control.lua's
---on_load does it.
---@param solution table
---@return table
local function saved_and_loaded(solution)
    local function copy(v, path)
        local kind = type(v)
        if kind == "table" then
            local out = {}
            for k, child in pairs(v) do
                local key_kind = type(k)
                assert(key_kind == "string" or key_kind == "number", "key of type " .. key_kind .. " at " .. path)
                out[k] = copy(child, path .. "." .. tostring(k))
            end
            return out
        end
        assert(kind == "number" or kind == "string" or kind == "boolean", kind .. " at " .. path)
        return v
    end
    local loaded = copy(solution, "solution")
    -- on_load's part: only the solutions of a force are read.
    ---@type table
    local force_data = { solutions = { [loaded.name] = loaded } }
    save.resetup_force_data_metatable(force_data)
    return loaded
end

---Pump `make()` to completion twice -- once undisturbed, once through a save
---and a load before EVERY tick -- and hold the two against each other.
---@param make fun(): table A fresh Solution.
---@return table whole The undisturbed run.
---@return table loaded The run that was saved and loaded before every tick.
---@return table<string, integer> seen Ticks the second run began in each stage of the cycle.
local function pump_through_saves(make)
    local whole = make()
    local whole_record = pump(whole)
    local loaded = make()
    local record = { ticks = 0, job_ticks = 0, jobs = 0 }
    local seen = { job = 0, rescue = 0, open = 0, make = 0, use = 0, settle = 0, flat = 0 }
    while loaded.solver_state == "ready" or loaded.solver_state == "calculating" do
        loaded = saved_and_loaded(loaded)
        local es, rescue = loaded.essential, loaded.target_rescue
        if es and es.job then seen.job = seen.job + 1 end
        if rescue and rescue.phase ~= "done" then seen.rescue = seen.rescue + 1 end
        if es and es.open then seen.open = seen.open + 1 end
        if es and es.paper and seen[es.paper.phase] then seen[es.paper.phase] = seen[es.paper.phase] + 1 end
        if es and es.flat and es.flat.phase == "solve" then seen.flat = seen.flat + 1 end
        pump(loaded, record, 1)
        assert(record.ticks <= 5000, "livelock")
    end
    harness.assert_eq(loaded.solver_state, whole.solver_state, "the loaded run ends in the same state")
    harness.assert_eq(record.ticks, whole_record.ticks, "after the same number of ticks")
    harness.assert_true(same(loaded.essential, whole.essential), "on the same cycle state")
    for name, x in pairs(whole.raw_variables.x) do
        harness.assert_eq(loaded.raw_variables.x[name], x, name .. " is bit-identical")
    end
    return whole, loaded, seen
end

table.insert(cases, {
    name = "essential pump: a save and a load before every tick change nothing -- classification and target rescue",
    run = function()
        with_tuning({ work_per_tick = 64 }, function()
            local _, loaded, seen = pump_through_saves(function()
                return new_solution(byproduct_lines(50000), target(1))
            end)
            harness.assert_true(seen.job > 1, "saved while the classification was in flight")
            harness.assert_true(seen.rescue > 10, "saved while the target rescue was in flight")
            harness.assert_true(loaded.target_rescue.budget ~= nil, "the rescue fired")
        end)
    end,
})

table.insert(cases, {
    name = "essential pump: a save and a load before every tick change nothing -- the reopened solve",
    run = function()
        local _, loaded, seen = pump_through_saves(function()
            return new_solution({
                line("r_t", { item("T", 1) }, { item("A", 1) }),
                line("r_a", { item("A", 1) }, { item("raw", 1) }),
            }, { constraint("T", 1), constraint("raw", 0.5, "upper") })
        end)
        harness.assert_true(seen.open > 10, "saved while the reopened solve was in flight")
        harness.assert_eq(loaded.essential.open, true, "the derived hatches were reopened")
    end,
})

table.insert(cases, {
    name = "essential pump: a save and a load before every tick change nothing -- both paper-target outcomes",
    run = function()
        local _, used, seen = pump_through_saves(function()
            return new_solution(paper_lines(0.2), { constraint("C", 1) })
        end)
        harness.assert_true(seen.make > 10 and seen.use > 10, "saved while both variants were in flight")
        harness.assert_eq(used.essential.paper.mode, "use", "\"use\" stands")

        local _, made, again = pump_through_saves(function()
            return new_solution(paper_lines(10), { constraint("C", 1) })
        end)
        harness.assert_true(again.settle > 10, "saved while the settling solve was in flight")
        harness.assert_eq(made.essential.paper.mode, "make", "\"make\" stands")
    end,
})

table.insert(cases, {
    name = "essential pump: the flat-price plan stands where the cheap dump only made the plan larger",
    run = function()
        -- One B becomes four S on a hundred machines. At the norm's prices that
        -- is the plan (100 machines and 4 units at the source tier: 5.6, against
        -- 1024 for letting the B out): 101 machines, 4 units left over. With
        -- every dump at the waste tier the B is let out where it is: 1 machine,
        -- 1 unit left over. Smaller and less left over, so that plan stands.
        local solution = new_solution(rework_lines(4, 100), target(1))
        pump(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        local flat = solution.essential.flat
        harness.assert_eq(flat.phase, "done", "the question is settled")
        harness.assert_eq(flat.mode, "flat", "the flat-price plan stands")
        harness.assert_near(flat.base.machines, 101, 1e-3, "the plan of the price table: machines")
        harness.assert_near(flat.base.surplus, 4, 1e-4, "the plan of the price table: left over")
        harness.assert_near(flat.base.unavoidable, 4, 1e-4, "all of it at an unavoidable position")
        harness.assert_near(flat.result.machines, 1, 1e-3, "the flat-price plan: machines")
        harness.assert_near(flat.result.surplus, 1, 1e-4, "the flat-price plan: left over")
        harness.assert_near(value(solution, "recipe/r_t/normal"), 1, 1e-6, "the target is made")
        harness.assert_near(value(solution, "recipe/r_b/normal"), 0, 1e-4, "the by-product is not worked on")
        harness.assert_near(value(solution, vk.surplus_sink(key("B"))), 1, 1e-4, "it is let out")
        harness.assert_near(value(solution, vk.surplus_sink(key("S"))), 0, 1e-4, "nothing else is")
        -- The standing problem is the one that was solved: no dump-side classes.
        harness.assert_eq(cost(solution, vk.surplus_sink(key("S"))), ELASTIC, "dump price of S in the standing build")
        harness.assert_eq(solution.essential_held, nil, "nothing is held aside any more")

        -- A target edit starts the cycle over, and ends on the same answer.
        solution.constraints[1].limit_amount_per_second = 2
        solution.solver_state = "ready"
        pump(solution, nil, 1)
        harness.assert_eq(solution.essential.flat, nil, "a target edit drops the decision")
        harness.assert_eq(cost(solution, vk.surplus_sink(key("S"))), SOURCE, "the cycle starts from the price table")
        pump(solution)
        harness.assert_eq(solution.essential.flat.mode, "flat", "the flat-price plan stands again")
        harness.assert_near(value(solution, vk.surplus_sink(key("B"))), 2, 1e-4, "at the new target")
        harness.assert_near(value(solution, "recipe/r_b/normal"), 0, 1e-4, "the by-product is not worked on")
    end,
})

table.insert(cases, {
    name = "essential pump: the plan of the price table is put back where the flat-price plan is no better",
    run = function()
        -- Half an S per B: working the B off halves what is left over, and at
        -- one flat price it is still the cheaper plan (100 machines and 512,
        -- against 1024). Both solves give the same plan, so the first stands.
        local same_plan = new_solution(rework_lines(0.5, 100), target(1))
        local builds = pump_counting_builds(same_plan)
        harness.assert_eq(same_plan.solver_state, "finished", "solver_state")
        local flat = same_plan.essential.flat
        harness.assert_eq(flat.phase, "done", "the question is settled")
        harness.assert_eq(flat.mode, nil, "the plan of the price table stands")
        harness.assert_near(flat.result.machines, flat.base.machines, 1e-3, "the flat-price plan is the same size")
        harness.assert_near(value(same_plan, "recipe/r_b/normal"), 100, 1e-3, "the by-product is worked off")
        harness.assert_near(value(same_plan, vk.surplus_sink(key("S"))), 0.5, 1e-4, "half a unit is left over")
        -- Put back as it was: the build with the dump-side classes, and its counts.
        harness.assert_eq(cost(same_plan, vk.surplus_sink(key("S"))), SOURCE, "dump price of S in the standing build")
        harness.assert_near(same_plan.quantity_of_machines_required["recipe/r_b/normal"], 100, 1e-3, "machine counts")
        harness.assert_eq(same_plan.essential_held, nil, "nothing is held aside any more")
        harness.assert_eq(builds, 4, "the plain build, the plan, its second opinion, and the plan put back")

        -- The same by-product on 40,000 machines per unit: at the norm's prices
        -- still worked off (625 + 0.5 against 1024), at one flat price let out
        -- (625 + 512 against 1024). That plan is far smaller -- and leaves
        -- twice as much over, so it does not replace the first.
        local more_left = new_solution(rework_lines(0.5, 40000), target(1))
        pump(more_left)
        harness.assert_eq(more_left.solver_state, "finished", "solver_state")
        flat = more_left.essential.flat
        harness.assert_eq(flat.mode, nil, "the plan of the price table stands")
        harness.assert_near(flat.result.machines, 1, 1e-2, "the flat-price plan runs one machine")
        harness.assert_near(flat.result.surplus, 1, 1e-4, "and leaves a whole unit over")
        harness.assert_near(value(more_left, "recipe/r_b/normal"), 40000, 1, "the by-product is worked off")
        harness.assert_near(value(more_left, vk.surplus_sink(key("S"))), 0.5, 1e-4, "half a unit is left over")
        harness.assert_near(value(more_left, vk.surplus_sink(key("B"))), 0, 1e-4, "no B is let out")
    end,
})

table.insert(cases, {
    name = "essential pump: no second opinion where nothing is let out at an unavoidable position",
    run = function()
        -- The by-product goes into a pure output: nothing is left over at all.
        local solution = new_solution({
            line("r_t", { item("T", 1), item("B", 1) }, { item("raw", 1) }),
            line("r_b", { item("out", 1) }, { item("B", 1) }),
        }, target(1))
        local builds = pump_counting_builds(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        harness.assert_eq(solution.essential.flat.phase, "done", "the question is settled")
        harness.assert_eq(solution.essential.flat.base, nil, "without a second solve")
        harness.assert_eq(builds, 2, "the plain build and the plan")
    end,
})

table.insert(cases, {
    name = "essential pump: a save and a load before every tick change nothing -- the flat-price second opinion",
    run = function()
        local _, taken, seen = pump_through_saves(function()
            return new_solution(rework_lines(4, 100), target(1))
        end)
        harness.assert_true(seen.flat > 5, "saved while the flat-price solve was in flight")
        harness.assert_eq(taken.essential.flat.mode, "flat", "the flat-price plan stands")

        local _, kept, again = pump_through_saves(function()
            return new_solution(rework_lines(0.5, 100), target(1))
        end)
        harness.assert_true(again.flat > 5, "saved while the flat-price solve was in flight")
        harness.assert_eq(kept.essential.flat.mode, nil, "the plan of the price table stands")
        -- The plan that was put back went through the save as well.
        harness.assert_true(getmetatable(kept.problem) ~= nil, "the restored problem has its metatable")
        harness.assert_eq(cost(kept, vk.surplus_sink(key("S"))), SOURCE, "and is the build of the price table")
    end,
})

table.insert(cases, {
    name = "essential pump: imports at one tier are told apart by a spread far below a machine's worth of them",
    run = function()
        -- M and N are both makeup positions of one loop: bringing either in
        -- costs the same tier. The two prices differ (so a solve does not split
        -- one import over both for no reason), by less than a machine per unit.
        local solution = new_solution({
            line("r_t", { item("T", 1) }, { item("M", 1) }),
            line("r_m1", { item("N", 1) }, { item("M", 1) }),
            line("r_m2", { item("M", 0.5) }, { item("N", 1) }),
        }, target(1))
        pump(solution)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        local m = cost(solution, vk.shortage_source(key("M")))
        local n = cost(solution, vk.shortage_source(key("N")))
        assert(m ~= n, "two imports of one tier carry the very same price")
        for name, price in pairs({ M = m, N = n }) do
            assert(price >= MAKEUP and price - MAKEUP < 2 ^ -6,
                ("import price of %s is %.17g: outside [makeup, makeup + one machine)"):format(name, price))
        end
    end,
})

table.insert(cases, {
    name = "essential pump: a temperature bridge's tie-break does not choose the machines",
    run = function()
        ---@param name string
        ---@param low number
        ---@param high number
        ---@param amount number
        local function steam(name, low, high, amount)
            return { type = "fluid", name = name, quality = "normal",
                minimum_temperature = low, maximum_temperature = high, amount_per_second = amount }
        end
        -- One T takes 1000 steam of any temperature from 100 to 500. Two
        -- boilers make it from the same raw water, one of them at half the
        -- rate per machine: 1 machine against 2. Each boiler's steam reaches
        -- the consumer over its own bridge, and the bridges' tie-break is paid
        -- per unit of steam: at the default width (up to 2^-10) a thousand
        -- units of it outweigh the machine (2^-6) whenever the two hashes are
        -- more than a sixtieth apart, so the slow boiler ran in one of the two
        -- arrangements below. Which temperature the fast boiler has must not
        -- matter.
        for _, hot_is_fast in ipairs({ true, false }) do
            local fast, slow = hot_is_fast and 400 or 200, hot_is_fast and 200 or 400
            local solution = new_solution({
                line("r_t", { item("T", 1) }, { steam("steam", 100, 500, 1000) }),
                line("r_fast", { steam("steam", fast, fast, 1000) }, { item("water", 1000) }),
                line("r_slow", { steam("steam", slow, slow, 500) }, { item("water", 500) }),
            }, target(1))
            pump(solution)
            local label = hot_is_fast and "fast boiler hot" or "fast boiler cold"
            harness.assert_eq(solution.solver_state, "finished", "solver_state, " .. label)
            harness.assert_near(value(solution, "recipe/r_t/normal"), 1, 1e-6, "the target is made, " .. label)
            harness.assert_near(value(solution, "recipe/r_fast/normal"), 1, 1e-4, "the fast boiler runs, " .. label)
            harness.assert_near(value(solution, "recipe/r_slow/normal"), 0, 1e-4, "the slow boiler stands, " .. label)
        end
    end,
})

table.insert(cases, {
    name = "essential is the norm of a new solution; an import keeps the norm it names",
    run = function()
        harness.assert_eq(save.default_solver_norm, "essential", "default_solver_norm")
        local solutions = {}
        local created = solutions[save.new_solution(solutions)]
        harness.assert_eq(created.solver_norm, "essential", "a new solution")

        -- Another tool's string, or one from before the setting existed, names
        -- no norm: a new solution like any other.
        local imported = solutions[save.import_solution(solutions,
            { name = "from elsewhere", constraints = {}, production_lines = {} })]
        harness.assert_eq(imported.solver_norm, "essential", "an import that names no norm")
        -- This mod's own string carries the user's choice.
        local kept = solutions[save.import_solution(solutions,
            { name = "shared", constraints = {}, production_lines = {}, solver_norm = "legacy" })]
        harness.assert_eq(kept.solver_norm, "legacy", "an import that names one")

        -- And the default is what the pump then runs: the new solution, given
        -- the barrel loop, is classified and priced by the essential norm.
        created.constraints = target(1)
        created.fixture_lines = barrel_lines()
        created.solver_state = "ready"
        local record = pump(created)
        harness.assert_eq(record.jobs, 1, "the classification ran")
        assert_barrel_plan(created, 1)
        assert_prices(created, BARREL_PRICES)
    end,
})

return cases
