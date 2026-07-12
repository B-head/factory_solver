---@diagnostic disable: undefined-global
-- Automatic 5-class typing of SCC intrinsic feasibility structure, plus the
-- budget-proof min_keep completion for the census giants. Extends
-- probe_scc_classify_pruned.lua (static pruning via lpneed_static on ONE
-- reused build, dust-safe Phase-I oracle) with:
--   * min_keep is EXACT as soon as the first feasible combo of a level is
--     found, even if the level scan later hits a budget (the census v1
--     BUDGET lines conflated "count incomplete" with "min_keep unknown");
--     members scan in descending base-solve flow so a feasible combo lands
--     early;
--   * the FULL feasible-set list F at k* is stored, and level k*+1 is
--     scanned with the upward-monotonicity skip (keep-set feasibility is
--     monotone: any superset of a feasible set is feasible, no test needed)
--     so only candidates containing NO known basis pay anything;
--   * classes, tested in this order (matroid-session taxonomy,
--     project_scc_matroid_classes):
--       V      minimal-new: a feasible (k*+1)-set containing no feasible
--              k*-subset = minimal feasible sets of mixed cardinality = the
--              feasible-set system is NOT a matroid basis system
--       II     |F| = 1 (unique basis)
--       III    |F| = C(|S|, k*) on S = union(F) (uniform matroid on subset)
--       I      partition matroid: the never-co-occur graph's components
--              partition S into exactly k* groups with prod|G_i| = |F| and
--              every basis picking one member per group
--       IV/oth otherwise (k*=2 reports the forbidden-edge count)
--   luajit tests/research/probe_scc_class_auto.lua <dump> [kmax=6]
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
local COMBO_BUDGET = 100000
local LP_BUDGET = 3000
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
    return cp.create_problem("clsA", anchor, prob.normalized_lines, nil, {
        reachability_gating = false, deficit_seeding = false,
        catalyst_closure = false, surplus_sink_gating = false,
        recipe_epsilon = 2 ^ -10,
        hatch_exclude = opts.hatch, sink_exclude = opts.sink,
    })
end

local base = build()
add_forcerec(base)
cp.shape_l2(base, 2 ^ 11, 2 ^ -8)
local st0, v0 = harness.solve_to_completion(lp, base, { tolerance = 1e-7, iterate_limit = 1200 })
if st0 ~= "finished" or not v0 then
    io.write(("clsAS seed=%s st=base_%s\n"):format(fid, tostring(st0)))
    return
end
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)

local g = placement.material_graph(base, prob.normalized_lines, mat2base)
local unit_bases, unit_size = {}, {}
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
local base_escapes = {}
for key, pr in pairs(base.primals) do
    if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
        local b = pr.material_base or pr.material
        base_escapes[b] = base_escapes[b] or {}
        base_escapes[b][#base_escapes[b] + 1] = key
    end
end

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

local TOL2 = ART_TOL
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
    local mapped = phase1_mapped(closed_bases, 1e-7, 600)
    if mapped == nil then return nil end
    if mapped <= TOL2 then return true end
    if mapped < DUST_SUSPECT then
        local tight = phase1_mapped(closed_bases, 1e-9, 1800)
        if tight == nil then return nil end
        return tight <= math.max(ART_TOL, mapped / 16)
    end
    return false
end
do
    local placed = {}
    for b in pairs(groups) do placed[b] = true end
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    add_forcerec(p)
    local st, v = harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = 600 })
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
    if k == 0 then cb({}) return end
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

