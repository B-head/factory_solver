-- GUI tier test: the "Allowed surplus" marker through the real widgets -- the
-- button and summary in the left panel, the dialog with its comparison, the corner
-- marks, and taking the marker off again from the production table. The
-- line set is the fs-test-surplus-* pair (data_test.lua): using its by-product
-- (copper-plate) up takes over a thousand machines, leaving it over takes two.
--
-- Clicks are dispatched to the elements' own handlers; the on_tick pump is run by
-- hand, since a /silent-command holds the tick.
--
-- Verdict: prints exactly one "GUITEST PASS:" / "GUITEST FAIL:" line for gui_rcon.ps1.
local fs_util = package.loaded["__factory_solver__/fs_util.lua"]
local tn = package.loaded["__factory_solver__/manage/typed_name.lua"]
local save = package.loaded["__factory_solver__/manage/save.lua"]
local pre_solve = package.loaded["__factory_solver__/manage/pre_solve.lua"]
local common = package.loaded["__factory_solver__/ui/common.lua"]
local main_window = package.loaded["__factory_solver__/ui/main_window.lua"]

local ok, err = pcall(function()
    local p = assert(game.players[1], "no player in save")
    local pix = p.index
    local screen = p.gui.screen
    local copper = tn.create_typed_name("item", "copper-plate")

    local solutions = save.get_solutions(pix)
    local name = save.new_solution(solutions, "GUI surplus")
    local solution = solutions[name]
    for _, recipe in ipairs({ "fs-test-surplus-make", "fs-test-surplus-use" }) do
        table.insert(solution.production_lines, {
            recipe_typed_name = tn.create_typed_name("recipe", recipe),
            machine_typed_name = tn.create_typed_name("machine", "fs-test-surplus-machine"),
            module_typed_names = {},
            affected_by_beacons = {},
        })
    end
    save.new_constraint(solution, tn.create_typed_name("item", "iron-gear-wheel"))
    save.update_constraint(solution, 1, { limit_type = "equal", limit_amount_per_second = 1 })
    save.get_player_data(pix).selected_solution = name

    if screen.factory_solver_main_window then screen.factory_solver_main_window.destroy() end
    common.open_gui(pix, false, main_window)
    local window = assert(screen.factory_solver_main_window, "main window did not open")

    -- What control.lua's on_tick does, until nothing needs solving.
    local function pump()
        local steps = 0
        while true do
            local force_data, next_solution = pre_solve.find_the_need_for_solve()
            if not (force_data and next_solution) then break end
            pre_solve.forwerd_solve(force_data, next_solution)
            local event_name = "on_calculation_changed"
            if next_solution.is_surplus_baseline then
                event_name = pre_solve.settle_surplus_baseline(next_solution) and "on_surplus_baseline_settled" or nil
            elseif next_solution.idle_probe_end then
                event_name = pre_solve.settle_idle_probe(force_data, next_solution) and "on_idle_cause_settled" or nil
            end
            for _, root in pairs({ window, screen.factory_solver_surplus_allowed_picker }) do
                if event_name then fs_util.dispatch_to_subtree(root, event_name) end
            end
            steps = steps + 1
            assert(steps < 5000, "pump did not settle")
        end
    end

    local function click(element, button, control)
        fs_util.dispatch(element, defines.events.on_gui_click --[[@as string]], {
            button = defines.mouse_button_type[button], control = control or false, shift = false, alt = false,
        })
    end

    -- Every slot under root that shows copper-plate and carries a corner mark:
    -- how many there are, and how many show it.
    local function marks(root)
        local total, shown = 0, 0
        for e in fs_util.dfs_lower(root) do
            if e.name == "surplus_allowed_mark"
                and tn.equals_typed_name(e.tags.marked_typed_name --[[@as TypedName]], copper) then
                total = total + 1
                if e.visible then shown = shown + 1 end
            end
        end
        return total, shown
    end

    pump()
    local editor = assert(fs_util.find_lower(window, "solution_editor"), "no editor")
    local button = assert(fs_util.find_lower(window, "open_surplus_allowed_picker"), "no button")
    local summary = assert(fs_util.find_lower(window, "surplus_summary_values"), "no summary")
    assert(not summary.visible, "summary shown without a marker")
    assert(button.enabled, "button disabled with production lines")
    local total, shown = marks(editor)
    assert(total == 1 and shown == 0, "editor marks before: " .. shown .. "/" .. total)

    -- The button opens the dialog; its copper-plate slot toggles the marker.
    click(button, "left")
    local picker = assert(screen.factory_solver_surplus_allowed_picker, "dialog did not open")
    local comparison = assert(fs_util.find_lower(picker, "surplus_comparison"), "no comparison")
    assert(comparison.tags.status == "none", "comparison is " .. tostring(comparison.tags.status))
    local grid = assert(fs_util.find_lower(picker, "material_grid"), "dialog has no grid")
    assert(#grid.children == 2, "dialog should offer 2 materials, offers " .. #grid.children)
    local copper_slot
    for _, slot in ipairs(grid.children) do
        if slot.sprite == "item/copper-plate" then copper_slot = slot end
    end
    click(assert(copper_slot, "copper-plate not offered"), "left")
    assert(save.is_surplus_allowed(solution, copper), "the click did not set the marker")
    assert(select(2, marks(picker)) == 1, "dialog mark not shown")
    assert(select(2, marks(editor)) == 1, "editor mark not shown")

    -- Both places wait for the second plan, then show both plans.
    assert(comparison.tags.status == "calculating", "comparison is " .. tostring(comparison.tags.status))
    assert(summary.visible and summary.tags.status == "calculating",
        "summary is " .. tostring(summary.tags.status))
    pump()
    assert(comparison.tags.status == "ready", "comparison is " .. tostring(comparison.tags.status))
    assert(summary.tags.status == "ready", "summary is " .. tostring(summary.tags.status))
    assert(#summary.children == 2, "summary should have 2 lines, has " .. #summary.children)
    local captions = {}
    for e in fs_util.dfs_lower(comparison) do
        if e.type == "label" and type(e.caption) == "string" then captions[#captions + 1] = e.caption end
    end
    local rows = table.concat(captions, " | ")
    common.on_close_self(fs_util.create_gui_event(picker))
    assert(not screen.factory_solver_surplus_allowed_picker, "dialog did not close")

    -- Control + right-click on the product in the table takes it off again.
    for e in fs_util.dfs_lower(editor) do
        if e.type == "sprite-button" and e.tags.is_product and e.sprite == "item/copper-plate" then
            click(e, "right", true)
            break
        end
    end
    assert(solution.surplus_allowed == nil, "the marker is still set")
    assert(#solution.constraints == 1, "the click added a constraint as well")
    pump()
    assert(not summary.visible, "summary still shown after the marker is gone")

    window.destroy()
    solutions[name] = nil
    rcon.print("GUITEST PASS: surplus_allowed toggled, compared and removed [" .. rows .. "]")
end)
if not ok then
    rcon.print("GUITEST FAIL: surplus_allowed errored: " .. tostring(err))
end
