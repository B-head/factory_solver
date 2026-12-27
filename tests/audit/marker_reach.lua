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
--      (audit_lib.reach).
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

---Run `fn` with both markers priced at `price` a slot unit.
---@generic T
---@param price number
---@param fn fun(): T
---@return T
local function at_price(price, fn)
    local surplus, purchase = pre_solve.surplus_allowance[norm], pre_solve.purchase_allowance[norm]
    pre_solve.surplus_allowance[norm], pre_solve.purchase_allowance[norm] = price, price
    local ok, result = pcall(fn)
    pre_solve.surplus_allowance[norm], pre_solve.purchase_allowance[norm] = surplus, purchase
    if not ok then error(result, 0) end
    return result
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

---@param marks AuditMark[]
---@return table
local function marks_record(marks)
    local list = {}
    for _, mark in ipairs(marks) do
        list[#list + 1] = {
            key = mark.key, from = round(mark.from), to = round(mark.to), units = round(mark.units),
            target = mark.target, unavoidable = mark.unavoidable,
        }
    end
    return json.array(list)
end

---The plan `name` of a problem and its ledger, or nil when it is not a plan to
---set the shipped one against (not finished, a target missed, or - for the two
---plans built from the audited books - not inside them).
---@param prob AuditProblem
---@param structure AuditStructure
---@param audited AuditLedger
---@param name string
---@return AuditPlan plan
---@return AuditLedger? ledger nil: no plan to compare.
---@return string? verdict Trim / lean: what the audit reads off the plan.
local function other_plan(prob, structure, audited, name)
    local plan
    if name == "trim" then
        plan = A.plan_trim(prob, audited)
    elseif name == "lean" then
        plan = A.plan_lean(prob, audited)
    else
        plan = A.plan(prob, structure, name)
    end
    if plan.state ~= "finished" then return plan, nil, nil end
    local ledger = A.ledger(prob, plan.x, structure)
    local verdict = nil
    if name == "trim" then
        verdict = A.trimmed(audited, ledger, plan, structure).verdict
    elseif name == "lean" then
        verdict = A.leaned(audited, ledger, plan, structure).verdict
    end
    if verdict and verdict ~= "fewer" and verdict ~= "same" then return plan, nil, verdict end
    if not targets_met(ledger) then return plan, nil, verdict end
    return plan, ledger, verdict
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
            record.shipped = read(shipped, ledger, structure)
            record.toward = json.array({})
            if shipped.state ~= "finished" or not targets_met(ledger) then return end

            ---@type table<string, table> Signature of a marker set -> what the marked solve gave.
            local solved = {}
            for _, name in ipairs(toward_names) do
                local plan, other, verdict = other_plan(prob, structure, ledger, name)
                local entry = { name = name, state = plan.state, verdict = verdict }
                record.toward[#record.toward + 1] = entry
                if other then
                    local books = read(plan, other, structure)
                    entry.machines, entry.import, entry.surplus, entry.avoidable =
                        books.machines, books.import, books.surplus, books.avoidable
                    entry.smaller = other.machines < ledger.machines * (1 - A.REACH_MOVED) - 1e-9
                end
                if other and entry.smaller then
                    local toward = A.markers_toward(ledger, other, structure)
                    entry.surplus_marks, entry.purchase_marks = marks_record(toward.surplus), marks_record(toward.purchase)
                    if toward.signature ~= "" then
                        local marked = solved[toward.signature]
                        if not marked then
                            -- The problem's own markers stay; the player adds to them.
                            local markers = { surplus_allowed = {}, purchase_allowed = {} }
                            for field, list in pairs(markers) do
                                for _, typed in ipairs(prob[field] or {}) do list[#list + 1] = typed end
                                for _, typed in ipairs(toward.markers[field] or {}) do list[#list + 1] = typed end
                            end
                            local base_import, base_surplus = A.unmarked_units(ledger, markers)
                            local function marked_plan()
                                local plan_marked = A.plan_shipped(prob, norm, markers)
                                local ledger_marked = A.ledger(prob, plan_marked.x, structure)
                                local books = read(plan_marked, ledger_marked, structure)
                                local import, surplus = A.unmarked_units(ledger_marked, markers)
                                books.unmarked_import, books.unmarked_surplus = round(import), round(surplus)
                                return books
                            end
                            marked = marked_plan()
                            marked.base_unmarked_import, marked.base_unmarked_surplus = round(base_import), round(base_surplus)
                            if #prices > 0 then
                                marked.priced = json.array({})
                                for _, price in ipairs(prices) do
                                    local books = at_price(price, marked_plan)
                                    books.price = price
                                    marked.priced[#marked.priced + 1] = books
                                end
                            end
                            solved[toward.signature] = marked
                        end
                        entry.marked = marked
                        local function reach_of(books)
                            local sound = books.state == "finished" and books.targets_ok
                            local class, share = A.reach(ledger.machines, other.machines, books.machines or 0, sound)
                            return class, share and round(share) or nil
                        end
                        entry.reach, entry.share = reach_of(marked)
                        if marked.priced then
                            entry.reach_priced = json.array({})
                            for _, books in ipairs(marked.priced) do
                                local class = reach_of(books)
                                entry.reach_priced[#entry.reach_priced + 1] = class
                            end
                        end
                    end
                end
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
io.write(string.format("marker reach: %d problem(s) written to %s, %d failed\n", done, out_path, failed))
