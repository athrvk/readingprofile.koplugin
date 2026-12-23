-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Reader types of the made-up people. Needs RP_PEOPLE_DIR; see snapshot_people.lua.
The type is worked out every morning, as for someone who opens the page daily.
]]

local people = assert(loadfile(TEST_ROOT .. "/tests/logic/snapshot_people.lua"))("builder")
local types = require("readingprofile_types")

local C = people.constants({ BAND_MIDDAY_H = tonumber(os.getenv("RP_MIDDAY")) or 11,
    BAND_EVENING_H = tonumber(os.getenv("RP_EVENING")) or 18, BAND_NIGHT_H = tonumber(os.getenv("RP_NIGHT")) or 21 })
local ORDER = { "steady", "patient", "nimble", "hungry", "loyal", "curious" }

-- What the traits say: sittings a week, their usual length, when, pages read again.
local function traits_text(history)
    local out = {}
    for _, who in ipairs(people.traits(history)) do
        local week, minutes, at = 0, 0, {}
        for _, slot in ipairs(who.slots) do
            week, minutes = week + slot.per_week, minutes + slot.per_week * slot.minutes
            at[#at + 1] = string.format("%gh x%g%s", slot.hour, slot.per_week,
                slot.weekend_x > 1.5 and " weekend x" .. slot.weekend_x or "")
        end
        out[#out + 1] = string.format("%.0f/week of %.0f min; %s; %g books at once; again %g: %s", week, minutes / week,
            table.concat(at, ", "), who.parallel_books, who.reread_per_100 + who.back_per_100, who.about)
    end
    return table.concat(out, " + ")
end

return {
    ["a table of the people and their types"] = function()
        local files = people.files()
        if not files then return end
        for _, path in ipairs(files) do
            local history = people.read(path)
            local reader, kept, changes, stale, shown, early =
                history.header.truth.reader, nil, 0, 0, 0, 0
            people.days(history, C, function(snap, day_no)
                local got, since = nil, kept and kept.since_day
                got, kept = types.of(snap, kept, C)
                if not got then return end
                shown = shown + 1
                if got.is_new and since then
                    changes = changes + 1
                    if snap.today - since < C.TYPE_HOLD_DAYS then early = early + 1 end
                end
                if got.adjective and got.scores[got.adjective] < C.TYPE_MIN then stale = stale + 1 end
                if day_no == 29 or day_no == 60 or day_no == 90 then
                    local scores = {}
                    for i, name in ipairs(ORDER) do scores[i] = string.format("%.2f", got.scores[name]) end
                    local s = got.proof.shares
                    print(string.format("TYPE\t%s\t%d\t%s\t%s\t%s\t%.0f/%.0f/%.0f/%.0f\t%s", reader, day_no,
                        got.adjective or "-", got.noun, table.concat(scores, " "), 100 * s.m, 100 * s.d, 100 * s.e,
                        100 * s.n, #history.header.truth.people > 1 and "shared" or ""))
                end
            end)
            print(string.format("WHO\t%s\t%d\t%d\t%d\t%d\t%s", reader, shown, changes, early, stale, traits_text(history)))
        end
    end,
}
