-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Good places to stop, in a real reader: found ahead, named on the line, and never in the way.
local DataStorage = require("datastorage")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local LAST_WORDS, NEXT_WORDS = "no more lamps to count.", "THE NEXT MORNING"

local function settle()
    for _ = 1, 30 do reader.run_timers(1) end
end

-- o: settings of ours, and prepare() after the plugin was loaded
local function open(name, o)
    o = o or {}
    reader.start_plugin()
    local ours = { line_hint = true, installed = true, opening = false }
    for key, value in pairs(o.settings or {}) do ours[key] = value end
    G_reader_settings:saveSetting("readingprofile", ours)
    if o.prepare then o.prepare() end
    local ui = reader.open_new(books.path(DIR, name))
    settle()
    return ui, ui.readingprofile.display
end

local function text_of(ui, page)
    local doc = ui.document
    return require("document/credocument").getTextFromXPointers(doc, doc:getPageXPointer(page), doc:getPageXPointer(page + 1))
end

-- Reads on, a minute a page, and gives what the line said on each: { page, text }.
local function read(ui, d, pages)
    local said = {}
    for _ = 1, pages do
        said[#said + 1] = { page = ui:getCurrentPage(), text = d.page_line and d.page_line.text or "" }
        reader.wait(40)
        reader.tap()
        settle()
    end
    return said
end

local function page_with(ui, words)
    for page = 1, ui.document:getPageCount() - 1 do
        if text_of(ui, page):find(words, 1, true) then return page end
    end
end

local function named(said)
    local count = 0
    for _, s in ipairs(said) do count = count + (s.text:find("good place to stop", 1, true) and 1 or 0) end
    return count
end

return {
    ["the end of a scene is named ahead with its time, and on its own page"] = function()
        each_case({ { "scenes" }, { "printed" }, { "printed_de" } }, function(row)
            local ui, d = open(row[1])
            local there = page_with(ui, LAST_WORDS)
            local said = read(ui, d, there + 3)
            assert_eq(said[there].page, there)
            assert_eq(said[there].text:match(", good place to stop on this page$") ~= nil, true, said[there].text)
            local before = said[there - 2].text
            assert_eq(tonumber(before:match("^.+ left in chapter, good place to stop in (%d+) min$")) ~= nil, true, before)
            -- A place that is behind the reader isn't named any more.
            if row[1] ~= "scenes" then assert_eq(said[there + 1 + (text_of(ui, there):find(NEXT_WORDS, 1, true) and 0 or 1)].text:find("stop", 1, true), nil) end
            local rows = reader.stop_plugin()
            local logged = 0
            for _, p in ipairs(rows.prediction) do
                if p.kind == "stop" then
                    logged = logged + 1
                    assert_eq({ p.visible, p.mid_s > 0, p.shown_text:find("good place", 1, true) ~= nil }, { 1, true, true })
                end
            end
            assert_eq(logged >= 1 and (row[1] == "scenes" or logged == 1), true, "once each: " .. logged)
        end)
    end,

    ["nobody who doesn't want it, or can't have it, waits for it"] = function()
        local function no_net() reader.no_net = require("readingprofile_models") reader.no_net.reader = function()
            return { step = function(r) r.err = "damaged" return true end } end end
        each_case({
            { "switched off", "printed", { settings = { stops = false } }, false },
            { "the line in the status bar", "printed", { settings = { line = "bar" } }, false },
            { "no line", "printed", { settings = { line = "off" } }, false },
            { "a damaged file, printed breaks", "printed_de", { prepare = no_net }, true },
            { "a damaged file, no breaks", "scenes", { prepare = no_net }, false },
            { "it fails", "printed", { prepare = function()
                require("readingprofile_stops").new = function() error("broken") end end }, false },
            { "the part is missing", "printed", { prepare = function()
                package.preload.readingprofile_ahead = function() error("not there") end end }, false },
        }, function(row)
            local ui, d = open(row[2], row[3])
            package.preload.readingprofile_ahead = nil
            local said = read(ui, d, page_with(ui, LAST_WORDS))
            assert_eq(named(said) > 0, row[4])
            local last = said[#said].text
            if not (row[3].settings and row[3].settings.line) then
                assert_eq(last:find("left in chapter", 1, true) ~= nil, true, "the time stays: " .. last)
            end
            if row[3].settings then assert_eq(d.ahead.part, nil, "nothing was read ahead") end
            assert_eq(#reader.stop_plugin().page_view, #said + 1)
        end)
    end,

    ["the choice in the menu holds at once"] = function()
        local ui, d = open("printed")
        read(ui, d, page_with(ui, LAST_WORDS) - 3)
        local with = d.page_line.text
        assert_eq(with:find("good place", 1, true) ~= nil, true)
        local items = {}
        ui.readingprofile:addToMainMenu(items)
        local list = items.readingprofile.sub_item_table[3].sub_item_table
        local item = list[#list]
        assert_eq({ item.text, item.checked_func(), item.enabled_func() }, { "Also show good places to stop", true, true })
        reader.input(function() item.callback() end)
        assert_eq({ item.checked_func(), d.page_line.text }, { false, d.text })
        assert_eq(d.ahead.part, nil, "the text is forgotten")
        reader.input(function() item.callback() end)
        assert_eq(item.checked_func(), true)
        settle()
        read(ui, d, 1)
        assert_eq(d.page_line.text:find("good place", 1, true) ~= nil, true, "read again, and said on the next page")
        reader.stop_plugin()
    end,

    ["the same place after going back, in larger letters and at the end of the book"] = function()
        local ui, d = open("printed")
        local there = page_with(ui, LAST_WORDS)
        read(ui, d, there - 1)
        local function go(page)
            reader.input(function() ui:handleEvent(require("ui/event"):new("GotoPage", page)) end)
            reader.wait(40)
            settle()
        end
        local function is_here(page) return (d.ahead:stop(page, d.recorder.signature) or {}).page == there end
        assert_eq(is_here(ui:getCurrentPage()), true)
        go(math.max(1, there - 3))
        assert_eq(is_here(there - 3), true)
        reader.input(function()
            ui.document.configurable.font_size = 30
            ui:handleEvent(require("ui/event"):new("SetFontSize", 30))
        end)
        -- KOReader lays out the rest behind the page in view: until then the pages move.
        function ui.document.getPartialRerenderingsCount() return 1 end
        settle()
        assert_eq({ d.ahead.is_off, d.ahead:stop(ui:getCurrentPage(), d.recorder.signature) }, {}, "it waits")
        ui.document.getPartialRerenderingsCount = nil
        settle()
        there = page_with(ui, LAST_WORDS)
        go(there - 1)
        assert_eq(is_here(there - 1), true, "laid out again")
        for page = ui.document:getPageCount() - 2, ui.document:getPageCount() do go(page) end
        assert_eq({ d.ahead.is_off, d.recorder.listener == d }, { nil, true })
        reader.stop_plugin()
    end,

    ["going back to an earlier size reads nothing again, not even after the book was opened anew"] = function()
        local ui, d = open("printed")
        local credocument, letters = require("document/credocument"), 0
        local real = credocument.getTextFromXPointers
        credocument.getTextFromXPointers = function(...)
            local text = real(...)
            letters = letters + #(text or "")
            return text
        end
        read(ui, d, 4)
        local function size(points)
            letters = 0
            reader.input(function()
                ui.document.configurable.font_size = points
                ui:handleEvent(require("ui/event"):new("SetFontSize", points))
            end)
            settle()
            reader.close()
            ui = reader.open(books.path(DIR, "printed"))
            d = ui.readingprofile.display
            settle()
            return letters, d.predictor.units, d.ahead:stop(ui:getCurrentPage(), d.recorder.signature)
        end
        local first = ui.document.configurable.font_size
        local _, units_then, stop = size(first)
        local units = {}
        for page, count in pairs(units_then) do units[page] = count end
        assert_eq(stop ~= nil and next(units) ~= nil, true)
        local new = size(30)
        size(26)
        local again, units_again, stop_again = size(first)
        for page, count in pairs(units) do assert_eq(units_again[page], count, page) end
        assert_eq(stop_again, stop)
        -- The page in view is counted by the recorder as ever.
        assert_eq(again < new / 5, true, again .. " letters, " .. new .. " in a new size")
        -- While KOReader lays the book out in parts its pages move: nothing old fits them.
        ui.rolling.nb_partial_rerenderings = 1
        d.predictor:layout("in parts")
        assert_eq({ d.predictor.memory, d.predictor.units }, { nil, {} })
        credocument.getTextFromXPointers = real
        reader.stop_plugin()
    end,

    -- Slices as on a slow device: a few steps for each page turn.
    ["a long chapter is read in parts, and the place stays named while the next one comes"] = function()
        local ui, d = open("printed")
        local a = d.ahead
        local there = page_with(ui, LAST_WORDS)
        read(ui, d, there - 3)
        local place, part, page = a:stop(there - 2, d.recorder.signature), a.part, ui:getCurrentPage()
        assert_eq({ place.page, page }, { there, there - 2 })
        part.is_to_the_end, part.last = false, there + 1
        local steps = 0
        while a.part == part do
            assert_eq(a:stop(page, a.signature), place, "after step " .. steps)
            assert_eq(a:step(page, "en") or a.part ~= part, true, "it ends")
            steps = steps + 1
            assert(steps < 5000, "it never ends")
        end
        assert_eq({ steps > 10, a.coming }, { true, nil })
        assert_eq(a:stop(page, a.signature), place, "the same id, from another first page")
        reader.stop_plugin()
    end,

    ["the time keeps its size: what doesn't fit beside it stays away"] = function()
        local _, d = open("printed")
        local l = d.page_line
        l:set_more("10 min left", "10 min left, stop", "left")
        assert_eq(l.text, "10 min left, stop")
        l:set("10 min left", "left")
        local px = l:where().px
        l:set_more("10 min left", "10 min left" .. (", and on"):rep(math.ceil(Screen:getWidth() / px / 3)), "left")
        assert_eq({ l.text, l:where().px }, { "10 min left", px })
        assert_eq({ l:has_room("10 min left", "10 min left, stop"),
            l:has_room("10 min left", ("stop "):rep(Screen:getWidth())), l.text }, { true, false, "10 min left" })
        UIManager:forceRePaint()
        reader.stop_plugin()
    end,
}
