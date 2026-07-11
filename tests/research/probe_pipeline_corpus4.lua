---@diagnostic disable: undefined-global
-- Fourth corpus pass: WIDE generators, motivated by the repair dissection
-- (an2_all.txt): repairs almost never patch vocabulary holes -- they count
-- the 2nd+ members of already-placed families (SCC 316 / junction 311+49 /
-- cocons 94 of 795 visible adds; the py slaughterhouse jg=8 junction is the
-- archetype), each at one failed Phase-I per member. Under witness pruning
-- the cost asymmetry flips: a pre-placed unused candidate is dropped for
-- free, a repair-found member costs a solve. So place whole families:
--   law5awit  every SCC-unit member + every grouped output of >=2-grouped-
--             output junctions (single-grouped-output junctions stay out --
--             the trivially-wrong category)
--   law5bwit  law5a + the mirror side: every grouped input of >=2-grouped-
--             input recipes (repair data shows 94 contextual cocons uses
--             even though cocons core = 0)
--   luajit tests/research/probe_pipeline_corpus4.lua <dump>
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"

local PATH = assert(arg[1])
local fid = PATH:match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

local L2_RECIPE_EPS = 2 ^ -10
local VIOLATION_QUAD = 2 ^ 11
local VIOLATION_FLOOR = 2 ^ -8
local MAX_OPEN = 24

local anchor = {}
for _, c in ipairs(prob.constraints) do
    anchor[#anchor + 1] = { type = c.type, name = c.name, quality = c.quality,
        limit_type = "lower", limit_amount_per_second = 0 }
end
local function add_forcerec(p)
    local recs = {}
    for k, pr in pairs(p.primals) do
        if pr.kind == "recipe" then recs[#recs + 1] = k end
    end
    table.sort(recs)
    for _, k in ipairs(recs) do
        local dual = "forcerec/" .. k
        p:add_lower_limit_constraint(dual, 1)
        p:add_subject_term(k, dual, 1)
    end
end
local function build(opts)
    opts = opts or {}
    return cp.create_problem("pp4", anchor, prob.normalized_lines, nil, {
        reachability_gating = false,
        deficit_seeding = false,
        catalyst_closure = false,
        surplus_sink_gating = false,
        recipe_epsilon = L2_RECIPE_EPS,
        hatch_exclude = opts.hatch,
        sink_exclude = opts.sink,
    })
end
local function solve(p, limit)
    return harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = limit or 600 })
end

local base = build()
add_forcerec(base)
cp.shape_l2(base, VIOLATION_QUAD, VIOLATION_FLOOR)
local st0, v0 = solve(base, 1200)
if st0 ~= "finished" or not v0 then
    io.write(("pp v=base4 st=%s seed=%s\n"):format(tostring(st0), fid))
    return
end
local S0 = placement.violation_stats(base, v0.x)
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)
local ngrp = 0
for _ in pairs(groups) do ngrp = ngrp + 1 end
if ngrp == 0 or (S0.imp + S0.dmp) <= 1e-9 then
    io.write(("pp v=novio4 n_grp=%d seed=%s\n"):format(ngrp, fid))
    return
end
local ART_TOL = math.max(1e-4 * (S0.imp + S0.dmp), 1e-6)
local SUPPORT_TOL = math.max(1e-5 * (S0.imp + S0.dmp), 1e-7)
local base_total = S0.imp + S0.dmp

local n_p1 = 0
local function phase1(placed, price)
    n_p1 = n_p1 + 1
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    local arts = placement.shape_phase1(p)
    if price then
        for key, pr in pairs(p.primals) do
            if (pr.kind == "shortage_source" or pr.kind == "surplus_sink") and pr.material then
                local coefficient = (p.subject_terms[key] or {})[pr.material] or 1
                pr.cost = 2 ^ -10 * math.abs(coefficient)
            end
        end
    end
    add_forcerec(p)
    local st, v = solve(p)
    if st ~= "finished" or not v then return nil, nil, nil end
    local _, support = placement.phase1_support(arts, v.x, SUPPORT_TOL)
    local mapped = 0
    for _, s in ipairs(support) do
        if mat2base[s.row] then mapped = mapped + s.art end
    end
    return mapped, support, placement.violation_stats(p, v.x).gp
