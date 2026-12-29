-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
One question a day about the reader's own reading, with answers to choose from. Works on
a snapshot of the tally. Pure: no KOReader imports, no clock.

    quiz.of(snap) -> { question, ... }          all that have a fair answer today
        question = { id, options, answer, exact, period = "month"|"quarter"|nil, title|nil }
            options  two or three { value, amount, note|nil, title|nil }; answer: the place of the right one
            exact    the right value, not rounded
            title    the book it is about
            KINDS[id] says what the values are, NOTES[id] what the notes are
    quiz.pick(questions, kept, today) -> question | nil, kept
        kept = { day, id, guess, seen = { [id] = day } }: what to save. guess is the value
        that was chosen on `day`

Only days that are over count, so the question and its answer stay the same all day. It is
asked only if the right answer is clearly ahead of the next one. The words are in
readingprofile_phrases.lua under quiz.<id>.
]]

local quiz = {}

quiz.KINDS = { weekday = "weekday", band = "band", longest_day = "date", most_book = "title", fastest = "title",
    sitting = "time", longest_sitting = "time", reading_days = "number", book_time = "time", pages_hour = "number",
    most_days = "title", lookups = "title" }
quiz.NOTES = { weekday = "time", band = "time", longest_day = "time", most_book = "time", most_days = "number",
    lookups = "number" }

local MONTH, QUARTER = 28, 90
-- The same question again only after so many days: by then much of its answer is new.
local REST_DAYS = 14
-- By how much the right one has to be ahead.
local AHEAD, AHEAD_IN_PACE = 1.15, 1.08
-- Between two numbers to choose from.
local STEP = 1.6
local ORDER = { "most_book", "weekday", "sitting", "longest_day", "fastest", "band", "book_time", "reading_days",
    "most_days", "pages_hour", "longest_sitting", "lookups" }

-- The same on every device and all day long: 0 to 1.
local function chance(today, salt)
    local state = (today * 7919 + salt * 104729) % 2147483646 + 1
    for _ = 1, 3 do state = state * 48271 % 2147483647 end
    return state / 2147483647
end

-- Of { value, amount, note }: the largest, the next one and any other. nil if it isn't clear.
local function choose(list, today, ahead)
    table.sort(list, function(a, b)
        if a.amount ~= b.amount then return a.amount > b.amount end
        return a.value < b.value
    end)
    if #list < 2 or list[2].amount <= 0 or list[1].amount < ahead * list[2].amount then return nil end
    local options = { list[1], list[2] }
    if #list > 2 then options[3] = list[3 + math.floor(chance(today, 1) * (#list - 2))] end
    return options, list[1]
end

local function question(id, options, right, more)
    if not options then return nil end
    local found = more or {}
    found.id, found.options, found.exact = id, options, found.exact or right.value
    for i, option in ipairs(options) do if option == right then found.answer = i end end
    return found
end

local function by_value(options)
    if options then table.sort(options, function(a, b) return a.value < b.value end) end
    return options
end

-- Books in an order that says nothing.
local function shuffled(options, today)
    if options then
        table.sort(options, function(a, b)
            local x, y = chance(today, 10 + a.value), chance(today, 10 + b.value)
            if x ~= y then return x < y end
            return a.value < b.value
        end)
    end
    return options
end

local function round_to(value, step) return math.max(step, math.floor(value / step + 0.5) * step) end

-- As someone would say it: 7, 25 or 140. Of minutes, whole hours in the end.
local function rounded(value, unit)
    return round_to(value, value < 20 and 1 or value < 120 and 5 or value < 480 and 10 or unit == 60 and 60 or 50)
end

