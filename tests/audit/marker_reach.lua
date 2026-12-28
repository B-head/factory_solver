---@diagnostic disable: undefined-global
-- Do the player's markers reach the other plans of a problem?
--
--   lua tests/audit/marker_reach.lua --out <file.jsonl>
--        ( --dump <file> | --dir <dir> | --bundle <file> [--name "<Solution>"] )...
--        [--corpus <label>] [--shard i/n] [--norm essential|legacy]
--        [--toward trim,lean,strict,sparing,lax] [--price <number>]...
--
-- The audit passes a plan that is large because it buys nothing it could make
-- and leaves nothing over it could use, on the ground that the player can ask
-- for the other plan with a marker (the rulings of 2026-12-26 and 2026-12-27 in
-- README.md). This tool measures that ground. Per problem:
--
--   1. the shipped norm solves the problem as it comes (with the markers the
--      problem itself carries, if any);
--   2. the audit's reference plans that meet the targets on fewer machines are
--      the "other plans" a player might want: TRIM and LEAN (smaller on the
--      same imports), STRICT, SPARING and LAX (other prices);
--   3. for each of them the markers a player would set are read off its books
--      (audit_lib.markers_toward): "may be left over" on what it lets out in a
--      larger amount, "may be bought" on what it brings in in a larger amount;
--   4. the shipped pump solves again with those markers (once per distinct set),
--      and the machines of the three plans say how far the markers went
--      (audit_lib.reach);
--   5. toward the plan the audit's verdict rests on (the smallest, at least 5%
--      smaller), where that falls short, everything the other plan lets out and
--      brings in is marked and the pump solves once more (`second`).
--
-- --price solves each marker set once more with both markers at that price a
-- unit instead of the shipped ones (manage/pre_solve.lua surplus_allowance,
-- purchase_allowance; both were 1 under "essential", which is what 64 machines
-- cost, when the README's numbers were taken),
-- and writes the plan under `priced`: where the shipped marker leaves a plan
-- alone and a nearly free one moves it, the price is what holds it.
--
-- One JSON line per problem. `toward` has an entry per smaller plan: its books,
-- the marks, and under `marked` the plan the markers gave, with the books the
-- player has not waived (`unmarked_import`, `unmarked_surplus`) next to those of
-- the unmarked plan (`base_unmarked_*`): a marked plan that runs more machines
-- is the marker doing its job only where it leaves less of them over.
-- tests/audit/marker_report.lua turns the lines into tables.
-- Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local json = require "manage/json"
local pre_solve = require "manage/pre_solve"
local A = require "tests/audit/audit_lib"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/marker_reach.lua --out <file> (--dump <file> | --dir <dir> | --bundle <file> [--name <Solution>])... [--corpus <label>] [--shard i/n] [--norm <norm>] [--toward <names>] [--price <number>]...\n")
    os.exit(2)
end

---@type string?, string?
local out_path, corpus
local shard_i, shard_n, norm = 1, 1, "essential"
local toward_names = { "trim", "lean", "strict", "sparing", "lax" }
---@type number[] Other prices of a marked unit to solve at as well.
local prices = {}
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
        elseif a == "--price" then
            prices[#prices + 1] = assert(tonumber(value()), "--price wants a number")
        elseif a == "--toward" then
            toward_names = {}
            for name in value():gmatch("[^,]+") do toward_names[#toward_names + 1] = name end
        elseif a == "--dump" then
            local path, label = value(), corpus
            loaders[#loaders + 1] = function() return A.load_dump(path, label) end
        elseif a == "--dir" then
            local dir, label = value(), corpus
            for _, path in ipairs(A.list_files(dir, "%.lua$")) do
                loaders[#loaders + 1] = function() return A.load_dump(path, label) end
            end
        elseif a == "--bundle" then
            local path = value()
            local names
            if arg[i + 1] == "--name" then
                i = i + 1
                names = { value() }
            else
                names = A.bundle_names(path)
            end
            for _, name in ipairs(names) do
                loaders[#loaders + 1] = function() return A.load_bundle(path, name) end
            end
        else
            usage("unknown argument " .. a)
        end
        i = i + 1
    end
end
if not out_path or #loaders == 0 then
    usage()
    return
end
if not pre_solve.purchase_allowance[norm] then usage("the norm " .. norm .. " does not act on the markers") end

---manage/json writes an untagged table as an object, also when it is a list:
---tag every list of a record (a table with no string key) as an array.
---@param value any
---@return any
local function tag_lists(value)
    if type(value) ~= "table" then return value end
    local is_list = true
    for key, item in pairs(value) do
        if type(key) ~= "number" then is_list = false end
        value[key] = tag_lists(item)
    end
    return is_list and json.array(value) or value
end

local out = assert(io.open(out_path, "w"))
local done, failed = 0, 0
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local record = {}
        local ok, err = pcall(function()
            local prob = load()
            record.id, record.corpus, record.group, record.norm = prob.id, prob.corpus, prob.group, norm
            local structure = A.structure(prob)
            local shipped = A.plan_shipped(prob, norm)
            local ledger = A.ledger(prob, shipped.x, structure)
            record.shipped = A.steering_books(shipped, ledger, structure)
            record.toward = json.array({})
            if shipped.state ~= "finished" or not A.targets_met(ledger) then return end

            local others = A.other_plans(prob, structure, ledger, toward_names)
            record.toward = tag_lists(A.steering(prob, structure, norm, ledger, others, prices))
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
io.write(string.format("marker reach: %d problem(s) written to %s, %d failed\n", done, out_path, failed))
