-- Headless validation of solver/essential_set.lua: the essential-set
-- classifier (which intermediates a plan may legitimately import, and which it
-- may legitimately dump) and the resumable job it runs as.
--
-- Four layers:
--   * hand-built line sets whose atoms can be derived on paper;
--   * random recipe networks, checked three ways: against a brute-force
--     enumeration of every support (the small ones), against the independent
--     research implementation (tests/research/essential_set.lua), and for the
--     internal consistency of the result;
--   * the job contract: a run cut into slices, with a save/load-like copy
--     between every slice, ends exactly like a one-shot run, and the job is
--     plain data at every step;
--   * the budget contract: an exhausted budget only ever moves rows into
--     `unknown`, never into the wrong class.
--
-- The full-scale comparison (2038 chain-explorer dumps, pyanodon + Space Age,
-- both sides, identical to the research implementation; 7388 sliced runs) is far
-- too large for this suite. It was run when the module was written and is
-- recorded in the commit that added it.

local harness = require "tests/harness"
local create_problem = require "solver/create_problem"
local essential_set = require "solver/essential_set"
local research = require "tests/research/essential_set"
local vk = require "solver/var_key"

local fixture = require "tests/cases/fixture"
local item, line = fixture.item, fixture.line

-- The plain structural build the classifier reads (no gate, no seeding).
local PLAIN = {
    reachability_gating = false,
    deficit_seeding = false,
    catalyst_closure = false,
    surplus_sink_gating = false,
}

local function target(name)
    return { type = "item", name = name, quality = "normal", limit_type = "equal", limit_amount_per_second = 1 }
end

---Material key of a normal-quality item, as the classifier reports it.
local function key(name)
    return vk.material(item(name, 1))
end

local function keys(names)
    local out = {}
    for index, name in ipairs(names) do out[index] = key(name) end
    table.sort(out)
    return out
end

