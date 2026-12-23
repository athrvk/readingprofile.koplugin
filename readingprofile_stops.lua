-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Good places to stop in a story: a small net reads the text around the gap between two
paragraphs and says how much it looks like the end of a scene. Pure: no KOReader
imports, no clock. Only for English prose; breaks that are printed in the book ("* * *")
are found in any language, and without the net.

    stops.check(params) -> true | nil, err      are these weights for this code?
    m = stops.new(params)                       params nil: only printed breaks
    s = m:stretch(paragraphs)                   the texts of a chapter, or of a part of one
    s:step(last, only_breaks) -> more           a little work, until all gaps up to the one
                                                before paragraph `last` are known
    s.breaks[i]                                 a break is printed before paragraph i: the
                                                paragraph that the scene ends with
    s.scores[i]                                 of the gap before paragraph i. nil: not known
                                                yet, or no gap of prose. From m.sure on it is
                                                worth saying

A paragraph is seen as in training (docs/design.md, "Good places to stop"). Whatever is
changed in here changes what the numbers mean: then the net has to be trained anew, and
gets another NAME.

The net: 40 words before the gap and 56 after it, two layers over each side, their
strongest and mean answers, and 23 plain facts such as "is the next word a new name?".
]]

local ffi = require("ffi")

local find, gsub, lower, match, sub = string.find, string.gsub, string.lower, string.match, string.sub
local log = math.log

local stops = { NAME = "stops", VERSION = "stops-1" }

local BEFORE, AFTER, WIDTH, FACTS = 40, 56, 32, 23
-- Places in the word list that aren't words.
local PAD, UNKNOWN, A_NAME, KNOWN_NAME, NUMBER, PARAGRAPH = 0, 1, 2, 3, 4, 5
-- A dash in the word list: files hold nothing beyond ASCII there.
local DASH = "\1"
-- A name is known for this many words after it was last said.
local KNOWN_FOR = 600
-- A scene has this many words at least, or its end isn't worth a word.
local SETTLED = 400
-- What a word counts that isn't in the list: such words are rare.
local RARE = 8

local SHAPES = {
    emb_weight = { false, WIDTH }, rarity = { false }, vocab = { false },
    b1_weight = { WIDTH, WIDTH, 3 }, b1_bias = { WIDTH }, c1_weight = { WIDTH, WIDTH, 3 }, c1_bias = { WIDTH },
    c2_weight = { WIDTH, WIDTH, 3 }, c2_bias = { WIDTH },
    d1_weight = { WIDTH, 6 * WIDTH + FACTS }, d1_bias = { WIDTH }, d2_weight = { 1, WIDTH }, d2_bias = { 1 },
    fact_mean = { FACTS }, fact_spread = { FACTS },
}

local function set_of(text)
    local set = {}
    for word in text:gmatch("%S+") do set[word] = true end
    return set
end

local COMMON = set_of("the a an and or but of to in on at by for with from as is was were be been had has have he she " ..
    "it they we you i his her its their my your our him them me us that this which who what there not no so if then " ..
    "than when where while do did does would could should will shall may might must up down out into over again very " ..
    "all any some one said")
local PRONOUNS, ARTICLES = set_of("he she they it his her"), set_of("the a an")
local NO_NAMES = set_of("I Mr Mrs Miss Sir God")
-- What a heading begins with.
local HEADINGS = set_of("chapter book part volume canto act scene section letter prologue epilogue contents preface " ..
    "introduction finis note")

-- The weights ---------------------------------------------------------------------------------

