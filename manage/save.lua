local flib_table = require "__flib__/table"
local flib_math = require "__flib__/math"
local fs_util = require "fs_util"
local acc = require "manage/accessor"
local external_recipes = require "manage/external_recipes"
local preset = require "manage/preset"
local relation = require "manage/relation"
local tn = require "manage/typed_name"
local problem_generator = require "solver/problem_generator"
local vk = require "solver/var_key"

-- See control.lua for why __DebugAdapter is mirrored as a local snapshot.
local __DebugAdapter = _G["__DebugAdapter"]

local M = {}

---The norm a NEW solution is solved under (M.new_solution, and an imported
---share string that names none). "essential": imports only where the line set
---structurally cannot make a material. It replaced the gated "legacy" solver
---as the default after both were audited on 9796 explorer problems
---(tests/audit; docs/research/essential-default.md). Solutions that already
---exist keep the norm they carry -- see the backfill in M.reinit_force_data.
---@type SolverNorm
M.default_solver_norm = "essential"

---comment
---@param player_index integer
function M.init_player_data(player_index)
    if not storage.players[player_index] then
        storage.players[player_index] = {
            selected_solution = "",
            selected_filter_type = "item",
            selected_filter_group = {
                item = "",
                fluid = "",
                recipe = "",
                virtual_recipe = "",
            },
            unresearched_craft_visible = __DebugAdapter ~= nil,
            hidden_craft_visible = __DebugAdapter ~= nil,
            time_scale = "minute",
            amount_unit = "time",
            build_assistant_mode = "manual",
            presets = {
                fuel = preset.create_fuel_presets(),
                fluid_fuel = preset.create_fluid_fuel_preset(),
                resource = preset.create_resource_presets(),
                machine = preset.create_machine_presets(),
                pump = preset.create_pump_presets(),
                lab = preset.create_lab_presets(),
                fixed_recipe = preset.create_fixed_recipe_presets(),
                plant_tower = preset.create_plant_tower_presets(),
            },
            opened_gui = {},
        }
    end
end

---comment
---@param player_index integer
function M.reinit_player_data(player_index)
    ---@diagnostic disable: undefined-field
    ---@diagnostic disable: inject-field
    local player_data = storage.players[player_index]
    if player_data then
        if not fs_util.scale_per_second[player_data.time_scale] then
            player_data.time_scale = "minute"
        end
        if false then
            player_data.amount_unit = "time"
        end
        -- Build assistant gained a mode switch (manual / blueprint) after some
        -- saves were created. Backfill to "manual" so old saves match the new
        -- new-game default rather than rendering with a nil mode.
        if not player_data.build_assistant_mode then
            player_data.build_assistant_mode = "manual"
        end
        -- The picker's External tab went with its recipes.
        if player_data.selected_filter_type == "external" then
            player_data.selected_filter_type = "item"
        end
        player_data.selected_filter_group.external = nil
        local presets = player_data.presets
        if presets then
            presets.fuel = preset.create_fuel_presets(presets.fuel)
            presets.fluid_fuel = preset.create_fluid_fuel_preset(presets.fluid_fuel)
            presets.resource = preset.create_resource_presets(presets.resource)
            presets.machine = preset.create_machine_presets(presets.machine)
            presets.pump = preset.create_pump_presets(presets.pump)
            presets.lab = preset.create_lab_presets(presets.lab)
            presets.fixed_recipe = preset.create_fixed_recipe_presets(presets.fixed_recipe)
            presets.plant_tower = preset.create_plant_tower_presets(presets.plant_tower)
        else
            player_data.presets = {
                fuel = preset.create_fuel_presets(player_data.fuel_presets),
                fluid_fuel = preset.create_fluid_fuel_preset(),
                resource = preset.create_resource_presets(player_data.resource_presets),
                machine = preset.create_machine_presets(player_data.machine_presets),
                pump = preset.create_pump_presets(),
                lab = preset.create_lab_presets(),
                fixed_recipe = preset.create_fixed_recipe_presets(),
                plant_tower = preset.create_plant_tower_presets(),
            }
            player_data.fuel_presets = nil
            player_data.resource_presets = nil
            player_data.machine_presets = nil
        end

        -- Older saves predate the Shift+Click clipboard. Leave it nil so the
        -- next paste shows "Nothing to paste" rather than reviving stale data.
        -- When a clipboard does exist, re-run typed_name_migration over every
        -- TypedName so quality renames (etc.) don't ghost-survive in saved
        -- player state.
        local clipboard = player_data.machine_clipboard
        if clipboard then
            tn.typed_name_migration(clipboard.machine_typed_name)
            tn.typed_name_migration(clipboard.fuel_typed_name)
            for _, typed_name in pairs(clipboard.module_typed_names) do
                tn.typed_name_migration(typed_name)
            end
            for _, affected in ipairs(clipboard.affected_by_beacons) do
                tn.typed_name_migration(affected.beacon_typed_name)
                for _, typed_name in pairs(affected.module_typed_names) do
                    tn.typed_name_migration(typed_name)
                end
            end
        end
        tn.typed_name_migration(player_data.module_clipboard)
    else
        M.init_player_data(player_index)
    end
    ---@diagnostic enable: undefined-field
    ---@diagnostic enable: inject-field
end

---Build a zeroed ResearchBonuses. Opt-in by design: the solver only sees
---research bonuses after the user explicitly clicks Apply in the dialog, so
---both fresh saves and migrated saves start with everything at 0 (and only
---"normal" quality unlocked). Quality expansion is similarly gated until the
---user opts in via the dialog.
---@return ResearchBonuses
function M.default_research_bonuses()
    return {
        recipe_productivity = {},
        mining_drill_productivity = 0,
        laboratory_productivity = 0,
        laboratory_speed = 0,
        beacon_distribution = 0,
        research_unit_energy = 30,
        unlocked_qualities = { normal = true },
    }
end

---comment
---@param force_index integer
function M.init_force_data(force_index)
    if not storage.forces[force_index] then
        storage.forces[force_index] = {
            relation_to_recipes = { enabled_recipe = {}, item = {}, fluid = {}, virtual_recipe = {}, virtual_recipe_researched = {}, recipes_by_category = {}, contributes = {} },
            relation_to_recipes_needs_updating = true,
            -- nil while no tick-split build is in flight; set by save.advance_relation_builds.
            relation_build = nil,
            group_infos = { item = {}, fluid = {}, recipe = {}, virtual_recipe = {} },
            group_infos_needs_updating = true,
            solutions = {},
            research_bonuses = M.default_research_bonuses(),
        }
    end
