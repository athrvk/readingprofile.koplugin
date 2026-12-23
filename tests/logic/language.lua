-- SPDX-License-Identifier: AGPL-3.0-or-later
local language = require("readingprofile_language")

local function utf8(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

-- n letters, the code point cp repeated
local function letters(cp, n) return utf8(cp):rep(n) end

local LATIN, DEVA, CYRL, GREEK, HAN, KANA = 0x61, 0x915, 0x43A, 0x3BA, 0x6C34, 0x304B

local english = "The little boat drifted past the quiet harbour while the children watched it go."
local hindi = "सुबह की हल्की धूप में बच्चे बगीचे में खेल रहे थे और उनकी हँसी दूर तक सुनाई दे रही थी। "
    .. "माँ ने खिड़की से देखा और मुस्कुराकर चाय का प्याला उठाया।"

local function each(cases)
    for _, c in ipairs(cases) do
        assert_eq(language.of(c[1], c[3]), c[2], "stated " .. tostring(c[1]))
    end
end

return {
    ["the stated language: codes in every form"] = function()
        -- The first part of the stated language, lower case.
        do
            each({ { "en", "en" }, { "en-US", "en" }, { "EN_us", "en" }, { "  fr  ", "fr" },
                { "zh-Hant-TW", "zh" }, { "de;fr", "de" }, { "pt, es", "pt" } })
        end
        -- Three-letter codes, both forms.
        do
            for long, short in pairs({ eng = "en", hin = "hi", ger = "de", deu = "de", fre = "fr", fra = "fr",
                dut = "nl", nld = "nl", chi = "zh", zho = "zh", gre = "el", ell = "el", per = "fa", fas = "fa",
                cze = "cs", ces = "cs", rum = "ro", ron = "ro", slo = "sk", slk = "sk", ice = "is", isl = "is",
                alb = "sq", sqi = "sq", arm = "hy", hye = "hy", baq = "eu", eus = "eu", bur = "my", mya = "my",
                geo = "ka", kat = "ka", mac = "mk", mkd = "mk", mao = "mi", mri = "mi", may = "ms", msa = "ms",
                tib = "bo", bod = "bo",
                aym = "ay", jav = "jv", sun = "su", wel = "cy", cym = "cy", jpn = "ja", mar = "mr", SPA = "es" }) do
                assert_eq(language.of(long), short, long)
                assert_eq(language.of(long:upper() .. "-XX"), short, long)
            end
        end
        -- Nothing stated.
        do
            for _, stated in ipairs({ "", " ", "und", "UND", "mul", "zxx", "mis", "English", "not specified", "unknown", "x",
                "x-default", "12", "en1", "Română", "-en", "é" }) do
                assert_eq(language.of(stated), nil, stated)
            end
            for _, stated in ipairs({ 7, true, {}, print, 0 / 0 }) do
                assert_eq(language.of(stated), nil)
            end
            assert_eq(language.of(nil), nil)
            assert_eq(language.of(nil, nil), nil)
        end
    end,
    ["how much text decides"] = function()
        -- Under 50 letters decides nothing.
        do
            each({ { "en", "en", letters(DEVA, 49) }, { "en", "hi", letters(DEVA, 50) },
                { nil, nil, letters(DEVA, 49) }, { nil, "hi", letters(DEVA, 50) },
                -- spaces, digits, punctuation and vowel signs are no letters
                { "en", "en", letters(DEVA, 49) .. (" 12 ।॥ ,.!? ×÷µ ०१२ "):rep(9) .. letters(0x93F, 30)
                    .. letters(0x94D, 30) .. letters(0x301, 30) .. letters(0xE31, 30) .. letters(0x30FB, 30)
                    .. letters(0x60C, 30) .. letters(0x1F600, 30) } })
        end
        -- Most means more than half.
        do
            each({ { "en", "en", letters(LATIN, 50) .. letters(DEVA, 50) },
                { "en", "hi", letters(LATIN, 50) .. letters(DEVA, 51) },
                { "hi", "hi", letters(LATIN, 50) .. letters(DEVA, 50) },
                { "hi", nil, letters(LATIN, 51) .. letters(DEVA, 50) },
                { nil, nil, letters(LATIN, 50) .. letters(DEVA, 50) },
                -- no script has most letters: the stated language stays
                { "en", "en", letters(LATIN, 30) .. letters(CYRL, 40) .. letters(GREEK, 30) },
                { nil, nil, letters(LATIN, 30) .. letters(CYRL, 40) .. letters(GREEK, 30) } })
        end
    end,
    ["real sentences"] = function()
        each({ { nil, nil, english }, { "en", "en", english }, { "hi", nil, english },
            { nil, "hi", hindi }, { "en", "hi", hindi }, { "hi-IN", "hi", hindi } })
    end,
    ["a stated language stays while the script fits it"] = function()
        -- Languages that share a script are kept.
        do
            for stated, cp in pairs({ mr = DEVA, ne = DEVA, sa = DEVA, hi = DEVA, uk = CYRL, bg = CYRL,
                be = CYRL, mk = CYRL, ru = CYRL, fa = 0x628, ur = 0x628, ps = 0x628, yi = 0x5D0, as = 0x995 }) do
                assert_eq(language.of(stated, letters(cp, 80)), stated, stated)
            end
        end
        -- Languages with several scripts.
        do
            local scripts = { sr = { CYRL, LATIN }, bs = { CYRL, LATIN }, pa = { 0xA15, 0x628 },
                ja = { KANA, HAN }, ko = { 0xD55C, HAN }, kk = { CYRL, LATIN, 0x628 },
                uz = { CYRL, LATIN, 0x628 }, az = { CYRL, LATIN, 0x628 }, mn = { CYRL, 0x1820 },
                ms = { LATIN, 0x628 }, ku = { LATIN, 0x628, CYRL }, sd = { 0x628, DEVA },
                sa = { DEVA, 0x995, 0xB95, LATIN } }
            for stated, list in pairs(scripts) do
                for _, cp in ipairs(list) do
                    assert_eq(language.of(stated, letters(cp, 80)), stated, stated .. " " .. cp)
                end
            end
            each({ { "sr", "sr", letters(CYRL, 40) .. letters(LATIN, 40) .. letters(GREEK, 30) } })
        end
        -- A code without a script here is believed.
        do
            each({ { "haw", "haw" }, { "xx", "xx", letters(CYRL, 80) }, { "got", "got", letters(GREEK, 80) } })
        end
        -- Quoted foreign words don't flip the result.
        do
            each({ { "en", "en", english .. " नमस्ते दोस्त " .. english },
                { "hi", "hi", hindi .. " the harbour " },
                { nil, "hi", hindi .. " OK " } })
        end
    end,
    ["a language found before gives way only to a clear answer"] = function()
        local two_fifths = letters(DEVA, 40) .. letters(LATIN, 60)
        each_case({
            { "a book in two languages: the first answer", nil, "en", two_fifths, "en" },
            { "and the later ones", "hi", "en", two_fifths, "hi" },
            { "it was wrong", "en", "en", hindi, "hi" }, { "a page in another", "hi", "en", english, "en" },
            { "too little text", "hi", "en", "No.", "hi" }, { "no text", "hi", nil, nil, "hi" },
            { "nothing better is known", "hi", nil, english, "hi" }, { "nothing at all", nil, nil, english, nil },
        }, function(row) assert_eq(language.settled(row[2], row[3], row[4]), row[5]) end)
    end,
    ["the script decides when nothing is stated"] = function()
        -- The script decides when nothing is stated.
        do
            for lang, cp in pairs({ hi = DEVA, ko = 0xD55C, ja = KANA, zh = HAN, el = GREEK, he = 0x5D0,
                ar = 0x628, ru = CYRL, th = 0xE01, bn = 0x995, pa = 0xA15, gu = 0xA95, ["or"] = 0xB15,
                ta = 0xB95, te = 0xC15, kn = 0xC95, ml = 0xD15, si = 0xD9A, lo = 0xE81, bo = 0xF40,
                my = 0x1000, ka = 0x10D0, hy = 0x561, am = 0x1200, km = 0x1780, dv = 0x780, mn = 0x1820 }) do
                assert_eq(language.of(nil, letters(cp, 60)), lang, lang)
                assert_eq(language.of("und", letters(cp, 60)), lang, lang)
                assert_eq(language.of("en", letters(cp, 60)), lang, lang)
            end
            assert_eq(language.of(nil, letters(0x20000, 60)), "zh")
            assert_eq(language.of("ja", letters(LATIN, 60)), nil)
            assert_eq(language.of("ru", letters(LATIN, 60)), nil)
        end
        -- A script without a main language gives none.
        do
            each({ { "en", nil, letters(0x13A0, 80) }, { nil, nil, letters(0x13A0, 80) },
                { "chr", "chr", letters(0x13A0, 80) },
                -- its letters still count against the others
                { nil, nil, letters(0x13A0, 50) .. letters(DEVA, 50) } })
        end
    end,
    ["Han and kana"] = function()
        each({
            -- a Chinese page quoting a little kana
            { nil, "zh", letters(HAN, 91) .. letters(KANA, 9) },
            { "zh", "zh", letters(HAN, 91) .. letters(KANA, 9) },
            -- one tenth of kana among Han and kana is Japanese, if nothing says otherwise
            { nil, "ja", letters(HAN, 90) .. letters(KANA, 10) },
            -- a Japanese page with much Han
            { nil, "ja", letters(HAN, 60) .. letters(KANA, 40) },
            { "en", "ja", letters(HAN, 45) .. letters(KANA, 45) .. letters(LATIN, 10) },
            { "ja", "ja", letters(HAN, 80) },
            -- stated zh changes only when kana alone is most of the letters
            { "zh", "zh", letters(HAN, 50) .. letters(KANA, 50) },
            { "zh", "ja", letters(HAN, 49) .. letters(KANA, 51) },
            { "zh", "zh", letters(HAN, 45) .. letters(KANA, 20) .. letters(LATIN, 35) },
            -- Korean with some Han
            { nil, "ko", letters(0xD55C, 60) .. letters(HAN, 20) },
        })
    end,
    ["what isn't text: broken UTF-8 and random bytes"] = function()
        -- Broken UTF-8 is skipped.
        do
            local bad = "\128\191\192\175\193\255\254\224\128\128\237\160\128\240\128\128\128\244\144\128\128"
            each({ { "en", "hi", (bad .. utf8(DEVA)):rep(50) },
                { "en", "en", (bad .. utf8(DEVA)):rep(49) .. bad },
                { "en", "en", bad:rep(100) },
                -- cut off in the middle of a character, at the end and before ASCII
                { "en", "en", letters(LATIN, 60) .. "\224\164" },
                { nil, "hi", letters(DEVA, 60) .. "\240\160a\224" .. "a\195" } })
        end
        -- Random bytes never raise.
        do
            math.randomseed(5)
            for _ = 1, 300 do
                local bytes = {}
                for i = 1, math.random(200) do bytes[i] = string.char(math.random(0, 255)) end
                local s = table.concat(bytes)
                local got = language.of(s, s)
                assert_eq(got == nil or type(got) == "string", true)
                language.of("en", s)
            end
        end
    end,
}
