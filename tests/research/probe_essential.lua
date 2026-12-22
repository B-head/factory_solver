---@diagnostic disable: undefined-global
-- Plans built on the canonical classification (tests/research/essential_set),
-- solved with the shipped interior-point method and read in physical units.
--
-- The classification says which intermediates a plan may import (ESSENTIAL: the
-- union of the atoms) and which it may not (DERIVED: always replaceable by
-- fabrication from more-upstream imports). The dump side mirrors it: a dump of an
-- essential-out material is unavoidable disposal, a dump of any other intermediate
-- is waste (the set could have processed it further).
--
-- Four plans use it:
--
--   gated          Derived imports have no hatch at all (hatch_exclude); essential
--                  imports and unavoidable dumps are priced like raw inputs (source
--                  tier); waste dumps keep the elastic tier; machines keep the
--                  recipe epsilon. One solve, plus the shipped target rescue when
--                  the baseline relaxed a target.
--   priced         Same, but a derived import keeps its hatch at elastic_cost * K
--                  (K = FS_DEFEAT_K, default 256, the shipped soft-gate value): a
--                  finite exchange rate between an avoidable import and the dumps
--                  / machines that avoiding it costs. This is the legacy soft-gate
--                  architecture with the heuristic reachability verdict, deficit
--                  seeds and catalyst closure replaced by the exact classification.
--   gated_l2       The gated hatch set under the shipped L2 shaping (a quadratic
--                  on the surviving imports and on every dump): what the QP does
--                  once the classification has decided WHERE the books may break.
--   lexicographic  Four solves with budget rows, the executable definition:
--                  target miss >> waste dumps >> essential imports + unavoidable
--                  dumps >> machines. (The derived-import tier above the waste
--                  dumps is always zero, so it is the same structural gate.)
--
-- Shipped norms can be driven next to them through manage/pre_solve's pump, and
-- every plan's escapes are classified with the same sets, so "defeat import"
-- means the same thing for all of them.
--
--   lua tests/research/probe_essential.lua <dump.lua> [norm,norm,...] [--line]
--   lua tests/research/probe_essential.lua <bundle.lua> --bundle "<name>" [norm,...] [--line]
--
--   norm list   shipped norms to drive for comparison (e.g. legacy,l1,l2);
--               omit or pass "-" for none.
--   --bundle    read one Solution out of a bundle16-style file
--               ({ [name] = { constraints, lines } }) instead of an explorer dump.
--   --line      print only the tab-separated RESULT line (corpus aggregation).
--
-- Environment: FS_PLANS=gated,priced restricts the classification-based plans
-- (default all four); FS_DEFEAT_K sets the priced plan's K; FS_TOL / FS_ITER
-- override the solve tolerance (1e-7) and iteration limit (800).

require "tests/headless_env"

local create_problem = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local lp = require "solver/linear_programming"
local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local fs_log = require "fs_log"
local es = require "tests/research/essential_set"