end

-- junction lists at group grain (both sides)
local prod_juncs, cons_juncs = {}, {} ---@type string[][], string[][]
do
    local rkeys = {}
    for key, pr in pairs(base.primals) do
        if pr.kind == "recipe" or pr.kind == "bridge" then rkeys[#rkeys + 1] = key end
    end
    table.sort(rkeys)
    for _, key in ipairs(rkeys) do
        local prods, cons = {}, {}
        for row, coefficient in pairs(base.subject_terms[key] or {}) do
            local b = mat2base[row]
            if b then
                if coefficient > 0 then
                    prods[b] = true
                elseif coefficient < 0 then
                    cons[b] = true
                end
            end
        end
        local po, co = {}, {}
        for b in pairs(prods) do po[#po + 1] = b end
        for b in pairs(cons) do co[#co + 1] = b end
        table.sort(po)
        table.sort(co)
        if #po >= 2 then prod_juncs[#prod_juncs + 1] = po end
        if #co >= 2 then cons_juncs[#cons_juncs + 1] = co end
    end
end

local _, units = placement.law_placement(base, prob.normalized_lines, S0.gp)
local function make_placement(mirror)
    local placed = {}
    for _, members in ipairs(units) do
        for _, b in ipairs(members) do placed[b] = true end
    end
    for _, outs in ipairs(prod_juncs) do
        for _, b in ipairs(outs) do placed[b] = true end
    end
    if mirror then
        for _, ins in ipairs(cons_juncs) do
            for _, b in ipairs(ins) do placed[b] = true end
        end
    end
    return placed
end

local function run(tag, placed)
    n_p1 = 0
    local lawn = 0
    for _ in pairs(placed) do lawn = lawn + 1 end
    local repairs, ok = 0, false
    for _ = 1, MAX_OPEN do
        local m, support = phase1(placed)
        if m and m <= ART_TOL then
            ok = true
            break
        end
        local opened = false
        for _, s in ipairs(support or {}) do
            local b = mat2base[s.row]
            if b and not placed[b] then
                placed[b] = true
                opened = true
                repairs = repairs + 1
                break
            end
        end
        if not opened then break end
    end
    if not ok then
        io.write(("pp v=%s st=open_stuck p1=%d lawn=%d rep=%d seed=%s\n")
            :format(tag, n_p1, lawn, repairs, fid))
        return
    end
    local gen = n_p1
    local dropped, used = 0, nil
    local mapped, _, wgp = phase1(placed, true)
    if mapped and mapped <= ART_TOL and wgp then
        used = {}
        for b in pairs(placed) do
            if (wgp[b] or 0) > SUPPORT_TOL then
                used[b] = true
            else
                placed[b] = nil
                dropped = dropped + 1
            end
        end
    end
    local list = {}
    for b in pairs(placed) do
        if not used or used[b] then list[#list + 1] = b end
    end
    table.sort(list, function(a, b)
        local pa, pb = S0.gp[a] or 0, S0.gp[b] or 0
        if pa ~= pb then return pa < pb end
        return a < b
    end)
    for _, b in ipairs(list) do
        placed[b] = nil
        local m2 = phase1(placed)
        if not (m2 and m2 <= ART_TOL) then placed[b] = true end
    end
    local final = 0
    for _ in pairs(placed) do final = final + 1 end
    local hatch, sink = placement.excludes(groups, placed)
    local p = build({ hatch = hatch, sink = sink })
    add_forcerec(p)
    cp.shape_l2(p, VIOLATION_QUAD, VIOLATION_FLOOR)
    local st1, v1 = solve(p, 1200)
    local ratio, st = nil, tostring(st1)
    if st1 == "finished" and v1 then
        local S1 = placement.violation_stats(p, v1.x)
        ratio = (S1.imp + S1.dmp) / base_total
        st = "finished"
    end
    io.write(("pp v=%s n_grp=%d p1=%d final=%d ratio=%s st=%s gen=%d lawn=%d rep=%d wdrop=%d seed=%s\n")
        :format(tag, ngrp, n_p1, final, ratio and ("%.4g"):format(ratio) or "-", st,
            gen, lawn, repairs, dropped, fid))
end

run("law5awit", make_placement(false))
run("law5bwit", make_placement(true))
