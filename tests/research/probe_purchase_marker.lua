-- What does the "may be bought" marker (Solution.purchase_allowed) do to a plan?
--
--   lua tests/research/probe_purchase_marker.lua --out <file.jsonl>
--        (--dir <dir> | --dump <file>)... [--corpus <label>] [--shard i/n]
--        [--norm essential|legacy] [--cost <number>]...
--
-- Per problem the shipped pump solves the plan without a marker, and then, at
-- every --cost (default: the shipped price of the norm, pre_solve.purchase_allowance), two
-- plans with one:
--
--   makeup  every intermediate the unmarked plan brings in from outside is
--           marked: the player accepts the imports the plan already has.
--   made    one intermediate the unmarked plan makes is marked: the player
--           would rather be allowed to buy it. The one picked is the first by
--           create_problem.key_unit_hash, i.e. arbitrary but repeatable.
--
-- One JSON line per problem, with machines, import (slot units of
-- intermediates), surplus and whether the targets are met. `bought` is what the
-- marked plan brings in of the marked materials, `made` how much of the marked
-- one it still makes. Results: docs/research/purchase-marker.md.
-- Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local json = require "manage/json"
local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"
local A = require "tests/audit/audit_lib"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/research/probe_purchase_marker.lua --out <file> (--dir <dir> | --dump <file>)... [--corpus <label>] [--shard i/n] [--norm <norm>] [--cost <number>]...\n")
    os.exit(2)
end

local out_path, corpus, shard_i, shard_n, norm = nil, nil, 1, 1, "essential"
local costs = {}
---@type (fun(): AuditProblem)[]
local loaders = {}
do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    while i <= #arg do
        local a = arg[i]
        if a == "--out" then
            out_path = value()
        elseif a == "--corpus" then
            corpus = value()
        elseif a == "--norm" then
            norm = value()
        elseif a == "--shard" then
            local si, sn = value():match("^(%d+)/(%d+)$")
            if not si then usage("--shard wants i/n") end
            shard_i, shard_n = assert(tonumber(si)), assert(tonumber(sn))
        elseif a == "--cost" then
            costs[#costs + 1] = assert(tonumber(value()), "--cost wants a number")
        elseif a == "--dump" then
            local path, label = value(), corpus
            loaders[#loaders + 1] = function() return A.load_dump(path, label) end
        elseif a == "--dir" then
            local dir, label = value(), corpus
            for _, path in ipairs(A.list_files(dir, "%.lua$")) do
                loaders[#loaders + 1] = function() return A.load_dump(path, label) end
            end
        else
            usage("unknown argument " .. a)
        end
        i = i + 1
    end
end
if not out_path or #loaders == 0 then usage() end
if #costs == 0 then costs[1] = assert(pre_solve.purchase_allowance[norm], "the norm does not act on the marker") end

---One run of the shipped pump.
---@param prob AuditProblem
---@param allowed TypedName[]? Solution.purchase_allowed.
---@return AuditPlan
local function solve(prob, allowed)
    local solution = {
        name = "marker", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = norm, purchase_allowed = allowed,
    }
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return prob.lines end
    local steps = 0
    local ok, err = pcall(function()
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            steps = steps + 1
            if steps > 60000 then error("livelock") end
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then return { name = norm, state = "errored", x = {}, error = tostring(err) } end
    local vars = solution.raw_variables
    return { name = norm, state = tostring(solution.solver_state), x = (vars and vars.x) or {} }
end

local function round(value)
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return tonumber(string.format("%.6g", value))
end

---@param ledger AuditLedger
---@return boolean
local function targets_met(ledger)
    for _, target in ipairs(ledger.targets) do
        if target.status ~= "met" then return false end
    end
    return true
end

---@param plan AuditPlan
---@param ledger AuditLedger
---@param structure AuditStructure
---@return table
local function read(plan, ledger, structure)
    return {
        state = plan.state, error = plan.error, targets_ok = targets_met(ledger), machines = round(ledger.machines),
        import = round(A.import_units(ledger)), surplus = round(A.export_units(ledger)),
        avoidable = round(A.surplus_units(ledger, structure)),
    }
end

---@param ledger AuditLedger
---@param key string
---@return number
local function brought_in(ledger, key)
    local m = ledger.materials[key]
    return (m and m.role == "intermediate" and m.status == "import" and not m.trace) and math.abs(m.net) or 0
end

local out = assert(io.open(out_path, "w"))
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local prob = load()
        local record = { id = prob.id, corpus = prob.corpus, group = prob.group }
        local ok, err = pcall(function()
            local structure = A.structure(prob)
            local plain = solve(prob, nil)
            local ledger = A.ledger(prob, plain.x, structure)
            record.plain = read(plain, ledger, structure)
            if plain.state ~= "finished" then return end

            local target_key = {}
            for _, target in ipairs(ledger.targets) do
                for key in pairs(target.keys or {}) do target_key[key] = true end
            end
            local makeup, made, made_hash = {}, nil, nil
            for _, key in ipairs(ledger.order) do
                local m = ledger.materials[key]
                if brought_in(ledger, key) > 0 then
                    makeup[#makeup + 1] = key
                elseif m.role == "intermediate" and not m.trace and not target_key[key]
                    and m.made > 0 then
                    local hash = create_problem.key_unit_hash(key)
                    if not made_hash or hash < made_hash then made, made_hash = key, hash end
                end
            end

            ---@param keys string[]
            ---@return table<string, table>
            local function marked(keys)
                local results = {}
                local allowed = {}
                for i, key in ipairs(keys) do allowed[i] = ledger.materials[key].typed end
                for _, cost in ipairs(costs) do
                    pre_solve.purchase_allowance[norm] = cost
                    local plan = solve(prob, allowed)
                    local books = A.ledger(prob, plan.x, structure)
                    local result = read(plan, books, structure)
                    local bought, still_made = 0, 0
                    for _, key in ipairs(keys) do
                        bought = bought + brought_in(books, key) / (books.slot_weight[key] or 1)
                        still_made = still_made + books.materials[key].made / (books.slot_weight[key] or 1)
                    end
                    result.bought, result.made = round(bought), round(still_made)
                    results[string.format("%g", cost)] = result
                end
                return results
            end
            if #makeup > 0 then
                record.makeup_keys = json.array(makeup)
                record.makeup = marked(makeup)
            end
            if made then
                record.made_key = made
                record.made_before = round(ledger.materials[made].made / (ledger.slot_weight[made] or 1))
                record.made = marked({ made })
            end
        end)
        if not ok then record.error = tostring(err) end
        out:write(json.encode(record), "\n")
        out:flush()
    end
end
out:close()
