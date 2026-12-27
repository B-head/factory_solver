-- The rules of today (triage.triage) and the three questions (triage.questions)
-- side by side on the same facts records, and every plan they part on.
--
-- usage:
--   lua tests/audit/compare_rules.lua [--plan <name>] [--tsv <file>]
--       [--reach <marker_reach.jsonl>]... --facts <dir>...
--
-- --facts  a directory with the facts*.jsonl files of tests/audit/make_sheets.lua.
-- --reach  the lines of tests/audit/marker_reach.lua; question 3 is asked of a
--          plan only where a line for its problem and solver is given.
-- --plan   read the sheets of this plan only (default: all).
-- --tsv    one line per plan: id, plan, both verdicts, both lists of findings.
--
-- Prints the table of old verdict against new verdict, and the moves between
-- them by finding type.

require "tests/headless_env"
local A = require "tests/audit/audit_lib"
local J = require "tests/audit/json_read"
local T = require "tests/audit/triage"

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/compare_rules.lua [--plan <name>] [--tsv <file>] [--reach <file>]... --facts <dir>...\n")
    os.exit(1)
end

---@type string?, string?
local only_plan, tsv_path
local facts_dirs, reach_files = {}, {}
do
    local i = 1
    while i <= #arg do
        local a = arg[i]
        local function value()
            i = i + 1
            return arg[i] or usage(a .. " wants a value")
        end
        if a == "--plan" then only_plan = value()
        elseif a == "--tsv" then tsv_path = value()
        elseif a == "--facts" then facts_dirs[#facts_dirs + 1] = value()
        elseif a == "--reach" then reach_files[#reach_files + 1] = value()
        else usage("unknown argument " .. a) end
        i = i + 1
    end
end
if #facts_dirs == 0 then usage("no --facts given") end

-- reach[norm][problem id]
local reach = {}
for _, path in ipairs(reach_files) do
    for line in io.lines(path) do
        local record = J.decode(line)
        if type(record.norm) == "string" and type(record.shipped) == "table" then
            reach[record.norm] = reach[record.norm] or {}
            reach[record.norm][record.id] = record
        end
    end
end

local function types_of(result)
    local list = {}
    for _, finding in ipairs(result.findings) do list[#list + 1] = finding.type end
    return table.concat(list, ",")
end

local tsv = tsv_path and assert(io.open(tsv_path, "w"))
if tsv then tsv:write("id\tplan\tmachines\told\tnew\told_findings\tnew_findings\told_weighed\tnew_weighed\tnew_detail\n") end

local VERDICTS = { "OK", "REVIEW", "NG" }
local plans, order = {}, {}
for _, dir in ipairs(facts_dirs) do
    for _, path in ipairs(A.list_files(dir, "^facts.*%.jsonl$")) do
        for line in io.lines(path) do
            local facts = J.decode(line)
            if not only_plan or facts.plan == only_plan then
                local old = T.triage(facts)
                local new = T.questions(facts, reach[facts.plan] and reach[facts.plan][facts.id])
                local stats = plans[facts.plan]
                if not stats then
                    stats = { total = 0, cross = {}, moves = {}, new_types = {}, weighed = {} }
                    plans[facts.plan], order[#order + 1] = stats, facts.plan
                end
                stats.total = stats.total + 1
                local cell = old.verdict .. ">" .. new.verdict
                stats.cross[cell] = (stats.cross[cell] or 0) + 1
                local old_types, new_types = types_of(old), types_of(new)
                if old.verdict ~= new.verdict then
                    local move = string.format("%s [%s] -> %s [%s]", old.verdict, old_types, new.verdict, new_types)
                    stats.moves[move] = (stats.moves[move] or 0) + 1
                end
                for _, finding in ipairs(new.findings) do
                    local key = string.format("%d %s %s", finding.question, finding.verdict, finding.type)
                    stats.new_types[key] = (stats.new_types[key] or 0) + 1
                end
                for _, name in ipairs(new.weighed) do stats.weighed[name] = (stats.weighed[name] or 0) + 1 end
                if tsv then
                    local details = {}
                    for _, finding in ipairs(new.findings) do details[#details + 1] = finding.detail end
                    tsv:write(table.concat({
                        facts.id, facts.plan, string.format("%.6g", facts.machines), old.verdict, new.verdict,
                        old_types, new_types, table.concat(old.weighed, ","), table.concat(new.weighed, ","),
                        table.concat(details, " | "),
                    }, "\t"), "\n")
                end
            end
        end
    end
end
if tsv then tsv:close() end

local function sorted(counts)
    local keys = {}
    for key in pairs(counts) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b)
        if counts[a] ~= counts[b] then return counts[a] > counts[b] end
        return a < b
    end)
    return keys
end

table.sort(order)
for _, plan in ipairs(order) do
    local stats = plans[plan]
    io.write(string.format("\n## %s (%d plans)\n\n", plan, stats.total))
    io.write("| rules of today \\ three questions | OK | REVIEW | NG | all |\n| --- | --- | --- | --- | --- |\n")
    local column = { OK = 0, REVIEW = 0, NG = 0 }
    for _, old in ipairs(VERDICTS) do
        local row, sum = {}, 0
        for _, new in ipairs(VERDICTS) do
            local n = stats.cross[old .. ">" .. new] or 0
            row[#row + 1], sum, column[new] = tostring(n), sum + n, column[new] + n
        end
        io.write(string.format("| %s | %s | %d |\n", old, table.concat(row, " | "), sum))
    end
    io.write(string.format("| all | %d | %d | %d | %d |\n", column.OK, column.REVIEW, column.NG, stats.total))
    io.write("\nFindings of the three questions (question, verdict, type):\n\n")
    for _, key in ipairs(sorted(stats.new_types)) do io.write(string.format("- %s: %d\n", key, stats.new_types[key])) end
    io.write("\nLooked at and passed:\n\n")
    for _, key in ipairs(sorted(stats.weighed)) do io.write(string.format("- %s: %d\n", key, stats.weighed[key])) end
    io.write("\nPlans the two part on:\n\n")
    for _, key in ipairs(sorted(stats.moves)) do io.write(string.format("- %d: %s\n", stats.moves[key], key)) end
end
