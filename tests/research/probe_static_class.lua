---@diagnostic disable: undefined-global
-- Static class predictor prototype.
-- Detects for each nontrivial SCC:
--   * Class I 1:1 identification: recipes with exactly 1 non-free ingredient + 1
--     non-free product (both in SCC) contribute an identification edge. Groups =
--     connected components of the identification graph over SCC materials.
--   * Class V central-forcerec: an SCC material X such that some recipe produces
--     only X (no ingredients) — i.e., X has an external "forcerec ≥ 1" supplier.
--     Additionally X appears in ≥2 "fill" recipes (fluid + X → item) and ≥2
--     "empty" recipes (item → fluid + X). Presence flags Class V candidate.
--
-- Output per SCC: bases, id-groups, class prediction (I / V / mixed / unknown),
-- predicted min_keep (heuristic), predicted feasible@k*.
--   luajit probe_static_class.lua <dump>
io.stdout:setvbuf('no')
require "tests/headless_env"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local PATH = arg[1]
local fid = (PATH or "?"):match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

local function norm_mat(m)
    m = m:gsub("@%[.-%]$", "")
    local t, rest = m:match("^([^/]+)/(.+)$")
    if t == "item" then rest = rest:gsub("/[^/]+$", "") end
    return (t or "?") .. "/" .. (rest or m)
end
local anchor = {}
for _, c in ipairs(prob.constraints) do
    anchor[#anchor + 1] = { type = c.type, name = c.name, quality = c.quality,
        limit_type = "lower", limit_amount_per_second = 0 }
end
local p = cp.create_problem("l2", anchor, prob.normalized_lines, nil,
    { reachability_gating = false, deficit_seeding = false, catalyst_closure = false,
        surplus_sink_gating = false, recipe_epsilon = 2 ^ -10 })

local free = {}
for _, pr in pairs(p.primals) do
    if (pr.kind == "initial_source" or pr.kind == "final_sink") and pr.material then
        free[pr.material] = true
    end
end

