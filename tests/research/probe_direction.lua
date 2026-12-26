---@diagnostic disable: undefined-global
-- Which way the objective pushes a recipe: read off the shadow prices of the
-- "essential" plan, and held against what the plan does when the push is taken
-- away. See docs/research/objective-direction.md.
--
--   lua tests/research/probe_direction.lua --out <file.jsonl>
--        ( --dir <dir> | --dump <file> | --list <file of "<corpus>\t<path>"> )...
--        [--corpus <label>] [--shard <i>/<n>] [--only <file of problem ids>]
--        [--rungs <log2,log2,...>]
--
--   --rungs   after the shipped solve, one more run of the pump per rung with
--             the price of an avoidable surplus set to 2^rung (shipped: 10), as
--             tests/research/probe_surplus_frontier.lua does it. Default "0,-6":
--             a unit of avoidable surplus worth 64 machines, and one machine.
--
-- The reading. A recipe that runs in an optimal plan breaks even at the plan's
-- shadow prices y (the solver's dual variables, one per material row):
--     its own cost + what its ingredients are worth + the by-products nobody wants
--   = what its products are worth + what it is paid for taking a glut away
-- The right-hand side is what pushes the recipe UP. It has three parts:
--   target    the dual of a target row its product counts towards
--   demand    a product with a positive price (some other recipe needs it)
--   disposal  an ingredient with a negative price (the plan pays to be rid of
--             it: the alternative is a priced surplus)
-- "demand" is passed on: a product is wanted for what its users are pushed by,
-- so each recipe's share is followed down the chain until it ends at a target
-- or at a disposal (`pushed`: 0 = all of it ends at targets, 1 = all at
-- disposals). `local` is the share before following the chain.
-- Run from the repo root.

require "tests/headless_env"

local fs_log = require "fs_log"
local json = require "manage/json"
local create_problem = require "solver/create_problem"
local pre_solve = require "manage/pre_solve"
local A = require "tests/audit/audit_lib"

fs_log.set_sink(function() end)

local function usage(message)
    if message then io.stderr:write(message, "\n") end
    io.stderr:write("usage: lua tests/research/probe_direction.lua --out <file> (--dir <dir> | --dump <file> | --list <file>)... [--corpus <label>] [--shard i/n] [--only <file>] [--rungs <log2,...>]\n")
    os.exit(2)
end

local out_path, corpus, shard_i, shard_n, only = nil, nil, 1, 1, nil
local rungs = { 0, -6 }
---@type (fun(): AuditProblem)[]
local loaders = {}

do
    local i = 1
    local function value()
        i = i + 1
        return arg[i] or usage("missing value for " .. arg[i - 1])
    end
    while i <= #arg do
        local a = arg[i]
        if a == "--out" then
            out_path = value()
        elseif a == "--corpus" then
            corpus = value()
        elseif a == "--shard" then
            local si, sn = value():match("^(%d+)/(%d+)$")
            if not si then usage("--shard wants i/n") end
            shard_i, shard_n = tonumber(si), tonumber(sn)
        elseif a == "--rungs" then
            rungs = {}
            for item in value():gmatch("[^,]+") do rungs[#rungs + 1] = assert(tonumber(item), "bad rung " .. item) end
        elseif a == "--only" then
            only = {}
            for line in io.lines(value()) do
                local id = line:match("^%s*(%S+)")
                if id then only[id] = true end
            end
        elseif a == "--dump" then
            local path, label = value(), corpus
            loaders[#loaders + 1] = function() return A.load_dump(path, label) end
        elseif a == "--dir" then
            local dir, label = value(), corpus
            for _, path in ipairs(A.list_files(dir, "%.lua$")) do
                loaders[#loaders + 1] = function() return A.load_dump(path, label) end
            end
        elseif a == "--list" then
            for line in io.lines(value()) do
                local label, path = line:match("^([^\t]+)\t(.+)$")
                if label then loaders[#loaders + 1] = function() return A.load_dump(path, label) end end
            end
        else
            usage("unknown argument " .. a)
        end
        i = i + 1
    end
end
if not out_path or #loaders == 0 then usage() end

-- ---- the price that reaches the build (as in probe_surplus_frontier.lua) -----

---@type (fun(key: string, shipped: number?): number)?
local surplus_price = nil
local shipped_create = create_problem.create_problem
create_problem.create_problem = function(name, constraints, lines, x, options)
    if surplus_price and options and options.surplus_cost_overrides then
        local shipped, price = options.surplus_cost_overrides, surplus_price
        local patched = {}
        for key, value in pairs(options) do patched[key] = value end
        patched.surplus_cost_overrides = setmetatable({}, {
            __index = function(_, key) return price(key, shipped[key]) end,
        })
        options = patched
    end
    return shipped_create(name, constraints, lines, x, options)
end

---One run of the shipped pump.
---@param prob AuditProblem
---@param classification table? solution.essential of an earlier run of the same problem.
---@return AuditPlan plan
---@return table solution
local function solve(prob, classification)
    local solution = {
        name = "direction", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = "essential",
    }
    if classification then
        solution.essential = {
            structure = classification.structure, sides = classification.sides, work = classification.work,
            shortage = classification.shortage, surplus = classification.surplus, derived = classification.derived,
        }
    end
    local saved = pre_solve.to_normalized_production_lines
    pre_solve.to_normalized_production_lines = function() return prob.lines end
    local steps = 0
    local ok, err = pcall(function()
        while solution.solver_state == "ready" or solution.solver_state == "calculating" do
            pre_solve.forwerd_solve({ research_bonuses = nil }, solution)
            steps = steps + 1
            if steps > 60000 then error("livelock") end
        end
    end)
    pre_solve.to_normalized_production_lines = saved
    if not ok then return { name = "essential", state = "errored", x = {}, error = tostring(err) }, solution end
    local vars = solution.raw_variables
    return { name = "essential", state = tostring(solution.solver_state), x = (vars and vars.x) or {} }, solution
end

local function round(value)
    if value == nil or value ~= value or value == math.huge or value == -math.huge then return nil end
    return tonumber(string.format("%.6g", value))
end

-- ---- the reading ---------------------------------------------------------------

-- A force below this share of the recipe's own cost is the solver's noise.
local FORCE_FLOOR = 1e-4
-- A recipe runs when it has this many machines (bridges: this flow).
local RUNS = 1e-9

---@param prob AuditProblem
---@param problem Problem The last build the pump solved.
---@param vars PackedVariables
---@param ledger AuditLedger
---@return table reading
local function direction(prob, problem, vars, ledger)
    local x, y = vars.x, {}
    for key, value in pairs(vars.y) do y[key] = value end
    -- The pump folds a row whose only escape is a column singleton into the one
    -- recipe on it (solver/substitution.lua) and solves without the row. Its
    -- dual is the escape's price: the escape is the row's only slack.
    for key, primal in pairs(problem.primals) do
        if primal.kind == "final_sink" or primal.kind == "initial_source" or primal.kind == "shortage_source" then
            local row, coefficient, count = nil, nil, 0
            -- A term on a row that was never declared is not in the matrix.
            for dual, c in pairs(problem.subject_terms[key] or {}) do
                if problem.duals[dual] then row, coefficient, count = dual, c, count + 1 end
            end
            if count == 1 and y[row] == nil then y[row] = primal.cost / coefficient end
        end
    end

    local is_material = {}
    for key in pairs(ledger.materials) do is_material[key] = true end
    -- A target material is in glut because the target says so (a consumption
    -- target; a production target met at a makeup position): taking it away is
    -- what was asked, not a surplus the plan chose to work off.
    local is_target = {}
    for _, target in ipairs(ledger.targets) do
        for key in pairs(target.keys or {}) do is_target[key] = true end
    end

    -- Per running column: the forces, in units of cost per machine and second.
    local columns, by_key = {}, {}
    local keys = {}
    for key, primal in pairs(problem.primals) do
        if (primal.kind == "recipe" or primal.kind == "bridge") and (x[key] or 0) > RUNS then keys[#keys + 1] = key end
    end
    table.sort(keys)
    local missing = 0
    for _, key in ipairs(keys) do
        local primal = problem.primals[key]
        local column = {
            key = key, x = x[key], cost = primal.cost, bridge = primal.kind == "bridge",
            target = 0, disposal = 0, demand = {}, demand_sum = 0, inputs = 0, byproducts = 0, held = 0, uses = {},
        }
        local floor = FORCE_FLOOR * math.max(primal.cost, 2 ^ -20)
        local dot = 0
        for row, coefficient in pairs(problem.subject_terms[key] or {}) do
            local price = y[row]
            if price == nil then
                if problem.duals[row] then
                    missing = missing + 1
                    if os.getenv("FS_DIRECTION_DEBUG") then io.stderr:write("no dual: ", row, " in ", key, "\n") end
                end
                price = 0
            end
            local force = price * coefficient
            dot = dot + force
            if is_material[row] then
                if coefficient < 0 then column.uses[row] = -coefficient * column.x end
                if force > floor then
                    if coefficient > 0 then
                        column.demand[row] = force
                        column.demand_sum = column.demand_sum + force
                    elseif is_target[row] then
                        column.target = column.target + force
                    else
                        column.disposal = column.disposal + force
                    end
                elseif force < -floor then
                    if coefficient > 0 then column.byproducts = column.byproducts - force
                    else column.inputs = column.inputs - force end
                end
            elseif force > floor then
                column.target = column.target + force
            elseif force < -floor then
                column.held = column.held - force
            end
        end
        column.up = column.target + column.disposal + column.demand_sum
        column.reduced = primal.cost - dot
        column["local"] = column.up > 0 and column.disposal / column.up or 0
        columns[#columns + 1] = column
        by_key[key] = column
    end

    -- Follow the demand down the chain. A material is wanted by its users in
    -- proportion to what they use of it.
    local users = {}
    for _, column in ipairs(columns) do
        for row, amount in pairs(column.uses) do
            local list = users[row] or { total = 0 }
            users[row] = list
            list[#list + 1] = { column = column, amount = amount }
            list.total = list.total + amount
        end
    end
    for _, column in ipairs(columns) do column.pushed = column["local"] end
    for _ = 1, 400 do
        local moved = 0
        for _, column in ipairs(columns) do
            if column.up > 0 then
                local sum = column.disposal
                for row, force in pairs(column.demand) do
                    local list, share = users[row], 0
                    if list and list.total > 0 then
                        for _, user in ipairs(list) do share = share + user.amount / list.total * user.column.pushed end
                    end
                    sum = sum + force * share
                end
                local pushed = sum / column.up
                moved = math.max(moved, math.abs(pushed - column.pushed))
                column.pushed = pushed
            end
        end
        if moved < 1e-9 then break end
    end

    -- The deepest glut a running recipe takes in, as the price of the surplus
    -- it stands for, in machines per slot unit and second.
    local weights = ledger.slot_weight
    local glut, glut_key = 0, nil
    local machine_cost = create_problem.recipe_epsilon or 2 ^ -6
    for _, column in ipairs(columns) do
        for row in pairs(column.uses) do
            local price = y[row] or 0
            local machines = -price * (weights[row] or 1) / machine_cost
            if machines > glut then glut, glut_key = machines, row end
        end
    end

    return { columns = by_key, missing = missing, glut = glut, glut_key = glut_key }
end

-- ---- main ----------------------------------------------------------------------

local out = assert(io.open(out_path, "w"))
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local prob = load()
        if not only or only[prob.id] then
            local started = os.clock()
            local ok, structure = pcall(A.structure, prob)
            if not ok then
                out:write(json.encode({ id = prob.id, error = "structure: " .. tostring(structure) }), "\n")
            else
                local plan, solution = solve(prob, nil)
                local record = { id = prob.id, corpus = prob.corpus, group = prob.group, state = plan.state, error = plan.error }
                local ledger = A.ledger(prob, plan.x, structure)
                record.machines = round(ledger.machines)
                record.import = round(A.import_units(ledger))
                record.waste = round(A.surplus_units(ledger, structure))
                local met = true
                for _, target in ipairs(ledger.targets) do
                    if target.status ~= "met" then met = false end
                end
                record.targets_met = met
                if plan.state == "finished" and solution.problem and solution.raw_variables then
                    local reading = direction(prob, solution.problem, solution.raw_variables, ledger)
                    record.missing_duals = reading.missing
                    record.glut = round(reading.glut)
                    record.glut_key = reading.glut_key

                    local trim = A.plan_trim(prob, ledger)
                    local trim_ledger = A.ledger(prob, trim.x, structure)
                    local trimmed = A.trimmed(ledger, trim_ledger, trim, structure)
                    record.trim_state, record.trim_verdict, record.trim_closed = trim.state, trimmed.verdict, trim.closed
                    local usable = trimmed.verdict == "fewer" or trimmed.verdict == "same"
                    if usable then record.trim_machines = round(trim_ledger.machines) end
                    local trim_of = {}
                    for _, row in ipairs(trim_ledger.rows) do trim_of[row.key] = row.machines end

                    -- Machine-weighted shares, and the busiest recipes.
                    local total, pushed, near, target_only = 0, 0, 0, 0
                    local rows = {}
                    for _, row in ipairs(ledger.rows) do
                        local column = reading.columns[row.key]
                        if row.machines > RUNS and column and not row.bridge then
                            total = total + row.machines
                            pushed = pushed + row.machines * column.pushed
                            near = near + row.machines * column["local"]
                            rows[#rows + 1] = row
                        end
                    end
                    record.read_machines = round(total)
                    record.pushed = total > 0 and round(pushed / total) or nil
                    record["local"] = total > 0 and round(near / total) or nil
                    table.sort(rows, function(a, b)
                        if a.machines ~= b.machines then return a.machines > b.machines end
                        return a.key < b.key
                    end)
                    local top, covered = {}, 0
                    for i = 1, math.min(8, #rows) do
                        local row, column = rows[i], reading.columns[rows[i].key]
                        top[i] = {
                            key = row.key, machines = round(row.machines),
                            trim = usable and round(trim_of[row.key] or 0) or nil,
                            pushed = round(column.pushed), ["local"] = round(column["local"]),
                            target = round(column.target / column.cost), demand = round(column.demand_sum / column.cost),
                            disposal = round(column.disposal / column.cost), inputs = round(column.inputs / column.cost),
                            byproducts = round(column.byproducts / column.cost), reduced = round(column.reduced / column.cost),
                        }
                        covered = covered + row.machines
                        if covered >= 0.9 * total and i >= 3 then break end
                    end
                    record.top = json.array(top)

                    -- The push taken away: the pump again with a cheap surplus.
                    local classification = solution.essential
                    local cheap = {}
                    for _, rung in ipairs(rungs) do
                        local mult = 2 ^ rung / create_problem.elastic_cost
                        surplus_price = function(_, shipped)
                            if shipped then return math.min(shipped, mult) end
                            return mult
                        end
                        local other = solve(prob, classification)
                        surplus_price = nil
                        local other_ledger = A.ledger(prob, other.x, structure)
                        local other_met = true
                        for _, target in ipairs(other_ledger.targets) do
                            if target.status ~= "met" then other_met = false end
                        end
                        local per = {}
                        for i, entry in ipairs(top) do
                            for _, row in ipairs(other_ledger.rows) do
                                if row.key == entry.key then per[i] = round(row.machines) end
                            end
                            per[i] = per[i] or 0
                        end
                        cheap[#cheap + 1] = {
                            rung = rung, state = other.state, machines = round(other_ledger.machines),
                            import = round(A.import_units(other_ledger)), waste = round(A.surplus_units(other_ledger, structure)),
                            targets_met = other_met, top = json.array(per),
                        }
                    end
                    record.cheap = json.array(cheap)
                end
                record.seconds = round(os.clock() - started)
                out:write(json.encode(record), "\n")
                out:flush()
            end
        end
    end
end
out:close()
