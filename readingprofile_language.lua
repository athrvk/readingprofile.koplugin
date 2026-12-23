-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Which language is a book really in? Books often state none, or a wrong one.
Pure: no KOReader imports.

    local language = require("readingprofile_language")
    local lang = language.of(stated, text)   -- "en", "hi", ... or nil
    language.settled(saved, stated, text)    -- the same, for a book that had `saved` before

The rule: docs/contracts.md, "readingprofile_language.lua". The letters of the
text are counted by script. The stated language stays unless most letters are in
a script it isn't written in; then, or when nothing is stated, a script with
most letters names its main language.
]]

local ffi = require("ffi")

local byte, find, lower = string.byte, string.find, string.lower

local language = {}

local MIN_LETTERS = 50
-- Japanese is written in kana and Han together. Below this share of kana among
-- the two, the kana is taken for quoted words and the text for Chinese.
local KANA_SHARE = 0.1
-- What a book was taken for stays while this share of the letters fits it. A book in two
-- languages would else change with every size of its letters.
local STAY_SHARE = 1 / 3

-- Stated language ---------------------------------------------------------------

-- ISO 639-2 codes, both forms where there are two, to ISO 639-1. A three-letter
-- code that isn't here stays as it is. The last three are withdrawn codes.
local TWO_LETTERS = {}
for long, short in ([[
    afr af alb sq sqi sq amh am ara ar arm hy hye hy asm as aze az bak ba baq eu eus eu bel be ben bn
    bos bs bre br bul bg bur my mya my cat ca chi zh zho zh cos co cze cs ces cs dan da div dv dut nl
    nld nl dzo dz eng en epo eo est et fao fo fij fj fin fi fre fr fra fr fry fy geo ka kat ka ger de
    deu de gla gd gle ga glg gl gre el ell el grn gn guj gu hat ht hau ha heb he hin hi hrv hr hun hu
    ibo ig ice is isl is ind id ita it jpn ja kan kn kas ks kaz kk khm km kin rw kir ky kor ko kur ku
    lao lo lat la lav lv lit lt ltz lb mac mk mkd mk mal ml mao mi mri mi mar mr may ms msa ms mlg mg
    mlt mt mon mn nep ne nno nn nob nb nor no nya ny oci oc ori or orm om pan pa per fa fas fa pol pl
    por pt pus ps que qu rum ro ron ro rus ru san sa sin si slo sk slk sk slv sl smo sm sna sn snd sd
    som so sot st spa es srp sr swa sw swe sv tam ta tat tt tel te tgk tg tgl tl tha th tib bo bod bo
    tir ti ton to tuk tk tur tr uig ug ukr uk urd ur uzb uz vie vi wel cy cym cy wol wo xho xh yid yi
    yor yo zul zu
    aym ay jav jv sun su roh rm sme se kal kl lin ln lug lg tsn tn tso ts ssw ss ven ve run rn ewe ee
    aka ak twi tw bam bm ful ff kik ki oss os chv cv che ce abk ab srd sc cor kw tah ty iku iu nav nv
    vol vo ido io ina ia
    cmn zh  scc sr  scr hr
    iw he  in id  ji yi
]]):gmatch("(%a+)%s+(%a+)") do
    TWO_LETTERS[long] = short
end

-- "no particular language"
local NOTHING = { und = true, mul = true, zxx = true, mis = true }

-- The first part of the stated language as a code, or nil if nothing is stated.
-- Only codes count: a longer word such as "English" states nothing.
local function code(stated)
    if type(stated) ~= "string" then return nil end
    local _, last, part = find(stated, "^%s*(%a+)")
    if not part or #part < 2 or #part > 3 then return nil end
    -- A digit or a letter beyond ASCII right after it: not a code after all.
    local after = byte(stated, last + 1)
    if after and (after >= 128 or (after >= 48 and after <= 57)) then return nil end
    -- Several words, such as "not specified", are a remark.
    if find(stated, "^%s+%S", last + 1) then return nil end
    part = lower(part)
    if NOTHING[part] then return nil end
    return TWO_LETTERS[part] or part