-- The right number between two others, or before or behind them. unit: seconds of a minute, or 1.
-- most: there can't be more, so the numbers aren't rounded either.
local function numbers(id, value, unit, today, more, most)
    local exact = value / unit
    local options, right
    local place = 1 + math.floor(chance(today, 2) * 3)
    while most and place < 3 and exact * STEP ^ (3 - place) > most do place = place + 1 end
    for i = 1, 3 do
        local wanted = exact * STEP ^ (i - place)
        local one = most and round_to(wanted, 1) or rounded(wanted, unit)
        if options and one <= options[#options].amount then return nil end
        options = options or {}
        options[i] = { value = one * unit, amount = one }
        if i == place then right = options[i] end
    end
    more.exact = value
    return question(id, options, right, more)
end

local function median(list)
    table.sort(list)
    return list[math.floor((#list + 1) / 2)]
end

-- What the days that are over add up to.
local function gather(snap)
    local sums = { recorded = 0, reading = 0, read_s = 0, pages = 0, weekdays = {}, bands = {}, days = {}, month = {},
        quarter = {} }
    local function add_books(list, entry)
        for id, part in pairs(entry.books or {}) do
            local book = snap.books[id]
            if book and book.title and book.title ~= "" and part.read_s >= 60 then
                local sum = list[id] or { read_s = 0, units = 0, days = 0 }
                list[id] = sum
                sum.read_s, sum.units, sum.days = sum.read_s + part.read_s, sum.units + (part.units or 0), sum.days + 1
            end
        end
    end
    for day = snap.today - QUARTER, snap.today - 1 do
        local entry = snap.days[day]
        if entry then
            add_books(sums.quarter, entry)
            if day >= snap.today - MONTH and entry.recorded ~= false then
                add_books(sums.month, entry)
                sums.recorded = sums.recorded + 1
                sums.read_s, sums.pages = sums.read_s + entry.read_s, sums.pages + (entry.pages or 0)
                local weekday = sums.weekdays[day % 7] or { n = 0, read_s = 0, day = day }
                sums.weekdays[day % 7] = weekday
                weekday.n, weekday.read_s = weekday.n + 1, weekday.read_s + entry.read_s
                for band, read_s in pairs(entry.band_s or {}) do sums.bands[band] = (sums.bands[band] or 0) + read_s end
                if entry.reading then
                    sums.reading = sums.reading + 1
                    table.insert(sums.days, { value = day, amount = entry.read_s, note = entry.read_s })
                end
            end
        end
    end
    return sums
end

local ask = {}

function ask.weekday(snap, sums)
    if sums.recorded < 21 then return nil end
    local list = {}
    -- Monday first. Day 4 was one.
    for _, one in pairs(sums.weekdays) do
        local usual = one.read_s / one.n
        list[#list + 1] = { value = (one.day - 4) % 7 + 4, amount = usual, note = usual }
    end
    local options, right = choose(list, snap.today, AHEAD)
    return question("weekday", by_value(options), right, { period = "month" })
end

function ask.band(snap, sums)
    if sums.reading < 5 then return nil end
    local list, order = {}, { m = 1, d = 2, e = 3, n = 4 }
    for band in pairs(order) do
        local read_s = sums.bands[band] or 0
        list[#list + 1] = { value = band, amount = read_s, note = read_s }
    end
    local options, right = choose(list, snap.today, AHEAD)
    if options then table.sort(options, function(a, b) return order[a.value] < order[b.value] end) end
    return question("band", options, right, { period = "month" })
end

function ask.longest_day(snap, sums)
    if #sums.days < 5 then return nil end
    local options, right = choose(sums.days, snap.today, AHEAD)
    return question("longest_day", by_value(options), right, { period = "month" })
end

-- One of the books, by what `amount` says of its sums; nil leaves it out.
local function which_book(id, books, snap, period, ahead, amount)
    local list, titles = {}, {}
    for book_id, sum in pairs(books) do
        local value, note = amount(sum, book_id)
        if value then list[#list + 1] = { value = book_id, amount = value, note = note } end
    end
    local options, right = choose(list, snap.today, ahead)
    for _, option in ipairs(options or {}) do
        option.title = snap.books[option.value].title
        -- Two files of one book can't be told apart.
        if titles[option.title] then return nil end
        titles[option.title] = true
    end
    return question(id, shuffled(options, snap.today), right, { period = period })
end

function ask.most_book(snap, sums)
    return which_book("most_book", sums.month, snap, "month", AHEAD, function(sum)
        if sum.read_s >= 600 then return sum.read_s, sum.read_s end
    end)
end

function ask.most_days(snap, sums)
    return which_book("most_days", sums.quarter, snap, "quarter", AHEAD, function(sum)
        if sum.days >= 2 then return sum.days, sum.days end
    end)
end

function ask.fastest(snap, sums)
    -- Languages can't be compared: only the one that was read most.
    local langs, best = {}, nil
    for id, sum in pairs(sums.quarter) do
        local lang = snap.books[id].lang
        if lang then langs[lang] = (langs[lang] or 0) + sum.units end
    end
    for lang, units in pairs(langs) do
        if not best or units > langs[best] or units == langs[best] and lang < best then best = lang end
    end
    return which_book("fastest", sums.quarter, snap, "quarter", AHEAD_IN_PACE, function(sum, id)
        if sum.units >= 5000 and snap.books[id].lang == best then return sum.units / sum.read_s end
    end)
end

function ask.lookups(snap, sums)
    return which_book("lookups", sums.quarter, snap, nil, AHEAD, function(_sum, id)
        local count = snap.books[id].lookups or 0
        if count >= 3 then return count, count end
    end)
end

local function lengths(snap)
    local list = {}
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - MONTH and sitting.day < snap.today and sitting.read_s >= 60 then
            list[#list + 1] = sitting.read_s
        end
    end
    return list
end

function ask.sitting(snap)
    local list = lengths(snap)
    local usual = #list >= 10 and median(list) or 0
    return usual >= 300 and numbers("sitting", usual, 60, snap.today, { period = "month" }) or nil
end

function ask.longest_sitting(snap)
    local list = lengths(snap)
    local longest = #list >= 5 and math.max(unpack(list)) or 0
    return longest >= 300 and numbers("longest_sitting", longest, 60, snap.today, { period = "month" }) or nil
end

function ask.reading_days(snap, sums)
    if sums.recorded < MONTH or sums.reading < 3 then return nil end
    return numbers("reading_days", sums.reading, 1, snap.today, { period = "month" }, MONTH)
end

function ask.pages_hour(snap, sums)
    if sums.pages < 100 then return nil end
    return numbers("pages_hour", math.floor(sums.pages / sums.read_s * 3600 + 0.5), 1, snap.today, { period = "month" })
end

-- One of the books of these weeks, and all the time with it until today.
function ask.book_time(snap, sums)
    local list = {}
    for id in pairs(sums.month) do
        local entry = snap.days[snap.today]
        local today = entry and entry.books and entry.books[id]
        local read_s = (snap.books[id].read_s or 0) - (today and today.read_s or 0)
        if read_s >= 1800 then list[#list + 1] = { id = id, read_s = read_s } end
    end
    if #list == 0 then return nil end
    table.sort(list, function(a, b) return a.id < b.id end)
    local one = list[1 + math.floor(chance(snap.today, 3) * #list)]
    return numbers("book_time", one.read_s, 60, snap.today, { title = snap.books[one.id].title })
end

function quiz.of(snap)
    local questions = {}
    if not snap.first_day then return questions end
    local sums = gather(snap)
    for _, id in ipairs(ORDER) do questions[#questions + 1] = ask[id](snap, sums) end
    return questions
end

function quiz.pick(questions, kept, today)
    kept = type(kept) == "table" and kept or {}
    local seen, by_id = {}, {}
    for _, one in ipairs(questions) do by_id[one.id] = one end
    for id, day in pairs(type(kept.seen) == "table" and kept.seen or {}) do
        -- A day in the future: the clock was wrong.
        if type(day) == "number" and day <= today and today - day <= REST_DAYS then seen[id] = day end
    end
    if kept.day == today and by_id[kept.id] then return by_id[kept.id], kept end
    for _, id in ipairs(ORDER) do
        if by_id[id] and not seen[id] then
            seen[id] = today
            return by_id[id], { day = today, id = id, seen = seen }
        end
    end
    return nil, kept
end

return quiz