end

---Rename the prototypes the solutions of a force refer to, after the game or a
---mod renamed them. Runs before reinit_force_data, which resolves the names.
---@param force_index integer
---@param migrations { [string]: { [string]: string } } ConfigurationChangedData.migrations
function M.follow_prototype_renames(force_index, migrations)
    local force_data = storage.forces[force_index]
    if not force_data then
        return
    end
    ---@param typed_name TypedName?
    local function follow(typed_name)
        tn.follow_prototype_rename(typed_name, migrations)
        external_recipes.follow_prototype_rename(typed_name, migrations)
    end
    for _, solution in pairs(force_data.solutions) do
        -- The machine counts are keyed by the recipe, and a frozen solution
        -- never gets them from a new solve, so they move along.
        local counts = solution.quantity_of_machines_required
        local moved = {}
        for _, line in ipairs(solution.production_lines) do
            local old_key = tn.typed_name_to_variable_name(line.recipe_typed_name)
            follow(line.recipe_typed_name)
            local new_key = tn.typed_name_to_variable_name(line.recipe_typed_name)
            if new_key ~= old_key then
                moved[old_key] = new_key
            end
            follow(line.machine_typed_name)
            follow(line.fuel_typed_name)
            for _, typed_name in pairs(line.module_typed_names or {}) do
                follow(typed_name)
            end
            for _, affected in ipairs(line.affected_by_beacons or {}) do
                follow(affected.beacon_typed_name)
                for _, typed_name in pairs(affected.module_typed_names or {}) do
                    follow(typed_name)
                end
            end
        end
        if next(moved) then
            local renamed = {}
            for key, count in pairs(counts) do
                renamed[moved[key] or key] = count
            end
            solution.quantity_of_machines_required = renamed
        end
        for _, constraint in ipairs(solution.constraints) do
            follow(constraint)
        end
        for _, typed_name in ipairs(solution.surplus_allowed or {}) do
            follow(typed_name)
        end
        for _, typed_name in ipairs(solution.purchase_allowed or {}) do
            follow(typed_name)
        end
    end
end

---comment
---@param force_index integer
---@return integer external_solution_count  Solutions whose External source / sink recipes became allowances.
function M.reinit_force_data(force_index)
    local external_solution_count = 0
    ---@diagnostic disable: undefined-field
    ---@diagnostic disable: inject-field
    local force_data = storage.forces[force_index]
    if force_data then
        force_data.relation_to_recipes_needs_updating = true
        -- Drop any in-flight tick-split build: it snapshotted the old recipe set,
        -- which a config change may have altered. The needs_updating flag above
        -- re-fires a fresh build on the next on_tick.
        force_data.relation_build = nil
        force_data.group_infos_needs_updating = true

        -- Older saves predate research_bonuses. Initialize to zeros so the
        -- ongoing behavior is unchanged unless the user opens the dialog and
        -- opts in. LuaForce values are deliberately not snapshotted here.
        if not force_data.research_bonuses then
            force_data.research_bonuses = M.default_research_bonuses()
        end
        -- Saves opted in before research_unit_energy existed still have the
        -- field nil, which would silently fall back to "no scaling" in the
        -- lab branch of get_crafting_speed. Backfill with the 30s default so
        -- the opted-in user gets the new behaviour without having to reopen
        -- the dialog and re-Sync.
        if force_data.research_bonuses and not force_data.research_bonuses.research_unit_energy then
            force_data.research_bonuses.research_unit_energy = 30
        end

        for _, solution in pairs(force_data.solutions) do
            for _, line in ipairs(solution.production_lines) do
                tn.typed_name_migration(line.recipe_typed_name)
                tn.typed_name_migration(line.machine_typed_name)
                tn.typed_name_migration(line.fuel_typed_name)

                -- Pre-machine-picker offshore-pump recipes were keyed
                -- <pump>{pump}:{tile}; the new form is <pump>{tile}, with
                -- the pump moved into machine_typed_name (already migrated
                -- above) and dispatched dynamically by pumped_fluid_name.
                local recipe_name = line.recipe_typed_name.name
                local _, tile_name = recipe_name:match("^(<pump>[^:]+):(.+)$")
                if tile_name then
                    line.recipe_typed_name.name = "<pump>" .. tile_name
                end

                -- Legacy lines may hold a bare or range-only fluid fuel
                -- TypedName. Reconcile it to the machine's current acceptance
                -- range, the same way runtime does: an in-range single-temp pick
                -- is preserved (e.g. an interop import), while a bare / stale /
                -- out-of-range one snaps to the acceptance range (the default).
                if line.fuel_typed_name and line.fuel_typed_name.type == "fluid" then
                    local machine = tn.typed_name_to_machine(line.machine_typed_name)
                    line.fuel_typed_name = acc.reconcile_fluid_fuel_for_machine(
                        line.fuel_typed_name, machine)
                end

                if line.module_names then
                    local module_typed_names = {}
                    for _, name in pairs(line.module_names) do
                        local typed_name = tn.create_typed_name("item", name)
                        table.insert(module_typed_names, typed_name)
                    end
                    line.module_typed_names = module_typed_names
                    line.module_names = nil
                else
                    for _, typed_name in pairs(line.module_typed_names) do
                        tn.typed_name_migration(typed_name)
                    end
                end

                for _, affected in ipairs(line.affected_by_beacons) do
                    if affected.beacon_name then
                        affected.beacon_typed_name = tn.create_typed_name("machine", affected.beacon_name)
                        affected.beacon_name = nil
                    else
                        tn.typed_name_migration(affected.beacon_typed_name)
                    end

                    if affected.module_names then
                        local module_typed_names = {}
                        for _, name in pairs(affected.module_names) do
                            local typed_name = tn.create_typed_name("item", name)
                            table.insert(module_typed_names, typed_name)
                        end
                        affected.module_typed_names = module_typed_names
                        affected.module_names = nil
                    else
                        for _, typed_name in pairs(affected.module_typed_names) do
                            tn.typed_name_migration(typed_name)
                        end
                    end
                end
            end
            
            for _, constraint in ipairs(solution.constraints) do
                tn.typed_name_migration(constraint)
                if constraint.type == "virtual_recipe" then
                    local _, tile_name = constraint.name:match("^(<pump>[^:]+):(.+)$")
                    if tile_name then
                        constraint.name = "<pump>" .. tile_name
                    end
                end
            end

            for _, typed_name in ipairs(solution.surplus_allowed or {}) do
                tn.typed_name_migration(typed_name)
            end
            for _, typed_name in ipairs(solution.purchase_allowed or {}) do
                tn.typed_name_migration(typed_name)
            end
            solution.surplus_baseline = nil
            -- Read off the plan before the change, under the names of before.
            solution.idle_reasons = nil
            solution.idle_probes = nil
            solution.idle_causes = nil

            -- Phase 4 / 5 (fluid temperature dimension) changed the LP variable
            -- name format for fluids. Any cached Problem holds variable keys in
            -- the old format and would silently mismatch the next solve. Discard
            -- the cache and let on_tick rebuild it; raw_variables (warm-start
            -- vector) is keyed by the same names, so drop it too.
            solution.problem = nil
            solution.raw_variables = nil
            -- A configuration change is a fresh solve: drop any in-flight
            -- observe-price plan or cascade staged-rescue state (and their
            -- restart flags) so the rebuild below starts from a clean baseline
            -- instead of resuming a stale plan whose variable keys -- or the
            -- cascade's PackedVariables snapshot -- may no longer match.
            solution.observe_price = nil
            solution.op_restart = nil
            solution.cascade = nil
            solution.cc_restart = nil
            solution.linf = nil
            solution.lf_restart = nil
            solution.placement = nil
            solution.pm_restart = nil
            -- The essential-set classification (and a job in flight) is keyed
            -- by variable names and laid out by the module version that wrote
            -- it: drop it (and its solve cycle) and let the rebuild classify
            -- again.
            solution.essential = nil
            solution.es_restart = nil
            -- solver_norm gained later: older saves lack it. Backfill it so
            -- the dispatch (manage/pre_solve.lua) always reads a valid norm.
            -- A solution without one was solved by the gated solver, the only
            -- one there was, so that is what it keeps: an update of the mod
            -- must not change a plan the user already built to (the default
            -- of a NEW solution is M.default_solver_norm). Unlike the
            -- in-flight state above this is a user knob, so an existing
            -- choice is preserved.
            solution.solver_norm = solution.solver_norm or "legacy"
            -- A frozen solution's counts came from an external solver, not from
            -- a Problem this configuration built, so there is nothing to
            -- re-solve -- keep it frozen through the migration.
            if solution.solver_state ~= "freeze" then
                solution.solver_state = "ready"
            end
            -- Normalize any legacy numeric solver_state from a save written
            -- before the integer iteration counter was split out into its own
            -- field. A "ready" solution ignores solver_iteration until the
            -- solver sets it to 1.
            solution.solver_iteration = nil

            -- Last: it folds the lines, so it needs them in today's shape.
            if external_recipes.migrate_solution(solution, force_data.research_bonuses) then
                external_solution_count = external_solution_count + 1
            end
        end
    else
        M.init_force_data(force_index)
    end
    return external_solution_count
    ---@diagnostic enable: undefined-field
    ---@diagnostic enable: inject-field
