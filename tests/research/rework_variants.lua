-- The dump-price variants of the essential norm that tests/research/probe_rework.lua
-- measures, as a library: the wrapped problem builder, the variant table and
-- one run of the shipped pump under a variant. Also loaded by a preload file
-- when tests/audit audits such a plan (see docs/research/rework.md).
--
-- The norm's own second solve (EssentialState.flat, which came out of these
-- measurements) is switched off under every variant but "built", so that
-- "shipped" stays what it was when they were made: the plan of the price
-- table alone.

local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"

local M = {}

local WASTE = create_problem.elastic_cost -- 2^10, the waste tier
local UNAVOIDABLE_MULT = 1 / WASTE -- what the norm passes for an unavoidable dump

---@class ReworkVariant
---@field umult number? Multiplier on the waste tier for a dump at an unavoidable-surplus position (shipped 2^-10).
---@field waste number? The waste tier itself (shipped 2^10).
---@field allowance (fun(results: table<string, table>): number?)? Units of unavoidable-position surplus that keep the cheap price; the rest pays the waste tier. nil: the variant is skipped.
---@field needs string[]? Variants whose results `allowance` reads.
---@field second boolean? Leave the norm's second solve on.

---@type table<string, ReworkVariant>
M.VARIANTS = {
    -- The plan of the norm's price table (no second solve).
    shipped = {},
    -- The norm as it is built now, second solve included.
    built = { second = true },
    -- No dump-side classes: every surplus at the waste tier.
    flat = { umult = 1 },
    -- The unavoidable price between the two.
    u4 = { umult = 2 ^ -8 },
    u16 = { umult = 2 ^ -6 },
    u64 = { umult = 2 ^ -4 },
    u256 = { umult = 2 ^ -2 },
    -- The smallest factory on these imports: every surplus nearly free.
    small = { umult = 1, waste = 2 ^ -10 },
    -- The cheap price only for as much unavoidable surplus as the smallest
    -- factory lets out; beyond that an unavoidable surplus costs what any
    -- other does.
    allow_small = { needs = { "small" }, allowance = function(results)
        local small = results.small
        if not small or small.state ~= "finished" or not small.targets_ok then return nil end
        return small.solver_unavoidable
    end },
}

-- The variant in force, read by the wrapped builder below.
---@type { umult: number?, waste: number?, allowance: number? }?
local active = nil
---@param variant { umult: number?, waste: number?, allowance: number? }?
function M.set_active(variant) active = variant end
local ALLOW_ROW, ALLOW_EXCESS
M.ALLOW_EXCESS = "|probe_rework_excess|"
ALLOW_ROW, ALLOW_EXCESS = "|probe_rework_allowance|", "|probe_rework_excess|"

