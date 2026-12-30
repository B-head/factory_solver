-- The player's two markers on a real plan (tests/fixtures/nuc_sample.lua): how
-- many of its 25 lines run under which markers, through the tick pump.
--
-- The plan's only target is "use 15 uranium ore a second", which the first
-- line meets. Whether the lines further down run is decided by the markers:
--
--   * "may be left over" alone moves nothing, however many materials carry it;
--   * "may be bought" on the two inputs the lower lines wait for (antimony
--     oxide, plastic) moves nothing alone either: with nothing allowed to be
--     left over, stopping at the fuel cell leaves the least over;
--   * both kinds together run the plan down to the first marked material of
--     the main path (plutonium peroxide), where leaving it is cheap;
--   * with the main path unmarked, two "may be left over" markers are enough
--     to run every line. Those lines use up everything that is not marked: at
--     the purchase marker's price of before 2026-12-30 (1 a unit) they ran an
--     eighth slower, on 149.2 machines, and left a little purex concentrate
--     and `sb-hpo-pu` over rather than buy the plastic for
--     them (docs/research/marker-variety.md);
--   * a marker stops the line whose only job is to use the marked material up:
--     with all 15 off the main path marked, the plutonium shuffle that turns
--     two marked isotopes into others stops, and 24 lines run on about half
--     the machines (it ran, and all 25 with it, under the marker's price of
--     before 2026-12-28; docs/research/marker-price.md).
--
-- The numbers are the plan's state, not a goal: this file is what the audit's
-- third question (can a player steer the plan with markers?) is tracked on for
-- a plan whose wanted outcome is known. A change that makes more lines run on
-- fewer markers should change the numbers here, on purpose.

local harness = require "tests/harness"
local pre_solve = require "manage/pre_solve"
local tn = require "manage/typed_name"

local dump = require "tests/fixtures/nuc_sample"

local cases = {}

---@param name string
---@return TypedName
local function item(name) return { type = "item", name = name, quality = "normal" } end

-- The two inputs the lines below the fuel cell need from outside.
local BOUGHT = { item("sb-oxide"), item("plastic-bar") }
-- The marked materials that the main path runs through.
local MAIN_PATH = {
    ["plutonium-peroxide"] = true, ["plutonium-oxide"] = true, ["pu-238"] = true,
    ["industrial-solvent"] = true, ["soda-ash"] = true,
}

---The plan's "may be left over" markers that pass `keep`.
---@param keep fun(typed_name: TypedName): boolean
---@return TypedName[]
local function left_over(keep)
    local list = {}
    for _, typed_name in ipairs(dump.surplus_allowed) do
        if keep(typed_name) then list[#list + 1] = typed_name end
    end
    return list
end

---Solve the plan with the given markers and count the lines that run.
---@param surplus_allowed TypedName[]?
---@param purchase_allowed TypedName[]?
---@return integer running
---@return number machines
local function solve(surplus_allowed, purchase_allowed)
    local solution = {
        name = "nuc-sample", constraints = dump.constraints, production_lines = {},
        solver_state = "ready", solver_norm = "essential",
        surplus_allowed = surplus_allowed, purchase_allowed = purchase_allowed,
    }
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return dump.normalized_lines end
    local ok, err = pcall(function()
        local ticks = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            ticks = ticks + 1
            assert(ticks <= 5000, "pump did not settle after " .. ticks .. " ticks (livelock)")
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then error(err, 0) end
    harness.assert_eq(solution.solver_state, "finished", "solver_state")
    local running, machines = 0, 0
    for _, line in ipairs(dump.normalized_lines) do
        local count = solution.raw_variables.x[tn.typed_name_to_variable_name(line.recipe_typed_name)] or 0
        machines = machines + count
        -- The floor the audit calls a recipe idle under (audit_lib.IDLE_MACHINES).
        if count > 1e-4 then running = running + 1 end
    end
    return running, machines
end

table.insert(cases, {
    name = "markers on Nuc Sample: lines that run under each set of markers",
    run = function()
        harness.assert_eq(#dump.normalized_lines, 25, "lines placed")
        harness.assert_eq(#dump.surplus_allowed, 20, "markers the plan was shared with")
        local all = left_over(function() return true end)
        local off_main = left_over(function(typed_name) return not MAIN_PATH[typed_name.name] end)
        local two = left_over(function(typed_name) return typed_name.name == "pu-239" or typed_name.name == "phosphorous-acid" end)
        harness.assert_eq(#off_main, 15, "markers off the main path")
        harness.assert_eq(#two, 2, "the two markers that are enough")

        harness.assert_eq((solve(nil, nil)), 11, "no marker")
        harness.assert_eq((solve(all, nil)), 11, "as shared: 20 may be left over")
        harness.assert_eq((solve(off_main, nil)), 11, "15 may be left over, nothing may be bought")
        harness.assert_eq((solve(nil, BOUGHT)), 11, "2 may be bought, nothing may be left over")
        harness.assert_eq((solve(all, BOUGHT)), 19, "2 may be bought, 20 may be left over: stops at the marked main path")
        local running, machines = solve(off_main, BOUGHT)
        harness.assert_eq(running, 24, "2 may be bought, 15 may be left over: the shuffle of marked isotopes stops")
        harness.assert_near(machines, 81.6, 0.1, "machines without the shuffle")
        running, machines = solve(two, BOUGHT)
        harness.assert_eq(running, 25, "2 may be bought, 2 may be left over")
        harness.assert_near(machines, 159.9, 0.1, "machines of the plan that runs every line")
    end,
})

return cases
