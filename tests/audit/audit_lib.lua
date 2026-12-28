---@diagnostic disable: undefined-global
-- Plan audit: read ANY solved plan back as the books a player would read, and
-- render them as an audit sheet a reviewer (a person or a model) can judge.
--
-- The headless suite checks that the LP is solved; the smoke test checks that
-- the mod's layers agree. Neither answers the question the maintainer used to
-- answer by eye: "is this plan one I would actually build?" This module is the
-- reading half of that review. It deliberately knows nothing about how a plan
-- was obtained:
--
--   * the LEDGER is recomputed from the recipe rates alone (machines per recipe
--     times the per-second amounts of the normalized lines), exactly like
--     manage/report.lua does for the GUI totals. No escape variable, cost tier or
--     solver-side classification is read, so a sheet means the same thing for a
--     shipped norm, a research formulation, the reference solver, or numbers typed
--     in from another calculator;
--   * the STRUCTURE facts (can the placed recipes make this material at all, is
--     it on a loop that cannot sustain itself) come from the exact classification
--     in tests/research/essential_set, which depends only on the recipes;
--   * four REFERENCE plans stand next to the audited one. "tighten" is a proof
--     about the audited plan itself: what can be removed from its books while
--     nothing in them grows. "strict", "sparing" and "lax" bracket the open
--     question, import-or-make: "strict" never imports what the recipes can make
--     and never discards what they can use, "sparing" does the same but buys as
--     little loop makeup as it can, "lax" breaks the books wherever that is
--     cheapest. They are evidence for the reviewer, not the answer.
--
-- Nothing here is shipped, and nothing shipped requires it.

require "tests/headless_env"

local create_problem = require "solver/create_problem"
local lp = require "solver/linear_programming"
local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local problem_dump = require "tests/problem_dump"
local tn = require "manage/typed_name"
local es = require "tests/research/essential_set"

local M = {}

-- A recipe below this share of the plan's busiest recipe carries no real flow
-- (the interior-point method leaves ~1e-9 on a recipe that is zero at the optimum).
M.IDLE_REL, M.IDLE_ABS = 1e-6, 1e-9
-- A material is balanced when its net is within this share of its own throughput.
M.BALANCE_REL = 1e-5
-- A material is not part of the plan when its whole throughput is below this
-- share of the largest throughput of its kind (item / fluid / heat).
M.RESIDUE_REL = 1e-7
-- An imbalance is a trace when it is below this share of the material's own
-- flow (and small next to what was asked, see TRACE_SHARE_ASKED), or below
-- TRACE_SCALE of the plan's largest flow: real in the numbers (a
-- formulation that smears, or an interior-point solve that leaves a zero recipe
-- at 1e-8, produces them), but nothing a builder would act on. Listed apart and
-- never a finding. The smallest imbalance in the hand-built factories (a seed
-- surplus, a makeup chunk) is 4e-4 of its plan's largest flow.
M.TRACE_SHARE = 1e-2
M.TRACE_SCALE = 1e-6
-- The share of its own flow says how small an imbalance is next to what the
-- plan moves of that material, and a plan decides how much it moves: a loop
-- that passes 1667 units/s of hydrogen round makes the 6.7 units/s it is short
-- of 0.4% of the flow, and the same 6.7 units/s are all of the flow in a plan
-- that does not run the loop. So the share alone must not hide an amount that
-- counts next to what was asked. An imbalance under TRACE_SHARE of its own
-- flow is a trace only when it is also under this share of the largest target
-- (in slot units, like TRACE_ASKED below). The largest amounts that the
-- interior-point method was seen to leave on a row with a flow through it are
-- 4e-4 of the largest target.
M.TRACE_SHARE_ASKED = 1e-3
-- Two more kinds of residue are traces. An imbalance within this many times the
-- solver's own feasibility tolerance (its relative primal residual, times
-- 1 + |targets|) is not something the solve decided. And a material that only
-- idle recipes touch (directly, or through a temperature bridge) has no flow
-- but what those recipes' residue leaves.
M.TRACE_FEASIBILITY = 10
-- The same residue seen from the request: the interior-point method leaves a
-- recipe that is zero at the optimum at about tolerance / its reduced cost, a
-- millionth of a machine or so, and the flows of such a recipe are imbalances
-- nobody decided. A flow below this share of what was asked (the largest
-- target, in slot units) is residue, and so is a recipe under IDLE_MACHINES
-- whose every flow is. Measured against the request, not the plan: a plan can
-- move a million units of water for a target of one item, and an import of half
-- an item must stay visible there.
M.TRACE_ASKED = 1e-5
M.IDLE_MACHINES = 1e-4
-- Two plans are the same plan when machines and every imbalance agree this closely.
M.SAME_REL = 5e-3
-- A target counts as met within this relative miss (the shipped rescue budget is 1e-3).
M.TARGET_REL, M.TARGET_ABS = 2e-3, 2e-6

M.SOLVE_TOL, M.SOLVE_ITER = 1e-7, 800
-- Target rescue, as shipped (manage/pre_solve.lua M.target_rescue_step).
local RESCUE_TRIGGER, RESCUE_REL, RESCUE_ABS = 1e-6, 1e-3, 1e-6
-- Strict plan: a makeup import and an unavoidable discard cost what a raw input costs.
local SOURCE_TIER = 1
-- Trim plan: head-room on the machine caps, so the audited plan sits strictly
-- inside them (a cap that is tight on both sides leaves the interior-point
-- method no interior).
M.CAP_SLACK = 1e-3
-- Tighten and trim plans: head-room on the cap of an audited import or surplus.
-- As small as the interior-point method takes: with none, 51 of 1678 tighten
-- solves do not finish; with a thousandth, a book of 48 units/s rises by 0.048
-- inside its cap and "pays" for the whole of a small book elsewhere. At this
-- value every one of those solves finishes and what is left of the effect is
-- caught by M.improvement, which adds the small rises up.
M.CAP_EPS = 1e-5
-- Tighten plan: an imbalance the audited plan does not have, or more of one it
-- has than its cap, costs this many times the shipped tier.
M.NEW_IMBALANCE_FACTOR = 2 ^ 8
-- Trim plan: what a unit of surplus costs. Next to nothing (a machine costs
-- 2^-6, a unit of raw input 1): the plan asks which machines the targets need,
-- not which surplus is the cheaper one to let out.
M.TRIM_SURPLUS_COST = 2 ^ -20
-- Trim plan: what a unit of an import the audited plan has costs -- what a unit
-- of raw input costs. Its amount is capped, not judged. At the shipped price
-- (2^10) a plan that pays hundreds of units of import for a small step would,
-- in the priced solve, buy itself an import it does not have (at 2^18 a unit)
-- with what switching that step off saves, and the result would not be the
-- audited plan with machines switched off.
M.TRIM_IMPORT_COST = 1
-- Lean plan: what a unit of anything that crosses the factory's edge costs (a
-- raw input, an import inside its cap, a surplus). Next to nothing: a machine
-- costs 2^-6, so the plan is the one with the fewest machines, and 16384 units
-- per second weigh what one machine does.
M.LEAN_FLOW_COST = 2 ^ -20

-- ---- names --------------------------------------------------------------------

local function vname(typed) return tn.typed_name_to_variable_name(typed) end

---Readable material name, built from the typed fields (never by parsing the key).
---@param typed TypedName|NormalizedAmount
---@return string
function M.material_label(typed)
    if typed.type == "fluid" then
        if typed.minimum_temperature == nil then return typed.name .. " (fluid)" end
        if typed.minimum_temperature == typed.maximum_temperature then
            return string.format("%s@%g", typed.name, typed.minimum_temperature)
        end
        return string.format("%s@%g..%g", typed.name, typed.minimum_temperature, typed.maximum_temperature)
    end
    if typed.quality and typed.quality ~= "normal" then
        return string.format("%s [%s]", typed.name, typed.quality)
    end
    return typed.name
end

---Readable recipe name.
---@param typed TypedName
---@return string
function M.recipe_label(typed)
    if typed.quality and typed.quality ~= "normal" then
        return string.format("%s [%s]", typed.name, typed.quality)
    end
    return typed.name
end