local real_create = create_problem.create_problem
---@diagnostic disable-next-line: duplicate-set-field
create_problem.create_problem = function(name, constraints, lines, forced, options)
    -- Only the shaped build of the essential norm carries both of these.
    if not (active and options and options.bridge_jitter and options.surplus_cost_overrides) then
        return real_create(name, constraints, lines, forced, options)
    end
    local copy = {}
    for key, value in pairs(options) do copy[key] = value end
    local unavoidable = {}
    local overrides = {}
    local umult = active.umult or UNAVOIDABLE_MULT
    for key, mult in pairs(options.surplus_cost_overrides) do
        if mult == UNAVOIDABLE_MULT then
            unavoidable[key] = true
            overrides[key] = umult
        else
            overrides[key] = mult
        end
    end
    copy.surplus_cost_overrides = overrides
    if active.waste then
        local class_cost = {}
        for key, value in pairs(options.class_cost or {}) do class_cost[key] = value end
        class_cost.surplus_sink = active.waste
        copy.class_cost = class_cost
    end
    local problem = real_create(name, constraints, lines, forced, copy)
    if active.allowance and not options.target_only_objective then
        local keys = {}
        for key, primal in pairs(problem.primals) do
            if primal.kind == "surplus_sink" and primal.material and unavoidable[primal.material] then keys[#keys + 1] = key end
        end
        table.sort(keys)
        if #keys > 0 then
            local waste = active.waste or WASTE
            problem:add_upper_limit_constraint(ALLOW_ROW, active.allowance)
            for _, key in ipairs(keys) do problem:add_subject_term(key, ALLOW_ROW, 1) end
            problem:add_objective(ALLOW_EXCESS, waste * (1 - umult), false, "surplus_sink")
            problem:add_subject_term(ALLOW_EXCESS, ALLOW_ROW, -1)
        end
    end
    return problem
end

-- Below this much surplus at unavoidable positions the norm asks for no second
-- solve; infinite switches it off.
local SECOND_ABS = pre_solve.essential_flat.abs

---One run of the shipped pump on the essential norm.
---@param prob AuditProblem
---@param second boolean? Leave the norm's second solve on.
---@return AuditPlan plan
---@return Solution solution
---@return integer steps
function M.solve(prob, second)
    local solution = {
        name = "rework", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = "essential",
    }
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return prob.lines end
    pre_solve.essential_flat.abs = second and SECOND_ABS or math.huge
    local steps = 0
    local ok, err = pcall(function()
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            steps = steps + 1
            if steps > 60000 then error("livelock") end
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    pre_solve.essential_flat.abs = SECOND_ABS
    if not ok then return { name = "essential", state = "errored", x = {}, error = tostring(err) }, solution, steps end
    local vars = solution.raw_variables
    return { name = "essential", state = tostring(solution.solver_state), x = (vars and vars.x) or {} }, solution, steps
end

---Solve a problem under each named variant in turn (a variant with an
---allowance reads the results of the ones before it).
---@param prob AuditProblem
---@param names string[]
---@param read fun(plan: AuditPlan, solution: Solution, steps: integer): table What to keep of a solve; must return the fields an allowance reads (state, targets_ok, solver_unavoidable).
---@return table<string, table> results
---@return table<string, AuditPlan> plans
function M.run(prob, names, read)
    local results, plans = {}, {}
    for _, name in ipairs(names) do
        local variant = M.VARIANTS[name]
        local allowance, skip = nil, false
        if variant.allowance then
            allowance = variant.allowance(results)
            if not allowance then skip = true end
        end
        if not skip then
            active = { umult = variant.umult, waste = variant.waste, allowance = allowance }
            local plan, solution, steps = M.solve(prob, variant.second)
            active = nil
            local result = read(plan, solution, steps)
            result.allowance = allowance
            results[name], plans[name] = result, plan
        end
    end
    return results, plans
end

---The solver's own count of what a finished solve lets out at the positions
---the norm prices cheap (slot units).
---@param plan AuditPlan
---@param solution Solution
---@return number
function M.solver_unavoidable(plan, solution)
    local total = 0
    local problem, es = solution.problem, solution.essential
    if problem and es and es.surplus then
        local keys = {}
        for key, primal in pairs(problem.primals) do
            if primal.kind == "surplus_sink" and primal.material and es.surplus[primal.material] then keys[#keys + 1] = key end
        end
        table.sort(keys)
        for _, key in ipairs(keys) do total = total + (plan.x[key] or 0) end
    end
    return total
end

---What a finished solve runs, brings in and lets out, by the solver's own
---variables (slot units; summed in key order).
---@param plan AuditPlan
---@param solution Solution
---@return { machines: number, import: number, surplus: number, unavoidable: number, miss: number }
function M.totals(plan, solution)
    local t = { machines = 0, import = 0, surplus = 0, unavoidable = M.solver_unavoidable(plan, solution), miss = 0 }
    local problem = solution.problem
    if not problem then return t end
    local keys = {}
    for key in pairs(problem.primals) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local primal, value = problem.primals[key], plan.x[key] or 0
        if primal.kind == "recipe" then t.machines = t.machines + value
        elseif primal.kind == "shortage_source" then t.import = t.import + value
        elseif primal.kind == "surplus_sink" and primal.material then t.surplus = t.surplus + value
        elseif primal.kind == "elastic" or primal.kind == "headroom" then t.miss = t.miss + math.abs(value) end
    end
    return t
end

-- "pick": the shipped plan stands unless the plan at one flat surplus price
-- is better on both counts -- fewer machines by more than PICK_MACHINES, and
-- no more let out, brought in or missed (within PICK_SLACK). The rule the
-- norm's second solve was built from, kept as two solves of the probe so the
-- two can be held against each other ("built").
M.PICK_MACHINES = 0.01
M.PICK_SLACK = 1e-4
M.PICK_ABS = 1e-6

---A candidate norm: one of the variants, or a rule over several solves.
---@param prob AuditProblem
---@param name string A variant name, or "pick".
---@return AuditPlan plan
---@return string chosen The variant whose plan stands.
function M.candidate(prob, name)
    if name ~= "pick" then
        local results, plans = M.run(prob, M.VARIANTS[name].needs and { M.VARIANTS[name].needs[1], name } or { name },
            function(plan, solution)
                return { state = plan.state, solver_unavoidable = M.solver_unavoidable(plan, solution),
                    targets_ok = M.totals(plan, solution).miss <= 2e-6 }
            end)
        if plans[name] then return plans[name], name end
        -- An allowance that could not be measured: the shipped plan stands.
        active = nil
        return (M.solve(prob)), "shipped"
    end
    active = nil
    local shipped, solution = M.solve(prob)
    if shipped.state ~= "finished" then return shipped, "shipped" end
    local a = M.totals(shipped, solution)
    if a.unavoidable <= M.PICK_ABS then return shipped, "shipped" end
    active = { umult = 1 }
    local flat, flat_solution = M.solve(prob)
    active = nil
    if flat.state ~= "finished" then return shipped, "shipped" end
    local b = M.totals(flat, flat_solution)
    local function no_more(x, y) return x <= y * (1 + M.PICK_SLACK) + M.PICK_ABS end
    if b.machines < a.machines * (1 - M.PICK_MACHINES) and no_more(b.surplus, a.surplus)
        and no_more(b.import, a.import) and no_more(b.miss, a.miss) then
        return flat, "flat"
    end
    return shipped, "shipped"
end

return M