function stops.check(params)
    if type(params) ~= "table" or type(params.tensors) ~= "table" or type(params.params) ~= "table" then
        return nil, "no weights"
    end
    for name in pairs(params.tensors) do
        if not SHAPES[name] then return nil, "unknown tensor" end
    end
    for name, shape in pairs(SHAPES) do
        local tensor = params.tensors[name]
        if not tensor or tensor.data == nil or #tensor.shape ~= #shape then return nil, "a tensor is missing" end
        for i, n in ipairs(shape) do
            if n and tensor.shape[i] ~= n then return nil, "a tensor has another shape" end
        end
    end
    local words = params.tensors.emb_weight.shape[1]
    if params.tensors.rarity.shape[1] ~= words or words <= PARAGRAPH or words > 32000 then
        return nil, "another number of words"
    end
    local spread = params.tensors.fact_spread
    for i = 0, FACTS - 1 do
        if not (spread.data[i] * (spread.scale or 1) > 0) then return nil, "a spread that is none" end
    end
    for name in pairs(params.params) do
        if name ~= "sure" then return nil, "unknown param" end
    end
    if type(params.params.sure) ~= "number" then return nil, "sure is missing" end
    return true
end

local function floats(tensor)
    local count = 1
    for _i, n in ipairs(tensor.shape) do count = count * n end
    local values, scale = ffi.new("float[?]", count), tensor.scale or 1
    for i = 0, count - 1 do values[i] = tensor.data[i] * scale end
    return values
end

-- [out][channel][place] -> [out][place][channel]: read in one go.
local function turned(tensor)
    local from, to = floats(tensor), ffi.new("float[?]", WIDTH * WIDTH * 3)
    for o = 0, WIDTH - 1 do
        for c = 0, WIDTH - 1 do
            for k = 0, 2 do to[(o * 3 + k) * WIDTH + c] = from[(o * WIDTH + c) * 3 + k] end
        end
    end
    return to
end

local Model = {}
Model.__index = Model

function stops.new(params)
    local m = setmetatable({ settled = SETTLED }, Model)
    if not params or not stops.check(params) then return m end
    local t = params.tensors
    -- The word list is text, one word a line, kept as numbers like everything in a model file.
    m.words, m.rarity = {}, {}
    local rarity, id = floats(t.rarity), 0
    for word in ffi.string(ffi.cast("const char *", t.vocab.data), t.vocab.shape[1]):gmatch("[^\n]+") do
        if id >= t.rarity.shape[1] then break end
        m.words[word], m.rarity[word] = id, rarity[id]
        id = id + 1
    end
    m.emb, m.emb_scale = t.emb_weight.data, t.emb_weight.scale or 1
    m.b1, m.c1, m.c2 = turned(t.b1_weight), turned(t.c1_weight), turned(t.c2_weight)
    for _i, name in ipairs({ "b1_bias", "c1_bias", "c2_bias", "d1_weight", "d1_bias", "d2_weight", "d2_bias",
        "fact_mean", "fact_spread" }) do m[name] = floats(t[name]) end
    m.sure = params.params.sure
    m.x, m.y = ffi.new("float[?]", AFTER * WIDTH), ffi.new("float[?]", AFTER * WIDTH)
    m.input = ffi.new("float[?]", 6 * WIDTH + FACTS)
    return m
end

-- One output for each place and channel; what is outside is 0.
local function conv(from, to, weight, bias, n)
    for t = 0, n - 1 do
        local first, last = t > 0 and 0 or 1, t < n - 1 and 2 or 1
        for o = 0, WIDTH - 1 do
            local sum = bias[o]
            for k = first, last do
                local w, p = (o * 3 + k) * WIDTH, (t + k - 1) * WIDTH
                for c = 0, WIDTH - 1 do sum = sum + from[p + c] * weight[w + c] end
            end
            to[t * WIDTH + o] = sum > 0 and sum or 0
        end
    end
end

-- One side of the gap: ids[from] .. ids[from + n - 1], PAD where there is no text.
function Model:side(ids, from, n, first, bias, at)
    local x, y, input, emb, scale = self.x, self.y, self.input, self.emb, self.emb_scale
    local count = 0
    for t = 0, n - 1 do
        local id = ids[from + t] or PAD
        if id ~= PAD then count = count + 1 end
        for c = 0, WIDTH - 1 do x[t * WIDTH + c] = emb[id * WIDTH + c] * scale end
    end
    conv(x, y, first, bias, n)
    conv(y, x, self.c2, self.c2_bias, n)
    for c = 0, WIDTH - 1 do
        local most, sum = 0, 0
        for t = 0, n - 1 do
            if (ids[from + t] or PAD) ~= PAD then
                local value = x[t * WIDTH + c]
                if value > most then most = value end
                sum = sum + value
            end
        end
        input[at + c], input[at + WIDTH + c] = most, sum / math.max(count, 1)
    end
