-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Old against new on a saved history.
local speedmodel = require("readingprofile_speedmodel")
local trial = require("readingprofile_trial")

local spec = {}

-- A made-up history. Books differ in language, page size and pace; every page takes
-- up to a third more or less than usual. how.odd(n, row) may spoil a row.
local BOOKS = {
    { id = 1, text_language = "en", total_words = 60000, page = 250, wpm = 210 },
    { id = 2, text_language = "zh", total_words = 90000, page = 420, wpm = 380 },
    { id = 3, text_language = "hi", total_words = 30000, page = 160, wpm = 110 },
    { id = 4, total_words = 45000, page = 330, wpm = 260 },
}

local function history(how)
    local rows, seed, ts, at = {}, 11, 1700000000, {}
    for sitting = 0, (how.sittings or 40) - 1 do
        local book = BOOKS[sitting % #BOOKS + 1]
        for _ = 1, how.pages or 35 do
            local offset = at[book.id] or 0
            if offset + book.page > book.total_words then offset = 0 end
            seed = (seed * 1103515245 + 12345) % 2 ^ 31
            local seconds = book.page * 60 / book.wpm * (1 + (seed / 2 ^ 31 - 0.5) * 0.66) + 1
            local n = #rows + 1
            local row = { id = n, book_id = book.id, start_ts = ts, total_s = seconds, awake_s = seconds, counted = 1,
                words = book.id ~= 2 and book.page or 0, cjk_chars = book.id == 2 and book.page or 0,
                word_offset = offset, entered_by = "forward", left_by = "forward", touched = 1 }
            if how.odd then how.odd(n, row) end
            rows[n] = row
            ts, at[book.id] = ts + row.total_s, offset + book.page
        end
        ts = ts + 7200
    end
    return rows
end

-- Knows every book's pace, times `factor`; its range is as wide as `spread` says.
local function knows(factor, spread)
    return {
        set_language = function() end, learn = function() end, learning = function() return false end,
        predict = function(_, book_id, words, pages)
            local mid = words * 60 / BOOKS[book_id].wpm * factor + pages
            return { mid_s = mid, low_s = mid / (1 + spread), high_s = mid * (1 + spread) }
        end,
    }
end

local function run(old, new, rows, base)
    local t = trial.new(old, new, nil, base)
    for _, book in ipairs(BOOKS) do t:add("book", book) end
    for _, row in ipairs(rows) do t:add("page_view", row) end
    return t:result()
end

function spec.what_is_no_worse_beyond_chance_is_good_enough()
    local rows = history({})
    local nan = knows(1, 0.05)
    nan.predict = function() return { mid_s = 0 / 0, low_s = "x" } end
    local broken = knows(1, 0.05)
    broken.learn = function() error("a bug") end
    for name, case in pairs({
        ["the same"] = { knows(1, 0.05), knows(1, 0.05), "good_enough" },
        ["nearer"] = { knows(1.2, 0.05), knows(1.05, 0.05), "good_enough" },
        ["a range a little too narrow: that is chance"] = { knows(1, 0.05), knows(1, 0.049), "good_enough" },
        ["further off, too low"] = { knows(1, 0.05), knows(0.9, 0.05), "worse" },
        ["further off, too high"] = { knows(1, 0.05), knows(1.1, 0.05), "worse" },
        ["the same middle, a range that is far too wide"] = { knows(1, 0.05), knows(1, 1), "worse" },
        ["the same middle, a range that is too narrow"] = { knows(1.1, 0.12), knows(1.1, 0.001), "worse" },
        ["no numbers"] = { knows(1.5, 0.05), nan, "worse" },
        ["raises"] = { knows(1.5, 0.05), broken, "worse" },
        ["as good as the one in use, not as the shipped one"] = { knows(1.1, 0.05), knows(1.1, 0.05), "worse", knows(1, 0.05) },
        ["as good as the shipped one, not as the one in use"] = { knows(1, 0.05), knows(1.1, 0.05), "worse", knows(1.1, 0.05) },
        ["as good as both"] = { knows(1.1, 0.05), knows(1, 0.05), "good_enough", knows(1, 0.05) },
        ["the shipped one raises: no bar"] = { knows(1, 0.05), knows(1, 0.05), "good_enough", broken },
    }) do
        local result = run(case[1], case[2], rows, case[4])
        assert_eq(result.verdict, case[3], name)
        if name ~= "raises" then assert_eq(result.sittings, 40, name) end
    end
    -- File after file, each a little worse than the one before.
    for _, base in ipairs({ knows(1, 0.05), false }) do
        local used, first, last = knows(1, 0.05), nil, nil
        for i = 1, 25 do
            local file = knows(1 + 0.003 * i, 0.05)
            local result = run(used, file, rows, base or nil)
            first = first or result.old
            if result.verdict == "good_enough" then used, last = file, result.new end
        end
        assert_eq(last <= 1.02 * first, base ~= false, "it adds up only without a base: " .. last / first)
    end
    assert_eq(run(knows(1, 0.05), knows(1, 0.05), history({ sittings = 8 })).verdict, "undecided")
    assert_eq(run(knows(1, 0.05), knows(1, 0.05), {}).questions, 0)
end

-- With the exact pace every loss is small. Something that isn't reading must not add a large one.
function spec.only_what_was_read_without_a_hole_counts()
    local function change(every, fields)
        return function(n, row)
            if n % every == 0 then
                for key, value in pairs(fields) do row[key] = value end
            end
        end
    end
    for name, odd in pairs({
        ["nothing odd"] = function() end,
        ["flipped past"] = change(9, { total_s = 0.5, awake_s = 0.5 }),
        ["a sleep in the page"] = change(9, { total_s = 4000, longest_sleep_s = 3900 }),
        ["a clock on the screen"] = change(9, { total_s = 4000, awake_s = 4000, covered_s = 3900 }),
        ["not counted"] = change(9, { counted = 0 }),
        ["no place"] = change(9, { word_offset = false }),
        ["the clock was set back and forth"] = function(n, row)
            if math.floor(n / 9) % 2 == 1 then row.start_ts = row.start_ts - 5000 end
        end,
        ["back to the start of the book"] = function(n, row)
            if n % 9 == 0 then row.word_offset = 0 end
        end,
        ["no times at all"] = change(9, { start_ts = false }),
    }) do
        local result = run(knows(1, 0.05), knows(1, 0.05), history({ odd = odd }))
        assert_eq(result.questions > 40, true, name .. ": " .. result.questions)
        assert_eq(result.old < 0.12, true, name .. ": " .. result.old)
    end
    -- All broken: nothing raises, nothing counts.
    local broken = {}
    for i, row in ipairs({ {}, { book_id = 9 }, { book_id = 1, start_ts = 0 / 0, words = -1, word_offset = math.huge },
        { book_id = 1, start_ts = "x", counted = 1, words = "y" } }) do
        broken[i] = row
    end
    assert_eq(run(knows(1, 0.05), knows(1, 0.05), broken).questions, 0)
end

-- The winner knows what a model knows that learned the history the ordinary way.
function spec.the_winner_has_learned_the_reader()
    local rows = history({})
    local new = trial.contestant(speedmodel, nil)
    local result = run(trial.contestant(speedmodel, nil), new, rows)
    assert_eq(result.verdict, "good_enough")
    for _, book in ipairs(BOOKS) do assert_near(new.model:clean_wpm(book.id) / book.wpm, 1, 0.12) end
    local _, discarded = speedmodel.new(new.model:state(), nil)
    assert_eq(discarded, false)
end

return spec
