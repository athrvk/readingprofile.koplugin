-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The profile page: which screens, in which order, with which words.
Works on a snapshot of the tally. Pure: no KOReader imports, no clock.

    story.screens(snap, parts, live, memory, C) -> { screen, ... }, memory
        parts = { form, type, tells, left, day, day_why, weeks, recording = bool }
        live  = the open book, nil in the file browser
        memory = what is kept beside the type; the new one is returned, the old
                 one stays as it is. The same input gives the same page

    `tell2` is a second telling. type, best and close come in turn while their
    headlines stay the same.

    story.book(snap, { left, day }, live) -> screen|nil     only that of the book

    screen = { id, label|nil, big, says = { s1, s2|nil }, rows|nil, foot|nil,
               pic|nil, cap|nil, size = "num"|"big"|"mid" }
        label, cap, big, foot, says[i], rows[i][1], rows[i][2]:
            { key, values, variant }, for phrases.text(key, values, env, variant)
        pic = { kind = "rows", rows = { { label = l, n, ..., gap = true|nil }, ... }, full }
                l = { key } or { weekday = day }
            | { kind = "book", marks = { n, ... }, done, part }
            | { kind = "line", from, to }     minutes after midnight
            | { kind = "beat", parts }        see readingprofile_heartbeat

It never writes text itself. The rules: docs/contracts-profile.md, "The story".
]]

local constants = require("readingprofile_constants")
local heartbeat = require("readingprofile_heartbeat")
local phrases = require("readingprofile_phrases")
local tells = require("readingprofile_tells")

local story = {}

local DAY_S = 86400
local BEST_DAYS, BEST_SITTINGS, BEST_FROM_DAY = 90, 3, 8
local USUAL_DAYS = 28
-- Below this the plugin saw the book from its start.
local FROM_START = 0.02
-- Marks in the picture of a book, and what it is cut into without chapters.
local MOST_MARKS, LEAST_PARTS, TWENTIETHS = 80, 8, 20
local CHAPTERS_A_MARK = { 2, 5, 10, 20, 50, 100, 200, 500, 1000 }
-- Of all chapters that could be checked, how many the shown distance must hold.
local CLOSE_SHARE = 2 / 3
-- "Much fuller" needs this many times the usual reading time.
local MUCH_MORE = 1.25
-- The best day of a stretch must lead by this much to be named.
local BEST_DAY_LEAD_S = 60
-- When the parts that need history arrive: recorded days, reading days.
local function still_to_come(C)
    return {
        { left = "more.week1", right = "more.book", days = 7, reading = 3 },
        { left = "more.week2", right = "more.form", days = C.FORM_MIN_DAYS, reading = C.FORM_MIN_READING_DAYS },
        { left = "more.week4", right = "more.type", days = C.TYPE_MIN_DAYS, reading = C.TYPE_MIN_READING_DAYS },
    }
end
local BANDS = { "m", "d", "e", "n" }
local MOST_SCREENS = 7

local function round(value)
    return math.floor(value + 0.5)
end

