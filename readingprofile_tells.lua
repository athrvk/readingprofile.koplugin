-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Tellings: small true things about this reader, one a day.
Works on a snapshot of the tally. Pure: no KOReader imports, no clock.

    tells.of(snap, extra, C) -> { { id, key, values, tier, figure }, ... }
        those that hold today, in the order of tells.LIST
        extra = { book_id|nil, speeds = { speed, ... }, adjective|nil, noun|nil }
    tells.pick(list, told, today, used, C) -> tell | nil, told
    tells.second(list, told, today, used, C) -> tell | nil, told
        one more for the same day, only if it is fresh; after pick
        told = { day, id, seen = { [id] = day } }     used = { [figure] = true }
    tells.title(snap, id, open_id)      the title; without one nil for the open book,
                    false for another: then phrases don't say "this book"
    tells.LIST      every telling with its minimums, for tests and tuning

The words are in readingprofile_phrases.lua under tell.<key>. The rules, and what
each value means: docs/contracts-profile.md, "Tellings".
]]

local compare = require("readingprofile_compare")
local constants = require("readingprofile_constants")
local finish = require("readingprofile_finish")
local labels = require("readingprofile_labels")
local phrases = require("readingprofile_phrases")

local tells = {}

local DAY_S = 86400
local PERIOD_DAYS = 90
-- An id is forgotten this long after it was last shown.
local FORGET_DAYS = 90
-- Below this the plugin saw the book from its start.
local FROM_START = 0.02
-- A kind of telling rests this long, as long as others hold.
local KEY_REST_DAYS = 4
-- And never the very same one on two days running: better none.
local REST_DAYS = 1
-- As in the tally: a day starts at 4 in the morning.
local DAY_START_S = 14400
local WEEKS_DAYS = 28
-- The first hour of such a day, when some are still up.
local SMALL_HOURS_S = 3600

-- Helpers -------------------------------------------------------------------------

local function round(value)
    return math.floor(value + 0.5)
end

