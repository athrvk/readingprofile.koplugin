-- SPDX-License-Identifier: AGPL-3.0-or-later
local constants = require("readingprofile_constants")
local form = require("readingprofile_form")

local TODAY = 20000

-- With this test's own values, whatever the constants file says.
local C = {}
for name, value in pairs(constants.defaults) do C[name] = value end
C.FORM_MIN_DAYS, C.FORM_MIN_READING_DAYS, C.FORM_YOUNG_DAYS = 14, 5, 21

local function of(snap)
    return form.of(snap, C)
end

-- `days` = { [days before today] = { minutes of each sitting } }
local function snapshot(first_ago, days, unrecorded)
    local snap = { today = TODAY, first_day = TODAY - first_ago, day_no = first_ago + 1, days = {}, sittings = {} }
    for ago = first_ago, 0, -1 do
        local minutes = days[ago]
        if minutes then
            local read_s = 0
            for _, m in ipairs(minutes) do
                read_s = read_s + m * 60
                snap.sittings[#snap.sittings + 1] = { day = TODAY - ago, read_s = m * 60 }
            end
            snap.days[TODAY - ago] = { read_s = read_s, reading = read_s >= 120, recorded = true }
        end
        if unrecorded and unrecorded[ago] then
            snap.days[TODAY - ago] = { read_s = 0, reading = false, recorded = false }
        end
    end
    return snap
end

local function every_day(first_ago, minutes)
    local days = {}
    for ago = 1, first_ago do days[ago] = { minutes } end
    return days
end

return {
    ["from when it says something, and how it leans on the first weeks"] = function()
        -- Nothing before 5 reading days.
        do
            local days = { [14] = { 30 }, [13] = { 30 }, [10] = { 30 }, [2] = { 30 }, [1] = { 1 } }
            assert_eq(of(snapshot(14, days)), nil)
            days[1] = { 2 }
            assert_eq(of(snapshot(14, days)) ~= nil, true)
        end
        -- Nothing before 14 recorded days.
        do
            assert_eq(of(snapshot(13, every_day(13, 30))), nil)
            assert_eq(of(snapshot(14, every_day(14, 30))) ~= nil, true)
        end
        -- No page read yet.
        do
            assert_eq(of({ today = TODAY, day_no = 0, days = {}, sittings = {}, books = {} }), nil)
        end
        -- Old normal, young normal.
        do
            assert_eq(of(snapshot(27, every_day(27, 30))).young, true)
            assert_eq(of(snapshot(28, every_day(28, 30))).young, false)
        end
    end,
    ["one usual week, this one fuller in every way"] = function()
        local days = {}
        for ago = 1, 7 do days[ago] = { 40 } end
        for ago = 8, 12 do days[ago] = { 20 } end
        local got = of(snapshot(14, days))
        -- raw 100, n = 7: 50 + 50 x 7 / 21
        assert_eq(got.score, 67)
        assert_eq(got.band, "full")
        assert_eq(got.part, "T")
    end,
    ["three usual weeks, worked out by hand"] = function()
        -- 16 days of history: windows end 7, 8 and 9 days before yesterday (8, 9, 10 days ago).
        local days = { [16] = { 60 }, [15] = { 10 }, [12] = { 20 }, [9] = { 40 }, [8] = { 30, 10 },
            [5] = { 50 }, [3] = { 20 } }
        -- ending 8 ago (days 14..8):  20 40 30 10    = 100 min, 3 days, median 20
        -- ending 9 ago (days 15..9):  10 20 40       =  70 min, 3 days, median 20
        -- ending 10 ago (days 16..10): 60 10 20      =  90 min, 3 days, median 20
        -- this week:                  50 20          =  70 min, 2 days, median 20
        local w7, w8, w9 = 0.5 ^ (7 / 28), 0.5 ^ (8 / 28), 0.5 ^ (9 / 28)
        local time = 100 * (w8 / 2) / (w7 + w8 + w9)
        local raw = 0.4 * time + 0.3 * 0 + 0.3 * 50
        local n = 9 -- days 8 to 16 ago
        local got = of(snapshot(16, days))
        assert_eq(got.score, math.floor(50 + (raw - 50) * n / (n + 14) + 0.5))
        assert_eq(got.score, 39)
        assert_eq(got.band, "light")
        assert_eq(got.part, "D")
        assert_eq(got.this, { read_s = 4200, days = 2, sitting_s = 1200 })
        assert_eq(got.usual, { read_s = 5400, days = 3, sitting_s = 1200 })
    end,
    ["a week with nothing is quiet"] = function()
        -- A week with nothing is quiet, whatever the score.
        do
            local days = every_day(14, 30)
            for ago = 1, 7 do days[ago] = nil end
            local got = of(snapshot(14, days))
            assert_eq(got.score, 33)
            assert_eq(got.band, "quiet")
        end
        -- A week with nothing is quiet once the normal is known.
        do
            local days = every_day(80, 30)
            for ago = 1, 7 do days[ago] = nil end
            local got = of(snapshot(80, days))
            assert_eq(got.score, 10) -- 50 - 50 x 56 / 70
            assert_eq(got.band, "quiet")
            assert_eq(got.part, "T")
            assert_eq(got.young, false)
            assert_eq(got.this, { read_s = 0, days = 0, sitting_s = 0 })
        end
    end,
    ["which weeks and days don't count"] = function()
        -- A holiday changes nothing.
        do
            local days = every_day(80, 30)
            for ago = 1, 7 do days[ago] = { 45 } end
            local without = of(snapshot(80, days))
            for ago = 20, 40 do days[ago] = nil end
            local with = of(snapshot(80, days))
            -- Windows that lie wholly in the holiday are gone; those at its edge stay.
            assert_eq(with.usual, without.usual)
            assert_eq(with.this, without.this)
            assert_eq(with.score > 80, true)
        end
        -- Today counts for nothing.
        do
            local days = every_day(30, 30)
            local before = of(snapshot(30, days))
            days[0] = { 200 }
            assert_eq(of(snapshot(30, days)), before)
        end
        -- Weeks that weren't recorded are left out.
        do
            local days, off = every_day(40, 30), {}
            for ago = 20, 40 do off[ago] = true end
            local got = of(snapshot(40, days, off))
            -- Left: windows ending 8 to 13 days ago, days 8 to 19: n = 12.
            assert_eq(got.young, true)
            for ago = 1, 7 do days[ago] = { 60 } end
            assert_eq(of(snapshot(40, days, off)).score, math.floor(50 + 35 * 12 / 26 + 0.5))
        end
        -- A day off within this week that wasn't recorded gives nothing.
        do
            assert_eq(of(snapshot(40, every_day(40, 30), { [3] = true })), nil)
        end
    end,
    ["a reason needs two figures that read differently"] = function()
        local days = every_day(80, 30)
        for ago = 1, 7 do days[ago] = { 30.2 } end
        local got = of(snapshot(80, days))
        -- Time and length are up by seconds only: 30 minutes, usually 30.
        assert_eq(got.score, 78)
        assert_eq(got.part, nil)
    end,
    ["no usual sitting under two minutes"] = function()
        -- The same time on each day of this week, but in stints too short to count.
        local days = {}
        for ago = 8, 80 do days[ago] = { ago > 30 and 10 or 30 } end
        local snap = snapshot(80, days)
        for ago = 1, 7 do snap.days[TODAY - ago] = { read_s = 1000, reading = true, recorded = true } end
        local got = of(snap)
        assert_eq({ got.band, got.this.sitting_s, got.usual.sitting_s, got.part }, { "light", 0, 1800, "T" })
        -- With the time as usual there is nothing left to say.
        for ago = 1, 7 do snap.days[TODAY - ago].read_s = 1800 end
        got = of(snap)
        assert_eq(got.part ~= "S", true)
    end,
    ["much from 80"] = function()
        local days = every_day(80, 30)
        for ago = 8, 80, 2 do days[ago] = nil end
        for ago = 1, 7 do days[ago] = { 45 } end
        local got = of(snapshot(80, days))
        assert_eq(got.score, 90)
        assert_eq(got.band, "much")
        assert_eq(got.part, "T")
    end,
}
