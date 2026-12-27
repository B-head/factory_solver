---@diagnostic disable: undefined-global
--
-- Debug-only synthetic prototypes for exercising factory_solver's prototype ->
-- virtual-recipe -> pre_solve layer WITHOUT depending on any third-party mod.
--
-- This file is pcall-require()d from data.lua and excluded from the published
-- mod via info.json `package.ignore`, so it loads in any dev checkout (including
-- the headless RCON smoke in tests/smoke_rcon.ps1 and the console) but never
-- reaches a shipped save. The historical inline `fs-test-*` / `fbtest-*` /
-- `fes-*` blocks that used to live in data.lua are consolidated here. (It was
-- gated on `mods["debugadapter"]` until that proved unreachable from the RCON
-- tooling -- the debugadapter mod can't load on a server, and
-- --enable-unsafe-lua-debug-api is rejected with servers.)
--
-- The headless suite (tests/run.lua) covers the pure-LP layer (temperature
-- bridges, reachability, quality recycling, ...). It cannot reach virtual-recipe
-- GENERATION (manage/virtual.lua), fuel/temperature acceptance resolution
-- (manage/accessor.lua), or machine<->category binding, because those read live
-- LuaXxxPrototype objects. Vanilla + Space Age exercises most of those branches;
-- the prototypes below fill the branches that no vanilla prototype hits and that
-- would otherwise require installing Pyanodons / KS_Power / etc. to surface.
--
-- Each group is guarded on the specific base prototype it deep-copies, so a
-- base-only or Space-Age-less install silently skips the groups it can't build
-- instead of hard-erroring at the data stage.
--
-- NOTE FOR FIRST LOAD: this file has no headless coverage (it is data-stage
-- only). After editing it, boot once to confirm the data stage loads clean --
-- `pwsh tests/console.ps1 -Run '=1'` is the quickest check (data.lua re-raises
-- any genuine error here; only a missing-file "not found" is swallowed). The
-- debugger works too.

local raw = data.raw

-- Factorio 2.1 replaces a recipe's `category` + `additional_categories` fields
-- with a single `categories` array (and hard-errors at the data stage if it
-- sees the old fields at all); 2.0 has no `categories` field. `mods` is the
-- data stage's version-mapping table (mods["base"] -> a version string like
-- "2.1.9"), so branch on it here rather than picking one field shape and
-- breaking the other engine.
local base_version = mods["base"] or "0.0.0"
local base_major, base_minor = base_version:match("^(%d+)%.(%d+)")
local SUPPORTS_CATEGORIES_ARRAY = tonumber(base_major) > 2
    or (tonumber(base_major) == 2 and tonumber(base_minor) >= 1)

---Sets the right recipe-category field(s) for whichever engine is loading:
---2.1+'s `categories` array, or 2.0's `category` + `additional_categories`.
---@param recipe_def table
---@param categories string[]
---@return table
local function with_categories(recipe_def, categories)
    if SUPPORTS_CATEGORIES_ARRAY then
        recipe_def.categories = categories
    else
        recipe_def.category = categories[1]
        if categories[2] then
            recipe_def.additional_categories = { table.unpack(categories, 2) }
        end
    end
    return recipe_def
end

-- ============================================================================
-- Dedicated display + crafting buckets.
--
-- Every prototype defined in this file is deep-copied from a vanilla one and so
-- inherits that source's item-subgroup (and, for the entity copies, the source
-- entity's subgroup). In factory_solver's group/subgroup pickers that scatters
-- the synthetic prototypes through the real groups, intermixed with whatever
-- other mods are loaded -- pure noise. So `extend_test()` (used in place of
-- `data:extend` throughout this file) stamps a single dedicated `fs-test` item-subgroup
-- (under the vanilla "other" group) onto everything it adds, collecting them in
-- one place, and marks each `hidden = true` so they stay out of the default
-- pickers entirely (factory_solver has a toggle to show hidden prototypes when
-- the test data is actually wanted). recipe-category / item-subgroup prototypes
-- are skipped (they carry neither field).
--
-- The test crafting categories below replace the vanilla crafting_categories the
-- test MACHINES used to borrow. A machine that kept "crafting" / "crafting-with-
-- fluid" surfaced as a selectable option for every real recipe in those
-- categories (get_machines_in_category returns all entities with the category);
-- moving them onto dedicated categories -- with the test recipes they need to
-- stay assignable -- keeps them out of vanilla machine lists.
-- ============================================================================

-- Meta prototypes that carry neither subgroup nor hidden, so the stamping below
-- skips them.
local NO_STAMP = { ["recipe-category"] = true, ["item-subgroup"] = true, ["item-group"] = true }

---Drop-in for `data:extend`, distinct in name so the stamping side effect isn't
---mistaken for a plain `data:extend`. Files every prototype under the dedicated
---`fs-test` subgroup and marks it `hidden = true` (factory_solver can toggle
---hidden prototypes back into view) before registering it.
---@param protos table[]
local function extend_test(protos)
    for _, p in ipairs(protos) do
        if not NO_STAMP[p.type] then
            p.subgroup = "fs-test"
            p.hidden = true
        end
        -- Exclude every fs-test recipe from the quality mod's recycling auto-
        -- generation. Many fs-test recipes use vanilla items as cheap stand-ins
        -- (e.g. `2000 stone -> electronic-circuit`), and the generator
        -- (quality/prototypes/recycling.lua) turns EACH recipe into its product's
        -- `<product>-recycling` by inverting it -- so a stray fs-test producer
        -- clobbers the real recycling (electronic-circuit-recycling -> stone,
        -- copper-cable-recycling -> wood, ...), silently breaking every
        -- quality-recycling scenario in any dev/smoke build that loads this file.
        -- recycling.lua:162 skips recipes with auto_recycle == false, so this one
        -- stamp makes all fs-test recipes inert to recycling generation.
        if p.type == "recipe" then
            p.auto_recycle = false
        end
    end
    data:extend(protos)
end

extend_test({
    -- group "other" is a vanilla item-group (it already backs the heat /
    -- research-progress virtuals in manage/virtual.lua).
    { type = "item-subgroup", name = "fs-test", group = "other", order = "z" },
    -- Power / fuel-math test machines (FES / burner / void / heat) live here so
    -- they can be assigned to fs-test-machine-recipe without ever appearing in a
    -- vanilla recipe's machine list.
    { type = "recipe-category", name = "fs-test-machine" },
    -- Fluid-temperature edge recipes (exact / split) live here, crafted only by
    -- the dedicated fs-test-fluid-crafter below.
    { type = "recipe-category", name = "fs-test-crafting-with-fluid" },
})

