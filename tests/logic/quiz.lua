-- SPDX-License-Identifier: AGPL-3.0-or-later
-- One question a day about the own reading.
local quiz = require("readingprofile_quiz")

local TODAY = 20000

-- Four weeks: a book for each part of the day, by `minutes(ago)` -> { [book] = minutes }.
local function snap_of(minutes, books, days)
    local snap = { today = TODAY, first_day = TODAY - (days or 40), days = {}, books = {}, sittings = {} }
    for id = 1, 4 do snap.books[id] = { title = "Made-up Book " .. id, lang = "en", read_s = 0 } end
    for id, more in pairs(books or {}) do
        for key, value in pairs(more) do snap.books[id][key] = value end
    end
    for ago = days or 40, 0, -1 do
        local entry = { read_s = 0, pages = 0, books = {}, band_s = { m = 0, d = 0, e = 0, n = 0 } }
        for id, one in pairs(minutes(ago)) do
            local read_s = one * 60
            entry.books[id] = { read_s = read_s, units = one * (200 + 30 * id) }
            entry.read_s, entry.pages = entry.read_s + read_s, entry.pages + one
            entry.band_s[({ "m", "e", "n", "d" })[id]] = read_s
            snap.books[id].read_s = snap.books[id].read_s + read_s
            snap.sittings[#snap.sittings + 1] = { day = TODAY - ago, read_s = read_s }
        end
        entry.reading = entry.read_s >= 120
        snap.days[TODAY - ago] = entry
    end
    return snap
end

local function busy(ago) return { [1] = 20 + (ago == 9 and 70 or 0), [2] = ago % 7 == 2 and 60 or nil, [3] = ago % 4 == 0 and 12 or nil } end

local function by_id(snap)
    local found = {}
    for _, one in ipairs(quiz.of(snap)) do found[one.id] = one end
    return found
end

return {
    ["each question has the right answer among those to choose from"] = function()
        local found = by_id(snap_of(busy, { [1] = { lookups = 4 }, [3] = { lookups = 9 } }))
        each_case({
            { "weekday", (TODAY - 2 - 4) % 7 + 4 },
            { "band", "m" },
            { "longest_day", TODAY - 9 },
            { "most_book", 1 },
            { "most_days", 1 },
            { "fastest", 3 },
            { "lookups", 3 },
            { "sitting", 20 * 60 },
            { "longest_sitting", 90 * 60 },
            { "reading_days", 28 },
            { "pages_hour", 60 },
            { "book_time" },
        }, function(row)
            local one = assert(found[row[1]], "asked")
            local right = one.options[one.answer]
            if row[2] then assert_eq(one.exact, row[2]) end
            local seen = {}
            for _, option in ipairs(one.options) do
                assert_eq(seen[option.value], nil, "twice")
                seen[option.value] = true
                if type(one.exact) == "number" and quiz.KINDS[one.id] ~= "time" and quiz.KINDS[one.id] ~= "number" then
                    assert_eq(option.amount <= right.amount, true, "none is above the right one")
                end
            end
            if quiz.KINDS[one.id] == "time" or quiz.KINDS[one.id] == "number" then
                assert_eq(math.abs(right.value / one.exact - 1) < 0.1, true, right.value .. " for " .. one.exact)
            end
            if one.id == "reading_days" then assert_eq(one.options[3].value <= 28, true, "not more days than there are") end
        end)
    end,

    ["it isn't asked without a clear answer"] = function()
        local even = function() return { [1] = 20, [2] = 19 } end
        each_case({
            { "two books almost as long", even, nil, "most_book" },
            { "every weekday alike", even, nil, "weekday" },
            { "one book only", function() return { [1] = 20 } end, nil, "most_book" },
            { "two files of one book", busy, { [2] = { title = "Made-up Book 1" } }, "most_book" },
            { "books in two languages", function() return { [1] = 40, [2] = 20 } end, { [2] = { lang = "de" } }, "fastest" },
            { "books without a title", busy, { [1] = { title = "" }, [2] = { title = "" } }, "most_book" },
            { "the first days", busy, nil, "weekday", days = 6 },
        }, function(row) assert_eq(by_id(snap_of(row[2], row[3], row.days))[row[4]], nil) end)
        assert_eq(#quiz.of({ today = TODAY, days = {}, books = {}, sittings = {} }), 0, "nothing read yet")
        assert_eq(#quiz.of(snap_of(function(ago) return ago == 0 and { [1] = 300 } or {} end)), 0, "read today only")
    end,

    ["the same question all day, whatever is read meanwhile"] = function()
        local before = quiz.of(snap_of(function(ago) return ago > 0 and busy(ago) or {} end))
        local after = quiz.of(snap_of(function(ago) return ago > 0 and busy(ago) or { [2] = 200 } end))
        assert_eq(after, before)
        local one, kept = quiz.pick(before, nil, TODAY)
        kept.guess = one.options[1].value
        local again, same = quiz.pick(after, kept, TODAY)
        assert_eq({ again.id, same.guess }, { one.id, kept.guess })
    end,

    ["another question every day, and none again within two weeks"] = function()
        local questions, kept, last = quiz.of(snap_of(busy, { [1] = { lookups = 4 }, [3] = { lookups = 9 } })), nil, {}
        for day = TODAY, TODAY + 60 do
            local one
            one, kept = quiz.pick(questions, kept, day)
            if one then
                assert_eq(last[one.id] == nil or day - last[one.id] > 14, true, one.id .. " again")
                assert_eq(kept.guess, nil, "a new day, no guess yet")
                last[one.id] = day
            end
        end
        assert_eq({ (quiz.pick(questions, { seen = { most_book = TODAY + 900 } }, TODAY)).id }, { "most_book" },
            "seen on a day to come: the clock was wrong")
    end,
}
