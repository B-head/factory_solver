---@diagnostic disable: undefined-global
-- Grade the SHIPPED "smart" (static law) placement against the definition
-- ("an escape may exist only where its absence makes the problem infeasible"):
-- replay the shipped pipeline -- base L2, law placement, restricted L2, the
-- guard widening rounds -- then for every placed group ask the Phase-I oracle
--   (a) marginal necessity: close it ALONE, everything else open;
--   (b) redundancy in the set: close it, keep the REST of the smart set.
-- (a)=feasible means the group is definitionally unnecessary anywhere; (b)
-- distinguishes "wrong member of a substitutable family" from "pure excess".
-- Each placement also prints WHICH rule put it there (SCC unit rep / junction
-- rep, with the member list), so a misclassification (code bug) would show up
-- as a rule firing on a group that does not have the attribute.
--   luajit tests/research/probe_smart_grade.lua <lines.lua> <constraints.lua>
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local observe_price = require "solver/observe_price"

local lines = assert(loadfile(assert(arg[1])))()
local constraints = assert(loadfile(assert(arg[2])))()

local L2_RECIPE_EPS = 2 ^ -10
local VIOLATION_QUAD = 2 ^ 11
local VIOLATION_FLOOR = 2 ^ -8
local GUARD, MAX_ROUNDS, ADDK = 1.5, 4, 6

local function build(opts)
    opts = opts or {}
    return cp.create_problem("smart-grade", constraints, lines, nil, {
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

local function phase1(placed)
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink, budget = budget })
    local arts = placement.shape_phase1(p)
    placement.apply_rate_floors(p, rates, 1.0)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped
end

-- shipped law placement + rule provenance
local placed, units, junctions = placement.law_placement(base, lines, S0.gp)
local function rep_of(members)
    local best, best_phys = nil, -1
    for _, b in ipairs(members) do
        local phys = S0.gp[b] or 0
        if phys > best_phys or (phys == best_phys and (best == nil or b < best)) then
            best, best_phys = b, phys
        end
    end
    return best
end
local why = {} ---@type table<string, string[]>
local function note(b, s)
    why[b] = why[b] or {}
    why[b][#why[b] + 1] = s
end
for _, members in ipairs(units) do
    local r = rep_of(members)
    if r then note(r, ("unit_rep{%s}"):format(table.concat(members, ","))) end
end
for _, outs in ipairs(junctions) do
    local r = rep_of(outs)
    if r then note(r, ("junction_rep{%s}"):format(table.concat(outs, ","))) end
end

io.write(("base imp=%.5g dmp=%.5g units=%d junctions=%d\n")
    :format(S0.imp, S0.dmp, #units, #junctions))

-- shipped restricted + guard widening rounds
local base_total = S0.imp + S0.dmp
local widened = {} ---@type table<string, string>
for round = 0, MAX_ROUNDS do
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink, budget = budget })
    cp.shape_l2(p, VIOLATION_QUAD, VIOLATION_FLOOR)
    placement.apply_rate_floors(p, rates, 1.0)
    local st, v = solve(p)
    local S1 = (st == "finished" and v) and placement.violation_stats(p, v.x) or nil
    local ratio = S1 and (base_total > 1e-9 and (S1.imp + S1.dmp) / base_total or 1) or -1
    io.write(("restricted round %d: %s ratio=%s placed=%d\n"):format(round, tostring(st),
        S1 and ("%.4g"):format(ratio) or "-", (function()
            local n = 0
            for _ in pairs(placed) do n = n + 1 end
            return n
        end)()))
    if S1 and ratio <= GUARD then break end
    if round == MAX_ROUNDS then break end
    local before = {}
    for b in pairs(placed) do before[b] = true end
    local added
    if S1 then
        added = placement.widen_structural(units, junctions, S0.gp, S1.gp, placed)
    else
        added = placement.widen_all_units(units, placed)
    end
    if added == 0 then added = placement.widen_rank(S0.gp, placed, ADDK) end
    for b in pairs(placed) do
        if not before[b] then widened[b] = ("widen round %d"):format(round + 1) end
    end
    if added == 0 then break end
end

-- grade the FINAL set against the definition
local all_open = {}
for b in pairs(groups) do all_open[b] = true end
local floor_art = phase1(all_open) or 0
io.write(("all-open artificial floor=%.6g art_tol=%.6g\n\n"):format(floor_art, ART_TOL))
local opened = {}
for b in pairs(placed) do opened[#opened + 1] = b end
table.sort(opened)
io.write(("final smart set = %d groups\n"):format(#opened))
io.write(("%-40s %-9s %-10s %s\n"):format("group", "marginal", "in-set", "placed by"))
for _, b in ipairs(opened) do
    local solo = {}
    for k in pairs(groups) do solo[k] = (k ~= b) and true or nil end
    local m = phase1(solo)
    local marginal = (m == nil or m > floor_art + ART_TOL) and "NEEDED" or "excess"
    local rest = {}
    for k in pairs(placed) do rest[k] = (k ~= b) and true or nil end
    local r = phase1(rest)
    local inset = (r == nil or r > floor_art + ART_TOL) and "needed" or "redundant"
    io.write(("%-40s %-9s %-10s %s\n"):format(b, marginal, inset,
        widened[b] or table.concat(why[b] or { "?" }, " ")))
end
