-- Target-rescue (create_problem's target_only_objective / target_budget)
-- regressions: the all-zero target collapse and its lexicographic fix.
--
-- The single weighted LP trades the target against violations at the finite
-- exchange rate target_cost / elastic_cost = 2^20 / 2^10 = 1024. A target whose
-- chain unavoidably forces MORE than 1024 violation units per target unit is
-- therefore rationally abandoned: the LP keeps every recipe at zero and pays the
-- target elastic once -- and because the trade is linear, the collapse is
-- all-or-nothing (T relaxed in full, never partially). Measured on the explorer
-- corpus: 30/1678 problems, the identical set under the hard and the soft gate,
-- reference violations 1499.5 .. 3.8e7 per target unit -- all above 1024
-- (S:/tmp/corpus drill, 2026-06-12).
--
-- The fix is the lexicographic rescue in manage/pre_solve.lua
-- (M.target_rescue_step), whose two build switches are pinned here:
--   target_only_objective  stage 1 -- the target elastics become the only
--                          objective, so the solve measures T_min (the least
--                          violation the build can structurally reach);
--   target_budget          the lock -- one row sum(elastic) <= budget(T_min)
--                          that every later build carries, making the target
--                          hierarchically senior to every violation cost.
-- The in-game phase machinery runs across pre_solve's ticks (smoke-tested);
-- what the headless suite pins is the build-level behaviour of the switches
-- and the collapse economics they fix -- and, at the end of the file, the one
-- piece of that machinery that cannot be seen from a build: a rescue stage
-- whose solve does not converge is solved once more from a cold start
-- (M.target_rescue_retry).
--
-- Fixture: a mass-positive loop {J, Jin} whose throughput scales with the
-- target. r_t consumes 1 Jin and emits the target plus 3000 J; r_x converts
-- J -> Jin 1:1; r_b bootstraps Jin from nothing (catalyst fixtures need a
-- bootstrap source -- see tests/cases/lp_catalyst_loop_bootstrap.lua). Meeting
-- 1 T/s forces ~3000 units/s of surplus through the penalised |surplus_sink|
-- (J or Jin, whichever side dumps): 3000 * 2^10 ~ 2.9 * target_cost, so the
-- collapse is strictly cheaper for the baseline build.

local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local pre_solve = require "manage/pre_solve"

local function it(name, amount)
    return { type = "item", name = name, quality = "normal", amount_per_second = amount }
end
local function line(recipe, products, ingredients)
    return {
        recipe_typed_name = { type = "recipe", name = recipe, quality = "normal" },
        products = products, ingredients = ingredients,
        power_per_second = 0, pollution_per_second = 0,
    }
end

local function collapse_fixture()
    local lines = {
        line("r_t", { it("T", 1), it("J", 3000) }, { it("Jin", 1) }),
        line("r_x", { it("Jin", 1) }, { it("J", 1) }),
        line("r_b", { it("Jin", 0.001) }, {}),
    }
    local constraints = {
        { type = "item", name = "T", quality = "normal",
            limit_type = "equal", limit_amount_per_second = 1 },
    }
    return lines, constraints
end

local function sum_kind(problem, vars, kind)
    local total = 0
    for key, p in pairs(problem.primals) do
        if p.kind == kind then total = total + math.abs(vars.x[key] or 0) end
    end
    return total
end

local function solve(problem)
    return harness.solve_to_completion(lp, problem, { tolerance = 1e-7, iterate_limit = 600 })
end

local cases = {}

table.insert(cases, {
    name = "baseline collapses: a >1024-violations-per-unit target is abandoned in full",
    run = function()
        local lines, constraints = collapse_fixture()
        local problem = cp.create_problem("collapse-baseline", constraints, lines)
        local state, vars = solve(problem)
        harness.assert_eq(state, "finished", "solver_state")
        assert(vars, "expected packed variables")
        -- All-or-nothing: the elastic carries the WHOLE target, no recipe runs.
        harness.assert_near(sum_kind(problem, vars, "elastic"), 1, 1e-3,
            "target relaxed in full (the collapse)")
        harness.assert_near(vars.x["recipe/r_t/normal"] or 0, 0, 1e-3, "target recipe parked")
    end,
})

table.insert(cases, {
    name = "target_only_objective measures T_min = 0 on the same build",
    run = function()
        local lines, constraints = collapse_fixture()
        local problem = cp.create_problem("collapse-stage1", constraints, lines, nil,
            { target_only_objective = true })
        local state, vars = solve(problem)
        harness.assert_eq(state, "finished", "solver_state")
        assert(vars, "expected packed variables")
        -- The target is structurally reachable -- the collapse is economics,
        -- not reachability.
        harness.assert_near(sum_kind(problem, vars, "elastic"), 0, 1e-3,
            "stage 1 reaches the target")
    end,
})

table.insert(cases, {
    name = "target_budget locks the target: the chain runs and pays its dumps",
    run = function()
        local lines, constraints = collapse_fixture()
        local problem = cp.create_problem("collapse-rescued", constraints, lines, nil,
            { target_budget = 1e-6 })
        local state, vars = solve(problem)
        harness.assert_eq(state, "finished", "solver_state")
        assert(vars, "expected packed variables")
        harness.assert_true(sum_kind(problem, vars, "elastic") <= 2e-6,
            "target relaxation capped by the budget row")
        harness.assert_near(vars.x["recipe/r_t/normal"] or 0, 1, 1e-2,
            "target recipe runs at the requested rate")
        -- The violation bill the collapse was dodging is now actually paid.
        harness.assert_true(sum_kind(problem, vars, "surplus_sink") > 1024,
            "the >1024-unit surplus is carried, not dodged")
    end,
})

table.insert(cases, {
    name = "a non-collapsing build is untouched by the budget row",
    run = function()
        -- Cheap chain (no penalised escapes needed): the budget row is slack.
        local lines = {
            line("mk", { it("T", 1) }, { it("ore", 1) }),
        }
        local constraints = {
            { type = "item", name = "T", quality = "normal",
                limit_type = "equal", limit_amount_per_second = 1 },
        }
        local plain = cp.create_problem("no-collapse-plain", constraints, lines)
        local s1, v1 = solve(plain)
        local locked = cp.create_problem("no-collapse-locked", constraints, lines, nil,
            { target_budget = 1e-6 })
        local s2, v2 = solve(locked)
        harness.assert_eq(s1, "finished", "plain solver_state")
        harness.assert_eq(s2, "finished", "locked solver_state")
        assert(v1 and v2, "expected packed variables")
        harness.assert_near(v2.x["recipe/mk/normal"], v1.x["recipe/mk/normal"], 1e-4,
            "same recipe activity with and without the lock")
    end,
})

---Drive the real tick pump (pre_solve.forwerd_solve) over the collapse fixture
---with the solver wrapped: `fail(solution, raw)` is asked at the first
---iteration of every solve and may make that solve end "singular", the way a
---breakdown of the factorization does (no variables handed back). Returns the
---solution and one record per solve: the rescue phase it belonged to, whether
---it was warm-started, and how it ended.
---@param fail fun(solution: table, warm: boolean): boolean
---@return table solution
---@return { phase: string, warm: boolean, state: string }[] solves
local function pump_with_failures(fail)
    local lines, constraints = collapse_fixture()
    local solution = {
        name = "rescue-retry", constraints = constraints, production_lines = {},
        solver_state = "ready", solver_norm = "l1",
    }
    local solves = {}
    local failing = false
    local saved_solve, saved_lines = lp.solve, pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return lines end
    lp.solve = function(problem, state, iteration, raw, tolerance, limit)
        if state == "ready" then
            -- The preparation step of a new solve: `raw` is its seed.
            local phase = solution.target_rescue and solution.target_rescue.phase or "baseline"
            local warm = raw ~= nil
            failing = fail(solution, warm)
            solves[#solves + 1] = { phase = phase, warm = warm, state = "" }
        end
        local out_state, out_iteration, out_raw
        if failing and state ~= "ready" then
            out_state, out_iteration, out_raw = "singular", iteration, nil
        else
            out_state, out_iteration, out_raw = saved_solve(problem, state, iteration, raw, tolerance, limit)
        end
        solves[#solves].state = out_state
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
    return solution, solves
end

---@param solves { phase: string, warm: boolean, state: string }[]
---@return string
local function trail(solves)
    local parts = {}
    for _, solve_record in ipairs(solves) do
        parts[#parts + 1] = string.format("%s/%s/%s", solve_record.phase,
            solve_record.warm and "warm" or "cold", solve_record.state)
    end
    return table.concat(parts, " ")
end

table.insert(cases, {
    name = "pump: the rescue runs baseline, stage 1 and the locked re-solve, warm-started",
    run = function()
        local solution, solves = pump_with_failures(function() return false end)
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        harness.assert_eq(trail(solves),
            "baseline/cold/finished stage1/warm/finished resolve/warm/finished", "solves")
        harness.assert_eq(solution.target_rescue.retried, nil, "nothing was retried")
        harness.assert_near(solution.raw_variables.x["recipe/r_t/normal"] or 0, 1, 1e-2,
            "target recipe runs at the requested rate")
    end,
})

table.insert(cases, {
    name = "pump: a rescue stage that does not converge is solved again from a cold start",
    run = function()
        for _, stage in ipairs({ "stage1", "resolve" }) do
            local failed = false
            local solution, solves = pump_with_failures(function(s, warm)
                -- Only the warm-started solve of the stage breaks down.
                if warm and not failed and s.target_rescue and s.target_rescue.phase == stage then
                    failed = true
                    return true
                end
                return false
            end)
            harness.assert_true(failed, stage .. ": the stub fired")
            harness.assert_eq(solution.solver_state, "finished", stage .. ": solver_state")
            harness.assert_eq(solution.target_rescue.phase, "done", stage .. ": the rescue settled")
            harness.assert_eq(solution.target_rescue.retried, stage, stage .. ": the retried stage")
            local expected = stage == "stage1"
                and "baseline/cold/finished stage1/warm/singular stage1/cold/finished resolve/warm/finished"
                or "baseline/cold/finished stage1/warm/finished resolve/warm/singular resolve/cold/finished"
            harness.assert_eq(trail(solves), expected, stage .. ": solves")
            harness.assert_near(solution.raw_variables.x["recipe/r_t/normal"] or 0, 1, 1e-2,
                stage .. ": target recipe runs at the requested rate")
        end
    end,
})

table.insert(cases, {
    name = "pump: a rescue stage that fails cold as well stands as it is (one retry, no livelock)",
    run = function()
        local solution, solves = pump_with_failures(function(s)
            return s.target_rescue ~= nil and s.target_rescue.phase == "stage1"
        end)
        harness.assert_eq(solution.solver_state, "singular", "solver_state")
        harness.assert_eq(trail(solves),
            "baseline/cold/finished stage1/warm/singular stage1/cold/singular", "solves")
        harness.assert_eq(solution.raw_variables, nil, "no variables of a failed solve are kept")
    end,
})

return cases