-- A plain recipe the §2 / §2b power-test machines can craft, so their fuel /
-- power / pollution math runs through the solver without borrowing a vanilla
-- recipe (which would drag the test machines into that recipe's machine list).
if raw.item and raw.item["iron-plate"] and raw.item["copper-plate"] then
    extend_test({
        with_categories({
            type = "recipe",
            name = "fs-test-machine-recipe",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-machine" }),
    })
end

-- ============================================================================
-- 0. Synthetic dependency materials/items used by the entity groups below.
-- ============================================================================

if raw.fluid and raw.fluid["water"] then
    -- A combustible fluid (fuel_value > 0): the only way to exercise the
    -- burns_fluid=true branches of get_fuel_amount_per_second / get_generator_power
    -- and is_use_any_fluid_fuel. No vanilla fluid carries a fuel_value.
    local fuel_gas = table.deepcopy(raw.fluid["water"])
    fuel_gas.name = "fs-test-fuel-gas"
    fuel_gas.localised_name = "fs-test-fuel-gas"
    fuel_gas.fuel_value = "1MJ"
    fuel_gas.default_temperature = 15
    fuel_gas.max_temperature = 1000
    fuel_gas.emissions_multiplier = 1

    -- A fluid whose default_temperature == max_temperature: drives the boiler
    -- "physically impossible to heat" branch (delta_t <= 0 -> amount = 0
    -- placeholder column) in create_boiler_virtual.
    local uncookable = table.deepcopy(raw.fluid["water"])
    uncookable.name = "fs-test-uncookable"
    uncookable.localised_name = "fs-test-uncookable"
    uncookable.default_temperature = 200
    uncookable.max_temperature = 200

    -- A fluid with a very large max_temperature: its source/sink virtual range
    -- ([default, 1e7]) stringifies to a scientific-notation key
    -- ("fluid/...@[15,1e+07]"), exercising the %g / tonumber round-trip in
    -- create_source_sink_virtuals and the constraint-picker key decoder.
    local hot = table.deepcopy(raw.fluid["water"])
    hot.name = "fs-test-large-temp"
    hot.localised_name = "fs-test-large-temp"
    hot.default_temperature = 15
    hot.max_temperature = 1e7

    -- The residue fluid for the §5c spent_fluid machine below (Factorio 2.1.9's
    -- FluidEnergySource::spent_fluid / ::output_fluid_box). A plain fluid
    -- prototype has no 2.1-only fields, so -- unlike the machine that emits it --
    -- this is defined unconditionally; it is simply never produced on a 2.0
    -- engine (no machine references it there).
    local spent_fluid_residue = table.deepcopy(raw.fluid["water"])
    spent_fluid_residue.name = "fs-test-spent-fluid"
    spent_fluid_residue.localised_name = "fs-test-spent-fluid"

    extend_test({ fuel_gas, uncookable, hot, spent_fluid_residue })
end

-- A launchable item (carries rocket_launch_products): required so the
-- launch_to_space_platforms=false rocket-silo below has at least one
-- has-rocket-launch-products item to build a recipe from. In Space Age the
-- vanilla silo launches to platforms, so no vanilla item needs this field.
if raw.item and raw.item["iron-plate"] then
    local launchable = table.deepcopy(raw.item["iron-plate"])
    launchable.name = "fs-test-launchable"
    launchable.localised_name = "fs-test-launchable"
    launchable.rocket_launch_products = { { type = "item", name = "iron-plate", amount = 1 } }
    extend_test({ launchable })
end

-- ============================================================================
-- 1. Fluid temperature acceptance probes.
--    [[reference_fluid_temperature_acceptance_gating]]: the machine's minimum_ /
--    maximum_input_temperature gate acceptance (on the FluidBox itself before
--    Factorio 2.1.22); energy_source/generator maximum_temperature is only an
--    extraction/output cap. These are placed via the map editor and probed with
--    insert_fluid; the generator needs an electric load (e.g. a lamp) to spin up.
-- ============================================================================

-- A generator that carries an input temperature bound, with its
-- maximum_temperature pushed high so only the input bound is under test.
local function make_fbtest(name, temp_field, temp_value)
    local e = table.deepcopy(raw.generator["steam-engine"])
    e.name = name
    e.localised_name = name
    e.minable = nil
    e.next_upgrade = nil
    e.placeable_by = nil
    e.maximum_temperature = 1000
    e.fluid_box.filter = "steam"
    e.minimum_input_temperature = nil
    e.maximum_input_temperature = nil
    e[temp_field] = temp_value
    return e
end

-- Both-bounded variant: a real acceptance WINDOW [lo,hi] on the working fluid.
local function make_fbtest_window(name, lo, hi)
    local e = make_fbtest(name, "minimum_input_temperature", lo)
    e.maximum_input_temperature = hi
    return e
end

-- A crafting machine whose FluidEnergySource carries an input temperature
-- bound. energy_source.maximum_temperature is pushed high so only the input
-- bound is under test. pipe_connections is emptied because these
-- are probed with insert_fluid, not pipe flow.
local function make_fes_test(name, temp_field, temp_value)
    local e = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    e.name = name
    e.localised_name = name
    e.minable = nil
    e.next_upgrade = nil
    e.placeable_by = nil
    -- Off the vanilla crafting categories (assembling-machine-2's default) so the
    -- probe never appears as an option for real recipes; §8a re-points this at its
    -- own isolated category.
    e.crafting_categories = { "fs-test-machine" }
    e.energy_usage = "100kW"
    e.energy_source = {
        type = "fluid",
        burns_fluid = false,
        scale_fluid_usage = true,
        destroy_non_fuel_fluid = false,
        maximum_temperature = 1000,
        [temp_field] = temp_value,
        effectivity = 1,
        fluid_box = {
            volume = 200,
            production_type = "input",
            pipe_connections = {},
            filter = "steam",
        },
    }
    return e
end

if raw.generator and raw.generator["steam-engine"] then
    extend_test({
        -- Control: minimum_input_temperature is the confirmed acceptance gate.
        make_fbtest("fbtest-min-100", "minimum_input_temperature", 100),
        -- Confirmed: maximum_input_temperature gates the same way.
        make_fbtest("fbtest-max-100", "maximum_input_temperature", 100),
        -- Both bounds at once: an acceptance window [100,300].
        make_fbtest_window("fbtest-window-100-300", 100, 300),
    })
end

if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    extend_test({
        make_fes_test("fes-min-100", "minimum_input_temperature", 100),
        make_fes_test("fes-max-100", "maximum_input_temperature", 100),
    })
    -- Both-bounded FluidEnergySource fuel window.
    local fes_window = make_fes_test("fes-window-100-300", "minimum_input_temperature", 100)
    fes_window.energy_source.maximum_input_temperature = 300
    extend_test({ fes_window })
end

-- ============================================================================
-- 2. FluidEnergySource crafting-machine fuel-mode variants. Each is moved onto
--    the isolated fs-test-machine category and assigned fs-test-machine-recipe,
--    so it can be selected for that recipe to drive the fuel math through the
--    solver without polluting any vanilla recipe's machine list.
-- ============================================================================

if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.fluid and raw.fluid["water"] then
    local function base_fes(name)
        local e = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
        e.name = name
        e.localised_name = name
        e.minable = nil
        e.next_upgrade = nil
        e.placeable_by = nil
        e.crafting_categories = { "fs-test-machine" }
        e.energy_usage = "100kW"
        return e
    end

    -- burns_fluid=true: consumes a combustible fluid by its fuel_value. Drives
    -- the energy.burns_fluid branch of get_fuel_amount_per_second.
    local burns = base_fes("fs-test-fes-burns-fluid")
    burns.energy_source = {
        type = "fluid",
        burns_fluid = true,
        scale_fluid_usage = true,
        destroy_non_fuel_fluid = true,
        effectivity = 1,
        fluid_box = {
            volume = 200,
            production_type = "input",
            pipe_connections = {},
            filter = "fs-test-fuel-gas",
        },
    }

    -- scale_fluid_usage=false: consumption pinned to fluid_usage_per_tick
    -- regardless of energy demand. Drives the early-return in
    -- get_fuel_amount_per_second.
    local noscale = base_fes("fs-test-fes-no-scale")
    noscale.energy_source = {
        type = "fluid",
        burns_fluid = false,
        scale_fluid_usage = false,
        fluid_usage_per_tick = 0.1,
        destroy_non_fuel_fluid = false,
        maximum_temperature = 1000,
        effectivity = 1,
        fluid_box = {
            volume = 200,
            production_type = "input",
            pipe_connections = {},
            filter = "steam",
        },
    }

    -- burns_fluid=false with a LOW energy-conversion cap but no input
    -- temperature bound: acceptance is the fluid's full physical range while the
    -- cap (maximum_temperature) is well below it. Exercises the fuel-temperature
    -- picker's rule that in-range-but-above-cap points are still offered (the
    -- engine accepts the hotter fluid and discards the excess heat).
    local lowcap = base_fes("fs-test-fes-low-cap")
    lowcap.energy_source = {
        type = "fluid",
        burns_fluid = false,
        scale_fluid_usage = true,
        destroy_non_fuel_fluid = false,
        maximum_temperature = 200,
        effectivity = 1,
        fluid_box = {
            volume = 200,
            production_type = "input",
            pipe_connections = {},
            filter = "steam",
        },
    }

    -- Filterless heat-extraction fluid energy source: is_use_any_fluid_fuel is
    -- true, so the line offers every fluid as a fuel candidate.
    local anyfluid = base_fes("fs-test-fes-any-fluid")
    anyfluid.energy_source = {
        type = "fluid",
        burns_fluid = false,
        scale_fluid_usage = true,
        destroy_non_fuel_fluid = false,
        maximum_temperature = 1000,
        effectivity = 1,
        fluid_box = {
            volume = 200,
            production_type = "input",
            pipe_connections = {},
            -- no filter
        },
    }

    extend_test({ burns, noscale, lowcap, anyfluid })
end

-- ============================================================================
-- 2b. Crafting machines on the other energy-source kinds. assembling-machine-2
--     is electric in vanilla; these swap its energy_source to exercise the
--     burner / void / heat branches of get_energy_source_type, is_use_fuel,
--     try_get_fuel_categories, try_get_fixed_fuel and the power/pollution math.
--     Like §2 they sit on the isolated fs-test-machine category and craft
--     fs-test-machine-recipe.
-- ============================================================================

if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    local function base_cm(name)
        local e = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
        e.name = name
        e.localised_name = name
        e.minable = nil
        e.next_upgrade = nil
        e.placeable_by = nil
        e.crafting_categories = { "fs-test-machine" }
        e.energy_usage = "100kW"
        return e
    end

    -- Multi fuel-category burner: try_get_fuel_categories returns two categories,
    -- exercising join_categories ("chemical|nuclear") + the fuel_categories_-
    -- dictionary union, and get_fuels_in_categories merging both fuel sets.
    -- Vanilla burners declare a single fuel category.
    local multi_burner = base_cm("fs-test-cm-multi-fuel")
    multi_burner.energy_source = {
        type = "burner",
        fuel_categories = { "chemical", "nuclear" },
        fuel_inventory_size = 1,
        effectivity = 1,
        emissions_per_minute = { pollution = 4 },
    }

    -- Void energy source: is_use_fuel / is_generator both false and
    -- raw_energy_usage_to_power returns 0, so the power column should read 0.
    -- No vanilla crafting machine is void-powered.
    local void_cm = base_cm("fs-test-cm-void")
    void_cm.energy_source = { type = "void" }

    -- Heat energy source: try_get_fixed_fuel returns <heat>, so the machine
    -- consumes the <heat> virtual material as fuel. Vanilla heat consumers are
    -- only the heat-exchanger (a boiler); a heat-powered crafting machine is
    -- otherwise untested. Heat-source shape mirrors heat-exchanger's.
    local heat_cm = base_cm("fs-test-cm-heat")
    heat_cm.energy_source = {
        type = "heat",
        max_temperature = 1000,
        specific_heat = "1MJ",
        max_transfer = "2GW",
        min_working_temperature = 500,
        minimum_glow_temperature = 350,
        connections = {
            { position = { 0, 0.5 }, direction = defines.direction.south },
        },
    }

    extend_test({ multi_burner, void_cm, heat_cm })
end

-- ============================================================================
-- 3. Generator fuel-mode variants (steam-engine is burns_fluid=false, filtered).
-- ============================================================================

if raw.generator and raw.generator["steam-engine"] then
    local function base_gen(name)
        local e = table.deepcopy(raw.generator["steam-engine"])
        e.name = name
        e.localised_name = name
        e.minable = nil
        e.next_upgrade = nil
        e.placeable_by = nil
        return e
    end

    -- Filterless heat-extraction generator: is_use_any_fluid_fuel true via the
    -- generator branch (input fluidbox filter == nil). The engine requires a
    -- generator to either filter its fluid_box or define max_power_output;
    -- dropping the filter forces the latter (steam-engine's rated 900kW).
    local genany = base_gen("fs-test-generator-any-fluid")
    genany.fluid_box.filter = nil
    genany.minimum_input_temperature = nil
    genany.maximum_input_temperature = nil
    genany.max_power_output = "900kW"

    -- burns_fluid=true generator: burns a combustible fluid by fuel_value
    -- (get_generator_power's burns_fluid branch).
    local genburn = base_gen("fs-test-generator-burns-fluid")
    genburn.burns_fluid = true
    genburn.fluid_box.filter = "fs-test-fuel-gas"
    genburn.minimum_input_temperature = nil
    genburn.maximum_input_temperature = nil

    extend_test({ genany, genburn })
end

-- ============================================================================
-- 4. burner-generator. No vanilla entity uses this type, so create_burner_-
--    generator_virtual is otherwise untested. Built from a steam-engine copy:
--    steam-engine already has the electric secondary-output energy_source a
--    burner-generator needs; we add the `burner` fuel input + max_power_output
--    and strip the generator-only fields (field shape confirmed against
--    KS_Power's burner-generator).
-- ============================================================================

if raw.generator and raw.generator["steam-engine"] then
    local src = table.deepcopy(raw.generator["steam-engine"])
    ---@type table
    local bg = {
        type = "burner-generator",
        name = "fs-test-burner-generator",
        localised_name = "fs-test-burner-generator",
        icon = src.icon,
        icon_size = src.icon_size,
        flags = src.flags,
        max_health = src.max_health,
        collision_box = src.collision_box,
        selection_box = src.selection_box,
        max_power_output = "900kW",
        energy_source = {
            type = "electric",
            usage_priority = "secondary-output",
        },
        burner = {
            type = "burner",
            fuel_categories = { "chemical" },
            fuel_inventory_size = 1,
            effectivity = 1,
        },
        -- A single Animation is accepted where Animation4Way is expected; reuse
        -- the steam-engine's horizontal animation so the entity renders.
        animation = src.horizontal_animation,
    }
    extend_test({ bg })
end

-- ============================================================================
-- 5. Boiler variants. Vanilla boiler/heat-exchanger are output-to-separate-pipe
--    with an input filter; the universal heater covers heat-fluid-inside with no
--    filter. These cover the remaining branches of create_boiler_virtual.
-- ============================================================================

if raw.boiler and raw.boiler["boiler"] then
    -- heat-fluid-inside WITH no input filter: enumerates one virtual recipe per
    -- fluid, heating each to its own max_temperature. (Carried over from the
    -- original inline fs-test-universal-heater.)
    if mods["base"] then
        local universal_heater = table.deepcopy(raw.boiler["boiler"])
        universal_heater.name = "fs-test-universal-heater"
        universal_heater.localised_name = "fs-test-universal-heater"
        universal_heater.minable = nil
        universal_heater.mode = "heat-fluid-inside"
        universal_heater.fluid_box.filter = nil
        universal_heater.output_fluid_box.filter = nil
        extend_test({ universal_heater })
    end

    -- heat-fluid-inside WITH an input filter: the filtered counterpart of the
    -- universal heater (single fluid, heated to its own max_temperature).
    local heat_inside = table.deepcopy(raw.boiler["boiler"])
    heat_inside.name = "fs-test-boiler-heat-inside-filtered"
    heat_inside.localised_name = "fs-test-boiler-heat-inside-filtered"
    heat_inside.minable = nil
    heat_inside.next_upgrade = nil
    heat_inside.placeable_by = nil
    heat_inside.mode = "heat-fluid-inside"
    heat_inside.fluid_box.filter = "water"
    extend_test({ heat_inside })

    -- output-to-separate-pipe with NO output filter: create_boiler_virtual's
    -- `output_fluid = output_filter or input_fluid` falls to the input fluid, so
    -- the filtered input (water) is heated to target_temperature and emitted as
    -- itself (water@100). Vanilla boilers always set an output filter (steam).
    local no_output_filter = table.deepcopy(raw.boiler["boiler"])
    no_output_filter.name = "fs-test-boiler-no-output-filter"
    no_output_filter.localised_name = "fs-test-boiler-no-output-filter"
    no_output_filter.minable = nil
    no_output_filter.next_upgrade = nil
    no_output_filter.placeable_by = nil
    no_output_filter.fluid_box.filter = "water"
    no_output_filter.output_fluid_box.filter = nil
    -- The engine rejects a target outside the output fluid's temperature limits.
    no_output_filter.target_temperature = 100
    extend_test({ no_output_filter })

    -- "Physically impossible to heat": a heat-fluid-inside boiler on a fluid
    -- whose default_temperature == max_temperature, so delta_t == 0 and the
    -- builder emits the all-zero placeholder column.
    if raw.fluid and raw.fluid["fs-test-uncookable"] then
        local uncookable_boiler = table.deepcopy(raw.boiler["boiler"])
        uncookable_boiler.name = "fs-test-boiler-uncookable"
        uncookable_boiler.localised_name = "fs-test-boiler-uncookable"
        uncookable_boiler.minable = nil
        uncookable_boiler.next_upgrade = nil
        uncookable_boiler.placeable_by = nil
        uncookable_boiler.mode = "heat-fluid-inside"
        uncookable_boiler.fluid_box.filter = "fs-test-uncookable"
        uncookable_boiler.output_fluid_box.filter = "fs-test-uncookable"
        extend_test({ uncookable_boiler })
    end
end

-- ============================================================================
-- 5b. Offshore-pump with a fluid_box filter. The engine locks a pump's output
--     to its fluid_box filter when one is set, otherwise to the tile's fluid
--     (the vanilla offshore-pump is UNFILTERED, so it pumps whatever the tile
--     holds). These fixtures exercise all of it: get_offshore_pumps_for_fluid's
--     `filter.name == fluid_name` match branch, the exclusion of unfiltered
--     pumps from fluids no tile carries, and the `<pump-fluid>` virtual recipe
--     that a filter-pinned, tile-less fluid needs.
--     Note: get_fluidbox_filter_prototype reads fluidbox_prototypes[1].filter;
--     an offshore-pump has no fluid_energy_source, so its output box is index 1.
-- ============================================================================

if raw["offshore-pump"] and raw["offshore-pump"]["offshore-pump"] then
    -- Filtered to water: should appear for water-fluid tiles, and be excluded
    -- from any other fluid tile (lava, ammoniacal-ocean, ...).
    local pump_water = table.deepcopy(raw["offshore-pump"]["offshore-pump"])
    pump_water.name = "fs-test-offshore-pump-water"
    pump_water.localised_name = "fs-test-offshore-pump-water"
    pump_water.minable = nil
    pump_water.next_upgrade = nil
    pump_water.placeable_by = nil
    pump_water.fluid_box.filter = "water"
    extend_test({ pump_water })

    -- Positive control: filtered to a REAL fluid that NO tile produces
    -- (lubricant is normally crafted from heavy-oil). The engine still locks
    -- this pump's output to lubricant regardless of the tile it sits on, so it
    -- must surface via a fluid-keyed `<pump-fluid>lubricant` virtual recipe with
    -- only this pump as a candidate -- and the unfiltered vanilla offshore-pump
    -- must NOT be offered for lubricant (it can only pump tile-borne fluids).
    if raw.fluid and raw.fluid["lubricant"] then
        local pump_lubricant = table.deepcopy(raw["offshore-pump"]["offshore-pump"])
        pump_lubricant.name = "fs-test-offshore-pump-lubricant"
        pump_lubricant.localised_name = "fs-test-offshore-pump-lubricant"
        pump_lubricant.minable = nil
        pump_lubricant.next_upgrade = nil
        pump_lubricant.placeable_by = nil
        pump_lubricant.fluid_box.filter = "lubricant"
        extend_test({ pump_lubricant })
    end
end

-- ============================================================================
-- 5c. Fluid-fuel spent_fluid residue (Factorio 2.1.9). A FluidEnergySource
--     crafting machine that burns a fluid fuel and emits a byproduct fluid
--     through a dedicated output_fluid_box. FluidEnergySource::output_fluid_box
--     and ::spent_fluid are new in 2.1.9 (unknown-field data-stage validation
--     makes setting them on a 2.0 engine unsafe), so this whole section is
--     gated on SUPPORTS_CATEGORIES_ARRAY, the same 2.1-detection flag used for
--     recipe categories -- it produces NOTHING on a 2.0 engine, and the
--     manage/smoke_rcon.lua fixture that uses it SKIPs itself accordingly.
--     spent_fluid is set at the MACHINE level (overriding the fluid-level
--     FluidPrototype::spent_fluid default, which this file leaves unset),
--     exercising the override branch of accessor/energy.lua's
--     try_get_spent_fluid. Sits on the isolated fs-test-machine category and
--     crafts fs-test-machine-recipe, like the §2 FluidEnergySource variants.
-- ============================================================================

if SUPPORTS_CATEGORIES_ARRAY
    and raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.fluid and raw.fluid["fs-test-fuel-gas"] and raw.fluid["fs-test-spent-fluid"] then
    local spent_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    spent_machine.name = "fs-test-fes-spent-fluid"
    spent_machine.localised_name = "fs-test-fes-spent-fluid"
    spent_machine.minable = nil
    spent_machine.next_upgrade = nil
    spent_machine.placeable_by = nil
    spent_machine.crafting_categories = { "fs-test-machine" }
    spent_machine.energy_usage = "100kW"
    spent_machine.energy_source = {
        type = "fluid",
        burns_fluid = true,
        scale_fluid_usage = true,
        destroy_non_fuel_fluid = true,
        effectivity = 1,
        fluid_box = {
            volume = 200,
            production_type = "input",
            pipe_connections = {},
            filter = "fs-test-fuel-gas",
        },
        output_fluid_box = {
            volume = 200,
            production_type = "output",
            pipe_connections = {},
        },
        spent_fluid = { name = "fs-test-spent-fluid", amount = 1, temperature = 90 },
    }
    extend_test({ spent_machine })
end

-- ============================================================================
-- 6. rocket-silo variants. Vanilla SA silo has NO fixed_recipe (uses
--    crafting_categories) and launch_to_space_platforms=true. These cover the
--    opposite branch of each fork in create_rocket_silo_virtual.
-- ============================================================================

if raw["rocket-silo"] and raw["rocket-silo"]["rocket-silo"] then
    -- fixed_recipe set: the silo resolves its rocket-part recipe from
    -- fixed_recipe instead of scanning crafting_categories.
    local fixed_silo = table.deepcopy(raw["rocket-silo"]["rocket-silo"])
    fixed_silo.name = "fs-test-rocket-silo-fixed"
    fixed_silo.localised_name = "fs-test-rocket-silo-fixed"
    fixed_silo.minable = nil
    fixed_silo.next_upgrade = nil
    fixed_silo.placeable_by = nil
    fixed_silo.fixed_recipe = "rocket-part"
    extend_test({ fixed_silo })

    -- launch_to_space_platforms=false: drives the rocket_launch_products branch
    -- (base-game "launch item -> rocket_launch_products" behaviour). Needs at
    -- least one has-rocket-launch-products item, supplied by fs-test-launchable.
    local lp_silo = table.deepcopy(raw["rocket-silo"]["rocket-silo"])
    lp_silo.name = "fs-test-rocket-silo-launch-products"
    lp_silo.localised_name = "fs-test-rocket-silo-launch-products"
    lp_silo.minable = nil
    lp_silo.next_upgrade = nil
    lp_silo.placeable_by = nil
    lp_silo.launch_to_space_platforms = false
    extend_test({ lp_silo })
end

-- ============================================================================
-- 7. Plant with multiple seeds. Vanilla plants are 1 plant : 1 seed; modded
--    plants may have several, which create_plant_virtual emits one recipe per.
-- ============================================================================

if raw.plant and raw.plant["yumako-tree"] and raw.item and raw.item["yumako-seed"] then
    local plant = table.deepcopy(raw.plant["yumako-tree"])
    plant.name = "fs-test-plant"
    plant.localised_name = "fs-test-plant"
    -- Keep `minable`: create_plant_virtual reads mineable_properties.products as
    -- the harvest output, so nil-ing it would emit a productless recipe.
    plant.next_upgrade = nil
    plant.placeable_by = nil
    -- Drop autoplace so the synthetic plant doesn't spawn on Gleba and carries
    -- no planet gate (always pickable for the test).
    plant.autoplace = nil

    local seed_a = table.deepcopy(raw.item["yumako-seed"])
    seed_a.name = "fs-test-seed-a"
    seed_a.localised_name = "fs-test-seed-a"
    seed_a.plant_result = "fs-test-plant"

    local seed_b = table.deepcopy(raw.item["yumako-seed"])
    seed_b.name = "fs-test-seed-b"
    seed_b.localised_name = "fs-test-seed-b"
    seed_b.plant_result = "fs-test-plant"

    extend_test({ plant, seed_a, seed_b })
end

-- ============================================================================
-- 7b. Agricultural tower module-effect probe (Factorio 2.1.7 added
--     AgriculturalTowerPrototype::module_slots / allowed_effects /
--     effect_receiver -- a Modding-API addition vanilla's own tower doesn't
--     use, module_inventory_size stays 0. factory_solver never reads modules
--     off a tower regardless, since create_plant_virtual's fixed_crafting_
--     machine is always the PLANT, never the tower, and AgriculturalTower-
--     Prototype has no crafting_categories field at all -- confirmed no code
--     path exists for tower modules to reach the LP). This fixture is for
--     manually exercising the ENGINE's own module-effect handling on a
--     modded tower, independent of factory_solver: a fast-growing plant
--     (growth_ticks=10, ~1/6s at normal game speed) plus a baseline tower and
--     5 single-dimension-maxed variants (extreme effect_receiver.base_effect
--     per kind, so each effect's real behavior -- yield count, item quality,
--     energy drawn, pollution, timing -- can be isolated without needing a
--     specific real module's mixed side effects). Load a real save (not the
--     empty smoke scenario), place these near each other, plant a
--     fs-test-fast-seed, and watch: no headless or RCON coverage exists for
--     this (needs the graphical client / accelerated game speed to observe
--     crane behavior and harvested item quality directly).
-- ============================================================================

if raw.plant and raw.plant["yumako-tree"] and raw.item and raw.item["yumako-seed"]
    and raw["agricultural-tower"] and raw["agricultural-tower"]["agricultural-tower"] then
    local fast_plant = table.deepcopy(raw.plant["yumako-tree"])
    fast_plant.name = "fs-test-fast-plant"
    fast_plant.localised_name = "fs-test-fast-plant"
    fast_plant.next_upgrade = nil
    fast_plant.placeable_by = nil
    fast_plant.autoplace = nil
    fast_plant.growth_ticks = 10

    local fast_seed = table.deepcopy(raw.item["yumako-seed"])
    fast_seed.name = "fs-test-fast-seed"
    fast_seed.localised_name = "fs-test-fast-seed"
    fast_seed.plant_result = "fs-test-fast-plant"

    extend_test({ fast_plant, fast_seed })

    local function effect_tower(name, base_effect)
        local tower = table.deepcopy(raw["agricultural-tower"]["agricultural-tower"])
        tower.name = name
        tower.localised_name = name
        tower.minable = nil
        tower.next_upgrade = nil
        tower.placeable_by = nil
        tower.module_slots = 2
        tower.allowed_effects = { "speed", "productivity", "quality", "consumption", "pollution" }
        if base_effect then
            tower.effect_receiver = table.deepcopy(tower.effect_receiver) or {}
            tower.effect_receiver.base_effect = base_effect
        end
        return tower
    end

    extend_test({
        effect_tower("fs-test-agri-baseline", nil),
        effect_tower("fs-test-agri-speed", { speed = 10 }),
        effect_tower("fs-test-agri-productivity", { productivity = 10 }),
        effect_tower("fs-test-agri-quality", { quality = 10 }),
        effect_tower("fs-test-agri-consumption", { consumption = -0.8 }),
        effect_tower("fs-test-agri-pollution", { pollution = 10 }),
    })
end

-- ============================================================================
-- 7c. Beacon with many module slots. Vanilla beacon carries module_slots = 2,
--     so the machine-setup dialog's per-beacon module row never wraps in a
--     stock install; large-slot beacons only appear in some third-party mods.
--     This fixture lets the wrapping behaviour of ui/machine_setup.lua's beacon
--     modules table (now a filter_slot_table with column_count = 6) be observed
--     directly by picking this beacon in the Add beacon slot. No LP / GUI code
--     path is otherwise exercised -- purely visual test data. Guarded so a
--     beacon-less install skips it. module_slots = 24 yields four rows of six
--     to make wrapping unambiguously visible.
-- ============================================================================

if raw.beacon and raw.beacon["beacon"] then
    local big_beacon = table.deepcopy(raw.beacon["beacon"])
    big_beacon.name = "fs-test-beacon-many-slots"
    big_beacon.localised_name = "fs-test-beacon-many-slots"
    big_beacon.minable = nil
    big_beacon.next_upgrade = nil
    big_beacon.placeable_by = nil
    big_beacon.module_slots = 24
    extend_test({ big_beacon })
end

-- ============================================================================
-- 8. Recipe / category / temperature edge recipes.
-- ============================================================================

-- 8a. Single-machine isolated category + a fluid-fuel machine that only accepts
--     steam at >=100C: a one-to-one check of the recipe-picker fuel-temperature
--     filter (503efbb). steam@15 must NOT offer this recipe; steam@>=100 must.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    local ffm = make_fes_test("fs-test-fuel-filter-machine", "minimum_input_temperature", 100)
    ffm.crafting_categories = { "fs-test-fuel-filter" }
    extend_test({
        { type = "recipe-category", name = "fs-test-fuel-filter" },
        ffm,
        with_categories({
            type = "recipe",
            name = "fs-test-fuel-filter-recipe",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "efficiency-module", amount = 1 } },
            results = { { type = "item", name = "speed-module", amount = 1 } },
        }, { "fs-test-fuel-filter" }),
    })
end

-- 8b. Orphan category: a recipe whose category has no machine at all, so
--     get_machines_in_category / get_machines_for_recipe returns empty. Exercises
--     the empty-machine-list path in the picker and machine resolution.
extend_test({
    { type = "recipe-category", name = "fs-test-orphan-cat" },
    with_categories({
        type = "recipe",
        name = "fs-test-orphan-recipe",
        enabled = true,
        energy_required = 1,
        ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
        results = { { type = "item", name = "copper-plate", amount = 1 } },
    }, { "fs-test-orphan-cat" }),
})

-- A dedicated fluid-handling crafter for the §8c / §8d temperature recipes, so
-- those recipes resolve to a test machine on the isolated fs-test-crafting-with-
-- fluid category instead of every vanilla crafting-with-fluid machine. Copied
-- from assembling-machine-2 (which carries the input/output fluid boxes the
-- recipes need); only its crafting category is swapped.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    local fluid_crafter = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    fluid_crafter.name = "fs-test-fluid-crafter"
    fluid_crafter.localised_name = "fs-test-fluid-crafter"
    fluid_crafter.minable = nil
    fluid_crafter.next_upgrade = nil
    fluid_crafter.placeable_by = nil
    fluid_crafter.crafting_categories = { "fs-test-crafting-with-fluid" }
    extend_test({ fluid_crafter })
end

-- 8c. Exact-temperature fluid ingredient (single `temperature`, not min/max):
--     exercises the degenerate [T,T] branch in raw_ingredient_to_amount and the
--     picker's exact-temperature slot handling.
if raw.fluid and raw.fluid["steam"] then
    extend_test({
        with_categories({
            type = "recipe",
            name = "fs-test-exact-temp-recipe",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "fluid", name = "steam", amount = 10, temperature = 500 },
            },
            results = { { type = "item", name = "iron-plate", amount = 1 } },
        }, { "fs-test-crafting-with-fluid" }),
    })
end

-- 8d. Split producer: one recipe emitting the SAME fluid at two distinct
--     temperatures, so add_fluid_temperature_virtuals registers two ranges and
--     the picker's "keep if ANY matching slot connects" branch is exercised.
if raw.fluid and raw.fluid["steam"] then
    extend_test({
        with_categories({
            type = "recipe",
            name = "fs-test-split-temp-recipe",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
            results = {
                { type = "fluid", name = "steam", amount = 5, temperature = 165 },
                { type = "fluid", name = "steam", amount = 5, temperature = 500 },
            },
            -- Two products -> no single auto-derivable icon; pin main_product so
            -- the recipe icon resolves to the steam fluid icon.
            main_product = "steam",
        }, { "fs-test-crafting-with-fluid" }),
    })
end

-- 8e. A REGULAR crafting machine carrying `fixed_recipe`. factory_solver honours
--     the engine-side recipe lock for every crafting machine, not just the
--     rocket-silo: acc.machine_allows_recipe filters get_machines_for_recipe so a
--     machine is offered only for recipes its lock permits.
--     This isolated category holds two recipes (A and B) but only one machine,
--     which is fixed to recipe A. Expected: the machine is offered for recipe A
--     ONLY; recipe B has no eligible machine (the sole candidate is locked to A,
--     so B is uncraftable in-game and resolves to an unknown / broken row). The
--     category also has no general (lock-free) machine, so it never appears as a
--     category-wide machine preset. Asserted by smoke check_fixed_recipe_machine.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    local fixed_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    fixed_machine.name = "fs-test-fixed-recipe-machine"
    fixed_machine.localised_name = "fs-test-fixed-recipe-machine"
    fixed_machine.minable = nil
    fixed_machine.next_upgrade = nil
    fixed_machine.placeable_by = nil
    fixed_machine.crafting_categories = { "fs-test-fixed-cat" }
    fixed_machine.fixed_recipe = "fs-test-fixed-recipe-a"
    extend_test({
        { type = "recipe-category", name = "fs-test-fixed-cat" },
        fixed_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-fixed-recipe-a",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-fixed-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-fixed-recipe-b",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-plate", amount = 1 } },
            results = { { type = "item", name = "iron-plate", amount = 1 } },
        }, { "fs-test-fixed-cat" }),
    })
