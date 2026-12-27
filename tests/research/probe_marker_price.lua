---@diagnostic disable: undefined-global
-- What does the price of a marked surplus do?
--
--   lua tests/research/probe_marker_price.lua --out <file.jsonl>
--        --reach <marker_reach.jsonl>... [--corpus <label>] (--dir <dir> | --dump <file> | --bundle <file>)...
--        [--shard i/n] [--prices 1,0.25,0.0625,...]
--
-- A material marked "may be left over" (Solution.surplus_allowed) costs 1 a slot
-- unit when it leaves, the price of 64 machines (manage/pre_solve.lua
-- surplus_allowance.cost). tests/audit/marker_reach.lua found that at this
-- price most plans stay as they are when the marker is set. This probe solves
-- each problem at a ladder of prices, with two sets of markers:
--
--   "asked"  the markers that ask for the smallest other plan of the problem,
--            taken from the lines marker_reach.lua wrote (--reach): its "may be
--            left over" list, and its "may be bought" list at the shipped price;
--   "own"    "may be left over" on everything the unmarked plan already lets
--            out: a player who says of each leftover on the screen that it is
--            fine, without asking for another plan.
--
-- One JSON line per problem: the unmarked plan, the other plan's machines, and
-- per set and price the marked plan (machines, lines that run, what it lets out
-- and brings in, marked and not). Only the price of the surplus marker changes;
-- the purchase marker keeps the shipped one.
-- Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local json = require "manage/json"
local json_read = require "tests/audit/json_read"
local pre_solve = require "manage/pre_solve"
local A = require "tests/audit/audit_lib"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/research/probe_marker_price.lua --out <file> --reach <jsonl>... [--corpus <label>] (--dir <dir> | --dump <file> | --bundle <file>)... [--shard i/n] [--prices <list>]\n")
    os.exit(2)
end