local TOL = tonumber(os.getenv("FS_TOL") or "") or 1e-7
local ITER = tonumber(os.getenv("FS_ITER") or "") or 800
-- Budget slack between lexicographic stages (the reference solver's values).
local BUDGET_REL, BUDGET_ABS = 1e-3, 1e-5
-- Face regularizer while a stage minimizes something other than machines.
local EPS_RECIPE = 2 ^ -20
-- Essential imports and unavoidable dumps cost what a raw input costs per slot.
local SOURCE_TIER = 1
-- "priced" plan: a derived import costs elastic_cost * DEFEAT_K per slot.
local DEFEAT_K = tonumber(os.getenv("FS_DEFEAT_K") or "") or 256
-- "gated_l2" plan: the shipped L2 constants (manage/pre_solve.lua).
local L2_QUAD, L2_FLOOR, L2_RECIPE_EPS = 2 ^ 11, 2 ^ -8, 2 ^ -10
-- Target rescue, as shipped (manage/pre_solve.lua M.target_rescue_step).
local RESCUE_TRIGGER, RESCUE_REL, RESCUE_ABS = 1e-6, 1e-3, 1e-6
-- A flow below this share of the plan's largest flow of its kind is solver dust.
local DUST = 1e-6

local path = arg[1]
if not path then
    io.stderr:write("usage: lua tests/research/probe_essential.lua <dump.lua> [norm,norm,...] [--bundle <name>] [--line]\n")
    os.exit(2)
end
local norm_list, line_only, bundle_name = nil, false, nil
do
    local i = 2
    while i <= #arg do
        if arg[i] == "--line" then line_only = true
        elseif arg[i] == "--bundle" then bundle_name = arg[i + 1]; i = i + 1
        elseif arg[i] ~= "-" then norm_list = arg[i] end
        i = i + 1
    end
end
local NAME = bundle_name or path:match("[^/\\]+$") or path

fs_log.set_sink(function() end)

local prob
if bundle_name then
    local bundle = assert(loadfile(path))()
    local entry = assert(bundle[bundle_name], "no such Solution in the bundle: " .. bundle_name)
    prob = { constraints = entry.constraints, normalized_lines = entry.lines }
else
    prob = assert(problem_dump.load_problem(path))
end

-- ---- classification -----------------------------------------------------------

local t_classify = os.clock()
local rin = es.classify(prob.constraints, prob.normalized_lines, { sign = 1 })
local rout = es.classify(prob.constraints, prob.normalized_lines, { sign = -1 })
t_classify = os.clock() - t_classify

local intermediate = {}
for _, key in ipairs(rin.rows) do intermediate[key] = true end
local gate_in = es.gated(rin)
-- Dumps the set cannot avoid; with an incomplete search fall back to the wider
-- "cannot be absorbed from scratch" set so nothing avoidable is called waste.
local legit_out = rout.complete and rout.essential or rout.nonproducible

-- ---- reading a solved plan in physical units ----------------------------------

---@class EssentialPlanRead
---@field state string
---@field target_miss number
---@field machines number
---@field active integer
---@field recipes integer
---@field slot_import number Every import, raws included, in slot units (the bundle16 fixture's tier sum).
---@field slot_surplus number Every surplus_sink flow in slot units.
---@field imports { material: string, amount: number, essential: boolean }[]
---@field dumps { material: string, amount: number, legit: boolean }[]

---@param problem Problem
---@param x table<string, number>
---@param state string
---@return EssentialPlanRead
local function read_plan(problem, x, state)
    local out = {
        state = state, target_miss = 0, machines = 0, active = 0, recipes = 0, imports = {}, dumps = {},
        slot_import = 0, slot_surplus = 0,
    }
    local imports, dumps = {}, {}
    local max_rate = 0
    for key, p in pairs(problem.primals) do
        if p.kind == "recipe" then
            local v = x[key] or 0
            out.recipes = out.recipes + 1
            out.machines = out.machines + v
            if v > max_rate then max_rate = v end
        end
    end
    for key, p in pairs(problem.primals) do
        local v = x[key] or 0
        if p.kind == "recipe" then
            if v > DUST * math.max(1, max_rate) then out.active = out.active + 1 end
        elseif p.kind == "elastic" or p.kind == "headroom" then
            out.target_miss = out.target_miss + math.abs(v)
        end
        -- The bundle16 fixture's tier sums: every import (raws included) and
        -- every surplus, in slot units.
        if p.kind == "shortage_source" or p.kind == "initial_source" then
            out.slot_import = out.slot_import + math.abs(v)
        elseif p.kind == "surplus_sink" then
            out.slot_surplus = out.slot_surplus + math.abs(v)
        end
        if p.kind ~= "recipe" and p.material and intermediate[p.material] then
            -- Physical amount = slot value times the escape's weight on its own row.
            local weight = math.abs((problem.subject_terms[key] or {})[p.material] or 1)
            if p.kind == "shortage_source" or p.kind == "initial_source" then
                imports[p.material] = (imports[p.material] or 0) + v * weight
            elseif p.kind == "surplus_sink" or p.kind == "final_sink" then
                dumps[p.material] = (dumps[p.material] or 0) + v * weight
            end
        end
    end
    local function settle(map, list, tag, class)
        local largest = 0
        for _, amount in pairs(map) do if amount > largest then largest = amount end end
        for material, amount in pairs(map) do
            if amount > DUST * math.max(1, largest) then
                list[#list + 1] = { material = material, amount = amount, [tag] = class[material] == true }
            end
        end
        table.sort(list, function(a, b)
            if a.amount ~= b.amount then return a.amount > b.amount end
            return a.material < b.material
        end)
    end
    settle(imports, out.imports, "essential", rin.essential)
    settle(dumps, out.dumps, "legit", legit_out)
    return out
end

local function failed(state)
    return {
        state = state, target_miss = -1, machines = -1, active = 0, recipes = 0, imports = {}, dumps = {},
        slot_import = -1, slot_surplus = -1,
    }
end

local function solve(problem)
    local state, vars = harness.solve_to_completion(lp, problem, { tolerance = TOL, iterate_limit = ITER })
    return state, vars and vars.x
end

-- ---- plans: gated / priced (one solve + target rescue) -----------------------

local function gated_options()
    return {
        deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
        hatch_exclude = gate_in,
    }
end

---Solve a build and, when it relaxed a target, run the shipped two-step rescue:
---measure the least target miss with a target-only objective, then re-solve at
---the plan's own costs under that budget.
---@param make_options fun(): table Fresh create_problem options for this plan.
---@return EssentialPlanRead
local function solve_with_rescue(make_options)
    local function build(extra)
        local options = make_options()
        local shape = options.shape
        options.shape = nil
        for key, value in pairs(extra or {}) do options[key] = value end
        local problem = create_problem.create_problem("essential", prob.constraints, prob.normalized_lines, nil, options)
        -- The target-only stage re-costs everything itself; shaping applies to the plan's own builds.
        if shape and not (extra and extra.target_only_objective) then shape(problem) end
        return problem
    end
    local function target_miss(problem, x)
        local sum = 0
        for key, p in pairs(problem.primals) do
            if p.kind == "elastic" or p.kind == "headroom" then sum = sum + math.abs(x[key] or 0) end
        end
        return sum
    end
    local problem = build()
    local state, x = solve(problem)
    if not x then return failed(state) end
    local t0 = target_miss(problem, x)
    if state == "finished" and t0 > RESCUE_TRIGGER then
        local stage1 = build({ target_only_objective = true })
        local state1, x1 = solve(stage1)
        if state1 == "finished" and x1 then
            local t_min = target_miss(stage1, x1)
            if t_min < t0 - RESCUE_TRIGGER then
                local rescued = build({ target_budget = t_min * (1 + RESCUE_REL) + RESCUE_ABS })
                local state2, x2 = solve(rescued)
                if x2 then
                    local plan = read_plan(rescued, x2, state2)
                    plan.rescued = true
                    return plan
                end
            end
        end
    end
    return read_plan(problem, x, state)
end

local function dump_cost(name)
    return legit_out[name] and SOURCE_TIER or create_problem.elastic_cost
end

local function plan_gated()
    return solve_with_rescue(function()
        local options = gated_options()
        options.shortage_cost_fn = function() return SOURCE_TIER end
        options.surplus_cost_fn = dump_cost
        return options
    end)
end

---The shipped L2 shaping (manage/pre_solve.lua constants) on the gated hatch set:
---a pure quadratic on the surviving imports and on every dump, free ports, the
---raised recipe tier. One QP solve -- the violation lock and the mode-compression
---fold of the shipped "l2" norm are left out, so this is the pre-fold answer.
local function plan_gated_l2()
    return solve_with_rescue(function()
        local options = gated_options()
        options.recipe_epsilon = L2_RECIPE_EPS
        options.shape = function(problem) create_problem.shape_l2(problem, L2_QUAD, L2_FLOOR) end
        return options
    end)
end

local function plan_priced()
    return solve_with_rescue(function()
        return {
            deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
            shortage_cost_fn = function(name)
                return gate_in[name] and create_problem.elastic_cost * DEFEAT_K or SOURCE_TIER
            end,
            surplus_cost_fn = dump_cost,
        }
    end)
end

-- ---- plan: lexicographic (four solves) ----------------------------------------

local function plan_lexicographic()
    local is_target = function(p) return p.kind == "elastic" or p.kind == "headroom" end
    local is_waste = function(p) return p.kind == "surplus_sink" and not legit_out[p.material] end
    local is_makeup = function(p)
        return p.kind == "shortage_source" or (p.kind == "surplus_sink" and legit_out[p.material] == true)
    end
    local is_machine = function(p) return p.kind == "recipe" end

    local budgets = {}
    local function build_stage(unit_fn)
        local problem = create_problem.create_problem("essential", prob.constraints, prob.normalized_lines, nil, gated_options())
        for _, p in pairs(problem.primals) do
            if unit_fn(p) then p.cost = 1
            elseif p.kind == "recipe" or p.kind == "bridge" then p.cost = EPS_RECIPE
            else p.cost = 0 end
        end
        for i, b in ipairs(budgets) do
            local dual = "|essential_budget|" .. i
            problem:add_upper_limit_constraint(dual, b.limit)
            for key, p in pairs(problem.primals) do
                if b.fn(p) then problem:add_subject_term(key, dual, 1) end
            end
        end
        return problem
    end
    local function total(problem, x, fn)
        local sum = 0
        for key, p in pairs(problem.primals) do
            if fn(p) then sum = sum + math.abs(x[key] or 0) end
        end
        return sum
    end

    local problem, x, state
    for index, stage in ipairs({ { "target", is_target }, { "waste", is_waste }, { "makeup", is_makeup }, { "machines", is_machine } }) do
        problem = build_stage(stage[2])
        state, x = solve(problem)
        if state ~= "finished" or not x then return failed(stage[1] .. "-" .. tostring(state)) end
        if index < 4 then
            budgets[#budgets + 1] = { fn = stage[2], limit = total(problem, x, stage[2]) * (1 + BUDGET_REL) + BUDGET_ABS }
        end
    end
    return read_plan(problem, x, state)
end

-- ---- plan: a shipped norm through the pre_solve pump --------------------------

local function plan_shipped(norm)
    local solution = {
        name = "probe_essential", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = norm,
    }
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return prob.normalized_lines end
    local steps = 0
    local ok, err = pcall(function()
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            steps = steps + 1
            if steps > 60000 then error("livelock") end
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then return failed("errored: " .. tostring(err):sub(1, 60)) end
    local vars = solution.raw_variables
    if not (solution.problem and vars and vars.x) then return failed(tostring(solution.solver_state)) end
    return read_plan(solution.problem, vars.x, tostring(solution.solver_state))
end

-- ---- run ----------------------------------------------------------------------

local plans = {}
local function run(name, fn, ...)
    local t0 = os.clock()
    local ok, plan = pcall(fn, ...)
    if not ok then plan = failed("errored: " .. tostring(plan):sub(1, 60)) end
    plan.name = name
    plan.time = os.clock() - t0
    plans[#plans + 1] = plan
end
if norm_list then
    for norm in norm_list:gmatch("[^,]+") do run(norm, plan_shipped, norm) end
end
-- FS_PLANS=gated,priced restricts the classification-based plans (default: all four).
local wanted = os.getenv("FS_PLANS")
for _, plan in ipairs({
    { "gated", plan_gated },
    { "priced", plan_priced },
    { "gated_l2", plan_gated_l2 },
    { "lexicographic", plan_lexicographic },
}) do
    if not wanted or ("," .. wanted .. ","):find("," .. plan[1] .. ",", 1, true) then run(plan[1], plan[2]) end
end

-- ---- report -------------------------------------------------------------------

local function count(set)
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    return n
end

local function split(list, tag)
    local yes, no, yes_sum, no_sum = 0, 0, 0, 0
    for _, entry in ipairs(list) do
        if entry[tag] then yes, yes_sum = yes + 1, yes_sum + entry.amount
        else no, no_sum = no + 1, no_sum + entry.amount end
    end
    return yes, no, yes_sum, no_sum
end

if line_only then
    local fields = {
        "RESULT", "name=" .. NAME,
        "rows=" .. #rin.rows,
        "n0_in=" .. count(rin.nonproducible), "essential_in=" .. count(rin.essential), "atoms_in=" .. #rin.atoms,
        "n0_out=" .. count(rout.nonproducible), "essential_out=" .. count(rout.essential), "atoms_out=" .. #rout.atoms,
        "queries=" .. (rin.queries + rout.queries), "uncertified=" .. (rin.uncertified + rout.uncertified),
        "complete=" .. tostring(rin.complete and rout.complete),
        string.format("t_classify=%.3f", t_classify),
    }
    for _, plan in ipairs(plans) do
        local essential, defeat, essential_sum, defeat_sum = split(plan.imports, "essential")
        local legit, waste, legit_sum, waste_sum = split(plan.dumps, "legit")
        fields[#fields + 1] = string.format(
            "%s=%s|T=%.6g|M=%.6g|act=%d|ess=%d:%.6g|defeat=%d:%.6g|legit=%d:%.6g|waste=%d:%.6g|imp=%.6g|sur=%.6g|rescued=%s|t=%.2f",
            plan.name, (plan.state:gsub("%s+", "_")), plan.target_miss, plan.machines, plan.active,
            essential, essential_sum, defeat, defeat_sum, legit, legit_sum, waste, waste_sum,
            plan.slot_import, plan.slot_surplus, tostring(plan.rescued == true), plan.time)
    end
    io.write(table.concat(fields, "\t"), "\n")
    return
end

local function short(material)
    return material
end

io.write(string.format("%s\n", NAME))
io.write(string.format(
    "intermediates %d | import side: %d not producible from raws, %d essential in %d atoms, %d derived | dump side: %d not absorbable, %d essential in %d atoms\n",
    #rin.rows, count(rin.nonproducible), count(rin.essential), #rin.atoms, count(rin.derived),
    count(rout.nonproducible), count(rout.essential), #rout.atoms))
io.write(string.format("classification: %d cone queries, %d uncertified, %.2f s%s\n",
    rin.queries + rout.queries, rin.uncertified + rout.uncertified, t_classify,
    (rin.complete and rout.complete) and "" or "  (query budget ran out: gate narrowed to the raw-producible rows)"))
local function print_atoms(title, result)
    if #result.atoms == 0 then return end
    io.write(title, "\n")
    for _, atom in ipairs(result.atoms) do
        io.write("    { ", table.concat(atom, ", "), " }\n")
    end
end
print_atoms("  import-side atoms (a plan needs an import somewhere in each one it uses):", rin)
print_atoms("  dump-side atoms (a plan needs a dump somewhere in each one it feeds):", rout)

for _, plan in ipairs(plans) do
    io.write(string.format("\n== %-13s %s%s  target miss %.6g  machines %.6g  active recipes %d/%d  (%.2f s)\n",
        plan.name, plan.state, plan.rescued and " (target rescued)" or "", plan.target_miss, plan.machines, plan.active, plan.recipes, plan.time))
    local essential, defeat = split(plan.imports, "essential")
    io.write(string.format("   imports of intermediates: %d essential, %d DEFEAT\n", essential, defeat))
    for _, entry in ipairs(plan.imports) do
        io.write(string.format("      %-9s %14.6g /s  %s\n", entry.essential and "essential" or "DEFEAT", entry.amount, short(entry.material)))
    end
    local legit, waste = split(plan.dumps, "legit")
    io.write(string.format("   dumps of intermediates: %d unavoidable, %d waste\n", legit, waste))
    for _, entry in ipairs(plan.dumps) do
        io.write(string.format("      %-9s %14.6g /s  %s\n", entry.legit and "unavoid." or "waste", entry.amount, short(entry.material)))
    end
end
