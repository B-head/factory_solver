---@diagnostic disable: undefined-global
-- Axis-2 ground-truth annotation: per violation group, is it CORE (closing it
-- alone with every other group open makes the problem infeasible = it sits in
-- EVERY definition-compliant placement)? One Phase-I probe per group. Also
-- records, per group, the structural attributes a static generator could key
-- on, plus what the law2+wit pipeline did with it, so the corpus answers:
--   * law verification at CORE level: does every core group carry an
--     SCC/fork attribute? (stronger than the old ACTIVE-level verification)
--   * where law2's remaining waste probes live, by structural category
--   * which attribute categories never appear in core -> law3 drop rules
--
-- v2 verdicts (the v1 run had ~10% false-positive cores): a solo-close probe
-- leaves 1e-6..1e-5 analytic-centre dust on UNRELATED rows when many escapes
-- are open, and the absolute ART_TOL floor sits below that band on dumps
-- whose base violation is itself dust-scale. Three self-calibrating fixes:
--   * an all-OPEN control probe measures the dump's own dust band; the
--     verdict threshold is max(ART_TOL, 4x control dust);
--   * an all-CLOSED probe first: feasible => core is empty, skip every solo;
--   * base-witness prefilter: a group whose escapes the base L2 leaves
--     unused is proven not-core by the base solution itself -- no probe.
-- A solo probe that does not converge is counted "unknown", never core.
-- Output, per dump:
--   anS seed=... n_grp= nC= nUnk= nS= missCS= p1= dust= ac=   (summary)
--   an seed=... g=<base> core= inS= used= fin= gp= scc= self= jg= jfree= jdia= jcons= npr= ncs=
--     jg    = max grouped-output arity over junctions producing it (0 = none)
--     jfree = 1 if some producing junction also has a free/ungrouped output
--     jdia  = 1 if some producing junction immediately reconverges (one
--             recipe consumes >=2 of its grouped outputs)
--     jcons = max grouped-input arity over multi-input recipes consuming it
--     npr/ncs = distinct producing / consuming recipe counts (bridges count)
--   luajit tests/research/probe_core_annotate.lua <dump>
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
    return cp.create_problem("core-an", anchor, prob.normalized_lines, nil, {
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

local base = build()
add_forcerec(base)
cp.shape_l2(base, VIOLATION_QUAD, VIOLATION_FLOOR)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("anS seed=%s st=base_%s\n"):format(fid, tostring(st0)))
    return
end
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local ngrp, gorder = 0, {}
for b in pairs(groups) do
    ngrp = ngrp + 1
    gorder[#gorder + 1] = b
end
table.sort(gorder)
if ngrp == 0 or (S0.imp + S0.dmp) <= 1e-9 then
    io.write(("anS seed=%s st=novio n_grp=%d\n"):format(fid, ngrp))
    return
end
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)

local n_p1 = 0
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

-- ---- CORE: close each group alone, everything else open ----
-- Self-calibration: all-open control (pure dust) and all-closed shortcut.
local all_open = {}
for b in pairs(groups) do all_open[b] = true end
local dust0 = phase1(all_open) or 0
local TOL2 = math.max(ART_TOL, 4 * dust0)
local ac = phase1({})
local core, unknown = {}, {}
local nC, nUnk = 0, 0
if not (ac and ac <= TOL2) then
    for _, b in ipairs(gorder) do
        -- base-witness prefilter: base leaves b's escapes unused -> not core
        if (S0.gp[b] or 0) > SUPPORT_TOL then
            local solo = {}
            for k in pairs(groups) do solo[k] = (k ~= b) and true or nil end
            local m = phase1(solo)
            if m == nil then
                unknown[b] = true
                nUnk = nUnk + 1
            elseif m > TOL2 then
                core[b] = true
                nC = nC + 1
            end
        end
    end
end

-- ---- structural attributes per group ----
local g = placement.material_graph(base, prob.normalized_lines, mat2base)
local attr = {}
for _, b in ipairs(gorder) do
    attr[b] = { scc = 0, self = 0, jg = 0, jfree = 0, jdia = 0, jcons = 0, npr = 0, ncs = 0 }
end
-- scc / self from the shipped graph
for _, b in ipairs(gorder) do
    for _, row in ipairs(groups[b]) do
        local id = g.sccid[row]
        if id and g.sccsize[id] >= 2 then attr[b].scc = 1 end
        if (g.adj[row] and g.adj[row][row]) or g.selfloop[b] then attr[b].self = 1 end
    end
end
-- recipe-level pass: junction arities, free siblings, immediate diamonds,
-- producer/consumer counts. Same row semantics as material_graph.
local free = g.free
local prod_recipes, cons_recipes = {}, {} ---@type table<string, table<string, true>>
local junction_of = {} ---@type table<string, {outs: table<string, true>, nout: integer, hasfree: boolean}[]>
local rkeys = {}
for key, pr in pairs(base.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then rkeys[#rkeys + 1] = key end
end
table.sort(rkeys)
local recipe_cons = {} ---@type table<string, table<string, true>> recipe -> consumed bases
for _, key in ipairs(rkeys) do
    local prods, cons, nfree = {}, {}, 0
    for row, coefficient in pairs(base.subject_terms[key] or {}) do
        if mat2base[row] then
            if coefficient > 0 then
                prods[mat2base[row]] = true
            elseif coefficient < 0 then
                cons[mat2base[row]] = true
            end
        elseif free[row] then
            if coefficient > 0 then nfree = nfree + 1 end
        end
    end
    local np, nc = 0, 0
    for _ in pairs(prods) do np = np + 1 end
    for _ in pairs(cons) do nc = nc + 1 end
    recipe_cons[key] = cons
    for b in pairs(prods) do
        prod_recipes[b] = prod_recipes[b] or {}
        prod_recipes[b][key] = true
        if np >= 2 or (np >= 1 and nfree > 0) then
            junction_of[b] = junction_of[b] or {}
            junction_of[b][#junction_of[b] + 1] = { outs = prods, nout = np, hasfree = nfree > 0 }
        end
    end
    for b in pairs(cons) do
        cons_recipes[b] = cons_recipes[b] or {}
        cons_recipes[b][key] = true
        if nc >= 2 and attr[b] then
            attr[b].jcons = math.max(attr[b].jcons, nc)
        end
    end
end
for _, b in ipairs(gorder) do
    local a = attr[b]
    for _ in pairs(prod_recipes[b] or {}) do a.npr = a.npr + 1 end
    for _ in pairs(cons_recipes[b] or {}) do a.ncs = a.ncs + 1 end
    for _, j in ipairs(junction_of[b] or {}) do
        a.jg = math.max(a.jg, j.nout)
        if j.hasfree then a.jfree = 1 end
        if j.nout >= 2 then
            -- immediate diamond: one recipe consumes >=2 of this junction's
            -- grouped outputs
            for rk in pairs(cons_recipes[b] or {}) do
                local hit = 0
                for ob in pairs(j.outs) do
                    if recipe_cons[rk][ob] then hit = hit + 1 end
                end
                if hit >= 2 then
                    a.jdia = 1
                    break
                end
            end
        end
    end
end

-- ---- law2 pipeline (no restricted L2; we only need S, used, final) ----
local placedS, units, junctions = placement.law_placement(base, prob.normalized_lines, S0.gp)
placedS = {}
local function rep_of(members)
    local best, best_phys = nil, -1
    for _, m in ipairs(members) do
        local phys = S0.gp[m] or 0
        if phys > best_phys or (phys == best_phys and (best == nil or m < best)) then
            best, best_phys = m, phys
        end
    end
    return best
end
for _, members in ipairs(units) do
    local r = rep_of(members)
    if r then placedS[r] = true end
end
for _, outs in ipairs(junctions) do
    if #outs >= 2 then
        local r = rep_of(outs)
        if r then placedS[r] = true end
    end
end
local inS = {}
for b in pairs(placedS) do inS[b] = true end
local nS = 0
for _ in pairs(inS) do nS = nS + 1 end

local placed = {}
for b in pairs(placedS) do placed[b] = true end
local feasible = false
for _ = 1, MAX_OPEN do
    local m, support = phase1(placed)
    if m and m <= TOL2 then
        feasible = true
        break
    end
    local opened = false
    for _, s in ipairs(support or {}) do
        local b = mat2base[s.row]
        if b and not placed[b] then
            placed[b] = true
            opened = true
            break
        end
    end
    if not opened then break end
end
local usedw = {}
if feasible then
    local m, _, wgp = phase1(placed, true)
    if m and m <= TOL2 and wgp then
        for b in pairs(placed) do
            if (wgp[b] or 0) > SUPPORT_TOL then
                usedw[b] = true
            else
                placed[b] = nil
            end
        end
    end
    local list = {}
    for b in pairs(placed) do
        if usedw[b] then list[#list + 1] = b end
    end
    table.sort(list, function(x, y)
        local px, py = S0.gp[x] or 0, S0.gp[y] or 0
        if px ~= py then return px < py end
        return x < y
    end)
    for _, b in ipairs(list) do
        placed[b] = nil
        local m2 = phase1(placed)
        if not (m2 and m2 <= TOL2) then placed[b] = true end
    end
end

local missCS = 0
for b in pairs(core) do
    if not inS[b] then missCS = missCS + 1 end
end
io.write(("anS seed=%s n_grp=%d nC=%d nS=%d missCS=%d p1=%d st=%s\n")
    :format(fid, ngrp, nC, nS, missCS, n_p1, feasible and "ok" or "stuck"))
for _, b in ipairs(gorder) do
    local a = attr[b]
    io.write(("an seed=%s g=%s core=%d inS=%d used=%d fin=%d gp=%.4g scc=%d self=%d jg=%d jfree=%d jdia=%d jcons=%d npr=%d ncs=%d\n")
        :format(fid, b, core[b] and 1 or 0, inS[b] and 1 or 0,
            usedw[b] and 1 or 0, placed[b] and 1 or 0, S0.gp[b] or 0,
            a.scc, a.self, a.jg, a.jfree, a.jdia, a.jcons, a.npr, a.ncs))
end
