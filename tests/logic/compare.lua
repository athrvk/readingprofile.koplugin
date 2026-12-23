-- SPDX-License-Identifier: AGPL-3.0-or-later
-- How somebody reads within a sitting, and the battery: from the rows to the figures.
local compare = require("readingprofile_compare")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local tally = require("readingprofile_tally")

local C = constants.defaults
local DAY_S = 86400
local START = 1767225600 + 30 * DAY_S + 9 * 3600

-- `sittings` of 40 pages of 200 words in one book, a day apart, saved and read back at
-- each. change(row, page, sitting) makes them what they are.
local function read(sittings, change)
    local t, id = tally.new(nil, C), 0
    t:add("book", { id = 1, text_language = "en", first_seen_progress = 0 })
    for size = 1, 40 do t:add("layout", { id = size, font_size = size }) end
    for sitting = 1, sittings do
        local ts = START + sitting * DAY_S
        for page = 1, 40 do
            id = id + 1
            local row = { id = id, book_id = 1, layout_id = 22, start_ts = ts, utc_offset_min = 0, page = id,
                page_count = 10000, progress = id / 10000, awake_s = 61, covered_s = 0, sleep_count = 0,
                entered_by = "forward", left_by = "forward", touched = 1, layout_changed = 0, words = 200,
                uncommon_words = 20 }
            if change then change(row, page, sitting) end
            row.total_s = row.awake_s
            ts = ts + row.awake_s
            t:add("page_view", row)
        end
        t = tally.new(assert(jsonl.decode(assert(jsonl.encode(t:state())))), C)
    end
    return t:snapshot(START + (sittings + 1) * DAY_S, 0)
end

local spec = {}

-- A tenth more time for the first 1,000 words, on every page but its turn.
local function slow_start(row, page) if page <= 5 then row.awake_s = 67 end end

spec["the first pages of a sitting against later ones of the same book"] = function()
    each_case({
        { "a tenth slower", slow_start, 0.0953 },
        { "all alike", function() end, 0 },
        { "at another hour, another layout", function(row, page, sitting)
            slow_start(row, page)
            row.start_ts, row.awake_s = row.start_ts + sitting % 9 * 3600, row.awake_s + sitting % 2 * 9
        end, 0.09 },
        { "a menu on them", function(row, page) if page <= 5 then row.awake_s, row.covered_s = 67, 3 end end, nil },
        { "read before", function(row, page)
            slow_start(row, page)
            if page <= 5 then row.progress = 0.0001 end
        end, nil },
        { "away for a while", function(row, page, sitting)
            if page <= 5 and sitting > 1 then row.awake_s = 290 end
        end, nil },
    }, function(row)
        local sums = read(6, row[2]).first_pages
        if not row[3] then return assert_eq(sums, nil) end
        -- The first sitting is the start of the book, the last isn't over.
        assert_eq(sums[1], 4)
        assert_near(sums[2] / sums[1], row[3], 0.006)
    end)
end

spec["pages with more uncommon words against those with fewer"] = function()
    each_case({
        { "slower", function(row, page) if page % 2 == 0 then row.uncommon_words, row.awake_s = 40, 67 end end, 0.0953 },
        { "no list for the language", function(row) row.uncommon_words = nil end, nil },
        { "too few of them", function(row, page) if page <= 3 then row.uncommon_words = 90 end end, nil },
    }, function(row)
        local sums = read(6, row[2]).uncommon
        if not row[3] then return assert_eq(sums, nil) end
        assert_near(sums[2] / sums[1], row[3], 0.001)
    end)
end

spec["the size of the letters: of a book, and in the evening"] = function()
    local snap = read(9, function(row, page, sitting)
        -- From the 21st page on it is evening, but not on the last days.
        if page > 20 and sitting <= 7 then row.start_ts = row.start_ts + 10 * 3600 end
        if page > 20 and sitting <= 4 then row.layout_id = 24 end
        if page > 20 and sitting == 5 then row.layout_id = 20 end
    end)
    assert_eq(snap.books[1].sizes, { { size = 22, pages = 260 }, { size = 24, pages = 80 }, { size = 20, pages = 20 } })
    assert_eq(snap.size_days, { 7, 4, 1 })