end

-- 8e2. Bootstrap-trapped, export-feasible cycle whose real chain is COSTLIER than
--      the shortage penalty -- the AVOIDABLE-cheat shape the two-pass diagnose-
--      then-reclassify pass (manage/pre_solve.lua) is built to fix. Two recipes
--      form a copper-plate <-> iron-gear-wheel cycle, with the entry recipe gated
--      behind a large priced raw (iron-plate, no producer -> a 1/unit
--      |initial_source| import):
--        a:  1 copper-plate + 2000 iron-plate -> 1 iron-gear-wheel  (costly entry)
--        b:  1 iron-gear-wheel                -> 2 copper-plate      (net surplus)
--      Neither cycle material can be produced from zero, so a demand for
--      copper-plate is met in pass 1 by fabricating it via |shortage_source|: the
--      2000-iron real chain costs ~2000/copper, ABOVE the 2^10 shortage penalty,
--      so the cost tiers genuinely prefer the cheat. The cycle is self-sustaining
--      and mass-gaining, so (1) the upfront net-flow / catalyst-loop heuristics
--      skip it -- they only seed non-self-sustaining net-zero loops -- and (2)
--      copper-plate is export-feasible (SCC {copper-plate, iron-gear-wheel}, x=(1,1)
--      gives net +1 copper, gear balanced). diagnose_avoidable_cheats therefore
--      tags it AVOIDABLE and re-seeds it as an import, and pass 2 converges at zero
--      cheat. (A cheap feedstock would make the chain undercut the penalty and the
--      LP would just run it -- no cheat; the costly raw is what forces the cheat,
--      exactly limestone's shape.) Mirrors tests/cases/lp_two_pass_reclassify.lua's
--      avoidable case. Asserted by smoke check_catalyst_reclassify (fixture
--      catalyst_reclassify). A dedicated category on a non-fixed assembling-machine-2
--      copy keeps both recipes off every vanilla machine list and crafts fuel-free.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["iron-plate"] and raw.item["copper-plate"]
    and raw.item["iron-gear-wheel"] then
    local catalyst_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    catalyst_machine.name = "fs-test-catalyst-machine"
    catalyst_machine.localised_name = "fs-test-catalyst-machine"
    catalyst_machine.minable = nil
    catalyst_machine.next_upgrade = nil
    catalyst_machine.placeable_by = nil
    catalyst_machine.crafting_categories = { "fs-test-catalyst-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-catalyst-cat" },
        catalyst_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-catalyst-a",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "copper-plate", amount = 1 },
                { type = "item", name = "iron-plate", amount = 2000 },
            },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-catalyst-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-catalyst-b",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 2 } },
        }, { "fs-test-catalyst-cat" }),
        -- Conversion off the catalyst loop to a terminal product, so the smoke
        -- catalyst_reclassify fixture can target a non-cycle output: the cheat
        -- then lands on a cycle intermediate (iron-gear-wheel) rather than on the
        -- constrained material itself. (A constrained produced+consumed material
        -- no longer gets a free |final_sink|, so constraining a cycle material
        -- directly stopped producing the cheat the fixture pins -- it just ran the
        -- loop and dumped instead. See tests/cases/lp_two_pass_reclassify.lua for
        -- the same shape.) copper-cable is a vanilla item but extend_test stamps
        -- auto_recycle=false, so it does not clobber its quality-recycling recipe.
        with_categories({
            type = "recipe",
            name = "fs-test-catalyst-c",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-plate", amount = 1 } },
            results = { { type = "item", name = "copper-cable", amount = 1 } },
        }, { "fs-test-catalyst-cat" }),
    })
