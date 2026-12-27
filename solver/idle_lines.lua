-- Why a placed line runs no machines.
--
-- A solved plan leaves a line at zero for reasons a player can act on, and
-- they can be read off the plan's own flows: which materials move, which lines
-- run, what the targets name. Nothing here reads a price or solves anything --
-- in the part of a factory that stands still the solver's prices are not
-- unique (an interior-point method returns a point inside the range the idle
-- recipes allow), so a reason read off them would change with the numbers and
-- not with the factory.
--
-- The kinds, in the order they are tested:
--   "disconnected"  The line is not linked to any target through materials, so
--                   the build left it out (Problem.inactive_recipe_variables).
--   "limited"       A constraint holds the line at zero: an upper or equal
--                   limit of zero on its recipe (`limited_by` = the recipe) or
--                   on one of its products.
--   "other_supply"  A product of the line is in use -- a running line takes it,
--                   or a target asks for it -- and the plan gets it somewhere
--                   else: `supplied` names the running lines that make it and
--                   whether some of it comes from outside.
--   "no_use"        No product of the line is in use. Running it would only
--                   move material nobody asked for. `no_products` marks a
--                   line that makes nothing at all (a sink, a void recipe):
--                   it can only be of use by taking its ingredients away.
--
-- A "no_use" line carries what a player needs to follow the standstill through
-- the factory instead of meeting the same sentence on every row:
--   takers    The idle lines that would take its products (downstream: where
--             the missing demand is).
--   leftover  Its own ingredients that the plan lets out unused: material
--             arrives here and is not worked on.
--   stops     The same further upstream: materials the plan lets out unused
--             that an idle line this one waits for takes.
-- and every idle line carries
--   missing Its ingredients that do not flow, each with the idle lines that
--           make it.
--
-- A material "flows" when a running line makes or takes it, temperature
-- bridges included. A raw input (no placed line makes it) is always at hand.
--
-- Pure: lines, bridges, machine counts and targets in, plain tables out.

local tn = require "manage/typed_name"
local vk = require "solver/var_key"

local M = {}

---@class IdleReasonMaterial
---@field typed_name TypedName The material, as the line names it (a fluid with the temperature window of its slot).
---@field lines TypedName[] Recipe names of placed lines. Under `supplied`: the running lines that make it. Under `missing`: the idle lines that make it. Under `stops`: the idle lines that take it.
---@field imported boolean? `supplied` only: the plan brings some of it in from outside.

---@class IdleReason
---@field kind "disconnected"|"limited"|"other_supply"|"no_use"
---@field limited_by TypedName? "limited": the recipe or the product the zero limit is on.
---@field supplied IdleReasonMaterial[]? "other_supply": the products of the line that are in use.
---@field no_products boolean? "no_use": the line has no products.
---@field takers TypedName[]? "no_use": recipe names of the idle lines that take a product of the line.
---@field leftover TypedName[]? "no_use": ingredients of the line that the plan lets out unused.
---@field stops IdleReasonMaterial[]? "no_use": what the plan lets out unused at the idle lines this one waits for.
---@field missing IdleReasonMaterial[]? Ingredients of the line that do not flow. nil for "disconnected" and "limited".

-- A flow is noise when it is this share of the plan's largest flow or less
-- (the interior-point solver leaves a variable that is zero at the optimum at
-- about 1e-9 of the scale, never at an exact zero). The same relative floor
-- the totals use for a material (manage/number_format.lua is_residual_gross
-- with fs_util.tolerance).
local RELATIVE_FLOOR = 10 ^ -7

