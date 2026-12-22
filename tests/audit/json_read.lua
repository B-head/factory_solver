-- A small JSON reader for the audit tools (manage/json.lua only writes).
-- Reads what the audit itself writes (facts lines) and what a reviewer model
-- writes (verdict lines); it is not a validating parser.

local M = {}

---The value JSON `null` decodes to (a table field cannot hold nil).
M.null = setmetatable({}, { __tostring = function() return "null" end })

local ESCAPES = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

---@param code integer A Unicode code point.
---@return string UTF-8 bytes.
local function utf8(code)
    if code < 0x80 then return string.char(code) end
    if code < 0x800 then return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40) end
    if code < 0x10000 then
        return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

---@param text string
---@param pos integer
---@return integer
local function skip(text, pos)
    return (text:find("[^ \t\r\n]", pos)) or (#text + 1)
end

local value

---@param text string
---@param pos integer Position of the opening quote.
---@return string, integer
local function string_at(text, pos)
    local parts = {}
    local i = pos + 1
    while true do
        local stop = text:find('["\\]', i)
        if not stop then error("unterminated string at " .. pos, 0) end
        parts[#parts + 1] = text:sub(i, stop - 1)
        if text:sub(stop, stop) == '"' then return table.concat(parts), stop + 1 end
        local escape = text:sub(stop + 1, stop + 1)
        if escape == "u" then
            local code = tonumber(text:sub(stop + 2, stop + 5), 16)
            if not code then error("bad \\u escape at " .. stop, 0) end
            i = stop + 6
            -- A surrogate pair is one code point.
            if code >= 0xD800 and code < 0xDC00 and text:sub(i, i + 1) == "\\u" then
                local low = tonumber(text:sub(i + 2, i + 5), 16)
                if low and low >= 0xDC00 and low < 0xE000 then
                    code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                    i = i + 6
                end
            end
            parts[#parts + 1] = utf8(code)
        else
            local plain = ESCAPES[escape]
            if not plain then error("bad escape at " .. stop, 0) end
            parts[#parts + 1] = plain
            i = stop + 2
        end
    end
end

---@param text string
---@param pos integer
---@return any, integer
function value(text, pos)
    pos = skip(text, pos)
    local c = text:sub(pos, pos)
    if c == "{" then
        local object = {}
        pos = skip(text, pos + 1)
        if text:sub(pos, pos) == "}" then return object, pos + 1 end
        while true do
            pos = skip(text, pos)
            if text:sub(pos, pos) ~= '"' then error("object key expected at " .. pos, 0) end
            local key
            key, pos = string_at(text, pos)
            pos = skip(text, pos)
            if text:sub(pos, pos) ~= ":" then error("':' expected at " .. pos, 0) end
            object[key], pos = value(text, pos + 1)
            pos = skip(text, pos)
            local sep = text:sub(pos, pos)
            if sep == "}" then return object, pos + 1 end
            if sep ~= "," then error("',' or '}' expected at " .. pos, 0) end
            pos = pos + 1
        end
    elseif c == "[" then
        local list = {}
        pos = skip(text, pos + 1)
        if text:sub(pos, pos) == "]" then return list, pos + 1 end
        while true do
            list[#list + 1], pos = value(text, pos)
            pos = skip(text, pos)
            local sep = text:sub(pos, pos)
            if sep == "]" then return list, pos + 1 end
            if sep ~= "," then error("',' or ']' expected at " .. pos, 0) end
            pos = pos + 1
        end
    elseif c == '"' then
        return string_at(text, pos)
    elseif text:sub(pos, pos + 3) == "true" then
        return true, pos + 4
    elseif text:sub(pos, pos + 4) == "false" then
        return false, pos + 5
    elseif text:sub(pos, pos + 3) == "null" then
        return M.null, pos + 4
    end
    local literal = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
    local number = literal and tonumber(literal)
    if not number then error("value expected at " .. pos, 0) end
    return number, pos + #literal
end

---Decode one JSON document.
---@param text string
---@return any? value nil on a parse error.
---@return string? error
function M.decode(text)
    local ok, result, pos = pcall(value, text, 1)
    if not ok then return nil, tostring(result) end
    if skip(text, pos) <= #text then return nil, "trailing text at " .. pos end
    return result
end

---Read a JSON-lines file: one document per non-empty line. Lines that do not
---parse are returned apart instead of failing the read (a reviewer model's
---output can carry a stray line).
---@param path string
---@return any[] records
---@return { line: integer, text: string, error: string }[] rejected
function M.read_lines(path)
    local file = assert(io.open(path, "r"), "cannot read " .. path)
    local records, rejected = {}, {}
    local n = 0
    for line in file:lines() do
        n = n + 1
        if line:find("%S") then
            local record, err = M.decode(line)
            if record ~= nil and type(record) == "table" then
                records[#records + 1] = record
            else
                rejected[#rejected + 1] = { line = n, text = line, error = err or "not an object" }
            end
        end
    end
    file:close()
    return records, rejected
end

return M
