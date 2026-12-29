-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The running sums behind the profile page. The page never reads the history: this
module is fed one row at a time and keeps what the page needs.
Pure: no KOReader imports, no clock.

    t, discarded = tally.new(state, C)
    t:add(table_name, row)          a row as it is in the history, with its id
    t:forget_book(book_id)          empties everything: feed the history again
    t:upto() -> { page_view = id, book_event = id, ... }     0 = nothing yet
    t:state() -> table              JSON-safe
    t:snapshot(now_ts, utc_offset_min) -> snap

The words (day, page read, sitting, promise ...) and the snapshot are defined in
docs/contracts-profile.md. Each table's rows come by id; a row fed twice counts
once. The `book` rows come first: when a day is folded, its reading time goes to
the language that is known by then. Other tables may be mixed in any way. A prediction comes before its page view,
or right after it, as it does when the page was left before it was drawn.

How it is kept. A saved row can't be asked again, so the state holds plain parts
and `snapshot` works out the rest: languages, parts of the day, months.

    days      one entry per day with a page view: DAY_SUMS, reading time by hour
              and by book, and its sittings
    old       what is left of days that were folded
    books     BOOK_SUMS, facts from the other tables, pages by layout
    sitting   the one that is still going on; it joins its day when it ends
    last      what the next view has to know about the one before it
    power     the battery since it was last looked at, from the events alone: catching
              up feeds them all before the first page view

Order: `book`, `coverage` and `toc_snapshot` rows come before the page views that follow them. The
events of books and readers may come at any time. `layout` rows, too; until theirs has
come, pages have no letter size.

Times are whole milliseconds here, so that a sum doesn't depend on the order.

To add a sum: name it in DAY_SUMS or BOOK_SUMS, count it in rows.page_view, hand
it out in day_out or books_out, and raise VERSION: an older state is then thrown
away and the history is fed again.

Days are folded by number, not by date: the oldest entry goes when there are more
than the page can show. A clock that was wrong once can't fold the real days.
]]

local backmatter = require("readingprofile_backmatter")
local classify = require("readingprofile_classify")
local compare = require("readingprofile_compare")
local constants = require("readingprofile_constants")
local heartbeat = require("readingprofile_heartbeat")

local tally = { NAME = "profile", VERSION = "profile-9" }

local Tally = {}
Tally.__index = Tally

local DAY_S = 86400
-- A day begins at 4 am.
local DAY_START_S = 4 * 3600
-- Moments after the year 2240, and pages with more units than this, are nonsense.
local LAST_TS, MOST_UNITS = 2 ^ 33, 1e6
-- 1 January 2026. No reader had this plugin before, so an earlier view has a wrong
-- clock. Once there is a later one it doesn't make day 1, and its day isn't one of
-- the reading days in `totals`, nor listed.
local PROFILE_FIRST_TS = 1767225600
-- Larger ids aren't written as plain digits.
local MOST_ID = 1e14 - 1
-- The screen slept on a page: a short sleep after a while without a touch.
local SHORT_SLEEP_S, LONG_IDLE_S = 30, 60
-- A book marked as finished this soon was already finished when it was first opened.
local FIRST_SIGHT_S = 60
-- Chapter lists of a book that wait for the page view they were written in, and how long
-- after its end one may be written.
local MOST_CONTENTS, CONTENTS_LATE_S = 8, 5

local DAY_SUMS = { "ms", "pages", "units", "sittings", "again", "slept", "text_pages", "end_pages" }
local BOOK_SUMS = { "ms", "pages", "units" }

-- Lines that name a time; `true`: in minutes from then, else as a clock time.
local PROMISED_MINUTES = { ends_at = false, long_ends_at = false, left = true, long_left = true, short = true }
-- Read ranges kept per book, and the gap between two that still joins them, in pages.
local MOST_RANGES, JOIN_PAGES = 150, 1.5
-- Places in a book are whole ten-millionths in the ranges, for the same reason as
-- the milliseconds. Closer than SAME_PLACE of them is the same place.
local WHOLE, SAME_PLACE = 1e7, 10

local function place(fraction)
    return math.floor(math.min(1, fraction) * WHOLE + 0.5)
end

-- Title page, dedication and contents may be "chapters" too: the first one ends after so many units.
local FRONT_UNITS = 500

-- The start of a book is slow by itself.
local OPENING_UNITS = 3000
-- Letters are larger or smaller from this difference in size on.
local SIZE_STEP = 0.5
-- Books whose pace is kept. One that comes back later is learned again.
local MOST_AT_HAND = 8
-- Books whose heartbeat is kept, those read last. Of one that comes back later, what was read
-- before stays unknown.
local MOST_BEATS = 24
-- After waking, the battery is looked at once the page is drawn: not sooner than this, nor
-- later than that. Awake for longer than half a day without a sleep: the clock was set.
local PAINT_S, LOOK_S, LONGEST_AWAKE_S = 5, 60, 12 * 3600

local LOOKUPS = { dictionary = true, wikipedia = true, translate = true }
-- Books that don't say their language.
local NO_LANGUAGE = "none"

-- Values -----------------------------------------------------------------------

local function number(value, low, high)
    if type(value) == "number" and value >= low and value <= high then return value end
    return nil
end

local function amount(value)
    return type(value) == "number" and value > -math.huge and value < math.huge and math.max(0, value) or nil
end

local function id_of(value)
    return number(value, 1, MOST_ID) and value % 1 == 0 and value or nil
end

local function text(value)
    return type(value) == "string" and value or nil
end

local function zeros(names)
    local sums = {}
    for _, name in ipairs(names) do sums[name] = 0 end
    return sums
end

local function plus(sums, name, value)
    sums[name] = (sums[name] or 0) + value
end