end

---@param solution Solution
local function resetup_solution_metatable(solution)
    if solution.problem then
        problem_generator.setup_metatable(solution.problem)
        -- The reduced problem (proportional row reduction) is a second
        -- Problem riding on solution.problem; it needs its metatable
        -- re-attached too so a solve resumed after load can call its
        -- generate_* / make_* methods.
        if solution.problem.reduced then
            problem_generator.setup_metatable(solution.problem.reduced)
        end
    end
    -- The baseline held aside by an in-flight L2 mode compression
    -- (manage/pre_solve.lua M.l2_compress_step) is a third Problem; it
    -- needs its metatable back so a restore after load can serve
    -- filter_result / UI reads.
    local lc = solution.l2_compress
    if lc and lc.saved and lc.saved.problem then
        problem_generator.setup_metatable(lc.saved.problem)
    end
    -- The base answer held by an in-flight sparse placement
    -- (manage/pre_solve.lua M.placement_step) is a Problem too.
    local pm = solution.placement
    if pm and pm.saved and pm.saved.problem then
        problem_generator.setup_metatable(pm.saved.problem)
    end
    -- The plan of the price table held aside while the essential norm solves
    -- its flat-price second opinion (manage/pre_solve.lua
    -- M.essential_plan_step) is a Problem as well, with its reduced problem.
    local held = solution.essential_held
    if held and held.problem then
        problem_generator.setup_metatable(held.problem)
        if held.problem.reduced then
            problem_generator.setup_metatable(held.problem.reduced)
        end
    end
end

---comment
---@param force_data ForceLocalData
function M.resetup_force_data_metatable(force_data)
    if force_data then
        for _, solution in pairs(force_data.solutions) do
            resetup_solution_metatable(solution)
            -- The plan a marked solution is compared with is solved by the same
            -- pump and can be in flight across a save too.
            if solution.surplus_baseline then
                resetup_solution_metatable(solution.surplus_baseline)
            end
            -- So are the probes of its idle lines.
            for _, probe in ipairs(solution.idle_probes or {}) do
                resetup_solution_metatable(probe)
            end
        end
    end
end

---comment
---@param player_index integer
---@return PlayerLocalData
function M.get_player_data(player_index)
    return storage.players[player_index]
end

---comment
---@param player_index integer
---@return table<string, Solution>
function M.get_solutions(player_index)
    local force_index = game.players[player_index].force_index
    return storage.forces[force_index].solutions
end

---comment
---@param player_index integer
---@return Solution?
function M.get_selected_solution(player_index)
    local force_index = game.players[player_index].force_index
    local player_data = storage.players[player_index]
    return storage.forces[force_index].solutions[player_data.selected_solution]
end

