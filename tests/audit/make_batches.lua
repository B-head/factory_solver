---@diagnostic disable: undefined-global
-- Pack audit sheets into batch files, one per reviewer session.
--
--   lua tests/audit/make_batches.lua --sheets <dir>... --out <dir>
--        [--max-sheets <n>] [--max-bytes <n>] [--only <file>]
--
--   --sheets      directories written by make_sheets.lua (their *.md are packed).
--   --out         where batch_001.md, batch_002.md, ... and batches.tsv go.
--   --max-sheets  sheets per batch at most (default 10).
--   --max-bytes   bytes per batch at most (default 90000, about 25k tokens: one
--                 read for the reviewer). A sheet larger than this gets a batch
--                 of its own.
--   --only        a text file of sheet stems, one per line: pack only those
--                 (e.g. the sheets a first run left without a verdict).
--
-- A batch holds only the sheets -- no facts and no triage, which the reviewer must
-- not see. batches.tsv lists batch file, sheet stem and size. Sheets are packed in
-- name order, so a rerun produces the same batches. Run from the repo root.

require "tests/headless_env"

local A = require "tests/audit/audit_lib"

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/audit/make_batches.lua --sheets <dir>... --out <dir> [--max-sheets <n>] [--max-bytes <n>] [--only <file>]\n")
    os.exit(2)
end

local sheet_dirs, out_dir, max_sheets, max_bytes, only_path = {}, nil, 10, 90000, nil
do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    while i <= #arg do
        local flag = arg[i]
        if flag == "--sheets" then sheet_dirs[#sheet_dirs + 1] = value()
        elseif flag == "--out" then out_dir = value()
        elseif flag == "--max-sheets" then max_sheets = tonumber(value()) or usage("--max-sheets wants a number")
        elseif flag == "--max-bytes" then max_bytes = tonumber(value()) or usage("--max-bytes wants a number")
        elseif flag == "--only" then only_path = value()
        else usage("unknown argument: " .. tostring(flag)) end
        i = i + 1
    end
end
if #sheet_dirs == 0 or not out_dir then usage("--sheets and --out are required") end

---@type table<string, true>?
local only
if only_path then
    only = {}
    for line in assert(io.open(only_path, "r")):lines() do
        local stem = line:match("^%s*(.-)%s*$"):gsub("%.md$", "")
        if stem ~= "" then only[stem] = true end
    end
end

---@type { stem: string, text: string }[]
local sheets = {}
for _, dir in ipairs(sheet_dirs) do
    for _, path in ipairs(A.list_files(dir, "%.md$")) do
        local stem = path:match("([^/\\]+)%.md$")
        if not only or only[stem] then
            local file = assert(io.open(path, "r"))
            sheets[#sheets + 1] = { stem = stem, text = file:read("*a") }
            file:close()
        end
    end
end
table.sort(sheets, function(a, b) return a.stem < b.stem end)
if #sheets == 0 then usage("no sheet found") end

local index = assert(io.open(out_dir .. "/batches.tsv", "w"), "cannot write into " .. out_dir .. " (does it exist?)")
index:write("batch\tsheet\tbytes\n")

local batches, current, current_bytes = 0, {}, 0
local function flush()
    if #current == 0 then return end
    batches = batches + 1
    local name = string.format("batch_%03d.md", batches)
    local file = assert(io.open(out_dir .. "/" .. name, "w"))
    file:write(string.format("AUDIT BATCH %03d: %d sheet(s). Judge each sheet on its own.\n", batches, #current))
    for n, entry in ipairs(current) do
        file:write(string.format("\n######## SHEET %d of %d | sheet key: %s ########\n", n, #current, entry.stem))
        file:write(entry.text)
        file:write(string.format("######## END OF SHEET %d (%s) ########\n", n, entry.stem))
        index:write(string.format("%s\t%s\t%d\n", name, entry.stem, #entry.text))
    end
    file:close()
    current, current_bytes = {}, 0
end
for _, entry in ipairs(sheets) do
    if #current > 0 and (#current >= max_sheets or current_bytes + #entry.text > max_bytes) then flush() end
    current[#current + 1] = entry
    current_bytes = current_bytes + #entry.text
end
flush()
index:close()
io.write(string.format("audit batches: %d sheet(s) in %d batch(es) written to %s\n", #sheets, batches, out_dir))
