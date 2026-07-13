---@diagnostic disable: undefined-global
-- Partition-matroid predictors for the SCC minimal-element family -- the
-- "can we know the block structure without enumerating C(nb,k*)" prototypes
-- (selection-rule groundwork: a Class I family decomposes the import-vs-
-- fabricate choice into independent per-block picks).
--
--   P1  null(A^T) of the SCC-local base-material x recipe matrix, LP-free:
--       every left null vector is a conservation law; its support marks
--       linearly-identified bases (Class I-a blocks). Known to MISS
--       cone-born identifications (Class I-b) -- measured here.
--   P2  witness + exchange: find ONE minimal element W (ascending scan,
--       static-pruned), then for each w in W and outside base b test
--       (W - w) + b. cand(w) = {w} + accepted b's.
--         * cand sets overlap            -> not a partition (uniform/other)
--         * disjoint -> partition hypothesis, blocks = cand(w), spot-checked
--           with up to 8 double swaps (correlated-swap families fail here)
--         * V-check: level k*+1 scanned with the predicted-family skip;
--           any feasible candidate = prediction broken (V minimal-new or a
--           missed k* element) -- the seed_105-h24 lesson made mechanical.
--       Cost: k*(nb-k*) + 8 + (budgeted k*+1 scan), vs C(nb,k*) for full
--       enumeration.
-- Output:
--   ppred seed= scc_id= size= nb= mk= p1=<b1+b2|b3+b4|-> p2=<I(2x2)|overlap|
--         dblfail|mk0|mk1(n)|budget_*> pfeas=<prod|-> vchk=<ok|broken(n)|
--         budget|-> qs= ql= t=
--   luajit tests/research/probe_partition_pred.lua <dump> [nb_cap=24]
io.stdout:setvbuf('no')
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"
local lpneed = require "tests/research/lpneed_static"

