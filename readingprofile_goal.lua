-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Where the reader wants to stop: chosen with a long press on the line, which then counts
the time down to that place instead of the end of the chapter.

    goal.ahead(d, now, facts) -> { stop, chapter, next, minutes }
                          the places to choose from, each nil if it isn't known or not worth
                          a line: { kind, page, share, xp, is_start, s, low_s, high_s }
    goal.keep(d, now, place)      from now on. place nil: none any more
    goal.settle(d, now, turned_on)     on every page, before goal.line: finds the one from before,
                          lets go of one that was reached or is of another day
    goal.line(d, now, facts) -> { is_here = true } | { minutes, about } | nil
                          what to say on this page; nil: no goal, or it is behind the reader

d: the Display. now, facts: from recorder:now() and Display:estimate().

A place is the end of a share of a page. It is kept as a place in the text, as what comes
right behind it (nil: the end of the book), so other letters don't move it, and in the settings, because KOReader opens a book again by itself after its
look was changed. It is for this reading day only.
]]

local eta = require("readingprofile_eta")
local recorder = require("readingprofile_recorder")

local SETTINGS_KEY = "readingprofile"
-- "About 20 minutes from now", unless one of the other places is this near to that.
local MINUTES_S, NEAR_S = 1200, 300
-- A reading day begins at four in the morning.
local DAY_START_S = 4 * 3600

local goal = {}

local function reading_day()
    local ts, offset = recorder.wall()
    return math.floor((ts + 60 * offset - DAY_START_S) / 86400)
end

-- Seconds from here to the end of a share of that page, with all that a line needs. Pages
-- that weren't counted yet are like the others.
local function time_to(d, now, page, share)
    local p = d.predictor
    if page < now.page then return nil end
    local units, known = p:ahead(now.page, page)
    local average, _blank, counted = p:average()
    if counted == 0 then return nil end
    local words = units + (page - now.page - known) * average + share * (p.units[page] or average)
    if words <= 0 then return nil end
    local answer = d.recorder:ask_model({ words = words, blank = 0, blank_share = 0,
        pages = (page - now.page + share) / d.ui.document:getVisiblePageNumberCount() })
    if not answer or answer.learning or not (answer.all.mid_s > 0 and answer.all.mid_s < math.huge) then return nil end
    local all, gone_s = answer.all, now.page_elapsed_s
    return { mid_s = math.max(1, all.mid_s - gone_s), low_s = math.max(0, all.low_s - gone_s),
        high_s = math.max(0, all.high_s - gone_s) }
end

local function text_of(doc, from, to)
    -- Not the document's own method, which would also throw away the drawn page.
    return require("document/credocument").getTextFromXPointers(doc, from, to) or ""
end

