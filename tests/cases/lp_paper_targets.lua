-- create_problem.diagnose_paper_targets on hand-built solves.
--
-- A material target's |limit| row counts every import of the target material as
-- delivery, so "bring it in and let it out again" satisfies the row with no
-- recipe running. The diagnosis tells that paper delivery from a real one. The
-- essential norm's reaction to it is pinned end to end in
-- lp_essential_state_machine.lua; this file pins the reading itself, on the
-- cases a pump fixture does not reach cheaply: an import that IS used, a target
-- that is relaxed rather than met, and a bare fluid target spread over
-- temperature variants in fluid units.
--
-- The primal map is keyed by names no builder would produce, on purpose: the
-- diagnosis has to find the import / dump / relaxation variables by their class
-- and material, never by parsing a key.

local harness = require "tests/harness"
local create_problem = require "solver/create_problem"
local tn = require "manage/typed_name"
local fixture = require "tests/cases/fixture"

local item, line = fixture.item, fixture.line

local REL, ABS = 5e-4, 1e-6
-- create_problem's slot weight of a fluid: one solver unit is ten per second.
local FLUID_UNIT = 10

---@param list table[] { kind, typed value, amount in solver units } per variable
---@param rates table<string, number> machine rate by recipe name
---@return table<string, number> x
---@return table<string, Primal> primals
local function solve_of(list, rates)
    local x, primals = {}, {}
    for i, entry in ipairs(list) do
        local name = "v" .. i
        primals[name] = { kind = entry[1], material = tn.typed_name_to_variable_name(entry[2]) }
        x[name] = entry[3]
    end
    for recipe, rate in pairs(rates) do
        x[tn.typed_name_to_variable_name({ type = "recipe", name = recipe, quality = "normal" })] = rate
    end
    return x, primals
end

---@param set table<string, true>
---@return string[] keys Sorted.
local function sorted_keys(set)
    local keys = {}
    for key in pairs(set) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

---@param amount number
---@return Constraint
local function target_t(amount)
    return { type = "item", name = "T", quality = "normal",
        limit_type = "equal", limit_amount_per_second = amount }
end

local T = item("T", 1)

-- r_make: ore -> T          r_use: T -> gadget
local item_lines = {
    line("r_make", { item("T", 1) }, { item("ore", 1) }),
    line("r_use", { item("gadget", 1) }, { item("T", 1) }),
}

local cases = {}

table.insert(cases, {
    name = "paper target: the target brought in and let out again, with nothing running",
    run = function()
        local x, primals = solve_of({
            { "shortage_source", T, 1 },
            { "surplus_sink", T, 1 },
        }, { r_make = 0, r_use = 0 })
        local paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(table.concat(sorted_keys(paper), " "), "item/T/normal", "the paper target")
    end,
})

table.insert(cases, {
    name = "paper target: a made target and an import that is used up are both real",
    run = function()
        -- Made.
        local x, primals = solve_of({ { "surplus_sink", T, 1 } }, { r_make = 1, r_use = 0 })
        local paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "a target the recipes make")

        -- Imported and used: an input budget, or a loop's makeup.
        x, primals = solve_of({ { "shortage_source", T, 1 } }, { r_make = 0, r_use = 1 })
        paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "an import the recipes use")

        -- A raw input counts like any other import.
        x, primals = solve_of({ { "initial_source", T, 1 } }, { r_make = 0, r_use = 1 })
        paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "a raw draw the recipes use")

        -- Half made, half brought in and passed on: the passed-on half is paper.
        x, primals = solve_of({
            { "shortage_source", T, 0.5 },
            { "surplus_sink", T, 1 },
        }, { r_make = 0.5, r_use = 0 })
        paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(table.concat(sorted_keys(paper), " "), "item/T/normal", "half a paper target")
    end,
})

