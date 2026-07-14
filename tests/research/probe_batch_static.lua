---@diagnostic disable: undefined-global
-- Static-accelerated batch placement.
--
-- The shipped "batch" pipeline (single-open Phase-I loop + physically-smallest-
-- first prune) is LP-bound: EVERY query -- "is this closed set still feasible?"
-- in the loop, and "if I also close g, still feasible?" in the prune -- pays a
-- full Phase-I solve. The static tier-1/2 decision (tests/research/lpneed_static)
-- answers those same feasibility questions in linear/closed form for a large
-- share of queries, with a soundness contract (infeasible/feasible agree with
-- the Phase-I oracle; only "undecided" needs the LP).
--
-- This probe runs TWO pipelines on the same problem and compares:
--   BASE  -- shipped semantics, LP every query. Doubles as a soundness monitor:
--            at each query the static verdict is also computed and checked
--            against the LP (agree/wrong), exactly as probe_lpneed_corpus.
--   ACC   -- static-first. Skip the LP whenever static is decisive; in the
--            loop, use the tier-1 conflict row (res.detail) to pick the group
--            to open without a solve; only pay the LP on "undecided". The final
--            ACC set is independently confirmed feasible by one oracle solve.
--
-- Per-dump line (bs ...): LP-solve counts for both pipelines, split loop/prune,
-- the two final set sizes and whether they match, and the soundness tally.
--   luajit tests/research/probe_batch_static.lua <dump> [verbose]
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"
local lpneed = require "tests/research/lpneed_static"

local PATH = assert(arg[1])
local VERBOSE = arg[2] == "verbose"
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
    return cp.create_problem("bstatic", anchor, prob.normalized_lines, nil, {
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

-- base L2: tolerance calibration + group inventory (shipped batch semantics)
local base = build()
add_forcerec(base)
cp.shape_l2(base, VIOLATION_QUAD, VIOLATION_FLOOR)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("bsS seed=%s st=base_%s\n"):format(fid, tostring(st0)))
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
    io.write(("bsS seed=%s st=novio n_grp=%d\n"):format(fid, ngrp))
    return
end
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)

-- ---- shared query engines ---------------------------------------------------
local n_lp = 0 -- global LP-solve counter (attributed to whichever pipeline runs)
-- Full Phase-I oracle on `placed`: returns mapped-artificial mass and support,
-- or nil on a stuck solve. Mirrors probe_lpneed_corpus.oracle.
local function oracle(placed)
    n_lp = n_lp + 1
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
-- Static tier-1/2 decision on `placed`, matched to the pipeline's "mapped art
-- only" question (free-rows = every row whose artificial the batch verdict
-- ignores). Mirrors probe_lpneed_corpus.static.
local function static(placed)
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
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

