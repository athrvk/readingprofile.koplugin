-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Whether a difference in the history is more than chance. Pure: no KOReader imports, no clock.

    compare.page(course, pace, page) -> pace     one page read, for the two below
    compare.first_pages(course) -> d | nil       a sitting: its first words against later ones
    compare.uncommon(course) -> d | nil          pages with more uncommon words against those with fewer
    compare.add(sums, d, most) -> sums           { n, sum, sum of squares }; d is cut at `most`
    compare.proven(sums, least_n, least, weight) -> mean | nil
    compare.look(sums, drop, awake_h, asleep_h) -> sums    the battery, at a wake
    compare.battery(sums) -> percent an hour, hours | nil

Every d is a difference of logarithms, one for each sitting or book, between pages of the
same book on the same day: so neither the language nor the book, the layout or the time
of day is in it. Pages of one sitting depend on each other, sittings hardly do.

    course   what a sitting has so far, made by compare.course()
    pace     of a book, { seconds, units, uncommon words, units they were counted in }
    page     { s, units, uncommon|nil, is_clean }     s: without the turn of the page
]]

local compare = {}

-- Units since the sitting began. Between the two is a stretch that belongs to neither.
local FIRST_TO, LATER_FROM, LATER_TO = 1000, 1500, 5000
local LEAST_FIRST, LEAST_LATER = 400, 1000
-- Units of a book after which its pace, and its share of uncommon words, can be a yardstick.
local PACE_UNITS, SHARE_UNITS = 2000, 3000
-- Someone was away, or leafed on: this many times slower or faster than the book's pace.
local FAR_OFF = 3
-- On fewer units the share of uncommon words is mostly chance. Pages needed on both sides.
local LEAST_UNITS, LEAST_PAGES = 60, 4
-- One wild sitting can't decide.
local MOST = 0.5
-- Shown by mistake to this share of readers at most, however often it is looked at.
local CHANCE = 0.05

local COURSE = { "at", "first", "first_units", "later", "later_units", "more", "more_units", "more_pages",
    "less", "less_units", "less_pages" }
compare.COURSE = COURSE

function compare.course()
    local course = {}
    for _, name in ipairs(COURSE) do course[name] = 0 end
    return course
end

local function put(course, name, pace, units)
    course[name] = course[name] + pace * units
    course[name .. "_units"] = course[name .. "_units"] + units
end

function compare.page(course, pace, page)
    pace = pace or { 0, 0, 0, 0 }
    local units, at = page.units, course.at
    course.at = at + units
    local times = pace[2] >= PACE_UNITS and page.s / units / (pace[1] / pace[2]) or 0
    if page.is_clean and times > 1 / FAR_OFF and times < FAR_OFF then
        -- The mean of logarithms: that of seconds is lower for the shorter stretch, by chance alone.
        local log_pace = math.log(page.s / units)
        if at + units <= FIRST_TO then
            put(course, "first", log_pace, units)
        elseif at >= LATER_FROM and at < LATER_TO then
            put(course, "later", log_pace, units)
        end
        if page.uncommon and units >= LEAST_UNITS then
            if pace[4] >= SHARE_UNITS then
                local side = page.uncommon / units > pace[3] / pace[4] and "more" or "less"
                put(course, side, log_pace, units)
                course[side .. "_pages"] = course[side .. "_pages"] + 1
            end
            pace[3], pace[4] = pace[3] + page.uncommon, pace[4] + units
        end
    end
    pace[1], pace[2] = pace[1] + page.s, pace[2] + units
    return pace
end

function compare.first_pages(course)
    if course.first_units < LEAST_FIRST or course.later_units < LEAST_LATER then return nil end
    return course.first / course.first_units - course.later / course.later_units
end

function compare.uncommon(course)
    if course.more_pages < LEAST_PAGES or course.less_pages < LEAST_PAGES then return nil end
    return course.more / course.more_units - course.less / course.less_units
end

function compare.add(sums, d, most)
    sums, most = sums or { 0, 0, 0 }, most or MOST
    d = math.max(-most, math.min(most, d))
    sums[1], sums[2], sums[3] = sums[1] + 1, sums[2] + d, sums[3] + d * d
    return sums
end

--[[
The mean, if it is at least `least` off zero and chance is ruled out. The page asks every
day, and a usual test would say yes sooner or later to everyone. This limit (Robbins'
mixture) holds for all days together; it is lowest at about 7 times `weight` differences.
]]
function compare.proven(sums, least_n, least, weight)
    if not sums or sums[1] < least_n then return nil end
    local n, mean = sums[1], sums[2] / sums[1]
    local variance = math.max(0, sums[3] - n * mean * mean) / (n - 1)
    local limit = variance * (n + weight) * math.log((n + weight) / (weight * CHANCE * CHANCE))
    if math.abs(mean) < least or sums[2] * sums[2] < limit then return nil end
    return mean
end

-- The battery ----------------------------------------------------------------------------

--[[
The level is known at an open and at a wake only, so every drop has a sleep in it. Over
many of them the two are told apart: drop = a * hours awake + b * hours asleep, by least
squares. Older ones fade, as the light, the Wi-Fi and the battery itself change.
]]
local FADE_H = 60
-- In a long sleep it may have been charged, or something else may have run.
local MOST_ASLEEP_H = 14
local LEAST_LOOKS, LEAST_H, MOST_ERROR = 15, 20, 0.07

function compare.look(sums, drop, awake_h, asleep_h)
    sums = sums or { 0, 0, 0, 0, 0, 0, 0, 0 }
    if drop < 0 or awake_h <= 0 or asleep_h > MOST_ASLEEP_H then return sums end
    local fade = 0.5 ^ (awake_h / FADE_H)
    for i, more in ipairs({ 1, awake_h, awake_h * awake_h, awake_h * asleep_h, asleep_h * asleep_h, awake_h * drop,
        asleep_h * drop, drop * drop }) do
        sums[i] = sums[i] * fade + more
    end
    return sums
end

function compare.battery(sums)
    if not sums or sums[1] < LEAST_LOOKS or sums[2] < LEAST_H then return nil end
    local n, hours, aa, ab, bb, ad, bd, dd = unpack(sums)
    local whole = aa * bb - ab * ab
    if whole <= 1e-6 * aa * bb then return nil end
    local awake, asleep = (ad * bb - bd * ab) / whole, (bd * aa - ad * ab) / whole
    if asleep < 0 then awake, asleep = ad / aa, 0 end
    -- The level comes in whole percents.
    local left = math.max(0, dd - awake * ad - asleep * bd) + n / 12
    local error_ = math.sqrt(left / (n - 2) * bb / whole)
    if error_ > MOST_ERROR * awake then return nil end
    return awake, hours
end

return compare