table.insert(cases, {
    name = "paper target: a relaxed target is short, not paper",
    run = function()
        -- 0.4 made, the other 0.6 given up through the target's own slack.
        local x, primals = solve_of({
            { "elastic", T, 0.6 },
            { "surplus_sink", T, 0.4 },
        }, { r_make = 0.4, r_use = 0 })
        local paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "what is claimed is what is made")

        -- The same plan claiming 0.7: 0.3 of it is an import passed straight on.
        x, primals = solve_of({
            { "elastic", T, 0.3 },
            { "shortage_source", T, 0.3 },
            { "surplus_sink", T, 0.7 },
        }, { r_make = 0.4, r_use = 0 })
        paper = create_problem.diagnose_paper_targets(x, primals, { target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(table.concat(sorted_keys(paper), " "), "item/T/normal", "claims more than it makes")

        -- An "upper" target's headroom reads the same way.
        x, primals = solve_of({
            { "headroom", T, 0.6 },
            { "surplus_sink", T, 0.4 },
        }, { r_make = 0.4, r_use = 0 })
        local upper = target_t(1)
        upper.limit_type = "upper"
        paper = create_problem.diagnose_paper_targets(x, primals, { upper }, item_lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "a cap that is not reached")
    end,
})

table.insert(cases, {
    name = "paper target: a bare fluid target covers every temperature variant, in fluid units",
    run = function()
        local hot = { type = "fluid", name = "steam", quality = "normal", amount_per_second = 60,
            minimum_temperature = 165, maximum_temperature = 165 }
        local any = { type = "fluid", name = "steam", quality = "normal", amount_per_second = 30,
            minimum_temperature = 100, maximum_temperature = 500 }
        local lines = {
            line("boiler", { hot }, { item("coal", 1) }),
            line("turbine", { item("spin", 1) }, { any }),
        }
        local bare = { type = "fluid", name = "steam", quality = "normal",
            limit_type = "equal", limit_amount_per_second = 100 }
        local hot_key, any_key = tn.typed_name_to_variable_name(hot), tn.typed_name_to_variable_name(any)

        -- 60/s made, and 4 units (40/s) of the hot variant brought in and used.
        local x, primals = solve_of({ { "shortage_source", hot, 4 } }, { boiler = 1, turbine = 0 })
        local paper = create_problem.diagnose_paper_targets(x, primals, { bare }, lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "60/s made + 40/s brought in and used")

        -- The same import let out again through the OTHER variant's dump: only
        -- the 60/s the boiler makes is real.
        x, primals = solve_of({
            { "shortage_source", hot, 4 },
            { "surplus_sink", any, 4 },
        }, { boiler = 1, turbine = 0 })
        paper = create_problem.diagnose_paper_targets(x, primals, { bare }, lines, REL, ABS)
        local expected = { hot_key, any_key }
        table.sort(expected)
        harness.assert_eq(table.concat(sorted_keys(paper), " "), table.concat(expected, " "), "both variants of the paper target")

        -- A target on one variant does not see the other variant's books.
        local one = { type = "fluid", name = "steam", quality = "normal",
            minimum_temperature = 165, maximum_temperature = 165,
            limit_type = "equal", limit_amount_per_second = 60 }
        paper = create_problem.diagnose_paper_targets(x, primals, { one }, lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "the hot variant alone is made in full")
        harness.assert_true(FLUID_UNIT * 4 + 60 == 100, "the fixture's arithmetic")
    end,
})

table.insert(cases, {
    name = "paper target: recipe targets and other materials are not read",
    run = function()
        local x, primals = solve_of({
            { "shortage_source", item("gadget", 1), 5 },
            { "surplus_sink", item("gadget", 1), 5 },
        }, { r_make = 1, r_use = 0 })
        local recipe_target = { type = "recipe", name = "r_use", quality = "normal",
            limit_type = "equal", limit_amount_per_second = 1 }
        local paper = create_problem.diagnose_paper_targets(x, primals, { recipe_target, target_t(1) }, item_lines, REL, ABS)
        harness.assert_eq(next(paper), nil, "an import of another material passed on is not a paper target")
    end,
})

return cases
