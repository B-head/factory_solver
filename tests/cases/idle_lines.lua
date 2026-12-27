-- solver/idle_lines.lua: why a placed line runs no machines, read off the flows
-- of a plan. Most cases hand the reader a plan (machine counts) directly, so
-- what they pin is the reading, not what the solver happens to choose; the last
-- two read a plan the solver made.

local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local idle_lines = require "solver/idle_lines"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

---@param name string
---@param minimum number
---@param maximum number
---@param amount number
---@return NormalizedAmount
local function fluid(name, minimum, maximum, amount)
    return {
        type = "fluid", name = name, quality = "normal",
        minimum_temperature = minimum, maximum_temperature = maximum, amount_per_second = amount,
    }
end

---@param name string
---@param limit_type LimitType
---@param amount number
---@param filter_type FilterType?
---@return Constraint
local function constraint(name, limit_type, amount, filter_type)
    return {
        type = filter_type or "item", name = name, quality = "normal",
        limit_type = limit_type, limit_amount_per_second = amount,
    }
end

---@param name string
---@return string
local function recipe(name) return "recipe/" .. name .. "/normal" end

---The recipe names of a list, joined, for a one-line comparison.
---@param typed_names TypedName[]?
---@return string
local function joined(typed_names)
    local names = {}
    for _, typed_name in ipairs(typed_names or {}) do names[#names + 1] = typed_name.name end
    return table.concat(names, ",")
end

-- A chain whose target is met at its first step: ore -> plate -> gear -> engine,
-- plus wood -> stick, where the engine also takes sticks. The plan makes plates
-- and nothing after them.
local function chain()
    return {
        line("smelt", { item("plate", 1) }, { item("ore", 1) }),
        line("press", { item("gear", 1) }, { item("plate", 2) }),
        line("carve", { item("stick", 1) }, { item("wood", 1) }),
        line("build", { item("engine", 1) }, { item("gear", 1), item("stick", 1) }),
    }
end

local cases = {}

table.insert(cases, {
    name = "a line whose products nobody takes: no_use, with where the plan stops",
    run = function()
        local lines = chain()
        -- press sits at the solver's residue, not at an exact zero.
        local machines = { [recipe("smelt")] = 5, [recipe("press")] = 1e-9, [recipe("carve")] = 0, [recipe("build")] = 0 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("ore", "lower", 5) }, {})

        harness.assert_true(reasons[recipe("smelt")] == nil, "a running line has no reason")

        local press = reasons[recipe("press")]
        harness.assert_eq(press.kind, "no_use", "press kind")
        harness.assert_eq(joined(press.takers), "build", "press: the line that would take the gears")
        harness.assert_eq(joined(press.leftover), "plate", "press: plates are left over at it")
        harness.assert_eq(#press.stops, 0, "press: nothing stops further upstream")
        harness.assert_eq(#press.missing, 0, "press: every ingredient is at hand")

        local build = reasons[recipe("build")]
        harness.assert_eq(build.kind, "no_use", "build kind")
        harness.assert_eq(#build.takers, 0, "build: nothing takes engines")
        harness.assert_eq(#build.leftover, 0, "build: none of its own ingredients is left over")
        harness.assert_eq(#build.stops, 1, "build: one stop upstream")
        harness.assert_eq(build.stops[1].typed_name.name, "plate", "build: the plan stops at the plates")
        harness.assert_eq(joined(build.stops[1].lines), "press", "build: ... which press would take")
        harness.assert_eq(#build.missing, 2, "build: gears and sticks are not being made")
        harness.assert_eq(build.missing[1].typed_name.name, "gear", "build: first missing ingredient")
        harness.assert_eq(joined(build.missing[1].lines), "press", "build: gears come from press")

        -- carve has its raw input at hand and feeds only an idle line.
        local carve = reasons[recipe("carve")]
        harness.assert_eq(carve.kind, "no_use", "carve kind")
        harness.assert_eq(joined(carve.takers), "build", "carve: build would take the sticks")
        harness.assert_eq(#carve.leftover + #carve.stops + #carve.missing, 0, "carve: nothing else to say")
    end,
})

table.insert(cases, {
    name = "a product in use that other lines make: other_supply",
    run = function()
        local lines = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("recast", { item("plate", 1) }, { item("scrap", 3) }),
            line("press", { item("gear", 1) }, { item("plate", 2) }),
        }
        local machines = { [recipe("smelt")] = 10, [recipe("recast")] = 0, [recipe("press")] = 5 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("gear", "lower", 5) }, {})

        local recast = reasons[recipe("recast")]
        harness.assert_eq(recast.kind, "other_supply", "recast kind")
        harness.assert_eq(recast.supplied[1].typed_name.name, "plate", "recast: the product in use")
        harness.assert_eq(joined(recast.supplied[1].lines), "smelt", "recast: who makes it instead")
        harness.assert_eq(recast.supplied[1].imported, false, "recast: nothing comes from outside")
        harness.assert_true(reasons[recipe("smelt")] == nil and reasons[recipe("press")] == nil, "the others run")
    end,
})

table.insert(cases, {
    name = "a product in use that comes from outside: other_supply, imported",
    run = function()
        local lines = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("recast", { item("plate", 1) }, { item("scrap", 3) }),
            line("press", { item("gear", 1) }, { item("plate", 2) }),
        }
        -- press takes 10 plates, smelt makes 4: the rest is brought in.
        local machines = { [recipe("smelt")] = 4, [recipe("recast")] = 0, [recipe("press")] = 5 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("gear", "lower", 5) }, {})
        local recast = reasons[recipe("recast")]
        harness.assert_eq(recast.kind, "other_supply", "kind")
        harness.assert_eq(joined(recast.supplied[1].lines), "smelt", "the line that makes part of it")
        harness.assert_eq(recast.supplied[1].imported, true, "the rest comes from outside")

        -- Nothing makes it at all.
        machines[recipe("smelt")] = 0
        reasons = idle_lines.explain(lines, {}, machines, { constraint("gear", "lower", 5) }, {})
        harness.assert_eq(reasons[recipe("smelt")].kind, "other_supply", "smelt kind")
        harness.assert_eq(#reasons[recipe("smelt")].supplied[1].lines, 0, "no line makes plates")
        harness.assert_eq(reasons[recipe("smelt")].supplied[1].imported, true, "all of it comes from outside")
    end,
})

table.insert(cases, {
    name = "a target asks for the product: in use even when nothing takes it",
    run = function()
        local lines = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("recast", { item("plate", 1) }, { item("scrap", 3) }),
        }
        local machines = { [recipe("smelt")] = 5, [recipe("recast")] = 0 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("plate", "lower", 5) }, {})
        harness.assert_eq(reasons[recipe("recast")].kind, "other_supply", "asked by a lower target")
        harness.assert_eq(joined(reasons[recipe("recast")].supplied[1].lines), "smelt", "made by smelt")

        -- An upper target asks for nothing.
        reasons = idle_lines.explain(lines, {}, machines, { constraint("plate", "upper", 5) }, {})
        harness.assert_eq(reasons[recipe("recast")].kind, "no_use", "an upper target is no demand")
    end,
})

table.insert(cases, {
    name = "what a target asks for is not a leftover; a line without products says so",
    run = function()
        local lines = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("press", { item("gear", 1) }, { item("plate", 2) }),
            line("scrap", {}, { item("plate", 1) }),
        }
        local machines = { [recipe("smelt")] = 5, [recipe("press")] = 0, [recipe("scrap")] = 0 }
        -- The plates are the order: they leave, and that is not "left over".
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("plate", "lower", 5) }, {})
        harness.assert_eq(reasons[recipe("press")].kind, "no_use", "press kind")
        harness.assert_eq(#reasons[recipe("press")].leftover, 0, "press: ordered plates are no leftover")
        harness.assert_eq(reasons[recipe("press")].no_products, nil, "press makes something")
        harness.assert_eq(reasons[recipe("scrap")].kind, "no_use", "scrap kind")
        harness.assert_eq(reasons[recipe("scrap")].no_products, true, "scrap makes nothing")

        -- With the order on the ore instead, the same plates are left over.
        reasons = idle_lines.explain(lines, {}, machines, { constraint("ore", "lower", 5) }, {})
        harness.assert_eq(joined(reasons[recipe("press")].leftover), "plate", "press: plates left over")
        harness.assert_eq(joined(reasons[recipe("scrap")].leftover), "plate", "scrap: plates left over")
    end,
})

