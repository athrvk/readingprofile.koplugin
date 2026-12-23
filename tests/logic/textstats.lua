-- SPDX-License-Identifier: AGPL-3.0-or-later
local textstats = require("readingprofile_textstats")
local bit = require("bit")

local count = textstats.count

-- One code point as UTF-8.
local function u(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + bit.rshift(cp, 6), 0x80 + cp % 64)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + bit.rshift(cp, 12), 0x80 + bit.rshift(cp, 6) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + bit.rshift(cp, 18), 0x80 + bit.rshift(cp, 12) % 64,
        0x80 + bit.rshift(cp, 6) % 64, 0x80 + cp % 64)
end

local function sum(list)
    local total = 0
    for _, n in ipairs(list) do total = total + n end
    return total
end

-- Compares only the named fields.
local function check(text, want, lang)
    local got = count(text, lang)
    for name, value in pairs(want) do
        assert_eq(got[name], value, string.format("%q", text) .. " " .. name)
    end
    return got
end

-- A histogram of `size` buckets: hist(16, { [3] = 2 }).
local function hist(size, filled)
    local h = {}
    for i = 1, size do h[i] = filled[i] or 0 end
    return h
end

local function fixture(name)
    local f = assert(io.open(TEST_ROOT .. "/tests/fixtures/text/" .. name, "rb"))
    local text = f:read("*a")
    f:close()
    return text
end

-- words: the list. cases: { text, how many are uncommon }.
local function uncommon_in(lang, words, cases)
    local set = {}
    for word in words:gmatch("%S+") do set[word] = true end
    textstats.set_common_words(lang, set)
    for _, case in ipairs(cases) do
        assert_eq(count(case[1], lang).uncommon_words, case[2], lang .. ": " .. case[1])
    end
    textstats.set_common_words(lang, nil)
end

local ZERO = {
    words = 0, chars = 0, sentences = 0, paragraphs = 0,
    wl_hist = hist(16, {}), sl_hist = hist(8, {}),
    quotes = 0, digits = 0, punct = 0, capitals = 0, cjk_chars = 0,
}

