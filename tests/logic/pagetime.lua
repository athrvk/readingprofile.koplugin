-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Pages without text: how long the next ones take, from those before.
local jsonl = require("readingprofile_jsonl")
local pagetime = require("readingprofile_pagetime")

local function view(seconds, changes)
    local row = { book_id = 1, awake_s = seconds, words = 0, counted = 1, entered_by = "forward",
        left_by = "forward", touched = 1 }
    for name, value in pairs(changes or {}) do row[name] = value end
    return row
end

-- { seconds, how often, seconds, how often, ... }
local function read(m, list, changes)
    for i = 1, #list, 2 do
        for _ = 1, list[i + 1] do m:learn(view(list[i], changes)) end
    end
    return m
end

local function seconds_a_page(m, book_id) return m:predict(book_id or 1, 10).mid_s / 10 end

return {
    ["the time of a page, and whether it is known yet"] = function()
        -- { what, pages read, seconds a page or nil, still learning }
        each_case({
            { "nothing read", {}, nil, true },
            { "four pages", { 40, 4 }, 40, true },
            { "five", { 40, 5 }, 40, false },
            { "short and long ones", { 30, 5, 50, 5 }, 40, false },
            { "one left open for long", { 40, 9, 900, 1 }, 46, false },
            { "one skimmed", { 40, 9, 5, 1 }, 37.33, false },
            { "cover and blank leaves turned over", { 1, 6, 40, 4 }, 40, true },
            { "leafed through", { 40, 5, 1, 30 }, 40, false },
            { "only the last twenty count", { 100, 20, 40, 20 }, 40, false },
            { "a dictionary, eight minutes a page", { 480, 5 }, 480, false },
            { "no page takes more than a quarter of an hour", { 3000, 5 }, 900, false },
        }, function(row)
            local m = read(pagetime.new(), row[2])
            local guess, learning = m:predict(1, 10)
            assert_eq(learning, row[4])
            if row[3] then assert_near(guess.mid_s / 10, row[3], 0.01) end
            assert_eq(guess.low_s > 0 and guess.low_s < guess.mid_s and guess.mid_s < guess.high_s, true)
        end)
    end,

    ["which page views it learns from"] = function()
        each_case({
            { "a page read", {}, 90 },
            { "a menu lay over it", { covered_s = 50 }, 40 },
            { "it has text", { words = 200 } },
            { "never counted", { counted = 0 } },
            { "a picture in an e-book", { start_xp = "/body/p[1]" } },
            { "turned back", { left_by = "back" } },
            { "came from the contents", { entered_by = "jump" } },
            { "turned by itself", { touched = 0 } },
            { "fell asleep over it", { idle_before_sleep_s = 80 } },
            { "of another book", { book_id = 2 } },
        }, function(row)
            local m = read(pagetime.new(), { 90, 5 }, row[2])
            local _, learning = m:predict(1, 1)
            assert_eq(learning, row[3] == nil)
            if row[3] then assert_near(seconds_a_page(m), row[3], 0.01) end
        end)
    end,

    ["how sure it says it is"] = function()
        local function width(list, pages)
            local guess = read(pagetime.new(), list):predict(1, pages)
            return guess.high_s / guess.low_s
        end
        each_case({
            { "more pages seen", width({ 30, 10, 50, 10 }, 10), width({ 30, 3, 50, 3 }, 10) },
            { "pages that are alike", width({ 40, 10 }, 10), width({ 20, 5, 60, 5 }, 10) },
            { "many pages ahead even out", width({ 30, 5, 50, 5 }, 50), width({ 30, 5, 50, 5 }, 2) },
        }, function(row) assert_eq(row[2] < row[3], true, row[2] .. " " .. row[3]) end)
    end,

    ["what is saved comes back, and a broken state doesn't"] = function()
        local m = read(read(pagetime.new(), { 33.3, 7, 60, 7 }), { 12, 5 }, { book_id = 2 })
        local saved = assert(jsonl.decode((jsonl.encode(m:state()))))
        local back, discarded = pagetime.new(saved)
        assert_eq({ back:state(), discarded }, { m:state(), nil })
        assert_near(seconds_a_page(back, 2), 12, 0.01)
        each_case({
            { "none", nil, true },
            { "another version", { model_version = "pagetime-0", books = {} }, true },
            { "no books", { model_version = pagetime.VERSION }, true },
            { "rubbish in a book", { model_version = pagetime.VERSION, books = { ["1"] = { "x", -4, 0 / 0, 40 }, ["2"] = 7 } } },
        }, function(row)
            local broken, starts_over = pagetime.new(row[2])
            assert_eq(starts_over, row[3])
            local guess = read(broken, { 40, 5 }):predict(1, 1)
            assert_near(guess.mid_s, 40, 0.01)
        end)
    end,
}
