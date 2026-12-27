-- GUI tier test: the constraint row of a fluid, whose quick-set popup carries one
-- throughput button per pump. The popup is built with the row even while hidden, so
-- a pump getter the engine no longer has takes the whole main window down with it.
--
-- Verdict: prints exactly one "GUITEST PASS:" / "GUITEST FAIL:" line for gui_rcon.ps1.
local fs_util = package.loaded["__factory_solver__/fs_util.lua"]
local tn = package.loaded["__factory_solver__/manage/typed_name.lua"]
local save = package.loaded["__factory_solver__/manage/save.lua"]
local common = package.loaded["__factory_solver__/ui/common.lua"]
local main_window = package.loaded["__factory_solver__/ui/main_window.lua"]

local ok, err = pcall(function()
    local p = assert(game.players[1], "no player in save")
    local pix = p.index
    local screen = p.gui.screen

    local solutions = save.get_solutions(pix)
    local name = save.new_solution(solutions, "GUI fluid")
    local solution = solutions[name]
    save.new_constraint(solution, tn.create_typed_name("fluid", "water"))
    save.get_player_data(pix).selected_solution = name

    if screen.factory_solver_main_window then screen.factory_solver_main_window.destroy() end
    common.open_gui(pix, false, main_window)
    local window = assert(screen.factory_solver_main_window, "main window did not open")

    local pump_button
    for e in fs_util.dfs_lower(window) do
        if e.type == "sprite-button" and e.sprite == "entity/pump" and e.tags.rate_per_second then
            pump_button = e
        end
    end
    assert(pump_button, "no pump button on the fluid constraint")
    local rate = pump_button.tags.rate_per_second
    assert(rate == 1200, "pump throughput is " .. tostring(rate) .. "/s")

    fs_util.dispatch(pump_button, defines.events.on_gui_click --[[@as string]], {
        button = defines.mouse_button_type.left, control = false, shift = false, alt = false,
    })
    local amount = solution.constraints[1].limit_amount_per_second
    assert(amount == 1200, "the click set " .. tostring(amount) .. "/s")

    window.destroy()
    solutions[name] = nil
    rcon.print("GUITEST PASS: fluid_constraint offers and sets the pump throughput (1200/s)")
end)
if not ok then
    rcon.print("GUITEST FAIL: fluid_constraint errored: " .. tostring(err))
end