end

-- Scripts ----------------------------------------------------------------------

-- { name, main language or false, first, last, first, last, ... }: the letters
-- of each script. Marks, digits and punctuation are left out.
local SCRIPTS = {
    { "Latn", false, 0x41, 0x5A, 0x61, 0x7A, 0xAA, 0xAA, 0xBA, 0xBA, 0xC0, 0xD6, 0xD8, 0xF6, 0xF8, 0x2AF,
        0x1E00, 0x1EFF, 0xFB00, 0xFB06, 0xFF21, 0xFF3A, 0xFF41, 0xFF5A },
    { "Grek", "el", 0x370, 0x373, 0x376, 0x377, 0x37A, 0x37D, 0x37F, 0x37F, 0x386, 0x386, 0x388, 0x3FF,
        0x1F00, 0x1FBC, 0x1FC2, 0x1FCC, 0x1FD0, 0x1FDB, 0x1FE0, 0x1FEC, 0x1FF2, 0x1FFC },
    { "Cyrl", "ru", 0x400, 0x481, 0x48A, 0x52F },
    { "Armn", "hy", 0x531, 0x556, 0x560, 0x588 },
    { "Hebr", "he", 0x5D0, 0x5EA, 0x5EF, 0x5F2, 0xFB1D, 0xFB1D, 0xFB1F, 0xFB4F },
    { "Arab", "ar", 0x620, 0x64A, 0x66E, 0x66F, 0x671, 0x6D3, 0x6D5, 0x6D5, 0x6EE, 0x6EF, 0x6FA, 0x6FC,
        0x6FF, 0x6FF, 0x750, 0x77F, 0x8A0, 0x8C9, 0xFB50, 0xFD3D, 0xFD50, 0xFDFB, 0xFE70, 0xFEFC },
    { "Thaa", "dv", 0x780, 0x7A5, 0x7B1, 0x7B1 },
    { "Deva", "hi", 0x904, 0x939, 0x93D, 0x93D, 0x950, 0x950, 0x958, 0x961, 0x971, 0x97F },
    { "Beng", "bn", 0x985, 0x9B9, 0x9BD, 0x9BD, 0x9CE, 0x9CE, 0x9DC, 0x9E1, 0x9F0, 0x9F1 },
    { "Guru", "pa", 0xA05, 0xA39, 0xA59, 0xA5E, 0xA72, 0xA74 },
    { "Gujr", "gu", 0xA85, 0xAB9, 0xABD, 0xABD, 0xAD0, 0xAD0, 0xAE0, 0xAE1, 0xAF9, 0xAF9 },
    { "Orya", "or", 0xB05, 0xB39, 0xB3D, 0xB3D, 0xB5C, 0xB61, 0xB71, 0xB71 },
    { "Taml", "ta", 0xB83, 0xBB9, 0xBD0, 0xBD0 },
    { "Telu", "te", 0xC05, 0xC39, 0xC3D, 0xC3D, 0xC58, 0xC61 },
    { "Knda", "kn", 0xC85, 0xCB9, 0xCBD, 0xCBD, 0xCDD, 0xCE1 },
    { "Mlym", "ml", 0xD05, 0xD3A, 0xD3D, 0xD3D, 0xD4E, 0xD4E, 0xD54, 0xD56, 0xD5F, 0xD61, 0xD7A, 0xD7F },
    { "Sinh", "si", 0xD85, 0xDC6 },
    { "Thai", "th", 0xE01, 0xE30, 0xE32, 0xE33, 0xE40, 0xE46 },
    { "Laoo", "lo", 0xE81, 0xEB0, 0xEB2, 0xEB3, 0xEBD, 0xEBD, 0xEC0, 0xEC6, 0xEDC, 0xEDF },
    { "Tibt", "bo", 0xF40, 0xF6C },
    { "Mymr", "my", 0x1000, 0x102A, 0x103F, 0x103F, 0x1050, 0x1055 },
    { "Geor", "ka", 0x10A0, 0x10FA, 0x10FC, 0x10FF, 0x1C90, 0x1CBF, 0x2D00, 0x2D2D },
    { "Hang", "ko", 0x1100, 0x11FF, 0x3131, 0x318E, 0xAC00, 0xD7A3 },
    { "Ethi", "am", 0x1200, 0x135A, 0x1380, 0x138F },
    { "Khmr", "km", 0x1780, 0x17B3 },
    { "Mong", "mn", 0x1820, 0x1878 },
    { "Kana", "ja", 0x3041, 0x3096, 0x309D, 0x309F, 0x30A1, 0x30FA, 0x30FC, 0x30FF, 0x31F0, 0x31FF,
        0xFF66, 0xFF9D },
    { "Hani", "zh", 0x3005, 0x3005, 0x3007, 0x3007, 0x3400, 0x4DBF, 0x4E00, 0x9FFF, 0xF900, 0xFAFF },
    -- Letters of some further scripts: they only count against the others.
    { "Zzzz", false, 0x710, 0x72F, 0x7CA, 0x7EA, 0x13A0, 0x13F5, 0x1401, 0x166C, 0x1C5A, 0x1C77,
        0x2C80, 0x2CE4, 0x2D30, 0x2D67, 0xA000, 0xA48C, 0xA500, 0xA60B, 0xABC0, 0xABE2 },
}

