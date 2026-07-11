---@diagnostic disable: undefined-global
-- Taxonomy fixtures for "which elastic-necessity questions need an LP":
-- every case builds a small chain, closes a set of violation groups (default
-- ALL), then asks the SAME feasibility question two ways --
--   static  = tests/research/lpneed_static.lua (tier 1 propagation /
--             tier 2 elimination / tier 3 undecided-needs-LP)
--   oracle  = full Phase-I (shape_phase1 + forcerec floors)
-- and checks the static verdict against both the oracle and the predicted
-- tier. The taxonomy the cases pin:
--   tier 1 (propagation, no LP):  same-start / same-end parallel paths,
--     rigid ratio match/mismatch (fixture c and its matching twin), rigid
--     vent chains, loss loops, solo-close contexts (open groups cut rigid
--     coupling).
--   tier 2 (elimination + 1-DOF interval, no LP):  a mixing node -- two
--     producers at different ratios feeding one rigid consumer; verdict is
--     "is the demanded ratio inside the producible interval".
--   tier 3 (needs LP):  residual nullity >= 2 -- shared absorbers over >= 3
--     materials, where the verdict is a cone-membership question; the pair
--     d1/d2 has IDENTICAL structure and only the junction's output ratio
--     decides, so no propagation/interval rule can split them.
--   run:  lua tests/research/probe_lpneed_fixture.lua
require "tests/headless_env"
local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local placement = require "solver/placement"
local lpneed = require "tests/research/lpneed_static"

local function it(name, amount)
    return { type = "item", name = name, quality = "normal", amount_per_second = amount }
end
local function line(recipe, products, ingredients)
    return {
        recipe_typed_name = { type = "recipe", name = recipe, quality = "normal" },
        products = products, ingredients = ingredients,
        power_per_second = 0, pollution_per_second = 0,
    }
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

local npass, nfail = 0, 0

---@param label string
---@param target string target item name (anchor, lower >= 0)
---@param lines NormalizedProductionLine[]
---@param expect {verdict: string, tier: integer, oracle: string}
---@param close_only string[]? base materials to close (default: all groups)
local function run(label, target, lines, expect, close_only)
    local constraints = {
        { type = "item", name = target, quality = "normal",
            limit_type = "lower", limit_amount_per_second = 0 },
    }
    local function build(hatch, sink)
        return cp.create_problem(label, constraints, lines, nil, {
            reachability_gating = false, deficit_seeding = false,
            catalyst_closure = false, surplus_sink_gating = false,
            recipe_epsilon = 2 ^ -10,
            hatch_exclude = hatch, sink_exclude = sink,
        })
    end
    local open = build()
    local groups = placement.violation_groups(open)
    local placed = {}
    if close_only then
        for base in pairs(groups) do placed[base] = true end
        for _, base in ipairs(close_only) do placed[base] = nil end
    end
    local hatch, sink = placement.excludes(groups, placed)

    -- static
    local sprob = build(hatch, sink)
    add_forcerec(sprob)
    local res = lpneed.decide(sprob)

    -- oracle
    local oprob = build(hatch, sink)
    local arts = placement.shape_phase1(oprob)
    add_forcerec(oprob)
    local st, v = harness.solve_to_completion(lp, oprob, { tolerance = 1e-7, iterate_limit = 600 })
    local oracle = "stuck"
    if st == "finished" and v then
        local total = placement.phase1_support(arts, v.x, 1e-7)
        oracle = total <= 1e-6 and "feasible" or "infeasible"
    end

    local ok = res.verdict == expect.verdict and res.tier == expect.tier and oracle == expect.oracle
    -- soundness: a decided static verdict must match the oracle
    local sound = res.verdict == "undecided" or res.verdict == oracle
    if ok and sound then npass = npass + 1 else nfail = nfail + 1 end
    io.write(("%-20s %s static=%-10s tier%d (%s%s) oracle=%-10s expect=%s/t%d/%s%s\n"):format(
        label, (ok and sound) and "PASS" or "FAIL",
        res.verdict, res.tier, res.reason,
        res.nullity and (",k=" .. res.nullity .. ",m=" .. (res.res_rows or -1) .. ",v=" .. (res.res_vars or -1)) or "",
        oracle, expect.verdict, expect.tier, expect.oracle,
        sound and "" or "  ** UNSOUND **"))
