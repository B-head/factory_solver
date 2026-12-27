---@diagnostic disable: undefined-global
-- Draw the sheets a reviewer reads when it is not to read them all.
--
--   lua tests/audit/make_sample.lua --sheets <dir>... --out <prefix>
--        [--size <layer>=<n>[,<layer>=<n>...]] [--always <corpus>]... [--previous <file.tsv>]
--        [--prone-rate <share>] [--prone-factor <f>] [--minimum <n>] [--group-minimum <n>] [--seed <n>]
--
-- The mechanical triage reads every sheet for nothing, so its reading decides
-- where the reviewer's is spent. A sheet belongs to the first layer that fits:
--
--   always      a corpus named with --always (the hand-built factories): read in full.
--   changed     with --previous (an aggregate.lua --tsv of an earlier run over
--               the same problems): the triage reads the problem differently
--               than it did then -- what a change to the solver did.
--   flagged     the triage says NG or REVIEW.
--   ok_differs  OK, but a reference plan is another plan, the tighten plan
--               found something, section H steered toward a smaller plan, or
--               a rule looked at something and let it pass: the triage
--               weighed a difference, which is where a wrong OK would sit.
--   ok_same     OK, and nothing of that kind: every priced reference plan is
--               the audited plan again.
--
-- --size gives each layer its number of sheets (default changed=60, flagged=60,
-- ok_differs=60, ok_same=40; 0 leaves a layer unread). A layer is split into
-- strata, and each stratum is a simple random sample of its sheets:
--
--   flagged     one stratum per finding type (the first finding that carries the
--               sheet's verdict). Each gets --minimum sheets (default 2) or all
--               it has, the rest goes in proportion to the sheets: a rule that
--               rarely fires is still read.
--   changed     the same for the sheets that are NG or REVIEW now, and one
--               stratum per earlier verdict for those that are OK now.
--   ok_*        one stratum per group -- the problems the explorer generated
--               with one configuration, the unit in which trouble comes. Each
--               gets --group-minimum sheets (default 1), the rest goes in
--               proportion to the sheets, counted --prone-factor (default 2)
--               times for a group prone to trouble: one where at least
--               --prone-rate (default 0.25) of all sheets are NG or REVIEW for
--               the triage.
--
-- Every sheet gets a random number and a stratum takes its lowest ones. --seed
-- (default 1) fixes the numbers, so the same sheets and options give the same
-- sample on any Lua, a larger --size adds sheets without dropping one, and the
-- same problems under another plan get the same numbers (the two samples overlap
-- where the strata do).
--
-- Output: <prefix>.txt, the drawn sheet stems (for make_batches.lua --only);
-- <prefix>.tsv, every sheet with its layer, stratum and chance (for
-- aggregate.lua --sample); <prefix>.md, the report that is also printed.
-- Run from the repo root.

require "tests/headless_env"

local A = require "tests/audit/audit_lib"
local json_read = require "tests/audit/json_read"
local triage = require "tests/audit/triage"
local sampling = require "tests/audit/sampling"

local LAYERS, RISK = sampling.LAYERS, sampling.RISK

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/make_sample.lua --sheets <dir>... --out <prefix> [--size <layer>=<n>,...] [--always <corpus>]... [--previous <file.tsv>] [--prone-rate <share>] [--prone-factor <f>] [--minimum <n>] [--group-minimum <n>] [--seed <n>]\n")
    os.exit(2)
end

local sheet_dirs, out_prefix, previous_path = {}, nil, nil
local size = { changed = 60, flagged = 60, ok_differs = 60, ok_same = 40 }
---@type table<string, true>
local always = {}
local prone_rate, prone_factor, minimum, group_minimum, seed = 0.25, 2, 2, 1, 1
do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    local function number(low)
        local flag = arg[i]
        local n = tonumber(value())
        if not n or n < low then usage(flag .. " wants a number of at least " .. low) end
        return n
    end
    while i <= #arg do
        local flag = arg[i]
        if flag == "--sheets" then sheet_dirs[#sheet_dirs + 1] = value()
        elseif flag == "--out" then out_prefix = value()
        elseif flag == "--previous" then previous_path = value()
        elseif flag == "--always" then always[value()] = true
        elseif flag == "--size" then
            for layer, n in value():gmatch("([^,=]+)=([^,]*)") do
                if not size[layer] then usage("--size knows changed, flagged, ok_differs and ok_same, not " .. layer) end
                size[layer] = tonumber(n) or usage("--size wants <layer>=<number>")
            end
        elseif flag == "--prone-rate" then prone_rate = number(0)
        elseif flag == "--prone-factor" then
            prone_factor = number(0)
            if prone_factor == 0 then usage("--prone-factor must be above 0") end
        elseif flag == "--minimum" then minimum = math.floor(number(0))
        elseif flag == "--group-minimum" then group_minimum = math.floor(number(0))
        elseif flag == "--seed" then seed = math.floor(number(0))
        else usage("unknown argument: " .. tostring(flag)) end
        i = i + 1
    end
end
if #sheet_dirs == 0 or not out_prefix then usage("--sheets and --out are required") end

-- ---- read ---------------------------------------------------------------------

---@class SampleSheet
---@field stem string
---@field facts table
---@field corpus string
---@field group string The corpus and the explorer configuration, or the corpus alone.
---@field verdict "OK"|"REVIEW"|"NG" The triage's.
---@field types string[] Finding types of the triage, in its order.
---@field first_type string? The first finding that carries the verdict.
---@field weighed boolean A rule of the triage looked at something and let it pass (its `weighed`, "not measured" apart).
---@field layer string
---@field stratum string
---@field change string? With --previous: how the triage's reading moved ("OK to NG", "NG, other findings").
---@field key number Random; a stratum takes its lowest.
---@field drawn boolean

---Did a rule look at something and let it pass? "steering_not_measured" says
---only that section H could not be asked.
---@param weighed string[] The triage's `weighed`.
---@return boolean
local function passed_something(weighed)
    for _, name in ipairs(weighed) do
        if name ~= "steering_not_measured" then return true end
    end
    return false
end

---@type SampleSheet[]
local sheets = {}
do
    local by_stem, without_corpus = {}, 0
    for _, dir in ipairs(sheet_dirs) do
        for _, path in ipairs(A.list_files(dir, "^facts.*%.jsonl$")) do
            local records, rejected = json_read.read_lines(path)
            if #rejected > 0 then io.stderr:write(string.format("%s: %d unreadable line(s)\n", path, #rejected)) end
            for _, facts in ipairs(records) do
                local stem = tostring(facts.sheet or ""):gsub("%.md$", "")
                local reading = triage.triage(facts)
                local types, first_type = {}, nil
                for _, finding in ipairs(reading.findings) do
                    types[#types + 1] = finding.type
                    if not first_type and finding.verdict == reading.verdict then first_type = finding.type end
                end
                if type(facts.corpus) ~= "string" then without_corpus = without_corpus + 1 end
                local corpus, group = sampling.group_of(facts)
                local sheet = {
                    stem = stem, facts = facts, corpus = corpus, group = group,
                    verdict = reading.verdict, types = types, first_type = first_type,
                    weighed = passed_something(reading.weighed), drawn = false,
                }
                if not by_stem[stem] then sheets[#sheets + 1] = sheet else sheets[by_stem[stem]] = sheet end
                by_stem[stem] = by_stem[stem] or #sheets
            end
        end
    end
    if #sheets == 0 then usage("no facts line found") end
    if without_corpus > 0 then
        io.stderr:write(string.format(
            "%d facts line(s) name no corpus: sheets written before make_sheets.lua recorded it form one group. Write them again to sample by group.\n",
            without_corpus))
    end
end
table.sort(sheets, function(a, b) return a.stem < b.stem end)

---The triage's reading of each problem in an earlier run, from an aggregate.lua --tsv.
---@type table<string, { verdict: string, types: string }>?
local previous
if previous_path then
    previous = {}
    local column
    for line in assert(io.open(previous_path, "r")):lines() do
        local fields = {}
        for field in (line:gsub("\r$", "") .. "\t"):gmatch("([^\t]*)\t") do fields[#fields + 1] = field end
        if not column then
            column = {}
            for index, name in ipairs(fields) do column[name] = index end
            if not (column.id and column.triage and column.triage_findings) then
                usage(previous_path .. " has no id / triage / triage_findings columns: it is not an aggregate.lua --tsv")
            end
        elseif fields[column.id] and fields[column.id] ~= "" then
            previous[fields[column.id]] = { verdict = fields[column.triage] or "", types = fields[column.triage_findings] or "" }
        end
    end
end

-- ---- layers and strata --------------------------------------------------------

---@type table<string, { name: string, sheets: integer, flagged: integer, prone: boolean, in_layer: table<string, integer>, drawn: table<string, integer> }>
local groups = {}
---@type string[]
local group_names = {}
for _, sheet in ipairs(sheets) do
    local group = groups[sheet.group]
    if not group then
        group = { name = sheet.group, sheets = 0, flagged = 0, prone = false, in_layer = {}, drawn = {} }
        groups[sheet.group] = group
        group_names[#group_names + 1] = sheet.group
    end
    group.sheets = group.sheets + 1
    if sheet.verdict ~= "OK" then group.flagged = group.flagged + 1 end
end
table.sort(group_names)
for _, name in ipairs(group_names) do
    groups[name].prone = groups[name].flagged / groups[name].sheets >= prone_rate
end

---Did the triage have a difference to weigh: a priced reference plan that is not
---the audited plan (or did not finish), a tighten plan that found something, or
---a smaller plan that section H steered toward?
---@param facts table
---@return boolean
local function has_difference(facts)
    for _, name in ipairs(triage.REFERENCES) do
        local record = facts[name]
        if record and not record.same then return true end
    end
    if facts.tighten ~= nil and facts.tighten.verdict ~= "none" then return true end
    local steering = facts.steering
    if type(steering) == "table" and type(steering.toward) == "table" then
        local _, smaller = A.steered_toward(steering.toward, facts.machines)
        return smaller
    end
    return false
end

---@param sheet SampleSheet
---@return string layer
---@return string stratum
local function place(sheet)
    if always[sheet.corpus] then return "always", sheet.corpus end
    local before = previous and previous[sheet.facts.id]
    if before then
        -- The types compare as written: aggregate.lua lists them as the triage found them.
        if before.verdict ~= sheet.verdict then
            sheet.change = before.verdict .. " to " .. sheet.verdict
        elseif before.types ~= table.concat(sheet.types, ",") then
            sheet.change = sheet.verdict .. ", other findings"
        end
        if sheet.change then
            return "changed", sheet.verdict == "OK" and ("OK, was " .. before.verdict) or sheet.first_type or "(no finding)"
        end
    end
    if sheet.verdict ~= "OK" then return "flagged", sheet.first_type or "(no finding)" end
    return (has_difference(sheet.facts) or sheet.weighed) and "ok_differs" or "ok_same", sheet.group
end

-- The layers whose strata are the groups.
local BY_GROUP = { ok_differs = true, ok_same = true }

---@class SampleStratum
---@field layer string
---@field name string
---@field weight number
---@field sheets SampleSheet[]
---@field drawn integer

---@type table<string, SampleStratum[]> layer -> its strata, sorted by name
local strata_of = {}
do
    local by_key = {}
    for _, layer in ipairs(LAYERS) do strata_of[layer] = {} end
    for _, sheet in ipairs(sheets) do
        sheet.layer, sheet.stratum = place(sheet)
        local in_layer = groups[sheet.group].in_layer
        in_layer[sheet.layer] = (in_layer[sheet.layer] or 0) + 1
        local key = sheet.layer .. "\t" .. sheet.stratum
        local stratum = by_key[key]
        if not stratum then
            local prone = BY_GROUP[sheet.layer] and groups[sheet.group].prone
            stratum = { layer = sheet.layer, name = sheet.stratum, weight = prone and prone_factor or 1, sheets = {}, drawn = 0 }
            by_key[key] = stratum
            table.insert(strata_of[sheet.layer], stratum)
        end
        stratum.sheets[#stratum.sheets + 1] = sheet
    end
    for _, layer in ipairs(LAYERS) do
        table.sort(strata_of[layer], function(a, b) return a.name < b.name end)
    end
end

-- ---- draw ---------------------------------------------------------------------

local random = sampling.generator(seed)
-- One number per sheet, in name order: it depends on the seed and on which
-- sheets there are, not on the options or on what the triage says.
for _, sheet in ipairs(sheets) do sheet.key = random() end

for _, layer in ipairs(LAYERS) do
    local strata = strata_of[layer]
    local sizes = {}
    if layer == "always" then
        for _, stratum in ipairs(strata) do sizes[stratum.name] = #stratum.sheets end
    else
        local list = {}
        for _, stratum in ipairs(strata) do list[#list + 1] = { name = stratum.name, sheets = #stratum.sheets, weight = stratum.weight } end
        sizes = sampling.allocate(list, size[layer], BY_GROUP[layer] and group_minimum or minimum)
    end
    for _, stratum in ipairs(strata) do
        stratum.drawn = sizes[stratum.name]
        table.sort(stratum.sheets, function(a, b)
            if a.key ~= b.key then return a.key < b.key end
            return a.stem < b.stem
        end)
        for index = 1, stratum.drawn do
            local sheet = stratum.sheets[index]
            sheet.drawn = true
            local count = groups[sheet.group].drawn
            count[layer] = (count[layer] or 0) + 1
        end
    end
end

-- ---- write --------------------------------------------------------------------

local drawn_total = 0
do
    local stems = assert(io.open(out_prefix .. ".txt", "w"), "cannot write " .. out_prefix .. ".txt")
    local tsv = assert(io.open(out_prefix .. ".tsv", "w"))
    tsv:write("sheet\tcorpus\tgroup\ttriage\ttriage_findings\tchange\tlayer\tstratum\tstratum_sheets\tstratum_drawn\tchance\tdrawn\n")
    local stratum_of = {}
    for _, layer in ipairs(LAYERS) do
        for _, stratum in ipairs(strata_of[layer]) do stratum_of[layer .. "\t" .. stratum.name] = stratum end
    end
    for _, sheet in ipairs(sheets) do
        local stratum = stratum_of[sheet.layer .. "\t" .. sheet.stratum]
        if sheet.drawn then
            drawn_total = drawn_total + 1
            stems:write(sheet.stem, "\n")
        end
        tsv:write(table.concat({
            sheet.stem, sheet.corpus, sheet.group, sheet.verdict, table.concat(sheet.types, ","), sheet.change or "", sheet.layer,
            sheet.stratum,
            tostring(#stratum.sheets), tostring(stratum.drawn), string.format("%.6f", stratum.drawn / #stratum.sheets),
            sheet.drawn and "1" or "0",
        }, "\t"), "\n")
    end
    stems:close()
    tsv:close()
end

local out = {}
local function add(...) out[#out + 1] = string.format(...) end

add("AUDIT SAMPLE")
add("sheets: %d | drawn: %d (%.1f%%) | seed %d", #sheets, drawn_total, 100 * drawn_total / #sheets, seed)
add("a group is prone when at least %.0f%% of its sheets are NG or REVIEW for the triage; its OK sheets count %.3g times when a layer is shared out among the groups",
    100 * prone_rate, prone_factor)
if previous_path then add("earlier run: %s", previous_path) end

add("")
add("LAYERS (a sheet is in the first layer that fits; a stratum is a simple random sample of its sheets)")
add("    %-11s %-28s %7s %6s  %s", "layer", "stratum", "sheets", "drawn", "chance")
for _, layer in ipairs(LAYERS) do
    local strata = strata_of[layer]
    if #strata > 0 then
        local layer_sheets, layer_drawn, read = 0, 0, {}
        -- The groups of a layer take too many lines: they are shown as two sums
        -- here and one by one under GROUPS.
        local tiers = { { name = "prone groups", strata = 0, sheets = 0, drawn = 0 }, { name = "other groups", strata = 0, sheets = 0, drawn = 0 } }
        for _, stratum in ipairs(strata) do
            if BY_GROUP[layer] then
                local tier = tiers[groups[stratum.name].prone and 1 or 2]
                tier.strata, tier.sheets, tier.drawn = tier.strata + 1, tier.sheets + #stratum.sheets, tier.drawn + stratum.drawn
            else
                add("    %-11s %-28s %7d %6d  %.3f", layer, stratum.name, #stratum.sheets, stratum.drawn, stratum.drawn / #stratum.sheets)
            end
            layer_sheets, layer_drawn = layer_sheets + #stratum.sheets, layer_drawn + stratum.drawn
            read[#read + 1] = { sheets = #stratum.sheets, read = stratum.drawn }
        end
        for _, tier in ipairs(tiers) do
            if tier.strata > 0 then
                add("    %-11s %-28s %7d %6d  %.3f on average", layer, string.format("%s (%d strata)", tier.name, tier.strata), tier.sheets,
                    tier.drawn, tier.drawn / tier.sheets)
            end
        end
        local bound = sampling.clean_bound(read, RISK)
        add("    %-11s %-28s %7d %6d  if the reviewer agrees on all of them: at most %d (%.1f%%) of the layer differ (%.0f%% bound)",
            layer, "= the layer", layer_sheets, layer_drawn, bound, 100 * bound / layer_sheets, 100 * (1 - RISK))
    end
end

add("")
add("GROUPS (per layer: sheets drawn / sheets of the group in the layer)")
do
    local shown = {}
    for _, layer in ipairs(LAYERS) do
        if #strata_of[layer] > 0 then shown[#shown + 1] = layer end
    end
    local width = 5
    for _, name in ipairs(group_names) do width = math.max(width, #name) end
    local head = string.format("    %-" .. width .. "s %6s %6s %5s  %-5s", "group", "sheets", "not OK", "rate", "tier")
    for _, layer in ipairs(shown) do head = head .. string.format(" %10s", layer) end
    add("%s %6s", head, "drawn")
    for _, name in ipairs(group_names) do
        local group = groups[name]
        local line = string.format("    %-" .. width .. "s %6d %6d %4.0f%%  %-5s", name, group.sheets, group.flagged,
            100 * group.flagged / group.sheets, group.prone and "prone" or "")
        local total = 0
        for _, layer in ipairs(shown) do
            local cell = group.in_layer[layer] and string.format("%d/%d", group.drawn[layer] or 0, group.in_layer[layer]) or "-"
            line = line .. string.format(" %10s", cell)
            total = total + (group.drawn[layer] or 0)
        end
        add("%s %6d", line, total)
    end
end

---A table of how many sheets carry each label, and how many of them were drawn.
---@param title string
---@param column string
---@param labels fun(sheet: SampleSheet): string[]
local function count_table(title, column, labels)
    local counts, names = {}, {}
    for _, sheet in ipairs(sheets) do
        for _, name in ipairs(labels(sheet)) do
            if not counts[name] then
                counts[name] = { sheets = 0, drawn = 0 }
                names[#names + 1] = name
            end
            counts[name].sheets = counts[name].sheets + 1
            if sheet.drawn then counts[name].drawn = counts[name].drawn + 1 end
        end
    end
    table.sort(names, function(a, b)
        if counts[a].sheets ~= counts[b].sheets then return counts[a].sheets > counts[b].sheets end
        return a < b
    end)
    add("")
    add("%s", title)
    add("    %-24s %6s %6s", column, "sheets", "drawn")
    if #names == 0 then add("    (none)") end
    for _, name in ipairs(names) do add("    %-24s %6d %6d", name, counts[name].sheets, counts[name].drawn) end
end

count_table("CORPORA", "corpus", function(sheet) return { sheet.corpus } end)
if previous then
    count_table("CHANGES since the earlier run", "change", function(sheet) return { sheet.change } end)
end
count_table("FINDING TYPES (sheets that carry the type, as any of their findings)", "type", function(sheet) return sheet.types end)

local text = table.concat(out, "\n") .. "\n"
io.write(text)
local report = assert(io.open(out_prefix .. ".md", "w"))
report:write(text)
report:close()
io.write(string.format("\nsample written to %s.txt (stems), %s.tsv (chances) and %s.md (this report)\n", out_prefix, out_prefix, out_prefix))
