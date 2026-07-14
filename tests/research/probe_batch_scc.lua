---@diagnostic disable: undefined-global
-- Census/P2-guided batch placement.
--
-- Where probe_batch_static.lua uses the static tier-1/2 decision to skip LP
-- solves inside the LP-driven batch loop, this probe brings in the OTHER
-- static-analysis line: the SCC intrinsic-feasibility census + P2 partition
-- predictor (scc_census.lua). For every size>=2 SCC it precomputes
--   * min_keep -- how many elastics that SCC intrinsically needs, and
--   * a witness -- one concrete minimal element (one per block for Class I),
-- then SEEDS the placement with those witnesses instead of discovering the
-- SCC part through the opening loop. Non-SCC necessity (junction coproducts,
-- rigid forks, singletons) is not covered by the census, so the seed is
-- confirmed by one whole-problem oracle and, if short, topped up by the
-- lpneed-accelerated loop; then pruned.
--
-- Two things are measured against the LP-driven batch (the shipped reference):
--   (A) FIDELITY -- does the batch-discovered irreducible set place exactly
--       min_keep groups per SCC, and is that choice a transversal of the P2
--       blocks? (i.e. can the census legitimately drive the opening choice.)
--   (B) COST -- total LP solves of the census-seeded pipeline (census cost
--       INCLUDED) vs the LP-driven batch, and whether the two final sets
--       agree.
--   luajit tests/research/probe_batch_scc.lua <dump> [verbose]
io.stdout:setvbuf('no')
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"
local lpneed = require "tests/research/lpneed_static"
local census = require "tests/research/scc_census"

local PATH = assert(arg[1])
local VERBOSE = arg[2] == "verbose"
local NB_CAP = 24
local MAX_OPEN = 24
local fid = PATH:match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

local anchor = {}
for _, c in ipairs(prob.constraints) do
    anchor[#anchor + 1] = { type = c.type, name = c.name, quality = c.quality,
        limit_type = "lower", limit_amount_per_second = 0 }
end
local function add_forcerec(p)
    local recs = {}
    for k, pr in pairs(p.primals) do if pr.kind == "recipe" then recs[#recs + 1] = k end end
    table.sort(recs)
    for _, k in ipairs(recs) do
        p:add_lower_limit_constraint("forcerec/" .. k, 1)
        p:add_subject_term(k, "forcerec/" .. k, 1)
    end
end
local function build(opts)
    opts = opts or {}
    return cp.create_problem("bscc", anchor, prob.normalized_lines, nil, {
        reachability_gating = false, deficit_seeding = false,
        catalyst_closure = false, surplus_sink_gating = false,
        recipe_epsilon = 2 ^ -10, hatch_exclude = opts.hatch, sink_exclude = opts.sink,
    })
end
local function solve(p, limit)
    return harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = limit or 600 })
end

local base = build()
add_forcerec(base)
cp.shape_l2(base, 2 ^ 11, 2 ^ -8)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("bscS seed=%s st=base_%s\n"):format(fid, tostring(st0))); return
end
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local ngrp = 0
for _ in pairs(groups) do ngrp = ngrp + 1 end
if ngrp == 0 or (S0.imp + S0.dmp) <= 1e-9 then
    io.write(("bscS seed=%s st=novio n_grp=%d\n"):format(fid, ngrp)); return
end
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)

-- SCCs (size>=2) at group grain, and each base's escape keys.
local mg = placement.material_graph(base, prob.normalized_lines, mat2base)
local unit_bases, unit_size = {}, {}
for _, row in ipairs(mg.sorted_nodes) do
    local id = mg.sccid[row]
    if id and mg.sccsize[id] >= 2 then
        unit_size[id] = mg.sccsize[id]
        local bk = mat2base[row]
        if bk then unit_bases[id] = unit_bases[id] or {}; unit_bases[id][bk] = true end
    end