---Everything a line takes in per second at one machine (ingredients and fuel).
---@param line NormalizedProductionLine
---@return NormalizedAmount[]
local function each_in(line)
    local list = {}
    for _, a in ipairs(line.ingredients or {}) do list[#list + 1] = a end
    if line.fuel_ingredient then list[#list + 1] = line.fuel_ingredient end
    return list
end

---Everything a line puts out per second at one machine (products, burnt fuel, spent fluid).
---@param line NormalizedProductionLine
---@return NormalizedAmount[]
local function each_out(line)
    local list = {}
    for _, a in ipairs(line.products or {}) do list[#list + 1] = a end
    if line.fuel_burnt_result then list[#list + 1] = line.fuel_burnt_result end
    if line.fuel_spent_fluid then list[#list + 1] = line.fuel_spent_fluid end
    return list
end

M.each_in, M.each_out = each_in, each_out

---The key a plan names a placed recipe by (as the solver does).
---@param line NormalizedProductionLine
---@return string
function M.recipe_key(line) return vname(line.recipe_typed_name) end

---The key the solver and a ledger name a material by.
---@param typed TypedName
---@return string
function M.material_key(typed) return vname(typed) end

-- ---- problems -----------------------------------------------------------------

---@class AuditMarkers The player's markers, as a Solution holds them.
---@field surplus_allowed TypedName[]? "May be left over".
---@field purchase_allowed TypedName[]? "May be bought".

---@class AuditProblem
---@field id string Unique id: "<corpus>/<file stem>" or "bundle16/<name>".
---@field corpus string The set the problem comes from ("pyanodon", "space-age", "bundle16", ...).
---@field group string? What problems made the same way share: an explorer dump's configuration (its file name without the seed). nil for a problem that has none.
---@field title string
---@field constraints Constraint[]
---@field lines NormalizedProductionLine[] The placed recipes.
---@field bridges NormalizedProductionLine[] Temperature bridges the solver adds.
---@field all_lines NormalizedProductionLine[]
---@field meta table?
---@field surplus_allowed TypedName[]? The player's "may be left over" markers of the problem (Solution.surplus_allowed). nil = none.
---@field purchase_allowed TypedName[]? The player's "may be bought" markers (Solution.purchase_allowed). nil = none.
---@field slot_weight table<string, number>? Physical units per slot unit, per material key (filled on first use).

---@param id string
---@param title string
---@param constraints Constraint[]
---@param lines NormalizedProductionLine[]
---@param meta table?
---@param corpus string
---@param group string?
---@param markers AuditMarkers? The player's markers the problem comes with.
---@return AuditProblem
function M.new_problem(id, title, constraints, lines, meta, corpus, group, markers)
    local bridges = create_problem.create_temperature_bridges(lines)
    local all = {}
    for _, line in ipairs(lines) do all[#all + 1] = line end
    for _, line in ipairs(bridges) do all[#all + 1] = line end
    local function list(marks) return (marks and #marks > 0) and marks or nil end
    return {
        id = id, corpus = corpus, group = group, title = title, constraints = constraints, lines = lines, bridges = bridges,
        all_lines = all, meta = meta,
        surplus_allowed = list(markers and markers.surplus_allowed),
        purchase_allowed = list(markers and markers.purchase_allowed),
    }
end

---Load an explorer dump ({ meta, constraints, normalized_lines }). A dump may
---carry the player's markers as `surplus_allowed` / `purchase_allowed` (lists of
---TypedName, as on a Solution); the explorer writes none.
---@param path string
---@param corpus string? Corpus label used in the id (basenames collide between corpora).
---@return AuditProblem
function M.load_dump(path, corpus)
    local prob, kind, detail = problem_dump.load_problem(path)
    if not prob then error(string.format("cannot load %s: %s %s", path, tostring(kind), tostring(detail)), 0) end
    local stem = (path:match("[^/\\]+$") or path):gsub("%.lua$", "")
    corpus = corpus or (path:match("([^/\\]+)[/\\][^/\\]+$")) or "dump"
    local label = prob.meta and prob.meta.target_label or "?"
    -- The explorer names a dump seed_<seed>_<configuration> (problem_tag in
    -- tests/chain_explorer.lua), so what follows the seed is the same for every
    -- problem of one sweep: the group the problem belongs to.
    local seed, group = prob.meta and prob.meta.seed, nil
    if type(seed) == "number" and seed == math.floor(seed) then
        local prefix = string.format("seed_%d_", seed)
        if stem:sub(1, #prefix) == prefix and #stem > #prefix then group = stem:sub(#prefix + 1) end
    end
    return M.new_problem(corpus .. "/" .. stem, string.format("%s (%s, target %s)", stem, corpus, tostring(label)),
        prob.constraints, prob.normalized_lines, prob.meta, corpus, group, prob)
end

---Load one Solution out of a bundle16-style file ({ [name] = { constraints, lines } };
---an entry may carry `surplus_allowed` / `purchase_allowed` like a dump).
---@param path string
---@param name string
---@return AuditProblem
function M.load_bundle(path, name)
    local bundle = assert(loadfile(path))()
    local entry = assert(bundle[name], "no such Solution in the bundle: " .. tostring(name))
    return M.new_problem("bundle16/" .. name, name .. " (hand-built factory)", entry.constraints, entry.lines, nil, "bundle16", nil, entry)
end

---Names of the Solutions in a bundle file, sorted.
---@param path string
---@return string[]
function M.bundle_names(path)
    local names = {}
    for name in pairs(assert(loadfile(path))()) do names[#names + 1] = name end
    table.sort(names)
    return names
end

local IS_WINDOWS = package.config:sub(1, 1) == "\\"

---The files of a directory whose name matches a Lua pattern, as sorted paths.
---@param dir string
---@param pattern string e.g. "%.lua$"
---@return string[]
function M.list_files(dir, pattern)
    local command = IS_WINDOWS and ('dir /b "' .. dir .. '"') or ('ls -1 "' .. dir .. '"')
    local pipe = assert(io.popen(command))
    local paths = {}
    for name in pipe:lines() do
        name = name:gsub("%s+$", "")
        if name:match(pattern) then paths[#paths + 1] = dir .. "/" .. name end
    end
    pipe:close()
    table.sort(paths)
    return paths
end

-- ---- structure ----------------------------------------------------------------

---@class AuditStructure
---@field intermediate table<string, true>
---@field from_raws table<string, true> Intermediates the recipes can make from raw inputs alone.
---@field makeup table<string, true> Intermediates on a loop that cannot sustain itself (legitimate import positions).
---@field makeup_groups string[][] Each group needs one import somewhere inside it when the plan uses it.
---@field absorbable table<string, true> Intermediates the recipes can use up without leaving anything else over.
---@field discard table<string, true> Intermediates some plan must discard (legitimate discard positions).
---@field discard_groups string[][]
---@field complete boolean False when the exact search ran out of budget (sets are then conservative).
---@field no_import table<string, true> Imports a strict plan forbids.
---@field free_discard table<string, true> Discards a strict plan does not penalize.

---The exact, recipe-only classification of every intermediate (both sides).
---@param prob AuditProblem
---@return AuditStructure
function M.structure(prob)
    local rin = es.classify(prob.constraints, prob.lines, { sign = 1 })
    local rout = es.classify(prob.constraints, prob.lines, { sign = -1 })
    local s = {
        intermediate = {}, from_raws = {}, makeup = rin.essential, makeup_groups = rin.atoms,
        absorbable = {}, discard = rout.essential, discard_groups = rout.atoms,
        complete = rin.complete and rout.complete,
        no_import = es.gated(rin),
        free_discard = rout.complete and rout.essential or rout.nonproducible,
        queries = rin.queries + rout.queries, uncertified = rin.uncertified + rout.uncertified,
    }
    for _, key in ipairs(rin.rows) do
        s.intermediate[key] = true
        if not rin.nonproducible[key] then s.from_raws[key] = true end
        if not rout.nonproducible[key] then s.absorbable[key] = true end
    end
    return s
end

-- ---- plans --------------------------------------------------------------------

---@class AuditPlan
---@field name string
---@field state string Terminal solver state, or "given" for numbers read from a file.
---@field x table<string, number> Machines per recipe key (bridges: flow per second).
---@field rescued boolean?
---@field closed boolean? Tighten, trim, lean and keep plans: the closed solve finished, false when the priced one was needed.
---@field tolerance number? Tighten, trim, lean and keep plans: what the solve's convergence test lets a row be off by, per second.
---@field held table<string, true>? Trim, lean and keep plans: the materials that may not leave in a larger amount than in the audited plan (target materials; for the keep plan, every material).
---@field error string?

local function target_miss(problem, x)
    local sum = 0
    for key, p in pairs(problem.primals) do
        if p.kind == "elastic" or p.kind == "headroom" then sum = sum + math.abs(x[key] or 0) end
    end
    return sum
end

local function solve(problem)
    local state, vars = harness.solve_to_completion(lp, problem, { tolerance = M.SOLVE_TOL, iterate_limit = M.SOLVE_ITER })
    return state, vars and vars.x
end

---One solve at the plan's own costs, then the shipped two-step target rescue when
---that solve gave up part of a target.
---@param prob AuditProblem
---@param make_options fun(): table
---@return string state
---@return table<string, number>? x
---@return boolean rescued
local function solve_with_rescue(prob, make_options)
    local function build(extra)
        local options = make_options()
        for key, value in pairs(extra or {}) do options[key] = value end
        return create_problem.create_problem("audit", prob.constraints, prob.lines, nil, options)
    end
    local problem = build()
    local state, x = solve(problem)
    if not x then return state, nil, false end
    local t0 = target_miss(problem, x)
    if state == "finished" and t0 > RESCUE_TRIGGER then
        local stage1 = build({ target_only_objective = true })
        local state1, x1 = solve(stage1)
        if state1 == "finished" and x1 then
            local t_min = target_miss(stage1, x1)
            if t_min < t0 - RESCUE_TRIGGER then
                -- The first solve gave the target up although it can be met, so
                -- it is not this formulation's plan; when the budgeted solve
                -- does not finish either, there is none to show (reported as
                -- "not available", not as a plan that misses the target).
                local rescued = build({ target_budget = t_min * (1 + RESCUE_REL) + RESCUE_ABS })
                local state2, x2 = solve(rescued)
                return state2, x2, true
            end
        end
    end
    return state, x, false
end

---Reference plan "strict": make everything the recipes can make, use everything
---they can use. An import exists only at a loop-makeup position and costs what a
---raw input costs; a surplus the recipes cannot avoid costs the same; every other
---surplus costs the shipped elastic tier; machines keep the recipe epsilon.
---@param prob AuditProblem
---@param structure AuditStructure
---@return AuditPlan
function M.plan_strict(prob, structure)
    local ok, state, x, rescued = pcall(solve_with_rescue, prob, function()
        return {
            deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
            hatch_exclude = structure.no_import,
            shortage_cost_fn = function() return SOURCE_TIER end,
            surplus_cost_fn = function(name)
                return structure.free_discard[name] and SOURCE_TIER or create_problem.elastic_cost
            end,
        }
    end)
    if not ok then return { name = "strict", state = "errored", x = {}, error = tostring(state) } end
    return { name = "strict", state = state, x = x or {}, rescued = rescued }
end

---Reference plan "sparing": the strict plan with the makeup priced the way the
---problem definition ranks it -- an import, also a legitimate one, weighs far
---more than a surplus the recipes could have used up, and that far more than
---machines. It buys as little loop makeup as it can and lets out what that
---leaves over, where the strict plan buys makeup to use a surplus up.
---@param prob AuditProblem
---@param structure AuditStructure
---@return AuditPlan
function M.plan_sparing(prob, structure)
    local ok, state, x, rescued = pcall(solve_with_rescue, prob, function()
        return {
            deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
            hatch_exclude = structure.no_import,
            shortage_cost_fn = function() return create_problem.elastic_cost * M.MAKEUP_OVER_SURPLUS end,
            surplus_cost_fn = function(name)
                return structure.free_discard[name] and SOURCE_TIER or create_problem.elastic_cost
            end,
        }
    end)
    if not ok then return { name = "sparing", state = "errored", x = {}, error = tostring(state) } end
    return { name = "sparing", state = state, x = x or {}, rescued = rescued }
end

---Reference plan "lax": the plain build. Every intermediate may be imported or
---discarded at one flat price, so the books break wherever that is cheapest.
---@param prob AuditProblem
---@return AuditPlan
function M.plan_lax(prob)
    local ok, state, x, rescued = pcall(solve_with_rescue, prob, function()
        return { deficit_seeding = false, catalyst_closure = false, reachability_gating = false }
    end)
    if not ok then return { name = "lax", state = "errored", x = {}, error = tostring(state) } end
    return { name = "lax", state = state, x = x or {}, rescued = rescued }
end

---Add the rows both box plans share: a cap on every listed escape at the
---audited amount, and the target lock (the shipped rescue's budget row), so a
---single weighted solve cannot trade a target away for a saving in the books.
---
---The cap is the audited amount, with no more head-room than M.CAP_EPS of it.
---More of an audited imbalance stays possible through a second escape beside
---the capped one, at the price of a new imbalance: a wider cap instead lets the
---solve buy a small row's improvement with a rise of a large row inside it
---(0.1% of 48 units/s of makeup is more than a whole by-product surplus), and
---the result reads as "improved, nothing made worse". The second escape also
---keeps the interior the interior-point method needs when the audited plan
---sits on its caps.
---@param problem Problem
---@param audited AuditLedger
---@param cap table<string, table<string, number>> Escape kind -> material key -> audited amount per second.
---@param closed boolean? No second escape: nothing passes a cap at any price (M.plan_trim's first solve).
local function box(problem, audited, cap, closed)
    local miss = {}
    for _, target in ipairs(audited.targets) do
        local short = math.max(0, target.required - (target.made + target.imported))
        miss[target.constraint_key] = (miss[target.constraint_key] or 0) + short
    end
    local budget, relaxers, escapes = 0, {}, {}
    for key, primal in pairs(problem.primals) do
        local caps = cap[primal.kind]
        if caps and caps[primal.material] then escapes[#escapes + 1] = key end
        if primal.kind == "elastic" or primal.kind == "headroom" then
            relaxers[#relaxers + 1] = key
            -- Denominated in slot units, like the escapes: its one row coefficient is the weight.
            local weight = 1
            for _, coefficient in pairs(problem.subject_terms[key]) do weight = math.abs(coefficient) end
            budget = budget + (miss[primal.material] or 0) / weight
        end
    end
    table.sort(relaxers)
    table.sort(escapes)
    local lock = "|audit_target_lock|"
    problem:add_upper_limit_constraint(lock, budget * (1 + RESCUE_REL) + RESCUE_ABS)
    for _, key in ipairs(relaxers) do problem:add_subject_term(key, lock, 1) end
    for _, key in ipairs(escapes) do
        local primal = problem.primals[key]
        local terms = {}
        for dual, coefficient in pairs(problem.subject_terms[key]) do terms[dual] = coefficient end
        -- The escape is denominated in slot units: physical flow = weight * variable.
        local weight = math.abs(terms[primal.material])
        local row = "|audit_cap|" .. key
        problem:add_upper_limit_constraint(row, cap[primal.kind][primal.material] * (1 + M.CAP_EPS))
        problem:add_subject_term(key, row, weight)
        if not closed then
            local over = "|audit_over|" .. key
            problem:add_objective(over, create_problem.elastic_cost * M.NEW_IMBALANCE_FACTOR, false, primal.kind, primal.material)
            for dual, coefficient in pairs(terms) do problem:add_subject_term(over, dual, coefficient) end
        end
    end
end

---What the audited books bring in and let out, under the keys that own a
---solver's escape for it: the amounts a box plan caps.
---
---M.ledger writes a fluid's shortage and surplus under the key where the
---structure of the recipe set puts them. For a shortage that key always owns
---an import escape. For a surplus it need not: a fluid is let out under the
---temperature it is made at, while its unavoidable-surplus position can be the
---range a consumer takes, a row that create_problem gives no surplus escape. A
---cap there would cap nothing, and the box would close the escape the plan
---uses. So a surplus the books moved (AuditLedger.surplus_moves) is capped
---under the key it was moved from. The result of the solve is read back like
---the audited plan (M.improvement, M.trimmed), with the surplus moved again.
---@param audited AuditLedger
---@param residue boolean Also what reads as balanced: a material can be off by a billionth.
---@return table<string, number> import Per material key, per second.
---@return table<string, number> export
local function escape_amounts(audited, residue)
    local import, export = {}, {}
    for key, m in pairs(audited.materials) do
        if m.role == "intermediate" then
            if m.net < 0 and (residue or m.status == "import") then import[key] = -m.net end
            if m.net > 0 and (residue or m.status == "export") then export[key] = m.net end
        end
    end
    for _, move in ipairs(audited.surplus_moves) do
        local back = math.min(move.amount, export[move.to] or 0)
        if back > 0 then
            export[move.to] = export[move.to] - back
            if not (export[move.to] > 0) then export[move.to] = nil end
            export[move.from] = (export[move.from] or 0) + back
        end
    end
    return import, export
end

---The audited plan's imbalanced intermediates, as caps for a box plan.
---@param audited AuditLedger
---@return table<string, table<string, number>>
local function audited_caps(audited)
    local import, export = escape_amounts(audited, false)
    return { shortage_source = import, surplus_sink = export }
end

---One solve of the tighten plan (M.plan_tighten).
---@param prob AuditProblem
---@param audited AuditLedger
---@param closed boolean See M.plan_tighten.
---@return string state
---@return table<string, number>? x
---@return number tolerance What the solve's convergence test lets a row be off by.
local function tighten_solve(prob, audited, closed)
    local cap = audited_caps(audited)
    local no_import, no_export
    if closed then
        -- Whatever the audited books bring in or let out, residue included (a
        -- material that reads as balanced can be off by a billionth): each
        -- keeps its escape, capped at that amount. Nothing else has one.
        local import, export = escape_amounts(audited, true)
        cap, no_import, no_export = { shortage_source = import, surplus_sink = export }, {}, {}
        for key in pairs(audited.materials) do
            if not import[key] then no_import[key] = true end
            if not export[key] then no_export[key] = true end
        end
    end
    local problem = create_problem.create_problem("audit", prob.constraints, prob.lines, nil, {
        deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
        hatch_exclude = no_import, sink_exclude = no_export,
        shortage_cost_fn = function(name)
            return create_problem.elastic_cost * (cap.shortage_source[name] and 1 or M.NEW_IMBALANCE_FACTOR)
        end,
        surplus_cost_fn = function(name)
            return create_problem.elastic_cost * (cap.surplus_sink[name] and 1 or M.NEW_IMBALANCE_FACTOR)
        end,
    })
    box(problem, audited, cap, closed)
    -- The relative primal residual is measured against 1 + |right-hand side|,
    -- and here the right-hand side holds the caps of the box.
    local tolerance = M.SOLVE_TOL * (1 + problem:generate_limit_vector():euclidean_norm())
    local state, x = solve(problem)
    return state, x, tolerance
end

---Reference plan "tighten": the audited plan's own books are the box. Only the
---intermediates it imports may be imported and only those it lets out may
---leave, each no more than it does; inside that box the total imbalance is
---minimized at the shipped prices, then raw inputs and machines. A result that
---differs is better in some book and worse in none -- proof that the audited
---plan leaves something on the table, at any exchange rate between imports,
---surpluses and machines.
---
---Two solves, as in M.plan_trim. The first is closed: an imbalance the audited
---books do not have has no escape at all and an audited one cannot pass its
---cap, so nothing can be traded for a gain. Where that solve does not finish
---(a recipe pinned to exactly zero leaves the interior-point method no
---interior), the second prices those escapes instead (M.NEW_IMBALANCE_FACTOR).
---A price can be paid. M.improvement checks the books of such a plan against
---the audited ones, traces included: where nothing was bought the plan is a
---point of the closed problem and as good a proof; where something was, it is
---a trade, which proves nothing.
---@param prob AuditProblem
---@param audited AuditLedger
---@return AuditPlan
function M.plan_tighten(prob, audited)
    local ok, state, x, tolerance = pcall(tighten_solve, prob, audited, true)
    local closed = true
    if not ok or state ~= "finished" then
        ok, state, x, tolerance = pcall(tighten_solve, prob, audited, false)
        closed = false
    end
    if not ok then return { name = "tighten", state = "errored", x = {}, error = tostring(state) } end
    return { name = "tighten", state = state, x = x or {}, closed = closed, tolerance = tolerance }
end

---One solve of the trim plan (M.plan_trim) or of the lean plan (M.plan_lean).
---The two share the box: the targets stay met, an import is capped at what the
---audited plan brings in, a target material leaves in no larger amount, and
---what else leaves is next to free. They differ in what may run and in what
---is minimized.
---@param prob AuditProblem
---@param audited AuditLedger
---@param held table<string, true> The materials that may not leave in a larger amount (target materials; every material for the keep plan).
---@param closed boolean See M.plan_trim.
---@param lean boolean? The lean plan: every placed recipe, on any number of machines, and raw inputs and capped imports as cheap as a surplus.
---@param keep boolean? The keep plan: the lean plan with every surplus held as well (`held` names every intermediate).
---@return string state
---@return table<string, number>? x
---@return number tolerance What the solve's convergence test lets a row be off by.
local function trim_solve(prob, audited, held, closed, lean, keep)
    -- Every recipe with a rate, the ones the sheet labels idle too: the audited
    -- books count their flows, and a problem without them would have to bring
    -- those flows in from outside.
    local machines, lines = {}, {}
    for _, row in ipairs(audited.rows) do
        if row.machines > M.IDLE_ABS then
            machines[row.key] = row.machines
            lines[#lines + 1] = row.line
        end
    end
    if lean then machines, lines = {}, prob.lines end
    local import_cost = lean and M.LEAN_FLOW_COST or M.TRIM_IMPORT_COST
    local caps = audited_caps(audited)
    local cap = { shortage_source = caps.shortage_source, surplus_sink = {} }
    for key in pairs(held) do cap.surplus_sink[key] = caps.surplus_sink[key] end
    local no_import, no_export
    if closed then
        -- Whatever the audited books bring in, residue included (a material
        -- that reads as balanced can be short by a billionth): each keeps its
        -- escape, capped at that amount. Nothing else has one.
        local import, export = escape_amounts(audited, true)
        cap.shortage_source, no_import = import, {}
        for key in pairs(audited.materials) do
            if not cap.shortage_source[key] then no_import[key] = true end
        end
        if keep then
            -- The same for what leaves, as in the closed solve of
            -- M.plan_tighten: a surplus the audited books do not have has no
            -- escape at all.
            cap.surplus_sink, no_export = export, {}
            for key in pairs(audited.materials) do
                if not export[key] then no_export[key] = true end
            end
        end
    end
    local new_imbalance = create_problem.elastic_cost * M.NEW_IMBALANCE_FACTOR
    local problem = create_problem.create_problem("audit", prob.constraints, lines, nil, {
        deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
        hatch_exclude = no_import, sink_exclude = no_export,
        class_cost = lean and { initial_source = M.LEAN_FLOW_COST } or nil,
        shortage_cost_fn = function(name)
            return cap.shortage_source[name] and import_cost or new_imbalance
        end,
        surplus_cost_fn = function(name)
            if held[name] and not cap.surplus_sink[name] then return new_imbalance end
            return M.TRIM_SURPLUS_COST
        end,
    })
    box(problem, audited, cap, closed)
    local keys = {}
    for key, primal in pairs(problem.primals) do
        if primal.kind == "recipe" and machines[key] then keys[#keys + 1] = key end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local row = "|audit_trim|" .. key
        problem:add_upper_limit_constraint(row, machines[key] * (1 + M.CAP_SLACK))
        problem:add_subject_term(key, row, 1)
    end
    -- The relative primal residual is measured against 1 + |right-hand side|,
    -- and here the right-hand side holds the machine caps (trim) and the caps
    -- of the box.
    local tolerance = M.SOLVE_TOL * (1 + problem:generate_limit_vector():euclidean_norm())
    local state, x = solve(problem)
    return state, x, tolerance
end

---The two solves of M.plan_trim, for the trim plan, the lean plan or the keep plan.
---@param prob AuditProblem
---@param audited AuditLedger
---@param name string "trim" | "lean" | "keep"
---@return AuditPlan
local function plan_inside(prob, audited, name)
    local keep = name == "keep"
    local held, lean = {}, name == "lean" or keep
    for _, target in ipairs(audited.targets) do
        -- A plan that misses a target has nothing to trim: the lock would only
        -- hold it to its own miss, and a missed recipe target may name a recipe
        -- that does not run at all.
        if target.status ~= "met" then return { name = name, state = "skipped", x = {} } end
        -- The lean plan may let a target material out that it makes: a plan
        -- that hands the product on instead of using it up brings in nothing
        -- more, so it belongs under the floor (see M.plan_lean). A target
        -- material the audited plan brings in stays held (the raw input of an
        -- input budget, a material at a loop-makeup position, a material the
        -- target asks to be used up): the solver counts what is brought in
        -- towards the target, so brought in and let straight out it would
        -- meet the target on no machine. The books net the two and would read
        -- that target as missed (M.ledger).
        if not lean or target.role == "input" or target.imported > 0 then
            for key in pairs(target.keys or {}) do held[key] = true end
        end
    end
    if keep then
        -- Every intermediate is held: none leaves in a larger amount than the
        -- audited books show, and one they do not let out does not leave.
        for key in pairs(audited.materials) do held[key] = true end
    end
    local ok, state, x, tolerance = pcall(trim_solve, prob, audited, held, true, lean, keep)
    local closed = true
    if not ok or state ~= "finished" then
        ok, state, x, tolerance = pcall(trim_solve, prob, audited, held, false, lean, keep)
        closed = false
    end
    if not ok then return { name = name, state = "errored", x = {}, error = tostring(state) } end
    return { name = name, state = state, x = x or {}, closed = closed, tolerance = tolerance, held = held }
end

---Reference plan "trim": the audited plan with machines switched off. No recipe
---runs on more machines than the audited plan gives it, the targets stay met
---and no intermediate is brought in that the audited plan does not bring in,
---nor more of one; inside that, what is brought in (raw inputs and the audited
---imports alike) and machines are minimized. What leaves the factory is free
---to change and costs next to nothing -- except a target material, which may
---not leave in a larger amount than it does in the audited plan: a target is
---met by making or using the material, and a plan that lets it straight out
---(the ore of an input budget; a target material brought in and handed on) has
---switched the target off, not a machine.
---
---A result with fewer machines shows work the targets do not need: every raw
---input is drawn no more (a recipe that runs less draws less), so all those
---machines did was turn something that would have left the factory into
---something else that leaves it.
---
---Built from the recipes the audited plan gives a rate: a recipe at zero would
---need a cap of zero, which leaves the interior-point method no interior.
---Dropping it can only turn an intermediate into a raw input or a pure output
---of the smaller problem, and neither opens anything: what a capped recipe
---uses it uses no more of, and the books are read back on the full recipe set.
---
---Two solves. The first is closed: an intermediate the audited books do not
---bring in has no import escape at all, and an audited import cannot pass its
---cap at any price, so the result is the audited plan with machines switched
---off by construction. The audited plan itself is a feasible point of it, but
---only as far as two computations of the same books agree (the ledger's and
---the solver's), and an infeasible problem sends the interior-point method to
---its iteration limit. So when the closed solve does not finish, the second
---one prices those escapes instead (M.NEW_IMBALANCE_FACTOR, as M.plan_tighten
---does). A price can be paid: a plan of a hundred thousand machines saves more
---by switching them off than an import of a third of a unit costs at any price
---the solver takes, which is why the priced solve is not the first. M.trimmed
---reads the result back and rejects a plan that did bring in something new.
---@param prob AuditProblem
---@param audited AuditLedger
---@return AuditPlan
function M.plan_trim(prob, audited) return plan_inside(prob, audited, "trim") end

---Reference plan "lean": the fewest machines that meet the targets without
---bringing in more than the audited plan does. Any placed recipe may run, on
---any number of machines; no intermediate is brought in that the audited plan
---does not bring in, nor more of one. Raw inputs, the imports inside their
---caps and whatever leaves the factory cost next to nothing
---(M.LEAN_FLOW_COST), so what is minimized is the machines. A target material
---may leave too, where M.plan_trim holds it: a plan that makes the product and
---hands it on instead of using it up is smaller without bringing anything
---more in (pyanodon seed_129 cycle_scc ttrapdown h24: 2.7 machines against the
---3362.7 of the plan that burns the briquettes it was asked to make), and a
---floor that left it out would pass the larger plan as "what not importing
---costs". Which of those two a player wants is not decided here. The
---exception is a target material the audited plan itself brings in, which a
---plan could otherwise bring in and let straight out.
---
---Every plan that meets the targets on the audited plan's imports is a point
---of this problem, whatever norm made it and whatever it lets out. So the lean
---plan's machine count is a floor: when the audited plan is not much above it,
---no price on a surplus and no other choice of recipes makes the plan much
---smaller, and a reference plan that is much smaller gets there by bringing
---more in. That is the one question it answers (rule R7 of the rubric). It is
---not a plan to build: it draws raw input and lets surplus out without limit.
---
---The trim plan answers a narrower question (the audited plan's recipes, none
---on more machines) and misses a smaller plan that runs another recipe: 33 of
---335 essential plans that shrink when a surplus is priced low show under
---half of that in their trim plan (docs/research/objective-direction.md).
---
---Two solves, closed first, as M.plan_trim; M.leaned reads the result back.
---@param prob AuditProblem
---@param audited AuditLedger
---@return AuditPlan
function M.plan_lean(prob, audited) return plan_inside(prob, audited, "lean") end

---Reference plan "keep": the fewest machines that meet the targets inside the
---audited plan's own books. It is the lean plan's problem with what leaves
---held as well: no intermediate is brought in that the audited plan does not
---bring in, none leaves that it does not let out, and neither in a larger
---amount. Raw inputs, pure outputs and the imports and surpluses inside their
---caps cost next to nothing (M.LEAN_FLOW_COST), so what is minimized is the
---machines.
---
---Every plan that meets the targets while bringing in no more and letting out
---no more than the audited plan, of any material, is a point of this problem.
---So its machine count is a floor under all of them: when the audited plan is
---not much above it, a plan that is much smaller has to bring more in or let
---more out, of some material. That is the one question it answers (the second
---excuse of rule R7 of the rubric). M.plan_tighten asks about the books inside
---the same box (can one be lowered, nothing made worse), and reports fewer
---machines only where no raw input is drawn in a larger amount; this plan asks
---about the machines alone.
---
---Two solves, closed first, as M.plan_trim; M.leaned reads the result back
---(AuditPlan.held names every intermediate, so a result that lets anything
---out beyond the audited amount is outside the box and proves nothing).
---@param prob AuditProblem
---@param audited AuditLedger
---@return AuditPlan
function M.plan_keep(prob, audited) return plan_inside(prob, audited, "keep") end

---A shipped norm, driven through the real pre_solve pump, with the player's
---markers set as the screen sets them (only "legacy" and "essential" act on
---them, pre_solve.honors_surplus_allowed).
---@param prob AuditProblem
---@param norm string "legacy" | "l1" | "l2" | "l2_baseline" | "linf" | "batch" | "smart" | ...
---@param markers AuditMarkers? In place of the problem's own markers; a missing or empty list is no marker of that kind.
---@return AuditPlan
function M.plan_shipped(prob, norm, markers)
    local surplus_allowed, purchase_allowed = prob.surplus_allowed, prob.purchase_allowed
    if markers then surplus_allowed, purchase_allowed = markers.surplus_allowed, markers.purchase_allowed end
    local function list(marks) return (marks and #marks > 0) and marks or nil end
    local solution = {
        name = "audit", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = norm,
        surplus_allowed = list(surplus_allowed), purchase_allowed = list(purchase_allowed),
    }
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return prob.lines end
    local steps = 0
    local ok, err = pcall(function()
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            steps = steps + 1
            if steps > 60000 then error("livelock") end
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then return { name = norm, state = "errored", x = {}, error = tostring(err) } end
    local vars = solution.raw_variables
    return { name = norm, state = tostring(solution.solver_state), x = (vars and vars.x) or {} }
end

---A plan given as numbers: a Lua file returning { ["<recipe key>"] = machines, ... }
---(keys as manage/typed_name builds them, e.g. "recipe/iron-plate/normal").
---@param path string
---@return AuditPlan
function M.plan_from_file(path)
    local x = assert(loadfile(path))()
    return { name = "file:" .. (path:match("[^/\\]+$") or path), state = "given", x = x }
end

---@param prob AuditProblem
---@param structure AuditStructure
---@param name string
---@return AuditPlan
function M.plan(prob, structure, name)
    if name == "strict" then return M.plan_strict(prob, structure) end
    if name == "sparing" then return M.plan_sparing(prob, structure) end
    if name == "lax" then return M.plan_lax(prob) end
    local file = name:match("^file:(.+)$")
    if file then return M.plan_from_file(file) end
    return M.plan_shipped(prob, name)
end

-- ---- ledger -------------------------------------------------------------------

---@class AuditRecipeRow
---@field index integer
---@field key string
---@field label string
---@field machines number
---@field idle boolean
---@field bridge boolean
---@field line NormalizedProductionLine

---@class AuditMaterial
---@field key string
---@field label string
---@field typed table
---@field made number Per second, by every running recipe.
---@field used number
---@field net number made - used.
---@field makers { row: AuditRecipeRow, per: number }[] Every placed recipe that makes it.
---@field users { row: AuditRecipeRow, per: number }[]
---@field role "input"|"output"|"intermediate"
---@field status "balanced"|"import"|"export"|"unused"
---@field share number |net| as a share of the material's own flow.
---@field scale number |net| as a share of the plan's largest flow (both in the solver's slot units, so kinds compare).
---@field trace boolean An import / export that is numerical residue: below M.TRACE_SHARE of its own flow and below M.TRACE_SHARE_ASKED of what was asked, below M.TRACE_SCALE of the plan's largest flow, below M.TRACE_ASKED of what was asked, within the solver's feasibility tolerance, or on a material only idle recipes touch.

---@class AuditTarget
---@field label string
---@field kind "recipe"|"material"
---@field role "recipe"|"input"|"output"|"intermediate"|"absent" Where the target sits in the recipe set.
---@field limit_type string
---@field required number
---@field made number Recipe: machines. Material: per second made by placed recipes.
---@field used number Material targets: per second used by placed recipes.
---@field imported number Material targets: per second of the target material brought in.
---@field untouched boolean Material targets: placed recipes make or use the material, but none of them runs.
---@field status "met"|"short"|"over"|"unfilled"|"unknown"
---@field constraint_key string The constrained recipe / material key, as the solver names it.
---@field key string? Recipe targets: the recipe key.
---@field keys table<string, true>? Material targets: the material keys it covers.

---@class AuditLedger
---@field rows AuditRecipeRow[] Placed recipes, in the order placed.
---@field bridge_rows AuditRecipeRow[]
---@field materials table<string, AuditMaterial>
---@field order string[] Material keys, sorted by label.
---@field machines number
---@field running integer
---@field max_machines number
---@field targets AuditTarget[]
---@field slot_weight table<string, number> Physical units per slot unit, per material key.
---@field asked number The largest target, in slot units.
---@field surplus_moves AuditBridgeMove[] Surpluses of a fluid that the books carry under another key than the one they are made at (see bridge_flows and escape_amounts).

local ESCAPE_KINDS = { initial_source = true, final_sink = true, shortage_source = true, surplus_sink = true }

---How many physical units per second one "slot unit" of each material is (the
---solver counts a fluid in tens and heat in 100 kJ, so that one unit weighs the
---same across kinds). Read off the solver's own build -- the coefficient of a
---material's escape variable on its own row -- rather than restated here.
---@param prob AuditProblem
---@return table<string, number>
local function slot_weights(prob)
    local weights = {}
    local problem = create_problem.create_problem("audit", prob.constraints, prob.lines, nil, {
        deficit_seeding = false, catalyst_closure = false, reachability_gating = false,
    })
    for key, primal in pairs(problem.primals) do
        if ESCAPE_KINDS[primal.kind] and primal.material then
            local coefficient = (problem.subject_terms[key] or {})[primal.material]
            if coefficient and coefficient ~= 0 then weights[primal.material] = math.abs(coefficient) end
        end
    end
    return weights
end

---@class AuditBridgePlaces Where the books of a fluid may be left open (M.ledger builds it from the structure).
---@field import_at table<string, true> Loop-makeup positions.
---@field export_at table<string, true> Unavoidable-surplus positions.
---@field import_moves table<string, true> Keys a shortage may be moved off: not makeable from raw inputs, not a loop-makeup position.
---@field export_moves table<string, true> Keys a surplus may be moved off: not consumable on their own, not an unavoidable-surplus position.
---@field pinned table<string, true> Target materials: nothing is moved onto or off them.

---@class AuditBridgeMove An amount the books carry under another key of the same fluid.
---@field from string The key the recipes leave it open at.
---@field to string The key it is booked under.
---@field amount number Per second.

---The flow of every temperature bridge that lets the consumers of each fluid
---take as much as possible of what the recipes make of it: a maximum flow from
---the keys the recipes leave over to the keys they are short of, along the
---bridges (each one a legal relabelling, of unlimited capacity).
---
---How much of a fluid is short or left over in all is settled by that. At
---which of its keys is not: a bridge is a relabelling and costs nothing, so
---the same plan can be written with its shortage under one key or another, and
---a solver writes it where its own gates leave an escape. The books must not
---make a defect of the label. With `places`, the shortage and the surplus are
---therefore left where no plan could avoid them, as far as the bridges allow:
---
---  * what the recipes leave over goes first to the keys that are no
---    loop-makeup position, and comes first from the keys that are no
---    unavoidable-surplus position;
---  * a shortage that is then left at a key the recipes can only make once a
---    loop is fed is moved up the bridges to a loop-makeup position, where
---    there is one (steam brought in at 500 degrees, where the loop that heats
---    it has its makeup position, and relabelled for a consumer that takes
---    15..2000, is the makeup of that loop; booked under 15..2000 it reads as
---    a makeable material brought in), and a surplus the other way, down to an
---    unavoidable-surplus position. A key that the recipes can make from raw
---    inputs alone keeps its shortage: bringing that in is avoidable under
---    any label.
---@param bridges AuditRecipeRow[]
---@param net table<string, number> Per material key: made - used by the recipes.
---@param places AuditBridgePlaces? nil: any maximum flow, and nothing is moved.
---@return table<string, number> flows Per bridge key, in the bridge's own rate unit.
---@return AuditBridgeMove[] surplus_moves The surpluses moved down to an unavoidable-surplus position.
local function bridge_flows(bridges, net, places)
    local SOURCE, SINK = 1, 2
    local node_of, key_of, nodes = {}, {}, 2
    local function node(key)
        if not node_of[key] then
            nodes = nodes + 1
            node_of[key] = nodes
            key_of[nodes] = key
        end
        return node_of[key]
    end
    -- Edges come in pairs: an odd index is a forward edge, the next one its reverse.
    local edges, adjacent, into = {}, {}, {}
    local function connect(from, to, capacity, row, per)
        for _, edge in ipairs({ { from = from, to = to, capacity = capacity, flow = 0, row = row, per = per },
            { from = to, to = from, capacity = 0, flow = 0 } }) do
            edges[#edges + 1] = edge
            adjacent[edge.from] = adjacent[edge.from] or {}
            table.insert(adjacent[edge.from], #edges)
        end
        if row then
            into[to] = into[to] or {}
            table.insert(into[to], #edges - 1)
        end
        return edges[#edges - 1]
    end

    local sorted = {}
    for _, row in ipairs(bridges) do sorted[#sorted + 1] = row end
    table.sort(sorted, function(a, b) return a.key < b.key end)
    local touched, total, wanted = {}, 0, 0
    for _, row in ipairs(sorted) do
        local from, to = each_in(row.line)[1], each_out(row.line)[1]
        if from and to then
            local from_key, to_key = vname(from), vname(to)
            connect(node(from_key), node(to_key), math.huge, row, from.amount_per_second or 1)
            touched[from_key], touched[to_key] = true, true
        end
    end
    local keys = {}
    for key in pairs(touched) do keys[#keys + 1] = key end
    table.sort(keys)
    -- An edge marked `last` opens in a later round (below).
    local left, short = {}, {}
    for _, key in ipairs(keys) do
        local value = net[key] or 0
        if value > 0 then
            local edge = connect(SOURCE, node(key), value)
            edge.last = places ~= nil and places.export_at[key] == true
            left[#left + 1] = edge
            total = total + value
        elseif value < 0 then
            local edge = connect(node(key), SINK, -value)
            edge.last = places ~= nil and places.import_at[key] == true
            short[#short + 1] = edge
            wanted = wanted - value
        end
    end

    -- Edmonds-Karp: shortest augmenting paths, so it ends whatever the amounts.
    -- An augmenting path never lowers the flow on an edge out of the source or
    -- into the sink, so what a round has settled stays settled in the next:
    -- the first round fills the keys that are no legitimate place for a
    -- shortage from the keys that are none for a surplus, the last one makes
    -- the flow a maximum one.
    local tiny = 1e-12 * math.max(total, wanted)
    local rounds = places and { { false, false }, { true, false }, { false, true }, { true, true } } or { { true, true } }
    for _, round in ipairs(rounds) do
        local function open(edge)
            if not edge.last then return true end
            if edge.from == SOURCE then return round[1] end
            return round[2]
        end
        while total > 0 do
            local via, queue, head = { [SOURCE] = 0 }, { SOURCE }, 1
            while head <= #queue and not via[SINK] do
                local at = queue[head]
                head = head + 1
                for _, index in ipairs(adjacent[at] or {}) do
                    local edge = edges[index]
                    if not via[edge.to] and edge.capacity - edge.flow > tiny and open(edge) then
                        via[edge.to] = index
                        queue[#queue + 1] = edge.to
                    end
                end
            end
            if not via[SINK] then break end
            local amount, at = math.huge, SINK
            while at ~= SOURCE do
                local edge = edges[via[at]]
                amount = math.min(amount, edge.capacity - edge.flow)
                at = edge.from
            end
            at = SINK
            while at ~= SOURCE do
                local index = via[at]
                local edge, partner = edges[index], edges[index % 2 == 1 and index + 1 or index - 1]
                edge.flow = edge.flow + amount
                partner.flow = partner.flow - amount
                at = edge.from
            end
        end
    end

    local surplus_moves = {}
    -- What is still open at a key that is no place for it moves along the
    -- bridges to the nearest key that is one. `step` walks the bridges from a
    -- node (against their direction for a shortage, along it for a surplus).
    if places then
        ---@param start integer
        ---@param at_place table<string, true>
        ---@param upstream boolean
        ---@return integer[]? path Edge indices from `start` to the place.
        local function nearest(start, at_place, upstream)
            local via, queue, head = { [start] = 0 }, { start }, 1
            while head <= #queue do
                local at = queue[head]
                head = head + 1
                local key = key_of[at]
                if at ~= start and at_place[key] and not places.pinned[key] then
                    local path = {}
                    while at ~= start do
                        path[#path + 1] = via[at]
                        at = upstream and edges[via[at]].to or edges[via[at]].from
                    end
                    return path
                end
                local list = {}
                if upstream then
                    list = into[at] or {}
                else
                    for _, index in ipairs(adjacent[at] or {}) do
                        if edges[index].row then list[#list + 1] = index end
                    end
                end
                for _, index in ipairs(list) do
                    local next_node = upstream and edges[index].from or edges[index].to
                    if not via[next_node] then
                        via[next_node] = index
                        queue[#queue + 1] = next_node
                    end
                end
            end
            return nil
        end
        for _, pass in ipairs({ { short, places.import_moves, places.import_at, true }, { left, places.export_moves, places.export_at, false } }) do
            local list, moves, at_place, upstream = pass[1], pass[2], pass[3], pass[4]
            for _, edge in ipairs(list) do
                local open_amount = edge.capacity - edge.flow
                local at = upstream and edge.from or edge.to
                local key = key_of[at]
                if open_amount > tiny and moves[key] and not places.pinned[key] then
                    local path = nearest(at, at_place, upstream)
                    for _, index in ipairs(path or {}) do edges[index].flow = edges[index].flow + open_amount end
                    -- The path is listed from the place back to the start.
                    if path and not upstream then
                        surplus_moves[#surplus_moves + 1] = { from = key, to = key_of[edges[path[1]].to], amount = open_amount }
                    end
                end
            end
        end
    end

    local flows = {}
    for _, edge in ipairs(edges) do
        if edge.row then flows[edge.row.key] = edge.flow / edge.per end
    end
    return flows, surplus_moves
end

---The books of a plan, from the recipe rates alone.
---@param prob AuditProblem
---@param x table<string, number>
---@param structure AuditStructure? Where the recipe set leaves a fluid's books open by necessity; with it, a shortage or surplus that a temperature bridge can relabel is booked there (see bridge_flows). nil: under whichever key a maximum flow leaves it.
---@return AuditLedger
function M.ledger(prob, x, structure)
    local ledger = {
        rows = {}, bridge_rows = {}, materials = {}, order = {}, machines = 0, running = 0, max_machines = 0, targets = {},
        surplus_moves = {},
    }
    local by_key = {}
    local max_x = 0
    for _, line in ipairs(prob.lines) do
        local v = x[vname(line.recipe_typed_name)] or 0
        if v > max_x then max_x = v end
    end
    -- "Idle" is a label for the reader. The arithmetic below always uses the
    -- solved rate itself, so a small-but-real recipe in a huge plan is never
    -- rounded away into a phantom import.
    local idle_below = math.max(M.IDLE_ABS, max_x * M.IDLE_REL)
    prob.slot_weight = prob.slot_weight or slot_weights(prob)
    local weights = prob.slot_weight
    ledger.slot_weight = weights
    -- What was asked, in slot units: the largest target, a recipe target counted
    -- as the largest flow of that recipe at the asked machines.
    local asked = 0
    do
        local lines, kind_weight = {}, {}
        for _, line in ipairs(prob.all_lines) do
            lines[vname(line.recipe_typed_name)] = line
            for _, list in ipairs({ each_in(line), each_out(line) }) do
                for _, flow in ipairs(list) do kind_weight[flow.type] = kind_weight[flow.type] or weights[vname(flow)] end
            end
        end
        for _, c in ipairs(prob.constraints) do
            local amount = math.abs(c.limit_amount_per_second or 0)
            if c.type == "recipe" or c.type == "virtual_recipe" then
                local line = lines[vname(c)]
                for _, list in ipairs(line and { each_in(line), each_out(line) } or {}) do
                    for _, flow in ipairs(list) do
                        asked = math.max(asked, amount * (flow.amount_per_second or 0) / (weights[vname(flow)] or 1))
                    end
                end
            else
                asked = math.max(asked, amount / (weights[vname(c)] or kind_weight[c.type] or 1))
            end
        end
    end
    ledger.asked = asked
    local residue_flow = M.TRACE_ASKED * asked
    ---@param line NormalizedProductionLine
    ---@param rate number
    ---@return boolean residue Every flow of the recipe at this rate is below the residue level.
    local function residue_recipe(line, rate)
        if not (rate <= M.IDLE_MACHINES) then return false end
        for _, list in ipairs({ each_in(line), each_out(line) }) do
            for _, flow in ipairs(list) do
                if rate * (flow.amount_per_second or 0) / (weights[vname(flow)] or 1) >= residue_flow then return false end
            end
        end
        return true
    end

    local function material(amount)
        local key = vname(amount)
        local m = ledger.materials[key]
        if not m then
            m = {
                key = key, label = M.material_label(amount), made = 0, used = 0, net = 0, makers = {}, users = {},
                typed = {
                    type = amount.type, name = amount.name, quality = amount.quality,
                    minimum_temperature = amount.minimum_temperature, maximum_temperature = amount.maximum_temperature,
                },
            }
            ledger.materials[key] = m
            ledger.order[#ledger.order + 1] = key
        end
        return m
    end

    local function post(row)
        for _, amount in ipairs(each_in(row.line)) do
            local m = material(amount)
            m.users[#m.users + 1] = { row = row, per = amount.amount_per_second or 0 }
            m.used = m.used + row.machines * (amount.amount_per_second or 0)
        end
        for _, amount in ipairs(each_out(row.line)) do
            local m = material(amount)
            m.makers[#m.makers + 1] = { row = row, per = amount.amount_per_second or 0 }
            m.made = m.made + row.machines * (amount.amount_per_second or 0)
        end
    end

    for index, line in ipairs(prob.all_lines) do
        local key = vname(line.recipe_typed_name)
        local bridge = line.is_bridge == true
        local row = {
            index = index, key = key, label = M.recipe_label(line.recipe_typed_name), bridge = bridge, line = line,
            machines = 0, idle = true,
        }
        by_key[key] = row
        if bridge then
            ledger.bridge_rows[#ledger.bridge_rows + 1] = row
        else
            local rate = math.max(0, x[key] or 0)
            row.machines, row.idle = rate, not (rate > idle_below) or residue_recipe(line, rate)
            ledger.rows[#ledger.rows + 1] = row
            ledger.machines = ledger.machines + rate
            if not row.idle then ledger.running = ledger.running + 1 end
            if rate > ledger.max_machines then ledger.max_machines = rate end
            post(row)
        end
    end

    -- A temperature bridge only relabels a fluid (steam made at 165 degrees is
    -- steam for a consumer that takes 15..1000), so its flow is no decision of
    -- the plan: it is whatever lets the consumers take the most of what the
    -- recipes make. Computing it here, instead of reading the solver's own
    -- bridge variables, keeps the books a function of the recipe rates alone --
    -- the same shortage is not booked under two names of one fluid. Under
    -- which name it is booked follows the structure of the recipe set, which
    -- depends on the recipes alone as well.
    local net = {}
    for key, m in pairs(ledger.materials) do net[key] = m.made - m.used end
    ---@type AuditBridgePlaces?
    local places
    if structure then
        places = { import_at = structure.makeup, export_at = structure.discard, import_moves = {}, export_moves = {}, pinned = {} }
        for key in pairs(structure.intermediate) do
            if not structure.from_raws[key] and not structure.makeup[key] then places.import_moves[key] = true end
            if not structure.absorbable[key] and not structure.discard[key] then places.export_moves[key] = true end
        end
        -- A target counts what is brought in of its own material, so that
        -- stays under the key it is under.
        for _, c in ipairs(prob.constraints) do
            if c.type ~= "recipe" and c.type ~= "virtual_recipe" then
                local bare_fluid = c.type == "fluid" and c.minimum_temperature == nil
                for key, m in pairs(ledger.materials) do
                    if (bare_fluid and m.typed.type == "fluid" and m.typed.name == c.name) or key == vname(c) then
                        places.pinned[key] = true
                    end
                end
            end
        end
    end
    local flows
    flows, ledger.surplus_moves = bridge_flows(ledger.bridge_rows, net, places)
    for _, row in ipairs(ledger.bridge_rows) do
        row.machines = flows[row.key] or 0
        row.idle = not (row.machines > M.IDLE_ABS)
        post(row)
    end

    -- A material whose whole throughput is solver residue (it only moved because
    -- a recipe that is zero at the optimum sits at ~1e-9) is not part of the plan.
    -- Judged against the largest throughput of its own kind: items, fluids and
    -- heat (joules) live on very different scales.
    -- What the solver's convergence test lets a row be off by: its relative
    -- primal residual is measured against 1 + |right-hand side|, and the
    -- right-hand side is the targets.
    local rhs = 0
    for _, c in ipairs(prob.constraints) do rhs = rhs + (c.limit_amount_per_second or 0) ^ 2 end
    local feasibility = M.TRACE_FEASIBILITY * M.SOLVE_TOL * (1 + math.sqrt(rhs))
    -- The plan's own scale: its largest flow, in slot units so that kinds compare.
    local plan_scale = 0
    for key, m in pairs(ledger.materials) do
        local through = math.max(m.made, m.used) / (weights[key] or 1)
        if through > plan_scale then plan_scale = through end
    end
    local largest = {}
    for _, m in pairs(ledger.materials) do
        local through = math.max(m.made, m.used)
        if through > (largest[m.typed.type] or 0) then largest[m.typed.type] = through end
    end
    -- A material is live when a running recipe makes or uses it, or when a
    -- temperature bridge with a flow joins it to one that is: steam brought in
    -- at 500 degrees and relabelled for a running consumer of 15..2000 is used
    -- by that consumer, also when the one recipe that names 500 degrees is idle.
    local live = {}
    for key, m in pairs(ledger.materials) do
        for _, list in ipairs({ m.makers, m.users }) do
            for _, partner in ipairs(list) do
                if not partner.row.bridge and not partner.row.idle then live[key] = true end
            end
        end
    end
    local spread = true
    while spread do
        spread = false
        for _, row in ipairs(ledger.bridge_rows) do
            local from, to = each_in(row.line)[1], each_out(row.line)[1]
            if not row.idle and from and to then
                local from_key, to_key = vname(from), vname(to)
                if live[from_key] ~= live[to_key] then
                    live[from_key], live[to_key] = true, true
                    spread = true
                end
            end
        end
    end
    for _, m in pairs(ledger.materials) do
        m.net = m.made - m.used
        if #m.makers == 0 then m.role = "input" elseif #m.users == 0 then m.role = "output" else m.role = "intermediate" end
        local through = math.max(m.made, m.used)
        local residue = M.RESIDUE_REL * (largest[m.typed.type] or 0)
        if through <= residue then
            m.status = "unused"
        elseif math.abs(m.net) <= M.BALANCE_REL * through or math.abs(m.net) <= residue then
            m.status = "balanced"
        elseif m.net < 0 then
            m.status = "import"
        else
            m.status = "export"
        end
        m.share = (through > 0) and (math.abs(m.net) / through) or 0
        m.scale = plan_scale > 0 and (math.abs(m.net) / (weights[m.key] or 1) / plan_scale) or 0
        local only_idle = not live[m.key]
        local units = math.abs(m.net) / (weights[m.key] or 1)
        m.trace = (m.status == "import" or m.status == "export")
            and ((m.share < M.TRACE_SHARE and units < M.TRACE_SHARE_ASKED * asked) or m.scale < M.TRACE_SCALE or only_idle
                or math.abs(m.net) <= feasibility or units < residue_flow)
    end
    table.sort(ledger.order, function(a, b)
        local la, lb = ledger.materials[a].label, ledger.materials[b].label
        if la ~= lb then return la < lb end
        return a < b
    end)

    -- Targets, read the way the solver's own limit row counts them: a recipe
    -- target is that recipe's machines; a material target is everything that
    -- supplies the material -- the recipes making it plus any of it brought in.
    -- What that means depends on where the material sits in the recipe set: on
    -- a raw input it is an input budget ("feed the factory this much"), anywhere
    -- else it is a production target.
    for _, c in ipairs(prob.constraints) do
        local target = {
            limit_type = c.limit_type, required = c.limit_amount_per_second, made = 0, imported = 0, used = 0,
            untouched = false, constraint_key = vname(c),
        }
        if c.type == "recipe" or c.type == "virtual_recipe" then
            target.kind = "recipe"
            target.label = M.recipe_label(c)
            local row = by_key[vname(c)]
            target.made = row and row.machines or 0
            target.key = vname(c)
            target.role = row and "recipe" or "absent"
        else
            target.kind = "material"
            target.label = M.material_label(c)
            target.keys = {}
            local bare_fluid = c.type == "fluid" and c.minimum_temperature == nil
            local present, makeable, usable, touched = false, false, false, false
            for _, m in pairs(ledger.materials) do
                local hit
                if bare_fluid then
                    hit = m.typed.type == "fluid" and m.typed.name == c.name
                else
                    hit = m.key == vname(c)
                end
                if hit then
                    present = true
                    target.keys[m.key] = true
                    -- A bridge only relabels a fluid; it makes and uses nothing.
                    for _, maker in ipairs(m.makers) do
                        if not maker.row.bridge then
                            makeable = true
                            target.made = target.made + maker.row.machines * maker.per
                            if not maker.row.idle then touched = true end
                        end
                    end
                    for _, user in ipairs(m.users) do
                        if not user.row.bridge then
                            usable = true
                            target.used = target.used + user.row.machines * user.per
                            if not user.row.idle then touched = true end
                        end
                    end
                    if m.status == "import" then target.imported = target.imported - m.net end
                end
            end
            target.role = (not present and "absent") or (not makeable and "input") or (not usable and "output") or "intermediate"
            -- The plan does nothing about the target: no running recipe makes the
            -- material and none uses it. (A material no placed recipe touches is
            -- "absent" instead: no plan could.)
            target.untouched = present and not touched
        end
        local got = target.made + target.imported
        local slack = M.TARGET_REL * math.abs(target.required) + M.TARGET_ABS
        if c.limit_type == "equal" then
            target.status = (got < target.required - slack) and "short" or ((got > target.required + slack) and "over" or "met")
        elseif c.limit_type == "lower" then
            target.status = (got < target.required - slack) and "short" or "met"
        elseif c.limit_type == "upper" then
            -- An upper cap is a target the solver fills: under it counts as unfilled.
            target.status = (got > target.required + slack) and "over" or ((got < target.required - slack) and "unfilled" or "met")
        else
            target.status = "unknown"
        end
        ledger.targets[#ledger.targets + 1] = target
    end
    return ledger
end

---The imbalanced intermediates of a ledger, largest first.
---@param ledger AuditLedger
---@param status "import"|"export"
---@param traces boolean? true: only the traces. false / nil: everything but the traces.
---@return AuditMaterial[]
function M.imbalances(ledger, status, traces)
    local list = {}
    for _, key in ipairs(ledger.order) do
        local m = ledger.materials[key]
        if m.role == "intermediate" and m.status == status and m.trace == (traces == true) then list[#list + 1] = m end
    end
    table.sort(list, function(a, b)
        if math.abs(a.net) ~= math.abs(b.net) then return math.abs(a.net) > math.abs(b.net) end
        return a.label < b.label
    end)
    return list
end

---The intermediates a ledger imports, added up in the solver's slot units (an
---item counts 1, ten fluid units count 1): the one scale on which imports of
---different materials are compared, as the problem definition does. Traces aside.
---@param ledger AuditLedger
---@return number
function M.import_units(ledger)
    local total = 0
    for _, m in ipairs(M.imbalances(ledger, "import")) do
        total = total - m.net / (ledger.slot_weight[m.key] or 1)
    end
    return total
end

---The difference between a reference plan's total (imports, or avoidable
---surplus) and the audited plan's, as the sheet prints it and the triage reads
---it: totals that agree to within the noise of two solves are the same total.
---Not SAME_REL: half a percent of a large import total is a real amount, and a
---reference that buys it to use a surplus up has bought makeup (30 units/s on
---pyanodon seed_69 cycle_recipe tnetneg h24, to let 60 units/s less out).
---@param total number
---@param audited_total number
---@return number
function M.total_difference(total, audited_total)
    local difference = total - audited_total
    if math.abs(difference) <= M.BALANCE_REL * math.max(math.abs(total), math.abs(audited_total)) then return 0 end
    return difference
end

---The surplus a ledger lets out although the recipes could have used it up, in
---slot units. A surplus at an unavoidable-surplus position is not counted: a
---plan that feeds such a group has to let something leave. Traces aside.
---@param ledger AuditLedger
---@param structure AuditStructure
---@return number
function M.surplus_units(ledger, structure)
    local total = 0
    for _, m in ipairs(M.imbalances(ledger, "export")) do
        if not structure.discard[m.key] then total = total + m.net / (ledger.slot_weight[m.key] or 1) end
    end
    return total
end

---Everything a ledger lets out of its intermediates, in slot units: the
---avoidable surplus (M.surplus_units) and what leaves at the
---unavoidable-surplus positions. Traces aside.
---@param ledger AuditLedger
---@return number
function M.export_units(ledger)
    local total = 0
    for _, m in ipairs(M.imbalances(ledger, "export")) do
        total = total + m.net / (ledger.slot_weight[m.key] or 1)
    end
    return total
end

---How far the material targets of a ledger are from met, in slot units (what
---bringing the missing amount in directly would add to the imports), and whether
---a recipe target is missed (nothing brought in can stand in for that).
---@param ledger AuditLedger
---@return number gap
---@return boolean recipe_target_missed
function M.target_gap(ledger)
    local gap, recipe_missed = 0, false
    for _, target in ipairs(ledger.targets) do
        if target.status ~= "met" then
            if target.kind == "recipe" then
                recipe_missed = true
            elseif target.status == "short" or target.status == "unfilled" then
                local weight = 1
                for key in pairs(target.keys or {}) do weight = ledger.slot_weight[key] or 1 end
                gap = gap + (target.required - target.made - target.imported) / weight
            end
        end
    end
    return gap, recipe_missed
end

---Boundary flows that need no justification: inputs nothing placed makes, outputs
---nothing placed uses.
---@param ledger AuditLedger
---@param role "input"|"output"
---@return AuditMaterial[]
function M.boundary(ledger, role)
    local list = {}
    for _, key in ipairs(ledger.order) do
        local m = ledger.materials[key]
        if m.role == role and m.status ~= "unused" and m.status ~= "balanced" then list[#list + 1] = m end
    end
    table.sort(list, function(a, b)
        if math.abs(a.net) ~= math.abs(b.net) then return math.abs(a.net) > math.abs(b.net) end
        return a.label < b.label
    end)
    return list
end

-- A book counts as lowered, and a machine total as smaller, beyond this share.
M.IMPROVE_REL = 1e-2
-- The sparing reference prices a unit of loop-makeup import at this many units
-- of a surplus the recipes could have used up.
M.MAKEUP_OVER_SURPLUS = 2 ^ 6

---@class AuditImprovement
---@field verdict "unavailable"|"none"|"books"|"books_raw"|"machines"|"trade"
---@field targets_better boolean The tightened plan meets a target the audited plan misses.
---@field lowered { material: AuditMaterial, status: string, from: number, to: number }[]
---@field raised { material: AuditMaterial, status: string, from: number, to: number }[] New or larger imbalances (a trade, not an improvement).
---@field traces_gone integer Trace imbalances of the audited plan that the tightened plan does not have.
---@field machines_from number
---@field machines_to number
---@field raw_more { label: string, from: number, to: number }[] Raw inputs the tightened plan draws more of.
---@field paid boolean Books that rise by under a hundredth of themselves add up to more than a hundredth of what the lowered ones gain.
---@field outside boolean The plan of an open solve has an imbalance, a trace included, that the audited books do not have or have less of.

---What the tightened plan (M.plan_tighten) proves about the audited one.
---"books": some import or surplus shrinks, none grows, and no raw input is drawn
---in a larger amount. "books_raw": the same, but only by drawing more of some raw
---input. "machines": the same books run on fewer machines without more of any
---raw input. "trade": something improves only at the price of something else.
---"none": nothing to gain. Traces are counted apart and never make a verdict.
---@param audited AuditLedger
---@param tightened AuditLedger
---@param plan AuditPlan The tightened plan.
---@return AuditImprovement
function M.improvement(audited, tightened, plan)
    local result = {
        verdict = "none", targets_better = false, lowered = {}, raised = {}, raw_more = {}, traces_gone = 0, paid = false,
        outside = false, machines_from = audited.machines, machines_to = tightened.machines,
    }
    if plan.state ~= "finished" then
        result.verdict = "unavailable"
        return result
    end
    local targets_worse = false
    for i, target in ipairs(audited.targets) do
        local other = tightened.targets[i]
        if target.status ~= "met" and other and other.status == "met" then result.targets_better = true end
        if target.status == "met" and other and other.status ~= "met" then targets_worse = true end
    end
    -- What the lowered books add up to, and what the books that rise by too
    -- little to count on their own add up to, both in slot units.
    local gain, growth = 0, 0
    for _, status in ipairs({ "import", "export" }) do
        for _, m in ipairs(M.imbalances(audited, status)) do
            local other = tightened.materials[m.key]
            local from = math.abs(m.net)
            local to = (other and other.status == status) and math.abs(other.net) or 0
            local weight = audited.slot_weight[m.key] or 1
            if from - to > M.IMPROVE_REL * from then
                result.lowered[#result.lowered + 1] = { material = m, status = status, from = from, to = to }
                gain = gain + (from - to) / weight
            elseif to - from > M.IMPROVE_REL * from then
                result.raised[#result.raised + 1] = { material = m, status = status, from = from, to = to }
            elseif to > from then
                growth = growth + (to - from) / weight
            end
        end
        for _, m in ipairs(M.imbalances(audited, status, true)) do
            local other = tightened.materials[m.key]
            if not (other and other.status == status) then result.traces_gone = result.traces_gone + 1 end
        end
        for _, m in ipairs(M.imbalances(tightened, status)) do
            local before = audited.materials[m.key]
            if not before or before.status ~= status then
                result.raised[#result.raised + 1] = { material = m, status = status, from = 0, to = math.abs(m.net) }
            end
        end
    end
    for _, m in ipairs(M.boundary(tightened, "input")) do
        local before = audited.materials[m.key]
        local from = (before and before.status == "import") and -before.net or 0
        if -m.net - from > M.IMPROVE_REL * math.max(from, -m.net) then
            result.raw_more[#result.raw_more + 1] = { label = m.label, from = from, to = -m.net }
        end
    end
    -- An open solve can buy an escape the audited books do not have, and the
    -- ledger files what it bought under traces whenever that is under a
    -- hundredth of the material's own flow: 0.001/s of an import with 3/s
    -- flowing through it paid for removing a whole surplus of 0.6/s in one
    -- plan. Whatever such a plan brings in or lets out beyond the audited
    -- amount and beyond its solve's own tolerance, trace or not, was bought.
    if plan.closed == false then
        local residue = M.TRACE_FEASIBILITY * (plan.tolerance or 0)
        for _, key in ipairs(tightened.order) do
            local m = tightened.materials[key]
            if m.role == "intermediate" and (m.status == "import" or m.status == "export") then
                local before = audited.materials[key]
                local from = (before and before.status == m.status) and math.abs(before.net) or 0
                local more = math.abs(m.net) - from
                if more > M.IMPROVE_REL * from + residue then
                    result.outside = true
                elseif more > 0 and before and before.trace then
                    -- A trace of the audited books that rises by a hair (the
                    -- loop above has counted the books that are not traces).
                    growth = growth + more / (audited.slot_weight[key] or 1)
                end
            end
        end
    end
    -- A large book that rises by a hair can pay for all of a small book's
    -- improvement (the cap of the box has a tolerance, and a thousandth of a
    -- percent of 48 units/s is a whole trace-sized surplus): that is a trade
    -- like any other, however small the rise is next to its own book.
    result.paid = #result.lowered > 0 and growth > M.IMPROVE_REL * gain
    local better = #result.lowered > 0 or result.targets_better
    local fewer_machines = tightened.machines < audited.machines * (1 - M.IMPROVE_REL) - 1e-9
    if #result.raised > 0 or targets_worse or result.paid or result.outside then
        result.verdict = (better or fewer_machines) and "trade" or "none"
    elseif better then
        result.verdict = (#result.raw_more == 0) and "books" or "books_raw"
    elseif fewer_machines then
        result.verdict = (#result.raw_more == 0) and "machines" or "trade"
    end
    return result
end

---What a ledger reads for a material in one direction, 0 when it reads otherwise.
---@param ledger AuditLedger
---@param key string
---@param status "import"|"export"
---@return number
local function amount(ledger, key, status)
    local m = ledger.materials[key]
    return (m and m.status == status) and math.abs(m.net) or 0
end

---Whether the result of a trim or lean solve kept to the box it was given:
---finished, every target met, no intermediate brought in beyond what the
---audited plan brings in, no held target material (AuditPlan.held) let out in
---a larger amount. A result outside the box is another plan and proves
---nothing about this one.
---@param audited AuditLedger
---@param other AuditLedger The books of the solve's result.
---@param plan AuditPlan The trim or lean plan.
---@return boolean
local function inside_box(audited, other, plan)
    if plan.state ~= "finished" then return false end
    local held = plan.held or {}
    for i in ipairs(audited.targets) do
        local same = other.targets[i]
        if not same or same.status ~= "met" then return false end
    end
    -- A closed solve cannot bring in what has no escape, so an import of its
    -- books within the solve's own tolerance is residue of that solve, not a
    -- decision. (M.ledger measures residue against the targets; this solve is
    -- held to a tolerance relative to its caps, which a plan of ten machines
    -- cut out of five hundred sits far below.)
    --
    -- An open solve can buy an import, and the ledger files what it bought
    -- under traces whenever that is under a hundredth of the material's own
    -- flow. There a trace beyond the tolerance was bought like any other
    -- import (see M.improvement).
    local residue = M.TRACE_FEASIBILITY * (plan.tolerance or 0)
    for key, m in pairs(other.materials) do
        if m.role == "intermediate" then
            if m.status == "import" and (plan.closed == false or not m.trace) then
                local slack = (plan.closed or m.trace) and residue or 0
                if -m.net > amount(audited, key, "import") * (1 + M.IMPROVE_REL) + slack then return false end
            end
            if m.status == "export" and not m.trace and held[key]
                and m.net > amount(audited, key, "export") * (1 + M.IMPROVE_REL) then
                return false
            end
        end
    end
    return true
end

---@class AuditTrimmed
---@field verdict "unavailable"|"skipped"|"same"|"fewer"
---@field machines_from number
---@field machines_to number
---@field removed { material: AuditMaterial, from: number, to: number }[] Surpluses of the audited plan the trim plan lets out less of, or none.
---@field opened { material: AuditMaterial, from: number, to: number }[] Surpluses the trim plan lets out and the audited plan does not, or lets out less of.
---@field raw_less { label: string, from: number, to: number }[] Raw inputs the trim plan draws less of.
---@field output_less { label: string, from: number, to: number }[] Pure outputs the trim plan makes less of.
---@field removed_units number What `removed` adds up to, in slot units.
---@field opened_units number
---@field raw_units number
---@field output_units number
---@field raw_from number All the raw input the audited plan draws, slot units.
---@field surplus_from number Avoidable surplus of the audited plan, slot units.
---@field surplus_to number Avoidable surplus of the trim plan.
---@field export_from number Everything the audited plan lets out of its intermediates (M.export_units).
---@field export_to number The trim plan's.

---What the trim plan (M.plan_trim) shows about the audited one: which machines
---the targets do not need, and what those machines do -- the raw input they
---draw, the surpluses they turn into which other surpluses, the pure outputs
---they add. "fewer": the targets are met on fewer machines. "same": nothing to
---switch off. "skipped": the audited plan misses a target. "unavailable": the
---solve did not finish, or its result is not the audited plan with machines
---switched off (a target lost, a target material let out in a larger amount,
---an import grown) and proves nothing.
---@param audited AuditLedger
---@param trimmed AuditLedger
---@param plan AuditPlan The trim plan.
---@param structure AuditStructure
---@return AuditTrimmed
function M.trimmed(audited, trimmed, plan, structure)
    local result = {
        verdict = "same", machines_from = audited.machines, machines_to = trimmed.machines,
        removed = {}, opened = {}, raw_less = {}, output_less = {},
        removed_units = 0, opened_units = 0, raw_units = 0, output_units = 0, raw_from = 0,
        surplus_from = M.surplus_units(audited, structure), surplus_to = M.surplus_units(trimmed, structure),
        export_from = M.export_units(audited), export_to = M.export_units(trimmed),
    }
    for _, m in ipairs(M.boundary(audited, "input")) do
        if m.status == "import" then result.raw_from = result.raw_from - m.net / (audited.slot_weight[m.key] or 1) end
    end
    if plan.state == "skipped" then
        result.verdict, result.machines_to, result.surplus_to = "skipped", audited.machines, result.surplus_from
        result.export_to = result.export_from
        return result
    end
    local function unavailable()
        result.verdict = "unavailable"
        return result
    end
    if not inside_box(audited, trimmed, plan) then return unavailable() end
    local weights = audited.slot_weight
    for _, m in ipairs(M.imbalances(audited, "export")) do
        local from, to = m.net, amount(trimmed, m.key, "export")
        if from - to > M.IMPROVE_REL * from then
            result.removed[#result.removed + 1] = { material = m, from = from, to = to }
            result.removed_units = result.removed_units + (from - to) / (weights[m.key] or 1)
        end
    end
    for _, m in ipairs(M.imbalances(trimmed, "export")) do
        local from, to = amount(audited, m.key, "export"), m.net
        if to - from > M.IMPROVE_REL * to then
            result.opened[#result.opened + 1] = { material = m, from = from, to = to }
            result.opened_units = result.opened_units + (to - from) / (weights[m.key] or 1)
        end
    end
    for _, pair in ipairs({ { "input", "import", "raw_less", "raw_units" }, { "output", "export", "output_less", "output_units" } }) do
        local role, status, list, total = pair[1], pair[2], pair[3], pair[4]
        for _, m in ipairs(M.boundary(audited, role)) do
            local from, to = math.abs(m.net), amount(trimmed, m.key, status)
            if m.status == status and from - to > M.IMPROVE_REL * from then
                result[list][#result[list] + 1] = { label = m.label, from = from, to = to }
                result[total] = result[total] + (from - to) / (weights[m.key] or 1)
            end
        end
    end
    if trimmed.machines < audited.machines * (1 - M.IMPROVE_REL) - 1e-9 then result.verdict = "fewer" end
    return result
end

---@class AuditLeaned
---@field verdict "unavailable"|"skipped"|"same"|"fewer"
---@field machines_from number The audited plan's machines.
---@field machines_to number The fewest machines the audited plan's imports allow: the lean plan's, or the audited plan's own when the lean plan is no smaller.
---@field raw_from number All the raw input the audited plan draws, slot units.
---@field raw_to number The lean plan's.
---@field surplus_from number Avoidable surplus of the audited plan, slot units.
---@field surplus_to number The lean plan's.
---@field export_from number Everything the audited plan lets out of its intermediates (M.export_units).
---@field export_to number The lean plan's.
---@field removed { material: AuditMaterial, from: number, to: number }[] Surpluses of the audited plan the lean plan lets out less of, or none (as AuditTrimmed.removed).
---@field removed_units number What `removed` adds up to, in slot units.
---@field target_opened { material: AuditMaterial, from: number, to: number }[] Target materials the lean plan lets out and the audited plan does not, or lets out less of.
---@field target_opened_units number What `target_opened` adds up to, in slot units.

---What the lean plan (M.plan_lean) shows about the audited one: how few
---machines meet the targets on the audited plan's imports. "fewer": the lean
---plan is smaller. "same": it is not, so the audited plan is itself as small
---as its imports allow (both are points of the same problem, and the audited
---one is then the floor). "skipped": the audited plan misses a target.
---"unavailable": the solve did not finish or did not keep to the box.
---
---`removed` lists what the audited plan lets out and the lean plan does not,
---or lets out less of. Where it is empty the audited plan lets nothing out
---that the smallest plan on its imports does not let out as well: its
---machines keep surplus in, they do not turn one surplus into another.
---
---`target_opened` lists the target materials the lean plan lets out in a
---larger amount than the audited plan. There the lean plan is smaller because
---it hands the product on where the audited plan uses it up, which is another
---question than a by-product kept in (M.plan_lean).
---
---The keep plan (M.plan_keep) is read by the same function: it is the lean
---plan with every surplus held, and only its verdict and machines are used.
---@param audited AuditLedger
---@param leaned AuditLedger The lean plan's books.
---@param plan AuditPlan The lean plan.
---@param structure AuditStructure
---@return AuditLeaned
function M.leaned(audited, leaned, plan, structure)
    local function raw(ledger)
        local total = 0
        for _, m in ipairs(M.boundary(ledger, "input")) do
            if m.status == "import" then total = total - m.net / (ledger.slot_weight[m.key] or 1) end
        end
        return total
    end
    local result = {
        verdict = "same", machines_from = audited.machines, machines_to = audited.machines,
        raw_from = raw(audited), surplus_from = M.surplus_units(audited, structure),
        export_from = M.export_units(audited), removed = {}, removed_units = 0,
        target_opened = {}, target_opened_units = 0,
    }
    result.raw_to, result.surplus_to, result.export_to = result.raw_from, result.surplus_from, result.export_from
    if plan.state == "skipped" then
        result.verdict = "skipped"
    elseif not inside_box(audited, leaned, plan) then
        result.verdict = "unavailable"
    elseif leaned.machines < audited.machines * (1 - M.IMPROVE_REL) - 1e-9 then
        result.verdict, result.machines_to = "fewer", leaned.machines
        result.raw_to, result.surplus_to, result.export_to = raw(leaned), M.surplus_units(leaned, structure), M.export_units(leaned)
        for _, m in ipairs(M.imbalances(audited, "export")) do
            local from, to = m.net, amount(leaned, m.key, "export")
            if from - to > M.IMPROVE_REL * from then
                result.removed[#result.removed + 1] = { material = m, from = from, to = to }
                result.removed_units = result.removed_units + (from - to) / (audited.slot_weight[m.key] or 1)
            end
        end
        local seen = {}
        for _, target in ipairs(audited.targets) do
            for key in pairs(target.keys or {}) do
                local m = leaned.materials[key]
                if m and not seen[key] then
                    seen[key] = true
                    local from, to = amount(audited, key, "export"), amount(leaned, key, "export")
                    if m.status == "export" and not m.trace and to - from > M.IMPROVE_REL * to then
                        result.target_opened[#result.target_opened + 1] = { material = m, from = from, to = to }
                        result.target_opened_units = result.target_opened_units + (to - from) / (audited.slot_weight[key] or 1)
                    end
                end
            end
        end
        table.sort(result.target_opened, function(a, b) return a.material.label < b.material.label end)
    end
    return result
end

local function close(a, b, rel)
    return math.abs(a - b) <= rel * math.max(math.abs(a), math.abs(b)) + 1e-9
end

---Whether two ledgers describe the same plan: same target outcome, same machine
---total, and the same intermediates out of balance by the same amounts (traces aside).
---@param a AuditLedger
---@param b AuditLedger
---@return boolean
function M.same_plan(a, b)
    if not close(a.machines, b.machines, M.SAME_REL) then return false end
    for i, target in ipairs(a.targets) do
        local other = b.targets[i]
        if not other or target.status ~= other.status then return false end
        if not close(target.made + target.imported, other.made + other.imported, M.SAME_REL) then return false end
    end
    for _, status in ipairs({ "import", "export" }) do
        local la, lb = M.imbalances(a, status), M.imbalances(b, status)
        if #la ~= #lb then return false end
        local amounts = {}
        for _, m in ipairs(la) do amounts[m.key] = m.net end
        for _, m in ipairs(lb) do
            if not amounts[m.key] or not close(amounts[m.key], m.net, M.SAME_REL) then return false end
        end
    end
    return true
end

-- ---- the player's markers -------------------------------------------------------

-- A marked plan counts as larger, or as moved at all, beyond this share of the
-- unmarked plan's machines (the share the trim and lean verdicts use).
M.REACH_MOVED = M.IMPROVE_REL
-- A marked plan has arrived at the smaller plan when it covers this share of
-- the way down, and is "most of the way" from REACH_HALF on. REACH_ARRIVED
-- decides a verdict (question 3 of the rubric: short of it is a finding);
-- REACH_HALF only names a row of a table (tests/audit/marker_reach.lua).
M.REACH_ARRIVED = 0.9
M.REACH_HALF = 0.5
-- Question 3 steers toward another plan only when it runs this share fewer
-- machines than the audited one: the share from which the same books on fewer
-- machines count as waste (tests/audit/triage.lua WASTE_CUT). Below it the
-- builder's rounding up of fractional machines hides the difference, and a
-- marker that does not lead there costs the player nothing.
M.STEER_CUT = 0.05

---@class AuditMark One material a player would mark to ask for another plan.
---@field key string
---@field typed TypedName
---@field from number Per second in the plan the player has.
---@field to number Per second in the plan the player wants.
---@field units number `to - from` in the solver's slot units (an item counts 1, ten fluid units count 1).
---@field target boolean? A target material.
---@field unavoidable boolean? `surplus` only: an unavoidable-surplus position.

---@class AuditMarksToward
---@field markers AuditMarkers What the screen would hold: the two lists, sorted by key.
---@field surplus AuditMark[] Materials `other` lets out in a larger amount (with `everything`: in any amount).
---@field purchase AuditMark[] Intermediates `other` brings in in a larger amount (with `everything`: in any amount).
---@field signature string The marked keys as one string: two plans with the same signature ask for the same markers.

---The markers a player would set, starting from the plan `audited`, to ask for
---the plan `other`: "may be left over" on every intermediate `other` lets out
---in a larger amount, "may be bought" on every intermediate it brings in in a
---larger amount. Only the books are read, so `other` can be any plan of the
---same problem. Traces are not marked, and a difference under M.IMPROVE_REL of
---the larger amount is none.
---
---With `everything`, the amounts of the audited plan are not looked at: marked
---is all that `other` lets out and brings in. What both plans have is left out
---without it, and a solver that is free to let one more material out may spend
---that freedom on clearing a leftover both plans have.
---@param audited AuditLedger
---@param other AuditLedger
---@param structure AuditStructure
---@param everything boolean?
---@return AuditMarksToward
function M.markers_toward(audited, other, structure, everything)
    local target_key = {}
    for _, target in ipairs(audited.targets) do
        for key in pairs(target.keys or {}) do target_key[key] = true end
    end
    local function amount_of(ledger, key, status)
        local m = ledger.materials[key]
        return (m and m.role == "intermediate" and m.status == status and not m.trace) and math.abs(m.net) or 0
    end
    local result = { markers = {}, surplus = {}, purchase = {}, signature = "" }
    local parts = {}
    for _, pair in ipairs({ { "export", "surplus", "surplus_allowed" }, { "import", "purchase", "purchase_allowed" } }) do
        local status, list, field = pair[1], result[pair[2]], pair[3]
        local keys = {}
        for _, key in ipairs(other.order) do keys[#keys + 1] = key end
        table.sort(keys)
        local typed = {}
        for _, key in ipairs(keys) do
            local to, from = amount_of(other, key, status), amount_of(audited, key, status)
            if to - (everything and 0 or from) > M.IMPROVE_REL * to + 1e-9 then
                list[#list + 1] = {
                    key = key, typed = other.materials[key].typed, from = from, to = to,
                    units = (to - from) / (other.slot_weight[key] or 1),
                    target = target_key[key] or nil,
                    unavoidable = (status == "export" and structure.discard[key]) and true or nil,
                }
                typed[#typed + 1] = other.materials[key].typed
                parts[#parts + 1] = pair[2] .. ":" .. key
            end
        end
        result.markers[field] = #typed > 0 and typed or nil
    end
    result.signature = table.concat(parts, "|")
    return result
end

---What a ledger brings in and lets out of its intermediates when the marked
---materials are left out of the count, in slot units: the books the player has
---not waived. Traces aside.
---@param ledger AuditLedger
---@param markers AuditMarkers
---@return number import Intermediates brought in that are not marked "may be bought".
---@return number surplus Intermediates let out that are not marked "may be left over".
function M.unmarked_units(ledger, markers)
    local function keys_of(marks)
        local set = {}
        for _, typed in ipairs(marks or {}) do set[vname(typed)] = true end
        return set
    end
    local bought, left = keys_of(markers.purchase_allowed), keys_of(markers.surplus_allowed)
    local import, surplus = 0, 0
    for _, m in ipairs(M.imbalances(ledger, "import")) do
        if not bought[m.key] then import = import - m.net / (ledger.slot_weight[m.key] or 1) end
    end
    for _, m in ipairs(M.imbalances(ledger, "export")) do
        if not left[m.key] then surplus = surplus + m.net / (ledger.slot_weight[m.key] or 1) end
    end
    return import, surplus
end

---How far a marked plan went from the plan without markers toward the smaller
---plan the markers were read off, by machines.
---  "broken"     the marked solve gave no plan, or its plan misses a target
---  "larger"     more machines than without the markers
---  "unchanged"  the same machines (within M.REACH_MOVED)
---  "arrived"    M.REACH_ARRIVED of the way down or more (also: past it)
---  "most"       M.REACH_HALF of the way or more
---  "part"       less
---@param from number Machines of the plan without the markers.
---@param to number Machines of the smaller plan.
---@param marked number Machines of the marked plan.
---@param sound boolean The marked plan is finished and meets the targets.
---@return "broken"|"larger"|"unchanged"|"arrived"|"most"|"part" class
---@return number? share Of the way down, when the marked plan is sound.
function M.reach(from, to, marked, sound)
    if not sound then return "broken", nil end
    local share = (from - marked) / math.max(from - to, 1e-12)
    if marked > from * (1 + M.REACH_MOVED) + 1e-9 then return "larger", share end
    if share >= M.REACH_ARRIVED then return "arrived", share end
    if marked >= from * (1 - M.REACH_MOVED) - 1e-9 then return "unchanged", share end
    if share >= M.REACH_HALF then return "most", share end
    return "part", share
end

---Does a marked plan bring in or let out less of what is not marked than the
---audited plan? On more machines, that is the declared order at work: the
---markers were used to clear another book.
---@param marked table The books of a marked plan (M.steering).
---@return boolean
function M.clears_unmarked(marked)
    local function less(now, before) return now < before * (1 - M.REACH_MOVED) - 1e-9 end
    return less(marked.unmarked_surplus, marked.base_unmarked_surplus) or less(marked.unmarked_import, marked.base_unmarked_import)
end

---How far the markers led toward the other plan of a steering entry: the class
---of the first marking (M.reach), or "arrived" when the second one arrived.
---@param entry table An entry of M.steering.
---@return string
function M.steered(entry)
    if type(entry.second) == "table" and entry.second.reach == "arrived" then return "arrived" end
    return entry.reach
end

-- The declared order of a plan (tests/audit/RUBRIC.md section 2): targets
-- first, then no unmarked purchase, then no unmarked surplus, then the fewest
-- machines. It is declared with finite rates, the ones the "essential" norm
-- prices by: a unit bought weighs as much as RATE_PURCHASE units of avoidable
-- surplus, a unit of avoidable surplus as much as RATE_SURPLUS machines.
M.RATE_PURCHASE = 64
M.RATE_SURPLUS = 65536

---What another plan is worth next to the audited one by the declared rates,
---in machines: above zero, the order prefers the other plan.
---@param saved_purchase number Units/s the other plan buys less (raw inputs apart).
---@param added_surplus number Units/s of avoidable surplus it lets out more.
---@param added_machines number Machines it runs more.
---@return number
function M.order_worth(saved_purchase, added_surplus, added_machines)
    return (saved_purchase * M.RATE_PURCHASE - added_surplus) * M.RATE_SURPLUS - added_machines
end

---@class AuditOtherPlan A plan a player might want instead of the audited one.
---@field name string "trim" | "lean" | "strict" | "sparing" | "lax"
---@field state string Solver state of the plan.
---@field ledger AuditLedger? nil: not a plan to set the audited one against (not finished, a target missed, or outside the audited books where it has to be inside).
---@field verdict string? Trim / lean: what the audit reads off the plan.

---@param value number
---@return number?
local function round6(value)
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return tonumber(string.format("%.6g", value))
end

---@param ledger AuditLedger
---@return boolean
function M.targets_met(ledger)
    for _, target in ipairs(ledger.targets) do
        if target.status ~= "met" then return false end
    end
    return true
end

---The books of a plan in the few numbers the marker measurement compares.
---@param plan AuditPlan
---@param ledger AuditLedger
---@param structure AuditStructure
---@return table
function M.steering_books(plan, ledger, structure)
    return {
        state = plan.state, targets_ok = M.targets_met(ledger), machines = round6(ledger.machines),
        import = round6(M.import_units(ledger)), surplus = round6(M.export_units(ledger)),
        avoidable = round6(M.surplus_units(ledger, structure)),
    }
end

---Can a player steer the audited plan with markers? For every other plan that
---is smaller, the materials it buys and leaves over are marked
---(M.markers_toward), the shipped solver runs again (once per distinct set of
---markers) and M.reach says how far the marked plan went.
---
---Each entry of the result: `name`, `state`, `verdict` of the other plan; its
---books and `smaller` when it is a plan to compare; `surplus_marks` /
---`purchase_marks`; `marked`, the books of the marked plan, with the books the
---player has not waived (`unmarked_import`, `unmarked_surplus`) next to those
---of the audited plan (`base_unmarked_*`); `reach` and `share`. With `prices`,
---`marked.priced` and `reach_priced` hold the same at other prices of a marked
---unit (both markers).
---
---The entry a verdict rests on (M.steered_toward) gets a second marking when
---the first one falls short: smaller but not there, unchanged, or larger
---without clearing an unmarked book. Then everything the other plan lets out
---and buys is marked, also what the audited plan has as much of, and the
---solver runs once more. `second` holds the marks that were added, and
---`marked`, `reach` and `share` of that plan; it is missing where the other
---plan has nothing further to mark. The first marking stays first: it is what
---a player reads off the two plans, and with every mark set a few plans that
---the first one reaches are no longer reached. A first marking that gives no
---plan is not tried again: that is a fault whatever a second one does.
---@param prob AuditProblem
---@param structure AuditStructure
---@param norm string The shipped norm the audited plan came from ("essential" | "legacy").
---@param ledger AuditLedger The audited plan's books; it is finished and meets the targets.
---@param others AuditOtherPlan[]
---@param prices number[]?
---@return table[] toward
function M.steering(prob, structure, norm, ledger, others, prices)
    local toward = {}
    ---@type table<string, table> Signature of a marker set -> what the marked solve gave.
    local solved = {}

    ---@param marks AuditMarksToward
    ---@return table books
    local function solve_marked(marks)
        if solved[marks.signature] then return solved[marks.signature] end
        -- The problem's own markers stay; the player adds to them.
        local markers = { surplus_allowed = {}, purchase_allowed = {} }
        for field, list in pairs(markers) do
            for _, typed in ipairs(prob[field] or {}) do list[#list + 1] = typed end
            for _, typed in ipairs(marks.markers[field] or {}) do list[#list + 1] = typed end
        end
        local base_import, base_surplus = M.unmarked_units(ledger, markers)
        local function marked_plan()
            local plan = M.plan_shipped(prob, norm, markers)
            local plan_ledger = M.ledger(prob, plan.x, structure)
            local books = M.steering_books(plan, plan_ledger, structure)
            local import, surplus = M.unmarked_units(plan_ledger, markers)
            books.unmarked_import, books.unmarked_surplus = round6(import), round6(surplus)
            return books
        end
        local marked = marked_plan()
        marked.base_unmarked_import, marked.base_unmarked_surplus = round6(base_import), round6(base_surplus)
        if prices and #prices > 0 then
            marked.priced = {}
            local surplus, purchase = pre_solve.surplus_allowance[norm], pre_solve.purchase_allowance[norm]
            for _, price in ipairs(prices) do
                pre_solve.surplus_allowance[norm], pre_solve.purchase_allowance[norm] = price, price
                local ok, books = pcall(marked_plan)
                pre_solve.surplus_allowance[norm], pre_solve.purchase_allowance[norm] = surplus, purchase
                if not ok then error(books, 0) end
                books.price = price
                marked.priced[#marked.priced + 1] = books
            end
        end
        solved[marks.signature] = marked
        return marked
    end

    ---@param marks AuditMark[]
    ---@param other_ledger AuditLedger
    ---@param without AuditMark[]? Marks to leave out.
    ---@return table[]
    local function listed(marks, other_ledger, without)
        local skip = {}
        for _, mark in ipairs(without or {}) do skip[mark.key] = true end
        local out = {}
        for _, mark in ipairs(marks) do
            if not skip[mark.key] then
                local material = ledger.materials[mark.key] or other_ledger.materials[mark.key]
                out[#out + 1] = {
                    key = mark.key, label = material and material.label or mark.key,
                    from = round6(mark.from), to = round6(mark.to), units = round6(mark.units),
                    target = mark.target, unavoidable = mark.unavoidable,
                }
            end
        end
        return out
    end

    ---@param books table
    ---@param other_ledger AuditLedger
    ---@return string class
    ---@return number? share
    local function reach_of(books, other_ledger)
        local sound = books.state == "finished" and books.targets_ok
        local class, share = M.reach(ledger.machines, other_ledger.machines, books.machines or 0, sound)
        return class, share and round6(share) or nil
    end

    ---@type table<table, AuditOtherPlan>
    local other_of = {}
    for _, other in ipairs(others) do
        local entry = { name = other.name, state = other.state, verdict = other.verdict }
        toward[#toward + 1] = entry
        other_of[entry] = other
        local other_ledger = other.ledger
        if other_ledger then
            entry.machines = round6(other_ledger.machines)
            entry.import, entry.surplus = round6(M.import_units(other_ledger)), round6(M.export_units(other_ledger))
            entry.avoidable = round6(M.surplus_units(other_ledger, structure))
            entry.smaller = other_ledger.machines < ledger.machines * (1 - M.REACH_MOVED) - 1e-9
        end
        if other_ledger and entry.smaller then
            local marks = M.markers_toward(ledger, other_ledger, structure)
            entry.surplus_marks, entry.purchase_marks = listed(marks.surplus, other_ledger), listed(marks.purchase, other_ledger)
            if marks.signature ~= "" then
                local marked = solve_marked(marks)
                entry.marked = marked
                entry.reach, entry.share = reach_of(marked, other_ledger)
                if marked.priced then
                    entry.reach_priced = {}
                    for _, books in ipairs(marked.priced) do
                        entry.reach_priced[#entry.reach_priced + 1] = (reach_of(books, other_ledger))
                    end
                end
            end
        end
    end

    local best = M.steered_toward(toward, ledger.machines)
    if best and best.reach ~= "arrived" and best.reach ~= "broken"
        and not (best.reach == "larger" and M.clears_unmarked(best.marked)) then
        local other_ledger = assert(other_of[best].ledger)
        local first = M.markers_toward(ledger, other_ledger, structure)
        local all = M.markers_toward(ledger, other_ledger, structure, true)
        if all.signature ~= first.signature then
            local marked = solve_marked(all)
            local class, share = reach_of(marked, other_ledger)
            best.second = {
                surplus_marks = listed(all.surplus, other_ledger, first.surplus),
                purchase_marks = listed(all.purchase, other_ledger, first.purchase),
                marked = marked, reach = class, share = share,
            }
        end
    end
    return toward
end

---The entry of a steering record for the smallest other plan that runs at
---least M.STEER_CUT fewer machines than the audited one and has something to
---mark, and whether any other plan is that much smaller at all. The sheet
---prints this entry and tests/audit/triage.lua decides on it.
---@param toward table[]
---@param machines number The audited plan's.
---@return table? entry
---@return boolean smaller
function M.steered_toward(toward, machines)
    local best, smaller = nil, false
    local limit = machines * (1 - M.STEER_CUT) * (1 + 1e-9)
    for _, entry in ipairs(toward) do
        if entry.smaller == true and type(entry.machines) == "number" and entry.machines <= limit then
            smaller = true
            -- Read back from JSON, a missing value is a table of its own.
            if type(entry.reach) == "string" and (not best or entry.machines < best.machines) then best = entry end
        end
    end
    return best, smaller
end

---The other plans of a problem for M.steering, solved here: the two built from
---the audited books (trim, lean) and the priced reference plans.
---@param prob AuditProblem
---@param structure AuditStructure
---@param audited AuditLedger
---@param names string[] Of "trim" | "lean" | "strict" | "sparing" | "lax".
---@return AuditOtherPlan[]
function M.other_plans(prob, structure, audited, names)
    local others = {}
    for _, name in ipairs(names) do
        local plan
        if name == "trim" then
            plan = M.plan_trim(prob, audited)
        elseif name == "lean" then
            plan = M.plan_lean(prob, audited)
        else
            plan = M.plan(prob, structure, name)
        end
        local other = { name = name, state = plan.state }
        if plan.state == "finished" then
            local ledger = M.ledger(prob, plan.x, structure)
            if name == "trim" then
                other.verdict = M.trimmed(audited, ledger, plan, structure).verdict
            elseif name == "lean" then
                other.verdict = M.leaned(audited, ledger, plan, structure).verdict
            end
            local inside = not other.verdict or other.verdict == "fewer" or other.verdict == "same"
            if inside and M.targets_met(ledger) then other.ledger = ledger end
        end
        others[#others + 1] = other
    end
    return others
end

return M
