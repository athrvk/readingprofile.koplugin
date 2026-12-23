-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Continuous view: what is new on the screen, and how somebody got there.
local pagetime = require("readingprofile_pagetime")
local scroll = require("readingprofile_scroll")

-- What shows a stretch of a book whose pages are all of the same size.
local function screen(top, bottom)
    local parts = {}
    for _, part in ipairs(scroll.pages(top, bottom)) do
        parts[#parts + 1] = { from = part.page - 1 + part.from, to = part.page - 1 + part.to,
            px = 1000 * (part.to - part.from) }
    end
    return { top = top, bottom = bottom, parts = parts }
end

-- Goes from screen to screen: { top, bottom, seconds on the one before }. Returns what the
-- recorder would write: { share, seconds, how } for each view.
local function views_of(places)
    local seen = scroll.start(nil, screen(places[1][1], places[1][2]))
    local list, how, seconds = {}, "open", 0
    for i = 2, #places do
        local now = screen(places[i][1], places[i][2])
        seconds = seconds + (places[i][3] or 0)
        local moved = scroll.moved(seen, now)
        if moved then
            list[#list + 1] = { seen.share, seconds, how, moved }
            seen, how, seconds = scroll.start(seen, now, moved, seconds >= 2), moved, 0
        else
            scroll.glide(seen, now)
        end
    end
    list[#list + 1] = { seen.share, seconds, how, "close" }
    return list
end

-- From `from` to `to` pages, in steps, with seconds for each.
local function steps(size, from, to, step, seconds)
    local places = { { from, from + size } }
    for i = 1, math.floor((to - from) / step + 0.5) do
        places[#places + 1] = { from + i * step, from + i * step + size, seconds }
    end
    return places
end

local function with(places, more)
    for _, place in ipairs(more) do places[#places + 1] = place end
    return places
end

return {
    ["everything is new once, whatever the steps"] = function()
        -- { what, places, how each view began, pages that are new in each }
        each_case({
            { "whole screens", steps(0.8, 0, 2.4, 0.8, 30), "open forward forward forward", { 0.8, 0.8, 0.8, 0.8 } },
            { "with an overlap", steps(1, 0, 1.8, 0.9, 30), "open forward forward", { 1, 0.9, 0.9 } },
            { "half screens", steps(1, 0, 1.5, 0.5, 30), "open forward forward forward", { 1, 0.5, 0.5, 0.5 } },
            { "small steps add up", steps(1, 0, 0.9, 0.1, 5), "open forward forward", { 1, 0.4, 0.4 } },
            { "a small step, then a whole screen", { { 0, 1 }, { 0.3, 1.3, 9 }, { 1.3, 2.3, 9 } }, "open forward", { 1, 1.3 } },
            { "half screens that KOReader cuts short", { { 0, 1 }, { 0.5, 1.5, 9 }, { 0.88, 1.88, 9 } }, "open forward forward",
                { 1, 0.5, 0.38 } },
            { "several small pages in view", steps(3, 0, 6, 3, 30), "open forward forward", { 3, 3, 3 } },
            { "back and on again: nothing is new", { { 0, 1 }, { 1, 2, 30 }, { 0, 1, 30 }, { 1, 2, 30 }, { 2, 3, 30 } },
                "open forward back forward forward", { 1, 1, 0, 0, 1 } },
            { "on past the place of turning: left to the next view", { { 0, 1 }, { 1, 2, 30 }, { 0.3, 1.3, 30 },
                { 1.2, 2.2, 30 }, { 2.1, 3.1, 30 } }, "open forward back forward forward", { 1, 1, 0, 0, 1.1 } },
            { "flown over, and back to read it", { { 0, 1 }, { 1, 2, 30 }, { 2, 3, 30 }, { 1, 2, 1 }, { 2, 3, 30 } },
                "open forward forward back forward", { 1, 1, 1, 0, 1 } },
            { "to another place", { { 0, 1 }, { 1, 2, 30 }, { 40, 41, 30 }, { 41, 42, 30 } },
                "open forward jump forward", { 1, 1, 1, 1 } },
            { "ten pages in one go", { { 0, 1 }, { 10, 11, 30 } }, "open jump", { 1, 1 } },
            { "a little up and down", { { 5, 6 }, { 4.8, 5.8, 9 }, { 5.1, 6.1, 9 } }, "open", { 1 } },
        }, function(row)
            local views, how = views_of(row[2]), {}
            for i, view in ipairs(views) do how[i] = view[3] end
            assert_eq(table.concat(how, " "), row[3])
            for i, share in ipairs(row[4]) do assert_near(views[i][1], share, 1e-6, "view " .. i) end
        end)
    end,

    ["a scan is learned as by page: 40 seconds each"] = function()
        -- { what, places, seconds a page, whether that is known }
        each_case({
            { "a page at a time", steps(1, 0, 8, 1, 40), 40, true },
            { "half screens", with({ { 0, 1 }, { 0.5, 1.5, 40 } }, steps(1, 0.5, 8.5, 0.5, 20)), 40, true },
            { "whole screens of 0.7 pages", steps(0.7, 0, 9.8, 0.7, 28), 40, true },
            { "by finger", steps(0.7, 0, 9.8, 0.07, 2.8), 40, true },
            { "four small pages in view", steps(4, 0, 16, 4, 160), 40, true },
            { "half screens in 2 seconds: a page takes 4", steps(1, 0.5, 8.5, 0.5, 2), 4, true },
            { "too fast to be read", steps(1, 0, 9, 1, 2), nil, false },
            { "read, then flown through ten pages", with(steps(1, 0, 8, 1, 40), { { 9, 10, 40 }, { 10, 11, 0.5 },
                { 11, 12, 0.5 }, { 12, 13, 0.5 }, { 13, 14, 0.5 }, { 14, 15, 0.5 } }), 40, true },
            { "read, then the same again", with(steps(1, 0, 6, 1, 40), { { 5, 6, 40 }, { 4, 5, 1 }, { 5, 6, 9 }, { 6, 7, 9 },
                { 7, 8, 9 } }), 40, true },
        }, function(row)
            local m = pagetime.new()
            for _, view in ipairs(views_of(row[2])) do
                m:learn({ book_id = 1, awake_s = view[2], words = 0, counted = view[1] > 0 and 1 or 0, page_share = view[1],
                    entered_by = view[3], left_by = view[4], touched = 1 })
            end
            local answer, learning = m:predict(1, 10)
            assert_eq(not learning, row[4])
            if row[3] then assert_near(answer.mid_s / 10, row[3], 0.06 * row[3]) end
        end)
    end,

    ["what KOReader says about the screen"] = function()
        local function state(page, y, h, area_y, area_h)
            return { page = page, visible_area = { y = y, h = h }, page_area = { y = area_y or 0, h = area_h or 1000 } }
        end
        -- { what, page states, top, bottom }
        each_case({
            { "a part of a page", { state(3, 200, 600) }, 2.2, 2.8 },
            { "two pages", { state(3, 700, 300), state(4, 0, 290) }, 2.7, 3.29 },
            { "cropped: the margins aren't there", { state(3, 150, 400, 50, 800) }, 2.125, 2.625 },
            { "nothing left of the first", { state(3, 1000, 0), state(4, 0, 600) }, 3, 3.6 },
            { "not filled yet", {}, nil },
        }, function(row)
            local now = scroll.screen({ view = { page_scroll = true, page_states = row[2] } })
            if not row[3] then return assert_eq(now, nil) end
            assert_near(now.top, row[3], 1e-9)
            assert_near(now.bottom, row[4], 1e-9)
        end)
    end,
}
