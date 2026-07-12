---@diagnostic disable: undefined-global
-- SCC intrinsic min_keep classifier with STATIC PRUNING -- the nb>6 backlog
-- unlocker for the scc-multiple-elastics research (probe_scc_classify_wide
-- SKIP_LARGEd 128 SCCs because every keep-combo cost one LP solve).
--
-- Per keep-combo the lpneed_static decision runs first on ONE prebuilt
-- problem (closed groups = preset dropped columns); only combos it leaves
-- undecided pay a certified Phase-I solve (shape_phase1, mapped-art verdict
-- -- not the "L2 unfinished" faith-read of the original probes). Measured on
-- seed_112: 20/26 combos decide statically, and the infeasible side -- the
-- bulk of every level below and at min_keep -- is almost entirely tier 1.
--
-- Output (one line per size>=2 SCC unit, group grain = material_base):
--   clsP seed= scc_id= size= nb= pf= cf= xf= min_keep= feas=X/Y stat=S lp=L
--        wrong=W ex={..}|{..}
--   min_keep=?? -> nothing feasible up to KMAX; BUDGET -> level skipped.
-- wrong counts static verdicts that contradict an LP run on the same combo
-- (soundness cross-check: static-feasible combos are ALSO LP-verified, so
-- every reported feasible verdict is oracle-backed).
--   luajit tests/research/probe_scc_classify_pruned.lua <dump> [kmax=6]
io.stdout:setvbuf('no')
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"
local lpneed = require "tests/research/lpneed_static"

local PATH = assert(arg[1])
local KMAX = tonumber(arg[2]) or 6
local COMBO_BUDGET = 30000
local LP_BUDGET = 500
local fid = PATH:match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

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
        p:add_lower_limit_constraint("forcerec/" .. k, 1)
        p:add_subject_term(k, "forcerec/" .. k, 1)
    end
end
local function build(opts)
    opts = opts or {}
    return cp.create_problem("clsP", anchor, prob.normalized_lines, nil, {
        reachability_gating = false, deficit_seeding = false,
        catalyst_closure = false, surplus_sink_gating = false,
        recipe_epsilon = 2 ^ -10,
        hatch_exclude = opts.hatch, sink_exclude = opts.sink,
    })
end
local function solve(p, limit)
    return harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = limit or 600 })
end

-- base L2: tolerance calibration (same as the lpneed corpus probe)
local base = build()
add_forcerec(base)
cp.shape_l2(base, 2 ^ 11, 2 ^ -8)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("clsPS seed=%s st=base_%s\n"):format(fid, tostring(st0)))
    return
end
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)

-- SCC units at group grain, from the shipped variant-level graph
local g = placement.material_graph(base, prob.normalized_lines, mat2base)
local unit_bases, unit_size = {}, {} ---@type table<integer, table<string, true>>, table<integer, integer>
for _, row in ipairs(g.sorted_nodes) do
    local id = g.sccid[row]
    if id and g.sccsize[id] >= 2 then
        unit_size[id] = g.sccsize[id]
        local base_key = mat2base[row]
        if base_key then
            unit_bases[id] = unit_bases[id] or {}
            unit_bases[id][base_key] = true
        end
    end
end