local function sorted_keys(set)
    local out = {}
    for k in pairs(set) do out[#out + 1] = k end
    table.sort(out)
    return out
end

local function assert_list(actual, expected, msg)
    harness.assert_eq(table.concat(actual, " "), table.concat(expected, " "), msg)
end

---Atoms as one comparable string: each atom sorted, the atoms sorted.
local function atoms_text(atoms)
    local parts = {}
    for index, atom in ipairs(atoms) do parts[index] = "{" .. table.concat(atom, " ") .. "}" end
    table.sort(parts)
    return table.concat(parts, " ")
end

local function build(lines, constraints)
    local problem = create_problem.create_problem("essential", constraints, lines, nil, PLAIN)
    return problem, essential_set.structure(problem)
end

local function classify(lines, constraints, options)
    local problem, structure = build(lines, constraints)
    return essential_set.classify(structure, options), structure, problem
end

---@param side EssentialSideResult
---@param expected { nonproducible: string[], essential: string[], atoms: string[][] }
local function assert_side(side, expected, label)
    assert_list(side.nonproducible, keys(expected.nonproducible), label .. " non-producible")
    assert_list(side.essential, keys(expected.essential), label .. " essential")
    local atoms = {}
    for index, atom in ipairs(expected.atoms) do atoms[index] = keys(atom) end
    harness.assert_eq(atoms_text(side.atoms), atoms_text(atoms), label .. " atoms")
    assert_list(side.unknown, {}, label .. " unknown")
    harness.assert_true(side.complete, label .. " complete")
end

local NOTHING = { nonproducible = {}, essential = {}, atoms = {} }

-- ---------------------------------------------------------------------------
-- Job plumbing helpers
-- ---------------------------------------------------------------------------

---Fail unless `value` is storage-safe plain data: finite numbers, strings,
---booleans and metatable-free tables keyed by strings / numbers.
local function check_plain(value, path)
    local kind = type(value)
    if kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            error("non-finite number at " .. path, 0)
        end
    elseif kind == "table" then
        if getmetatable(value) then error("metatable at " .. path, 0) end
        for k, v in pairs(value) do
            local key_kind = type(k)
            if key_kind ~= "string" and key_kind ~= "number" then error("bad key type at " .. path, 0) end
            check_plain(v, path .. "." .. tostring(k))
        end
    elseif kind ~= "string" and kind ~= "boolean" then
        error("bad value type " .. kind .. " at " .. path, 0)
    end
end

---A copy that shares no table with the original -- what a save/load round trip
---(or a client joining mid-flight) leaves of a job.
local function deep_copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = deep_copy(v) end
    return out
end

local function deep_equal(a, b, path)
    if type(a) ~= type(b) then return false, path end
    if type(a) ~= "table" then return a == b, path end
    for k, v in pairs(a) do
        local ok, where = deep_equal(v, b[k], path .. "." .. tostring(k))
        if not ok then return false, where end
    end
    for k in pairs(b) do
        if a[k] == nil then return false, path .. "." .. tostring(k) end
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Random recipe networks
-- ---------------------------------------------------------------------------

---Lehmer generator (exact in doubles on every Lua VM, so the networks are the
---same everywhere). Returns pick(n) -> integer in 1..n.
local function generator(seed)
    local state = seed % 2147483646 + 1
    for _ = 1, 4 do state = (state * 16807) % 2147483647 end
    return function(n)
        state = (state * 16807) % 2147483647
        -- The high part: the low bits of a Lehmer stream are poor (16807 = 7^5).
        return math.floor(state / 2147483647 * n) + 1
    end
end

---A recycling-flavoured network over materials m1..mM: crafts from lower to
---higher index, lossy recyclers that hand a quarter of the ingredients back,
---by-products, mines for some of the base materials only, catalysts (conserved
---or slowly consumed), and consumers that turn loose ends into the target.
---Yields never exceed 1, as in real recipe data, so loops lose or conserve --
---which is what makes materials non-producible.
---@param seed integer
---@param span integer Material count is 5 .. 4 + span.
---@return NormalizedProductionLine[] lines
---@return Constraint[] constraints
local function network(seed, span)
    local pick = generator(seed)
    local count = 4 + pick(span)
    local lines = {}
    local crafted, consumed, produced = {}, {}, {}
    local function name(k) return "m" .. k end
    for k = 2, count do
        if pick(4) <= 3 then
            local ingredients, used = {}, {}
            for _ = 1, pick(2) do
                local a = pick(k - 1)
                if not used[a] then
                    used[a] = true
                    ingredients[#ingredients + 1] = { a, pick(3) }
                end
            end
            local products = { item(name(k), 1) }
            produced[k] = true
            if pick(10) <= 3 then
                local b = pick(count)
                if b ~= k and not used[b] then
                    products[#products + 1] = item(name(b), 0.5)
                    produced[b] = true
                end
            end
            local inputs = {}
            for _, pair in ipairs(ingredients) do
                inputs[#inputs + 1] = item(name(pair[1]), pair[2])
                consumed[pair[1]] = true
            end
            lines[#lines + 1] = line("craft" .. k, products, inputs)
            crafted[k] = true
            if pick(2) == 1 then
                local back = {}
                for _, pair in ipairs(ingredients) do
                    back[#back + 1] = item(name(pair[1]), pair[2] / 4)
                    produced[pair[1]] = true
                end
                lines[#lines + 1] = line("recycle" .. k, back, { item(name(k), 1) })
                consumed[k] = true
            end
        end
    end
    for k = 1, count do
        if not crafted[k] and pick(2) == 1 then
            lines[#lines + 1] = line("mine" .. k, { item(name(k), 1) }, { item("raw", 1) })
            produced[k] = true
        end
    end
    for c = 1, pick(3) - 1 do
        local a, b = pick(count), pick(count)
        if a ~= b then
            local kept = ({ 1, 1, 0.9 })[pick(3)]
            lines[#lines + 1] = line("catalyse" .. c,
                { item(name(a), kept), item(name(b), 1) }, { item(name(a), 1), item("raw", 1) })
            consumed[a], produced[a], produced[b] = true, true, true
        end
    end
    for k = 1, count do
        if (produced[k] and not consumed[k]) or pick(6) == 1 then
            lines[#lines + 1] = line("use" .. k, { item("goal", 1) }, { item(name(k), 1) })
        end
    end
    return lines, { target("goal") }
end

local RANDOM_SEEDS = 160
local RANDOM_SPAN = 9

---Every atom of one side by brute force: a row set is a support when none of
---its rows is producible while every other row may be imported at will; the
---atoms are the minimal ones. Uses the research module's cone LP on the whole
---matrix, with none of the shipped module's reductions.
---@param problem Problem
---@param sign number
---@return string[][] atoms Each a sorted key list.
---@return string[] rows
local function brute_force_atoms(problem, sign)
    local st = research.structure(problem, sign)
    local m = #st.rows
    local masks = {}
    for mask = 1, 2 ^ m - 1 do masks[mask] = mask end
    local function members(mask)
        local list, bit = {}, 1
        for i = 1, m do
            if mask % (2 * bit) >= bit then list[#list + 1] = i end
            bit = bit * 2
        end
        return list
    end
    table.sort(masks, function(a, b)
        local na, nb = #members(a), #members(b)
        if na ~= nb then return na < nb end
        return a < b
    end)
    local atoms, atom_sets = {}, {}
    for _, mask in ipairs(masks) do
        local list = members(mask)
        local inside = {}
        for _, i in ipairs(list) do inside[i] = true end
        local holds_atom = false
        for _, atom in ipairs(atom_sets) do
            local all_in = true
            for i in pairs(atom) do
                if not inside[i] then
                    all_in = false
                    break
                end
            end
            if all_in then
                holds_atom = true
                break
            end
        end
        if not holds_atom then
            local free = {}
            for i = 1, m do
                if not inside[i] then free[i] = true end
            end
            local producible, certified = research.cone_query(st, free)
            assert(certified, "brute-force oracle could not certify a query")
            local support = true
            for _, i in ipairs(list) do
                if producible[i] then
                    support = false
                    break
                end
            end
            if support then
                atom_sets[#atom_sets + 1] = inside
                local names = {}
                for index, i in ipairs(list) do names[index] = st.rows[i] end
                table.sort(names)
                atoms[#atoms + 1] = names
            end
        end
    end
    return atoms, st.rows
end

local cases = {}

-- ---------------------------------------------------------------------------
-- Hand-built line sets
-- ---------------------------------------------------------------------------

table.insert(cases, {
    name = "a chain fed by a mine has nothing to import and nothing to dump",
    run = function()
        local job, structure = classify({
            line("mine", { item("ore", 1) }, {}),
            line("smelt", { item("plate", 1) }, { item("ore", 1) }),
            line("make", { item("widget", 1) }, { item("plate", 1) }),
        }, { target("widget") })
        assert_list(structure.rows, keys { "ore", "plate" }, "intermediates")
        harness.assert_true(job.done, "job done")
        assert_side(job.sides.import, NOTHING, "import")
        assert_side(job.sides.dump, NOTHING, "dump")
    end,
})

table.insert(cases, {
    name = "a slowly consumed catalyst is essential; what it makes is derived",
    -- breed: 1 C -> 0.9 C + 1 P. No recipe nets C, so C must be imported; P is
    -- not producible from raws either, but it is once C is: importing P is
    -- never structurally needed.
    run = function()
        local job = classify({
            line("breed", { item("C", 0.9), item("P", 1) }, { item("C", 1), item("raw", 1) }),
            line("use", { item("widget", 1) }, { item("P", 1) }),
        }, { target("widget") })
        assert_side(job.sides.import,
            { nonproducible = { "C", "P" }, essential = { "C" }, atoms = { { "C" } } }, "import")
        assert_side(job.sides.dump, NOTHING, "dump")
        local derived = essential_set.derived(job, "import")
        harness.assert_true(derived[key("P")] == true, "P is derived")
        harness.assert_true(derived[key("C")] == nil, "C is not derived")
    end,
})

table.insert(cases, {
    name = "a conserved loop still carries flow: what it hands out is producible",
    -- Barrels circulate (fill / drain conserve them), so neither barrel state
    -- can be net-produced -- one atom holding both. But the loop runs balanced,
    -- so milk IS producible from raws alone. (Treating a merely non-producible
    -- row as dead -- killing drain because `full` is blocked -- gets this wrong;
    -- only a row with no live producer may kill its consumers.)
    run = function()
        local job = classify({
            line("fill", { item("full", 1) }, { item("empty", 1), item("milk-raw", 1) }),
            line("drain", { item("empty", 1), item("milk", 1) }, { item("full", 1) }),
            line("eat", { item("egg", 1) }, { item("milk", 1) }),
        }, { target("egg") })
        local loop = { nonproducible = { "empty", "full" }, essential = { "empty", "full" }, atoms = { { "empty", "full" } } }
        assert_side(job.sides.import, loop, "import")
        -- Conserved both ways: the loop cannot absorb a barrel either.
        assert_side(job.sides.dump, loop, "dump")
    end,
})

table.insert(cases, {
    name = "a lossy recycling loop has two overlapping atoms and a derived product",
    -- make: 3 cable + 1 plate -> 1 circuit; recycle: 1 circuit -> 0.75 cable +
    -- 0.25 plate. A potential needs p_circuit between the value recycling
    -- returns and the value making costs, which works with cable alone or with
    -- plate alone on the other side -- {cable, circuit} and {circuit, plate}.
    -- Importing circuit alone, or cable and plate, starts the loop; gadget
    -- (made from circuit) never needs importing.
    run = function()
        local job = classify({
            line("make", { item("circuit", 1) }, { item("cable", 3), item("plate", 1) }),
            line("recycle", { item("cable", 0.75), item("plate", 0.25) }, { item("circuit", 1) }),
            line("assemble", { item("gadget", 1) }, { item("circuit", 2) }),
            line("use", { item("product", 1) }, { item("gadget", 1) }),
        }, { target("product") })
        assert_side(job.sides.import, {
            nonproducible = { "cable", "circuit", "gadget", "plate" },
            essential = { "cable", "circuit", "plate" },
            atoms = { { "cable", "circuit" }, { "circuit", "plate" } },
        }, "import")
        assert_side(job.sides.dump, NOTHING, "dump")
        assert_list(sorted_keys(essential_set.derived(job, "import")), keys { "gadget" }, "derived")
    end,
})

table.insert(cases, {
    name = "a multiplying loop with no consumer is the dump-side mirror",
    -- breeder nets +1 X and nothing consumes X: it can be made from raws (import
    -- side clean) but never absorbed (dump side: one atom).
    run = function()
        local job = classify({
            line("breeder", { item("X", 2), item("Y", 1) }, { item("X", 1), item("raw", 1) }),
            line("use", { item("product", 1) }, { item("Y", 1) }),
        }, { target("product") })
        assert_side(job.sides.import, NOTHING, "import")
        assert_side(job.sides.dump,
            { nonproducible = { "X" }, essential = { "X" }, atoms = { { "X" } } }, "dump")
    end,
})

table.insert(cases, {
    name = "independent loops are separate components with their own atoms",
    run = function()
        local job = classify({
            line("fill-a", { item("full-a", 1) }, { item("empty-a", 1) }),
            line("drain-a", { item("empty-a", 1), item("goal", 1) }, { item("full-a", 1) }),
            line("fill-b", { item("full-b", 1) }, { item("empty-b", 1) }),
            line("drain-b", { item("empty-b", 1), item("goal", 1) }, { item("full-b", 1) }),
        }, { target("goal") })
        assert_side(job.sides.import, {
            nonproducible = { "empty-a", "empty-b", "full-a", "full-b" },
            essential = { "empty-a", "empty-b", "full-a", "full-b" },
            atoms = { { "empty-a", "full-a" }, { "empty-b", "full-b" } },
        }, "import")
    end,
})

table.insert(cases, {
    name = "sides option classifies one side only",
    run = function()
        local lines = {
            line("breed", { item("C", 0.9), item("P", 1) }, { item("C", 1), item("raw", 1) }),
            line("use", { item("widget", 1) }, { item("P", 1) }),
        }
        local job = classify(lines, { target("widget") }, { sides = { "import" } })
        harness.assert_true(job.sides.import ~= nil and job.sides.dump == nil, "import only")
        job = classify(lines, { target("widget") }, { sides = { "dump" } })
        harness.assert_true(job.sides.import == nil and job.sides.dump ~= nil, "dump only")
    end,
})

-- ---------------------------------------------------------------------------
-- The structure is the cache key
-- ---------------------------------------------------------------------------

table.insert(cases, {
    name = "structure ignores line order and target amounts, and sees every coefficient",
    run = function()
        local function lines_with(yield)
            return {
                line("make", { item("circuit", 1) }, { item("cable", 3), item("plate", 1) }),
                line("recycle", { item("cable", yield), item("plate", 0.25) }, { item("circuit", 1) }),
                line("use", { item("product", 1) }, { item("circuit", 1) }),
            }
        end
        local _, base = build(lines_with(0.75), { target("product") })

        local reversed = lines_with(0.75)
        reversed[1], reversed[3] = reversed[3], reversed[1]
        local _, same_lines = build(reversed, { target("product") })
        harness.assert_true(essential_set.same_structure(base, same_lines), "line order")

        local bigger = target("product")
        bigger.limit_amount_per_second = 250
        local _, same_target = build(lines_with(0.75), { bigger })
        harness.assert_true(essential_set.same_structure(base, same_target), "target amount")

        local _, other_yield = build(lines_with(0.5), { target("product") })
        harness.assert_true(not essential_set.same_structure(base, other_yield), "changed coefficient")

        local more = lines_with(0.75)
        more[#more + 1] = line("mine", { item("plate", 1) }, { item("raw", 1) })
        local _, added = build(more, { target("product") })
        harness.assert_true(not essential_set.same_structure(base, added), "added line")

        -- Every structure array is plain and sorted, so it can live in storage
        -- and be compared after a save/load round trip.
        check_plain(base, "structure")
        harness.assert_true(essential_set.same_structure(base, deep_copy(base)), "copy")
    end,
})

-- ---------------------------------------------------------------------------
-- Random networks
-- ---------------------------------------------------------------------------

table.insert(cases, {
    name = "random networks: identical to the research implementation, both sides",
    run = function()
        local nontrivial = 0
        for seed = 1, RANDOM_SEEDS do
            local lines, constraints = network(seed, RANDOM_SPAN)
            local job = classify(lines, constraints)
            harness.assert_eq(job.stats.uncertified, 0, "seed " .. seed .. " uncertified LPs")
            for _, pair in ipairs { { "import", 1 }, { "dump", -1 } } do
                local side = job.sides[pair[1]]
                local label = "seed " .. seed .. " " .. pair[1]
                local reference = research.classify(constraints, lines, { sign = pair[2] })
                harness.assert_true(reference.complete and reference.uncertified == 0, label .. " reference incomplete")
                assert_list(side.nonproducible, sorted_keys(reference.nonproducible), label .. " non-producible")
                assert_list(side.essential, sorted_keys(reference.essential), label .. " essential")
                harness.assert_true(side.complete and #side.unknown == 0, label .. " complete")
                -- The essential set is the union of the atoms, inside the non-producible set.
                local union, blocked = {}, {}
                for _, k in ipairs(side.nonproducible) do blocked[k] = true end
                for _, atom in ipairs(side.atoms) do
                    for _, k in ipairs(atom) do
                        union[k] = true
                        harness.assert_true(blocked[k], label .. " atom row outside the non-producible set")
                    end
                end
                assert_list(sorted_keys(union), side.essential, label .. " union of atoms")
                if #side.atoms > 0 then nontrivial = nontrivial + 1 end
            end
        end
        -- The generator must keep producing problems worth classifying.
        harness.assert_true(nontrivial >= RANDOM_SEEDS / 4,
            "only " .. nontrivial .. " of " .. 2 * RANDOM_SEEDS .. " sides had atoms")
    end,
})

table.insert(cases, {
    name = "random networks: essential set equals the union of ALL atoms (brute force)",
    run = function()
        local checked = 0
        for seed = 1, RANDOM_SEEDS do
            local lines, constraints = network(seed, RANDOM_SPAN)
            local job, structure, problem = classify(lines, constraints)
            if #structure.rows <= 7 then
                for _, pair in ipairs { { "import", 1 }, { "dump", -1 } } do
                    local side = job.sides[pair[1]]
                    local label = "seed " .. seed .. " " .. pair[1]
                    local atoms = brute_force_atoms(problem, pair[2])
                    local union, is_atom = {}, {}
                    for _, atom in ipairs(atoms) do
                        is_atom[table.concat(atom, " ")] = true
                        for _, k in ipairs(atom) do union[k] = true end
                    end
                    assert_list(side.essential, sorted_keys(union), label .. " essential")
                    -- Every atom the search reports is a true minimal support.
                    for _, atom in ipairs(side.atoms) do
                        harness.assert_true(is_atom[table.concat(atom, " ")],
                            label .. " reported a non-minimal support {" .. table.concat(atom, " ") .. "}")
                    end
                    if #atoms > 0 then checked = checked + 1 end
                end
            end
        end
        harness.assert_true(checked >= 20, "only " .. checked .. " brute-forced sides had atoms")
    end,
})

-- ---------------------------------------------------------------------------
-- The job contract
-- ---------------------------------------------------------------------------

table.insert(cases, {
    name = "sliced runs with a copy between every slice end like the one-shot run",
    run = function()
        local runs = 0
        for seed = 1, RANDOM_SEEDS, 4 do
            local lines, constraints = network(seed, RANDOM_SPAN)
            local _, structure = build(lines, constraints)
            local whole = essential_set.classify(structure)
            check_plain(whole, "finished job")
            -- A slice of 1 stops at every natural boundary; the copy after each
            -- makes that quadratic, so only some networks get it.
            local slices = { 37, math.ceil(whole.work / 5) }
            if seed % 16 == 1 then slices[#slices + 1] = 1 end
            for _, slice in ipairs(slices) do
                local job = essential_set.begin(deep_copy(structure))
                local calls = 0
                while not job.done do
                    local done = essential_set.advance(job, slice)
                    harness.assert_eq(done, job.done, "advance returns job.done")
                    check_plain(job, "job")
                    job = deep_copy(job)
                    calls = calls + 1
                    harness.assert_true(calls <= whole.work + 10, "seed " .. seed .. " sliced run does not end")
                end
                local ok, where = deep_equal(whole, job, "job")
                harness.assert_true(ok, string.format("seed %d slice %d differs at %s", seed, slice, tostring(where)))
                runs = runs + 1
            end
        end
        harness.assert_true(runs > 0, "no sliced runs")
    end,
})

table.insert(cases, {
    name = "advance never overshoots by more than one natural step and stays resumable when done",
    run = function()
        local lines, constraints = network(7, RANDOM_SPAN)
        local _, structure = build(lines, constraints)
        local job = essential_set.begin(structure)
        local before = job.work
        essential_set.advance(job, 1)
        harness.assert_true(job.work > before, "advance made progress")
        while not essential_set.advance(job, 1000) do end
        local work = job.work
        harness.assert_true(essential_set.advance(job, 1000), "advance on a finished job reports done")
        harness.assert_eq(job.work, work, "a finished job does no more work")
        -- The search state is dropped: only the structure, results and counters stay.
        local kept = {
            structure = true, budget = true, work = true, done = true, sides = true, stats = true,
            first_side = true, last_side = true, side = true,
        }
        for field in pairs(job) do
            harness.assert_true(kept[field], "finished job still holds search state: " .. tostring(field))
        end
        for field in pairs(kept) do
            harness.assert_true(job[field] ~= nil, "finished job lost " .. field)
        end
    end,
})

-- ---------------------------------------------------------------------------
-- The budget contract
-- ---------------------------------------------------------------------------

table.insert(cases, {
    name = "an exhausted budget only moves rows into unknown",
    run = function()
        local cut_short = 0
        for seed = 1, RANDOM_SEEDS, 2 do
            local lines, constraints = network(seed, RANDOM_SPAN)
            local _, structure = build(lines, constraints)
            local full = essential_set.classify(structure)
            for _, budget in ipairs { 0, 60, 300, 1500 } do
                local job = essential_set.classify(structure, { budget = budget })
                harness.assert_true(job.done, "job done")
                for _, name in ipairs { "import", "dump" } do
                    local label = string.format("seed %d budget %d %s", seed, budget, name)
                    local side, truth = job.sides[name], full.sides[name]
                    local essential, unknown, true_essential = {}, {}, {}
                    for _, k in ipairs(side.essential) do essential[k] = true end
                    for _, k in ipairs(side.unknown) do unknown[k] = true end
                    for _, k in ipairs(truth.essential) do true_essential[k] = true end
                    harness.assert_eq(side.complete, #side.unknown == 0, label .. " complete flag")
                    -- Nothing is called essential that is not.
                    for k in pairs(essential) do
                        harness.assert_true(true_essential[k], label .. " wrongly essential: " .. k)
                        harness.assert_true(not unknown[k], label .. " both essential and unknown: " .. k)
                    end
                    -- Nothing essential is called derived.
                    local derived = essential_set.derived(job, name)
                    for k in pairs(true_essential) do
                        harness.assert_true(not derived[k], label .. " essential row reported derived: " .. k)
                        harness.assert_true(essential[k] or unknown[k], label .. " essential row lost: " .. k)
                    end
                    -- The non-producible set is never understated.
                    local blocked = {}
                    for _, k in ipairs(side.nonproducible) do blocked[k] = true end
                    for _, k in ipairs(truth.nonproducible) do
                        harness.assert_true(blocked[k], label .. " non-producible row lost: " .. k)
                    end
                    if side.complete then
                        assert_list(side.essential, truth.essential, label .. " complete result")
                        assert_list(side.nonproducible, truth.nonproducible, label .. " complete result (N0)")
                    else
                        cut_short = cut_short + 1
                    end
                end
            end
        end
        harness.assert_true(cut_short >= 20, "only " .. cut_short .. " runs were actually cut short")
    end,
})

return cases
