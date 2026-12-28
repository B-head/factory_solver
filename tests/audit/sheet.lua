---@diagnostic disable: undefined-global
-- Renders one audited plan as a text sheet (for the reviewer) and as a plain
-- facts record (for the mechanical triage and the aggregation). See
-- tests/audit/README.md.
--
-- The sheet states only what can be computed: the targets, the books, the
-- structure of the recipe set, and what the reference formulations do with the
-- same problem. It passes no judgment -- that is the reviewer's job, guided by
-- tests/audit/RUBRIC.md.

local A = require "tests/audit/audit_lib"
local S = require "tests/audit/shown"

local M = {}

-- List caps, so a pyanodon-size sheet stays readable.
local MAX_PARTNERS = 6
local MAX_GROUPS = 10
local MAX_GROUP_MEMBERS = 8
local MAX_BOUNDARY = 40
local MAX_TRACES = 12
local MAX_REFERENCE_ROWS = 8

-- The number formats are shared with the triage, which has to read a number
-- the way the sheet shows it (tests/audit/shown.lua).
local num, times, change, signed = S.num, S.times, S.change, S.signed
M.num = num

local function pct(part, whole)
    if whole <= 0 then return "-" end
    local p = 100 * part / whole
    if p > 99.95 then return "100%" end
    if p < 0.05 then return "<0.1%" end
    return string.format("%.1f%%", p)
end

---A total in the solver's units, for the reader.
local function units(v) return num(v) .. " units/s" end

---How a reference plan's machine count compares with the audited plan's: which
---of the two is larger, by what factor and by how many machines (the scale rules
---of the rubric ask for both).
---@param audited number
---@param other number The reference plan's machines.
---@return string
local function scale_note(audited, other)
    local head = "the audited plan: " .. num(audited)
    -- Two counts that print alike are the same size to the reader.
    if num(other) == num(audited) then return head .. "; the same size" end
    local big, small = math.max(audited, other), math.min(audited, other)
    local who = other > audited and "this plan is larger" or "the audited plan is larger"
    if small <= 0 then return string.format("%s; %s, by %s machines", head, who, num(big - small)) end
    return string.format("%s; %s, %s the machines and %s more", head, who, times(big, small), num(big - small))
end

---A reference plan's total next to the audited plan's, as a factor: the makeup
---and surplus rules of the rubric ask whether it is at most half, and two
---rounded totals do not show that (0.8197 against 1.639 is exactly half).
---@param total number
---@param audited_total number
---@return string "; xK the audited total", or nothing where either total is zero.
local function share_note(total, audited_total)
    local text = times(total, audited_total)
    return text ~= "-" and string.format("; %s the audited total", text) or ""
end

local function ref(row) return string.format("#%d %s", row.index, row.label) end

