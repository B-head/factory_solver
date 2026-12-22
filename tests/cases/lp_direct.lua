-- Exercise the IPM solver against a hand-built Problem instance.
--
-- We bypass create_problem / NormalizedProductionLine here to isolate the
-- linear-programming layer from the recipe-graph translation layer. Failures
-- here mean the IPM math is broken; failures only in lp_short_loop.lua imply
-- the translation layer is the culprit.

local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local pg = require "solver/problem_generator"

local cases = {}

table.insert(cases, {
    name = "trivial 2-variable equality LP converges to the expected vertex",
    run = function()
        -- Minimize x1 + x2 subject to x1 + 2*x2 = 4, x1,x2 >= 0.
        -- The cost-minimizing solution is (x1, x2) = (0, 2). IPM stays
        -- interior so x1 won't reach 0 exactly — we check it's near.
        local problem = pg.new("trivial-equality")
        problem:add_objective("x1", 1, true)
        problem:add_objective("x2", 1, true)
        problem:add_equivalence_constraint("c1", 4)
        problem:add_subject_term("x1", "c1", 1)
        problem:add_subject_term("x2", "c1", 2)

        local state, vars, steps = harness.solve_to_completion(lp, problem,
            { tolerance = 1e-7, iterate_limit = 300 })

        harness.assert_eq(state, "finished", "solver_state")
        assert(vars, "packed variables returned")
        harness.assert_near(vars.x.x2, 2, 1e-3, "x2")
        harness.assert_near(vars.x.x1, 0, 1e-2, "x1")
        harness.assert_true(steps < 300, "converged within 300 iterations (took " .. steps .. ")")
    end,
})

table.insert(cases, {
    name = "feasible-region weighting prefers the cheaper variable",
    run = function()
        -- Minimize 10*x1 + x2 subject to x1 + x2 = 3, x_i >= 0.
        -- The cheap variable should absorb almost all of the budget.
        local problem = pg.new("cost-weighted")
        problem:add_objective("x1", 10, true)
        problem:add_objective("x2", 1, true)
        problem:add_equivalence_constraint("c1", 3)
        problem:add_subject_term("x1", "c1", 1)
        problem:add_subject_term("x2", "c1", 1)

        local state, vars = harness.solve_to_completion(lp, problem,
            { tolerance = 1e-7, iterate_limit = 300 })

        harness.assert_eq(state, "finished", "solver_state")
        assert(vars, "packed variables returned")
        harness.assert_near(vars.x.x2, 3, 1e-2, "x2 (cheap) absorbs the constraint")
        harness.assert_near(vars.x.x1, 0, 1e-2, "x1 (expensive) stays near zero")
    end,
})

table.insert(cases, {
    name = "pinned_gap: a variable held at the lower clamp by a huge reduced cost does not block the finish",
    run = function()
        -- min big*dear + cheap + 2*other   s.t.  dear + cheap = 1,  cheap/2 + other = 1.
        -- The optimum is cheap = 1, other = 0.5 and dear = 0, with a reduced
        -- cost of about `big` on dear. The iterate cannot take dear below the
        -- solver's 2^-52 clamp, so that pair's product stays at 2^-52 * big:
        -- 2.2e-4 here, 7e-5 as the mean over the three pairs, against a
        -- tolerance of 1e-7.
        local function build(pinned_gap)
            local problem = pg.new("pinned-gap")
            problem:add_objective("dear", 1e12, true)
            problem:add_objective("cheap", 1, true)
            problem:add_objective("other", 2, true)
            problem:add_equivalence_constraint("c1", 1)
            problem:add_subject_term("dear", "c1", 1)
            problem:add_subject_term("cheap", "c1", 1)
            problem:add_equivalence_constraint("c2", 1)
            problem:add_subject_term("cheap", "c2", 0.5)
            problem:add_subject_term("other", "c2", 1)
            problem.pinned_gap = pinned_gap
            return problem
        end

        -- The plain test never passes: the solve spends the whole budget on a
        -- point that stopped moving long before.
        local state, vars = harness.solve_to_completion(lp, build(nil),
            { tolerance = 1e-7, iterate_limit = 300 })
        harness.assert_eq(state, "unfinished", "solver_state without pinned_gap")
        harness.assert_eq(vars, nil, "an unfinished solve hands back no variables")

        -- Measured over the pairs that can still shrink, the same solve
        -- finishes, on the same optimum.
        local steps
        state, vars, steps = harness.solve_to_completion(lp, build(true),
            { tolerance = 1e-7, iterate_limit = 300 })
        harness.assert_eq(state, "finished", "solver_state with pinned_gap")
        assert(vars, "packed variables returned")
        harness.assert_true(steps < 60, "converged quickly (took " .. steps .. ")")
        harness.assert_near(vars.x.cheap, 1, 1e-6, "cheap")
        harness.assert_near(vars.x.other, 0.5, 1e-6, "other")
        harness.assert_near(vars.x.dear, 0, 1e-12, "dear")
    end,
})

table.insert(cases, {
    name = "pinned_gap: a solve with no pair on the clamp is unchanged, step for step",
    run = function()
        -- Nothing reaches the clamp before the plain test passes on a problem
        -- whose reduced costs stay near its costs, so the flag must change
        -- neither the path nor the answer.
        local function build(pinned_gap)
            local problem = pg.new("pinned-gap-idle")
            problem:add_objective("x1", 10, true)
            problem:add_objective("x2", 1, true)
            problem:add_objective("x3", 3, true)
            problem:add_equivalence_constraint("c1", 3)
            problem:add_subject_term("x1", "c1", 1)
            problem:add_subject_term("x2", "c1", 1)
            problem:add_equivalence_constraint("c2", 2)
            problem:add_subject_term("x2", "c2", 1)
            problem:add_subject_term("x3", "c2", 2)
            problem.pinned_gap = pinned_gap
            return problem
        end
        local state_a, vars_a, steps_a = harness.solve_to_completion(lp, build(nil),
            { tolerance = 1e-7, iterate_limit = 300 })
        local state_b, vars_b, steps_b = harness.solve_to_completion(lp, build(true),
            { tolerance = 1e-7, iterate_limit = 300 })
        harness.assert_eq(state_a, "finished", "plain solver_state")
        harness.assert_eq(state_b, "finished", "pinned_gap solver_state")
        assert(vars_a and vars_b, "packed variables returned")
        harness.assert_eq(steps_b, steps_a, "same number of iterations")
        for _, name in ipairs({ "x1", "x2", "x3" }) do
            harness.assert_eq(vars_b.x[name], vars_a.x[name], name .. " is bit-identical")
        end
    end,
})

return cases
