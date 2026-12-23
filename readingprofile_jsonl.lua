-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
JSON Lines codec: one table, one line. Pure: no KOReader imports.

    jsonl.encode(tbl) -> string | nil, err      one line, without the line break
    jsonl.decode(line) -> tbl | nil, err
    jsonl.null                                  stands for null inside arrays
    jsonl.joined(lines) -> value                an array of lines made by encode, which encode
                                                takes as a whole: for long ones, bit by bit

The same table always gives the same line. The text is parsed byte by byte
and never run. Error texts say where and what kind, never the content, which
may be private. The rules: docs/contracts.md.
]]

local ffi = require("ffi")

local byte, char, find, format, sub = string.byte, string.char, string.find, string.format, string.sub
local concat, sort = table.concat, table.sort

local MAX_DEPTH = 32
local MAX_WHOLE = 2 ^ 53
local REPLACEMENT = "\239\191\189" -- U+FFFD

local null = setmetatable({}, {
    __newindex = function() error("jsonl.null can't be changed", 2) end,
    __tostring = function() return "null" end,
})

local jsonl = { null = null }

-- Thrown inside this file, caught in encode and decode.
local function refuse(message)
    error({ message = message }, 0)
end

local function guarded(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    return nil, type(result) == "table" and result.message or "internal error"
end

-- UTF-8 -----------------------------------------------------------------------

-- Length of the valid character that starts at i with the byte b, or nil.
local function character_length(s, i, b)
    local length, low, high = nil, 0x80, 0xBF -- limits of the second byte
    if b >= 0xC2 and b <= 0xDF then
        length = 2
    elseif b >= 0xE0 and b <= 0xEF then
        length = 3
        if b == 0xE0 then low = 0xA0 elseif b == 0xED then high = 0x9F end
    elseif b >= 0xF0 and b <= 0xF4 then
        length = 4
        if b == 0xF0 then low = 0x90 elseif b == 0xF4 then high = 0x8F end
    else
        return nil
    end
    local second = byte(s, i + 1)
    if not second or second < low or second > high then return nil end
    for k = i + 2, i + length - 1 do
        local next_byte = byte(s, k)
        if not next_byte or next_byte < 0x80 or next_byte > 0xBF then return nil end
    end
    return length
end

-- Every byte that isn't part of a valid character becomes U+FFFD.
local function repair_utf8(s)
    local i = find(s, "[\128-\255]")
    if not i then return s end
    local out, kept = nil, 1 -- s from `kept` on is not in `out` yet
    while i do
        local length = character_length(s, i, byte(s, i))
        if length then
            i = i + length
        else
            out = out or {}
            out[#out + 1] = sub(s, kept, i - 1)
            out[#out + 1] = REPLACEMENT
            i = i + 1
            kept = i
        end
        i = find(s, "[\128-\255]", i)
    end
    if not out then return s end
    out[#out + 1] = sub(s, kept)
    return concat(out)
end

local function utf8_char(code)
    if code < 0x80 then return char(code) end
    if code < 0x800 then return char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40) end
    if code < 0x10000 then
        return char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40,
            0x80 + code % 0x40)
    end
    return char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

-- Encoding --------------------------------------------------------------------

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n",
    ["\r"] = "\\r", ["\t"] = "\\t" }
for code = 0, 127 do
    local c = char(code)
    if (code < 32 or code == 127) and not escapes[c] then escapes[c] = format("\\u%04x", code) end
end

local function encode_string(s)
    return '"' .. repair_utf8(s):gsub('[%c"\\]', escapes) .. '"'
end

local function encode_number(n)
    if n ~= n or n == math.huge or n == -math.huge then return "null" end
    if n == 0 then return "0" end -- also for -0
    if n % 1 == 0 and n > -MAX_WHOLE and n < MAX_WHOLE then return format("%.0f", n) end
    local text = format("%.14g", n)
    if tonumber(text) ~= n then text = format("%.17g", n) end
    return text
end

-- Number of items if the keys are 1..n, nil if they are all strings.
local function array_length(t)
    local count, highest, strings = 0, 0, 0
    for key in next, t do
        count = count + 1
        if type(key) == "string" then
            strings = strings + 1
        elseif type(key) == "number" and key >= 1 and key % 1 == 0 then
            if key > highest then highest = key end
        else
            refuse("a key is neither a string nor a position in a list")
        end
    end
    if strings == 0 then
        if highest ~= count then refuse("a list with gaps") end
        return count
    end
    if strings ~= count then refuse("a table with both list items and named fields") end
    return nil
end

local encode_table

local function encode_value(value, depth)
    local kind = type(value)
    if kind == "string" then return encode_string(value) end
    if kind == "number" then return encode_number(value) end
    if kind == "boolean" then return value and "true" or "false" end
    if rawequal(value, null) then return "null" end
    if kind == "table" then return encode_table(value, depth) end
    if kind == "cdata" and (ffi.istype("int64_t", value) or ffi.istype("uint64_t", value)) then
        return (tostring(value):gsub("U?LL$", ""))
    end
    refuse("can't write a value of type " .. kind)
end

local function type_first(a, b)
    if a == "type" then return b ~= "type" end
    return b ~= "type" and a < b
end

function encode_table(t, depth)
    if depth > MAX_DEPTH then refuse("nested deeper than " .. MAX_DEPTH .. " levels") end
    local out = {}
    local length = array_length(t)
    if length then
        for i = 1, length do out[i] = encode_value(rawget(t, i), depth + 1) end
        return "[" .. concat(out, ",") .. "]"
    end
    local keys = {}
    for key in next, t do keys[#keys + 1] = key end
    sort(keys, type_first)
    for i, key in ipairs(keys) do
        out[i] = encode_string(key) .. ":" .. encode_value(rawget(t, key), depth + 1)
    end
    return "{" .. concat(out, ",") .. "}"
end

local JOINED = {}

function jsonl.joined(lines)
    return setmetatable({ text = "[" .. concat(lines, ",") .. "]" }, JOINED)
end

function jsonl.encode(tbl)
    if type(tbl) ~= "table" or rawequal(tbl, null) then return nil, "not a table" end
    if getmetatable(tbl) == JOINED then return tbl.text end
    return guarded(encode_table, tbl, 1)
end

-- Decoding --------------------------------------------------------------------

local unescape = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r",
    t = "\t" }

local function bad(what, i)
    refuse(what .. " at byte " .. i)
end

-- Our own lines have no spaces, and byte() is compiled where find() is not.
local function skip_space(s, i)
    local b = byte(s, i)
    if b and b > 32 then return i end
    return find(s, "[^ \t\r\n]", i) or #s + 1
end

-- i: just after "\u". Returns the code.
local function hex4(s, i)
    local digits = sub(s, i, i + 3)
    if not find(digits, "^%x%x%x%x$") then bad("a broken \\u escape", i) end
    return tonumber(digits, 16)
end

-- i: just after the opening quote. Returns the string and the place after it.
local function decode_string(s, i)
    -- Nearly all strings are short and plain.
    for k = i, i + 40 do
        local b = byte(s, k)
        if b == 34 then return sub(s, i, k - 1), k + 1 end
        if not b or b < 32 or b == 92 or b > 126 then break end
    end
    local out, count = {}, 0
    local start = i
    while true do
        local at = find(s, '[%c"\\]', i)
        if not at then bad("a string without an end", #s + 1) end
        local c = sub(s, at, at)
        if c == "\127" then
            i = at + 1
        elseif c == '"' then
            local tail = repair_utf8(sub(s, start, at - 1))
            if count == 0 then return tail, at + 1 end
            out[count + 1] = tail
            return concat(out), at + 1
        elseif c == "\\" then
            local letter = sub(s, at + 1, at + 1)
            local text = unescape[letter]
            i = at + 2
            if letter == "u" then
                local code = hex4(s, i)
                i = i + 4
                if code >= 0xD800 and code <= 0xDBFF and sub(s, i, i + 1) == "\\u" then
                    local low = hex4(s, i + 2)
                    if low >= 0xDC00 and low <= 0xDFFF then
                        code = 0x10000 + (code - 0xD800) * 0x400 + low - 0xDC00
                        i = i + 6
                    end
                end
                -- Half a surrogate pair on its own is no character.
                text = code >= 0xD800 and code <= 0xDFFF and REPLACEMENT or utf8_char(code)
            elseif not text then
                bad("an unknown escape", at)
            end
            out[count + 1] = repair_utf8(sub(s, start, at - 1))
            out[count + 2] = text
            count = count + 2
            start = i
        else
            bad("a control character in a string", at)
        end
    end
end

local function decode_number(s, i)
    -- Short whole numbers: most of a line.
    local n = 0
    for k = i, i + 9 do
        local b = byte(s, k)
        if b and b >= 48 and b <= 57 then
            n = n * 10 + b - 48
        elseif k > i and (b == 44 or b == 93 or b == 125) and (k == i + 1 or byte(s, i) ~= 48) then
            return n, k
        else
            break
        end
    end
    local _, last = find(s, "^-?%d+", i)
    if not last then bad("an unexpected character", i) end
    if find(s, "^-?0%d", i) then bad("a number with a leading zero", i) end
    local _, fraction = find(s, "^%.%d+", last + 1)
    last = fraction or last
    local _, exponent = find(s, "^[eE][+-]?%d+", last + 1)
    last = exponent or last
    -- What follows is checked by the caller: only , ] } or a space can.
    n = tonumber(sub(s, i, last))
    if not n or n == math.huge or n == -math.huge then bad("a number out of range", i) end
    return n, last + 1
