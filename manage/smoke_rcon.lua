-- RCON-driven smoke-test driver -- the single in-game smoke test. It replaced
-- the earlier per-scenario variants, which auto-ran on on_player_created and
-- reported verdicts as SMOKE PASS/FAIL markers grepped out of
-- factorio-current.log.
--
-- This driver is *pulled* from outside via a remote interface over RCON. The
-- launcher [tests/smoke_rcon.ps1](../tests/smoke_rcon.ps1) boots Factorio as a
-- dedicated server (`--start-server-load-scenario factory_solver/smoke_rcon`
-- plus `--rcon-bind`/`--rcon-password`), connects over RCON, and drives the test
-- synchronously:
--
--   /silent-command rcon.print(remote.call("factory_solver_smoke", "setup", "iron_plate"))
--   /silent-command rcon.print(remote.call("factory_solver_smoke", "state"))   -- poll until terminal
--
-- Why RCON over the old log-marker approach:
--   * synchronous, structured request/response (no log byte-offset grepping);
--   * many fixtures per boot (the expensive Factorio bootstrap is paid once).
--
-- Why a zero-player dedicated server is enough, and what it constrains:
--   * The IPM pump in control.lua's on_tick is force-scoped
--     (pre_solve.find_the_need_for_solve iterates game.forces, not players), so
--     it advances a solution to a terminal solver_state with no player
--     connected. That is the core path this driver exercises.
--   * save.new_production_line's machine-preset selection is player-scoped, so
--     fixtures instead plant the Solution table directly into the force's
--     storage and pick a machine explicitly.
--   * The read-side report.get_total_* helpers take the force's ResearchBonuses
--     directly (no player), so check_read_side exercises them here too.
--   * The GUI is deliberately out of scope. The only engine API that can
--     synthesise real GUI input -- a test player, cursor moves, clicks --
--     is LuaSimulation, which is simulation-only and, per the engine, does not
--     run a mod's control.lua unless the mod is opted in through
--     SimulationDefinition.mods. Driving the GUI that way would be a separate
--     harness built on brittle coordinate-based clicking, so it is left out.
--
-- Adding a fixture: add a `{ requires = {...}, build = function(solution) ... }`
-- entry to `fixtures` below and its name to the launcher's $Fixtures. `requires`
-- lists the mods whose prototype definitions the fixture reads; setup() returns
-- "SKIP: ..." (not a failure) when one is missing from script.active_mods, so a
-- fixture that needs Space Age is simply skipped on a vanilla mod set rather than
-- failing. The smoke's mod set is variable (tests/smoke_rcon.ps1's -Mods), so
-- guard every mod you touch this way -- including official ones (space-age /
-- quality / elevated-rails). The only names you may omit are factory_solver's
-- hard info.json dependencies (base, flib), which are always present. A fixture
-- gated on the ENGINE VERSION rather than a mod (e.g. data_test.lua prototypes
-- that only exist on Factorio 2.1+) instead adds an optional `skip_if = function()
-- return reason_or_nil end` field, checked the same SKIP-not-FAIL way after the
-- requires loop (see the "spent_fluid" fixture).

local fs_log = require "fs_log"
local fs_util = require "fs_util"
local acc = require "manage/accessor"
local fp_codec = require "manage/factoryplanner_codec"
local helmod_codec = require "manage/helmod_codec"
local yafc_codec = require "manage/yafc_codec"
local preset = require "manage/preset"
local recipe_filter = require "manage/recipe_filter"
local relation = require "manage/relation"
local report = require "manage/report"
local save = require "manage/save"
local solution_codec = require "manage/solution_codec"
local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"
local external_recipes = require "manage/external_recipes"
local tn = require "manage/typed_name"
-- The 16-Solution codec/reference bundle (a real factory_solver native share
-- string). require runs at LOAD time only -- never inside an RCON handler -- so
-- the data module is pulled in here, not in check_bundle16_codecs. Lives under
-- tests/ (info.json package.ignore), present whenever the smoke scenario runs.
local bundle16_shared = require "tests/fixtures/bundle16_shared"
-- The EXACT, CONFIRMED (not guessed) per-codec drop sets for that bundle,
-- captured from M.bundle16_drop_report. check_bundle16_codecs asserts each
-- codec's real round-trip drops EQUAL these sets -- so it catches both a kept
-- line going missing (lost data) and an expected drop becoming representable
-- (the codec gained a mapping -> update the fixture). See the file header.
local bundle16_expected_drops = require "tests/fixtures/bundle16_expected_drops"
-- The 0.6.0 solver's solution for each bundle Solution (the GOOD baseline:
-- 0.6.0's always-on hard gate built real chains where the current un-gated
-- machine-minimizing solver collapses upper-constrained factories to all-zero).
-- check_bundle16_v060 drives the REAL shipping pump (pre_solve.forwerd_solve) on
-- each IN SMOKE and compares against this 0.6.0 optimum -- the degraded
-- lexicographic reference is NOT used as the oracle (it shares the collapse). See
-- tests/fixtures/bundle16_v060.lua for how it was generated from a 0.6.0 worktree.
local bundle16_v060 = require "tests/fixtures/bundle16_v060"
-- ui/common is reached for the picker-prep profiler's faithful replica of
-- on_make_choose_table (create_decorated_sprite_button et al.). require runs at
-- load time only, so it cannot live inside the profiler function.
local common = require "ui/common"

local log = fs_log.for_module("smoke_rcon")

local M = {}

-- The default "player" force. Forces exist independently of players, so index 1
-- is present even on a dedicated server with nobody connected.
local FORCE_INDEX = 1

-- A synthetic player index for the codec import path. The interop *_to_payload
-- converters consult a player's fuel presets (FP / Helmod omit fuel for some
-- machines), and save.init_player_data builds those presets purely from
-- prototypes + storage.virtuals -- it never touches game.players -- so a player
-- that exists only in storage is enough here. The solver / read-side paths are
-- all force-scoped and never index game.players[PLAYER_INDEX], so the absence of
-- a real connected player is harmless.
local PLAYER_INDEX = 1

-- Fixtures. Each is `{ requires = {<mod names>}, build = function(solution) }`.
-- `build` plants a Solution into the force's storage; the caller marks it
-- solver_state="ready" so the on_tick pump picks it up. `requires` drives the
-- SKIP guard in setup (see the header). Kept deliberately player-free.
local fixtures = {}

---Populate a solution with the canonical electric-furnace iron-plate line plus
---a lower bound that forces the furnace to run. Shared by the codec round-trip
---fixtures so each starts from the same known-good, solvable shape and only the
---encode/decode layer under test varies.
---@param solution Solution
local function build_iron_plate_demand(solution)
    ---@type ProductionLine
    local line = {
        recipe_typed_name = tn.create_typed_name("recipe", "iron-plate"),
        machine_typed_name = tn.create_typed_name("machine", "electric-furnace"),
        module_typed_names = {},
        affected_by_beacons = {},
    }
    table.insert(solution.production_lines, line)

    ---@type Constraint
    local constraint = {
        type = "item",
        name = "iron-plate",
        quality = "normal",
        limit_type = "lower",
        limit_amount_per_second = 1,
    }
    table.insert(solution.constraints, constraint)
end

---True when a payload's production_lines contain an iron-plate recipe line.
---Used as the round-trip survival check across the lossy interop codecs (FP /
---Helmod drop features but must preserve the core recipe identity).
---@param payload table
---@return boolean
local function payload_has_iron_plate(payload)
    for _, line in ipairs(payload.production_lines or {}) do
        local rtn = line.recipe_typed_name
        if rtn and rtn.name == "iron-plate" then
            return true
        end
    end
    return false
end

---Happy path: smelt iron-plate in an electric furnace (electric, so no fuel is
---needed), with an upper-bound constraint on the product. Exercises pre_solve
---folding plus the LP end to end. Base-game prototypes only, so `requires` is
---empty (base is a hard dependency, never guarded).
fixtures.iron_plate = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        ---@type ProductionLine
        local line = {
            recipe_typed_name = tn.create_typed_name("recipe", "iron-plate"),
            machine_typed_name = tn.create_typed_name("machine", "electric-furnace"),
            module_typed_names = {},
            affected_by_beacons = {},
        }
        table.insert(solution.production_lines, line)

        save.new_constraint(solution, tn.create_typed_name("item", "iron-plate"))
    end,
}

---Missing-prototype fallback: a Solution pointing at machine / recipe / fuel
---names that no loaded mod provides, so the entity-unknown / recipe-unknown /
---item-unknown fallbacks in manage/typed_name.lua are exercised through a full
---solve. The names are intentionally fictional, so there is nothing to require.
fixtures.missing_prototype = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        ---@type ProductionLine
        local line = {
            recipe_typed_name = { type = "recipe", name = "fs-missing-recipe", quality = "normal" },
            machine_typed_name = { type = "machine", name = "fs-missing-machine", quality = "normal" },
            module_typed_names = {},
            affected_by_beacons = {},
            fuel_typed_name = { type = "item", name = "fs-missing-fuel", quality = "normal" },
        }
        table.insert(solution.production_lines, line)

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "fs-missing-product",
            quality = "normal",
            limit_type = "upper",
            limit_amount_per_second = 0.5,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Virtual recipe + burner fuel + fluid temperature, end to end. iron_plate is
---an electric, item-only real recipe, so it never touches three whole branches
---of the read side and normalize: a virtual_recipe (manage/virtual.lua's
---create_boiler_virtual output, normalized via get_virtual_recipe_rates rather
---than crafting_speed), a burnt fuel ingredient (the fuel_ingredient debit in
---report.get_total_amounts), and a temperature-tagged fluid product (the fluid
---branch with [min,max] in the totals). A lower bound on the boiler recipe
---forces it to run: running it costs ~source_cost (water + coal) which is far
---below the lower bound's target_cost (2^20) elastic, so the LP genuinely
---activates the boiler instead of parking it -- the read side then folds
---non-zero steam / water / coal flow. Base game only (boiler / water / steam /
---coal), so `requires` is empty. build() asserts the virtual recipe exists up
---front so a rename or a base-game change surfaces as an ERROR rather than a
---quietly-degraded (elastic-satisfied) solve.
fixtures.boiler_steam = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        -- create_boiler_virtual keys the recipe <run>{entity}:{input fluid};
        -- the base boiler is the "boiler" entity heating "water". Assert it is
        -- present so a registry change is caught here, not hidden behind the
        -- lower bound's elastic escape hatch.
        local recipe_name = "<run>boiler:water"
        assert(storage.virtuals.recipe[recipe_name],
            "boiler virtual recipe '" .. recipe_name .. "' not registered")

        ---@type ProductionLine
        local line = {
            recipe_typed_name = tn.create_typed_name("virtual_recipe", recipe_name),
            machine_typed_name = tn.create_typed_name("machine", "boiler"),
            module_typed_names = {},
            affected_by_beacons = {},
            -- A boiler is a burner, so is_use_fuel is true and a fuel is
            -- required; coal exercises the solid-fuel ingredient path.
            fuel_typed_name = tn.create_typed_name("item", "coal"),
        }
        table.insert(solution.production_lines, line)

        -- Lower-bound the boiler recipe itself (its machine-count variable),
        -- not the steam output, so the demand is independent of the boiler's
        -- exact target_temperature.
        ---@type Constraint
        local constraint = {
            type = "virtual_recipe",
            name = recipe_name,
            quality = "normal",
            limit_type = "lower",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Save migration: plant a *legacy-shaped* Solution -- the formats that
---predate the current schema -- then run it through save.reinit_force_data
---(the same call control.lua makes on_configuration_changed) and assert the
---migration rewrote every field before solving. This is the only fixture that
---exercises manage/save.lua's reinit_force_data + manage/typed_name.lua's
---typed_name_migration; the other fixtures build current-format data, so the
---migration branches would otherwise be dead in the smoke. Every shape below
---is a real legacy form the migration code still has a branch for:
---   * machine_typed_name.type = "virtual-machine"  -> "machine"
---   * recipe_typed_name with no quality            -> quality = "normal"
---   * line.module_names (string list)              -> line.module_typed_names
---   * affected.beacon_name / .module_names         -> *_typed_name(s)
---   * <pump>{pump}:{tile} recipe key               -> <pump>{tile}
---   * constraint with a single .temperature field  -> [T,T] range, .temperature cleared
---The asserts run inside build(), so a regressed migration surfaces as
---setup() -> "ERROR: ..." (a FAIL), not a silently-degraded solve. Base-game
---prototypes only (iron-plate / electric-furnace / speed-module / beacon /
---steam), so `requires` is empty. The migrated solution is then left solvable
---(a lower bound on iron-plate forces the furnace line to run) so the pump
---still drives it to a terminal state end to end.
fixtures.migration_legacy_shape = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        -- Legacy iron-plate line: old type tag, no quality, pre-typed-name
        -- module / beacon lists.
        ---@diagnostic disable-next-line: missing-fields
        local line = {
            recipe_typed_name = { type = "recipe", name = "iron-plate" },
            machine_typed_name = { type = "virtual-machine", name = "electric-furnace" },
            module_names = { "speed-module" },
            -- beacon_quantity predates the typed-name conversion (it has been
            -- on AffectedByBeacon since the first commit), so a real legacy
            -- entry carried it even when beacon_name / module_names were still
            -- the bare-string form. The migration deliberately only rewrites
            -- the fields whose shape changed; beacon_quantity passes through.
            affected_by_beacons = {
                { beacon_name = "beacon", beacon_quantity = 2, module_names = { "speed-module" } },
            },
        }
        table.insert(solution.production_lines, line)

        -- Legacy offshore-pump line: the pre-machine-picker recipe key carried
        -- both the pump and the tile (<pump>{pump}:{tile}); reinit splits the
        -- pump out and rekeys the recipe to <pump>{tile}.
        ---@diagnostic disable-next-line: missing-fields
        local pump_line = {
            recipe_typed_name = { type = "virtual_recipe", name = "<pump>offshore-pump:water" },
            machine_typed_name = { type = "machine", name = "offshore-pump" },
            module_typed_names = {},
            affected_by_beacons = {},
        }
        table.insert(solution.production_lines, pump_line)

        -- Legacy fluid constraint: the LP dropped the scalar `temperature`
        -- field for a [min,max] range; migration must lift T to [T,T]. Upper
        -- bound on steam (which nothing here produces) is trivially satisfied,
        -- so it does not perturb the solve.
        ---@diagnostic disable-next-line: missing-fields
        local steam_constraint = {
            type = "fluid",
            name = "steam",
            temperature = 165,
            limit_type = "upper",
            limit_amount_per_second = 10,
        }
        table.insert(solution.constraints, steam_constraint)

        -- A real demand so the migrated solution has something to solve.
        ---@type Constraint
        local iron_constraint = {
            type = "item",
            name = "iron-plate",
            quality = "normal",
            limit_type = "lower",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, iron_constraint)

        -- A legacy save predates the per-solution norm field; clear it so the
        -- migration's backfill (asserted below) is genuinely exercised.
        solution.solver_norm = nil

        -- Run the exact migration control.lua runs on_configuration_changed.
        -- Force-scoped, no player -- the whole reason it is reachable headless.
        save.reinit_force_data(FORCE_INDEX)

        -- Now assert every legacy field was rewritten. Any failure raises out
        -- of build() and becomes a setup ERROR (a FAIL), pinning the migration.
        assert(line.machine_typed_name.type == "machine",
            "machine type not migrated: " .. tostring(line.machine_typed_name.type))
        assert(line.recipe_typed_name.quality == "normal",
            "recipe quality not defaulted")
        assert(line.module_names == nil and line.module_typed_names,
            "line module_names not migrated to module_typed_names")
        assert(line.module_typed_names[1] and line.module_typed_names[1].name == "speed-module",
            "migrated line module is wrong")
        local affected = line.affected_by_beacons[1]
        assert(affected.beacon_name == nil and affected.beacon_typed_name
            and affected.beacon_typed_name.name == "beacon",
            "beacon_name not migrated to beacon_typed_name")
        assert(affected.module_names == nil and affected.module_typed_names
            and affected.module_typed_names[1].name == "speed-module",
            "beacon module_names not migrated")
        assert(pump_line.recipe_typed_name.name == "<pump>water",
            "offshore-pump recipe key not rekeyed: " .. pump_line.recipe_typed_name.name)
        assert(steam_constraint.minimum_temperature == 165
            and steam_constraint.maximum_temperature == 165
            and steam_constraint.temperature == nil,
            "scalar temperature not lifted to a [T,T] range")
        assert(solution.problem == nil and solution.raw_variables == nil,
            "cached problem / warm-start not discarded by migration")
        -- Not the default of a new solution (save.default_solver_norm): a save
        -- without the field was built by the gated solver and keeps it.
        assert(solution.solver_norm == "legacy",
            "solver_norm not backfilled to the gated solver: " .. tostring(solution.solver_norm))
    end,
}

---The External source / sink recipes of versions up to 0.8.2, moved to the
---allowances by save.reinit_force_data (manage/external_recipes.lua). A solution
---as such a version left it, with its finished plan: gears for a target of 1 per
---second, a sink that sent 1 iron plate per second out of the same factory, a
---source for the ore no line makes, and a source of steam beside a boiler. The
---migrated solution is then solved, so what the pump hands to the read side is
---the plan of before. Base game only.
fixtures.migration_external_recipes = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        local machines = solution.quantity_of_machines_required

        ---@param recipe TypedName
        ---@param machine string
        ---@param per_second number? Units of the first product (or ingredient) in the old plan.
        ---@param fuel TypedName?
        local function add_line(recipe, machine, per_second, fuel)
            ---@type ProductionLine
            local line = {
                recipe_typed_name = recipe,
                machine_typed_name = tn.create_typed_name("machine", machine),
                module_typed_names = {},
                affected_by_beacons = {},
                fuel_typed_name = fuel,
            }
            table.insert(solution.production_lines, line)
            if per_second then
                local rate = 1
                if not external_recipes.parse(recipe) then
                    rate = acc.normalize_production_line(line, nil).products[1].amount_per_second
                end
                machines[tn.typed_name_to_variable_name(recipe)] = per_second / rate
            end
        end
        ---@param name string
        ---@return TypedName
        local function external(name) return tn.create_typed_name("virtual_recipe", name) end

        add_line(tn.create_typed_name("recipe", "iron-gear-wheel"), "assembling-machine-2", 1)
        add_line(tn.create_typed_name("recipe", "iron-plate"), "electric-furnace", 3)
        add_line(external("<sink>item/iron-plate"), "entity-unknown", 1)
        add_line(external("<source>item/iron-ore"), "entity-unknown", 3)
        add_line(tn.create_typed_name("virtual_recipe", "<run>boiler:water"), "boiler", nil,
            tn.create_typed_name("item", "coal"))
        add_line(tn.create_typed_name("virtual_recipe", "<run>steam-engine"), "steam-engine", nil,
            acc.try_get_fixed_fuel(prototypes.entity["steam-engine"]))
        add_line(external("<source>fluid/steam@165"), "entity-unknown")
        for _, line in ipairs(solution.production_lines) do
            assert(external_recipes.parse(line.recipe_typed_name)
                or storage.virtuals.recipe[line.recipe_typed_name.name]
                or prototypes.recipe[line.recipe_typed_name.name],
                "fixture recipe missing: " .. line.recipe_typed_name.name)
        end

        ---@param typed_name TypedName
        ---@param limit_type LimitType
        ---@param amount number
        local function add_constraint(typed_name, limit_type, amount)
            table.insert(solution.constraints, {
                type = typed_name.type, name = typed_name.name, quality = typed_name.quality,
                limit_type = limit_type, limit_amount_per_second = amount,
            })
        end
        add_constraint(tn.create_typed_name("item", "iron-gear-wheel"), "equal", 1)
        add_constraint(external("<sink>item/iron-plate"), "upper", 1)

        assert(save.reinit_force_data(FORCE_INDEX) == 1, "the converted solution was not counted")
        assert(save.reinit_force_data(FORCE_INDEX) == 0, "a second run found something to convert")

        for _, line in ipairs(solution.production_lines) do
            assert(not external_recipes.parse(line.recipe_typed_name),
                "line not removed: " .. line.recipe_typed_name.name)
        end
        assert(#solution.production_lines == 4, "production lines lost")

        local surplus = solution.surplus_allowed or {}
        assert(#surplus == 1 and tn.equals_typed_name(surplus[1], tn.create_typed_name("item", "iron-plate")),
            "surplus_allowed is " .. serpent.line(surplus))
        -- The boiler's own steam, which the steam engine takes. Not the ore:
        -- no line makes it, so it is bought without asking.
        local purchase = solution.purchase_allowed or {}
        assert(#purchase == 1
            and tn.equals_typed_name(purchase[1], tn.create_typed_name("fluid", "steam", nil, 165, 165)),
            "purchase_allowed is " .. serpent.line(purchase))

        -- 1 per second out, on top of the 2 the gears take.
        local limit = solution.constraints[2]
        assert(#solution.constraints == 2 and limit.type == "item" and limit.name == "iron-plate"
            and limit.limit_type == "upper" and math.abs(limit.limit_amount_per_second - 3) < 1e-4,
            "the limit of the sink became " .. serpent.line(limit))

        -- Solved here as well as by the pump afterwards: the plan is the old one.
        local old_plates = machines["recipe/iron-plate/normal"]
        local force_data = storage.forces[FORCE_INDEX]
        for _ = 1, 5000 do
            if not save.is_solving(solution) then break end
            pre_solve.forwerd_solve(force_data, solution)
        end
        assert(solution.solver_state == "finished", "the converted solution ends " .. solution.solver_state)
        local plates = solution.quantity_of_machines_required["recipe/iron-plate/normal"]
        assert(math.abs(plates / old_plates - 1) < 1e-3,
            string.format("the furnaces went from %.4g to %.4g", old_plates, plates))
    end,
}

---Native shared-string codec round-trip: build the iron-plate solution, run it
---through solution_codec.encode -> decode (which also runs migrate_typed_names),
---assert the user-input fields survive byte-for-byte, then replace the live
---solution with the decoded payload so the pump solves the *imported* copy. The
---native codec is lossless (it only serializes name / constraints /
---production_lines), so this asserts an exact structural round-trip, unlike the
---lossy interop codecs below. Base game only.
fixtures.codec_solution_roundtrip = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        build_iron_plate_demand(solution)

        local encoded = solution_codec.encode({ solution })
        local payloads, err = solution_codec.decode(encoded)
        assert(payloads, "native decode failed: " .. tostring(err and err[1]))
        assert(#payloads == 1, "expected exactly one decoded payload, got " .. #payloads)

        local payload = payloads[1]
        assert(payload.name == solution.name, "name not preserved")
        assert(#payload.production_lines == #solution.production_lines,
            "production line count changed across round-trip")
        assert(#payload.constraints == #solution.constraints,
            "constraint count changed across round-trip")
        assert(payload_has_iron_plate(payload), "iron-plate line lost in round-trip")
        assert(payload.constraints[1].limit_type == "lower"
            and payload.constraints[1].name == "iron-plate",
            "constraint mangled across round-trip")

        -- Solve the imported copy, not the original, so the import field shapes
        -- (post-migrate_typed_names) are what reaches the solver.
        solution.constraints = payload.constraints
        solution.production_lines = payload.production_lines
    end,
}

---Frozen-solution import: a payload carrying `solved_machines` (written by the
---headless reference solver path, tests/bundle_solutions.lua --reference) must
---materialize with solver_state = "freeze" and the counts applied verbatim,
---and a frozen Solution must round-trip its counts through encode -> decode.
---All assertions run synchronously here; the frozen copy is deleted before the
---pump phase, which then just solves the ordinary iron-plate solution (the
---pump skipping "freeze" is dispatch-level: it only picks ready/calculating).
---Base game only.
fixtures.codec_frozen_import = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        build_iron_plate_demand(solution)

        -- Freeze the live solution with a synthetic count and round-trip it.
        solution.quantity_of_machines_required = { ["recipe/iron-plate/normal"] = 1.25 }
        solution.solver_state = "freeze"
        local encoded = solution_codec.encode({ solution })
        local payloads, err = solution_codec.decode(encoded)
        assert(payloads, "frozen decode failed: " .. tostring(err and err[1]))
        local payload = payloads[1]
        assert(type(payload.solved_machines) == "table"
            and payload.solved_machines["recipe/iron-plate/normal"] == 1.25,
            "solved_machines not preserved across the round-trip")

        local solutions = storage.forces[FORCE_INDEX].solutions
        local imported_name = save.import_solution(solutions, payload)
        local imported = assert(solutions[imported_name])
        assert(imported.solver_state == "freeze",
            "imported snapshot not frozen: " .. tostring(imported.solver_state))
        assert(imported.quantity_of_machines_required["recipe/iron-plate/normal"] == 1.25,
            "imported snapshot lost its counts")
        save.delete_solution(solutions, imported_name)

        -- Hand the ordinary solution to the pump phase (setup re-arms to
        -- "ready" right after build).
        solution.quantity_of_machines_required = {}
    end,
}

---Factory Planner interop round-trip: FS solution -> fp_codec.encode (FS->FP) ->
---decode -> factory_to_payload (FP->FS) -> solve. This drives the FP mapping in
---*both* directions through real Factorio (the layers the headless suite can't
---reach), which the maintainer previously had to validate by hand in-game. The
---interop codecs are intentionally lossy (FP percentage / subfloors / priority
---product have no FS equivalent and drop with a warning), so the assertion is
---"the core recipe identity survived", not byte equality. factory_to_payload
---reads the player's fuel preset, so a synthetic player is seeded first (see
---PLAYER_INDEX). Base game only.
fixtures.codec_fp_roundtrip = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        save.init_player_data(PLAYER_INDEX)
        build_iron_plate_demand(solution)

        local encoded = fp_codec.encode({ solution })
        local decoded, err = fp_codec.decode(encoded)
        assert(decoded, "FP decode failed: " .. tostring(err and err[1]))
        assert(decoded.factories and decoded.factories[1], "FP decode produced no factory")

        local payload = fp_codec.factory_to_payload(decoded.factories[1], PLAYER_INDEX)
        assert(payload_has_iron_plate(payload), "iron-plate line lost across the FP round-trip")

        solution.constraints = payload.constraints
        solution.production_lines = payload.production_lines
    end,
}

---Helmod interop round-trip: FS solution -> helmod_codec.encode (FS->Helmod,
---serpent.dump inner payload) -> decode (loadstring) -> model_to_payload
---(Helmod->FS) -> solve. Same rationale as the FP fixture; Helmod's wire format
---and conversion rules differ enough (serpent vs JSON, Model/block hierarchy,
---getTableKey-compatible keys) that it needs its own coverage. Lossy, so the
---assertion is core-recipe survival. Base game only.
fixtures.codec_helmod_roundtrip = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        save.init_player_data(PLAYER_INDEX)
        build_iron_plate_demand(solution)

        local encoded = helmod_codec.encode({ solution })
        local model, err = helmod_codec.decode(encoded)
        assert(model, "Helmod decode failed: " .. tostring(err and err[1]))

        local payload = helmod_codec.model_to_payload(model, PLAYER_INDEX)
        assert(payload_has_iron_plate(payload), "iron-plate line lost across the Helmod round-trip")

        solution.constraints = payload.constraints
        solution.production_lines = payload.production_lines
    end,
}

