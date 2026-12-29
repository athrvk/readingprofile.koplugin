-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The tally against a plain, slow calculation that has the whole history at hand
and shares no code with it. Once on a made-up history full of odd rows, always;
and on the made-up people, if they are there:

    RP_PEOPLE_DIR=folder [RP_PEOPLE_PART=1/4] luajit tests/test_logic.lua tally_people

People of schema 1 have no chapter_pages_left, and none has predictions of ours.
Both are made here: from the contents and the word counts, and from KOReader's
own estimates.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local tally = require("readingprofile_tally")

-- Fixed here: tuning the page must not change what these tests expect.
local C = constants.with({ PROFILE_MIN_SITTING_S = 120, PROFILE_MIN_DAY_S = 300, PROFILE_KEEP_DAYS = 400,
    PROFILE_KEEP_SITTINGS_DAYS = 100, PROFILE_KEEP_PROMISES = 30, BAND_MORNING_H = 4, BAND_MIDDAY_H = 11,
    BAND_EVENING_H = 18, BAND_NIGHT_H = 21 })

local TABLES = { "book", "coverage", "book_event", "reader_event", "prediction", "page_view" }

-- The slow way ---------------------------------------------------------------------------

local function local_time(ts, offset)
    return os.date("!*t", ts + (offset or 0) * 60)
end

-- By the calendar of the system rather than by the tally's arithmetic.
local function slow_day(ts, offset)
    local d = local_time(ts, offset)
    local noon = os.time({ year = 2000, month = 1, day = 1, hour = 12, isdst = false })
    local that = os.time({ year = d.year, month = d.month, day = d.day, hour = 12, isdst = false })
    return 10957 + math.floor((that - noon) / 86400 + 0.5) - (d.hour < 4 and 1 or 0)
end

local function month_name(day)
    return os.date("!%Y-%m", day * 86400 + 43200)
end

local function sum_of(views, want, value)
    local sum = 0
    for _, v in ipairs(views) do
        if want(v) then sum = sum + (value and value(v) or 1) end
    end
    return sum
end

