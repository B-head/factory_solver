---@diagnostic disable: undefined-global
-- One audited plan, end to end: its books, the reference plans next to it, the
-- sheet and the facts line. Shared by make_sheets.lua and make_calibration.lua.

local json = require "manage/json"
local A = require "tests/audit/audit_lib"
local sheet = require "tests/audit/sheet"

local M = {}

---manage/json writes an untagged table as an object, also when it is a list:
---tag every list in a facts record (a table with no string key) as an array.
---@param value any
---@return any
local function tag_lists(value)
    if type(value) ~= "table" then return value end
    local is_list = true
    for key, item in pairs(value) do
        if type(key) ~= "number" then is_list = false end
        value[key] = tag_lists(item)
    end
    -- An empty table is a list here: the facts record has no empty objects.
    return is_list and json.array(value) or value
end

---A file name for an id ("space-age/seed_1" -> "space-age__seed_1").
---@param id string
---@return string
function M.file_stem(id) return (id:gsub("[/\\]", "__"):gsub("[^%w%._%-]", "_")) end

---The reference plans that do not depend on the audited plan.
---@param prob AuditProblem
---@param structure AuditStructure
---@param names string[] "strict" / "sparing" / "lax" ("tighten", "trim", "lean" and "keep" are skipped: they are per audited plan).
---@return table<string, AuditReference>
function M.references(prob, structure, names)
    local references = {}
    for _, name in ipairs(names) do
        if name ~= "tighten" and name ~= "trim" and name ~= "lean" and name ~= "keep" then
            local plan = A.plan(prob, structure, name)
            references[name] = { plan = plan, ledger = A.ledger(prob, plan.x, structure) }
        end
    end
    return references
end

---The books of one plan and the references shown next to it.
---@param prob AuditProblem
---@param structure AuditStructure
---@param plan AuditPlan
---@param references table<string, AuditReference>
---@param own table<string, boolean> The plans built from the audited plan's own books to add: "tighten", "trim", "lean", "keep".
---@return AuditLedger ledger
---@return table<string, AuditReference> shown
function M.books(prob, structure, plan, references, own)
    local reference = references[plan.name]
    local ledger = (reference and reference.plan == plan) and reference.ledger or A.ledger(prob, plan.x, structure)
    local shown = {}
    for key, value in pairs(references) do shown[key] = value end
    if own.tighten then
        local tightened = A.plan_tighten(prob, ledger)
        local tightened_ledger = A.ledger(prob, tightened.x, structure)
        shown.tighten = {
            plan = tightened, ledger = tightened_ledger,
            improvement = A.improvement(ledger, tightened_ledger, tightened),
        }
    end
    if own.trim then
        local trim = A.plan_trim(prob, ledger)
        local trim_ledger = A.ledger(prob, trim.x, structure)
        shown.trim = { plan = trim, ledger = trim_ledger, trimmed = A.trimmed(ledger, trim_ledger, trim, structure) }
    end
    if own.lean then
        local lean = A.plan_lean(prob, ledger)
        local lean_ledger = A.ledger(prob, lean.x, structure)
        shown.lean = { plan = lean, ledger = lean_ledger, leaned = A.leaned(ledger, lean_ledger, lean, structure) }
    end
    if own.keep then
        local keep = A.plan_keep(prob, ledger)
        local keep_ledger = A.ledger(prob, keep.x, structure)
        shown.keep = { plan = keep, ledger = keep_ledger, kept = A.leaned(ledger, keep_ledger, keep, structure) }
    end
    return ledger, shown
end

---Write `<out_dir>/<stem>.md` and append the facts line.
---@param out_dir string
---@param stem string
---@param facts_file file*
---@param prob AuditProblem As shown in the sheet (a calibration sheet withholds the id).
---@param structure AuditStructure
---@param plan AuditPlan
---@param ledger AuditLedger
---@param shown table<string, AuditReference>
function M.write(out_dir, stem, facts_file, prob, structure, plan, ledger, shown)
    local file = assert(io.open(out_dir .. "/" .. stem .. ".md", "w"), "cannot write into " .. out_dir .. " (does it exist?)")
    file:write(sheet.render(prob, structure, plan, ledger, shown))
    file:close()
    local facts = sheet.facts(prob, structure, plan, ledger, shown)
    facts.sheet = stem .. ".md"
    facts_file:write(json.encode(tag_lists(facts)), "\n")
end

return M