table.insert(cases, {
    name = "disconnected and limited come before the flow reading",
    run = function()
        local lines = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("recast", { item("plate", 1) }, { item("scrap", 3) }),
            line("melt", { item("slag", 1) }, { item("scrap", 1) }),
            line("twist", { item("cable", 2) }, { item("copper", 1) }),
        }
        local machines = { [recipe("smelt")] = 5, [recipe("recast")] = 0, [recipe("melt")] = 0 }
        local constraints = {
            constraint("plate", "lower", 5),
            constraint("recast", "upper", 0, "recipe"),
            constraint("slag", "equal", 0),
        }
        local reasons = idle_lines.explain(lines, {}, machines, constraints, { [recipe("twist")] = true })
        harness.assert_eq(reasons[recipe("twist")].kind, "disconnected", "twist")
        harness.assert_eq(reasons[recipe("recast")].kind, "limited", "recast: its recipe is held at zero")
        harness.assert_eq(reasons[recipe("recast")].limited_by.type, "recipe", "recast: limited by the recipe")
        harness.assert_eq(reasons[recipe("melt")].kind, "limited", "melt: its product is held at zero")
        harness.assert_eq(reasons[recipe("melt")].limited_by.name, "slag", "melt: limited by slag")
    end,
})

table.insert(cases, {
    name = "a use through a temperature bridge counts, with the lines behind it",
    run = function()
        local lines = {
            line("boil", { fluid("steam", 165, 165, 10) }, { item("water", 10) }),
            line("superheat", { fluid("steam", 500, 500, 10) }, { item("water", 10) }),
            line("turbine", { item("power", 1) }, { fluid("steam", 15, 1000, 10) }),
        }
        local bridges = cp.create_temperature_bridges(lines)
        harness.assert_eq(#bridges, 2, "one bridge per steam temperature")
        local machines = { [recipe("boil")] = 2, [recipe("superheat")] = 0, [recipe("turbine")] = 2 }
        for _, bridge in ipairs(bridges) do
            -- Only the 165-degree steam is relabelled.
            machines[vk.material(bridge.recipe_typed_name)] = bridge.ingredients[1].minimum_temperature == 165 and 20 or 0
        end
        local reasons = idle_lines.explain(lines, bridges, machines, { constraint("power", "lower", 2) }, {})

        local superheat = reasons[recipe("superheat")]
        harness.assert_eq(superheat.kind, "other_supply", "kind")
        harness.assert_eq(superheat.supplied[1].typed_name.minimum_temperature, 500, "named as the line makes it")
        harness.assert_eq(joined(superheat.supplied[1].lines), "boil", "the boiler behind the other bridge")
        harness.assert_eq(superheat.supplied[1].imported, false, "nothing from outside")
        for _, bridge in ipairs(bridges) do
            harness.assert_true(reasons[vk.material(bridge.recipe_typed_name)] == nil, "a bridge is not a line")
        end

        -- With the turbine idle too, steam at hand through a bridge is not
        -- "missing": the boiler would make it.
        machines = { [recipe("boil")] = 0, [recipe("superheat")] = 0, [recipe("turbine")] = 0 }
        reasons = idle_lines.explain(lines, bridges, machines, {}, {})
        local turbine = reasons[recipe("turbine")]
        harness.assert_eq(turbine.kind, "no_use", "turbine kind")
        harness.assert_eq(#turbine.missing, 1, "turbine: steam is not being made")
        harness.assert_eq(joined(turbine.missing[1].lines), "boil,superheat", "turbine: both boilers could make it")
        harness.assert_eq(joined(reasons[recipe("boil")].takers), "turbine", "boil: the turbine would take it")
    end,
})

table.insert(cases, {
    name = "fuel and its residue are read like an ingredient and a product",
    run = function()
        local reactor = line("react", { item("heat", 1) }, {})
        reactor.fuel_ingredient = item("cell", 1)
        reactor.fuel_burnt_result = item("spent-cell", 1)
        local lines = {
            line("assemble", { item("cell", 1) }, { item("uranium", 1) }),
            reactor,
            line("reprocess", { item("uranium", 1) }, { item("spent-cell", 2) }),
        }
        local machines = { [recipe("assemble")] = 3, [recipe("react")] = 0, [recipe("reprocess")] = 0 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("uranium", "lower", 3) }, {})
        harness.assert_eq(reasons[recipe("react")].kind, "no_use", "react kind")
        harness.assert_eq(joined(reasons[recipe("react")].leftover), "cell", "react: its fuel is left over")
        harness.assert_eq(joined(reasons[recipe("react")].takers), "reprocess", "react: the spent cells have a taker")
        -- reprocess makes uranium, which assemble takes: its product is in use.
        harness.assert_eq(reasons[recipe("reprocess")].kind, "other_supply", "reprocess kind")
        harness.assert_eq(reasons[recipe("reprocess")].supplied[1].imported, true, "uranium comes from outside")
        harness.assert_eq(reasons[recipe("reprocess")].missing[1].typed_name.name, "spent-cell", "and it has no spent cells")
    end,
})

table.insert(cases, {
    name = "idle lines that wait for each other end the upstream walk",
    run = function()
        -- a -> b -> a is a loop that is not running; nothing else is placed.
        local lines = {
            line("forward", { item("b", 1) }, { item("a", 1) }),
            line("back", { item("a", 1) }, { item("b", 1) }),
            line("dig", { item("ore", 1) }, {}),
        }
        local machines = { [recipe("forward")] = 0, [recipe("back")] = 0, [recipe("dig")] = 4 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("ore", "lower", 4) }, {})
        harness.assert_eq(reasons[recipe("forward")].kind, "no_use", "forward kind")
        harness.assert_eq(joined(reasons[recipe("forward")].takers), "back", "forward: back would take b")
        harness.assert_eq(joined(reasons[recipe("forward")].missing[1].lines), "back", "forward: a comes from back")
        harness.assert_eq(#reasons[recipe("forward")].stops, 0, "no leftover anywhere in the loop")
    end,
})

table.insert(cases, {
    name = "a plan with no flow at all: every connected line is idle, none errors",
    run = function()
        local lines = chain()
        local reasons = idle_lines.explain(lines, {}, {}, { constraint("engine", "upper", 1) }, {})
        for _, l in ipairs(lines) do
            harness.assert_eq(reasons[vk.material(l.recipe_typed_name)].kind, "no_use", l.recipe_typed_name.name)
        end
    end,
})

table.insert(cases, {
    name = "read off a solved plan: the dearer of two recipes stands still",
    run = function()
        local lines = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("recast", { item("plate", 1) }, { item("scrap", 3) }),
            line("press", { item("gear", 1) }, { item("plate", 2) }),
        }
        local constraints = { constraint("gear", "lower", 5) }
        local problem = cp.create_problem("idle-two-recipes", constraints, lines)
        local state, vars = harness.solve_to_completion(lp, problem, { tolerance = 1e-6, iterate_limit = 300 })
        harness.assert_eq(state, "finished", "solver_state")
        local machines = problem:filter_result(vars)
        harness.assert_near(machines[recipe("smelt")], 10, 1e-3, "smelt makes the plates")

        local reasons = idle_lines.explain(lines, cp.create_temperature_bridges(lines), machines, constraints,
            problem.inactive_recipe_variables)
        harness.assert_true(reasons[recipe("smelt")] == nil and reasons[recipe("press")] == nil, "both run")
        harness.assert_eq(reasons[recipe("recast")].kind, "other_supply", "recast")
        harness.assert_eq(joined(reasons[recipe("recast")].supplied[1].lines), "smelt", "recast: smelt supplies")
        harness.assert_eq(reasons[recipe("recast")].supplied[1].imported, false, "recast: nothing from outside")
    end,
})

table.insert(cases, {
    name = "read off a solved plan: a target at the end runs every line",
    run = function()
        local lines = chain()
        local constraints = { constraint("engine", "lower", 2) }
        local problem = cp.create_problem("idle-chain-end", constraints, lines)
        local state, vars = harness.solve_to_completion(lp, problem, { tolerance = 1e-6, iterate_limit = 300 })
        harness.assert_eq(state, "finished", "solver_state")
        local reasons = idle_lines.explain(lines, cp.create_temperature_bridges(lines), problem:filter_result(vars),
            constraints, problem.inactive_recipe_variables)
        harness.assert_true(next(reasons) == nil, "no line is idle")
    end,
})

return cases