---Helmod import ordering: walk_blocks must take `block.children` in `index`
---ascending order (product-first), not raw `pairs()` order. A hand-built model
---stores three recipes whose `index` deliberately disagrees with their dict-key
---order, so a regression to unordered iteration surfaces here. Asserts the
---decoded production_lines come out in index order, then leaves the solution
---solvable (iron-plate demand) so the on_tick pump + check_read_side still run.
---Base game only.
fixtures.codec_helmod_import_order = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        save.init_player_data(PLAYER_INDEX)

        -- index order (copper-plate=0, iron-gear-wheel=1, iron-plate=2) is the
        -- reverse of the R1/R2/R3 id order, so the expected result only holds if
        -- walk_blocks sorts by index rather than trusting dict iteration.
        local model = {
            class = "Model",
            time = 1,
            block_root = {
                class = "Block",
                id = "block_1",
                by_product = true,
                children = {
                    R1 = { class = "Recipe", id = "R1", name = "iron-plate",
                        type = "recipe", index = 2, factory = { name = "electric-furnace" } },
                    R2 = { class = "Recipe", id = "R2", name = "copper-plate",
                        type = "recipe", index = 0, factory = { name = "electric-furnace" } },
                    R3 = { class = "Recipe", id = "R3", name = "iron-gear-wheel",
                        type = "recipe", index = 1, factory = { name = "assembling-machine-2" } },
                },
                products = {},
                ingredients = {},
            },
            blocks = {},
        }

        local payload = helmod_codec.model_to_payload(model, PLAYER_INDEX)
        local got = {}
        for _, line in ipairs(payload.production_lines) do
            got[#got + 1] = line.recipe_typed_name.name
        end
        local expected = { "copper-plate", "iron-gear-wheel", "iron-plate" }
        assert(#got == #expected,
            "expected 3 imported lines, got " .. #got)
        for i = 1, #expected do
            assert(got[i] == expected[i], string.format(
                "Helmod import order wrong at %d: expected '%s', got '%s'",
                i, expected[i], tostring(got[i])))
        end

        -- Leave it solvable so the downstream solve + read-side path still runs.
        -- The payload already carries the iron-plate line, so add only a lower
        -- bound (not build_iron_plate_demand, which would insert a duplicate
        -- iron-plate line and trip the add_objective same-name assert).
        solution.constraints = payload.constraints
        solution.production_lines = payload.production_lines
        table.insert(solution.constraints, {
            type = "item",
            name = "iron-plate",
            quality = "normal",
            limit_type = "lower",
            limit_amount_per_second = 1,
        })
    end,
}

---YAFC interop round-trip: FS solution -> yafc_codec.encode (FS->YAFC, raw
---DEFLATE + base64 via the vendored LibDeflate) -> decode -> yafc_to_payload
---(YAFC->FS) -> solve. Same rationale as the FP / Helmod fixtures, but YAFC's
---wire format is the odd one out: raw DEFLATE (no zlib header), which
---helpers.decode_string cannot read, so this is the only fixture that exercises
---the LibDeflate compress/inflate path inside real Factorio. Lossy, so the
---assertion is core-recipe survival. Base game only.
fixtures.codec_yafc_roundtrip = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        save.init_player_data(PLAYER_INDEX)
        build_iron_plate_demand(solution)

        -- Put a module on the line so the round-trip exercises the ModuleTemplate
        -- shape (the real-YAFC export bug was an empty `{}` where YAFC needs `[]`).
        -- electric-furnace has module slots; "productivity-module" exists in base.
        local line = solution.production_lines[1]
        line.module_typed_names = { ["1"] = tn.create_typed_name("item", "productivity-module") }

        -- A temperatured fluid constraint must export as "Fluid.steam@500" and
        -- decode back with its temperature (YAFC keys fluid variants by @temp).
        table.insert(solution.constraints,
            tn.create_typed_name("fluid", "steam", nil, 500, 500) --[[@as Constraint]])
        solution.constraints[#solution.constraints].limit_type = "lower"
        solution.constraints[#solution.constraints].limit_amount_per_second = 10

        local encoded = yafc_codec.encode({ solution })
        local page, err = yafc_codec.decode(encoded)
        assert(page, "YAFC decode failed: " .. tostring(err and err[1]))

        -- The exported link goods is YAFC's dictionary-key string form
        -- "!<target>!<quality>", and the fluid target carries the temperature
        -- suffix. (The string form is mandatory: YAFC's object-form reader is
        -- positional, so the alphabetically-sorted object we used to emit -- with
        -- quality before target -- silently failed to resolve in real YAFC.)
        local steam_goods
        for _, lk in ipairs(page.content.links or {}) do
            if lk.goods and string.find(tostring(lk.goods), "steam", 1, true) then
                steam_goods = lk.goods
            end
        end
        assert(steam_goods == "!Fluid.steam@500!normal",
            "temperatured fluid constraint did not export as !Fluid.steam@500!normal (got "
            .. tostring(steam_goods) .. ")")

        local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)
        assert(payload_has_iron_plate(payload), "iron-plate line lost across the YAFC round-trip")

        -- The module must survive encode (full ModuleTemplate object) -> decode.
        local imported_line
        for _, l in ipairs(payload.production_lines) do
            if l.recipe_typed_name.name == "iron-plate" then imported_line = l end
        end
        assert(imported_line and imported_line.module_typed_names
            and imported_line.module_typed_names["1"]
            and imported_line.module_typed_names["1"].name == "productivity-module",
            "module lost across the YAFC round-trip")

        -- The steam constraint must come back with its temperature.
        local steam_ok = false
        for _, c in ipairs(payload.constraints) do
            if c.name == "steam" and c.minimum_temperature == 500 and c.maximum_temperature == 500 then
                steam_ok = true
            end
        end
        assert(steam_ok, "steam@500 constraint lost its temperature across the round-trip")

        -- Hand the driver a solvable solution: keep the imported lines, but drop
        -- the synthetic steam target (no producer here) so the solve stays feasible.
        solution.production_lines = payload.production_lines
        solution.constraints = {}
        for _, c in ipairs(payload.constraints) do
            if c.name ~= "steam" then
                solution.constraints[#solution.constraints + 1] = c
            end
        end
    end,
}

-- A real YAFC-CE "ProjectPage" share string (a pyanodon nuclear sample). Decoded
-- and asserted by the yafc_real_sample fixture below. The py recipes/entities in
-- it do not resolve on a base-game mod set, but the reactor-heat row maps via the
-- base-game nuclear-reactor entity, which is the cross-tool path under test.
local YAFC_REAL_SAMPLE =
[==[inR0c+YKKMrPSk0uCUhMT+Uy0jM01zPQM+Di4gIAAAD//+1b2W7jNhT9lULPpuE4CRL7qZhBAwRo2rTNS1HMwxV1JbGhRJaLFwT5915KcpbOFHZkEU1n9CbR1LkSD5dzFz8kXNUOa3e31Zgsk98h59MblaGc0hOZ506o+g5SickkKbzIqM+CL045P4UUMD3LZtkC8sXi4uJykZ7ML8/gnHoKQqWe1w6rae25RDDMQqUbmBqqYOonz7/7bdfWvUWyfEhwo6HOkCw543GSSFHf22T5x0NSKJXR1UPiwBTodga8gVr4iikTkP7yIIXb0o+/tFfTWpkKZPI4SaBSPhhhJ3QtC2WEK6tkOXuc/Ct4YSBDdsL8gdCzNyLPIyBrtc7QYDYs9JUk+qeeaS81m53Eg57Hgz4dfKy3KKVaMw73ODi2Z/PT8+FRu+WSe5SM0+sPbiFDWtQuzL+Yplpmbcp0qawuwdEyHfxTCL7UimbP8G+upXeqGR6NRm1ENvwEejYRCT/M0MsosGez4Udc1Jm3zgiQzCq5CufN8PNRZcDAlhGQHUL1/cn5LBb0PAr0y/UZYWdvwZVR3jLgpE8iWRA1sgLs4HN9Tc09QT9NEoNcaGzVUXv9ysKvTdPBGqZVbbWXcpJkaLkROsi/XROtl+bJFwZ+aJqmfwKdgMbbEs0eE+EkeIVwq9ZopihJmxrBw2N7AMQGsw9eyEzUhW0GpWm6aoBzkBa7luu6IA0kGlXZfkDT3MnaXVtKUO4FXttqS7W+Uw7k9c9PoFgHGfwkSx0UjfWK4CQ+P+nTgiaj3t2vgPab2gWKPoVpcABLjPqEwYzFlqg0cLcjjFX3e8XcyNoe1kjFs6icWaQnMzDbkbZBFtuhbkxvwsjl5XRoFMw6CE+My2wQvvYpiJGv93GYHepwj3y9F75IfZUNabEY4yVWgpPvpSW907gfHsWX1UQLa4NPB8SeepOmwThB8VvyrSh+gwacGhXjkUvtjUGx3twBBX8qcrszlpPeV6QdSerPv12p/5CkJMqeR04K6xrPue3xhThUlwFZ0ReyrtMBH/+xc9eDg95a/LG1RBOjz7y5QV7SlOF2arAhcloiuFizZpeu6Wy9dbr0CjF/vefq0wiwTNgm6BiLt4rGYdyaj2OLeolK1dvnkGU0MUQ/GZH7AkchdBRlr1Mcjas9cvbON0XtDW7Y02Jbqb1h+/5xM4rKpem4MR7LWJdlEfyQJEtvtuiMdEIGH+PbVakDUxUtYFbqfCTp6FMrFju4Aq0ab30k6XhpYZFKNKJqizHOMvhG+FndYVy3awys/O8CK5+v89LnOQU7ox2aNXpnKBkIqVWmryxty1LSQ9XY1yt13lzPNQZX/kO2DqyM6x/uLgSl2sf0xJE0caVoOYWCQEYFgcwptr/ksL/s2bIQy2a4CSHuYiwf68/bzvdlqRKUqGNril6aQF/DZUQC/2F49Df6MihVwUI5KKXrSNVEImxNxdVjxd+eDZL05YusYS6kvKH6X0N33VkZUqtX1HwL2xT4fSeqJE1/+u9UI3k7rfQq4djefamHvUWzk1TJ8nKSqBUaQyX7Hw3ktI4/tL3obR4fg9blRlFSbXlx/vg3]==]

---Decode a real, externally-produced YAFC share string (not one this codec
---wrote) and assert the cross-tool decode path holds end-to-end: base64 +
---LibDeflate raw inflate + envelope split + JSON parse + the Mechanics-via-entity
---virtual-recipe resolution. The reactor-heat row's `Entity.nuclear-reactor`
---must resolve to factory_solver's `<run>nuclear-reactor` virtual recipe, which
---exists on the base mod set. build() asserts on the decoded payload directly
---(no solve -- the py recipes don't exist here, so the LP would be infeasible),
---then leaves the solution empty so the driver's solve step is a trivial pass.
fixtures.yafc_real_sample = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        local page, err = yafc_codec.decode(YAFC_REAL_SAMPLE)
        assert(page, "real YAFC sample decode failed: " .. tostring(err and err[1]))
        assert(page.content and type(page.content.recipes) == "table",
            "decoded YAFC page has no recipes table")

        local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)
        assert(#payload.production_lines > 0,
            "real YAFC sample produced no production lines")

        local found_reactor = false
        for _, line in ipairs(payload.production_lines) do
            if line.recipe_typed_name.name == "<run>nuclear-reactor" then
                found_reactor = true
                assert(line.recipe_typed_name.type == "virtual_recipe",
                    "reactor-heat row did not map to a virtual recipe")
                assert(storage.virtuals.recipe["<run>nuclear-reactor"],
                    "reactor-heat mapped to a virtual recipe that is not registered")
            end
        end
        assert(found_reactor,
            "reactor-heat Mechanics row did not resolve to <run>nuclear-reactor")

        -- The py recipes in the sample do not exist on a base mod set, so the
        -- sample's own lines are not solvable here. Hand the driver a known-good
        -- solvable solution for its solve step, the decode assertions above being
        -- this fixture's real subject.
        build_iron_plate_demand(solution)
    end,
}

---YAFC -> FS -> YAFC re-export fidelity over the real pyanodon sample. The only
---real-world factory data in the tree (YAFC_REAL_SAMPLE) carries fluids, a
---Mechanics reactor-heat row, and module-bearing rows -- and it uses YAFC's
---older *object* reference form. Importing it (yafc_to_payload) then re-exporting
---must carry the content through the object-form decode -> string-form encode
---flow: no row is silently dropped, the reactor still maps to
---Mechanics.reactor.heat, and every re-emitted reference is the order-independent
---string form (the bug class fixed in this branch). Runs on the base mod set
---because the mapping is name-level. NOTE: module survival is deliberately NOT
---asserted here -- the sample's module rows are crafted on pyanodon machines
---(automated-factory-mk02 / mixer-mk02), and YAFC's fixedCount=0 "auto-fill"
---modules expand against the owner entity's slot count, which is 0 when that
---entity is absent (base mod set). Module re-export fidelity is covered on a real
---pyanodon load by the headless YAFC probe (reexport_yafc remote function).
fixtures.yafc_real_reexport = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        local page = assert(yafc_codec.decode(YAFC_REAL_SAMPLE), "sample decode failed")
        local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)

        ---@type Solution
        local probe = {
            name = "yafc-reexport-probe",
            constraints = payload.constraints,
            production_lines = payload.production_lines,
            quantity_of_machines_required = {},
            solver_state = "ready",
        }
        local reexported = assert(yafc_codec.encode({ probe }), "re-encode failed")
        local page2 = assert(yafc_codec.decode(reexported), "re-export re-decode failed")
        local recipes2 = (page2.content and page2.content.recipes) or {}
        assert(#recipes2 == #payload.production_lines, string.format(
            "re-export dropped rows: imported %d, re-exported %d",
            #payload.production_lines, #recipes2))

        local found_reactor = false
        for _, r in ipairs(recipes2) do
            if r.recipe == "!Mechanics.reactor.heat!normal" then found_reactor = true end
            -- Every reference must be the dictionary-key string form.
            assert(type(r.recipe) == "string" and string.sub(r.recipe, 1, 1) == "!",
                "re-export emitted a non-string recipe ref: " .. tostring(r.recipe))
            assert(type(r.entity) == "string" and string.sub(r.entity, 1, 1) == "!",
                "re-export emitted a non-string entity ref: " .. tostring(r.entity))
        end
        assert(found_reactor, "reactor-heat row lost across the YAFC re-export")

        build_iron_plate_demand(solution)
    end,
}

---YAFC virtual-recipe export mapping: a factory_solver virtual recipe is mapped
---to YAFC's "Mechanics.*" special-recipe token on export (so it imports into
---real YAFC) and survives a round-trip back. A nuclear reactor's `<run>nuclear-
---reactor` must export as `Mechanics.reactor.heat` (YAFC's former-alias for the
---reactor-heat recipe, which YAFC merges into its type-name lookup) carried by an
---`Entity.nuclear-reactor` crafter, then decode back to `<run>nuclear-reactor`.
---Base game only.
fixtures.codec_yafc_virtual = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        save.init_player_data(PLAYER_INDEX)
        assert(storage.virtuals.recipe["<run>nuclear-reactor"],
            "reactor virtual recipe not registered -- fixture assumptions broken")

        ---@type Solution
        local probe = {
            name = "yafc-virtual-probe",
            constraints = {},
            production_lines = {
                {
                    recipe_typed_name = tn.create_typed_name("virtual_recipe", "<run>nuclear-reactor"),
                    machine_typed_name = tn.create_typed_name("machine", "nuclear-reactor"),
                    module_typed_names = {},
                    affected_by_beacons = {},
                    fuel_typed_name = tn.create_typed_name("item", "uranium-fuel-cell"),
                },
            },
            quantity_of_machines_required = {},
            solver_state = "ready",
        }

        local encoded = yafc_codec.encode({ probe })
        local page = assert(yafc_codec.decode(encoded), "probe re-decode failed")
        -- Refs export as YAFC's dictionary-key string form "!<target>!<quality>"
        -- (not the positional object form, which real YAFC mis-resolves).
        local row = page.content.recipes and page.content.recipes[1]
        assert(row and row.recipe == "!Mechanics.reactor.heat!normal",
            "reactor did not export as !Mechanics.reactor.heat!normal (got "
            .. tostring(row and row.recipe) .. ")")
        assert(row.entity == "!Entity.nuclear-reactor!normal",
            "reactor export lost its Entity.nuclear-reactor crafter (got "
            .. tostring(row.entity) .. ")")

        local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)
        local round_tripped = false
        for _, l in ipairs(payload.production_lines) do
            if l.recipe_typed_name.name == "<run>nuclear-reactor" then round_tripped = true end
        end
        assert(round_tripped,
            "reactor did not round-trip FS -> YAFC -> FS back to <run>nuclear-reactor")

        build_iron_plate_demand(solution)
    end,
}

---YAFC spoilage virtual-recipe mapping, both directions. Spoilage is the one
---Mechanics.* recipe with no crafting entity: factory_solver models it with the
---`entity-unknown` sentinel machine and YAFC crafts it with a synthetic
---"spoilage" entity (no Factorio prototype). On export a `<spoil>{item}` line must
---become YAFC's `Mechanics.spoil.{item}` token with the entity omitted (YAFC then
---picks its sole spoil crafter); on import that token must rebuild from the token
---alone, restoring the `entity-unknown` sentinel rather than being dropped for the
---absent entity. Requires Space Age, the only official set with spoilable items;
---the spoiling item is discovered from storage.virtuals so no SA prototype name is
---hard-coded.
fixtures.codec_yafc_spoilage = {
    requires = { "space-age" },
    ---@param solution Solution
    build = function(solution)
        save.init_player_data(PLAYER_INDEX)

        -- Find any registered spoilage virtual recipe (`<spoil>{item}`); SA has
        -- several (nutrients, bioflux, ...). The exact item does not matter -- the
        -- token <-> Mechanics.spoil mapping is name-level.
        local spoil_name
        for name in pairs(storage.virtuals.recipe) do
            if name:sub(1, 7) == "<spoil>" then
                spoil_name = name
                break
            end
        end
        assert(spoil_name,
            "no <spoil> virtual recipe registered -- Space Age spoilage assumptions broken")
        local spoil_item = spoil_name:sub(8)

        ---@type Solution
        local probe = {
            name = "yafc-spoilage-probe",
            constraints = {},
            production_lines = {
                {
                    recipe_typed_name = tn.create_typed_name("virtual_recipe", spoil_name),
                    -- The sentinel machine a real spoilage line carries (see
                    -- virtual.create_spoilage_virtual's fixed_crafting_machine).
                    machine_typed_name = tn.create_typed_name("machine", "entity-unknown"),
                    module_typed_names = {},
                    affected_by_beacons = {},
                    fuel_typed_name = nil,
                },
            },
            quantity_of_machines_required = {},
            solver_state = "ready",
        }

        local encoded = yafc_codec.encode({ probe })
        local page = assert(yafc_codec.decode(encoded), "spoilage probe re-decode failed")
        local row = page.content.recipes and page.content.recipes[1]
        assert(row and row.recipe == "!Mechanics.spoil." .. spoil_item .. "!normal",
            "spoilage did not export as !Mechanics.spoil." .. spoil_item .. "!normal (got "
            .. tostring(row and row.recipe) .. ")")
        -- The spoilage row must omit the crafting entity (no Factorio prototype to
        -- name; YAFC resolves its sole spoil crafter on import).
        assert(row.entity == nil,
            "spoilage export should omit the crafting entity (got " .. tostring(row.entity) .. ")")

        local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)
        local imported
        for _, l in ipairs(payload.production_lines) do
            if l.recipe_typed_name.name == spoil_name then imported = l end
        end
        assert(imported,
            "spoilage did not round-trip FS -> YAFC -> FS back to " .. spoil_name)
        assert(imported.recipe_typed_name.type == "virtual_recipe",
            "round-tripped spoilage row is not a virtual recipe")
        assert(imported.machine_typed_name and imported.machine_typed_name.name == "entity-unknown",
            "round-tripped spoilage row lost its entity-unknown sentinel machine (got "
            .. tostring(imported.machine_typed_name and imported.machine_typed_name.name) .. ")")

        build_iron_plate_demand(solution)
    end,
}

-- A real YAFC 2.19 export of a single uf6 fluid. Its link goods uses the newer
-- string form "!Fluid.uf6@39!normal" (separator "!", bare quality, temperature
-- suffix) rather than the older { target, quality } object. Decoded by the
-- yafc_string_form fixture.
local YAFC_UF6_SAMPLE =
[==[inR0c+YKKMrPSk0uCUhMT+Uy0jO01DPQM+Di4gIAAAD//22PQU/DMAyFf8t8jqoNOtb1hEDabdIOuyDEwUmcEs1NqjRBTFX/Oy4DiQM3P/v5e/YEJoZMIZ+vA0ELL+hMdYyWuJINW0z2MZxRM4GCrngrni051PW62W0c1UY3uGv221292WuDd7XT4vRChTYUZgUB+4Vc3IMMftKgnYA+BwyWhJhTIQXsw2WE9nWCLkYrFawOLImVbD7e71chph5ZGNjHsiA2UnIXk8/vPbTr+U1BIuMHWigiermfFzGB88xHHyiJcsijxGHJ8SDtE141mosA1LeNkrwve7/na8I/z9zUf47xROmpeLY+dNA2CuIHpeQtPSd0WWY3l1wzz7OC0aTIfEPMXw==]==]

---Importing a YAFC 2.19 string-form good reference. The link goods
---"!Fluid.uf6@39!normal" must decode to a fluid constraint named "uf6" carrying
---temperature 39 -- exercising read_ref's "!sep!" parsing and the "@temp"
---suffix split that the object form does not cover. The uf6 fluid is py-only, so
---only the parsed shape is asserted (no prototype resolution / solve). Base only.
fixtures.yafc_string_form = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        local page, err = yafc_codec.decode(YAFC_UF6_SAMPLE)
        assert(page, "uf6 string-form decode failed: " .. tostring(err and err[1]))

        local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)
        local uf6
        for _, c in ipairs(payload.constraints) do
            if c.name == "uf6" then uf6 = c end
        end
        assert(uf6, "uf6 string-form link did not decode to a constraint")
        assert(uf6.type == "fluid", "uf6 constraint should be a fluid")
        assert(uf6.minimum_temperature == 39 and uf6.maximum_temperature == 39,
            "uf6 string-form link lost its @39 temperature (got "
            .. tostring(uf6.minimum_temperature) .. ")")

        build_iron_plate_demand(solution)
    end,
}

---Spent-fuel (burnt_result) crediting -- the one read-side path no other
---fixture reaches. boiler_steam burns coal (no burnt_result) and every other
---fixture is electric or fuel-less, so accessor.normalize_production_line's
---fuel_burnt_result construction and report.get_total_amounts' burnt credit
---(the spent-cell counterpart to the fuel debit) are otherwise untested. A
---nuclear reactor (base game; type "reactor", so create_reactor_virtual emits
---`<run>nuclear-reactor`) burns uranium-fuel-cell, whose burnt_result is
---depleted-uranium-fuel-cell. build() asserts the normalized line credits that
---spent cell directly (so a regressed try_get_burnt_result fails loudly here,
---not as a silently-wrong total), then a lower bound forces the reactor to run
---so the read side folds the credit through report. Base game only.
fixtures.reactor_burnt_fuel = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        local recipe_name = "<run>nuclear-reactor"
        assert(storage.virtuals.recipe[recipe_name],
            "reactor virtual recipe '" .. recipe_name .. "' not registered")
        local fuel = prototypes.item["uranium-fuel-cell"]
        assert(fuel and fuel.burnt_result,
            "uranium-fuel-cell / its burnt_result is missing -- fixture assumptions broken")

        ---@type ProductionLine
        local line = {
            recipe_typed_name = tn.create_typed_name("virtual_recipe", recipe_name),
            machine_typed_name = tn.create_typed_name("machine", "nuclear-reactor"),
            module_typed_names = {},
            affected_by_beacons = {},
            fuel_typed_name = tn.create_typed_name("item", "uranium-fuel-cell"),
        }
        table.insert(solution.production_lines, line)

        -- Directly assert the non-obvious accessor wiring: a burning machine
        -- emits its fuel's burnt_result 1:1 as a dedicated normalized product.
        -- This runs pre-solve, so it pins the construction independently of the
        -- LP. (bonuses=nil: burnt_result does not depend on research.)
        local n = acc.normalize_production_line(line, nil)
        assert(n.fuel_ingredient and n.fuel_ingredient.name == "uranium-fuel-cell",
            "reactor fuel ingredient not normalized")
        assert(n.fuel_burnt_result
            and n.fuel_burnt_result.name == fuel.burnt_result.name,
            "spent fuel (burnt_result) not credited as a normalized product")

        -- Lower-bound the reactor recipe so the LP actually runs it (pulling
        -- the fuel and emitting the spent cell), driving the report burnt-credit
        -- fold under check_read_side.
        ---@type Constraint
        local constraint = {
            type = "virtual_recipe",
            name = recipe_name,
            quality = "normal",
            limit_type = "lower",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Spent-fluid (spent_fluid, Factorio 2.1.9) crediting -- the fluid counterpart of
---reactor_burnt_fuel above. Needs data_test.lua's fs-test-fes-spent-fluid machine
---and fs-test-spent-fluid residue fluid, which only exist on a 2.1+ engine
---(data_test.lua gates the machine on SUPPORTS_CATEGORIES_ARRAY -- setting
---FluidEnergySource::output_fluid_box / ::spent_fluid, both new in 2.1.9, on a 2.0
---engine is unsafe) -- so this fixture SKIPs itself via skip_if on a 2.0 engine
---instead of erroring. build() asserts the normalized line credits the spent fluid
---directly (so a regressed try_get_spent_fluid fails loudly here, not as a
---silently-wrong total), then a lower bound forces the machine to run so the read
---side folds the credit through report.
fixtures.spent_fluid = {
    requires = {},
    skip_if = function()
        if not prototypes.entity["fs-test-fes-spent-fluid"] then
            return "needs Factorio 2.1+ (fs-test-fes-spent-fluid missing -- "
                .. "data_test.lua gates it on SUPPORTS_CATEGORIES_ARRAY)"
        end
        return nil
    end,
    ---@param solution Solution
    build = function(solution)
        assert(prototypes.entity["fs-test-fes-spent-fluid"],
            "fs-test-fes-spent-fluid machine missing -- fixture assumptions broken")
        assert(prototypes.fluid["fs-test-spent-fluid"],
            "fs-test-spent-fluid residue fluid missing -- fixture assumptions broken")

        ---@type ProductionLine
        local line = {
            recipe_typed_name = tn.create_typed_name("recipe", "fs-test-machine-recipe"),
            machine_typed_name = tn.create_typed_name("machine", "fs-test-fes-spent-fluid"),
            module_typed_names = {},
            affected_by_beacons = {},
            fuel_typed_name = tn.create_typed_name("fluid", "fs-test-fuel-gas"),
        }
        table.insert(solution.production_lines, line)

        -- Directly assert the non-obvious accessor wiring: a fluid-fuel-burning
        -- machine with an output_fluid_box emits its spent_fluid 1:1 (scaled by
        -- SpentFluidSpecification.amount) at its emitted temperature as a
        -- dedicated normalized product. This runs pre-solve, so it pins the
        -- construction independently of the LP.
        local n = acc.normalize_production_line(line, nil)
        assert(n.fuel_ingredient and n.fuel_ingredient.name == "fs-test-fuel-gas",
            "fes-spent-fluid fuel ingredient not normalized")
        assert(n.fuel_spent_fluid
            and n.fuel_spent_fluid.name == "fs-test-spent-fluid"
            and n.fuel_spent_fluid.minimum_temperature == 90
            and n.fuel_spent_fluid.maximum_temperature == 90,
            "spent fluid (spent_fluid) not credited as a normalized product")

        -- Lower-bound the recipe so the LP actually runs it (pulling the fuel and
        -- emitting the spent fluid), driving the report spent-fluid credit fold
        -- under check_read_side.
        ---@type Constraint
        local constraint = {
            type = "recipe",
            name = "fs-test-machine-recipe",
            quality = "normal",
            limit_type = "lower",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Cascade staged rescue end-to-end through the incremental solver
---(manage/pre_solve.lua + solver/cascade.lua). Plant the data_test
---bootstrap-trapped catalyst loop
----- two recipes forming a copper-plate <-> iron-gear-wheel cycle whose entry
---recipe is gated behind a large priced raw (a: copper + 2000 iron-plate -> gear,
---b: gear -> 2 copper) -- and demand copper-plate. Neither cycle material can be
---produced from zero and the 2000-iron real chain costs more than the shortage
---penalty, so a flat baseline fabricates a cycle material via |shortage_source|
---(an AVOIDABLE cheat). The shipped path drives this across ticks: the un-gated
---baseline leaves the cheat, then the cascade's staged rescue (Vp / Vf) drives
---the cycle import to zero by running the placed loop on imported iron. The
---launcher polls state() until "finished" (which now spans the baseline + the
---cascade's stage solves), then calls check_catalyst_reclassify to assert the
---cascade settled at zero cheat with the loop running -- a bare "finished" would
---also pass for a clean solve. Needs the data_test.lua synthetic recipes (always
---present in a dev checkout); build() asserts them so a missing one surfaces as
---ERROR, not a silently-degraded solve.
fixtures.catalyst_reclassify = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        -- This fixture validates the (now UI-hidden) cascade staged rescue, so
        -- pin its dispatchable norm; the default "legacy" runs no cascade.
        solution.solver_norm = "cascade"
        assert(prototypes.recipe["fs-test-catalyst-a"] and prototypes.recipe["fs-test-catalyst-b"]
            and prototypes.recipe["fs-test-catalyst-c"],
            "fs-test-catalyst-a/-b/-c recipes missing -- data_test.lua not loaded?")

        -- The catalyst loop (a + b) plus the conversion c that ships a cycle
        -- material out as a terminal product (copper-cable). The target is the
        -- terminal, so the cheat lands on a cycle INTERMEDIATE (iron-gear-wheel),
        -- which a constrained-material no-final_sink change does not suppress --
        -- constraining a cycle material directly stopped cheating (it ran the loop
        -- and dumped instead). See tests/cases/lp_two_pass_reclassify.lua.
        for _, recipe in ipairs({ "fs-test-catalyst-a", "fs-test-catalyst-b", "fs-test-catalyst-c" }) do
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-catalyst-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        -- Demand 1 copper-cable (the terminal). Making it needs copper-plate from
        -- the cycle, whose only entry burns 2000 iron-plate -- costlier than the
        -- shortage penalty -- so the baseline fabricates a cycle material and the
        -- cascade's staged rescue has an import to drive to zero.
        ---@type Constraint
        local constraint = {
            type = "item",
            name = "copper-cable",
            quality = "normal",
            limit_type = "equal",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Cascade Vp stage end-to-end through the incremental solver (manage/pre_solve.lua
---M.cascade_step + solver/cascade.lua). Plant the data_test producible-import loop
----- make: 2000 stone -> 1 electronic-circuit; use: 1 electronic-circuit -> 1
---iron-gear-wheel -- and demand iron-gear-wheel. electronic-circuit is an
---intermediate the un-gated baseline imports through the cheaper |shortage_source|
---(running `make` costs 2000 stone > the 1024 penalty), but it is unambiguously
---producible (a single non-cyclic producer from a seedable raw), so the cascade's
---Vp stage fires, drives the import to zero, and runs the chain on stone makeup.
---The launcher polls state() until "finished" (now spanning baseline + cascade
---stage solves), then calls check_cascade_vp -- a bare "finished" also passes for
---the importing baseline, so the check asserts Vp fired and the import is gone.
---Needs the data_test.lua synthetic recipes (always present in a dev checkout);
---build() asserts them so a missing one surfaces as ERROR, not a degraded solve.
fixtures.cascade_vp = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        -- Validates the (now UI-hidden) cascade Vp stage; pin its norm.
        solution.solver_norm = "cascade"
        assert(prototypes.recipe["fs-test-vp-make"] and prototypes.recipe["fs-test-vp-use"],
            "fs-test-vp-make/-use recipes missing -- data_test.lua not loaded?")

        for _, recipe in ipairs({ "fs-test-vp-make", "fs-test-vp-use" }) do
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-vp-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "iron-gear-wheel",
            quality = "normal",
            limit_type = "equal",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Cascade Vc stage end-to-end through the incremental solver (manage/pre_solve.lua
---M.cascade_step + solver/cascade.lua). Plant the data_test consumable-overflow
---loop -- make: 1 stone -> 1 iron-gear-wheel + 1 copper-cable; useB: 1 copper-cable
----> 1 wood -- and demand iron-gear-wheel. copper-cable is a forced byproduct the
---un-gated baseline dumps through |surplus_sink| (running useB costs an extra
---recipe tie-break), but it is CONSUMABLE (useB absorbs it), so the cascade's Vc
---stage prices its dump and re-solves -- useB runs and the copper-cable dump is
---gone. The launcher polls state() until "finished" (now spanning baseline +
---cascade stage solves), then calls check_cascade_vc -- a bare "finished" also
---passes for the dumping baseline, so the check asserts Vc fired and the dump is
---gone. Needs the data_test.lua synthetic recipes (always present in a dev
---checkout); build() asserts them so a missing one surfaces as ERROR.
fixtures.cascade_vc = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        -- Validates the (now UI-hidden) cascade Vc stage; pin its norm.
        solution.solver_norm = "cascade"
        assert(prototypes.recipe["fs-test-vc-make"] and prototypes.recipe["fs-test-vc-useb"],
            "fs-test-vc-make/-useb recipes missing -- data_test.lua not loaded?")

        for _, recipe in ipairs({ "fs-test-vc-make", "fs-test-vc-useb" }) do
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-vc-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "iron-gear-wheel",
            quality = "normal",
            limit_type = "equal",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Target rescue end-to-end through the incremental solver (manage/pre_solve.lua
---M.target_rescue_step + create_problem's target_only_objective/target_budget).
---Plant the data_test collapse loop -- boot: nothing -> copper, a: copper ->
---gear + 3000 stone, b: stone -> copper -- and demand 1 gear/s. Meeting the
---target forces ~3000 units/s of penalised surplus (~2.9x target_cost), so the
---baseline LP rationally abandons it (the all-zero tier-1 collapse: every
---recipe parked, elastic = 1). The shipped path must then run the rescue
---across ticks: stage 1 (target-only objective -> T_min = 0), then re-solve
---with the sum(elastic) <= budget row, then hand the rescued baseline to the
---observe-price machine. The launcher polls state() until "finished" and calls
---check_target_rescue -- a bare "finished" would also pass for the collapsed
---all-zero answer, so the check asserts the rescue state, the met target, and
---the running loop.
---L2 mode compression (manage/pre_solve.lua M.l2_compress_step): the "balanced"
---norm spreads one material's import across its temperature-window siblings, and
---the post-solve compression must fold that spread back to one channel per
---(base, kind) group. The in-game shape: a boiler (steam@165) and a heat
---exchanger (steam@500) both bridge into the steam turbine's acceptance range,
---and recipe caps starve the producers below the turbine's demand, so the
---shortfall must import -- the L2 quad then splits it across the sibling steam
---windows (the same fixture shape as tests/cases/lp_mode_compress.lua's
---end-to-end case, on real prototypes and the real solve pump). The heat
---exchanger's <heat> and the boilers' water are consumed-only (free
---|initial_source| ports), so the steam siblings carry the only violations.
---Asserted by check_l2_compress after the pump settles. Base game only.
fixtures.l2_compress = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        -- The compression only runs on the "balanced" norm's QP solve.
        solution.solver_norm = "l2"

        local boiler_recipe = "<run>boiler:water"
        local hx_recipe = "<run>heat-exchanger:water"
        local turbine_recipe = "<run>steam-turbine"
        for _, recipe_name in ipairs({ boiler_recipe, hx_recipe, turbine_recipe }) do
            assert(storage.virtuals.recipe[recipe_name],
                "virtual recipe '" .. recipe_name .. "' not registered")
        end

        ---@type ProductionLine[]
        local lines = {
            {
                recipe_typed_name = tn.create_typed_name("virtual_recipe", boiler_recipe),
                machine_typed_name = tn.create_typed_name("machine", "boiler"),
                module_typed_names = {},
                affected_by_beacons = {},
                fuel_typed_name = tn.create_typed_name("item", "coal"),
            },
            {
                recipe_typed_name = tn.create_typed_name("virtual_recipe", hx_recipe),
                machine_typed_name = tn.create_typed_name("machine", "heat-exchanger"),
                module_typed_names = {},
                affected_by_beacons = {},
                -- A heat machine burns the <heat> virtual material as its fuel
                -- (is_use_fuel is true for it, so the line must carry one).
                fuel_typed_name = tn.create_typed_name("virtual_material", "<heat>"),
            },
            {
                recipe_typed_name = tn.create_typed_name("virtual_recipe", turbine_recipe),
                machine_typed_name = tn.create_typed_name("machine", "steam-turbine"),
                module_typed_names = {},
                affected_by_beacons = {},
                -- A generator consumes its working fluid AS its fuel: the line
                -- must carry the machine's fixed fluid fuel (steam over the
                -- turbine's acceptance range), derived like save.new_production_line.
                fuel_typed_name = assert(
                    acc.try_get_fixed_fuel(prototypes.entity["steam-turbine"]),
                    "steam-turbine has no fixed fluid fuel"),
            },
        }
        for _, line in ipairs(lines) do
            table.insert(solution.production_lines, line)
        end

        -- Recipe-variable bounds (the boiler_steam pattern, independent of the
        -- exact steam rates): cap both producers well below one turbine's
        -- steam draw, and force the turbine to run, so the steam shortfall has
        -- to import through the violation escapes.
        ---@type Constraint[]
        local constraints = {
            { type = "virtual_recipe", name = boiler_recipe, quality = "normal",
                limit_type = "upper", limit_amount_per_second = 0.2 },
            { type = "virtual_recipe", name = hx_recipe, quality = "normal",
                limit_type = "upper", limit_amount_per_second = 0.2 },
            { type = "virtual_recipe", name = turbine_recipe, quality = "normal",
                limit_type = "lower", limit_amount_per_second = 1 },
        }
        for _, constraint in ipairs(constraints) do
            table.insert(solution.constraints, constraint)
        end
    end,
}

fixtures.target_rescue = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        assert(prototypes.recipe["fs-test-collapse-a"] and prototypes.recipe["fs-test-collapse-b"]
            and prototypes.recipe["fs-test-collapse-boot"],
            "fs-test-collapse-* recipes missing -- data_test.lua not loaded?")

        for _, recipe in ipairs({ "fs-test-collapse-boot", "fs-test-collapse-a", "fs-test-collapse-b" }) do
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-collapse-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "iron-gear-wheel",
            quality = "normal",
            limit_type = "equal",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---Essential-set norm end-to-end through the incremental solver
---(manage/pre_solve.lua essential_gate / M.essential_step +
---solver/essential_set.lua). The line set is catalyst_reclassify's -- the
---copper-plate <-> iron-gear-wheel loop whose entry burns 2000 iron-plate
---(a: copper + 2000 iron -> gear, b: gear -> 2 copper) plus the conversion c
---to the terminal copper-cable -- because it separates this norm from every
---flat-priced one. The loop gains a copper-plate per turn, so no potential
---prices either cycle material: the classification finds both DERIVED, and the
---norm builds neither an import hatch. The plan therefore runs the loop on
---imported iron (a legitimate raw), where "legacy" imports iron-gear-wheel and
---leaves recipe a idle (the 2000-iron chain costs more than the flat shortage
---tier). Same shape as the headless tests/cases/lp_essential_state_machine.lua
---"a derived material has no import hatch" case, on real prototypes and the
---real on_tick pump: plain build -> classification job -> shaped rebuild ->
---solve. Asserted by check_essential_norm after the pump settles. Base game
---only (data_test.lua).
fixtures.essential_norm = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        solution.solver_norm = "essential"
        assert(prototypes.recipe["fs-test-catalyst-a"] and prototypes.recipe["fs-test-catalyst-b"]
            and prototypes.recipe["fs-test-catalyst-c"],
            "fs-test-catalyst-a/-b/-c recipes missing -- data_test.lua not loaded?")

        for _, recipe in ipairs({ "fs-test-catalyst-a", "fs-test-catalyst-b", "fs-test-catalyst-c" }) do
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-catalyst-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "copper-cable",
            quality = "normal",
            limit_type = "equal",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
    end,
}

---The "allowed surplus" marker end-to-end (Solution.surplus_allowed): the
---fs-test-surplus-* pair, where using the by-product up takes hundreds of
---machines, with that by-product marked through save.set_surplus_allowed. The
---pump settles the marked plan first and then, by itself, the plan without the
---marker it is compared with. Asserted by check_surplus_allowed. Base game only
---(data_test.lua).
fixtures.surplus_allowed = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        for _, recipe in ipairs({ "fs-test-surplus-make", "fs-test-surplus-use" }) do
            assert(prototypes.recipe[recipe], recipe .. " missing -- data_test.lua not loaded?")
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-surplus-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "iron-gear-wheel",
            quality = "normal",
            limit_type = "equal",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
        save.set_surplus_allowed(solution, tn.create_typed_name("item", "copper-plate"), true)
    end,
}

---The "allowed purchases" marker end-to-end (Solution.purchase_allowed): the
---fs-test-purchase-* chain, whose second and third line stand still until the
---copper they need is allowed to be bought. Asserted by check_purchase_allowed.
---On the essential norm: legacy runs all three lines without the marker as well.
---Base game only (data_test.lua).
fixtures.purchase_allowed = {
    requires = {},
    ---@param solution Solution
    build = function(solution)
        for i = 1, 3 do
            local recipe = "fs-test-purchase-" .. i
            assert(prototypes.recipe[recipe], recipe .. " missing -- data_test.lua not loaded?")
            ---@type ProductionLine
            local line = {
                recipe_typed_name = tn.create_typed_name("recipe", recipe),
                machine_typed_name = tn.create_typed_name("machine", "fs-test-purchase-machine"),
                module_typed_names = {},
                affected_by_beacons = {},
            }
            table.insert(solution.production_lines, line)
        end

        ---@type Constraint
        local constraint = {
            type = "item",
            name = "iron-ore",
            quality = "normal",
            limit_type = "lower",
            limit_amount_per_second = 1,
        }
        table.insert(solution.constraints, constraint)
        solution.solver_norm = "essential"
        save.set_purchase_allowed(solution, tn.create_typed_name("item", "copper-plate"), true)
    end,
}

---RCON entry point: clear any prior solution, build the named fixture, and hand
---it to the pump. Returns a status string the launcher reads via rcon.print --
---"OK: <solution name>", "SKIP: <detail>" (a required mod isn't loaded), or
---"ERROR: <detail>".
---@param fixture_name string
---@return string
function M.setup(fixture_name)
    local fixture = fixtures[fixture_name]
    if not fixture then
        return "ERROR: unknown fixture '" .. tostring(fixture_name) .. "'"
    end

    -- Guard: a fixture that reads prototypes from a mod which isn't loaded is
    -- skipped, not failed, so narrowing the mod set (smoke_rcon.ps1 -Mods) trims
    -- coverage instead of going red.
    for _, mod_name in ipairs(fixture.requires) do
        if not script.active_mods[mod_name] then
            return "SKIP: fixture '" .. fixture_name .. "' requires mod '" .. mod_name .. "' (not loaded)"
        end
    end

    -- Guard: a fixture that depends on an ENGINE version rather than a mod (e.g.
    -- data_test.lua prototypes gated on SUPPORTS_CATEGORIES_ARRAY, present only on
    -- Factorio 2.1+) declares an optional skip_if predicate instead of a fake mod
    -- name. Same SKIP-not-FAIL contract as the requires loop above.
    if fixture.skip_if then
        local reason = fixture.skip_if()
        if reason then
            return "SKIP: fixture '" .. fixture_name .. "' " .. reason
        end
    end

    save.init_force_data(FORCE_INDEX)
    local solutions = storage.forces[FORCE_INDEX].solutions

    -- One solution at a time: clear the previous fixture so successive setups in
    -- the same boot do not pile up and find_the_need_for_solve has exactly one
    -- candidate to converge.
    for name in pairs(solutions) do
        solutions[name] = nil
    end

    local solution_name = save.new_solution(solutions, "smoke_rcon")
    local solution = assert(solutions[solution_name])
    -- The fixtures pin what the gated solver does with their line sets (and
    -- most predate the per-solution norm), so that is what they run under
    -- unless build() picks another. A new solution's own default is what the
    -- save / load cases run under (M.saveload_arm leaves it alone).
    solution.solver_norm = "legacy"

    local ok, err = pcall(fixture.build, solution)
    if not ok then
        return "ERROR: fixture '" .. fixture_name .. "' raised: " .. tostring(err)
    end

    solution.solver_state = "ready"
    log.info("setup fixture=%s solution=%s", fixture_name, solution_name)
    return "OK: " .. solution_name
end

---RCON entry point: report the current solver_state of the single smoke
---solution as a string. The launcher polls this until it reads a terminal
---value ("finished" / "unfinished" / "singular" / "unbounded" / "unfeasible") or an ERROR.
---@return string
function M.state()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    if not solutions then
        return "ERROR: no force data"
    end
    local _, solution = next(solutions)
    if not solution then
        return "ERROR: no solution"
    end
    return tostring(solution.solver_state)
end

---RCON entry point: exercise the read-side total helpers against the current
---solution, the path that crashed in the 0.3.13 report. report.get_total_* take
---the force-scoped ResearchBonuses directly (no player needed), so they run
---headless here. Returns "OK" or "ERROR: <detail>"; the launcher calls this once
---a fixture has converged and folds the result into the verdict.
---@return string
function M.check_read_side()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end

    local bonuses = force_data.research_bonuses
    local ok, err = pcall(function()
        report.get_total_amounts(bonuses, solution)
        report.get_total_power(bonuses, solution)
        report.get_total_pollution(bonuses, solution)
    end)
    if not ok then
        return "ERROR: read-side raised: " .. tostring(err)
    end
    return "OK"
end

---RCON entry point: assert the cascade resolved the catalyst loop by FABRICATION.
---The launcher calls this after the catalyst_reclassify fixture converges (a bare
---"finished" can't tell a cascaded solve from an importing one). The un-gated
---baseline imports the cheaper of the cycle materials (gear / copper) via
---|shortage_source| instead of running the placed loop. The cascade's staged
---rescue (the Vp producible-import / Vf makeup-import stages) drives that import
---to zero: it runs the full copper<->gear loop on imported IRON (legitimate raw
---makeup), so the cycle material is fabricated rather than outsourced. (This is
---the inverse of the retired observer, which cheap-IMPORTED the cycle material.)
---Asserts (a) "finished", (b) the cascade settled (cascade.phase == "done"), (c)
---no residual import / target-relaxation cheat (|shortage_source| / |elastic| all
---~0 -- the cycle material is made, not outsourced; the iron it is made from is
---|initial_source| makeup and not counted), and (d) the placed loop recipes
---actually run. Returns "OK" or "ERROR: <detail>".
---@return string
function M.check_catalyst_reclassify()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    if solution.solver_state ~= "finished" then
        return "ERROR: solver_state is " .. tostring(solution.solver_state) .. ", not finished"
    end

    -- The shipped path runs the cascade (soft-gate-free baseline + the staged
    -- rescue). Prove the cascade ran to completion: the state exists and settled
    -- at its "done" sentinel.
    local cc = solution.cascade
    if not cc then
        return "ERROR: cascade state nil -- the cascade machine never started"
    end
    if cc.phase ~= "done" then
        return "ERROR: cascade phase is " .. tostring(cc.phase) .. ", not done (cascade did not settle)"
    end

    -- A rescue stage must have ACTUALLY FIRED. The cycle import is a producible /
    -- makeup import, so the Vp or Vf tier drives it to zero (which member of the
    -- copper<->gear 2-cycle becomes the makeup decides Vp vs Vf -- see
    -- solver/cascade.lua and tests/cases/lp_cascade.lua -- so accept either). A
    -- bare "done" with no fired stage would mean the baseline never cheated and
    -- the whole rescue was a no-op -- the opposite of what this fixture pins.
    if cc.vp_rescued ~= 1 and cc.vf_rescued ~= 1 then
        return "ERROR: no rescue stage fired (vp_rescued=" .. tostring(cc.vp_rescued) ..
            ", vf_rescued=" .. tostring(cc.vf_rescued) ..
            ") -- the staged rescue did not fabricate the cycle import"
    end

    -- No residual cheat: the producible cycle material is fabricated, not
    -- outsourced. (The iron it is made from leaves as |initial_source| makeup,
    -- which is legitimate and not counted here.)
    local x = solution.raw_variables and solution.raw_variables.x or {}
    local primals = solution.problem and solution.problem.primals or {}
    local cheat = 0
    for k, v in pairs(x) do
        local p = primals[k]
        if math.abs(v) > 1e-6 and p and (p.kind == "shortage_source" or p.kind == "elastic") then
            cheat = cheat + math.abs(v)
        end
    end
    if cheat > 1e-3 then
        return "ERROR: residual cheat " .. string.format("%.4f", cheat) ..
            " -- the producible cycle material was outsourced, not fabricated"
    end

    -- The placed loop must actually RUN (fabrication), not resolve to pure import.
    -- A bare "finished" with zero cheat could in principle be a degenerate park;
    -- requiring both halves of the cycle active proves the cascade ran the loop.
    local a = x["recipe/fs-test-catalyst-a/normal"] or 0
    local b = x["recipe/fs-test-catalyst-b/normal"] or 0
    if a <= 1e-3 or b <= 1e-3 then
        return "ERROR: loop idle (a=" .. string.format("%.4f", a) ..
            ", b=" .. string.format("%.4f", b) .. ") -- the cascade did not fabricate the cycle"
    end

    return "OK"
end

---RCON entry point: report the settled cascade's per-tier outcome flags for the
---current solution as a flat string (informational, not a verdict). The launcher
---appends it to the cascade fixtures' detail line so a run shows which stages
---fired without re-deriving it from raw_variables. -1 = the tier ran but was
---rejected/no-op, 1 = fired, nil = the tier was never reached.
---@return string
function M.cascade_summary()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    local cc = solution.cascade
    if not cc then
        return "cascade=nil"
    end
    return string.format("phase=%s vp=%s vf=%s vc=%s polish=%s relay=%s solves=%s",
        tostring(cc.phase), tostring(cc.vp_rescued), tostring(cc.vf_rescued),
        tostring(cc.vc_rescued), tostring(cc.polish), tostring(cc.relay), tostring(cc.solves))
end

---RCON entry point: assert the cascade's Vp stage fabricated the producible
---import. The launcher calls this after the cascade_vp fixture converges -- a bare
---"finished" can't tell the Vp-rescued answer from the importing baseline.
---Asserts (a) "finished", (b) the cascade settled (cascade.phase == "done") with
---the Vp tier fired (cascade.vp_rescued == 1 -- this is the discriminator: the
---catalyst 2-cycle lands in Vf, this non-cyclic producer lands in Vp), (c) no
---residual import cheat (|shortage_source| / |elastic| ~0 -- electronic-circuit is
---made, not outsourced; the stone it is made from is |initial_source| makeup and
---not counted), and (d) both placed recipes actually run. Returns "OK" or
---"ERROR: <detail>".
---@return string
function M.check_cascade_vp()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    if solution.solver_state ~= "finished" then
        return "ERROR: solver_state is " .. tostring(solution.solver_state) .. ", not finished"
    end

    local cc = solution.cascade
    if not cc then
        return "ERROR: cascade state nil -- the cascade machine never started"
    end
    if cc.phase ~= "done" then
        return "ERROR: cascade phase is " .. tostring(cc.phase) .. ", not done (cascade did not settle)"
    end
    if cc.vp_rescued ~= 1 then
        return "ERROR: Vp stage did not fire (vp_rescued=" .. tostring(cc.vp_rescued) ..
            ", vf_rescued=" .. tostring(cc.vf_rescued) ..
            ") -- the producible import was not fabricated by the Vp tier"
    end

    -- No residual cheat: electronic-circuit is fabricated, not outsourced. (The
    -- stone it is made from leaves as |initial_source| makeup, not counted here.)
    local x = solution.raw_variables and solution.raw_variables.x or {}
    local primals = solution.problem and solution.problem.primals or {}
    local cheat = 0
    for k, v in pairs(x) do
        local p = primals[k]
        if math.abs(v) > 1e-6 and p and (p.kind == "shortage_source" or p.kind == "elastic") then
            cheat = cheat + math.abs(v)
        end
    end
    if cheat > 1e-3 then
        return "ERROR: residual cheat " .. string.format("%.4f", cheat) ..
            " -- the producible import was outsourced, not fabricated"
    end

    -- Both placed recipes must actually RUN (fabrication), not resolve to import.
    local make = x["recipe/fs-test-vp-make/normal"] or 0
    local use = x["recipe/fs-test-vp-use/normal"] or 0
    if make <= 1e-3 or use <= 1e-3 then
        return "ERROR: chain idle (make=" .. string.format("%.4f", make) ..
            ", use=" .. string.format("%.4f", use) .. ") -- the Vp stage did not run the chain"
    end

    return "OK"
end

---RCON entry point: assert the cascade's Vc stage consumed the consumable
---overflow. The launcher calls this after the cascade_vc fixture converges -- a
---bare "finished" can't tell the Vc-rescued answer from the dumping baseline.
---Asserts (a) "finished", (b) the cascade settled (cascade.phase == "done") with
---the Vc tier fired (cascade.vc_rescued == 1 -- the discriminator: cascade only
---sets it when the priced consumable dump drops past the trigger, i.e. the
---copper-cable dump was actually driven down), and (c) BOTH placed recipes run --
---make (the forced byproduct source) and useB (the consumer the Vc stage forced
---on). Returns "OK" or "ERROR: <detail>".
---@return string
function M.check_cascade_vc()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    if solution.solver_state ~= "finished" then
        return "ERROR: solver_state is " .. tostring(solution.solver_state) .. ", not finished"
    end

    local cc = solution.cascade
    if not cc then
        return "ERROR: cascade state nil -- the cascade machine never started"
    end
    if cc.phase ~= "done" then
        return "ERROR: cascade phase is " .. tostring(cc.phase) .. ", not done (cascade did not settle)"
    end
    if cc.vc_rescued ~= 1 then
        return "ERROR: Vc stage did not fire (vc_rescued=" .. tostring(cc.vc_rescued) ..
            ") -- the consumable overflow was dumped, not consumed"
    end

    -- Both placed recipes must run: make forces the byproduct, useB consumes it.
    -- useB running is the proof the Vc stage actually shifted the dump into
    -- consumption rather than merely re-pricing it.
    local x = solution.raw_variables and solution.raw_variables.x or {}
    local make = x["recipe/fs-test-vc-make/normal"] or 0
    local useb = x["recipe/fs-test-vc-useb/normal"] or 0
    if make <= 1e-3 then
        return "ERROR: make idle (" .. string.format("%.4f", make) .. ") -- no byproduct produced"
    end
    if useb <= 1e-3 then
        return "ERROR: useB idle (" .. string.format("%.4f", useb) ..
            ") -- the consumable overflow was not consumed by the Vc stage"
    end

    return "OK"
end

---RCON entry point: assert the target rescue resolved the tier-1 collapse. The
---launcher calls this after the target_rescue fixture converges -- a bare
---"finished" can't tell the rescued answer from the collapsed all-zero one (the
---collapse IS a finished solve). Asserts (a) "finished", (b) the rescue state
---settled at "done" WITH a locked budget (a clean solve parks the sentinel with
---no budget, so the budget is the proof the rescue actually fired), (c) the
---target is met (elastic ~0 -- without the rescue it reads 1), and (d) the
---collapse loop actually runs and pays its surplus instead of parking.
---Returns "OK" or "ERROR: <detail>".
---@return string
function M.check_target_rescue()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    if solution.solver_state ~= "finished" then
        return "ERROR: solver_state is " .. tostring(solution.solver_state) .. ", not finished"
    end

    local rescue = solution.target_rescue
    if not rescue then
        return "ERROR: target_rescue state nil -- the rescue machine never started"
    end
    if rescue.phase ~= "done" then
        return "ERROR: target_rescue phase is " .. tostring(rescue.phase) .. ", not done"
    end
    if not rescue.budget then
        return "ERROR: target_rescue.budget nil -- the baseline never collapsed or stage 1 found no headroom"
    end

    local x = solution.raw_variables and solution.raw_variables.x or {}
    local primals = solution.problem and solution.problem.primals or {}
    local elastic, surplus = 0, 0
    for k, v in pairs(x) do
        local p = primals[k]
        if p and p.kind == "elastic" then elastic = elastic + math.abs(v) end
        if p and p.kind == "surplus_sink" then surplus = surplus + math.abs(v) end
    end
    if elastic > 1e-3 then
        return "ERROR: target still relaxed by " .. string.format("%.4f", elastic)
    end
    -- x is the MACHINE count (1 gear/s on a crafting_speed-0.75 machine reads
    -- 4/3), so don't pin an exact value here -- the met target is already
    -- proven exactly by the elastic check above; this asserts the loop recipe
    -- actually runs rather than the answer degenerating to pure import.
    local gear = x["recipe/fs-test-collapse-a/normal"] or 0
    if gear < 0.1 then
        return "ERROR: collapse loop not running (recipe a at " .. string.format("%.4f", gear) .. ")"
    end
    if surplus <= 1024 then
        return "ERROR: surplus " .. string.format("%.1f", surplus) ..
            " -- the >1024-unit violation bill is not being carried"
    end

    return "OK"
end

---RCON entry point: assert the l2_compress fixture actually exercised the L2
---mode compression -- the fold fired (channels were excluded), the compressed
---problem really lacks them, the state machine settled, and the turbine's
---lower bound is still met. A solve that converges WITHOUT compressing (the
---plan came back empty) is an ERROR here: the fixture exists to drive the
---fold, so an inert pass would silently drop the coverage.
---@return string
function M.check_l2_compress()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    if solution.solver_state ~= "finished" then
        return "ERROR: solver_state is " .. tostring(solution.solver_state) .. ", not finished"
    end

    local lc = solution.l2_compress
    if not lc then
        return "ERROR: l2_compress state nil -- the compression machine never started"
    end
    if lc.phase ~= "done" then
        return "ERROR: l2_compress phase is " .. tostring(lc.phase) .. ", not done"
    end
    if lc.saved ~= nil then
        return "ERROR: the held baseline was not dropped after settling"
    end
    local folded = 0
    for _ in pairs(lc.hatch or {}) do folded = folded + 1 end
    for _ in pairs(lc.sink or {}) do folded = folded + 1 end
    if folded == 0 then
        return "ERROR: the compression never fired (no channel folded) -- the fixture is inert"
    end

    -- The compressed problem must really lack the folded channels.
    local primals = solution.problem and solution.problem.primals or {}
    for _, p in pairs(primals) do
        if p.kind == "shortage_source" and lc.hatch and lc.hatch[p.material] then
            return "ERROR: folded import channel still present: " .. p.key
        end
        if p.kind == "surplus_sink" and lc.sink and lc.sink[p.material] then
            return "ERROR: folded dump channel still present: " .. p.key
        end
    end

    -- The turbine's lower bound survived the fold (the target lock's job).
    local x = solution.raw_variables and solution.raw_variables.x or {}
    local elastic = 0
    for k, v in pairs(x) do
        local p = primals[k]
        if p and (p.kind == "elastic" or p.kind == "headroom") then
            elastic = elastic + math.abs(v)
        end
    end
    if elastic > 1e-3 then
        return "ERROR: constraint still relaxed by " .. string.format("%.4f", elastic)
            .. " after the fold"
    end

    return "OK: folded=" .. folded
end

---RCON entry point: assert the essential-set norm classified the line set and
---that the plan follows the classification. The launcher calls this after the
---essential_norm fixture converges -- a bare "finished" can't tell this norm
---from any other: "legacy" finishes the same fixture too, importing a cycle
---material. Asserts (a) "finished"; (b) the classification ran and settled (the
---state is on the solution, no job is left in flight, the result is attached);
---(c) both cycle materials came out DERIVED on the import side, so the solved
---build holds no import hatch for either; (d) no import of an intermediate and
---no relaxed target (|shortage_source| / |elastic| all ~0 -- the iron the loop
---burns is drawn as |initial_source| raw input, which is legitimate and not
---counted); and (e) all three placed recipes run, the costly entry recipe a
---included.
---Returns "OK: ..." or "ERROR: <detail>".
---@return string
function M.check_essential_norm()
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data and force_data.solutions
    local _, solution = next(solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    if solution.solver_state ~= "finished" then
        return "ERROR: solver_state is " .. tostring(solution.solver_state) .. ", not finished"
    end

    local es = solution.essential
    if not es then
        return "ERROR: no classification on the solution -- the essential pipeline never started"
    end
    if es.job then
        return "ERROR: a classification job is still in flight on a finished solve"
    end
    local sides, derived = es.sides, es.derived
    if not (sides and sides.import and sides.dump and es.shortage and es.surplus and derived) then
        return "ERROR: the finished classification carries no result"
    end

    -- Neither cycle material is a legitimate import position: the
    -- classification lists both as derived, and the solved build has no import
    -- hatch for either.
    local primals = solution.problem and solution.problem.primals or {}
    for _, item in ipairs({ "copper-plate", "iron-gear-wheel" }) do
        local key = tn.typed_name_to_variable_name(tn.create_typed_name("item", item))
        if not derived[key] then
            return "ERROR: " .. key .. " is not classified as a derived import"
        end
        for _, primal in pairs(primals) do
            if primal.kind == "shortage_source" and primal.material == key then
                return "ERROR: the solved build still holds an import hatch for " .. key
            end
        end
    end

    -- The plan: nothing in the cycle is imported and the target is met.
    local x = solution.raw_variables and solution.raw_variables.x or {}
    local cheat = 0
    for k, v in pairs(x) do
        local p = primals[k]
        if math.abs(v) > 1e-6 and p and (p.kind == "shortage_source" or p.kind == "elastic") then
            cheat = cheat + math.abs(v)
        end
    end
    if cheat > 1e-3 then
        return "ERROR: residual cheat " .. string.format("%.4f", cheat) ..
            " -- a derived cycle material was imported, or the target was relaxed"
    end

    -- ... because the loop is fabricating it: every placed recipe runs.
    local rates = {}
    for _, recipe in ipairs({ "fs-test-catalyst-a", "fs-test-catalyst-b", "fs-test-catalyst-c" }) do
        local rate = x[tn.typed_name_to_variable_name(tn.create_typed_name("recipe", recipe))] or 0
        if rate <= 1e-3 then
            return "ERROR: " .. recipe .. " idle (" .. string.format("%.4f", rate) ..
                ") -- the loop was not run"
        end
        rates[#rates + 1] = string.format("%.3f", rate)
    end

    return "OK: rows=" .. #es.structure.rows .. " work=" .. tostring(es.work) ..
        " machines=" .. table.concat(rates, "/")
end

---RCON entry point: assert the "allowed surplus" marker shrinks the plan and
---that the comparison with the plan without it reads right. The launcher calls
---this once the surplus_allowed fixture has settled; the baseline may still be in
---flight, so whatever is left of it is driven here. Asserts (a) the marker
---survives a share string; (b) both materials of the pair are offered, the
---consumed raw is not; (c) the comparison is ready, the plan without the marker
---takes hundreds of machines and the marked one a few; (d) the marked by-product
---is what changed among the products.
---Returns "OK: ..." or "ERROR: <detail>".
---@return string
function M.check_surplus_allowed()
    local force_data = storage.forces[FORCE_INDEX]
    local _, solution = next(force_data and force_data.solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    local copper = tn.create_typed_name("item", "copper-plate")

    local payloads, derr = solution_codec.decode(solution_codec.encode({ solution }))
    local carried = payloads and payloads[1].surplus_allowed
    if not (carried and #carried == 1 and tn.equals_typed_name(carried[1], copper)) then
        return "ERROR: the share string lost the marker: " .. tostring(derr and derr[1] or serpent.line(carried))
    end

    local bonuses = force_data.research_bonuses
    local offered = {}
    for _, typed_name in ipairs(report.get_made_materials(bonuses, solution)) do
        offered[#offered + 1] = typed_name.name
    end
    if table.concat(offered, " ") ~= "iron-gear-wheel copper-plate" then
        return "ERROR: offered materials are '" .. table.concat(offered, " ") .. "'"
    end

    local steps = 0
    while true do
        local baseline = pre_solve.surplus_baseline_need(solution)
        if not baseline then break end
        pre_solve.forwerd_solve(force_data, baseline)
        pre_solve.settle_surplus_baseline(baseline)
        steps = steps + 1
        if steps > 5000 then return "ERROR: the baseline did not settle" end
    end

    local comparison = report.compare_with_surplus_baseline(bonuses, solution)
    if not comparison or comparison.status ~= "ready" then
        return "ERROR: comparison is " .. tostring(comparison and comparison.status)
    end
    if not (comparison.machines_before > 100 and comparison.machines_after < 5) then
        return string.format("ERROR: machines %.4g -> %.4g", comparison.machines_before, comparison.machines_after)
    end
    local first = comparison.products[1]
    if not (first and first.is_allowed and first.typed_name.name == "copper-plate"
            and first.before == 0 and math.abs(first.after - 1) < 1e-3) then
        return "ERROR: products changed: " .. serpent.line(comparison.products)
    end
    return string.format("OK: machines %.4g -> %.4g", comparison.machines_before, comparison.machines_after)
end

---RCON entry point: assert the "allowed purchases" marker lets the waiting lines
---run and that the comparison with the plan without it reads right. The launcher
---calls this once the purchase_allowed fixture has settled. Asserts (a) the
---marker survives a share string; (b) what a line makes and a line takes is
---offered, the raw input and the end product are not; (c) all three lines run
---with the marker, one without; (d) the bought copper leads the ingredients that
---changed, and the larger plan is no warning.
---Returns "OK: ..." or "ERROR: <detail>".
---@return string
function M.check_purchase_allowed()
    local force_data = storage.forces[FORCE_INDEX]
    local _, solution = next(force_data and force_data.solutions or {})
    if not solution then
        return "ERROR: no solution"
    end
    local copper = tn.create_typed_name("item", "copper-plate")

    local payloads, derr = solution_codec.decode(solution_codec.encode({ solution }))
    local carried = payloads and payloads[1].purchase_allowed
    if not (carried and #carried == 1 and tn.equals_typed_name(carried[1], copper)) then
        return "ERROR: the share string lost the marker: " .. tostring(derr and derr[1] or serpent.line(carried))
    end

    local bonuses = force_data.research_bonuses
    local offered = {}
    for _, typed_name in ipairs(report.get_buyable_materials(bonuses, solution)) do
        offered[#offered + 1] = typed_name.name
    end
    if table.concat(offered, " ") ~= "iron-plate iron-gear-wheel copper-plate" then
        return "ERROR: offered materials are '" .. table.concat(offered, " ") .. "'"
    end

    local steps = 0
    while true do
        local baseline = pre_solve.surplus_baseline_need(solution)
        if not baseline then break end
        pre_solve.forwerd_solve(force_data, baseline)
        pre_solve.settle_surplus_baseline(baseline)
        steps = steps + 1
        if steps > 5000 then return "ERROR: the baseline did not settle" end
    end

    local comparison = report.compare_with_surplus_baseline(bonuses, solution)
    if not comparison or comparison.status ~= "ready" then
        return "ERROR: comparison is " .. tostring(comparison and comparison.status)
    end
    if not (comparison.machines_before > 1e-3
            and math.abs(comparison.machines_after / comparison.machines_before - 3) < 1e-2) then
        return string.format("ERROR: machines %.4g -> %.4g", comparison.machines_before, comparison.machines_after)
    end
    if comparison.is_larger then
        return "ERROR: lines that run now are reported as a warning"
    end
    local first = comparison.ingredients[1]
    if not (first and first.is_allowed and first.typed_name.name == "copper-plate"
            and first.before == 0 and math.abs(first.after - 1) < 1e-3) then
        return "ERROR: ingredients changed: " .. serpent.line(comparison.ingredients)
    end
    return string.format("OK: machines %.4g -> %.4g", comparison.machines_before, comparison.machines_after)
end

---RCON entry point: assert the force/prototype-global cache invariants that the
---solve path never exercises. Unlike check_read_side (per-solution report
---totals), this is solution-independent, so the launcher calls it once per boot.
---It builds the relation / group_infos caches (manage/relation.lua) and the
---machine / fuel presets (manage/preset.lua) and asserts their non-obvious
---contracts rather than merely that they don't raise:
---  * relation: an item burned as fuel registers its burnt_result as a product
---    of the consuming recipe (the spent-cell credit).
---  * preset: create_machine_presets resolves a (validated or sentinel) machine
---    for every recipe_category -- the invariant get_machine_preset asserts on
---    -- and get_fuel_preset dispatches by energy source: an item/heat/fluid
---    fuel machine yields a non-nil fuel, a fuel-less machine yields nil.
---Returns "OK" or "ERROR: <detail>". Base-game prototypes only.
---@return string
function M.check_force_caches()
    local ok, err = pcall(function()
        local rel = relation.create_relation_to_recipes(FORCE_INDEX)
        relation.create_group_infos(FORCE_INDEX, rel)

        -- relation (0): recompute_relation_dynamic runs on on_research_finished in
        -- place of a full rebuild, so it must reproduce exactly the research-
        -- dependent fields (craftable_count / enabled_recipe /
        -- virtual_recipe_researched) a full build computes. Build a second copy,
        -- recompute its dynamic half, and assert field-for-field equality.
        local rel_dyn = relation.create_relation_to_recipes(FORCE_INDEX)
        relation.recompute_relation_dynamic(rel_dyn, FORCE_INDEX)
        for name, info in pairs(rel.item) do
            assert(info.craftable_count == rel_dyn.item[name].craftable_count,
                "recompute item craftable_count mismatch: " .. name)
        end
        for name, info in pairs(rel.fluid) do
            assert(info.craftable_count == rel_dyn.fluid[name].craftable_count,
                "recompute fluid craftable_count mismatch: " .. name)
        end
        for name, info in pairs(rel.virtual_recipe) do
            assert(info.craftable_count == rel_dyn.virtual_recipe[name].craftable_count,
                "recompute virtual craftable_count mismatch: " .. name)
        end
        for name, researched in pairs(rel.virtual_recipe_researched) do
            assert(researched == rel_dyn.virtual_recipe_researched[name],
                "recompute virtual_recipe_researched mismatch: " .. name)
        end
        for name, enabled in pairs(rel.enabled_recipe) do
            assert(enabled == rel_dyn.enabled_recipe[name],
                "recompute enabled_recipe mismatch: " .. name)
        end

        -- relation (0b): apply_research_change (on_research_finished) must
        -- reproduce a full rebuild. Simulate an unlock: pick a visible recipe,
        -- disable it and full-build a base, then re-enable it and apply the unlock
        -- incrementally; assert the patched cache matches a fresh full build.
        local apply_target
        for name, recipe in pairs(game.forces[FORCE_INDEX].recipes) do
            if recipe.enabled and not recipe.hidden then
                apply_target = name
                break
            end
        end
        if apply_target then
            game.forces[FORCE_INDEX].recipes[apply_target].enabled = false
            local applied = relation.create_relation_to_recipes(FORCE_INDEX)
            local applied_groups = relation.create_group_infos(FORCE_INDEX, applied)
            game.forces[FORCE_INDEX].recipes[apply_target].enabled = true
            relation.apply_research_change(applied, applied_groups, FORCE_INDEX, { apply_target }, true)
            local full2 = relation.create_relation_to_recipes(FORCE_INDEX)
            local full2_groups = relation.create_group_infos(FORCE_INDEX, full2)
            for name, info in pairs(full2.item) do
                assert(info.craftable_count == applied.item[name].craftable_count,
                    "apply item craftable_count mismatch: " .. name .. " (unlock " .. apply_target .. ")")
            end
            for name, info in pairs(full2.fluid) do
                assert(info.craftable_count == applied.fluid[name].craftable_count,
                    "apply fluid craftable_count mismatch: " .. name)
            end
            for name, info in pairs(full2.virtual_recipe) do
                assert(info.craftable_count == applied.virtual_recipe[name].craftable_count,
                    "apply virtual craftable_count mismatch: " .. name)
            end
            for name, researched in pairs(full2.virtual_recipe_researched) do
                assert(researched == applied.virtual_recipe_researched[name],
                    "apply virtual_recipe_researched mismatch: " .. name)
            end
            -- group_infos must match a full rebuild too (the incremental group path)
            for cat, group_table in pairs(full2_groups) do
                for gname, g in pairs(group_table) do
                    local ag = applied_groups[cat][gname]
                    assert(g.hidden_count == ag.hidden_count
                        and g.researched_count == ag.researched_count
                        and g.unresearched_count == ag.unresearched_count,
                        "apply group_infos mismatch: " .. cat .. "/" .. gname)
                end
            end
        end

        -- relation (1): burnt_result registration. For any item consumed as a
        -- fuel (recipe_for_fuel non-empty) that has a burnt_result, the spent
        -- item must be registered as a product of that consumer. Base game
        -- exercises this via the nuclear-reactor virtual recipe burning
        -- uranium-fuel-cell -> depleted-uranium-fuel-cell. Generic over the mod
        -- set: any fuel-with-burnt_result that something consumes is checked.
        local checked_burnt = false
        for name, item in pairs(prototypes.item) do
            local burnt = item.burnt_result
            if burnt then
                local fuel_info = rel.item[name]
                if fuel_info and #relation.expand_fuel_consumers(rel, fuel_info) > 0 then
                    local burnt_info = rel.item[burnt.name]
                    assert(burnt_info and #burnt_info.recipe_for_burnt_result > 0,
                        "burnt_result '" .. burnt.name .. "' not registered under recipe_for_burnt_result "
                        .. "for the recipe burning '" .. name .. "'")
                    checked_burnt = true
                end
            end
        end
        log.info("check_force_caches: burnt_result path %s",
            checked_burnt and "exercised" or "absent on this mod set")

        -- preset (1): every recipe-category *combination* some real recipe
        -- actually has (storage.virtuals.recipe_categories_dictionary -- a
        -- single-category recipe's combination key is just its bare category
        -- name) resolves to a non-nil machine preset (validated craft or the
        -- unknown-entity sentinel). This is the invariant
        -- preset.get_machine_preset's assert relies on: get_machine_preset only
        -- ever looks up the querying recipe's OWN combination key, which is by
        -- construction one of this dictionary's keys -- unlike the pre-multi-
        -- category design, a bare prototypes.recipe_category entry that no real
        -- recipe actually uses is not required to resolve (and, since
        -- create_machine_presets no longer enumerates the bare category
        -- namespace, does not).
        local machine_presets = preset.create_machine_presets()
        for key in pairs(storage.virtuals.recipe_categories_dictionary) do
            assert(machine_presets[key],
                "create_machine_presets left category combination '" .. key .. "' unresolved")
        end

        -- preset (2): get_fuel_preset dispatches by energy source. Seed a
        -- synthetic player for the preset tables, then check a burner machine
        -- (boiler) yields a fuel and a fuel-less machine (electric-furnace)
        -- yields nil. Guarded on prototype presence so a stripped mod set that
        -- lacks either entity skips that leg instead of failing.
        save.init_player_data(PLAYER_INDEX)
        if prototypes.entity["boiler"] then
            local boiler_fuel = preset.get_fuel_preset(PLAYER_INDEX,
                tn.create_typed_name("machine", "boiler"))
            assert(boiler_fuel, "get_fuel_preset returned nil for a burner (boiler)")
        end
        if prototypes.entity["electric-furnace"] then
            local furnace_fuel = preset.get_fuel_preset(PLAYER_INDEX,
                tn.create_typed_name("machine", "electric-furnace"))
            assert(furnace_fuel == nil, "get_fuel_preset returned non-nil for a fuel-less machine")
        end
    end)
    if not ok then
        return "ERROR: force-cache check raised: " .. tostring(err)
    end
    return "OK"
end

---RCON entry point: assert the tick-split relation build reproduces the
---synchronous one. create_relation_to_recipes runs build + recompute_dynamic in
---one pass; the split build (build_relation_init + build_relation_step) lists the
---recipes across ticks with everything enabled=false, then tick-split finalize
---phases credit the live-enabled recipes. All variants must yield a field-for-field
---identical cache -- this is the contract the on_tick driver and the
---get_relation_to_recipes fallback rely on. Runs three: a one-shot finish; a drip
---(one advance at a time, exercising the cursor reentry); and an interleave that
---injects redundant apply_research_change calls during the finalize phases (standing
---in for a research finishing mid-build, exercising idempotency under the
---structure_ready gate). Returns "OK" or "ERROR: <detail>". Base-game prototypes only.
---@return string
function M.check_relation_split()
    local ok, err = pcall(function()
        local sync = relation.create_relation_to_recipes(FORCE_INDEX)

        -- finish_relation_build: every phase to completion in one call.
        local finished = relation.finish_relation_build(
            relation.build_relation_init(), FORCE_INDEX)

        -- One recipe per advance: the most aggressive split, a tick boundary
        -- between every recipe, which is what stresses the cursor reentry.
        local drip_state = relation.build_relation_init()
        local dripped
        repeat
            dripped = relation.advance_relation_build(drip_state, FORCE_INDEX)
        until dripped

        -- Interleave: drive a split build and, once listing is done (structure_ready),
        -- inject a redundant apply_research_change for every live-enabled recipe
        -- before each advance -- standing in for a research finishing during the
        -- tick-split finalize. The finalize phases' guarded credits must absorb these,
        -- so the result still equals the synchronous build (idempotency under
        -- interleave; mirrors save.apply_research_change's structure_ready gate, which
        -- routes a mid-finalize research to relation.apply_research_change on rel).
        local enabled = {}
        for name, recipe in pairs(game.forces[FORCE_INDEX].recipes) do
            if recipe.enabled then enabled[#enabled + 1] = name end
        end
        local il_state = relation.build_relation_init()
        local interleaved
        repeat
            if il_state.structure_ready then
                relation.apply_research_change(il_state.rel, nil, FORCE_INDEX, enabled, true)
            end
            interleaved = relation.advance_relation_build(il_state, FORCE_INDEX)
        until interleaved

        local function assert_lists_equal(label, a, b)
            assert(#a == #b, label .. " length mismatch (" .. #a .. " vs " .. #b .. ")")
            local sa, sb = {}, {}
            for i, v in ipairs(a) do sa[i] = v end
            for i, v in ipairs(b) do sb[i] = v end
            -- recipe_for_* are order-sensitive arrays; sort copies before comparing
            -- so a harness-variable pairs order is not mistaken for a real diff.
            table.sort(sa)
            table.sort(sb)
            for i = 1, #sa do
                assert(sa[i] == sb[i], label .. " element mismatch at " .. i)
            end
        end

        ---@param other RelationToRecipes
        ---@param tag string
        local function compare(other, tag)
            for kind, sync_map in pairs({ item = sync.item, fluid = sync.fluid, virtual_recipe = sync.virtual_recipe }) do
                local other_map = other[kind]
                for name, info in pairs(sync_map) do
                    local oi = other_map[name]
                    assert(info.craftable_count == oi.craftable_count,
                        tag .. " " .. kind .. " craftable_count mismatch: " .. name)
                    assert_lists_equal(tag .. " " .. kind .. " recipe_for_product " .. name,
                        info.recipe_for_product, oi.recipe_for_product)
                    assert_lists_equal(tag .. " " .. kind .. " recipe_for_ingredient " .. name,
                        info.recipe_for_ingredient, oi.recipe_for_ingredient)
                    assert_lists_equal(tag .. " " .. kind .. " recipe_for_burnt_result " .. name,
                        info.recipe_for_burnt_result, oi.recipe_for_burnt_result)
                    assert_lists_equal(tag .. " " .. kind .. " recipe_for_spent_fluid " .. name,
                        info.recipe_for_spent_fluid, oi.recipe_for_spent_fluid)
                end
            end
            for name, v in pairs(sync.enabled_recipe) do
                assert(v == other.enabled_recipe[name], tag .. " enabled_recipe mismatch: " .. name)
            end
            for name, v in pairs(sync.virtual_recipe_researched) do
                assert(v == other.virtual_recipe_researched[name], tag .. " virtual_recipe_researched mismatch: " .. name)
            end
            for name, v in pairs(sync.virtual_material_researched) do
                assert(v == other.virtual_material_researched[name], tag .. " virtual_material_researched mismatch: " .. name)
            end
        end

        compare(finished, "finish")
        compare(dripped, "drip")
        compare(interleaved, "interleave")
    end)
    if not ok then
        return "ERROR: relation-split check raised: " .. tostring(err)
    end
    return "OK"
end

---Asserts that the stored fuel follows a machine change across every fuel mode,
---the bug behind acc.reconcile_fuel_for_machine / reconcile_fluid_fuel_for_machine.
---Fluid leg: a default RANGE re-derives to the new machine's acceptance range, an
---in-range single pick survives, an out-of-range one snaps, idempotent. Cross-type
---leg: switching to a heat machine pins <heat>, to a fixed-filter fluid machine
---adopts its fluid, to an item/any-fluid machine keeps an in-list fuel or signals
---needs_preset; a void machine takes no fuel. Driven off the data_test.lua synthetic
---machines, all on the fs-test-machine category (fs-test-fes-no-scale = wide steam,
---fes-window-100-300 = steam window [100,300], fs-test-cm-heat, fs-test-cm-multi-fuel,
---fs-test-fes-any-fluid, fs-test-cm-void); guarded on presence so a stripped build
---skips instead of failing. Also exercises the persisted apply_machine_clipboard path.
---Returns "OK" or "ERROR: <detail>".
---@return string
function M.check_fuel_reconciliation()
    local wide_machine = prototypes.entity["fs-test-fes-no-scale"]
    local narrow_machine = prototypes.entity["fes-window-100-300"]
    if not (wide_machine and narrow_machine) then
        log.info("check_fuel_reconciliation: data_test machines absent, skipped")
        return "OK"
    end

    local ok, err = pcall(function()
        -- The two machines' acceptance ranges, straight from the prototype.
        local wide = acc.try_get_fixed_fuel(wide_machine)
        local narrow = acc.try_get_fixed_fuel(narrow_machine)
        assert(wide and wide.type == "fluid" and wide.name == "steam",
            "wide machine fixed fuel is not steam")
        assert(narrow and narrow.type == "fluid" and narrow.name == "steam",
            "narrow machine fixed fuel is not steam")
        -- (1) wide machine has a real range straddling the narrow window.
        assert(wide.minimum_temperature ~= wide.maximum_temperature
            and wide.minimum_temperature < 100 and wide.maximum_temperature > 300,
            "wide machine steam acceptance is not a range straddling [100,300]")
        -- (2) narrow machine is exactly the input temperature window [100,300].
        assert(narrow.minimum_temperature == 100 and narrow.maximum_temperature == 300,
            "narrow machine steam acceptance is not [100,300]")

        -- (3) the bug: a default range follows the machine change to the narrow one.
        local followed = acc.reconcile_fluid_fuel_for_machine(
            tn.create_typed_name("fluid", "steam", nil,
                wide.minimum_temperature, wide.maximum_temperature), narrow_machine)
        assert(followed.minimum_temperature == 100 and followed.maximum_temperature == 300,
            "stale range did not follow the machine change to [100,300]")

        -- (4) a deliberate in-range single pick is preserved.
        local kept = acc.reconcile_fluid_fuel_for_machine(
            tn.create_typed_name("fluid", "steam", nil, 200, 200), narrow_machine)
        assert(kept.minimum_temperature == 200 and kept.maximum_temperature == 200,
            "in-range single pick was not preserved")

        -- (5) an out-of-range single pick snaps to the machine's range.
        local snapped = acc.reconcile_fluid_fuel_for_machine(
            tn.create_typed_name("fluid", "steam", nil, 500, 500), narrow_machine)
        assert(snapped.minimum_temperature == 100 and snapped.maximum_temperature == 300,
            "out-of-range single pick did not snap to [100,300]")

        -- (6) idempotent: the machine's own range round-trips unchanged in value.
        local idem = acc.reconcile_fluid_fuel_for_machine(
            tn.create_typed_name("fluid", "steam", nil, 100, 300), narrow_machine)
        assert(idem.minimum_temperature == 100 and idem.maximum_temperature == 300,
            "reconcile is not idempotent on the machine's own range")

        -- (7) cross-type: switching between item / heat / fluid fuels in either
        -- direction updates the selection. reconcile_fuel_for_machine returns
        -- (fuel, needs_preset); the test fuels are a steam range, a coal item, and
        -- the <heat> virtual material.
        local steam_fuel = tn.create_typed_name("fluid", "steam", nil,
            wide.minimum_temperature, wide.maximum_temperature)
        local coal_fuel = prototypes.item["coal"] and tn.create_typed_name("item", "coal")
        local heat_fuel = tn.create_typed_name("virtual_material", "<heat>")

        local heat_machine = prototypes.entity["fs-test-cm-heat"]
        if heat_machine then
            for _, from in ipairs({ steam_fuel, coal_fuel }) do
                if from then
                    local f, np = acc.reconcile_fuel_for_machine(from, heat_machine)
                    assert(f and f.type == "virtual_material" and f.name == "<heat>" and not np,
                        "switch to heat machine did not pin <heat>")
                end
            end
        end

        -- fixed-filter fluid machine adopts its own fluid when fed a non-fluid fuel.
        if coal_fuel then
            local f, np = acc.reconcile_fuel_for_machine(coal_fuel, narrow_machine)
            assert(f and f.type == "fluid" and f.name == "steam"
                and f.minimum_temperature == 100 and f.maximum_temperature == 300 and not np,
                "switch from item fuel to fluid machine did not adopt steam [100,300]")
        end
        do
            local f, np = acc.reconcile_fuel_for_machine(heat_fuel, narrow_machine)
            assert(f and f.type == "fluid" and f.name == "steam" and not np,
                "switch from heat to fluid machine did not adopt the machine's fluid")
        end

        local burner = prototypes.entity["fs-test-cm-multi-fuel"]
        if burner then
            -- a fluid fuel is invalid for an item burner -> needs_preset.
            local _, np_fluid = acc.reconcile_fuel_for_machine(steam_fuel, burner)
            assert(np_fluid, "fluid fuel on an item burner did not request a preset")
            if coal_fuel then
                -- coal (chemical) is in the burner's fuel list -> kept as-is.
                local f, np = acc.reconcile_fuel_for_machine(coal_fuel, burner)
                assert(f and f.type == "item" and f.name == "coal" and not np,
                    "in-list item fuel was not kept on the burner")
            end
        end

        local anyfluid = prototypes.entity["fs-test-fes-any-fluid"]
        if anyfluid then
            -- A fuel in the machine's candidate list is kept; an item fuel is not
            -- (-> needs_preset). The any-fluid candidate set is get_any_fluid_fuels
            -- (fuel-value fluids), so sample it rather than assume a specific fluid.
            local any_fuels = acc.get_any_fluid_fuels()
            if #any_fuels > 0 then
                local sample = any_fuels[1]
                local f, np = acc.reconcile_fuel_for_machine(
                    tn.create_typed_name("fluid", sample.name), anyfluid)
                assert(f and f.type == "fluid" and f.name == sample.name and not np,
                    "in-list fluid fuel was not kept on the any-fluid machine")
            end
            if coal_fuel then
                local _, np_item = acc.reconcile_fuel_for_machine(coal_fuel, anyfluid)
                assert(np_item, "item fuel on an any-fluid machine did not request a preset")
            end
        end

        local void_machine = prototypes.entity["fs-test-cm-void"]
        if void_machine and coal_fuel then
            -- a fuel-less machine reconciles to no fuel and never needs a preset.
            local f, np = acc.reconcile_fuel_for_machine(coal_fuel, void_machine)
            assert(f == nil and not np, "void machine did not reconcile to a nil fuel")
        end

        -- (8) persisted path: a machine paste re-derives the line's fuel range.
        -- Build a line on the wide machine, snapshot it to the clipboard, then
        -- paste the narrow machine onto it and assert the fuel range followed.
        save.init_force_data(FORCE_INDEX)
        save.init_player_data(PLAYER_INDEX)
        local solutions = storage.forces[FORCE_INDEX].solutions
        local solution_name = save.new_solution(solutions, "fuel_reconcile_probe")
        local solution = solutions[solution_name]
        local recipe_tn = tn.create_typed_name("recipe", "fs-test-machine-recipe")

        save.new_production_line(PLAYER_INDEX, solution, recipe_tn)
        local line = solution.production_lines[1]
        -- Pin the line onto the wide machine with its default (range) fuel.
        line.machine_typed_name = tn.create_typed_name("machine", "fs-test-fes-no-scale")
        line.fuel_typed_name = acc.try_get_fixed_fuel(
            tn.typed_name_to_machine(line.machine_typed_name))
        assert(line.fuel_typed_name
            and line.fuel_typed_name.minimum_temperature ~= line.fuel_typed_name.maximum_temperature,
            "seeded wide-machine line fuel is not a range")

        save.set_machine_clipboard(PLAYER_INDEX, {
            machine_typed_name = tn.create_typed_name("machine", "fes-window-100-300"),
            fuel_typed_name = acc.try_get_fixed_fuel(
                tn.typed_name_to_machine(tn.create_typed_name("machine", "fes-window-100-300"))),
            substrate_tile_name = nil,
            module_typed_names = {},
            affected_by_beacons = {},
        }, "machine_fuel")
        local result = save.apply_machine_clipboard(PLAYER_INDEX, solution, 1)
        assert(result == "ok", "apply_machine_clipboard rejected the paste: " .. tostring(result))
        local pasted = solution.production_lines[1].fuel_typed_name
        assert(pasted and pasted.type == "fluid" and pasted.name == "steam"
            and pasted.minimum_temperature == 100 and pasted.maximum_temperature == 300,
            "pasted line fuel did not follow the narrow machine to [100,300]")

        solutions[solution_name] = nil -- leave no probe solution behind
    end)
    if not ok then
        return "ERROR: fuel reconciliation check raised: " .. tostring(err)
    end
    return "OK"
end

---Exercises get_fluid_fuel_temperature_variants: the fuel-temperature picker
---options for a burns_fluid=false machine. Asserts the list leads with the
---machine's acceptance-range variant, then the distinct single temperatures
---recipes produce the fluid at, clipped to the acceptance range but NOT to the
---energy-conversion cap. Driven off the data_test.lua synthetic machines
---(fs-test-fes-no-scale = wide steam [15,1000], fes-window-100-300 = [100,300],
---fs-test-fes-low-cap = wide steam acceptance with a 200C cap). Base-game steam
---has registered point temperatures at 165 (boiler) and 500 (heat exchanger).
---Guarded on presence so a stripped build skips instead of failing.
---@return string
function M.check_fluid_fuel_temperature_variants()
    local wide_machine = prototypes.entity["fs-test-fes-no-scale"]
    local narrow_machine = prototypes.entity["fes-window-100-300"]
    local lowcap_machine = prototypes.entity["fs-test-fes-low-cap"]
    if not (wide_machine and narrow_machine and lowcap_machine) then
        log.info("check_fluid_fuel_temperature_variants: data_test machines absent, skipped")
        return "OK"
    end

    -- The degenerate single temperature a variant decodes to (min == max), or
    -- nil if it is a non-degenerate range.
    local function point_of(variant)
        local tname = tn.craft_to_typed_name(variant)
        if tname.type == "fluid"
            and tname.minimum_temperature == tname.maximum_temperature then
            return tname.minimum_temperature
        end
        return nil
    end

    local function points_in(variants)
        local set = {}
        for _, v in ipairs(variants) do
            local p = point_of(v)
            if p then set[p] = true end
        end
        return set
    end

    local ok, err = pcall(function()
        -- (1) wide machine: first entry is the full acceptance range, followed by
        -- every in-range steam point. Steam's physical range is [15,1000], so both
        -- the 165 and 500 boiler/heat-exchanger points qualify.
        local wide = acc.get_fluid_fuel_temperature_variants(wide_machine)
        assert(wide and #wide >= 2, "wide machine offered no fuel-temperature choice")
        local wide_range = tn.craft_to_typed_name(wide[1])
        local acc_wide = acc.try_get_fixed_fuel(wide_machine)
        assert(wide_range.type == "fluid" and wide_range.name == "steam"
            and wide_range.minimum_temperature == acc_wide.minimum_temperature
            and wide_range.maximum_temperature == acc_wide.maximum_temperature
            and wide_range.minimum_temperature ~= wide_range.maximum_temperature,
            "wide machine's first variant is not the acceptance range")
        local wp = points_in(wide)
        assert(wp[165] and wp[500],
            "wide machine did not offer the 165 and 500 steam points")

        -- (2) narrow machine [100,300]: 165 is in range and offered; 500 is out of
        -- the acceptance range and must be clipped out.
        local narrow = acc.get_fluid_fuel_temperature_variants(narrow_machine)
        assert(narrow and #narrow >= 2, "narrow machine offered no fuel-temperature choice")
        local narrow_range = tn.craft_to_typed_name(narrow[1])
        assert(narrow_range.minimum_temperature == 100 and narrow_range.maximum_temperature == 300,
            "narrow machine's first variant is not the [100,300] acceptance range")
        local np = points_in(narrow)
        assert(np[165], "narrow machine did not offer the in-range 165 point")
        assert(not np[500], "narrow machine offered the out-of-acceptance 500 point")

        -- (3) low-cap machine: acceptance is the full [15,1000] range but the cap
        -- is 200. The 500 point is above the cap yet within acceptance, so it is
        -- still offered (clip to acceptance, not to the cap).
        local lowcap = acc.get_fluid_fuel_temperature_variants(lowcap_machine)
        assert(lowcap and #lowcap >= 2, "low-cap machine offered no fuel-temperature choice")
        local lp = points_in(lowcap)
        assert(lp[500], "low-cap machine clipped the above-cap (but in-range) 500 point")
    end)
    if not ok then
        return "ERROR: fluid fuel temperature variants check raised: " .. tostring(err)
    end
    return "OK"
end

---Exercises the engine `fixed_recipe` lock for an ordinary crafting machine (not
---a rocket-silo). Driven off the data_test 8e fixture: a lone machine
---fs-test-fixed-recipe-machine locked to fs-test-fixed-recipe-a, in category
---fs-test-fixed-cat which also holds recipe ...-b. Asserts the machine is offered
---for A only, that B has no eligible machine (uncraftable in-game), that the
---category has no general (lock-free) machine, and so never becomes a
---category-wide machine preset (unknown-entity sentinel). Guarded on presence so
---a stripped build skips instead of failing.
---@return string
function M.check_fixed_recipe_machine()
    local machine = prototypes.entity["fs-test-fixed-recipe-machine"]
    local recipe_a = prototypes.recipe["fs-test-fixed-recipe-a"]
    local recipe_b = prototypes.recipe["fs-test-fixed-recipe-b"]
    if not (machine and recipe_a and recipe_b) then
        log.info("check_fixed_recipe_machine: data_test fixtures absent, skipped")
        return "OK"
    end

    local function has_machine(list, name)
        for _, m in ipairs(list) do
            if m.name == name then return true end
        end
        return false
    end

    local ok, err = pcall(function()
        local fixed = acc.resolve_fixed_recipe(machine.fixed_recipe)
        assert(fixed and fixed.name == "fs-test-fixed-recipe-a",
            "fixture machine is not locked to recipe A")

        assert(acc.machine_allows_recipe(machine, "fs-test-fixed-recipe-a"),
            "machine_allows_recipe rejected the machine's own fixed recipe")
        assert(not acc.machine_allows_recipe(machine, "fs-test-fixed-recipe-b"),
            "machine_allows_recipe permitted a recipe outside the lock")

        local for_a = acc.get_machines_for_recipe(recipe_a)
        assert(has_machine(for_a, "fs-test-fixed-recipe-machine"),
            "fixed machine not offered for its own recipe A")

        local for_b = acc.get_machines_for_recipe(recipe_b)
        assert(not has_machine(for_b, "fs-test-fixed-recipe-machine"),
            "fixed machine wrongly offered for recipe B")
        assert(#for_b == 0,
            "recipe B should have no eligible machine, got " .. #for_b)

        assert(#acc.get_general_machines_in_category("fs-test-fixed-cat") == 0,
            "fixed-only category reported a general machine")

        local presets = preset.create_machine_presets()
        local cat_preset = presets["fs-test-fixed-cat"]
        assert(cat_preset and cat_preset.name == "unknown-entity",
            "fixed-only category default is not the unknown-entity sentinel")
    end)
    if not ok then
        return "ERROR: fixed recipe machine check raised: " .. tostring(err)
    end
    return "OK"
end

---Three general machines in fs-test-ing-cap disagree on ingredient_count (caps 2 / 4
---/ 10). Asserts the cap filters get_machines_for_recipe by item-ingredient count (the
---fluid ingredient is exempt) and that the category splits into machine-preset tiers:
---a base key plus a DISTINCT "...|>2" tier that lists the two larger machines -- the
---same data the machine-presets dialog renders as a separate row. Driven off the
---data_test 8f fixture; guarded on presence so a stripped build skips instead of failing.
---@return string
function M.check_ingredient_count_machine()
    local cap2 = prototypes.entity["fs-test-ing-cap-2"]
    local cap4 = prototypes.entity["fs-test-ing-cap-4"]
    local cap10 = prototypes.entity["fs-test-ing-cap-10"]
    local ok_recipe = prototypes.recipe["fs-test-ing-ok"]
    local over = prototypes.recipe["fs-test-ing-over"]
    local fluid = prototypes.recipe["fs-test-ing-fluid"]
    if not (cap2 and cap4 and cap10 and ok_recipe and over and fluid) then
        log.info("check_ingredient_count_machine: data_test fixtures absent, skipped")
        return "OK"
    end

    local function has_machine(list, name)
        for _, m in ipairs(list) do
            if m.name == name then return true end
        end
        return false
    end

    local ok, err = pcall(function()
        assert(cap2.ingredient_count == 2, "cap-2 machine is not capped at 2")

        -- Item-ingredient counting: the fluid ingredient does not count.
        assert(acc.count_item_ingredients(ok_recipe) == 2, "ok recipe item count wrong")
        assert(acc.count_item_ingredients(over) == 3, "over recipe item count wrong")
        assert(acc.count_item_ingredients(fluid) == 2, "fluid recipe item count wrong (fluid counted?)")

        assert(acc.machine_within_ingredient_count(cap2, ok_recipe), "cap-2 rejected a 2-item recipe")
        assert(not acc.machine_within_ingredient_count(cap2, over), "cap-2 accepted a 3-item recipe")
        assert(acc.machine_within_ingredient_count(cap2, fluid), "cap-2 rejected a 2-item + fluid recipe")
        assert(acc.machine_within_ingredient_count(cap4, over), "cap-4 rejected a 3-item recipe")

        -- Picker / get_machines_for_recipe reflects the cap.
        local for_over = acc.get_machines_for_recipe(over)
        assert(not has_machine(for_over, "fs-test-ing-cap-2"),
            "capped machine offered for an over-cap recipe")
        assert(has_machine(for_over, "fs-test-ing-cap-4") and has_machine(for_over, "fs-test-ing-cap-10"),
            "over-cap recipe did not offer both eligible machines")
        local for_ok = acc.get_machines_for_recipe(ok_recipe)
        assert(#for_ok == 3, "in-cap recipe did not offer all three machines")
        local for_fluid = acc.get_machines_for_recipe(fluid)
        assert(#for_fluid == 3, "fluid recipe excluded a machine (fluid counted toward cap?)")

        -- Preset tiering: base key for the 2-item recipe, "...|>2" for the 3-item one.
        assert(preset.machine_preset_key("fs-test-ing-cap", 2) == "fs-test-ing-cap",
            "2-item recipe did not map to the base preset key")
        assert(preset.machine_preset_key("fs-test-ing-cap", 3) == "fs-test-ing-cap|>2",
            "3-item recipe did not map to the |>2 preset tier")

        -- The category produces a NEW, distinct preset row: a base tier listing all
        -- three machines and a ">2" tier listing the two that can craft over-cap
        -- recipes. The dialog renders exactly the tiers with >1 machine, so the ">2"
        -- tier having two machines is what makes it a visible second row.
        local tiers = preset.machine_preset_tiers("fs-test-ing-cap",
            storage.virtuals.recipe_categories_dictionary["fs-test-ing-cap"])
        local base_tier, over_tier
        for _, tier in ipairs(tiers) do
            if tier.key == "fs-test-ing-cap" then base_tier = tier end
            if tier.key == "fs-test-ing-cap|>2" then over_tier = tier end
        end
        assert(base_tier and base_tier.threshold == nil and #base_tier.machines == 3,
            "base preset tier should list all three machines")
        assert(over_tier and over_tier.threshold == 2 and #over_tier.machines == 2,
            "the >2 preset tier should be a distinct row listing the two larger machines")

        local presets = preset.create_machine_presets()
        assert(presets["fs-test-ing-cap"], "base machine preset tier missing")
        local over_preset = presets["fs-test-ing-cap|>2"]
        assert(over_preset and over_preset.name ~= "fs-test-ing-cap-2",
            "over-cap preset tier defaulted to a machine that cannot craft over-cap recipes")
        assert(over_preset.name == "fs-test-ing-cap-4" or over_preset.name == "fs-test-ing-cap-10",
            "over-cap preset tier default is not one of its eligible machines")
    end)
    if not ok then
        return "ERROR: ingredient_count machine check raised: " .. tostring(err)
    end
    return "OK"
end

---A recipe carrying more than one crafting category (data_test 8h, via 2.0's
---additional_categories -- the same union/OR semantics Factorio 2.1 generalizes to
---every recipe via `.categories`). Asserts: acc.recipe_categories normalizes and
---sorts both categories into one joined combination key; get_machines_for_recipe
---returns the UNION of both categories' machines (not just one); the combination
---gets its own row in storage.virtuals.recipe_categories_dictionary /
---preset.machine_preset_tiers spanning both machines (so a machine preset for this
---combination can be set to EITHER machine, not just whichever one a single-
---category-only design might have been limited to); the recipe registers into
---BOTH categories' recipes_by_category buckets; and -- since both fixture machines
---share the vanilla "nuclear" fuel category (uranium-fuel-cell, burnt_result
---depleted-uranium-fuel-cell) -- the recipe's burnt-result contribution is not
---double-counted by relation.process_real_recipe when the union of the fuel lists
---across its categories overlaps. Guarded on presence so a stripped build skips
---instead of failing.
---@return string
function M.check_multi_category_recipe()
    local machine_a = prototypes.entity["fs-test-multi-cat-machine-a"]
    local machine_b = prototypes.entity["fs-test-multi-cat-machine-b"]
    local recipe = prototypes.recipe["fs-test-multi-cat-recipe"]
    if not (machine_a and machine_b and recipe) then
        log.info("check_multi_category_recipe: data_test fixtures absent, skipped")
        return "OK"
    end

    local function has_machine(list, name)
        for _, m in ipairs(list) do
            if m.name == name then return true end
        end
        return false
    end

    local function has_name(list, name)
        for _, n in ipairs(list) do
            if n == name then return true end
        end
        return false
    end

    local ok, err = pcall(function()
        -- recipe_categories normalizes category + additional_categories into a
        -- sorted array, safe to join into a canonical combination key.
        local categories = acc.recipe_categories(recipe)
        assert(#categories == 2 and categories[1] == "fs-test-multi-cat-a"
            and categories[2] == "fs-test-multi-cat-b",
            "recipe_categories did not normalize category + additional_categories")
        local combo_key = table.concat(categories, "|")
        assert(combo_key == "fs-test-multi-cat-a|fs-test-multi-cat-b", "unexpected combination key")

        -- get_machines_for_recipe returns the union across both categories.
        local machines = acc.get_machines_for_recipe(recipe)
        assert(#machines == 2
            and has_machine(machines, "fs-test-multi-cat-machine-a")
            and has_machine(machines, "fs-test-multi-cat-machine-b"),
            "multi-category recipe did not offer both categories' machines")

        -- recipe_categories_dictionary carries the combination, and its preset
        -- tier spans the same union of machines -- so the machine-presets dialog
        -- can set the combination's default to EITHER machine, not just one that
        -- happens to already be each single category's own default.
        local combo_categories = storage.virtuals.recipe_categories_dictionary[combo_key]
        assert(combo_categories and #combo_categories == 2,
            "recipe_categories_dictionary is missing the multi-category combination")
        local tiers = preset.machine_preset_tiers(combo_key, combo_categories)
        assert(#tiers == 1 and tiers[1].key == combo_key and #tiers[1].machines == 2
            and has_machine(tiers[1].machines, "fs-test-multi-cat-machine-a")
            and has_machine(tiers[1].machines, "fs-test-multi-cat-machine-b"),
            "combination preset tier did not span both machines")

        local presets = preset.create_machine_presets()
        assert(presets[combo_key]
            and (presets[combo_key].name == "fs-test-multi-cat-machine-a"
                or presets[combo_key].name == "fs-test-multi-cat-machine-b"),
            "combination preset row did not resolve to one of its eligible machines")

        -- recipes_by_category registers the recipe under EVERY one of its
        -- categories, not just the first.
        local rel = relation.create_relation_to_recipes(FORCE_INDEX)
        assert(has_name(rel.recipes_by_category["fs-test-multi-cat-a"] or {}, recipe.name),
            "recipe missing from its first category's recipes_by_category bucket")
        assert(has_name(rel.recipes_by_category["fs-test-multi-cat-b"] or {}, recipe.name),
            "recipe missing from its second category's recipes_by_category bucket")

        -- Burnt-fuel registration: both categories share the vanilla "nuclear"
        -- fuel category (uranium-fuel-cell -> depleted-uranium-fuel-cell), so a
        -- naive per-category registration would double-count this recipe's
        -- burnt-result contribution.
        local burnt_info = rel.item["depleted-uranium-fuel-cell"]
        if burnt_info then
            local count = 0
            for _, name in ipairs(burnt_info.recipe_for_burnt_result) do
                if name == recipe.name then count = count + 1 end
            end
            assert(count <= 1, "multi-category recipe's burnt-result contribution was "
                .. "registered " .. count .. " times (expected <=1)")
        end
    end)
    if not ok then
        return "ERROR: multi-category recipe check raised: " .. tostring(err)
    end
    return "OK"
end

---Two machines locked to the same real recipe via fixed_recipe, in a category with no
---general machine (data_test 8g). The recipe is craftable only by those two, so it
---qualifies for a recipe-keyed fixed_recipe preset that persists the machine choice --
---which a category preset (excluding fixed_recipe machines) cannot. Asserts the trigger
---set, the single-fixed boundary (8e must not qualify), and that the preset is populated
---with a real default. Guarded on presence so a stripped build skips instead of failing.
---@return string
function M.check_shared_fixed_recipe_machine()
    local machine_a = prototypes.entity["fs-test-shared-machine-a"]
    local machine_b = prototypes.entity["fs-test-shared-machine-b"]
    local recipe = prototypes.recipe["fs-test-shared-recipe"]
    if not (machine_a and machine_b and recipe) then
        log.info("check_shared_fixed_recipe_machine: data_test fixtures absent, skipped")
        return "OK"
    end

    local function has_machine(list, name)
        for _, m in ipairs(list) do
            if m.name == name then return true end
        end
        return false
    end

    local ok, err = pcall(function()
        local fixed_a = acc.resolve_fixed_recipe(machine_a.fixed_recipe)
        local fixed_b = acc.resolve_fixed_recipe(machine_b.fixed_recipe)
        assert(fixed_a and fixed_a.name == "fs-test-shared-recipe"
            and fixed_b and fixed_b.name == "fs-test-shared-recipe",
            "fixture machines are not both locked to the shared recipe")

        -- Trigger set: a recipe craftable only by >=2 fixed machines qualifies; a
        -- recipe with a single fixed machine (8e) does not (no choice to persist).
        assert(storage.virtuals.shared_fixed_recipes["fs-test-shared-recipe"],
            "shared fixed recipe missing from shared_fixed_recipes")
        assert(not storage.virtuals.shared_fixed_recipes["fs-test-fixed-recipe-a"],
            "single-fixed-machine recipe wrongly treated as shared")

        local machines = acc.get_machines_for_recipe(recipe)
        assert(#machines == 2
            and has_machine(machines, "fs-test-shared-machine-a")
            and has_machine(machines, "fs-test-shared-machine-b"),
            "shared recipe did not offer exactly its two fixed machines")

        -- The recipe-keyed preset is created with a real default (not the
        -- unknown-entity sentinel), so the machine choice has somewhere to persist.
        local presets = preset.create_fixed_recipe_presets()
        local stored = presets["fs-test-shared-recipe"]
        assert(stored and (stored.name == "fs-test-shared-machine-a"
            or stored.name == "fs-test-shared-machine-b"),
            "fixed_recipe preset did not default to one of the shared machines")
    end)
    if not ok then
        return "ERROR: shared fixed recipe machine check raised: " .. tostring(err)
    end
    return "OK"
end

---Exercises required_fluid normalization on mining virtual recipes. A drill
---consumes mineable.fluid_amount of the required fluid once per mining cycle --
---the same cadence at which products are yielded -- so create_resource_virtual
---must divide it by mining_time exactly as it does the products. Regression lock
---for the bug where the fluid skipped that division and was over-counted by a
---factor of mining_time (2x on vanilla uranium-ore, mining_time=2). Driven off
---vanilla uranium-ore (required_fluid = sulfuric-acid); guarded on presence so a
---mod set without it skips instead of failing.
---@return string
function M.check_required_fluid_mining()
    local resource = prototypes.entity["uranium-ore"]
    local mineable = resource and resource.mineable_properties
    if not (mineable and mineable.required_fluid) then
        log.info("check_required_fluid_mining: uranium-ore with required_fluid absent, skipped")
        return "OK"
    end

    local ok, err = pcall(function()
        local recipe = storage.virtuals.recipe["<mine>uranium-ore"]
        assert(recipe, "no <mine>uranium-ore virtual recipe generated")

        local fluid_ingredient
        for _, ingredient in ipairs(recipe.ingredients) do
            if ingredient.type == "fluid" and ingredient.name == mineable.required_fluid then
                fluid_ingredient = ingredient
                break
            end
        end
        assert(fluid_ingredient,
            "required_fluid " .. mineable.required_fluid .. " missing from ingredients")

        -- Consumed once per mining cycle, so the per-craft amount must be the raw
        -- fluid_amount divided by mining_time (matching the products). Pre-fix this
        -- was the raw fluid_amount, mining_time times too large.
        local expected = mineable.fluid_amount / mineable.mining_time
        assert(math.abs(fluid_ingredient.amount - expected) < 1e-9,
            string.format("required_fluid per-craft amount %s, expected %s (fluid_amount %s / mining_time %s)",
                tostring(fluid_ingredient.amount), tostring(expected),
                tostring(mineable.fluid_amount), tostring(mineable.mining_time)))
    end)
    if not ok then
        return "ERROR: required fluid mining check raised: " .. tostring(err)
    end
    return "OK"
end

---Exercises quality-scaled module slots (Factorio 2.0.77+). Driven off the
---data_test fs-test-quality-module-slots machine, which opts into
---quality_affects_module_slots; no vanilla entity does, so this is the only way
---to hit get_machine_module_inventory_size's scaling branch. Confirms the
---accessor reports base + the per-quality bonus at legendary and base at normal
---(read flag-free via get_inventory_size), and that a vanilla (non-opted-in)
---machine stays unscaled. Guarded on the fixture and the legendary quality so a
---base-only / quality-less run skips instead of failing.
---@return string
function M.check_quality_module_slots()
    local machine = prototypes.entity["fs-test-quality-module-slots"]
    local legendary = prototypes.quality["legendary"]
    if not (machine and legendary) then
        log.info("check_quality_module_slots: fixture or quality absent, skipped")
        return "OK"
    end

    local ok, err = pcall(function()
        local base = machine.module_inventory_size
        local bonus = legendary.crafting_machine_module_slots_bonus
        assert(base and base > 0, "fixture has no module slots")
        assert(bonus and bonus > 0, "legendary quality has no crafting_machine_module_slots_bonus")

        local scaled = acc.get_machine_module_inventory_size(machine, "legendary")
        assert(scaled == base + bonus,
            string.format("scaled slots %s, expected %s (base %s + bonus %s)",
                tostring(scaled), tostring(base + bonus), tostring(base), tostring(bonus)))

        local at_normal = acc.get_machine_module_inventory_size(machine, "normal")
        assert(at_normal == base,
            string.format("normal slots %s, expected base %s", tostring(at_normal), tostring(base)))

        -- A vanilla machine does not opt in, so quality must not change its slots.
        local vanilla = prototypes.entity["assembling-machine-3"]
        if vanilla then
            local vbase = vanilla.module_inventory_size
            local vleg = acc.get_machine_module_inventory_size(vanilla, "legendary")
            assert(vleg == vbase,
                string.format("vanilla machine scaled to %s, expected unchanged %s",
                    tostring(vleg), tostring(vbase)))
        end
    end)
    if not ok then
        return "ERROR: quality module slots check raised: " .. tostring(err)
    end
    return "OK"
end

---A science pack of a higher quality is worth more research, so a lab uses
---fewer of them. The packs are plain items since Factorio 2.1 (their worth is
---science_capacity, not durability), and a missed read costs no error: the lab
---just takes as many legendary packs as normal ones. Without the quality mod
---only the normal pack is checked.
---@return string
function M.check_lab_pack_capacity()
    local ok, err = pcall(function()
        local lab = prototypes.entity["lab"]
        local pack = "automation-science-pack"
        ---@param quality string
        ---@return number
        local function per_second(quality)
            local amount = {
                type = "item", name = pack, quality = quality, amount_per_second = 1,
            }
            acc.apply_lab_input_productivity_to_ingredient(amount, lab)
            return amount.amount_per_second
        end

        assert(per_second("normal") == 1, "a normal pack is not worth one research unit")
        local legendary = prototypes.quality["legendary"]
        if legendary then
            local expected = 1 / legendary.science_capacity_multiplier
            assert(expected < 1, "a legendary pack is not worth more than a normal one")
            local got = per_second("legendary")
            assert(math.abs(got - expected) < 1e-9,
                string.format("legendary packs per second %s, expected %s", tostring(got), tostring(expected)))
        end
    end)
    if not ok then
        return "ERROR: lab pack capacity check raised: " .. tostring(err)
    end
    return "OK"
end

---Offshore-pump fluid_box filter: a pump's output is its filter fluid when one
---is set, else the placed tile's fluid. Driven off the data_test 5b fixtures
---(fs-test-offshore-pump-water filtered to water; fs-test-offshore-pump-lubricant
---filtered to lubricant, which NO tile produces). Asserts the lubricant pump
---surfaces via a fluid-keyed `<pump-fluid>lubricant` recipe with only itself as a
---candidate, that the unfiltered vanilla pump is excluded from lubricant yet
---offered for water, and that the preset layer covers the tile-less fluid (which
---used to crash get_machine_preset's assert). Guarded on presence so a stripped
---build skips instead of failing.
---@return string
function M.check_offshore_pump_filter()
    local plain = prototypes.entity["offshore-pump"]
    local pump_water = prototypes.entity["fs-test-offshore-pump-water"]
    local pump_lubricant = prototypes.entity["fs-test-offshore-pump-lubricant"]
    if not (plain and pump_water and pump_lubricant) then
        log.info("check_offshore_pump_filter: data_test fixtures absent, skipped")
        return "OK"
    end

    local function has_machine(list, name)
        for _, m in ipairs(list) do
            if m.name == name then return true end
        end
        return false
    end

    local ok, err = pcall(function()
        -- The filter-pinned, tile-less fluid gets its own fluid-keyed recipe.
        local recipe = storage.virtuals.recipe["<pump-fluid>lubricant"]
        assert(recipe, "no <pump-fluid>lubricant recipe was generated")
        assert(recipe.pumped_fluid_name == "lubricant",
            "<pump-fluid>lubricant has the wrong pumped_fluid_name")
        assert(recipe.source_planet_names == nil,
            "<pump-fluid>lubricant must carry no planet restriction")

        -- Its machine list is exactly the lubricant-filtered pump.
        local for_lub = acc.get_machines_for_recipe(recipe)
        assert(has_machine(for_lub, "fs-test-offshore-pump-lubricant"),
            "lubricant pump not offered for its own <pump-fluid> recipe")
        assert(not has_machine(for_lub, "offshore-pump"),
            "unfiltered pump wrongly offered for lubricant")
        assert(not has_machine(for_lub, "fs-test-offshore-pump-water"),
            "water-filtered pump wrongly offered for lubricant")

        -- Candidate rule directly: lubricant excludes the unfiltered pump (it can
        -- only pump tile-borne fluids); water includes it plus the water-filtered
        -- pump and excludes the lubricant pump.
        local lub_pumps = acc.get_offshore_pumps_for_fluid("lubricant")
        assert(has_machine(lub_pumps, "fs-test-offshore-pump-lubricant")
            and not has_machine(lub_pumps, "offshore-pump")
            and not has_machine(lub_pumps, "fs-test-offshore-pump-water"),
            "get_offshore_pumps_for_fluid('lubricant') candidate set is wrong")

        local water_pumps = acc.get_offshore_pumps_for_fluid("water")
        assert(has_machine(water_pumps, "offshore-pump")
            and has_machine(water_pumps, "fs-test-offshore-pump-water")
            and not has_machine(water_pumps, "fs-test-offshore-pump-lubricant"),
            "get_offshore_pumps_for_fluid('water') candidate set is wrong")

        -- The tile-fluid predicate the candidate rule and enumeration share.
        assert(acc.fluid_has_offshore_tile("water"),
            "water should be a tile-borne fluid")
        assert(not acc.fluid_has_offshore_tile("lubricant"),
            "lubricant should not be a tile-borne fluid")

        -- Preset layer must cover the tile-less fluid, or get_machine_preset's
        -- assert trips on this recipe (the pre-fix crash).
        local lub_preset = preset.create_pump_presets()["lubricant"]
        assert(lub_preset and lub_preset.name == "fs-test-offshore-pump-lubricant",
            "pump preset for lubricant missing or wrong")
    end)
    if not ok then
        return "ERROR: offshore pump filter check raised: " .. tostring(err)
    end
    return "OK"
end

---RCON entry point: headless profile of the recipe-picker's pure-Lua candidate
---filter (ui/production_line_adder's on_make_choose_table prep delegates to
---manage/recipe_filter.pickable_recipe_names). This is the GUI-free half of a
---picker open -- the other half, fs_util.add_gui -> LuaGuiElement.add, is engine
---C++ and only reachable with a connected player, so it is deliberately out of
---scope here. The point is to triage where a picker's per-open cost lives: if
---this filter is cheap on a heavy mod set, the cost is engine-side (a real-player
---harness), not algorithmic.
---
---Builds the force relation cache, then picks the WORST-CASE reference for `kind`:
---the fluid whose recipe_for_<kind> candidate list is longest. A fluid reference
---carrying a temperature is what drives the expensive recipe_temperature_compatible
---path (item / virtual_material references only de-dup), so this is the heaviest
---realistic filter call. Times pickable_recipe_names over `reps` repetitions and
---divides by reps. The duration is emitted via rcon.print(profiler) -- the only
---form that resolves to a "Duration: Xms" string (tostring does not) -- and the
---return value carries the reference / candidate / kept metadata. Force-scoped,
---no player. Call from console.ps1 against a heavy mod set (e.g. pyanodon) for
---meaningful numbers; on a small set the candidate lists are short and the timing
---is dominated by loop overhead.
---@param kind string "product" | "ingredient" | "fuel" | "spent"
---@param reps integer?
---@return string
function M.profile_picker_filter(kind, reps)
    reps = reps or 50
    local field = ({
        product = "recipe_for_product",
        spent = "recipe_for_burnt_result",
        ingredient = "recipe_for_ingredient",
        fuel = "recipe_for_fuel",
    })[kind]
    if not field then
        return "ERROR: unknown kind '" .. tostring(kind) .. "' (want product/ingredient/fuel/spent)"
    end

    local ok, result = pcall(function()
        local rel = relation.create_relation_to_recipes(FORCE_INDEX)

        -- Worst-case fluid reference: the fluid with the longest candidate list
        -- for this kind that the prototype set still defines (rel can outlive a
        -- removed prototype across reloads; pickable would just skip it, but the
        -- reference TypedName must resolve to a real fluid for the temperatures).
        -- Candidate list for a fluid+kind, mirroring on_make_choose_table: the
        -- fuel picker's consumer list is built lazily via expand_fuel_consumers
        -- (the shipped relation leaves recipe_for_fuel empty), so the fuel timing
        -- legitimately includes that expansion -- it is paid on every fuel picker
        -- open. The other kinds read the pre-populated stored list directly.
        local function candidates_for(info)
            if kind == "fuel" then
                return relation.expand_fuel_consumers(rel, info)
            end
            return info[field]
        end

        local best_name, best_n = nil, -1
        for name, info in pairs(rel.fluid) do
            if prototypes.fluid[name] then
                local list = candidates_for(info)
                if list and #list > best_n then
                    best_name, best_n = name, #list
                end
            end
        end
        if not best_name then
            return "SKIP: no fluid has any candidates for kind '" .. kind .. "' on this mod set"
        end

        local fluid = prototypes.fluid[best_name]
        local reference = tn.create_typed_name("fluid", best_name, "normal",
            fluid.default_temperature, fluid.max_temperature)

        -- Warm steady state once (the function builds a fresh per-call
        -- category_fuel_cache, so this only settles allocator / prototype reads).
        local kept = recipe_filter.pickable_recipe_names(reference, candidates_for(rel.fluid[best_name]), kind)

        local p = helpers.create_profiler()
        for _ = 1, reps do
            local list = candidates_for(rel.fluid[best_name])
            recipe_filter.pickable_recipe_names(reference, list, kind)
        end
        p.stop()
        p.divide(reps)

        local note = (kind == "fuel") and " (incl. expand_fuel_consumers)" or ""
        rcon.print("profile_picker_filter[" .. kind .. "] fluid=" .. best_name
            .. " candidates=" .. best_n .. " kept=" .. #kept .. " reps=" .. reps .. " per-call" .. note .. ":")
        rcon.print(p)
        return "OK: profiled " .. kind .. " on fluid '" .. best_name .. "' (candidates="
            .. best_n .. ", kept=" .. #kept .. ", reps=" .. reps .. ")"
    end)
    if not ok then
        return "ERROR: profile_picker_filter raised: " .. tostring(result)
    end
    return result
end

---RCON entry point: headless profile of the recipe-picker's ENTIRE pure-Lua prep
----- everything ui/production_line_adder.on_make_choose_table does before the
---engine-side fs_util.add_gui (elem.clear + LuaGuiElement.add are excluded; they
---need a connected player and are unmeasurable headless). This is the companion
---to profile_picker_filter: that times the candidate filter alone, this times the
---filter PLUS the heavier downstream work the picker pays on every open -- the
---map to prototypes, the group/subgroup bucketing and prototype sorting, and the
---per-candidate decorated-sprite-button def construction (common.create_decorated_-
---sprite_button, which builds nested def tables but touches no GUI element). The
---gap between the two numbers is the def-building loop's cost.
---
---IMPORTANT: this is a faithful REPLICA of on_make_choose_table's prep, not a call
---into it (the handler is GUI-coupled: event.element, dialog tags, elem.clear).
---Keep it in sync with that handler. Worst-case knobs for an upper bound: needle=""
---(no name filter -> every candidate survives to a button) and a player_data with
---both visibility flags on (no candidate hidden out). Force-scoped, no player.
---@param kind string "product" | "ingredient" | "fuel" | "spent"
---@param reps integer?
---@return string
function M.profile_picker_prep(kind, reps)
    reps = reps or 20
    local field = ({
        product = "recipe_for_product",
        spent = "recipe_for_burnt_result",
        ingredient = "recipe_for_ingredient",
        fuel = "recipe_for_fuel",
    })[kind]
    if not field then
        return "ERROR: unknown kind '" .. tostring(kind) .. "' (want product/ingredient/fuel/spent)"
    end

    local ok, result = pcall(function()
        local rel = relation.create_relation_to_recipes(FORCE_INDEX)

        -- Upper-bound knobs: show everything, no name filter (also headless-safe --
        -- the flib dictionaries are untranslated with no player, so the real
        -- handler degrades to needle="" / nil dicts here anyway).
        local player_data = { hidden_craft_visible = true, unresearched_craft_visible = true }
        local needle = ""

        local function candidates_for(info)
            if kind == "fuel" then
                return relation.expand_fuel_consumers(rel, info)
            end
            return info[field]
        end

        local best_name, best_n = nil, -1
        for name, info in pairs(rel.fluid) do
            if prototypes.fluid[name] then
                local list = candidates_for(info)
                if list and #list > best_n then
                    best_name, best_n = name, #list
                end
            end
        end
        if not best_name then
            return "SKIP: no fluid has any candidates for kind '" .. kind .. "' on this mod set"
        end

        local fluid = prototypes.fluid[best_name]
        local reference = tn.create_typed_name("fluid", best_name, "normal",
            fluid.default_temperature, fluid.max_temperature)

        -- Replica of on_make_choose_table's prep, sans GUI. Returns the button count
        -- so the result is observable and the def-building work cannot be optimised
        -- away. Mirror any change to the handler here.
        local function build_prep()
            local recipe_names = recipe_filter.pickable_recipe_names(
                reference, candidates_for(rel.fluid[best_name]), kind)
            local used_recipes = fs_util.map(recipe_names, function(name)
                return assert(storage.virtuals.recipe[name] or prototypes.recipe[name])
            end)
            local grouped = fs_util.group_by(used_recipes, function(value)
                if value.group then return value.group.name else return value.group_name end
            end)
            local groups = fs_util.sort_prototypes(fs_util.to_list(prototypes.item_group))
            local buttons = 0
            for _, group in ipairs(groups) do
                local group_recipes = grouped[group.name] or {}
                local subgrouped = fs_util.group_by(group_recipes, function(value)
                    if value.subgroup then return value.subgroup.name else return value.subgroup_name end
                end)
                local subgroups = fs_util.sort_prototypes(fs_util.to_list(group.subgroups))
                for _, subgroup in ipairs(subgroups) do
                    local subgroup_recipes = subgrouped[subgroup.name] or {}
                    local sorted = fs_util.sort_prototypes(fs_util.to_list(subgroup_recipes))
                    for _, recipe in ipairs(sorted) do
                        local typed_name = tn.craft_to_typed_name(recipe)
                        local is_hidden = acc.is_hidden(recipe)
                        local is_unresearched = acc.is_unresearched(recipe, rel)
                        if common.craft_visible(is_hidden, is_unresearched, player_data)
                            and common.name_filter_matches(needle, recipe.name, nil) then
                            -- handler payload is a stand-in: its content does not
                            -- affect the def-build cost (it is stored by reference).
                            local _def = common.create_decorated_sprite_button {
                                typed_name = typed_name,
                                is_hidden = is_hidden,
                                is_unresearched = is_unresearched,
                                tags = { recipe_typed_name = typed_name, kind = kind },
                                handler = {},
                            }
                            buttons = buttons + 1
                        end
                    end
                end
            end
            return buttons
        end

        local buttons = build_prep() -- warm
        local p = helpers.create_profiler()
        for _ = 1, reps do
            build_prep()
        end
        p.stop()
        p.divide(reps)

        local note = (kind == "fuel") and " (incl. expand_fuel_consumers)" or ""
        rcon.print("profile_picker_prep[" .. kind .. "] fluid=" .. best_name
            .. " candidates=" .. best_n .. " buttons=" .. buttons .. " reps=" .. reps .. " per-open" .. note .. ":")
        rcon.print(p)
        return "OK: prep " .. kind .. " on fluid '" .. best_name .. "' (candidates="
            .. best_n .. ", buttons=" .. buttons .. ", reps=" .. reps .. ")"
    end)
    if not ok then
        return "ERROR: profile_picker_prep raised: " .. tostring(result)
    end
    return result
end

---RCON entry point: codec round-trip fidelity over the embedded 16-Solution
---bundle (tests/fixtures/bundle16_shared.lua -- a real factory_solver native
---share string spanning base / Space Age / Gleba / quality / virtual-recipe
---runs). For every solution and every codec it asserts that export -> import
---restores the data, MODULO each codec's documented losses:
---  * native (solution_codec): LOSSLESS. Exact structural round-trip -- name,
---    constraint count, and every production line's recipe identity (type / name
---    / quality) must come back unchanged.
---  * Factory Planner / Helmod: lossy. They have no representation for virtual
---    recipes (<run>/<pump>/<launch>) or non-normal quality, so a line lost in
---    the round-trip is tolerated ONLY when it is one of those droppable kinds;
---    losing an ordinary normal-quality real recipe is a failure.
---  * YAFC: lossy on virtual recipes only (it carries quality), so a lost line
---    is tolerated only when it is a virtual recipe.
---Solution-independent (reads the embedded bundle, not storage.solutions), so the
---launcher calls it once up front. SKIPs when Space Age is absent, because most
---of the bundle's recipes (asteroid / Fulgora / Gleba / fusion) don't exist on a
---vanilla set -- run with -Mods ...,space-age,quality,elevated-rails,recycler to exercise
---it. Returns "OK", "SKIP: <detail>", or "ERROR: <detail>".
---@return string
function M.check_bundle16_codecs()
    if not (script.active_mods["space-age"] and script.active_mods["quality"]) then
        return "SKIP: bundle16 needs Space Age (most recipes are SA-only)"
    end
    local ok, result = pcall(M.check_bundle16_codecs_impl)
    if not ok then
        return "ERROR: bundle16 raised: " .. tostring(result)
    end
    return result
end

---Implementation of M.check_bundle16_codecs, split out so the wrapper can pcall
---it and surface a raised error as an ERROR string (RCON interface errors are
---otherwise opaque -- "Error when running interface function" with no detail).
---@return string
function M.check_bundle16_codecs_impl()
    save.init_player_data(PLAYER_INDEX)

    local payloads, derr = solution_codec.decode(bundle16_shared)
    if not payloads then
        return "ERROR: native decode of the bundle failed: " .. tostring(derr and derr[1])
    end
    if #payloads ~= 16 then
        return "ERROR: expected 16 solutions in the bundle, got " .. #payloads
    end

    -- A line's identity: kind (recipe / virtual_recipe) + name + quality. The
    -- machine choice is part of user input too but the interop codecs remap it,
    -- so identity here is the recipe, which is what "data restored" means.
    local function line_key(ln)
        local r = ln.recipe_typed_name
        return r.type .. "|" .. r.name .. "|" .. r.quality
    end
    local function survivor_set(payload)
        local s = {}
        for _, ln in ipairs(payload and payload.production_lines or {}) do
            s[line_key(ln)] = true
        end
        return s
    end
    -- The set of original lines that did NOT survive the round-trip must EQUAL
    -- the codec's CONFIRMED expected drop set (tests/fixtures/bundle16_expected_drops
    -- -- observed, never guessed). Set equality catches both directions: a kept
    -- line going missing (data loss) AND an expected drop unexpectedly surviving
    -- (the codec gained a mapping -> the fixture is now stale and must be
    -- regenerated). Everything not in the expected set is therefore asserted
    -- restored. A solution missing from the table, or a codec missing from it,
    -- is itself a failure (the fixture must cover all 16 x 3).
    local function check_lossy(codec_name, sol, survivors)
        local expected = bundle16_expected_drops[sol.name]
        if not expected or not expected[codec_name] then
            return "ERROR: [" .. sol.name .. "] " .. codec_name ..
                " has no entry in bundle16_expected_drops (regenerate the fixture)"
        end
        local want = {}
        for _, k in ipairs(expected[codec_name]) do want[k] = true end
        -- (a) every confirmed drop must actually be dropped (not restored).
        for k in pairs(want) do
            if survivors[k] then
                return "ERROR: [" .. sol.name .. "] " .. codec_name ..
                    " unexpectedly RESTORED a line listed as dropped (" .. k ..
                    ") -- codec gained a mapping? regenerate bundle16_expected_drops"
            end
        end
        -- (b) every original line not in the confirmed drop set must be restored.
        for _, ln in ipairs(sol.production_lines) do
            local k = line_key(ln)
            if not survivors[k] and not want[k] then
                return "ERROR: [" .. sol.name .. "] " .. codec_name ..
                    " dropped a line NOT in its confirmed drop set (" .. k ..
                    ") -- data lost, or regenerate bundle16_expected_drops"
            end
        end
        return nil
    end

    for _, p in ipairs(payloads) do
        local sol = { name = p.name, constraints = p.constraints, production_lines = p.production_lines }

        -- NATIVE: lossless, exact.
        local nenc = solution_codec.encode({ sol })
        local nback, nerr = solution_codec.decode(nenc)
        if not nback or not nback[1] then
            return "ERROR: [" .. p.name .. "] native re-decode failed: " .. tostring(nerr and nerr[1])
        end
        local np = nback[1]
        if np.name ~= p.name then
            return "ERROR: [" .. p.name .. "] native lost the name"
        end
        if #(np.constraints or {}) ~= #p.constraints then
            return "ERROR: [" .. p.name .. "] native constraint count " ..
                #(np.constraints or {}) .. " vs " .. #p.constraints
        end
        if #(np.production_lines or {}) ~= #p.production_lines then
            return "ERROR: [" .. p.name .. "] native line count " ..
                #(np.production_lines or {}) .. " vs " .. #p.production_lines
        end
        for i, ln in ipairs(p.production_lines) do
            local b = np.production_lines[i]
            if not b or line_key(b) ~= line_key(ln) then
                return "ERROR: [" .. p.name .. "] native line " .. i .. " mismatch: " ..
                    line_key(ln) .. " -> " .. (b and line_key(b) or "nil")
            end
        end

        -- FACTORY PLANNER: lossy (no virtual recipes, no quality).
        local fok, ferr = pcall(function()
            local enc = fp_codec.encode({ sol })
            local decoded, e = fp_codec.decode(enc)
            assert(decoded and decoded.factories and decoded.factories[1], "FP decode: " .. tostring(e and e[1]))
            local payload = fp_codec.factory_to_payload(decoded.factories[1], PLAYER_INDEX)
            return check_lossy("FP", sol, survivor_set(payload))
        end)
        if not fok then return "ERROR: [" .. p.name .. "] FP round-trip raised: " .. tostring(ferr) end
        if ferr then return ferr end

        -- HELMOD: lossy (no virtual recipes, no quality).
        local hok, herr = pcall(function()
            local enc = helmod_codec.encode({ sol })
            local model, e = helmod_codec.decode(enc)
            assert(model, "Helmod decode: " .. tostring(e and e[1]))
            local payload = helmod_codec.model_to_payload(model, PLAYER_INDEX)
            return check_lossy("Helmod", sol, survivor_set(payload))
        end)
        if not hok then return "ERROR: [" .. p.name .. "] Helmod round-trip raised: " .. tostring(herr) end
        if herr then return herr end

        -- YAFC: lossy on virtual recipes only (quality is carried).
        local yok, yerr = pcall(function()
            local enc = yafc_codec.encode({ sol })
            local page, e = yafc_codec.decode(enc)
            assert(page, "YAFC decode: " .. tostring(e and e[1]))
            local payload = yafc_codec.yafc_to_payload(page, PLAYER_INDEX)
            return check_lossy("YAFC", sol, survivor_set(payload))
        end)
        if not yok then return "ERROR: [" .. p.name .. "] YAFC round-trip raised: " .. tostring(yerr) end
        if yerr then return yerr end
    end

    return "OK"
end

---RCON entry point: report, per solution and per interop codec, the EXACT set of
---production-line recipe identities that did NOT survive the encode->decode
---round-trip (original minus survivors). Informational, used to CONFIRM (not
---guess) each codec's real drop behaviour before pinning it in
---check_bundle16_codecs. Returns a multi-line string; "(none)" means a fully
---lossless round-trip for that codec.
---@return string
function M.bundle16_drop_report()
    if not (script.active_mods["space-age"] and script.active_mods["quality"]) then return "SKIP: needs Space Age" end
    save.init_player_data(PLAYER_INDEX)
    local payloads = assert(solution_codec.decode(bundle16_shared), "decode failed")

    local function line_key(ln)
        local r = ln.recipe_typed_name
        return r.type .. "|" .. r.name .. "|" .. r.quality
    end
    local function survivors(payload)
        local s = {}
        for _, ln in ipairs(payload and payload.production_lines or {}) do s[line_key(ln)] = true end
        return s
    end
    local function dropped(sol, surv)
        local out = {}
        for _, ln in ipairs(sol.production_lines) do
            local k = line_key(ln)
            if not surv[k] then out[#out + 1] = k end
        end
        table.sort(out)
        return out
    end

    local lines = {}
    for _, p in ipairs(payloads) do
        local sol = { name = p.name, constraints = p.constraints, production_lines = p.production_lines }
        local function report(codec_name, surv_payload)
            local d = dropped(sol, survivors(surv_payload))
            lines[#lines + 1] = string.format("[%s] %s drops (%d/%d): %s",
                sol.name, codec_name, #d, #sol.production_lines,
                #d > 0 and table.concat(d, " ; ") or "(none)")
        end
        local fd = fp_codec.decode(fp_codec.encode({ sol }))
        report("FP", fp_codec.factory_to_payload(fd.factories[1], PLAYER_INDEX))
        local hm = helmod_codec.decode(helmod_codec.encode({ sol }))
        report("Helmod", helmod_codec.model_to_payload(hm, PLAYER_INDEX))
        local pg = yafc_codec.decode(yafc_codec.encode({ sol }))
        report("YAFC", yafc_codec.yafc_to_payload(pg, PLAYER_INDEX))
    end
    local text = table.concat(lines, "\n")
    -- RCON truncates long single lines, so also write the full report to
    -- script-output for offline reading (run with -KeepRun to retain it).
    helpers.write_file("bundle16_drops.txt", text, false)
    return text
end

---RCON entry point: capture, for every Solution in the embedded bundle, its
---constraints plus the NORMALIZED production lines (exactly what
---pre_solve.forwerd_solve feeds the solver -- machine speed / module / quality
---folding applied). Serializes { [name] = { constraints, lines } } to
---script-output/bundle16_normalized.lua as a re-loadable Lua module. The offline
---tests/bundle16_make_v060.lua reads it inside a 0.6.0 git worktree and freezes
---the per-tier optima into tests/fixtures/bundle16_v060.lua (the baseline the
---smoke check_bundle16_v060 guards the live shipping solve against). Run with
---tests/smoke_rcon.ps1 -Mods ...,space-age,quality,elevated-rails,recycler -KeepRun.
---Returns "OK", "SKIP", or "ERROR".
---@return string
---ResearchBonuses with EVERY non-hidden quality unlocked. The smoke force has no
---research, so default_research_bonuses unlocks only `normal` -- which makes
---pre_solve.quality_decomposition a no-op and collapses the bundle's quality
---loops (Asteroid upcycle, Quality loop) to a degenerate non-quality problem.
---The bundle's Solutions were authored in a save WITH quality researched, so the
---capture and the live solve must both unlock quality to reproduce them. Set
---directly (not via force.is_quality_unlocked) so the global force is untouched.
---@return ResearchBonuses
function M.bundle16_research_bonuses()
    local bonuses = save.default_research_bonuses()
    for _, quality in pairs(prototypes.quality) do
        if not quality.hidden then bonuses.unlocked_qualities[quality.name] = true end
    end
    return bonuses
end

function M.dump_bundle16_normalized()
    if not (script.active_mods["space-age"] and script.active_mods["quality"]) then return "SKIP: needs Space Age" end
    save.init_force_data(FORCE_INDEX)
    local bonuses = M.bundle16_research_bonuses()
    local payloads = assert(solution_codec.decode(bundle16_shared), "decode failed")

    local out = {}
    for _, p in ipairs(payloads) do
        out[p.name] = {
            constraints = p.constraints,
            lines = pre_solve.to_normalized_production_lines(p.production_lines, bonuses),
        }
    end
    helpers.write_file("bundle16_normalized.lua", "return " .. serpent.block(out, { comment = false }))
    return "OK: wrote bundle16_normalized.lua (" .. #payloads .. " solutions)"
end

-- Solutions where the CURRENT shipping solver is KNOWN to diverge from the
-- baseline -- the regression this test documents. The baseline is the well-posed
-- target: each problem solved with its constraints forced to EXACT (equal), where
-- 0.6.0 (hardgate) and the reference solver independently converge to the SAME
-- machine counts (the agreement is the trust anchor -- no single solver is gold;
-- see tests/gen_v060_exact.lua). The TEST itself still solves each problem's
-- ORIGINAL constraints (upper/lower/equal as the user authored them) -- it is NOT
-- re-posed. A correct solver answers an upper cap by producing up to it and a
-- lower floor by the minimum, both equal to the exact solution; the current
-- un-gated machine-minimizing cascade instead collapses these to ~0 machines
-- (pure import / no production) on upper-only / importable-target problems (and
-- dumps consumables it should consume), so it diverges from the well-posed target.
-- Confirmed in the real game (0.6.0 from the portal vs the dev build). When the
-- solver is fixed these start matching -> XPASS -> fail, prompting removal from
-- this set. See project_open_work_index / the regression hunt notes.
-- All ten original regressions now match the well-posed baseline -- the set is
-- empty, so a divergence on ANY solution is a fresh regression -> FAIL. How they
-- were cleared, in three fixes:
--  * headroom PrimalKind (the cascade counts an upper cap's pull-slack as a
--    tier-1 target, so it FILLS the cap instead of collapsing to M~0): cleared 7
--    -- Gleba circuit, Gleba loop, Module and beacon, Oil Processing 1, Quality
--    loop, Rocket, Simple.
--  * Vc final_sink-of-consumable (the cascade adjudicates a consumable trashed
--    out its free pinned |final_sink| as a tier-2c dump, mirroring the reference's
--    is_dump): cleared 2 -- Fulgora top down (M 34 -> 49, now CONSUMES the pinned
--    science pack via <research>) and Begining (M 0.2 -> 36, now CONSUMES the
--    mined copper-ore through its chain -- the same consumable-dump defeat, not
--    the import-collapse it first looked like).
--  * fix-test verdict determinism (M 258 -> 221): cleared Asteroid up cycleing.
--    The engine's PUC-Lua pairs order solved the producibility classification
--    fix-test on a different degenerate vertex than the headless drivers,
--    mislabelling a non-producible import as producible and locking the polish
--    above the minimum. The fix-test column layout is now canonicalized
--    (problem_generator.ensure_canonical, set per fix build in cascade.shape_
--    problem) and fix-test builds are no longer substitution-folded (pre_solve --
--    the fold shifted the vertex onto a different reduced structure), so the
--    verdict is identical on every VM (headless luajit/lua AND engine PUC-Lua).
local BUNDLE16_KNOWN_REGRESSIONS = {}
-- No solutions are skipped. (Fusion was skipped while its baseline read
-- "unfinished" -- but that was the STAGED REFERENCE stalling on its per-stage
-- budget-lock rows, not the baseline solver: Fusion's constraint is already exact,
-- and the un-gated single solve converges to 266.667, bit-identical to the shipped
-- cascade. Its baseline is now finished, so it is compared like every other.)
local BUNDLE16_SKIP = {}

-- 2.1-data override for the two bundle16 problems whose CORRECT answer genuinely
-- changed with a real vanilla recipe change, not a factory_solver regression:
-- asteroid-crushing recipes raised their own-chunk self-return chance (basic
-- 20% -> 30%, advanced 5% -> 10%) and asteroid-reprocessing recipes lost the
-- quality module effect (allowed_effects.quality true -> false, checked on
-- metallic-asteroid-reprocessing as representative of the -reprocessing
-- family) -- both confirmed by reading recipe prototypes on a live 2.0.77
-- engine vs a live 2.1.9 engine (tests/console.ps1). Verified independently via
-- tests/research/reference_solver.lua converging on these same numbers under
-- 2.1 data. tests/fixtures/bundle16_v060.lua keeps the original 2.0-data
-- values (its own capture is 2.0-era); this table supplies the 2.1 answer
-- instead, selected by bundle16_v060_baseline() below. See
-- project_factorio_2_1_api_migration in memory for the full derivation.
local BUNDLE16_V060_OVERRIDE_2_1 = {
    ["Asteroid up cycleing"] = { state = "finished", T = 0, import = 0.5400000001, surplus = 0, machines = 3 },
    ["SpacePlatform"] = { state = "finished", T = 0, import = 0.8360000001, surplus = 0, machines = 20.36 },
}

---True iff the currently-running engine is Factorio 2.1 or newer.
---script.active_mods["base"] is a plain version string at runtime (e.g.
---"2.1.9"); mirrors data_test.lua's SUPPORTS_CATEGORIES_ARRAY / base_major
---detection, applied at the control stage instead of the data stage.
---@return boolean
local function is_factorio_2_1_plus()
    local major, minor = tostring(script.active_mods["base"]):match("^(%d+)%.(%d+)")
    major, minor = tonumber(major), tonumber(minor)
    return major ~= nil and minor ~= nil and (major > 2 or (major == 2 and minor >= 1))
end

---Baseline lookup for a bundle16 problem name: the 2.1-data override when the
---running engine is 2.1+ and this problem name has one, else the (2.0-data)
---bundle16_v060 table.
---@param name string
---@return table?
local function bundle16_v060_baseline(name)
    if is_factorio_2_1_plus() and BUNDLE16_V060_OVERRIDE_2_1[name] then
        return BUNDLE16_V060_OVERRIDE_2_1[name]
    end
    return bundle16_v060[name]
end

-- The four user-selectable shipping norms (manage/pre_solve.lua dispatch). The
-- cascade is checked by check_bundle16_v060 against the 0.6.0 baseline; these four
-- run the SAME tier-sum comparison against that baseline -- only the solver norm
-- changes (check_bundle16_norms).
--
-- "essential" (experimental, like "batch" / "smart") is not in the list. It was
-- measured with the list extended by hand (2026-12-22, Factorio 2.0.77, SA mod
-- set), once for each version of its prices and with the same result both
-- times: all 16 finish and 15 MATCH. "Asteroid up cycleing" diverges on
-- surplus,machines -- M=249.465 imp=27.1882 sur=0 against the baseline's
-- M=221.018 imp=26.7972 sur=0.0016741. The three normal chunk kinds are one
-- atom, and the plan buys 9.06274/s of each where "legacy" buys oxide alone
-- (headless on the same data: M=224.945 imp=27.2684 sur=0.0016819) and
-- reprocesses less. That is the price ladder at work, not a defect: makeup is
-- bought as sparingly as the targets allow, and at this norm's prices (makeup
-- 2^16 a unit, a machine 1/64) the 0.08/s more that the legacy plan buys
-- costs 5256 where the 24.5 machines it saves are worth 0.38. Adding the norm
-- needs that pin, and the same measurement on 2.1 data, where this problem
-- has another baseline (BUNDLE16_V060_OVERRIDE_2_1).
local BUNDLE16_NORMS = { "l1", "l2", "linf", "legacy" }
-- (norm -> problem-name -> true): the bundle16 problems a norm does NOT reproduce
-- the 0.6.0 (cascade) baseline on -- the EXPECTED divergences (XFAIL), since each
-- norm is a different solver. Same role as BUNDLE16_KNOWN_REGRESSIONS: a pinned
-- pair that now matches is an XPASS (remove it); an unpinned pair that diverges is
-- a fresh regression. Discovered empirically (bundle16_norms_report.txt).
-- Discovered empirically (2026-06-20, SA mod set): the (norm, problem) pairs that
-- diverge from the 0.6.0 cascade baseline. l2 diverges on every problem with
-- violations (the L2 spread is a different solution everywhere); l1/linf/legacy
-- diverge only where their norm changes the import/dump split or (linf/Fusion)
-- fails to converge. Problems absent here reproduce the cascade baseline (no
-- violations to redistribute), so they stay MATCH.
-- Discovered empirically (2026-06-20, SA mod set). After the L2 fix (shape_l2 +
-- free ports + tiny recipe tier) every norm reproduces the cascade baseline
-- EXCEPT on the few problems with genuine import/dump distribution freedom
-- (Begining, the two Fulgora recycling problems) -- where the norm legitimately
-- picks a different split -- plus linf/Fusion (does not converge) and
-- linf/Gleba circuit. 51 of 64 pairs MATCH.
-- Discovered empirically (2026-06-20, SA mod set) for the shipped gating:
-- l1/l2/linf are FULLY un-gated (reachability / surplus_sink / deficit_seeding /
-- catalyst_closure all off), legacy has the reachability gate + deficit / catalyst
-- seeding (surplus_sink_gating off everywhere -- it breaks Fulgora convergence).
-- Un-gated norms diverge from the cascade baseline on the recycling-heavy problems
-- (Asteroid / Quality loop / SpacePlatform / Gleba circuit) and the Fulgora /
-- Begining distribution-freedom problems; all are finished (valid alternative
-- solutions) except linf/Fusion (does not converge -- budget-lock face). 43/64
-- MATCH the baseline.
local BUNDLE16_NORM_XFAIL = {
    l1 = {
        ["Fulgora bottom up"] = true,
        ["Fulgora top down"] = true,
        ["Quality loop"] = true,
    },
    -- After the L2 dust fix (pre_solve VIOLATION_QUAD/L2_RECIPE_EPS raised together
    -- + the violation linear floor, so the 0-optimal columns snap to exactly 0
    -- instead of parking at dust) Begining and Gleba loop now reproduce the cascade
    -- baseline tier sums -- the dust they parked was the only divergence -- so they
    -- are no longer pinned. The remainder genuinely redistribute the violation.
    l2 = {
        ["Fulgora bottom up"] = true,
        ["Fulgora top down"] = true,
        ["Quality loop"] = true,
        ["SpacePlatform"] = true,
    },
    linf = {
        ["Fulgora bottom up"] = true,
        ["Fulgora top down"] = true,
        -- Fusion now converges to the baseline under the per-kind amount
        -- normalization (was pinned: did not converge on the budget-lock face).
        ["Gleba loop"] = true, -- L-infinity levels the (now slot-unit) fluid surplus differently
        ["Quality loop"] = true,
        ["SpacePlatform"] = true,
    },
    legacy = {},
}

-- "Asteroid up cycleing"'s cross-norm divergence (l1/l2/linf's un-gated solve
-- redistributing violation differently than the gated cascade/legacy baseline)
-- was established against 2.0-data numbers (2026-06-20). On Factorio 2.1+ this
-- problem compares against BUNDLE16_V060_OVERRIDE_2_1 instead (see above),
-- where T == 0 -- no violation exists at all to redistribute -- so every norm
-- converges to the identical vertex and MATCHes cleanly; pinning it there
-- would misfire as an XPASS the moment it started matching. Kept 2.0-only via
-- bundle16_norm_expected() below rather than folded into BUNDLE16_NORM_XFAIL.
local BUNDLE16_NORM_XFAIL_2_0_ONLY = {
    l1 = { ["Asteroid up cycleing"] = true },
    l2 = { ["Asteroid up cycleing"] = true },
    linf = { ["Asteroid up cycleing"] = true },
}

---Whether (norm, problem name) is a pinned XFAIL, folding in the 2.0-only
---pins from BUNDLE16_NORM_XFAIL_2_0_ONLY when NOT running on Factorio 2.1+.
---@param norm string
---@param name string
---@return boolean
local function bundle16_norm_expected(norm, name)
    if (BUNDLE16_NORM_XFAIL[norm] or {})[name] then return true end
    if not is_factorio_2_1_plus() then
        return ((BUNDLE16_NORM_XFAIL_2_0_ONLY[norm] or {})[name]) == true
    end
    return false
end

---RCON entry point: REGRESSION GUARD comparing the DEFAULT SHIPPING solver (the
---real pre_solve.forwerd_solve pump, driven synchronously to terminal, on each
---Solution's ORIGINAL constraints) against the well-posed exact-constraint
---baseline (tests/fixtures/bundle16_v060.lua: each problem solved with constraints
---forced to equal, where 0.6.0 and the reference agree -- see BUNDLE16_KNOWN_
---REGRESSIONS). Both run with quality unlocked (M.bundle16_research_bonuses) so the
---quality loops are not degenerate. Compared as aggregate tier sums -- T (target
---violation), import (shortage_source + initial_source), surplus (surplus_sink),
---machines (recipe) -- with a relative tolerance + absolute floor (robust to the
---degenerate-face vertex wobble and ~1e-6 tier noise). Verdict logic:
---  * a Solution NOT in BUNDLE16_KNOWN_REGRESSIONS must MATCH 0.6.0 -- a new
---    divergence is a fresh regression -> FAIL;
---  * a Solution IN BUNDLE16_KNOWN_REGRESSIONS must still DIVERGE -- if it now
---    matches, the solver was fixed -> XPASS -> FAIL (remove it from the set);
---  * Fusion is skipped.
---So the run is GREEN while the documented regression stands, and goes RED on
---either a new regression or a fix (which is the signal to update the baseline).
---A full per-problem report goes to script-output/bundle16_v060_report.txt
---(-KeepRun). Solution-independent of storage. SKIPs without Space Age.
---@return string
function M.check_bundle16_v060()
    if not (script.active_mods["space-age"] and script.active_mods["quality"]) then
        return "SKIP: bundle16 needs Space Age (most recipes are SA-only)"
    end
    local ok, result = pcall(M.check_bundle16_v060_impl)
    if not ok then
        return "ERROR: bundle16 v060 raised: " .. tostring(result)
    end
    return result
end

---@return string
function M.check_bundle16_v060_impl()
    save.init_force_data(FORCE_INDEX)
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data.solutions
    local payloads = assert(solution_codec.decode(bundle16_shared), "decode failed")

    -- Both sides need quality unlocked. Set the force's research bonuses for the
    -- duration of the solves, then restore (later fixtures expect the default).
    local saved_bonuses = force_data.research_bonuses
    force_data.research_bonuses = M.bundle16_research_bonuses()

    local function tiers(solution)
        local out = { T = 0, import = 0, surplus = 0, machines = 0 }
        local primals = solution.problem and solution.problem.primals or {}
        local x = solution.raw_variables and solution.raw_variables.x or {}
        for key, p in pairs(primals) do
            local v = math.abs(x[key] or 0)
            -- headroom (an upper cap's pull-slack) is a target variable alongside
            -- elastic: an under-filled cap is a tier-1 violation, so it must show
            -- in T. (No-op on the current fixtures -- the cascade fills every cap
            -- now -- but it guards a future under-fill regression.)
            if p.kind == "elastic" or p.kind == "headroom" then out.T = out.T + v
            elseif p.kind == "shortage_source" or p.kind == "initial_source" then out.import = out.import + v
            elseif p.kind == "surplus_sink" then out.surplus = out.surplus + v
            elseif p.kind == "recipe" then out.machines = out.machines + v end
        end
        return out
    end

    -- REL is generous (2%): this compares TWO different solvers (current vs 0.6.0)
    -- whose "build" answers sit on slightly different degenerate vertices; the
    -- regressions it must catch are order-of-magnitude collapses, not 2% drift.
    local ABS, REL = 1e-3, 2e-2
    local function near(a, b)
        return math.abs(a - b) <= math.max(ABS, REL * math.max(math.abs(a), math.abs(b)))
    end

    local report, fails, matched_n, diverged_n, skipped = {}, {}, 0, 0, 0
    for _, p in ipairs(payloads) do
        local v060 = bundle16_v060_baseline(p.name)

        for n in pairs(solutions) do solutions[n] = nil end
        local name = save.import_solution(solutions, p)
        local solution = assert(solutions[name])
        -- The 0.6.0 baseline (bundle16_v060) was generated with the staged
        -- cascade as the shipping solver. The cascade is now UI-hidden but kept
        -- dispatchable under the "cascade" norm; pin it so this regression guard
        -- keeps comparing like with like.
        solution.solver_norm = "cascade"
        solution.solver_state = "ready"
        local steps = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve(force_data, solution)
            steps = steps + 1
            if steps > 5000 then break end
        end

        local cur = tiers(solution)
        if BUNDLE16_SKIP[p.name] or not v060 or v060.state ~= "finished" then
            skipped = skipped + 1
            report[#report + 1] = string.format("[%s] SKIP (cur M=%.6g state=%s; 0.6.0 %s)",
                p.name, cur.machines, tostring(solution.solver_state), v060 and v060.state or "missing")
            goto continue
        end

        local diff = {}
        for _, f in ipairs({ "T", "import", "surplus", "machines" }) do
            if not near(cur[f], v060[f]) then diff[#diff + 1] = f end
        end
        local matched = (solution.solver_state == "finished" and #diff == 0)
        local expect_regression = BUNDLE16_KNOWN_REGRESSIONS[p.name]
        local verdict
        if matched and not expect_regression then
            verdict = "MATCH"; matched_n = matched_n + 1
        elseif (not matched) and expect_regression then
            verdict = "REGRESSED(known)"; diverged_n = diverged_n + 1
        elseif matched and expect_regression then
            verdict = "XPASS(fixed -> remove from KNOWN_REGRESSIONS)"
            fails[#fails + 1] = p.name .. " XPASS (now matches 0.6.0)"
        else -- not matched and not expect_regression
            verdict = "NEW-REGRESSION"
            fails[#fails + 1] = string.format("%s diverges on %s", p.name, table.concat(diff, ","))
        end
        -- Cascade settled diagnostics: which divergence fallback (staged relay /
        -- deletion final) fired and the per-tier rescue outcomes. A non-nil relay
        -- or vp_deleted on a diverging case means the in-engine pump escalated past
        -- the direct pipeline -- the degenerate-vertex tell the headless drivers miss.
        local cc = solution.cascade
        local ccdiag = cc and string.format(" cc{solves=%s relay=%s del=%s vp=%s vf=%s vc=%s polish=%s}",
            tostring(cc.solves), tostring(cc.relay), tostring(cc.vp_deleted), tostring(cc.vp_rescued),
            tostring(cc.vf_rescued), tostring(cc.vc_rescued), tostring(cc.polish)) or ""
        report[#report + 1] = string.format(
            "[%s] %s  cur{M=%.6g imp=%.6g sur=%.6g state=%s} 0.6.0{M=%.6g imp=%.6g sur=%.6g} diff=%s%s",
            p.name, verdict, cur.machines, cur.import, cur.surplus, tostring(solution.solver_state),
            v060.machines, v060.import, v060.surplus, #diff > 0 and table.concat(diff, ",") or "-", ccdiag)
        ::continue::
    end

    for n in pairs(solutions) do solutions[n] = nil end
    force_data.research_bonuses = saved_bonuses

    helpers.write_file("bundle16_v060_report.txt", table.concat(report, "\n"))
    if #fails > 0 then
        return "ERROR: " .. #fails .. " unexpected vs 0.6.0: " .. table.concat(fails, " | ")
    end
    return string.format("OK: %d match, %d known-regression, %d skip vs 0.6.0",
        matched_n, diverged_n, skipped)
end

---RCON entry point: runs the SAME comparison as check_bundle16_v060 -- each
---bundle16 problem's tier sums (T / import / surplus / machines) vs the 0.6.0
---baseline, generous REL for degenerate-vertex wobble -- but driven under each of
---the four user-selectable norms (BUNDLE16_NORMS) instead of the cascade. Only the
---solver changes. Because each norm is a different solver, most problems with
---violations diverge from the cascade baseline; those (norm, problem) pairs are
---pinned in BUNDLE16_NORM_XFAIL as expected (XFAIL). Verdict logic mirrors
---check_bundle16_v060 / BUNDLE16_KNOWN_REGRESSIONS:
---  * not pinned + matches  -> MATCH;
---  * pinned + still diverges -> XFAIL (keeps the run GREEN);
---  * pinned + now matches  -> XPASS -> FAIL (remove it);
---  * not pinned + diverges -> a fresh divergence -> FAIL.
---Per-pair report in script-output/bundle16_norms_report.txt (-KeepRun). SKIPs
---without Space Age.
---@return string
function M.check_bundle16_norms()
    if not (script.active_mods["space-age"] and script.active_mods["quality"]) then
        return "SKIP: bundle16 needs Space Age (most recipes are SA-only)"
    end
    local ok, result = pcall(M.check_bundle16_norms_impl)
    if not ok then return "ERROR: bundle16 norms raised: " .. tostring(result) end
    return result
end

---@return string
function M.check_bundle16_norms_impl()
    save.init_force_data(FORCE_INDEX)
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data.solutions
    local payloads = assert(solution_codec.decode(bundle16_shared), "decode failed")

    local saved_bonuses = force_data.research_bonuses
    force_data.research_bonuses = M.bundle16_research_bonuses()

    -- IDENTICAL tier extraction and tolerance to check_bundle16_v060.
    local function tiers(solution)
        local out = { T = 0, import = 0, surplus = 0, machines = 0 }
        local primals = solution.problem and solution.problem.primals or {}
        local x = solution.raw_variables and solution.raw_variables.x or {}
        for key, p in pairs(primals) do
            local v = math.abs(x[key] or 0)
            if p.kind == "elastic" or p.kind == "headroom" then out.T = out.T + v
            elseif p.kind == "shortage_source" or p.kind == "initial_source" then out.import = out.import + v
            elseif p.kind == "surplus_sink" then out.surplus = out.surplus + v
            elseif p.kind == "recipe" then out.machines = out.machines + v end
        end
        return out
    end
    local ABS, REL = 1e-3, 2e-2
    local function near(a, b)
        return math.abs(a - b) <= math.max(ABS, REL * math.max(math.abs(a), math.abs(b)))
    end

    local report, fails = {}, {}
    local matched_n, xfail_n, skipped = 0, 0, 0
    for _, norm in ipairs(BUNDLE16_NORMS) do
        for _, p in ipairs(payloads) do
            local v060 = bundle16_v060_baseline(p.name)

            for n in pairs(solutions) do solutions[n] = nil end
            local name = save.import_solution(solutions, p)
            local solution = assert(solutions[name])
            solution.solver_norm = norm
            solution.solver_state = "ready"
            local steps = 0
            while solution.solver_state == "ready" or solution.solver_state == "calculating" do
                pre_solve.forwerd_solve(force_data, solution)
                steps = steps + 1
                if steps > 5000 then break end
            end

            local cur = tiers(solution)
            if BUNDLE16_SKIP[p.name] or not v060 or v060.state ~= "finished" then
                skipped = skipped + 1
                report[#report + 1] = string.format("[%s/%s] SKIP (state=%s)",
                    norm, p.name, tostring(solution.solver_state))
                goto continue
            end

            local diff = {}
            for _, f in ipairs({ "T", "import", "surplus", "machines" }) do
                if not near(cur[f], v060[f]) then diff[#diff + 1] = f end
            end
            local matched = (solution.solver_state == "finished" and #diff == 0)
            local expected = bundle16_norm_expected(norm, p.name)
            local verdict
            if matched and not expected then
                verdict = "MATCH"; matched_n = matched_n + 1
            elseif (not matched) and expected then
                verdict = "XFAIL"; xfail_n = xfail_n + 1
            elseif matched and expected then
                verdict = "XPASS(remove from BUNDLE16_NORM_XFAIL)"
                fails[#fails + 1] = string.format("%s/%s XPASS (now matches 0.6.0)", norm, p.name)
            else
                verdict = "NEW-DIVERGENCE"
                fails[#fails + 1] = string.format("%s/%s diverges on %s", norm, p.name,
                    #diff > 0 and table.concat(diff, ",") or tostring(solution.solver_state))
            end
            report[#report + 1] = string.format(
                "[%s/%s] %s  cur{M=%.6g imp=%.6g sur=%.6g T=%.6g state=%s} 0.6.0{M=%.6g imp=%.6g sur=%.6g} diff=%s",
                norm, p.name, verdict, cur.machines, cur.import, cur.surplus, cur.T,
                tostring(solution.solver_state), v060.machines, v060.import, v060.surplus,
                #diff > 0 and table.concat(diff, ",") or "-")
            ::continue::
        end
    end

    for n in pairs(solutions) do solutions[n] = nil end
    force_data.research_bonuses = saved_bonuses

    helpers.write_file("bundle16_norms_report.txt", table.concat(report, "\n"))
    if #fails > 0 then
        return "ERROR: " .. #fails .. " unexpected: " .. table.concat(fails, " | ")
    end
    return string.format("OK: %d match, %d xfail, %d skip (%d norms x %d problems)",
        matched_n, xfail_n, skipped, #BUNDLE16_NORMS, #payloads)
end

---RCON entry point: REGRESSION GUARD for the QP (l2 "balanced") warm-start
---divergence. Switching a solution's norm to l2 -- or editing it under l2 --
---re-solves the QP warm-started from the previous packed solution
---(save.update_solver_norm keeps solution.raw_variables). The QP Newton path
---destabilised from that external warm point: it nearly converged, then a free
---recipe column slid to ~1e15 and the solve ran to the iterate limit, reporting a
---fabricated all-zero result (seen in-game on "Begining" after a legacy->l2
---switch). This is ENGINE-ONLY -- the divergence is pairs()-order / IPM-path
---dependent, so the headless suite (stock lua) takes a convergent path and cannot
---reproduce it (the headless test in lp_solver_norms only documents the contract);
---the guard has to run in the engine, which is why it lives here.
---For each bundle16 problem it solves l2 cold (the reference optimum) and l2 warm
---(legacy -> update_solver_norm("l2"), the real UI flow), and FAILS if any warm
---solve does not finish, blows a variable past 1e9, or lands on a different
---machine count than the cold solve. SKIPs without Space Age.
---@return string
function M.check_qp_warmstart()
    if not (script.active_mods["space-age"] and script.active_mods["quality"]) then
        return "SKIP: qp_warmstart needs Space Age (most recipes are SA-only)"
    end
    local ok, result = pcall(M.check_qp_warmstart_impl)
    if not ok then return "ERROR: qp_warmstart raised: " .. tostring(result) end
    return result
end

---@return string
function M.check_qp_warmstart_impl()
    save.init_force_data(FORCE_INDEX)
    local force_data = storage.forces[FORCE_INDEX]
    local solutions = force_data.solutions
    local payloads = assert(solution_codec.decode(bundle16_shared), "decode failed")
    local saved_bonuses = force_data.research_bonuses
    force_data.research_bonuses = M.bundle16_research_bonuses()

    -- machines (sum over recipe columns) and the max |x| over every column.
    local function machines_and_peak(solution)
        local m, peak = 0, 0
        local primals = solution.problem and solution.problem.primals or {}
        local x = solution.raw_variables and solution.raw_variables.x or {}
        for key, p in pairs(primals) do
            local v = math.abs(x[key] or 0)
            if v > peak then peak = v end
            if p.kind == "recipe" then m = m + v end
        end
        return m, peak
    end
    local function drive(solution)
        local steps = 0
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve(force_data, solution)
            steps = steps + 1
            if steps > 5000 then break end
        end
        return steps
    end

    local report, fails = {}, {}
    for _, p in ipairs(payloads) do
        -- Cold reference: a fresh import (no raw_variables) solved straight under l2.
        for n in pairs(solutions) do solutions[n] = nil end
        local cn = save.import_solution(solutions, p)
        local cold = assert(solutions[cn])
        cold.solver_norm = "l2"
        cold.solver_state = "ready"
        local cold_steps = drive(cold)
        local cold_m = machines_and_peak(cold)
        local cold_state = cold.solver_state

        -- Warm: solve legacy, then switch to l2 like the UI (raw_variables kept).
        for n in pairs(solutions) do solutions[n] = nil end
        local wn = save.import_solution(solutions, p)
        local warm = assert(solutions[wn])
        warm.solver_norm = "legacy"
        warm.solver_state = "ready"
        drive(warm)
        save.update_solver_norm(warm, "l2") -- keeps raw_variables: the warm-start
        local warm_steps = drive(warm)
        local warm_m, warm_peak = machines_and_peak(warm)

        local bad = {}
        if warm.solver_state ~= "finished" then
            bad[#bad + 1] = "warm state=" .. tostring(warm.solver_state)
        end
        if warm_peak > 1e9 then
            bad[#bad + 1] = string.format("warm blew up (max|x|=%.3g)", warm_peak)
        end
        -- Same optimum as cold (only meaningful when cold itself finished).
        if cold_state == "finished"
            and math.abs(warm_m - cold_m) > math.max(1e-3, 2e-2 * math.max(warm_m, cold_m)) then
            bad[#bad + 1] = string.format("warm M=%.6g != cold M=%.6g", warm_m, cold_m)
        end
        report[#report + 1] = string.format(
            "[%s] %s  cold{M=%.6g state=%s steps=%d} warm{M=%.6g peak=%.3g state=%s steps=%d}",
            p.name, #bad == 0 and "OK" or "FAIL", cold_m, cold_state, cold_steps,
            warm_m, warm_peak, tostring(warm.solver_state), warm_steps)
        if #bad > 0 then fails[#fails + 1] = p.name .. ": " .. table.concat(bad, "; ") end
    end

    for n in pairs(solutions) do solutions[n] = nil end
    force_data.research_bonuses = saved_bonuses

    helpers.write_file("qp_warmstart_report.txt", table.concat(report, "\n"))
    if #fails > 0 then
        return "ERROR: " .. #fails .. " QP warm-start divergence(s): " .. table.concat(fails, " | ")
    end
    return string.format("OK: %d problems, l2 warm-start converges to the cold optimum", #payloads)
end

---Decode a native share string and write each solution's create_problem input
---(dump_normalized_lines / dump_constraints, both `load()`-able Lua chunks) to
---script-output. Debugging aid for user bug reports: turns an exported solution
---into headless-fixture inputs without any GUI steps, on whatever mod set the
---server was booted with (tests/console.ps1 -Mods ...). Normalization uses the
---smoke force's default research bonuses (no research, only `normal` quality
---unlocked) -- a report reproduced from a researched save may need the bonuses
---adjusted like bundle16_research_bonuses does for quality.
---@param shared string
---@return string
function M.dump_import_normalized(shared)
    save.init_force_data(FORCE_INDEX)
    local payloads, derr = solution_codec.decode(shared)
    if not payloads then
        return "ERROR: decode failed: " .. tostring(derr and derr[1])
    end
    local bonuses = save.default_research_bonuses()
    local written = {}
    for i, p in ipairs(payloads) do
        local lines = pre_solve.to_normalized_production_lines(p.production_lines, bonuses)
        local base = string.format("import_normalized_%d", i)
        helpers.write_file(base .. "_lines.lua", create_problem.dump_normalized_lines(lines))
        helpers.write_file(base .. "_constraints.lua", create_problem.dump_constraints(p.constraints))
        written[#written + 1] = string.format("%s (%q, %d lines, norm=%s)",
            base, p.name, #lines, tostring(p.solver_norm))
    end
    return "OK: " .. table.concat(written, "; ")
end

-- ---- Save and load with a solve in flight -------------------------------------
--
-- Everything a solve keeps between ticks lives on the Solution, in `storage`: a
-- save taken at any tick has to hold enough to carry on, and control.lua's
-- on_load has to put back what a save does not keep (the Problem metatables).
-- The headless suite pins that with a copy of the tables
-- (tests/cases/lp_essential_state_machine.lua, "a save and a load before every
-- tick change nothing"); these two entry points do it with the engine's own
-- serializer and a real second boot. The launcher calls saveload_arm, has the
-- server save, quits it, starts a second server ON THAT SAVE and polls
-- saveload_check.
--
-- saveload_arm drives one solution per case to a chosen stage of the default
-- norm's solve cycle and HOLDS it there by parking solver_state on "freeze"
-- (which the on_tick pump skips), so the save holds exactly that stage whatever
-- tick it is written on. One more solution is left in flight for the pump
-- itself. saveload_check gives each held solution its state back, drives it to
-- the end and compares the plan with an undisturbed solve of the same fixture
-- in the same boot.

---@param solution Solution
---@param recipes string[]
---@param machine string
local function saveload_lines(solution, recipes, machine)
    for _, recipe in ipairs(recipes) do
        assert(prototypes.recipe[recipe], recipe .. " recipe missing -- data_test.lua not loaded?")
        ---@type ProductionLine
        local line = {
            recipe_typed_name = tn.create_typed_name("recipe", recipe),
            machine_typed_name = tn.create_typed_name("machine", machine),
            module_typed_names = {},
            affected_by_beacons = {},
        }
        table.insert(solution.production_lines, line)
    end
end

---@param solution Solution
---@param name string
---@param amount number
---@param limit_type LimitType?
local function saveload_target(solution, name, amount, limit_type)
    ---@type Constraint
    local constraint = {
        type = "item", name = name, quality = "normal",
        limit_type = limit_type or "equal", limit_amount_per_second = amount,
    }
    table.insert(solution.constraints, constraint)
end

-- The line sets. Each takes the default norm through other stages of its cycle:
--   loop    the essential_norm fixture's catalyst loop: classification, one solve.
--   capped  iron-ore -> iron-plate -> iron-gear-wheel with the ore capped at half
--           of what the target needs: the closed build misses the target, its
--           rescue cannot do better, and the solve is repeated with the derived
--           hatches back in ("open"), whose own rescue buys the missing plate.
--   paper   fs-test-paper-*: the target sits on a loop-makeup position and is
--           cheapest to "meet" by bringing it in and letting it out again; both
--           honest plans are solved ("make", "use") and "make" once more to stand.
--   flat    fs-test-flat-*: the plan works a by-product into four times as much
--           surplus at an unavoidable position, so it is held aside and the
--           build is solved once more at one flat dump price; that plan stands.
---@type table<string, fun(solution: Solution)>
local saveload_fixtures = {
    loop = function(solution)
        saveload_lines(solution, { "fs-test-catalyst-a", "fs-test-catalyst-b", "fs-test-catalyst-c" },
            "fs-test-catalyst-machine")
        saveload_target(solution, "copper-cable", 1)
    end,
    capped = function(solution)
        saveload_lines(solution, { "iron-plate" }, "electric-furnace")
        saveload_lines(solution, { "iron-gear-wheel" }, "assembling-machine-2")
        saveload_target(solution, "iron-gear-wheel", 1)
        saveload_target(solution, "iron-ore", 1, "upper")
    end,
    paper = function(solution)
        saveload_lines(solution, { "fs-test-paper-1", "fs-test-paper-2", "fs-test-paper-3", "fs-test-paper-4" },
            "fs-test-paper-machine")
        saveload_target(solution, "iron-gear-wheel", 1)
    end,
    flat = function(solution)
        saveload_lines(solution, { "fs-test-flat-1", "fs-test-flat-2", "fs-test-flat-3", "fs-test-flat-4" },
            "fs-test-flat-machine")
        saveload_target(solution, "iron-gear-wheel", 1)
    end,
}

---A solve that is three iterations into the stage `stage` says it is in.
---@param stage fun(solution: Solution): boolean?
---@return fun(solution: Solution): boolean
local function saveload_solving(stage)
    return function(solution)
        return solution.solver_state == "calculating" and (solution.solver_iteration or 0) >= 3
            and not (solution.essential and solution.essential.job) and stage(solution) == true
    end
end

---@param phase string
---@return fun(solution: Solution): boolean
local function saveload_paper(phase)
    return saveload_solving(function(solution)
        local es = solution.essential
        return es ~= nil and es.paper ~= nil and es.paper.phase == phase
    end)
end

-- The stages a solution is held in, in the order they are armed. `work` shrinks
-- the classification's slice for the arming boot only, so that a three-line
-- fixture has a job left to hold (the knob is module state, not storage: the
-- second boot finishes the job at the shipped slice).
---@type { name: string, fixture: string, work: number?, hold: fun(solution: Solution): boolean }[]
local SAVELOAD_CASES = {
    { name = "classification", fixture = "loop", work = 64, hold = function(solution)
        local es = solution.essential
        return solution.solver_state == "calculating" and es ~= nil and es.job ~= nil and (es.job.work or 0) > 64
    end },
    { name = "first_solve", fixture = "loop", hold = saveload_solving(function(solution)
        return solution.target_rescue == nil
    end) },
    { name = "target_rescue", fixture = "capped", hold = saveload_solving(function(solution)
        local rescue = solution.target_rescue
        return rescue ~= nil and rescue.phase == "stage1" and not solution.essential.open
    end) },
    { name = "reopened_solve", fixture = "capped", hold = saveload_solving(function(solution)
        return solution.essential.open == true
    end) },
    { name = "paper_make", fixture = "paper", hold = saveload_paper("make") },
    { name = "paper_use", fixture = "paper", hold = saveload_paper("use") },
    { name = "paper_settle", fixture = "paper", hold = saveload_paper("settle") },
    -- The plan of the price table is held aside here (Solution.essential_held):
    -- the one stage whose save carries a second Problem.
    { name = "flat_solve", fixture = "flat", hold = saveload_solving(function(solution)
        local es = solution.essential
        return es ~= nil and es.flat ~= nil and es.flat.phase == "solve"
            and solution.essential_held ~= nil
    end) },
}
-- The solution left in flight for the on_tick pump: the longest cycle.
local SAVELOAD_LIVE = { name = "live", fixture = "paper", hold = saveload_paper("make") }

---@param solutions table<string, Solution>
---@param case { name: string, fixture: string }
---@param prefix string
---@return Solution
local function saveload_new(solutions, case, prefix)
    local solution = assert(solutions[save.new_solution(solutions, prefix .. case.name)])
    assert(solution.solver_norm == save.default_solver_norm and solution.solver_norm == "essential",
        "a new solution is not on the essential norm: " .. tostring(solution.solver_norm))
    saveload_fixtures[case.fixture](solution)
    solution.solver_state = "ready"
    return solution
end

---Call forwerd_solve as the on_tick pump does until the solve ends or `stop`
---says so.
---@param force_data ForceLocalData
---@param solution Solution
---@param stop (fun(solution: Solution): boolean)?
---@return boolean stopped
local function saveload_drive(force_data, solution, stop)
    local ticks = 0
    while solution.solver_state == "ready" or solution.solver_state == "calculating" do
        pre_solve.forwerd_solve(force_data, solution)
        if stop and stop(solution) then return true end
        ticks = ticks + 1
        assert(ticks <= 20000, "the solve did not settle after 20000 ticks")
    end
    return false
end

---RCON entry point (first boot): arm the cases above. Returns "OK: ..." or
---"ERROR: <detail>"; the launcher then saves the map.
---@return string
function M.saveload_arm()
    local ok, result = pcall(function()
        save.init_force_data(FORCE_INDEX)
        local force_data = storage.forces[FORCE_INDEX]
        local solutions = force_data.solutions
        for name in pairs(solutions) do solutions[name] = nil end

        local knobs = pre_solve.essential_tuning
        local shipped_work = knobs.work_per_tick
        local held = {}
        for _, case in ipairs(SAVELOAD_CASES) do
            local solution = saveload_new(solutions, case, "saveload_")
            knobs.work_per_tick = case.work or shipped_work
            local done, reached = pcall(saveload_drive, force_data, solution, case.hold)
            knobs.work_per_tick = shipped_work
            if not done then error(case.name .. ": " .. tostring(reached), 0) end
            if not reached then
                error(case.name .. ": the solve ended (" .. tostring(solution.solver_state) ..
                    ") without passing the stage to hold it in", 0)
            end
            held[#held + 1] = { case = case.name, solution = solution.name, state = solution.solver_state }
            solution.solver_state = "freeze"
        end

        local live = saveload_new(solutions, SAVELOAD_LIVE, "saveload_")
        if not saveload_drive(force_data, live, SAVELOAD_LIVE.hold) then
            error("live: the solve ended before it could be left in flight", 0)
        end
        storage.smoke_saveload = { held = held, live = live.name }
        return "OK: " .. #held .. " solves held, 1 in flight"
    end)
    return ok and result or ("ERROR: saveload_arm: " .. tostring(result))
end

---The plan of `solution` against the plan of an undisturbed solve of the same
---fixture.
---@param solution Solution
---@param reference Solution
---@return string? problem
---@return integer same Variables with the very same value.
---@return integer count
local function saveload_compare(solution, reference)
    if solution.solver_state ~= reference.solver_state then
        return "ended " .. tostring(solution.solver_state) .. ", the undisturbed solve " ..
            tostring(reference.solver_state), 0, 0
    end
    local x = solution.raw_variables and solution.raw_variables.x or {}
    local expected = reference.raw_variables and reference.raw_variables.x or {}
    local same, count = 0, 0
    for key, value in pairs(expected) do
        count = count + 1
        local got = x[key]
        if got == value then
            same = same + 1
        elseif not got or math.abs(got - value) > 1e-9 * math.max(1, math.abs(value)) then
            return key .. " = " .. tostring(got) .. ", the undisturbed solve has " .. tostring(value), same, count
        end
    end
    for key in pairs(x) do
        if expected[key] == nil then return key .. " is not a variable of the undisturbed solve", same, count end
    end
    return nil, same, count
end

-- Whether saveload_check has seen the solution saved in flight still in flight.
-- Kept outside `storage` on purpose: it is a fact about this boot.
local saveload_seen_in_flight = false

---RCON entry point (second boot, on the save): "WAIT: ..." while the on_tick
---pump is still on the solution that was saved in flight, then "OK: ..." or
---"ERROR: <detail>".
---@return string
function M.saveload_check()
    local ok, result = pcall(function()
        local record = storage.smoke_saveload
        if not record then error("the save holds no armed cases", 0) end
        local force_data = assert(storage.forces[FORCE_INDEX], "no force data in the save")
        local solutions = force_data.solutions

        local live = assert(solutions[record.live], "the solution saved in flight is gone")
        if live.solver_state == "ready" or live.solver_state == "calculating" then
            saveload_seen_in_flight = true
            return "WAIT: the pump is on the solution saved in flight (" .. tostring(live.solver_state) .. ")"
        end
        if not saveload_seen_in_flight then
            error("the solution left in flight had ended (" .. tostring(live.solver_state) ..
                ") by the first look after the load: the save did not catch it in flight", 0)
        end

        local cases = { [SAVELOAD_LIVE.name] = SAVELOAD_LIVE }
        for _, case in ipairs(SAVELOAD_CASES) do cases[case.name] = case end
        local references = {}
        local function reference_of(case)
            local reference = references[case.fixture]
            if not reference then
                reference = saveload_new(solutions, { name = case.fixture, fixture = case.fixture }, "saveload_reference_")
                saveload_drive(force_data, reference)
                references[case.fixture] = reference
            end
            return reference
        end

        local same_total, count_total = 0, 0
        local function compare(name, solution, case)
            local problem, same, count = saveload_compare(solution, reference_of(case))
            if problem then error(name .. ": " .. problem, 0) end
            if solution.solver_state ~= "finished" then
                error(name .. ": ended " .. tostring(solution.solver_state), 0)
            end
            same_total, count_total = same_total + same, count_total + count
        end

        for _, entry in ipairs(record.held) do
            local case = assert(cases[entry.case], "unknown case " .. tostring(entry.case))
            local solution = assert(solutions[entry.solution], entry.case .. ": the held solution is gone")
            if solution.solver_state ~= "freeze" then
                error(entry.case .. ": the held solution was touched (" .. tostring(solution.solver_state) .. ")", 0)
            end
            solution.solver_state = entry.state
            if not case.hold(solution) then
                error(entry.case .. ": the save does not hold the stage the solve was in", 0)
            end
            saveload_drive(force_data, solution)
            compare(entry.case, solution, case)
        end
        compare(SAVELOAD_LIVE.name, live, SAVELOAD_LIVE)

        for _, reference in pairs(references) do solutions[reference.name] = nil end
        storage.smoke_saveload = nil
        return string.format("OK: %d held solves and the one in flight end on the undisturbed plan (%d of %d values bit-identical)",
            #record.held, same_total, count_total)
    end)
    return ok and result or ("ERROR: saveload_check: " .. tostring(result))
end

---Register the remote interface the launcher calls. Interface names share a
---flat namespace across mods, so it carries the factory_solver_ prefix. Remote
---interfaces are not persisted across save/load, so this must run on every load
----- control.lua calls it from its main chunk (which it does only for the
---smoke_rcon scenario).
function M.register()
    remote.add_interface("factory_solver_smoke", {
        setup = M.setup,
        state = M.state,
        check_read_side = M.check_read_side,
        check_catalyst_reclassify = M.check_catalyst_reclassify,
        check_cascade_vp = M.check_cascade_vp,
        check_cascade_vc = M.check_cascade_vc,
        cascade_summary = M.cascade_summary,
        check_bundle16_codecs = M.check_bundle16_codecs,
        bundle16_drop_report = M.bundle16_drop_report,
        dump_bundle16_normalized = M.dump_bundle16_normalized,
        dump_import_normalized = M.dump_import_normalized,
        check_bundle16_v060 = M.check_bundle16_v060,
        check_bundle16_norms = M.check_bundle16_norms,
        check_qp_warmstart = M.check_qp_warmstart,
        check_target_rescue = M.check_target_rescue,
        check_l2_compress = M.check_l2_compress,
        check_essential_norm = M.check_essential_norm,
        check_surplus_allowed = M.check_surplus_allowed,
        check_purchase_allowed = M.check_purchase_allowed,
        check_force_caches = M.check_force_caches,
        check_relation_split = M.check_relation_split,
        check_fuel_reconciliation = M.check_fuel_reconciliation,
        check_fluid_fuel_temperature_variants = M.check_fluid_fuel_temperature_variants,
        check_fixed_recipe_machine = M.check_fixed_recipe_machine,
        check_ingredient_count_machine = M.check_ingredient_count_machine,
        check_multi_category_recipe = M.check_multi_category_recipe,
        check_shared_fixed_recipe_machine = M.check_shared_fixed_recipe_machine,
        check_required_fluid_mining = M.check_required_fluid_mining,
        check_quality_module_slots = M.check_quality_module_slots,
        check_lab_pack_capacity = M.check_lab_pack_capacity,
        check_offshore_pump_filter = M.check_offshore_pump_filter,
        profile_picker_filter = M.profile_picker_filter,
        profile_picker_prep = M.profile_picker_prep,
        saveload_arm = M.saveload_arm,
        saveload_check = M.saveload_check,
    })
end

return M
