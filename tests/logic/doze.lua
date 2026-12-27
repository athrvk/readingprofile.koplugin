-- SPDX-License-Identifier: AGPL-3.0-or-later
-- "You may have drifted off": when it is said, and where the way back leads.
local C = require("readingprofile_constants").with({ DOZE_VIEWS = 150, DOZE_TIMER_OFF_S = 15, DOZE_AWAY_S = 3600,
    DOZE_KNOWN_PAGES = 20, DOZE_PAGE_UNITS = 60, DOZE_LEAST_PAGES = 3, DOZE_MOST_PAGES = 15, DOZE_PAGES_BEFORE = 3,
    DOZE_TIMES = 1.5, DOZE_MOST_TIMES = 3, DOZE_SURE = 4, DOZE_LEAST_SPREAD = 0.15, SITTING_GAP_S = 600 })
local doze = require("readingprofile_doze")

local START = 1767225600

-- An evening: `steady` pages of 40 to 60 seconds, then pages of the given times that, then
-- the one on which the device falls asleep after 900 s. change(rows, last) alters it.
local function evening(steady, slow, change)
    local rows, ts = {}, START
    local function page(seconds)
        local n = #rows + 1
        rows[n] = { id = n, book_id = 1, start_ts = ts, awake_s = seconds, covered_s = 0, total_s = seconds, words = 200,
            page = n, page_count = 400, start_xp = "/p[" .. n .. "]", counted = 1, entered_by = "forward",
            left_by = "forward", touched = 1, layout_changed = 0, sleep_count = 0 }
        ts = ts + seconds
        return rows[n]
    end
    for i = 1, steady do page(40 + i * 7 % 21) end
    for _, times in ipairs(slow) do page(50 * times) end
    local last = page(910)
    last.left_by, last.sleep_count, last.sleep_cause, last.suspend_setting_s = "sleep", 1, "software", 900
    last.idle_before_sleep_s, last.awake_before_sleep_s = 900, 910
    if change then change(rows, last) end
    return rows, last
end

local function found(rows, last, later)
    local answer = doze.find(last, rows, last.start_ts + 910 + (later or 8 * 3600), C)
    return answer and answer.page
end

local SLOW = { 1.6, 2, 1.8, 2.2 }

local spec = {}

spec["slower and slower, then nothing: back to the last page at the usual pace"] = function()
    local rows, last = evening(40, SLOW)
    assert_eq(doze.find(last, rows, last.start_ts + 9e4, C), { page = 40, page_count = 400, start_xp = "/p[40]" })
    each_case({
        { "three pages are enough", 40, { 2, 2, 2 }, nil, 40 },
        { "two are not", 40, { 3, 3 }, nil, nil },
        { "no slower than usual", 40, { 1, 1.1, 0.9, 1.2 }, nil, nil },
        { "a little slower", 40, { 1.3, 1.3, 1.3, 1.3 }, nil, nil },
        { "one page left open, no more", 40, { 1, 1, 12, 1 }, nil, nil },
        { "slow, and awake again", 40, { 2, 2, 2, 2, 1, 1, 1, 1, 1 }, nil, nil },
        { "slow from the first page of the evening", 40, SLOW, function(list, end_page)
            for i = 1, 39 do list[i].start_ts = list[i].start_ts - 86400 end
            for i = 40, #list do list[i].start_ts = list[i].start_ts + 1 end
            end_page.start_ts = end_page.start_ts + 1
        end, nil },
        { "too few pages to know the pace", 12, SLOW, nil, nil },
        { "most of them in another book", 40, SLOW, function(list) for i = 1, 30 do list[i].book_id = 2 end end, nil },
        { "pages that turned by themselves", 40, SLOW, function(list)
            for i = 41, 44 do list[i].touched = 0 end
        end, nil },
        { "pages looked at since", 40, SLOW, function(list, end_page)
            list[#list + 1] = { id = 99, book_id = 1, start_ts = end_page.start_ts + 7200, words = 200, awake_s = 5 }
        end, 40 },
    }, function(row)
        assert_eq(found(evening(row[2], row[3], row[4])), row[5])
    end)
end

spec["a reader whose pages always differ much needs more proof"] = function()
    local function uneven(list) for i = 1, 40 do list[i].awake_s = i % 2 == 0 and 80 or 31 end end
    assert_eq(found(evening(40, { 1.7, 1.7, 1.7 }, uneven)), nil)
    assert_eq(found(evening(40, { 1.7, 1.7, 1.7 })), 40)
end

spec["only if the device fell asleep by itself, an hour ago or more"] = function()
    each_case({
        { "the timer", {}, nil, 40 },
        { "not known, but the time says it", { sleep_cause = "unknown" }, nil, 40 },
        { "the button, also after the time of the timer", { sleep_cause = "button" }, nil, nil },
        { "the cover", { sleep_cause = "cover" }, nil, nil },
        { "from a menu", { idle_before_sleep_s = 4 }, nil, nil },
        { "not known, sooner than the timer", { sleep_cause = "unknown", idle_before_sleep_s = 600 }, nil, nil },
        { "later than the timer", { idle_before_sleep_s = 1300, awake_before_sleep_s = 1310 }, nil, nil },
        { "no timer", { suspend_setting_s = 0 }, nil, nil },
        { "the timer isn't known", { suspend_setting_s = false }, nil, nil },
        { "two sleeps on the page", { sleep_count = 2 }, nil, nil },
        { "59 minutes later", {}, 3540, nil },
        { "an hour later", {}, 3600, 40 },
        { "the clock was set back", {}, -86400, nil },
    }, function(row)
        local rows, last = evening(40, SLOW)
        for name, value in pairs(row[2]) do last[name] = value or nil end
        assert_eq(found(rows, last, row[3]), row[4])
    end)
end

return spec
