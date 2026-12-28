-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The lists behind the profile page: All details, what is recorded, a book to choose.
They only say what stands in a list; readingprofile_profile draws and turns them.

    details.home(data)                 All details
    details.book(data, book_id)        one book
    details.last_day(data)             the sittings of the last day with any, or All details
    details.books(data, title, pick)   every book; pick(book_id) instead of its details
    details.copy(data, copy)           which copy of the history; copy(share_safe)
    details.recorded(data)             what is recorded

    data = { snap, book_id|nil, parts, now_ts, say = function(key, values, variant) -> text,
             save_pictures = function(screens) }

    view = { story } for one screen of the story, or { spec, ... } for screen.list, and
        rows[i].open()   what a tap on the row leads to: a view, or nil if it did
                         something by itself
        days[d]()        the same for the days of a month
        beside(step)     the view before (-1) or after (1) this one, or nil

Every figure is one of the snapshot, or a sum or average of those.
]]

local constants = require("readingprofile_constants")
local fit = require("readingprofile_fit")
local heartbeat = require("readingprofile_heartbeat")
local phrases = require("readingprofile_phrases")
local tells = require("readingprofile_tells")

local C = constants.defaults

local details = {}

-- The note under every list, after what a tap does there.
local function foot(data, hint)
    local since = data.snap.first_day and data.say("details.foot", { day = data.snap.first_day })
    return hint and since and hint .. " " .. since or hint or since
end

local function time(data, read_s) return data.say("details.time", { read_s = read_s }) end

local function time_pages(data, item)
    return data.say("details.time_pages", { read_s = item.read_s, pages = item.pages })
end

-- How much of it was on other devices. Less than a minute isn't worth a line.
local function elsewhere(data, sums)
    return (sums.elsewhere_s or 0) >= 60 and time(data, sums.elsewhere_s) or nil
end

local function date(data, day) return data.say("details.date", { day = day }) end

local function title_of(data, book) return book and book.title or data.say("title.other") end

