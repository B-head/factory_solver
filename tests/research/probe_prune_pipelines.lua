---@diagnostic disable: undefined-global
-- Definition-compliant placement = superset generator + irreducibility prune.
-- (probe_phase1_vertex.lua showed no one-shot support is irreducible: the L1
-- geometry keeps art at cost-preferred-but-avoidable rows, so per-member
-- feasibility proofs are unavoidable.) The competition is therefore generator
-- cost x superset size, since total Phase-I solves ~ generator + |superset|.
--
--   batch    the shipped loop: sequential single-open (k solves) + prune
--   oneshot  ONE all-closed Phase-I, open its whole mapped support + prune
--   law      static SCC/junction representatives (0 solves) + feasibility
--            check (open largest-art group and repeat while infeasible,
--            the batch move) + prune
--   +wit     witness pruning bolted on law/oneshot: one extra Phase-I with a
--            tiny L1 price on the OPEN escapes -- its solution is a
--            feasibility witness, and every group the witness leaves unused
--            is proven closable (the same witness satisfies all those
--            closures at once), so only the used groups need prune probes.
--
-- All pipelines end irreducible by construction, so they differ only in
-- which irreducible set they land on (multi-valued optimum), the physical
-- ratio of the restricted L2, and the solve count.
--   luajit tests/research/probe_prune_pipelines.lua <lines.lua> <constraints.lua>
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

local function build(opts)
    opts = opts or {}
    return cp.create_problem("prune-pipe", constraints, lines, nil, {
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
local base_total = S0.imp + S0.dmp
io.write(("base imp=%.5g dmp=%.5g\n"):format(S0.imp, S0.dmp))

local n_p1 = 0
---@return number|nil mapped_art, table|nil support
local function phase1(placed)
    n_p1 = n_p1 + 1
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink, budget = budget })
    local arts = placement.shape_phase1(p)
    placement.apply_rate_floors(p, rates, 1.0)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil, nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped, support
end

---One witness solve: Phase-I over the open set with a tiny L1 price on the
---escape variables (art cost 1 dominates, so feasibility is unaffected; the
---price only makes the optimum use as little escape mass as possible).
---Returns per-group physical usage, or nil if the solve failed.
---@param placed table<string, true>
---@return table<string, number>|nil gp
local function witness_usage(placed)
    n_p1 = n_p1 + 1
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink, budget = budget })
    local arts = placement.shape_phase1(p)
    for key, pr in pairs(p.primals) do
        if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
            local coefficient = (p.subject_terms[key] or {})[pr.material] or 1
            pr.cost = 2 ^ -10 * math.abs(coefficient)
        end
    end
    placement.apply_rate_floors(p, rates, 1.0)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    for _, s in ipairs(support) do
        if mat2base[s.row] then return nil end -- witness not art-free: unusable
    end
    return placement.violation_stats(p, v.x).gp
end

