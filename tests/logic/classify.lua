-- SPDX-License-Identifier: AGPL-3.0-or-later
local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")

-- 200 words in 50 s: 240 words a minute, and 51 s expected by default.
local function row(changes)
    local r = { book_id = 7, entered_by = "forward", left_by = "forward", touched = 1,
        layout_changed = 0, counted = 1, words = 200, cjk_chars = 0, start_ts = 1000,
        total_s = 50, awake_s = 50, asleep_s = 0, covered_s = 0, sleep_count = 0 }
    for k, v in pairs(changes or {}) do
        if v == "nil" then r[k] = nil else r[k] = v end
    end
    return r
end

local function view(start_ts, total_s, changes)
    local r = row(changes)
    r.start_ts, r.total_s, r.awake_s = start_ts, total_s, total_s - (r.asleep_s or 0)
    return r
end

-- Left open: awake_s until the sleep, the last idle_s of it without a touch.
local function left_open(awake_s, idle_s)
    return { awake_s = awake_s, awake_before_sleep_s = awake_s, idle_before_sleep_s = idle_s }
end

return {
    ["units: words and characters, and nothing that is no number"] = function()
        each_case({
            { "both", { words = 10, cjk_chars = 5 }, 15 }, { "words", { words = 10 }, 10 },
            { "characters", { cjk_chars = 5 }, 5 }, { "none on the page", { words = 0, cjk_chars = 0 }, 0 },
            { "not counted", {}, nil }, { "no row", nil, nil }, { "no table", "text", nil },
            { "nonsense", { words = 0 / 0, cjk_chars = math.huge }, nil },
            { "below zero", { words = -3, cjk_chars = 4 }, 4 },
        }, function(case) assert_eq(classify.units(case[2]), case[3]) end)
    end,

    ["what a page is, and what it weighs"] = function()
        local function check(case)
            local got = classify.page(type(case[2]) == "table" and row(case[2]) or case[2], case[5], case[6])
            assert_eq({ got.kind, got.weight }, { case[3], case[4] })
        end
        -- { what, changes to the row, kind, weight, expected seconds, constants }
        local rows = {
            { "rule 1: no table", "row", "dropped", 0 },
            { "rule 1: no time", { awake_s = "nil" }, "dropped", 0 },
            { "rule 1: a time that is no number", { awake_s = 0 / 0 }, "dropped", 0 },
            { "rule 1: laid out again", { layout_changed = 1 }, "dropped", 0 },
            { "rule 1 goes before rule 2", { layout_changed = 1, touched = 0 }, "dropped", 0 },
            { "rule 2: turned by itself", { touched = 0 }, "auto", 0 },
            { "rule 2: also when not counted", { touched = 0, entered_by = "jump", counted = 0 }, "auto", 0 },
            { "rule 2: closing is no turn", { touched = 0, left_by = "close" }, "dropped", 0 },
            { "rule 3: the page a book opens on", { entered_by = "open" }, "read", 1 },
            { "rule 3: left by open", { left_by = "open" }, "dropped", 0 },
            { "rule 4: not counted", { counted = 0, words = "nil", cjk_chars = "nil" }, "dropped", 0 },
            { "rule 4: unknown whether counted", { counted = "nil" }, "dropped", 0 },
            -- A share-safe export keeps `counted` and drops the counts: unknown, not empty.
            { "rule 4: counted, but the counts are gone", { words = "nil", cjk_chars = "nil" }, "dropped", 0 },
            { "rule 5: no text", { words = 0 }, "nontext", 0 },
            { "rule 5: no text, no time", { words = 0, awake_s = 0 }, "nontext", 0 },
            { "rule 6: exactly 900 a minute", { words = 150, awake_s = 10 }, "read", 1 },
            { "rule 6: one word more", { words = 151, awake_s = 10 }, "flip", 0 },
            { "rule 6: no time", { awake_s = 0 }, "flip", 0 },
            { "rule 6: covered all the time", { covered_s = 50 }, "flip", 0 },
            { "rule 6: covered longer than awake", { covered_s = 60 }, "flip", 0 },
            { "rule 6: too short without the window", { words = 150, awake_s = 20, covered_s = 11 }, "flip", 0 },
            -- 800 Thai letters in 50 s are 960 a minute: a normal reader.
            { "letters: read", { words = 0, cjk_chars = 800 }, "read", 1, 60 },
            { "letters: just read", { words = 0, cjk_chars = 800, awake_s = 19.3 }, "read", 1, 60 },
            { "letters: flicked", { words = 0, cjk_chars = 800, awake_s = 19.1 }, "flip", 0, 60 },
            { "letters and words: just read", { words = 150, cjk_chars = 250, awake_s = 16.1 }, "read", 1 },
            { "letters and words: flicked", { words = 150, cjk_chars = 250, awake_s = 15.9 }, "flip", 0 },
            -- 51 s expected, 20 s awake before the idle stretch: 31 s to go, limit 93 s.
            { "rule 7: idle up to the limit", left_open(113, 93), "read", 1 },
            { "rule 7: idle for longer", left_open(114, 94), "uncertain", 0.1 },
            { "rule 7: nothing to go, limit 60 s", left_open(120, 60), "read", 1 },
            { "rule 7: nothing to go, longer", left_open(121, 61), "uncertain", 0.1 },
            -- Above the cap of 204 s it teaches nothing about clean speed.
            { "rule 7: at the cap", left_open(204, 154), "uncertain", 0.1 },
            { "rule 7: above the cap", left_open(205, 155), "uncertain", 0 },
            -- Counted as nothing read before it: 51 s to go, limit 153 s.
            { "rule 7: awake time unknown", { awake_s = 160, idle_before_sleep_s = 153 }, "read", 1 },
            { "rule 7: unknown, longer", { awake_s = 160, idle_before_sleep_s = 154 }, "uncertain", 0.1 },
            { "rule 8: 4 times as long", { awake_s = 204 }, "read", 1 },
            { "rule 8: longer", { awake_s = 204.5 }, "pause", 0 },
            { "rule 8: never above 300 s", { awake_s = 300 }, "read", 1, 100 },
            { "rule 8: above 300 s", { awake_s = 300.5 }, "pause", 0, 100 },
            { "rule 8: a menu is no pause", { awake_s = 300, covered_s = 100 }, "read", 1 },
            -- 500 words at 100 a minute: 300 s expected, so twice that holds instead of 300 s.
            { "a slow reader's long page", { words = 500, awake_s = 600, total_s = 600 }, "read", 1, 300 },
            { "a slow reader's pause", { words = 500, awake_s = 601, total_s = 601 }, "pause", 0, 300 },
            { "expected time: no number", { awake_s = 204.5 }, "pause", 0, 0 / 0 },
            { "expected time: a text", { awake_s = 204.5 }, "pause", 0, "51" },
            -- 120 a minute: 101 s expected, so the cap is 300.
            { "C: first speed", { awake_s = 300 }, "read", 1, nil, constants.with({ FIRST_SPEED_WPM = 120 }) },
            { "C: cap", { awake_s = 101 }, "pause", 0, 50, constants.with({ PAUSE_CAP_FACTOR = 2 }) },
            { "C: fastest", { awake_s = 50 }, "flip", 0, nil, constants.with({ MAX_READING_WPM = 200 }) },
            { "C: uncertain", left_open(80, 20), "uncertain", 0.5, 50,
                constants.with({ UNCERTAIN_MIN_S = 10, UNCERTAIN_FACTOR = 1, UNCERTAIN_WEIGHT = 0.5 }) },
        }
        for _, by in ipairs({ "back", "jump", "close", "sleep", "rerender", "nil", "other" }) do
            rows[#rows + 1] = { "rule 3: entered by " .. by, { entered_by = by }, "dropped", 0 }
            rows[#rows + 1] = { "rule 3: left by " .. by, { left_by = by }, "dropped", 0 }
        end
        each_case(rows, check)
        assert_eq({ classify.page(nil), classify.page({}) },
            { { kind = "dropped", weight = 0 }, { kind = "dropped", weight = 0 } })
    end,

    ["a book left open until it sleeps counts as long as its page needs"] = function()
        -- 250 words at 240 a minute, and the turn: 63.5 s.
        local function left(awake_s, idle_s, before_s, cause)
            return row({ words = 250, awake_s = awake_s, idle_before_sleep_s = idle_s, awake_before_sleep_s = before_s,
                sleep_cause = cause })
        end
        each_case({
            { "read, never slept", row({ words = 250, awake_s = 200 }), nil, 200 },
            { "the timer, nobody there", left(487, 460, 460, "software"), nil, 63.5 + 27 },
            { "touched a minute into it", left(520, 460, 520, "software"), nil, 60 + 3.5 },
            { "a slow reader", left(460, 460, 460, "software"), 0.75, 188.5 },
            { "a timer shorter than the page", left(50, 50, 50, "software"), nil, 50 },
            { "the button after a long page", left(180, 180, 180, "button"), nil, 180 },
            { "the button after an hour", left(3600, 3600, 3600, "button"), nil, 63.5 },
            { "a picture", row({ words = 0, awake_s = 460, idle_before_sleep_s = 460, sleep_cause = "software" }), nil, 60 },
            { "never over five minutes", left(900, 100, 100, "software"), nil, 300 },
        }, function(case) assert_eq(classify.read_s(case[2], case[3]), case[4]) end)
    end,

    ["while learning the cap allows for 80 words a minute"] = function()
        -- 250 words at 50 a minute: 300 s. The model still expects 63.5 s, a cap
        -- of 254 s. Learning: 250 / 80 min + 1 s = 188.5 s, a cap of 377 s.
        local slow = row({ words = 250, awake_s = 300, total_s = 300 })
        assert_eq(classify.page(slow, 63.5).kind, "pause")
        assert_eq(classify.page(slow, 63.5, nil, true).kind, "read")
        assert_eq(classify.observation(slow, 63.5, nil, true).clean_s, 300)
        -- 377 s, and not a second more
        slow.awake_s = 377
        assert_eq(classify.page(slow, 63.5, nil, true).kind, "read")
        slow.awake_s = 378
        assert_eq(classify.observation(slow, 63.5, nil, true).session_s, 377)
        -- A page left until sleep is still uncertain: that limit stays as it was.
        local left = row({ words = 250, awake_s = 300, total_s = 900, idle_before_sleep_s = 290,
            awake_before_sleep_s = 300 })
        assert_eq(classify.page(left, 63.5, nil, true).kind, "uncertain")
    end,

    ["what a page teaches about speed and time"] = function()
        local function got(kind, weight, session_s, session_weight, clean_s, words)
            return { book_id = 7, kind = kind, weight = weight, words = words or 200, clean_s = clean_s,
                session_s = session_s, session_weight = session_weight }
        end
        -- { what, changes to the row, observation, expected seconds }
        each_case({
            { "read", { covered_s = 10, cjk_chars = 3 }, got("read", 1, 50, 1, 40, 203) },
            { "a pause counts up to the cap", { awake_s = 1000 }, got("pause", 0, 204, 1) },
            -- 75 s expected: the limit is 195 s after 10 s awake.
            { "left open: too long for the speed", left_open(490, 480), got("uncertain", 0, 300, 0.1), 75 },
            { "left open: a little", left_open(206, 196), got("uncertain", 0.1, 206, 0.1, 206), 75 },
            { "left open: up to the limit", left_open(205, 195), got("read", 1, 205, 1, 205), 75 },
            -- Short sleeps and menus count for the clock, never for the speed.
            { "a nap and a menu", { awake_s = 60, covered_s = 10, asleep_s = 90, longest_sleep_s = 60 },
                got("read", 1, 150, 1, 50) },
            { "a sleep up to 10 minutes", { asleep_s = 600, longest_sleep_s = 600 }, got("read", 1, 204, 1, 50) },
            { "a longer one: a new sitting", { asleep_s = 601, longest_sleep_s = 601 }, got("read", 1, 50, 1, 50) },
            { "longest sleep unknown", { asleep_s = 700 }, got("read", 1, 50, 1, 50) },
            { "auto", { touched = 0 } }, { "no text", { words = 0 } }, { "flicked", { awake_s = 1 } },
            { "laid out again", { layout_changed = 1 } }, { "turned back", { left_by = "back" } },
        }, function(case)
            local r, same = row(case[2]), row(case[2])
            assert_eq(classify.observation(r, case[4]), case[3])
            assert_eq(r, same, "the row is as it was")
        end)
        assert_eq(classify.observation(nil), nil)
    end,

    ["where one sitting ends and the next begins"] = function()
        local function s(first, last, start_ts, awake_s, words)
            return { first = first, last = last, start_ts = start_ts, awake_s = awake_s, words = words }
        end
        local gaps = { view(1000, 50), view(1650, 50), view(2300.5, 20) }
        -- { what, views, sittings, longest gap, constants }
        each_case({
            { "a gap of 600 s doesn't, one of 600.5 does", gaps,
                { s(1, 2, 1000, 100, 400), s(3, 3, 2300.5, 20, 200) } },
            { "a longer gap allowed", gaps, { s(1, 3, 1000, 120, 600) }, 601 },
            { "a shorter one", gaps, { s(1, 1, 1000, 50, 200), s(2, 2, 1650, 50, 200), s(3, 3, 2300.5, 20, 200) }, 599 },
            { "the gap from C", gaps, { s(1, 1, 1000, 50, 200), s(2, 2, 1650, 50, 200), s(3, 3, 2300.5, 20, 200) }, nil,
                constants.with({ SITTING_GAP_S = 100 }) },
            { "two books in one", { view(1000, 50, { book_id = 1 }),
                view(1100, 50, { book_id = 2, words = 0, cjk_chars = 30 }) }, { s(1, 2, 1000, 100, 230) } },
            { "a long sleep inside a view", { view(1000, 50),
                view(1050, 700, { asleep_s = 600.5, longest_sleep_s = 600.5 }), view(1750, 40),
                view(1790, 700, { asleep_s = 600, longest_sleep_s = 600 }), view(2490, 10) },
                { s(1, 2, 1000, 149.5, 400), s(3, 5, 1750, 150, 600) } },
            { "a clock over the page for a night, and a long menu", { view(1000, 50),
                view(1050, 28840, { covered_s = 28800 }), view(29890, 40), view(29930, 640, { covered_s = 600 }),
                view(30570, 10) }, { s(1, 2, 1000, 90, 400), s(3, 5, 29890, 690, 600) } },
            { "views that overlap", { view(5000, 50), view(1000, 50) }, { s(1, 2, 5000, 100, 400) } },
            { "no views", {}, {} }, { "nothing", nil, {} },
            { "no table", { "junk" }, { s(1, 1, nil, 0, 0) } },
            -- Without a start the time away is unknown: no new sitting.
            { "a start that is missing", { view(1000, 50), {}, view(1060, 10) }, { s(1, 3, 1000, 60, 400) } },
        }, function(case) assert_eq(classify.sittings(case[2], case[4], case[5]), case[3]) end)
    end,

    ["random rows never raise and keep the bounds"] = function()
        math.randomseed(3)
        local kinds = { read = 1, flip = 1, pause = 1, auto = 1, uncertain = 1, nontext = 1, dropped = 1 }
        local values = { 0, 1, -1, 60, 500, 1e9, 0 / 0, math.huge, "x", "forward", "open", {}, true }
        local names = { "awake_s", "covered_s", "words", "cjk_chars", "idle_before_sleep_s",
            "awake_before_sleep_s", "entered_by", "left_by", "touched", "counted", "layout_changed",
            "start_ts", "total_s", "longest_sleep_s" }
        local rows = {}
        for i = 1, 5000 do
            local r = row()
            for _ = 1, math.random(4) do r[names[math.random(#names)]] = values[math.random(#values + 1)] end
            local expected = values[math.random(#values + 1)]
            local got = classify.page(r, expected)
            assert_eq(kinds[got.kind], 1)
            assert_eq(got.weight >= 0 and got.weight <= 1, true)
            local obs = classify.observation(r, expected)
            if obs then
                assert_eq(obs.session_s >= 0 and obs.session_s < math.huge, true)
                assert_eq(obs.clean_s == nil or obs.clean_s <= obs.session_s, true)
            end
            rows[i] = r
        end
        local at = 0
        for _, s in ipairs(classify.sittings(rows)) do
            assert_eq(s.first, at + 1)
            assert_eq(s.last >= s.first and s.awake_s >= 0, true)
            at = s.last
        end
        assert_eq(at, #rows)
    end,
}
