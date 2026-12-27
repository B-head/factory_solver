-- Does the "allowed surplus" marker reach the smaller plan?
--
--   lua tests/research/probe_marker_reach.lua --out <file.jsonl>
--        (--dir <dir> | --dump <file>)... [--corpus <label>] [--shard i/n]
--        [--cost <number>]
--
-- The ruling of 2026-12-27 (tests/audit/README.md) passes a plan that is out
-- of scale because it leaves less over, on one condition the user named: the
-- screen lets them say which material may be left over, so that the two plans
-- can be compared. This probe checks that condition on a problem: it marks, as
-- the screen would (Solution.surplus_allowed), the materials the smaller plan
-- of the audit sheet (TRIM or LEAN, whichever has fewer machines) lets out in a
-- larger amount than the shipped plan, solves again through the shipped pump,
-- and writes the machines of the three plans.
--
-- --cost replaces the price of a marked surplus for the run (manage/pre_solve.lua
-- surplus_allowance.essential). The numbers recorded from this probe were taken
-- at the price shipped then, 1 per unit, which is 64 machines: pass --cost 1 to
-- repeat them.
--
-- One JSON line per problem: the shipped (essential) plan, the trim and lean
-- plans as the audit reads them, the marked materials and the marked plan.
-- A problem whose shipped plan misses a target, or that has no smaller plan,
-- gets a line without a marked plan.
-- Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local json = require "manage/json"
local pre_solve = require "manage/pre_solve"
local A = require "tests/audit/audit_lib"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/research/probe_marker_reach.lua --out <file> (--dir <dir> | --dump <file>)... [--corpus <label>] [--shard i/n] [--cost <number>]\n")
    os.exit(2)
end

local out_path, corpus, shard_i, shard_n = nil, nil, 1, 1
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
        elseif a == "--shard" then
            local si, sn = value():match("^(%d+)/(%d+)$")
            if not si then usage("--shard wants i/n") end
            shard_i, shard_n = tonumber(si), tonumber(sn)
        elseif a == "--cost" then
            pre_solve.surplus_allowance.essential = assert(tonumber(value()), "--cost wants a number")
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

---One run of the shipped pump on the essential norm.
---@param prob AuditProblem
---@param allowed TypedName[]? Solution.surplus_allowed.
---@return AuditPlan
local function solve(prob, allowed)
    local solution = {
        name = "marker", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = "essential", surplus_allowed = allowed,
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
    if not ok then return { name = "essential", state = "errored", x = {}, error = tostring(err) } end
    local vars = solution.raw_variables
    return { name = "essential", state = tostring(solution.solver_state), x = (vars and vars.x) or {} }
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
        state = plan.state, targets_ok = targets_met(ledger), machines = round(ledger.machines),
        import = round(A.import_units(ledger)), surplus = round(A.export_units(ledger)),
        avoidable = round(A.surplus_units(ledger, structure)),
    }
end

---@param ledger AuditLedger
---@param key string
---@return number
local function let_out(ledger, key)
    local m = ledger.materials[key]
    return (m and m.role == "intermediate" and m.status == "export" and not m.trace) and math.abs(m.net) or 0
end

local out = assert(io.open(out_path, "w"))
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local prob = load()
        local record = { id = prob.id, corpus = prob.corpus, group = prob.group }
        local ok, err = pcall(function()
            local structure = A.structure(prob)
            local shipped = solve(prob, nil)
            local ledger = A.ledger(prob, shipped.x, structure)
            record.shipped = read(shipped, ledger, structure)
            if shipped.state ~= "finished" or not targets_met(ledger) then return end

            local trim = A.plan_trim(prob, ledger)
            local trim_ledger = A.ledger(prob, trim.x, structure)
            local trimmed = A.trimmed(ledger, trim_ledger, trim, structure)
            local lean = A.plan_lean(prob, ledger)
            local lean_ledger = A.ledger(prob, lean.x, structure)
            local leaned = A.leaned(ledger, lean_ledger, lean, structure)
            record.trim = read(trim, trim_ledger, structure)
            record.trim.verdict = trimmed.verdict
            record.lean = read(lean, lean_ledger, structure)
            record.lean.verdict = leaned.verdict

            -- The smaller plan of the sheet: the one with fewer machines.
            local name, smaller = nil, nil
            if trimmed.verdict == "fewer" then name, smaller = "trim", trim_ledger end
            if leaned.verdict == "fewer" and (not smaller or lean_ledger.machines < smaller.machines) then
                name, smaller = "lean", lean_ledger
            end
            if not smaller then return end
            record.smaller = name

            local target_key = {}
            for _, target in ipairs(ledger.targets) do
                for key in pairs(target.keys or {}) do target_key[key] = true end
            end
            local marks, allowed = {}, {}
            for _, key in ipairs(smaller.order) do
                local to, from = let_out(smaller, key), let_out(ledger, key)
                if to > from * 1.01 + 1e-9 then
                    local m = smaller.materials[key]
                    marks[#marks + 1] = {
                        key = key, from = round(from), to = round(to), target = target_key[key] or nil,
                        unavoidable = structure.discard[key] and true or nil,
                    }
                    allowed[#allowed + 1] = m.typed
                end
            end
            record.marks = json.array(marks)
            if #allowed == 0 then return end
            local marked = solve(prob, allowed)
            record.marked = read(marked, A.ledger(prob, marked.x, structure), structure)
        end)
        if not ok then record.error = tostring(err) end
        out:write(json.encode(record), "\n")
        out:flush()
    end
end
out:close()
