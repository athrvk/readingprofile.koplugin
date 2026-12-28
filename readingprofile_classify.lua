-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Sorts raw page_view rows: which pages were read, and which of them teach how
much about speed. Uses only the row, the expected time and the constants.
Pure: no KOReader imports.

    classify.units(counts) -> units|nil
    classify.page(row, expected_s, C, learning) -> { kind, weight }
    classify.observation(row, expected_s, C, learning) -> obs|nil
    classify.read_s(row, unit_s, C) -> seconds
    classify.sittings(rows, gap_s, C) -> { { first, last, start_ts, awake_s, words } ... }

The rules and their order: docs/contracts.md.
]]

local constants = require("readingprofile_constants")

local classify = {}

-- A finite number, at least 0. Anything else is missing.
local function amount(value)
    if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then return nil end
    return math.max(0, value)
end

-- Reading units: words, plus characters of scripts written without spaces.
function classify.units(counts)
    if type(counts) ~= "table" then return nil end
    local words, cjk_chars = amount(counts.words), amount(counts.cjk_chars)
    if not words and not cjk_chars then return nil end
    return (words or 0) + (cjk_chars or 0)
end

-- The least time anyone needs to read this much. Thai and its like count by the
-- letter, so characters go by much faster than words.
function classify.fastest_s(counts, C)
    C = C or constants.defaults
    return 60 * ((amount(counts.words) or 0) / C.MAX_READING_WPM
        + (amount(counts.cjk_chars) or 0) / C.MAX_READING_CPM)
end

-- Time on a page that counts as reading. A book that lies there until the device sleeps
-- wasn't read all that time: of the time without a touch counts what this reader still
-- needed for the page. `unit_s` = seconds a word takes, nil if not known yet.
function classify.read_s(row, unit_s, C)
    C = C or constants.defaults
    local page_s = math.max(0, (amount(row.awake_s) or 0) - (amount(row.covered_s) or 0))
    local idle_s = amount(row.idle_before_sleep_s)
    if idle_s then
        local units = classify.units(row) or 0
        -- A picture, or a page nobody counted.
        local needs_s = units > 0 and units * (unit_s or 60 / C.FIRST_SPEED_WPM) + C.TURN_COST_S or C.UNCERTAIN_MIN_S
        local still_s = math.max(0, needs_s - math.max(0, (amount(row.awake_before_sleep_s) or idle_s) - idle_s))
        -- With the button or the cover it was put down on purpose: maybe a slow page.
        if row.sleep_cause == "software" or idle_s > math.max(C.UNCERTAIN_MIN_S, C.UNCERTAIN_FACTOR * still_s) then
            page_s = math.max(math.min(page_s, still_s), page_s - math.max(0, idle_s - still_s))
        end
    end
    return math.min(page_s, C.PAUSE_CAP_MAX_S)
end

-- Returns kind, weight, and for pages with text also units, page time and cap.
local function sort_page(row, expected_s, C, learning)
    local awake_s = type(row) == "table" and amount(row.awake_s)
    if not awake_s or row.layout_changed == 1 then return "dropped", 0 end
    if row.touched == 0 and row.left_by == "forward" then return "auto", 0 end
    if row.entered_by ~= "forward" and row.entered_by ~= "open" or row.left_by ~= "forward" then
        return "dropped", 0
    end
    if row.counted ~= 1 then return "dropped", 0 end

    local units = classify.units(row)
    -- Counted, but the counts are gone, as in a share-safe export.
    if not units then return "dropped", 0 end
    if units == 0 then return "nontext", 0 end

    local page_s = math.max(0, awake_s - (amount(row.covered_s) or 0))
    if page_s == 0 or page_s < classify.fastest_s(row, C) then return "flip", 0 end

    expected_s = amount(expected_s) or units * 60 / C.FIRST_SPEED_WPM + C.TURN_COST_S
    local allowed_s = expected_s
    if learning then
        -- Nobody knows yet how slow this reader is.
        allowed_s = math.max(expected_s, units * 60 / C.LEARNING_SLOW_WPM + C.TURN_COST_S)
    end
    local cap_s = math.max(C.PAUSE_CAP_FLOOR_FACTOR * allowed_s,
        math.min(C.PAUSE_CAP_MAX_S, C.PAUSE_CAP_FACTOR * allowed_s))

    local idle_s = amount(row.idle_before_sleep_s)
    if idle_s then
        local used_s = math.max(0, (amount(row.awake_before_sleep_s) or idle_s) - idle_s)
        local still_s = math.max(0, expected_s - used_s)
        if idle_s > math.max(C.UNCERTAIN_MIN_S, C.UNCERTAIN_FACTOR * still_s) then
            return "uncertain", page_s > cap_s and 0 or C.UNCERTAIN_WEIGHT, units, page_s, cap_s
        end
    end
    if page_s > cap_s then return "pause", 0, units, page_s, cap_s end
    return "read", 1, units, page_s, cap_s
end

function classify.page(row, expected_s, C, learning)
    local kind, weight = sort_page(row, expected_s, C or constants.defaults, learning)
    return { kind = kind, weight = weight }
end

-- Time on the wall that a page took within its sitting: menus and short sleeps
-- too, because "ends at 21:40" is a time on the wall. A longer sleep ended the
-- sitting, so it doesn't count.
local function wall_s(row, page_s, gap_s)
    local awake_s, asleep_s = amount(row.awake_s) or 0, amount(row.asleep_s) or 0
    if (amount(row.longest_sleep_s) or asleep_s) > gap_s then asleep_s = 0 end
    return math.max(page_s, awake_s + asleep_s)
end

-- What a speed model learns from: read, uncertain and pause pages only.
function classify.observation(row, expected_s, C, learning)
    C = C or constants.defaults
    local kind, weight, units, page_s, cap_s = sort_page(row, expected_s, C, learning)
    if not units then return nil end
    return {
        book_id = row.book_id,
        kind = kind,
        weight = weight,
        words = units,
        clean_s = page_s <= cap_s and page_s or nil,
        session_s = math.min(wall_s(row, page_s, C.SITTING_GAP_S), cap_s),
        session_weight = kind == "uncertain" and C.UNCERTAIN_WEIGHT or 1,
    }
end

-- `rows` are page views of any books, in time order.
function classify.sittings(rows, gap_s, C)
    gap_s = amount(gap_s) or (C or constants.defaults).SITTING_GAP_S
    local sittings = {}
    if type(rows) ~= "table" then return sittings end

    local current, previous_end, slept
    for i, row in ipairs(rows) do
        if type(row) ~= "table" then row = {} end
        local start_ts = amount(row.start_ts)
        local away_s = start_ts and previous_end and start_ts - previous_end or 0
        if not current or slept or away_s > gap_s then
            current = { first = i, start_ts = start_ts, awake_s = 0, words = 0 }
            sittings[#sittings + 1] = current
        end
        current.last = i
        -- Covered for longer than the gap: a clock left on screen, not a menu. It counts as time away.
        local covered_s = amount(row.covered_s) or 0
        local left_alone = covered_s > gap_s
        current.awake_s = current.awake_s + math.max(0, (amount(row.awake_s) or 0) - (left_alone and covered_s or 0))
        current.words = current.words + (classify.units(row) or 0)

        -- A row without a start is taken to follow the one before it at once.
        start_ts = start_ts or previous_end
        previous_end = start_ts and start_ts + (amount(row.total_s) or 0)
        slept = left_alone or (amount(row.longest_sleep_s) or 0) > gap_s
    end
    return sittings
end

return classify
