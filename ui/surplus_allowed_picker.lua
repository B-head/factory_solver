local flib_format = require "__flib__/format"
local fs_util = require "fs_util"
local acc = require "manage/accessor"
local report = require "manage/report"
local save = require "manage/save"
local tn = require "manage/typed_name"
local common = require "ui/common"

local handlers = {}

---One slot per material the production lines make. The grid is as long as the
---factory makes materials, not as long as the prototype list, so unlike the
---recipe pickers it is built in one go and needs no name filter.
---@param event EventDataTrait
function handlers.on_make_material_grid(event)
    local elem = event.element
    local solution = save.get_selected_solution(event.player_index)

    elem.clear()
    if not solution then
        return
    end

    local relation_to_recipes = save.get_relation_to_recipes(event.player_index)
    for _, typed_name in ipairs(report.get_made_materials(save.get_research_bonuses(event.player_index), solution)) do
        local craft = tn.typed_name_to_material(typed_name)
        local def = common.create_decorated_sprite_button {
            typed_name = typed_name,
            is_hidden = acc.is_hidden(craft),
            is_unresearched = acc.is_unresearched(craft, relation_to_recipes),
            no_hover_highlight = true,
            tags = {
                typed_name = typed_name,
            },
            handler = {
                [defines.events.on_gui_click] = handlers.on_material_click,
            },
        }
        common.append_surplus_allowed_mark(def, typed_name)
        common.append_tooltip_line(def, { "factory-solver-hint-pick-surplus-allowed" })
        fs_util.add_gui(elem, def)
    end
end

---Toggle, and stay open: a factory with one by-product to let go often has two.
---@param event EventData.on_gui_click
function handlers.on_material_click(event)
    if common.try_open_factoriopedia(event) then return end
    if event.button ~= defines.mouse_button_type.left then return end
    common.toggle_surplus_allowed(event.player_index, event.element.tags.typed_name --[[@as TypedName]])
end

-- Rows listed per section of the comparison before the rest is only counted. On
-- a large chain nearly every material moves a little; the largest changes come
-- first, and the column scrolls.
local COMPARISON_ROWS = 40

local comparison_color = {
    better = { 0.6, 0.9, 0.55 },
    worse = { 1, 0.65, 0.6 },
    muted = { 0.8, 0.8, 0.8 },
}

---How a value moved, as one short word or number: "new" / "gone" where one side
---is nothing, a percentage, or a factor once a percentage stops being readable
---(+1572%, -99.9%).
---@param before number
---@param after number
---@return LocalisedString
local function format_change(before, after)
    if before == after then
        return "0%"
    elseif before == 0 then
        return { "factory-solver-surplus-change-new" }
    elseif after == 0 then
        return { "factory-solver-surplus-change-gone" }
    end
    local factor = after / before
    if factor < 0 then
        return "-" -- power switching between drawn and generated
    end
    if factor >= 10 then
        return string.format("x%.3g", factor)
    elseif factor <= 0.1 then
        return string.format("1/%.3g", 1 / factor)
    end
    local percent = (factor - 1) * 100
    return string.format(math.abs(percent) < 1 and "%+.1f%%" or "%+.0f%%", percent)
end

