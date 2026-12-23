-- SPDX-License-Identifier: AGPL-3.0-or-later
local ffi = require("ffi")
local bit = require("bit")
local jsonl = require("readingprofile_jsonl")

local BAD = "\239\191\189" -- U+FFFD

-- Content comparison that keeps apart what assert_eq does not: null and {}.
local function same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" or a == jsonl.null or b == jsonl.null then
        return rawequal(a, b)
    end
    for k, v in pairs(a) do
        if not same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local function round_trip(tbl, msg)
    local line, err = jsonl.encode(tbl)
    assert_eq(err, nil, msg)
    assert_eq(line:find("[\r\n]"), nil, msg)
    local back, decode_err = jsonl.decode(line)
    assert_eq(decode_err, nil, msg)
    if not same(back, tbl) then assert_eq(back, tbl, (msg or "round trip") .. " " .. line) end
    assert_eq(same(back, tbl), true, msg)
    assert_eq(jsonl.encode(back), line, msg)
    return line
end

-- nil plus a text, and no error raised. The text must not repeat the input.
local function refused(fn, input, msg)
    local value, err = fn(input)
    assert_eq(value, nil, msg)
    assert_eq(type(err), "string", msg)
    return err
end

local function nested(depth)
    return ("["):rep(depth) .. ("]"):rep(depth)
end

