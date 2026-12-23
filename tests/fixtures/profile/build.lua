-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Builds the snapshots of these fixtures from a list of sittings, so that days,
books and totals add up. Shape: docs/contracts-profile.md, "The tally".

    build.fixture(day_no, changes) -> { snap, parts, live, kept, screens }
        the made-up reader below, as seen on that day. Day 1 is a Tuesday.
    build.snapshot(day_no, sittings, books, now_h) -> snap
]]

local build = {}

-- 24 November 2026.
local FIRST_DAY = 20781
local DAY_S = 86400
build.FIRST_DAY = FIRST_DAY

-- { day_no, hour, minute, minutes read, pages, ended at a chapter's end }
build.SITTINGS = {
    { 1, 20, 40, 19, 8 }, { 1, 21, 30, 22, 9, true },
    { 2, 21, 15, 34, 15 }, { 3, 21, 40, 28, 12, true }, { 5, 22, 5, 45, 20, true }, { 6, 21, 20, 58, 26, true },
    { 7, 22, 30, 12, 5 },
    { 9, 21, 50, 20, 9, true }, { 10, 21, 30, 45, 20, true }, { 12, 14, 10, 22, 10 }, { 12, 22, 0, 40, 18, true },
    { 13, 21, 40, 108, 49, true },
    { 15, 21, 10, 35, 16, true }, { 17, 22, 0, 41, 18 }, { 18, 21, 30, 22, 10, true }, { 20, 21, 45, 55, 25, true },
    { 21, 22, 10, 38, 17, true },
    { 23, 21, 25, 52, 23, true }, { 24, 12, 40, 12, 5 }, { 24, 22, 0, 29, 13, true }, { 25, 22, 15, 24, 11, true },
    { 26, 15, 0, 21, 9 }, { 26, 21, 30, 54, 24, true }, { 27, 21, 20, 66, 30, true }, { 28, 21, 55, 38, 17, true },
    { 29, 21, 30, 24, 11 },
}

local UNITS_PER_PAGE, PAGE_COUNT = 300, 760

local function band_of(hour)
    if hour < 4 or hour >= 21 then return "n" end
    return hour < 11 and "m" or hour < 18 and "d" or "e"
end

local function new_day()
    return { read_s = 0, pages = 0, units = 0, sittings = 0, reading = false, recorded = true,
        band_s = { m = 0, d = 0, e = 0, n = 0 }, again = 0, slept = 0, text_pages = 0, end_pages = 0 }
end

-- `books`: [id] = fields that the sittings don't give. A sitting may name its book.
function build.snapshot(day_no, sittings, books)
    local today = FIRST_DAY + day_no - 1
    local snap = { today = today, first_day = sittings[1] and FIRST_DAY or nil, day_no = sittings[1] and day_no or 0,
        days = {}, months = {}, sittings = {}, books = {}, langs = {}, promises = {},
        totals = { read_s = 0, pages = 0, units = 0, reading_days = 0, sittings = 0, books = 0, finished = 0,
            recorded_days = sittings[1] and day_no - 1 or 0 } }
    if not sittings[1] then return snap end
    for day = FIRST_DAY, today do snap.days[day] = new_day() end
    local book_days = {}
    for _, item in ipairs(sittings) do
        local n, hour, minute, minutes, pages, at_end = unpack(item, 1, 6)
        if n <= day_no then
            local id, day = item.book or 1, FIRST_DAY + n - 1
            local read_s, units = minutes * 60, pages * UNITS_PER_PAGE
            local start_ts = day * DAY_S + hour * 3600 + minute * 60
            snap.sittings[#snap.sittings + 1] = { start_ts = start_ts, utc_offset_min = 0, day = day, read_s = read_s,
                pages = pages, units = units, book_id = id, books = 1, at_chapter_end = at_end or false,
                end_ts = start_ts + read_s, gain = pages / PAGE_COUNT }
            local entry = snap.days[day]
            entry.band_s[band_of(hour)] = entry.band_s[band_of(hour)] + read_s
            entry.text_pages = entry.text_pages + pages
            entry.end_pages = entry.end_pages + (at_end and 1 or 0)
            entry.sittings, entry.reading = entry.sittings + 1, true
            local book = snap.books[id]
            if not book then
                book = { title = "Made-up Book " .. id, lang = "en", first_day = day, first_seen_day = day,
                    first_seen_ts = start_ts, first_seen_progress = 0, read_s = 0, pages = 0, units = 0,
                    reading_days = 0, lookups = 0, highlights = 0, notes = 0, furthest = 0,
                    file_mtime = start_ts - 3600, units_per_page = UNITS_PER_PAGE }
                snap.books[id] = book
                snap.totals.books = snap.totals.books + 1
            end
            book.last_day = day
            for _, sums in ipairs({ entry, book, snap.totals }) do
                sums.read_s, sums.pages, sums.units = sums.read_s + read_s, sums.pages + pages, sums.units + units
            end
            book.furthest = (book.pages - 1) / PAGE_COUNT
            if not book_days[id .. "/" .. day] then
                book_days[id .. "/" .. day] = true
                book.reading_days = book.reading_days + 1
            end
            snap.totals.sittings = snap.totals.sittings + 1
        end
    end
    for day, entry in pairs(snap.days) do
        local d = day - FIRST_DAY
        local month = d < 7 and "2026-11" or "2026-12"
        local sums = snap.months[month] or { read_s = 0, pages = 0, reading_days = 0 }
        snap.months[month] = sums
        sums.read_s, sums.pages = sums.read_s + entry.read_s, sums.pages + entry.pages
        if entry.reading then
            sums.reading_days = sums.reading_days + 1
            snap.totals.reading_days = snap.totals.reading_days + 1
        end
    end
    for id, fields in pairs(books or {}) do
        for name, value in pairs(fields) do snap.books[id][name] = value end
        if snap.books[id].finished_day then snap.totals.finished = snap.totals.finished + 1 end
    end
    snap.langs.en = { units = snap.totals.units, pages = snap.totals.pages, reading_days = snap.totals.reading_days }
    return snap
end

-- The open book: 38 chapters, 760 pages, the reader on the page after the last one read.
local CHAPTERS = { 13, 8, 16, 15, 24, 10, 16, 12, 10, 14, 24, 17, 18, 20, 16, 14, 33, 24, 18, 22, 27, 9, 17, 26, 17,
    16, 42, 37, 18, 16, 9, 17, 21, 40, 20, 19, 29, 36 }

function build.live(page)
    local before, chapter_no = 0, 1
    while CHAPTERS[chapter_no + 1] and before + CHAPTERS[chapter_no] < page do
        before = before + CHAPTERS[chapter_no]
        chapter_no = chapter_no + 1
    end
    local left = PAGE_COUNT - page + 1
    return { book_id = 1, page = page, page_count = PAGE_COUNT, chapter_pages = { unpack(CHAPTERS) },
        chapter_no = chapter_no, chapter_share = (page - 1 - before) / CHAPTERS[chapter_no], pages_left = left,
        screens_left = left, is_scrolling = false }
end

-- What finish.left gives: 130 seconds a page.
function build.left(live)
    return { left_s = 130 * live.screens_left, units_left = live.screens_left * UNITS_PER_PAGE,
        chapters_done = live.chapter_no - 1, chapters_left = #live.chapter_pages - live.chapter_no + 1 }
end

function build.fixture(day_no, changes)
    changes = changes or {}
    local snap = build.snapshot(day_no, changes.sittings or build.SITTINGS, changes.books)
    local live = changes.live
    if live == nil and snap.books[1] then live = build.live(snap.books[1].pages + 1) end
    local parts = { tells = {}, recording = true }
    for name, value in pairs(changes.parts or {}) do parts[name] = value end
    if parts.left == true then parts.left = build.left(live) end
    return { snap = snap, parts = parts, live = live or nil, kept = changes.kept or {}, screens = changes.screens }
end

return build
