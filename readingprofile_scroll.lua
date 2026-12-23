-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Continuous view: which part of the book is on the screen, and which part of that is new.
Only asks KOReader, changes nothing. No KOReader imports.

    scroll.is_on(ui)                        whether this document is scrolled
    scroll.screen(ui) -> screen | nil       { top, bottom, parts = { { from, to, px } } }
    scroll.moved(seen, screen) -> how       "forward", "back" or "jump"; nil: still the same place
    scroll.start(seen, screen, how, was_read) -> seen
                                            a view begins. seen nil: the first one
    scroll.glide(seen, screen) -> changed   a small step within the view
    scroll.pages(from, to) -> { { page, from, to } }     the pages in a stretch, with shares

A place is a number of pages: 12.25 is a quarter down page 13. Pages may differ in size, so
how far somebody went is measured in what the screen shows, not in pages.

    seen    from      where the new part of this view begins; it goes to `bottom`
            share     how much is new, in pages; 0: nothing, or too little to be a view of its
                      own. Then `from` is the top of the screen, and the next view gets it
            top, bottom     all that was shown without a gap and belongs to a view
            shown     the lowest place that was shown, also by small steps
            read_to   how far the views go that somebody had time to read
            screen, now     the screen when the view began, and as it is

So everything is new once. Someone who scrolls back and on again finds nothing new until they
are past the place where they turned. Small steps add up: they belong to the view that begins
when a third of a screen is new.
]]

local scroll = {}

-- A smaller part of a screen is still the same view. Someone who goes on by half a screen
-- must get there each time, and where a page ends KOReader goes a good bit less far.
local STEP = 1 / 3
-- In pages: what may be missing between two screens that follow each other.
local SLACK = 0.02

function scroll.is_on(ui)
    if ui.rolling then return ui.view.view_mode == "scroll" end
    return ui.view.page_scroll == true
end

local function screen_of(parts)
    if not parts[1] then return nil end
    return { top = parts[1].from, bottom = parts[#parts].to, parts = parts }
end

-- KOReader keeps a list of the pages in view, with the part of each that is visible.
local function paged_screen(ui)
    local parts = {}
    for _, state in ipairs(ui.view.page_states or {}) do
        local area, seen = state.page_area, state.visible_area
        if area.h > 0 and seen.h > 0 then
            local from = math.max(0, (seen.y - area.y) / area.h)
            parts[#parts + 1] = { from = state.page - 1 + from,
                to = state.page - 1 + math.min(1, from + seen.h / area.h), px = seen.h }
        end
    end
    return screen_of(parts)
end

-- An e-book is one long strip, of which each page has its piece.
local function rolling_screen(ui)
    local doc, footer = ui.document, ui.view.footer
    local count, top = doc:getPageCount(), doc:getCurrentPos()
    local hidden = ui.view.footer_visible and footer and not footer.settings.reclaim_height and footer:getHeight() or 0
    local bottom = math.min(top + ui.dimen.h - hidden, doc.info.doc_height)
    local function start_of(page)
        return page > count and doc.info.doc_height or (doc:getPosFromXPointer(doc:getPageXPointer(page)))
    end
    local page = math.min(doc:getCurrentPage(), count)
    local starts = start_of(page)
    while page > 1 and starts > top do
        page = page - 1
        starts = start_of(page)
    end
    local parts = {}
    while page <= count and starts < bottom do
        local ends = start_of(page + 1)
        local from, to = math.max(top, starts), math.min(bottom, ends)
        if to > from then
            parts[#parts + 1] = { from = page - 1 + (from - starts) / (ends - starts),
                to = page - 1 + (to - starts) / (ends - starts), px = to - from }
        end
        page, starts = page + 1, ends
    end
    return screen_of(parts)
end

function scroll.screen(ui)
    if ui.rolling then return rolling_screen(ui) end
    return paged_screen(ui)
end

-- The share of a screen that lies after a place.
local function after(screen, place)
    local all, there = 0, 0
    for _, part in ipairs(screen.parts) do
        all = all + part.px
        if part.to > place then
            there = there + part.px * math.min(1, (part.to - place) / (part.to - part.from))
        end
    end
    return there / all
end

function scroll.moved(seen, screen)
    if screen.top > seen.shown + SLACK or screen.bottom < seen.top - SLACK then return "jump" end
    local forward, back = after(screen, seen.screen.bottom), after(seen.screen, screen.bottom)
    if math.max(forward, back) < STEP then return nil end
    return forward > back and "forward" or "back"
end

-- was_read: the view that ends was there for longer than it takes to flip on. What somebody
-- only flew over is new again when they come back for it.
function scroll.start(seen, screen, how, was_read)
    local top, bottom = screen.top, screen.bottom
    if not seen or how ~= "forward" and how ~= "back" then
        return { from = top, share = bottom - top, top = top, bottom = bottom, shown = bottom, read_to = top,
            screen = screen, now = screen }
    end
    local next_one = { from = top, share = 0, top = math.min(seen.top, top), bottom = seen.bottom,
        shown = math.max(seen.shown, bottom), screen = screen, now = screen,
        read_to = was_read and math.max(seen.read_to, seen.bottom) or seen.read_to }
    if how == "back" then
        next_one.bottom = math.max(next_one.read_to, bottom)
        next_one.shown = next_one.bottom
    elseif after(screen, seen.bottom) >= STEP then
        next_one.from, next_one.share, next_one.bottom = seen.bottom, bottom - seen.bottom, bottom
    end
    return next_one
end

function scroll.glide(seen, screen)
    local changed = screen.bottom ~= seen.now.bottom
    seen.now, seen.shown = screen, math.max(seen.shown, screen.bottom)
    return changed
end

function scroll.pages(from, to)
    local list = {}
    -- The end of a page, not the beginning of the next.
    for page = math.floor(from + 1e-6) + 1, math.ceil(to - 1e-6) do
        list[#list + 1] = { page = page, from = math.max(0, from - page + 1), to = math.min(1, to - page + 1) }
    end
    return list
end

return scroll
