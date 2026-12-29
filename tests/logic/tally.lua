-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The tally on small histories, with every number worked out by hand. The check
against a slow calculation, on long histories, is in tally_people.lua.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local tally = require("readingprofile_tally")

-- Fixed here: tuning the page must not change what these tests expect.
local C = constants.with({ PROFILE_MIN_SITTING_S = 120, PROFILE_MIN_DAY_S = 300, PROFILE_KEEP_DAYS = 400,
    PROFILE_KEEP_SITTINGS_DAYS = 100, PROFILE_KEEP_PROMISES = 30, BAND_MORNING_H = 4, BAND_MIDDAY_H = 11,
    BAND_EVENING_H = 18, BAND_NIGHT_H = 21 })

local DAY_S, HOUR_S = 86400, 3600
-- Monday, 1 January 2024, midnight UTC, and its number.
local MONDAY, MONDAY_NO = 1704067200, 19723

-- A history is written view by view: each one follows the one before at once.
local function new_history()
    local h = { t = tally.new(nil, C), now = MONDAY + 12 * HOUR_S, id = 0, rows = {}, events = 0 }
    -- Columns given replace the usual ones, `away` = seconds before the page; false = NULL.
    function h.view(columns)
        columns = columns or {}
        h.now = columns.at or h.now + (columns.away or 0)
        h.id = h.id + 1
        local row = { id = h.id, book_id = 1, layout_id = 1, start_ts = h.now, utc_offset_min = 0, page = h.id,
            page_count = 100, progress = (h.id - 1) / 100, awake_s = 60, asleep_s = 0, covered_s = 0,
            sleep_count = 0, entered_by = "forward", left_by = "forward", touched = 1, layout_changed = 0,
            counted = 1, words = 200, cjk_chars = 0 }
        for name, value in pairs(columns) do row[name] = value end
        row.at, row.away = nil, nil
        -- A page is where its progress says, unless a test says something else.
        if not columns.page and row.progress then row.page = math.floor(row.progress * row.page_count + 0.5) + 1 end
        for name, value in pairs(columns) do if value == false then row[name] = nil end end
        row.total_s = columns.total_s or (row.awake_s or 0) + (row.asleep_s or 0)
        h.now = h.now + row.total_s
        h.rows[#h.rows + 1] = row
        h.t:add("page_view", row)
        return row
    end
    -- `at` and `away` are for the first one.
    function h.views(count, columns)
        local others = {}
        for name, value in pairs(columns or {}) do
            if name ~= "at" and name ~= "away" then others[name] = value end
        end
        for i = 1, count do h.view(i == 1 and columns or others) end
    end
    -- Pages `from` to `to` of 100, counted from 0, one after the other.
    function h.read(from, to, at)
        for page = from, to do h.view({ at = page == from and at or nil, progress = page / 100 }) end
    end
    function h.add(name, columns)
        h.events = h.events + 1
        local row = { id = h.events, ts = h.now, utc_offset_min = 0 }
        for column, value in pairs(columns) do row[column] = value end
        h.t:add(name, row)
    end
    -- Made on the page that comes next.
    function h.promise(columns)
        local row = { kind = "chapter_eta", visible = 1, book_id = 1, page_view_id = h.id + 1, target_xp = "/c2",
            shown_key = "ends_at", shown_value = h.now + 200, pages_left = 3 }
        for column, value in pairs(columns or {}) do row[column] = value end
        h.add("prediction", row)
    end
    function h.snap(later, offset) return h.t:snapshot(h.now + (later or 0), offset or 0) end
    return h
end

local function reopen(t)
    local again, discarded = tally.new(assert(jsonl.decode(assert(jsonl.encode(t:state())))), C)
    assert_eq(discarded, false)
    return again
end

local spec = {}

local function stopped(pages)
    local h = new_history()
    for _, page in ipairs(pages) do h.view(page) end
    return h.snap().sittings[1].at_chapter_end
end

spec["nothing recorded yet"] = function()
    local t, discarded = tally.new(nil, C)
    assert_eq(discarded, false)
    local snap = t:snapshot(MONDAY + 12 * HOUR_S, 0)
    assert_eq(snap.today, MONDAY_NO)
    assert_eq({ snap.first_day, snap.day_no, snap.days, snap.months, snap.sittings, snap.books, snap.langs,
        snap.promises }, { nil, 0, {}, {}, {}, {}, {}, {} })
    assert_eq(snap.totals, { read_s = 0, pages = 0, units = 0, reading_days = 0, sittings = 0, books = 0,
        finished = 0, recorded_days = 0 })
    assert_eq(t:upto(), { page_view = 0, book_event = 0, reader_event = 0, prediction = 0, coverage = 0,
        toc_snapshot = 0, layout = 0 })
end

spec["one evening, every figure"] = function()
    local h = new_history()
    h.now = MONDAY + 20 * HOUR_S + 58 * 60
    h.add("book", { id = 1, title = "Made-up", text_language = "en", first_seen_ts = 5, first_seen_progress = 0,
        first_seen_utc_offset_min = 0, file_mtime = 4 })
    h.view({ entered_by = "open", chapter_pages_left = 2, sentences = 10, uncommon_words = 8 })
    -- 300 s at most, starts at 20:59. The language isn't known yet.
    h.view({ awake_s = 400, covered_s = 40, chapter_pages_left = 1, sentences = 20 })
    h.view({ words = 100, cjk_chars = 50, chapter_pages_left = 0 })       -- starts after 21:00
    h.view({ awake_s = 5, sentences = 10, uncommon_words = 8 })           -- flipped: time, but no page
    h.view({ words = 0, awake_s = 10 })                                   -- a picture
    h.view({ awake_s = 30, left_by = "close", chapter_pages_left = 4 })   -- not finished
    local snap = h.snap()
    assert_eq(snap.today, MONDAY_NO)
    assert_eq({ snap.first_day, snap.day_no }, { MONDAY_NO, 1 })
    assert_eq(snap.days, { [MONDAY_NO] = { read_s = 465, pages = 3, units = 550, sittings = 1, reading = true,
        recorded = true, weekday = 1, band_s = { m = 0, d = 0, e = 360, n = 105 }, hour_s = { [20] = 360,
            [21] = 105 },
        books = { [1] = { read_s = 465, pages = 3, units = 550, place = 0.03 } }, again = 0, slept = 0, text_pages = 3,
        end_pages = 1 } })
    assert_eq(snap.months, { ["2024-01"] = { read_s = 465, pages = 3, reading_days = 1 } })
    assert_eq(snap.sittings, { { start_ts = MONDAY + 20 * HOUR_S + 58 * 60, utc_offset_min = 0, day = MONDAY_NO,
        read_s = 465, pages = 3, units = 550, book_id = 1, books = 1, end_ts = MONDAY + 20 * HOUR_S + 58 * 60 + 565,
        gain = 0.03, at_chapter_end = false, open = true } })
    assert_eq(snap.books, { [1] = { title = "Made-up", lang = "en", first_day = MONDAY_NO, last_day = MONDAY_NO,
        first_sitting_day = MONDAY_NO, read_s = 465, pages = 3, units = 550, reading_days = 1, lookups = 0,
        highlights = 0, notes = 0, furthest = 0.02, first_seen_ts = 5, first_seen_day = 0, first_seen_progress = 0,
            file_mtime = 4, text = { pages = 2, units = 400, sentences = 30, words = 200, uncommon = 8 }, first_chapter = { units = 550, day = MONDAY_NO },
        units_per_page = 550 / 3, layout_pages = 3 } })
    assert_eq(snap.langs, { en = { units = 550, pages = 3, reading_days = 1 } })
    assert_eq(snap.totals, { read_s = 465, pages = 3, units = 550, reading_days = 1, sittings = 1, books = 1,
        finished = 0, recorded_days = 0 })
    assert_eq(snap.weekday_s, { 465, 0, 0, 0, 0, 0, 0 })
    assert_eq({ snap.hour_s[0], snap.hour_s[20], snap.hour_s[21], snap.hour_s[23] }, { 0, 360, 105, 0 })
    assert_eq(snap.longest_day, { day = MONDAY_NO, read_s = 465, pages = 3 })
end

spec["days and months: from four to four, by the clock of the page"] = function()
    -- A day begins at four, by the clock of the page.
    do
        local h = new_history()
        h.view({ at = MONDAY + 4 * HOUR_S - 1 })                                  -- still Sunday
        h.view({ at = MONDAY + 4 * HOUR_S })
        h.view({ at = MONDAY + DAY_S + 3 * HOUR_S, utc_offset_min = 59 })         -- 03:59 on Tuesday
        h.view({ at = MONDAY + DAY_S + 3 * HOUR_S + 60, utc_offset_min = 60 })    -- 04:01
        h.view({ at = MONDAY + DAY_S + 5 * HOUR_S, utc_offset_min = -120 })       -- back west: 03:00 again
        local snap = h.snap()
        assert_eq(snap.first_day, MONDAY_NO - 1)
        assert_eq({ snap.days[MONDAY_NO - 1].read_s, snap.days[MONDAY_NO].read_s, snap.days[MONDAY_NO + 1].read_s },
            { 60, 180, 60 })
        assert_eq({ snap.days[MONDAY_NO - 1].weekday, snap.days[MONDAY_NO].weekday }, { 7, 1 })
        assert_eq(snap.days[MONDAY_NO].hour_s, { [4] = 60, [3] = 120 })
        assert_eq(snap.days[MONDAY_NO].band_s, { m = 60, d = 0, e = 0, n = 120 })
    end
    -- A run over four in the morning counts on both days.
    do
        local h = new_history()
        h.view({ at = MONDAY + 4 * HOUR_S - 7 * 60 })
        h.views(5)
        h.view({ progress = 0.01 })
        h.view({ progress = 0.02 })
        local days = h.snap().days
        assert_eq({ days[MONDAY_NO - 1].again, days[MONDAY_NO].again }, { 1, 1 })
    end
    -- Months, over a leap day and a new year.
    do
        local h = new_history()
        h.views(5, { at = MONDAY + 59 * DAY_S + 3 * HOUR_S })          -- 29 February, 3 am: still the 28th
        h.view({ at = MONDAY + 59 * DAY_S + 12 * HOUR_S })             -- 29 February
        h.view({ at = MONDAY + 60 * DAY_S + 12 * HOUR_S })             -- 1 March
        h.view({ at = MONDAY + 365 * DAY_S + 12 * HOUR_S })            -- 31 December
        h.view({ at = MONDAY + 366 * DAY_S + 12 * HOUR_S })            -- 1 January
        local months = h.snap().months
        assert_eq(months["2024-02"], { read_s = 360, pages = 6, reading_days = 1 })
        assert_eq({ months["2024-03"].pages, months["2024-12"].pages, months["2025-01"].pages }, { 1, 1, 1 })
    end
    -- The day a book was first seen is a calendar day.
    do
        local h = new_history()
        h.view()
        h.t:add("book", { id = 1, first_seen_ts = MONDAY - 1, first_seen_utc_offset_min = 60 })
        assert_eq(h.snap().books[1].first_seen_day, MONDAY_NO)
    end
end

spec["sittings: when they end, where they stopped, the same as classify"] = function()
    -- Sittings end after ten minutes away, a long sleep or a clock left on screen.
    do
        local h = new_history()
        h.views(2)
        h.view({ away = 600 })                                          -- the same one
        h.view({ away = 601 })
        h.view({ away = 601 })                                          -- two of one minute each: too short to count
        h.view({ away = 601, awake_s = 119.999 })
        h.view({ away = 601, awake_s = 120 })
        h.view({ away = 601, awake_s = 120, asleep_s = 601, sleep_count = 1, longest_sleep_s = 601 })
        h.view({ awake_s = 120 + 601, covered_s = 601 })
        h.view({ awake_s = 130 })
        local snap = h.snap(601)
        local lengths = {}
        for i, sitting in ipairs(snap.sittings) do lengths[i] = sitting.read_s end
        assert_eq(lengths, { 180, 120, 120, 120, 130 })
        assert_eq({ snap.totals.sittings, snap.days[MONDAY_NO].sittings }, { 5, 5 })
        assert_eq(snap.sittings[5].open, nil)
    end
    -- A sitting is open until it is over.
    do
        local h = new_history()
        h.views(3)
        assert_eq(h.snap(600).sittings[1].open, true)
        assert_eq(h.snap(601).sittings[1].open, nil)
        h.view({ asleep_s = 700, sleep_count = 1, longest_sleep_s = 700 })
        assert_eq(h.snap(0).sittings[1].open, nil)
    end
    -- When a sitting ended.
    do
        local h = new_history()
        local start = h.now
        h.views(2)
        h.view({ awake_s = 500 })
        assert_eq(h.snap().sittings[1].end_ts, start + 120 + 300)
        h.view({ awake_s = 200, asleep_s = 5000, sleep_count = 1, longest_sleep_s = 5000, awake_before_sleep_s = 50 })
        assert_eq(h.snap().sittings[1].end_ts, start + 620 + 50)
        h.view({ awake_s = 200, away = -50 })
        assert_eq(h.snap().sittings[1].end_ts, start + 670)
    end
    -- Where a sitting stopped.
    do
        local mid, last, unknown = { chapter_pages_left = 3 }, { chapter_pages_left = 0 }, {}
        local function with(page, more)
            local copy = {}
            for name, value in pairs(page) do copy[name] = value end
            for name, value in pairs(more) do copy[name] = value end
            return copy
        end
        local closed = { left_by = "close" }
        assert_eq(stopped({ mid, mid, with(last, closed) }), true, "closed on the last page")
        assert_eq(stopped({ mid, mid, last }), true)
        assert_eq(stopped({ mid, mid, with(mid, closed) }), false)
        assert_eq(stopped({ mid, mid, with(last, { left_by = "close", awake_s = 13 }) }), false, "too short: 200 words")
        -- Turned over to the next chapter, and no further. It was read for less than 13.3 s.
        local seen = { chapter_pages_left = 9, left_by = "close", awake_s = 13 }
        assert_eq(stopped({ mid, last, seen }), true)
        assert_eq(stopped({ mid, last, with(seen, { awake_s = 14 }) }), false)
        assert_eq(stopped({ mid, mid, seen }), false)
        assert_eq(stopped({ mid, last, with(seen, { entered_by = "jump" }) }), false)
        assert_eq(stopped({ mid, mid, with(last, { awake_s = 5 }), seen }), false, "the last page wasn't read")
        -- Into the last chapter.
        assert_eq(stopped({ mid, last, with(closed, { awake_s = 13 }) }), true)
        assert_eq(stopped({ mid, last, unknown }), false)
        -- Asleep for the night: only the time before counts.
        local night = { awake_s = 90, asleep_s = 30000, sleep_count = 1, longest_sleep_s = 30000 }
        assert_eq(stopped({ mid, last, with(night, { chapter_pages_left = 9, awake_before_sleep_s = 13 }) }), true)
        assert_eq(stopped({ mid, last, with(night, { chapter_pages_left = 9, awake_before_sleep_s = 14 }) }), false)
        assert_eq(stopped({ mid, mid, with(night, { chapter_pages_left = 0, awake_before_sleep_s = 14 }) }), true)
        assert_eq(stopped({ mid, mid, with(night, { chapter_pages_left = 0, awake_before_sleep_s = 13 }) }), false)
        -- Put down on the next chapter's first page, until the device slept by itself.
        local timeout = with(night, { chapter_pages_left = 9, awake_s = 500, awake_before_sleep_s = 490 })
        assert_eq(stopped({ mid, last, with(timeout, { idle_before_sleep_s = 480 }) }), true)
        assert_eq(stopped({ mid, last, with(timeout, { idle_before_sleep_s = 470 }) }), false)
        -- Nobody knows.
        assert_eq(stopped({ unknown, unknown, unknown }), nil)
        assert_eq(stopped({ mid, unknown, unknown }), nil)
        assert_eq(stopped({ unknown, mid, unknown }), false)
        assert_eq(stopped({ unknown, unknown, mid }), false)
    end
    -- The same sittings as classify.
    do
        local every = constants.with({ PROFILE_MIN_SITTING_S = 0 })
        local h = new_history()
        h.t = tally.new(nil, every)
        for i = 1, 300 do
            h.view({ away = i % 11 == 0 and 700 or i % 7 == 0 and -30 or 0, awake_s = i % 13 == 0 and 900 or 40,
                covered_s = i % 26 == 0 and 800 or 0, sleep_count = i % 17 == 0 and 1 or 0,
                asleep_s = i % 17 == 0 and 650 or 0, longest_sleep_s = i % 17 == 0 and 650 or false })
        end
        local want, got = classify.sittings(h.rows, nil, C), h.snap().sittings
        assert(#want > 40)
        assert_eq(#got, #want)
        for i, sitting in ipairs(want) do assert_eq(got[i].start_ts, sitting.start_ts, "sitting " .. i) end
    end
end

-- at_chapter_end of the sitting that these pages make.
spec["what is read again and for the first time"] = function()
    -- Pages read again count in runs.
    do
        local h = new_history()
        local function again() return h.snap().days[MONDAY_NO].again end
        h.views(11)                                             -- pages 1 to 11
        h.view({ progress = 0.05 })                             -- one page alone
        h.view({ progress = 0.11 })
        h.view({ progress = 0.11 })                             -- where the reading ended
        h.view({ progress = 0.11 })
        assert_eq(again(), 0)
        h.view({ progress = 0.02, entered_by = "jump" })
        assert_eq(again(), 0)
        h.view({ progress = 0.03 })
        assert_eq(again(), 2)
        h.view({ progress = 0.04 })
        h.view({ progress = 0.05, awake_s = 5 })                -- flipped: the run is over
        h.view({ progress = 0.06, awake_s = 301 })              -- a pause isn't one either
        h.view({ progress = 0.07 })
        h.view({ progress = 0.01, book_id = 2 })
        assert_eq(again(), 3)
        -- The last page that was read isn't read again, the one before it is.
        h.view({ progress = 0.11 })
        h.view({ progress = 0.11 })
        assert_eq(again(), 3)
        h.view({ progress = 0.09 })
        h.view({ progress = 0.10 })
        assert_eq(again(), 5)
    end
    -- What a sitting read for the first time.
    do
        local h = new_history()
        h.views(10, { progress = nil })                                -- pages 1 to 10 of 100
        h.view({ progress = 0.02, entered_by = "jump" })
        h.view({ progress = 0.03 })                                    -- known already
        h.view({ progress = 0.50, awake_s = 5 })                       -- not read
        h.view({ progress = 0.11 })                                    -- page 11 was skipped: joined, and it counts
        h.view({ progress = 0.14 })                                    -- two were skipped: on its own
        h.view({ progress = 0.90, book_id = 2 })
        assert_near(h.snap().sittings[1].gain, 0.13, 1e-9)
        h.views(3, { away = 700, progress = 0.13 })                    -- page 13, which was skipped, counts too
        assert_near(h.snap().sittings[2].gain, 0.02, 1e-9)
    end
    -- 150 stretches of a book.
    do
        local h = new_history()
        -- A long one, 149 single pages, and then more of them: each new one goes at once.
        h.view({ page_count = 1000, progress = 0.001 })
        h.view({ page_count = 1000, progress = 0.002 })
        for i = 1, 160 do h.view({ page_count = 1000, progress = i * 0.005 }) end
        assert_eq(#h.t:state().books["1"].ranges, 150)
        assert_near(h.snap().sittings[1].gain, 0.162, 1e-9)
        assert_eq(reopen(h.t):snapshot(h.now, 0), h.snap())
    end
end

spec["a page the screen slept on"] = function()
    local h = new_history()
    local function sleeps(columns)
        local row = { asleep_s = 20, sleep_count = 1, longest_sleep_s = 30, idle_before_sleep_s = 60 }
        for name, value in pairs(columns or {}) do row[name] = value end
        h.view(row)
    end
    sleeps()
    sleeps({ longest_sleep_s = 31 })
    sleeps({ idle_before_sleep_s = 59 })
    sleeps({ left_by = "back" })
    sleeps({ longest_sleep_s = false })
    sleeps({ sleep_count = 0 })
    assert_eq(h.snap().days[MONDAY_NO].slept, 1)
end

spec["units per page follow the latest layout"] = function()
    local h = new_history()
    h.views(2, { words = 200 })
    h.view({ words = 100, layout_id = 2 })
    assert_eq({ h.snap().books[1].units_per_page, h.snap().books[1].layout_pages }, { 100, 1 })
    h.view({ words = 260, layout_id = 1 })
    assert_eq({ h.snap().books[1].units_per_page, h.snap().books[1].layout_pages }, { 220, 3 })
    h.view({ words = 200, layout_id = 3, left_by = "close" })
    assert_eq({ h.snap().books[1].units_per_page, h.snap().books[1].layout_pages }, { nil, 0 })
    -- Whoever goes back finds them, until there are too many: then the least read are gone.
    h.view({ words = 220, layout_id = 1 })
    assert_eq(h.snap().books[1].layout_pages, 4)
    h.view({ words = 100, layout_id = 2 })
    assert_eq(h.snap().books[1].layout_pages, 2)
    for id = 4, 12 do h.view({ words = 100, layout_id = id }) end
    local kept = 0
    for _ in pairs(h.t:state().books["1"].layouts) do kept = kept + 1 end
    assert_eq(kept <= 8, true)
    h.view({ words = 220, layout_id = 1 })
    assert_eq(h.snap().books[1].layout_pages, 5)
    -- Scrolled: { what, share of a page in each view, words in it, pages by then }
    each_case({
        { "half pages", { 0.5, 0.5, 0.5, 0.5 }, 100, 2 },
        { "a page and a half", { 1.5, 1.5 }, 300, 3 },
        { "a last page that isn't complete", { 0.5, 0.5, 0.5 }, 100, 1 },
    }, function(row)
        local scrolled, sum = new_history(), 0
        for _, share in ipairs(row[2]) do
            scrolled.view({ words = row[3], page_share = share })
            sum = sum + share
        end
        local book = scrolled.snap().books[1]
        assert_near(book.units_per_page, 200, 1e-6)
        assert_near(book.layout_pages, sum, 1e-6)
        assert_eq(scrolled.snap().totals.pages, row[4])
    end)
end

spec["facts about a book: before or after its pages, and again"] = function()
    -- Facts about a book, before or after its pages.
    do
        local function facts(h)
            h.add("book_event", { book_id = 1, kind = "highlights", value = 2 })
            h.add("book_event", { book_id = 1, kind = "highlights", value = 5 })
            h.add("book_event", { book_id = 1, kind = "notes", value = 1 })
            h.add("book_event", { book_id = 1, kind = "status", value = "reading" })
            for _, kind in ipairs({ "dictionary", "wikipedia", "translate", "menu_top", "highlight" }) do
                h.add("reader_event", { book_id = 1, kind = kind })
            end
            h.add("reader_event", { kind = "dictionary" })
            h.add("book", { id = 1, title = "One", text_language = "hi" })
        end
        local before, after = new_history(), new_history()
        facts(before)
        before.views(5)
        after.views(5)
        facts(after)
        local book = before.snap().books[1]
        assert_eq({ book.highlights, book.notes, book.lookups, book.title, book.finished_day }, { 5, 1, 3, "One", nil })
        assert_eq(after.snap(), before.snap())
        assert_eq(before.snap().langs, { hi = { units = 1000, pages = 5, reading_days = 1 } })
    end
    -- A book's row comes again.
    do
        local h = new_history()
        h.view()
        h.t:add("book", { id = 1, title = "One", first_seen_ts = 7, first_seen_progress = 0.3, file_mtime = 1 })
        h.t:add("book", { id = 1, first_seen_ts = 9, first_seen_progress = 0.9, file_mtime = 2, rating = 4 })
        local book = h.snap().books[1]
        assert_eq({ book.title, book.first_seen_ts, book.first_seen_progress, book.file_mtime }, { "One", 7, 0.3, 2 })
        h.t:add("book", { id = 1, title = false })
        assert_eq(h.snap().books[1].title, nil)
    end
    -- The first chapter: words and day at its end. Pages of 200 words, `left` as the reader met them.
    for name, case in pairs({
        ["on the second day"] = { { 4, 3, 2 }, { 1, 0, 6, 5 }, wants = { units = 1000, day = MONDAY_NO + 1 } },
        ["a title page is none"] = { { 1, 0, 3, 2, 1, 0 }, wants = { units = 1200, day = MONDAY_NO } },
        ["still in it"] = { { 9, 8, 7, 6 } },
        ["its end was skipped, the next one's wasn't"] = { { 4, 3, 2, skip = 3 }, { 2, 1, 0 } },
        ["no chapters"] = { { false, false, false, false } },
    }) do
        local h, page = new_history(), 0
        for day, lefts in ipairs(case) do
            for i, left in ipairs(lefts) do
                h.view({ at = i == 1 and MONDAY + (day - 1) * DAY_S + 12 * HOUR_S or nil, progress = page / 100,
                    chapter_pages_left = left })
                page = page + 1
            end
            page = page + (lefts.skip or 0)
        end
        assert_eq(h.snap().books[1].first_chapter, case.wants, name)
        assert_eq(reopen(h.t):snapshot(h.now, 0).books[1].first_chapter, case.wants, name)
    end
end

spec["a book that is finished, half read, or was before"] = function()
    -- Finished by reaching the end, not by leafing to it.
    do
        for _, events_first in ipairs({ true, false }) do
            local h = new_history()
            local function events()
                for _, day in ipairs({ 1, 3, 5 }) do
                    h.add("book_event", { book_id = 1, kind = "end_reached", ts = MONDAY + day * DAY_S + 13 * HOUR_S })
                end
            end
            if events_first then events() end
            h.read(0, 30, MONDAY + 1 * DAY_S + 12 * HOUR_S)
            h.read(31, 89, MONDAY + 2 * DAY_S + 12 * HOUR_S)
            if not events_first then
                events()
                assert_eq(h.snap().books[1].finished_day, nil)
            end
            h.view({ at = MONDAY + 4 * DAY_S + 12 * HOUR_S, progress = 0.9 })
            assert_eq(h.snap().books[1].finished_day, MONDAY_NO + 5)
        end
        -- Leafed and read on the same day.
        local h = new_history()
        h.t:add("book", { id = 1, first_seen_ts = MONDAY, first_seen_progress = 0.9 })
        h.add("book_event", { book_id = 1, kind = "end_reached", ts = MONDAY + 11 * HOUR_S })
        h.view({ progress = 0.95 })
        assert_eq(h.snap().books[1].finished_day, nil)
        h.add("book_event", { book_id = 1, kind = "end_reached" })
        assert_eq(h.snap().books[1].finished_day, MONDAY_NO)
    end
    -- A short book is finished by reading it.
    do
        for skipped, count in pairs({ [0] = 1, [6] = 0 }) do
            local h = new_history()
            h.t:add("book", { id = 1, first_seen_ts = h.now, first_seen_progress = 0 })
            for page = 1 + skipped, 12 do
                h.view({ page = page, page_count = 12, progress = (page - 1) / 12,
                    left_by = page == 12 and "close" or nil })
            end
            h.add("book_event", { book_id = 1, kind = "end_reached" })
            assert_eq(h.snap().totals.finished, count)
        end
    end
    -- Two pages at the end aren't the way there.
    do
        local h = new_history()
        h.t:add("book", { id = 1, first_seen_ts = h.now, first_seen_progress = 0 })
        h.read(0, 19)
        h.view({ entered_by = "jump", progress = 0.96 })
        h.read(97, 98)
        h.add("book_event", { book_id = 1, kind = "end_reached" })
        local book = h.snap().books[1]
        assert_eq({ book.furthest, book.half_day, book.tenth_day, book.finished_day }, { 0.98, nil, nil, nil })
        -- The rest, on later days: the middle, nine tenths and the end are now real.
        h.read(20, 60, MONDAY + 1 * DAY_S + 12 * HOUR_S)
        h.read(61, 98, MONDAY + 2 * DAY_S + 12 * HOUR_S)
        h.add("book_event", { book_id = 1, kind = "end_reached" })
        book = h.snap().books[1]
        assert_eq({ book.half_day, book.tenth_day, book.finished_day }, { MONDAY_NO + 1, MONDAY_NO + 2, MONDAY_NO + 2 })
        -- Half of the way is enough, counted from where the plugin first saw the book.
        for last, day in pairs({ [59] = false, [60] = MONDAY_NO }) do
            h = new_history()
            h.t:add("book", { id = 1, first_seen_ts = h.now, first_seen_progress = 0.3 })
            h.read(30 + (last == 59 and 1 or 0), 59)                       -- 29 or 30 of the 60 pages up to nine tenths
            h.view({ entered_by = "forward", progress = 0.9 })
            assert_eq(h.snap().books[1].tenth_day or false, day, last)
        end
        -- The reader's own mark counts as it is.
        h = new_history()
        h.t:add("book", { id = 1, first_seen_ts = h.now - 3600, first_seen_progress = 0 })
        h.read(0, 9)
        h.add("book_event", { book_id = 1, kind = "status", value = "complete" })
        assert_eq(h.snap().books[1].finished_day, MONDAY_NO)
    end
    -- A book marked as finished.
    do
        local h = new_history()
        h.view()
        local function event(kind, value, day)
            h.add("book_event", { book_id = 1, kind = kind, value = value, ts = MONDAY + day * DAY_S + 12 * HOUR_S })
        end
        local function finished() return h.snap().books[1].finished_day end
        event("status", "reading", 0)
        assert_eq(finished(), nil)
        event("status", "complete", 2)
        event("status", "complete", 4)
        assert_eq({ finished(), h.snap().totals.finished }, { MONDAY_NO + 2, 1 })
        event("status", "reading", 5)
        assert_eq({ finished(), h.snap().totals.finished }, { nil, 0 })
        event("status", "complete", 6)
        assert_eq(finished(), MONDAY_NO + 6)
        event("status", "abandoned", 7)
        assert_eq(finished(), nil)
        -- A book without a page isn't there at all.
        h.add("book_event", { book_id = 2, kind = "status", value = "complete" })
        assert_eq({ h.snap().totals.books, h.snap().books[2] }, { 1, nil })
    end
    -- Notes and an index behind the story: finished with the story. Pages are counted from 0, of 100.
    each_case({
        { "the last page of the story", "Notes", 80, { { 0, 79 } }, MONDAY_NO },
        { "the page before it", "Notes", 80, { { 0, 78 } } },
        { "a look into the notes from the middle", "Notes", 80, { { 0, 59 }, { 84, 86 } } },
        { "leafed to the end of the story", "Notes", 80, { { 0, 9 }, { 78, 79 } } },
        { "a last chapter", "Notes from the Harbour", 80, { { 0, 79 } } },
        { "a book of notes", "Notes", 40, { { 0, 39 } } },
        { "a list written after the first pages", "Notes", 80, { { 0, 79 } }, MONDAY_NO, late = 300 },
        { "other letters since the list was written", "Notes", 80, { { 0, 9 }, { 10, 79 } }, MONDAY_NO, double = true },
    }, function(row)
        local h = new_history()
        h.t:add("book", { id = 1, first_seen_ts = h.now, first_seen_progress = 0 })
        h.add("toc_snapshot", { book_id = 1, ts = h.now + (row.late or 1), items_json = {
            { depth = 1, title = "One", page = 1 }, { depth = 2, title = "Index", page = 9 },
            { depth = 1, title = row[2], page = row[3] + 1 }, { depth = 2, title = "To One", page = row[3] + 1 },
            { depth = 1, title = "INDEX.", page = 96 } } })
        for i, pages in ipairs(row[4]) do
            local count = row.double and i > 1 and 200 or 100
            for page = pages[1] * count / 100, (pages[2] + 1) * count / 100 - 1 do
                h.view({ progress = page / count, page_count = count,
                    entered_by = i > 1 and page == pages[1] * count / 100 and "jump" or nil })
            end
            h.t = reopen(h.t)
        end
        assert_eq(h.snap().books[1].finished_day, row[5])
    end)
    -- A book that was finished before it was first opened here.
    do
        local h = new_history()
        h.t:add("book", { id = 1, title = "Old", first_seen_ts = h.now, first_seen_progress = 0.99 })
        h.add("book_event", { book_id = 1, kind = "status", value = "complete" })
        -- A look at the end, leafed through.
        h.read(97, 99)
        h.add("book_event", { book_id = 1, kind = "end_reached" })
        assert_eq({ h.snap().totals.finished, h.snap().books[1].finished_day }, { 0, nil })
        -- Read again from the start: KOReader's status stays as it was, so no row says so.
        h.read(0, 98, MONDAY + 3 * DAY_S + 12 * HOUR_S)
        assert_eq(reopen(h.t):snapshot(h.now, 0).totals.finished, 0)
        h.add("book_event", { book_id = 1, kind = "end_reached" })
        assert_eq({ h.snap().totals.finished, h.snap().books[1].finished_day }, { 1, MONDAY_NO + 3 })
        -- A minute later it is the reader's own mark.
        for wait, count in pairs({ [60] = 0, [61] = 1 }) do
            h = new_history()
            h.t:add("book", { id = 1, first_seen_ts = h.now, first_seen_progress = 0.5 })
            h.view()
            h.add("book_event", { book_id = 1, kind = "status", value = "complete", ts = h.now - 60 + wait })
            assert_eq(h.snap().totals.finished, count)
            h.add("book_event", { book_id = 1, kind = "status", value = "reading", ts = h.now + 100 })
            h.add("book_event", { book_id = 1, kind = "status", value = "complete", ts = h.now + 200 })
            assert_eq(h.snap().totals.finished, 1)
        end
    end
    -- Half of a book, and nine tenths.
    do
        local function days(first_seen)
            local h = new_history()
            h.t:add("book", { id = 1, first_seen_ts = MONDAY, first_seen_progress = first_seen })
            local from = 0
            for i, to in ipairs({ 49, 50, 70, 90, 99 }) do
                h.read(from, to, MONDAY + i * DAY_S + 12 * HOUR_S)
                from = to + 1
            end
            local book = h.snap().books[1]
            return { book.half_day, book.tenth_day }
        end
        assert_eq(days(0), { MONDAY_NO + 2, MONDAY_NO + 4 })
        assert_eq(days(0.5), { nil, MONDAY_NO + 4 })
        assert_eq(days(0.9), {})
        assert_eq(days(nil), {})
    end
end

spec["days without the plugin aren't quiet days"] = function()
    -- A week without the plugin.
    do
        local h = new_history()
        h.view()                                                                      -- Monday
        h.add("coverage", { kind = "app_stop" })
        h.add("coverage", { kind = "plugin_off", ts = MONDAY + 1 * DAY_S + 4 * HOUR_S })      -- as Tuesday begins
        h.add("coverage", { kind = "plugin_off", ts = MONDAY + 2 * DAY_S })
        h.add("coverage", { kind = "plugin_on", ts = MONDAY + 7 * DAY_S + 5 * HOUR_S })       -- Monday, 5 am
        h.view({ at = MONDAY + 8 * DAY_S + 12 * HOUR_S })
        local days = h.snap().days
        local recorded = {}
        for day = MONDAY_NO, MONDAY_NO + 8 do recorded[#recorded + 1] = days[day].recorded end
        assert_eq(recorded, { true, false, false, false, false, false, false, true, true })
        assert_eq(days[MONDAY_NO + 9], nil)
        assert_eq(h.snap().totals.recorded_days, 2)                                   -- today isn't over
        -- Off since Thursday noon, and still.
        h.add("coverage", { kind = "plugin_off", ts = MONDAY + 10 * DAY_S + 12 * HOUR_S })
        local later = h.t:snapshot(MONDAY + 12 * DAY_S + 12 * HOUR_S, 0)
        days = later.days
        assert_eq(later.totals.recorded_days, 12 - 7)
        assert_eq({ days[MONDAY_NO + 10].recorded, days[MONDAY_NO + 11].recorded, days[MONDAY_NO + 12].recorded },
            { true, false, false })
    end
    -- Recording is on again when a page is seen, whatever the rows say.
    do
        local function off(h, day) h.add("coverage", { kind = "plugin_off", ts = MONDAY + day * DAY_S + 21 * HOUR_S }) end
        local function on(h, day) h.add("coverage", { kind = "plugin_on", ts = MONDAY + day * DAY_S + 9 * HOUR_S }) end
        local function read(h, from, to)
            for day = from, to do h.views(3, { at = MONDAY + day * DAY_S + 12 * HOUR_S }) end
        end
        -- Off on day 2 and on day 11. The row that ends the first gap is missing; it ended on day 6.
        local as_it_came, again = new_history(), new_history()
        read(as_it_came, 0, 2)
        off(as_it_came, 2)
        assert_eq(as_it_came.t:snapshot(MONDAY + 6 * DAY_S, 0).totals.recorded_days, 3)
        read(as_it_came, 6, 11)
        off(as_it_came, 11)
        on(as_it_came, 14)
        read(as_it_came, 14, 15)
        -- From the file: these rows first.
        off(again, 2)
        off(again, 11)
        on(again, 14)
        read(again, 0, 2)
        read(again, 6, 11)
        read(again, 14, 15)
        for _, h in ipairs({ as_it_came, again }) do
            local snap = reopen(h.t):snapshot(h.now, 0)
            local missing = {}
            for day = 0, 15 do if not snap.days[MONDAY_NO + day].recorded then missing[#missing + 1] = day end end
            assert_eq(missing, { 3, 4, 5, 12, 13 })
            assert_eq(snap.totals.recorded_days, 10)
        end
    end
    -- Reading days from before the plugin existed.
    do
        local h = new_history()
        for i = 0, 2 do h.views(5, { at = i * DAY_S + 12 * HOUR_S }) end
        assert_eq(h.snap().totals.reading_days, 3)                         -- nothing better yet
        for i = 0, 420 do
            h.views(5, { at = (20460 + i) * DAY_S + 12 * HOUR_S })
            if i == 0 or i == 420 then                                     -- in the end they are folded
                local totals = reopen(h.t):snapshot(h.now, 0).totals
                assert_eq({ totals.reading_days, totals.recorded_days, totals.pages }, { i + 1, i, 15 + 5 * (i + 1) })
            end
        end
    end
    -- A first page from before the plugin existed.
    do
        local DAY_2026 = 20454
        local h = new_history()
        h.view({ at = 12 * HOUR_S })                                       -- 1970
        assert_eq({ h.snap().first_day, h.snap().day_no }, { 0, 1 })       -- there is nothing better yet
        h.view({ at = DAY_2026 * DAY_S - 1, awake_s = 1 })
        h.view({ at = DAY_2026 * DAY_S, book_id = 2 })                     -- midnight, so still the day before
        h.view({ at = (DAY_2026 + 3) * DAY_S + 12 * HOUR_S })
        for _, t in ipairs({ h.t, reopen(h.t) }) do
            local snap = t:snapshot(h.now, 0)
            assert_eq({ snap.first_day, snap.day_no, snap.totals.recorded_days }, { DAY_2026 - 1, 5, 4 })
            assert_eq({ snap.books[1].first_day, snap.books[2].first_day }, { DAY_2026 + 3, DAY_2026 - 1 })
            assert_eq({ snap.days[0], snap.days[DAY_2026 - 2], snap.totals.read_s }, { nil, nil, 181 })
        end
    end
end

spec["days fold after 400, sittings go after 100"] = function()
    local h = new_history()
    for i = 0, 450 do h.views(i == 3 and 7 or 5, { at = MONDAY + i * DAY_S + 12 * HOUR_S }) end
    for _, t in ipairs({ h.t, reopen(h.t) }) do
        local snap = t:snapshot(h.now, 0)
        local count, pages, reading_days = 0, 0, 0
        for _ in pairs(snap.days) do count = count + 1 end
        assert_eq({ count, snap.days[MONDAY_NO + 50] ~= nil, snap.days[MONDAY_NO + 49] }, { 401, true, nil })
        for _, month in pairs(snap.months) do
            pages, reading_days = pages + month.pages, reading_days + month.reading_days
        end
        assert_eq({ pages, reading_days }, { 451 * 5 + 2, 451 })
        assert_eq({ snap.totals.pages, snap.totals.reading_days, snap.totals.sittings }, { 2257, 451, 451 })
        assert_eq({ #snap.sittings, snap.sittings[1].day }, { 101, MONDAY_NO + 350 })
        assert_eq(snap.longest_day, { day = MONDAY_NO + 3, read_s = 420, pages = 7 })
        assert_eq({ snap.books[1].reading_days, snap.langs.none.reading_days }, { 451, 451 })
        assert_eq({ snap.first_day, snap.day_no, snap.totals.recorded_days }, { MONDAY_NO, 451, 450 })
    end
    local kept = 0
    for _ in pairs(h.t:state().days) do kept = kept + 1 end
    assert_eq(kept, 401)
end

spec["clocks set back, wrong, or carried west"] = function()
    -- A clock set back within a sitting.
    do
        local h = new_history()
        h.views(2)
        h.views(2, { away = -3 * HOUR_S })
        assert_eq(#h.snap().sittings, 1)
        assert_eq(h.snap().sittings[1].read_s, 240)
        assert_eq(h.snap().sittings[1].end_ts, h.snap().sittings[1].start_ts)
    end
    -- A promise ends when the clock is set back.
    do
        for back, count in pairs({ [-60] = 1, [-61] = 0, [-3600] = 0 }) do
            for at = 1, 3 do                                               -- also just before the arrival
                local h = new_history()
                h.promise()
                h.view()
                for i = 1, 3 do h.view({ away = i == at and back or 0 }) end
                assert_eq(#h.snap().promises, count, back .. " at " .. at)
            end
        end
    end
    -- A clock that was wrong costs no history.
    do
        local START, START_NO = MONDAY + 735 * DAY_S, MONDAY_NO + 735       -- 5 January 2026
        local h = new_history()
        for i = 0, 20 do h.views(5, { at = START + i * DAY_S + 12 * HOUR_S }) end
        h.view({ at = START + 3000 * DAY_S })
        h.view({ at = 3600 })
        h.views(5, { at = START + 21 * DAY_S + 12 * HOUR_S })
        local snap = h.snap()
        assert_eq({ snap.first_day, snap.day_no, snap.totals.pages }, { START_NO, 22, 112 })
        for day = START_NO, START_NO + 21 do assert_eq(snap.days[day].read_s, 300) end
        assert_eq({ snap.days[START_NO + 2999], snap.days[-1], #snap.sittings }, { nil, nil, 22 })
        -- Wrong on the very first page.
        h = new_history()
        h.view({ at = START + 3000 * DAY_S })
        h.view({ at = START + 12 * HOUR_S })
        assert_eq({ h.snap().first_day, h.snap().day_no, h.snap().days[START_NO].recorded }, { START_NO, 1, true })
    end
    -- A first page dated a month ahead.
    do
        local START, START_NO = MONDAY + 735 * DAY_S, MONDAY_NO + 735       -- 5 January 2026
        local h = new_history()
        h.view({ at = START + 30 * DAY_S + 12 * HOUR_S })
        for i = 0, 30 do h.views(5, { at = START + i * DAY_S + 13 * HOUR_S }) end
        local snap = h.snap()
        assert_eq({ snap.first_day, snap.day_no, snap.totals.recorded_days }, { START_NO, 31, 30 })
        assert_eq(snap.books[1].first_day, START_NO)
    end
    -- Today is never before the last page.
    do
        local h = new_history()
        for i = 0, 9 do h.views(5, { at = MONDAY + i * DAY_S + 12 * HOUR_S }) end
        local snap = h.t:snapshot(MONDAY - 300 * DAY_S, 0)                 -- the clock is behind
        assert_eq({ snap.today, snap.day_no, #snap.sittings, snap.totals.recorded_days }, { MONDAY_NO + 9, 10, 10, 9 })
    end
    -- After a flight west this morning is still there.
    do
        -- Six in the morning at home, two and a half hours later on the other side of the world.
        local h = new_history()
        h.views(5, { at = MONDAY + 30 * 60, utc_offset_min = 330 })
        local snap = h.t:snapshot(MONDAY + 3 * HOUR_S, -480)
        assert_eq({ snap.today, #snap.sittings, snap.days[MONDAY_NO].read_s }, { MONDAY_NO, 1, 300 })
    end
end

-- Promises ------------------------------------------------------------------------------------

spec["promises: kept, dropped, told late"] = function()
    -- A promise that is kept.
    do
        for key, in_minutes in pairs({ ends_at = false, long_ends_at = false, left = true, long_left = true,
            short = true }) do
            local h = new_history()
            h.view()
            h.promise({ shown_value = 0, visible = 0 })                -- nobody saw this one
            h.promise({ shown_key = key, shown_value = in_minutes and 5 or h.now + 200 })
            h.views(2)
            h.promise({ shown_value = 0, pages_left = 1 })             -- only the first one of a chapter counts
            h.view()
            assert_eq(h.snap().promises, {})
            h.view()                                                   -- the next chapter begins 180 s later
            assert_eq(h.snap().promises, { { day = MONDAY_NO, err_s = in_minutes and -120 or -20 } })
        end
    end
    -- A promise for the page in view.
    do
        local h = new_history()
        h.promise({ pages_left = 1, shown_value = h.now })
        h.views(2)
        assert_eq(h.snap().promises, { { day = MONDAY_NO, err_s = 60 } })
    end
    -- A promise told just after its page was left.
    do
        local h = new_history()
        h.view()
        h.promise({ page_view_id = h.id, pages_left = 2, shown_value = h.now })
        h.views(2)
        assert_eq(h.snap().promises, { { day = MONDAY_NO, err_s = 60 } })
        -- Too late to be followed.
        h = new_history()
        h.views(2)
        h.promise({ page_view_id = h.id - 1, pages_left = 2 })
        h.views(3)
        assert_eq(h.snap().promises, {})
    end
    -- No promise at all.
    do
        for name, change in pairs({ kind = "koreader_chapter", shown_key = "last_page", visible = 0, target_xp = 0,
            pages_left = 0,
                shown_value = "x", book_id = 2 }) do
            local h = new_history()
            h.promise({ [name] = change })
            h.views(5)
            assert_eq(h.snap().promises, {}, name)
        end
    end
    -- Promises that are dropped.
    do
        local pages = {
            jump = { entered_by = "jump" }, back = { entered_by = "back" }, laid_out = { layout_changed = 1 },
            flipped = { awake_s = 13 }, sitting = { away = 601 }, other_book = { book_id = 2 },
            closed = { left_by = "close" }, opened = { entered_by = "open" },
        }
        for name, page in pairs(pages) do
            local h = new_history()
            h.promise()
            h.view()
            h.view(page)
            h.views(4)
            assert_eq(h.snap().promises, {}, name)
        end
        for name, page in pairs({ laid_out = pages.laid_out, flipped = pages.flipped, closed = pages.closed }) do
            local h = new_history()
            h.promise()
            h.view(page)
            h.views(4)
            assert_eq(h.snap().promises, {}, name .. ", on its own page")
        end
    end
    -- A new sitting may promise the same chapter again.
    do
        local h = new_history()
        h.promise()
        h.view()
        h.view({ away = 700 })
        h.promise({ pages_left = 1 })
        h.views(2)
        assert_eq(#h.snap().promises, 1)
    end
    -- What the arrival page may be.
    do
        local h = new_history()
        h.promise()
        h.views(3)
        h.view({ awake_s = 2, layout_changed = 1, left_by = "close" })
        assert_eq(#h.snap().promises, 1)
        h = new_history()
        h.promise()
        h.views(3)
        h.view({ away = 601 })
        assert_eq(h.snap().promises, {})
    end
    -- The last thirty promises.
    do
        local h = new_history()
        for i = 1, 35 do
            h.promise({ target_xp = "/c" .. i, pages_left = 1, shown_value = h.now + 60 - i })
            h.view()
        end
        h.view()
        local promises = h.snap().promises
        assert_eq({ #promises, promises[1].err_s, promises[30].err_s }, { 30, 6, 35 })
    end
end

-- State ------------------------------------------------------------------------------------------

spec["bad rows and states"] = function()
    -- Bad rows change nothing.
    do
        local h = new_history()
        h.views(5)
        local snap = h.snap()
        local nan, inf = 0 / 0, math.huge
        for _, name in ipairs({ "page_view", "book", "book_event", "reader_event", "prediction", "coverage", "layout",
                "nonsense" }) do
            for _, row in ipairs({ 1, "x", {}, { id = "7" }, { id = nan }, { id = 0 }, { id = 1.5 }, { id = -1 } }) do
                h.t:add(name, row)
            end
            h.t:add(name, nil)
        end
        h.t:add(nil, {})
        h.t:add("page_view", { id = 50, book_id = 1 })
        h.t:add("page_view", { id = 51, start_ts = h.now })
        h.t:add("page_view", { id = 52, book_id = 1, start_ts = inf })
        h.t:add("page_view", { id = 53, book_id = "1", start_ts = 1e300 })
        h.t:add("book_event", { id = 50, book_id = 1, kind = "end_reached" })
        h.t:add("coverage", { id = 50, kind = "plugin_off" })
        assert_eq(h.snap(), snap)
        assert_eq(h.t:upto().page_view, 53)
    end
    -- A damaged or older state is thrown away.
    do
        local h = new_history()
        h.promise({ pages_left = 9 })
        h.views(5)
        local function discarded(change)
            local state = h.t:state()
            change(state)
            local t, is_discarded = tally.new(state, C)
            assert_eq(is_discarded, true)
            assert_eq(t:upto().page_view, 0)
            assert_eq(t:snapshot(h.now, 0).totals.pages, 0)
        end
        discarded(function(s) s.model_version = "profile-0" end)
        discarded(function(s) s.totals = nil end)
        discarded(function(s) s.totals.ms = "1" end)
        discarded(function(s) s.totals.ms = 0 / 0 end)
        discarded(function(s) s.days = 5 end)
        discarded(function(s) s.days.x = s.days[tostring(MONDAY_NO)] end)
        discarded(function(s) s.days[tostring(MONDAY_NO)].hours = nil end)
        discarded(function(s) s.weekdays[7] = nil end)
        discarded(function(s) s.sitting = nil end)
        discarded(function(s) s.last = nil end)
        discarded(function(s) s.books = {} end)
        discarded(function(s) s.books["1"].ranges = { { 0 } } end)
        discarded(function(s) s.promises[1].left = nil end)
        for _, bad in ipairs({ 5, "x", {}, true }) do
            local t, is_discarded = tally.new(bad, C)
            assert_eq(is_discarded, true)
            assert_eq(t:upto().page_view, 0)
        end
    end
end

spec["forgetting a book empties everything"] = function()
    local h = new_history()
    h.t:add("book", { id = 1, title = "Secret" })
    h.views(3)
    h.promise()
    h.views(3, { book_id = 2 })
    h.t:forget_book(1)
    assert_eq(h.t:state(), tally.new(nil, C):state())
    assert_eq(h.t:upto().page_view, 0)
    for _, row in ipairs(h.rows) do if row.book_id == 2 then h.t:add("page_view", row) end end
    local snap = h.snap()
    assert_eq({ snap.totals.pages, snap.totals.books, snap.books[1] }, { 3, 1, nil })
end

spec["what is kept stays small, and its own"] = function()
    -- The state stays small.
    -- Three years, 1,000 books, 400 days with ten sittings each, all of it kept.
    do
        local t = tally.new(nil, C)
        local id = 0
        for day = 0, 1095 do
            for sitting = 0, 9 do
                local book = 1 + math.floor(day * 1000 / 1096)
                if sitting == 9 then book = 1 + (day * 7) % book end
                if sitting == 0 then
                    t:add("book", { id = book, title = "A made-up title of a usual length " .. book, text_language = "en",
                        first_seen_ts = MONDAY + day * DAY_S + 0.125, first_seen_progress = 0, file_mtime = MONDAY })
                end
                for page = 0, 3 do
                    id = id + 1
                    t:add("page_view", { id = id, book_id = book, layout_id = 1 + day % 3, utc_offset_min = 330,
                        start_ts = MONDAY + day * DAY_S + sitting * 2 * HOUR_S + page * 60.125, page_count = 311,
                        progress = (id % 311) / 311, awake_s = 60.125, total_s = 60.125, entered_by = "forward",
                        page = 1 + id % 311, left_by = "forward", counted = 1, words = 213, sentences = 12, uncommon_words = 9,
                            chapter_pages_left = id % 20 })
                end
            end
        end
        -- Twenty of the books were leafed through, with as many stretches as are kept.
        for book = 1, 20 do
            for page = 1, 400 do
                id = id + 1
                t:add("page_view", { id = id, book_id = book, layout_id = 1, utc_offset_min = 330, page_count = 2000,
                    start_ts = MONDAY + 1095 * DAY_S + 20 * HOUR_S + id % 3600, progress = (page * 5 - 1) / 2000,
                    page = page * 5, awake_s = 60, total_s = 60, entered_by = "forward", left_by = "forward",
                    words = 213 })
            end
        end
        assert_eq(#t:state().books["1"].ranges, 150)
        -- The best of a few: other programs may be busy.
        local function best_ms(run)
            local best, result = math.huge, nil
            for _ = 1, 8 do
                local began = os.clock()
                result = run()
                best = math.min(best, (os.clock() - began) * 1000)
            end
            return best, result
        end
        local copy_ms, state = best_ms(function() return t:state() end)
        local encode_ms, line = best_ms(function() return assert(jsonl.encode(state)) end)
        local snapshot_ms, snap = best_ms(function() return t:snapshot(MONDAY + 1096 * DAY_S, 330) end)
        print(string.format(
            "tally: 3 years, 1,000 books: state %d bytes, state() %.1f ms, encode %.1f ms, snapshot %.1f ms",
            #line, copy_ms, encode_ms, snapshot_ms))
        assert_eq({ snap.totals.books, snap.totals.pages }, { 1000, id })
        -- The time is only printed: it says more about what else is running.
        assert(#line < 760000, "the state has grown")
    end
    -- Nothing is shared with the outside.
    do
        local h = new_history()
        h.views(5)
        local snap = h.snap()
        local state = h.t:state()
        local t = tally.new(state, C)
        t:add("page_view", h.rows[1])
        h.snap().days[MONDAY_NO].read_s = 9
        h.snap().books[1].pages = 9
        h.t:state().totals.pages = 9
        h.t:upto().page_view = 0
        h.views(2)
        assert_eq(t:snapshot(snap.sittings[1].start_ts + 300, 0), snap)
        assert_eq(state, t:state())
    end
end

return spec