local PATH = assert(arg[1])
local NB_CAP = tonumber(arg[2]) or 24
local KMAX = 6
local COMBO_BUDGET = 40000
local LP_BUDGET = 600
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
    return cp.create_problem("ppred", anchor, prob.normalized_lines, nil, {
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
    io.write(("ppredS seed=%s st=base_%s\n"):format(fid, tostring(st0)))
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
        local bk = mat2base[row]
        if bk then
            unit_bases[id] = unit_bases[id] or {}
            unit_bases[id][bk] = true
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

-- dust-safe oracle (probe_scc_classify_pruned semantics)
local TOL2 = ART_TOL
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
    if mapped < 1e-2 then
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
local function short(b)
    return b:gsub("^[^/]+/", ""):gsub("/normal$", "")
end

-- ---------------- P1: left null space, LP-free ----------------
-- SCC-local matrix at group grain: rows = base materials, columns = recipe/
-- bridge primals with any nonzero net coefficient on those bases (variant
-- rows summed into their base). Left null vectors via L-tracking Gauss.
local function p1_blocks(blist)
    local bidx = {}
    for i, b in ipairs(blist) do bidx[b] = i end
    local n = #blist
    local cols, colidx = {}, {}
    local A = {}
    for i = 1, n do A[i] = {} end
    for key, pr in pairs(sprob.primals) do
        if pr.kind == "recipe" or pr.kind == "bridge" then
            for row, coef in pairs(sprob.subject_terms[key] or {}) do
                local b = mat2base[row]
                local i = b and bidx[b]
                if i then
                    local j = colidx[key]
                    if not j then
                        cols[#cols + 1] = key
                        j = #cols
                        colidx[key] = j
                    end
                    A[i][j] = (A[i][j] or 0) + coef
                end
            end
        end
    end
    local m = #cols
    for i = 1, n do
        for j = 1, m do A[i][j] = A[i][j] or 0 end
    end
    -- L-tracking Gauss on rows
    local L = {}
    for i = 1, n do
        L[i] = {}
        for k = 1, n do L[i][k] = (i == k) and 1 or 0 end
    end
    local TOL = 1e-9
    local row_ptr = 1
    for j = 1, m do
        if row_ptr > n then break end
        local pr, pv = nil, TOL
        for i = row_ptr, n do
            if math.abs(A[i][j]) > pv then pv, pr = math.abs(A[i][j]), i end
        end
        if pr then
            A[pr], A[row_ptr] = A[row_ptr], A[pr]
            L[pr], L[row_ptr] = L[row_ptr], L[pr]
            local piv = A[row_ptr][j]
            for i = 1, n do
                if i ~= row_ptr and math.abs(A[i][j]) > TOL then
                    local f = A[i][j] / piv
                    for k = j, m do A[i][k] = A[i][k] - f * A[row_ptr][k] end
                    for k = 1, n do L[i][k] = L[i][k] - f * L[row_ptr][k] end
                end
            end
            row_ptr = row_ptr + 1
        end
    end
    -- zero rows -> null vectors; union supports (|y| > 5% of max)
    local uf = {}
    local function find(x)
        while uf[x] and uf[x] ~= x do uf[x] = uf[uf[x]] or uf[x]; x = uf[x] end
        return x
    end
    local nnull = 0
    for i = row_ptr, n do
        local allz = true
        for j = 1, m do
            if math.abs(A[i][j]) > TOL then allz = false break end
        end
        if allz then
            nnull = nnull + 1
            local mx = 0
            for k = 1, n do mx = math.max(mx, math.abs(L[i][k])) end
            local sup = {}
            for k = 1, n do
                if math.abs(L[i][k]) > 0.05 * mx then sup[#sup + 1] = k end
            end
            for x = 2, #sup do
                local ra, rb = find(sup[1]), find(sup[x])
                if ra ~= rb then uf[ra] = rb end
            end
            for _, x in ipairs(sup) do uf[x] = uf[x] or x end
        end
    end
    local comps = {}
    for i = 1, n do
        if uf[i] then
            local r = find(i)
            comps[r] = comps[r] or {}
            comps[r][#comps[r] + 1] = blist[i]
        end
    end
    local out = {}
    for _, members in pairs(comps) do
        if #members >= 2 then
            local names = {}
            for _, b in ipairs(members) do names[#names + 1] = short(b) end
            table.sort(names)
            out[#out + 1] = table.concat(names, "+")
        end
    end
    table.sort(out)
    return (#out > 0) and table.concat(out, "|") or "-", nnull
end

-- ---------------- per-SCC drive ----------------
local ids = {}
for id in pairs(unit_bases) do ids[#ids + 1] = id end
table.sort(ids)
for _, id in ipairs(ids) do
    local blist = {}
    for b in pairs(unit_bases[id]) do blist[#blist + 1] = b end
    table.sort(blist, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa > pb end
        return a < b
    end)
    local nb = #blist
    if nb < 2 or nb > NB_CAP then goto continue end
    do
        local t_start = os.clock()
        local qs, ql = 0, 0
        local function query(keep_set)
            local closed = {}
            local inkeep = {}
            for _, b in ipairs(keep_set) do inkeep[b] = true end
            for _, b in ipairs(blist) do
                if not inkeep[b] then closed[b] = true end
            end
            local sv = static(closed)
            if sv == "infeasible" then
                qs = qs + 1
                return false
            end
            ql = ql + 1
            local f = oracle(closed)
            if sv == "feasible" then
                qs = qs + 1
                ql = ql - 1
            end
            return f == true
        end

        local p1, nnull = p1_blocks(blist)

        -- min_keep scan, first-feasible stop
        local W, kstar
        local lp_hit = false
        for k = 0, math.min(nb, KMAX) do
            if nCk(nb, k) > COMBO_BUDGET then break end
            comb(blist, k, function(pick)
                if query(pick) then
                    W, kstar = pick, k
                    return true
                end
                if ql > LP_BUDGET then
                    lp_hit = true
                    return true
                end
            end)
            if W or lp_hit then break end
        end
        local p2, pfeas, vchk = "-", "-", "-"
        if not W then
            p2 = lp_hit and "budget_scan" or "mk_none"
        elseif kstar == 0 then
            p2 = "mk0"
        elseif kstar == 1 then
            -- family = feasible singletons; the choice is a flat pick-one
            local nfe = 0
            for _, b in ipairs(blist) do
                if query({ b }) then nfe = nfe + 1 end
            end
            p2 = ("mk1(%d)"):format(nfe)
        else
            -- exchange discovery
            local inW = {}
            for _, w in ipairs(W) do inW[w] = true end
            local cand = {} ---@type table<string, string[]>
            local owner = {} ---@type table<string, string|false> outside base -> unique w (false = overlap)
            for _, w in ipairs(W) do cand[w] = { w } end
            for _, b in ipairs(blist) do
                if not inW[b] then
                    for _, w in ipairs(W) do
                        local t = {}
                        for _, x in ipairs(W) do
                            if x ~= w then t[#t + 1] = x end
                        end
                        t[#t + 1] = b
                        if query(t) then
                            cand[w][#cand[w] + 1] = b
                            owner[b] = (owner[b] == nil) and w or false
                        end
                        if ql > LP_BUDGET then break end
                    end
                end
                if ql > LP_BUDGET then break end
            end
            if ql > LP_BUDGET then
                p2 = "budget_swap"
            else
                local overlap = false
                for b, o in pairs(owner) do
                    if o == false then overlap = true break end
                end
                if overlap then
                    p2 = "overlap"
                else
                    -- partition hypothesis; double-swap spot checks
                    local sizes = {}
                    local prod = 1
                    for _, w in ipairs(W) do
                        sizes[#sizes + 1] = #cand[w]
                        prod = prod * #cand[w]
                    end
                    table.sort(sizes)
                    local ok2 = true
                    local checked = 0
                    for i = 1, #W do
                        for j = i + 1, #W do
                            if checked >= 8 or not ok2 then break end
                            local wi, wj = W[i], W[j]
                            local bi = cand[wi][2]
                            local bj = cand[wj][2]
                            if bi and bj then
                                local t = { bi, bj }
                                for _, x in ipairs(W) do
                                    if x ~= wi and x ~= wj then t[#t + 1] = x end
                                end
                                checked = checked + 1
                                if not query(t) then ok2 = false end
                            end
                        end
                        if checked >= 8 or not ok2 then break end
                    end
                    if not ok2 then
                        p2 = "dblfail"
                    else
                        p2 = "I(" .. table.concat(sizes, "x") .. ")"
                        pfeas = tostring(prod)
                        -- V-check: k*+1 with predicted-family skip
                        if kstar + 1 <= nb and nCk(nb, kstar + 1) <= COMBO_BUDGET then
                            local broken = 0
                            local vbudget = false
                            comb(blist, kstar + 1, function(pick)
                                -- contains a predicted element? (one per block)
                                local seen, extra = {}, false
                                local inpick = {}
                                for _, b in ipairs(pick) do inpick[b] = true end
                                -- pick contains predicted element iff it hits
                                -- >= 1 member of every block (then choosing one
                                -- per block from pick works only if it covers
                                -- all blocks)
                                local covers = true
                                for _, w in ipairs(W) do
                                    local hit = false
                                    for _, b in ipairs(cand[w]) do
                                        if inpick[b] then hit = true break end
                                    end
                                    if not hit then covers = false break end
                                end
                                if covers then return end -- superset of a predicted element
                                if query(pick) then broken = broken + 1 end
                                if ql > LP_BUDGET then
                                    vbudget = true
                                    return true
                                end
                            end)
                            vchk = vbudget and "budget"
                                or (broken > 0 and ("broken(%d)"):format(broken) or "ok")
                        else
                            vchk = "skip"
                        end
                    end
                end
            end
        end
        io.write(("ppred seed=%s scc_id=%d size=%d nb=%d mk=%s p1=%s nnull=%d p2=%s pfeas=%s vchk=%s qs=%d ql=%d t=%.1f\n")
            :format(fid, id, unit_size[id], nb, tostring(kstar or "?"), p1, nnull,
                p2, pfeas, vchk, qs, ql, os.clock() - t_start))
    end
    ::continue::
end
