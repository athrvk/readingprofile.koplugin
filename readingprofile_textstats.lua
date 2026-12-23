-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Turns the text of a page into counts, for any language. Pure: no KOReader
imports.

    local textstats = require("readingprofile_textstats")
    textstats.set_common_words("en", { ["the"] = true })
    local counts = textstats.count(text, "en-US")

What every count means, and which characters belong to which class:
docs/contracts.md, "readingprofile_textstats.lua". When any count changes its
meaning, raise FEATURE_VERSION.

This runs on every page turn, on slow devices. So count() makes one pass over
the bytes and builds no strings, except to look a word up in a word list.
]]

local ffi = require("ffi")

local byte, char, find, gsub, lower, sub = string.byte, string.char, string.find, string.gsub, string.lower, string.sub

local textstats = { FEATURE_VERSION = 1 }

-- Character classes ----------------------------------------------------------

-- The classes of the contract, some of them split up so that the loop needs
-- only this one number. The order matters: DIGIT and up can be in a word.
local SPACE        = 1
local NEWLINE      = 2
local INVISIBLE    = 3
local MARK         = 4   -- of the scripts without spaces: counts in chars only
local MARK_STOP    = 5   -- the same, but always ends a sentence
local CJK          = 6   -- letters of all scripts without spaces
local PUNCT        = 7
local PUNCT_CLOSE  = 8   -- closing brackets
local TERMINATOR   = 9   -- ends a sentence if a space follows
local FULL_STOP    = 10  -- always ends a sentence
local QUOTE        = 11  -- only opens a quote
local QUOTE_CLOSE  = 12  -- closes a quote in at least one language
local APOSTROPHE   = 13  -- a closing quote, or a joiner between letters
local HYPHEN       = 14  -- punctuation, or a joiner between letters
local POINT        = 15  -- a terminator, or a joiner between digits
local COMMA        = 16  -- punctuation, or a joiner between digits
local SYMBOL       = 17
local SUPERSCRIPT  = 18  -- a symbol: a superscript digit
local DIGIT        = 19
local COMBINING    = 20
local LETTER       = 21
local CAPITAL      = 22
local CAPITAL_MORE = 23  -- marks a name like CAPITAL, but isn't in `capitals`

