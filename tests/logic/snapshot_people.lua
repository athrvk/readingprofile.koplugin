-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
A slow, plain snapshot builder for the checks on the made-up people, written
from docs/contracts-profile.md without looking at readingprofile_tally.lua. It is
the second opinion on the tally.

    local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")
    people.files()                     paths, or nil: skip the check
    people.read(path) -> history       { header, layouts, steps, rows = { { kind, row } ... } }, in order
                                       steps: tools/page_steps.lua
    b = people.builder(C)              b:add(kind, row)   b:snapshot(now_ts, offset_min)
    people.days(history, C, fn)        fn(snap, day_no) every morning at 4

    RP_PEOPLE_DIR   the folder with the people marked "tune"
    RP_PEOPLE_EXAM  set: people marked "test" too. Only to judge what is finished, never to tune
    RP_PEOPLE_PART         "2/6": only every sixth file, from the second
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local page_steps = require("tools.page_steps")

local people = {}

-- The names the profile adds. Once they are in the constants file, that file wins.
local NEW = {
    PROFILE_MIN_SITTING_S = 120, PROFILE_MIN_DAY_S = 120, PROFILE_SPEED_MIN_UNITS = 10000,
    PROFILE_SPEED_SPREAD = 0.35, FORM_MIN_DAYS = 14, FORM_MIN_READING_DAYS = 5, FORM_YOUNG_DAYS = 21,
    TYPE_MIN = 0.3, TYPE_LEAD = 0.15, TYPE_MIN_DAYS = 28, TYPE_MIN_READING_DAYS = 10, TYPE_HOLD_DAYS = 30,
}

function people.constants(more, override)
    local C = {}
    for name, value in pairs(constants.defaults) do C[name] = value end
    for _, list in ipairs({ NEW, more or {} }) do
        for name, value in pairs(list) do
            if C[name] == nil then C[name] = value end
        end
    end
    for name, value in pairs(override or {}) do C[name] = value end
    return C
end

