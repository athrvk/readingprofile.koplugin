-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Tellings: each one just under and just over its minimums, and the choice for a day.
local constants = require("readingprofile_constants")
local phrases = require("readingprofile_phrases")
local tells = require("readingprofile_tells")

local C = constants.with({ TELL_REPEAT_DAYS = 14, PROFILE_SPEED_MIN_UNITS = 10000, PROFILE_SPEED_SPREAD = 0.35 })

-- A snapshot by hand ------------------------------------------------------------------

local DAY_S = 86400
-- 1 October 2026, a Thursday.
local FIRST = 20727

local function snapshot(day_no, first)
    first = first or FIRST
    local snap = { first_day = first, today = first + day_no - 1, day_no = day_no, days = {}, sittings = {},
        books = {}, langs = {}, promises = {}, months = {},
        totals = { read_s = 0, pages = 0, units = 0, reading_days = 0, sittings = 0, books = 0, finished = 0,
            recorded_days = day_no - 1 } }
    for day = first, snap.today do
        snap.days[day] = { read_s = 0, pages = 0, units = 0, sittings = 0, reading = false, recorded = true,
            band_s = { m = 0, d = 0, e = 0, n = 0 }, again = 0, slept = 0, text_pages = 0, end_pages = 0 }
    end
    return snap
end

local function add_book(snap, id, fields)
    local book = { title = "Made-up Book " .. id, lang = "en", first_day = snap.first_day, last_day = snap.today - 1,
        read_s = 0, pages = 0, units = 0, reading_days = 1, lookups = 0, highlights = 0, notes = 0, furthest = 0 }
    for name, value in pairs(fields or {}) do book[name] = value end
    snap.books[id] = book
    if book.finished_day then snap.totals.finished = snap.totals.finished + 1 end
    return book
end

-- `ago`: days before today.
local function sit(snap, ago, hour, minutes, fields)
    local day = snap.today - ago
    local start_ts = day * DAY_S + hour * 3600
    local sitting = { start_ts = start_ts, end_ts = start_ts + minutes * 60, utc_offset_min = 0, day = day,
        read_s = minutes * 60,
        pages = 10, units = 2500, book_id = 1, books = 1, gain = 0 }
    for name, value in pairs(fields or {}) do sitting[name] = value end
    table.insert(snap.sittings, sitting)
    table.sort(snap.sittings, function(a, b) return a.start_ts < b.start_ts end)
    local entry = snap.days[day]
    entry.read_s, entry.reading, entry.sittings = entry.read_s + sitting.read_s, true, entry.sittings + 1
    return sitting
end

local function find(snap, key, extra)
    for _, tell in ipairs(tells.of(snap, extra, C)) do
        if tell.key == key then
            for _, part in ipairs({ ".big", ".s1" }) do
                local text = phrases.text("tell." .. key .. part, tell.values)
                assert(text and text ~= "" and not text:find("[{}]"), key .. part .. " has no text")
            end
            return tell
        end
    end
end

local function holds(snap, key, extra)
    return assert(find(snap, key, extra), key .. " should hold").values
end

local function refused(snap, key, extra)
    assert(not find(snap, key, extra), key .. " should not hold")
end

local spec = {}

spec["nothing recorded, nothing told"] = function()
    assert_eq(tells.of({ day_no = 0, days = {}, sittings = {}, books = {}, langs = {}, totals = {} }, nil, C), {})
end

spec["the open book: half, tenth, a tenth in a day, before the others"] = function()
    -- Half and tenth: the day and two more.
    do
        for _, key in ipairs({ "half", "tenth" }) do
            for ago = 0, 3 do
                local snap = snapshot(10)
                add_book(snap, 1, { [key .. "_day"] = snap.today - ago })
                if ago <= 2 then
                    assert_eq(holds(snap, key), { title = "Made-up Book 1", day = snap.today - ago })
                    assert_eq(find(snap, key).id, key .. ":1")
                else
                    refused(snap, key)
                end
            end
            local snap = snapshot(10)
            add_book(snap, 1, { [key .. "_day"] = snap.today - 1, finished_day = snap.today })
            refused(snap, key)
        end
        local early = snapshot(1)
        add_book(early, 1, { half_day = early.today })
        refused(early, "half")
    end
    -- A tenth of a book in one day.
    do
        local snap = snapshot(20)
        add_book(snap, 1)
        add_book(snap, 2)
        sit(snap, 3, 9, 30, { gain = 0.05 })
        sit(snap, 3, 20, 30, { gain = 0.04 })
        refused(snap, "share")
        sit(snap, 3, 22, 30, { gain = 0.01 })
        assert_eq(holds(snap, "share"), { percent = 10, title = "Made-up Book 1", day = snap.today - 3 })
        sit(snap, 5, 22, 30, { gain = 0.3, book_id = 2 })
        assert_eq(find(snap, "share").id, "share:2")
        -- Today and the day eight days ago don't count.
        for _, ago in ipairs({ 0, 8 }) do
            snap = snapshot(20)
            add_book(snap, 1)
            sit(snap, ago, 9, 30, { gain = 0.5 })
            refused(snap, "share")
        end
    end
    -- The open book comes before the one read last.
    do
        local snap = snapshot(10)
        add_book(snap, 1, { half_day = snap.today, last_day = snap.today })
        add_book(snap, 2, { half_day = snap.today - 1, last_day = snap.today - 1 })
        assert_eq(find(snap, "half").id, "half:1")
        assert_eq(find(snap, "half", { book_id = 2 }).id, "half:2")
        -- Two on one day: the later sitting.
        snap.books[2].last_day = snap.today
        sit(snap, 0, 9, 10, { book_id = 2 })
        sit(snap, 0, 12, 10, { book_id = 1 })
        assert_eq(find(snap, "half").id, "half:1")
    end
    -- A book without a title.
    do
        local snap = snapshot(20)
        add_book(snap, 1)
        add_book(snap, 2)
        snap.books[1].title, snap.books[2].title = nil, " "
        sit(snap, 7, 9, 30, { book_id = 1 })
        -- `title = false`: another than the open one, or none is open.
        assert_eq(holds(snap, "weekago", { book_id = 2 }).title, false)
        assert_eq(holds(snap, "weekago").title, false)
        assert_eq(holds(snap, "weekago", { book_id = 1 }).title, nil)
        assert_eq(phrases.text("tell.weekago.s1", holds(snap, "weekago"), nil, 3):gsub("\194\160", " "),
            "You were reading a book without a title, for 30 minutes.")
        assert_eq(tells.title(snap, 2, 2), nil)
    end
