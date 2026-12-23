-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
How a book went, day by day, against the reader's other books. Pure: from the tally's
snapshot and nothing else.

    labels.slow_start(snap, book_id, C) -> nil | { key, days, usual_days, units }
        key = "slow_chapter" for the first chapter, else "slow_start" up to
        SLOW_OPENING_UNITS read, "slower" after that
    labels.book(snap, book_id, C) -> nil | { key, provisional, gap }
        key = "page_turner", "slow_burner", "deep_dive" or "companion"
        gap = the most days in a row without a page of it

"Usually" is the time the others took for as many words, not for their own first
chapters: those are short in one book and long in the next.

Both compare with other books in the same language that were begun at their beginning,
dropped ones too, and say nothing with fewer than OTHERS of them. Only books whose first
day is still in the snapshot can take part.

"Days" are calendar days from the first page to the last, both counted. So a book begun
late in the evening and read on after breakfast is on its second day; slow_start wants
more than a whole day between the two as well, where the sittings are still there to tell.
What was read while the plugin was off is unknown, so a book with such days gets nothing.
]]

local labels = {}

-- The caller may override any of these in C.
labels.defaults = {
    OTHERS = 5,
    FROM_START = 0.02,           -- first seen up to here counts as begun at the beginning
    SLOW_MIN_UNITS = 2000,       -- under a chapter, one evening off decides it
    SLOW_OPENING_UNITS = 15000,
    SLOW_TIMES = 2,
    SLOW_MORE_DAYS = 1,
    SLOW_AS_SLOW = 0.2,          -- "usually" is wrong if more of the others took as long
    -- Off: with the words of a book's days shuffled, these three came up as often as with
    -- the real order (simulated readers), so most of them would be chance.
    LABEL_BY_COURSE = false,
    LABEL_FROM = 1 / 3, LABEL_SETTLED = 0.6,
    LABEL_MIN_UNITS = 10000,
    LABEL_MIN_DAYS = 6,          -- days with reading in it, for anything about its course
    COMPANION_GAP_DAYS = 14, COMPANION_SPAN_DAYS = 45,
    BURNER_SLOW = 0.7,           -- its first third, against the usual pace of a first third
    BURNER_RISE = 2,             -- the rest against its first third
    TURNER_RISE = 1.6,           -- the last third against the first, the middle in between
    DEEP_SLOW = 0.6,             -- against the usual pace
    DEEP_EVEN = 1.7,             -- fastest third against the slowest
    DEEP_REGULAR = 0.5,          -- of its days with reading
}

local function options(C)
    return setmetatable({}, { __index = function(_, name)
        local value = C and rawget(C, name)
        if value == nil then value = labels.defaults[name] end
        return value
    end })
end

