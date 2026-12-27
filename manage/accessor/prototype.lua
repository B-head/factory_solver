-- Prototype catalog queries: turning a category / recipe / fuel name into the
-- sorted list of machines, fuels, modules, beacons, or fluidbox filters that
-- back it, plus the hidden / unresearched predicates the pickers decorate with.
-- Pure read-side lookups over `prototypes` (no energy / quality math). Part of
-- the manage/accessor.lua family; reached through the accessor facade.

local fs_util = require "fs_util"
local tn = require "manage/typed_name"

local M = {}

---comment
---@param categories { [string]: true }
---@return string
function M.join_categories(categories)
    local name_list = {}
    for name, _ in pairs(categories) do
        table.insert(name_list, name)
    end

    table.sort(name_list)
    return table.concat(name_list, "|")
end

---comment
---@param name string?
---@return LuaItemPrototype?
function M.get_module(name)
    if not name then
        return nil
    end

    local module = prototypes.item[name]
    if not module then
        return nil
    elseif module.type ~= "module" then
        return nil
    else
        return module
    end
end

---comment
---@param name string?
---@return LuaEntityPrototype?
function M.get_beacon(name)
    if not name then
        return nil
    end

    local beacon = prototypes.entity[name]
    if not beacon then
        return nil
    elseif beacon.type ~= "beacon" then
        return nil
    else
        return beacon
    end
end

---comment
---@param category_name string
---@return LuaEntityPrototype[]
function M.get_machines_in_category(category_name)
    local machines = prototypes.get_entity_filtered {
        { filter = "crafting-category", crafting_category = category_name },
    }
    machines = fs_util.sort_prototypes(fs_util.to_list(machines))
    return machines
end

