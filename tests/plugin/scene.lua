-- SPDX-License-Identifier: AGPL-3.0-or-later
-- "This scene began 2 pages ago": after some days without the book, in a real reader.
local DataStorage = require("datastorage")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local DAY = 86400

local function band()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "readingprofile_opening" then return widget end
    end
end

local function text_of(doc, page)
    return require("document/credocument").getTextFromXPointers(doc, doc:getPageXPointer(page), doc:getPageXPointer(page + 1))
end

-- The page on which the second scene begins, or the chapter "After".
local function page_with(doc, words)
    for page = 1, doc:getPageCount() - 1 do
        if text_of(doc, page):find(words, 1, true) then return page end
    end
end
local SCENE, CHAPTER = "whole village knew", "After"

local function start(again)
    reader.start_plugin(again)
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, line_no_page = true, installed = true })
end

-- Opens the book and waits for the line. Returns ui and what it says.
local function open(o)
    local words
    local screen = require("readingprofile_screen")
    local real = screen.band
    screen.band = function(spec, ...)
        words = (spec.big .. (spec.say and "\n" .. spec.say or "")):gsub("\194\160", " "):gsub("\226\129[\166-\169]", "")
        return real(spec, ...)
    end
    local ui = reader.open(books.path(DIR, o.name))
    if o.at_open then o.at_open(ui) end
    for _ = 1, 40 do if not band() then reader.run_timers(2.5) end end
    screen.band = real
    return ui, band() and words or ""
end

--[[
Reads a little in the book, leaves it on a page, and opens it again some days later.
o: from = words, on = pages after the one with them, days, name; at_open(ui) on the second opening
Returns ui, what the line says, the page with the words, the page it was left on.
]]
local function come_back(o)
    start()
    local ui = reader.open_new(books.path(DIR, o.name))
    local there = o.from and page_with(ui.document, o.from) or 1
    if not ui.rolling then ui:handleEvent(Event:new("SetScrollMode", false)) end
    ui:handleEvent(Event:new("GotoPage", there + o.on - 1))
    reader.pump()
    for _ = 1, 2 do reader.wait(40) reader.run_timers(1) if _ == 1 then reader.tap() end end
    local left_on = ui:getCurrentPage()
    assert_eq(left_on, there + o.on)
    reader.stop_plugin()
    reader.wait((o.days or 4) * DAY)
    start(true)
    local said
    ui, said = open(o)
    return ui, said, there, left_on
end

local function clean_up()
    if band() then band():leave() end
    reader.stop_plugin()
end

return {
    ["a printed break, the end of a scene, or the chapter, and how many pages ago"] = function()
        each_case({
            { "printed", { name = "printed", from = SCENE, on = 2 }, "^This scene began 2 pages ago\nTap here to start from there%.$" },
            { "in any language", { name = "printed_de", from = SCENE, on = 1 }, "^This scene began 1 page ago\n" },
            { "the net", { name = "scenes", from = SCENE, on = 2 }, "^A scene began 2 pages ago\n" },
            { "a chapter", { name = "scenes", from = CHAPTER, on = 1 }, "^This chapter began 1 page ago\n" },
        }, function(row)
            local _, said = come_back(row[2])
            clean_up()
            assert_eq(said:match(row[3]) ~= nil, true, said)
        end)
    end,

    ["a tap leads there, KOReader's way back returns, and it is said once"] = function()
        local ui, _, there, left_on = come_back({ name = "printed", from = SCENE, on = 2 })
        reader.gesture({ ges = "tap", pos = { x = 300, y = band().dimen.y + 20 } })
        assert_eq({ ui:getCurrentPage(), band() }, { there, nil })
        ui.link:onGoBackLink()
        assert_eq(ui:getCurrentPage(), left_on)
        reader.close()
        local _, said = open({ name = "printed" })
        assert_eq(said:find("began", 1, true), nil, said)
        clean_up()
    end,

    ["nothing about a scene where it isn't known, isn't needed or is too far"] = function()
        local function broken() require("readingprofile_ahead").find_page = function() error("broken") end end
        -- Changed while it is searched.
        local function other_layout(ui)
            local scene = require("readingprofile_scene")
            local new = scene.new
            scene.new = function(...)
                local s, count = new(...), ui.document:getPageCount()
                ui.document.getPageCount = function() return count + 1 end
                return s
            end
        end
        each_case({
            { "two days", { name = "printed", from = SCENE, on = 2, days = 2 } },
            { "it begins on this page", { name = "printed", from = SCENE, on = 0 } },
            { "the chapter begins on this page", { name = "printed", from = CHAPTER, on = 0 } },
            { "far back", { name = "printed", from = SCENE, on = 14 } },
            { "a PDF", { name = "pdf", on = 5 } },
            { "a page was turned", { name = "printed", from = SCENE, on = 2, at_open = function() reader.tap() end } },
            { "another layout", { name = "printed", from = SCENE, on = 2, at_open = other_layout } },
            { "an error", { name = "printed", from = SCENE, on = 2, at_open = broken } },
        }, function(row)
            local _, said = come_back(row[2])
            clean_up()
            assert_eq(said:find("began", 1, true), nil, said)
        end)
    end,
}
