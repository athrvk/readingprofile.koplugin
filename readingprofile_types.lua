-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
What kind of reader: an adjective for how and a noun for when, from the last 90
days. Fixed rules on a snapshot of the tally. Pure: no KOReader imports, no clock.

    types.of(snap, kept, C) -> nil | { adjective|nil, noun, scores, proof, is_new }, kept
        adjective  "steady" | "patient" | "nimble" | "hungry" | "loyal" | "curious"
        noun       "weekend" | "bird" | "tea" | "evening" | "owl" | "reader"
        kept       { adjective, noun, since_day, past = { { adjective, noun, since_day }, ... } }
    types.RAMPS     the scales, for tests

The type described is the kept one, with today's figures. `kept` is a new table
whenever something changed; the caller saves it. The rules and the shape of
`proof`: docs/contracts-profile.md, "Reader type".
]]

local constants = require("readingprofile_constants")

local types = {}

local PERIOD_DAYS = 90
-- Without a clear lead, the first time, the earlier one wins.
local ORDER = { "steady", "patient", "nimble", "hungry", "loyal", "curious" }

-- { nothing at, full score at }. Tuned on the made-up people marked "tune".
types.RAMPS = {
    steady = { 0.4, 0.85 },      -- reading days a recorded day
    patient = { 25, 60 },        -- minutes, the usual sitting
    nimble = { 1.2, 2 },         -- sittings a reading day
    hungry = { 12, 3 },          -- days a finished book took
    loyal = { 0.8, 0.95 },       -- share of sittings in the same book as the one before
    curious = { 1.3, 2.5 },      -- books read a week
}

local NIMBLE_MAX_MINUTES = 20
local SEEN_FROM_START = 0.1
local MIN_FINISHED = 2
-- Earlier types that are kept.
local MOST_PAST = 20
local WEEKEND_SHARE, BAND_SHARE = 0.6, 0.5
local NOUN_OF_BAND = { m = "bird", d = "tea", e = "evening", n = "owl" }
local BANDS = { "m", "d", "e", "n" }

local function round(value)
    return math.floor(value + 0.5)
end

local function ramp(value, scale)
    local at = (value - scale[1]) / (scale[2] - scale[1])
    return at <= 0 and 0 or math.min(1, at)
end

