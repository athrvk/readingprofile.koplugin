-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Whether the reader seems to have fallen asleep over the last page, and where that began.
Pure: no KOReader imports, no clock.

    doze.is_asleep(last, now_ts, C)    whether the device fell asleep by itself on the page
                                       view `last`, long enough ago
    doze.find(last, rows, now_ts, C) -> { page, page_count, start_xp } | nil
        rows   page views in time order: C.DOZE_VIEWS from before `last` are of use. Any from
               then on are passed over
        page   the last page read at the reader's own pace; start_xp is its place in the
               text, which survives a new font size (nil in a PDF)

Two things must be true. The device fell asleep by itself: KOReader asked for it, and
nobody had touched the page for as long as its timer is set to. A Kindle's own timer
looks like the button, so there we say nothing. And the pages before it had become
slower than this reader's pace, by more than their pages differ anyway. If only one
of them is true, somebody was called away, or the text is hard.
]]

local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")

local doze = {}

local function median(list)
    table.sort(list)
    local n = #list
    return (list[math.floor((n + 1) / 2)] + list[math.floor(n / 2) + 1]) / 2
end

function doze.is_asleep(row, now_ts, C)
    C = C or constants.defaults
    local cause, limit, idle = row.sleep_cause, row.suspend_setting_s, row.idle_before_sleep_s
    -- With two sleeps the time untouched may belong to the one, the cause to the other.
    if row.sleep_count ~= 1 or cause ~= "software" and cause ~= "unknown" then return false end
    if not limit or limit <= 0 or not idle or not row.start_ts then return false end
    if math.abs(idle - limit) > C.DOZE_TIMER_OFF_S then return false end
    return now_ts - row.start_ts - (row.awake_before_sleep_s or idle) >= C.DOZE_AWAY_S
end

-- The logarithm of the seconds for a word, of a page that was read.
local function pace_of(row, C)
    local units = classify.units(row)
    if not units or units < C.DOZE_PAGE_UNITS then return nil end
    local kind = classify.page(row, nil, C).kind
    if kind ~= "read" and kind ~= "uncertain" and kind ~= "pause" then return nil end
    return math.log((row.awake_s - (row.covered_s or 0)) / units)
end

function doze.find(last, rows, now_ts, C)
    C = C or constants.defaults
    if not doze.is_asleep(last, now_ts, C) then return nil end
    local count_before = #rows
    while count_before > 0 and (rows[count_before].start_ts or 0) >= last.start_ts do count_before = count_before - 1 end

    -- Newest first: the pages of this book, and how many of them are of this sitting.
    local pages, in_sitting, is_sitting, later_ts = {}, 0, true, last.start_ts
    for i = count_before, math.max(1, count_before - C.DOZE_VIEWS + 1), -1 do
        local row = rows[i]
        local end_ts = (row.start_ts or 0) + (row.total_s or 0)
        if row.book_id ~= last.book_id or later_ts - end_ts > C.SITTING_GAP_S
                or (row.longest_sleep_s or 0) > C.SITTING_GAP_S then
            is_sitting = false
        end
        later_ts = row.start_ts or later_ts
        local pace = row.book_id == last.book_id and pace_of(row, C)
        if pace then
            pages[#pages + 1] = { row = row, pace = pace }
            if is_sitting then in_sitting = #pages end
        end
    end
    if #pages < C.DOZE_KNOWN_PAGES then return nil end

    local paces, off = {}, {}
    for i, page in ipairs(pages) do paces[i] = page.pace end
    local own = median(paces)
    for i, page in ipairs(pages) do off[i] = math.abs(page.pace - own) end
    -- 1.4826 makes of the median distance what a standard deviation would be.
    local spread = math.max(C.DOZE_LEAST_SPREAD, 1.4826 * median(off))

    -- Where the slow pages begin: every page adds how much nearer it is to the slow pace
    -- than to the own one, and the best sum has all the slow ones and none before.
    local slow, cap = math.log(C.DOZE_TIMES), math.log(C.DOZE_MOST_TIMES)
    local sum, total, best, count, total_there = 0, 0, 0, 0, 0
    for i = 1, math.min(in_sitting, C.DOZE_MOST_PAGES) do
        local times = math.min(cap, pages[i].pace - own)
        sum, total = sum + times - slow / 2, total + times
        if sum > best then best, count, total_there = sum, i, total end
    end
    if count < C.DOZE_LEAST_PAGES or in_sitting - count < C.DOZE_PAGES_BEFORE then return nil end
    local mean = total_there / count
    if mean < slow or mean * math.sqrt(count) < C.DOZE_SURE * spread then return nil end

    local from = pages[count + 1].row
    if not from.page then return nil end
    return { page = from.page, page_count = from.page_count, start_xp = from.start_xp }
end

return doze
