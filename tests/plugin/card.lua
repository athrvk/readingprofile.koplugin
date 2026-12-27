-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A tap and a long press on the line: the cards, the place to stop, and nobody else's touches.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()

local function settle()
    for _ = 1, 30 do reader.run_timers(1) end
end

local function open(name, settings)
    reader.start_plugin()
    local ours = { line_hint = true, installed = true, opening = false }
    for key, value in pairs(settings or {}) do ours[key] = value end
    G_reader_settings:saveSetting("readingprofile", ours)
    local ui = reader.open_new(books.path(DIR, name))
    settle()
    return ui, ui.readingprofile.display
end

local function turn()
    reader.wait(40)
    reader.tap()
    settle()
end

local function card()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "readingprofile_card" then return widget end
    end
end

-- In the middle of the words, or `right` pixels beside them.
local function touch(d, ges, right)
    local box = d.page_line:where().dimen
    reader.gesture({ ges = ges, pos = { x = box.x + (right and box.w + right or box.w / 2), y = box.y + box.h / 2 } })
end

local function choose(d, words)
    touch(d, "hold")
    for _, row in ipairs(card().sheet.areas.rows) do
        if row.row[1] == words then
            reader.tap(row.dimen.x + 20, row.dimen.y + 5)
            return true
        end
    end
    reader.tap(5, 5)
    return false
end

