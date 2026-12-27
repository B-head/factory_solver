---@diagnostic disable: undefined-global
-- Write the calibration set: sheets whose right verdict is known, with the
-- problem and the plan's origin withheld, plus the answer key. A reviewer (model
-- or rubric revision) is measured on it before it is trusted with a real audit.
--
--   lua tests/audit/make_calibration.lua --cases <cases.lua> --out <dir>
--        [--bundle <file>] [--root <corpus>=<dir>]... [--only <id>[,<id>...]]
--
--   --cases   a Lua file returning a list of
--               { id = "c017", problem = "<corpus>/<dump stem>" | "bundle16/<Solution>",
--                 plan = "<plan>[+<change>]...", expect = "OK"|"NG"|"REVIEW",
--                 types = { "<finding type>", ... }, origin = "<why the answer is known>", note = "..." }
--             <plan> is anything make_sheets.lua takes (legacy, lax, l1, strict, ...).
--             <change> spoils that plan in a known way; several apply left to right:
--               scale:<f>             every machine count times f
--               zero                  nothing runs
--               drop:<recipe>         that recipe stops (label as printed in the sheet)
--               boost:<recipe>:<f>    that recipe runs f times as many machines
--               set:<recipe>:<n>      that recipe runs n machines
--               state:<name>          the solver state the sheet reports ("unfinished")
--   --bundle  the bundle16-style file the "bundle16/..." problems come from.
--   --root    where the dumps of a corpus are ("space-age=/path/to/explore_sa30").
--   --only    write only these case ids.
--
-- Output in <out>: <id>.md (the sheet: id, problem and plan name withheld),
-- facts.jsonl, expected.tsv (the answer key aggregate.lua takes as --expected) and
-- key.tsv (which problem and plan each id is). Hand the reviewer only batches made
-- from the *.md (make_batches.lua): the key and the facts are not for its eyes.
-- Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local A = require "tests/audit/audit_lib"
local audit = require "tests/audit/audit"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/make_calibration.lua --cases <cases.lua> --out <dir> [--bundle <file>] [--root <corpus>=<dir>]... [--only <ids>]\n")
    os.exit(2)
end

local cases_path, out_dir, bundle_path, roots, only = nil, nil, nil, {}, nil
do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    while i <= #arg do
        local flag = arg[i]
        if flag == "--cases" then cases_path = value()
        elseif flag == "--out" then out_dir = value()
        elseif flag == "--bundle" then bundle_path = value()
        elseif flag == "--root" then
            local corpus, dir = value():match("^([^=]+)=(.+)$")
            if not corpus then usage("--root wants <corpus>=<dir>") end
            roots[corpus] = dir
        elseif flag == "--only" then
            only = {}
            for id in value():gmatch("[^,]+") do only[id] = true end
        else usage("unknown argument: " .. tostring(flag)) end
        i = i + 1
    end
end
if not cases_path or not out_dir then usage("--cases and --out are required") end

---@type { id: string, problem: string, plan: string, expect: string, types: string[]?, origin: string?, note: string? }[]
local cases = assert(loadfile(cases_path))()

---@param id string "<corpus>/<stem>" or "bundle16/<name>"
---@return AuditProblem
local function load_problem(id)
    local corpus, name = id:match("^([^/]+)/(.+)$")
    if corpus == "bundle16" then
        return A.load_bundle(bundle_path or usage("a bundle16 case needs --bundle"), name)
    end
    local dir = roots[corpus] or usage("no --root for corpus " .. tostring(corpus))
    return A.load_dump(dir .. "/" .. name .. ".lua", corpus)
end

local CHANGES = { scale = true, zero = true, drop = true, boost = true, set = true, state = true }