end
local base_escapes = {}
for key, pr in pairs(base.primals) do
    if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
        local b = pr.material_base or pr.material
        base_escapes[b] = base_escapes[b] or {}
        base_escapes[b][#base_escapes[b] + 1] = key
    end
end

-- reused static build for the SCC-local decision (lpneed with closed_cols).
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

local n_lp = 0

-- ---- whole-problem queries (batch context: every non-placed group closed) ---
local function oracle_whole(placed)
    n_lp = n_lp + 1
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    add_forcerec(p)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil, nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do if mat2base[s.row] then mapped = mapped + s.art end end
    return mapped, support
end
local function static_whole(placed)
    local closed_cols = {}
    for b in pairs(groups) do
        if not placed[b] then
            for _, key in ipairs(base_escapes[b] or {}) do closed_cols[key] = true end
        end
    end
    local ok, res = pcall(lpneed.decide, sprob, { free_rows = free_rows, closed_cols = closed_cols })
    if not ok then return { verdict = "undecided" } end
    return res
end

-- ---- SCC-local queries (solo-ish: only the SCC's closed bases are shut) -----
local function static_scc(closed_bases)
    local closed_cols = {}
    for b in pairs(closed_bases) do
        for _, key in ipairs(base_escapes[b] or {}) do closed_cols[key] = true end
    end
    local ok, res = pcall(lpneed.decide, sprob, { free_rows = free_rows, closed_cols = closed_cols })
    if not ok then return "undecided" end
    return res.verdict
end
local function phase1_mapped_scc(closed_bases, tol, limit)
    n_lp = n_lp + 1
    local placed = {}
    for b in pairs(groups) do placed[b] = true end
    for b in pairs(closed_bases) do placed[b] = nil end
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    add_forcerec(p)
    local st, v = solve(p, limit)
    if st ~= "finished" or not v then return nil end
    local _, support = placement.phase1_support(arts, v.x, 1e-12)
    local mapped = 0
    for _, s in ipairs(support) do if mat2base[s.row] then mapped = mapped + s.art end end
    return mapped
end
-- dust-safe TOL2 calibration (probe_partition_pred semantics)
local TOL2 = ART_TOL
do
    local dust = phase1_mapped_scc({}, 1e-7, 600)
    if dust then TOL2 = math.max(ART_TOL, 4 * dust) end
end
local function oracle_scc(closed_bases)
    local mapped = phase1_mapped_scc(closed_bases, 1e-7, 600)
    if mapped == nil then return nil end
    if mapped <= TOL2 then return true end
    if mapped < 1e-2 then
        local tight = phase1_mapped_scc(closed_bases, 1e-9, 1800)
        if tight == nil then return nil end
        return tight <= math.max(ART_TOL, mapped / 16)
    end
    return false
end

-- ======== census every size>=2 SCC ========
local ids = {}
for id in pairs(unit_bases) do ids[#ids + 1] = id end
table.sort(ids)
local scc_info = {} -- id -> census result + blist
local census_lp0 = n_lp
local n_scc, n_partition, n_budget, n_mkpos = 0, 0, 0, 0
for _, id in ipairs(ids) do
    local blist = {}
    for b in pairs(unit_bases[id]) do blist[#blist + 1] = b end
    table.sort(blist, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa > pb end
        return a < b
    end)
    if #blist >= 2 and #blist <= NB_CAP then
        n_scc = n_scc + 1
        local r = census.census_scc(blist, {
            static = static_scc, oracle = oracle_scc,
            kmax = 6, combo_budget = 40000, lp_budget = 600,
        })
        r.blist = blist
        scc_info[id] = r
        if r.class:match("^I%(") then n_partition = n_partition + 1 end
        if r.class:match("budget") then n_budget = n_budget + 1 end
        if r.min_keep and r.min_keep >= 1 then n_mkpos = n_mkpos + 1 end
    end
end
local census_lp = n_lp - census_lp0

-- ======== reference: LP-driven batch (shipped semantics) ========
local function prune_order(placed)
    local order = {}
    for b in pairs(placed) do order[#order + 1] = b end
    table.sort(order, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    return order
end
local function lpneed_batch(seed)
    local placed = {}
    if seed then for b in pairs(seed) do placed[b] = true end end
    local lp0 = n_lp
    local feasible = false
    for _ = 1, MAX_OPEN do
        local res = static_whole(placed)
        if res.verdict == "feasible" then feasible = true; break end
        local mapped, support = oracle_whole(placed)
        if mapped == nil then break end
        if mapped <= ART_TOL then feasible = true; break end
        local opened
        for _, s in ipairs(support) do
            local b = mat2base[s.row]
            if b and not placed[b] then placed[b] = true; opened = b; break end
        end
        if not opened then break end
    end
    if feasible then
        for _, b in ipairs(prune_order(placed)) do
            placed[b] = nil
            local res = static_whole(placed)
            if res.verdict == "infeasible" then placed[b] = true
            elseif res.verdict == "feasible" then -- drop
            else
                local mapped = oracle_whole(placed)
                if not (mapped and mapped <= ART_TOL) then placed[b] = true end
            end
        end
    end
    return placed, feasible, n_lp - lp0
end

local ref_set, ref_feas, ref_lp = lpneed_batch(nil)

-- ======== (A) fidelity: does ref_set match the census structure per SCC? ====
local fid_match, fid_more, fid_less, fid_transversal, fid_checked = 0, 0, 0, 0, 0
for _, id in ipairs(ids) do
    local r = scc_info[id]
    if r and r.min_keep and not r.class:match("budget") then
        fid_checked = fid_checked + 1
        local placed_here = {}
        for _, b in ipairs(r.blist) do if ref_set[b] then placed_here[#placed_here + 1] = b end end
        if #placed_here == r.min_keep then
            fid_match = fid_match + 1
        elseif #placed_here > r.min_keep then
            fid_more = fid_more + 1
        else
            fid_less = fid_less + 1
        end
        -- transversal: is the placed subset a valid one-per-block pick (Class I)?
        if r.blocks and r.class:match("^I%(") then
            local ok = (#placed_here == #r.blocks)
            if ok then
                for _, blk in ipairs(r.blocks) do
                    local hit = 0
                    for _, b in ipairs(blk) do if ref_set[b] then hit = hit + 1 end end
                    if hit ~= 1 then ok = false; break end
                end
            end
            if ok then fid_transversal = fid_transversal + 1 end
        end
    end
end

-- ======== (B) census-seeded pipeline ========
local seed = {}
for _, id in ipairs(ids) do
    local r = scc_info[id]
    if r and r.witness and r.min_keep and r.min_keep >= 1 then
        for _, b in ipairs(r.witness) do seed[b] = true end
    end
end
local n_seed = 0
for _ in pairs(seed) do n_seed = n_seed + 1 end
local seed_lp0 = n_lp
local scc_set, scc_feas = lpneed_batch(seed) -- confirm+topup+prune, starting from seed
local seed_lp = n_lp - seed_lp0
local scc_total_lp = census_lp + seed_lp

-- confirm scc_set feasibility (not charged to the pipeline)
local scc_conf = "-"
if scc_feas then
    local placed = scc_set
    local mapped = oracle_whole(placed)
    scc_conf = (mapped ~= nil and mapped <= ART_TOL) and "ok" or ("BAD:" .. tostring(mapped))
end

local function size(s) local n = 0; for _ in pairs(s) do n = n + 1 end; return n end
local function same(a, b)
    if size(a) ~= size(b) then return false end
    for k in pairs(a) do if not b[k] then return false end end
    return true
end

io.write(("bsc seed=%s ngrp=%d nscc=%d part=%d mkpos=%d budget=%d census_lp=%d "
    .. "ref_lp=%d ref_n=%d seed_n=%d scc_lp=%d(cen%d+seed%d) scc_n=%d match=%s conf=%s "
    .. "fid_chk=%d fid_ok=%d fid_more=%d fid_less=%d fid_trans=%d feas=%s/%s\n")
    :format(fid, ngrp, n_scc, n_partition, n_mkpos, n_budget, census_lp,
        ref_lp, size(ref_set), n_seed, scc_total_lp, census_lp, seed_lp, size(scc_set),
        same(scc_set, ref_set) and "1" or "0", scc_conf,
        fid_checked, fid_match, fid_more, fid_less, fid_transversal,
        ref_feas and "ok" or "stuck", scc_feas and "ok" or "stuck"))

if VERBOSE then
    for _, id in ipairs(ids) do
        local r = scc_info[id]
        if r then
            local bl = {}
            for _, b in ipairs(r.blist) do bl[#bl + 1] = (b:gsub("^[^/]+/", ""):gsub("/normal$", "")) end
            io.write(("  scc%d nb=%d mk=%s class=%s blist=%s\n")
                :format(id, r.nb, tostring(r.min_keep), r.class, table.concat(bl, ",")))
        end
    end
end