end

-- ---- tier 1: propagation decides ----
run("a_same_start", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_sx", { it("X", 1) }, { it("A", 1) }),
    line("r_sy", { it("Y", 1) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 2) }),
}, { verdict = "feasible", tier = 1, oracle = "feasible" })

run("b_same_end", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_split", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_xb", { it("B", 1) }, { it("X", 1) }),
    line("r_yb", { it("B", 1) }, { it("Y", 1) }),
}, { verdict = "feasible", tier = 1, oracle = "feasible" })

local c_lines = {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_split", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 2) }),
}
run("c_rigid_mismatch", "B", c_lines,
    { verdict = "infeasible", tier = 1, oracle = "infeasible" })

run("c2_rigid_match", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_split", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 1) }),
}, { verdict = "feasible", tier = 1, oracle = "feasible" })

-- solo-close context: only Y closed, X / A stay open -> their elastics cut
-- the rigid coupling and the mismatch is absorbable.
run("c3_solo_Y", "B", c_lines,
    { verdict = "feasible", tier = 1, oracle = "feasible" },
    { "item/Y/normal" })

run("v1_vent_surplus", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_split", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 0.5) }),
    line("r_vent", { it("W", 1) }, { it("Y", 1) }),
}, { verdict = "feasible", tier = 1, oracle = "feasible" })

run("v2_vent_wrong_side", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_split", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 2) }),
    line("r_vent", { it("W", 1) }, { it("Y", 1) }),
}, { verdict = "infeasible", tier = 1, oracle = "infeasible" })

run("l1_loss_loop", "P", {
    line("r_use", { it("P", 1), it("spent", 1) }, { it("cell", 1) }),
    line("r_rep", { it("cell", 0.8) }, { it("spent", 1) }),
}, { verdict = "infeasible", tier = 1, oracle = "infeasible" })

-- ---- tier 2: elimination + 1-DOF interval decides ----
run("m1_mix_inside", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_p1", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_p2", { it("X", 1), it("Y", 3) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 2) }),
}, { verdict = "feasible", tier = 2, oracle = "feasible" })

run("m2_mix_outside", "B", {
    line("r_a", { it("A", 1) }, { it("raw", 1) }),
    line("r_p1", { it("X", 1), it("Y", 1) }, { it("A", 1) }),
    line("r_p2", { it("X", 1), it("Y", 3) }, { it("A", 1) }),
    line("r_join", { it("B", 1) }, { it("X", 1), it("Y", 4) }),
}, { verdict = "infeasible", tier = 2, oracle = "infeasible" })

-- ---- tier 3: cone membership, LP required ----
-- Identical structure, only the junction's output ratio differs; supply
-- (1,1,1) sits inside cone{(1,1,0),(0,1,1),(1,0,1),(2,1,1)}, supply (4,1,1)
-- outside (max Y1 is 2 per unit Y2=Y3). Static must say undecided on BOTH.
local function d_lines(a1)
    return {
        line("r_a", { it("A", 1) }, { it("raw", 1) }),
        line("r_j", { it("Y1", a1), it("Y2", 1), it("Y3", 1) }, { it("A", 1) }),
        line("v1", { it("W1", 1) }, { it("Y1", 1), it("Y2", 1) }),
        line("v2", { it("W2", 1) }, { it("Y2", 1), it("Y3", 1) }),
        line("v3", { it("W3", 1) }, { it("Y1", 1), it("Y3", 1) }),
        line("v4", { it("W4", 1) }, { it("Y1", 2), it("Y2", 1), it("Y3", 1) }),
    }
end
run("d1_cone_inside", "W4", d_lines(1),
    { verdict = "undecided", tier = 3, oracle = "feasible" })
run("d2_cone_outside", "W4", d_lines(4),
    { verdict = "undecided", tier = 3, oracle = "infeasible" })

io.write(("\n%d pass, %d fail\n"):format(npass, nfail))
