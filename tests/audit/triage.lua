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
-- Scale. One plan is OUT OF SCALE next to another when it runs at least this
-- many times the machines AND at least this many machines more (the second half
-- keeps two plans of a fraction of a machine from counting). A plan nobody would
-- build proves no defect in a plan somebody would, and is itself a question:
-- whoever wants a factory to build and whoever wants to know what the recipes
-- can do read it differently, so both sides of such a pair are REVIEW.
M.OUT_OF_SCALE = 10
-- The same test with a far larger factor, used wherever the smaller plan imports
-- a material the recipes can make. Making it is the point of the placed recipes:
-- the approved quality loop runs 76 times the machines of importing its product.
-- The example put to the maintainer with this question, which the ruling calls
-- exactly the "possible in theory, not realistic" exception (pyanodon seed_131,
-- 16766 machines against 26.3), is at 637 times; the factor sits between the two.
M.EXTREME_SCALE = 300
-- Buying less loop makeup is worth letting surplus out (a surplus is tolerated,
-- makeup has to be made in another factory), but not at any price: a plan that
-- saves makeup by letting out more than this many units of avoidable surplus per
-- unit saved is a question of balance, not the proof of a defect.
M.SURPLUS_BALANCE = 10

local RANK = { OK = 0, REVIEW = 1, NG = 2 }
-- The priced reference plans of a facts record, in the order they are consulted.
local REFERENCES = { "strict", "sparing", "lax" }
M.REFERENCES = REFERENCES

---@param record table? A reference plan's books (facts.strict / facts.lax).
---@return boolean
local function usable(record)
    return record ~= nil and record.state == "finished" and record.targets_ok
end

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

