-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How much is left of the open book, and around which day it will be done.
Works on a snapshot of the tally. Pure: no KOReader imports, no clock.

    finish.settled(snap, speed, C) -> boolean
        speed = { lang, wpm, low, high, learning }, the first four from the speed model
    finish.left(live, snap, predict) -> nil | { left_s, units_left, chapters_done|nil, chapters_left|nil }
        predict(units, turns) -> seconds; nil while the speed isn't settled
    finish.day(snap, book_id, units_left, C) -> nil, "early"|"far"
                                              | { around_day, by_day|nil, first_guess, weekend|nil }
        from readingprofile_habits; a plainer rule here takes its place if that fails
    finish.weeks(left, form) -> nil | the same time in the reader's usual weeks: 1, 1.5, 2, 2.5, 3, 4 ... 12
    finish.opening(live, snap, left, day, now) -> nil | { key, values }
        now = { ts, utc_offset_min }
        key = "back" { days, left_s } | "tonight" | "today" | "left" { left_s } | "around" { day, left_s }
            | "weekend" { day, left_s, is_likely }

The snapshot is the one from before this opening, or the book would seem to have
been read today. The rules: docs/contracts-profile.md, "Time left and finish day".
]]

local constants = require("readingprofile_constants")
-- Loaded with this file, so that the first date doesn't wait for it.
local has_habits, habits = pcall(require, "readingprofile_habits")

local finish = {}

-- Pages read in the present layout before its mean page says anything.
local MIN_LAYOUT_PAGES = 20
-- The future is made of the days of the last four weeks.
local FUTURES, PAST_DAYS = 200, 28
local FAR_DAYS = 60
-- Usual weeks: only with four of them behind the normal, and only where the word helps.
local WEEKS_MIN_DAYS, WEEKS_FROM, WEEKS_TO = 28, 0.75, 12
-- Share of the futures that are done by `by_day`.
local BY_SHARE = 0.8
local GUESS_DAYS, GUESS_READING_DAYS = 7, 3
local SURE_DAYS, SURE_READING_DAYS = 14, 5
-- Which other books take time from this one, and how much of it this one gets.
local OTHERS_DAYS, SHARE_DAYS, SHARE_READING_DAYS = 7, 14, 3
local BACK_DAYS = 7
local DAY_START_H, EVENING_H = 4, 18

local function positive(value)
    return type(value) == "number" and value > 0 and value < math.huge and value or nil
end

function finish.settled(snap, speed, C)
    C = C or constants.defaults
    if type(speed) ~= "table" or speed.learning or not positive(speed.wpm) then return false end
    if not positive(speed.low) or not positive(speed.high) then return false end
    -- The tally's name for books that don't say their language.
    local lang = snap.langs[speed.lang or "none"]
    -- Those have little in common, and one may be all pictures: such a book needs words of its own.
    if not speed.lang and (speed.units or 0) < C.PROFILE_SPEED_MIN_UNITS then return false end
    return lang ~= nil and lang.units >= C.PROFILE_SPEED_MIN_UNITS and lang.reading_days >= 2
        and (speed.high - speed.low) / speed.wpm <= C.PROFILE_SPEED_SPREAD
end

function finish.left(live, snap, predict)
    local book = live and snap.books[live.book_id]
    if not book or not predict then return nil end
    if (book.layout_pages or book.pages) < MIN_LAYOUT_PAGES then return nil end
    local turns, per_page = positive(live.screens_left), positive(book.units_per_page)
    if not turns or not per_page then return nil end
    -- The pages counted ahead are known, and tell something about the rest.
    local ahead, read = live.ahead or { units = 0, screens = 0 }, book.layout_pages or book.pages
    per_page = (read * per_page + ahead.units) / (read + ahead.screens)
    local units_left = ahead.units + (turns - ahead.screens) * per_page
    local left_s = positive(predict(units_left, turns))
    if not left_s then return nil end

    local left = { left_s = left_s, units_left = units_left }
    if live.chapter_pages and #live.chapter_pages > 0 and live.chapter_no then
        left.chapters_done = math.max(0, live.chapter_no - 1)
        left.chapters_left = #live.chapter_pages - left.chapters_done
    end
    return left
end

-- The plain rule, for when readingprofile_habits is missing or fails -------------------