-- pf/cf/xf per SCC (the classify probes' recipe-arity stats), from metadata:
-- variant-level product/ingredient rows of recipe+bridge primals.
local sccPF, sccCF, sccXF = {}, {}, {}
for key, pr in pairs(base.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then
        local np_all, by_p, by_c = 0, {}, {}
        for row, coef in pairs(base.subject_terms[key] or {}) do
            if mat2base[row] or g.free[row] then
                if coef > 0 then
                    np_all = np_all + 1
                    local id = g.sccid[row]
                    if id and g.sccsize[id] >= 2 then by_p[id] = (by_p[id] or 0) + 1 end
                elseif coef < 0 then
                    local id = g.sccid[row]
                    if id and g.sccsize[id] >= 2 then by_c[id] = (by_c[id] or 0) + 1 end
                end
            end
        end
        for id, n in pairs(by_p) do
            if n >= 2 then sccPF[id] = (sccPF[id] or 0) + 1 end
            if np_all > n then sccXF[id] = (sccXF[id] or 0) + 1 end
        end
        for id, n in pairs(by_c) do
            if n >= 2 then sccCF[id] = (sccCF[id] or 0) + 1 end
        end
    end
end

-- escape columns per group base (for closed_cols)
local base_escapes = {} ---@type table<string, string[]>
for key, pr in pairs(base.primals) do
    if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
        local b = pr.material_base or pr.material
        base_escapes[b] = base_escapes[b] or {}
        base_escapes[b][#base_escapes[b] + 1] = key
    end
end

-- ONE static problem, reused across every combo via closed_cols
local sprob = build()
local target_rows = {}
for key, pr in pairs(sprob.primals) do
    if pr.kind == "elastic" or pr.kind == "headroom" then
        for row in pairs(sprob.subject_terms[key] or {}) do target_rows[row] = true end
    end
end
local free_rows = {}
for row in pairs(sprob.duals) do
    if not mat2base[row] and not target_rows[row] then free_rows[row] = true end
end
add_forcerec(sprob)

local n_lp_total = 0
local TOL2 = ART_TOL
-- Ambiguous band: a loose-tolerance Phase-I leaves analytic-centre dust up to
-- ~1e-3 mapped on nearly-all-open probes, indistinguishable from a small real
-- violation. Dust shrinks with the IPM tolerance, real art does not, so an
-- infeasible read below this ceiling re-solves tight before it counts.
local DUST_SUSPECT = 1e-2
local function phase1_mapped(closed_bases, tol, limit)
    local placed = {}
    for b in pairs(groups) do placed[b] = true end
    for b in pairs(closed_bases) do placed[b] = nil end
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    add_forcerec(p)
    local st, v = harness.solve_to_completion(lp, p, { tolerance = tol, iterate_limit = limit })
    if st ~= "finished" or not v then return nil end
    local _, support = placement.phase1_support(arts, v.x, 1e-12)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped
end
local function oracle(closed_bases)
    n_lp_total = n_lp_total + 1
    local mapped = phase1_mapped(closed_bases, 1e-7, 600)
    if mapped == nil then return nil end
    if mapped <= TOL2 then return true end
    if mapped < DUST_SUSPECT then
        n_lp_total = n_lp_total + 1
        local tight = phase1_mapped(closed_bases, 1e-9, 1800)
        if tight == nil then return nil end
        return tight <= math.max(ART_TOL, mapped / 16)
    end
    return false
end
-- Self-calibrating dust control (the an2-v2 lesson): on dumps whose base
-- violation is itself dust-scale, ART_TOL bottoms out at its absolute floor
-- BELOW the analytic-centre dust an almost-all-open Phase-I leaves on
-- unrelated rows (~1e-4 total), and real-feasible combos read as infeasible.
-- One all-open probe measures the dump's own dust band.
do
    local placed = {}
    for b in pairs(groups) do placed[b] = true end
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    add_forcerec(p)
    local st, v = solve(p)
    if st == "finished" and v then
        local _, support = placement.phase1_support(arts, v.x, 1e-12)
        local dust = 0
        for _, s in ipairs(support) do
            if mat2base[s.row] then dust = dust + s.art end
        end
        TOL2 = math.max(ART_TOL, 4 * dust)
    end
end
local function static(closed_bases)
    local closed_cols = {}
    for b in pairs(closed_bases) do
        for _, key in ipairs(base_escapes[b] or {}) do closed_cols[key] = true end
    end
    local ok, res = pcall(lpneed.decide, sprob,
        { free_rows = free_rows, closed_cols = closed_cols })
    if not ok then return "undecided" end
    return res.verdict
end

local function comb(items, k, cb)
    local n = #items
    if k > n then return end
    local idxs = {}
    for i = 1, k do idxs[i] = i end
    while true do
        local pick = {}
        for i = 1, k do pick[i] = items[idxs[i]] end
        if cb(pick) then return end
        local i = k
        while i >= 1 and idxs[i] == n - k + i do i = i - 1 end
        if i < 1 then return end
        idxs[i] = idxs[i] + 1
        for j = i + 1, k do idxs[j] = idxs[j - 1] + 1 end
    end
end
local function nCk(n, k)
    local r = 1
    for i = 1, k do r = r * (n - i + 1) / i end
    return r
end

local ids = {}
for id in pairs(unit_bases) do ids[#ids + 1] = id end
table.sort(ids)
for _, id in ipairs(ids) do
    local blist = {}
    for b in pairs(unit_bases[id]) do blist[#blist + 1] = b end
    table.sort(blist)
    local nb = #blist
    if nb >= 1 then
        local t_start = os.clock()
        local nstat, nlp, nwrong = 0, 0, 0
        local status = nil
        local min_keep, feas_count, total_count, examples
        for k = 0, math.min(nb, KMAX) do
            if nCk(nb, k) > COMBO_BUDGET then
                status = ("BUDGET_combos_k%d"):format(k)
                break
            end
            local total, feasible = 0, 0
            local ex = {}
            local lp_this = 0
            comb(blist, k, function(pick)
                total = total + 1
                local keep = {}
                for _, b in ipairs(pick) do keep[b] = true end
                local closed = {}
                for _, b in ipairs(blist) do
                    if not keep[b] then closed[b] = true end
                end
                local sv = static(closed)
                local feas
                if sv == "infeasible" then
                    nstat = nstat + 1
                    feas = false
                else
                    -- undecided pays an LP; a static "feasible" is ALSO
                    -- LP-verified so every reported feasible is oracle-backed
                    -- (and a soundness cross-check for free).
                    nlp = nlp + 1
                    lp_this = lp_this + 1
                    feas = oracle(closed)
                    if feas == nil then feas = false end
                    if sv == "feasible" then
                        nstat = nstat + 1
                        nlp = nlp - 1 -- count it as a check, not a cost
                        if not feas then nwrong = nwrong + 1 end
                    end
                end
                if feas then
                    feasible = feasible + 1
                    if #ex < 3 then
                        local short = {}
                        for _, b in ipairs(pick) do
                            short[#short + 1] = b:gsub("^[^/]+/", ""):gsub("/normal$", "")
                        end
                        ex[#ex + 1] = "{" .. table.concat(short, ",") .. "}"
                    end
                end
                if nlp + lp_this > LP_BUDGET then
                    status = ("BUDGET_lp_k%d"):format(k)
                    return true
                end
            end)
            if status then break end
            if feasible > 0 then
                min_keep, feas_count, total_count, examples = k, feasible, total, ex
                break
            end
        end
        local dt = os.clock() - t_start
        if min_keep then
            io.write(("clsP seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d min_keep=%d feas=%d/%d stat=%d lp=%d wrong=%d t=%.1f ex=%s\n")
                :format(fid, id, unit_size[id], nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0,
                    min_keep, feas_count, total_count, nstat, nlp, nwrong, dt,
                    table.concat(examples, "|")))
        else
            io.write(("clsP seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d min_keep=?? %s stat=%d lp=%d wrong=%d t=%.1f\n")
                :format(fid, id, unit_size[id], nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0,
                    status or ("none_up_to_k" .. KMAX), nstat, nlp, nwrong, dt))
        end
    end
end
