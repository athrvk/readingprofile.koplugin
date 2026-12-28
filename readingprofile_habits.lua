-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Around which day a book will be done: many futures drawn from this reader's own past
days. Works on a snapshot of the tally. Pure: no KOReader imports, no clock, and the
random numbers come from a seed.

    habits.futures(snap, book_id, units_left, C, seed) -> nil, "early"|"far"
                                                        | { around_day, by_day|nil, first_guess, by_sunday,
                                                            weekend = nil|"likely"|"could" }

Gives what finish.day gives. seed: a whole number; without one it is made from the book
and the day, so that a date doesn't change while someone looks at it.

A future goes day by day until the book is read:

    today       what is left of a sitting in this book, as it is open now, and what a
                reading day like this one usually has beyond that and beyond what was read
                already. Just opened, a whole sitting is left. While one is under way it is
                what a usual sitting has beyond the part that is read; it has outlasted the
                shorter ones, so a longer one is drawn in place of those
    later days  what one of the past days had: days off count, days without recording
                don't. Recent days and those of the same weekday are drawn more often
    this book   gets its share of a day: its part of all that was read since it was
                begun, the last days most. Counted from an earlier day, a new book would
                seem to be neglected. The sitting under way doesn't count yet, or the date
                would move earlier with every page

`by_sunday` is the share of the futures that are done by the end of this week's Sunday.
`weekend` is there from Wednesday to Saturday if `around_day` is on this weekend, so it never
contradicts the date: "likely" if enough of the futures are done by then.

`around_day` is the middle of the futures. Made-up readers were done before it somewhat
more often than after it. The mean miss is still too early, because a book that is put
aside for weeks counts for many days, and no later point of the futures foresees that.
]]

local constants = require("readingprofile_constants")

local habits = {}

-- 1,000 of them took 3.5 times as long and came no nearer to the truth.
local FUTURES = 200
local FAR_DAYS = 60
-- How many recorded days are drawn from, after how many a day counts half, and how much
-- likelier one of the same weekday is.
local PAST_DAYS, HALF_DAYS, WEEKDAY_EXTRA = 56, 21, 3
-- The share of a book. The start is worth half a reading day split evenly between the open books.
local SHARE_DAYS, SHARE_HALF_DAYS, SHARE_START, OTHERS_DAYS = 28, 7, 0.5, 7
-- "One more sitting" is one of the last so many.
local LAST_SITTINGS = 14
-- A whole stretch of weeks may be busier or quieter than the past: a spread of the logarithm.
local LEVEL_SD = 0.2
-- Days are drawn from a table with this many places: one step for each draw.
local PLACES = 256
-- Share of the futures that are done by `by_day`.
local BY_SHARE = 0.8
-- From how many days before a Sunday its weekend is spoken of, and what share of the futures
-- makes it likely. Of the made-up readers about 8 in 10 were done then: tests/logic/weekend_people.lua.
local WEEKEND_DAYS, LIKELY_SHARE = 4, 0.7
-- As finish.day: from here on there is a first guess, and from there it isn't one any more.
local GUESS_DAYS, GUESS_READING_DAYS = 7, 3
local SURE_DAYS, SURE_READING_DAYS = 14, 5

local function amount(value)
    return type(value) == "number" and value > 0 and value < math.huge and value or 0
end

-- Numbers from 0 to 1, without the ends.
local function generator(seed)
    local state = math.floor(seed) % 2147483646 + 1
    return function()
        state = state * 48271 % 2147483647
        return state / 2147483647
    end
end

local function default_seed(book_id, today)
    return (tonumber(book_id) or 0) * 1000003 + today * 7919
end

-- The recorded days before today, the latest first: { day, units, reading, weight }, and how many had reading.
local function past_days(snap)
    local past, reading_days = {}, 0
    for day = snap.today - 1, snap.first_day, -1 do
        local entry = snap.days[day]
        if not (entry and entry.recorded == false) then
            local reading = entry and entry.reading
            past[#past + 1] = { day = day, units = entry and amount(entry.units) or 0, reading = reading,
                weight = 0.5 ^ ((snap.today - day) / HALF_DAYS) }
            if reading then reading_days = reading_days + 1 end
            if #past == PAST_DAYS then break end
        end
    end
    return past, reading_days
end

-- PLACES amounts, each day in as many of them as its weight is worth. weekday: 0 to 6.
local function table_for(past, weekday, only_reading)
    local weights, sum = {}, 0
    for i, one in ipairs(past) do
        local weight = one.weight
        if one.day % 7 == weekday then weight = weight * (1 + WEEKDAY_EXTRA) end
        if only_reading and not one.reading then weight = 0 end
        weights[i], sum = weight, sum + weight
    end
    local places, i, reached = {}, 1, weights[1]
    for place = 1, PLACES do
        local wanted = (place - 0.5) / PLACES * sum
        while reached < wanted and i < #past do
            i = i + 1
            reached = reached + weights[i]
        end
        places[place] = past[i].units
    end
    return places
end

