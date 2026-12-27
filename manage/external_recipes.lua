local pre_solve = require "manage/pre_solve"
local tn = require "manage/typed_name"

-- Up to version 0.8.2 (added in 0.6.0) the mod had an "External source" and an
-- "External sink" recipe for every material: placed as a production line, a
-- source brought its material in from outside and a sink let it out. The
-- allowances of a solution (Solution.purchase_allowed / surplus_allowed)
-- replaced them. This module moves a solution that still holds such recipes --
-- from a save or from a share string -- over to the allowances.
--
-- What becomes of what:
--   a source line      its material may be bought, where a line makes it that
--                      another line takes. An ingredient no line makes comes
--                      from outside anyway, so nothing is left to say there.
--   a sink line        its material may be left over, under the same
--                      condition: a product no line takes leaves anyway.
--   a limit on either  a limit on the material (see convert_constraint).
--
-- The recipes are gone from storage.virtuals, so all that is left of one is the
-- name it was saved under. Reading the material back out of that name is
-- reading an old save format, not one of our own keys.

local M = {}

---@class ExternalRecipe
---@field is_source boolean
---@field material TypedName  What it brings in or lets out: a source's fluid at one temperature, a sink's at the range it took.

---@class ExternalLine : ExternalRecipe
---@field key string  Variable key of the recipe.
---@field flow number  Units per second in the plan the solution holds; 0 without a plan.
---@field is_shut boolean  A limit held it at zero, so it allowed nothing.

---@class ExternalMigrationFlow
---@field typed_name TypedName
---@field flow number  Units per second in the plan the solution holds.

---The recipe `typed_name` names, when that is one of the removed ones.
---@param typed_name TypedName
---@return ExternalRecipe?
function M.parse(typed_name)
    if typed_name.type ~= "virtual_recipe" then return nil end

    local class, rest = typed_name.name:match("^<(%a+)>(.+)$")
    if class ~= "source" and class ~= "sink" then return nil end

    local material ---@type TypedName?
    if rest == "<heat>" then
        material = tn.create_typed_name("virtual_material", rest, typed_name.quality)
    else
        local kind, name = rest:match("^(%a+)/(.+)$")
        if kind == "item" then
            material = tn.create_typed_name("item", name, typed_name.quality)
        elseif kind == "fluid" then
            local fluid, lo, hi = name:match("^(.+)@%[([^,]+),([^,]+)%]$")
            if not fluid then
                fluid, lo = name:match("^(.+)@([^@]+)$")
                hi = lo
            end
            local minimum, maximum = tonumber(lo), tonumber(hi)
            if fluid and minimum and maximum then
                material = tn.create_typed_name("fluid", fluid, nil, minimum, maximum)
            end
        end
    end
    return material and { is_source = class == "source", material = material } or nil
end