-- The part of each day's reading that goes into this book, 0 to 1.
local function share_of(snap, book_id)
    -- Those with a sitting of their own: a file that was only opened takes no time.
    local others, seen = 0, { [book_id] = true }
    for _, sitting in ipairs(snap.sittings) do
        local id = sitting.book_id
        if sitting.day >= snap.today - OTHERS_DAYS and sitting.day <= snap.today and not seen[id] then
            seen[id] = true
            local book = snap.books[id]
            if book and not book.finished_day then others = others + 1 end
        end
    end
    if others == 0 then return 1 end

    local this = snap.books[book_id]
    if this.reading_days < SHARE_READING_DAYS then return 1 / (1 + others) end
    local mine, all = 0, 0
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - SHARE_DAYS and sitting.day < snap.today then
            all = all + sitting.units
            if sitting.book_id == book_id then mine = mine + sitting.units end
        end
    end
    -- Not touched for two weeks: what it will get is as unknown as for a new book.
    if mine == 0 then return 1 / (1 + others) end
    return mine / all
end

-- The same numbers for the same book on the same day, on every device.
local function generator(book_id, today)
    local state = (book_id * 1000003 + today * 7919) % 2147483646 + 1
    return function(n)
        state = state * 48271 % 2147483647
        return math.floor(state / 2147483647 * n) + 1
    end
end

local function plain_day(snap, book_id, units_left, C)
    if not snap.first_day or not snap.books[book_id] or not positive(units_left) then return nil, "early" end

    local past, reading_days = {}, 0
    for day = snap.today - 1, snap.first_day, -1 do
        local entry = snap.days[day]
        if not (entry and entry.recorded == false) then
            past[#past + 1] = entry and entry.units or 0
            if entry and entry.reading then reading_days = reading_days + 1 end
            if #past == PAST_DAYS then break end
        end
    end
    if #past < GUESS_DAYS or reading_days < GUESS_READING_DAYS then return nil, "early" end

    local share, pick = share_of(snap, book_id), generator(book_id, snap.today)
    local ends = {}
    for i = 1, FUTURES do
        local units, ahead = 0, -1 -- the first day drawn is today
        repeat
            ahead = ahead + 1
            units = units + past[pick(#past)] * share
        until units >= units_left or ahead > FAR_DAYS
        ends[i] = ahead
    end
    table.sort(ends)
    local around, by = ends[FUTURES / 2], ends[math.ceil(FUTURES * BY_SHARE)]
    if around > C.FINISH_SHOW_DAYS then return nil, "far" end
    return {
        around_day = snap.today + around,
        by_day = by <= FAR_DAYS and snap.today + by or nil,
        first_guess = #past < SURE_DAYS or reading_days < SURE_READING_DAYS,
    }
end

function finish.day(snap, book_id, units_left, C)
    C = C or constants.defaults
    if has_habits then
        local ok, day, why = pcall(habits.futures, snap, book_id, units_left, C)
        if ok then return day, why end
    end
    return plain_day(snap, book_id, units_left, C)
end

function finish.weeks(left, form)
    if not left or not form or form.n < WEEKS_MIN_DAYS or form.usual.read_s <= 0 then return nil end
    local weeks = left.left_s / form.usual.read_s
    if weeks < WEEKS_FROM or weeks > WEEKS_TO then return nil end
    if weeks < 1.5 then return 1 end
    if weeks < 3 then return math.floor(2 * weeks + 0.5) / 2 end
    return math.floor(weeks + 0.5)
end

local function usual_sitting(snap)
    local lengths = {}
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - PAST_DAYS and sitting.day < snap.today then
            lengths[#lengths + 1] = sitting.read_s
        end
    end
    table.sort(lengths)
    return lengths[math.floor((#lengths + 1) / 2)] or 0
end

function finish.opening(live, snap, left, day, now)
    if not left then return nil end
    local book, left_s = snap.books[live.book_id], left.left_s
    local away = book and book.last_day and snap.today - book.last_day or 0
    if away >= BACK_DAYS then return { key = "back", values = { days = away, left_s = left_s } } end
    if left_s <= usual_sitting(snap) then
        local hour = (now.ts + 60 * (now.utc_offset_min or 0)) % 86400 / 3600
        local evening = hour >= EVENING_H or hour < DAY_START_H
        return { key = evening and "tonight" or "today", values = { left_s = left_s } }
    end
    if day and day.weekend then
        return { key = "weekend", values = { day = day.around_day, left_s = left_s, is_likely = day.weekend == "likely" } }
    end
    if day then
        return { key = "around", values = { day = day.around_day, left_s = left_s } }
    end
    return { key = "left", values = { left_s = left_s } }
end

return finish