-- The classes of docs/contracts.md, in its order: the first that fits wins.
-- The marks of class 7 and 9 behave alike in every count.
local CLASSES = {
    { "space", { 0x00, 0x20 }, { 0x7F, 0xA0 }, { 0x1680 }, { 0x2000, 0x200A }, { 0x2028, 0x2029 },
        { 0x202F }, { 0x205F }, { 0x3000 } },
    { "invisible", { 0xAD }, { 0x61C }, { 0x200B, 0x200F }, { 0x202A, 0x202E }, { 0x2060, 0x206F },
        { 0xFE00, 0xFE0F }, { 0xFEFF }, { 0xE0100, 0xE01EF } },
    { "quote", { 0x22 }, { 0x27 }, { 0x201C, 0x201F }, { 0xAB }, { 0xBB }, { 0x2039, 0x203A },
        { 0x300C, 0x300F }, { 0x2018, 0x201A } },
    { "punct", { 0x21, 0x2F }, { 0x3A, 0x40 }, { 0x5B, 0x60 }, { 0x7B, 0x7E },
        { 0xA1 }, { 0xA7 }, { 0xBF }, { 0xB7 }, { 0x2010, 0x2027 }, { 0x2030, 0x205E },
        { 0x60C }, { 0x61B }, { 0x61F }, { 0x6D4 }, { 0x964, 0x965 }, { 0x5BE }, { 0x5C0 }, { 0x5C3 }, { 0x5C6 },
        { 0x2E00, 0x2E7F }, { 0x3001, 0x3003 }, { 0xFE10, 0xFE1F }, { 0xFE30, 0xFE6F },
        { 0x3008, 0x3011 }, { 0x3014, 0x301F }, { 0x30FB }, { 0xFF01, 0xFF0F }, { 0xFF1A, 0xFF20 },
        { 0xFF3B, 0xFF40 }, { 0xFF5B, 0xFF65 } },
    { "letter", { 0xAA }, { 0xB5 }, { 0xBA } },
    { "symbol", { 0xA1, 0xBF }, { 0xD7 }, { 0xF7 }, { 0x2070, 0x2BFF }, { 0x3004 }, { 0x3006 },
        { 0x3012, 0x3013 }, { 0x3020, 0x3040 }, { 0x3200, 0x33FF }, { 0xE000, 0xF8FF }, { 0xFFE0, 0xFFEE },
        { 0xFFFC, 0xFFFD }, { 0x1F000, 0x1FAFF } },
    { "cjk", { 0xE01, 0xE30 }, { 0xE32, 0xE33 }, { 0xE40, 0xE46 }, { 0xE81, 0xEB0 }, { 0xEB2, 0xEB3 },
        { 0xEBD }, { 0xEC0, 0xEC6 }, { 0xEDC, 0xEDF }, { 0xF40, 0xF6C }, { 0x1000, 0x102A }, { 0x103F },
        { 0x1050, 0x1055 }, { 0x1780, 0x17B3 }, { 0x3005 }, { 0x3007 }, { 0x3041, 0x3096 },
        { 0x30A1, 0x30FA }, { 0x309D, 0x309F }, { 0x30FC, 0x30FF }, { 0x31F0, 0x31FF }, { 0xFF66, 0xFF9D }, { 0x3400, 0x4DBF },
        { 0x4E00, 0x9FFF }, { 0xF900, 0xFAFF }, { 0x20000, 0x323AF } },
    -- Class 7 too, but these end a sentence and so the word before them.
    { "stop", { 0x17D4, 0x17D5 }, { 0x104B }, { 0xF0D, 0xF0E } },
    { "mark", { 0xE00, 0xFFF }, { 0x1000, 0x109F }, { 0x1780, 0x17FF }, { 0x3099, 0x309C }, { 0xFF9E, 0xFF9F } },
    { "digit", { 0x30, 0x39 }, { 0x660, 0x669 }, { 0x6F0, 0x6F9 }, { 0x966, 0x96F }, { 0xFF10, 0xFF19 } },
    { "mark", { 0x300, 0x36F }, { 0x483, 0x489 }, { 0x591, 0x5BD }, { 0x5BF }, { 0x5C1, 0x5C2 },
        { 0x5C4, 0x5C5 }, { 0x5C7 }, { 0x610, 0x61A }, { 0x64B, 0x65F }, { 0x670 }, { 0x6D6, 0x6DC },
        { 0x6DF, 0x6E4 }, { 0x6E7, 0x6E8 }, { 0x6EA, 0x6ED }, { 0x900, 0x903 }, { 0x93A, 0x93C },
        { 0x93E, 0x94F }, { 0x951, 0x957 }, { 0x962, 0x963 }, { 0x1AB0, 0x1AFF }, { 0x1DC0, 0x1DFF },
        { 0xFE20, 0xFE2F }, { 0x2DE0, 0x2DFF },
        { 0xA66F, 0xA672 }, { 0xA674, 0xA67D }, { 0xA69E, 0xA69F }, { 0xFB1E }, { 0x897, 0x89F }, { 0x8CA, 0x8E1 }, { 0x8E3, 0x8FF }, { 0xA8E0, 0xA8F1 }, { 0xA8FF } },
}

local function expected_class(cp)
    for _, class in ipairs(CLASSES) do
        for i = 2, #class do
            local range = class[i]
            if cp >= range[1] and cp <= (range[2] or range[1]) then return class[1] end
        end
    end
    return "letter"
end

local function observed_class(cp)
    local apart = count("a " .. u(cp) .. " b")
    if apart.quotes == 1 then return "quote" end
    if apart.punct == 1 then return "punct" end
    if apart.digits == 1 then return "digit" end
    if apart.cjk_chars == 1 then return "cjk" end
    if apart.words == 3 then return "letter" end
    local inside = count("a" .. u(cp) .. "b")
    if apart.chars == 2 then return inside.words == 2 and "space" or "invisible" end
    if apart.sentences == 2 then return "stop" end
    return inside.words == 2 and "symbol" or "mark"