end

-- 8e3. Target-collapse loop -- the tier-1 all-zero collapse the target rescue
--      (manage/pre_solve.lua M.target_rescue_step) exists to fix. A single
--      weighted LP trades the target against violations at target_cost /
--      elastic_cost = 2^10, so a target whose chain unavoidably forces more
--      than 1024 violation units per target unit is rationally abandoned
--      (every recipe parked, the target elastic paid in full). Shape:
--        boot:  (nothing)         -> 1 copper-plate      (bootstrap source)
--        a:     1 copper-plate    -> 1 iron-gear-wheel + 3000 stone
--        b:     1 stone           -> 1 copper-plate
--      stone is produced AND consumed (b is its consumer), so its overflow
--      drains through the penalised |surplus_sink|, not a free terminal sink;
--      meeting 1 gear/s forces ~3000 units/s of surplus (stone, or copper via
--      b -- whichever side dumps) ~ 2.9x target_cost, so the baseline collapses
--      to all-zero and the rescue must stage-1 + budget-lock it back. Mirrors
--      tests/cases/lp_target_rescue.lua; asserted by smoke check_target_rescue
--      (fixture target_rescue).
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["copper-plate"] and raw.item["stone"]
    and raw.item["iron-gear-wheel"] then
    local collapse_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    collapse_machine.name = "fs-test-collapse-machine"
    collapse_machine.localised_name = "fs-test-collapse-machine"
    collapse_machine.minable = nil
    collapse_machine.next_upgrade = nil
    collapse_machine.placeable_by = nil
    collapse_machine.crafting_categories = { "fs-test-collapse-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-collapse-cat" },
        collapse_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-collapse-boot",
            enabled = true,
            energy_required = 1,
            ingredients = {},
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-collapse-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-collapse-a",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-plate", amount = 1 } },
            results = {
                { type = "item", name = "iron-gear-wheel", amount = 1 },
                { type = "item", name = "stone", amount = 3000 },
            },
            main_product = "iron-gear-wheel",
        }, { "fs-test-collapse-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-collapse-b",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "stone", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-collapse-cat" }),
    })
