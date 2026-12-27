-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A book that is new here: whether it is, how long it will take, and what is said about its text.
local C = require("readingprofile_constants").defaults
local fit = require("readingprofile_fit")

local TODAY, HOUR = 20000, 3600

-- An hour each evening for so many days, and books 11, 12 ... read before.
local function snapshot(changes)
    changes = changes or {}
    local snap = { today = TODAY, days = {}, sittings = {}, books = {} }
    for ago = 1, changes.days or 20 do
        snap.days[TODAY - ago] = { reading = true, read_s = HOUR,
            band_s = changes.by_day and { m = 0, d = HOUR, e = 0, n = 0 } or { m = 0, d = 0, e = HOUR / 2, n = HOUR / 2 } }
    end
    -- Words in a sentence, uncommon words in a hundred.
    for i, manner in ipairs(changes.before or {}) do
        snap.books[10 + i] = { lang = manner[3] or "en", first_day = TODAY - 100, last_day = TODAY - i, finished_day = TODAY - i,
            text = { units = 10000, sentences = 10000 / manner[1] + 40, pages = 40, words = 10000, uncommon = 100 * manner[2] } }
    end
    for id = 21, 20 + (changes.others or 0) do
        snap.books[id] = { lang = "en", first_day = TODAY - 5, last_day = TODAY - 2 }
        snap.sittings[#snap.sittings + 1] = { book_id = id, day = TODAY - 2 }
    end
    return snap
end

return {
    ["new is a book never read here before today, and open at its start"] = function()
        each_case({
            { "nothing known of it", nil, 0, true },
            { "nothing known, but far into it: read elsewhere", nil, 0.4, false },
            { "first pages today", { first_day = TODAY, first_seen_progress = 0 }, 0.1, true },
            { "begun yesterday", { first_day = TODAY - 1, first_seen_progress = 0 }, 0, false },
            { "came here half read", { first_day = TODAY, first_seen_progress = 0.5 }, 0.5, false },
            { "read in one day", { first_day = TODAY, first_seen_progress = 0, finished_day = TODAY }, 0, false },
        }, function(row)
            assert_eq(fit.is_new({ today = TODAY, books = { row[2] } }, 1, row[3]), row[4])
        end)
    end,

    ["the story begins with the first part of some length, near the front"] = function()
        local function starts(...)
            local items = {}
            for i, page in ipairs({ ... }) do items[i] = { page = page } end
            return fit.start(items, 400)
        end
        each_case({
            { "a title and a list of contents before it", 6, 1, 2, 4, 6, 40 },
            { "a first chapter at once", 1, 1, 30 },
            { "no list of chapters", 1 },
            { "its first entry is far in", 1, 90, 200 },
        }, function(row) assert_eq(starts(unpack(row, 3)), row[2]) end)
    end,

    ["the time of a book is counted in this reader's own days"] = function()
        each_case({
            { "evenings", {}, 9 * HOUR, 9, true },
            { "by day", { by_day = true }, 9 * HOUR, 9, false },
            { "two other books under way: evenings with this one", { others = 2 }, 9 * HOUR, 9, true },
            { "a short one", {}, 600, 1, true },
            { "far ahead, not to the day", {}, 43.4 * HOUR, 45, true },
            { "too few reading days", { days = C.FIT_READING_DAYS - 1 }, 9 * HOUR },
            { "more than anybody plans", {}, 101 * HOUR },
        }, function(row)
            local time = fit.time(snapshot(row[2]), row[3], C)
            assert_eq({ time and time.days, time and time.is_evening }, { row[4], row[5] })
        end)
    end,

    ["the text is compared only with enough own books in its language, and only if clearly more"] = function()
        local usual = { { 15, 3 }, { 16, 3 }, { 17, 4 } }
        local function text(length, uncommon, pages)
            return { units = 8000, sentences = 8000 / length + pages, pages = pages, words = 8000, uncommon = 80 * uncommon }
        end
        each_case({
            { "longer sentences", text(22, 3, 32), usual, "longer", { 22, 16, 3 } },
            { "large letters cut more sentences in two", text(22, 3, 70), usual, "longer", { 22, 16, 3 } },
            { "more uncommon words", text(16, 6, 32), usual, "rarer", { 6, 3, 3 } },
            { "both: the clearer one", text(22, 6, 32), usual, "rarer", { 6, 3, 3 } },
            { "a little longer", text(18, 3, 32), usual },
            { "shorter and plainer", text(8, 1, 32), usual },
            { "one of them was as long", text(22, 3, 32), { { 15, 3 }, { 16, 3 }, { 22, 3 } } },
            { "two books are too few", text(22, 3, 32), { { 15, 3 }, { 16, 3 } } },
            { "another language", text(22, 3, 32), { { 15, 3 }, { 16, 3 }, { 16, 3, "de" } } },
            { "characters aren't words", text(22, 3, 32), { { 15, 3, "zh" }, { 16, 3, "zh" }, { 17, 3, "zh" } }, nil, nil, "zh" },
        }, function(row)
            local more = fit.compare(snapshot({ before = row[3] }), row[2], row[6] or "en", 1, C)
            local told = fit.told(more)
            local one = told and more[told]
            assert_eq({ told, one and { one.this, one.others, one.books } }, { row[4], row[5] })
        end)
    end,
}
