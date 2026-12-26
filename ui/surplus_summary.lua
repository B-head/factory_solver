local flib_format = require "__flib__/format"
local fs_util = require "fs_util"
local report = require "manage/report"
local save = require "manage/save"
local common = require "ui/common"
local surplus_allowed_picker = require "ui/surplus_allowed_picker"

local handlers = {}

---@param event EventData.on_gui_click
function handlers.on_open_surplus_allowed_picker_click(event)
    common.open_gui(event.player_index, true, surplus_allowed_picker)
end

---The button says how many materials are allowed, so an active marker is noticed
---without opening the dialog.
---@param event EventDataTrait
function handlers.on_surplus_allowed_button_refresh(event)
    local elem = event.element
    local solution = save.get_selected_solution(event.player_index)
    local count = solution and #(solution.surplus_allowed or {}) or 0

    elem.enabled = solution ~= nil and #solution.production_lines > 0
    elem.caption = count > 0 and { "factory-solver-surplus-allowed-count", tostring(count) }
        or { "factory-solver-surplus-allowed" }
end

---Under the button, while the solution allows a surplus: machines and power
---without and with it. The rest of the comparison is in the dialog -- the results
---panel has no room for it once a plan has a few dozen ingredients.
---@param event EventDataTrait
function handlers.make_surplus_summary(event)
    local elem = event.element
    local solution = save.get_selected_solution(event.player_index)
    local comparison = solution
        and report.compare_with_surplus_baseline(save.get_research_bonuses(event.player_index), solution)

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
    elem.visible = comparison ~= nil
    if not comparison then
        return
    end

    ---@param caption LocalisedString
    ---@param tooltip LocalisedString?
    ---@param color Color?
    local function add_line(caption, tooltip, color)
        fs_util.add_gui(elem, {
            type = "label",
            caption = caption,
            tooltip = tooltip,
            style_mods = { single_line = false, maximal_width = 160, font_color = color },
        })
    end

    if comparison.status ~= "ready" then
        add_line({ "factory-solver-surplus-summary-" .. comparison.status },
            { "factory-solver-surplus-comparison-" .. comparison.status })
        return
    end

    local time_scale = save.get_player_data(event.player_index).time_scale
    ---@param value number
    ---@return string
    local function format_power(value)
        local scaled = fs_util.to_scale(value, time_scale)
        return (scaled < 0 and "+" or "") .. flib_format.number(math.abs(scaled), true, 4) .. "J"
    end
    add_line({ "", { "factory-solver-surplus-comparison-machines" }, "\n",
            flib_format.number(comparison.machines_before, true, 4), " → ",
            flib_format.number(comparison.machines_after, true, 4) },
        comparison.is_larger and { "factory-solver-surplus-comparison-larger" } or nil,
        comparison.is_larger and { 1, 0.65, 0.6 } or nil)
    add_line({ "", { "factory-solver-total-power" }, "\n",
        format_power(comparison.power_before), " → ", format_power(comparison.power_after) })
end

fs_util.add_handlers(handlers)

---@type fs.GuiElemDef
return {
    type = "frame",
    name = "surplus_summary",
    style = "inside_shallow_frame_with_padding",
    direction = "vertical",
    {
        type = "button",
        name = "open_surplus_allowed_picker",
        tooltip = { "factory-solver-surplus-allowed-tooltip" },
        handler = {
            [defines.events.on_gui_click] = handlers.on_open_surplus_allowed_picker_click,
            on_added = handlers.on_surplus_allowed_button_refresh,
            on_selected_solution_changed = handlers.on_surplus_allowed_button_refresh,
            on_production_line_changed = handlers.on_surplus_allowed_button_refresh,
            on_surplus_allowed_changed = handlers.on_surplus_allowed_button_refresh,
        },
    },
    {
        type = "flow",
        name = "surplus_summary_values",
        direction = "vertical",
        handler = {
            on_added = handlers.make_surplus_summary,
            on_selected_solution_changed = handlers.make_surplus_summary,
            on_surplus_allowed_changed = handlers.make_surplus_summary,
            on_amount_unit_changed = handlers.make_surplus_summary,
            on_calculation_changed = handlers.make_surplus_summary,
            on_surplus_baseline_settled = handlers.make_surplus_summary,
        },
    },
}
