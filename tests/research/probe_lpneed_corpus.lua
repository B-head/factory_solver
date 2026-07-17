---@diagnostic disable: undefined-global
-- Corpus measurement for "which elastic-necessity questions need an LP":
-- replay the batch placement (single-open loop + prune) under the research
-- protocol (anchor lower>=0 + forcerec) and, at EVERY Phase-I query, also
-- run the static tier-1/2 decision (tests/research/lpneed_static.lua) on the
-- same restricted build. Records per query:
--   lq seed= q= kind=loop|prune g=<group|-> ncl=<closed groups>
--      s=<verdict>/<tier>/<reason> k=<nullity|-> o=<feasible|infeasible|stuck>
--      agree=<1|0|u>
-- (kind=solo lines carry the static verdict only, one per violation group
-- with everything else open -- the an2 core annotation is the recorded
-- oracle for those, joined offline by seed+g.)
-- Summary:
--   lqS seed= ngrp= nq= dec= und= wrong= t1= t2= sv_dec= sv_und= p1=<oracle solves>
--   luajit tests/research/probe_lpneed_corpus.lua <dump>
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"
local lpneed = require "tests/research/lpneed_static"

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
    return cp.create_problem("lpneed", anchor, prob.normalized_lines, nil, {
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

-- base L2: tolerance calibration only (the batch shipped semantics)
local base = build()
add_forcerec(base)
cp.shape_l2(base, VIOLATION_QUAD, VIOLATION_FLOOR)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("lqS seed=%s st=base_%s\n"):format(fid, tostring(st0)))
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
    io.write(("lqS seed=%s st=novio n_grp=%d\n"):format(fid, ngrp))
    return
end
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)

local n_p1 = 0
local function oracle(placed)
    n_p1 = n_p1 + 1
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    add_forcerec(p)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil, nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped, support
end
local function static(placed)
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    -- Match the pipeline's question: the batch verdict reads MAPPED artificial
    -- mass only, so every row whose artificial it ignores (neither a violation
    -- group variant row nor target machinery) is a free row for the static
    -- decision. Floors are added after, so they stay hard, like shape_phase1's
    -- ordering in the oracle.
    local target_rows = {}
    for key, pr in pairs(p.primals) do
        if pr.kind == "elastic" or pr.kind == "headroom" then
            for row in pairs(p.subject_terms[key] or {}) do target_rows[row] = true end
        end
    end
    local free = {}
    for row in pairs(p.duals) do
        if not mat2base[row] and not target_rows[row] then free[row] = true end
    end
    add_forcerec(p)
    local ok, res = pcall(lpneed.decide, p, { free_rows = free })
    if not ok then return { verdict = "error", tier = 3, reason = tostring(res), passes = 0 } end
    return res
end

local nq, dec, und, wrong, t1c, t2c = 0, 0, 0, 0, 0, 0

-- ======== batch loop (single-open, shipped semantics) ========
local placed = {}
local feasible = false
for _ = 1, MAX_OPEN do
    -- run both; need the support to drive the loop, so call oracle directly
    local ncl = ngrp
    for _ in pairs(placed) do ncl = ncl - 1 end
    local res = static(placed)
    local mapped, support = oracle(placed)
    local o = mapped == nil and "stuck" or (mapped <= ART_TOL and "feasible" or "infeasible")
    local agree
    if res.verdict == "undecided" or res.verdict == "error" or o == "stuck" then
        agree = "u"
        und = und + 1
    elseif res.verdict == o then
        agree = "1"
        dec = dec + 1
        if res.tier == 1 then t1c = t1c + 1 else t2c = t2c + 1 end
    else
        agree = "0"
        wrong = wrong + 1
    end
    nq = nq + 1
    io.write(("lq seed=%s q=%d kind=loop g=- ncl=%d s=%s/%d/%s k=%s o=%s art=%.6g agree=%s\n")
        :format(fid, nq, ncl, res.verdict, res.tier, res.reason,
            res.nullity and tostring(res.nullity) or "-", o, mapped or -1, agree))
    if mapped == nil then break end
    if mapped <= ART_TOL then
        feasible = true
        break
    end
    local opened = nil
    for _, s in ipairs(support) do
        local b = mat2base[s.row]
        if b and not placed[b] then
            placed[b] = true
            opened = b
            break
        end
    end
    if not opened then break end
end

-- ======== prune (physically smallest first, shipped semantics) ========
if feasible then
    local prune = {}
    for b in pairs(placed) do prune[#prune + 1] = b end
    table.sort(prune, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    for _, b in ipairs(prune) do
        placed[b] = nil
        -- Same formula as the loop's: groups still closed for THIS query, i.e.
        -- ngrp minus the trial placement (b already removed). Was written out as
        -- a literal 0, which lost the axis exactly where it matters -- a prune
        -- query IS "the problem with N elastics open, close one and re-decide",
        -- and N moves as the sweep drops openings.
        local ncl = ngrp
        for _ in pairs(placed) do ncl = ncl - 1 end
        local res = static(placed)
        local mapped = oracle(placed)
        local o = mapped == nil and "stuck" or (mapped <= ART_TOL and "feasible" or "infeasible")
        local agree
        if res.verdict == "undecided" or res.verdict == "error" or o == "stuck" then
            agree = "u"
            und = und + 1
        elseif res.verdict == o then
            agree = "1"
            dec = dec + 1
            if res.tier == 1 then t1c = t1c + 1 else t2c = t2c + 1 end
        else
            agree = "0"
            wrong = wrong + 1
        end
        nq = nq + 1
        io.write(("lq seed=%s q=%d kind=prune g=%s ncl=%d s=%s/%d/%s k=%s o=%s art=%.6g agree=%s\n")
            :format(fid, nq, b, ncl, res.verdict, res.tier, res.reason,
                res.nullity and tostring(res.nullity) or "-", o, mapped or -1, agree))
        if not (mapped and mapped <= ART_TOL) then placed[b] = true end
    end
end

-- ======== solo context: static only (an2 core annotation = offline oracle) ========
local sv_dec, sv_und = 0, 0
for _, b in ipairs(gorder) do
    local solo = {}
    for k in pairs(groups) do solo[k] = (k ~= b) and true or nil end
    local res = static(solo)
    if res.verdict == "undecided" or res.verdict == "error" then
        sv_und = sv_und + 1
    else
        sv_dec = sv_dec + 1
    end
    io.write(("lqsolo seed=%s g=%s s=%s/%d/%s k=%s\n")
        :format(fid, b, res.verdict, res.tier, res.reason,
            res.nullity and tostring(res.nullity) or "-"))
end

io.write(("lqS seed=%s ngrp=%d nq=%d dec=%d und=%d wrong=%d t1=%d t2=%d sv_dec=%d sv_und=%d p1=%d tol=%.6g fin=%s\n")
    :format(fid, ngrp, nq, dec, und, wrong, t1c, t2c, sv_dec, sv_und, n_p1, ART_TOL,
        feasible and "ok" or "stuck"))