end

spec["books: several finished, short and long, two at once, as long as a known one"] = function()
    -- Several books finished.
    do
        for ago = 0, 15 do
            local snap = snapshot(40)
            add_book(snap, 3, { finished_day = snap.today - 20 })
            add_book(snap, 2, { finished_day = snap.today - ago })
            if ago >= 1 and ago <= 14 then
                assert_eq(holds(snap, "finished"), { n = 2, title = "Made-up Book 2", day = snap.first_day })
            else
                refused(snap, "finished")
            end
            refused(snap, "firstbook")
        end
    end
    -- The shortest and the longest of the finished books.
    do
        local function finished(change)
            local snap = snapshot(40)
            for id = 1, 3 do
                add_book(snap, id, { finished_day = snap.today - 4 + id, first_seen_progress = 0, read_s = id * 3600,
                    units = id * 11111 })
            end
            if change then change(snap) end
            return snap
        end
        assert_eq(holds(finished(), "quickest"), { title = "Made-up Book 1", read_s = 3600, n = 3 })
        assert_eq(holds(finished(), "longest"), { title = "Made-up Book 3", words = 33000, n = 3 })
        for _, key in ipairs({ "quickest", "longest" }) do
            refused(finished(function(snap) snap.books[2] = nil snap.totals.finished = 2 end), key)
            -- One that was begun elsewhere: nobody knows how long it took.
            refused(finished(function(snap) snap.books[2].first_seen_progress = 0.02 end), key)
            refused(finished(function(snap) snap.books[2].finished_day = snap.today end), key)
        end
        refused(finished(function(snap) snap.books[2].lang = "zh" end), "longest")
        refused(snapshot(40), "quickest")
        refused(snapshot(40), "longest")
    end
    -- Two books at once, or one after the other.
    do
        local function read(...)
            local snap = snapshot(20)
            for id = 1, 3 do add_book(snap, id) end
            for i, id in ipairs({ ... }) do sit(snap, 6 - math.floor(i / 2), i % 2 == 0 and 9 or 20, 30, { book_id = id }) end
            return snap
        end
        assert_eq(holds(read(1, 2, 1), "two"), { n = 2, at_once = true, title = "Made-up Book 1", title2 = "Made-up Book 2" })
        -- One dropped, the next begun.
        assert_eq(holds(read(1, 1, 2, 2), "two"),
            { n = 2, at_once = false, title = "Made-up Book 2", title2 = "Made-up Book 1" })
        assert_eq(holds(read(1, 2, 3, 1, 2), "two").at_once, true)
        assert_eq(holds(read(1, 2, 3), "two").at_once, false)
        -- The second was over before the third came.
        assert_eq(holds(read(1, 2, 1, 3), "two").at_once, false)
        refused(read(1, 1), "two")

        local snap = snapshot(20)
        for id = 1, 3 do add_book(snap, id) end
        sit(snap, 0, 9, 30, { book_id = 2 })
        sit(snap, 7, 9, 30, { book_id = 1 })
        refused(snap, "two")
        sit(snap, 6, 9, 30, { book_id = 1 })
        assert_eq(holds(snap, "two").n, 2)
        sit(snap, 2, 9, 30, { book_id = 3 })
        assert_eq(holds(snap, "two").n, 3)
        -- One finished and the next begun aren't two at once.
        snap.books[2].finished_day = snap.today - 1
        assert_eq(holds(snap, "two").title, "Made-up Book 3")
        snap.books[3].finished_day = snap.today
        refused(snap, "two")
    end
    -- As many words as a known book.
    do
        local function read(before, units, lang, ago)
            local snap = snapshot(20)
            add_book(snap, 1, { lang = lang })
            snap.days[snap.today - (ago or 1)].books = { [1] = { read_s = 1, pages = 1, units = units } }
            snap.langs = { [lang or "en"] = { units = before + units } }
            return snap
        end
        local snap = read(26000, 1000)
        assert_eq(holds(snap, "classic"), { known = "Alice’s Adventures in Wonderland", words = 27000, day = snap.today - 1 })
        refused(read(25999, 1000), "classic")
        refused(read(27000, 1000), "classic")
        refused(read(26000, 1000, "en", 4), "classic")
        -- The known books are counted in English.
        for _, lang in ipairs({ "zh", "de" }) do
            refused(read(26000, 1000, lang), "classic")
            refused(read(90000, 1000, lang), "asmany")
        end
        refused(read(25999, 1000), "asmany")
        assert_eq(holds(read(33000, 5999), "asmany"), { known = "The Time Machine", book_words = 33000, words = 38000, times = 1 })
        assert_eq(holds(read(399000, 1000), "asmany").times, 2)
        for i = 2, #phrases.known do assert(phrases.known[i][2] > phrases.known[i - 1][2]) end
    end
end

