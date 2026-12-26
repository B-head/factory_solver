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
            caption = { "factory-solver-surplus-allowed-picker-title" },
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
    {
        type = "frame",
        style = "factory_solver_filter_picker_frame",
        direction = "vertical",
        style_mods = { top_padding = 12 },
        {
            type = "scroll-pane",
            style = "factory_solver_fit_filter_scroll_pane",
            horizontal_scroll_policy = "never",
            vertical_scroll_policy = "auto-and-reserve-space",
            {
                type = "frame",
                style = "factory_solver_slot_background_frame",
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
}
