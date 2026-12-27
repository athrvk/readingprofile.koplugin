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

A place is the end of a share of a page. It is kept as a place in the text, so other letters
don't move it, and in the settings, because KOReader opens a book again by itself after its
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

-- The end of what lies before a chapter that begins on this page; without one, of the book.
local function end_before(d, start)
    local doc = d.ui.document
    if not start then
        local last = doc:getPageCount()
        return { page = last, share = 1, xp = doc:getPageXPointer(last) }
    end
    local spill = d.predictor.spills[start]
    -- It may begin in the middle of a page.
    local is_shared = spill and spill > 0
    return { page = is_shared and start or start - 1, share = is_shared and .5 or 1, is_start = true,
        xp = d.predictor:start_of(start) or doc:getPageXPointer(start) }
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
        found.stop = { kind = "stop", page = stop.page, share = stop.share, s = stop.row.mid_s,
            xp = d.ui.document:getPageXPointer(stop.page) }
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
        found.minutes = { kind = "minutes", page = low, share = 1, s = MINUTES_S,
            xp = d.ui.document:getPageXPointer(low) }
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
    d.goal = { kind = place.kind, page = place.page, share = place.share, xp = place.xp, is_start = place.is_start,
        signature = now.signature, book = d.recorder.checksum, day = reading_day() }
    save({ kind = place.kind, share = place.share, xp = place.xp, is_start = place.is_start,
        book = d.goal.book, day = d.goal.day })
end

-- The one from before the book was opened again.
local function take_kept(d)
    if d.has_looked_for_goal or not d.recorder.checksum then return end
    d.has_looked_for_goal = true
    local saved = G_reader_settings:readSetting(SETTINGS_KEY)
    local kept = type(saved) == "table" and saved.goal
    if type(kept) ~= "table" or type(kept.xp) ~= "string" or type(kept.share) ~= "number"
            or kept.book ~= d.recorder.checksum then return end
    d.goal = { kind = kept.kind, share = kept.share, xp = kept.xp, is_start = kept.is_start, book = kept.book,
        day = kept.day }
end

function goal.settle(d, now, turned_on)
    take_kept(d)
    local g = d.goal
    if not g then return end
    if g.day ~= reading_day() then return goal.keep(d, now, nil) end
    if g.signature ~= now.signature then
        local page = d.ui.document:getPageFromXPointer(g.xp)
        g.page, g.signature = g.is_start and page - 1 or page, now.signature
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
