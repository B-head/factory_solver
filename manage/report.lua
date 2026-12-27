local acc = require "manage/accessor"
local bp = require "manage/blueprint"
local pre_solve = require "manage/pre_solve"
local save = require "manage/save"
local tn = require "manage/typed_name"
local cp = require "solver/create_problem"
local idle_lines = require "solver/idle_lines"
local vk = require "solver/var_key"

local M = {}

---Totals are pure functions of (research bonuses, solution): they take the
---force-scoped ResearchBonuses directly rather than a player_index so they can
---run with no player connected (the RCON smoke harness passes the force's
---bonuses). Callers in the GUI pass save.get_research_bonuses(player_index).
---Per-second values are returned as-is; time-scale conversion is the UI's job.
---@param bonuses ResearchBonuses
---@param solution Solution
---@return table<string, { typed_name: TypedName, amount_per_second: number, gross_per_second: number }>
---@return table<string, { typed_name: TypedName, amount_per_second: number, gross_per_second: number }>
---@return table<string, { typed_name: TypedName, amount_per_second: number, gross_per_second: number }>
function M.get_total_amounts(bonuses, solution)
    ---@type table<string, { typed_name: TypedName, amount_per_second: number, gross_per_second: number }>
    local item_totals = {}
    ---@type table<string, { typed_name: TypedName, amount_per_second: number, gross_per_second: number }>
    local fluid_totals = {}
    ---@type table<string, { typed_name: TypedName, amount_per_second: number, gross_per_second: number }>
    local virtual_totals = {}

    -- Items / virtuals / fluids are all aggregated per LP-variable identity
    -- (typed_name_to_variable_name) so quality variants of the same item
    -- (normal / uncommon / …) and temperature variants of the same fluid stay
    -- in their own buckets — collapsing them would hide recycling-loop flow
    -- that the LP has already solved as distinct variables.
    -- gross_per_second accumulates the sum of ABSOLUTE contributions while
    -- amount_per_second accumulates the signed net. The net of a recycled
    -- material is the small difference of large opposing flows, so its residual
    -- noise scales with the gross, not an absolute constant -- the totals UI
    -- divides by gross to decide negligibility (acc.is_negligible).
    local function add(bucket, typed_name, amount_per_second)
        local key = tn.typed_name_to_variable_name(typed_name)
        local entry = bucket[key]
        if entry then
            entry.amount_per_second = entry.amount_per_second + amount_per_second
            entry.gross_per_second = entry.gross_per_second + math.abs(amount_per_second)
        else
            bucket[key] = {
                typed_name = typed_name,
                amount_per_second = amount_per_second,
                gross_per_second = math.abs(amount_per_second),
            }
        end
    end

    -- Walk the same per-quality decomposed / fluid-resolved lines that the LP
    -- saw (pre_solve.to_normalized_production_lines), not the raw
    -- acc.normalize_production_line output. The decomposition step splits one
    -- recipe product into its per-quality cascade — without it, the LP sees
    -- (and balances) uncommon copper-plate as produced internally while the
    -- report's totals only credit normal copper-plate, leaving the uncommon
    -- consumption uncanceled and showing up as a phantom "basic ingredient".
    local normalized_lines = pre_solve.to_normalized_production_lines(solution.production_lines, bonuses)
    for _, n in ipairs(normalized_lines) do
        local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, n.recipe_typed_name)

        -- External source / sink recipes are factory boundaries, not internal
        -- producers/consumers, so they are excluded from the net here. A source
        -- only emits, so dropping it leaves the downstream consumption
        -- uncanceled -> the material lands in Initial Ingredients (it came from
        -- outside). A sink only consumes, so dropping it leaves the upstream
        -- production uncanceled -> the material lands in Final Products (it left
        -- the factory). Read from the is_source/is_sink flags propagated onto the
        -- normalized line, not by parsing the prototype name.
        if n.is_source or n.is_sink then
            goto continue_line
        end

        for _, amount in ipairs(n.products) do
            local filter_type = amount.type
            local name = amount.name
            local amount_per_second = amount.amount_per_second * quantity_of_machines_required

            if filter_type == "item" then
                add(item_totals, tn.create_typed_name("item", name, amount.quality), amount_per_second)
            elseif filter_type == "fluid" then
                add(fluid_totals, tn.create_typed_name("fluid", name, nil,
                    amount.minimum_temperature, amount.maximum_temperature),
                    amount_per_second)
            elseif filter_type == "virtual_material" then
                add(virtual_totals, tn.create_typed_name("virtual_material", name, amount.quality), amount_per_second)
            else
                add(virtual_totals, tn.create_typed_name("virtual_material", "<material-unknown>"), amount_per_second)
            end
        end

        for _, amount in ipairs(n.ingredients) do
            local filter_type = amount.type
            local name = amount.name
            local amount_per_second = amount.amount_per_second * quantity_of_machines_required

            if filter_type == "item" then
                add(item_totals, tn.create_typed_name("item", name, amount.quality), -amount_per_second)
            elseif filter_type == "fluid" then
                add(fluid_totals, tn.create_typed_name("fluid", name, nil,
                    amount.minimum_temperature, amount.maximum_temperature),
                    -amount_per_second)
            elseif filter_type == "virtual_material" then
                add(virtual_totals, tn.create_typed_name("virtual_material", name, amount.quality), -amount_per_second)
            else
                add(virtual_totals, tn.create_typed_name("virtual_material", "<material-unknown>"), amount_per_second)
            end
        end

        local fuel_amount = n.fuel_ingredient
        if fuel_amount then
            local filter_type = fuel_amount.type
            local name = fuel_amount.name
            local amount_per_second = fuel_amount.amount_per_second * quantity_of_machines_required

            if filter_type == "item" then
                add(item_totals, tn.create_typed_name("item", name, fuel_amount.quality), -amount_per_second)
            elseif filter_type == "fluid" then
                add(fluid_totals, tn.create_typed_name("fluid", name, fuel_amount.quality,
                    fuel_amount.minimum_temperature, fuel_amount.maximum_temperature),
                    -amount_per_second)
            elseif filter_type == "virtual_material" then
                add(virtual_totals, tn.create_typed_name("virtual_material", name, fuel_amount.quality), -amount_per_second)
            else
                add(virtual_totals, tn.create_typed_name("virtual_material", "<material-unknown>"), amount_per_second)
            end
        end

        -- Spent fuel (burnt_result) is a produced item, so it credits the item
        -- totals positively -- the counterpart to the fuel_ingredient debit
        -- above. Always an item (fluid fuels have no burnt_result), so no
        -- type branch is needed.
        local burnt = n.fuel_burnt_result
        if burnt then
            add(item_totals, tn.create_typed_name("item", burnt.name, burnt.quality),
                burnt.amount_per_second * quantity_of_machines_required)
        end

        -- Spent fluid (spent_fluid) is the fluid-fuel counterpart of the burnt
        -- result: a produced fluid, so it credits the fluid totals positively at
        -- its emitted point temperature -- the counterpart to the fluid-fuel debit.
        local spent = n.fuel_spent_fluid
        if spent then
            add(fluid_totals, tn.create_typed_name("fluid", spent.name, nil,
                    spent.minimum_temperature, spent.maximum_temperature),
                spent.amount_per_second * quantity_of_machines_required)
        end

        ::continue_line::
    end

    -- Temperature bridges are injected by the solver, not placed by the user, so
    -- they aren't in normalized_lines. They are a pure function of those lines, so
    -- regenerate them exactly as create_problem does and read each bridge's solved
    -- flow from quantity_of_machines_required -- the same metadata path the recipe
    -- lines above use for their machine count, with no raw_variables access. The
    -- same quality-decomposition shape: re-run the deterministic transform, then
    -- look the solved value up by recipe key. Folding them in cancels what the LP
    -- tied together: without it a producer's steam@500 and a consumer's
    -- steam@[15,1000] would each show as a non-zero net entry even though the
    -- bridge links them.
    for _, bridge_line in ipairs(cp.create_temperature_bridges(normalized_lines)) do
        local flow = save.get_quantity_of_machines_required(solution, bridge_line.recipe_typed_name)
        for _, ingredient in ipairs(bridge_line.ingredients) do
            add(fluid_totals, tn.create_typed_name("fluid", ingredient.name, nil,
                ingredient.minimum_temperature,
                ingredient.maximum_temperature),
                -flow * ingredient.amount_per_second)
        end
        for _, product in ipairs(bridge_line.products) do
            add(fluid_totals, tn.create_typed_name("fluid", product.name, nil,
                product.minimum_temperature,
                product.maximum_temperature),
                flow * product.amount_per_second)
        end
    end

    return item_totals, fluid_totals, virtual_totals
