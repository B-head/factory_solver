---@diagnostic disable: undefined-global
-- One audited plan, end to end: its books, the reference plans next to it, the
-- sheet and the facts line. Shared by make_sheets.lua and make_calibration.lua.

local json = require "manage/json"
local pre_solve = require "manage/pre_solve"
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
---@return AuditSteering? steering See M.steering.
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
    return ledger, shown, M.steering(prob, structure, plan, ledger, shown)
end

---@class AuditSteering What the markers do to an audited plan (question 3 of tests/audit/RUBRIC.md).
---@field norm string The shipped solver that ran again with the markers.
---@field toward table[] One entry per other plan (tests/audit/audit_lib.lua M.steering).

---Can a player steer the audited plan with markers? Asked only of a plan a
---shipped solver that reads the markers made, when it is finished and meets
---its targets; the other plans are the ones shown next to it.
---@param prob AuditProblem
---@param structure AuditStructure
---@param plan AuditPlan
---@param ledger AuditLedger
---@param shown table<string, AuditReference>
---@return AuditSteering?
function M.steering(prob, structure, plan, ledger, shown)
    if not pre_solve.purchase_allowance[plan.name] then return nil end
    if plan.state ~= "finished" or not A.targets_met(ledger) then return nil end
    ---@type AuditOtherPlan[]
    local others = {}
    for _, name in ipairs({ "trim", "lean", "strict", "sparing", "lax" }) do
        local reference = shown[name]
        if reference and reference.plan ~= plan then
            local other = { name = name, state = reference.plan.state }
            if name == "trim" then other.verdict = reference.trimmed and reference.trimmed.verdict end
            if name == "lean" then other.verdict = reference.leaned and reference.leaned.verdict end
            local inside = not (name == "trim" or name == "lean") or other.verdict == "fewer" or other.verdict == "same"
            if reference.plan.state == "finished" and inside and A.targets_met(reference.ledger) then
                other.ledger = reference.ledger
            end
            others[#others + 1] = other
        end
    end
    return { norm = plan.name, toward = A.steering(prob, structure, plan.name, ledger, others) }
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
---@param steering AuditSteering?
function M.write(out_dir, stem, facts_file, prob, structure, plan, ledger, shown, steering)
    local file = assert(io.open(out_dir .. "/" .. stem .. ".md", "w"), "cannot write into " .. out_dir .. " (does it exist?)")
    file:write(sheet.render(prob, structure, plan, ledger, shown, steering))
    file:close()
    local facts = sheet.facts(prob, structure, plan, ledger, shown, steering)
    facts.sheet = stem .. ".md"
    facts_file:write(json.encode(tag_lists(facts)), "\n")
end

return M
