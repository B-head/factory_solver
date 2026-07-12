-- Enumerate nontrivial SCC bases for a dump
require "tests/headless_env"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local PATH = arg[1]
local MIN_NB = tonumber(arg[2]) or 4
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
        surplus_sink_gating = false, recipe_epsilon = 2^-10 })
local free = {}
for _, pr in pairs(p.primals) do
    if (pr.kind == "initial_source" or pr.kind == "final_sink") and pr.material then
        free[pr.material] = true
    end
end
local adj = {}
for key, pr in pairs(p.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then
        local ps, is = {}, {}
        for cname, coef in pairs(p.subject_terms[key] or {}) do
            if cname:sub(1,1) ~= "|" and not cname:find("^forcerec/") then
                if coef > 0 then ps[#ps+1] = cname elseif coef < 0 then is[#is+1] = cname end
            end
        end
        for _, a in ipairs(is) do if not free[a] then
            adj[a] = adj[a] or {}
            for _, b in ipairs(ps) do if not free[b] then adj[a][b] = true end end
        end end
    end
end
local nodes = {}
for m in pairs(adj) do nodes[m]=true; for w in pairs(adj[m]) do nodes[w]=true end end
local idx, low, stk, instk, order, sccid, sccsize = {}, {}, {}, {}, 0, {}, {}
local nscc = 0
for s in pairs(nodes) do
    if not free[s] and not idx[s] then
        local work = {{s, false}}
        while #work > 0 do
            local top = work[#work]
            local v, started = top[1], top[2]
            if not started then order = order + 1; idx[v] = order; low[v] = order
                stk[#stk+1] = v; instk[v] = true; top[2] = true end
            local pushed = false
            if adj[v] then for w in pairs(adj[v]) do
                if not idx[w] then work[#work+1] = {w, false}; pushed = true; break
                elseif instk[w] and idx[w] < low[v] then low[v] = idx[w] end
            end end
            if not pushed then
                if adj[v] then for w in pairs(adj[v]) do
                    if instk[w] and low[w] < low[v] then low[v] = low[w] end
                end end
                if low[v] == idx[v] then
                    nscc = nscc + 1
                    while true do local u = stk[#stk]; stk[#stk]=nil; instk[u]=false
                        sccid[u] = nscc; sccsize[nscc] = (sccsize[nscc] or 0) + 1
                        if u == v then break end end
                end
                work[#work] = nil
            end
        end
    end
end
local members = {}
for m, id in pairs(sccid) do if sccsize[id]>=2 then
    members[id] = members[id] or {}; members[id][#members[id]+1] = m
end end
for id, ms in pairs(members) do
    local bases = {}
    for _, m in ipairs(ms) do bases[norm_mat(m)] = true end
    local blist = {}
    for b in pairs(bases) do blist[#blist+1] = b end
    if #blist >= MIN_NB then
        table.sort(blist)
        print(string.format("SCC id=%d size=%d nb=%d bases: %s",
            id, #ms, #blist, table.concat(blist, ",")))
    end
end