function people.files()
    local dir = os.getenv("RP_PEOPLE_DIR")
    if not dir or dir == "" then return nil end
    local part, of = (os.getenv("RP_PEOPLE_PART") or ""):match("^(%d+)/(%d+)$")
    part, of = tonumber(part) or 1, tonumber(of) or 1
    local all, files = {}, {}
    local pipe = io.popen("ls '" .. dir .. "'")
    for name in pipe:lines() do
        if name:match("%.jsonl$") then all[#all + 1] = dir .. "/" .. name end
    end
    pipe:close()
    for i, path in ipairs(all) do
        if (i - part) % of == 0 then files[#files + 1] = path end
    end
    assert(#files > 0, "no people found")
    return files
end

local VIEW_FIELDS = { "id", "book_id", "layout_id", "start_ts", "utc_offset_min", "page", "page_count", "progress",
    "total_s", "awake_s", "asleep_s", "covered_s", "sleep_count", "longest_sleep_s", "idle_before_sleep_s",
    "awake_before_sleep_s", "entered_by", "left_by", "touched", "layout_changed", "counted", "words",
    "cjk_chars", "chapter_pages_left", "page_share" }

function people.read(path)
    local history = { rows = {}, layouts = {} }
    local books, events, views, coverage = {}, {}, {}, {}
    for line in io.lines(path) do
        local kind = line:match('"type":"([%w_]+)"')
        if kind == "header" then
            history.header = assert(jsonl.decode(line))
            assert(history.header.truth.set == "tune" or os.getenv("RP_PEOPLE_EXAM"), "only the people marked tune may be used here")
        elseif kind == "book" then
            books[#books + 1] = assert(jsonl.decode(line))
        elseif kind == "book_event" then
            events[#events + 1] = assert(jsonl.decode(line))
        elseif kind == "layout" then
            local layout = assert(jsonl.decode(line))
            history.layouts[layout.id] = layout
        elseif kind == "coverage" then
            coverage[#coverage + 1] = assert(jsonl.decode(line))
        elseif kind == "page_view" then
            local row, slim = assert(jsonl.decode(line)), {}
            for _, name in ipairs(VIEW_FIELDS) do slim[name] = row[name] end
            views[#views + 1] = slim
        end
    end
    table.sort(views, function(a, b) return a.id < b.id end)
    table.sort(events, function(a, b) return a.id < b.id end)
    table.sort(books, function(a, b) return a.id < b.id end)
    -- The total of a book is only known after counting it all: never use it.
    local rows, next_event = {}, 1
    for _, book in ipairs(books) do
        book.total_words = nil
        rows[#rows + 1] = { "book", book }
    end
    for _, row in ipairs(coverage) do rows[#rows + 1] = { "coverage", row } end
    for _, view in ipairs(views) do
        while events[next_event] and events[next_event].ts <= view.start_ts do
            rows[#rows + 1] = { "book_event", events[next_event] }
            next_event = next_event + 1
        end
        rows[#rows + 1] = { "page_view", view }
    end
    for i = next_event, #events do rows[#rows + 1] = { "book_event", events[i] } end
    history.rows, history.steps = rows, page_steps.of(views)
    return history
end

function people.day_of(ts, offset_min)
    return math.floor((ts + 60 * (offset_min or 0) - 14400) / 86400)
end

-- Is this place inside a stretch already read that goes on for a page and a half?
function people.seen(ranges, place, near)
    for _, range in ipairs(ranges) do
        if range[1] <= place and place <= range[2] - near + 1e-9 then return true end
    end
    return false
end

-- Adds a stretch and joins what touches it, or nearly does.
function people.cover(ranges, from, to, near)
    for i = #ranges, 1, -1 do
        local range = ranges[i]
        if range[1] <= to + near and range[2] >= from - near then
            from, to = math.min(from, range[1]), math.max(to, range[2])
            table.remove(ranges, i)
        end
    end
    ranges[#ranges + 1] = { from, to }
end

local Builder = {}
Builder.__index = Builder

function people.builder(C)
    return setmetatable({ C = C, days = {}, books = {}, langs = {}, sittings = {},
        totals = { read_s = 0, pages = 0, units = 0, reading_days = 0, sittings = 0, books = 0 } },
        Builder)
end

local function band_of(C, hour)
    if hour < 4 or hour >= C.BAND_NIGHT_H then return "n" end
    if hour < C.BAND_MIDDAY_H then return "m" end
    if hour < C.BAND_EVENING_H then return "d" end
    return "e"
end

function Builder:day(day)
    local entry = self.days[day]
    if not entry then
        entry = { read_s = 0, pages = 0, units = 0, sittings = 0, reading = false, recorded = true,
            band_s = { m = 0, d = 0, e = 0, n = 0 }, again = 0, slept = 0, text_pages = 0, end_pages = 0 }
        self.days[day] = entry
    end
    return entry
end

function Builder:add(kind, row)
    if kind == "book" then
        self.books[row.id] = { title = row.title, lang = row.text_language or row.language, read_s = 0, pages = 0,
            units = 0, reading_days = 0, first_seen_ts = row.first_seen_ts, file_mtime = row.file_mtime,
            first_seen_progress = row.first_seen_progress, furthest = 0, day_s = {}, ranges = {}, layouts = {} }
    elseif kind == "book_event" then
        local book = self.books[row.book_id]
        if not book then return end
        if row.kind == "status" and row.value ~= "complete" then
            book.finished_day = nil
        elseif row.kind == "status" and row.ts <= (book.first_seen_ts or -1) + 60 then
            book.was_complete = true
        elseif row.kind == "status" or row.kind == "end_reached" and (book.is_near and not book.was_complete
                or book.is_near_whole) then
            book.finished_day = book.finished_day or people.day_of(row.ts, row.utc_offset_min)
        end
    elseif kind == "page_view" then
        self:view(row)
    end
end

-- Is half of the way to `at` read?
local function is_half_read(ranges, from, at)
    local sum = 0
    for _, range in ipairs(ranges) do
        sum = sum + math.max(0, math.min(at, range[2]) - math.max(from, range[1]))
    end
    return sum >= (at - from) / 2 - 1e-6
end

function Builder:view(row)
    local C, book, previous = self.C, self.books[row.book_id], self.previous
    local offset = row.utc_offset_min or (previous and previous.utc_offset_min) or 0
    local day_no = people.day_of(row.start_ts, offset)
    self.first_day = self.first_day or day_no
    local day = self:day(day_no)
    local units = classify.units(row) or 0
    local read_s = math.min(math.max(0, (row.awake_s or 0) - (row.covered_s or 0)), C.PAUSE_CAP_MAX_S)
    local fastest_s = classify.fastest_s(row, C)
    local page = units > 0 and (row.entered_by == "forward" or row.entered_by == "open")
        and row.left_by == "forward" and read_s >= fastest_s

    -- Sittings, as classify.sittings.
    local sitting = self.sittings[#self.sittings]
    local away_s = previous and row.start_ts - (previous.start_ts + (previous.total_s or 0)) or 0
    if not sitting or self.slept or away_s > C.SITTING_GAP_S then
        sitting = { start_ts = row.start_ts, utc_offset_min = offset, day = day_no, read_s = 0, pages = 0,
            units = 0, by_book = {}, books = 0 }
        self.sittings[#self.sittings + 1] = sitting
    end
    self.slept = (row.covered_s or 0) > C.SITTING_GAP_S or (row.longest_sleep_s or 0) > C.SITTING_GAP_S
    self.previous = row
    local part = sitting.by_book[row.book_id]
    if not part then
        part = { read_s = 0, units = 0 }
        sitting.by_book[row.book_id] = part
        sitting.books = sitting.books + 1
    end
    sitting.read_s, part.read_s = sitting.read_s + read_s, part.read_s + read_s
    if not sitting.book_id or part.read_s > sitting.by_book[sitting.book_id].read_s then
        sitting.book_id = row.book_id
    end

    day.read_s = day.read_s + read_s
    local hour = (row.start_ts + 60 * offset) % 86400 / 3600
    local band = band_of(C, hour)
    day.band_s[band] = day.band_s[band] + read_s
    self.totals.read_s = self.totals.read_s + read_s
    if not day.reading and day.read_s >= C.PROFILE_MIN_DAY_S then
        day.reading = true
        self.totals.reading_days = self.totals.reading_days + 1
    end

    if not book.first_day then
        book.first_day = day_no
        self.totals.books = self.totals.books + 1
    end
    book.last_day = day_no
    book.read_s = book.read_s + read_s
    local before_s = book.day_s[day_no] or 0
    book.day_s[day_no] = before_s + read_s
    if before_s < C.PROFILE_MIN_DAY_S and before_s + read_s >= C.PROFILE_MIN_DAY_S then
        book.reading_days = book.reading_days + 1
    end

    local lang = self.langs[book.lang or ""] or { units = 0, pages = 0, reading_days = 0, day_s = {} }
    self.langs[book.lang or ""] = lang
    before_s = lang.day_s[day_no] or 0
    lang.day_s[day_no] = before_s + read_s
    if before_s < C.PROFILE_MIN_DAY_S and before_s + read_s >= C.PROFILE_MIN_DAY_S then
        lang.reading_days = lang.reading_days + 1
    end
    local layout_id = row.layout_id or 0
    local layout = book.layouts[layout_id] or { pages = 0, units = 0 }
    book.layouts[layout_id] = layout

    -- Pages read again, only two or more in a row.
    local near = row.page_count and 1.5 / row.page_count
    local in_pages = row.progress and row.page and near
        and math.abs(row.progress - (row.page - 1) / row.page_count) < 1e-6
    local again = units > 0 and in_pages and read_s >= fastest_s
        and people.seen(book.ranges, row.progress + 0.5 / row.page_count, near)
    if again then
        self.run = (self.run or 0) + 1
        if self.run == 2 then day.again = day.again + 2 elseif self.run > 2 then day.again = day.again + 1 end
    else
        self.run = 0
    end

    if (row.sleep_count or 0) >= 1 and (row.longest_sleep_s or 0) <= 30
        and (row.idle_before_sleep_s or 0) >= 60 and row.left_by == "forward" then
        day.slept = day.slept + 1
    end

    if page then
        for _, sum in ipairs({ day, sitting, book, self.totals }) do
            sum.pages, sum.units = sum.pages + 1, sum.units + units
        end
        part.units = part.units + units
        if row.progress then
            book.furthest = math.max(book.furthest, row.progress)
            if near then people.cover(book.ranges, row.progress, row.progress + 1 / row.page_count, near) end
            local near_end = near and math.min(0.9, 1 - 2 / row.page_count)
            if near and row.progress >= near_end - 1e-9 then
                book.is_near = book.is_near or is_half_read(book.ranges, book.first_seen_progress or 0, near_end)
                book.is_near_whole = book.is_near_whole or is_half_read(book.ranges, 0, near_end)
            end
        end
        layout.pages, layout.units = layout.pages + 1, layout.units + units
        lang.units, lang.pages = lang.units + units, lang.pages + 1
    end
    book.layout_pages = layout.pages
    book.units_per_page = layout.pages > 0 and layout.units / layout.pages or nil
end

-- The tables in it are the builder's own: use them before the next add().
function Builder:snapshot(now_ts, offset_min)
    local today = people.day_of(now_ts, offset_min)
    local counting = {}
    for i = #self.sittings, 1, -1 do
        local sitting = self.sittings[i]
        if sitting.day < today - 100 then break end
        if sitting.read_s >= self.C.PROFILE_MIN_SITTING_S then table.insert(counting, sitting) end
    end
    local sittings = {}
    for i = #counting, 1, -1 do sittings[#sittings + 1] = counting[i] end
    return { today = today, first_day = self.first_day or today, day_no = today - (self.first_day or today) + 1,
        days = self.days, months = {}, sittings = sittings, books = self.books, langs = self.langs,
        totals = self.totals, promises = {} }
end

-- Every morning at 4, from the second day to the day after the last.
function people.days(history, C, fn)
    local b, today = people.builder(C), nil
    local function mornings(day)
        while today and today < day do
            today = today + 1
            fn(b:snapshot(today * 86400 + 14400, 0), today - b.first_day + 1, b)
        end
        today = math.max(today or day, day)
    end
    for _, item in ipairs(history.rows) do
        local kind, row = item[1], item[2]
        if kind == "page_view" then mornings(people.day_of(row.start_ts, row.utc_offset_min)) end
        b:add(kind, row)
    end
    if today then mornings(today + 1) end
    return b
end

-- Traits of the people behind a file.
function people.traits(history)
    local all = assert(loadfile(TEST_ROOT .. "/tools/people.lua"))().people
    local found = {}
    for _, who in ipairs(history.header.truth.people) do
        for _, person in ipairs(all) do
            if person.id == who.id then found[#found + 1] = person end
        end
    end
    return found
end

if ... == "builder" then return people end

local BANDS = { BAND_MIDDAY_H = 11, BAND_EVENING_H = 18, BAND_NIGHT_H = 21 }

-- Every difference in what both builders say, as text.
local function differences(ours, theirs, fields, where, found)
    for _, name in ipairs(fields) do
        local a, b = ours[name], theirs and theirs[name]
        local same = a == b or type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-6 * math.max(1, a)
        if type(a) == "table" and type(b) == "table" then
            same = true
            for key, value in pairs(a) do same = same and math.abs(value - (b[key] or 0)) < 0.01 end
        end
        if not same then
            found[#found + 1] = string.format("%s.%s: %s here, %s in the tally", where, name, tostring(a), tostring(b))
        end
    end
end

return {
    ["the builder against the tally"] = function()
        local files = people.files()
        if not files then return end
        local tally = require("readingprofile_tally")
        local C = people.constants(BANDS)
        for _, path in ipairs(files) do
            local history, found = people.read(path), {}
            local b, t = people.builder(C), tally.new(nil, C)
            for _, item in ipairs(history.rows) do
                b:add(item[1], item[2])
                t:add(item[1], item[2])
            end
            local last = b.previous
            local now_ts = last.start_ts + last.total_s
            local ours, theirs = b:snapshot(now_ts, last.utc_offset_min), t:snapshot(now_ts, last.utc_offset_min)
            differences(ours, theirs, { "today", "first_day", "day_no" }, "snap", found)
            differences(ours.totals, theirs.totals, { "read_s", "pages", "units", "reading_days", "books" }, "totals",
                found)
            for day, entry in pairs(ours.days) do
                if day > ours.today - 400 then
                    differences(entry, theirs.days[day], { "read_s", "pages", "units", "reading", "recorded",
                        "band_s", "again", "slept" }, "day " .. day, found)
                end
            end
            differences({ n = #ours.sittings }, { n = #theirs.sittings }, { "n" }, "sittings", found)
            for i, sitting in ipairs(ours.sittings) do
                differences(sitting, theirs.sittings[i], { "start_ts", "day", "read_s", "pages", "units", "book_id",
                    "books" }, "sitting " .. i, found)
            end
            for id, book in pairs(ours.books) do
                if book.first_day then
                    differences(book, theirs.books[id], { "lang", "first_day", "last_day", "read_s", "pages", "units",
                        "reading_days", "finished_day", "furthest", "first_seen_progress", "units_per_page",
                        "layout_pages" }, "book " .. id, found)
                end
            end
            for lang, sums in pairs(ours.langs) do
                differences(sums, theirs.langs[lang], { "units", "pages", "reading_days" }, "lang " .. lang, found)
            end
            print(string.format("TALLY %s %d differences", history.header.truth.reader, #found))
            for i = 1, math.min(6, #found) do print("TALLY    " .. found[i]) end
        end
    end,
    ["the builder against plain sums"] = function()
        local files = people.files()
        if not files then return end
        local C = people.constants(BANDS)
        for _, path in ipairs(files) do
            local history = people.read(path)
            local b, read_s, views = people.builder(C), 0, {}
            for _, item in ipairs(history.rows) do
                b:add(item[1], item[2])
                if item[1] == "page_view" then
                    views[#views + 1] = item[2]
                    read_s = read_s + math.min(300, math.max(0, item[2].awake_s - item[2].covered_s))
                end
            end
            local days_s, bands_s = 0, 0
            for _, day in pairs(b.days) do
                days_s = days_s + day.read_s
                bands_s = bands_s + day.band_s.m + day.band_s.d + day.band_s.e + day.band_s.n
            end
            assert_near(b.totals.read_s, read_s, 0.01, path)
            assert_near(days_s, read_s, 0.01, path)
            assert_near(bands_s, read_s, 0.01, path)
            assert_eq(#b.sittings, #classify.sittings(views, nil, C), path)
        end
    end,
}
