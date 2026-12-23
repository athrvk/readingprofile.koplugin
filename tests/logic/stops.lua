-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The net that finds the ends of scenes, and the breaks that a book prints itself.
local models = require("readingprofile_models")
local stops = require("readingprofile_stops")

local function read(path)
    local file = assert(io.open(TEST_ROOT .. "/" .. path, "rb"))
    local bytes = file:read("*a")
    file:close()
    return bytes
end

-- The checksum has its own test, with KOReader's sha256.
local function load()
    local bytes = read("models/text/stops-1.rpmodel")
    return assert(models.read(bytes, function()
        return function(more) return not more and bytes:match("^RPMODEL 1 (%x+)") or nil end
    end))
end

local function story()
    local texts = {}
    for text in read("tests/fixtures/scenes/story.txt"):gmatch("[^\n]+") do texts[#texts + 1] = text end
    return texts
end

-- Long enough for a scene to have begun.
local BEGUN = ("The rain fell on the river. "):rep(12)

local function finish(stretch, last)
    local steps = 0
    while stretch:step(last or #stretch.texts) do
        steps = steps + 1
        assert(steps < 10000, "it never ends")
    end
    return stretch
end

return {
    -- Made with the training code on the PC, from the same text.
    ["the net says the same here as where it was trained"] = function()
        local m = stops.new(load())
        m.settled = 0
        local s = finish(m:stretch(story()))
        for i, score in ipairs({ -4.6414, -6.6293, -6.5455, -6.4133, -4.4530, -0.4646, -5.5517, -5.5284, -5.2645,
            -1.3865, -4.9837 }) do
            assert_near(s.scores[i + 1], score, 0.001, "before paragraph " .. i + 1)
        end
        assert_eq(s.scores[7] > m.sure, true, "The next morning")
    end,

    ["a scene has to have begun for a while, and a heading begins a new one"] = function()
        local m = stops.new(load())
        -- Never sure: then only the beginning counts.
        m.sure = math.huge
        local short, long = finish(m:stretch(story())), {}
        assert_eq(next(short.scores), nil, "the story has fewer than 400 words")
        for _ = 1, 3 do for _, text in ipairs(story()) do long[#long + 1] = text end end
        assert_eq(finish(m:stretch(long)).scores[31] ~= nil, true)
        table.insert(long, 25, "Chapter IV")
        assert_eq(finish(m:stretch(long)).scores[32], nil, "soon after a heading")
    end,

    ["breaks that are printed, and what only looks like one"] = function()
        each_case({
            { "stars", "* * *", true }, { "one star", "*", true }, { "wide stars", "\u{FF0A}\u{FF0A}", true }, { "an empty cell", "\u{2014}", false }, { "an asterism", "\u{2042}", true },
            { "a line", "\u{2014}\u{2014}\u{2014}", true }, { "with firm spaces", "*\u{00A0}*\u{00A0}*", true },
            { "hashes", "###", true }, { "an ornament", "\u{2766}", true },
            { "nothing", " ", false }, { "somebody is silent", "\u{201C}. . .\u{201D}", false },
            { "words", "She waited.", false }, { "a number", "12", false }, { "Hindi", "\u{0939}\u{093E}\u{0901}", false },
            { "Greek", "\u{039D}\u{03B1}\u{03AF}", false }, { "a long row of dots", ("."):rep(90), false },
        }, function(row)
            -- Without a net, as in a book in any other language.
            local s = finish(stops.new():stretch({ BEGUN, row[2], "He slept." }))
            assert_eq(s.breaks[3], row[3] and 1 or nil)
            assert_eq(next(s.scores), nil)
        end)
    end,

    ["a printed break is found after any end of a scene, in any script"] = function()
        each_case({
            { "German talk", "\u{201E}Komm mit!\u{201C}" }, { "French talk", "\u{00AB} Viens ! \u{00BB}" },
            { "trailing off", "She waited\u{2026}" }, { "no full stop", "He slept" },
            { "a letter's date", "London, 12 May 1920" }, { "like a title", "Part of him knew." },
            { "Russian", "\u{041E}\u{043D} \u{0443}\u{0448}\u{0451}\u{043B}." },
            { "Hindi", "\u{0935}\u{0939} \u{0938}\u{094B} \u{0917}\u{092F}\u{093E}\u{0964}" },
            { "Chinese", "\u{4ED6}\u{7761}\u{4E86}\u{3002}" },
            { "a motto", "\u{2014}Shakespeare", "To be, or not to be.", true }, { "a title", "CHAPTER II", nil, true }, { "a number", "IV.", nil, true },
        }, function(row)
            local s = finish(stops.new():stretch({ "1905.", row[3] or BEGUN, row[2], "* * *", "He was gone." }))
            assert_eq(s.breaks[5], not row[4] and 3 or nil)
        end)
    end,

    ["a very long sentence takes no time, and two places are never close together"] = function()
        local m = stops.new(load())
        local long = ("and the water rose "):rep(1500)
        local began = os.clock()
        finish(m:stretch({ long, long .. ".", long }))
        assert_eq(os.clock() - began < 1, true)
        -- Sure of everything: then only the distance counts.
        m.sure = -math.huge
        local texts = {}
        for i = 1, 60 do texts[i] = "The boat lay still, and nobody said a word about it to the others." end
        local s, at = finish(m:stretch(texts)), {}
        for i = 1, 60 do at[#at + 1] = s.scores[i] and i or nil end
        assert_eq(at, { 30, 59 }, "every 400 words")
    end,

    ["a book that prints its breaks doesn't need the net"] = function()
        local texts = story()
        table.insert(texts, 7, "* * *")
        local m = stops.new(load())
        m.settled = 0
        local s = finish(m:stretch(texts))
        assert_eq({ s.breaks[8], next(s.scores) }, { 6, nil })
    end,

    ["weights that don't fit are refused"] = function()
        each_case({
            { "a tensor is gone", function(p) p.tensors.c2_bias = nil end },
            { "one too many", function(p) p.tensors.more = p.tensors.c2_bias end },
            { "another shape", function(p) p.tensors.d1_weight.shape = { 32, 214 } end },
            { "words without a weight", function(p) p.tensors.rarity.shape = { 7999 } end },
            { "a spread of 0", function(p) p.tensors.fact_spread.data[3] = 0 end },
            { "not said when it is sure", function(p) p.params.sure = nil end },
            { "no weights at all", function(p) p.tensors = nil end },
        }, function(row)
            local params = load()
            assert_eq(stops.check(params), true)
            row[2](params)
            assert_eq(stops.check(params), nil)
            assert_eq(stops.new(params).sure, nil, "goes on without a net")
        end)
    end,
}