-- Of two in the middle, the lower one.
local function median(values)
    table.sort(values)
    return values[math.floor((#values + 1) / 2)]
end

-- A sum over days, from `from` to `to`.
local function sum(snap, from, to, field)
    local total = 0
    for day = from, to do
        local entry = snap.days[day]
        total = total + (entry and entry[field] or 0)
    end
    return total
end

local function is_reading(snap, day)
    local entry = snap.days[day]
    return entry ~= nil and entry.reading
end

local function is_recorded(snap, day)
    local entry = snap.days[day]
    return entry ~= nil and entry.recorded
end

-- Counting sittings that began on these days, oldest first.
local function sittings_of(snap, from, to)
    local list = {}
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= from and sitting.day <= to then list[#list + 1] = sitting end
    end
    return list
end

local function sittings_before_today(snap)
    return sittings_of(snap, snap.today - PERIOD_DAYS, snap.today - 1)
end

local function start_hour(sitting)
    return math.floor((sitting.start_ts + 60 * (sitting.utc_offset_min or 0)) % DAY_S / 3600)
end

-- The two hours in a row, also over midnight, in which most of these began.
local function busiest_hours(list)
    local count = {}
    for _, sitting in ipairs(list) do
        local hour = start_hour(sitting)
        count[hour] = (count[hour] or 0) + 1
    end
    local best, best_from = 0, nil
    for hour = 0, 23 do
        local n = (count[hour] or 0) + (count[(hour + 1) % 24] or 0)
        if n > best then best, best_from = n, hour end
    end
    return best, best_from, best_from and (best_from + 2) % 24
end

local function last_ones(list, n)
    local out = {}
    for i = math.max(1, #list - n + 1), #list do out[#out + 1] = list[i] end
    return out
end

-- Books by the last sitting in each, the latest first.
local function books_by_sitting(snap, list)
    local ids, known = {}, {}
    for i = #list, 1, -1 do
        local id = list[i].book_id
        if not known[id] and snap.books[id] then
            known[id] = true
            ids[#ids + 1] = id
        end
    end
    return ids
end

function tells.title(snap, id, open_id)
    local title = snap.books[id] and snap.books[id].title
    if type(title) == "string" and title:find("%S") then return title end
    if id == open_id then return nil end
    return false
end

-- The title if it was one book only.
local function only_title(snap, books, id, extra)
    if books ~= 1 or not snap.books[id] then return nil end
    return tells.title(snap, id, extra.book_id)
end

-- What was read of it on this device: seconds and pages.
function tells.here(sums)
    return sums.read_s - (sums.elsewhere_s or 0), sums.pages - (sums.elsewhere_pages or 0)
end

-- The book that is open, or else the one read last on this device.
local function the_book(snap, book_id)
    if book_id and snap.books[book_id] then return snap.books[book_id], book_id end
    local newest
    for id, book in pairs(snap.books) do
        local day, best = book.last_day or 0, newest and snap.books[newest].last_day or 0
        if not book.only_elsewhere and (not newest or day > best or day == best and id > newest) then newest = id end
    end
    if not newest then return nil end
    -- Several on that day: a sitting knows which came last.
    for i = #snap.sittings, 1, -1 do
        local book = snap.books[snap.sittings[i].book_id]
        if book and not book.only_elsewhere and book.last_day == snap.books[newest].last_day then
            return book, snap.sittings[i].book_id
        end
    end
    return snap.books[newest], newest
end

-- How many books were finished, and the last one.
local function finished_books(snap)
    local last
    for id, book in pairs(snap.books) do
        local day = book.finished_day
        if day then
            local best = last and snap.books[last].finished_day
            if not last or day > best or day == best and id > last then last = id end
        end
    end
    return snap.totals.finished, last and snap.books[last], last
end

-- The same date one month or one year earlier, or nil: there is no 31 June.
local function month_before(day)
    local _, _, date = phrases.civil(day)
    local _, _, length = phrases.civil(day - date)
    return date <= length and day - length or nil
end

local function year_before(day)
    local year, month, date = phrases.civil(day)
    for _, back in ipairs({ 365, 366 }) do
        local y, m, d = phrases.civil(day - back)
        if y == year - 1 and m == month and d == date then return day - back end
    end
end

-- Whole weeks that end yesterday.
local function whole_weeks(snap, most)
    return math.min(most, math.floor((snap.today - snap.first_day) / 7))
end

--[[
The largest of `steps` that a growing total passed on one of the `days` days
before today, and that day. `of_day(entry)` is what a day added to the total.
]]
local function just_passed(snap, total, steps, days, of_day)
    for day = snap.today, snap.today - days, -1 do
        local before = total - (snap.days[day] and of_day(snap.days[day]) or 0)
        if day < snap.today then
            for i = #steps, 1, -1 do
                if before < steps[i] and total >= steps[i] then return steps[i], day, i end
            end
        end
        total = before
    end
end

-- Units in languages that are written with words.
local function words_so_far(snap)
    local units = 0
    for lang, sums in pairs(snap.langs) do
        if phrases.languages[lang] then units = units + sums.units end
    end
    return units
end

-- The known books were counted in English: another language needs more words, or fewer.
local function is_all_english(snap)
    for lang, sums in pairs(snap.langs) do
        if lang ~= "en" and sums.units > 0 then return false end
    end
    return true
end

-- Two digits, rounded down.
local function two_digits(units)
    local step = 10 ^ (#string.format("%d", units) - 2)
    return math.floor(units / step) * step
end

local function recent_sittings(snap)
    return sittings_of(snap, snap.today - WEEKS_DAYS, snap.today - 1)
end

local function calendar_day(ts, sitting)
    return math.floor((ts + 60 * (sitting.utc_offset_min or 0)) / DAY_S)
end

-- Seconds since the sitting's day began, at 4 in the morning.
local function into_day(ts, sitting)
    return ts + 60 * (sitting.utc_offset_min or 0) - DAY_START_S - sitting.day * DAY_S
end

-- The books read here from the first page to the last.
local function whole_books(snap)
    local ids = {}
    for id, book in pairs(snap.books) do
        if book.finished_day and book.finished_day < snap.today
            and (book.first_seen_progress or 1) < FROM_START and book.read_s > 0 then ids[#ids + 1] = id end
    end
    table.sort(ids)
    return ids
end

-- The tellings ----------------------------------------------------------------------

--[[
{ key, tier, figure, day, min, holds = function(snap, min, extra, C) -> values, book_id }
    tier     1 news, 2 rare, 3 what is always true
    figure   what it shows: no other screen may say the same
    day      the first day on which it can appear
    min      its minimums, all (tune)
A book_id is given by the tellings that are about one book.
]]
local LIST = {}
tells.LIST = LIST

local function add(key, tier, figure, day, min, holds)
    LIST[#LIST + 1] = { key = key, tier = tier, figure = figure, day = day, min = min, holds = holds }
end

-- News

local function passed(field)
    return function(snap, min, extra)
        local book, id = the_book(snap, extra.book_id)
        local day = book and book[field]
        if not day or book.finished_day or day > snap.today or day < snap.today - min.days then return nil end
        return { title = tells.title(snap, id, extra.book_id), day = day }, id
    end
end
add("half", 1, "place", 2, { days = 2 }, passed("half_day"))
add("tenth", 1, "place", 2, { days = 2 }, passed("tenth_day"))

add("firstbook", 1, "finished", 2, { days = 7 }, function(snap, min, extra)
    local count, book, id = finished_books(snap)
    local ago = book and snap.today - book.finished_day
    if count ~= 1 or not ago or ago < 1 or ago > min.days then return nil end
    return { title = tells.title(snap, id, extra.book_id), day = book.finished_day }, id
end)

add("back", 1, "gap", 9, { gap = 8, days = 2 }, function(snap, min)
    for day = snap.today, math.max(snap.first_day, snap.today - min.days), -1 do
        if is_reading(snap, day) then
            local before = day - 1
            while is_recorded(snap, before) and not is_reading(snap, before) do before = before - 1 end
            if day - before >= min.gap and is_reading(snap, before) then
                return { days = day - before, day = before }
            end
        end
    end
end)

add("month", 1, "month", 29, {}, function(snap, _, extra)
    local day = month_before(snap.today)
    local list = day and sittings_of(snap, day, day) or {}
    if #list == 0 then return nil end
    local read_s, most = 0, 1
    for _, sitting in ipairs(list) do
        read_s, most = read_s + sitting.read_s, math.max(most, sitting.books or 1)
    end
    local ids = books_by_sitting(snap, list)
    local books = math.max(#ids, most)
    return { read_s = read_s, books = books, title = only_title(snap, books, ids[1], extra) }
end)

add("year", 1, "year", 366, {}, function(snap)
    local day = year_before(snap.today)
    if not day or not is_reading(snap, day) then return nil end
    return { read_s = snap.days[day].read_s }
end)

add("hours", 1, "hours", 2, { days = 3, steps = { 10, 25, 50, 100, 250, 500, 1000, 2500 } }, function(snap, min)
    local n, day = just_passed(snap, snap.totals.read_s / 3600, min.steps, min.days,
        function(entry) return entry.read_s / 3600 end)
    return n and { n = n, day = day, first_day = snap.first_day }
end)

add("pages", 1, "pages", 2, { days = 3, steps = { 1000, 2500, 5000, 10000, 25000, 50000, 100000 } }, function(snap, min)
    local n, day = just_passed(snap, snap.totals.pages, min.steps, min.days, function(entry) return entry.pages end)
    return n and { n = n, day = day, first_day = snap.first_day }
end)

add("nth", 1, "nth", 2, { days = 3, steps = { 10, 25, 50, 100, 250, 500, 1000 } }, function(snap, min, extra)
    local list, is_step = snap.sittings, {}
    for _, n in ipairs(min.steps) do is_step[n] = true end
    for i = #list, 1, -1 do
        local sitting, n = list[i], snap.totals.sittings - #list + i
        if sitting.day < snap.today - min.days then return nil end
        if is_step[n] and sitting.day < snap.today and not sitting.open then
            return { n = n, day = calendar_day(sitting.start_ts, sitting), read_s = sitting.read_s,
                books = sitting.books, title = only_title(snap, sitting.books, sitting.book_id, extra) }
        end
    end
end)

-- Rare

add("share", 2, "share", 2, { gain = 0.1, days = 7 }, function(snap, min, extra)
    local gains, best = {}, nil
    for _, sitting in ipairs(sittings_of(snap, snap.today - min.days, snap.today - 1)) do
        local key = sitting.day .. ":" .. sitting.book_id
        local one = gains[key] or { gain = 0, day = sitting.day, book_id = sitting.book_id }
        gains[key] = one
        one.gain = one.gain + (sitting.gain or 0)
        -- Of equals the later day.
        if not best or one.gain >= best.gain then best = one end
    end
    if not best or not snap.books[best.book_id] or best.gain < min.gain - 1e-9 then return nil end
    return { percent = math.min(100, round(100 * best.gain)), title = tells.title(snap, best.book_id, extra.book_id),
        day = best.day }, best.book_id
end)

--[[
Whether these were read in turn: at some moment all of them had been begun, and
each was read then or later. `ids`: books that have a sitting in `list`.
]]
local function are_in_turn(list, ids)
    local wanted, first, last = {}, {}, {}
    for _, id in ipairs(ids) do wanted[id] = true end
    for i, sitting in ipairs(list) do
        local id = sitting.book_id
        if wanted[id] then first[id], last[id] = first[id] or i, i end
    end
    local begun, ended = 0, math.huge
    for id in pairs(wanted) do begun, ended = math.max(begun, first[id]), math.min(ended, last[id]) end
    return begun <= ended
end

add("two", 2, "books", 2, { books = 2, days = 7 }, function(snap, min, extra)
    local ids, list = {}, sittings_of(snap, snap.today - min.days + 1, snap.today)
    -- One finished and the next begun aren't two at once.
    for _, id in ipairs(books_by_sitting(snap, list)) do
        if not snap.books[id].finished_day then ids[#ids + 1] = id end
    end
    if #ids < min.books then return nil end
    return { n = #ids, at_once = are_in_turn(list, ids), title = tells.title(snap, ids[1], extra.book_id),
        title2 = tells.title(snap, ids[2], extra.book_id) }
end)

add("slept", 2, "slept", 8, { recorded = 7, pages = 3 }, function(snap, min)
    local n = sum(snap, snap.today - 7, snap.today - 1, "slept")
    if snap.totals.recorded_days < min.recorded or n < min.pages then return nil end
    return { n = n }
end)

add("longday", 2, "longday", 15, { recorded = 14, days = 3 }, function(snap, min)
    if snap.totals.recorded_days < min.recorded then return nil end
    local best
    for day = snap.today - PERIOD_DAYS, snap.today - 1 do
        if is_reading(snap, day) and (not best or snap.days[day].read_s > snap.days[best].read_s) then best = day end
    end
    if not best or best < snap.today - min.days then return nil end
    -- Today isn't told yet, but it may already be longer.
    if is_reading(snap, snap.today) and snap.days[snap.today].read_s > snap.days[best].read_s then return nil end
    return { read_s = snap.days[best].read_s, day = best, so_far = snap.day_no <= PERIOD_DAYS }
end)

add("finished", 2, "finished", 2, { books = 2, days = 14 }, function(snap, min, extra)
    local count, book, id = finished_books(snap)
    local ago = book and snap.today - book.finished_day
    if count < min.books or not ago or ago < 1 or ago > min.days then return nil end
    return { n = count, title = tells.title(snap, id, extra.book_id), day = snap.first_day }
end)

add("classic", 2, "words", 2, { days = 3 }, function(snap, min)
    if not is_all_english(snap) then return nil end
    local steps = {}
    for i, book in ipairs(phrases.known) do steps[i] = book[2] end
    local _, day, i = just_passed(snap, words_so_far(snap), steps, min.days, function(entry)
        local units = 0
        for id, sums in pairs(entry.books or {}) do
            local book = snap.books[id]
            if book and phrases.languages[book.lang] then units = units + sums.units end
        end
        return units
    end)
    return i and { known = phrases.known[i][1], words = phrases.known[i][2], day = day }
end)

add("quickest", 2, "quickest", 2, { books = 3, days = 60 }, function(snap, min, extra)
    local ids, best = whole_books(snap), nil
    for _, id in ipairs(ids) do
        if not best or snap.books[id].read_s < snap.books[best].read_s then best = id end
    end
    local book = snap.books[best]
    if #ids < min.books or #ids ~= snap.totals.finished or book.finished_day < snap.today - min.days then return nil end
    return { title = tells.title(snap, best, extra.book_id), read_s = book.read_s, n = #ids }, best
end)

add("longest", 2, "longest", 2, { books = 3, days = 60, units = 1000 }, function(snap, min, extra)
    local ids, best = whole_books(snap), nil
    for _, id in ipairs(ids) do
        -- Characters can't be compared with words.
        if not phrases.languages[snap.books[id].lang] then return nil end
        if not best or snap.books[id].units > snap.books[best].units then best = id end
    end
    local book = snap.books[best]
    if #ids < min.books or #ids ~= snap.totals.finished or book.finished_day < snap.today - min.days
        or book.units < min.units then return nil end
    return { title = tells.title(snap, best, extra.book_id), words = two_digits(book.units), n = #ids }, best
end)

add("slowstart", 2, "slowstart", 15, { read_in = 7 }, function(snap, min, extra, C)
    local book, id = the_book(snap, extra.book_id)
    if not book or book.finished_day or book.last_day < snap.today - min.read_in then return nil end
    local slow = labels.slow_start(snap, id, C)
    return slow and { title = tells.title(snap, id, extra.book_id), days = slow.days, usual_days = slow.usual_days,
        is_chapter = slow.key == "slow_chapter", is_past_opening = slow.key == "slower" }, id
end)
-- What is always true

add("stop", 3, "stop", 8, { sittings = 20, share = 0.5, chance = 3 }, function(snap, min)
    local known = {}
    for _, sitting in ipairs(sittings_before_today(snap)) do
        -- Where one that still goes on will stop, nobody knows.
        if sitting.at_chapter_end ~= nil and not sitting.open then known[#known + 1] = sitting end
    end
    if #known < min.sittings then return nil end
    local k = 0
    for _, sitting in ipairs(last_ones(known, min.sittings)) do
        if sitting.at_chapter_end then k = k + 1 end
    end
    local from, to = snap.today - PERIOD_DAYS, snap.today - 1
    local pages = sum(snap, from, to, "text_pages")
    if pages <= 0 then return nil end
    -- With short chapters many sittings end at one by chance.
    local share, by_chance = k / min.sittings, sum(snap, from, to, "end_pages") / pages
    if share < min.share or share < min.chance * by_chance - 1e-9 then return nil end
    return { k = k, n = min.sittings }
end)

add("again", 3, "again", 8, { units = 20000, share = 0.03 }, function(snap, min)
    local from, to = snap.today - PERIOD_DAYS, snap.today - 1
    local k, n = sum(snap, from, to, "again"), sum(snap, from, to, "pages")
    -- Pages turned back to count as read again but not as pages read: k may even pass n.
    if sum(snap, from, to, "units") < min.units or n == 0 or k / n < min.share or 2 * k > n then return nil end
    return { k = k, n = n, one_in = math.floor(n / k + 0.5) }
end)

add("weekday", 3, "weekday", 29, { recorded = 28, weeks = 12, share = 0.2, lead = 1.25 }, function(snap, min, extra)
    if snap.totals.recorded_days < min.recorded or extra.noun == "weekend" then return nil end
    local weeks, all, by_day = whole_weeks(snap, min.weeks), 0, { 0, 0, 0, 0, 0, 0, 0 }
    for day = snap.today - 7 * weeks, snap.today - 1 do
        local entry = snap.days[day]
        if entry then
            local at = phrases.weekday(day)
            by_day[at], all = by_day[at] + entry.read_s, all + entry.read_s
        end
    end
    local best, second = 1, 0
    for at = 2, 7 do
        if by_day[at] > by_day[best] then
            best, second = at, by_day[best]
        else
            second = math.max(second, by_day[at])
        end
    end
    if all <= 0 or by_day[best] / all < min.share or by_day[best] < min.lead * second then return nil end
    -- Day 4 was a Monday.
    return { day = best + 3, percent = round(100 * by_day[best] / all), weeks = weeks }
end)

add("weekend", 3, "weekend", 29, { recorded = 28, weeks = 12, times = 1.5, less_s = 150 }, function(snap, min, extra)
    if snap.totals.recorded_days < min.recorded or extra.noun == "weekend" then return nil end
    local read_s, days = { [true] = 0, [false] = 0 }, { [true] = 0, [false] = 0 }
    for day = snap.today - 7 * whole_weeks(snap, min.weeks), snap.today - 1 do
        if is_recorded(snap, day) then
            local free = phrases.weekday(day) >= 6
            read_s[free], days[free] = read_s[free] + snap.days[day].read_s, days[free] + 1
        end
    end
    if days[true] == 0 or days[false] == 0 then return nil end
    local free_s, work_s = read_s[true] / days[true], read_s[false] / days[false]
    local more_s, less_s = math.max(free_s, work_s), math.min(free_s, work_s)
    if less_s < min.less_s or more_s < min.times * less_s then return nil end
    -- "About 5 minutes against about 5 minutes" says nothing.
    if phrases.rough(more_s) == phrases.rough(less_s) then return nil end
    return { is_weekend = free_s > work_s, more_s = more_s, less_s = less_s }
end)

add("begin", 3, "begin", 5, { sittings = 10, most = 20, share = 0.5, read_in = 7 }, function(snap, min)
    local list = last_ones(sittings_before_today(snap), min.most)
    if #list < min.sittings or list[#list].day < snap.today - min.read_in then return nil end
    local k, from, to = busiest_hours(list)
    if k / #list < min.share then return nil end
    return { k = k, n = #list, from = from, to = to }
end)

add("long", 3, "begin", 15, { sittings = 30, k = 7, n = 10 }, function(snap, min)
    local list = sittings_before_today(snap)
    if #list < min.sittings then return nil end
    table.sort(list, function(a, b)
        if a.read_s ~= b.read_s then return a.read_s > b.read_s end
        return a.start_ts < b.start_ts
    end)
    local longest = {}
    for i = 1, min.n do longest[i] = list[i] end
    local k, from, to = busiest_hours(longest)
    if k < min.k then return nil end
    return { k = k, from = from, to = to }
end)

add("lookups", 3, "lookups", 5, { units = 20000, least = 1, more = 1.5, less = 0.67 }, function(snap, min, extra)
    local book, id = the_book(snap, extra.book_id)
    if not book or book.units < min.units then return nil end
    local lookups, units = 0, 0
    for other_id, other in pairs(snap.books) do
        if other_id ~= id and other.lang == book.lang then
            lookups, units = lookups + (other.lookups or 0), units + other.units
        end
    end
    if units < min.units then return nil end
    local here, usual = 10000 * (book.lookups or 0) / book.units, 10000 * lookups / units
    if here < min.least or usual < min.least then return nil end
    if here / usual < min.more and here / usual > min.less then return nil end
    if round(here) == round(usual) then return nil end
    return { title = tells.title(snap, id, extra.book_id), here = round(here), usual = round(usual) }, id
end)

add("pace", 3, "pace", 3, { times = 1.15 }, function(snap, min, extra, C)
    local list = {}
    for _, speed in ipairs(extra.speeds or {}) do
        if phrases.languages[speed.lang] and finish.settled(snap, speed, C) then list[#list + 1] = speed end
    end
    table.sort(list, function(a, b)
        local ours, theirs = snap.langs[a.lang].units, snap.langs[b.lang].units
        if ours ~= theirs then return ours > theirs end
        return a.lang < b.lang
    end)
    local fast, slow = list[1], list[2]
    if not slow or phrases.languages[fast.lang] == phrases.languages[slow.lang] then return nil end
    if fast.wpm < slow.wpm then fast, slow = slow, fast end
    if fast.wpm < min.times * slow.wpm then return nil end
    return { lang = fast.lang, wpm = round(fast.wpm), lang2 = slow.lang, wpm2 = round(slow.wpm) }
end)

add("words", 3, "words", 2, { units = 20000 }, function(snap, min)
    local units = words_so_far(snap)
    if units < min.units then return nil end
    return { words = two_digits(units), day = snap.first_day }
end)

add("chapters", 3, "chapters", 8, { chapters = 3 }, function(snap, min)
    local n = sum(snap, snap.today - 7, snap.today - 1, "end_pages")
    return n >= min.chapters and { n = n } or nil
end)

-- With the label it says more: that the book lay for a while, and was taken up again.
add("companion", 3, "companion", 22, { days = 21, read_in = 7 }, function(snap, min, extra, C)
    local book, id = the_book(snap, extra.book_id)
    if not book or book.finished_day or (book.first_seen_progress or 1) >= FROM_START then return nil end
    local days = snap.today - book.first_day
    if days < min.days or book.last_day < snap.today - min.read_in then return nil end
    local label = labels.book(snap, id, C)
    return { title = tells.title(snap, id, extra.book_id), day = book.first_day, days = days,
        gap = label and label.key == "companion" and label.gap or nil }, id
end)

add("marks", 3, "marks", 2, { marks = 5 }, function(snap, min, extra)
    local book, id = the_book(snap, extra.book_id)
    if not book or (book.highlights or 0) < min.marks then return nil end
    return { n = book.highlights, title = tells.title(snap, id, extra.book_id) }, id
end)

add("usual", 3, "usual", 11, { days = 10, of = 28 }, function(snap, min)
    local lengths = {}
    for day = snap.today - min.of, snap.today - 1 do
        if is_reading(snap, day) then lengths[#lengths + 1] = snap.days[day].read_s end
    end
    if #lengths < min.days then return nil end
    return { read_s = median(lengths) }
end)

-- The largest known book that the total has passed.
add("asmany", 3, "words", 2, {}, function(snap)
    if not is_all_english(snap) then return nil end
    local units, best = words_so_far(snap), nil
    for _, book in ipairs(phrases.known) do
        if units >= book[2] then best = book end
    end
    if not best then return nil end
    return { known = best[1], book_words = best[2], words = two_digits(units), times = math.floor(units / best[2]) }
end)

add("late", 3, "late", 8, { sittings = 10, from_h = 22 }, function(snap, min)
    local list, best, best_s = recent_sittings(snap), nil, nil
    for _, sitting in ipairs(list) do
        local s = into_day(sitting.end_ts or sitting.start_ts, sitting)
        if not best or s > best_s then best, best_s = sitting, s end
    end
    if #list < min.sittings or best_s < min.from_h * 3600 - DAY_START_S then return nil end
    for _, sitting in ipairs(sittings_of(snap, snap.today - WEEKS_DAYS, snap.today)) do
        -- Up late or up early? With a start in the small hours nobody knows.
        -- And today isn't told yet, but may already be later.
        if into_day(sitting.start_ts, sitting) < SMALL_HOURS_S
            or into_day(sitting.end_ts or sitting.start_ts, sitting) > best_s then return nil end
    end
    return { at = math.floor((best_s + DAY_START_S) % DAY_S / 60), day = calendar_day(best.end_ts, best) }
end)

add("early", 3, "early", 8, { sittings = 10, before_h = 9 }, function(snap, min)
    local list, best, best_s = recent_sittings(snap), nil, nil
    for _, sitting in ipairs(list) do
        local s = into_day(sitting.start_ts, sitting)
        if not best or s < best_s then best, best_s = sitting, s end
    end
    if #list < min.sittings or best_s < SMALL_HOURS_S or best_s >= min.before_h * 3600 - DAY_START_S then return nil end
    for _, sitting in ipairs(sittings_of(snap, snap.today - WEEKS_DAYS, snap.today)) do
        -- One after midnight would be earlier by the clock, and so may today's be.
        local s = into_day(sitting.start_ts, sitting)
        if s >= DAY_S - DAY_START_S or s < best_s then return nil end
    end
    return { at = math.floor((best_s + DAY_START_S) / 60), day = calendar_day(best.start_ts, best) }
end)

add("days30", 3, "days", 31, { days = 10 }, function(snap, min, extra)
    -- The steady reader's type says much the same.
    if extra.adjective == "steady" then return nil end
    local function count(from, to)
        local n = 0
        for day = from, to do
            if not is_recorded(snap, day) then return nil end
            if is_reading(snap, day) then n = n + 1 end
        end
        return n
    end
    local n = count(snap.today - 30, snap.today - 1)
    if not n or n < min.days then return nil end
    return { n = n, before = count(snap.today - 60, snap.today - 31) }
end)

add("sitpages", 3, "sitpages", 8, { sittings = 10, pages = 3 }, function(snap, min)
    local counts = {}
    for i, sitting in ipairs(recent_sittings(snap)) do counts[i] = sitting.pages end
    if #counts < min.sittings then return nil end
    local pages = median(counts)
    return pages >= min.pages and { pages = pages } or nil
end)

add("bookhours", 3, "bookhours", 5, { read_s = 3 * 3600, weeks = 4, read_in = 7 }, function(snap, min, extra)
    local book, id = the_book(snap, extra.book_id)
    -- With one book it is all of the reading, and the week tells that.
    if not book or snap.totals.books < 2 or book.finished_day or book.read_s < min.read_s
        or book.last_day < snap.today - min.read_in then return nil end
    local weeks = {}
    for i = 1, whole_weeks(snap, 12) do
        weeks[i] = sum(snap, snap.today - 7 * i, snap.today - 7 * i + 6, "read_s")
    end
    local week_s = #weeks >= min.weeks and median(weeks) or 0
    return { read_s = book.read_s, title = tells.title(snap, id, extra.book_id), days = book.reading_days,
        week_s = week_s >= 1800 and week_s or nil }, id
end)

add("weekago", 3, "weekago", 8, {}, function(snap, _, extra)
    local day = snap.today - 7
    if not is_reading(snap, day) then return nil end
    local list, most = sittings_of(snap, day, day), 0
    for _, sitting in ipairs(list) do most = math.max(most, sitting.books or 1) end
    local ids = books_by_sitting(snap, list)
    local books = math.max(#ids, most)
    return { read_s = snap.days[day].read_s, pages = snap.days[day].pages, books = books,
        title = only_title(snap, books, ids[1], extra) }
end)

add("rate", 3, "rate", 3, { read_s = 2 * 3600, pages = 50, read_in = 7 }, function(snap, min, extra)
    local book, id = the_book(snap, extra.book_id)
    if not book or book.last_day < snap.today - min.read_in then return nil end
    local read_s, pages = tells.here(book)
    if read_s < min.read_s or pages < min.pages then return nil end
    return { n = round(3600 * pages / read_s), title = tells.title(snap, id, extra.book_id), pages = pages }, id
end)

-- How it goes. The figures are differences that readingprofile_compare has proven.

local function percent_of(d)
    return round(100 * (math.exp(math.abs(d)) - 1))
end

-- Whether all that was read is written with words.
local function has_words_only(snap)
    for lang, sums in pairs(snap.langs) do
        if not phrases.languages[lang] and sums.units > 0 then return false end
    end
    return true
end

-- Only this way round. "The later pages take longer" would sound like tiredness, which we can't know.
add("firstpages", 3, "firstpages", 15, { sittings = 20, least = 0.04, weight = 30 }, function(snap, min)
    local d = compare.proven(snap.first_pages, min.sittings, min.least, min.weight)
    return d and d > 0 and { percent = percent_of(d), n = snap.first_pages[1],
        words = has_words_only(snap) and 1000 or nil } or nil
end)

-- Only where they take longer. The other way round would be chance, or a list of names.
add("uncommon", 3, "uncommon", 15, { sittings = 20, least = 0.03, weight = 30 }, function(snap, min)
    local d = compare.proven(snap.uncommon, min.sittings, min.least, min.weight)
    return d and d > 0 and { percent = percent_of(d), n = snap.uncommon[1] } or nil
end)

--[[
The first two days with a book against its other days, days without it left aside. Only
if they have more: a book is often begun late in the evening, so less says little.
]]
add("firstdays", 3, "firstdays", 29, { books = 8, days = 5, least = 0.22, weight = 8, day_s = 120, most = 1.5 },
    function(snap, min)
        local books, listed = {}, {}
        for day in pairs(snap.days) do listed[#listed + 1] = day end
        table.sort(listed)
        for _, day in ipairs(listed) do
            for id, part in pairs(snap.days[day].books or {}) do
                local book = snap.books[id]
                if book and (book.first_seen_progress or 1) < FROM_START and snap.days[book.first_day]
                    and (part.read_s or 0) - (part.elsewhere_s or 0) >= min.day_s and part.units > 0 then
                    books[id] = books[id] or {}
                    table.insert(books[id], math.log(part.units))
                end
            end
        end
        local sums
        for _, logs in pairs(books) do
            -- The last day ends where the book does, or isn't over yet.
            local n = #logs - 1
            if n >= min.days then
                local others = 0
                for i = 3, n do others = others + logs[i] end
                sums = compare.add(sums, (logs[1] + logs[2]) / 2 - others / (n - 2), min.most)
            end
        end
        local d = compare.proven(sums, min.books, min.least, min.weight)
        return d and d > 0 and { percent = 5 * round(percent_of(d) / 5), n = sums[1] } or nil
    end)

-- The size of nearly all pages of a book, or nil.
local function letters_of(book, min)
    local main, pages = book.sizes and book.sizes[1], 0
    for _, one in ipairs(book.sizes or {}) do pages = pages + one.pages end
    return main and pages >= min.pages and main.pages >= min.share * pages and main.size or nil
end

add("letters", 3, "letters", 8, { pages = 50, share = 0.8, books = 3, times = 1.1 }, function(snap, min, extra)
    local book, id = the_book(snap, extra.book_id)
    local size = book and letters_of(book, min)
    if not size then return nil end
    local most, n, is_back = 0, 0, false
    for other_id, other in pairs(snap.books) do
        local theirs = other_id ~= id and other.lang == book.lang and letters_of(other, min)
        if theirs then
            most, n = math.max(most, theirs), n + 1
            -- Begun later, and in between: else it may be a change for good.
            is_back = is_back or other.first_day > book.first_day and other.first_day < book.last_day
        end
    end
    if n < min.books or not is_back or size < min.times * most then return nil end
    return { title = tells.title(snap, id, extra.book_id), size = size, most = most, n = n }, id
end)

add("nightletters", 3, "letters", 8, { days = 8, share = 0.6, against = 0.1 }, function(snap, min, _, C)
    local n, k, smaller = unpack(snap.size_days or { 0, 0, 0 })
    if n < min.days or k < min.share * n or smaller > min.against * n then return nil end
    return { k = k, n = n, from = C.BAND_EVENING_H }
end)

-- About the device: how long a tenth of the battery lasts with a book open.
function tells.battery(snap)
    return snap.battery and { read_s = 36000 / snap.battery.percent, used_h = round(snap.battery.hours),
        percent = round(snap.battery.percent) }
end
add("battery", 3, "battery", 15, {}, tells.battery)

function tells.of(snap, extra, C)
    local list = {}
    if not snap.first_day then return list end
    extra, C = extra or {}, C or constants.defaults
    for _, item in ipairs(LIST) do
        if snap.day_no >= item.day then
            local values, book_id = item.holds(snap, item.min, extra, C)
            -- What was said about a book is remembered by its id, and a book that was never
            -- open here has none that lasts.
            if values and not (type(book_id) == "number" and book_id < 0) then
                list[#list + 1] = { id = book_id and item.key .. ":" .. book_id or item.key, key = item.key,
                    values = values, tier = item.tier, figure = item.figure }
            end
        end
    end
    return list
end

-- Choosing -----------------------------------------------------------------------------

-- Only what makes sense: no days ahead, nothing long gone.
local function clean(told, today)
    told = type(told) == "table" and told or {}
    local seen = {}
    for id, day in pairs(type(told.seen) == "table" and told.seen or {}) do
        if type(id) == "string" and type(day) == "number" and day <= today and day >= today - FORGET_DAYS then
            seen[id] = day
        end
    end
    if type(told.day) ~= "number" or told.day > today or type(told.id) ~= "string" then return { seen = seen } end
    return { day = told.day, id = told.id, seen = seen }
end

local function only(list, wanted)
    local out = {}
    for _, tell in ipairs(list) do
        if wanted(tell) then out[#out + 1] = tell end
    end
    return out
end

local figure_of = {}
for _, item in ipairs(LIST) do figure_of[item.key] = item.figure end

--[[
Those of a kind that wasn't shown on the last few days. Also not one with the
same figure, unless it is news: three of them are about the number of words.
]]
local function rested(list, seen, today)
    local keys, figures = {}, {}
    for id, day in pairs(seen) do
        local key = id:match("^[^:]*")
        local figure = figure_of[key] or key
        if day < today then
            keys[key] = math.max(keys[key] or day, day)
            figures[figure] = math.max(figures[figure] or day, day)
        end
    end
    return only(list, function(tell)
        local day = tell.tier > 1 and figures[tell.figure] or keys[tell.key]
        return not day or today - day > KEY_REST_DAYS
    end)
end

local function is_fresh(tell, seen, today, C)
    return not seen[tell.id] or today - seen[tell.id] >= C.TELL_REPEAT_DAYS
end

-- News before rare things before what is always true; in turn by the date.
local function by_tier(fresh, seen, today)
    local tier = math.huge
    for _, tell in ipairs(fresh) do tier = math.min(tier, tell.tier) end
    fresh = only(fresh, function(tell) return tell.tier == tier end)
    local new = only(fresh, function(tell) return not seen[tell.id] end)
    if #new > 0 then fresh = new end
    return fresh[today % math.max(1, #fresh) + 1]
end

local function choose(list, told, today, C)
    if told.day == today then
        for _, tell in ipairs(list) do
            if tell.id == told.id then return tell end
        end
    end
    local seen = told.seen
    list = only(list, function(tell) return not seen[tell.id] or today - seen[tell.id] > REST_DAYS end)
    local others = rested(list, seen, today)
    if #others > 0 then list = others end
    local fresh = only(list, function(tell) return is_fresh(tell, seen, today, C) end)
    if #fresh > 0 then return by_tier(fresh, seen, today) end
    local oldest
    for _, tell in ipairs(list) do
        if not oldest or seen[tell.id] < seen[oldest.id] then oldest = tell end
    end
    return oldest
end

function tells.pick(list, told, today, used, C)
    used, told = used or {}, clean(told, today)
    local left = only(list, function(tell) return not used[tell.figure] end)
    local tell = choose(left, told, today, C or constants.defaults)
    if not tell then return nil, told end
    told.day, told.id, told.seen[tell.id] = today, tell.id, today
    return tell, told
end

-- `told` is what pick gave: seen[id] = today marks what the day has shown.
function tells.second(list, told, today, used, C)
    used, told, C = used or {}, clean(told, today), C or constants.defaults
    local first = told.day == today and told.id and told.id:match("^[^:]*")
    list = only(list, function(tell) return not used[tell.figure] and tell.key ~= first end)
    for _, tell in ipairs(list) do
        if told.seen[tell.id] == today then return tell, told end
    end
    local tell = by_tier(only(rested(list, told.seen, today), function(one)
        return is_fresh(one, told.seen, today, C)
    end), told.seen, today)
    if tell then told.seen[tell.id] = today end
    return tell, told
end

return tells
