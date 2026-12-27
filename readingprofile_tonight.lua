-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
When this reader usually stops in the evening, and whether the chapter fits before it. Works on a
snapshot of the tally. Pure: no KOReader imports, no clock.

    tonight.of(snap, now, left, C) -> nil | { at, fits = "chapter"|"both"|nil }
        now   { ts, utc_offset_min }
        left  nil | { chapter = seconds|nil, both = seconds|nil }: until the chapter ends, and the
              one after it
        at    minutes after midnight, 0 to 1439: the middle of the ends
    tonight.ends(snap, C) -> list          minutes after 4 am, one for each evening, sorted

An evening belongs to the day on which it began: days begin at 4 am. Its end is when the last
sitting of the day ended, if that was in the evening or at night. nil without enough evenings, if
their ends lie far apart, long before the usual end, or once it is past.
]]

local constants = require("readingprofile_constants")

local tonight = {}

local DAY_MIN, DAY_START_MIN = 1440, 240

local function minute_of(ts, offset, day)
    return (ts / 60 + (offset or 0) - DAY_START_MIN) - day * DAY_MIN
end

function tonight.ends(snap, C)
    C = C or constants.defaults
    local last = {}
    for _, sitting in ipairs(snap.sittings) do
        local day = sitting.day
        if day < snap.today and day >= snap.today - C.TONIGHT_DAYS and not sitting.open and sitting.end_ts then
            last[day] = math.max(last[day] or 0, minute_of(sitting.end_ts, sitting.utc_offset_min, day))
        end
    end
    local ends, evening = {}, C.BAND_EVENING_H * 60 - DAY_START_MIN
    for _, minute in pairs(last) do
        if minute >= evening then ends[#ends + 1] = minute end
    end
    table.sort(ends)
    return ends
end

local function at_share(sorted, share)
    return sorted[math.max(1, math.ceil(#sorted * share))]
end

-- Whether this many seconds more fit: on nearly all evenings that lasted at least until now, even if it
-- takes longer than thought.
local function fits(ends, minute, usual, left_s, C)
    if not left_s or left_s <= 0 then return false end
    local done = minute + left_s / 60 * C.TONIGHT_LONGER
    if done > usual then return false end
    local lasting, enough = 0, 0
    for _, one in ipairs(ends) do
        if one >= minute then
            lasting = lasting + 1
            if one >= done then enough = enough + 1 end
        end
    end
    return lasting >= C.TONIGHT_LASTING and enough >= C.TONIGHT_SHARE * lasting
end

function tonight.of(snap, now, left, C)
    C = C or constants.defaults
    local minute = minute_of(now.ts, now.utc_offset_min, snap.today)
    if minute < C.BAND_EVENING_H * 60 - DAY_START_MIN or minute >= DAY_MIN then return nil end
    local ends = tonight.ends(snap, C)
    if #ends < C.TONIGHT_EVENINGS or at_share(ends, 0.75) - at_share(ends, 0.25) > C.TONIGHT_SPREAD_MIN then
        return nil
    end
    local usual = at_share(ends, 0.5)
    if minute >= usual or usual - minute > C.TONIGHT_AHEAD_MIN then return nil end
    left = left or {}
    local found = { at = math.floor(usual + DAY_START_MIN + 0.5) % DAY_MIN }
    if fits(ends, minute, usual, left.chapter, C) then
        found.fits = fits(ends, minute, usual, left.both, C) and "both" or "chapter"
    end
    return found
end

return tonight
