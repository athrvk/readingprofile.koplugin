-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Reading on other devices, from KOReader's own statistics. KOReader's cloud sync
and Readest's plugin put the pages of all devices in there. What was open here at
that time is ours and is counted already; the rest was read elsewhere.
Pure: no KOReader imports. docs/contracts-profile.md, "Reading on other devices".

    local e = elsewhere.new(state, C, key)   key(md5) -> what stands for a deleted book
    e:add({ md5, title, page, start_ts, duration_s })
    e:tidy()                 after adding: in order, and joined
    e:forget(md5, ts)        ts is now: nothing of this book from before it, now or later
    e.state                  what is saved
    elsewhere.blend(snap, e.state, { find, offset, C }) -> a snapshot with both

Only time counts, never speed: there are no words and no pauses in it. So the
blended snapshot is for looking back. What lies ahead is worked out from the plain one.
]]

local constants = require("readingprofile_constants")

local elsewhere = { NAME = "elsewhere" }

-- 2: in 0.8.0 the first page after a sleep could count as read elsewhere.
local VERSION = 2
local DAY_S, DAY_START_S, HOUR_S = 86400, 14400, 3600
-- KOReader lets the reader choose up to two hours as the most for a page.
local MOST_PAGE_S = 7200
-- The columns of a visit: one stretch with one book.
local BOOK, START, END, READ, PAGES, LAST_PAGE = 1, 2, 3, 4, 5, 6

local Elsewhere = {}
Elsewhere.__index = Elsewhere

-- books: { { fingerprint, title } }; count and sum: the lines read so far, and all their
-- start times added up, to notice when some of them are gone; after: the last one's rowid.
-- `without` stays when all is read again: what was deleted stays deleted.
function elsewhere.empty(without)
    return { version = VERSION, after = 0, count = 0, sum = 0, books = {}, visits = {}, without = without or {} }
end

local function is_sound(s)
    if type(s) ~= "table" or s.version ~= VERSION or type(s.after) ~= "number" or type(s.count) ~= "number"
        or type(s.sum) ~= "number" or type(s.books) ~= "table" or type(s.visits) ~= "table" or type(s.without) ~= "table" then return false end
    for _, visit in ipairs(s.visits) do
        if type(visit) ~= "table" or not s.books[visit[BOOK]] then return false end
        for i = BOOK, LAST_PAGE do
            if type(visit[i]) ~= "number" then return false end
        end
    end
    return true
end

function elsewhere.new(state, C, key)
    local s = is_sound(state) and state
        or elsewhere.empty(type(state) == "table" and type(state.without) == "table" and state.without or nil)
    local self = setmetatable({ state = s, C = C or constants.defaults, numbers = {},
        key = key or function(md5) return md5 end, keys = {} }, Elsewhere)
    for i, book in ipairs(s.books) do self.numbers[book[1]] = i end
    return self
end