return {
    ["a card opens on the words alone, and closing it turns no page"] = function()
        local corner = { tap_left_bottom_corner = { toggle_frontlight = true } }
        each_case({
            { "a tap", "tap", {}, nil, true },
            { "a long press", "hold", {}, nil, true },
            { "beside the words", "tap", {}, 100, false },
            { "switched off", "tap", { touch = false }, nil, false },
            { "a corner with something of the reader's", "tap", {}, nil, false, corner },
            { "a corner with nothing", "tap", {}, nil, true, {} },
        }, function(row)
            local ui, d = open("printed", row[3])
            for _ = 1, 12 do
                turn()
                if d.line.key == "left" then break end
            end
            local page = ui:getCurrentPage()
            if row[6] then
                ui.gestures = { gestures = row[6] }
                local box = d.page_line:where().dimen
                reader.gesture({ ges = row[2], pos = { x = box.x + 3, y = box.y + box.h / 2 } })
            else
                touch(d, row[2], row[4])
            end
            local opened = card()
            assert_eq(opened ~= nil, row[5])
            if opened then
                assert_eq(opened.dimen.y + opened.dimen.h <= d.page_line:where().top, true, "the line stays in view")
                assert_eq(opened.dimen.x >= 0 and opened.dimen.x + opened.dimen.w <= Screen:getWidth(), true)
                page = ui:getCurrentPage()
                if row[2] == "hold" then reader.gesture({ ges = "pan_release", pos = { x = 5, y = 5 } }) else reader.tap() end
                assert_eq({ card(), ui:getCurrentPage() }, { nil, page })
            end
            reader.stop_plugin()
        end)
    end,

    ["in the evening the card says when it usually ends, and that the chapter fits"] = function()
        local ui, d = open("many")
        for _ = 1, 12 do
            turn()
            if d.line.key == "left" then break end
        end
        local snap = { today = math.floor((reader.wall + 330 * 60 - 4 * 3600) / 86400), sittings = {}, books = {}, days = {},
            langs = {} }
        local midnight = snap.today * 86400 - 330 * 60
        for day = snap.today - 12, snap.today - 1 do
            snap.sittings[#snap.sittings + 1] = { day = day, utc_offset_min = 330, read_s = 3600,
                end_ts = (day * 86400 - 330 * 60) + 23.5 * 3600 + (day % 3) * 60 }
        end
        reader.recorder.profile = function() return { snap = snap, kept = {}, speeds = {}, is_recording = true } end
        each_case({ { "at eight", 20, true }, { "at noon", 12, false } }, function(row)
            reader.wall = midnight + row[2] * 3600
            touch(d, "tap")
            local said = {}
            for _, one in ipairs(card().sheet.areas.rows) do said[one.row[1]] = one.row[2] end
            reader.tap(5, 5)
            assert_eq({ said["You usually stop"], said["This chapter"] },
                row[3] and { "around 23:30", "fits before that" } or {})
        end)
        ui:handleEvent(Event:new("Suspend"))
        reader.stop_plugin()
    end,

    ["the line counts down to the chosen place, names its page, and is the chapter's again"] = function()
        each_case({
            { "The next good place to stop", "printed" },
            { "The end of this chapter", "many" },
            -- The last chapter: there is no page after it.
            { "The end of this chapter", "flowing" },
            { "The end of the next chapter", "many" },
            { "About 20 minutes from now", "textbook" },
        }, function(row)
            local ui, d = open(row[2])
            local is_chosen, before = false, nil
            for _ = 1, 12 do
                turn()
                is_chosen = d.page_line.text ~= nil and d.page_line:where() ~= nil and d.line.key == "left"
                    and choose(d, row[1])
                if is_chosen then break end
            end
            assert_eq(is_chosen, true, "it can be chosen")
            local goal = d.goal.page
            for _ = 1, 90 do
                local text, minutes = d.page_line.text, nil
                if ui:getCurrentPage() >= goal then break end
                minutes = tonumber(text:match("(%d+) min to your stop$"))
                assert_eq(minutes ~= nil, true, text)
                assert_eq(not before or minutes <= before + 5, true, "it goes down: " .. text)
                before = minutes
                turn()
            end
            assert_eq({ ui:getCurrentPage(), d.page_line.text }, { goal, "Your stop is on this page" })
            local has_more = goal < ui.document:getPageCount()
            assert_eq(has_more, row[2] ~= "flowing")
            if has_more then turn() end
            if has_more then assert_eq({ d.goal, (d.page_line.text or ""):find("your stop", 1, true) }, {}) end
            for _, p in ipairs(reader.stop_plugin().prediction) do
                if p.kind ~= "stop" then
                    assert_eq((p.shown_text or ""):find("your stop", 1, true), nil, "the chapter's own words are logged")
                end
            end
        end)
    end,

    -- What comes behind the place begins on its page or at the top of the next one.
    ["other letters and a new start don't move the place in the text"] = function()
        each_case({
            { "The next good place to stop", "printed", "THE NEXT MORNING", 6 },
            { "The end of this chapter", "flowing", "Noon", 1 },
            { "The end of this chapter", "flowing", nil, 5 },
            { "About 20 minutes from now", "textbook", nil, 12 },
        }, function(row)
            local ui, d = open(row[2])
            for _ = 1, 12 do
                turn()
                if d.line.key == "left" then break end
            end
            reader.input(function() ui:handleEvent(Event:new("GotoPage", row[4])) end)
            settle()
            turn()
            assert_eq(choose(d, row[1]), true)
            local xp = d.goal.xp
            local function is_right(what)
                local doc, goal = ui.document, d.goal
                if not xp then return assert_eq(goal.page, doc:getPageCount(), what) end
                local page = doc:getPageFromXPointer(xp)
                assert_eq(goal.page, doc:compareXPointers(doc:getPageXPointer(page), xp) == 1 and page or page - 1, what)
                if row[3] then
                    local behind = doc:getTextFromXPointers(xp, doc:getPageXPointer(page + 1)) or ""
                    assert_eq((behind:find(row[3], 1, true) or 999) < 60, true, what .. ": " .. behind:sub(1, 80))
                end
            end
            is_right("chosen")
            reader.input(function()
                ui.document.configurable.font_size = 30
                ui:handleEvent(Event:new("SetFontSize", 30))
            end)
            settle()
            is_right("larger letters")
            reader.close()
            ui = reader.open(books.path(DIR, row[2]))
            d = ui.readingprofile.display
            settle()
            is_right("opened again")
            reader.stop_plugin()
        end)
    end,

    ["the place holds for this book and this day"] = function()
        local path = books.path(DIR, "many")
        local ui, d = open("many")
        for _ = 1, 12 do
            turn()
            if d.line.key == "left" and choose(d, "The end of the next chapter") then break end
        end
        local function ends() return d.ui.toc:isChapterStart(d.goal.page + 1) end
        assert_eq(ends(), true)
        reader.input(function()
            ui.document.configurable.font_size = 28
            ui:handleEvent(Event:new("SetFontSize", 28))
        end)
        settle()
        turn()
        assert_eq(ends(), true, "larger letters")
        reader.close()
        ui = reader.open(path)
        d = ui.readingprofile.display
        settle()
        turn()
        assert_eq({ d.goal ~= nil and ends(), d.page_line.text:find("your stop", 1, true) ~= nil }, { true, true }, "opened again")
        reader.close()
        ui = reader.open_new(books.path(DIR, "printed"))
        settle()
        turn()
        assert_eq(ui.readingprofile.display.goal, nil, "another book")
        reader.close()
        reader.wait(86400)
        ui = reader.open(path)
        settle()
        turn()
        assert_eq(ui.readingprofile.display.goal, nil, "the next day")
        reader.stop_plugin()
    end,

    ["someone who looks something up further on comes back to it"] = function()
        local ui, d = open("many")
        for _ = 1, 12 do
            turn()
            if d.line.key == "left" and choose(d, "The end of this chapter") then break end
        end
        local page, goal = ui:getCurrentPage(), d.goal.page
        local function go(to)
            reader.input(function() ui:handleEvent(Event:new("GotoPage", to)) end)
            settle()
        end
        go(goal + 5)
        assert_eq((d.page_line.text or ""):find("your stop", 1, true), nil)
        go(page)
        assert_eq(d.page_line.text:find("your stop", 1, true) ~= nil, true)
        touch(d, "hold")
        local rows = card().sheet.areas.rows
        assert_eq(rows[#rows].row[1], "No stop, just the chapter")
        reader.tap(rows[#rows].dimen.x + 20, rows[#rows].dimen.y + 5)
        assert_eq({ d.goal, d.page_line.text:find("left in chapter", 1, true) ~= nil }, { nil, true })
        reader.stop_plugin()
    end,
}