---Label lookup for material keys that appear in structure groups.
local function labels_of(ledger, keys, cap)
    local names = {}
    for i, key in ipairs(keys) do
        if i > cap then names[#names + 1] = string.format("+%d more", #keys - cap); break end
        local m = ledger.materials[key]
        names[#names + 1] = m and m.label or key
    end
    return "{" .. table.concat(names, ", ") .. "}"
end

local function groups_with(ledger, groups, key)
    local out = {}
    for _, group in ipairs(groups) do
        for _, member in ipairs(group) do
            if member == key then out[#out + 1] = group; break end
        end
    end
    local parts = {}
    for i, group in ipairs(out) do
        if i > MAX_GROUPS then parts[#parts + 1] = string.format("(+%d more groups)", #out - MAX_GROUPS); break end
        parts[#parts + 1] = labels_of(ledger, group, MAX_GROUP_MEMBERS)
    end
    return table.concat(parts, " ")
end

---Who makes (or uses) a material: the placed recipes, then what a temperature
---bridge relabels into it (or out of it). A fluid that is brought in under one
---temperature and used under another shows its users only that way.
---@param list { row: AuditRecipeRow, per: number }[]
---@param side "makers"|"users"
---@return string
local function partners(list, side)
    local entries, relabelled = {}, {}
    for _, p in ipairs(list) do
        if not p.row.bridge then
            entries[#entries + 1] = { row = p.row, rate = p.row.machines * p.per }
        elseif not p.row.idle then
            local other = (side == "makers" and A.each_in(p.row.line) or A.each_out(p.row.line))[1]
            if other then relabelled[#relabelled + 1] = { label = A.material_label(other), rate = p.row.machines * p.per } end
        end
    end
    table.sort(relabelled, function(a, b)
        if a.rate ~= b.rate then return a.rate > b.rate end
        return a.label < b.label
    end)
    table.sort(entries, function(a, b)
        if a.rate ~= b.rate then return a.rate > b.rate end
        return a.row.index < b.row.index
    end)
    local parts, hidden_idle, hidden_running = {}, 0, 0
    for i, e in ipairs(entries) do
        if i <= MAX_PARTNERS then
            parts[#parts + 1] = e.row.idle and (ref(e.row) .. " (idle)") or string.format("%s (%s/s)", ref(e.row), num(e.rate))
        elseif e.row.idle then
            hidden_idle = hidden_idle + 1
        else
            hidden_running = hidden_running + 1
        end
    end
    if hidden_running > 0 then parts[#parts + 1] = string.format("+%d more running", hidden_running) end
    if hidden_idle > 0 then parts[#parts + 1] = string.format("+%d more idle", hidden_idle) end
    for i, e in ipairs(relabelled) do
        if i > MAX_PARTNERS then parts[#parts + 1] = string.format("+%d more relabelled", #relabelled - MAX_PARTNERS); break end
        parts[#parts + 1] = string.format(side == "makers" and "relabelled from %s (%s/s)" or "relabelled as %s (%s/s)", e.label, num(e.rate))
    end
    if #parts == 0 then return "(only temperature relabelling)" end
    return table.concat(parts, "; ")
end

---The part of a production target that is covered by importing the target
---material itself; 0 for an input budget and for a trace.
---@param target AuditTarget
---@return number
local function target_import(target)
    if target.kind ~= "material" or target.role == "input" then return 0 end
    if target.imported < A.TRACE_SHARE * (target.made + target.imported) then return 0 end
    return target.imported
end

---Where a target sits in the recipe set.
---@param structure AuditStructure
---@param target AuditTarget
---@return "recipe"|"input"|"product"|"makeable"|"once_fed"|"makeup"
local function target_class(structure, target)
    if target.kind ~= "material" then return "recipe" end
    if target.role == "input" then return "input" end
    if target.role ~= "intermediate" then return "product" end
    local class = "makeable"
    for key in pairs(target.keys) do
        if structure.makeup[key] then return "makeup" end
        if structure.intermediate[key] and not structure.from_raws[key] then class = "once_fed" end
    end
    return class
end

local TARGET_STRUCTURE = {
    makeable = "MAKEABLE FROM RAW INPUTS",
    once_fed = "MAKEABLE ONCE A LOOP IS FED",
    makeup = "LOOP MAKEUP POSITION (the recipes cannot make a net amount of it without bringing in it or another member of its group)",
}

local function target_line(index, target, structure)
    local wants = ({ equal = "exactly", lower = "at least", upper = "up to (a cap the plan should fill)" })[target.limit_type] or target.limit_type
    local verdict = ({
        met = "MET", short = "NOT MET (short)", over = "EXCEEDED", unfilled = "NOT FILLED", unknown = "?",
    })[target.status]
    if target.kind == "recipe" then
        if target.role == "absent" then
            return string.format("T%d  recipe %s: %s %s machine(s) asked, but no such recipe is placed. %s",
                index, target.label, wants, num(target.required), verdict)
        end
        return string.format("T%d  recipe %s: %s %s machine(s) asked -> the plan runs %s. %s",
            index, target.label, wants, num(target.required), num(target.made), verdict)
    end
    -- The plan does nothing about the target: stated in words, because "0/s" can
    -- also be a rounded residue.
    local untouched = (target.untouched and target.status ~= "met")
        and " | NO RUNNING RECIPE MAKES OR USES THIS MATERIAL (the plan does nothing about this target)" or ""
    if target.role == "absent" then
        return string.format("T%d  material %s: %s %s/s asked, but no placed recipe makes or uses it. %s",
            index, target.label, wants, num(target.required), verdict)
    elseif target.role == "input" then
        return string.format("T%d  INPUT BUDGET for %s (a raw input: nothing placed makes it): %s %s/s asked -> the plan draws %s/s. %s%s",
            index, target.label, wants, num(target.required), num(target.imported), verdict, untouched)
    end
    local line = string.format("T%d  PRODUCTION of %s: %s %s/s asked -> placed recipes make %s/s",
        index, target.label, wants, num(target.required), num(target.made))
    if target.imported > 0 then
        line = line .. string.format(", and %s/s of this same material is brought in from outside (the solver adds both to reach the asked amount)", num(target.imported))
    end
    line = line .. ". " .. verdict
    if target.status == "short" or target.status == "unfilled" then
        line = line .. string.format(" by %s/s", num(target.required - target.made - target.imported))
    end
    line = line .. untouched
    if target.role == "intermediate" then
        local leaves = target.made + target.imported - target.used
        if leaves <= A.BALANCE_REL * math.max(target.made + target.imported, target.used) then leaves = 0 end
        line = line .. string.format(" | placed recipes also use this material: %s/s is used inside the factory, %s/s leaves it",
            num(target.used), num(leaves))
        line = line .. " | structure: " .. TARGET_STRUCTURE[target_class(structure, target)]
    end
    return line
end

---@param ledger AuditLedger
---@return table<string, true> keys of target materials
local function target_materials(ledger)
    local set = {}
    for _, target in ipairs(ledger.targets) do
        for key in pairs(target.keys or {}) do set[key] = true end
    end
    return set
end

---@param ledger AuditLedger
---@return table<string, true> keys of target recipes
local function target_recipes(ledger)
    local set = {}
    for _, target in ipairs(ledger.targets) do
        if target.key then set[target.key] = true end
    end
    return set
end

local function import_structure(structure, ledger, m)
    if structure.from_raws[m.key] then
        return "MAKEABLE FROM RAW INPUTS. Some combination of the placed recipes produces this from raw inputs alone "
            .. "(possibly leaving by-products over), so no plan is ever forced to import it."
    elseif structure.makeup[m.key] then
        return "LOOP MAKEUP POSITION. No combination of the placed recipes yields a net amount of this from raw inputs alone: "
            .. "every way of making it uses up itself or another member of its group (a loop that loses its material, or only "
            .. "passes it round). A plan that needs a net amount of a member -- to cover a loop's loss, or to take some out of "
            .. "the loop -- must bring in at least one member of each group from outside: "
            .. groups_with(ledger, structure.makeup_groups, m.key)
    end
    return "MAKEABLE ONCE A LOOP IS FED. Not makeable from raw inputs alone, but makeable as soon as the loop-makeup "
        .. "materials upstream of it are supplied, so no plan is ever forced to import this material itself."
        .. (structure.complete and "" or " (the structure search ran out of budget; this label is conservative)")
end

local function export_structure(structure, ledger, m, requested)
    -- A target on a material that placed recipes also use pins how much of it is
    -- made; it does not by itself make the material a product to ship.
    local note = requested[m.key] and "(This is a target material.) " or ""
    if structure.absorbable[m.key] then
        return note .. "CONSUMABLE. Some combination of the placed recipes uses this up without leaving another intermediate over "
            .. "(it may need more raw inputs, or imports), so no plan is ever forced to let it out. Whether THIS surplus "
            .. "can be avoided at the asked targets is what the TIGHTEN plan in section G answers, not this label."
    elseif structure.discard[m.key] then
        return note .. "UNAVOIDABLE-SURPLUS POSITION. No combination of the placed recipes uses up a net amount of this without "
            .. "leaving itself or another member of its group over (a loop that gains material or only passes it round, or a "
            .. "by-product with nowhere to go). A plan left with a net amount of a member -- a loop's gain, or what is fed into "
            .. "the loop -- must let at least one member of each group leave: "
            .. groups_with(ledger, structure.discard_groups, m.key)
    end
    return note .. "CONSUMABLE ONCE A SURPLUS LEAVES DOWNSTREAM. Cannot be used up on its own, but can be as soon as the "
        .. "unavoidable surplus further down is let out, so no plan is ever forced to let out this material itself."
        .. (structure.complete and "" or " (the structure search ran out of budget; this label is conservative)")
end

---Short structure tag of an imbalanced intermediate, for the reference plans.
local function class_tag(structure, m, status, requested)
    if status == "import" then
        return structure.from_raws[m.key] and "MAKEABLE" or (structure.makeup[m.key] and "LOOP MAKEUP" or "MAKEABLE ONCE FED")
    end
    local tag = structure.absorbable[m.key] and "CONSUMABLE" or (structure.discard[m.key] and "UNAVOIDABLE" or "CONSUMABLE ONCE LET OUT")
    return requested[m.key] and (tag .. ", TARGET MATERIAL") or tag
end

local function flows(list, row)
    local parts = {}
    for _, amount in ipairs(list) do
        parts[#parts + 1] = string.format("%s %s", A.material_label(amount), num(row.machines * (amount.amount_per_second or 0)))
    end
    if #parts == 0 then return "(nothing)" end
    return table.concat(parts, ", ")
end

local function signature(list)
    local parts = {}
    for _, amount in ipairs(list) do parts[#parts + 1] = A.material_label(amount) end
    if #parts == 0 then return "(nothing)" end
    return table.concat(parts, " + ")
end

local function amount_list(list, cap)
    if #list == 0 then return "(none)" end
    local parts = {}
    for i, m in ipairs(list) do
        if i > cap then parts[#parts + 1] = string.format("+%d smaller ones", #list - cap); break end
        parts[#parts + 1] = string.format("%s %s/s", m.label, num(math.abs(m.net)))
    end
    return table.concat(parts, "; ")
end

local function tagged_list(structure, list, status, requested)
    if #list == 0 then return "(none)" end
    local parts = {}
    for i, m in ipairs(list) do
        if i > MAX_BOUNDARY then parts[#parts + 1] = string.format("+%d smaller ones", #list - MAX_BOUNDARY); break end
        parts[#parts + 1] = string.format("%s %s/s [%s]", m.label, num(math.abs(m.net)), class_tag(structure, m, status, requested))
    end
    return table.concat(parts, "; ")
end

local function change_list(entries, cap)
    local parts = {}
    for i, entry in ipairs(entries) do
        if i > cap then parts[#parts + 1] = string.format("+%d more", #entries - cap); break end
        parts[#parts + 1] = string.format("%s %s/s -> %s/s", entry.label or entry.material.label, num(entry.from), num(entry.to))
    end
    return table.concat(parts, "; ")
end

local function target_summary(ledger)
    local bad = {}
    for i, target in ipairs(ledger.targets) do
        if target.status ~= "met" then bad[#bad + 1] = string.format("T%d %s", i, target.status) end
        if target_import(target) > 0 then
            bad[#bad + 1] = string.format("T%d supplied partly by importing the target material itself (%s/s)", i, num(target.imported))
        end
    end
    if #bad == 0 then return "all met" end
    return table.concat(bad, ", ")
end

---@param structure AuditStructure
---@param improvement AuditImprovement
---@param tightened AuditLedger
---@param plan AuditPlan
---@return string
local function tighten_block(structure, improvement, tightened, plan)
    local requested = target_materials(tightened)
    local title = "TIGHTEN (the audited plan's own imports and surpluses are the only ones allowed and none may grow; it lowers what it can, then raw inputs and machines)"
    local traces = improvement.traces_gone > 0
        and string.format(" (%d trace imbalance(s) of the audited plan are not needed either.)", improvement.traces_gone) or ""
    local out = {}
    if improvement.verdict == "unavailable" then
        out[#out + 1] = string.format("%s: not available (solver state: %s).", title, plan.state)
    elseif improvement.verdict == "books" or improvement.verdict == "books_raw" then
        out[#out + 1] = title .. (improvement.verdict == "books"
            and ": THE AUDITED PLAN CAN BE IMPROVED WITHOUT MAKING ANYTHING WORSE (no import or surplus grows, no raw input is drawn in a larger amount)."
            or ": THE AUDITED PLAN'S BOOKS CAN BE IMPROVED BY DRAWING MORE RAW INPUT (no import or surplus grows; raw inputs below).") .. traces
        if improvement.targets_better then
            out[#out + 1] = "    targets: " .. target_summary(tightened) .. " (the audited plan misses a target this one meets)"
        end
        for _, entry in ipairs(improvement.lowered) do
            out[#out + 1] = string.format("    %s of %s [%s]: %s/s -> %s/s (%s)", entry.status, entry.material.label,
                class_tag(structure, entry.material, entry.status, requested), num(entry.from), num(entry.to),
                change(entry.from, entry.to))
        end
        local from, to = improvement.machines_from, improvement.machines_to
        out[#out + 1] = string.format("    machines: %s -> %s (%s)", num(from), num(to),
            to > from and (from > 0 and string.format("%s the machines and %s more", times(to, from), num(to - from))
                or string.format("%s more", num(to - from)))
            or times(to, from))
        if #improvement.raw_more > 0 then
            out[#out + 1] = "    raw inputs it draws more of: " .. change_list(improvement.raw_more, MAX_REFERENCE_ROWS)
        end
    elseif improvement.verdict == "machines" then
        out[#out + 1] = string.format("%s: SAME BOOKS ON FEWER MACHINES. %s -> %s machines (%s), with no raw input drawn in a larger amount.%s",
            title, num(improvement.machines_from), num(improvement.machines_to),
            change(improvement.machines_from, improvement.machines_to), traces)
    elseif improvement.verdict == "trade" and plan.closed == false then
        -- The closed solve did not finish and the priced one paid for an
        -- imbalance the audited plan does not have: neither an improvement nor
        -- the proof that there is none.
        out[#out + 1] = title .. ": not available (the solve did not stay inside the audited plan's imports and surpluses)."
    else
        out[#out + 1] = title .. ": NO IMPROVEMENT. Inside its own imports and surpluses the audited plan cannot lower any of them"
            .. " without raising another, and cannot run on fewer machines without drawing more of some raw input." .. traces
    end
    return table.concat(out, "\n")
end

---The avoidable surplus a trim plan lets out beyond the audited plan's, in slot
---units: what the machines it switches off take off the avoidable surplus.
---Zero when the two totals are the same total, or differ by under a hundredth
---of the surplus the trim plan does without (work that turns a hundred units of
---one surplus into another has not lowered the surplus by removing one).
---@param trimmed AuditTrimmed
---@return number
local function trim_surplus_added(trimmed)
    local added = trimmed.surplus_to - trimmed.surplus_from
    local noise = A.SAME_REL * math.max(trimmed.surplus_from, trimmed.surplus_to) + A.IMPROVE_REL * trimmed.removed_units
    -- 5e-7: below it the sheet prints the difference as 0 (signed()).
    if math.abs(added) <= noise or math.abs(added) < 5e-7 then return 0 end
    return added
end

---A list of changed amounts as one line ("label a/s -> b/s (change) [CLASS]; ...").
---@param structure AuditStructure
---@param requested table<string, true> The target materials (target_materials).
---@param list { label: string?, material: AuditMaterial?, from: number, to: number }[]
---@param tagged boolean Print the change and the structure class of each (surpluses).
---@param cap integer? How many entries to print (nil: all of them -- rules R7 and R8 of the rubric ask whether ANY surplus of the audited plan is done without, so those lists are never shortened).
---@return string
local function change_entries(structure, requested, list, tagged, cap)
    if #list == 0 then return "(none)" end
    local parts = {}
    for i, entry in ipairs(list) do
        if cap and i > cap then parts[#parts + 1] = string.format("+%d smaller ones", #list - cap); break end
        parts[#parts + 1] = string.format("%s %s/s -> %s/s%s", entry.label or entry.material.label, num(entry.from), num(entry.to),
            tagged and string.format(" (%s) [%s]", change(entry.from, entry.to), class_tag(structure, entry.material, "export", requested)) or "")
    end
    return table.concat(parts, "; ")
end

---Sort a list of changed amounts, largest change first.
local function by_size(list)
    table.sort(list, function(a, b)
        local da, db = math.abs(a.from - a.to), math.abs(b.from - b.to)
        if da ~= db then return da > db end
        return (a.label or a.material.label) < (b.label or b.material.label)
    end)
    return list
end

---Everything a trim or lean plan lets out next to everything the audited plan
---lets out, with the audited total as a factor of the other (the second
---excuse of rule R7 of the rubric asks whether it is at most half).
---@param total number The trim or lean plan's (AuditTrimmed.export_to).
---@param audited_total number
---@return string
local function every_surplus(total, audited_total)
    local text = times(audited_total, total)
    return string.format("every surplus, the unavoidable-surplus positions included: %s (the audited plan: %s%s)",
        units(total), units(audited_total), text ~= "-" and string.format(", %s of that", text) or "")
end

---@param structure AuditStructure
---@param trimmed AuditTrimmed
---@param ledger AuditLedger The trim plan's books.
---@param plan AuditPlan
---@return string
local function trim_block(structure, trimmed, ledger, plan)
    local requested = target_materials(ledger)
    local title = "TRIM (the audited plan with machines switched off: no recipe runs on more machines than the audited plan gives it,"
        .. " the targets stay met, no intermediate is imported in a larger amount and no target material leaves in a larger amount;"
        .. " what else leaves the factory is free; then as little raw input and import and as few machines as that allows)"
    if trimmed.verdict == "skipped" then
        return title .. ": not computed (the audited plan misses a target)."
    elseif trimmed.verdict == "unavailable" then
        return string.format("%s: not available (%s).", title,
            plan.state ~= "finished" and ("solver state: " .. plan.state) or "the solve did not keep to the audited plan")
    elseif trimmed.verdict == "same" then
        return title .. ": NOTHING TO SWITCH OFF. The targets are not met on fewer machines by running the audited plan's recipes less."
    end
    local out = { title .. ": THE TARGETS ARE MET ON FEWER MACHINES." }
    local from, to = trimmed.machines_from, trimmed.machines_to
    out[#out + 1] = string.format("    machines: %s -> %s (%s); the audited plan runs %s", num(from), num(to), change(from, to),
        to > 0 and string.format("%s the machines and %s more", times(from, to), num(from - to)) or string.format("%s more", num(from - to)))
    local function entries(list, tagged, cap) return change_entries(structure, requested, list, tagged, cap) end
    out[#out + 1] = string.format("    raw inputs it saves: %s | in all %s",
        entries(by_size(trimmed.raw_less), false, MAX_REFERENCE_ROWS), units(trimmed.raw_units))
    out[#out + 1] = string.format("    surpluses of the audited plan it does without: %s | in all %s",
        entries(by_size(trimmed.removed), true), units(trimmed.removed_units))
    out[#out + 1] = string.format("    surpluses it lets out instead: %s | in all %s",
        entries(by_size(trimmed.opened), true, MAX_REFERENCE_ROWS), units(trimmed.opened_units))
    out[#out + 1] = string.format("    pure outputs it gives up: %s | in all %s",
        entries(by_size(trimmed.output_less), false, MAX_REFERENCE_ROWS), units(trimmed.output_units))
    local added = trim_surplus_added(trimmed)
    out[#out + 1] = string.format("    avoidable surplus total: %s (the audited plan: %s; difference %s)%s%s",
        units(trimmed.surplus_to), units(trimmed.surplus_from), signed(added),
        (added > 0 and trimmed.raw_units > 0) and string.format(" | raw input saved per unit of avoidable surplus added: %s", num(trimmed.raw_units / added)) or "",
        trimmed.removed_units > 0 and string.format(" | pure output given up per unit of surplus done without: %s", num(trimmed.output_units / trimmed.removed_units)) or "")
    out[#out + 1] = "    " .. every_surplus(trimmed.export_to, trimmed.export_from)
    return table.concat(out, "\n")
end

---The busiest recipes of a plan, as one line.
---@param ledger AuditLedger
---@return string
local function busiest(ledger)
    local rows = {}
    for _, row in ipairs(ledger.rows) do if not row.idle then rows[#rows + 1] = row end end
    table.sort(rows, function(a, b)
        if a.machines ~= b.machines then return a.machines > b.machines end
        return a.index < b.index
    end)
    local parts = {}
    for i, row in ipairs(rows) do
        if i > MAX_REFERENCE_ROWS then parts[#parts + 1] = string.format("+%d more", #rows - MAX_REFERENCE_ROWS); break end
        parts[#parts + 1] = string.format("%s %s", ref(row), num(row.machines))
    end
    return #parts > 0 and table.concat(parts, "; ") or "(nothing runs)"
end

---@param structure AuditStructure
---@param leaned AuditLeaned
---@param ledger AuditLedger The lean plan's books.
---@param plan AuditPlan
---@return string
local function lean_block(structure, leaned, ledger, plan)
    local title = "LEAN (the fewest machines that meet the targets on the audited plan's imports: any placed recipe may run, on any number of machines;"
        .. " no intermediate is imported in a larger amount; raw inputs and what leaves the factory are free,"
        .. " a target material too unless the audited plan itself brings that material in)"
    if leaned.verdict == "skipped" then
        return title .. ": not computed (the audited plan misses a target)."
    elseif leaned.verdict == "unavailable" then
        return string.format("%s: not available (%s).", title,
            plan.state ~= "finished" and ("solver state: " .. plan.state) or "the solve did not keep to the audited plan's imports")
    elseif leaned.verdict == "same" then
        return title .. ": NO SMALLER PLAN. No plan meets the targets on fewer machines without importing more than the audited plan does."
    end
    local out = { title .. ": A SMALLER PLAN ON THE SAME IMPORTS." }
    local from, to = leaned.machines_from, leaned.machines_to
    out[#out + 1] = string.format("    machines: %s -> %s (%s); the audited plan runs %s", num(from), num(to), change(from, to),
        to > 0 and string.format("%s the machines and %s more", times(from, to), num(from - to)) or string.format("%s more", num(from - to)))
    local requested = target_materials(ledger)
    out[#out + 1] = string.format("    surpluses of the audited plan it does without: %s | in all %s",
        change_entries(structure, requested, by_size(leaned.removed), true), units(leaned.removed_units))
    out[#out + 1] = string.format("    target materials it lets out: %s | in all %s",
        change_entries(structure, requested, by_size(leaned.target_opened), true), units(leaned.target_opened_units))
    out[#out + 1] = string.format("    avoidable surplus total: %s (the audited plan: %s) | raw input total: %s (the audited plan: %s)",
        units(leaned.surplus_to), units(leaned.surplus_from), units(leaned.raw_to), units(leaned.raw_from))
    out[#out + 1] = "    " .. every_surplus(leaned.export_to, leaned.export_from)
    out[#out + 1] = "    busiest recipes: " .. busiest(ledger)
    return table.concat(out, "\n")
end

---@param kept AuditLeaned What the keep plan showed (read like a lean plan).
---@param ledger AuditLedger The keep plan's books.
---@param plan AuditPlan
---@return string
local function keep_block(kept, ledger, plan)
    local title = "KEEP (the fewest machines that meet the targets inside the audited plan's own books: any placed recipe may run, on any number of machines;"
        .. " no intermediate is imported or let out that the audited plan does not import or let out, and none in a larger amount;"
        .. " raw inputs and pure outputs are free)"
    if kept.verdict == "skipped" then
        return title .. ": not computed (the audited plan misses a target)."
    elseif kept.verdict == "unavailable" then
        return string.format("%s: not available (%s).", title,
            plan.state ~= "finished" and ("solver state: " .. plan.state) or "the solve did not keep to the audited plan's books")
    elseif kept.verdict == "same" then
        return title .. ": NO SMALLER PLAN. No plan meets the targets on fewer machines without importing more or letting more out than the audited plan does, of some material."
    end
    local out = { title .. ": A SMALLER PLAN INSIDE THE SAME BOOKS." }
    local from, to = kept.machines_from, kept.machines_to
    out[#out + 1] = string.format("    machines: %s -> %s (%s); the audited plan runs %s", num(from), num(to), change(from, to),
        to > 0 and string.format("%s the machines and %s more", times(from, to), num(from - to)) or string.format("%s more", num(from - to)))
    out[#out + 1] = "    busiest recipes: " .. busiest(ledger)
    return table.concat(out, "\n")
end

---How a reference plan's machine count compares with the lean plan's (rule R7
---of the rubric asks whether the lean plan is itself out of scale next to it).
---@param lean number The lean plan's machines.
---@param other number The reference plan's.
---@return string
local function lean_note(lean, other)
    local big, small = math.max(lean, other), math.min(lean, other)
    -- Two solves of one plan differ in the last digits (A.SAME_REL, as A.same_plan).
    if num(other) == num(lean) or big - small <= A.SAME_REL * big then return "the same size" end
    local who = other > lean and "this plan is larger" or "LEAN is larger"
    if small <= 0 then return string.format("%s, by %s machines", who, num(big - small)) end
    return string.format("%s, %s the machines and %s more", who, times(big, small), num(big - small))
end

---@param structure AuditStructure
---@param ledger AuditLedger The reference plan's books.
---@param audited AuditLedger
---@param plan AuditPlan
---@param title string
---@param meaning string
---@param leaned AuditLeaned? What the lean plan showed, when one was computed.
---@return string
local function reference_block(structure, ledger, audited, plan, title, meaning, leaned)
    local out = {}
    if plan.state ~= "finished" then
        out[#out + 1] = string.format("%s (%s): not available (solver state: %s).", title, meaning, plan.state)
        return table.concat(out, "\n")
    end
    if A.same_plan(ledger, audited) then
        out[#out + 1] = string.format("%s (%s): SAME PLAN as the audited one (same targets, machines and imbalances, traces aside).", title, meaning)
        return table.concat(out, "\n")
    end
    local requested = target_materials(ledger)
    out[#out + 1] = string.format("%s (%s): A DIFFERENT PLAN.", title, meaning)
    out[#out + 1] = string.format("    targets: %s | machines %s (%s) | %d of %d recipes running",
        target_summary(ledger), num(ledger.machines), scale_note(audited.machines, ledger.machines), ledger.running, #ledger.rows)
    if leaned and leaned.verdict == "fewer" then
        out[#out + 1] = string.format("    next to LEAN (%s machines): %s", num(leaned.machines_to), lean_note(leaned.machines_to, ledger.machines))
    end
    local gap = A.target_gap(audited)
    local imports, audited_imports = A.import_units(ledger), A.import_units(audited)
    local surplus, audited_surplus = A.surplus_units(ledger, structure), A.surplus_units(audited, structure)
    -- The differences as the reader should take them (and as the triage does):
    -- zero only where the two totals agree to within the noise of two solves.
    local more = A.total_difference(imports, audited_imports + gap)
    local added = A.total_difference(surplus, audited_surplus)
    -- What the plan pays in surplus for the imports it saves, as one number: the
    -- makeup rule of the rubric asks for it. Only for a saving beyond the
    -- plan-comparison tolerance (a ratio over a sliver of import says nothing),
    -- and only when the surplus difference prints as non-zero.
    local balance = (-more > A.SAME_REL * (audited_imports + gap) and signed(added) ~= "0" and added > 0)
        and string.format(" | surplus added per unit of import saved: %s", num(added / -more)) or ""
    out[#out + 1] = string.format("    import total: %s (the audited plan: %s%s; difference %s%s) | avoidable surplus total: %s (the audited plan: %s; difference %s%s)%s",
        units(imports), units(audited_imports),
        gap > 0 and string.format(", plus the %s of target it does not supply", units(gap)) or "",
        signed(more), gap > 0 and "" or share_note(imports, audited_imports),
        units(surplus), units(audited_surplus), signed(added), share_note(surplus, audited_surplus), balance)
    -- Everything the plan lets out, next to everything the audited plan lets
    -- out. Context for the reader: no rule of the rubric reads it.
    local every, audited_every = A.export_units(ledger), A.export_units(audited)
    out[#out + 1] = string.format("    every surplus, the unavoidable-surplus positions included: %s (the audited plan: %s%s)",
        units(every), units(audited_every), share_note(every, audited_every))
    -- Whether buying less is worth what it costs, by the rates the order is
    -- declared with: rule R5 of the rubric asks for it, and no reader should
    -- have to multiply three rounded numbers.
    if more < 0 and signed(more) ~= "0" then
        local value = A.order_worth(-more, surplus - audited_surplus, ledger.machines - audited.machines)
        out[#out + 1] = string.format("    by the declared rates (1 unit bought = %d units of avoidable surplus, 1 unit of avoidable surplus = %d machines), buying less this way is: %s",
            A.RATE_PURCHASE, A.RATE_SURPLUS, value > 0 and "WORTH IT" or "NOT WORTH IT")
    end
    out[#out + 1] = "    imported intermediates: " .. tagged_list(structure, A.imbalances(ledger, "import"), "import", requested)
    out[#out + 1] = "    exported intermediates: " .. tagged_list(structure, A.imbalances(ledger, "export"), "export", requested)
    out[#out + 1] = "    raw inputs drawn: " .. amount_list(A.boundary(ledger, "input"), MAX_REFERENCE_ROWS)
        .. " | pure outputs: " .. amount_list(A.boundary(ledger, "output"), MAX_REFERENCE_ROWS)
    out[#out + 1] = "    busiest recipes: " .. busiest(ledger)
    return table.concat(out, "\n")
end

---@class AuditReference
---@field plan AuditPlan
---@field ledger AuditLedger
---@field improvement AuditImprovement? Only on the "tighten" reference.
---@field trimmed AuditTrimmed? Only on the "trim" reference.
---@field leaned AuditLeaned? Only on the "lean" reference.
---@field kept AuditLeaned? Only on the "keep" reference.

---Render the sheet.
-- How the sheet names the classes of tests/audit/audit_lib.lua M.reach.
local REACH_WORDS = {
    arrived = "ARRIVES", most = "STOPS SHORT", part = "STOPS SHORT", unchanged = "UNCHANGED",
    larger = "LARGER", broken = "NO PLAN",
}

---@param marks table[]
---@return string
local function mark_labels(marks)
    local labels = {}
    for _, mark in ipairs(marks) do labels[#labels + 1] = mark.label or mark.key end
    table.sort(labels)
    return #labels > 0 and table.concat(labels, ", ") or "(none)"
end

---Section H: what the player's markers do to the audited plan.
---@param steering AuditSteering?
---@param ledger AuditLedger The audited plan's books.
---@return string
local function steering_block(steering, ledger)
    local out = {}
    local function add(...) out[#out + 1] = string.format(...) end
    add("== H. STEERING WITH MARKERS (can a player who wants another plan get it?) ==")
    if not steering then
        add("not measured (the plan is not the finished, target-meeting plan of a solver that reads the markers)")
        return table.concat(out, "\n")
    end
    local best, smaller = A.steered_toward(steering.toward, ledger.machines)
    if not smaller then
        add("no other plan of section G runs at least %d%% fewer machines: nothing to steer toward", A.STEER_CUT * 100)
        return table.concat(out, "\n")
    end
    if not best then
        add("a smaller plan exists, but it differs in no book a marker could name: nothing to mark")
        return table.concat(out, "\n")
    end
    local marked = best.marked
    add("smallest other plan: %s, %s machines (audited: %s)", best.name:upper(), num(best.machines), num(ledger.machines))
    add("markers that ask for it, read off its books: may be left over: %s; may be bought: %s",
        mark_labels(best.surplus_marks), mark_labels(best.purchase_marks))
    local word = REACH_WORDS[best.reach] or tostring(best.reach)
    if best.reach == "broken" then
        add("the %s solver with these markers: %s (solver state: %s%s)", steering.norm, word, tostring(marked.state),
            marked.targets_ok == false and ", a target is missed" or "")
    else
        add("the %s solver with these markers: %s machines -> %s", steering.norm, num(marked.machines), word)
        if best.reach == "larger" then
            add("  of what is NOT marked: left over %s instead of %s, bought %s instead of %s -> %s",
                units(marked.unmarked_surplus), units(marked.base_unmarked_surplus),
                units(marked.unmarked_import), units(marked.base_unmarked_import),
                A.clears_unmarked(marked) and "LESS of it (the markers were used to clear it)" or "NOT LESS of either")
        end
    end
    local second = best.second
    if second then
        add("SECOND TRY, with all that the %s plan lets out or buys marked: added, may be left over: %s; may be bought: %s",
            best.name:upper(), mark_labels(second.surplus_marks), mark_labels(second.purchase_marks))
        if second.reach == "broken" then
            add("the %s solver with all of these markers: %s (solver state: %s%s)", steering.norm, REACH_WORDS.broken,
                tostring(second.marked.state), second.marked.targets_ok == false and ", a target is missed" or "")
        else
            add("the %s solver with all of these markers: %s machines -> %s", steering.norm, num(second.marked.machines),
                REACH_WORDS[second.reach] or tostring(second.reach))
        end
    end
    local rest = {}
    local best_limit = ledger.machines * (1 - A.STEER_CUT) * (1 + 1e-9)
    for _, entry in ipairs(steering.toward) do
        if entry ~= best and entry.smaller == true and type(entry.reach) == "string" and entry.machines <= best_limit then
            rest[#rest + 1] = string.format("%s (%s machines): %s", entry.name:upper(), num(entry.machines), REACH_WORDS[entry.reach] or entry.reach)
        end
    end
    if #rest > 0 then add("other smaller plans, with their own markers: %s", table.concat(rest, "; ")) end
    return table.concat(out, "\n")
end

---@param prob AuditProblem
---@param structure AuditStructure
---@param plan AuditPlan The plan under audit.
---@param ledger AuditLedger Its books.
---@param references table<string, AuditReference> Keyed "tighten" / "keep" / "trim" / "lean" / "strict" / "sparing" / "lax"; any may be absent.
---@param steering AuditSteering? What the markers do to the plan (tests/audit/audit.lua M.steering); nil: not measured.
---@return string
function M.render(prob, structure, plan, ledger, references, steering)
    local out = {}
    local function add(...) out[#out + 1] = string.format(...) end
    local requested = target_materials(ledger)
    local pinned = target_recipes(ledger)

    add("PLAN AUDIT SHEET")
    add("id: %s", prob.id)
    add("problem: %s", prob.title)
    add("plan under audit: %s (solver state: %s)", plan.name, plan.state)
    -- The player's markers, when the problem comes with any. A shipped plan is
    -- solved with them; the rules of RUBRIC.md do not weigh them yet.
    for _, pair in ipairs({ { "may be left over", prob.surplus_allowed }, { "may be bought", prob.purchase_allowed } }) do
        if pair[2] then
            local labels = {}
            for _, typed in ipairs(pair[2]) do labels[#labels + 1] = A.material_label(typed) end
            table.sort(labels)
            add("marked by the player, %s: %s", pair[1], table.concat(labels, ", "))
        end
    end
    add("")

    add("== A. TARGETS (what was asked) ==")
    for i, target in ipairs(ledger.targets) do out[#out + 1] = target_line(i, target, structure) end
    if #ledger.targets == 0 then add("(no target)") end
    add("")

    local imports, exports = A.imbalances(ledger, "import"), A.imbalances(ledger, "export")
    local trace_imports, trace_exports = A.imbalances(ledger, "import", true), A.imbalances(ledger, "export", true)
    local inputs, outputs = A.boundary(ledger, "input"), A.boundary(ledger, "output")
    local n_inter, n_balanced, n_unused = 0, 0, 0
    for _, key in ipairs(ledger.order) do
        local m = ledger.materials[key]
        if m.role == "intermediate" then
            n_inter = n_inter + 1
            if m.status == "balanced" then n_balanced = n_balanced + 1 end
            if m.status == "unused" then n_unused = n_unused + 1 end
        end
    end
    local busiest
    for _, row in ipairs(ledger.rows) do
        if not busiest or row.machines > busiest.machines then busiest = row end
    end

    add("== B. SUMMARY ==")
    add("machines: %s in total over %d placed recipes (%d running, %d idle)%s",
        num(ledger.machines), #ledger.rows, ledger.running, #ledger.rows - ledger.running,
        (busiest and busiest.machines > 0) and string.format("; busiest %s with %s", ref(busiest), num(busiest.machines)) or "")
    add("intermediates (materials that placed recipes both make and use): %d -> %d balanced, %d untouched, %d IMPORTED, %d EXPORTED, %d with a trace imbalance",
        n_inter, n_balanced, n_unused, #imports, #exports, #trace_imports + #trace_exports)
    add("raw inputs in use (nothing placed makes them): %d | pure outputs (nothing placed uses them): %d", #inputs, #outputs)
    add("import total: %s over the %d imported intermediate(s) | avoidable surplus total: %s (surplus outside the unavoidable-surplus positions) | solver units: 1 item, 10 of a fluid or 100 kJ of heat count as one unit",
        units(A.import_units(ledger)), #imports, units(A.surplus_units(ledger, structure)))
    add("")

    add("== C. BOOKS THAT DO NOT BALANCE (intermediates crossing the factory boundary) ==")
    if #imports + #exports == 0 then
        add("(none: every intermediate is made as fast as it is used%s)", (#trace_imports + #trace_exports > 0) and ", traces aside" or "")
    end
    local n = 0
    for _, m in ipairs(imports) do
        n = n + 1
        add("C%d  IMPORT  %s  %s/s brought in from outside", n, m.label, num(-m.net))
        add("      the plan uses %s/s; its recipes make %s/s; the import covers %s of the use", num(m.used), num(m.made), pct(-m.net, m.used))
        add("      made by: %s", partners(m.makers, "makers"))
        add("      used by: %s", partners(m.users, "users"))
        add("      structure: %s", import_structure(structure, ledger, m))
    end
    for _, m in ipairs(exports) do
        n = n + 1
        add("C%d  EXPORT  %s  %s/s leaves the factory", n, m.label, num(m.net))
        add("      the plan makes %s/s; its recipes use %s/s; %s of what is made leaves", num(m.made), num(m.used), pct(m.net, m.made))
        add("      made by: %s", partners(m.makers, "makers"))
        add("      used by: %s", partners(m.users, "users"))
        add("      structure: %s", export_structure(structure, ledger, m, requested))
    end
    if #trace_imports + #trace_exports > 0 then
        local parts = {}
        for _, pair in ipairs({ { trace_imports, "import" }, { trace_exports, "export" } }) do
            for _, m in ipairs(pair[1]) do
                if #parts >= MAX_TRACES then break end
                parts[#parts + 1] = string.format("%s of %s %s/s (%s of its flow)", pair[2], m.label, num(math.abs(m.net)), pct(math.abs(m.net), math.max(m.made, m.used)))
            end
        end
        local hidden = #trace_imports + #trace_exports - #parts
        if hidden > 0 then parts[#parts + 1] = string.format("+%d more", hidden) end
        add("traces (too small to count: under 1%% of the material's own flow and under 0.1%% of the largest target, or numerical residue of the solver; never a finding): %s", table.concat(parts, "; "))
    end
    add("")

    add("== D. RECIPES (machines | inputs -> outputs, per second at that machine count) ==")
    local idle = {}
    for _, row in ipairs(ledger.rows) do
        if row.idle then
            idle[#idle + 1] = row
        else
            add("#%-3d %-9s %s%s | %s -> %s", row.index, num(row.machines), row.label, pinned[row.key] and " [TARGET]" or "",
                flows(A.each_in(row.line), row), flows(A.each_out(row.line), row))
        end
    end
    if #idle > 0 then
        add("idle recipes (placed but not running: 0 machines, or numerical residue):")
        for _, row in ipairs(idle) do
            add("#%-3d %s%s | %s -> %s", row.index, row.label, pinned[row.key] and " [TARGET]" or "",
                signature(A.each_in(row.line)), signature(A.each_out(row.line)))
        end
    end
    add("")

    add("== E. FACTORY BOUNDARY THAT NEEDS NO JUSTIFICATION ==")
    add("raw inputs (nothing placed makes these): %s", amount_list(inputs, MAX_BOUNDARY))
    add("pure outputs (nothing placed uses these): %s", amount_list(outputs, MAX_BOUNDARY))
    add("")

    add("== F. STRUCTURE OF THE RECIPE SET (depends on the recipes only, not on any plan) ==")
    local n_raws, n_makeup, n_discard = 0, 0, 0
    for key in pairs(structure.intermediate) do
        if structure.from_raws[key] then n_raws = n_raws + 1 end
        if structure.makeup[key] then n_makeup = n_makeup + 1 end
        if structure.discard[key] then n_discard = n_discard + 1 end
    end
    add("of %d intermediates, %d can be made from raw inputs alone; %d are loop-makeup positions; %d are unavoidable-surplus positions",
        n_inter, n_raws, n_makeup, n_discard)
    local function group_lines(title, groups)
        if #groups == 0 then return end
        add("%s", title)
        for i, group in ipairs(groups) do
            if i > MAX_GROUPS then add("    (+%d more groups)", #groups - MAX_GROUPS); break end
            add("    %s", labels_of(ledger, group, MAX_GROUP_MEMBERS))
        end
    end
    group_lines("loop-makeup groups (a plan that needs a net amount of a member -- a loop's loss, or what is taken out of the loop -- must import at least one member of the group):",
        structure.makeup_groups)
    group_lines("unavoidable-surplus groups (a plan left with a net amount of a member -- a loop's gain, or what is fed into the loop -- must let at least one member of the group leave):",
        structure.discard_groups)
    if not structure.complete then add("note: the exact structure search ran out of budget on this problem; the labels are conservative") end
    add("")

    add("== G. REFERENCE PLANS FOR THE SAME PROBLEM (mechanical evidence, not the answer) ==")
    local shown = false
    local tighten = references.tighten
    if tighten and tighten.improvement then
        shown = true
        out[#out + 1] = tighten_block(structure, tighten.improvement, tighten.ledger, tighten.plan)
    end
    local keep = references.keep
    if keep and keep.kept then
        shown = true
        out[#out + 1] = keep_block(keep.kept, keep.ledger, keep.plan)
    end
    local trim = references.trim
    if trim and trim.trimmed then
        shown = true
        out[#out + 1] = trim_block(structure, trim.trimmed, trim.ledger, trim.plan)
    end
    local lean = references.lean
    if lean and lean.leaned then
        shown = true
        out[#out + 1] = lean_block(structure, lean.leaned, lean.ledger, lean.plan)
    end
    for _, name in ipairs({ "strict", "sparing", "lax" }) do
        local reference = references[name]
        if reference and plan.name ~= name then
            shown = true
            out[#out + 1] = reference_block(structure, reference.ledger, ledger, reference.plan, name:upper(), ({
                strict = "never imports what the recipes can make; a loop-makeup import or an unavoidable surplus costs what a raw input costs, any other surplus 1024 times that, a machine 1/64 of it -- so it buys loop makeup rather than let a surplus out",
                sparing = "never imports what the recipes can make either, but a unit of loop-makeup import costs 64 times a unit of avoidable surplus -- so it buys as little loop makeup as the targets need and lets the surplus out",
                lax = "may import or let out ANY intermediate at one flat price (1024 raw-input units per unit, a machine 1/64 of a unit), so it breaks the books wherever that is cheapest",
            })[name], lean and lean.leaned)
        end
    end
    if not shown then add("(none computed)") end
    add("")
    out[#out + 1] = steering_block(steering, ledger)
    return table.concat(out, "\n") .. "\n"
end

---The books of one plan as plain data.
---@param structure AuditStructure
---@param ledger AuditLedger
---@return table
local function books(structure, ledger)
    local requested = target_materials(ledger)
    local record = {
        machines = ledger.machines, running = ledger.running,
        targets_ok = true, target_imported = 0, target_imported_makeup = 0, input_budgets = 0,
        imports = {}, exports = {},
        traces = #A.imbalances(ledger, "import", true) + #A.imbalances(ledger, "export", true),
        inputs = #A.boundary(ledger, "input"), outputs = #A.boundary(ledger, "output"),
    }
    record.import_units = A.import_units(ledger)
    record.surplus_units = A.surplus_units(ledger, structure)
    record.export_units = A.export_units(ledger)
    -- What the trace rules keep out of the totals above, in slot units. No rule
    -- reads these; they are in the record so that what hangs on the trace
    -- rules can be measured from the facts.
    record.trace_import_units, record.trace_avoidable_import_units, record.trace_surplus_units = 0, 0, 0
    for _, m in ipairs(A.imbalances(ledger, "import", true)) do
        local amount = -m.net / (ledger.slot_weight[m.key] or 1)
        record.trace_import_units = record.trace_import_units + amount
        if not structure.makeup[m.key] then record.trace_avoidable_import_units = record.trace_avoidable_import_units + amount end
    end
    for _, m in ipairs(A.imbalances(ledger, "export", true)) do
        if not structure.discard[m.key] then
            record.trace_surplus_units = record.trace_surplus_units + m.net / (ledger.slot_weight[m.key] or 1)
        end
    end
    record.asked = ledger.asked
    record.target_gap, record.recipe_target_missed = A.target_gap(ledger)
    record.missed_targets = {}
    record.targets = #ledger.targets
    for _, target in ipairs(ledger.targets) do
        if target.status ~= "met" then
            record.targets_ok = false
            record.missed_targets[#record.missed_targets + 1] = {
                target = target.label, status = target.status, class = target_class(structure, target),
                kind = target.kind, untouched = target.untouched == true,
                -- No placed recipe makes or uses the material (or the asked
                -- recipe is not placed): no plan can do anything about it.
                absent = target.role == "absent",
            }
        end
        record.target_imported = record.target_imported + target_import(target)
        if target_class(structure, target) == "makeup" then
            record.target_imported_makeup = record.target_imported_makeup + target_import(target)
        end
        if target.role == "input" then record.input_budgets = record.input_budgets + 1 end
    end
    for _, m in ipairs(A.imbalances(ledger, "import")) do
        local class = structure.from_raws[m.key] and "makeable" or (structure.makeup[m.key] and "makeup" or "once_fed")
        record.imports[#record.imports + 1] = {
            material = m.label, amount = -m.net, share = m.share, scale = m.scale, class = class, target = requested[m.key] == true,
        }
    end
    for _, m in ipairs(A.imbalances(ledger, "export")) do
        local class = structure.absorbable[m.key] and "consumable" or (structure.discard[m.key] and "unavoidable" or "once_let_out")
        record.exports[#record.exports + 1] = {
            material = m.label, amount = m.net, units = m.net / (ledger.slot_weight[m.key] or 1),
            share = m.share, scale = m.scale, class = class, target = requested[m.key] == true,
        }
    end
    return record
end

---Plain-data record of an audited plan and its reference plans, for the triage
---and the aggregation (one JSON line per sheet). Lists are plain Lua arrays; the
---caller tags them for the JSON encoder.
---@param prob AuditProblem
---@param structure AuditStructure
---@param plan AuditPlan
---@param ledger AuditLedger
---@param references table<string, AuditReference>
---@param steering AuditSteering?
---@return table
function M.facts(prob, structure, plan, ledger, references, steering)
    local facts = books(structure, ledger)
    facts.id, facts.plan, facts.state = prob.id, plan.name, plan.state
    facts.corpus, facts.group = prob.corpus, prob.group
    for _, field in ipairs({ "surplus_allowed", "purchase_allowed" }) do
        if prob[field] then
            local keys = {}
            for _, typed in ipairs(prob[field]) do keys[#keys + 1] = A.material_key(typed) end
            table.sort(keys)
            facts[field] = keys
        end
    end
    facts.recipes = #ledger.rows
    facts.structure_complete = structure.complete
    for _, name in ipairs({ "strict", "sparing", "lax" }) do
        local reference = references[name]
        if reference and plan.name ~= name then
            local record = books(structure, reference.ledger)
            record.state = reference.plan.state
            record.same = reference.plan.state == "finished" and A.same_plan(reference.ledger, ledger)
            facts[name] = record
        end
    end
    local tighten = references.tighten
    local improvement = tighten and tighten.improvement
    if tighten and improvement then
        local requested = target_materials(ledger)
        local record = {
            state = tighten.plan.state, closed = tighten.plan.closed, verdict = improvement.verdict, machines = tighten.ledger.machines,
            targets_better = improvement.targets_better, lowered = {}, raw_more = #improvement.raw_more,
            traces_gone = improvement.traces_gone, paid = improvement.paid, outside = improvement.outside,
        }
        for _, entry in ipairs(improvement.lowered) do
            local key, class = entry.material.key, nil
            if entry.status == "import" then
                class = structure.from_raws[key] and "makeable" or (structure.makeup[key] and "makeup" or "once_fed")
            else
                class = structure.absorbable[key] and "consumable" or (structure.discard[key] and "unavoidable" or "once_let_out")
            end
            record.lowered[#record.lowered + 1] = {
                material = entry.material.label, status = entry.status, class = class, target = requested[key] == true,
                from = entry.from, to = entry.to, share = entry.material.share, scale = entry.material.scale,
            }
        end
        facts.tighten = record
    end
    local trim = references.trim
    local trimmed = trim and trim.trimmed
    if trim and trimmed then
        local record = {
            state = trim.plan.state, closed = trim.plan.closed, verdict = trimmed.verdict, machines = trimmed.machines_to,
            removed = {}, opened = #trimmed.opened, raw_less = #trimmed.raw_less, output_less = #trimmed.output_less,
            removed_units = trimmed.removed_units, opened_units = trimmed.opened_units,
            raw_units = trimmed.raw_units, output_units = trimmed.output_units, raw_from = trimmed.raw_from,
            surplus_units = trimmed.surplus_to, surplus_added = trim_surplus_added(trimmed),
            export_units = trimmed.export_to,
        }
        for _, entry in ipairs(trimmed.removed) do
            local key = entry.material.key
            record.removed[#record.removed + 1] = {
                material = entry.material.label, from = entry.from, to = entry.to,
                class = structure.absorbable[key] and "consumable" or (structure.discard[key] and "unavoidable" or "once_let_out"),
            }
        end
        facts.trim = record
    end
    local lean = references.lean
    local leaned = lean and lean.leaned
    if lean and leaned then
        facts.lean = {
            state = lean.plan.state, closed = lean.plan.closed, verdict = leaned.verdict, machines = leaned.machines_to,
            solved_machines = lean.ledger.machines,
            surplus_units = leaned.surplus_to, raw_units = leaned.raw_to, raw_from = leaned.raw_from,
            export_units = leaned.export_to, removed = {}, removed_units = leaned.removed_units,
            target_opened = #leaned.target_opened, target_opened_units = leaned.target_opened_units,
        }
        for _, entry in ipairs(leaned.removed) do
            local key = entry.material.key
            facts.lean.removed[#facts.lean.removed + 1] = {
                material = entry.material.label, from = entry.from, to = entry.to,
                class = structure.absorbable[key] and "consumable" or (structure.discard[key] and "unavoidable" or "once_let_out"),
            }
        end
    end
    local keep = references.keep
    local kept = keep and keep.kept
    if keep and kept then
        facts.keep = {
            state = keep.plan.state, closed = keep.plan.closed, verdict = kept.verdict, machines = kept.machines_to,
            solved_machines = keep.ledger.machines,
        }
    end
    facts.steering = steering
    return facts
end

return M
