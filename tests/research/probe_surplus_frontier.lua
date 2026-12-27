---@diagnostic disable: undefined-global
-- Surplus against machines: the same problem solved by the "essential" norm at
-- a ladder of prices for an avoidable surplus, to read off how many machines a
-- plan spends on removing how much surplus, and where.
--
--   lua tests/research/probe_surplus_frontier.lua --out <file.jsonl>
--        ( --dir <dir> | --dump <file> | --bundle <file> [--name "<Solution>"] )...
--        [--corpus <label>] [--shard <i>/<n>] [--ladder <log2,log2,...>]
--        [--flat] [--makeup-follows] [--places <log2>] [--only <file of problem ids>]
--        [--allow <log2> [--allow-costs <cost,cost,...>] [--allow-norms <norm,norm,...>]]
--
--   --ladder   log2 of the waste-dump price of each rung, in the build's cost
--              units per slot unit (shipped: 10, i.e. elastic_cost = 2^10; a
--              machine costs 2^-6, so rung r lets a unit of avoidable surplus
--              out rather than spend more than 2^(r+6) machines on removing
--              it). Default "10,8,6,4,2,0,-2,-4,-6".
--   --flat     price an unavoidable-surplus position like every other one (no
--              dump-side classes). Default: it keeps the shipped price (1), or
--              the rung's price where that is lower.
--   --makeup-follows
--              move the price of loop makeup with the rung, so that a unit of
--              makeup stays worth 64 units of avoidable surplus as shipped.
--              Default: makeup keeps its shipped price (2^16), so a cheaper
--              surplus also means "rather let 64 * 2^(10 - rung) units out
--              than buy one unit of makeup".
--   --places   after the ladder, one more solve per position where the rung
--              <log2> lets an avoidable surplus out: that position alone at
--              the rung's price, every other one at the shipped price ("what
--              does allowing a surplus of just this material do").
--   --allow    after the ladder, the shipped marker Solution.surplus_allowed
--              (manage/pre_solve.lua apply_surplus_allowed) at the shipped
--              prices: the candidates are the materials of which the rung
--              <log2> plan lets out more avoidable surplus than the shipped
--              (rung 10) plan -- what one extra solve would offer a player.
--              One solve with all of them marked per cost of --allow-costs
--              (the price of a marked dump per slot unit; default "1", the
--              shipped value), and one per candidate marked alone at the first
--              cost. --allow-norms repeats the unmarked and the all-marked
--              solve under other norms (default none), with the same
--              candidates. Needs rungs 10 and <log2> in the ladder.
--   --only     a file of problem ids (one per line, "<corpus>/<stem>"): skip
--              every other problem.
--
-- Every solve goes through the shipped pump (manage/pre_solve.forwerd_solve:
-- classification, closed solve, target rescue, "open", paper targets); only
-- the per-material surplus price that reaches create_problem is replaced. The
-- classification is computed once per problem and carried to the next rung.
--
-- One JSON line per problem (tag "problem": its targets, and the materials the
-- placed recipes can make out of what the targets make) and one per solve: the
-- rung, the solver state, machines, and the books as tests/audit reads them
-- (recomputed from machine counts).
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
    io.stderr:write("usage: lua tests/research/probe_surplus_frontier.lua --out <file> (--dir <dir> | --dump <file> | --bundle <file> [--name <Solution>])... [--corpus <label>] [--shard i/n] [--ladder <log2,...>] [--flat] [--makeup-follows] [--places <log2>] [--only <file>]\n")
    os.exit(2)
end

