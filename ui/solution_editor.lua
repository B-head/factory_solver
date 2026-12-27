local flib_table = require "__flib__/table"
local flib_format = require "__flib__/format"
local fs_util = require "fs_util"
local acc = require "manage/accessor"
local nf = require "manage/number_format"
local pre_solve = require "manage/pre_solve"
local report = require "manage/report"
local save = require "manage/save"
local tn = require "manage/typed_name"
local vk = require "solver/var_key"
local common = require "ui/common"
local machine_setup = require "ui/machine_setup"
local quality_variants_adder = require "ui/quality_variants_adder"
local production_line_adder = require "ui/production_line_adder"

local headers = {
    "",
    { "factory-solver-header-recipe" },
    { "factory-solver-header-required" },
    { "factory-solver-header-machine" },
    { "factory-solver-header-products" },
    { "factory-solver-header-ingredients" },
    { "factory-solver-header-power" },
    { "factory-solver-header-pollution" },
    "",
}

local handlers = {}

-- Dim color applied to label captions on lines that create_problem flagged as
-- inactive (= not graph-connected to any user Constraint). The numeric values
-- on those lines already collapse to 0 via get_quantity_of_machines_required,
-- but tinting the labels makes the disabled state read at a glance.
local inactive_font_color = { 0.5, 0.5, 0.5 }
local active_font_color = { 1, 1, 1 }

-- How many names a sentence of the idle-line tooltip lists before it says
-- "and N more": a tooltip is read at a glance, and a pyanodon material can be
-- made or taken by a dozen placed lines.
local idle_list_limit = 3 -- the locale has a list template for 2 and for 3 names

---The name of what a virtual material / recipe stands for: a virtual has no
---localised name of its own, but it points at the prototype it was made from
---through its Factoriopedia card ("<run>nuclear-reactor" at the reactor
---entity). The kinds are the ones manage/virtual.lua uses for elem_tooltip.
---@param typed_name TypedName
---@return LocalisedString
local function virtual_name(typed_name)
    local elem_id = tn.typed_name_to_elem_id(typed_name)
    local prototype = nil
    if elem_id then
        if elem_id.type == "entity" then
            prototype = prototypes.entity[elem_id.name]
        elseif elem_id.type == "item" then
            prototype = prototypes.item[elem_id.name]
        elseif elem_id.type == "fluid" then
            prototype = prototypes.fluid[elem_id.name]
        elseif elem_id.type == "recipe" then
            prototype = prototypes.recipe[elem_id.name]
        elseif elem_id.type == "tile" then
            prototype = prototypes.tile[elem_id.name]
        end
    end
    return prototype and prototype.localised_name or typed_name.name
end

---A material or a recipe as it reads inside a sentence: its icon and its name.
---@param typed_name TypedName
---@param is_recipe boolean
---@return LocalisedString
local function craft_label(typed_name, is_recipe)
    -- Virtuals and fluids at a temperature can carry their own wording.
    ---@type LocalisedString?
    local name = tn.typed_name_to_tooltip(typed_name)
    if not name then
        if typed_name.type == "virtual_material" or typed_name.type == "virtual_recipe" then
            name = virtual_name(typed_name)
        elseif is_recipe then
            name = tn.typed_name_to_recipe(typed_name).localised_name
        else
            name = tn.typed_name_to_material(typed_name).localised_name
        end
    end
    local icon = "[img=" .. tn.get_sprite_path(typed_name) .. "] "
    if typed_name.type ~= "fluid" and typed_name.quality and typed_name.quality ~= "normal" then
        icon = icon .. "[quality=" .. typed_name.quality .. "] "
    end
    return { "", icon, name }
end

