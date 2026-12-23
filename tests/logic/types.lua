-- SPDX-License-Identifier: AGPL-3.0-or-later
local constants = require("readingprofile_constants")
local types = require("readingprofile_types")

local TODAY = 20002
local C = {}
for name, value in pairs(constants.defaults) do C[name] = value end
C.TYPE_MIN, C.TYPE_LEAD, C.TYPE_MIN_DAYS, C.TYPE_MIN_READING_DAYS, C.TYPE_HOLD_DAYS = 0.3, 0.15, 28, 10, 30

-- The scales of the tests, so that tuning doesn't break them.
types.RAMPS = {
    steady = { 0.4, 0.8 }, patient = { 20, 60 }, nimble = { 1, 3 }, hungry = { 12, 2 },
    loyal = { 0.8, 1 }, curious = { 1, 3 },
}

--[[
A reader of `n` days up to yesterday. `read(ago, weekday)` returns a list of
sittings { minutes, band, book } for a day, weekday 1 being Monday.
]]
local function snapshot(n, read, today)
    today = today or TODAY
    local snap = { today = today, first_day = today - n, days = {}, sittings = {}, books = {} }
    for day = today - n, today - 1 do -- day 0 was a Thursday
        local list = read(today - day, (day + 3) % 7 + 1)
        if list then
            local entry = { read_s = 0, pages = 0, again = 0, reading = true, recorded = true,
                band_s = { m = 0, d = 0, e = 0, n = 0 } }
            for _, one in ipairs(list) do
                local band = one[2] or "n"
                entry.read_s, entry.pages = entry.read_s + one[1] * 60, entry.pages + one[1]
                entry.band_s[band] = entry.band_s[band] + one[1] * 60
                snap.sittings[#snap.sittings + 1] = { day = day, read_s = one[1] * 60, book_id = one[3] or 1 }
            end
            snap.days[day] = entry
        end
    end
    return snap
end

-- Every other day 20 minutes in the evening: nothing stands out.
local function plain(ago)
    return ago % 2 == 0 and { { 20, "e", ago % 4 } } or nil
end

local function of(snap, kept)
    return types.of(snap, kept, C)
end

local function finished(snap, days_each)
    for i, took in ipairs(days_each) do
        local done = snap.today - i
        snap.books[100 + i] = { finished_day = done, first_day = done - took + 1, first_seen_progress = 0 }
    end
    return snap
end

return {
    ["from when, and from which days"] = function()
        -- Nothing before 28 recorded days or 10 reading days.
        do
            assert_eq(of(snapshot(27, plain)), nil)
            assert_eq(of(snapshot(28, plain)) ~= nil, true)
            local function few(n) return function(ago) return ago <= n and { { 20 } } or nil end end
            assert_eq(of(snapshot(60, few(9))), nil)
            assert_eq(of(snapshot(60, few(10))) ~= nil, true)
            assert_eq(of({ today = TODAY, days = {}, sittings = {}, books = {} }), nil)
        end
        -- Only the last 90 complete days.
        do
            local snap = snapshot(200, function(ago)
                return ago > 90 and { { 100, "m" } } or ago % 3 == 0 and { { 20 } } or nil
            end)
            snap.days[snap.today] = { read_s = 9e5, pages = 1, again = 0, reading = true, recorded = true,
                band_s = { m = 9e5, d = 0, e = 0, n = 0 } }
            snap.sittings[#snap.sittings + 1] = { day = snap.today, read_s = 9e5, book_id = 1 }
            local got = of(snap)
            assert_eq(got.noun, "owl")
            assert_eq(got.proof.days, 90)
            assert_eq(got.scores.patient, 0)
            assert_eq(got.proof.shares, { m = 0, d = 0, e = 0, n = 1 })
        end
        -- Days that weren't recorded don't count against steady.
        do
            local snap = snapshot(60, function(ago) return ago <= 40 and ago % 5 ~= 0 and { { 20 } } or nil end)
            for ago = 41, 60 do snap.days[snap.today - ago] = { read_s = 0, pages = 0, again = 0, reading = false,
                recorded = false, band_s = { m = 0, d = 0, e = 0, n = 0 } } end
            assert_eq(of(snap).proof.adjective, { days = 32, recorded = 40 })
        end
    end,
    ["adjectives, one after the other"] = function()
        -- Steady.
        do
            local got = of(snapshot(40, function(ago) return ago % 5 ~= 0 and { { 20 } } or nil end))
            assert_eq(got.adjective, "steady")
            assert_near(got.scores.steady, 1, 1e-9)
            assert_eq(got.proof.adjective, { days = 32, recorded = 40 })
        end
        -- Patient.
        do
            local got = of(snapshot(40, function(ago) return ago % 3 == 0 and { { 58.6 } } or nil end))
            assert_eq(got.adjective, "patient")
            assert_eq(got.proof.adjective, { minutes = 59 })
        end
        -- Nimble, but only with short sittings.
        do
            local function thrice(minutes)
                return function(ago)
                    return ago % 3 == 0 and { { minutes }, { minutes }, { minutes } } or nil
                end
            end
            local got = of(snapshot(40, thrice(20)))
            assert_eq(got.adjective, "nimble")
            assert_eq(got.proof.adjective, { times = 3, minutes = 20 })
            assert_eq(of(snapshot(40, thrice(21))).scores.nimble, 0)
        end
        -- Hungry needs two books seen from the start.
        do
            local snap = finished(snapshot(40, function(ago) return ago % 3 == 0 and { { 20 }, { 20, "n", 2 } } or nil end),
                { 3, 2, 4 })
            local got = of(snap)
            assert_eq(got.adjective, "hungry")
            assert_eq(got.proof.adjective, { days = 3 })
            snap.books[101].first_seen_progress, snap.books[102].first_seen_progress = 0.1, nil
            assert_eq(of(snap).scores.hungry, 0)
        end
        -- Loyal needs two finished books.
        do
            local function one_book(ago) return ago % 3 == 0 and { { 20 } } or nil end
            assert_eq(of(snapshot(40, one_book)).scores.loyal, 0)
            local got = of(finished(snapshot(40, one_book), { 30, 30 }))
            assert_eq(got.adjective, "loyal")
            assert_eq(got.proof.adjective, { percent = 100 })
        end
        -- Curious counts books a week, in weeks with reading.
        do
            local got = of(snapshot(70, function(ago)
                if ago > 35 or ago % 7 ~= 1 and ago % 7 ~= 4 then return nil end
                return ago % 7 == 1 and { { 20, "n", 1 }, { 20, "n", 2 } } or { { 20, "n", 3 } }
            end))
            assert_eq(got.adjective, "curious")
            assert_eq(got.scores.curious, 1)
            assert_eq(got.proof.adjective, { books = 3 })
        end
        -- No adjective: only a noun.
        do
            local got, kept = of(snapshot(40, function(ago)
                return ago % 4 == 0 and { { 20 } } or nil
            end))
            assert_eq(got.adjective, nil)
            assert_eq(got.noun, "owl")
            assert_eq(got.proof.adjective, nil)
            assert_eq(got.is_new, true)
            assert_eq(kept, { noun = "owl", since_day = TODAY, past = {} })
        end
    end,
    ["which of two: the order, and a clear lead"] = function()
        -- The first time, the order decides within the lead.
        do
            -- Steady 0.9, patient 1: within the lead, and steady comes first.
            local snap = snapshot(50, function(ago) return ago % 25 >= 6 and { { 60 } } or nil end)
            local got = of(snap)
            assert_near(got.scores.steady, 0.9, 1e-9)
            assert_eq(got.scores.patient, 1)
            assert_eq(got.adjective, "steady")
        end
        -- A clear lead beats the order.
        do
            local snap = snapshot(50, function(ago) return ago % 25 >= 8 and { { 60 } } or nil end)
            local got = of(snap)
            assert_near(got.scores.steady, 0.7, 1e-9)
            assert_eq(got.adjective, "patient")
        end
        -- Without a clear lead the kept one stays.
        do
            local snap = snapshot(50, function(ago) return ago % 25 >= 6 and { { 60 } } or nil end)
            local kept = { adjective = "patient", noun = "owl", since_day = TODAY - 90, past = {} }
            local got, after = of(snap, kept)
            assert_eq(got.adjective, "patient")
            assert_eq(got.is_new, false)
            assert_eq(after, kept)
            assert_eq(got.proof.adjective, { minutes = 60 })
        end
    end,
    ["what is kept goes when it no longer holds"] = function()
        -- A kept noun stays at three tenths.
        do
            local function mixed(night) -- minutes of 100 at night, the rest in the morning
                return of(snapshot(40, function(ago)
                    return ago % 2 == 0 and { { night, "n" }, { 100 - night, "m" } } or nil
                end), { noun = "owl", since_day = TODAY - 5, past = {} })
            end
            assert_eq(mixed(30).noun, "owl")
            assert_eq(mixed(30).proof.noun, { percent = 30, band = "n" })
            assert_eq(mixed(29).noun, "bird")
            local reader = of(snapshot(40, function(ago) return ago % 2 == 0 and { { 20 } } or nil end),
                { noun = "reader", since_day = TODAY - 29, past = {} })
            assert_eq(reader.noun, "reader")
        end
        -- A kept part goes at once when it scores under the minimum, alone.
        do
            local snap = snapshot(50, function(ago) return ago % 25 >= 6 and { { 60, "m" } } or nil end)
            local kept = { adjective = "loyal", noun = "bird", since_day = TODAY - 1, past = {} }
            local got, after = of(snap, kept) -- no finished books: loyal is 0
            assert_eq({ got.adjective, got.noun, got.is_new }, { "steady", "bird", true })
            assert_eq(after.past, { { adjective = "loyal", noun = "bird", since_day = TODAY - 1 } })
            kept = { adjective = "patient", noun = "owl", since_day = TODAY - 1, past = {} }
            got = of(snap, kept)
            assert_eq({ got.adjective, got.noun }, { "patient", "bird" })
            -- From an older version.
            assert_eq(of(snap, { adjective = "thoughtful", noun = "bird", since_day = TODAY - 1 }).adjective, "steady")
        end
    end,
    ["a new type only after 30 days, and the old one is remembered"] = function()
        local snap = snapshot(50, function(ago)
            return ago % 25 >= 8 and { { 60, ago % 3 == 0 and "n" or "m" } } or nil
        end)
        local kept = { adjective = "steady", noun = "owl", since_day = TODAY - 29, past = {}, told = { id = "x" } }
        local got, after = of(snap, kept)
        assert_eq({ got.adjective, got.noun, got.is_new }, { "steady", "owl", false })
        assert_eq(after, kept)
        assert_eq(got.proof.noun, { percent = 35, band = "n" }) -- today's figure for the kept noun
        kept.since_day = TODAY - 30
        got, after = of(snap, kept)
        assert_eq({ got.adjective, got.noun, got.is_new }, { "patient", "bird", true })
        assert_eq(after, { adjective = "patient", noun = "bird", since_day = TODAY, told = { id = "x" },
            past = { { adjective = "steady", noun = "owl", since_day = TODAY - 30 } } })
        assert_eq(kept.adjective, "steady") -- what was given isn't changed
        assert_eq(select(2, of(snap, after)), after)
    end,
    ["what is remembered, also when it is spoilt"] = function()
        -- Only the last twenty types are remembered.
        do
            local past = {}
            for i = 1, 25 do past[i] = { noun = "bird", since_day = i } end
            local _, kept = of(snapshot(60, plain), { noun = "bird", since_day = TODAY - 40, past = past })
            assert_eq({ #kept.past, kept.past[1].since_day, kept.past[20].since_day }, { 20, 7, TODAY - 40 })
            assert_eq(#past, 25)
        end
        -- A spoilt day in what is kept.
        do
            local snap = snapshot(40, function(ago) return ago % 2 == 0 and { { 60, "n" } } or nil end)
            for _, since in ipairs({ "x", false, {} }) do
                local got, after = of(snap, { noun = "owl", since_day = since })
                assert_eq({ got.noun, got.is_new, after.since_day }, { "owl", false, TODAY - 1 })
            end
            assert_eq(select(2, of(snap, { noun = "owl" })).since_day, TODAY - 1)
        end
        -- A type kept while the clock was ahead.
        do
            local kept = { adjective = "curious", noun = "bird", since_day = TODAY + 365, past = {}, told = 1 }
            local snap = snapshot(60, plain)
            local got, new = of(snap, kept)
            assert_eq({ got.is_new and new.noun == "bird", new.since_day <= TODAY, new.told }, { false, true, 1 })
            assert_eq(kept.since_day, TODAY + 365)
            -- The hold starts now, and ends.
            local steady = { noun = "reader", since_day = TODAY + 365, past = {} }
            local read = snapshot(60, function() return { { 20, "n" } } end)
            got, new = of(read, steady)
            assert_eq({ got.noun, got.is_new, new.since_day }, { "reader", false, TODAY - 1 })
            read.today = TODAY + 31
            got = of(read, new)
            assert_eq(got.noun, "owl")
        end
        -- Kept without a type: told and said stay.
        do
            local _, after = of(snapshot(40, plain), { told = { id = "x" } })
            assert_eq(after.told, { id = "x" })
            assert_eq(after.noun, "evening")
        end
        -- Nothing keeps what was kept.
        do
            local kept = { adjective = "steady", noun = "owl", since_day = TODAY - 50, past = {}, told = { id = "x" } }
            local got, same = of(snapshot(20, plain), kept)
            assert_eq(got, nil)
            assert_eq(same, kept)
        end
    end,
    ["nouns"] = function()
        -- Nouns by the time of day.
        do
            for band, noun in pairs({ m = "bird", d = "tea", n = "owl", e = "evening" }) do
                local got = of(snapshot(40, function(ago)
                    return ago % 2 == 0 and { { 20, band } } or nil
                end))
                assert_eq(got.noun, noun, band)
                assert_eq(got.proof.noun, { percent = 100, band = band })
            end
            local function shares(e, n, m)
                local got = of(snapshot(40, function(ago)
                    return ago % 2 == 0 and { { e, "e" }, { n, "n" }, { m, "m" } } or nil
                end))
                return { got.noun, got.proof.noun.percent, got.proof.noun.band }
            end
            assert_eq(shares(50, 50, 0), { "evening", 50, "e" }) -- of two halves the earlier
            assert_eq(shares(49, 30, 21), { "reader", 49, "e" })
        end
        -- Weekend from 60 percent.
        do
            local function week(weekend, weekday_minutes)
                return function(_, weekday)
                    if weekday >= 6 then return { { weekend } } end
                    return weekday == 3 and { { weekday_minutes } } or nil
                end
            end
            assert_eq(of(snapshot(70, week(30, 40))).noun, "weekend")
            assert_eq(of(snapshot(70, week(30, 41))).noun, "owl")
        end
        -- Weekend: Saturday and Sunday, or Friday and Saturday.
        do
            local function on(a, b)
                return function(_, weekday) return (weekday == a or weekday == b) and { { 20 } } or nil end
            end
            local got = of(snapshot(70, on(6, 7)))
            assert_eq(got.noun, "weekend")
            assert_eq(got.proof.noun, { percent = 100, pair = "sat_sun" })
            assert_eq(got.proof.weekdays, { 0, 0, 0, 0, 0, 0.5, 0.5 })
            assert_eq(of(snapshot(70, on(5, 6))).proof.noun, { percent = 100, pair = "fri_sat" })
            assert_eq(of(snapshot(70, on(4, 5))).noun, "owl")
            assert_eq(of(snapshot(70, on(7, 1))).noun, "owl")
        end
    end,
}