-- The page that this place in the text ends, and how much of it lies before. nil: the end of the book.
local function find(doc, xp)
    local count = doc:getPageCount()
    if not xp then return count, 1 end
    local page = doc:getPageFromXPointer(xp)
    local top = doc:getPageXPointer(page)
    -- From a place to itself KOReader gives its letter.
    local before = doc:compareXPointers(top, xp) == 1 and text_of(doc, top, xp) or ""
    if not before:find("%S") then return math.max(1, page - 1), 1 end
    if page >= count then return page, .5 end
    return page, math.min(1, #before / math.max(1, #text_of(doc, top, doc:getPageXPointer(page + 1))))
end

-- The first word behind this share of the page. nil: the end of the book.
local function xp_behind(doc, page, share)
    local next_top = page < doc:getPageCount() and doc:getPageXPointer(page + 1) or nil
    if share >= 1 or not next_top then return next_top end
    local top = doc:getPageXPointer(page)
    local wanted = share * #text_of(doc, top, next_top)
    local words, xp = {}, top
    while true do
        xp = doc:getNextVisibleWordStart(xp)
        if not xp or doc:getPageFromXPointer(xp) > page then break end
        words[#words + 1] = xp
    end
    local low, high = 1, #words + 1
    while low < high do
        local middle = math.floor((low + high) / 2)
        -- Between two paragraphs there may be line ends.
        if #text_of(doc, top, words[middle]) + 2 >= wanted then high = middle else low = middle + 1 end
    end
    return words[low] or next_top
end

-- The end of what lies before a chapter that begins on this page; without one, of the book.
local function end_before(d, start)
    local doc = d.ui.document
    local xp = start and (d.predictor:start_of(start) or doc:getPageXPointer(start)) or nil
    local page, share = find(doc, xp)
    return { page = page, share = share, xp = xp, is_start = start ~= nil }
end

function goal.ahead(d, now, facts)
    local found = {}
    local start = d.predictor:target(now.page)
    found.chapter = end_before(d, start)
    found.chapter.kind, found.chapter.s = "chapter", facts.mid_s
    found.chapter.low_s, found.chapter.high_s = facts.low_s, facts.high_s
    if start then
        local place = end_before(d, (d.predictor:target(start)))
        local left = place.page >= start and time_to(d, now, place.page, place.share)
        if left then
            place.kind, place.s, place.low_s, place.high_s = "next", left.mid_s, left.low_s, left.high_s
            found.next = place
        end
    end
    local stop = d:next_stop(now, facts)
    if stop then
        found.stop = { kind = "stop", page = stop.page, share = stop.share, s = stop.row.mid_s }
    end
    for _name, place in pairs(found) do
        if math.abs(place.s - MINUTES_S) <= NEAR_S then return found end
    end
    local low, high = now.page, d.ui.document:getPageCount()
    local function is_enough(page)
        local left = time_to(d, now, page, 1)
        return left and left.mid_s >= MINUTES_S
    end
    if is_enough(high) then
        while low < high do
            local middle = math.floor((low + high) / 2)
            if is_enough(middle) then high = middle else low = middle + 1 end
        end
        found.minutes = { kind = "minutes", page = low, share = 1, s = MINUTES_S }
    end
    return found
end

local function save(kept)
    local saved = G_reader_settings:readSetting(SETTINGS_KEY)
    saved = type(saved) == "table" and saved or {}
    if saved.goal == nil and not kept then return end
    saved.goal = kept
    G_reader_settings:saveSetting(SETTINGS_KEY, saved)
end

function goal.keep(d, now, place)
    d.goal = nil
    if not place or not d.recorder.checksum then return save(nil) end
    -- What comes behind it is the same in other letters.
    if place.kind == "stop" or place.kind == "minutes" then
        place.xp = xp_behind(d.ui.document, place.page, place.share)
    end
    d.goal = { kind = place.kind, page = place.page, share = place.share, xp = place.xp, is_start = place.is_start,
        signature = now.signature, book = d.recorder.checksum, day = reading_day() }
    save({ kind = place.kind, xp = place.xp, is_start = place.is_start,
        book = d.goal.book, day = d.goal.day })
end

-- The one from before the book was opened again.
local function take_kept(d)
    if d.has_looked_for_goal or not d.recorder.checksum then return end
    d.has_looked_for_goal = true
    local saved = G_reader_settings:readSetting(SETTINGS_KEY)
    local kept = type(saved) == "table" and saved.goal
    if type(kept) ~= "table" or kept.xp ~= nil and type(kept.xp) ~= "string"
            or kept.book ~= d.recorder.checksum then return end
    d.goal = { kind = kept.kind, xp = kept.xp, is_start = kept.is_start, book = kept.book,
        day = kept.day }
end

function goal.settle(d, now, turned_on)
    take_kept(d)
    local g = d.goal
    if not g then return end
    if g.day ~= reading_day() then return goal.keep(d, now, nil) end
    if g.signature ~= now.signature then
        g.page, g.share = find(d.ui.document, g.xp)
        g.signature = now.signature
    end
    -- Someone who looks something up further on comes back: that is no turn of a page.
    if turned_on and now.page > g.page then goal.keep(d, now, nil) end
end

function goal.line(d, now, facts)
    local g = d.goal
    if not g or not g.page or now.page > g.page then return nil end
    if g.page < now.page + d.ui.document:getVisiblePageNumberCount() then return { is_here = true } end
    local is_this_chapter = g.kind == "chapter" and g.is_start
        and d.predictor:target(now.page) == d.predictor:target(g.page)
    local left = is_this_chapter and facts or time_to(d, now, g.page, g.share)
    local line = left and eta.chapter_line({ mid_s = left.mid_s, low_s = left.low_s, high_s = left.high_s })
    return line and line.key == "left" and { minutes = line.minutes, about = line.about } or nil
end

return goal