end

-- 8e3b. Paper target -- the essential norm's two honest readings of a target
--      that is cheapest to "meet" by bringing the material in and letting it
--      out again (manage/pre_solve.lua M.essential_plan_step). Shape:
--        1:  3 iron-stick                         -> 1 iron-gear-wheel  (the target)
--        2:  10 iron-gear-wheel + 100 copper-cable -> 1 iron-stick + 10 stone-brick
--        3:  1 copper-cable                       -> 1 copper-plate
--        4:  2 copper-plate                       -> 1 copper-cable
--      (whole amounts on purpose: how a product's chance is spelled differs
--      between Factorio 2.0 and 2.1.)
--      Two lossy loops, { iron-stick, iron-gear-wheel } and { copper-cable,
--      copper-plate }, and nothing makes any of the four from a raw input: all
--      are loop-makeup positions. For one gear a second the |limit| row is met
--      cheapest by one gear in, one gear out, nothing running. "make" brings in
--      3 sticks and lets the gear out; "use" brings in the gear and the 10
--      cables that using it up takes, so "make" is the better plan and is
--      solved once more to stand -- the longest cycle the norm has. Mirrors
--      paper_lines(10) in tests/cases/lp_essential_state_machine.lua; held at
--      each stage across a save by the smoke's save / load cases
--      (manage/smoke_rcon.lua M.saveload_arm).
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["iron-stick"] and raw.item["iron-gear-wheel"]
    and raw.item["copper-cable"] and raw.item["copper-plate"] and raw.item["stone-brick"] then
    local paper_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    paper_machine.name = "fs-test-paper-machine"
    paper_machine.localised_name = "fs-test-paper-machine"
    paper_machine.minable = nil
    paper_machine.next_upgrade = nil
    paper_machine.placeable_by = nil
    paper_machine.crafting_categories = { "fs-test-paper-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-paper-cat" },
        paper_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-paper-1",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-stick", amount = 3 } },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-paper-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-paper-2",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "iron-gear-wheel", amount = 10 },
                { type = "item", name = "copper-cable", amount = 100 },
            },
            results = {
                { type = "item", name = "iron-stick", amount = 1 },
                { type = "item", name = "stone-brick", amount = 10 },
            },
            main_product = "stone-brick",
        }, { "fs-test-paper-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-paper-3",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-cable", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-paper-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-paper-4",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-plate", amount = 2 } },
            results = { { type = "item", name = "copper-cable", amount = 1 } },
        }, { "fs-test-paper-cat" }),
    })
