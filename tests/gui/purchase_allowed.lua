-- GUI tier test: the "Allowed purchases" marker through the real widgets -- the
-- second list of the Allowances dialog, the corner marks on ingredient slots, the
-- left panel's count and summary, Control + right-click in the production table and
-- the results, and the refusal on an ingredient that always comes from outside.
-- The line set is the fs-test-purchase-* chain (data_test.lua): its second and
-- third line stand still until copper-plate may be bought. The surplus marker has
-- its own test (surplus_allowed.lua).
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
    local name = save.new_solution(solutions, "GUI purchase")
    local solution = solutions[name]
    for i = 1, 3 do
        table.insert(solution.production_lines, {
            recipe_typed_name = tn.create_typed_name("recipe", "fs-test-purchase-" .. i),
            machine_typed_name = tn.create_typed_name("machine", "fs-test-purchase-machine"),
            module_typed_names = {},
            affected_by_beacons = {},
        })
    end
    save.new_constraint(solution, tn.create_typed_name("item", "iron-ore"))
    save.update_constraint(solution, 1, { limit_type = "lower", limit_amount_per_second = 1 })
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

    -- Every slot under root that shows copper-plate and carries the purchase
    -- mark: how many there are, and how many show it.
    local function marks(root)
        local total, shown = 0, 0
        for e in fs_util.dfs_lower(root) do
            if e.name == "purchase_allowed_mark"
                and tn.equals_typed_name(e.tags.marked_typed_name --[[@as TypedName]], copper) then
                total = total + 1
                if e.visible then shown = shown + 1 end
            end
        end
        return total, shown
    end

    local function find_slot(root, sprite, is_product)
        for e in fs_util.dfs_lower(root) do
            if e.type == "sprite-button" and e.sprite == sprite and e.tags.is_product == is_product then
                return e
            end
        end
    end

    pump()
    local editor = assert(fs_util.find_lower(window, "solution_editor"), "no editor")
    local results = assert(fs_util.find_lower(window, "right_panel"), "no results")
    local button = assert(fs_util.find_lower(window, "open_surplus_allowed_picker"), "no button")
    local summary = assert(fs_util.find_lower(window, "surplus_summary_values"), "no summary")
    assert(not summary.visible, "summary shown without a marker")
    local total, shown = marks(editor)
    assert(total == 1 and shown == 0, "editor marks before: " .. shown .. "/" .. total)
    assert(not find_slot(results, "item/copper-plate", false), "copper is bought without the marker")

    -- The dialog: any made material may be left over, only one that is also taken
    -- may be bought.
    click(button, "left")
    local picker = assert(screen.factory_solver_surplus_allowed_picker, "dialog did not open")
    local comparison = assert(fs_util.find_lower(picker, "surplus_comparison"), "no comparison")
    local surplus_grid = assert(fs_util.find_lower(picker, "material_grid"), "dialog has no surplus grid")
    local grid = assert(fs_util.find_lower(picker, "purchase_grid"), "dialog has no purchase grid")
    assert(#surplus_grid.children == 4, "4 materials are made, offered " .. #surplus_grid.children)
    assert(#grid.children == 3, "3 materials are made and taken, offered " .. #grid.children)
    local copper_slot
    for _, slot in ipairs(grid.children) do
        if slot.sprite == "item/copper-plate" then copper_slot = slot end
    end
    click(assert(copper_slot, "copper-plate not offered"), "left")
    assert(save.is_purchase_allowed(solution, copper), "the click did not set the marker")
    assert(solution.surplus_allowed == nil, "the click set the other marker")
    assert(select(2, marks(picker)) == 1, "dialog mark not shown")
    assert(select(2, marks(editor)) == 1, "editor mark not shown")
    assert(button.caption[1] == "factory-solver-allowances-count" and button.caption[2] == "1", "button does not count it")

    pump()
    assert(comparison.tags.status == "ready", "comparison is " .. tostring(comparison.tags.status))
    assert(summary.visible and summary.tags.status == "ready", "summary is " .. tostring(summary.tags.status))
    local captions = {}
    for e in fs_util.dfs_lower(comparison) do
        if e.type == "label" then
            if type(e.caption) == "string" then captions[#captions + 1] = e.caption end
            assert(type(e.caption) ~= "table" or e.caption[1] ~= "factory-solver-surplus-comparison-larger",
                "the lines that run now are warned about")
        end
    end
    local rows = table.concat(captions, " | ")
    common.on_close_self(fs_util.create_gui_event(picker))

    -- The copper is an initial ingredient now, with the mark on it. Control +
    -- right-click there takes the marker off, and on the ingredient in the table it
    -- puts it back.
    local bought = assert(find_slot(results, "item/copper-plate", false), "copper is not among the initial ingredients")
    assert(select(2, marks(results)) == 1, "results mark not shown")
    click(bought, "right", true)
    assert(solution.purchase_allowed == nil, "the marker is still set")
    pump()
    assert(not summary.visible, "summary still shown after the marker is gone")
    click(assert(find_slot(editor, "item/copper-plate", false), "no copper ingredient in the table"), "right", true)
    assert(save.is_purchase_allowed(solution, copper), "the click in the table did not set the marker")

    -- No line makes the ore: nothing to allow, and no constraint is added either.
    click(assert(find_slot(editor, "item/iron-ore", false), "no ore ingredient in the table"), "right", true)
    assert(#solution.purchase_allowed == 1, "a raw input was marked")
    assert(#solution.constraints == 1, "a click added a constraint")

    window.destroy()
    solutions[name] = nil
    rcon.print("GUITEST PASS: purchase_allowed toggled, compared and removed [" .. rows .. "]")
end)
if not ok then
    rcon.print("GUITEST FAIL: purchase_allowed errored: " .. tostring(err))
end
