-- SPDX-License-Identifier: AGPL-3.0-or-later
local constants = require("readingprofile_constants")
local finish = require("readingprofile_finish")
local habits = require("readingprofile_habits")

local TODAY = 20000
local C = {}
for name, value in pairs(constants.defaults) do C[name] = value end
C.PROFILE_SPEED_MIN_UNITS, C.PROFILE_SPEED_SPREAD, C.FINISH_SHOW_DAYS = 10000, 0.35, 7
-- For the draws themselves, however far they go.
local ALL = {}
for name, value in pairs(C) do ALL[name] = value end
ALL.FINISH_SHOW_DAYS = 60

-- `units` = { [days before today] = units read that day, in book 1 }
local function snapshot(first_ago, units)
    local snap = { today = TODAY, first_day = TODAY - first_ago, days = {}, sittings = {}, langs = {},
        books = { [1] = { pages = 100, units_per_page = 200, reading_days = 0, last_day = TODAY - 1 } } }
    for ago = first_ago, 0, -1 do
        if units[ago] then
            snap.days[TODAY - ago] = { units = units[ago], reading = true, recorded = true }
            snap.books[1].reading_days = snap.books[1].reading_days + 1
            snap.sittings[#snap.sittings + 1] = { day = TODAY - ago, units = units[ago], book_id = 1,
                read_s = units[ago] / 4 }
        end
    end
    return snap
end

local function daily(first_ago, units, step)
    local list = {}
    for ago = 1, first_ago, step or 1 do list[ago] = units end
    return list
end

-- finish.day while readingprofile_habits fails.
local function plain_day(...)
    local real = habits.futures
    habits.futures = error
    local ok, day, why = pcall(finish.day, ...)
    habits.futures = real
    assert(ok, day)
    return day, why
end

local function speed(changes)
    local s = { lang = "en", wpm = 250, low = 210, high = 290, learning = false }
    for name, value in pairs(changes or {}) do s[name] = value end
    return s
end

local NOON = TODAY * 86400 + 12 * 3600