end

---@param bonuses ResearchBonuses
---@param solution Solution
---@return number
function M.get_total_power(bonuses, solution)
    local total = 0

    for _, line in ipairs(solution.production_lines) do
        local n = acc.normalize_production_line(line, bonuses)
        local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, line.recipe_typed_name)
        total = total + n.power_per_second * quantity_of_machines_required
    end

    return total
end

---@param bonuses ResearchBonuses
---@param solution Solution
---@return number
function M.get_total_pollution(bonuses, solution)
    local total = 0

    for _, line in ipairs(solution.production_lines) do
        local n = acc.normalize_production_line(line, bonuses)
        local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, line.recipe_typed_name)
        total = total + n.pollution_per_second * quantity_of_machines_required
    end

    return total
end

---Machines a plan needs, summed over the lines that have a real machine
---(bp.can_pipette, the lines "Totals to build" counts). The solver's own
---fractional counts, not whole machines: what two plans are compared by.
---@param solution Solution
---@return number
function M.get_total_machines(solution)
    local total = 0

    for _, line in ipairs(solution.production_lines) do
        if bp.can_pipette(line) then
            total = total + save.get_quantity_of_machines_required(solution, line.recipe_typed_name)
        end
    end

    return total
end

---What a solution takes in and gives out, as the results panel shows it: the
---net per material, without the ones that only carry solver residue (the same
---two floors as Final Products / Initial Ingredients).
---@param bonuses ResearchBonuses
---@param solution Solution
---@return table<string, { typed_name: TypedName, amount_per_second: number }> boundary Positive = left over or produced, negative = brought in.
---@return number[] scales The largest gross flow of each kind of material, in get_total_amounts order.
---@return table<string, integer> kinds Which of `scales` a boundary entry is measured by.
local function get_boundary(bonuses, solution)
    local boundary, scales, kinds = {}, {}, {}
    for kind, bucket in ipairs({ M.get_total_amounts(bonuses, solution) }) do
        local max_gross = 0
        for _, entry in pairs(bucket) do
            max_gross = math.max(max_gross, entry.gross_per_second)
        end
        for key, entry in pairs(bucket) do
            if not acc.is_negligible(entry.amount_per_second, entry.gross_per_second)
                and not acc.is_residual_gross(entry.gross_per_second, max_gross) then
                boundary[key] = entry
                kinds[key] = kind
            end
        end
        scales[kind] = max_gross
    end
    return boundary, scales, kinds
