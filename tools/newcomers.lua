-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
More made-up readers than the 100 of tools/people.lua, for tests that need many: each has the
speed and the manners of one of them and the hours, the books at a time and the breaks of
another, all a little changed. And their habits change: every four weeks they read somewhat
more or less than before, and a third of them take up another reader's hours one day.

    newcomers(people, count, seed) -> a list like people.people, x001 and on, all of set "test"

The same numbers give the same readers.
]]

-- What belongs to a day and a shelf, and so comes from the second reader.
local HABITS = { "minutes_sigma", "week_sigma", "gap_per_y", "gap_median_d", "binge_per_y", "binge_days", "binge_x",
    "abandon_share", "parallel_books", "between_books_d", "resume_share", "resume_median_d", "chapter_stop_share" }
local MONTH, LEVEL_SD, CHANGERS = 28, 0.25, 1 / 3

return function(population, count, seed)
    local state = seed * 7919 % 2147483646 + 1
    local function unit()
        state = state * 48271 % 2147483647
        return state / 2147483647
    end
    local function normal(sd)
        return sd * math.sqrt(-2 * math.log(unit())) * math.cos(2 * math.pi * unit())
    end
    for _ = 1, 10 do unit() end
    local people = population.people
    local function someone() return people[math.floor(unit() * #people) + 1] end
    local function hours_of(other)
        local slots, often, long = {}, math.exp(normal(0.25)), math.exp(normal(0.2))
        for i, slot in ipairs(other.slots) do
            slots[i] = { hour = slot.hour + normal(0.5), sd_h = slot.sd_h, per_week = slot.per_week * often,
                minutes = slot.minutes * long, weekend_x = slot.weekend_x * math.exp(normal(0.3)) }
        end
        return slots
    end

    local list = {}
    for n = 1, count do
        local base, other = someone(), someone()
        local new = {}
        for key, value in pairs(base) do new[key] = value end
        for _, key in ipairs(HABITS) do new[key] = other[key] end
        new.id, new.set, new.shares_with = ("x%03d"):format(n), "test", nil
        new.about = "The pages of " .. base.id .. ", the days of " .. other.id
        new.langs = {}
        for i, entry in ipairs(base.langs) do
            local lang = {}
            for key, value in pairs(entry) do lang[key] = value end
            lang.wpm = lang.wpm * math.exp(normal(0.1))
            new.langs[i] = lang
        end
        new.days = 180 + math.floor(unit() * 186)
        new.slots, new.rate_levels = hours_of(other), {}
        local level = 0
        for month = 0, math.floor(new.days / MONTH) do
            new.rate_levels[month] = math.exp(level)
            level = math.max(-0.9, math.min(0.9, level + normal(LEVEL_SD)))
        end
        if unit() < CHANGERS then
            new.slots_later = { from = math.floor(new.days * (0.3 + 0.4 * unit())), slots = hours_of(someone()) }
        end
        list[n] = new
    end
    return list
end
