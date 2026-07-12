---@diagnostic disable: undefined-global
-- Generalized SCC landscape probe. Takes a dump and a comma-separated list of
-- SCC base materials. Outputs:
--   * recipe list touching those bases (from LP)
--   * baseline non-zero elastic activity on those bases
--   * feasibility landscape for k = 0..nb via combination enumeration
-- Usage:
--   luajit probe_scc_landscape.lua <dump> <base1,base2,...> [max_k]
io.stdout:setvbuf('no')
require "tests/headless_env"
local R = require "tests/research/research_lib"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local EPS = 2 ^ -10
local PATH = arg[1]
local BASES_ARG = arg[2] or error("provide comma-separated base list")
local MAX_K = tonumber(arg[3]) or nil
local prob = assert(problem_dump.load_problem(PATH))

local function norm_mat(m)
    m = m:gsub("@%[.-%]$", "")
    local t, rest = m:match("^([^/]+)/(.+)$")
    if t == "item" then rest = rest:gsub("/[^/]+$", "") end
    return (t or "?") .. "/" .. (rest or m)
end
local function phys(p, k, x)
    local pr, t = p.primals[k], p.subject_terms[k]
    local c = (pr and pr.material and t and t[pr.material]) or 1
    return math.abs(c * (x[k] or 0))
end

local TARGET_BASES = {}
local bases = {}
for b in BASES_ARG:gmatch("[^,]+") do
    TARGET_BASES[b] = true; bases[#bases+1] = b
end
table.sort(bases)
local nb = #bases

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
local x0, st0 = R.drive_solve(base, prob.meta)
print("baseline:", st0)
if st0 ~= "finished" then return end

-- 1. Anchor targets touching SCC bases
print("\n=== Anchor targets on SCC bases ===")
local any_anchor = false
for _, c in ipairs(prob.constraints) do
    local mat = (c.type or "?") .. "/" .. (c.name or "?")
    local b = norm_mat(mat)
    if TARGET_BASES[b] then
        any_anchor = true
        print(string.format("  constraint type=%s name=%s quality=%s limit=%s",
            tostring(c.type), tostring(c.name), tostring(c.quality),
            tostring(c.limit_amount_per_second)))
    end
end
if not any_anchor then print("  (none)") end

-- 2. Baseline elastic activity on SCC materials
print("\n=== Baseline non-zero elastic on SCC materials ===")
local shown_elastic = false
for k, pr in pairs(base.primals) do
    local m = pr.material and norm_mat(pr.material)
    if m and TARGET_BASES[m] then
        if pr.kind == "shortage_source" or pr.kind == "surplus_sink" then
            local v = phys(base, k, x0)
            if v > 1e-8 then
                print(string.format("  %-16s  mat=%-40s  phys=%.6g", pr.kind, pr.material, v))
                shown_elastic = true
            end
        end
    end
end
if not shown_elastic then print("  (none)") end

-- 3. Recipes touching SCC
print("\n=== Recipes touching SCC (with baseline xval, only SCC-material terms) ===")
local recipes = {}
for k, pr in pairs(base.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then
        local touch_list = {}
        for cname, coef in pairs(base.subject_terms[k] or {}) do
            local b = norm_mat(cname)
            if TARGET_BASES[b] then
                touch_list[#touch_list+1] = { mat = cname, coef = coef }
            end
        end
        if #touch_list > 0 then
            recipes[#recipes+1] = { key = k, xval = x0[k] or 0, touch = touch_list }
        end
    end
end
table.sort(recipes, function(a, b) return a.key < b.key end)
for _, r in ipairs(recipes) do
    local parts = {}
    table.sort(r.touch, function(a, b) return a.mat < b.mat end)
    for _, t in ipairs(r.touch) do
        local sign = t.coef > 0 and "+" or "-"
        parts[#parts+1] = string.format("%s%s(%.4g)", sign, t.mat, math.abs(t.coef))
    end
    print(string.format("  %-70s  xval=%.6g  %s",
        r.key, r.xval, table.concat(parts, " ")))
end

-- 4. Feasibility landscape
print("\n=== Feasibility landscape ===")
local function solve_with_keep(keep_set)
    local p = build()
    local ks = {}
    for k, pr in pairs(p.primals) do
        if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
            local nm = norm_mat(pr.material)
            if TARGET_BASES[nm] and not keep_set[nm] then ks[#ks+1] = k end
        end
    end
    del(p, ks)
    local _, st = R.drive_solve(p, prob.meta)
    return st
end
local function comb(items, k, cb)
    local n = #items
    local idxs = {}
    for i = 1, k do idxs[i] = i end
    if n < k then return end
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

local kmax = MAX_K or nb
for k = 0, kmax do
    io.write(("\n-- keep size %d --\n"):format(k))
    local total, ok = 0, 0
    local rows = {}
    comb(bases, k, function(pick)
        total = total + 1
        local keep = {}
        for _, b in ipairs(pick) do keep[b] = true end
        local st = solve_with_keep(keep)
        local names = {}
        for _, b in ipairs(pick) do
            names[#names+1] = b:gsub("^[^/]+/", "")
        end
        rows[#rows+1] = { tag = st == "finished" and "OK" or "NO", names = table.concat(names, ",") }
        if st == "finished" then ok = ok + 1 end
    end)
    io.write(string.format("feasible: %d/%d\n", ok, total))
    for _, r in ipairs(rows) do io.write(("  %s   %s\n"):format(r.tag, r.names)) end
end
