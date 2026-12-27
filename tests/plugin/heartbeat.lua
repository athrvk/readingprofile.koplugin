-- SPDX-License-Identifier: AGPL-3.0-or-later
-- The heartbeat of a finished book: on the page, in the details, and as a picture.
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

local books = dofile(TEST_ROOT .. "/tests/fixtures/books/make.lua")
local reader = dofile(TEST_ROOT .. "/tests/fixtures/books/reader.lua")

local DIR = DataStorage:getDataDir()
local BOOK = DIR .. "/heartbeat.epub"
books.nested(BOOK)

-- The book finished today, a third faster between 50 and 63%.
local function fixture()
    local f = dofile(TEST_ROOT .. "/tests/fixtures/profile/done.lua")
    local heartbeat = require("readingprofile_heartbeat")
    local beat = heartbeat.new()
    for page = 0, 399 do
        local times = page >= 200 and page < 250 and 1.35 or 1
        heartbeat.add(beat, page / 400, (page + 1) / 400, math.floor((54000 + page * 7 % 12 * 1000) / times), 200)
    end
    f.snap.books[1].beat = beat
    return f
end

local function page()
    for widget in UIManager:topdown_widgets_iter() do
        if widget.name == "readingprofile_page" then return widget end
    end
end

local function open_profile()
    reader.start_plugin()
    G_reader_settings:saveSetting("readingprofile", { line_hint = true, installed = true, opening = false })
    local ui, f = reader.open_new(BOOK), fixture()
    reader.recorder.profile = function()
        return { snap = f.snap, kept = {}, speeds = {}, book_id = 1, is_recording = true }
    end
    reader.recorder.keep = function() return true end
    reader.utc_offset_min = 0
    reader.wall = f.snap.today * 86400 + 21 * 3600
    require("readingprofile_profile").open(ui, {})
    reader.pump()
    return page()
end

-- On whatever page of the list it is.
local function tap_row(label)
    while page():view().page < page():view().pages do reader.swipe("west") end
    for _, item in ipairs(page().sheet.areas.rows) do
        if item.row ~= "gap" and item.row[1] == label then
            return reader.tap(item.dimen.x + item.dimen.w / 2, item.dimen.y + item.dimen.h / 2)
        end
    end
    error("no row " .. label)
end

-- The bars on the sheet: how far each begins above the line, and how far it ends below it.
local function bars(sheet)
    local line
    for _, item in ipairs(sheet.items) do
        if not item.text and not item.mark and not item.frame and item.w > 300 then line = item end
    end
    local list = {}
    for _, item in ipairs(sheet.items) do
        if item.mark then list[#list + 1] = { up = line.y - item.y, down = item.y + item.h - line.y } end
    end
    return list
end

return {
    ["on the day the book is finished, after the first screen"] = function()
        local window = open_profile()
        local ids = {}
        for i, item in ipairs(window.data.screens) do ids[i] = item.id end
        assert_eq({ ids[1], ids[2], #ids <= 7 }, { "done", "beat", true })
        reader.swipe("west")
        local list = bars(window.sheet)
        assert_eq({ #list, #window.sheet.dropped }, { 40, 0 })
        assert_eq({ list[23].up > 3 * list[23].down, list[5].down >= list[5].up }, { true, true })
        reader.stop_plugin()
    end,

    ["later in the details of the book: to look at, and to save without its title"] = function()
        open_profile()
        local folder = DIR .. "/heartbeat"
        G_reader_settings:saveSetting("screenshot_dir", folder)
        page():push(require("readingprofile_details").book(page().data, 1))
        reader.pump()
        local depth = #page().views
        tap_row("Your pace through the book")
        assert_eq({ #page().views, #bars(page().sheet) }, { depth + 1, 40 })
        reader.swipe("west")
        reader.swipe("south")
        assert_eq(#page().views, depth)

        local screen = require("readingprofile_screen")
        local story, said = screen.story, {}
        screen.story = function(spec, ...)
            said[#said + 1] = spec.says[1]
            return story(spec, ...)
        end
        tap_row("Save it as a picture")
        for _ = 1, 3 do reader.run_timers(1) end
        screen.story = story
        G_reader_settings:delSetting("screenshot_dir")
        local count = 0
        for name in lfs.dir(folder) do count = count + (name:match("%.png$") and 1 or 0) end
        assert_eq({ count, #said, said[1]:find("Made%-up") }, { 1, 1, nil })
        reader.stop_plugin()
    end,
}
