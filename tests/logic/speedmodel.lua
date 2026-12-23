-- SPDX-License-Identifier: AGPL-3.0-or-later
local classify = require("readingprofile_classify")
local constants = require("readingprofile_constants")
local jsonl = require("readingprofile_jsonl")
local speedmodel = require("readingprofile_speedmodel")

local D = constants.defaults

-- A page as the recorder would store it, sent through classify as on the device.
local function read(m, book_id, words, seconds, changes)
    local row = { book_id = book_id, entered_by = "forward", left_by = "forward", touched = 1,
        layout_changed = 0, counted = 1, words = words, cjk_chars = 0, awake_s = seconds }
    for k, v in pairs(changes or {}) do row[k] = v end
    local obs = classify.observation(row, m:expected_page_s(book_id, words), nil, m:learning(book_id))
    m:update(obs)
    return obs and obs.kind
end

-- Seconds for a page at exactly this speed, with one second for the turn.
local function page_s(words, wpm)
    return words * 60 / wpm + 1
end

local function random(seed)
    local state = seed * 7919 + 1
    local r = {}
    function r.unit()
        state = state * 48271 % 2147483647
        return state / 2147483647
    end
    function r.normal()
        local sum = -6
        for _ = 1, 12 do sum = sum + r.unit() end
        return sum
    end
    -- Uneven, but page_s on average.
    function r.page_s(words, wpm, noise)
        return words * 60 / wpm * math.exp(noise * r.normal() - noise ^ 2 / 2) + 1
    end
    return r
end

-- Plays reading into a model. A step is { book, pages, units a minute } and any of
--   words     units a page, 250 if nothing is said; letters = true for characters
--   noise     how much the pages scatter, 0 if nothing is said
--   s, times  instead of a speed: seconds a page, or times what the model expects
--   every, extra   so many seconds more on every so-manieth page
--   kind      what classify has to make of each page; row = changes to the row
--   lang      set for the book first, false for none
--   obs       given to the model as it is
-- { again = 20, step, step } plays its steps so often. `each` is called after every page of a plain step.
local function play(m, r, steps, each)
    for _, step in ipairs(steps) do
        for _ = 1, step.again or 0 do play(m, r, step) end
        if step.lang ~= nil then m:set_language(step[1], step.lang or nil) end
        if step.obs then m:update(step.obs) end
        local words = step.words or 250
        for page = 1, step.again and 0 or step[2] or 0 do
            local wpm = step.times and m:clean_wpm(step[1]) / step.times or step[3]
            local seconds = step.s or step.noise and r.page_s(words, wpm, step.noise) or page_s(words, wpm)
            if step.every and page % step.every == 0 then seconds = seconds + step.extra end
            local changes = step.letters and { words = 0, cjk_chars = words } or step.row
            local kind = read(m, step[1], words, seconds, changes)
            if step.kind then assert_eq(kind, step.kind) end
            if each then each(page) end
        end
    end
end

local function read_evenly(m, book_id, pages, wpm)
    play(m, nil, { { book_id, pages, wpm } })
end

-- Everything a caller can see, for the books given or for two and an unknown one.
local function answers(m, ids)
    local out = {}
    for i, id in ipairs(ids or { 1, 2, 3, 99 }) do
        out[i] = { m:learning(id), m:predict(id, 3000, 12), m:expected_page_s(id, 250), { m:clean_wpm(id) } }
    end
    return out
end

local function is_between(value, range, what)
    if range and not (value >= range[1] and value <= range[2]) then
        error(("%s %.4f, not in %g to %g"):format(what, value, range[1], range[2]), 0)
    end
end

-- What any answer has to be: finite and in order.
local function assert_sound(m, pages)
    for _, id in ipairs({ 0, 1, 2, 3, 99 }) do
        local p, expected = m:predict(id, 3000, pages), m:expected_page_s(id, 250)
        local wpm, low, high = m:clean_wpm(id)
        assert_eq(0 <= p.low_s and p.low_s <= p.mid_s and p.mid_s <= p.high_s and p.high_s < math.huge
            and expected < math.huge, true, "time")
        assert_eq(0 < low and low <= wpm and wpm <= high and high < math.huge, true, "speed")
    end
end

-- Book 1 has no language, book 2 is English, book 3 Hindi.
local function used_model(params)
    local m = speedmodel.new(nil, params)
    m:set_language(2, "en")
    m:set_language(3, "hi")
    local r = random(5)
    for i = 1, 60 do
        read(m, i % 7 < 4 and 1 or 2, 230, r.page_s(230, i % 7 < 4 and 210 or 150, 0.3))
        if i % 20 == 0 then read(m, 1, 230, 900) end
        if i % 5 == 0 then read(m, 3, 230, r.page_s(230, 110, 0.3)) end
    end
    return m
end

local function params(changes)
    local p = { model = "speed", weights_version = 3, feature_version = 1, languages = { "*" }, tensors = {},
        params = { first_speed_wpm = 200, first_speed_sd = 0.5, new_book_prior_words = 1500, speed_noise_sd = 0.3,
            speed_noise_words = 250, speed_drift_sd = 0.03, speed_outlier_sd = 2, range_sd = 1.28,
            lateness_rate = 0.04 } }
    for k, v in pairs(changes or {}) do p.params[k] = v end
    return p
end

local NOISE = D.SPEED_NOISE_SD ^ 2

-- Rows of the first table ------------------------------------------------------
-- { what, reading, book, its units a minute, how near (nil: only the time) }, and any of
--   time      the time to come, as a share of what that speed alone gives; and how near
--   learning  whether the book's speed is still being learned
--   last      the average over so many last pages, in place of the end
--   seeds     the average over so many readers; each: how near every one of them is
--   params    of a model file

