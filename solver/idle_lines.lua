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
-- None of that says WHY the plan prefers the leftover: the line that would take
-- a leftover is where the plan stops, not the reason it stops. The reason sits
-- somewhere down the chain (a material that has to be bought, a by-product
-- that piles up, machines), and only a second plan shows it. So a "no_use"
-- line also names its `chain_end`, the idle line its products lead to in the
-- end, with the level at which a probe should force that line to run
-- (`probe_level`, on the end's own reason); M.compare then sets the forced plan
-- against the real one, item by item at the solver's prices. Driving that
-- second solve is manage/pre_solve.lua's business (M.idle_probe_need).
--
-- A material "flows" when a running line makes or takes it, temperature
-- bridges included. A raw input (no placed line makes it) is always at hand.
--
-- Pure: lines, bridges, machine counts and targets in, plain tables out.

local tn = require "manage/typed_name"
local create_problem = require "solver/create_problem"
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
---@field chain_end TypedName? "no_use": recipe name of the idle line the products of this one lead to in the end (itself when nothing idle takes them; for idle lines that only lead back to each other, the one of them placed last).
---@field probe_level number? "no_use" and "other_supply": the machine count a probe forces on the line, a small share (PROBE_SHARE) of the plan's scale. nil when the plan or the line has no flow to scale by.

-- A flow is noise when it is this share of the plan's largest flow or less,
-- both on the solver's scale (rate below)
-- (the interior-point solver leaves a variable that is zero at the optimum at
-- about 1e-9 of the scale, never at an exact zero). The same relative floor
-- the totals use for a material (manage/number_format.lua is_residual_gross
-- with fs_util.tolerance).
local RELATIVE_FLOOR = 10 ^ -7

-- A probe forces the end of an idle chain to move this share of the plan's
-- largest flow: far above the solver's residue (the differences are read to
-- three digits or more), and small enough that the leftover it works on is
-- usually not used up, so the plan changes in proportion and nowhere else.
local PROBE_SHARE = 10 ^ -2

-- An item of a comparison is left out when its cost is this share of the
-- dearest one or less.
local COMPARE_SHARE = 10 ^ -2

-- A probe that used up this share of the leftover or more pushed too hard.
local PROBE_EXHAUSTED = 0.9

-- A probe that moved its line by this share of the forced level or less gave
-- the forcing up (the level is a lower limit it can miss at the target price).
local PROBE_MOVED = 10 ^ -3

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

---What one machine moves of a material, on the scale the solver weighs every
---kind of material on (create_problem.amount_weight_of): a unit of a fluid is
---a tenth of an item's, and heat is counted in joules. Flows of different
---materials are only ever compared on this scale -- on the raw numbers a
---running reactor's heat would make every other line of the plan look idle.
---@param amount NormalizedAmount
---@return number
local function rate(amount)
    return amount.amount_per_second / create_problem.amount_weight_of(amount)
end

