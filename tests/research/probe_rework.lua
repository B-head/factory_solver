-- What does the essential norm's cheap price on an unavoidable surplus buy?
--
--   lua tests/research/probe_rework.lua --out <file.jsonl> --variants a,b,...
--        (--dir <dir> | --dump <file>)... [--corpus <label>] [--shard i/n]
--        [--only <file of problem ids>]
--
-- The shipped norm prices a surplus at an unavoidable-surplus position at 1 a
-- unit and any other surplus at 1024. So a plan may turn a unit of avoidable
-- surplus into up to 1024 units at an unavoidable-surplus position, on up to
-- 65,536 machines, and still be the cheaper plan: more is left over, on more
-- machines (tests/audit/README.md, "Two more rulings of 2026-12-27": the 54
-- sheets that let out as much as a smaller plan or more).
--
-- This probe solves each problem through the shipped pump (essential norm)
-- once per variant and writes what each plan runs and lets out. A variant
-- changes only how the build of the essential norm prices its dumps; see
-- VARIANTS in tests/research/rework_variants.lua. "shipped" is the plan of the
-- norm's price table alone and "built" the norm with the second solve these
-- measurements led to (docs/research/rework.md).
--
-- One JSON line per problem. Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local json = require "manage/json"
local A = require "tests/audit/audit_lib"

fs_log.set_sink(function() end)

local V = require "tests/research/rework_variants"
local VARIANTS = V.VARIANTS

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/research/probe_rework.lua --out <file> --variants a,b (--dir <dir> | --dump <file>)... [--corpus <label>] [--shard i/n] [--only <file>]\n")
    os.exit(2)
end

local out_path, corpus, shard_i, shard_n = nil, nil, 1, 1
local variant_names, only = {}, nil
---@type { path: string, label: string? }[]
local dumps = {}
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
            shard_i, shard_n = assert(tonumber(si)), assert(tonumber(sn))
        elseif a == "--variants" then
            for name in value():gmatch("[^,]+") do
                if not VARIANTS[name] then usage("unknown variant " .. name) end
                variant_names[#variant_names + 1] = name
            end
        elseif a == "--only" then
            only = {}
            for line in io.lines(value()) do only[line] = true end
        elseif a == "--dump" then
            dumps[#dumps + 1] = { path = value(), label = corpus }
        elseif a == "--dir" then
            local dir = value()
            for _, path in ipairs(A.list_files(dir, "%.lua$")) do
                dumps[#dumps + 1] = { path = path, label = corpus }
            end
        else
            usage("unknown argument " .. a)
        end
        i = i + 1
    end
end
if not out_path or #dumps == 0 or #variant_names == 0 then usage() end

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

---@param prob AuditProblem
---@param structure AuditStructure
---@param plan AuditPlan
---@param solution Solution
---@param steps integer
---@return table
local function read(prob, structure, plan, solution, steps)
    local ledger = A.ledger(prob, plan.x, structure)
    local raw = 0
    for _, m in ipairs(A.boundary(ledger, "input")) do
        raw = raw + math.abs(m.net) / (ledger.slot_weight[m.key] or 1)
    end
    local product = 0
    for _, m in ipairs(A.boundary(ledger, "output")) do
        product = product + math.abs(m.net) / (ledger.slot_weight[m.key] or 1)
    end
    local exports = {}
    for _, m in ipairs(A.imbalances(ledger, "export")) do
        exports[#exports + 1] = {
            key = m.key, units = round(m.net / (ledger.slot_weight[m.key] or 1)),
            unavoidable = structure.discard[m.key] and true or nil,
        }
    end
    local imports = {}
    for _, m in ipairs(A.imbalances(ledger, "import")) do
        imports[#imports + 1] = { key = m.key, units = round(-m.net / (ledger.slot_weight[m.key] or 1)) }
    end
    return {
        state = plan.state, error = plan.error, steps = steps,
        targets_ok = targets_met(ledger), machines = round(ledger.machines), running = ledger.running,
        import = round(A.import_units(ledger)), total = round(A.export_units(ledger)),
        avoidable = round(A.surplus_units(ledger, structure)),
        raw = round(raw), product = round(product),
        solver_unavoidable = V.solver_unavoidable(plan, solution),
        excess = plan.x[V.ALLOW_EXCESS] and round(plan.x[V.ALLOW_EXCESS]) or nil,
        -- "built" only: whether the norm's second solve ran, and whether its plan stands.
        second = solution.essential and solution.essential.flat and solution.essential.flat.base
            and (solution.essential.flat.mode or "restored") or nil,
        exports = json.array(exports), imports = json.array(imports),
    }
end

local out = assert(io.open(assert(out_path), "w"))
for index, dump in ipairs(dumps) do
    if (index - 1) % shard_n == shard_i - 1 then
        local prob
        local ok, err = pcall(function() prob = A.load_dump(dump.path, dump.label) end)
        if not ok then
            out:write(json.encode({ path = dump.path, error = tostring(err) }), "\n")
        elseif not only or only[prob.id] then
            local record = { id = prob.id, corpus = prob.corpus, group = prob.group }
            local results = {}
            ok, err = pcall(function()
                local structure = A.structure(prob)
                record.complete = structure.complete
                results = V.run(prob, variant_names, function(plan, solution, steps)
                    return read(prob, structure, plan, solution, steps)
                end)
            end)
            V.set_active(nil)
            for _, result in pairs(results) do
                if result.allowance then result.allowance = round(result.allowance) end
            end
            record.plans = results
            if not ok then record.error = tostring(err) end
            out:write(json.encode(record), "\n")
            out:flush()
        end
    end
end
out:close()
