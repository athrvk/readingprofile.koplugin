-- SPDX-License-Identifier: AGPL-3.0-or-later
local constants = require("readingprofile_constants")
local habits = require("readingprofile_habits")

local TODAY = 20006 -- TODAY % 7 == 0
-- For the draws themselves, however far they go.
local ALL = constants.with({ FINISH_SHOW_DAYS = 60 })

-- plan(ago) -> { [book_id] = units }, or nil for a day off, or false for one that wasn't recorded.
local function snapshot(first_ago, plan)
    local snap = { today = TODAY, first_day = TODAY - first_ago, days = {}, sittings = {}, books = {} }
    for ago = first_ago, 0, -1 do
        local day, read = TODAY - ago, plan(ago)
        local sum = 0
        for id, units in pairs(read or {}) do
            sum = sum + units
            snap.sittings[#snap.sittings + 1] = { day = day, book_id = id, units = units, read_s = units / 4 }
            local book = snap.books[id] or { first_day = day, reading_days = 0 }
            snap.books[id], book.last_day, book.reading_days = book, day, book.reading_days + 1
        end
        snap.days[day] = { units = sum, reading = sum > 0, recorded = read ~= false }
    end
    return snap
end

local function days(snap, book_id, units_left, seed)
    local got = assert(habits.futures(snap, book_id, units_left, ALL, seed))
    return got.around_day - TODAY, got.by_day and got.by_day - TODAY
end

-- { name, first day, plan, book, units left, around from, to }
local READERS = {
    { "a novel, 5,000 words every evening", 40, function(ago) return ago > 0 and { [1] = 5000 } end, 1, 20000, 3, 4 },
    { "a novel that ends in this sitting", 40, function(ago) return ago > 0 and { [1] = 5000 } end, 1, 3000, 0, 0 },
    { "a Chinese web serial by the character", 60, function(ago) return ago > 0 and { [1] = 30000 } end,
        1, 300000, 8, 11 },
    { "poems every other day", 50, function(ago) return ago % 2 == 1 and { [1] = 800 } or nil end, 1, 4000, 7, 10 },
    -- TODAY is a weekend day, and so is the one before.
    { "a textbook at weekends only", 55, function(ago) return ago > 0 and ago % 7 < 2 and { [1] = 6000 } or nil end,
        1, 11000, 4, 9 },
    { "two books by turns", 42, function(ago) return ago > 0 and { [1 + ago % 2] = 4000 } end, 1, 12000, 3, 7 },
    { "a new book gets time once the last one is done", 42,
        function(ago) return ago > 4 and { [1] = 4000 } or ago > 0 and { [2] = 4000 } or nil end, 2, 12000, 2, 4 },
    { "a book taken up again after weeks", 50,
        function(ago) return ago > 40 and { [1] = 4000 } or ago > 0 and { [2] = 4000 } or nil end, 1, 12000, 2, 8 },
}

return {
    ["readers and books: around which day"] = function()
        for _, case in ipairs(READERS) do
            local name, first_ago, plan, book_id, units_left, from, to = unpack(case)
            local around, by = days(snapshot(first_ago, plan), book_id, units_left)
            assert(around >= from and around <= to, name .. ": in " .. around .. " days")
            assert(by == nil or by >= around, name)
        end
    end,

    ["days without recording aren't days off"] = function()
        local function reader(gap)
            return snapshot(40, function(ago)
                if ago > 5 and ago <= 25 then return gap end
                return ago > 0 and { [1] = 5000 } or nil
            end)
        end
        local off, unrecorded = days(reader(nil), 1, 40000), days(reader(false), 1, 40000)
        assert_near(unrecorded, 7, 1)
        assert(off > unrecorded + 2)
    end,

    ["what was read today isn't expected again"] = function()
        -- 9,000 units a day in three sittings.
        local function reader(last_ago)
            local snap = snapshot(40, function(ago) return ago >= last_ago and { [1] = 9000 } or nil end)
            for _, sitting in ipairs(snap.sittings) do sitting.units = 3000 end
            return snap
        end
        assert_eq(days(reader(1), 1, 7000), 0)
        assert_eq(days(reader(0), 1, 7000), 1)
    end,

    ["the date stays while a sitting goes on"] = function()
        -- An evening each of 40 pages or so, `others` of every 2 in another book.
        local function evening(others)
            return function(ago)
                if ago == 0 or ago % 7 == 3 then return nil end
                return { [ago % 2 < others and 2 or 1] = 200 * (30 + ago * 7 % 21) }
            end
        end
        each_case({
            { "alone, middle", 0, 4000, 30000, 0 },
            { "alone, near the end", 0, 7000, 30000, 0 },
            { "beside another book, middle", 1, 4000, 14000, 0 },
            { "beside another book, near the end", 1, 7000, 14000, 0 },
            { "beside another book, weeks to go", 1, 7000, 60000, 0 },
            -- Then it does come nearer: an evening of 7,500 words becomes one of 8,800.
            { "a few pages before the end of the book", 1, 7500, 8500, 1 },
        }, function(row)
            local _, others, read, units_left, nearer = unpack(row)
            local snap = snapshot(60, evening(others))
            local opened = days(snap, 1, units_left)
            snap.days[TODAY] = { units = read, reading = true, recorded = true }
            local sitting = { day = TODAY, book_id = 1, units = read, read_s = read / 4, open = true }
            snap.sittings[#snap.sittings + 1] = sitting
            assert_eq(days(snap, 1, units_left - read), opened - nearer)
        end)
    end,

    ["the same seed gives the same day, and the day hardly depends on it"] = function()
        local snap = snapshot(50, function(ago) return ago % 3 > 0 and { [1] = 1000 * (1 + ago % 5) } or nil end)
        local first, last = 60, 0
        for seed = 1, 20 do
            local around = days(snap, 1, 20000, seed)
            assert_eq(days(snap, 1, 20000, seed), around)
            first, last = math.min(first, around), math.max(last, around)
        end
        assert(last - first <= 2, first .. " to " .. last)
        assert_eq({ days(snap, 1, 20000) }, { days(snap, 1, 20000) })
    end,

    ["when there is no date, and when it is a guess"] = function()
        local function every(step)
            return function(ago) return ago > 0 and ago % step == 0 and { [1] = 5000 } or nil end
        end
        for _, case in ipairs({ { 6, 1, "early" }, { 12, 6, "early" }, { 7, 1, true }, { 13, 1, true },
            { 14, 1, false }, { 30, 7, true } }) do
            local got, why = habits.futures(snapshot(case[1], every(case[2])), 1, 6000, ALL)
            assert_eq(got and got.first_guess or why or false, case[3], case[1] .. " days, every " .. case[2])
        end
        local got, why = habits.futures(snapshot(40, every(1)), 1, 200000)
        assert_eq(got, nil)
        assert_eq(why, "far")
    end,

    ["the weekend is spoken of when the date is on it, and as likely only when it is"] = function()
        local function every_day(ago) return ago > 0 and { [1] = 5000 } or nil end
        local function uneven(ago) return ago > 0 and { [1] = ({ 0, 1000, 5000, 9000, 14000 })[1 + ago * 3 % 5] } or nil end
        each_case({
            { "Tuesday is too early", 5, every_day, 27000, nil },
            { "Wednesday", 4, every_day, 19000, "likely" },
            { "Friday", 2, every_day, 9000, "likely" },
            { "Friday, done before Saturday", 2, every_day, 3000, nil },
            { "Friday, hardly before Tuesday", 2, every_day, 22000, nil },
            { "Thursday, a reader by fits and starts", 3, uneven, 23000, "could" },
            { "Saturday", 1, every_day, 8000, "likely" },
            { "Sunday has no weekend ahead", 0, every_day, 8000, nil },
            { "Friday, a first guess", 2, every_day, 9000, nil, 10 },
        }, function(row)
            local _, to_sunday, plan, units_left, wanted, first_ago = unpack(row, 1, 6)
            local snap = snapshot(first_ago or 50, plan)
            -- The same days, moved until today is that far from a Sunday: day 3 was one.
            local by = (3 - to_sunday - TODAY) % 7
            local moved = { today = TODAY + by, first_day = snap.first_day + by, days = {}, sittings = snap.sittings, books = snap.books }
            for day, entry in pairs(snap.days) do moved.days[day + by] = entry end
            for _, sitting in ipairs(snap.sittings) do sitting.day = sitting.day + by end
            snap.books[1].first_day, snap.books[1].last_day = snap.books[1].first_day + by, snap.books[1].last_day + by
            assert_eq(habits.futures(moved, 1, units_left, ALL).weekend, wanted)
        end)
    end,

    ["broken input"] = function()
        local snap = snapshot(40, function(ago) return ago > 0 and { [1] = 5000 } or nil end)
        for _, units in ipairs({ 0, -1, 0 / 0, math.huge, "many" }) do
            assert_eq(select(2, habits.futures(snap, 1, units)), "early")
        end
        assert_eq(select(2, habits.futures(nil, 1, 100)), "early")
        assert_eq(select(2, habits.futures({ books = {} }, 1, 100)), "early")
        assert_eq(select(2, habits.futures(snap, 9, 100)), "early")
        -- Units that are none, and a book and a sitting nobody knows.
        snap.days[TODAY - 1].units, snap.days[TODAY - 2] = 0 / 0, nil
        snap.sittings[1].units, snap.sittings[2].book_id, snap.sittings[3].units = -5, nil, nil
        snap.books[1].first_day = nil
        assert(habits.futures(snap, 1, 6000, ALL))
    end,
}