end

spec["a difference is told once it is beyond chance, on whatever day one looks"] = function()
    -- 400 readers without any: 200 differences each, looked at after every one.
    local seed = 7
    local function chance()
        seed = seed * 16807 % 2147483647
        return seed / 2147483647
    end
    local function told(mean)
        local count = 0
        for _ = 1, 400 do
            local sums
            for _ = 1, 200 do
                local d = mean
                for _ = 1, 4 do d = d + 0.3 * (chance() - 0.5) end
                sums = compare.add(sums, d)
                if compare.proven(sums, 20, 0, 30) then
                    count = count + 1
                    break
                end
            end
        end
        return count / 4
    end
    assert(told(0) <= 5, "by chance")
    assert(told(0.08) >= 95, "not found")
end

-- The rows the recorder writes for `days` days, each an open and `sleeps` naps: `rate`
-- percent an hour awake, `idle` asleep. extra(add, ts, nap) adds to them.
local function drained(given)
    local t, id, level, known = tally.new(nil, C), 0, 100, nil
    local function add(ts, kind, value, duration_s, view)
        id = id + 1
        t:add("reader_event", { id = id, ts = ts, kind = kind, value = value, duration_s = duration_s, page_view_id = view })
    end
    local step = given.step or 1
    local function shown() return math.floor(level / step + 0.5) * step end
    for day = 1, given.days or 24 do
        local ts = START + day * DAY_S
        if level < 40 then level = 100 end
        known = shown()
        add(ts, "battery", known)
        add(ts, "charging", given.on_charger and 1 or 0)
        for nap = 1, 5 do
            local awake_s, asleep_s = 1500 + 300 * nap, given.asleep_s or nap == 5 and 6 * 3600 or 1200 * nap
            ts, level = ts + awake_s, level - given.rate * awake_s / 3600
            add(ts, "sleep", nil, nil, id)
            ts, level = ts + asleep_s, level - given.idle * asleep_s / 3600
            if given.charged and nap == 3 then level = 100 end
            add(ts, "wake", nil, asleep_s, id)
            if given.charged and nap == 3 then
                add(ts + 6, "battery", 100, nil, id - 1)
                known = 100
            elseif shown() ~= known then
                known = shown()
                add(ts + 6, "battery", known, nil, id - 1)
            end
        end
    end
    return t:snapshot(START + 40 * DAY_S, 0).battery, t:state().looks
end

spec["what an hour with an open book takes from the battery"] = function()
    each_case({
        { "3% an hour", { rate = 3, idle = 0.1 }, 3 },
        { "a lot of it asleep", { rate = 3, idle = 2 }, 3 },
        { "charged in its sleep", { rate = 3, idle = 0.1, charged = true }, 3 },
        { "in steps of 2%", { rate = 6, idle = 0.1, step = 2 }, 6 },
        { "too few hours", { rate = 10, idle = 0.1, days = 5 }, nil },
        { "on the charger", { rate = 3, idle = 0.1, on_charger = true }, nil },
        { "hardly anything, so not known well", { rate = 0.2, idle = 0 }, nil },
        { "asleep for too long to tell", { rate = 10, idle = 0.1, asleep_s = 15 * 3600 }, nil },
    }, function(row)
        local battery = drained(row[2])
        if not row[3] then return assert_eq(battery, nil) end
        assert_near(battery and battery.percent or 0, row[3], 0.1 * row[3])
    end)
    -- A level that stays the same isn't written, but was looked at: after 4 of the 5 naps
    -- of the day, the last one having nothing after it.
    local _, looks = drained({ rate = 0.1, idle = 0, days = 1 })
    assert_near(looks and looks[2] or 0, 2.5, 0.1)
end

return spec