---Split "<plan>+<change>+<change>" into the plan name and its changes. A "+"
---only separates where a change keyword follows it: recipe labels and numbers
---("1e+07") may contain one.
---@param spec string
---@return string base
---@return string[] changes
local function split_plan(spec)
    local parts, from = {}, 1
    local at = 1
    while true do
        local plus = spec:find("+", at, true)
        if not plus then break end
        local word = spec:match("^(%a+)", plus + 1)
        if word and CHANGES[word] then
            parts[#parts + 1] = spec:sub(from, plus - 1)
            from = plus + 1
        end
        at = plus + 1
    end
    parts[#parts + 1] = spec:sub(from)
    return table.remove(parts, 1), parts
end

---Spoil a plan in a known way.
---@param prob AuditProblem
---@param base AuditPlan
---@param change string
---@return AuditPlan
local function spoil(prob, base, change)
    local x = {}
    for key, value in pairs(base.x) do x[key] = value end
    local state = base.state
    local function key_of(label)
        for _, line in ipairs(prob.lines) do
            if A.recipe_label(line.recipe_typed_name) == label then return A.recipe_key(line) end
        end
        error("no placed recipe is labelled " .. label, 0)
    end
    local kind, rest = change:match("^(%a+):?(.*)$")
    if kind == "scale" then
        local factor = assert(tonumber(rest), "scale:<f>")
        for _, line in ipairs(prob.lines) do
            local key = A.recipe_key(line)
            x[key] = (x[key] or 0) * factor
        end
    elseif kind == "zero" then
        for _, line in ipairs(prob.lines) do x[A.recipe_key(line)] = 0 end
    elseif kind == "drop" then
        x[key_of(rest)] = 0
    elseif kind == "boost" then
        local label, factor = rest:match("^(.+):([%d%.eE%+%-]+)$")
        local key = key_of(label or "")
        x[key] = (x[key] or 0) * tonumber(factor)
    elseif kind == "set" then
        local label, machines = rest:match("^(.+):([%d%.eE%+%-]+)$")
        x[key_of(label or "")] = tonumber(machines)
    elseif kind == "state" then
        state = rest
    else
        error("unknown change: " .. change, 0)
    end
    -- A spoiled plan stands for what a solver could have returned, so unless the
    -- change says otherwise it keeps the state of the plan it was made from.
    return { name = base.name .. "+" .. change, state = state, x = x }
end

-- Group the cases by problem: structure and reference plans are per problem.
local by_problem, problems = {}, {}
for _, case in ipairs(cases) do
    if not only or only[case.id] then
        if not by_problem[case.problem] then
            by_problem[case.problem] = {}
            problems[#problems + 1] = case.problem
        end
        table.insert(by_problem[case.problem], case)
    end
end

local facts_file = assert(io.open(out_dir .. "/facts.jsonl", only and "a" or "w"), "cannot write into " .. out_dir .. " (does it exist?)")
local lines_expected, lines_key = {}, {}
local done, failed = 0, 0
for _, problem_id in ipairs(problems) do
    local ok, err = pcall(function()
        local prob = load_problem(problem_id)
        local structure = A.structure(prob)
        local references = audit.references(prob, structure, { "strict", "sparing", "lax" })
        local plans = {}
        for _, case in ipairs(by_problem[problem_id]) do
            local base_name, changes = split_plan(case.plan)
            plans[base_name] = plans[base_name]
                or (references[base_name] and references[base_name].plan)
                or A.plan(prob, structure, base_name)
            local plan = plans[base_name]
            for _, change in ipairs(changes) do plan = spoil(prob, plan, change) end
            local ledger, shown, steering = audit.books(prob, structure, plan, references, { tighten = true, trim = true, lean = true, keep = true })
            -- A plan changed by hand is no solver's plan: nothing to steer.
            if #changes > 0 then steering = nil end
            -- What the reviewer sees names neither the problem nor the plan.
            local blind_prob = {}
            for key, value in pairs(prob) do blind_prob[key] = value end
            blind_prob.id, blind_prob.title = "calibration/" .. case.id, "(calibration case)"
            blind_prob.corpus, blind_prob.group = "calibration", nil
            local blind_plan = { name = "(withheld)", state = plan.state, x = plan.x }
            audit.write(out_dir, case.id, facts_file, blind_prob, structure, blind_plan, ledger, shown, steering)
            lines_expected[#lines_expected + 1] = table.concat({
                case.id, case.expect, table.concat(case.types or {}, ","), case.origin or "", case.note or "",
            }, "\t")
            lines_key[#lines_key + 1] = table.concat({ case.id, case.problem, case.plan }, "\t")
            done = done + 1
        end
    end)
    if not ok then
        failed = failed + 1
        io.stderr:write(string.format("FAILED %s: %s\n", problem_id, tostring(err)))
    end
end
facts_file:close()

if not only then
    table.sort(lines_expected)
    table.sort(lines_key)
    local file = assert(io.open(out_dir .. "/expected.tsv", "w"))
    file:write("# sheet\tverdict\tfinding types\torigin\tnote\n", table.concat(lines_expected, "\n"), "\n")
    file:close()
    file = assert(io.open(out_dir .. "/key.tsv", "w"))
    file:write("# sheet\tproblem\tplan\n", table.concat(lines_key, "\n"), "\n")
    file:close()
end
io.write(string.format("calibration: %d case(s) written to %s, %d problem(s) failed\n", done, out_dir, failed))