local NORM = "essential"
---@type string?, string?
local out_path, corpus
local shard_i, shard_n = 1, 1
local prices = { 1, 2 ^ -2, 2 ^ -4, 2 ^ -6, 2 ^ -8, 2 ^ -10 }
---@type string[]
local reach_paths = {}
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
        elseif a == "--reach" then
            reach_paths[#reach_paths + 1] = value()
        elseif a == "--corpus" then
            corpus = value()
        elseif a == "--shard" then
            local si, sn = value():match("^(%d+)/(%d+)$")
            if not si then usage("--shard wants i/n") end
            shard_i, shard_n = assert(tonumber(si)), assert(tonumber(sn))
        elseif a == "--prices" then
            prices = {}
            for item in value():gmatch("[^,]+") do prices[#prices + 1] = assert(tonumber(item), "--prices wants numbers") end
        elseif a == "--dump" then
            local path, label = value(), corpus
            loaders[#loaders + 1] = function() return A.load_dump(path, label) end
        elseif a == "--dir" then
            local label = corpus
            for _, path in ipairs(A.list_files(value(), "%.lua$")) do
                loaders[#loaders + 1] = function() return A.load_dump(path, label) end
            end
        elseif a == "--bundle" then
            local path = value()
            for _, name in ipairs(A.bundle_names(path)) do
                loaders[#loaders + 1] = function() return A.load_bundle(path, name) end
            end
        else
            usage("unknown argument " .. tostring(a))
        end
        i = i + 1
    end
end
if not out_path or #loaders == 0 then
    usage()
    return
end

---The smallest other plan marker_reach.lua measured for each problem.
---@type table<string, table> Problem id -> its `toward` entry.
local asked = {}
for _, path in ipairs(reach_paths) do
    for _, record in ipairs(json_read.read_lines(path)) do
        local best
        for _, entry in ipairs(type(record.toward) == "table" and record.toward or {}) do
            if entry.smaller == true and type(entry.reach) == "string" then
                if not best or entry.machines < best.machines then best = entry end
            end
        end
        if best then asked[record.id] = best end
    end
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
---@param markers AuditMarkers
---@return table
local function read(plan, ledger, markers)
    local unmarked_import, unmarked_surplus = A.unmarked_units(ledger, markers)
    return {
        state = plan.state, targets_ok = targets_met(ledger), machines = round(ledger.machines),
        running = ledger.running,
        import = round(A.import_units(ledger)), surplus = round(A.export_units(ledger)),
        unmarked_import = round(unmarked_import), unmarked_surplus = round(unmarked_surplus),
    }
end

---Solve with `markers` at every price of the ladder.
---@param prob AuditProblem
---@param structure AuditStructure
---@param markers AuditMarkers
---@return table[]
local function ladder(prob, structure, markers)
    local list = {}
    local shipped_price = pre_solve.surplus_allowance[NORM]
    for _, price in ipairs(prices) do
        pre_solve.surplus_allowance[NORM] = price
        local ok, plan = pcall(A.plan_shipped, prob, NORM, markers)
        pre_solve.surplus_allowance[NORM] = shipped_price
        if not ok then error(plan, 0) end
        local books = read(plan, A.ledger(prob, plan.x, structure), markers)
        books.price = price
        list[#list + 1] = books
    end
    return json.array(list)
end

local out = assert(io.open(out_path, "w"))
local done, failed = 0, 0
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local record = {}
        local ok, err = pcall(function()
            local prob = load()
            record.id, record.corpus, record.group = prob.id, prob.corpus, prob.group
            local structure = A.structure(prob)
            local none = { surplus_allowed = prob.surplus_allowed, purchase_allowed = prob.purchase_allowed }
            local shipped = A.plan_shipped(prob, NORM)
            local ledger = A.ledger(prob, shipped.x, structure)
            record.shipped = read(shipped, ledger, none)
            if shipped.state ~= "finished" or not targets_met(ledger) then return end

            ---The problem's own markers with more of them added.
            ---@param surplus TypedName[]
            ---@param purchase TypedName[]
            ---@return AuditMarkers
            local function with(surplus, purchase)
                local markers = { surplus_allowed = {}, purchase_allowed = {} }
                for _, typed in ipairs(prob.surplus_allowed or {}) do markers.surplus_allowed[#markers.surplus_allowed + 1] = typed end
                for _, typed in ipairs(prob.purchase_allowed or {}) do markers.purchase_allowed[#markers.purchase_allowed + 1] = typed end
                for _, typed in ipairs(surplus) do markers.surplus_allowed[#markers.surplus_allowed + 1] = typed end
                for _, typed in ipairs(purchase) do markers.purchase_allowed[#markers.purchase_allowed + 1] = typed end
                return markers
            end
            ---@param marks table[]? The marks of a marker_reach.lua line.
            ---@return TypedName[]
            local function typed_of(marks)
                local list = {}
                for _, mark in ipairs(type(marks) == "table" and marks or {}) do
                    local material = assert(ledger.materials[mark.key], "a marked material the problem does not have: " .. tostring(mark.key))
                    list[#list + 1] = material.typed
                end
                return list
            end

            local entry = asked[prob.id]
            if entry then
                local surplus, purchase = typed_of(entry.surplus_marks), typed_of(entry.purchase_marks)
                record.asked = {
                    toward = entry.name, machines = entry.machines, surplus_marks = #surplus, purchase_marks = #purchase,
                    plans = ladder(prob, structure, with(surplus, purchase)),
                }
            end

            local own = {}
            for _, material in ipairs(A.imbalances(ledger, "export")) do own[#own + 1] = material.typed end
            if #own > 0 then
                record.own = { surplus_marks = #own, plans = ladder(prob, structure, with(own, {})) }
            end
        end)
        if ok then
            done = done + 1
        else
            failed = failed + 1
            record.error = tostring(err)
        end
        out:write(json.encode(record), "\n")
        out:flush()
    end
end
out:close()
io.write(string.format("marker price: %d problem(s) written to %s, %d failed\n", done, out_path, failed))
