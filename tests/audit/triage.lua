-- The mechanical reading of an audited plan: the rules of tests/audit/RUBRIC.md
-- that need no judgment, applied to the facts record of a sheet.
--
-- It is the second, independent reader. The reviewer model judges the sheet
-- without seeing this result, and tests/audit/aggregate.lua lists where the two
-- disagree -- a disagreement is either a rule the rubric states badly or
-- something only a reader notices, and both are worth a look.
--
-- Every threshold below is quoted in RUBRIC.md; change them together.
--
-- The reviewer has the printed sheet, so every comparison here is made on the
-- number as the sheet shows it (tests/audit/shown.lua): a book cut by 19.98%
-- prints as "-20.0%" and is a cut of 20% to both readers.

local A = require "tests/audit/audit_lib"
local S = require "tests/audit/shown"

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
-- Work that turns one surplus into another (the trim plan shows it) is beyond
-- question while it takes more off the avoidable surplus than the raw input it
-- draws: up to this many units of raw input per unit of avoidable surplus it
-- removes.
M.RAW_BALANCE = 1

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

---@param a number
---@param b number
---@return boolean a >= b, within EDGE of the larger.
local function at_least(a, b)
    return a >= b - EDGE * math.max(math.abs(a), math.abs(b))
end

---Is one machine count out of scale next to another: at least `factor` times as
---many machines, and at least `factor` machines more? Read as the sheet shows
---the pair ("xK the machines and D more"; only "D more" where the smaller plan
---runs nothing, and then D alone decides).
---@param big number
---@param small number
---@param factor number M.OUT_OF_SCALE or M.EXTREME_SCALE.
---@return boolean
local function larger(big, small, factor)
    if not (big > small) then return false end
    if not at_least(S.shown(big - small), factor) then return false end
    if small <= 0 then return true end
    local times = S.factor(big, small)
    return times ~= nil and at_least(times, factor)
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

---Is a reference plan's total at most `share` of the audited plan's, as the
---sheet shows it ("xK the audited total"; no factor is printed for a total of
---zero)?
---@param part number The reference plan's total.
---@param whole number The audited plan's, above zero.
---@param share number
---@return boolean
local function within(part, whole, share)
    if part <= 0 then return true end
    local times = S.factor(part, whole)
    return times ~= nil and at_most(times, share)
end

---Is one plan's total below another's, as the sheet shows it ("xK of that"
---with K under 1.00; a total of zero is below any other, and no factor is
---printed against a total of zero)?
---@param part number
---@param whole number
---@return boolean
local function below(part, whole)
    if part <= 0 then return true end
    local times = S.factor(part, whole)
    return times ~= nil and times < 1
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

