---@diagnostic disable: undefined-global
-- Direct read of elastic activity in the baseline solution for seed_51's SCC.
-- Which shortage_source/surplus_sink variables are NON-ZERO?
-- Also test: does deleting ONE water variant (keep the other) plus the other
-- 2 bases work? -> if yes, kept can be effectively 2 bases + 1 water variant.
io.stdout:setvbuf('no')
require "tests/headless_env"
local R = require "tests/research/research_lib"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local EPS = 2 ^ -10
local PATH = arg[1]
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

-- Report non-zero elastic activity for materials in the SCC of interest
-- (muddy-sludge, purier-helium, water) — grouped by base.
-- CLI arg 2..N: SCC base material names, e.g. "fluid/pressured-air" "fluid/purest-nitrogen-gas"
local TARGETS = {}
for i = 2, #arg do TARGETS[arg[i]] = true end
if next(TARGETS) == nil then error("provide SCC base names as arg2..") end
print("targets:")
for b in pairs(TARGETS) do print("  " .. b) end

print("\n=== Non-zero elastic (shortage_source/surplus_sink) for SCC bases ===")
local by_base = {}
for k, pr in pairs(base.primals) do
    if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
        local b = norm_mat(pr.material)
        if TARGETS[b] then
            local v = phys(base, k, x0)
            if v > 1e-6 then
                by_base[b] = by_base[b] or {}
                by_base[b][#by_base[b] + 1] = { kind = pr.kind, key = k, mat = pr.material, phys = v }
            end
        end
    end
end

for b in pairs(TARGETS) do
    print(("Base %s:"):format(b))
    if not by_base[b] then
        print("  (no non-zero elastic)")
    else
        table.sort(by_base[b], function(x, y) return x.key < y.key end)
        for _, r in ipairs(by_base[b]) do
            print(("  %s  material=%s  phys=%.6g"):format(r.kind, r.mat, r.phys))
        end
    end
end

-- Now test: what if we delete ONE water variant (either one) but keep the other?
-- Also test: delete BOTH water variants?
print("\n=== Structural tests: does the LP still solve? ===")
local function keys_for(mat_filter)
    local ks = {}
    for k, pr in pairs(base.primals) do
        if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material and mat_filter(pr.material) then
            ks[#ks + 1] = k
        end
    end
    return ks
end

local function test(name, mat_filter)
    local p = build()
    local ks = keys_for(mat_filter)
    del(p, ks)
    local _, st = R.drive_solve(p, prob.meta)
    print(("  %-60s deleted=%d st=%s"):format(name, #ks, tostring(st)))
end

-- Enumerate all SCC target bases
local bases = {}; for b in pairs(TARGETS) do bases[#bases+1]=b end; table.sort(bases)

-- Test: delete each single base's elastics (leave every other base intact)
for _, b in ipairs(bases) do
    test("Delete base "..b, function(m) return norm_mat(m) == b end)
end

-- Test: delete all SCC bases at once
test("Delete ALL scc bases", function(m) return TARGETS[norm_mat(m)] == true end)

-- Test: delete N-1 SCC bases, keep 1
for _, keep in ipairs(bases) do
    test("Delete all but "..keep, function(m)
        local nm = norm_mat(m)
        return TARGETS[nm] == true and nm ~= keep
    end)
end

-- Test: delete N-2 SCC bases, keep 2
for i = 1, #bases do
    for j = i+1, #bases do
        local ka, kb = bases[i], bases[j]
        test("Delete all but "..ka..","..kb, function(m)
            local nm = norm_mat(m)
            return TARGETS[nm] == true and nm ~= ka and nm ~= kb
        end)
    end
end
