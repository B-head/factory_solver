---@diagnostic disable: undefined-global
-- Canonical core of a NOT-self-sustaining cyclic SCC, vs the ONE certificate the
-- simplex happens to land on.
--
-- A certificate y (>=0, Aᵀy<0) is basis-dependent, so its support is not a
-- property of the factory. The basis-INDEPENDENT object is the certificate CONE
-- {y >= 0 : Aᵀy < 0}; this probe measures the intersection of every certificate's
-- support, via the equivalence
--
--   material i is in EVERY certificate's support
--     <=> there is NO certificate with y_i = 0
--     <=> deleting row i makes the cone feasible
--     <=> "if material i could be freely supplied/dumped, the cycle would close"
--
-- so `necessary(i) := is_self_sustaining(scc \ {i})`. That is the material-row
-- IIS of the deadlock -- what the certificate's support was only an arbitrary
-- superset of. Cost: one small simplex per material.
--
-- Columns per SCC: size, |support| of the sampled certificate, |core|, and the
-- shipped find_deficit_materials verdict restricted to the SCC, so the canonical
-- rule and the unit-rate + 50% threshold can be compared set to set.
--
--   <lua> tests/research/probe_witness_core.lua <manifest.txt> [--dump]
require "tests/headless_env"

local problem_dump = require "tests/problem_dump"
local mc = require "solver/material_cycles"

local manifest = arg[1]
local DUMP = false
for _, a in ipairs(arg) do if a == "--dump" then DUMP = true end end

local paths = {}
for line in io.lines(manifest) do if #line > 0 then paths[#paths + 1] = line end end

---@param scc string[]
---@param skip string
local function without(scc, skip)
    local t = {}
    for _, m in ipairs(scc) do if m ~= skip then t[#t + 1] = m end end
    return t
end

local by_size = {}
local tot, core_eq_size, core_empty = 0, 0, 0
local core_vs_def = { same = 0, diff = 0 }

for _, path in ipairs(paths) do
    local ok, pd = pcall(problem_dump.load_problem, path)
    if ok and pd then
        local lines = pd.normalized_lines
        local adj = mc.build_material_graph(lines)
        local deficits = mc.find_deficit_materials(lines)
        for _, scc in ipairs(mc.find_sccs(adj)) do
            if mc.is_cyclic_scc(scc, adj) then
                local w = mc.self_sustaining_witness(lines, scc)
                if not w.self_sustaining then
                    tot = tot + 1
                    -- sampled certificate support
                    local supp = {}
                    for _, m in ipairs(scc) do
                        if w.weights and w.weights[m] > 1e-9 then supp[m] = true end
                    end
                    -- canonical core: deleting i closes the cycle => i is necessary
                    local core = {}
                    local ncore = 0
                    for _, m in ipairs(scc) do
                        local reduced = without(scc, m)
                        if #reduced == 0 or mc.is_self_sustaining(lines, reduced) then
                            core[m] = true; ncore = ncore + 1
                        end
                    end
                    local ndef, nsupp = 0, 0
                    for _, m in ipairs(scc) do
                        if deficits[m] then ndef = ndef + 1 end
                        if supp[m] then nsupp = nsupp + 1 end
                    end
                    local e = by_size[#scc] or { n = 0, supp = 0, core = 0, def = 0 }
                    by_size[#scc] = e
                    e.n = e.n + 1; e.supp = e.supp + nsupp; e.core = e.core + ncore; e.def = e.def + ndef

                    if ncore == #scc then core_eq_size = core_eq_size + 1 end
                    if ncore == 0 then core_empty = core_empty + 1 end
                    local same = true
                    for _, m in ipairs(scc) do
                        if (core[m] and true or false) ~= (deficits[m] and true or false) then same = false end
                    end
                    if same then core_vs_def.same = core_vs_def.same + 1 else core_vs_def.diff = core_vs_def.diff + 1 end

                    if DUMP and #scc > 3 then
                        print(string.format("\n--- %s  SCC size=%d ---", path:match("[^/\\]+$"), #scc))
                        print(string.format("   %-46s %6s %6s %6s", "material", "cert", "CORE", "defic"))
                        for _, m in ipairs(scc) do
                            print(string.format("   %-46s %6s %6s %6s", m,
                                supp[m] and "y>0" or ".", core[m] and "REQ" or ".",
                                deficits[m] and "YES" or "."))
                        end
                    end
                end
            end
        end
    end
end

print(string.format("\nNOT-self-sustaining cyclic SCCs = %d", tot))
print(string.format("  core == whole SCC (no discrimination) : %d", core_eq_size))
print(string.format("  core empty (no single material is necessary) : %d", core_empty))
print(string.format("  core set == shipped deficit set : %d   differ : %d", core_vs_def.same, core_vs_def.diff))
local sizes = {}
for s in pairs(by_size) do sizes[#sizes + 1] = s end
table.sort(sizes)
print(string.format("\n%6s %6s %12s %12s %12s", "size", "n", "mean|cert|", "mean|CORE|", "mean|defic|"))
for _, s in ipairs(sizes) do
    local e = by_size[s]
    print(string.format("%6d %6d %12.2f %12.2f %12.2f", s, e.n, e.supp / e.n, e.core / e.n, e.def / e.n))
end