---@param amount NormalizedAmount|Constraint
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
            largest = math.max(largest, amount * rate(product))
        end
        for _, ingredient in ipairs(ingredients_of(line)) do
            column.ins[#column.ins + 1] = { key = vk.material(ingredient), amount = ingredient }
            largest = math.max(largest, amount * rate(ingredient))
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
        for _, out in ipairs(column.outs) do flow = math.max(flow, column.amount * rate(out.amount)) end
        for _, into in ipairs(column.ins) do flow = math.max(flow, column.amount * rate(into.amount)) end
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
            if column.runs then made[out.key] = (made[out.key] or 0) + column.amount * rate(out.amount) end
        end
        for _, into in ipairs(column.ins) do
            takers[into.key] = takers[into.key] or {}
            table.insert(takers[into.key], column)
            if column.runs then taken[into.key] = (taken[into.key] or 0) + column.amount * rate(into.amount) end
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

    -- Where each "no_use" line leads: down the idle takers to a line that no
    -- idle line takes from. Breadth first, so the nearest end is the one named.
    -- Idle lines that only lead back to each other (a loop standing still) have
    -- no such end; the one of them placed last stands for all, so that every
    -- line of the loop names the same one.
    ---@type table<IdleColumn, IdleColumn[]>
    local down = {}
    ---@param column IdleColumn
    ---@return IdleColumn[]
    local function idle_takers_of(column)
        local list = down[column]
        if not list then
            list = {}
            local seen = { [column] = true }
            for _, out in ipairs(column.outs) do
                for _, taker in ipairs(idle_lines_taking(out.key)) do
                    local reason = reasons[taker.key]
                    -- A line the build left out, or one a constraint shuts, cannot be made to run.
                    if not seen[taker] and reason and reason.kind ~= "disconnected" and reason.kind ~= "limited" then
                        seen[taker] = true
                        list[#list + 1] = taker
                    end
                end
            end
            down[column] = list
        end
        return list
    end
    ---@type table<IdleColumn, integer>
    local placed_at = {}
    for i, column in ipairs(columns) do placed_at[column] = i end
    for _, column in ipairs(columns) do
        local reason = reasons[column.key]
        if reason and reason.kind == "no_use" then
            local seen, queue = { [column] = true }, { column }
            local i, chain_end = 1, nil
            while i <= #queue and not chain_end do
                local takers_here = idle_takers_of(queue[i])
                if #takers_here == 0 then chain_end = queue[i] end
                for _, taker in ipairs(takers_here) do
                    if not seen[taker] then
                        seen[taker] = true
                        queue[#queue + 1] = taker
                    end
                end
                i = i + 1
            end
            if not chain_end then
                chain_end = column
                for _, reached in ipairs(queue) do
                    if placed_at[reached] > placed_at[chain_end] then chain_end = reached end
                end
            end
            reason.chain_end = chain_end.line.recipe_typed_name
        end
    end
    -- How hard a probe pushes a line: its largest flow at PROBE_SHARE of the plan's.
    for _, column in ipairs(columns) do
        local reason = reasons[column.key]
        if reason and (reason.kind == "no_use" or reason.kind == "other_supply") then
            local flow = 0
            for _, out in ipairs(column.outs) do flow = math.max(flow, rate(out.amount)) end
            for _, into in ipairs(column.ins) do flow = math.max(flow, rate(into.amount)) end
            if flow > 0 and largest > 0 then reason.probe_level = PROBE_SHARE * largest / flow end
        end
    end
    return reasons
end

---@class IdlePlan  One solved plan, as M.compare reads it.
---@field machines table<string, number> Solved amount per recipe key, bridges included.
---@field primals table<string, Primal> Problem.primals of the solve the plan came out of.
---@field x table<string, number> Its primal values (PackedVariables.x).

---@class IdleCauseItem
---@field kind "makeup"|"import"|"surplus"|"machines"|"target" What there is more of: a material the placed lines make, brought in from outside on top ("makeup"); a raw input brought in ("import"); a material let out unused ("surplus"); machines; or a constraint missed ("target").
---@field typed_name TypedName? The material, or what the missed constraint is on. nil for "machines".
---@field amount number How much more per second, read off the flows. Negative = less. 0 for "machines" and "target", which are named without a figure.
---@field cost number What that adds to the plan's price, in the solver's own units. Negative = saves.

---@class IdleCause
---@field chain_end TypedName Recipe name of the line the probe forced to run.
---@field saved IdleCauseItem? The leftover the forced plan works up: the "surplus" item it saves most on. nil when its largest saving is something else, or nothing.
---@field saves_nothing boolean Without `saved`: the forced plan saves nothing to speak of anywhere (COMPARE_SHARE of what it adds, or less). False when it does save on something that is no leftover.
---@field added IdleCauseItem[] What it costs more for, dearest first, at most three; items far below the dearest are left out.
---@field ratio number? `saved` only: total added price over total saved price.
---@field exhausted boolean? `saved` only: the forced plan used the leftover up (PROBE_EXHAUSTED of it or more), so part of what it took is the price of running the chain beyond the leftover, not of working the leftover up. A probe at a lower level reads true.

---Set a plan in which one idle line was forced to run (the probe) against the
---plan as it is, and say what running that line costs: which materials have to
---be brought in, which pile up, whether it takes machines or a target -- each
---weighed at the price the solver puts on it, since that price is why the plan
---stands still. Amounts are read off the flows of the two plans; prices are
---the real plan's own objective terms, applied to both (the two solves can end
---under different price lists, and one list is what makes them comparable).
---
---The forcing itself is a lower limit the probe may miss at a price. What it
---pays for missing it is no cost of running the line and is left out; a probe
---that hardly moved the line at all has nothing to say.
---@param lines NormalizedProductionLine[]
---@param bridges NormalizedProductionLine[]
---@param constraints Constraint[] The real plan's.
---@param actual IdlePlan
---@param probe IdlePlan
---@param chain_end TypedName Recipe name of the forced line.
---@param level number The machine count the probe was to force on it.
---@return IdleCause? cause nil when the probe says nothing: the line did not move, or the forced plan is no dearer.
function M.compare(lines, bridges, constraints, actual, probe, chain_end, level)
    local end_key = vk.material(chain_end)
    local moved = (probe.machines[end_key] or 0) - (actual.machines[end_key] or 0)
    if not (moved > PROBE_MOVED * level) then return nil end

    ---@type table<string, TypedName>
    local typed_names = {}
    for _, constraint in ipairs(constraints) do
        typed_names[vk.material(constraint)] = to_typed_name(constraint)
    end

    -- What each plan takes from and lets out to the outside, per material.
    ---@param plan IdlePlan
    ---@return table<string, number> net Made less taken, per material key.
    ---@return number largest The plan's largest flow, on the solver's scale (rate).
    local function flows_of(plan)
        local net, largest = {}, 0
        for _, list in ipairs({ lines, bridges }) do
            for _, line in ipairs(list) do
                local amount = plan.machines[vk.material(line.recipe_typed_name)] or 0
                for _, product in ipairs(products_of(line)) do
                    local key = vk.material(product)
                    typed_names[key] = typed_names[key] or to_typed_name(product)
                    net[key] = (net[key] or 0) + amount * product.amount_per_second
                    largest = math.max(largest, amount * rate(product))
                end
                for _, ingredient in ipairs(ingredients_of(line)) do
                    local key = vk.material(ingredient)
                    typed_names[key] = typed_names[key] or to_typed_name(ingredient)
                    net[key] = (net[key] or 0) - amount * ingredient.amount_per_second
                    largest = math.max(largest, amount * rate(ingredient))
                end
            end
        end
        return net, largest
    end

    local groups = { "makeup", "import", "surplus", "machines", "target" }
    local group_of = {
        shortage_source = "makeup", initial_source = "import",
        surplus_sink = "surplus", final_sink = "surplus",
        recipe = "machines", bridge = "machines",
        elastic = "target", headroom = "target",
    }
    -- What each plan pays, per class and material, at the real plan's prices.
    ---@param plan IdlePlan
    ---@return table<string, table<string, number>> price By kind of item, then material key ("" for machines).
    local function prices_of(plan)
        local price = {}
        for _, group in ipairs(groups) do price[group] = {} end
        for key, primal in pairs(plan.primals) do
            local group = group_of[primal.kind]
            -- The forcing is the probe's own; missing it is not a cost of running the line.
            if group and not (group == "target" and primal.material == end_key) then
                local material = group == "machines" and "" or primal.material or ""
                local cost = (actual.primals[key] or primal).cost
                price[group][material] = (price[group][material] or 0) + cost * (plan.x[key] or 0)
            end
        end
        return price
    end

    local net_a, largest = flows_of(actual)
    local net_b = flows_of(probe)
    local price_a, price_b = prices_of(actual), prices_of(probe)
    local floor = RELATIVE_FLOOR * largest
    ---An item's change of flow on the solver's scale.
    ---@param item IdleCauseItem
    ---@return number
    local function weighed(item)
        return item.typed_name and item.amount / create_problem.amount_weight_of(item.typed_name) or 0
    end

    ---@type IdleCauseItem[]
    local items = {}
    for _, group in ipairs(groups) do
        local keys, seen = {}, {}
        for key in pairs(price_a[group]) do
            seen[key] = true
            keys[#keys + 1] = key
        end
        for key in pairs(price_b[group]) do
            if not seen[key] then keys[#keys + 1] = key end
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local amount = 0
            if group == "makeup" or group == "import" then
                amount = math.max(0, -(net_b[key] or 0)) - math.max(0, -(net_a[key] or 0))
            elseif group == "surplus" then
                amount = math.max(0, net_b[key] or 0) - math.max(0, net_a[key] or 0)
            end
            items[#items + 1] = {
                kind = group, typed_name = typed_names[key], amount = amount,
                cost = (price_b[group][key] or 0) - (price_a[group][key] or 0),
            }
        end
    end
    -- Dearest first. The order is total (kind and name break ties), so every
    -- machine reads the same list off the same pair of plans.
    table.sort(items, function(a, b)
        if a.cost ~= b.cost then return a.cost > b.cost end
        if a.kind ~= b.kind then return a.kind < b.kind end
        local a_key = a.typed_name and vk.material(a.typed_name) or ""
        local b_key = b.typed_name and vk.material(b.typed_name) or ""
        return a_key < b_key
    end)

    local added, saved = 0, 0
    for _, item in ipairs(items) do
        if item.cost > 0 then added = added + item.cost else saved = saved - item.cost end
    end
    if not (added > saved) then return nil end

    ---@type IdleCause
    local cause = { chain_end = chain_end, added = {}, saves_nothing = false }
    local dearest = items[1].cost
    for _, item in ipairs(items) do
        -- A material is named only where the flows show the change the price is for.
        local shown = item.kind == "machines" or item.kind == "target" or weighed(item) > floor
        if #cause.added < 3 and shown and item.cost > COMPARE_SHARE * dearest then
            cause.added[#cause.added + 1] = item
        end
    end
    if #cause.added == 0 then return nil end
    -- The leftover the chain would work up is as a rule worth far less than
    -- what working it up costs, so it is told by its flow, not by its share.
    local cheapest = items[#items]
    if cheapest.cost < 0 and cheapest.kind == "surplus" and weighed(cheapest) < -floor then
        cause.saved = cheapest
        cause.ratio = added / saved
        local leftover = math.max(0, net_a[vk.material(assert(cheapest.typed_name))] or 0)
        cause.exhausted = -cheapest.amount >= PROBE_EXHAUSTED * leftover or nil
    else
        cause.saves_nothing = saved <= COMPARE_SHARE * added
    end
    return cause
end

return M
