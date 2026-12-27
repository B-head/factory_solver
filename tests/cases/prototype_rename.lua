-- Unit coverage for manage/save.lua's M.follow_prototype_renames: the names a
-- solution keeps in storage follow a prototype rename (a JSON migration), which
-- on_configuration_changed reports in event.migrations. The renames used here
-- are Factorio 2.1's own (space-age/migrations/ore-melting.json).

local harness = require "tests/harness"
local save = require "manage/save"
local tn = require "manage/typed_name"

local MIGRATIONS = {
    recipe = { ["molten-iron"] = "iron-ore-melting", ["removed-recipe"] = "" },
    entity = { ["cargo-bay-extractor"] = "landing-pad-unloading-bay" },
}

---Run body(solution) on a force holding one solution, then restore `storage`.
---@param solution table
---@param body fun(solution: table)
local function with_solution(solution, body)
    local previous = _G.storage
    _G.storage = { forces = { [1] = { solutions = { s = solution } } } }
    local ok, err = pcall(body, solution)
    _G.storage = previous
    if not ok then error(err, 0) end
end

---@param recipe_name string
---@return table
local function make_line(recipe_name)
    return {
        recipe_typed_name = tn.create_typed_name("recipe", recipe_name),
        machine_typed_name = tn.create_typed_name("machine", "cargo-bay-extractor"),
        module_typed_names = {},
        affected_by_beacons = {},
    }
end

local cases = {}

table.insert(cases, {
    name = "a renamed recipe is followed in lines and constraints, other kinds of the same name are not",
    run = function()
        with_solution({
            production_lines = { make_line("molten-iron") },
            constraints = {
                tn.create_typed_name("recipe", "molten-iron"),
                tn.create_typed_name("fluid", "molten-iron"),
            },
            quantity_of_machines_required = {},
        }, function(solution)
            save.follow_prototype_renames(1, MIGRATIONS)
            harness.assert_eq(solution.production_lines[1].recipe_typed_name.name, "iron-ore-melting", "line recipe")
            harness.assert_eq(solution.production_lines[1].machine_typed_name.name, "landing-pad-unloading-bay", "line machine")
            harness.assert_eq(solution.constraints[1].name, "iron-ore-melting", "recipe constraint")
            harness.assert_eq(solution.constraints[2].name, "molten-iron", "fluid constraint")
        end)
    end,
})

table.insert(cases, {
    name = "the machine counts move to the new recipe name",
    run = function()
        local old_key = tn.typed_name_to_variable_name(tn.create_typed_name("recipe", "molten-iron"))
        local new_key = tn.typed_name_to_variable_name(tn.create_typed_name("recipe", "iron-ore-melting"))
        with_solution({
            production_lines = { make_line("molten-iron"), make_line("iron-plate") },
            constraints = {},
            quantity_of_machines_required = { [old_key] = 3, other = 5 },
        }, function(solution)
            save.follow_prototype_renames(1, MIGRATIONS)
            harness.assert_eq(solution.quantity_of_machines_required[new_key], 3, "moved count")
            harness.assert_eq(solution.quantity_of_machines_required[old_key], nil, "old key")
            harness.assert_eq(solution.quantity_of_machines_required.other, 5, "untouched count")
        end)
    end,
})

table.insert(cases, {
    name = "a removed prototype keeps its name",
    run = function()
        with_solution({
            production_lines = { make_line("removed-recipe") },
            constraints = {},
            quantity_of_machines_required = {},
        }, function(solution)
            save.follow_prototype_renames(1, MIGRATIONS)
            harness.assert_eq(solution.production_lines[1].recipe_typed_name.name, "removed-recipe", "line recipe")
        end)
    end,
})

return cases