---Up to idle_list_limit names as one list; the list's punctuation is the
---locale's (a template per length, so no string depends on leading or trailing
---spaces surviving the .cfg parser).
---@param typed_names TypedName[]
---@param is_recipe boolean
---@return LocalisedString
local function craft_list(typed_names, is_recipe)
    local count = #typed_names
    if count == 1 then
        return craft_label(typed_names[1], is_recipe)
    end
    ---@type LocalisedString
    local list = { "factory-solver-idle-list-" .. math.min(count, idle_list_limit) }
    for i = 1, math.min(count, idle_list_limit) do
        list[#list + 1] = craft_label(typed_names[i], is_recipe)
    end
    if count > idle_list_limit then
        list[1] = "factory-solver-idle-list-more"
        list[#list + 1] = count - idle_list_limit
    end
    return list
end

---The tooltip text for a line that runs no machines (solver/idle_lines.lua):
---a heading, then one sentence per line of text. Every sentence is its own
---nested LocalisedString, so no level comes near the 20-parameter limit.
---What running the idle chain a line sits in would cost, as the probe of the
---chain found it (solver/idle_lines.lua M.compare): what it would use up, the
---dearest things it would take more of, and how the solver weighs the two.
---One nested LocalisedString, a sentence per line of text.
---@param cause IdleCause
---@param is_here boolean The line the text is for is the end of the chain itself.
---@return LocalisedString
local function idle_cause_text(cause, is_here)
    -- A probe that used the leftover up took more than working it up takes:
    -- what it names still holds, its amounts per unit of the leftover do not.
    local saved = not cause.exhausted and cause.saved or nil
    local end_label = craft_label(cause.chain_end, true)
    ---@type LocalisedString
    local text = { "" }
    if saved then
        local leftover = craft_label(assert(saved.typed_name), false)
        text[#text + 1] = is_here and { "factory-solver-idle-cause-leftover-here", leftover }
            or { "factory-solver-idle-cause-leftover", end_label, leftover }
    else
        text[#text + 1] = is_here and { "factory-solver-idle-cause-other-here" }
            or { "factory-solver-idle-cause-other", end_label }
    end
    local has_makeup = false
    for _, item in ipairs(cause.added) do
        local typed_name = item.typed_name
        ---@type LocalisedString
        local line = nil
        if item.kind == "machines" then
            line = { "factory-solver-idle-cause-machines" }
        elseif typed_name and item.kind == "target" then
            local is_recipe = typed_name.type == "recipe" or typed_name.type == "virtual_recipe"
            line = { "factory-solver-idle-cause-target", craft_label(typed_name, is_recipe) }
        elseif typed_name then
            -- An amount only where there is a leftover to count it against.
            ---@type LocalisedString
            local amount = ""
            if saved and item.amount > 0 then
                amount = { "factory-solver-idle-cause-amount",
                    common.format_compared_number(item.amount / -saved.amount) }
            end
            line = { "factory-solver-idle-cause-" .. item.kind, craft_label(typed_name, false), amount }
            has_makeup = has_makeup or item.kind == "makeup"
        end
        if line then
            text[#text + 1] = "\n"
            text[#text + 1] = line
        end
    end
    text[#text + 1] = "\n"
    if saved then
        text[#text + 1] = { "factory-solver-idle-cause-ratio", common.format_compared_number(assert(cause.ratio)) }
    elseif cause.saves_nothing then
        text[#text + 1] = { "factory-solver-idle-cause-nothing" }
    else
        text[#text + 1] = { "factory-solver-idle-cause-dearer" }
    end
    if has_makeup then
        text[#text + 1] = "\n"
        text[#text + 1] = { "factory-solver-idle-cause-makeup-note" }
    end
    return text
end

---@param reason IdleReason
---@param is_here boolean? The line is the end of its own idle chain.
---@param status "ready"|"calculating"|"none"? Of the probe of that chain (manage/report.lua get_idle_cause).
---@param cause IdleCause? What the probe found, on "ready".
---@return LocalisedString
local function idle_reason_text(reason, is_here, status, cause)
    ---@type LocalisedString[]
    local sentences = {}
    if reason.kind == "disconnected" then
        sentences[#sentences + 1] = { "factory-solver-idle-disconnected" }
    elseif reason.kind == "limited" then
        local limited_by = assert(reason.limited_by)
        local is_recipe = limited_by.type == "recipe" or limited_by.type == "virtual_recipe"
        sentences[#sentences + 1] = { "factory-solver-idle-limited", craft_label(limited_by, is_recipe) }
    elseif reason.kind == "other_supply" then
        local supplied = assert(reason.supplied)
        for i = 1, math.min(#supplied, idle_list_limit) do
            local material = supplied[i]
            local label = craft_label(material.typed_name, false)
            if #material.lines > 0 and material.imported then
                sentences[#sentences + 1] = { "factory-solver-idle-supplied-by-lines-and-outside",
                    label, craft_list(material.lines, true) }
            elseif #material.lines > 0 then
                sentences[#sentences + 1] = { "factory-solver-idle-supplied-by-lines",
                    label, craft_list(material.lines, true) }
            elseif material.imported then
                sentences[#sentences + 1] = { "factory-solver-idle-supplied-from-outside", label }
            else
                sentences[#sentences + 1] = { "factory-solver-idle-supplied-unknown", label }
            end
        end
    else
        sentences[#sentences + 1] = { reason.no_products and "factory-solver-idle-no-products"
            or "factory-solver-idle-no-use" }
        if reason.takers and #reason.takers > 0 then
            sentences[#sentences + 1] = { "factory-solver-idle-takers", craft_list(reason.takers, true) }
        end
        local stops = reason.stops or {}
        local has_leftover = (reason.leftover and #reason.leftover > 0) or #stops > 0
        if status == "ready" and cause then
            -- The probe says what makes running the chain the dearer choice;
            -- where the leftover sits is part of that sentence.
            sentences[#sentences + 1] = idle_cause_text(cause, is_here == true)
        else
            if reason.leftover and #reason.leftover > 0 then
                sentences[#sentences + 1] = { "factory-solver-idle-leftover", craft_list(reason.leftover, false) }
            end
            for i = 1, math.min(#stops, idle_list_limit) do
                sentences[#sentences + 1] = { "factory-solver-idle-stop",
                    craft_label(stops[i].typed_name, false), craft_list(stops[i].lines, true) }
            end
            if status == "calculating" then
                sentences[#sentences + 1] = { "factory-solver-idle-cause-calculating" }
            elseif has_leftover then
                -- Material is at hand and the plan does not work it up: at an
                -- optimum that is a comparison of costs. All there is to say
                -- when no probe names the dear part.
                sentences[#sentences + 1] = { "factory-solver-idle-leftover-why" }
            end
        end
    end
    if reason.missing and #reason.missing > 0 then
        local materials = {}
        for _, material in ipairs(reason.missing) do materials[#materials + 1] = material.typed_name end
        sentences[#sentences + 1] = { "factory-solver-idle-missing", craft_list(materials, false) }
    end
    if reason.kind == "no_use" and not reason.no_products then
        sentences[#sentences + 1] = { "factory-solver-idle-no-use-hint" }
    end

    ---@type LocalisedString
    local text = { "", { "factory-solver-idle-heading" } }
    for _, sentence in ipairs(sentences) do
        text[#text + 1] = "\n"
        text[#text + 1] = sentence
    end
    return text
end

---@param solution Solution
---@param typed_name TypedName
---@return boolean
local function is_line_inactive(solution, typed_name)
    local set = solution.inactive_recipe_variables
    if not set then return false end
    local variable_name = vk.material(typed_name)
    return set[variable_name] == true
end

---@param event EventDataTrait
function handlers.make_production_line_table(event)
    local elem = event.element
    local solution = save.get_selected_solution(event.player_index)
    local relation_to_recipes = save.get_relation_to_recipes(event.player_index)

    elem.clear()
    if not solution then
        return
    elseif #solution.production_lines == 0 then
        return
    end

    -- Products (5) / Ingredients (6) column order. is_recipe_io_placement_swapped
    -- is true by default (ingredients first, engine order) and false when the
    -- player opts into "Classic Product / Ingredient placement". Work on a local
    -- copy so the shared module `headers` table is never mutated (it is read by
    -- every player's render).
    local swap = common.is_recipe_io_placement_swapped(event.player_index)
    local ordered_headers = flib_table.shallow_copy(headers)
    if swap then
        ordered_headers[5], ordered_headers[6] = ordered_headers[6], ordered_headers[5]
    end

    -- Row order. is_production_line_order_reversed is true by default (rows
    -- reversed so newly appended lines surface at the top, engine ingredient-to-
    -- product flow) and false when the player opts into "Classic top-to-bottom
    -- order". Display-only — the shared production_lines array keeps its canonical
    -- order, and line_index below stays the true array index so move/delete/add
    -- handlers are unaffected.
    local reversed = common.is_production_line_order_reversed(event.player_index)

    for _, value in ipairs(ordered_headers) do
        local def = {
            type = "label",
            style = "bold_label",
            caption = value,
        }
        fs_util.add_gui(elem, def)
    end

    local bonuses = save.get_research_bonuses(event.player_index)
    local n_lines = #solution.production_lines
    for k = 1, n_lines do
        local line_index = reversed and (n_lines - k + 1) or k
        local line = solution.production_lines[line_index]
        local recipe = tn.typed_name_to_recipe(line.recipe_typed_name)
        local machine = tn.typed_name_to_machine(line.machine_typed_name)
        local n, effectivity = acc.normalize_production_line(line, bonuses)
        -- Resolve bare fluid temperatures (product -> default, ingredient ->
        -- [default,max]) the same way the LP does, so the per-line slots show the
        -- concrete temperature instead of a blank "bare" label. A blank
        -- temperature then means only one thing in the UI: a temperature-agnostic
        -- (aggregate) constraint. normalize_production_line returns a fresh table,
        -- so the in-place mutation is local to this render.
        pre_solve.resolve_bare_fluids({ n })
        local recipe_tags = flib_table.deep_merge { { line_index = line_index }, line }

        do
            local def = {
                type = "flow",
                direction = "vertical",
                {
                    type = "sprite-button",
                    style = "mini_button",
                    sprite = "utility/speed_up",
                    tooltip = common.op_hints.move_row(),
                    tags = {
                        line_index = line_index,
                        direction = "up",
                    },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_move_production_line_click,
                    },
                },
                {
                    type = "sprite-button",
                    style = "mini_button",
                    sprite = "utility/speed_down",
                    tooltip = common.op_hints.move_row(),
                    tags = {
                        line_index = line_index,
                        direction = "down",
                    },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_move_production_line_click,
                    },
                },
            }
            fs_util.add_gui(elem, def)
        end

        do
            local typed_name = line.recipe_typed_name
            local is_hidden = acc.is_hidden(recipe)
            local is_unresearched = acc.is_unresearched(recipe, relation_to_recipes)

            -- Recipe button intentionally has no paste_target tag: Shift+
            -- Click flows past the early-return below and falls into the
            -- existing left/right handling (open machine_setup / add
            -- constraint). Copying machine settings off the recipe icon
            -- would be ambiguous (which mode?), so the entry points are
            -- restricted to the machine / substrate / module icons.
            local def = common.create_decorated_sprite_button {
                typed_name = typed_name,
                is_hidden = is_hidden,
                is_unresearched = is_unresearched,
                tags = flib_table.deep_merge { recipe_tags, { is_recipe_icon = true } },
                handler = {
                    [defines.events.on_gui_click] = handlers.on_production_line_recipe_click,
                },
            }
            common.append_tooltip_line(def, common.op_hints.recipe_icon())
            fs_util.add_gui(elem, def)
        end

        do
            local def = {
                type = "label",
                tooltip = { "factory-solver-required-tooltip" },
                tags = {
                    result_typed_name = line.recipe_typed_name,
                },
                handler = {
                    on_added = handlers.update_machines_required,
                    on_amount_unit_changed = handlers.update_machines_required,
                    on_calculation_changed = handlers.update_machines_required,
                    -- What a line that runs no machines says arrives in two
                    -- steps: the reason with the plan, its cause a solve later.
                    on_idle_cause_settled = handlers.update_machines_required,
                },
            }
            fs_util.add_gui(elem, def)
        end

        do
            local buttons = {}
            local machine_typed_name = line.machine_typed_name
            local is_hidden = acc.is_hidden(machine)
            local is_unresearched = acc.is_unresearched(machine, relation_to_recipes)

            -- Plant lines show their real, user-selectable agricultural-tower-
            -- type machine here (see manage/virtual.lua's create_plant_virtual)
            -- same as any other machine, ADDITIONALLY alongside the substrate
            -- tile button further below (which surfaces the separate, tower-
            -- independent choice of which soil tile the plant grows on).
            if line.substrate_tile_name then
                -- Plant production lines surface their selected substrate as
                -- a tile sprite in the machine cell so it's readable at a
                -- glance without opening machine_setup. Clicking routes
                -- through the same recipe-click handler so the same dialog
                -- opens, where Substrate section lets the user switch.
                local def = {
                    type = "sprite-button",
                    style = "flib_slot_button_default",
                    sprite = "tile/" .. line.substrate_tile_name,
                    elem_tooltip = { type = "tile", name = line.substrate_tile_name },
                    tooltip = common.op_hints.machine_icon(),
                    tags = flib_table.deep_merge { recipe_tags, { paste_target = "machine_fuel" } },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_recipe_click,
                    },
                }
                table.insert(buttons, def)
            end

            -- Spoilage virtual recipes share the same convention: there is
            -- no real machine that performs spoilage, so virtual.lua plugs
            -- an entity-unknown sentinel into machine_typed_name and we hide
            -- it here. The recipe icon mirrors the spoil_result item so the
            -- picker entry looks like "this thing turns into <result>".
            --
            -- Guard with `object_name == nil` first: real LuaRecipePrototype
            -- userdata raises on access to unknown keys, so probing
            -- `recipe.is_spoilage` directly would crash for every non-virtual
            -- recipe. Plain-table VirtualRecipes have no `object_name`.
            local is_spoilage_recipe = recipe and recipe.object_name == nil
                and recipe.is_spoilage == true
            -- Source / sink virtual recipes are equally machineless (entity-
            -- unknown sentinel). Hide the machine button like spoilage, but
            -- they get no placeholder sprite below -- the source/sink overlay
            -- on the recipe icon already conveys what the row does.
            local is_source_sink_recipe = recipe and recipe.object_name == nil
                and (recipe.is_source == true or recipe.is_sink == true)
            if not is_spoilage_recipe and not is_source_sink_recipe then
                local def = common.create_decorated_sprite_button {
                    typed_name = machine_typed_name,
                    is_hidden = is_hidden,
                    is_unresearched = is_unresearched,
                    tags = flib_table.deep_merge { recipe_tags, { paste_target = "machine_fuel" } },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_recipe_click,
                    },
                }
                common.append_tooltip_line(def, common.op_hints.machine_icon())
                table.insert(buttons, def)
            end

            local total_modules = acc.get_total_modules(machine, line.machine_typed_name.quality, line
                .module_typed_names, line.affected_by_beacons)
            local split = acc.split_total_modules_by_effectiveness(recipe, machine, total_modules)

            for name, qualities in pairs(split) do
                for quality, counts in pairs(qualities) do
                    local module_typed_name = tn.create_typed_name("item", name, quality)
                    local module_tags = flib_table.deep_merge { recipe_tags, { paste_target = "module_beacon" } }
                    -- Effective contribution first, then the ineffective
                    -- sub-count as a separate slot so partial masking is
                    -- visible at-a-glance without collapsing into one
                    -- ambiguous total.
                    if counts.effective > 0 then
                        local def = common.create_decorated_sprite_button {
                            typed_name = module_typed_name,
                            number = counts.effective,
                            tags = module_tags,
                            handler = {
                                [defines.events.on_gui_click] = handlers.on_production_line_recipe_click,
                            },
                        }
                        common.append_tooltip_line(def, common.op_hints.module_aggregate())
                        table.insert(buttons, def)
                    end
                    if counts.ineffective > 0 then
                        local def = common.create_decorated_sprite_button {
                            typed_name = module_typed_name,
                            number = counts.ineffective,
                            top_right_sprite = "utility/warning_icon",
                            tags = module_tags,
                            handler = {
                                [defines.events.on_gui_click] = handlers.on_production_line_recipe_click,
                            },
                        }
                        common.append_tooltip_line(def, { "factory-solver-module-no-effect-here" })
                        common.append_tooltip_line(def, common.op_hints.module_aggregate())
                        table.insert(buttons, def)
                    end
                end
            end

            if is_spoilage_recipe then
                -- Spoilage virtual recipes use a clock sprite in place of a
                -- real machine: there is no entity that performs spoilage,
                -- so the clock conveys "time-driven decay" while still
                -- filling the machine cell so the row visually lines up
                -- with the rest of the table. Same click target as the
                -- substrate button above for consistency.
                local def = {
                    type = "sprite-button",
                    style = "flib_slot_button_default",
                    sprite = "utility/clock",
                    tooltip = common.op_hints.recipe_clock(),
                    tags = recipe_tags,
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_recipe_click,
                    },
                }
                table.insert(buttons, def)
            end

            local def = {
                type = "table",
                column_count = 4,
                children = buttons,
            }
            fs_util.add_gui(elem, def)
        end

        local function emit_products()
            local buttons = {}
            -- Mirror pre_solve.to_normalized_production_lines: split each
            -- product into the per-quality cascade the LP actually sees, so the
            -- UI reflects what the solver is solving. Decomposition is output-
            -- only — ingredients/fuel below stay single-quality.
            local unlocked = bonuses and bonuses.unlocked_qualities or nil
            for _, product in ipairs(n.products) do
                for _, amount in ipairs(pre_solve.quality_decomposition(product, effectivity.quality, unlocked)) do
                    local typed_name = tn.create_typed_name(
                        amount.type, amount.name, amount.quality,
                        amount.minimum_temperature, amount.maximum_temperature)
                    local craft = tn.typed_name_to_material(typed_name)
                    local is_hidden = acc.is_hidden(craft)
                    local is_unresearched = acc.is_unresearched(craft, relation_to_recipes)

                    local def = common.create_decorated_sprite_button {
                        typed_name = typed_name,
                        is_hidden = is_hidden,
                        is_unresearched = is_unresearched,
                        tags = {
                            line_index = line_index,
                            typed_name = typed_name,
                            is_product = true,
                            result_typed_name = line.recipe_typed_name,
                            raw_amount = amount.amount_per_second,
                        },
                        handler = {
                            [defines.events.on_gui_click] = handlers.on_production_line_inout_click,
                            on_added = handlers.update_amount,
                            on_amount_unit_changed = handlers.update_amount,
                            on_calculation_changed = handlers.update_amount,
                        },
                    }
                    common.append_surplus_allowed_mark(def, typed_name)
                    common.append_tooltip_line(def, common.op_hints.product())
                    table.insert(buttons, def)
                end
            end

            -- Spent fuel (burnt_result) is a produced item, so it shares the
            -- Products column with recipe outputs. Unlike recipe products it is
            -- NOT quality-decomposed: the spent cell is a deterministic 1:1
            -- byproduct of the fuel burned, not a module-quality cascade (it
            -- lives in its own line field for exactly this reason).
            if n.fuel_burnt_result then
                local amount = n.fuel_burnt_result
                local typed_name = tn.create_typed_name("item", amount.name, amount.quality)
                local craft = tn.typed_name_to_material(typed_name)
                local is_hidden = acc.is_hidden(craft)
                local is_unresearched = acc.is_unresearched(craft, relation_to_recipes)

                local def = common.create_decorated_sprite_button {
                    typed_name = typed_name,
                    is_hidden = is_hidden,
                    is_unresearched = is_unresearched,
                    tags = {
                        line_index = line_index,
                        typed_name = typed_name,
                        is_product = true,
                        result_typed_name = line.recipe_typed_name,
                        raw_amount = amount.amount_per_second,
                    },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_inout_click,
                        on_added = handlers.update_amount,
                        on_amount_unit_changed = handlers.update_amount,
                        on_calculation_changed = handlers.update_amount,
                    },
                }
                common.append_surplus_allowed_mark(def, typed_name)
                common.append_tooltip_line(def, common.op_hints.product())
                table.insert(buttons, def)
            end

            -- Spent fluid (spent_fluid) is the fluid-fuel counterpart of the spent
            -- cell above: also a produced material sharing the Products column, and
            -- likewise not quality-decomposed. It carries the emitted point
            -- temperature, so build its typed_name with the range fields.
            if n.fuel_spent_fluid then
                local amount = n.fuel_spent_fluid
                local typed_name = tn.create_typed_name("fluid", amount.name, amount.quality,
                    amount.minimum_temperature, amount.maximum_temperature)
                local craft = tn.typed_name_to_material(typed_name)
                local is_hidden = acc.is_hidden(craft)
                local is_unresearched = acc.is_unresearched(craft, relation_to_recipes)

                local def = common.create_decorated_sprite_button {
                    typed_name = typed_name,
                    is_hidden = is_hidden,
                    is_unresearched = is_unresearched,
                    tags = {
                        line_index = line_index,
                        typed_name = typed_name,
                        is_product = true,
                        result_typed_name = line.recipe_typed_name,
                        raw_amount = amount.amount_per_second,
                    },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_inout_click,
                        on_added = handlers.update_amount,
                        on_amount_unit_changed = handlers.update_amount,
                        on_calculation_changed = handlers.update_amount,
                    },
                }
                common.append_surplus_allowed_mark(def, typed_name)
                common.append_tooltip_line(def, common.op_hints.product())
                table.insert(buttons, def)
            end

            local def = {
                type = "table",
                column_count = 8,
                children = buttons,
            }
            fs_util.add_gui(elem, def)
        end

        local function emit_ingredients()
            local buttons = {}
            for _, amount in ipairs(n.ingredients) do
                local typed_name = tn.create_typed_name(
                    amount.type, amount.name, amount.quality,
                    amount.minimum_temperature, amount.maximum_temperature)
                local craft = tn.typed_name_to_material(typed_name)
                local is_hidden = acc.is_hidden(craft)
                local is_unresearched = acc.is_unresearched(craft, relation_to_recipes)

                local def = common.create_decorated_sprite_button {
                    typed_name = typed_name,
                    is_hidden = is_hidden,
                    is_unresearched = is_unresearched,
                    tags = {
                        line_index = line_index,
                        typed_name = typed_name,
                        is_product = false,
                        result_typed_name = line.recipe_typed_name,
                        raw_amount = amount.amount_per_second,
                    },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_inout_click,
                        on_added = handlers.update_amount,
                        on_amount_unit_changed = handlers.update_amount,
                        on_calculation_changed = handlers.update_amount,
                    },
                }
                common.append_purchase_allowed_mark(def, typed_name)
                common.append_tooltip_line(def, common.op_hints.ingredient())
                table.insert(buttons, def)
            end

            local def = {
                type = "table",
                column_count = 8,
                children = buttons,
            }
            fs_util.add_gui(elem, def)
        end

        -- Emit the two slot columns in the order the swap setting dictates. The
        -- header row above was reordered to match, so the columns stay aligned.
        if swap then
            emit_ingredients()
            emit_products()
        else
            emit_products()
            emit_ingredients()
        end

        do
            local children = {}

            if not n.fuel_ingredient or acc.is_generator(machine) then
                local def = {
                    type = "label",
                    tags = {
                        result_typed_name = line.recipe_typed_name,
                        raw_amount = n.power_per_second,
                        -- Rocket silos report a full-power figure (the launch
                        -- animation toggles full / no draw in phases we can't
                        -- time at runtime, so the real average is lower);
                        -- update_power appends a caveat note to the tooltip.
                        is_rocket_silo = machine.type == "rocket-silo",
                    },
                    handler = {
                        on_added = handlers.update_power,
                        on_amount_unit_changed = handlers.update_power,
                        on_calculation_changed = handlers.update_power,
                    },
                }
                table.insert(children, def)
            end

            if n.fuel_ingredient then
                local ftn = assert(line.fuel_typed_name)
                local fuel = tn.typed_name_to_material(ftn)
                local is_hidden = acc.is_hidden(fuel)
                local is_unresearched = acc.is_unresearched(fuel, relation_to_recipes)

                local def = common.create_decorated_sprite_button {
                    typed_name = ftn,
                    is_hidden = is_hidden,
                    is_unresearched = is_unresearched,
                    tags = {
                        line_index = line_index,
                        typed_name = ftn,
                        is_product = false,
                        result_typed_name = line.recipe_typed_name,
                        raw_amount = n.fuel_ingredient.amount_per_second,
                    },
                    handler = {
                        [defines.events.on_gui_click] = handlers.on_production_line_inout_click,
                        on_added = handlers.update_amount,
                        on_amount_unit_changed = handlers.update_amount,
                        on_calculation_changed = handlers.update_amount,
                    },
                }
                common.append_purchase_allowed_mark(def, ftn)
                common.append_tooltip_line(def, common.op_hints.ingredient())
                table.insert(children, def)
            end

            local def = {
                type = "flow",
                style = "factory_solver_centering_horizontal_flow",
                children = children,
            }
            fs_util.add_gui(elem, def)
        end

        do
            local pollution = n.pollution_per_second

            local def = {
                type = "label",
                tags = {
                    result_typed_name = line.recipe_typed_name,
                    raw_amount = pollution,
                },
                handler = {
                    on_added = handlers.update_pollution,
                    on_amount_unit_changed = handlers.update_pollution,
                    on_calculation_changed = handlers.update_pollution,
                },
            }
            fs_util.add_gui(elem, def)
        end

        do
            local def = {
                type = "sprite-button",
                style = "mini_tool_button_red",
                sprite = "utility/close",
                hovered_sprite = "utility/close_black",
                clicked_sprite = "utility/close_black",
                tooltip = { "factory-solver-remove-production-line" },
                tags = {
                    line_index = line_index,
                },
                handler = {
                    [defines.events.on_gui_click] = handlers.on_remove_production_line
                },
            }
            fs_util.add_gui(elem, def)
        end
    end
end

---@param event EventDataTrait
function handlers.update_machines_required(event)
    local elem = event.element
    local tags = elem.tags
    local solution = assert(save.get_selected_solution(event.player_index))

    local result_typed_name = tags.result_typed_name --[[@as TypedName]]
    local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, result_typed_name)
    elem.caption = flib_format.number(quantity_of_machines_required, true, 5)
    elem.style.font_color = is_line_inactive(solution, result_typed_name)
        and inactive_font_color or active_font_color

    -- A line that runs no machines says why, below what the number means.
    local reasons = report.get_idle_reasons(save.get_research_bonuses(event.player_index), solution)
    local reason = reasons and reasons[vk.material(result_typed_name)]
    if reason then
        local status, cause = report.get_idle_cause(solution, reason)
        local is_here = reason.chain_end ~= nil
            and vk.material(reason.chain_end) == vk.material(result_typed_name)
        elem.tooltip = { "", { "factory-solver-required-tooltip" }, "\n\n",
            idle_reason_text(reason, is_here, status, cause) }
    else
        elem.tooltip = { "factory-solver-required-tooltip" }
    end
end

---@param event EventDataTrait
function handlers.update_amount(event)
    local elem = event.element
    local tags = elem.tags
    local player_data = save.get_player_data(event.player_index)
    local solution = assert(save.get_selected_solution(event.player_index))

    local result_typed_name = tags.result_typed_name --[[@as TypedName]]
    local typed_name = tags.typed_name --[[@as TypedName]]
    local raw_amount = tags.raw_amount --[[@as number]]
    local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, result_typed_name)
    -- Pre-round to the material kind's display grid (nf.round_for_kind) so the
    -- slot's engine number formatting -- which SI-abbreviates and FLOORS -- is
    -- a no-op: a true 60 solved to 59.9999996 lands on 60, not "59.9". An
    -- inactive line solves to 0, which round_for_kind keeps a clean 0.
    elem.number = nf.round_for_kind(
        fs_util.to_scale(raw_amount, player_data.time_scale) * quantity_of_machines_required,
        nf.kind_for_material(typed_name))
end

---@param event EventDataTrait
function handlers.update_power(event)
    local elem = event.element
    local tags = elem.tags
    local player_data = save.get_player_data(event.player_index)
    local solution = assert(save.get_selected_solution(event.player_index))

    local result_typed_name = tags.result_typed_name --[[@as TypedName]]
    local raw_amount = tags.raw_amount --[[@as number]]
    local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, result_typed_name)
    local total = raw_amount * quantity_of_machines_required
    elem.caption = common.format_power(fs_util.to_scale(total, player_data.time_scale))
    -- The caption is energy per the selected time unit; the tooltip carries the
    -- time-scale-independent figure in watts, plus the rocket-silo caveat.
    local watts = common.format_power(total, "W")
    if tags.is_rocket_silo then
        elem.tooltip = { "", watts, "\n", { "factory-solver-rocket-silo-power-note" } }
    else
        elem.tooltip = watts
    end
    elem.style.font_color = is_line_inactive(solution, result_typed_name)
        and inactive_font_color or active_font_color
end

---@param event EventDataTrait
function handlers.update_pollution(event)
    local elem = event.element
    local tags = elem.tags
    local player_data = save.get_player_data(event.player_index)
    local solution = assert(save.get_selected_solution(event.player_index))

    local result_typed_name = tags.result_typed_name --[[@as TypedName]]
    local raw_amount = tags.raw_amount --[[@as number]]
    local quantity_of_machines_required = save.get_quantity_of_machines_required(solution, result_typed_name)
    local amount = fs_util.to_scale(raw_amount, player_data.time_scale) * quantity_of_machines_required
    elem.caption = flib_format.number(amount, true, 5)
    elem.style.font_color = is_line_inactive(solution, result_typed_name)
        and inactive_font_color or active_font_color
end

---@param event EventData.on_gui_click
function handlers.on_production_line_recipe_click(event)
    -- Shift+Click is the Factorio copy/paste vocabulary (Shift+Right=copy,
    -- Shift+Left=paste) and we route those before anything else — including
    -- the Factoriopedia / open-dialog / add-constraint paths — so the
    -- modifier is unambiguous. Buttons that carry a paste_target tag
    -- (machine / substrate / aggregated module icons) dispatch to the
    -- copy/paste handler; the recipe and clock icons land on the
    -- disabled-feedback path so Shift+Click doesn't silently fall through
    -- to "open dialog" / "add constraint", which feels misleading on an
    -- icon that visually resembles the copy/paste-capable ones.
    if event.shift then
        if event.element.tags.paste_target then
            handlers.on_clipboard_shift_click(event)
        else
            handlers.on_clipboard_disabled_click(event)
        end
        return
    end

    -- Alt+Right has no defined meaning here (Alt+Left is Factoriopedia),
    -- but the normal right-click branch below would otherwise add a
    -- constraint — surprising when the user clearly held a modifier to
    -- signal a different intent. The engine's press-down click sound has
    -- already fired by the time this handler runs; layering cannot_build
    -- on top distinguishes the rejection from a regular click.
    if event.alt and event.button == defines.mouse_button_type.right then return end

    -- Factoriopedia and the normal left/right branches rely on the engine's
    -- press-down `left_click_sound` for click feedback — no handler-side
    -- play_sound is needed here. Only the shift/alt rejection paths layer
    -- their own sound on top of the engine click.
    if common.try_open_factoriopedia(event) then return end

    local tags = event.element.tags
    if event.button == defines.mouse_button_type.left then
        if tags.is_recipe_icon then
            -- The recipe icon's left-click is the quality-variants entry point;
            -- with the quality feature off it has nothing to open, so it stays
            -- inert. Machine settings remain reachable via the machine /
            -- substrate / clock buttons in the same cell, so this drops only a
            -- redundant path rather than removing access.
            if script.feature_flags.quality then
                local recipe_typed_name = tags.recipe_typed_name --[[@as TypedName]]
                common.open_gui(event.player_index, true, quality_variants_adder, {
                    line_index = tags.line_index,
                    recipe_typed_name = recipe_typed_name,
                    source_quality = recipe_typed_name.quality,
                })
            end
        else
            common.open_gui(event.player_index, true, machine_setup, tags)
        end
    elseif event.button == defines.mouse_button_type.right then
        local solution = assert(save.get_selected_solution(event.player_index))

        local typed_name = tags.recipe_typed_name --[[@as TypedName]]
        save.new_constraint(solution, typed_name)

        local root = assert(common.find_root_element(event.player_index, "factory_solver_main_window"))
        fs_util.dispatch_to_subtree(root, "on_constraint_changed", data)
    end
end

---Feedback path for Shift+Click on a sprite-button that doesn't participate
---in the copy/paste flow (recipe / clock / products / ingredients / fuel).
---The icons share the slot-button look with the copy/paste-capable ones,
---so silently falling through to "open dialog" / "add constraint" reads as
---a bug. This handler matches the cannot-build audio cue and surfaces a
---short flying text so the user understands the action was intentionally
---rejected, not just ignored.
---@param event EventData.on_gui_click
function handlers.on_clipboard_disabled_click(event)
    local player = game.players[event.player_index]
    player.create_local_flying_text {
        text = { "factory-solver-clipboard-not-applicable" },
        create_at_cursor = true,
    }
    player.play_sound { path = "utility/cannot_build" }
end

---Shift+Right copies machine settings off the clicked button's row, with
---the mode pinned by which icon was clicked (machine/substrate → machine
---and fuel; module → modules and beacons). Shift+Left pastes the previously
---copied clipboard onto the clicked row, applying only the subset the
---clipboard's mode designates. Click target at paste time does *not*
---influence the applied subset — the clipboard remembers what was copied.
---Feedback runs through create_local_flying_text (Factorio 2.0 replacement
---for the removed flying-text entity); the call is per-player local and
---safe to invoke unconditionally on every client.
---@param event EventData.on_gui_click
function handlers.on_clipboard_shift_click(event)
    local tags = event.element.tags
    local line_index = tags.line_index --[[@as integer]]
    local paste_target = tags.paste_target --[[@as "machine_fuel"|"module_beacon"]]
    local solution = assert(save.get_selected_solution(event.player_index))
    local line = solution.production_lines[line_index]
    if not line then return end
    local player = game.players[event.player_index]

    if event.button == defines.mouse_button_type.right then
        save.set_machine_clipboard(event.player_index, line, paste_target)
        local message_key = paste_target == "machine_fuel"
            and "factory-solver-clipboard-copied-machine-fuel"
            or "factory-solver-clipboard-copied-module-beacon"
        player.create_local_flying_text {
            text = { message_key },
            create_at_cursor = true,
        }
        -- Mirror vanilla's audio feedback so copy/paste in factory_solver
        -- feels consistent with the engine's own entity-settings clipboard.
        player.play_sound { path = "utility/entity_settings_copied" }
    elseif event.button == defines.mouse_button_type.left then
        local result = save.apply_machine_clipboard(event.player_index, solution, line_index)
        local message_key
        if result == "ok" then
            local clipboard = assert(save.get_machine_clipboard(event.player_index))
            message_key = clipboard.mode == "machine_fuel"
                and "factory-solver-clipboard-pasted-machine-fuel"
                or "factory-solver-clipboard-pasted-module-beacon"
        elseif result == "empty" then
            message_key = "factory-solver-clipboard-empty"
        elseif result == "incompatible_machine" then
            message_key = "factory-solver-clipboard-incompatible-machine"
        elseif result == "no_module_or_beacon_slot" then
            message_key = "factory-solver-clipboard-no-module-or-beacon-slot"
        else
            message_key = "factory-solver-clipboard-empty"
        end
        player.create_local_flying_text {
            text = { message_key },
            create_at_cursor = true,
        }
        player.play_sound {
            path = result == "ok"
                and "utility/entity_settings_pasted"
                or "utility/cannot_build",
        }
        if result == "ok" then
            local root = assert(common.find_root_element(event.player_index, "factory_solver_main_window"))
            fs_util.dispatch_to_subtree(root, "on_production_line_changed")
        end
    end
end

---@param event EventData.on_gui_click
function handlers.on_production_line_inout_click(event)
    -- Same disabled-feedback gate as on_production_line_recipe_click:
    -- product / ingredient / fuel icons sit in the row alongside the
    -- copy/paste-eligible icons and look indistinguishable from them,
    -- so Shift+Click intercepts here too and emits the "not applicable"
    -- feedback instead of falling through to open production_line_adder
    -- or add a constraint.
    if event.shift then
        handlers.on_clipboard_disabled_click(event)
        return
    end

    -- See on_production_line_recipe_click: Alt+Right has no defined action
    -- here either, so reject it audibly instead of falling through to the
    -- right-click branch and adding a constraint.
    if event.alt and event.button == defines.mouse_button_type.right then return end

    if common.try_open_factoriopedia(event) then return end

    local tags = event.element.tags
    local typed_name = tags.typed_name --[[@as TypedName]]
    local is_product = tags.is_product --[[@as boolean]]

    if event.control and event.button == defines.mouse_button_type.right then
        if is_product then
            common.toggle_surplus_allowed(event.player_index, typed_name)
        else
            common.toggle_purchase_allowed(event.player_index, typed_name)
        end
        return
    end

    local line_index = tags.line_index --[[@as integer]]
    if not is_product then
        line_index = line_index + 1
    end

    if event.button == defines.mouse_button_type.left then
        local data = {
            typed_name = typed_name,
            is_choose_product = not is_product,
            is_choose_ingredient = is_product,
            line_index = line_index,
        }
        common.open_gui(event.player_index, true, production_line_adder, data)
    elseif event.button == defines.mouse_button_type.right then
        local solution = assert(save.get_selected_solution(event.player_index))

        save.new_constraint(solution, typed_name)

        local root = assert(common.find_root_element(event.player_index, "factory_solver_main_window"))
        fs_util.dispatch_to_subtree(root, "on_constraint_changed", data)
    end
end

---@param event EventData.on_gui_click
function handlers.on_move_production_line_click(event)
    local tags = event.element.tags
    local solution = assert(save.get_selected_solution(event.player_index))
    local from_line_index = tags.line_index --[[@as integer]]
    local direction = tags.direction

    -- When the rows are rendered reversed, visual "up" is toward the higher
    -- index, so flip the up/down intent here. Swapping the whole direction makes
    -- the plain, shift (to extreme) and control (±5) branches all line up with
    -- what the user sees.
    if common.is_production_line_order_reversed(event.player_index) then
        direction = direction == "up" and "down" or "up"
    end

    if direction == "up" then
        local to_line_index
        if event.shift then
            to_line_index = 1
        elseif event.control then
            to_line_index = from_line_index - 5
        else
            to_line_index = from_line_index - 1
        end

        save.move_production_line(solution, from_line_index, to_line_index)
    elseif direction == "down" then
        local line_index2
        if event.shift then
            line_index2 = #solution.production_lines
        elseif event.control then
            line_index2 = from_line_index + 5
        else
            line_index2 = from_line_index + 1
        end

        save.move_production_line(solution, from_line_index, line_index2)
    end

    local root = assert(fs_util.find_upper(event.element, "factory_solver_main_window"))
    fs_util.dispatch_to_subtree(root, "on_production_line_changed")
end

---@param event EventData.on_gui_click
function handlers.on_remove_production_line(event)
    local tags = event.element.tags
    local solution = assert(save.get_selected_solution(event.player_index))

    save.delete_production_line(solution, tags.line_index --[[@as integer]])

    local root = assert(fs_util.find_upper(event.element, "factory_solver_main_window"))
    fs_util.dispatch_to_subtree(root, "on_production_line_changed")
end

---Contextual "next step" hint shown in the editor. It tracks the selected
---solution's progress and surfaces the single action that moves it forward,
---then retires once the solution has two or more production lines. Workflow
---steps that DO have a dialog are explained inside that dialog; this covers the
---steps between dialogs.
---@param event EventDataTrait
function handlers.make_getting_started_guide(event)
    local elem = event.element
    local solution = save.get_selected_solution(event.player_index)

    local key
    if not solution then
        key = "factory-solver-guide-create-solution"
    elseif #solution.constraints == 0 then
        key = "factory-solver-guide-add-constraint"
    elseif #solution.production_lines == 0 then
        key = "factory-solver-guide-add-line"
    elseif #solution.production_lines == 1 then
        -- A lone line is usually an unfinished chain; nudge toward extending it.
        -- (Constraint count is deliberately NOT used to nudge -- a single-
        -- constraint solution is a normal end state, not something to prod.)
        key = "factory-solver-guide-more-lines"
    end

    elem.clear()
    if not key then
        elem.visible = false
        return
    end
    elem.visible = true
    fs_util.add_gui(elem, {
        type = "label",
        style = "factory_solver_getting_started_label",
        caption = { key },
    })
end

fs_util.add_handlers(handlers)

---@type fs.GuiElemDef
return {
    type = "frame",
    name = "solution_editor",
    style = "inside_deep_frame",
    direction = "vertical",
    {
        type = "scroll-pane",
        style = "factory_solver_solution_editor_scroll_pane",
        {
            type = "table",
            style = "factory_solver_production_line_table",
            column_count = 9,
            handler = {
                on_added = handlers.make_production_line_table,
                on_selected_solution_changed = handlers.make_production_line_table,
                on_production_line_changed = handlers.make_production_line_table,
            },
        },
        {
            type = "flow",
            name = "factory_solver_getting_started",
            style = "factory_solver_getting_started_flow",
            direction = "vertical",
            handler = {
                on_added = handlers.make_getting_started_guide,
                on_selected_solution_changed = handlers.make_getting_started_guide,
                on_constraint_changed = handlers.make_getting_started_guide,
                on_production_line_changed = handlers.make_getting_started_guide,
            },
        },
    },
}