---Whether `solution` still has a solve (or solve stage) in flight. Mirrors
---manage/pre_solve.lua M.find_the_need_for_solve's own pump condition:
---"calculating" is a solve in progress, and "ready" is a settled stage
---waiting for the NEXT stage's solve to be picked up (target rescue / linf /
---L2 mode compression / cascade all re-arm "ready" between stages, often
---while leaving the previous stage's raw_variables in place as a warm-start
---seed or restore fallback). Both states mean the currently-held
---raw_variables can be a stale placeholder, not the pipeline's real answer --
---GUI result panels must not render (or must hold their last render) until
---this returns false.
---@param solution Solution
---@return boolean
function M.is_solving(solution)
    return solution.solver_state == "calculating" or solution.solver_state == "ready"
end

---Enumerate every recipe that has at least one technology effect of type
---`change-recipe-productivity`. Stable across forces (data-stage prototype
---scan), so the dialog can render a fixed row list and Sync can iterate over
---the same recipe set.
---@return string[]
function M.list_productivity_research_recipes()
    local seen = {}
    local result = {}
    for _, tech in pairs(prototypes.technology) do
        for _, effect in ipairs(tech.effects or {}) do
            if effect.type == "change-recipe-productivity" and effect.recipe then
                if not seen[effect.recipe] then
                    seen[effect.recipe] = true
                    table.insert(result, effect.recipe)
                end
            end
        end
    end
    table.sort(result)
    return result
end

---Round-trip through %g so float noise from research-unit additions
---(e.g. 0.10000000149012) lands on the same value as the user would have
---typed (0.1). The discarded tail is ~1e-9, well below the LP tolerance,
---so this is cosmetic from the solver's standpoint but keeps the dialog's
---displayed text and the committed snapshot identical.
---@param value number
---@return number
local function cleanup_float(value)
    return tonumber(string.format("%g", value)) or 0
end

---Snapshot the current LuaForce research-bonus values into a fresh
---ResearchBonuses table. Reading individual force properties by name is
---deterministic across clients (per-name lookups, no iteration over engine
---tables), so this is safe to call from a lockstep GUI handler.
---@param force LuaForce
---@return ResearchBonuses
function M.snapshot_force_research_bonuses(force)
    local bonuses = M.default_research_bonuses()
    bonuses.mining_drill_productivity = cleanup_float(force.mining_drill_productivity_bonus)
    bonuses.laboratory_productivity = cleanup_float(force.laboratory_productivity_bonus)
    bonuses.laboratory_speed = cleanup_float(force.laboratory_speed_modifier)
    bonuses.beacon_distribution = cleanup_float(force.beacon_distribution_modifier)
    -- research_unit_energy is per-technology, so we snapshot the active
    -- research's value (or 30s as the vanilla automation-science-pack default
    -- when no research is queued). The runtime field returns ticks at the
    -- baseline lab power draw, so we divide by acc.second_per_tick (=60 here)
    -- to land on the seconds-per-unit semantics the rest of the mod uses.
    -- cleanup_float is unnecessary: the value is read directly from the
    -- prototype, not accumulated through additive deltas the way the
    -- modifier-based scalars above are.
    local rue_ticks = force.current_research and force.current_research.research_unit_energy
    bonuses.research_unit_energy = rue_ticks and (rue_ticks / acc.second_per_tick) or 30

    for _, recipe_name in ipairs(M.list_productivity_research_recipes()) do
        local raw = force.recipes[recipe_name] and force.recipes[recipe_name].productivity_bonus or 0
        local value = cleanup_float(raw)
        if value ~= 0 then
            bonuses.recipe_productivity[recipe_name] = value
        end
    end

    bonuses.unlocked_qualities = { normal = true }
    for _, quality in pairs(prototypes.quality) do
        if not quality.hidden and force.is_quality_unlocked(quality) then
            bonuses.unlocked_qualities[quality.name] = true
        end
    end

    return bonuses
end