local function sorted_days(days)
    local list = {}
    for key in pairs(days) do list[#list + 1] = tonumber(key) end
    table.sort(list)
    return list
end

-- The calendar ------------------------------------------------------------------

-- Seconds of local time.
local function local_s(ts, offset)
    return ts + 60 * (number(offset, -1440, 1440) or 0)
end

local function day_of(ts, offset)
    return math.floor((local_s(ts, offset) - DAY_START_S) / DAY_S)
end

-- "2026-12" of a day number, by the calendar of 400 years with March first.
local function month_of(day)
    local z = day + 719468
    local era = math.floor(z / 146097)
    local of_era = z - era * 146097
    local year = math.floor((of_era - math.floor(of_era / 1460) + math.floor(of_era / 36524)
        - math.floor(of_era / 146096)) / 365)
    local of_year = of_era - (365 * year + math.floor(year / 4) - math.floor(year / 100))
    local from_march = math.floor((5 * of_year + 2) / 153)
    local month = from_march < 10 and from_march + 3 or from_march - 9
    return string.format("%04d-%02d", year + era * 400 + (month <= 2 and 1 or 0), month)
end

-- 1 = Monday.
local function weekday_of(day)
    return (day + 3) % 7 + 1
end

-- The shape of a state ------------------------------------------------------------

-- "number", "text" and "yes" are values, with "?" they may be missing.
-- { map = shape }: any string keys; `whole` = they are whole numbers.
-- { list = shape, least = n }. Anything else: a table with these fields, none of them
-- called map, list or optional.
local function sums_shape(names, more)
    for _, name in ipairs(names) do more[name] = "number" end
    return more
end

local PROMISE = { view = "number?", book = "text", target = "text", end_ts = "number", left = "number" }
local SITTING = { list = "number", least = 11 }

local SHAPE = {
    at_hand = { whole = true, map = { view = "number", pace = { optional = true, list = "number", least = 4 } } },
    beats = { whole = true, map = { view = "number", pages = "number", ms = { list = "number", least = heartbeat.PARTS },
        units = { list = "number", least = heartbeat.PARTS }, now = { optional = true, list = "number", least = 4 },
        best = { optional = true, list = "number", least = 3 } } },
    size_day = { optional = true, day = "number", books = { whole = true, map = { list = "number", least = 4 } } },
    layout_sizes = { whole = true, map = "number" }, size_days = { list = "number", least = 3 },
    first_pages = { optional = true, list = "number", least = 3 },
    uncommon = { optional = true, list = "number", least = 3 },
    looks = { optional = true, list = "number", least = 8 },
    power = { optional = true, level = "number?", since = "number", looked = "number?", awake_s = "number",
        asleep_s = "number", has_woken = "yes?", is_whole = "yes?", is_charging = "yes?" },
    upto = { page_view = "number", book_event = "number", reader_event = "number", prediction = "number",
        coverage = "number", toc_snapshot = "number", layout = "number" },
    first_day = "number?", is_early = "yes?", latest_day = "number?",
    days = { whole = true, map = sums_shape(DAY_SUMS, { hours = { map = "number", whole = true },
        books = { whole = true, map = { list = "number", least = 3 } }, ended = { list = SITTING } }) },
    old = { reading_days = "number", early_days = "number", months = { map = { list = "number", least = 3 } },
        langs = { map = "number" }, longest = { list = "number" } },
    totals = { ms = "number", pages = "number", units = "number", sittings = "number" },
    weekdays = { list = "number", least = 7 }, hours = { list = "number", least = 24 },
    books = { whole = true, map = sums_shape(BOOK_SUMS, { title = "text?", lang = "text?",
        first_day = "number?", is_early = "yes?",
        last_day = "number?", first_sitting_day = "number?", highlights = "number?", notes = "number?",
        lookups = "number?", folded_days = "number?", furthest = "number?", half_day = "number?",
        tenth_day = "number?", near_end_ts = "number?", whole_ts = "number?", complete_day = "number?",
        was_complete = "yes?",
        chapter_ends = "number?", first_chapter = { optional = true, list = "number", least = 2 },
        story_end = "number?", text = { optional = true, list = "number", least = 5 }, sizes = { optional = true, map = "number" },
        contents = { optional = true, list = { ts = "number", page = "number", count = "number?" } },
        ends = { list = { list = "number", least = 2 } }, ranges = { list = { list = "number", least = 2 } },
        first_seen_ts = "number?", first_seen_day = "number?", first_seen_progress = "number?",
        file_mtime = "number?", part = "number?", layout = "text?", layouts = { map = { list = "number", least = 2 } } }) },
    sitting = { optional = true, view = "number", start_ts = "number", offset = "number", day = "number",
        ms = "number", pages = "number", units = "number", books = { whole = true, map = { list = "number",
            least = 3 } },
        end_ts = "number", at_end = "number?", knows_end = "yes?", targets = { map = "yes" },
        book = "text", course = sums_shape(compare.COURSE, {}), is_opening = "yes?" },
    last = { optional = true, id = "number", book = "text", is_fine = "yes?", read_end = "yes?", start_ts = "number",
        total_s = "number", longest_sleep_s = "number", covered_s = "number" },
    run = { optional = true, book = "text", day = "number?" },
    pending = { list = PROMISE }, promises = { list = PROMISE },
    scored = { list = { list = "number", least = 2 } },
    off_since = "number?", off_ts = "number?", off = { list = { list = "number", least = 4 } },
}

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local FITS = {
    ["number"] = finite,
    ["text"] = text,
    ["yes"] = function(value) return value == true end,
}
for _, name in ipairs({ "number", "text", "yes" }) do
    local fits = FITS[name]
    FITS[name .. "?"] = function(value) return value == nil or fits(value) end
end

-- A copy of `value` if it has this shape. The second result is false if it doesn't.
local function fit(value, shape)
    if type(shape) == "string" then
        if FITS[shape](value) then return value, true end
        return nil, false
    end
    if value == nil then return nil, shape.optional == true end
    if type(value) ~= "table" then return nil, false end
    local copy = {}
    if shape.list or shape.map then
        local count = 0
        for key, item in pairs(value) do
            count = count + 1
            if type(key) ~= (shape.list and "number" or "string") then return nil, false end
            if shape.whole and not tostring(tonumber(key)):match("^%-?%d+$") then return nil, false end
            local good, fits = fit(item, shape.list or shape.map)
            if not fits then return nil, false end
            copy[key] = good
        end
        if shape.list and (count ~= #copy or count < (shape.least or 0)) then return nil, false end
        return copy, true
    end
    for name, inner in pairs(shape) do
        if name ~= "optional" then
            local good, fits = fit(value[name], inner)
            if not fits then return nil, false end
            copy[name] = good
        end
    end
    return copy, true
end

local function empty()
    local s = { upto = zeros({ "page_view", "book_event", "reader_event", "prediction", "coverage",
            "toc_snapshot", "layout" }),
        at_hand = {}, beats = {}, layout_sizes = {}, size_days = { 0, 0, 0 }, days = {}, old = { reading_days = 0, early_days = 0, months = {}, langs = {}, longest = {} },
        totals = zeros({ "ms", "pages", "units", "sittings" }), weekdays = {}, hours = {}, books = {},
        pending = {}, promises = {}, scored = {}, off = {} }
    for i = 1, 7 do s.weekdays[i] = 0 end
    for i = 1, 24 do s.hours[i] = 0 end
    return s
end

-- Whether the parts belong together.
local function is_sound(s)
    if (s.sitting == nil) ~= (s.last == nil) then return false end
    for key in pairs(s.sitting and s.sitting.books or {}) do
        if not s.books[key] or not s.books[key].first_day then return false end
    end
    return true
end

function tally.new(state, C)
    local s, fits
    if type(state) == "table" and state.model_version == tally.VERSION then
        s, fits = fit(state, SHAPE)
        fits = fits and is_sound(s)
    end
    local self = setmetatable({ C = C or constants.defaults, s = fits and s or empty() }, Tally)
    return self, state ~= nil and not fits
end

function Tally:state()
    local copy = fit(self.s, SHAPE)
    copy.model_version = tally.VERSION
    return copy
end

function Tally:upto()
    local copy = {}
    for name, id in pairs(self.s.upto) do copy[name] = id end
    return copy
end

-- Its pages are part of days, sittings and hours that can't be taken apart.
function Tally:forget_book()
    self.s = empty()
end

local function is_early(day)
    return day < day_of(PROFILE_FIRST_TS)
end

-- Notes the first day of a book, or of everything: the lowest, as the clock may have
-- been ahead on the first page.
local function note_first(sums, day, start_ts)
    local early = start_ts < PROFILE_FIRST_TS or nil
    if not sums.first_day or sums.is_early and not early or sums.is_early == early and day < sums.first_day then
        sums.first_day, sums.is_early = day, early
    end
end

-- Days and books ------------------------------------------------------------------

function Tally:day(day)
    local key = tostring(day)
    local entry = self.s.days[key]
    if not entry then
        entry = zeros(DAY_SUMS)
        entry.hours, entry.books, entry.ended = {}, {}, {}
        self.s.days[key] = entry
        self.has_new_day = true
    end
    return entry
end

function Tally:book(book_id)
    local key = tostring(book_id)
    local book = self.s.books[key]
    if not book then
        book = zeros(BOOK_SUMS)
        book.layouts, book.ranges, book.ends = {}, {}, {}
        self.s.books[key] = book
    end
    return book, key
end

-- How the text of a book is written, for readingprofile_fit: pages, units, sentences, and of the pages
-- of which they are known, words and uncommon words. A language may have no list of common ones.
local function note_text(book, row, units)
    local sentences, uncommon = amount(row.sentences), amount(row.uncommon_words)
    if not sentences then return end
    local sums = book.text or { 0, 0, 0, 0, 0 }
    book.text = { sums[1] + 1, sums[2] + units, sums[3] + sentences,
        sums[4] + (uncommon and amount(row.words) or 0), sums[5] + (uncommon or 0) }
end

function Tally:is_reading_day(ms)
    return ms >= self.C.PROFILE_MIN_DAY_S * 1000
end

-- Calls count_lang(lang) and count_book(key) for those that had a reading day.
function Tally:reading_days_in(entry, count_lang, count_book)
    local by_lang = {}
    for key, sums in pairs(entry.books) do
        local book = self.s.books[key]
        plus(by_lang, book and book.lang or NO_LANGUAGE, sums[1])
        if book and self:is_reading_day(sums[1]) then count_book(key) end
    end
    for lang, ms in pairs(by_lang) do
        if self:is_reading_day(ms) then count_lang(lang) end
    end
end

local function add_to_month(months, day, entry, is_reading_day)
    local name = month_of(day)
    local month = months[name] or { 0, 0, 0 }
    months[name] = { month[1] + entry.ms, month[2] + entry.pages, month[3] + (is_reading_day and 1 or 0) }
end

function Tally:fold(day)
    local s = self.s
    local key = tostring(day)
    local entry = s.days[key]
    local is_reading_day = self:is_reading_day(entry.ms)
    add_to_month(s.old.months, day, entry, is_reading_day)
    if is_reading_day then plus(s.old, is_early(day) and "early_days" or "reading_days", 1) end
    if entry.ms > (s.old.longest[2] or 0) then s.old.longest = { day, entry.ms, entry.pages } end
    self:reading_days_in(entry, function(lang) plus(s.old.langs, lang, 1) end,
        function(book) plus(s.books[book], "folded_days", 1) end)
    s.days[key] = nil
end

-- Among the newest n + 1 entries are all days from the last n days, whatever the date.
function Tally:tidy()
    if not self.has_new_day then return end
    self.has_new_day = false
    local list = sorted_days(self.s.days)
    for i = 1, #list - self.C.PROFILE_KEEP_SITTINGS_DAYS - 1 do self.s.days[tostring(list[i])].ended = {} end
    for i = 1, #list - self.C.PROFILE_KEEP_DAYS - 1 do self:fold(list[i]) end
end

-- Sittings ------------------------------------------------------------------------

function Tally:counts(sitting)
    return sitting ~= nil and sitting.ms >= self.C.PROFILE_MIN_SITTING_S * 1000
end

-- { first view, start, offset, day, ms, pages, units, book, books, end, gain, 1 | 0 | nothing }
-- `book` has most of the time; a tie goes to the earlier one.
local function sitting_list(sitting)
    local main
    local count = 0
    for key, sums in pairs(sitting.books) do
        local best = sitting.books[main]
        count = count + 1
        if not best or sums[1] > best[1] or sums[1] == best[1] and sums[2] < best[2] then main = key end
    end
    -- The clock may have been set back on the way.
    local end_ts = math.max(sitting.start_ts, sitting.end_ts)
    return { sitting.view, sitting.start_ts, sitting.offset, sitting.day, sitting.ms, sitting.pages,
        sitting.units, tonumber(main), count, end_ts, math.min(WHOLE, sitting.books[main][3]),
            sitting.at_end }
end

-- Calls visit(key) for each book this sitting counts for.
function Tally:first_sittings(sitting, visit)
    for key, sums in pairs(sitting.books) do
        if sums[1] >= self.C.PROFILE_MIN_SITTING_S * 1000 and not self.s.books[key].first_sitting_day then
            visit(key)
        end
    end
end

function Tally:end_sitting()
    local s = self.s
    local sitting = s.sitting
    s.sitting = nil
    if not self:counts(sitting) then return end
    local first, uncommon = compare.first_pages(sitting.course), compare.uncommon(sitting.course)
    if first then s.first_pages = compare.add(s.first_pages, first) end
    if uncommon then s.uncommon = compare.add(s.uncommon, uncommon) end
    local entry = self:day(sitting.day)
    plus(entry, "sittings", 1)
    plus(s.totals, "sittings", 1)
    entry.ended[#entry.ended + 1] = sitting_list(sitting)
    self:first_sittings(sitting, function(key) s.books[key].first_sitting_day = sitting.day end)
end

-- How it was read -----------------------------------------------------------------------

-- What is only kept for the `most` books read last. The one not read for longest goes first.
local function own_entry(entries, key, id, most, new)
    local own = entries[key]
    if not own then
        local count, oldest = 0, nil
        for other, entry in pairs(entries) do
            count = count + 1
            if not oldest or entry.view < entries[oldest].view then oldest = other end
        end
        if count >= most then entries[oldest] = nil end
        own = new()
        entries[key] = own
    end
    own.view = id
    return own
end

function Tally:hand(key, id)
    return own_entry(self.s.at_hand, key, id, MOST_AT_HAND, function() return {} end)
end

-- Along the book. Not the time of a page on which somebody was away, or that turned by itself.
function Tally:note_beat(row, key, id, from, to, ms, page_s, units)
    local C, pace = self.C, self.s.at_hand[key].pace
    local beat = own_entry(self.s.beats, key, id, MOST_BEATS, heartbeat.new)
    local seconds = page_s - C.TURN_COST_S
    heartbeat.add_to_sitting(beat, self.s.sitting.view, from, to, ms, 3 * (to - from))
    if seconds <= 0 or page_s > C.PAUSE_CAP_MAX_S or (amount(row.sleep_count) or 0) > 0 or row.touched == 0
            or row.layout_changed == 1 then return end
    local times = pace and pace[2] >= OPENING_UNITS and seconds / units / (pace[1] / pace[2]) or 1
    if times > C.BEAT_FAR_OFF or times < 1 / C.BEAT_FAR_OFF then return end
    heartbeat.add(beat, from, to, math.floor(seconds * 1000 + 0.5), units)
end

-- For the pace within a sitting. Pages with a menu, a word looked up or a sleep on them
-- are left out, and those read before: compare them, and it is not the text that is slow.
function Tally:note_pace(row, own, key, page_s, units, is_first, is_new)
    local sitting = self.s.sitting
    local seconds = page_s - self.C.TURN_COST_S
    if seconds <= 0 or seconds > self.C.PAUSE_CAP_MAX_S then
        sitting.course.at = sitting.course.at + units
        return
    end
    own.pace = compare.page(sitting.course, own.pace, { s = seconds, units = units,
        uncommon = amount(row.uncommon_words),
        is_clean = is_new and not is_first and not sitting.is_opening and sitting.book == key
            and (amount(row.covered_s) or 0) == 0 and (amount(row.sleep_count) or 0) == 0
            and row.touched ~= 0 and row.layout_changed ~= 1 })
end

-- Days on which a book was read before the evening and in it: all, those with larger
-- letters in the evening, those with smaller ones.
local function end_size_day(s)
    local larger, smaller, both = false, false, false
    for _, sums in pairs(s.size_day.books) do
        if sums[1] > 0 and sums[3] > 0 then
            local more = sums[4] / sums[3] - sums[2] / sums[1]
            both, larger, smaller = true, larger or more >= SIZE_STEP, smaller or more <= -SIZE_STEP
        end
    end
    s.size_day = nil
    if not both then return end
    s.size_days[1] = s.size_days[1] + 1
    if larger and not smaller then s.size_days[2] = s.size_days[2] + 1 end
    if smaller then s.size_days[3] = s.size_days[3] + 1 end
end

function Tally:note_size(row, book, key, day, hour)
    local s = self.s
    local size = s.layout_sizes[tostring(id_of(row.layout_id) or 0)]
    if not size then return end
    book.sizes = book.sizes or {}
    plus(book.sizes, tostring(size), 1)
    if s.size_day and s.size_day.day ~= day then end_size_day(s) end
    s.size_day = s.size_day or { day = day, books = {} }
    local sums = s.size_day.books[key] or { 0, 0, 0, 0 }
    s.size_day.books[key] = sums
    local at = (hour >= self.C.BAND_EVENING_H or hour < self.C.BAND_MORNING_H) and 3 or 1
    sums[at], sums[at + 1] = sums[at] + 1, sums[at + 1] + size
end

local MOST_LAYOUTS = 8

-- Of too many layouts the one with the fewest pages read goes, but not the last nor the new one.
local function forget_layouts(book, new_key)
    local count, least = 0, nil
    for key, layout in pairs(book.layouts) do
        count = count + 1
        if key ~= new_key and key ~= book.layout then
            local best = least and book.layouts[least]
            -- By name if equal: the order of pairs isn't one.
            if not best or layout[2] < best[2] or layout[2] == best[2] and key < least then least = key end
        end
    end
    if count >= MOST_LAYOUTS and least and not book.layouts[new_key] then book.layouts[least] = nil end
end

-- What was read of a book ---------------------------------------------------------------

-- Adds a stretch and returns by how much the ranges grew.
local function add_range(ranges, from, to, join)
    local grown, i = 0, 1
    while ranges[i] do
        local range = ranges[i]
        if range[1] <= to + join and range[2] >= from - join then
            from, to = math.min(from, range[1]), math.max(to, range[2])
            grown = grown - (range[2] - range[1])
            table.remove(ranges, i)
            -- It reaches further now, perhaps to one that was passed over.
            i = 1
        else
            i = i + 1
        end
    end
    grown = grown + to - from
    table.insert(ranges, { from, to })
    if #ranges > MOST_RANGES then
        local shortest = 1
        for n, range in ipairs(ranges) do
            if range[2] - range[1] < ranges[shortest][2] - ranges[shortest][1] then shortest = n end
        end
        table.remove(ranges, shortest)
    end
    return grown
end

-- Whether this place was read, and the reader had gone on from there.
local function was_read(ranges, at, further)
    for _, range in ipairs(ranges) do
        if at >= range[1] and at <= range[2] and range[2] >= at + further - SAME_PLACE then return true end
    end
    return false
end

-- Whether at least half of the stretch lies in read ranges.
local function is_half_read(ranges, from, to)
    local sum = 0
    for _, range in ipairs(ranges) do
        sum = sum + math.max(0, math.min(to, range[2]) - math.max(from, range[1]))
    end
    return 2 * sum >= to - from - SAME_PLACE
end

-- A chapter list has the page numbers of its moment, and the view it was written in
-- their count. Then the end of the story is known as a part of the book.
local function use_contents(book, start_ts, end_ts, page_count)
    while book.contents and book.contents[1] do
        local first = book.contents[1]
        if start_ts <= first.ts then
            first.count = page_count
            if end_ts + CONTENTS_LATE_S < first.ts then return end
        end
        local share = first.page > 0 and backmatter.share(first.page, first.count or page_count) or 1
        book.story_end = share < 1 and share or nil
        table.remove(book.contents, 1)
    end
    book.contents = nil
end

-- Notes when a place far into the book was reached by reading. `progress`: of a page
-- that was just read. A jump to the notes or the last page isn't the way there.
-- The notes and the index behind the story don't count.
local function note_places(book, progress, page, day, start_ts)
    local from, whole = place(book.first_seen_progress or 0), book.story_end or 1
    local function is_reached(at, since)
        return progress >= at - 1e-9 and is_half_read(book.ranges, since, place(at))
    end
    if not book.half_day and is_reached(0.5 * whole, from) then book.half_day = day end
    if not book.tenth_day and is_reached(0.9 * whole, from) then book.tenth_day = day end
    -- The last page is never left forward, so in a short book the one before is enough.
    local near_end = math.min(0.9 * whole, whole - 2 * page)
    if not book.near_end_ts and is_reached(near_end, from) then book.near_end_ts = start_ts end
    if not book.whole_ts and is_reached(near_end, 0) then book.whole_ts = start_ts end
end

--[[
Notes what had been read of the book, and the day, when its first chapter ended: a list of
both, with 0 units if that end was never read, so that a later one isn't taken for it.
Called for a page that was just read; `units` are its own.
]]
local function note_first_chapter(book, progress, page, left, day, units)
    if book.first_chapter then return end
    local is_past = book.chapter_ends and place(progress) > book.chapter_ends + JOIN_PAGES * page * WHOLE + SAME_PLACE
    if is_past and book.units - units >= FRONT_UNITS then
        book.first_chapter = { 0, day }
    elseif left == 0 and book.units >= FRONT_UNITS then
        book.first_chapter = { book.units, day }
    end
    -- Where the last page of this chapter begins.
    book.chapter_ends = not book.first_chapter and place(progress + left * page) or nil
end

local function add_end(book, ts, day)
    local latest = book.ends[#book.ends]
    if latest and latest[2] == day then
        latest[1] = math.max(latest[1], ts)
    else
        book.ends[#book.ends + 1] = { ts, day }
    end
end

-- Leafing to the end isn't finishing: the reader had to come near it by reading. A book
-- that was finished before the plugin saw it has to be read from the start.
local function finished_day(book)
    local day = book.complete_day
    local near_ts = book.near_end_ts
    if book.was_complete then near_ts = book.whole_ts end
    for _, reached in ipairs(book.ends) do
        if near_ts and reached[1] >= near_ts then day = math.min(day or reached[2], reached[2]) end
    end
    return day
end

-- Days without the plugin ------------------------------------------------------------

-- Closes the open gap: `last` is its last whole day, `ts` the moment it ended.
local function end_gap(s, last, ts)
    local first = math.ceil(s.off_since / DAY_S)
    if first <= last then table.insert(s.off, { first, last, s.off_ts, ts }) end
    s.off_since, s.off_ts = nil, nil
end

-- A page view proves that recording was on again, also if the row that says so was lost.
local function prove_on(s, start_ts, day)
    if s.off_ts and start_ts > s.off_ts then end_gap(s, day - 1, start_ts) end
    for i = #s.off, 1, -1 do
        local off = s.off[i]
        if start_ts > off[3] and start_ts < off[4] then
            off[2], off[4] = math.min(off[2], day - 1), start_ts
            if off[1] > off[2] then table.remove(s.off, i) end
        end
    end
end

-- Promises -------------------------------------------------------------------------

-- `is_fine`: the page the promise was made on could be left as reading.
function Tally:make_promise(promise, is_fine)
    local targets = self.s.sitting.targets
    local key = promise.book .. " " .. promise.target
    if targets[key] then return end
    targets[key] = true
    if is_fine then table.insert(self.s.promises, promise) end
end

function Tally:keep_promises(id, row, book, day, is_fine)
    local s = self.s
    -- Set back on the way: no telling how late it was.
    local was_set_back = s.last and row.start_ts < s.last.start_ts + s.last.total_s - self.C.CLOCK_JUMP_S
    local open = was_set_back and {} or s.promises
    s.promises = {}
    for _, promise in ipairs(open) do
        if promise.book == book and row.entered_by == "forward" then
            promise.left = promise.left - 1
            if promise.left == 0 then
                table.insert(s.scored, { day, row.start_ts - promise.end_ts })
                if #s.scored > self.C.PROFILE_KEEP_PROMISES then table.remove(s.scored, 1) end
            elseif is_fine then
                table.insert(s.promises, promise)
            end
        end
    end
    local waiting = s.pending
    s.pending = {}
    for _, promise in ipairs(waiting) do
        if promise.view > id then
            table.insert(s.pending, promise)
        elseif promise.view == id and promise.book == book then
            self:make_promise(promise, is_fine)
        end
    end
end

-- Rows ------------------------------------------------------------------------------

local rows = {}

function rows.page_view(self, row, id)
    local C, s = self.C, self.s
    local start_ts = number(row.start_ts, 0, LAST_TS)
    if not id_of(row.book_id) or not start_ts then return end
    local book, key = self:book(row.book_id)
    local offset = number(row.utc_offset_min, -1440, 1440) or 0
    local day = day_of(start_ts, offset)
    note_first(s, day, start_ts)
    if s.is_early or start_ts >= PROFILE_FIRST_TS then s.latest_day = day end
    prove_on(s, start_ts, day)

    -- Facts about the page
    local page_s = math.max(0, (amount(row.awake_s) or 0) - (amount(row.covered_s) or 0))
    -- By the pace in this book until now.
    local read_s = classify.read_s(row, book.units >= OPENING_UNITS and book.ms / 1000 / book.units or nil, C)
    local ms = math.floor(read_s * 1000 + 0.5)
    local units = number(classify.units(row), 0, MOST_UNITS) or 0
    local fastest_s = classify.fastest_s(row, C)
    local is_slow_enough = read_s >= fastest_s
    local is_read = units > 0 and is_slow_enough and row.left_by == "forward"
        and (row.entered_by == "forward" or row.entered_by == "open")
    local progress = number(row.progress, 0, 1)
    local page_count = amount(row.page_count)
    local page = page_count and page_count > 0 and 1 / page_count
    if book.contents and page then use_contents(book, start_ts, start_ts + (amount(row.total_s) or 0), page_count) end
    -- Scroll mode has places of its own, not (page - 1) / page_count.
    local is_paged = progress and page and amount(row.page)
        and math.abs(progress - (row.page - 1) * page) * WHOLE < SAME_PLACE
    -- A part of a page, in scroll mode. The rest of a page isn't the page once more.
    local share = number(row.page_share, 0, 1e4)
    local is_again = units > 0 and is_slow_enough and page_s <= C.PAUSE_CAP_MAX_S and is_paged and not share
        and was_read(book.ranges, place(progress + page / 2), JOIN_PAGES * page * WHOLE)
    local chapter_left = number(row.chapter_pages_left, 0, math.huge)
    -- Time on the page before the sitting ended, if this is its last.
    local slept_long = (amount(row.longest_sleep_s) or 0) > C.SITTING_GAP_S
    local before_sleep_s = slept_long and amount(row.awake_before_sleep_s)
    local stayed_s = before_sleep_s or read_s
    -- Whether it was read: the time until the device was put down.
    local used_s = before_sleep_s and before_sleep_s - (amount(row.idle_before_sleep_s) or 0) or read_s

    -- Sitting: classify decides, with the view before this one and this one.
    if not s.last or #classify.sittings({ s.last, row }, nil, C) > 1 then
        self:end_sitting()
        s.promises = {}
        s.last = nil
        s.sitting = { view = id, start_ts = start_ts, offset = offset, day = day, ms = 0, pages = 0, units = 0,
            books = {}, targets = {}, end_ts = start_ts, book = key, course = compare.course(),
            is_opening = book.units < OPENING_UNITS or nil }
    end
    local sitting = s.sitting
    local in_sitting = sitting.books[key] or { 0, id, 0 }
    in_sitting[1] = in_sitting[1] + ms
    sitting.books[key] = in_sitting
    sitting.end_ts = start_ts + math.min(stayed_s, C.PAUSE_CAP_MAX_S)

    -- Stopped at a chapter end? Asked of every view, as any may be the last.
    if chapter_left == 0 and stayed_s >= fastest_s
            -- The next chapter was seen, but not read.
            or s.last and s.last.read_end and row.entered_by == "forward" and used_s < fastest_s then
        sitting.at_end = 1
    elseif chapter_left or sitting.knows_end then
        sitting.at_end = 0
    else
        sitting.at_end = nil
    end

    -- Time
    local entry = self:day(day)
    local hour = math.floor(local_s(start_ts, offset) % DAY_S / 3600)
    local in_day = entry.books[key] or { 0, 0, 0 }
    entry.books[key] = in_day
    in_day[1] = in_day[1] + ms
    -- Where the reader is in it: behind the last page read, or where it was only opened.
    if progress and (is_read or not in_day[4]) then
        in_day[4] = math.floor(math.min(1, progress + (is_read and page and page * (share or 1) or 0)) * 1000 + 0.5) / 1000
    end
    for _, sums in ipairs({ s.totals, entry, book, sitting }) do plus(sums, "ms", ms) end
    plus(entry.hours, tostring(hour), ms)
    plus(s.hours, hour + 1, ms)
    plus(s.weekdays, weekday_of(day), ms)
    note_first(book, day, start_ts)
    book.last_day = day
    local layout_key = tostring(id_of(row.layout_id) or 0)
    if book.layout and book.layout ~= layout_key then
        -- Turning the device or trying other letters and going back loses nothing.
        forget_layouts(book, layout_key)
    end
    book.layout = layout_key

    -- Pages
    if is_read then
        -- In scroll mode a page counts once it is complete.
        local pages = 1
        if share then
            local sum = (book.part or 0) + share
            pages = math.floor(sum + 0.05)
            book.part = math.max(0, sum - pages)
        end
        for _, sums in ipairs({ s.totals, entry, book, sitting }) do
            plus(sums, "pages", pages)
            plus(sums, "units", units)
        end
        note_text(book, row, units)
        in_day[2], in_day[3] = in_day[2] + pages, in_day[3] + units
        local layout = book.layouts[book.layout] or { 0, 0 }
        book.layouts[book.layout] = { layout[1] + units, layout[2] + (share or 1) }
        local is_new = progress ~= nil and progress > (book.furthest or -1)
        self:note_pace(row, self:hand(key, id), key, page_s, units, sitting.view == id, is_new)
        self:note_size(row, book, key, day, hour)
        if is_new then book.furthest = progress end
        if progress and page then
            in_sitting[3] = in_sitting[3]
                + add_range(book.ranges, place(progress), place(progress + page),
                    JOIN_PAGES * page * WHOLE + SAME_PLACE)
            note_places(book, progress, page, day, start_ts)
            self:note_beat(row, key, id, progress, math.min(1, progress + page * (share or 1)), ms,
                page_s, units)
            if chapter_left then note_first_chapter(book, progress, page, chapter_left, day, units) end
            -- The last page of the story was read and left. Not a page of the notes: those are
            -- looked up from anywhere in the book.
            local left = (book.story_end or 0) - progress
            if left > 0 and (left < 1.5 * page or chapter_left == 0 and left < 2.5 * page)
                    and not finished_day(book) then
                add_end(book, start_ts, day)
            end
        end
        sitting.knows_end = chapter_left ~= nil or nil
        if chapter_left then plus(entry, "text_pages", 1) end
        if chapter_left == 0 then plus(entry, "end_pages", 1) end
    end
    if (amount(row.sleep_count) or 0) >= 1 and row.left_by == "forward"
            and (amount(row.longest_sleep_s) or math.huge) <= SHORT_SLEEP_S
            and (amount(row.idle_before_sleep_s) or 0) >= LONG_IDLE_S then
        plus(entry, "slept", 1)
    end

    -- Pages read again: the first of a run waits for the second. `day` = it waits.
    if not is_again then
        s.run = nil
    elseif s.run and s.run.book == key then
        if s.run.day then plus(self:day(s.run.day), "again", 1) end
        s.run.day = nil
        plus(entry, "again", 1)
    else
        s.run = { book = key, day = day }
    end

    local is_fine = is_slow_enough and row.layout_changed ~= 1 and row.left_by == "forward"
    self:keep_promises(id, row, key, day, is_fine)
    s.last = { id = id, book = key, is_fine = is_fine or nil, start_ts = start_ts,
        read_end = is_read and chapter_left == 0 or nil,
        total_s = amount(row.total_s) or 0, longest_sleep_s = amount(row.longest_sleep_s) or 0,
        covered_s = amount(row.covered_s) or 0 }
    self:tidy()
end

function rows.prediction(self, row)
    if row.kind ~= "chapter_eta" or not id_of(row.book_id) or not id_of(row.page_view_id) then return end
    -- What nobody saw promised nothing.
    if row.visible ~= 1 and row.visible ~= true then return end
    local in_minutes = PROMISED_MINUTES[row.shown_key]
    local value, left, ts = amount(row.shown_value), id_of(row.pages_left), number(row.ts, 0, LAST_TS)
    if in_minutes == nil or not value or not left or not ts or not text(row.target_xp) then return end
    if in_minutes then value = ts + 60 * value end
    if value > LAST_TS then return end
    local promise = { view = row.page_view_id, book = tostring(row.book_id), target = row.target_xp,
        end_ts = value, left = left }
    local last = self.s.last
    if promise.view > self.s.upto.page_view then
        table.insert(self.s.pending, promise)
    elseif last and last.id == promise.view and last.book == promise.book then
        self:make_promise(promise, last.is_fine)
    end
end

-- The row may be a whole one, or only what changed; false empties a column.
function rows.book(self, row, id)
    local book = self:book(id)
    local function take(name, column, value)
        if row[column] == false then book[name] = nil else book[name] = value or book[name] end
    end
    take("title", "title", text(row.title))
    take("lang", "text_language", text(row.text_language))
    take("file_mtime", "file_mtime", amount(row.file_mtime))
    -- Where the plugin first saw the book never changes.
    if not book.first_seen_ts then
        book.first_seen_ts = number(row.first_seen_ts, 0, LAST_TS)
        book.first_seen_progress = number(row.first_seen_progress, 0, 1)
        book.first_seen_day = book.first_seen_ts
            and math.floor(local_s(book.first_seen_ts, row.first_seen_utc_offset_min) / DAY_S)
    end
end

-- Whether the end was reached by reading is only known from the pages: see finished_day.
function rows.book_event(self, row)
    local ts, value = number(row.ts, 0, LAST_TS), row.value
    if not id_of(row.book_id) or not ts then return end
    local kind, day = row.kind, day_of(ts, row.utc_offset_min)
    if kind == "end_reached" then
        add_end(self:book(row.book_id), ts, day)
    elseif kind == "status" and value == "complete" then
        local book = self:book(row.book_id)
        if book.first_seen_ts and ts <= book.first_seen_ts + FIRST_SIGHT_S then
            book.was_complete = true
        else
            book.complete_day = book.complete_day or day
        end
    elseif kind == "status" and (value == "reading" or value == "abandoned") then
        local book = self:book(row.book_id)
        book.complete_day, book.ends = nil, {}
    elseif (kind == "highlights" or kind == "notes") and amount(value) then
        self:book(row.book_id)[kind] = amount(value)
    end
end

-- Only where its story ends is kept, once the pages say what the page numbers mean.
function rows.toc_snapshot(self, row)
    local ts = number(row.ts, 0, LAST_TS)
    if not id_of(row.book_id) or not ts then return end
    local book = self:book(row.book_id)
    book.contents = book.contents or {}
    local at = #book.contents + 1
    while at > 1 and book.contents[at - 1].ts > ts do at = at - 1 end
    table.insert(book.contents, at, { ts = ts, page = number(backmatter.page(row.items_json), 1, MOST_ID) or 0 })
    if #book.contents > MOST_CONTENTS then table.remove(book.contents, 1) end
end

--[[
The recorder looks at the battery and the charger when a book opens, and writes both, and
soon after the device woke, and writes what has changed. So a wake with nothing after it
says that the level is the same.
]]
local function looked(s, level, is_open)
    local power = s.power
    if not is_open and power.is_whole and power.level then
        s.looks = compare.look(s.looks, power.level - level, power.awake_s / 3600, power.asleep_s / 3600)
    end
    power.level, power.awake_s, power.asleep_s, power.has_woken = level, 0, 0, nil
    power.is_whole = not power.is_charging or nil
end

local function note_power(s, row, ts)
    local kind = row.kind
    if kind ~= "battery" and kind ~= "charging" and kind ~= "sleep" and kind ~= "wake" then return end
    local power = s.power or { since = ts, awake_s = 0, asleep_s = 0 }
    s.power = power
    local awake_s = ts - power.since
    -- Too short to have looked: the next wake will tell.
    if power.has_woken and power.level and (awake_s > LOOK_S or kind == "sleep" and awake_s >= PAINT_S) then
        looked(s, power.level)
    end
    if kind == "battery" then
        local level = number(row.value, 0, 100)
        local is_open = not power.has_woken
        if level then looked(s, level, is_open) else power.level = nil end
        if is_open then power.since = ts end
        power.looked = ts
    elseif kind == "charging" then
        power.is_charging = row.value == 1 or nil
        -- Without a look at the same moment nobody knows how full it is by now.
        power.is_whole = not power.is_charging and power.looked and ts - power.looked < PAINT_S or nil
        if power.is_charging then power.has_woken = nil end
    elseif kind == "sleep" then
        if awake_s < 0 or awake_s > LONGEST_AWAKE_S then power.is_whole = nil end
        power.awake_s = power.awake_s + math.max(0, awake_s)
    else
        local asleep_s = amount(row.duration_s)
        if not asleep_s then power.is_whole = nil end
        power.asleep_s, power.since, power.has_woken = power.asleep_s + (asleep_s or 0), ts, true
    end
end

function rows.reader_event(self, row)
    if id_of(row.book_id) and LOOKUPS[row.kind] then plus(self:book(row.book_id), "lookups", 1) end
    local ts = number(row.ts, 0, LAST_TS)
    if ts then note_power(self.s, row, ts) end
end

function rows.layout(self, row, id)
    self.s.layout_sizes[tostring(id)] = number(row.font_size, 1, 1000)
end

-- Whole days without the plugin: { first, last, moment it began, moment it ended }.
function rows.coverage(self, row)
    local s, ts = self.s, number(row.ts, 0, LAST_TS)
    if not ts then return end
    local at = local_s(ts, row.utc_offset_min) - DAY_START_S
    if row.kind == "plugin_off" then
        -- Twice off: the row between them is missing. See prove_on.
        if s.off_since then end_gap(s, math.ceil(at / DAY_S) - 1, ts) end
        s.off_since, s.off_ts = at, ts
    elseif row.kind == "plugin_on" and s.off_since then
        end_gap(s, math.floor(at / DAY_S) - 1, ts)
    end
end

function Tally:add(table_name, row)
    local take = rows[table_name]
    local id = take and type(row) == "table" and id_of(row.id)
    if not id then return end
    local upto = self.s.upto
    -- A book is no event: its row comes again whenever something changed.
    if upto[table_name] and id <= upto[table_name] then return end
    take(self, row, id)
    if upto[table_name] then upto[table_name] = id end
end

-- The snapshot -------------------------------------------------------------------------

function Tally:band_of(hour)
    local C = self.C
    if hour < C.BAND_MORNING_H or hour >= C.BAND_NIGHT_H then return "n" end
    if hour >= C.BAND_EVENING_H then return "e" end
    return hour >= C.BAND_MIDDAY_H and "d" or "m"
end

function Tally:is_recorded(day, first_day)
    local s = self.s
    if day < (first_day or math.huge) then return false end
    if s.off_since and day >= math.ceil(s.off_since / DAY_S) then return false end
    for _, off in ipairs(s.off) do
        if day >= off[1] and day <= off[2] then return false end
    end
    return true
end

-- Recorded days from day 1 to yesterday.
function Tally:recorded_days(first_day, today)
    if not first_day then return 0 end
    local gaps = {}
    for i, off in ipairs(self.s.off) do gaps[i] = off end
    if self.s.off_since then gaps[#gaps + 1] = { math.ceil(self.s.off_since / DAY_S), today } end
    table.sort(gaps, function(a, b) return a[1] < b[1] end)
    local count, next_day = today - first_day, first_day
    for _, gap in ipairs(gaps) do
        local from, to = math.max(gap[1], next_day), math.min(gap[2], today - 1)
        if from <= to then count, next_day = count - (to - from + 1), to + 1 end
    end
    return math.max(0, count)
end

function Tally:day_out(day, entry, first_day)
    local out = { read_s = entry.ms / 1000, pages = entry.pages, units = entry.units, sittings = entry.sittings,
        reading = self:is_reading_day(entry.ms), recorded = self:is_recorded(day, first_day), weekday = weekday_of(day),
        band_s = { m = 0, d = 0, e = 0, n = 0 }, hour_s = {}, books = {}, again = entry.again, slept = entry.slept,
        text_pages = entry.text_pages, end_pages = entry.end_pages }
    local bands = zeros({ "m", "d", "e", "n" })
    for key, ms in pairs(entry.hours) do
        local hour = tonumber(key)
        plus(bands, self:band_of(hour), ms)
        out.hour_s[hour] = ms / 1000
    end
    for band, ms in pairs(bands) do out.band_s[band] = ms / 1000 end
    for key, sums in pairs(entry.books) do
        out.books[tonumber(key)] = { read_s = sums[1] / 1000, pages = sums[2], units = sums[3], place = sums[4] }
    end
    return out
end

local function sitting_out(list, is_open)
    local at_end
    if list[12] then at_end = list[12] == 1 end
    return { start_ts = list[2], utc_offset_min = list[3], day = list[4], read_s = list[5] / 1000,
        pages = list[6], units = list[7], book_id = list[8], books = list[9], end_ts = list[10],
            gain = list[11] / WHOLE, at_chapter_end = at_end,
        open = is_open or nil }
end

function Tally:sittings_out(today, is_open)
    local lists, out = {}, {}
    for _, entry in pairs(self.s.days) do
        for _, list in ipairs(entry.ended) do lists[#lists + 1] = list end
    end
    -- In the order they were read, also when the clock was set.
    table.sort(lists, function(a, b) return a[1] < b[1] end)
    if self:counts(self.s.sitting) then lists[#lists + 1] = sitting_list(self.s.sitting) end
    for i, list in ipairs(lists) do
        if list[4] >= today - self.C.PROFILE_KEEP_SITTINGS_DAYS and list[4] <= today then
            out[#out + 1] = sitting_out(list, is_open and i == #lists and list[1] == self.s.sitting.view)
        end
    end
    return out
end

-- { { size, pages }, ... }, the size of most pages first.
local function sizes_out(sizes)
    local list = {}
    for size, pages in pairs(sizes) do list[#list + 1] = { size = tonumber(size), pages = pages } end
    table.sort(list, function(a, b)
        if a.pages ~= b.pages then return a.pages > b.pages end
        return a.size < b.size
    end)
    return list
end

-- For heartbeat.of.
function Tally:beat_out(key, book)
    local beat = self.s.beats[key]
    if not beat then return nil end
    return { pages = beat.pages, ms = { unpack(beat.ms) }, units = { unpack(beat.units) },
        best = beat.best and { unpack(beat.best) }, story_end = book.story_end }
end

function Tally:books_out(days_read)
    local out, langs, count, finished = {}, {}, 0, 0
    for key, book in pairs(self.s.books) do
        -- Without a page view there is nothing to tell.
        if book.first_day then
            local layout, finished_on = book.layouts[book.layout] or { 0, 0 }, finished_day(book)
            local seen_at = book.first_seen_progress or 1
            local chapter = book.first_chapter
            out[tonumber(key)] = { title = book.title, lang = book.lang, first_day = book.first_day,
                last_day = book.last_day, first_sitting_day = book.first_sitting_day, read_s = book.ms / 1000,
                pages = book.pages, units = book.units,
                    reading_days = (book.folded_days or 0) + (days_read[key] or 0),
                lookups = book.lookups or 0, highlights = book.highlights or 0, notes = book.notes or 0,
                finished_day = finished_on, beat = finished_on and self:beat_out(key, book) or nil, furthest = book.furthest,
                half_day = seen_at < 0.5 and book.half_day or nil,
                    tenth_day = seen_at < 0.9 and book.tenth_day or nil,
                first_chapter = chapter and chapter[1] > 0 and { units = chapter[1], day = chapter[2] } or nil,
                first_seen_ts = book.first_seen_ts, first_seen_day = book.first_seen_day,
                first_seen_progress = book.first_seen_progress, file_mtime = book.file_mtime,
                sizes = book.sizes and sizes_out(book.sizes),
                text = book.text and { pages = book.text[1], units = book.text[2], sentences = book.text[3],
                    words = book.text[4], uncommon = book.text[5] } or nil,
                units_per_page = layout[2] > 0 and layout[1] / layout[2] or nil, layout_pages = layout[2] }
            count = count + 1
            if finished_on then finished = finished + 1 end
            local name = book.lang or NO_LANGUAGE
            local lang = langs[name] or { units = 0, pages = 0, reading_days = 0 }
            lang.units, lang.pages = lang.units + book.units, lang.pages + book.pages
            langs[name] = lang
        end
    end
    return out, langs, count, finished
end

function Tally:snapshot(now_ts, utc_offset_min)
    local s, C = self.s, self.C
    local last_end = s.last and s.last.start_ts + s.last.total_s or 0
    local now = number(now_ts, 0, LAST_TS) or math.min(last_end, LAST_TS)
    -- Never before the last page: the clock may be behind now, or the reader went west.
    local today = math.max(day_of(now, utc_offset_min), s.latest_day or -math.huge)
    local listed = sorted_days(s.days)
    local first_day = s.first_day

    local open = s.sitting
    local counts = self:counts(open)
    -- The view before may have ended it, by a long sleep or a clock left on screen.
    local is_open = open ~= nil and now_ts ~= nil
        and #classify.sittings({ s.last, { start_ts = now } }, nil, C) == 1

    -- Everything that is summed over days
    local months, days, longest = {}, {}, s.old.longest
    local reading_days, early_days, langs_read, books_read = s.old.reading_days, s.old.early_days, {}, {}
    for name, month in pairs(s.old.months) do months[name] = month end
    for lang, count in pairs(s.old.langs) do langs_read[lang] = count end
    for _, day in ipairs(listed) do
        local entry = s.days[tostring(day)]
        local is_reading_day = self:is_reading_day(entry.ms)
        add_to_month(months, day, entry, is_reading_day)
        if is_reading_day and is_early(day) then
            early_days = early_days + 1
        elseif is_reading_day then
            reading_days = reading_days + 1
        end
        if entry.ms > (longest[2] or 0) then longest = { day, entry.ms, entry.pages } end
        self:reading_days_in(entry, function(lang) plus(langs_read, lang, 1) end,
            function(key) plus(books_read, key, 1) end)
        if day >= today - C.PROFILE_KEEP_DAYS and day <= today and (s.is_early or not is_early(day)) then
            days[day] = self:day_out(day, entry, first_day)
        end
    end
    if s.is_early then reading_days = reading_days + early_days end
    if counts and days[open.day] then plus(days[open.day], "sittings", 1) end
    for name, month in pairs(months) do
        months[name] = { read_s = month[1] / 1000, pages = month[2], reading_days = month[3] }
    end
    -- Days without a page are days too.
    if first_day then
        local nothing = zeros(DAY_SUMS)
        nothing.hours, nothing.books = {}, {}
        for day = math.max(first_day, today - C.PROFILE_KEEP_DAYS), today do
            days[day] = days[day] or self:day_out(day, nothing, first_day)
        end
    end

    local books, langs, book_count, finished = self:books_out(books_read)
    for name, lang in pairs(langs) do lang.reading_days = langs_read[name] or 0 end
    if counts then
        self:first_sittings(open, function(key) books[tonumber(key)].first_sitting_day = open.day end)
    end
    local snap = { today = today, first_day = first_day, day_no = first_day and today - first_day + 1 or 0,
        days = days, months = months, sittings = self:sittings_out(today, is_open), books = books, langs = langs,
        totals = { read_s = s.totals.ms / 1000, pages = s.totals.pages, units = s.totals.units,
            reading_days = reading_days, sittings = s.totals.sittings + (counts and 1 or 0), books = book_count,
            finished = finished, recorded_days = self:recorded_days(first_day, today) },
        weekday_s = {}, hour_s = {}, promises = {},
        first_pages = s.first_pages and { unpack(s.first_pages) }, uncommon = s.uncommon and { unpack(s.uncommon) },
        size_days = s.size_days[1] > 0 and { unpack(s.size_days) } or nil,
        longest_day = longest[1] and { day = longest[1], read_s = longest[2] / 1000, pages = longest[3] } or nil }
    local rate, hours = compare.battery(s.looks)
    snap.battery = rate and { percent = rate, hours = hours } or nil
    for i, ms in ipairs(s.weekdays) do snap.weekday_s[i] = ms / 1000 end
    for i, ms in ipairs(s.hours) do snap.hour_s[i - 1] = ms / 1000 end
    for i, promise in ipairs(s.scored) do snap.promises[i] = { day = promise[1], err_s = promise[2] } end
    return snap
end

return tally