-- PLANE holds the script of U+0000 to U+FFFF, one byte each, 0 = no letter.
local ID, MAIN, PLANE = {}, {}, nil
do
    local plane = ffi.new("uint8_t[65536]")
    for id, script in ipairs(SCRIPTS) do
        ID[script[1]], MAIN[id] = id, script[2]
        for i = 3, #script, 2 do
            ffi.fill(plane + script[i], script[i + 1] - script[i] + 1, id)
        end
    end
    PLANE = ffi.string(plane, 65536)
end
local LATN, KANA, HANI = ID.Latn, ID.Kana, ID.Hani

-- The scripts each language is usually written in. A language that isn't here
-- is believed whatever the letters are, so leave out what isn't sure.
local WRITTEN_IN = {}
for scripts, langs in pairs({
    ["Latn"] = "af ay br ca co cs cy da de en eo es et eu fi fil fj fo fr fy ga gd gl gn haw ht hr hu "
        .. "id ig is it la lb lt lv mg mi mt nb nl nn no ny oc om pl pt qu ro rw sk sl sm sn so sq st "
        .. "sv sw tl to tr vi xh yo zu",
    ["Cyrl"] = "ba bg mk ru uk",
    ["Cyrl Latn"] = "be bs sh sr",
    ["Cyrl Latn Arab"] = "az kk ku ky tg tk tt ug uz",
    ["Cyrl Mong"] = "mn",
    ["Latn Arab"] = "ha ms wo",
    ["Grek"] = "el grc",
    ["Hebr"] = "he yi",
    ["Hebr Latn"] = "lad",
    ["Arab"] = "ar fa ps ur",
    ["Arab Deva"] = "ks sd",
    ["Deva"] = "awa bho hi mai mr ne",
    ["Deva Latn Knda"] = "kok",
    ["Deva Beng Guru Gujr Orya Taml Telu Knda Mlym Sinh Latn"] = "sa",
    ["Beng"] = "as bn",
    ["Guru Arab"] = "pa",
    ["Gujr"] = "gu",
    ["Orya"] = "or",
    ["Taml"] = "ta",
    ["Telu"] = "te",
    ["Knda"] = "kn",
    ["Mlym"] = "ml",
    ["Sinh"] = "si",
    ["Thai"] = "th",
    ["Laoo"] = "lo",
    ["Tibt"] = "bo dz",
    ["Mymr"] = "my",
    ["Khmr"] = "km",
    ["Geor"] = "ka",
    ["Armn"] = "hy",
    ["Ethi"] = "am ti",
    ["Thaa"] = "dv",
    ["Hang Hani"] = "ko",
    ["Kana Hani"] = "ja",
    ["Hani"] = "yue zh",
}) do
    local ids = {}
    for name in scripts:gmatch("%a+") do ids[#ids + 1] = ID[name] end
    for lang in langs:gmatch("%a+") do WRITTEN_IN[lang] = ids end
end

-- Counting ---------------------------------------------------------------------

-- Letters of text by script id, and their sum. One pass over the bytes; a byte
-- that isn't valid UTF-8 is skipped.
local function count_letters(text)
    local counts = {}
    for id = 1, #SCRIPTS do counts[id] = 0 end
    local total = 0
    local i, size = 1, #text
    while i <= size do
        local b = byte(text, i)
        local id = 0
        if b < 0x80 then
            if (b >= 0x41 and b <= 0x5A) or (b >= 0x61 and b <= 0x7A) then id = LATN end
            i = i + 1
        else
            local length, cp, lowest = 1, nil, nil
            if b >= 0xC2 and b <= 0xDF then
                length, cp, lowest = 2, b - 0xC0, 0x80
            elseif b >= 0xE0 and b <= 0xEF then
                length, cp, lowest = 3, b - 0xE0, 0x800
            elseif b >= 0xF0 and b <= 0xF4 then
                length, cp, lowest = 4, b - 0xF0, 0x10000
            end
            for at = i + 1, i + length - 1 do
                local next_byte = byte(text, at)
                if not next_byte or next_byte < 0x80 or next_byte > 0xBF then
                    cp = nil
                    break
                end
                cp = cp * 64 + next_byte - 0x80
            end
            -- Not a longer spelling than needed, not half a surrogate pair.
            if cp and cp >= lowest and (cp < 0xD800 or cp > 0xDFFF) and cp <= 0x10FFFF then
                if cp < 0x10000 then
                    id = byte(PLANE, cp + 1)
                elseif cp >= 0x20000 and cp <= 0x323AF then
                    id = HANI
                end
                i = i + length
            else
                i = i + 1
            end
        end
        if id ~= 0 then
            counts[id] = counts[id] + 1
            total = total + 1
        end
    end
    return counts, total
end

-- Decision ---------------------------------------------------------------------

-- The main language of the script that has most letters. false if that script
-- names none (Latin, and those of SCRIPTS without one); nil if no script has
-- most letters.
local function main_language(counts, total)
    local cjk = counts[KANA] + counts[HANI]
    if cjk * 2 > total then
        return counts[KANA] >= KANA_SHARE * cjk and "ja" or "zh"
    end
    for id = 1, #SCRIPTS do
        if counts[id] * 2 > total then return MAIN[id] end
    end
    return nil
end

-- stated: what the book says, any form. text: a page of it, or nil.
-- Returns a language code in lower case, or nil if unknown. Never raises.
function language.of(stated, text)
    local lang = code(stated)
    if type(text) ~= "string" then return lang end
    local scripts = lang and WRITTEN_IN[lang]
    if lang and not scripts then return lang end

    local counts, total = count_letters(text)
    if total < MIN_LETTERS then return lang end

    if lang then
        local own = 0
        for _, id in ipairs(scripts) do own = own + counts[id] end
        -- A Chinese book may quote kana; only mostly-kana text is Japanese.
        if lang == "zh" and counts[KANA] * 2 <= total then own = own + counts[KANA] end
        if own * 2 >= total then return lang end
    end

    local main = main_language(counts, total)
    if main then return main end
    if main == false then return nil end
    return lang
end

function language.settled(saved, stated, text)
    local scripts = saved and WRITTEN_IN[saved]
    if scripts and type(text) == "string" then
        local counts, total = count_letters(text)
        local own = 0
        for _, id in ipairs(scripts) do own = own + counts[id] end
        if total < MIN_LETTERS or own >= STAY_SHARE * total then return saved end
    end
    return language.of(stated, text) or saved
end

return language