-- Recipes: gather ingredients + products (non-free only for structure)
local recipes = {}
for key, pr in pairs(p.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then
        local ps, is = {}, {}
        for cname, coef in pairs(p.subject_terms[key] or {}) do
            if cname:sub(1, 1) ~= "|" and not cname:find("^forcerec/") then
                if coef > 0 then ps[#ps + 1] = cname
                elseif coef < 0 then is[#is + 1] = cname end
            end
        end
        recipes[key] = { key = key, kind = pr.kind, prods = ps, ings = is }
    end
end

-- Non-free ingredient + non-free product counts per recipe
local function nonfree(list)
    local out = {}
    for _, m in ipairs(list) do if not free[m] then out[#out + 1] = m end end
    return out
end

-- Build adj (ingredient→product) over non-free materials
local adj = {}
for _, r in pairs(recipes) do
    for _, a in ipairs(r.ings) do
        if not free[a] then
            adj[a] = adj[a] or {}
            for _, b in ipairs(r.prods) do if not free[b] then adj[a][b] = true end end
        end
    end
end
local nodes = {}
for m in pairs(adj) do nodes[m] = true; for w in pairs(adj[m]) do nodes[w] = true end end

-- Tarjan
local idx, low, stk, instk, order, sccid, sccsize = {}, {}, {}, {}, 0, {}, {}
local nscc_all = 0
for s in pairs(nodes) do
    if not free[s] and not idx[s] then
        local work = { { s, false } }
        while #work > 0 do
            local top = work[#work]
            local v, started = top[1], top[2]
            if not started then
                order = order + 1; idx[v] = order; low[v] = order
                stk[#stk + 1] = v; instk[v] = true; top[2] = true
            end
            local pushed = false
            if adj[v] then
                for w in pairs(adj[v]) do
                    if not idx[w] then work[#work + 1] = { w, false }; pushed = true; break
                    elseif instk[w] and idx[w] < low[v] then low[v] = idx[w] end
                end
            end
            if not pushed then
                if adj[v] then
                    for w in pairs(adj[v]) do
                        if instk[w] and low[w] < low[v] then low[v] = low[w] end
                    end
                end
                if low[v] == idx[v] then
                    nscc_all = nscc_all + 1
                    while true do
                        local u = stk[#stk]; stk[#stk] = nil; instk[u] = false
                        sccid[u] = nscc_all
                        sccsize[nscc_all] = (sccsize[nscc_all] or 0) + 1
                        if u == v then break end
                    end
                end
                work[#work] = nil
            end
        end
    end
end

-- Group SCC members by base (variant fold for group detection)
local scc_members = {}
for m, id in pairs(sccid) do
    if sccsize[id] >= 2 then
        scc_members[id] = scc_members[id] or {}
        scc_members[id][#scc_members[id] + 1] = m
    end
end

-- Detect 1:1 identification edges (over base materials)
local function scc_of_base(b, id)
    for m in pairs(sccid) do
        if sccid[m] == id and norm_mat(m) == b then return true end
    end
    return false
end

-- Detect central-forcerec materials.
-- Two-stage detection:
--   (a) source_supplied[m] = # recipes producing m with 0 non-free ingredients
--   (b) consumer_count[m] = # recipes where m is a non-free ingredient
-- Class V central material candidate = has source_supplied ≥ 1 AND consumer_count ≥ 3
-- (shared resource with external forcerec supplier).
local source_supplied, consumer_count = {}, {}
for _, r in pairs(recipes) do
    local nf_ings = nonfree(r.ings)
    local nf_prods = nonfree(r.prods)
    if #nf_ings == 0 and #nf_prods >= 1 then
        for _, m in ipairs(nf_prods) do
            source_supplied[m] = (source_supplied[m] or 0) + 1
        end
    end
    for _, m in ipairs(nf_ings) do
        consumer_count[m] = (consumer_count[m] or 0) + 1
    end
end
-- Class V central material candidate. Additional structural filter:
-- A "canister-pool" material X is one where at least 2 pairs (fill, empty)
-- exist such that:
--   * fill has X as ingredient AND produces some other material Y
--   * empty has Y as ingredient AND produces X back
-- i.e., X is a shared resource cycled through fill/empty of different fuels Y.
-- This distinguishes empty-fuel-canister from byproducts like "guts".
local function is_pool_material(X)
    if not source_supplied[X] or (consumer_count[X] or 0) < 2 then return false, 0 end
    local pair_count = 0
    local fills = {}  -- Y -> exists fill recipe (-X, +Y)
    local empties = {}  -- Y -> exists empty recipe (-Y, +X)
    for _, r in pairs(recipes) do
        local x_in, x_out = false, false
        for _, m in ipairs(r.ings) do if m == X then x_in = true end end
        for _, m in ipairs(r.prods) do if m == X then x_out = true end end
        if x_in and not x_out then
            for _, m in ipairs(r.prods) do
                if m ~= X and not free[m] then fills[m] = true end
            end
        end
        if x_out and not x_in then
            for _, m in ipairs(r.ings) do
                if m ~= X and not free[m] then empties[m] = true end
            end
        end
    end
    for Y in pairs(fills) do if empties[Y] then pair_count = pair_count + 1 end end
    return pair_count >= 2, pair_count
end
local central_prod = {}
for m in pairs(source_supplied) do
    local ok, npair = is_pool_material(m)
    if ok then central_prod[m] = npair end
end

-- For each nontrivial SCC compute predicted class
for id, ms in pairs(scc_members) do
    -- Compute base list
    local bases = {}
    for _, m in ipairs(ms) do bases[norm_mat(m)] = true end
    local blist = {}
    for b in pairs(bases) do blist[#blist + 1] = b end
    table.sort(blist)
    local nb = #blist

    -- Identification edges (over bases): recipes with exactly 1 SCC-internal
    -- ingredient + exactly 1 SCC-internal product (external materials ignored).
    -- Both must be bases of THIS SCC.
    local id_edges = {}  -- {b -> set of b'} bidirectional
    for _, r in pairs(recipes) do
        local scc_ings, scc_prods = {}, {}
        for _, m in ipairs(r.ings) do if bases[norm_mat(m)] then scc_ings[#scc_ings+1] = m end end
        for _, m in ipairs(r.prods) do if bases[norm_mat(m)] then scc_prods[#scc_prods+1] = m end end
        if #scc_ings == 1 and #scc_prods == 1 then
            local ba, bb = norm_mat(scc_ings[1]), norm_mat(scc_prods[1])
            if ba ~= bb then
                id_edges[ba] = id_edges[ba] or {}
                id_edges[ba][bb] = true
                id_edges[bb] = id_edges[bb] or {}
                id_edges[bb][ba] = true
            end
        end
    end

    -- Union-find for identification groups
    local parent = {}
    for _, b in ipairs(blist) do parent[b] = b end
    local function find(x)
        while parent[x] ~= x do parent[x] = parent[parent[x]]; x = parent[x] end
        return x
    end
    local function unite(x, y) parent[find(x)] = find(y) end
    for a, ns in pairs(id_edges) do
        for b in pairs(ns) do unite(a, b) end
    end
    -- Groups
    local groups = {}
    for _, b in ipairs(blist) do
        local r = find(b)
        groups[r] = groups[r] or {}
        groups[r][#groups[r] + 1] = b
    end
    local group_list = {}
    for _, g in pairs(groups) do table.sort(g); group_list[#group_list + 1] = g end
    table.sort(group_list, function(a, b) return #a > #b end)
    local nontrivial_groups = 0
    for _, g in ipairs(group_list) do if #g >= 2 then nontrivial_groups = nontrivial_groups + 1 end end

    -- Central-forcerec detection: any SCC material has external forcerec producer
    local central_hits = {}
    for _, m in ipairs(ms) do
        if central_prod[m] then
            local base = norm_mat(m)
            central_hits[base] = (central_hits[base] or 0) + central_prod[m]
        end
    end
    local has_central = next(central_hits) ~= nil

    -- Class prediction
    local class = "unknown"
    local predicted_min_keep, predicted_feas
    if has_central then
        class = "V-candidate"
        predicted_min_keep = "?"; predicted_feas = "?"
    elseif nontrivial_groups >= 2 then
        class = "I-partition"
        predicted_min_keep = nontrivial_groups
        local prod = 1
        for _, g in ipairs(group_list) do if #g >= 2 then prod = prod * #g end end
        predicted_feas = prod
    elseif nontrivial_groups == 1 then
        class = "I-single-group"
        predicted_min_keep = 1
        predicted_feas = "?"
    else
        class = "unknown"
        predicted_min_keep = "?"; predicted_feas = "?"
    end

    local group_strs = {}
    for _, g in ipairs(group_list) do
        if #g >= 2 then
            local shorts = {}
            for _, b in ipairs(g) do shorts[#shorts + 1] = b:gsub("^[^/]+/", "") end
            group_strs[#group_strs + 1] = "{" .. table.concat(shorts, ",") .. "}"
        end
    end
    local central_str = ""
    if has_central then
        local cs = {}; for b, n in pairs(central_hits) do cs[#cs+1] = b:gsub("^[^/]+/","") .. "*" .. n end
        table.sort(cs)
        central_str = table.concat(cs, ",")
    end

    io.write(string.format(
        "stc seed=%s scc_id=%d nb=%d class=%s pred_min_keep=%s pred_feas=%s ngroups=%d groups=%s central=[%s]\n",
        fid, id, nb, class, tostring(predicted_min_keep), tostring(predicted_feas),
        nontrivial_groups,
        (#group_strs > 0) and table.concat(group_strs, "|") or "-",
        central_str))
end