end

-- 8e3c. By-product that costs a thousand machines to use up -- what the "allowed
--      surplus" marker (Solution.surplus_allowed) is for. Shape:
--        make:  1 iron-plate   -> 1 iron-gear-wheel + 1 copper-plate   (1 s)
--        use:   1 copper-plate -> 1 iron-gear-wheel                    (1000 s)
--      Unmarked, the plan for 1 gear/s runs hundreds of machines of `use` rather
--      than leave copper-plate over; marked, `make` runs alone and the copper is
--      left over. Mirrors tests/cases/lp_surplus_allowed.lua; asserted by smoke
--      check_surplus_allowed (fixture surplus_allowed) and driven through the GUI
--      by tests/gui/surplus_allowed.lua.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["iron-plate"] and raw.item["copper-plate"]
    and raw.item["iron-gear-wheel"] then
    local surplus_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    surplus_machine.name = "fs-test-surplus-machine"
    surplus_machine.localised_name = "fs-test-surplus-machine"
    surplus_machine.minable = nil
    surplus_machine.next_upgrade = nil
    surplus_machine.placeable_by = nil
    surplus_machine.crafting_categories = { "fs-test-surplus-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-surplus-cat" },
        surplus_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-surplus-make",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
            results = {
                { type = "item", name = "iron-gear-wheel", amount = 1 },
                { type = "item", name = "copper-plate", amount = 1 },
            },
            main_product = "iron-gear-wheel",
        }, { "fs-test-surplus-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-surplus-use",
            enabled = true,
            energy_required = 1000,
            ingredients = { { type = "item", name = "copper-plate", amount = 1 } },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-surplus-cat" }),
    })
end

-- 8e3c2. A line that waits for an input the line set makes too little of -- what
--      the "allowed purchases" marker (Solution.purchase_allowed) is for. Shape
--      (1 s each):
--        1:  1 iron-ore                     -> 1 iron-plate   (the target: use the ore)
--        2:  1 iron-plate + 2 copper-plate  -> 1 iron-gear-wheel
--        3:  1 iron-gear-wheel              -> 1 steel-plate + 1 copper-plate
--      Recipe 3 gives half the copper back, so 2 and 3 cannot run without copper
--      from outside. Unmarked, the essential norm leaves the iron-plate over
--      rather than bring that in; with copper-plate marked all three run. Mirrors
--      solvent_lines() in tests/cases/lp_purchase_allowed.lua; asserted by smoke
--      check_purchase_allowed (fixture purchase_allowed) and driven through the
--      GUI by tests/gui/purchase_allowed.lua.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["iron-ore"] and raw.item["iron-plate"] and raw.item["copper-plate"]
    and raw.item["iron-gear-wheel"] and raw.item["steel-plate"] then
    local purchase_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    purchase_machine.name = "fs-test-purchase-machine"
    purchase_machine.localised_name = "fs-test-purchase-machine"
    purchase_machine.minable = nil
    purchase_machine.next_upgrade = nil
    purchase_machine.placeable_by = nil
    purchase_machine.crafting_categories = { "fs-test-purchase-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-purchase-cat" },
        purchase_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-purchase-1",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-ore", amount = 1 } },
            results = { { type = "item", name = "iron-plate", amount = 1 } },
        }, { "fs-test-purchase-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-purchase-2",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "iron-plate", amount = 1 },
                { type = "item", name = "copper-plate", amount = 2 },
            },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-purchase-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-purchase-3",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
            results = {
                { type = "item", name = "steel-plate", amount = 1 },
                { type = "item", name = "copper-plate", amount = 1 },
            },
            main_product = "steel-plate",
        }, { "fs-test-purchase-cat" }),
    })
