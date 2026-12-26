---@diagnostic disable: undefined-global
-- Join the audit's two readers and report: the mechanical triage (recomputed
-- here from the facts lines) and the reviewer model's verdict lines.
--
--   lua tests/audit/aggregate.lua --sheets <dir>... [--verdicts [<label>=]<dir|file>]...
--        [--expected <file.tsv>] [--sample <file.tsv>] [--report <file.md>] [--tsv <file.tsv>]
--
--   --sheets    a directory written by make_sheets.lua (its facts*.jsonl are read).
--   --verdicts  one reviewer run: a JSON-lines file, or a directory whose *.jsonl
--               are read together. Each line is { "sheet": "<file stem>",
--               "read": { ... }, "verdict": "OK"|"NG"|"REVIEW",
--               "findings": [ { "type", "evidence" } ], "summary_ja": "..." }
--               (tests/audit/JUDGE.md). The `read` block is checked against
--               the facts. Repeat the flag to compare runs.
--   --expected  known answers (calibration): tab-separated
--               sheet, verdict, finding types (comma-separated, may be empty), origin, note.
--               The types are compared as a set where the verdict agrees; an
--               answer that is not OK and names no type asks for none.
--   --sample    the <prefix>.tsv of make_sample.lua, when the reviewer read a drawn
--               sample: adds, per layer, what the sheets read say about the rest.
--   --report    write the report there as well as to stdout.
--   --tsv       one line per sheet with both readings, for a spreadsheet.
--
-- Exit status: 0 always (this is a report, not a gate). Run from the repo root.

require "tests/headless_env"

local A = require "tests/audit/audit_lib"
local json_read = require "tests/audit/json_read"
local sampling = require "tests/audit/sampling"
local triage = require "tests/audit/triage"

local VERDICTS = { "OK", "REVIEW", "NG" }
local MAX_LISTED = 400

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/aggregate.lua --sheets <dir>... [--verdicts [<label>=]<dir|file>]... [--expected <file.tsv>] [--sample <file.tsv>] [--report <file.md>] [--tsv <file.tsv>]\n")
    os.exit(2)
end