---@param line NormalizedProductionLine
---@return NormalizedAmount[]
local function products_of(line)
    local list = {}
    for _, amount in ipairs(line.products) do list[#list + 1] = amount end
    local residue = line.fuel_burnt_result or line.fuel_spent_fluid
    if residue then list[#list + 1] = residue end
    return list
end

---@param line NormalizedProductionLine
---@return NormalizedAmount[]
local function ingredients_of(line)
    local list = {}
    for _, amount in ipairs(line.ingredients) do list[#list + 1] = amount end
    if line.fuel_ingredient then list[#list + 1] = line.fuel_ingredient end
    return list
end

---@param amount NormalizedAmount
---@return TypedName
local function to_typed_name(amount)
    return tn.create_typed_name(amount.type, amount.name, amount.quality,
        amount.minimum_temperature, amount.maximum_temperature)
end

---The reason of every placed line that runs no machines.
---@param lines NormalizedProductionLine[] The placed lines, as the solver saw them.
---@param bridges NormalizedProductionLine[] The temperature bridges of those lines (create_problem.create_temperature_bridges).
---@param machines table<string, number> Solved amount per recipe key, bridges included (Solution.quantity_of_machines_required).
---@param constraints Constraint[]
---@param inactive table<string, true>? Problem.inactive_recipe_variables.
---@return table<string, IdleReason> reasons Keyed by recipe key (var_key.material of the line's recipe); a line that runs has no entry.
function M.explain(lines, bridges, machines, constraints, inactive)
    ---@class IdleSlot
    ---@field key string
    ---@field amount NormalizedAmount

    ---@class IdleColumn
    ---@field key string
    ---@field line NormalizedProductionLine
    ---@field amount number
    ---@field outs IdleSlot[]
    ---@field ins IdleSlot[]
    ---@field is_bridge boolean
    ---@field runs boolean

    ---@type IdleColumn[]
    local columns = {}
    local largest = 0
    ---@param line NormalizedProductionLine
    ---@param is_bridge boolean
    local function add_column(line, is_bridge)
        local key = vk.material(line.recipe_typed_name)
        local amount = machines[key] or 0
        ---@type IdleColumn
        local column = { key = key, line = line, amount = amount, outs = {}, ins = {}, is_bridge = is_bridge, runs = false }
        for _, product in ipairs(products_of(line)) do
            column.outs[#column.outs + 1] = { key = vk.material(product), amount = product }
            largest = math.max(largest, amount * product.amount_per_second)
        end
        for _, ingredient in ipairs(ingredients_of(line)) do
            column.ins[#column.ins + 1] = { key = vk.material(ingredient), amount = ingredient }
            largest = math.max(largest, amount * ingredient.amount_per_second)
        end
        columns[#columns + 1] = column
    end
    for _, line in ipairs(lines) do add_column(line, false) end
    for _, line in ipairs(bridges) do add_column(line, true) end

    -- A column runs when one of its flows is above the noise of the plan.
    -- Judged on flows, not on the machine count: a slow recipe moves a real
    -- amount on a count far below one.
    local floor = RELATIVE_FLOOR * largest
    for _, column in ipairs(columns) do
        local flow = 0
        for _, out in ipairs(column.outs) do flow = math.max(flow, column.amount * out.amount.amount_per_second) end
        for _, into in ipairs(column.ins) do flow = math.max(flow, column.amount * into.amount.amount_per_second) end
        column.runs = flow > floor
    end

    ---@type table<string, IdleColumn[]>
    local makers, takers = {}, {}
    ---@type table<string, number>
    local made, taken = {}, {}
    for _, column in ipairs(columns) do
        for _, out in ipairs(column.outs) do
            makers[out.key] = makers[out.key] or {}
            table.insert(makers[out.key], column)
            if column.runs then made[out.key] = (made[out.key] or 0) + column.amount * out.amount.amount_per_second end
        end
        for _, into in ipairs(column.ins) do
            takers[into.key] = takers[into.key] or {}
            table.insert(takers[into.key], column)
            if column.runs then taken[into.key] = (taken[into.key] or 0) + column.amount * into.amount.amount_per_second end
        end
    end

    ---The materials reached from one through bridges, itself first.
    ---@param key string
    ---@param toward "sources"|"uses" What it can be relabelled from, or to.
    ---@return string[]
    local function through_bridges(key, toward)
        local seen, order = { [key] = true }, { key }
        local i = 1
        while i <= #order do
            local index = toward == "sources" and makers or takers
            for _, column in ipairs(index[order[i]] or {}) do
                if column.is_bridge then
                    for _, slot in ipairs(toward == "sources" and column.ins or column.outs) do
                        if not seen[slot.key] then
                            seen[slot.key] = true
                            order[#order + 1] = slot.key
                        end
                    end
                end
            end
            i = i + 1
        end
        return order
    end

    ---The placed lines (no bridges) that make a material or something it can
    ---be relabelled from.
    ---@param key string
    ---@param running boolean Only the running ones (true) or only the idle ones (false).
    ---@return IdleColumn[]
    local function lines_making(key, running)
        local list, seen = {}, {}
        for _, source in ipairs(through_bridges(key, "sources")) do
            for _, column in ipairs(makers[source] or {}) do
                if not column.is_bridge and column.runs == running and not seen[column] then
                    seen[column] = true
                    list[#list + 1] = column
                end
            end
        end
        return list
    end

    ---The idle placed lines that take a material or something it can be
    ---relabelled to.
    ---@param key string
    ---@return IdleColumn[]
    local function idle_lines_taking(key)
        local list, seen = {}, {}
        for _, use in ipairs(through_bridges(key, "uses")) do
            for _, column in ipairs(takers[use] or {}) do
                if not column.is_bridge and not column.runs and not seen[column] then
                    seen[column] = true
                    list[#list + 1] = column
                end
            end
        end
        return list
    end

    ---A material is at hand when it flows, or when no placed line makes it.
    ---@param key string
    ---@return boolean
    local function is_at_hand(key)
        local made_by_a_line = false
        for _, source in ipairs(through_bridges(key, "sources")) do
            if (made[source] or 0) > floor or (taken[source] or 0) > floor then return true end
            for _, column in ipairs(makers[source] or {}) do
                if not column.is_bridge then made_by_a_line = true end
            end
        end
        return not made_by_a_line
    end

    -- A target asks for a material when it sets a floor under it. A target on
    -- a fluid without a temperature covers every window of that fluid
    -- (create_problem's bare-fluid row).
    -- A limit of zero from above, on a recipe or on a material, shuts what
    -- it names (a material's target row counts what the lines make of it).
    ---@type table<string, true>
    local asked, shut = {}, {}
    for _, constraint in ipairs(constraints) do
        if constraint.limit_type ~= "upper" and constraint.limit_amount_per_second > 0 then
            asked[vk.material(constraint)] = true
        elseif constraint.limit_type ~= "lower" and constraint.limit_amount_per_second <= 0 then
            shut[vk.material(constraint)] = true
        end
    end
    ---@param slot IdleSlot
    ---@return boolean
    local function is_asked(slot)
        if asked[slot.key] then return true end
        return slot.amount.type == "fluid"
            and asked[vk.material(tn.create_typed_name("fluid", slot.amount.name))] == true
    end

    ---More of a material is made than taken, and no target asks for it: the
    ---plan lets the rest out unused. (What a target asks for leaves as what
    ---was ordered, however much of it there is.)
    ---@param slot IdleSlot
    ---@return boolean
    local function is_left_over(slot)
        if is_asked(slot) then return false end
        for _, source in ipairs(through_bridges(slot.key, "sources")) do
            local out, into = made[source] or 0, taken[source] or 0
            if out > floor and out - into > RELATIVE_FLOOR * math.max(out, into) then return true end
        end
        return false
    end

    ---@param list IdleColumn[]
    ---@return TypedName[]
    local function names(list)
        local out = {}
        for _, column in ipairs(list) do out[#out + 1] = column.line.recipe_typed_name end
        return out
    end

    ---@type table<string, IdleReason>
    local reasons = {}
    for _, column in ipairs(columns) do
        if column.is_bridge or column.runs then goto continue end

        if inactive and inactive[column.key] then
            reasons[column.key] = { kind = "disconnected" }
            goto continue
        end

        if shut[column.key] then
            reasons[column.key] = { kind = "limited", limited_by = column.line.recipe_typed_name }
            goto continue
        end
        for _, out in ipairs(column.outs) do
            if shut[out.key] then
                reasons[column.key] = { kind = "limited", limited_by = to_typed_name(out.amount) }
                goto continue
            end
        end

        do
            ---@type IdleReasonMaterial[]
            local missing = {}
            for _, into in ipairs(column.ins) do
                if not is_at_hand(into.key) then
                    missing[#missing + 1] = {
                        typed_name = to_typed_name(into.amount),
                        lines = names(lines_making(into.key, false)),
                    }
                end
            end

            ---@type IdleReasonMaterial[]
            local supplied = {}
            for _, out in ipairs(column.outs) do
                -- The product is in use where a running column takes it, under
                -- its own name or one it can be relabelled to. What supplies
                -- that use is whatever reaches the same name: other lines, or
                -- the outside where the running columns take more than they make.
                local in_use, imported = is_asked(out), false
                ---@type IdleColumn[]
                local suppliers, seen_supplier = {}, {}
                for _, use in ipairs(through_bridges(out.key, "uses")) do
                    if (taken[use] or 0) > floor then
                        in_use = true
                        for _, maker in ipairs(lines_making(use, true)) do
                            if not seen_supplier[maker] then
                                seen_supplier[maker] = true
                                suppliers[#suppliers + 1] = maker
                            end
                        end
                        for _, source in ipairs(through_bridges(use, "sources")) do
                            local into, from = taken[source] or 0, made[source] or 0
                            if into > floor and into - from > RELATIVE_FLOOR * math.max(into, from) then imported = true end
                        end
                    end
                end
                if in_use then
                    if #suppliers == 0 then suppliers = lines_making(out.key, true) end
                    supplied[#supplied + 1] = {
                        typed_name = to_typed_name(out.amount),
                        lines = names(suppliers),
                        imported = imported,
                    }
                end
            end
            if #supplied > 0 then
                reasons[column.key] = { kind = "other_supply", supplied = supplied, missing = missing }
                goto continue
            end

            -- Downstream: the idle lines that would take a product.
            ---@type IdleColumn[]
            local wait_for_it, seen_taker = {}, { [column] = true }
            for _, out in ipairs(column.outs) do
                for _, taker in ipairs(idle_lines_taking(out.key)) do
                    if not seen_taker[taker] then
                        seen_taker[taker] = true
                        wait_for_it[#wait_for_it + 1] = taker
                    end
                end
            end

            -- Upstream: this line and the idle lines it waits for, as far as
            -- the wait goes, and what the plan lets out unused at them. The
            -- walk does not go past a leftover: the wait ends there.
            ---@type TypedName[]
            local leftover = {}
            ---@type IdleReasonMaterial[]
            local stops = {}
            ---@type table<string, IdleReasonMaterial>
            local stop_of = {}
            local seen, queue = { [column] = true }, { column }
            local i = 1
            while i <= #queue do
                local at = queue[i]
                for _, into in ipairs(at.ins) do
                    if is_left_over(into) and at == column then
                        leftover[#leftover + 1] = to_typed_name(into.amount)
                    elseif is_left_over(into) then
                        local stop = stop_of[into.key]
                        if not stop then
                            stop = { typed_name = to_typed_name(into.amount), lines = {} }
                            stop_of[into.key] = stop
                            stops[#stops + 1] = stop
                        end
                        table.insert(stop.lines, at.line.recipe_typed_name)
                    elseif not is_at_hand(into.key) then
                        for _, maker in ipairs(lines_making(into.key, false)) do
                            if not seen[maker] then
                                seen[maker] = true
                                queue[#queue + 1] = maker
                            end
                        end
                    end
                end
                i = i + 1
            end

            reasons[column.key] = {
                kind = "no_use", no_products = #column.outs == 0 or nil,
                takers = names(wait_for_it), leftover = leftover, stops = stops, missing = missing,
            }
        end

        ::continue::
    end
    return reasons
end

return M