---Sequentially re-close each member (physically smallest first); drop the
---ones feasibility does not need. Mutates placed; returns probes used.
local function prune(placed)
    local list = {}
    for b in pairs(placed) do list[#list + 1] = b end
    table.sort(list, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    for _, b in ipairs(list) do
        placed[b] = nil
        local m = phase1(placed)
        if not (m and m <= ART_TOL) then placed[b] = true end
    end
    return #list
end

---Open the largest-art unopened group per infeasible round (the batch move)
---until feasible. Returns rounds used, or nil on no-progress.
local function open_until_feasible(placed)
    for _ = 1, 24 do
        local mapped, support = phase1(placed)
        if mapped and mapped <= ART_TOL then return true end
        local opened = false
        for _, s in ipairs(support or {}) do
            local b = mat2base[s.row]
            if b and not placed[b] then
                placed[b] = true
                opened = true
                break
            end
        end
        if not opened then return false end
    end
    return false
end

local function finish(tag, placed, gen_solves, use_witness)
    local prune_solves0 = n_p1
    local dropped_free = 0
    if use_witness then
        local usage = witness_usage(placed)
        if usage then
            for b in pairs(placed) do
                if (usage[b] or 0) <= SUPPORT_TOL then
                    placed[b] = nil
                    dropped_free = dropped_free + 1
                end
            end
        end
    end
    prune(placed)
    local prune_solves = n_p1 - prune_solves0
    local final = {}
    for b in pairs(placed) do final[#final + 1] = b end
    table.sort(final)
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink, budget = budget })
    cp.shape_l2(p, VIOLATION_QUAD, VIOLATION_FLOOR)
    placement.apply_rate_floors(p, rates, 1.0)
    local st1, v1 = solve(p)
    local ratio = -1
    if st1 == "finished" and v1 then
        local S1 = placement.violation_stats(p, v1.x)
        ratio = base_total > 1e-9 and (S1.imp + S1.dmp) / base_total or 1
    end
    io.write(("%s: gen=%d prune=%d (witness-dropped %d) total_p1=%d final=%d ratio=%s\n"):format(
        tag, gen_solves, prune_solves, dropped_free, gen_solves + prune_solves, #final,
        ratio >= 0 and ("%.4g"):format(ratio) or tostring(st1)))
    for _, b in ipairs(final) do io.write(("   %s\n"):format(b)) end
end

-- ---- batch (shipped): sequential single-open + prune ----
do
    n_p1 = 0
    local placed = {}
    open_until_feasible(placed)
    finish("batch", placed, n_p1)
end

-- ---- oneshot: one all-closed Phase-I, open the whole mapped support ----
do
    n_p1 = 0
    local placed = {}
    local _, support = phase1({})
    for _, s in ipairs(support or {}) do
        local b = mat2base[s.row]
        if b then placed[b] = true end
    end
    -- the support may be short of feasibility (unmapped-row art aside);
    -- verify and top up with the batch move if needed
    open_until_feasible(placed)
    finish("oneshot", placed, n_p1)
end

-- ---- law: static representatives, feasibility-repaired, then pruned ----
do
    n_p1 = 0
    local placed = placement.law_placement(base, lines, S0.gp)
    open_until_feasible(placed)
    finish("law", placed, n_p1)
end

-- ---- law2: junctions must have >=2 GROUPED outputs (the necessity law's
-- fork needs a real parallel path among placeable materials; a single
-- grouped co-product on a serial link -- depleted-fuel-cell, a two-producer
-- convergence like pu-238 -- is neither SCC nor parallel path, and placing
-- there is the trivially-wrong classification the user called out) ----
local function law2_placement()
    local _, units, junctions = placement.law_placement(base, lines, S0.gp)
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
    local placed = {}
    for _, members in ipairs(units) do
        local r = rep_of(members)
        if r then placed[r] = true end
    end
    for _, outs in ipairs(junctions) do
        if #outs >= 2 then
            local r = rep_of(outs)
            if r then placed[r] = true end
        end
    end
    return placed
end
do
    n_p1 = 0
    local placed = law2_placement()
    local names = {}
    for b in pairs(placed) do names[#names + 1] = b end
    table.sort(names)
    io.write(("law2 initial set (%d): %s\n"):format(#names, table.concat(names, ", ")))
    open_until_feasible(placed)
    finish("law2+wit", placed, n_p1, true)
end

-- ---- witness variants ----
do
    n_p1 = 0
    local placed = {}
    local _, support = phase1({})
    for _, s in ipairs(support or {}) do
        local b = mat2base[s.row]
        if b then placed[b] = true end
    end
    open_until_feasible(placed)
    finish("oneshot+wit", placed, n_p1, true)
end
do
    n_p1 = 0
    local placed = placement.law_placement(base, lines, S0.gp)
    open_until_feasible(placed)
    finish("law+wit", placed, n_p1, true)
end