-- { class, first, last, first, last, ... }. A later line wins over an earlier
-- one, so this is the contract's list from the bottom up. What isn't listed is
-- a letter.
local RANGES = {
    { CAPITAL, 0x41, 0x5A, 0xC0, 0xDE, 0x391, 0x3A9, 0x400, 0x42F },
    { COMBINING, 0x300, 0x36F, 0x1AB0, 0x1AFF, 0x1DC0, 0x1DFF, 0xFE20, 0xFE2F,          -- Latin, Greek
        0x483, 0x489, 0x2DE0, 0x2DFF, 0xA66F, 0xA672, 0xA674, 0xA67D, 0xA69E, 0xA69F,  -- Cyrillic
        0x591, 0x5BD, 0x5BF, 0x5BF, 0x5C1, 0x5C2, 0x5C4, 0x5C5, 0x5C7, 0x5C7,          -- Hebrew
        0xFB1E, 0xFB1E,
        0x610, 0x61A, 0x64B, 0x65F, 0x670, 0x670, 0x6D6, 0x6DC, 0x6DF, 0x6E4,          -- Arabic
        0x6E7, 0x6E8, 0x6EA, 0x6ED, 0x897, 0x89F, 0x8CA, 0x8E1, 0x8E3, 0x8FF,
        0x900, 0x903, 0x93A, 0x93C, 0x93E, 0x94F, 0x951, 0x957, 0x962, 0x963,          -- Devanagari
        0xA8E0, 0xA8F1, 0xA8FF, 0xA8FF },
    { DIGIT, 0x30, 0x39, 0x660, 0x669, 0x6F0, 0x6F9, 0x966, 0x96F, 0xFF10, 0xFF19 },
    { MARK, 0xE00, 0xFFF, 0x1000, 0x109F, 0x1780, 0x17FF, 0x3099, 0x309C, 0xFF9E, 0xFF9F },
    { MARK_STOP, 0x17D4, 0x17D5, 0x104B, 0x104B, 0xF0D, 0xF0E },                       -- Khmer, Myanmar, Tibetan
    { CJK, 0xE01, 0xE30, 0xE32, 0xE33, 0xE40, 0xE46,                                   -- Thai
        0xE81, 0xEB0, 0xEB2, 0xEB3, 0xEBD, 0xEBD, 0xEC0, 0xEC6, 0xEDC, 0xEDF,          -- Lao
        0xF40, 0xF6C, 0x1000, 0x102A, 0x103F, 0x103F, 0x1050, 0x1055, 0x1780, 0x17B3,  -- Tibetan, Myanmar, Khmer
        0x3005, 0x3005, 0x3007, 0x3007, 0x3041, 0x3096, 0x30A1, 0x30FA, 0x309D, 0x309F, 0x30FC, 0x30FF,
        0x31F0, 0x31FF, 0xFF66, 0xFF9D, 0x3400, 0x4DBF, 0x4E00, 0x9FFF, 0xF900, 0xFAFF },
    { SYMBOL, 0xA1, 0xA9, 0xAB, 0xB4, 0xB6, 0xB9, 0xBB, 0xBF, 0xD7, 0xD7, 0xF7, 0xF7, 0x2070, 0x2BFF,
        0x3004, 0x3004, 0x3006, 0x3006, 0x3012, 0x3013, 0x3020, 0x3040, 0x3200, 0x33FF, 0xE000, 0xF8FF,
        0xFFE0, 0xFFEE, 0xFFFC, 0xFFFD },
    { SUPERSCRIPT, 0xB2, 0xB3, 0xB9, 0xB9, 0x2070, 0x2070, 0x2074, 0x2079 },
    { PUNCT, 0x21, 0x2F, 0x3A, 0x40, 0x5B, 0x60, 0x7B, 0x7E, 0xA1, 0xA1, 0xA7, 0xA7, 0xB7, 0xB7, 0xBF, 0xBF,
        0x2010, 0x2027, 0x2030, 0x205E, 0x60C, 0x60C, 0x61B, 0x61B, 0x964, 0x965, 0x5C0, 0x5C0, 0x5C3, 0x5C3, 0x5C6, 0x5C6,
        0x2E00, 0x2E7F, 0xFE10, 0xFE1F, 0xFE30, 0xFE6F, 0x3001, 0x3003,
        0x3008, 0x3011, 0x3014, 0x301F, 0x30FB, 0x30FB, 0xFF01, 0xFF0F, 0xFF1A, 0xFF20, 0xFF3B, 0xFF40,
        0xFF5B, 0xFF65 },
    { PUNCT_CLOSE, 0x29, 0x29, 0x5D, 0x5D, 0x7D, 0x7D, 0x2046, 0x2046, 0x3009, 0x3009, 0x300B, 0x300B,
        0x3011, 0x3011, 0x3015, 0x3015, 0x3017, 0x3017, 0x3019, 0x3019, 0x301B, 0x301B, 0x301E, 0x301F,
        0xFF09, 0xFF09, 0xFF3D, 0xFF3D, 0xFF5D, 0xFF5D, 0xFF60, 0xFF60, 0xFF63, 0xFF63 },
    { TERMINATOR, 0x21, 0x21, 0x3F, 0x3F, 0x2026, 0x2026, 0x61F, 0x61F, 0x6D4, 0x6D4 },
    { FULL_STOP, 0x964, 0x964, 0x3002, 0x3002, 0xFF01, 0xFF01, 0xFF1F, 0xFF1F },
    { POINT, 0x2E, 0x2E },
    { COMMA, 0x2C, 0x2C },
    { HYPHEN, 0x2D, 0x2D, 0x5BE, 0x5BE, 0x2010, 0x2011 },
    { QUOTE, 0x201A, 0x201A, 0x201E, 0x201F, 0x300C, 0x300C, 0x300E, 0x300E },
    { QUOTE_CLOSE, 0x22, 0x22, 0xAB, 0xAB, 0xBB, 0xBB, 0x2018, 0x2018, 0x201C, 0x201D, 0x2039, 0x203A,
        0x300D, 0x300D, 0x300F, 0x300F },
    { APOSTROPHE, 0x27, 0x27, 0x2019, 0x2019 },
    { INVISIBLE, 0xAD, 0xAD, 0x61C, 0x61C, 0x200B, 0x200F, 0x202A, 0x202E, 0x2060, 0x206F, 0xFE00, 0xFE0F, 0xFEFF, 0xFEFF },
    { SPACE, 0x00, 0x20, 0x7F, 0xA0, 0x1680, 0x1680, 0x2000, 0x200A, 0x2028, 0x2029, 0x202F, 0x202F,
        0x205F, 0x205F, 0x3000, 0x3000 },
    { NEWLINE, 0x0A, 0x0A },
}