local sheet_dirs, runs, expected_path, sample_path, report_path, tsv_path = {}, {}, nil, nil, nil, nil
do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    while i <= #arg do
        local flag = arg[i]
        if flag == "--sheets" then sheet_dirs[#sheet_dirs + 1] = value()
        elseif flag == "--verdicts" then
            local v = value()
            local label, path = v:match("^([%w_%-%.]+)=(.+)$")
            runs[#runs + 1] = { label = label or ("run" .. (#runs + 1)), path = path or v }
        elseif flag == "--expected" then expected_path = value()
        elseif flag == "--sample" then sample_path = value()
        elseif flag == "--report" then report_path = value()
        elseif flag == "--tsv" then tsv_path = value()
        else usage("unknown argument: " .. tostring(flag)) end
        i = i + 1
    end
end
if #sheet_dirs == 0 then usage("--sheets is required") end

local function stem_of(name) return (name:gsub("%.md$", "")) end

-- ---- read ---------------------------------------------------------------------

---@type table<string, table> sheet stem -> { facts, triage }
local sheets = {}
---@type string[]
local order = {}
for _, dir in ipairs(sheet_dirs) do
    for _, path in ipairs(A.list_files(dir, "^facts.*%.jsonl$")) do
        local records, rejected = json_read.read_lines(path)
        if #rejected > 0 then io.stderr:write(string.format("%s: %d unreadable line(s)\n", path, #rejected)) end
        for _, facts in ipairs(records) do
            local stem = stem_of(facts.sheet or "")
            if not sheets[stem] then order[#order + 1] = stem end
            sheets[stem] = { facts = facts, triage = triage.triage(facts) }
        end
    end
end
table.sort(order)

---@param text any
---@return string? "OK" | "REVIEW" | "NG"
local function normal_verdict(text)
    if type(text) ~= "string" then return nil end
    local upper = text:upper()
    if upper == "OK" or upper == "NG" or upper == "REVIEW" then return upper end
    if text == "要確認" then return "REVIEW" end
    return nil
end

for _, run in ipairs(runs) do
    run.verdicts, run.rejected, run.unknown, run.duplicates = {}, 0, {}, 0
    -- A path ending in .jsonl is one file; anything else is a directory of them.
    local paths = run.path:match("%.jsonl$") and { run.path } or A.list_files(run.path, "%.jsonl$")
    for _, path in ipairs(paths) do
        local records, rejected = json_read.read_lines(path)
        run.rejected = run.rejected + #rejected
        for _, record in ipairs(records) do
            local stem = stem_of(tostring(record.sheet or ""))
            local verdict = normal_verdict(record.verdict)
            if not sheets[stem] then
                run.unknown[#run.unknown + 1] = stem
            elseif not verdict then
                run.rejected = run.rejected + 1
            else
                if run.verdicts[stem] then run.duplicates = run.duplicates + 1 end
                local types = {}
                for _, finding in ipairs(type(record.findings) == "table" and record.findings or {}) do
                    if type(finding) == "table" and type(finding.type) == "string" then types[#types + 1] = finding.type end
                end
                run.verdicts[stem] = {
                    verdict = verdict, types = types,
                    summary = type(record.summary_ja) == "string" and record.summary_ja or "",
                    read = type(record.read) == "table" and record.read ~= json_read.null and record.read or nil,
                }
            end
        end
    end
end

---@type table<string, { verdict: string, types: string[], origin: string, note: string }>?
local expected
if expected_path then
    expected = {}
    for line in assert(io.open(expected_path, "r")):lines() do
        if line:find("%S") and not line:match("^#") then
            local fields = {}
            for field in (line .. "\t"):gmatch("([^\t]*)\t") do fields[#fields + 1] = field end
            local verdict = normal_verdict(fields[2])
            if verdict then
                local types = {}
                for name in (fields[3] or ""):gmatch("[^,%s]+") do types[#types + 1] = name end
                expected[stem_of(fields[1])] = { verdict = verdict, types = types, origin = fields[4] or "", note = fields[5] or "" }
            end
        end
    end
end

---What make_sample.lua drew: sheet stem -> its layer, stratum and whether it was drawn.
---@type table<string, { layer: string, stratum: string, drawn: boolean }>?
local sample
if sample_path then
    sample = {}
    local column
    for line in assert(io.open(sample_path, "r")):lines() do
        local fields = {}
        for field in (line:gsub("\r$", "") .. "\t"):gmatch("([^\t]*)\t") do fields[#fields + 1] = field end
        if not column then
            column = {}
            for index, name in ipairs(fields) do column[name] = index end
            if not (column.sheet and column.layer and column.stratum and column.drawn) then
                usage(sample_path .. " has no sheet / layer / stratum / drawn columns: it is not a make_sample.lua <prefix>.tsv")
            end
        elseif fields[column.sheet] and fields[column.sheet] ~= "" then
            sample[stem_of(fields[column.sheet])] = {
                layer = fields[column.layer] or "", stratum = fields[column.stratum] or "", drawn = fields[column.drawn] == "1",
            }
        end
    end
end

-- ---- report -------------------------------------------------------------------

local out = {}
local function add(...) out[#out + 1] = string.format(...) end

local function tally(get)
    local counts = { OK = 0, REVIEW = 0, NG = 0, total = 0 }
    for _, stem in ipairs(order) do
        local verdict = get(stem)
        if verdict then
            counts[verdict] = counts[verdict] + 1
            counts.total = counts.total + 1
        end
    end
    return counts
end

local function counts_line(counts)
    return string.format("OK %d / REVIEW %d / NG %d (of %d)", counts.OK, counts.REVIEW, counts.NG, counts.total)
end

local function type_table(title, get_types)
    local counts, names = {}, {}
    for _, stem in ipairs(order) do
        for _, name in ipairs(get_types(stem) or {}) do
            if not counts[name] then counts[name] = 0; names[#names + 1] = name end
            counts[name] = counts[name] + 1
        end
    end
    table.sort(names, function(a, b)
        if counts[a] ~= counts[b] then return counts[a] > counts[b] end
        return a < b
    end)
    add("%s", title)
    if #names == 0 then add("    (none)") end
    for _, name in ipairs(names) do add("    %-24s %d", name, counts[name]) end
end

---Confusion matrix of two readings over the sheets both have.
local function matrix(title, row_name, get_row, column_name, get_column)
    local cells, both, same = {}, 0, 0
    for _, r in ipairs(VERDICTS) do
        cells[r] = {}
        for _, c in ipairs(VERDICTS) do cells[r][c] = 0 end
    end
    for _, stem in ipairs(order) do
        local r, c = get_row(stem), get_column(stem)
        if r and c then
            cells[r][c] = cells[r][c] + 1
            both = both + 1
            if r == c then same = same + 1 end
        end
    end
    add("%s: %d of %d agree (%.1f%%)", title, same, both, both > 0 and 100 * same / both or 0)
    add("    %-18s %s", row_name .. " \\ " .. column_name, "OK      REVIEW  NG")
    for _, r in ipairs(VERDICTS) do
        add("    %-18s %-7d %-7d %-7d", r, cells[r].OK, cells[r].REVIEW, cells[r].NG)
    end
    return same, both
end

local function triage_verdict(stem) return sheets[stem].triage.verdict end
local function triage_types(stem)
    local types = {}
    for _, finding in ipairs(sheets[stem].triage.findings) do types[#types + 1] = finding.type end
    return types
end
---A list of finding types as one comparable string, whatever their order.
---@param types string[]
---@return string
local function type_key(types)
    local copy = {}
    for index, value in ipairs(types) do copy[index] = value end
    table.sort(copy)
    return table.concat(copy, ",")
end

local function describe(verdict, types)
    if not verdict then return "-" end
    return verdict .. (#types > 0 and (" [" .. table.concat(types, ", ") .. "]") or "")
end

-- The fields of a verdict line's `read` block, in the order of tests/audit/JUDGE.md.
local READ_FIELDS = {
    "state", "targets", "untouched_target", "tighten", "trim", "lean", "keep", "avoidable_imports", "import_total", "clean_references", "machines",
}

---A value of a `read` block, for a report line.
---@param value any
---@return string
local function read_text(value)
    if type(value) ~= "table" or value == json_read.null then return tostring(value) end
    local names = {}
    for index, name in ipairs(value) do names[index] = tostring(name) end
    return "[" .. table.concat(names, ", ") .. "]"
end

---Is a field of the reviewer's `read` block what the sheet says? A quantity is
---held against the number the sheet prints, within the half percent a reader's
---own rounding takes (the sheet prints "1.001e+06"; "1000000" is that number,
---read).
---@param field string One of READ_FIELDS.
---@param got any The reviewer's value.
---@param want any The value of triage.read_of.
---@return boolean
local function read_matches(field, got, want)
    if field == "import_total" or field == "machines" then
        local value = tonumber(got)
        return value ~= nil and math.abs(value - want) <= A.SAME_REL * math.max(math.abs(value), math.abs(want))
    elseif field == "avoidable_imports" then
        return tonumber(got) == want
    elseif field == "clean_references" then
        if type(got) ~= "table" or got == json_read.null then return false end
        local names = {}
        for index, name in ipairs(got) do names[index] = tostring(name):lower() end
        return type_key(names) == type_key(want)
    end
    return got == want
end

---Hold every `read` block of a reviewer run against the facts. Sets `misread`
---(the names of the fields that differ) on each reading that has a block.
---@param run table
---@return { with: integer, right: integer, fields: table<string, integer>, lines: string[] }
local function check_reads(run)
    local result = { with = 0, right = 0, fields = {}, lines = {} }
    for _, stem in ipairs(order) do
        local reading = run.verdicts[stem]
        if reading and reading.read then
            result.with = result.with + 1
            local want, wrong = triage.read_of(sheets[stem].facts), {}
            reading.misread = {}
            for _, field in ipairs(READ_FIELDS) do
                if not read_matches(field, reading.read[field], want[field]) then
                    result.fields[field] = (result.fields[field] or 0) + 1
                    reading.misread[#reading.misread + 1] = field
                    wrong[#wrong + 1] = string.format("%s %s (the sheet: %s)", field, read_text(reading.read[field]), read_text(want[field]))
                end
            end
            if #wrong == 0 then
                result.right = result.right + 1
            else
                result.lines[#result.lines + 1] = string.format("    READ %s (%s, triage %s): %s", stem, reading.verdict,
                    triage_verdict(stem), table.concat(wrong, " | "))
            end
        end
    end
    return result
end

add("AUDIT SUMMARY")
add("sheets: %d", #order)
add("")
add("mechanical triage: %s", counts_line(tally(triage_verdict)))
type_table("findings of the triage:", triage_types)
do
    -- Trouble comes by group (the problems one explorer configuration generated),
    -- which is what make_sample.lua leans on.
    local groups, names, width = {}, {}, 5
    for _, stem in ipairs(order) do
        local _, name = sampling.group_of(sheets[stem].facts)
        if not groups[name] then
            groups[name] = { OK = 0, REVIEW = 0, NG = 0 }
            names[#names + 1] = name
            width = math.max(width, #name)
        end
        groups[name][triage_verdict(stem)] = groups[name][triage_verdict(stem)] + 1
    end
    if #names > 1 then
        table.sort(names)
        add("the triage by group:")
        add("    %-" .. width .. "s %6s %6s %6s %6s  %s", "group", "sheets", "OK", "REVIEW", "NG", "not OK")
        for _, name in ipairs(names) do
            local counts = groups[name]
            local total = counts.OK + counts.REVIEW + counts.NG
            add("    %-" .. width .. "s %6d %6d %6d %6d  %5.0f%%", name, total, counts.OK, counts.REVIEW, counts.NG,
                100 * (counts.REVIEW + counts.NG) / total)
        end
    end
end

for _, run in ipairs(runs) do
    local function run_verdict(stem) return run.verdicts[stem] and run.verdicts[stem].verdict end
    local counts = tally(run_verdict)
    add("")
    add("reviewer run %s: %s", run.label, counts_line(counts))
    add("    sheets without a verdict: %d | unreadable verdict lines: %d | verdicts for unknown sheets: %d | repeated sheets: %d",
        #order - counts.total, run.rejected, #run.unknown, run.duplicates)
    type_table("findings of " .. run.label .. ":", function(stem) return run.verdicts[stem] and run.verdicts[stem].types end)
    matrix("triage vs " .. run.label, "triage", triage_verdict, run.label, run_verdict)
    -- What the reviewer read off the sheet. A verdict that agrees on a misread
    -- sheet agrees by luck, so the reading is counted apart from the verdict.
    local reads = check_reads(run)
    add("what %s read off the sheets (the `read` block against the facts): every field right on %d of %d sheets%s",
        run.label, reads.right, reads.with,
        counts.total > reads.with and string.format(" (%d verdict line(s) carry no block)", counts.total - reads.with) or "")
    if reads.right < reads.with then
        local parts = {}
        for _, field in ipairs(READ_FIELDS) do
            if reads.fields[field] then parts[#parts + 1] = string.format("%s %d", field, reads.fields[field]) end
        end
        add("    fields that differ: %s", table.concat(parts, ", "))
        for index, line in ipairs(reads.lines) do
            if index > MAX_LISTED then
                add("    (+%d more; see the --tsv output)", #reads.lines - MAX_LISTED)
                break
            end
            add("%s", line)
        end
    end
end
for a = 1, #runs do
    for b = a + 1, #runs do
        add("")
        matrix(runs[a].label .. " vs " .. runs[b].label, runs[a].label,
            function(stem) return runs[a].verdicts[stem] and runs[a].verdicts[stem].verdict end, runs[b].label,
            function(stem) return runs[b].verdicts[stem] and runs[b].verdicts[stem].verdict end)
    end
end

if sample then
    -- The strata of the draw, with the sheets of this run's --sheets in them.
    local strata_of, missing = {}, 0
    for _, layer in ipairs(sampling.LAYERS) do strata_of[layer] = {} end
    do
        local by_key = {}
        for _, stem in ipairs(order) do
            local entry = sample[stem]
            if not entry or not strata_of[entry.layer] then
                missing = missing + 1
            else
                local key = entry.layer .. "\t" .. entry.stratum
                if not by_key[key] then
                    by_key[key] = { name = entry.stratum, stems = {} }
                    table.insert(strata_of[entry.layer], by_key[key])
                end
                table.insert(by_key[key].stems, stem)
            end
        end
    end
    for _, run in ipairs(runs) do
        add("")
        add("SAMPLE (%s) read by %s: what the sheets read say about the layer they were drawn from", sample_path, run.label)
        add("    %-11s %7s %6s %6s %8s %9s  %-20s %s", "layer", "sheets", "drawn", "read", "differs", "findings", "estimated to differ",
            string.format("at most (%.0f%%)", 100 * (1 - sampling.RISK)))
        local function new_row(name)
            return { name = name, sheets = 0, drawn = 0, read = 0, differs = 0, findings = 0, estimate = 0, unread = 0, strata = {} }
        end
        local rows, all = {}, new_row("all layers")
        for _, layer in ipairs(sampling.LAYERS) do
            if #strata_of[layer] > 0 then
                local row = new_row(layer)
                for _, stratum in ipairs(strata_of[layer]) do
                    local read, differs = 0, 0
                    for _, stem in ipairs(stratum.stems) do
                        local reading = sample[stem].drawn and run.verdicts[stem]
                        if sample[stem].drawn then row.drawn = row.drawn + 1 end
                        if reading then
                            read = read + 1
                            if reading.verdict ~= triage_verdict(stem) then
                                differs = differs + 1
                            elseif type_key(reading.types) ~= type_key(triage_types(stem)) then
                                row.findings = row.findings + 1
                            end
                        end
                    end
                    row.sheets, row.read, row.differs = row.sheets + #stratum.stems, row.read + read, row.differs + differs
                    -- Every sheet of a stratum had the same chance, so the share
                    -- found among the sheets read is the estimate for all of it.
                    if read > 0 then
                        row.estimate = row.estimate + differs * #stratum.stems / read
                    else
                        row.unread = row.unread + #stratum.stems
                    end
                    row.strata[#row.strata + 1] = { sheets = #stratum.stems, read = read }
                end
                for _, name in ipairs({ "sheets", "drawn", "read", "differs", "findings", "estimate", "unread" }) do
                    all[name] = all[name] + row[name]
                end
                for _, stratum in ipairs(row.strata) do all.strata[#all.strata + 1] = stratum end
                rows[#rows + 1] = row
            end
        end
        rows[#rows + 1] = all
        for _, row in ipairs(rows) do
            local estimate = string.format("%.1f (%.1f%%)", row.estimate, 100 * row.estimate / row.sheets)
            local bound = "-"
            if row.differs == 0 then
                local most = sampling.clean_bound(row.strata, sampling.RISK)
                bound = string.format("%d (%.1f%%)", most, 100 * most / row.sheets)
            end
            add("    %-11s %7d %6d %6d %8d %9d  %-20s %s", row.name, row.sheets, row.drawn, row.read, row.differs, row.findings,
                estimate .. (row.unread > 0 and " +?" or ""), bound)
        end
        add("    differs: the reviewer's verdict is not the triage's. findings: the same verdict, other finding types.")
        add("    at most: only where nothing differs -- with a difference on the table, settle it and draw the layer again.")
        if all.unread > 0 then
            add("    +?: %d sheet(s) sit in strata of which nothing was read; the estimate leaves them out, the bound counts them in full.", all.unread)
        end
        if all.drawn > all.read then
            add("    %d drawn sheet(s) have no verdict yet: until they do, the numbers lean on whichever sheets were read first.", all.drawn - all.read)
        end
        local outside = 0
        for stem in pairs(run.verdicts) do
            if not (sample[stem] and sample[stem].drawn) then outside = outside + 1 end
        end
        if outside > 0 then add("    %d verdict(s) are for sheets the sample did not draw; they are left out here.", outside) end
        if missing > 0 then add("    %d sheet(s) of --sheets are not in the sample file; they are left out here.", missing) end
    end
end

if expected then
    local function expected_verdict(stem) return expected[stem] and expected[stem].verdict end
    add("")
    add("KNOWN ANSWERS (%s)", expected_path)
    local readers = { { label = "triage", get = triage_verdict, types = triage_types } }
    for _, run in ipairs(runs) do
        readers[#readers + 1] = {
            label = run.label,
            get = function(stem) return run.verdicts[stem] and run.verdicts[stem].verdict end,
            types = function(stem) return run.verdicts[stem] and run.verdicts[stem].types or {} end,
        }
    end
    for _, reader in ipairs(readers) do
        add("")
        matrix("expected vs " .. reader.label, "expected", expected_verdict, reader.label, reader.get)
        -- Accuracy per origin of the known answer.
        local by_origin, origins = {}, {}
        for _, stem in ipairs(order) do
            local want, got = expected[stem], reader.get(stem)
            if want and got then
                local entry = by_origin[want.origin]
                if not entry then
                    entry = { same = 0, total = 0 }
                    by_origin[want.origin] = entry
                    origins[#origins + 1] = want.origin
                end
                entry.total = entry.total + 1
                if want.verdict == got then entry.same = entry.same + 1 end
            end
        end
        table.sort(origins)
        for _, origin in ipairs(origins) do
            add("    origin %-22s %d of %d", origin, by_origin[origin].same, by_origin[origin].total)
        end
        local listed = 0
        for _, stem in ipairs(order) do
            local want, got = expected[stem], reader.get(stem)
            if want and got and want.verdict ~= got then
                listed = listed + 1
                add("    MISS %s: expected %s, %s says %s%s", stem, describe(want.verdict, want.types), reader.label,
                    describe(got, reader.types(stem)), want.note ~= "" and ("  (" .. want.note .. ")") or "")
            end
        end
        if listed == 0 then add("    no miss") end
        -- The expected verdict for another reason is half a miss: the finding
        -- types too, where the verdict agrees. A known answer that is not OK
        -- and names no type asks for none (its finding type changes from run
        -- to run, say).
        local agreed, other, unasked = 0, {}, 0
        for _, stem in ipairs(order) do
            local want, got = expected[stem], reader.get(stem)
            if want and got and want.verdict == got then
                if want.verdict ~= "OK" and #want.types == 0 then
                    unasked = unasked + 1
                else
                    agreed = agreed + 1
                    if type_key(want.types) ~= type_key(reader.types(stem)) then other[#other + 1] = stem end
                end
            end
        end
        add("    finding types: %d of the %d with the expected verdict name the expected types%s", agreed - #other, agreed,
            unasked > 0 and string.format(" (%d more ask for no type)", unasked) or "")
        for _, stem in ipairs(other) do
            add("    TYPES %s: expected %s, %s says %s", stem, describe(expected[stem].verdict, expected[stem].types),
                reader.label, describe(reader.get(stem), reader.types(stem)))
        end
    end
end

if #runs > 0 then
    add("")
    add("WHERE THE READERS DISAGREE (each of these is worth a look)")
    local listed = 0
    for _, stem in ipairs(order) do
        local differs = false
        for _, run in ipairs(runs) do
            local reading = run.verdicts[stem]
            if reading and reading.verdict ~= triage_verdict(stem) then differs = true end
        end
        if differs then
            listed = listed + 1
            if listed <= MAX_LISTED then
                add("- %s", stem)
                add("    triage: %s", describe(triage_verdict(stem), triage_types(stem)))
                for _, run in ipairs(runs) do
                    local reading = run.verdicts[stem]
                    if reading then add("    %s: %s  %s", run.label, describe(reading.verdict, reading.types), reading.summary) end
                end
            end
        end
    end
    if listed == 0 then add("(nowhere)") end
    if listed > MAX_LISTED then add("(+%d more; see the --tsv output)", listed - MAX_LISTED) end
end

add("")
add("SHEETS THAT ARE NOT OK FOR THE TRIAGE")
do
    local listed = 0
    for _, wanted in ipairs({ "NG", "REVIEW" }) do
        for _, stem in ipairs(order) do
            if triage_verdict(stem) == wanted then
                listed = listed + 1
                if listed <= MAX_LISTED then
                    local details = {}
                    for _, finding in ipairs(sheets[stem].triage.findings) do
                        details[#details + 1] = string.format("%s: %s", finding.type, finding.detail)
                    end
                    add("- %s %s", wanted, stem)
                    add("    %s", table.concat(details, " | "))
                end
            end
        end
    end
    if listed == 0 then add("(none)") end
    if listed > MAX_LISTED then add("(+%d more; see the --tsv output)", listed - MAX_LISTED) end
end

local text = table.concat(out, "\n") .. "\n"
io.write(text)
if report_path then
    local file = assert(io.open(report_path, "w"))
    file:write(text)
    file:close()
end

if tsv_path then
    local file = assert(io.open(tsv_path, "w"))
    local header = { "sheet", "id", "group", "plan", "machines", "triage", "triage_findings" }
    for _, run in ipairs(runs) do
        header[#header + 1] = run.label
        header[#header + 1] = run.label .. "_findings"
        header[#header + 1] = run.label .. "_summary"
        header[#header + 1] = run.label .. "_misread"
    end
    if expected then header[#header + 1] = "expected" end
    file:write(table.concat(header, "\t"), "\n")
    for _, stem in ipairs(order) do
        local facts = sheets[stem].facts
        local _, group = sampling.group_of(facts)
        local row = {
            stem, tostring(facts.id), group, tostring(facts.plan), string.format("%.6g", facts.machines or 0),
            triage_verdict(stem), table.concat(triage_types(stem), ","),
        }
        for _, run in ipairs(runs) do
            local reading = run.verdicts[stem]
            row[#row + 1] = reading and reading.verdict or ""
            row[#row + 1] = reading and table.concat(reading.types, ",") or ""
            row[#row + 1] = reading and (reading.summary:gsub("[\t\r\n]", " ")) or ""
            -- The fields of the `read` block that are not what the sheet says
            -- ("-": the line carries no block).
            row[#row + 1] = reading and (reading.misread and table.concat(reading.misread, ",") or "-") or ""
        end
        if expected then row[#row + 1] = expected[stem] and expected[stem].verdict or "" end
        file:write(table.concat(row, "\t"), "\n")
    end
    file:close()
end