spec["looking back: a gap, a week, a month, a year"] = function()
    -- Back after a gap.
    do
        local function gap(days, ago)
            local snap = snapshot(30)
            sit(snap, ago, 20, 10)
            sit(snap, ago + days, 20, 10)
            return snap
        end
        assert_eq(holds(gap(8, 0), "back"), { days = 8, day = FIRST + 21 })
        holds(gap(8, 2), "back")
        refused(gap(8, 3), "back")
        refused(gap(7, 0), "back")
        local snap = gap(12, 1)
        snap.days[snap.today - 5].recorded = false
        refused(snap, "back")
        -- Day 9, read on day 1.
        snap = snapshot(9)
        sit(snap, 0, 20, 10)
        sit(snap, 8, 20, 10)
        holds(snap, "back")
    end
    -- A week ago.
    do
        local snap = snapshot(20)
        add_book(snap, 1)
        sit(snap, 7, 20, 30)
        snap.days[snap.today - 7].pages = 25
        assert_eq(holds(snap, "weekago"), { read_s = 1800, pages = 25, books = 1, title = "Made-up Book 1" })
        sit(snap, 7, 22, 30, { books = 2 })
        assert_eq(holds(snap, "weekago").title, nil)
        refused(snapshot(20), "weekago")
    end
    -- A month ago.
    do
        -- First day 1 October: 1 November is day 32.
        local snap = snapshot(32)
        add_book(snap, 1)
        add_book(snap, 2)
        refused(snap, "month")
        sit(snap, 31, 20, 25)
        assert_eq(holds(snap, "month"), { read_s = 1500, books = 1, title = "Made-up Book 1" })
        sit(snap, 31, 22, 10, { book_id = 2 })
        assert_eq(holds(snap, "month"), { read_s = 2100, books = 2 })
        -- A sitting with two books.
        snap = snapshot(32)
        add_book(snap, 1)
        sit(snap, 31, 20, 25, { books = 2 })
        assert_eq(holds(snap, "month"), { read_s = 1500, books = 2 })
        -- 31 December has no 31 November, 1 December has 1 November.
        for day_no, wants in pairs({ [92] = false, [62] = true, [91] = true }) do
            snap = snapshot(day_no)
            add_book(snap, 1)
            for ago = 1, day_no - 1 do sit(snap, ago, 20, 25) end
            local _, _, date = phrases.civil(snap.today)
            assert_eq(date, ({ [92] = 31, [62] = 1, [91] = 30 })[day_no])
            if wants then holds(snap, "month") else refused(snap, "month") end
        end
    end
    -- A year ago.
    do
        local snap = snapshot(366)
        refused(snap, "year")
        sit(snap, 365, 20, 25)
        assert_eq(holds(snap, "year"), { read_s = 1500 })
        -- 29 February 2028 has no year before; 1 March 2028 is 366 days after 1 March 2027.
        snap = snapshot(400, 21243 - 399)
        for ago = 360, 370 do sit(snap, ago, 20, 25) end
        assert_eq({ phrases.civil(snap.today) }, { 2028, 2, 29 })
        refused(snap, "year")
        snap = snapshot(400, 21244 - 399)
        sit(snap, 366, 20, 25)
        holds(snap, "year")
    end
end

spec["round numbers and the tenth sitting"] = function()
    -- Hours and pages: a round number was passed.
    do
        local function read(before_h, day_h, ago, today_h)
            local snap = snapshot(20)
            snap.days[snap.today - ago].read_s, snap.days[snap.today].read_s = day_h * 3600, (today_h or 0) * 3600
            snap.totals.read_s = (before_h + day_h + (today_h or 0)) * 3600
            snap.days[snap.today - ago].pages, snap.totals.pages = day_h * 100, (before_h + day_h) * 100
            return snap
        end
        local snap = read(9, 1, 1)
        assert_eq(holds(snap, "hours"), { n = 10, day = snap.today - 1, first_day = FIRST })
        assert_eq(holds(snap, "pages").n, 1000)
        refused(read(9, 0.9, 1), "hours")
        refused(read(10, 5, 1), "hours")
        holds(read(24, 2, 3), "hours")
        refused(read(24, 2, 4), "hours")
        -- Today's is told tomorrow; what today adds doesn't hide yesterday's.
        refused(read(9, 0, 1, 2), "hours")
        assert_eq(holds(read(9, 2, 1, 3), "hours").n, 10)
        assert_eq(holds(read(5, 60, 1), "hours").n, 50)
    end
    -- The tenth sitting.
    do
        local function count(n, ago, fields)
            local snap = snapshot(30)
            add_book(snap, 1)
            for i = 1, n do sit(snap, ago + n - i, 20, 30, i == n and fields or nil) end
            snap.totals.sittings = n
            return snap
        end
        local snap = count(10, 1)
        assert_eq(holds(snap, "nth"), { n = 10, day = snap.today - 1, read_s = 1800, books = 1, title = "Made-up Book 1" })
        refused(count(9, 1), "nth")
        refused(count(10, 0), "nth")
        refused(count(10, 4), "nth")
        assert_eq(holds(count(10, 2, { books = 2 }), "nth").title, nil)
        -- Older sittings are gone from the list, not from the count.
        snap.totals.sittings = 100
        assert_eq(holds(snap, "nth").n, 100)
        -- Not the last one: one came after it.
        snap = count(11, 1)
        assert_eq(holds(snap, "nth").day, snap.today - 2)
    end
end

