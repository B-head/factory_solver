---@diagnostic disable: undefined-global
-- Is the FULL-problem Phase-I's Farkas dual usable as a free prune?
--
-- Theory: for an infeasible system, a Farkas certificate y has the property that
-- rows OUTSIDE supp(y) can be deleted and the system stays infeasible -- so
-- supp(y) is itself an infeasible subsystem and everything outside it is
-- provably droppable, from ONE solve, as a byproduct. Non-uniqueness does not
-- make this unsound (every certificate yields a valid droppable set), only
-- incomplete -- the same sound/incomplete shape lpneed already ships.
--
-- The catch this probe tests: placement's Phase-I is IPM-solved, and an interior
-- dual never reaches the boundary, so supp(y) may be dust-filled = everything =
-- vacuous. (The `oracle` in probe_scc_class_auto already pays a tighter re-solve
-- when the PRIMAL artificial sum lands under DUST_SUSPECT=1e-2, so dust is a
-- measured cost on this path, not a hypothetical.)
--
-- Emits, for the all-bases-CLOSED Phase-I: whether a dual is exposed at all, and
-- the magnitude histogram of the material-row duals -- bimodal (clean 0 vs >0)
-- means usable, a continuum means dust.
--
--   luajit tests/research/probe_phase1_dual.lua <dump>
io.stdout:setvbuf('no')
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local problem_dump = require "tests/problem_dump"

local PATH = assert(arg[1])
local fid = PATH:match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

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
        p:add_lower_limit_constraint("forcerec/" .. k, 1)
        p:add_subject_term(k, "forcerec/" .. k, 1)
    end
end
local function build(opts)
    opts = opts or {}
    return cp.create_problem("p1d", anchor, prob.normalized_lines, nil, {
        reachability_gating = false, deficit_seeding = false,
        catalyst_closure = false, surplus_sink_gating = false,
        recipe_epsilon = 2 ^ -10,
        hatch_exclude = opts.hatch, sink_exclude = opts.sink,
    })
end

local base = build()
local groups = placement.violation_groups(base)
local mat2base = placement.invert_groups(groups)

-- Close EVERY base: the maximally-infeasible Phase-I, where a certificate must exist.
local hatch, sink = placement.excludes(groups, {})
local p = build({ hatch = hatch, sink = sink })
local arts = placement.shape_phase1(p)
add_forcerec(p)
local st, v = harness.solve_to_completion(lp, p, { tolerance = 1e-7, iterate_limit = 1200 })
print(("p1d seed=%s st=%s"):format(fid, tostring(st)))
if st ~= "finished" or not v then os.exit(0) end

-- What does the solver actually hand back?
local fields = {}
for k in pairs(v) do fields[#fields + 1] = tostring(k) end
table.sort(fields)
print("  vars fields = { " .. table.concat(fields, ", ") .. " }")
if not v.y then
    print("  NO DUAL EXPOSED -- the Farkas route needs lp.solve to return y.")
    os.exit(0)
end

-- Primal artificial support (what the shipped oracle reads), for reference.
local total, support = placement.phase1_support(arts, v.x, 1e-12)
local mapped_rows = 0
for _, s in ipairs(support) do if mat2base[s.row] then mapped_rows = mapped_rows + 1 end end
print(("  primal: artificial total=%.6g   rows with art>1e-12: %d (mapped %d)")
    :format(total, #support, mapped_rows))

-- Dual magnitudes over MATERIAL rows (the ones a base could relax).
local mags = {}
local nrows = 0
for row in pairs(mat2base) do
    nrows = nrows + 1
    local yv = v.y[row]
    mags[#mags + 1] = math.abs(yv or 0)
end
table.sort(mags, function(a, b) return a > b end)
print(("  material rows = %d"):format(nrows))

local cuts = { 1e-1, 1e-2, 1e-3, 1e-4, 1e-6, 1e-9, 1e-12 }
print("  |supp(y)| at descending thresholds (a CONTINUUM here = dust = vacuous):")
for _, c in ipairs(cuts) do
    local n = 0
    for _, m in ipairs(mags) do if m > c then n = n + 1 end end
    print(("     |y| > %-8g : %5d / %d  (%.1f%%)"):format(c, n, nrows, 100 * n / math.max(nrows, 1)))
end
print("  largest 12 |y|: ")
local s = {}
for i = 1, math.min(12, #mags) do s[#s + 1] = ("%.3g"):format(mags[i]) end
print("     " .. table.concat(s, "  "))
