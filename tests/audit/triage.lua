-- The mechanical reading of an audited plan: the rules of tests/audit/RUBRIC.md
-- that need no judgment, applied to the facts record of a sheet.
--
-- It is the second, independent reader. The reviewer model judges the sheet
-- without seeing this result, and tests/audit/aggregate.lua lists where the two
-- disagree -- a disagreement is either a rule the rubric states badly or
-- something only a reader notices, and both are worth a look.
--
-- The rules are three questions (the rework of 2026-12-28, tests/audit/README.md).
-- Until then the audit asked "is this the plan a player wants" and answered
-- from the structure of the recipe set plus thresholds of scale and balance.
-- Since the player can say which materials may be bought and which may be
-- left over, which of two plans is wanted is theirs to say, with a marker.
-- What is left for an audit to check:
--
--   1. Is the plan broken?            (wrong whatever the markers)       -> NG
--   2. Does it follow the declared order, given the markers?             -> NG
--   3. Can a player steer it with markers?                               -> REVIEW
--
-- The declared order, most important first: (a) the targets are met by running
-- recipes; (b) no unmarked material is bought, raw inputs apart, beyond what
-- the targets need; (c) no unmarked material is left over, positions where
-- something has to leave apart, on whatever machines; (d) the fewest machines.
-- A marker takes one material out of (b) or (c). The order is declared with
-- finite rates (tests/audit/audit_lib.lua RATE_PURCHASE, RATE_SURPLUS,
-- order_worth): a plan that departs from the strict order by less than these
-- rates pay for is not a defect; it is passed and named in `weighed`.
--
-- Every number below is quoted in RUBRIC.md; change them together.
--
-- The reviewer has the printed sheet, so every comparison here is made on the
-- number as the sheet shows it (tests/audit/shown.lua): a book cut by 19.98%
-- prints as "-20.0%" and is a cut of 20% to both readers.

local A = require "tests/audit/audit_lib"
local S = require "tests/audit/shown"

local M = {}