-- The part of the reading that goes into this book, 0 to 1. usual: units of a reading day.
-- closed: how many of the sittings are over.
local function share_of(snap, book_id, usual, closed)
    local today = snap.today
    local from = math.max(today - SHARE_DAYS, snap.books[book_id].first_day or today)
    local mine, all, others, seen = 0, 0, 0, { [book_id] = true }
    for i = 1, closed do
        local sitting = snap.sittings[i]
        local id = sitting.book_id
        if sitting.day >= today - OTHERS_DAYS and sitting.day <= today and not seen[id] then
            seen[id] = true
            local book = snap.books[id]
            if book and not book.finished_day then others = others + 1 end
        end
        if sitting.day >= from and sitting.day <= today then
            local units = amount(sitting.units) * 0.5 ^ ((today - sitting.day) / SHARE_HALF_DAYS)
            all = all + units
            if id == book_id then mine = mine + units end
        end
    end
    local even = 1 / (1 + others)
    -- Taken up again after weeks: what it will get is as unknown as for a new book.
    if mine == 0 then return even end
    local start = SHARE_START * usual
    return (mine + start * even) / (all + start)
end

-- What the last sittings had beyond `read` units, whatever the book: all of them, 0 for the
-- shorter ones, and the longer ones alone.
local function last_sittings(snap, closed, read)
    local all, longer = {}, {}
    for i = closed, math.max(1, closed - LAST_SITTINGS + 1), -1 do
        local left = math.max(0, amount(snap.sittings[i].units) - read)
        all[#all + 1] = left
        if left > 0 then longer[#longer + 1] = left end
    end
    return all, longer
end

local function pick(list, random)
    return list[math.floor(random * #list) + 1] or 0
end

function habits.futures(snap, book_id, units_left, C, seed)
    C = C or constants.defaults
    if type(snap) ~= "table" or not snap.first_day or not snap.books[book_id] or amount(units_left) == 0 then
        return nil, "early"
    end
    local past, reading_days = past_days(snap)
    if #past < GUESS_DAYS or reading_days < GUESS_READING_DAYS then return nil, "early" end

    local today, random = snap.today, generator(tonumber(seed) or default_seed(book_id, snap.today))
    local usual = 0
    for _, one in ipairs(past) do usual = usual + one.units / reading_days end
    -- The last one may still go on.
    local closed, read_now = #snap.sittings, 0
    if closed > 0 and snap.sittings[closed].open then
        read_now = amount(snap.sittings[closed].units)
        closed = closed - 1
    end
    local share = share_of(snap, book_id, usual, closed)
    local sittings, longer = last_sittings(snap, closed, read_now)
    local read_today = snap.days[today] and amount(snap.days[today].units) or 0
    -- By days from now, so that no weekday has to be worked out inside the futures.
    local tables = { [0] = table_for(past, today % 7, true) }
    for ahead = 1, 7 do tables[ahead] = table_for(past, (today + ahead) % 7) end

    -- Once half of them take longer than what is shown, the rest can't change that.
    local ends, late = {}, 0
    for i = 1, FUTURES do
        -- Box and Muller: a normal number from two even ones.
        local level = math.exp(LEVEL_SD * math.sqrt(-2 * math.log(random())) * math.cos(2 * math.pi * random()))
        -- Both are always drawn: the same futures at the start of a sitting and later in it.
        local sitting, other = pick(sittings, random()), pick(longer, random())
        if sitting == 0 then sitting = other end
        local rest = tables[0][math.floor(random() * PLACES) + 1] - read_today - sitting
        local units, ahead = level * (sitting + math.max(0, rest) * share), 0
        local part = level * share
        while units < units_left and ahead <= FAR_DAYS do
            ahead = ahead + 1
            units = units + tables[(ahead - 1) % 7 + 1][math.floor(random() * PLACES) + 1] * part
        end
        ends[i] = ahead
        if ahead > C.FINISH_SHOW_DAYS then
            late = late + 1
            if late > FUTURES / 2 then return nil, "far" end
        end
    end
    table.sort(ends)
    local around, by = ends[FUTURES / 2], ends[math.ceil(FUTURES * BY_SHARE)]
    if around > math.min(C.FINISH_SHOW_DAYS, FAR_DAYS) then return nil, "far" end
    -- Day 3 was a Sunday.
    local to_sunday, in_time = (3 - today) % 7, 0
    for i = 1, FUTURES do
        if ends[i] <= to_sunday then in_time = in_time + 1 end
    end
    local first_guess = #past < SURE_DAYS or reading_days < SURE_READING_DAYS
    local weekend
    if not first_guess and to_sunday >= 1 and to_sunday <= WEEKEND_DAYS and around >= to_sunday - 1 and around <= to_sunday then
        weekend = in_time / FUTURES >= LIKELY_SHARE and "likely" or "could"
    end
    return {
        by_sunday = in_time / FUTURES,
        weekend = weekend,
        around_day = today + around,
        by_day = by <= FAR_DAYS and today + by or nil,
        first_guess = first_guess,
    }
end

return habits