local function set_of(placed)
    local t = {}
    for b in pairs(placed) do t[#t + 1] = b end
    table.sort(t)
    return t
end
local function same_set(a, b)
    local sa, sb = set_of(a), set_of(b)
    if #sa ~= #sb then return false end
    for i = 1, #sa do if sa[i] ~= sb[i] then return false end end
    return true
end

-- =============================================================================
-- BASE pipeline: LP every query + static soundness monitor.
-- =============================================================================
local base_lp0 = n_lp
local dec, und, wrong = 0, 0, 0
local wrong_sf, wrong_si = 0, 0 -- sf = static feasible/LP infeasible (DANGEROUS); si = reverse (dust, safe)
local function monitor(res, o)
    if res.verdict == "undecided" or res.verdict == "error" or o == "stuck" then
        und = und + 1
    elseif res.verdict == o then
        dec = dec + 1
    else
        wrong = wrong + 1
        if res.verdict == "feasible" and o == "infeasible" then wrong_sf = wrong_sf + 1
        else wrong_si = wrong_si + 1 end
    end
end

local function copy_set(s) local t = {}; for k in pairs(s) do t[k] = true end; return t end

-- LP-driven opening loop (shipped semantics), shared by BASE and PRUNE-ONLY.
local loop_set = {}
local base_feasible = false
local base_loop_lp = 0
for _ = 1, MAX_OPEN do
    local res = static(loop_set)
    local mapped, support = oracle(loop_set); base_loop_lp = base_loop_lp + 1
    local o = mapped == nil and "stuck" or (mapped <= ART_TOL and "feasible" or "infeasible")
    monitor(res, o)
    if mapped == nil then break end
    if mapped <= ART_TOL then base_feasible = true; break end
    local opened = nil
    for _, s in ipairs(support) do
        local b = mat2base[s.row]
        if b and not loop_set[b] then loop_set[b] = true; opened = b; break end
    end
    if not opened then break end
end
local function prune_order()
    local order = set_of(loop_set)
    table.sort(order, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    return order
end

-- BASE prune: LP every drop test.
local base_placed = copy_set(loop_set)
local base_prune_lp = 0
if base_feasible then
    for _, b in ipairs(prune_order()) do
        base_placed[b] = nil
        local res = static(base_placed)
        local mapped = oracle(base_placed); base_prune_lp = base_prune_lp + 1
        local o = mapped == nil and "stuck" or (mapped <= ART_TOL and "feasible" or "infeasible")
        monitor(res, o)
        if not (mapped and mapped <= ART_TOL) then base_placed[b] = true end
    end
end
local base_lp = n_lp - base_lp0

-- PRUNE-ONLY acceleration: identical LP-driven loop set, static-accelerated
-- prune (skip the LP whenever static is decisive; LP only on undecided). This
-- is the set-preserving variant (its result equals BASE's modulo the dust band).
local po_lp0 = n_lp
local po_placed = copy_set(loop_set)
local po_prune_lp, po_prune_static = 0, 0
if base_feasible then
    for _, b in ipairs(prune_order()) do
        po_placed[b] = nil
        local res = static(po_placed)
        if res.verdict == "infeasible" then
            po_placed[b] = true; po_prune_static = po_prune_static + 1
        elseif res.verdict == "feasible" then
            po_prune_static = po_prune_static + 1
        else
            local mapped = oracle(po_placed); po_prune_lp = po_prune_lp + 1
            if not (mapped and mapped <= ART_TOL) then po_placed[b] = true end
        end
    end
end
local po_lp = n_lp - po_lp0
local po_confirm = "-"
if base_feasible then
    local mapped = oracle(po_placed)
    po_confirm = (mapped ~= nil and mapped <= ART_TOL) and "ok" or ("BAD:" .. tostring(mapped))
end
local po_match = same_set(po_placed, base_placed) and "1" or "0"

-- =============================================================================
-- ACC pipeline: static-first, skip the LP whenever static is decisive.
-- =============================================================================
local acc_lp0 = n_lp
local acc_placed = {}
local acc_feasible = false
local acc_loop_lp, acc_loop_static = 0, 0
local last_detail = nil
for _ = 1, MAX_OPEN do
    local res = static(acc_placed)
    if res.verdict == "feasible" then
        acc_feasible = true; break
    elseif res.verdict == "infeasible" then
        -- try a static opening target from the tier-1 conflict row
        local tgt = res.detail and mat2base[res.detail]
        if tgt and not acc_placed[tgt] and res.detail ~= last_detail then
            acc_placed[tgt] = true; last_detail = res.detail
            acc_loop_static = acc_loop_static + 1
        else
            -- no usable static target (tier-2, non-material row, or no progress):
            -- fall back to the LP for the support-driven choice.
            local mapped, support = oracle(acc_placed); acc_loop_lp = acc_loop_lp + 1
            if mapped == nil then break end
            if mapped <= ART_TOL then acc_feasible = true; break end
            local opened = nil
            for _, s in ipairs(support) do
                local b = mat2base[s.row]
                if b and not acc_placed[b] then acc_placed[b] = true; opened = b; break end
            end
            if not opened then break end
            last_detail = nil
        end
    else
        -- undecided/error: LP decides feasibility and the opening target
        local mapped, support = oracle(acc_placed); acc_loop_lp = acc_loop_lp + 1
        if mapped == nil then break end
        if mapped <= ART_TOL then acc_feasible = true; break end
        local opened = nil
        for _, s in ipairs(support) do
            local b = mat2base[s.row]
            if b and not acc_placed[b] then acc_placed[b] = true; opened = b; break end
        end
        if not opened then break end
        last_detail = nil
    end
end
local acc_prune_lp, acc_prune_static = 0, 0
if acc_feasible then
    local order = set_of(acc_placed)
    table.sort(order, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    for _, b in ipairs(order) do
        acc_placed[b] = nil
        local res = static(acc_placed)
        if res.verdict == "infeasible" then
            acc_placed[b] = true; acc_prune_static = acc_prune_static + 1 -- necessary: keep, no LP
        elseif res.verdict == "feasible" then
            acc_prune_static = acc_prune_static + 1                       -- drop, no LP
        else
            local mapped = oracle(acc_placed); acc_prune_lp = acc_prune_lp + 1
            if not (mapped and mapped <= ART_TOL) then acc_placed[b] = true end
        end
    end
end
local acc_lp = n_lp - acc_lp0

-- confirm the ACC final set is genuinely feasible (not counted in acc_lp)
local acc_confirm = "-"
if acc_feasible then
    local mapped = oracle(acc_placed)
    acc_confirm = (mapped ~= nil and mapped <= ART_TOL) and "ok" or ("BAD:" .. tostring(mapped))
end

local match = same_set(acc_placed, base_placed) and "1" or "0"
io.write(("bs seed=%s ngrp=%d base_lp=%d(l%d/p%d) acc_lp=%d(l%d/p%d) acc_skip=%d(l%d/p%d) "
    .. "n_base=%d n_acc=%d match=%s conf=%s po_lp=%d po_match=%s po_conf=%s feas=%s/%s wrong=%d wsf=%d wsi=%d dec=%d und=%d\n")
    :format(fid, ngrp, base_lp, base_loop_lp, base_prune_lp,
        acc_lp, acc_loop_lp, acc_prune_lp,
        acc_loop_static + acc_prune_static, acc_loop_static, acc_prune_static,
        #set_of(base_placed), #set_of(acc_placed), match, acc_confirm,
        po_lp, po_match, po_confirm,
        base_feasible and "ok" or "stuck", acc_feasible and "ok" or "stuck",
        wrong, wrong_sf, wrong_si, dec, und))
if wrong_sf > 0 then io.write(("bsDANGER seed=%s wrong_sf=%d wrong_si=%d\n"):format(fid, wrong_sf, wrong_si)) end

if VERBOSE then
    io.write("  BASE set: " .. table.concat(set_of(base_placed), ","):gsub("[a-z]+/", "") .. "\n")
    io.write("  ACC  set: " .. table.concat(set_of(acc_placed), ","):gsub("[a-z]+/", "") .. "\n")
end