end

-- Two values closer than this (relative to the larger) read as unchanged: the
-- two plans are separate solves, and a flow neither of them meant to move still
-- differs by the solver's tolerance.
local compare_tolerance = 0.005

-- A change smaller than this share of the plan's largest flow is not listed. A
-- recipe the optimum does not use still runs at the solver's residue, and between
-- two solves that residue moves by any factor, so the relative test above lets it
-- through and sorts it to the top. Measured on 155 pairs of pyanodon plans: the
-- changes fall into two heaps, residue mostly below 1e-6 and real ones mostly
-- above 1e-4.
local compare_floor = 1e-5

---Set a solution that allows a surplus or a purchase against the plan it would
---have without either (Solution.surplus_baseline). Machines alone would mislead: a plan can get
---smaller because it makes less of something, so everything that enters or
---leaves the factory in a different amount is listed too.
---@param bonuses ResearchBonuses
---@param solution Solution
---@return SurplusComparison? comparison nil when there is nothing to compare (no marker, or a frozen solution).
function M.compare_with_surplus_baseline(bonuses, solution)
    if not (solution.surplus_allowed or solution.purchase_allowed) or solution.solver_state == "freeze" then
        return nil
    end
    if not pre_solve.honors_surplus_allowed(solution) then
        return { status = "unsupported" }
    end
    local baseline = solution.surplus_baseline
    if save.is_solving(solution) or not baseline or save.is_solving(baseline) then
        return { status = "calculating" }
    end
    if solution.solver_state ~= "finished" or baseline.solver_state ~= "finished" then
        return { status = "failed" }
    end

    local before, scales_before, kinds_before = get_boundary(bonuses, baseline)
    local after, scales_after, kinds_after = get_boundary(bonuses, solution)
    local keys = {}
    for key in pairs(before) do keys[#keys + 1] = key end
    for key in pairs(after) do
        if not before[key] then keys[#keys + 1] = key end
    end
    table.sort(keys)

    ---@param sign 1|-1
    ---@param is_allowed fun(solution: Solution, typed_name: TypedName): boolean
    ---@return SurplusComparisonFlow[]
    local function changed_flows(sign, is_allowed)
        local flows = {}
        for _, key in ipairs(keys) do
            local entry_before, entry_after = before[key], after[key]
            local a = entry_before and math.max(0, sign * entry_before.amount_per_second) or 0
            local b = entry_after and math.max(0, sign * entry_after.amount_per_second) or 0
            local change = math.max(a, b) > 0 and math.abs(b - a) / math.max(a, b) or 0
            local kind = kinds_after[key] or kinds_before[key]
            local floor = compare_floor * math.max(scales_before[kind], scales_after[kind])
            if change > compare_tolerance and math.abs(b - a) > floor then
                local typed_name = (entry_after or entry_before).typed_name
                flows[#flows + 1] = {
                    typed_name = typed_name, before = a, after = b,
                    change = change, is_allowed = is_allowed(solution, typed_name),
                    order = #flows + 1,
                }
            end
        end
        -- The marked materials first, then the largest relative change; `order`
        -- (the key order) settles ties, so every client lists the same rows.
        table.sort(flows, function(x, y)
            if x.is_allowed ~= y.is_allowed then return x.is_allowed end
            if x.change ~= y.change then return x.change > y.change end
            return x.order < y.order
        end)
        return flows
    end

    local machines_before, machines_after = M.get_total_machines(baseline), M.get_total_machines(solution)
    return {
        status = "ready",
        machines_before = machines_before,
        machines_after = machines_after,
        is_larger = not solution.purchase_allowed
            and machines_after > machines_before * (1 + compare_tolerance),
        power_before = M.get_total_power(bonuses, baseline),
        power_after = M.get_total_power(bonuses, solution),
        products = changed_flows(1, save.is_surplus_allowed),
        ingredients = changed_flows(-1, save.is_purchase_allowed),
    }
end

---Why the lines of a settled plan that run no machines stand still
---(solver/idle_lines.lua), keyed by the line's recipe key (var_key.material).
---Read off the finished plan's flows, so there is an answer only for a solution
---whose solve finished; a line that runs has no entry.
---
---The answer is kept on the solution (Solution.idle_reasons) because every row
---of the production table asks for its own line: the first asks for all of
---them. pre_solve.forwerd_solve drops it with the plan it was read off.
---
---Where the plan lets material out unused in front of idle lines, the flows do
---not say what makes working it up the dearer choice. The first read therefore
---also asks for a probe of each such chain (pre_solve.request_idle_probes); the
---answers arrive later, see M.get_idle_cause.
---@param bonuses ResearchBonuses
---@param solution Solution
---@return table<string, IdleReason>? reasons nil while there is no finished plan.
function M.get_idle_reasons(bonuses, solution)
    if solution.solver_state ~= "finished" then
        return nil
    end
    local reasons = solution.idle_reasons
    if not reasons then
        local lines = pre_solve.to_normalized_production_lines(solution.production_lines, bonuses)
        reasons = idle_lines.explain(lines, cp.create_temperature_bridges(lines),
            solution.quantity_of_machines_required, solution.constraints, solution.inactive_recipe_variables)
        solution.idle_reasons = reasons

        -- The ends of the idle chains a leftover sits in front of, in line order.
        local chain_ends, seen = {}, {}
        for _, line in ipairs(lines) do
            local reason = reasons[vk.material(line.recipe_typed_name)]
            local chain_end = reason and reason.chain_end
            if reason and chain_end and ((reason.leftover and #reason.leftover > 0)
                    or (reason.stops and #reason.stops > 0)) then
                local key = vk.material(chain_end)
                if not seen[key] then
                    seen[key] = true
                    chain_ends[#chain_ends + 1] = chain_end
                end
            end
        end
        pre_solve.request_idle_probes(solution, chain_ends, reasons)
    end
    return reasons
end

---What running the idle chain a line belongs to would cost, as the probe of
---that chain found it (solver/idle_lines.lua M.compare).
---@param solution Solution
---@param reason IdleReason The line's own reason, from M.get_idle_reasons.
---@return "ready"|"calculating"|"none" status "none": the chain is not probed, or its probe gave no answer.
---@return IdleCause? cause Set on "ready".
function M.get_idle_cause(solution, reason)
    local chain_end = reason.chain_end
    if not chain_end or not solution.idle_causes then return "none", nil end
    local key = vk.material(chain_end)
    local cause = solution.idle_causes[key]
    if cause then return "ready", cause end
    if cause == nil then
        for _, probe in ipairs(solution.idle_probes or {}) do
            if vk.material(probe.idle_probe_end) == key then return "calculating", nil end
        end
    end
    return "none", nil
end

---Every material the production lines make, once each in line order: what the
---player can allow to be left over. Named as the material's own row in the
---solve, i.e. per quality of a quality-module cascade and at the temperature a
---fluid is made at. External sources are left out (they supply no more than is
---used).
---@param bonuses ResearchBonuses
---@param solution Solution
---@return TypedName[]
function M.get_made_materials(bonuses, solution)
    local made, seen = {}, {}
    local function add(amount)
        if not amount then return end
        local typed_name = tn.create_typed_name(amount.type, amount.name, amount.quality,
            amount.minimum_temperature, amount.maximum_temperature)
        local key = tn.typed_name_to_variable_name(typed_name)
        if not seen[key] then
            seen[key] = true
            made[#made + 1] = typed_name
        end
    end
    for _, n in ipairs(pre_solve.to_normalized_production_lines(solution.production_lines, bonuses)) do
        if not n.is_source then
            for _, amount in ipairs(n.products) do add(amount) end
            add(n.fuel_burnt_result)
            add(n.fuel_spent_fluid)
        end
    end
    return made
end

---The made materials that a placed line also takes, in line order: what the
---player can allow to be bought (Solution.purchase_allowed). Without the marker
---the factory is expected to make them; an ingredient no line makes comes from
---outside anyway. A fluid is offered at the temperature it is made at, when some
---line accepts that.
---@param bonuses ResearchBonuses
---@param solution Solution
---@return TypedName[]
function M.get_buyable_materials(bonuses, solution)
    local taken = {}
    for _, n in ipairs(pre_solve.to_normalized_production_lines(solution.production_lines, bonuses)) do
        for _, amount in ipairs(n.ingredients) do taken[#taken + 1] = amount end
        if n.fuel_ingredient then taken[#taken + 1] = n.fuel_ingredient end
    end
    local buyable = {}
    for _, typed_name in ipairs(M.get_made_materials(bonuses, solution)) do
        for _, amount in ipairs(taken) do
            if tn.accepts_typed_name(amount, typed_name) then
                buyable[#buyable + 1] = typed_name
                break
            end
        end
    end
    return buyable
end

return M