---`weighed` names what the trim, lean or keep plan showed that a rule looked
---at and let pass (`rework_cheap`, `rework_product`: an excuse of R8 settled
---it; `trim_scale`: the audited plan is out of scale next to its trim plan,
---but not far out of scale; `scale_floor`: the first excuse of R7 passed a
---reference plan the audited plan is out of scale next to; `surplus_kept`,
---`surplus_less`: the second excuse of R7 passed a scale finding, or took a
---`rework_trade` off, because the audited plan lets out less than the smaller
---plans on its imports -- nothing they do not let out too, or something else
---but less in all; `surplus_moved`: R6 passed a reference plan that does without
---an avoidable surplus of the audited plan, because it runs more machines and
---lets out as much in all or more). No finding comes of it;
---tests/audit/make_sample.lua reads it, because an `OK` that rests on such a
---pass is where a wrong `OK` would sit.
---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@return { verdict: "OK"|"REVIEW"|"NG", findings: { type: string, verdict: string, detail: string }[], weighed: string[] }
function M.triage(facts)
    local findings = {}
    ---@type string[]
    local weighed = {}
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
    --
    -- A surplus at an unavoidable-surplus position is not a book in this sense
    -- (the problem definition puts no penalty on it: something has to leave
    -- there, and how much is a matter of the route). Letting less of it out
    -- takes more machines wherever a shipped solver has not done it already, so
    -- such a line proves nothing -- unless the material is a target material.
    local improved = false
    if tighten then
        local material, makes = tighten.targets_better, tighten.targets_better
        for _, entry in ipairs(tighten.lowered) do
            local free = entry.status == "export" and entry.class == "unavoidable" and not entry.target
            if not free and cut_by(entry.from, entry.to, M.MATERIAL_CUT) then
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
        elseif tighten.verdict == "machines" and cut_by(facts.machines, tighten.machines, M.WASTE_CUT) then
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
            if clean(record) and within(record.import_units, facts.import_units, 1 - M.EXCESS_CUT) then
                local saved = facts.import_units - record.import_units
                local added = A.total_difference(record.surplus_units, facts.surplus_units)
                if larger(record.machines, facts.machines, M.OUT_OF_SCALE) then
                    huge = huge or name
                -- The sheet prints the ratio where the reference adds surplus.
                elseif added > 0 and S.signed(added) ~= "0" and not at_most(S.shown(added / saved), M.SURPLUS_BALANCE) then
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
    -- does without, importing no more. Where the reference is the smaller plan,
    -- or lets out less in all, the cases measured so far do not show which of
    -- the two is the better plan: a question, never a defect. Where it runs
    -- more machines and lets out as much in all or more, it has only worked the
    -- surplus over into one at an unavoidable-surplus position, and the audited
    -- plan is the one to show (the maintainer's decision of 2026-12-27,
    -- tests/audit/README.md): no finding, `surplus_moved` in `weighed`. Only
    -- when nothing above fired, like the makeup rule.
    if not improved and not excess and facts.targets_ok and #outsourced == 0 and facts.surplus_units > 0 then
        local moved_only = false
        for _, name in ipairs(REFERENCES) do
            local record = facts[name]
            -- "No more imports" as the sheet prints the difference: zero within
            -- the noise of two solves, and never a real amount (a reference that
            -- buys makeup to use the surplus up is the trade the rubric forbids).
            local more = clean(record) and A.total_difference(record.import_units, facts.import_units)
            if more and not record.same
                and within(record.surplus_units, facts.surplus_units, 1 - M.EXCESS_CUT)
                and (more <= 0 or S.signed(more) == "0")
                and not larger(record.machines, facts.machines, M.EXTREME_SCALE) then
                -- As the sheet prints the two: "this plan is larger" on the
                -- machines line (counts that print alike are "the same size"),
                -- and no factor under 1.00 on the every-surplus line.
                local moved = record.machines > facts.machines and S.num(record.machines) ~= S.num(facts.machines)
                    and not below(record.export_units, facts.export_units)
                if not moved then
                    moved_only = false
                    add("REVIEW", "surplus_trade",
                        "the %s plan meets the targets with %.4g units/s of avoidable surplus instead of %.4g and no more imports (%.4g, audited %.4g units/s), on %.4g machines instead of %.4g",
                        name, record.surplus_units, facts.surplus_units, record.import_units, facts.import_units, record.machines, facts.machines)
                    break
                end
                moved_only = true
            end
        end
        if moved_only then weighed[#weighed + 1] = "surplus_moved" end
    end

    -- What not letting a surplus out costs. The maintainer's ruling of
    -- 2026-12-27 (tests/audit/README.md): the mod lets a player mark the
    -- materials that may be left over, so the plan to show first is the one
    -- that leaves less over, also on ten times the machines and more; the
    -- smaller plan is then one marker away. Two things make an audited plan
    -- that plan, and both are solves, not readings of a price. Two more
    -- rulings of the same day set the reach: a plan that lets something else
    -- out passes when that is less in all, by whatever margin, and a plan
    -- that uses the product of a target up is as good as one that hands it
    -- on, at any stage.
    --
    -- (1) It sits at the floor of its own books: the keep plan, the fewest
    -- machines that meet the targets without bringing more in or letting more
    -- out of any material, is not out of scale below it. So every plan that
    -- is far smaller brings more in or lets more out.
    --
    -- (2) It lets out less than the smaller plans on its imports, the trim
    -- plan and the lean plan, each where it is smaller: either that plan
    -- does without none of the audited plan's surpluses (the audited plan
    -- only keeps in what the other lets out), or the audited plan lets out
    -- less than the other does, counted over every position and as the
    -- sheet prints the two totals (it lets out something else, but less in
    -- all). A plan that turns one surplus into as much of another, or into
    -- more, is not what the rulings were given on, and stays a question.
    --
    -- A smaller plan that lets a target material out where the audited plan
    -- uses it up is not weighed at all: it is small because it hands the
    -- product on, and by the third ruling the audited plan need not. That
    -- takes the lean plan out of (2) where it does so (the trim plan never
    -- does: it holds every target material), and a reference plan that does
    -- so out of the check below.
    local keep = facts.keep
    local at_own_floor = keep ~= nil and facts.targets_ok
        and (keep.verdict == "same" or (keep.verdict == "fewer" and not larger(facts.machines, keep.machines, M.OUT_OF_SCALE)))
    local lets_out_less, swapped = false, false
    if at_own_floor and facts.lean and (facts.lean.verdict == "same" or facts.lean.verdict == "fewer") then
        lets_out_less = true
        local hands_on = facts.lean.verdict == "fewer" and facts.lean.target_opened > 0
        for _, name in ipairs({ "trim", "lean" }) do
            local record = facts[name]
            if record and record.verdict == "fewer" and #record.removed > 0 and not (name == "lean" and hands_on) then
                swapped = true
                if not below(facts.export_units, record.export_units) then lets_out_less = false end
            end
        end
    end
    ---Does a reference plan let a target material out that the audited plan
    ---does not let out, or more of one (as the two lists print)?
    ---@param record table A reference plan's books.
    ---@return boolean
    local function ships_target(record)
        for _, export in ipairs(record.exports) do
            if export.target then
                local audited = 0
                for _, own in ipairs(facts.exports) do
                    if own.material == export.material then audited = own.amount end
                end
                if S.shown(export.amount) > S.shown(audited) then return true end
            end
        end
        return false
    end
    ---Does the second excuse cover a reference plan? A reference that brings
    ---more in than the audited plan (it imports a makeable material, or its
    ---import total prints a difference above 0) is small for a reason of its
    ---own, and what the audited plan leaves over was weighed against the
    ---smaller plans on its own imports. A reference that brings no more in is
    ---one of those plans, and it is not the smallest of them but one that
    ---lets little out; so the audited plan has to leave less over than it as
    ---well, and against it only the plain form counts: the reference does
    ---without none of the audited plan's surpluses (each is in its list of
    ---exported intermediates, in at least the amount the audited plan lets
    ---out, as the two lists print). A reference that hands the product of a
    ---target on where the audited plan uses it up is not asked: that is why
    ---it is small.
    ---@param record table A reference plan's books.
    ---@param is_clean boolean It imports at loop-makeup positions only.
    ---@return boolean
    local function covered(record, is_clean)
        if not is_clean or ships_target(record) then return true end
        local more = A.total_difference(record.import_units, facts.import_units)
        if more > 0 and S.signed(more) ~= "0" then return true end
        for _, own in ipairs(facts.exports) do
            local other = 0
            for _, export in ipairs(record.exports) do
                if export.material == own.material then other = export.amount end
            end
            if S.shown(other) < S.shown(own.amount) then return false end
        end
        return true
    end
    local less_weighed = false
    local function passed_as_less()
        if not less_weighed then weighed[#weighed + 1] = swapped and "surplus_less" or "surplus_kept" end
        less_weighed = true
    end

    -- Work the targets do not need. The trim plan is the audited plan with
    -- machines switched off; when it draws less raw input and does without a
    -- surplus of the audited plan, those machines drew raw input to turn
    -- something that leaves the factory anyway into something else that leaves
    -- it: one surplus replaced by another, which the maintainer's ruling on
    -- such replacements leaves open (a question, never a defect -- which
    -- leftover a player would rather have is not on the sheet, even where the
    -- written problem definition prefers the smaller plan). Two things settle
    -- it in favour of the work, and then there is nothing to ask: it takes
    -- more off the avoidable surplus than the raw input it draws; or it lowers
    -- the avoidable surplus and what it makes is a product (a pure output the
    -- trim plan gives up) rather than another leftover. Work that draws no raw
    -- input (recycling a surplus away, as the approved scrap factories do) is
    -- never read here.
    local trim = facts.trim
    if trim and trim.verdict == "fewer" and facts.targets_ok and not improved
        and cut_by(facts.machines, trim.machines, M.WASTE_CUT) and trim.raw_units > 0 then
        local cut = false
        for _, entry in ipairs(trim.removed) do
            if cut_by(entry.from, entry.to, M.MATERIAL_CUT) then cut = true end
        end
        -- The two ratios of the sheet's avoidable-surplus line.
        local lowers = trim.surplus_added > 0
        local cheap = lowers and at_most(S.shown(trim.raw_units / trim.surplus_added), M.RAW_BALANCE)
        local product = lowers and trim.removed_units > 0
            and at_least(S.shown(trim.output_units / trim.removed_units), M.MATERIAL_CUT)
        if cut and not cheap and not product and lets_out_less then
            -- The work leaves less over than the smaller plans do: what the
            -- ruling of 2026-12-27 prefers, on whatever machines.
            passed_as_less()
        elseif cut and not cheap and not product then
            if lowers then
                add("REVIEW", "rework_trade",
                    "the audited plan takes %.4g units/s off the avoidable surplus by drawing %.4g units/s of raw input, on %.4g machines instead of %.4g, and what it makes of it leaves as another surplus",
                    trim.surplus_added, trim.raw_units, facts.machines, trim.machines)
            else
                add("REVIEW", "rework_trade",
                    "the trim plan meets the targets on %.4g machines instead of %.4g and %.4g units/s less raw input, with no more avoidable surplus (%.4g, audited %.4g units/s); the audited plan only turns one surplus into another",
                    trim.machines, facts.machines, trim.raw_units, trim.surplus_units, facts.surplus_units)
            end
        elseif cut then
            weighed[#weighed + 1] = cheap and "rework_cheap" or "rework_product"
        end
    end

    -- Scale of the audited plan itself against the reference plans. A plan that
    -- imports a makeable material is no yardstick for one that runs its loop (a
    -- quality loop legitimately takes a hundred times the machines of importing
    -- its product), so that comparison only counts when it is extreme.
    --
    -- The lean plan is the floor: the fewest machines that meet the targets on
    -- the audited plan's imports. Where the audited plan is not out of scale
    -- next to that floor, and the floor is itself as far above the reference
    -- as the rule asks of the audited plan, the machines are what not
    -- importing costs: every plan on these imports is that large, and the
    -- reference gets small only by bringing more in. The maintainer's ruling
    -- of 2026-12-26 passes such a plan (tests/audit/README.md).
    local lean, floor = facts.lean, nil
    if lean and facts.targets_ok then
        if lean.verdict == "same" then floor = facts.machines
        elseif lean.verdict == "fewer" then floor = lean.machines end
    end
    local scaled, excused, kept = false, false, false
    for _, name in ipairs(REFERENCES) do
        local record = facts[name]
        if usable(record) and not record.same then
            local is_clean = #avoidable_imports(record) == 0
            local factor = is_clean and M.OUT_OF_SCALE or M.EXTREME_SCALE
            if larger(facts.machines, record.machines, factor) then
                if floor and not larger(facts.machines, floor, M.OUT_OF_SCALE) and larger(floor, record.machines, factor) then
                    excused = true
                elseif lets_out_less and covered(record, is_clean) then
                    -- The reference is outside the audited plan's books (it
                    -- is below the keep plan): it brings more in, or it lets
                    -- more out as the smaller plans on the audited plan's
                    -- own imports do.
                    kept = true
                elseif is_clean then
                    add("REVIEW", "out_of_scale", "the %s plan meets the targets on %.4g machines instead of %.4g, importing only at loop-makeup positions",
                        name, record.machines, facts.machines)
                    scaled = true
                    break
                else
                    add("REVIEW", "scale_vs_import", "the %s plan meets the targets on %.4g machines instead of %.4g by importing a makeable material",
                        name, record.machines, facts.machines)
                    scaled = true
                    break
                end
            end
        end
    end
    if excused and not scaled then weighed[#weighed + 1] = "scale_floor" end
    if kept and not scaled then passed_as_less() end
    -- The trim plan is the smallest factory that meets the targets with the
    -- audited plan's recipes: it lets out, unworked, what the other machines
    -- use up or work on. Using a by-product up is what placed recipes are for
    -- (the approved baselines run up to 36 times the machines of their trim
    -- plans), so, as with a plan that gets small by importing, only the far
    -- larger factor makes a question of it.
    if not scaled and trim and trim.verdict == "fewer" and facts.targets_ok then
        if larger(facts.machines, trim.machines, M.EXTREME_SCALE) and lets_out_less then
            passed_as_less()
        elseif larger(facts.machines, trim.machines, M.EXTREME_SCALE) then
            add("REVIEW", "scale_vs_surplus",
                "the trim plan meets the targets on %.4g machines instead of %.4g by letting out what the other machines work up (avoidable surplus %.4g instead of %.4g units/s)",
                trim.machines, facts.machines, trim.surplus_units, facts.surplus_units)
        elseif larger(facts.machines, trim.machines, M.OUT_OF_SCALE) then
            weighed[#weighed + 1] = "trim_scale"
        end
    end

    local verdict = "OK"
    for _, finding in ipairs(findings) do
        if RANK[finding.verdict] > RANK[verdict] then verdict = finding.verdict end
    end
    return { verdict = verdict, findings = findings, weighed = weighed }
end

-- ---------------------------------------------------------------------------
-- The three questions (the rework of 2026-12-28, tests/audit/README.md).
--
-- M.triage above asks "is this the plan a player wants" and answers from the
-- structure of the recipe set plus thresholds of scale and balance. Since the
-- player can say which materials may be bought and which may be left over,
-- which of two plans is wanted is theirs to say, with a marker. What is left
-- for an audit to check:
--
--   1. Is the plan broken?            (wrong whatever the markers)       -> NG
--   2. Does it follow the declared order, given the markers?             -> NG
--   3. Can a player steer it with markers?                               -> REVIEW
--
-- The declared order, most important first: (a) the targets are met by running
-- recipes; (b) no unmarked material is bought, raw inputs apart, beyond what
-- the targets need; (c) no unmarked material is left over, positions where
-- something has to leave apart, on whatever machines; (d) the fewest machines.
-- A marker takes one material out of (b) or (c).
--
-- The order is declared with finite rates (tests/audit/audit_lib.lua
-- RATE_PURCHASE, RATE_SURPLUS, order_worth). A plan that departs from the
-- strict order by less than these rates pay for is not a defect; it is passed
-- and named in `weighed`.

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
---meets the targets on fewer purchases), `larger_in_order` (the markers made
---the plan larger and it buys or leaves less of what is unmarked),
---`nothing_to_mark` (a smaller plan exists that differs in no book a marker
---could name).
---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@param reach table? A marker-reach record for the same problem and solver, in place of facts.steering.
---@return { verdict: "OK"|"REVIEW"|"NG", findings: { type: string, verdict: string, question: integer, detail: string }[], weighed: string[] }
function M.questions(facts, reach)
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
        local shown
        if tighten and tighten.targets_better and (tighten.verdict == "books" or tighten.verdict == "books_raw") then
            shown = "tighten"
        end
        for _, name in ipairs(REFERENCES) do
            if not shown and clean(facts[name]) then shown = name end
        end
        if untouched then
            add(1, "NG", "target_missed", "no running recipe makes or uses the target material %s", untouched)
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
            if clean(record) and not record.same and cut_by(facts.import_units, record.import_units, M.MATERIAL_CUT) then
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

    -- Question 3. Where another plan is smaller, the materials it buys and
    -- leaves over were marked and the shipped solver ran again: did the plan
    -- go there?
    local steering = reach or facts.steering
    if type(steering) ~= "table" or type(steering.toward) ~= "table" then
        weighed[#weighed + 1] = "steering_not_measured"
    else
        local other, smaller = A.steered_toward(steering.toward)
        local marked = other and other.marked
        if smaller and not other then
            weighed[#weighed + 1] = "nothing_to_mark"
        elseif other then
            local marks = #other.surplus_marks + #other.purchase_marks
            if other.reach == "broken" then
                add(3, "NG", "marker_breaks", "with the %d marker(s) that ask for the %s plan, the solver gives no plan that meets the targets (state %s)",
                    marks, other.name, tostring(marked.state))
            elseif other.reach == "unchanged" then
                add(3, "REVIEW", "marker_unmoved", "the %s plan runs %.4g machines instead of %.4g; the %d marker(s) that ask for it change nothing",
                    other.name, other.machines, facts.machines, marks)
            elseif other.reach == "part" or other.reach == "most" then
                add(3, "REVIEW", "marker_short", "the %s plan runs %.4g machines instead of %.4g; the %d marker(s) that ask for it stop at %.4g",
                    other.name, other.machines, facts.machines, marks, marked.machines)
            elseif other.reach == "larger" then
                local leaves = marked.unmarked_surplus < marked.base_unmarked_surplus * (1 - A.REACH_MOVED) - 1e-9
                local buys = marked.unmarked_import < marked.base_unmarked_import * (1 - A.REACH_MOVED) - 1e-9
                if leaves or buys then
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
---@return { state: string, targets: "all_met"|"missed", untouched_target: boolean, tighten: string, trim: string, lean: string, keep: string, avoidable_imports: integer, import_total: number, clean_references: string[], machines: number }
function M.read_of(facts)
    local untouched = false
    for _, missed in ipairs(facts.missed_targets or {}) do
        if missed.untouched then untouched = true end
    end
    -- The TIGHTEN, TRIM, LEAN and KEEP blocks as tests/audit/sheet.lua prints them.
    local tighten, trim = facts.tighten, facts.trim
    local tighten_read = "unavailable"
    if tighten and tighten.verdict == "books" then tighten_read = "improved"
    elseif tighten and tighten.verdict == "books_raw" then tighten_read = "improved_with_raw"
    elseif tighten and tighten.verdict == "machines" then tighten_read = "fewer_machines"
    elseif tighten and tighten.verdict ~= "unavailable" and not (tighten.verdict == "trade" and tighten.closed == false) then
        tighten_read = "no_improvement"
    end
    local trim_read = "unavailable"
    if trim and trim.verdict == "same" then trim_read = "nothing_to_switch_off"
    elseif trim and trim.verdict == "fewer" then trim_read = "fewer_machines" end
    local lean, lean_read = facts.lean, "unavailable"
    if lean and lean.verdict == "same" then lean_read = "no_smaller_plan"
    elseif lean and lean.verdict == "fewer" then lean_read = "smaller_plan" end
    local keep, keep_read = facts.keep, "unavailable"
    if keep and keep.verdict == "same" then keep_read = "no_smaller_plan"
    elseif keep and keep.verdict == "fewer" then keep_read = "smaller_plan" end
    -- Clean as the rubric puts it to the reader: printed as a different plan,
    -- too (clean() alone does not ask for that).
    local clean_references = {}
    for _, name in ipairs(REFERENCES) do
        local record = facts[name]
        if record and not record.same and clean(record) then clean_references[#clean_references + 1] = name end
    end
    return {
        state = tostring(facts.state),
        targets = facts.targets_ok and "all_met" or "missed",
        untouched_target = untouched,
        tighten = tighten_read,
        trim = trim_read,
        lean = lean_read,
        keep = keep_read,
        avoidable_imports = #avoidable_imports(facts),
        import_total = S.shown(facts.import_units),
        clean_references = clean_references,
        machines = S.shown(facts.machines),
    }
end

return M
