-- manage/external_recipes.lua: a solution that still holds the "External source"
-- and "External sink" recipes of versions up to 0.8.2 is moved to the allowances.
-- Pins what becomes of the lines, of the limits on them, and of the solutions
-- that must be left alone. The same with real prototypes, through the migration
-- on_configuration_changed runs: the smoke fixture migration_external_recipes.

local harness = require "tests/harness"
local external_recipes = require "manage/external_recipes"
local pre_solve = require "manage/pre_solve"
local save = require "manage/save"
local tn = require "manage/typed_name"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local cases = {}

---@param name string
---@return TypedName
local function typed(name) return tn.create_typed_name("item", name) end

---@param name string
---@param low number?
---@param high number?
---@return TypedName
local function fluid(name, low, high) return tn.create_typed_name("fluid", name, nil, low, high or low) end

---@param name string
---@param low number
---@param high number
---@param amount number
local function steam(name, low, high, amount)
    return { type = "fluid", name = name, quality = "normal", amount_per_second = amount,
        minimum_temperature = low, maximum_temperature = high }
end

---@param name string
---@param limit_type LimitType
---@param amount number
---@return Constraint
local function limit_on(typed_name, limit_type, amount)
    return { type = typed_name.type, name = typed_name.name, quality = typed_name.quality,
        minimum_temperature = typed_name.minimum_temperature, maximum_temperature = typed_name.maximum_temperature,
        limit_type = limit_type, limit_amount_per_second = amount }
end

---@param name string
---@return TypedName
local function external(name) return tn.create_typed_name("virtual_recipe", name) end