---Is one machine count out of scale next to another: at least `factor` times as
---many machines, and at least `factor` machines more?
---@param big number
---@param small number
---@param factor number M.OUT_OF_SCALE or M.EXTREME_SCALE.
---@return boolean
local function larger(big, small, factor)
    return at_least(big, factor * small) and at_least(big, small + factor)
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
    local tighten = facts.tighten

    if facts.state ~= "finished" and facts.state ~= "given" then
        add("NG", "not_converged", "solver state %s", tostring(facts.state))
    end

    -- Targets. A plan that does nothing about a target material -- no running
    -- recipe makes it, none uses it -- is of no use to the player who asked for
    -- it, whatever it would have taken: always a defect (the solver may well have
    -- "met" the target on its own books by bringing the material in and handing
    -- it straight out; a ledger built from machine counts shows that as nothing
    -- built). Any other missed target is a defect once a plan that meets it is on
    -- the sheet: the tightened plan, or a reference plan that imports at
    -- loop-makeup positions alone (one that buys a makeable material proves
    -- nothing about what the recipes can do).
    if not facts.targets_ok then
        local untouched
        for _, missed in ipairs(facts.missed_targets) do
            if missed.untouched then untouched = untouched or missed.target end
        end
        local shown, why
        -- Only a tightened plan in which nothing grew is a proof ("books" /
        -- "books_raw"); one that meets the target by opening a new import is a
        -- trade, and the sheet reports it as no improvement.
        if tighten and tighten.targets_better and (tighten.verdict == "books" or tighten.verdict == "books_raw") then
            shown, why = "tighten", "inside the audited plan's own imports and surpluses"
        end
        for _, name in ipairs(REFERENCES) do
            if not shown and clean(facts[name]) then shown, why = name, "importing at loop-makeup positions only" end
        end
        if untouched then
            add("NG", "target_missed", "no running recipe makes or uses the target material %s%s", untouched,
                shown and string.format(" (the %s plan meets every target, %s)", shown, why) or "")
        elseif shown then
            add("NG", "target_missed", "a target is not met although the %s plan meets every target, %s", shown, why)
        else
            add("REVIEW", "target_not_met", "a target is not met and no reference plan meets it without importing a makeable material")
        end
    end

    -- What the tighten plan proves. How many machines the proof may take depends
    -- on what it is about. Meeting a target, doing without an import of a
    -- makeable material and using a target material up with the placed recipes
    -- (the pinned ore of the approved baseline, which a regression let out
    -- instead) are the factory that was asked for, and worth far more machines
    -- than lowering loop makeup or a by-product's surplus.
    local improved = false
    if tighten then
        local material, makes = tighten.targets_better, tighten.targets_better
        for _, entry in ipairs(tighten.lowered) do
            if at_most(entry.to, (1 - M.MATERIAL_CUT) * entry.from) then
                material = true
                if entry.status == "import" and entry.class ~= "makeup" then makes = true end
                if entry.status == "export" and entry.target then makes = true end
            end
        end
        if (tighten.verdict == "books" or tighten.verdict == "books_raw") and material then
            if larger(tighten.machines, facts.machines, makes and M.EXTREME_SCALE or M.OUT_OF_SCALE) then
                add("REVIEW", "improvable_at_scale", "a book can be improved, on %.4g machines instead of %.4g", tighten.machines, facts.machines)
            elseif tighten.verdict == "books" then
                improved = true
                add("NG", "improvable", "a book can be improved with nothing made worse (%d lowered)", #tighten.lowered)
            else
                -- A raw input is what the player declared as coming from outside,
                -- so drawing more of it is free: this is as much a better plan as
                -- the case above. It keeps its own name because it is the one
                -- improvement a formulation that prices raw inputs gives up.
                improved = true
                add("NG", "improvable_with_raw", "a book can be improved by drawing more raw input and nothing else (%d lowered)", #tighten.lowered)
            end
        elseif tighten.verdict == "machines" and at_most(tighten.machines, (1 - M.WASTE_CUT) * facts.machines) then
            add("NG", "wasted_machines", "the same books run on %.4g machines instead of %.4g", tighten.machines, facts.machines)
        end
    end

    -- Imports no plan is forced to make. A reference plan that meets the targets
    -- without one is the proof that the placed recipes can do without -- unless
    -- it is far out of scale, where importing is what a player who wants a
    -- factory to build would do.
    local outsourced = avoidable_imports(facts)
    if #outsourced > 0 then
        local witness
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and (not witness or record.machines < facts[witness].machines) then witness = name end
        end
        if witness and not larger(facts[witness].machines, facts.machines, M.EXTREME_SCALE) then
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

    -- More loop makeup than the targets need. Makeup has to be made somewhere
    -- else, a surplus is tolerated: a plan that buys twice the makeup of a
    -- reference plan is a defect, also when the reference lets more surplus out.
    -- Two exceptions, both questions of balance rather than defects: the leaner
    -- plan is out of scale, or it pays more than SURPLUS_BALANCE units of
    -- surplus per unit of makeup it saves. The target material itself, brought
    -- in at a loop-makeup position and used by the recipes, is makeup like any
    -- other. Not reported when the tighten plan already showed the excess.
    local excess = false
    if not improved and facts.targets_ok and #outsourced == 0 and facts.import_units > 0 then
        local leaner, dear, huge
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and at_most(record.import_units, (1 - M.EXCESS_CUT) * facts.import_units) then
                local saved = facts.import_units - record.import_units
                local added = record.surplus_units - facts.surplus_units
                if larger(record.machines, facts.machines, M.OUT_OF_SCALE) then
                    huge = huge or name
                elseif not at_most(added, M.SURPLUS_BALANCE * saved) then
                    dear = dear or name
                else
                    leaner = leaner or name
                end
            end
        end
        local name = leaner or dear or huge
        if name then
            excess = true
            local record = facts[name]
            add(leaner and "NG" or "REVIEW", leaner and "makeup_excess" or (dear and "makeup_vs_surplus" or "makeup_vs_scale"),
                "the %s plan meets the targets on %.4g units/s of loop-makeup imports instead of %.4g (avoidable surplus %.4g instead of %.4g units/s, machines %.4g instead of %.4g)",
                name, record.import_units, facts.import_units, record.surplus_units, facts.surplus_units, record.machines, facts.machines)
        end
    end

    -- The mirror on the surplus side: an avoidable surplus that a reference plan
    -- does without, importing no more. The reference gets there by letting more
    -- out at unavoidable-surplus positions, on more machines; the cases measured
    -- so far do not show whether that is the better plan: a question, never a
    -- defect. Only when nothing above fired, like the makeup rule.
    if not improved and not excess and facts.targets_ok and #outsourced == 0 and facts.surplus_units > 0 then
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            if clean(record) and not record.same
                and at_most(record.surplus_units, (1 - M.EXCESS_CUT) * facts.surplus_units)
                and at_most(record.import_units, facts.import_units)
                and not larger(record.machines, facts.machines, M.EXTREME_SCALE) then
                add("REVIEW", "surplus_trade",
                    "the %s plan meets the targets with %.4g units/s of avoidable surplus instead of %.4g and no more imports (%.4g, audited %.4g units/s), on %.4g machines instead of %.4g",
                    name, record.surplus_units, facts.surplus_units, record.import_units, facts.import_units, record.machines, facts.machines)
                break
            end
        end
    end

    -- Scale of the audited plan itself against the reference plans. A plan that
    -- imports a makeable material is no yardstick for one that runs its loop (a
    -- quality loop legitimately takes a hundred times the machines of importing
    -- its product), so that comparison only counts when it is extreme.
    for _, name in ipairs(REFERENCES) do
        local record = facts[name]
        if usable(record) and not record.same then
            local is_clean = #avoidable_imports(record) == 0
            if is_clean and larger(facts.machines, record.machines, M.OUT_OF_SCALE) then
                add("REVIEW", "out_of_scale", "the %s plan meets the targets on %.4g machines instead of %.4g, importing only at loop-makeup positions",
                    name, record.machines, facts.machines)
                break
            elseif not is_clean and larger(facts.machines, record.machines, M.EXTREME_SCALE) then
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