local speeds = {
    { "a first book", {}, 1, 240, 1e-9, time = { 1, 1e-9 }, learning = true },
    { "no book", {}, nil, 240, 1e-9 },
    { "a file's first speed", {}, 1, 200, 1e-9, params = params() },
    { "a file's speed for Hindi", { { 1, lang = "hi" } }, 1, 100, 1e-9, params = params({ first_speed_wpm_hi = 100 }) },
    { "German isn't in the file", { { 1, lang = "de" } }, 1, 190, 1e-9, params = params({ first_speed_wpm_hi = 100 }) },
    { "nor is English", { { 1, lang = "en" } }, 1, 200, 1e-9, params = params({ first_speed_wpm_hi = 100 }) },
    { "a language changed before the first page", { { 1, lang = "hi" }, { 1, lang = "en" } }, 1, 240, 1e-9 },
    { "a language for no book", { { nil, lang = "hi" } }, 1, 240, 1e-9 },

    { "a few even pages", { { 1, 12, 240 } }, 1, 240, 0.012 },
    { "read, with a pause every tenth page", { { 1, 300, 200, every = 10, extra = 300 } }, 1, 200, 0.05,
        time = { 1 + 22.8 / 75, 0.05 }, last = 100 }, -- such a page counts as its cap: 4 x 76 s
    { "every tenth page 3.7 times as long, but no pause", { { 1, 400, 200, every = 10, extra = 202.5, kind = "read" } },
        1, 200, 0.2, time = { 1.27, 0.05 }, last = 300 },
    { "15 s a page that only the clock saw", { { again = 300, { obs = { book_id = 1, kind = "read", weight = 1,
        words = 250, clean_s = 76, session_s = 91, session_weight = 1 } } } }, 1, 200, 0.02, time = { 1.2, 0.03 } },

    { "a new book after others", { { 1, 40, 180 }, { 2, 40, 200 }, { 3, 40, 220 }, { 4, 40, 200 }, { 5, 40, 180 },
        { 6, 40, 220 } }, 99, 200, 0.06 },
    { "fast in English", { { 1, lang = "en" }, { 2, lang = "hi" }, { again = 60, { 1, 1, 300, noise = 0.15 },
        { 2, 1, 110, noise = 0.15 } } }, 1, 300, 0.05 },
    { "and slow in Hindi, page by page in turn", { { 1, lang = "en" }, { 2, lang = "hi" }, { again = 60,
        { 1, 1, 300, noise = 0.15 }, { 2, 1, 110, noise = 0.15 } } }, 2, 110, 0.05 },
    { "a new English book of that reader", { { 1, 60, 300, lang = "en" }, { 2, 60, 110, lang = "hi" },
        { 3, lang = "en" } }, 3, 300, 0.06, learning = false },
    { "a new Hindi one", { { 1, 60, 300, lang = "en" }, { 2, 60, 110, lang = "hi" }, { 4, lang = "hi" } }, 4, 110, 0.06 },
    { "a very slow book of an even reader", { { 1, 60, 120, words = 300 }, { 2, 45, 30, words = 300 } }, 2, 30, 0.1 },

    -- The learning ends with the fifth page or the 1,000th word, whichever is later, whatever the books.
    { "10 pages of pauses", { { 1, 10, s = 900, kind = "pause" } }, 1, 240, 0.01, learning = true },
    { "20 pages left open", { { 1, 20, s = 505, row = { idle_before_sleep_s = 500, awake_before_sleep_s = 500 },
        kind = "uncertain" } }, 1, 240, 0.01, learning = true },
    { "uncertain pages that count", { { again = 20, { obs = { book_id = 1, kind = "uncertain", weight = 0.1,
        words = 250, clean_s = 64, session_s = 64, session_weight = 0.1 } } } }, 1, 240, 0.05, learning = true },
    { "skimmed in English: not learned", { { 1, 10, 800, lang = "en", kind = "read" } }, 1, 240, 0.01, learning = true },
    { "skimmed, in a language we don't know", { { 1, 10, 800, lang = "xx" } }, 1, 240, 0.01, learning = true },
    { "without a language they may be letters", { { 1, 10, 800 } }, 1, 800, 0.2, learning = false },
    { "skimmed, then read", { { 1, 10, 800, lang = "en" }, { 1, 5, 240 } }, 1, 240, 0.05, learning = false },
    { "a child: slow pages do end it", { { 1, 5, 70, lang = "en" } }, 1, 85, 0.18, learning = false },
    { "English learned, Hindi not", { { 1, 5, 240, lang = "en" }, { 2, lang = "hi" } }, 2, 125, 0.01, learning = true },
    { "Hindi, in two books", { { 2, 3, 110, lang = "hi" }, { 3, 2, 110, lang = "hi" } }, 2, 110, 0.05, learning = false },
    { "a book without a language is learned by itself", { { 1, 40, 240, lang = "en" } }, 7, 240, 0.02, learning = true },
}
local function speed_row(...) speeds[#speeds + 1] = { ... } return speeds[#speeds] end
for lang, wpm in pairs({ en = 240, hi = 125, de = 190, eu = 120, ko = 245, cs = 240, xx = 240, zh = 420, ["zh-TW"] = 420,
    ja = 450, th = 800, lo = 800, km = 800, my = 800, bo = 800, ["en-US"] = 240, ["hi_IN"] = 125, HI = 125, no = 200,
    nb = 200, ["nn-NO"] = 200, [""] = 240, hindi = 240, ["123"] = 240, [5] = 240, [true] = 240 }) do
    speed_row("a book in " .. tostring(lang), { { 1, lang = lang } }, 1, wpm, 1e-9, nil).time = { 1, 1e-9 }
end
for _, case in ipairs({ { 250, 5 }, { 100, 10 }, { 200, 5 }, { 199, 6 }, { 600, 5 } }) do
    for page = case[2] - 1, case[2] do
        speed_row(page .. " pages of " .. case[1], { { 1, page - 2, 240, words = case[1] }, { 2, 2, 240, words = case[1] } },
            1, 240, 0.02).learning = page < case[2]
    end
end
-- True speed is about the mean time. The mean of the logarithm alone would be 6% off at 0.35.
-- Of a very uneven reader some of the slowest pages pass for odd; they come back as lateness.
for noise, near in pairs({ [0.06] = 0.02, [0.2] = 0.02, [0.35] = 0.05 }) do
    local row = speed_row("pages that scatter by " .. noise, { { 1, 60, 200, noise = noise } }, 1, 200, near)
    row.time, row.seeds = { 1, 0.03 }, 100
end
-- Letters are read far faster than words.
for _, case in ipairs({ { "th", 1000, 1000 }, { "th", 1000, 400 }, { "th", 600, 1000 }, { "zh", 650, 500 },
    { false, 1000, 1000 } }) do
    local row = speed_row(("letters, %s: %d a minute, %d a page"):format(case[1] or "no language", case[2], case[3]),
        { { 1, 30, case[2], words = case[3], lang = case[1], letters = true, noise = 0.15, kind = "read" } }, 1, case[2], 0.03)
    row.time, row.seeds, row.learning, row.each = { 1, 0.03 }, 20, false, 0.2
end
for _, words in ipairs({ 150, 250, 500 }) do
    for _, wpm in ipairs({ 50, 60, 80, 100 }) do
        local what = "slowly, " .. wpm .. " a minute on pages of " .. words
        speed_row(what .. ": 12 pages", { { 1, 12, wpm, words = words } }, 1, wpm, 0.15).learning = false
        speed_row(what, { { 1, 30, wpm, words = words } }, 1, wpm, 0.05).time = { 1, 0.05 }
    end
end
-- A new book starts from the usual speed and moves to its own.
for _, wpm in ipairs({ 140, 170, 260, 290 }) do
    speed_row("2,000 words at " .. wpm, { { 1, 80, 200 }, { 2, 8, wpm } }, 2, wpm, 0.15)
    speed_row("10,000 words at " .. wpm, { { 1, 80, 200 }, { 2, 40, wpm } }, 2, wpm, 0.05)
    speed_row("the first book, after one at " .. wpm, { { 1, 80, 200 }, { 2, 40, wpm } }, 1, 200, 0.06)
end
-- A lasting change of speed is followed, and never enters the lateness. The filter does it alone.
for _, noise in ipairs({ 0.1, 0.2 }) do
    for _, factor in ipairs({ 1.4, 0.7 }) do
        for pages, near in pairs({ [20] = 0.07, [40] = 0.03, [60] = 0.03 }) do
            local row = speed_row(("%d pages after a change x%g, scatter %g"):format(pages, factor, noise),
                { { 1, 60, 200, noise = noise }, { 1, pages, 200 / factor, noise = noise } }, 1, 200 / factor,
                pages == 60 and 0.02 or 0.1)
            row.time, row.seeds = { 1, near }, 100
        end
    end
end
-- A much slower book is learned, though its pages look like pauses. Usual speed, units a page, times slower.
for _, case in ipairs({ { 250, 260, 6, 1.1, 0.2 }, { 150, 300, 3.5, 1.1, 0.2 }, { 120, 400, 2.6, 1.1, 0.2 },
    { 120, 300, 4, 1, 0.3 }, { 240, 200, 2, 1.1, 0.2 } }) do
    for pages, time in pairs({ [20] = { case[4], case[5] }, [40] = { 1.08, 0.15 } }) do
        local row = speed_row(("%d pages, %g times slower than %d"):format(pages, case[3], case[1]),
            { { 1, 60, case[1], words = case[2], noise = 0.2 }, { 2, pages, case[1] / case[3], words = case[2], noise = 0.2 } },
            2, case[1] / case[3])
        row.time, row.seeds = time, 20
    end
end

-- Rows of the second table -----------------------------------------------------
-- { what, known, then, speed, time }: what the second reading does to the book's speed and time, as the least
-- and the most of what they were. Any of
--   book, way   another book than 1, another way than { 3000, 12 }: units and pages
--   empty       a part of the state that has nothing in it afterwards
--   same        these books' answers don't change at all
--   seeds       the average over so many readers

local SAME = { 1 - 1e-9, 1 + 1e-9 }
local EVEN = { { 1, 40, 200 } }
local THREE = { { 1, 40, 210, noise = 0.3 }, { 2, 20, 150, noise = 0.3, lang = "en" }, { 1, 1, s = 900 },
    { 3, 12, 110, noise = 0.3, lang = "hi" } }
local ALL = { 1, 2, 3, 99 }
local rate = D.LATENESS_RATE

local moves = {
    -- Pauses belong to the time to come: one is worth 3 times too long, times the rate.
    { "a 20-minute coffee pause", EVEN, { { 1, 1, s = 1276, kind = "pause" } }, SAME, { 0.99 + 3 * rate, 1.01 + 3 * rate } },
    { "and 40 pages later", EVEN, { { 1, 1, s = 1276 }, { 1, 40, 200 } }, { 0.99, 1.01 }, { 0.97, 1.03 } },
    { "two pauses, a page read, and so on", { { 1, 30, 240 } }, { { again = 20, { 1, 2, s = 600 }, { 1, 1, 240 } } },
        { 0.995, 1.005 } },
    { "pauses in turn in two books, and pages left open", { { 1, 40, 240 }, { 2, 40, 240 } },
        { { again = 2, { 1, 1, s = 600 }, { 2, 1, s = 600 } }, { 1, 5, s = 600, kind = "uncertain",
            row = { idle_before_sleep_s = 500, awake_before_sleep_s = 510 } } }, { 0.995, 1.005 } },
    { "flicked through", THREE, { { 1, 30, s = 2 } }, same = ALL },
    { "turned by itself", THREE, { { 1, 30, s = 40, row = { touched = 0 } } }, same = ALL },
    { "50 slow Hindi pages, for English", { { 1, 40, 300, lang = "en", noise = 0.1, every = 10, extra = 400 } },
        { { 2, 50, 110, lang = "hi", noise = 0.2, every = 10, extra = 700 } }, same = { 1 } },
    { "also when English isn't learned yet", { { 1, 3, 300, lang = "en", noise = 0.1 } },
        { { 2, 50, 110, lang = "hi", noise = 0.2, every = 10, extra = 700 } }, same = { 1 } },
    -- Nobody knows yet whether these are pauses or the way this reader reads Hindi.
    { "long pages while Hindi is learned, no lateness", { { 1, 40, 240, lang = "en" }, { 2, lang = "hi" } },
        { { 2, 2, 50 }, { obs = { book_id = 2, kind = "pause", weight = 0, words = 250, session_s = 400,
            session_weight = 1 } } }, { 0.3, 0.99 }, book = 2, late = SAME },
    { "a page without a book moves the usual speed", {}, { { obs = { kind = "read", weight = 1, words = 250,
        clean_s = 121, session_s = 121, session_weight = 1 } } }, { 0.4, 0.83 }, book = 99, empty = "books" },
    { "a language for a book not read", {}, { { 7, lang = "hi" } }, SAME, SAME, empty = "books" },
    { "a language for no book", {}, { { nil, lang = "hi" } }, SAME, SAME, empty = "languages" },
    { "a language that is none", { { 7, lang = "hi" } }, { { 7, lang = "123" } }, { 1.91, 1.93 }, book = 7, empty = "languages" },
    { "a page 1.5 times as long, after 100,000 words elsewhere", { { 1, 80, 200 }, { 2, 420, 200 } },
        { { 1, 1, 200 / 1.5 } }, { 0.93, 0.97 } },

    -- Odd pages leave the pace alone. What is odd goes by this reader's own scatter.
    { "1.7 times as long, for an even reader", { { 1, 60, 214, noise = 0.05 } }, { { 1, 1, times = 1.7 } }, { 0.999, 1.001 } },
    { "1.7 times, for an uneven one: not odd", { { 1, 60, 214, noise = 0.3 } }, { { 1, 1, times = 1.7 } }, { 0.9, 0.999 } },
    { "1.3 times: not odd", { { 1, 60, 214, noise = 0.18 } }, { { 1, 1, times = 1.3 } }, { 0.9, 0.999 } },
    { "3 times", { { 1, 60, 214, noise = 0.18 } }, { { 1, 1, times = 3 } }, { 0.999, 1.001 } },
    { "in 0.4 of the time", { { 1, 60, 214, noise = 0.18 } }, { { 1, 1, times = 0.4 } }, { 0.999, 1.001 } },
    { "in 0.4, for a slow reader", { { 1, 60, 90, noise = 0.05 } }, { { 1, 1, times = 0.4 } }, { 0.999, 1.001 } },
    -- Known from a few pages only, and wrongly: the pace of a typical reader isn't odd.
    { "in 0.4, for one hardly known: not odd", { { 1, 8, 90, noise = 0.05 } }, { { 1, 1, times = 0.4 } }, { 1.001, 1.5 } },
    { "three odd pages of 1,000 are three, not twelve", { { 1, 40, 200, words = 1000 } },
        { { 1, 3, words = 1000, s = 903 } }, { 0.99, 1.01 } },
}
local function move_row(...) moves[#moves + 1] = { ... } return moves[#moves] end
-- One pause moves the time by the same, however long the page.
for _, words in ipairs({ 250, 1000, 2000, 8000 }) do
    move_row("a pause on a page of " .. words, { { 1, 40, 240, words = words } },
        { { 1, 1, words = words, s = 1e5, kind = "pause" } }, nil, { 1.03, 1.16 }).way = { 5000, 0 }
end
-- An interrupted parent: pages at the usual speed, each with a long pause.
for count, least in pairs({ [2] = 0.999, [3] = 0.96, [4] = 0.93, [6] = 0.88 }) do
    local known, pauses = { { 1, 60, 240, noise = 0.2 } }, { 1, count, s = 550, kind = "pause" }
    move_row(count .. " pauses in a row", known, { pauses }, { least, 1.001 }).seeds = 20
    move_row(count .. " pauses, 20 pages later", known, { pauses, { 1, 20, 240, noise = 0.2 } }, { 0.95, 1.05 }).seeds = 20
end
-- Not 0: a book leans a little on the usual pace, which did move.
for _, factor in ipairs({ 1.4, 0.7 }) do
    for _, pages in ipairs({ 8, 20, 40 }) do
        move_row(pages .. " pages in another book, x" .. factor, { { 1, 60, 200 } }, { { 2, pages, 200 / factor } }, nil,
            { 0.965, 1.035 })
    end
end
-- A new book, 199 units a page, of a reader who takes 57 s for one.
for _, known in ipairs({ 12, 300 }) do
    for _, case in ipairs({
        { "flicked, then left open", { { 41, 10 }, { 5, 150 } }, 1, 1.1 },
        { "one left open", { { 1, 280 } }, 1, 1.12 },
        { "skimmed", { { 20, 20 } }, 0.95, 1 },
        { "skimmed for long", { { 41, 15 } }, 0.95, 1 },
        { "left open and read in turn", { { 2, 150 }, { 1, 57 }, { 2, 150 }, { 1, 57 }, { 2, 150 }, { 1, 57 } }, 1, 1.25 },
        { "left open, then read", { { 5, 150 }, { 5, 57 } }, 0.95, 1.12 },
        { "a slow book after all", { { 20, 150 } }, 2.3, 2.9 },
        { "that slow book, then as usual", { { 20, 150 }, { 25, 57 } }, 0.9, 1.35 },
        { "twice as slow", { { 20, 112 } }, 1.8, 2.05 },
    }) do
        local steps = {}
        for i, step in ipairs(case[2]) do steps[i] = { 2, step[1], s = step[2], words = 199 } end
        local row = move_row(case[1] .. ", " .. known .. " pages known", { { 1, known, 214, words = 199, noise = 0.18 } },
            steps, nil, { case[3], case[4] })
        row.book, row.way = 2, { 11000, 56 }
    end
end
for i, bad in ipairs({ {}, { words = 250 }, { words = 0, clean_s = 60, session_s = 60 }, { words = 0 / 0, clean_s = 60 },
    { words = 250, clean_s = 0 / 0, session_s = math.huge }, { words = 250, clean_s = -5, session_s = 0 },
    { words = 250, clean_s = 60, session_s = 60, weight = false, session_weight = false }, "x" }) do
    if type(bad) == "table" then
        bad.book_id, bad.kind = 1, "read"
        if bad.weight == nil then bad.weight, bad.session_weight = 1, 1 end
    end
    move_row("unusable observation " .. i, THREE, { { obs = bad } }).same = ALL
end

-- How much one page moves the pace of a reader who is known, or of a new one.
local function moved(words, C, last)
    local m = speedmodel.new(nil, nil, constants.with(C))
    if words then play(m, nil, { { 1, 40, 200, words = words } }) end
    local before = m:clean_wpm(1)
    play(m, nil, { last })
    return math.log(before / m:clean_wpm(1))
end
local function seen(kind, weight, words, clean_s)
    return { obs = { book_id = 1, kind = kind, weight = weight, words = words, clean_s = clean_s, session_s = clean_s,
        session_weight = weight } }
end
-- No page is odd here.
local function limit(sd) return { SPEED_OUTLIER_SD = sd, LATENESS_RATE = 1e-6, ODD_PAGE_SD = 100 } end
local function turn(seconds) return { TURN_COST_S = seconds } end

-- What a state may not hold: { what, change, params of the state, params of the model }
local newer = params()
newer.weights_version = 4
local refused_states = {
    { "weights came", nil, nil, params() }, { "weights went", nil, params() }, { "newer weights", nil, params(), newer },
    { "a number", function() return 5 end }, { "a text", function() return "x" end },
    { "nothing in it", function() return {} end }, { "a version only", function() return { model_version = "speed-2" } end },
    { "from before there were languages", function(s) s.model_version = "speed-1" end },
    { "a book that is no table", function(s) s.books["3"] = 5 end },
    { "read after the last page read", function(s) s.books["1"].seen_at = s.groups.none.words + 1 end },
}
local PLACES = {
    top = function(s) return s end, hi = function(s) return s.groups.hi end, none = function(s) return s.groups.none end,
    book = function(s) return s.books["1"] end, languages = function(s) return s.languages end,
}
local function refuse(place, field, value)
    refused_states[#refused_states + 1] = { place .. " " .. field .. " = " .. tostring(value), function(s)
        if value == "missing" then value = nil end
        PLACES[place](s)[field] = value
    end }
end
for _, lang in ipairs({ "none", "EN", "english", "nb", "en-US", 5 }) do refuse("languages", "2", lang) end
for field, value in pairs({ usual_var = 0, usual = -30, noise = 1000 }) do refuse("none", field, value) end
for _, late in ipairs({ -1, 5 }) do refuse("none", "late", late) end

-- Model files: { what, change, accepted }
local files = {
    { "as it should be", function() end, true },
    { "without tensors", function(p) p.tensors = nil end, true },
    { "every page counts in full", function(p) p.params.lateness_rate = 1 end, true },
    { "speeds of languages", function(p) p.params.first_speed_wpm_hi, p.params.first_speed_wpm_mai = 130, 90 end, true },
    { "an unknown name", function(p) p.params.extra = 1 end },
    { "a rate above 1", function(p) p.params.lateness_rate = 1.01 end },
    { "tensors", function(p) p.tensors = { w = { shape = { 1 }, data = { [0] = 1 } } } end },
    { "no params", function(p) p.params = nil end },
    { "another model", function(p) p.model = "other" end },
}
for _, version in ipairs({ 0, 1.5, -1, "3" }) do
    files[#files + 1] = { "version " .. tostring(version), function(p) p.weights_version = version end }
end
for name in pairs(params().params) do
    for _, bad in ipairs({ "missing", 0, -1, 0 / 0, math.huge, 1e300, 1e-300, "1" }) do
        files[#files + 1] = { name .. " = " .. tostring(bad), function(p)
            p.params[name] = bad ~= "missing" and bad or nil
        end }
    end
end
for name, value in pairs({ hi = 0, ta = 0 / 0, [""] = 100, EN = 100, nb = 100, hindi = 100 }) do
    files[#files + 1] = { "speed of '" .. name .. "'", function(p) p.params["first_speed_wpm_" .. name] = value end }
end

return {
    ["the speed and the time to come, for readers and books of every kind"] = function()
        each_case(speeds, function(row)
            local speed, time, count = 0, 0, 0
            for seed = 1, row.seeds or 1 do
                local m, r = speedmodel.new(nil, row.params), random(seed)
                local function look()
                    speed = speed + m:clean_wpm(row[3]) / row[4]
                    time = time + m:predict(row[3], 3000, 0).mid_s * row[4] / 180000
                    count = count + 1
                end
                if row.last then
                    play(m, r, row[2], function(page) if page > row[2][1][2] - row.last then look() end end)
                else
                    play(m, r, row[2])
                    look()
                end
                if row.each then assert_near(m:clean_wpm(row[3]) / row[4], 1, row.each, "seed " .. seed) end
                if row.learning ~= nil then assert_eq(m:learning(row[3]), row.learning, "learning") end
                local kept, discarded = speedmodel.new(jsonl.decode(jsonl.encode(m:state())), row.params)
                assert_eq({ discarded, answers(kept) }, { false, answers(m) }, "saved and read back")
            end
            if row[5] then assert_near(speed / count, 1, row[5], "speed") end
            if row.time then assert_near(time / count, row.time[1], row.time[2], "time") end
        end)
    end,

    ["what some pages change in what was known"] = function()
        each_case(moves, function(row)
            local id, way, seeds = row.book or 1, row.way or { 3000, 12 }, row.seeds or 1
            local speed, time = 0, 0
            for seed = 1, seeds do
                local m, r = speedmodel.new(), random(seed + 2)
                play(m, r, row[2])
                local wpm, mid, before = m:clean_wpm(id), m:predict(id, way[1], way[2]).mid_s, answers(m, row.same or {})
                play(m, r, row[3])
                speed = speed + m:clean_wpm(id) / wpm / seeds
                time = time + m:predict(id, way[1], way[2]).mid_s / mid / seeds
                assert_eq(answers(m, row.same or {}), before)
                if row.empty then assert_eq(m:state()[row.empty], {}) end
                if row.late then
                    is_between(m:predict(id, 5000, 0).mid_s * m:clean_wpm(id) / 300000, row.late, "lateness")
                end
            end
            is_between(speed, row[4], "speed")
            is_between(time, row[5], "time")
        end)
    end,

    ["how much one page counts, against another"] = function()
        -- Page variance R is 0.35^2 = 0.1225 on 250 units and a quarter of that on 1,000. The pace, once known,
        -- is as unsure as drift and pages leave it: P = 0.0035 on both. A page off by ln 3 = 1.10 is then 3.1
        -- times normal, one of 1,000 off by ln 1.9 = 0.64 is 3.5 times. Beyond 2.5, R grows by 1.25 and 1.39,
        -- and the page counts (P + R) / (P + 1.25 R) = 0.80 and 0.74 as much.
        local long, longer = { 1, 1, s = 228, kind = "read" }, { 1, 1, words = 1000, s = 571.9, kind = "read" }
        each_case({
            { "far off", { 250, limit(2.5), long }, { 250, limit(100), long }, 0.8, 0.04 },
            { "far off, a long page", { 1000, limit(2.5), longer }, { 1000, limit(100), longer }, 0.74, 0.04 },
            { "uncertain", { 250, {}, seen("uncertain", 0.1, 250, 91) }, { 250, {}, seen("read", 1, 250, 91) }, 0.1, 0.02 },
            -- The turn cost is taken off, but never more than nine tenths.
            { "5 s with the turn", { nil, turn(1), seen("read", 1, 1, 5) }, { nil, turn(0), seen("read", 1, 1, 4) }, 1, 1e-9 },
            { "1.2 s", { nil, turn(1), seen("read", 1, 1, 1.2) }, { nil, turn(0), seen("read", 1, 1, 0.2) }, 1, 1e-9 },
            { "1 s", { nil, turn(1), seen("read", 1, 1, 1) }, { nil, turn(0), seen("read", 1, 1, 0.1) }, 1, 1e-9 },
            { "0.5 s", { nil, turn(1), seen("read", 1, 1, 0.5) }, { nil, turn(0), seen("read", 1, 1, 0.05) }, 1, 1e-9 },
        }, function(row)
            assert_near(moved(unpack(row[2], 1, 3)) / moved(unpack(row[3], 1, 3)), row[4], row[5])
        end)
    end,

    ["the filter gives the textbook answer, for the usual pace and two books"] = function()
        -- x: the usual pace and those of book 1 and 2. p: their covariance. A page of a book corrects all three.
        local prior = NOISE * D.SPEED_NOISE_WORDS / D.NEW_BOOK_PRIOR_WORDS
        local first = math.log(60 / 240) - NOISE / 2
        local two = { { 1, 250, 220 }, { 1, 180, 250 }, { 2, 300, 190 }, { 2, 90, 210 }, { 1, 260, 230 },
            { 2, 250, 170 }, { 1, 40, 260 }, { 2, 310, 200 }, { 1, 250, 215 } }
        local one, r = {}, random(3)
        for i = 1, 200 do one[i] = { 1, 150 + 10 * (i % 20), 230 * math.exp(0.1 * r.normal()) } end
        each_case({ { "two books, no drift", two, 0, 2 }, { "one book, with drift", one, 0.1, 1 } }, function(row)
            -- With this rate the filter notices no change of pace, and is the plain one.
            local m = speedmodel.new(nil, nil, constants.with({ SPEED_DRIFT_SD = row[3], LATENESS_RATE = 1e-6 }))
            local x, p = { first, first, first }, {}
            for i = 1, 3 do
                p[i] = {}
                for j = 1, 3 do p[i][j] = 0.16 + (i == j and i > 1 and prior or 0) end
            end
            for page, given in ipairs(row[2]) do
                local id, words, wpm = given[1] + 1, given[2], given[3]
                assert_eq(read(m, given[1], words, page_s(words, wpm)), "read")
                for i = 1, 3 do for j = 1, 3 do p[i][j] = p[i][j] + row[3] ^ 2 * words / 1000 end end
                local s, off, gain = p[id][id] + NOISE * D.SPEED_NOISE_WORDS / words, math.log(60 / wpm) - x[id], {}
                for i = 1, 3 do gain[i] = p[i][id] / s end
                local seen_by = { p[id][1], p[id][2], p[id][3] }
                for i = 1, 3 do
                    x[i] = x[i] + gain[i] * off
                    for j = 1, 3 do p[i][j] = p[i][j] - gain[i] * seen_by[j] end
                end
                for i = 1, row[4] + 1 do -- the usual pace is what a new book starts from
                    local where = "page " .. page .. ", pace " .. i
                    local speed, low, high = m:clean_wpm(i > 1 and i - 1 or nil)
                    local sd = math.sqrt(p[i][i] + (i == 1 and prior or 0))
                    assert_near(math.log(60 / speed) - m:state().groups.none.noise / 2, x[i], 1e-6, where)
                    assert_near((high / speed - 1) / D.RANGE_SD, sd, 1e-6, where .. ", spread")
                    assert_near((speed / low - 1) / D.RANGE_SD, sd, 1e-6, where .. ", spread below")
                end
            end
        end)
    end,

    ["the range holds the truth about 80 times in 100"] = function()
        -- A chapter of 12 pages, from readers who scatter as the constants say.
        local inside, below, count = 0, 0, 600
        -- They are even in all else, so the half-width of a normal distribution fits them. RANGE_SD itself
        -- is wider: real pages come in slow and fast stretches, and pauses in runs.
        local C = constants.with({ RANGE_SD = 1.28 })
        for seed = 1, count do
            local m, r = speedmodel.new(nil, nil, C), random(seed)
            local wpm = 130 + 250 * r.unit()
            for _ = 1, 60 do read(m, 1, 250, r.page_s(250, wpm, 0.35)) end
            local truth = 0
            for _ = 1, 12 do truth = truth + r.page_s(250, wpm, 0.35) end
            local p = m:predict(1, 3000, 12)
            if truth < p.low_s then below = below + 1 elseif truth <= p.high_s then inside = inside + 1 end
        end
        assert_near(inside / count, 0.8, 0.06)
        assert_near(below / count, 0.1, 0.05)
    end,

    ["the range adds up what is unsure: pace, drift, pages to come, lateness, odd pages"] = function()
        local some = { { 1, 60, 210, noise = 0.3 }, { 1, 1, s = 900 }, { 1, 20, 210, noise = 0.1 } }
        each_case({
            { "a page or two", some, 500, 0 }, { "a chapter", some, 4000, 0 }, { "a long novel", some, 90000, 0 },
            { "slow pages wait", { { 2, 60, 214, words = 199 }, { 1, 5, words = 199, s = 150 } }, 11000, 1 },
            { "fast ones", { { 2, 60, 214, words = 199 }, { 1, 5, words = 199, s = 20 } }, 11000, -1 },
        }, function(row)
            local m, words = speedmodel.new(), row[3]
            play(m, random(5), row[2])
            local group, book = m:state().groups.none, m:state().books["1"]
            assert_eq(book.odd_words == 0 and 0 or book.odd_words / math.abs(book.odd_words), row[4])
            local wpm, _, high = m:clean_wpm(1)
            local kept = D.LATENESS_RATE / (2 - D.LATENESS_RATE)
            -- A walk of variance q per 1,000 words is off by q/3 per 1,000 words on average over the way.
            local var = ((high / wpm - 1) / D.RANGE_SD) ^ 2 + D.SPEED_DRIFT_SD ^ 2 * words / 1000 / 3
                + group.spread * (250 / words + kept) / (1 + group.late) ^ 2
            -- Up to an even chance that it goes on like the odd pages, on their side only.
            local chance = math.min(0.5, math.abs(book.odd_words) / (row[4] < 0 and D.ODD_FAST_WORDS or D.ODD_SLOW_WORDS) / 2)
            local odd = var + chance * (1 - chance) * book.odd_off ^ 2
            local p = m:predict(1, words, 0)
            assert_near(p.high_s / p.mid_s, 1 + D.RANGE_SD * math.sqrt(row[4] > 0 and odd or var), 1e-9, "slow side")
            assert_near(p.mid_s / p.low_s, 1 + D.RANGE_SD * math.sqrt(row[4] < 0 and odd or var), 1e-9, "fast side")
            assert_eq(row[4] == 0 or odd > 1.1 * var, true, "they show")
        end)
    end,

    ["how sure a book's pace is"] = function()
        local far = { { 1, 80, 200 }, { 2, 400, 200 } }
        local changed = { { 1, 80, 200 }, { 2, 400, 200 }, { 1, 8, 80 } }
        -- { what, reading, book, reading, book, constants }: how much less sure the second is, as a variance
        each_case({
            { "a book known, against a new one", { { 1, 80, 200 } }, 1, {}, 99, 1.5, 100 },
            -- 5,000 words elsewhere add the drift. The usual pace gets a little surer meanwhile.
            { "5,000 words in another", { { 1, 80, 200 } }, 1, { { 2, 20, 200 } }, 1, 1, 10, adds = D.SPEED_DRIFT_SD ^ 2 * 5 },
            { "never less than a new one, after 100,000", far, 99, {}, 1, 0, 1 + 1e-9 },
            { "nor after a million", { { 1, 80, 200 }, { 2, 4000, 200 } }, 99, {}, 1, 0, 1 + 1e-9 },
            -- A high rate makes the change stand out.
            { "but in the middle of a change", changed, 99, {}, 1, 1.2, 10, { LATENESS_RATE = 0.05 } },
            { "and it stays so while another is read", changed, 1, { { 2, 1, 200 } }, 1, 0.9, 1.1, { LATENESS_RATE = 0.05 } },
        }, function(row)
            local m = speedmodel.new(nil, nil, constants.with(row[8] or {}))
            local function var(id)
                local wpm, _, high = m:clean_wpm(id)
                return ((high / wpm - 1) / D.RANGE_SD) ^ 2
            end
            play(m, nil, row[2])
            local before = var(row[3])
            play(m, nil, row[4])
            local after = var(row[5])
            is_between(after / before, { row[6], row[7] }, "variance")
            if row.adds then assert_near(after - before, row.adds, 0.0005) end
        end)
    end,

    ["few readers are far off: chance isn't taken for a change of pace"] = function()
        local rows = { { "long pages, chance only", 240, 1000, 0.15, 20, 80, 0.09, 60 } }
        -- Found in 3,000 words; further from the 240 of the start it takes twice as long.
        for wpm, pages in pairs({ [160] = 12, [205] = 12, [240] = 12, [300] = 12, [110] = 24, [400] = 24 }) do
            rows[#rows + 1] = { "steady, " .. wpm, wpm, 250, 0.06, pages, pages, 0.05, 200 }
        end
        -- { what, units a minute, units a page, scatter, from page, to page, how near 19 in 20 are, readers }
        each_case(rows, function(row)
            local errors = {}
            for seed = 1, row[8] do
                local m = speedmodel.new()
                play(m, random(seed), { { 1, row[6], row[2], words = row[3], noise = row[4] } }, function(page)
                    if page >= row[5] then errors[#errors + 1] = math.abs(m:clean_wpm(1) / row[2] - 1) end
                end)
            end
            table.sort(errors)
            is_between(errors[math.floor(#errors * 0.95)], { 0, row[7] }, "off by")
        end)
    end,
    ["books that differ: better than plain averages"] = function()
        -- Time of the next 12 pages in the book, against three estimates: the model; the average of
        -- everything read so far; the average of the book, leaning on that one for 2,000 words.
        local errors, starts = { {}, {}, {} }, { {}, {}, {} }
        for seed = 1, 12 do
            local m, r = speedmodel.new(), random(seed)
            local all = { s = 60, words = 240 }
            for id = 1, 10 do
                local wpm = 220 * math.exp(0.25 * r.normal())
                local book, times, guesses = { s = 0, words = 0 }, {}, {}
                for page = 1, 50 do
                    local pace = all.s / all.words
                    guesses[page] = { m:predict(id, 3000, 12).mid_s, 3000 * pace,
                        3000 * (book.s + 2000 * pace) / (book.words + 2000) }
                    times[page] = r.page_s(250, wpm, 0.2) + (r.unit() < 0.03 and 60 + 400 * r.unit() or 0)
                    local row = { book_id = id, entered_by = "forward", left_by = "forward", touched = 1,
                        layout_changed = 0, counted = 1, words = 250, awake_s = times[page] }
                    local obs = classify.observation(row, m:expected_page_s(id, 250), nil, m:learning(id))
                    m:update(obs)
                    for _, sum in ipairs({ all, book }) do
                        sum.s, sum.words = sum.s + obs.session_s, sum.words + 250
                    end
                end
                for page = 1, id > 1 and 38 or 0 do
                    local took = 0
                    for i = page, page + 11 do took = took + times[i] end
                    for i, guess in ipairs(guesses[page]) do
                        local off = math.abs(guess / took - 1)
                        table.insert(errors[i], off)
                        if page > 2 and page <= 8 then table.insert(starts[i], off) end
                    end
                end
            end
        end
        local function median(list)
            table.sort(list)
            return list[math.floor(#list / 2) + 1]
        end
        local model, everything, by_book = median(errors[1]), median(errors[2]), median(errors[3])
        local text = ("model %.3f, all %.3f, book %.3f"):format(model, everything, by_book)
        assert_eq(model < 0.7 * everything and model < by_book, true, text)
        model, everything, by_book = median(starts[1]), median(starts[2]), median(starts[3])
        text = ("start of a book: model %.3f, all %.3f, book %.3f"):format(model, everything, by_book)
        assert_eq(model < 0.8 * everything and model < 0.9 * by_book, true, text)
    end,

    ["a new language starts partway to how this reader compares"] = function()
        -- The logarithm of the ratio to typical: half of one language, 2/3 of the average of two.
        local m = speedmodel.new()
        for id, lang in ipairs({ "en", "es", "hi", "de", "en", "es" }) do m:set_language(id, lang) end
        read_evenly(m, 1, 4, 360)
        assert_near(m:clean_wpm(3), 125, 1e-9, "not before English is learned")
        read_evenly(m, 1, 300, 360) -- 1.5 x typical
        -- Books 5 and 6 are new: they show the usual speeds.
        local english = m:clean_wpm(5) / 240
        assert_near(english, 1.5, 0.08)
        assert_near(m:clean_wpm(3), 125 * english ^ 0.5, 1e-6)
        read_evenly(m, 2, 300, 225 * 1.2)
        assert_near(m:clean_wpm(3), 125 * (english * m:clean_wpm(6) / 225) ^ (1 / 3), 1e-6)
        -- Once read, a language stands on its own.
        read_evenly(m, 4, 40, 190)
        local before = m:clean_wpm(4)
        read_evenly(m, 1, 50, 200)
        assert_eq(m:clean_wpm(4), before)
        -- Books without a language start partway as well, but say nothing about others.
        assert_eq(m:clean_wpm(77) > 260, true)
        m = speedmodel.new()
        read_evenly(m, 1, 50, 360)
        m:set_language(2, "hi")
        assert_near(m:clean_wpm(2), 125, 1e-9)
        -- Pauses are expected there too, by half.
        m = speedmodel.new()
        play(m, random(3), { { 2, lang = "hi" }, { 1, 60, 250, lang = "en", noise = 0.1, every = 10, extra = 440 } })
        local function late(id) return m:predict(id, 5000, 0).mid_s * m:clean_wpm(id) / 300000 - 1 end
        assert_eq(late(1) > 0.1, true)
        assert_near(late(2), late(1) / 2, 1e-9)
    end,

    ["a book changes its language: its own speed goes with it"] = function()
        local m = speedmodel.new()
        m:set_language(1, "en")
        read_evenly(m, 1, 40, 240)
        read_evenly(m, 2, 40, 110) -- Hindi, but nobody said so
        local wpm, english = m:clean_wpm(2), { m:clean_wpm(1) }
        m:set_language(2, "hi")
        assert_near(m:clean_wpm(2) / wpm, 1, 0.03)
        assert_eq({ m:clean_wpm(1) }, english)
        assert_eq(m:learning(2), true)
        -- The new language knows about it: another Hindi book starts close.
        m:set_language(3, "hi")
        assert_near(m:clean_wpm(3) / 110, 1, 0.06)
        read_evenly(m, 2, 5, 110)
        assert_eq(m:learning(2), false)
        -- Said again, nothing happens; taken back, the speed stays with the book.
        local before = m:state()
        m:set_language(2, "hi")
        m:set_language(2, "hi-IN")
        assert_eq(m:state(), before)
        wpm = m:clean_wpm(2)
        m:set_language(2, nil)
        assert_near(m:clean_wpm(2) / wpm, 1, 0.03)
        local _, discarded = speedmodel.new(m:state())
        assert_eq(discarded, false)
        -- Moved back and forth it counts once.
        local r
        m, r = speedmodel.new(), random(9)
        play(m, r, { { 1, 40, 240, lang = "en", noise = 0.2 }, { 2, 20, 300, noise = 0.2 }, { 2, lang = "en" } })
        wpm = m:clean_wpm(2)
        local groups = m:state().groups
        play(m, r, { { again = 25, { 2, lang = "hi" }, { 2, lang = "en" } } })
        assert_near(m:clean_wpm(2), wpm, 1e-6)
        assert_eq(m:state().groups.en, groups.en)
        -- It is still a book like others: it follows what is read next.
        read_evenly(m, 2, 60, 200)
        assert_near(m:clean_wpm(2), 200, 10)
    end,

    ["a state goes on where it was saved, and shares nothing"] = function()
        each_case({ { "built-in" }, { "with a model file", params() } }, function(row)
            local m = used_model(row[2])
            local before, state = answers(m), m:state()
            assert_eq({ state.model_version, state.weights_version }, { speedmodel.VERSION, row[2] and 3 })
            local copy = speedmodel.new(jsonl.decode(assert(jsonl.encode(state))), row[2])
            read_evenly(copy, 2, 7, 170)
            local other = speedmodel.new(state, row[2])
            read_evenly(other, 2, 7, 170)
            assert_eq(state, m:state())
            state.groups.none.usual, state.books["1"].own, state.languages["2"] = 3, 3, "xx"
            assert_eq(answers(m), before)
            read_evenly(m, 2, 7, 170)
            assert_eq({ answers(copy), answers(other) }, { answers(m), answers(m) })
            -- With the learning over, more words to learn don't bring it back.
            local C = constants.with({ LEARNING_WORDS = 50000 })
            assert_eq(speedmodel.new(m:state(), row[2], C):learning(), false)
        end)
    end,
    ["a state that is damaged or not ours is thrown away"] = function()
        -- Every field, missing or nonsense, at every level.
        for _, place in ipairs({ "top", "hi", "book" }) do
            for field in pairs(PLACES[place](used_model():state())) do
                for _, value in ipairs({ "missing", "x", 0 / 0, math.huge, -1e9, { 5 } }) do refuse(place, field, value) end
            end
        end
        each_case(refused_states, function(row)
            local state = used_model(row[3]):state()
            state = row[2] and row[2](state) or state
            local m, discarded = speedmodel.new(state, row[4])
            assert_eq(discarded, true)
            assert_eq(answers(m), answers(speedmodel.new(nil, row[4])))
        end)
    end,
    ["a finite but impossible number does no harm, and what is accepted is soon put right"] = function()
        local rows = {}
        for _, place in ipairs({ "top", "none", "book" }) do
            for field, old in pairs(PLACES[place](used_model():state())) do
                for _, value in ipairs(type(old) == "number" and { -1e6, -60, -30, -1, -0.9, 0, 1e-300, 1e-30, 1e-12, 1,
                    30, 60, 1000, 1e6, 1e9, 2 ^ 53 } or {}) do
                    rows[#rows + 1] = { place .. " " .. field .. " = " .. value, place, field, value }
                end
            end
        end
        for field, values in pairs({ usual = { -6, 6 }, noise = { 0, 1 }, late = { -0.9, 4 }, spread = { 0, 1e6 },
            usual_var = { 1e-30, 1e6 } }) do
            for _, value in ipairs(values) do
                rows[#rows + 1] = { field .. " = " .. value .. ", then read", "none", field, value, true }
            end
        end
        each_case(rows, function(row)
            local state = used_model():state()
            PLACES[row[2]](state)[row[3]] = row[4]
            local m, discarded = speedmodel.new(state)
            assert_sound(m, 12)
            read(m, 1, 250, 60)
            assert_sound(m, 12)
            if row[5] then
                assert_eq(discarded, false)
                read_evenly(m, 50, 150, 200)
                assert_near(m:predict(50, 3000, 0).mid_s / 900, 1, 0.1)
            end
        end)
    end,
    ["a state never holds weights"] = function()
        -- The same reading with other weights: only numbers that reading changed may differ,
        -- and no weight appears by name or by value.
        local p = params({ first_speed_wpm = 201.125, first_speed_sd = 0.4375, new_book_prior_words = 1501.5,
            speed_noise_words = 251.25, speed_drift_sd = 0.03125, speed_outlier_sd = 2.0625, range_sd = 1.28125,
            speed_noise_sd = 0.3125, lateness_rate = 0.046875 })
        local seen = {}
        local function collect(t)
            for k, v in pairs(t) do
                seen[k] = true
                if type(v) == "table" then collect(v) else seen[v] = true end
            end
        end
        collect(used_model(p):state())
        for name, value in pairs(p.params) do
            assert_eq(seen[name], nil, name)
            assert_eq(seen[value], nil, name)
        end
        assert_eq(seen.weights_version, true)
    end,

    ["a model file is used if every number in it fits, or not at all"] = function()
        for _, p in ipairs({ 1, "x", {}, { model = "speed" } }) do assert_eq(speedmodel.check(p), nil) end
        assert_eq(speedmodel.check(nil), nil)
        -- The turn cost isn't a weight, and stays.
        local C = constants.with({ TURN_COST_S = 3, FIRST_SPEED_WPM = 120 })
        each_case(files, function(row)
            local p = params()
            row[2](p)
            local ok, err = speedmodel.check(p)
            assert_eq({ ok, type(err) }, { row[3], row[3] and "nil" or "string" })
            local m, discarded = speedmodel.new(nil, p, C)
            assert_eq(discarded, false)
            assert_near(m:predict(1, 200, 2).mid_s, (row[3] and 60 or 100) + 6, 1e-9)
            assert_eq(m:state().weights_version, row[3] and 3)
            -- With weights that are refused, a state of the built-in values still fits.
            local _, thrown = speedmodel.new(speedmodel.new():state(), p)
            assert_eq(thrown, row[3] or false)
        end)
    end,
    ["whatever comes in: ordered finite answers, and a state that is accepted"] = function()
        local zeros = { mid_s = 0, low_s = 0, high_s = 0 }
        for _, words in ipairs({ 0, -5, 0 / 0, math.huge, "x", {} }) do
            assert_eq(speedmodel.new():predict(1, words, 7), zeros)
        end
        assert_eq({ speedmodel.new():predict(), speedmodel.new():expected_page_s(1, 0) }, { zeros, 1 })
        local r = random(11)
        local odd = { 0, -1, 1, 1e-7, 1e-6, 5, 60, 300, 1e6, 1e300, 0 / 0, math.huge, "x", {}, true }
        local function any() -- nil at times
            return odd[math.floor(r.unit() * (#odd + 1)) + 1]
        end
        -- Every second round with weights at the edge of what check accepts.
        local names, first = {}, params().params
        for name in pairs(first) do names[#names + 1] = name end
        table.sort(names)
        for round = 1, 200 do
            local p
            if round % 2 == 0 then
                p = params()
                for _, name in ipairs(names) do
                    local value, factor = first[name], r.unit() < 0.5 and 1.5 or 1 / 1.5
                    while r.unit() < 0.97 do
                        value = value * factor
                        if not speedmodel.check(params({ [name] = value })) then break end
                        p.params[name] = value
                    end
                end
                assert_eq(speedmodel.check(p), true)
            end
            local m = speedmodel.new(nil, p)
            for _ = 1, 200 do
                if r.unit() < 0.05 then
                    m:set_language(math.floor(r.unit() * 4), r.unit() < 0.7 and ({ "en", "hi", "xx" })[math.ceil(
                        r.unit() * 3)] or any())
                end
                local obs = { book_id = math.floor(r.unit() * 4), kind = r.unit() < 0.5 and "read" or any(),
                    weight = r.unit() < 0.5 and 1 or any(), words = r.unit() < 0.5 and 250 or any(),
                    clean_s = r.unit() < 0.5 and 60 or any(), session_s = r.unit() < 0.5 and 60 or any(),
                    session_weight = r.unit() < 0.5 and 1 or any() }
                local kind, words = obs.kind, obs.words
                m:update(obs)
                assert_eq({ tostring(obs.kind), tostring(obs.words) }, { tostring(kind), tostring(words) })
            end
            assert_sound(m, any())
            local _, discarded = speedmodel.new(m:state(), p)
            assert_eq(discarded, false, "round " .. round)
        end
    end,
}