return {
    ["values: every kind, and those that JSON doesn't have"] = function()
        -- Values of every kind.
        do
            round_trip({ s = "text", n = 1.5, i = -7, t = true, f = false, list = { 1, 2, 3 },
                deep = { a = { b = { { c = "d" } } } }, [""] = "empty key", ["1"] = "text key" })
            assert_eq(jsonl.encode({ a = true, b = false }), '{"a":true,"b":false}')
            assert_eq(jsonl.decode(' { "a" : [ 1 , { "b" : null } , true ] , "c" : "" } '),
                { a = { 1, {}, true }, c = "" })
        end
        -- Values that JSON doesn't have are refused.
        do
            refused(jsonl.encode, { print })
            refused(jsonl.encode, { a = { b = print } })
            for _, value in ipairs({ 1, "text", true, print, jsonl.null }) do refused(jsonl.encode, value) end
            refused(jsonl.encode, nil)
        end
        -- NaN and infinity become null.
        do
            assert_eq(jsonl.encode({ 0 / 0, math.huge, -math.huge }), "[null,null,null]")
            assert_eq(jsonl.encode({ a = 0 / 0 }), '{"a":null}')
            assert_eq(jsonl.decode('{"a":null}'), {})
        end
        -- Null is absent in an object and a marker in an array.
        do
            local t = jsonl.decode('{"a":null,"b":[null,1,null]}')
            assert_eq(t.a, nil)
            assert_eq(#t.b, 3)
            assert_eq(rawequal(t.b[1], jsonl.null), true)
            assert_eq(rawequal(t.b[3], jsonl.null), true)
            assert_eq(round_trip({ jsonl.null, 1, jsonl.null }), "[null,1,null]")
            assert_eq(jsonl.encode({ a = jsonl.null }), '{"a":null}')
            assert_eq(jsonl.decode('{"a":1,"a":null}'), {})
            assert_eq(jsonl.decode('{"a":1,"a":2}'), { a = 2 })
            assert_error(function() jsonl.null.x = 1 end)
        end
    end,
    ["lists and objects"] = function()
        -- Arrays, also at the top level.
        do
            assert_eq(round_trip({ 1, "two", { 3 } }), '[1,"two",[3]]')
            assert_eq(round_trip({}), "[]")
            assert_eq(jsonl.decode("{}"), {})
            assert_eq(jsonl.decode("[]"), {})
            assert_eq(jsonl.decode("[1,[],{}]"), { 1, {}, {} })
        end
        -- Tables that are neither a list nor an object are refused.
        do
            for name, t in pairs({
                mixed = { 1, 2, a = 3 }, hole = { [1] = 1, [3] = 3 }, zero = { [0] = 1, [1] = 2 },
                fraction = { [1.5] = 1 }, negative = { [-1] = 1 }, late = { [2] = 1 },
                boolean = { [true] = 1 }, inner = { a = { 1, b = 2 } },
            }) do
                refused(jsonl.encode, t, name)
            end
        end
        -- Type comes first, the other keys are sorted by byte.
        do
            assert_eq(jsonl.encode({ b = 1, a = 2, type = "book", Z = 3, _x = 4 }),
                '{"type":"book","Z":3,"_x":4,"a":2,"b":1}')
            local one, two = {}, {}
            for i = 1, 50 do one["k" .. i] = i end
            for i = 50, 1, -1 do two["k" .. i] = i end
            assert_eq(jsonl.encode(one), jsonl.encode(two))
        end
    end,
    ["numbers"] = function()
        -- Whole numbers have no point, others read back exactly.
        do
            local function n(v) return jsonl.encode({ v }):sub(2, -2) end
            assert_eq(n(0), "0")
            assert_eq(n(-0), "0")
            assert_eq(n(80.0), "80")
            assert_eq(n(-1), "-1")
            assert_eq(n(1704067200), "1704067200")
            assert_eq(n(1e15), "1000000000000000")
            assert_eq(n(2 ^ 53 - 1), "9007199254740991")
            assert_eq(n(-(2 ^ 53 - 1)), "-9007199254740991")
            assert_eq(n(0.1), "0.1")
            assert_eq(n(1704067200.125), "1704067200.125")
            assert_eq(n(1 / 3), "0.33333333333333331")
            for _, v in ipairs({ 0.1 + 0.2, 1 / 3, math.pi, 1e-7, 1e300, 5e-324, 2 ^ 53, 2 ^ 53 + 2, 2 ^ 63,
                1.7976931348623157e308, 2.2250738585072014e-308, -1e21, 123456789.123456789 }) do
                round_trip({ v }, tostring(v))
            end
        end
        -- Int64 from SQLite is a whole number.
        do
            assert_eq(jsonl.encode({ ffi.new("int64_t", 80), 0LL, -5LL }), "[80,0,-5]")
            assert_eq(jsonl.encode({ 9223372036854775807LL, -9223372036854775807LL - 1LL }),
                "[9223372036854775807,-9223372036854775808]")
            assert_eq(jsonl.encode({ 18446744073709551615ULL }), "[18446744073709551615]")
            assert_eq(jsonl.decode("[9223372036854775807]"), { 2 ^ 63 })
            refused(jsonl.encode, { ffi.new("double[1]") }, "other cdata")
            refused(jsonl.encode, { ffi.new("void *") }, "null pointer")
        end
        -- Number texts outside the JSON grammar are refused.
        do
            for _, text in ipairs({ "01", "-", "+1", ".5", "1.", "1.e3", "1e", "1e+", "0x10", "nan", "NaN",
                "inf", "Infinity", "-Infinity", "1LL", "1i", "1 2", "--1", "1e999", "-1e999", "1_0" }) do
                refused(jsonl.decode, "[" .. text .. "]", text)
            end
            assert_eq(jsonl.decode("[0,-0.5,1e3,1E+3,1e-3,10]"), { 0, -0.5, 1000, 1000, 0.001, 10 })
            assert_eq(jsonl.decode("[1e-999]"), { 0 })
        end
    end,
    ["strings: escapes and whole characters"] = function()
        -- Strings: escapes.
        do
            assert_eq(jsonl.encode({ 'a"b\\c/d' }), [=[["a\"b\\c/d"]]=])
            assert_eq(jsonl.encode({ "\n\r\t\b\f\0\1\31\127" }),
                [=[["\n\r\t\b\f\u0000\u0001\u001f\u007f"]]=])
            assert_eq(jsonl.decode([=[["\"\\\/\b\f\n\r\t\u0041\u00e9\u20AC\ud83d\ude00\u0000"]]=]),
                { "\"\\/\b\f\n\r\tA\195\169\226\130\172\240\159\152\128\0" })
            for i = 0, 255 do round_trip({ i < 128 and string.char(i) or "x" }, "byte " .. i) end
            round_trip({ ["key\n\"\\"] = "v" })
        end
        -- Strings: valid UTF-8 stays as it is.
        do
            for _, s in ipairs({ "é", "ß", "漢字", "ไทย", "\240\159\152\128", "\194\128", "\223\191",
                "\224\160\128", "\237\159\191", "\238\128\128", "\239\191\191", "\240\144\128\128",
                "\244\143\191\191", "\226\128\168" }) do
                assert_eq(round_trip({ s }), '["' .. s .. '"]')
            end
        end
    end,
    ["strings: broken UTF-8 and lone surrogates become U+FFFD"] = function()
        -- Strings: broken UTF-8 bytes become U+FFFD, in both directions.
        do
            for _, case in ipairs({
                { "\128", 1 }, { "\255", 1 }, { "\195", 1 }, { "\226\130", 2 }, { "\240\159\152", 3 },
                { "\192\128", 2 }, { "\193\191", 2 }, { "\224\159\191", 3 }, { "\237\160\128", 3 },
                { "\240\143\191\191", 4 }, { "\244\144\128\128", 4 }, { "\245\128\128\128", 4 },
            }) do
                local want = { "a" .. BAD:rep(case[2]) .. "é" }
                assert_eq(jsonl.decode(jsonl.encode({ "a" .. case[1] .. "é" })), want)
                assert_eq(jsonl.decode('["a' .. case[1] .. 'é"]'), want)
            end
            assert_eq(jsonl.encode({ ["k\255"] = 1 }), '{"k' .. BAD .. '":1}')
        end
        -- Strings: lone surrogates become U+FFFD.
        do
            assert_eq(jsonl.decode([=[["\ud83d","\ude00","\ud83dx","\ud83d\u0041","\ud83d\ud83d\ude00"]]=]),
                { BAD, BAD, BAD .. "x", BAD .. "A", BAD .. "\240\159\152\128" })
        end
    end,
    ["broken input is refused, never raised, never run, never repeated in the error"] = function()
        -- Broken input is refused, never raised.
        do
            for _, text in ipairs({ "", " ", "{", "}", "[", "]", "[1", "[1,", "[1,]", "[,1]", "[1 2]", '{"a"',
                '{"a":', '{"a":1', '{"a":1,', '{"a":1,}', "{a:1}", "{'a':1}", '{1:2}', '{"a" 1}', '{"a":}',
                '["a', '["a\\', '["a\\"]', '["\\x41"]', '["\\u12"]', '["\\u12g4"]', '["\\u 123"]', '["\\u+123"]',
                '["a\nb"]', '["a\tb"]', '["\0"]', "[tru]", "[truex]", "[nul]", "[True]", "[]]", "[] []", "{}x",
                "[1]\0", "\239\187\191[]", "[1/**/]", "//\n[]", "return {}", "null", "true", "1", '"text"',
                "nil", "[nil]" }) do
                refused(jsonl.decode, text, text)
            end
            for _, value in ipairs({ 1, true, {}, print }) do refused(jsonl.decode, value) end
            refused(jsonl.decode, nil)
        end
        -- Random damage never raises.
        do
            local line = jsonl.encode({ type = "book", a = { 1.5, "é\n", jsonl.null, { b = true } }, c = -1e-9 })
            local state = 7
            for i = 1, 5000 do
                state = state * 48271 % 2147483647
                local at, byte = state % #line + 1, bit.band(bit.rshift(state, 8), 255)
                local ok, value, err = pcall(jsonl.decode, line:sub(1, at - 1) .. string.char(byte) .. line:sub(at + 1))
                assert_eq(ok, true, "case " .. i)
                assert_eq(value ~= nil or type(err) == "string", true, "case " .. i)
                assert_eq(jsonl.decode(line:sub(1, at - 1)), nil, "cut at " .. at)
            end
        end
        -- The text is never run.
        do
            rawset(_G, "jsonl_ran", nil)
            for _, text in ipairs({ "[(function() rawset(_G, 'jsonl_ran', 1) end)()]",
                "[rawset(_G,'jsonl_ran',1)]", "{[rawset(_G,'jsonl_ran',1)]=1}",
                '["]]..rawset(_G,[[jsonl_ran]],1)..[["', "]] rawset(_G,'jsonl_ran',1) --[[" }) do
                refused(jsonl.decode, text, text)
            end
            assert_eq(jsonl.decode([=[["%s\" .. rawset(_G,'jsonl_ran',1) .. \""]]=]),
                { "%s\" .. rawset(_G,'jsonl_ran',1) .. \"" })
            assert_eq(rawget(_G, "jsonl_ran"), nil)
            local file = assert(io.open(TEST_ROOT .. "/readingprofile_jsonl.lua"))
            local source = file:read("*a")
            file:close()
            for _, name in ipairs({ "load", "loadstring", "loadfile", "dofile", "setfenv" }) do
                assert_eq(source:find("%f[%w_]" .. name .. "%f[^%w_]"), nil, name)
            end
        end
        -- Error texts don't repeat private content.
        do
            for _, text in ipairs({ '{"secret":secret}', '{"secret" "secret"}', '["secret', "secret" }) do
                assert_eq(refused(jsonl.decode, text):find("secret", 1, true), nil)
            end
            assert_eq(refused(jsonl.encode, { secret = print }):find("secret", 1, true), nil)
            assert_eq(refused(jsonl.encode, { "secret", secret = 1 }):find("secret", 1, true), nil)
        end
    end,
    ["spaces around the value are accepted"] = function()
        assert_eq(jsonl.decode(" \t\r\n[1]\r\n "), { 1 })
    end,
    ["an array made line by line is the same array"] = function()
        for _, list in ipairs({ {}, { { a = 1 } }, { { a = 'x"' }, { b = {} } } }) do
            local lines = {}
            for i, item in ipairs(list) do lines[i] = jsonl.encode(item) end
            assert_eq(jsonl.decode(jsonl.encode(jsonl.joined(lines))), list)
        end
    end,
    ["32 levels are accepted, 33 refused, in both directions"] = function()
        local tbl = assert(jsonl.decode(nested(32)))
        assert_eq(jsonl.encode(tbl), nested(32))
        refused(jsonl.decode, nested(33))
        refused(jsonl.encode, { tbl })
        refused(jsonl.decode, ("["):rep(1000000))
        refused(jsonl.decode, ('{"a":'):rep(100000))
        local cycle = {}
        cycle[1] = cycle
        refused(jsonl.encode, cycle)
    end,
    ["random tables survive a round trip"] = function()
        local state = 20260101
        local function random(n) -- 1..n
            state = state * 48271 % 2147483647
            return state % n + 1
        end
        local pieces = { "a", "Z", "0", " ", '"', "\\", "/", "\n", "\r", "\t", "\0", "\127", "é", "漢",
            "\226\128\168", "\240\159\152\128", "\\u0041", "null", "]", "}", "%s" }
        local function text()
            local out = {}
            for i = 1, random(8) - 1 do out[i] = pieces[random(#pieces)] end
            return table.concat(out)
        end
        local function number()
            local kind = random(5)
            if kind == 1 then return random(1000) - 500 end
            if kind == 2 then return (random(2 ^ 30) - 2 ^ 29) * 2 ^ (random(30) - 1) end
            if kind == 3 then return random(2 ^ 30) / random(2 ^ 30) end
            if kind == 4 then return random(2 ^ 30) * 10 ^ (random(500) - 260) end
            return random(8 * 86400) / 8
        end
        local value
        local function container(depth)
            local t = {}
            if random(2) == 1 then
                for i = 1, random(5) - 1 do t[i] = value(depth + 1, true) end
            else
                for _ = 1, random(6) - 1 do t[text()] = value(depth + 1) end
            end
            return t
        end
        function value(depth, in_array)
            local kind = random(depth > 5 and 4 or 6)
            if kind == 1 then return text() end
            if kind == 2 then return number() end
            if kind == 3 then return random(2) == 1 end
            if kind == 4 then return in_array and jsonl.null or text() end
            return container(depth)
        end
        for i = 1, 3000 do round_trip(container(1), "case " .. i) end
    end,
}