spec["the longest, and the usual"] = function()
    -- The longest day.
    do
        local snap = snapshot(15)
        sit(snap, 3, 9, 50)
        sit(snap, 5, 9, 40)
        sit(snap, 0, 9, 50)
        assert_eq(holds(snap, "longday"), { read_s = 3000, day = snap.today - 3, so_far = true })
        -- Today is longer: the older one is no longer the longest.
        snap.days[snap.today].read_s = 3001
        refused(snap, "longday")
        snap.days[snap.today].read_s = 3000
        -- An equal one before it, a longer one before it, too few days.
        sit(snap, 5, 12, 10)
        refused(snap, "longday")
        snap = snapshot(14)
        sit(snap, 1, 9, 50)
        refused(snap, "longday")
        snap = snapshot(91)
        sit(snap, 1, 9, 50)
        sit(snap, 90, 9, 60)
        refused(snap, "longday")
        snap = snapshot(92)
        sit(snap, 1, 9, 50)
        sit(snap, 91, 9, 60)
        assert_eq(holds(snap, "longday").so_far, false)
    end
    -- The longest sittings.
    do
        local function longs(k, n)
            local snap = snapshot(60)
            for i = 1, n do
                local is_long = i <= 10
                local hour = is_long and (i <= k and 22 or 4 * i - 25) or 12
                sit(snap, i, hour, is_long and 60 or 10)
            end
            return snap
        end
        assert_eq(holds(longs(7, 30), "long"), { k = 7, from = 21, to = 23 })
        assert_eq(find(longs(7, 30), "long").figure, "begin")
        refused(longs(6, 30), "long")
        refused(longs(7, 29), "long")
    end
    -- Pages in a usual sitting.
    do
        local function sittings(n, pages)
            local snap = snapshot(40)
            for i = 1, n do sit(snap, i, 20, 30, { pages = i <= n / 2 and pages or 90 }) end
            return snap
        end
        assert_eq(holds(sittings(10, 24), "sitpages"), { pages = 24 })
        refused(sittings(9, 24), "sitpages")
        refused(sittings(10, 2), "sitpages")
    end
    -- Chapters, marks, a long companion, a usual day.
    do
        local snap = snapshot(8)
        snap.days[snap.today - 7].end_pages, snap.days[snap.today].end_pages = 2, 9
        refused(snap, "chapters")
        snap.days[snap.today - 1].end_pages = 1
        assert_eq(holds(snap, "chapters"), { n = 3 })

        for marks, wants in pairs({ [4] = false, [5] = true }) do
            snap = snapshot(3)
            add_book(snap, 1, { highlights = marks })
            if wants then assert_eq(holds(snap, "marks"), { n = 5, title = "Made-up Book 1" }) else refused(snap, "marks") end
        end

        local function companion(day_no, fields)
            local s = snapshot(day_no)
            add_book(s, 1, { first_seen_progress = 0 })
            for name, value in pairs(fields or {}) do s.books[1][name] = value end
            return s
        end
        assert_eq(holds(companion(22), "companion"), { title = "Made-up Book 1", day = FIRST, days = 21 })
        refused(companion(30, { first_day = FIRST + 9 }), "companion")
        refused(companion(30, { first_seen_progress = 0.02 }), "companion")
        refused(companion(30, { finished_day = FIRST + 20 }), "companion")
        holds(companion(30, { last_day = FIRST + 22 }), "companion")
        refused(companion(30, { last_day = FIRST + 21 }), "companion")

        -- Five other books, 5,000 words a day each, and the first one read on these days.
        local function among_others(day_no, days, fields)
            local s = companion(day_no, fields)
            for id = 2, 6 do add_book(s, id, { first_seen_progress = 0, first_day = FIRST + id, last_day = FIRST + id + 2 }) end
            for day, entry in pairs(s.days) do
                entry.books = { [1] = days[day - FIRST + 1] and { units = days[day - FIRST + 1] } }
                for id = 2, 6 do
                    if day >= FIRST + id and day <= FIRST + id + 2 then entry.books[id] = { units = 5000 } end
                end
            end
            return s
        end
        local open = { book_id = 1 }
        local long = { [1] = 9000, [30] = 9000, [50] = 100 }
        assert_eq(holds(among_others(51, long, { furthest = 0.4 }), "companion", open),
            { title = "Made-up Book 1", day = FIRST, days = 50, gap = 28 })
        assert_eq(holds(among_others(51, long, { furthest = 0.3 }), "companion", open).gap, nil)

        local slow = { [1] = 2000, [14] = 4000 }
        assert_eq(holds(among_others(15, slow), "slowstart", open),
            { title = "Made-up Book 1", days = 14, usual_days = 2, is_chapter = false, is_past_opening = false })
        assert_eq(holds(among_others(15, slow, { first_chapter = { units = 2000, day = FIRST + 9 } }), "slowstart", open),
            { title = "Made-up Book 1", days = 10, usual_days = 1, is_chapter = true, is_past_opening = false })
        refused(among_others(14, { [1] = 2000, [13] = 4000 }), "slowstart", open)
        refused(among_others(24, slow, { last_day = FIRST + 13 }), "slowstart", open)
        refused(among_others(15, slow, { finished_day = FIRST + 13 }), "slowstart", open)

        snap = snapshot(12)
        for ago = 1, 9 do sit(snap, ago, 20, 10 + ago) end
        refused(snap, "usual")
        sit(snap, 10, 20, 60)
        assert_eq(holds(snap, "usual"), { read_s = 15 * 60 })
    end
end

-- 20 sittings, k of them stopped at a chapter's end, on pages of which `ends` in 100 end one.
local function stops(k, ends, n)
    local snap = snapshot(40)
    add_book(snap, 1)
    for i = 1, n or 20 do
        sit(snap, 1 + math.floor(i / 2), i % 2 == 0 and 9 or 20, 20, { at_chapter_end = i <= k })
    end
    snap.days[snap.today - 1].text_pages, snap.days[snap.today - 1].end_pages = 100, ends
    return snap
end