-- Rows in groups; a group without rows leaves no gap.
local function grouped(groups)
    local rows = {}
    for _i, group in ipairs(groups) do
        if rows[1] and group[1] then rows[#rows + 1] = "gap" end
        for _j, row in ipairs(group) do rows[#rows + 1] = row end
    end
    return rows
end

-- A book ------------------------------------------------------------------------

-- What was read in the book today. Nil if it can't be told: a sitting in several
-- books counts as a whole.
local function today_in(snap, book_id)
    local book, sum = snap.books[book_id], { read_s = 0, pages = 0 }
    if book.first_day == snap.today then return book end
    for _i, sitting in ipairs(snap.sittings) do
        if sitting.day == snap.today then
            if (sitting.books or 1) > 1 then return nil end
            if sitting.book_id == book_id then
                sum.read_s, sum.pages = sum.read_s + sitting.read_s, sum.pages + sitting.pages
            end
        end
    end
    return sum.read_s > 0 and sum or nil
end

local function present_sitting(data)
    local last = data.snap.sittings[#data.snap.sittings]
    if last and not last.elsewhere and last.book_id == data.book_id and (last.books or 1) == 1
            and data.now_ts - last.end_ts < C.SITTING_GAP_S then
        return last
    end
    return nil
end

-- Its pace, once it is finished: to look at, and to save.
local function beat_rows(data, book, book_id)
    local item = book.finished_day and heartbeat.screen(book.beat, tells.title(data.snap, book_id, data.book_id),
        function(key, values) return { key, values, 1 } end, C)
    if not item then return {} end
    return { { data.say("details.beat"), go = true, open = function() return { story = item } end },
        { data.say("details.beat_save"), go = true, open = function() data.save_pictures({ item }) end } }
end

-- How its text compares with the books before it, and how long a new one will take.
local function add_fit(data, book_id, row)
    local book, new = data.snap.books[book_id], book_id == data.book_id and data.parts.fit or nil
    if new then row(2, "fit", data.say(new.is_evening and "details.evenings" or "details.some_days", { days = new.days })) end
    local more = new or fit.compare(data.snap, book.text, book.lang, book_id, C)
    row(2, "sentence", more.longer and data.say("details.than", more.longer))
    row(2, "uncommon", more.rarer and data.say("details.than", more.rarer))
end

function details.book(data, book_id)
    local snap, say = data.snap, data.say
    local book, is_open = snap.books[book_id], book_id == data.book_id
    local groups = { {}, {}, {}, {}, {} }
    local function row(group, key, value)
        if value then table.insert(groups[group], { say("details." .. key), value = value }) end
    end
    local sitting, today = is_open and present_sitting(data), today_in(snap, book_id)
    row(1, "sitting", sitting and time_pages(data, sitting))
    row(1, "today", today and time_pages(data, today))
    row(1, "total", time_pages(data, book))
    row(1, "elsewhere", elsewhere(data, book))

    add_fit(data, book_id, row)

    row(3, "days_read", tostring(book.reading_days))
    row(3, "a_day", book.reading_days > 0 and time(data, book.read_s / book.reading_days))
    -- Pages of another screen hold more or less.
    local here_s, pages = tells.here(book)
    row(3, "a_page", pages > 0 and time(data, here_s / pages))

    row(4, "started", book.first_day and date(data, book.first_day))
    row(4, "last_read", book.last_day and date(data, book.last_day))
    if book.finished_day then
        row(4, "finished", date(data, book.finished_day))
    else
        -- What is known of the open book, or of the one that was asked for.
        local rest = data.other and data.other.id == book_id and data.other or nil
        local left, day = is_open and data.parts.left or rest, is_open and data.parts.day or rest and rest.day
        if left and left.left_s then
            row(4, "time_left", say("details.about", { left_s = left.left_s }))
            row(4, "done", day and say("details.around", { day = day.around_day }))
        end
    end

    -- The one of most pages.
    row(5, "font_size", book.sizes and book.sizes[1] and tostring(book.sizes[1].size))
    if book.only_elsewhere then return { spec = { title = title_of(data, book), rows = grouped(groups), foot = foot(data) } } end
    row(5, "marks", tostring((book.highlights or 0) + (book.notes or 0)))
    row(5, "lookups", tostring(book.lookups or 0))
    groups[6] = beat_rows(data, book, book_id)
    return { spec = { title = title_of(data, book), rows = grouped(groups), foot = foot(data) } }
end

function details.books(data, title, pick)
    -- Only what was recorded here can be deleted here.
    local books, rows = pick and data.own.books or data.snap.books, {}
    local ids = {}
    for id, book in pairs(books) do
        -- To delete one, also those that were only looked into.
        if book.read_s > 0 or pick then ids[#ids + 1] = id end
    end
    table.sort(ids, function(a, b)
        local x, y = books[a].last_day or 0, books[b].last_day or 0
        if x ~= y then return x > y end
        return a > b
    end)
    local finished = data.say("details.finished")
    for i, id in ipairs(ids) do
        local book = books[id]
        rows[i] = { title_of(data, book), value = time(data, book.read_s), sub = book.finished_day and finished,
            open = function()
                if pick then return pick(id) end
                return details.book(data, id)
            end }
    end
    return { spec = { title = title or data.say("details.books"), rows = rows, even = true,
        foot = foot(data, not pick and data.say("details.foot_books") or nil) } }
end

-- Days and months -----------------------------------------------------------------

local function weekday_date(data, day)
    return data.say("details.weekday_date", { day = day })
end

local function sittings_of(snap, day)
    local list = {}
    for _i, sitting in ipairs(snap.sittings) do
        if sitting.day == day then list[#list + 1] = sitting end
    end
    return list
end

-- The sittings of a day; nil if they aren't kept one by one any more, or it has none.
local function day_opener(data, day)
    if day < data.snap.today - C.PROFILE_KEEP_SITTINGS_DAYS then return nil end
    local list = sittings_of(data.snap, day)
    if not list[1] then return nil end
    return function()
        local rows = {}
        for i, sitting in ipairs(list) do
            rows[i] = { data.clock(sitting.start_ts, sitting.utc_offset_min), value = time_pages(data, sitting),
                sub = title_of(data, data.snap.books[sitting.book_id]) }
            if sitting.elsewhere then
                rows[i].sub = data.say("details.on_other", { title = tells.title(data.snap, sitting.book_id, data.book_id) })
            end
        end
        -- More than the sum if there were moments too short for a sitting.
        rows[#rows + 1] = "gap"
        rows[#rows + 1] = { data.say("details.total"), value = time_pages(data, data.snap.days[day]) }
        return { spec = { title = weekday_date(data, day), rows = rows, foot = foot(data) } }
    end
end

local function days(data)
    local listed, rows = {}, {}
    for day, entry in pairs(data.snap.days) do
        if entry.read_s > 0 then listed[#listed + 1] = day end
    end
    table.sort(listed, function(a, b) return a > b end)
    for i, day in ipairs(listed) do
        rows[i] = { weekday_date(data, day), value = time(data, data.snap.days[day].read_s),
            open = day_opener(data, day) }
    end
    return { spec = { title = data.say("details.days"), rows = rows, even = true, foot = foot(data) } }
end

-- Day number of the first of a month.
local function first_of(year, month)
    local day = math.floor((year - 1970) * 365.2425) + (month - 1) * 31 - 5
    while true do
        local y, m, d = phrases.civil(day)
        if y == year and m == month and d == 1 then return day end
        day = day + (y * 12 + m < year * 12 + month and 1 or d > 1 and 1 - d or -1)
    end
end

local function month_name(data, name)
    local year, month = name:match("^(%d+)-(%d+)$")
    return data.say("details.month", { month = tonumber(month), year = tonumber(year) })
end

-- names: the months whose days are still known, oldest first.
local function month(data, names, at)
    local snap, year, no = data.snap, names[at]:match("^(%d+)-(%d+)$")
    year, no = tonumber(year), tonumber(no)
    local first = first_of(year, no)
    local count = (no == 12 and first_of(year + 1, 1) or first_of(year, no + 1)) - first
    local heads, marks, openers, full = {}, {}, {}, 1
    for i = 1, 7 do heads[i] = data.weekday_short(i + 3) end -- day 4 was a Monday
    for _day, entry in pairs(snap.days) do full = math.max(full, entry.read_s) end
    for d = 1, count do
        local entry = snap.days[first + d - 1]
        if entry and entry.read_s > 0 then
            marks[d], openers[d] = entry.read_s, day_opener(data, first + d - 1)
        end
    end
    local sum = snap.months[names[at]]
    return { days = openers,
        beside = function(step) return names[at + step] and month(data, names, at + step) end,
        spec = { title = month_name(data, names[at]), folio = names[2] and { at, #names } or nil,
            month = { heads = heads, first = phrases.weekday(first), days = count, marks = marks, full = full },
            rows = { { data.say("details.days_read"), value = tostring(sum.reading_days) },
                { data.say("details.total"), value = time(data, sum.read_s) } },
            foot = foot(data, next(openers) and data.say("details.foot_month") or nil) } }
end

local function months(data)
    local snap, all, known, rows, at = data.snap, {}, {}, {}, {}
    for name, sum in pairs(snap.months) do
        if sum.read_s > 0 then all[#all + 1] = name end
    end
    table.sort(all)
    for _i, name in ipairs(all) do
        -- All of it: a month that has been folded in part would show too little.
        local year, no = name:match("^(%d+)-(%d+)$")
        if first_of(tonumber(year), tonumber(no)) >= snap.today - C.PROFILE_KEEP_DAYS
                or snap.first_day >= snap.today - C.PROFILE_KEEP_DAYS then
            known[#known + 1] = name
            at[name] = #known
        end
    end
    for i = #all, 1, -1 do
        local name = all[i]
        rows[#rows + 1] = { month_name(data, name), value = time(data, snap.months[name].read_s),
            open = at[name] and function() return month(data, known, at[name]) end or nil }
    end
    return { spec = { title = data.say("details.months"), rows = rows, even = true, foot = foot(data) } }
end

-- The rest --------------------------------------------------------------------------

local function total(data)
    local sums, say = data.snap.totals, data.say
    local battery = tells.battery(data.snap)
    local others = elsewhere(data, sums)
    local first = { { say("details.time_read"), value = time(data, sums.read_s) } }
    if others then first[#first + 1] = { say("details.elsewhere"), value = others } end
    first[#first + 1] = { say("details.pages"), value = phrases.number(sums.pages, data.env) }
    first[#first + 1] = { say("details.days_read"), value = tostring(sums.reading_days) }
    local rows = grouped({
        first,
        { { say("details.books_read"), value = tostring(sums.books) },
            { say("details.books_finished"), value = tostring(sums.finished) } },
        { data.snap.first_day and { say("details.started"), value = date(data, data.snap.first_day) } or nil },
        { battery and { say("details.battery"), value = say("details.about", { left_s = battery.read_s }) } or nil },
    })
    return { spec = { title = say("details.total"), rows = rows, foot = foot(data) } }
end

function details.home(data)
    local rows = {}
    local function row(key, open)
        rows[#rows + 1] = { data.say("details." .. key), go = true, open = open }
    end
    if data.book_id and data.snap.books[data.book_id] then
        row("book", function() return details.book(data, data.book_id) end)
    end
    if data.snap.first_day then
        row("books", function() return details.books(data) end)
        row("months", function() return months(data) end)
        row("days", function() return days(data) end)
    end
    row("total", function() return total(data) end)
    return { spec = { title = data.say("details.title"), rows = rows, foot = foot(data) } }
end

function details.last_day(data)
    local last = data.snap.sittings[#data.snap.sittings]
    local open = last and day_opener(data, last.day)
    return open and open() or details.home(data)
end

function details.copy(data, copy)
    return { spec = { title = data.say("menu.copy"), rows = {
        { data.say("menu.copy_all"), go = true, open = function() copy(false) end },
        { data.say("menu.copy_safe"), go = true, open = function() copy(true) end },
    } } }
end

function details.recorded(data)
    local rows = {}
    for _i, part in ipairs({ { "kept", 5 }, { "never", 1 }, { "sent", 1 } }) do
        rows[#rows + 1] = { data.say("what." .. part[1]), kind = "head" }
        for i = 1, part[2] do rows[#rows + 1] = { data.say("what." .. part[1] .. i), kind = "text" } end
    end
    return { spec = { title = data.say("menu.what"), rows = rows } }
end

return details
