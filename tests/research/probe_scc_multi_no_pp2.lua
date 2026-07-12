---@diagnostic disable: undefined-global
-- Fast dump: skip greedy walk, only produce SCC structural detail.
-- Show SCC materials + all recipes touching the SCC.
--   luajit tests/research/probe_scc_multi_no_pp2.lua <dump> [scc_size=6] [nbase=3]
io.stdout:setvbuf('no')
require "tests/headless_env"
local R = require "tests/research/research_lib"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local EPS = 2 ^ -10
local PATH = arg[1]
local WANT_SIZE = tonumber(arg[2]) or nil
local WANT_NBASE = tonumber(arg[3]) or nil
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
    return p
end

local base = build()

local free = {}
for _, pr in pairs(base.primals) do
    if (pr.kind == "initial_source" or pr.kind == "final_sink") and pr.material then
        free[pr.material] = true
    end
end

local producers, consumers, coP, coC, adj = {}, {}, {}, {}, {}
local rprods, rcons = {}, {}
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
        for _, m in ipairs(ps) do
            producers[m] = producers[m] or {}; producers[m][key] = true
            coP[m] = coP[m] or {}
            for _, s in ipairs(ps) do if s ~= m then coP[m][s] = true end end
        end
        for _, m in ipairs(is) do
            consumers[m] = consumers[m] or {}; consumers[m][key] = true
            coC[m] = coC[m] or {}
            for _, s in ipairs(is) do if s ~= m then coC[m][s] = true end end
        end
        for _, a in ipairs(is) do
            if not free[a] then
                adj[a] = adj[a] or {}
                for _, b in ipairs(ps) do if not free[b] then adj[a][b] = true end end
            end
        end
    end
end

local selfloop_base = {}
for _, line in ipairs(prob.normalized_lines) do
    if not line.is_bridge then
        local pb = {}
        for _, v in ipairs(line.products or {}) do pb[(v.type or "?") .. "/" .. (v.name or "?")] = true end
        for _, v in ipairs(line.ingredients or {}) do
            local b = (v.type or "?") .. "/" .. (v.name or "?")
            if pb[b] then selfloop_base[b] = true end
        end
    end
end

local nodes = {}
local function reg(m) nodes[m] = true end
for m in pairs(producers) do reg(m) end
for m in pairs(consumers) do reg(m) end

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

local function count(t) local n = 0; for _ in pairs(t or {}) do n = n + 1 end return n end

for id, ms in pairs(scc_members) do
    table.sort(ms)
    -- pf/cf/xf
    local pf, cf, xf = 0, 0, 0
    local recipes_touching = {}
    for key in pairs(rprods) do
        local nin_p, nin_c = 0, 0
        for _, m in ipairs(rprods[key]) do if sccid[m] == id then nin_p = nin_p + 1 end end
        for _, m in ipairs(rcons[key]) do if sccid[m] == id then nin_c = nin_c + 1 end end
        if nin_p + nin_c > 0 then
            recipes_touching[#recipes_touching + 1] = { key = key, np = nin_p, nc = nin_c }
            if nin_p >= 2 then pf = pf + 1 end
            if nin_c >= 2 then cf = cf + 1 end
            if nin_p >= 1 and #rprods[key] > nin_p then xf = xf + 1 end
        end
    end
    local bases = {}
    for _, m in ipairs(ms) do bases[norm_mat(m)] = true end
    local nb = 0
    for _ in pairs(bases) do nb = nb + 1 end

    local match = (not WANT_SIZE or WANT_SIZE == #ms) and (not WANT_NBASE or WANT_NBASE == nb)
    if pf == 0 and cf == 0 and match then
        print("======================================================================")
        print(string.format("SCC id=%d size=%d nbase=%d pf=%d cf=%d xf=%d seed=%s",
            id, #ms, nb, pf, cf, xf, fid))
        print("MATERIALS (variant nodes):")
        for _, m in ipairs(ms) do
            print(string.format("  %s  (base=%s, freeCoP=%d freeCoC=%d)",
                m, norm_mat(m), count(coP[m] or {}), count(coC[m] or {})))
        end
        local blist = {}
        for b in pairs(bases) do blist[#blist + 1] = b end
        table.sort(blist)
        print(string.format("BASES: (%d) %s", nb, table.concat(blist, ", ")))
        print("RECIPES touching the SCC:")
        table.sort(recipes_touching, function(a, b) return a.key < b.key end)
        for _, r in ipairs(recipes_touching) do
            local prods, cons = {}, {}
            for _, m in ipairs(rprods[r.key]) do
                local tag = (sccid[m] == id) and "*" or (free[m] and "f" or "e")
                prods[#prods + 1] = tag .. m
            end
            for _, m in ipairs(rcons[r.key]) do
                local tag = (sccid[m] == id) and "*" or (free[m] and "f" or "e")
                cons[#cons + 1] = tag .. m
            end
            print(string.format("  %s  in={%s}  out={%s}  (np_in_scc=%d nc_in_scc=%d)",
                r.key, table.concat(cons, ", "), table.concat(prods, ", "), r.np, r.nc))
        end
        print("(tag *=SCC-internal, f=free, e=external)")
    end
end