spec["when somebody reads: hours, weekdays, days"] = function()
    -- The same time of day.
    do
        local function at_hours(hours)
            local snap = snapshot(30)
            for i, hour in ipairs(hours) do sit(snap, #hours - i + 1, hour, 20) end
            return snap
        end
        assert_eq(holds(at_hours({ 21, 22, 21, 22, 21, 6, 8, 10, 12, 14 }), "begin"), { k = 5, n = 10, from = 21, to = 23 })
        refused(at_hours({ 21, 22, 21, 22, 4, 6, 8, 10, 12, 14 }), "begin")
        refused(at_hours({ 21, 21, 21, 21, 21, 21, 21, 21, 21 }), "begin")
        -- Over midnight; of equals the earliest; only the last 20.
        assert_eq(holds(at_hours({ 23, 0, 23, 0, 23, 0, 23, 0, 23, 0 }), "begin"), { k = 10, n = 10, from = 23, to = 1 })
        assert_eq(holds(at_hours({ 9, 9, 9, 9, 9, 20, 20, 20, 20, 20 }), "begin").from, 8)
        local many = {}
        for i = 1, 25 do many[i] = i <= 5 and 6 or 21 end
        assert_eq(holds(at_hours(many), "begin").k, 20)
        -- The hour is the reader's own.
        local snap = at_hours({ 21, 21, 21, 21, 21, 21, 21, 21, 21, 21 })
        for _, sitting in ipairs(snap.sittings) do sitting.utc_offset_min = -300 end
        assert_eq(holds(snap, "begin").from, 15)
    end
    -- One day of the week comes first.
    do
        -- 28 complete days from a Thursday on: four whole weeks.
        local function week(minutes)
            local snap = snapshot(29)
            for ago = 1, 28 do
                local at = phrases.weekday(snap.today - ago)
                if minutes[at] > 0 then sit(snap, ago, 9, minutes[at]) end
            end
            return snap
        end
        local values = holds(week({ 20, 20, 20, 20, 20, 25, 0 }), "weekday")
        assert_eq({ phrases.weekday(values.day), values.percent, values.weeks }, { 6, 20, 4 })
        refused(week({ 20, 20, 20, 20, 20, 25, 1 }), "weekday")
        refused(week({ 24, 20, 20, 20, 0, 25, 0 }), "weekday")
        refused(week({ 0, 0, 0, 0, 0, 25, 0 }), "weekday", { noun = "weekend" })
        holds(week({ 0, 0, 0, 0, 0, 25, 0 }), "weekday", { noun = "owl" })
        refused(week({ 0, 0, 0, 0, 0, 0, 0 }), "weekday")
        local snap = week({ 0, 0, 0, 0, 0, 25, 0 })
        snap.totals.recorded_days = 27
        refused(snap, "weekday")

        values = holds(week({ 20, 20, 20, 20, 20, 30, 30 }), "weekend")
        assert_eq(values, { is_weekend = true, more_s = 1800, less_s = 1200 })
        refused(week({ 20, 20, 20, 20, 20, 29, 30 }), "weekend")
        assert_eq(holds(week({ 30, 30, 30, 30, 30, 20, 20 }), "weekend").is_weekend, false)
        refused(week({ 20, 20, 20, 20, 20, 30, 30 }), "weekend", { noun = "weekend" })
        refused(week({ 2, 2, 2, 2, 2, 30, 30 }), "weekend")
        holds(week({ 3, 3, 3, 3, 3, 30, 30 }), "weekend")
        -- 2 and a half against 5 minutes would both be written "about 5 minutes".
        refused(week({ 2.5, 2.5, 2.5, 2.5, 2.5, 5, 5 }), "weekend")
    end
    -- The latest page and the earliest start.
    do
        local function sittings(hours, minutes)
            local snap = snapshot(40)
            for i, hour in ipairs(hours) do sit(snap, i, hour, minutes or 30) end
            return snap
        end
        -- An hour from 24 on is after midnight, on the same day as the evening before.
        local snap = sittings({ 20, 20, 24.7, 20, 20, 20, 20, 20, 20, 20 })
        assert_eq(holds(snap, "late"), { at = 72, day = snap.today - 2 })
        refused(sittings({ 20, 20, 24.7, 20, 20, 20, 20, 20, 20 }), "late")
        refused(sittings({ 20, 20, 21, 20, 20, 20, 20, 20, 20, 20 }, 59), "late")
        holds(sittings({ 20, 20, 21.5, 20, 20, 20, 20, 20, 20, 20 }), "late")
        -- Today's end isn't told, but if it is later, nothing is.
        sit(snap, 0, 24.7, 30)
        assert_eq(holds(snap, "late").day, snap.today - 2)
        sit(snap, 0, 24.8, 30)
        refused(snap, "late")
        -- Up late or up early?
        refused(sittings({ 20, 20, 24.7, 4.5, 20, 20, 20, 20, 20, 20 }), "late")

        snap = sittings({ 20, 6.2, 20, 7, 20, 20, 20, 20, 20, 20 })
        assert_eq(holds(snap, "early"), { at = 372, day = snap.today - 2 })
        sit(snap, 0, 6.2, 30)
        assert_eq(holds(snap, "early").day, snap.today - 2)
        sit(snap, 0, 6.1, 5)
        refused(snap, "early")
        refused(sittings({ 20, 9, 20, 20, 20, 20, 20, 20, 20, 20 }), "early")
        refused(sittings({ 20, 4.5, 20, 20, 20, 20, 20, 20, 20, 20 }), "early")
        refused(sittings({ 20, 6.2, 20, 24.7, 20, 20, 20, 20, 20, 20 }), "early")
    end
    -- Days of the last 30.
    do
        local function read(day_no, n, before)
            local snap = snapshot(day_no)
            for i = 1, n do snap.days[snap.today - i].reading = true end
            for i = 1, before or 0 do snap.days[snap.today - 30 - i].reading = true end
            return snap
        end
        assert_eq(holds(read(31, 10), "days30"), { n = 10 })
        refused(read(31, 9), "days30")
        refused(read(30, 10), "days30")
        assert_eq(holds(read(60, 10, 4), "days30"), { n = 10 })
        assert_eq(holds(read(61, 10, 4), "days30"), { n = 10, before = 4 })
        refused(read(61, 10), "days30", { adjective = "steady" })
        local snap = read(61, 10, 4)
        snap.days[snap.today - 20].recorded = false
        refused(snap, "days30")
    end
end

spec["on the page: words, looking up, pages again, a sleeping screen, chapter ends, languages"] = function()
    -- How many words.
    do
        local function words(units, lang)
            local snap = snapshot(2)
            snap.langs[lang or "en"] = { units = units }
            return snap
        end
        refused(words(19999), "words")
        assert_eq(holds(words(20000), "words"), { words = 20000, day = FIRST })
        assert_eq(holds(words(98999), "words").words, 98000)
        assert_eq(holds(words(1234567), "words").words, 1200000)
        -- Characters aren't words, and a language without a name isn't told.
        refused(words(90000, "zh"), "words")
        refused(words(90000, "none"), "words")
    end
    -- Looking up more or less.
    do
        local function looked(here, there, units, other)
            local snap = snapshot(10)
            add_book(snap, 1, { units = units or 20000, lookups = here })
            add_book(snap, 2, { units = other or 20000, lookups = there, last_day = snap.today - 3 })
            add_book(snap, 3, { units = 90000, lookups = 900, lang = "de", last_day = snap.today - 3 })
            return snap
        end
        assert_eq(holds(looked(24, 12), "lookups"), { title = "Made-up Book 1", here = 12, usual = 6 })
        holds(looked(18, 12), "lookups")
        refused(looked(17, 12), "lookups")
        holds(looked(8, 12), "lookups")
        refused(looked(9, 12), "lookups")
        refused(looked(24, 1), "lookups")
        refused(looked(1, 24), "lookups")
        refused(looked(24, 12, 19999), "lookups")
        refused(looked(24, 12, nil, 19999), "lookups")
        -- 1.6 against 1.0 looks up: 2 against 1. 2.4 against 1.55: both 2.
        refused(looked(48, 31, 200000, 200000), "lookups")
    end
    -- Pages read again.
    do
        local function again(k, n, units)
            local snap = snapshot(8)
            local entry = snap.days[snap.today - 2]
            entry.again, entry.pages, entry.units = k, n, units
            return snap
        end
        assert_eq(holds(again(3, 100, 20000), "again"), { k = 3, n = 100, one_in = 33 })
        refused(again(2.9, 100, 20000), "again")
        refused(again(3, 100, 19999), "again")
        refused(again(0, 0, 0), "again")
        -- "120 of the last 100 pages" can't be said.
        holds(again(50, 100, 20000), "again")
        refused(again(51, 100, 20000), "again")
    end
    -- The screen slept.
    do
        local snap = snapshot(8)
        snap.days[snap.today - 1].slept, snap.days[snap.today - 7].slept = 1, 1
        snap.days[snap.today].slept = 5
        refused(snap, "slept")
        snap.days[snap.today - 3].slept = 1
        assert_eq(holds(snap, "slept"), { n = 3 })
        snap.totals.recorded_days = 6
        refused(snap, "slept")
    end
    -- Stopping at a chapter's end.
    do
        assert_eq(holds(stops(10, 5), "stop"), { k = 10, n = 20 })
        refused(stops(9, 5), "stop")
        refused(stops(10, 5, 19), "stop")
        -- Short chapters: chance alone explains it.
        holds(stops(12, 20), "stop")
        refused(stops(12, 21), "stop")
        refused(stops(20, 0), "none")
        -- Not known, still going on, or today: not one of the 20.
        local snap = stops(10, 5)
        snap.sittings[1].at_chapter_end = nil
        refused(snap, "stop")
        snap = stops(10, 5)
        snap.sittings[20].open = true
        refused(snap, "stop")
        snap = stops(10, 5, 19)
        sit(snap, 0, 9, 20, { at_chapter_end = true })
        refused(snap, "stop")
        snap = stops(10, 5)
        snap.days[snap.today - 1].text_pages = 0
        refused(snap, "stop")
    end
    -- Two languages.
    do
        local function two(wpm, wpm2, change)
            local snap = snapshot(10)
            snap.langs = { en = { units = 30000, reading_days = 5 }, de = { units = 12000, reading_days = 3 },
                zh = { units = 90000, reading_days = 5 } }
            local speeds = { { lang = "en", wpm = wpm, low = wpm * 0.9, high = wpm * 1.1 },
                { lang = "de", wpm = wpm2, low = wpm2 * 0.9, high = wpm2 * 1.1 },
                { lang = "zh", wpm = 400, low = 390, high = 410 } }
            if change then change(snap, speeds) end
            return snap, { speeds = speeds }
        end
        local function check(fits, ...)
            local snap, extra = two(...)
            if fits then return holds(snap, "pace", extra) end
            refused(snap, "pace", extra)
        end
        assert_eq(check(true, 230, 200), { lang = "en", wpm = 230, lang2 = "de", wpm2 = 200 })
        assert_eq(check(true, 200, 250).lang, "de")
        check(false, 229, 200)
        check(false, 230, 200, function(snap) snap.langs.de.units = 9999 end)
        check(false, 230, 200, function(_, speeds) speeds[2].learning = true end)
        check(false, 230, 200, function(_, speeds) speeds[2].high = 300 end)
        -- A book that doesn't say its language.
        check(true, 230, 200, function(_, speeds) speeds[4] = { wpm = 500, low = 490, high = 510 } end)
        check(false, 230, 200, function(_, speeds) speeds[2].lang = nil end)
        refused(snapshot(10), "pace")
    end
end

-- { n, sum, sum of squares } of n differences, half of them `spread` above the mean, half below.
local function sums(n, mean, spread) return { n, n * mean, n * (mean * mean + spread * spread) } end

spec["how it goes: first pages, uncommon words, first days, letters, the battery"] = function()
    -- What a telling says, or false; the snapshot of a reader of English with these fields.
    local function check(row)
        local key, fields, want, extra = row[2], row[3], row[4], row[5]
        local snap = snapshot(40)
        snap.langs.en = { units = 90000 }
        for name, value in pairs(fields) do snap[name] = value end
        local tell = find(snap, key, extra)
        assert_eq(tell and tell.values or false, want)
    end
    -- Books of 9 days each, `more` times as much on the first two.
    local function begun(count, more, progress)
        local snap = snapshot(count * 9 + 20)
        for id = 1, count do
            add_book(snap, id, { first_seen_progress = progress or 0, first_day = FIRST + 9 * id })
            for i = 0, 6 do
                snap.days[FIRST + 9 * id + i].books = { [id] = { read_s = 900, units = i < 2 and 1000 * more or 1000 } }
            end
        end
        return { books = snap.books, days = snap.days }
    end
    -- The first book is the open one: its size, and those of the others.
    local function letters(...)
        local books = {}
        for id, sizes in ipairs({ ... }) do books[id] = { title = "Book " .. id, lang = "en", units = 9, pages = 9, read_s = 9,
            last_day = FIRST + 38, first_day = FIRST, sizes = sizes } end
        books[9] = { title = "Foreign", lang = "de", units = 9, pages = 9, read_s = 9, last_day = FIRST, first_day = FIRST,
            sizes = { { size = 40, pages = 90 } } }
        -- Begun later than it, while it was read.
        for id = 2, #books do books[id].first_day = FIRST + 5 end
        return { books = books }
    end
    local function for_good(fields)
        fields.books[1].first_day = FIRST + 9
        return fields
    end
    local function at(size, pages, other) return { { size = size, pages = pages or 90 }, other } end
    local open = { book_id = 1 }
    each_case({
        { "slower", "firstpages", { first_pages = sums(40, 0.1, 0.1) },
            { is_slower = true, percent = 11, n = 40, words = 1000 } },
        { "the later ones", "firstpages", { first_pages = sums(40, -0.1, 0.1) },
            { is_slower = false, percent = 11, n = 40, words = 1000 } },
        { "characters aren't words", "firstpages", { first_pages = sums(40, 0.1, 0.1), langs = { zh = { units = 9 } } },
            { is_slower = true, percent = 11, n = 40 } },
        { "too few", "firstpages", { first_pages = sums(19, 0.1, 0.01) }, false },
        { "too little", "firstpages", { first_pages = sums(400, 0.039, 0.01) }, false },
        { "maybe chance", "firstpages", { first_pages = sums(40, 0.1, 0.3) }, false },
        { "slower", "uncommon", { uncommon = sums(40, 0.05, 0.05) }, { percent = 5, n = 40 } },
        { "never faster", "uncommon", { uncommon = sums(40, -0.05, 0.05) }, false },
        { "more", "firstdays", begun(8, 2), { percent = 100, n = 8 } },
        { "too few books", "firstdays", begun(7, 2), false },
        { "less isn't told", "firstdays", begun(12, 0.5), false },
        { "begun elsewhere", "firstdays", begun(12, 2, 0.1), false },
        { "larger", "letters", letters(at(26), at(22), at(20), at(22)),
            { title = "Book 1", size = 26, most = 22, n = 3 }, open },
        { "a change for good", "letters", for_good(letters(at(26), at(22), at(20), at(22))), false, open },
        { "hardly larger", "letters", letters(at(24), at(22), at(20), at(22)), false, open },
        { "as another", "letters", letters(at(26), at(22), at(26), at(22)), false, open },
        { "two others", "letters", letters(at(26), at(22), at(20), at(22, 49)), false, open },
        { "no one size", "letters", letters(at(26, 79, { size = 22, pages = 21 }), at(22), at(20), at(22)), false, open },
        { "larger", "nightletters", { size_days = { 10, 6, 1 } }, { n = 10, k = 6, from = 18 } },
        { "too few days", "nightletters", { size_days = { 7, 7, 0 } }, false },
        { "not often", "nightletters", { size_days = { 10, 5, 0 } }, false },
        { "smaller too", "nightletters", { size_days = { 10, 8, 2 } }, false },
        { "2.5% an hour", "battery", { battery = { percent = 2.5, hours = 30.4 } },
            { read_s = 14400, used_h = 30, percent = 3 } },
    }, check)
end

spec["every telling has its phrases, and appears on its first day at the earliest"] = function()
    local entries = {}
    for _, entry in ipairs(phrases.list) do entries[entry.key] = entry end
    local count = 0
    for i, item in ipairs(tells.LIST) do
        count = count + 1
        assert_eq(entries["tell." .. item.key .. ".big"].day, item.day, item.key)
        assert_eq(entries["tell." .. item.key .. ".s1"].day, item.day, item.key)
        assert(i == 1 or item.tier >= tells.LIST[i - 1].tier, item.key .. " is out of order")
    end
    for key in pairs(entries) do
        local name = key:match("^tell%.(%w+)%.big$")
        if name then count = count - 1 end
    end
    assert_eq(count, 0)
end

-- Choosing ------------------------------------------------------------------------------

local function list_of(...)
    local list = {}
    for i, item in ipairs({ ... }) do
        list[i] = { id = item[1], key = item[1], tier = item[2], figure = item[3] or item[1], values = {} }
    end
    return list
end

spec["when one comes: one a day, a kind rests, nothing again within 14 days"] = function()
    -- One a day, and the same one all day.
    do
        local list = list_of({ "a", 3 }, { "b", 3 }, { "c", 3 })
        local told, before = nil, nil
        for day = 100, 160 do
            local tell, after = tells.pick(list, told, day, nil, C)
            for _ = 1, 3 do
                local again, same = tells.pick(list, after, day, nil, C)
                assert_eq(again.id, tell.id)
                assert_eq(same, after)
            end
            assert(tell.id ~= before, "the same on two days running")
            before, told = tell.id, after
        end
    end
    -- A second one for the day.
    do
        local list = list_of({ "a", 3 }, { "b", 3 }, { "same", 3, "a" })
        local tell, told = tells.pick(list, nil, 100, nil, C)
        assert_eq(tell.id, "b")
        local used = { b = true }
        local second, after = tells.second(list, told, 100, used, C)
        assert(second.id ~= "b")
        assert_eq({ after.id, after.seen[second.id] }, { "b", 100 })
        -- All day the same, and pick still gives the first.
        assert_eq(tells.pick(list, after, 100, nil, C).id, "b")
        local again, same = tells.second(list, after, 100, used, C)
        assert_eq({ again.id, same }, { second.id, after })
        -- Only a fresh one, and none whose figure is on the page.
        told = { day = 100, id = "b", seen = { b = 100, a = 87 } }
        assert_eq(tells.second(list_of({ "a", 3 }, { "b", 3 }), told, 100, used, C), nil)
        told.seen.a = 86
        assert_eq(tells.second(list_of({ "a", 3 }, { "b", 3 }), told, 100, used, C).id, "a")
        assert_eq(tells.second(list_of({ "a", 3 }, { "b", 3 }), told, 100, { a = true, b = true }, C), nil)
        assert_eq(told, { day = 100, id = "b", seen = { b = 100, a = 86 } })
    end
    -- A kind rests for four days while another holds, and never the same one two days running.
    do
        local list = { { id = "share:1", key = "share", tier = 2, figure = "share", values = {} },
            { id = "usual", key = "usual", tier = 3, figure = "usual", values = {} } }
        local seen = { ["share:2"] = 100 }
        assert_eq(tells.pick(list, { seen = seen }, 104, nil, C).id, "usual")
        assert_eq(tells.pick(list, { seen = seen }, 105, nil, C).id, "share:1")
        -- Nothing else holds.
        assert_eq(tells.pick({ list[1] }, { seen = seen }, 101, nil, C).id, "share:1")
        assert_eq(tells.pick({ list[2] }, { seen = { usual = 100 } }, 101, nil, C), nil)
        assert_eq(tells.pick({ list[2] }, { seen = { usual = 100 } }, 102, nil, C).id, "usual")
        -- Three of them are about the number of words. News doesn't wait for that.
        local words = { { id = "words", key = "words", tier = 3, figure = "words", values = {} }, list[2] }
        assert_eq(tells.pick(words, { seen = { classic = 100, usual = 90 } }, 104, nil, C).id, "usual")
        local tenth = { { id = "tenth:1", key = "tenth", tier = 1, figure = "place", values = {} }, list[2] }
        assert_eq(tells.pick(tenth, { seen = { ["half:1"] = 100 } }, 102, nil, C).id, "tenth:1")
    end
    -- Nothing again within 14 days while another holds.
    do
        local list = {}
        for i = 1, 20 do list[i] = { id = "t" .. i, key = "t" .. i, tier = 3, figure = "t" .. i, values = {} } end
        local told, shown = nil, {}
        for day = 1000, 1100 do
            local tell
            tell, told = tells.pick(list, told, day, nil, C)
            assert(not shown[tell.id] or day - shown[tell.id] >= 14, tell.id)
            shown[tell.id] = day
        end
        local count = 0
        for _ in pairs(shown) do count = count + 1 end
        assert_eq(count, 20)
    end
    -- News first, and what was never shown before what was.
    do
        local list = list_of({ "news", 1 }, { "rare", 2 }, { "a", 3 }, { "b", 3 })
        local tell, told = tells.pick(list, nil, 100, nil, C)
        assert_eq(tell.id, "news")
        tell, told = tells.pick(list, told, 101, nil, C)
        assert_eq(tell.id, "rare")
        -- 102 % 2 + 1 = 1
        tell, told = tells.pick(list, told, 102, nil, C)
        assert_eq(tell.id, "a")
        tell, told = tells.pick(list, told, 103, nil, C)
        assert_eq(tell.id, "b")
        -- None is fresh: the one shown longest ago.
        tell, told = tells.pick(list, told, 104, nil, C)
        assert_eq({ tell.id, told.seen.news }, { "news", 104 })
        -- After two weeks "a" may come again, but "new" never came.
        list = list_of({ "a", 3 }, { "new", 3 })
        assert_eq(tells.pick(list, { seen = { a = 100 } }, 114, nil, C).id, "new")
        assert_eq(tells.pick(list_of({ "a", 3 }, { "b", 3 }), { seen = { a = 100, b = 101 } }, 114, nil, C).id, "a")
    end
end

spec["a figure that is used elsewhere"] = function()
    local list = list_of({ "half", 1, "place" }, { "tenth", 1, "place" }, { "a", 3 })
    assert_eq(tells.pick(list, nil, 100, { place = true }, C).id, "a")
    local tell, told = tells.pick(list, nil, 100, { place = true, a = true }, C)
    assert_eq({ tell == nil, told }, { true, { seen = {} } })
    -- Shown today, but gone since: another one.
    assert_eq(tells.pick(list, { day = 100, id = "half", seen = { half = 100 } }, 100, { place = true }, C).id, "a")
end

return spec