function Elsewhere:add(event)
    local s, start_ts, read_s = self.state, tonumber(event.start_ts), tonumber(event.duration_s)
    if type(event.md5) ~= "string" or event.md5 == "" or not start_ts or not read_s or read_s <= 0 then return end
    -- Making a key takes a while, and thousands of lines are about the same book.
    local key = self.keys[event.md5]
    if not key then
        key = self.key(event.md5)
        self.keys[event.md5] = key
    end
    if start_ts < (s.without[key] or 0) then return end
    read_s = math.min(read_s, MOST_PAGE_S)
    local no = self.numbers[event.md5]
    if not no then
        no = #s.books + 1
        s.books[no], self.numbers[event.md5] = { event.md5, "" }, no
    end
    if type(event.title) == "string" and event.title ~= "" then s.books[no][2] = event.title end
    local page = tonumber(event.page) or 0
    s.visits[#s.visits + 1] = { no, start_ts, start_ts + read_s, read_s, 1, page }
end

function Elsewhere:tidy()
    local visits, joined = self.state.visits, {}
    table.sort(visits, function(a, b)
        if a[START] ~= b[START] then return a[START] < b[START] end
        return a[BOOK] < b[BOOK]
    end)
    for _, visit in ipairs(visits) do
        local last = joined[#joined]
        if last and last[BOOK] == visit[BOOK] and visit[START] - last[END] < self.C.SITTING_GAP_S then
            last[END], last[READ] = math.max(last[END], visit[END]), last[READ] + visit[READ]
            -- KOReader has several lines for a page that was looked at more than once.
            last[PAGES] = last[PAGES] + visit[PAGES] - (last[LAST_PAGE] == visit[LAST_PAGE] and visit[PAGES] == 1 and 1 or 0)
            last[LAST_PAGE] = visit[LAST_PAGE]
        else
            joined[#joined + 1] = visit
        end
    end
    self.state.visits = joined
end

function Elsewhere:forget(md5, ts)
    local s, no, kept = self.state, self.numbers[md5], {}
    s.without[self.key(md5)] = ts
    if not no then return end
    for _, visit in ipairs(s.visits) do
        if visit[BOOK] ~= no then kept[#kept + 1] = visit end
    end
    -- Its number stays: the visits of other books have theirs.
    s.visits, s.books[no], self.numbers[md5] = kept, { "", "" }, nil
end

-- Blending -------------------------------------------------------------------------

local function copy(from)
    local to = {}
    for key, value in pairs(from or {}) do to[key] = value end
    return to
end

local function plus(sums, key, value) sums[key] = (sums[key] or 0) + value end

local function band_of(hour, C)
    if hour < C.BAND_MORNING_H or hour >= C.BAND_NIGHT_H then return "n" end
    if hour >= C.BAND_EVENING_H then return "e" end
    return hour >= C.BAND_MIDDAY_H and "d" or "m"
end

-- The hours of the clock that a visit ran through, with their share of its time.
local function by_hour(from, to, read_s, each)
    if to <= from then return each(math.floor(from % DAY_S / HOUR_S), read_s) end
    local at = from
    while at < to do
        local stop = math.min(to, (math.floor(at / HOUR_S) + 1) * HOUR_S)
        each(math.floor(at % DAY_S / HOUR_S), read_s * (stop - at) / (to - from))
        at = stop
    end
end

local function changed(self, group, key, lists)
    local list = self.snap[group]
    if not self.known[group][key] then
        list[key] = copy(list[key])
        for _, name in ipairs(lists or {}) do list[key][name] = copy(list[key][name]) end
        self.known[group][key] = true
    end
    return list[key]
end

-- One visit into the day, the month and the book it belongs to.
local function add_visit(self, visit, id, day, from, to)
    local snap, C, read_s, pages = self.snap, self.C, visit[READ], visit[PAGES]
    local totals, year, month = snap.totals, self.civil(day)
    totals.read_s, totals.pages = totals.read_s + read_s, totals.pages + pages
    plus(totals, "elsewhere_s", read_s)
    local name = string.format("%04d-%02d", year, month)
    snap.months[name] = snap.months[name] or { read_s = 0, pages = 0, reading_days = 0 }
    local sums = changed(self, "months", name)
    sums.read_s, sums.pages = sums.read_s + read_s, sums.pages + pages

    if not snap.books[id] then
        snap.books[id] = { title = self.title(visit[BOOK]), read_s = 0, pages = 0, units = 0, reading_days = 0,
            lookups = 0, highlights = 0, notes = 0, layout_pages = 0, only_elsewhere = true }
        totals.books = totals.books + 1
    end
    local book = changed(self, "books", id)
    book.read_s, book.pages = book.read_s + read_s, book.pages + pages
    plus(book, "elsewhere_s", read_s)
    plus(book, "elsewhere_pages", pages)
    book.first_day, book.last_day = math.min(book.first_day or day, day), math.max(book.last_day or day, day)

    local entry = snap.days[day]
    plus(snap.weekday_s, (day + 3) % 7 + 1, read_s)
    if entry then
        entry = changed(self, "days", day, { "hour_s", "band_s", "books" })
        entry.read_s, entry.pages = entry.read_s + read_s, entry.pages + pages
        plus(entry, "elsewhere_s", read_s)
        local part = copy(entry.books[id] or { read_s = 0, pages = 0, units = 0 })
        plus(part, "elsewhere_s", read_s)
        -- As for the pages here: so much time makes it a day on which the book was read.
        local is_new = part.read_s < C.PROFILE_MIN_DAY_S
        part.read_s, part.pages = part.read_s + read_s, part.pages + pages
        if is_new and part.read_s >= C.PROFILE_MIN_DAY_S then book.reading_days = book.reading_days + 1 end
        entry.books[id] = part
        if not entry.reading and entry.read_s >= C.PROFILE_MIN_DAY_S then
            entry.reading = true
            totals.reading_days, sums.reading_days = totals.reading_days + 1, sums.reading_days + 1
        end
        if entry.read_s > (snap.longest_day and snap.longest_day.read_s or 0) then
            snap.longest_day = { day = day, read_s = entry.read_s, pages = entry.pages }
        end
    end
    by_hour(from, to, read_s, function(hour, part_s)
        plus(snap.hour_s, hour, part_s)
        if entry then
            plus(entry.hour_s, hour, part_s)
            plus(entry.band_s, band_of(hour, C), part_s)
        end
    end)
end

-- Visits with less than a pause between them are one sitting, as here.
local function sittings_of(visits, C)
    local list = {}
    for _, item in ipairs(visits) do
        local last, visit = list[#list], item.visit
        if last and visit[START] - last.end_ts < C.SITTING_GAP_S then
            if item.id ~= last.book_id then
                last.books = last.books + (last.ids[item.id] and 0 or 1)
                if visit[READ] > last.most_s then last.book_id, last.most_s = item.id, visit[READ] end
            end
            last.ids[item.id] = true
            last.read_s, last.pages = last.read_s + visit[READ], last.pages + visit[PAGES]
            last.end_ts = math.max(last.end_ts, visit[END])
        else
            list[#list + 1] = { start_ts = visit[START], end_ts = visit[END], utc_offset_min = item.offset, day = item.day,
                read_s = visit[READ], pages = visit[PAGES], units = 0, gain = 0, book_id = item.id, books = 1,
                elsewhere = true, ids = { [item.id] = true }, most_s = visit[READ] }
        end
    end
    return list
end

--[[
with.find(md5) -> the id here, or nil
with.offset(ts) -> minutes from UTC on this device at that time
Books that were never opened here get ids below 0. The snapshot given stays as it is.
]]
function elsewhere.blend(snap, state, with)
    local C = with.C or constants.defaults
    if type(state) ~= "table" or not snap.first_day or not state.visits or not state.visits[1] then return snap end
    local out = copy(snap)
    for _, name in ipairs({ "days", "months", "books", "totals", "weekday_s", "hour_s", "sittings" }) do
        out[name] = copy(snap[name])
    end
    local self = { snap = out, C = C, known = { days = {}, months = {}, books = {} },
        civil = require("readingprofile_phrases").civil,
        title = function(no) return state.books[no][2] end }
    local ids, taken = {}, {}
    for no, book in ipairs(state.books) do ids[no] = book[1] ~= "" and with.find(book[1]) or -no end
    for _, visit in ipairs(state.visits) do
        local offset = with.offset(visit[START]) or 0
        local from = visit[START] + 60 * offset
        local day = math.floor((from - DAY_START_S) / DAY_S)
        -- A device that is ahead of this one has pages from tomorrow.
        if day >= snap.first_day and day <= snap.today then
            local item = { visit = visit, id = ids[visit[BOOK]], day = day, offset = offset }
            taken[#taken + 1] = item
            add_visit(self, visit, item.id, day, from, visit[END] + 60 * offset)
        end
    end
    if not taken[1] then return snap end
    for _, sitting in ipairs(sittings_of(taken, C)) do
        if sitting.read_s >= C.PROFILE_MIN_SITTING_S then
            sitting.ids, sitting.most_s = nil, nil
            out.totals.sittings = out.totals.sittings + 1
            if out.days[sitting.day] then
                local entry = changed(self, "days", sitting.day, { "hour_s", "band_s", "books" })
                entry.sittings = entry.sittings + 1
            end
            if sitting.day >= snap.today - C.PROFILE_KEEP_SITTINGS_DAYS then
                out.sittings[#out.sittings + 1] = sitting
            end
        end
    end
    table.sort(out.sittings, function(a, b) return a.start_ts < b.start_ts end)
    return out
end

return elsewhere
