-- solver/idle_lines.lua: why a placed line runs no machines, read off the flows
-- of a plan. Most cases hand the reader a plan (machine counts) directly, so
-- what they pin is the reading, not what the solver happens to choose; two read
-- a plan the solver made.
--
-- The last cases are about what running an idle chain would cost: where a chain
-- ends and how hard a probe pushes it, the comparison of a forced plan with the
-- real one (M.compare, on plans written by hand), and the probe as the tick
-- pump drives it (manage/pre_solve.lua request_idle_probes / idle_probe_need /
-- settle_idle_probe, manage/report.lua get_idle_reasons / get_idle_cause).

local harness = require "tests/harness"
local lp = require "solver/linear_programming"
local cp = require "solver/create_problem"
local idle_lines = require "solver/idle_lines"
local pre_solve = require "manage/pre_solve"
local report = require "manage/report"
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

table.insert(cases, {
    name = "flows are compared on the solver's scale: heat in joules does not make an item line idle",
    run = function()
        -- A reactor line moves a gigajoule a second next to a line that moves
        -- a quarter of an item; on the raw numbers the second would be noise.
        local lines = {
            line("burn", { { type = "virtual_material", name = "<heat>", quality = "normal", amount_per_second = 1e9 } },
                { item("cell", 0.25) }),
            line("crush", { item("cell", 0.25) }, { item("ore", 1) }),
            line("pack", { item("crate", 1) }, { item("cell", 1) }),
        }
        local machines = { [recipe("burn")] = 1, [recipe("crush")] = 1, [recipe("pack")] = 0 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("ore", "lower", 1) }, {})
        harness.assert_true(reasons[recipe("crush")] == nil, "crush runs")
        harness.assert_true(reasons[recipe("burn")] == nil, "burn runs")
        harness.assert_eq(reasons[recipe("pack")].kind, "no_use", "pack stands still")
        -- The probe level is a share of the scale, heat weighed like the solver weighs it:
        -- 1e9 J/s is 1e4 units, pack moves 1 a machine.
        harness.assert_near(reasons[recipe("pack")].probe_level, 100, 1e-6, "pack: probe level")
    end,
})

table.insert(cases, {
    name = "an idle chain names its end, and how hard a probe pushes it",
    run = function()
        local lines = chain()
        local machines = { [recipe("smelt")] = 5, [recipe("press")] = 1e-9, [recipe("carve")] = 0, [recipe("build")] = 0 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("ore", "lower", 5) }, {})
        harness.assert_eq(reasons[recipe("press")].chain_end.name, "build", "press leads to build")
        harness.assert_eq(reasons[recipe("carve")].chain_end.name, "build", "carve leads to build")
        harness.assert_eq(reasons[recipe("build")].chain_end.name, "build", "build is its own end")
        -- A hundredth of the plan's largest flow (5 a second), over the line's own (1 a machine).
        harness.assert_near(reasons[recipe("build")].probe_level, 0.05, 1e-9, "build: probe level")
        harness.assert_near(reasons[recipe("press")].probe_level, 0.025, 1e-9, "press: probe level")
    end,
})

table.insert(cases, {
    name = "idle lines that only lead back to each other share one end",
    run = function()
        local lines = {
            line("forward", { item("b", 1) }, { item("a", 1) }),
            line("back", { item("a", 1) }, { item("b", 1) }),
            line("dig", { item("ore", 1) }, {}),
        }
        local machines = { [recipe("forward")] = 0, [recipe("back")] = 0, [recipe("dig")] = 4 }
        local reasons = idle_lines.explain(lines, {}, machines, { constraint("ore", "lower", 4) }, {})
        harness.assert_eq(reasons[recipe("forward")].chain_end.name, "back", "forward: the line placed last")
        harness.assert_eq(reasons[recipe("back")].chain_end.name, "back", "back: the same one")
    end,
})

