-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The profile page: which screens, in which order, with which words.
local constants = require("readingprofile_constants")
local phrases = require("readingprofile_phrases")
local story = require("readingprofile_story")

local C = constants.with({ PROFILE_MIN_PROMISES = 5, SCALE_DAYS = 63, SCALE_MIN_S = 1800, TELL_REPEAT_DAYS = 14,
    BAND_MORNING_H = 4, BAND_MIDDAY_H = 11, BAND_EVENING_H = 18, BAND_NIGHT_H = 21 })

local FIXTURES = { "day0", "day1", "day3", "week1", "week2", "week4", "quiet", "done", "full" }

local function fixture(name)
    return dofile(TEST_ROOT .. "/tests/fixtures/profile/" .. name .. ".lua")
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = copy(v) end
    return out
end

-- The sentence of a { key, values, variant }.
local function said(item, where)
    local text = phrases.text(item[1], item[2], nil, item[3])
    assert(text and text ~= "" and not text:find("[{}]"), where .. ": " .. item[1] .. " has no text")
    return text
end

-- What every page must be, whatever is on it. Gives the ids.
local function check(list)
    local ids, count = {}, {}
    assert(#list >= 2 and #list <= 7, #list .. " screens")
    for i, screen in ipairs(list) do
        ids[i] = screen.id
        assert(not count[screen.id], screen.id .. " twice")
        count[screen.id] = true
        assert(({ num = 1, big = 1, mid = 1 })[screen.size], screen.id .. " has no size")
        said(screen.big, screen.id)
        for n, item in pairs(screen.says) do
            assert(n == 1 or n == 2 and screen.says[1])
            said(item, screen.id)
        end
        for _, name in ipairs({ "label", "cap", "foot" }) do
            if screen[name] then said(screen[name], screen.id) end
        end
        assert((screen.pic ~= nil) == (screen.cap ~= nil) or screen.id == "best", screen.id .. ": picture, caption")
        for _, row in ipairs(screen.rows or {}) do
            for _, item in ipairs(row) do said(item, screen.id) end
        end
        local pic = screen.pic
        if pic and pic.kind == "rows" then
            for _, row in ipairs(pic.rows) do
                assert(row.label.weekday or said({ row.label[1], {} }, screen.id))
                local sum = 0
                for _, n in ipairs(row) do sum = sum + n end
                assert(sum <= pic.full + 1e-6, screen.id .. ": a line is longer than a full one")
            end
        elseif pic and pic.kind == "book" then
            assert(#pic.marks >= 1 and #pic.marks <= 80 and pic.done >= 0 and pic.done <= #pic.marks)
            assert(pic.part >= 0 and pic.part <= 1)
        end
    end
    assert_eq(ids[#ids], "last")
    return ids
end

local function page(f, memory)
    local list, after = story.screens(f.snap, f.parts, f.live, memory or f.kept, C)
    check(list)
    return list, after
end

local function screen_of(list, id)
    for _, screen in ipairs(list) do
        if screen.id == id then return screen end
    end
end

local spec = {}

spec["the fixtures give the screens they name"] = function()
    for _, name in ipairs(FIXTURES) do
        local f = fixture(name)
        local list = page(f)
        assert_eq(#list, #f.screens, name)
        for i, want in ipairs(f.screens) do
            local got = { list[i].id, list[i].big[1] }
            for _, item in ipairs(list[i].says) do got[#got + 1] = item[1] end
            assert_eq(got, want, name)
        end
    end
end

spec["what the page remembers, also from rubbish"] = function()
    -- The memory keeps the type and everything else in it.
    do
        local f = fixture("week4")
        f.kept.anything = { 1, 2 }
        local _, after = page(f)
        assert_eq({ after.adjective, after.noun, after.since_day, after.past, after.anything },
            { "steady", "owl", f.kept.since_day, {}, { 1, 2 } })
        assert_eq(after.told.day, f.snap.today)
        for key, item in pairs(after.said) do
            assert(type(key) == "string" and item[1] == f.snap.today and type(item[2]) == "number")
        end
    end
    -- Rubbish in the memory.
    do
        for _, name in ipairs({ "day0", "week4" }) do
            local f = fixture(name)
            for _, memory in ipairs({ {}, { told = 5, said = 7 }, { told = { seen = 1 }, said = { ["form.full"] = 3 } },
                { said = { ["form.full"] = { "x", 99 } }, told = { day = f.snap.today, id = "gone" } } }) do
                page(f, memory)
            end
            story.screens(f.snap, f.parts, f.live, nil, C)
        end
    end
end

spec["the same page all day, new words the next day, and nothing handed in is changed"] = function()
    -- Opened twice on one day the page is the same.
    do
        for _, name in ipairs(FIXTURES) do
            local f = fixture(name)
            local list, after = page(f)
            local again, same = page(f, after)
            assert_eq(again, list, name)
            assert_eq(same, after, name)
        end
    end
    -- On the next day no wording comes again while another fits.
    do
        local f = fixture("week4")
        local list, memory = page(f)
        for _ = 1, 10 do
            -- The same history a day later, only the date moves.
            f.snap = copy(f.snap)
            f.snap.today = f.snap.today + 1
            f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
            local before = list
            list, memory = page(f, memory)
            for _, screen in ipairs(list) do
                local old = screen_of(before, screen.id)
                for i, item in ipairs(screen.says) do
                    local was = old and old.says[i]
                    if was and was[1] == item[1] and was[3] == item[3] then
                        for v = 1, 9 do
                            assert(v == item[3] or not phrases.fits(item[1], v, item[2]), item[1] .. " came again")
                        end
                    end
                end
            end
            assert(screen_of(list, "tell").tell ~= screen_of(before, "tell").tell)
        end
    end
    -- What is handed in stays as it was.
    do
        for _, name in ipairs(FIXTURES) do
            local f, untouched = fixture(name), fixture(name)
            page(f)
            for _, part in ipairs({ "snap", "parts", "live", "kept" }) do assert_eq(f[part], untouched[part], name) end
        end
    end
end

spec["which screens there are, and who makes room"] = function()
    -- A new type comes before the week, a finished book before that.
    do
        local f = fixture("full")
        assert_eq(check(page(f)), { "type", "week", "book", "tell", "best", "close", "last" })
        f.snap.books[1].finished_day = f.snap.today
        f.snap.totals.finished = 1
        assert_eq(check(page(f)), { "done", "type", "week", "tell", "best", "close", "last" })
    end
    -- Best, type and close take turns while they stay the same.
    do
        local f = fixture("week4")
        local function shown(list)
            local out = {}
            for _, id in ipairs({ "best", "type", "close" }) do
                if screen_of(list, id) then out[#out + 1] = id end
            end
            return table.concat(out, " ")
        end
        local function next_day()
            f.snap.today = f.snap.today + 1
            f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
        end
        local list, memory = page(f)
        assert_eq(shown(list), "best type close")
        local count = {}
        for _ = 1, 6 do
            next_day()
            list, memory = page(f, memory)
            local id = shown(list)
            count[id] = (count[id] or 0) + 1
            assert_eq(shown((page(f, memory))), id, "a second look")
        end
        assert_eq(count, { best = 2, type = 2, close = 2 })
        -- A new type is shown whoever's turn it is.
        next_day()
        f.parts.type.adjective, f.parts.type.proof.adjective = "loyal", { percent = 95 }
        list, memory = page(f, memory)
        assert_eq(shown(list), "best type")
        next_day()
        list = page(f, memory)
        assert_eq(shown(list), "close")
        for _, rubbish in ipairs({ 3, {}, { day = "x", now = 5, shown = { best = "x" } }, { day = 1e9, shown = { best = 1e9 } } }) do
            page(f, { still = rubbish })
        end
    end
    -- One of them that is alone comes every third day.
    do
        local f = fixture("week4")
        f.parts.type, f.snap.promises = nil, {}
        local list, memory = page(f)
        local seen = { screen_of(list, "best") ~= nil }
        for i = 2, 7 do
            f.snap.today = f.snap.today + 1
            f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
            list, memory = page(f, memory)
            seen[i] = screen_of(list, "best") ~= nil
            assert_eq(screen_of(page(f, memory), "best") ~= nil, seen[i], "a second look")
        end
        assert_eq(seen, { true, false, false, true, false, false, true })
        -- A new one doesn't wait.
        f.snap.today = f.snap.today + 1
        f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
        f.snap.sittings[#f.snap.sittings].read_s = 5 * 3600
        assert(screen_of(page(f, memory), "best"))
    end
    -- Recording switched off.
    do
        local f = fixture("day0")
        f.parts.recording = false
        local list = page(f)
        assert_eq(check(list), { "day0", "last" })
        assert_eq(list[1].says[1][3], 2)
        f = fixture("week4")
        f.parts.recording = false
        assert_eq(page(f)[1].cap[1], "cap.sitting")
        f = fixture("week1")
        f.parts.recording = false
        assert(not screen_of(page(f), "more"))
    end
end

spec["the open book: with and without a date, half, marks, finished, without a title"] = function()
    -- The book, with and without a date.
    do
        local f = fixture("week1")
        local function book()
            return screen_of(page(f), "book")
        end
        f.parts.day, f.parts.day_why = nil, "early"
        assert_eq({ book().big[1], book().says[2][1] }, { "book.left", "book.wait" })
        f.parts.day_why = "far"
        assert_eq({ book().big[1], #book().says }, { "book.left", 1 })
        f.parts.weeks = 2.5
        assert_eq({ book().big[1], book().says[2][1], book().says[2][2].weeks }, { "book.left", "book.weeks", 2.5 })
        f.parts.day = { around_day = f.snap.today + 1, first_guess = false }
        assert_eq({ book().big[1], book().big[3], #book().says }, { "book.big", 2, 1 })
        f.parts.day = { around_day = f.snap.today + 2, first_guess = true }
        assert_eq({ book().big[3], book().says[2][1] }, { 1, "book.guess" })
        f.live = nil
        assert_eq(book(), nil)
    end
    -- The half of a book, but not beside its percent.
    do
        local f = fixture("week4")
        f.parts.tells = { { id = "half:1", key = "half", tier = 1, figure = "place",
            values = { title = "Made-up Book 1", day = f.snap.today } } }
        local seen = {}
        for ago = 0, 7 do
            f.snap.today = f.snap.today + 1
            f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
            local list = page(f, {})
            local first = screen_of(list, "book").says[1]
            local has_percent = phrases.text(first[1], first[2], nil, first[3]):find("%", 1, true) ~= nil
            assert_eq(screen_of(list, "tell") == nil, has_percent, "day " .. ago)
            seen[has_percent] = true
        end
        assert(seen[true] and seen[false], "both cases must come up")
    end
    -- The marks of a book.
    do
        local f = fixture("week1")
        local function pic(live)
            f.live = live
            live.book_id = 1
            local screen = screen_of(page(f), "book")
            return screen.pic, screen.cap
        end
        local function chapters(n)
            local list = {}
            for i = 1, n do list[i] = 10 end
            return list
        end
        local p, cap = pic({ page = 26, page_count = 80, chapter_pages = chapters(8), chapter_no = 3, chapter_share = 0.5 })
        assert_eq({ #p.marks, p.done, p.part, cap[1] }, { 8, 2, 0.5, "cap.chapter" })
        p, cap = pic({ page = 1, page_count = 805, chapter_pages = chapters(80), chapter_no = 0, chapter_share = 0 })
        assert_eq({ #p.marks, p.done, p.part, cap[1] }, { 80, 0, 0, "cap.chapter" })
        -- 81: two to a mark, the last one alone. In chapter 4: 1.5 of the second mark's 2.
        p, cap = pic({ page = 36, page_count = 810, chapter_pages = chapters(81), chapter_no = 4, chapter_share = 0.5 })
        assert_eq({ #p.marks, p.marks[41], p.done, p.part, cap[1], cap[2].n }, { 41, 10, 1, 0.75, "cap.chapters", 2 })
        p, cap = pic({ page = 36, page_count = 2010, chapter_pages = chapters(201), chapter_no = 4, chapter_share = 0.5 })
        assert_eq({ #p.marks, cap[2].n }, { 41, 5 })
        -- Many chapters in eight parts: the parts, and how far into the second one.
        p, cap = pic({ page = 151, page_count = 810, chapter_pages = chapters(81), chapter_no = 15, chapter_share = 0,
            part_pages = { 100, 100, 100, 100, 100, 100, 100, 100 }, part_no = 2 })
        assert_eq({ #p.marks, p.done, p.part, cap[1] }, { 8, 1, 0.4, "cap.part" })
        p, cap = pic({ page = 151, page_count = 810, chapter_pages = chapters(81), chapter_no = 15, chapter_share = 0,
            part_pages = { 400, 400 }, part_no = 1 })
        assert_eq(cap[1], "cap.chapters")
        p, cap = pic({ page = 51, page_count = 200, chapter_pages = {}, chapter_no = 0, chapter_share = 0 })
        assert_eq({ #p.marks, p.done, p.part, cap[1] }, { 20, 5, 0, "cap.twentieth" })
    end
    -- A book that is finished.
    do
        local f = fixture("done")
        local done = page(f)[1]
        -- All black, although the reader stands somewhere in the middle.
        assert_eq({ done.pic.done, done.pic.part, done.cap[1] }, { 38, 0, "cap.chapter" })
        f.live = nil
        assert_eq(page(f)[1].pic, nil)
        -- Only ticked off, never read here.
        f.snap.books[1].reading_days = 0
        assert(not screen_of(page(f), "done"))
        -- Finished before today: neither the news nor an end ahead.
        f = fixture("week4")
        f.snap.books[1].finished_day = f.snap.today - 1
        local ids = check(page(f))
        assert(not screen_of(page(f), "done") and not screen_of(page(f), "book"), table.concat(ids, " "))
        -- Two on one day: the one read last.
        f = fixture("done")
        f.snap.books[2] = copy(f.snap.books[1])
        f.snap.books[2].title = "Made-up Book 2"
        assert_eq(page(f)[1].big[2].title, "Made-up Book 1")
        f.snap.sittings[#f.snap.sittings].book_id = 2
        assert_eq(page(f)[1].big[2].title, "Made-up Book 2")
    end
    -- A book without a title is this one only if it is open.
    do
        local f = fixture("day3")
        f.snap.books[1].title = nil
        assert_eq({ page(f)[1].big[2].title }, {})
        f.live, f.parts.left = nil, nil
        assert_eq(page(f)[1].big[2].title, false)
    end
end

spec["the week, day by day"] = function()
    local f = fixture("week4")
    local pic = page(f)[1].pic
    -- Seven complete days, then today after a gap. Day 1 was a Tuesday, day 22 too.
    assert_eq({ #pic.rows, pic.rows[8].label, pic.rows[8].gap, #pic.rows[8] }, { 8, { "label.today" }, true, 1 })
    assert_eq({ phrases.weekday(pic.rows[1].label.weekday), #pic.rows[1], #pic.rows[3] }, { 2, 0, 2 })
    -- The longest day of nine weeks is a full line.
    assert_eq(pic.full, 108 * 60)
    assert_eq(#page(fixture("day3"))[1].pic.rows, 3)
    assert_eq(#page(fixture("week1"))[1].pic.rows, 7)
    -- Hardly any reading: a full line is still half an hour.
    f = fixture("day1")
    f.snap.sittings[1].read_s, f.snap.sittings[2].read_s = 300, 300
    assert_eq(page(f)[1].pic.full, 1800)
end

spec["a much fuller week needs clearly more reading"] = function()
    local f = fixture("week4")
    f.parts.form.band = "much"
    f.parts.form.this.read_s, f.parts.form.usual.read_s = 3600, 3300
    assert_eq(screen_of(page(f), "week").says[1][1], "form.full")
    f.parts.form.this.read_s = 4200
    assert_eq(screen_of(page(f), "week").says[1][1], "form.much")
end

spec["weeks with little to say"] = function()
    -- No reading in the first week, some later.
    do
        local f = fixture("week1")
        for _, day in pairs(f.snap.days) do day.reading, day.read_s, day.sittings = false, 0, 0 end
        f.snap.sittings = { f.snap.sittings[#f.snap.sittings] }
        f.snap.sittings[1].day = f.snap.today
        local week = page(f)[1]
        assert_eq({ week.big[1], week.says[1][3] }, { "quiet.big", 1 })
    end
    -- Enough days, too little to compare.
    do
        local f = fixture("week4")
        f.parts.form = nil
        local week = page(f)[1]
        assert_eq({ week.big[1], week.says[1][1], week.label[1] }, { "seven.big", "seven.s1", "label.week" })
        f = fixture("quiet")
        f.snap.books[1].last_day = f.snap.today
        assert_eq(#page(f)[1].says, 1)
        f = fixture("quiet")
        f.snap.books[1].finished_day = f.snap.today - 2
        assert_eq(#page(f)[1].says, 1)
    end
    -- Nothing to compare when both would look the same.
    do
        local f = fixture("week4")
        f.parts.form.this.read_s, f.parts.form.usual.read_s = 3500, 3700
        assert_eq(page(f)[1].says[2][1], "form.none")
    end
    -- Days that weren't recorded are not called quiet.
    do
        local f = fixture("quiet")
        local week = page(f)[1]
        assert_eq(week.big[1], "quiet.big")
        -- With reading in them: the plain sum, whatever the score.
        f.snap.days[f.snap.today - 7].recorded = false
        week = page(f)[1]
        assert_eq({ week.big[1], week.says[1][1] }, { "seven.big", "seven.s1" })
        -- With none: only what is known, and nothing about where the book was left.
        for day = f.snap.today - 7, f.snap.today - 1 do
            local entry = f.snap.days[day]
            entry.reading, entry.read_s, entry.pages, entry.sittings = false, 0, 0, 0
        end
        week = page(f)[1]
        assert_eq({ week.big[1], week.says[1][1], week.says[1][3], #week.says }, { "quiet.big", "quiet.s1", 4, 1 })
        f.snap.days[f.snap.today - 7].recorded = true
        week = page(f)[1]
        assert_eq({ week.says[1][3], #week.says }, { 1, 2 })
    end
end

spec["the longest sitting, and nothing told twice"] = function()
    -- The longest sitting.
    do
        local f = fixture("week4")
        local best = screen_of(page(f), "best")
        -- Day 13, 21:40 to 23:28.
        assert_eq(best.pic, { kind = "line", from = 21 * 60 + 40, to = 23 * 60 + 28 })
        assert_eq({ best.big[2].read_s, best.says[2][2].pages }, { 6480, 49 })
        -- After midnight the date is the new one, the day still the old.
        f.snap.sittings[12].start_ts = f.snap.sittings[12].start_ts + 3 * 3600
        assert_eq(screen_of(page(f), "best").big[2].day, f.snap.sittings[12].day + 1)
        f.snap.sittings[12].pages = 0
        assert_eq(#screen_of(page(f), "best").says, 1)
        while #f.snap.sittings > 2 do table.remove(f.snap.sittings) end
        assert_eq(screen_of(page(f), "best"), nil)
    end
    -- The day of the longest sitting isn't told twice.
    do
        local f = fixture("week4")
        local day = f.snap.sittings[12].day
        f.parts.tells = { { id = "share:1", key = "share", tier = 2, figure = "share",
            values = { percent = 20, title = "A", day = day } } }
        assert_eq(screen_of(page(f), "tell"), nil)
        f.parts.tells[1].values.day = day + 1
        assert(screen_of(page(f), "tell"))
    end
    -- One usual sitting on a page.
    do
        local f = fixture("week4")
        f.parts.type, f.parts.form.part, f.snap.promises = nil, "S", {}
        for _ = 1, 8 do
            f.snap.today = f.snap.today + 1
            f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
            local list = page(f, {})
            assert_eq(list[1].says[2][1], "form.S")
            local best = screen_of(list, "best")
            assert_eq(best.says[1][2].usual_s, nil)
        end
        f = fixture("week4")
        f.parts.type, f.parts.tells = nil, {}
        local live = f.live
        f.live = nil
        assert(screen_of(page(f, {}), "best").says[1][2].usual_s)
        f.live = live
    end
    -- The type names the usual sitting, not the week beside it.
    do
        local f = fixture("week4")
        f.parts.form.part = "S"
        assert_eq(page(f, {})[1].says[2][1], "form.S")
        f.parts.type.adjective, f.parts.type.proof.adjective = "patient", { minutes = 35 }
        local list = page(f, {})
        assert_eq({ list[1].says[2][1], screen_of(list, "type").says[2][1] }, { "form.none", "adjective.patient" })
    end
    -- The most is said only if it is the most.
    do
        local f = fixture("day3")
        local function best_day()
            return page(f)[1].big[2].best_day
        end
        for _, day in pairs(f.snap.days) do day.reading, day.read_s = true, 1200 end
        assert_eq(best_day(), nil)
        f.snap.days[f.snap.today].read_s = 1259
        assert_eq(best_day(), nil)
        f.snap.days[f.snap.today].read_s = 1260
        assert_eq(best_day(), f.snap.today)
    end
end

spec["how near the chapter times came"] = function()
    local f = fixture("week4")
    local close = screen_of(page(f), "close")
    -- 14 of 21 are two thirds: the 14th smallest distance is 110 s.
    assert_eq(close.big[2], { minutes = 2, k = 14, n = 21 })
    f.snap.promises = { { err_s = 10 }, { err_s = -20 }, { err_s = 5 }, { err_s = 60 } }
    assert_eq(screen_of(page(f), "close"), nil)
    f.snap.promises[5] = { err_s = -900 }
    -- Four of five are needed for two thirds.
    assert_eq(screen_of(page(f), "close").big[2], { minutes = 1, k = 4, n = 5 })
end

spec["what is still to come"] = function()
    local function rows(recorded, reading, today_reading)
        local f = fixture("week1")
        f.snap.totals.recorded_days, f.snap.totals.reading_days = recorded, reading
        f.snap.days[f.snap.today].reading = today_reading or false
        local more, out = screen_of(page(f), "more"), {}
        for i, row in ipairs(more and more.rows or {}) do out[i] = row[1][1] .. " " .. row[2][1] end
        return out
    end
    assert_eq(rows(6, 6), { "more.week1 more.book", "more.week2 more.form", "more.week4 more.type" })
    assert_eq(rows(7, 3), { "more.week2 more.form", "more.week4 more.type" })
    assert_eq(rows(14, 4), { "more.reading more.form", "more.week4 more.type" })
    assert_eq(rows(14, 5), { "more.week4 more.type" })
    -- Today is one of the five: the number isn't there yet.
    assert_eq(rows(14, 5, true), { "more.reading more.form", "more.week4 more.type" })
    -- "With more reading" once, whatever else waits for it.
    assert_eq(rows(14, 2), { "more.reading more.book", "more.week4 more.type" })
    assert_eq(rows(28, 2), { "more.reading more.book" })
    assert_eq(rows(28, 9), { "more.reading more.type" })
    assert_eq(rows(28, 10), {})
end

spec["every type can be said"] = function()
    local proofs = { steady = { days = 20, recorded = 28 }, patient = { minutes = 50 }, nimble = { times = 3, minutes = 12 },
        hungry = { days = 6 }, loyal = { percent = 95 }, curious = { books = 3 } }
    local nouns = { bird = "m", tea = "d", evening = "e", owl = "n", reader = "e", weekend = "sat_sun" }
    for noun, band in pairs(nouns) do
        for _, adjective in ipairs({ "none", "steady", "patient", "nimble", "hungry", "loyal", "curious" }) do
            local f = fixture("week4")
            local type_ = f.parts.type
            type_.noun, type_.adjective = noun, adjective ~= "none" and adjective or nil
            type_.proof.adjective = proofs[adjective]
            type_.proof.noun = noun == "weekend" and { percent = 70, pair = band } or { percent = 70, band = band }
            local screen = screen_of(page(f), "type")
            assert_eq(#screen.says, adjective == "none" and 1 or 2, noun .. " " .. adjective)
            assert_eq(#screen.pic.rows, noun == "weekend" and 7 or 4)
        end
    end
    local f = fixture("week4")
    f.parts.type.noun, f.parts.type.proof.noun = "weekend", { percent = 70, pair = "fri_sat" }
    local pic = screen_of(page(f), "type").pic
    assert_eq({ phrases.weekday(pic.rows[1].label.weekday), phrases.weekday(pic.rows[7].label.weekday) }, { 1, 7 })
end

spec["tellings: a second one, one that can't be said"] = function()
    -- A second telling, if there is room.
    do
        local f = fixture("week4")
        local list, memory = page(f)
        assert_eq({ #list, screen_of(list, "tell2") }, { 7, nil })
        f = fixture("week2")
        local n = #page(f)
        f.parts.tells = fixture("week4").parts.tells
        list, memory = page(f)
        assert_eq(#list, n + 2)
        for i, screen in ipairs(list) do
            if screen.id == "tell" then assert_eq(list[i + 1].id, "tell2") end
        end
        assert(screen_of(list, "tell").tell ~= screen_of(list, "tell2").tell)
        assert_eq(page(f, memory), list)
        -- No fresh one is left the next day.
        f.snap.today = f.snap.today + 1
        f.snap.days[f.snap.today] = copy(f.snap.days[f.snap.today - 1])
        assert_eq(screen_of(page(f, memory), "tell2"), nil)
    end
    -- A telling that can't be said is left out.
    do
        local f = fixture("week4")
        f.parts.tells = { { id = "pace", key = "pace", tier = 1, figure = "pace", values = { lang = "xx" } } }
        assert_eq(screen_of(page(f), "tell"), nil)
        f = fixture("day1")
        f.parts.tells = { { id = "marks:1", key = "marks", tier = 3, figure = "marks", values = { n = 5 } } }
        assert_eq(screen_of(page(f), "tell"), nil)
    end
end

return spec
