---@diagnostic disable: undefined-global
-- One-off dump of the is_self_sustaining INFEASIBILITY CERTIFICATE, in physical
-- terms, next to what the shipped unit-rate + 50% threshold decides on the same
-- SCC. Not a test, not a metric -- raw numbers to read before any aggregate is
-- built (CLAUDE.local.md "sample a solution before inventing one").
--
-- For every cyclic, NOT-self-sustaining SCC in the dump:
--   * the certificate y >= 0 (material weights every recipe strictly destroys)
--   * per-recipe delta = (Aᵀy)ⱼ, which MUST be < 0 for all j -- printed so the
--     witness can be checked, not trusted
--   * the shipped deficit verdict (find_deficit_materials) for the same SCC
--   * per-material net / consumption / production at unit rates (the threshold's
--     own inputs) so the two rules can be compared material by material
--
--   <lua> tests/research/drill_witness.lua <dump.lua> [<dump.lua> ...]
require "tests/headless_env"

local problem_dump = require "tests/problem_dump"
local mc = require "solver/material_cycles"

local THRESHOLD = 0.5 -- material_cycles' default_threshold_ratio, for reporting only

for _, path in ipairs(arg) do
    local ok, prob_dump = pcall(problem_dump.load_problem, path)
    if not ok or not prob_dump then
        print("LOAD FAIL " .. path .. " " .. tostring(prob_dump))
        goto next_dump
    end
    local lines = prob_dump.normalized_lines

    local adj = mc.build_material_graph(lines)
    local sccs = mc.find_sccs(adj)
    local deficits, _, seeds = mc.find_deficit_materials(lines)

    local printed_header = false
    for _, scc in ipairs(sccs) do
        if mc.is_cyclic_scc(scc, adj) then
            local w = mc.self_sustaining_witness(lines, scc)
            if not w.self_sustaining then
                if not printed_header then
                    print("\n########## " .. path .. " ##########")
                    printed_header = true
                end
                local scc_set = {}
                for _, m in ipairs(scc) do scc_set[m] = true end
                local net, cons = mc.compute_net_flow(lines, scc_set)

                print(string.format("\n=== cyclic SCC, NOT self-sustaining: %d materials, %d recipe columns ===",
                    #scc, #w.deltas))

                -- Validate the certificate rather than trust it.
                local min_y, bad_y = math.huge, 0
                for _, m in ipairs(scc) do
                    local y = w.weights[m]
                    if y < min_y then min_y = y end
                    if y < -1e-9 then bad_y = bad_y + 1 end
                end
                local max_delta, bad_d = -math.huge, 0
                for _, d in ipairs(w.deltas) do
                    if d.delta > max_delta then max_delta = d.delta end
                    if d.delta >= 0 then bad_d = bad_d + 1 end
                end
                print(string.format("  CHECK: min(y)=%.6g (want >=0, violations=%d)   max(Aᵀy)=%.6g (want <0, violations=%d)",
                    min_y, bad_y, max_delta, bad_d))

                print("  -- certificate weights y, vs the threshold's own inputs --")
                print(string.format("     %-46s %12s | %10s %10s %10s %8s %6s %5s",
                    "material", "y", "net", "cons", "prod", "net/prod", "defic", "seed"))
                for _, m in ipairs(scc) do
                    local production = net[m] + cons[m]
                    local ratio = production > 0 and (net[m] / production) or 0 / 0
                    print(string.format("     %-46s %12.6g | %10.4g %10.4g %10.4g %8.3f %6s %5s",
                        m, w.weights[m], net[m], cons[m], production, ratio,
                        deficits[m] and "YES" or ".", seeds[m] and "YES" or "."))
                end

                print("  -- per-recipe delta (Aᵀy)ⱼ, all must be < 0 --")
                for _, d in ipairs(w.deltas) do
                    print(string.format("     %-60s %12.6g", d.recipe, d.delta))
                end
            end
        end
    end
    ::next_dump::
end