-- ---- classification helpers ----
local function union_of(F)
    local S, list = {}, {}
    for _, B in ipairs(F) do
        for _, b in ipairs(B) do
            if not S[b] then
                S[b] = true
                list[#list + 1] = b
            end
        end
    end
    table.sort(list)
    return S, list
end
local function classify(F, kstar, minimal_new, v_status)
    if minimal_new == nil then
        -- k*+1 scan did not complete: V undecidable
        return "partial_" .. (v_status or "k1")
    end
    if minimal_new > 0 then return ("V(%d)"):format(minimal_new) end
    if #F == 1 then return "II" end
    local Sset, Slist = union_of(F)
    local m = #Slist
    if #F == nCk(m, kstar) then return ("III(%d)"):format(m) end
    -- never-co-occur graph on S -> components
    local co = {}
    for _, B in ipairs(F) do
        for i = 1, #B do
            for j = i + 1, #B do
                co[B[i] .. "|" .. B[j]] = true
                co[B[j] .. "|" .. B[i]] = true
            end
        end
    end
    local compof = {}
    local ncomp = 0
    for _, a in ipairs(Slist) do
        if not compof[a] then
            ncomp = ncomp + 1
            local stack = { a }
            compof[a] = ncomp
            while #stack > 0 do
                local x = stack[#stack]
                stack[#stack] = nil
                for _, y in ipairs(Slist) do
                    if not compof[y] and x ~= y and not co[x .. "|" .. y] then
                        compof[y] = ncomp
                        stack[#stack + 1] = y
                    end
                end
            end
        end
    end
    if ncomp == kstar then
        local sizes = {}
        for _, a in ipairs(Slist) do
            sizes[compof[a]] = (sizes[compof[a]] or 0) + 1
        end
        local prod = 1
        for i = 1, ncomp do prod = prod * (sizes[i] or 0) end
        local one_per = true
        for _, B in ipairs(F) do
            local seen = {}
            for _, b in ipairs(B) do
                local c = compof[b]
                if seen[c] then one_per = false break end
                seen[c] = true
            end
            if not one_per then break end
        end
        if prod == #F and one_per then
            local parts = {}
            for i = 1, ncomp do parts[#parts + 1] = sizes[i] end
            table.sort(parts)
            return "I(" .. table.concat(parts, "x") .. ")"
        end
    end
    if kstar == 2 then
        return ("IV_edges(%d)"):format(nCk(m, 2) - #F)
    end
    return "other"
end

-- ---- per-SCC drive ----
local ids = {}
for id in pairs(unit_bases) do ids[#ids + 1] = id end
table.sort(ids)
for _, id in ipairs(ids) do
    local blist = {}
    for b in pairs(unit_bases[id]) do blist[#blist + 1] = b end
    -- scan order: descending base flow (feasible combos land early), key
    -- ascending tie-break for determinism
    table.sort(blist, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa > pb end
        return a < b
    end)
    local nb = #blist
    local t_start = os.clock()
    local nstat, nlp = 0, 0
    local function scan_level(k, on_feasible, skip_test)
        -- returns feas_list, total, status(nil = complete)
        if nCk(nb, k) > COMBO_BUDGET then return nil, 0, "combos" end
        local feas_list, total = {}, 0
        local status = nil
        comb(blist, k, function(pick)
            total = total + 1
            if skip_test and skip_test(pick) then return end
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
                nlp = nlp + 1
                feas = oracle(closed)
                if feas == nil then feas = false end
                if sv == "feasible" then
                    nstat = nstat + 1
                    nlp = nlp - 1
                end
            end
            if feas then
                feas_list[#feas_list + 1] = pick
                if on_feasible then on_feasible(pick) end
            end
            if nlp > LP_BUDGET then
                status = "lp"
                return true
            end
        end)
        return feas_list, total, status
    end

    local min_keep, F, level_total, level_status
    local reported = false
    for k = 0, math.min(nb, KMAX) do
        local feas_list, total, status = scan_level(k)
        if feas_list and #feas_list > 0 then
            min_keep, F, level_total, level_status = k, feas_list, total, status
            break
        end
        if status or feas_list == nil then
            -- level truncated with nothing feasible yet: min_keep >= k is
            -- all we know -- report the lower bound and stop
            io.write(("clsA seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d min_keep=>=%d BUDGET_%s stat=%d lp=%d t=%.1f\n")
                :format(fid, id, unit_size[id], nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0,
                    k, status or "combos", nstat, nlp, os.clock() - t_start))
            reported = true
            break
        end
    end
    if min_keep == nil then
        if not reported then
            io.write(("clsA seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d min_keep=?? none_up_to_k%d stat=%d lp=%d t=%.1f\n")
                :format(fid, id, unit_size[id], nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0,
                    KMAX, nstat, nlp, os.clock() - t_start))
        end
        goto continue
    end

    do
        local kstar = min_keep
        local class = ""
        local minimal_new, v_status = 0, nil
        if kstar >= 2 and not level_status then
            -- level k*+1 with the upward-monotonicity skip: supersets of a
            -- known basis are feasible for free, only basis-free candidates
            -- get tested; every feasible candidate is a minimal-new set.
            local function contains_basis(pick)
                local inpick = {}
                for _, b in ipairs(pick) do inpick[b] = true end
                for _, B in ipairs(F) do
                    local all = true
                    for _, b in ipairs(B) do
                        if not inpick[b] then all = false break end
                    end
                    if all then return true end
                end
                return false
            end
            if kstar + 1 <= nb then
                local news, _, status = scan_level(kstar + 1, nil, contains_basis)
                if news == nil or status then
                    minimal_new, v_status = nil, status or "combos"
                else
                    minimal_new = #news
                end
            end
            class = classify(F, kstar, minimal_new, v_status)
        elseif kstar >= 2 then
            class = "partial_kstar"
        else
            class = "mk" .. kstar
        end
        local ex = {}
        for i = 1, math.min(3, #F) do
            local short = {}
            for _, b in ipairs(F[i]) do
                short[#short + 1] = b:gsub("^[^/]+/", ""):gsub("/normal$", "")
            end
            table.sort(short)
            ex[#ex + 1] = "{" .. table.concat(short, ",") .. "}"
        end
        io.write(("clsA seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d min_keep=%d feas=%d/%d%s class=%s stat=%d lp=%d t=%.1f ex=%s\n")
            :format(fid, id, unit_size[id], nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0,
                min_keep, #F, level_total, level_status and "(partial)" or "",
                class, nstat, nlp, os.clock() - t_start, table.concat(ex, "|")))
    end
    ::continue::
end