end

-- 8e3d. Flat-price second opinion -- a by-product the essential norm works
--      into four times as much surplus at an unavoidable position
--      (manage/pre_solve.lua M.essential_plan_step, EssentialState.flat). Shape:
--        1:  1 iron-ore      -> 1 iron-gear-wheel + 1 iron-stick   (1 s; the target)
--        2:  1 iron-stick    -> 4 copper-cable                     (100 s)
--        3:  1 copper-cable  -> 1 copper-plate
--        4:  10 copper-plate -> 11 copper-cable
--      (whole amounts on purpose, as in the paper fixture.)
--      Copper cable only ever turns into more copper cable, so its dump is
--      unavoidable and cheap, and a dump of iron-stick is waste. At the norm's
--      prices the stick is worked off (over a hundred machines of recipe 2,
--      four cables let out per stick); at one flat dump price it is let out
--      where it is, on one machine. That plan is smaller and leaves less over,
--      so it stands -- after one more solve than any other fixture has.
--      Mirrors rework_lines(4, 100) in tests/cases/lp_essential_state_machine.lua;
--      held in that solve across a save by the smoke's save / load cases
--      (manage/smoke_rcon.lua M.saveload_arm).
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["iron-ore"] and raw.item["iron-gear-wheel"] and raw.item["iron-stick"]
    and raw.item["copper-cable"] and raw.item["copper-plate"] then
    local flat_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    flat_machine.name = "fs-test-flat-machine"
    flat_machine.localised_name = "fs-test-flat-machine"
    flat_machine.minable = nil
    flat_machine.next_upgrade = nil
    flat_machine.placeable_by = nil
    flat_machine.crafting_categories = { "fs-test-flat-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-flat-cat" },
        flat_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-flat-1",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-ore", amount = 1 } },
            results = {
                { type = "item", name = "iron-gear-wheel", amount = 1 },
                { type = "item", name = "iron-stick", amount = 1 },
            },
            main_product = "iron-gear-wheel",
        }, { "fs-test-flat-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-flat-2",
            enabled = true,
            energy_required = 100,
            ingredients = { { type = "item", name = "iron-stick", amount = 1 } },
            results = { { type = "item", name = "copper-cable", amount = 4 } },
        }, { "fs-test-flat-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-flat-3",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-cable", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-flat-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-flat-4",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "copper-plate", amount = 10 } },
            results = { { type = "item", name = "copper-cable", amount = 11 } },
        }, { "fs-test-flat-cat" }),
    })
end

-- 8e3e. Idle chain behind a leftover -- what the "why does this line run no
--      machines" tooltip probes (solver/idle_lines.lua M.compare, manage/pre_solve.lua
--      M.request_idle_probes). Shape:
--        crush:    1 iron-ore                        -> 1 iron-plate     (the target: use the ore up)
--        react:    1 iron-plate + 4 copper-plate     -> 10 iron-gear-wheel
--        recover:  10 iron-gear-wheel                -> 1 copper-plate + 1 iron-stick
--        pack:     1 iron-stick                      -> 1 copper-cable
--      `recover` gives back one of the four copper plates `react` takes, so
--      working an iron plate up means buying three copper plates, which the
--      essential norm prices as makeup -- far above leaving the iron plate over.
--      The plan crushes the ore and stops; react, recover and pack run no
--      machines, and the probe of that chain names the copper plates. Mirrors
--      tests/cases/idle_lines.lua (catalyst_chain); driven through the GUI by
--      tests/gui/idle_cause.lua.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["iron-ore"] and raw.item["iron-plate"] and raw.item["copper-plate"]
    and raw.item["iron-gear-wheel"] and raw.item["iron-stick"] and raw.item["copper-cable"] then
    local idle_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    idle_machine.name = "fs-test-idle-machine"
    idle_machine.localised_name = "fs-test-idle-machine"
    idle_machine.minable = nil
    idle_machine.next_upgrade = nil
    idle_machine.placeable_by = nil
    idle_machine.crafting_categories = { "fs-test-idle-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-idle-cat" },
        idle_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-idle-crush",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-ore", amount = 1 } },
            results = { { type = "item", name = "iron-plate", amount = 1 } },
        }, { "fs-test-idle-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-idle-react",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "iron-plate", amount = 1 },
                { type = "item", name = "copper-plate", amount = 4 },
            },
            results = { { type = "item", name = "iron-gear-wheel", amount = 10 } },
        }, { "fs-test-idle-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-idle-recover",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-gear-wheel", amount = 10 } },
            results = {
                { type = "item", name = "copper-plate", amount = 1 },
                { type = "item", name = "iron-stick", amount = 1 },
            },
            main_product = "iron-stick",
        }, { "fs-test-idle-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-idle-pack",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-stick", amount = 1 } },
            results = { { type = "item", name = "copper-cable", amount = 1 } },
        }, { "fs-test-idle-cat" }),
    })
end

-- 8e4. Producible-import loop -- the cascade's Vp stage (the producible-import
--      tier; manage/pre_solve.lua M.cascade_step -> solver/cascade.lua). Shape:
--        make:  2000 stone        -> 1 electronic-circuit   (M, the intermediate)
--        use:   1 electronic-circuit -> 1 iron-gear-wheel   (T, the target)
--      electronic-circuit is produced (make) AND consumed (use), so it is an
--      intermediate that the un-gated baseline imports through the cheaper
--      |shortage_source| (penalty 2^10 = 1024) rather than running `make` at 2000
--      stone/unit. But it is UNAMBIGUOUSLY producible -- `make` yields it from a
--      seedable raw (stone, a deficit |initial_source|) with no whack-a-mole
--      partner (single producer, single consumer, NOT a cycle, unlike the
--      catalyst 2-cycle whose makeup lands in Vf). So the cascade's Vp stage
--      classifies it producible, prices its import as the only objective, drives
--      it to zero, and re-solves: the chain runs on stone makeup and the import
--      is gone. Mirrors tests/cases/lp_cascade.lua's Vp case; asserted by smoke
--      check_cascade_vp (fixture cascade_vp). A dedicated category on a non-fixed
--      assembling-machine-2 copy keeps both recipes off every vanilla machine
--      list and crafts fuel-free.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["stone"] and raw.item["electronic-circuit"]
    and raw.item["iron-gear-wheel"] then
    local vp_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    vp_machine.name = "fs-test-vp-machine"
    vp_machine.localised_name = "fs-test-vp-machine"
    vp_machine.minable = nil
    vp_machine.next_upgrade = nil
    vp_machine.placeable_by = nil
    vp_machine.crafting_categories = { "fs-test-vp-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-vp-cat" },
        vp_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-vp-make",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "stone", amount = 2000 } },
            results = { { type = "item", name = "electronic-circuit", amount = 1 } },
        }, { "fs-test-vp-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-vp-use",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "electronic-circuit", amount = 1 } },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-vp-cat" }),
    })
end

-- 8e5. Consumable-overflow loop -- the cascade's Vc stage (the consumable-dump
--      tier; manage/pre_solve.lua M.cascade_step -> solver/cascade.lua). Shape:
--        make:  1 stone            -> 1 iron-gear-wheel (T) + 1 wood (B)
--        useB:  1 wood + 2000 stone -> 1 copper-cable   (D)
--      wood is a FORCED joint byproduct of the only target producer, so meeting
--      1 gear/s emits 1 wood/s. CONSUMING the wood is made deliberately costly --
--      useB draws 2000 stone (|initial_source|, source_cost_item = 1, so ~2000 per
--      wood) which EXCEEDS wood's flat |surplus_sink| dump cost (elastic_cost =
--      2^10 = 1024). So the un-gated COST baseline rationally DUMPS the wood rather
--      than run useB: a cheaper consumer (< 1024) is consumed away by the baseline
--      itself -- its pure output (copper-cable, produced-not-consumed) drains free
--      through a |final_sink|, so consuming undercuts the penalised dump and leaves
--      nothing for Vc. Above 1024 the dump wins and the wood surplus survives the
--      baseline. But wood is CONSUMABLE: the Vc fix-test injects one unit, runs
--      useB (importing the stone), and wood's own surplus residual drops to zero,
--      so the Vc stage classifies it a member, prices its dump, and re-solves --
--      useB now runs and the wood dump is gone. This is the crux of the Vc tier:
--      it minimizes the CONSUMABLE dump (paying the 2000 stone to do so) BEFORE the
--      cost/polish tier would ever spend it, the lexicographic ordering the un-gated
--      cost baseline cannot express. Contrast the breeding
--      overflow in lp_cascade.lua's Vc case, where the consumer makes MORE of the
--      byproduct (non-consumable) and Vc correctly leaves it. Asserted by smoke
--      check_cascade_vc (fixture cascade_vc). A dedicated category on a non-fixed
--      assembling-machine-2 copy keeps both recipes off every vanilla machine list
--      and crafts fuel-free.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["stone"] and raw.item["iron-gear-wheel"]
    and raw.item["copper-cable"] and raw.item["wood"] then
    local vc_machine = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
    vc_machine.name = "fs-test-vc-machine"
    vc_machine.localised_name = "fs-test-vc-machine"
    vc_machine.minable = nil
    vc_machine.next_upgrade = nil
    vc_machine.placeable_by = nil
    vc_machine.crafting_categories = { "fs-test-vc-cat" }
    extend_test({
        { type = "recipe-category", name = "fs-test-vc-cat" },
        vc_machine,
        with_categories({
            type = "recipe",
            name = "fs-test-vc-make",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "stone", amount = 1 } },
            results = {
                { type = "item", name = "iron-gear-wheel", amount = 1 },
                { type = "item", name = "wood", amount = 1 },
            },
            main_product = "iron-gear-wheel",
        }, { "fs-test-vc-cat" }),
        with_categories({
            type = "recipe",
            name = "fs-test-vc-useb",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "wood", amount = 1 },
                { type = "item", name = "stone", amount = 2000 },
            },
            results = { { type = "item", name = "copper-cable", amount = 1 } },
        }, { "fs-test-vc-cat" }),
    })
