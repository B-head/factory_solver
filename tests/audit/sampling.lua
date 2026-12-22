-- Drawing audit sheets at random, reproducibly, and what such a sample says
-- about the sheets nobody read. Pure functions: tests/audit/make_sample.lua
-- draws with them, tests/audit/aggregate.lua reports with them.

local M = {}

-- The layers of a sample, in the order a sheet is tried against them
-- (tests/audit/make_sample.lua says what each one holds).
M.LAYERS = { "always", "changed", "flagged", "ok_differs", "ok_same" }
-- The bounds the tools quote hold with this much risk of being too low.
M.RISK = 0.05

---The group of a sheet's problem: its corpus and, for an explorer dump, the
---configuration that generated it -- the unit in which trouble comes and goes.
---Sheets written before make_sheets.lua recorded either fall into one group.
---@param facts table A facts record (tests/audit/sheet.lua M.facts).
---@return string corpus
---@return string group
function M.group_of(facts)
    local corpus = type(facts.corpus) == "string" and facts.corpus or "(no corpus)"
    return corpus, type(facts.group) == "string" and (corpus .. "/" .. facts.group) or corpus
end

---A stream of numbers in [0, 1) that is the same on every Lua these tools run
---on (math.random is not: each version ships its own generator). Park and
---Miller's "minimal standard" generator; its products stay below 2^53, so plain
---doubles compute it exactly.
---@param seed integer
---@return fun(): number
function M.generator(seed)
    local state = seed % 2147483646 + 1
    local function next_number()
        state = (state * 16807) % 2147483647
        return (state - 1) / 2147483646
    end
    -- The first numbers of neighbouring seeds are neighbours too.
    for _ = 1, 16 do next_number() end
    return next_number
end

---Split what a layer may draw among its strata, as whole numbers: up to
---`minimum` sheets each first (all of a stratum that has fewer), then one sheet
---at a time to the stratum furthest behind its share, the share being weight x
---sheets (Sainte-Lague's divisor rule). The total is raised to what the minimums
---take and lowered to the sheets there are; a total of 0 switches the layer off.
---
---The sheets are handed out in an order that does not depend on the total, so a
---larger total never takes a sheet away from a stratum.
---@param strata { name: string, sheets: integer, weight: number }[] Weights are positive.
---@param total integer
---@param minimum integer
---@return table<string, integer> drawn Per stratum name.
function M.allocate(strata, total, minimum)
    local drawn, capacity, given = {}, 0, 0
    for _, stratum in ipairs(strata) do
        drawn[stratum.name] = 0
        capacity = capacity + stratum.sheets
    end
    if total <= 0 then return drawn end
    for _, stratum in ipairs(strata) do
        drawn[stratum.name] = math.min(stratum.sheets, minimum)
        given = given + drawn[stratum.name]
    end
    total = math.min(total, capacity)
    while given < total do
        local best, best_priority
        for _, stratum in ipairs(strata) do
            local have = drawn[stratum.name]
            if have < stratum.sheets then
                local priority = stratum.weight * stratum.sheets / (2 * have + 1)
                if not best or priority > best_priority or (priority == best_priority and stratum.name < best.name) then
                    best, best_priority = stratum, priority
                end
            end
        end
        drawn[best.name] = drawn[best.name] + 1
        given = given + 1
    end
    return drawn
end

---How many sheets of a layer can differ from what was found, when the sheets
---read are a simple random sample of each stratum and none of them differed:
---the largest number for which finding none still has a chance of at least
---`risk`.
---
---The chance of reading no differing sheet is the product over the strata of
---C(sheets - differing, read) / C(sheets, read). One more differing sheet in a
---stratum multiplies it by (sheets - read - d) / (sheets - d), a factor that
---shrinks as d grows, so taking the largest factor every time is the worst case
---over where the differing sheets sit. A stratum nobody read counts in full.
---@param strata { sheets: integer, read: integer }[]
---@param risk number e.g. 0.05 for a 95% bound.
---@return integer
function M.clean_bound(strata, risk)
    local placed, count, log_chance, limit = {}, 0, 0, math.log(risk)
    while true do
        local best, best_factor
        for i, stratum in ipairs(strata) do
            local d = placed[i] or 0
            if d < stratum.sheets - stratum.read then
                local factor = (stratum.sheets - stratum.read - d) / (stratum.sheets - d)
                if not best_factor or factor > best_factor then best, best_factor = i, factor end
            end
        end
        if not best then break end
        log_chance = log_chance + math.log(best_factor)
        if log_chance < limit then break end
        placed[best] = (placed[best] or 0) + 1
        count = count + 1
    end
    return count
end

return M
