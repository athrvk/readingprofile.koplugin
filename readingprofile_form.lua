-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Reading form: the last 7 complete days against the reader's own normal, 0 to 100.
Works on a snapshot of the tally. Pure: no KOReader imports, no clock.

    form.of(snap, C) -> nil | { score, band, part|nil, n, young,
                                this  = { read_s, days, sitting_s },
                                usual = { read_s, days, sitting_s } }

    band   "much" | "full" | "normal" | "light" | "quiet"
    part   "T" | "D" | "S": reading time, days or sittings, the one that says why.
           nil if none of them can be said without contradicting the band
    n      days of history behind the normal, at most 56
    young  true while they are few

nil until there is a normal to compare with. The rules: docs/contracts-profile.md,
"Reading form".
]]

local constants = require("readingprofile_constants")
local phrases = require("readingprofile_phrases")

local form = {}

local WEEK = 7
-- The normal comes from the weeks that ended 7 to 63 days before yesterday.
local OLDEST = 63
local HALF_LIFE_DAYS = 28
-- Pulls the score toward 50 while the normal is young.
local SHRINK_DAYS = 14
-- Shorter sittings than this aren't worth a word.
local MIN_SITTING_S = 120
-- How far back days are kept one by one.
local KEPT_DAYS = 400

local PARTS = { "T", "D", "S" }
local FIELD = { T = "read_s", D = "days", S = "sitting_s" }
local SHARE = { T = 0.4, D = 0.3, S = 0.3 }

-- Of two in the middle, the lower one.
local function median(values)
    if #values == 0 then return 0 end
    table.sort(values)
    return values[math.floor((#values + 1) / 2)]
end

-- A day without an entry is a day on which nothing was read.
local function recorded(snap, day)
    local entry = snap.days[day]
    return day >= snap.first_day and not (entry and entry.recorded == false)
end

-- The three figures of the week that ends on `last`, or nil if part of it wasn't recorded.
local function week(snap, lengths, last)
    local read_s, days, sittings = 0, 0, {}
    for day = last - WEEK + 1, last do
        if not recorded(snap, day) then return nil end
        local entry = snap.days[day]
        if entry then
            read_s = read_s + entry.read_s
            if entry.reading then days = days + 1 end
        end
        for _, length in ipairs(lengths[day] or {}) do sittings[#sittings + 1] = length end
    end
    return { read_s = read_s, days = days, sitting_s = median(sittings) }
end

-- Where `value` lies among the usual weeks: 0 below all, 100 above all, 50 in the middle.
local function percentile(weeks, field, value)
    local below, all = 0, 0
    for _, past in ipairs(weeks) do
        all = all + past.weight
        if past[field] < value then
            below = below + past.weight
        elseif past[field] == value then
            below = below + past.weight / 2
        end
    end
    return 100 * below / all
end

local function weighted_median(weeks, field)
    local sorted, all = {}, 0
    for i, past in ipairs(weeks) do
        sorted[i] = past
        all = all + past.weight
    end
    table.sort(sorted, function(a, b) return a[field] < b[field] end)
    local sum = 0
    for _, past in ipairs(sorted) do
        sum = sum + past.weight
        if sum >= all / 2 then return past[field] end
    end
end

local function band_of(score, read_s)
    if read_s <= 0 then return "quiet" end
    if score >= 80 then return "much" end
    if score >= 60 then return "full" end
    if score >= 40 then return "normal" end
    if score >= 20 then return "light" end
    return "quiet"
end

-- Which way a band points. The figures under it must not say the opposite.
local SIDE = { much = 1, full = 1, normal = 0, light = -1, quiet = -1 }

-- What the reader would see of a figure.
local function written(name, value)
    if name == "T" then return phrases.rough(value) end
    if name == "S" then return math.floor(value / 60 + 0.5) end
    return value
end

local function part_of(band, at, this, usual)
    local side, best, best_rank = SIDE[band], nil, nil
    for _, name in ipairs(PARTS) do
        local now, before = this[FIELD[name]], usual[FIELD[name]]
        local fits = written(name, now) ~= written(name, before) and (now - before) * side >= 0
            and (name ~= "S" or math.min(now, before) >= MIN_SITTING_S)
        local rank = side == 0 and math.abs(at[name] - 50) or at[name] * side
        -- A little more than the best so far: a tie stays with the earlier part.
        if fits and (not best or rank > best_rank + 1e-9) then best, best_rank = name, rank end
    end
    return best
end

function form.of(snap, C)
    C = C or constants.defaults
    if not snap.first_day then return nil end
    local yesterday = snap.today - 1

    local recorded_days, reading_days = 0, 0
    for day = math.max(snap.first_day, yesterday - KEPT_DAYS), yesterday do
        if recorded(snap, day) then
            recorded_days = recorded_days + 1
            local entry = snap.days[day]
            if entry and entry.reading then reading_days = reading_days + 1 end
        end
    end
    if recorded_days < C.FORM_MIN_DAYS or reading_days < C.FORM_MIN_READING_DAYS then return nil end

    local lengths = {}
    for _, sitting in ipairs(snap.sittings) do
        local list = lengths[sitting.day] or {}
        lengths[sitting.day] = list
        list[#list + 1] = sitting.read_s
    end

    local this = week(snap, lengths, yesterday)
    if not this then return nil end

    -- Weeks without any reading are left out, so that a holiday distorts nothing.
    local weeks, covered, n = {}, {}, 0
    for back = WEEK, OLDEST do
        local past = week(snap, lengths, yesterday - back)
        if past and past.read_s > 0 then
            past.weight = 0.5 ^ (back / HALF_LIFE_DAYS)
            weeks[#weeks + 1] = past
            for age = back, math.min(back + WEEK, OLDEST) - 1 do
                if not covered[age] then
                    covered[age] = true
                    n = n + 1
                end
            end
        end
    end
    if #weeks == 0 then return nil end

    local raw, at = 0, {}
    for _, name in ipairs(PARTS) do
        at[name] = percentile(weeks, FIELD[name], this[FIELD[name]])
        raw = raw + SHARE[name] * at[name]
    end
    local score = math.floor(50 + (raw - 50) * n / (n + SHRINK_DAYS) + 0.5)
    local usual = {
        read_s = weighted_median(weeks, "read_s"),
        days = weighted_median(weeks, "days"),
        sitting_s = weighted_median(weeks, "sitting_s"),
    }
    local band = band_of(score, this.read_s)

    return {
        score = score, band = band, part = part_of(band, at, this, usual), n = n, young = n < C.FORM_YOUNG_DAYS,
        this = this, usual = usual,
    }
end

return form
