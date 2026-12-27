-- SPDX-License-Identifier: AGPL-3.0-or-later
-- When the evening usually ends, and whether the chapter fits before it.
local C = require("readingprofile_constants").defaults
local tonight = require("readingprofile_tonight")

local TODAY, OFFSET = 20000, 330

-- hours after midnight of that day; 24.5 is half past twelve at night, still the same evening
local function at(day, hours) return day * 86400 + hours * 3600 - OFFSET * 60 end

local function evenings(count, ends)
    local list = {}
    for ago = count, 1, -1 do
        local day = TODAY - ago
        -- An earlier sitting on the same day is not its end.
        list[#list + 1] = { day = day, end_ts = at(day, 19), utc_offset_min = OFFSET }
        list[#list + 1] = { day = day, end_ts = at(day, ends[ago % #ends + 1]), utc_offset_min = OFFSET }
    end
    return { today = TODAY, sittings = list }
end

local function plan(snap, hours, left_min)
    local found = tonight.of(snap, { ts = at(TODAY, hours), utc_offset_min = OFFSET }, left_min and left_min * 60, C)
    return found and { found.at / 60, found.fits } or nil
end

return {
    ["the usual end is said on evenings before it, from enough evenings that end close together"] = function()
        local usual = { 23.25, 23.5, 23.75 }
        each_case({
            { "an evening like the others", evenings(12, usual), 21, { 23.5, false } },
            { "past midnight it is still that evening", evenings(12, { 24.25, 24.5, 24.75 }), 24.1, { 0.5, false } },
            { "in the afternoon", evenings(12, usual), 17.5 },
            { "hours before it", evenings(12, { 25.5 }), 20 },
            { "already past it", evenings(12, usual), 23.6 },
            { "nine evenings", evenings(9, usual), 21 },
            { "a reader of the mornings", evenings(20, { 9 }), 21 },
            { "their ends lie far apart", evenings(20, { 19.5, 21, 22.5, 24 }), 19.2 },
            { "evenings of long ago", evenings(C.TONIGHT_DAYS + 5, usual), 21, { 23.5, false } },
        }, function(row) assert_eq(plan(row[2], row[3]), row[4]) end)
        local old = evenings(12, usual)
        old.today = TODAY + C.TONIGHT_DAYS
        assert_eq(tonight.of(old, { ts = at(old.today, 21), utc_offset_min = OFFSET }, nil, C), nil, "all of them long ago")
    end,

    ["a chapter fits only with time to spare, on nearly all evenings that lasted until now"] = function()
        local usual = { 23.25, 23.5, 23.75 }
        each_case({
            { "with time to spare", usual, 22, 40, true },
            { "only just", usual, 22, 60, false },
            { "longer than the evening", usual, 22, 120, false },
            { "before the usual end, but not on one evening in three", { 22.5, 23.5, 23.5 }, 22, 40, false },
            { "unknown how long it takes", usual, 22, nil, false },
        }, function(row) assert_eq(plan(evenings(12, row[2]), row[3], row[4]), { 23.5, row[5] }) end)
    end,
}
