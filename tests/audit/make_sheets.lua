---@diagnostic disable: undefined-global
-- Write audit sheets: one text sheet per (problem, plan) plus one facts line.
--
--   lua tests/audit/make_sheets.lua --out <dir> [--plan <name>[,<name>...]] [--refs tighten,trim,lean,strict,sparing,lax]
--        ( --dump <file> | --dir <dir> | --bundle <file> [--name "<Solution>"] )...
--        [--corpus <label>] [--shard <i>/<n>]
--
--   --plan     the plan(s) to audit (default "legacy", the shipped default norm):
--              a shipped norm (legacy / l1 / l2 / l2_baseline / linf / batch / smart),
--              "strict", "sparing" or "lax" (the reference formulations themselves), or
--              "file:<path>" for a Lua file returning { ["<recipe key>"] = machines }.
--   --refs     reference plans printed next to the audited one (default
--              "tighten,trim,lean,strict,sparing,lax"; "-" for none. "keep", the floor
--              inside the audited plan's own books, is still computed on request:
--              no rule reads it since 2026-12-28).
--   --dump     one explorer dump.          --dir   every *.lua dump in a directory.
--   --bundle   a bundle16-style file ({ [name] = { constraints, lines } }); every
--              Solution in it, or just --name.
--   --corpus   label used in the sheet id for the following --dump / --dir (dump
--              basenames collide between corpora); default: the directory name.
--   --shard    process only every n-th problem, offset i (1-based), so several
--              processes can share one --dir.
--   --save-plans  also write every audited plan as numbers into this directory:
--              <id>__<plan>.lua, the file "--plan file:<path>" reads back. A plan
--              kept that way can be audited again after the solver that made it
--              has changed (tests/audit/plans holds the ones the calibration set
--              and the casebook of the rubric rest on).
--
-- Output: <out>/<id>__<plan>.md and a line appended to <out>/facts.jsonl (or
-- facts.<i>of<n>.jsonl under --shard). Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local A = require "tests/audit/audit_lib"
local audit = require "tests/audit/audit"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/make_sheets.lua --out <dir> [--plan <names>] [--refs <names>] (--dump <file> | --dir <dir> | --bundle <file> [--name <Solution>])... [--corpus <label>] [--shard i/n] [--save-plans <dir>]\n")
    os.exit(2)
end

local out_dir, plan_names, ref_names = nil, { "legacy" }, { "tighten", "trim", "lean", "strict", "sparing", "lax" }
local corpus, shard_i, shard_n = nil, 1, 1
local plans_dir = nil
---@type (fun(): AuditProblem)[]
local loaders = {}

local function split(list)
    local names = {}
    for name in list:gmatch("[^,]+") do names[#names + 1] = name end
    return names
end

do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    while i <= #arg do
        local flag = arg[i]
        if flag == "--out" then out_dir = value()
        elseif flag == "--plan" then plan_names = split(value())
        elseif flag == "--refs" then
            local v = value()
            ref_names = v == "-" and {} or split(v)
        elseif flag == "--corpus" then corpus = value()
        elseif flag == "--save-plans" then plans_dir = value()
        elseif flag == "--shard" then
            local a, b = value():match("^(%d+)/(%d+)$")
            if not a then usage("--shard wants i/n") end
            shard_i, shard_n = tonumber(a), tonumber(b)
        elseif flag == "--dump" then
            local path, label = value(), corpus
            loaders[#loaders + 1] = function() return A.load_dump(path, label) end
        elseif flag == "--dir" then
            local dir, label = value(), corpus
            for _, path in ipairs(A.list_files(dir, "%.lua$")) do
                loaders[#loaders + 1] = function() return A.load_dump(path, label) end
            end
        elseif flag == "--bundle" then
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
            usage("unknown argument: " .. tostring(flag))
        end
        i = i + 1
    end
end
-- The reference plans that are built from the audited plan's own books.
local own = {}
for _, name in ipairs(ref_names) do
    if name == "tighten" or name == "trim" or name == "lean" or name == "keep" then own[name] = true end
end
if not out_dir then usage("--out is required") end
if #loaders == 0 then usage("nothing to audit") end

local facts_path = out_dir .. (shard_n > 1 and string.format("/facts.%dof%d.jsonl", shard_i, shard_n) or "/facts.jsonl")
local facts_file = assert(io.open(facts_path, "w"), "cannot write " .. facts_path .. " (does the --out directory exist?)")

---Write a plan as numbers: the machine count of every placed recipe that has
---one, under the key the solver names it by. Residue included, so that the
---file gives the books of the plan to the last digit.
---@param path string
---@param prob AuditProblem
---@param plan AuditPlan
local function save_plan(path, prob, plan)
    local rows, seen = {}, {}
    for _, line in ipairs(prob.lines) do
        local key = A.recipe_key(line)
        local machines = plan.x[key] or 0
        if machines ~= 0 and not seen[key] then
            seen[key] = true
            rows[#rows + 1] = string.format("    [%q] = %.17g,", key, machines)
        end
    end
    table.sort(rows)
    local file = assert(io.open(path, "w"), "cannot write " .. path .. " (does the --save-plans directory exist?)")
    file:write(string.format("-- %s: the plan \"%s\" (solver state: %s), machines per placed recipe.\n", prob.id, plan.name, plan.state))
    file:write("-- Written by tests/audit/make_sheets.lua --save-plans; audit it with --plan file:<this file>.\n")
    file:write("return {\n", table.concat(rows, "\n"), #rows > 0 and "\n" or "", "}\n")
    file:close()
end

local done, failed = 0, 0
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local ok, err = pcall(function()
            local prob = load()
            local structure = A.structure(prob)
            local references = audit.references(prob, structure, ref_names)
            for _, name in ipairs(plan_names) do
                local plan = references[name] and references[name].plan or A.plan(prob, structure, name)
                local ledger, shown, steering = audit.books(prob, structure, plan, references, own)
                local stem = audit.file_stem(prob.id) .. "__" .. audit.file_stem(plan.name)
                audit.write(out_dir, stem, facts_file, prob, structure, plan, ledger, shown, steering)
                if plans_dir then save_plan(plans_dir .. "/" .. stem .. ".lua", prob, plan) end
            end
        end)
        if ok then
            done = done + 1
        else
            failed = failed + 1
            io.stderr:write(string.format("FAILED problem %d: %s\n", index, tostring(err)))
        end
    end
end
facts_file:close()
io.write(string.format("audit sheets: %d problem(s) written to %s, %d failed\n", done, out_dir, failed))
