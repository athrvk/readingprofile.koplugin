-- SPDX-License-Identifier: AGPL-3.0-or-later
--[[
Are the made-up rows what the plugin itself would have written? The events of
a made-up history are played into the real page tracker, and every column of
its rows is compared with the made-up ones.
]]

local jsonl = require("readingprofile_jsonl")
local pageview = require("readingprofile_pageview")
local schema = require("readingprofile_schema")
local simreader = require("tools.simreader")

-- Copied from the page that appears to its row.
local PAGE_FIELDS = { "id", "book_id", "layout_id", "start_ts", "utc_offset_min", "page", "page_count",
    "page_label", "start_xp", "end_xp", "progress", "word_offset", "images", "tables", "ink_summary",
    "feature_version", "entered_by" }
local COUNTS = { "words", "chars", "sentences", "paragraphs", "wl_hist", "sl_hist", "quotes", "digits",
    "punct", "capitals", "cjk_chars", "uncommon_words" }

-- Events with a window on top of the page, and events that are a touch only.
local WINDOWS, TOUCHES = {}, { highlight = true, bookmark = true, link = true }
for _, kind in ipairs({ "dictionary", "wikipedia", "translate", "note", "menu_top", "menu_bottom", "toc",
    "search", "footnote", "overlay" }) do
    WINDOWS[kind] = true
end

local function history(options)
    local views, events = {}, {}
    for _, line in ipairs(assert(simreader.lines(options))) do
        local row = assert(jsonl.decode(line))
        if row.type == "page_view" then
            views[#views + 1] = row
        elseif row.type == "reader_event" and row.page_view_id then
            events[row.page_view_id] = events[row.page_view_id] or {}
            table.insert(events[row.page_view_id], row)
        end
    end
    return views, events
end

local function page_of(view)
    local page = {}
    for _, field in ipairs(PAGE_FIELDS) do page[field] = view[field] end
    if view.counted == 1 then
        page.stats = {}
        for _, field in ipairs(COUNTS) do page.stats[field] = view[field] end
    end
    return page
end

-- What happened on one page, in order. Reports sleeps measured differently.
local function play_events(pv, view, events, report)
    for _, event in ipairs(events or {}) do
        local t = event.ts
        if WINDOWS[event.kind] then
            local closed = t + event.duration_s
            pv:input(t, false)
            pv:cover(t, true)
            pv:input(closed, true)
            pv:cover(closed, false)
        elseif TOUCHES[event.kind] or (event.kind == "charging" and t > view.start_ts) then
            pv:input(t, false)
        elseif event.kind == "sleep" then
            local result = pv:suspend(t, { cause = event.value, suspend_setting_s = view.suspend_setting_s,
                charging = view.charging_at_sleep }) or {}
            if result.idle_s ~= event.idle_s or result.cause ~= event.value then report("sleep event") end
        elseif event.kind == "wake" then
            local result = pv:resume(t, event.value) or {}
            if result.asleep_s ~= event.duration_s then report("wake event") end
        end
    end
end

-- A list of "page_view 7: awake_s", empty if the tracker agrees.
local function differences(views, events)
    local found = {}
    local pv = pageview.new()
    for i, view in ipairs(views) do
        local function report(what) found[#found + 1] = "page_view " .. view.id .. ": " .. what end
        if view.entered_by == "open" then pv:open(page_of(view), view.start_ts) end
        play_events(pv, view, events[view.id], report)

        local t = view.start_ts + view.total_s
        if view.left_by ~= "sleep" and view.turn_method ~= "auto" then pv:input(t, false) end
        if view.left_by == "rerender" then pv:layout_changed(t) end
        local row
        if view.left_by == "close" or view.left_by == "sleep" then
            row = pv:close(t) -- it finds out by itself that the device is asleep
        else
            row = pv:turn(page_of(views[i + 1]), t, view.turn_method)
        end
        for _, column in ipairs(schema.tables.page_view) do
            if jsonl.encode({ v = row and row[column] }) ~= jsonl.encode({ v = view[column] }) then
                report(column)
            end
        end
    end
    return found
end

local tests = {
    ["the comparison notices a wrong row"] = function()
        for column, matches in pairs({
            awake_s = function() return true end,
            covered_s = function(v) return v.covered_s > 0 end,
            touched = function(v) return v.touched == 0 end,
            idle_before_sleep_s = function(v) return v.sleep_count > 0 end,
        }) do
            local views, events = history({ reader = "distracted", books = 1, days = 4, seed = 1 })
            local changed
            for _, view in ipairs(views) do
                if not changed and matches(view) then
                    view[column] = view[column] + 1
                    changed = "page_view " .. view.id .. ": " .. column
                end
            end
            local found = false
            for _, difference in ipairs(differences(views, events)) do
                found = found or difference == changed
            end
            assert_eq(changed ~= nil and found, true, column)
        end
    end,
}

tests["the page tracker writes the same rows as the made-up readers"] = function()
    for _, reader in ipairs({ "steady", "distracted", "weekend", "speeding", "sleepy", "bilingual" }) do
        local views, events = history({ reader = reader, books = 2, days = 8, seed = 1 })
        assert_eq(#views > 100, true)
        assert_eq(differences(views, events), {}, reader)
    end
    assert_eq(differences(history({ reader = "sleepy", books = 1, days = 3, seed = 4, script = "cjk" })), {}, "cjk")
end

return tests