local out_path, corpus, shard_i, shard_n = nil, nil, 1, 1
local ladder = { 10, 8, 6, 4, 2, 0, -2, -4, -6 }
local flat, makeup_follows, places_rung, only = false, false, nil, nil
local allow_rung, allow_costs, allow_norms = nil, { 1 }, {}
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
        elseif a == "--ladder" then
            ladder = {}
            for item in value():gmatch("[^,]+") do ladder[#ladder + 1] = assert(tonumber(item), "bad rung " .. item) end
        elseif a == "--flat" then
            flat = true
        elseif a == "--makeup-follows" then
            makeup_follows = true
        elseif a == "--allow" then
            allow_rung = assert(tonumber(value()), "--allow wants a log2")
        elseif a == "--allow-costs" then
            allow_costs = {}
            for item in value():gmatch("[^,]+") do allow_costs[#allow_costs + 1] = assert(tonumber(item), "bad cost " .. item) end
        elseif a == "--allow-norms" then
            for item in value():gmatch("[^,]+") do allow_norms[#allow_norms + 1] = item end
        elseif a == "--places" then
            places_rung = assert(tonumber(value()), "--places wants a log2")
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
        elseif a == "--bundle" then
            local path = value()
            local names
            if arg[i + 1] == "--name" then
                i = i + 1
                names = { value() }
            else
                names = A.bundle_names(path)
            end
            for _, name in ipairs(names) do
                loaders[#loaders + 1] = function() return A.load_bundle(path, name) end
            end
        else
            usage("unknown argument " .. a)
        end
        i = i + 1
    end
end
if not out_path or #loaders == 0 then usage() end

-- ---- the price that reaches the build ---------------------------------------

-- Per-material multiplier on the surplus_sink class base (elastic_cost), set
-- per solve. nil leaves the shipped overrides alone.
---@type (fun(key: string, shipped: number?): number)?
local surplus_price = nil

-- Factor on the shipped price of loop makeup (a row the classification did
-- not mark as derived), set per solve. nil leaves it alone.
---@type number?
local makeup_factor = nil

local shipped_create = create_problem.create_problem
create_problem.create_problem = function(name, constraints, lines, x, options)
    if surplus_price and options and options.surplus_cost_overrides then
        local shipped = options.surplus_cost_overrides
        local price = surplus_price
        local patched = {}
        for key, value in pairs(options) do patched[key] = value end
        patched.surplus_cost_overrides = setmetatable({}, {
            __index = function(_, key) return price(key, shipped[key]) end,
        })
        local factor, shortage, closed = makeup_factor, options.shortage_cost_overrides, options.hatch_exclude or {}
        if factor and shortage then
            -- A derived import has no hatch in the closed build, and its
            -- reopening price is not this probe's subject: only rows that are
            -- makeup positions move. The classification kept on the solution
            -- (EssentialState.derived) is not reachable from here, so a row
            -- counts as makeup by its shipped multiplier (2^6).
            local moved = {}
            for key, mult in pairs(shortage) do moved[key] = (mult == 2 ^ 6 and not closed[key]) and mult * factor or mult end
            patched.shortage_cost_overrides = moved
        end
        options = patched
    end
    return shipped_create(name, constraints, lines, x, options)
end

---One run of the shipped pump.
---@param prob AuditProblem
---@param classification table? solution.essential of an earlier run of the same problem.
---@param norm string? Default "essential".
---@param allowed TypedName[]? Solution.surplus_allowed.
---@return AuditPlan plan
---@return table? classification
local function solve(prob, classification, norm, allowed)
    local solution = {
        name = "frontier", constraints = prob.constraints, production_lines = {},
        solver_state = "ready", solver_norm = norm or "essential", surplus_allowed = allowed,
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
    if not ok then return { name = "essential", state = "errored", x = {}, error = tostring(err) }, solution.essential end
    local vars = solution.raw_variables
    return { name = "essential", state = tostring(solution.solver_state), x = (vars and vars.x) or {} }, solution.essential
end

-- ---- reading a plan ------------------------------------------------------------

local function round(value)
    if value ~= value or value == math.huge or value == -math.huge then return nil end
    return tonumber(string.format("%.6g", value))
end

---@param prob AuditProblem
---@param structure AuditStructure
---@param plan AuditPlan
---@return table record
local function read(prob, structure, plan)
    local ledger = A.ledger(prob, plan.x)
    local weight = ledger.slot_weight
    local record = {
        state = plan.state, error = plan.error,
        machines = round(ledger.machines), running = ledger.running, busiest = round(ledger.max_machines),
        import = round(A.import_units(ledger)), waste = round(A.surplus_units(ledger, structure)),
    }
    local unavoidable, exports = 0, {}
    for _, m in ipairs(A.imbalances(ledger, "export")) do
        local units = m.net / (weight[m.key] or 1)
        if structure.discard[m.key] then unavoidable = unavoidable + units end
        exports[#exports + 1] = { key = m.key, units = round(units), unavoidable = structure.discard[m.key] and true or nil }
    end
    record.unavoidable = round(unavoidable)
    record.exports = json.array(exports)
    local imports = {}
    for _, m in ipairs(A.imbalances(ledger, "import")) do
        imports[#imports + 1] = { key = m.key, units = round(-m.net / (weight[m.key] or 1)) }
    end
    record.imports = json.array(imports)
    local raw, pure = 0, 0
    for _, m in ipairs(A.boundary(ledger, "input")) do raw = raw - m.net / (weight[m.key] or 1) end
    for _, m in ipairs(A.boundary(ledger, "output")) do pure = pure + m.net / (weight[m.key] or 1) end
    record.raw, record.pure = round(raw), round(pure)
    local met, targets = 0, 0
    for _, target in ipairs(ledger.targets) do
        targets = targets + 1
        if target.status == "met" then met = met + 1 end
    end
    record.targets, record.targets_met = targets, met
    -- The three busiest recipes, to see what a plan grew.
    local rows = {}
    for _, row in ipairs(ledger.rows) do
        if not row.idle then rows[#rows + 1] = row end
    end
    table.sort(rows, function(a, b)
        if a.machines ~= b.machines then return a.machines > b.machines end
        return a.key < b.key
    end)
    local top = {}
    for i = 1, math.min(3, #rows) do top[i] = { key = rows[i].key, machines = round(rows[i].machines) } end
    record.top = json.array(top)
    return record
end

---Where the targets sit in the recipe set: what was asked, and every material
---the placed recipes can make out of a target's own material (a material
---target) or products (a recipe target), directly or through other recipes --
---the materials a plan lets out when it does not work the target's output on.
---@param prob AuditProblem
---@return table record
---@return table<string, table> typed_of Material key -> its typed name, for every material of the ledger.
local function placement(prob)
    local ledger = A.ledger(prob, {})
    local outputs = {} -- recipe key -> material keys it makes
    for key, m in pairs(ledger.materials) do
        for _, maker in ipairs(m.makers) do
            local list = outputs[maker.row.key] or {}
            outputs[maker.row.key] = list
            list[#list + 1] = key
        end
    end
    local fed, queue, targets = {}, {}, {}
    local function feed(key)
        if not fed[key] and ledger.materials[key] then
            fed[key] = true
            queue[#queue + 1] = key
        end
    end
    for _, target in ipairs(ledger.targets) do
        targets[#targets + 1] = { kind = target.kind, role = target.role, limit = target.limit_type, required = round(target.required), key = target.constraint_key }
        if target.kind == "recipe" then
            for _, key in ipairs(outputs[target.key] or {}) do feed(key) end
        else
            local keys = {}
            for key in pairs(target.keys or {}) do keys[#keys + 1] = key end
            table.sort(keys)
            for _, key in ipairs(keys) do feed(key) end
        end
    end
    local head = 1
    while head <= #queue do
        local m = ledger.materials[queue[head]]
        head = head + 1
        for _, user in ipairs(m.users) do
            for _, key in ipairs(outputs[user.row.key] or {}) do feed(key) end
        end
    end
    table.sort(queue)
    local typed = {}
    for key, m in pairs(ledger.materials) do typed[key] = m.typed end
    return { tag = "problem", id = prob.id, corpus = prob.corpus, group = prob.group, targets = json.array(targets), fed = json.array(queue), recipes = #ledger.rows }, typed
end

-- ---- main ----------------------------------------------------------------------

local out = assert(io.open(out_path, "w"))
for index, load in ipairs(loaders) do
    if (index - 1) % shard_n == shard_i - 1 then
        local prob = load()
        if not only or only[prob.id] then
            local ok, structure = pcall(A.structure, prob)
            if not ok then
                out:write(json.encode({ id = prob.id, error = "structure: " .. tostring(structure) }), "\n")
            else
                local head, typed_of = placement(prob)
                out:write(json.encode(head), "\n")
                local classification = nil
                local function run(tag, rung, price, place, norm, allowed)
                    surplus_price = price
                    makeup_factor = (price and makeup_follows) and (2 ^ rung / create_problem.elastic_cost) or nil
                    local started = os.clock()
                    local plan
                    if norm and norm ~= "essential" then
                        plan = solve(prob, nil, norm, allowed)
                    else
                        plan, classification = solve(prob, classification, nil, allowed)
                    end
                    surplus_price, makeup_factor = nil, nil
                    local record = read(prob, structure, plan)
                    record.id, record.corpus, record.group = prob.id, prob.corpus, prob.group
                    record.tag, record.rung, record.place = tag, rung, place
                    record.seconds = round(os.clock() - started)
                    out:write(json.encode(record), "\n")
                    out:flush()
                    return record
                end
                local at_rung = {}
                for _, rung in ipairs(ladder) do
                    local mult = 2 ^ rung / create_problem.elastic_cost
                    at_rung[rung] = run((flat and "flat" or "ladder") .. (makeup_follows and "+makeup" or ""), rung, function(_, shipped)
                        if flat then return mult end
                        -- An unavoidable-surplus position never costs more than a waste one.
                        if shipped then return math.min(shipped, mult) end
                        return mult
                    end)
                end
                if allow_rung and at_rung[allow_rung] and at_rung[10] then
                    -- What one extra solve offers: the materials the cheaper
                    -- plan lets out more of than the shipped plan does.
                    local shipped_units, candidates = {}, {}
                    for _, export in ipairs(at_rung[10].exports) do shipped_units[export.key] = export.units end
                    for _, export in ipairs(at_rung[allow_rung].exports) do
                        if not export.unavoidable and typed_of[export.key]
                            and export.units > (shipped_units[export.key] or 0) * 1.01 + 1e-9 then
                            candidates[#candidates + 1] = export.key
                        end
                    end
                    table.sort(candidates)
                    if #candidates > 0 then
                        local all = {}
                        for i, key in ipairs(candidates) do all[i] = typed_of[key] end
                        local shipped_costs = {}
                        for norm, cost in pairs(pre_solve.surplus_allowance) do shipped_costs[norm] = cost end
                        local function set_cost(cost)
                            for norm in pairs(shipped_costs) do pre_solve.surplus_allowance[norm] = cost end
                        end
                        for _, cost in ipairs(allow_costs) do
                            set_cost(cost)
                            run("allow-all", cost, nil, table.concat(candidates, " "), nil, all)
                        end
                        set_cost(allow_costs[1])
                        if #candidates > 1 then
                            for _, key in ipairs(candidates) do
                                run("allow-one", allow_costs[1], nil, key, nil, { typed_of[key] })
                            end
                        end
                        for _, norm in ipairs(allow_norms) do
                            run("base:" .. norm, allow_costs[1], nil, nil, norm, nil)
                            run("allow-all:" .. norm, allow_costs[1], nil, table.concat(candidates, " "), norm, all)
                        end
                        for norm, cost in pairs(shipped_costs) do pre_solve.surplus_allowance[norm] = cost end
                    end
                end
                if places_rung and at_rung[places_rung] then
                    local mult = 2 ^ places_rung / create_problem.elastic_cost
                    for _, export in ipairs(at_rung[places_rung].exports) do
                        if not export.unavoidable then
                            run("place", places_rung, function(key, shipped)
                                if shipped then return shipped end
                                return key == export.key and mult or 1
                            end, export.key)
                        end
                    end
                end
            end
        end
    end
end
out:close()