---Follow a prototype rename (tn.follow_prototype_rename) inside the name of a
---removed recipe, before M.migrate_solution looks for its material.
---@param typed_name TypedName?
---@param migrations { [string]: { [string]: string } } ConfigurationChangedData.migrations
function M.follow_prototype_rename(typed_name, migrations)
    local external = typed_name and M.parse(typed_name)
    if not typed_name or not external then return end

    local old_name = external.material.name
    tn.follow_prototype_rename(external.material, migrations)
    if external.material.name ~= old_name then
        local head = typed_name.name:match("^<%a+>%a+/")
        typed_name.name = head .. external.material.name .. typed_name.name:sub(#head + #old_name + 1)
    end
end

---Whether `slot` takes `material` (tn.accepts_typed_name), with temperatures
---compared at the precision the removed recipes' names kept.
---@param slot TypedName
---@param material TypedName
---@return boolean
local function accepts(slot, material)
    local function rounded(typed_name)
        if typed_name.minimum_temperature == nil then return typed_name end
        return tn.create_typed_name(typed_name.type, typed_name.name, typed_name.quality,
            tonumber(string.format("%g", typed_name.minimum_temperature)),
            tonumber(string.format("%g", typed_name.maximum_temperature)))
    end
    return tn.accepts_typed_name(rounded(slot), rounded(material))
end

---@param list ExternalMigrationFlow[]
---@param amount NormalizedAmount?
---@param machines number
local function add_flow(list, amount, machines)
    if not amount then return end
    local typed_name = tn.create_typed_name(amount.type, amount.name, amount.quality,
        amount.minimum_temperature, amount.maximum_temperature)
    local flow = amount.amount_per_second * machines
    for _, entry in ipairs(list) do
        if tn.equals_typed_name(entry.typed_name, typed_name) then
            entry.flow = entry.flow + flow
            return
        end
    end
    list[#list + 1] = { typed_name = typed_name, flow = flow }
end

---@param list TypedName[]?
---@param typed_name TypedName
---@return TypedName[]
local function with_material(list, typed_name)
    list = list or {}
    for _, value in ipairs(list) do
        if tn.equals_typed_name(value, typed_name) then return list end
    end
    list[#list + 1] = typed_name
    return list
end

---The materials `external` shared with the rest of the factory: made by one
---line and taken by another. Those are the ones an allowance means something for.
---@param external ExternalRecipe
---@param made ExternalMigrationFlow[]
---@param taken ExternalMigrationFlow[]
---@return TypedName[]
local function shared_materials(external, made, taken)
    local result = {}
    for _, product in ipairs(made) do
        for _, slot in ipairs(taken) do
            -- A source fed every slot that takes its temperature; what a line
            -- makes for such a slot may be of another one.
            local is_met
            if external.is_source then
                is_met = accepts(slot.typed_name, external.material)
            else
                is_met = accepts(external.material, product.typed_name)
            end
            if is_met and accepts(slot.typed_name, product.typed_name) then
                result[#result + 1] = product.typed_name
                break
            end
        end
    end
    return result
end

---The material row a limit on `external` moves to: where the rest of the
---factory met its material. nil when nothing did.
---@param external ExternalRecipe
---@param made ExternalMigrationFlow[]
---@param taken ExternalMigrationFlow[]
---@return TypedName?
local function limited_material(external, made, taken)
    local rows = {}
    for _, entry in ipairs(external.is_source and taken or made) do
        local is_met
        if external.is_source then
            is_met = accepts(entry.typed_name, external.material)
        else
            is_met = accepts(external.material, entry.typed_name)
        end
        if is_met then rows[#rows + 1] = entry.typed_name end
    end
    if #rows <= 1 then return rows[1] end
    -- A fluid at several temperatures: the limit of the fluid as a whole.
    return tn.create_typed_name("fluid", rows[1].name)
end

---Move a limit on a removed recipe to its material. The two count differently:
---the recipe's counted what crossed the factory's edge, a material's counts all
---of it that is made and brought in. So the rest of that total, read off the
---plan the solution holds, goes on top of the amount, and the old plan still
---meets the limit exactly. Without a plan the amount stays as it is (see
---needs_plan for the limits that cannot do without one).
---@param constraint Constraint
---@param line ExternalLine
---@param made ExternalMigrationFlow[]
---@param taken ExternalMigrationFlow[]
---@param lines ExternalLine[]
---@return Constraint?
local function convert_constraint(constraint, line, made, taken, lines)
    local row = limited_material(line, made, taken)
    if not row then return nil end

    local limit = constraint.limit_amount_per_second
    if limit <= 0 then
        -- "At least nothing" says nothing. "At most nothing" shut the recipe,
        -- which leaving its material off the allowances does too -- except for
        -- an ingredient that no line makes: that is bought without asking.
        local is_only_supply = line.is_source and #shared_materials(line, made, taken) == 0
        if constraint.limit_type == "lower" or not is_only_supply then return nil end
    else
        local rest = -line.flow
        for _, product in ipairs(made) do
            if accepts(row, product.typed_name) then rest = rest + product.flow end
        end
        for _, other in ipairs(lines) do
            if other.is_source and accepts(row, other.material) then rest = rest + other.flow end
        end
        -- Below this it is what the solver leaves on a balance of zero.
        if rest > 1e-6 * limit then
            limit = assert(tonumber(string.format("%.6g", limit + rest)))
        end
    end

    return {
        type = row.type,
        name = row.name,
        quality = row.quality,
        minimum_temperature = row.minimum_temperature,
        maximum_temperature = row.maximum_temperature,
        limit_type = constraint.limit_type,
        limit_amount_per_second = limit,
    }
end

---Whether a limit on `line` can only be moved to its material with a plan at
---hand. Where the factory both makes and takes the material, a cap that leaves
---out what it makes for itself would hold back the lines that take it, and the
---solution's other limits with them. "At least" only asks for less that way.
---@param constraint Constraint
---@param line ExternalLine
---@param made ExternalMigrationFlow[]
---@param taken ExternalMigrationFlow[]
---@return boolean
local function needs_plan(constraint, line, made, taken)
    return constraint.limit_type ~= "lower" and #shared_materials(line, made, taken) > 0
end

---Replace the removed recipes in `solution` by its allowances, and re-arm a
---solve. A solution without any is left untouched.
---@param solution Solution
---@param bonuses ResearchBonuses?
---@return boolean changed
function M.migrate_solution(solution, bonuses)
    local machines = solution.quantity_of_machines_required

    local kept_lines = {} ---@type ProductionLine[]
    local lines = {}      ---@type ExternalLine[]
    local by_key = {}     ---@type table<string, ExternalLine>
    for _, line in ipairs(solution.production_lines) do
        local external = M.parse(line.recipe_typed_name)
        if external then
            local key = tn.typed_name_to_variable_name(line.recipe_typed_name)
            ---@type ExternalLine
            local entry = {
                is_source = external.is_source,
                material = external.material,
                key = key,
                -- One machine passed one unit per second.
                flow = machines[key] or 0,
                is_shut = false,
            }
            lines[#lines + 1] = entry
            by_key[key] = entry
        else
            kept_lines[#kept_lines + 1] = line
        end
    end

    local has_constraint = false
    for _, constraint in ipairs(solution.constraints) do
        if M.parse(constraint) then
            has_constraint = true
            local line = by_key[tn.typed_name_to_variable_name(constraint)]
            if line and constraint.limit_type ~= "lower" and constraint.limit_amount_per_second <= 0 then
                line.is_shut = true
            end
        end
    end
    if #lines == 0 and not has_constraint then return false end

    -- A share string carries no plan, and neither does an unsolved solution.
    local has_plan = false
    local made, taken = {}, {} ---@type ExternalMigrationFlow[], ExternalMigrationFlow[]
    for _, n in ipairs(pre_solve.to_normalized_production_lines(kept_lines, bonuses)) do
        local count = machines[tn.typed_name_to_variable_name(n.recipe_typed_name)]
        has_plan = has_plan or count ~= nil
        count = count or 0
        for _, amount in ipairs(n.products) do add_flow(made, amount, count) end
        add_flow(made, n.fuel_burnt_result, count)
        add_flow(made, n.fuel_spent_fluid, count)
        for _, amount in ipairs(n.ingredients) do add_flow(taken, amount, count) end
        add_flow(taken, n.fuel_ingredient, count)
    end

    for _, line in ipairs(lines) do
        if not line.is_shut then
            for _, typed_name in ipairs(shared_materials(line, made, taken)) do
                if line.is_source then
                    solution.purchase_allowed = with_material(solution.purchase_allowed, typed_name)
                else
                    solution.surplus_allowed = with_material(solution.surplus_allowed, typed_name)
                end
            end
        end
    end

    -- A limit whose material has one already is dropped: a solution holds one
    -- limit per material (manage/save.lua M.new_constraint), and the player's
    -- own says it better than a converted one.
    local is_limited = {} ---@type table<string, true>
    for _, constraint in ipairs(solution.constraints) do
        if not M.parse(constraint) then
            is_limited[tn.typed_name_to_variable_name(constraint)] = true
        end
    end
    local constraints = {} ---@type Constraint[]
    local unplanned ---@type Constraint?
    for _, constraint in ipairs(solution.constraints) do
        if not M.parse(constraint) then
            constraints[#constraints + 1] = constraint
        else
            -- A limit whose line is gone limited nothing.
            local line = by_key[tn.typed_name_to_variable_name(constraint)]
            local converted = line and convert_constraint(constraint, line, made, taken, lines)
            local key = converted and tn.typed_name_to_variable_name(converted)
            if line and key and not is_limited[key] then
                if not has_plan and needs_plan(constraint, line, made, taken) then
                    unplanned = unplanned or converted
                else
                    is_limited[key] = true
                    constraints[#constraints + 1] = converted
                end
            end
        end
    end
    -- With no other limit there is none to get in the way of, and dropping the
    -- only one would leave the solution without a size.
    if #constraints == 0 then constraints[1] = unplanned end

    solution.production_lines = kept_lines
    solution.constraints = constraints
    for key in pairs(by_key) do machines[key] = nil end
    -- A frozen solution shows counts from another solver; it stays frozen.
    if solution.solver_state ~= "freeze" then
        solution.solver_state = "ready"
    end
    return true
end

return M
