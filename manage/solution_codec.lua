local tn = require "manage/typed_name"

local M = {}

-- Embedded inside the JSON payload (not as a textual prefix) so the shared
-- string is pure base64+deflate, matching Factorio's blueprint convention.
-- Identification happens after decode by checking these fields.
local SIGNATURE = "factory_solver"
local CURRENT_VERSION = 1

---Walk every TypedName field inside a decoded solution payload and run the
---standard migration, matching the per-Solution walk in save.reinit_force_data.
---Kept in this module (not save.lua) so the codec's decode contract stays
---self-contained; reinit_force_data's walk handles legacy field-name
---transitions (module_names → module_typed_names etc.) that imports never need
---because the payload always ships the current field shape.
---@param payload table
local function migrate_typed_names(payload)
    for _, line in ipairs(payload.production_lines) do
        tn.typed_name_migration(line.recipe_typed_name)
        tn.typed_name_migration(line.machine_typed_name)
        tn.typed_name_migration(line.fuel_typed_name)
        if line.module_typed_names then
            for _, t in pairs(line.module_typed_names) do
                tn.typed_name_migration(t)
            end
        end
        if line.affected_by_beacons then
            for _, affected in ipairs(line.affected_by_beacons) do
                tn.typed_name_migration(affected.beacon_typed_name)
                if affected.module_typed_names then
                    for _, t in pairs(affected.module_typed_names) do
                        tn.typed_name_migration(t)
                    end
                end
            end
        end
    end
    for _, constraint in ipairs(payload.constraints) do
        tn.typed_name_migration(constraint)
    end
    for _, typed_name in ipairs(payload.surplus_allowed or {}) do
        tn.typed_name_migration(typed_name)
    end
    for _, typed_name in ipairs(payload.purchase_allowed or {}) do
        tn.typed_name_migration(typed_name)
    end
end

---Encode a list of Solutions into a shareable string.
---Only user-input fields (name, constraints, production_lines, solver_norm,
---surplus_allowed, purchase_allowed) are serialized;
---solver-derived data (quantity_of_machines_required, problem, raw_variables,
---solver_state) is reconstructed on import via the on_tick solve pump. The one
---exception is a FROZEN solution (solver_state == "freeze"): its machine
---counts came from an external solver, not from the pump, so they ARE the
---payload -- exported as `solved_machines` and reapplied verbatim on import.
---@param solutions Solution[]
---@return string
function M.encode(solutions)
    local payloads = {}
    for i, solution in ipairs(solutions) do
        payloads[i] = {
            name = solution.name,
            constraints = solution.constraints,
            production_lines = solution.production_lines,
            solved_machines = solution.solver_state == "freeze"
                and solution.quantity_of_machines_required or nil,
            -- The per-solution norm is a user choice (not solver-derived), so it
            -- travels with the share string. Omitted when nil; import then
            -- gives the solution the default of a new one (manage/save.lua
            -- M.import_solution, M.default_solver_norm).
            solver_norm = solution.solver_norm,
            -- Likewise the materials the player allows to be left over, and to
            -- be bought. Older versions of the mod ignore the fields.
            surplus_allowed = solution.surplus_allowed,
            purchase_allowed = solution.purchase_allowed,
        }
    end
    local envelope = {
        signature = SIGNATURE,
        version = CURRENT_VERSION,
        solutions = payloads,
    }
    return assert(helpers.encode_string(helpers.table_to_json(envelope)))
end

---Decode a shared string into a list of solution payloads. Returns
---(payloads, nil) on success or (nil, localised_error) on any failure. Each
---payload's TypedNames are migrated to current field shapes before return.
---@param s string
---@return table[]?
---@return LocalisedString?
function M.decode(s)
    if type(s) ~= "string" or s == "" then
        return nil, { "factory-solver-import-error-prefix" }
    end

    local json = helpers.decode_string(s)
    if not json then
        return nil, { "factory-solver-import-error-prefix" }
    end

    local envelope = helpers.json_to_table(json)
    if type(envelope) ~= "table" or envelope.signature ~= SIGNATURE then
        return nil, { "factory-solver-import-error-prefix" }
    end

    if envelope.version ~= CURRENT_VERSION then
        return nil, { "factory-solver-import-error-version", tostring(envelope.version) }
    end

    if type(envelope.solutions) ~= "table" then
        return nil, { "factory-solver-import-error-structure" }
    end

    for _, payload in ipairs(envelope.solutions) do
        if type(payload.name) ~= "string"
            or type(payload.constraints) ~= "table"
            or type(payload.production_lines) ~= "table"
        then
            return nil, { "factory-solver-import-error-structure" }
        end
        -- Optional frozen-solution values (see M.encode). Validated to a flat
        -- string -> number dict; anything else rejects the whole string rather
        -- than importing a solution that silently lost its frozen counts.
        if payload.solved_machines ~= nil then
            if type(payload.solved_machines) ~= "table" then
                return nil, { "factory-solver-import-error-structure" }
            end
            for k, v in pairs(payload.solved_machines) do
                if type(k) ~= "string" or type(v) ~= "number" then
                    return nil, { "factory-solver-import-error-structure" }
                end
            end
        end
        -- Optional per-solution norm. Reject an unknown value rather than
        -- silently falling back, so a corrupt string surfaces instead of
        -- importing under the wrong solver.
        if payload.solver_norm ~= nil then
            local n = payload.solver_norm
            if n ~= "l1" and n ~= "l2" and n ~= "l2_baseline" and n ~= "linf" and n ~= "legacy" and n ~= "cascade"
                and n ~= "batch" and n ~= "smart" and n ~= "essential" then
                return nil, { "factory-solver-import-error-structure" }
            end
        end
        -- Optional "may be left over" / "may be bought" markers: lists of
        -- typed names.
        for _, field in ipairs({ "surplus_allowed", "purchase_allowed" }) do
            local list = payload[field]
            if list ~= nil then
                if type(list) ~= "table" then
                    return nil, { "factory-solver-import-error-structure" }
                end
                for _, typed_name in pairs(list) do
                    if type(typed_name) ~= "table" or type(typed_name.type) ~= "string"
                        or type(typed_name.name) ~= "string" then
                        return nil, { "factory-solver-import-error-structure" }
                    end
                end
            end
        end
        migrate_typed_names(payload)
    end

    return envelope.solutions, nil
end

return M