end

local words = { t = { "true", true }, f = { "false", false }, n = { "null", null } }

local decode_container

local function decode_value(s, i, depth)
    local c = sub(s, i, i)
    if c == '"' then return decode_string(s, i + 1) end
    if c == "{" or c == "[" then return decode_container(s, i, depth) end
    local word = words[c]
    if word and sub(s, i, i + #word[1] - 1) == word[1] then return word[2], i + #word[1] end
    return decode_number(s, i)
end

-- i: on the opening bracket.
function decode_container(s, i, depth)
    if depth > MAX_DEPTH then bad("nesting deeper than " .. MAX_DEPTH .. " levels", i) end
    local is_object = sub(s, i, i) == "{"
    local closing = is_object and "}" or "]"
    local result, count = {}, 0
    i = skip_space(s, i + 1)
    if sub(s, i, i) == closing then return result, i + 1 end
    while true do
        local key, value
        if is_object then
            if sub(s, i, i) ~= '"' then bad("a field without a name", i) end
            key, i = decode_string(s, i + 1)
            i = skip_space(s, i)
            if sub(s, i, i) ~= ":" then bad("a missing colon", i) end
            i = skip_space(s, i + 1)
        end
        value, i = decode_value(s, i, depth + 1)
        if is_object then
            if rawequal(value, null) then value = nil end
            result[key] = value
        else
            count = count + 1
            result[count] = value
        end
        i = skip_space(s, i)
        local c = sub(s, i, i)
        if c == closing then return result, i + 1 end
        if c ~= "," then bad("a missing comma or bracket", i) end
        i = skip_space(s, i + 1)
    end
end

local function decode_line(s)
    local i = skip_space(s, 1)
    local c = sub(s, i, i)
    if c ~= "{" and c ~= "[" then bad("neither an object nor an array", i) end
    local result, after = decode_container(s, i, 1)
    after = skip_space(s, after)
    if after <= #s then bad("something after the value", after) end
    return result
end

function jsonl.decode(line)
    if type(line) ~= "string" then return nil, "not a string" end
    return guarded(decode_line, line)
end

return jsonl