end

-- 8f. Three general machines in one isolated category disagreeing on ingredient_count
--     (item-ingredient cap; fluids exempt), with caps 2 / 4 / 10 and explicit order
--     a/b/c so the preset sort is deterministic. factory_solver filters a machine out
--     of a recipe whose item-ingredient count exceeds its cap, and splits the category
--     into per-cap machine-preset tiers. Expected:
--       * picker: -over (3 items) is offered the cap>=3 machines (4 and 10) only;
--         -ok (2 items) and -fluid (2 items + 1 fluid) are offered all three.
--       * presets: a base tier "fs-test-ing-cap" (all three) plus a DISTINCT
--         "fs-test-ing-cap|>2" tier (the 4 and 10 machines). The latter renders as a
--         second row in the machine-presets dialog because it lists two machines; the
--         "|>4" tier has a single machine and is hidden like any one-choice row.
--     Asserted by smoke check_ingredient_count_machine.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    local function cap_machine(name, cap, order)
        local e = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
        e.name = name
        e.localised_name = name
        e.order = order
        e.minable = nil
        e.next_upgrade = nil
        e.placeable_by = nil
        e.crafting_categories = { "fs-test-ing-cap" }
        e.ingredient_count = cap
        return e
    end

    extend_test({
        { type = "recipe-category", name = "fs-test-ing-cap" },
        cap_machine("fs-test-ing-cap-2", 2, "a"),
        cap_machine("fs-test-ing-cap-4", 4, "b"),
        cap_machine("fs-test-ing-cap-10", 10, "c"),
        with_categories({
            type = "recipe",
            name = "fs-test-ing-ok",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "iron-plate", amount = 1 },
                { type = "item", name = "copper-plate", amount = 1 },
            },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-ing-cap" }),
        with_categories({
            type = "recipe",
            name = "fs-test-ing-over",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "iron-plate", amount = 1 },
                { type = "item", name = "copper-plate", amount = 1 },
                { type = "item", name = "stone", amount = 1 },
            },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-ing-cap" }),
        with_categories({
            type = "recipe",
            name = "fs-test-ing-fluid",
            enabled = true,
            energy_required = 1,
            ingredients = {
                { type = "item", name = "iron-plate", amount = 1 },
                { type = "item", name = "copper-plate", amount = 1 },
                { type = "fluid", name = "water", amount = 10 },
            },
            results = { { type = "item", name = "iron-gear-wheel", amount = 1 } },
        }, { "fs-test-ing-cap" }),
    })
end

-- 8g. Two machines locked to the SAME real recipe via fixed_recipe, in a category
--     with no general (lock-free) machine. The recipe is craftable only by those two,
--     so no category machine preset can hold the choice between them; it qualifies for
--     a recipe-keyed fixed_recipe preset (storage.virtuals.shared_fixed_recipes).
--     Expected: get_machines_for_recipe(fs-test-shared-recipe) returns both machines,
--     the recipe is in shared_fixed_recipes, and create_fixed_recipe_presets gives it a
--     real default. The §8e single-fixed-machine recipe must NOT qualify (no choice).
--     Asserted by smoke check_shared_fixed_recipe_machine.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"] then
    local function shared_machine(name)
        local e = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
        e.name = name
        e.localised_name = name
        e.minable = nil
        e.next_upgrade = nil
        e.placeable_by = nil
        e.crafting_categories = { "fs-test-shared-fixed-cat" }
        e.fixed_recipe = "fs-test-shared-recipe"
        return e
    end

    extend_test({
        { type = "recipe-category", name = "fs-test-shared-fixed-cat" },
        shared_machine("fs-test-shared-machine-a"),
        shared_machine("fs-test-shared-machine-b"),
        with_categories({
            type = "recipe",
            name = "fs-test-shared-recipe",
            localised_name = "fs-test-shared-recipe",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-shared-fixed-cat" }),
    })
end

-- 8h. Multi-category recipe: `with_categories` picks 2.1's native `.categories`
--     array or 2.0's `category` + `additional_categories`, both of which
--     acc.recipe_categories normalizes identically into the same union/OR
--     semantics. Two isolated categories, each with its own dedicated
--     general machine; both machines share the vanilla "nuclear" fuel category
--     (uranium-fuel-cell, burnt_result depleted-uranium-fuel-cell) so the SAME
--     burnable fuel appears in BOTH categories' fuel lists -- exercising the
--     union-across-categories dedup in manage/relation.lua's process_real_recipe
--     (a naive per-category registration would double-register the recipe's
--     depleted-uranium-fuel-cell burnt-result contribution). Expected:
--     get_machines_for_recipe(fs-test-multi-cat-recipe) returns BOTH machines;
--     storage.virtuals.recipe_categories_dictionary carries a
--     "fs-test-multi-cat-a|fs-test-multi-cat-b" combination row whose machine
--     preset can select either machine; the recipe's burnt-result contribution
--     for depleted-uranium-fuel-cell is registered exactly once. Asserted by
--     smoke check_multi_category_recipe.
if raw["assembling-machine"] and raw["assembling-machine"]["assembling-machine-2"]
    and raw.item and raw.item["uranium-fuel-cell"] then
    local function multi_cat_machine(name, category)
        local e = table.deepcopy(raw["assembling-machine"]["assembling-machine-2"])
        e.name = name
        e.localised_name = name
        e.minable = nil
        e.next_upgrade = nil
        e.placeable_by = nil
        e.crafting_categories = { category }
        e.energy_source = {
            type = "burner",
            fuel_categories = { "nuclear" },
            fuel_inventory_size = 1,
            effectivity = 1,
        }
        return e
    end

    extend_test({
        { type = "recipe-category", name = "fs-test-multi-cat-a" },
        { type = "recipe-category", name = "fs-test-multi-cat-b" },
        multi_cat_machine("fs-test-multi-cat-machine-a", "fs-test-multi-cat-a"),
        multi_cat_machine("fs-test-multi-cat-machine-b", "fs-test-multi-cat-b"),
        with_categories({
            type = "recipe",
            name = "fs-test-multi-cat-recipe",
            enabled = true,
            energy_required = 1,
            ingredients = { { type = "item", name = "iron-plate", amount = 1 } },
            results = { { type = "item", name = "copper-plate", amount = 1 } },
        }, { "fs-test-multi-cat-a", "fs-test-multi-cat-b" }),
    })
end

-- A crafting machine that opts into Factorio 2.0.77+ quality-scaled module slots
-- (quality_affects_module_slots). No vanilla entity sets this flag, so it is the
-- only way to exercise acc.get_machine_module_inventory_size's scaling branch.
-- assembling-machine-3 has 4 base module slots; at legendary the engine adds
-- crafting_machine_module_slots_bonus (+5 in vanilla quality) for 9. The accessor
-- reads this flag-free via get_inventory_size(<module inventory>, quality), so it
-- works on every supported build; this fixture pins the scaled value. Guarded so a
-- base-only / quality-less install skips it instead of erroring.
if raw["assembling-machine"]["assembling-machine-3"] then
    local qms = table.deepcopy(raw["assembling-machine"]["assembling-machine-3"])
    qms.name = "fs-test-quality-module-slots"
    qms.localised_name = "fs-test-quality-module-slots"
    qms.minable = nil
    qms.next_upgrade = nil
    qms.placeable_by = nil
    qms.crafting_categories = { "fs-test-machine" }
    qms.quality_affects_module_slots = true
    extend_test({ qms })
end