---Right half of the dialog, filled while the solution allows a surplus: the plan
---as it stands against the plan without the marker, in machines, power, and whatever
---enters or leaves the factory in a different amount. It exists because the
---marker is not always an improvement -- it can also make the plan larger, or
---smaller only by making less -- and neither is visible in one plan alone.
---@param event EventDataTrait
function handlers.make_surplus_comparison(event)
    local elem = event.element
    local player_data = save.get_player_data(event.player_index)
    local solution = save.get_selected_solution(event.player_index)

    local bonuses = save.get_research_bonuses(event.player_index)
    local comparison = solution and report.compare_with_surplus_baseline(bonuses, solution)

    -- on_calculation_changed fires every tick of a running solve; whatever note
    -- stands in for the numbers is already up then.
    local status = comparison and comparison.status or "none"
    local tags = elem.tags
    if status ~= "ready" and tags.status == status then
        return
    end
    tags.status = status
    elem.tags = tags -- reassigned whole: flib keeps this element's handlers in it

    elem.clear()

    ---@param caption LocalisedString
    ---@param color Color?
    local function add_note(caption, color)
        fs_util.add_gui(elem, {
            type = "label",
            caption = caption,
            style_mods = { single_line = false, maximal_width = 388, font_color = color },
        })
    end

    if not comparison then
        add_note({ "factory-solver-surplus-comparison-none" }, comparison_color.muted)
        return
    elseif comparison.status ~= "ready" then
        add_note({ "factory-solver-surplus-comparison-" .. comparison.status })
        return
    end

    ---@return LuaGuiElement
    local function add_table()
        local _, added = fs_util.add_gui(elem, {
            type = "table",
            style = "factory_solver_surplus_comparison_table",
            column_count = 4,
        })
        return added
    end

    ---@param parent LuaGuiElement
    ---@param caption LocalisedString
    ---@param color Color?
    local function add_cell(parent, caption, color)
        fs_util.add_gui(parent, {
            type = "label",
            caption = caption,
            style_mods = { minimal_width = 60, horizontal_align = "right", font_color = color },
        })
    end

    local totals = add_table()
    fs_util.add_gui(totals, { type = "empty-widget", style_mods = { width = 196 } })
    add_cell(totals, { "factory-solver-surplus-comparison-before" }, comparison_color.muted)
    add_cell(totals, { "factory-solver-surplus-comparison-after" }, comparison_color.muted)
    add_cell(totals, { "factory-solver-surplus-comparison-change" }, comparison_color.muted)

    ---@param caption LocalisedString
    ---@param before number
    ---@param after number
    ---@param format fun(value: number): string
    local function add_total(caption, before, after, format)
        local change = format_change(before, after)
        local color = nil
        if change ~= "0%" and math.abs(after - before) > 0.005 * math.abs(before) then
            color = after > before and comparison_color.worse or comparison_color.better
        end
        fs_util.add_gui(totals, { type = "label", style = "caption_label", caption = caption })
        add_cell(totals, format(before), comparison_color.muted)
        add_cell(totals, format(after))
        add_cell(totals, change, color)
    end
    add_total({ "factory-solver-surplus-comparison-machines" },
        comparison.machines_before, comparison.machines_after,
        function(value) return flib_format.number(value, true, 4) end)
    add_total({ "factory-solver-total-power" },
        fs_util.to_scale(comparison.power_before, player_data.time_scale),
        fs_util.to_scale(comparison.power_after, player_data.time_scale),
        function(value)
            return value < 0 and "+" .. flib_format.number(-value, true, 4) .. "J"
                or flib_format.number(value, true, 4) .. "J"
        end)

    if comparison.is_larger then
        add_note({ "factory-solver-surplus-comparison-larger" }, comparison_color.worse)
    end

    ---@param caption LocalisedString
    ---@param flows SurplusComparisonFlow[]
    local function add_flows(caption, flows)
        if #flows == 0 then return end
        add_note(caption, comparison_color.muted)
        local rows = add_table()
        for index = 1, math.min(#flows, COMPARISON_ROWS) do
            local flow = flows[index]
            local craft = tn.typed_name_to_material(flow.typed_name)
            local button = common.create_decorated_sprite_button { typed_name = flow.typed_name }
            if flow.is_allowed then
                common.append_surplus_allowed_mark(button, flow.typed_name)
            end
            fs_util.add_gui(rows, {
                type = "flow",
                direction = "horizontal",
                style_mods = { vertical_align = "center", width = 196, horizontal_spacing = 6 },
                button,
                {
                    type = "label",
                    caption = craft.localised_name,
                    style_mods = { maximal_width = 150 },
                },
            })
            for _, value in ipairs({ flow.before, flow.after }) do
                add_cell(rows, flib_format.number(fs_util.to_scale(value, player_data.time_scale), true, 4),
                    value == flow.before and comparison_color.muted or nil)
            end
            add_cell(rows, format_change(flow.before, flow.after))
        end
        if #flows > COMPARISON_ROWS then
            add_note({ "factory-solver-surplus-comparison-more", tostring(#flows - COMPARISON_ROWS) },
                comparison_color.muted)
        end
    end
    add_flows({ "factory-solver-surplus-comparison-ingredients" }, comparison.ingredients)
    add_flows({ "factory-solver-surplus-comparison-products" }, comparison.products)
end

fs_util.add_handlers(handlers)

---@type fs.GuiElemDef
return {
    type = "frame",
    name = "factory_solver_surplus_allowed_picker",
    direction = "vertical",
    handler = {
        [defines.events.on_gui_closed] = common.on_close_self,
    },
    {
        type = "flow",
        name = "title_bar",
        style = "flib_titlebar_flow",
        tags = {
            drag_target = "factory_solver_surplus_allowed_picker",
        },
        handler = {
            on_added = common.on_init_drag_target,
        },
        {
            type = "label",
            style = "frame_title",
            caption = { "factory-solver-surplus-allowed" },
            ignored_by_interaction = true,
        },
        {
            type = "empty-widget",
            style = "flib_titlebar_drag_handle",
            ignored_by_interaction = true,
        },
        {
            type = "sprite-button",
            style = "frame_action_button",
            sprite = "utility/close",
            hovered_sprite = "utility/close_black",
            clicked_sprite = "utility/close_black",
            tags = {
                close_target = "factory_solver_surplus_allowed_picker",
            },
            handler = {
                [defines.events.on_gui_click] = common.on_close_target,
            },
        },
    },
    {
        type = "label",
        style = "factory_solver_dialog_description_label",
        caption = { "factory-solver-desc-surplus-allowed-picker" },
    },
    -- Both halves have a fixed size: the dialog is centered, so a comparison that
    -- grew would move the material slots away from under the cursor.
    {
        type = "flow",
        style = "factory_solver_surplus_dialog_contents",
        {
            type = "frame",
            style = "factory_solver_filter_picker_frame",
            direction = "vertical",
            style_mods = { top_padding = 12 },
            {
                type = "scroll-pane",
                style = "factory_solver_surplus_material_scroll_pane",
                horizontal_scroll_policy = "never",
                vertical_scroll_policy = "auto-and-reserve-space",
                {
                    type = "frame",
                    style = "factory_solver_filter_background_frame",
                    {
                        type = "table",
                        name = "material_grid",
                        style = "filter_slot_table",
                        column_count = 10,
                        handler = {
                            on_added = handlers.on_make_material_grid,
                        },
                    },
                },
            },
        },
        {
            type = "frame",
            style = "factory_solver_surplus_comparison_frame",
            direction = "vertical",
            {
                type = "scroll-pane",
                style = "factory_solver_right_panel_result_scroll_pane",
                horizontal_scroll_policy = "never",
                vertical_scroll_policy = "auto-and-reserve-space",
                {
                    type = "label",
                    style = "caption_label",
                    caption = { "factory-solver-surplus-comparison" },
                },
                {
                    type = "flow",
                    name = "surplus_comparison",
                    direction = "vertical",
                    handler = {
                        on_added = handlers.make_surplus_comparison,
                        on_surplus_allowed_changed = handlers.make_surplus_comparison,
                        on_calculation_changed = handlers.make_surplus_comparison,
                        on_surplus_baseline_settled = handlers.make_surplus_comparison,
                    },
                },
            },
        },
    },
}