return {
    ["settled speed: every condition"] = function()
        local snap = { langs = { en = { units = 10000, reading_days = 2 } } }
        assert_eq(finish.settled(snap, speed(), C), true)
        assert_eq(finish.settled(snap, speed({ learning = true }), C), false)
        assert_eq(finish.settled(snap, speed({ lang = "de" }), C), false)
        assert_eq(finish.settled(snap, speed({ high = 300 }), C), false)
        assert_eq(finish.settled(snap, nil, C), false)
        for _, name in ipairs({ "low", "high" }) do
            local part = speed()
            part[name] = nil
            assert_eq(finish.settled(snap, part, C), false)
        end
        -- A book that doesn't say its language.
        local unknown = speed()
        unknown.lang = nil
        assert_eq(finish.settled(snap, unknown, C), false)
        local others = { langs = { none = { units = 90000, reading_days = 9 } } }
        for units, answer in pairs({ [9999] = false, [10000] = true }) do -- its own words count, not those of others
            unknown.units = units
            assert_eq(finish.settled(others, unknown, C), answer)
        end
        snap.langs.en.units = 9999
        assert_eq(finish.settled(snap, speed(), C), false)
        snap.langs.en = { units = 10000, reading_days = 1 }
        assert_eq(finish.settled(snap, speed(), C), false)
    end,
    ["time left, and none without something to go by"] = function()
        -- Time left.
        do
            local snap = snapshot(3, daily(3, 5000))
            local live = { book_id = 1, screens_left = 50, chapter_pages = { 10, 20, 30, 40 }, chapter_no = 3 }
            local asked
            local function predict(units, turns)
                asked = { units, turns }
                return 3000
            end
            assert_eq(finish.left(live, snap, predict),
                { left_s = 3000, units_left = 10000, chapters_done = 2, chapters_left = 2 })
            assert_eq(asked, { 10000, 50 })
            live.chapter_no = 0
            assert_eq(finish.left(live, snap, predict).chapters_done, 0)
            assert_eq(finish.left(live, snap, predict).chapters_left, 4)
            live.chapter_pages = {}
            assert_eq(finish.left(live, snap, predict), { left_s = 3000, units_left = 10000 })
            -- Pages counted ahead: as they are, and in the average of the rest. The last: behind the story, all pictures.
            snap.books[1].layout_pages = 20
            for _, row in ipairs({ { 1000, 20, 4750 }, { 6000, 20, 13500 }, { 30, 50, 30 } }) do
                live.ahead = { units = row[1], screens = row[2] }
                assert_eq(finish.left(live, snap, predict).units_left, row[3])
            end
        end
        -- No time left without something to go by.
        do
            local live = { book_id = 1, screens_left = 50, chapter_pages = {}, chapter_no = 0 }
            local function predict() return 3000 end
            local snap = snapshot(3, daily(3, 5000))
            assert_eq(finish.left(live, snap, nil), nil)
            assert_eq(finish.left(live, snap, function() return 0 end), nil)
            assert_eq(finish.left(nil, snap, predict), nil)
            snap.books[1].layout_pages = 19
            assert_eq(finish.left(live, snap, predict), nil)
            snap.books[1].layout_pages = 20
            assert_eq(finish.left(live, snap, predict) ~= nil, true)
            live.book_id = 9
            assert_eq(finish.left(live, snap, predict), nil)
        end
    end,
    ["the finish day comes from the habits, and from the plain rule if they fail"] = function()
        local snap = snapshot(20, daily(20, 5000))
        local function with(futures)
            local real = habits.futures
            habits.futures = futures
            local ok, day, why = pcall(finish.day, snap, 1, 12000)
            habits.futures = real
            assert(ok, day)
            return { day or false, why }
        end
        assert_eq({ finish.day(snap, 1, 12000) }, { habits.futures(snap, 1, 12000) })
        local asked
        assert_eq(with(function(...)
            asked = { ... }
            return "a day"
        end), { "a day" })
        assert_eq(asked, { snap, 1, 12000, constants.defaults })
        -- No date is an answer too.
        assert_eq(with(function() return nil, "far" end), { false, "far" })
        assert_eq(with(function() error("broken") end)[1].around_day, TODAY + 2)
    end,
    ["plain rule: a steady reader: worked out by hand"] = function()
        -- 5,000 a day, 12,000 to go: today, tomorrow, the day after.
        local got = plain_day(snapshot(20, daily(20, 5000)), 1, 12000)
        assert_eq(got, { around_day = TODAY + 2, by_day = TODAY + 2, first_guess = false })
    end,
    ["plain rule: which days count: days off, not days without the plugin, and not today"] = function()
        -- Days off stretch it.
        do
            local every = plain_day(snapshot(28, daily(28, 5000)), 1, 50000, ALL)
            local second = plain_day(snapshot(28, daily(28, 5000, 2)), 1, 50000, ALL)
            assert_eq(every.around_day, TODAY + 9)
            assert_near(second.around_day, TODAY + 19, 2)
            assert_eq(second.by_day > second.around_day, true)
        end
        -- Days that weren't recorded aren't days off.
        do
            local snap = snapshot(28, daily(20, 5000))
            for ago = 21, 28 do snap.days[TODAY - ago] = { units = 0, recorded = false } end
            assert_eq(plain_day(snap, 1, 50000, ALL).around_day, TODAY + 9)
        end
        -- Today's reading so far isn't a usual day.
        do
            local units = daily(20, 5000)
            units[0] = 90000
            assert_eq(plain_day(snapshot(20, units), 1, 12000).around_day, TODAY + 2)
        end
    end,
    ["plain rule: a new book, one that was only opened, one untouched for two weeks: the part each gets"] = function()
        -- A new book gets an even part.
        do
            local snap = snapshot(20, daily(20, 6000))
            snap.books[2] = { last_day = TODAY - 1, reading_days = 5 }
            snap.books[3] = { last_day = TODAY - 1, reading_days = 5 }
            for id = 2, 3 do
                snap.sittings[#snap.sittings + 1] = { day = TODAY - 1, units = 600, book_id = id, read_s = 150 }
            end
            snap.books[1].reading_days = 2
            assert_eq(plain_day(snap, 1, 12000).around_day, TODAY + 5) -- a third: 2,000 a day
        end
        -- A file that was only opened takes no time.
        do
            local snap = snapshot(20, daily(20, 6000))
            snap.books[1].reading_days = 2
            snap.books[2] = { last_day = TODAY, reading_days = 0 }
            snap.books[3] = { last_day = TODAY + 3600, reading_days = 0 } -- by a clock that was wrong
            assert_eq(plain_day(snap, 1, 12000).around_day, TODAY + 1)
        end
        -- A book untouched for two weeks gets an even part, not none.
        do
            local snap = snapshot(28, {})
            for ago = 1, 28 do snap.days[TODAY - ago] = { units = 6000, reading = true, recorded = true } end
            for ago = 1, 14 do
                snap.sittings[#snap.sittings + 1] = { day = TODAY - ago, units = 6000, book_id = 2, read_s = 1 }
            end
            snap.books[1].last_day, snap.books[1].reading_days = TODAY - 20, 5
            snap.books[2] = { last_day = TODAY - 1, reading_days = 14 }
            assert_eq(plain_day(snap, 1, 12000).around_day, TODAY + 3)
        end
        -- Two books share the time.
        do
            local snap = snapshot(20, daily(20, 5000))
            snap.books[2] = { last_day = TODAY - 7, reading_days = 3 }
            local own = #snap.sittings
            for ago = 7, 14 do
                snap.sittings[#snap.sittings + 1] = { day = TODAY - ago, units = 8750, book_id = 2, read_s = 1 }
            end
            assert_eq(plain_day(snap, 1, 12000).around_day, TODAY + 4) -- half: 2,500 a day
            snap.sittings[own + 1].day = TODAY - 8
            assert_eq(plain_day(snap, 1, 12000).around_day, TODAY + 2)
            snap.sittings[own + 1].day = TODAY - 7
            snap.books[2].last_day, snap.books[2].finished_day = TODAY - 1, TODAY - 1
            assert_eq(plain_day(snap, 1, 12000).around_day, TODAY + 2)
        end
    end,
    ["plain rule: first a guess, no date beyond the limit, the same date all day"] = function()
        -- First guess, then sure.
        do
            local got, why = plain_day(snapshot(6, daily(6, 5000)), 1, 12000, ALL)
            assert_eq({ got == nil, why }, { true, "early" })
            got, why = plain_day(snapshot(7, { [1] = 5000, [4] = 5000 }), 1, 12000, ALL)
            assert_eq({ got == nil, why }, { true, "early" })
            assert_eq(plain_day(snapshot(7, { [1] = 5000, [4] = 5000, [6] = 5000 }), 1, 12000, ALL).first_guess, true)
            assert_eq(plain_day(snapshot(13, daily(13, 5000)), 1, 12000, ALL).first_guess, true)
            assert_eq(plain_day(snapshot(14, daily(14, 5000)), 1, 12000, ALL).first_guess, false)
            assert_eq(plain_day(snapshot(14, daily(8, 5000, 2)), 1, 12000, ALL).first_guess, true) -- 4 reading days
        end
        -- No date beyond a week.
        do
            local snap = snapshot(20, daily(20, 1000))
            assert_eq(plain_day(snap, 1, 8000).around_day, TODAY + 7)
            local got, why = plain_day(snap, 1, 8001)
            assert_eq({ got == nil, why }, { true, "far" })
            assert_eq(plain_day(snap, 1, 61000, ALL).around_day, TODAY + 60)
            got, why = plain_day(snap, 1, 61001, ALL)
            assert_eq({ got == nil, why }, { true, "far" })
            assert_eq(select(2, plain_day(snapshot(28, {}), 1, 1000)), "early")
        end
        -- The same day gives the same date.
        do
            local units = { 5000, 0, 9000, 2000, 100, 7000, 3000, 0, 0, 4000, 12000, 800, 50, 6000 }
            local first = plain_day(snapshot(14, units), 1, 60000, ALL)
            assert_eq(plain_day(snapshot(14, units), 1, 60000, ALL), first)
            assert_eq(first.by_day >= first.around_day, true)
        end
    end,
    ["in usual weeks"] = function()
        local function weeks(part, n)
            return finish.weeks({ left_s = part * 10000 }, { n = n or 28, usual = { read_s = 10000 } })
        end
        for part, want in pairs({ [0.75] = 1, [1.49] = 1, [1.5] = 1.5, [1.74] = 1.5, [1.75] = 2, [2.3] = 2.5,
            [2.9] = 3, [3.4] = 3, [3.5] = 4, [12] = 12 }) do
            assert_eq(weeks(part), want, part)
        end
        assert_eq({ weeks(0.74) == nil, weeks(12.01) == nil, weeks(2, 27) == nil }, { true, true, true })
        assert_eq(finish.weeks(nil, { n = 28, usual = { read_s = 1 } }), nil)
        assert_eq(finish.weeks({ left_s = 1 }, nil), nil)
        assert_eq(finish.weeks({ left_s = 1 }, { n = 40, usual = { read_s = 0 } }), nil)
    end,
    ["opening line"] = function()
        -- Opening line, in order.
        do
            local snap = snapshot(20, daily(20, 8000)) -- sittings of 2,000 s
            local live = { book_id = 1 }
            local now = { ts = NOON, utc_offset_min = 0 }
            local function key(left_s, day, at)
                local got = finish.opening(live, snap, left_s and { left_s = left_s }, day, at or now)
                return got and got.key
            end
            local sure = { around_day = TODAY + 3, first_guess = false }
            assert_eq(key(nil, sure), nil)
            assert_eq(key(2000, sure), "today")
            assert_eq(key(2001, sure), "around")
            assert_eq(key(2001, { around_day = TODAY + 3, first_guess = true }), "around")
            assert_eq(key(2001, { around_day = TODAY + 3, weekend = "could" }), "weekend")
            assert_eq(key(2000, { around_day = TODAY + 3, weekend = "could" }), "today")
            assert_eq(key(2001, nil), "left")
            assert_eq(finish.opening(live, snap, { left_s = 9000 }, sure, now),
                { key = "around", values = { day = TODAY + 3, left_s = 9000 } })
            local wanted = { [3] = "tonight", [4] = "today", [17] = "today", [18] = "tonight", [23] = "tonight" }
            for hour, want in pairs(wanted) do
                assert_eq(key(2000, sure, { ts = TODAY * 86400 + hour * 3600, utc_offset_min = 0 }), want, hour)
            end
            assert_eq(key(2000, sure, { ts = NOON, utc_offset_min = 360 }), "tonight")
            snap.books[1].last_day = TODAY - 6
            assert_eq(key(2000, sure), "today")
            snap.books[1].last_day = TODAY - 7
            assert_eq(finish.opening(live, snap, { left_s = 2000 }, sure, now),
                { key = "back", values = { days = 7, left_s = 2000 } })
        end
        -- The opening line without sittings in four weeks.
        do
            local snap = snapshot(0, {})
            snap.books[1].last_day = TODAY
            assert_eq(finish.opening({ book_id = 1 }, snap, { left_s = 60 }, nil, { ts = NOON }).key, "left")
        end
    end,
}