-- What counts as a difference. A book that disappears or shrinks by this share
-- is a change worth a finding; below it two solves of the same plan differ by
-- as much.
M.MATERIAL_CUT = 0.2
-- The same books on fewer machines is waste from this share of the machines on
-- (below it the builder's rounding up of fractional machines hides it). No plan
-- of a shipped solver has shown any, so the share only guards against noise.
M.WASTE_CUT = 0.05

local RANK = { OK = 0, REVIEW = 1, NG = 2 }
-- The priced reference plans of a facts record, in the order they are consulted.
local REFERENCES = { "strict", "sparing", "lax" }
M.REFERENCES = REFERENCES

---@param record table? A reference plan's books (facts.strict / facts.lax).
---@return boolean
local function usable(record)
    return record ~= nil and record.state == "finished" and record.targets_ok
end

-- Every comparison at a threshold is inclusive and carries this much slack, far
-- below what the sheet prints: half of a printed total, or a hundred times a
-- share, must not miss the number it equals by the last bit of a double.
local EDGE = 1e-6

---@param a number
---@param b number
---@return boolean a <= b, within EDGE of the larger.
local function at_most(a, b)
    return a <= b + EDGE * math.max(math.abs(a), math.abs(b))
end

---Does the sheet show an amount as gone, or cut by at least `share` ("gone", or
---a percentage at or beyond it)?
---@param from number
---@param to number
---@param share number
---@return boolean
local function cut_by(from, to, share)
    local percent = S.percent(from, to)
    return percent ~= nil and at_most(percent, -100 * share)
end

---Is one total at most `share` of another, as the sheet shows it ("xK the
---audited total"; no factor is printed for a total of zero)?
---@param part number The reference plan's total.
---@param whole number The audited plan's, above zero.
---@param share number
---@return boolean
local function within(part, whole, share)
    if part <= 0 then return true end
    local times = S.factor(part, whole)
    return times ~= nil and at_most(times, share)
end

---Imports of materials no plan is ever forced to import (the facts record
---carries no traces: tests/audit/audit_lib.lua keeps those apart).
---@param record table
---@return table[]
local function avoidable_imports(record)
    local list = {}
    for _, import in ipairs(record.imports) do
        if import.class ~= "makeup" then list[#list + 1] = import end
    end
    return list
end

---A reference plan that meets the targets and imports at loop-makeup positions only.
---@param record table?
---@return boolean
local function clean(record)
    return usable(record) and #avoidable_imports(record) == 0
end

---Does the problem ask only for what none of its recipes touches? Every target
---is missed, and each is a material no placed recipe makes or uses (or a recipe
---that is not placed). No plan can meet one; the fault is in the problem.
---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@return boolean
function M.no_recipe(facts)
    local missed = facts.missed_targets or {}
    if #missed == 0 or #missed ~= facts.targets then return false end
    for _, target in ipairs(missed) do
        if not target.absent then return false end
    end
    return true
end

---The verdict of the three questions on one plan.
---
---Question 3 reads the steering record of the facts (section H of the sheet),
---or `reach` in its place: a line of tests/audit/marker_reach.lua for the same
---problem and solver, for facts written before the sheet had a section H.
---With neither, question 3 is not asked and `weighed` says so
---(`steering_not_measured`).
---
---`weighed` otherwise names what was looked at and passed: `within_rates` (a
---reference plan buys less, but by less than the declared rates pay for),
---`purchase_needed` (a makeable material is bought and no reference plan
---meets the targets without buying one), `larger_in_order` (the markers made
---the plan larger and it buys or leaves less of what is unmarked),
---`nothing_to_mark` (a smaller plan exists that differs in no book a marker
---could name), `no_target_to_meet` (no placed recipe makes or uses a target,
---and the plan does nothing).
---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@param reach table? A marker-reach record for the same problem and solver, in place of facts.steering.
---@return { verdict: "OK"|"REVIEW"|"NG", findings: { type: string, verdict: string, question: integer, detail: string }[], weighed: string[] }
function M.triage(facts, reach)
    local findings = {}
    ---@type string[]
    local weighed = {}
    local function add(question, verdict, kind, detail, ...)
        findings[#findings + 1] = { type = kind, verdict = verdict, question = question, detail = string.format(detail, ...) }
    end
    local tighten = facts.tighten

    -- Question 1. Broken, whatever the markers.
    if facts.state ~= "finished" and facts.state ~= "given" then
        add(1, "NG", "not_converged", "solver state %s", tostring(facts.state))
    end
    if not facts.targets_ok then
        local untouched
        for _, missed in ipairs(facts.missed_targets) do
            if missed.untouched then untouched = untouched or missed.target end
        end
        local no_recipe = M.no_recipe(facts)
        local shown
        if tighten and tighten.targets_better and (tighten.verdict == "books" or tighten.verdict == "books_raw") then
            shown = "tighten"
        end
        -- Targets come first in the order, before what is bought: a plan
        -- that buys a makeable material and meets the targets is a witness too.
        for _, name in ipairs(REFERENCES) do
            if not shown and usable(facts[name]) then shown = name end
        end
        if untouched then
            add(1, "NG", "target_missed", "no running recipe makes or uses the target material %s", untouched)
        elseif no_recipe then
            -- The problem asks for what none of its recipes touches. No plan
            -- can meet a target, so the right plan does nothing at all
            -- (decision of 2026-12-28); anything it runs, buys or leaves over
            -- serves no target.
            if facts.running == 0 and #facts.imports == 0 and #facts.exports == 0 then
                weighed[#weighed + 1] = "no_target_to_meet"
            else
                add(1, "NG", "runs_without_target",
                    "no placed recipe makes or uses a target, and the plan still runs %d recipe(s) on %.4g machines (%d import(s), %d export(s))",
                    facts.running, facts.machines, #facts.imports, #facts.exports)
            end
        elseif shown then
            add(1, "NG", "target_missed", "a target is not met although the %s plan meets every target", shown)
        else
            -- No plan on the sheet meets it either: the problem asks for what
            -- its recipes cannot do. Not a question about the plan, and no
            -- marker answers it; kept apart under its own name.
            add(1, "REVIEW", "target_unreachable", "a target is not met, and no reference plan meets it either")
        end
    end
    local improved = false
    if tighten then
        local material = tighten.targets_better
        for _, entry in ipairs(tighten.lowered) do
            local free = entry.status == "export" and entry.class == "unavoidable" and not entry.target
            if not free and cut_by(entry.from, entry.to, M.MATERIAL_CUT) then material = true end
        end
        if tighten.verdict == "books_raw" and material then
            improved = true
            add(1, "NG", "improvable_with_raw", "a book can be improved by drawing more raw input and nothing else (%d lowered, %.4g machines instead of %.4g)",
                #tighten.lowered, tighten.machines, facts.machines)
        elseif tighten.verdict == "machines" and cut_by(facts.machines, tighten.machines, M.WASTE_CUT) then
            add(1, "NG", "wasted_machines", "the same books run on %.4g machines instead of %.4g", tighten.machines, facts.machines)
        -- Question 2, the surplus side and the proof of it: an unmarked book
        -- gets smaller and no other grows. Machines are not asked.
        elseif tighten.verdict == "books" and material then
            improved = true
            add(2, "NG", "improvable", "a book can be improved with nothing made worse (%d lowered, %.4g machines instead of %.4g)",
                #tighten.lowered, tighten.machines, facts.machines)
        end
    end

    -- Question 2, the purchase side. What the targets need is bought at
    -- loop-makeup positions; a material the recipes can make is never needed.
    -- So the plans to hold the audited one against are the reference plans
    -- that buy at loop-makeup positions only: one that buys a makeable
    -- material itself is small for that reason and proves nothing.
    --
    -- (i) A makeable material is bought and such a reference plan meets the
    -- targets: the purchase was not needed, on whatever machines.
    -- (ii) Only makeup is bought, and such a reference plan buys less of it.
    -- Purchases of different materials are added up in the solver's units,
    -- the one sum the order needs; the declared rates say how much surplus
    -- and how many machines the saving is worth.
    local outsourced = avoidable_imports(facts)
    if #outsourced > 0 then
        local witness
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and (not witness or record.machines < facts[witness].machines) then witness = name end
        end
        if witness then
            add(2, "NG", "outsourced", "%d makeable material(s) bought (largest %s); the %s plan does without on %.4g machines (audited %.4g)",
                #outsourced, outsourced[1].material, witness, facts[witness].machines, facts.machines)
        else
            weighed[#weighed + 1] = "purchase_needed"
        end
    elseif not improved and facts.targets_ok and facts.import_units > 0 then
        local best, best_worth, cheaper = nil, 0, false
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and not record.same and within(record.import_units, facts.import_units, 1 - M.MATERIAL_CUT) then
                cheaper = true
                local value = A.order_worth(facts.import_units - record.import_units,
                    record.surplus_units - facts.surplus_units, record.machines - facts.machines)
                if value > best_worth then best, best_worth = name, value end
            end
        end
        if best then
            local record = facts[best]
            add(2, "NG", "makeup_excess",
                "the %s plan meets the targets on %.4g units/s of loop-makeup purchases instead of %.4g (avoidable surplus %.4g instead of %.4g units/s, machines %.4g instead of %.4g)",
                best, record.import_units, facts.import_units, record.surplus_units, facts.surplus_units, record.machines, facts.machines)
        elseif cheaper then
            weighed[#weighed + 1] = "within_rates"
        end
    end

    -- Question 3. Where another plan runs at least A.STEER_CUT fewer machines,
    -- the materials it buys and leaves over more of were marked and the shipped
    -- solver ran again: did the plan go there? Where it did not, all the other
    -- plan buys and leaves over was marked and the solver ran once more
    -- (`second`): arriving then is arriving, anything else is read off the
    -- first marking.
    -- Asked of a plan the first two questions pass: a plan that is broken or
    -- off the order is to be fixed, not steered.
    local steering = reach or facts.steering
    local defect = false
    for _, finding in ipairs(findings) do
        if finding.verdict == "NG" then defect = true end
    end
    if defect then
        -- Nothing to add.
    elseif type(steering) ~= "table" or type(steering.toward) ~= "table" then
        weighed[#weighed + 1] = "steering_not_measured"
    else
        local other, smaller = A.steered_toward(steering.toward, facts.machines)
        if smaller and not other then
            weighed[#weighed + 1] = "nothing_to_mark"
        elseif other then
            local marked = other.marked
            local marks = #other.surplus_marks + #other.purchase_marks
            if A.steered(other) == "arrived" then
                -- The player gets there, if only with every mark set.
                if other.reach ~= "arrived" then weighed[#weighed + 1] = "arrives_with_all_marks" end
            elseif other.reach == "broken" then
                add(3, "REVIEW", "marker_breaks", "with the %d marker(s) that ask for the %s plan, the solver gives no plan that meets the targets (state %s)",
                    marks, other.name, tostring(marked.state))
            elseif other.reach == "unchanged" then
                add(3, "REVIEW", "marker_unmoved", "the %s plan runs %.4g machines instead of %.4g; the %d marker(s) that ask for it change nothing",
                    other.name, other.machines, facts.machines, marks)
            elseif other.reach == "part" or other.reach == "most" then
                add(3, "REVIEW", "marker_short", "the %s plan runs %.4g machines instead of %.4g; the %d marker(s) that ask for it stop at %.4g",
                    other.name, other.machines, facts.machines, marks, marked.machines)
            elseif other.reach == "larger" then
                if A.clears_unmarked(marked) then
                    weighed[#weighed + 1] = "larger_in_order"
                else
                    add(3, "REVIEW", "marker_larger", "the %d marker(s) that ask for the %s plan (%.4g machines) give %.4g machines instead of %.4g, and nothing unmarked is bought or left over less",
                        marks, other.name, other.machines, marked.machines, facts.machines)
                end
            end
        end
    end

    local verdict = "OK"
    for _, finding in ipairs(findings) do
        if RANK[finding.verdict] > RANK[verdict] then verdict = finding.verdict end
    end
    return { verdict = verdict, findings = findings, weighed = weighed }
end

---What the sheet of a facts record says in the fields of a verdict line's `read`
---block (tests/audit/JUDGE.md): the things the rules hang on, which the reviewer
---writes down before deciding. tests/audit/aggregate.lua compares the reviewer's
---block with this. A verdict that agrees with the triage on a sheet the reviewer
---misread agrees by luck, and the count of verdicts alone would not show it.
---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@return { state: string, targets: "all_met"|"missed"|"no_recipe", untouched_target: boolean, tighten: string, avoidable_imports: integer, import_total: number, clean_references: string[], machines: number, steering: string }
function M.read_of(facts)
    local untouched = false
    for _, missed in ipairs(facts.missed_targets or {}) do
        if missed.untouched then untouched = true end
    end
    -- The TIGHTEN block as tests/audit/sheet.lua prints it.
    local tighten = facts.tighten
    local tighten_read = "unavailable"
    if tighten and tighten.verdict == "books" then tighten_read = "improved"
    elseif tighten and tighten.verdict == "books_raw" then tighten_read = "improved_with_raw"
    elseif tighten and tighten.verdict == "machines" then tighten_read = "fewer_machines"
    elseif tighten and tighten.verdict ~= "unavailable" and not (tighten.verdict == "trade" and tighten.closed == false) then
        tighten_read = "no_improvement"
    end
    -- Clean as the rubric puts it to the reader: printed as a different plan,
    -- too (clean() alone does not ask for that).
    local clean_references = {}
    for _, name in ipairs(REFERENCES) do
        local record = facts[name]
        if record and not record.same and clean(record) then clean_references[#clean_references + 1] = name end
    end
    -- Section H in one word.
    local steering, steering_read = facts.steering, "not_measured"
    if type(steering) == "table" and type(steering.toward) == "table" then
        local other, smaller = A.steered_toward(steering.toward, facts.machines)
        if not smaller then steering_read = "nothing_smaller"
        elseif not other then steering_read = "nothing_to_mark"
        else
            steering_read = ({ arrived = "arrives", most = "stops_short", part = "stops_short", unchanged = "unchanged",
                larger = "larger", broken = "no_plan" })[A.steered(other)] or tostring(other.reach)
        end
    end
    return {
        state = tostring(facts.state),
        targets = facts.targets_ok and "all_met" or (M.no_recipe(facts) and "no_recipe" or "missed"),
        untouched_target = untouched,
        tighten = tighten_read,
        avoidable_imports = #avoidable_imports(facts),
        import_total = S.shown(facts.import_units),
        clean_references = clean_references,
        machines = S.shown(facts.machines),
        steering = steering_read,
    }
end

return M