-- One code point below U+10000 as UTF-8.
local function utf8(cp)
    if cp < 0x80 then return char(cp) end
    if cp < 0x800 then return char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    return char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

-- Capitals of two bytes -> small letters. LOWER: the ones of class CAPITAL.
-- LOWER_MORE: the ones of class CAPITAL_MORE.
local LOWER, LOWER_MORE = {}, {}
local MORE_CAPITALS = {}   -- their code points
do
    local function add(from, to, distance)
        for cp = from, to do LOWER[utf8(cp)] = utf8(cp + distance) end
    end
    add(0xC0, 0xDE, 0x20)
    add(0x391, 0x3A9, 0x20)
    add(0x400, 0x40F, 0x50)
    add(0x410, 0x42F, 0x20)

    local function more(cp, small)
        LOWER_MORE[utf8(cp)] = utf8(small)
        MORE_CAPITALS[#MORE_CAPITALS + 1] = cp
    end
    local function every_other(from, to)
        for cp = from, to, 2 do more(cp, cp + 1) end
    end
    every_other(0x100, 0x12E)       -- Ā to Į
    more(0x130, 0x69)               -- İ -> i
    every_other(0x132, 0x136)
    every_other(0x139, 0x147)       -- Ĺ to Ň
    every_other(0x14A, 0x176)       -- Ŋ to Ŷ
    more(0x178, 0xFF)               -- Ÿ
    every_other(0x179, 0x17D)       -- Ź Ż Ž
    every_other(0x218, 0x21A)       -- Ș Ț
    more(0x386, 0x3AC)              -- Ά
    for cp = 0x388, 0x38A do more(cp, cp + 0x25) end    -- Έ Ή Ί
    more(0x38C, 0x3CC)              -- Ό
    more(0x38E, 0x3CD)              -- Ύ
    more(0x38F, 0x3CE)              -- Ώ
    more(0x3AA, 0x3CA)              -- Ϊ
    more(0x3AB, 0x3CB)              -- Ϋ
    more(0x490, 0x491)              -- Ґ
end

-- PLANE holds the class of U+0000 to U+FFFF, one byte each: byte(PLANE, cp + 1).
-- A string, because reading one is quick with and without the JIT compiler.
-- ASCII holds the first 128 again, which are quicker still.
local PLANE, ASCII
do
    local plane = ffi.new("uint8_t[65536]")
    ffi.fill(plane, 65536, LETTER)
    for _, line in ipairs(RANGES) do
        for i = 2, #line, 2 do
            ffi.fill(plane + line[i], line[i + 1] - line[i] + 1, line[1])
        end
    end
    for _, cp in ipairs(MORE_CAPITALS) do plane[cp] = CAPITAL_MORE end
    -- Greek capitals with older accents: the second half of most rows of 16.
    for cp = 0x1F08, 0x1FFC do
        if cp % 16 >= 8 and cp < 0x1F70 or cp >= 0x1F80 and cp < 0x1FB0 and cp % 16 >= 8
                or cp >= 0x1FB8 and cp % 16 >= 8 and cp % 16 <= 12 then
            plane[cp] = CAPITAL_MORE
        end
    end
    PLANE = ffi.string(plane, 65536)
    ASCII = {}
    for cp = 0, 127 do ASCII[cp] = byte(PLANE, cp + 1) end
end

-- In Greek, ";" is the question mark. ASCII with that one changed.
local GREEK_ASCII = {}
for cp = 0, 127 do GREEK_ASCII[cp] = ASCII[cp] end
GREEK_ASCII[0x3B] = TERMINATOR

-- The class of the character at position i, whose first byte is b >= 128, and
-- the position after it. A byte that isn't valid UTF-8 is a space.
local function decode(text, i, b)
    if b >= 0xC2 and b <= 0xDF then
        local b2 = byte(text, i + 1)
        if b2 and b2 >= 0x80 and b2 <= 0xBF then
            return byte(PLANE, (b - 0xC0) * 64 + b2 - 0x80 + 1), i + 2
        end
    elseif b >= 0xE0 and b <= 0xEF then
        local b2, b3 = byte(text, i + 1, i + 2)
        if b3 and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF then
            local cp = (b - 0xE0) * 4096 + (b2 - 0x80) * 64 + b3 - 0x80
            -- Not a longer spelling than needed, not half a surrogate pair.
            if cp >= 0x800 and (cp < 0xD800 or cp > 0xDFFF) then
                return byte(PLANE, cp + 1), i + 3
            end
        end
    elseif b >= 0xF0 and b <= 0xF4 then
        local b2, b3, b4 = byte(text, i + 1, i + 3)
        if b4 and b2 >= 0x80 and b2 <= 0xBF and b3 >= 0x80 and b3 <= 0xBF and b4 >= 0x80 and b4 <= 0xBF then
            local cp = (b - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + b4 - 0x80
            if cp >= 0x10000 and cp <= 0x10FFFF then
                if cp >= 0x20000 and cp <= 0x323AF then return CJK, i + 4 end
                if cp >= 0x1F000 and cp <= 0x1FAFF then return SYMBOL, i + 4 end
                if cp >= 0xE0100 and cp <= 0xE01EF then return INVISIBLE, i + 4 end
                return LETTER, i + 4
            end
        end
    end
    return SPACE, i + 1
end

-- Common words ---------------------------------------------------------------

local common_words = {}   -- language -> set

-- "en-US" -> "en". nil if there is no usable first part.
local function first_part(lang)
    if type(lang) ~= "string" then return nil end
    local part = lang:match("^%s*(%w+)")
    return part and lower(part)
end

-- set = { [word] = true }, lower case. Anything but a table removes the list.
function textstats.set_common_words(lang, set)
    lang = first_part(lang)
    if lang then
        common_words[lang] = type(set) == "table" and set or nil
    end
end

-- How to look words up, by language. Every word is first cut to one spelling;
-- the lists hold words in that spelling. The fields:
--   letters, map     a pattern for characters, and what to write for them
--   letters2, map2   the same once more
--   before           what to do ahead of string.lower
--   accents          put a letter and its loose accents together
--   joint            a pattern for what a word is split at
--   skip_names       a capital inside a sentence marks a name
--   more_capitals    the class CAPITAL_MORE marks a name, too
--   greek_marks      ";" and U+037E end a sentence, U+0387 is punctuation
-- The map also holds the letters that stay as they are: gsub makes a string
-- of every character it looks up, and one that already exists costs nothing.
local RULES, DEFAULT = {}, nil
local COMPOSE = {}   -- small letter .. accent -> one character
do
    local TWO_BYTES = "[\195-\200\206-\210][\128-\191]"

    -- The accent, then pairs of a letter without and with it.
    for _, line in ipairs({
        { 0x300, "aàeèiìoòuùnǹ" },
        { 0x301, "aáeéiíoóuúyýcćnńsśzźlĺrŕ" },
        { 0x302, "aâeêiîoôuûwŵyŷ" },
        { 0x303, "aãnñoõ" },
        { 0x306, "aăgğuŭийуў" },
        { 0x307, "zżeėcċgġiiıi" },
        { 0x308, "aäeëiïoöuüyÿеёії" },
        { 0x30A, "aåuů" },
        { 0x30B, "oőuű" },
        { 0x30C, "cčdďeěnňrřsštťzž" },
        { 0x326, "sștț" },
        { 0x327, "cçsştţ" },
        { 0x328, "aąeęiįuų" },
    }) do
        for plain, whole in line[2]:gmatch("([%z\1-\127\194-\244][\128-\191]*)([%z\1-\127\194-\244][\128-\191]*)") do
            COMPOSE[plain .. utf8(line[1])] = whole
        end
    end

    -- Every two-byte letter a list may hold, as a small letter.
    local map = {}
    for _, range in ipairs({ { 0xC0, 0x17F }, { 0x3AC, 0x3CE }, { 0x430, 0x45F } }) do
        for cp = range[1], range[2] do map[utf8(cp)] = utf8(cp) end
    end
    for _, lowers in ipairs({ LOWER, LOWER_MORE }) do
        for capital, small in pairs(lowers) do map[capital] = small end
    end

    local function rules(changes)
        local new = { letters = TWO_BYTES, map = map, accents = true, joint = "[-']",
            skip_names = true, more_capitals = true }
        for name, value in pairs(changes) do new[name] = value end
        return new
    end

    DEFAULT = rules({})
    -- As it was when only English had a list. "don't" is one word.
    RULES.en = { letters = "[\195\206\208][\128-\191]", map = LOWER, joint = "%-", skip_names = true }
    -- All nouns have a capital, so it doesn't tell a name.
    RULES.de = rules({ skip_names = false })
    -- I and İ are the capitals of ı and i.
    RULES.tr = rules({ before = function(word) return (gsub(word, "I", "\196\177")) end })
    -- ё is mostly printed as е.
    RULES.ru = rules({ letters2 = "\209\145", map2 = { ["\209\145"] = "\208\181" } })
    -- The apostrophe works as a letter: п'ять. U+02BC is made for this.
    RULES.uk = rules({ joint = "%-", map2 = { ["\202\188"] = "'" }, letters2 = "\202\188" })

    -- Greek without any accents: all-capital words don't have them, and books
    -- from before 1982 have more kinds. The final sigma is a sigma.
    local plain, old = {}, {}
    for cp = 0x391, 0x3C9 do plain[utf8(cp)] = LOWER[utf8(cp)] or utf8(cp) end
    local function greek(letter, codes)
        for _, cp in ipairs(codes) do plain[utf8(cp)] = letter end
    end
    greek("α", { 0x386, 0x3AC })
    greek("ε", { 0x388, 0x3AD })
    greek("η", { 0x389, 0x3AE })
    greek("ι", { 0x38A, 0x3AF, 0x3AA, 0x3CA, 0x390 })
    greek("ο", { 0x38C, 0x3CC })
    greek("υ", { 0x38E, 0x3CD, 0x3AB, 0x3CB, 0x3B0 })
    greek("ω", { 0x38F, 0x3CE })
    greek("σ", { 0x3C2 })
    greek("", { 0x37A, 0x384, 0x385 })      -- loose accents
    for _, line in ipairs({
        { "α", 0x1F00, 0x1F0F, 0x1F70, 0x1F71, 0x1F80, 0x1F8F, 0x1FB0, 0x1FBC },
        { "ε", 0x1F10, 0x1F1F, 0x1F72, 0x1F73, 0x1FC8, 0x1FC9 },
        { "η", 0x1F20, 0x1F2F, 0x1F74, 0x1F75, 0x1F90, 0x1F9F, 0x1FC2, 0x1FC7, 0x1FCA, 0x1FCC },
        { "ι", 0x1F30, 0x1F3F, 0x1F76, 0x1F77, 0x1FD0, 0x1FDB },
        { "ο", 0x1F40, 0x1F4F, 0x1F78, 0x1F79, 0x1FF8, 0x1FF9 },
        { "υ", 0x1F50, 0x1F5F, 0x1F7A, 0x1F7B, 0x1FE0, 0x1FE3, 0x1FE6, 0x1FEB },
        { "ρ", 0x1FE4, 0x1FE5, 0x1FEC, 0x1FEC },
        { "ω", 0x1F60, 0x1F6F, 0x1F7C, 0x1F7D, 0x1FA0, 0x1FAF, 0x1FF2, 0x1FF7, 0x1FFA, 0x1FFC },
        { "", 0x1FBD, 0x1FC1, 0x1FCD, 0x1FCF, 0x1FDD, 0x1FDF, 0x1FED, 0x1FEF, 0x1FFD, 0x1FFE },
    }) do
        for i = 2, #line, 2 do
            for cp = line[i], line[i + 1] do old[utf8(cp)] = line[1] end
        end
    end
    RULES.el = rules({ letters = "[\205-\207][\128-\191]", map = plain, greek_marks = true,
        letters2 = "\225[\188-\191][\128-\191]", map2 = old })

    -- Hindi without the nukta (the dot below), which is often left out.
    local dots = {}
    for cp = 0x900, 0x97F do dots[utf8(cp)] = utf8(cp) end
    dots[utf8(0x93C)] = ""
    for dotted, letter in pairs({ [0x929] = 0x928, [0x931] = 0x930, [0x934] = 0x933, [0x958] = 0x915,
        [0x959] = 0x916, [0x95A] = 0x917, [0x95B] = 0x91C, [0x95C] = 0x921, [0x95D] = 0x922,
        [0x95E] = 0x92B, [0x95F] = 0x92F }) do
        dots[utf8(dotted)] = utf8(letter)
    end
    RULES.hi = rules({ letters = "\224[\164\165][\128-\191]", map = dots, accents = false })
end
local PLAIN_JOINER = { ["\226\128\153"] = "'", ["\226\128\144"] = "-", ["\226\128\145"] = "-" }

local function drop_ignored(character)
    local b = byte(character)
    if b < 0x80 then return nil end
    local class = decode(character, 1, b)
    if class == INVISIBLE or class == MARK then return "" end
end

local function compose(letter, accent)
    return COMPOSE[letter .. accent] or letter
end

-- Each letter written in one way.
local function one_way(word, rules)
    word = gsub(word, rules.letters, rules.map)
    if rules.letters2 then word = gsub(word, rules.letters2, rules.map2) end
    return word
end

-- The word at first..last in the spelling of the lists.
-- fold: it may hold capitals or characters beyond ASCII.
-- ignored: it holds characters that don't belong to the word.
local function spelling(text, first, last, fold, ignored, rules)
    if not fold then
        if byte(text, last) == 0x73 and last - first >= 2 and byte(text, last - 1) == 0x27 then
            last = last - 2
        end
        return sub(text, first, last)
    end
    local word = sub(text, first, last)
    if rules.before then word = rules.before(word) end
    word = lower(word)
    if ignored then word = gsub(word, "[%z\1-\127\194-\244][\128-\191]*", drop_ignored) end
    word = one_way(word, rules)
    -- U+0300 to U+036F. The accents can be loose, so there may be a new ё.
    if rules.accents and find(word, "[\204\205][\128-\191]") then
        word = gsub(word, "([%l\195-\210][\128-\191]?)(\204[\128-\191])", compose)
        word = gsub(gsub(word, "\204[\128-\191]", ""), "\205[\128-\175]", "")
        word = one_way(word, rules)
    end
    word = gsub(word, "\226\128[\144\145\153]", PLAIN_JOINER)
    if sub(word, -2) == "'s" then word = sub(word, 1, -3) end
    return word
end

-- Is the word at first..last missing from the set?
-- joined: it can be split. The other arguments: see spelling().
local function is_uncommon(set, text, first, last, fold, ignored, joined, rules)
    local word = spelling(text, first, last, fold, ignored, rules)
    if set[word] then return false end
    if not joined then return true end
    if fold then word = gsub(word, "\214\190", "-") end   -- the Hebrew hyphen, U+05BE
    local from = 1
    while true do
        local at = find(word, rules.joint, from)
        if not set[sub(word, from, (at or 0) - 1)] then return true end
        if not at then return false end
        from = at + 1
    end
end

-- The parts is_uncommon() looks up, for a word that isn't in the list whole.
local function parts_of(text, first, last, fold, ignored, joined, rules)
    local word = spelling(text, first, last, fold, ignored, rules)
    if not joined then return { word } end
    local parts, from = {}, 1
    word = gsub(word, "\214\190", "-")
    while true do
        local at = find(word, rules.joint, from)
        parts[#parts + 1] = sub(word, from, (at or 0) - 1)
        if not at then return parts end
        from = at + 1
    end
end

-- Counting -------------------------------------------------------------------

-- Bucket of a sentence of n units.
local function sentence_bucket(n)
    if n <= 20 then return n <= 10 and (n <= 5 and 1 or 2) or (n <= 15 and 3 or 4) end
    if n <= 40 then return n <= 30 and 5 or 6 end
    return n <= 60 and 7 or 8
end

-- The counts of a text, always as new tables. lang: the book's language, any
-- form. Never raises: anything but a string counts as an empty text.
-- visit: only for tools/wordlist.lua, so that it sees the words as this does.
-- Called as visit(parts, capital, first_in_sentence, first, last) for every
-- word without a digit; parts are what has to be in a list.
function textstats.count(text, lang, visit)
    if type(text) ~= "string" then text = "" end
    lang = first_part(lang)
    local set = lang and common_words[lang]
    local rules = RULES[lang] or DEFAULT
    local greek_marks = rules.greek_marks
    local ascii = greek_marks and GREEK_ASCII or ASCII
    local splits = rules.joint ~= "%-"   -- at apostrophes too

    local wl_hist = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local sl_hist = { 0, 0, 0, 0, 0, 0, 0, 0 }
    local words, chars, sentences, paragraphs = 0, 0, 0, 0
    local quotes, digits, punct, capitals, cjk_chars, uncommon = 0, 0, 0, 0, 0, 0

    local sentence_units = 0        -- words and CJK so far in this sentence
    local paragraph_empty = true
    local ending = false            -- a terminator was seen; a space makes it an end
    local note = 0                  -- "[12]" after a terminator: 1 after "[", 2 after a digit

    -- The current word. joiner is the class of a character after it that joins
    -- only if the word goes on; 0 = none.
    local in_word, joiner = false, 0
    local first, last, length = 0, 0, 0
    local after_digit, has_digit, has_capital = false, false, false
    local fold, ignored, joined = false, false, false

    local size = #text
    local i = 1
    while i <= size + 1 do
        local start = i
        local class
        local b = byte(text, i)
        if not b then
            class = NEWLINE         -- the end of the text ends everything, too
            i = i + 1
        elseif b < 128 then
            class = ascii[b]
            i = i + 1
        else
            class, i = decode(text, i, b)
            fold = true
            if greek_marks then
                if b == 0xCD and byte(text, start + 1) == 0xBE then
                    class = TERMINATOR      -- U+037E
                elseif b == 0xCE and byte(text, start + 1) == 0x87 then
                    class = PUNCT           -- U+0387
                end
            end
        end

        if class == INVISIBLE then
            ignored = true
        elseif class == MARK then
            chars = chars + 1
            ignored = true
        elseif in_word and joiner == 0 and (class == APOSTROPHE or class == HYPHEN
                or (after_digit and (class == POINT or class == COMMA))) then
            chars = chars + 1
            joiner = class
            ending, note = false, 0     -- "[1,2]" is no footnote number
        else
            if in_word and (class < DIGIT or (class ~= DIGIT and (joiner == POINT or joiner == COMMA))) then
                -- The word is over.
                in_word = false
                if length > 0 then
                    words = words + 1
                    local bucket = length < 16 and length or 16
                    wl_hist[bucket] = wl_hist[bucket] + 1
                    if set and not has_digit and not (has_capital and sentence_units > 0 and rules.skip_names)
                            and is_uncommon(set, text, first, last, fold, ignored, joined, rules) then
                        uncommon = uncommon + 1
                    end
                    if visit and not has_digit then
                        visit(parts_of(text, first, last, fold, ignored, joined, rules),
                            has_capital, sentence_units == 0, first, last)
                    end
                    sentence_units = sentence_units + 1
                    paragraph_empty = false
                end
                -- What looked like a joiner is an ordinary character.
                if joiner == APOSTROPHE then
                    quotes = quotes + 1
                elseif joiner ~= 0 then
                    punct = punct + 1
                    ending = joiner == POINT
                end
                joiner = 0
            end

            local ended = ending    -- keeps its value if this character is skipped
            ending = false
            if note ~= 0 then
                if class == DIGIT then
                    ending, note = true, 2
                else
                    ending = note == 2 and b == 0x5D
                    ended, note = ending, 0
                end
            end

            if class >= DIGIT then
                chars = chars + 1
                if not in_word then
                    in_word = true
                    first, length = start, 0
                    has_digit, has_capital = false, false
                    fold, ignored, joined = b >= 128, false, false
                elseif joiner ~= 0 then
                    if joiner == HYPHEN then
                        joined = true
                    elseif splits and joiner == APOSTROPHE then
                        joined = true
                        if class >= CAPITAL then has_capital = true end    -- l'Europe
                    end
                    joiner = 0
                end
                last = i - 1
                after_digit = class == DIGIT
                if class ~= COMBINING then
                    length = length + 1
                    if class == DIGIT then
                        digits = digits + 1
                        has_digit = true
                    elseif class == CAPITAL then
                        capitals = capitals + 1
                        fold = true
                        if length == 1 then has_capital = true end
                    elseif class == CAPITAL_MORE and length == 1 and rules.more_capitals then
                        has_capital = true
                    end
                end
            elseif class <= NEWLINE then
                if (ended or class == NEWLINE) and sentence_units > 0 then
                    sentences = sentences + 1
                    local bucket = sentence_bucket(sentence_units)
                    sl_hist[bucket] = sl_hist[bucket] + 1
                    sentence_units = 0
                end
                if class == NEWLINE and not paragraph_empty then
                    paragraphs = paragraphs + 1
                    paragraph_empty = true
                end
            else
                chars = chars + 1
                if class == CJK then
                    cjk_chars = cjk_chars + 1
                    sentence_units = sentence_units + 1
                    paragraph_empty = false
                elseif class >= SYMBOL then
                    ending = ended and class == SUPERSCRIPT
                elseif class >= QUOTE and class <= APOSTROPHE then
                    quotes = quotes + 1
                    ending = ended and class ~= QUOTE
                else
                    if class ~= MARK_STOP then punct = punct + 1 end
                    if class == TERMINATOR or class == POINT then
                        ending = true
                    elseif class == FULL_STOP or class == MARK_STOP then
                        if sentence_units > 0 then
                            sentences = sentences + 1
                            local bucket = sentence_bucket(sentence_units)
                            sl_hist[bucket] = sl_hist[bucket] + 1
                            sentence_units = 0
                        end
                    elseif ended then
                        ending = class == PUNCT_CLOSE
                        if b == 0x5B then note = 1 end
                    end
                end
            end
        end
    end

    return {
        words = words,
        chars = chars,
        sentences = sentences,
        paragraphs = paragraphs,
        wl_hist = wl_hist,
        sl_hist = sl_hist,
        quotes = quotes,
        digits = digits,
        punct = punct,
        capitals = capitals,
        cjk_chars = cjk_chars,
        uncommon_words = set and uncommon or nil,
    }
end

return textstats