-- Of two in the middle, the lower one.
local function median(values)
    table.sort(values)
    return values[math.floor((#values + 1) / 2)]
end

local function calendar_day(sitting)
    return math.floor((sitting.start_ts + 60 * (sitting.utc_offset_min or 0)) / DAY_S)
end

local function local_minutes(ts, offset)
    return math.floor((ts + 60 * (offset or 0)) % DAY_S / 60)
end

-- One page --------------------------------------------------------------------------

--[[
What is said on the page so far. `minutes`: lengths that stand on it, in whole
minutes. `used`: figures of tellings that another screen shows. `open_id`: the
open book. `has_usual_sitting`: one is named, and every screen looks at other days.
]]
local Page = {}
Page.__index = Page

local variants_of = {}
for _, entry in ipairs(phrases.list) do variants_of[entry.key] = entry end

-- { key, values, variant } in today's wording, or nil if none fits.
function Page:say(key, values)
    values = values or {}
    local variant, said = phrases.choose(key, values, self.today, self.said)
    if not variant then return nil end
    self.said = said
    for name, kind in variants_of[key][variant][1]:gmatch("{([%w_]+):?([%a_]*)}") do
        if kind == "length" then self.minutes[round(values[name] / 60)] = true end
        if name == "percent" and key:match("^book%.") then self.used.place = true end
        if name == "usual_sitting_s" or name == "sittings" and key == "book.s1"
            or name == "sitting_s" and key:match("^adjective%.") then self.has_usual_sitting = true end
        if name == "books" and key:match("^sofar%.") then self.used.books = true end
    end
    return { key, values, variant }
end

-- Whether it can be said, without saying it.
local function can_say(key, values)
    for i = 1, #(variants_of[key] or {}) do
        if phrases.fits(key, i, values) then return true end
    end
    return false
end

--[[
Of the screens whose headline is the same as on the last day the page was open,
only one is shown, the one that waited longest. New ones are always shown. One
that is alone, with nothing to take turns with, comes every third day.
    now = { [id] = what the headline says }      those that could be shown
    still = { day, now, before, shown = { [id] = day } }, kept in the memory
Gives { [id] = true } and the new `still`.
]]
local TURN = { "best", "type", "close" }
local ALONE_DAYS = 3

local function take_turns(still, now, today)
    still = type(still) == "table" and still or {}
    local function a_table(value) return type(value) == "table" and value or {} end
    local before = a_table(still.day == today and still.before or still.now)
    local after, shown, visible, oldest, count = {}, {}, {}, nil, 0
    for _, id in ipairs(TURN) do
        local day = a_table(still.shown)[id]
        shown[id] = type(day) == "number" and day <= today and day or nil
        after[id] = now[id] or before[id]
        count = count + (now[id] and 1 or 0)
        if now[id] and now[id] ~= before[id] then
            visible[id] = true
        elseif now[id] then
            local waited, other = shown[id] or 0, oldest and shown[oldest] or 0
            -- The one of today again, on a second look.
            if not oldest or other ~= today and (waited == today or waited < other) then oldest = id end
        end
    end
    local ago = oldest and today - (shown[oldest] or 0)
    if oldest and (count > 1 or ago == 0 or ago >= ALONE_DAYS) then visible[oldest] = true end
    for id in pairs(visible) do shown[id] = today end
    return visible, { day = today, now = after, before = before, shown = shown }
end

-- What a stretch of days holds ----------------------------------------------------------

local function about(snap, from, to, open_id)
    local v, second_s = { days = 0, read_s = 0, pages = 0, sittings = 0, books = 0 }, 0
    for day = from, to do
        local entry = snap.days[day]
        if entry then
            v.read_s, v.pages = v.read_s + entry.read_s, v.pages + entry.pages
            v.sittings = v.sittings + entry.sittings
            v.elsewhere_s = (v.elsewhere_s or 0) + (entry.elsewhere_s or 0)
            if entry.reading then
                v.days = v.days + 1
                if not v.best_s or entry.read_s > v.best_s then
                    second_s, v.best_day, v.best_s = v.best_s or 0, day, entry.read_s
                else
                    second_s = math.max(second_s, entry.read_s)
                end
            end
        end
    end
    if v.days < 2 or v.best_s - second_s < BEST_DAY_LEAD_S then v.best_day, v.best_s = nil, nil end
    local known, id = {}, nil
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= from and sitting.day <= to then
            if not known[sitting.book_id] then
                known[sitting.book_id], id = true, sitting.book_id
                v.books = v.books + 1
            end
            if (sitting.books or 1) > 1 then v.books = math.max(2, v.books) end
        end
    end
    if v.books == 1 and snap.books[id] then v.title = tells.title(snap, id, open_id) end
    return v
end

-- is_here: only on this device, for what lies ahead.
local function usual_sitting(snap, days, is_here)
    local lengths = {}
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - days and sitting.day <= snap.today and not (is_here and sitting.elsewhere) then
            lengths[#lengths + 1] = sitting.read_s
        end
    end
    return #lengths > 0 and median(lengths) or nil, #lengths
end

-- The book read last, and its id.
local function last_book(snap)
    local best
    for id, book in pairs(snap.books) do
        local day, other = book.last_day or 0, best and snap.books[best].last_day or 0
        if not best or day > other or day == other and id > best then best = id end
    end
    for i = #snap.sittings, 1, -1 do
        local id = snap.sittings[i].book_id
        if best and snap.books[id] and snap.books[id].last_day == snap.books[best].last_day then
            return snap.books[id], id
        end
    end
    return snap.books[best], best
end

-- Pictures --------------------------------------------------------------------------------

-- One line per day, one mark per sitting. All sittings of a reader share one scale.
local function days_picture(snap, C, from, to, today_apart)
    local by_day, full = {}, C.SCALE_MIN_S
    for _, sitting in ipairs(snap.sittings) do
        by_day[sitting.day] = by_day[sitting.day] or {}
        table.insert(by_day[sitting.day], sitting.read_s)
    end
    for day, marks in pairs(by_day) do
        local sum = 0
        for _, read_s in ipairs(marks) do sum = sum + read_s end
        if day > snap.today - C.SCALE_DAYS and day <= snap.today then full = math.max(full, sum) end
    end
    local rows = {}
    local function line(day)
        local row = { label = day == snap.today and { "label.today" } or { weekday = day } }
        for i, read_s in ipairs(by_day[day] or {}) do row[i] = read_s end
        rows[#rows + 1] = row
        return row
    end
    for day = from, to do line(day) end
    if today_apart then line(snap.today).gap = true end
    return { kind = "rows", rows = rows, full = full }
end

-- Marks for divisions of these sizes, of which number `no` has been read to `share`.
local function division_marks(sizes, no, share, each)
    local marks, done, part = {}, math.floor(math.max(0, no - 1) / each), 0
    for i, size in ipairs(sizes) do
        local at = math.ceil(i / each)
        marks[at] = (marks[at] or 0) + size
        if at == done + 1 then
            if i < no then part = part + size elseif i == no then part = part + share * size end
        end
    end
    local present = marks[done + 1] or 0
    return { kind = "book", marks = marks, done = done, part = present > 0 and math.min(1, part / present) or 0 }
end

-- How far into its present part of depth 1 the page is.
local function part_share(live)
    local before = live.page_count
    for i = live.part_no, #live.part_pages do before = before - live.part_pages[i] end
    local size = live.part_pages[live.part_no]
    return size and size > 0 and math.max(0, math.min(1, (live.page - 1 - before) / size)) or 0
end

local function book_picture(live, is_done)
    local chapters, pic, cap = live.chapter_pages or {}, nil, nil
    if #chapters > 0 and #chapters <= MOST_MARKS then
        pic, cap = division_marks(chapters, live.chapter_no or 0, live.chapter_share or 0, 1), { "cap.chapter", {} }
    elseif #chapters > 0 and live.part_pages and #live.part_pages >= LEAST_PARTS
            and #live.part_pages <= MOST_MARKS then
        local no = live.part_no or 0
        pic, cap = division_marks(live.part_pages, no, no > 0 and part_share(live) or 0, 1), { "cap.part", {} }
    elseif #chapters > 0 then
        local each = #chapters
        for i = #CHAPTERS_A_MARK, 1, -1 do
            if #chapters / CHAPTERS_A_MARK[i] <= MOST_MARKS then each = CHAPTERS_A_MARK[i] end
        end
        pic = division_marks(chapters, live.chapter_no or 0, live.chapter_share or 0, each)
        cap = { "cap.chapters", { n = each } }
    else
        local at = TWENTIETHS * math.max(0, math.min(1, (live.page - 1) / live.page_count))
        pic = { kind = "book", marks = {}, done = math.floor(at), part = at % 1 }
        for i = 1, TWENTIETHS do pic.marks[i] = 1 end
        cap = { "cap.twentieth", {} }
    end
    if is_done then pic.done, pic.part = #pic.marks, 0 end
    cap[3] = 1
    return pic, cap
end

-- The screens ---------------------------------------------------------------------------------

--[[
Each gives a screen, or nil. A headline or first sentence without a wording that
fits means that there is nothing to show.
]]
local function screen(id, size, big, says, more)
    local first = says[1]
    if not big or not first then return nil end
    local out = { id = id, size = size, big = big, says = says }
    for name, value in pairs(more or {}) do out[name] = value end
    return out
end

-- How much of it was read on other devices: a sentence more where there is room.
local function and_elsewhere(page, v, says)
    if not says[2] and (v.elsewhere_s or 0) >= 60 then says[2] = page:say("week.elsewhere", v) end
    return says
end

local function week_screen(page, snap, parts, C)
    local today, is_off = snap.today, parts.recording == false
    local mark_cap = { is_off and "cap.sitting" or "cap.today", {}, 1 }
    local label = { "label.week", {}, 1 }

    if snap.totals.sittings == 0 then
        return screen("day0", "big", page:say("day0.big"), { page:say("day0.s1", { is_off = is_off }) },
            { pic = days_picture(snap, C, today - 7, today - 1, true), cap = { "cap.sitting", {}, 1 } })
    end
    if snap.day_no == 1 then
        local v = about(snap, today, today, page.open_id)
        return screen("week", "big", page:say("first.big", v), { page:say("first.s1", v), page:say("first.s2") },
            { pic = days_picture(snap, C, today, today), cap = { "cap.sitting", {}, 1 } })
    end
    if snap.day_no <= 7 then
        local v = about(snap, snap.first_day, today, page.open_id)
        v.day_no = snap.day_no
        return screen("week", "big", page:say("sofar.big", v), and_elsewhere(page, v, { page:say("sofar.s1", v) }),
            { pic = days_picture(snap, C, snap.first_day, today), cap = { "cap.sitting", {}, 1 } })
    end
    if snap.day_no <= 14 then
        local v = about(snap, snap.first_day, snap.first_day + 6, page.open_id)
        -- Not for a whole week: from day 9 on every other day has the last seven days.
        local is_seven = snap.day_no % 2 == 1 and about(snap, today - 7, today - 1).days > 0
        -- Someone who only leafed in the first week hasn't had one yet.
        if v.days > 0 and not is_seven then
            return screen("week", "big", page:say("firstweek.big", v), and_elsewhere(page, v, { page:say("firstweek.s1", v) }),
                { pic = days_picture(snap, C, snap.first_day, snap.first_day + 6), cap = { "cap.sitting", {}, 1 } })
        end
    end

    local v, form = about(snap, today - 7, today - 1, page.open_id), parts.form
    for day = today - 7, today - 1 do
        if snap.days[day] and snap.days[day].recorded == false then v.has_gap = true end
    end
    local more = { label = label, cap = mark_cap, pic = days_picture(snap, C, today - 7, today - 1, true) }
    if form and form.band ~= "quiet" then
        v.score, v.this_s, v.usual_s = form.score, form.this.read_s, form.usual.read_s
        v.days, v.usual_days = form.this.days, form.usual.days
        v.sitting_s, v.usual_sitting_s = form.this.sitting_s, form.usual.sitting_s
        -- The number says how many weeks were lighter, not by how much. "Much fuller"
        -- needs clearly more reading, too.
        local band = form.band
        if band == "much" and v.this_s < MUCH_MORE * v.usual_s then band = "full" end
        local why = form.young and "form.young" or "form." .. (form.part or "none")
        return screen("week", "num", page:say("form.big", v),
            { page:say("form." .. band, v), page:say(why, v) or page:say("form.none", v) }, more)
    end
    -- With days missing, neither "quiet" nor "where you left it" is known.
    if v.days == 0 or form and not v.has_gap then
        local book, id = last_book(snap)
        local says = { page:say("quiet.s1", v) }
        if book and not v.has_gap and not book.finished_day and book.last_day < today then
            says[2] = page:say("quiet.s2", { title = tells.title(snap, id, page.open_id), last_day = book.last_day })
        end
        return screen("week", "big", page:say("quiet.big", v), says, more)
    end
    return screen("week", "big", page:say("seven.big", v), and_elsewhere(page, v, { page:say("seven.s1", v) }), more)
end

-- The book finished today that was read last; nothing if it was only ticked off.
local function done_today(snap)
    local found
    for id, book in pairs(snap.books) do
        if book.finished_day == snap.today and book.reading_days > 0 and (not found or id > found) then found = id end
    end
    for i = #snap.sittings, 1, -1 do
        local book = found and snap.books[snap.sittings[i].book_id]
        if book and book.finished_day == snap.today and book.reading_days > 0 then return snap.sittings[i].book_id end
    end
    return found
end

local function done_screen(page, snap, live, id)
    local book = snap.books[id]
    local v = { title = tells.title(snap, id, page.open_id), read_s = book.read_s, pages = book.pages, days = book.reading_days,
        first_day = book.first_day, last_day = book.last_day, whole = (book.first_seen_progress or 1) < FROM_START }
    local more = {}
    if live and live.book_id == id then more.pic, more.cap = book_picture(live, true) end
    page.used.finished, page.used.place = true, true
    return screen("done", "big", page:say("done.big", v), { page:say("done.s1", v) }, more)
end

local function beat_screen(page, snap, id, C)
    return heartbeat.screen(snap.books[id].beat, tells.title(snap, id, page.open_id),
        function(key, values) return page:say(key, values) end, C)
end

local function book_screen(page, snap, parts, live)
    local left, book = parts.left, live and snap.books[live.book_id]
    -- A finished one has no end ahead.
    if not left or not book or book.finished_day then return nil end
    local usual_s = usual_sitting(snap, USUAL_DAYS, true)
    local v = { title = book.title, left_s = left.left_s, done = left.chapters_done, todo = left.chapters_left,
        percent = math.floor(100 * (live.page - 1) / live.page_count), weeks = parts.weeks,
        sittings = usual_s and usual_s > 0 and round(left.left_s / usual_s) or nil }
    local big, says
    if parts.day then
        v.day, v.soon = parts.day.around_day, parts.day.around_day <= snap.today + 1
        big, says = page:say("book.big", v), { page:say("book.s1", v) }
        if parts.day.first_guess then says[2] = page:say("book.guess") end
    else
        big, says = page:say("book.left", v), { page:say("book.where", v) }
        if parts.day_why == "early" then says[2] = page:say("book.wait") end
        if parts.day_why == "far" and parts.weeks then says[2] = page:say("book.weeks", v) end
    end
    local pic, cap = book_picture(live)
    return screen("book", "mid", big, says, { pic = pic, cap = cap })
end

local NOUN_KEY = { bird = "noun.band", tea = "noun.band", evening = "noun.band", owl = "noun.owl",
    reader = "noun.reader" }

local function type_name(type_)
    return type_.adjective and type_.adjective .. "_" .. type_.noun or type_.noun
end

local function type_screen(page, parts, C)
    local type_ = parts.type
    local proof = type_.proof
    local starts = { m = C.BAND_MORNING_H, d = C.BAND_MIDDAY_H, e = C.BAND_EVENING_H, n = C.BAND_NIGHT_H }
    local ends = { m = starts.d, d = starts.e, e = starts.n, n = starts.m }
    local band, percent = proof.noun.band, proof.noun.percent
    local noun = page:say(NOUN_KEY[type_.noun] or "noun." .. proof.noun.pair, { percent = percent,
        tenths = round(percent / 10), from = starts[band], to = ends[band] })

    local v = {}
    for name, value in pairs(proof.adjective or {}) do v[name] = value end
    if v.recorded and v.recorded > 0 then
        local per_week = round(v.days / v.recorded * 7)
        v.per_week, v.no_gap = per_week > 0 and per_week or nil, v.recorded == proof.days
    end
    if v.minutes then v.sitting_s, page.minutes[v.minutes] = v.minutes * 60, true end

    local rows = {}
    if type_.noun == "weekend" then
        for i, share in ipairs(proof.weekdays) do
            -- Day 4 was a Monday.
            rows[i] = { label = { weekday = i + 3 }, share > 0 and share or nil }
        end
    else
        for i, name in ipairs(BANDS) do
            local share = proof.shares[name]
            rows[i] = { label = { "band." .. name }, share > 0 and share or nil }
        end
    end
    return screen("type", "big", page:say("type." .. type_name(type_)),
        { noun, proof.adjective and type_.adjective and page:say("adjective." .. type_.adjective, v) or nil },
        { pic = { kind = "rows", rows = rows, full = 1 }, cap = page:say("cap.band", { days = proof.days }) })
end

-- The type and the week look at other days: only the type names a usual sitting then.
local function keep_one_usual_sitting(page, week, type_)
    local reason, proof = week.says[2], type_ and type_.says[2]
    if not reason or reason[1] ~= "form.S" or not proof then return end
    if variants_of[proof[1]][proof[3]][1]:find("{sitting_s", 1, true) then
        week.says[2] = page:say("form.none", reason[2])
    end
end

local function best_sitting(page, snap)
    if snap.day_no < BEST_FROM_DAY then return nil end
    local _, count = usual_sitting(snap, BEST_DAYS)
    if count < BEST_SITTINGS then return nil end
    local best
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= snap.today - BEST_DAYS and sitting.day <= snap.today
            and (not best or sitting.read_s > best.read_s) then
            best = sitting
        end
    end
    -- The same length twice on one page would look like a mistake.
    return not page.minutes[round(best.read_s / 60)] and best or nil
end

local function best_screen(page, snap)
    local best, usual_s = best_sitting(page, snap), usual_sitting(snap, BEST_DAYS)
    if not best then return nil end
    page.best_day = best.day
    if page.minutes[round(usual_s / 60)] then usual_s = nil end
    -- Two different usual sittings on one page would look like a mistake.
    if page.has_usual_sitting then usual_s = nil end
    local title
    if best.books == 1 then title = tells.title(snap, best.book_id, page.open_id) end
    local v = { read_s = best.read_s, day = calendar_day(best), usual_s = usual_s, so_far = snap.day_no <= BEST_DAYS,
        pages = best.pages, books = best.books, title = title }
    local offset = best.utc_offset_min
    return screen("best", "big", page:say("best.big", v),
        { page:say("best.s1", v), best.pages > 0 and page:say("best.s2", v) or nil },
        { pic = { kind = "line", from = local_minutes(best.start_ts, offset),
            to = local_minutes(best.end_ts, offset) } })
end

local function close_values(snap, C)
    local n = #snap.promises
    if snap.day_no < 2 or n < C.PROFILE_MIN_PROMISES then return nil end
    local errors = {}
    for i, promise in ipairs(snap.promises) do errors[i] = math.abs(promise.err_s) end
    table.sort(errors)
    local minutes = math.max(1, math.ceil(errors[math.ceil(CLOSE_SHARE * n - 1e-9)] / 60))
    local k = 0
    for _, err_s in ipairs(errors) do
        if err_s <= 60 * minutes then k = k + 1 end
    end
    return { minutes = minutes, k = k, n = n }
end

local function close_screen(page, v)
    return screen("close", "big", page:say("close.big", v), { page:say("close.s1", v) })
end

-- What is still to come, until the number of the week and the type are there.
local function more_screen(page, snap, parts, C)
    if parts.recording == false then return nil end
    local today = snap.days[snap.today]
    -- Today doesn't count yet, as in the parts that are waited for.
    local recorded, reading = snap.totals.recorded_days or 0,
        snap.totals.reading_days - (today and today.reading and 1 or 0)
    local rows, is_said = {}, false
    for _, row in ipairs(still_to_come(C)) do
        local is_early = recorded < row.days
        -- "With more reading" once: said again it would nag.
        if is_early or reading < row.reading and not is_said then
            rows[#rows + 1] = { { is_early and row.left or "more.reading", {}, 1 }, { row.right, {}, 1 } }
            is_said = is_said or not is_early
        end
    end
    if #rows == 0 then return nil end
    return { id = "more", size = "big", big = page:say("more.big"), says = {}, rows = rows }
end

local function last_screen(page)
    return { id = "last", size = "big", big = page:say("last.big"), says = {},
        rows = { { { "last.details", {}, 1 } }, { { "last.pictures", {}, 1 } }, { { "last.copy", {}, 1 } } },
        foot = { "last.foot", {}, 1 } }
end

--[[
Tellings that can be said, and whose length isn't on the page already. `pick` is
tells.pick, or tells.second for one more.
]]
local function tell_screen(page, id, pick, snap, parts, told, C)
    if snap.day_no < 2 then return nil, told end
    local list = {}
    for _, tell in ipairs(parts.tells or {}) do
        local v = tell.values
        if can_say("tell." .. tell.key .. ".big", v) and can_say("tell." .. tell.key .. ".s1", v)
            and not (v.read_s and page.minutes[round(v.read_s / 60)])
            and not (tell.key == "share" and v.day == page.best_day) then
            list[#list + 1] = tell
        end
    end
    local tell, after = pick(list, told, snap.today, page.used, C)
    if not tell then return nil, after end
    page.used[tell.figure] = true
    local out = screen(id, "big", page:say("tell." .. tell.key .. ".big", tell.values),
        { page:say("tell." .. tell.key .. ".s1", tell.values) })
    out.tell = tell.id
    return out, after
end

-- Only the screen of a book, for those who show nothing else. nil if there is nothing to say.
function story.book(snap, parts, live)
    return book_screen(setmetatable({ today = snap.today, minutes = {}, used = {} }, Page), snap, parts, live)
end

function story.screens(snap, parts, live, memory, C)
    C = C or constants.defaults
    memory = type(memory) == "table" and memory or {}
    local page = setmetatable({ today = snap.today, said = memory.said, minutes = {}, used = {},
        open_id = live and live.book_id }, Page)

    local finished = done_today(snap)
    local week = week_screen(page, snap, parts, C)
    local done = finished and done_screen(page, snap, live, finished)
    local beat = finished and beat_screen(page, snap, finished, C) or nil
    local book = not finished and book_screen(page, snap, parts, live) or nil
    -- These two can wait a day: there is one screen more, and its longest sitting is news enough.
    local longest = not beat and best_sitting(page, snap) or nil
    local promises = not beat and close_values(snap, C) or nil
    local visible, still = take_turns(memory.still, { best = longest and round(longest.read_s / 60),
        type = parts.type and type_name(parts.type), close = promises and promises.minutes }, snap.today)
    local type_ = visible.type and type_screen(page, parts, C) or nil
    keep_one_usual_sitting(page, week, type_)
    local best = visible.best and best_screen(page, snap) or nil
    local close = visible.close and close_screen(page, promises) or nil
    local more, last = more_screen(page, snap, parts, C), last_screen(page)
    -- Last, when it is known what the others show.
    local tell, told = tell_screen(page, "tell", tells.pick, snap, parts, memory.told, C)
    local count = 1
    for _, item in pairs({ done or nil, beat, week, book, type_, best, close, more, last }) do
        count = count + (item and 1 or 0)
    end
    local second
    if tell and count < MOST_SCREENS then
        second, told = tell_screen(page, "tell2", tells.second, snap, parts, told, C)
    end
    local is_new = type_ and parts.type.is_new

    local list = {}
    local function put(item)
        if item then list[#list + 1] = item end
    end
    put(done)
    put(beat)
    if is_new then put(type_) end
    put(week)
    put(book)
    put(tell)
    put(second)
    if not is_new then put(type_) end
    put(best)
    put(close)
    put(more)
    put(last)

    local after = {}
    for name, value in pairs(memory) do after[name] = value end
    after.told, after.said, after.still = told, page.said, still
    return list, after
end

return story
