-- How an audit sheet prints its numbers, and the numbers a reader takes from
-- the print. See tests/audit/README.md.
--
-- The thresholds of tests/audit/RUBRIC.md are applied by two readers. The
-- reviewer has the printed sheet and nothing else; tests/audit/triage.lua has
-- the facts record at full precision. A book cut by 19.98% prints as "-20.0%",
-- and a triage that compared the unrounded number would part with the reviewer
-- on every sheet where the rounding lands on a threshold. So the formats live
-- here: tests/audit/sheet.lua prints with them, and the triage compares the
-- numbers they show.

local M = {}

---A quantity as the sheet prints it: four significant digits, one decimal from
---100 on, three digits from a million on and under a thousandth.
---@param v number
---@return string
function M.num(v)
    if v == 0 then return "0" end
    local a = math.abs(v)
    if a >= 1e6 or a < 1e-3 then return string.format("%.3g", v) end
    if a >= 100 then return string.format("%.1f", v) end
    return string.format("%.4g", v)
end

---"x12" style factor of a over b, for a reader who should not have to divide.
---@param a number
---@param b number
---@return string "-" when either is not positive.
function M.times(a, b)
    if b <= 0 or a <= 0 then return "-" end
    local r = a / b
    if r >= 1000 then return string.format("x%.0f", r) end
    if r >= 10 then return string.format("x%.1f", r) end
    if r >= 0.1 then return string.format("x%.2f", r) end
    return string.format("x%.2g", r)
end

---"-37.0%" style change from one amount to another.
---@param from number
---@param to number
---@return string "new", "gone", "unchanged" or a signed percentage.
function M.change(from, to)
    if from <= 0 then return "new" end
    if to <= 0 then return "gone" end
    local p = 100 * (to - from) / from
    if math.abs(p) < 0.05 then return "unchanged" end
    return string.format("%+.1f%%", p)
end

---A difference with its sign ("+0.33", "-11.31", "0").
---@param v number
---@return string
function M.signed(v)
    if math.abs(v) < 5e-7 then return "0" end
    return (v > 0 and "+" or "") .. M.num(v)
end

---The number a reader takes from M.num.
---@param v number
---@return number
function M.shown(v)
    return tonumber(M.num(v)) --[[@as number]]
end

---The K a reader takes from M.times ("xK").
---@param a number
---@param b number
---@return number? nil where no factor is printed.
function M.factor(a, b)
    local text = M.times(a, b)
    if text == "-" then return nil end
    return tonumber(text:sub(2))
end

---The percentage a reader takes from M.change: -100 for "gone", 0 for
---"unchanged".
---@param from number
---@param to number
---@return number? nil for "new" (there is nothing to take a share of).
function M.percent(from, to)
    local text = M.change(from, to)
    if text == "new" then return nil end
    if text == "gone" then return -100 end
    if text == "unchanged" then return 0 end
    return tonumber(text:sub(1, -2))
end

return M