---Plural of get_machines_in_category: the union of machines across every
---category in `categories`. The engine ORs multiple filter entries of the same
---filter type together, so one call with N `crafting-category` entries already
---returns the union -- mirrors the idiom manage/virtual.lua's
---create_rocket_silo_virtual uses for a rocket silo's multiple
---crafting_categories (N `{filter="category", ...}` entries into one
---get_recipe_filtered call).
---@param categories string[]
---@return LuaEntityPrototype[]
function M.get_machines_in_categories(categories)
    local filters = {}
    for _, name in ipairs(categories) do
        filters[#filters + 1] = { filter = "crafting-category", crafting_category = name }
    end
    local machines = prototypes.get_entity_filtered(filters)
    machines = fs_util.sort_prototypes(fs_util.to_list(machines))
    return machines
end

---Normalize a real recipe's crafting categories into a canonical, sorted,
---deduplicated array. Feature-detects the engine's field shape: 2.1+ exposes
---`.categories` (array, OR/union semantics against a machine's
---crafting_categories, replacing the singular `.category`); 2.0 exposes a
---singular `.category` plus an optional `.additional_categories` (array,
---2.0.49+ -- unused by vanilla/SA/pyanodon as of the 2.1 beta but already
---live). Both probes go through pcall: indexing a key a LuaRecipePrototype /
---LuaRecipe doesn't have at all (not merely nil-valued) throws rather than
---returning nil (confirmed on real Factorio 2.0.77 -- `.categories` errors
---"LuaRecipePrototype doesn't contain key categories"), so a plain `if
---recipe.categories then` would crash on 2.0 instead of falling through.
---Sorting makes the result a canonical set: safe to use as a
---`table.concat(cats, "|")` cache/preset key regardless of declaration order,
---and independent of Lua's pairs() iteration order (relevant for the headless
---suite's per-process hash-seed nondeterminism -- see CLAUDE.md).
---@param recipe LuaRecipePrototype | LuaRecipe
---@return string[]
function M.recipe_categories(recipe)
    local cats
    local ok, categories_field = pcall(function() return recipe.categories end)
    if ok and categories_field then
        cats = {}
        for _, name in ipairs(categories_field) do
            cats[#cats + 1] = name
        end
    else
        cats = { recipe.category }
        local additional_ok, additional_field = pcall(function() return recipe.additional_categories end)
        if additional_ok and additional_field then
            for _, name in ipairs(additional_field) do
                cats[#cats + 1] = name
            end
        end
    end

    table.sort(cats)
    -- Dedupe adjacent equal entries: categories can't repeat within `.categories`
    -- / `.additional_categories` alone, but `.category` could in theory coincide
    -- with an `.additional_categories` entry.
    local deduped = {}
    for i, name in ipairs(cats) do
        if cats[i - 1] ~= name then
            deduped[#deduped + 1] = name
        end
    end
    return deduped
end

---Normalize a `LuaEntityPrototype.fixed_recipe` read to a `LuaRecipePrototype`,
---absorbing the engine's return-type change across versions: 2.0 returns a
---plain recipe-name string (or nil for no lock); 2.1 returns the
---`LuaRecipePrototype` object directly (or nil). No pcall is needed --
---`type(x)` never throws, and reading `.fixed_recipe` itself is always valid on
---a crafting-machine prototype in every supported engine version; only the
---VALUE's Lua type varies. Callers that just need the name for a string
---comparison can do `acc.resolve_fixed_recipe(x).name` (guard nil first).
---@param fixed_recipe LuaRecipePrototype|string|nil
---@return LuaRecipePrototype?
function M.resolve_fixed_recipe(fixed_recipe)
    if fixed_recipe == nil then return nil end
    if type(fixed_recipe) == "string" then return prototypes.recipe[fixed_recipe] end
    return fixed_recipe
end

---A crafting machine's engine-side `fixed_recipe` locks it to exactly one
---recipe; an unset (nil) lock means it can run any recipe in its categories.
---Reading `.fixed_recipe` is safe here because every caller passes a crafting
---machine (the `crafting-category` entity filter guarantees the subtype, and it
---reads back as nil on a machine without a lock). Routed through
---resolve_fixed_recipe so the comparison holds whether the engine returns the
---lock as a name string (2.0) or a LuaRecipePrototype (2.1).
---@param machine LuaEntityPrototype
---@param recipe_name string
---@return boolean
function M.machine_allows_recipe(machine, recipe_name)
    local fixed = M.resolve_fixed_recipe(machine.fixed_recipe)
    return fixed == nil or fixed.name == recipe_name
end

---Count of a recipe's *item* ingredients. Fluids are excluded because the engine's
---`ingredient_count` cap only counts item ingredients (see machine_within_ingredient_count).
---@param recipe LuaRecipePrototype
---@return integer
function M.count_item_ingredients(recipe)
    local n = 0
    for _, ingredient in ipairs(recipe.ingredients) do
        if ingredient.type == "item" then
            n = n + 1
        end
    end
    return n
end

---A crafting machine accepts at most `ingredient_count` *item* ingredients; fluids
---are exempt ("This only counts item ingredients, not fluid ingredients!"), so a
---2-slot machine still crafts a 2-item + 1-fluid recipe. A nil cap (a non-crafting
---prototype, never reached here) or the 65535 data-stage default both mean
---unlimited. Reading `.ingredient_count` is safe for the same reason
---`machine_allows_recipe` reads `.fixed_recipe`: every caller passes a crafting
---machine (the `crafting-category` filter / category preset guarantees the subtype).
---@param machine LuaEntityPrototype
---@param recipe LuaRecipePrototype
---@return boolean
function M.machine_within_ingredient_count(machine, recipe)
    local cap = machine.ingredient_count
    return cap == nil or M.count_item_ingredients(recipe) <= cap
end

---Machines in a category usable as a *category-wide* default: those without a
---`fixed_recipe` lock. A fixed-recipe machine is recipe-specific and is offered
---only through `get_machines_for_recipe` for its own recipe, never as a category
---preset. Input is already sorted, so rebuild the sequence by hand rather than
---re-filtering and re-sorting.
---@param category_name string
---@return LuaEntityPrototype[]
function M.get_general_machines_in_category(category_name)
    local ret = {}
    for _, machine in ipairs(M.get_machines_in_category(category_name)) do
        if M.resolve_fixed_recipe(machine.fixed_recipe) == nil then
            ret[#ret + 1] = machine
        end
    end
    return ret
end

---Plural of get_general_machines_in_category: general (lock-free) machines
---across the union of `categories`. Used as a category-combination-wide
---default machine set (manage/preset.lua machine_preset_tiers).
---@param categories string[]
---@return LuaEntityPrototype[]
function M.get_general_machines_in_categories(categories)
    local ret = {}
    for _, machine in ipairs(M.get_machines_in_categories(categories)) do
        if M.resolve_fixed_recipe(machine.fixed_recipe) == nil then
            ret[#ret + 1] = machine
        end
    end
    return ret
end

---comment
---@param category_name string
---@return LuaEntityPrototype[]
function M.get_machines_in_resource_category(category_name)
    local machines = prototypes.get_entity_filtered {
        { filter = "type", type = "mining-drill" },
    }
    machines = fs_util.filter(machines, function(value)
        return value.resource_categories[category_name]
    end)
    machines = fs_util.sort_prototypes(machines)
    return machines
end

---True when some tile's `tile.fluid` produces this fluid -- i.e. an unfiltered
---offshore-pump placed on that tile would pump it. Drives both the candidate
---rule below (an unfiltered pump is only valid for tile-borne fluids) and the
---filter-only enumeration.
---@param fluid_name string
---@return boolean
function M.fluid_has_offshore_tile(fluid_name)
    for _, tile in pairs(prototypes.tile) do
        if tile.fluid and tile.fluid.name == fluid_name then
            return true
        end
    end
    return false
end

---Fluids that an offshore-pump's fluid_box filter pins as its output but that
---NO tile produces (e.g. a modded pump filtered to lubricant). The engine
---locks the pump's output to the filter fluid regardless of the underlying
---tile, so these need a `<pump-fluid>` virtual recipe of their own -- a
---tile-keyed `<pump>` recipe never covers them. Deduped by fluid name.
---@return LuaFluidPrototype[]
function M.get_offshore_filter_only_fluids()
    local pumps = prototypes.get_entity_filtered {
        { filter = "type", type = "offshore-pump" },
    }
    local seen = {}
    local ret = {}
    for _, pump in pairs(pumps) do
        local filter = M.get_fluidbox_filter_prototype(pump, 1)
        if filter and not seen[filter.name]
            and not M.fluid_has_offshore_tile(filter.name)
        then
            seen[filter.name] = true
            table.insert(ret, filter)
        end
    end
    return fs_util.sort_prototypes(ret)
end

---Offshore pumps that can produce a given fluid. The engine sets a pump's
---output to its fluid_box filter when one is present, otherwise to the placed
---tile's `tile.fluid`. So a filtered pump qualifies iff its filter names this
---fluid; an unfiltered pump qualifies only when some tile actually carries it
---(it cannot pump a fluid out of thin air).
---@param fluid_name string
---@return LuaEntityPrototype[]
function M.get_offshore_pumps_for_fluid(fluid_name)
    local has_tile = M.fluid_has_offshore_tile(fluid_name)
    local pumps = prototypes.get_entity_filtered {
        { filter = "type", type = "offshore-pump" },
    }
    pumps = fs_util.filter(pumps, function(value)
        local filter = M.get_fluidbox_filter_prototype(value, 1)
        if filter then
            return filter.name == fluid_name
        end
        return has_tile
    end)
    pumps = fs_util.sort_prototypes(pumps)
    return pumps
end

---Labs that accept a particular science pack item (their lab_inputs contains
---the given name). Drives the machine picker for <research>{pack} virtual
---recipes.
---@param pack_name string
---@return LuaEntityPrototype[]
function M.get_labs_for_pack(pack_name)
    local labs = prototypes.get_entity_filtered {
        { filter = "type", type = "lab" },
    }
    labs = fs_util.filter(labs, function(value)
        for _, input in ipairs(value.lab_inputs or {}) do
            if input == pack_name then
                return true
            end
        end
        return false
    end)
    labs = fs_util.sort_prototypes(labs)
    return labs
end

---comment
---@param recipe LuaRecipePrototype | VirtualRecipe
---@return LuaEntityPrototype[]
function M.get_machines_for_recipe(recipe)
    ---@diagnostic disable-next-line: param-type-mismatch
    if recipe.object_name then
        -- Honour each machine's engine-side `fixed_recipe` lock (no lock, or locked
        -- to this recipe) and its `ingredient_count` cap (the recipe's item
        -- ingredients must fit). Both narrow the category's machine list per recipe.
        -- The source list is the union of machines across every category this
        -- recipe belongs to (recipe_categories normalizes both the 2.0
        -- category+additional_categories shape and the 2.1 categories array).
        local ret = {}
        for _, machine in ipairs(M.get_machines_in_categories(M.recipe_categories(recipe))) do
            if M.machine_allows_recipe(machine, recipe.name)
                and M.machine_within_ingredient_count(machine, recipe)
            then
                ret[#ret + 1] = machine
            end
        end
        return ret
    elseif recipe.fixed_crafting_machine then
        return { tn.typed_name_to_machine(recipe.fixed_crafting_machine) }
    elseif recipe.resource_category then
        return M.get_machines_in_resource_category(recipe.resource_category)
    elseif recipe.pumped_fluid_name then
        return M.get_offshore_pumps_for_fluid(recipe.pumped_fluid_name)
    elseif recipe.consumed_pack_name then
        return M.get_labs_for_pack(recipe.consumed_pack_name)
    elseif M.get_recipe_plant(recipe) then
        return M.get_towers_for_plant(M.get_recipe_plant(recipe))
    else
        return assert()
    end
end

---comment
---@param fuel_categories { [string]: true } | string
---@return LuaItemPrototype[]
function M.get_fuels_in_categories(fuel_categories)
    if type(fuel_categories) == "string" then
        fuel_categories = { [fuel_categories] = true }
    end

    -- One query for the whole set: an item can belong to several fuel
    -- categories, and one query lists it once however many of them match.
    local filters = {}
    for name, _ in pairs(fuel_categories) do
        table.insert(filters, { filter = "fuel-category", ["fuel-category"] = name })
    end
    if #filters == 0 then
        return {} -- an empty filter list would match every item
    end

    local fuels = fs_util.sort_prototypes(fs_util.to_list(prototypes.get_item_filtered(filters)))
    return fuels
end

---comment
---@return LuaFluidPrototype[]
function M.get_any_fluid_fuels()
    local fluid_fuels = prototypes.get_fluid_filtered {
        { filter = "fuel-value", comparison = ">", value = 0 }
    }
    fluid_fuels = fs_util.sort_prototypes(fs_util.to_list(fluid_fuels))
    return fluid_fuels
end

---comment
---@param craft Craft
---@return boolean
function M.is_hidden(craft)
    ---@diagnostic disable: param-type-mismatch
    if craft.object_name == "LuaItemPrototype" then
        return craft.hidden
    elseif craft.object_name == "LuaFluidPrototype" then
        return craft.hidden
    elseif craft.object_name == "LuaRecipePrototype" then
        return craft.hidden
    elseif craft.object_name == "LuaEntityPrototype" then
        return craft.hidden
    elseif craft.type == "virtual_material" then
        return craft.hidden
    elseif craft.type == "virtual_recipe" then
        return craft.hidden
    else
        return assert()
    end
    ---@diagnostic enable: param-type-mismatch
end

---@param entity LuaEntityPrototype
---@param relation_to_recipes RelationToRecipes
---@return boolean
function M.entity_is_unresearched(entity, relation_to_recipes)
    local ret = true
    for _, value in ipairs(entity.items_to_place_this or {}) do
        local item = prototypes.item[value.name]
        local is_researched = 0 < relation_to_recipes.item[item.name].craftable_count
        ret = ret and not is_researched
    end
    return ret
end

---comment
---@param craft Craft
---@param relation_to_recipes RelationToRecipes
---@return boolean
function M.is_unresearched(craft, relation_to_recipes)
    ---@diagnostic disable: param-type-mismatch
    if craft.object_name == "LuaItemPrototype" then
        return not (0 < relation_to_recipes.item[craft.name].craftable_count)
    elseif craft.object_name == "LuaFluidPrototype" then
        return not (0 < relation_to_recipes.fluid[craft.name].craftable_count)
    elseif craft.object_name == "LuaRecipePrototype" then
        return not relation_to_recipes.enabled_recipe[craft.name]
    elseif craft.object_name == "LuaEntityPrototype" then
        return M.entity_is_unresearched(craft, relation_to_recipes)
    elseif craft.type == "virtual_material" then
        if craft.source_fluid_name then
            return not (0 < relation_to_recipes.fluid[craft.source_fluid_name].craftable_count)
        elseif craft.source_entity_name then
            return M.entity_is_unresearched(prototypes.entity[craft.source_entity_name], relation_to_recipes)
        else
            return false
        end
    elseif craft.type == "virtual_recipe" then
        return not relation_to_recipes.virtual_recipe_researched[craft.name]
    else
        return assert()
    end
    ---@diagnostic enable: param-type-mismatch
end

---comment
---@param machine LuaEntityPrototype
---@param index integer
---@return LuaFluidPrototype?
function M.get_fluidbox_filter_prototype(machine, index)
    if machine.fluid_energy_source_prototype then
        index = index + 1
    end
    local fluidbox = machine.fluidbox_prototypes[index]
    return fluidbox and fluidbox.filter
end

---Resolves the plant a plant-growth VirtualRecipe grows, independent of the
---recipe's machine (a user-selected agricultural-tower-type entity, not the
---plant -- see manage/virtual.lua's create_plant_virtual). Reads
---source_entity_name rather than the machine so this works regardless of
---which tower (if any) is currently selected. Returns nil for every other
---recipe kind, including other virtual recipes that also carry
---source_entity_name (rocket-silo launches, boilers, generators, ...) --
---those resolve to a different entity type, so the trailing type == "plant"
---check discriminates correctly. Real recipes never reach the
---source_entity_name read: LuaRecipePrototype rejects unknown-key indexing at
---the C++ layer, so object_name is checked first and short-circuits.
---@param recipe LuaRecipePrototype | VirtualRecipe
---@return LuaEntityPrototype?
function M.get_recipe_plant(recipe)
    ---@diagnostic disable-next-line: undefined-field
    if recipe.object_name then return nil end
    ---@diagnostic disable-next-line: undefined-field
    local source_entity_name = recipe.source_entity_name
    if not source_entity_name then return nil end
    local entity = prototypes.entity[source_entity_name]
    if entity and entity.type == "plant" then return entity end
    return nil
end

---Agricultural-tower-type entities that can harvest a plant-growth virtual
---recipe -- every one of them, NOT just module-capable ones. This is the
---machine candidate list (manage/accessor.get_machines_for_recipe dispatches
---here for plant recipes), so a base/Space Age install (vanilla's own tower
---has module_inventory_size == 0, per Factorio 2.1.7's
---AgriculturalTowerPrototype::module_slots Modding-API addition) must still
---get its one real machine listed -- filtering by module capability here
---would leave vanilla plant-growth lines with no eligible machine at all,
---breaking ordinary (non-modded) gameplay entirely. Module presence only
---matters later, for whether the Modules/Beacons sections of the selected
---tower's machine_setup dialog have anything to show (already handled
---generically by machine.module_inventory_size there). No accepted_seeds /
---per-plant compatibility field exists on this prototype, and vanilla's own
---tower harvests indiscriminately within its radius, so candidates are NOT
---filtered by seed compatibility either -- every agricultural-tower-type
---entity is offered for every plant.
---@param plant LuaEntityPrototype
---@return LuaEntityPrototype[]
function M.get_towers_for_plant(plant)
    if plant.type ~= "plant" then return {} end
    local towers = prototypes.get_entity_filtered {
        { filter = "type", type = "agricultural-tower" },
    }
    -- get_entity_filtered returns a LuaCustomTable (userdata), which
    -- table.sort (inside sort_prototypes) cannot operate on directly -- to_list
    -- copies it into a plain array first, matching every other candidate-list
    -- accessor in this file that filters get_entity_filtered's result
    -- (get_offshore_pumps_for_fluid / get_labs_for_pack go through fs_util.filter,
    -- which has the same plain-table-copying side effect; this one has no filter
    -- predicate to apply, so it needs to_list explicitly instead).
    return fs_util.sort_prototypes(fs_util.to_list(towers))
end

---Substrate (soil tile) names a plant entity can be planted on, derived
---dynamically from plant.autoplace_specification.tile_restriction. Used by
---the production-line UI to populate the substrate picker and by
---new_production_line to pick a default substrate for plant lines.
---
---Vanilla Space Age plants (yumako-tree, jellystem, tree-plant) list every
---player-plantable soil tile in tile_restriction including artificial-*
---variants that never appear in autoplace, so this list matches the
---agricultural tower's actual plot acceptance. Returns a sorted, deduped
---array; empty array when the machine is not a plant or has no restriction.
---@param machine LuaEntityPrototype
---@return string[]
function M.get_plant_substrate_tiles(machine)
    if machine.type ~= "plant" then return {} end
    local ap = machine.autoplace_specification
    if not ap or not ap.tile_restriction then return {} end
    local seen = {}
    local list = {}
    for _, r in ipairs(ap.tile_restriction) do
        if r.first and not seen[r.first] then
            seen[r.first] = true
            table.insert(list, r.first)
        end
        if r.second and not seen[r.second] then
            seen[r.second] = true
            table.insert(list, r.second)
        end
    end
    table.sort(list)
    return list
end

return M
