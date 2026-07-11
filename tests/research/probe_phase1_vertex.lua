---@diagnostic disable: undefined-global
-- Vertex Phase-I: can ONE feasibility solve name the sparse placement?
--
-- The shipped "batch" norm needs k sequential Phase-I solves because the L1
-- artificial objective is DEGENERATE along serial chains -- with uniform art
-- costs the optimal face is wide and the IPM returns its analytic centre,
-- whose support paints every link. Hypothesis: perturbing the art costs
-- collapses the optimal face to a single vertex, so one Phase-I yields a
-- support with exactly one member per substitutable family -- the whole
-- placement in one measurement. The perturbation vector doubles as the
-- SELECTION RULE hook (which member of a substitutable family survives).
--
-- Variants:
--   ctrl  uniform art cost 1 (the shipped analytic-centre behaviour)
--   idx   cost 1 + eps * i/n by sorted row order (pure degeneracy breaking,
--         arbitrary-but-deterministic member choice)
--   gp    cost 1 - eps * gp[base]/maxgp on group-mapped rows (cheaper art
--         where the base L2 already concentrated violation -> the vertex
--         prefers naming those groups; a first stab at an informed rule)
--
-- For each variant: all-closed Phase-I -> mapped support -> open exactly the
-- supported groups -> uniform-cost Phase-I re-check (is the one-shot set
-- feasible?) -> restricted L2 (floors held) for the physical ratio -> grade
-- every member for in-set redundancy (close it, keep the rest: still
-- feasible = redundant) with the same oracle the definition uses.
--   luajit tests/research/probe_phase1_vertex.lua <lines.lua> <constraints.lua> [eps]
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local observe_price = require "solver/observe_price"

local lines = assert(loadfile(assert(arg[1])))()
local constraints = assert(loadfile(assert(arg[2])))()
local EPS = tonumber(arg[3]) or 2 ^ -6

local L2_RECIPE_EPS = 2 ^ -10
local VIOLATION_QUAD = 2 ^ 11
local VIOLATION_FLOOR = 2 ^ -8

local function build(opts)
    opts = opts or {}
    return cp.create_problem("p1-vertex", constraints, lines, nil, {
        reachability_gating = false,
        deficit_seeding = false,
        catalyst_closure = false,
        surplus_sink_gating = false,
        recipe_epsilon = L2_RECIPE_EPS,
        hatch_exclude = opts.hatch,
        sink_exclude = opts.sink,
        target_budget = opts.budget,
    })
end
local function solve(p)
    return harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = 600 })
end

-- base
local base = build()
cp.shape_l2(base, VIOLATION_QUAD, VIOLATION_FLOOR)
local st0, v0 = solve(base)
assert(st0 == "finished" and v0, "base failed")
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local rates = placement.recipe_rates(base, v0.x)
local t0 = observe_price.target_relax(base.primals, v0.x)
local budget = t0 * (1 + 1e-3) + 1e-6
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)
io.write(("base imp=%.5g dmp=%.5g art_tol=%.4g\n"):format(S0.imp, S0.dmp, ART_TOL))

---One Phase-I with a cost tweak applied to the artificials after shaping.
---@param placed table<string, true>
---@param tweak nil|fun(arts: table, i: integer, a: table): number cost for art pair i (both signs)
---@return number|nil mapped_art, table|nil support, integer iters
local function phase1(placed, tweak)
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink, budget = budget })
    local arts = placement.shape_phase1(p)
    if tweak then
        for i, a in ipairs(arts) do
            local c = tweak(arts, i, a)
            p.primals[a.pos].cost = c
            p.primals[a.neg].cost = c
        end
    end
    placement.apply_rate_floors(p, rates, 1.0)
    local st, v, iters = harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = 600 })
    if st ~= "finished" or not v then return nil, nil, iters or -1 end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped, support, iters or -1
end

local maxgp = 0
for _, phys in pairs(S0.gp) do maxgp = math.max(maxgp, phys) end
local tweaks = {
    { name = "ctrl", f = nil },
    {
        name = "idx",
        f = function(arts, i) return 1 + EPS * i / #arts end,
    },
    {
        name = "gp",
        f = function(_, _, a)
            local b = mat2base[a.row]
            local phys = (b and S0.gp[b] or 0)
            return 1 - EPS * (maxgp > 0 and phys / maxgp or 0)
        end,
    },
}

local base_total = S0.imp + S0.dmp
for _, t in ipairs(tweaks) do
    local mapped, support, iters = phase1({}, t.f)
    if not mapped then
        io.write(("%s: phase1 UNFINISHED (iters=%d)\n"):format(t.name, iters))
    else
        -- one-shot placement = every group-mapped supported row's group
        local placed, order = {}, {}
        for _, s in ipairs(support) do
            local b = mat2base[s.row]
            if b and not placed[b] then
                placed[b] = true
                order[#order + 1] = { base = b, art = s.art }
            end
        end
        local unmapped = 0
        for _, s in ipairs(support) do
            if not mat2base[s.row] then unmapped = unmapped + 1 end
        end
        io.write(("%s: iters=%d support_rows=%d (unmapped %d) -> placed=%d mapped_art=%.5g\n")
            :format(t.name, iters, #support, unmapped, #order, mapped))
        -- feasibility of the one-shot set (uniform-cost oracle)
        local chk = phase1(placed, nil)
        io.write(("  one-shot set feasible: %s (residual art=%.5g)\n")
            :format(tostring(chk ~= nil and chk <= ART_TOL), chk or -1))
        -- restricted L2
        local hatch, sink = placement.excludes(groups, placed)
        local p = build({ hatch = hatch, sink = sink, budget = budget })
        cp.shape_l2(p, VIOLATION_QUAD, VIOLATION_FLOOR)
        placement.apply_rate_floors(p, rates, 1.0)
        local st1, v1 = solve(p)
        if st1 == "finished" and v1 then
            local S1 = placement.violation_stats(p, v1.x)
            io.write(("  restricted: imp=%.5g dmp=%.5g ratio=%.4g\n")
                :format(S1.imp, S1.dmp, base_total > 1e-9 and (S1.imp + S1.dmp) / base_total or 1))
        else
            io.write(("  restricted: %s\n"):format(tostring(st1)))
        end
        -- in-set redundancy per member
        for _, e in ipairs(order) do
            local rest = {}
            for b in pairs(placed) do rest[b] = (b ~= e.base) and true or nil end
            local r = phase1(rest, nil)
            local verdict = (r == nil or r > ART_TOL) and "needed" or "REDUNDANT"
            io.write(("  %-46s art=%9.4g %s\n"):format(e.base, e.art, verdict))
        end
    end
end
