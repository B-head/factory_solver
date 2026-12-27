-- GUI tier test: the Required cell of a production line that runs no machines
-- says why in its tooltip (solver/idle_lines.lua through manage/report.lua
-- get_idle_reasons and ui/solution_editor.lua). One plan with a line of each
-- kind that does not depend on what the solver prefers:
--   * solid fuel is asked for and two recipes make it: one runs, the other is
--     "supplied by other lines";
--   * rocket fuel carries a constraint of at most zero: "limited";
--   * copper cable shares no material with a constraint: "not connected".
-- Then the constraint on rocket fuel is removed: the answer is dropped with the
-- plan it was read off, and the next one no longer names that constraint.
--
-- The on_tick pump is run by hand, since a /silent-command holds the tick.
--
-- Verdict: prints exactly one "GUITEST PASS:" / "GUITEST FAIL:" line for gui_rcon.ps1.
local fs_util = package.loaded["__factory_solver__/fs_util.lua"]
local tn = package.loaded["__factory_solver__/manage/typed_name.lua"]
local save = package.loaded["__factory_solver__/manage/save.lua"]
local pre_solve = package.loaded["__factory_solver__/manage/pre_solve.lua"]
local report = package.loaded["__factory_solver__/manage/report.lua"]
local common = package.loaded["__factory_solver__/ui/common.lua"]
local main_window = package.loaded["__factory_solver__/ui/main_window.lua"]

local ok, err = pcall(function()
    local p = assert(game.players[1], "no player in save")
    local pix = p.index
    local screen = p.gui.screen

    local solutions = save.get_solutions(pix)
    local name = save.new_solution(solutions, "GUI idle")
    local solution = solutions[name]
    for _, pair in ipairs({
        { "solid-fuel-from-light-oil", "chemical-plant" },
        { "solid-fuel-from-petroleum-gas", "chemical-plant" },
        { "rocket-fuel", "assembling-machine-2" },
        { "copper-cable", "assembling-machine-2" },
    }) do
        assert(prototypes.recipe[pair[1]], pair[1] .. " missing")
        table.insert(solution.production_lines, {
            recipe_typed_name = tn.create_typed_name("recipe", pair[1]),
            machine_typed_name = tn.create_typed_name("machine", pair[2]),
            module_typed_names = {},
            affected_by_beacons = {},
        })
    end
    save.new_constraint(solution, tn.create_typed_name("item", "solid-fuel"))
    save.update_constraint(solution, 1, { limit_type = "lower", limit_amount_per_second = 1 })
    save.new_constraint(solution, tn.create_typed_name("recipe", "rocket-fuel"))
    save.update_constraint(solution, 2, { limit_type = "upper", limit_amount_per_second = 0 })
    save.get_player_data(pix).selected_solution = name

    if screen.factory_solver_main_window then screen.factory_solver_main_window.destroy() end
    common.open_gui(pix, false, main_window)
    local window = assert(screen.factory_solver_main_window, "main window did not open")
    local editor = assert(fs_util.find_lower(window, "solution_editor"), "no editor")

    -- What control.lua's on_tick does, until nothing needs solving.
    local function pump()
        local steps = 0
        while true do
            local force_data, next_solution = pre_solve.find_the_need_for_solve()
            if not (force_data and next_solution) then break end
            pre_solve.forwerd_solve(force_data, next_solution)
            if next_solution.idle_probe_end then
                if pre_solve.settle_idle_probe(force_data, next_solution) then
                    fs_util.dispatch_to_subtree(window, "on_idle_cause_settled")
                end
            elseif not next_solution.is_surplus_baseline then
                fs_util.dispatch_to_subtree(window, "on_calculation_changed")
            end
            steps = steps + 1
            assert(steps < 5000, "pump did not settle")
        end
    end

    ---The Required cells, by recipe name: the sentence keys of the idle reason
    ---in each tooltip (empty for a line that says nothing), and the caption.
    ---@return table<string, { keys: string, caption: string }>
    local function cells()
        local found = {}
        for e in fs_util.dfs_lower(editor) do
            local result = e.type == "label" and e.tags.result_typed_name --[[@as TypedName?]]
            local tooltip = result and e.tooltip
            -- Only the Required cell carries this tooltip; the amount labels of
            -- the same line have their own.
            local is_required = type(tooltip) == "table"
                and (tooltip[1] == "factory-solver-required-tooltip"
                    or (type(tooltip[2]) == "table" and tooltip[2][1] == "factory-solver-required-tooltip"))
            if result and is_required then
                local keys = {}
                local text = tooltip[4]
                if type(text) == "table" then
                    assert(text[2][1] == "factory-solver-idle-heading", "no heading on " .. result.name)
                    for i = 4, #text, 2 do keys[#keys + 1] = text[i][1] end
                end
                found[result.name] = { keys = table.concat(keys, " "), caption = e.caption --[[@as string]] }
            end
        end
        return found
    end

    ---@param stage string
    ---@param rocket_fuel_limited boolean
    ---@return string caption The machine count of the solid fuel line that runs.
    local function check(stage, rocket_fuel_limited)
        assert(solution.solver_state == "finished", stage .. ": solver_state is " .. tostring(solution.solver_state))
        local found = cells()
        local light, gas = found["solid-fuel-from-light-oil"], found["solid-fuel-from-petroleum-gas"]
        assert(light and gas and found["rocket-fuel"] and found["copper-cable"], stage .. ": a Required cell is missing")
        -- Whichever of the two the solver runs, the other names it.
        local idle = light.keys ~= "" and light or gas
        local running = idle == light and gas or light
        assert(running.keys == "", stage .. ": both solid fuel lines carry a reason")
        assert(idle.keys == "factory-solver-idle-supplied-by-lines", stage .. ": idle solid fuel line says '" .. idle.keys .. "'")
        assert((found["rocket-fuel"].keys == "factory-solver-idle-limited") == rocket_fuel_limited,
            stage .. ": rocket fuel says '" .. found["rocket-fuel"].keys .. "'")
        assert(found["copper-cable"].keys == "factory-solver-idle-disconnected",
            stage .. ": copper cable says '" .. found["copper-cable"].keys .. "'")
        return running.caption
    end

    pump()
    local before = check("first plan", true)
    assert(solution.idle_reasons, "the answer is not kept on the solution")

    -- The constraint on rocket fuel goes: the old answer goes with the old plan,
    -- and the new one no longer names that constraint. (The edit is not a new
    -- amount for the solid fuel: with a constraint of zero in place, that
    -- warm-started re-solve ends "unfinished" -- a solver matter of its own.)
    save.delete_constraint(solution, 2)
    assert(report.get_idle_reasons(save.get_research_bonuses(pix), solution) == nil, "an answer while a solve is due")
    local force_data, next_solution = pre_solve.find_the_need_for_solve()
    assert(force_data and next_solution == solution, "the edit did not arm a solve")
    pre_solve.forwerd_solve(force_data, solution)
    assert(solution.idle_reasons == nil, "the solve kept the old answer")
    pump()
    local after = check("second plan", false)

    window.destroy()
    solutions[name] = nil
    rcon.print("GUITEST PASS: idle lines say why, and again after an edit (solid fuel line " .. before .. " / " .. after .. " machines)")
end)
if not ok then
    rcon.print("GUITEST FAIL: idle_reasons errored: " .. tostring(err))
end