end

-- ids: of all words of the segment, from 1. gap: how many of them are before it.
function Model:score(ids, gap, facts)
    local input = self.input
    self:side(ids, gap - BEFORE + 1, BEFORE, self.b1, self.b1_bias, 0)
    self:side(ids, gap + 1, AFTER, self.c1, self.c1_bias, 2 * WIDTH)
    for c = 0, WIDTH - 1 do
        local before, after = input[WIDTH + c], input[3 * WIDTH + c]
        input[4 * WIDTH + c], input[5 * WIDTH + c] = math.abs(before - after), before * after
    end
    for i = 0, FACTS - 1 do
        local value = (facts[i + 1] - self.fact_mean[i]) / self.fact_spread[i]
        input[6 * WIDTH + i] = math.max(-5, math.min(5, value))
    end
    local result, size = self.d2_bias[0], 6 * WIDTH + FACTS
    for o = 0, WIDTH - 1 do
        local sum = self.d1_bias[o]
        for i = 0, size - 1 do sum = sum + input[i] * self.d1_weight[o * size + i] end
        if sum > 0 then result = result + sum * self.d2_weight[o] end
    end
    return result
end

-- What kind of paragraph ------------------------------------------------------------------------

local CLOSING = { "\"", "\u{201D}", "\u{2019}" }