-- The lower of the two middle ones: nothing is called slow because of an even number.
local function median(list)
    table.sort(list)
    return list[math.ceil(#list / 2)]
end

-- For every book begun at its beginning: its days with reading, oldest first, as
-- { day, units, sum }. Made once per snapshot, in one pass over the days.
local known = setmetatable({}, { __mode = "k" })

local function courses(snap, o)
    if known[snap] then return known[snap] end
    local all, days = {}, {}
    for id, book in pairs(snap.books) do
        if book.first_day and (book.first_seen_progress or 1) <= o.FROM_START and snap.days[book.first_day] then
            all[id] = { list = {}, units = 0, gap = 0, lang = book.lang, book = book, id = id }
        end
    end
    for day in pairs(snap.days) do days[#days + 1] = day end
    table.sort(days)
    for _, day in ipairs(days) do
        for id, part in pairs(snap.days[day].books or {}) do
            local c = all[id]
            if c and part.units > 0 then
                c.units = c.units + part.units
                c.gap = math.max(c.gap, day - (c.last or day) - 1)
                c.first, c.last = c.first or day, day
                c.list[#c.list + 1] = { day = day, units = part.units, sum = c.units }
            end
        end
    end
    for id, c in pairs(all) do
        if c.first then c.span = c.last - c.first + 1 else all[id] = nil end
    end
    known[snap] = all
    return all
end

local function others(all, c)
    local list = {}
    for _, other in pairs(all) do
        if other ~= c and other.lang == c.lang then list[#list + 1] = other end
    end
    return list
end

-- Slow start -------------------------------------------------------------------------------

-- The number of the day on which so many words were read, or nil.
local function days_to(c, units)
    for _, entry in ipairs(c.list) do
        if entry.sum >= units then return entry.day - c.first + 1 end
    end
end

local function is_recorded(snap, from, to)
    for day = from, to do
        if snap.days[day] and snap.days[day].recorded == false then return false end
    end
    return true
end

-- From the first page to the last one by `until_day`, or nil if the sittings don't go back that far.
local function hours_between(snap, id, book, until_day)
    local first, last
    for _, sitting in ipairs(snap.sittings) do
        local has_it = sitting.book_id == id and (sitting.day or until_day) <= until_day
        for _, other in pairs(type(sitting.books) == "table" and sitting.books or {}) do
            has_it = has_it or other == id
        end
        if has_it then
            first = math.min(first or sitting.start_ts, sitting.start_ts)
            last = math.max(last or 0, sitting.end_ts or sitting.start_ts)
        end
    end
    local starts_at = book.first_seen_ts
    if not first or starts_at and first > starts_at + 86400 then return nil end
    return (last - first) / 3600
end

-- Whether the first `units`, read by the day `last`, took much longer than usual.
local function judge(snap, all, c, units, last, o)
    local span = last - c.first + 1
    if not is_recorded(snap, c.first, last) then return nil end
    local list = {}
    for _, other in ipairs(others(all, c)) do
        list[#list + 1] = days_to(other, units)
    end
    if #list < o.OTHERS then return nil end
    local usual = median(list)
    if span < o.SLOW_TIMES * usual or span < usual + o.SLOW_MORE_DAYS then return nil end
    local as_slow = 0
    for _, days in ipairs(list) do
        if days >= span then as_slow = as_slow + 1 end
    end
    if as_slow > o.SLOW_AS_SLOW * #list then return nil end
    local hours = hours_between(snap, c.id, c.book, last)
    if hours and hours < 24 * o.SLOW_MORE_DAYS then return nil end
    return { days = span, usual_days = usual, units = units }
end

function labels.slow_start(snap, id, C)
    local o = options(C)
    local all = courses(snap, o)
    local c = all[id]
    -- A book that lay for weeks wasn't a slow start but a pause.
    if not c or c.units < o.SLOW_MIN_UNITS or c.gap >= o.COMPANION_GAP_DAYS then return nil end
    local is_opening, chapter = c.units <= o.SLOW_OPENING_UNITS, c.book.first_chapter
    -- As it was when that chapter ended, whatever was read since.
    if is_opening and chapter and chapter.units >= o.SLOW_MIN_UNITS then
        local slow = judge(snap, all, c, chapter.units, chapter.day, o)
        if slow then
            slow.key = "slow_chapter"
            return slow
        end
    end
    local slow = judge(snap, all, c, c.units, c.last, o)
    if slow then slow.key = is_opening and "slow_start" or "slower" end
    return slow
end

-- Labels --------------------------------------------------------------------------------------

-- Words a day in each third of what was read. Within a day the words are taken as spread evenly.
local function thirds(c)
    local at, from = {}, 0
    local entry_no, before = 1, 0
    for i = 1, 3 do
        local want = c.units * i / 3
        while c.list[entry_no].sum < want and c.list[entry_no + 1] do
            before = c.list[entry_no].sum
            entry_no = entry_no + 1
        end
        local entry = c.list[entry_no]
        local to = entry.day - c.first + math.min(1, (want - before) / entry.units)
        at[i] = c.units / 3 / math.max(to - from, 0.05)
        from = to
    end
    return at
end

local function pace(c) return c.units / c.span end

function labels.book(snap, id, C)
    local o = options(C)
    local all = courses(snap, o)
    local c = all[id]
    if not c or c.units < o.LABEL_MIN_UNITS then return nil end
    local book = c.book
    local furthest = book.finished_day and 1 or book.furthest or 0
    if furthest < o.LABEL_FROM or not is_recorded(snap, c.first, c.last) then return nil end
    local is_companion = c.gap >= o.COMPANION_GAP_DAYS and c.span >= o.COMPANION_SPAN_DAYS
    if not is_companion and (not o.LABEL_BY_COURSE or #c.list < o.LABEL_MIN_DAYS) then return nil end
    local paces, starts = {}, {}
    for _, other in ipairs(others(all, c)) do
        if other.units >= o.LABEL_MIN_UNITS then
            paces[#paces + 1], starts[#starts + 1] = pace(other), thirds(other)[1]
        end
    end
    if #paces < o.OTHERS then return nil end
    local function is(key) return { key = key, provisional = furthest < o.LABEL_SETTLED, gap = c.gap } end

    if is_companion then return is("companion") end
    local usual, usual_start = median(paces), median(starts)
    local p = thirds(c)
    -- The harmonic mean of the last two: words over days.
    local rest = 2 / (1 / p[2] + 1 / p[3])
    if p[1] <= o.BURNER_SLOW * usual_start and rest >= o.BURNER_RISE * p[1] then return is("slow_burner") end
    if p[1] < p[2] and p[2] < p[3] and p[3] >= o.TURNER_RISE * p[1] and pace(c) >= usual then
        return is("page_turner")
    end
    local low, high = math.min(p[1], p[2], p[3]), math.max(p[1], p[2], p[3])
    if pace(c) <= o.DEEP_SLOW * usual and high <= o.DEEP_EVEN * low and #c.list >= o.DEEP_REGULAR * c.span then
        return is("deep_dive")
    end
end

return labels
