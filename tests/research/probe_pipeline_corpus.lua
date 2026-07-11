---@diagnostic disable: undefined-global
-- Corpus driver for the definition-compliant placement pipelines (see
-- probe_prune_pipelines.lua for the share-string variant and the rationale:
-- compliance = superset generator + irreducibility prune, so the competition
-- is generator cost x superset size). Compares per dump:
--   batch    sequential single-open (the shipped loop) + prune
--   lawwit   static law placement (0 solves) + feasibility repair
--            + ONE witness solve (tiny L1 price on open escapes; groups the
--            witness leaves unused are proven closable at no extra solves)
--            + prune probes on the used groups only
-- law+prune-without-witness costs exactly gen + |law set| probes, so it is
-- derived from the lawwit line (lawn=) instead of being run.
-- Uses the SHIPPED solver/placement.lua machinery end-to-end (row-equilibrated
-- Phase-I, material_base grain) on the research corpus protocol (anchor
-- lower-0 targets + forcerec>=1 floors, added AFTER shape_phase1 so the
-- floors carry no artificials).
--   luajit tests/research/probe_pipeline_corpus.lua <dump>
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"

local PATH = assert(arg[1])
local fid = PATH:match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

local L2_RECIPE_EPS = 2 ^ -10
local VIOLATION_QUAD = 2 ^ 11
local VIOLATION_FLOOR = 2 ^ -8
local MAX_OPEN = 24

local anchor = {}
for _, c in ipairs(prob.constraints) do
    anchor[#anchor + 1] = { type = c.type, name = c.name, quality = c.quality,
        limit_type = "lower", limit_amount_per_second = 0 }
end

local function add_forcerec(p)
    local recs = {}
    for k, pr in pairs(p.primals) do
        if pr.kind == "recipe" then recs[#recs + 1] = k end
    end
    table.sort(recs)
    for _, k in ipairs(recs) do
        local dual = "forcerec/" .. k
        p:add_lower_limit_constraint(dual, 1)
        p:add_subject_term(k, dual, 1)
    end
end

local function build(opts)
    opts = opts or {}
    return cp.create_problem("pp", anchor, prob.normalized_lines, nil, {
        reachability_gating = false,
        deficit_seeding = false,
        catalyst_closure = false,
        surplus_sink_gating = false,
        recipe_epsilon = L2_RECIPE_EPS,
        hatch_exclude = opts.hatch,
        sink_exclude = opts.sink,
    })
end
local function solve(p, limit)
    return harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = limit or 600 })
end

-- base (all-elastic L2)
local base = build()
add_forcerec(base)
cp.shape_l2(base, VIOLATION_QUAD, VIOLATION_FLOOR)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("pp v=base st=%s seed=%s\n"):format(tostring(st0), fid))
    return
end
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local ngrp = 0
for _ in pairs(groups) do ngrp = ngrp + 1 end
if ngrp == 0 or (S0.imp + S0.dmp) <= 1e-9 then
    io.write(("pp v=novio n_grp=%d seed=%s\n"):format(ngrp, fid))
    return
end
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)
local base_total = S0.imp + S0.dmp

local n_p1 = 0
---@param placed table<string, true>
---@param price boolean? tiny L1 price on the open escapes (witness mode)
---@return number|nil mapped_art, table|nil support, table|nil gp
local function phase1(placed, price)
    n_p1 = n_p1 + 1
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    if price then
        for key, pr in pairs(p.primals) do
            if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
                local coefficient = (p.subject_terms[key] or {})[pr.material] or 1
                pr.cost = 2 ^ -10 * math.abs(coefficient)
            end
        end
    end
    add_forcerec(p)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil, nil, nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped, support, placement.violation_stats(p, v.x).gp
end

local function open_until_feasible(placed)
    for _ = 1, MAX_OPEN do
        local mapped, support = phase1(placed)
        if mapped and mapped <= ART_TOL then return true end
        local opened = false
        for _, s in ipairs(support or {}) do
            local b = mat2base[s.row]
            if b and not placed[b] then
                placed[b] = true
                opened = true
                break
            end
        end
        if not opened then return false end
    end
    return false
end

local function prune(placed, only)
    local list = {}
    for b in pairs(placed) do
        if not only or only[b] then list[#list + 1] = b end
    end
    table.sort(list, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    for _, b in ipairs(list) do
        placed[b] = nil
        local m = phase1(placed)
        if not (m and m <= ART_TOL) then placed[b] = true end
    end
end

local function restricted_ratio(placed)
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    add_forcerec(p)
    cp.shape_l2(p, VIOLATION_QUAD, VIOLATION_FLOOR)
    local st, v = solve(p, 1200)
    if st ~= "finished" or not v then return nil, tostring(st) end
    local S1 = placement.violation_stats(p, v.x)
    return (S1.imp + S1.dmp) / base_total, "finished"
end

local function report(tag, placed, extra)
    local final = 0
    for _ in pairs(placed) do final = final + 1 end
    local ratio, st = restricted_ratio(placed)
    io.write(("pp v=%s n_grp=%d base_act=%s p1=%d final=%d ratio=%s st=%s%s seed=%s\n"):format(
        tag, ngrp, (function()
            local n = 0
            for _, phys in pairs(S0.gp) do
                if phys > 1e-6 then n = n + 1 end
            end
            return n
        end)(), n_p1, final,
        ratio and ("%.4g"):format(ratio) or "-", st, extra or "", fid))
end

-- ---- batch ----
do
    n_p1 = 0
    local placed = {}
    local ok = open_until_feasible(placed)
    if not ok then
        io.write(("pp v=batch st=open_stuck p1=%d seed=%s\n"):format(n_p1, fid))
    else
        prune(placed)
        report("batch", placed)
    end
end

-- ---- lawwit ----
do
    n_p1 = 0
    local placed = placement.law_placement(base, prob.normalized_lines, S0.gp)
    local lawn = 0
    for _ in pairs(placed) do lawn = lawn + 1 end
    local ok = open_until_feasible(placed)
    if not ok then
        io.write(("pp v=lawwit st=open_stuck p1=%d lawn=%d seed=%s\n"):format(n_p1, lawn, fid))
    else
        local gen = n_p1
        local dropped, used = 0, nil
        local mapped, _, wgp = phase1(placed, true)
        if mapped and mapped <= ART_TOL and wgp then
            used = {}
            for b in pairs(placed) do
                if (wgp[b] or 0) > SUPPORT_TOL then
                    used[b] = true
                else
                    placed[b] = nil
                    dropped = dropped + 1
                end
            end
        end
        prune(placed, used)
        report("lawwit", placed, (" gen=%d lawn=%d wdrop=%d"):format(gen, lawn, dropped))
    end
end
