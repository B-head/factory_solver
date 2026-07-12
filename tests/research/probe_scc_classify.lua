---@diagnostic disable: undefined-global
-- Classify SCCs by intrinsic min_keep + feasibility landscape structure.
-- For each nontrivial SCC with nbase <= NB_LIMIT:
--   * find min_keep by increasing k from 0 until any k-subset is feasible
--   * enumerate ALL k*-subsets, count feasible
--   * report: sccid size nb pf cf xf min_keep feasible/total examples
--   luajit probe_scc_classify.lua <dump> [nb_limit=6]
io.stdout:setvbuf('no')
require "tests/headless_env"
local R = require "tests/research/research_lib"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local EPS = 2 ^ -10
local PATH = arg[1]
local NB_LIMIT = tonumber(arg[2]) or 6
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
local function build()
    local p = cp.create_problem("l2", anchor, prob.normalized_lines, nil,
        { reachability_gating = false, deficit_seeding = false, catalyst_closure = false,
            surplus_sink_gating = false, recipe_epsilon = EPS })
    local recs = {}
    for k, pr in pairs(p.primals) do if pr.kind == "recipe" then recs[#recs + 1] = k end end
    for _, k in ipairs(recs) do
        local dual = "forcerec/" .. k
        p:add_lower_limit_constraint(dual, 1)
        p:add_subject_term(k, dual, 1)
    end
    cp.shape_l2(p, 2 ^ 11, 2 ^ -8)
    return p
end
local function del(p, keys)
    for _, k in ipairs(keys) do p:set_quad(k, 0); p.primals[k] = nil; p.subject_terms[k] = nil end
    local ks = {}
    for k in pairs(p.primals) do ks[#ks + 1] = k end
    table.sort(ks)
    for i, k in ipairs(ks) do p.primals[k].index = i end
    p.primal_length = #ks
end

local base = build()
local _, st0 = R.drive_solve(base, prob.meta)
if st0 ~= "finished" then io.write(("bskip seed=%s st=%s\n"):format(fid, tostring(st0))); return end

local free = {}
for _, pr in pairs(base.primals) do
    if (pr.kind == "initial_source" or pr.kind == "final_sink") and pr.material then
        free[pr.material] = true
    end
end

local rprods, rcons, adj = {}, {}, {}
for key, pr in pairs(base.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then
        local ps, is = {}, {}
        for cname, coef in pairs(base.subject_terms[key] or {}) do
            if cname:sub(1, 1) ~= "|" and not cname:find("^forcerec/") then
                if coef > 0 then ps[#ps + 1] = cname
                elseif coef < 0 then is[#is + 1] = cname end
            end
        end
        rprods[key], rcons[key] = ps, is
        for _, a in ipairs(is) do
            if not free[a] then
                adj[a] = adj[a] or {}
                for _, b in ipairs(ps) do if not free[b] then adj[a][b] = true end end
            end
        end
    end
end
local nodes = {}
for m in pairs(adj) do nodes[m] = true; for w in pairs(adj[m]) do nodes[w] = true end end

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

local scc_members = {}
for m, id in pairs(sccid) do
    if sccsize[id] >= 2 then
        scc_members[id] = scc_members[id] or {}
        scc_members[id][#scc_members[id] + 1] = m
    end
end

local sccPF, sccCF, sccXF = {}, {}, {}
for key in pairs(rprods) do
    local byscc_p, byscc_c = {}, {}
    for _, m in ipairs(rprods[key]) do
        local id = sccid[m]
        if id and sccsize[id] >= 2 then byscc_p[id] = (byscc_p[id] or 0) + 1 end
    end
    for _, m in ipairs(rcons[key]) do
        local id = sccid[m]
        if id and sccsize[id] >= 2 then byscc_c[id] = (byscc_c[id] or 0) + 1 end
    end
    for id, n in pairs(byscc_p) do
        if n >= 2 then sccPF[id] = (sccPF[id] or 0) + 1 end
        if n >= 1 and #rprods[key] > n then sccXF[id] = (sccXF[id] or 0) + 1 end
    end
    for id, n in pairs(byscc_c) do
        if n >= 2 then sccCF[id] = (sccCF[id] or 0) + 1 end
    end
end

local function solve_with_del(bases_set)
    local p = build()
    local ks = {}
    for k, pr in pairs(p.primals) do
        if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
            if bases_set[norm_mat(pr.material)] then ks[#ks+1] = k end
        end
    end
    del(p, ks)
    local _, st = R.drive_solve(p, prob.meta)
    return st
end
local function set_of(bs) local s = {}; for _, b in ipairs(bs) do s[b] = true end return s end
local function comb(items, k, cb)
    local n = #items
    if k > n then return end
    local idxs = {}
    for i = 1, k do idxs[i] = i end
    while true do
        local pick = {}
        for i = 1, k do pick[i] = items[idxs[i]] end
        cb(pick)
        local i = k
        while i >= 1 and idxs[i] == n - k + i do i = i - 1 end
        if i < 1 then return end
        idxs[i] = idxs[i] + 1
        for j = i + 1, k do idxs[j] = idxs[j - 1] + 1 end
    end
end

-- for each SCC compute intrinsic min_keep + count feasibles at k*
for id, ms in pairs(scc_members) do
    local bases_set_all = {}
    for _, m in ipairs(ms) do bases_set_all[norm_mat(m)] = true end
    local blist = {}
    for b in pairs(bases_set_all) do blist[#blist+1] = b end
    table.sort(blist)
    local nb = #blist

    if nb <= NB_LIMIT then
        -- find min_keep: k such that some (nb-k)-subset delete leaves LP feasible.
        -- Equivalently: smallest k where some k-subset kept leaves LP feasible.
        local min_keep, feas_count, feas_examples
        for k = 0, nb do
            local total, feasible = 0, 0
            local examples = {}
            comb(blist, k, function(pick)
                total = total + 1
                local keep = set_of(pick)
                local del_set = {}
                for _, b in ipairs(blist) do if not keep[b] then del_set[b] = true end end
                local st = solve_with_del(del_set)
                if st == "finished" then
                    feasible = feasible + 1
                    if #examples < 3 then
                        local short = {}
                        for _, b in ipairs(pick) do
                            short[#short+1] = b:gsub("^[^/]+/", "")
                        end
                        examples[#examples+1] = "{" .. table.concat(short, ",") .. "}"
                    end
                end
            end)
            if feasible > 0 then
                min_keep = k; feas_count = feasible
                feas_examples = examples
                io.write(string.format(
                    "cls seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d min_keep=%d feas=%d/%d ex=%s\n",
                    fid, id, #ms, nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0,
                    min_keep, feas_count, total,
                    table.concat(feas_examples, "|")))
                break
            end
        end
        if not min_keep then
            io.write(string.format(
                "cls seed=%s scc_id=%d size=%d nb=%d min_keep=?? all-infeasible\n",
                fid, id, #ms, nb))
        end
    else
        io.write(string.format(
            "cls seed=%s scc_id=%d size=%d nb=%d pf=%d cf=%d xf=%d SKIP_LARGE\n",
            fid, id, #ms, nb, sccPF[id] or 0, sccCF[id] or 0, sccXF[id] or 0))
    end
end