local function slow(data, now, offset)
    local views, sittings = {}, {}
    local today = slow_day(now, offset)
    local until_now = {}

    -- One pass that only writes down what each view is.
    for i, sitting in ipairs(classify.sittings(data.page_view, nil, C)) do
        for at = sitting.first, sitting.last do
            local row = data.page_view[at]
            local page_s = (row.awake_s or 0) - (row.covered_s or 0)
            if page_s < 0 then page_s = 0 end
            local v = { row = row, at = at, sitting = i, book = row.book_id, page_s = page_s,
                read_s = page_s > 300 and 300 or page_s, units = (row.words or 0) + (row.cjk_chars or 0),
                day = slow_day(row.start_ts, row.utc_offset_min),
                hour = local_time(row.start_ts, row.utc_offset_min).hour }
            local own = until_now[v.book] or { ms = 0, units = 0 }
            until_now[v.book] = own
            if row.idle_before_sleep_s then
                -- Left until it slept: no more than the page needed.
                local idle_s = row.idle_before_sleep_s
                local needs_s = v.units == 0 and 60
                    or 1 + v.units * (own.units >= 3000 and own.ms / 1000 / own.units or 0.25)
                local still_s = math.max(0, needs_s - math.max(0, (row.awake_before_sleep_s or idle_s) - idle_s))
                if row.sleep_cause == "software" or idle_s > 60 and idle_s > 3 * still_s then
                    local rest_s = idle_s > still_s and page_s - idle_s + still_s or page_s
                    v.read_s = math.min(300, math.max(rest_s, math.min(page_s, still_s)))
                    -- Added up in whole milliseconds.
                    v.read_s = math.floor(v.read_s * 1000 + 0.5) / 1000
                end
            end
            v.fastest = (row.words or 0) / 15 + (row.cjk_chars or 0) * 60 / 2500
            v.is_read = v.units > 0 and v.read_s >= v.fastest and row.left_by == "forward"
                and (row.entered_by == "open" or row.entered_by == "forward")
            own.ms = own.ms + math.floor(v.read_s * 1000 + 0.5)
            if v.is_read then own.units = own.units + v.units end
            views[at] = v
        end
    end

    -- Day 1: a clock before 2026 is wrong, if there is a better one.
    local function first_of(list)
        local good, any = math.huge, math.huge
        for _, v in ipairs(list) do
            any = math.min(any, v.day)
            if v.row.start_ts >= 1767225600 then good = math.min(good, v.day) end
        end
        return good < math.huge and good or any
    end
    local first_day = first_of(views)
    -- Today is never before the last page, by the last clock that wasn't wrong.
    local latest
    for _, v in ipairs(views) do if v.row.start_ts >= 1767225600 then latest = v.day end end
    today = math.max(today, latest or views[#views].day)

    local names, was_complete = {}, {}
    for _, row in ipairs(data.book) do names[row.id] = row end
    for _, event in ipairs(data.book_event) do
        local seen_ts = names[event.book_id] and names[event.book_id].first_seen_ts
        event.is_old = event.kind == "status" and event.value == "complete" and seen_ts ~= nil
            and event.ts <= seen_ts + 60
        if event.is_old then was_complete[event.book_id] = true end
    end

    -- Pages read again, against the stretches that were read before.
    local furthest, stretches = {}, {}
    for _, v in ipairs(views) do
        local row = v.row
        local list = stretches[v.book] or {}
        stretches[v.book] = list
        local size = row.page_count and 1 / row.page_count
        v.back, v.gain = false, 0
        if v.units > 0 and row.progress and size and math.abs(row.progress - (row.page - 1) * size) < 1e-6
                and v.read_s >= v.fastest and v.page_s <= 300 then
            for _, one in ipairs(list) do
                local middle = row.progress + size / 2
                if one.from <= middle + 1e-9 and one.to - middle > 1.499999 * size then v.back = true end
            end
        end
        if v.is_read and row.progress then
            if row.progress > (furthest[v.book] or -1) then furthest[v.book] = row.progress end
            local before = 0
            for _, one in ipairs(list) do before = before + one.to - one.from end
            local new, rest, is_changed = { from = row.progress, to = math.min(1, row.progress + size) }, list, true
            while is_changed do
                is_changed = false
                local apart = {}
                for _, one in ipairs(rest) do
                    if one.from - new.to < 1.5 * size + 1e-6 and new.from - one.to < 1.5 * size + 1e-6 then
                        new = { from = math.min(new.from, one.from), to = math.max(new.to, one.to) }
                        is_changed = true
                    else
                        apart[#apart + 1] = one
                    end
                end
                rest = apart
            end
            rest[#rest + 1] = new
            local after = 0
            for _, one in ipairs(rest) do after = after + one.to - one.from end
            v.gain = after - before
            if #rest > 150 then
                local shortest, length = nil, math.huge
                for at, one in ipairs(rest) do
                    local whole = math.floor(one.to * 1e7 + 0.5) - math.floor(one.from * 1e7 + 0.5)
                    if whole < length then shortest, length = at, whole end
                end
                table.remove(rest, shortest)
            end
            stretches[v.book] = rest
            -- Is half of the way from `from` to `at` read, now that this page is?
            v.came_to = function(at, from)
                local sum = 0
                for _, one in ipairs(rest) do
                    if one.to > from and one.from < at then
                        sum = sum + math.min(at, one.to) - math.max(from, one.from)
                    end
                end
                return row.progress > at - 1e-9 and sum >= (at - from) / 2 - 5e-7
            end
        end
    end
    for i, v in ipairs(views) do
        local before, after = views[i - 1], views[i + 1]
        v.again = v.back and (before and before.back and before.book == v.book
            or after and after.back and after.book == v.book) or false
    end

    -- Sittings
    local last_sitting = views[#views] and views[#views].sitting or 0
    for _, v in ipairs(views) do
        local s = sittings[v.sitting] or { list = {}, books = {}, order = {} }
        sittings[v.sitting] = s
        s.list[#s.list + 1] = v
        if not s.books[v.book] then s.books[v.book] = 0; s.order[#s.order + 1] = v.book end
        s.books[v.book] = s.books[v.book] + v.read_s
    end
    local counting, first_sitting = {}, {}
    for i = 1, last_sitting do
        local s = sittings[i]
        s.read_s = sum_of(s.list, function() return true end, function(v) return v.read_s end)
        if s.read_s >= 120 then
            local first, main = s.list[1], s.order[1]
            for _, id in ipairs(s.order) do
                if s.books[id] > s.books[main] then main = id end
                if s.books[id] >= 120 then first_sitting[id] = first_sitting[id] or first.day end
            end
            -- How it stopped, from its last view back.
            local final, before = s.list[#s.list], s.list[#s.list - 1]
            local previous = final.row
            local stayed_s = (previous.longest_sleep_s or 0) > 600 and previous.awake_before_sleep_s or final.read_s
            local used_s = final.read_s
            if (previous.longest_sleep_s or 0) > 600 and previous.awake_before_sleep_s then
                used_s = previous.awake_before_sleep_s - (previous.idle_before_sleep_s or 0)
            end
            local left, left_before = previous.chapter_pages_left, nil
            for at = #s.list - 1, 1, -1 do
                if s.list[at].is_read then left_before = s.list[at].row.chapter_pages_left break end
            end
            local at_end
            if left == 0 and stayed_s >= final.fastest then
                at_end = true
            elseif before and before.is_read and before.row.chapter_pages_left == 0
                    and previous.entered_by == "forward" and used_s < final.fastest then
                at_end = true
            elseif left or left_before then
                at_end = false
            end
            counting[#counting + 1] = { start_ts = first.row.start_ts, utc_offset_min = first.row.utc_offset_min or 0,
                day = first.day, read_s = s.read_s, book_id = main, books = #s.order, at_chapter_end = at_end,
                end_ts = math.max(first.row.start_ts, previous.start_ts + math.min(300, stayed_s)),
                gain = math.min(1, sum_of(s.list, function(v) return v.book == main end,
                    function(v) return v.gain end)),
                pages = sum_of(s.list, function(v) return v.is_read end),
                units = sum_of(s.list, function(v) return v.is_read end, function(v) return v.units end),
                open = i == last_sitting and now - previous.start_ts - (previous.total_s or 0) <= 600
                    and (previous.longest_sleep_s or 0) <= 600 and (previous.covered_s or 0) <= 600 or nil }
        end
    end

    -- Days
    local by_day = {}
    for _, v in ipairs(views) do
        by_day[v.day] = by_day[v.day] or {}
        table.insert(by_day[v.day], v)
    end
    -- From each plugin_off to the next row, or to the first page after it if that row is missing.
    local gaps = {}
    for i, row in ipairs(data.coverage) do
        if row.kind == "plugin_off" then
            local from = math.ceil((row.ts + (row.utc_offset_min or 0) * 60 - 14400) / 86400)
            local to, end_ts = math.huge, math.huge
            for n = i + 1, #data.coverage do
                local other = data.coverage[n]
                local at = (other.ts + (other.utc_offset_min or 0) * 60 - 14400) / 86400
                if other.kind == "plugin_off" then to, end_ts = math.ceil(at) - 1, other.ts break end
                if other.kind == "plugin_on" then to, end_ts = math.floor(at) - 1, other.ts break end
            end
            for _, v in ipairs(views) do
                if v.row.start_ts > row.ts and v.row.start_ts < end_ts then
                    to, end_ts = math.min(to, v.day - 1), v.row.start_ts
                end
            end
            gaps[#gaps + 1] = { from, to }
        end
    end
    local function recorded(day)
        if day < first_day then return false end
        for _, gap in ipairs(gaps) do if day >= gap[1] and day <= gap[2] then return false end end
        return true
    end
    local out = { today = today, days = {}, months = {}, sittings = {}, books = {}, langs = {}, weekday_s = {},
        hour_s = {}, promises = {}, first_day = first_day, day_no = today - first_day + 1 }
    local function count(list, field) return sum_of(list, function(v) return v[field] end) end
    local function time_of(list, want) return sum_of(list, want or function() return true end,
        function(v) return v.read_s end) end
    local function units_of(list)
        return sum_of(list, function(v) return v.is_read end, function(v) return v.units end)
    end
    -- Also days before day 1, if the clock was set back; but none from before 2026, once there is a better one.
    local begin = first_day
    for day in pairs(by_day) do
        if day < begin and (day >= 20453 or first_day < 20453) then begin = day end
    end
    for day = math.max(begin, today - 400), today do
        local list = by_day[day] or {}
        local d = { read_s = time_of(list), pages = count(list, "is_read"), units = units_of(list),
            again = count(list, "again"), sittings = 0, books = {}, hour_s = {}, recorded = recorded(day),
            weekday = (local_time(day * 86400).wday + 5) % 7 + 1 }
        d.reading = d.read_s >= 300
        d.slept = sum_of(list, function(v) return (v.row.sleep_count or 0) >= 1 and v.row.left_by == "forward"
            and v.row.longest_sleep_s and v.row.longest_sleep_s <= 30 and (v.row.idle_before_sleep_s or 0) >= 60 end)
        d.text_pages = sum_of(list, function(v) return v.is_read and v.row.chapter_pages_left ~= nil end)
        d.end_pages = sum_of(list, function(v) return v.is_read and v.row.chapter_pages_left == 0 end)
        d.band_s = { m = time_of(list, function(v) return v.hour >= 4 and v.hour < 11 end),
            d = time_of(list, function(v) return v.hour >= 11 and v.hour < 18 end),
            e = time_of(list, function(v) return v.hour >= 18 and v.hour < 21 end),
            n = time_of(list, function(v) return v.hour >= 21 or v.hour < 4 end) }
        for _, s in ipairs(counting) do if s.day == day then d.sittings = d.sittings + 1 end end
        for _, v in ipairs(list) do
            d.hour_s[v.hour] = (d.hour_s[v.hour] or 0) + v.read_s
            local b = d.books[v.book] or { read_s = 0, pages = 0, units = 0 }
            d.books[v.book] = b
            b.read_s = b.read_s + v.read_s
            if v.is_read then b.pages, b.units = b.pages + 1, b.units + v.units end
            local progress, pages = v.row.progress, v.row.page_count
            if progress and (v.is_read or not b.place) then
                b.place = math.floor(math.min(1, progress + (v.is_read and pages and (v.row.page_share or 1) / pages or 0)) * 1000 + 0.5) / 1000
            end
        end
        if day >= first_day or by_day[day] then out.days[day] = d end
    end
    local reading_days = 0
    local has_later = false
    for _, v in ipairs(views) do has_later = has_later or v.row.start_ts >= 1767225600 end
    local day_list = {}
    for day in pairs(by_day) do day_list[#day_list + 1] = day end
    table.sort(day_list)
    for _, day in ipairs(day_list) do
        local list = by_day[day]
        local name, read_s = month_name(day), time_of(list)
        local m = out.months[name] or { read_s = 0, pages = 0, reading_days = 0 }
        out.months[name] = m
        m.read_s, m.pages = m.read_s + read_s, m.pages + count(list, "is_read")
        if read_s >= 300 then
            m.reading_days = m.reading_days + 1
            -- 20453 is 31 December 2025.
            if day >= 20453 or not has_later then reading_days = reading_days + 1 end
        end
        if read_s > (out.longest_day and out.longest_day.read_s or 0) then
            out.longest_day = { day = day, read_s = read_s, pages = count(list, "is_read") }
        end
    end
    for _, s in ipairs(counting) do
        if s.day >= today - 100 and s.day <= today then out.sittings[#out.sittings + 1] = s end
    end
    for i = 1, 7 do
        out.weekday_s[i] = time_of(views, function(v) return (local_time(v.day * 86400).wday + 5) % 7 + 1 == i end)
    end
    for hour = 0, 23 do out.hour_s[hour] = time_of(views, function(v) return v.hour == hour end) end

    -- Books and languages
    local lists, finished, book_count = {}, 0, 0
    for _, v in ipairs(views) do
        lists[v.book] = lists[v.book] or {}
        table.insert(lists[v.book], v)
    end
    local lang_days = {}
    for id, list in pairs(lists) do
        book_count = book_count + 1
        local row = names[id] or {}
        local latest = list[#list].row.layout_id
        -- Back to where it was forgotten: two others in a row since.
        local in_layout, others, other_count = {}, {}, 0
        for at = #list, 1, -1 do
            local v = list[at]
            if v.row.layout_id == latest then
                others, other_count = {}, 0
                if v.is_read then table.insert(in_layout, v) end
            elseif not others[v.row.layout_id] then
                others[v.row.layout_id], other_count = true, other_count + 1
                if other_count == 2 then break end
            end
        end
        local b = { title = row.title, lang = row.text_language, first_day = first_of(list), last_day = list[#list].day,
            first_sitting_day = first_sitting[id], read_s = time_of(list), pages = count(list, "is_read"),
            units = units_of(list), reading_days = 0, lookups = 0, highlights = 0, notes = 0,
            first_seen_day = row.first_seen_ts
                and math.floor((row.first_seen_ts + 60 * (row.first_seen_utc_offset_min or 0)) / 86400) or nil,
            furthest = furthest[id], first_seen_ts = row.first_seen_ts, first_seen_progress = row.first_seen_progress,
            file_mtime = row.file_mtime, layout_pages = #in_layout,
            units_per_page = #in_layout > 0 and units_of(in_layout) / #in_layout or nil }
        out.books[id] = b
        local seen_at = row.first_seen_progress or 1
        local near, chapter, ends_at
        local so_far = 0
        for _, v in ipairs(list) do
            local left, size = v.row.chapter_pages_left, 1 / v.row.page_count
            if v.is_read and v.row.progress and left and chapter == nil then
                if ends_at and so_far >= 500 and v.row.progress - ends_at > 1.5 * size + 5e-7 then
                    chapter = false
                elseif left == 0 and so_far + v.units >= 500 then
                    chapter = { units = so_far + v.units, day = v.day }
                end
                ends_at = v.row.progress + left * size
                if ends_at > 1 then ends_at = 1 end
            end
            if v.is_read then so_far = so_far + v.units end
            if v.came_to then
                local from, near_end = row.first_seen_progress or 0, math.min(0.9, 1 - 2 / v.row.page_count)
                if seen_at < 0.5 and not b.half_day and v.came_to(0.5, from) then b.half_day = v.day end
                if seen_at < 0.9 and not b.tenth_day and v.came_to(0.9, from) then b.tenth_day = v.day end
                if v.came_to(near_end, was_complete[id] and 0 or from) then near = near or v end
            end
        end
        b.first_chapter = chapter or nil
        local finishes = {}
        for _, event in ipairs(data.book_event) do
            if event.book_id == id and event.kind == "status" and event.value ~= "complete" then finishes = {} end
            if event.book_id == id and (event.kind == "status" and event.value == "complete" and not event.is_old
                    or event.kind == "end_reached" and near and event.ts >= near.row.start_ts) then
                table.insert(finishes, slow_day(event.ts, event.utc_offset_min))
            end
        end
        table.sort(finishes)
        b.finished_day = finishes[1]
        local lang = b.lang or "none"
        lang_days[lang] = lang_days[lang] or {}
        out.langs[lang] = out.langs[lang] or { units = 0, pages = 0, reading_days = 0 }
        out.langs[lang].units = out.langs[lang].units + b.units
        out.langs[lang].pages = out.langs[lang].pages + b.pages
        local days = {}
        for _, v in ipairs(list) do
            days[v.day] = (days[v.day] or 0) + v.read_s
            lang_days[lang][v.day] = (lang_days[lang][v.day] or 0) + v.read_s
        end
        for _, read_s in pairs(days) do if read_s >= 300 then b.reading_days = b.reading_days + 1 end end
    end
    for lang, days in pairs(lang_days) do
        for _, read_s in pairs(days) do
            if read_s >= 300 then out.langs[lang].reading_days = out.langs[lang].reading_days + 1 end
        end
    end
    for _, row in ipairs(data.reader_event) do
        local b = out.books[row.book_id]
        if b and (row.kind == "dictionary" or row.kind == "wikipedia" or row.kind == "translate") then
            b.lookups = b.lookups + 1
        end
    end
    for _, row in ipairs(data.book_event) do
        local b = out.books[row.book_id]
        if b and (row.kind == "highlights" or row.kind == "notes") then b[row.kind] = row.value end
    end
    for _, b in pairs(out.books) do if b.finished_day then finished = finished + 1 end end
    out.totals = { read_s = time_of(views), pages = count(views, "is_read"), units = units_of(views),
        reading_days = reading_days, sittings = #counting, books = book_count, finished = finished,
        recorded_days = 0 }
    for day = first_day, today - 1 do
        if recorded(day) then out.totals.recorded_days = out.totals.recorded_days + 1 end
    end

    -- Promises: look forward from each one.
    local at_id, made, scored = {}, {}, {}
    for _, v in ipairs(views) do at_id[v.row.id] = v end
    for _, row in ipairs(data.prediction) do
        local v = at_id[row.page_view_id]
        local in_minutes = row.shown_key == "left" or row.shown_key == "long_left" or row.shown_key == "short"
        if v and row.kind == "chapter_eta" and row.visible == 1 and row.target_xp
                and (in_minutes or row.shown_key == "ends_at" or row.shown_key == "long_ends_at") then
            local key = v.sitting .. "/" .. row.book_id .. "/" .. row.target_xp
            if not made[key] then
                made[key] = true
                local kept = true
                for step = 0, row.pages_left - 1 do
                    local a, b = views[v.at + step], views[v.at + step + 1]
                    if not b or b.sitting ~= v.sitting or b.book ~= v.book or b.row.entered_by ~= "forward"
                            or a.row.left_by ~= "forward" or b.row.start_ts + 60 < a.row.start_ts + a.row.total_s
                            or a.row.layout_changed == 1 or a.read_s < a.fastest then
                        kept = false
                        break
                    end
                end
                if kept then
                    local arrival = views[v.at + row.pages_left]
                    local promised = in_minutes and row.ts + 60 * row.shown_value or row.shown_value
                    scored[#scored + 1] = { at = arrival.at, made = row.id, day = arrival.day,
                        err_s = arrival.row.start_ts - promised,
                        meets_target = arrival.row.start_xp == row.target_xp }
                end
            end
        end
    end
    table.sort(scored, function(a, b) return a.at < b.at or a.at == b.at and a.made < b.made end)
    for i = math.max(1, #scored - 29), #scored do
        out.promises[#out.promises + 1] = { day = scored[i].day, err_s = scored[i].err_s }
    end
    return out, scored, views
end

-- Comparing ----------------------------------------------------------------------------------

local function compare(got, want, where)
    if type(want) == "number" and type(got) == "number" then
        -- Read ranges are kept in ten-millionths.
        if math.abs(got - want) > (where:find("%.gain$") and 1e-4 or 1e-6) then
            error(where .. ": got " .. got .. ", want " .. want, 0)
        end
    elseif type(want) == "table" and type(got) == "table" then
        for key, value in pairs(want) do compare(got[key], value, where .. "." .. tostring(key)) end
        for key in pairs(got) do
            if want[key] == nil then error(where .. "." .. tostring(key) .. ": not expected", 0) end
        end
    elseif got ~= want then
        error(where .. ": got " .. tostring(got) .. ", want " .. tostring(want), 0)
    end
end

local function reopened(t)
    local again, discarded = tally.new(assert(jsonl.decode(assert(jsonl.encode(t:state())))), C)
    assert(not discarded, "a state of its own was thrown away")
    return again
end

-- The heartbeat has a spec of its own, which works it out in another way.
local function snapshot(t, ...)
    local snap = t:snapshot(...)
    for _, book in pairs(snap.books) do book.beat = nil end
    return snap
end

-- Everything up to the view at `last`: the rows of the other tables by their time.
local function until_view(data, last)
    local view = data.page_view[last]
    local part = { book = data.book }
    for _, name in ipairs(TABLES) do
        if name ~= "book" then
            part[name] = {}
            for i, row in ipairs(data[name]) do
                local fits
                if name == "page_view" then fits = i <= last
                elseif name == "prediction" then fits = row.page_view_id <= view.id
                else fits = row.ts <= view.start_ts + (view.total_s or 0) end
                if fits then table.insert(part[name], row) end
            end
        end
    end
    return part
end

-- others: the events, "before" or "after" the views. Predictions always come before their view.
local function feed(t, data, others)
    local function side_tables()
        for _, name in ipairs({ "reader_event", "book_event" }) do
            for _, row in ipairs(data[name]) do t:add(name, row) end
        end
    end
    for _, name in ipairs({ "book", "coverage" }) do
        for _, row in ipairs(data[name]) do t:add(name, row) end
    end
    if others == "before" then side_tables() end
    local next_one = 1
    for _, view in ipairs(data.page_view) do
        while data.prediction[next_one] and data.prediction[next_one].page_view_id <= view.id do
            t:add("prediction", data.prediction[next_one])
            next_one = next_one + 1
        end
        t:add("page_view", view)
    end
    if others ~= "before" then side_tables() end
    return t
end

-- A history full of odd rows ---------------------------------------------------------------------

local function odd_history(seed, count, sparse, begin_ts)
    local state = seed
    local function random(n)
        state = state * 48271 % 2147483647
        return state % n + 1
    end
    local data = { book = {}, coverage = {}, book_event = {}, reader_event = {}, prediction = {}, page_view = {} }
    for id = 1, 4 do
        data.book[id] = { id = id, title = "Made-up " .. id, text_language = ({ "en", "hi", "en" })[id],
            first_seen_ts = 1.7e9 + id, first_seen_progress = ({ 0, 0.6, 0.95, 0.2 })[id],
                first_seen_utc_offset_min = 330, file_mtime = 1.6e9 }
    end
    local moves = { "forward", "forward", "forward", "forward", "forward", "forward", "forward", "forward",
        "back", "jump", "open", "rerender" }
    local ts, offset, book, page, layout, moved = begin_ts or 1.7e9, 60, 1, 1, 1, "open"
    for i = 1, count do
        local id = i * 2
        local entered = moved
        moved = moves[random(#moves)]
        local sleeps = random(15) == 1
        local asleep = sleeps and ({ 5, 20, 30, 31, 900 })[random(5)] or 0
        local awake = ({ 2, 10, 30, 30.125, 45, 60, 299.875, 300, 301, 700 })[random(10)]
        local covered = random(12) == 1 and math.min(awake, ({ 5, 40, 650 })[random(3)]) or 0
        data.page_view[i] = { id = id, book_id = book, layout_id = layout, start_ts = ts,
            page_count = layout == 2 and 90 or 60,
            utc_offset_min = offset, page = page,
            progress = random(15) == 1 and (page - 0.7) / 60 or (page - 1) / (layout == 2 and 90 or 60),
                total_s = awake + asleep, awake_s = awake,
            asleep_s = asleep, covered_s = covered, sleep_count = sleeps and 1 or 0,
            longest_sleep_s = sleeps and asleep or nil, idle_before_sleep_s = sleeps and ({ 59, 60,
                61 })[random(3)] or nil,
            awake_before_sleep_s = sleeps and ({ 1, 5, 400 })[random(3)] or nil, entered_by = entered,
            left_by = random(40) == 1 and "close" or moved, touched = 1, layout_changed = random(20) == 1 and 1 or 0,
            counted = 1, words = ({ 0, 40, 150, 150, 200, 250 })[random(6)],
                cjk_chars = random(9) == 1 and 100 or nil,
            chapter_pages_left = page <= 50 and (10 - page % 10) % 10 or nil, start_xp = "p" .. page }
        if random(3) == 1 then
            table.insert(data.prediction, { id = #data.prediction + 1, page_view_id = id, book_id = book, ts = ts,
                kind = random(8) == 1 and "koreader_chapter" or "chapter_eta", pages_left = random(3),
                target_xp = random(9) > 1 and "c" .. math.ceil(page / 3) or nil,
                visible = random(6) > 1 and 1 or 0, shown_value = 0,
                shown_key = ({ "ends_at", "left", "learning", "long_ends_at", "long_left", "short" })[random(6)] })
            local row = data.prediction[#data.prediction]
            row.shown_value = (row.shown_key:find("left") or row.shown_key == "short") and 5 or ts + 100
        end
        if random(10) == 1 then
            table.insert(data.reader_event, { id = #data.reader_event + 1, book_id = book, ts = ts,
                kind = ({ "dictionary", "translate", "wikipedia", "menu_top" })[random(4)] })
        end
        if random(25) == 1 then
            local kind = ({ "highlights", "notes", "end_reached", "status" })[random(4)]
            table.insert(data.book_event, { id = #data.book_event + 1, book_id = book, ts = ts,
                utc_offset_min = offset,
                kind = kind, value = kind == "status" and ({ "complete", "complete", "reading",
                    "abandoned" })[random(4)] or kind ~= "end_reached" and random(20) or nil })
        end
        ts = ts + awake + asleep
        if moved == "back" then page = math.max(1, page - random(4)) else page = page % 60 + 1 end
        if moved == "jump" then page = random(60) end
        if moved == "open" then book, layout = random(4), random(2) end
        local gap = random(60)
        if gap == 1 then ts = ts + 600 elseif gap == 2 then ts = ts + 600.125 elseif gap == 3 then ts = ts + 30000
        elseif gap == 4 then offset = ({ -300, 0, 60, 330 })[random(4)] elseif gap == 5 then ts = ts - 400 end
        if sparse and gap <= 25 then ts = ts + random(5) * 86400 end
        if random(80) == 1 then
            local n = #data.coverage
            local days = random(4)
            data.coverage[n + 1] = { id = n + 1, ts = ts, utc_offset_min = offset, kind = "plugin_off" }
            ts = ts + days * 86400
            -- Sometimes the row that ends it was lost.
            if days < 4 then
                data.coverage[n + 2] = { id = n + 2, ts = ts, utc_offset_min = offset, kind = "plugin_on" }
            end
        end
    end
    return data
end

local spec = {}

spec["odd rows, against the slow calculation"] = function()
    for seed = 1, 12 do
        local data = odd_history(seed, 400, false)
        for _, last in ipairs({ 1, 2, 3, 40, 133, 251, 399, 400 }) do
            local part = until_view(data, last)
            local view = data.page_view[last]
            for _, later in ipairs({ 0, 600, 601, 7200, 86400 * 101 }) do
                local now = view.start_ts + view.total_s + later
                local want = slow(part, now, view.utc_offset_min)
                compare(snapshot(feed(tally.new(nil, C), part, "before"), now, view.utc_offset_min), want,
                    "seed " .. seed)
                compare(snapshot(feed(tally.new(nil, C), part, "after"), now, view.utc_offset_min), want,
                    "seed " .. seed)
            end
        end
    end
end

spec["clocks before and after 2026"] = function()
    for seed = 30, 37 do
        -- The odd ones have a long past, which is folded in the end.
        local is_long = seed % 2 == 1
        local data = odd_history(seed, is_long and 1500 or 300, is_long, 1767225600 - (is_long and 300 or 0.5) * 86400)
        for part = 1, 6 do
            local last = #data.page_view * part / 6
            local rows, now = until_view(data, last), data.page_view[last].start_ts + 50
            local t = feed(tally.new(nil, C), rows, "before")
            compare(snapshot(reopened(t), now, 0), slow(rows, now, 0), "seed " .. seed)
        end
    end
end

spec["two and a half years, folded on the way"] = function()
    for seed = 20, 23 do
        local data = odd_history(seed, 1500, true)
        local last = data.page_view[#data.page_view]
        assert(last.start_ts - data.page_view[1].start_ts > 900 * 86400)
        local t = tally.new(nil, C)
        feed(t, data, "before")
        local now = last.start_ts + 50
        compare(snapshot(t, now, 0), slow(data, now, 0), "seed " .. seed)
        compare(snapshot(reopened(t), now, 0), slow(data, now, 0), "seed " .. seed)
    end
end

spec["saved and opened again after every row"] = function()
    local data = odd_history(5, 250, false)
    local straight, stop_and_go = tally.new(nil, C), tally.new(nil, C)
    local function both(name, row)
        straight:add(name, row)
        stop_and_go = reopened(stop_and_go)
        stop_and_go:add(name, row)
        stop_and_go:add(name, row)
    end
    local at = { coverage = 1, reader_event = 1, book_event = 1, prediction = 1 }
    for i, view in ipairs(data.page_view) do
        for name, n in pairs(at) do
            while data[name][n] and (data[name][n].page_view_id or view.id) <= view.id
                    and data[name][n].ts <= view.start_ts do
                both(name, data[name][n])
                n = n + 1
            end
            at[name] = n
        end
        both("page_view", view)
        if i % 60 == 0 then both("book", data.book[i / 60]) end
        assert_eq(snapshot(stop_and_go, view.start_ts, 60), snapshot(straight, view.start_ts, 60))
    end
    assert_eq(stop_and_go:upto(), straight:upto())
end

-- The people -----------------------------------------------------------------------------------------

local folder = os.getenv("RP_PEOPLE_DIR")
local COLUMNS = { "id", "book_id", "layout_id", "page", "awake_before_sleep_s", "start_ts", "utc_offset_min",
    "page_count", "progress", "total_s",
    "awake_s", "asleep_s", "covered_s", "sleep_count", "longest_sleep_s", "idle_before_sleep_s", "awake_before_sleep_s", "sleep_cause", "entered_by",
    "left_by", "layout_changed", "words", "cjk_chars", "start_xp", "word_offset" }

-- 0 on the page where a chapter ends, 1 before it, nil in the last chapter.
local function add_pages_left(row, ends)
    if not ends or not row.word_offset then return end
    local from = row.word_offset
    local to = from + (row.words or 0) + (row.cjk_chars or 0)
    for _, chapter_end in ipairs(ends) do
        if from < chapter_end then
            row.chapter_pages_left = to >= chapter_end and 0 or 1
            return
        end
    end
end

local function read_person(path)
    local data = { book = {}, coverage = {}, book_event = {}, reader_event = {}, prediction = {}, page_view = {} }
    local ends, has_column = {}, false
    for line in io.lines(path) do
        local name = line:match('^{"type":"([%a_]+)"')
        if name == "header" then
            has_column = assert(jsonl.decode(line)).schema >= 2
        elseif name == "toc_snapshot" then
            local row = assert(jsonl.decode(line))
            local sum, list = 0, {}
            for _, item in ipairs(row.items_json) do sum = sum + (item.words or 0); list[#list + 1] = sum end
            list[#list] = nil
            ends[row.book_id] = list
        elseif data[name] then
            local row = assert(jsonl.decode(line))
            if name == "page_view" then
                local slim = {}
                for _, column in ipairs(COLUMNS) do slim[column] = row[column] end
                if has_column then
                    slim.chapter_pages_left = row.chapter_pages_left
                else
                    add_pages_left(slim, ends[row.book_id])
                end
                row = slim
            elseif name == "prediction" then
                row.kind, row.visible = "chapter_eta", 1
                local seconds = row.koreader_avg_time * row.pages_left
                if row.id % 2 == 0 then
                    row.shown_key, row.shown_value = "left", math.floor(seconds / 60 + 0.5)
                else
                    row.shown_key, row.shown_value = "ends_at", math.floor(row.ts + seconds + 0.5)
                end
            end
            table.insert(data[name], row)
        end
    end
    return data
end

if folder then
    local part, parts = (os.getenv("RP_PEOPLE_PART") or "1/1"):match("^(%d+)/(%d+)$")
    local pipe = io.popen("ls '" .. folder .. "'")
    local number = 0
    for name in pipe:lines() do
        if name:match("%.jsonl$") then
            number = number + 1
            if number % parts == part % parts then
                spec["person " .. name] = function()
                    local data = read_person(folder .. "/" .. name)
                    local views = data.page_view
                    local t = tally.new(nil, C)
                    local report, state_ms, bytes
                    -- One tally all the way, saved and opened at each stop.
                    local fed = 0
                    for _, share in ipairs({ 0.31, 0.64, 1 }) do
                        local last = math.max(1, math.floor(#views * share))
                        local so_far = until_view(data, last)
                        local fresh = { book = data.book, coverage = so_far.coverage,
                            reader_event = so_far.reader_event,
                            book_event = so_far.book_event, prediction = so_far.prediction, page_view = {} }
                        for i = fed + 1, last do table.insert(fresh.page_view, views[i]) end
                        fed = last
                        feed(t, fresh, share == 0.64 and "before" or "after")
                        local now = views[last].start_ts + views[last].total_s + 1800
                        local want, scored = slow(so_far, now, views[last].utc_offset_min)
                        local got = snapshot(t, now, views[last].utc_offset_min)
                        compare(got, want, name)
                        local met = 0
                        for _, promise in ipairs(scored) do met = met + (promise.meets_target and 1 or 0) end
                        local again, ends, text_pages = 0, 0, 0
                        for _, day in pairs(got.days) do
                            again, ends = again + day.again, ends + day.end_pages
                            text_pages = text_pages + day.text_pages
                        end
                        report = string.format("%d views, %d sittings, %d of %d pages again, %d of %d at an end, "
                            .. "%d promises (%d arrive where the next chapter begins)", last, got.totals.sittings,
                            again, got.totals.pages, ends, text_pages, #scored, met)
                        local began = os.clock()
                        local line = assert(jsonl.encode(t:state()))
                        state_ms, bytes = (os.clock() - began) * 1000, #line
                        t = reopened(t)
                    end
                    print(string.format("%s: %s; state %d bytes, %.1f ms", name, report, bytes, state_ms))
                end
            end
        end
    end
    pipe:close()
end

return spec
