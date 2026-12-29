-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The last seven days as books on a shelf.
local shelf = require("readingprofile_shelf")

local TODAY = 20000

-- days: { [days ago] = { [book] = { minutes, place } } }; books: { [book] = more fields }
local function snap_of(days, books)
    local snap = { today = TODAY, first_day = TODAY - 30, days = {}, books = {} }
    for ago, read in pairs(days) do
        local entry = { read_s = 0, books = {} }
        for id, part in pairs(read) do
            entry.read_s = entry.read_s + part[1] * 60
            entry.books[id] = { read_s = part[1] * 60, place = part[2] }
            snap.books[id] = { title = "Made-up Book " .. id }
        end
        entry.band_s = { e = entry.read_s }
        snap.days[TODAY - ago] = entry
    end
    for id, more in pairs(books or {}) do
        for key, value in pairs(more) do snap.books[id][key] = value end
    end
    return snap
end

local function minutes(list)
    local books = {}
    for i, value in ipairs(list) do books[i] = { read_s = value * 60 } end
    return books
end

return {
    ["seven days, the book read longest first, and where the reader was in it"] = function()
        local days = shelf.of(snap_of({ [7] = { [1] = { 50, 0.1 } }, [6] = { [1] = { 30, 0.2 } },
            [2] = { [1] = { 20, 0.4 }, [2] = { 25 }, [3] = { 0.9, 0.5 } }, [0] = { [1] = { 10 } } },
            { [1] = { finished_day = TODAY - 2 }, [2] = { first_seen_progress = 0.3 } })).days
        assert_eq({ #days, days[1].day, days[7].day }, { 7, TODAY - 6, TODAY })
        assert_eq(days[1], { day = TODAY - 6, read_s = 1800, band_s = { m = 0, d = 0, e = 1800, n = 0 },
            books = { { id = 1, title = "Made-up Book 1", read_s = 1800, place = 0.2, is_finished = false } } })
        assert_eq(days[2], { day = TODAY - 5, read_s = 0, band_s = { m = 0, d = 0, e = 0, n = 0 }, books = {} })
        assert_eq(#days[5].books, 2, "under a minute isn't a book on the shelf")
        assert_eq({ days[5].books[1].id, days[5].books[1].place }, { 2, 0.3 }, "read elsewhere: where it was last known")
        assert_eq({ days[5].books[2].id, days[5].books[2].is_finished }, { 1, true })
        assert_eq({ days[7].books[1].place, days[7].books[1].is_finished }, { 0.4, false }, "finished on another day")
    end,

    ["what the line says: a finished book, then how far one book came, then how many"] = function()
        local one = { [9] = { [1] = { 30, 0.05 } }, [3] = { [1] = { 30, 0.2 } }, [0] = { [1] = { 30, 0.77 } } }
        local two = { [3] = { [1] = { 30, 0.2 } }, [0] = { [2] = { 30, 0.77 } } }
        each_case({
            { "one book, from where it was before", one, nil, { "home.shelf_book", 5, 77 } },
            { "one book, new here", { [1] = { [1] = { 30, 0.2 } } }, { [1] = { first_seen_progress = 0 } }, { "home.shelf_book", 0, 20 } },
            { "one book, no further than before", { [9] = { [1] = { 30, 0.5 } }, [1] = { [1] = { 30, 0.5 } } }, nil, { "home.shelf_books", 1 } },
            { "one book, its place isn't known", { [1] = { [1] = { 30 } } }, nil, { "home.shelf_books", 1 } },
            { "two books", two, nil, { "home.shelf_books", 2 } },
            { "one of them finished", two, { [1] = { finished_day = TODAY - 3 } }, { "done.big", "Made-up Book 1" } },
            { "both, the later one is told", two, { [1] = { finished_day = TODAY - 3 }, [2] = { finished_day = TODAY } },
                { "done.big", "Made-up Book 2" } },
            { "finished long ago", one, { [1] = { finished_day = TODAY - 8 } }, { "home.shelf_book", 5, 77 } },
            { "nothing read", {} },
        }, function(row)
            local line = shelf.of(snap_of(row[2], row[3])).line
            local v = line and line.values
            assert_eq(line and (v.books and { line.key, v.books } or v.title and { line.key, v.title }
                or { line.key, v.from, v.to }) or nil, row[4])
        end)
    end,

    ["as thick as the time, squeezed only on a day that is too full, the rest in a pile"] = function()
        local ten = { 42, 31, 24, 18, 14, 12, 10, 9, 8, 7 }
        local many = {}
        for i = 1, 40 do many[i] = 41 - i end
        each_case({
            { "nothing", {}, 150, 0, 0 },
            { "one book", { 30 }, 150, 1, 0 },
            { "a whole day with one book", { 900 }, 150, 1, 0 },
            { "three long ones", { 300, 200, 100 }, 150, 3, 0 },
            { "ten books", ten, 150, 10, 0 },
            { "ten books on a small screen", ten, 66, 5, 5 },
            { "forty books", many, 150, 8, 32 },
            { "a tiny screen", ten, 20, 1, 9 },
        }, function(row)
            local room, gap = row[3], 3
            local least, pile = math.max(6, math.floor(room * 0.07)), math.floor(room * 0.25)
            local widths, in_pile = shelf.widths(minutes(row[2]), room, least, gap, pile)
            assert_eq({ #widths, in_pile }, { row[4], row[5] })
            local sum = gap * math.max(0, #widths - 1) + (in_pile > 0 and pile + gap or 0)
            for i, width in ipairs(widths) do
                sum = sum + width
                assert_eq(width >= least and (i == 1 or width <= widths[i - 1]), true, "width " .. i)
            end
            assert_eq(sum <= room, true, "it fits: " .. sum)
        end)
        local alone = shelf.widths(minutes({ 30 }), 150, 10, 3, 37)[1]
        assert_eq(shelf.widths(minutes({ 30, 10 }), 150, 10, 3, 37)[1], alone, "as thick on every day with room")
    end,

    ["a book keeps its height, neighbours differ"] = function()
        for id = 1, 50 do
            local height = shelf.height(id)
            assert_eq(height > 0.5 and height <= 1 and height ~= shelf.height(id + 1), true, "book " .. id)
        end
    end,
}