-- Ore is crushed into cells (the target: use up the ore). Working a cell up
-- takes four units of a catalyst, of which the next step gives one back: three
-- have to be bought for every cell. The sample that comes out can be packed.
-- (A cell makes ten units of the spent material, so that buying the catalyst
-- is the cheapest way to run the chain, not buying what comes after it.)
local function catalyst_chain()
    return {
        line("crush", { item("cell", 1) }, { item("ore", 1) }),
        line("react", { item("spent", 10) }, { item("cell", 1), item("catalyst", 4) }),
        line("recover", { item("catalyst", 1), item("sample", 1) }, { item("spent", 10) }),
        line("pack", { item("trophy", 1) }, { item("sample", 1) }),
    }
end

---A Problem.primals stand-in.
---@param entries [string, PrimalKind, string?, number][] key, kind, material, cost
---@return table<string, Primal>
local function primals(entries)
    local map = {}
    for _, entry in ipairs(entries) do
        map[entry[1]] = { key = entry[1], kind = entry[2], material = entry[3], cost = entry[4] }
    end
    return map
end

table.insert(cases, {
    name = "compare: what a forced chain takes more of, against the leftover it works up",
    run = function()
        local lines = catalyst_chain()
        local constraints = { constraint("ore", "lower", 1) }
        local cell, catalyst, trophy = "item/cell/normal", "item/catalyst/normal", "item/trophy/normal"
        local function price_list(makeup)
            return primals({
                { recipe("crush"), "recipe", nil, 0.5 }, { recipe("react"), "recipe", nil, 0.5 },
                { recipe("recover"), "recipe", nil, 0.5 }, { recipe("pack"), "recipe", nil, 0.5 },
                { vk.surplus_sink(cell), "surplus_sink", cell, 1000 },
                { vk.shortage_source(catalyst), "shortage_source", catalyst, makeup },
                { vk.final_sink(trophy), "final_sink", trophy, 0 },
                -- The forcing itself, as the probe's build carries it.
                { vk.elastic(vk.limit(recipe("pack"))), "elastic", recipe("pack"), 2 ^ 20 },
            })
        end
        local actual = {
            machines = { [recipe("crush")] = 1 },
            primals = price_list(60000),
            x = { [recipe("crush")] = 1, [vk.surplus_sink(cell)] = 1 },
        }
        -- The probe ran the chain at a tenth and missed a little of the forcing.
        -- Its own price list differs; the real plan's is the one that counts.
        local probe = {
            machines = { [recipe("crush")] = 1, [recipe("react")] = 0.1, [recipe("recover")] = 0.1, [recipe("pack")] = 0.1 },
            primals = price_list(7),
            x = {
                [recipe("crush")] = 1, [recipe("react")] = 0.1, [recipe("recover")] = 0.1, [recipe("pack")] = 0.1,
                [vk.surplus_sink(cell)] = 0.9, [vk.shortage_source(catalyst)] = 0.3, [vk.final_sink(trophy)] = 0.1,
                [vk.elastic(vk.limit(recipe("pack")))] = 0.02,
            },
        }
        local chain_end = lines[4].recipe_typed_name
        local cause = assert(idle_lines.compare(lines, {}, constraints, actual, probe, chain_end, 0.12))
        harness.assert_eq(cause.chain_end.name, "pack", "the forced line")
        harness.assert_eq(cause.saved.typed_name.name, "cell", "works up the cells")
        harness.assert_near(cause.saved.amount, -0.1, 1e-9, "a tenth of them")
        harness.assert_near(cause.saved.cost, -100, 1e-6, "at the leftover price")
        harness.assert_eq(#cause.added, 1, "one thing dear enough to name (the machines are far below)")
        harness.assert_eq(cause.added[1].kind, "makeup", "bought on top of what the lines make")
        harness.assert_eq(cause.added[1].typed_name.name, "catalyst", "the catalyst")
        harness.assert_near(cause.added[1].amount / -cause.saved.amount, 3, 1e-9, "three for every cell")
        harness.assert_near(cause.added[1].cost, 18000, 1e-6, "at the real plan's price, not the probe's")
        harness.assert_near(cause.ratio, (18000 + 0.15) / 100, 1e-6, "the forcing it missed is not part of the price")
        harness.assert_eq(cause.saves_nothing, false, "saves_nothing")
        harness.assert_eq(cause.exhausted, nil, "nine tenths of the cells are still left")

        -- A probe that pushed hard enough to use the cells up is marked.
        local hard = {
            machines = { [recipe("crush")] = 1, [recipe("react")] = 0.95, [recipe("recover")] = 0.95, [recipe("pack")] = 0.95 },
            primals = actual.primals,
            x = {
                [recipe("crush")] = 1, [recipe("react")] = 0.95, [recipe("recover")] = 0.95, [recipe("pack")] = 0.95,
                [vk.surplus_sink(cell)] = 0.05, [vk.shortage_source(catalyst)] = 2.85, [vk.final_sink(trophy)] = 0.95,
            },
        }
        harness.assert_eq(assert(idle_lines.compare(lines, {}, constraints, actual, hard, chain_end, 0.95)).exhausted, true,
            "the leftover is used up")

        -- A probe that gave the forcing up says nothing.
        local still = { machines = { [recipe("crush")] = 1, [recipe("pack")] = 1e-6 }, primals = actual.primals, x = actual.x }
        harness.assert_eq(idle_lines.compare(lines, {}, constraints, actual, still, chain_end, 0.12), nil, "not moved")

        -- Nothing to work up: only raw input and machines, nothing saved.
        local plain_lines = chain()
        local wood = "item/wood/normal"
        local plain_prices = primals({
            { recipe("carve"), "recipe", nil, 0.5 },
            { vk.initial_source(wood), "initial_source", wood, 1 },
        })
        local carve = plain_lines[3].recipe_typed_name
        local idle = { machines = {}, primals = plain_prices, x = {} }
        local carving = {
            machines = { [recipe("carve")] = 2 }, primals = plain_prices,
            x = { [recipe("carve")] = 2, [vk.initial_source(wood)] = 2 },
        }
        local plain = assert(idle_lines.compare(plain_lines, {}, {}, idle, carving, carve, 2))
        harness.assert_eq(plain.saved, nil, "no leftover worked up")
        harness.assert_eq(plain.saves_nothing, true, "nothing saved at all")
        harness.assert_eq(plain.added[1].kind, "import", "raw input comes first")
        harness.assert_eq(plain.added[1].typed_name.name, "wood", "the wood")
        harness.assert_eq(plain.added[2].kind, "machines", "then the machines")
    end,
})

---A solution over fixture lines, as the pump sees one.
---@param lines NormalizedProductionLine[]
---@param norm string
---@return table
local function new_solution(lines, norm)
    return {
        name = "idle-cause",
        constraints = { constraint("ore", "lower", 1) },
        production_lines = {},
        quantity_of_machines_required = {},
        solver_state = "ready",
        solver_norm = norm,
        fixture_lines = lines,
    }
end

---Run `body` with the production-line normalizer handing out the fixture lines.
---@param lines NormalizedProductionLine[]
---@param body fun()
local function with_lines(lines, body)
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return lines end
    local ok, err = pcall(body)
    pre_solve.to_normalized_production_lines = saved
    if not ok then error(err, 0) end
end

---Call forwerd_solve as the on_tick pump does until the solution settles.
---@param force_data table
---@param solution table
local function pump(force_data, solution)
    local ticks = 0
    while solution.solver_state == "ready" or solution.solver_state == "calculating" do
        pre_solve.forwerd_solve(force_data, solution)
        ticks = ticks + 1
        assert(ticks <= 5000, "pump did not settle after " .. ticks .. " ticks (livelock)")
    end
    harness.assert_eq(solution.solver_state, "finished", "solver_state")
end

table.insert(cases, {
    name = "the probe of an idle chain: asked for by the first reader, solved by the pump, read once",
    run = function()
        -- The essential norm prices the catalyst as makeup and leaves the cells;
        -- the legacy norm takes it for a raw input and runs the chain (no line is
        -- idle there, so there is nothing to probe).
        for _, norm in ipairs({ "essential" }) do
            local lines = catalyst_chain()
            local solution = new_solution(lines, norm)
            local force_data = { research_bonuses = nil, solutions = { [solution.name] = solution } }
            with_lines(lines, function()
                pump(force_data, solution)
                harness.assert_near(solution.quantity_of_machines_required[recipe("crush")], 1, 1e-4, norm .. ": the ore is crushed")
                harness.assert_near(solution.quantity_of_machines_required[recipe("react")], 0, 1e-4, norm .. ": the cells are left")
                harness.assert_eq(pre_solve.idle_probe_need(solution), nil, norm .. ": nobody asked yet")

                local reasons = assert(report.get_idle_reasons({}, solution))
                local react = reasons[recipe("react")]
                harness.assert_eq(react.kind, "no_use", norm .. ": react kind")
                harness.assert_eq(joined(react.leftover), "cell", norm .. ": the cells are left over at react")
                harness.assert_eq(react.chain_end.name, "pack", norm .. ": the chain ends at pack")
                harness.assert_eq(report.get_idle_cause(solution, react), "calculating", norm .. ": the probe is due")

                local probe = assert(pre_solve.idle_probe_need(solution), norm .. ": a probe to solve")
                harness.assert_eq(probe.idle_probe_end.name, "pack", norm .. ": it forces the end of the chain")
                harness.assert_eq(#probe.constraints, 2, norm .. ": the forcing is one more constraint")
                harness.assert_eq(#solution.constraints, 1, norm .. ": ... on a list of its own")
                harness.assert_true(not pre_solve.settle_idle_probe(force_data, probe), norm .. ": not settled before it is solved")
                pump(force_data, probe)
                harness.assert_true(pre_solve.settle_idle_probe(force_data, probe), norm .. ": settled")
                harness.assert_eq(pre_solve.idle_probe_need(solution), nil, norm .. ": solved once")
                harness.assert_eq(#solution.idle_probes, 0, norm .. ": the probe itself is not kept")

                -- Every line of the chain reads the same answer.
                for _, name in ipairs({ "react", "recover", "pack" }) do
                    local status, cause = report.get_idle_cause(solution, reasons[recipe(name)])
                    harness.assert_eq(status, "ready", norm .. ": " .. name .. " status")
                    cause = assert(cause)
                    harness.assert_eq(cause.saved.typed_name.name, "cell", norm .. ": " .. name .. ": the leftover")
                    harness.assert_eq(cause.added[1].kind, "makeup", norm .. ": " .. name .. ": what is bought")
                    harness.assert_eq(cause.added[1].typed_name.name, "catalyst", norm .. ": " .. name .. ": the catalyst")
                    harness.assert_near(cause.added[1].amount / -cause.saved.amount, 3, 1e-3,
                        norm .. ": " .. name .. ": three for every cell")
                    harness.assert_true(cause.ratio > 2.9, norm .. ": " .. name .. ": dearer than the leftover")
                end

                -- The next solve of the plan drops the answer with the plan.
                solution.solver_state = "ready"
                pre_solve.forwerd_solve(force_data, solution)
                harness.assert_eq(solution.idle_reasons, nil, norm .. ": reasons dropped")
                harness.assert_eq(solution.idle_probes, nil, norm .. ": probes dropped")
                harness.assert_eq(solution.idle_causes, nil, norm .. ": causes dropped")
            end)
        end
    end,
})

table.insert(cases, {
    name = "the probe of an idle chain: one that uses the leftover up is repeated at a lower level",
    run = function()
        -- Beside the catalyst chain the plan moves a thousand units of mud a
        -- second, so a hundredth of its scale is ten machines of `pack` -- ten
        -- times what the leftover cells can feed. Two probes use the cells up;
        -- the third, at a hundredth of the first, reads true.
        local lines = catalyst_chain()
        lines[#lines + 1] = line("pump", { item("slurry", 1000) }, { item("mud", 1000) })
        local solution = new_solution(lines, "essential")
        solution.constraints[2] = constraint("mud", "lower", 1000)
        local force_data = { research_bonuses = nil, solutions = { [solution.name] = solution } }
        with_lines(lines, function()
            pump(force_data, solution)
            local reasons = assert(report.get_idle_reasons({}, solution))
            harness.assert_near(reasons[recipe("pack")].probe_level, 10, 1e-3, "the first probe forces ten machines")
            local solved, levels = 0, {}
            while true do
                local probe = pre_solve.idle_probe_need(solution)
                if not probe then break end
                levels[#levels + 1] = probe.idle_probe_level
                pump(force_data, probe)
                pre_solve.settle_idle_probe(force_data, probe)
                harness.assert_eq(report.get_idle_cause(solution, reasons[recipe("react")]),
                    pre_solve.idle_probe_need(solution) and "calculating" or "ready", "status after probe " .. #levels)
                solved = solved + 1
                assert(solved <= 10, "the probe is repeated without end")
            end
            harness.assert_eq(solved, 3, "three probes")
            harness.assert_near(levels[2], 1, 1e-4, "the second at a tenth")
            harness.assert_near(levels[3], 0.1, 1e-5, "the third at a hundredth")
            local status, cause = report.get_idle_cause(solution, reasons[recipe("react")])
            harness.assert_eq(status, "ready", "status")
            cause = assert(cause)
            harness.assert_eq(cause.exhausted, nil, "the last probe left cells over")
            harness.assert_eq(cause.saved.typed_name.name, "cell", "the leftover")
            harness.assert_near(cause.added[1].amount / -cause.saved.amount, 3, 1e-3, "three catalysts for every cell")
        end)
    end,
})

table.insert(cases, {
    name = "the probe of an idle chain: an edit in flight orphans it, a line without a leftover has none",
    run = function()
        local lines = catalyst_chain()
        local solution = new_solution(lines, "essential")
        local force_data = { research_bonuses = nil, solutions = { [solution.name] = solution } }
        with_lines(lines, function()
            pump(force_data, solution)
            report.get_idle_reasons({}, solution)
            local probe = assert(pre_solve.idle_probe_need(solution))
            pre_solve.forwerd_solve(force_data, probe)

            -- The plan is edited while its probe is being solved.
            solution.solver_state = "ready"
            pump(force_data, solution)
            harness.assert_eq(solution.idle_causes, nil, "no answer about the plan of before")
            pump(force_data, probe)
            harness.assert_true(pre_solve.settle_idle_probe(force_data, probe), "the orphan settles")
            harness.assert_eq(solution.idle_causes, nil, "... and leaves nothing behind")
        end)

        -- A line that stands still because others supply its product has no
        -- leftover in front of it: no probe.
        local two = {
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("recast", { item("plate", 1) }, { item("scrap", 3) }),
            line("press", { item("gear", 1) }, { item("plate", 2) }),
        }
        local plain = new_solution(two, "essential")
        plain.constraints = { constraint("gear", "lower", 5) }
        with_lines(two, function()
            pump({ research_bonuses = nil, solutions = {} }, plain)
            local reasons = assert(report.get_idle_reasons({}, plain))
            harness.assert_eq(reasons[recipe("recast")].kind, "other_supply", "recast stands still")
            harness.assert_eq(pre_solve.idle_probe_need(plain), nil, "no probe")
            harness.assert_eq(report.get_idle_cause(plain, reasons[recipe("recast")]), "none", "no cause to wait for")
        end)
    end,
})

return cases
