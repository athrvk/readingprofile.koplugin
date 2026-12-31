-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Will a new book suit this reader: how many evenings it takes, and how its text compares with the
books read before. Works on a snapshot of the tally. Pure: no KOReader imports, no clock.

    fit.start(items, page_count) -> page   where the story begins: items as in backmatter.page
    fit.is_new(snap, book_id, at) -> boolean
                                           never read here before today, and begun at its start. at:
                                           where it is open, 0 to 1
    fit.size(sample) -> nil | { units, screens }
        sample = { sizes = { units of a page ... }, pages = pages of the story, at_once = pages in
                   view, text = { units, sentences, pages, words, uncommon } }
    fit.time(snap, seconds, C) -> nil | { days, is_evening }
                                           in usual reading days of this reader. Other open books
                                           take nothing from them: a new book mostly got its days to
                                           itself (docs/contracts-profile.md)
    fit.compare(snap, text, lang, book_id, C) -> { longer = one|nil, rarer = one|nil }
        one = { this, others, books, factor }: words in a sentence, or uncommon words in a hundred,
        here and in the middle one of so many earlier books
    fit.of(snap, sample, predict, lang, book_id, C) -> nil | { days, is_evening, longer, rarer }
    fit.told(more) -> nil | "longer"|"rarer"   the clearer one of the two

Every doubt gives nil. The rules: docs/contracts-profile.md, "A book that is new here".
]]

local backmatter = require("readingprofile_backmatter")
local constants = require("readingprofile_constants")

local fit = {}

-- The first part of at least this share of the book is the story, if it begins early enough.
local PART, LEAST_PART_PAGES, LATEST_START = 0.01, 3, 0.1
-- "Begun at its start", as a share of the book.
local START = 0.02
-- With fewer sentences their length says nothing: a page of verse, a list.
local MIN_SENTENCES = 100
-- Written without spaces: their units are characters, and nobody asks how many a sentence has.
local NO_WORDS = { zh = true, ja = true, th = true, lo = true, km = true, my = true }
-- From so many days on, to so many.
local ROUND_FROM, ROUND_TO = 20, 5

local function amount(value)
    return type(value) == "number" and value > 0 and value < math.huge and value or 0
end

local function middle(list)
    table.sort(list)
    return (list[math.floor((#list + 1) / 2)] + list[math.ceil((#list + 1) / 2)]) / 2
end

function fit.start(items, page_count)
    local pages, from = {}, backmatter.parts(items, page_count).story or 1
    for _, item in ipairs(type(items) == "table" and items or {}) do
        local page = type(item) == "table" and tonumber(item.page)
        if page and page >= from then pages[#pages + 1] = page end
    end
    table.sort(pages)
    local least = math.max(LEAST_PART_PAGES, page_count * PART)
    for i, page in ipairs(pages) do
        if page > page_count * LATEST_START then break end
        if (pages[i + 1] or page_count + 1) - page >= least then return math.max(1, page) end
    end
    return from
end

function fit.is_new(snap, book_id, at)
    local book = snap.books[book_id]
    -- One without a page read isn't in there: it may have been read elsewhere before.
    if not book then return at <= START end
    return book.first_day == snap.today and not book.finished_day and (book.first_seen_progress or at) <= START
end

function fit.size(sample)
    if type(sample) ~= "table" or not sample.sizes or #sample.sizes == 0 then return nil end
    local sum = 0
    for _, units in ipairs(sample.sizes) do sum = sum + units end
    local units = sum / #sample.sizes * amount(sample.pages)
    if units <= 0 then return nil end
    return { units = units, screens = math.ceil(sample.pages / math.max(1, amount(sample.at_once))) }
end

function fit.time(snap, seconds, C)
    C = C or constants.defaults
    local read_s, dark_s, days = 0, 0, 0
    for day = snap.today - C.FIT_DAYS, snap.today - 1 do
        local entry = snap.days[day]
        if entry and entry.reading then
            days, read_s = days + 1, read_s + amount(entry.read_s)
            local band = entry.band_s or {}
            dark_s = dark_s + amount(band.e) + amount(band.n)
        end
    end
    if days < C.FIT_READING_DAYS or read_s <= 0 or amount(seconds) == 0 then return nil end
    local count = seconds / (read_s / days)
    if count > C.FIT_MOST_DAYS then return nil end
    -- Nobody knows it to the day so far ahead.
    local step = count >= ROUND_FROM and ROUND_TO or 1
    return { days = math.max(1, math.floor(count / step + 0.5) * step), is_evening = dark_s / read_s >= C.FIT_EVENING_SHARE }
end

-- Words in a sentence, uncommon words in a hundred. Where a page ends a sentence is cut in two:
-- one too many on each page, more often in large letters.
local function manner(text, lang)
    if type(text) ~= "table" then return nil, nil end
    local sentences = amount(text.sentences) - amount(text.pages)
    return sentences >= MIN_SENTENCES and not NO_WORDS[lang:match("^%a+")] and amount(text.units) / sentences or nil,
        amount(text.words) > 0 and 100 * amount(text.uncommon) / text.words or nil
end

local function clearly_more(this, others, factor, C)
    if not this or #others < C.FIT_BOOKS then return nil end
    local usual = middle(others)
    if usual <= 0 or this < usual * factor or this < others[#others] * C.FIT_OVER_EACH then return nil end
    -- As they are shown: "3, not 3" would be no difference.
    local shown, shown_usual = math.floor(this + 0.5), math.floor(usual + 0.5)
    if shown <= shown_usual then return nil end
    return { this = shown, others = shown_usual, books = #others, factor = this / usual }
end

function fit.compare(snap, text, lang, book_id, C)
    C = C or constants.defaults
    if not lang or not text or amount(text.units) < C.FIT_BOOK_UNITS then return {} end
    local this, before = snap.books[book_id], {}
    for id, book in pairs(snap.books) do
        if id ~= book_id and book.lang == lang and book.text and amount(book.text.units) >= C.FIT_BOOK_UNITS
                and book.last_day and (not this or not this.first_day or book.first_day <= this.first_day) then
            before[#before + 1] = { id = id, book = book }
        end
    end
    table.sort(before, function(a, b)
        if a.book.last_day ~= b.book.last_day then return a.book.last_day > b.book.last_day end
        return a.id > b.id
    end)
    local lengths, shares = {}, {}
    for i = 1, math.min(#before, C.FIT_MOST_BOOKS) do
        local length, share = manner(before[i].book.text, lang)
        lengths[#lengths + 1], shares[#shares + 1] = length, share
    end
    local length, share = manner(text, lang)
    return { longer = clearly_more(length, lengths, C.FIT_LONGER, C),
        rarer = clearly_more(share, shares, C.FIT_RARER, C) }
end

function fit.told(more)
    local longer, rarer = more.longer, more.rarer
    if longer and rarer then return longer.factor >= rarer.factor and "longer" or "rarer" end
    return longer and "longer" or rarer and "rarer" or nil
end

function fit.of(snap, sample, predict, lang, book_id, C)
    C = C or constants.defaults
    local size = predict and fit.size(sample)
    local time = size and fit.time(snap, predict(size.units, size.screens), C)
    if not time then return nil end
    local more = fit.compare(snap, sample.text, lang, book_id, C)
    time.longer, time.rarer = more.longer, more.rarer
    return time
end

return fit
