-- SPDX-License-Identifier: AGPL-3.0-or-later
-- What makes a model file good or bad, and which one is used. The files themselves
-- and the real checksum: tests/plugin/models.lua.
local ffi = require("ffi")
local jsonl = require("readingprofile_jsonl")
local models = require("readingprofile_models")
local speedmodel = require("readingprofile_speedmodel")

local spec = {}

-- Stands for SHA-256, which plain LuaJIT doesn't have. Sees every byte and its place.
local function new_hash()
    local a, b = 1, 0
    return function(bytes)
        if not bytes then return ("%08x%08x"):format(a, b):rep(4) end
        for i = 1, #bytes do
            a = (a * 31 + bytes:byte(i)) % 4294967291
            b = (b + a) % 4294967291
        end
    end
end

local function floats(...)
    local list = { ... }
    return ffi.string(ffi.new("float[?]", #list, list), 4 * #list)
end

local function signed(body)
    local feed = new_hash()
    feed(body)
    return "RPMODEL 1 " .. feed() .. "\n" .. body
end

local HEADER = { format = 1, model = "net", weights_version = 3, feature_version = 1, languages = { "en", "hi" },
    credits = { "Data by people, CC BY 4.0" }, licence = "CC-BY-SA-4.0", params = { bias = -0.5 }, later = "unknown",
    tensors = { { name = "small", dtype = "i8", shape = { 3 }, scale = 0.25 },
        { name = "big", dtype = "f32", shape = { 2, 2 } } } }
local NUMBERS = "\1\255\128" .. floats(1.5, -2, 0, 3e38)

-- The header with some fields changed; `false` takes one away.
local function file(changes, numbers)
    local header = {}
    for key, value in pairs(HEADER) do header[key] = value end
    for key, value in pairs(changes or {}) do header[key] = value or nil end
    return signed(jsonl.encode(header) .. "\n" .. (numbers or NUMBERS))
end

local function read(bytes)
    return models.read(bytes, new_hash)
end

function spec.a_good_file_gives_its_params()
    local params, err = read(file())
    assert_eq(err, nil)
    assert_eq({ params.model, params.weights_version, params.feature_version, params.languages, params.params },
        { "net", 3, 1, { "en", "hi" }, { bias = -0.5 } })
    assert_eq(params.later, nil, "unknown fields go no further")
    -- After an odd number of bytes, as here, floats lie at an odd address.
    local small, big = params.tensors.small, params.tensors.big
    assert_eq({ small.data[0], small.data[1], small.data[2], small.scale }, { 1, -1, -128, 0.25 })
    assert_eq({ big.data[0], big.data[1], big.data[2], big.shape }, { 1.5, -2, 0, { 2, 2 } })
    -- An empty list of params can't be told from an empty object.
    assert_eq(read(file({ params = {}, tensors = {} }, "")).params, {})

    -- As large as allowed, in steps.
    local largest = file({ tensors = { { name = "t", dtype = "f32", shape = { 500, 500 } } } }, ("\0"):rep(1e6))
    params = assert(read(largest))
    assert_eq(params.tensors.t.data[249999], 0)
end

function spec.a_bad_file_gives_a_reason_and_nothing_else()
    local function tensor(t, numbers)
        return file({ tensors = { t } }, numbers or floats(1, 2))
    end
    local many = {}
    for i = 1, 257 do many["p" .. i] = i end
    local cases = {
        ["empty"] = "", ["not a model"] = ("hello "):rep(50), ["code"] = "return os.exit()" .. (" "):rep(100),
        ["format 2"] = (file():gsub("^RPMODEL 1", "RPMODEL 2")),
        ["format 1.0"] = (file():gsub("^RPMODEL 1", "RPMODEL 1.0")),
        ["format 2 in the header"] = file({ format = 2 }),
        ["another checksum"] = "RPMODEL 1 " .. ("0"):rep(64) .. file():sub(75),
        ["one byte changed"] = file():sub(1, -2) .. "\0",
        ["one byte more"] = file() .. "\0",
        ["too large"] = file({}, ("\0"):rep(1024 * 1024)),
        ["header too long"] = file({ later = ("x"):rep(65536) }),
        ["no header"] = signed(("x"):rep(200)), ["a list"] = signed("[1,2]\n" .. NUMBERS),
        ["deep nesting"] = signed(("["):rep(5000) .. "\n"),
        ["longer than it says"] = file({}, NUMBERS .. "\0"), ["shorter"] = file({}, NUMBERS:sub(2)),
        ["a path for a name"] = file({ model = "../speed" }), ["no model"] = file({ model = false }),
        ["version 0"] = file({ weights_version = 0 }), ["version 1.5"] = file({ weights_version = 1.5 }),
        ["version as text"] = file({ weights_version = "3" }), ["no features"] = file({ feature_version = false }),
        ["no languages"] = file({ languages = {} }), ["a language too long"] = file({ languages = { "english" } }),
        ["all and one"] = file({ languages = { "*", "en" } }), ["null language"] = file({ languages = { jsonl.null } }),
        ["credits as text"] = file({ credits = "me" }), ["no licence"] = file({ licence = false }),
        ["params in a list"] = file({ params = { 1, 2 } }), ["a param as text"] = file({ params = { a = "1" } }),
        ["257 params"] = file({ params = many }), ["a param named __index"] = file({ params = { __index = 1 } }),
        ["tensors by name"] = file({ tensors = { a = 1 } }), ["null tensor"] = file({ tensors = { jsonl.null } }),
        ["one name twice"] = file({ tensors = { { name = "a", dtype = "i8", scale = 1, shape = { 1 } },
            { name = "a", dtype = "i8", scale = 1, shape = { 1 } } } }, "\1\1"),
        ["f64"] = tensor({ name = "t", dtype = "f64", shape = { 1 } }),
        ["i8 without a scale"] = tensor({ name = "t", dtype = "i8", shape = { 8 } }),
        ["i8 with scale 0"] = tensor({ name = "t", dtype = "i8", shape = { 8 }, scale = 0 }),
        ["f32 with a scale"] = tensor({ name = "t", dtype = "f32", shape = { 2 }, scale = 2 }),
        ["no shape"] = tensor({ name = "t", dtype = "f32" }),
        ["shape {}"] = tensor({ name = "t", dtype = "f32", shape = {} }),
        ["shape 0"] = tensor({ name = "t", dtype = "f32", shape = { 0 } }, ""),
        ["shape -1 x -2"] = tensor({ name = "t", dtype = "f32", shape = { -1, -2 } }),
        ["shape 0.5 x 4"] = tensor({ name = "t", dtype = "f32", shape = { 0.5, 4 } }),
        ["5 dimensions"] = tensor({ name = "t", dtype = "f32", shape = { 1, 1, 1, 1, 2 } }),
        ["a shape beyond all memory"] = tensor({ name = "t", dtype = "f32", shape = { 1e6, 1e6, 1e6, 1e6 } }),
        ["NaN"] = tensor({ name = "t", dtype = "f32", shape = { 2 } }, floats(1, 0 / 0)),
        ["endless"] = tensor({ name = "t", dtype = "f32", shape = { 2 } }, floats(-math.huge, 1)),
        ["an endless param"] = signed('{"format":1,"params":{"a":1e999}}\n'),
    }
    for name, bytes in pairs(cases) do
        local params, err = read(bytes)
        assert_eq(params, nil, name)
        assert_eq(type(err), "string", name)
        -- The log gets it, so nothing of the file may be in it.
        assert_eq(err:find("%.%.") or err:find("english") or err:find("__index"), nil, name)
    end
    assert_eq(read(nil), nil)
    -- Cut off anywhere.
    local whole = file()
    for i = 0, #whole - 1 do assert_eq(read(whole:sub(1, i)), nil, "cut at " .. i) end
    -- Grows, or gets shorter, while it is read.
    for _, size in ipairs({ #whole - 1, #whole + 1 }) do
        local rest = whole
        local r = models.reader(function() local part = rest; rest = nil; return part end, size, new_hash)
        while not r:step() do end -- luacheck: ignore
        assert_eq(r.params, nil)
        assert_eq(r.err, "it changed while it was read")
    end
end

-- Someone who means harm writes the right checksum.
function spec.whatever_is_in_a_file_nothing_raises()
    local body, seed = file():sub(76), 1
    local function random(n)
        seed = (seed * 1103515245 + 12345) % 2 ^ 31
        return math.floor(seed / 2 ^ 31 * n)
    end
    local pieces = { "{", "}", "[", "]", "null", "-1", "1e308", "0", '"', ",", ":", "\n", "\255", "true", "4294967297" }
    local accepted = 0
    for _ = 1, 4000 do
        local at, cut = random(#body) + 1, random(4)
        local changed = body:sub(1, at - 1) .. pieces[random(#pieces) + 1] .. body:sub(at + cut)
        local params = read(signed(changed))
        if params then
            accepted = accepted + 1
            for _, t in pairs(params.tensors) do assert_eq(ffi.sizeof(t.data) >= 1, true) end
            assert_eq(#params.model <= 32 and params.weights_version >= 1, true)
        end
    end
    assert_eq(accepted > 0 and accepted < 2500, true, "accepted " .. accepted)
end

function spec.a_file_has_to_fit_the_code()
    local params = {}
    for name in ("first_speed_wpm new_book_prior_words speed_noise_words"):gmatch("%S+") do params[name] = 200 end
    local small = "first_speed_sd speed_noise_sd speed_drift_sd speed_outlier_sd range_sd lateness_rate"
    for name in small:gmatch("%S+") do
        params[name] = 0.3
    end
    local function speed(changes)
        local all = { model = "speed", languages = { "*" }, params = params, tensors = {} }
        for key, value in pairs(changes or {}) do all[key] = value end
        return assert(read(file(all, "")))
    end
    local entry = { module = speedmodel, all_languages = true }
    assert_eq(models.fits(speed(), entry), true)
    for name, case in pairs({
        ["other text counts"] = { speed({ feature_version = 2 }), entry },
        ["one language for a model of all"] = { speed({ languages = { "en" } }), entry },
        ["params missing"] = { speed({ params = {} }), entry },
        ["no such model"] = { speed(), nil },
        ["a check that raises"] = { speed(), { module = { check = error } } },
    }) do
        local ok, err = models.fits(case[1], case[2])
        assert_eq({ ok, type(err) }, { nil, "string" }, name)
    end
end

function spec.which_file_is_used_and_which_is_tried()
    local s3 = { place = "shipped", version = 3, checksum = "s3" }
    local s5 = { place = "shipped", version = 5, checksum = "s5" }
    local o4 = { place = "own", version = 4, checksum = "o4" }
    local o5 = { place = "own", version = 5, checksum = "o5" }
    local o6 = { place = "own", version = 6, checksum = "o6" }
    local o7 = { place = "own", version = 7, checksum = "o7" }
    local function tried(verdict, against, pages)
        return { verdict = verdict, against = against, pages = pages or 100 }
    end
    for name, case in pairs({
        ["nothing there"] = { {}, {}, {}, nil, nil },
        ["the reader's own: also against the shipped one"] = { { s3, o4, o5 }, { using = "o4",
            tried = { s3 = tried("good_enough", "built_in") } }, {}, "o4", "o5", "s3", "o4 s3" },
        ["the shipped one has no verdict any more"] = { { s3, o4, o5 }, { using = "o4" }, {}, "o4", "o5", "s3", "o4 s3" },
        ["it came with an update, older than the one in use"] = { { s5, o6, o7 }, { using = "o6" }, {}, "o6", "o7",
            "s5", "o6 s5" },
        ["but not if that wasn't good enough here"] = { { s3, o4, o5 }, { using = "o4",
            tried = { s3 = tried("worse", "built_in") } }, {}, "o4", "o5", "built_in", "o4 built_in" },
        ["a shipped one: against the built-in values"] = { { s3, s5 }, { using = "s3" }, {}, "s3", "s5", "built_in",
            "s3 built_in" },
        ["never twice against both"] = { { s3, s5 }, { using = "s3", tried = { s5 = tried("worse", "s3 built_in") } }, {},
            "s3", nil },
        ["a first file is tried against the built-in values"] = { { s3 }, {}, {}, nil, "s3" },
        ["without a history the newest"] = { { s3, o4 }, {}, { takes_newest = true }, "o4", nil },
        ["one version in both places: the shipped one"] = { { o5, s5 }, {}, { takes_newest = true }, "s5", nil },
        ["the newest is tried first"] = { { s3, o4, o6 }, { using = "s3" }, {}, "s3", "o6" },
        ["then the next"] = { { s3, o4, o6 }, { using = "s3", tried = { o6 = tried("worse", "s3") } }, {}, "s3", "o4" },
        ["never an older one"] = { { s3, o4, s5 }, { using = "s5" }, {}, "s5", nil },
        ["never twice"] = { { s3, o4 }, { using = "s3", tried = { o4 = tried("worse", "s3") } }, {}, "s3", nil },
        ["but against another one, yes"] = { { s3, o4 }, { using = "s3", tried = { o4 = tried("worse", "built_in") } },
            {}, "s3", "o4" },
        ["too little to tell: not yet"] = { { s3, o4 }, { using = "s3", tried = { o4 = tried("undecided", "s3") } },
            { pages = 199 }, "s3", nil },
        ["with twice the history, again"] = { { s3, o4 }, { using = "s3", tried = { o4 = tried("undecided", "s3") } },
            { pages = 200 }, "s3", "o4" },
        ["the one in use is gone: the best that was good"] = { { s3, s5 },
            { using = "o6", tried = { s3 = tried("good_enough", "nothing"), s5 = tried("worse", "o6") } }, {}, "s3", "s5" },
        ["gone, and nothing else was ever good"] = { { s5 }, { using = "s3" }, {}, nil, "s5" },
        ["sent back: not again"] = { { s3, o4, o5 }, { using = "s3", sent_back = 5 }, {}, "s3", nil },
        ["sent back: only what is newer"] = { { s3, o5, o6 }, { using = "s3", sent_back = 5 }, {}, "s3", "o6" },
    }) do
        local used, candidate, base, against = models.pick(case[1], case[2], case[3])
        assert_eq({ used = used and used.checksum, candidate = candidate and candidate.checksum },
            { used = case[4], candidate = case[5] }, name)
        if case[7] then
            assert_eq({ type(base) == "table" and base.checksum or base, against }, { case[6], case[7] }, name)
        end
    end
end

return spec