---Commit a new ResearchBonuses snapshot into the force and mark every
---solution as needing a fresh solve. Heavy IPM work is deferred to
---`on_tick` so the click handler itself stays cheap (multiplayer lockstep
---would otherwise pay the convergence cost on every client at the same
---tick).
---@param force_data ForceLocalData
---@param new_bonuses ResearchBonuses
function M.apply_research_bonuses(force_data, new_bonuses)
    force_data.research_bonuses = new_bonuses
    for _, solution in pairs(force_data.solutions) do
        solution.problem = nil
        solution.raw_variables = nil
        -- New bonuses change recipe amounts, so re-solve fresh: drop any in-flight
        -- observe-price plan so it does not resume against the rebuilt problem.
        solution.observe_price = nil
        solution.op_restart = nil
        -- Externally solved snapshots are not re-solvable; they stay frozen
        -- (their displayed totals may diverge from the new bonuses -- frozen
        -- data is the importer's responsibility).
        if solution.solver_state ~= "freeze" then
            solution.solver_state = "ready"
        end
    end
end

---comment
---@param player_index integer
---@return ResearchBonuses
function M.get_research_bonuses(player_index)
    local force_index = game.players[player_index].force_index
    return storage.forces[force_index].research_bonuses
end

---Incrementally apply a technology's recipe unlocks/reverts to a force's
---relation_to_recipes, instead of the full reinit_force_data rebuild (which would
---also rebuild the recipe-set lists and walk every solution for migration).
---`now_enabled` is true for on_research_finished, false for on_research_reversed.
---Skipped when the cache hasn't been built yet -- a full build is already pending
---and will reflect the unlock when it runs.
---@param force_index integer
---@param recipe_names string[]
---@param now_enabled boolean
function M.apply_research_change(force_index, recipe_names, now_enabled)
    local force_data = storage.forces[force_index]
    if not force_data or force_data.relation_to_recipes_needs_updating then
        return
    end
    local build = force_data.relation_build
    if build then
        -- A tick-split build is mid-flight. While it is still listing, the partial
        -- rel has empty contributes for not-yet-listed recipes, so an incremental
        -- apply would miscount -- skip; the finalize_real phase reads the live
        -- enabled flag and credits this research then. Once listing is done
        -- (structure_ready) the rel is structurally complete, so apply to the
        -- in-flight rel the finalize phases are filling. Their credits are guarded
        -- (idempotent), so the interleave converges; group_infos is rebuilt after the
        -- build (group_infos_needs_updating), hence nil here.
        if not build.structure_ready then return end
        relation.apply_research_change(build.rel, nil, force_index, recipe_names, now_enabled)
        return
    end
    -- Patch group_infos in lockstep when it is already built; if it isn't, pass
    -- nil and leave the full rebuild pending (it will reflect the unlock).
    local group_infos = (not force_data.group_infos_needs_updating) and force_data.group_infos or nil
    relation.apply_research_change(force_data.relation_to_recipes, group_infos, force_index, recipe_names, now_enabled)
end

---on_tick driver for the tick-split relation build. Advances at most one force per
---tick (like find_the_need_for_solve): fires a build for the first force whose
---cache is stale, or steps the one already in flight. The synchronous fallback in
---get_relation_to_recipes covers a GUI that needs the cache sooner.
---@return boolean advanced True if a build was fired or stepped this tick.
function M.advance_relation_builds()
    for _, force in pairs(game.forces) do
        local force_data = storage.forces[force.index]
        if force_data then
            if force_data.relation_to_recipes_needs_updating and not force_data.relation_build then
                -- Fire: clear needs_updating now so get_relation_to_recipes routes
                -- to the relation_build fallback (not a second synchronous build)
                -- and apply_research_change skips on relation_build instead.
                force_data.relation_to_recipes_needs_updating = false
                force_data.relation_build = relation.build_relation_init()
                return true
            end
            if force_data.relation_build then
                local rel = relation.advance_relation_build(force_data.relation_build, force.index)
                if rel then
                    force_data.relation_to_recipes = rel
                    force_data.relation_build = nil
                    -- craftable_count moved, so the group counts are stale.
                    force_data.group_infos_needs_updating = true
                end
                return true
            end
        end
    end
    return false
end

---comment
---@param player_index integer
---@return RelationToRecipes
function M.get_relation_to_recipes(player_index)
    local force_index = game.players[player_index].force_index
    local force_data = storage.forces[force_index]
    -- A tick-split build is mid-flight: finish it synchronously now (a GUI needs
    -- the cache before on_tick got there). finish_relation_build runs every
    -- remaining phase including the finalize apply, so the result equals a full
    -- synchronous build. Checked before needs_updating so we never double-build.
    if force_data.relation_build then
        force_data.relation_to_recipes = relation.finish_relation_build(force_data.relation_build, force_index)
        force_data.relation_build = nil
        force_data.relation_to_recipes_needs_updating = false
        return force_data.relation_to_recipes
    end
    if force_data.relation_to_recipes_needs_updating then
        force_data.relation_to_recipes_needs_updating = false
        force_data.relation_to_recipes = relation.create_relation_to_recipes(force_index)
    end
    return force_data.relation_to_recipes
end

---comment
---@param player_index integer
---@param filter_type FilterType
---@return GroupInfos
function M.get_group_infos(player_index, filter_type)
    local force_index = game.players[player_index].force_index
    local force_data = storage.forces[force_index]
    if force_data.group_infos_needs_updating then
        local relation_to_recipes = M.get_relation_to_recipes(player_index)
        force_data.group_infos_needs_updating = false
        force_data.group_infos = relation.create_group_infos(force_index, relation_to_recipes)
    end
    return assert(force_data.group_infos[filter_type])
end

---comment
---@param solution Solution
---@param typed_name TypedName
---@return number
function M.get_quantity_of_machines_required(solution, typed_name)
    local variable_name = vk.material(typed_name)
    local solved = solution.quantity_of_machines_required[variable_name]
    if solved then
        return solved
    end
    -- A line that create_problem flagged as inactive has no LP variable, so no
    -- solved quantity exists. Return 0 instead of the 1-fallback so the UI
    -- shows "0 machines / 0 / unit" and grayed-out totals; the fallback itself
    -- still applies before the first solve completes, when inactive set is nil.
    if solution.inactive_recipe_variables and solution.inactive_recipe_variables[variable_name] then
        return 0
    end
    return 1
end

---Build-progress "done" flags for the build assistant's TODO column. Keyed by
---the recipe variable name (the same per-line identity the solver uses), so
---they survive line reordering and never collide. Stored on the Solution
---because the flags describe progress on a shared (force-scoped) factory plan,
---not per-player state.
---@param solution Solution
---@param recipe_typed_name TypedName
---@return boolean
function M.is_line_done(solution, recipe_typed_name)
    local set = solution.done_lines
    if not set then
        return false
    end
    local key = vk.material(recipe_typed_name)
    return set[key] == true
end

---@param solution Solution
---@param recipe_typed_name TypedName
---@param done boolean
function M.set_line_done(solution, recipe_typed_name, done)
    local key = vk.material(recipe_typed_name)
    local set = solution.done_lines
    if not set then
        set = {}
        solution.done_lines = set
    end
    set[key] = done or nil
end

---@param solution Solution
function M.reset_done(solution)
    solution.done_lines = nil
end

---comment
---@param solutions table<string, Solution>
---@param solution_name string?
---@return string
function M.new_solution(solutions, solution_name)
    solution_name = solution_name or "Solution"

    local new_solution_name
    local postfix_number = 1
    repeat
        new_solution_name = string.format("%s %i", solution_name, postfix_number)
        postfix_number = postfix_number + 1
    until not solutions[new_solution_name]

    ---@type Solution
    local solution = {
        name = new_solution_name,
        constraints = {},
        production_lines = {},
        quantity_of_machines_required = {},
        solver_state = "finished",
        solver_norm = M.default_solver_norm,
    }
    solutions[new_solution_name] = solution

    return new_solution_name
end

---comment
---@param solutions table<string, Solution>
---@param solution_name string
function M.delete_solution(solutions, solution_name)
    solutions[solution_name] = nil
end

---Materialize a decoded payload (from manage/solution_codec) as a new
---Solution. Tries the payload's name as-is, falling back to "<name> N" only
---when the slot is taken so an import into an empty save preserves the
---original name. Derived state (solver caches, machine counts) is left at
---defaults and solver_state="ready" lets the on_tick pump fill it in -- unless
---the payload carries `solved_machines` (an externally solved snapshot, e.g.
---the headless reference solver): those counts are applied verbatim and the
---solution starts FROZEN ("freeze"), which the pump skips, so the GUI shows
---the external solution instead of re-solving it. Editing re-arms to "ready"
---as usual and replaces the frozen values. A string from a version that had
---External source / sink recipes gets allowances in their place.
---@param solutions table<string, Solution>
---@param payload table
---@param bonuses ResearchBonuses?
---@return string
---@return boolean had_external_recipes
function M.import_solution(solutions, payload, bonuses)
    local base_name = payload.name
    local new_solution_name = base_name
    local postfix_number = 1
    while solutions[new_solution_name] do
        new_solution_name = string.format("%s %i", base_name, postfix_number)
        postfix_number = postfix_number + 1
    end

    ---@type Solution
    local solution = {
        name = new_solution_name,
        constraints = payload.constraints,
        production_lines = payload.production_lines,
        quantity_of_machines_required = payload.solved_machines or {},
        solver_state = payload.solved_machines and "freeze" or "ready",
        -- A share string of this mod always names its norm; one that does
        -- not was written by another tool (or before the setting existed),
        -- and is a new solution here like any other.
        solver_norm = payload.solver_norm or M.default_solver_norm,
        surplus_allowed = payload.surplus_allowed and payload.surplus_allowed[1] and payload.surplus_allowed or nil,
        purchase_allowed = payload.purchase_allowed and payload.purchase_allowed[1] and payload.purchase_allowed or nil,
    }
    solutions[new_solution_name] = solution

    return new_solution_name, external_recipes.migrate_solution(solution, bonuses)
end

---Import a list of payloads (one per FP Factory) as separate Solutions and
---return the name of the last one. The caller selects which to focus.
---@param solutions table<string, Solution>
---@param payloads table[]
---@param bonuses ResearchBonuses?
---@return string?
---@return integer external_solution_count  Solutions whose External source / sink recipes became allowances.
function M.import_solutions(solutions, payloads, bonuses)
    local last_name = nil
    local external_solution_count = 0
    for _, payload in ipairs(payloads) do
        local had_external_recipes
        last_name, had_external_recipes = M.import_solution(solutions, payload, bonuses)
        if had_external_recipes then
            external_solution_count = external_solution_count + 1
        end
    end
    return last_name, external_solution_count
end

---comment
---@param solutions table<string, Solution>
---@param solution_name string
---@param new_solution_name string
---@return string
function M.rename_solution(solutions, solution_name, new_solution_name)
    local temp = solutions[solution_name]
    solutions[solution_name] = nil

    local postfix_number = 1
    while solutions[new_solution_name] do
        new_solution_name = string.format("%s %i", new_solution_name, postfix_number)
        postfix_number = postfix_number + 1
    end

    temp.name = new_solution_name
    solutions[new_solution_name] = temp

    return new_solution_name
end

---Default base value (per-second) for the "set default" button, by constraint
---type. <heat> (a virtual_material) is in heat-energy units, so it uses the
---conversion lifted from create_problem rather than a plain per-second rate.
---@param type_ FilterType
---@param name string
---@return number
function M.default_base(type_, name)
    if type_ == "recipe" or type_ == "virtual_recipe" then
        return 1
    elseif type_ == "fluid" then
        return 5
    elseif type_ == "virtual_material" and name == "<heat>" then
        return 0.5 / (100 / 10e6)
    end
    return 0.5 -- item, virtual_material (non-heat)
end

---comment
---@param solution Solution
---@param typed_name TypedName
function M.new_constraint(solution, typed_name)
    local constraints = solution.constraints

    local pos = fs_util.find(constraints, function(value)
        return tn.equals_typed_name(value, typed_name)
    end)
    if pos then
        return
    end

    local amount = M.default_base(typed_name.type, typed_name.name)

    ---@type Constraint
    local add_data = {
        type = typed_name.type,
        name = typed_name.name,
        quality = typed_name.quality,
        minimum_temperature = typed_name.minimum_temperature,
        maximum_temperature = typed_name.maximum_temperature,
        limit_type = "upper",
        limit_amount_per_second = amount,
    }
    table.insert(constraints, add_data)

    solution.solver_state = "ready"
end

---comment
---@param solution Solution
---@param constraint_index integer
function M.delete_constraint(solution, constraint_index)
    local constraints = solution.constraints
    table.remove(constraints, constraint_index)

    solution.solver_state = "ready"
end

---comment
---@param solution Solution
---@param constraint_index integer
---@param data table
function M.update_constraint(solution, constraint_index, data)
    solution.constraints[constraint_index] = flib_table.shallow_merge {
        solution.constraints[constraint_index],
        data,
    }

    solution.solver_state = "ready"
end

---Change the per-solution solver norm and re-arm a solve. The on_tick pump
---rebuilds the problem under the new norm from a clean baseline (the "ready"
---rebuild in manage/pre_solve.lua drops the in-flight rescue/cascade/linf state
---unless its own restart flag is set, which this is not).
---@param solution Solution
---@param norm SolverNorm
function M.update_solver_norm(solution, norm)
    solution.solver_norm = norm
    solution.solver_state = "ready"
end

---Whether the player allows `typed_name` to be left over (Solution.surplus_allowed).
---@param solution Solution
---@param typed_name TypedName
---@return boolean
function M.is_surplus_allowed(solution, typed_name)
    return fs_util.find(solution.surplus_allowed or {}, function(value)
        return tn.equals_typed_name(value, typed_name)
    end) ~= nil
end

---Put a material on one of the player's lists or take it off, and re-arm a
---solve when that changed anything.
---@param solution Solution
---@param field "surplus_allowed"|"purchase_allowed"
---@param typed_name TypedName
---@param allowed boolean
local function set_allowed(solution, field, typed_name, allowed)
    local list = solution[field] or {}
    local pos = fs_util.find(list, function(value)
        return tn.equals_typed_name(value, typed_name)
    end)
    if (pos ~= nil) == allowed then
        return
    end

    if pos then
        table.remove(list, pos)
    else
        -- A fresh copy: the caller's table is usually an element's tags.
        table.insert(list, tn.create_typed_name(typed_name.type, typed_name.name, typed_name.quality,
            typed_name.minimum_temperature, typed_name.maximum_temperature))
    end
    -- nil, not {}: "nothing allowed" has one form, which the solve and the
    -- comparison test for.
    solution[field] = list[1] and list or nil

    solution.solver_state = "ready"
end

---Allow a material to be left over, or stop allowing it, and re-arm a solve.
---The name is the one of the material's row, so a fluid carries the temperature
---it is made at (what a product slot shows), not a consumer's accepted range.
---@param solution Solution
---@param typed_name TypedName
---@param allowed boolean
function M.set_surplus_allowed(solution, typed_name, allowed)
    set_allowed(solution, "surplus_allowed", typed_name, allowed)
end

---Whether the player allows `typed_name` to be bought (Solution.purchase_allowed).
---The list names a fluid at the temperature it is made at, an ingredient slot at
---the range it accepts: the slot counts as allowed when something it accepts is.
---@param solution Solution
---@param typed_name TypedName
---@return boolean
function M.is_purchase_allowed(solution, typed_name)
    return fs_util.find(solution.purchase_allowed or {}, function(value)
        return tn.accepts_typed_name(typed_name, value)
    end) ~= nil
end

---Allow a material to be brought in from outside, or stop allowing it, and
---re-arm a solve. The name is the one of the row a placed line makes
---(manage/report.lua get_buyable_materials), as for set_surplus_allowed.
---@param solution Solution
---@param typed_name TypedName
---@param allowed boolean
function M.set_purchase_allowed(solution, typed_name, allowed)
    set_allowed(solution, "purchase_allowed", typed_name, allowed)
end

---comment
---@param player_index integer
---@param solution Solution
---@param recipe_typed_name TypedName
---@param fuel_typed_name TypedName?
---@param line_index integer?
function M.new_production_line(player_index, solution, recipe_typed_name, fuel_typed_name, line_index)
    local production_lines = solution.production_lines
    line_index = line_index or #production_lines + 1

    local pos = fs_util.find(production_lines, function(value)
        return tn.equals_typed_name(value.recipe_typed_name, recipe_typed_name)
    end)
    if pos then
        M.move_production_line(solution, pos, line_index)
        return
    end

    local machine_typed_name = preset.get_machine_preset(player_index, recipe_typed_name)
    local machine = tn.typed_name_to_machine(machine_typed_name)

    -- A caller-supplied fluid fuel (the recipe picker passes the clicked
    -- material as the fuel when browsing the fuel category) carries that
    -- material's own temperature, which is the producer's, not what this machine
    -- accepts. Re-derive the temperature from the machine's intake — its fixed
    -- fuel range for a fixed-fuel machine (generator, fluid-energy), or the
    -- fluid's physical range otherwise — while keeping the chosen fluid.
    -- Without this the fuel is pinned to the referenced single temperature.
    -- Only newly created lines are corrected here; production lines already
    -- saved with a wrongly pinned fuel temperature are not migrated (the user
    -- can re-pick the fuel to refresh it). A machine change on an existing line
    -- is reconciled separately by acc.reconcile_fuel_for_machine (the
    -- on_make_fuel_table / apply_machine_clipboard paths); this branch keeps its
    -- own bare-fluid fallback because a recipe-picker fuel may name a fluid the
    -- chosen machine doesn't accept.
    if fuel_typed_name and fuel_typed_name.type == "fluid" then
        local fixed = acc.try_get_fixed_fuel(machine)
        if fixed and fixed.type == "fluid" and fixed.name == fuel_typed_name.name then
            fuel_typed_name = fixed
        else
            local lo, hi = acc.resolve_bare_fluid_ingredient(fuel_typed_name.name)
            fuel_typed_name = tn.create_typed_name("fluid", fuel_typed_name.name, nil, lo, hi)
        end
    end
    fuel_typed_name = fuel_typed_name or preset.get_fuel_preset(player_index, machine_typed_name)

    -- Plant lines default substrate to the first tile listed in the plant's
    -- autoplace_specification.tile_restriction. Non-plant recipes leave it
    -- nil. Mutated later through the substrate widget in solution_editor.
    -- Resolved via the recipe (acc.get_recipe_plant), not the machine -- the
    -- machine is now a user-selected agricultural-tower-type entity, not the
    -- plant itself (see manage/virtual.lua's create_plant_virtual).
    local substrate_tile_name = nil
    local recipe = tn.typed_name_to_recipe(recipe_typed_name)
    local plant = acc.get_recipe_plant(recipe)
    if plant then
        local tiles = acc.get_plant_substrate_tiles(plant)
        substrate_tile_name = tiles[1]
    end

    ---@type ProductionLine
    local line = {
        recipe_typed_name = recipe_typed_name,
        machine_typed_name = machine_typed_name,
        module_typed_names = {},
        affected_by_beacons = {},
        fuel_typed_name = fuel_typed_name,
        substrate_tile_name = substrate_tile_name,
    }
    table.insert(production_lines, line_index, line)

    solution.solver_state = "ready"
end

---comment
---@param solution Solution
---@param line_index integer?
function M.delete_production_line(solution, line_index)
    local production_lines = solution.production_lines
    table.remove(production_lines, line_index)

    solution.solver_state = "ready"
end

---comment
---@param solution Solution
---@param line_index integer
---@param data ProductionLine
function M.update_production_line(solution, line_index, data)
    local line = solution.production_lines[line_index]
    line.recipe_typed_name = data.recipe_typed_name
    line.machine_typed_name = data.machine_typed_name
    line.module_typed_names = data.module_typed_names
    line.affected_by_beacons = data.affected_by_beacons
    line.fuel_typed_name = data.fuel_typed_name
    line.substrate_tile_name = data.substrate_tile_name

    solution.solver_state = "ready"
end

---Snapshot the machine-side configuration of a production line into the
---per-player clipboard. The whole snapshot (machine + fuel + substrate +
---modules + beacons) is always taken; the caller-supplied `mode` decides
---which subset paste will later apply. deep_copy detaches the snapshot
---from the live line so subsequent edits on the source row don't bleed
---into the clipboard.
---@param player_index integer
---@param line ProductionLine
---@param mode "machine_fuel"|"module_beacon"
function M.set_machine_clipboard(player_index, line, mode)
    storage.players[player_index].machine_clipboard = {
        mode = mode,
        machine_typed_name = flib_table.deep_copy(line.machine_typed_name),
        fuel_typed_name = line.fuel_typed_name and flib_table.deep_copy(line.fuel_typed_name) or nil,
        substrate_tile_name = line.substrate_tile_name,
        module_typed_names = flib_table.deep_copy(line.module_typed_names),
        affected_by_beacons = flib_table.deep_copy(line.affected_by_beacons),
    }
end

---@param player_index integer
---@return MachineClipboard?
function M.get_machine_clipboard(player_index)
    return storage.players[player_index].machine_clipboard
end

---Slot-level companion to set_machine_clipboard for the single-module
---Shift+Click flow inside machine_setup. The clipboard is independent
---from machine_clipboard so the two coexist: the row-level flow stores
---a full ProductionLine snapshot, this one stores a single module
---TypedName. deep_copy detaches from any caller-owned table; nil clears.
---@param player_index integer
---@param typed_name TypedName?
function M.set_module_clipboard(player_index, typed_name)
    storage.players[player_index].module_clipboard =
        typed_name and flib_table.deep_copy(typed_name) or nil
end

---@param player_index integer
---@return TypedName?
function M.get_module_clipboard(player_index)
    return storage.players[player_index].module_clipboard
end

---@alias PasteResult "ok"|"empty"|"incompatible_machine"|"no_module_or_beacon_slot"

---Apply the clipboard to a production line. Mode-driven: machine_fuel
---rewrites machine + fuel + substrate, module_beacon rewrites modules +
---beacons. Sanitization in priority order:
---  * empty clipboard → reject "empty"
---  * machine_fuel mode + clipboard machine cannot run target recipe
---    → reject "incompatible_machine" (no partial application, to avoid
---    leaving fuel/substrate from one machine paired with another)
---  * module_beacon mode + target machine takes neither modules nor beacons
---    → reject "no_module_or_beacon_slot"
---  * machine_fuel: substrate dropped if target machine isn't a plant or
---    the tile isn't in tile_restriction. fuel dropped if not in target
---    machine's fuel categories, falling back to preset.
---  * module_beacon: oversized module slots are trimmed; allowed_effects
---    mismatch is left to the LP mask (UI warning label already handles it).
---On success, marks the solution dirty.
---@param player_index integer
---@param solution Solution
---@param line_index integer
---@return PasteResult
function M.apply_machine_clipboard(player_index, solution, line_index)
    local clipboard = storage.players[player_index].machine_clipboard
    if not clipboard then
        return "empty"
    end

    local line = solution.production_lines[line_index]
    if not line then
        return "empty"
    end

    if clipboard.mode == "machine_fuel" then
        local recipe = tn.typed_name_to_recipe(line.recipe_typed_name)
        local candidates = acc.get_machines_for_recipe(recipe)
        local clipboard_machine_name = clipboard.machine_typed_name.name
        local compatible = false
        for _, candidate in ipairs(candidates) do
            if candidate.name == clipboard_machine_name then
                compatible = true
                break
            end
        end
        if not compatible then
            return "incompatible_machine"
        end

        local new_machine_typed_name = flib_table.deep_copy(clipboard.machine_typed_name)
        local new_machine = tn.typed_name_to_machine(new_machine_typed_name)

        -- Reconcile the clipboard fuel to the target machine across every fuel mode:
        -- heat / fixed-filter fluid keep or adopt the machine's intrinsic fuel (a
        -- fluid temperature is kept-or-snapped), item / any-fluid keep an in-list
        -- fuel, otherwise fall back to this machine's preset. A fuel-less machine
        -- yields nil. Mirrors the dialog reconciliation in on_make_fuel_table.
        local clipboard_fuel = clipboard.fuel_typed_name
            and flib_table.deep_copy(clipboard.fuel_typed_name) or nil
        local new_fuel_typed_name, needs_preset =
            acc.reconcile_fuel_for_machine(clipboard_fuel, new_machine)
        if needs_preset then
            new_fuel_typed_name = preset.get_fuel_preset(player_index, new_machine_typed_name)
        end

        local new_substrate = nil
        local plant = acc.get_recipe_plant(recipe)
        if plant then
            local tiles = acc.get_plant_substrate_tiles(plant)
            if clipboard.substrate_tile_name
                and flib_table.find(tiles, clipboard.substrate_tile_name)
            then
                new_substrate = clipboard.substrate_tile_name
            else
                new_substrate = tiles[1]
            end
        end

        line.machine_typed_name = new_machine_typed_name
        line.fuel_typed_name = new_fuel_typed_name
        line.substrate_tile_name = new_substrate
    else
        local target_machine = tn.typed_name_to_machine(line.machine_typed_name)
        local takes_modules = (target_machine.module_inventory_size or 0) > 0
        local takes_beacons = acc.is_use_beacon(target_machine)
        if not takes_modules and not takes_beacons then
            return "no_module_or_beacon_slot"
        end

        if takes_modules then
            line.module_typed_names = acc.trim_modules(
                flib_table.deep_copy(clipboard.module_typed_names),
                target_machine.module_inventory_size)
        else
            line.module_typed_names = {}
        end

        if takes_beacons then
            line.affected_by_beacons = flib_table.deep_copy(clipboard.affected_by_beacons)
        else
            line.affected_by_beacons = {}
        end
    end

    solution.solver_state = "ready"
    return "ok"
end

---comment
---@param solution Solution
---@param from_line_index integer
---@param to_line_index integer
function M.move_production_line(solution, from_line_index, to_line_index)
    local production_lines = solution.production_lines
    local tail = #solution.production_lines

    from_line_index = flib_math.clamp(from_line_index, 1, tail)
    to_line_index = flib_math.clamp(to_line_index, 1, tail)

    local temp = table.remove(production_lines, from_line_index)
    table.insert(production_lines, to_line_index, temp)
end

---comment
---@param solution Solution
---@param from_constraint_index integer
---@param to_constraint_index integer
function M.move_constraint(solution, from_constraint_index, to_constraint_index)
    local constraints = solution.constraints
    local tail = #constraints

    from_constraint_index = flib_math.clamp(from_constraint_index, 1, tail)
    to_constraint_index = flib_math.clamp(to_constraint_index, 1, tail)

    local temp = table.remove(constraints, from_constraint_index)
    table.insert(constraints, to_constraint_index, temp)
end

return M