-- Without these characters at its end.
local function strip_end(text, characters)
    local again = true
    while again do
        again = false
        for _i, character in ipairs(characters) do
            if #text >= #character and sub(text, -#character) == character then
                text, again = sub(text, 1, -#character - 1), true
            end
        end
    end
    return text
end

local function count_words(text)
    local _text, count = gsub(text, "%S+", "")
    return count
end

-- In any script: what is left without the signs of Unicode's first blocks of them.
local function has_letters(text)
    if find(text, "[%a%d]") then return true end
    if not find(text, "[\128-\255]") then return false end
    text = gsub(gsub(gsub(text, "\194[\128-\191]", ""), "\226[\128-\175][\128-\191]", ""), "\227\128[\128-\191]", "")
    return find(text, "[\128-\255]") ~= nil
end

-- Signs that stand between two scenes. A lone one of the plain kind may be anything, such as
-- an empty cell of a table.
local ORNAMENTS = { "%*", "\u{FF0A}", "\u{203B}", "\u{2042}", "\u{2217}", "\u{2731}", "\u{2726}", "\u{2766}", "\u{2767}", "\u{25C6}",
    "\u{25C7}", "\u{2605}", "\u{2606}", "\u{2E3B}" }
local PLAIN_SIGNS = { "[#~=%-_%+]", "\u{25CF}", "\u{25CB}", "\u{25A0}", "\u{25A1}", "\u{2022}", "\u{2014}", "\u{2013}",
    "\u{2015}", "\u{223C}", "\u{00A7}", "\u{00B7}" }
local LONGEST_BREAK, FEWEST_PLAIN = 60, 3
-- Bytes of text before a break: one under a title or a motto ends nothing.
local BEGUN = 300

local function is_break(text)
    if #text > LONGEST_BREAK then return false end
    local function count(signs)
        local found, more = 0, 0
        for _i, sign in ipairs(signs) do
            text, more = gsub(text, sign, "")
            found = found + more
        end
        return found
    end
    text = gsub(text, "%s", "")
    local ornaments, plain = count(ORNAMENTS), count(PLAIN_SIGNS)
    return text == "" and (ornaments > 0 or plain >= FEWEST_PLAIN)
end

local ENDS_A_LINE = "[%.!%?:;,%-\"'%)%]]$"

local function is_heading(text)
    local words = count_words(text)
    if words > 14 then return false end
    local small = lower(text)
    if HEADINGS[match(small, "^%a+") or ""] or find(small, "^the end%f[^%w_]") or find(small, "^end of%f[^%w_]")
            or find(small, "^[ivxlc]+%.?$") or find(small, "^%d+%.?$") then return true end
    if text == text:upper() and find(text, "%u%u") then return true end
    local plain = gsub(gsub(gsub(text, "\u{2019}", "'"), "\u{201D}", "\""), "\u{2014}", "-")
    if not find(plain, ENDS_A_LINE) and not find(gsub(gsub(text, "^\u{201C}", "\""), "^\u{2018}", "'"), "^[\"']") then
        return true
    end
    return find(small, "^[ivxlc%d]+[%.:]%s") ~= nil
end

local ENDS_A_SENTENCE = { ".", "!", "?", "\"", "'", ")", "\u{2026}", "\u{201D}", "\u{201C}", "\u{2019}", "\u{2018}",
    "\u{00AB}", "\u{00BB}", "\u{3002}", "\u{FF01}", "\u{FF1F}", "\u{300D}", "\u{300F}", "\u{0964}", "\u{061F}", "\u{06D4}" }
-- Longer than any heading, in bytes. Some scripts have no spaces to count words by.
local LONG = 150

-- The net was taught to take every short line without an end for a heading. A printed break
-- must not get lost after one, so here a heading has to look like one.
local function is_certain_heading(text)
    local small, words = lower(text), count_words(text)
    if find(small, "^[ivxlc%d]+[%.:]?$") or find(small, "^[ivxlc%d]+[%.:]%s") then return true end
    local ends = #strip_end(text, ENDS_A_SENTENCE) < #text
    if HEADINGS[match(small, "^%a+") or ""] then return words <= 3 or not ends end
    return not ends and text == text:upper() and find(text, "%u%u") ~= nil
end

local function is_sentence(text)
    return #text > LONG or #strip_end(text, ENDS_A_SENTENCE) < #text
end

local LEFT_OUT = { "illustration", "footnote", "transcriber", "sidenote" }

-- "break", "heading", "prose" or nil: not a part of the story.
local function kind_of(text)
    if is_break(text) then return "break" end
    if not has_letters(text) then return nil end
    local start = lower(match(text, "^[%[{]?%s*(.*)"))
    for _i, word in ipairs(LEFT_OUT) do
        if sub(start, 1, #word) == word then return nil end
    end
    if find(start, "^page %d") or find(text, "^%[%d+%]") then return nil end
    return is_heading(text) and "heading" or "prose"
end

-- The facts ---------------------------------------------------------------------------------------

local ONE_TO_MANY = set_of("one two three four five six several some ten many")
local SOON = { "the next", "next", "later", "meanwhile", "in the meantime", "early ", "late ", "the following",
    "when ", "after ", "by the time", "it was", "there was", "once ", "during ", "days ", "weeks ", "months ",
    "hours ", "years " }
local STARTS = {
    { "that ", { "night", "evening", "afternoon", "morning", "day" } },
    { "on the ", { "following", "next", "morning", "evening", "day" } },
    { "at ", { "last", "length", "noon", "midnight", "dawn", "breakfast", "dinner", "lunch" } },
    { "for ", { "a", "the", "several", "two", "three", "some" } },
    { "in the ", { "morning", "evening", "afternoon" } },
}
local WORD = "[%w_\128-\255]+"

local function starts(text, with) return sub(text, 1, #with) == with end

-- Whether it begins with a time, as in "The next morning".
local function begins_with_time(text)
    text = gsub(gsub(lower(sub(text, 1, 100)), "\u{2019}", "'"), "\u{2018}", "'")
    text = gsub(gsub(gsub(text, "\u{201C}", "\""), "\u{201D}", "\""), "\u{2014}", "-")
    text = gsub(text, "^[^%w_\128-\255]+", "")
    for _i, with in ipairs(SOON) do
        if starts(text, with) then return true end
    end
    for _i, start in ipairs(STARTS) do
        if starts(text, start[1]) then
            for _j, with in ipairs(start[2]) do
                if starts(sub(text, #start[1] + 1), with) then return true end
            end
        end
    end
    if find(text, "^on the " .. WORD .. " day") or find(text, "^at " .. WORD .. " o'clock") then return true end
    local how_many, rest = match(text, "^(%a+) " .. WORD .. " (.*)")
    if how_many and ONE_TO_MANY[how_many]
            and (starts(rest, "later") or starts(rest, "after") or starts(rest, "passed")) then return true end
    if (how_many == "a" or how_many == "an") and starts(rest, "later") then return true end
    rest = match(text, "^a few " .. WORD .. " (.*)")
    if rest and (starts(rest, "later") or starts(rest, "after") or starts(rest, "passed")) then return true end
    return find(text, "^half an " .. WORD .. " later") ~= nil
end

local ENDS = { ["."] = true, ["!"] = true, ["?"] = true, [":"] = true }

-- Words and signs in their order. visit(kind, word): "name", "number" or "word".
local function each_word(text, visit)
    text = gsub(gsub(gsub(text, "\u{2019}", "'"), "\u{201C}", "\""), "\u{201D}", "\"")
    text = gsub(gsub(text, "\u{2014}", "\1"), "\u{2026}", "\2")
    local at, size, before = 1, #text, "."
    while at <= size do
        local first, last = find(text, "[%a%d%.,!%?;:\"\1\2%-]", at)
        if not first then return end
        local c = sub(text, first, first)
        if find(c, "%a") then
            last = select(2, find(text, "^%a+", first))
            last = select(2, find(text, "^'%l+", last + 1)) or last
            local word = sub(text, first, last)
            if find(c, "%u") and not ENDS[before] and word ~= "I" and sub(word, 1, 2) ~= "I'" then
                visit("name", (gsub(word, "'s$", "")))
            else
                visit("word", lower(word))
            end
            before = word
        elseif find(c, "%d") then
            last = select(2, find(text, "^%d+", first))
            visit("number")
            before = "0"
        elseif c == "\"" then
            visit("word", c)
        elseif c == "-" then
            if sub(text, first, first + 1) == "--" then
                last, before = first + 1, "\1"
                visit("word", DASH)
            end
        elseif c == "\1" then
            before = c
            visit("word", DASH)
        elseif c == "\2" or sub(text, first, first + 2) == "..." then
            last, before = c == "\2" and first or first + 2, "\2"
            visit("word", "...")
        else
            before = c
            visit("word", c)
        end
        at = last + 1
    end
end

-- A stretch ----------------------------------------------------------------------------------------

--[[
    texts    as given
    prose    the paragraphs of prose: { text, index, first = place in prose where its segment begins }
             then also: words, words_before, ids, starts_at, names, counts, has_speech, first_word
    segment  where the segment that is being read begins in prose
    before   the last paragraph that a printed break could end; has_break: one was printed since
    told     bytes of text since the last certain heading
    sure_at  how many words of its segment were before the last place the net was sure of
    read, known, scored   how far the three steps have come
]]
local Stretch = {}
Stretch.__index = Stretch

function Model:stretch(texts)
    return setmetatable({ model = self, texts = texts, prose = {}, breaks = {}, scores = {}, names = {},
        seen_names = {}, read = 0, known = 0, told = 0, scored = 1, segment = 1 }, Stretch)
end

local SPACES = { "\u{00A0}", "\u{202F}", "\u{2009}", "\u{200A}", "\u{3000}" }

local function tidy(text)
    text = gsub(text, "\u{00AD}", "")
    for _i, space in ipairs(SPACES) do text = gsub(text, space, " ") end
    return match(gsub(text, "%s+", " "), "^ ?(.-) ?$")
end

-- The first look at a paragraph: its kind, and which names there are.
function Stretch:sort()
    self.read = self.read + 1
    local text = tidy(self.texts[self.read])
    if text == "" then return end
    local kind = kind_of(text)
    if kind == "break" then
        self.has_break = self.before ~= nil and self.told >= BEGUN
        return
    end
    if not kind then return end
    if kind == "heading" and is_certain_heading(text) then
        self.has_break, self.before, self.told = false, nil, 0
    elseif self.before or kind == "prose" or is_sentence(text) then
        if self.has_break then self.breaks[self.read], self.has_break = self.before, false end
        self.before, self.told = self.read, self.told + #text
    end
    if kind == "heading" then
        self.segment = #self.prose + 1
    elseif self.model.words then
        text = gsub(text, "[_=]", "")
        table.insert(self.prose, { text = text, index = self.read, first = self.segment })
        for name in gsub(" " .. text, "([%l,;] )(%u%l+)", "%1\1%2"):gmatch("\1(%a+)") do
            if not NO_NAMES[name] then self.seen_names[name] = (self.seen_names[name] or 0) + 1 end
            if self.seen_names[name] == 2 then self.names[name] = true end
        end
    end
end

-- Some books set the first words after a break in capitals.
function Stretch:without_capitals(text)
    local head, rest, words = "", text, 0
    while words < 10 and rest ~= "" do
        local word, after = match(rest, "^(%S+%s*)(.*)$")
        if not word then break end
        head, rest, words = head .. word, after, words + 1
    end
    if not find(head, "%u%u") and not find(head, "%u\u{2019}") and not find(head, "%u'") then
        return (gsub(head, "%a", string.upper, 1)) .. rest
    end
    head = gsub(gsub(head, "\u{2019}", "\1"), "%u[%u'\1]+", function(word)
        local name = sub(word, 1, 1) .. lower(sub(word, 2))
        return self.names[gsub(name, "\1", "\u{2019}")] and name or lower(word)
    end)
    return (gsub(gsub(head, "%a", string.upper, 1), "\1", "\u{2019}")) .. rest
end

-- The words of a paragraph as the net and the facts want them.
function Stretch:take_in()
    self.known = self.known + 1
    local p, m = self.prose[self.known], self.model
    p.text = self:without_capitals(p.text)
    p.words, p.names, p.counts, p.has_speech = count_words(p.text), {}, {}, false
    local ids
    if p.first == self.known then
        ids = {}
        self.ids, self.said, p.words_before = ids, {}, 0
    else
        ids, p.words_before = self.ids, self.prose[self.known - 1].words_before + self.prose[self.known - 1].words
    end
    p.ids, p.starts_at = ids, #ids
    local counts, said = p.counts, self.said
    each_word(p.text, function(kind, word)
        local id = NUMBER
        if kind == "name" then
            id = said[word] and #ids - said[word] < KNOWN_FOR and KNOWN_NAME or A_NAME
            said[word], p.names[word] = #ids + 1, true
            word = lower(word)
            counts[word] = (counts[word] or 0) + 1
        elseif kind == "number" then
            counts["<num>"] = (counts["<num>"] or 0) + 1
        else
            id = m.words[word] or UNKNOWN
            if word == "\"" then p.has_speech = true end
            if #word > 2 and not COMMON[word] then counts[word] = (counts[word] or 0) + 1 end
        end
        ids[#ids + 1] = id
        p.first_word = p.first_word or kind == "word" and word or kind
    end)
    ids[#ids + 1] = PARAGRAPH
    for name in p.text:gmatch("%u%l+") do
        if self.names[name] then p.names[name] = true end
    end
end

-- How much two groups of paragraphs have in common, 0 to 1.
function Stretch:likeness(from, gap, to)
    local rarity, before, after = self.model.rarity, {}, {}
    for i = from, to do
        local all = i < gap and before or after
        for word, count in pairs(self.prose[i].counts) do all[word] = (all[word] or 0) + count end
    end
    local both, one, other = 0, 0, 0
    for word, count in pairs(before) do
        local weight = (rarity[word] or RARE) ^ 2
        one = one + count * count * weight
        if after[word] then both = both + count * after[word] * weight end
    end
    for word, count in pairs(after) do other = other + (count * (rarity[word] or RARE)) ^ 2 end
    return both / math.sqrt(1 + one * other)
end

local function yes(value) return value and 1 or 0 end

-- In the order the net was trained with.
function Stretch:facts(i, last)
    local prose = self.prose
    local p, n, first = prose[i - 1], prose[i], prose[i].first
    local function speech(from, to)
        local count = 0
        for j = from, to do count = count + yes(prose[j].has_speech) end
        return count / (to - from + 1)
    end
    local before, after = {}, {}
    for j = math.max(first, i - 6), i - 1 do for name in pairs(prose[j].names) do before[name] = true end end
    for j = i, math.min(last, i + 2) do for name in pairs(prose[j].names) do after[name] = true end end
    local count_before, count_after, new, lost, words_after = 0, 0, 0, 0, 0
    for name in pairs(before) do count_before, lost = count_before + 1, lost + yes(not after[name]) end
    for name in pairs(after) do count_after, new = count_after + 1, new + yes(not before[name]) end
    for j = i, math.min(last, i + 2) do words_after = words_after + prose[j].words end

    local bare = strip_end(p.text, CLOSING)
    local trailing = sub(strip_end(p.text, { "\"", "\u{201D}", "\u{2019}", " " }), -3)
    -- The usual "[^%.!%?]*$" takes minutes for a very long sentence.
    local last_sentence = strip_end(p.text, { ".", "!", "?", "\"", "\u{201D}", " " })
    last_sentence = match(last_sentence, "^.*[%.!%?](.*)$") or last_sentence
    local had = 0
    local start = gsub(gsub(gsub(n.text, "^\u{201C}", ""), "^\u{2018}", ""), "^[^%w_\128-\255]+", "")
    local first_name = match(start, "^%a+")
    for word in gsub(lower(n.text), "[\128-\255]", " "):gmatch("[%w_]+") do had = had + yes(word == "had") end
    return {
        log(1 + p.words), log(1 + n.words), yes(p.has_speech), yes(n.has_speech), yes(bare ~= p.text),
        speech(math.max(first, i - 3), i - 1), speech(i, math.min(last, i + 2)), yes(begins_with_time(n.text)),
        yes(sub(bare, -1) == "!"), yes(sub(bare, -1) == "?"), yes(trailing == "..." or trailing == ". ."),
        new / (1 + count_after), lost / (1 + count_before),
        yes(first_name and n.names[first_name]), yes(PRONOUNS[n.first_word]), had / (5 + n.words) * 10,
        self:likeness(math.max(first, i - 2), i, math.min(last, i + 1)),
        self:likeness(math.max(first, i - 6), i, math.min(last, i + 5)),
        log(1 + words_after), log(1 + count_words(last_sentence)), yes(ARTICLES[n.first_word]),
        log(1 + count_words(match(n.text, "^[^%.!%?]*"))), yes(not (p.has_speech or n.has_speech)),
    }
end

function Stretch:rate()
    self.scored = self.scored + 1
    local i, prose = self.scored, self.prose
    local n = prose[i]
    local settled = self.model.settled
    if n.first == i then self.sure_at = 0 end
    if n.first == i or n.words_before - (self.sure_at or 0) < settled then return end
    local last = i
    while last < i + 5 and prose[last + 1] and prose[last + 1].first == n.first do last = last + 1 end
    local score = self.model:score(n.ids, n.starts_at, self:facts(i, last))
    self.scores[n.index] = score
    if score >= self.model.sure then self.sure_at = n.words_before end
end

-- All kinds first, for the names; then as far as needed: the net looks 6 paragraphs ahead,
-- and 56 words, which may be more than those. A book that prints its breaks doesn't need the net.
function Stretch:step(last, only_breaks)
    if self.read < #self.texts then
        self:sort()
        return true
    end
    if only_breaks or next(self.breaks) then return false end
    local prose = self.prose
    local n = prose[self.scored + 1]
    if not n or n.index > last then return false end
    local known = prose[self.known]
    if self.known < #prose and (self.known < self.scored + 6
            or known.first == n.first and #known.ids - (n.starts_at or 0) < AFTER) then
        self:take_in()
    else
        self:rate()
    end
    return true
end

return stops