-- Of two in the middle, the lower one.
local function median(values)
    table.sort(values)
    return values[math.floor((#values + 1) / 2)]
end

-- 1 is Monday; day 0 was a Thursday.
local function weekday(day)
    return (day + 3) % 7 + 1
end

-- Sums over the complete days of the period.
local function look(snap)
    local from = math.max(snap.first_day, snap.today - PERIOD_DAYS)
    local sum = { recorded = 0, reading = 0, read_s = 0,
        band_s = { m = 0, d = 0, e = 0, n = 0 }, weekday_s = { 0, 0, 0, 0, 0, 0, 0 },
        sittings = 0, minutes = {}, pairs = 0, same = 0, took = {}, finished = 0 }
    for day = from, snap.today - 1 do
        local entry = snap.days[day]
        if not (entry and entry.recorded == false) then sum.recorded = sum.recorded + 1 end
        if entry then
            if entry.reading then sum.reading = sum.reading + 1 end
            sum.read_s = sum.read_s + entry.read_s
            for _, band in ipairs(BANDS) do sum.band_s[band] = sum.band_s[band] + entry.band_s[band] end
            local at = weekday(day)
            sum.weekday_s[at] = sum.weekday_s[at] + entry.read_s
        end
    end

    local weeks, previous = {}, nil
    for _, sitting in ipairs(snap.sittings) do
        if sitting.day >= from and sitting.day < snap.today then
            sum.sittings = sum.sittings + 1
            sum.minutes[sum.sittings] = sitting.read_s / 60
            if previous then
                sum.pairs = sum.pairs + 1
                if previous == sitting.book_id then sum.same = sum.same + 1 end
            end
            previous = sitting.book_id
            local week = math.floor((snap.today - 1 - sitting.day) / 7)
            weeks[week] = weeks[week] or {}
            weeks[week][sitting.book_id] = true
        end
    end
    local read_weeks, week_books = 0, 0
    for _, books in pairs(weeks) do
        read_weeks = read_weeks + 1
        for _ in pairs(books) do week_books = week_books + 1 end
    end
    sum.week_books = read_weeks > 0 and week_books / read_weeks or nil

    for _, book in pairs(snap.books) do
        if book.finished_day and book.finished_day >= from and book.finished_day < snap.today then
            sum.finished = sum.finished + 1
            if book.first_day and book.first_seen_progress and book.first_seen_progress < SEEN_FROM_START then
                sum.took[#sum.took + 1] = book.finished_day - book.first_day + 1
            end
        end
    end
    return sum
end

-- The figure behind each adjective, nil if it can't be worked out.
local function figures_of(sum)
    local figures = { minutes = median(sum.minutes) }
    figures.steady = sum.recorded > 0 and sum.reading / sum.recorded or nil
    figures.patient = figures.minutes
    figures.nimble = sum.reading > 0 and sum.sittings / sum.reading or nil
    figures.hungry = #sum.took >= MIN_FINISHED and median(sum.took) or nil
    figures.loyal = sum.finished >= MIN_FINISHED and sum.pairs > 0 and sum.same / sum.pairs or nil
    figures.curious = sum.week_books
    return figures
end

local function scores_of(figures)
    local scores = {}
    for _, name in ipairs(ORDER) do
        scores[name] = figures[name] and ramp(figures[name], types.RAMPS[name]) or 0
    end
    if not figures.minutes or figures.minutes > NIMBLE_MAX_MINUTES then scores.nimble = 0 end
    return scores
end

local function adjective_of(scores, kept, C)
    local best, second = nil, 0
    for _, name in ipairs(ORDER) do
        if not best or scores[name] > scores[best] then
            best, second = name, best and scores[best] or 0
        elseif scores[name] > second then
            second = scores[name]
        end
    end
    if scores[best] < C.TYPE_MIN then return nil end
    -- The sum of two decimals isn't exact: a lead of just TYPE_LEAD counts.
    if scores[best] - second >= C.TYPE_LEAD - 1e-9 then return best end
    if kept and kept.adjective then return kept.adjective end
    for _, name in ipairs(ORDER) do
        if scores[name] >= C.TYPE_MIN and scores[best] - scores[name] < C.TYPE_LEAD - 1e-9 then return name end
    end
end

-- The noun, and the two days of the larger weekend.
local function noun_of(sum)
    local w = sum.weekday_s
    local pair, share = "sat_sun", (w[6] + w[7]) / sum.read_s
    if w[5] + w[6] > w[6] + w[7] then pair, share = "fri_sat", (w[5] + w[6]) / sum.read_s end
    if share >= WEEKEND_SHARE then return "weekend", pair, share end
    for _, band in ipairs(BANDS) do
        if sum.band_s[band] / sum.read_s >= BAND_SHARE then return NOUN_OF_BAND[band], pair, share end
    end
    return "reader", pair, share
end

local function band_of(noun)
    for band, name in pairs(NOUN_OF_BAND) do
        if name == noun then return band end
    end
end

-- "reader" says that nothing stands out, which has no figure: always 1.
local function noun_score(sum, noun, share)
    if noun == "weekend" then return share end
    local band = band_of(noun)
    return band and sum.band_s[band] / sum.read_s or 1
end

local function noun_proof(sum, noun, pair, share)
    if noun == "weekend" then return { percent = round(100 * share), pair = pair } end
    local band = band_of(noun)
    if not band then
        band = "m"
        for _, name in ipairs(BANDS) do
            if sum.band_s[name] > sum.band_s[band] then band = name end
        end
    end
    return { percent = round(100 * sum.band_s[band] / sum.read_s), band = band }
end

local function adjective_proof(sum, figures, name)
    local value = name and figures[name]
    if not value then return nil end
    if name == "steady" then return { days = sum.reading, recorded = sum.recorded } end
    if name == "patient" then return { minutes = round(value) } end
    if name == "nimble" then return { times = round(value), minutes = round(figures.minutes) } end
    if name == "hungry" then return { days = value } end
    if name == "loyal" then return { percent = round(100 * value) } end
    if name == "curious" then return { books = round(value) } end
end

-- Everything in `kept`, with the new type in place of the old one.
local function replace(kept, adjective, noun, today)
    local new, past = {}, {}
    for name, value in pairs(kept or {}) do new[name] = value end
    for i, old in ipairs(kept and kept.past or {}) do past[i] = old end
    if kept and kept.noun then
        past[#past + 1] = { adjective = kept.adjective, noun = kept.noun, since_day = kept.since_day }
    end
    while #past > MOST_PAST do table.remove(past, 1) end
    new.adjective, new.noun, new.since_day, new.past = adjective, noun, today, past
    return new
end

function types.of(snap, kept, C)
    C = C or constants.defaults
    if not snap.first_day then return nil, kept end
    local sum = look(snap)
    if sum.recorded < C.TYPE_MIN_DAYS or sum.reading < C.TYPE_MIN_READING_DAYS or sum.read_s <= 0 then
        return nil, kept
    end

    local figures = figures_of(sum)
    local scores = scores_of(figures)
    if kept and kept.noun and (type(kept.since_day) ~= "number" or kept.since_day > snap.today) then
        -- The clock was ahead that day, or the state is spoilt. Counted from now on, but it isn't new.
        local copy = {}
        for name, value in pairs(kept) do copy[name] = value end
        copy.since_day = snap.today - 1
        kept = copy
    end
    local known = kept and kept.noun and kept or nil
    local noun, pair, share = noun_of(sum)
    if not known then
        kept = replace(kept, adjective_of(scores, nil, C), noun, snap.today)
    else
        -- What today's figures no longer support at all goes at once, the rest after a month.
        local is_due = snap.today - known.since_day >= C.TYPE_HOLD_DAYS
        local adjective = known.adjective
        if adjective and (scores[adjective] or 0) < C.TYPE_MIN then
            adjective = adjective_of(scores, nil, C)
        elseif is_due then
            adjective = adjective_of(scores, known, C)
        end
        if not is_due and noun_score(sum, known.noun, share) >= C.TYPE_MIN then noun = known.noun end
        if adjective ~= known.adjective or noun ~= known.noun then
            kept = replace(known, adjective, noun, snap.today)
        end
    end

    local shares, weekdays = {}, {}
    for _, band in ipairs(BANDS) do shares[band] = sum.band_s[band] / sum.read_s end
    for i, read_s in ipairs(sum.weekday_s) do weekdays[i] = read_s / sum.read_s end
    return {
        adjective = kept.adjective, noun = kept.noun, scores = scores, is_new = kept.since_day == snap.today,
        proof = {
            days = math.min(PERIOD_DAYS, snap.today - snap.first_day),
            noun = noun_proof(sum, kept.noun, pair, share),
            adjective = adjective_proof(sum, figures, kept.adjective),
            shares = shares, weekdays = weekdays,
        },
    }, kept
end

return types
