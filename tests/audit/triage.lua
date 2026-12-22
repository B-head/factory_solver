-- The mechanical reading of an audited plan: the rules of tests/audit/RUBRIC.md
-- that need no judgment, applied to the facts record of a sheet.
--
-- It is the second, independent reader. The reviewer model judges the sheet
-- without seeing this result, and tests/audit/aggregate.lua lists where the two
-- disagree -- a disagreement is either a rule the rubric states badly or
-- something only a reader notices, and both are worth a look.
--
-- Every threshold below is quoted in RUBRIC.md; change them together.

local M = {}

-- What the tighten plan shows is a proof (nothing gets worse), so a book that
-- disappears or shrinks by this share is a defect.
M.MATERIAL_CUT = 0.2
-- Against another plan, where imports of different materials are added up in the
-- solver's units, the import total has to fall to this share to count.
M.EXCESS_CUT = 0.5
-- The same books on fewer machines is waste from this share of the machines on
-- (below it the builder's rounding up of fractional machines hides it). No plan
-- of a shipped solver has shown any, so the share only guards against noise.
M.WASTE_CUT = 0.05
-- Running the placed recipes is the point, also when importing would be far
-- smaller: the approved quality loop takes 76 times the machines of importing its
-- product, and the regression that stopped consuming a pinned ore ran on 1/180
-- of the approved plan. Only from this factor on is "make it" an open question
-- (the one undecided case on record, pyanodon seed_142, is past 10000).
M.EXTREME_SCALE = 1000
-- In the other direction a plan is out of scale when a reference plan that
-- imports only at loop-makeup positions meets the targets on this many times
-- fewer machines, and by at least this many machines.
M.OUT_OF_SCALE = 10
M.OUT_OF_SCALE_MACHINES = 10

local RANK = { OK = 0, REVIEW = 1, NG = 2 }
-- The priced reference plans of a facts record, in the order they are consulted.
local REFERENCES = { "strict", "sparing", "lax" }
M.REFERENCES = REFERENCES

---@param record table? A reference plan's books (facts.strict / facts.lax).
---@return boolean
local function usable(record)
    return record ~= nil and record.state == "finished" and record.targets_ok
end

-- Two import totals this close are the same.
local SAME = 5e-3
-- Every comparison at a threshold is inclusive and carries this much slack: a
-- plan that sits exactly on one (a reference plan importing exactly half as
-- much) must read the same way whatever the last digits of the solve are, and
-- the way the rounded numbers on the sheet read.
local EDGE = 1e-6

---@param a number
---@param b number
---@return boolean a <= b, within EDGE of the larger.
local function at_most(a, b)
    return a <= b + EDGE * math.max(math.abs(a), math.abs(b))
end

---@param a number
---@param b number
---@return boolean a >= b, within EDGE of the larger.
local function at_least(a, b)
    return a >= b - EDGE * math.max(math.abs(a), math.abs(b))
end

---Does the reference plan add no more avoidable surplus than the import it
---saves? Compared as totals, so the slack scales with the books themselves.
---@param record table A reference plan's books.
---@param facts table The audited plan's.
---@return boolean
local function no_dearer(record, facts)
    return at_most(record.surplus_units + record.import_units, facts.surplus_units + facts.import_units)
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

---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@return { verdict: "OK"|"REVIEW"|"NG", findings: { type: string, verdict: string, detail: string }[] }
function M.triage(facts)
    local findings = {}
    local function add(verdict, kind, detail, ...)
        findings[#findings + 1] = { type = kind, verdict = verdict, detail = string.format(detail, ...) }
    end
    local strict, lax, tighten = facts.strict, facts.lax, facts.tighten
    local machines = math.max(facts.machines, 1)

    if facts.state ~= "finished" and facts.state ~= "given" then
        add("NG", "not_converged", "solver state %s", tostring(facts.state))
    end

    -- Targets. Imports are compared in the solver's units, and only against a
    -- reference plan that imports at loop-makeup positions alone: a plan that
    -- buys a makeable material proves nothing about what the recipes can do.
    if not facts.targets_ok then
        -- Leaving out a target the recipes can make is the same defeat as
        -- importing a makeable material. Only a target on a loop-makeup position
        -- can be weighed against the makeup that making it would take.
        local makeup_only = true
        for _, missed in ipairs(facts.missed_targets) do
            if missed.class ~= "makeup" then makeup_only = false end
        end
        local cheaper, dearer, why
        -- Only a tightened plan in which nothing grew is a proof ("books" /
        -- "books_raw"); one that meets the target by opening a new import is a
        -- trade, and the sheet reports it as no improvement.
        if tighten and tighten.targets_better and (tighten.verdict == "books" or tighten.verdict == "books_raw") then
            cheaper, why = "tighten", "inside the audited plan's own imports and surpluses"
        end
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) then
                if not makeup_only then
                    if not cheaper then cheaper, why = name, "and the missed target is not a loop-makeup position" end
                -- Bringing the missing amount in directly is the yardstick: the
                -- definition's own example runs a losing loop on 0.75 of makeup
                -- rather than import 1.0 of its product and build nothing.
                elseif record.import_units <= (facts.import_units + facts.target_gap) * (1 + SAME) then
                    if not cheaper then cheaper, why = name, "without importing more than the missing amount" end
                else
                    dearer = dearer or name
                end
            end
        end
        if cheaper then
            add("NG", "target_missed", "a target is not met although the %s plan meets every target, %s", cheaper, why)
        elseif dearer then
            add("REVIEW", "target_vs_makeup", "a target is not met; the %s plan meets it, but only by importing more (%.4g units/s) than the missing amount (%.4g units/s)",
                dearer, facts[dearer].import_units, facts.import_units + facts.target_gap)
        else
            add("REVIEW", "target_not_met", "a target is not met and no reference plan meets it without importing a makeable material")
        end
    end
    -- The target material itself brought in, at a loop-makeup position (anywhere
    -- else it is an avoidable import like any other, below). That is how a losing
    -- loop is meant to run, so it is a finding only when another plan covers the
    -- target on much less -- and a defect only when that plan is ahead even with
    -- every unit of surplus it adds counted against it.
    local paper = false
    if facts.target_imported_makeup > 0 then
        local better, swap
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and at_most(record.target_imported, (1 - M.EXCESS_CUT) * facts.target_imported_makeup) then
                if at_most(record.import_units, (1 - M.EXCESS_CUT) * facts.import_units) and at_most(record.machines, M.EXTREME_SCALE * machines)
                    and no_dearer(record, facts) then
                    better = better or name
                else
                    swap = swap or name
                end
            end
        end
        if better then
            paper = true
            add("NG", "paper_target", "%.4g/s of a target material is imported; the %s plan covers the target with %.4g units/s of imports instead of %.4g",
                facts.target_imported_makeup, better, facts[better].import_units, facts.import_units)
        elseif swap then
            paper = true
            add("REVIEW", "paper_target_trade", "%.4g/s of a target material is imported; the %s plan makes it instead, on %.4g units/s of imports (audited %.4g), %.4g units/s of avoidable surplus (audited %.4g) and %.4g machines (audited %.4g)",
                facts.target_imported_makeup, swap, facts[swap].import_units, facts.import_units, facts[swap].surplus_units, facts.surplus_units,
                facts[swap].machines, facts.machines)
        end
    end
    -- What the tighten plan proves.
    local improved = false
    if tighten then
        local material = tighten.targets_better
        for _, entry in ipairs(tighten.lowered) do
            if at_most(entry.to, (1 - M.MATERIAL_CUT) * entry.from) then material = true end
        end
        if (tighten.verdict == "books" or tighten.verdict == "books_raw") and material then
            improved = true
            if not at_most(tighten.machines, M.EXTREME_SCALE * machines) then
                add("REVIEW", "improvable_at_scale", "a book can be improved, on %.4g machines instead of %.4g", tighten.machines, facts.machines)
            elseif tighten.verdict == "books" then
                add("NG", "improvable", "a book can be improved with nothing made worse (%d lowered)", #tighten.lowered)
            else
                -- Raw inputs are free in the definition ("raw and machines may
                -- still be spent"), so this is as much a better plan as the
                -- case above; it keeps its own name because it is the one
                -- improvement a formulation that prices raw inputs gives up.
                add("NG", "improvable_with_raw", "a book can be improved by drawing more raw input and nothing else (%d lowered)", #tighten.lowered)
            end
        elseif tighten.verdict == "machines" and at_most(tighten.machines, (1 - M.WASTE_CUT) * facts.machines) then
            add("NG", "wasted_machines", "the same books run on %.4g machines instead of %.4g", tighten.machines, facts.machines)
        end
    end

    -- Imports no plan is forced to make. A reference plan that meets the targets
    -- without one is the proof that the placed recipes can do without.
    local outsourced = avoidable_imports(facts)
    if #outsourced > 0 then
        local witness
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and (not witness or record.machines < facts[witness].machines) then witness = name end
        end
        if witness and at_most(facts[witness].machines, M.EXTREME_SCALE * machines) then
            add("NG", "outsourced", "%d makeable material(s) imported (largest %s); the %s plan does without on %.4g machines (audited %.4g)",
                #outsourced, outsourced[1].material, witness, facts[witness].machines, facts.machines)
        elseif witness then
            add("REVIEW", "import_vs_scale", "%d makeable material(s) imported (largest %s); doing without takes %.4g machines (the %s plan; audited %.4g)",
                #outsourced, outsourced[1].material, facts[witness].machines, witness, facts.machines)
        else
            add("REVIEW", "import_trade", "%d makeable material(s) imported (largest %s); no reference plan meets the targets without importing one",
                #outsourced, outsourced[1].material)
        end
    end

    -- Far more loop makeup than the targets need. The definition ranks every
    -- import above a surplus the recipes could have used up, and buying makeup
    -- to use a surplus up is the pattern its case votes rejected. A defect when
    -- the leaner plan is ahead even with every unit of surplus it adds counted
    -- against it (the votes cover that much); a question when it adds more.
    -- Not reported when the tighten plan already showed the excess.
    local excess = false
    if not paper and not improved and facts.targets_ok and #outsourced == 0 and facts.import_units > 0 then
        local leaner, trade
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and at_most(record.import_units, (1 - M.EXCESS_CUT) * facts.import_units) and at_most(record.machines, M.EXTREME_SCALE * machines) then
                if no_dearer(record, facts) then
                    leaner = leaner or name
                else
                    trade = trade or name
                end
            end
        end
        local name = leaner or trade
        if name then
            excess = true
            local record = facts[name]
            add(leaner and "NG" or "REVIEW", leaner and "makeup_excess" or "makeup_vs_surplus",
                "the %s plan meets the targets on %.4g units/s of loop-makeup imports instead of %.4g (avoidable surplus %.4g instead of %.4g units/s, machines %.4g instead of %.4g)",
                name, record.import_units, facts.import_units, record.surplus_units, facts.surplus_units, record.machines, facts.machines)
        end
    end

    -- The mirror on the surplus side: an avoidable surplus that a reference plan
    -- does without, importing no more. The definition asks for that ("could
    -- consume it, trashed it"; raw inputs and machines may be spent, and an
    -- unavoidable surplus costs nothing), but the reference gets there by letting
    -- more out at unavoidable-surplus positions, on more machines, and no case on
    -- record says how far the author follows it: a question, never a defect.
    -- Only when nothing above fired, like the makeup rule.
    if not paper and not improved and not excess and facts.targets_ok and #outsourced == 0 and facts.surplus_units > 0 then
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and not record.same
                and at_most(record.surplus_units, (1 - M.EXCESS_CUT) * facts.surplus_units)
                and at_most(record.import_units, facts.import_units)
                and at_most(record.machines, M.EXTREME_SCALE * machines) then
                add("REVIEW", "surplus_trade",
                    "the %s plan meets the targets with %.4g units/s of avoidable surplus instead of %.4g and no more imports (%.4g, audited %.4g units/s), on %.4g machines instead of %.4g",
                    name, record.surplus_units, facts.surplus_units, record.import_units, facts.import_units, record.machines, facts.machines)
                break
            end
        end
    end

    -- Scale against the reference plans. A plan that imports a makeable
    -- material is no yardstick for one that runs its loop (a quality loop
    -- legitimately takes a hundred times the machines of importing its
    -- product), so that comparison only counts when it is extreme.
    for _, name in ipairs(REFERENCES) do
        local record = facts[name]
        if usable(record) and not record.same and at_least(facts.machines, record.machines + M.OUT_OF_SCALE_MACHINES) then
            local clean = #avoidable_imports(record) == 0
            if clean and at_least(facts.machines, M.OUT_OF_SCALE * record.machines) then
                add("REVIEW", "out_of_scale", "the %s plan meets the targets on %.4g machines instead of %.4g, importing only at loop-makeup positions",
                    name, record.machines, facts.machines)
                break
            elseif not clean and at_least(facts.machines, M.EXTREME_SCALE * record.machines) then
                add("REVIEW", "scale_vs_import", "the %s plan meets the targets on %.4g machines instead of %.4g by importing a makeable material",
                    name, record.machines, facts.machines)
                break
            end
        end
    end

    local verdict = "OK"
    for _, finding in ipairs(findings) do
        if RANK[finding.verdict] > RANK[verdict] then verdict = finding.verdict end
    end
    return { verdict = verdict, findings = findings }
end

return M
