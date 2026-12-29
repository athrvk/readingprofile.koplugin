-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
The last seven days as books on a shelf. Works on a snapshot of the tally. Pure: no
KOReader imports, no clock.

    shelf.of(snap) -> { days, line|nil }
        days = { { day, read_s, band_s = { m, d, e, n }, books = { { id, title, read_s, place = 0..1|nil, is_finished }, ... } }, ... }
            the oldest first, today last; the book read longest first. place: where the
            reader was in the book at the end of that day
        band_s: the day's seconds in the morning, at midday, in the evening, at night
        line = { key, values, title|nil } for phrases.text: what happened with the books
    shelf.widths(books, room, least, gap, pile) -> { width, ... }, books in the pile
    shelf.height(id) -> 0..1

A book is as thick as the time with it that day, on the same scale every day. Only a day
that is too full is squeezed; what still has no room lies in a pile. The height belongs to
the book, so that it is known again on the next day.
]]

local shelf = {}

shelf.BANDS = { "m", "d", "e", "n" }

local DAYS = 7
-- Less than this isn't a book on the shelf.
local LEAST_S = 60
-- No book gets thicker than after this time, and then it takes this part of a day's room.
local THICK_S, THICK = 6000, 0.6
local HEIGHTS = { 1, 0.8, 0.9, 0.72, 0.86, 0.95, 0.76 }

function shelf.height(id) return HEIGHTS[id * 5 % #HEIGHTS + 1] end

-- Where a book was before `day`, or where it was seen first.
local function place_before(snap, id, day)
    for before = day - 1, snap.first_day or day, -1 do
        local entry = snap.days[before]
        local book = entry and entry.books and entry.books[id]
        if book and book.place then return book.place end
    end
    return snap.books[id].first_seen_progress
end

local function line_of(snap, seen, places)
    local count, only, done = 0, nil, nil
    for id in pairs(seen) do
        count, only = count + 1, id
        local day = snap.books[id].finished_day
        if day and day > snap.today - DAYS and day <= snap.today
                and (not done or day > done.day or day == done.day and id > done.id) then
            done = { id = id, day = day }
        end
    end
    if done then return { key = "done.big", values = { title = snap.books[done.id].title or false } } end
    local place = count == 1 and places[only]
    if place and place.from and place.to then
        local from, to = math.floor(place.from * 100 + 0.5), math.floor(place.to * 100 + 0.5)
        if to > from then return { key = "home.shelf_book", values = { from = from, to = to }, title = snap.books[only].title } end
    end
    return count > 0 and { key = "home.shelf_books", values = { books = count } } or nil
end

function shelf.of(snap)
    local days, seen, places = {}, {}, {}
    for i = 1, DAYS do
        local day = snap.today - DAYS + i
        local entry = snap.days[day]
        local row = { day = day, read_s = entry and entry.read_s or 0, band_s = {}, books = {} }
        for _i, band in ipairs(shelf.BANDS) do row.band_s[band] = entry and entry.band_s and entry.band_s[band] or 0 end
        for id, part in pairs(entry and entry.books or {}) do
            local book = snap.books[id]
            if book and part.read_s >= LEAST_S then
                local place = places[id] or { from = place_before(snap, id, day) }
                place.to = part.place or place.to or place.from
                seen[id], places[id] = true, place
                row.books[#row.books + 1] = { id = id, title = book.title, read_s = part.read_s, place = place.to,
                    is_finished = book.finished_day == day }
            end
        end
        table.sort(row.books, function(a, b)
            if a.read_s ~= b.read_s then return a.read_s > b.read_s end
            return a.id < b.id
        end)
        days[i] = row
    end
    return { days = days, line = line_of(snap, seen, places) }
end

function shelf.widths(books, room, least, gap, pile)
    local count, in_pile = #books, 0
    if count * (least + gap) - gap > room then
        count = math.max(1, math.floor((room - pile) / (least + gap)))
        in_pile, room = #books - count, room - pile - gap
    end
    local widths, sum = {}, 0
    for i = 1, count do
        widths[i] = least + math.min(1, books[i].read_s / THICK_S) * THICK * room
        sum = sum + widths[i]
    end
    local free, wanted = room - gap * (count - 1) - count * least, sum - count * least
    local squeeze = wanted > free and math.max(0, free) / wanted or 1
    for i = 1, count do widths[i] = math.floor(least + (widths[i] - least) * squeeze) end
    return widths, in_pile
end

return shelf
