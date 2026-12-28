-- Section H of an audit sheet (tests/audit/audit_lib.lua M.steering): the second
-- marking, made where the first one does not lead to the smaller plan.
--
-- The factory: making one T leaves one X, one S and one Y. X can be burned, but
-- only together with Y, and S can be worked over into X. So one of X and S has
-- to leave, and the plan without markers burns the X with the Y and lets the S
-- out. The smaller plan lets all three out. It lets out no more S than the
-- audited plan does, so the markers read off the difference are X and Y only,
-- and with those the solver works the unmarked S over into the marked X, on
-- machines the smaller plan does not have.

local harness = require "tests/harness"
local A = require "tests/audit/audit_lib"
local audit = require "tests/audit/audit"
local sheet = require "tests/audit/sheet"
local triage = require "tests/audit/triage"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

local cases = {}

local TARGET = { { type = "item", name = "T", quality = "normal", limit_type = "equal", limit_amount_per_second = 1 } }

---@param rework number? Machines it takes to work one S a second over into X. nil: no such recipe.
---@return AuditProblem
local function by_products(rework)
    local lines = {
        line("make", { item("T", 1), item("X", 1), item("S", 1), item("Y", 1) }, { item("ore", 1) }),
        line("burn", {}, { item("X", 1 / 10), item("Y", 1 / 10) }),
    }
    if rework then lines[#lines + 1] = line("rework", { item("X", 1 / rework) }, { item("S", 1 / rework) }) end
    return A.new_problem("test/by-products", "by-products", TARGET, lines, nil, "test")
end

---@param prob AuditProblem
---@return table entry What the verdict rests on.
---@return table facts
---@return string text The sheet.
local function audited(prob)
    local structure = A.structure(prob)
    local plan = A.plan_shipped(prob, "essential")
    local references = audit.references(prob, structure, { "strict", "sparing", "lax" })
    local ledger, shown, steering = audit.books(prob, structure, plan, references, { tighten = true, trim = true, lean = true })
    local facts = sheet.facts(prob, structure, plan, ledger, shown, steering)
    local entry = A.steered_toward(assert(steering).toward, ledger.machines)
    return assert(entry, "a smaller plan to steer toward"), facts, sheet.render(prob, structure, plan, ledger, shown, steering)
end

---@param marks table[]
---@return string
local function names(marks)
    local list = {}
    for _, mark in ipairs(marks) do list[#list + 1] = mark.label or mark.key end
    table.sort(list)
    return table.concat(list, ",")
end

table.insert(cases, {
    name = "a leftover both plans have is marked on the second try, and the smaller plan is reached",
    run = function()
        local entry, facts, text = audited(by_products(8))
        harness.assert_near(facts.machines, 11, 1e-3, "one to make T, ten to burn the X")
        harness.assert_near(entry.machines, 1, 1e-3, "the smaller plan makes T and nothing else")
        harness.assert_eq(names(entry.surplus_marks), "X,Y", "read off the difference")
        harness.assert_near(entry.marked.machines, 9, 1e-3, "the S is worked over into the marked X")
        harness.assert_eq(entry.reach, "part", "first try")
        harness.assert_eq(names(entry.second.surplus_marks), "S", "added on the second try")
        harness.assert_near(entry.second.marked.machines, 1, 1e-3, "machines of the second try")
        harness.assert_eq(A.steered(entry), "arrived", "either try counts")

        local result = triage.triage(facts)
        harness.assert_eq(result.verdict, "OK", "verdict")
        harness.assert_eq(table.concat(result.weighed, ","), "arrives_with_all_marks", "weighed")
        harness.assert_eq(triage.read_of(facts).steering, "arrives", "what a reader writes down")
        harness.assert_true(text:find("with these markers: 9 machines -> STOPS SHORT", 1, true) ~= nil, "first try on the sheet")
        harness.assert_true(text:find("may be left over: S; may be bought: (none)", 1, true) ~= nil, "added marks on the sheet")
        harness.assert_true(text:find("with all of these markers: 1 machines -> ARRIVES", 1, true) ~= nil, "second try on the sheet")
    end,
})

table.insert(cases, {
    name = "a second try that does not arrive leaves the finding of the first",
    run = function()
        local entry, facts = audited(by_products(8))
        entry.second.reach = "most"
        local result = triage.triage(facts)
        harness.assert_eq(result.verdict, "REVIEW", "verdict")
        harness.assert_eq(result.findings[1].type, "marker_short", "finding")
        harness.assert_eq(triage.read_of(facts).steering, "stops_short", "what a reader writes down")
    end,
})

table.insert(cases, {
    name = "no second try where the first one is no finding",
    run = function()
        -- Larger, but the unmarked S is gone: the declared order at work.
        local entry, facts = audited(by_products(80))
        harness.assert_eq(entry.reach, "larger", "with a slow rework")
        harness.assert_eq(entry.second, nil, "second try with a slow rework")
        local result = triage.triage(facts)
        harness.assert_eq(result.verdict, "OK", "verdict with a slow rework")
        harness.assert_eq(table.concat(result.weighed, ","), "larger_in_order", "weighed with a slow rework")

        entry, facts = audited(by_products(nil))
        harness.assert_eq(entry.reach, "arrived", "without the rework")
        harness.assert_eq(entry.second, nil, "second try without the rework")
        harness.assert_eq(triage.triage(facts).verdict, "OK", "verdict without the rework")
    end,
})

return cases
