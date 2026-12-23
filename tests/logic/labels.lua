-- SPDX-License-Identifier: AGPL-3.0-or-later
local constants = require("readingprofile_constants")
local labels = require("readingprofile_labels")

local C = constants.defaults
local COURSE = setmetatable({ LABEL_BY_COURSE = true }, { __index = C })
local START = 20000

-- books = { { from = day, lang, furthest, finished, seen, chapter = { units, day of the book },
--     off = a day of the book without the plugin, words = { [day of the book] = units } } }
local function snapshot(books)
    local snap = { days = {}, books = {}, sittings = {} }
    for id, b in ipairs(books) do
        local last = 1
        for n in pairs(b.words) do last = math.max(last, n) end
        local first_day = START + (b.from or id)
        snap.books[id] = { lang = b.lang or "en", first_day = first_day, last_day = first_day + last - 1,
            furthest = b.furthest or 1, finished_day = b.finished and first_day + last - 1 or nil,
            first_seen_progress = b.seen or 0,
            first_chapter = b.chapter and { units = b.chapter[1], day = first_day + b.chapter[2] - 1 } or nil }
        if b.off then snap.days[first_day + b.off - 1] = { books = {}, recorded = false } end
        for n, units in pairs(b.words) do
            local day = first_day + n - 1
            snap.days[day] = snap.days[day] or { books = {} }
            snap.days[day].books[id] = { units = units, pages = 1, read_s = 1 }
        end
    end
    return snap
end

local function daily(count, units, step)
    local list = {}
    for n = 1, count, step or 1 do list[n] = units end
    return list
end

-- `book` first, then others that each read `units` on every of `days` days.
local function against(book, count, days, units, lang)
    local list = { book }
    for i = 1, count do list[i + 1] = { from = 10 * i, lang = lang, words = daily(days, units) } end
    return snapshot(list)
end

return {
    ["slow start"] = function()
        local two_days = { words = { 3000, 3000 } }
        local cases = { -- what, snapshot, { key, days, usual_days } or nil
            { "2 days against one", against(two_days, 5, 4, 7000), { "slow_start", 2, 1 } },
            { "4 other books are too few", against(two_days, 4, 4, 7000) },
            { "another language doesn't count", against(two_days, 5, 4, 7000, "hi") },
            { "others that never got so far don't count", against(two_days, 5, 1, 5000) },
            { "dropped ones that did count", against(two_days, 5, 1, 7000), { "slow_start", 2, 1 } },
            { "3 days against 2 isn't twice", against({ words = daily(3, 2000) }, 5, 9, 3000) },
            { "too little read", against({ words = { 500, 500 } }, 5, 4, 7000) },
            { "past the opening", against({ words = daily(8, 2500) }, 5, 9, 7000), { "slower", 8, 3 } },
            { "laid aside for weeks", against({ words = { [1] = 3000, [30] = 3000 } }, 5, 4, 7000) },
            { "begun in the middle", against({ seen = 0.4, words = { 3000, 3000 } }, 5, 4, 7000) },
            { "a slow first chapter, told as it was", against({ chapter = { 3000, 4 },
                words = { [1] = 1500, [4] = 3000, [5] = 1000 } }, 5, 4, 7000), { "slow_chapter", 4, 1 } },
            { "a short first chapter says little", against({ chapter = { 1500, 3 },
                words = { [1] = 1000, [3] = 500, [4] = 2000 } }, 5, 4, 7000), { "slow_start", 4, 1 } },
            { "a quick first chapter, then slower", against({ chapter = { 3000, 1 },
                words = { [1] = 3000, [6] = 1000 } }, 5, 4, 7000), { "slow_start", 6, 1 } },
            { "the first chapter is long ago", against({ chapter = { 3000, 4 },
                words = { [1] = 1500, [4] = 1500, [5] = 13000 } }, 5, 4, 8000), { "slower", 5, 2 } },
            { "a day without the plugin", against({ off = 2, words = { [1] = 3000, [3] = 3000 } }, 5, 4, 7000) },
        }
        for _, case in ipairs(cases) do
            local got = labels.slow_start(case[2], 1, C)
            assert_eq(got and { got.key, got.days, got.usual_days }, case[3], case[1])
        end

        -- "Usually" has to be true: two of six took as long.
        local mixed = { two_days }
        for i = 1, 6 do mixed[i + 1] = { from = 10 * i, words = i > 4 and { 3000, 3000 } or { 7000 } } end
        assert_eq(labels.slow_start(snapshot(mixed), 1, C), nil)

        -- Begun late in the evening and read on after breakfast: two dates, no two days.
        local snap = against(two_days, 5, 4, 7000)
        local late = (START + 1) * 86400 + 23 * 3600
        snap.sittings = { { book_id = 1, start_ts = late, end_ts = late + 3000 },
            { book_id = 1, start_ts = late + 36000, end_ts = late + 39000 } }
        assert_eq(labels.slow_start(snap, 1, C), nil)
        snap.sittings[2].end_ts = late + 90000
        assert_eq(labels.slow_start(snap, 1, C) ~= nil, true)
        assert_eq({ labels.slow_start(snap, 99, C), labels.book(snap, 99, C) }, {}, "an unknown book")
        assert_eq({ labels.slow_start(snapshot({}), 1, C), labels.book(snapshot({}), 1, C) }, {})
    end,

    ["a book's label"] = function()
        local rising = { 2600, 2800, 3200, 4000, 5000, 6500, 8000 }
        local burner = { 500, 400, 600, 500, 500, 600, 400, 500, 500, 500, 500, 500, 6000, 6000 }
        local cases = { -- what, book, label
            { "long gaps", { words = { [1] = 6000, [20] = 6000, [60] = 6000 } }, "companion" },
            { "a gap that may have been none", { off = 9, words = { [1] = 6000, [20] = 6000, [60] = 6000 } } },
            { "one long gap in a short time", { words = { [1] = 6000, [20] = 6000 } } },
            { "more and more", { words = rising }, "page_turner" },
            { "slow, then off", { words = burner }, "slow_burner" },
            { "slow and steady", { words = daily(20, 900) }, "deep_dive" },
            { "as always", { words = daily(9, 3000) } },
            { "too short to tell", { words = { 1000, 9000 } } },
        }
        for _, case in ipairs(cases) do
            for _, place in ipairs({ { 0.3 }, { 0.4, true }, { 0.7, false } }) do
                case[2].furthest = place[1]
                local got = labels.book(against(case[2], 5, 6, 3000), 1, COURSE)
                local want = place[2] ~= nil and case[3] and { key = case[3], provisional = place[2],
                    gap = case[3] == "companion" and 39 or 0 } or nil
                assert_eq(got, want, case[1] .. " at " .. place[1])
            end
            assert_eq(labels.book(against(case[2], 4, 6, 3000), 1, COURSE), nil, "too few others: " .. case[1])
            local plain = labels.book(against(case[2], 5, 6, 3000), 1, C)
            assert_eq(plain and plain.key, case[3] == "companion" and "companion" or nil, "as it ships: " .. case[1])
        end
    end,
}
