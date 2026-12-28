-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reading on other devices beside the reading here.
local constants = require("readingprofile_constants")
local elsewhere = require("readingprofile_elsewhere")
local story = require("readingprofile_story")
local tells = require("readingprofile_tells")

local C = constants.defaults
local TODAY, DAY_S = 20000, 86400

local function at(day, hour) return (TODAY + day) * DAY_S + hour * 3600 end

-- One page a minute.
local function pages(e, md5, start_ts, minutes)
    for i = 0, minutes - 1 do
        e:add({ md5 = md5, title = "Title " .. md5, page = i + 1, start_ts = start_ts + 60 * i, duration_s = 60 })
    end
end

-- Ten minutes with book 1 yesterday at noon, on this device.
local function snapshot()
    local function day(read_s)
        return { read_s = read_s, pages = read_s / 60, units = read_s * 4, sittings = read_s > 0 and 1 or 0,
            reading = read_s > 0, recorded = true, hour_s = {}, band_s = { m = 0, d = read_s, e = 0, n = 0 },
            books = read_s > 0 and { { read_s = read_s, pages = read_s / 60, units = read_s * 4 } } or {} }
    end
    return { today = TODAY, first_day = TODAY - 9, day_no = 10, days = { [TODAY - 1] = day(600), [TODAY] = day(0),
            [TODAY - 2] = day(0) },
        months = {}, weekday_s = {}, hour_s = { [12] = 600 }, langs = {}, promises = {},
        sittings = { { start_ts = at(-1, 12), end_ts = at(-1, 12) + 600, day = TODAY - 1, read_s = 600, pages = 10,
            units = 2400, book_id = 1, books = 1 } },
        books = { { title = "Here", read_s = 600, pages = 10, units = 2400, reading_days = 1, first_day = TODAY - 1,
            last_day = TODAY - 1 } },
        totals = { read_s = 600, pages = 10, units = 2400, reading_days = 1, sittings = 1, books = 1, finished = 0 } }
end

local function blended(e, offset)
    e:tidy()
    return elsewhere.blend(snapshot(), e.state, { C = C, offset = function() return offset or 0 end,
        find = function(md5) return md5 == "a" and 1 or nil end })
end

