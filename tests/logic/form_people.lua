-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Reading form on the made-up people. Needs RP_PEOPLE_DIR; see snapshot_people.lua.
local form = require("readingprofile_form")
local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")

local BANDS = { "much", "full", "normal", "light", "quiet" }
local C = people.constants({ BAND_MIDDAY_H = 11, BAND_EVENING_H = 18, BAND_NIGHT_H = 21 })

local function median(values)
    table.sort(values)
    return values[math.floor((#values + 1) / 2)]
end

-- No long breaks, no holidays and few busy weeks: what they read has one normal.
local function even(traits)
    for _, who in ipairs(traits) do
        if who.gap_per_y > 2 or who.binge_per_y > 1 or who.week_sigma > 0.5 then return false end
    end
    return true
end

return {
    ["share of days in each band"] = function()
        local files = people.files()
        if not files then return end
        print("FORM file days none  much full normal light quiet  empty no-part median even")
        local bad = {}
        for _, path in ipairs(files) do
            local history = people.read(path)
            local count, scores, n, none, empty, no_part = {}, {}, 0, 0, 0, 0
            for _, band in ipairs(BANDS) do count[band] = 0 end
            people.days(history, C, function(snap)
                local got = form.of(snap, C)
                if not got then none = none + 1 return end
                n = n + 1
                scores[n] = got.score
                count[got.band] = count[got.band] + 1
                if got.this.read_s == 0 then empty = empty + 1 end
                if not got.part then no_part = no_part + 1 end
                assert(got.score >= 0 and got.score <= 100 and got.score == math.floor(got.score))
                local usual, this = got.usual, got.this
                if got.part == "D" then
                    assert(this.days ~= usual.days)
                    if got.band == "much" or got.band == "full" then assert(this.days > usual.days) end
                    if got.band == "light" or got.band == "quiet" then assert(this.days < usual.days) end
                end
            end)
            local steady, share = even(people.traits(history)), {}
            for i, band in ipairs(BANDS) do share[i] = 100 * count[band] / math.max(1, n) end
            local mid = n > 0 and median(scores) or 0
            print(string.format("FORM %s %4d %4d  %4.0f %4.0f %6.0f %5.0f %5.0f  %5.0f %7.0f %6d %s",
                history.header.truth.reader, n, none, share[1], share[2], share[3], share[4], share[5],
                100 * empty / math.max(1, n), 100 * no_part / math.max(1, n), mid, steady and "even" or "-"))
            if steady and n >= 60 and (mid < 45 or mid > 55 or share[5] > 10) then
                bad[#bad + 1] = history.header.truth.reader
            end
        end
        print("FORM even people outside the goal: " .. #bad .. " " .. table.concat(bad, " "))
    end,
}
