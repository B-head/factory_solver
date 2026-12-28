---@diagnostic disable: undefined-global
-- Tables from the lines tests/audit/marker_reach.lua writes.
--
--   lua tests/audit/marker_report.lua [--tsv <file>] <file.jsonl>...
--
-- Prints, in Markdown: how many problems have a smaller plan to ask for, and how
-- far the markers went toward it - per kind of other plan, per problem (toward
-- its smallest other plan), by how much smaller that plan is, by the kind of
-- marker it takes, and per corpus - then what holds the plans the markers left
-- alone (the marker's price, read two ways), and what the marked plans that
-- came out LARGER did to the books the player had not waived, and how the second
-- try ended where the first marking fell short (`second`). Every other table
-- counts the first marking. --tsv also writes one row per (problem, other plan).
-- Run from the repo root.

package.path = "./?.lua;" .. package.path

local json_read = require "tests/audit/json_read"

local tsv_path, files = nil, {}
do
    local i = 1
    while i <= #arg do
        if arg[i] == "--tsv" then
            i = i + 1
            tsv_path = arg[i]
        else
            files[#files + 1] = arg[i]
        end
        i = i + 1
    end
end
if #files == 0 then
    io.stderr:write("usage: lua tests/audit/marker_report.lua [--tsv <file>] <file.jsonl>...\n")
    os.exit(2)
end

local CLASSES = { "arrived", "most", "part", "unchanged", "larger", "broken" }
local CLASS_TITLE = {
    arrived = "arrives (90% of the way or more)", most = "50% to 90%", part = "under 50%",
    unchanged = "unchanged", larger = "larger than without the markers", broken = "no plan, or a target missed",
}
local KINDS = { "trim", "lean", "strict", "sparing", "lax" }

local function field(value) return (value == nil or value == json_read.null) and nil or value end

local TENFOLD = 10

---A plan `to` is far below `from`: a tenth of the machines or less (ten times
---and ten machines; it only names a row of the tables), on the unrounded numbers.
local function tenfold(from, to)
    return from - to >= TENFOLD and from >= TENFOLD * to
end

local function counter() return setmetatable({}, { __index = function() return 0 end }) end
local function bump(t, key, by) t[key] = t[key] + (by or 1) end

local problems, errors, unsound = 0, 0, 0
local with_smaller, with_marks = 0, 0
local per_kind = {}
for _, kind in ipairs(KINDS) do per_kind[kind] = { smaller = 0, no_marks = 0, class = counter() } end
local smallest, smallest_tenfold, any_arrived = counter(), counter(), 0
local smallest_total, smallest_tenfold_total = 0, 0
local by_marker = { surplus = counter(), purchase = counter(), both = counter() }
local by_corpus, corpora = {}, {}
local larger_buys, larger_leaves, larger_either, larger_neither = counter(), counter(), counter(), counter()
local GAPS = { "tenfold", "double", "tenth", "close" }
local GAP_TITLE = {
    tenfold = "ten times and ten machines smaller", double = "half the machines or fewer",
    tenth = "10% to 50% fewer machines", close = "under 10% fewer machines",
}
local by_gap = {}
for _, gap in ipairs(GAPS) do by_gap[gap] = counter() end
-- What a marked unit costs in machines at the shipped price (1 a unit against
-- 2^-6 a machine under "essential"): a plan the markers leave alone is the
-- cheaper one while it saves fewer machines than this per unit marked.
local MACHINES_PER_UNIT = 64
local unchanged_cheap, unchanged_dear = 0, 0
local priced_price, priced = nil, {}
for _, class in ipairs(CLASSES) do priced[class] = counter() end
-- Per class of the first marking: how the second try ended.
local second_total, second_class = 0, {}
for _, class in ipairs(CLASSES) do second_class[class] = counter() end
local rows = {}

for _, path in ipairs(files) do
    for _, record in ipairs(json_read.read_lines(path)) do
        problems = problems + 1
        local shipped = field(record.shipped)
        if field(record.error) then
            errors = errors + 1
        elseif not shipped or shipped.state ~= "finished" or not shipped.targets_ok then
            unsound = unsound + 1
        else
            local has_smaller, best, arrived = false, nil, false
            for _, entry in ipairs(field(record.toward) or {}) do
                local kind = per_kind[entry.name]
                if kind and entry.smaller == true then
                    has_smaller = true
                    kind.smaller = kind.smaller + 1
                    local class = field(entry.reach)
                    if not class then
                        kind.no_marks = kind.no_marks + 1
                    else
                        bump(kind.class, class)
                        local n_surplus, n_purchase = #(field(entry.surplus_marks) or {}), #(field(entry.purchase_marks) or {})
                        local marker = (n_surplus > 0 and n_purchase > 0) and "both" or (n_purchase > 0 and "purchase" or "surplus")
                        entry.marker = marker
                        if class == "arrived" then arrived = true end
                        if not best or entry.machines < best.machines then best = entry end
                        local marked = entry.marked
                        local second = field(entry.second)
                        if second then
                            second_total = second_total + 1
                            bump(second_class[class], second.reach)
                        end
                        rows[#rows + 1] = table.concat({
                            record.id, record.corpus, entry.name, tostring(shipped.machines), tostring(entry.machines),
                            tostring(field(marked.machines) or ""), tostring(n_surplus), tostring(n_purchase), class,
                            tostring(field(entry.share) or ""), tostring(marked.base_unmarked_surplus), tostring(marked.unmarked_surplus),
                            tostring(marked.base_unmarked_import), tostring(marked.unmarked_import),
                            second and tostring(#(field(second.surplus_marks) or {})) or "",
                            second and tostring(#(field(second.purchase_marks) or {})) or "",
                            second and tostring(field(second.marked.machines) or "") or "", second and second.reach or "",
                        }, "\t")
                    end
                end
            end
            if has_smaller then with_smaller = with_smaller + 1 end
            if best then
                with_marks = with_marks + 1
                smallest_total = smallest_total + 1
                bump(smallest, best.reach)
                bump(by_marker[best.marker], best.reach)
                local gap = "close"
                if tenfold(shipped.machines, best.machines) then
                    gap = "tenfold"
                elseif best.machines <= shipped.machines * 0.5 then
                    gap = "double"
                elseif best.machines <= shipped.machines * 0.9 then
                    gap = "tenth"
                end
                bump(by_gap[gap], best.reach)
                if best.reach == "unchanged" then
                    local units = 0
                    for _, list in ipairs({ field(best.surplus_marks) or {}, field(best.purchase_marks) or {} }) do
                        for _, mark in ipairs(list) do units = units + (field(mark.units) or 0) end
                    end
                    if shipped.machines - best.machines < MACHINES_PER_UNIT * units then
                        unchanged_cheap = unchanged_cheap + 1
                    else
                        unchanged_dear = unchanged_dear + 1
                    end
                end
                local other_price = field(best.marked.priced)
                if other_price and other_price[1] then
                    priced_price = other_price[1].price
                    bump(priced[best.reach], field(best.reach_priced)[1])
                end
                if arrived then any_arrived = any_arrived + 1 end
                if tenfold(shipped.machines, best.machines) then
                    smallest_tenfold_total = smallest_tenfold_total + 1
                    bump(smallest_tenfold, best.reach)
                end
                if not by_corpus[record.corpus] then
                    by_corpus[record.corpus] = counter()
                    corpora[#corpora + 1] = record.corpus
                end
                bump(by_corpus[record.corpus], best.reach)
                if best.reach == "larger" then
                    local marked = best.marked
                    local leaves = marked.unmarked_surplus < marked.base_unmarked_surplus * 0.99 - 1e-9
                    local buys = marked.unmarked_import < marked.base_unmarked_import * 0.99 - 1e-9
                    if buys then bump(larger_buys, best.marker) end
                    if leaves then bump(larger_leaves, best.marker) end
                    bump((buys or leaves) and larger_either or larger_neither, best.marker)
                end
            end
        end
    end
end
table.sort(corpora)

local function line(...) io.write(string.format(...), "\n") end
local function row_of(counts)
    local cells = {}
    for _, class in ipairs(CLASSES) do cells[#cells + 1] = tostring(counts[class]) end
    return table.concat(cells, " | ")
end
local header = {}
for _, class in ipairs(CLASSES) do header[#header + 1] = CLASS_TITLE[class] end

line("# Marker reach")
line("")
line("- problems read: %d (%d with an error, %d whose shipped plan is not finished or misses a target)", problems, errors, unsound)
line("- problems with a smaller plan among the other plans: %d", with_smaller)
line("- of those, problems where the smaller plan lets out or brings in something to mark: %d", with_marks)
line("- of those, problems where the markers of at least one other plan arrive: %d", any_arrived)
line("")
line("## Toward the smallest other plan of each problem")
line("")
line("| | problems | %s |", table.concat(header, " | "))
line("| --- | --- | %s |", string.rep("--- | ", #CLASSES):sub(1, -4))
line("| all | %d | %s |", smallest_total, row_of(smallest))
line("| the other plan is ten times and ten machines smaller | %d | %s |", smallest_tenfold_total, row_of(smallest_tenfold))
for _, marker in ipairs({ "surplus", "purchase", "both" }) do
    local total = 0
    for _, class in ipairs(CLASSES) do total = total + by_marker[marker][class] end
    line("| takes %s | %d | %s |", marker == "both" and "both kinds of marker" or ('"' .. (marker == "surplus" and "may be left over" or "may be bought") .. '" only'), total, row_of(by_marker[marker]))
end
line("")
line("## By how much smaller the smallest other plan is")
line("")
line("| the other plan is | %s |", table.concat(header, " | "))
line("| --- | %s |", string.rep("--- | ", #CLASSES):sub(1, -4))
for _, gap in ipairs(GAPS) do line("| %s | %s |", GAP_TITLE[gap], row_of(by_gap[gap])) end
line("")
line("## Per kind of other plan")
line("")
line("| other plan | smaller | nothing to mark | %s |", table.concat(header, " | "))
line("| --- | --- | --- | %s |", string.rep("--- | ", #CLASSES):sub(1, -4))
for _, name in ipairs(KINDS) do
    local kind = per_kind[name]
    line("| %s | %d | %d | %s |", name:upper(), kind.smaller, kind.no_marks, row_of(kind.class))
end
line("")
line("## Per corpus (toward the smallest other plan)")
line("")
line("| corpus | %s |", table.concat(header, " | "))
line("| --- | %s |", string.rep("--- | ", #CLASSES):sub(1, -4))
for _, corpus in ipairs(corpora) do line("| %s | %s |", corpus, row_of(by_corpus[corpus])) end
line("")
line("## What holds the plans the markers leave alone")
line("")
line("- unchanged, and the other plan saves fewer than %d machines per unit marked (the marker's price): %d", MACHINES_PER_UNIT, unchanged_cheap)
line("- unchanged, and it saves that many or more: %d", unchanged_dear)
if priced_price then
    line("")
    line("The same markers at %.3g a unit instead of the shipped price (rows: the shipped price, columns: that price):", priced_price)
    line("")
    line("| shipped price | %s |", table.concat(header, " | "))
    line("| --- | %s |", string.rep("--- | ", #CLASSES):sub(1, -4))
    for _, class in ipairs(CLASSES) do line("| %s | %s |", CLASS_TITLE[class], row_of(priced[class])) end
end
line("")
line("## Marked plans that came out larger (toward the smallest other plan)")
line("")
line("Of what is not marked, against the plan without the new markers (a fall of 1%% or more).")
line("")
line("| markers set | buys less | leaves less over | either | neither |")
line("| --- | --- | --- | --- | --- |")
for _, marker in ipairs({ "surplus", "purchase", "both" }) do
    line("| %s | %d | %d | %d | %d |", marker, larger_buys[marker], larger_leaves[marker], larger_either[marker], larger_neither[marker])
end

line("")
line("## The second try, with all that the other plan lets out or buys marked")
line("")
line("Made toward the plan section H steers to, where the first marking fell short and something was left to mark (%d problems).", second_total)
line("")
line("| first marking | %s |", table.concat(header, " | "))
line("| --- | %s |", string.rep("--- | ", #CLASSES):sub(1, -4))
for _, class in ipairs(CLASSES) do
    if next(second_class[class]) then line("| %s | %s |", CLASS_TITLE[class], row_of(second_class[class])) end
end

if tsv_path then
    local file = assert(io.open(tsv_path, "w"))
    file:write("id\tcorpus\ttoward\tmachines\tmachines_other\tmachines_marked\tsurplus_marks\tpurchase_marks\treach\tshare\tunmarked_surplus_before\tunmarked_surplus_after\tunmarked_import_before\tunmarked_import_after\tsecond_surplus_marks\tsecond_purchase_marks\tmachines_second\treach_second\n")
    table.sort(rows)
    for _, row in ipairs(rows) do file:write(row, "\n") end
    file:close()
end