return {
    ["time read elsewhere is added to days, books and totals, and never to what speed is made of"] = function()
        each_case({
            { "the same book, the same day", "a", at(-1, 20), 30, { day = 2400, total = 2400, book = 2400, book_days = 1, days = 1, books = 1 } },
            { "the same book, a new day", "a", at(-2, 20), 30, { on = -2, day = 1800, total = 2400, book = 2400, book_days = 2, days = 2, books = 1 } },
            { "a book never opened here", "b", at(-1, 20), 30, { day = 2400, total = 2400, id = -1, book = 1800, book_days = 1, days = 1, books = 2 } },
            { "after midnight it is still that day", "a", at(0, 2), 30, { day = 2400, total = 2400, book = 2400, book_days = 1, days = 1, books = 1 } },
            { "a minute makes no reading day", "a", at(-2, 20), 1, { on = -2, day = 60, total = 660, book = 660, book_days = 1, days = 1, books = 1 } },
            { "before the first day here", "a", at(-20, 20), 30, { day = 600, total = 600, book = 600, book_days = 1, days = 1, books = 1 } },
            { "from tomorrow, by another clock", "a", at(1, 20), 30, { day = 600, total = 600, book = 600, book_days = 1, days = 1, books = 1 } },
        }, function(row)
            local e, want = elsewhere.new(nil, C), row[5]
            pages(e, row[2], row[3], row[4])
            local snap = blended(e)
            local book = snap.books[want.id or 1]
            assert_eq({ snap.days[TODAY + (want.on or -1)].read_s, snap.totals.read_s, book.read_s, book.reading_days,
                snap.totals.reading_days, snap.totals.books },
                { want.day, want.total, want.book, want.book_days, want.days, want.books })
            assert_eq({ snap.totals.units, snap.books[1].units, snap.langs }, { 2400, 2400, {} }, "words")
            local hours = 0
            for _, read_s in pairs(snap.hour_s) do hours = hours + read_s end
            assert_near(hours, want.total, 0.01, "over the hours")
        end)
    end,

    ["the plain snapshot stays as it was: what lies ahead is made from it"] = function()
        local e, snap = elsewhere.new(nil, C), snapshot()
        pages(e, "a", at(-1, 20), 30)
        pages(e, "b", at(-2, 20), 30)
        e:tidy()
        elsewhere.blend(snap, e.state, { C = C, offset = function() return 0 end, find = function() return 1 end })
        assert_eq(snap, snapshot())
    end,

    ["figures about pages on this screen, what lies ahead, and ids that are remembered leave the others out"] = function()
        local own = dofile(TEST_ROOT .. "/tests/fixtures/profile/week4.lua").snap
        local id = own.sittings[#own.sittings].book_id
        local e = elsewhere.new(nil, C)
        local evening = own.today * DAY_S - 5 * 3600
        pages(e, "a", evening, 200)
        pages(e, "b", evening + 5 * 3600, 300)
        e:tidy()
        local snap = elsewhere.blend(own, e.state, { C = C, offset = function() return 0 end,
            find = function(md5) return md5 == "a" and id or nil end })
        assert_eq(snap.totals.elsewhere_s, 30000)
        assert_eq({ tells.here(snap.books[id]) }, { own.books[id].read_s, own.books[id].pages })
        assert_eq({ tells.here(snap.books[-2]) }, { 0, 0 })
        local function rate(of)
            for _, tell in ipairs(tells.of(of, { book_id = id }, C)) do
                if tell.key == "rate" then return tell.values.n end
            end
        end
        assert_eq(rate(own) ~= nil, true)
        assert_eq(rate(snap), rate(own))
        for _, tell in ipairs(tells.of(snap, {}, C)) do assert_eq(tell.id:find(":-", 1, true), nil, tell.id) end
        local live = { book_id = id, page = 50, page_count = 100 }
        local left = { left_s = 36000, chapters_done = 3, chapters_left = 5 }
        assert_eq(story.book(snap, { left = left }, live), story.book(own, { left = left }, live))
    end,

    ["a pause begins a new sitting, another book doesn't"] = function()
        local e = elsewhere.new(nil, C)
        -- Out of order, as a sync brings them.
        pages(e, "b", at(-2, 20) + 1200, 5)
        pages(e, "a", at(-2, 20), 20)
        pages(e, "a", at(-2, 22), 5)
        pages(e, "a", at(-2, 23), 1)
        local found = {}
        for _, sitting in ipairs(blended(e).sittings) do
            if sitting.elsewhere then found[#found + 1] = { sitting.read_s, sitting.pages, sitting.book_id, sitting.books } end
        end
        assert_eq(found, { { 1500, 25, 1, 2 }, { 300, 5, 1, 1 } })
    end,

    ["a deleted book stays deleted, until it is read again"] = function()
        local function key(md5) return "x" .. md5 end
        local e = elsewhere.new(nil, C, key)
        pages(e, "a", at(-2, 20), 30)
        e:tidy()
        e:forget("a", at(-1, 0))
        assert_eq({ e.state.books, e.state.visits, e.state.without }, { { { "", "" } }, {}, { xa = at(-1, 0) } })
        -- All is read again after something was deleted in KOReader's file.
        e = elsewhere.new(elsewhere.empty(e.state.without), C, key)
        pages(e, "a", at(-2, 20), 30)
        pages(e, "a", at(-1, 20), 10)
        assert_eq(blended(e).totals.elsewhere_s, 600)
    end,

    ["a saved state that can't be trusted is made anew"] = function()
        each_case({ { "nothing", nil }, { "text", "x" }, { "another version", { version = 99 } },
            { "a visit without its book", { version = 2, after = 1, count = 1, sum = 1, books = {}, without = {}, visits = { { 1, 2, 3, 4, 5, 6 } } } },
        }, function(row)
            assert_eq(elsewhere.new(row[2], C).state, elsewhere.empty())
        end)
    end,
}