end

local function check_classes(first, last)
    for cp = first, last do
        if cp < 0xD800 or cp > 0xDFFF then
            local got, want = observed_class(cp), expected_class(cp)
            if got ~= want then error(string.format("U+%04X: got %s, want %s", cp, got, want)) end
        end
    end
end

return {
    ["classes of characters"] = function()
        -- Every code point has the class of the contract.
        do
            check_classes(0, 0xFFFF)
        end
        -- Classes beyond the first plane.
        do
            for _, edge in ipairs({ 0x10000, 0x1F000, 0x1FAFF, 0x20000, 0x323AF, 0xE0100, 0xE01EF }) do
                check_classes(edge - 2, edge + 2)
            end
            check_classes(0x10FFFE, 0x10FFFF)
        end
    end,
    ["words: apostrophes, hyphens, points and commas"] = function()
        -- Apostrophes and hyphens join.
        do
            for _, word in ipairs({ "don't", "don’t", "well-known", "well‐known", "well‑known",
                "rock'n'roll", "שלום־עולם", "mother-in-law's", "5-year", "e" .. u(0x301) .. "'e" }) do
                check(word, { words = 1, quotes = 0, punct = 0, sentences = 1 })
            end
            check("don't", { chars = 5, wl_hist = hist(16, { [4] = 1 }) })
        end
        -- Apostrophes and hyphens that join nothing.
        do
            check("dogs' tails", { words = 2, quotes = 1 })
            check("'tis", { words = 1, quotes = 1 })
            check("'word'", { words = 1, quotes = 2 })
            check("a--b", { words = 2, punct = 2, chars = 4 })
            check("a-'b", { words = 2, punct = 1, quotes = 1 })
            check("a''b", { words = 2, quotes = 2 })
            check("so-", { words = 1, punct = 1, wl_hist = hist(16, { [2] = 1 }) })
            check("so—then–now", { words = 3, punct = 2 })
            check("a-漢", { words = 1, cjk_chars = 1, punct = 1 })
            check("a-\nb", { words = 2, punct = 1, paragraphs = 2 })
        end
        -- Points and commas join digits only.
        do
            check("1,000.5", { words = 1, digits = 5, punct = 0, chars = 7, wl_hist = hist(16, { [5] = 1 }) })
            check("a.b", { words = 2, punct = 1, sentences = 1 })
            check("1.b", { words = 2, punct = 1, sentences = 1 })
            check("a,1", { words = 2, punct = 1 })
            check("1..2", { words = 2, punct = 2, sentences = 1 })
            check("1, 2", { words = 2, punct = 1, sentences = 1 })
            check("1:2", { words = 2, punct = 1 })
            check("٣.٥", { words = 1, digits = 2, punct = 0 })
        end
        -- What looks like a letter but is not.
        do
            check(u(0x2067) .. "שלום" .. u(0x2069) .. u(0x61C), { words = 1, chars = 4 })
            check("漢" .. u(0xE0100) .. "字", { words = 0, cjk_chars = 2, chars = 2 })
            check("סוף׃ a" .. u(0xFFFD) .. "b " .. u(0xE000), { words = 3, punct = 1 })
            check("￥100 ㈱ 〒 ㎏", { words = 1, digits = 3, cjk_chars = 0 })
            check("ﾊﾟﾝ ハ゛ ゝヽ", { words = 0, cjk_chars = 5 })
            check("a⸺b ︽漢︾", { words = 2, punct = 3 })
        end
    end,
    ["characters that aren't there, loose accents, broken bytes"] = function()
        -- Invisible characters are not there.
        do
            local shy = u(0xAD)
            check("ex" .. shy .. "am" .. u(0x200B) .. "ple", { words = 1, chars = 7, wl_hist = hist(16, { [7] = 1 }) })
            check("don" .. shy .. "’" .. shy .. "t", { words = 1, quotes = 0, chars = 5 })
            check("1" .. shy .. "." .. shy .. "5", { words = 1, punct = 0 })
            check("One." .. shy .. " Two", { sentences = 2 })
            check(shy .. "a" .. shy, { words = 1, chars = 1 })
        end
        -- Loose accents.
        do
            uncommon_in("fr", "été ça août", { { "e" .. u(0x301) .. "te" .. u(0x301), 0 },
                { "E" .. u(0x301) .. "te" .. u(0x301), 0 }, { "c" .. u(0x327) .. "a aou" .. u(0x302) .. "t", 0 },
                { "ete", 1 } })
            uncommon_in("cs", "řeč", { { "r" .. u(0x30C) .. "ec" .. u(0x30C), 0 } })
            uncommon_in("sv", "å", { { "A" .. u(0x30A), 0 } })
            uncommon_in("uk", "йод", { { "и" .. u(0x306) .. "од", 0 } })
        end
        -- Bytes that are not UTF-8 are spaces.
        do
            for _, bad in ipairs({ "\128", "\191", "\192\175", "\193\191", "\224\159\191", "\237\160\128",
                "\240\143\191\191", "\244\144\128\128", "\245\128\128\128", "\255", "\226\130", "\240\159\152" }) do
                check("a" .. bad .. "b", { words = 2, chars = 2 })
                check("a" .. bad, { words = 1, chars = 1 })
                check(bad, ZERO)
            end
            -- The good character after a cut-off one is kept.
            check("\226é", { words = 1, chars = 1, wl_hist = hist(16, { 1 }) })
        end
    end,
    ["sentences: where they end"] = function()
        -- Where a sentence ends.
        do
            check("One. Two! Three? Four… Five؟ Six۔ Seven", { sentences = 7 })
            check("3.14 and v2.x and e.g.this", { sentences = 1 })
            check("Wait... what?!", { sentences = 2 })
            check("... ! ?", { sentences = 0, punct = 5 })
            check("It was 1999. Then", { sentences = 2, words = 4 })
            check("It was 1999.” Then", { sentences = 2, quotes = 1 })
            check("End." .. u(0xA0) .. "Next", { sentences = 2 })
            check("End.\255Next", { sentences = 2 })
            check("End;then", { sentences = 1 })
            check("Mr. Fox", { sentences = 2 })
            check("End.—Next", { sentences = 1 })
        end
        -- Closing quotes and brackets are skipped.
        do
            for _, close in ipairs({ '"', "'", "”", "’", "»", "›", "“", ")", "]", "}", ".)”", "」", "）", "!'\"" }) do
                check("One." .. close .. " Two", { sentences = 2, words = 2 })
                check("One." .. close .. "Two", { sentences = 1, words = 2 })
            end
        end
        -- Footnote numbers after a full stop are skipped.
        do
            for _, note in ipairs({ "[1]", "[12]", "[٣]", "¹", "¹²", "⁴⁰", "”[1]", "[1]”", "[1][2]", "¹)" }) do
                check("One." .. note .. " Two", { sentences = 2 })
                check("One." .. note .. "Two", { sentences = 1 })
                check("One." .. note, { sentences = 1 })
            end
            for _, other in ipairs({ "[a]", "[]", "[1a]", "[1,2]", "[1-2]", "[1 2]", "[1", "(1)", "1", "₁", "[¹]", "[[1]]" }) do
                check("One." .. other .. " Two", { sentences = 1 })
            end
            check("One.[1,000] Two", { words = 3, punct = 3 })
            check("It was 1999.[3] Then", { sentences = 2 })
            -- The number is still a word, in the sentence that it follows.
            check("One two three four five.[1] Two", { words = 7, digits = 1, punct = 3,
                sl_hist = hist(8, { 1, 1 }) })
            check("One¹ two [1] three", { sentences = 1, words = 4 })
            textstats.set_common_words("en", { one = true })
            assert_eq(count("One.[1] Zebra", "en").uncommon_words, 1)
            textstats.set_common_words("en", nil)
        end
        -- Marks that always end a sentence.
        do
            check("一。二！三？四।五", { sentences = 5, cjk_chars = 5, punct = 4 })
            check("「一。」二", { sentences = 2, quotes = 2 })
            check("。。", { sentences = 0 })
            check("one。two", { sentences = 2, words = 2 })
        end
        -- Sentence length buckets.
        do
            local edges = { { 1, 1 }, { 5, 1 }, { 6, 2 }, { 10, 2 }, { 11, 3 }, { 15, 3 }, { 16, 4 }, { 20, 4 },
                { 21, 5 }, { 30, 5 }, { 31, 6 }, { 40, 6 }, { 41, 7 }, { 60, 7 }, { 61, 8 }, { 500, 8 } }
            for _, edge in ipairs(edges) do
                check(string.rep("w ", edge[1]) .. ".", { sl_hist = hist(8, { [edge[2]] = 1 }) })
                check(string.rep("漢", edge[1]), { sl_hist = hist(8, { [edge[2]] = 1 }) })
            end
            check("one two 漢字 three four", { words = 4, cjk_chars = 2, sl_hist = hist(8, { [2] = 1 }) })
        end
    end,
    ["quotes, capitals, paragraphs"] = function()
        -- Quote styles.
        do
            check("\"a\" “b” „c“ «d» ‹e› 「f」 『g』 'h' ‘i’ ‚j‘", { words = 10, quotes = 20, punct = 0 })
        end
        -- Capitals.
        do
            check("AZ ÀÞ × ΑΩ ЀЯ az àþ αω ѐя ԱՖ Ａ", { capitals = 8 })
        end
        -- Paragraphs.
        do
            check("one\ntwo\n\n\nthree\r\n \nfour\n", { paragraphs = 4, sentences = 4, words = 4 })
            check("one\n***\n“”\n漢", { paragraphs = 2, sentences = 2 })
            check("one" .. u(0x2028) .. "two\rthree", { paragraphs = 1, sentences = 1 })
        end
    end,
    ["scripts without spaces, and Korean with them"] = function()
        -- Scripts without spaces.
        do
            check("สวัสดี", { words = 0, cjk_chars = 4, chars = 6, sentences = 1, paragraphs = 1 })
            check("你好，世界。", { words = 0, cjk_chars = 4, chars = 6, punct = 2, sentences = 1 })
            check("コーヒー", { words = 0, cjk_chars = 4 })
            check("がぎ" .. "か" .. u(0x3099), { words = 0, cjk_chars = 3, chars = 4 })
            check("abc漢def", { words = 2, cjk_chars = 1 })
            check("ab" .. u(0xE31) .. "c", { words = 1, chars = 4, wl_hist = hist(16, { [3] = 1 }) })
            check("๑๒", { words = 0, digits = 0, chars = 2 })
            check(u(0x20000), { cjk_chars = 1, words = 0 })
        end
        -- Korean counts words.
        do
            check("오늘은 비가 온다. 집에 있자!", { words = 5, cjk_chars = 0, sentences = 2, chars = 13,
                wl_hist = hist(16, { [2] = 4, [3] = 1 }) })
        end
    end,
    ["whole texts, counted by hand"] = function()
        check(fixture("english.txt"), { words = 17, sentences = 5, paragraphs = 2, quotes = 2, punct = 5,
            digits = 5, capitals = 4, cjk_chars = 0, sl_hist = hist(8, { 5 }) })
        check(fixture("arabic.txt"), { words = 10, sentences = 3, paragraphs = 1, punct = 4, cjk_chars = 0 })
        check(fixture("japanese.txt"), { words = 0, cjk_chars = 20, sentences = 4, paragraphs = 2,
            quotes = 2, punct = 4 })
        check(fixture("mixed.txt"), { words = 5, cjk_chars = 6, sentences = 2, digits = 1, capitals = 3 })
    end,
    ["random input keeps its promises"] = function()
        local seed = 7
        local function random(n)
            seed = (seed * 16807) % 2147483647
            return seed % n
        end
        local parts = { "a", "B", "é", "7", ".", ",", "'", "’", "-", " ", "\n", "\"", ")", "漢", "。", "!", "…",
            u(0xAD), u(0x301), u(0xE31), "☺", "[", "]", "1", "¹", "។", "־", "\255", "\226\130", "한", "ש", "؟" }
        textstats.set_common_words("xx", { a = true })
        for round = 1, 4000 do
            local out = {}
            for i = 1, random(30) do
                out[i] = round % 2 == 0 and string.char(random(256)) or parts[random(#parts) + 1]
            end
            local text = table.concat(out)
            local c = count(text, "xx")
            local shown = string.format("%q", text)
            assert_eq(sum(c.wl_hist), c.words, shown)
            assert_eq(sum(c.sl_hist), c.sentences, shown)
            assert_eq(c.uncommon_words <= c.words, true, shown)
            assert_eq(c.paragraphs <= c.sentences, true, shown)
            assert_eq(c.quotes + c.punct + c.digits + c.cjk_chars + c.capitals <= c.chars, true, shown)
            assert_eq(count(text, "xx"), c, shown)
        end
        textstats.set_common_words("xx", nil)
    end,
    ["uncommon words"] = function()
        -- Which words are uncommon.
        do
            local set = { it = true, well = true, known = true, ["don't"] = true, ["été"] = true, example = true,
                ["co-op"] = true, a = true }
            textstats.set_common_words("en", set)
            local function uncommon(text, want)
                assert_eq(count(text, "en").uncommon_words, want, text)
            end
            uncommon("it well zebra", 1)
            uncommon("It. IT. Zebra.", 1)
            uncommon("it Zebra Well", 0)              -- names inside a sentence
            uncommon("“Zebra it”", 1)                 -- a quote doesn't hide a sentence start
            uncommon("it. Zebra", 1)
            uncommon("it.\nZebra", 1)
            uncommon("7 Zebra", 0)
            uncommon("漢Zebra", 0)
            uncommon("zebra7 7 7th", 0)
            uncommon("don't don’t DON’T", 0)
            uncommon("it's it’s It's", 0)
            uncommon("zebra's", 1)
            uncommon("well-known well‐known well‑known", 0)
            uncommon("well-zebra zebra-well", 2)
            uncommon("co-op op-co", 1)
            uncommon("well-known's", 0)
            uncommon("Été. été", 0)
            uncommon("it Été", 0)
            uncommon("ex" .. u(0xAD) .. "ample " .. u(0xAD) .. "it" .. u(0xAD) .. " a" .. u(0xE31), 0)
            uncommon("a-it漢it", 0)
            uncommon("漢字", 0)
            -- The list itself is left alone.
            local n = 0
            for _ in pairs(set) do n = n + 1 end
            assert_eq(n, 8)
            textstats.set_common_words("en", nil)
        end
        -- Common words need a list for the language.
        do
            assert_eq(count("one two").uncommon_words, nil)
            assert_eq(count("one two", "en").uncommon_words, nil)
            textstats.set_common_words("en-GB", { one = true })
            for _, lang in ipairs({ "en", "EN", "en-US", "en_US", "En-latn-us", " en " }) do
                assert_eq(count("one two", lang).uncommon_words, 1, lang)
            end
            for _, lang in ipairs({ "de", "eng", "", "-en", 5, {} }) do
                assert_eq(count("one two", lang).uncommon_words, nil, tostring(lang))
            end
            assert_eq(count("one two").uncommon_words, nil)
            assert_eq(count("", "en").uncommon_words, 0)
            assert_eq(count(nil, "en").uncommon_words, 0)
            textstats.set_common_words("en", nil)
            assert_eq(count("one two", "en").uncommon_words, nil)
            -- Bad arguments do nothing worse than removing a list.
            textstats.set_common_words(nil, {})
            textstats.set_common_words("en", "one")
            assert_eq(count("one two", "en").uncommon_words, nil)
        end
        -- English is looked up as before.
        do
            uncommon_in("en", "the l homme čapek", { { "the Čapek", 1 }, { "l'homme", 1 },
                { "the l'Homme", 1 }, { "the Homme", 0 } })
        end
        -- Other languages: capitals beyond the counted ones.
        do
            uncommon_in("cs", "čas život", { { "Čas. ČAS. Život.", 0 }, { "čas Čapek čas", 0 }, { "Čapek", 1 } })
            uncommon_in("pl", "łza żona ósmy", { { "Łza. ŻONA. Ósmy.", 0 }, { "łza Łódź", 0 } })
            uncommon_in("hu", "őr űr", { { "Őr. ŐR. Űr.", 0 } })
            uncommon_in("fr", "été œuvre", { { "Été. ŒUVRE.", 0 } })
            uncommon_in("sv", "är över åt", { { "Är. ÖVER. Åt.", 0 } })
            uncommon_in("uk", "ґанок їжа є", { { "Ґанок. ЇЖА. Є.", 0 }, { "їжа Ґалаґан", 0 } })
            uncommon_in("xx", "ș ÿ ž", { { "Ș. Ÿ. Ž.", 0 } })
            -- They still aren't in the count of capitals.
            assert_eq(count("Čas Łza Ő Ά Ґ İ", "cs").capitals, 0)
        end
    end,
    ["sentences in other scripts"] = function()
        -- Greek has its own question mark and semicolon.
        do
            local question, dot = u(0x37E), u(0x387)
            for _, mark in ipairs({ ";", question }) do
                check("Τι κάνεις" .. mark .. " Καλά.", { sentences = 2, words = 3, punct = 2, chars = 14 }, "el")
                check("«Τι" .. mark .. "» Καλά", { sentences = 2, quotes = 2 }, "el-GR")
                check("Τι" .. mark .. "τι", { sentences = 1, words = 2, punct = 1 }, "el")
            end
            check("τι" .. dot .. " τι" .. dot .. "τι", { sentences = 1, words = 3, punct = 2, chars = 8,
                wl_hist = hist(16, { [2] = 3 }) }, "el")
            uncommon_in("el", "τι", { { "Τι; Άλογο", 1 }, { "Τι" .. question .. " Άλογο", 1 },
                { "Τι" .. dot .. " Άλογο", 0 } })
            -- Only there.
            for _, lang in ipairs({ "en", "fr" }) do
                check("one; two", { sentences = 1, punct = 1 }, lang)
                check("one" .. question .. " two" .. dot, { sentences = 1, words = 2, punct = 0, chars = 8 }, lang)
            end
            check("one; two", { sentences = 1 })
        end
        -- Khmer, Myanmar and Tibetan full stops.
        do
            check("កខ។គ៕ឃ", { sentences = 3, cjk_chars = 4, punct = 0, chars = 6, words = 0 })
            check("က။ခ", { sentences = 2, cjk_chars = 2, punct = 0 })
            check("ཀ།ཁ༎ག", { sentences = 3, cjk_chars = 3, punct = 0 })
            check("က၊ခ", { sentences = 1 })
            check("ក word។ ខ", { sentences = 2, words = 1, cjk_chars = 2 })
            check("។។", { sentences = 0, chars = 2 })
        end
    end,
    ["looking up in the way of the language"] = function()
        -- German nouns are looked up.
        do
            uncommon_in("de", "das haus ist groß über", { { "Das Haus ist groß. Über", 0 }, { "das Ungetüm ist", 1 },
                { "das Haus-Haus", 0 } })
        end
        -- Turkish i with and without a dot.
        do
            uncommon_in("tr", "ılık iyi", { { "Ilık. ILIK. İyi. İYİ. I" .. u(0x307) .. "yi.", 0 },
                { "Iyi. İlık.", 2 } })
            uncommon_in("xx", "iyi", { { "Iyi. İyi. İYİ.", 0 } })
        end
        -- Elisions are split.
        do
            uncommon_in("fr", "l homme aujourd hui qu il y a", {
                { "l'homme l’homme L'homme. L’HOMME.", 0 }, { "aujourd’hui qu'il", 0 }, { "y a-t-il", 1 },
                { "l'abeille", 1 }, { "d'homme", 1 },
                { "il l'Europe l’Église", 0 },          -- names
            })
            uncommon_in("it", "dell ambiente c è", { { "dell'ambiente dell’ambiente c’è C’È", 0 } })
            uncommon_in("nl", "foto zo n", { { "foto's zo’n", 0 } })
            -- A list may hold the whole word, too.
            uncommon_in("fr", "aujourd'hui", { { "aujourd'hui aujourd’hui", 0 } })
        end
        -- Greek is looked up without accents.
        do
            uncommon_in("el", "ανθρωποσ και οταν προιον αλλ η", {
                { "Άνθρωπος. ΑΝΘΡΩΠΟΣ. άνθρωπος", 0 },
                { "Ἄνθρωπος ἄνθρωπος. Ὅταν ὅταν. ᾗ", 0 },
                { "προϊόν ΠΡΟΪΌΝ. προι" .. u(0x308) .. "ο" .. u(0x301) .. "ν", 0 },
                { "ἀλλ’ ἀλλ" .. u(0x1FBD) .. " καὶ κα" .. u(0x3B9) .. u(0x342), 0 },
                { "όταν Ήλιος όταν Ἥλιος", 0 },         -- names
                { "άλογο", 1 },
            })
        end
        -- Greek, Cyrillic and Hebrew words in a list.
        do
            textstats.set_common_words("xx", { ["αω"] = true, ["ωρ"] = true, ["ёж"] = true, ["яп"] = true,
                ["ѐџ"] = true, ["של"] = true, ["ום"] = true, ["כל־כך"] = true })
            assert_eq(count("Αω. ΑΩ. Ωρ. ΩΡ. Ёж. ЁЖ. Яп. ЯП. ЀЏ.", "xx").uncommon_words, 0)
            assert_eq(count("Αβ. Жж. αω Жж", "xx").uncommon_words, 2)
            assert_eq(count("של־ום כל־כך", "xx").uncommon_words, 0)
            assert_eq(count("של־כך", "xx").uncommon_words, 1)
            textstats.set_common_words("xx", nil)
        end
        -- Hindi without the dot below.
        do
            uncommon_in("hi", "फिल्म लडका है बाजार", {
                { "फ़िल्म " .. u(0x95E) .. "िल्म फिल्म", 0 },
                { "लड़का " .. "ल" .. u(0x95C) .. "का", 0 },
                { "बाज़ार है।", 0 },
                { "है।है॥", 0 },
                { "ल" .. u(0x200D) .. "डका", 0 },
                { "नदी", 1 },
            })
        end
        -- Russian without ё, Ukrainian with its apostrophe.
        do
            uncommon_in("ru", "еще елка", { { "ещё еще ЕЩЁ. Ёлка. е" .. u(0x308) .. "лка", 0 } })
            uncommon_in("ru", "еще", { { "еще" .. u(0x301), 0 } })
            uncommon_in("uk", "п'ять м'яч її", { { "п'ять п’ять пʼять П’ЯТЬ. М’яч. і" .. u(0x308) .. "і" .. u(0x308), 0 } })
            uncommon_in("uk", "п ять", { { "п'ять", 1 } })
        end
    end,
}
