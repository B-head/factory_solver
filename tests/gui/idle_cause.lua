-- GUI tier test: what the tooltip of a line that runs no machines says about a
-- leftover the plan does not work up (solver/idle_lines.lua M.compare,
-- manage/pre_solve.lua request_idle_probes / settle_idle_probe, manage/report.lua
-- get_idle_cause, ui/solution_editor.lua). The line set is the fs-test-idle-*
-- chain (data_test.lua): the ore is crushed into iron plates and the plates are
-- left over, because working them up means buying three copper plates each.
--
-- The answer arrives in two steps, and both are checked: with the plan, the
-- rows say that the cause is being worked out; once the pump has solved the
-- probe, they name the copper plates.
--
-- The on_tick pump is run by hand, since a /silent-command holds the tick.
--
-- Verdict: prints exactly one "GUITEST PASS:" / "GUITEST FAIL:" line for gui_rcon.ps1.
local fs_util = package.loaded["__factory_solver__/fs_util.lua"]
local tn = package.loaded["__factory_solver__/manage/typed_name.lua"]
local save = package.loaded["__factory_solver__/manage/save.lua"]
local pre_solve = package.loaded["__factory_solver__/manage/pre_solve.lua"]
local vk = package.loaded["__factory_solver__/solver/var_key.lua"]
local common = package.loaded["__factory_solver__/ui/common.lua"]
local main_window = package.loaded["__factory_solver__/ui/main_window.lua"]

local ok, err = pcall(function()
    local p = assert(game.players[1], "no player in save")
    local pix = p.index
    local screen = p.gui.screen

    local solutions = save.get_solutions(pix)
    local name = save.new_solution(solutions, "GUI idle cause")
    local solution = solutions[name]
    assert((solution.solver_norm or "legacy") == "essential", "a new solution is not on the essential norm")
    for _, recipe in ipairs({ "fs-test-idle-crush", "fs-test-idle-react", "fs-test-idle-recover", "fs-test-idle-pack" }) do
        table.insert(solution.production_lines, {
            recipe_typed_name = tn.create_typed_name("recipe", recipe),
            machine_typed_name = tn.create_typed_name("machine", "fs-test-idle-machine"),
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
    local editor = assert(fs_util.find_lower(window, "solution_editor"), "no editor")

    ---What control.lua's on_tick does, until nothing needs solving or, with
    ---`stop_at_probe`, until the next thing to solve is a probe.
    ---@param stop_at_probe boolean
    local function pump(stop_at_probe)
        local steps = 0
        while true do
            local force_data, next_solution = pre_solve.find_the_need_for_solve()
            if not (force_data and next_solution) then break end
            if stop_at_probe and next_solution.idle_probe_end then break end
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

    ---The Required cells, by recipe name: every sentence key of the idle reason
    ---in the tooltip, those of the nested cause text included.
    ---@return table<string, string>
    local function cells()
        local found = {}
        for e in fs_util.dfs_lower(editor) do
            local result = e.type == "label" and e.tags.result_typed_name --[[@as TypedName?]]
            local tooltip = result and e.tooltip
            local is_required = type(tooltip) == "table"
                and (tooltip[1] == "factory-solver-required-tooltip"
                    or (type(tooltip[2]) == "table" and tooltip[2][1] == "factory-solver-required-tooltip"))
            if result and is_required then
                local keys = {}
                local text = tooltip[4]
                if type(text) == "table" then
                    for i = 4, #text, 2 do
                        local sentence = text[i]
                        if sentence[1] == "" then
                            for j = 2, #sentence, 2 do keys[#keys + 1] = sentence[j][1] end
                        else
                            keys[#keys + 1] = sentence[1]
                        end
                    end
                end
                found[result.name] = " " .. table.concat(keys, " ") .. " "
            end
        end
        return found
    end

    ---@param text string
    ---@param key string Sentence key, without the common prefix.
    ---@return boolean
    local function says(text, key)
        return text:find(" factory-solver-idle-" .. key .. " ", 1, true) ~= nil
    end

    -- The plan is out, its probe is not solved yet.
    pump(true)
    assert(solution.solver_state == "finished", "solver_state is " .. tostring(solution.solver_state))
    local found = cells()
    assert(found["fs-test-idle-crush"] == "  ", "the running line carries a reason:" .. found["fs-test-idle-crush"])
    for _, recipe in ipairs({ "fs-test-idle-react", "fs-test-idle-recover", "fs-test-idle-pack" }) do
        assert(says(found[recipe], "cause-calculating"), recipe .. " does not say the cause is being worked out:" .. found[recipe])
    end
    assert(says(found["fs-test-idle-react"], "leftover"), "react does not name the leftover:" .. found["fs-test-idle-react"])
    assert(solution.idle_probes and #solution.idle_probes == 1, "not exactly one probe was asked for")

    -- The pump solves the probe; the rows are told.
    pump(false)
    assert(#solution.idle_probes == 0, "the settled probe was kept")
    local pack = tn.create_typed_name("recipe", "fs-test-idle-pack")
    local cause = assert(solution.idle_causes[vk.material(pack)], "no cause for the chain")
    assert(cause.saved and cause.saved.typed_name.name == "iron-plate", "the leftover worked up is not the iron plate")
    local bought = cause.added[1]
    assert(bought.kind == "makeup" and bought.typed_name.name == "copper-plate", "the dearest item is not bought copper plate")
    local per_plate = bought.amount / -cause.saved.amount
    assert(math.abs(per_plate - 3) < 0.01, "copper plates per iron plate: " .. per_plate)
    assert(cause.ratio > 2.9, "ratio " .. cause.ratio)

    found = cells()
    for _, recipe in ipairs({ "fs-test-idle-react", "fs-test-idle-recover" }) do
        local text = found[recipe]
        assert(says(text, "cause-leftover") and says(text, "cause-makeup") and says(text, "cause-ratio")
            and says(text, "cause-makeup-note"), recipe .. " does not name the cause:" .. text)
        assert(not says(text, "cause-calculating") and not says(text, "leftover-why"), recipe .. " still says the old thing:" .. text)
    end
    assert(says(found["fs-test-idle-pack"], "cause-leftover-here"), "pack is not told as the end of the chain:" .. found["fs-test-idle-pack"])

    -- An edit drops the answer with the plan it was about.
    save.update_constraint(solution, 1, { limit_type = "lower", limit_amount_per_second = 2 })
    local force_data, next_solution = pre_solve.find_the_need_for_solve()
    assert(force_data and next_solution == solution, "the edit did not arm a solve")
    pre_solve.forwerd_solve(force_data, solution)
    assert(solution.idle_causes == nil and solution.idle_probes == nil, "the solve kept the old cause")
    pump(false)
    assert(solution.solver_state == "finished", "second plan: solver_state is " .. tostring(solution.solver_state))
    assert(says(cells()["fs-test-idle-react"], "cause-leftover"), "no cause after the edit")

    window.destroy()
    solutions[name] = nil
    rcon.print(string.format("GUITEST PASS: an idle chain names what makes running it dearer (%.2f copper plates per iron plate, %.0f times the leftover)",
        per_plate, cause.ratio))
end)
if not ok then
    rcon.print("GUITEST FAIL: idle_cause errored: " .. tostring(err))
end