---@param lines NormalizedProductionLine[] The lines that stay.
---@param externals table<string, number> Removed recipe name -> its flow in the old plan.
---@param counts table<string, number> Recipe name -> machines in the old plan.
---@param constraints Constraint[]
---@return Solution
local function old_solution(lines, externals, counts, constraints)
    local machines, production_lines = {}, {}
    for _, n in ipairs(lines) do
        production_lines[#production_lines + 1] = { recipe_typed_name = n.recipe_typed_name, normalized = n }
        machines[tn.typed_name_to_variable_name(n.recipe_typed_name)] = counts[n.recipe_typed_name.name]
    end
    for name, flow in pairs(externals) do
        production_lines[#production_lines + 1] = { recipe_typed_name = external(name) }
        machines[tn.typed_name_to_variable_name(external(name))] = flow
    end
    ---@diagnostic disable-next-line: missing-fields
    return { name = "old", constraints = constraints, production_lines = production_lines,
        quantity_of_machines_required = machines, solver_state = "finished" }
end

---Migrate with the production-line normalizer (prototype reads) handing back the
---normalized lines the solution was built from.
---@param solution Solution
---@return boolean changed
local function migrate(solution)
    local original = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function(production_lines)
        local normalized = {}
        for i, production_line in ipairs(production_lines) do
            normalized[i] = assert(production_line.normalized, "a removed recipe reached the normalizer")
        end
        return normalized
    end
    local ok, result = pcall(external_recipes.migrate_solution, solution)
    pre_solve.to_normalized_production_lines = original
    if not ok then error(result, 0) end
    return result
end

---@param list TypedName[]?
---@return string
local function names(list)
    local keys = {}
    for i, typed_name in ipairs(list or {}) do keys[i] = tn.typed_name_to_variable_name(typed_name) end
    return table.concat(keys, " ")
end

---@param constraints Constraint[]
---@return string
local function limits(constraints)
    local parts = {}
    for i, c in ipairs(constraints) do
        parts[i] = string.format("%s %s %g", tn.typed_name_to_variable_name(c), c.limit_type, c.limit_amount_per_second)
    end
    return table.concat(parts, "; ")
end

-- ore -> plate -> gear: the plate is made by one line and taken by another.
local function gear_lines()
    return {
        line("plate", { item("plate", 1) }, { item("ore", 1) }),
        line("gear", { item("gear", 1) }, { item("plate", 2) }),
    }
end

table.insert(cases, {
    name = "the names of the removed recipes are read, others are not",
    run = function()
        local function read(name, quality)
            local result = external_recipes.parse(tn.create_typed_name("virtual_recipe", name, quality))
            return result and (result.is_source and "source " or "sink ")
                .. tn.typed_name_to_variable_name(result.material) or "none"
        end
        harness.assert_eq(read("<source>item/iron-plate"), "source item/iron-plate/normal", "item source")
        harness.assert_eq(read("<sink>item/iron-plate", "rare"), "sink item/iron-plate/rare", "the quality of the line")
        harness.assert_eq(read("<source>fluid/steam@165"), "source fluid/steam@[165,165]", "fluid source")
        harness.assert_eq(read("<source>fluid/cold@-60.5"), "source fluid/cold@[-60.5,-60.5]", "below zero")
        harness.assert_eq(read("<sink>fluid/steam@[15,1e+07]"), "sink fluid/steam@[15,1e+07]", "fluid sink")
        harness.assert_eq(read("<source><heat>"), "source virtual_material/<heat>/normal", "heat")
        harness.assert_eq(read("<spoil>fish"), "none", "another virtual recipe")
        harness.assert_eq(read("<mine>item/x"), "none", "another class")
        harness.assert_eq(external_recipes.parse(typed("<source>item/x")), nil, "not a virtual recipe")
    end,
})

table.insert(cases, {
    name = "a solution without them is left alone",
    run = function()
        local solution = old_solution(gear_lines(), {}, { plate = 2, gear = 1 }, { limit_on(typed("gear"), "equal", 1) })
        local lines, constraints = solution.production_lines, solution.constraints
        harness.assert_eq(migrate(solution), false, "changed")
        harness.assert_eq(solution.production_lines, lines, "the lines table")
        harness.assert_eq(solution.constraints, constraints, "the constraints table")
        harness.assert_eq(solution.solver_state, "finished", "solver_state")
        harness.assert_eq(solution.purchase_allowed, nil, "purchase_allowed")
    end,
})

table.insert(cases, {
    name = "lines become allowances only where the factory makes and takes the material",
    run = function()
        local solution = old_solution(gear_lines(), {
            ["<source>item/plate"] = 1, ["<sink>item/plate"] = 0.5,
            ["<source>item/ore"] = 1, ["<sink>item/gear"] = 1, ["<source>item/unused"] = 0,
        }, { plate = 1.5, gear = 1 }, { limit_on(typed("gear"), "equal", 1) })
        harness.assert_eq(migrate(solution), true, "changed")
        harness.assert_eq(#solution.production_lines, 2, "production lines")
        harness.assert_eq(names(solution.purchase_allowed), "item/plate/normal", "purchase_allowed")
        harness.assert_eq(names(solution.surplus_allowed), "item/plate/normal", "surplus_allowed")
        harness.assert_eq(limits(solution.constraints), "item/gear/normal equal 1", "constraints")
        harness.assert_eq(solution.solver_state, "ready", "solver_state")
        for key in pairs(solution.quantity_of_machines_required) do
            harness.assert_true(not key:find("<source>", 1, true) and not key:find("<sink>", 1, true),
                "a machine count is left: " .. key)
        end
        harness.assert_eq(migrate(solution), false, "a second run changes nothing")
    end,
})

table.insert(cases, {
    name = "what the player allowed already is kept and not doubled",
    run = function()
        local solution = old_solution(gear_lines(), { ["<source>item/plate"] = 1 }, { plate = 1, gear = 1 }, {})
        solution.purchase_allowed = { typed("other"), typed("plate") }
        migrate(solution)
        harness.assert_eq(names(solution.purchase_allowed), "item/other/normal item/plate/normal", "purchase_allowed")
    end,
})

table.insert(cases, {
    name = "a fluid is allowed at the temperatures it is made at",
    run = function()
        -- Two boilers; the engine takes steam up to 200 degrees only.
        local function lines()
            return {
                line("cool", { steam("steam", 165, 165, 1) }, { item("coal", 1) }),
                line("hot", { steam("steam", 500, 500, 1) }, { item("coal", 1) }),
                line("engine", { item("work", 1) }, { steam("steam", 15, 200, 1) }),
            }
        end
        -- The source is at another temperature than the boiler, but both feed
        -- the engine: buying the boiler's stands in for it.
        local solution = old_solution(lines(), { ["<source>fluid/steam@100"] = 1 }, {}, {})
        migrate(solution)
        harness.assert_eq(names(solution.purchase_allowed), "fluid/steam@[165,165]", "purchase_allowed")

        -- Too hot for the engine: it supplied nothing here.
        solution = old_solution(lines(), { ["<source>fluid/steam@500"] = 1 }, {}, {})
        migrate(solution)
        harness.assert_eq(solution.purchase_allowed, nil, "purchase_allowed at 500")

        -- The hot steam has no taker, so it leaves without being allowed to.
        solution = old_solution(lines(), { ["<sink>fluid/steam@[15,1000]"] = 1 }, {}, {})
        migrate(solution)
        harness.assert_eq(names(solution.surplus_allowed), "fluid/steam@[165,165]", "surplus_allowed")
    end,
})

table.insert(cases, {
    name = "a limit moves to the material and counts what the factory made and used besides",
    run = function()
        -- 3 plates made, 2 used for the gear, 1 let out.
        local solution = old_solution(gear_lines(), { ["<sink>item/plate"] = 1 }, { plate = 3, gear = 1 },
            { limit_on(external("<sink>item/plate"), "equal", 1), limit_on(typed("gear"), "equal", 1) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "item/plate/normal equal 3; item/gear/normal equal 1", "sink")

        -- 1.5 plates made, 0.5 brought in.
        solution = old_solution(gear_lines(), { ["<source>item/plate"] = 0.5 }, { plate = 1.5, gear = 1 },
            { limit_on(external("<source>item/plate"), "upper", 0.5) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "item/plate/normal upper 2", "source")
        harness.assert_eq(names(solution.purchase_allowed), "item/plate/normal", "purchase_allowed")

        -- Nothing makes the ore: what came in is all there is.
        solution = old_solution(gear_lines(), { ["<source>item/ore"] = 4 }, { plate = 4, gear = 2 },
            { limit_on(external("<source>item/ore"), "upper", 5) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "item/ore/normal upper 5", "raw input")

        -- Nothing takes the gear.
        solution = old_solution(gear_lines(), { ["<sink>item/gear"] = 2 }, { plate = 4, gear = 2 },
            { limit_on(external("<sink>item/gear"), "lower", 2) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "item/gear/normal lower 2", "end product")

    end,
})

table.insert(cases, {
    name = "without a plan a cap never holds back what the factory makes for itself",
    run = function()
        ---@param constraints Constraint[]
        local function converted(constraints)
            local solution = old_solution(gear_lines(),
                { ["<sink>item/plate"] = 1, ["<source>item/plate"] = 1, ["<source>item/ore"] = 1 }, {}, constraints)
            solution.quantity_of_machines_required = {}
            migrate(solution)
            harness.assert_eq(names(solution.surplus_allowed), "item/plate/normal", "surplus_allowed")
            return limits(solution.constraints)
        end
        local gear = limit_on(typed("gear"), "equal", 1)
        local plate_sink, plate_source = external("<sink>item/plate"), external("<source>item/plate")

        -- One gear takes two plates: one plate in all would halve it.
        harness.assert_eq(converted({ gear, limit_on(plate_sink, "upper", 1) }), "item/gear/normal equal 1", "sink")
        harness.assert_eq(converted({ limit_on(plate_source, "equal", 1), gear }), "item/gear/normal equal 1", "source")
        harness.assert_eq(converted({ gear, limit_on(plate_sink, "lower", 1) }),
            "item/gear/normal equal 1; item/plate/normal lower 1", "at least")
        -- What nothing makes is all brought in, plan or not.
        harness.assert_eq(converted({ limit_on(external("<source>item/ore"), "upper", 4), limit_on(plate_sink, "upper", 1) }),
            "item/ore/normal upper 4", "raw input")
        harness.assert_eq(converted({ limit_on(plate_sink, "upper", 1) }), "item/plate/normal upper 1", "the only limit")
    end,
})

table.insert(cases, {
    name = "a limit of zero shut the recipe, so nothing is allowed",
    run = function()
        local solution = old_solution(gear_lines(), { ["<source>item/plate"] = 0, ["<sink>item/plate"] = 0,
                ["<source>item/ore"] = 0 }, { plate = 2, gear = 1 },
            { limit_on(external("<source>item/plate"), "upper", 0), limit_on(external("<sink>item/plate"), "equal", 0),
                limit_on(external("<source>item/ore"), "upper", 0) })
        migrate(solution)
        harness.assert_eq(solution.purchase_allowed, nil, "purchase_allowed")
        harness.assert_eq(solution.surplus_allowed, nil, "surplus_allowed")
        -- No line makes the ore, so only a limit keeps it from being bought.
        harness.assert_eq(limits(solution.constraints), "item/ore/normal upper 0", "constraints")
    end,
})

table.insert(cases, {
    name = "a limit gives way to the one its material has, and goes with its line",
    run = function()
        local solution = old_solution(gear_lines(), { ["<source>item/ore"] = 2 }, { plate = 2, gear = 1 },
            { limit_on(external("<source>item/ore"), "upper", 9), limit_on(typed("ore"), "upper", 2),
                limit_on(external("<sink>item/plate"), "lower", 1) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "item/ore/normal upper 2", "constraints")
    end,
})

table.insert(cases, {
    name = "a limit on a fluid several lines take is one on the fluid as a whole",
    run = function()
        local solution = old_solution({
            line("a", { item("x", 1) }, { steam("steam", 15, 200, 1) }),
            line("b", { item("y", 1) }, { steam("steam", 15, 1000, 1) }),
        }, { ["<source>fluid/steam@165"] = 2 }, { a = 1, b = 1 },
            { limit_on(external("<source>fluid/steam@165"), "lower", 2) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "fluid/steam lower 2", "constraints")
        harness.assert_eq(solution.constraints[1].minimum_temperature, nil, "no temperature")

        solution = old_solution({ line("a", { item("x", 1) }, { steam("steam", 15, 200, 1) }) },
            { ["<source>fluid/steam@165"] = 1 }, { a = 1 },
            { limit_on(external("<source>fluid/steam@165"), "lower", 1) })
        migrate(solution)
        harness.assert_eq(limits(solution.constraints), "fluid/steam@[15,200] lower 1", "one line")
    end,
})

table.insert(cases, {
    name = "a frozen solution stays frozen",
    run = function()
        local solution = old_solution(gear_lines(), { ["<source>item/ore"] = 2 }, { plate = 2, gear = 1 }, {})
        solution.solver_state = "freeze"
        migrate(solution)
        harness.assert_eq(solution.solver_state, "freeze", "solver_state")
        harness.assert_eq(solution.quantity_of_machines_required["recipe/plate/normal"], 2, "a count of a kept line")
    end,
})

table.insert(cases, {
    name = "a renamed material is followed inside the recipe's name",
    run = function()
        local migrations = { item = { old = "new" }, fluid = { old = "new" } }
        local function follow(name)
            local typed_name = external(name)
            external_recipes.follow_prototype_rename(typed_name, migrations)
            return typed_name.name
        end
        harness.assert_eq(follow("<source>item/old"), "<source>item/new", "item")
        harness.assert_eq(follow("<sink>fluid/old@[15,100]"), "<sink>fluid/new@[15,100]", "fluid")
        harness.assert_eq(follow("<source>item/older"), "<source>item/older", "another item")
        harness.assert_eq(follow("<spoil>old"), "<spoil>old", "another recipe")
    end,
})

table.insert(cases, {
    name = "an imported share string is converted as well, and says so",
    run = function()
        local solutions = {}
        local payload = { name = "shared", constraints = {}, production_lines = {
            { recipe_typed_name = external("<source>item/ore") } } }
        local name, had_external_recipes = save.import_solution(solutions, payload)
        harness.assert_eq(had_external_recipes, true, "had_external_recipes")
        harness.assert_eq(#solutions[name].production_lines, 0, "production lines")

        local _, count = save.import_solutions(solutions, { payload,
            { name = "plain", constraints = {}, production_lines = {} } })
        harness.assert_eq(count, 1, "external_solution_count")
    end,
})

return cases
